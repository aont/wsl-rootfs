#!/bin/bash
set -euo pipefail

sources=/etc/apt/sources.list.d/ubuntu.sources

if [[ ! -s $sources ]]; then
  echo "Ubuntu APT sources file is missing or empty: $sources" >&2
  exit 1
fi

apt_options=(
  -o "Dir::Etc::sourcelist=$sources"
  -o "Dir::Etc::sourceparts=/dev/null"
)

sudo apt-get "${apt_options[@]}" update
sudo apt-get "${apt_options[@]}" install -y "$@"
