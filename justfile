# ────────────────────────────────────────────────────────
# Dotfiles maintenance and local CI.
# Use `nix develop .#ci -c just ci` for the pinned Unix check tools.
# ────────────────────────────────────────────────────────

set positional-arguments := true
set shell := ["bash", "-uc"]

dotfiles-dir := `git rev-parse --show-toplevel 2>/dev/null || echo "."`

# ──────────── Utility ────────────

# List all available recipes
list:
    @just --list --justfile "{{justfile()}}"

# Regenerate Nushell shell integrations (atuin/zoxide/fzf)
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
ci: ci-core ci-secrets
    @echo ""
    @echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    @echo "  🟢  All CI checks passed!  🟢"
    @echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# Exercise the Linux qmd launcher without models, databases, or credentials.
check-qmd:
    python3 scripts/tests/qmd-launcher.test.py

# Golden-render tests for the graphs plugin's mpl engine.
check-mpl:
    node --test scripts/tests/mpl-render.test.mjs

# Fail if the vendored copies shared by multiple Roam plugins drift apart.
check-plugin-copies:
    python3 scripts/tests/plugin-copies.test.py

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
    # luajit comes from the CI shell; nvim embeds LuaJIT, so hosts that have the
    # editor but not the standalone interpreter still run every picker test.
    lua_runner=""
    for candidate in luajit nvim; do
        if command -v "$candidate" >/dev/null 2>&1; then
            lua_runner="$candidate"
            break
        fi
    done
    if [ -z "$lua_runner" ]; then
        echo "Skipping Rex picker tests: no Lua runner (luajit or nvim; use nix develop .#ci)"
        exit 0
    fi
    run_lua() {
        if [ "$lua_runner" = luajit ]; then
            luajit "$1"
        else
            nvim --headless -l "$1"
        fi
    }
    # The Rift suite needs only a Lua runner, so it runs before the wt/jq gate
    # that the Worktrunk suites genuinely require.
    for test in config/rex/dotfiles-rift/test/*_test.lua; do
        run_lua "$test"
    done
    for tool in wt jq; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            echo "Skipping Rex worktrunk tests: $tool missing (use nix develop .#ci)"
            exit 0
        fi
    done
    # Windows ships a `wt` alias for Windows Terminal; it exits 0 silently, so the
    # contract checks below would fail against it rather than skip. Ask for the
    # subcommand list Worktrunk prints before trusting the name.
    if ! wt --help 2>/dev/null | grep -q 'remove'; then
        echo "Skipping Rex worktrunk tests: wt is not Worktrunk (use nix develop .#ci)"
        exit 0
    fi
    for test in config/rex/dotfiles-worktrunk/test/*_test.lua; do
        run_lua "$test"
    done
    bash scripts/tests/rex-worktrunk.test.sh

# Public/fork-safe variant: full gate, but validate only encrypted metadata.
[parallel]
ci-public: ci-core
    @echo ""
    @echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    @echo "  🟢  All secret-free CI checks passed!  🟢"
    @echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

[private]
[parallel]
ci-core: check-agents check-pi-settings check-pi-health check-pi-sessions check-pi-image-offload check-qmd check-eventlog check-skills check-memory check-mpl check-plugin-copies check-desktop check-rex check-sh check-ts test-pi-extensions check-recovery check-git-sweep check-ai-polish check-tmp-janitor check-windows check-nixos-switch check-macos check-secrets-structure check-secret-history check-gitignore check-templates check-nu check-env-parity check-nix check-nix-contract check-pkg-outdated check-switch-health check-nix-gh check-pi-extensions-install

# Alias: `just check` = `just ci`
check: ci

# Require the CI toolchain before running the trusted gate. Platform-only
# fixtures can still skip on other hosts.
ci-strict:
    #!/usr/bin/env bash
    set -euo pipefail
    missing=()
    for tool in age-keygen bun deno gitleaks jq luajit luau nix node npm nu pwsh python3 rsync shellcheck sops tsc wt; do
        command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
    done
    if command -v python3 >/dev/null 2>&1 && ! python3 -c 'import yaml' >/dev/null 2>&1; then
        missing+=("PyYAML")
    fi
    if [ "${#missing[@]}" -gt 0 ]; then
        echo "❌ Missing required CI tools: ${missing[*]}"
        echo "   On Unix, use: nix develop .#ci -c just ci-strict"
        exit 1
    fi
    exec just ci

# Validate skill metadata and bundled resources without running skill code.
check-skills:
    python3 scripts/tests/check-skills.test.py
    python3 scripts/tests/skill-bundle.test.py
    python3 scripts/tests/skill-eval.test.py
    node --check skills/skill-diet/scripts/skill_eval_pi.mjs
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

# Lint tracked shell scripts (use git add -N for new files).
check-sh:
    #!/usr/bin/env bash
    # ShellCheck is CPU-bound and per-file independent: fan out over the file
    # list instead of walking it serially (~10s -> ~2s on this tree).
    set -uo pipefail
    echo "=== ShellCheck ==="
    if ! command -v shellcheck &>/dev/null; then
        if [ "${CI:-}" = "true" ]; then echo "  ❌ shellcheck required in CI"; exit 1; fi
        echo "  ⚠️  shellcheck not installed — run 'nix develop .#ci -c just check-sh' or install ShellCheck"
        echo "  ⚡ Skipping shell check"
        exit 0
    fi
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    check_one() {
        local f="./${1:-}"
        [[ -f "$f" && ! -L "$f" ]] || return 0
        # Skip Windows batch files masquerading as .sh
        if grep -q '%~dp0\|%ERRORLEVEL%\|^@echo\|^rem ' "$f" 2>/dev/null; then return 0; fi
        # Skip Markdown skill templates stored with a .sh suffix
        if head -n 1 "$f" | grep -qx -- '---'; then return 0; fi
        if shellcheck -x -s bash "$f" 2>/dev/null; then echo ok; else echo "FAIL $f"; fi
    }
    export -f check_one
    if ! git ls-files -z -- '*.sh' '*.bash' .githooks/pre-commit .githooks/pre-push bin/pi bin/pi-roam bin/qmd bin/codex-rex bin/ai-polish |
        xargs -0 -P "${CHECK_SH_JOBS:-8}" -n1 bash -c 'check_one "${1:-}"' _ >"$tmp/results"; then
        echo "  ❌ could not run shell checks"
        exit 1
    fi

    count=$(grep -c '^ok$' "$tmp/results" || true)
    errors=$(grep -c '^FAIL ' "$tmp/results" || true)
    grep '^FAIL ' "$tmp/results" | sed 's/^FAIL /  ❌ /' | head -20 || true
    echo "  Checked $count shell scripts"
    if [ "$((count + errors))" -eq 0 ]; then echo "  ❌ no shell scripts were checked"; exit 1; fi
    if [ "$errors" -gt 0 ]; then echo "  ❌ $errors files have issues"; exit 1; fi
    echo "  ✅ All shell scripts pass ShellCheck"

# ── TypeScript ──

# Parse and lint Pi extensions without running code or resolving imports.
check-ts:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "=== TypeScript (pi/agent/extensions) ==="
    if ! command -v deno &>/dev/null; then
        if [ "${CI:-}" = "true" ]; then echo "  ❌ deno required in CI"; exit 1; fi
        echo "  ⚠️  deno not installed — skipping"
        exit 0
    fi
    report=$(mktemp)
    trap 'rm -f "$report"' EXIT
    status=0
    deno lint --no-config --json 'pi/agent/extensions/**/*.ts' >"$report" || status=$?
    if ! jq -e '.version == 1 and (.errors | type == "array") and (.diagnostics | type == "array")' "$report" >/dev/null; then
        echo "  ❌ Deno did not return a lint report"
        exit 1
    fi
    jq -r '.diagnostics[] | "  ⚠️  \(.filename):\(.range.start.line) [\(.code)] \(.message)"' "$report"
    jq -r '.errors[] | "  ❌ \(.file_path): \(.message)"' "$report"
    # Deno exits 1 for both lint findings and parse errors; only the former are advisory.
    if ! jq -e --argjson status "$status" '(.errors | length == 0) and ($status == 0 or ($status == 1 and (.diagnostics | length > 0)))' "$report" >/dev/null; then
        echo "  ❌ TypeScript parsing or lint execution failed"
        exit 1
    fi
    echo "  ✅ TypeScript sources parse (lint findings are advisory)"
    echo "=== TypeScript (typecheck) ==="
    node scripts/typecheck-ts.mjs extensions
    node scripts/typecheck-ts.mjs plugins

