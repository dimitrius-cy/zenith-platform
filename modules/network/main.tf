# VPC for one EKS environment.
#
# Layout per AZ: one private /20 (nodes and pods; the VPC CNI gives every pod a
# VPC IP, so private subnets are large) and one public /24 (ALB and NAT only).
# Nothing but load balancers and NAT gateways lives in public subnets.

data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, var.az_count)

  # 10.x.0.0/20, 10.x.16.0/20, 10.x.32.0/20 private; 10.x.48.0/24, .49, .50 public.
  private_subnets = [for i, _ in local.azs : cidrsubnet(var.cidr, 4, i)]
  public_subnets  = [for i, _ in local.azs : cidrsubnet(var.cidr, 8, 48 + i)]
}

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "6.9.0"

  name = var.name
  cidr = var.cidr
  azs  = local.azs

  private_subnets = local.private_subnets
  public_subnets  = local.public_subnets

  enable_dns_hostnames = true
  enable_dns_support   = true

  # Prod: one NAT gateway per AZ, so losing an AZ does not cut egress for the others.
  # Staging: a single NAT gateway (~$35/month less); an AZ outage may take staging egress down.
  enable_nat_gateway     = true
  single_nat_gateway     = var.single_nat_gateway
  one_nat_gateway_per_az = !var.single_nat_gateway

  # Discovery tags: the AWS Load Balancer Controller places internet-facing ALBs in
  # "elb" subnets; Karpenter launches nodes into subnets tagged with the cluster name.
  public_subnet_tags = {
    "kubernetes.io/role/elb" = "1"
  }
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = "1"
    "karpenter.sh/discovery"          = var.cluster_name
  }

  # Flow logs go to the environment log bucket (S3 is far cheaper than CloudWatch Logs).
  enable_flow_log           = true
  flow_log_destination_type = "s3"
  flow_log_destination_arn  = var.flow_log_bucket_arn
  flow_log_traffic_type     = "ALL"
  flow_log_file_format      = "parquet"

  tags = var.tags
}

# Gateway endpoint: S3 traffic (image layers from ECR, assets bucket, logs) stays
# on the AWS network and skips NAT data-processing charges. Gateway endpoints are free.
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = module.vpc.vpc_id
  service_name      = "com.amazonaws.${data.aws_region.current.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = module.vpc.private_route_table_ids

  tags = merge(var.tags, { Name = "${var.name}-s3" })
}

data "aws_region" "current" {}
