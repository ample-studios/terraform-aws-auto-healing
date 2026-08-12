resource "aws_cloudwatch_log_group" "auto_healer" {
  name              = "/aws/lambda/${var.name}-auto-healer"
  retention_in_days = var.log_retention_days
  tags              = local.common_tags
}

data "archive_file" "auto_healer" {
  type        = "zip"
  source_dir  = "${path.module}/src/auto_healer"
  output_path = "${path.module}/.build/auto_healer.zip"
}

resource "aws_lambda_function" "auto_healer" {
  function_name = "${var.name}-auto-healer"
  role          = aws_iam_role.lambda_execution.arn
  handler       = "handler.handler"
  runtime       = "python3.13"
  architectures = ["arm64"]
  timeout       = var.lambda_timeout
  memory_size   = var.lambda_memory_size

  filename         = data.archive_file.auto_healer.output_path
  source_code_hash = data.archive_file.auto_healer.output_base64sha256

  environment {
    variables = {
      COOLDOWN_TABLE_NAME   = aws_dynamodb_table.cooldown.name
      KILL_SWITCH_PARAMETER = aws_ssm_parameter.kill_switch.name
      COOLDOWN_MINUTES      = tostring(var.cooldown_minutes)
    }
  }

  tags = local.common_tags

  depends_on = [aws_cloudwatch_log_group.auto_healer]
}
