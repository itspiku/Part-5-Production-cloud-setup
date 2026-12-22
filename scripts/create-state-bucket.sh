#!/usr/bin/env bash
# Makes the bucket that holds Terraform's state. Run once per AWS account; repeating is harmless.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

bucket=storeops-state-$(account_id)
if aws s3api head-bucket --bucket "$bucket" 2>/dev/null; then
  echo "$bucket already exists"
else
  location=()
  [[ $AWS_REGION == us-east-1 ]] || location=(--create-bucket-configuration "LocationConstraint=$AWS_REGION")
  aws s3api create-bucket --bucket "$bucket" "${location[@]}" >/dev/null
  echo "Created $bucket"
fi
# Old versions are the way back from a damaged state file.
aws s3api put-bucket-versioning --bucket "$bucket" --versioning-configuration Status=Enabled
aws s3api put-public-access-block --bucket "$bucket" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
