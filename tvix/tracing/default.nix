{ depot, lib, ... }:

(depot.tvix.crates.workspaceMembers.tvix-tracing.build.override {
  runTests = true;
})
