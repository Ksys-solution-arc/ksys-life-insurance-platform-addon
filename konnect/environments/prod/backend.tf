# Same state bucket as the infrastructure repository, its own state file (see backend.hcl):
#   terraform init -backend-config=backend.hcl -backend-config="bucket=ksys-tfstate-prod-<account-id>"
terraform {
  backend "s3" {}
}
