# Alternative srcOnly implementation that only accepts derivations (created by
# stdenv.mkDerivation) as its input. Notably, it is not affected by
# https://github.com/NixOS/nixpkgs/issues/269539 which is triggered by pkgs.git
# after https://github.com/NixOS/nixpkgs/commit/318b8c61bdacb3e5c190c5ab3a7acd.
#
# Based on https://github.com/NixOS/nixpkgs/pull/425937. Vendoring the codepath
# for mkDerivation is probably simpler than overlaying a version of this that
# avoids invalidating the cache for GHC.
{ lib, ... }:

pkg:

pkg.overrideAttrs (_finalAttrs: prevAttrs: {
  name = "${prevAttrs.name or "${prevAttrs.pname}-${prevAttrs.version}"}-source";

  outputs = [ "out" ];

  phases = [
    "unpackPhase"
    "patchPhase"
    "installPhase"
  ];
  separateDebugInfo = false;

  dontUnpack = lib.warnIf
    (prevAttrs.dontUnpack or false)
    "srcOnly: derivation has dontUnpack set, overriding"
    false;

  dontInstall = false;
  installPhase = "cp -pr --reflink=auto -- . $out";
})
