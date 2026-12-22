#!/usr/bin/env bash
# Waits for AWS to scan an image and fails if it has a critical vulnerability.
#   scripts/check-image.sh web sha256:…
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

repository=storeops/${1:?app name} digest=${2:?image digest}
aws ecr wait image-scan-complete --repository-name "$repository" --image-id "imageDigest=$digest"
critical=$(aws ecr describe-image-scan-findings --repository-name "$repository" --image-id "imageDigest=$digest" \
  --query "imageScanFindings.findings[?severity=='CRITICAL'].[name, uri]" --output text)
if [[ -n $critical && $critical != None ]]; then
  echo "$critical"
  die "The image has critical vulnerabilities. Update the base image or package, then release again."
fi
echo "No critical vulnerabilities"
