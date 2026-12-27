# OmniWM pinned to a GitHub release instead of whatever nixpkgs currently has.
#
# nixpkgs carries omniwm, but releases land there days after GitHub and the
# Luau config in config-macos/omniwm tracks upstream releases (the macbook
# assertion requires >= 0.9.0). Keep the nixpkgs recipe (signed release ZIP
# unpacked with bsdtar, so the Developer ID signature stays valid) and swap only
# version + source.
#
# `just darwin-build`, `just darwin-switch`, and `just nix-switch juan@macbook`
# advance this pin to the latest stable GitHub release before building (offline
# runs keep the committed pin), so the concrete version below is just the last
# resolved release and what CI evaluates. `just bump-omniwm [version]` rewrites
# version + SRI hash from the release asset's published SHA-256; never edit one
# without the other.
{ omniwm, fetchurl }:
omniwm.overrideAttrs (old: rec {
  version = "0.9.7";
  src = fetchurl {
    url = "https://github.com/OmniNull/OmniWM/releases/download/v${version}/OmniWM-v${version}.zip";
    hash = "sha256-EzzOEka6YlP/NpgUCiP9Hvt9tIA2FyQTb8kyjh3eeAg=";
  };
})
