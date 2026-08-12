# terraform-aws-auto-healing

A Terraform module that watches existing EC2 instances and RDS databases and reboots them automatically when they misbehave — high CPU, failed status checks, exhausted database connections — without waking anyone up.

CloudWatch alarms detect the problem, SNS routes the notification, and a Lambda function decides what to do. This module does not create the EC2 instances or RDS databases it heals; pass in the IDs of existing resources, the same way [`terraform-aws-ecs-service`](https://github.com/ample-studios/terraform-aws-ecs-service) takes a cluster/VPC as inputs rather than creating them.

## What this fixes, versus the "obvious" version of this pattern

A common first draft of this pattern (self-healing Lambda + CloudWatch + SNS) tends to have two bugs baked in that only show up under real load:

1. **The IAM policy is usually `Resource: "*"`.** A Lambda that can reboot/stop/start *any* EC2 instance and reboot *any* RDS database in the account, triggered automatically, is a bigger blast radius than the outage it's meant to fix. This module scopes `ec2:RebootInstances` and `rds:RebootDBInstance` to exactly the instance ARNs derived from `ec2_instance_ids`/`rds_instance_ids` — nothing else in the account is reachable, even if the Lambda's code has a bug.
2. **Cooldown tracking usually lives in an in-memory dict.** That doesn't work in Lambda: execution environments are ephemeral and can run concurrently, so nothing is actually shared between invocations — a flapping alarm can trigger a reboot on every single evaluation. This module tracks cooldown in DynamoDB with a conditional write, which is atomic across concurrent invocations.

A third, smaller thing: for EC2 status-check failures, stopping then immediately starting an instance races the instance's own stop transition (the `start` call fires before it's actually stopped). This module uses `reboot_instances` instead, which is synchronous and doesn't have that failure mode — and routes *hardware*-level failures (`StatusCheckFailed_System`) to AWS's own native instance-recovery alarm action instead of a reboot, since a reboot doesn't move an instance off failed hardware.

## Architecture

```
CloudWatch Alarms (CPU, status checks, DB connections)
        │
        ▼
   SNS "alerts" topic ──────► Lambda (auto-healer)
                                  │
                    ┌─────────────┼─────────────┐
                    ▼             ▼             ▼
              DynamoDB       SSM Parameter   EC2 / RDS
              (cooldown)     (kill switch)   (reboot)

  StatusCheckFailed_System ──► AWS native recovery (no Lambda)

  Lambda errors ──► SNS "ops-failures" topic ──► email (optional)
```

Two independent ways to pause healing:
- **`enable_auto_healing = false`** (Terraform-level): alarms still exist for visibility but aren't wired to SNS. Requires a plan/apply.
- **SSM parameter `/<name>/auto-healing/enabled`** (runtime): flip to `"false"` from the console or CLI to pause instantly mid-incident, no deploy needed. Terraform sets the initial value only (`ignore_changes` on the value) so an operator's change during an incident isn't silently reverted on the next apply.

## Usage

```hcl
module "auto_healing" {
  source  = "ample-studios/auto-healing/aws"
  version = "1.0.0"

  name        = "prod"
  environment = "production"

  ec2_instance_ids = [aws_instance.web_server.id]
  rds_instance_ids = [aws_db_instance.main.id]

  ec2_cpu_threshold = 80
  rds_cpu_threshold = 85
  rds_connection_threshold = 40

  cooldown_minutes = 15

  ops_alert_email = "platform-team@example.com"

  tags = {
    Project = "prod-platform"
  }
}
```

To pause healing instantly during an incident, without touching Terraform:

```bash
aws ssm put-parameter --name "/prod/auto-healing/enabled" --value "false" --overwrite
```

