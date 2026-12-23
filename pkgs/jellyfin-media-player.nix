# The 1.12 release. nixpkgs' attribute of this name is now the
# jellyfin-desktop 2.x pre-release rewrite. Vendor-signed, shipped untouched.
{
  lib,
  stdenvNoCC,
  fetchurl,
  undmg,
}:

stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "jellyfin-media-player";
  version = "1.12.0";

  src = fetchurl {
    url = "https://github.com/jellyfin/jellyfin-media-player/releases/download/v${finalAttrs.version}/JellyfinMediaPlayer-${finalAttrs.version}-AppleSilicon.dmg";
    sha256 = "272412af869f5278b93c16cda2657de3cda50e595a68a1c062b8dff5e40980bc";
  };

  nativeBuildInputs = [ undmg ];
  sourceRoot = ".";
  dontConfigure = true;
  dontBuild = true;
  dontFixup = true;

  installPhase = ''
    runHook preInstall
    mkdir -p $out/Applications
    cp -R "Jellyfin Media Player.app" $out/Applications/
    runHook postInstall
  '';

  meta = {
    description = "Jellyfin desktop client";
    homepage = "https://github.com/jellyfin/jellyfin-media-player";
    license = lib.licenses.gpl2Only;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "aarch64-darwin" ];
  };
})
