#!/usr/bin/env bash
# Start framearch's personal Rex server (systemd user unit: rex.service).
#
# Panes inherit this environment, so the display and clipboard decisions belong
# in the launcher rather than in a hardcoded systemd Environment= line:
#
#   * Xwayland's socket outlives the session that created it, so probe for a
#     live listener on :0 instead of trusting /tmp/.X11-unix/X0 or a fixed
#     DISPLAY. A stale DISPLAY makes Electron helpers fail EGL init (blank
#     pages) and makes Pi try xclip/xsel against an X server that isn't there.
#   * With no display there is no local clipboard, and panes are usually driven
#     from Rex.app over Tailscale with no SSH variables, so ask Rex to forward
#     OSC 52 to the attached client (the only clipboard such a pane has).
set -euo pipefail

if command -v ss >/dev/null 2>&1 &&
  ss -xl 2>/dev/null | grep '/tmp/\.X11-unix/X0' >/dev/null; then
  export DISPLAY=:0
else
  unset DISPLAY
  # No X server: keep Electron helpers off EGL instead of letting them kill
  # their GPU process and paint blank page areas.
  export TERMINAL_BROWSER_DISABLE_GPU=1
fi

# See Pi's docs/environment-variables.md, PI_CLIPBOARD_OSC52: the multiplexer
# reaches Pi without SSH variables, so this is what hands copies to the client.
export PI_CLIPBOARD_OSC52=1

exec /usr/bin/rex server run --log-format text --tailscale \
  --tailscale-hostname framearch-rex "$@"
