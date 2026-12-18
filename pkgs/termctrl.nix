{
  lib,
  stdenv,
  stdenvNoCC,
  fetchurl,
  autoPatchelfHook,
}:

let
  version = "1.2.1";
  # There is no nixpkgs package and no crates.io binary: `cargo install
  # terminal-control` builds the pinned Ghostty core with Zig, and on macbook
  # (Zig 0.15.2 from nixpkgs, Xcode SDK present) the libghostty-vt-sys build
  # script failed to link libSystem symbols. Upstream publishes the same CLI as
  # `bin/termctrl` inside its per-platform TypeScript-client packages, which is
  # what this pins. Hashes are npm's published dist.integrity values.
  sources = {
    aarch64-darwin = {
      package = "terminal-control-darwin-arm64";
      hash = "sha512-iKsdk5FGSNbhYirbv1UH3lCQ0zxDCLymKFEQqifVGLj9rZQl+Qr32jzR5yLZVO7d10EzjiNUag1Rkn4hXC7JCg==";
    };
    x86_64-linux = {
      package = "terminal-control-linux-x64-gnu";
      hash = "sha512-2qKEK/CGaXx5P8XXCCXAPWmjucE+QRSJ3iM8Zguig0FVJtsYn2qvhNyGMqh9txB/kS8JJLmo/ATWmMN6z9xPLg==";
    };
  };
  source =
    sources.${stdenvNoCC.hostPlatform.system}
      or (throw "termctrl: no prebuilt CLI for ${stdenvNoCC.hostPlatform.system}");
in
stdenvNoCC.mkDerivation {
  pname = "termctrl";
  inherit version;

  src = fetchurl {
    url = "https://registry.npmjs.org/@kitlangton/${source.package}/-/${source.package}-${version}.tgz";
    inherit (source) hash;
  };

  sourceRoot = ".";

  nativeBuildInputs = lib.optionals stdenvNoCC.hostPlatform.isLinux [ autoPatchelfHook ];
  buildInputs = lib.optionals stdenvNoCC.hostPlatform.isLinux [ stdenv.cc.cc.lib ];

  dontStrip = true;
  dontPatchELF = true;

  installPhase = ''
    runHook preInstall

    install -Dm755 package/bin/termctrl $out/bin/termctrl

    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck

    test "$("$out/bin/termctrl" --version)" = "termctrl ${version}"

    runHook postInstallCheck
  '';

  meta = {
    description = "Drive and capture real terminal applications from agents and tests (prebuilt upstream binary)";
    homepage = "https://github.com/anomalyco/terminal-control";
    license = lib.licenses.mit;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = builtins.attrNames sources;
    mainProgram = "termctrl";
  };
}
