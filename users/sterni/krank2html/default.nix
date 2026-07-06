{ pkgs, ... }:

pkgs.runCommandNoCC "krank2html"
{
  nativeBuildInputs = [
    pkgs.buildPackages.installShellFiles
    pkgs.buildPackages.mandoc
  ];
  buildInputs = [
    pkgs.gawk
  ];
  outputs = [ "out" "man" ];
} ''
  install -Dm755 "${./krank2html.awk}" "$out/bin/krank2html"

  manPage="${./krank2html.1}"
  # TODO(sterni): enable -W style which checks for referenced man pages
  # (requiring MANPATH to be set). Currently we deliberately reference krank(1)
  # which doesn't exist.
  mandoc -Tlint -W warning "$manPage"
  installManPage "$manPage"

  patchShebangs "$out/bin/krank2html"
  compressManPages "$man"
''
