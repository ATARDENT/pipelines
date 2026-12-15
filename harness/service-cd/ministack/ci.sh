#!/bin/sh
set -eu
umask 077

namespace=ms-trans-event-notif-local
rollout=ms-trans-event-notif
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
workspace=$(pwd -P)
export KUBECONFIG="$workspace/.ministack-service-kubeconfig"
plugin="$workspace/kubectl-argo-rollouts"
port_forward_pid=
cleanup() {
  if [ -n "$port_forward_pid" ]; then kill "$port_forward_pid" 2>/dev/null || true; fi
  rm -f "$KUBECONFIG" "$plugin" "$workspace/.ministack-port-forward.log"
}
trap cleanup EXIT

endpoint=http://host.docker.internal:4566
cluster=ministack-local
export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_DEFAULT_REGION=us-east-1
aws --endpoint-url="$endpoint" eks wait cluster-active --name "$cluster"
server=$(aws --endpoint-url="$endpoint" eks describe-cluster --name "$cluster" \
  --query cluster.endpoint --output text)
token=$(aws --endpoint-url="$endpoint" eks get-token --cluster-name "$cluster" \
  --query status.token --output text)
[ -n "$token" ] && [ "$token" != None ] || { echo 'No MiniStack EKS token' >&2; exit 1; }
server=$(printf '%s' "$server" | sed 's/127\.0\.0\.1/host.docker.internal/')
case "$server" in https://host.docker.internal:*) ;; *) echo 'Unexpected EKS endpoint' >&2; exit 1 ;; esac
cat > "$KUBECONFIG" <<CONFIG
apiVersion: v1
kind: Config
clusters:
- name: $cluster
  cluster:
    server: $server
    insecure-skip-tls-verify: true
contexts:
- name: $cluster
  context:
    cluster: $cluster
    user: ministack-ci
current-context: $cluster
users:
- name: ministack-ci
  user:
    token: $token
CONFIG
chmod 600 "$KUBECONFIG"

phase() {
  kubectl get rollout "$rollout" -n "$namespace" -o jsonpath='{.status.phase}'
}

wait_ready_or_paused() {
  i=0
  while [ "$i" -lt 180 ]; do
    set -- $(kubectl get rollout "$rollout" -n "$namespace" \
      -o jsonpath='{.metadata.generation} {.status.observedGeneration} {.status.phase}')
    if [ "$#" -eq 3 ] && [ "$1" = "$2" ]; then
      current=$3
      case "$current" in
        Healthy|Paused) echo "Rollout phase: $current"; return 0 ;;
        Degraded) echo 'Rollout is degraded' >&2; return 1 ;;
      esac
    fi
    i=$((i + 1))
    sleep 5
  done
  echo 'Timed out waiting for the new Rollout generation' >&2
  return 1
}

smoke_service() {
  service=$1
  kubectl port-forward -n "$namespace" "service/$service" 18080:80 \
    > "$workspace/.ministack-port-forward.log" 2>&1 &
  port_forward_pid=$!
  i=0
  until curl -fsS --max-time 3 http://127.0.0.1:18080/actuator/health; do
    i=$((i + 1))
    if [ "$i" -ge 30 ]; then
      cat "$workspace/.ministack-port-forward.log" >&2
      echo "Health check failed through $service" >&2
      return 1
    fi
    sleep 2
  done
  echo "Health check passed through $service"
  kill "$port_forward_pid" 2>/dev/null || true
  wait "$port_forward_pid" 2>/dev/null || true
  port_forward_pid=
}

case "${1:-}" in
  prepare)
    image="${IMAGE:?Provide the published service image from Service CI}"
    case "$image" in
      atardent/ms_trans_event_notif@sha256:*)
        digest=${image#*@sha256:}
        printf '%s' "$digest" | grep -Eq '^[a-f0-9]{64}$' || { echo 'Invalid image digest' >&2; exit 2; }
        ;;
      atardent/ms_trans_event_notif:s-*)
        tag=${image#*:}
        printf '%s' "$tag" | grep -Eq '^s-[a-f0-9-]{36}$' || { echo 'Invalid Service CI UUID tag' >&2; exit 2; }
        ;;
      *) echo 'Expected an atardent/ms_trans_event_notif Service CI UUID tag or digest' >&2; exit 2 ;;
    esac
    kubectl get crd rollouts.argoproj.io >/dev/null
    kubectl rollout status deployment/notification-postgres -n "$namespace" --timeout=5m
    kubectl get secret ms-trans-event-notif-test -n "$namespace" >/dev/null
    sed "s|IMAGE_REPLACE|$image|" "$script_dir/rollout.yaml" | kubectl apply -f -
    wait_ready_or_paused
    if [ "$(phase)" = Paused ]; then
      smoke_service ms-trans-event-notif-canary
    else
      smoke_service ms-trans-event-notif-stable
    fi
    kubectl get rollout "$rollout" -n "$namespace" -o wide
    kubectl get pods -n "$namespace" -o wide
    ;;
  promote)
    image="${IMAGE:?Provide the same image digest used during prepare}"
    deployed=$(kubectl get rollout "$rollout" -n "$namespace" \
      -o jsonpath='{.spec.template.spec.containers[0].image}')
    [ "$deployed" = "$image" ] || { echo 'Rollout image changed after approval' >&2; exit 1; }
    case "$(uname -m)" in
      aarch64|arm64) arch=arm64 ;;
      x86_64|amd64) arch=amd64 ;;
      *) echo 'Unsupported runner architecture' >&2; exit 1 ;;
    esac
    curl -fsSL -o "$plugin" \
      "https://github.com/argoproj/argo-rollouts/releases/download/v1.11.0/kubectl-argo-rollouts-linux-$arch"
    chmod 755 "$plugin"
    PATH="$workspace:$PATH"; export PATH
    current=$(phase)
    if [ "$current" = Paused ]; then
      kubectl argo rollouts promote "$rollout" -n "$namespace"
    elif [ "$current" != Healthy ]; then
      echo "Cannot promote rollout in phase $current" >&2
      exit 1
    fi
    kubectl argo rollouts status "$rollout" -n "$namespace" --timeout 15m
    smoke_service ms-trans-event-notif-stable
    kubectl get rollout "$rollout" -n "$namespace" -o wide
    ;;
  *) echo 'Usage: ci.sh prepare|promote' >&2; exit 2 ;;
esac
