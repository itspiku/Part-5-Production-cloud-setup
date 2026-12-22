#!/usr/bin/env bash
# Runs a one-off container, waits for it, and fails if it failed.
set -euo pipefail
export MSYS_NO_PATHCONV=1 # Git Bash would otherwise rewrite log names such as /storeops/…

task=$(aws ecs run-task --cluster "$CLUSTER" --task-definition "$TASK_DEFINITION" --launch-type FARGATE \
  --network-configuration "awsvpcConfiguration={subnets=[$SUBNETS],securityGroups=[$SECURITY_GROUP],assignPublicIp=ENABLED}" \
  --query 'tasks[0].taskArn' --output text)
if [[ -z "$task" || "$task" == "None" ]]; then
  echo "AWS did not start the container" >&2
  exit 1
fi
id=${task##*/}
echo "Started $id"

code="" status=""
for _ in $(seq 120); do
  read -r status code < <(aws ecs describe-tasks --cluster "$CLUSTER" --tasks "$task" \
    --query 'tasks[0].[lastStatus, containers[0].exitCode]' --output text)
  [[ "$status" == "STOPPED" ]] && break
  sleep 5
done

aws logs get-log-events --log-group-name "$LOG_GROUP" --log-stream-name "migrate/migrate/$id" \
  --limit 50 --query 'events[].message' --output text 2>/dev/null | tr '\t' '\n' || true

if [[ "$status" != "STOPPED" ]]; then
  aws ecs stop-task --cluster "$CLUSTER" --task "$task" --reason "Took over 10 minutes" >/dev/null
  echo "The container took over 10 minutes and was stopped" >&2
  exit 1
fi
if [[ "$code" != "0" ]]; then
  reason=$(aws ecs describe-tasks --cluster "$CLUSTER" --tasks "$task" --query 'tasks[0].stoppedReason' --output text)
  echo "The container failed (exit code $code): $reason" >&2
  exit 1
fi
echo "Finished"
