#!/usr/bin/env bash
# Run on the provisioned Linux AMD64 worker with GraalVM and musl available.
set -euo pipefail

if (( $# != 5 )); then
    echo "usage: $0 CHECKOUT COMMIT_SHA NATIVE_BINARY_RELATIVE_PATH OUTPUT_DIR GOLDEN_DIR" >&2
    exit 2
fi

checkout=$(cd "$1" && pwd)
commit=$2
binary=$checkout/$3
mkdir -p "$4"
output=$(cd "$4" && pwd)
golden=$(cd "$5" && pwd)
root=$(cd "$(dirname "$0")/.." && pwd)

[[ "$(uname -s):$(uname -m)" == Linux:x86_64 ]]
[[ "$commit" =~ ^[0-9a-f]{40}$ && "$(git -C "$checkout" rev-parse HEAD)" == "$commit" ]]
[[ -f "$golden/native.cdx.json" && -f "$golden/native-dependencies.cdx.json" ]]
port=${SERVICE_CONTAINER_PORT:-8080}
health=${SERVICE_HEALTH_PATH:-/actuator/health}
[[ "$port" =~ ^[1-9][0-9]{0,4}$ ]] && (( port <= 65535 ))
[[ "$health" == /* ]]
cd "$checkout"
gradle=(bash ./gradlew --no-daemon --no-configuration-cache --console=plain)
"${gradle[@]}" -I "$root/service.init.gradle" -DserviceCiInventory=true -DserviceCiStaticNative=true \
    -PnativeBuild=true \
    nativeCompile nativeTest nativeComponentTest cyclonedxDirectBom

binary=$(realpath "$binary")
[[ "$binary" == "$checkout"/build/native/nativeCompile/* && -f "$binary" && -x "$binary" ]]
if readelf -l "$binary" | grep 'INTERP' || readelf -d "$binary" | grep '(NEEDED)'; then
    echo "This executable needs shared libraries. Select a compatible runtime image." >&2
    exit 1
fi

context=$(mktemp -d)
container=
cleanup() {
    if [[ -n "$container" ]]; then docker rm -f "$container" >/dev/null || true; fi
    rm -rf "$context"
}
trap cleanup EXIT
cp "$binary" "$context/service"

image="service-ci:$commit"
docker build --platform linux/amd64 --file "$root/Dockerfile.native" \
    --label "org.opencontainers.image.revision=$commit" --tag "$image" "$context"
container=$(docker run --detach --publish "127.0.0.1::$port" "$image")
endpoint=$(docker port "$container" "$port/tcp")
ready=false
for ((attempt=0; attempt<30; attempt++)); do
    if curl --fail --silent --max-time 3 "http://$endpoint$health" >/dev/null; then
        ready=true
        break
    fi
    sleep 2
done
if [[ "$ready" != true ]]; then
    docker logs "$container" >&2
    exit 1
fi
export SERVICE_BASE_URL="http://$endpoint"
"${gradle[@]}" -I "$root/service.init.gradle" -DserviceCiInventory=true \
    "-PserviceBaseUrl=$SERVICE_BASE_URL" blackBoxTest --rerun

cp build/reports/cyclonedx-direct/bom.json "$output/source-sbom.json"
cyclonedx validate --input-file "$output/source-sbom.json" --input-version v1_6 --fail-on-errors
python3 "$root/scripts/golden_sbom.py" "$golden/native-dependencies.cdx.json" "$output/source-sbom.json"
docker save --output "$output/service-image.tar" "$image"
trivy image --input "$output/service-image.tar" --severity HIGH,CRITICAL --exit-code 1 \
    --no-progress --format json --output "$output/trivy-image.json"
trivy image --input "$output/service-image.tar" --no-progress --format cyclonedx --output "$output/image-sbom.json"
version=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["specVersion"])' "$output/image-sbom.json")
case "$version" in 1.6|1.7) ;; *) exit 1 ;; esac
cyclonedx validate --input-file "$output/image-sbom.json" --input-version "v1_${version#1.}" --fail-on-errors
python3 "$root/scripts/golden_sbom.py" "$golden/native.cdx.json" "$output/image-sbom.json"
cp -R build/test-results "$output/test-results"