# Re-apply machine-local Pi settings from pi/agent/settings.local.json.
# The clean filter strips local-path packages and machine ids from commits, so
# git rewrites settings.json from the committed blob on checkout/pull/stash.
# The smudge filter now puts the overlay back on every such rewrite; this
# recipe is the manual repair, and check-pi-settings is the gate.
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

# Exercise pi-healthcheck against isolated temp fixtures.
check-pi-health:
    python3 scripts/tests/pi-healthcheck.test.py

# Exercise Pi session sync and legacy link behavior against temp fixtures.
check-pi-sessions:
    python3 scripts/tests/pi-sessions.test.py

# Exercise Pi session image offload against isolated temp fixtures.
check-pi-image-offload:
    python3 scripts/tests/pi-image-offload.test.py

# Merge Pi sessions with the canonical hub over SSH (append-only; try --dry-run first).
pi-sessions-sync *ARGS:
    python3 scripts/pi-sessions-sync.py {{ARGS}}

# Expose legacy per-cwd Pi sessions in the flat session directory (dry-run by default).
pi-sessions-link-legacy *ARGS:
    python3 scripts/pi-sessions-link-legacy.py {{ARGS}}

# Per-host Pi session counts and pending sync work (read-only; --no-rex skips Rex hosts).
pi-sessions-status *ARGS:
    python3 scripts/pi-sessions-status.py {{ARGS}}

# Make stored parentSession paths resolve again so /resume nests them (dry-run by default).
pi-sessions-lineage *ARGS:
    python3 scripts/pi-sessions-lineage.py {{ARGS}}

