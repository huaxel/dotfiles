#!/usr/bin/env bash
# Exercise the backup/restore scripts against scratch fixtures only.
#
# The backup script refuses a destination unless the volume is exactly a mount
# point and the requested destination resolves inside that mount, so every
# scenario supplies synthetic native mount metadata (a fake `uname` plus
# `mount`/`findmnt`, and `diskutil` on the Darwin path) instead of touching a
# real volume. Every invocation also runs under `env -i`, so stray settings in
# the caller's environment cannot change what a scenario proves.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)

# The backup/restore scripts are rsync-driven and Scoop has no rsync manifest,
# so this host cannot exercise them. Skip loudly instead of faking a pass;
# macOS and Linux CI run the suite for real.
if ! command -v rsync >/dev/null 2>&1; then
  echo "  ⚠️  rsync unavailable — recovery script tests skipped"
  exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

ORIG_PATH=$PATH
BACKUP_DATE_FIXTURE=20260920-1200

assert_file() {
  if [ ! -f "$1" ]; then echo "expected file: $1" >&2; exit 1; fi
}
assert_absent() {
  if [ -e "$1" ]; then echo "expected absent: $1" >&2; exit 1; fi
}
assert_no_entries() {
  if [ -d "$1" ] && [ -n "$(ls -A "$1")" ]; then
    echo "expected an empty directory: $1" >&2
    ls -A "$1" >&2
    exit 1
  fi
}
assert_contains() {
  if ! grep -qF -- "$2" "$1"; then
    echo "expected '$2' in $1" >&2
    sed 's/^/    /' "$1" >&2
    exit 1
  fi
}

# snapshot_fingerprint <dir> — entry type, symlink target and content checksum of
# everything in a directory, so a refusal can be shown to leave an earlier
# snapshot exactly as it was.
snapshot_fingerprint() {
  (cd "$1" && find . -mindepth 1 -print | sort | while IFS= read -r entry; do
    if [ -L "$entry" ]; then
      printf 'link %s -> %s\n' "$entry" "$(readlink "$entry")"
    elif [ -d "$entry" ]; then
      printf 'dir  %s\n' "$entry"
    else
      printf 'file %s %s\n' "$entry" "$(cksum <"$entry")"
    fi
  done)
}

# Physical path, matching what the backup script resolves against mount metadata.
canon() { (cd "$1" && pwd -P); }

# write_mock <path> — executable script body on stdin.
write_mock() {
  mkdir -p "$(dirname "$1")"
  cat >"$1"
  chmod +x "$1"
}

# mock_platform <bin> <Darwin|Linux> <mount-table-file>
# Fake `uname` and the platform's mount listing tool replaying a synthetic table.
mock_platform() {
  local bin="$1" platform="$2" table="$3"
  mkdir -p "$bin"
  write_mock "$bin/uname" <<MOCK
#!/usr/bin/env bash
echo $platform
MOCK
  case "$platform" in
    Darwin)
      write_mock "$bin/mount" <<MOCK
#!/usr/bin/env bash
cat "$table"
MOCK
      ;;
    Linux)
      write_mock "$bin/findmnt" <<MOCK
#!/usr/bin/env bash
cat "$table"
MOCK
      ;;
    *)
      echo "unsupported mock platform: $platform" >&2
      exit 1
      ;;
  esac
}

# mock_diskutil <bin> <yes|no|fail>
# Records the device it was asked about so scenarios can prove encryption is
# checked on the matched mount device rather than on the volume path.
mock_diskutil() {
  local bin="$1" state="$2"
  mkdir -p "$bin"
  case "$state" in
    yes)
      write_mock "$bin/diskutil" <<MOCK
#!/usr/bin/env bash
printf '%s\n' "\$@" > "$bin/diskutil.device"
printf '   Encrypted:                 Yes\n   FileVault:                 Yes\n'
MOCK
      ;;
    no)
      write_mock "$bin/diskutil" <<MOCK
#!/usr/bin/env bash
printf '%s\n' "\$@" > "$bin/diskutil.device"
printf '   Encrypted:                 No\n   FileVault:                 No\n'
MOCK
      ;;
    fail)
      write_mock "$bin/diskutil" <<'MOCK'
#!/usr/bin/env bash
exit 1
MOCK
      ;;
    *)
      echo "unsupported mock diskutil state: $state" >&2
      exit 1
      ;;
  esac
}

# new_home <dir> — minimal HOME with the required Age key plus Pi sessions.
new_home() {
  mkdir -p "$1/.config/sops/age" "$1/dotfiles/pi/agent/sessions/project"
  printf 'AGE-SECRET-KEY-test\n' >"$1/.config/sops/age/keys.txt"
  printf 'session\n' >"$1/dotfiles/pi/agent/sessions/project/session.jsonl"
  printf 'oauth-secret\n' >"$1/dotfiles/pi/agent/auth.json"
}

# run_backup <home> <volume> <bin> [VAR=VAL ...]
run_backup() {
  local home="$1" volume="$2" bin="$3"
  shift 3
  env -i PATH="$bin:$ORIG_PATH" HOME="$home" BACKUP_VOLUME="$volume" \
    BACKUP_HOST=test BACKUP_DATE="$BACKUP_DATE_FIXTURE" \
    DOTFILES_DIR="$home/dotfiles" PI_CODING_AGENT_DIR="$home/dotfiles/pi/agent" \
    "$@" bash "$ROOT/scripts/backup-to-kingston.sh"
}

# run_restore <home> <volume>
run_restore() {
  env -i PATH="$ORIG_PATH" HOME="$1" BACKUP_VOLUME="$2" \
    DOTFILES_DIR="$1/dotfiles" PI_CODING_AGENT_DIR="$1/dotfiles/pi/agent" \
    bash "$ROOT/scripts/restore-from-kingston.sh"
}

