data "aws_region" "current" {}
data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  common_tags = merge(
    {
      Module      = "auto-healing"
      Environment = var.environment
      ManagedBy   = "terraform"
    },
    var.tags
  )

  ec2_instance_arns = [
    for id in var.ec2_instance_ids :
    "arn:${data.aws_partition.current.partition}:ec2:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:instance/${id}"
  ]

  rds_instance_arns = [
    for id in var.rds_instance_ids :
    "arn:${data.aws_partition.current.partition}:rds:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:db:${id}"
  ]
}

# A cheap sanity check, not a hard failure — a module instance that monitors
# nothing is almost certainly a misconfiguration, not an intentional no-op.
check "has_monitored_resources" {
  assert {
    condition     = length(var.ec2_instance_ids) + length(var.rds_instance_ids) > 0
    error_message = "No ec2_instance_ids or rds_instance_ids were provided — this module instance wouldn't monitor or heal anything."
  }
}
