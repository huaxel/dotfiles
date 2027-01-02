#!/usr/bin/env bash
# Fixture tests for the home-root rules in scripts/tmp-janitor.sh: old agent
# scratch left at the home root must be reported, fresh work in progress must
# not be, and the files a person deliberately keeps there must never be counted.
#
# The janitor prints a single summary line, and its other rules cover ambient
# /tmp and ~/.cache, so nothing here asserts absolute totals. Every check
# compares against the same fake HOME one step earlier, and retries once because
# a concurrent build can add a scratch directory between two snapshots.
set -euo pipefail

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

root=$(cd "$(dirname "$0")/../.." && pwd -P)
janitor=$root/scripts/tmp-janitor.sh
[[ -f $janitor ]] || fail "tmp-janitor.sh not found at $janitor"

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
work=$(cd "$work" && pwd -P)
home=$work/home
mkdir -p "$home"

# Portable fixture mtimes: GNU date wants -d, BSD date wants -v.
old_5d=$(date -u -d '5 days ago' +%Y%m%d%H%M 2>/dev/null || date -u -v-5d +%Y%m%d%H%M)
old_3h=$(date -u -d '3 hours ago' +%Y%m%d%H%M 2>/dev/null || date -u -v-3H +%Y%m%d%H%M)
[[ -n $old_5d && -n $old_3h ]] || fail "could not compute fixture timestamps"

cand=0
mb=0.0
fresh=0
summary=

snapshot() {
  local line
  # sed reads the stream to the end: closing the pipe early makes the
  # janitor die of SIGPIPE in its own du|sort|awk tail under pipefail.
  line=$(HOME=$home "$janitor" | sed -n '1p')
  summary=$line
  cand=$(sed -n 's/.*report-only): \([0-9][0-9]*\) old candidate.*/\1/p' <<<"$line")
  mb=$(sed -n 's/.*old candidate(s), \([0-9.][0-9.]*\) MB.*/\1/p' <<<"$line")
  fresh=$(sed -n 's/.*; \([0-9][0-9]*\) not flagged.*/\1/p' <<<"$line")
  [[ -n $cand && -n $mb && -n $fresh ]] || fail "unparsable janitor summary: $line"
}

# expect_cand <expected delta> <label>
expect_cand() {
  local want=$1 label=$2 got=0
  for _ in 1 2; do
    snapshot
    got=$((cand - base_cand))
    (( got == want )) && return 0
  done
  printf 'FAIL: %s: expected %d new candidate(s), saw %d\n' "$label" "$want" "$got" >&2
  printf '      summary: %s\n' "$summary" >&2
  exit 1
}

snapshot
base_cand=$cand
base_mb=$mb

# Keepers: matched by no rule, so their age must change nothing.
printf 'http://localhost\n' >"$home/Caddyfile"
printf '{"servers":{}}\n' >"$home/.mcp.json"
printf '{"name":"soak","ok":true}\n' >"$home/ledger.jsonl"
printf 'diff --git a/f b/f\n' >"$home/dotfiles-local.patch"
printf 'backup\n' >"$home/.bashrc.hm-backup"
printf 'backup\n' >"$home/.gitconfig.dotter-backup-20260902"
printf 'backup\n' >"$home/.npmrc.bak-macos-prefix"
touch -t "$old_5d" "$home/Caddyfile" "$home/.mcp.json" "$home/ledger.jsonl" \
  "$home/dotfiles-local.patch" "$home/.bashrc.hm-backup" \
  "$home/.gitconfig.dotter-backup-20260902" "$home/.npmrc.bak-macos-prefix"
expect_cand 0 "keepers are not scratch"

# Old agent scratch at the home root, 512 KiB each so block rounding is visible.
for name in bench.py runner.sh server.log; do
  head -c 524288 /dev/urandom >"$home/$name"
done
touch -t "$old_5d" "$home/bench.py" "$home/runner.sh" "$home/server.log"
expect_cand 3 "old home-root scratch is reported"
grew=$(awk -v a="$mb" -v b="$base_mb" 'BEGIN{printf "%.2f", a - b}')
awk -v d="$grew" 'BEGIN{exit !(d >= 1.2)}' ||
  fail "reported size ignored the new scratch: +$grew MB"

# Work in progress, including the two probe namespaces, must stay unflagged.
for name in fresh.py fresh.sh fresh.log .fram-probe .t-curl; do
  printf 'in progress\n' >"$home/$name"
done
expect_cand 3 "fresh home-root files are not flagged"

# Old probe litter plus an orphaned Claude config write, one hour past its rule.
printf 'probe\n' >"$home/.fram-diag.log"
printf 'probe\n' >"$home/.t-nixj"
printf '{"a":1}\n' >"$home/.claude.json.tmp.4242.deadbeef"
touch -t "$old_5d" "$home/.fram-diag.log" "$home/.t-nixj"
touch -t "$old_3h" "$home/.claude.json.tmp.4242.deadbeef"
expect_cand 6 "old probe litter and orphaned claude temp are reported"

# A Claude temp that is still inside the one-hour window is a live write.
printf '{"a":2}\n' >"$home/.claude.json.tmp.4243.live"
expect_cand 6 "a fresh claude temp is not an orphan yet"

# The home tmp directory is scratch by name: one old run dir plus one old
# hidden run dir must be reported, and a fresh one must not be.
mkdir -p "$home/tmp/old-run" "$home/tmp/fresh-run" "$home/tmp/.hidden-run"
printf 'x\n' >"$home/tmp/old-run/out.txt"
printf 'x\n' >"$home/tmp/.hidden-run/out.txt"
printf 'x\n' >"$home/tmp/fresh-run/out.txt"
touch -t "$old_5d" "$home/tmp/old-run" "$home/tmp/.hidden-run"
expect_cand 8 "old home tmp run dirs are reported"

set +e
argout=$(HOME=$home "$janitor" extra 2>&1)
argrc=$?
set -e
(( argrc == 2 )) || fail "janitor accepted an argument (rc=$argrc): $argout"

# A full report must name five and still exit 0. Long names and enough of
# them push the sorted stream past one pipe buffer: a `head` in that
# pipeline then reverse-pressures sort into SIGPIPE, and pipefail turns
# that into exit 141 for the whole report.
pad=$(printf 'x%.0s' $(seq 1 150))
for n in $(seq 1 800); do
  printf '.' >"$home/bulk-$n-$pad.log"
done
touch -t "$old_5d" "$home"/bulk-*.log
set +e
bulkout=$(HOME=$home "$janitor" 2>&1)
bulkrc=$?
set -e
(( bulkrc == 0 )) || fail "report exited $bulkrc with many candidates"
shown=$(printf '%s\n' "$bulkout" | sed -n '/largest candidates:/,$p' | sed '1d' | grep -c ' MB  ')
(( shown == 5 )) || fail "expected 5 named candidates, saw $shown"

printf 'PASS: tmp-janitor reports home-root scratch and spares keepers and fresh work\n'
