#!/usr/bin/env bash
# Exercise scripts/framearch-mirror.sh against scratch fixtures only.
#
# The point of the script is that a mirror never shrinks the backup, so the
# scenarios are the ways a source repository goes bad: an unreadable repo, fewer
# snapshot files than the destination, and an unreachable destination. Each
# refusal is proved by fingerprinting the destination before and after, so a
# refusal that deleted something cannot pass. `restic` and `ssh` are stubs: no
# real repository, host or network is involved.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
SCRIPT="${MIRROR_SCRIPT:-$ROOT/scripts/framearch-mirror.sh}"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# The mirror script copies with rsync, and only restic and ssh are stubbed here,
# so a host without rsync (Windows: Scoop has no manifest for it) cannot run
# these scenarios. recovery-scripts.test.sh skips the same way.
if ! command -v rsync >/dev/null 2>&1; then
  echo "  ⚠️  rsync unavailable — fram mirror tests skipped"
  exit 0
fi

fail() {
  echo "FAIL $*" >&2
  exit 1
}
assert_absent() {
  if [ -e "$1" ]; then
    fail "expected absent: $1"
  fi
}
assert_contains() {
  if ! grep -qF -- "$2" "$1"; then
    echo "expected '$2' in $1" >&2
    sed 's/^/    /' "$1" >&2
    fail "missing expected text"
  fi
}

# snapshot_fingerprint <dir> — content checksum of everything in a directory, so
# a refusal can be shown to leave the destination exactly as it was.
snapshot_fingerprint() {
  (cd "$1" && find . -mindepth 1 -print | sort | while IFS= read -r entry; do
    if [ -d "$entry" ]; then
      printf 'dir  %s\n' "$entry"
    else
      printf 'file %s %s\n' "$entry" "$(cksum <"$entry")"
    fi
  done)
}

mkdir -p "$TMP/bin"

# restic stub: exits 0 unless a sibling marker file says otherwise.
mkdir -p "$TMP/bin-ok" "$TMP/bin-broken"
cat >"$TMP/bin-ok/restic" <<'EOF'
#!/usr/bin/env bash
echo "restic-stub $*" >>"${RESTIC_STUB_LOG:-/dev/null}"
exit 0
EOF
cat >"$TMP/bin-broken/restic" <<'EOF'
#!/usr/bin/env bash
echo "Fatal: unable to open config file" >&2
exit 1
EOF

# ssh stub: satisfies the prerequisite check and answers only for a reachable
# host. `deadhost` fails the way ssh fails when a host is off the wire.
cat >"$TMP/bin/ssh" <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
  case "$1" in
    -o) shift 2 ;;
    -*) shift ;;
    *) break ;;
  esac
done
host=$1
shift
if [ "$host" = "deadhost" ]; then
  echo "ssh: connect to host deadhost port 22: Connection timed out" >&2
  exit 255
fi
exec bash -c "$*"
EOF
chmod +x "$TMP/bin/ssh" "$TMP/bin-ok/restic" "$TMP/bin-broken/restic"

# fixture <name> <source-snapshots...> -- <dest-snapshots...>
make_fixture() {
  local name=$1
  shift
  local dir="$TMP/$name"
  mkdir -p "$dir/src/snapshots" "$dir/src/data" "$dir/dst/snapshots" "$dir/dst/data"
  echo repo >"$dir/src/config"
  echo repo >"$dir/dst/config"
  echo pack >"$dir/src/data/pack-one"
  echo pack >"$dir/dst/data/pack-one"
  local side=src
  for entry in "$@"; do
    if [ "$entry" = "--" ]; then
      side=dst
      continue
    fi
    echo "snapshot $entry" >"$dir/$side/snapshots/$entry"
  done
  echo "$dir"
}

run_mirror() { # <fixture-dir> <dest-spec> [restic-bin-dir]
  local dir=$1 dest=$2 restic_dir=${3:-$TMP/bin-ok}
  env PATH="$TMP/bin:$restic_dir:$PATH" \
    MIRROR_SOURCE_HOST=- \
    MIRROR_SOURCE_DIR="$dir/src" \
    MIRROR_SOURCE_REPO="stub:$dir/src" \
    MIRROR_DEST="$dest" \
    MIRROR_SSH="$TMP/bin/ssh" \
    MIRROR_RESTIC="$restic_dir/restic" \
    "$SCRIPT"
}

