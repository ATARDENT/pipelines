#!/usr/bin/env bash
set -euo pipefail

workspace=${SERVICE_CI_WORKSPACE:?Set SERVICE_CI_WORKSPACE}
repository=${SERVICE_REPO:?Set SERVICE_REPO}
[[ "$repository" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || { echo 'Invalid service repository' >&2; exit 2; }
source_commit=$(git -C "$workspace/source" rev-parse HEAD)
tools_commit=$(git -C "$workspace/tools" rev-parse HEAD)
[[ "$source_commit" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || exit 2
[[ "$tools_commit" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || exit 2
[[ "$(cat "$workspace/commit")" == "$source_commit" ]] || { echo 'Service commit changed' >&2; exit 2; }

hash_file() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | cut -d ' ' -f 1
    else
        sha256sum "$1" | cut -d ' ' -f 1
    fi
}

cache_root=${SERVICE_JAR_CACHE_ROOT:-$HOME/Library/Caches/harness/service-ci/jars-v1}
cache_dir="$cache_root/$(uname -m)/$repository/$source_commit/$tools_commit"
cached_jar="$cache_dir/service.jar"
cached_identity="$cache_dir/service.jar.identity"
workspace_jar="$workspace/image-context/service.jar"
workspace_identity="$workspace/image-context/service.jar.identity"

case "${1:-}" in
    save)
        if [[ ! -s "$workspace_jar" ]]; then
            echo 'No service jar to cache.'
            exit 0
        fi
        digest=$(hash_file "$workspace_jar")
        umask 077
        mkdir -p "$cache_dir"
        staging=$(mktemp "$cache_dir/.jar.XXXXXX")
        identity_staging=$(mktemp "$cache_dir/.identity.XXXXXX")
        trap 'rm -f "$staging" "$identity_staging"' EXIT
        cp "$workspace_jar" "$staging"
        [[ "$(hash_file "$staging")" == "$digest" ]] || { echo 'Jar changed while caching' >&2; exit 1; }
        printf '%s %s %s\n' "$source_commit" "$tools_commit" "$digest" > "$identity_staging"
        mv -f "$staging" "$cached_jar"
        mv -f "$identity_staging" "$cached_identity"
        echo "Cached service jar for $source_commit."
        ;;
    restore)
        if [[ ! -s "$cached_jar" || ! -s "$cached_identity" ]]; then
            echo "Service jar cache miss for $source_commit."
            exit 0
        fi
        read -r saved_source saved_tools saved_digest < "$cached_identity"
        if [[ "$saved_source" != "$source_commit" || "$saved_tools" != "$tools_commit" ||
              ! "$saved_digest" =~ ^[0-9a-f]{64}$ || "$(hash_file "$cached_jar")" != "$saved_digest" ]]; then
            echo 'Cached service jar failed identity validation; rebuilding.' >&2
            exit 0
        fi
        umask 077
        mkdir -p "$workspace/image-context"
        cp "$cached_jar" "$workspace_jar"
        cp "$cached_identity" "$workspace_identity"
        if [[ "$(hash_file "$workspace_jar")" != "$saved_digest" ]]; then
            rm -f "$workspace_jar" "$workspace_identity"
            echo 'Restored service jar failed checksum validation; rebuilding.' >&2
            exit 0
        fi
        echo "Restored service jar for $source_commit."
        ;;
    *) echo 'Usage: jar-cache.sh save|restore' >&2; exit 2 ;;
esac
