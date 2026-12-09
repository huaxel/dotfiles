#!/usr/bin/env bash
# Backup machine state to a removable volume before migration or recovery.
#
# Usage: ./scripts/backup-to-kingston.sh
# Test/alternate destination: BACKUP_VOLUME=/path/to/volume ./scripts/backup-to-kingston.sh
#
# A backup is restorable by default only when it contains .backup-complete.

set -euo pipefail
umask 077

VOL="${BACKUP_VOLUME:-/Volumes/KingstonPhotos}"
DATE="${BACKUP_DATE:-$(date +%Y%m%d-%H%M)}"
HOST="${BACKUP_HOST:-$(hostname -s 2>/dev/null || echo mac)}"
DOTFILES_DIR="${DOTFILES_DIR:-$HOME/dotfiles}"
PI_SOURCE="${PI_CODING_AGENT_DIR:-$DOTFILES_DIR/pi/agent}"
# Write under projects/ because the real volume root may be root-owned.
DEST="${BACKUP_DEST:-$VOL/projects/backup-$HOST-$DATE}"
FAILURES=0
WARNINGS=0

info() { echo "  $*"; }
ok() { echo "  ✅ $*"; }
warn() { echo "  ⚠️  $*"; WARNINGS=$((WARNINGS + 1)); }
fail() { echo "  ❌ $*"; FAILURES=$((FAILURES + 1)); }

# backup_tree <source> <relative destination> <label> [required|strict|volatile] [rsync args...]
# - required: a missing source or any copy error fails the backup
# - strict: an existing source must copy completely; a missing source is skipped
# - volatile: rsync 23/24 is accepted with a warning for live cache/state trees
backup_tree() {
  local src="$1" relative="$2" label="$3" policy="${4:-strict}"
  shift 4 || true
  if [ ! -d "$src" ]; then
    if [ "$policy" = "required" ]; then fail "Missing required source: $label ($src)"; fi
    return 0
  fi
  local target="$DEST/$relative" rc
  mkdir -p "$target"
  if rsync -a "$@" "$src"/ "$target"/; then
    ok "$label"
    return 0
  else
    rc=$?
  fi
  if [ "$policy" = "volatile" ] && { [ "$rc" -eq 23 ] || [ "$rc" -eq 24 ]; }; then
    warn "$label copied with live-file changes (rsync $rc)"
  else
    fail "$label failed (rsync $rc)"
  fi
  return 0
}

# backup_file <source> <relative destination file> <label> [required|strict]
backup_file() {
  local src="$1" relative="$2" label="$3" policy="${4:-strict}"
  if [ ! -f "$src" ]; then
    if [ "$policy" = "required" ]; then fail "Missing required source: $label ($src)"; fi
    return 0
  fi
  mkdir -p "$(dirname "$DEST/$relative")"
  if cp -p "$src" "$DEST/$relative"; then ok "$label"; else fail "$label failed"; fi
}

# ── Mount identity and destination containment ────────
# These checks run before preflight success and before any copy: the volume must
# be exactly a mount point, the destination must resolve inside that mount with
# no symlinked component escaping it and no other mount nested in between, and
# the final backup directory must not exist yet. Without them a mistyped or
# unmounted volume silently copies private keys onto another filesystem.
# Metadata comes from the platform's own mount tooling, and a missing,
# unparsable or ambiguous answer refuses the run instead of guessing.
# This does not protect against the volume being unplugged or replaced between
# these checks and the copies that follow.

MOUNT_POINTS=""
VOLUME_REAL=""
VOLUME_DEVICE=""
DEST_REAL=""
# Read once per run, before the mount listing, and reused for every later
# platform decision. Probing the platform twice would let a second answer that
# differs from the first (or a failing one) skip a check the first one enabled,
# such as the macOS encryption verification.
PLATFORM=""

# Undo the escaping platform mount tooling applies to unusual characters in
# paths. Tab and newline separate this script's records, so a path that needs
# either cannot be represented: decoding it would split one path into two. It is
# refused along with every other escape this script does not decode, so an odd
# path can never be mistaken for a verified one.
decode_mount_escape() {
  local decoded="$1"
  case "$decoded" in
    *'\t'* | *'\n'* | *'\x09'* | *'\011'* | *'\x0a'* | *'\012'*) return 1 ;;
  esac
  decoded=${decoded//\\x20/ }
  decoded=${decoded//\\040/ }
  decoded=${decoded//\\134/\\}
  case "$decoded" in
    *\\*) return 1 ;;
  esac
  printf '%s\n' "$decoded"
}

# Print one "<mount target>\t<device>" record. A value containing a tab or a
# newline would be truncated into a different path by the readers below, so it is
# refused instead.
emit_mount_record() {
  local target="$1" source="$2"
  case "$target" in
    *$'\t'* | *$'\n'*) return 1 ;;
  esac
  case "$source" in
    *$'\t'* | *$'\n'*) return 1 ;;
  esac
  printf '%s\t%s\n' "$target" "$source"
}

