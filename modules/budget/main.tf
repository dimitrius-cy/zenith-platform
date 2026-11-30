# Daily cost guardrail (COST_NOTES.md, "Daily budget guardrail").
#
# AWS Budgets evaluates spend for the environment (cost allocation tag
# Environment=<env>) per day and notifies an SNS topic and e-mail when actual
# spend crosses the thresholds. The SNS topic is the hook for automation: the
# "pause prod deploys" toggle is the GitHub variable PROD_DEPLOY_FREEZE, which
# the on-call flips today and which a small subscriber (Lambda -> GitHub API)
# would flip automatically next.

data "aws_caller_identity" "current" {}

# Budgets can only publish to an encrypted topic if the key policy lets
# budgets.amazonaws.com use the key; the AWS managed aws/sns key cannot be edited.
data "aws_iam_policy_document" "sns_key" {
  statement {
    sid       = "AccountAdmin"
    actions   = ["kms:*"]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
  }

  statement {
    sid       = "BudgetsPublish"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey*"]
    resources = ["*"]

    principals {
      type        = "Service"
      identifiers = ["budgets.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_kms_key" "sns" {
  description             = "${var.name}: cost alert topic"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.sns_key.json
  tags                    = var.tags
}

resource "aws_sns_topic" "cost_alerts" {
  name              = "${var.name}-cost-alerts"
  kms_master_key_id = aws_kms_key.sns.arn
  tags              = var.tags
}

data "aws_iam_policy_document" "cost_alerts" {
  statement {
    sid       = "BudgetsPublish"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.cost_alerts.arn]

    principals {
      type        = "Service"
      identifiers = ["budgets.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_sns_topic_policy" "cost_alerts" {
  arn    = aws_sns_topic.cost_alerts.arn
  policy = data.aws_iam_policy_document.cost_alerts.json
}

resource "aws_budgets_budget" "daily" {
  name         = "${var.name}-daily-cost"
  budget_type  = "COST"
  limit_amount = format("%.2f", var.daily_limit_usd)
  limit_unit   = "USD"
  time_unit    = "DAILY"

  # Requires Environment to be activated as a cost allocation tag (one-time, README).
  cost_filter {
    name   = "TagKeyValue"
    values = [format("user:Environment$%s", var.env)]
  }

  # Daily budgets support ACTUAL thresholds only (no forecast within a day).
  dynamic "notification" {
    for_each = var.alert_threshold_percents

    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value
      threshold_type             = "PERCENTAGE"
      notification_type          = "ACTUAL"
      subscriber_sns_topic_arns  = [aws_sns_topic.cost_alerts.arn]
      subscriber_email_addresses = var.alert_emails
    }
  }

  depends_on = [aws_sns_topic_policy.cost_alerts]
}
