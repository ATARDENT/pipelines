#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")" && pwd)
pipelines_root=$(cd "$root/../../../.." && pwd)
gitops_root=${INTERNAL_SCRIPTS_DIR:-"$pipelines_root/../internal_scripts"}
tfroot="$gitops_root/stacks/local/ministack"
[[ -f "$tfroot/main.tf" ]] || { echo "Missing Terraform root: $tfroot" >&2; exit 1; }
if [[ -f "$tfroot/terraform.tfstate" ]]; then
  docker run --rm \
    -v "$tfroot:/work" -w /work \
    -e TF_IN_AUTOMATION=1 \
    hashicorp/terraform:1.13.5 destroy -input=false -auto-approve
fi
docker compose -f "$root/compose.yaml" down
