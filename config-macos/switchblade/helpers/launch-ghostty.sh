#!/bin/bash
set -u
query="${1:-}"
ghostty="/Applications/Ghostty.app/Contents/MacOS/ghostty"
if [[ -n "$query" && -d "$query" ]]; then
  "$ghostty" --working-directory "$query" >/dev/null 2>&1 &
else
  open -a Ghostty
fi
