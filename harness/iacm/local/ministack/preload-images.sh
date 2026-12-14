#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")" && pwd)
cluster_name=${MINISTACK_CLUSTER_NAME:-pipelines-ministack-sit}
cluster="ministack-eks-000000000000-us-east-1-$cluster_name"
mkdir -p "$root/.state"
archive=$(mktemp "$root/.state/image.XXXXXX")
trap 'rm -f "$archive"' EXIT

for image in \
  rancher/mirrored-pause:3.6 \
  quay.io/argoproj/argo-rollouts:v1.11.0 \
  nginx:1.27-alpine \
  nginx:1.28-alpine; do
  if ! docker image inspect "$image" >/dev/null 2>&1; then
    docker pull --platform linux/arm64 "$image"
  fi
  docker save --platform linux/arm64 -o "$archive" "$image"
  docker cp "$archive" "$cluster:/var/lib/rancher/k3s/pipeline-preload.tar"
  docker exec "$cluster" /bin/ctr \
    --address /run/k3s/containerd/containerd.sock \
    --namespace k8s.io images import \
    /var/lib/rancher/k3s/pipeline-preload.tar
done
docker exec "$cluster" rm -f /var/lib/rancher/k3s/pipeline-preload.tar
