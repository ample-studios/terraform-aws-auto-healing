# Tracks the last healing action per resource so the Lambda can enforce a
# cooldown across invocations. An in-memory dict (as commonly suggested)
# doesn't work here — Lambda execution environments are ephemeral and can
# run concurrently, so nothing is actually shared between invocations.
# A conditional put against this table is what makes the cooldown atomic
# and effective under concurrent alarm deliveries.

resource "aws_dynamodb_table" "cooldown" {
  name         = "${var.name}-healing-cooldown"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "resource_id"

  attribute {
    name = "resource_id"
    type = "S"
  }

  ttl {
    attribute_name = "expires_at"
    enabled        = true
  }

  server_side_encryption {
    enabled     = true
    kms_key_arn = var.dynamodb_kms_key_arn
  }

  tags = local.common_tags
}
