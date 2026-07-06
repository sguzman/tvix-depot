{ depot, pkgs, ... }:

pkgs.rustPlatform.buildRustPackage {
  name = "niri-reap";
  src = depot.third_party.gitignoreSource ./.;
  cargoLock.lockFile = ./Cargo.lock;
}
