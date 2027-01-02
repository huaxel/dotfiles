#!/usr/bin/env bash
# Assert that the units a switch must not take down are still active.
#
# This is the gap between "the build succeeded" and "the machine still works":
# activation can complete and still leave a critical unit stopped. The default
# list is measured on fram — tailscaled is a system unit, rex is a user unit —
# and SWITCH_HEALTH_UNITS overrides it with space-separated scope:name entries.
#
# Usage: scripts/switch-health.sh
set -uo pipefail

systemctl=${SYSTEMCTL:-systemctl}
units=${SWITCH_HEALTH_UNITS:-system:tailscaled.service user:rex.service}
dead=0
checked=0
invalid=0

for spec in $units; do
  scope=${spec%%:*}
  name=${spec#*:}
  case "$scope" in
    user) probe=("$systemctl" --user is-active --quiet "$name") ;;
    system) probe=("$systemctl" is-active --quiet "$name") ;;
    *)
      echo "unknown scope '$scope' in '$spec'" >&2
      invalid=$((invalid + 1))
      continue
      ;;
  esac
  checked=$((checked + 1))
  if "${probe[@]}"; then
    echo "ok   $scope/$name"
  else
    echo "DEAD $scope/$name" >&2
    dead=$((dead + 1))
  fi
done

if [ "$invalid" -gt 0 ]; then
  echo "$invalid invalid unit spec(s); fix SWITCH_HEALTH_UNITS" >&2
  exit 2
fi
if [ "$checked" -eq 0 ]; then
  echo "no units to check; refusing to call this healthy" >&2
  exit 2
fi
if [ "$dead" -gt 0 ]; then
  echo "$dead of $checked gated unit(s) not active" >&2
  exit 1
fi
echo "all $checked gated unit(s) active"
