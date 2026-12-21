#!/usr/bin/env bash
# Mirror framearch's restic repository from liedelpi to acerpepe, and refuse to
# ever shrink the destination.
#
# The canonical copy lives on liedelpi; acerpepe holds the second copy, refreshed
# after every successful run and after every prune with
#   ssh liedelpi rsync -a --delete <dir>/ acerpepe:<dir>/
# That `--delete` is the hazard this script exists for. The source is a *remote*
# tree that has been restored by hand at least once (2026-12-20, after the media
# restaging), and a partial source does not fail loudly: rsync would delete the
# packs and snapshots the destination has and the source lacks, so the second
# copy would become a copy of the damage. On 2026-12-21 the Pi went off the wire
# mid-conversion with its repository possibly mid-restore, which is exactly the
# state that turns a nightly job into data loss.
#
# Two refusals, both cheap enough for a nightly job:
#   1. `restic snapshots` against the source must succeed, which proves the
#      repository opens and its index is readable — the part a hand-restored
#      tree is most likely to be missing.
#   2. the source must hold at least as many snapshot files as the destination.
#      A mirror never shrinks the backup; a source that has fewer means the
#      source is stale or partial, not that the destination has too many.
#
# Exit codes: 0 mirrored; 3 refused (nothing was deleted); 127 a required
# command is missing; anything else is rsync's or ssh's own status, passed
# through. The unit's OnFailure notifies on every nonzero exit.
#
# A refusal is not transient, so the unit's `Restart=on-failure` keeps re-running
# the backup and failing here until the source is whole again (three attempts an
# hour, each notifying). That is noisy on purpose: a mirror that has stopped
# tracking the backup is the state where the second copy quietly rots. The
# backups themselves keep succeeding, so nothing is lost by the noise.
set -euo pipefail

# The source is remote in production; `-` means "already local", which is how the
# test suite exercises the refusals without a second machine.
SOURCE_HOST="${MIRROR_SOURCE_HOST:-liedelpi}"
SOURCE_DIR="${MIRROR_SOURCE_DIR:-/home/juan/backups/framearch-restic}"
DEST="${MIRROR_DEST:-acerpepe:/data/backups/framearch-restic}"
SOURCE_REPO="${MIRROR_SOURCE_REPO:-sftp:${SOURCE_HOST}:${SOURCE_DIR}}"
SSH="${MIRROR_SSH:-ssh}"
RESTIC="${MIRROR_RESTIC:-restic}"
# Bounded, because an unreachable tailnet host does not refuse the connection: it
# drops packets, and `restic snapshots` against it sat for minutes before the
# mirror guard could report anything. Measured on liedelpi while it was off the
# wire on 2026-12-21.
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=10)

die() {
  echo "framearch-mirror: refused: $*" >&2
  echo "framearch-mirror: nothing was deleted" >&2
  exit 3
}

for cmd in "$SSH" "$RESTIC"; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "framearch-mirror: required command not found: $cmd" >&2
    exit 127
  fi
done

# 1. The source host must answer, quickly, before anything reads from it.
if [ "$SOURCE_HOST" != "-" ]; then
  if ! printf 'exit 0\n' | "$SSH" "${SSH_OPTS[@]}" "$SOURCE_HOST" 'bash -s' >/dev/null 2>&1; then
    die "$SOURCE_HOST does not answer, so the source repository cannot be checked"
  fi
fi

# 2. The source repository must open.
if ! "$RESTIC" -r "$SOURCE_REPO" snapshots --compact >/dev/null; then
  die "$SOURCE_REPO does not open as a restic repository, so the source is incomplete"
fi

# count_snapshots <host> <dir> — snapshot files on one side. A host of `-` reads
# the local filesystem. A missing directory counts as zero, but an unreachable
# host fails instead: "cannot tell" must never be read as "empty".
count_snapshots() {
  local host=$1 dir=$2
  if [ "$host" = "-" ]; then
    find "$dir/snapshots" -maxdepth 1 -type f 2>/dev/null | wc -l
  else
    # `bash -s` with the script on stdin, not a command string: liedelpi's login
    # shell is nushell, which rejects a pipeline with a redirect. The rsync below
    # stays a single command for the same reason.
    printf 'find %q -maxdepth 1 -type f 2>/dev/null | wc -l\n' "$dir/snapshots" |
      "$SSH" "${SSH_OPTS[@]}" "$host" 'bash -s'
  fi
}

if ! src=$(count_snapshots "$SOURCE_HOST" "$SOURCE_DIR"); then
  die "cannot count snapshots on $SOURCE_HOST"
fi
DEST_HOST="${DEST%%:*}"
DEST_DIR="${DEST#*:}"
if ! dst=$(count_snapshots "$DEST_HOST" "$DEST_DIR"); then
  die "cannot count snapshots on $DEST_HOST"
fi

echo "framearch-mirror: source ${src} snapshot files, destination ${dst}"

# 3. The mirror must not shrink the backup.
if [ "$src" -lt "$dst" ]; then
  die "the source has ${src} snapshot files and the destination has ${dst}; the source is stale or partial, so it would delete snapshots the destination still has"
fi

if [ "$SOURCE_HOST" = "-" ]; then
  rsync -a --delete "$SOURCE_DIR/" "$DEST_DIR/"
else
  "$SSH" "${SSH_OPTS[@]}" "$SOURCE_HOST" "rsync -a --delete '$SOURCE_DIR/' '$DEST/'"
fi

echo "framearch-mirror: mirrored ${src} snapshot files to ${DEST}"
