locals {
  dashboard_metrics = concat(
    [for id in var.ec2_instance_ids : ["AWS/EC2", "CPUUtilization", "InstanceId", id]],
    [for id in var.rds_instance_ids : ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", id]],
    [for id in var.rds_instance_ids : ["AWS/RDS", "DatabaseConnections", "DBInstanceIdentifier", id]],
  )
}

resource "aws_cloudwatch_dashboard" "this" {
  count = var.create_dashboard ? 1 : 0

  dashboard_name = "${var.name}-auto-healing"

  dashboard_body = jsonencode({
    widgets = [
      {
        type   = "metric"
        x      = 0
        y      = 0
        width  = 24
        height = 6

        properties = {
          metrics = local.dashboard_metrics
          view    = "timeSeries"
          stacked = false
          region  = data.aws_region.current.region
          title   = "Monitored Resource Utilization"
          period  = 300
        }
      },
      {
        type   = "log"
        x      = 0
        y      = 6
        width  = 24
        height = 6

        properties = {
          query  = "SOURCE '${aws_cloudwatch_log_group.auto_healer.name}'\n| fields @timestamp, @message\n| filter @message like /Healing action logged/\n| sort @timestamp desc\n| limit 20"
          region = data.aws_region.current.region
          title  = "Recent Healing Actions"
        }
      },
      {
        type   = "metric"
        x      = 0
        y      = 12
        width  = 24
        height = 6

        properties = {
          metrics = [
            ["AWS/Lambda", "Invocations", "FunctionName", aws_lambda_function.auto_healer.function_name],
            ["AWS/Lambda", "Errors", "FunctionName", aws_lambda_function.auto_healer.function_name],
          ]
          view    = "timeSeries"
          stacked = false
          region  = data.aws_region.current.region
          title   = "Auto-Healer Lambda Health"
          period  = 300
        }
      }
    ]
  })
}
