#!/bin/sh
set -eu
umask 077

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
workspace=$(pwd -P)
export KUBECONFIG="$workspace/.ministack-smoke-kubeconfig"
export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_DEFAULT_REGION=us-east-1
trap 'rm -f "$KUBECONFIG"' EXIT

endpoint=http://host.docker.internal:4566
cluster_name=ministack-local
aws --endpoint-url="$endpoint" eks wait cluster-active --name "$cluster_name"
aws --endpoint-url="$endpoint" eks update-kubeconfig \
  --name "$cluster_name" --kubeconfig "$KUBECONFIG"
cluster=$(kubectl config view --raw -o jsonpath='{.clusters[0].name}')
server=$(kubectl config view --raw -o jsonpath='{.clusters[0].cluster.server}')
runner_server=$(printf '%s' "$server" | sed 's/127\.0\.0\.1/host.docker.internal/')
kubectl config set-cluster "$cluster" --server="$runner_server" \
  --tls-server-name=127.0.0.1 >/dev/null
kubectl get nodes

phase() {
  kubectl get rollout smoke -n argo-smoke -o jsonpath='{.status.phase}'
}

wait_phase() {
  desired=$1
  i=0
  while [ "$i" -lt 90 ]; do
    current=$(phase)
    [ "$current" = "$desired" ] && return 0
    [ "$current" = Degraded ] && { echo 'Rollout is degraded' >&2; return 1; }
    i=$((i + 1))
    sleep 5
  done
  echo "Timed out waiting for rollout phase $desired; current phase: $current" >&2
  return 1
}

case "${1:-}" in
  prepare)
    helm upgrade --install argo-rollouts argo-rollouts \
      --repo https://argoproj.github.io/argo-helm \
      --version 2.44.0 --namespace argo-rollouts --create-namespace \
      --wait --atomic --timeout 15m
    kubectl delete namespace argo-smoke --ignore-not-found --wait=true
    kubectl apply -f "$script_dir/rollout.yaml"
    wait_phase Healthy
    kubectl patch rollout smoke -n argo-smoke --type=json \
      -p='[{"op":"replace","path":"/spec/template/spec/containers/0/image","value":"nginx:1.28-alpine"}]'
    wait_phase Paused
    kubectl get rollout smoke -n argo-smoke -o wide
    kubectl get pods -n argo-smoke -o wide
    ;;
  promote)
    [ "$(phase)" = Paused ] || { echo 'Expected a paused canary before approval' >&2; exit 1; }
    case "$(uname -m)" in
      aarch64|arm64) arch=arm64 ;;
      x86_64|amd64) arch=amd64 ;;
      *) echo 'Unsupported runner architecture' >&2; exit 1 ;;
    esac
    plugin="$workspace/kubectl-argo-rollouts"
    trap 'rm -f "$KUBECONFIG" "$plugin"' EXIT
    curl -fsSL -o "$plugin" \
      "https://github.com/argoproj/argo-rollouts/releases/download/v1.11.0/kubectl-argo-rollouts-linux-$arch"
    chmod 755 "$plugin"
    PATH="$workspace:$PATH"; export PATH
    kubectl argo rollouts promote smoke -n argo-smoke
    kubectl argo rollouts status smoke -n argo-smoke --timeout 10m
    kubectl get rollout smoke -n argo-smoke -o wide
    ;;
  *) echo 'Usage: ci.sh prepare|promote' >&2; exit 2 ;;
esac
