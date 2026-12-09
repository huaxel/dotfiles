# ────────────────────────────────────────────────────────
# Local CI for ~/dotfiles
# Fast, self-contained, zero-dependency-on-GitHub-Actions.
# Requires: just (already installed), sops, age.
# Optional: shellcheck (brew/cargo install shellcheck),
#           deno (for TS type-checking).
# ────────────────────────────────────────────────────────

set positional-arguments := true
set shell := ["bash", "-uc"]

dotfiles-dir := `git rev-parse --show-toplevel 2>/dev/null || echo "."`

# ──────────── Installation ────────────

# Install missing CI tools (no sudo needed)
install:
    #!/usr/bin/env bash
    echo "=== Installing local CI tooling ==="
    if ! command -v shellcheck &>/dev/null; then
        if command -v cargo &>/dev/null; then
            echo "  Installing shellcheck via cargo..."; cargo install shellcheck
        elif command -v brew &>/dev/null; then
            echo "  Installing shellcheck via brew..."; brew install shellcheck
        else
            echo "  ⚠️  Install shellcheck manually: cargo install shellcheck"
        fi
    else
        echo "  ✅ shellcheck already installed"
    fi
    if ! command -v taplo &>/dev/null && command -v cargo &>/dev/null; then
        echo "  Installing taplo (TOML linter)..."
        cargo install taplo-cli 2>/dev/null || echo "  ⚡ taplo install skipped"
    fi
    echo "✓ CI tooling ready"

# Regenerate Nushell shell integrations (starship/atuin/zoxide/fzf)
# after installing or upgrading those tools.
nushell-setup:
    @if [ -x scripts/setup-nushell.sh ]; then bash scripts/setup-nushell.sh; else echo "  ⚠️  scripts/setup-nushell.sh not found"; exit 1; fi

# ──────────── Check recipes ────────────

# Run ALL checks (the full trusted CI pipeline, including SOPS decryption).
#
# Dependencies run in parallel: they are independent by construction, and the
# serial version spent ~60s to do ~15s of work in the longest chain. Output of
# concurrent checks interleaves; each one still prints its own header, and any
# failure fails the run.
[parallel]
ci: check-agents check-pi-settings check-qmd check-eventlog check-skills check-memory check-desktop check-rex check-sh check-ts test-pi-extensions check-recovery check-git-sweep check-windows check-nixos-switch check-macos check-secrets check-secret-history check-gitignore check-templates check-brewfile check-nu check-env-parity check-nix check-nix-contract
    @echo ""
    @echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    @echo "  🟢  All CI checks passed!  🟢"
    @echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# Exercise the Linux qmd launcher without models, databases, or credentials.
check-qmd:
    python3 scripts/tests/qmd-launcher.test.py

# Install or upgrade qlix from PyPI.
install-qlix:
    uv tool install --upgrade --python 3.12 "qlix[browser,direct]"

# Verify wiring only; Qlik broker tests run in the standalone package.
check-qlik:
    qlix --version
    qlix connections >/dev/null

# The transcript index is what resolves a memory entry's [session-id]. A silent
# regression there yields confident false negatives, so it runs on every gate.
check-eventlog:
    python3 pi/agent/scripts/eventlog selftest
