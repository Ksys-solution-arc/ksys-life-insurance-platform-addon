#!/usr/bin/env bash
# One-time Argo CD install for one environment. After this, Argo CD manages itself and every
# add-on from Git; nothing else is installed by hand.
#
# Usage (WSL, kubectl pointing at the cluster, office IP allowed on the EKS API):
#   aws eks update-kubeconfig --region us-east-1 --name ksys-dev-eks
#   ./bootstrap/argocd/install.sh dev /path/outside/repo/repo-credentials.yaml
set -euo pipefail

ENV="${1:?usage: install.sh <dev|prod> <repo-credentials.yaml>}"
CREDS="${2:?usage: install.sh <dev|prod> <repo-credentials.yaml>}"
ARGOCD_CHART_VERSION="10.20.6" # keep in step with clusters/<env>/0-argo-cd.yaml

case "$ENV" in dev | prod) ;; *) echo "environment must be dev or prod" >&2; exit 1 ;; esac
[ -f "$CREDS" ] || { echo "credentials file not found: $CREDS" >&2; exit 1; }

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CONTEXT="$(kubectl config current-context)"
echo "Installing Argo CD for '$ENV' into context: $CONTEXT"
read -r -p "Continue? [y/N] " answer
[ "$answer" = "y" ] || exit 1

helm repo add argo https://argoproj.github.io/argo-helm >/dev/null
helm repo update argo >/dev/null
helm upgrade --install argo-cd argo/argo-cd \
  --namespace argocd --create-namespace \
  --version "$ARGOCD_CHART_VERSION" \
  --values "$ROOT/addons/argo-cd/values.yaml" \
  --values "$ROOT/addons/argo-cd/values-$ENV.yaml" \
  --wait --timeout 10m

kubectl apply -f "$CREDS"
kubectl apply -f "$ROOT/bootstrap/argocd/project.yaml"
kubectl apply -f "$ROOT/bootstrap/argocd/root-$ENV.yaml"

echo
echo "Argo CD is installed and syncing clusters/$ENV."
echo "Initial admin password:"
echo "  kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d"
echo "UI: kubectl -n argocd port-forward svc/argo-cd-argocd-server 8080:80  ->  http://localhost:8080"
