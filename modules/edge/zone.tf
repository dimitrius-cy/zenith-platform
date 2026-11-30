# Zone-wide Cloudflare configuration. Created only where manage_zone = true (prod).

locals {
  zone_count = var.manage_zone ? 1 : 0

  # WAF applies to every hostname on the zone (including SaaS custom hostnames)
  # except the ones listed, i.e. staging.
  waf_expression = length(var.waf_excluded_hostnames) == 0 ? "true" : format(
    "not (http.host in {%s})",
    join(" ", [for h in var.waf_excluded_hostnames : format("%q", h)]),
  )
}

# --- TLS / HTTPS everywhere ------------------------------------------------------

resource "cloudflare_zone_setting" "tls" {
  for_each = var.manage_zone ? {
    ssl                      = "strict" # Full (strict): Cloudflare validates the origin (ACM) certificate
    always_use_https         = "on"     # 301 every http:// request to https://
    automatic_https_rewrites = "on"
    min_tls_version          = "1.2"
    tls_1_3                  = "on"
  } : {}

  zone_id    = var.zone_id
  setting_id = each.key
  value      = each.value
}

resource "cloudflare_zone_setting" "hsts" {
  count = local.zone_count

  zone_id    = var.zone_id
  setting_id = "security_header"
  value = {
    strict_transport_security = {
      enabled            = true
      max_age            = 31536000
      include_subdomains = true
      preload            = false # preload is hard to undo; revisit once every subdomain is HTTPS-only for months
      nosniff            = true
    }
  }
}

# --- WAF managed rules -----------------------------------------------------------
# Cloudflare Managed Ruleset + OWASP Core Ruleset. Both need the Pro plan or
# higher; dimitrius.org is on Free, where only the auto-deployed "Free Managed
# Ruleset" exists, so this resource is plan-only here (README, "Mocks").

resource "cloudflare_ruleset" "waf_managed" {
  count = var.manage_zone && length(var.waf_managed_rulesets) > 0 ? 1 : 0

  zone_id     = var.zone_id
  name        = "zenith managed WAF"
  description = "Managed WAF rulesets for prod and merchant hostnames; staging excluded"
  kind        = "zone"
  phase       = "http_request_firewall_managed"

  rules = [
    for rs in var.waf_managed_rulesets : {
      description       = "Execute ${rs.name}"
      expression        = local.waf_expression
      action            = "execute"
      action_parameters = { id = rs.id }
      enabled           = true
    }
  ]
}

# --- Rate limiting on the checkout API (card-testing / abuse) ---------------------

resource "cloudflare_ruleset" "rate_limit" {
  count = var.manage_zone && var.checkout_rate_limit != null ? 1 : 0

  zone_id     = var.zone_id
  name        = "zenith rate limits"
  description = "Per-IP rate limit on the checkout API"
  kind        = "zone"
  phase       = "http_ratelimit"

  rules = [
    {
      description = "Checkout API: ${var.checkout_rate_limit.requests_per_period} req / ${var.checkout_rate_limit.period}s per IP"
      expression  = format("(http.request.uri.path eq %q)", var.checkout_rate_limit.path)
      action      = "block"
      ratelimit = {
        characteristics     = ["cf.colo.id", "ip.src"]
        period              = var.checkout_rate_limit.period
        requests_per_period = var.checkout_rate_limit.requests_per_period
        mitigation_timeout  = var.checkout_rate_limit.mitigation_timeout
      }
      enabled = true
    }
  ]
}

# --- Caching (COST_NOTES.md, "Asset caching") -------------------------------------

resource "cloudflare_ruleset" "cache" {
  count = local.zone_count

  zone_id     = var.zone_id
  name        = "zenith cache rules"
  description = "Cache fingerprinted assets at the edge; never cache the API"
  kind        = "zone"
  phase       = "http_request_cache_settings"

  rules = [
    {
      description = "Static assets: fingerprinted file names, safe to cache for 30 days"
      expression  = "starts_with(http.request.uri.path, \"/assets/\")"
      action      = "set_cache_settings"
      action_parameters = {
        cache = true
        edge_ttl = {
          mode    = "override_origin"
          default = 2592000
        }
        browser_ttl = {
          mode = "respect_origin"
        }
      }
      enabled = true
    },
    {
      description       = "API responses are per-request and may carry customer data"
      expression        = "starts_with(http.request.uri.path, \"/api/\")"
      action            = "set_cache_settings"
      action_parameters = { cache = false }
      enabled           = true
    },
  ]
}
