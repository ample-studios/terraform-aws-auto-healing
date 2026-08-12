# Alarm names encode the routing the Lambda uses to pick a healing action
# ("<name>-ec2-cpu-<instance_id>" etc.) — the Lambda also cross-checks the
# alarm's Trigger.Dimensions for the actual resource ID, so naming drift
# can't cause it to act on the wrong resource, only fail to route at all.

resource "aws_cloudwatch_metric_alarm" "ec2_high_cpu" {
  for_each = toset(var.ec2_instance_ids)

  alarm_name          = "${var.name}-ec2-cpu-${each.value}"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = var.ec2_cpu_evaluation_periods
  metric_name         = "CPUUtilization"
  namespace           = "AWS/EC2"
  period              = var.ec2_cpu_period
  statistic           = "Average"
  threshold           = var.ec2_cpu_threshold
  alarm_description   = "Reboots ${each.value} via the auto-healing Lambda when CPU stays above ${var.ec2_cpu_threshold}%"
  alarm_actions       = var.enable_auto_healing ? [aws_sns_topic.alerts.arn] : []

  dimensions = {
    InstanceId = each.value
  }

  tags = merge(local.common_tags, { Name = "${var.name}-ec2-cpu-${each.value}" })
}

# Instance-level (software) status check failures — healed by the Lambda
# via reboot. Distinct from system-level failures below, which are hardware
# issues a reboot won't fix.
resource "aws_cloudwatch_metric_alarm" "ec2_instance_status" {
  for_each = var.enable_ec2_instance_status_healing ? toset(var.ec2_instance_ids) : toset([])

  alarm_name          = "${var.name}-ec2-status-${each.value}"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "StatusCheckFailed_Instance"
  namespace           = "AWS/EC2"
  period              = 60
  statistic           = "Maximum"
  threshold           = 0
  alarm_description   = "Reboots ${each.value} via the auto-healing Lambda on instance (software-level) status check failure"
  alarm_actions       = var.enable_auto_healing ? [aws_sns_topic.alerts.arn] : []

  dimensions = {
    InstanceId = each.value
  }

  tags = merge(local.common_tags, { Name = "${var.name}-ec2-status-${each.value}" })
}

# System-level (hardware) status check failures — handled by AWS's own
# instance-recovery action, not the Lambda. A reboot doesn't move an
# instance off failed hardware; automatic recovery does. This alarm talks
# directly to the EC2 automate action and never touches SNS or Lambda.
resource "aws_cloudwatch_metric_alarm" "ec2_system_status" {
  for_each = var.enable_ec2_system_recovery ? toset(var.ec2_instance_ids) : toset([])

  alarm_name          = "${var.name}-ec2-system-recovery-${each.value}"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "StatusCheckFailed_System"
  namespace           = "AWS/EC2"
  period              = 60
  statistic           = "Maximum"
  threshold           = 0
  alarm_description   = "Triggers AWS's native instance recovery for ${each.value} on system (hardware-level) status check failure"
  alarm_actions       = ["arn:${data.aws_partition.current.partition}:automate:${data.aws_region.current.region}:ec2:recover"]

  dimensions = {
    InstanceId = each.value
  }

  tags = merge(local.common_tags, { Name = "${var.name}-ec2-system-recovery-${each.value}" })
}

# --- Memory/disk (opt-in, requires the CloudWatch Agent) ---

resource "aws_cloudwatch_metric_alarm" "ec2_high_memory" {
  for_each = var.enable_ec2_memory_monitoring ? toset(var.ec2_instance_ids) : toset([])

  alarm_name          = "${var.name}-ec2-memory-${each.value}"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = var.ec2_cpu_evaluation_periods
  metric_name         = "mem_used_percent"
  namespace           = "CWAgent"
  period              = var.ec2_cpu_period
  statistic           = "Average"
  threshold           = var.ec2_memory_threshold
  alarm_description   = "Reboots ${each.value} via the auto-healing Lambda when memory stays above ${var.ec2_memory_threshold}%"
  alarm_actions       = var.enable_auto_healing ? [aws_sns_topic.alerts.arn] : []

  dimensions = merge({ InstanceId = each.value }, var.cwagent_extra_dimensions)

  tags = merge(local.common_tags, { Name = "${var.name}-ec2-memory-${each.value}" })
}

resource "aws_cloudwatch_metric_alarm" "ec2_high_disk" {
  for_each = var.enable_ec2_disk_monitoring ? toset(var.ec2_instance_ids) : toset([])

  alarm_name          = "${var.name}-ec2-disk-${each.value}"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = var.ec2_cpu_evaluation_periods
  metric_name         = "disk_used_percent"
  namespace           = "CWAgent"
  period              = var.ec2_cpu_period
  statistic           = "Average"
  threshold           = var.ec2_disk_threshold
  alarm_description   = "Notifies ops when ${each.value} disk usage (${var.ec2_disk_mount_path}) stays above ${var.ec2_disk_threshold}% — not auto-healed, a reboot doesn't free disk space"
  alarm_actions       = var.enable_auto_healing ? [aws_sns_topic.alerts.arn] : []

  dimensions = merge({ InstanceId = each.value, path = var.ec2_disk_mount_path }, var.cwagent_extra_dimensions)

  tags = merge(local.common_tags, { Name = "${var.name}-ec2-disk-${each.value}" })
}
