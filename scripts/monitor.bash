#!/bin/bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_dir/image.bash"

id=${MONITOR_ID:?Set MONITOR_ID}
force=${FORCE:-false}
dry_run=${DRY_RUN:-false}
releases_endpoint="repos/${GITHUB_REPOSITORY:?}/releases"
phase='loading the monitoring target'
scratch=''
draft_id=''
release_tag=''

report() {
  local message
  printf -v message "$@"
  printf '%s: %s\n' "$id" "$message"
  if [[ -n ${GITHUB_STEP_SUMMARY:-} ]]; then
    printf -- '- **%s** — %s\n' "$id" "$message" >> "$GITHUB_STEP_SUMMARY"
  fi
}

cleanup() {
  local status=$?
  if (( status != 0 )); then
    report 'Failed while %s.' "$phase" || true
    # A publish request can succeed even if its response is lost.
    if [[ -n $draft_id ]] &&
      gh api "$releases_endpoint/$draft_id" |
        jq -e --arg tag "$release_tag" --argjson id "$draft_id" '
          .id == $id and .tag_name == $tag and .draft == true
        ' >/dev/null; then
      gh api --method DELETE --silent "$releases_endpoint/$draft_id" ||
        echo 'Could not delete the failed draft.' >&2
    fi
  fi
  if [[ -n $scratch ]]; then
    rm -rf -- "$scratch"
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

published_digest() {
  local release=$1 asset_id
  asset_id=$(jq -er '
    [.assets[] | select(.name == "metadata.json") | .id]
    | select(length == 1) | .[0] | select(type == "number" and . > 0 and floor == .)
  ' <<< "$release") || return
  gh api -H 'Accept: application/octet-stream' "$releases_endpoint/assets/$asset_id" |
    jq -ers --arg id "$id" --arg tag "$(jq -r '.tag_name' <<< "$release")" \
      --arg digest "$image_digest_pattern" --arg image "$image_name_pattern" --arg image_tag "$image_tag_pattern" '
      def matches($pattern): type == "string" and test("\\A(" + $pattern + ")\\z");
      if length == 1 and (.[0] | type == "object") then .[0] else error("Invalid metadata document") end
      | select(.id == $id and .platform == "linux/amd64" and
          (.image | matches($image)) and (.tag | matches($image_tag)) and
          (.manifest_digest | matches($digest)) and
          (.built_at | type == "string" and (try (fromdateiso8601 | type == "number") catch false)) and
          (.git_commit | matches("[a-f0-9]{40}")) and (.archive_sha256 | matches("[a-f0-9]{64}")) and
          ($tag | ltrimstr($id + "-") | split("-")[1]) == (.manifest_digest[7:19]))
      | .manifest_digest
    '
}

choose_release_tag() {
  local base=$1 refs occupied candidate
  refs=$(gh api --paginate "repos/$GITHUB_REPOSITORY/git/matching-refs/tags/$base" |
    jq -ces 'select(length > 0 and all(.[]; type == "array")) | add
      | map(.ref) | select(all(.[]; type == "string" and startswith("refs/tags/")))') || return
  occupied=$(jq -cn --argjson refs "$refs" --slurpfile releases "$scratch/releases.json" '
    ($refs | map(ltrimstr("refs/tags/"))) + ($releases[0] | map(.tag_name))
  ') || return
  candidate=$base
  if jq -e --arg tag "$candidate" 'index($tag) != null' <<< "$occupied" >/dev/null; then
    if [[ ! ${GITHUB_RUN_ID:-} =~ ^[0-9]+$ || ! ${GITHUB_RUN_ATTEMPT:-} =~ ^[0-9]+$ ]]; then
      echo 'A duplicate release tag requires a run ID and attempt number.' >&2
      return 1
    fi
    candidate="$base-$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT"
    if jq -e --arg tag "$candidate" 'index($tag) != null' <<< "$occupied" >/dev/null; then
      printf 'Release tag %s is already in use.\n' "$candidate" >&2
      return 1
    fi
  fi
  printf '%s\n' "$candidate"
}

upload_asset() {
  local path=$1 name=${1##*/}
  printf 'Authorization: Bearer %s\n' "${GH_TOKEN:?Set GH_TOKEN}" |
    curl --fail-with-body --silent --show-error --header @- \
      --header 'Content-Type: application/octet-stream' --data-binary "@$path" \
      "https://uploads.github.com/$releases_endpoint/$draft_id/assets?name=$name" |
    jq -e --arg name "$name" '.name == $name and .state == "uploaded"' >/dev/null
}

if [[ ! $force =~ ^(true|false)$ || ! $dry_run =~ ^(true|false)$ ]]; then
  echo 'FORCE and DRY_RUN must be true or false.' >&2
  exit 1
fi
target=$(bash "$script_dir/images.bash" "$id" | jq -ce '.include[0]')
image=$(jq -r '.image' <<< "$target")
tag=$(jq -r '.tag' <<< "$target")
name=$(jq -r '.name' <<< "$target")
scratch=$(mktemp -d)

phase='resolving the linux/amd64 manifest'
configure_registry_auth "$scratch"
digest=$(resolve_image_digest "$image" "$tag" "$scratch")

phase='reading release history'
release_pattern="^${id//./\\.}-[0-9]{8}-[a-f0-9]{12}(-[0-9]+-[0-9]+)?$"
gh api --paginate "$releases_endpoint" |
  jq -ces 'select(length > 0 and all(.[]; type == "array")) | add
    | select(all(.[]; (.tag_name | type == "string") and (.draft | type == "boolean")))' > "$scratch/releases.json"
previous=$(jq -c --arg pattern "$release_pattern" '
  [.[] | select(.draft == false and (.tag_name | test($pattern)))]
  | if all(.[]; (.published_at | (try (fromdateiso8601 | type == "number") catch false))
      and (.id | type == "number"))
    then max_by([.published_at, .id]) else error("Invalid published release") end
' "$scratch/releases.json")
if [[ $previous != null ]]; then
  phase='reading published metadata'
  previous_digest=$(published_digest "$previous")
  if [[ $force == false && $digest == "$previous_digest" ]]; then
    report 'Skipped. The linux/amd64 digest is unchanged (`%s`).' "$digest"
    exit 0
  fi
fi

phase='building the rootfs archive'
archive="$id-amd64.tar.xz"
mkdir -p dist
sudo --preserve-env=DOCKERHUB_USERNAME,DOCKERHUB_TOKEN bash "$script_dir/../build.bash" \
  "$image" "$tag" --digest "$digest" --output "dist/$archive"

phase='verifying the archive and generating metadata'
xz -t -- "dist/$archive"
tar -tJf "dist/$archive" >/dev/null
(cd dist && sha256sum -- "$archive" > "$archive.sha256" && sha256sum -c -- "$archive.sha256")
read -r archive_sha256 _ < "dist/$archive.sha256"
built_at=$(date -u +%FT%TZ)
commit=$(git rev-parse HEAD)
jq -n --arg id "$id" --arg image "$image" --arg tag "$tag" --arg digest "$digest" \
  --arg built_at "$built_at" --arg commit "$commit" --arg checksum "$archive_sha256" '{
    id: $id, image: $image, tag: $tag, platform: "linux/amd64", manifest_digest: $digest,
    built_at: $built_at, git_commit: $commit, archive_sha256: $checksum
  }' > dist/metadata.json

if [[ $dry_run == true ]]; then
  report 'Dry run verified the archive for `%s`.' "$digest"
  exit 0
fi

phase='selecting a release tag'
release_date=${built_at%%T*}
digest_hex=${digest#sha256:}
release_tag=$(choose_release_tag "$id-${release_date//-/}-${digest_hex:0:12}")

phase='creating the draft release'
printf -v body 'Image: `%s:%s` (linux/amd64)
Manifest digest: `%s`
Archive SHA-256: `%s`
Build commit: `%s`

Download `%s`, then import it from PowerShell.

```powershell
wsl --import %s C:\\WSL\\%s .\\%s
```
' "$image" "$tag" "$digest" "$archive_sha256" "$commit" "$archive" "$id" "$id" "$archive"
draft_id=$(gh api --method POST "$releases_endpoint" \
  -f "tag_name=$release_tag" -f "target_commitish=$commit" -f "name=$name — $release_date" \
  -f "body=$body" -F draft=true -f make_latest=false |
  jq -er --arg tag "$release_tag" '
    select(.draft == true and .tag_name == $tag) | .id
    | select(type == "number" and . > 0 and floor == .)
  ')

phase='uploading release assets'
upload_asset "dist/$archive"
upload_asset "dist/$archive.sha256"
upload_asset dist/metadata.json

phase='publishing the release'
gh api --method PATCH "$releases_endpoint/$draft_id" -F draft=false -f make_latest=false |
  jq -e --arg tag "$release_tag" '.draft == false and .tag_name == $tag' >/dev/null
draft_id=''
report 'Published `%s` for `%s`.' "$release_tag" "$digest"
