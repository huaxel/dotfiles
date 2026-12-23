# Vendor-signed bundle, shipped untouched: any fixup would invalidate the
# signature. Reading a card still needs the `beid-token` cask's middleware.
{
  lib,
  stdenvNoCC,
  fetchurl,
  undmg,
}:

stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "beid-viewer";
  version = "5.1.31";

  src = fetchurl {
    url = "https://eid.belgium.be/sites/default/files/software/eID%20Viewer-${finalAttrs.version}.dmg";
    name = "eid-viewer-${finalAttrs.version}.dmg";
    hash = "sha256-r6B5XaDB1JtK8MneDzim9mxJMKtMx4WCLKLrf9h3O1s=";
  };

  nativeBuildInputs = [ undmg ];
  sourceRoot = ".";
  dontConfigure = true;
  dontBuild = true;
  dontFixup = true;

  installPhase = ''
    runHook preInstall
    mkdir -p $out/Applications
    cp -R "eID Viewer.app" $out/Applications/
    runHook postInstall
  '';

  meta = {
    description = "Viewer for Belgian eID card data";
    homepage = "https://eid.belgium.be/";
    license = lib.licenses.lgpl3Plus;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = lib.platforms.darwin;
  };
})
