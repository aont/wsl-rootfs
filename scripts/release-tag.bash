#!/bin/bash

release_version_pattern='v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)'

list_repository_releases() {
  gh api --paginate "repos/${GITHUB_REPOSITORY:?}/releases?per_page=100" |
    jq -ces 'select(length > 0 and all(.[]; type == "array")) | add
      | select(all(.[]; (.tag_name | type == "string")))'
}

next_release_tag() {
  local repository=$1 bump=$2 releases tags
  releases=$(list_repository_releases | jq -c 'map(.tag_name)') || return
  tags=$(gh api --paginate "$repository/tags?per_page=100" |
    jq -ces 'select(length > 0 and all(.[]; type == "array")) | add
      | map(.name) | select(all(.[]; type == "string"))') || return

  printf '%s\n' "$releases" "$tags" | python3 -c '
import json
import re
import sys

pattern = re.compile(sys.argv[1])
bump = sys.argv[2]
matches = (pattern.fullmatch(tag) for line in sys.stdin for tag in json.loads(line))
major, minor, patch = max((tuple(map(int, match.groups())) for match in matches if match),
                          default=(0, 0, 0))
if bump == "major":
    major, minor, patch = major + 1, 0, 0
elif bump == "minor":
    minor, patch = minor + 1, 0
else:
    patch += 1
print(f"v{major}.{minor}.{patch}")
' "$release_version_pattern" "$bump"
}

reserve_release_tag() {
  local commit=$1 bump=${2-patch}
  local repository="repos/${GITHUB_REPOSITORY:?}" attempt tag ref response
  if [[ ! $bump =~ ^(patch|minor|major)$ || ! $commit =~ ^[a-f0-9]{40}$ ]]; then
    echo 'Expected a full commit SHA and a patch, minor, or major version bump.' >&2
    return 1
  fi

  for ((attempt = 1; attempt <= 10; attempt++)); do
    tag=$(next_release_tag "$repository" "$bump") || return
    ref="refs/tags/$tag"
    if response=$(gh api --include --method POST "$repository/git/refs" -f "ref=$ref" -f "sha=$commit"); then
      printf '%s\n' "$tag"
      return 0
    fi

    # Confirm the ref exists before retrying an ambiguous conflict or validation error.
    if [[ $response =~ ^HTTP/[^[:space:]]+[[:blank:]]+(409|422)[[:space:]] ]] &&
      gh api "$repository/git/ref/tags/$tag" | jq -e --arg ref "$ref" '.ref == $ref' >/dev/null; then
      continue
    fi
    printf 'Could not reserve release tag %s.\n' "$tag" >&2
    return 1
  done

  echo 'Could not reserve a release tag after 10 attempts.' >&2
  return 1
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  set -euo pipefail
  reserve_release_tag "$@"
fi
