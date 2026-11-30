# Edge for one environment: Cloudflare in front of the AWS ALB.
#
#   client --TLS--> Cloudflare (DNS, WAF, cache, SaaS certs) --TLS--> ALB (443 only) --> pods
#
# Per-environment resources (always):
#   - ACM certificate for the origin hostnames, validated via Cloudflare DNS.
#   - Security group for the ALB: 443 from Cloudflare IP ranges only, so nobody
#     can bypass the WAF by calling the ALB directly.
#
# Zone-wide resources (manage_zone = true, prod only):
#   staging and prod share the zone dimitrius.org, and Cloudflare allows one
#   ruleset per zone and phase. Zone settings, WAF, cache and rate limiting rules
#   are therefore owned by one root (prod). Staging is excluded from the WAF by
#   hostname. With a separate staging zone this coupling would go away (README).
#
# Records whose target is the ALB (checkout.<zone>, saas-origin.<zone>) are
# managed by external-dns from the Ingress, because the ALB is created by the
# AWS Load Balancer Controller and its DNS name is unknown to Terraform.

# --- Origin certificate (ACM) --------------------------------------------------

resource "aws_acm_certificate" "origin" {
  domain_name               = var.origin_hostnames[0]
  subject_alternative_names = slice(var.origin_hostnames, 1, length(var.origin_hostnames))
  validation_method         = "DNS"

  key_algorithm = "EC_prime256v1"

  lifecycle {
    create_before_destroy = true
  }

  tags = merge(var.tags, { Name = "${var.name}-origin" })
}

resource "cloudflare_dns_record" "acm_validation" {
  for_each = {
    for dvo in aws_acm_certificate.origin.domain_validation_options : dvo.domain_name => dvo
  }

  zone_id = var.zone_id
  name    = trimsuffix(each.value.resource_record_name, ".")
  type    = each.value.resource_record_type
  content = trimsuffix(each.value.resource_record_value, ".")
  ttl     = 60
  proxied = false # validation records must resolve to AWS, not to Cloudflare
  comment = "ACM validation for ${each.key} (${var.name}, Terraform)"
}

resource "aws_acm_certificate_validation" "origin" {
  certificate_arn         = aws_acm_certificate.origin.arn
  validation_record_fqdns = [for r in cloudflare_dns_record.acm_validation : r.name]
}

# --- Origin lock: ALB reachable from Cloudflare only ----------------------------

data "cloudflare_ip_ranges" "this" {}

# The AWS Load Balancer Controller attaches this group to the ALB
# (Ingress annotation alb.ingress.kubernetes.io/security-groups) and manages the
# ALB -> node rules itself (manage-backend-security-group-rules: "true").
resource "aws_security_group" "alb_origin" {
  name        = "${var.name}-alb-cloudflare-only"
  description = "HTTPS from Cloudflare edge only; no port 80"
  vpc_id      = var.vpc_id

  tags = merge(var.tags, { Name = "${var.name}-alb-cloudflare-only" })
}

resource "aws_vpc_security_group_ingress_rule" "https_from_cloudflare" {
  for_each = toset(data.cloudflare_ip_ranges.this.ipv4_cidrs)

  security_group_id = aws_security_group.alb_origin.id
  description       = "HTTPS from Cloudflare ${each.value}"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_egress_rule" "to_vpc" {
  security_group_id = aws_security_group.alb_origin.id
  description       = "ALB to targets inside the VPC only"
  ip_protocol       = "tcp"
  from_port         = 0
  to_port           = 65535
  cidr_ipv4         = var.vpc_cidr
}