# expect_refusal <label> <expected-message> <path-that-must-stay-absent> <home> <volume> <bin> [VAR=VAL ...]
# Requires a non-zero exit, that specific refusal message, and no destination.
expect_refusal() {
  local label="$1" expected="$2" absent="$3" home="$4" volume="$5" bin="$6"
  local out="$TMP/refusal.log"
  shift 6
  if run_backup "$home" "$volume" "$bin" "$@" >"$out" 2>&1; then
    echo "accepted a backup that the $label case must refuse" >&2
    sed 's/^/    /' "$out" >&2
    exit 1
  fi
  if ! grep -qF -- "$expected" "$out"; then
    echo "$label case failed without the expected refusal ('$expected')" >&2
    sed 's/^/    /' "$out" >&2
    exit 1
  fi
  assert_absent "$absent"
}

# ── Positive: complete backup and restore through a verified mount ──────
# A complete backup includes canonical Pi sessions, excludes credentials, and
# writes its marker only after all strict copies succeed. The volume path has
# spaces, the destination is the default one, and Darwin encryption is checked
# on the device the synthetic mount metadata reports.
SOURCE_HOME="$TMP/source-home"
VOLUME="$TMP/volume with spaces"
new_home "$SOURCE_HOME"
mkdir -p "$VOLUME"
VOLUME_CANON=$(canon "$VOLUME")
DARWIN_BIN="$TMP/darwin-bin"
DARWIN_TABLE="$TMP/darwin-mounts.txt"
printf '%s\n' \
  "/dev/mockdisk1s1 on $VOLUME_CANON (apfs, local, journaled, noowners)" \
  "/dev/mockdisk0s1 on / (apfs, sealed, local, read-only, journaled)" >"$DARWIN_TABLE"
mock_platform "$DARWIN_BIN" Darwin "$DARWIN_TABLE"
mock_diskutil "$DARWIN_BIN" yes

run_backup "$SOURCE_HOME" "$VOLUME" "$DARWIN_BIN" >/dev/null

BACKUP="$VOLUME/projects/backup-test-$BACKUP_DATE_FIXTURE"
assert_file "$BACKUP/.backup-complete"
assert_file "$BACKUP/pi-dotfiles/sessions/project/session.jsonl"
assert_absent "$BACKUP/pi-dotfiles/auth.json"
if [ "$(sed -n '2p' "$DARWIN_BIN/diskutil.device")" != "/dev/mockdisk1s1" ]; then
  echo "encryption was not checked on the matched mount device" >&2
  cat "$DARWIN_BIN/diskutil.device" >&2
  exit 1
fi

# Restore uses portable lexical timestamp selection and restores canonical Pi
# state into the configured target.
RESTORE_HOME="$TMP/restore-home"
mkdir -p "$RESTORE_HOME/dotfiles"
run_restore "$RESTORE_HOME" "$VOLUME" >/dev/null
assert_file "$RESTORE_HOME/.config/sops/age/keys.txt"
assert_file "$RESTORE_HOME/dotfiles/pi/agent/sessions/project/session.jsonl"

# A newer incomplete backup must be refused rather than silently restored.
mkdir -p "$VOLUME/projects/backup-otherhost-20990101-0101"
touch -t 209901010101 "$VOLUME/projects/backup-otherhost-20990101-0101"
if run_restore "$RESTORE_HOME" "$VOLUME" >/dev/null 2>&1; then
  echo "restore accepted an incomplete backup" >&2
  exit 1
fi

# ── Positive: escaped Linux mount metadata and an in-volume override ───
# findmnt escapes spaces in the raw format; the destination override stays
# inside the volume, and nothing is written to the default projects/ path.
LINUX_HOME="$TMP/linux-home"
LINUX_VOLUME="$TMP/linux volume"
LINUX_BIN="$TMP/linux-bin"
new_home "$LINUX_HOME"
mkdir -p "$LINUX_VOLUME"
LINUX_CANON=$(canon "$LINUX_VOLUME")
printf '%s\n' "/" "${LINUX_CANON// /\\x20}" >"$TMP/linux-mounts.txt"
mock_platform "$LINUX_BIN" Linux "$TMP/linux-mounts.txt"

LINUX_DEST="$LINUX_VOLUME/verified override/backup-$BACKUP_DATE_FIXTURE"
run_backup "$LINUX_HOME" "$LINUX_VOLUME" "$LINUX_BIN" BACKUP_DEST="$LINUX_DEST" >/dev/null
assert_file "$LINUX_DEST/.backup-complete"
assert_file "$LINUX_DEST/keys/keys.txt"
assert_absent "$LINUX_VOLUME/projects"

# ── Positive: preflight validates the destination without writing ───────
PREFLIGHT_HOME="$TMP/preflight-home"
PREFLIGHT_VOLUME="$TMP/preflight volume"
PREFLIGHT_BIN="$TMP/preflight-bin"
new_home "$PREFLIGHT_HOME"
mkdir -p "$PREFLIGHT_VOLUME"
PREFLIGHT_CANON=$(canon "$PREFLIGHT_VOLUME")
printf '%s\n' \
  "/dev/mockdisk2s1 on $PREFLIGHT_CANON (apfs, local, journaled)" \
  "/dev/mockdisk0s1 on / (apfs, sealed, local, read-only, journaled)" >"$TMP/preflight-mounts.txt"
mock_platform "$PREFLIGHT_BIN" Darwin "$TMP/preflight-mounts.txt"
mock_diskutil "$PREFLIGHT_BIN" yes

run_backup "$PREFLIGHT_HOME" "$PREFLIGHT_VOLUME" "$PREFLIGHT_BIN" \
  BACKUP_PREFLIGHT_ONLY=1 >"$TMP/preflight.log"
