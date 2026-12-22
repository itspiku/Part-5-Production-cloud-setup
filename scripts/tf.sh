#!/usr/bin/env bash
# Runs Terraform on one layer with the right state, settings and app version.
#
#   scripts/tf.sh foundation|production|staging|drill  plan|apply|destroy|output|state  [Terraform options]
#
# An environment keeps the version it is running. To release another one, set WEB_DIGEST.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

env=${1:?which layer?} command=${2:?plan, apply, destroy, output or state?}
shift 2
account=$(account_id)

case $env in
  foundation) layer=foundation vars=() ;;
  production | staging | drill) layer=platform vars=("-var-file=$env.tfvars") ;;
  *) die "Unknown layer: $env" ;;
esac

dir=$root/terraform/$layer
# Separate folders, so switching environments can't mix up their state.
export TF_DATA_DIR=.terraform-$env
terraform -chdir="$dir" init -input=false -reconfigure -no-color \
  -backend-config="bucket=storeops-state-$account" \
  -backend-config="key=$env.tfstate" \
  -backend-config="region=$AWS_REGION" >/dev/null

if [[ $command == output || $command == state ]]; then
  exec terraform -chdir="$dir" "$command" "$@"
fi

if [[ $layer == platform ]]; then
  digest=${WEB_DIGEST:-$(released "$env")}
  if [[ -z $digest ]]; then
    # Destroying needs a value too, but never uses it.
    [[ $command == destroy ]] || die "$env has no release yet. Release the store app first, or set WEB_DIGEST."
    digest=sha256:$(printf '0%.0s' {1..64})
  fi
  vars+=("-var=web_image=$account.dkr.ecr.$AWS_REGION.amazonaws.com/storeops/web@$digest")
fi

# Waits for another run to finish instead of failing at once.
exec terraform -chdir="$dir" "$command" -input=false -lock-timeout=30m \
  -var-file=../common.tfvars "${vars[@]}" "$@"
