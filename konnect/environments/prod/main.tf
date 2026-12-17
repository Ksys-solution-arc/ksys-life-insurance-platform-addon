# Konnect hybrid control plane + gateway configuration for this environment.
# dev and prod use this same file; only terraform.tfvars and backend.hcl differ.

module "gateway" {
  source = "../../modules/gateway"

  environment            = var.environment
  domain_name            = var.domain_name
  app_namespace          = var.app_namespace
  frontend_service_name  = var.frontend_service_name
  frontend_service_port  = var.frontend_service_port
  api_token_check        = var.api_token_check
  rate_limit_per_second  = var.rate_limit_per_second
  rate_limit_per_minute  = var.rate_limit_per_minute
  partners               = var.partners
  partner_mask_fields    = var.partner_mask_fields
  partner_cert_warn_days = var.partner_cert_warn_days
}
