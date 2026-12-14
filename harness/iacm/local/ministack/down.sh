#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")" && pwd)
tfroot="$root/terraform"
if [[ -f "$tfroot/terraform.tfstate" ]]; then
  docker run --rm \
    -v "$tfroot:/work" -w /work \
    -e TF_IN_AUTOMATION=1 \
    hashicorp/terraform:1.13.5 destroy -input=false -auto-approve
fi
docker compose -f "$root/compose.yaml" down
