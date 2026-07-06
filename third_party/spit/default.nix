{ pkgs, lib, ... }:

let
  inherit (pkgs) stdenv fetchzip installShellFiles;
  # niv only supports GitHub, so we need to do this manually.
  rev = "388c1b5e21ae77051720aace5ba84cde20158f96";
in

stdenv.mkDerivation {
  pname = "spit";
  version = "0-${lib.substring 0 7 rev}";

  src = fetchzip {
    url = "https://git.vuxu.org/spit/snapshot/spit-${rev}.tar.gz";
    sha256 = "1yagx7r8k526bknvq13357rzqgr5a4fnpdi27k9g9nia2xmxs2zk";
  };

  nativeBuildInputs = [
    installShellFiles
  ];

  installPhase = ''
    runHook preInstall
    install -Dm755 spit -t "$out/bin"
    installManPage spit.1
    runHook postInstall
  '';

  meta = {
    description = "Atomically create a file with content";
    platforms = lib.platforms.unix;
    license = lib.licenses.cc0;
    homepage = "https://git.vuxu.org/spit/";
    maintainers = [ lib.maintainers.sternenseemann ];
    mainProgram = "spit";
  };
}
