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
# allowed_cidrs: partner IP allow-list (plugin ksys-partner-ip). Empty = any IP. To test, put your
# own public IP there (curl -s https://checkip.amazonaws.com), e.g. ["106.196.22.185/32"].
partners = {
  acme-insurance = {
    cert_sha256           = ["4a72705a196211d314337fd3c7683ff19f21ab07d630cbc3b5a9e4b7d174d210", "fe1109d5b7bfb121518b9985aaf63471a65bff1b21c77b1e9de3df852490f86f"]
    rate_limit_per_minute = 30
    allowed_cidrs         = ["106.196.16.109/32"]
  }
  beta-assurance = {
    cert_sha256           = ["6a8647f475d93bb9c8eadee47fc75277253b42261842bed8787aae8cb69c106e"]
    rate_limit_per_minute = 10
    allowed_cidrs         = ["106.196.16.109/32"]
  }
}

# Partner API responses: JSON field => characters left visible at the end, 0 = hide all
# (plugin ksys-pii-mask). "name" is the nominee name inside policies.
partner_mask_fields = {
  customerId = 4
  name       = 0
}

# X-Ksys-Cert-Expires-In-Days once the partner certificate has this many days or fewer left
partner_cert_warn_days = 30
