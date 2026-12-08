#!/usr/bin/env bash
# Run on a trusted publisher authenticated to Docker Hub.
set -euo pipefail

if (( $# != 5 )); then
    echo "usage: $0 IMAGE_TAR COMMIT_SHA DOCKER_HUB_REPOSITORY RELEASE_TAG GOLDEN_SBOM" >&2
    exit 2
fi

archive=$1
commit=$2
repository_path=${3#docker.io/}
tag=$4
golden=$5
[[ "$commit" =~ ^[0-9a-f]{40}$ ]]
if [[ ! "$repository_path" =~ ^[a-z0-9][a-z0-9_-]*/[a-z0-9]+([._-]+[a-z0-9]+)*$ ]]; then
    echo "Use docker.io/NAMESPACE/REPOSITORY or NAMESPACE/REPOSITORY for Docker Hub." >&2
    exit 2
fi
repository="docker.io/$repository_path"
[[ "$tag" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]]
[[ -f "$archive" && -f "$golden" ]]
: "${COSIGN_KEY:?Set the trusted Cosign signing key or KMS URI.}"
: "${COSIGN_PUBLIC_KEY:?Set the approved Cosign verification key.}"

root=$(cd "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
local_image="service-ci:$commit"
python3 - "$archive" "$local_image" <<'PY'
import json
import sys
import tarfile

with tarfile.open(sys.argv[1]) as archive:
    manifest = json.load(archive.extractfile("manifest.json"))
if len(manifest) != 1 or manifest[0]["RepoTags"] != [sys.argv[2]]:
    raise SystemExit("The release archive must contain only the expected commit-tagged image.")
PY

trivy image --input "$archive" --severity HIGH,CRITICAL --exit-code 1 \
    --no-progress --format table
trivy image --input "$archive" --no-progress --format cyclonedx --output "$scratch/sbom.json"
version=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["specVersion"])' "$scratch/sbom.json")
case "$version" in 1.6|1.7) ;; *) exit 1 ;; esac
cyclonedx validate --input-file "$scratch/sbom.json" --input-version "v1_${version#1.}" --fail-on-errors
python3 "$root/scripts/golden_sbom.py" "$golden" "$scratch/sbom.json"

docker load --input "$archive"
[[ "$(docker image inspect --format '{{ index .Config.Labels "org.opencontainers.image.revision" }}' "$local_image")" == "$commit" ]]
candidate="$repository:ci-candidate-$commit-$(openssl rand -hex 8)"
docker tag "$local_image" "$candidate"
docker push "$candidate"
digest=$(crane digest "$candidate")
[[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]]
artifact="$repository@$digest"

cosign sign --yes --key "$COSIGN_KEY" "$artifact"
cosign attest --yes --key "$COSIGN_KEY" --type cyclonedx --predicate "$scratch/sbom.json" "$artifact"
cosign verify --key "$COSIGN_PUBLIC_KEY" "$artifact" >/dev/null
cosign verify-attestation --key "$COSIGN_PUBLIC_KEY" --type cyclonedx "$artifact" >/dev/null

if existing=$(crane digest "$repository:$tag" 2>/dev/null); then
    [[ "$existing" == "$digest" ]] || { echo "Release tag $tag already points elsewhere." >&2; exit 1; }
else
    crane tag "$artifact" "$tag"
fi
[[ "$(crane digest "$repository:$tag")" == "$digest" ]]
printf 'Published and verified %s (%s)\n' "$repository:$tag" "$digest"
printf '%s\n' 'Index registration pending.'
