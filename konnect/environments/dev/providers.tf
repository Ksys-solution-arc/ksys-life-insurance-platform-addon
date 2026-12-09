# Konnect: authenticates with a system account access token from the KONNECT_SPAT environment
# variable (GitHub secret KONNECT_SPAT in CI). Never put the token in a file.
provider "konnect" {
  server_url = var.konnect_server_url
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = "ksys-life-insurance"
      Environment = var.environment
      Stack       = "konnect"
      ManagedBy   = "terraform"
      Repository  = "Ksys-solution-arc/ksys-life-insurance-platform-addon"
    }
  }
}
