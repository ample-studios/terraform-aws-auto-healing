# --- Healing topic: CloudWatch alarms -> Lambda ---

resource "aws_sns_topic" "alerts" {
  name              = "${var.name}-infrastructure-alerts"
  kms_master_key_id = var.sns_kms_key_arn != null ? var.sns_kms_key_arn : "alias/aws/sns"

  tags = local.common_tags
}

resource "aws_sns_topic_subscription" "lambda_healing" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.auto_healer.arn

  # Delivery failures (e.g. Lambda throttled at the moment SNS tries to
  # invoke it) land here — distinct from aws_lambda_function_event_invoke_config
  # in dlq.tf, which catches failures inside the invocation itself.
  redrive_policy = var.enable_lambda_dlq ? jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq[0].arn
  }) : null
}

resource "aws_lambda_permission" "allow_sns" {
  statement_id  = "AllowExecutionFromSNS"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.auto_healer.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.alerts.arn
}

# --- Ops topic: "who watches the watcher" — notified when the healing
# Lambda itself errors, not routed back through the healing topic (which
# would just re-invoke the same failing function). ---

resource "aws_sns_topic" "ops_failures" {
  name              = "${var.name}-auto-healing-failures"
  kms_master_key_id = var.sns_kms_key_arn != null ? var.sns_kms_key_arn : "alias/aws/sns"

  tags = local.common_tags
}

resource "aws_sns_topic_subscription" "ops_email" {
  count = var.ops_alert_email != null ? 1 : 0

  topic_arn = aws_sns_topic.ops_failures.arn
  protocol  = "email"
  endpoint  = var.ops_alert_email
}

resource "aws_cloudwatch_metric_alarm" "lambda_errors" {
  alarm_name          = "${var.name}-auto-healer-lambda-errors"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "Errors"
  namespace           = "AWS/Lambda"
  period              = 300
  statistic           = "Sum"
  threshold           = 0
  alarm_description   = "The auto-healing Lambda itself is erroring — healing is not happening automatically"
  alarm_actions       = [aws_sns_topic.ops_failures.arn]
  treat_missing_data  = "notBreaching"

  dimensions = {
    FunctionName = aws_lambda_function.auto_healer.function_name
  }

  tags = local.common_tags
}
