#!/bin/sh
set -eu
umask 077

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
stage_workspace=$(CDPATH= cd -- "$script_dir/../../.." && pwd -P)
gitops_root=$(CDPATH= cd -- "$stage_workspace/infras" && pwd -P)
: "${ENV:?Select local, sit, or prod}"
: "${WORKSPACE:?Select a GitOps workspace}"
: "${ACTION:?Select plan, apply, or destroy}"
: "${AWS_ACCESS_KEY_ID:?}"
: "${AWS_SECRET_ACCESS_KEY:?}"
case "$ENV" in local|sit|prod) ;; *) echo "Unsupported env: $ENV" >&2; exit 2 ;; esac
case "$ACTION" in plan|apply|destroy) ;; *) echo "Unsupported action: $ACTION" >&2; exit 2 ;; esac
case "$WORKSPACE" in
  ''|[!a-z]*|*[!a-z0-9_-]*) echo 'workspace must start with a lowercase letter and contain only lowercase letters, digits, hyphens, or underscores' >&2; exit 2 ;;
esac
[ "${#WORKSPACE}" -le 40 ] || { echo 'workspace must be at most 40 characters' >&2; exit 2; }

profile="$gitops_root/workspaces/$ENV/$WORKSPACE.conf"
[ -f "$profile" ] || { echo "No GitOps workspace profile: $ENV/$WORKSPACE" >&2; exit 2; }
# Profiles are reviewed code from the infras repository, like their Terraform roots.
. "$profile"
: "${STACK_ROOT:?Workspace profile has no STACK_ROOT}"
case "$STACK_ROOT" in stacks/*) ;; *) echo 'STACK_ROOT must be under stacks/' >&2; exit 2 ;; esac
root=$(CDPATH= cd -- "$gitops_root/$STACK_ROOT" && pwd -P)
case "$root/" in "$gitops_root/stacks/"*) ;; *) echo 'STACK_ROOT escapes the GitOps repository' >&2; exit 2 ;; esac
[ -f "$root/main.tf" ] || { echo "Missing Terraform root: $root" >&2; exit 2; }
case "${BACKEND_KIND:-}" in ministack|s3-configured|s3-generated) ;; *) echo 'Unsupported backend kind' >&2; exit 2 ;; esac
case "${VARIABLES_SECRET:-}" in none|required) ;; *) echo 'Unsupported variables secret setting' >&2; exit 2 ;; esac
case "${SSH_KEY_SECRET:-}" in none|required) ;; *) echo 'Unsupported SSH key setting' >&2; exit 2 ;; esac

plan="$stage_workspace/$ENV-$WORKSPACE.tfplan"
plan_json="$stage_workspace/$ENV-$WORKSPACE.plan.json"
export TF_IN_AUTOMATION=1 TF_INPUT=0
export TF_DATA_DIR="$stage_workspace/.terraform-$ENV-$WORKSPACE"
tf() { terraform -chdir="$root" "$@"; }
if [ -n "${PREPARED_FILE:-}" ]; then
  case "$PREPARED_FILE" in *[!a-zA-Z0-9_.-]*|'') echo 'Invalid prepared file name' >&2; exit 2 ;; esac
  case "${PREPARED_TARGET:-}" in /tmp/harness-iacm-*) ;; *) echo 'Invalid prepared target path' >&2; exit 2 ;; esac
  case "$PREPARED_TARGET" in *[!a-zA-Z0-9_./-]*) echo 'Invalid prepared target path' >&2; exit 2 ;; esac
  source_config="$stage_workspace/$PREPARED_FILE"
  [ -s "$source_config" ] || { echo "Prepared file is missing: $PREPARED_FILE" >&2; exit 2; }
  # Plan and apply run in different containers, so recreate the provider path.
  cp "$source_config" "$PREPARED_TARGET"
  chmod 600 "$PREPARED_TARGET"
  rm -f "$source_config"
  trap 'rm -f "$PREPARED_TARGET"' EXIT
fi
if [ "$SSH_KEY_SECRET" = required ]; then
  : "${EXECUTION_ID:?The execution ID is required for the SSH key path}"
  case "$EXECUTION_ID" in *[!a-zA-Z0-9_-]*|'') echo 'Invalid execution ID' >&2; exit 2 ;; esac
  # A saved plan retains this path. Recreate it in the apply-stage container.
  ssh_key="/tmp/harness-iacm-$EXECUTION_ID.ssh-key"
  : "${WORKSPACE_SSH_PRIVATE_KEY:?Configure the workspace SSH private key secret}"
  printf '%s\n' "$WORKSPACE_SSH_PRIVATE_KEY" > "$ssh_key"
  chmod 600 "$ssh_key"
  trap 'rm -f "$ssh_key"' EXIT
  export TF_VAR_ssh_private_key_path="$ssh_key"
fi

init_backend() {
    case "$BACKEND_KIND" in
      ministack)
        cat > "$root/ci_backend.tf" <<BACKEND
terraform {
  backend "s3" {
    bucket                      = "pipelines-ministack-ci-state"
    key                         = "$ENV/$WORKSPACE/terraform.tfstate"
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
        ;;
      s3-configured|s3-generated)
        : "${STATE_BUCKET:?Configure the state bucket secret}"
        : "${STATE_REGION:?Configure the state region secret}"
        if [ "$BACKEND_KIND" = s3-generated ]; then
          cat > "$root/ci_backend.tf" <<'BACKEND'
terraform {
  backend "s3" {
    encrypt      = true
    use_lockfile = true
  }
}
BACKEND
        fi
        tf init -input=false -no-color \
          -backend-config="bucket=$STATE_BUCKET" \
          -backend-config="region=$STATE_REGION" \
          -backend-config="key=$ENV/$WORKSPACE/terraform.tfstate"
        ;;
    esac
}

case "${1:-}" in
  plan)
    if [ "$VARIABLES_SECRET" = required ]; then
      : "${WORKSPACE_TFVARS:?Configure the workspace Terraform variables secret}"
      printf '%s\n' "$WORKSPACE_TFVARS" > "$root/runtime.auto.tfvars"
    fi
    init_backend
    set --
    if [ -n "${PLAN_VAR_NAME:-}" ]; then
      case "$PLAN_VAR_NAME" in [!a-z]*|*[!a-z0-9_]*) echo 'Invalid PLAN_VAR_NAME' >&2; exit 2 ;; esac
      resource_name=$(printf '%s-%s' "$WORKSPACE" "$ENV" | tr '_' '-')
      set -- "-var=$PLAN_VAR_NAME=$resource_name"
    fi
    plan_log="$stage_workspace/$ENV-$WORKSPACE.plan.log"
    if [ "$ACTION" = destroy ]; then set -- -destroy "$@"; fi
    if tf plan -input=false -no-color "$@" -out="$plan" > "$plan_log" 2>&1; then
      rm -f "$plan_log"
    else
      cat "$plan_log" >&2
      rm -f "$plan_log"
      exit 1
    fi
    # The JSON contains sensitive values; never print or publish it.
    tf show -json "$plan" > "$plan_json"
    ;;
  apply)
    [ "$ACTION" = apply ] || [ "$ACTION" = destroy ] || { echo 'Apply requires action=apply or destroy' >&2; exit 2; }
    [ -s "$plan" ] || { echo "Saved plan is missing: $plan" >&2; exit 2; }
    init_backend
    tf apply -input=false -no-color "$plan"
    if [ "$ACTION" != destroy ] && [ -n "${OUTPUT_NAME:-}" ]; then tf output "$OUTPUT_NAME"; fi
    ;;
  *) echo 'Usage: ci.sh plan|apply' >&2; exit 2 ;;
esac
