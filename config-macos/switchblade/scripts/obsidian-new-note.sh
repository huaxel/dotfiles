#!/usr/bin/env bash
# @switchblade.title New Obsidian Note
# @switchblade.mode silent
# @switchblade.arg Note title
# @switchblade.icon square.and.pencil
# @switchblade.keywords obsidian new note create vault
set -euo pipefail

title="${SWITCHBLADE_ARG:-}"
[ -n "$title" ] || exit 1
encoded="$(/usr/bin/python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$title")"
exec open "obsidian://new?vault=JBM&name=$encoded"
