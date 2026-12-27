# The org-semantic search program, as released upstream.

{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  openssl,
}:

stdenv.mkDerivation (finalAttrs: {
  pname = "org-semantic";
  version = "0.8.6";

  src = fetchurl {
    url = "https://github.com/alberti42/org-semantic/releases/download/v${finalAttrs.version}/org-semantic-${finalAttrs.version}-bin-x86_64-linux.tar.gz";
    sha256 = "003250624f680fda9bb2cdfc52238948bfccde00885e269a71bdc4b2be0d072d";
  };

  sourceRoot = ".";
  nativeBuildInputs = [ autoPatchelfHook ];
  buildInputs = [
    (lib.getLib stdenv.cc.cc)
    openssl
  ];

  installPhase = ''
    runHook preInstall
    find . -type f -name org-semantic -exec install -Dm755 {} $out/bin/org-semantic \;
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    $out/bin/org-semantic --version
  '';

  meta = {
    description = "Search Org notes by meaning or by word";
    homepage = "https://github.com/alberti42/org-semantic";
    license = lib.licenses.mit;
    mainProgram = "org-semantic";
    platforms = [ "x86_64-linux" ];
  };
})
