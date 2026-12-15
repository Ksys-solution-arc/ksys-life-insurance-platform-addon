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
