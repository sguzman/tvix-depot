{ depot, pkgs, lib, ... }:

let
  # can be removed once we reach https://github.com/NixOS/nixpkgs/pull/398551
  gtkdialog = pkgs.callPackage
    (
      { lib
      , stdenv
      , meson
      , ninja
      , cmake
      , gtk-layer-shell
      , bison
      , flex
      , vte
      , fetchFromGitHub
      , gtk3
      , pkg-config
      ,
      }:

      stdenv.mkDerivation rec {
        pname = "gtkdialog";
        version = "0.8.6-pre";

        src = fetchFromGitHub {
          owner = "puppylinux-woof-CE";
          repo = "gtkdialog";
          # master branch commit that includes the fix for GCC 14
          rev = "db9b3347d2e001c7530f471e7e89c1b34011e7cf";
          hash = "sha256-VaKyR7KJOAHzZ3YrTVDN7DssRNQeWhZExiY79eEZNP4=";
        };

        nativeBuildInputs = [ pkg-config meson ninja cmake bison flex ];
        buildInputs = [ gtk3 gtk-layer-shell vte ];

        meta = {
          homepage = "https://github.com/puppylinux-woof-CE/gtkdialog";
          # community links: http://murga-linux.com/puppy/viewtopic.php?t=111923 -> https://github.com/01micko/gtkdialog
          description = "Small utility for fast and easy GUI building from many scripted and compiled languages";
          mainProgram = "gtkdialog";
          license = lib.licenses.gpl2Plus;
          platforms = lib.platforms.linux;
        };
      }
    )
    { };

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
        gtkdialog = "${gtkdialog}/bin/gtkdialog";
      };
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
