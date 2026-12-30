#!/usr/bin/env bash
# Post-switch report shared by nixos-switch and darwin-switch.
# Prints the closure diff between the previous and new system generation, then
# reclaims unreferenced store paths while keeping a 3-day rollback window.
# Usage: nix-switch-finish.sh <profile-link> <previous-target> <previous-link>
set -euo pipefail

profile=${1:?profile link required}
previous=${2:-}
previous_link=${3:-}
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

current=$(readlink -f "$profile" 2>/dev/null || true)
current_link=$(readlink "$profile" 2>/dev/null || true)
if [[ -n "$previous" && -n "$current" && "$previous" != "$current" ]]; then
    echo
    echo "── System generation: ${previous_link:-$previous} -> ${current_link:-$current} ──"
    if changes=$(nix store diff-closures "$previous" "$current" 2>/dev/null); then
        printf '%s\n' "$changes" | python3 "$script_dir/nix-diff-summary.py"
    else
        echo "⚠️  Could not compute closure diff; compare manually:" >&2
        echo "    nix store diff-closures $previous $current" >&2
    fi
else
    echo "System generation unchanged."
fi

# Keep the same 3-day retention as nix.gc on NixOS (and darwin/maca.nix), so
# the generation just replaced remains available for a rollback. Never use
# `-d` here: it deletes the previous generation immediately after the switch.
echo
echo "── Garbage collection ──"
if gc_output=$(nix-collect-garbage --delete-older-than 3d 2>&1); then
    printf '%s' "$gc_output" | tail -n 3
else
    printf '%s' "$gc_output" >&2
    echo "⚠️  nix-collect-garbage failed; some store paths may remain." >&2
fi
