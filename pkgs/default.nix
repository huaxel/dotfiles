{ pkgs }:
{
  atuin = pkgs.callPackage ./atuin.nix { };
  browse = pkgs.callPackage ./browse.nix { };
  codexbar-cli = pkgs.callPackage ./codexbar-cli.nix { };
  funes = pkgs.callPackage ./funes.nix { };
  rift = pkgs.callPackage ./rift.nix { };
  termctrl = pkgs.callPackage ./termctrl.nix { };
  trufflehog = pkgs.callPackage ./trufflehog.nix { };
}
