environment        = "dev"
aws_region         = "us-east-1"
konnect_server_url = "https://in.api.konghq.com"

# Same as the infrastructure repository's environments/dev/terraform.tfvars
domain_name = "dev.ksysglobaltech.online"

# Kubernetes Services from the app repository
app_namespace         = "ksys"
frontend_service_name = "frontend"
frontend_service_port = 80

# Keycloak token required on /api/* (OpenID Connect plugin). Turn on only after the portals
# sign in through Keycloak and send tokens (keycloak runbook), otherwise every API call gets 401.
api_token_check = false

# Per client IP, shared across all data plane pods through ElastiCache
rate_limit_per_second = 20
rate_limit_per_minute = 600

# Partner API on partners.<domain> (infrastructure repository: enable_partner_access = true).
# One entry per partner; the name is also its Keycloak client ID (keycloak repository, realm
# ksys-partners). Fingerprints come from scripts/partner-pki.sh in the infrastructure repository.
# Rotation: add the new fingerprint next to the old one, then remove the old one.
# Revocation: remove the fingerprint (403 from the next request after the apply).
partners = {
  acme-insurance = {
    cert_sha256           = ["4a72705a196211d314337fd3c7683ff19f21ab07d630cbc3b5a9e4b7d174d210"]
    rate_limit_per_minute = 30
  }
}
