#!/bin/sh
set -eu
umask 077

fail() { echo "$*" >&2; exit 2; }
: "${ENV:?Select an environment}"
: "${SERVICE:?Select a service}"
: "${ACTION:?Select an action}"
: "${NAMESPACE:?Select a namespace}"
case "$ENV" in local|sit|prod) ;; *) fail "Unsupported environment: $ENV" ;; esac
case "$ACTION" in destroy-deployment|restart-deployment|scale-deployment|restart-pods) ;; *) fail "Unsupported action: $ACTION" ;; esac
case "$SERVICE" in ''|[!a-z]*|*[!a-z0-9_]*) fail 'Invalid service key' ;; esac
case "$NAMESPACE" in ''|[!a-z0-9]*|*[!a-z0-9-]*|*-) fail 'Invalid namespace' ;; esac
[ "${#NAMESPACE}" -le 63 ] || fail 'Namespace is too long'

workspace=$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd -P)
profile="$workspace/infras/k8s-operations/$ENV/$SERVICE.conf"
[ -f "$profile" ] || fail "No GitOps operations profile: $ENV/$SERVICE"
requested_namespace=$NAMESPACE
unset NAMESPACE CLUSTER_KIND MINISTACK_CLUSTER WORKLOAD_KIND WORKLOAD_NAME
# This profile is reviewed GitOps code from the pinned infras checkout.
. "$profile"
: "${NAMESPACE:?GitOps profile needs NAMESPACE}"
: "${WORKLOAD_NAME:?GitOps profile needs WORKLOAD_NAME}"
: "${WORKLOAD_KIND:?GitOps profile needs WORKLOAD_KIND}"
[ "$requested_namespace" = "$NAMESPACE" ] || fail "Namespace does not match GitOps profile: $NAMESPACE"
case "$WORKLOAD_KIND" in deployment|rollout) ;; *) fail 'Unsupported workload kind' ;; esac
case "$WORKLOAD_NAME" in ''|[!a-z0-9]*|*[!a-z0-9-]*|*-) fail 'Invalid workload name' ;; esac
if [ "$ACTION" = scale-deployment ]; then
  case "${REPLICAS:-}" in ''|*[!0-9]*) fail 'Scale needs a nonnegative integer replica count' ;; esac
  [ "$REPLICAS" -le 10000 ] || fail 'Replica count exceeds 10000'
fi

export KUBECONFIG="$workspace/.k8s-operations-kubeconfig"
trap 'rm -f "$KUBECONFIG"' EXIT HUP INT TERM
case "${CLUSTER_KIND:-}" in
  ministack)
    [ "$ENV" = local ] || fail 'MiniStack profile must be local'
    : "${MINISTACK_CLUSTER:?Profile needs MINISTACK_CLUSTER}"
    export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_DEFAULT_REGION=us-east-1
    endpoint=http://host.docker.internal:4566
    aws --endpoint-url="$endpoint" eks wait cluster-active --name "$MINISTACK_CLUSTER"
    server=$(aws --endpoint-url="$endpoint" eks describe-cluster --name "$MINISTACK_CLUSTER" --query cluster.endpoint --output text)
    token=$(aws --endpoint-url="$endpoint" eks get-token --cluster-name "$MINISTACK_CLUSTER" --query status.token --output text)
    [ -n "$token" ] && [ "$token" != None ] || fail 'No MiniStack EKS token'
    server=$(printf '%s' "$server" | sed 's/127\.0\.0\.1/host.docker.internal/')
    case "$server" in https://host.docker.internal:*) ;; *) fail 'Unexpected MiniStack endpoint' ;; esac
    cat > "$KUBECONFIG" <<CONFIG
apiVersion: v1
kind: Config
clusters:
- name: target
  cluster:
    server: $server
    insecure-skip-tls-verify: true
contexts:
- name: target
  context:
    cluster: target
    user: operator
current-context: target
users:
- name: operator
  user:
    token: $token
CONFIG
    ;;
  kubeconfig-secret)
    [ "$ENV" = sit ] || [ "$ENV" = prod ] || fail 'VKE profile must be SIT or production'
    : "${KUBECONFIG_B64:?Select the VKE kubeconfig Harness secret}"
    printf '%s' "$KUBECONFIG_B64" | base64 -d > "$KUBECONFIG" || fail 'Invalid kubeconfig secret'
    ;;
  *) fail 'Unsupported cluster kind' ;;
