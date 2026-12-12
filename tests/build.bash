#!/bin/bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export PATH="$PWD/tests/mocks:$PATH"
export MANIFEST_DIR="$scratch" SKOPEO_LOG="$scratch/skopeo.log"
unset DOCKERHUB_USERNAME DOCKERHUB_TOKEN

amd64=sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
arm64=sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
image='docker.io/library/alpine'
options=(--ocipath "$scratch/oci" --rootfspath "$scratch/rootfs" --output "$scratch/out.tar.xz")

manifest_index() {
  jq -n --args '{
    schemaVersion: 2,
    manifests: [$ARGS.positional[] | split(",") | {
      platform: {os: .[0], architecture: .[1]}, digest: .[2]
    }]
  }' -- "$@" > "$scratch/alpine:3.25.json"
}

expect_build_failure() {
  local error=$1
  shift
  if bash ./build.bash "$image" 3.25 "${options[@]}" "$@" > "$scratch/output" 2>&1; then
    printf 'Build succeeded when expecting %s\n' "$error" >&2
    exit 1
  fi
  rg -Fq -- "$error" "$scratch/output"
}

manifest_index "linux,arm64,$arm64" "windows,amd64,$arm64"
expect_build_failure 'found 0'
manifest_index "linux,amd64,$amd64" "linux,amd64,$arm64"
expect_build_failure 'found 2'

manifest_index "linux,arm64,$arm64" "linux,amd64,$amd64"
bash ./build.bash "$image" 3.25 "${options[@]}"
rg -Fq "copy --retry-times 3 docker://$image@$amd64" "$SKOPEO_LOG"

printf '%s\n' '{"schemaVersion":2,"config":{"digest":"sha256:example"},"layers":[]}' > "$scratch/alpine:3.25.json"
single_digest=$(skopeo manifest-digest "$scratch/alpine:3.25.json")
cp "$scratch/alpine:3.25.json" "$scratch/alpine@$single_digest.json"
bash ./build.bash "$image" 3.25 "${options[@]}"
rg -Fq "copy --retry-times 3 docker://$image@$single_digest" "$SKOPEO_LOG"

export IMAGE_CONFIG='{"os":"linux","architecture":"arm64"}'
expect_build_failure 'Could not verify a linux/amd64 image config'
unset IMAGE_CONFIG
expect_build_failure 'Expected a full SHA-256 manifest digest.' --digest invalid

# The tag is now unavailable. A pinned build should still use the same image.
rm "$scratch/alpine:3.25.json"
: > "$SKOPEO_LOG"
bash ./build.bash "$image" 3.25 "${options[@]}" --digest "$single_digest"
rg -Fq "inspect --retry-times 3 --raw docker://$image@$single_digest" "$SKOPEO_LOG"
xz -t "$scratch/out.tar.xz"
mkdir "$scratch/extracted"
tar -xJf "$scratch/out.tar.xz" -C "$scratch/extracted"
rg -Fxq 'VERSION_ID=3.25' "$scratch/extracted/etc/os-release"

# Registry ports and Docker-specific tags are kept out of the OCI layout reference.
cp "$scratch/alpine@$single_digest.json" "$scratch/alpine:_test..json"
bash ./build.bash registry.example:5000/library/alpine _test. "${options[@]}"
rg -Fq "docker://registry.example:5000/library/alpine@$single_digest oci:registry.example%3A5000/library/alpine:sha256-${single_digest#sha256:}" "$SKOPEO_LOG"

echo 'Build tests passed.'
