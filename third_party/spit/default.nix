{ pkgs, lib, ... }:

let
  inherit (pkgs) stdenv fetchzip installShellFiles;
  # niv only supports GitHub, so we need to do this manually.
  rev = "6354a58f9d0924781660bcb29608917a58941500";
in

stdenv.mkDerivation {
  pname = "spit";
  version = "0-${lib.substring 0 7 rev}";

  src = fetchzip {
    url = "https://git.vuxu.org/spit/snapshot/spit-${rev}.tar.gz";
    sha256 = "07c2a23rdk471f5y4p4hgankfpbapcyhgc8jb96q4v8pahvc1nyx";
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
    description = "Atomically create file from standard input";
    platforms = lib.platforms.unix;
    license = lib.licenses.cc0;
    homepage = "https://git.vuxu.org/spit/";
    maintainers = [ lib.maintainers.sternenseemann ];
    mainProgram = "spit";
  };
}
