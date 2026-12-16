terraform {
  required_version = "~> 1.17"

  required_providers {
    konnect = {
      source  = "kong/konnect"
      version = "~> 3.31"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.4"
    }
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }
}
