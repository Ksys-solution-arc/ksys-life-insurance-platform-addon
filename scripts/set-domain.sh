#!/usr/bin/env bash
# Set the public domain of one environment in the add-on repository, on a new branch, and open a
# pull request for the code owner to approve. Changes exactly three files:
#   addons/external-dns/values-<env>.yaml       domainFilters: the DNS zone External DNS may write to
#   addons/argo-cd/values-<env>.yaml            global.domain: Argo CD's own address (argocd.<domain>)
#   konnect/environments/<env>/terraform.tfvars domain_name: the address Konnect shows for the gateway
#
# Usage (developer window, repository root):
#   ./scripts/set-domain.sh dev dev.ksysglobaltech.online
#   ./scripts/set-domain.sh prod <prod domain>      # once the prod domain is decided
set -euo pipefail

ENV="${1:?usage: set-domain.sh <dev|prod> <domain>}"
DOMAIN="${2:?usage: set-domain.sh <dev|prod> <domain>}"
REPO="Ksys-solution-arc/ksys-life-insurance-platform-addon"

case "$ENV" in dev | prod) ;; *) echo "environment must be dev or prod" >&2; exit 1 ;; esac
# A plain lower-case host name, for example dev.ksysglobaltech.online.
[[ "$DOMAIN" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]] || {
  echo "not a valid domain: $DOMAIN" >&2; exit 1; }

cd "$(git rev-parse --show-toplevel)"
EXTDNS="addons/external-dns/values-$ENV.yaml"
ARGOCD="addons/argo-cd/values-$ENV.yaml"
TFVARS="konnect/environments/$ENV/terraform.tfvars"
for f in "$EXTDNS" "$ARGOCD" "$TFVARS"; do [ -f "$f" ] || { echo "missing file: $f" >&2; exit 1; }; done

# Refuse to mix this change with other uncommitted work.
if ! git diff --quiet || ! git diff --cached --quiet; then
  echo "You have uncommitted changes. Commit or stash them first (git status)." >&2
  exit 1
fi

echo "GitHub user in this window: $(gh api user -q .login)"
echo "Setting the $ENV domain to: $DOMAIN"

git switch main
git pull --ff-only
BRANCH="set-domain-$ENV-$(date +%Y%m%d-%H%M)"
git switch -c "$BRANCH"

# External DNS: replace the first entry under domainFilters.
sed -i "/^domainFilters:/{n;s|^\([[:space:]]*- \).*|\1$DOMAIN|}" "$EXTDNS"
# Argo CD: global.domain is Argo CD's own address.
sed -i "s|^\([[:space:]]*domain:[[:space:]]*\).*|\1argocd.$DOMAIN|" "$ARGOCD"
# Konnect: domain_name, keeping the spacing around '='.
sed -i "s|^\(domain_name[[:space:]]*=[[:space:]]*\)\".*\"|\1\"$DOMAIN\"|" "$TFVARS"

if git diff --quiet; then
  echo "Nothing to change: the $ENV domain is already $DOMAIN."
  git switch main && git branch -D "$BRANCH"
  exit 0
fi

git --no-pager diff --stat
git --no-pager diff
read -r -p "Commit, push and open the pull request? [y/N] " answer
if [ "$answer" != "y" ]; then
  echo "Stopped. The changes stay on branch $BRANCH (git switch main && git branch -D $BRANCH to drop them)."
  exit 1
fi

git add -- "$EXTDNS" "$ARGOCD" "$TFVARS"
# First run: commit this script too, if it is not in the repository yet.
git ls-files --error-unmatch scripts/set-domain.sh >/dev/null 2>&1 || git add -- scripts/set-domain.sh
git commit -m "$ENV: domain $DOMAIN"
git push -u origin "$BRANCH"
gh pr create --repo "$REPO" --base main --head "$BRANCH" \
  --title "$ENV: domain $DOMAIN" \
  --body "Sets the $ENV domain to $DOMAIN in External DNS (domainFilters), Argo CD (global.domain: argocd.$DOMAIN) and the Konnect control plane (domain_name). Expected Konnect plan: 0 to add, 1 to change, 0 to destroy (no replacement)."

cat <<EOF

Next:
  1. gh pr checks <PR number> --repo $REPO --watch
  2. The konnect Plan $ENV must say: 0 to add, 1 to change, 0 to destroy. If it says "must be replaced"
     or anything to destroy, do not approve.
  3. The code owner approves and merges; Apply $ENV updates Konnect and Argo CD syncs the rest.
EOF
