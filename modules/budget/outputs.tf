output "sns_topic_arn" {
  description = "Subscribe automation (deploy-freeze Lambda, Slack) here."
  value       = aws_sns_topic.cost_alerts.arn
}

output "budget_name" {
  value = aws_budgets_budget.daily.name
}
