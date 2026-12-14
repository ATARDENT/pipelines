#!/bin/sh
set -eu
umask 077

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
stage_workspace=$(CDPATH= cd -- "$script_dir/../../.." && pwd -P)
: "${ENV:?Select local, sit, or prod}"
: "${WORKSPACE:?Set a Terraform state namespace}"
: "${ACTION:?Select plan, apply, or destroy}"
: "${AWS_ACCESS_KEY_ID:?}"
: "${AWS_SECRET_ACCESS_KEY:?}"
case "$ENV" in local|sit|prod) ;; *) echo "Unsupported env: $ENV" >&2; exit 2 ;; esac
case "$ACTION" in plan|apply|destroy) ;; *) echo "Unsupported action: $ACTION" >&2; exit 2 ;; esac
case "$WORKSPACE" in
  ''|[!a-z]*|*[!a-z0-9_-]*) echo 'workspace must start with a lowercase letter and contain only lowercase letters, digits, hyphens, or underscores' >&2; exit 2 ;;
esac
[ "${#WORKSPACE}" -le 40 ] || { echo 'workspace must be at most 40 characters' >&2; exit 2; }

cluster_slug=$(printf '%s' "$WORKSPACE" | tr '_' '-')
cluster_name="$cluster_slug-$ENV"
plan="$stage_workspace/$ENV-$WORKSPACE.tfplan"
export TF_IN_AUTOMATION=1 TF_INPUT=0
export TF_DATA_DIR="$stage_workspace/.terraform-$ENV-$WORKSPACE"

if [ "$ENV" = local ]; then
  root="$stage_workspace/infras/stacks/local/ministack"
  cluster_var="cluster_name=$cluster_name"
else
  root="$stage_workspace/infras/stacks/$ENV/vultr/vke"
  cluster_var="cluster_label=$cluster_name"
  : "${STATE_BUCKET:?Configure the state bucket secret}"
  : "${STATE_REGION:?Configure the state region secret}"
  : "${VULTR_API_KEY:?Configure the Vultr API key secret}"
fi
[ -f "$root/main.tf" ] || { echo "Missing Terraform root: $root" >&2; exit 2; }
tf() { terraform -chdir="$root" "$@"; }

case "${1:-}" in
  plan)
    if [ "$ENV" = local ]; then
      cat > "$root/ci_backend.tf" <<BACKEND
terraform {
  backend "s3" {
    bucket                      = "pipelines-ministack-ci-state"
    key                         = "local/$WORKSPACE/terraform.tfstate"
    region                      = "us-east-1"
    endpoints                   = { s3 = "http://host.docker.internal:4566" }
    use_path_style              = true
    use_lockfile                = true
    skip_credentials_validation = true
    skip_metadata_api_check     = true
    skip_requesting_account_id  = true
    skip_region_validation      = true
    skip_s3_checksum            = true
  }
}
BACKEND
      tf init -input=false -no-color
    else
      : "${VULTR_TFVARS:?Configure the env-specific Vultr Terraform variables secret}"
      printf '%s\n' "$VULTR_TFVARS" > "$root/runtime.auto.tfvars"
      tf init -input=false -no-color \
        -backend-config="bucket=$STATE_BUCKET" \
        -backend-config="region=$STATE_REGION" \
        -backend-config="key=$ENV/$WORKSPACE/terraform.tfstate"
    fi
    if [ "$ACTION" = destroy ]; then
      tf plan -destroy -input=false -no-color -var="$cluster_var" -out="$plan"
    else
      tf plan -input=false -no-color -var="$cluster_var" -out="$plan"
    fi
    tf show -no-color "$plan"
    ;;
  apply)
    [ "$ACTION" = apply ] || [ "$ACTION" = destroy ] || { echo 'Apply requires action=apply or destroy' >&2; exit 2; }
    [ -s "$plan" ] || { echo "Saved plan is missing: $plan" >&2; exit 2; }
    tf apply -input=false -no-color "$plan"
    if [ "$ACTION" != destroy ]; then
      if [ "$ENV" = local ]; then tf output cluster_name; else tf output cluster_id; fi
    fi
    ;;
  *) echo 'Usage: ci.sh plan|apply' >&2; exit 2 ;;
esac
