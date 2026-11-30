variable "name" {
  description = "Prefix, e.g. zenith-prod."
  type        = string
}

variable "env" {
  description = "Value of the Environment cost allocation tag to filter on."
  type        = string
}

variable "daily_limit_usd" {
  description = "Daily spend (USD) the thresholds are relative to."
  type        = number

  validation {
    condition     = var.daily_limit_usd > 0
    error_message = "daily_limit_usd must be positive."
  }
}

variable "alert_threshold_percents" {
  description = "Actual-spend thresholds, in percent of the daily limit."
  type        = list(number)
  default     = [80, 100]
}

variable "alert_emails" {
  description = "E-mail recipients. Pass via TF_VAR_alert_emails or an untracked *.auto.tfvars; addresses are not committed."
  type        = list(string)
  default     = []
}

variable "tags" {
  type    = map(string)
  default = {}
}
