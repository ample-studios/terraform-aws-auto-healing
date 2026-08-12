# terraform-aws-auto-healing

A Terraform module that watches existing EC2 instances and RDS databases and fixes common problems automatically — high CPU, a memory leak, failed status checks, exhausted database connections — without waking anyone up. Problems a reboot *can't* fix (low disk, low RDS storage) get a notification instead of a pointless reboot.

CloudWatch alarms detect the problem, SNS routes the notification, and a Lambda function decides what to do. This module does not create the EC2 instances or RDS databases it heals; pass in the IDs of existing resources, the same way [`terraform-aws-ecs-service`](https://github.com/ample-studios/terraform-aws-ecs-service) takes a cluster/VPC as inputs rather than creating them.

## What this fixes, versus the "obvious" version of this pattern

A common first draft of this pattern (self-healing Lambda + CloudWatch + SNS) reboots on CPU alone — even though the canonical story behind why people build this is a *memory* leak, which CPU monitoring doesn't catch — and tends to have a few bugs baked in that only show up under real load or over time:

1. **The IAM policy is usually `Resource: "*"`.** A Lambda that can reboot/stop/start *any* EC2 instance and reboot *any* RDS database in the account, triggered automatically, is a bigger blast radius than the outage it's meant to fix. This module scopes `ec2:RebootInstances` and `rds:RebootDBInstance` to exactly the instance ARNs derived from `ec2_instance_ids`/`rds_instance_ids` — nothing else in the account is reachable, even if the Lambda's code has a bug.
2. **Cooldown tracking usually lives in an in-memory dict.** That doesn't work in Lambda: execution environments are ephemeral and can run concurrently, so nothing is actually shared between invocations — a flapping alarm can trigger a reboot on every single evaluation. This module tracks cooldown in DynamoDB with a conditional write, which is atomic across concurrent invocations.
3. **Nothing stops an infinite reboot loop.** A resource with a genuine underlying problem (not a transient blip) will just get rebooted forever, every `cooldown_minutes`, hiding a real issue instead of surfacing it. A circuit breaker caps healing attempts per resource within a rolling window (`max_healing_attempts_per_window` / `healing_window_hours`) — past the cap, it stops touching that resource and escalates to a human instead.
4. **A failed healing attempt just vanishes.** Lambda retries an async invocation twice, then drops it. Without a destination for that failure, there's no record of *why* healing didn't happen — just a gap. This module wires a DLQ (`enable_lambda_dlq`) to both Lambda's own failure destination and SNS's delivery-failure redrive, so the actual event is preserved for investigation.

A smaller thing: for EC2 status-check failures, stopping then immediately starting an instance races the instance's own stop transition (the `start` call fires before it's actually stopped). This module uses `reboot_instances` instead, which is synchronous and doesn't have that failure mode — and routes *hardware*-level failures (`StatusCheckFailed_System`) to AWS's own native instance-recovery alarm action instead of a reboot, since a reboot doesn't move an instance off failed hardware.

## Architecture

```
CloudWatch Alarms
  CPU / status checks / memory¹ / DB connections  ──┐
  disk¹ / RDS storage (notify-only, no reboot)  ────┤
                                                       ▼
                                            SNS "alerts" topic ──► Lambda (auto-healer, X-Ray traced)
                                                                       │
                                          ┌───────────┬───────────────┼───────────────┬───────────┐
                                          ▼           ▼               ▼               ▼           ▼
                                     DynamoDB    SSM Parameter    EC2 / RDS      SNS "ops-       DLQ
                                  (cooldown +    (kill switch)     (reboot)      failures"      (failed
                                really breaker)                                  topic       invocations)
                                                                                     │
  StatusCheckFailed_System ──► AWS native recovery (no Lambda)                     ▼
                                                                                  email
                                                                                (optional)
```
¹ memory/disk monitoring is opt-in and requires the CloudWatch Agent already installed on the instance.

Two independent ways to pause healing:
- **`enable_auto_healing = false`** (Terraform-level): alarms still exist for visibility but aren't wired to SNS. Requires a plan/apply.
- **SSM parameter `/<name>/auto-healing/enabled`** (runtime): flip to `"false"` from the console or CLI to pause instantly mid-incident, no deploy needed. Terraform sets the initial value only (`ignore_changes` on the value) so an operator's change during an incident isn't silently reverted on the next apply.

## Usage

