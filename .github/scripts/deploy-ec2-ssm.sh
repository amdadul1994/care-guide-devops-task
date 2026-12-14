#!/usr/bin/env bash
set -euo pipefail

# Deploys a container image to the provisioned EC2 instance via AWS SSM,
# runs a /health smoke test, and automatically rolls back to the previous
# image tag if the health check fails.

AWS_REGION="${AWS_REGION:?AWS_REGION is required}"
ECR_REGISTRY="${ECR_REGISTRY:?ECR_REGISTRY is required}"
ECR_REPOSITORY="${ECR_REPOSITORY:?ECR_REPOSITORY is required}"
IMAGE_TAG="${IMAGE_TAG:?IMAGE_TAG is required}"
APP_VERSION="${APP_VERSION:-$IMAGE_TAG}"
PROJECT_NAME="${PROJECT_NAME:-careguide}"
DEPLOY_ENV="${DEPLOY_ENV:-staging}"
HOST_PORT="${HOST_PORT:-8080}"
EC2_INSTANCE_ID="${EC2_INSTANCE_ID:-}"

if [ -z "$EC2_INSTANCE_ID" ]; then
  EC2_INSTANCE_ID="$(
    aws ec2 describe-instances \
      --region "$AWS_REGION" \
      --filters \
        "Name=tag:Project,Values=${PROJECT_NAME}" \
        "Name=tag:Environment,Values=${DEPLOY_ENV}" \
        "Name=instance-state-name,Values=running" \
      --query 'Reservations[].Instances[] | sort_by(@, &LaunchTime)[-1].InstanceId' \
      --output text
  )"
fi

if [ -z "$EC2_INSTANCE_ID" ] || [ "$EC2_INSTANCE_ID" = "None" ]; then
  echo "::error::No running EC2 instance found for Project=${PROJECT_NAME}, Environment=${DEPLOY_ENV}. Provision infrastructure via Terraform first."
  exit 1
fi

PUBLIC_IP="$(
  aws ec2 describe-instances \
    --region "$AWS_REGION" \
    --instance-ids "$EC2_INSTANCE_ID" \
    --query 'Reservations[0].Instances[0].PublicIpAddress' \
    --output text
)"

echo "Target EC2 Instance: ${EC2_INSTANCE_ID} (Public IP: ${PUBLIC_IP}, Env: ${DEPLOY_ENV})"
echo "Target Image:        ${ECR_REGISTRY}/${ECR_REPOSITORY}:${IMAGE_TAG}"

# Wait up to 90s for SSM agent to be Online (handles newly launched instances)
ssm_online="false"
for _ in $(seq 1 18); do
  ping_status="$(
    aws ssm describe-instance-information \
      --region "$AWS_REGION" \
      --filters "Key=InstanceIds,Values=${EC2_INSTANCE_ID}" \
      --query 'InstanceInformationList[0].PingStatus' \
      --output text 2>/dev/null || true
  )"
  if [ "$ping_status" = "Online" ]; then
    ssm_online="true"
    break
  fi
  echo "Waiting for SSM agent on ${EC2_INSTANCE_ID} (status: ${ping_status:-unknown})..."
  sleep 5
done

if [ "$ssm_online" != "true" ]; then
  echo "::error::EC2 instance ${EC2_INSTANCE_ID} is not Online in AWS SSM."
  exit 1
fi

read -r -d '' REMOTE_SCRIPT <<EOF || true
set -euo pipefail

if [ -f /opt/careguide/deploy.env ]; then
  # shellcheck disable=SC1091
  source /opt/careguide/deploy.env
fi

AWS_REGION="\${AWS_REGION:-${AWS_REGION}}"
ENVIRONMENT="\${ENVIRONMENT:-${DEPLOY_ENV}}"
ECR_REGISTRY="\${ECR_REGISTRY:-${ECR_REGISTRY}}"
ECR_REPOSITORY="\${ECR_REPOSITORY:-${ECR_REPOSITORY}}"
APP_PORT="\${APP_PORT:-8080}"
HOST_PORT="\${HOST_PORT:-${HOST_PORT}}"
LOG_LEVEL="\${LOG_LEVEL:-info}"
CW_LOG_GROUP="\${CW_LOG_GROUP:-/aws/ec2/${PROJECT_NAME}-${DEPLOY_ENV}}"

NEW_IMAGE="${ECR_REGISTRY}/${ECR_REPOSITORY}:${IMAGE_TAG}"
NEW_VERSION="${APP_VERSION}"
CONTAINER_NAME="careguide-app"

PREVIOUS_IMAGE="\$(docker inspect --format='{{.Config.Image}}' "\$CONTAINER_NAME" 2>/dev/null || true)"
if [ -z "\$PREVIOUS_IMAGE" ] && [ -f /opt/careguide/current_image ]; then
  PREVIOUS_IMAGE="\$(cat /opt/careguide/current_image)"
fi
PREVIOUS_VERSION="\$(docker inspect --format='{{range .Config.Env}}{{println .}}{{end}}' "\$CONTAINER_NAME" 2>/dev/null | sed -n 's/^APP_VERSION=//p' | head -n 1 || true)"

echo "[deploy] Previous image: \${PREVIOUS_IMAGE:-none}"
echo "[deploy] New image:      \${NEW_IMAGE}"

echo "[deploy] Authenticating Docker to ECR..."
aws ecr get-login-password --region "\$AWS_REGION" \
  | docker login --username AWS --password-stdin "\$ECR_REGISTRY"

echo "[deploy] Pulling \$NEW_IMAGE..."
docker pull "\$NEW_IMAGE"

