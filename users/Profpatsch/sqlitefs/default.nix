{ depot, pkgs, lib, ... }:

let

  exes = [
    {
      exeName = "sqlitefs";
      toolsVar = "COPY_TOOLS";
      exeTools = { };
    }
  ];

  drv = pkgs.haskellPackages.mkDerivation {
    pname = "sqlitefs";
    version = "0.0.1-unreleased";

    src = depot.users.Profpatsch.exactSource ./. [
      ./sqlitefs.cabal
      ./src/Sqlitefs.hs
      ./Main.hs
    ];

    isLibrary = false;

    executableToolDepends = [ pkgs.makeWrapper ];

    libraryHaskellDepends = [
      depot.users.Profpatsch.my-prelude
      pkgs.haskellPackages.HFuse
      pkgs.haskellPackages.sqlite-simple
      pkgs.haskellPackages.hspec-hedgehog
    ];

    license = lib.licenses.mit;

  };

in
drv
