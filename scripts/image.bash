#!/bin/bash

# Share reference validation between the local CLI and the workflows.
image_component='[a-z0-9]+(([._]|__|-+)[a-z0-9]+)*'
image_registry='([A-Za-z0-9]+([.-][A-Za-z0-9]+)*|\[[A-Fa-f0-9:]+\])(:[0-9]+)?'
image_name_pattern="($image_registry/)?$image_component(/$image_component)*"
image_tag_pattern='[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}'
image_digest_pattern='sha256:[a-f0-9]{64}'

validate_image_reference() {
  if [[ ! $1 =~ ^${image_name_pattern}$ || ! $2 =~ ^${image_tag_pattern}$ ]]; then
    echo 'Expected a valid container repository name and tag.' >&2
    return 1
  fi
}

configure_registry_auth() {
  local scratch=$1
  skopeo_auth_args=()
  if [[ -n ${DOCKERHUB_USERNAME:-} && -n ${DOCKERHUB_TOKEN:-} ]]; then
    # Keep credentials out of command arguments and scope them to Docker Hub.
    (umask 077 && jq -n '{
      auths: {"docker.io": {auth: ([env.DOCKERHUB_USERNAME, env.DOCKERHUB_TOKEN] | join(":") | @base64)}}
    }' > "$scratch/auth.json") || return
    skopeo_auth_args=(--authfile "$scratch/auth.json")
  fi
}

resolve_image_digest() {
  local image=$1 tag=$2 scratch=$3 pinned=${4:-}
  local source="$image:$tag" raw="$scratch/manifest.json" digest count

  if [[ -n $pinned ]]; then
    source="$image@$pinned"
  fi
  skopeo inspect "${skopeo_auth_args[@]}" --retry-times 3 --raw "docker://$source" > "$raw" || return

  if jq -e 'type == "object" and has("manifests")' "$raw" >/dev/null; then
    if [[ -n $pinned ]]; then
      echo 'The pinned digest must identify a platform manifest.' >&2
      return 1
    fi
    local matches
    matches=$(jq -ce 'select(.schemaVersion == 2 and (.manifests | type == "array")) |
      [.manifests[] | select(.platform.os == "linux" and .platform.architecture == "amd64")]' "$raw") || return
    count=$(jq 'length' <<< "$matches") || return
    if [[ $count != 1 ]]; then
      printf 'Expected exactly one linux/amd64 manifest for %s, found %s.\n' "$source" "$count" >&2
      return 1
    fi
    digest=$(jq -r '.[0].digest' <<< "$matches") || return
  else
    if ! jq -e '.schemaVersion == 2 and (.config.digest | type == "string") and
        (.layers | type == "array")' "$raw" >/dev/null; then
      printf 'Unsupported image manifest for %s.\n' "$source" >&2
      return 1
    fi
    digest=$(skopeo manifest-digest "$raw") || return
    if [[ -n $pinned && $digest != "$pinned" ]]; then
      printf 'Manifest does not match the pinned digest %s.\n' "$pinned" >&2
      return 1
    fi
    if ! (skopeo inspect "${skopeo_auth_args[@]}" --retry-times 3 --raw --config "docker://$image@$digest" |
      jq -e '.os == "linux" and .architecture == "amd64"' >/dev/null); then
      printf 'Could not verify a linux/amd64 image config for %s.\n' "$source" >&2
      return 1
    fi
  fi

  if [[ ! $digest =~ ^${image_digest_pattern}$ ]]; then
    printf 'Invalid manifest digest for %s.\n' "$source" >&2
    return 1
  fi
  printf '%s\n' "$digest"
}
