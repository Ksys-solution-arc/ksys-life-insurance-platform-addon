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

variable "partners" {
  description = <<-EOT
    External partners of the partner API (partners.<domain>), by name (also their Keycloak client
    ID in realm ksys-partners):
      cert_sha256           SHA-256 fingerprints of their client certificates (scripts/partner-pki.sh
                            prints them). Two during a rotation; remove one to revoke it.
      rate_limit_per_minute requests per minute for this partner
      api_key_version       raise by 1 to issue a new API key (the old one stops working)
      allowed_cidrs         IP ranges the partner may call from (plugin ksys-partner-ip);
                            empty = any IP
  EOT
  type = map(object({
    cert_sha256           = list(string)
    rate_limit_per_minute = optional(number, 60)
    api_key_version       = optional(number, 1)
    allowed_cidrs         = optional(list(string), [])
  }))
  default = {}

  validation {
    condition     = alltrue(flatten([for partner in var.partners : [for c in partner.allowed_cidrs : can(cidrhost(c, 0))]]))
    error_message = "allowed_cidrs: each entry must be a CIDR range, for example 203.0.113.0/24 (one address: 203.0.113.7/32)."
  }

  validation {
    condition = alltrue([
      for name, partner in var.partners : can(regex("^[a-z0-9][a-z0-9-]{1,40}$", name)) && length(partner.cert_sha256) > 0 && alltrue([for sha in partner.cert_sha256 : can(regex("^[0-9a-f]{64}$", sha))])
    ])
    error_message = "Partner names: lower-case letters, digits and -. Each partner needs at least one fingerprint: 64 lower-case hex characters, no colons (scripts/partner-pki.sh fingerprint <certificate>)."
  }

  validation {
    condition     = length(flatten([for partner in var.partners : partner.cert_sha256])) == length(distinct(flatten([for partner in var.partners : partner.cert_sha256])))
    error_message = "A certificate fingerprint can belong to one partner only."
  }
}

variable "partner_mask_fields" {
  description = "Partner API responses: JSON field => characters left visible at the end (0 = hide all), plugin ksys-pii-mask. Empty = no masking."
  type        = map(number)
  default     = {}

  validation {
    condition     = alltrue([for keep in values(var.partner_mask_fields) : keep >= 0 && keep <= 8 && floor(keep) == keep])
    error_message = "partner_mask_fields: each value is a whole number from 0 to 8."
  }
}

variable "partner_cert_warn_days" {
  description = "Partner API: add X-Ksys-Cert-Expires-In-Days once the partner's certificate has this many days or fewer left (plugin ksys-cert-expiry)"
  type        = number
  default     = 30
}

variable "tracing_sampling_rate" {
  description = "Share of requests Kong traces and sends to the OpenTelemetry Collector (0 to 1). Raise for a short while to debug."
  type        = number
  default     = 0.1

  validation {
    condition     = var.tracing_sampling_rate >= 0 && var.tracing_sampling_rate <= 1
    error_message = "tracing_sampling_rate must be between 0 and 1."
  }
}