# Verify the vendored Rex picker without touching the live server or worktrees.
check-rex:
    #!/usr/bin/env bash
    set -euo pipefail
    for tool in luajit wt jq; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            echo "Skipping Rex picker tests: $tool missing (use nix develop .#ci)"
            exit 0
        fi
    done
    for test in config/rex/dotfiles-worktrunk/test/*_test.lua; do
        luajit "$test"
    done
    bash scripts/tests/rex-worktrunk.test.sh

# Public/fork-safe variant: full gate, but validate only encrypted metadata.
[parallel]
ci-public: check-agents check-pi-settings check-qmd check-eventlog check-skills check-memory check-desktop check-rex check-sh check-ts test-pi-extensions check-recovery check-git-sweep check-windows check-nixos-switch check-macos check-secrets-structure check-secret-history check-gitignore check-templates check-brewfile check-nu check-env-parity check-nix check-nix-contract
    @echo ""
    @echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    @echo "  🟢  All secret-free CI checks passed!  🟢"
    @echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# Alias: `just check` = `just ci`
check: ci

# CI for automation/fresh hosts: fail instead of silently skipping unavailable tools.
ci-strict:
    #!/usr/bin/env bash
    set -euo pipefail
    missing=()
    for tool in shellcheck deno sops nu nix npm node bun rsync python3 luajit wt jq; do
        command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
    done
    if [ "${#missing[@]}" -gt 0 ]; then
        echo "❌ Missing required CI tools: ${missing[*]}"
        exit 1
    fi
    exec just ci

# Validate skill metadata and bundled resources without running skill code.
check-skills:
    python3 scripts/tests/check-skills.test.py
    python3 scripts/tests/skill-bundle.test.py
    python3 scripts/tests/skill-eval.test.py
    node --check scripts/skill_eval_pi.mjs
    node --test scripts/tests/skill-eval-adapter.test.mjs
    python3 scripts/tests/check-qlix-wiring.test.py
    python3 scripts/check_skills.py --pinned

# Exercise deletion-aware memory sync in disposable local repositories only.
check-memory:
    #!/usr/bin/env bash
    # Every suite is isolated (own temp dir or PI_MEMORY_DIR), so they run at
    # once: 8 sequential python starts cost ~25s for ~4s of work.
    set -uo pipefail
    echo "=== Memory ==="
    read -r -a suites <<<"${CHECK_MEMORY_SUITES:-memory-merge memory-privacy memory-mcp memory-apply memory-wiki memory-identity memory-migration memory-identity-drift}"
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    pids=(); names=()
    for name in "${suites[@]}"; do
        ( python3 "scripts/tests/$name.test.py" >"$tmp/$name.log" 2>&1; echo $? >"$tmp/$name.rc" ) &
        pids+=("$!"); names+=("$name")
    done
    failures=0
    for index in "${!pids[@]}"; do
        wait "${pids[index]}" || true
        name="${names[index]}"
        rc=$(cat "$tmp/$name.rc" 2>/dev/null || echo 1)
        if [ "$rc" -eq 0 ]; then
            echo "  ✅ $name"
        else
            failures=$((failures + 1))
            echo "  ❌ $name"
            tail -25 "$tmp/$name.log" | sed 's/^/     /'
        fi
    done
    echo "  ${#suites[@]} memory suites, $failures failed"
    if [ "$failures" -ne 0 ]; then exit 1; fi

# Register the read-only memory MCP server with installed harnesses.
install-memory-mcp *ARGS:
    bash scripts/install-memory-mcp.sh {{ARGS}}

# Report machine-local skill copies without replacing overrides.
doctor-skills:
    python3 scripts/check_skills.py --local --pinned

# ── Shell scripts ──

# Check desktop helpers without opening a lock screen.
check-desktop:
    python3 scripts/tests/desktop-lock.test.py
    python3 scripts/tests/gather-workspaces.test.py

# Lint all shell scripts with ShellCheck
# Excludes: node_modules (npm deps), pi/agent/npm/node_modules (Pi npm deps),
#           pi/agent/install, pi/agent/git, pi_npm/node_modules,
#           and Windows .bat-styled .sh files
check-sh:
    #!/usr/bin/env bash
    # ShellCheck is CPU-bound and per-file independent: fan out over the file
    # list instead of walking it serially (~10s -> ~2s on this tree).
    set -uo pipefail
    echo "=== ShellCheck ==="
    if ! command -v shellcheck &>/dev/null; then
        if [ "${CI:-}" = "true" ]; then echo "  ❌ shellcheck required in CI"; exit 1; fi
        echo "  ⚠️  shellcheck not installed — run 'just install' first"
        echo "  ⚡ Skipping shell check"
        exit 0
    fi
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    find . \( -path ./node_modules -o -path ./pi/agent/npm/node_modules -o -path ./pi/agent/install -o -path ./pi/agent/git -o -path ./pi_npm/node_modules -o -path ./.git -o -path './~' \) -prune -o -type f \( -name '*.sh' -o -name '*.bash' -o -path './bin/pi' -o -path './bin/qmd' -o -path './bin/codex-rex' \) -print 2>/dev/null | sort >"$tmp/files" || true

    check_one() {
        local f="$1"
        # Skip Windows batch files masquerading as .sh
        if grep -q '%~dp0\|%ERRORLEVEL%\|^@echo\|^rem ' "$f" 2>/dev/null; then return 0; fi
        # Skip Markdown skill templates stored with a .sh suffix
        if head -n 1 "$f" | grep -qx -- '---'; then return 0; fi
        if shellcheck -x -s bash "$f" 2>/dev/null; then echo ok; else echo "FAIL $f"; fi
    }
    export -f check_one
    scanned=$(wc -l <"$tmp/files")
    # GNU xargs supports -d; BSD/macOS does not, and silently reporting "0
    # checked" would weaken the gate there, so probe and fall back to serial.
    if printf 'probe\n' | xargs -d '\n' -n1 true >/dev/null 2>&1; then
        xargs -d '\n' -P "${CHECK_SH_JOBS:-8}" -n1 bash -c 'check_one "$1"' _ <"$tmp/files" >"$tmp/results" 2>&1 || true
    else
        while IFS= read -r f; do check_one "$f"; done <"$tmp/files" >"$tmp/results" 2>&1 || true
    fi

    count=$(grep -c '^ok$' "$tmp/results" || true)
    errors=$(grep -c '^FAIL ' "$tmp/results" || true)
    grep '^FAIL ' "$tmp/results" | sed 's/^FAIL /  ❌ /' | head -20 || true
    echo "  Scanned $scanned files, checked $count shell scripts"
    if [ "$count" -eq 0 ] && [ "$scanned" -gt 0 ]; then echo "  ❌ no file was checked (xargs/shellcheck failure?)"; exit 1; fi
    if [ "$errors" -gt 0 ]; then echo "  ❌ $errors files have issues"; exit 1; fi
    echo "  ✅ All shell scripts pass ShellCheck"

# ── TypeScript ──

# Syntax-check and lint Pi extension TypeScript files with deno
check-ts:
    #!/usr/bin/env bash
    echo "=== TypeScript (pi/agent/extensions) ==="
    if ! command -v deno &>/dev/null; then
        if [ "${CI:-}" = "true" ]; then echo "  ❌ deno required in CI"; exit 1; fi
        echo "  ⚠️  deno not installed — skipping"
        exit 0
    fi
    errors=0; count=0; lint_errors=0
    TOPDIR="pi/agent/extensions"
    # Collect every extension source, including nested package files.
    all_files=$(find "$TOPDIR" -type f -name '*.ts' -print | sort)
    for f in $all_files; do
        count=$((count + 1))
        # Strong check: full type-checking
        # Some files import pi-internal packages unavailable standalone,
        # so fall back gracefully to syntax-only validation.
        if deno check "$f" 2>/dev/null; then
            : # full type check passed
        else
            # Fall back: ensure at least syntax is valid
            if deno check --no-remote --no-npm "$f" 2>/dev/null; then
                : # remote-free type check passed
            else
                # Last resort: syntax-only check
                if deno eval "import 'file://$(realpath "$f")'" 2>&1 | grep -q 'SyntaxError'; then
                    echo "  ❌ $f has syntax errors"
                    deno eval "import 'file://$(realpath "$f")'" 2>&1 | sed 's/^/    /'
                    errors=$((errors + 1))
                    continue
                fi
            fi
        fi
        # Lint check (catches unused vars, style issues)
        lint_out=$(deno lint "$f" 2>&1 || true)
        if echo "$lint_out" | grep -q "error"; then
            echo "  ⚠️  $f has lint issues"
            echo "$lint_out" | grep "error" | sed 's/^/    /'
            lint_errors=$((lint_errors + 1))
        fi
    done
    echo "  Checked $count TypeScript files"
    if [ "$errors" -gt 0 ]; then echo "  ❌ $errors files have syntax errors"; exit 1; fi
    if [ "$lint_errors" -gt 0 ]; then
        echo "  ⚠️  $lint_errors files have lint warnings (not blocking)"
    fi
    echo "  ✅ All TypeScript files pass"

# Re-apply machine-local Pi settings from pi/agent/settings.local.json.
# The clean filter strips local-path packages and machine ids from commits, so
# a git pull that rewrites settings.json quietly removes them (and git diff
# stays empty). Run this after such a pull, or let check-pi-settings tell you.
pi-settings-merge:
    node scripts/pi-settings-merge.mjs

# The gate for machine-local Pi settings: everything settings.local.json expects
# is actually in settings.json, and the merge contract holds.
check-pi-settings:
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{dotfiles-dir}}"
    echo "=== Pi machine-local settings ==="
    node scripts/pi-settings-merge.mjs --check
    node --test scripts/tests/pi-settings-merge.test.mjs 2>&1 | tail -6

# Sync pi extensions from the dotfiles repo to the auto-discovery dir
# (~/.pi/agent/extensions). Run after changing pi/agent/extensions/*.ts,
# or call just ci afterwards to re-lint.
pi-sync-extensions:
    #!/usr/bin/env bash
    set -euo pipefail
    src="pi/agent/extensions"
    dst="$HOME/.pi/agent/extensions"
    # If $dst is a symlink back into the dotfiles tree, the files are already
    # live there; cp would fail with "are the same file". Compare physical
    # paths and no-op instead.
    src_real=$(cd "$src" && pwd -P)
    if [ -e "$dst" ] || [ -L "$dst" ]; then
        dst_real=$(cd "$dst" 2>/dev/null && pwd -P || true)
        if [ -n "$dst_real" ] && [ "$dst_real" = "$src_real" ]; then
            echo "  ↪ $dst already points at $src — extensions are live, nothing to sync"
            exit 0
        fi
    fi
    mkdir -p "$dst"
    synced=0
    for f in "$src"/*.ts; do
        name=$(basename "$f")
        cp "$f" "$dst/$name"
        echo "  ✅ $name"
        synced=$((synced + 1))
    done
    echo "Synced $synced extensions to $dst (reload pi with /reload to pick them up)"

# Test the tracked Pi extensions (pi/agent/extensions/*.test.mjs).
# Published Pi packages live in ~/projects/pi-extensions and are tested there.
test-pi-extensions:
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{dotfiles-dir}}"
    python3 scripts/tests/pi-npm-patches.test.py
    # Pi extension tests resolve agent internals via pi-resolve-hook.mjs:
    # managed install first, then the global npm agent. Without either,
    # skip locally but fail in CI (the workflow installs the pinned agent).
    pi_root=""
    for d in pi/agent/install/releases/*/node_modules/@earendil-works/pi-coding-agent; do
        if [ -f "$d/package.json" ]; then pi_root="$d"; break; fi
    done
    if [ -z "$pi_root" ]; then
        global_root="$(npm root -g 2>/dev/null || true)/@earendil-works/pi-coding-agent"
        if [ -f "$global_root/package.json" ]; then pi_root="$global_root"; fi
    fi
    if [ -z "$pi_root" ]; then
        if [ "${CI:-}" = "true" ]; then echo "  ❌ no Pi agent found in CI"; exit 1; fi
        echo "  ⚠️  no Pi agent installed — skipping pi package tests"
        exit 0
    fi
    node --test pi/agent/extensions/context-file-dedup.test.mjs
    node pi/agent/extensions/git-interceptor.test.mjs
    node pi/agent/extensions/skills-drift.test.mjs
    node pi/agent/extensions/harness.test.mjs
    # The todo tool ships from the GitHub-managed Pi package; run its suite when synced.
    if [ -f "pi/agent/git/github.com/huaxel/pi-todos/todos.test.mjs" ]; then node --import ./scripts/tests/register-pi-resolver.mjs "pi/agent/git/github.com/huaxel/pi-todos/todos.test.mjs"; else echo "  ⚠️  pi-todos package not synced — skipping its tests (run pi update --extensions)"; fi

