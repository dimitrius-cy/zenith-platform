variable "name" {
  description = "Prefix, e.g. zenith-prod."
  type        = string
}

variable "zone_id" {
  description = "Cloudflare zone ID of zone_name."
  type        = string
}

variable "zone_name" {
  description = "Cloudflare zone, e.g. dimitrius.org."
  type        = string
}

variable "origin_hostnames" {
  description = "Hostnames the ALB serves under this zone (first = certificate CN). Universal SSL covers only first-level subdomains, so use x.<zone>, not x.y.<zone>."
  type        = list(string)

  validation {
    condition     = length(var.origin_hostnames) >= 1
    error_message = "At least one origin hostname is required."
  }
}

variable "vpc_id" {
  type = string
}

variable "vpc_cidr" {
  description = "ALB egress is limited to this CIDR."
  type        = string
}

variable "manage_zone" {
  description = "Own the zone-wide settings and rulesets (exactly one environment per zone: prod)."
  type        = bool
  default     = false
}

variable "waf_managed_rulesets" {
  description = "Cloudflare managed rulesets to execute (requires Pro+ for the defaults)."
  type = list(object({
    id   = string
    name = string
  }))
  default = []
}

variable "waf_excluded_hostnames" {
  description = "Hostnames on the zone that skip the managed WAF (staging)."
  type        = list(string)
  default     = []
}

variable "checkout_rate_limit" {
  description = "Per-IP rate limit for the checkout API path; null disables it."
  type = object({
    path                = string
    period              = number
    requests_per_period = number
    mitigation_timeout  = number
  })
  default = null
}

variable "saas" {
  description = "Cloudflare for SaaS settings; null disables custom hostnames."
  type = object({
    fallback_origin    = string       # proxied record pointing at the ALB (external-dns)
    cname_target       = string       # what merchants CNAME to
    merchant_hostnames = list(string) # custom hostnames to provision
  })
  default = null
}

variable "tags" {
  type    = map(string)
  default = {}
}
