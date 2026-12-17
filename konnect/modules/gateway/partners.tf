# ---------------------------------------------------------------------------------------------
# 4. Partner API on partners.<domain> (only when var.partners has at least one partner)
#
#   partner ──mTLS──► CloudFront partners.<domain> (infrastructure repository)
#                     checks the certificate against the partner CA; no certificate or another
#                     CA: the TLS handshake fails. Passes the certificate's SHA-256 fingerprint
#                     as X-Ksys-Client-Cert-Sha256.
#             ──────► Kong, for each request, in this order:
#     1. pre-function    fingerprint in var.partners?      no  -> 403 (revoked or unknown)
#     2. key-auth        X-Api-Key header                   or
#        openid-connect  Authorization: Bearer <JWT> from Keycloak realm ksys-partners
#                        (signature, issuer, expiry, audience ksys-partner-api)
#                                                           no credential / bad token -> 401
#     3. rate-limiting   per partner (consumer), shared in Valkey           over limit -> 429
#     4. post-function   credential's partner == certificate's partner?     no  -> 403
#     5. upstream        GET /partner/v1/policies[/<id>] -> policy-service /api/policies[/<id>]
#                        GET /partner/v1/claims[/<id>]   -> claims-service /api/claims[/<id>]
#                        with header X-Ksys-Partner: <partner>
#   Anything else on partners.<domain> -> 404.
#
# Two routes per API: requests with "Authorization: Bearer ..." match the OAuth2 route (more
# header matches win), all others the API-key route. Each route has one authentication plugin.
# ---------------------------------------------------------------------------------------------
locals {
  partner_host   = "partners.${var.domain_name}"
  partner_realm  = "ksys-partners"
  partner_issuer = "https://${local.auth_host}/realms/${local.partner_realm}"

  partners_on = length(var.partners) > 0

  # Read-only partner APIs: path under /partner/v1/ => KSYS service and its path
  partner_apis = local.partners_on ? {
    policies = { service = "policy", path = "/api/policies" }
    claims   = { service = "claims", path = "/api/claims" }
  } : {}

  # Certificate fingerprint => partner. Several fingerprints per partner during a rotation.
  partner_by_cert = merge({}, [
    for name, partner in var.partners : { for sha in partner.cert_sha256 : sha => name }
  ]...)

  partner_cert_lua = join("\n", [for sha, name in local.partner_by_cert : "  [\"${sha}\"] = \"${name}\","])

  partner_routes = merge(
    {
      for key, api in local.partner_apis : "${key}-key" => {
        api     = key
        oauth   = false
        headers = { "x-ksys-viewer-host" = [local.partner_host] }
      }
    },
    {
      for key, api in local.partner_apis : "${key}-oauth" => {
        api   = key
        oauth = true
        headers = {
          "x-ksys-viewer-host" = [local.partner_host]
          "authorization"      = ["~*^[Bb]earer\\s+\\S+"]
        }
      }
    },
  )

  # 1. Certificate check (pre-function, before authentication)
  partner_cert_check_lua = <<-LUA
    local allowed = {
    ${local.partner_cert_lua}
    }
    -- CloudFront sends the SHA-256 fingerprint base64url-encoded; the list above is lower-case hex
    local b64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
    local function fingerprint_hex(v)
      local hex = string.gsub(v, ":", "")
      if #hex == 64 and not string.find(hex, "[^%x]") then return string.lower(hex) end
      v = string.gsub(v, "[+/=]", { ["+"] = "-", ["/"] = "_", ["="] = "" })
      local bits, nbits, out = 0, 0, {}
      for i = 1, #v do
        local c = string.find(b64, string.sub(v, i, i), 1, true)
        if not c then return nil end
        bits = bits * 64 + (c - 1)
        nbits = nbits + 6
        if nbits >= 8 then
          nbits = nbits - 8
          local p = 2 ^ nbits
          out[#out + 1] = string.format("%02x", math.floor(bits / p))
          bits = bits % p
        end
      end
      return table.concat(out)
    end
    local raw = kong.request.get_header("x-ksys-client-cert-sha256")
    if not raw or raw == "" then
      return kong.response.exit(403, { message = "Client certificate required" })
    end
    local sha = fingerprint_hex(raw)
    -- Saved for the partner audit log and the expiry warning (custom plugins)
    kong.ctx.shared.ksys_cert_sha256 = sha
    local partner = sha and allowed[sha]
    if not partner then
      kong.log.warn("partner certificate not allowed: ", raw, " (hex ", tostring(sha), ")")
      return kong.response.exit(403, { message = "Client certificate not allowed" })
    end
    kong.ctx.shared.ksys_cert_partner = partner
  LUA

  # 4. Credential and certificate must be the same partner (post-function, after authentication)
  partner_match_lua = <<-LUA
    local consumer = kong.client.get_consumer()
    local partner = kong.ctx.shared.ksys_cert_partner
    if not consumer or not partner or consumer.username ~= partner then
      return kong.response.exit(403, { message = "Credential does not belong to this certificate's partner" })
    end
    kong.service.request.set_header("X-Ksys-Partner", partner)
  LUA
}

resource "konnect_gateway_service" "partner" {
  for_each = local.partner_apis

  control_plane_id = konnect_gateway_control_plane.this.id
  name             = "partner-${each.key}"
  protocol         = "http"
  host             = "${local.services[each.value.service].host}.${var.app_namespace}.svc.cluster.local"
  port             = local.services[each.value.service].port
  path             = each.value.path
  retries          = 2
  connect_timeout  = 5000
  read_timeout     = 30000
  write_timeout    = 30000
  tags             = ["ksys", var.environment, "partner"]
}

resource "konnect_gateway_route" "partner" {
  for_each = local.partner_routes

  control_plane_id = konnect_gateway_control_plane.this.id
  name             = "partner-${each.key}"
  paths            = ["/partner/v1/${each.value.api}"]
  methods          = ["GET"]
  strip_path       = true
  protocols        = ["http", "https"]
  tags             = ["ksys", var.environment, "partner"]

  headers = each.value.headers

  service = {
    id = konnect_gateway_service.partner[each.value.api].id
  }
}

# Everything else on partners.<domain> (other paths, other methods): 404, never the portals
resource "konnect_gateway_route" "partner_other" {
  count = local.partners_on ? 1 : 0

  control_plane_id = konnect_gateway_control_plane.this.id
  name             = "partner-host-other"
  paths            = ["/"]
  strip_path       = false
  protocols        = ["http", "https"]
  tags             = ["ksys", var.environment, "partner"]

  headers = {
    "x-ksys-viewer-host" = [local.partner_host]
  }

  service = {
    id = konnect_gateway_service.partner["policies"].id
  }
}

resource "konnect_gateway_plugin_request_termination" "partner_other" {
  count = local.partners_on ? 1 : 0

  control_plane_id = konnect_gateway_control_plane.this.id
  enabled          = true
  tags             = ["ksys", var.environment, "partner"]

  config = {
    status_code = 404
    message     = "Not found"
  }

  route = {
    id = konnect_gateway_route.partner_other[0].id
  }
}

# 1. Certificate check: runs before authentication. Removing a fingerprint from var.partners
#    revokes that certificate at the next request after the apply.
resource "konnect_gateway_plugin_pre_function" "partner_cert" {
  for_each = local.partner_apis

  control_plane_id = konnect_gateway_control_plane.this.id
  enabled          = true
  tags             = ["ksys", var.environment, "partner"]

  config = {
    access = [local.partner_cert_check_lua]
  }

  service = {
    id = konnect_gateway_service.partner[each.key].id
  }
}

# 2a. API key (header X-Api-Key; never in the URL)
resource "konnect_gateway_plugin_key_auth" "partner" {
  for_each = { for key, route in local.partner_routes : key => route if !route.oauth }

  control_plane_id = konnect_gateway_control_plane.this.id
  enabled          = true
  tags             = ["ksys", var.environment, "partner"]

  config = {
    key_names        = ["x-api-key"]
    key_in_header    = true
    key_in_query     = false
    key_in_body      = false
    hide_credentials = true
    run_on_preflight = true
  }

  route = {
    id = konnect_gateway_route.partner[each.key].id
  }
}

# 2b. OAuth2 client credentials: the partner gets a token from Keycloak (realm ksys-partners,
#     its own client) and sends it as a bearer token. Kong checks the JWT signature with the
#     realm's published keys, the issuer, expiry and audience, then maps the token's client
#     (azp claim) to the Kong consumer of the same name.
resource "konnect_gateway_plugin_openid_connect" "partner" {
  for_each = { for key, route in local.partner_routes : key => route if route.oauth }

  control_plane_id = konnect_gateway_control_plane.this.id
  enabled          = true
  tags             = ["ksys", var.environment, "partner", "keycloak"]

  config = {
    issuer                  = local.partner_issuer
    issuers_allowed         = [local.partner_issuer]
    extra_jwks_uris         = ["${local.partner_issuer}/protocol/openid-connect/certs"]
    auth_methods            = ["bearer"]
    bearer_token_param_type = ["header"]
    audience_required       = ["ksys-partner-api"]
    consumer_claim          = ["azp"]
    consumer_by             = ["username"]
    upstream_headers_claims = ["azp", "iss"]
    upstream_headers_names  = ["X-Ksys-Partner-Client", "X-Ksys-Issuer"]
    display_errors          = false
    ssl_verify              = true
    redis                   = { ssl_verify = true }
    cluster_cache_redis     = { ssl_verify = true }
  }

  route = {
    id = konnect_gateway_route.partner[each.key].id
  }
}

# 4. The credential must belong to the partner whose certificate opened the connection
resource "konnect_gateway_plugin_post_function" "partner_match" {
  for_each = local.partner_apis

  control_plane_id = konnect_gateway_control_plane.this.id
  enabled          = true
  tags             = ["ksys", var.environment, "partner"]

  config = {
    access = [local.partner_match_lua]
  }

  service = {
    id = konnect_gateway_service.partner[each.key].id
  }
}

# ---------------------------------------------------------------------------------------------
# Partners: one Kong consumer each, with an API key (generated here, stored in Secrets Manager
# for handing over) and its own rate limit
# ---------------------------------------------------------------------------------------------
resource "konnect_gateway_consumer" "partner" {
  for_each = var.partners

  control_plane_id = konnect_gateway_control_plane.this.id
  username         = each.key
  tags             = ["ksys", var.environment, "partner"]
}

# Rotate the key: raise api_key_version for the partner (new key; the old one stops working)
resource "random_password" "partner_api_key" {
  for_each = var.partners

  length  = 48
  special = false

  keepers = {
    version = each.value.api_key_version
  }
}

resource "konnect_gateway_key_auth" "partner" {
  for_each = var.partners

  control_plane_id = konnect_gateway_control_plane.this.id
  consumer_id      = konnect_gateway_consumer.partner[each.key].id
  key              = random_password.partner_api_key[each.key].result
  tags             = ["ksys", var.environment, "partner", "v${each.value.api_key_version}"]
}

resource "aws_secretsmanager_secret" "partner_api_key" {
  #checkov:skip=CKV2_AWS_57:Rotated by Terraform (api_key_version), not by a rotation Lambda
  for_each = var.partners

  name                    = "${local.prefix}/kong/partner-api-keys/${each.key}"
  description             = "API key of partner ${each.key} for https://${local.partner_host} (header X-Api-Key)"
  kms_key_id              = data.aws_kms_alias.secrets.target_key_arn
  recovery_window_in_days = var.environment == "prod" ? 30 : 7
}

resource "aws_secretsmanager_secret_version" "partner_api_key" {
  for_each = var.partners

  secret_id     = aws_secretsmanager_secret.partner_api_key[each.key].id
  secret_string = random_password.partner_api_key[each.key].result
}

# 3. Per-partner limit. A consumer's own rate-limiting plugin replaces the global per-IP one
#    for that partner; counters are shared by all data planes in Valkey.
resource "konnect_gateway_plugin_rate_limiting" "partner" {
  for_each = var.partners

  control_plane_id = konnect_gateway_control_plane.this.id
  enabled          = true
  tags             = ["ksys", var.environment, "partner"]

  config = {
    limit_by            = "consumer"
    minute              = each.value.rate_limit_per_minute
    policy              = "redis"
    fault_tolerant      = true
    hide_client_headers = false
    error_code          = 429
    error_message       = "Partner rate limit reached, please slow down"
    redis               = local.rate_limit_redis
  }

  consumer = {
    id = konnect_gateway_consumer.partner[each.key].id
  }
}
