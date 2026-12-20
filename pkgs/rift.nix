{
  lib,
  stdenv,
  stdenvNoCC,
  fetchurl,
  autoPatchelfHook,
  zlib,
}:

let
  version = "0.0.13";
  # Unlike termctrl and browse (pkgs/termctrl.nix, pkgs/browse.nix), which
  # publish one npm package per platform, rift-snapshot ships every platform's
  # prebuilt CLI in a single tarball under prebuilds/<os>-<arch>/, so one
  # fetchurl serves all systems and only the host's directory is installed.
  #
  # bin/rift.js is a node script that spawns that same binary with inherited
  # stdio; installing the binary directly drops the runtime dependency on node
  # and the wrapper indirection. The neighbouring librift_ffi.{dylib,so} is the
  # Node/Bun FFI binding loaded by node/index.js, not by the CLI (the CLI binary
  # holds no reference to it), so it is deliberately not installed.
  #
  # Upstream has no LICENSE file; package.json declares MIT, which is what meta
  # records.
  targets = {
    aarch64-darwin = "darwin-arm64";
    x86_64-darwin = "darwin-x64";
    x86_64-linux = "linux-x64";
  };
  target =
    targets.${stdenvNoCC.hostPlatform.system}
      or (throw "rift: no prebuilt CLI for ${stdenvNoCC.hostPlatform.system}");
in
stdenvNoCC.mkDerivation {
  pname = "rift";
  inherit version;

  src = fetchurl {
    url = "https://registry.npmjs.org/rift-snapshot/-/rift-snapshot-${version}.tgz";
    hash = "sha512-JlTtNiuUYIWP4uPqktbqF/ANDAsSAt6rVgxUu0gPW6SeFWl9Zt3LJI+3b21pshd/+AtFXvxQv51ST9xunnQtIg==";
  };

  sourceRoot = ".";

  nativeBuildInputs = lib.optionals stdenvNoCC.hostPlatform.isLinux [
    autoPatchelfHook
  ];
  buildInputs = lib.optionals stdenvNoCC.hostPlatform.isLinux [
    stdenv.cc.cc.lib
    # The Linux build links libz for loose-object compression; the darwin build
    # gets it from the system libz.dylib.
    zlib
  ];

  dontStrip = true;
  dontPatchELF = true;

  installPhase = ''
    runHook preInstall

    install -Dm755 package/prebuilds/${target}/rift $out/bin/rift

    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck

    # Upstream has no --version subcommand, so the check reads the usage line.
    test "$("$out/bin/rift" --help 2>&1 | head -n 1)" = "Usage: rift <COMMAND>"

    runHook postInstallCheck
  '';

  meta = {
    description = "Copy-on-write development workspaces for agents (prebuilt upstream binary)";
    homepage = "https://github.com/anomalyco/rift";
    license = lib.licenses.mit;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = builtins.attrNames targets;
    mainProgram = "rift";
  };
}
