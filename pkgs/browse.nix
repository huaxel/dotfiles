{
  lib,
  stdenv,
  stdenvNoCC,
  fetchurl,
  autoPatchelfHook,
  makeWrapper,
}:

let
  version = "0.5.1";
  # Upstream's install script downloads this same binary from its own release
  # service after checking a SHA-256. Pinning the per-platform npm package keeps
  # the hash in npm's published dist.integrity and the artifact on a registry
  # that is not going to move. Hashes are those integrity values.
  sources = {
    aarch64-darwin = {
      package = "browse-darwin-arm64";
      hash = "sha512-S29NnDVGmbEZA7VPoFA/jaTVdk2XQS9S9baoTqBNIQI9oCrAcKfPtwOlGzHOuBGe1JEQcCCMBEztnpWsfbzxRA==";
    };
    x86_64-linux = {
      package = "browse-linux-x64";
      hash = "sha512-IcEFCEa+ujt5vMZgcf69wmmIFG2vGvpmb0Ea9Q7n5CxxvI7HRxOU709AeKPBkTxpE1kFe5gnKSwloWcMTk4avA==";
    };
  };
  source =
    sources.${stdenvNoCC.hostPlatform.system}
      or (throw "browse: no prebuilt binary for ${stdenvNoCC.hostPlatform.system}");
in
stdenvNoCC.mkDerivation {
  pname = "browse";
  inherit version;

  src = fetchurl {
    url = "https://registry.npmjs.org/@opencode/${source.package}/-/${source.package}-${version}.tgz";
    inherit (source) hash;
  };

  sourceRoot = ".";

  nativeBuildInputs = [
    makeWrapper
  ]
  ++ lib.optionals stdenvNoCC.hostPlatform.isLinux [ autoPatchelfHook ];

  buildInputs = lib.optionals stdenvNoCC.hostPlatform.isLinux [ stdenv.cc.cc.lib ];

  dontStrip = true;
  dontPatchELF = true;

  # browse updates itself on every relay start, which cannot work from the Nix
  # store: the package manager that installed it is not there and the binary is
  # read-only. Version bumps come from this derivation instead, so the wrapper
  # turns automatic updates off. `browse update --mode notify` re-enables the
  # check without letting it install anything.
  installPhase = ''
    runHook preInstall

    install -Dm755 package/bin/browse $out/libexec/browse/browse
    makeWrapper $out/libexec/browse/browse $out/bin/browse \
      --set-default OPENCODE_BROWSER_AUTO_UPDATE off

    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck

    test "$("$out/bin/browse" --version)" = "${version}"

    runHook postInstallCheck
  '';

  meta = {
    description = "Let agents drive the user's real browser through an extension and local relay (prebuilt upstream binary)";
    homepage = "https://github.com/anomalyco/browse";
    license = lib.licenses.mit;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = builtins.attrNames sources;
    mainProgram = "browse";
  };
}
