#!/bin/sh
set -eu
umask 077

: "${ENV:?Select an environment}"
: "${SERVICE:?Select a service}"
: "${IMAGE:?Provide the Service CI image}"
case "$ENV/$SERVICE" in
  *[!a-z0-9_/-]*|*..*|/*|*/|*//*|'') echo 'Invalid environment or service' >&2; exit 2 ;;
esac
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
workspace=$(CDPATH= cd -- "$script_dir/../../.." && pwd -P)
gitops="$workspace/infras"
profile="$gitops/deployments/$ENV/$SERVICE.conf"
[ -f "$profile" ] || { echo "No GitOps deployment profile: $ENV/$SERVICE" >&2; exit 2; }
. "$profile"
: "${NAMESPACE:?Profile needs NAMESPACE}"
: "${ROLLOUT:?Profile needs ROLLOUT}"
: "${IMAGE_REPOSITORY:?Profile needs IMAGE_REPOSITORY}"
: "${CLUSTER_KIND:?Profile needs CLUSTER_KIND}"
gitops_path() {
  case "$1" in deployments/*) ;; *) echo 'Deployment path must be under deployments/' >&2; exit 2 ;; esac
  resolved=$(CDPATH= cd -- "$(dirname -- "$gitops/$1")" && pwd -P)/$(basename -- "$1")
  case "$resolved" in "$gitops"/deployments/*) ;; *) echo 'Deployment path escapes GitOps repository' >&2; exit 2 ;; esac
  [ -e "$resolved" ] || { echo "Missing GitOps path: $1" >&2; exit 2; }
  printf '%s\n' "$resolved"
}
deploy_method=${DEPLOY_METHOD:-manifest}
case "$deploy_method" in
  manifest)
    : "${MANIFEST:?Profile needs MANIFEST}"
    manifest=$(gitops_path "$MANIFEST")
    [ -f "$manifest" ] || exit 2
    ;;
  helm)
    : "${CHART:?Profile needs CHART}"
    : "${VALUES:?Profile needs VALUES}"
    : "${HELM_RELEASE:?Profile needs HELM_RELEASE}"
    chart=$(gitops_path "$CHART")
    values=$(gitops_path "$VALUES")
    [ -f "$chart/Chart.yaml" ] && [ -f "$values" ] || { echo 'Invalid Helm chart or values path' >&2; exit 2; }
    ;;
  *) echo "Unsupported deployment method: $deploy_method" >&2; exit 2 ;;
esac
case "$IMAGE" in
  "$IMAGE_REPOSITORY"@sha256:*)
    digest=${IMAGE#*@sha256:}
    printf '%s' "$digest" | grep -Eq '^[a-f0-9]{64}$' || exit 2 ;;
  "$IMAGE_REPOSITORY":s-*)
    tag=${IMAGE#*:}
    printf '%s' "$tag" | grep -Eq '^s-[a-f0-9-]{36}$' || exit 2 ;;
  *) echo "Image must be $IMAGE_REPOSITORY at a digest or Service CI UUID tag" >&2; exit 2 ;;
esac
deployed_image=$IMAGE
if [ "$CLUSTER_KIND" = ministack ]; then
  : "${ECR_REGISTRY:?Profile needs ECR_REGISTRY}"
  case "$IMAGE" in
    *@sha256:*) local_tag=sha-$(printf '%s' "$digest" | cut -c1-32) ;;
    *:s-*) local_tag=$tag ;;
  esac
  deployed_image="$ECR_REGISTRY/$SERVICE:$local_tag"
fi

export KUBECONFIG="$workspace/.service-cd-kubeconfig"
plugin="$workspace/kubectl-argo-rollouts"
kubectl_bin="$workspace/kubectl"
helm_bin="$workspace/helm"
helm_archive="$workspace/helm.tar.gz"
port_forward_pid=
cleanup() {
  if [ -n "$port_forward_pid" ]; then kill "$port_forward_pid" 2>/dev/null || true; fi
  rm -f "$KUBECONFIG" "$plugin" "$kubectl_bin" "$kubectl_bin.sha256" "$helm_bin" "$helm_archive" "$helm_archive.sha256sum" "$workspace/.service-cd-port-forward.log"
}
trap cleanup EXIT
case "$(uname -m)" in aarch64|arm64) arch=arm64 ;; x86_64|amd64) arch=amd64 ;; *) echo 'Unsupported architecture' >&2; exit 2 ;; esac
kubectl_version=${KUBECTL_VERSION:-v1.31.4}
printf '%s' "$kubectl_version" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$' || { echo 'Invalid KUBECTL_VERSION' >&2; exit 2; }
kubectl_url="https://dl.k8s.io/release/$kubectl_version/bin/linux/$arch/kubectl"
curl -fsSL --retry 3 --connect-timeout 10 --max-time 180 -o "$kubectl_bin" "$kubectl_url"
curl -fsSL --retry 3 --connect-timeout 10 --max-time 30 -o "$kubectl_bin.sha256" "$kubectl_url.sha256"
expected=$(cat "$kubectl_bin.sha256")
printf '%s  %s\n' "$expected" "$kubectl_bin" | sha256sum -c - >/dev/null
chmod 755 "$kubectl_bin"
PATH="$workspace:$PATH"; export PATH
install_helm() {
  helm_version=${HELM_VERSION:-v4.3.1}
  printf '%s' "$helm_version" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$' || { echo 'Invalid HELM_VERSION' >&2; exit 2; }
  helm_url="https://get.helm.sh/helm-$helm_version-linux-$arch.tar.gz"
  curl -fsSL --retry 3 --connect-timeout 10 --max-time 180 -o "$helm_archive" "$helm_url"
  curl -fsSL --retry 3 --connect-timeout 10 --max-time 30 -o "$helm_archive.sha256sum" "$helm_url.sha256sum"
  expected=$(cut -d ' ' -f 1 "$helm_archive.sha256sum")
  printf '%s  %s\n' "$expected" "$helm_archive" | sha256sum -c - >/dev/null
  python3 - "$helm_archive" "$helm_bin" "$arch" <<'PY'
import shutil
import sys
import tarfile

with tarfile.open(sys.argv[1], "r:gz") as archive:
    source = archive.extractfile(f"linux-{sys.argv[3]}/helm")
    if source is None:
        raise SystemExit("Helm binary missing from archive")
    with source, open(sys.argv[2], "wb") as target:
        shutil.copyfileobj(source, target)
PY
  chmod 755 "$helm_bin"
}
case "$CLUSTER_KIND" in
  ministack)
    : "${MINISTACK_CLUSTER:?Profile needs MINISTACK_CLUSTER}"
    export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_DEFAULT_REGION=us-east-1
    endpoint=http://host.docker.internal:4566
    aws --endpoint-url="$endpoint" eks wait cluster-active --name "$MINISTACK_CLUSTER"
    server=$(aws --endpoint-url="$endpoint" eks describe-cluster --name "$MINISTACK_CLUSTER" --query cluster.endpoint --output text)
    token=$(aws --endpoint-url="$endpoint" eks get-token --cluster-name "$MINISTACK_CLUSTER" --query status.token --output text)
    [ -n "$token" ] && [ "$token" != None ] || { echo 'No MiniStack EKS token' >&2; exit 1; }
    server=$(printf '%s' "$server" | sed 's/127\.0\.0\.1/host.docker.internal/')
    case "$server" in https://host.docker.internal:*) ;; *) echo 'Unexpected MiniStack endpoint' >&2; exit 1 ;; esac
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
    user: deployer
current-context: target
users:
- name: deployer
  user:
    token: $token
CONFIG
    ;;
  kubeconfig-secret)
    : "${KUBECONFIG_B64:?Select a Harness kubeconfig secret}"
    printf '%s' "$KUBECONFIG_B64" | base64 -d > "$KUBECONFIG" ;;
  *) echo "Unsupported cluster kind: $CLUSTER_KIND" >&2; exit 2 ;;
esac
chmod 600 "$KUBECONFIG"
kubectl cluster-info >/dev/null
if ! kubectl get crd rollouts.argoproj.io >/dev/null 2>&1; then
  echo 'Argo Rollouts is not installed in the selected cluster. Apply its IaCM workspace before Service CD.' >&2
  exit 1
fi

phase() { kubectl get rollout "$ROLLOUT" -n "$NAMESPACE" -o jsonpath='{.status.phase}'; }
wait_ready_or_paused() {
  i=0
  echo "Waiting for Rollout $NAMESPACE/$ROLLOUT to become Healthy or Paused"
  while [ "$i" -lt 180 ]; do
    state=$(kubectl --request-timeout=10s get rollout "$ROLLOUT" -n "$NAMESPACE" \
      -o jsonpath='{.metadata.generation} {.status.observedGeneration} {.status.phase}' 2>&1) || {
      echo "Kubernetes API status check failed: $state" >&2
      state=
    }
    set -- $state
    if [ "$#" -eq 3 ] && [ "$1" = "$2" ]; then
      case "$3" in Healthy|Paused) echo "Rollout phase: $3"; return 0 ;; Degraded) return 1 ;; esac
    fi
    if [ $((i % 6)) -eq 0 ]; then
      echo "Rollout status after $((i * 5)) seconds:"
      kubectl --request-timeout=10s get rollout "$ROLLOUT" -n "$NAMESPACE" -o wide || true
      if [ -n "${POD_SELECTOR:-}" ]; then
        kubectl --request-timeout=10s get pods -n "$NAMESPACE" -l "$POD_SELECTOR" -o wide || true
        reasons=$(kubectl --request-timeout=10s get pods -n "$NAMESPACE" -l "$POD_SELECTOR" \
          -o jsonpath='{range .items[*]}{range .status.containerStatuses[*]}{.state.waiting.reason}{"\n"}{end}{end}' 2>/dev/null || true)
        if printf '%s\n' "$reasons" | grep -Eq '^(ImagePullBackOff|ErrImagePull|InvalidImageName|CreateContainerConfigError|CrashLoopBackOff)$'; then
          echo 'A rollout pod cannot start. Recent warning events:' >&2
          kubectl --request-timeout=10s get events -n "$NAMESPACE" --field-selector type=Warning --sort-by=.lastTimestamp | tail -12 >&2 || true
          return 1
        fi
      fi
    fi
    i=$((i + 1))
    sleep 5
  done
  echo 'Timed out waiting for Rollout readiness' >&2
  kubectl --request-timeout=10s get pods -n "$NAMESPACE" -o wide >&2 || true
  kubectl --request-timeout=10s get events -n "$NAMESPACE" --sort-by=.lastTimestamp | tail -12 >&2 || true
  return 1
}
smoke() {
  service=$1
  [ -n "${HEALTH_PATH:-}" ] || return 0
  kubectl port-forward -n "$NAMESPACE" "service/$service" 18080:80 > "$workspace/.service-cd-port-forward.log" 2>&1 &
  port_forward_pid=$!
  i=0
  until curl -fsS --max-time 3 "http://127.0.0.1:18080$HEALTH_PATH" >/dev/null; do
    i=$((i + 1))
    if [ $((i % 5)) -eq 0 ]; then echo "Waiting for $service health check ($i/30)"; fi
    if [ "$i" -ge 30 ]; then cat "$workspace/.service-cd-port-forward.log" >&2; return 1; fi
    sleep 2
  done
  kill "$port_forward_pid" 2>/dev/null || true
  wait "$port_forward_pid" 2>/dev/null || true
  port_forward_pid=
  echo "Health check passed through $service"
}

case "${1:-}" in
  prepare)
    case "$deploy_method" in
      manifest)
        sed "s|IMAGE_REPLACE|$deployed_image|g" "$manifest" | kubectl apply -f -
        ;;
      helm)
        install_helm
        case "${ADOPT_EXISTING:-false}" in true|false) ;; *) echo 'ADOPT_EXISTING must be true or false' >&2; exit 2 ;; esac
        helm lint "$chart" -f "$values" --set-string "image.ref=$deployed_image"
        set -- upgrade --install "$HELM_RELEASE" "$chart" --namespace "$NAMESPACE" \
          -f "$values" --set-string "image.ref=$deployed_image"
        if [ "${ADOPT_EXISTING:-false}" = true ]; then set -- "$@" --take-ownership; fi
        helm "$@"
        ;;
    esac
    wait_ready_or_paused
    if [ "$(phase)" = Paused ]; then smoke "${CANARY_SERVICE:?Profile needs CANARY_SERVICE}";
    else smoke "${STABLE_SERVICE:?Profile needs STABLE_SERVICE}"; fi
    kubectl get rollout "$ROLLOUT" -n "$NAMESPACE" -o wide
    ;;
  promote)
    deployed=$(kubectl get rollout "$ROLLOUT" -n "$NAMESPACE" -o jsonpath='{.spec.template.spec.containers[0].image}')
    [ "$deployed" = "$deployed_image" ] || { echo 'Rollout image changed after approval' >&2; exit 1; }
    curl -fsSL --retry 3 --connect-timeout 10 --max-time 300 -o "$plugin" "https://github.com/argoproj/argo-rollouts/releases/download/v1.11.0/kubectl-argo-rollouts-linux-$arch"
    chmod 755 "$plugin"
    current=$(phase)
    if [ "$current" = Paused ]; then kubectl argo rollouts promote "$ROLLOUT" -n "$NAMESPACE";
    elif [ "$current" != Healthy ]; then echo "Cannot promote phase $current" >&2; exit 1; fi
    kubectl argo rollouts status "$ROLLOUT" -n "$NAMESPACE" --timeout 15m
    smoke "${STABLE_SERVICE:?Profile needs STABLE_SERVICE}"
    ;;
  *) echo 'Usage: ci.sh prepare|promote' >&2; exit 2 ;;
esac
