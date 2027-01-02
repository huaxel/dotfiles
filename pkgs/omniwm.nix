# OmniWM pinned to a GitHub release instead of whatever nixpkgs currently has.
#
# nixpkgs carries omniwm, but releases land there days after GitHub and the
# Luau config in config-macos/omniwm tracks upstream releases (the maca
# assertion requires >= 0.9.0). Keep the nixpkgs recipe (signed release ZIP
# unpacked with bsdtar, so the Developer ID signature stays valid) and swap only
# version + source.
#
# `just darwin-build`, `just darwin-switch`, and `just nix-switch juan@maca`
# advance this pin to the latest stable GitHub release before building (offline
# runs keep the committed pin), so the concrete version below is just the last
# resolved release and what CI evaluates. `just bump-omniwm [version]` rewrites
# version, fileName and SRI hash from the release asset's published SHA-256 (the
# asset was renamed from `OmniWM-v<version>.zip` to
# `OmniWM-v<version>-macos.zip` in 0.9.8, so the script resolves the name and
# rewrites it); never edit one of the three without the others.
{ omniwm, fetchurl }:
omniwm.overrideAttrs (old: rec {
  version = "0.9.8";
  fileName = "OmniWM-v0.9.8-macos.zip";
  src = fetchurl {
    url = "https://github.com/OmniNull/OmniWM/releases/download/v${version}/${fileName}";
    hash = "sha256-h0GJgbcoWxpPFjj7/nDX3o/RAXqo02XtmVrGy5a3z1k=";
  };
})
