#!/usr/bin/env bash
# Bootstrap script for new machines.
# Usage: git clone <repo> ~/dotfiles && cd ~/dotfiles && ./bootstrap.sh
#
# Idempotent — safe to re-run. macOS path is fully automated:
#   Homebrew → prerequisites → Home Manager → brew bundle → macOS defaults
#
# Env toggles:
#   SKIP_BREW_BUNDLE=1    don't install the full Brewfile
#   SKIP_MACOS_DEFAULTS=1 don't apply macOS system defaults
#   INSTALL_SYSTEM_CONFIG=1 install this repo's host-specific /etc files (Linux)
#   SKIP_NIX_HOME=1         skip Nix/Home Manager setup (not recommended)
#   INSTALL_NIX_HOME=0      legacy alias for SKIP_NIX_HOME=1
#   NIX_PROFILE=...         explicitly choose a standalone Home Manager profile

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR" || exit 1

# Clear stale env vars from Homebrew pi wrapper (migrated to pnpm global)
unset PI_SKIP_VERSION_CHECK

OS="$(uname -s)"
host=$(hostname -s 2>/dev/null || hostname)
profile=${NIX_PROFILE:-}

# The Debian servers have a minimal profile, not a workstation bootstrap.
server_profile=
case "$profile" in
    juan@acerpepe|juan@lenovo-lola) server_profile=$profile ;;
esac
case "$OS:$host" in
    Linux:acerpepe|Linux:lenovo-lola) server_profile=juan@$host ;;
esac
if [[ -n $server_profile ]]; then
    printf 'Workstation bootstrap is not for Debian server profiles. On the matching server, use: just nix-switch %s\n' "$server_profile" >&2
    exit 1
fi

# Select a standalone profile before sudo, package installs, or file changes.
if [[ ${SKIP_NIX_HOME:-0} != 1 && ${INSTALL_NIX_HOME:-1} != 0 && -z $profile ]]; then
    case "$OS:$host" in
        Darwin:mac-juan)       profile=juan@macbook ;;
        Linux:framearch-juan)  profile=juan@framearch ;;
        Linux:liedelpi)        profile=juan@liedelpi ;;
        *)
            printf 'No automatic Home Manager profile for %s (%s).\n' "$host" "$OS" >&2
            echo 'For standalone setup, set NIX_PROFILE explicitly: juan@macbook, juan@framearch, or juan@liedelpi.' >&2
            echo 'On NixOS (including WSL), use just nixos-switch instead.' >&2
            exit 1 ;;
    esac
fi

# ─────────────────────────────────────────────────────────────────
# Helper: fail gracefully instead of crashing
# ─────────────────────────────────────────────────────────────────
warn()  { echo "  ⚠️  $*"; }
info()  { echo "  $*"; }
step()  { echo ""; echo "━━━ $* ━━━"; }
CRITICAL_FAILURES=0
critical() { echo "  ❌ $*"; CRITICAL_FAILURES=$((CRITICAL_FAILURES + 1)); }

