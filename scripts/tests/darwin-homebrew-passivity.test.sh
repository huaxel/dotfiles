#!/usr/bin/env bash
# A failed `brew bundle` must not abort the rest of activation.
#
# nix-darwin runs Homebrew before Home Manager, and any failing activation step
# ends the script. Without this guard a cask that cannot download leaves the
# machine without shell configuration, CLI tools or secrets. The override in
# darwin/macbook.nix captures the bundle output, lets the remaining steps run,
# and re-raises the failure from an EXIT trap, which fires after the
# /run/current-system symlink.
#
# This runs the evaluated fragment against a fake Homebrew prefix, so it proves
# the mechanism without touching the machine: the steps after Homebrew must
# still run, and the script must still exit non-zero.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
failed=0

if ! command -v nix >/dev/null 2>&1; then
    echo "  ⚠️  nix not installed — skipping darwin homebrew activation test"
    exit 0
fi

fragment=$(cd "$ROOT" && nix eval --raw \
    '.#darwinConfigurations.macbook.config.system.activationScripts.homebrew.text' 2>/dev/null) || {
    echo "  ❌ could not evaluate the darwin homebrew activation fragment"
    exit 1
}

for required in 'Homebrew bundle' '_dh_homebrew_failed' 'trap _dh_homebrew_exit EXIT' 'brew bundle'; do
    case "$fragment" in
        *"$required"*) ;;
        *) echo "  ❌ fragment lost its guard: missing '$required'"; failed=1 ;;
    esac
done

# The fragment resolves brew through the PATH it sets, and sudo through the
# inherited PATH. Stand both in so the real ones never run.
mkdir -p "$TMP/prefix/bin" "$TMP/bin"
printf '#!/bin/sh\nexit "${FAKE_BREW_STATUS:-0}"\n' > "$TMP/prefix/bin/brew"
printf '#!/bin/sh\nwhile [ "$#" -gt 0 ]; do case "$1" in --*) shift ;; *) break ;; esac; done\nexec "$@"\n' > "$TMP/bin/sudo"
chmod +x "$TMP/prefix/bin/brew" "$TMP/bin/sudo"
# The generated command hardcodes the real prefix; point it at the stand-in.
fragment=${fragment//\/opt\/homebrew/$TMP/prefix}

run_case() {
    local expected_status=$1 brew_status=$2 label=$3
    local script="$TMP/case.sh" out status
    {
        printf '#!/usr/bin/env bash\nset -e\nset -o pipefail\n'
        printf '%s\n' "$fragment"
        # Two markers: Homebrew is followed by more activation, then Home
        # Manager. Both must print even when the bundle fails.
        printf 'echo AFTER-HOMEBREW\necho AFTER-HOME-MANAGER\nexit 0\n'
    } > "$script"
    out=$(FAKE_BREW_STATUS="$brew_status" PATH="$TMP/bin:$PATH" bash "$script" 2>&1)
    status=$?
    if [ "$status" -ne "$expected_status" ]; then
        echo "  ❌ $label: exit $status, expected $expected_status"
        printf '%s\n' "$out" | sed 's/^/      /'
        failed=1
        return
    fi
    for marker in AFTER-HOMEBREW AFTER-HOME-MANAGER; do
        case "$out" in
            *"$marker"*) ;;
            *) echo "  ❌ $label: activation stopped before $marker"; failed=1; return ;;
        esac
    done
    if [ "$expected_status" -ne 0 ]; then
        case "$out" in
            *'warning: Homebrew bundle failed'*) ;;
            *) echo "  ❌ $label: failure was reported as success"; failed=1; return ;;
        esac
    fi
    echo "  ✅ $label"
}

run_case 0 0 'a successful bundle keeps activation succeeding'
run_case 1 1 'a failed bundle still runs the remaining steps and reports failure'

# The failure must survive a later step's clean exit, and must not upgrade an
# unrelated non-zero exit into a different one.
script="$TMP/mixed.sh"
{
    printf '#!/usr/bin/env bash\nset -e\nset -o pipefail\n'
    printf '%s\n' "$fragment"
    printf 'exit 3\n'
} > "$script"
FAKE_BREW_STATUS=1 PATH="$TMP/bin:$PATH" bash "$script" >/dev/null 2>&1
status=$?
if [ "$status" -eq 3 ]; then
    echo "  ✅ a later non-zero exit is preserved when the bundle also failed"
else
    echo "  ❌ later exit status was $status, expected 3"
    failed=1
fi

if [ "$failed" -ne 0 ]; then
    echo "darwin homebrew activation test failed"
    exit 1
fi
echo "darwin homebrew activation test passed"
