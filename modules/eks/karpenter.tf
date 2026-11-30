# Karpenter AWS-side resources: controller role, node role (+ access entry),
# SQS interruption queue and the EventBridge rules feeding it. The Helm chart,
# EC2NodeClass and NodePools are delivered by Argo CD (gitops/platform/karpenter).

module "karpenter" {
  source  = "terraform-aws-modules/eks/aws//modules/karpenter"
  version = "21.30.2"

  cluster_name = module.eks.cluster_name

  # Deterministic names: the Argo CD values files reference them.
  iam_role_name            = "${var.name}-karpenter-controller"
  iam_role_use_name_prefix = false

  # IRSA instead of EKS Pod Identity, to keep one in-cluster identity mechanism
  # across the platform. The module only knows Pod Identity, so its trust
  # statement (Sid "PodIdentity") is replaced by an IRSA statement with the same Sid.
  create_pod_identity_association           = false
  iam_role_override_assume_policy_documents = [data.aws_iam_policy_document.karpenter_irsa.json]

  node_iam_role_name              = "${var.name}-karpenter-node"
  node_iam_role_use_name_prefix   = false
  node_iam_role_attach_cni_policy = false
  node_iam_role_additional_policies = {
    # Session Manager instead of SSH: no key pairs, no port 22.
    ssm = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
  }

  queue_name = "${var.name}-karpenter"

  tags = var.tags
}

data "aws_iam_policy_document" "karpenter_irsa" {
  statement {
    # Same Sid as the module's statement on purpose: override_policy_documents
    # replaces statements by Sid, so Pod Identity trust is removed entirely.
    sid     = "PodIdentity"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [module.eks.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${module.eks.oidc_provider}:sub"
      values   = ["system:serviceaccount:kube-system:karpenter"]
    }

    condition {
      test     = "StringEquals"
      variable = "${module.eks.oidc_provider}:aud"
      values   = ["sts.amazonaws.com"]
    }
  }
}
