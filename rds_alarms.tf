resource "aws_cloudwatch_metric_alarm" "rds_connections" {
  for_each = toset(var.rds_instance_ids)

  alarm_name          = "${var.name}-rds-connections-${each.value}"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = var.rds_evaluation_periods
  metric_name         = "DatabaseConnections"
  namespace           = "AWS/RDS"
  period              = var.rds_period
  statistic           = "Average"
  threshold           = var.rds_connection_threshold
  alarm_description   = "Reboots ${each.value} via the auto-healing Lambda when connection count stays above ${var.rds_connection_threshold}"
  alarm_actions       = var.enable_auto_healing ? [aws_sns_topic.alerts.arn] : []

  dimensions = {
    DBInstanceIdentifier = each.value
  }

  tags = merge(local.common_tags, { Name = "${var.name}-rds-connections-${each.value}" })
}

resource "aws_cloudwatch_metric_alarm" "rds_cpu" {
  for_each = toset(var.rds_instance_ids)

  alarm_name          = "${var.name}-rds-cpu-${each.value}"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = var.rds_evaluation_periods
  metric_name         = "CPUUtilization"
  namespace           = "AWS/RDS"
  period              = var.rds_period
  statistic           = "Average"
  threshold           = var.rds_cpu_threshold
  alarm_description   = "Reboots ${each.value} via the auto-healing Lambda when CPU stays above ${var.rds_cpu_threshold}%"
  alarm_actions       = var.enable_auto_healing ? [aws_sns_topic.alerts.arn] : []

  dimensions = {
    DBInstanceIdentifier = each.value
  }

  tags = merge(local.common_tags, { Name = "${var.name}-rds-cpu-${each.value}" })
}
