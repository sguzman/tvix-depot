{ depot, lib, ... }:

(depot.tvix.crates.workspaceMembers.nix-compat.build.override {
  runTests = true;
})