assert_contains "$TMP/preflight.log" "Backup preflight passed"
assert_no_entries "$PREFLIGHT_VOLUME"

# ── Refusals: an existing destination is never reopened ────────────────
# Every run needs a new snapshot directory, so a same-name retry stops with a
# request for a fresh name instead of writing into a directory that may already
# hold an earlier snapshot or a child that redirects the sensitive copies. Both
# paths refuse, and the earlier snapshot stays byte-identical.
EXIST_HOME="$TMP/exist-home"
EXIST_VOLUME="$TMP/exist/volume"
EXIST_BIN="$TMP/exist-bin"
EXIST_SNAPSHOT="$EXIST_VOLUME/projects/backup-test-$BACKUP_DATE_FIXTURE"
EXIST_ELSEWHERE="$TMP/exist-elsewhere"
new_home "$EXIST_HOME"
mkdir -p "$EXIST_SNAPSHOT/keys" "$EXIST_ELSEWHERE"
printf 'format=1\ncompleted_at=2026-09-19T00:00:00Z\n' >"$EXIST_SNAPSHOT/.backup-complete"
printf 'AGE-SECRET-KEY-earlier\n' >"$EXIST_SNAPSHOT/keys/keys.txt"
ln -s "$EXIST_ELSEWHERE" "$EXIST_SNAPSHOT/ssh"
printf '%s\n' \
  "/dev/mockexist on $(canon "$EXIST_VOLUME") (apfs, local, journaled)" \
  "/dev/mockdisk0s1 on / (apfs, sealed, local, read-only, journaled)" >"$TMP/exist-mounts.txt"
mock_platform "$EXIST_BIN" Darwin "$TMP/exist-mounts.txt"
mock_diskutil "$EXIST_BIN" yes
EXIST_BEFORE=$(snapshot_fingerprint "$EXIST_SNAPSHOT")

expect_refusal "existing snapshot (preflight)" "reuse an existing backup destination" \
  "$EXIST_SNAPSHOT/pi-dotfiles" "$EXIST_HOME" "$EXIST_VOLUME" "$EXIST_BIN" BACKUP_PREFLIGHT_ONLY=1
assert_contains "$TMP/refusal.log" "Choose a fresh backup name"
expect_refusal "existing snapshot (copy)" "reuse an existing backup destination" \
  "$EXIST_SNAPSHOT/pi-dotfiles" "$EXIST_HOME" "$EXIST_VOLUME" "$EXIST_BIN"
assert_contains "$TMP/refusal.log" "Choose a fresh backup name"

if [ "$(snapshot_fingerprint "$EXIST_SNAPSHOT")" != "$EXIST_BEFORE" ]; then
  echo "a refused run modified an existing snapshot" >&2
  printf '%s\n' "$EXIST_BEFORE" >&2
  snapshot_fingerprint "$EXIST_SNAPSHOT" >&2
  exit 1
fi
assert_no_entries "$EXIST_ELSEWHERE"

# An empty directory already carrying the name is refused on the same rule, so
# nothing is inherited from a directory this run did not create.
mkdir "$EXIST_VOLUME/projects/backup-empty-$BACKUP_DATE_FIXTURE"
expect_refusal "pre-created empty destination" "reuse an existing backup destination" \
  "$EXIST_VOLUME/projects/backup-empty-$BACKUP_DATE_FIXTURE/keys" \
  "$EXIST_HOME" "$EXIST_VOLUME" "$EXIST_BIN" \
  BACKUP_DEST="$EXIST_VOLUME/projects/backup-empty-$BACKUP_DATE_FIXTURE"

# A destination that is a symlink to an earlier snapshot resolves inside the
# volume, so only the freshness rule stops it from redirecting the copies.
ln -s "$EXIST_SNAPSHOT" "$EXIST_VOLUME/projects/backup-test-20260920-1201"
expect_refusal "destination symlinked to an earlier snapshot" "reuse an existing backup destination" \
  "$EXIST_SNAPSHOT/pi-dotfiles" "$EXIST_HOME" "$EXIST_VOLUME" "$EXIST_BIN" \
  BACKUP_DEST="$EXIST_VOLUME/projects/backup-test-20260920-1201"
if [ "$(snapshot_fingerprint "$EXIST_SNAPSHOT")" != "$EXIST_BEFORE" ]; then
  echo "a symlinked destination changed an earlier snapshot" >&2
  exit 1
fi

# The volume itself is not a backup directory, and a leaf that would normalize
# away is refused rather than compared against a different directory.
expect_refusal "volume root as destination" "volume itself as a backup destination" \
  "$EXIST_VOLUME/keys" "$EXIST_HOME" "$EXIST_VOLUME" "$EXIST_BIN" BACKUP_DEST="$EXIST_VOLUME"
expect_refusal "dot-component destination" "containing a '.' component" \
  "$EXIST_VOLUME/projects/backup-dot" "$EXIST_HOME" "$EXIST_VOLUME" "$EXIST_BIN" \
  BACKUP_DEST="$EXIST_VOLUME/projects/./backup-dot"
expect_refusal "trailing dot destination" "containing a '.' component" \
  "$EXIST_VOLUME/projects/backup-dot2" "$EXIST_HOME" "$EXIST_VOLUME" "$EXIST_BIN" \
  BACKUP_DEST="$EXIST_VOLUME/projects/backup-dot2/."
assert_absent "$EXIST_VOLUME/projects/backup-dot"
assert_absent "$EXIST_VOLUME/projects/backup-dot2"

# A doubled separator is refused too: the exclusive leaf must be the directory
# that was validated, not a differently-normalized spelling of it.
expect_refusal "doubled-separator destination" "doubled path separator" \
  "$EXIST_VOLUME/projects/backup-slash" "$EXIST_HOME" "$EXIST_VOLUME" "$EXIST_BIN" \
  BACKUP_DEST="$EXIST_VOLUME/projects//backup-slash"