```hcl
module "auto_healing" {
  source  = "ample-studios/auto-healing/aws"
  version = "1.1.0"

  name        = "prod"
  environment = "production"

  ec2_instance_ids = [aws_instance.web_server.id]
  rds_instance_ids = [aws_db_instance.main.id]

  ec2_cpu_threshold        = 80
  rds_cpu_threshold        = 85
  rds_connection_threshold = 40

  # Opt in if the CloudWatch Agent is already installed on the instance —
  # this is what actually catches a memory leak, not CPU alone.
  enable_ec2_memory_monitoring = true
  ec2_memory_threshold         = 85

  cooldown_minutes                = 15
  max_healing_attempts_per_window = 3
  healing_window_hours            = 24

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
| enable_ec2_memory_monitoring | Reboot on high memory (requires CloudWatch Agent) | `bool` | `false` | no |
| ec2_memory_threshold | Memory % that triggers a reboot | `number` | `85` | no |
| enable_ec2_disk_monitoring | Notify (not reboot) on high disk usage (requires CloudWatch Agent) | `bool` | `false` | no |
| ec2_disk_threshold | Disk % that triggers a notification | `number` | `85` | no |
| ec2_disk_mount_path | Mount path dimension for the disk metric | `string` | `"/"` | no |
| cwagent_extra_dimensions | Extra dimensions merged into CWAgent metric lookups | `map(string)` | `{}` | no |
| rds_connection_threshold | Connection count that triggers a reboot | `number` | `40` | no |
| rds_cpu_threshold | RDS CPU % that triggers a reboot | `number` | `85` | no |
| rds_evaluation_periods | Consecutive periods before healing | `number` | `3` | no |
| rds_period | Metric period (s) | `number` | `300` | no |
| enable_rds_storage_monitoring | Notify (not reboot) on low free storage | `bool` | `true` | no |
| rds_free_storage_threshold_bytes | Free storage threshold, bytes | `number` | `5368709120` (5 GiB) | no |
| cooldown_minutes | Minimum minutes between healing actions on the same resource | `number` | `15` | no |
| max_healing_attempts_per_window | Circuit breaker: max heals per resource per window before escalating to ops | `number` | `3` | no |
| healing_window_hours | Circuit breaker rolling window (hours) | `number` | `24` | no |
| lambda_timeout | Lambda timeout (s) | `number` | `60` | no |
| lambda_memory_size | Lambda memory (MB) | `number` | `128` | no |
| log_retention_days | Lambda log group retention (days) | `number` | `30` | no |
| enable_xray_tracing | Enable X-Ray active tracing on the Lambda | `bool` | `true` | no |
| enable_lambda_dlq | Preserve failed healing invocations in an SQS DLQ | `bool` | `true` | no |
| dlq_message_retention_days | DLQ message retention (days, max 14) | `number` | `14` | no |
| ops_alert_email | Email notified when the healer itself errors | `string` | `null` | no |
| sns_kms_key_arn | CMK encrypting the SNS topics | `string` | `null` (uses `alias/aws/sns`) | no |
| dynamodb_kms_key_arn | CMK encrypting the cooldown table | `string` | `null` (uses DynamoDB's own key) | no |
| create_dashboard | Create the CloudWatch dashboard | `bool` | `true` | no |
| tags | Additional tags for all resources | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
|------|-------------|
| lambda_function_name | Auto-healer Lambda function name |
| lambda_function_arn | Auto-healer Lambda function ARN |
| lambda_role_arn | Lambda's IAM execution role ARN |
| alerts_topic_arn | SNS topic alarms publish to |
| ops_failures_topic_arn | SNS topic for "the healer itself is broken" / notify-only / circuit-breaker alerts |
| cooldown_table_name | DynamoDB cooldown + circuit-breaker table name |
| ssm_parameter_name | Runtime kill-switch parameter name |
| dashboard_name | CloudWatch dashboard name (empty if disabled) |
| log_group_name | Lambda's CloudWatch Log Group name |
| dlq_arn | Dead-letter queue ARN (empty if disabled) |

## Testing

- `terraform validate`/`fmt`, TFLint, and a Python compile-check of the Lambda handler all run in CI on every PR (`.github/workflows/ci.yml`).
- `test/auto_healing_test.go` is a [Terratest](https://terratest.gruntwork.io/) scaffold that provisions and destroys real infrastructure via `examples/basic`. Requires real AWS credentials; run manually before tagging a release:

  ```bash
  cd test && go test -v -timeout 30m
  ```
- `scripts/cpu_stress_test.py` is a manual aid for actually triggering a healing action end-to-end on a real instance — not part of the automated suite.
- The cooldown/circuit-breaker gate logic (`evaluate_healing_gate` in `handler.py`) was verified against a battery of time-stepped scenarios (flapping within cooldown, repeated heals up to the cap, circuit opening, the circuit-open notice itself not spamming, window expiry resetting the count, independent resources not interfering) before release.

## Cost

Cost-conscious defaults are the default, not an opt-in:

| Component | Default | Cost |
|---|---|---|
| CloudWatch alarms | — | $0.10/alarm/month (2-5 per resource depending on what's enabled) |
| Lambda | arm64/Graviton | Fractions of a cent per invocation at any realistic volume |
| SNS | AWS-managed key (`alias/aws/sns`) | Free encryption; ~$0.50/million messages |
| DynamoDB | pay-per-request, AWS-owned key | Free tier covers this at healing-event volume |
| SSM Parameter | Standard tier | Free |
| CloudWatch Dashboard | opt-out via `create_dashboard` | First 3 dashboards/account free, then $3/month each |
| X-Ray tracing | opt-out via `enable_xray_tracing` | Free tier is 100k traces/month — this function won't get close |
| SQS DLQ | opt-out via `enable_lambda_dlq` | Free tier covers this at healing-event volume |

`sns_kms_key_arn` and `dynamodb_kms_key_arn` let you swap in a customer-managed KMS key for stricter compliance requirements, at ~$1/month + per-request charges each — left `null` (AWS-owned/managed keys, free) by default. The dominant real cost is whatever EC2/RDS resources you're already running to heal.

## Requirements

| Name | Version |
|------|---------|
| terraform | >= 1.5.0 |
| aws | >= 5.0 |
| archive | >= 2.4 |

## Anti-patterns this module avoids

- No `Resource: "*"` IAM grants for destructive EC2/RDS actions — scoped to exactly the resources this module instance was told about
- No in-memory state for anything that needs to survive across Lambda invocations
- No infinite reboot loops — a circuit breaker escalates to a human past a configurable attempt cap
- No silently-dropped failures — a DLQ preserves failed healing invocations instead of losing them after Lambda's automatic retries
- No "reboot everything" — disk and storage alarms notify instead of rebooting, since a reboot doesn't free space
- No hardcoded single instance/database — `for_each` over `ec2_instance_ids`/`rds_instance_ids` supports any number of resources
- Doesn't create the EC2 instances, RDS databases, or their networking — those are inputs, with their own lifecycle
