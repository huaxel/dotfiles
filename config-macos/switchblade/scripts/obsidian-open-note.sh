#!/usr/bin/env bash
# @switchblade.title Open Obsidian Note
# @switchblade.mode silent
# @switchblade.arg Note name or path
# @switchblade.icon book
# @switchblade.keywords obsidian open note vault file
set -euo pipefail

note="${SWITCHBLADE_ARG:-}"
[ -n "$note" ] || exit 1
encoded="$(/usr/bin/python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$note")"
exec open "obsidian://open?vault=JBM&file=$encoded"
