# Cloudflare for SaaS: merchants serve checkout on their own domain.
#
# Merchant onboarding:
#   1. We create a custom hostname (below). Cloudflare returns an ownership TXT record.
#   2. The merchant adds that TXT record and a CNAME
#        pay.merchant.com  CNAME  <cname_target>   (customers.dimitrius.org)
#   3. Cloudflare validates over HTTP (DCV) and issues a DV certificate for
#      pay.merchant.com at the edge. The merchant never handles a certificate.
#   4. Traffic for pay.merchant.com is routed to the fallback origin
#      (saas-origin.dimitrius.org, a proxied CNAME to the prod ALB managed by external-dns).
#
# Origin TLS for SaaS traffic: by default Cloudflare sends SNI and Host = the
# merchant hostname to the origin. Full (strict) would require the ALB to hold a
# certificate for every merchant domain, which does not scale (ALB certificate
# quota). SaaS traffic therefore uses "Full" (encrypted, certificate not
# hostname-validated) via a configuration rule, and origin authenticity comes
# from the Cloudflare-only security group. Next step: Authenticated Origin Pulls
# (mTLS, ALB verify mode) so even a spoofed Cloudflare IP cannot reach the ALB.

locals {
  saas_enabled = var.saas != null
}

resource "cloudflare_dns_record" "saas_cname_target" {
  count = local.saas_enabled ? 1 : 0

  zone_id = var.zone_id
  name    = var.saas.cname_target
  type    = "CNAME"
  content = var.saas.fallback_origin
  ttl     = 1 # automatic (proxied)
  proxied = true
  comment = "Merchants CNAME their checkout hostname here (Terraform)"
}

resource "cloudflare_custom_hostname_fallback_origin" "this" {
  count = local.saas_enabled ? 1 : 0

  zone_id = var.zone_id
  origin  = var.saas.fallback_origin
}

# Stub merchant (Part 2: "stub one merchant hostname with a cert").
resource "cloudflare_custom_hostname" "merchant" {
  for_each = local.saas_enabled ? toset(var.saas.merchant_hostnames) : toset([])

  zone_id  = var.zone_id
  hostname = each.value

  ssl = {
    method = "http" # DCV over HTTP once the merchant's CNAME points at us
    type   = "dv"
    settings = {
      min_tls_version = "1.2"
      tls_1_3         = "on"
      http2           = "on"
    }
  }

  depends_on = [cloudflare_custom_hostname_fallback_origin.this]
}

resource "cloudflare_ruleset" "saas_origin_ssl" {
  count = local.saas_enabled && var.manage_zone ? 1 : 0

  zone_id     = var.zone_id
  name        = "zenith configuration rules"
  description = "Origin TLS mode for merchant custom hostnames"
  kind        = "zone"
  phase       = "http_config_settings"

  rules = [
    {
      description       = "Merchant hostnames: Full (origin cert cannot match every merchant domain)"
      expression        = format("not (http.host contains %q)", var.zone_name)
      action            = "set_config"
      action_parameters = { ssl = "full" }
      enabled           = true
    }
  ]
}
