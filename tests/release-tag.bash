#!/bin/bash
set -euo pipefail

project=$(cd -- "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export PATH="$project/tests/mocks:$PATH"
export GITHUB_REPOSITORY=test/rootfs
export API_DIR="$scratch/api"
cd "$scratch"
git init -q
git -c user.name=Test -c user.email=test@example.com commit -qm initial --allow-empty
commit=$(git rev-parse HEAD)

reset_api() {
  rm -rf -- "$API_DIR"
  mkdir -p "$API_DIR/refs"
  printf '[]\n' > "$API_DIR/page1.json"
  printf '[]\n' > "$API_DIR/tag-page1.json"
  : > "$API_DIR/log"
}

reserve() {
  bash "$project/scripts/release-tag.bash" "$commit" "$@"
}

assert_tag() {
  local expected=$1 actual
  shift
  actual=$(reserve "$@")
  if [[ $actual != "$expected" ]]; then
    printf 'Expected tag %s, got %s.\n' "$expected" "$actual" >&2
    exit 1
  fi
  [[ $(cat "$API_DIR/refs/$expected/sha") == "$commit" ]]
}

expect_failure() {
  if reserve "$@" > "$scratch/stdout" 2> "$scratch/stderr"; then
    echo 'Expected tag reservation to fail.' >&2
    exit 1
  fi
  test ! -s "$scratch/stdout"
}

reset_api
echo '[{"tag_name":"rocky-9-20261212-aec7b43ad559"},{"tag_name":"v42.0.0-beta"}]' > "$API_DIR/page1.json"
jq -cn --args '$ARGS.positional | map({name: .})' -- +  v99.0.0-beta v99.0.0+build v099.1.1 v9.01.1 v9.1.01 v9.-1.0 v9.+1.0 v9.1 v9.1.0.1 V9.1.0 \
  'v9.1.0 ' $'v9.1.0\n' > "$API_DIR/tag-page1.json"
assert_tag v0.0.1

reset_api
echo '[{"name":"v1.2.9"}]' > "$API_DIR/tag-page1.json"
echo '[{"name":"v1.2.10"}]' > "$API_DIR/tag-page2.json"
assert_tag v1.2.11 patch
assert_tag v1.2.12 patch

for bump in patch minor major; do
  reset_api
  echo '[{"name":"v1.2.2"}]' > "$API_DIR/tag-page1.json"
  echo '[{"tag_name":"v1.2.3","draft":true}]' > "$API_DIR/page2.json"
  case "$bump" in
    patch) assert_tag v1.2.4 patch ;;
    minor) assert_tag v1.3.0 minor ;;
    major) assert_tag v2.0.0 major ;;
  esac
done

reset_api
echo '[{"tag_name":"v1.2.9007199254740993","draft":false}]' > "$API_DIR/page1.json"
echo '[{"name":"v1.2.9007199254740992"}]' > "$API_DIR/tag-page1.json"
assert_tag v1.2.9007199254740994

reset_api
echo 1 > "$API_DIR/conflicts"
CONFLICT_STATUS='409 Conflict' assert_tag v0.0.2 2> "$scratch/stderr"
rg -Fq 'Reference already exists' "$scratch/stderr"
[[ $(rg -Fxc 'GET repos/test/rootfs/releases?per_page=100' "$API_DIR/log") == 2 ]]
[[ $(rg -Fxc 'GET repos/test/rootfs/tags?per_page=100' "$API_DIR/log") == 2 ]]
[[ $(cat "$API_DIR/refs/v0.0.1/sha") == "$(printf '%040d' 1)" ]]

reset_api
echo 10 > "$API_DIR/conflicts"
expect_failure
[[ $(rg -Fxc 'POST repos/test/rootfs/git/refs' "$API_DIR/log") == 10 ]]
rg -Fq 'after 10 attempts' "$scratch/stderr"

reset_api
pids=()
for worker in {1..4}; do
  reserve > "$scratch/tag-$worker" 2> "$scratch/error-$worker" &
  pids+=("$!")
done
for pid in "${pids[@]}"; do
  wait "$pid"
done
diff -u <(printf 'v0.0.%s\n' {1..4}) <(sort "$scratch"/tag-*)

for status in '403 Forbidden' '422 Unprocessable Entity'; do
  reset_api
  REF_ERROR=$status expect_failure
  [[ $(rg -Fxc 'POST repos/test/rootfs/git/refs' "$API_DIR/log") == 1 ]]
  rg -Fq 'Could not reserve release tag v0.0.1.' "$scratch/stderr"
done

reset_api
expect_failure invalid
test ! -s "$API_DIR/log"
API_FAIL=true expect_failure
[[ $(cat "$API_DIR/log") == 'GET repos/test/rootfs/releases?per_page=100' ]]

echo 'Release tag tests passed.'
