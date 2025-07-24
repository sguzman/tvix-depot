const std = @import("std");
const zqlite = @import("zqlite");
const build_options = @import("build_options");
const testing = std.testing;

test "add single file" {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    // Create temporary mount point
    var tmp_dir = std.testing.tmpDir(.{});
    defer tmp_dir.cleanup();

    // Create temporary database file
    const test_db_file = try tmp_dir.dir.createFile("test.db", .{});
    test_db_file.close();

    const test_db_path = try tmp_dir.dir.realpathAlloc(allocator, "test.db");
    defer allocator.free(test_db_path);

    // Initialize database with schema
    {
        const db_path_z = try allocator.dupeZ(u8, test_db_path);
        defer allocator.free(db_path_z);

        const conn = try zqlite.Conn.init(db_path_z, zqlite.c.SQLITE_OPEN_CREATE | zqlite.c.SQLITE_OPEN_READWRITE);
        defer conn.close();

        try conn.exec("CREATE TABLE files (filename TEXT PRIMARY KEY, filecontent BLOB)", .{});
    }

    // Create temporary mount point
    try tmp_dir.dir.makeDir("mount");
    const mount_point = try tmp_dir.dir.realpathAlloc(allocator, "mount");
    defer allocator.free(mount_point);

    // Get executable path
    const exe_path = build_options.sqlitefs_exe_path;

    // Start sqlitefs process
    var child_process = std.process.Child.init(&.{ exe_path, "-f", mount_point, test_db_path }, allocator);
    child_process.stdout_behavior = .Pipe;
    child_process.stderr_behavior = .Pipe;

    try child_process.spawn();
    defer _ = child_process.kill() catch {};

    // Wait for FUSE initialization with timeout
    const init_timeout_ms = 5000;
    const start_time = std.time.milliTimestamp();
    var fuse_initialized = false;
    var all_stderr = std.ArrayList(u8).init(allocator);
    defer all_stderr.deinit();

    if (child_process.stderr) |stderr| {
        // Make stderr non-blocking
        const flags = std.posix.fcntl(stderr.handle, std.posix.F.GETFL, 0) catch 0;
        _ = std.posix.fcntl(stderr.handle, std.posix.F.SETFL, flags | 0x800) catch {}; // O_NONBLOCK = 0x800

        while (std.time.milliTimestamp() - start_time < init_timeout_ms) {
            var read_buffer: [256]u8 = undefined;
            const bytes_read = stderr.read(&read_buffer) catch |err| switch (err) {
                error.WouldBlock => {
                    // No data available, sleep and try again
                    std.time.sleep(50 * std.time.ns_per_ms);
                    continue;
                },
                else => |e| {
                    std.debug.print("Error reading stderr: {}\n", .{e});
                    break;
                },
            };

            if (bytes_read == 0) break; // EOF

            // Append to our buffer
            all_stderr.appendSlice(read_buffer[0..bytes_read]) catch break;

            // Check if we've seen the init message
            if (std.mem.indexOf(u8, all_stderr.items, "FUSE_INIT_COMPLETE")) |_| {
                fuse_initialized = true;
                break;
            }
        }

        std.debug.print("Child stderr output: {s}\n", .{all_stderr.items});
    }

    if (!fuse_initialized) {
        std.debug.print("FUSE initialization timed out after {}ms\n", .{init_timeout_ms});
        return error.FuseInitTimeout;
    }

    std.debug.print("FUSE initialization completed successfully\n", .{});

    // Check if the filesystem is actually mounted using mount(1)
    var mount_check = std.process.Child.init(&.{ "mount", "-t", "fuse.sqlitefs" }, allocator);
    mount_check.stdout_behavior = .Pipe;
    mount_check.stderr_behavior = .Pipe;

    _ = mount_check.spawnAndWait() catch {};
    if (mount_check.stdout) |stdout| {
        const mount_output = try stdout.readToEndAlloc(allocator, 4096);
        defer allocator.free(mount_output);
        std.debug.print("FUSE mounts:\n{s}\n", .{mount_output});
    }

    // Test: Create a file through the filesystem
    const test_file_path = try std.fs.path.join(allocator, &.{ mount_point, "test.txt" });
    defer allocator.free(test_file_path);

    const test_content = "Hello, SQLiteFS!";

    // Check if mount point is accessible
    std.debug.print("Attempting to write to: {s}\n", .{test_file_path});
    var mount_dir = std.fs.cwd().openDir(mount_point, .{}) catch |err| {
        std.debug.print("Cannot open mount directory {s}: {}\n", .{ mount_point, err });
        return err;
    };
    mount_dir.close();

    // Write file through filesystem
    std.fs.cwd().writeFile(.{ .sub_path = test_file_path, .data = test_content }) catch |err| {
        std.debug.print("Failed to write file {s}: {}\n", .{ test_file_path, err });
        return err;
    };

    std.debug.print("Successfully wrote file {s}\n", .{test_file_path});

    // Immediately try to read the file back to verify FUSE is working
    const immediate_read = std.fs.cwd().readFileAlloc(allocator, test_file_path, 1024) catch |err| {
        std.debug.print("Cannot read file back immediately: {}\n", .{err});
        std.debug.print("This suggests FUSE mount is not working\n", .{});
        return err;
    };
    defer allocator.free(immediate_read);
    std.debug.print("Immediate read back successful, content: '{s}'\n", .{immediate_read});

    // Verify file exists in database
    const db_path_z = try allocator.dupeZ(u8, test_db_path);
    defer allocator.free(db_path_z);

    const conn = try zqlite.Conn.init(db_path_z, zqlite.c.SQLITE_OPEN_READONLY);
    errdefer {
        // Create persistent copy of database for debugging
        const debug_db_path = "/tmp/sqlitefs_test_failure.db";
        conn.exec("VACUUM INTO ?", .{debug_db_path}) catch {};
        std.debug.print("Error opening database. Debug copy saved to: {s}\n", .{debug_db_path});
    }
    defer conn.close();

    var rows = try conn.rows("SELECT filecontent FROM files WHERE filename = ?", .{"test.txt"});
    defer rows.deinit();

    if (rows.next()) |row| {
        const result = row.get([]const u8, 0);
        try testing.expectEqualStrings(test_content, result);
    } else {
        // Create persistent copy of database for debugging
        const debug_db_path = "/tmp/sqlitefs_test_failure.db";
        conn.exec("VACUUM INTO ?", .{debug_db_path}) catch {};

        // Also check what files exist in the database
        var all_rows = conn.rows("SELECT filename, length(filecontent) FROM files", .{}) catch |err| {
            std.debug.print("Error querying all files: {}\n", .{err});
            try testing.expect(false);
            return;
        };
        defer all_rows.deinit();

        std.debug.print("Files in database:\n", .{});
        while (all_rows.next()) |row| {
            const filename = row.get([]const u8, 0);
            const content_len = row.get(i64, 1);
            std.debug.print("  - {s} (length: {})\n", .{ filename, content_len });
        }

        std.debug.print("No row found for 'test.txt'. Debug copy saved to: {s}\n", .{debug_db_path});
        try testing.expect(false); // No row found
    }

    // Verify file can be read back through filesystem
    const read_content = try std.fs.cwd().readFileAlloc(allocator, test_file_path, 1024);
    defer allocator.free(read_content);

    try testing.expectEqualStrings(test_content, read_content);

    // Kill the child process
    _ = child_process.kill() catch {};
    _ = try child_process.wait();
}
