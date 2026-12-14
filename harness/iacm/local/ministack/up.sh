#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")" && pwd)
pipelines_root=$(cd "$root/../../../.." && pwd)
gitops_root=${INTERNAL_SCRIPTS_DIR:-"$pipelines_root/../internal_scripts"}
tfroot="$gitops_root/stacks/local/ministack"
[[ -f "$tfroot/main.tf" ]] || { echo "Missing Terraform root: $tfroot" >&2; exit 1; }
state="$root/.state"
mkdir -p "$state"
if [[ -x "$state/bin/kubectl" ]]; then
  export PATH="$state/bin:$PATH"
fi
if [[ -x "$state/venv/bin/aws" ]]; then
  export PATH="$state/venv/bin:$PATH"
fi

if ! command -v aws >/dev/null; then
  echo 'Install AWS CLI before running this script.' >&2
  exit 1
fi

docker compose -f "$root/compose.yaml" up -d
for i in {1..60}; do
  if curl -fsS http://127.0.0.1:4566/_ministack/health >/dev/null; then break; fi
  sleep 2
done
curl -fsS http://127.0.0.1:4566/_ministack/health >/dev/null

if [[ ! -f "$tfroot/terraform.tfstate" ]]; then
  docker run --rm \
    -v "$tfroot:/work" -w /work \
    -e TF_IN_AUTOMATION=1 \
    hashicorp/terraform:1.13.5 init -input=false
  docker run --rm \
    -v "$tfroot:/work" -w /work \
    -e TF_IN_AUTOMATION=1 \
    hashicorp/terraform:1.13.5 apply -input=false -auto-approve
fi

export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_DEFAULT_REGION=us-east-1
aws --endpoint-url=http://127.0.0.1:4566 eks wait cluster-active --name pipelines-ministack-sit
aws --endpoint-url=http://127.0.0.1:4566 eks update-kubeconfig \
  --name pipelines-ministack-sit --kubeconfig "$state/kubeconfig"
chmod 600 "$state/kubeconfig"
KUBECONFIG="$state/kubeconfig" kubectl get nodes
cp "$state/kubeconfig" "$state/runner-kubeconfig"
cluster=$(KUBECONFIG="$state/runner-kubeconfig" kubectl config view --raw -o jsonpath='{.clusters[0].name}')
server=$(KUBECONFIG="$state/runner-kubeconfig" kubectl config view --raw -o jsonpath='{.clusters[0].cluster.server}')
KUBECONFIG="$state/runner-kubeconfig" kubectl config set-cluster "$cluster" \
  --server="${server/127.0.0.1/host.docker.internal}" \
  --tls-server-name=127.0.0.1 >/dev/null
chmod 600 "$state/runner-kubeconfig"
printf 'Kubeconfig: %s\n' "$state/kubeconfig"
printf 'Docker runner kubeconfig: %s\n' "$state/runner-kubeconfig"
