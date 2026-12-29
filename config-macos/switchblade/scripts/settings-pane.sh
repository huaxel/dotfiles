#!/usr/bin/env bash
# @switchblade.title Open System Settings Pane
# @switchblade.mode silent
# @switchblade.arg Pane name
# @switchblade.icon gearshape
# @switchblade.keywords settings system preferences pane
set -euo pipefail

query="${SWITCHBLADE_ARG:-}"
[ -n "$query" ] || exit 1
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
pane="$(/usr/bin/python3 "$script_dir/../helpers/settings-pane-pick.py" "$query")"
[ -n "$pane" ] || exit 0
exec open "$pane"
