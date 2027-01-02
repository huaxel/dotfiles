#!/usr/bin/env bash
# Update the layers where "latest" is unambiguous and a rollback is a rerun.
#
# Deliberately does NOT switch anything: it updates npm globals, uv tools, the pi
# extension tree, neovim plugins and the flake inputs, then
# leaves the diff for review. Home Manager and the NixOS profile stay put until
# someone runs nix-switch, so a bad upstream cannot change the running system.
#
# Every step is independent: one failure logs and the rest continue. A summary is
# written to ~/.local/state/pkg-update/last-report.txt for the timer to notify on.
#
# Two commands cover daily use; everything else is an exception:
#
#   just outdated              what is behind, read-only
#   just update                update npm, uv, pi, neovim, and the flake inputs
#   just update --switch       also build, switch, health-gate, roll back if unwell
#
# The flake step is on by default (it is the point of the job); --no-flake,
# --no-nvim, --no-pi, --no-npm and --no-uv exist for the timer variants and for
# debugging a single layer.
set -uo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
state="${XDG_STATE_HOME:-$HOME/.local/state}/pkg-update"
mkdir -p "$state"
stamp=$(date -u +%Y%m%dT%H%M%SZ)
log="$state/$stamp.log"
report="$state/last-report.txt"

dry_run=0
with_flake=1
with_switch=0
do_nvim=1
do_pi=1
do_npm=1
do_uv=1
for arg in "$@"; do
  case "$arg" in
    --dry-run) dry_run=1 ;;
    --no-flake) with_flake=0 ;;
    --switch) with_switch=1; with_flake=1 ;;
    --no-nvim) do_nvim=0 ;;
    --no-pi) do_pi=0 ;;
    --no-npm) do_npm=0 ;;
    --no-uv) do_uv=0 ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done

say() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*" | tee -a "$log"; }
fails=0
fail() { say "FAIL $*"; fails=$((fails + 1)); }
# Not a failure, but not nothing either: these reach the report the timer notifies
# from, so a layer that keeps postponing or keeps being skipped is visible at a
# glance instead of only in the log.
notes=()
note() { say "$*"; notes+=("$*"); }

# The steps below call these helpers, so say so up front: a checkout that has this
# script but not them would otherwise fail mid-run with a bare "No such file".
for helper in scripts/nix-gh.sh scripts/pi-extensions-install.sh; do
  if [ ! -x "$repo/$helper" ]; then
    say "missing $helper beside this script; nothing attempted"
    exit 2
  fi
done

if [ "$dry_run" -eq 1 ]; then
  say "dry run: would update npm globals, uv tools, pi extensions, neovim plugins"
  [ "$with_flake" -eq 1 ] && say "dry run: would update flake inputs and run nix flake check"
  [ "$with_switch" -eq 1 ] && say "dry run: would then build, switch, and roll back if a gated unit is dead"
  say "behind now: $(cd "$repo" && python3 scripts/pkg-outdated.py 2>/dev/null | tail -1)"
  exit 0
fi

say "=== flake inputs ==="
if [ "$with_flake" -eq 1 ]; then
  # Only unrelated edits block this: the pi tree and flake.lock are what this
  # script changes itself, so counting them would skip the flake step every week.
  unrelated=$(git -C "$repo" status --porcelain -- . ':(exclude)pi/agent/npm' ':(exclude)flake.lock')
  if [ -n "$unrelated" ]; then
    note "skipped flake inputs: unrelated work in the tree"
  else
    backup=$(mktemp -t flake-lock.XXXXXX)
    cp "$repo/flake.lock" "$backup"
    # nix-gh.sh supplies a GitHub token: a branch input like aurora resolves
    # through api.github.com, whose anonymous quota is per source IP and is
    # easily spent on a shared address.
    nix_gh="$repo/scripts/nix-gh.sh"
    if timeout 300 "$nix_gh" flake update --flake "$repo" >>"$log" 2>&1; then
      if timeout 1800 "$nix_gh" flake check --all-systems --no-build >>"$log" 2>&1; then
        say "flake inputs updated and evaluate"
      else
        cp "$backup" "$repo/flake.lock"
        fail "flake evaluate failed; flake.lock restored"
      fi
    else
      cp "$backup" "$repo/flake.lock"
      # nix-gh.sh logs in when it can, so a 403 here means no usable token was
      # found (or its own quota ran out). Either way it is not a regression in
      # this repository and must not look broken in the report.
      if grep -q "API rate limit exceeded" "$log"; then
        note "blocked: GitHub API rate limit; flake.lock restored, retry later"
      else
        fail "nix flake update failed"
      fi
    fi
    rm -f "$backup"
  fi
else
  say "skipped (--no-flake)"
fi

