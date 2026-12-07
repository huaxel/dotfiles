#!/usr/bin/env bash
# Tests the key-set guard in .githooks/pre-commit: one host's plaintext must not
# silently remove or comment out keys that the shared secrets/*.enc carries.
#
# The hook is exercised for real, in a throwaway git repo, with `just` and `sops`
# stubbed on PATH so the test needs neither an age key nor the dev shell.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
HOOK="$ROOT/.githooks/pre-commit"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

FAKE="$TMP/dotfiles"                 # stands in for the dotfiles checkout
FAKE_HOME="$TMP/home"
PLAIN="$FAKE_HOME/.config/environment.d/99-environment.conf"
ENC="$FAKE/secrets/environment.d.enc"
SIDECAR="$FAKE/secrets/.state/environment.d.sha256"
MARKER="$TMP/encrypted.marker"
PRINTED="$TMP/hook.out"

mkdir -p "$FAKE/.githooks" "$FAKE/secrets/.state" "$FAKE/bin" "$(dirname "$PLAIN")"
cp "$HOOK" "$FAKE/.githooks/pre-commit"
git init -q "$FAKE"

# `just` stub: the hook runs `just check-precommit` before touching secrets, and
# running the real recipe here would check this temp tree instead of the repo.
cat >"$FAKE/bin/just" <<'STUB'
#!/bin/sh
exit 0
STUB

# `sops` stub: decrypt replays a fixture plaintext (the committed .enc), encrypt
# records that it ran and copies the staged plaintext through.
cat >"$FAKE/bin/sops" <<STUB
#!/bin/sh
set -eu
case "\$*" in
  *--decrypt*)
    [ "\${FAKE_SOPS_DECRYPT_FAIL:-}" = "1" ] && exit 1
    cat "\${FAKE_COMMITTED_PLAINTEXT:?}"
    ;;
  *--encrypt*)
    : >"$MARKER"
    # The real sops encrypts its file argument. A bare \`cat\` reads stdin, and
    # an open stdin pipe (an agent runner, not a terminal) never closes, which
    # hung the whole gate for minutes instead of failing.
    for last; do :; done
    cat "\$last"
    ;;
  *) exit 1 ;;
esac
STUB

chmod +x "$FAKE/bin/just" "$FAKE/bin/sops" "$FAKE/.githooks/pre-commit"

fail() {
  echo "  ❌ $1" >&2
  echo "----- hook output -----" >&2
  cat "$PRINTED" >&2
  exit 1
}

# run_hook [VAR=value ...] — runs the hook with stubs; keeps status in $RC
run_hook() {
  rm -f "$MARKER"
  set +e
  ( cd "$FAKE" && env HOME="$FAKE_HOME" PATH="$FAKE/bin:$PATH" "$@" \
      bash "$FAKE/.githooks/pre-commit" ) >"$PRINTED" 2>&1
  RC=$?
  set -e
}

# reset_case <committed plaintext> <host plaintext> [sidecar hash]
reset_case() {
  printf '%s' "$1" >"$TMP/committed.conf"
  printf '%s' "$2" >"$PLAIN"
  printf 'sealed\n' >"$ENC"
  rm -f "$SIDECAR"
  [ -n "${3:-}" ] && printf '%s\n' "$3" >"$SIDECAR"
  export FAKE_COMMITTED_PLAINTEXT="$TMP/committed.conf"
  unset FAKE_SOPS_DECRYPT_FAIL || true
}

COMMITTED='FOO=one
BAR=two
'

# 1. A key that exists only in the shared file is a fleet-wide deletion.
reset_case "$COMMITTED" 'FOO=one
'
run_hook
[ "$RC" -ne 0 ] || fail "missing key BAR should abort the commit"
grep -q 'BAR' "$PRINTED" || fail "missing key BAR should be named"
[ ! -e "$MARKER" ] || fail "must not re-encrypt when a key would be dropped"
echo "  ✅ refuses a plaintext that drops a shared key"

