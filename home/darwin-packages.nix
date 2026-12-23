# macOS CLI toolchain owned by Nix.
#
# These were Homebrew formulae. All are pure command-line tools with cached
# aarch64-darwin builds, so moving them here costs no compile time.
#
# Division of responsibility after this module:
#   Nix    - CLI tools and dev toolchain (this file + common.nix)
#   Brew   - GUI applications (casks), kexts/daemons, and the runtime tools
#            deliberately left out (see darwin/macbook.nix homebrew.casks)
#
# When adding a CLI tool, put it here (or in common.nix), never in Homebrew.
# Two managers installing one binary shadow each other silently,
# and which one wins is not obvious: in an interactive zsh `/opt/homebrew/bin`
# comes before `~/.nix-profile/bin`, so an older brew copy of a tool can quietly
# take precedence over the Nix one. Leftovers are not a fallback, they are a
# second version of the same command.
#
# Kept on Homebrew on purpose (not listed here):
#
# Shims that disappeared with the brew copies, none of them referenced by this
# repo or by any shell history: the g-prefixed coreutils aliases (Nix ships the
# unprefixed names), automake-1.20/aclocal-1.20 (version in the name), cmake's
# ccmake, rsync's rrsync, autossh's rscreen, nmap's ndiff, hledger-ui and
# hledger-web (separate attrs here if ever needed), and imagemagick's
# Magick*-config development helpers.
#
# Two shims degrade instead of breaking, so they are deliberately absent:
# gtimeout (the xlsx skill wraps LibreOffice in it when present and otherwise
# falls back to its own Python timeout; soffice is not installed here anyway)
# and hledger-ui/web (zero uses in shell history).
#
# poppler and ghostscript needed real fixes, not shims: poppler's CLI tools live
# in poppler-utils, and imagemagick shells out to `gs` for every PDF it reads or
# writes. Both are in the documents group.
{ pkgs, ... }:

let
  custom = import ../pkgs { inherit pkgs; };
in
{
  home.packages = with pkgs; [
    # -- Core utilities --------------------------------------------------
    bashInteractive
    coreutils
    csvlens
    flock
    # Replaces brew's gnu-sed. Nix ships it as `sed`, not `gsed`, so GNU sed is
    # now the `sed` a Nix-first shell finds; /usr/bin/sed still answers for
    # scripts that call it by path. Verified 4.10 in the profile, same as brew's.
    gnused
    rename
    rsync
    # FUSE SSH filesystem using the macFUSE kernel extension installed by its
    # Homebrew cask; replaces the sshfs-mac cask at the same 3.7.7 version.
    sshfs
    tree
    watch
    wget

    # -- macOS system integration ----------------------------------------
    gnupg
    pinentry_mac
    blueutil
    m-cli
    macmon
    mactop
    mas
    nowplaying-cli
    switchaudio-osx

    # -- Build toolchain -------------------------------------------------
    autoconf-archive
    automake
    bats
    cmake
    gnumake
    meson
    ninja

    # -- Runtimes and language tooling -----------------------------------
    # `hf` CLI from huggingface-hub; replaces the brew `hf` formula.
    huggingface-cli
    # PHP 8.6 CLI; matches the Homebrew default `php` formula.
    php86
    jdk
    jdk21
    # Prebuilt Julia. The source `julia` attr is still a source build; this is
    # the binary distribution that has aarch64-darwin builds.
    julia-bin
    # Local inference CLI (llama-server, llama-bench, llama); nixpkgs enables
    # Metal on aarch64-darwin by default. Replaces the Homebrew formula.
    llama-cpp
    luarocks
    pipx

    # -- Containers and infrastructure -----------------------------------
    # Nix colima wraps its own lima-full/qemu; the VM disks in
    # ~/.config/colima stay user state.
    colima
    qemu
    autossh
    cloudflared
    docker-client
    docker-compose
    minikube
    mosh

    # -- Documents, media, data ------------------------------------------
    chafa
    exiftool
    # imagemagick shells out to `gs` for every PDF read or write, and brew was
    # supplying it as a dependency; without it `magick file.pdf out.png` fails
    # with FailedToExecuteCommand. ocrmypdf carries its own ghostscript in its
    # wrapper, but a bare `gs` invocation needs this.
    ghostscript
    graphviz
    imagemagick
    marp-cli
    mpv
    ocrmypdf
    pandoc
    # poppler-utils, not poppler: the pdf/pptx skills shell out to pdftotext,
    # pdftoppm and pdfimages, and only this output ships them. nixpkgs spells
    # the attribute with a dash, so it needs the qualified form here.
    pkgs."poppler-utils"
    tectonic
    typst

    # -- Accounting ------------------------------------------------------
    hledger
    ledger

    # -- Terminal UX and shell -------------------------------------------
    bottom
    broot
    duf
    dust
    gum
    hyperfine
    nnn
    procs
    viddy

    # -- Fonts ------------------------------------------------------------
    # Home Manager copies fonts from home.packages into
    # ~/Library/Fonts/HomeManager on Darwin. Replaces the Homebrew cask.
    nerd-fonts.symbols-only

    # -- Network, transfer, benchmarking ---------------------------------
    fio
    nmap
    rclone
    transmission_4

    # -- Developer workflow ----------------------------------------------
    actionlint
    # CLI casks migrated to Nix; remove their brew casks so /opt/homebrew/bin
    # does not shadow these binaries.
    # pin the upstream 2.1.355 manifest: nixos-unstable's Hydra channel still
    # ships 2.1.347 while nixpkgs master already has 2.1.354 (PR for 2.1.355
    # pending). Drop this override once unstable reaches >= 2.1.355.
    (claude-code.override {
      # Vendored from claude-code-releases/2.1.355/manifest.zst.json: reading a
      # fetchurl result here is import-from-derivation, which `just ci` forbids.
      manifest = lib.importJSON ../pkgs/claude-code-manifest.json;
    })
    codex
    github-copilot-cli
    exercism
    git-crypt
    git-filter-repo
    git-secrets
    gitleaks
    hunk
    opencode
    sqlcmd
    usage
    xcodegen
    yq

    # -- GUI applications ------------------------------------------------
    # Only single-bundle .app packages without a privileged helper, system
    # extension, or self-updater (and with stable TCC identity where needed).
    # Everything else stays on Homebrew for reasons the header records.
    #
    # No home.file entry is needed: targets.darwin.copyApps (home/macbook.nix)
    # copies every .app here into ~/Applications/Home Manager Apps. Those copies
    # are writable, so a self-updating app would update itself and then be
    # rolled back by the next switch; keep such apps on Homebrew.
    custom.beid-viewer
    custom.jellyfin-media-player
    localsend
    the-unarchiver
  ];
}
