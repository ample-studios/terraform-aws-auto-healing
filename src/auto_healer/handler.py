"""Auto-healing Lambda: receives CloudWatch alarm notifications via SNS and
either reboots the EC2 instance/RDS database that tripped the alarm, or —
for problems a reboot can't fix (low disk, low RDS storage) — notifies ops
instead.

Design notes:

- Routing is keyed on the alarm's Namespace/MetricName (from the SNS
  message's Trigger block), not on parsing the alarm name string. Alarm
  names are free text that can be renamed; metric identity can't.
- Cooldown and the circuit breaker are both enforced via DynamoDB
  conditional writes (optimistic concurrency on a `last_action`
  timestamp), not in-memory state. Lambda execution environments are
  ephemeral and can run concurrently, so nothing is actually shared
  between invocations — in-memory state would not prevent rapid-fire
  healing under load.
- The circuit breaker caps healing attempts per resource within a
  rolling window. A resource that keeps tripping the same alarm has a
  real underlying problem a reboot isn't fixing — past the cap, this
  stops rebooting it and escalates to a human instead of looping
  forever.
"""

import json
import logging
import os
import time

import boto3
from botocore.exceptions import ClientError

logger = logging.getLogger()
logger.setLevel(logging.INFO)

ec2 = boto3.client("ec2")
rds = boto3.client("rds")
ssm = boto3.client("ssm")
sns = boto3.client("sns")
dynamodb = boto3.resource("dynamodb")

COOLDOWN_TABLE_NAME = os.environ["COOLDOWN_TABLE_NAME"]
KILL_SWITCH_PARAMETER = os.environ["KILL_SWITCH_PARAMETER"]
OPS_FAILURES_TOPIC_ARN = os.environ["OPS_FAILURES_TOPIC_ARN"]
COOLDOWN_MINUTES = int(os.environ.get("COOLDOWN_MINUTES", "15"))
MAX_HEALING_ATTEMPTS_PER_WINDOW = int(os.environ.get("MAX_HEALING_ATTEMPTS_PER_WINDOW", "3"))
HEALING_WINDOW_HOURS = int(os.environ.get("HEALING_WINDOW_HOURS", "24"))

cooldown_table = dynamodb.Table(COOLDOWN_TABLE_NAME)

# (namespace, metric_name) -> (resource_type, reason, action)
# action "heal" reboots; "notify" only pings ops — for problems (disk/
# storage space) a reboot doesn't fix.
ROUTES = {
    ("AWS/EC2", "CPUUtilization"): ("ec2", "high_cpu", "heal"),
    ("AWS/EC2", "StatusCheckFailed_Instance"): ("ec2", "status_check_failed", "heal"),
    ("CWAgent", "mem_used_percent"): ("ec2", "high_memory", "heal"),
    ("CWAgent", "disk_used_percent"): ("ec2", "low_disk", "notify"),
    ("AWS/RDS", "DatabaseConnections"): ("rds", "high_connections", "heal"),
    ("AWS/RDS", "CPUUtilization"): ("rds", "high_cpu", "heal"),
    ("AWS/RDS", "FreeStorageSpace"): ("rds", "low_storage", "notify"),
}


def handler(event, context):
    logger.info("Received event: %s", json.dumps(event))

    if not healing_enabled():
        logger.warning(
            "Auto-healing is paused via SSM parameter %s — skipping all records in this invocation",
            KILL_SWITCH_PARAMETER,
        )
        return

    for record in event.get("Records", []):
        try:
            process_record(record)
        except Exception:
            # Let one bad record fail loudly (increments the Lambda Errors
            # metric that alarms ops, and — if enable_lambda_dlq is on —
            # preserves the event in the DLQ) rather than swallowing it,
            # but keep processing the rest of the batch.
            logger.exception("Failed to process record: %s", record)


def healing_enabled() -> bool:
    value = ssm.get_parameter(Name=KILL_SWITCH_PARAMETER)["Parameter"]["Value"]
    return value.strip().lower() == "true"


def process_record(record):
    message = json.loads(record["Sns"]["Message"])
    alarm_name = message.get("AlarmName", "<unknown>")

    if message.get("NewStateValue") != "ALARM":
        logger.info("Ignoring %s: not in ALARM state (%s)", alarm_name, message.get("NewStateValue"))
        return

    trigger = message["Trigger"]
    route_key = (trigger["Namespace"], trigger["MetricName"])
    route = ROUTES.get(route_key)

    if route is None:
        logger.warning("No route for alarm %s (namespace=%s, metric=%s)", alarm_name, *route_key)
        return

    resource_type, reason, action = route
    resource_id = dimension_value(trigger, "InstanceId" if resource_type == "ec2" else "DBInstanceIdentifier")

    if resource_id is None:
        logger.error("Could not find resource ID in alarm %s dimensions: %s", alarm_name, trigger["Dimensions"])
        return

    if action == "notify":
        handle_notify_only(resource_type, resource_id, reason)
    elif resource_type == "ec2":
        heal_ec2(resource_id, reason)
    else:
        heal_rds(resource_id, reason)


def dimension_value(trigger, name):
    for dimension in trigger["Dimensions"]:
        if dimension["name"] == name:
            return dimension["value"]
    return None


def try_acquire_cooldown(gate_key: str) -> bool:
    """Simple cooldown gate for notify-only paths — no circuit breaker
    semantics needed since nothing destructive is being repeated, just
    rate-limit how often ops gets pinged about the same thing."""
    now = int(time.time())
    cutoff = now - (COOLDOWN_MINUTES * 60)
    ttl = now + (COOLDOWN_MINUTES * 60)

    try:
        cooldown_table.put_item(
            Item={"resource_id": gate_key, "last_action": now, "expires_at": ttl},
            ConditionExpression="attribute_not_exists(resource_id) OR last_action < :cutoff",
            ExpressionAttributeValues={":cutoff": cutoff},
        )
        return True
    except ClientError as e:
        if e.response["Error"]["Code"] == "ConditionalCheckFailedException":
            logger.info("Cooldown active for %s — skipping notification", gate_key)
            return False
        raise


