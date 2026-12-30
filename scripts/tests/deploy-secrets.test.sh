#!/usr/bin/env bash
# Exercise deploy-secrets.sh path resolution and no-clobber behavior with stubs.
# No real ciphertext, keys or sops binary are used.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

unset PI_CODING_AGENT_DIR

mkdir -p "$work/bin"
cat >"$work/bin/age" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
# sops decrypt succeeds by emitting a marker derived from the .enc basename.
cat >"$work/bin/sops" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${STUB_SOPS_FAIL:-0}" == "1" ]]; then
    echo "stub decrypt failure" >&2
    exit 1
fi
last=""
for arg in "$@"; do last="$arg"; done
printf 'decrypted:%s\n' "$(basename "$last" .enc)"
EOF
chmod +x "$work/bin/age" "$work/bin/sops"
export PATH="$work/bin:$PATH"

fresh_home() {
    export HOME="$work/home-$1"
    mkdir -p "$HOME/.config/sops/age"
    : >"$HOME/.config/sops/age/keys.txt"
}

make_repo() {
    local repo="$1"
    mkdir -p "$repo/scripts" "$repo/secrets" "$repo/pi/agent"
    cp "$root/scripts/deploy-secrets.sh" "$repo/scripts/"
    : >"$repo/secrets/llama-webui-config.json.enc"
    : >"$repo/secrets/pi-quota-sessions.json.enc"
    : >"$repo/secrets/environment.d.enc"
}

assert_line() {
    if ! grep -Fxq "$2" "$1"; then
        echo "expected '$2' in $1" >&2
        exit 1
    fi
}

# PI_CODING_AGENT_DIR wins over the repo default, and auth/settings get mirrored
# into the default agent dir so tools started without the env var agree.
fresh_home override
repo="$work/repo-override"
make_repo "$repo"
agent="$work/agent-override"
mkdir -p "$agent"
printf '{"settings":1}\n' >"$agent/settings.json"
printf '{"auth":1}\n' >"$agent/auth.json"
PI_CODING_AGENT_DIR="$agent" bash "$repo/scripts/deploy-secrets.sh" >/dev/null 2>&1
assert_line "$agent/quota-sessions.json" "decrypted:pi-quota-sessions.json"
assert_line "$HOME/.config/llama.cpp/webui-config.json" "decrypted:llama-webui-config.json"
assert_line "$HOME/.config/environment.d/99-environment.conf" "decrypted:environment.d"
if [ -e "$HOME/.config/secrets/pi-quota-sessions.json" ]; then
    echo "app secret leaked into generic decrypt dir" >&2
    exit 1
fi
[ "$(readlink "$HOME/.pi/agent/settings.json")" = "$agent/settings.json" ] || {
    echo "settings.json did not link to PI_CODING_AGENT_DIR" >&2
    exit 1
}
[ "$(readlink "$HOME/.pi/agent/auth.json")" = "$agent/auth.json" ] || {
    echo "auth.json did not link to PI_CODING_AGENT_DIR" >&2
    exit 1
}

# Without a PI_CODING_AGENT_DIR override the repo's pi/agent is the destination.
fresh_home default
repo="$work/repo-default"
make_repo "$repo"
bash "$repo/scripts/deploy-secrets.sh" >/dev/null 2>&1
assert_line "$repo/pi/agent/quota-sessions.json" "decrypted:pi-quota-sessions.json"

# A failed decrypt must not truncate an existing destination.
fresh_home fail
repo="$work/repo-fail"
make_repo "$repo"
printf 'keep-me\n' >"$repo/pi/agent/quota-sessions.json"
STUB_SOPS_FAIL=1 bash "$repo/scripts/deploy-secrets.sh" >/dev/null 2>&1
assert_line "$repo/pi/agent/quota-sessions.json" "keep-me"

printf 'deploy-secrets resolved paths and preserved existing secrets.\n'
