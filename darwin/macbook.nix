# macOS system layer for macbook (nix-darwin).
#
# Port of macos/defaults.sh and config/Brewfile. nix-darwin applies these on
# `darwin-rebuild switch`; it is not active until that switch is run (the
# standalone `juan@macbook` Home Manager profile still works without it). Keep
# this file synced with macos/defaults.sh and config/Brewfile until they are
# retired.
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
      "beid-viewer"
      "chatgpt"
      "claude-code"
      "codex"
      "codexbar"
      "copilot-cli"
      "discord"
      "google-chrome"
      "hex"
      "iptvnator"
      "itsycal"
      "jellyfin-media-player"
      "llama-app"
      "logi-options+"
      "macfuse"
      "obs"
      "obsidian"
      "pearcleaner"
      "scrawl"
      "sshfs-mac"
      "steam"
      "sysdata"
      "tailscale-app"
      "the-unarchiver"
      "transmission"
      "visual-studio-code"
      "whatsapp"
      "zed"
      "alfred"
      "displaylink"
      "microsoft-office"
      "minecraft"
    ];
    masApps = {
      "Amphetamine" = 937984704;
      "Connective Plugin" = 1428740565;
      "Flow" = 1423210932;
    };
    # brews stays empty: all CLI formulae live in Nix (see config/Brewfile).
    onActivation.cleanup = "none";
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
      # defaults.sh wrote PfHm (home); nix-darwin models the named value.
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

    # defaults.sh deletes the old opt-out written by earlier scripts so macOS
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
    # Not expressible as defaults writes (was in macos/defaults.sh).
    /usr/bin/chflags nohidden ${lib.escapeShellArg "${userHome}/Library"} || true
    /usr/bin/chflags nohidden /Volumes || true

    # nix-darwin restarts Dock itself when dock defaults change; Finder and
    # SystemUIServer still need an explicit restart for their settings to apply.
    /usr/bin/killall -u ${lib.escapeShellArg primaryUser} Finder >/dev/null 2>&1 || true
    /usr/bin/killall -u ${lib.escapeShellArg primaryUser} SystemUIServer >/dev/null 2>&1 || true
  '';
}
