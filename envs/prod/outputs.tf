output "cluster_name" {
  value = module.platform.cluster_name
}

output "cluster_endpoint" {
  value = module.platform.cluster_endpoint
}

output "deploy_role_arn" {
  value = module.platform.deploy_role_arn
}

output "cost_alerts_topic_arn" {
  value = module.platform.cost_alerts_topic_arn
}

output "merchant_ownership_verification" {
  value = module.platform.merchant_ownership_verification
}

output "gitops_values" {
  value = module.platform.gitops_values
}
