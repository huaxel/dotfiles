#!/usr/bin/env bash
# Install the pi extension tree at its manifest ranges, and let a publish that
# has not propagated yet postpone the update instead of failing the week.
#
# A version can appear in the registry metadata minutes before its tarball is
# served. Measured on 2027-01-02: pi-vibe-acp 0.13.4 was published at 10:55Z and
# `npm install` at 10:59Z died with "404 Not Found - GET
# …/pi-vibe-acp-0.13.4.tgz", while the same URL answered 200 an hour later. The
# bump step therefore decides *what* is latest; this script decides whether the
# tree can be built from it:
#
#   1. retry the install a few times, which covers the short lag;
#   2. on a longer lag, go back to the ranges this tree already had. They were
#      installable when they were written, so the timer keeps a working tree and
#      tries the new version again next run;
#   3. only when even the previous ranges fail is the week genuinely broken.
#
# Restoring matters on its own: the tree is shared, so an uninstallable range
# would be inherited by every later `nix-switch` and `pi update --extensions`.
# Only the manifest is restored: measured on npm 10, a failed `npm install`
# leaves package-lock.json byte-identical, so there is no poisoned lock to undo.
#
# Commands used: bash builtins, plus mktemp/cp/rm/sleep/timeout from coreutils —
# the macOS launchd PATH has no /usr/bin, so anything outside that set would be
# missing there (a `cmp -s` compare once was, and silently read as "changed").
#
# Usage: scripts/pi-extensions-install.sh
# Exit: 0 installed, 3 postponed (previous pins kept), 1 install failed, 2 setup.
#
# Env: PI_EXTENSIONS_DIR    manifest directory (default: <repo>/pi/agent/npm)
#      NPM                  npm binary (default: npm)
#      PI_INSTALL_ATTEMPTS  total attempts at the bumped ranges (default 3)
#      PI_RETRY_DELAY       seconds between attempts (default 120)
#      PI_BUMP_CMD          range bump, run via bash -c; a test seam, since the
#                           real one queries the registry
set -uo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
dir=${PI_EXTENSIONS_DIR:-$repo/pi/agent/npm}
# Exported, not just assigned: the bump command runs in this environment and has
# to look at the same manifest npm will install from.
export PI_EXTENSIONS_DIR="$dir"
manifest=$dir/package.json
npm_bin=${NPM:-npm}
attempts=${PI_INSTALL_ATTEMPTS:-3}
delay=${PI_RETRY_DELAY:-120}
bump=${PI_BUMP_CMD:-"python3 '$repo/scripts/pkg-outdated.py' --bump-pi"}

if [ ! -f "$manifest" ]; then
  echo "no manifest at $manifest" >&2
  exit 2
fi

backup=$(mktemp -t pi-package.XXXXXX) || exit 2
trap 'rm -f "$backup"' EXIT
cp "$manifest" "$backup" || exit 2

install() {
  # timeout: an npm that hangs must not hold the weekly timer for hours.
  ( cd "$dir" && timeout 600 "$npm_bin" install )
}

# A caret range on a 0.x package cannot cross a minor, so the ranges are
# rewritten first; otherwise the install only replays the last manual bump.
if ! bash -c "$bump"; then
  echo "bump skipped (offline?)"
fi

attempt=1
while :; do
  if install; then
    echo "installed tree at manifest ranges"
    exit 0
  fi
  if [ "$attempt" -ge "$attempts" ]; then break; fi
  echo "install attempt $attempt failed; retrying in ${delay}s"
  sleep "$delay"
  attempt=$((attempt + 1))
done

# The ranges that were already pinned do not build either: retrying them would
# only repeat the same failure.
if [ "$(<"$backup")" = "$(<"$manifest")" ]; then
  echo "install failed at the ranges already pinned" >&2
  exit 1
fi

# A postponed update is not a failure: the tree still builds, the pins are the
# ones that worked before, and the next run picks the new version up again.
if cp "$backup" "$manifest" && install; then
  echo "postponed: kept the previous pins; the new version is not installable yet"
  exit 3
fi

cp "$backup" "$manifest" 2>/dev/null || echo "could not restore $manifest" >&2
echo "install failed; previous pins restored" >&2
exit 1
