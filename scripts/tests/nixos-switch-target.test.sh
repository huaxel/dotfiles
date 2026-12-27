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

expect winx winx "$wsl_kernel" ''
expect winx winx "$wsl_kernel" winx
expect fram fram "$linux_kernel" ''
expect fram fram "$linux_kernel" fram
expect maca-aurora maca-aurora "$linux_kernel" ''
expect maca-aurora maca-aurora "$linux_kernel" maca-aurora
reject winx "$wsl_kernel" fram
reject fram "$linux_kernel" winx
reject maca-aurora "$linux_kernel" fram
reject maca-aurora "$linux_kernel" maca
reject fram "$wsl_kernel" ''
reject winx "$linux_kernel" ''
reject unknown "$linux_kernel" ''
reject fram "$linux_kernel" fram-vm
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
for pair in Darwin:maca:maca Linux:fram:fram Linux:rasp:rasp; do
    IFS=: read -r os host key <<< "$pair"
    probe "$os" "$host" | grep -Fx "selected=juan@$key"
done
for os in Linux Darwin; do
    if result=$(probe "$os" unknown 2>&1); then echo 'Unknown host accepted' >&2; exit 1; fi
    grep -F 'No automatic Home Manager profile for unknown' <<< "$result"
done
probe Linux renamed juan@fram | grep -Fx 'selected=juan@fram'
probe Linux unknown '' 1 | grep -Fx 'selected='
probe Linux unknown '' 0 0 | grep -Fx 'selected='
reject_server_bootstrap() {
    local expected=$1 result
    shift
    if result=$(probe "$@" 2>&1); then
        echo "Workstation bootstrap accepted a Debian server: $*" >&2
        exit 1
    fi
    grep -Fx "Workstation bootstrap is not for Debian server profiles. On the matching server, use: just nix-switch $expected" <<< "$result"
}
for server in acer leno; do
    reject_server_bootstrap "juan@$server" Linux "$server"
    reject_server_bootstrap "juan@$server" Linux "$server" juan@fram
    reject_server_bootstrap "juan@$server" Linux "$server" '' 1
    reject_server_bootstrap "juan@$server" Linux "$server" '' 0 0
    reject_server_bootstrap "juan@$server" Linux renamed "juan@$server"
done
printf 'Standalone bootstrap target checks passed\n'

# Build and switch recipes consume Git's file selection; they must never widen
# it, even on failure. Stop at the first Nix/privileged command, before effects.
(
    runner=$(command -v just)
    mkdir -p "$fixture"/{repo/scripts,repo/nixos,repo/config/environment.d,bin,home}
    cd "$fixture/repo"
    export HOME="$fixture/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
    cp "$root/justfile" .; cp "$selector" scripts/
    git init -q; git add justfile scripts
    git -c core.hooksPath=/dev/null -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm base
    printf 'staged\n' >partial; git add partial; printf 'working copy\n' >partial
    printf 'selected\n' >'nixos/new module.nix'; git add -N -- 'nixos/new module.nix'
    touch 'nixos/local scratch' 'config/environment.d/local-only.conf'
    git ls-files --stage -z >"$fixture/before"
    for tool in bash git tr xargs; do ln -s "$(command -v "$tool")" "$fixture/bin/$tool"; done
    # `just` translates shebang interpreters through cygpath on Windows, so the
    # stripped PATH below needs it too or every shebang recipe is refused.
    # On MSYS `just` resolves the recipe shebang through cygpath and env.exe,
    # which the fixture's stripped PATH cannot supply; append only their
    # directory, behind the fixture, so the stubs still shadow anything real.
    probe_path="$fixture/bin"
    if cyg=$(command -v cygpath 2>/dev/null); then probe_path="$probe_path:$(dirname "$cyg")"; fi
    cat >"$fixture/bin/nix" <<'STUB'
#!/bin/sh
printf '%s\n' "${0##*/}" >"$STOP"
exit 61
STUB
    ln -s nix "$fixture/bin/sudo"; ln -s nix "$fixture/bin/nix-store"
    printf '#!/bin/sh\necho fram\n' >"$fixture/bin/hostname"
    printf '#!/bin/sh\necho 6.18.1\n' >"$fixture/bin/uname"
    chmod +x "$fixture/bin/"{nix,hostname,uname}
    probe_index() {
        local expected=$1; shift
        : >"$fixture/stop"
        if PATH="$probe_path" STOP="$fixture/stop" NIX_SWITCH_NIXOS_MARKER="$fixture/no-marker" \
            "$runner" "$@" >"$fixture/output" 2>&1; then echo "Unexpected success: $*" >&2; exit 1; fi
        [[ $(cat "$fixture/stop") == "$expected" ]] || { cat "$fixture/output" >&2; exit 1; }
        git ls-files --stage -z | cmp - "$fixture/before" || { echo "$* changed Git's input selection" >&2; exit 1; }
    }
    probe_index nix nixos-build fram
    probe_index nix nixos-vm
    probe_index nix nix-switch juan@fram
    if [[ -e /run/current-system ]]; then probe_index sudo nixos-switch fram; else
        probe_index '' nixos-switch fram
        grep -Fq 'No running NixOS system' "$fixture/output"
    fi
)
printf 'Nix recipes preserved explicit Git inputs and partial staging\n'
