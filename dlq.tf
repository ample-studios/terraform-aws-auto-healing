# Without this, a healing invocation that fails (throttling, a bug, an
# AWS API blip) is retried twice by Lambda's own async-invoke behavior and
# then silently dropped — the event is gone, with no record beyond the
# lambda_errors alarm firing once. This queue preserves the actual failed
# payload for investigation or manual replay, and also catches SNS-level
# delivery failures (e.g. the Lambda being throttled at delivery time),
# which Lambda's own on_failure destination doesn't cover.

resource "aws_sqs_queue" "dlq" {
  count = var.enable_lambda_dlq ? 1 : 0

  name                      = "${var.name}-auto-healer-dlq"
  message_retention_seconds = var.dlq_message_retention_days * 86400
  sqs_managed_sse_enabled   = true

  tags = local.common_tags
}

data "aws_iam_policy_document" "dlq_policy" {
  count = var.enable_lambda_dlq ? 1 : 0

  statement {
    effect    = "Allow"
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.dlq[0].arn]

    principals {
      type        = "Service"
      identifiers = ["sns.amazonaws.com"]
    }

    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [aws_sns_topic.alerts.arn]
    }
  }
}

resource "aws_sqs_queue_policy" "dlq" {
  count = var.enable_lambda_dlq ? 1 : 0

  queue_url = aws_sqs_queue.dlq[0].id
  policy    = data.aws_iam_policy_document.dlq_policy[0].json
}

# Lambda's own async-invocation failure destination (distinct from SNS's
# redrive_policy above — this catches failures inside the Lambda
# invocation itself, after SNS successfully handed the event off).
resource "aws_lambda_function_event_invoke_config" "auto_healer" {
  count = var.enable_lambda_dlq ? 1 : 0

  function_name = aws_lambda_function.auto_healer.function_name

  destination_config {
    on_failure {
      destination = aws_sqs_queue.dlq[0].arn
    }
  }
}
