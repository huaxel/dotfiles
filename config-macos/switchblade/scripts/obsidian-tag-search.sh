#!/usr/bin/env bash
# @switchblade.title Search Obsidian Tag
# @switchblade.mode silent
# @switchblade.arg Tag name
# @switchblade.icon number
# @switchblade.keywords obsidian tag hashtag search
set -euo pipefail

tag="${SWITCHBLADE_ARG:-}"
[ -n "$tag" ] || exit 1
encoded="$(/usr/bin/python3 -c 'import sys, urllib.parse; print(urllib.parse.quote("tag:#" + sys.argv[1]))' "$tag")"
exec open "obsidian://search?vault=JBM&query=$encoded"
