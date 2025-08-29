{ depot, pkgs, lib, ... }:

let
  # update README.md when changing this
  runtimeDependencies = [
    depot.users.sterni.mn2html
    pkgs.mblaze
    pkgs.execline # execline-cd, importas, pipeline
    # coreutils   # for printf (assumed to be installed)
    pkgs.pandoc
    pkgs.lowdown
  ];

  # … and this
  buildInputs = [
    pkgs.cbqn
  ];

  BQN_LIBS = depot.third_party.bqn-libs + "/lib";
in

pkgs.runCommandNoCC "blerg"
{
  src = builtins.path {
    name = "blerg";
    path = ./.;
    filter = type: name: type == "file" -> lib.hasSuffix ".bqn" name;
  };
  nativeBuildInputs = [ pkgs.buildPackages.makeWrapper ];
  inherit buildInputs;
  passthru.shell = pkgs.mkShell {
    name = "blërg-shell";
    packages = runtimeDependencies ++ buildInputs ++ [
      # for -mhttp.server
      pkgs.python3
    ];
    inherit BQN_LIBS;
  };
}
  ''
    BQN "$src/tests.bqn"

    libexec="$out/libexec/blërg"
    entrypoint="$libexec/blërg.bqn"

    install -Dm755 "$src"/*.bqn -t "$libexec"
    patchShebangs "$entrypoint"

    makeWrapper "$entrypoint" "$out/bin/blërg" \
      --prefix PATH : "${lib.makeBinPath runtimeDependencies}" \
      --set BQN_LIBS "${BQN_LIBS}"
  ''
