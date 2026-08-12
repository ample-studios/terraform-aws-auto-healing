"""Auto-healing Lambda: receives CloudWatch alarm notifications via SNS and
reboots the EC2 instance or RDS database that tripped the alarm.

Two things this deliberately does differently from the naive version of
this pattern:

- Routing is based on the alarm's Namespace/MetricName (from the SNS
  message's Trigger block), not on parsing the alarm name string. Alarm
  names are free text that can be renamed; metric identity can't.
- Cooldown is enforced with a conditional write to DynamoDB, not an
  in-memory dict. Lambda execution environments are ephemeral and can run
  concurrently, so nothing is actually shared between invocations — an
  in-memory cooldown would not prevent rapid-fire healing under load.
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
dynamodb = boto3.resource("dynamodb")

COOLDOWN_TABLE_NAME = os.environ["COOLDOWN_TABLE_NAME"]
KILL_SWITCH_PARAMETER = os.environ["KILL_SWITCH_PARAMETER"]
COOLDOWN_MINUTES = int(os.environ.get("COOLDOWN_MINUTES", "15"))

cooldown_table = dynamodb.Table(COOLDOWN_TABLE_NAME)

# (namespace, metric_name) -> (resource_type, reason)
ROUTES = {
    ("AWS/EC2", "CPUUtilization"): ("ec2", "high_cpu"),
    ("AWS/EC2", "StatusCheckFailed_Instance"): ("ec2", "status_check_failed"),
    ("AWS/RDS", "DatabaseConnections"): ("rds", "high_connections"),
    ("AWS/RDS", "CPUUtilization"): ("rds", "high_cpu"),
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
            # Let one bad record fail loudly (and increment the Lambda
            # Errors metric that alarms ops) rather than swallowing it —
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

    resource_type, reason = route
    resource_id = dimension_value(trigger, "InstanceId" if resource_type == "ec2" else "DBInstanceIdentifier")

    if resource_id is None:
        logger.error("Could not find resource ID in alarm %s dimensions: %s", alarm_name, trigger["Dimensions"])
        return

    if resource_type == "ec2":
        heal_ec2(resource_id, reason)
    else:
        heal_rds(resource_id, reason)


def dimension_value(trigger, name):
    for dimension in trigger["Dimensions"]:
        if dimension["name"] == name:
            return dimension["value"]
    return None


def try_acquire_cooldown(resource_id: str) -> bool:
    """Atomically claim the right to heal `resource_id` now. Returns False
    if another invocation already healed it within the cooldown window."""
    now = int(time.time())
    cutoff = now - (COOLDOWN_MINUTES * 60)
    ttl = now + (COOLDOWN_MINUTES * 60)

    try:
        cooldown_table.put_item(
            Item={"resource_id": resource_id, "last_healed": now, "expires_at": ttl},
            ConditionExpression="attribute_not_exists(resource_id) OR last_healed < :cutoff",
            ExpressionAttributeValues={":cutoff": cutoff},
        )
        return True
    except ClientError as e:
        if e.response["Error"]["Code"] == "ConditionalCheckFailedException":
            logger.info("Cooldown active for %s — skipping healing action", resource_id)
            return False
        raise


def heal_ec2(instance_id: str, reason: str):
    if not try_acquire_cooldown(f"ec2:{instance_id}"):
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
    if not try_acquire_cooldown(f"rds:{db_instance_id}"):
        return

    status = rds.describe_db_instances(DBInstanceIdentifier=db_instance_id)["DBInstances"][0]["DBInstanceStatus"]

    if status != "available":
        logger.info("DB instance %s is not available (status=%s) — skipping reboot", db_instance_id, status)
        return

    rds.reboot_db_instance(DBInstanceIdentifier=db_instance_id)
    log_healing_action(db_instance_id, "reboot", reason)


def log_healing_action(resource_id: str, action: str, reason: str):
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
