{ config, lib, pkgs, ... }:

{
  imports = [ ./darwin-packages.nix ./rex.nix ./llama-cpp.nix ];

  home.username = "juanbenjumea";

  # Home Manager manages gpg-agent through launchd on Darwin. Replaces the
  # Homebrew gnupg formula; see docs/darwin-nix-goal.md (W2/W6).
  services.gpg-agent = {
    enable = true;
    pinentry.package = pkgs.pinentry_mac;
  };

  # Project-pinned Rust toolchains (tenderpad pins 1.89.0) need rustup, not
  # one shared nixpkgs rustc. Disable the nix rustc/cargo pair so the rustup
  # proxies are the only owner; toolchains stay in ~/.rustup (user state).
  dotfiles.nixRust.enable = false;
  home.packages = [ pkgs.rustup ];

  home.homeDirectory = "/Users/juanbenjumea";

  # sops-nix currently bootstraps immediately after an asynchronous bootout.
  # Match Home Manager's unload strategy until upstream waits as well.
  home.activation.sops-nix = lib.mkForce ''
    sopsDomain="gui/$(id -u ${lib.escapeShellArg config.home.username})"
    sopsService="$sopsDomain/org.nix-community.home.sops-nix"
    if /bin/launchctl print "$sopsService" >/dev/null 2>&1; then
      if [[ "$(/usr/bin/sw_vers -productVersion | cut -d. -f1)" -ge 26 ]]; then
        run /bin/launchctl bootout --wait "$sopsService"
      else
        run /bin/launchctl bootout "$sopsService"
        run sleep 1
      fi
    fi
    run /bin/launchctl bootstrap "$sopsDomain" \
      ${lib.escapeShellArg "${config.home.homeDirectory}/Library/LaunchAgents/org.nix-community.home.sops-nix.plist"}
    unset sopsDomain sopsService
  '';

  home.file.".config/llama.cpp/models-macbook.ini".source = ../config/llama.cpp/models-macbook.ini;

  # stateVersion 24.11 defaults to symlinking apps into
  # ~/Applications/Home Manager Apps, which Spotlight/Launchpad/Alfred do not
  # index (the links point into the unindexed /nix volume). Copy real bundles
  # instead; Home Manager's rsync --delete needs its own subdirectory so it
  # never wipes unrelated apps in ~/Applications.
  targets.darwin.copyApps.enable = true;
  targets.darwin.linkApps.enable = false;

  # Manage the app and LaunchAgent, not the writable config.
  # `just nix-switch juan@macbook` links the config to the Git checkout.
  # First launch: separate Spaces ON, log out/in, grant Accessibility and
  # Input Monitoring, then Start OmniWM.
  programs.omniwm.enable = true;
  assertions = [
    {
      assertion = lib.versionAtLeast config.programs.omniwm.package.version "0.9.0";
      message = "The writable OmniWM Luau configuration requires OmniWM 0.9.0 or later. Update the pin in pkgs/omniwm.nix (just bump-omniwm).";
    }
  ];

  home.sessionVariables = {
    PRIME_AGENT_CODING_AGENT_DIR = "/Users/juanbenjumea/prime-agent/agent";
  };
}
