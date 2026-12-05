{
  lib,
  stdenvNoCC,
  fetchurl,
  autoPatchelfHook,
  stdenv,
}:

let
  # funes ships two release channels: a prebuilt binary per platform (what this
  # package installs, and what its own installer script fetches), and a
  # build-from-source path. The binary is a single self-contained file — the
  # embedder and reranker are downloaded to the Hugging Face cache on first use,
  # so nothing else has to be packaged.
  #
  # Bump both `version` and the hashes from the release's SHA256SUMS:
  #   curl -fsSL https://huggingface.co/buckets/huggingface/funes/resolve/v<version>/SHA256SUMS
  version = "1.14.0";

  # Checksums from the release's SHA256SUMS (the documented source the upstream
  # installer verifies against). Only x86_64-linux is built and checked here;
  # the other two are the upstream-published digests, unverified on this host.
  sources = {
    x86_64-linux = {
      asset = "funes-x86_64-linux";
      hash = "sha256:9c6a8ce002e0e3cc79757de35accbc7be3e1b3d42ecdad0107663dbbe5165299";
    };
    aarch64-linux = {
      asset = "funes-aarch64-linux";
      hash = "sha256:f2e92a7f3623abfc10c6279035bc16b95855decb7af65c949f6ec8818604f263";
    };
    aarch64-darwin = {
      asset = "funes-arm64-apple-darwin";
      hash = "sha256:15e1ed1cd01ecfb8078ee10176472817f20efbad980372f9d58b2f24a448f0e5";
    };
  };

  source =
    sources.${stdenvNoCC.hostPlatform.system}
      or (throw "funes: no upstream build for ${stdenvNoCC.hostPlatform.system}");
in
stdenvNoCC.mkDerivation {
  pname = "funes";
  inherit version;

  src = fetchurl {
    url = "https://huggingface.co/buckets/huggingface/funes/resolve/v${version}/${source.asset}";
    inherit (source) hash;
  };

  # The download is the executable itself, not an archive.
  dontUnpack = true;
  sourceRoot = ".";
  dontStrip = true;

  # Upstream links against the system glibc (/lib64/ld-linux-x86-64.so.2), which
  # no NixOS host has. Patching the interpreter keeps the shipped binary usable
  # there; on a distro host it is equally fine. The darwin asset is Mach-O and
  # autoPatchelf aborts on it (`ELFError: Magic number does not match`), so the
  # hook and its libc both apply to Linux only.
  nativeBuildInputs = lib.optionals stdenv.hostPlatform.isLinux [ autoPatchelfHook ];
  buildInputs = lib.optionals stdenv.hostPlatform.isLinux [ stdenv.cc.cc.lib ];

  installPhase = ''
    runHook preInstall
    install -Dm755 $src $out/bin/funes
    runHook postInstall
  '';

  # Upstream's installer refuses a binary that does not report its version, and
  # so does this: a truncated or mis-built fetch is caught at build time.
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    $out/bin/funes --version | grep -qx "funes ${version}"
    runHook postInstallCheck
  '';

  meta = {
    description = "Durable memory for AI coding agents: verbatim recall over past sessions";
    homepage = "https://github.com/huggingface/funes";
    license = lib.licenses.asl20;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
      "aarch64-darwin"
    ];
    mainProgram = "funes";
  };
}
