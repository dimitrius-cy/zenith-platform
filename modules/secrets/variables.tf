variable "env" {
  type = string
}

variable "secrets" {
  description = "Secret path (under zenith/<env>/) => description. Values are never managed here."
  type        = map(string)
}

variable "recovery_window_in_days" {
  description = "Days a deleted secret can be restored (0 = immediate delete; not allowed)."
  type        = number
  default     = 30

  validation {
    condition     = var.recovery_window_in_days >= 7 && var.recovery_window_in_days <= 30
    error_message = "recovery_window_in_days must be 7-30."
  }
}

variable "tags" {
  type    = map(string)
  default = {}
}
