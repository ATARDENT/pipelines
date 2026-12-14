#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
workspace=$(CDPATH= cd -- "$root/../../../.." && pwd -P)
plan=$workspace/ministack.tfplan
export TF_IN_AUTOMATION=1 TF_INPUT=0
export TF_DATA_DIR=$workspace/.terraform-ministack-ci
: "${AWS_ACCESS_KEY_ID:?}"
: "${AWS_SECRET_ACCESS_KEY:?}"
: "${TF_VAR_cluster_name:?}"

tf() { terraform -chdir="$root" "$@"; }

case "${1:-}" in
  plan)
    cat > "$root/ci_backend.tf" <<'BACKEND'
terraform {
  backend "s3" {
    bucket                      = "pipelines-ministack-ci-state"
    key                         = "eks/terraform.tfstate"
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
    if [ "${ACTION:-}" = destroy ]; then
      tf plan -destroy -input=false -no-color -out="$plan"
    else
      tf plan -input=false -no-color -out="$plan"
    fi
    tf show -no-color "$plan"
    ;;
  apply)
    test -s "$plan"
    tf apply -input=false -no-color "$plan"
    if [ "${ACTION:-}" != destroy ]; then tf output cluster_name; fi
    ;;
  *) echo 'Usage: ci.sh plan|apply' >&2; exit 2 ;;
esac
