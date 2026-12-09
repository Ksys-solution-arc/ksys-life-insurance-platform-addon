output "plan_role_arns" {
  description = "Repository variables KONNECT_PLAN_ROLE_ARN_DEV / KONNECT_PLAN_ROLE_ARN_PROD"
  value       = { for env, role in aws_iam_role.plan : env => role.arn }
}

output "apply_role_arns" {
  description = "Repository variables KONNECT_APPLY_ROLE_ARN_DEV / KONNECT_APPLY_ROLE_ARN_PROD"
  value       = { for env, role in aws_iam_role.apply : env => role.arn }
}

output "state_buckets" {
  description = "Repository variables TF_STATE_BUCKET_DEV / TF_STATE_BUCKET_PROD (same buckets as the infrastructure repo)"
  value       = { for env in local.envs : env => "${var.name_prefix}-tfstate-${env}-${local.account_id}" }
}
