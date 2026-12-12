#!/bin/bash
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/image.bash"
image=${DOCKER_HUB_IMAGE:-}
if [[ $image != *:* ]]; then
  echo 'docker_hub_image must include a tag, e.g. ubuntu:noble-20251013' >&2
  exit 1
fi
image_name=${image%:*}
image_tag=${image##*:}
validate_image_reference "$image_name" "$image_tag"

short_sha=$(git rev-parse --short=7 HEAD)
{
  printf 'image_name=%s\n' "$image_name"
  printf 'image_tag=%s\n' "$image_tag"
  printf 'output_filename=%s_%s_%s.tar.xz\n' "${image_name##*/}" "$image_tag" "$short_sha"
} >> "${GITHUB_OUTPUT:?}"
