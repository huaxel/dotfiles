#!/usr/bin/env bash
# Pin down scripts/nix-gh.sh: it must hand a GitHub token to nix, and must run
# plain nix when it has none.
#
# The failure it exists for is a shared 60-request-per-hour quota on
# api.github.com, which no test can reproduce here, so the stubs report what nix
# was given instead: the exported NIX_CONFIG line, the arguments unchanged, and
# the exit status unharmed.
#
# The wrapper's PATH is deliberately only stubs plus bash: no grep, no /usr/bin.
# That is the shape of the macOS launchd agent's PATH, where the wrapper once
# printed "grep: command not found" and appended a duplicate access-tokens line
# over the configured one. A future grep in the wrapper fails here on purpose.
set -euo pipefail

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

root=$(cd "$(dirname "$0")/../.." && pwd -P)
wrapper=$root/scripts/nix-gh.sh
[[ -f $wrapper ]] || fail "nix-gh.sh not found at $wrapper"

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
home=$work/home
bin=$work/bin
nogh=$work/nogh
tools=$work/tools
mkdir -p "$home" "$bin" "$nogh" "$tools"

# The wrapper may rely on bash and nothing else; grep absent is the assertion.
ln -s "$(command -v bash)" "$tools/bash"

# nix stub: report what it was handed, then act like the real exit status.
cat >"$bin/nix" <<'STUB'
#!/usr/bin/env bash
printf 'NIX_CONFIG=%s\n' "${NIX_CONFIG:-<unset>}"
printf 'argv=%s\n' "$*"
exit "${STUB_NIX_RC:-0}"
STUB

# gh stub: the token a logged-in gh would print, or a non-zero status.
cat >"$bin/gh" <<'STUB'
#!/usr/bin/env bash
if [ "${STUB_GH_RC:-0}" != 0 ]; then exit "${STUB_GH_RC:-0}"; fi
printf '%s\n' "${STUB_TOKEN:-}"
STUB
chmod +x "$bin/nix" "$bin/gh"
cp "$bin/nix" "$nogh/nix"

with_gh=$bin:$tools
without_gh=$nogh:$tools
PATH=$without_gh command -v gh >/dev/null && fail "test assumption broken: gh is reachable without \$bin"

token='access-tokens = github.com=stub-token-123'

# 1. A login yields a token line and passes the arguments through untouched.
out=$(env -u NIX_CONFIG PATH="$with_gh" HOME="$home" STUB_TOKEN=stub-token-123 \
  "$wrapper" flake update --flake "$root") || fail "wrapper failed with a token available"
grep -qxF "NIX_CONFIG=$token" <<<"$out" || fail "token not exported to nix: $out"
grep -qxF "argv=flake update --flake $root" <<<"$out" || fail "arguments not passed through: $out"

# 2. An empty token exports nothing and invents no NIX_CONFIG.
out=$(env -u NIX_CONFIG PATH="$with_gh" HOME="$home" STUB_TOKEN= \
  "$wrapper" flake update) || fail "wrapper failed without a token"
grep -qxF 'NIX_CONFIG=<unset>' <<<"$out" || fail "NIX_CONFIG invented without a token: $out"

# 3. gh present but not logged in: same fallback, still succeeds.
out=$(env -u NIX_CONFIG PATH="$with_gh" HOME="$home" STUB_GH_RC=1 \
  "$wrapper" flake update) || fail "wrapper failed when gh is not logged in"
grep -qxF 'NIX_CONFIG=<unset>' <<<"$out" || fail "NIX_CONFIG invented when gh is not logged in: $out"

# 4. No gh at all: plain nix, not a hard failure.
out=$(env -u NIX_CONFIG PATH="$without_gh" HOME="$home" \
  "$wrapper" flake update) || fail "wrapper failed without gh installed"
grep -qxF 'NIX_CONFIG=<unset>' <<<"$out" || fail "must not invent NIX_CONFIG without gh: $out"

# 5. An existing access-tokens entry is left alone, even for another host:
#    clobbering a working credential is worse than the 403 this fixes.
existing='access-tokens = gitlab.com=keep-me'
out=$(env NIX_CONFIG="$existing" PATH="$with_gh" HOME="$home" STUB_TOKEN=stub-token-123 \
  "$wrapper" flake update) || fail "wrapper failed with existing access-tokens"
grep -qxF "NIX_CONFIG=$existing" <<<"$out" || fail "existing access-tokens clobbered: $out"

# 6. Other NIX_CONFIG settings survive the token being appended.
out=$(env NIX_CONFIG='experimental-features = nix-command flakes' PATH="$with_gh" \
  HOME="$home" STUB_TOKEN=stub-token-123 "$wrapper" flake update) ||
  fail "wrapper failed with an existing NIX_CONFIG"
grep -qF 'experimental-features = nix-command flakes' <<<"$out" ||
  fail "existing NIX_CONFIG setting lost: $out"
grep -qxF "$token" <<<"$out" || fail "token not appended to an existing NIX_CONFIG: $out"

# 7. nix's exit status is the wrapper's: a failed update must not look successful.
rc=0
env -u NIX_CONFIG PATH="$without_gh" HOME="$home" STUB_NIX_RC=3 "$wrapper" flake metadata \
  >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 3 ] || fail "expected nix's exit 3 to propagate, got $rc"

# 8. This runs on macOS, whose /bin/bash is 3.2 and whose launchd PATH has no
#    grep: keep the wrapper inside that dialect, or it fails with "bad
#    substitution" on a host that works today.
if grep -nE '\$\{[A-Za-z_]+(,,|\^\^)|mapfile|readarray|declare -A|\|&' "$root/scripts/nix-gh.sh"; then
  fail "bash-4-only construct in a script the macOS timer may run"
fi

echo "nix-gh: 8 checks passed"
