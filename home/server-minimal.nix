# Minimal Home Manager profile for headless Debian servers.
# Keep this separate from common.nix: no developer toolchain, user file mappings,
# secrets, custom activation hooks, or services without host-specific review.
{ ... }:
{
  home.username = "juan";
  home.homeDirectory = "/home/juan";
  home.stateVersion = "24.11";

  # Same upstream label lag as common.nix: HM master names the release it is
  # about to cut while nixpkgs-unstable already names the next one. Deliberate,
  # not a real branch mismatch. See the long rationale in common.nix.
  home.enableNixpkgsReleaseCheck = false;

  # Makes Home Manager available within this user's Nix profile. This module
  # deliberately manages no other package, file, service, or host setting.
  programs.home-manager.enable = true;
}
