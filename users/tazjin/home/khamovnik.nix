# Home manage configuration for khamovnik.

{ depot, pkgs, ... }: # readTree
{ config, lib, ... }: # home-manager

let
  # Determine whether private Yandex-specific configuration should be loaded,
  # and fail if it is unexpectedly not available.
  yandexConfigIncludes =
    let
      hostname = if builtins.pathExists "/etc/hostname" then builtins.readFile "/etc/hostname" else "";
      isKhamovnik = hostname == "khamovnik\n";
      private = /arc/junk/tazjin;
      hasPrivate = builtins.pathExists private;
    in
    assert isKhamovnik -> hasPrivate;
    if !isKhamovnik then [ ] else [
      (private + "/nixos/home.nix")
    ];
in

{
  imports = [
    depot.users.tazjin.home.shared
  ] ++ yandexConfigIncludes;
}
