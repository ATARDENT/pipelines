#!/bin/sh
set -eu
umask 077

: "${ENV:?}"
: "${WORKSPACE:?}"
: "${EXECUTION_ID:?}"
: "${STATE_BUCKET:?}"
case "$EXECUTION_ID" in *[!a-zA-Z0-9_-]*|'') echo 'Invalid execution ID' >&2; exit 2 ;; esac
case "$ENV" in local|sit|prod) ;; *) exit 2 ;; esac
case "$WORKSPACE" in ''|[!a-z]*|*[!a-z0-9_-]*) exit 2 ;; esac

plan="$ENV-$WORKSPACE.tfplan"
manifest="$ENV-$WORKSPACE.plan-identity.json"
prefix="s3://$STATE_BUCKET/ci-plans/$EXECUTION_ID/$ENV/$WORKSPACE"
if [ "$ENV" = local ]; then
  aws_s3() { aws --endpoint-url=http://host.docker.internal:4566 s3 "$@"; }
else
  aws_s3() { aws s3 "$@"; }
fi

case "${1:-}" in
  upload)
    test -s "$plan" && test -s "$manifest"
    aws_s3 cp "$plan" "$prefix/plan.tfplan" --sse AES256
    aws_s3 cp "$manifest" "$prefix/identity.json" --sse AES256
    echo "Saved the reviewed plan for this execution."
    ;;
  download)
    aws_s3 cp "$prefix/plan.tfplan" "$plan"
    aws_s3 cp "$prefix/identity.json" "$manifest"
    chmod 600 "$plan" "$manifest"
    echo "Retrieved the approved plan."
    ;;
  delete)
    aws_s3 rm "$prefix/plan.tfplan"
    aws_s3 rm "$prefix/identity.json"
    echo "Removed the temporary plan artifact."
    ;;
  *) echo 'Usage: plan-artifact.sh upload|download|delete' >&2; exit 2 ;;
esac