say "=== switch ==="
if [ "$with_switch" -eq 1 ]; then
  # A switch deploys exactly this tree, so anything uncommitted or unrelated is
  # reason enough to stop: the recipe itself only warns here.
  if [ -n "$(git -C "$repo" status --porcelain)" ]; then
    say "skipped: working tree is dirty; a switch deploys this tree"
  else
    host=$(bash "$repo/scripts/nixos-switch-target.sh" "$(hostname)" "$(uname -r)" "")
    # Realise the closure first so a build failure costs a build, not a rebuild.
    if ( cd "$repo" && timeout 1800 just nixos-build "$host" >>"$log" 2>&1 ); then
      if ( cd "$repo" && timeout 1800 just nixos-switch >>"$log" 2>&1 ); then
        if bash "$repo/scripts/switch-health.sh" >>"$log" 2>&1; then
          say "switched to a new generation; every gated unit is active"
        else
          fail "post-switch health gate failed"
          if ( cd "$repo" && timeout 900 sudo nixos-rebuild switch --rollback >>"$log" 2>&1 ); then
            say "rolled back to the previous generation"
          else
            fail "rollback failed; this needs a human"
          fi
        fi
      else
        fail "nixos-switch failed; nothing was activated"
      fi
    else
      fail "nixos-build failed; nothing was switched"
    fi
  fi
else
  say "skipped (add --switch to apply the update)"
fi

say "=== npm globals ==="
if [ "$do_npm" -eq 1 ] && command -v npm >/dev/null 2>&1; then
  behind=$(npm outdated -g --json 2>/dev/null | python3 -c 'import json,sys
try: print("\n".join(sorted(json.load(sys.stdin).keys())))
except Exception: pass')
  if [ -z "$behind" ]; then
    say "already current"
  else
    while IFS= read -r pkg; do
      [ -n "$pkg" ] || continue
      if timeout 300 npm install -g "$pkg@latest" >>"$log" 2>&1; then
        say "updated $pkg"
      else
        fail "npm $pkg"
      fi
    done <<EOF
$behind
EOF
  fi
else
  say "skipped"
fi

say "=== uv tools ==="
if [ "$do_uv" -eq 1 ] && command -v uv >/dev/null 2>&1; then
  # --all aborts the whole batch on one bad source, so each tool is its own unit.
  tools=$(uv tool list 2>/dev/null | awk '/^[a-zA-Z]/ {print $1}')
  while IFS= read -r tool; do
    [ -n "$tool" ] || continue
    receipt="${XDG_DATA_HOME:-$HOME/.local/share}/uv/tools/$tool/uv-receipt.toml"
    # A tool installed from a private git source cannot be fetched without
    # credentials; upgrading it every week only produces a red report.
    if [ -f "$receipt" ] && grep -q 'git = ' "$receipt"; then
      say "skipped $tool: private git source needs credentials"
      continue
    fi
    if timeout 300 uv tool upgrade "$tool" >>"$log" 2>&1; then
      say "checked $tool"
    else
      fail "uv $tool"
    fi
  done <<EOF
$tools
EOF
else
  say "skipped"
fi

say "=== pi extensions ==="
if [ "$do_pi" -eq 1 ] && [ -f "$repo/pi/agent/npm/package.json" ]; then
  # Rewrites the 0.x ranges, retries an install that outran a publish, and keeps
  # the previous pins when the new version is not installable yet.
  pi_rc=0
  "$repo/scripts/pi-extensions-install.sh" >>"$log" 2>&1 || pi_rc=$?
  case "$pi_rc" in
    0) say "installed tree at manifest ranges" ;;
    # Published before its tarball was served: last week's pins still build, so
    # this is a postponement rather than a broken week.
    3) note "postponed: kept the previous pins; the new version is not installable yet" ;;
    *) fail "pi npm install" ;;
  esac
else
  say "skipped"
fi

say "=== neovim plugins ==="
if [ "$do_nvim" -eq 1 ] && command -v nvim >/dev/null 2>&1; then
  # The lock lives in stdpath(state) since it is machine state, not config.
  if timeout 600 nvim --headless "+Lazy! update" +qa >>"$log" 2>&1; then
    say "plugins updated"
  else
    fail "nvim lazy update"
  fi
else
  say "skipped"
fi

say "=== drift after update ==="
( cd "$repo" && python3 scripts/pkg-outdated.py ) >>"$log" 2>&1
summary=$(grep -E "^[0-9]+ layers, " "$log" | tail -1)
changed=$(git -C "$repo" status --porcelain | wc -l | tr -d ' ')
say "working tree: $changed changed file(s)"
{
  printf '%s\n' "${summary:-no drift summary (pkg-outdated failed)}"
  echo "working tree: $changed changed file(s)"
  # Guarded, not defaulted: an empty array expansion trips "unbound variable"
  # under set -u in the bash versions older than 4.4.
  if [ "${#notes[@]}" -gt 0 ]; then
    printf 'note: %s\n' "${notes[@]}"
  fi
} > "$report"
say "report: $report"

if [ "$fails" -gt 0 ]; then
  say "$fails step(s) failed; see $log"
  exit 1
fi
say "all steps clean; review the diff before nix-switch"