esac
chmod 600 "$KUBECONFIG"
kubectl cluster-info >/dev/null
kubectl get namespace "$NAMESPACE" >/dev/null
kubectl -n "$NAMESPACE" get "$WORKLOAD_KIND" "$WORKLOAD_NAME" -o name
echo "Target: $ENV $NAMESPACE $WORKLOAD_KIND/$WORKLOAD_NAME; action: $ACTION"

case "$ACTION" in
  destroy-deployment)
    kubectl -n "$NAMESPACE" delete "$WORKLOAD_KIND" "$WORKLOAD_NAME" --wait=true
    ;;
  restart-deployment)
    if [ "$WORKLOAD_KIND" = deployment ]; then
      kubectl -n "$NAMESPACE" rollout restart "deployment/$WORKLOAD_NAME"
      kubectl -n "$NAMESPACE" rollout status "deployment/$WORKLOAD_NAME" --timeout=10m
    else
      timestamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)
      kubectl -n "$NAMESPACE" patch rollout "$WORKLOAD_NAME" --type=merge \
        -p "{\"spec\":{\"restartAt\":\"$timestamp\"}}"
      kubectl -n "$NAMESPACE" get rollout "$WORKLOAD_NAME" -o wide
    fi
    ;;
  scale-deployment)
    echo "Initial $WORKLOAD_KIND/$WORKLOAD_NAME state:"
    kubectl -n "$NAMESPACE" get "$WORKLOAD_KIND" "$WORKLOAD_NAME" -o wide
    kubectl -n "$NAMESPACE" scale "$WORKLOAD_KIND/$WORKLOAD_NAME" --replicas="$REPLICAS"
    echo "Waiting for $WORKLOAD_KIND/$WORKLOAD_NAME to reach $REPLICAS available replicas"
    attempt=0
    while [ "$attempt" -lt 120 ]; do
      state=$(kubectl -n "$NAMESPACE" get "$WORKLOAD_KIND" "$WORKLOAD_NAME" -o json)
      counts=$(printf '%s' "$state" | jq -r '[.metadata.generation, (.status.observedGeneration // 0), .spec.replicas, (.status.replicas // 0), (.status.readyReplicas // 0), (.status.availableReplicas // 0)] | @tsv')
      read -r generation observed desired current ready available <<COUNTS
$counts
COUNTS
      if [ "$observed" -ge "$generation" ] && [ "$desired" -eq "$REPLICAS" ] &&
         [ "$current" -eq "$REPLICAS" ] && [ "$ready" -eq "$REPLICAS" ] &&
         [ "$available" -eq "$REPLICAS" ]; then
        echo "Scale complete: desired=$desired current=$current ready=$ready available=$available"
        kubectl -n "$NAMESPACE" get "$WORKLOAD_KIND" "$WORKLOAD_NAME" -o wide
        break
      fi
      if [ $((attempt % 6)) -eq 0 ]; then
        echo "Reconciling: desired=$desired current=$current ready=$ready available=$available"
      fi
      attempt=$((attempt + 1))
      [ "$attempt" -lt 120 ] || fail "Timed out waiting for $REPLICAS available replicas"
      sleep 5
    done
    ;;
  restart-pods)
    # Keep only pods whose ReplicaSet is owned by the selected workload.
    selector=$(kubectl -n "$NAMESPACE" get "$WORKLOAD_KIND" "$WORKLOAD_NAME" -o json |
      jq -r '.spec.selector.matchLabels | if length == 0 then empty else to_entries | map("\(.key)=\(.value)") | join(",") end')
    [ -n "$selector" ] || fail 'Workload has no matchLabels pod selector'
    replicasets=$(kubectl -n "$NAMESPACE" get replicasets -l "$selector" -o json |
      jq -r --arg name "$WORKLOAD_NAME" --arg kind "$(if [ "$WORKLOAD_KIND" = rollout ]; then echo Rollout; else echo Deployment; fi)" \
        '.items[] | select(any(.metadata.ownerReferences[]?; .name == $name and .kind == $kind)) | .metadata.name')
    [ -n "$replicasets" ] || fail 'No ReplicaSets owned by the selected workload'
    pods=$(kubectl -n "$NAMESPACE" get pods -l "$selector" -o json |
      jq -r --argjson owners "$(printf '%s\n' "$replicasets" | jq -R . | jq -s .)" \
        '.items[] | select(any(.metadata.ownerReferences[]?; .kind == "ReplicaSet" and (.name as $name | $owners | index($name)))) | .metadata.name')
    [ -n "$pods" ] || fail 'No owned pods to restart'
    printf '%s\n' "$pods" | while IFS= read -r pod; do
      kubectl -n "$NAMESPACE" delete pod "$pod" --wait=false
    done
    ;;
esac
