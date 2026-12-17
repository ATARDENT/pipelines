#!/bin/sh
set -eu

: "${ENV:?}"
: "${SERVICE:?}"
: "${IMAGE:?}"
case "$ENV/$SERVICE" in *[!a-z0-9_/-]*|*..*|/*|*/|*//*) exit 2 ;; esac
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
workspace=$(CDPATH= cd -- "$script_dir/../../.." && pwd -P)
profile="$workspace/infras/deployments/$ENV/$SERVICE.conf"
[ -f "$profile" ] || { echo "No GitOps deployment profile: $ENV/$SERVICE" >&2; exit 2; }
. "$profile"
[ "${CLUSTER_KIND:-}" = ministack ] || { echo 'No local image mirror needed'; exit 0; }
: "${IMAGE_REPOSITORY:?}"
: "${ECR_ENDPOINT:?}"
case "$ECR_ENDPOINT" in http://host.docker.internal:4566) ;; *) echo 'Unexpected MiniStack ECR endpoint' >&2; exit 2 ;; esac
case "$IMAGE" in
  "$IMAGE_REPOSITORY"@sha256:*)
    digest=${IMAGE#*@sha256:}
    printf '%s' "$digest" | grep -Eq '^[a-f0-9]{64}$' || exit 2
    tag=sha-$(printf '%s' "$digest" | cut -c1-32) ;;
  "$IMAGE_REPOSITORY":s-*)
    tag=${IMAGE#*:}
    printf '%s' "$tag" | grep -Eq '^s-[a-f0-9-]{36}$' || exit 2 ;;
  *) echo "Unexpected image for $SERVICE: $IMAGE" >&2; exit 2 ;;
esac

case "${1:-}" in
  setup)
    export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_DEFAULT_REGION=us-east-1
    if ! aws --endpoint-url="$ECR_ENDPOINT" ecr describe-repositories --repository-names "$SERVICE" >/dev/null 2>&1; then
      aws --endpoint-url="$ECR_ENDPOINT" ecr create-repository --repository-name "$SERVICE" >/dev/null
    fi
    echo "MiniStack ECR repository ready: $SERVICE"
    ;;
  copy)
    destination="${ECR_ENDPOINT#http://}/$SERVICE:$tag"
    echo "Mirroring $IMAGE to MiniStack ECR as $SERVICE:$tag"
    skopeo copy --retry-times 3 --override-arch arm64 --dest-tls-verify=false \
      "docker://docker.io/$IMAGE" "docker://$destination"
    ;;
  *) echo 'Usage: mirror-local-image.sh setup|copy' >&2; exit 2 ;;
esac
