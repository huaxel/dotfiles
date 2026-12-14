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
# A successful copy is then verified with `rclone check --one-way`, which
# compares content hashes while `copy` only compares size and modification time.
# That hash pass is the only step that would notice a remote object whose
# contents drifted without any local change. Measured 2026-12-14 on this host,
# 103,429 files and 112 GiB: copy 4m53s, verify 4m52s. Listing both sides
# dominates both phases; a cold page cache makes the verify slower because the
# local side must be read to hash, so 30 minutes is the pessimistic budget.
# DATASTORE_SYNC_VERIFY=0 skips the pass.
#
# `--one-way` on the check is deliberate and matches `copy` never deleting: an
# object that exists only on the remote is ignored, not reported as drift.
#
# Exit codes: 0 clean, including a copy that had nothing to transfer (rclone's
# own exit 1 for that is absorbed); 127 rclone missing; 3 verification found
# differences or failed; anything else is rclone's copy error, passed through.
# The unit's OnFailure notifies on every nonzero exit.
set -euo pipefail

# The remote is the production destination; both are overridable so the copy
# and verify path can be exercised against scratch directories.
SRC="${DATASTORE_SYNC_SRC:-${HOME}/datastore}"
DST="${DATASTORE_SYNC_DST:-gdrive:datastore}"
VERIFY="${DATASTORE_SYNC_VERIFY:-1}"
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

# `copy` and `check` both use 1 for a normal outcome (nothing to transfer;
# differences found), so each exit code is read on its own instead of assuming
# a shared meaning.
rc_copy=0
"${RCLONE}" copy "${SRC}" "${DST}" \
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
    --log-level INFO || rc_copy=$?
if (( rc_copy > 1 )); then
    printf 'datastore-sync: copy of %s to %s failed (rclone exit %d)\n' \
        "${SRC}" "${DST}" "${rc_copy}" >&2
    exit "${rc_copy}"
fi

if [[ "${VERIFY}" == "0" ]]; then
    printf 'datastore-sync: DATASTORE_SYNC_VERIFY=0, copy done and skipped verification\n'
    exit 0
fi

rc_check=0
"${RCLONE}" check "${SRC}" "${DST}" \
    --one-way \
    --exclude '**/.ted-backfill-*/**' \
    --exclude '**/._*' \
    --exclude '.DS_Store' \
    --checkers 16 \
    --stats 60s \
    --stats-one-line \
    --log-file "${LOG}" \
    --log-level INFO || rc_check=$?

if (( rc_check == 0 )); then
    exit 0
fi
if (( rc_check == 1 )); then
    printf 'datastore-sync: verification found differences between %s and %s\n' \
        "${SRC}" "${DST}" >&2
    exit 3
fi
printf 'datastore-sync: verification failed with rclone exit %d\n' "${rc_check}" >&2
exit "${rc_check}"