# Portable SHA-256 (macOS ships shasum; Linux ships sha256sum)
sha256_of() {
    if command -v sha256sum &>/dev/null; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

# On Darwin, Nix owns the bootstrap tools (git, age, sops, just, mas). Homebrew
# is installed only for the GUI casks; no brew formula is a prerequisite.
# Tools built here are put on PATH for this script and are GC-rooted later by
# the Home Manager profile (all five are in home.packages).
NIX_BOOTSTRAP_READY=0
ensure_nix_darwin() {
    if [ "${NIX_BOOTSTRAP_READY:-0}" = 1 ]; then return 0; fi
    if ! command -v nix &>/dev/null; then
        info "Installing Nix (multi-user daemon)..."
        if ! sh <(curl --proto '=https' --tlsv1.2 -L https://nixos.org/nix/install) --daemon; then
            critical "Nix installation failed — install it manually, then run: just nix-switch juan@macbook"
            return 1
        fi
    fi
    if [ -f /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh ]; then
        # shellcheck disable=SC1091
        . /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
    fi
    if ! command -v nix &>/dev/null; then
        critical "Nix unavailable — install it manually"
        return 1
    fi
    nix_config="${NIX_CONFIG:-}"
    case "$nix_config" in
        *"experimental-features"*) ;;
        *) nix_config="${nix_config}
experimental-features = nix-command flakes" ;;
    esac
    export NIX_CONFIG="$nix_config"

    bootstrap_paths=""
    for tool in git age sops just mas; do
        tool_paths=""
        if outs=$(nix build --no-link --print-out-paths "nixpkgs#$tool" 2>/dev/null); then
            while IFS= read -r out; do
                if [ -n "$out" ] && [ -d "$out/bin" ]; then
                    tool_paths="${tool_paths:+$tool_paths:}$out/bin"
                fi
            done <<< "$outs"
        fi
        if [ -n "$tool_paths" ]; then
            bootstrap_paths="${bootstrap_paths:+$bootstrap_paths:}$tool_paths"
        else
            warn "Could not fetch Nix bootstrap tool: $tool"
        fi
    done
    if [ -n "$bootstrap_paths" ]; then
        PATH="$bootstrap_paths:$PATH"
        export PATH
    fi
    NIX_BOOTSTRAP_READY=1
}

# ─────────────────────────────────────────────────────────────────
# Sudo — ask upfront, keep alive for the whole run.
# brew bundle and macos defaults both need it.
# ─────────────────────────────────────────────────────────────────
if [ "$OS" = "Darwin" ]; then
    sudo -v
    while true; do sudo -n true; sleep 60; kill -0 "$$" 2>/dev/null || exit; done 2>/dev/null &
fi

step "1/9 — Homebrew + core prerequisites"

if [ "$OS" = "Darwin" ]; then
    if ! command -v brew &>/dev/null; then
        info "Installing Homebrew..."
        # Download first so the installer is inspectable and its hash is recorded.
        # Upstream publishes no checksum for install.sh, so the printed hash is a
        # change-detection record, not a verification. Review the file before
        # re-running bootstrap on a machine you do not control.
        brew_installer="$(mktemp "${TMPDIR:-/tmp}/homebrew-install.XXXXXX")"
        if curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh -o "$brew_installer"; then
            info "Homebrew install.sh sha256: $(sha256_of "$brew_installer")"
            NONINTERACTIVE=1 /bin/bash "$brew_installer"
            rm -f "$brew_installer"
        else
            critical "Could not download the Homebrew installer"
            rm -f "$brew_installer"
        fi
    fi
    # Make brew available (Apple Silicon vs Intel).
    if [ -x /opt/homebrew/bin/brew ]; then
        eval "$(/opt/homebrew/bin/brew shellenv)"
    elif [ -x /usr/local/bin/brew ]; then
        eval "$(/usr/local/bin/brew shellenv)"
    fi

    # Nix owns the bootstrap tools; Homebrew is only for the GUI casks. When
    # Home Manager is deliberately skipped, keep the brew path so an opt-out
    # bootstrap still has git/age/sops/mas.
    if [ "${SKIP_NIX_HOME:-0}" = "1" ] || [ "${INSTALL_NIX_HOME:-1}" = "0" ]; then
        info "Installing core prerequisites (git, age, sops, mas)..."
        brew install git age sops mas 2>/dev/null || brew install git age sops mas
    else
        ensure_nix_darwin
    fi
fi

step "2/9 — Enable git hooks"

if [ -d .githooks ]; then
    git config core.hooksPath .githooks
    info "Git hooks enabled from .githooks/"
fi

# Linear history: rebase local commits on pull instead of merging (avoids
# spurious merge commits/conflicts when 3 machines drift independently)
git config pull.rebase true

# Single quotes are deliberate: $(...) must expand when git runs the filter
# at clean time, not now while writing the config value.
# shellcheck disable=SC2016
git config filter.strip-pi-machine-config.clean \
    'node "$(git rev-parse --show-toplevel)/scripts/strip-pi-machine-config.mjs"' 2>/dev/null || true
