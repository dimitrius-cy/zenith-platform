output "cluster_name" {
  value = module.eks.cluster_name
}

output "cluster_endpoint" {
  value = module.eks.cluster_endpoint
}

output "deploy_role_arn" {
  description = "GitHub environment variable AWS_DEPLOY_ROLE_ARN."
  value       = module.deploy_role.arn
}

output "cost_alerts_topic_arn" {
  value = module.budget.sns_topic_arn
}

output "merchant_ownership_verification" {
  value = module.edge.merchant_ownership_verification
}

# Everything the gitops/ values files and overlays reference. After `apply`,
# compare with gitops/ (names are deterministic, so they already match).
output "gitops_values" {
  value = merge(module.eks.gitops_values, {
    checkout_role_arn     = module.assets.reader_role_arn
    assets_bucket         = module.assets.bucket_name
    certificate_arn       = module.edge.certificate_arn
    alb_security_group_id = module.edge.alb_security_group_id
    alb_log_bucket        = module.logs.bucket
    postgres_host         = var.postgres.host
    postgres_port         = var.postgres.port
    postgres_database     = var.postgres.database
    postgres_sslmode      = var.postgres.sslmode
  })
}
