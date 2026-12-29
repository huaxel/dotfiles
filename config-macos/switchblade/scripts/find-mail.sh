#!/usr/bin/env bash
# @switchblade.title Search Mail
# @switchblade.mode silent
# @switchblade.arg Search query
# @switchblade.icon bubble.left
# @switchblade.keywords mail email message search
set -euo pipefail

query="${SWITCHBLADE_ARG:-}"
[ -n "$query" ] || exit 1
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
target="$(/Users/juanbenjumea/.nix-profile/bin/python3 "$script_dir/../helpers/top-result-open.py" "/Users/juanbenjumea/projects/doc-index/alfred_mail.py" "$query")"
[ -n "$target" ] || exit 0
exec open "$target"
