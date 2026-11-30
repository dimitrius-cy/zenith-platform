env                        = "prod"
aws_region                 = "eu-north-1"
aws_account_id             = "953483531335"
github_repository          = "dimitrius-cy/zenith-platform"
github_oidc_subject_prefix = "repo:dimitrius-cy@352975265/zenith-platform@1477985802"
github_environment         = "production"
ecr_repository_name        = "zenith/checkout"

# --- Network --------------------------------------------------------------------
# 3 AZs and one NAT gateway per AZ: losing an AZ must not take egress down for the others.
vpc_cidr           = "10.20.0.0/16"
az_count           = 3
single_nat_gateway = false

# --- EKS ------------------------------------------------------------------------
kubernetes_version = "1.37"

# Platform controllers only (Karpenter, CoreDNS, Argo CD, LB controller, External
# Secrets, external-dns, Argo Rollouts); workloads run on Karpenter nodes.
# 3 x m7g.large (Graviton, 2 vCPU / 8 GiB): one node per AZ, so an AZ loss
# leaves two nodes for the two Karpenter replicas; 8 GiB fits Argo CD's
# repo-server and application controller with headroom. On-demand: these must not be reclaimed.
system_node_group = {
  instance_types = ["m7g.large"]
  capacity_type  = "ON_DEMAND"
  min_size       = 3
  max_size       = 4
  desired_size   = 3
}

cluster_admin_principal_arns = {
  platform-admin = "arn:aws:iam::953483531335:user/admin"
}

# Private API endpoint only: CI never calls the cluster, admins work from inside
# the VPC (CloudShell VPC environment / SSM).
cluster_admin_cidrs = []

# All five control plane log types: prod incidents need scheduler and controller-manager history too.
control_plane_log_types = ["api", "audit", "authenticator", "controllerManager", "scheduler"]
log_retention_days      = 90

# --- Edge (Cloudflare) ------------------------------------------------------------
cloudflare_zone_id   = "bf28391375c7be97200e254f426907c6"
cloudflare_zone_name = "dimitrius.org"

# checkout.<zone>: public API. saas-origin.<zone>: fallback origin for merchant hostnames.
origin_hostnames = ["checkout.dimitrius.org", "saas-origin.dimitrius.org"]

# prod owns the zone-wide settings and rulesets (staging shares the zone).
manage_cloudflare_zone = true

# Needs Cloudflare Pro or higher; dimitrius.org is on Free (README, "Mocks").
waf_managed_rulesets = [
  { id = "efb7b8c949ac4650a09736fc376e9aee", name = "Cloudflare Managed Ruleset" },
  { id = "4814384a9e5d4991b9815dcfc25d2f1f", name = "Cloudflare OWASP Core Ruleset" },
]
waf_excluded_hostnames = ["checkout-staging.dimitrius.org"]

checkout_rate_limit = {
  path                = "/api/checkout"
  period              = 10
  requests_per_period = 50
  mitigation_timeout  = 10
}

saas = {
  fallback_origin = "saas-origin.dimitrius.org"
  cname_target    = "customers.dimitrius.org"
  # STUB merchant on a reserved .example domain (RFC 2606). A real merchant domain replaces it at onboarding.
  merchant_hostnames = ["pay.acme-merchant.example"]
}

# --- Cost ---------------------------------------------------------------------------
# Expected run-rate ~$20/day (COST_NOTES.md); alerts at 80% and 100% of $40.
daily_budget_usd = 40

# --- Postgres (STUB, not provisioned) --------------------------------------------------
postgres = {
  host     = "checkout-db.prod.zenith.internal"
  port     = 5432
  database = "checkout"
  sslmode  = "verify-full"
}
