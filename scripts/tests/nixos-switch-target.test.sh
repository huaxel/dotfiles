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

# Exercise the real bootstrap, stopping at its first sudo (Mac) or Git (Linux)
# command. No external tools are on PATH and all paths resolve in the fixture.
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
cp "$root/bootstrap.sh" "$fixture/bootstrap.sh"
probe() (
    cd "$fixture"
    HOME="$fixture" PATH='' NIX_PROFILE="${3:-}" SKIP_NIX_HOME="${4:-0}" INSTALL_NIX_HOME="${5:-1}" \
        "$BASH" -s -- "$1" "$2" <<'PROBE'
os=$1 host=$2
uname() { echo "$os"; }
hostname() { echo "$host"; }
dirname() { echo .; }
stop() { echo "selected=$profile"; exit 0; }
sudo() { stop; }
git() { stop; }
source ./bootstrap.sh
PROBE
)
for pair in Darwin:mac-juan:macbook Linux:framearch-juan:framearch Linux:liedelpi:liedelpi; do
    IFS=: read -r os host key <<< "$pair"
    probe "$os" "$host" | grep -Fx "selected=juan@$key"
done
for os in Linux Darwin; do
    if result=$(probe "$os" unknown 2>&1); then echo 'Unknown host accepted' >&2; exit 1; fi
    grep -F 'No automatic Home Manager profile for unknown' <<< "$result"
done
probe Linux renamed juan@framearch | grep -Fx 'selected=juan@framearch'
probe Linux unknown '' 1 | grep -Fx 'selected='
probe Linux unknown '' 0 0 | grep -Fx 'selected='
printf 'Standalone bootstrap target checks passed\n'
