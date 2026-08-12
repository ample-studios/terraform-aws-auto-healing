# --- Required ---

variable "name" {
  description = "Name prefix for all resources created by this module"
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,31}$", var.name))
    error_message = "name must be 2-32 characters, lowercase alphanumeric and hyphens, starting with a letter."
  }
}

variable "environment" {
  description = "Deployment environment (production, staging, development)"
  type        = string

  validation {
    condition     = contains(["production", "staging", "development"], var.environment)
    error_message = "environment must be one of: production, staging, development"
  }
}

# --- Monitored resources ---
# This module does not create the EC2 instances or RDS databases it heals —
# pass in the IDs of existing resources. IAM permissions are scoped to
# exactly these resource ARNs, never "*".

variable "ec2_instance_ids" {
  description = "EC2 instance IDs to monitor and auto-heal. Leave empty to skip EC2 healing entirely."
  type        = list(string)
  default     = []
}

variable "rds_instance_ids" {
  description = "RDS DB instance identifiers to monitor and auto-heal. Leave empty to skip RDS healing entirely."
  type        = list(string)
  default     = []
}

# --- Master switch ---

variable "enable_auto_healing" {
  description = "Terraform-level kill switch. When false, alarms still exist (for visibility on the dashboard) but are not wired to invoke the healing Lambda. For a switch you can flip without a deploy, see the SSM parameter this module creates (see ssm_parameter_name output)."
  type        = bool
  default     = true
}

# --- EC2 healing ---

variable "ec2_cpu_threshold" {
  description = "CPU utilization percentage that triggers a reboot"
  type        = number
  default     = 80

  validation {
    condition     = var.ec2_cpu_threshold > 0 && var.ec2_cpu_threshold <= 100
    error_message = "ec2_cpu_threshold must be between 1 and 100."
  }
}

variable "ec2_cpu_evaluation_periods" {
  description = "Consecutive periods CPU must exceed the threshold before healing"
  type        = number
  default     = 2
}

variable "ec2_cpu_period" {
  description = "Period (seconds) for the CPU metric"
  type        = number
  default     = 300
}

variable "enable_ec2_instance_status_healing" {
  description = "Reboot instances (via Lambda) on StatusCheckFailed_Instance (software-level failures)"
  type        = bool
  default     = true
}

variable "enable_ec2_system_recovery" {
  description = "Use AWS's native instance-recovery alarm action (arn:aws:automate:region:ec2:recover) on StatusCheckFailed_System (hardware-level failures). This does not involve the Lambda at all — AWS handles it directly, which is the recommended remediation for hardware issues since a reboot doesn't move the instance to new hardware."
  type        = bool
  default     = true
}

# --- EC2 memory/disk monitoring (opt-in) ---
# CPU and status checks alone miss the most common real-world failure mode —
# a slow memory leak. Neither EC2 nor the default CloudWatch metrics expose
# memory/disk usage without the CloudWatch Agent installed on the instance,
# which this module doesn't manage — so these are opt-in and read from the
# CWAgent custom namespace. A memory leak is something a reboot genuinely
# fixes; low disk space isn't, so that one is notify-only (see rds_alarms.tf
# for the same reasoning applied to RDS storage).

variable "enable_ec2_memory_monitoring" {
  description = "Alarm (and heal via reboot) on high memory usage, reported by the CloudWatch Agent's CWAgent/mem_used_percent metric. Requires the agent to already be installed and configured on the instance."
  type        = bool
  default     = false
}

variable "ec2_memory_threshold" {
  description = "Memory utilization percentage that triggers a reboot"
  type        = number
  default     = 85

  validation {
    condition     = var.ec2_memory_threshold > 0 && var.ec2_memory_threshold <= 100
    error_message = "ec2_memory_threshold must be between 1 and 100."
  }
}

variable "enable_ec2_disk_monitoring" {
  description = "Alarm (notify-only, no reboot — a reboot doesn't free disk space) on high disk usage, reported by the CloudWatch Agent's CWAgent/disk_used_percent metric."
  type        = bool
  default     = false
}

variable "ec2_disk_threshold" {
  description = "Disk utilization percentage that triggers a notification"
  type        = number
  default     = 85

  validation {
    condition     = var.ec2_disk_threshold > 0 && var.ec2_disk_threshold <= 100
    error_message = "ec2_disk_threshold must be between 1 and 100."
  }
}

variable "ec2_disk_mount_path" {
  description = "Mount path dimension for the disk usage metric, as reported by the CloudWatch Agent"
  type        = string
  default     = "/"
}

