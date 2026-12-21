# macOS CLI toolchain owned by Nix.
#
# These were Homebrew formulae. All are pure command-line tools with cached
# aarch64-darwin builds, so moving them here costs no compile time.
#
# Division of responsibility after this module:
#   Nix    - CLI tools and dev toolchain (this file + common.nix)
#   Brew   - GUI applications (casks), kexts/daemons, and the runtime tools
#            deliberately left out (see config/Brewfile)
#
# When adding a tool, delete its `brew "..."` line from config/Brewfile in the
# same change. Two managers installing one binary shadow each other silently,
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
    # enableMac adds Transmission.app beside the CLI; the cask used to own it.
    (transmission_4.override { enableMac = true; })

    # -- Developer workflow ----------------------------------------------
    actionlint
    # CLI casks migrated to Nix; remove their brew casks so /opt/homebrew/bin
    # does not shadow these binaries.
    claude-code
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
    # No home.file entry is needed: Home Manager already links every .app in
    # home.packages into ~/Applications/Home Manager Apps, which is what
    # registers it with LaunchServices. Adding a second link beside it would
    # register the same bundle twice and produce the duplicate-appearance
    # problem that made these awkward in the first place.
    iina
    localsend
    the-unarchiver
    # Upstream 3.0.24 bump is prepared on nixpkgs branch `vlc-bin-3.0.24`
    # (`561e98d76`); the pinned nixpkgs still ships 3.0.23, whose prebuilt app
    # includes a plugins.dat cache that goes stale in the store. Drop this
    # override once the pinned nixpkgs includes 3.0.24.
    (vlc-bin.overrideAttrs (_: {
      version = "3.0.24";
      src = fetchurl {
        url = "https://get.videolan.org/vlc/3.0.24/macosx/vlc-3.0.24-arm64.dmg";
        hash = "sha256-ZKidk83TCw6XExdD4kY3PbgtaCbqiC0mXUbXSxNtorc=";
      };
    }))
    # Upstream #581605 bumped codexbar to 0.87.0 but wraps Contents/MacOS/CodexBar
    # as the CLI; the cask links Contents/Helpers/CodexBarCLI. The wrapper fix is
    # on nixpkgs branch `codexbar-wrap-cli` (`ac69c7732`); pinned nixpkgs still
    # has 0.76.0 with the same wrong wrapper. Drop this override once the pin
    # includes the fix.
    (codexbar.overrideAttrs (_: {
      version = "0.87.0";
      src = fetchurl {
        url = "https://github.com/steipete/CodexBar/releases/download/v0.87.0/CodexBar-macos-universal-0.87.0.zip";
        hash = "sha256-HwvRCZEudCYbaDDaCNoPj2Ff7XdCoZpqyJpFUsgVNXI=";
      };
      installPhase = ''
        runHook preInstall
        mkdir -p $out/Applications $out/bin
        cp -r CodexBar.app $out/Applications
        makeWrapper $out/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI $out/bin/codexbar
        runHook postInstall
      '';
    }))
  ];
}
