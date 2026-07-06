{ depot, pkgs, lib, ... }:

let
  bins = depot.nix.getBins pkgs.findutils [ "find" ]
    // depot.nix.getBins pkgs.which [ "which" ]
    // depot.nix.getBins pkgs.glib [ "gsettings" ];

in
depot.nix.readTree.drvTargets rec {

  vim-for-cmd = depot.nix.writeExecline "vim-for-cmd" { readNArgs = 1; } [
    "backtick"
    "-iE"
    "path"
    [ bins.which "$1" ]
    "vim"
    "$path"
  ];

  findia = depot.nix.writeExecline "findia"
    {
      readNArgs = 1;
      # TODO: comment out, thanks to sterni blocking the runExecline change
      # meta.description = ''
      #   Find case-insensitive anywhere (globbing)

      #   Usage: findia <pattern> <more find(1) arguments>
      # '';
    } [
    bins.find
    "-iname"
    "*\${1}*"
    "$@"
  ];

  findial = depot.nix.writeExecline "findial"
    {
      readNArgs = 1;
      # TODO: comment out, thanks to sterni blocking the runExecline change
      # meta.description = ''
      #   Find case-insensitive anywhere (globbing), follow symlinks";

      #   Usage: findial <pattern> <more find(1) arguments>
      # '';
    } [
    bins.find
    "-L"
    "-iname"
    "*\${1}*"
    "$@"
  ];

  findian = depot.nix.writeExecline "findian"
    {
      readNArgs = 2;
      # TODO: comment out, thanks to sterni blocking the runExecline change
      # meta.description = ''
      #   Find case-insensitive anywhere (globbing) in directory

      #   Usage: findian <directory> <pattern> <more find(1) arguments>
      # '';
    } [
    bins.find
    "$1"
    "-iname"
    "*\${2}*"
    "$@"
  ];

  findiap = depot.nix.writeExecline "findiap"
    {
      readNArgs = 2;
      # TODO: comment out, thanks to sterni blocking the runExecline change
      # meta.description = ''
      #   Find case-insensitive anywhere (globbing) in directory, the pattern allows for paths.

      #   Usage: findiap <directory> <pattern> <more find(1) arguments>
      # '';
    } [
    bins.find
    "$1"
    "-ipath"
    "*\${2}*"
    "$@"
  ];

  bell = depot.nix.writeExecline "bell" { } [
    "if"
    [
      "pactl"
      "upload-sample"
      "${pkgs.sound-theme-freedesktop}/share/sounds/freedesktop/stereo/complete.oga"
      "bell-window-system"
    ]
    "pactl"
    "play-sample"
    "bell-window-system"
  ];

  prefer-dark = prefer-theme "prefer-dark";
  prefer-light = prefer-theme "prefer-light";

  # turn this command into a writeExecline call:
  prefer-theme = theme: depot.nix.writeExecline "prefer-theme" { } [
    "env"
    "GSETTINGS_SCHEMA_DIR=${pkgs.gsettings-desktop-schemas}/share/gsettings-schemas/gsettings-desktop-schemas-${pkgs.gsettings-desktop-schemas.version}/glib-2.0/schemas/"
    bins.gsettings
    "set"
    "org.gnome.desktop.interface"
    "color-scheme"
    theme
  ];

}
