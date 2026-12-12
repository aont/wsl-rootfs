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
release_tag=$(python3 - <<'PY'
import re
import subprocess

version_pattern = re.compile(rb"v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)")

def latest_version(*tag_options):
    tags = subprocess.check_output(["git", "tag", *tag_options, "--list", "v*.*.*"])
    matches = (version_pattern.fullmatch(tag) for tag in tags.splitlines())
    return max((tuple(map(int, match.groups())) for match in matches if match), default=None)

version = latest_version("--points-at", "HEAD")
if version is None:
    major, minor, patch = latest_version() or (0, 0, 0)
    version = (major, minor, patch + 1)

print("v{}.{}.{}".format(*version))
PY
)

{
  printf 'image_name=%s\n' "$image_name"
  printf 'image_tag=%s\n' "$image_tag"
  printf 'release_tag=%s\n' "$release_tag"
  printf 'output_filename=%s_%s_%s.tar.xz\n' "${image_name##*/}" "$image_tag" "$short_sha"
} >> "${GITHUB_OUTPUT:?}"
