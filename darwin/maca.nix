# macOS system layer for maca (nix-darwin).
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
  # Keep the same 3-day rollback window as NixOS (nixos/fram/default.nix).
  # darwin-switch also collects old user generations after each switch.
  nix.gc = {
    automatic = true;
    options = "--delete-older-than 3d";
  };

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
      "opencode-desktop"
      "pearcleaner"
      "scrawl"
      "steam"
      "tailscale-app"
      "transmission"
      "visual-studio-code"
      "vlc"
      "whatsapp"
      "zed"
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

  # The App Store and Homebrew steps both run before Home Manager, and an
  # activation step that fails (or exits) ends the script. A cask that cannot
  # download, or an App Store that is not signed in yet, would then leave the
  # machine without shell configuration, CLI tools or secrets while
  # `darwin-rebuild` reported success (nix-darwin's `programs.mas` step exits 0
  # with "login required"). Both steps now record a deferred failure instead:
  # the rest of activation applies, and the exit trap reports every deferred
  # item and makes the rebuild fail at the end, after /run/current-system.
  #
  # The Homebrew command is nix-darwin's own, so its flags (autoUpdate,
  # upgrade, extraFlags) keep tracking the module. Nothing else in the generated
  # script installs an EXIT trap (checked), so the trap below is the only one.
  system.activationScripts.preActivation.text = lib.mkAfter ''
    _dh_deferred=()
    _dh_defer() {
      _dh_deferred+=("$1: $2")
      printf >&2 '\e[1;31mwarning: %s: %s\e[0m\n' "$1" "$2"
    }
    _dh_deferred_exit() {
      local rc=$? item
      if [ "''${#_dh_deferred[@]}" -gt 0 ]; then
        printf >&2 '\n\e[1;31merror: activation finished with deferred failures:\e[0m\n'
        for item in "''${_dh_deferred[@]}"; do
          printf >&2 '  - %s\n' "$item"
        done
        printf >&2 'The system and Home Manager were still activated. Re-run `just darwin-switch` after fixing the items above.\n'
        [ "$rc" -eq 0 ] && rc=1
      fi
      exit "$rc"
    }
    trap _dh_deferred_exit EXIT
  '';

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
        _dh_defer Homebrew "brew bundle failed (exit $_dh_homebrew_status)"
      fi
    else
      echo -e "\e[1;31merror: Homebrew is not installed, skipping...\e[0m" >&2
      _dh_defer Homebrew "not installed at ${config.homebrew.prefix}"
    fi
  '';

  # Replaces nix-darwin's programs.mas activation step, which exits 0 when the
  # App Store is signed out (see above). The app IDs still come from
  # programs.mas.packages.
  # mkForce, not mkIf: `text` concatenates definitions, which would run
  # nix-darwin's fragment (with the early `exit 0`) and then this one.
  system.activationScripts.mas.text = lib.mkForce (lib.optionalString config.programs.mas.enable ''
    echo >&2 "setting up App Store apps (mas)..."
    _dh_mas() {
      sudo --preserve-env=PATH --set-home --user=${lib.escapeShellArg config.programs.mas.user} "$@"
    }
    _dh_mas_bin=${lib.escapeShellArg "${config.programs.mas.package}/bin/mas"}
    if _dh_mas_out=$(_dh_mas "$_dh_mas_bin" list 2>&1); then
      _dh_mas_installed=()
      while IFS= read -r _dh_mas_line; do
        [ -n "$_dh_mas_line" ] || continue
        _dh_mas_line="''${_dh_mas_line#"''${_dh_mas_line%%[![:space:]]*}"}"
        _dh_mas_id="''${_dh_mas_line%% *}"
        [ -n "$_dh_mas_id" ] && _dh_mas_installed+=("$_dh_mas_id")
      done <<<"$_dh_mas_out"
      ${lib.optionalString config.programs.mas.update ''
        # An opportunistic refresh of already-installed apps: it is not the
        # state this configuration owns, so a failure is reported, not deferred.
        if ! _dh_mas "$_dh_mas_bin" update >/dev/null 2>&1; then
          echo >&2 "warning: mas update failed (installed apps may be behind)"
        fi
      ''}
      for _dh_mas_want in ${lib.concatStringsSep " " (map toString (lib.attrValues config.programs.mas.packages))}; do
        case " ''${_dh_mas_installed[*]} " in
          *" $_dh_mas_want "*) continue ;;
        esac
        if ! _dh_mas "$_dh_mas_bin" install "$_dh_mas_want" >/dev/null 2>&1; then
          _dh_defer "App Store" "could not install app id $_dh_mas_want"
        fi
      done
    else
      printf >&2 '%s\n' "$_dh_mas_out"
      _dh_defer "App Store" "mas list failed (signed in?); installs and updates skipped"
    fi
  '');

  assertions = [
    {
      assertion = !config.programs.mas.cleanup;
      message = "darwin/maca.nix replaces the programs.mas activation step and does not implement cleanup; leave programs.mas.cleanup off.";
    }
  ];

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
