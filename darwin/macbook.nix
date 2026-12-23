# macOS system layer for macbook (nix-darwin).
#
# Owns the macOS defaults (formerly macos/defaults.sh), launchd, Homebrew
# casks/MAS, and the integrated Home Manager user. nix-darwin applies these on
# `darwin-rebuild switch`. This module is the single source of truth for
# Homebrew taps, casks, and App Store apps.
#
# Almost everything has a dedicated `system.defaults` option. The exceptions
# are the three gaps recorded in docs/darwin-nix-goal.md (W1):
#   - AppleAccentColor / AppleHighlightColor -> CustomUserPreferences
#   - com.apple.TextEdit prefs               -> CustomUserPreferences
#   - chflags nohidden + app restarts        -> postActivation script
{ config, lib, pkgs, ... }:

let
  inherit (config.system) primaryUser;
  userHome = config.users.users.${primaryUser}.home;
in
{
  homebrew = {
    enable = true;
    taps = [
      { name = "ampcode/tap"; trusted = true; }
      { name = "anomalyco/tap"; trusted = true; }
      { name = "jarvis322/tap"; trusted = true; }
      { name = "kitlangton/tap"; trusted = true; }
      { name = "steipete/tap"; trusted = true; }
    ];
    casks = [
      "amp@beta"
      "beid-token"
      "chatgpt"
      "codexbar"
      "discord"
      "google-chrome"
      "hex"
      "iina"
      "iptvnator"
      "itsycal"
      "llama-app"
      "logi-options+"
      "macfuse"
      "obs"
      "obsidian"
      "pearcleaner"
      "scrawl"
      "steam"
      "tailscale-app"
      "transmission"
      "visual-studio-code"
      "vlc"
      "whatsapp"
      "zed"
      # Alfred 5: existing Powerpack license; Alfred 6 needs an A6 upgrade key.
      "alfred@5"
      "displaylink"
      "microsoft-office"
      "minecraft"
      "antigravity"
      "cuadriver"
      "google-drive"
      "microsoft-teams"
      "spotify"
    ];
    # brews stays empty: all CLI tools live in Nix.
    # Abort a switch when Homebrew holds anything undeclared, instead of letting
    # it linger ("none") or silently uninstalling it ("uninstall"/"zap").
    onActivation.cleanup = "check";
  };

  # nix-darwin runs `brew bundle` before Home Manager, and an activation step
  # that fails aborts the rest of the script. A cask that fails to download
  # would therefore leave the machine without shell configuration, CLI tools or
  # secrets. Keep the failure, but defer it: print the output, let Home Manager
  # and the /run/current-system symlink apply, and re-raise the exit status from
  # an EXIT trap, which fires after the whole script. `darwin-rebuild` still
  # reports the failure; only the aborting stops.
  #
  # The command itself is nix-darwin's, so its flags (autoUpdate, upgrade,
  # extraFlags) keep tracking the module. Nothing else installs an EXIT trap in
  # the generated script (checked).
  system.activationScripts.homebrew.text = lib.mkForce ''
    # Homebrew Bundle
    echo >&2 "Homebrew bundle..."
    if [ -f "${config.homebrew.prefix}/bin/brew" ]; then
      _dh_homebrew_log="''${TMPDIR:-/tmp}/dotfiles-homebrew-bundle.$$"
      # shellcheck disable=SC2024  # the redirect is meant for sudo's output,
      # which carries the bundle's; capturing the child alone would need tee.
      if ${config.homebrew.onActivation.brewBundleCmd { onlyCheck = false; }} \
        > "$_dh_homebrew_log" 2>&1; then
        rm -f "$_dh_homebrew_log"
      else
        _dh_homebrew_status=$?
        cat "$_dh_homebrew_log" >&2 || true
        rm -f "$_dh_homebrew_log"
        _dh_homebrew_failed=1
        printf >&2 '\n\e[1;31mwarning: Homebrew bundle failed (exit %s); continuing so the rest of activation applies\e[0m\n' \
          "$_dh_homebrew_status"
        printf >&2 'Fix it with: cd ~/dotfiles && just darwin-switch\n\n'
      fi
      _dh_homebrew_exit() {
        local rc=$?
        if [ "''${_dh_homebrew_failed:-0}" = 1 ]; then
          printf >&2 '\n\e[1;31merror: Homebrew bundle failed; the system and Home Manager were still activated, but casks or App Store state may be incomplete.\e[0m\n'
          [ "$rc" = 0 ] && rc=1
        fi
        exit "$rc"
      }
      trap _dh_homebrew_exit EXIT
    else
      echo -e "\e[1;31merror: Homebrew is not installed, skipping...\e[0m" >&2
    fi
  '';

  # Declarative App Store receipts through nix-darwin's programs.mas module.
  # Unlike homebrew.masApps this does not involve Homebrew; activation runs the
  # Nix-provided mas as primaryUser. Signing into the App Store is still
  # required for installs/updates.
  programs.mas = {
    enable = true;
    packages = {
      "Amphetamine" = 937984704;
      "Connective Plugin" = 1428740565;
      "Flow" = 1423210932;
      "IPTV Expert" = 1641944027;
      "MyWhoosh Indoor Cycling App" = 1498889644;
      "OneDrive" = 823766827;
      "Xcode" = 497799835;
    };
  };

  system.defaults = {
    NSGlobalDomain = {
      AppleInterfaceStyle = "Dark";
      KeyRepeat = 2;
      InitialKeyRepeat = 15;
      ApplePressAndHoldEnabled = false;
      AppleKeyboardUIMode = 0;
      NSAutomaticCapitalizationEnabled = false;
      NSAutomaticDashSubstitutionEnabled = false;
      NSAutomaticPeriodSubstitutionEnabled = false;
      NSAutomaticQuoteSubstitutionEnabled = false;
      NSAutomaticSpellingCorrectionEnabled = false;
      "com.apple.mouse.tapBehavior" = 1;
      AppleShowAllExtensions = true;
      "com.apple.springing.enabled" = true;
      NSTableViewDefaultSizeMode = 2;
      NSNavPanelExpandedStateForSaveMode = true;
      NSNavPanelExpandedStateForSaveMode2 = true;
      PMPrintingExpandedStateForPrint = true;
      PMPrintingExpandedStateForPrint2 = true;
      NSDocumentSaveNewDocumentsToCloud = false;
      NSWindowResizeTime = 0.001;
      NSAutomaticWindowAnimationsEnabled = false;
    };

    finder = {
      AppleShowAllFiles = true;
      ShowPathbar = true;
      ShowStatusBar = true;
      _FXShowPosixPathInTitle = true;
      FXPreferredViewStyle = "clmv";
      FXDefaultSearchScope = "SCcf";
      _FXSortFoldersFirst = true;
      FXEnableExtensionChangeWarning = false;
      # The old script wrote PfHm (home); nix-darwin models the named value.
      NewWindowTarget = "Home";
    };

    desktopservices = {
      DSDontWriteNetworkStores = true;
      DSDontWriteUSBStores = true;
    };

    screencapture = {
      location = "${userHome}/Desktop";
      type = "png";
      disable-shadow = true;
    };

    dock = {
      orientation = "right";
      autohide = true;
      autohide-delay = 0.0;
      autohide-time-modifier = 0.5;
      show-recents = false;
      tilesize = 40;
      mru-spaces = false;
      expose-group-apps = true;
    };

    screensaver = {
      askForPassword = true;
      askForPasswordDelay = 0;
    };

    trackpad = {
      Clicking = true;
      TrackpadThreeFingerDrag = true;
    };

    # The old script deleted the opt-out written by earlier scripts so macOS
    # uses its secure default. Writing `true` is the same policy; nix-darwin
    # has no key-deletion mechanism.
    LaunchServices.LSQuarantine = true;

    CustomUserPreferences = {
      # No dedicated NSGlobalDomain options yet; see docs/darwin-nix-goal.md.
      NSGlobalDomain = {
        AppleAccentColor = 4;
        AppleHighlightColor = "0.968627 0.831373 1.000000 Purple";
      };
      # No TextEdit module in nix-darwin; plain text, UTF-8 by default.
      "com.apple.TextEdit" = {
        RichText = 0;
        PlainTextEncoding = 4;
        PlainTextEncodingForWrite = 4;
      };
    };
  };

  system.activationScripts.postActivation.text = ''
    # Not expressible as defaults writes (formerly in macos/defaults.sh).
    /usr/bin/chflags nohidden ${lib.escapeShellArg "${userHome}/Library"} || true
    /usr/bin/chflags nohidden /Volumes || true

    # nix-darwin restarts Dock itself when dock defaults change; Finder and
    # SystemUIServer still need an explicit restart for their settings to apply.
    /usr/bin/killall -u ${lib.escapeShellArg primaryUser} Finder >/dev/null 2>&1 || true
    /usr/bin/killall -u ${lib.escapeShellArg primaryUser} SystemUIServer >/dev/null 2>&1 || true
  '';
}
