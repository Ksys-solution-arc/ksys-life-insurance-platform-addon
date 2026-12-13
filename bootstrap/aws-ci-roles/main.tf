# One-time bootstrap (AWS admin, from WSL): GitHub OIDC roles for THIS repository's Konnect CI.
#
#   ksys-platform-plan-<env>    pull requests        read-only: state, ElastiCache, Kong secrets
#   ksys-platform-apply-<env>   GitHub env <env>     write the Konnect state and ksys-<env>/kong/*
#                                                    secrets only; nothing else in AWS
#
# Reuses the GitHub OIDC provider and state buckets created by the infrastructure repository's
# backend/state-bootstrap. The Kong data planes themselves are deployed by Argo CD and need no
# CI access to the cluster.

terraform {
  required_version = "~> 1.17"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project    = "ksys-life-insurance"
      Stack      = "platform-ci-roles"
      ManagedBy  = "terraform"
      Repository = "${var.github_org}/${var.github_repo}"
    }
  }
}

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  envs       = toset(var.environments)
  repo       = "${var.github_org}/${var.github_repo}"
  sub_prefix = coalesce(var.github_oidc_subject_prefix, "repo:${local.repo}")
  oidc_host  = "token.actions.githubusercontent.com"

  state_bucket = { for env in local.envs : env => "arn:${local.partition}:s3:::${var.name_prefix}-tfstate-${env}-${local.account_id}" }
  state_key    = { for env in local.envs : env => "ksys-life/${env}/konnect.tfstate" }
  kong_secrets = { for env in local.envs : env => "arn:${local.partition}:secretsmanager:${var.aws_region}:${local.account_id}:secret:${var.name_prefix}-${env}/kong/*" }
  valkey       = { for env in local.envs : env => "arn:${local.partition}:elasticache:${var.aws_region}:${local.account_id}:replicationgroup:${var.name_prefix}-${env}-valkey" }
  kms_keys     = "arn:${local.partition}:kms:${var.aws_region}:${local.account_id}:key/*"
}

# ---------------------------------------------------------------------------------------------
# Trust
# ---------------------------------------------------------------------------------------------
data "aws_iam_policy_document" "plan_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = ["${local.sub_prefix}:pull_request"]
    }
  }
}

data "aws_iam_policy_document" "apply_trust" {
  for_each = local.envs

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = ["${local.sub_prefix}:environment:${each.key}"]
    }
  }
}

# ---------------------------------------------------------------------------------------------
# Permissions
# ---------------------------------------------------------------------------------------------
data "aws_iam_policy_document" "read" {
  for_each = local.envs

  statement {
    sid       = "ListStateBucket"
    actions   = ["s3:ListBucket"]
    resources = [local.state_bucket[each.key]]

    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["ksys-life/${each.key}/konnect.tfstate*"]
    }
  }

  statement {
    sid       = "ReadKonnectState"
    actions   = ["s3:GetObject"]
    resources = ["${local.state_bucket[each.key]}/${local.state_key[each.key]}"]
  }

  statement {
    sid       = "ReadKongSecrets"
    actions   = ["secretsmanager:DescribeSecret", "secretsmanager:GetSecretValue", "secretsmanager:GetResourcePolicy"]
    resources = [local.kong_secrets[each.key]]
  }

  statement {
    sid       = "LookUpValkey"
    actions   = ["elasticache:DescribeReplicationGroups"]
    resources = [local.valkey[each.key]]
  }

  statement {
    sid       = "LookUpKmsAlias"
    actions   = ["kms:ListAliases"]
    resources = ["*"] # ListAliases has no resource-level permissions
  }

  statement {
    sid       = "DescribeKmsKeys"
    actions   = ["kms:DescribeKey"]
    resources = [local.kms_keys]
  }

  statement {
    sid       = "DecryptKongSecrets"
    actions   = ["kms:Decrypt"]
    resources = [local.kms_keys]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["secretsmanager.${var.aws_region}.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "write" {
  for_each = local.envs

  statement {
    sid       = "WriteKonnectStateAndLock"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${local.state_bucket[each.key]}/${local.state_key[each.key]}", "${local.state_bucket[each.key]}/${local.state_key[each.key]}.tflock"]
  }

  statement {
    sid = "ManageKongSecrets"
    actions = [
      "secretsmanager:CreateSecret",
      "secretsmanager:PutSecretValue",
      "secretsmanager:UpdateSecret",
      "secretsmanager:DeleteSecret",
      "secretsmanager:RestoreSecret",
      "secretsmanager:TagResource",
      "secretsmanager:UntagResource",
    ]
    resources = [local.kong_secrets[each.key]]
  }

  statement {
    sid       = "EncryptKongSecrets"
    actions   = ["kms:GenerateDataKey", "kms:Encrypt"]
    resources = [local.kms_keys]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["secretsmanager.${var.aws_region}.amazonaws.com"]
    }
  }
}

# ---------------------------------------------------------------------------------------------
# Roles
# ---------------------------------------------------------------------------------------------
resource "aws_iam_role" "plan" {
  for_each             = local.envs
  name                 = "${var.name_prefix}-platform-plan-${each.key}"
  description          = "GitHub Actions (${local.repo}): Konnect terraform plan for ${each.key} on pull requests"
  assume_role_policy   = data.aws_iam_policy_document.plan_trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy" "plan" {
  for_each = local.envs
  name     = "konnect-read"
  role     = aws_iam_role.plan[each.key].id
  policy   = data.aws_iam_policy_document.read[each.key].json
}

resource "aws_iam_role" "apply" {
  for_each             = local.envs
  name                 = "${var.name_prefix}-platform-apply-${each.key}"
  description          = "GitHub Actions (${local.repo}): Konnect terraform apply for ${each.key} (environment ${each.key} only)"
  assume_role_policy   = data.aws_iam_policy_document.apply_trust[each.key].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy" "apply_read" {
  for_each = local.envs
  name     = "konnect-read"
  role     = aws_iam_role.apply[each.key].id
  policy   = data.aws_iam_policy_document.read[each.key].json
}

resource "aws_iam_role_policy" "apply_write" {
  for_each = local.envs
  name     = "konnect-write"
  role     = aws_iam_role.apply[each.key].id
  policy   = data.aws_iam_policy_document.write[each.key].json
}