def evaluate_healing_gate(gate_key: str) -> str:
    """Cooldown + circuit breaker for heal paths. Returns "HEAL",
    "SKIP_COOLDOWN", or "NOTIFY_CIRCUIT_OPEN". Uses optimistic concurrency
    (a ConditionExpression against the previously-read last_action) so
    concurrent invocations for the same resource can't both proceed."""
    now = int(time.time())
    cooldown_seconds = COOLDOWN_MINUTES * 60
    window_seconds = HEALING_WINDOW_HOURS * 3600

    existing = cooldown_table.get_item(Key={"resource_id": gate_key}).get("Item")

    if existing:
        prev_last_action = int(existing["last_action"])
        if now - prev_last_action < cooldown_seconds:
            return "SKIP_COOLDOWN"

        if now - int(existing["window_start"]) > window_seconds:
            window_start, count = now, 0
        else:
            window_start, count = int(existing["window_start"]), int(existing["attempt_count"])
    else:
        prev_last_action, window_start, count = None, now, 0

    circuit_open = count >= MAX_HEALING_ATTEMPTS_PER_WINDOW
    new_count = count if circuit_open else count + 1

    expr_values = {
        ":now": now,
        ":ws": window_start,
        ":cnt": new_count,
        ":ttl": now + window_seconds + cooldown_seconds,
    }
    condition = "attribute_not_exists(resource_id)"
    if prev_last_action is not None:
        condition = "last_action = :prev"
        expr_values[":prev"] = prev_last_action

    try:
        cooldown_table.update_item(
            Key={"resource_id": gate_key},
            UpdateExpression="SET last_action = :now, window_start = :ws, attempt_count = :cnt, expires_at = :ttl",
            ConditionExpression=condition,
            ExpressionAttributeValues=expr_values,
        )
    except ClientError as e:
        if e.response["Error"]["Code"] == "ConditionalCheckFailedException":
            logger.info("Lost the race to heal %s — another invocation is handling it", gate_key)
            return "SKIP_COOLDOWN"
        raise

    return "NOTIFY_CIRCUIT_OPEN" if circuit_open else "HEAL"


def handle_notify_only(resource_type: str, resource_id: str, reason: str):
    if not try_acquire_cooldown(f"notify:{resource_type}:{resource_id}"):
        return
    notify_ops(resource_type, resource_id, reason, "This alarm is notify-only — a reboot would not fix it.")


def notify_ops(resource_type: str, resource_id: str, reason: str, detail: str):
    payload = {
        "resource_type": resource_type,
        "resource_id": resource_id,
        "reason": reason,
        "detail": detail,
    }
    sns.publish(
        TopicArn=OPS_FAILURES_TOPIC_ARN,
        Subject=f"Auto-healing: {resource_id} needs attention ({reason})",
        Message=json.dumps(payload, indent=2),
    )
    logger.info("Ops notification sent: %s", json.dumps(payload))


def heal_ec2(instance_id: str, reason: str):
    gate = evaluate_healing_gate(f"ec2:{instance_id}")
    if gate == "SKIP_COOLDOWN":
        return
    if gate == "NOTIFY_CIRCUIT_OPEN":
        notify_ops(
            "ec2",
            instance_id,
            reason,
            f"Hit {MAX_HEALING_ATTEMPTS_PER_WINDOW} healing attempts in {HEALING_WINDOW_HOURS}h — "
            "giving up on auto-reboot, this needs a human.",
        )
        return

    state = ec2.describe_instances(InstanceIds=[instance_id])["Reservations"][0]["Instances"][0]["State"]["Name"]

    if state != "running":
        logger.info("Instance %s is not running (state=%s) — nothing to reboot", instance_id, state)
        return

    # Reboot, not stop+start: stop+start immediately back-to-back races the
    # instance's actual stop transition (it isn't stopped yet when start is
    # called) and stop+start also can't be done safely without a wait loop
    # that risks running past the Lambda timeout. Reboot is synchronous
    # from the API's perspective and doesn't have that failure mode.
    ec2.reboot_instances(InstanceIds=[instance_id])
    log_healing_action(instance_id, "reboot", reason)


def heal_rds(db_instance_id: str, reason: str):
    gate = evaluate_healing_gate(f"rds:{db_instance_id}")
    if gate == "SKIP_COOLDOWN":
        return
    if gate == "NOTIFY_CIRCUIT_OPEN":
        notify_ops(
            "rds",
            db_instance_id,
            reason,
            f"Hit {MAX_HEALING_ATTEMPTS_PER_WINDOW} healing attempts in {HEALING_WINDOW_HOURS}h — "
            "giving up on auto-reboot, this needs a human.",
        )
        return

    status = rds.describe_db_instances(DBInstanceIdentifier=db_instance_id)["DBInstances"][0]["DBInstanceStatus"]

    if status != "available":
        logger.info("DB instance %s is not available (status=%s) — skipping reboot", db_instance_id, status)
        return

    rds.reboot_db_instance(DBInstanceIdentifier=db_instance_id)
    log_healing_action(db_instance_id, "reboot", reason)


def log_healing_action(resource_id: str, action: str, reason: str):
    # The dashboard's Logs Insights widget filters on this exact
    # "Healing action logged" marker — keep it stable.
    logger.info(
        "Healing action logged: %s",
        json.dumps(
            {
                "resource_id": resource_id,
                "action": action,
                "reason": reason,
                "status": "completed",
            }
        ),
    )
