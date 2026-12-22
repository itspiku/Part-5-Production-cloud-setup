#!/usr/bin/env bash
# Confirms an environment runs the version Terraform just asked for, then tries it as a visitor.
#   scripts/verify.sh staging
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

env=${1:?which environment?}
name=storeops-$env
url=$(bash "$root/scripts/tf.sh" "$env" output -raw web_url)
wanted=$(bash "$root/scripts/tf.sh" "$env" output -raw web_task_definition)

# A rolled-back release leaves a healthy site on the old version, so being up isn't enough.
running=$(aws ecs describe-services --cluster "$name" --services web --query 'services[0].taskDefinition' --output text)
[[ $running == "$wanted" ]] || die "The release was rolled back. Running: $running. Wanted: $wanted. See docs/RUNBOOK.md#release-failed"

password=$(aws ssm get-parameter --with-decryption --name "/storeops/$env/web/DEMO_PASSWORD" --query Parameter.Value --output text)
[[ -z ${GITHUB_ACTIONS:-} ]] || echo "::add-mask::$password"
DEMO_PASSWORD=$password node "$root/scripts/smoke.mjs" "$url"
