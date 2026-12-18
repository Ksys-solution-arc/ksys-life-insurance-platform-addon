# Kong Konnect in hybrid mode for one environment.
#
#   Konnect (Kong-hosted)                         EKS (this environment)
#   ┌──────────────────────────────┐   mTLS 443   ┌──────────────────────────────────────┐
#   │ control plane ksys-<env>     │◄─────────────│ Kong data plane pods (addons/kong)   │
#   │ services, routes, plugins    │  config sync │  role=data_plane, konnect_mode=on    │
#   └──────────────────────────────┘              └──────────────────────────────────────┘
#
# This module:
#   1. creates the hybrid control plane (pinned client certificates)
#   2. generates the data plane client certificate, registers it in Konnect, and stores the
#      certificate, key and control plane endpoints in AWS Secrets Manager
#      (ksys-<env>/kong/cluster-cert, ksys-<env>/kong/konnect); External Secrets copies them
#      into the cluster for the data plane pods
#   3. configures the gateway: one Konnect service + route per KSYS service, health routes,
#      the frontend route, the Keycloak sign-in routes on auth.<domain>, the token check on
#      /api/* (OpenID Connect plugin, when api_token_check is on), and global plugins (Redis
#      rate limiting on ElastiCache, correlation id, Prometheus)
#   4. the partner API on partners.<domain> (partners.tf: certificate, API key or OAuth2 token,
#      per-partner rate limit), when var.partners is not empty
#   5. KSYS custom Lua plugins (plugins.tf, code in plugins/): internal header removal on every
#      route; partner IP allow-list, certificate expiry warning, personal data masking and audit
#      log on the partner API

terraform {
  required_version = ">= 1.17"

  required_providers {
    konnect = {
      source  = "kong/konnect"
      version = ">= 3.31"
    }
    tls = {
      source  = "hashicorp/tls"
      version = ">= 4.4"
    }
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.75"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.7"
    }
  }
}

locals {
  prefix = "ksys-${var.environment}"

  # Kubernetes Services created by the app repository in namespace var.app_namespace.
  services = {
    customer     = { host = "customer-service", port = 8081, path = "/api/customers" }
    policy       = { host = "policy-service", port = 8082, path = "/api/policies" }
    premium      = { host = "premium-service", port = 8083, path = "/api/premiums" }
    payment      = { host = "payment-service", port = 8084, path = "/api/payments" }
    claims       = { host = "claims-service", port = 8085, path = "/api/claims" }
    notification = { host = "notification-service", port = 8086, path = "/api/notifications" }
  }

  # Keycloak (keycloak repository): sign-in pages on auth.<domain>; the realms whose tokens the
  # APIs accept
  auth_host = "auth.${var.domain_name}"
  realms    = ["ksys-customers", "ksys-staff"]
  issuers   = [for realm in local.realms : "https://${local.auth_host}/realms/${realm}"]

  # Endpoints come as https://<host>; the data plane wants host:443 and the bare host as SNI.
  cp_host        = trimprefix(konnect_gateway_control_plane.this.config.control_plane_endpoint, "https://")
  telemetry_host = trimprefix(konnect_gateway_control_plane.this.config.telemetry_endpoint, "https://")
}

# ---------------------------------------------------------------------------------------------
# 1. Hybrid control plane
# ---------------------------------------------------------------------------------------------
resource "konnect_gateway_control_plane" "this" {
  name          = local.prefix
  description   = "KSYS Life Insurance ${var.environment} API gateway (hybrid: data planes run in EKS)"
  cluster_type  = "CLUSTER_TYPE_CONTROL_PLANE"
  auth_type     = "pinned_client_certs"
  cloud_gateway = false

  proxy_urls = [
    {
      host     = var.domain_name
      port     = 443
      protocol = "https"
    }
  ]

  labels = {
    environment = var.environment
    managed_by  = "terraform"
  }
}

# ---------------------------------------------------------------------------------------------
# 2. Data plane client certificate (mTLS between data planes and Konnect)
#    Rotate by tainting tls_private_key.data_plane: a new pair is pinned, stored and synced.
# ---------------------------------------------------------------------------------------------
resource "tls_private_key" "data_plane" {
  algorithm   = "ECDSA"
  ecdsa_curve = "P384"
}

