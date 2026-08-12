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

resource "aws_cloudwatch_metric_alarm" "rds_low_storage" {
  for_each = var.enable_rds_storage_monitoring ? toset(var.rds_instance_ids) : toset([])

  alarm_name          = "${var.name}-rds-storage-${each.value}"
  comparison_operator = "LessThanThreshold"
  evaluation_periods  = 1
  metric_name         = "FreeStorageSpace"
  namespace           = "AWS/RDS"
  period              = var.rds_period
  statistic           = "Average"
  threshold           = var.rds_free_storage_threshold_bytes
  alarm_description   = "Notifies ops when ${each.value} free storage drops below ${var.rds_free_storage_threshold_bytes} bytes — not auto-healed, a reboot doesn't free storage"
  alarm_actions       = var.enable_auto_healing ? [aws_sns_topic.alerts.arn] : []

  dimensions = {
    DBInstanceIdentifier = each.value
  }

  tags = merge(local.common_tags, { Name = "${var.name}-rds-storage-${each.value}" })
}
