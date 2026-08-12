data "aws_iam_policy_document" "assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "lambda_execution" {
  name               = "${var.name}-auto-healer-role"
  assume_role_policy = data.aws_iam_policy_document.assume.json
  tags               = local.common_tags
}

data "aws_iam_policy_document" "lambda_logs" {
  statement {
    effect    = "Allow"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.auto_healer.arn}:*"]
  }
}

resource "aws_iam_role_policy" "lambda_logs" {
  name   = "${var.name}-auto-healer-logs"
  role   = aws_iam_role.lambda_execution.id
  policy = data.aws_iam_policy_document.lambda_logs.json
}

# The article's version grants Reboot/Stop/Start on every EC2 instance and
# every RDS instance in the account (Resource = "*"). Scoped here to
# exactly the resources this module instance was told to heal — a
# compromised or buggy Lambda invocation can't touch anything else.
# ec2:Describe*/rds:Describe* don't support resource-level scoping at all
# (AWS requires "*" for them), which is why only those two are broader.
data "aws_iam_policy_document" "lambda_ec2" {
  count = length(var.ec2_instance_ids) > 0 ? 1 : 0

  statement {
    effect    = "Allow"
    actions   = ["ec2:DescribeInstances", "ec2:DescribeInstanceStatus"]
    resources = ["*"]
  }

  statement {
    effect    = "Allow"
    actions   = ["ec2:RebootInstances"]
    resources = local.ec2_instance_arns
  }
}

resource "aws_iam_role_policy" "lambda_ec2" {
  count = length(var.ec2_instance_ids) > 0 ? 1 : 0

  name   = "${var.name}-auto-healer-ec2"
  role   = aws_iam_role.lambda_execution.id
  policy = data.aws_iam_policy_document.lambda_ec2[0].json
}

data "aws_iam_policy_document" "lambda_rds" {
  count = length(var.rds_instance_ids) > 0 ? 1 : 0

  statement {
    effect    = "Allow"
    actions   = ["rds:DescribeDBInstances"]
    resources = ["*"]
  }

  statement {
    effect    = "Allow"
    actions   = ["rds:RebootDBInstance"]
    resources = local.rds_instance_arns
  }
}

resource "aws_iam_role_policy" "lambda_rds" {
  count = length(var.rds_instance_ids) > 0 ? 1 : 0

  name   = "${var.name}-auto-healer-rds"
  role   = aws_iam_role.lambda_execution.id
  policy = data.aws_iam_policy_document.lambda_rds[0].json
}

data "aws_iam_policy_document" "lambda_cooldown" {
  statement {
    effect    = "Allow"
    actions   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem"]
    resources = [aws_dynamodb_table.cooldown.arn]
  }

  statement {
    effect    = "Allow"
    actions   = ["ssm:GetParameter"]
    resources = [aws_ssm_parameter.kill_switch.arn]
  }

  statement {
    # For notify-only alarms (disk/storage) and the circuit breaker's
    # "giving up on this resource" escalation.
    effect    = "Allow"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.ops_failures.arn]
  }
}

resource "aws_iam_role_policy" "lambda_cooldown" {
  name   = "${var.name}-auto-healer-cooldown"
  role   = aws_iam_role.lambda_execution.id
  policy = data.aws_iam_policy_document.lambda_cooldown.json
}

data "aws_iam_policy_document" "lambda_xray" {
  count = var.enable_xray_tracing ? 1 : 0

  statement {
    # X-Ray's write actions don't support resource-level scoping.
    effect    = "Allow"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "lambda_xray" {
  count = var.enable_xray_tracing ? 1 : 0

  name   = "${var.name}-auto-healer-xray"
  role   = aws_iam_role.lambda_execution.id
  policy = data.aws_iam_policy_document.lambda_xray[0].json
}

data "aws_iam_policy_document" "lambda_dlq" {
  count = var.enable_lambda_dlq ? 1 : 0

  statement {
    effect    = "Allow"
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.dlq[0].arn]
  }
}

resource "aws_iam_role_policy" "lambda_dlq" {
  count = var.enable_lambda_dlq ? 1 : 0

  name   = "${var.name}-auto-healer-dlq"
  role   = aws_iam_role.lambda_execution.id
  policy = data.aws_iam_policy_document.lambda_dlq[0].json
}
