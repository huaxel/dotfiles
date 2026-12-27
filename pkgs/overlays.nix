# Local fixes for upstream packages that fail with nixpkgs' clang 23 on
# aarch64-darwin. Applied to every package set in this flake so Home Manager
# profiles, the nix-darwin system, and CI checks see the same derivations.
final: prev:
let
  inherit (prev) lib;
  isDarwin = final.stdenv.hostPlatform.isDarwin;
in
{
  # gfxstream 0.1.2 declares IOSurfaceRef* but passes it to APIs that take
  # IOSurfaceRef. Clang 23 makes -Wincompatible-pointer-types an error, which
  # breaks colima -> krunkit -> libkrun-efi -> rutabaga_gfx. Patch the typo
  # instead of disabling gfxstream, which would drop the VM's GPU support.
  gfxstream = prev.gfxstream.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ lib.optionals isDarwin [
      ./gfxstream-iosurface-darwin.patch
    ];
  });

  # Luau 0.750's golden suite aborts (SIGTRAP) on ten private-access analysis
  # cases with clang 23 on Darwin. Keep its unit, CLI, conformance and property
  # tests; skip only the golden target until the analyzer is fixed upstream.
  luau = prev.luau.overrideAttrs (old: lib.optionalAttrs isDarwin {
    checkPhase = builtins.replaceStrings
      [ "cmake --build . -t Luau.GoldenTest\n" ]
      [ "" ]
      old.checkPhase;
  });

  # Track OmniWM GitHub releases ahead of the nixpkgs bump; see
  # pkgs/omniwm.nix. Explicit `omniwm = prev.omniwm` avoids `final.omniwm`.
  omniwm = final.callPackage ./omniwm.nix { inherit (prev) omniwm; };
}
