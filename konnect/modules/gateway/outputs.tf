output "control_plane_id" {
  description = "Konnect control plane ID"
  value       = konnect_gateway_control_plane.this.id
}

output "control_plane_name" {
  description = "Konnect control plane name"
  value       = konnect_gateway_control_plane.this.name
}

output "control_plane_endpoint" {
  description = "Endpoint the data planes connect to"
  value       = konnect_gateway_control_plane.this.config.control_plane_endpoint
}

output "cluster_cert_secret" {
  description = "Secrets Manager secret with the data plane certificate and key"
  value       = aws_secretsmanager_secret.cluster_cert.name
}

output "konnect_endpoints_secret" {
  description = "Secrets Manager secret with the control plane and telemetry endpoints"
  value       = aws_secretsmanager_secret.konnect.name
}

output "routes" {
  description = "Path -> upstream Kubernetes service"
  value = merge(
    { for k, s in local.services : s.path => "${s.host}.${var.app_namespace}:${s.port}" },
    { "/" = "${var.frontend_service_name}.${var.app_namespace}:${var.frontend_service_port}" },
  )
}

output "partner_api" {
  description = "Partner API address and where each partner's API key is stored (null without partners)"
  value = local.partners_on ? {
    url               = "https://${local.partner_host}/partner/v1/"
    token_url         = "${local.partner_issuer}/protocol/openid-connect/token"
    api_key_secrets   = { for name, secret in aws_secretsmanager_secret.partner_api_key : name => secret.name }
    certificate_count = length(local.partner_by_cert)
  } : null
}
