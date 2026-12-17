#!/usr/bin/env bash
# shellcheck disable=SC2029 # remote command strings are built on this host on purpose
# Snapshot the Atuin sync server's SQLite database and copy it to lenovo-lola.
# Run on framearch by atuin-backup.service (nixos/framearch/atuin-server.nix).
# The database holds ciphertext records and account metadata only; client
# encryption keys never reach the server.
set -euo pipefail

DB="${ATUIN_DB:-/var/lib/atuin/atuin.db}"
REMOTE="${ATUIN_BACKUP_REMOTE:-lenovo-lola}"
REMOTE_DIR="${ATUIN_BACKUP_REMOTE_DIR:-backups/atuin/framearch}"
KEEP="${ATUIN_BACKUP_KEEP:-14}"

if [[ ! -r "$DB" ]]; then
    echo "backup-atuin: cannot read $DB" >&2
    exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

snapshot="$work/atuin.db"
sqlite3 "$DB" ".backup '$snapshot'"
result=$(sqlite3 "$snapshot" 'PRAGMA integrity_check;')
if [[ "$result" != "ok" ]]; then
    echo "backup-atuin: snapshot integrity_check failed: $result" >&2
    exit 1
fi

stamp="${ATUIN_BACKUP_STAMP:-$(date -u +%Y%m%dT%H%M%SZ)}"
name="atuin-$stamp.db.gz"
gzip -9 -c "$snapshot" > "$work/$name"
digest=$(sha256sum "$work/$name" | awk '{print $1}')

ssh_opts=(-o BatchMode=yes -o ConnectTimeout=10)
# Remote login shells differ (acerpepe is Nushell, lenovo-lola is bash); invoke
# bash explicitly so the same POSIX quoting works on either target.
ssh "${ssh_opts[@]}" "$REMOTE" "bash -c 'mkdir -p ~/$REMOTE_DIR'"
ssh "${ssh_opts[@]}" "$REMOTE" "bash -c 'cat > ~/$REMOTE_DIR/$name.tmp'" < "$work/$name"

# Read the checksum of the arrived file back before it replaces anything: a
# truncated or garbled upload must fail loudly, must never overwrite a good
# snapshot that happens to share the name, and must not bump an older snapshot
# out of the retention window.
remote_digest=$(ssh "${ssh_opts[@]}" "$REMOTE" "bash -c 'sha256sum ~/$REMOTE_DIR/$name.tmp'" | awk '{print $1}')
if [[ "$remote_digest" != "$digest" ]]; then
    echo "backup-atuin: $REMOTE:$REMOTE_DIR/$name failed verification (local $digest, remote ${remote_digest:-missing})" >&2
    ssh "${ssh_opts[@]}" "$REMOTE" "bash -c 'rm -f ~/$REMOTE_DIR/$name.tmp'" || true
    exit 1
fi

ssh "${ssh_opts[@]}" "$REMOTE" "bash -c 'mv ~/$REMOTE_DIR/$name.tmp ~/$REMOTE_DIR/$name'"

# Keep the newest $KEEP snapshots and drop stale partials older than an hour.
ssh "${ssh_opts[@]}" "$REMOTE" "bash -c 'cd ~/$REMOTE_DIR && ls -1 atuin-*.db.gz | sort -r | tail -n +$((KEEP + 1)) | xargs -r rm --; find . -maxdepth 1 -name \"*.tmp\" -mmin +60 -delete'"

echo "backup-atuin: wrote $REMOTE:$REMOTE_DIR/$name sha256 $digest (keeping $KEEP)"

