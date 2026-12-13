variable "aws_region" {
  description = "Region of the state buckets and secrets"
  type        = string
  default     = "us-east-1"
}

variable "name_prefix" {
  description = "Same prefix as the infrastructure repository (state buckets ksys-tfstate-<env>-<account>)"
  type        = string
  default     = "ksys"
}

variable "environments" {
  description = "Environments with a Konnect stack"
  type        = list(string)
  default     = ["dev", "prod"]
}

variable "github_org" {
  description = "GitHub organization (case-sensitive)"
  type        = string
  default     = "Ksys-solution-arc"
}

variable "github_repo" {
  description = "This repository (case-sensitive)"
  type        = string
  default     = "ksys-life-insurance-platform-addon"
}

variable "github_oidc_subject_prefix" {
  description = "OIDC subject start when the repository uses immutable subjects (gh api repos/<org>/<repo>/actions/oidc/customization/sub --jq .sub_claim_prefix); null = repo:<org>/<repo>"
  type        = string
  default     = null
}
