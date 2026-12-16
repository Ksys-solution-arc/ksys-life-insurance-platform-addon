#!/usr/bin/env bash
# Partner API test run: https://partners.<domain>/partner/v1/...
# Prints PASS/FAIL for every check and exits 1 if any check failed.
#
#   1  No client certificate                    -> TLS handshake refused (no HTTP answer)
#   2  Certificate from an unknown CA           -> TLS handshake refused
#   3  Valid certificate, no API key or token   -> 401
#   4  Valid certificate + API key              -> 200
#   5  Valid certificate + OAuth2 token          -> 200 (client credentials from Keycloak)
#   6  JWT validation: tampered / garbage token -> 401
#   7  Other paths and methods                  -> 404
#   8  Certificate rotation (ROTATION_CERT set) -> old and new certificate both 200
#   9  Revoked certificate (REVOKED_CERT set)   -> 403
#  10  Over the rate limit                      -> 429 (runs last: uses up the minute's quota)
#
# Usage:
#   scripts/partner-access-test.sh <domain> [partner]
#     domain   dev.ksysglobaltech.online
#     partner  acme-insurance (default)
#
# Optional environment variables:
#   CERT, KEY            partner certificate and key (default: newest in ~/secure/ksys-partners/<env>/<partner>/)
#   ROTATION_CERT/_KEY   a second valid certificate of the same partner (rotation overlap check)
#   REVOKED_CERT/_KEY    a certificate whose fingerprint was removed (revocation check)
#   RATE_LIMIT           the partner's rate_limit_per_minute (default 30)
#   AWS_REGION           default us-east-1
#
# Secrets (API key, Keycloak client secret) are read from AWS Secrets Manager with your AWS CLI
# login and are never printed.
set -uo pipefail

DOMAIN="${1:-}"
PARTNER="${2:-acme-insurance}"
[ -n "$DOMAIN" ] || { sed -n '2,30p' "$0"; exit 1; }
case "$DOMAIN" in dev.*) ENV=dev ;; *) ENV=prod ;; esac
export AWS_REGION="${AWS_REGION:-us-east-1}"
SECURE="${KSYS_SECURE_DIR:-$HOME/secure}"
RATE_LIMIT="${RATE_LIMIT:-30}"

BASE="https://partners.$DOMAIN/partner/v1"
TOKEN_URL="https://auth.$DOMAIN/realms/ksys-partners/protocol/openid-connect/token"

for tool in curl openssl jq aws; do
  command -v "$tool" >/dev/null || { echo "Missing tool: $tool"; exit 1; }
done