# Run a mount-listing command and print its output, refusing a failed run and a
# listing that does not end in a newline. Command substitution strips trailing
# newlines, so the trailing marker is what proves the final record was complete:
# a truncated record could otherwise hide a mount nested inside the destination.
complete_listing() {
  local raw rc
  raw=$(set +e; "$@" 2>/dev/null; printf 'x%s\n' "$?")
  case "$raw" in
    *$'\n'x[0-9]) ;;
    *) return 1 ;;
  esac
  rc=${raw##*$'\n'x}
  raw=${raw%$'\n'x[0-9]}
  if [ "$rc" != "0" ]; then return 1; fi
  printf '%s\n' "$raw"
}

# Print one record per mount using native metadata: `mount` on Darwin (paths are
# printed literally), `findmnt` on Linux (escaped, decoded above). The platform
# is the one captured in PLATFORM, so the listing and the later encryption check
# cannot disagree about which system this is. A platform without a supported
# source, unreadable metadata, a truncated listing, or a path that cannot be
# decoded unambiguously fails closed.
mount_table() {
  local line target source raw
  case "$PLATFORM" in
    Darwin)
      raw=$(complete_listing mount) || return 1
      while IFS= read -r line; do
        case "$line" in
          *" on "*) ;;
          *) continue ;;
        esac
        source=${line%% on *}
        target=${line#* on }
        target=${target% (*}
        [ -n "$target" ] || continue
        emit_mount_record "$target" "$source" || return 1
      done <<< "$raw"
      ;;
    Linux)
      raw=$(complete_listing findmnt --raw --noheadings --output TARGET) || return 1
      while IFS= read -r line; do
        [ -n "$line" ] || continue
        target=$(decode_mount_escape "$line") || return 1
        emit_mount_record "$target" "" || return 1
      done <<< "$raw"
      ;;
    *)
      return 1
      ;;
  esac
}

# The volume must be exactly a mount point, not merely a directory underneath
# one. Sets VOLUME_REAL and VOLUME_DEVICE, and fails when the volume is absent,
# not a mount point, or described ambiguously.
require_mount_point() {
  local real table target source canonical matches=0 ambiguous=0
  # Captured here, before any mount metadata is read, and never re-probed: an
  # unreadable answer stays empty, which mounts no supported table and later
  # matches no encryption branch, so neither check is skipped by a lucky second
  # probe.
  PLATFORM=$(uname -s 2>/dev/null) || PLATFORM=""
  if [ ! -d "$VOL" ]; then
    echo "  ❌ Backup volume not mounted at $VOL"
    return 1
  fi
  real=$(cd "$VOL" && pwd -P) || {
    echo "  ❌ Cannot resolve backup volume path: $VOL"
    return 1
  }
  if ! table=$(mount_table); then
    echo "  ❌ Cannot read mount metadata; refusing to treat $VOL as a verified mount point"
    return 1
  fi
  while IFS=$'\t' read -r target source; do
    [ -n "$target" ] || continue
    canonical="$target"
    if [ -d "$target" ]; then
      canonical=$(cd "$target" 2>/dev/null && pwd -P) || canonical="$target"
    fi
    MOUNT_POINTS="${MOUNT_POINTS}${canonical}
"
    if [ "$canonical" = "$real" ]; then
      matches=$((matches + 1))
      if [ -n "$source" ]; then
        if [ -n "$VOLUME_DEVICE" ] && [ "$VOLUME_DEVICE" != "$source" ]; then
          ambiguous=1
        fi
        VOLUME_DEVICE="$source"
      fi
    fi
  done <<< "$table"
  if [ "$matches" -eq 0 ]; then
    echo "  ❌ Refusing to back up to $VOL: it is not a mount point"
    echo "     Mount the encrypted destination volume instead of naming a directory that lives on another filesystem."
    return 1
  fi
  if [ "$matches" -gt 1 ] || [ "$ambiguous" = "1" ]; then
    echo "  ❌ Refusing to back up to $VOL: mount metadata describes that path more than once"
    return 1
  fi
  VOLUME_REAL="$real"
}

