# Portable interactive tools. The host still owns its Nix daemon and login shell.
{ pkgs, ... }:
{
  home.packages = with pkgs; [
    just
    nushell
  ];

  home.file.".config/nix/nix.conf".source = ../nix.conf;
}