assert_absent "$EXIST_VOLUME/projects/backup-slash"

# ── Positive: explicit override for an unverified volume ────────────────
# The operator can accept the encryption risk for one run, and the run warns.
OVERRIDE_HOME="$TMP/override-home"
OVERRIDE_VOLUME="$TMP/override volume"
OVERRIDE_BIN="$TMP/override-bin"
new_home "$OVERRIDE_HOME"
mkdir -p "$OVERRIDE_VOLUME"
OVERRIDE_CANON=$(canon "$OVERRIDE_VOLUME")
printf '%s\n' \
  "/dev/mockdisk3s1 on $OVERRIDE_CANON (apfs, local, journaled)" \
  "/dev/mockdisk0s1 on / (apfs, sealed, local, read-only, journaled)" >"$TMP/override-mounts.txt"
mock_platform "$OVERRIDE_BIN" Darwin "$TMP/override-mounts.txt"
mock_diskutil "$OVERRIDE_BIN" no

run_backup "$OVERRIDE_HOME" "$OVERRIDE_VOLUME" "$OVERRIDE_BIN" \
  ALLOW_UNENCRYPTED_BACKUP=1 >"$TMP/override.log"
assert_contains "$TMP/override.log" "explicitly approved"
assert_file "$OVERRIDE_VOLUME/projects/backup-test-$BACKUP_DATE_FIXTURE/.backup-complete"

# ── Refusals: the volume is a directory on another mount ────────────────
# Preflight and copy paths must both refuse, and neither may write.
PLAIN_HOME="$TMP/plain-home"
PLAIN_PARENT="$TMP/plain-parent"
PLAIN_VOLUME="$PLAIN_PARENT/volume"
PLAIN_BIN="$TMP/plain-bin"
new_home "$PLAIN_HOME"
mkdir -p "$PLAIN_VOLUME"
printf '%s\n' \
  "/dev/mockparent on $(canon "$PLAIN_PARENT") (apfs, local, journaled)" \
  "/dev/mockdisk0s1 on / (apfs, sealed, local, read-only, journaled)" >"$TMP/plain-mounts.txt"
mock_platform "$PLAIN_BIN" Darwin "$TMP/plain-mounts.txt"
mock_diskutil "$PLAIN_BIN" yes

expect_refusal "unmounted directory (preflight)" "it is not a mount point" \
  "$PLAIN_VOLUME/projects/backup-test-$BACKUP_DATE_FIXTURE" \
  "$PLAIN_HOME" "$PLAIN_VOLUME" "$PLAIN_BIN" BACKUP_PREFLIGHT_ONLY=1
expect_refusal "unmounted directory (copy)" "it is not a mount point" \
  "$PLAIN_VOLUME/projects/backup-test-$BACKUP_DATE_FIXTURE" \
  "$PLAIN_HOME" "$PLAIN_VOLUME" "$PLAIN_BIN"
assert_no_entries "$PLAIN_VOLUME"

# The encryption override must not weaken the mount-identity check.
expect_refusal "approved unencrypted volume still off-mount" "it is not a mount point" \
  "$PLAIN_VOLUME/projects/backup-test-$BACKUP_DATE_FIXTURE" \
  "$PLAIN_HOME" "$PLAIN_VOLUME" "$PLAIN_BIN" ALLOW_UNENCRYPTED_BACKUP=1
assert_no_entries "$PLAIN_VOLUME"

# ── Refusals: destination outside the mounted volume ────────────────────
OUTSIDE_HOME="$TMP/outside-home"
OUTSIDE_VOLUME="$TMP/outside/volume"
OUTSIDE_DEST="$TMP/outside/elsewhere/backup"
OUTSIDE_BIN="$TMP/outside-bin"
new_home "$OUTSIDE_HOME"
mkdir -p "$OUTSIDE_VOLUME"
printf '%s\n' \
  "/dev/mockoutside on $(canon "$OUTSIDE_VOLUME") (apfs, local, journaled)" \
  "/dev/mockdisk0s1 on / (apfs, sealed, local, read-only, journaled)" >"$TMP/outside-mounts.txt"
mock_platform "$OUTSIDE_BIN" Darwin "$TMP/outside-mounts.txt"
mock_diskutil "$OUTSIDE_BIN" yes

expect_refusal "destination outside the volume" "outside the backup volume" \
  "$OUTSIDE_DEST" "$OUTSIDE_HOME" "$OUTSIDE_VOLUME" "$OUTSIDE_BIN" BACKUP_DEST="$OUTSIDE_DEST"
assert_no_entries "$OUTSIDE_VOLUME"

# A sibling with a matching prefix is still outside the volume boundary.
SIBLING_HOME="$TMP/sibling-home"
SIBLING_PARENT="$TMP/sibling"
SIBLING_VOLUME="$SIBLING_PARENT/volume"
SIBLING_DEST="$SIBLING_PARENT/volume-other/backup"
SIBLING_BIN="$TMP/sibling-bin"
new_home "$SIBLING_HOME"
mkdir -p "$SIBLING_VOLUME"
printf '%s\n' \
  "/dev/mocksibling on $(canon "$SIBLING_VOLUME") (apfs, local, journaled)" \
  "/dev/mockdisk0s1 on / (apfs, sealed, local, read-only, journaled)" >"$TMP/sibling-mounts.txt"
mock_platform "$SIBLING_BIN" Darwin "$TMP/sibling-mounts.txt"
mock_diskutil "$SIBLING_BIN" yes

expect_refusal "sibling-prefix destination" "outside the backup volume" \
  "$SIBLING_DEST" "$SIBLING_HOME" "$SIBLING_VOLUME" "$SIBLING_BIN" BACKUP_DEST="$SIBLING_DEST"
