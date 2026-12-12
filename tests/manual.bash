#!/bin/bash
set -euo pipefail

project=$(cd -- "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
export GITHUB_OUTPUT="$scratch/outputs"

git init -q
git -c user.name=Test -c user.email=test@example.com commit -qm initial --allow-empty

resolve() {
  : > "$GITHUB_OUTPUT"
  DOCKER_HUB_IMAGE=$1 bash "$project/scripts/manual-parameters.bash"
}

resolve ubuntu:24.04
rg -Fxq 'release_tag=v0.0.1' "$GITHUB_OUTPUT"

git tag v1.1.9
git tag v1.1.10
git tag v99.0.0-20261212-aec7b43ad559
resolve docker.io/library/ubuntu:24.04
rg -Fxq 'release_tag=v1.1.10' "$GITHUB_OUTPUT"

git -c user.name=Test -c user.email=test@example.com commit -qm next --allow-empty
git tag rocky-9-20261212-aec7b43ad559
resolve ghcr.io/example/ubuntu:custom
rg -Fxq 'release_tag=v1.1.11' "$GITHUB_OUTPUT"
rg -Fxq 'image_name=ghcr.io/example/ubuntu' "$GITHUB_OUTPUT"
rg -Fxq 'image_tag=custom' "$GITHUB_OUTPUT"
rg -Fxq "output_filename=ubuntu_custom_$(git rev-parse --short=7 HEAD).tar.xz" "$GITHUB_OUTPUT"

for invalid in ubuntu 'ubuntu:release;false' $'ubuntu:24.04\nrelease_tag=v99.0.0'; do
  if resolve "$invalid" >/dev/null 2>&1 || [[ -s $GITHUB_OUTPUT ]]; then
    echo 'Invalid manual input was accepted.' >&2
    exit 1
  fi
done

echo 'Manual workflow tests passed.'
