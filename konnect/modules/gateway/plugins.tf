# ---------------------------------------------------------------------------------------------
# 5. KSYS custom Lua plugins (plugins/<name>/handler.lua + schema.lua)
#
# Konnect streams each plugin's code to the data planes with the configuration, so no image or
# file changes are needed on the pods. Requirements:
#   - data planes run with custom_plugin_streaming_enabled = on (addons/kong/values.yaml); that
#     change must be live BEFORE this is applied, or the data planes reject the whole config
#   - the Lua uses no require(): streamed plugins run in Kong's strict untrusted_lua sandbox
#   - test before every change: python3 scripts/test-kong-plugins.py
#
#   plugin                        where                  phase          what it does
#   ksys-strip-internal-headers   every route (global)   access         removes X-Ksys-* and
#                                                                       X-Origin-Verify sent to services
#   ksys-partner-ip               partner APIs           access         partner IP not in its
#                                                                       allowed_cidrs -> 403
#   ksys-cert-expiry              partner APIs           header_filter  X-Ksys-Cert-Expires-In-Days
#   ksys-pii-mask                 partner APIs           response       masks partner_mask_fields
#   ksys-partner-audit            partner APIs           log            one JSON audit line per call
# ---------------------------------------------------------------------------------------------
locals {
  custom_plugins = toset([
    "ksys-strip-internal-headers",
    "ksys-partner-audit",
    "ksys-pii-mask",
    "ksys-partner-ip",
    "ksys-cert-expiry",
  ])

  # Partners with an IP list (the others are not restricted by IP)
  partner_ip_ranges = { for name, partner in var.partners : name => partner.allowed_cidrs if length(partner.allowed_cidrs) > 0 }
}

# The plugin code: uploaded once per control plane, streamed to every data plane
resource "konnect_gateway_custom_plugin_streaming" "ksys" {
  for_each = local.custom_plugins

  control_plane_id = konnect_gateway_control_plane.this.id
  name             = each.key
  schema           = file("${path.module}/plugins/${each.key}/schema.lua")
  handler          = file("${path.module}/plugins/${each.key}/handler.lua")
  tags             = ["ksys", var.environment, "custom-plugin"]
}

# 1. Remove internal headers a caller could fake, on every route
resource "konnect_gateway_custom_plugin" "strip_internal_headers" {
  control_plane_id = konnect_gateway_control_plane.this.id
  name             = "ksys-strip-internal-headers"
  enabled          = true
  tags             = ["ksys", var.environment]

  config = {
    prefixes    = ["x-ksys-"]
    keep        = ["x-ksys-client-ip"]
    also_remove = ["x-origin-verify"]
  }

  depends_on = [konnect_gateway_custom_plugin_streaming.ksys]
}

# 2. Audit line per partner request
resource "konnect_gateway_custom_plugin" "partner_audit" {
  for_each = local.partner_apis

  control_plane_id = konnect_gateway_control_plane.this.id
  name             = "ksys-partner-audit"
  enabled          = true
  tags             = ["ksys", var.environment, "partner"]

  config = {
    tag = "ksys_audit"
  }

  service = {
    id = konnect_gateway_service.partner[each.key].id
  }

  depends_on = [konnect_gateway_custom_plugin_streaming.ksys]
}

# 3. Mask personal data in partner responses (only when fields are configured)
resource "konnect_gateway_custom_plugin" "pii_mask" {
  for_each = length(var.partner_mask_fields) > 0 ? local.partner_apis : {}

  control_plane_id = konnect_gateway_control_plane.this.id
  name             = "ksys-pii-mask"
  enabled          = true
  tags             = ["ksys", var.environment, "partner"]

  config = {
    fields = var.partner_mask_fields
    mask   = "****"
  }

  service = {
    id = konnect_gateway_service.partner[each.key].id
  }

  depends_on = [konnect_gateway_custom_plugin_streaming.ksys]
}

# 4. Partner IP allow-list (only when at least one partner has allowed_cidrs)
resource "konnect_gateway_custom_plugin" "partner_ip" {
  for_each = length(local.partner_ip_ranges) > 0 ? local.partner_apis : {}

  control_plane_id = konnect_gateway_control_plane.this.id
  name             = "ksys-partner-ip"
  enabled          = true
  tags             = ["ksys", var.environment, "partner"]

  config = {
    partners  = local.partner_ip_ranges
    ip_header = "x-ksys-client-ip"
  }

  service = {
    id = konnect_gateway_service.partner[each.key].id
  }

  depends_on = [konnect_gateway_custom_plugin_streaming.ksys]
}

# 5. Certificate expiry warning header
resource "konnect_gateway_custom_plugin" "cert_expiry" {
  for_each = local.partner_apis

  control_plane_id = konnect_gateway_control_plane.this.id
  name             = "ksys-cert-expiry"
  enabled          = true
  tags             = ["ksys", var.environment, "partner"]

  config = {
    warn_days       = var.partner_cert_warn_days
    validity_header = "x-ksys-client-cert-validity"
  }

  service = {
    id = konnect_gateway_service.partner[each.key].id
  }

  depends_on = [konnect_gateway_custom_plugin_streaming.ksys]
}