assert_no_entries "$SIBLING_VOLUME"

# ── Refusals: symlinked component escaping the volume ───────────────────
ESCAPE_HOME="$TMP/escape-home"
ESCAPE_VOLUME="$TMP/escape/volume"
ESCAPE_OUTSIDE="$TMP/escape-outside"
ESCAPE_DEST="$ESCAPE_VOLUME/shortcut/backup"
ESCAPE_BIN="$TMP/escape-bin"
new_home "$ESCAPE_HOME"
mkdir -p "$ESCAPE_VOLUME" "$ESCAPE_OUTSIDE"
ln -s "$ESCAPE_OUTSIDE" "$ESCAPE_VOLUME/shortcut"
printf '%s\n' \
  "/dev/mockescape on $(canon "$ESCAPE_VOLUME") (apfs, local, journaled)" \
  "/dev/mockdisk0s1 on / (apfs, sealed, local, read-only, journaled)" >"$TMP/escape-mounts.txt"
mock_platform "$ESCAPE_BIN" Darwin "$TMP/escape-mounts.txt"
mock_diskutil "$ESCAPE_BIN" yes

expect_refusal "symlink escape" "outside the backup volume" \
  "$ESCAPE_OUTSIDE/backup" "$ESCAPE_HOME" "$ESCAPE_VOLUME" "$ESCAPE_BIN" BACKUP_DEST="$ESCAPE_DEST"
assert_absent "$ESCAPE_VOLUME/projects"

# ── Refusals: existing destination component that is not a directory ────
NOTDIR_HOME="$TMP/notdir-home"
NOTDIR_VOLUME="$TMP/notdir/volume"
NOTDIR_DEST="$NOTDIR_VOLUME/notes/backup"
NOTDIR_BIN="$TMP/notdir-bin"
new_home "$NOTDIR_HOME"
mkdir -p "$NOTDIR_VOLUME"
printf 'notes\n' >"$NOTDIR_VOLUME/notes"
printf '%s\n' \
  "/dev/mocknotdir on $(canon "$NOTDIR_VOLUME") (apfs, local, journaled)" \
  "/dev/mockdisk0s1 on / (apfs, sealed, local, read-only, journaled)" >"$TMP/notdir-mounts.txt"
mock_platform "$NOTDIR_BIN" Darwin "$TMP/notdir-mounts.txt"
mock_diskutil "$NOTDIR_BIN" yes

expect_refusal "file in the destination path" "is not a directory" \
  "$NOTDIR_DEST" "$NOTDIR_HOME" "$NOTDIR_VOLUME" "$NOTDIR_BIN" BACKUP_DEST="$NOTDIR_DEST"

# ── Refusals: mount probe failure and ambiguity ────────────────────────
PROBE_HOME="$TMP/probe-home"
PROBE_VOLUME="$TMP/probe/volume"
PROBE_BIN="$TMP/probe-bin"
new_home "$PROBE_HOME"
mkdir -p "$PROBE_VOLUME"
PROBE_CANON=$(canon "$PROBE_VOLUME")
# Darwin probe failing outright.
mock_platform "$PROBE_BIN" Darwin "$TMP/probe-mounts.txt"
write_mock "$PROBE_BIN/mount" <<'MOCK'
#!/usr/bin/env bash
exit 1
MOCK
mock_diskutil "$PROBE_BIN" yes
expect_refusal "unreadable mount probe" "Cannot read mount metadata" \
  "$PROBE_VOLUME/projects/backup-test-$BACKUP_DATE_FIXTURE" \
  "$PROBE_HOME" "$PROBE_VOLUME" "$PROBE_BIN"

# Linux probe failing outright.
PROBE_LINUX_BIN="$TMP/probe-linux-bin"
mock_platform "$PROBE_LINUX_BIN" Linux "$TMP/probe-mounts.txt"
write_mock "$PROBE_LINUX_BIN/findmnt" <<'MOCK'
#!/usr/bin/env bash
exit 1
MOCK
expect_refusal "unreadable Linux mount probe" "Cannot read mount metadata" \
  "$PROBE_VOLUME/projects/backup-test-$BACKUP_DATE_FIXTURE" \
  "$PROBE_HOME" "$PROBE_VOLUME" "$PROBE_LINUX_BIN"

# The same path reported by two different devices is ambiguous.
AMBIGUOUS_BIN="$TMP/ambiguous-bin"
printf '%s\n' \
  "/dev/mockfirst on $PROBE_CANON (apfs, local, journaled)" \
  "/dev/mocksecond on $PROBE_CANON (apfs, local, journaled)" \
  "/dev/mockdisk0s1 on / (apfs, sealed, local, read-only, journaled)" >"$TMP/ambiguous-mounts.txt"
mock_platform "$AMBIGUOUS_BIN" Darwin "$TMP/ambiguous-mounts.txt"
mock_diskutil "$AMBIGUOUS_BIN" yes
expect_refusal "ambiguous mount metadata" "mount metadata describes that path more than once" \
  "$PROBE_VOLUME/projects/backup-test-$BACKUP_DATE_FIXTURE" \
  "$PROBE_HOME" "$PROBE_VOLUME" "$AMBIGUOUS_BIN"
assert_no_entries "$PROBE_VOLUME"

# ── Refusals: Linux mount metadata that cannot be read unambiguously ────
# findmnt escapes a tab as \x09 (or \011) because a tab would split its own
# records. Decoding it into this script's record delimiter would truncate the
# path into the verified volume and accept a destination that was never
# described, so an undecodable escape fails the run closed.
LINUX_PROBE_HOME="$TMP/linux-probe-home"
LINUX_PROBE_VOLUME="$TMP/linux-probe/volume"
new_home "$LINUX_PROBE_HOME"
mkdir -p "$LINUX_PROBE_VOLUME/inner"
LINUX_PROBE_CANON=$(canon "$LINUX_PROBE_VOLUME")

