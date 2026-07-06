{ depot, pkgs, lib, ... }:

let

  exes = [
    {
      exeName = "copy";
      toolsVar = "COPY_TOOLS";
      exeTools = { };
    }
    {
      exeName = "qr-code";
      toolsVar = "QR_CODE_TOOLS";
      exeTools = {
        qrencode = "${pkgs.qrencode}/bin/qrencode";
        gtkdialog = "${depot.users.Profpatsch.gtkdialog}/bin/gtkdialog";
        zbarcam = "${pkgs.zbar}/bin/zbarcam";
      };
    }
    {
      exeName = "camera";
      toolsVar = "CAMERA_TOOLS";
      exeTools = {
        exiftool = "${pkgs.exiftool}/bin/exiftool";
      };
    }
    {
      exeName = "line-timer";
      toolsVar = "LINE_TIMER_TOOLS";
      exeTools = { };
    }
  ];

  drv = pkgs.haskellPackages.mkDerivation {
    pname = "my-tools";
    version = "0.0.1-unreleased";

    src = depot.users.Profpatsch.exactSource ./. [
      ./my-tools.cabal
      ./src/MyTools.hs
      ./exe/Copy.hs
      ./exe/QrCode.hs
      ./exe/Camera.hs
      ./exe/LineTimer.hs
    ];

    isLibrary = false;

    executableToolDepends = [ pkgs.makeWrapper ];

    libraryHaskellDepends = [
      depot.users.Profpatsch.my-prelude
      pkgs.haskellPackages.optparse-simple
      pkgs.haskellPackages.temporary
    ];

    # I copied this from `__generateOptparseApplicativeCompletion` because I can’t be bothered
    # to figure out how the haskellPackages override callPackage bs really works.
    postInstall = lib.concatMapStringsSep "\n"
      (exe: ''
        # Wrap the tools around the executable
        wrapProgram "''${!outputBin}/bin/${exe.exeName}" --set ${exe.toolsVar} '${builtins.toJSON exe.exeTools}'

        bashCompDir="''${!outputBin}/share/bash-completion/completions"
        zshCompDir="''${!outputBin}/share/zsh/vendor-completions"
        fishCompDir="''${!outputBin}/share/fish/vendor_completions.d"
        mkdir -p "$bashCompDir" "$zshCompDir" "$fishCompDir"
        "''${!outputBin}/bin/${exe.exeName}" --bash-completion-script "''${!outputBin}/bin/${exe.exeName}" >"$bashCompDir/${exe.exeName}"
        "''${!outputBin}/bin/${exe.exeName}" --zsh-completion-script "''${!outputBin}/bin/${exe.exeName}" >"$zshCompDir/_${exe.exeName}"
        "''${!outputBin}/bin/${exe.exeName}" --fish-completion-script "''${!outputBin}/bin/${exe.exeName}" >"$fishCompDir/${exe.exeName}.fish"
      '')
      exes;

    license = lib.licenses.mit;

  };

in
drv
