# Secrets Manager containers for one environment. Terraform creates the secret
# *names* and the KMS key only. Values are written out of band
# (`aws secretsmanager put-secret-value`), so no secret value ever appears in
# Git, in a plan or in Terraform state. External Secrets Operator syncs them into
# the cluster (gitops/apps/checkout/base/externalsecret.yaml).

resource "aws_kms_key" "secrets" {
  description             = "zenith ${var.env}: Secrets Manager secrets"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  tags                    = var.tags
}

resource "aws_kms_alias" "secrets" {
  name          = "alias/zenith-${var.env}-secrets"
  target_key_id = aws_kms_key.secrets.key_id
}

resource "aws_secretsmanager_secret" "this" {
  for_each = var.secrets

  name        = "zenith/${var.env}/${each.key}"
  description = each.value
  kms_key_id  = aws_kms_key.secrets.arn

  recovery_window_in_days = var.recovery_window_in_days

  tags = var.tags
}
