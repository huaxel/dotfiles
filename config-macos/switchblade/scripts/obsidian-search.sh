#!/usr/bin/env bash
# @switchblade.title Search Obsidian Vault
# @switchblade.mode silent
# @switchblade.arg Search query
# @switchblade.icon book
# @switchblade.keywords obsidian note vault search
set -euo pipefail

query="${SWITCHBLADE_ARG:-}"
[ -n "$query" ] || exit 1
encoded="$(/usr/bin/python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$query")"
exec /usr/bin/open "obsidian://search?vault=JBM&query=$encoded"
