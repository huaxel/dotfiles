{
  lib,
  stdenvNoCC,
  fetchurl,
}:

let
  # 0.85.0 segfaults on Linux before a bundled plugin HTTP request
  # (steipete/CodexBar#5154, still open as of 2026-12-03). Re-check upstream
  # before bumping past 0.84.0.
  version = "0.84.0";
  # Checksums from the upstream release's per-asset .sha256 files.
  sources = {
    x86_64-linux = {
      asset = "x86_64";
      hash = "sha256-0OqATFZ+O1hVgj2i7TqMmN1CKrlYqWhKPXfRyc8l3NE=";
    };
    aarch64-linux = {
      asset = "aarch64";
      hash = "sha256-+6y0Nq+Vzha+pF3Zs5Pp345H8KvvpdwjbfWysBUy0Hk=";
    };
  };
  source =
    sources.${stdenvNoCC.hostPlatform.system}
      or (throw "codexbar: no upstream Linux CLI build for ${stdenvNoCC.hostPlatform.system}");
in
stdenvNoCC.mkDerivation {
  pname = "codexbar-cli";
  inherit version;

  src = fetchurl {
    url = "https://github.com/steipete/CodexBar/releases/download/v${version}/CodexBarCLI-v${version}-linux-musl-${source.asset}.tar.gz";
    inherit (source) hash;
  };

  sourceRoot = ".";
  dontStrip = true;
  dontPatchELF = true;

  installPhase = ''
    runHook preInstall

    # The Swift binary loads VERSION and CodexBar_CodexBarCore.bundle from the
    # directory of its own resolved path, so keep them together under libexec
    # and only link the executable into bin (stray data files in bin would
    # otherwise land on PATH). Verified: a bare binary without VERSION reports
    # "CodexBar" with no version, so installCheck below covers this layout.
    mkdir -p $out/libexec/codexbar-cli $out/bin
    cp -r CodexBarCLI VERSION THIRD_PARTY_NOTICES CodexBar_CodexBarCore.bundle $out/libexec/codexbar-cli/
    ln -s ../libexec/codexbar-cli/CodexBarCLI $out/bin/codexbar

    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    test "$("$out/bin/codexbar" --version)" = "CodexBar ${version}"
    runHook postInstallCheck
  '';

  meta = {
    description = "AI coding-provider usage and spend tracker CLI (prebuilt upstream binary)";
    homepage = "https://codexbar.app";
    license = lib.licenses.mit;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" "aarch64-linux" ];
    mainProgram = "codexbar";
  };
}