resource "tls_self_signed_cert" "data_plane" {
  private_key_pem       = tls_private_key.data_plane.private_key_pem
  validity_period_hours = var.data_plane_cert_validity_days * 24
  early_renewal_hours   = 30 * 24

  subject {
    common_name  = "${local.prefix}-kong-data-plane"
    organization = "KSYS Life Insurance"
  }

  allowed_uses = ["digital_signature", "key_encipherment", "client_auth"]
}

resource "konnect_gateway_data_plane_client_certificate" "this" {
  control_plane_id = konnect_gateway_control_plane.this.id
  cert             = tls_self_signed_cert.data_plane.cert_pem
  title            = "${local.prefix}-eks-data-plane"
}

data "aws_kms_alias" "secrets" {
  name = "alias/${local.prefix}-rds"
}

resource "aws_secretsmanager_secret" "cluster_cert" {
  #checkov:skip=CKV2_AWS_57:Rotated by Terraform (new key pair pinned in Konnect), not by a rotation Lambda
  name                    = "${local.prefix}/kong/cluster-cert"
  description             = "Kong data plane client certificate and key for Konnect control plane ${local.prefix}"
  kms_key_id              = data.aws_kms_alias.secrets.target_key_arn
  recovery_window_in_days = var.environment == "prod" ? 30 : 7
}

resource "aws_secretsmanager_secret_version" "cluster_cert" {
  secret_id = aws_secretsmanager_secret.cluster_cert.id
  secret_string = jsonencode({
    tls_crt = tls_self_signed_cert.data_plane.cert_pem
    tls_key = tls_private_key.data_plane.private_key_pem
  })

  depends_on = [konnect_gateway_data_plane_client_certificate.this]
}

resource "aws_secretsmanager_secret" "konnect" {
  #checkov:skip=CKV2_AWS_57:Holds control plane endpoints, not a credential
  name                    = "${local.prefix}/kong/konnect"
  description             = "Konnect control plane and telemetry endpoints for the ${local.prefix} data planes"
  kms_key_id              = data.aws_kms_alias.secrets.target_key_arn
  recovery_window_in_days = var.environment == "prod" ? 30 : 7
}

resource "aws_secretsmanager_secret_version" "konnect" {
  secret_id = aws_secretsmanager_secret.konnect.id
  secret_string = jsonencode({
    cluster_control_plane         = "${local.cp_host}:443"
    cluster_server_name           = local.cp_host
    cluster_telemetry_endpoint    = "${local.telemetry_host}:443"
    cluster_telemetry_server_name = local.telemetry_host
  })
}

# ---------------------------------------------------------------------------------------------
# 3a. Services and routes
# ---------------------------------------------------------------------------------------------
resource "konnect_gateway_service" "api" {
  for_each = local.services

  control_plane_id = konnect_gateway_control_plane.this.id
  name             = "${each.key}-service"
  protocol         = "http"
  host             = "${each.value.host}.${var.app_namespace}.svc.cluster.local"
  port             = each.value.port
  retries          = 2
  connect_timeout  = 5000
  read_timeout     = 30000
  write_timeout    = 30000
  tags             = ["ksys", var.environment]
}

resource "konnect_gateway_route" "api" {
  for_each = local.services

  control_plane_id = konnect_gateway_control_plane.this.id
  name             = "${each.key}-api"
  paths            = [each.value.path]
  strip_path       = false
  protocols        = ["http", "https"]
  tags             = ["ksys", var.environment]

  service = {
    id = konnect_gateway_service.api[each.key].id
  }
}

# /api/<x>/health -> <service>/health (as the local NGINX gateway does). The longer prefix wins
# over /api/<x>; strip_path removes it and the service path supplies /health.
resource "konnect_gateway_service" "health" {
  for_each = local.services

  control_plane_id = konnect_gateway_control_plane.this.id
  name             = "${each.key}-service-health"
  protocol         = "http"
  host             = "${each.value.host}.${var.app_namespace}.svc.cluster.local"
  port             = each.value.port
  path             = "/health"
  retries          = 0
  connect_timeout  = 2000
  read_timeout     = 5000
  write_timeout    = 5000
  tags             = ["ksys", var.environment, "health"]
}

