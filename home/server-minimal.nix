# Share the interactive shell, not the workstation toolchain, services or secrets.
{ pkgs, ... }:
let
  starshipInit = pkgs.runCommand "starship-init.nu" {} ''
    export HOME="$TMPDIR"
    ${pkgs.starship}/bin/starship init nu > "$out"
  '';
in {
  imports = [ ./shell-base.nix ];

  home.username = "juan";
  home.homeDirectory = "/home/juan";
  home.stateVersion = "24.11";

  # Same upstream label lag as common.nix: HM master names the release it is
  # about to cut while nixpkgs-unstable already names the next one. Deliberate,
  # not a real branch mismatch. See the long rationale in common.nix.
  home.enableNixpkgsReleaseCheck = false;

  programs.home-manager.enable = true;

  # Do not take over .bashrc, the account login shell, or an existing env.nu.
  home.file.".config/nushell/config.nu".text = ''
    $env.config.show_banner = false
    $env.config.edit_mode = "vi"
    $env.config.history.file_format = "sqlite"
    $env.PATH = ($env.PATH | prepend ([
      ($nu.home-dir | path join ".nix-profile" "bin")
      "/nix/var/nix/profiles/default/bin"
    ] | where {|p| $p | path exists }) | uniq)
    source ${starshipInit}
    # starship's nu init only clears PROMPT_INDICATOR. With edit_mode vi,
    # Nushell renders the VI_* indicators and falls back to its own `: ` / `> `,
    # appending a second indicator after starship's character (`❯ :`).
    $env.PROMPT_INDICATOR = {|| "" }
    $env.PROMPT_INDICATOR_VI_INSERT = {|| "" }
    $env.PROMPT_INDICATOR_VI_NORMAL = {|| "" }
    $env.PROMPT_INDICATOR_VI_VISUAL = {|| "" }
  '';
}
