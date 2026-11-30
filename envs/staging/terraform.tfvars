env                        = "staging"
aws_region                 = "eu-north-1"
aws_account_id             = "953483531335"
github_repository          = "dimitrius-cy/zenith-platform"
github_oidc_subject_prefix = "repo:dimitrius-cy@352975265/zenith-platform@1477985802"
github_environment         = "staging"
ecr_repository_name        = "zenith/checkout"

# --- Network --------------------------------------------------------------------
# Isolated VPC in the same account (README, Key Decisions: account vs VPC isolation).
# Non-overlapping CIDR with prod (10.20/16), so peering/TGW stays possible.
# 2 AZs and a single NAT gateway: staging may lose egress in an AZ outage; saves ~$35/month per NAT.
vpc_cidr           = "10.30.0.0/16"
az_count           = 2
single_nat_gateway = true

# --- EKS ------------------------------------------------------------------------
# Same Kubernetes version as prod: staging must catch upgrade regressions first.
kubernetes_version = "1.37"

# 2 x t4g.medium (Graviton burstable, 2 vCPU / 4 GiB): the same controllers as
# prod with one replica each fit in ~1.5 vCPU / 2.6 GiB of requests. Two nodes
# (not one) so a node replacement does not take Karpenter and CoreDNS down together.
# Burstable is fine because staging is idle most of the day; sustained load would
# spend CPU credits (unlimited mode bills the surplus).
system_node_group = {
  instance_types = ["t4g.medium"]
  capacity_type  = "ON_DEMAND"
  min_size       = 2
  max_size       = 3
  desired_size   = 2
}

cluster_admin_principal_arns = {
  platform-admin = "arn:aws:iam::953483531335:user/admin"
}

# MOCK: TEST-NET-3 documentation range. Replace with the admin VPN egress CIDR before apply.
cluster_admin_cidrs = ["203.0.113.0/24"]

# Audit log only: enough to answer "who changed what", ~1/3 of the CloudWatch cost.
control_plane_log_types = ["audit"]
log_retention_days      = 14

# --- Edge (Cloudflare) ------------------------------------------------------------
cloudflare_zone_id   = "bf28391375c7be97200e254f426907c6"
cloudflare_zone_name = "dimitrius.org"

# First-level subdomain on purpose: Universal SSL does not cover checkout.staging.<zone>.
origin_hostnames = ["checkout-staging.dimitrius.org"]

# No zone ownership, no WAF, no SaaS, no rate limit in staging (README, "Staging: no WAF").
manage_cloudflare_zone = false

# --- Cost ---------------------------------------------------------------------------
# Expected run-rate ~$7/day; alerts at 80% and 100% of $12.
daily_budget_usd = 12

# --- Postgres (STUB, not provisioned) --------------------------------------------------
postgres = {
  host     = "checkout-db.staging.zenith.internal"
  port     = 5432
  database = "checkout"
  sslmode  = "require"
}