resource "konnect_gateway_route" "health" {
  for_each = local.services

  control_plane_id = konnect_gateway_control_plane.this.id
  name             = "${each.key}-health"
  paths            = ["${each.value.path}/health"]
  strip_path       = true
  protocols        = ["http", "https"]
  tags             = ["ksys", var.environment, "health"]

  service = {
    id = konnect_gateway_service.health[each.key].id
  }
}

# Everything that is not /api/* goes to the frontend (customer and staff portal pages); it picks
# the portal from the X-Ksys-Viewer-Host header CloudFront adds.
resource "konnect_gateway_service" "frontend" {
  control_plane_id = konnect_gateway_control_plane.this.id
  name             = "frontend"
  protocol         = "http"
  host             = "${var.frontend_service_name}.${var.app_namespace}.svc.cluster.local"
  port             = var.frontend_service_port
  retries          = 2
  tags             = ["ksys", var.environment]
}

resource "konnect_gateway_route" "frontend" {
  control_plane_id = konnect_gateway_control_plane.this.id
  name             = "frontend"
  paths            = ["/"]
  strip_path       = false
  protocols        = ["http", "https"]
  tags             = ["ksys", var.environment]

  service = {
    id = konnect_gateway_service.frontend.id
  }
}

# ---------------------------------------------------------------------------------------------
# 3b. Keycloak sign-in on auth.<domain>
#     CloudFront copies the visitor's host into X-Ksys-Viewer-Host (the ALB always gets
#     origin.<domain>), so these routes match on that header. Only the two KSYS realms and
#     Keycloak's page resources are public; the master realm and the admin console are not
#     (everything else on auth.<domain> gets 404). Routes with a header match win over the
#     frontend's "/" route.
# ---------------------------------------------------------------------------------------------
resource "konnect_gateway_service" "keycloak" {
  control_plane_id = konnect_gateway_control_plane.this.id
  name             = "keycloak"
  protocol         = "http"
  host             = "${var.keycloak_service_name}.${var.keycloak_namespace}.svc.cluster.local"
  port             = var.keycloak_service_port
  retries          = 2
  connect_timeout  = 5000
  read_timeout     = 30000
  write_timeout    = 30000
  tags             = ["ksys", var.environment, "keycloak"]
}

resource "konnect_gateway_route" "keycloak" {
  control_plane_id = konnect_gateway_control_plane.this.id
  name             = "keycloak"
  paths            = concat([for realm in concat(local.realms, [local.partner_realm]) : "/realms/${realm}/"], ["/resources/"])
  strip_path       = false
  protocols        = ["http", "https"]
  tags             = ["ksys", var.environment, "keycloak"]

  headers = {
    "x-ksys-viewer-host" = [local.auth_host]
  }

  service = {
    id = konnect_gateway_service.keycloak.id
  }
}

resource "konnect_gateway_route" "auth_other" {
  control_plane_id = konnect_gateway_control_plane.this.id
  name             = "auth-host-other"
  paths            = ["/"]
  strip_path       = false
  protocols        = ["http", "https"]
  tags             = ["ksys", var.environment, "keycloak"]

  headers = {
    "x-ksys-viewer-host" = [local.auth_host]
  }

  service = {
    id = konnect_gateway_service.keycloak.id
  }
}

resource "konnect_gateway_plugin_request_termination" "auth_other" {
  control_plane_id = konnect_gateway_control_plane.this.id
  enabled          = true
  tags             = ["ksys", var.environment, "keycloak"]

  config = {
    status_code = 404
    message     = "Not found"
  }

  route = {
    id = konnect_gateway_route.auth_other.id
  }
}

# ---------------------------------------------------------------------------------------------
# 3c. Token check on /api/* (OpenID Connect plugin, bearer tokens only)
#     Accepts access tokens from either realm, signed by Keycloak (keys from each realm's JWKS),
#     not expired, with audience ksys-api. Passes who called to the services as headers.
#     The /api/<x>/health routes stay open (Kubernetes-style checks, no data).
# ---------------------------------------------------------------------------------------------
resource "konnect_gateway_plugin_openid_connect" "api" {
  for_each = { for key, svc in local.services : key => svc if var.api_token_check }

  control_plane_id = konnect_gateway_control_plane.this.id
  enabled          = true
  tags             = ["ksys", var.environment, "keycloak"]

  config = {
    issuer                  = local.issuers[0]
    issuers_allowed         = local.issuers
    extra_jwks_uris         = [for issuer in local.issuers : "${issuer}/protocol/openid-connect/certs"]
    auth_methods            = ["bearer"]
    bearer_token_param_type = ["header"]
    audience_required       = ["ksys-api"]
    upstream_headers_claims = ["sub", "email", "roles", "iss"]
    upstream_headers_names  = ["X-Ksys-User-Id", "X-Ksys-User-Email", "X-Ksys-Roles", "X-Ksys-Issuer"]
    display_errors          = false
    ssl_verify              = true
    redis                   = { ssl_verify = true }
    cluster_cache_redis     = { ssl_verify = true }
  }

  route = {
    id = konnect_gateway_route.api[each.key].id
  }
}

