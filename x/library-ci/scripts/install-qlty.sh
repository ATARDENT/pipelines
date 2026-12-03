#!/usr/bin/env bash
set -euo pipefail
workspace=${LIBRARY_CI_WORKSPACE:-/tmp/library-ci}
tools="$workspace/tools"
mkdir -p "$tools"
asset=qlty-x86_64-unknown-linux-gnu.tar.xz
curl -fsSL --retry 2 -o "$tools/$asset" "https://github.com/qltysh/qlty/releases/download/v0.671.0/$asset"
(
    cd "$tools"
    printf '%s  %s\n' de6576e0800883dd66456e374042034fa7fca845a48865aae49ae139b4472311 "$asset" | sha256sum -c -
    tar -xJf "$asset"
    binary=$(find . -type f -name qlty -print -quit)
    [[ -x "$binary" ]]
    if [[ "$binary" != "./qlty" ]]; then mv "$binary" ./qlty; fi
    ./qlty --version
)