# Only clean rewrites settings. Checkout needs no Node runtime.
git config filter.strip-pi-machine-config.smudge cat

step "3/9 — Age key (for secret decryption)"

AGE_KEY="$HOME/.config/sops/age/keys.txt"
DARWIN_SYSTEM_ACTIVATED=0
if command -v age-keygen &>/dev/null && [ ! -f "$AGE_KEY" ]; then
    echo ""
    echo "   No age key found at $AGE_KEY"
    echo "   If you have an existing key (1Password / backup), restore it there now."
    echo "   Otherwise generating a NEW machine key — note: existing secrets won't"
    echo "   decrypt until you authorize this key in .sops.yaml and rotate them."
    mkdir -p "$(dirname "$AGE_KEY")"
    age-keygen -o "$AGE_KEY"
    echo ""
    echo "   👉 Public key (add to .sops.yaml, then re-encrypt all secrets):"
    age-keygen -y "$AGE_KEY" 2>/dev/null || true
    echo ""
fi

# On macOS, SOPS 3.13+ looks for the key at a different default path.
# Symlink so it's found automatically without setting SOPS_AGE_KEY_FILE.
if [ "$OS" = "Darwin" ] && [ -f "$AGE_KEY" ]; then
    new_sops_key="$HOME/Library/Application Support/sops/age/keys.txt"
    if [ ! -f "$new_sops_key" ] && [ ! -L "$new_sops_key" ]; then
        mkdir -p "$(dirname "$new_sops_key")"
        ln -sf "$AGE_KEY" "$new_sops_key"
        info "Symlinked SOPS key: $new_sops_key → $AGE_KEY"
    fi
fi

step "4/9 — Link each catalog skill into ~/.agents/skills"

AGENTS_DIR="$HOME/.agents"
AGENTS_SKILLS="$AGENTS_DIR/skills"
SKILLS_SOURCE="$SCRIPT_DIR/skills"

if ! python3 "$SCRIPT_DIR/scripts/skill_bundle.py" hydrate --checkout "$SCRIPT_DIR"; then
    critical "Could not restore the skill catalogs (requires Python 3 and a full Git checkout)"
    exit 1
fi

# Harnesses discover skills through ~/.agents/skills, and some of them install
# their own skills into that path when they start. Keep it a real directory of
# per-skill links instead of one link to the checkout: an install then lands
# beside the catalog instead of inside Git, where the next commit would carry it.
# A real directory predating this layout is kept as-is; bootstrap must never
# delete user-authored skills.
mkdir -p "$AGENTS_DIR"

if [ -L "$AGENTS_SKILLS" ]; then
    existing_target="$(readlink "$AGENTS_SKILLS")"
    if [ "$existing_target" = "$SKILLS_SOURCE" ] || [ ! -e "$AGENTS_SKILLS" ]; then
        rm "$AGENTS_SKILLS"
        info "Replacing the catalog symlink with a directory of per-skill links"
    else
        warn "Leaving ~/.agents/skills alone: it links to $existing_target"
    fi
fi

