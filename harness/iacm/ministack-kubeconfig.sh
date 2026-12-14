#!/bin/sh
set -eu
umask 077

: "${ENV:?}"
: "${WORKSPACE:?}"
[ "$ENV/$WORKSPACE" = local/argo-rollouts ] || { echo 'Expected local/argo-rollouts' >&2; exit 2; }

endpoint=http://host.docker.internal:4566
cluster=ministack-local
aws --endpoint-url="$endpoint" eks wait cluster-active --name "$cluster"
server=$(aws --endpoint-url="$endpoint" eks describe-cluster --name "$cluster" \
  --query cluster.endpoint --output text)
token=$(aws --endpoint-url="$endpoint" eks get-token --cluster-name "$cluster" \
  --query status.token --output text)
[ -n "$token" ] && [ "$token" != None ] || { echo 'No MiniStack EKS token' >&2; exit 1; }
server=$(printf '%s' "$server" | sed 's/127\.0\.0\.1/host.docker.internal/')
case "$server" in https://host.docker.internal:*) ;; *) echo 'Unexpected EKS endpoint' >&2; exit 1 ;; esac

config="$PWD/$ENV-$WORKSPACE.kubeconfig"
cat > "$config" <<KUBECONFIG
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
KUBECONFIG
chmod 600 "$config"
echo 'Prepared a short-lived MiniStack kubeconfig for Terraform.'
