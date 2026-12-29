#!/usr/bin/env bash
# @switchblade.title Find Document
# @switchblade.mode silent
# @switchblade.arg Search query
# @switchblade.icon doc.text
# @switchblade.keywords docs document search index
set -euo pipefail

query="${SWITCHBLADE_ARG:-}"
[ -n "$query" ] || exit 1
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
target="$(/Users/juanbenjumea/.nix-profile/bin/python3 "$script_dir/../helpers/top-result-open.py" "/Users/juanbenjumea/projects/doc-index/alfred_docs.py" "$query")"
[ -n "$target" ] || exit 0
exec open "$target"