run_container() {
  local image_uri="\$1"
  local version_val="\$2"

  mkdir -p /opt/careguide
  cat <<APPENV > /opt/careguide/app.env
NODE_ENV=production
PORT=\${APP_PORT}
LOG_LEVEL=\${LOG_LEVEL}
ENVIRONMENT=\${ENVIRONMENT}
APP_VERSION=\${version_val}
APPENV
  chmod 600 /opt/careguide/app.env

  docker rm -f "\$CONTAINER_NAME" 2>/dev/null || true

  docker run -d \\
    --name "\$CONTAINER_NAME" \\
    --restart unless-stopped \\
    -p "\${HOST_PORT}:\${APP_PORT}" \\
    --read-only \\
    --cap-drop=ALL \\
    --security-opt=no-new-privileges:true \\
    --env-file /opt/careguide/app.env \\
    --log-driver=awslogs \\
    --log-opt "awslogs-region=\${AWS_REGION}" \\
    --log-opt "awslogs-group=\${CW_LOG_GROUP}" \\
    --log-opt "awslogs-stream=\${ENVIRONMENT}-app" \\
    "\$image_uri"
}

check_health() {
  local url="http://127.0.0.1:\${HOST_PORT}/health"
  local body=""
  for attempt in \$(seq 1 15); do
    if body="\$(curl -fsS --max-time 5 "\$url" 2>/dev/null)"; then
      if echo "\$body" | grep -q '"status":"ok"'; then
        echo "[smoke-test] Passed on attempt \${attempt}: \${body}"
        return 0
      fi
    fi
    echo "[smoke-test] Waiting for \${url} (attempt \${attempt}/15)..."
    sleep 2
  done
  return 1
}

echo "[deploy] Starting container with \$NEW_IMAGE..."
run_container "\$NEW_IMAGE" "\$NEW_VERSION"

if ! check_health; then
  echo "[deploy] ERROR: Health smoke test failed for \$NEW_IMAGE" >&2
  docker logs --tail 50 "\$CONTAINER_NAME" >&2 || true

  if [ -n "\$PREVIOUS_IMAGE" ] && [ "\$PREVIOUS_IMAGE" != "\$NEW_IMAGE" ]; then
    echo "[rollback] Rolling back to previous image: \$PREVIOUS_IMAGE" >&2
    docker pull "\$PREVIOUS_IMAGE" >/dev/null 2>&1 || true
    run_container "\$PREVIOUS_IMAGE" "\${PREVIOUS_VERSION:-rollback}"
    if check_health; then
      echo "[rollback] Rollback succeeded; service restored to \$PREVIOUS_IMAGE" >&2
    else
      echo "[rollback] CRITICAL: Rollback health check also failed!" >&2
    fi
  else
    echo "[rollback] No previous image available to roll back to; stopping broken container." >&2
    docker rm -f "\$CONTAINER_NAME" 2>/dev/null || true
  fi

  exit 1
fi

if [ -n "\$PREVIOUS_IMAGE" ] && [ "\$PREVIOUS_IMAGE" != "\$NEW_IMAGE" ]; then
  echo "\$PREVIOUS_IMAGE" > /opt/careguide/previous_image
fi
echo "\$NEW_IMAGE" > /opt/careguide/current_image
echo "[deploy] Deployment succeeded."
EOF

PARAMETERS_JSON="$(
  python3 -c 'import json, sys; print(json.dumps({"commands": [sys.stdin.read()]}))' <<< "$REMOTE_SCRIPT"
)"

COMMAND_ID="$(
  aws ssm send-command \
    --region "$AWS_REGION" \
    --instance-ids "$EC2_INSTANCE_ID" \
    --document-name "AWS-RunShellScript" \
    --comment "Deploy ${ECR_REPOSITORY}:${IMAGE_TAG} to ${DEPLOY_ENV}" \
    --parameters "$PARAMETERS_JSON" \
    --query 'Command.CommandId' \
    --output text
)"

echo "SSM Command ID: ${COMMAND_ID}"

cmd_status="Pending"
for _ in $(seq 1 60); do
  cmd_status="$(
    aws ssm get-command-invocation \
      --region "$AWS_REGION" \
      --command-id "$COMMAND_ID" \
      --instance-id "$EC2_INSTANCE_ID" \
      --query 'Status' \
      --output text 2>/dev/null || echo "Pending"
  )"

  case "$cmd_status" in
    Pending|InProgress|Delayed)
      sleep 5
      ;;
    *)
      break
      ;;
  esac
done

echo "=== SSM Remote Output ==="
aws ssm get-command-invocation \
  --region "$AWS_REGION" \
  --command-id "$COMMAND_ID" \
  --instance-id "$EC2_INSTANCE_ID" \
  --query 'StandardOutputContent' \
  --output text || true

STDERR_OUT="$(
  aws ssm get-command-invocation \
    --region "$AWS_REGION" \
    --command-id "$COMMAND_ID" \
    --instance-id "$EC2_INSTANCE_ID" \
    --query 'StandardErrorContent' \
    --output text 2>/dev/null || true
)"
if [ -n "$STDERR_OUT" ] && [ "$STDERR_OUT" != "None" ]; then
  echo "=== SSM Remote Stderr ==="
  echo "$STDERR_OUT"
fi

if [ "$cmd_status" != "Success" ]; then
  echo "::error::SSM deployment failed with status: ${cmd_status}"
  exit 1
fi

if [ -n "$PUBLIC_IP" ] && [ "$PUBLIC_IP" != "None" ]; then
  EXT_URL="http://${PUBLIC_IP}:${HOST_PORT}/health"
  echo "Running external smoke test against ${EXT_URL}..."
  ext_body="$(curl -fsS --max-time 10 "$EXT_URL")"
  echo "External smoke test response: ${ext_body}"
fi
