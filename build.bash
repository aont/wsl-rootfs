#!/bin/bash
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/scripts/image.bash"

IMAGENAME=""
TAG=""
OCIPATH=~/.oci
ROOTFSPATH=~/.rootfs
OUTPUT_PATH=""
DIGEST=""

usage() {
  cat <<USAGE
usage: $0 imagename tag [--digest sha256:<digest>] [--ocipath path] [--rootfspath path] --output path/to/image.tar.xz
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --digest|--ocipath|--rootfspath|--output)
      if [[ -z ${2:-} || $2 == --* ]]; then
        printf '%s requires a value.\n' "$1" >&2
        exit 1
      fi
      ;;
  esac
  case "$1" in
    --digest)
      DIGEST="$2"
      if [[ ! $DIGEST =~ ^${image_digest_pattern}$ ]]; then
        echo 'Expected a full SHA-256 manifest digest.' >&2
        exit 1
      fi
      shift 2
      ;;
    --ocipath)
      OCIPATH="$2"
      shift 2
      ;;
    --rootfspath)
      ROOTFSPATH="$2"
      shift 2
      ;;
    --output)
      OUTPUT_PATH="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --*)
      echo "unknown option: $1"
      usage
      exit 1
      ;;
    *)
      if [[ -z "$IMAGENAME" ]]; then
        IMAGENAME="$1"
      elif [[ -z "$TAG" ]]; then
        TAG="$1"
      else
        echo "too many positional arguments: $1"
        usage
        exit 1
      fi
      shift
      ;;
  esac
done

if [[ -z "$IMAGENAME" || -z "$TAG" || -z "$OUTPUT_PATH" ]]; then
  usage
  exit 1
fi

validate_image_reference "$IMAGENAME" "$TAG"

scratch=$(mktemp -d)
archive_tmp=""
cleanup() {
  rm -rf -- "$scratch"
  if [[ -n $archive_tmp ]]; then
    rm -f -- "$archive_tmp"
  fi
}
trap cleanup EXIT
configure_registry_auth "$scratch"
DIGEST=$(resolve_image_digest "$IMAGENAME" "$TAG" "$scratch" "$DIGEST")

output_dir=$(dirname -- "$OUTPUT_PATH")
oci_repository=${IMAGENAME//:/%3A}
oci_tag=$TAG
# Docker tags allow some spellings that OCI layout references reject.
if [[ ! $oci_tag =~ ^[A-Za-z0-9]+(([-._]|--)[A-Za-z0-9]+)*$ ]]; then
  oci_tag="sha256-${DIGEST#sha256:}"
fi
oci_image="$oci_repository:$oci_tag"
rootfs="$(realpath -m -- "$ROOTFSPATH")/$IMAGENAME"
mkdir -p -- "$OCIPATH/$(dirname -- "$oci_repository")" "$(dirname -- "$rootfs")" "$output_dir"

(
  cd -- "$OCIPATH"
  skopeo copy "${skopeo_auth_args[@]}" --retry-times 3 "docker://$IMAGENAME@$DIGEST" "oci:$oci_image"
  rm -rf -- "$rootfs"
  umoci raw unpack --image "$oci_image" "$rootfs"
)

archive_tmp=$(mktemp -- "$output_dir/.rootfs.XXXXXXXX")
tar -I "xz -9e" -cf "$archive_tmp" --numeric-owner --xattrs --acls --selinux -p -C "$rootfs" .
chmod "$(printf '%03o' "$((0666 & ~$(umask)))")" "$archive_tmp"
mv -fT -- "$archive_tmp" "$OUTPUT_PATH"