checked=0

# 1. A healthy source mirrors, including a snapshot the destination lacks.
dir=$(make_fixture healthy aaa bbb -- aaa)
out=$TMP/healthy.log
if ! run_mirror "$dir" "-:$dir/dst" >"$out" 2>&1; then
  sed 's/^/    /' "$out" >&2
  fail "a healthy mirror should succeed"
fi
assert_contains "$out" "mirrored 2 snapshot files"
[ -f "$dir/dst/snapshots/bbb" ] || fail "the new snapshot was not mirrored"
checked=$((checked + 1))

# 2. A source that has fewer snapshots than the destination is refused, and the
#    destination is left byte-identical. This is the case that used to delete.
dir=$(make_fixture stale aaa -- aaa bbb ccc)
before=$(snapshot_fingerprint "$dir/dst")
out=$TMP/stale.log
set +e
run_mirror "$dir" "-:$dir/dst" >"$out" 2>&1
rc=$?
set -e
[ "$rc" -eq 3 ] || fail "a shrinking source must exit 3, got $rc"
assert_contains "$out" "source 1 snapshot files, destination 3"
assert_contains "$out" "stale or partial"
after=$(snapshot_fingerprint "$dir/dst")
[ "$before" = "$after" ] || fail "the refusal changed the destination"
[ -f "$dir/dst/snapshots/ccc" ] || fail "the refusal deleted a snapshot"
checked=$((checked + 1))

# 3. A source repository that does not open is refused before any rsync.
dir=$(make_fixture unreadable aaa bbb -- aaa)
before=$(snapshot_fingerprint "$dir/dst")
out=$TMP/unreadable.log
set +e
run_mirror "$dir" "-:$dir/dst" "$TMP/bin-broken" >"$out" 2>&1
rc=$?
set -e
[ "$rc" -eq 3 ] || fail "an unreadable repository must exit 3, got $rc"
assert_contains "$out" "does not open as a restic repository"
after=$(snapshot_fingerprint "$dir/dst")
[ "$before" = "$after" ] || fail "the refusal changed the destination"
checked=$((checked + 1))

# 4. An unreachable destination fails rather than being read as empty.
dir=$(make_fixture unreachable aaa bbb)
out=$TMP/unreachable.log
set +e
run_mirror "$dir" "deadhost:$dir/dst" >"$out" 2>&1
rc=$?
set -e
[ "$rc" -eq 3 ] || fail "an unreachable destination must exit 3, got $rc"
assert_contains "$out" "cannot count snapshots on deadhost"
checked=$((checked + 1))

# 5. Equal counts mirror normally; the destination keeps what it has.
dir=$(make_fixture equal aaa bbb -- aaa bbb)
out=$TMP/equal.log
run_mirror "$dir" "-:$dir/dst" >"$out" 2>&1 || {
  sed 's/^/    /' "$out" >&2
  fail "equal counts should mirror"
}
assert_contains "$out" "source 2 snapshot files, destination 2"
[ -f "$dir/dst/snapshots/aaa" ] || fail "the destination lost a snapshot"
checked=$((checked + 1))

# 6. A source host that does not answer is refused quickly and by name, instead
#    of letting restic sit on a dropped connection.
dir=$(make_fixture unreachable-source aaa bbb -- aaa)
before=$(snapshot_fingerprint "$dir/dst")
out=$TMP/unreachable-source.log
set +e
env PATH="$TMP/bin:$TMP/bin-ok:$PATH" \
  MIRROR_SOURCE_HOST=deadhost \
  MIRROR_SOURCE_DIR="$dir/src" \
  MIRROR_SOURCE_REPO="stub:$dir/src" \
  MIRROR_DEST="-:$dir/dst" \
  MIRROR_SSH="$TMP/bin/ssh" \
  MIRROR_RESTIC="$TMP/bin-ok/restic" \
  "$SCRIPT" >"$out" 2>&1
rc=$?
set -e
[ "$rc" -eq 3 ] || fail "an unreachable source must exit 3, got $rc"
assert_contains "$out" "deadhost does not answer"
after=$(snapshot_fingerprint "$dir/dst")
[ "$before" = "$after" ] || fail "the refusal changed the destination"
checked=$((checked + 1))

if [ "$checked" -lt 6 ]; then
  fail "only $checked scenarios ran"
fi
echo "OK framearch-mirror: $checked scenarios"
