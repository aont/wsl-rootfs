#!/bin/bash
set -euo pipefail

project=$(cd -- "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export PATH="$project/tests/mocks:$PATH"
export API_DIR="$scratch/api" MANIFEST_DIR="$scratch/manifests" SKOPEO_LOG="$scratch/skopeo.log"
export GITHUB_REPOSITORY=test/rootfs GITHUB_RUN_ID=12345 GITHUB_RUN_ATTEMPT=2 GH_TOKEN=mock-token
export GITHUB_STEP_SUMMARY="$scratch/summary" HOME="$scratch/home"
unset DOCKERHUB_USERNAME DOCKERHUB_TOKEN

mkdir -p "$API_DIR" "$MANIFEST_DIR" "$HOME" "$scratch/work"
cd "$scratch/work"
git init -q
git -c user.name=Test -c user.email=test@example.com commit -qm initial --allow-empty
commit=$(git rev-parse HEAD)
arm64=sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
sha256=ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
today=$(date -u +%Y%m%d)

matrix=$(bash "$project/scripts/images.bash" all)
jq -e '.include | map(.id) == [
  "alpine-3.25", "alpine-3.24", "alpine-edge", "archlinux", "debian-13", "debian-12", "ubuntu-26.04",
  "ubuntu-24.04", "rocky-10", "rocky-9", "fedora-45", "fedora-44", "opensuse-tumbleweed"
]' <<< "$matrix" >/dev/null

expect_failure() {
  if "$@" > "$scratch/stdout" 2>&1; then
    printf 'Expected failure from %s\n' "$*" >&2
    exit 1
  fi
}

jq '[.[0], .[0]]' "$project/images.json" > "$scratch/config.json"
expect_failure bash "$project/scripts/images.bash" all "$scratch/config.json"
rg -Fq 'Duplicate monitoring ID' "$scratch/stdout"
jq '[.[0] | .tag = "3.25\nrelease_tag=bad"]' "$project/images.json" > "$scratch/config.json"
expect_failure bash "$project/scripts/images.bash" all "$scratch/config.json"
rg -Fq 'Invalid target' "$scratch/stdout"
expect_failure bash "$project/scripts/images.bash" unknown
rg -Fq 'Unknown monitoring ID' "$scratch/stdout"
jq -en '[]' > "$scratch/config.json"
bash "$project/scripts/images.bash" all "$scratch/config.json" | jq -e '.include == []' >/dev/null

make_registry_image() {
  local id=$1 image=$2 tag=$3 revision=$4 arm_digest=$5 digest
  jq -n --arg revision "$id-$revision" '{
    schemaVersion: 2, config: {digest: "sha256:fixture"}, layers: [], annotations: {revision: $revision}
  }' > "$scratch/platform.json"
  digest=$(skopeo manifest-digest "$scratch/platform.json")
  cp "$scratch/platform.json" "$MANIFEST_DIR/${image##*/}@$digest.json"
  jq -n --arg amd "$digest" --arg arm "$arm_digest" '{
    schemaVersion: 2, manifests: [
      {digest: $arm, platform: {os: "linux", architecture: "arm64"}},
      {digest: $amd, platform: {os: "linux", architecture: "amd64"}}
    ]
  }' > "$MANIFEST_DIR/${image##*/}:$tag.json"
  printf '%s\n' "$digest"
}

record_release() {
  local id=$1 image=$2 tag=$3 digest=$4 asset_id=$5
  jq -n --arg id "$id" --arg image "$image" --arg tag "$tag" --arg digest "$digest" \
    --arg commit "$commit" --arg checksum "$sha256" '{
      id: $id, image: $image, tag: $tag, manifest_digest: $digest, platform: "linux/amd64",
      built_at: "2026-12-12T00:00:00Z", git_commit: $commit, archive_sha256: $checksum
    }' > "$API_DIR/asset-$asset_id.json"
  jq -n --arg tag "$id-$today-${digest:7:12}" --argjson asset_id "$asset_id" '{
    id: $asset_id, tag_name: $tag, draft: false, published_at: "2026-12-12T00:00:00Z",
    assets: [{name: "metadata.json", id: $asset_id}]
  }' >> "$scratch/releases"
}

monitor() {
  MONITOR_ID=$1 bash "$project/scripts/monitor.bash"
}

run_all() {
  local id
  while IFS= read -r id; do
    monitor "$id"
  done < <(jq -r '.include[].id' <<< "$matrix")
}

assert_no_publication() {
  if rg -q '^(POST|PATCH|DELETE) ' "$API_DIR/log"; then
    echo 'Unexpected publication API call' >&2
    exit 1
  fi
}

echo '[{"tag_name":"rocky-9-20261212-aaaaaaaaaaaa","draft":true}]' > "$API_DIR/page1.json"
echo '[]' > "$API_DIR/page2.json"
echo '[]' > "$API_DIR/refs.json"
asset_id=100
while IFS=$'\t' read -r id image tag; do
  digest=$(make_registry_image "$id" "$image" "$tag" old "$arm64")
  record_release "$id" "$image" "$tag" "$digest" "$asset_id"
  asset_id=$((asset_id + 1))
done < <(jq -r '.include[] | [.id, .image, .tag] | @tsv' <<< "$matrix")

