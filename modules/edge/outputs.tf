output "certificate_arn" {
  description = "Validated ACM certificate for the ALB (Ingress annotation alb.ingress.kubernetes.io/certificate-arn)."
  value       = aws_acm_certificate_validation.origin.certificate_arn
}

output "alb_security_group_id" {
  description = "Cloudflare-only security group (Ingress annotation alb.ingress.kubernetes.io/security-groups)."
  value       = aws_security_group.alb_origin.id
}

output "merchant_ownership_verification" {
  description = "TXT records each merchant must publish to prove domain ownership."
  value       = { for h, ch in cloudflare_custom_hostname.merchant : h => ch.ownership_verification }
}
