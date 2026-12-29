#!/bin/bash
set -u
query="${1:-}"
if [[ "$query" == http://* || "$query" == https://* ]]; then
  open -a "Google Chrome" "$query"
else
  open -a "Google Chrome"
fi
