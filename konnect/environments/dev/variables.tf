variable "environment" {
  description = "dev or prod"
  type        = string
}

variable "aws_region" {
  description = "Region of the environment's AWS resources"
  type        = string
  default     = "us-east-1"
}

variable "konnect_server_url" {
  description = "Konnect API for your organization's region (US: https://us.api.konghq.com)"
  type        = string
  default     = "https://us.api.konghq.com"
}

variable "domain_name" {
  description = "Same domain_name as the infrastructure environment"
  type        = string
}

variable "app_namespace" {
  description = "Kubernetes namespace of the KSYS services"
  type        = string
  default     = "ksys"
}

variable "frontend_service_name" {
  description = "Kubernetes Service that serves the portal pages"
  type        = string
  default     = "frontend"
}

variable "frontend_service_port" {
  description = "Port of the frontend Service"
  type        = number
  default     = 80
}

variable "api_token_check" {
  description = "Require a Keycloak access token on /api/* (turn on after the portals send tokens)"
  type        = bool
  default     = false
}

variable "rate_limit_per_second" {
  description = "Requests per second per client IP"
  type        = number
}

variable "rate_limit_per_minute" {
  description = "Requests per minute per client IP"
  type        = number
}

variable "partners" {
  description = "Partner API partners: certificate fingerprints, rate limit, API key version (modules/gateway/variables.tf)"
  type = map(object({
    cert_sha256           = list(string)
    rate_limit_per_minute = optional(number, 60)
    api_key_version       = optional(number, 1)
    allowed_cidrs         = optional(list(string), [])
  }))
  default = {}
}

variable "partner_mask_fields" {
  description = "Partner API: JSON fields to mask in responses (modules/gateway/variables.tf)"
  type        = map(number)
  default     = {}
}

variable "partner_cert_warn_days" {
  description = "Partner API: certificate expiry warning, in days (modules/gateway/variables.tf)"
  type        = number
  default     = 30
}
