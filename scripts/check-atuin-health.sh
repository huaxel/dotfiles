#!/usr/bin/env bash
# Health watchdog for the Atuin sync stack on framearch.
#
# Why a polled check and not OnFailure on each unit: an OnFailure on a unit with
# Restart=on-failure fires on every failed start, not once per incident (measured
# on of-test-crash: a crash loop with RestartSec=1s produced three
# notifications). No unit event can report a backup timer that stopped firing, a
# snapshot that stopped being written, or a capture daemon that exited under the
# user manager, so this asks whether the whole path works instead: units active,
# the server answering on loopback, Caddy answering on the tailnet, and the
# newest off-host snapshot recent enough to be a real restore point.
#
# Exit 0 when healthy, 1 when degraded. Output always goes to the journal; the
# ntfy alert fires at most once per distinct finding set per REMIND_H hours, plus
# one recovery message when it clears. No URL file means journal-only.
set -uo pipefail

units="${ATUIN_HEALTH_UNITS:-atuin-server atuin-proxy atuin-backup.timer}"
user_units="${ATUIN_HEALTH_USER_UNITS:-atuin-daemon}"
local_url="${ATUIN_HEALTH_LOCAL_URL:-http://127.0.0.1:8888/}"
edge_url="${ATUIN_HEALTH_EDGE_URL:-}"
remote="${ATUIN_HEALTH_REMOTE:-lenovo-lola}"
remote_dir="${ATUIN_HEALTH_REMOTE_DIR:-backups/atuin/framearch}"
max_age_h="${ATUIN_HEALTH_MAX_AGE_H:-36}"
remind_h="${ATUIN_HEALTH_REMIND_H:-12}"
state_dir="${ATUIN_HEALTH_STATE_DIR:-${STATE_DIRECTORY:-$HOME/.local/state/atuin-health}}"
url_file="${NTFY_URL_FILE:-$HOME/.config/backup/ntfy-url}"

findings=()
add() { findings+=("$1"); }

# Units. atuin-backup is oneshot and idle between runs, so only the timer is
# required to be active.
for u in $units; do
  state=$(systemctl is-active "$u" 2>/dev/null)
  [ "$state" = active ] || add "unit $u is ${state:-unknown}"
done

# The capture daemon lives under the user manager; without it Threads and output
# capture stop silently, which is exactly how it failed once already.
for u in $user_units; do
  state=$(systemctl --user is-active "$u" 2>/dev/null)
  [ "$state" = active ] || add "user unit $u is ${state:-unknown}"
done

# HTTP probes. A 200 alone is not proof: any listener on the port can answer, so
# require the body to carry the server's version field.
probe() { # url label
  local url=$1 label=$2 out code body
  out=$(curl -sS -m 6 -w $'\n%{http_code}' "$url" 2>/dev/null) || true
  code=${out##*$'\n'}
  body=${out%$'\n'*}
  if [ "${code:-000}" != 200 ]; then
    add "$label does not answer 200 at $url (got ${code:-000})"
  elif [[ "$body" != *version* ]]; then
    add "$label answered 200 at $url without a version field"
  fi
}

probe "$local_url" "atuin-server"

if [ -z "$edge_url" ]; then
  ip=$(tailscale ip -4 2>/dev/null | head -1)
  if [ -n "$ip" ]; then
    edge_url="http://$ip:18443/"
  else
    add "cannot resolve the tailnet address (tailscale ip -4 failed)"
  fi
fi
[ -n "$edge_url" ] && probe "$edge_url" "Caddy edge"

# Snapshot freshness. A backup that stops running, or a timer that quietly
# disables itself, leaves a plausible-looking directory behind, so age of the
# newest snapshot is the signal that matters.
if ! info=$(ssh -o BatchMode=yes -o ConnectTimeout=8 "$remote" \
  "cd ~/$remote_dir 2>/dev/null && newest=\$(ls -1t atuin-*.db.gz 2>/dev/null | head -1) && [ -n \"\$newest\" ] && echo \"\$newest \$(stat -c %Y \"\$newest\")\"" 2>/dev/null) || [ -z "${info:-}" ]; then
  add "no readable snapshot on $remote:$remote_dir (host or path unreachable)"
else
  snapshot=${info% *}
  mtime=${info##* }
  if [ "$mtime" -gt 0 ] 2>/dev/null; then
    age_h=$(( ($(date +%s) - mtime) / 3600 ))
    [ "$age_h" -gt "$max_age_h" ] && add "newest snapshot $snapshot on $remote is ${age_h}h old (limit ${max_age_h}h)"
  else
    add "cannot read the timestamp of $snapshot on $remote"
  fi
fi

# Alerting, deduplicated by finding set so a persistent problem does not page
# every fifteen minutes.
mkdir -p "$state_dir" 2>/dev/null
send() { # title body -> 0 when delivered, 1 when there is nowhere to send
  [ -r "$url_file" ] || return 1
  local url
  url=$(cat "$url_file" 2>/dev/null)
  [ -n "$url" ] || return 1
  curl -sf -m 10 -H "Title: $1" --data-binary "$2" "$url" >/dev/null 2>&1 || return 1
}

now=$(date +%s)
last_sig=$(cat "$state_dir/sig" 2>/dev/null || echo none)
last_epoch=$(cat "$state_dir/epoch" 2>/dev/null || echo 0)

if [ "${#findings[@]}" -eq 0 ]; then
  echo "atuin-health: ok (units active, both endpoints answer, newest snapshot within ${max_age_h}h)"
  if [ "$last_sig" != "ok" ] && [ "$last_sig" != "none" ]; then
    if send "Atuin health: RECOVERED" "The Atuin sync stack on framearch answers again; the last alert condition cleared."; then
      echo "atuin-health: sent recovery notification"
    else
      echo "atuin-health: recovered, but no ntfy URL at $url_file; journal only"
    fi
  fi
  printf 'ok\n' > "$state_dir/sig"
  printf '%s\n' "$now" > "$state_dir/epoch"
  exit 0
fi

sig=$(printf '%s\n' "${findings[@]}" | sort | sha256sum | cut -d' ' -f1)
for f in "${findings[@]}"; do echo "atuin-health: $f"; done

if [ "$sig" != "$last_sig" ] || [ $(( now - last_epoch )) -ge $(( remind_h * 3600 )) ]; then
  body="Atuin sync stack is degraded on framearch:"
  for f in "${findings[@]}"; do body+=$'\n'"- $f"; done
  if send "Atuin health: DEGRADED" "$body"; then
    echo "atuin-health: notified ${#findings[@]} finding(s)"
  else
    echo "atuin-health: ${#findings[@]} finding(s), but no ntfy URL at $url_file; journal only"
  fi
  printf '%s\n' "$sig" > "$state_dir/sig"
  printf '%s\n' "$now" > "$state_dir/epoch"
else
  echo "atuin-health: same findings as the last run; not re-notifying for ${remind_h}h"
fi

exit 1
