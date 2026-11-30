#!/usr/bin/env bash
# Age out the regenerable piles that fill the RAM-backed /tmp.
#
# Why this exists: /tmp on these hosts is a 32G tmpfs, and the projects that use
# it leave multi-GB scratch behind per day (draft-harness report dirs, pytest
# tmp_path roots, CI-32 disposable worktrees, Chromium profiles from crashed
# Playwright runs, Node's compile cache). /etc/tmpfiles.d/agent-scratch.conf was
# written to age these out, but every rule in it uses type `q`, which is a
# btrfs/xfs SUBVOLUME QUOTA directive — `systemd-tmpfiles --clean --dry-run`
# reports nothing for /tmp, so nothing was ever cleaned. Measured 2026-11-30:
# 24G used, 86 draft dirs at 2.4G, and vitest dying with ENOSPC.
#
# This script is deliberately narrow: it only touches paths matching the list
# below (all regenerable by re-running the test or build that made them), and
# only when the directory itself has not been touched within its age window, so
# a run in progress is never pulled out from under itself.
#
# Usage:
#   tmp-janitor.sh            # dry run: report what would go
#   tmp-janitor.sh --apply    # delete it
set -euo pipefail

APPLY=0
[[ "${1:-}" == "--apply" ]] && APPLY=1

# path-glob  age-minutes  what it is / why it is safe
RULES=(
  "/tmp/fantasy-games-draft-*|720|draft-harness report dirs (fresh atomic dir per run)"
  "/tmp/pytest-of-*/pytest-*|1440|pytest tmp_path roots (regenerated per run)"
  "/tmp/ci32-production-build-*|360|CI-32 disposable build worktrees (regenerated per gate)"
  "/tmp/playwright_*|720|Chromium profiles left by killed browser runs"
  "/tmp/ci-sim*|720|simulated CI trees"
  "/tmp/node-compile-cache|2880|Node compile cache (regenerated on demand)"
  # Since 2026-11-30 TMPDIR is ${HOME}/.cache/tmpdir (see home/common.nix), so the
  # same piles now land on real disk. They still need ageing out, they just stop
  # competing with RAM.
  "${HOME}/.cache/tmpdir/fantasy-games-draft-*|720|draft-harness report dirs"
  "${HOME}/.cache/tmpdir/pytest-of-*/pytest-*|1440|pytest tmp_path roots"
  "${HOME}/.cache/tmpdir/ci32-production-build-*|360|CI-32 disposable build worktrees"
  "${HOME}/.cache/tmpdir/playwright_*|720|Chromium profiles from killed runs"
  "${HOME}/.cache/tmpdir/node-compile-cache|2880|Node compile cache"
)

now=$(date '+%Y-%m-%d %H:%M')
freed_kb=0
removed=0
kept=0

shopt -s nullglob
for rule in "${RULES[@]}"; do
  IFS='|' read -r pattern minutes _desc <<<"$rule"
  for path in $pattern; do
    [[ -e "$path" ]] || continue
    # Directory mtime moves when anything is written into it, so a live run
    # keeps its own scratch alive.
    if [[ -n "$(find "$path" -maxdepth 0 -mmin +"$minutes" 2>/dev/null)" ]]; then
      size_kb=$(du -sk "$path" 2>/dev/null | cut -f1 || echo 0)
      if [[ $APPLY -eq 1 ]]; then
        if rm -rf -- "$path" 2>/dev/null && [[ ! -e "$path" ]]; then
          removed=$((removed + 1))
          freed_kb=$((freed_kb + size_kb))
        else
          # Something inside is not ours (permissions) — count as kept, not failed.
          kept=$((kept + 1))
        fi
      else
        removed=$((removed + 1))
        freed_kb=$((freed_kb + size_kb))
      fi
    else
      kept=$((kept + 1))
    fi
  done
done

verb="would remove"
[[ $APPLY -eq 1 ]] && verb="removed"
printf '%s tmp-janitor: %s %d path(s), %.1f MB; kept %d fresh/active\n' \
  "$now" "$verb" "$removed" "$(awk -v k="$freed_kb" 'BEGIN{print k/1024}')" "$kept"

df -h /tmp | awk 'NR==2 {printf "  /tmp now: %s used of %s (%s), %s free\n", $3, $2, $5, $4}'

# Growth stays visible even when nothing is old enough to remove. `head` closes
# the pipe early, which under `pipefail` would fail the unit with SIGPIPE, so the
# listing is collected with `|| true` before it is formatted.
echo "  largest entries:"
top="$(du -sm /tmp/* 2>/dev/null | sort -rn | head -5 || true)"
printf '%s\n' "$top" | awk 'NF==2 {printf "    %6s MB  %s\n", $1, $2}'
