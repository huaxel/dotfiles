{ pkgs }:
{
  atuin = pkgs.callPackage ./atuin.nix { };
  beid-viewer = pkgs.callPackage ./beid-viewer.nix { };
  browse = pkgs.callPackage ./browse.nix { };
  codexbar-cli = pkgs.callPackage ./codexbar-cli.nix { };
  funes = pkgs.callPackage ./funes.nix { };
  jellyfin-media-player = pkgs.callPackage ./jellyfin-media-player.nix { };
  rift = pkgs.callPackage ./rift.nix { };
  termctrl = pkgs.callPackage ./termctrl.nix { };
  trufflehog = pkgs.callPackage ./trufflehog.nix { };
}
