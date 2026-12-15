variable "environment" {
  description = "dev or prod"
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}

variable "domain_name" {
  description = "Customer portal domain served by the data planes (shown in Konnect as the proxy URL)"
  type        = string
}

variable "app_namespace" {
  description = "Kubernetes namespace of the KSYS services (app repository)"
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

variable "keycloak_namespace" {
  description = "Kubernetes namespace of Keycloak (keycloak repository)"
  type        = string
  default     = "keycloak"
}

variable "keycloak_service_name" {
  description = "Kubernetes Service of Keycloak"
  type        = string
  default     = "keycloak"
}

variable "keycloak_service_port" {
  description = "HTTP port of the Keycloak Service"
  type        = number
  default     = 8080
}

variable "api_token_check" {
  description = "Require a valid Keycloak access token (audience ksys-api) on every /api/* route. Turn on only after the portals send tokens."
  type        = bool
  default     = false
}

variable "rate_limit_per_second" {
  description = "Requests per second per client IP across all data planes"
  type        = number
}

variable "rate_limit_per_minute" {
  description = "Requests per minute per client IP across all data planes"
  type        = number
}

variable "data_plane_cert_validity_days" {
  description = "Validity of the data plane client certificate; Terraform renews it 30 days before expiry"
  type        = number
  default     = 365
}
