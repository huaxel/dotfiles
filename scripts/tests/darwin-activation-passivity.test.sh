#!/usr/bin/env bash
# The App Store and Homebrew steps run before Home Manager, and an activation
# step that fails (or exits) ends the script. Both are replaced in
# darwin/macbook.nix so a failure is deferred instead: the rest of activation
# applies and the exit trap re-raises it after /run/current-system.
#
# This runs the evaluated fragments against stand-ins for mas, sudo and brew, so
# it proves the behaviour without touching the machine.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
failed=0

if ! command -v nix >/dev/null 2>&1; then
    echo "  ⚠️  nix not installed — skipping darwin activation passivity test"
    exit 0
fi

eval_fragment() {
    (cd "$ROOT" && nix eval --raw ".#darwinConfigurations.macbook.config.$1" 2>/dev/null)
}

pre=$(eval_fragment system.activationScripts.preActivation.text) || {
    echo "  ❌ could not evaluate preActivation"; exit 1;
}
mas=$(eval_fragment system.activationScripts.mas.text) || {
    echo "  ❌ could not evaluate the App Store fragment"; exit 1;
}
homebrew=$(eval_fragment system.activationScripts.homebrew.text) || {
    echo "  ❌ could not evaluate the Homebrew fragment"; exit 1;
}

for fragment in "$pre" "$mas" "$homebrew"; do
    case "$fragment" in
        *'exit 0'*) echo "  ❌ a fragment can still end activation early"; failed=1 ;;
    esac
done
case "$pre" in
    *'trap _dh_deferred_exit EXIT'*) ;;
    *) echo "  ❌ preActivation no longer installs the deferred-failure trap"; failed=1 ;;
esac

# Stand-ins: sudo runs its arguments, brew and mas answer from FAKE_* variables.
# The single-quoted bodies are intentional: the expansion belongs to the
# generated stand-in, not to this script.
# shellcheck disable=SC2016
mkdir -p "$TMP/bin" "$TMP/prefix/bin"
# shellcheck disable=SC2016
printf '#!/bin/sh\nwhile [ "$#" -gt 0 ]; do case "$1" in --*) shift ;; *) break ;; esac; done\nexec "$@"\n' > "$TMP/bin/sudo"
# shellcheck disable=SC2016
printf '#!/bin/sh\nexit "${FAKE_BREW_STATUS:-0}"\n' > "$TMP/prefix/bin/brew"
cat > "$TMP/bin/mas" <<'EOF'
#!/bin/sh
case "$1" in
  list)
    if [ "${FAKE_MAS_SIGNED_IN:-1}" = 0 ]; then
      echo "Error: Not signed in" >&2
      exit 1
    fi
    printf '%s\n' ${FAKE_MAS_INSTALLED:-}
    exit 0 ;;
  install) [ "${FAKE_MAS_INSTALL_STATUS:-0}" = 0 ] || exit 1; exit 0 ;;
  update) exit 0 ;;
esac
exit 0
EOF
chmod +x "$TMP/bin/sudo" "$TMP/prefix/bin/brew" "$TMP/bin/mas"

pre=${pre//\/opt\/homebrew/$TMP/prefix}
homebrew=${homebrew//\/opt\/homebrew/$TMP/prefix}
mas=$(printf '%s\n' "$mas" | sed -E "s#/nix/store/[a-z0-9]+-mas-[^/]+/bin/mas#$TMP/bin/mas#g")

# The script must reach these two markers whatever the earlier steps do.
run_case() {
    local label=$1 expected_status=$2 expected_text=$3
    shift 3
    local script="$TMP/case.sh" out status
    {
        printf '#!/usr/bin/env bash\nset -e\nset -o pipefail\n'
        printf '%s\n' "$pre"
        printf '%s\n' "$mas"
        printf '%s\n' "$homebrew"
        printf 'echo AFTER-HOMEBREW\necho AFTER-HOME-MANAGER\n'
    } > "$script"
    out=$(env "$@" PATH="$TMP/bin:$PATH" bash "$script" 2>&1)
    status=$?
    if [ "$status" -ne "$expected_status" ]; then
        echo "  ❌ $label: exit $status, expected $expected_status"
        printf '%s\n' "$out" | sed 's/^/      /'
        failed=1
        return
    fi
    local marker
    for marker in AFTER-HOMEBREW AFTER-HOME-MANAGER; do
        case "$out" in
            *"$marker"*) ;;
            *) echo "  ❌ $label: activation stopped before $marker"; failed=1; return ;;
        esac
    done
    case "$out" in
        *"$expected_text"*) ;;
        *) echo "  ❌ $label: expected '$expected_text' in the output"
           printf '%s\n' "$out" | sed 's/^/      /'
           failed=1; return ;;
    esac
    echo "  ✅ $label"
}

run_case 'a healthy activation succeeds' 0 'Homebrew bundle' \
    FAKE_MAS_INSTALLED='937984704 1428740565 1423210932 1641944027 1498889644 823766827 497799835' \
    FAKE_BREW_STATUS=0
run_case 'a signed-out App Store still reaches Home Manager' 1 'App Store' \
    FAKE_MAS_SIGNED_IN=0 FAKE_BREW_STATUS=0
run_case 'an uninstallable App Store app is reported, not fatal' 1 'could not install app id' \
    FAKE_MAS_INSTALLED='' FAKE_MAS_INSTALL_STATUS=1 FAKE_BREW_STATUS=0
run_case 'a failed brew bundle still reaches Home Manager' 1 'Homebrew' \
    FAKE_MAS_INSTALLED='937984704 1428740565 1423210932 1641944027 1498889644 823766827 497799835' \
    FAKE_BREW_STATUS=1
run_case 'both failing reports both' 1 'App Store' \
    FAKE_MAS_SIGNED_IN=0 FAKE_BREW_STATUS=1

if [ "$failed" -ne 0 ]; then
    echo "darwin activation passivity test failed"
    exit 1
fi
echo "darwin activation passivity test passed"