LINUX_TAB_BIN="$TMP/linux-tab-bin"
printf '%s\n' "/" "${LINUX_PROBE_CANON}\\x09tail" >"$TMP/linux-tab-mounts.txt"
mock_platform "$LINUX_TAB_BIN" Linux "$TMP/linux-tab-mounts.txt"
expect_refusal "tab escape in a Linux mount target" "Cannot read mount metadata" \
  "$LINUX_PROBE_VOLUME/projects" "$LINUX_PROBE_HOME" "$LINUX_PROBE_VOLUME" "$LINUX_TAB_BIN"

LINUX_OCTAL_BIN="$TMP/linux-octal-bin"
printf '%s\n' "/" "${LINUX_PROBE_CANON}\\011tail" >"$TMP/linux-octal-mounts.txt"
mock_platform "$LINUX_OCTAL_BIN" Linux "$TMP/linux-octal-mounts.txt"
expect_refusal "octal tab escape in a Linux mount target" "Cannot read mount metadata" \
  "$LINUX_PROBE_VOLUME/projects" "$LINUX_PROBE_HOME" "$LINUX_PROBE_VOLUME" "$LINUX_OCTAL_BIN"

# A listing whose last record is not newline-terminated is truncated. Here the
# dropped record is the mount nested inside the destination, which a line-driven
# reader would silently skip and then copy across.
LINUX_TRUNC_BIN="$TMP/linux-trunc-bin"
printf '%s\n%s\n%s' "/" "$LINUX_PROBE_CANON" "$LINUX_PROBE_CANON/inner" \
  >"$TMP/linux-trunc-mounts.txt"
mock_platform "$LINUX_TRUNC_BIN" Linux "$TMP/linux-trunc-mounts.txt"
expect_refusal "truncated Linux listing hiding a nested mount" "Cannot read mount metadata" \
  "$LINUX_PROBE_VOLUME/inner/backup" "$LINUX_PROBE_HOME" "$LINUX_PROBE_VOLUME" "$LINUX_TRUNC_BIN" \
  BACKUP_DEST="$LINUX_PROBE_VOLUME/inner/backup"
assert_no_entries "$LINUX_PROBE_VOLUME/inner"
assert_absent "$LINUX_PROBE_VOLUME/projects"

# ── Refusal: destination crosses a nested mount inside the volume ───────
NESTED_HOME="$TMP/nested-home"
NESTED_VOLUME="$TMP/nested/volume"
NESTED_INNER="$NESTED_VOLUME/inner"
NESTED_DEST="$NESTED_INNER/backup"
NESTED_BIN="$TMP/nested-bin"
new_home "$NESTED_HOME"
mkdir -p "$NESTED_INNER"
printf '%s\n' \
  "/dev/mocknested on $(canon "$NESTED_VOLUME") (apfs, local, journaled)" \
  "/dev/mockinner on $(canon "$NESTED_INNER") (apfs, local, journaled)" \
  "/dev/mockdisk0s1 on / (apfs, sealed, local, read-only, journaled)" >"$TMP/nested-mounts.txt"
mock_platform "$NESTED_BIN" Darwin "$TMP/nested-mounts.txt"
mock_diskutil "$NESTED_BIN" yes

expect_refusal "nested mount" "nested mount point" \
  "$NESTED_DEST" "$NESTED_HOME" "$NESTED_VOLUME" "$NESTED_BIN" BACKUP_DEST="$NESTED_DEST"
assert_no_entries "$NESTED_INNER"

# ── Positive: a nested mount off the destination's own branch ───────────
# Only a mount at or above the destination can capture the copies. A mount on a
# sibling branch of the volume is not on that path, so it must not refuse a run
# that never writes below it.
SIBMOUNT_HOME="$TMP/sibmount-home"
SIBMOUNT_VOLUME="$TMP/sibmount/volume"
SIBMOUNT_OTHER="$SIBMOUNT_VOLUME/other"
SIBMOUNT_BIN="$TMP/sibmount-bin"
new_home "$SIBMOUNT_HOME"
mkdir -p "$SIBMOUNT_OTHER"
printf '%s\n' \
  "/dev/mocksibvolume on $(canon "$SIBMOUNT_VOLUME") (apfs, local, journaled)" \
  "/dev/mocksibother on $(canon "$SIBMOUNT_OTHER") (apfs, local, journaled)" \
  "/dev/mockdisk0s1 on / (apfs, sealed, local, read-only, journaled)" >"$TMP/sibmount-mounts.txt"
mock_platform "$SIBMOUNT_BIN" Darwin "$TMP/sibmount-mounts.txt"
mock_diskutil "$SIBMOUNT_BIN" yes

run_backup "$SIBMOUNT_HOME" "$SIBMOUNT_VOLUME" "$SIBMOUNT_BIN" >"$TMP/sibmount.log"
assert_contains "$TMP/sibmount.log" "Backup complete and verified"
assert_file "$SIBMOUNT_VOLUME/projects/backup-test-$BACKUP_DATE_FIXTURE/.backup-complete"
assert_no_entries "$SIBMOUNT_OTHER"

# ── Positive: a volume mounted under a separate parent mount ───────────
# Every mount has an ancestor mount, so a volume lying inside one is normal: only
# mounts nested *inside* the selected volume can capture the copies.
PARENT_HOME="$TMP/parent-home"
PARENT_MOUNT="$TMP/parent mount"
PARENT_VOLUME="$PARENT_MOUNT/volume"
PARENT_BIN="$TMP/parent-bin"
new_home "$PARENT_HOME"
mkdir -p "$PARENT_VOLUME"
printf '%s\n' \
  "/dev/mockouter on $(canon "$PARENT_MOUNT") (apfs, local, journaled)" \
  "/dev/mockvolume on $(canon "$PARENT_VOLUME") (apfs, local, journaled)" \
  "/dev/mockdisk0s1 on / (apfs, sealed, local, read-only, journaled)" >"$TMP/parent-mounts.txt"