# Verify workstation backup/restore behavior with isolated fixtures.
check-recovery:
    bash scripts/tests/recovery-scripts.test.sh
    python3 scripts/tests/codex-rex.test.py

# Verify branch retirement keeps checked-out branches and moved tips.
check-git-sweep:
    bash scripts/tests/git-sweep.test.sh

# Link writable OmniWM Luau settings to this checkout after switching Home Manager.
link-omniwm-config:
    #!/usr/bin/env bash
    set -euo pipefail
    repo="$(pwd -P)/config-macos/omniwm"
    live="${XDG_CONFIG_HOME:-$HOME/.config}/omniwm"
    files=(settings.luau shell/shell.luau)
    for file in "${files[@]}"; do
        if [[ ! -f "$repo/$file" || -L "$repo/$file" || ! -w "$repo/$file" ]]; then
            echo "Expected a writable regular file: $repo/$file" >&2
            exit 1
        fi
    done
    if [[ -L "$live" ]]; then
        [[ "$(readlink "$live")" == "$repo" ]] && exit 0
        echo "Refusing to replace existing directory link: $live" >&2
        exit 1
    fi
    for file in "${files[@]}"; do
        if [[ -L "$live/$file" ]]; then
            echo "Remove Home Manager ownership first: $live/$file is still a symlink" >&2
            exit 1
        fi
        if [[ -e "$live/$file" ]] && ! cmp -s "$live/$file" "$repo/$file"; then
            echo "Compare and reconcile $live/$file with $repo/$file before linking" >&2
            exit 1
        fi
    done
    mkdir -p "$(dirname "$live")"
    backup=''
    if [[ -d "$live" ]]; then
        # Keep shell assets in place after the link; retain all original files in the backup.
        rsync -a --ignore-existing --exclude='.git' --exclude='/.gitignore' \
            --exclude='.DS_Store' --exclude='*.hm-backup' --exclude='/settings.toml*' \
            --exclude='/shell/shell.toml' --exclude='/shell/default/shell.toml' \
            --exclude='/settings.luau' --exclude='/shell/shell.luau' "$live/" "$repo/"
        backup=$(mktemp -d "$live.backup.XXXXXX")
        mv "$live" "$backup/omniwm"
    fi
    if ! ln -s "$repo" "$live"; then
        if [[ -n "$backup" && ! -e "$live" && ! -L "$live" ]]; then
            mv "$backup/omniwm" "$live"
        fi
        exit 1
    fi
    echo "Linked $live -> $repo"
    if [[ -n "$backup" ]]; then echo "Original config backed up to $backup/omniwm"; fi

# Validate macOS provisioning safety on every platform.
check-macos:
    python3 scripts/tests/macos-config.test.py
    luau scripts/tests/omniwm-config.test.luau

# Validate Windows/WSL deployment invariants on any platform. When pwsh is
# installed, also parse every tracked PowerShell source with its native AST.
check-windows:
    #!/usr/bin/env bash
    set -euo pipefail
    python3 scripts/tests/windows-wsl-config.test.py
    python3 scripts/tests/compact-wsl.test.py
    if command -v pwsh >/dev/null 2>&1; then
        pwsh -NoProfile -Command '$failed=$false; $sources = git ls-files -- "*.ps1"; if($LASTEXITCODE -ne 0){exit 1}; $sources | ForEach-Object { $tokens=$null; $errors=$null; [void][System.Management.Automation.Language.Parser]::ParseFile((Join-Path (Get-Location) $_),[ref]$tokens,[ref]$errors); if($errors.Count){$failed=$true; $errors | ForEach-Object { Write-Error ("{0}: {1}" -f $_.Extent.File,$_.Message) }} }; if($failed){exit 1}'
        echo "  ✅ PowerShell sources parse"
        pwsh -NoProfile -NonInteractive -File scripts/tests/windows-gitconfig.test.ps1
        pwsh -NoProfile -NonInteractive -File scripts/tests/windows-links.test.ps1
        pwsh -NoProfile -NonInteractive -File scripts/tests/compact-wsl.test.ps1
    else
        echo "  ⚠️  pwsh unavailable — static Windows checks passed; AST parse skipped"
    fi

# Test host selection without running any privileged command.
check-nixos-switch:
    bash scripts/tests/nixos-switch-target.test.sh

# Check mounted destination, encryption, keys, capacity, and session size.
backup-preflight volume="/Volumes/KingstonPhotos":
    BACKUP_VOLUME="{{volume}}" BACKUP_PREFLIGHT_ONLY=1 bash scripts/backup-to-kingston.sh

# Create a verified workstation backup on an encrypted mounted destination.
backup-workstation volume="/Volumes/KingstonPhotos":
    BACKUP_VOLUME="{{volume}}" bash scripts/backup-to-kingston.sh

# ── Secrets ──

# Scan full commit history for secrets. The pre-commit hook only scans staged
# changes, so anything committed with --no-verify (or before the hook existed)
# is invisible to it. Config lives in .gitleaks.toml.
check-secret-history:
    #!/usr/bin/env bash
    echo "=== Secret History ==="
    if ! command -v gitleaks &>/dev/null; then
        echo "  ⚠️  gitleaks not installed — skipping history scan"
        echo "      install: brew install gitleaks"
        exit 0
    fi
    if ! git rev-parse --git-dir &>/dev/null; then echo "  ⚠️  Not a git repo — skipping"; exit 0; fi
    # Local refs only: remote-tracking branches are stale mirrors of what is
    # already published, and a mirror we do not control must not fail the gate.
    if ! out=$(gitleaks detect --no-banner --redact --config .gitleaks.toml --log-opts="--branches --tags HEAD" 2>&1); then
        echo "$out" | tail -30 | sed 's/^/    /'
        echo "  ❌ gitleaks found potential secrets in history"
        exit 1
    fi
    echo "  ✅ gitleaks full-history scan clean"

