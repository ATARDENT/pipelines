#!/usr/bin/env bash
set -euo pipefail

workspace=${SERVICE_CI_WORKSPACE:-$PWD/service-ci}
cache_root=${SERVICE_TRIVY_CACHE_ROOT:-$HOME/Library/Caches/harness/service-ci/trivy-0.74-v1}
mode=${TRIVY_CACHE_MODE:?Set TRIVY_CACHE_MODE to restore or save}
database_list=${TRIVY_CACHE_DATABASES:?Set TRIVY_CACHE_DATABASES to db, java-db, or both}
workspace_cache="$workspace/trivy-cache"
export COPYFILE_DISABLE=1

case "$database_list" in
    db) databases=(db) ;;
    java-db) databases=(java-db) ;;
    both) databases=(db java-db) ;;
    *) printf 'Invalid Trivy database selection.\n' >&2; exit 2 ;;
esac

for database in "${databases[@]}"; do
    case "$database" in
        db) db_file=trivy.db; label=vulnerability ;;
        java-db) db_file=trivy-java.db; label='Java index' ;;
    esac
    snapshot="$cache_root/$database.tar"
    case "$mode" in
        restore)
            if [[ ! -r "$snapshot" ]]; then
                printf 'Trivy %s database cache miss.\n' "$label"
                continue
            fi
            if [[ -e "$workspace_cache/$database" ]]; then
                printf 'Trivy %s database already exists in this workspace.\n' "$label"
                continue
            fi
            mkdir -p "$workspace_cache"
            staging=$(mktemp -d "$workspace/.trivy-restore.XXXXXX")
            if tar -xf "$snapshot" -C "$staging" --no-same-owner \
                && [[ -s "$staging/$database/$db_file" && -s "$staging/$database/metadata.json" ]]; then
                mv "$staging/$database" "$workspace_cache/$database"
                printf 'Restored Trivy %s database from Delegate cache.\n' "$label"
            else
                printf 'Trivy %s cache snapshot is unreadable. Downloading a fresh database.\n' "$label" >&2
            fi
            rm -rf "$staging"
            ;;
        save)
            if [[ ! -s "$workspace_cache/$database/$db_file" || ! -s "$workspace_cache/$database/metadata.json" ]]; then
                printf 'No complete Trivy %s database to save.\n' "$label"
                continue
            fi
            umask 077
            mkdir -p "$cache_root"
            staging=$(mktemp "$cache_root/.${database}.XXXXXX")
            if tar -cf "$staging" -C "$workspace_cache" "$database"; then
                mv -f "$staging" "$snapshot"
                printf 'Saved Trivy %s database to Delegate cache.\n' "$label"
            else
                rm -f "$staging"
                exit 1
            fi
            ;;
        *) printf 'Invalid Trivy cache mode.\n' >&2; exit 2 ;;
    esac
done
