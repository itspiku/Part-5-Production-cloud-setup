# shellcheck shell=bash
# Shared by the other scripts. Source it; don't run it.
set -euo pipefail
export MSYS_NO_PATHCONV=1 # Git Bash would otherwise rewrite names such as /storeops/…

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
command -v cygpath >/dev/null && root=$(cygpath -m "$root")

AWS_REGION=$(sed -n 's/^region *= *"\(.*\)"/\1/p' "$root/terraform/common.tfvars")
export AWS_REGION AWS_DEFAULT_REGION=$AWS_REGION AWS_PAGER=""

die() {
  echo "$*" >&2
  exit 1
}

account_id() {
  aws sts get-caller-identity --query Account --output text || die "Sign in to AWS first. See docs/SETUP.md"
}

# The version an environment is running, as an image digest. Empty if it never had a release.
released() {
  aws ssm get-parameter --name "/storeops-releases/$1/web" --query Parameter.Value --output text 2>/dev/null || true
}
