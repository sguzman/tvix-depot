{ depot, lib, ... }:

(depot.tvix.crates.workspaceMembers.nar-bridge.build.override {
  runTests = true;
})
