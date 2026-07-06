const std = @import("std");

// Although this function looks imperative, note that its job is to
// declaratively construct a build graph that will be executed by an external
// runner.
pub fn build(b: *std.Build) void {
    // Standard target options allows the person running `zig build` to choose
    // what target to build for. Here we do not override the defaults, which
    // means any target is allowed, and the default is native. Other options
    // for restricting supported target set are available.
    const target = b.standardTargetOptions(.{});

    // Standard optimization options allow the person running `zig build` to select
    // between Debug, ReleaseSafe, ReleaseFast, and ReleaseSmall. Here we do not
    // set a preferred release mode, allowing the user to decide how to optimize.
    const optimize = b.standardOptimizeOption(.{});

    const lib = b.addStaticLibrary(.{
        .name = "sqlitefs",
        // In this case the main source file is merely a path, however, in more
        // complicated build scripts, this could be a generated file.
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    // This declares intent for the library to be installed into the standard
    // location when the user invokes the "install" step (the default step when
    // running `zig build`).
    b.installArtifact(lib);

    const exe = b.addExecutable(.{
        .name = "sqlitefs",
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });

    const for_check = b.addExecutable(.{
        .name = "sqlitefs-check",
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    const check = b.step("check", "Check if it compiles");
    check.dependOn(&for_check.step);

    const zqlite = b.dependency("zqlite", .{
        .target = target,
        .optimize = optimize,
    });

    exe.linkLibC();
    exe.linkSystemLibrary("sqlite3");
    exe.linkSystemLibrary("fuse");
    exe.root_module.addImport("zqlite", zqlite.module("zqlite"));

    for_check.linkLibC();
    for_check.linkSystemLibrary("sqlite3");
    for_check.linkSystemLibrary("fuse");
    for_check.root_module.addImport("zqlite", zqlite.module("zqlite"));

    // This declares intent for the executable to be installed into the
    // standard location when the user invokes the "install" step (the default
    // step when running `zig build`).
    b.installArtifact(exe);

    // This *creates* a Run step in the build graph, to be executed when another
    // step is evaluated that depends on it. The next line below will establish
    // such a dependency.
    const run_cmd = b.addRunArtifact(exe);

    // By making the run step depend on the install step, it will be run from the
    // installation directory rather than directly from within the cache directory.
    // This is not necessary, however, if the application depends on other installed
    // files, this ensures they will be present and in the expected location.
    run_cmd.step.dependOn(b.getInstallStep());

    // This allows the user to pass arguments to the application in the build
    // command itself, like this: `zig build run -- arg1 arg2 etc`
    if (b.args) |args| {
        run_cmd.addArgs(args);
    }

    // This creates a build step. It will be visible in the `zig build --help` menu,
    // and can be selected like this: `zig build run`
    // This will evaluate the `run` step rather than the default, which is "install".
    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);

    // Creates a step for unit testing. This only builds the test executable
    // but does not run it.
    const lib_unit_tests = b.addTest(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const run_lib_unit_tests = b.addRunArtifact(lib_unit_tests);

    const exe_unit_tests = b.addTest(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });

    const run_exe_unit_tests = b.addRunArtifact(exe_unit_tests);

    // Similar to creating the run step earlier, this exposes a `test` step to
    // the `zig build --help` menu, providing a way for the user to request
    // running the unit tests.
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_lib_unit_tests.step);
    test_step.dependOn(&run_exe_unit_tests.step);

    // Integration tests
    const test_options = b.addOptions();
    test_options.addOptionPath("sqlitefs_zig_exe_path", exe.getEmittedBin());

    // Build Haskell executable via cabal
    const cabal_build = b.addSystemCommand(&.{ "cabal", "build", "exe:sqlitefs" });
    cabal_build.setCwd(b.path("."));

    // Get Haskell executable path
    const get_haskell_exe = b.addSystemCommand(&.{ "cabal", "exec", "--", "which", "sqlitefs" });
    get_haskell_exe.setCwd(b.path("."));
    get_haskell_exe.step.dependOn(&cabal_build.step);

    const haskell_exe_path = get_haskell_exe.captureStdOut();
    test_options.addOptionPath("sqlitefs_haskell_exe_path", haskell_exe_path);

    const integration_tests = b.addTest(.{
        .root_source_file = b.path("tests/integration_test.zig"),
        .target = target,
        .optimize = optimize,
    });
    integration_tests.linkLibC();
    integration_tests.linkSystemLibrary("sqlite3");
    integration_tests.root_module.addImport("zqlite", zqlite.module("zqlite"));
    integration_tests.root_module.addOptions("build_options", test_options);

    const integration_test_step = b.step("test-fuse", "Run FUSE integration tests");
    const run_integration_tests = b.addRunArtifact(integration_tests);
    run_integration_tests.step.dependOn(&cabal_build.step);
    integration_test_step.dependOn(&run_integration_tests.step);
}
