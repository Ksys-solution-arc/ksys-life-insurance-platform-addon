# Dev only for now; add "prod" to environments (and terraform apply again) when prod is built.
aws_region   = "us-east-1"
name_prefix  = "ksys"
environments = ["dev"]
github_org   = "Ksys-solution-arc"
github_repo  = "ksys-life-insurance-platform-addon"

# If this repository uses immutable OIDC subjects, set its prefix (otherwise leave commented):
#   gh api repos/Ksys-solution-arc/ksys-life-insurance-platform-addon/actions/oidc/customization/sub --jq .sub_claim_prefix
github_oidc_subject_prefix = "repo:Ksys-solution-arc@366627928/ksys-life-insurance-platform-addon@1489812836"