# ---------------------------------------------------------------------------------------------
# 3d. Global plugins
# ---------------------------------------------------------------------------------------------
data "aws_elasticache_replication_group" "rate_limit" {
  replication_group_id = "${local.prefix}-valkey"
}

# Valkey connection for every rate-limiting plugin (this global one and the partners' own)
locals {
  rate_limit_redis = {
    host        = data.aws_elasticache_replication_group.rate_limit.primary_endpoint_address
    port        = "6379"
    password    = "{vault://env/ksys-redis-password}"
    ssl         = true
    ssl_verify  = true
    server_name = data.aws_elasticache_replication_group.rate_limit.primary_endpoint_address
    timeout     = 2000
    database    = 0
  }
}

# Shared counters across all data plane pods. Hybrid mode has no database, so the "cluster"
# policy is not available; "redis" uses the ElastiCache Valkey created by the infrastructure
# repository. The password is never stored in Konnect: the data planes resolve the vault
# reference from the KSYS_REDIS_PASSWORD environment variable (addons/kong).
resource "konnect_gateway_plugin_rate_limiting" "global" {
  control_plane_id = konnect_gateway_control_plane.this.id
  enabled          = true
  tags             = ["ksys", var.environment]

  config = {
    # Client IP set by CloudFront (x-ksys-client-ip), not spoofable by the client.
    limit_by            = "header"
    header_name         = "x-ksys-client-ip"
    second              = var.rate_limit_per_second
    minute              = var.rate_limit_per_minute
    policy              = "redis"
    fault_tolerant      = true
    hide_client_headers = false
    error_code          = 429
    error_message       = "Too many requests, please slow down"

    redis = local.rate_limit_redis
  }
}

resource "konnect_gateway_plugin_correlation_id" "global" {
  control_plane_id = konnect_gateway_control_plane.this.id
  enabled          = true
  tags             = ["ksys", var.environment]

  config = {
    header_name     = "X-Request-ID"
    generator       = "uuid#counter"
    echo_downstream = true
  }
}

resource "konnect_gateway_plugin_prometheus" "global" {
  control_plane_id = konnect_gateway_control_plane.this.id
  enabled          = true
  tags             = ["ksys", var.environment]

  config = {
    status_code_metrics     = true
    latency_metrics         = true
    bandwidth_metrics       = true
    upstream_health_metrics = true
    # Partner name (Kong consumer) on request metrics, for the partner dashboard and alerts
    # (addons/observability/monitoring). Only partners are consumers, so the extra label stays small.
    per_consumer = true
  }
}

# OpenTelemetry traces: one span tree per request, sent to the Collector in the cluster
# (addons/observability). The data planes must already run with tracing_instrumentations = all
# (addons/kong/values.yaml); without it Kong makes no spans and this plugin sends nothing.
resource "konnect_gateway_plugin_opentelemetry" "global" {
  control_plane_id = konnect_gateway_control_plane.this.id
  enabled          = true
  tags             = ["ksys", var.environment]

  config = {
    traces_endpoint = "http://otel-collector.observability.svc.cluster.local:4318/v1/traces"
    sampling_rate   = var.tracing_sampling_rate
    resource_attributes = {
      "service.name"           = "kong"
      "deployment.environment" = var.environment
    }
    # W3C traceparent to the services, so one partner call is one trace. No "extract": a caller's
    # own trace headers are ignored, so outsiders can't join our traces or force sampling.
    propagation = {
      default_format = "w3c"
      inject         = ["preserve"]
    }
    # Trace ID in the response, so a partner can quote it in a support ticket
    http_response_header_for_traceid = "X-Ksys-Trace-Id"
  }
}
