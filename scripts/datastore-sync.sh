#!/usr/bin/env bash
# Mirror ~/datastore to Google Drive.
#
# `copy`, never `sync`: this can create and update on the remote but can never
# delete there, so a half-mounted or half-populated local tree cannot take the
# off-site copy with it. Pruning is a deliberate act, not a side effect of a
# timer firing at 05:30.
#
# The exclusions are the ones the first verified run used (2026-12-14):
#   **/.ted-backfill-*/**  per-run pre-merge store snapshots, deleted on 12-14
#                          after an audit; they must never come back through
#                          this path if a future run recreates them
#   **/._*                macOS AppleDouble resource forks, no data
#   .DS_Store             macOS folder metadata
#
# Exit codes are rclone's: 0 clean, 1 no files transferred (fine for a timer),
# anything else is a real failure and the unit's OnFailure notifies.
set -euo pipefail

SRC="${HOME}/datastore"
DST="gdrive:datastore"
STATE="${XDG_STATE_HOME:-${HOME}/.local/state}/datastore-drive-sync"
LOG="${STATE}.log"
LOCK="${STATE}.lock"

# `rclone` is declared in home.packages, but a fresh profile install also puts it
# in ~/.nix-profile/bin, and a timer may run before the next rebuild.
RCLONE="$(command -v rclone || true)"
if [[ -z "${RCLONE}" && -x "${HOME}/.nix-profile/bin/rclone" ]]; then
    RCLONE="${HOME}/.nix-profile/bin/rclone"
fi
if [[ -z "${RCLONE}" ]]; then
    printf 'datastore-sync: rclone not found on PATH or in ~/.nix-profile/bin\n' >&2
    exit 127
fi

mkdir -p "${HOME}/.local/state"

# Overlapping runs would fight over the same files; skip instead of queueing.
exec 9>"${LOCK}"
if ! flock -n 9; then
    printf 'datastore-sync: previous run still holds %s, skipping\n' "${LOCK}" >&2
    exit 0
fi

# Keep one previous log; rclone appends, and an append-only log on a weekly
# timer grows without anyone reading it.
if [[ -f "${LOG}" ]] && [[ "$(stat -c %s "${LOG}")" -gt 10485760 ]]; then
    mv -f "${LOG}" "${LOG}.1"
fi

exec "${RCLONE}" copy "${SRC}" "${DST}" \
    --exclude '**/.ted-backfill-*/**' \
    --exclude '**/._*' \
    --exclude '.DS_Store' \
    --transfers 8 \
    --checkers 16 \
    --drive-chunk-size 64M \
    --retries 3 \
    --low-level-retries 10 \
    --stats 60s \
    --stats-one-line \
    --log-file "${LOG}" \
    --log-level INFO
