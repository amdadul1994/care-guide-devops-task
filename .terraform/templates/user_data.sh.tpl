#!/bin/bash
set -euo pipefail
exec > >(tee /var/log/careguide-bootstrap.log | logger -t user-data -s 2>/dev/console) 2>&1

echo "[bootstrap] Installing Docker and AWS CLI..."
dnf install -y docker awscli

echo "[bootstrap] Enabling Docker and SSM Agent..."
systemctl enable --now docker
systemctl enable --now amazon-ssm-agent || true

mkdir -p /opt/careguide

cat <<'EOF' > /opt/careguide/deploy.env
AWS_REGION=${aws_region}
ENVIRONMENT=${environment}
ECR_REGISTRY=${ecr_registry}
ECR_REPOSITORY=${ecr_repository}
APP_PORT=${app_port}
HOST_PORT=${host_port}
LOG_LEVEL=${log_level}
CW_LOG_GROUP=${cw_log_group}
EOF

cat <<'EOF' > /opt/careguide/app.env
NODE_ENV=production
PORT=${app_port}
LOG_LEVEL=${log_level}
ENVIRONMENT=${environment}
APP_VERSION=${image_tag}
EOF

chmod 600 /opt/careguide/deploy.env /opt/careguide/app.env

IMAGE_URI="${ecr_registry}/${ecr_repository}:${image_tag}"

echo "[bootstrap] Logging into Amazon ECR (${ecr_registry}) using IAM instance profile..."
if aws ecr get-login-password --region "${aws_region}" \
  | docker login --username AWS --password-stdin "${ecr_registry}"; then

  echo "[bootstrap] Pulling initial container image: $IMAGE_URI"
  if docker pull "$IMAGE_URI"; then
    docker rm -f careguide-app 2>/dev/null || true

    docker run -d \
      --name careguide-app \
      --restart unless-stopped \
      -p "${host_port}:${app_port}" \
      --read-only \
      --cap-drop=ALL \
      --security-opt=no-new-privileges:true \
      --env-file /opt/careguide/app.env \
      --log-driver=awslogs \
      --log-opt awslogs-region="${aws_region}" \
      --log-opt awslogs-group="${cw_log_group}" \
      --log-opt awslogs-stream="${environment}-app" \
      "$IMAGE_URI"

    echo "$IMAGE_URI" > /opt/careguide/current_image
    echo "[bootstrap] Container started successfully with $IMAGE_URI"
  else
    echo "[bootstrap] Initial image $IMAGE_URI not found in ECR yet; waiting for CI/CD deployment via SSM."
  fi
else
  echo "[bootstrap] ECR login failed during bootstrap; Docker and SSM are ready for deployment."
fi
