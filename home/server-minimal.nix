# Share the interactive shell, not the workstation toolchain, services or secrets.
{ config, pkgs, ... }:
{
  imports = [ ./shell-base.nix ];

  # Server operations plus the CLI tools referenced by the shared Nushell
  # config (aliases, MANPAGER, fzf/zoxide integrations). Keep them declarative
  # instead of extending the imperative nix profile.
  home.packages = with pkgs; [
    bat
    fzf
    gh
    neovim
    ripgrep
    uv
    zoxide
  ];

  home.username = "juan";
  home.homeDirectory = "/home/juan";
  home.stateVersion = "24.11";

  # Same upstream label lag as common.nix: HM master names the release it is
  # about to cut while nixpkgs-unstable already names the next one. Deliberate,
  # not a real branch mismatch. See the long rationale in common.nix.
  home.enableNixpkgsReleaseCheck = false;

  programs.home-manager.enable = true;

  # Do not take over .bashrc or the account shell; the shared interactive
  # Nushell config, prompt, env and non-secret defaults apply here too.
  home.file.".config/environment.d/10-dotfiles.conf".source =
    ../config/environment.d/10-dotfiles.conf;
  # Nushell derives these in env.nu; non-Nu shells, agents and user services
  # (e.g. rex) still need the canonical Pi agent dir on minimal servers.
  home.file.".config/environment.d/20-pi-agent.conf".text = ''
    PI_CODING_AGENT_DIR=${config.home.homeDirectory}/dotfiles/pi/agent
    PI_CODING_AGENT_SESSION_DIR=${config.home.homeDirectory}/dotfiles/pi/agent/sessions
  '';
  home.file.".config/nushell/env.nu".source = ../config/nushell/env.nu;
  home.file.".config/nushell/login.nu".source = ../config/nushell/login.nu;
  # Atuin's shell integration starts the sync daemon on the first shell, so
  # opt out here rather than importing workstation services. Everything else
  # (prompt, colors, aliases, history path) comes from the shared config.
  home.file.".config/nushell/config.nu".text = ''
    $env.DOTFILES_NU_ATUIN = '0'
    source ${../config/nushell/config.nu}
  '';
}
