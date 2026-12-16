output "control_plane_id" {
  description = "Konnect control plane ID (Konnect > API Gateway)"
  value       = module.gateway.control_plane_id
}

output "control_plane_name" {
  description = "Konnect control plane name"
  value       = module.gateway.control_plane_name
}

output "control_plane_endpoint" {
  description = "Endpoint the data planes connect to"
  value       = module.gateway.control_plane_endpoint
}

output "aws_secrets" {
  description = "Secrets the Kong data plane reads through External Secrets"
  value = {
    cluster_cert = module.gateway.cluster_cert_secret
    endpoints    = module.gateway.konnect_endpoints_secret
  }
}

output "routes" {
  description = "Path -> upstream Kubernetes service"
  value       = module.gateway.routes
}

output "partner_api" {
  description = "Partner API address, token URL and API key secrets (null without partners)"
  value       = module.gateway.partner_api
}
