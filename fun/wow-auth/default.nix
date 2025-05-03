{ pkgs, ... }:

pkgs.buildGoModule {
  name = "wow-auth";
  src = ./.;
  vendorHash = null; # no deps

  ldflags = [
    "-X"
    "main.defaultDir=${./public}"
  ];
}