# Merge every machine's Pi sessions into the hub and relink (try --dry-run first).
pi-sessions-sync-all *ARGS:
    python3 scripts/pi-sessions-sync-all.py {{ARGS}}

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
    for d in "$src"/*/; do
        [ -d "$d" ] || continue
        name=$(basename "$d")
        [ "$name" = ".pi" ] && continue
        rm -rf "$dst/$name"
        cp -R "$d" "$dst/$name"
        echo "  ✅ $name/"
        synced=$((synced + 1))
    done
    echo "Synced $synced extensions to $dst (reload pi with /reload to pick them up)"

# Install the pinned Pi agent where the typecheck and the extension tests look for
# it — `pi/agent/install/releases/<version>/`, a machine-local managed install that
# a fresh checkout lacks. Locally it is already there, so this is a CI step;
# running it by hand is safe and a no-op once the version is present. The Pi Roam
# side of the plugin typecheck is deliberately not covered: its npm tarball does
# not reproduce the runtime's typings (see scripts/typecheck-ts.mjs).
ci-pi-agent:
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{dotfiles-dir}}"
    echo "=== Pi agent (extension types) ==="
    version=$(tr -d '[:space:]' < pi/agent/pi-version)
    dir="pi/agent/install/releases/$version"
    # The hooks that resolve the agent for the extension tests read this marker,
    # not the releases directory; without it they fall through to a global npm
    # root and fail with ERR_MODULE_NOT_FOUND (seen on the runner 2027-01-01).
    mkdir -p "$dir"
    printf '%s\n' "$version" > pi/agent/install/current-version
    if [ -f "$dir/node_modules/@earendil-works/pi-coding-agent/package.json" ]; then
        echo "  ✅ pi-coding-agent $version already installed"
        exit 0
    fi
    mkdir -p "$dir"
    # --prefix keeps it inside the checkout; --no-save/--no-package-lock keep the
    # tree to node_modules alone, which is what the resolver reads.
    npm install --prefix "$dir" --no-save --no-package-lock --no-audit --no-fund \
        "@earendil-works/pi-coding-agent@$version" >/dev/null
    echo "  ✅ pi-coding-agent $version installed to $dir"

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
    node --test pi/agent/extensions/image-offload.test.mjs
    node pi/agent/extensions/git-interceptor.test.mjs
    node pi/agent/extensions/cache-guard.test.mjs
    node pi/agent/extensions/session-rename.test.mjs
    node pi/agent/extensions/harness.test.mjs
    node pi/agent/extensions/answer.test.mjs
    # The todo tool ships from the GitHub-managed Pi package; run its suite when synced.
    if [ -f "pi/agent/git/github.com/huaxel/pi-todos/todos.test.mjs" ]; then node --import ./scripts/tests/register-pi-resolver.mjs "pi/agent/git/github.com/huaxel/pi-todos/todos.test.mjs"; else echo "  ⚠️  pi-todos package not synced — skipping its tests (run pi update --extensions)"; fi

# Verify workstation backup/restore behavior with isolated fixtures.
check-recovery:
    bash scripts/tests/recovery-scripts.test.sh
    bash scripts/tests/framearch-mirror.test.sh
    python3 scripts/tests/atuin-prune.test.py
    python3 scripts/tests/codex-rex.test.py

# Verify branch retirement keeps checked-out branches and moved tips.
check-git-sweep:
    bash scripts/tests/git-sweep.test.sh

# Verify the scratch audit reports home-root agent litter without flagging
# keepers or work in progress.
check-tmp-janitor:
    bash scripts/tests/tmp-janitor.test.sh

# Verify ai-polish request payloads, stdin/file handling and -i against a fake router.
check-ai-polish:
    #!/usr/bin/env bash
    set -euo pipefail
    python3 scripts/tests/ai-polish.test.py
    case "$(uname -s)-$(uname -m)" in
      Linux-x86_64) bin=blood/bin/ai-polish ;;
      Darwin-arm64) bin=blood/bin/ai-polish-darwin-arm64 ;;
      *) bin= ;;
    esac
    if [ -n "$bin" ] && [ -x "$bin" ]; then
      echo "ai-polish: testing native binary $bin"
      AI_POLISH_TEST_BIN="$PWD/$bin" python3 scripts/tests/ai-polish.test.py
    else
      echo "ai-polish: no native binary for $(uname -s)-$(uname -m); skipped"
    fi

# Pin OmniWM to the latest stable GitHub release (or the given version) in
# pkgs/omniwm.nix, using the release asset's published SHA-256. Install with
# `just darwin-switch` afterwards.
bump-omniwm version="":
    #!/usr/bin/env bash
    set -euo pipefail
    python3 scripts/bump-omniwm.py "$1"
    pinned=$(nix eval --raw '{{dotfiles-dir}}#homeConfigurations."juan@maca".config.programs.omniwm.package.version')
    echo "Resolved pinned OmniWM version: $pinned"

# Move pkgs/omniwm.nix to the latest stable GitHub release before a maca
# build/switch. Offline or rate-limited runs keep the committed pin so a
# switch never fails because GitHub is unreachable.
[private]
sync-omniwm-pin:
    #!/usr/bin/env bash
    set -uo pipefail
    if ! python3 {{dotfiles-dir}}/scripts/bump-omniwm.py; then
        echo "⚠️  Could not resolve the latest OmniWM release; keeping the committed pin in pkgs/omniwm.nix." >&2
    fi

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
    #!/usr/bin/env bash
    set -euo pipefail
    python3 scripts/tests/macos-config.test.py
    # Same contract as check-ts: a missing runner skips locally, fails in CI.
    if ! command -v luau &>/dev/null; then
        if [ "${CI:-}" = "true" ]; then echo "  ❌ luau required in CI"; exit 1; fi
        echo "  ⚠️  luau not installed — skipping omniwm config test"
        exit 0
    fi
    luau scripts/tests/omniwm-config.test.luau

# Measure PowerShell startup and per-command hotpaths on this host.
bench-pwsh:
    pwsh -NoProfile -File scripts/bench-pwsh-profile.ps1

# Validate Windows/WSL deployment invariants on any platform. When pwsh is
# installed, also parse every tracked PowerShell source with its native AST.
check-windows:
    #!/usr/bin/env bash
    set -euo pipefail
    python3 scripts/tests/windows-wsl-config.test.py
    python3 scripts/tests/compact-wsl.test.py
    python3 scripts/tests/pwsh-profile-hotpaths.test.py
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
    bash scripts/tests/nix-switch-finish.test.sh
    python3 scripts/tests/flake-lock-diff.test.py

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

# Run the secrets check through a retry, because `just` occasionally cannot exec a
# shebang recipe: on a loaded machine it fails with "Text file busy" (os error 26)
# before the recipe body runs at all. Observed twice on 2026-12-21 right after a
# nix flake evaluation, never in 12 isolated runs of `just check-secrets`, so it is
# the exec race and not the check. Only that signature is retried: a real secrets
# failure still fails the gate.
ci-secrets:
    #!/usr/bin/env bash
    set -uo pipefail
    output=$(just check-secrets 2>&1)
    status=$?
    printf '%s\n' "$output"
    if [ "$status" -ne 0 ]; then
        if printf '%s' "$output" | grep -q 'Text file busy'; then
            echo "  retrying check-secrets once: just could not exec the recipe (ETXTBSY)"
            exec just check-secrets
        fi
        exit "$status"
    fi

# Validate encrypted recipient metadata without decrypting payloads or reading age keys.
check-secrets-structure:
    python3 scripts/tests/check-secrets-recipients.test.py
    python3 scripts/check-secrets-recipients.py --labels .sops.yaml secrets/*.enc
    bash scripts/tests/deploy-secrets.test.sh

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
    bash scripts/tests/secret-update.test.sh || exit 1
    if [ -f secrets/README.md ]; then echo "  ✅ secrets/README.md present"; fi

# ── Git hygiene ──

# Check gitignore cleanliness — no tracked files that gitignore says to ignore
check-gitignore:
    #!/usr/bin/env bash
    echo "=== Git Hygiene ==="
    if ! git rev-parse --git-dir &>/dev/null; then echo "  ⚠️  Not a git repo — skipping"; exit 0; fi
    stale=$(git ls-files -ci --exclude-standard 2>/dev/null)
    if [ -n "$stale" ]; then
        echo "  ❌ Tracked files matched by ignore rules:"
        echo "$stale" | sed 's/^/    /'
        echo "  Ignore rules here mark machine-local state (caches, trust, runtime logs); a tracked copy"
        echo "  diverges or dangles on every other host. Untrack with: git rm --cached -- <path>"
        exit 1
    fi
    echo "  ✅ No stale tracked files"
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

# Check template markers used by the model renderer
check-templates:
    #!/usr/bin/env bash
    echo "=== Templates ==="
    errors=0
    for f in llama-models.ini; do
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
            if grep -q -e '{{' -e '}}' "$rendered_tmp/$platform.ini"; then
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
    for f in config/nushell/{env,config,login}.nu; do
        # The IDE check emits syntax errors as JSON even when it exits zero.
        if ! diagnostics=$(nu --no-config-file --no-history --ide-check 100 "$f" 2>&1) ||
            grep -q '"severity":"Error"' <<< "$diagnostics"; then
            echo "  ❌ $f failed the Nushell parse check"
            printf '%s\n' "$diagnostics" | sed -n '1,8s/^/    /p'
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
    python3 scripts/tests/nushell-cache.test.py
    python3 scripts/tests/nushell-prompt.test.py

# Offline deployment and launcher fixtures; never touches the real home.
check-agents:
    python3 scripts/tests/agent-setup.test.py

# Read-only local entrypoint checks; deliberately outside the repository gate.
doctor-agents:
    python3 scripts/agent_setup.py check

# Validate Nushell literals against the shared environment.d defaults.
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
    # Nix evaluates all systems but builds only checks for the local system.
    # As in --no-build mode, foreign evaluation must not trigger builds via IFD.
    exec nix flake check --all-systems --option allow-import-from-derivation false

# Check that a missing Nix or a failing native build cannot silently pass CI.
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

# ──────────── Pre-commit ────────────

# No network, no secrets, no nix/wsl/macOS: the fast subset of `just ci`.
# Keep it under about two minutes, or people will bypass it.
# Runs on every push via .githooks/pre-push.
check-push: check-precommit check-sh check-ts test-pi-extensions check-windows check-skills
    @echo "  ✅ push checks passed"

# Fast checks that run on every commit (must be <1s)
check-precommit:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "=== Pre-commit Checks ==="
    errors=0
    # 1. Syntax-check staged bytes, not the working copy.
    while IFS= read -r -d '' f; do
        if diagnostics=$(git cat-file blob ":$f" | bash -n 2>&1); then
            echo "  ✅ $f syntax OK"
        else
            echo "  ❌ $f failed the staged shell syntax check"
            printf '%s\n' "$diagnostics" | sed 's/^/    /'
            errors=$((errors + 1))
        fi
    done < <(git diff --cached --name-only -z --diff-filter=ACMR -- '*.sh' '*.bash' .githooks/pre-commit .githooks/pre-push)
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
            if ! diagnostics=$(nu --no-config-file --no-history --ide-check 100 "$f" 2>&1) ||
                grep -q '"severity":"Error"' <<< "$diagnostics"; then
                echo "  ❌ $f failed the Nushell parse check"
                printf '%s\n' "$diagnostics" | sed -n '1,8s/^/    /p'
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

# ──────────── Runner setup ────────────

# Setup a self-hosted GitHub Actions runner on a remote machine.
# Usage:  just runner-setup help
#         just runner-setup rasp install
#         just runner-setup rasp validate
runner-setup host="" action="install":
    bash {{dotfiles-dir}}/config/ci/runner/setup-runner.sh --host {{host}} {{action}}

# ──────────── Home server deployment lives in ~/projects/homelab ────────────

# ──────────── Cheap cloud (throwaway dev containers) ────────────

# Spin up or manage a throwaway dev container on a home server.
# Usage:  just sandbox acer up postgres:16-alpine [name]
#         just sandbox acer list
#         just sandbox acer logs <name>
#         just sandbox acer down <name>
sandbox server action *args="":
    bash {{dotfiles-dir}}/bin/sandbox.sh {{server}} {{action}} {{args}}

# ──────────── Machine health ────────────

# Read-only health check for the current machine (tools, keys, env,
# VPN, backups). Deliberately NOT part of `just ci`, which checks
# repository state identically on every host.
doctor:
    bash scripts/doctor.sh

# Deploy native Windows configuration (Scoop handles packages).
windows-deploy:
    powershell.exe -ExecutionPolicy Bypass -File ./scripts/deploy-windows.ps1

# ── Nix builds and switches ──

# Validate the Nix flake and build one Home Manager profile without activation.
# Usage: just nix-check juan@fram
nix-check profile="juan@fram":
    #!/usr/bin/env bash
    set -euo pipefail
    nix flake check --all-systems --no-build
    nix build '.#homeConfigurations."{{profile}}".activationPackage' --no-link --quiet
    echo "✅ Nix profile {{profile}} builds"

# Update flake inputs and summarise which top-level inputs moved.
# A branch input resolves through api.github.com, so scripts/nix-gh.sh hands nix
# the gh token instead of sharing the anonymous per-IP quota.
# Usage: just nix-update [input ...]   (no arguments updates every input)
nix-update *inputs:
    #!/usr/bin/env bash
    set -euo pipefail
    lock="{{dotfiles-dir}}/flake.lock"
    before=$(mktemp -t flake-lock.XXXXXX)
    trap 'rm -f "$before"' EXIT
    cp "$lock" "$before"
    "{{dotfiles-dir}}/scripts/nix-gh.sh" flake update --flake "{{dotfiles-dir}}" {{inputs}}
    echo
    echo "── Flake input changes ──"
    python3 "{{dotfiles-dir}}/scripts/flake-lock-diff.py" "$before" "$lock"

# What is behind, layer by layer (read-only). The weekly timer reports this too.
outdated *ARGS:
    python3 "{{dotfiles-dir}}/scripts/pkg-outdated.py" {{ARGS}}

# Update everything that drifts outside the Nix profile: npm globals, uv tools,
# pi extensions, neovim plugins, flake inputs (checked, restored on failure).
# Does not switch. Add --switch to build, switch, health-gate and roll back;
# --dry-run to preview; --no-flake/--no-nvim/--no-pi/--no-npm/--no-uv rarely.
update *ARGS:
    bash "{{dotfiles-dir}}/scripts/pkg-auto-update.sh" {{ARGS}}

# Exercise the drift audit's classification rules against real git fixtures.
check-pkg-outdated:
    python3 scripts/tests/pkg-outdated.test.py

# Exercise the post-switch health gate against a stubbed systemctl.
check-switch-health:
    python3 scripts/tests/switch-health.test.py

# Prove the flake wrapper supplies the gh token and falls back without one.
check-nix-gh:
    bash scripts/tests/nix-gh.test.sh

# Prove the pi install retries a fresh publish and restores the manifest on failure.
check-pi-extensions-install:
    bash scripts/tests/pi-extensions-install.test.sh

# Build one NixOS system closure without activating anything.
# `nix flake check --all-systems --no-build` already evaluates these outputs;
# this realises the closure, which is what catches a broken full-system build.
# Usage: just nixos-build fram
nixos-build host="fram":
    #!/usr/bin/env bash
    set -euo pipefail
    nix build \
      ".#nixosConfigurations.{{host}}.config.system.build.toplevel" \
      --no-link --print-out-paths
    echo "✅ NixOS system {{host}} builds"

# Boot the fram NixOS system headlessly and print its smoke report.
# Answers "does the system layer come up?" without touching any disk; see
# nixos/fram/vm-test.nix for what the report asserts.
nixos-vm:
    #!/usr/bin/env bash
    set -euo pipefail
    vm=$(nix build .#nixosConfigurations.fram-vm.config.system.build.vm --no-link --print-out-paths)
    log=$(mktemp -t fram-vm.XXXXXX.log)
    echo "→ booting (serial console → $log)"
    # The runner never exits on its own, so stop it as soon as the report is on
    # the console instead of waiting out a fixed timeout, and run it from a
    # scratch directory: it creates <hostname>.qcow2 in the cwd, and a checkout
    # is not where an 84 MiB disk image belongs.
    workdir=$(mktemp -d)
    ( cd "$workdir" && exec "$vm/bin/run-fram-vm" >"$log" 2>&1 ) &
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

# Boot the maca-aurora system headlessly and print its smoke report
# (see nixos/maca-aurora/vm-test.nix). Needs an aarch64 Linux host with
# KVM; on macOS scripts/aurora-vm.sh runs it inside a Colima profile and
# installs Nix there once. Pass "interactive" for a serial-console login.
aurora-vm mode="smoke":
    #!/usr/bin/env bash
    set -euo pipefail
    exec bash scripts/aurora-vm.sh {{mode}}

# Build maca-aurora's real system closure (Aurora kernel, firmware, Mesa)
# on the aarch64 Linux builder, without installing it on the Mac.
aurora-build:
    #!/usr/bin/env bash
    set -euo pipefail
    exec bash scripts/aurora-vm.sh build

# Rebuild this NixOS system and its integrated Home Manager profile.
# An optional host argument must match the detected host.
# Prints the package/unit diff between the previous and new generation.
nixos-switch host="":
    #!/usr/bin/env bash
    set -euo pipefail
    if [[ ! -e /run/current-system ]]; then
        echo '❌ No running NixOS system detected; refusing to switch.' >&2
        exit 1
    fi
    host=$(bash scripts/nixos-switch-target.sh "$(hostname)" "$(uname -r)" "$1")
    if ! git diff --quiet HEAD --; then
        echo "⚠️  Uncommitted changes: nixos-rebuild uses working-tree contents of Git-selected files." >&2
    fi
    # Record the active generation so the upgrade list survives the switch.
    profile=/nix/var/nix/profiles/system
    previous=$(readlink -f "$profile" 2>/dev/null || true)
    previous_link=$(readlink "$profile" 2>/dev/null || true)
    if ! sudo nixos-rebuild switch --flake "{{dotfiles-dir}}#$host"; then
        echo "❌ nixos-rebuild failed." >&2
        echo "   If activation was interrupted, roll back with:" >&2
        echo "   sudo nixos-rebuild switch --rollback" >&2
        exit 1
    fi
    # The weekly root nix-gc timer handles system generations; this also drops
    # old user generations older than 3d and collects unreferenced paths.
    bash "{{dotfiles-dir}}/scripts/nix-switch-finish.sh" \
        "$profile" "$previous" "$previous_link"

# Build the maca nix-darwin system without activating it.
darwin-build:
    #!/usr/bin/env bash
    set -euo pipefail
    just --justfile "{{justfile()}}" sync-omniwm-pin
    nix build "{{dotfiles-dir}}#darwinConfigurations.maca.system" --no-link -L

# Build and activate the maca nix-darwin system (requires sudo).
# First activation works before darwin-rebuild is on PATH.
darwin-switch:
    #!/usr/bin/env bash
    set -euo pipefail
    if [[ "$(uname -s)" != Darwin ]]; then
        echo "❌ darwin-switch is macOS only." >&2
        exit 1
    fi
    if ! git diff --quiet HEAD --; then
        echo "⚠️  Uncommitted changes: nix-darwin uses working-tree contents of Git-selected files." >&2
    fi
    just --justfile "{{justfile()}}" sync-omniwm-pin
    # Record the active generation so the upgrade list survives the switch.
    profile=/nix/var/nix/profiles/system
    previous=$(readlink -f "$profile" 2>/dev/null || true)
    previous_link=$(readlink "$profile" 2>/dev/null || true)
    # sudo starts a root shell where nix-command/flakes are disabled by default;
    # NIX_CONFIG propagates them to the darwin-rebuild child as well. -H avoids
    # Nix's "$HOME is not owned by you" warning when sudo preserves the caller's HOME.
    if ! sudo -H env NIX_CONFIG="experimental-features = nix-command flakes" \
        nix run "{{dotfiles-dir}}#darwin-rebuild" -- switch --flake "{{dotfiles-dir}}#maca"; then
        echo "❌ darwin-rebuild failed." >&2
        echo "   If activation was interrupted, roll back with:" >&2
        echo "   sudo darwin-rebuild switch --rollback" >&2
        exit 1
    fi
    # Print the generation diff and reclaim old user generations, matching
    # nixos-switch. System generations are collected by nix.gc in darwin/maca.nix.
    bash "{{dotfiles-dir}}/scripts/nix-switch-finish.sh" \
        "$profile" "$previous" "$previous_link"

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

# Build and install the ephemeral runner controller and validate it as root.
# The controller accepts only the `gh` client compiled into it, so the pin here
# is the module's fixed `ghClient`, which nixpkgs updates do not move. Rerun this
# after changing that version, before `just nixos-switch`. It is linked statically because the units run with
# ProtectHome=tmpfs and a nix-shell-linked build would lose its store paths to
# nix-gc. Set TENDERPAD_DIR if the checkout is not in its usual place.
# After this, only the fine-grained token and `just nixos-switch` remain: see
# docs/nixos-framearch-migration.md.
nixos-runner-controller:
    #!/usr/bin/env bash
    set -euo pipefail
    crate="${TENDERPAD_DIR:-$HOME/projects/ehb/aanbestedingen}/infra/runner-controller"
    stage="${XDG_CACHE_HOME:-$HOME/.cache}/runner-artifacts/controller-build"
    target=/opt/aanbestedingen-runner/controller
    [ -d "$crate" ] || { echo "crate not found at $crate (set TENDERPAD_DIR)" >&2; exit 1; }

    # The renderer writes this exact path into /etc/aanbestedingen-runner/config.json.
    hint="ghClient in nixos/fram/runner-controller.nix"
    repo="${DOTFILES_DIR:-$HOME/dotfiles}"
    [ -f "$repo/flake.nix" ] || { echo "no flake at $repo (set DOTFILES_DIR)" >&2; exit 1; }
    system="git+file://$repo#nixosConfigurations.fram.config"
    gh_dir=$(nix build --no-link --print-out-paths \
        "$system.services.framearchRunnerController.ghClient")
    gh="$gh_dir/bin/gh"
    static=$(nix build --no-link --print-out-paths nixpkgs#glibc.static | head -1)

    echo "building the controller pinned to $gh ($hint)"
    mkdir -p "$stage"
    ( cd "$crate" && nix shell nixpkgs#gcc --command env -u RUSTUP_TOOLCHAIN \
        TENDERPAD_RUNNER_GH_BINARY="$gh" \
        RUSTFLAGS="-C target-feature=+crt-static -L native=$static/lib" \
        CARGO_TARGET_DIR="$stage" \
        cargo build --release --target x86_64-unknown-linux-gnu ) >/dev/null
    built="$stage/x86_64-unknown-linux-gnu/release/aanbestedingen-runner-controller"
    got=$("$built" --print-gh-binary)
    [ "$got" = "$gh" ] || { echo "built against $got, not $gh" >&2; exit 1; }
    if nix shell nixpkgs#binutils --command readelf -d "$built" | grep -q NEEDED; then
        echo "$built still has dynamic dependencies; the units cannot reach them" >&2
        exit 1
    fi
    echo "  static, gh pin verified"

    # A running job's cleanup would otherwise meet a binary that rejects its config.
    if systemctl is-active --quiet aanbestedingen-runner.service; then
        echo "a CI job is running on this controller; retry when it finishes" >&2
        exit 1
    fi
    sudo install -d -m 0755 -o root -g root "$(dirname "$target")"
    sudo install -m 0755 -o root -g root "$built" "$target"
    # Verify what landed, not what was built.
    [ "$(sudo sha256sum "$target" | cut -d' ' -f1)" = "$(sha256sum "$built" | cut -d' ' -f1)" ] \
        || { echo "$target does not match the build" >&2; exit 1; }
    [ "$(sudo "$target" --print-gh-binary)" = "$gh" ] || { echo "landed gh pin differs" >&2; exit 1; }
    echo "  installed $target"

    # tmpfiles rules run in `systemd-tmpfiles-setup` at boot, and a switch does
    # not apply newly added ones, so a directory this module gains would otherwise
    # wait for the next reboot before the first job could use it. Applying the
    # rules here is idempotent and costs milliseconds.
    sudo "$(command -v systemd-tmpfiles)" --create

    # The module renders the config only once it is enabled, so before the first
    # switch there is nothing to validate against. /etc is the marker because it
    # is the human-readable view; the check itself loads the store path below.
    if [ ! -e /etc/aanbestedingen-runner/config.json ]; then
        echo
        echo "The controller is installed. Remaining, in order:"
        echo "  1. root-owned 0600 token file /var/lib/aanbestedingen-runner/github-token"
        echo "     (fine-grained: Administration read+write, Actions read)"
        echo "  2. services.framearchRunnerController = { enable = true;"
        echo "     binary = \"/opt/aanbestedingen-runner/controller\"; };"
        echo "     in nixos/fram/default.nix"
        echo "  3. just nixos-switch"
        echo "  4. just nixos-runner-controller again, to validate the rendered config"
        exit 0
    fi
    # The units read the rendered config as a store path, not /etc: the module
    # renders /etc through `environment.etc`, and the crate refuses a symlinked
    # config file. Build the module's own file rather than guessing, so the check
    # validates exactly what systemd loads after the next switch.
    config_path=$(nix build --no-link --print-out-paths \
        "$system.environment.etc.\"aanbestedingen-runner/config.json\".source")
    sudo "$target" check-config --require-credential --config "$config_path"
    echo "config valid ($config_path)"
    if [ "$(readlink -f /etc/aanbestedingen-runner/config.json)" = "$config_path" ]; then
        echo "the starter will boot a VM for the next queued job"
    else
        echo "run \`just nixos-switch\` now: until then CI has no runner"
    fi

# Store the CI controller's fine-grained token root-only, or rotate it.
# The token is the entire credential: /etc/aanbestedingen-runner/config.json is
# rendered by Nix with `credential_source: token-file`, so replacing this file is
# how it rotates. Do not run infra/runner-controller/setup-credential.sh instead:
# its last stage rewrites that config, which here is a read-only store symlink,
# and it expects the Arch binary path /usr/local/libexec.
# The token reaches `install` through stdin, never argv, so it cannot appear in a
# process listing.
nixos-ci-token:
    #!/usr/bin/env bash
    set -euo pipefail
    state="${RUNNER_STATE:-/var/lib/aanbestedingen-runner}"
    token="$state/github-token"
    sudo install -d -m 0700 -o root -g root "$state"
    if sudo test -s "$token"; then
        echo "a token is already stored at $token ($(sudo stat -c '%U:%G %a' "$token"))"
        read -r -p "replace it? [y/N] " answer
        case "$answer" in
            [yY]|[yY][eE][sS]) ;;
            *) echo "kept the stored token"; exit 0 ;;
        esac
    fi
    echo "create it at https://github.com/settings/personal-access-tokens/new"
    echo "  repository access: only huaxel/tenderpad"
    echo "  Administration: Read and write   (register and delete one runner)"
    echo "  Actions: Read                    (see that a job is queued)"
    echo "  every other permission: No access"
    read -r -s -p "paste the token (hidden): " pasted
    echo
    [ -n "$pasted" ] || { echo "no token entered" >&2; exit 1; }
    case "$pasted" in
        *[[:space:]]*) echo "the token must not contain whitespace" >&2; exit 1 ;;
    esac
    printf '%s\n' "$pasted" | sudo install -m 0600 -o root -g root /dev/stdin "$token"
    unset pasted
    [ "$(sudo stat -c '%U:%G %a' "$token")" = "root:root 600" ] \
        || { echo "❌ $token is not root:root 0600" >&2; exit 1; }
    echo "✅ stored $token root-only"

# Install every root-owned input the ephemeral CI runner controller needs.
# Re-runnable: the token recipe keeps a stored token unless you say otherwise,
# and the artifacts are staged once and hash-checked before and after install.
# What remains afterwards is `just nixos-switch` (which renders the controller's
# config) and `just nixos-runner-controller` again to validate it as root.
nixos-ci-activate:
    #!/usr/bin/env bash
    set -euo pipefail
    just nixos-ci-token
    just nixos-runner-artifacts
    just nixos-runner-controller
    echo
    echo "Next, in this order:"
    echo "  1. just nixos-switch             renders /etc/aanbestedingen-runner/config.json"
    echo "  2. just nixos-runner-controller  re-runs check-config --require-credential"
    echo "  3. just nixos-ci-prove           reruns the queued CI run on main and watches it"
    echo
    echo "Step 3 needs about 24 GiB of MemAvailable: the controller refuses to boot a"
    echo "16 GiB guest without an 8 GiB host reserve (src/preflight.rs)."

# Rerun the queued CI run on main and watch it. This is the end-to-end proof:
# the starter mints one JIT runner, boots one disposable VM, the job runs there,
# and the guest, its network rules, its disks and the registration all disappear.
nixos-ci-prove:
    #!/usr/bin/env bash
    set -euo pipefail
    repo=huaxel/tenderpad
    id=$(gh run list --repo "$repo" --branch main --status queued --limit 1 \
        --json databaseId --jq '.[0].databaseId')
    if [ -z "$id" ] || [ "$id" = "null" ]; then
        echo "no queued run on main; queue one:" >&2
        echo "  gh workflow run ci.yml --repo $repo --ref main" >&2
        exit 1
    fi
    echo "→ rerunning $id"
    gh run rerun "$id" --repo "$repo"
    echo "→ watching; Ctrl-C leaves it running on GitHub"
    gh run watch "$id" --repo "$repo" --exit-status

# Validate and activate one Home Manager profile.
# Profile is the flake's host key, not the OS hostname:
# fram -> juan@fram.
# Usage: just nix-switch juan@fram (or juan@maca)
nix-switch profile:
    #!/usr/bin/env bash
    set -euo pipefail
    # Refuse standalone activation on NixOS by default. Both system flakes
    # own the Home Manager profile; on Fram the standalone variant also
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
    # The platform probe alone cannot distinguish the x86_64 Debian servers.
    case "$1" in
        juan@acer|juan@leno)
            if [[ "$(hostname -s)" != "${1#*@}" ]]; then
                echo "Refusing $1: this profile is for host ${1#*@} only." >&2
                exit 1
            fi ;;
    esac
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
    # 2026-12-05 a `juan@winx` switch run on fram stopped rex.service
    # and left the tailnet endpoint offline. Every profile writes
    # ~/.config/host-profile, so a machine activated once knows its own key;
    # the OS/arch probe only covers the first run on a fresh machine, where no
    # marker exists yet and two x86_64 Linux boxes are indistinguishable.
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
        juan@maca) want_os=Darwin want_arch=arm64 want_wsl=no ;;
        juan@rasp) want_os=Linux want_arch=aarch64 want_wsl=no ;;
        juan@winx) want_os=Linux want_arch=x86_64 want_wsl=yes ;;
        juan@fram | juan@leno | juan@acer) want_os=Linux want_arch=x86_64 want_wsl=no ;;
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
    # Evaluate all profiles, then build only the selected switch target.
    if [[ "{{profile}}" == 'juan@maca' && "$(uname -s)" == Darwin ]]; then
        just --justfile "{{justfile()}}" sync-omniwm-pin
    fi
    nix flake check --all-systems --no-build
    # Back up pre-existing paths during the Home Manager handoff.
    nix run ".#home-manager" -- -b hm-backup switch --flake '.#{{profile}}'
    if [[ "$1" == 'juan@maca' && "$(uname -s)" == Darwin ]]; then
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
pi-fast *args:
    #!/usr/bin/env bash
    exec pi --no-extensions --no-skills --no-prompt-templates --no-themes --thinking low "$@"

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

# Run the full pi health check (terminal summary). Pass `--json` for machine-readable output.
pi-healthcheck *args="":
    #!/usr/bin/env bash
    cd "{{dotfiles-dir}}" && exec ./bin/pi-healthcheck {{args}}
