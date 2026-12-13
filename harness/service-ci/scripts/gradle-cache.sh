#!/usr/bin/env bash
set -euo pipefail

workspace=${SERVICE_CI_WORKSPACE:?Set SERVICE_CI_WORKSPACE to the shared Service CI workspace}
repository=${SERVICE_REPO:?Set SERVICE_REPO to the service repository name}
branch=${SERVICE_BRANCH:?Set SERVICE_BRANCH to the service branch name}
if [[ ! "$repository" =~ ^[a-z0-9][a-z0-9._-]*$ ]]; then
    printf 'Invalid service repository name for the Gradle cache.\n' >&2
    exit 2
fi
branch_hash=$(printf '%s' "$branch" | shasum -a 256 | cut -d ' ' -f 1)
cache_dir="${SERVICE_GRADLE_CACHE_ROOT:-$HOME/Library/Caches/harness/service-ci/gradle-v1}/$(uname -m)/$repository"
snapshot="$cache_dir/$branch_hash.tar"
gradle_home="$workspace/gradle-build"
export COPYFILE_DISABLE=1

case "${1:-}" in
    restore)
        if [[ ! -r "$snapshot" ]]; then
            printf 'Gradle cache miss for %s (%s).\n' "$repository" "$branch"
            exit 0
        fi
        if [[ -e "$gradle_home" ]]; then
            printf 'Gradle home already exists in this workspace. Keeping its contents.\n'
            exit 0
        fi
        staging=$(mktemp -d "$workspace/.gradle-restore.XXXXXX")
        trap 'rm -rf "$staging"' EXIT
        tar -xf "$snapshot" -C "$staging" --no-same-owner
        mv "$staging" "$gradle_home"
        printf 'Restored Gradle dependencies and wrapper cache for %s (%s).\n' "$repository" "$branch"
        ;;
    save)
        paths=()
        for path in caches/modules-2 wrapper/dists; do
            if [[ -d "$gradle_home/$path" ]]; then
                paths+=("$path")
            fi
        done
        if (( ${#paths[@]} == 0 )); then
            printf 'No Gradle dependencies or wrapper distribution to save.\n'
            exit 0
        fi
        umask 077
        mkdir -p "$cache_dir"
        staging=$(mktemp "$cache_dir/.gradle-snapshot.XXXXXX")
        trap 'rm -f "$staging"' EXIT
        (
            cd "$gradle_home"
            find "${paths[@]}" -type f ! -name '*.lock' ! -name '*.lck' \
                ! -name '*.part' ! -name 'gc.properties' -print0 |
                tar -cf "$staging" --null -T -
        )
        mv -f "$staging" "$snapshot"
        printf 'Saved Gradle dependencies and wrapper cache for %s (%s).\n' "$repository" "$branch"
        ;;
    *) exit 2 ;;
esac
