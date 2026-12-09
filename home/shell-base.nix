# Portable interactive tools. The host still owns its Nix daemon and login shell.
{ pkgs, ... }:
{
  home.packages = with pkgs; [
    just
    nushell
    starship
  ];

  home.file.".config/nix/nix.conf".source = ../nix.conf;
  home.file.".config/starship.toml".text = builtins.replaceStrings
    [ "{{hostname_color}}" ]
    [ "fg:#f7768e" ]
    (builtins.readFile ../starship.toml);
}