# The requested destination must resolve inside the volume's own mount, with no
# symlinked component escaping it and no other mount in between. Missing
# components are resolved from their nearest existing ancestor. Sets DEST_REAL
# to the verified physical path and fails closed on anything unexpected.
require_destination_inside_volume() {
  local dest="$1" probe ancestor point suffix=""
  if [ -z "$dest" ]; then
    echo "  ❌ Empty backup destination"
    return 1
  fi
  case "/$dest/" in
    */../*)
      echo "  ❌ Refusing a backup destination containing '..': $dest"
      return 1
      ;;
    */./*)
      echo "  ❌ Refusing a backup destination containing a '.' component: $dest"
      return 1
      ;;
  esac
  case "$dest" in
    *//*)
      echo "  ❌ Refusing a backup destination with a doubled path separator: $dest"
      return 1
      ;;
  esac
  while [ "${#dest}" -gt 1 ] && [ "${dest%/}" != "$dest" ]; do
    dest=${dest%/}
  done
  case "$dest" in
    /*) ;;
    *) dest="$PWD/$dest" ;;
  esac
  probe="$dest"
  while [ ! -e "$probe" ] && [ ! -L "$probe" ]; do
    case "$probe" in
      */*)
        suffix="/${probe##*/}$suffix"
        probe=${probe%/*}
        ;;
      *)
        suffix="/$probe$suffix"
        probe=""
        ;;
    esac
    [ -n "$probe" ] || probe=/
  done
  if [ ! -d "$probe" ]; then
    echo "  ❌ Refusing to write into $dest: $probe is not a directory"
    return 1
  fi
  ancestor=$(cd "$probe" && pwd -P) || {
    echo "  ❌ Cannot resolve destination ancestor: $probe"
    return 1
  }
  if [ -n "$suffix" ]; then
    DEST_REAL="${ancestor%/}$suffix"
  else
    DEST_REAL="$ancestor"
  fi
  if [ "$VOLUME_REAL" = "/" ]; then
    echo "  ❌ Refusing to use the filesystem root as a backup volume"
    return 1
  fi
  case "$DEST_REAL" in
    "$VOLUME_REAL" | "$VOLUME_REAL"/*) ;;
    *)
      echo "  ❌ Refusing to write outside the backup volume: $DEST_REAL"
      echo "     Volume boundary: $VOLUME_REAL"
      return 1
      ;;
  esac
  while IFS= read -r point; do
    if [ -z "$point" ] || [ "$point" = "/" ]; then
      continue
    fi
    # Only a mount that sits between the volume and the destination can capture
    # the writes: it must lie strictly inside the selected volume *and* at or
    # above the destination. A mount directly at the destination switches the
    # copies onto another device, and one above it does the same for everything
    # written below. A volume mounted below some other mount (a disk under
    # /Volumes, a bind mount under /mnt) is valid, and so is an unrelated mount
    # elsewhere under the volume: every mount has a parent mount, and a sibling
    # of the destination is not on the path the copies take.
    case "$point" in
      "$VOLUME_REAL"/*) ;;
      *) continue ;;
    esac
    case "$DEST_REAL" in
      "$point" | "$point"/*)
        echo "  ❌ Refusing to write across a nested mount point: $point"
        echo "     Destination: $DEST_REAL"
        return 1
        ;;
    esac
  done <<< "$MOUNT_POINTS"
}

# The final backup directory must not exist yet. The layout under the volume is
# historical (one backup-<host>-<date> leaf per run under projects/) and a run
# never reopens an earlier snapshot: writing into a directory that already holds
# private data, or a child that is a symlink or foreign-owned directory, would
# let that content redirect the keys this run copies.
require_fresh_destination() {
  local leaf=${DEST_REAL##*/}
  if [ "$DEST_REAL" = "$VOLUME_REAL" ]; then
    echo "  ❌ Refusing to use the volume itself as a backup destination: $DEST_REAL"
    return 1
  fi
  case "$leaf" in
    '' | '.' | '..')
      echo "  ❌ Refusing a backup destination without an unambiguous final directory: $DEST_REAL"
      return 1
      ;;
  esac
  if [ -e "$DEST_REAL" ] || [ -L "$DEST_REAL" ]; then
    echo "  ❌ Refusing to reuse an existing backup destination: $DEST_REAL"
    echo "     Choose a fresh backup name (a new BACKUP_DATE or BACKUP_DEST); the existing directory was left untouched."
    return 1
  fi
}

echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  💾  Backup to $(basename "$VOL")"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Destination: $DEST"
echo ""

require_mount_point || exit 1
require_destination_inside_volume "$DEST" || exit 1
# Preflight and copy both need a new snapshot directory, so neither can report
# success for a destination the copy would refuse (or reuse).
require_fresh_destination || exit 1
# Copy to the verified physical path from here on.
DEST="$DEST_REAL"

# ── Encryption verification (macOS) ───────────────────
# Classify one line of `diskutil info` output for the encryption decision.
# diskutil prints aligned "Label:   Value" fields. Only a line whose label, with
# the indentation removed and nothing else, is exactly Encrypted or FileVault is
# a field; a longer label that merely ends in one of those words (for instance
# "Not Encrypted") is not. Only a value of exactly Yes, No, or the parenthesized
# lock status diskutil itself prints for FileVault counts as that state.
# Prints yes, no, unknown for such a field and nothing for every other line, so
# a positive-looking non-field or a value with extra words is never taken as
# evidence.
diskutil_encryption_state() {
  local line="$1" label value
  case "$line" in
    *:*) ;;
    *) return 0 ;;
  esac
  label=${line%%:*}
  label=${label#"${label%%[![:space:]]*}"}
  case "$label" in
    Encrypted | FileVault) ;;
    *) return 0 ;;
  esac
  value=${line#*:}
  value=${value#"${value%%[![:space:]]*}"}
  value=${value%"${value##*[![:space:]]}"}
  case "$value" in
    Yes | 'Yes (Locked)' | 'Yes (Unlocked)') printf 'yes\n' ;;
    No) printf 'no\n' ;;
    *) printf 'unknown\n' ;;
  esac
}