mock_platform "$PARENT_BIN" Darwin "$TMP/parent-mounts.txt"
mock_diskutil "$PARENT_BIN" yes

run_backup "$PARENT_HOME" "$PARENT_VOLUME" "$PARENT_BIN" >"$TMP/parent.log"
assert_contains "$TMP/parent.log" "Backup complete and verified"
assert_file "$PARENT_VOLUME/projects/backup-test-$BACKUP_DATE_FIXTURE/.backup-complete"
assert_absent "$PARENT_MOUNT/projects"

# ── Refusals: unverified Darwin encryption ─────────────────────────────
# An unencrypted report and an unusable probe are both refused before any
# private key is copied.
ENCRYPT_HOME="$TMP/encrypt-home"
ENCRYPT_VOLUME="$TMP/encrypt volume"
ENCRYPT_BIN="$TMP/encrypt-bin"
ENCRYPT_FAIL_BIN="$TMP/encrypt-fail-bin"
new_home "$ENCRYPT_HOME"
mkdir -p "$ENCRYPT_VOLUME"
printf '%s\n' \
  "/dev/mockdisk4s1 on $(canon "$ENCRYPT_VOLUME") (apfs, local, journaled)" \
  "/dev/mockdisk0s1 on / (apfs, sealed, local, read-only, journaled)" >"$TMP/encrypt-mounts.txt"
mock_platform "$ENCRYPT_BIN" Darwin "$TMP/encrypt-mounts.txt"
mock_diskutil "$ENCRYPT_BIN" no
mock_platform "$ENCRYPT_FAIL_BIN" Darwin "$TMP/encrypt-mounts.txt"
mock_diskutil "$ENCRYPT_FAIL_BIN" fail

expect_refusal "unencrypted destination" "unencrypted or unverified volume" \
  "$ENCRYPT_VOLUME/projects" "$ENCRYPT_HOME" "$ENCRYPT_VOLUME" "$ENCRYPT_BIN"
expect_refusal "unknown encryption state" "unencrypted or unverified volume" \
  "$ENCRYPT_VOLUME/projects" "$ENCRYPT_HOME" "$ENCRYPT_VOLUME" "$ENCRYPT_FAIL_BIN"

# A tool that prints a positive-looking answer and then fails to report success
# has verified nothing, and a report that says both Yes and No is not
# unequivocal. Both are refused without the override.
ENCRYPT_LIAR_BIN="$TMP/encrypt-liar-bin"
mock_platform "$ENCRYPT_LIAR_BIN" Darwin "$TMP/encrypt-mounts.txt"
write_mock "$ENCRYPT_LIAR_BIN/diskutil" <<'MOCK'
#!/usr/bin/env bash
printf '   Encrypted:                 Yes\n   FileVault:                 Yes\n'
exit 1
MOCK
expect_refusal "positive answer from a failing diskutil" "unencrypted or unverified volume" \
  "$ENCRYPT_VOLUME/projects" "$ENCRYPT_HOME" "$ENCRYPT_VOLUME" "$ENCRYPT_LIAR_BIN"

ENCRYPT_MIXED_BIN="$TMP/encrypt-mixed-bin"
mock_platform "$ENCRYPT_MIXED_BIN" Darwin "$TMP/encrypt-mounts.txt"
write_mock "$ENCRYPT_MIXED_BIN/diskutil" <<'MOCK'
#!/usr/bin/env bash
printf '   Encrypted:                 Yes\n   FileVault:                 No\n'
MOCK
expect_refusal "self-contradictory encryption report" "unencrypted or unverified volume" \
  "$ENCRYPT_VOLUME/projects" "$ENCRYPT_HOME" "$ENCRYPT_VOLUME" "$ENCRYPT_MIXED_BIN"

# Only an exact Encrypted/FileVault field label counts. A longer label that ends
# in one of those words, or a differently named field, describes no state this
# script verifies, so a positive-looking report made of them proves nothing.
ENCRYPT_NONFIELD_BIN="$TMP/encrypt-nonfield-bin"
mock_platform "$ENCRYPT_NONFIELD_BIN" Darwin "$TMP/encrypt-mounts.txt"
write_mock "$ENCRYPT_NONFIELD_BIN/diskutil" <<'MOCK'
#!/usr/bin/env bash
printf '   Not Encrypted:             Yes\n   FileVault Status:          Yes\n'
MOCK
expect_refusal "positive-looking non-field encryption lines" "unencrypted or unverified volume" \
  "$ENCRYPT_VOLUME/projects" "$ENCRYPT_HOME" "$ENCRYPT_VOLUME" "$ENCRYPT_NONFIELD_BIN"

# A recognized field carrying a value other than the exact states is ambiguous,
# so it cannot stand in for a verified one.
ENCRYPT_AMBIGUOUS_BIN="$TMP/encrypt-ambiguous-bin"
mock_platform "$ENCRYPT_AMBIGUOUS_BIN" Darwin "$TMP/encrypt-mounts.txt"
write_mock "$ENCRYPT_AMBIGUOUS_BIN/diskutil" <<'MOCK'
#!/usr/bin/env bash
printf '   Encrypted:                 Yes (probably)\n'
MOCK
expect_refusal "ambiguous encryption value" "unencrypted or unverified volume" \
  "$ENCRYPT_VOLUME/projects" "$ENCRYPT_HOME" "$ENCRYPT_VOLUME" "$ENCRYPT_AMBIGUOUS_BIN"