See [`examples/basic`](examples/basic) for a self-contained example (creates its own free-tier EC2 instance) that plans and applies standalone, and `scripts/cpu_stress_test.py` for a manual way to actually trigger a reboot and watch the system work end-to-end.

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| name | Name prefix for all resources | `string` | — | yes |
| environment | production / staging / development | `string` | — | yes |
| ec2_instance_ids | EC2 instances to monitor and heal | `list(string)` | `[]` | no |
| rds_instance_ids | RDS instances to monitor and heal | `list(string)` | `[]` | no |
| enable_auto_healing | Terraform-level kill switch | `bool` | `true` | no |
| ec2_cpu_threshold | CPU % that triggers a reboot | `number` | `80` | no |
| ec2_cpu_evaluation_periods | Consecutive periods before healing | `number` | `2` | no |
| ec2_cpu_period | Metric period (s) | `number` | `300` | no |
| enable_ec2_instance_status_healing | Reboot on software-level status check failure | `bool` | `true` | no |
| enable_ec2_system_recovery | Native AWS recovery on hardware-level status check failure | `bool` | `true` | no |
| rds_connection_threshold | Connection count that triggers a reboot | `number` | `40` | no |
| rds_cpu_threshold | RDS CPU % that triggers a reboot | `number` | `85` | no |
| rds_evaluation_periods | Consecutive periods before healing | `number` | `3` | no |
| rds_period | Metric period (s) | `number` | `300` | no |
| cooldown_minutes | Minimum minutes between healing actions on the same resource | `number` | `15` | no |
| lambda_timeout | Lambda timeout (s) | `number` | `60` | no |
| lambda_memory_size | Lambda memory (MB) | `number` | `128` | no |
| log_retention_days | Lambda log group retention (days) | `number` | `30` | no |
| ops_alert_email | Email notified when the healer itself errors | `string` | `null` | no |
| sns_kms_key_arn | CMK encrypting the SNS topics | `string` | `null` (uses `alias/aws/sns`) | no |
| create_dashboard | Create the CloudWatch dashboard | `bool` | `true` | no |
| tags | Additional tags for all resources | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
|------|-------------|
| lambda_function_name | Auto-healer Lambda function name |
| lambda_function_arn | Auto-healer Lambda function ARN |
| lambda_role_arn | Lambda's IAM execution role ARN |
| alerts_topic_arn | SNS topic alarms publish to |
| ops_failures_topic_arn | SNS topic for "the healer itself is broken" alerts |
| cooldown_table_name | DynamoDB cooldown table name |
| ssm_parameter_name | Runtime kill-switch parameter name |
| dashboard_name | CloudWatch dashboard name (empty if disabled) |
| log_group_name | Lambda's CloudWatch Log Group name |

## Testing

- `terraform validate`/`fmt`, TFLint, and a Python compile-check of the Lambda handler all run in CI on every PR (`.github/workflows/ci.yml`).
- `test/auto_healing_test.go` is a [Terratest](https://terratest.gruntwork.io/) scaffold that provisions and destroys real infrastructure via `examples/basic`. Requires real AWS credentials; run manually before tagging a release:

  ```bash
  cd test && go test -v -timeout 30m
  ```
- `scripts/cpu_stress_test.py` is a manual aid for actually triggering a healing action end-to-end on a real instance — not part of the automated suite.

## Cost

Per the underlying AWS pricing, at low volume this is close to free: CloudWatch alarms are $0.10/alarm/month, Lambda and SNS are billed per-request in fractions of a cent, and the DynamoDB table is pay-per-request with a handful of tiny items. The dominant cost is whatever EC2/RDS resources you're already running to heal.

## Requirements

| Name | Version |
|------|---------|
| terraform | >= 1.5.0 |
| aws | >= 5.0 |
| archive | >= 2.4 |

## Anti-patterns this module avoids

- No `Resource: "*"` IAM grants for destructive EC2/RDS actions — scoped to exactly the resources this module instance was told about
- No in-memory state for anything that needs to survive across Lambda invocations
- No hardcoded single instance/database — `for_each` over `ec2_instance_ids`/`rds_instance_ids` supports any number of resources
- Doesn't create the EC2 instances, RDS databases, or their networking — those are inputs, with their own lifecycle