DRY_RUN=true run_all > "$scratch/stdout"
[[ $(rg -c 'Dry run verified' "$GITHUB_STEP_SUMMARY") == 13 ]]
[[ $(rg -c '^copy --retry-times 3 ' "$SKOPEO_LOG") == 13 ]]
assert_no_publication

# Page 1 contains a draft and an older release with missing metadata. The
# newest published releases are on page 2 and must be used in every comparison.
jq -sn --slurpfile releases "$scratch/releases" '
  [$releases[] | select(.tag_name | startswith("rocky-9-")) |
    (.id = 501 | .draft = true | .assets = []),
    (.id = 502 | .published_at = "2026-01-01T00:00:00Z" | .assets = [])]
' > "$API_DIR/page1.json"
jq -s '.' "$scratch/releases" > "$API_DIR/page2.json"
cp "$API_DIR/page2.json" "$scratch/published-before.json"
: > "$GITHUB_STEP_SUMMARY"
DRY_RUN=true run_all > "$scratch/stdout"
[[ $(rg -c 'Skipped' "$GITHUB_STEP_SUMMARY") == 13 ]]

rocky_image=docker.io/rockylinux/rockylinux
old_digest=$(make_registry_image rocky-9 "$rocky_image" 9 old "sha256:$sha256")
: > "$GITHUB_STEP_SUMMARY"
DRY_RUN=true monitor rocky-9 > "$scratch/stdout"
rg -Fq 'Skipped' "$GITHUB_STEP_SUMMARY"

new_digest=$(make_registry_image rocky-9 "$rocky_image" 9 new "sha256:$sha256")
: > "$GITHUB_STEP_SUMMARY"
DRY_RUN=true run_all > "$scratch/stdout"
[[ $(rg -c 'Skipped' "$GITHUB_STEP_SUMMARY") == 12 ]]
[[ $(rg -c 'Dry run verified' "$GITHUB_STEP_SUMMARY") == 1 ]]
rg -Fq '**rocky-9** — Dry run verified' "$GITHUB_STEP_SUMMARY"
jq -e --arg digest "$new_digest" --arg commit "$commit" '
  .id == "rocky-9" and .tag == "9" and .platform == "linux/amd64" and
  .manifest_digest == $digest and .git_commit == $commit
' dist/metadata.json >/dev/null
(cd dist && sha256sum -c rocky-9-amd64.tar.xz.sha256)
assert_no_publication

API_FAIL=true expect_failure monitor rocky-9
rg -Fq 'Failed while reading release history' "$GITHUB_STEP_SUMMARY"
REGISTRY_FAIL=true expect_failure monitor rocky-9
rg -Fq 'Failed while resolving the linux/amd64 manifest' "$GITHUB_STEP_SUMMARY"
rocky_asset=$(jq -r '.[] | select(.tag_name | startswith("rocky-9-")) | .assets[0].id' "$API_DIR/page2.json")
mv "$API_DIR/asset-$rocky_asset.json" "$scratch/metadata-backup"
printf 'broken\n' > "$API_DIR/asset-$rocky_asset.json"
expect_failure monitor rocky-9
rg -Fq 'Failed while reading published metadata' "$GITHUB_STEP_SUMMARY"
mv "$scratch/metadata-backup" "$API_DIR/asset-$rocky_asset.json"
assert_no_publication

# An upload failure removes only the draft created by this run.
FAIL_ASSET=metadata.json expect_failure monitor rocky-9
rg -Fxq 'DELETE repos/test/rootfs/releases/900' "$API_DIR/log"
rg -Fq 'Failed while uploading release assets' "$GITHUB_STEP_SUMMARY"
test ! -e "$API_DIR/created.json"
test ! -e "$API_DIR/published.json"
cmp "$API_DIR/page2.json" "$scratch/published-before.json"

# A Git tag with no associated release also occupies the primary tag.
new_tag="rocky-9-$today-${new_digest:7:12}"
jq -n --arg ref "refs/tags/$new_tag" '[{ref: $ref}]' > "$API_DIR/refs.json"
: > "$API_DIR/uploads"
monitor rocky-9 > "$scratch/stdout"
jq -e --arg tag "$new_tag-12345-2" '.tag_name == $tag and .draft == false' "$API_DIR/published.json" >/dev/null
echo '[]' > "$API_DIR/refs.json"

# A forced rebuild checks published history and appends the run and attempt.
make_registry_image rocky-9 "$rocky_image" 9 old "$arm64" > /dev/null
: > "$API_DIR/uploads"
FORCE=true monitor rocky-9 > "$scratch/stdout"
release_tag="rocky-9-$today-${old_digest:7:12}-12345-2"
jq -e --arg tag "$release_tag" '.tag_name == $tag and .draft == false' "$API_DIR/published.json" >/dev/null
rg -Fxq 'wsl --import rocky-9 C:\WSL\rocky-9 .\rocky-9-amd64.tar.xz' "$API_DIR/body"

# A lost publish response must leave the already published release alone.
: > "$API_DIR/uploads"
: > "$API_DIR/log"
GITHUB_RUN_ATTEMPT=3 FORCE=true PUBLISH_RESPONSE_LOST=true expect_failure monitor rocky-9
jq -e '.draft == false' "$API_DIR/published.json" >/dev/null
if rg -q '^DELETE ' "$API_DIR/log"; then
  echo 'Unexpected deletion after publishing' >&2
  exit 1
fi

echo 'Monitor tests passed.'
