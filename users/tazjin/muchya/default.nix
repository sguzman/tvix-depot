{ depot, pkgs, ... }:

pkgs.rustPlatform.buildRustPackage {
  name = "muchya";
  src = depot.third_party.gitignoreSource ./.;
  cargoLock.lockFile = ./Cargo.lock;
  nativeBuildInputs = [ pkgs.pkg-config ];
  buildInputs = [ pkgs.openssl pkgs.notmuch ];
}
