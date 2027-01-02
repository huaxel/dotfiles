#!/usr/bin/env bash
# Run nix with GitHub credentials, so flake inputs resolve past the anonymous
# rate limit.
#
# A branch or tag input such as `aurora` → `channel-testing` has to be resolved
# through the GitHub REST API, which allows 60 unauthenticated requests per hour
# per source IP. One busy hour on a shared address turns `nix flake update` into
#
#   error: unable to download '.../commits/channel-testing': HTTP error 403
#
# with nothing wrong in the flake. `gh` already holds a token, so this wrapper
# hands it to nix for this one process; no secret reaches the repository or any
# config file, and the token is never printed.
#
# No `gh`, no login, or an existing access-tokens entry: it runs plain nix and
# behaves exactly as before, so a machine without `gh` keeps working and simply
# stays on the shared quota.
#
# Uses bash builtins only, and nothing newer than the bash 3.2 macOS ships: the
# macOS launchd agent's PATH holds Nix store directories and nothing else, so
# `grep` does not exist there (relying on it appended a second access-tokens line
# and dropped the configured one, reproduced as "grep: command not found"), and
# an interactive `just nix-update` there may run /bin/bash.
#
# Usage: scripts/nix-gh.sh flake update --flake ~/dotfiles
set -uo pipefail

token=
if command -v gh >/dev/null 2>&1; then
  token=$(gh auth token 2>/dev/null) || token=
fi

if [ -n "${token}" ]; then
  cfg=${NIX_CONFIG:-}
  # Someone may already have configured access-tokens (for github.com or for a
  # host worth keeping); overwriting a working credential is worse than a 403.
  case "${cfg}" in
    *access-tokens*) : ;;
    *)
      if [ -n "${cfg}" ]; then
        export NIX_CONFIG="${cfg}
access-tokens = github.com=${token}"
      else
        export NIX_CONFIG="access-tokens = github.com=${token}"
      fi
      ;;
  esac
fi

exec nix "$@"
