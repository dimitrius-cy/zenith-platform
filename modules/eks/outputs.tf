output "cluster_name" {
  value = module.eks.cluster_name
}

output "cluster_arn" {
  value = module.eks.cluster_arn
}

output "cluster_endpoint" {
  value = module.eks.cluster_endpoint
}

output "oidc_provider_arn" {
  description = "Input for every IRSA trust policy (e.g. modules/assets)."
  value       = module.eks.oidc_provider_arn
}

output "node_security_group_id" {
  value = module.eks.node_security_group_id
}

# Values the Argo CD platform apps need (gitops/platform/*/values-<env>.yaml).
output "gitops_values" {
  description = "Role ARNs and names to copy into the gitops values files."
  value = {
    karpenter_controller_role_arn       = module.karpenter.iam_role_arn
    karpenter_node_role_name            = module.karpenter.node_iam_role_name
    karpenter_interruption_queue        = module.karpenter.queue_name
    lb_controller_role_arn              = module.lb_controller_irsa.arn
    external_secrets_role_arn           = module.external_secrets_irsa.arn
    cluster_name                        = module.eks.cluster_name
    vpc_cni_role_arn                    = module.vpc_cni_irsa.arn
    eks_managed_node_group_iam_role_arn = module.eks.eks_managed_node_groups["system"].iam_role_arn
  }
}