if [ ! -L "$AGENTS_SKILLS" ]; then
    mkdir -p "$AGENTS_SKILLS"
    linked_count=0
    for skill_path in "$SKILLS_SOURCE"/*/; do
        [ -d "$skill_path" ] || continue
        skill_source="${skill_path%/}"
        skill_link="$AGENTS_SKILLS/$(basename "$skill_source")"
        # Keep harness-local overrides and anything a tool already installed.
        if [ -e "$skill_link" ] || [ -L "$skill_link" ]; then
            continue
        fi
        ln -s "$skill_source" "$skill_link"
        linked_count=$((linked_count + 1))
    done
    info "Linked $linked_count catalog skill(s) into ~/.agents/skills"
fi

step "5/9 — Prepare local configuration"

# Keep npm credentials outside Git and outside the Nix store. Home Manager
# links this file into place after it exists.
NPMRC_SOURCE="$SCRIPT_DIR/npmrc"
if [ -L "$NPMRC_SOURCE" ] && [ ! -e "$NPMRC_SOURCE" ]; then
    rm "$NPMRC_SOURCE"
fi
if [ ! -e "$NPMRC_SOURCE" ]; then
    (umask 077; : > "$NPMRC_SOURCE")
    info "Created empty $NPMRC_SOURCE; add registry credentials locally if needed."
fi

# Linux /etc config is host-specific (paths, GPU backend, and service settings),
# so it is opt-in rather than part of generic bootstrap.
if [ "$OS" = "Linux" ] && [ "${INSTALL_SYSTEM_CONFIG:-0}" = "1" ] && [ -x ./etc/install-system-config.sh ]; then
    info "Installing system config (/etc)..."
    sudo ./etc/install-system-config.sh || warn "system config install skipped/failed"
elif [ "$OS" = "Linux" ]; then
    info "Skipping host-specific /etc config (set INSTALL_SYSTEM_CONFIG=1 to install)"
fi

step "6/9 — Install packages"

case "$OS" in
    Darwin)
        BREWFILE="$SCRIPT_DIR/config/Brewfile"
        if [ "${SKIP_BREW_BUNDLE:-0}" = "1" ]; then
            info "SKIP_BREW_BUNDLE=1 — skipping."
        elif [ ! -f "$BREWFILE" ]; then
            warn "Brewfile not found at $BREWFILE"
        else
            # Trust any taps in the Brewfile (e.g. steipete/tap for codexbar)
            grep '^tap ' "$BREWFILE" 2>/dev/null | while IFS= read -r tap_line; do
                tap="${tap_line#tap \"}"
                tap="${tap%\"}"
                brew trust "$tap" 2>/dev/null || true
            done

            # Phase 1: taps, formulae, and casks. Exclude App Store entries:
            # `brew bundle` otherwise attempts them before we can check whether
            # this fresh machine is signed in to the App Store.
            info "Installing formulae + casks (this will take a while)..."
            brewfile_without_mas=$(mktemp "${TMPDIR:-/tmp}/dotfiles-brewfile.XXXXXX")
            grep -v '^mas "' "$BREWFILE" > "$brewfile_without_mas"
            if ! brew bundle --file="$brewfile_without_mas"; then
                critical "Some Homebrew packages failed — review output above"
            fi
            rm -f "$brewfile_without_mas"

            # Phase 2: App Store apps. mas 7 removed its old `account`
            # subcommand, so attempt only missing apps and report failures.
            # A signed-out machine remains usable and gets a clear next step.
            info "Installing missing App Store apps..."
            grep '^mas "' "$BREWFILE" | while IFS= read -r line; do
                app_name=$(echo "$line" | sed -n 's/^mas "\(.*\)", id: \([0-9]*\)/\1/p')
                app_id=$(echo "$line" | sed -n 's/^mas "\(.*\)", id: \([0-9]*\)/\2/p')
                if [ -z "$app_name" ] || [ -z "$app_id" ]; then continue; fi
                if ! mas list 2>/dev/null | awk '{print $1}' | grep -qx "$app_id"; then
                    info "  Installing $app_name..."
                    mas install "$app_id" 2>/dev/null || \
                        warn "Failed to install $app_name — sign in to App Store.app and retry"
                fi
            done
        fi
        ;;
    Linux)
        if ! command -v pacman &>/dev/null; then
            warn "No pacman found — install packages manually."
        else
            # Home Manager owns the portable user CLI baseline. Keep this
            # list limited to bootstrap prerequisites and Arch/native tools.
            # git/just/age/sops remain bootstrap exceptions: they are needed
            # before or during the first Home Manager activation.
            packages=(
                git just age sops
                procs dust duf bottom opencode
                gnupg make curl wget tree
            )
            extra=()
            pacman -Qi usage &>/dev/null || extra+=("usage")

            missing=()
            for pkg in "${packages[@]}" "${extra[@]}"; do
                pacman -Qi "$pkg" &>/dev/null || missing+=("$pkg")
            done

            if [ ${#missing[@]} -gt 0 ]; then
                info "Installing: ${missing[*]}"
                sudo pacman -S --noconfirm "${missing[@]}"
            fi

            # AUR
            if command -v paru &>/dev/null || command -v yay &>/dev/null; then
                aur_cmd=$(command -v paru || command -v yay)
                for pkg in viddy llama.cpp pi-coding-agent; do
                    pacman -Qi "$pkg" &>/dev/null || \
                        $aur_cmd -S --noconfirm "$pkg" 2>/dev/null || \
                        warn "Failed to install AUR package: $pkg"
                done
            fi
        fi
        ;;
esac

step "7/9 — Nix + Home Manager"

# Nushell, Starship, session variables, and several shared configs are now
# Home Manager-owned. Skipping this step leaves a fresh machine incomplete.
if [ "${SKIP_NIX_HOME:-0}" = "1" ] || [ "${INSTALL_NIX_HOME:-1}" = "0" ]; then
    warn "Skipping Nix/Home Manager — canonical shell and shared configs will not be activated"
    # Keep models and secrets usable when declarative activation is opted out.
    case "$OS" in
        Darwin*) model_platform="macos"; model_base="$HOME/.cache/huggingface/hub" ;;
        *)       model_platform="linux"; model_base="/mnt/ai_models/models" ;;
    esac
    "$SCRIPT_DIR/scripts/render-llama-models.sh" "$model_platform" "$model_base" \
        "$HOME/.config/llama.cpp/models.ini"
    "$SCRIPT_DIR/scripts/deploy-secrets.sh"
else
    if ! command -v nix &>/dev/null; then
        case "$OS" in
            Darwin)
                ensure_nix_darwin
                ;;
            Linux)
                if command -v pacman &>/dev/null; then
                    info "Installing Nix..."
                    sudo pacman -S --needed --noconfirm nix || \
                        critical "Nix installation failed — install it manually, then run: just nix-switch <profile>"
                    sudo systemctl enable --now nix-daemon.socket 2>/dev/null || \
                        critical "Could not start nix-daemon.socket — start it before Home Manager activation"
                else
                    critical "Nix is not installed and this OS has no supported automatic installer"
                fi
                ;;
            *)
                critical "Nix is not installed — install it manually before Home Manager activation"
                ;;
        esac
    fi

    # The installer places the daemon profile outside the normal Homebrew/PATH
    # locations. Load it in this process so the activation below works now.
    if [ -f /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh ]; then
        # shellcheck disable=SC1091
        . /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
    fi

    if ! command -v nix &>/dev/null; then
        critical "Nix unavailable — run Home Manager manually after installation"
    elif [ ! -f "$AGE_KEY" ]; then
        critical "Age key missing — restore $AGE_KEY before Home Manager activation"
    else
        # Ensure flakes work even on a fresh non-NixOS install, without
        # overwriting any existing user or daemon Nix configuration.
        nix_config="${NIX_CONFIG:-}"
        case "$nix_config" in
            *"experimental-features"*) ;;
            *) nix_config="${nix_config}
experimental-features = nix-command flakes" ;;
        esac
        if [ "$OS" = "Darwin" ] && [ "$profile" = "juan@macbook" ]; then
            info "Activating nix-darwin + Home Manager profile: $profile"
            if just darwin-switch; then
                DARWIN_SYSTEM_ACTIVATED=1
            else
                critical "nix-darwin activation failed — run manually: just darwin-switch"
            fi
        else
            info "Activating Home Manager profile: $profile"
            if ! NIX_CONFIG="$nix_config" just nix-switch "$profile"; then
                critical "Home Manager activation failed — run manually: just nix-switch $profile"
            fi
        fi
        # Home Manager cannot update this shell's parent environment. Put the
        # activated CLI profile first so the remaining bootstrap steps use Nix
        # tools rather than falling back to Homebrew duplicates.
        if [ -d "$HOME/.nix-profile/bin" ]; then
            PATH="$HOME/.nix-profile/bin:$PATH"
            export PATH
        fi
    fi
fi

step "8/9 — macOS system defaults"

# macbook gets these declaratively from nix-darwin (DARWIN_SYSTEM_ACTIVATED).
# The script remains only as the SKIP_NIX_HOME / failed-switch fallback.
if [ "$OS" = "Darwin" ] && [ "${SKIP_MACOS_DEFAULTS:-0}" != "1" ] \
    && [ "${DARWIN_SYSTEM_ACTIVATED:-0}" != "1" ] && [ -x ./macos/defaults.sh ]; then
    ./macos/defaults.sh || warn "macOS defaults step had issues"
fi

step "9/9 — Post-install setup"

# Generate Nushell integrations after package installation. Missing tools are
# skipped so this remains safe on partial or minimal bootstrap environments.
if [ -x "$SCRIPT_DIR/scripts/setup-nushell.sh" ]; then
    info "Setting up Nushell integrations..."
    "$SCRIPT_DIR/scripts/setup-nushell.sh" || warn "Nushell integration setup had issues"
fi

# Materialize pi extensions from settings.json. Regenerates the untracked
# pi/agent/npm manifest and installs missing packages (pi's update logic
# installs anything listed but not present). No-op when pi is missing or
# everything is already up to date.
if command -v pi &>/dev/null; then
    info "Syncing pi extensions (pi update --extensions)..."
    (cd "$SCRIPT_DIR" && pi update --extensions) || \
        warn "pi extension sync failed — run manually: pi update --extensions"
else
    warn "pi not found — skipping extension sync (install pi, then run: pi update --extensions)"
fi

# Set Nushell as the default interactive shell.
NU_PATH=$(command -v nu 2>/dev/null)
if [ -z "$NU_PATH" ]; then
    warn "Nushell not found — skipping default-shell change. Install it (brew install nushell / paru -S nushell) and re-run, or run: chsh -s \"$(command -v nu)\""
else
    if [ "$OS" = "Darwin" ]; then
        CURRENT_SHELL=$(dscl . -read /Users/"$USER" UserShell 2>/dev/null | awk '{print $2}')
    else
        CURRENT_SHELL=$(getent passwd "$USER" 2>/dev/null | cut -d: -f7)
    fi
    if [ "$CURRENT_SHELL" != "$NU_PATH" ]; then
        # Add to /etc/shells if not present (needed for chsh to accept it)
        if ! grep -qF "$NU_PATH" /etc/shells 2>/dev/null; then
            echo "$NU_PATH" | sudo tee -a /etc/shells >/dev/null
            info "Added Nushell to /etc/shells"
        fi
        chsh -s "$NU_PATH" 2>/dev/null || sudo chsh -s "$NU_PATH" "$USER" 2>/dev/null || warn "Could not set Nushell as default shell — run: chsh -s $NU_PATH"
        info "Default shell changed to Nushell (log out/in to apply)"
    else
        info "Nushell is already the default shell"
    fi
fi

# ─────────────────────────────────────────────────────────────────
# Done
# ─────────────────────────────────────────────────────────────────
echo ""
if [ "$CRITICAL_FAILURES" -gt 0 ]; then
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "  ❌ Dotfiles deployment incomplete: $CRITICAL_FAILURES critical failure(s)"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "  Resolve the errors above, then re-run ./bootstrap.sh."
    exit 1
fi

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  ✅ Dotfiles deployed successfully"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""
echo "  Next steps:"
echo "    1. Restart your shell (or log out/in for defaults to apply)"
echo "    2. Sign into the App Store to install mas apps:"
echo "         brew bundle --file=$SCRIPT_DIR/config/Brewfile"
echo "    3. If secrets didn't decrypt: add this machine's age key to"
echo "       .sops.yaml, re-encrypt secrets, then run: just nix-switch <profile>"
echo ""
echo "  🔑 Manual restore (copy from old machine if not done):"
echo "     ~/.config/sops/age/keys.txt   ← decrypts secrets"
echo "     ~/.ssh/                        ← git + server access"
echo "     ~/.gnupg/                      ← commit signing"
echo ""