# diskutil reports the FileVault lock status in parentheses; that documented form
# is still an exact Yes and verifies the volume.
ENCRYPT_LOCKED_BIN="$TMP/encrypt-locked-bin"
mock_platform "$ENCRYPT_LOCKED_BIN" Darwin "$TMP/encrypt-mounts.txt"
write_mock "$ENCRYPT_LOCKED_BIN/diskutil" <<'MOCK'
#!/usr/bin/env bash
printf '   FileVault:                 Yes (Unlocked)\n'
MOCK
run_backup "$ENCRYPT_HOME" "$ENCRYPT_VOLUME" "$ENCRYPT_LOCKED_BIN" \
  BACKUP_PREFLIGHT_ONLY=1 >"$TMP/encrypt-locked.log"
assert_contains "$TMP/encrypt-locked.log" "encryption verified"

# The platform is read once, so a `uname` that answers Darwin for the mount
# listing and something else afterwards cannot skip the encryption check.
ENCRYPT_UNAME_BIN="$TMP/encrypt-uname-bin"
mock_platform "$ENCRYPT_UNAME_BIN" Darwin "$TMP/encrypt-mounts.txt"
mock_diskutil "$ENCRYPT_UNAME_BIN" no
write_mock "$ENCRYPT_UNAME_BIN/uname" <<MOCK
#!/usr/bin/env bash
calls=0
if [ -f "$ENCRYPT_UNAME_BIN/uname.calls" ]; then
  calls=\$(cat "$ENCRYPT_UNAME_BIN/uname.calls")
fi
calls=\$((calls + 1))
printf '%s\n' "\$calls" >"$ENCRYPT_UNAME_BIN/uname.calls"
if [ "\$calls" -eq 1 ]; then echo Darwin; else echo Linux; fi
MOCK
expect_refusal "platform answer changing after the mount listing" "unencrypted or unverified volume" \
  "$ENCRYPT_VOLUME/projects" "$ENCRYPT_HOME" "$ENCRYPT_VOLUME" "$ENCRYPT_UNAME_BIN"
assert_no_entries "$ENCRYPT_VOLUME"

# ── Restore-side refusals ──────────────────────────────────────────────
# A forged/stale completion marker without the required recovery key is refused.
MISSING_KEY_VOLUME="$TMP/missing-key-volume"
mkdir -p "$MISSING_KEY_VOLUME/projects/backup-test-20260920-1355"
touch "$MISSING_KEY_VOLUME/projects/backup-test-20260920-1355/.backup-complete"
if run_restore "$RESTORE_HOME" "$MISSING_KEY_VOLUME" >/dev/null 2>&1; then
  echo "restore accepted a marked backup without its Age key" >&2
  exit 1
fi

# Copy failure leaves no completion marker and exits non-zero.
FAIL_HOME="$TMP/fail-home"
FAIL_VOLUME="$TMP/fail-volume"
MOCK_BIN="$TMP/mock-bin"
new_home "$FAIL_HOME"
mkdir -p "$FAIL_HOME/.ssh" "$FAIL_VOLUME" "$MOCK_BIN"
printf 'key\n' >"$FAIL_HOME/.ssh/id_test"
printf '%s\n' \
  "/dev/mockfail on $(canon "$FAIL_VOLUME") (apfs, local, journaled)" \
  "/dev/mockdisk0s1 on / (apfs, sealed, local, read-only, journaled)" >"$TMP/fail-mounts.txt"
mock_platform "$MOCK_BIN" Darwin "$TMP/fail-mounts.txt"
mock_diskutil "$MOCK_BIN" yes
write_mock "$MOCK_BIN/rsync" <<'MOCK'
#!/usr/bin/env bash
exit 12
MOCK
if run_backup "$FAIL_HOME" "$FAIL_VOLUME" "$MOCK_BIN" >/dev/null 2>&1; then
  echo "backup reported success after rsync failure" >&2
  exit 1
fi
assert_absent "$FAIL_VOLUME/projects/backup-test-$BACKUP_DATE_FIXTURE/.backup-complete"

# Restore copy failures also produce a non-zero result instead of false success.
RESTORE_FAIL_VOLUME="$TMP/restore-fail-volume"
RESTORE_FAIL_HOME="$TMP/restore-fail-home"
RESTORE_FAIL_BIN="$TMP/restore-fail-bin"
RESTORE_FAIL_BACKUP="$RESTORE_FAIL_VOLUME/projects/backup-test-20260920-1500"
mkdir -p "$RESTORE_FAIL_BACKUP/keys" "$RESTORE_FAIL_BACKUP/pi-dotfiles/sessions" \
  "$RESTORE_FAIL_HOME" "$RESTORE_FAIL_BIN"
printf 'format=1\n' >"$RESTORE_FAIL_BACKUP/.backup-complete"
printf 'AGE-SECRET-KEY-test\n' >"$RESTORE_FAIL_BACKUP/keys/keys.txt"
printf 'session\n' >"$RESTORE_FAIL_BACKUP/pi-dotfiles/sessions/session.jsonl"
write_mock "$RESTORE_FAIL_BIN/rsync" <<'MOCK'
#!/usr/bin/env bash
exit 12
MOCK
if env -i PATH="$RESTORE_FAIL_BIN:$ORIG_PATH" HOME="$RESTORE_FAIL_HOME" \
  BACKUP_VOLUME="$RESTORE_FAIL_VOLUME" DOTFILES_DIR="$RESTORE_FAIL_HOME/dotfiles" \
  bash "$ROOT/scripts/restore-from-kingston.sh" >/dev/null 2>&1; then
  echo "restore reported success after rsync failure" >&2
  exit 1
fi

echo "recovery script tests passed"
