#!/usr/bin/env bash
# Real Git, hook, SOPS and age; only generated keys and fixture plaintexts.
set -euo pipefail
umask 077
root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" XDG_CONFIG_HOME="$work/home/.config" SOPS_AGE_KEY_FILE="$work/age-key" GIT_CONFIG_NOSYSTEM=1
unset SOPS_AGE_KEY SOPS_AGE_KEY_CMD GIT_INDEX_FILE GIT_DIR GIT_WORK_TREE GIT_CONFIG_GLOBAL PI_CODING_AGENT_DIR
mkdir -p "$HOME/.config/environment.d" "$HOME/.config/llama.cpp" "$HOME/dotfiles/pi/agent" "$work/repo/"{.githooks,secrets,scripts}
cd "$work/repo"
cp "$root/.githooks/pre-commit" .githooks/
cp "$root/scripts/update-secret.py" scripts/
# Keep the hook wired through just: failing checks must still reject a commit.
printf 'check-precommit:\n    @test ! -f reject-commit\n' >justfile
git init -q
git config user.name Fixture; git config user.email fixture@example.invalid
git config core.hooksPath .githooks
age-keygen -o "$SOPS_AGE_KEY_FILE" 2>"$work/keygen.log"
printf 'creation_rules:\n  - path_regex: secrets.*$\n    age: %s\n' "$(age-keygen -y "$SOPS_AGE_KEY_FILE")" >.sops.yaml
names=(environment.d llama-webui-config.json pi-quota-sessions.json)
live=("$HOME/.config/environment.d/99-environment.conf" "$HOME/.config/llama.cpp/webui-config.json" "$HOME/dotfiles/pi/agent/quota-sessions.json")
for i in 0 1 2; do
    file="secrets/${names[i]}.enc"
    if [[ $i = 0 ]]; then printf 'FOO=fixture-old\n  BAR=two\n# OLD=off\n'; else printf '{"fixture":"old"}\n'; fi |
        sops encrypt --input-type binary --output-type binary --filename-override "$file" >"$work/ciphertext"
    mv "$work/ciphertext" "$file"
done
git add .; git commit -qm initial
# All three live files differ; an unrelated commit must still equal the index.
printf 'FOO=fixture-new\nBAR=two\nOLD=on\nEXTRA=added\n' >"${live[0]}"
printf '{"fixture":"new"}\n' | tee "${live[1]}" >"${live[2]}"
printf 'ordinary change\n' >note; git add note
want=$(git write-tree)
touch reject-commit
if git commit -qm rejected 2>"$work/hook.log"; then echo 'Failing hook checks were ignored'; exit 1; fi
rm reject-commit
git commit -qm ordinary
test "$(git rev-parse 'HEAD^{tree}')" = "$want"
git diff --exit-code -- secrets

# Native Python on Windows takes its home from USERPROFILE, not HOME, and MSYS
# paths such as /tmp/... mean nothing to it, so hand it the Windows form.
winpath() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
update() { HOME="$(winpath "$HOME")" python3 scripts/update-secret.py "$@"; }
refuse() { if update "$@" >"$work/refusal" 2>&1; then echo "Unexpected success: $*" >&2; exit 1; fi; }
file=secrets/environment.d.enc
update environment.d >"$work/report"
for message in 'changed: FOO' 're-enabled: OLD' 'added: EXTRA'; do grep -Fxq "$message" "$work/report"; done
if grep -Fq fixture-new "$work/report"; then echo 'Value leaked into output'; exit 1; fi
test "$(git diff --name-only)" = "$file"
test "$(git write-tree)" = "$want"
sops --decrypt "$file" | cmp - "${live[0]}"
new_blob=$(git hash-object "$file")
update environment.d; test "$(git hash-object "$file")" = "$new_blob"
printf 'FOO=replaced\n' >"${live[0]}"; refuse environment.d; grep -Fq 'pending edits' "$work/refusal"
test "$(git hash-object "$file")" = "$new_blob"
git add "$file"; staged=$(git write-tree)
refuse environment.d; grep -Fq 'pending edits' "$work/refusal"
test "$(git write-tree)" = "$staged"; test "$(git hash-object "$file")" = "$new_blob"
git commit -qm 'explicit update'
printf 'FOO=fixture-new\n#BAR=two\n' >"${live[0]}"; refuse environment.d
grep -Fxq 'removed: EXTRA, OLD' "$work/refusal"; grep -Fxq 'commented: BAR' "$work/refusal"
test "$(git hash-object "$file")" = "$new_blob"
SOPS_AGE_KEY_FILE="$work/absent" refuse --allow-key-drop environment.d
test "$(git hash-object "$file")" = "$new_blob"
mv .sops.yaml "$work/config.yaml"
refuse --allow-key-drop environment.d
test "$(git hash-object "$file")" = "$new_blob"
mv "$work/config.yaml" .sops.yaml
update --allow-key-drop environment.d
sops --decrypt "$file" | cmp - "${live[0]}"
# PI_CODING_AGENT_DIR moves the deployed pi agent dir; the source must follow it.
agentdir="$work/agent"
mkdir -p "$agentdir"
printf '{"fixture":"override"}\n' >"$agentdir/quota-sessions.json"
PI_CODING_AGENT_DIR="$agentdir" update pi-quota-sessions.json
sops --decrypt secrets/pi-quota-sessions.json.enc | cmp - "$agentdir/quota-sessions.json"
git checkout -- secrets/pi-quota-sessions.json.enc
for i in 1 2; do update "${names[i]}"; sops --decrypt "secrets/${names[i]}.enc" | cmp - "${live[i]}"; done
refuse ../other
refuse environment.d pi-quota-sessions.json
git diff --cached --exit-code
printf 'Ordinary commit preserved its staged tree; explicit updates passed scope, round-trip and key-set checks.\n'