variable "cwagent_extra_dimensions" {
  description = "Extra dimensions merged into every CWAgent metric lookup (memory/disk), e.g. { ImageId = \"ami-...\", InstanceType = \"t3.micro\" } if your CloudWatch Agent config includes them by default. Left empty, only InstanceId (and device/path for disk) are used."
  type        = map(string)
  default     = {}
}

# --- RDS healing ---

variable "rds_connection_threshold" {
  description = "Database connection count that triggers a reboot"
  type        = number
  default     = 40
}

variable "rds_cpu_threshold" {
  description = "RDS CPU utilization percentage that triggers a reboot"
  type        = number
  default     = 85

  validation {
    condition     = var.rds_cpu_threshold > 0 && var.rds_cpu_threshold <= 100
    error_message = "rds_cpu_threshold must be between 1 and 100."
  }
}

variable "rds_evaluation_periods" {
  description = "Consecutive periods a threshold must be breached before healing"
  type        = number
  default     = 3
}

variable "rds_period" {
  description = "Period (seconds) for RDS metrics"
  type        = number
  default     = 300
}

variable "enable_rds_storage_monitoring" {
  description = "Alarm (notify-only, no reboot) when RDS free storage drops below rds_free_storage_threshold_bytes. Uses the native FreeStorageSpace metric — no agent required."
  type        = bool
  default     = true
}

variable "rds_free_storage_threshold_bytes" {
  description = "Free storage (bytes) below which to notify. Default 5 GiB."
  type        = number
  default     = 5368709120
}

# --- Cooldown and circuit breaker ---

variable "cooldown_minutes" {
  description = "Minimum minutes between healing actions on the same resource, enforced via a DynamoDB conditional write (not in-memory state, which wouldn't survive across Lambda invocations)"
  type        = number
  default     = 15
}

variable "max_healing_attempts_per_window" {
  description = "Circuit breaker: after this many healing actions on the same resource within healing_window_hours, stop auto-healing it and notify ops_failures instead. Prevents an infinite reboot loop on a resource with a real underlying problem a reboot can't fix."
  type        = number
  default     = 3

  validation {
    condition     = var.max_healing_attempts_per_window >= 1
    error_message = "max_healing_attempts_per_window must be at least 1."
  }
}

variable "healing_window_hours" {
  description = "Rolling window (hours) the circuit breaker counts healing attempts over"
  type        = number
  default     = 24
}

# --- Lambda ---

variable "lambda_timeout" {
  description = "Lambda timeout in seconds"
  type        = number
  default     = 60
}

variable "lambda_memory_size" {
  description = "Lambda memory in MB"
  type        = number
  default     = 128
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention in days for the Lambda's log group"
  type        = number
  default     = 30
}

variable "enable_xray_tracing" {
  description = "Enable AWS X-Ray active tracing on the Lambda. At this function's realistic invocation volume this stays within the X-Ray free tier (100k traces/month) in almost every case."
  type        = bool
  default     = true
}

variable "enable_lambda_dlq" {
  description = "Create an SQS dead-letter queue for healing invocations that fail even after Lambda's automatic retries, and for SNS delivery failures. Without this, a failed healing attempt is silently dropped instead of being preserved for investigation."
  type        = bool
  default     = true
}

variable "dlq_message_retention_days" {
  description = "How long failed invocation payloads are retained in the DLQ"
  type        = number
  default     = 14

  validation {
    condition     = var.dlq_message_retention_days >= 1 && var.dlq_message_retention_days <= 14
    error_message = "dlq_message_retention_days must be between 1 and 14 (SQS's own maximum)."
  }
}

# --- Notifications ---

variable "ops_alert_email" {
  description = "Email address notified when the healing Lambda itself errors (\"who watches the watcher\"). Leave null to skip. Subscription requires manual confirmation from the inbox."
  type        = string
  default     = null
}

variable "sns_kms_key_arn" {
  description = "KMS key ARN encrypting the SNS topics. Leave null to use the AWS-managed alias/aws/sns key (free; a customer-managed key costs ~$1/month plus per-request charges)."
  type        = string
  default     = null
}

variable "dynamodb_kms_key_arn" {
  description = "KMS key ARN encrypting the cooldown table. Leave null to use DynamoDB's own AWS-owned key (free; a customer-managed key costs ~$1/month plus per-request charges)."
  type        = string
  default     = null
}

# --- Dashboard ---

variable "create_dashboard" {
  description = "Create a CloudWatch dashboard showing resource utilization and recent healing actions"
  type        = bool
  default     = true
}

# --- Metadata ---

variable "tags" {
  description = "Additional tags to apply to all resources"
  type        = map(string)
  default     = {}
}
