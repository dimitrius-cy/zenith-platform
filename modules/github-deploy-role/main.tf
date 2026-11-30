# Deploy role for one GitHub environment (staging or production).
#
# Only jobs that declare `environment: <github_environment>` get a token whose
# `sub` is <subject prefix>:environment:<env>. GitHub issues that token only after the
# environment's protection rules pass (required reviewers = the manual approval
# gate). The approval gate is therefore enforced by IAM as well as by the
# workflow file: a job without the approval cannot assume this role.
#
# What the role can do (least privilege for a pull-based GitOps deploy):
#   - read the shared ECR repository: verify that the digest being promoted
#     exists and that ECR's scan reports no HIGH/CRITICAL findings.
# Nothing else. The deploy itself is a Git commit that Argo CD pulls; the role
# has no EKS or Kubernetes access, so a leaked CI token cannot touch a cluster.

data "aws_iam_policy_document" "trust" {
  statement {
    sid     = "GitHubEnvironment${title(var.github_environment)}"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [var.github_oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["${var.github_oidc_subject_prefix}:environment:${var.github_environment}"]
    }
  }
}

resource "aws_iam_role" "deploy" {
  name                 = var.name
  description          = "GitHub Actions deploy role, environment ${var.github_environment} of ${var.github_repository}"
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  max_session_duration = 3600
  tags                 = var.tags
}

data "aws_iam_policy_document" "deploy" {
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "ReadCheckoutImages"
    actions = [
      "ecr:BatchGetImage",
      "ecr:DescribeImages",
      "ecr:DescribeImageScanFindings",
      "ecr:GetDownloadUrlForLayer",
    ]
    resources = [var.ecr_repository_arn]
  }

}

resource "aws_iam_role_policy" "deploy" {
  name   = "gitops-deploy"
  role   = aws_iam_role.deploy.id
  policy = data.aws_iam_policy_document.deploy.json
}