# This backup contains private age/SSH/GPG keys. On macOS, refuse a volume
# whose matched mount device is not encrypted unless the operator explicitly
# accepts that risk for one run. Verification needs both halves: `diskutil` must
# report success, and its report must be unambiguous. A failed tool can still
# print a positive-looking line, and a report that says Yes for one field and No
# for the other has not established that the volume is encrypted. A field whose
# value is none of the exact states above, a missing tool, or a report with no
# recognizable field counts as unverified rather than safe, and the override
# never relaxes the mount, containment or freshness checks above.
if [ "$PLATFORM" = "Darwin" ]; then
  encrypted=0
  case "$VOLUME_DEVICE" in
    /dev/*) ;;
    *) VOLUME_DEVICE="" ;;
  esac
  if [ -n "$VOLUME_DEVICE" ] && command -v diskutil >/dev/null 2>&1; then
    if volume_info=$(diskutil info "$VOLUME_DEVICE" 2>/dev/null); then
      encrypted_fields=0
      unencrypted_fields=0
      unknown_fields=0
      while IFS= read -r field_line; do
        case "$(diskutil_encryption_state "$field_line")" in
          yes) encrypted_fields=$((encrypted_fields + 1)) ;;
          no) unencrypted_fields=$((unencrypted_fields + 1)) ;;
          unknown) unknown_fields=$((unknown_fields + 1)) ;;
        esac
      done <<< "$volume_info"
      if [ "$encrypted_fields" -gt 0 ] && [ "$unencrypted_fields" -eq 0 ] && [ "$unknown_fields" -eq 0 ]; then
        encrypted=1
      fi
    fi
  fi
  if [ "$encrypted" = "1" ]; then
    ok "Backup volume encryption verified ($VOLUME_DEVICE)"
  elif [ "${ALLOW_UNENCRYPTED_BACKUP:-0}" = "1" ]; then
    warn "Proceeding with an explicitly approved unencrypted or unverified volume"
  else
    echo "  ❌ Refusing to copy private keys to an unencrypted or unverified volume: $VOL"
    echo "     Use an encrypted destination. Override once with ALLOW_UNENCRYPTED_BACKUP=1."
    exit 1
  fi
fi

if [ "${BACKUP_PREFLIGHT_ONLY:-0}" = "1" ]; then
  if [ ! -f "$HOME/.config/sops/age/keys.txt" ]; then
    echo "  ❌ Missing required Age key: $HOME/.config/sops/age/keys.txt"
    exit 1
  fi
  ok "Required Age key present"
  df -h "$VOL" | tail -n 1 | sed 's/^/  /'
  if [ -d "$PI_SOURCE/sessions" ]; then
    info "Canonical Pi sessions: $(du -sh "$PI_SOURCE/sessions" | cut -f1)"
  fi
  echo "  ✅ Backup preflight passed"
  exit 0
fi

# ── Fresh destination ─────────────────────────────────
# The parent was validated above; re-resolve it after creating it so a component
# swapped in between cannot redirect the copies. The final directory is then made
# without -p, so `mkdir` itself refuses an existing leaf: no earlier snapshot is
# reopened and no child of this one can already exist. Nothing is removed here,
# because a marker in this directory can only be one this run wrote later.
DEST_PARENT=${DEST_REAL%/*}
[ -n "$DEST_PARENT" ] || DEST_PARENT=/
mkdir -p "$DEST_PARENT"
if [ "$(cd "$DEST_PARENT" && pwd -P)" != "$DEST_PARENT" ]; then
  echo "  ❌ Refusing to write into $DEST: its parent no longer resolves where it did"
  exit 1
fi
if [ -e "$DEST_REAL" ] || [ -L "$DEST_REAL" ]; then
  echo "  ❌ Refusing to reuse an existing backup destination: $DEST_REAL"
  echo "     Choose a fresh backup name (a new BACKUP_DATE or BACKUP_DEST); the existing directory was left untouched."
  exit 1
fi
if ! mkdir "$DEST_REAL"; then
  echo "  ❌ Cannot create the backup destination: $DEST_REAL"
  exit 1
fi

# ── 1. Core keys ──────────────────────────────────────
echo "━━━ 1/6 — Core keys ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
if [ -f "$HOME/.config/sops/age/keys.txt" ]; then
  backup_tree "$HOME/.config/sops/age" keys "Age key" required
else
  fail "Missing required Age key ($HOME/.config/sops/age/keys.txt)"
fi
backup_tree "$HOME/.ssh" ssh "SSH keys" strict
backup_tree "$HOME/.gnupg" gnupg "GPG keys" strict

# ── 2. Coding agents ──────────────────────────────────
echo "━━━ 2/6 — Coding agents ━━━━━━━━━━━━━━━━━━━━━━━━━"
backup_tree "$HOME/.claude" claude "Claude CLI" volatile
backup_tree "$HOME/.codex" codex "Codex CLI" volatile
backup_tree "$HOME/.config/github-copilot" github-copilot "GitHub Copilot" strict
backup_tree "$HOME/.gemini" gemini "Gemini CLI" volatile
backup_tree "$HOME/.wakatime" wakatime "WakaTime" strict
backup_tree "$HOME/.cursor" cursor "Cursor" volatile
backup_tree "$HOME/.copilot" copilot-hooks "Copilot hooks" strict
backup_tree "$HOME/.config/opencode" opencode "OpenCode" volatile
backup_tree "$HOME/.config/devin" devin "Devin" strict
backup_tree "$HOME/.orca" orca "Orca" volatile
backup_tree "$HOME/.kimi-code" kimi-code "Kimi Code" volatile
backup_tree "$HOME/.jules" jules "Jules" volatile
backup_tree "$HOME/.grok" grok "Grok" volatile

# OAuth and quota credentials are deliberately excluded. They are machine-local
# and should be recreated/decrypted on the destination rather than copied to a
# potentially unencrypted removable disk.
PI_EXCLUDES=(--exclude=/auth.json --exclude=/quota-sessions.json)
backup_tree "$HOME/.pi/agent" pi "Pi fallback state" volatile "${PI_EXCLUDES[@]}"
if [ -d "$PI_SOURCE" ] && [ "$(cd "$PI_SOURCE" && pwd -P)" != "$(cd "$HOME/.pi/agent" 2>/dev/null && pwd -P || true)" ]; then
  # Back up runtime state only. Copying the whole source directory would later
  # overwrite tracked settings/extensions in a freshly cloned repository.
  backup_tree "$PI_SOURCE/sessions" pi-dotfiles/sessions "Pi canonical sessions" strict
  backup_tree "$PI_SOURCE/state" pi-dotfiles/state "Pi extension state" volatile
  backup_tree "$PI_SOURCE/observability" pi-dotfiles/observability "Pi observability" volatile
  backup_tree "$PI_SOURCE/intercom" pi-dotfiles/intercom "Pi intercom state" volatile
  backup_file "$PI_SOURCE/run-history.jsonl" pi-dotfiles/run-history.jsonl "Pi run history"
  backup_file "$PI_SOURCE/pi-crash.log" pi-dotfiles/pi-crash.log "Pi crash log"
  backup_file "$PI_SOURCE/opencode-go-failover-state.json" pi-dotfiles/opencode-go-failover-state.json "Pi failover state"
  backup_file "$PI_SOURCE/opencode-go-failover.log" pi-dotfiles/opencode-go-failover.log "Pi failover log"
fi

backup_tree "$HOME/Library/Application Support/Claude" claude-desktop "Claude Desktop data" volatile

if [ -f "$HOME/.local/bin/opencodebar" ]; then
  backup_file "$HOME/.local/bin/opencodebar" opencodebar/opencodebar "OpenCodeBar"
elif [ -d "$HOME/.local/bin/opencodebar" ]; then
  backup_tree "$HOME/.local/bin/opencodebar" opencodebar "OpenCodeBar" strict
fi
backup_tree "$HOME/Library/Application Support/CodexBar" codexbar "CodexBar" volatile

# ── 3. App data ───────────────────────────────────────
echo "━━━ 3/6 — App data ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
backup_tree "$HOME/Library/Application Support/Alfred" alfred "Alfred" volatile
backup_file "$HOME/Library/Preferences/com.mowglii.ItsycalApp.plist" itsycal.plist "Itsycal preferences"
backup_tree "$HOME/Library/Application Support/LogiOptionsPlus" logioptionsplus "Logi Options+" volatile
for f in "$HOME"/Library/Preferences/com.displaylink.*.plist; do
  [ -f "$f" ] || continue
  backup_file "$f" "displaylink-preferences/$(basename "$f")" "$(basename "$f")"
done

# ── 4. Shell history ──────────────────────────────────
echo "━━━ 4/6 — Shell history ━━━━━━━━━━━━━━━━━━━━━━━━━"
backup_tree "$HOME/.local/share/atuin" atuin "Atuin history" strict
backup_tree "$HOME/.local/share/fish" fish "Fish history" strict
backup_tree "$HOME/.config/nushell" nushell "Nushell config and history" volatile

# ── 5. Projects ───────────────────────────────────────
echo "━━━ 5/6 — Projects ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
for dir in "$HOME"/projects/*/ "$HOME"/coding/projects/*/; do
  [ -d "$dir/.git" ] || continue
  name=$(basename "$dir")
  backup_tree "$dir" "projects/$name" "projects/$name" strict
 done

# ── 6. Browser + game data ────────────────────────────
echo "━━━ 6/6 — Browser + game data ━━━━━━━━━━━━━━━━━━━"
ZEN_PROFILE="$HOME/Library/Application Support/zen/Profiles/kmcqtbgb.Default (release)"
backup_tree "$ZEN_PROFILE" zen-profile "Zen browser profile" volatile \
  --exclude=/storage/ --exclude=/cache/ --exclude=/Cache/ \
  --exclude=/startupCache/ --exclude=/cache2/ \
  --exclude='*.sqlite-wal' --exclude='*.sqlite-shm'

MC_DIR="$HOME/Library/Application Support/minecraft"
backup_tree "$MC_DIR/saves" minecraft/saves "Minecraft worlds" strict
for cfg in launcher_accounts.json launcher_profiles.json options.txt servers.dat; do
  backup_file "$MC_DIR/$cfg" "minecraft/$cfg" "Minecraft $cfg"
done

# ── Completion marker ─────────────────────────────────
# The marker is only ever created by a run that reached this point in the
# directory it created itself, so an incomplete run has none to remove.
echo ""
if [ "$FAILURES" -gt 0 ]; then
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo "  ❌ Backup incomplete: $FAILURES failure(s), $WARNINGS warning(s)"
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo "  Incomplete data remains at: $DEST"
  exit 1
fi

{
  echo "format=1"
  echo "completed_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "source_host=$HOST"
  echo "warnings=$WARNINGS"
} > "$DEST/.backup-complete"

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  ✅ Backup complete and verified ($WARNINGS warning(s))"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Restore with: $DOTFILES_DIR/scripts/restore-from-kingston.sh"
echo "  Backup: $DEST"
