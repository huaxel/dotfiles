#!/usr/bin/env bash
# The pi install must retry a publish that has not propagated, keep the previous
# pins when it still cannot build, and never leave the manifest pointing at a
# range npm cannot install.
#
# The failure it encodes is measured, not imagined: pi-vibe-acp 0.13.4 was
# published at 10:55Z, the install at 10:59Z got "404 Not Found - GET
# .../pi-vibe-acp-0.13.4.tgz", and the same URL answered 200 an hour later. The
# pin was not wrong, only early — so the honest outcome is "postponed", not a red
# weekly report, and never a manifest the next switch inherits.
set -euo pipefail

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

root=$(cd "$(dirname "$0")/../.." && pwd -P)
script=$root/scripts/pi-extensions-install.sh
[[ -f $script ]] || fail "pi-extensions-install.sh not found at $script"

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
bin=$work/bin
mkdir -p "$bin"

# npm stub: fail the first STUB_FAIL_TIMES "install" calls, then succeed.
cat >"$bin/npm" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = install ] || exit 97
count=0
if [ -f "${STUB_COUNT:-/nonexistent}" ]; then count=$(cat "$STUB_COUNT"); fi
count=$((count + 1))
printf '%s\n' "$count" >"${STUB_COUNT:-/dev/null}"
if [ "$count" -le "${STUB_FAIL_TIMES:-0}" ]; then exit 1; fi
exit 0
STUB

# bump stub: replaces the manifest the way pkg-outdated.py --bump-pi would.
cat >"$bin/bump" <<'STUB'
#!/usr/bin/env bash
printf '{ "name": "fixture", "dependencies": { "pkg": "^0.0.2" } }\n' \
  >"${PI_EXTENSIONS_DIR:?}/package.json"
STUB
chmod +x "$bin/npm" "$bin/bump"

original='{ "name": "fixture", "dependencies": { "pkg": "^0.0.1" } }'

# fixture <name> -> case directory holding the pre-bump manifest and a copy.
fixture() {
  local dir=$work/$1
  mkdir -p "$dir"
  printf '%s\n' "$original" >"$dir/package.json"
  cp "$dir/package.json" "$dir/original.json"
  printf '%s\n' "$dir"
}

# 1. One failed attempt then a success: the install completes and keeps the bump.
dir=$(fixture retry)
out=$(env PATH="$bin:$PATH" PI_EXTENSIONS_DIR="$dir" STUB_COUNT="$dir/count" \
  STUB_FAIL_TIMES=1 PI_INSTALL_ATTEMPTS=3 PI_RETRY_DELAY=0 PI_BUMP_CMD="$bin/bump" \
  "$script") || fail "a single failed attempt must be retried, got: $out"
grep -q 'installed tree at manifest ranges' <<<"$out" || fail "missing success line: $out"
[ "$(cat "$dir/count")" = 2 ] || fail "expected 2 npm calls, saw $(cat "$dir/count")"
grep -q '\^0\.0\.2' "$dir/package.json" || fail "success must keep the bumped manifest"

# 2. The new version is still not installable: exit 3 (postponed) and the tree is
#    left on the pins it had, not on a range npm cannot build.
dir=$(fixture postponed)
rc=0
out=$(env PATH="$bin:$PATH" PI_EXTENSIONS_DIR="$dir" STUB_COUNT="$dir/count" \
  STUB_FAIL_TIMES=1 PI_INSTALL_ATTEMPTS=1 PI_RETRY_DELAY=0 PI_BUMP_CMD="$bin/bump" \
  "$script" 2>&1) || rc=$?
[ "$rc" -eq 3 ] || fail "expected exit 3 (postponed), got $rc: $out"
grep -q 'postponed: kept the previous pins' <<<"$out" || fail "no postponement reported: $out"
[ "$(cat "$dir/count")" = 2 ] || fail "expected a fallback install, saw $(cat "$dir/count") calls"
cmp -s "$dir/package.json" "$dir/original.json" ||
  fail "postponed install must keep the previous pin: $(cat "$dir/package.json")"

# 3. Even the previous pins fail: exit 1, every attempt made, manifest restored.
dir=$(fixture exhausted)
rc=0
out=$(env PATH="$bin:$PATH" PI_EXTENSIONS_DIR="$dir" STUB_COUNT="$dir/count" \
  STUB_FAIL_TIMES=99 PI_INSTALL_ATTEMPTS=2 PI_RETRY_DELAY=0 PI_BUMP_CMD="$bin/bump" \
  "$script" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "expected exit 1 when everything fails, got $rc: $out"
[ "$(cat "$dir/count")" = 3 ] || fail "expected 3 npm calls (2 + fallback), saw $(cat "$dir/count")"
cmp -s "$dir/package.json" "$dir/original.json" ||
  fail "manifest not restored after a failed install: $(cat "$dir/package.json")"
grep -q 'previous pins restored' <<<"$out" || fail "no restore in the reported output: $out"

# 4. Nothing was bumped, so a failure is real and the fallback is skipped.
dir=$(fixture unchanged)
rc=0
out=$(env PATH="$bin:$PATH" PI_EXTENSIONS_DIR="$dir" STUB_COUNT="$dir/count" \
  STUB_FAIL_TIMES=1 PI_INSTALL_ATTEMPTS=1 PI_RETRY_DELAY=0 PI_BUMP_CMD=true \
  "$script" 2>&1) || rc=$?
[ "$rc" -eq 1 ] || fail "expected exit 1 at unchanged ranges, got $rc: $out"
[ "$(cat "$dir/count")" = 1 ] || fail "no fallback should run at unchanged ranges, saw $(cat "$dir/count")"
grep -q 'ranges already pinned' <<<"$out" || fail "failure at unchanged ranges not named: $out"

# 5. A failed bump is not fatal: the install still runs and succeeds.
dir=$(fixture nobump)
out=$(env PATH="$bin:$PATH" PI_EXTENSIONS_DIR="$dir" STUB_COUNT="$dir/count" \
  PI_RETRY_DELAY=0 PI_BUMP_CMD=false "$script") || fail "a failed bump must not fail the install: $out"
grep -q 'bump skipped' <<<"$out" || fail "a failed bump should be reported as skipped: $out"
cmp -s "$dir/package.json" "$dir/original.json" || fail "a skipped bump must not alter the manifest"

# 6. A missing manifest is a setup error, not an install failure.
dir=$work/none
mkdir -p "$dir"
rc=0
env PATH="$bin:$PATH" PI_EXTENSIONS_DIR="$dir" PI_RETRY_DELAY=0 PI_BUMP_CMD=true \
  "$script" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "expected exit 2 without a manifest, got $rc"

echo "pi-extensions-install: 6 checks passed"
