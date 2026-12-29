#!/usr/bin/env bash
# @switchblade.title Obsidian Daily Note
# @switchblade.mode silent
# @switchblade.icon calendar
# @switchblade.keywords obsidian daily journal today note
set -euo pipefail

exec open "obsidian://daily?vault=JBM"
