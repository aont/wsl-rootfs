#!/bin/bash
set -euo pipefail

script_dir=$(dirname "${BASH_SOURCE[0]}")
source "$script_dir/image.bash"
target=${1-all}
config=${2:-"$script_dir/../images.json"}

jq -ces --arg target "$target" --arg image "$image_name_pattern" --arg tag "$image_tag_pattern" '
  def matches($pattern): type == "string" and test("\\A(" + $pattern + ")\\z");
  def valid_target:
    type == "object" and
    (.id != "all" and (.id | matches("[a-z0-9]+([.-][a-z0-9]+)*"))) and
    (.image | matches($image)) and (.tag | matches($tag)) and
    (if has("name") then (.name | matches("[A-Za-z0-9][A-Za-z0-9 ._-]*")) else true end);

  if length != 1 or (.[0] | type) != "array" then error("Expected a single array in images.json") else .[0] end
  | if any(.[]; valid_target | not) then error("Invalid target in images.json")
    elif (map(.id) | length != (unique | length)) then error("Duplicate monitoring ID")
    else map(.name //= .id)
    end
  | if $target == "all" then .
    else map(select(.id == $target)) | if length == 1 then . else error("Unknown monitoring ID") end
    end
  | {include: .}
' "$config"
