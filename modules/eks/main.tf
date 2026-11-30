# EKS cluster for one environment.
#
# Split of responsibility (README, Key Decisions):
#   Terraform  -> AWS side: control plane, the managed "system" node group, IAM
#                 (IRSA roles), Karpenter's SQS queue and node role, access entries.
#   Argo CD    -> everything inside the cluster: controllers (Helm), Karpenter
#                 NodePools, the checkout service. Terraform has no kubernetes or
#                 helm provider, so `plan` never needs a reachable cluster.
#
# Capacity model:
#   - Managed node group "system": fixed, small, tainted CriticalAddonsOnly. It
#     runs what must exist before Karpenter can add nodes (Karpenter itself,
#     CoreDNS, Argo CD, controllers).
#   - Karpenter: all workload capacity, scaled out per pending pod.

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "21.30.2"

  name               = var.name
  kubernetes_version = var.kubernetes_version

  vpc_id     = var.vpc_id
  subnet_ids = var.private_subnet_ids

  # CI never talks to the API server (Argo CD pulls from Git; the CI health gate
  # checks the service from outside), so prod can be private-only: admins reach
  # it from inside the VPC (CloudShell VPC environment or SSM). Staging keeps an
  # IAM-authenticated public endpoint limited to admin CIDRs for convenience.
  endpoint_private_access      = true
  endpoint_public_access       = var.endpoint_public_access
  endpoint_public_access_cidrs = var.endpoint_public_access ? var.endpoint_public_access_cidrs : null

  # Access entries only (no aws-auth ConfigMap). Nobody is admin implicitly:
  # the identity that runs `terraform apply` gets no cluster access unless listed below.
  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = false
  access_entries                           = local.access_entries

  # IRSA: the cluster's OIDC provider is what the assets reader and every
  # controller role trust (modules/assets, iam.tf).
  enable_irsa = true

  deletion_protection = var.deletion_protection

  # Kubernetes Secrets are envelope-encrypted with a KMS key the module creates.
  # (encryption_config defaults to resources = ["secrets"])

  enabled_log_types                      = var.control_plane_log_types
  cloudwatch_log_group_retention_in_days = var.control_plane_log_retention_days

  addons = {
    vpc-cni = {
      # Must exist before nodes join or they never become Ready.
      before_compute           = true
      service_account_role_arn = module.vpc_cni_irsa.arn
      configuration_values = jsonencode({
        # NetworkPolicy enforcement by the VPC CNI agent (gitops: default-deny in checkout).
        enableNetworkPolicy = "true"
        env = {
          # /28 prefixes per ENI: many more pods per node on small instances.
          ENABLE_PREFIX_DELEGATION = "true"
          WARM_PREFIX_TARGET       = "1"
        }
      })
    }
    kube-proxy = {}
    coredns    = {}
  }

  eks_managed_node_groups = {
    system = {
      ami_type       = "AL2023_ARM_64_STANDARD"
      instance_types = var.system_node_group.instance_types
      capacity_type  = var.system_node_group.capacity_type

      min_size     = var.system_node_group.min_size
      max_size     = var.system_node_group.max_size
      desired_size = var.system_node_group.desired_size

      labels = {
        "zenith.io/pool" = "system"
      }

      # Only pods that tolerate this taint (platform controllers) land here.
      # Workloads have no toleration, stay Pending, and Karpenter provisions for them.
      taints = {
        critical_addons_only = {
          key    = "CriticalAddonsOnly"
          value  = "true"
          effect = "NO_SCHEDULE"
        }
      }

      # The CNI permissions live on the aws-node IRSA role, not on every node.
      iam_role_attach_cni_policy = false

      update_config = {
        max_unavailable = 1
      }
    }
  }

  # Karpenter selects the node security group by this tag (EC2NodeClass in gitops/).
  node_security_group_tags = {
    "karpenter.sh/discovery" = var.name
  }

  tags = var.tags
}

locals {
  admin_entries = {
    for name, arn in var.admin_principal_arns : "admin-${name}" => {
      principal_arn = arn
      policy_associations = {
        admin = {
          policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = { type = "cluster" }
        }
      }
    }
  }

  # No entry for CI: deploys are Git commits that Argo CD pulls, so the GitHub
  # deploy roles have no Kubernetes access at all (pull-based GitOps).
  access_entries = local.admin_entries
}
