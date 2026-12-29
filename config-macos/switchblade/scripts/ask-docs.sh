#!/usr/bin/env bash
# @switchblade.title Ask Documents
# @switchblade.mode fullOutput
# @switchblade.arg Question
# @switchblade.icon bubble.left
# @switchblade.keywords ask docs rag question
# @switchblade.cwd /Users/juanbenjumea/projects/doc-index
set -euo pipefail

[ -n "${SWITCHBLADE_ARG:-}" ] || exit 1
exec /Users/juanbenjumea/.nix-profile/bin/python3 \
  /Users/juanbenjumea/projects/doc-index/ask.py \
  "$SWITCHBLADE_ARG" --model e2b
