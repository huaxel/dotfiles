#!/usr/bin/env bash
# @switchblade.title Search Photos
# @switchblade.mode silent
# @switchblade.arg Search query
# @switchblade.icon photo
# @switchblade.keywords photos pictures images search
set -euo pipefail

query="${SWITCHBLADE_ARG:-}"
[ -n "$query" ] || exit 1
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
target="$(/Users/juanbenjumea/.nix-profile/bin/python3 "$script_dir/../helpers/top-result-open.py" "/Users/juanbenjumea/projects/photo-index/alfred_photos.py" "$query")"
[ -n "$target" ] || exit 0
exec open "$target"
