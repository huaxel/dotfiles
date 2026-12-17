#!/usr/bin/env bash
# Failure notifier for the system-level Atuin units on framearch.
# Called from systemd as: notify-system-failure.sh <unit>
#
# The user-level twin (~/.config/backup/notify-failure.sh, deliberately not
# managed by dotfiles) reads `journalctl --user`; these units log to the system
# journal, so they need their own reader. The ntfy URL is shared: it lives in
# juan's home and is read there, not committed.
#
# Best-effort by design: no URL means no alert, and a failed send never turns a
# failed backup into a failed notifier.
set -uo pipefail

unit="${1:-unknown}"
url_file="${NTFY_URL_FILE:-$HOME/.config/backup/ntfy-url}"
[[ -r "$url_file" ]] || exit 0

url="$(cat "$url_file")"
[[ -n "$url" ]] || exit 0

log="$(journalctl -u "$unit" -n 10 --no-pager 2>&1 | tail -c 3000)"
# Generic title on purpose: this template now serves atuin-backup and the
# atuin-health watchdog, and a title naming one of them would mislabel the other.
curl -sf -m 10 -H 'Title: Systemd unit FAILED' --data-binary "$unit failed on framearch
$log" "$url" >/dev/null 2>&1 || true
