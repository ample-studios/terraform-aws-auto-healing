# A runtime kill switch, distinct from var.enable_auto_healing. The
# Terraform-level switch controls whether alarms are wired up at all — it
# needs a plan/apply to change. This parameter lets an operator pause
# healing instantly from the console or CLI without touching Terraform,
# e.g. mid-incident when automated reboots would make things worse.

resource "aws_ssm_parameter" "kill_switch" {
  name        = "/${var.name}/auto-healing/enabled"
  description = "Set to \"false\" to pause auto-healing immediately without a Terraform apply. Checked by the Lambda on every invocation."
  type        = "String"
  value       = "true"

  # Terraform only sets the initial value — an operator flipping this in
  # the console during an incident shouldn't get silently reverted on the
  # next apply.
  lifecycle {
    ignore_changes = [value]
  }

  tags = local.common_tags
}
