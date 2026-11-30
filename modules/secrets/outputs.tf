output "secret_arns" {
  value = { for k, s in aws_secretsmanager_secret.this : k => s.arn }
}

output "secret_arn_pattern" {
  description = "Wildcard ARN covering every secret of this environment (for the External Secrets role)."
  value       = "arn:aws:secretsmanager:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:secret:zenith/${var.env}/*"
}

output "kms_key_arn" {
  value = aws_kms_key.secrets.arn
}

data "aws_region" "current" {}
data "aws_caller_identity" "current" {}
