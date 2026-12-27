#!/usr/bin/env bash
# Resolve a target from the running hostname and kernel, never from a default.
set -euo pipefail

host=${1:?running hostname required}
kernel=${2:?running kernel release required}
requested=${3:-}

kernel_lower=$(printf '%s' "$kernel" | LC_ALL=C tr '[:upper:]' '[:lower:]')
case "$host:$kernel_lower" in
    winx:*microsoft*|winx:*wsl*) target=winx ;;
    fram:*microsoft*|fram:*wsl*)
        echo 'Fram hostname under WSL; refusing to switch.' >&2
        exit 1 ;;
    fram:*) target=fram ;;
    maca-aurora:*) target=maca-aurora ;;
    *)
        printf 'Unsupported NixOS host/kernel: %s (%s); refusing to switch.\n' "$host" "$kernel" >&2
        exit 1 ;;
esac

if [[ -n "$requested" && "$requested" != "$target" ]]; then
    printf 'Requested %s, but this machine is %s; refusing to switch.\n' "$requested" "$target" >&2
    exit 1
fi
printf '%s\n' "$target"
