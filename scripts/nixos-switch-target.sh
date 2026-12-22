#!/usr/bin/env bash
# Resolve a target from the running hostname and kernel, never from a default.
set -euo pipefail

host=${1:?running hostname required}
kernel=${2:?running kernel release required}
requested=${3:-}

kernel_lower=$(printf '%s' "$kernel" | LC_ALL=C tr '[:upper:]' '[:lower:]')
case "$host:$kernel_lower" in
    nixos-wsl:*microsoft*|nixos-wsl:*wsl*) target=nixos-wsl ;;
    framearch-juan:*microsoft*|framearch-juan:*wsl*)
        echo 'Framearch hostname under WSL; refusing to switch.' >&2
        exit 1 ;;
    framearch-juan:*) target=framearch ;;
    macbook-aurora:*) target=macbook-aurora ;;
    *)
        printf 'Unsupported NixOS host/kernel: %s (%s); refusing to switch.\n' "$host" "$kernel" >&2
        exit 1 ;;
esac

if [[ -n "$requested" && "$requested" != "$target" ]]; then
    printf 'Requested %s, but this machine is %s; refusing to switch.\n' "$requested" "$target" >&2
    exit 1
fi
printf '%s\n' "$target"
