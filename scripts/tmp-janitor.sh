#!/usr/bin/env bash
# Report old scratch candidates on tmpfs and disk. Directory mtime does not
# prove inactivity: a writer can keep an existing file open without changing it.
# Only the tool that owns a scratch directory should decide when to remove it.
set -euo pipefail

if (( $# != 0 )); then
  printf '%s\n' 'tmp-janitor is report-only; run without arguments' >&2
  exit 2
fi

# Candidate glob | age in minutes | purpose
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
  # Anonymous mkdtemp trees (tmp.*) and one-off run dirs (<label>.XXXXXX) are what
  # actually accumulated: 73,470 uncovered entries / 16.4G in the scratch root and
  # 267 dirs / 20.9G in the cache root, none of them visible to the rules above.
  "${HOME}/.cache/tmpdir/tmp.*|4320|anonymous mkdtemp scratch from agents and builds"
  "${HOME}/.cache/*.??????|4320|one-off run scratch (<label>.<random>) in the cache root"
  # The home root is the one place no rule above reached, and it is exactly where
  # single-session work lands when a shell, an agent, or a build runs with
  # cwd=$HOME. On 2027-01-02 it held 68 bench scripts and logs plus a fram/vein
  # debug litter of .fram-*/ .t-* probes, every one of them invisible here.
  # Matching on extension keeps deliberate keepers out of scope by construction:
  # Caddyfile, .env, .mcp.json, .taskrc, ledger.jsonl, *.patch, *.hm-backup,
  # *.dotter-backup-* and *.bak-* match none of these patterns.
  "${HOME}/*.py|4320|one-off Python scratch left at the home root"
  "${HOME}/*.sh|4320|one-off shell scratch left at the home root"
  "${HOME}/*.log|4320|redirect and diagnostic logs written to the home root"
  "${HOME}/.fram-*|4320|one-off debug probe outputs at the home root"
  "${HOME}/.t-*|4320|one-off shell probe outputs at the home root"
  "${HOME}/.claude.json.tmp.*|60|orphaned Claude config atomic writes (the live file is .claude.json)"
  # The home tmp directory is scratch by name: caches, gate scratch, and one-off
  # run dirs, none of it meant to outlive the run that made it. It held 40
  # belpolsim clone stubs, 92 MB among them, that no rule here could see.
  "${HOME}/tmp/*|4320|one-off run scratch in the home tmp directory"
  "${HOME}/tmp/.[!.]*|4320|hidden one-off run scratch in the home tmp directory"
  # The gate also leaves fixed-name trees in the tmp root. A generic
  # <label>.<random> glob is wrong here: in the tmp root it swallows data
  # files such as nomail_prose_4b.tar.gz and app.bundle, which are not scratch.
  "/tmp/ci-clone|720|integration clone made by the dotfiles gate"
  "/tmp/ci-clean*|720|clean-checkout fixtures left by the dotfiles gate"
)

now=$(date '+%Y-%m-%d %H:%M')
candidate_kb=0
candidates=0
recent=0
found=()

shopt -s nullglob
for rule in "${RULES[@]}"; do
  IFS='|' read -r pattern minutes desc <<<"$rule"
  for path in $pattern; do
    [[ -e "$path" ]] || continue
    if [[ -n "$(find "$path" -maxdepth 0 -mmin +"$minutes" 2>/dev/null)" ]]; then
      size_kb=$(du -sk -- "$path" 2>/dev/null | cut -f1) || size_kb=0
      candidates=$((candidates + 1))
      candidate_kb=$((candidate_kb + size_kb))
      found+=("$size_kb|$path|$desc")
    else
      recent=$((recent + 1))
    fi
  done
done

printf '%s tmp-janitor (report-only): %d old candidate(s), %.1f MB; %d not flagged\n' \
  "$now" "$candidates" "$(awk -v k="$candidate_kb" 'BEGIN{print k/1024}')" "$recent"

df -h /tmp | awk 'NR==2 {printf "  /tmp now: %s used of %s (%s), %s free\n", $3, $2, $5, $4}'

# A count alone cannot tell a person which pile to look at, and a du over /tmp
# lists files no rule flagged. Name the largest candidates instead, with the
# purpose that matched them.
echo "  largest candidates:"
if (( ${#found[@]} > 0 )); then
  # awk reads the whole stream: `head -5` closes the pipe early, which kills
  # sort with SIGPIPE and, under pipefail, the whole report with exit 141.
  printf '%s\n' "${found[@]}" | sort -t'|' -k1,1nr |
    awk -F'|' 'NR<=5 && NF>=3 {printf "    %6.1f MB  %s  (%s)\n", $1/1024, $2, $3}'
else
  echo "    none"
fi
