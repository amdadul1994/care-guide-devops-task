#!/usr/bin/env bash
set -euo pipefail

# Provisions the S3 bucket for Terraform remote state (versioned, encrypted,
# public access blocked) and generates backend/staging.hcl & backend/production.hcl.

AWS_REGION="${AWS_REGION:-ap-southeast-2}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

ACCOUNT_ID="$(aws sts get-caller-identity --query 'Account' --output text)"
STATE_BUCKET="${TF_STATE_BUCKET:-terraform-bucket-${ACCOUNT_ID}-${AWS_REGION}}"

echo "Using AWS Account: ${ACCOUNT_ID}"
echo "Using Region:      ${AWS_REGION}"
echo "State Bucket:      ${STATE_BUCKET}"

if aws s3api head-bucket --bucket "${STATE_BUCKET}" --region "${AWS_REGION}" 2>/dev/null; then
  echo "S3 bucket ${STATE_BUCKET} already exists."
else
  echo "Creating S3 bucket ${STATE_BUCKET}..."
  if [ "${AWS_REGION}" = "us-east-1" ]; then
    aws s3api create-bucket --bucket "${STATE_BUCKET}" --region "${AWS_REGION}"
  else
    aws s3api create-bucket \
      --bucket "${STATE_BUCKET}" \
      --region "${AWS_REGION}" \
      --create-bucket-configuration "LocationConstraint=${AWS_REGION}"
  fi
fi

echo "Enabling versioning, default AES256 encryption, and public access block..."
aws s3api put-bucket-versioning \
  --bucket "${STATE_BUCKET}" \
  --versioning-configuration Status=Enabled

aws s3api put-bucket-encryption \
  --bucket "${STATE_BUCKET}" \
  --server-side-encryption-configuration '{
    "Rules": [
      {
        "ApplyServerSideEncryptionByDefault": {
          "SSEAlgorithm": "AES256"
        }
      }
    ]
  }'

aws s3api put-public-access-block \
  --bucket "${STATE_BUCKET}" \
  --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true

mkdir -p "${SCRIPT_DIR}/backend"

for env_name in staging production; do
  cat <<EOF > "${SCRIPT_DIR}/backend/${env_name}.hcl"
bucket       = "${STATE_BUCKET}"
key          = "${env_name}/terraform.tfstate"
region       = "${AWS_REGION}"
encrypt      = true
use_lockfile = true
EOF
  echo "Wrote ${SCRIPT_DIR}/backend/${env_name}.hcl"
done
