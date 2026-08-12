output "lambda_function_name" {
  description = "Name of the auto-healing Lambda function"
  value       = aws_lambda_function.auto_healer.function_name
}

output "lambda_function_arn" {
  description = "ARN of the auto-healing Lambda function"
  value       = aws_lambda_function.auto_healer.arn
}

output "lambda_role_arn" {
  description = "ARN of the Lambda's IAM execution role"
  value       = aws_iam_role.lambda_execution.arn
}

output "alerts_topic_arn" {
  description = "ARN of the SNS topic CloudWatch alarms publish to"
  value       = aws_sns_topic.alerts.arn
}

output "ops_failures_topic_arn" {
  description = "ARN of the SNS topic notified when the healing Lambda itself errors"
  value       = aws_sns_topic.ops_failures.arn
}

output "cooldown_table_name" {
  description = "DynamoDB table name used to enforce the per-resource healing cooldown"
  value       = aws_dynamodb_table.cooldown.name
}

output "ssm_parameter_name" {
  description = "SSM parameter name for the runtime kill switch — set to \"false\" to pause healing instantly without a Terraform apply"
  value       = aws_ssm_parameter.kill_switch.name
}

output "dashboard_name" {
  description = "CloudWatch dashboard name (empty if create_dashboard is false)"
  value       = var.create_dashboard ? aws_cloudwatch_dashboard.this[0].dashboard_name : ""
}

output "log_group_name" {
  description = "CloudWatch Log Group name for the Lambda"
  value       = aws_cloudwatch_log_group.auto_healer.name
}

output "dlq_arn" {
  description = "ARN of the dead-letter queue for failed healing invocations (empty if enable_lambda_dlq is false)"
  value       = var.enable_lambda_dlq ? aws_sqs_queue.dlq[0].arn : ""
}