# Validate encrypted recipient metadata without decrypting payloads or reading age keys.
check-secrets-structure:
    python3 scripts/tests/check-secrets-recipients.test.py
    python3 scripts/check-secrets-recipients.py --labels .sops.yaml secrets/*.enc

# Verify encrypted secrets are consistent with current sops config
check-secrets:
    #!/usr/bin/env bash
    echo "=== Secrets ==="
    if ! command -v sops &>/dev/null; then if [ "${CI:-}" = "true" ]; then echo "  ❌ sops required in CI"; exit 1; fi; echo "  ⚠️  sops not installed — skipping"; exit 0; fi
    # sops on Windows does not auto-detect ~/.config/sops/age/keys.txt, so make
    # the same explicit default scripts/deploy-secrets.ps1 uses; without it
    # every file reports a bogus "key mismatch".
    if [ -z "${SOPS_AGE_KEY_FILE:-}" ] && [ -f "$HOME/.config/sops/age/keys.txt" ]; then export SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/keys.txt"; fi
    errors=0; count=0
    for f in secrets/*.enc; do
        [ -f "$f" ] || continue
        count=$((count + 1))
        if ! sops --decrypt "$f" >/dev/null 2>/dev/null; then
            echo "  ❌ $f cannot be decrypted (key mismatch?)"
            errors=$((errors + 1))
        fi
    done
    echo "  Checked $count encrypted secrets"
    if [ "$errors" -gt 0 ]; then echo "  ❌ $errors secrets have issues"; exit 1; fi
    echo "  ✅ All secrets decryptable"
    # The pre-commit hook's key-set guard: one host's plaintext must not delete
    # or comment out keys the shared .enc carries for every other machine.
    if ! bash scripts/tests/pre-commit-secrets-guard.test.sh; then errors=$((errors + 1)); fi
    # Recipient parity (.sops.yaml vs each .enc) plus label coverage
    # (every recipient documented in a `#` comment; UNCONFIRMED warns only).
    if ! python3 scripts/check-secrets-recipients.py --labels .sops.yaml secrets/*.enc; then
        errors=$((errors + 1))
    fi
    if [ "$errors" -gt 0 ]; then echo "  ❌ $errors secrets issues found"; exit 1; fi
    if command -v yq &>/dev/null; then
        if yq . .sops.yaml >/dev/null 2>&1; then
            echo "  ✅ .sops.yaml is valid YAML"
        else
            echo "  ❌ .sops.yaml parse error"; exit 1
        fi
    elif command -v python3 &>/dev/null && python3 -c "import yaml" >/dev/null 2>&1; then
        if python3 -c "import yaml; yaml.safe_load(open('.sops.yaml'))" 2>/dev/null; then
            echo "  ✅ .sops.yaml is valid YAML"
        else
            echo "  ❌ .sops.yaml parse error"; exit 1
        fi
    elif command -v ruby &>/dev/null; then
        if ruby -e 'require "yaml"; YAML.safe_load_file(ARGV.fetch(0), permitted_classes: [], aliases: false)' .sops.yaml 2>/dev/null; then
            echo "  ✅ .sops.yaml is valid YAML"
        else
            echo "  ❌ .sops.yaml parse error"; exit 1
        fi
    else
        echo "  ⚠️  No YAML parser available — skipping .sops.yaml syntax check"
    fi
    if [ -f secrets/README.md ]; then echo "  ✅ secrets/README.md present"; fi

# ── Git hygiene ──

# Check gitignore cleanliness — no tracked files that gitignore says to ignore
check-gitignore:
    #!/usr/bin/env bash
    echo "=== Git Hygiene ==="
    if ! git rev-parse --git-dir &>/dev/null; then echo "  ⚠️  Not a git repo — skipping"; exit 0; fi
    stale=$(git ls-files -ci --exclude-standard 2>/dev/null)
    if [ -n "$stale" ]; then
        echo "  ⚠️  Stale tracked files (should be in .gitignore):"
        echo "$stale" | sed 's/^/    /'
        echo "  🔧  Run 'just fix-gitignore' to remove from tracking"
    else
        echo "  ✅ No stale tracked files"
    fi
    bad=$(git diff --check HEAD 2>/dev/null || true)
    if [ -n "$bad" ]; then echo "  ⚠️  Whitespace issues:"; echo "$bad" | sed 's/^/    /'; fi
    committed_secrets=$(git ls-files 'secrets/*' 2>/dev/null | grep -v '\.enc$' | grep -v '\.gitkeep' | grep -v 'README.md' || true)
    if [ -n "$committed_secrets" ]; then
        echo "  ❌ Unencrypted secrets tracked in git:"
        echo "$committed_secrets" | sed 's/^/    /'
        exit 1
    fi
    echo "  ✅ No unencrypted secrets in git"

# ── Template syntax ──

# Check template markers used by the model and Starship renderers
check-templates:
    #!/usr/bin/env bash
    echo "=== Templates ==="
    errors=0
    for f in starship.toml llama-models.ini; do
        if [ ! -f "$f" ]; then continue; fi
        b_open=$(grep -o '{' "$f" 2>/dev/null | wc -l | tr -d ' ')
        b_close=$(grep -o '}' "$f" 2>/dev/null | wc -l | tr -d ' ')
        b_pairs=$((b_open / 2))
        if [ "$b_open" -ne "$b_close" ]; then
            echo "  ❌ $f: $b_open brace-opens vs $b_close brace-closes"
            errors=$((errors + 1))
        else
            echo "  ✅ $f: $b_pairs template expression(s), balanced"
        fi
    done
    if [ "$errors" -gt 0 ]; then echo "  ❌ $errors template files have issues"; exit 1; fi
    if [ -x scripts/render-llama-models.sh ]; then
        rendered_tmp=$(mktemp -d)
        trap 'rm -rf "$rendered_tmp"' EXIT
        for platform in linux macos windows; do
            scripts/render-llama-models.sh "$platform" /tmp/models "$rendered_tmp/$platform.ini" >/dev/null
            if grep -q '[{}]' "$rendered_tmp/$platform.ini"; then
                echo "  ❌ $platform model router still has template markers"
                exit 1
            fi
        done
        rm -rf "$rendered_tmp"
        trap - EXIT
        echo "  ✅ Model renderer selects clean platform branches"
    fi
    echo "  ✅ All templates balanced"

# ── Nushell ──

# Validate Nushell config syntax
check-nu:
    #!/usr/bin/env bash
    echo "=== Nushell Config ==="
    if ! command -v nu &>/dev/null; then
        if [ "${CI:-}" = "true" ]; then echo "  ❌ nu required in CI"; exit 1; fi
        echo "  ⚠️  nu not installed — skipping"
        exit 0
    fi
    errors=0
    for f in config/nushell/env.nu config/nushell/config.nu config/nushell/login.nu; do
        if [ ! -f "$f" ]; then
            echo "  ⚠️  $f missing — skipping"
            continue
        fi
        diagnostics=$(nu --no-config-file --no-history --ide-check 100 "$f" 2>&1 || true)
        if echo "$diagnostics" | grep -q '"severity":"Error"'; then
            echo "  ❌ $f has syntax errors"
            echo "$diagnostics" | sed 's/^/    /' | head -8
            errors=$((errors + 1))
        else
            echo "  ✅ $f parses"
        fi
    done
    if [ "$errors" -gt 0 ]; then echo "  ❌ $errors Nushell config files have issues"; exit 1; fi
    echo "  ✅ All Nushell config files parse"
    # Launch-path cache split: $nu.cache-dir differs between Finder/Rex-spawned
    # and shell-spawned sessions, so one of them can silently lose every
    # integration (see scripts/tests/nushell-cache.test.py).
    if command -v python3 &>/dev/null; then
        python3 scripts/tests/nushell-cache.test.py
    else
        echo "  ⚠️  python3 not installed — skipping nushell cache launch-path tests"
    fi

# Offline deployment and launcher fixtures; never touches the real home.
check-agents:
    python3 scripts/tests/agent-setup.test.py

# Read-only local entrypoint checks; deliberately outside the repository gate.
doctor-agents:
    python3 scripts/agent_setup.py check

# Validate Nushell/Fish literals against the shared environment.d defaults.
check-env-parity:
    python3 scripts/tests/shell-env-parity.test.py

# ── Nix ──

# Validate the Nix flake and build profiles native to this machine.
# Windows uses bootstrap scripts; cross-platform profiles are evaluated but not
# built here because local builders cannot build foreign system derivations.
check-nix:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "=== Nix/Home Manager ==="
    if ! command -v nix &>/dev/null; then
        if [ "${CI:-}" = "true" ]; then echo "  ❌ nix required in CI"; exit 1; fi
        echo "  ⚠️  nix not installed — skipping"
        exit 0
    fi
    # Every step below gates the success banner: scripts/tests/check-nix.test.sh
    # drives this recipe against a stub nix and fails if one can be skipped.
    if ! nix flake check --all-systems --no-build; then
        echo "  ❌ nix flake check failed"
        exit 1
    fi
    # Evaluation coverage for all four systems, without realising the closures:
    # that costs minutes of substitution for Linux outputs this machine can
    # never run, and the native build below is what proves buildability.
    if ! system=$(nix eval --impure --raw --expr 'builtins.currentSystem'); then
        echo "  ❌ could not determine the current system"
        exit 1
    fi
    if [ -z "$system" ]; then
        echo "  ❌ nix reported an empty system; no profile to build"
        exit 1
    fi
    profiles=()
    case "$system" in
        x86_64-linux)
            # nixos-wsl is included: it is the host that runs the Rex server
            # and its systemd user units, so an eval-only pass would not catch a
            # broken activation there.
            profiles=("juan@framearch" "juan@nixos-wsl" "juan@lenovo-lola" "juan@acerpepe")
            ;;
        aarch64-darwin)
            profiles=("juan@macbook")
            ;;
        *)
            echo "  ⚠️  no native Home Manager profile for $system — evaluation only"
            ;;
    esac

    # One invocation for all profiles: nix evaluates the flake once and builds
    # the derivations concurrently, instead of one eval+build per profile.
    if [ "${#profiles[@]}" -gt 0 ]; then
        installables=()
        for profile in "${profiles[@]}"; do
            installables+=(".#homeConfigurations.\"$profile\".activationPackage")
        done
        echo "  Building ${profiles[*]}..."
        if ! nix build "${installables[@]}" --no-link --quiet; then
            echo "  ❌ native Home Manager builds failed"
            exit 1
        fi
    fi
    echo "  ✅ Nix flake checks and native Home Manager builds pass"

# Contract test for check-nix itself: a stub nix proves that each required
# step gates the success banner. Never evaluates the flake or contacts a daemon.
check-nix-contract:
    bash scripts/tests/check-nix.test.sh

# ──────────── Nushell health ────────────

# Full Nushell setup health check: config, integrations, keybindings, aliases.
# Run after tool upgrades or on a new machine.
nu-health:
    #!/usr/bin/env bash
    if [ -x scripts/nu-health.sh ]; then
        scripts/nu-health.sh
    else
        echo "  ⚠️  scripts/nu-health.sh not found"
        exit 1
    fi

# ── Brewfile ──

# Basic Brewfile structure check
check-brewfile:
    #!/usr/bin/env bash
    echo "=== Brewfile ==="
    bf="config/Brewfile"
    if [ ! -f "$bf" ]; then echo "  ⚠️  No Brewfile found"; exit 0; fi
    lines=$(wc -l < "$bf" | tr -d ' ')
    if [ "$lines" -lt 5 ]; then echo "  ❌ Brewfile looks empty or truncated"; exit 1; fi
    echo "  ✅ Brewfile has $lines lines"
    taps=$(grep -c '^tap' "$bf" || true)
    brews=$(grep -c '^brew' "$bf" || true)
    casks=$(grep -c '^cask' "$bf" || true)
    mas=$(grep -c '^mas' "$bf" || true)
    echo "     $taps taps, $brews formulae, $casks casks, $mas mas apps"

# ── Git hooks ──

# Validate all git hook scripts have valid shell syntax
check-hooks:
    #!/usr/bin/env bash
    echo "=== Git Hooks ==="
    errors=0
    for f in .githooks/*; do
        [ -f "$f" ] || continue
        if head -1 "$f" | grep -qE '^#!.*(bash|sh)'; then
            if bash -n "$f" 2>/dev/null; then
                echo "  ✅ $(basename $f) syntax OK"
            else
                echo "  ❌ $(basename $f) has syntax errors"
                errors=$((errors + 1))
            fi
        fi
    done
    if [ "$errors" -gt 0 ]; then exit 1; fi
    echo "  ✅ All hooks valid"

# ──────────── Pre-commit ────────────

# Fast checks that run on every commit (must be <1s)
check-precommit:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "=== Pre-commit Checks ==="
    errors=0
    # 1. Syntax-check any staged .sh files
    while IFS= read -r f; do
        if [ -f "$f" ]; then
            if bash -n "$f" 2>/dev/null; then
                echo "  ✅ $f syntax OK"
            else
                echo "  ❌ $f has shell syntax errors"
                bash -n "$f" 2>&1 | sed 's/^/    /'
                errors=$((errors + 1))
            fi
        fi
    done < <(git diff --cached --name-only --diff-filter=ACM 2>/dev/null | grep -E '\\.(sh|bash)$' || true)
    # 2. Check no staged unencrypted secrets (deletions are fine: removing a
    # sidecar or stray plaintext from the index is the cleanup path)
    staged_secrets=$(git diff --cached --name-only --diff-filter=ACM -- 'secrets/*' 2>/dev/null | grep -v '\.enc$' | grep -v '\.gitkeep' | grep -v 'README.md' || true)
    if [ -n "$staged_secrets" ]; then
        echo "  ❌ Staged unencrypted secrets:"
        echo "$staged_secrets" | sed 's/^/    /'
        errors=$((errors + 1))
    fi
    # 3. Check for merge conflict markers in staged files
    conflicts=$(git diff --cached --name-only -G'^<<<<<<< |^=======$|^>>>>>>>' 2>/dev/null || true)
    if [ -n "$conflicts" ]; then
        echo "  ❌ Merge conflict markers found in:"
        echo "$conflicts" | sed 's/^/    /'
        errors=$((errors + 1))
    fi
    # 4. Syntax-check any staged .nu files (Nushell config)
    if command -v nu >/dev/null 2>&1; then
        while IFS= read -r f; do
            diagnostics=$(nu --no-config-file --no-history --ide-check 100 "$f" 2>&1 || true)
            if echo "$diagnostics" | grep -q '"severity":"Error"'; then
                echo "  ❌ $f has Nushell syntax errors"
                echo "$diagnostics" | sed 's/^/    /' | head -8
                errors=$((errors + 1))
            else
                echo "  ✅ $f parses"
            fi
        done < <(git diff --cached --name-only --diff-filter=ACM 2>/dev/null | grep -E '\.nu$' || true)
    fi
    # 5. Scan staged changes for secrets (diff-aware; sops .enc re-encrypts verified clean)
    if command -v gitleaks >/dev/null 2>&1; then
        if gitleaks protect --staged --no-banner --redact --config .gitleaks.toml 2>&1 | sed 's/^/    /'; then
            echo "  ✅ gitleaks staged scan clean"
        else
            echo "  ❌ gitleaks found potential secrets in staged changes"
            errors=$((errors + 1))
        fi
    else
        echo "  ⚠️  gitleaks not installed — skipping staged secret scan (go install github.com/zricethezav/gitleaks/v8@latest)"
    fi
    echo ""
    if [ "$errors" -gt 0 ]; then
        echo "  ❌ $errors pre-commit check(s) failed — aborting commit"
        exit 1
    fi
    echo "  ✅ Pre-commit checks passed"

# ──────────── Fix recipes ────────────

# Auto-fix common issues
fix: fix-gitignore

# Remove stale tracked files
fix-gitignore:
    #!/usr/bin/env bash
    echo "=== Fixing gitignore ==="
    stale=$(git ls-files -ci --exclude-standard 2>/dev/null)
    if [ -z "$stale" ]; then
        echo "  ✅ No stale files to fix"
        exit 0
    fi
    echo "$stale" | while IFS= read -r f; do
        echo "  Removing $f from tracking"
        git rm --cached "$f"
    done
    echo "  ✅ Removed stale files. Commit the change."

# ──────────── Runner setup ────────────

# Setup a self-hosted GitHub Actions runner on a remote machine.
# Usage:  just runner-setup help
#         just runner-setup liedelpi install
#         just runner-setup liedelpi validate
runner-setup host="" action="install":
    bash {{dotfiles-dir}}/config/ci/runner/setup-runner.sh --host {{host}} {{action}}

# ──────────── Home server deployment lives in ~/projects/homelab ────────────

# ──────────── Cheap cloud (throwaway dev containers) ────────────

# Spin up or manage a throwaway dev container on a home server.
# Usage:  just sandbox acerpepe up postgres:16-alpine [name]
#         just sandbox acerpepe list
#         just sandbox acerpepe logs <name>
#         just sandbox acerpepe down <name>
sandbox server action *args="":
    bash {{dotfiles-dir}}/bin/sandbox.sh {{server}} {{action}} {{args}}

# ──────────── Machine health ────────────

# Read-only health check for the current machine (tools, keys, env,
# VPN, backups). Deliberately NOT part of `just ci`, which checks
# repository state identically on every host.
doctor:
    bash scripts/doctor.sh

# ──────────── Utility ────────────

# List all available recipes
list:
    @just --list --justfile {{justfile()}}

# Deploy native Windows configuration (Scoop handles packages).
windows-deploy:
    powershell.exe -ExecutionPolicy Bypass -File ./scripts/deploy-windows.ps1

# ── NixOS WSL ──

# Compare the tracked system modules with the live distro (read-only).
nixos-wsl-diff distro="NixOS":
    bash scripts/nixos-wsl-sync.sh diff {{distro}}

# Write nixos-wsl/*.nix into the distro's /etc/nixos, backing up what it replaces.
nixos-wsl-push distro="NixOS":
    bash scripts/nixos-wsl-sync.sh push {{distro}}

# Copy the live /etc/nixos back into the repo after editing inside the distro.
nixos-wsl-capture distro="NixOS":
    bash scripts/nixos-wsl-sync.sh capture {{distro}}

# Validate the Nix flake and build one Home Manager profile without activation.
# Usage: just nix-check juan@framearch
nix-check profile="juan@framearch":
    #!/usr/bin/env bash
    set -euo pipefail
    # New flake files are invisible to evaluation until Git tracks them.
    # Use a temporary index so intent-to-add never mutates the user's index.
    # NOTE: Nix >= 2.35 ignores GIT_INDEX_FILE, so brand-new files still need
    # one real `git add -N <path>` (as above for config/environment.d); the
    # temp index only covers files already registered in the real index.
    index_path="${GIT_INDEX_FILE:-$(git rev-parse --git-path index)}"
    temp_index=$(mktemp)
    cp "$index_path" "$temp_index"
    export GIT_INDEX_FILE="$temp_index"
    trap 'rm -f "$temp_index"' EXIT
    git ls-files --others --exclude-standard -z -- home nixos config/environment.d | xargs -0 -r git add -N
    nix flake check --all-systems --no-build
    nix build '.#homeConfigurations."{{profile}}".activationPackage' --no-link --quiet
    echo "✅ Nix profile {{profile}} builds"

# Build one NixOS system closure without activating anything.
# `nix flake check --all-systems --no-build` already evaluates these outputs;
# this realises the closure, which is what catches a broken full-system build.
# Usage: just nixos-build framearch
nixos-build host="framearch":
    #!/usr/bin/env bash
    set -euo pipefail
    # New flake files are invisible to evaluation until Git tracks them.
    git ls-files --others --exclude-standard -z -- nixos nixos-wsl pkgs home | xargs -0 -r git add -N
    nix build \
      ".#nixosConfigurations.{{host}}.config.system.build.toplevel" \
      --no-link --print-out-paths
    echo "✅ NixOS system {{host}} builds"

# Boot the framearch NixOS system headlessly and print its smoke report.
# Answers "does the system layer come up?" without touching any disk; see
# nixos/framearch/vm-test.nix for what the report asserts.
nixos-vm:
    #!/usr/bin/env bash
    set -euo pipefail
    git ls-files --others --exclude-standard -z -- nixos | xargs -0 -r git add -N
    vm=$(nix build .#nixosConfigurations.framearch-vm.config.system.build.vm --no-link --print-out-paths)
    log=$(mktemp -t framearch-vm.XXXXXX.log)
    echo "→ booting (serial console → $log)"
    # The runner never exits on its own, so stop it as soon as the report is on
    # the console instead of waiting out a fixed timeout, and run it from a
    # scratch directory: it creates <hostname>.qcow2 in the cwd, and a checkout
    # is not where an 84 MiB disk image belongs.
    workdir=$(mktemp -d)
    ( cd "$workdir" && exec "$vm/bin/run-framearch-juan-vm" >"$log" 2>&1 ) &
    runner=$!
    for _ in $(seq 1 150); do
        grep -q 'FRAMEARCH-VM-SMOKE-END' "$log" && break
        sleep 2
    done
    # Scoped to this run's image path, so a stray other VM is never touched.
    pkill -f "$workdir" 2>/dev/null || true
    wait "$runner" 2>/dev/null || true
    rm -rf "$workdir"
    sed -n '/FRAMEARCH-VM-SMOKE ===/,/FRAMEARCH-VM-SMOKE-END/p' "$log"
    grep -q 'result: PASS' "$log"
    echo "✅ NixOS VM smoke test passed"

# Rebuild this NixOS system and its integrated Home Manager profile.
# An optional host argument must match the detected host.
nixos-switch host="":
    #!/usr/bin/env bash
    set -euo pipefail
    if [[ ! -e /run/current-system ]]; then
        echo '❌ No running NixOS system detected; refusing to switch.' >&2
        exit 1
    fi
    host=$(bash scripts/nixos-switch-target.sh "$(hostname)" "$(uname -r)" "$1")
    # New flake files are invisible to evaluation until Git tracks them.
    git ls-files --others --exclude-standard -z -- nixos nixos-wsl pkgs home config/environment.d | xargs -0 -r git add -N
    if ! git diff --quiet HEAD --; then
        echo "⚠️  Uncommitted changes: nixos-rebuild builds the tree as it is." >&2
    fi
    exec sudo nixos-rebuild switch --flake "{{dotfiles-dir}}#$host"

# Stage the ephemeral runner's two artifacts and install them root-only.
# Both are public upstream files; their pins are checked before and after the
# install, and the staged copies are reused so a retry costs nothing. Only the
# fine-grained token is missing after this, and that is a credential: see
# docs/nixos-framearch-migration.md.
nixos-runner-artifacts:
    #!/usr/bin/env bash
    set -euo pipefail
    stage="${XDG_CACHE_HOME:-$HOME/.cache}/runner-artifacts"
    dest=/var/lib/libvirt/images/aanbestedingen-runner
    base_url=https://cloud-images.ubuntu.com/noble/20260926/noble-server-cloudimg-amd64.img
    runner_url=https://github.com/actions/runner/releases/download/v2.338.0/actions-runner-linux-x64-2.338.0.tar.gz
    base_sha=6a81c37564db9b1ee84e141922625e1d7c5b389b99bb3c572e0243607d5bb4d2
    runner_sha=af4b794c1bc41d73d40535e3fe092a39f9679cd8d965954c2aca25a05ca41d32
    mkdir -p "$stage"
    [ -f "$stage/base.img" ] || {
        echo "→ base.img (597 MiB, Ubuntu noble 20260926)"
        curl -fsSL -o "$stage/base.img" "$base_url"
    }
    [ -f "$stage/actions-runner.tar.gz" ] || {
        echo "→ actions-runner-linux-x64-2.338.0.tar.gz"
        curl -fsSL -o "$stage/actions-runner.tar.gz" "$runner_url"
    }
    printf '%s  %s\n%s  %s\n' \
        "$base_sha" "$stage/base.img" \
        "$runner_sha" "$stage/actions-runner.tar.gz" | sha256sum -c -
    sudo install -d -m 0750 -o root -g 949 "$dest"
    sudo install -m 0640 -o root -g 949 "$stage/base.img" "$dest/base.img"
    sudo install -m 0640 -o root -g 949 \
        "$stage/actions-runner.tar.gz" "$dest/actions-runner.tar.gz"
    # Verify what actually landed, not what was staged.
    for pair in "base.img $base_sha" "actions-runner.tar.gz $runner_sha"; do
        set -- $pair
        got=$(sudo sha256sum "$dest/$1" | cut -d" " -f1)
        [ "$got" = "$2" ] || { echo "❌ $1 landed with hash $got" >&2; exit 1; }
        echo "  ✅ $1"
    done
    echo "✅ runner artifacts installed in $dest"

# Validate and activate one Home Manager profile.
# Profile is the flake's host key, not the OS hostname:
# framearch-juan -> juan@framearch.
# Usage: just nix-switch juan@framearch (or juan@macbook)
nix-switch profile="juan@framearch":
    #!/usr/bin/env bash
    set -euo pipefail
    # Refuse standalone activation on NixOS by default. Both system flakes
    # own the Home Manager profile; on Framearch the standalone variant also
    # configures Arch-specific services. The override is for recovery only.
    nixos_marker="${NIX_SWITCH_NIXOS_MARKER:-/run/current-system}"
    if [[ -e "$nixos_marker" ]]; then
        if [[ "${NIX_SWITCH_ALLOW_NIXOS:-0}" != 1 ]]; then
            echo "❌ This machine is NixOS: its user environment comes from the system module." >&2
            echo "   Use 'just nixos-switch' for the integrated system and Home Manager profile." >&2
            exit 1
        fi
        echo "⚠️  Activating a standalone Home Manager profile on NixOS (NIX_SWITCH_ALLOW_NIXOS=1)." >&2
    fi
    # Expose untracked Nix modules to the flake with intent-to-add entries.
    # (Nix >= 2.35 ignores GIT_INDEX_FILE, so a temporary index no longer
    # works; `git add -N` is what Nix itself recommends and is idempotent.)
    git ls-files --others --exclude-standard -z -- home nixos config/environment.d | xargs -0 -r git add -N
    # Fail here, with the valid names, instead of with Nix's opaque
    # "does not provide attribute packages.<system>.homeConfigurations..."
    # error. The eval prints "1" for a known profile and nothing otherwise.
    if ! known=$(nix eval --raw '.#homeConfigurations' --apply 'cs: builtins.toString (cs ? "{{profile}}")'); then
        echo "❌ Could not evaluate .#homeConfigurations (see the Nix error above)." >&2
        exit 1
    fi
    if [[ -z "$known" ]]; then
        echo "❌ Unknown profile '{{profile}}'." >&2
        echo "   Profiles are host keys, not hostnames (this host is '$(hostname)')." >&2
        echo "   Valid: $(nix eval --json '.#homeConfigurations' --apply builtins.attrNames)" >&2
        exit 1
    fi
    # Refuse a profile that describes another machine. Activating the wrong
    # host key rewrites $HOME here and reconfigures this host's units: on
    # 2026-12-05 a `juan@nixos-wsl` switch run on framearch stopped rex.service
    # and left the tailnet endpoint offline. Every profile writes
    # ~/.config/host-profile, so a machine activated once knows its own key;
    # the OS/arch probe only covers the first run on a fresh machine, where no
    # marker exists yet and two x86_64 Linux boxes are indistinguishable.
    # The two Debian server keys are build-checked drafts (docs/hosts.md). They
    # look exactly like framearch to the probe below, so activating one here
    # would record the wrong marker and then refuse this host's own key.
    case "{{profile}}" in
        juan@lenovo-lola | juan@acerpepe)
            if [[ "${NIX_SWITCH_ALLOW_DRAFT:-0}" != 1 ]]; then
                echo "❌ Refusing draft profile '{{profile}}': it is build-checked, not activated." >&2
                echo "   See docs/hosts.md. For a deliberate activation:" >&2
                echo "   NIX_SWITCH_ALLOW_DRAFT=1 just nix-switch {{profile}}" >&2
                exit 1
            fi
            echo "⚠️  Activating draft profile '{{profile}}' (NIX_SWITCH_ALLOW_DRAFT=1)." >&2
            ;;
    esac
    marker="$HOME/.config/host-profile"
    if [[ -r "$marker" ]]; then
        host_key=$(tr -d '[:space:]' < "$marker")
        if [[ -n "$host_key" && "$host_key" != "{{profile}}" ]]; then
            echo "❌ Refusing '{{profile}}': this machine is '$host_key'." >&2
            echo "   Another host's key rewrites this host's home directory and its units." >&2
            echo "   If '$host_key' no longer describes this machine (renamed or reused host)," >&2
            echo "   remove $marker and run this again: the next switch records its own key." >&2
            exit 1
        fi
    fi
    case "{{profile}}" in
        juan@macbook) want_os=Darwin want_arch=arm64 want_wsl=no ;;
        juan@liedelpi) want_os=Linux want_arch=aarch64 want_wsl=no ;;
        juan@nixos-wsl) want_os=Linux want_arch=x86_64 want_wsl=yes ;;
        juan@framearch | juan@lenovo-lola | juan@acerpepe) want_os=Linux want_arch=x86_64 want_wsl=no ;;
        *)
            want_os= want_arch= want_wsl=
            echo "⚠️  No platform expectation for '{{profile}}'; add it to this recipe's table." >&2
            ;;
    esac
    if [[ -n "$want_os" ]]; then
        have_os=$(uname -s)
        have_arch=$(uname -m)
        have_wsl=no
        if grep -qi microsoft /proc/version 2>/dev/null; then have_wsl=yes; fi
        if [[ "$have_os" != "$want_os" || "$have_arch" != "$want_arch" || "$have_wsl" != "$want_wsl" ]]; then
            echo "❌ Refusing '{{profile}}': this host is $have_os/$have_arch (wsl=$have_wsl)." >&2
            echo "   That key describes another machine; switching it here rewrites this host's home directory and its units." >&2
            exit 1
        fi
    fi
    # Eval-only: without --no-build this realises every system's closure first,
    # which is minutes of substitution for outputs that never run here. The
    # switch below is the build.
    nix flake check --all-systems --no-build
    # Back up pre-existing paths during the Home Manager handoff.
    nix run ".#home-manager" -- -b hm-backup switch --flake '.#{{profile}}'
    if [[ "$1" == 'juan@macbook' && "$(uname -s)" == Darwin ]]; then
        just --justfile "{{justfile()}}" link-omniwm-config
    fi
    # Reclaim unreachable build/store paths after successful profile updates;
    # generations remain GC roots, so rollback profiles are preserved.
    nix-store --gc

# Patch Pi npm packages (tidy-tools pi-fff adapter for symlinked npm root)
patch-pi-npm:
    bash {{dotfiles-dir}}/bin/patch-tidy-pi-fff

# Info about the environment
info:
    #!/usr/bin/env bash
    echo "=== Environment ==="
    echo "  Repo:      {{dotfiles-dir}}"
    echo "  just:      $(just --version 2>/dev/null || echo 'not found')"
    echo "  sops:      $(sops --version 2>/dev/null | head -1 || echo 'not found')"
    echo "  age:       $(age --version 2>/dev/null || echo 'not found')"
    echo "  shellcheck: $(command -v shellcheck 2>/dev/null && shellcheck --version 2>/dev/null | head -1 || echo 'not found')"
    echo "  deno:      $(deno --version 2>/dev/null | head -1 || echo 'not found')"
    echo "  node:      $(node --version 2>/dev/null || echo 'not found')"
    echo "  taplo:     $(taplo --version 2>/dev/null || echo 'not found')"

# ──────────── Project CI ────────────

# Run a project's own local CI gate.
# Usage:  just project-ci ~/projects/my-project
#         just project-ci   (uses current dir)
project-ci path="":
    #!/usr/bin/env bash
    PROJECT="{{path}}"
    if [ -z "$PROJECT" ]; then PROJECT="$(pwd)"; fi
    if [ ! -d "$PROJECT" ]; then
        echo "  ❌ Directory not found: $PROJECT"
        exit 1
    fi
    if [ ! -f "$PROJECT/justfile" ]; then
        echo "  ❌ No justfile found in $PROJECT"
        exit 1
    fi
    echo "  Running CI on: $(basename "$PROJECT")"
    echo ""
    cd "$PROJECT"
    exec just ci

# Copy the standard CI workflow (GitHub Actions) into a project.
# Usage:  just project-init-ci ~/projects/my-project
# Creates .github/workflows/ci.yml that delegates to 'just ci', prompting
# before replacing an existing file.
project-init-ci path="":
    #!/usr/bin/env bash
    CI_WORKFLOW="{{dotfiles-dir}}/config/ci/.github/workflows/ci.yml"
    if [ ! -f "$CI_WORKFLOW" ]; then
        echo "  ❌ Workflow template not found at $CI_WORKFLOW"
        exit 1
    fi
    PROJECT="{{path}}"
    if [ -z "$PROJECT" ]; then PROJECT="$(pwd)"; fi
    if [ ! -d "$PROJECT" ]; then
        echo "  ❌ Directory not found: $PROJECT"
        exit 1
    fi
    GIT_DIR="$PROJECT/.git"
    if [ ! -d "$GIT_DIR" ]; then
        echo "  ⚠️  $PROJECT is not a git repo — creating workflow anyway"
    fi
    mkdir -p "$PROJECT/.github/workflows"
    TARGET="$PROJECT/.github/workflows/ci.yml"
    if [ -f "$TARGET" ]; then
        echo "  📋 $TARGET already exists — overwrite? (y/N)"
        read -r answer
        if [ "$answer" != "y" ] && [ "$answer" != "Y" ]; then
            echo "  Skipped"
            exit 0
        fi
    fi
    cp "$CI_WORKFLOW" "$TARGET"
    echo "  ✅ Created $TARGET"
    echo ""
    echo "  Next: set the CI_RUNNER variable in your repo if using a self-hosted runner:"
    echo "    GitHub repo → Settings → Secrets and variables → Actions → Variables"
    echo "    Add: CI_RUNNER = 'self-hosted,linux,ci'"

# Start Pi without optional package resources for quick low-latency tasks.
pi-fast *args="":
    #!/usr/bin/env bash
    exec "$PWD/bin/pi-fast" {{args}}

# ──────────── Pi Session Optimisation ────────────

# Show session usage stats (last N sessions from observability history).
pi-stats n="10":
    #!/usr/bin/env bash
    HISTORY="$HOME/.pi/agent/observability/history.jsonl"
    if [ ! -f "$HISTORY" ]; then
        echo "No observability history found."
        exit 0
    fi
    cat "$HISTORY" | tail -"{{n}}" | python3 -c '
    import json, sys, statistics
    recs = [json.loads(l) for l in sys.stdin if l.strip()]
    active = [r for r in recs if r.get("turns",0) > 1]
    print(f"Sessions: {len(recs)} total, {len(active)} active (\u22652 turns)")
    if active:
        costs = [r["cost"] for r in active if r.get("cost",0) > 0]
        mins = [r.get("runtimeMs",0)/60000 for r in active]
        ts = [r.get("turns",0) for r in active]
        print(f"Avg turns:  {statistics.mean(ts):.0f}")
        print(f"Avg dur:    {statistics.mean(mins):.0f}m")
        print(f"Avg cost:   ${statistics.mean(costs):.4f}")' 2>/dev/null || echo "Error parsing history"

# Summary of all session file storage. This is read-only: sessions are retained.
pi-session-size:
    #!/usr/bin/env bash
    set -euo pipefail
    primary="${PI_CODING_AGENT_DIR:-$HOME/dotfiles/pi/agent}/sessions"
    fallback="$HOME/.pi/agent/sessions"
    seen=""
    for dir in "$primary" "$fallback"; do
        [ -d "$dir" ] || continue
        real=$(cd "$dir" && pwd -P)
        case ":$seen:" in *":$real:"*) continue ;; esac
        seen="${seen:+$seen:}$real"
        echo "Session storage: $(du -sh "$dir" | cut -f1)  $dir"
        echo "  Sessions by project:"
        for d in "$dir"/--*; do
            [ -d "$d" ] || continue
            name=$(basename "$d" | sed 's/^--//;s/--$//' | tr - " ")
            count=$(find "$d" -name "*.jsonl" 2>/dev/null | wc -l | tr -d " ")
            size=$(du -sh "$d" 2>/dev/null | cut -f1)
            echo "    $count  $size  $name"
        done | sort -rn
        echo ""
    done

# Prune old sessions. Use project=all to target every session directory.
# Usage:  just pi-prune-sessions 30 dotfiles
#         just pi-prune-sessions 30 all
pi-prune-sessions days="30" project="dotfiles":
    #!/usr/bin/env bash
    ROOT="${PI_CODING_AGENT_DIR:-$HOME/dotfiles/pi/agent}/sessions"
    if [ ! -d "$ROOT" ]; then
        echo "Session dir not found: $ROOT"
        exit 1
    fi
    targets=()
    if [ "{{project}}" = "all" ]; then
        while IFS= read -r -d '' dir; do targets+=("$dir"); done < <(find "$ROOT" -mindepth 1 -maxdepth 1 -type d -name '--*--' -print0)
    else
        while IFS= read -r -d '' dir; do targets+=("$dir"); done < <(find "$ROOT" -mindepth 1 -maxdepth 1 -type d -name '*{{project}}*' -print0)
    fi
    if [ "${#targets[@]}" -eq 0 ]; then
        echo "No session directories matched project '{{project}}'"
        exit 0
    fi
    before=0; after=0
    for dir in "${targets[@]}"; do
        before=$((before + $(find "$dir" -name '*.jsonl' -type f | wc -l)))
        find "$dir" -name '*.jsonl' -type f -mtime +"{{days}}" -delete 2>/dev/null
        after=$((after + $(find "$dir" -name '*.jsonl' -type f | wc -l)))
    done
    echo "Deleted $((before - after)) sessions older than {{days}}d from {{project}}"
    echo "Remaining: $after"

# Run the full pi health check (terminal summary). Pass `--json` for machine-readable output.
pi-healthcheck *args="":
    #!/usr/bin/env bash
    cd "{{dotfiles-dir}}" && exec ./bin/pi-healthcheck {{args}}