newest() { ls -1d "$SECURE/ksys-partners/$ENV/$PARTNER"/*/ 2>/dev/null | sort | tail -1; }
DIR="$(newest)"
CERT="${CERT:-${DIR}${PARTNER}.crt}"
KEY="${KEY:-${DIR}${PARTNER}.key}"
UNKNOWN="$SECURE/ksys-partners/$ENV/unknown-ca"
[ -f "$CERT" ] && [ -f "$KEY" ] || { echo "Partner certificate/key not found ($CERT). Run scripts/partner-pki.sh issue $ENV $PARTNER (infrastructure repository)."; exit 1; }
[ -f "$UNKNOWN/client.crt" ] || { echo "Unknown-CA test certificate missing. Run scripts/partner-pki.sh unknown-ca $ENV (infrastructure repository)."; exit 1; }

secret_name_var="PARTNER_$(echo "$PARTNER" | tr 'a-z-' 'A-Z_')_SECRET"
API_KEY="$(aws secretsmanager get-secret-value --secret-id "ksys-$ENV/kong/partner-api-keys/$PARTNER" --query SecretString --output text 2>/dev/null)" \
  || { echo "Cannot read the API key (ksys-$ENV/kong/partner-api-keys/$PARTNER). AWS login? Partner added in Konnect?"; exit 1; }
CLIENT_SECRET="$(aws secretsmanager get-secret-value --secret-id "ksys-$ENV/keycloak/partner-clients" --query SecretString --output text 2>/dev/null | jq -r --arg k "$secret_name_var" '.[$k] // empty')"
[ -n "$CLIENT_SECRET" ] || { echo "Cannot read $secret_name_var from ksys-$ENV/keycloak/partner-clients"; exit 1; }

PASS=0; FAIL=0
result() { # name expected got
  if [ "$2" = "$3" ]; then PASS=$((PASS+1)); printf 'PASS  %-55s expected %-4s got %s\n' "$1" "$2" "$3"
  else FAIL=$((FAIL+1)); printf 'FAIL  %-55s expected %-4s got %s\n' "$1" "$2" "$3"; fi
}
# HTTP status of a request; 000 = no HTTP answer (TLS handshake refused). Extra curl args follow.
code() { curl -s -o /dev/null -w '%{http_code}' --max-time 15 "$@" 2>/dev/null; true; }
withcert() { code --cert "$CERT" --key "$KEY" "$@"; }

echo "Partner API test: $BASE  (partner $PARTNER, certificate $(openssl x509 -in "$CERT" -noout -fingerprint -sha256 | cut -d= -f2 | tr -d ':' | tr 'A-F' 'a-f' | cut -c1-16)...)"
echo

# 1-2: CloudFront refuses the TLS handshake
result "1 No client certificate (TLS refused)" 000 "$(code "$BASE/policies")"
result "2 Certificate from an unknown CA (TLS refused)" 000 "$(code --cert "$UNKNOWN/client.crt" --key "$UNKNOWN/client.key" "$BASE/policies")"

# 3: certificate alone is not enough
result "3 Valid certificate, no API key or token" 401 "$(withcert "$BASE/policies")"
result "3 Valid certificate, wrong API key" 401 "$(withcert -H "X-Api-Key: wrong-$RANDOM" "$BASE/policies")"

# 4: API key
result "4 Valid certificate + API key: policies" 200 "$(withcert -H "X-Api-Key: $API_KEY" "$BASE/policies")"
result "4 Valid certificate + API key: claims" 200 "$(withcert -H "X-Api-Key: $API_KEY" "$BASE/claims")"
result "4 API key without certificate (TLS refused)" 000 "$(code -H "X-Api-Key: $API_KEY" "$BASE/policies")"

# 5: OAuth2 client credentials (token endpoint is on auth.<domain>, no certificate needed there)
TOKEN="$(curl -s --max-time 15 -X POST "$TOKEN_URL" \
  --data-urlencode grant_type=client_credentials \
  --data-urlencode "client_id=$PARTNER" \
  --data-urlencode "client_secret=$CLIENT_SECRET" | jq -r '.access_token // empty')"
if [ -z "$TOKEN" ]; then
  result "5 Keycloak issued a client-credentials token" yes no
else
  result "5 Keycloak issued a client-credentials token" yes yes
  claims="$(echo "$TOKEN" | cut -d. -f2 | tr '_-' '/+' | awk '{l=length($0)%4; if(l==2)$0=$0"=="; else if(l==3)$0=$0"="; print}' | base64 -d 2>/dev/null)"
  result "5 Token audience is ksys-partner-api" yes "$(echo "$claims" | jq -r '(.aud|if type=="array" then . else [.] end)|index("ksys-partner-api")!=null|if . then "yes" else "no" end')"
  result "5 Token azp is the partner" "$PARTNER" "$(echo "$claims" | jq -r .azp)"
  result "5 Valid certificate + OAuth2 token: policies" 200 "$(withcert -H "Authorization: Bearer $TOKEN" "$BASE/policies")"
  result "5 Valid certificate + OAuth2 token: claims" 200 "$(withcert -H "Authorization: Bearer $TOKEN" "$BASE/claims")"

  # 6: JWT validation by Kong (signature, format)
  # change one character inside the signature (not the last one, whose low bits are padding)
  pos=$(( ${#TOKEN} - 10 )); ch="${TOKEN:$pos:1}"; [ "$ch" = "A" ] && swap=B || swap=A
  TAMPERED="${TOKEN:0:$pos}$swap${TOKEN:$((pos+1))}"
  result "6 Tampered JWT signature" 401 "$(withcert -H "Authorization: Bearer $TAMPERED" "$BASE/policies")"
  result "6 Not a JWT" 401 "$(withcert -H "Authorization: Bearer not-a-real-token" "$BASE/policies")"
fi

# 7: only GET on the two read-only APIs
result "7 POST is not allowed (404)" 404 "$(withcert -X POST -H "X-Api-Key: $API_KEY" -H 'Content-Type: application/json' -d '{}' "$BASE/policies")"
result "7 Other path (404)" 404 "$(withcert -H "X-Api-Key: $API_KEY" "$BASE/customers")"

# 8: rotation overlap: the second certificate works too
if [ -n "${ROTATION_CERT:-}" ]; then
  result "8 Rotation: new certificate + API key" 200 "$(code --cert "$ROTATION_CERT" --key "$ROTATION_KEY" -H "X-Api-Key: $API_KEY" "$BASE/policies")"
  result "8 Rotation: old certificate + API key" 200 "$(withcert -H "X-Api-Key: $API_KEY" "$BASE/policies")"
else
  echo "SKIP  8 Rotation (set ROTATION_CERT and ROTATION_KEY)"
fi

# 9: revoked: still signed by our CA (CloudFront accepts it), but Kong no longer knows it
if [ -n "${REVOKED_CERT:-}" ]; then
  result "9 Revoked certificate + valid API key" 403 "$(code --cert "$REVOKED_CERT" --key "$REVOKED_KEY" -H "X-Api-Key: $API_KEY" "$BASE/policies")"
else
  echo "SKIP  9 Revoked certificate (set REVOKED_CERT and REVOKED_KEY)"
fi

# 10: rate limit: RATE_LIMIT + 10 requests in a row; some must get 429.
# All over ONE connection (one curl with many URLs): a new mTLS handshake per request takes
# about a second from far away, which spreads the requests over two one-minute windows.
n=$((RATE_LIMIT + 10)); urls=()
for i in $(seq 1 "$n"); do urls+=(-o /dev/null "$BASE/policies"); done
codes="$(curl -s --max-time 120 -w '%{http_code}\n' --cert "$CERT" --key "$KEY" -H "X-Api-Key: $API_KEY" "${urls[@]}" 2>/dev/null)"
got429="$(grep -c '^429$' <<<"$codes")"
first429="$(grep -n '^429$' <<<"$codes" | head -1 | cut -d: -f1)"
result "10 Rate limit: 429 after the limit ($n requests)" yes "$([ "$got429" -gt 0 ] && echo yes || echo no)"
[ -n "$first429" ] && echo "      first 429 at request $first429 of $n ($got429 refused; limit $RATE_LIMIT per minute)"
limit_header="$(curl -s -D - -o /dev/null --max-time 15 --cert "$CERT" --key "$KEY" -H "X-Api-Key: $API_KEY" "$BASE/policies" | tr -d '\r' | awk -F': ' 'tolower($1)=="x-ratelimit-limit-minute"{print $2}')"
result "10 Rate limit header shows the partner limit" "$RATE_LIMIT" "${limit_header:-none}"

echo
echo "Result: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
