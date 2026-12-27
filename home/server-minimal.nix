# Share the interactive shell, not the workstation toolchain, services or secrets.
{ pkgs, ... }:
{
  imports = [ ./shell-base.nix ];

  # Server operations use these; keep them declarative instead of extending
  # the imperative nix profile.
  home.packages = with pkgs; [
    gh
    uv
  ];

  home.username = "juan";
  home.homeDirectory = "/home/juan";
  home.stateVersion = "24.11";

  # Same upstream label lag as common.nix: HM master names the release it is
  # about to cut while nixpkgs-unstable already names the next one. Deliberate,
  # not a real branch mismatch. See the long rationale in common.nix.
  home.enableNixpkgsReleaseCheck = false;

  programs.home-manager.enable = true;

  # Do not take over .bashrc, the account shell, or env.nu.
  home.file.".config/nushell/config.nu".text = ''
    $env.config.show_banner = false
    $env.config.edit_mode = "vi"
    $env.config.history.file_format = "sqlite"
    $env.PATH = ($env.PATH | prepend ([
      ($nu.home-dir | path join ".nix-profile" "bin")
      "/nix/var/nix/profiles/default/bin"
    ] | where {|p| $p | path exists }) | uniq)
  '';
}
