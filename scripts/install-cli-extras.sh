#!/usr/bin/env bash
# Install CLI tools outside Homebrew: npm global, pnpm global, uv tools
# Optional workstation tools; run after bootstrap.sh.

set -euo pipefail

info()  { echo "  $*"; }
warn()  { echo "  ⚠️  $*"; }

os=$(uname -s)
echo "━━━ CLI extras (npm/pnpm/uv) ━━━"

# ─────────────────────────────────────────────────────────────
# npm global packages
# ─────────────────────────────────────────────────────────────
if command -v npm &>/dev/null; then
    NPM_PACKAGES=(
        "@sap/cds-dk"
        "@sap/cds-ts"
        "@sap/cds-tsx"
        "@jules-commerce/cli"
        "mcp-remote"
        "mcp-remote-client"
        "ccusage"
        "mbt"
    )

    # Homebrew owns Claude Code on macOS; on Linux respect any existing install.
    if [[ "$os" != Darwin ]] && ! command -v claude &>/dev/null; then
        NPM_PACKAGES+=("@anthropic-ai/claude-code")
    fi

    for pkg in "${NPM_PACKAGES[@]}"; do
        name=$(basename "$pkg")
        if command -v "$name" &>/dev/null; then
            info "✅ $pkg already installed"
        else
            info "Installing $pkg..."
            if npm install -g "$pkg" 2>/dev/null; then info "  ✅ $pkg"; else warn "Failed to install $pkg"; fi
        fi
    done
else
    warn "npm not available — skipping npm global packages"
fi

# ─────────────────────────────────────────────────────────────
# pnpm global packages
# ─────────────────────────────────────────────────────────────
if command -v pnpm &>/dev/null; then
    PNPM_PACKAGES=(
        "wrangler"
    )

    for pkg in "${PNPM_PACKAGES[@]}"; do
        name=$(basename "$pkg")
        if pnpm list -g --depth=0 2>/dev/null | grep "$pkg" >/dev/null; then
            info "✅ $pkg already installed (pnpm)"
        else
            info "Installing $pkg via pnpm..."
            if pnpm add -g "$pkg" 2>/dev/null; then info "  ✅ $pkg"; else warn "Failed to install $pkg via pnpm"; fi
        fi
    done
else
    warn "pnpm not available — skipping pnpm global packages"
fi

# ─────────────────────────────────────────────────────────────
# uv tools
# ─────────────────────────────────────────────────────────────
if [[ "$os" == Darwin ]]; then
    if ! command -v uv &>/dev/null; then
        warn "uv not available — skipping osxphotos"
    elif uv tool list 2>/dev/null | grep '^osxphotos ' >/dev/null; then
        info "✅ osxphotos already installed (uv)"
    elif uv tool install osxphotos; then
        info "  ✅ osxphotos"
    else
        warn "Failed to install osxphotos"
    fi
fi

echo "━━━ CLI extras complete ━━━"
