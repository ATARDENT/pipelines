#!/bin/sh
set -eu
umask 077

env=${1:?Usage: health-local.sh ENV SERVICE}
service=${2:?Usage: health-local.sh ENV SERVICE}
mode=${3:-check}
case "$mode" in check|serve) ;; *) echo 'Usage: health-local.sh ENV SERVICE [serve]' >&2; exit 2 ;; esac
case "$env/$service" in *[!a-z0-9_/-]*|*..*|/*|*/|*//*) echo 'Invalid environment or service' >&2; exit 2 ;; esac
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
root=$(CDPATH= cd -- "$script_dir/../.." && pwd -P)
gitops=${INFRAS_DIR:-$root/../internal_scripts}
profile="$gitops/deployments/$env/$service.conf"
[ -f "$profile" ] || { echo "Missing GitOps deployment profile: $profile" >&2; exit 2; }
. "$profile"
[ "${CLUSTER_KIND:-}" = ministack ] || { echo 'This helper is for MiniStack targets' >&2; exit 2; }
: "${MINISTACK_CLUSTER:?}"
: "${NAMESPACE:?}"
: "${ROLLOUT:?}"
: "${STABLE_SERVICE:?}"
: "${HEALTH_PATH:?}"
container="ministack-eks-000000000000-us-east-1-$MINISTACK_CLUSTER"
api=$(docker port "$container" 6443/tcp | head -n 1)
[ -n "$api" ] || { echo 'MiniStack Kubernetes API is not published' >&2; exit 1; }
cfg=$(mktemp /tmp/ministack-health.XXXXXX)
log=$(mktemp /tmp/ministack-forward.XXXXXX)
forward_pid=
cleanup() {
  if [ -n "$forward_pid" ]; then kill "$forward_pid" 2>/dev/null || true; wait "$forward_pid" 2>/dev/null || true; fi
  rm -f "$cfg" "$log"
}
trap cleanup EXIT
docker cp "$container:/etc/rancher/k3s/k3s.yaml" "$cfg" >/dev/null
chmod 600 "$cfg"
kubectl --kubeconfig="$cfg" config set-cluster default --server="https://$api" >/dev/null
kubectl --kubeconfig="$cfg" get rollout "$ROLLOUT" -n "$NAMESPACE" -o wide
phase=$(kubectl --kubeconfig="$cfg" get rollout "$ROLLOUT" -n "$NAMESPACE" -o jsonpath='{.status.phase}')
echo "Rollout phase: $phase"
port=${LOCAL_PORT:-18080}
kubectl --kubeconfig="$cfg" -n "$NAMESPACE" port-forward "service/$STABLE_SERVICE" "$port:80" > "$log" 2>&1 &
forward_pid=$!
i=0
until curl -fsS --max-time 3 "http://127.0.0.1:$port$HEALTH_PATH" 2>/dev/null; do
  i=$((i + 1))
  if [ "$i" -ge 12 ]; then cat "$log" >&2; exit 1; fi
  sleep 2
done
printf '\n'
if [ "$mode" = serve ]; then
  echo "Open http://127.0.0.1:$port$HEALTH_PATH"
  echo 'Press Ctrl+C to close the local port forward.'
  wait "$forward_pid"
fi