# 2. Commenting a key out disables it everywhere — same refusal as deleting it.
reset_case "$COMMITTED" 'FOO=one
#BAR=two
'
run_hook
[ "$RC" -ne 0 ] || fail "commented-out BAR should abort the commit"
grep -q 'commented' "$PRINTED" || fail "commented-out BAR should be reported as such"
[ ! -e "$MARKER" ] || fail "must not re-encrypt when a key would be commented out"
echo "  ✅ refuses a plaintext that comments out a shared key"

# 3. The override is explicit, and says what it is doing.
reset_case "$COMMITTED" 'FOO=one
'
run_hook ALLOW_SECRET_KEY_DROP=1
[ "$RC" -eq 0 ] || fail "ALLOW_SECRET_KEY_DROP=1 should let the commit through"
[ -e "$MARKER" ] || fail "override should still re-encrypt"
grep -q 'ALLOW_SECRET_KEY_DROP' "$PRINTED" || fail "override should be echoed"
echo "  ✅ ALLOW_SECRET_KEY_DROP=1 overrides, loudly"

# 4. Adding a host-local key is allowed, but never silent.
reset_case 'FOO=one
' 'FOO=one
NEWKEY=three
'
run_hook
[ "$RC" -eq 0 ] || fail "adding a key should not block the commit"
[ -e "$MARKER" ] || fail "adding a key should re-encrypt"
grep -q 'NEWKEY' "$PRINTED" || fail "added key should be named"
echo "  ✅ allows additions and names them"

# 5. Unchanged plaintext stays untouched (the sidecar short-circuit).
reset_case "$COMMITTED" "$COMMITTED"
HASH=$(cd "$TMP" && { sha256sum committed.conf 2>/dev/null || shasum -a 256 committed.conf; } | awk '{print $1}')
printf '%s\n' "${HASH:-x}" >"$SIDECAR"
printf '%s' "$COMMITTED" >"$PLAIN"
if [ "$( { sha256sum "$PLAIN" 2>/dev/null || shasum -a 256 "$PLAIN"; } | awk '{print $1}')" = "$(cat "$SIDECAR")" ]; then
  run_hook
  [ "$RC" -eq 0 ] || fail "unchanged plaintext should pass"
  [ ! -e "$MARKER" ] || fail "unchanged plaintext should not re-encrypt"
  echo "  ✅ unchanged plaintext is not re-encrypted"
fi

# 6. Without the age key the guard cannot compare; it warns instead of blocking,
#    so a host that can encrypt but not decrypt keeps working.
reset_case "$COMMITTED" 'FOO=one
'
run_hook FAKE_SOPS_DECRYPT_FAIL=1
[ "$RC" -eq 0 ] || fail "undecryptable .enc should warn, not block"
[ -e "$MARKER" ] || fail "undecryptable .enc should still re-encrypt (previous behaviour)"
grep -q 'unverified' "$PRINTED" || fail "undecryptable .enc should be flagged"
echo "  ✅ warns (does not block) when the .enc cannot be decrypted"

# 7. A changed value is a legitimate rotation, so it commits — but it is named,
#    because that is how one host's key silently became the fleet's.
reset_case 'FOO=one
BAR=two
' 'FOO=CHANGED
BAR=two
'
run_hook
[ "$RC" -eq 0 ] || fail "a changed value should not block the commit"
[ -e "$MARKER" ] || fail "a changed value should re-encrypt"
CHANGED_LINE=$(sed -n 's/^ *changed: *//p' "$PRINTED")
[ "$CHANGED_LINE" = "FOO" ] || fail "only FOO changed, got: '$CHANGED_LINE'"
echo "  ✅ reports a changed value, naming only the key that changed"

# 8. Re-enabling a key another host commented out is a fleet-wide switch too.
reset_case 'FOO=one
#BAR=two
' 'FOO=one
BAR=two
'
run_hook
[ "$RC" -eq 0 ] || fail "re-enabling a key should not block the commit"
REACTIVATED_LINE=$(sed -n 's/^ *re-enabled: *//p' "$PRINTED")
[ "$REACTIVATED_LINE" = "BAR" ] || fail "BAR should be reported as re-enabled, got: '$REACTIVATED_LINE'"
echo "  ✅ reports a re-enabled key"

bash -n "$HOOK" || fail "hook has shell syntax errors"

echo "pre-commit secrets guard checks passed"
