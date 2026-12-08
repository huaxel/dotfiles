#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
selector="$root/scripts/nixos-switch-target.sh"
wsl_kernel=6.6.87.2-microsoft-standard-WSL2
linux_kernel=6.18.1

expect() {
    local expected=$1 actual
    shift
    actual=$(bash "$selector" "$@")
    [[ "$actual" == "$expected" ]] || { echo "Expected $expected, got $actual" >&2; exit 1; }
}

reject() {
    local actual
    if actual=$(bash "$selector" "$@" 2>/dev/null) || [[ -n "$actual" ]]; then
        echo "Unexpected target ($actual) for $*" >&2
        exit 1
    fi
}

expect nixos-wsl nixos-wsl "$wsl_kernel" ''
expect nixos-wsl nixos-wsl "$wsl_kernel" nixos-wsl
expect framearch framearch-juan "$linux_kernel" ''
expect framearch framearch-juan "$linux_kernel" framearch
reject nixos-wsl "$wsl_kernel" framearch
reject framearch-juan "$linux_kernel" nixos-wsl
reject framearch-juan "$wsl_kernel" ''
reject nixos-wsl "$linux_kernel" ''
reject unknown "$linux_kernel" ''
reject framearch-juan "$linux_kernel" framearch-vm
printf 'NixOS switch target checks passed\n'
