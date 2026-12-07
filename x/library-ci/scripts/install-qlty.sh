#!/usr/bin/env bash
set -euo pipefail
workspace=${LIBRARY_CI_WORKSPACE:-/tmp/library-ci}
tools="$workspace/tools"
mkdir -p "$tools"
machine=$(uname -m)
case "$machine" in
    aarch64|arm64)
        target=aarch64-unknown-linux-gnu
        checksum=d63f8f648038ae453de9e6b4f93347373efe1b1e440c09b535a07b036b3001a6
        ;;
    x86_64|amd64)
        target=x86_64-unknown-linux-gnu
        checksum=de6576e0800883dd66456e374042034fa7fca845a48865aae49ae139b4472311
        ;;
    *)
        printf 'Unsupported Linux architecture for Qlty: %s\n' "$machine" >&2
        exit 1
        ;;
esac

asset="qlty-$target.tar.xz"
scratch=$(mktemp -d "$tools/.qlty-install.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
printf 'Installing Qlty v0.671.0 for %s\n' "$target"
curl -fsSL --retry 2 -o "$scratch/$asset" "https://github.com/qltysh/qlty/releases/download/v0.671.0/$asset"
(
    cd "$scratch"
    printf '%s  %s\n' "$checksum" "$asset" | sha256sum -c -
    tar -xJf "$asset"
)
binary=$(find "$scratch" -type f -name qlty -print -quit)
if [[ ! -x "$binary" ]]; then
    echo 'Qlty release archive did not contain an executable qlty binary.' >&2
    exit 1
fi
"$binary" --version
mv -f -- "$binary" "$tools/qlty"
