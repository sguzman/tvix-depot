const std = @import("std");
const zqlite = @import("zqlite");
const fuse = @cImport({
    @cDefine("_FILE_OFFSET_BITS", "64");
    @cDefine("FUSE_USE_VERSION", "25");
    @cInclude("fuse.h");
    @cInclude("errno.h");
});

// Equivalent to Haskell's EnvReadOnly
const EnvReadMode = enum {
    read_only,
    read_write,
};

// Application state passed to all FUSE operations
const AppState = struct {
    conn: zqlite.Conn,
    read_mode: EnvReadMode,
    allocator: std.mem.Allocator,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator, db_path: []const u8) !Self {
        // Convert to null-terminated string for zqlite
        const db_path_z = try allocator.dupeZ(u8, db_path);
        defer allocator.free(db_path_z);
        const conn = try zqlite.Conn.init(db_path_z, zqlite.c.SQLITE_OPEN_CREATE | zqlite.c.SQLITE_OPEN_READWRITE);

        // Default to read-write, we'll determine actual mode based on table type
        return Self{
            .conn = conn,
            .read_mode = .read_write,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Self) void {
        self.conn.close();
    }
};

// Global state for FUSE operations (necessary due to C API limitations)
var g_app_state: ?*AppState = null;

// FUSE callback implementations
fn fuse_getattr(path: [*c]const u8, stbuf: [*c]fuse.struct_stat) callconv(.C) c_int {
    _ = g_app_state orelse return -fuse.ENOENT;
    _ = stbuf;
    std.debug.print("fuse_getattr: {s}\n", .{path});

    // TODO: Implement actual stat logic
    return -fuse.ENOSYS;
}

fn fuse_readdir(path: [*c]const u8, buf: ?*anyopaque, filler: fuse.fuse_fill_dir_t, offset: fuse.off_t, fi: ?*fuse.struct_fuse_file_info) callconv(.C) c_int {
    _ = g_app_state orelse return -fuse.ENOENT;
    _ = offset;
    _ = fi;
    std.debug.print("fuse_readdir: {s}\n", .{path});

    // Basic directory entries
    _ = filler.?(buf, ".", null, 0);
    _ = filler.?(buf, "..", null, 0);

    // TODO: Implement actual directory reading
    return 0;
}

fn fuse_open(path: [*c]const u8, fi: ?*fuse.struct_fuse_file_info) callconv(.C) c_int {
    _ = g_app_state orelse return -fuse.ENOENT;
    _ = fi;
    std.debug.print("fuse_open: {s}\n", .{path});

    // TODO: Implement actual file opening
    return -fuse.ENOSYS;
}

const fuse_operations = fuse.fuse_operations_compat25{
    .getattr = fuse_getattr,
    .readdir = fuse_readdir,
    .open = fuse_open,
    .init = null,
    .destroy = null,
    .access = null,
};

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();
    
    // Get command line arguments
    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);

    // Initialize app state with database connection
    var app_state = try AppState.init(allocator, "test.db");
    defer app_state.deinit();

    // Determine if table exists and its type (mirroring Haskell logic)
    const table_name = "files";
    const table_info = try checkTableType(&app_state, table_name);

    switch (table_info) {
        .not_found => {
            std.debug.print("No table named '{s}' exists, creating it\n", .{table_name});
            try createFilesTable(&app_state);
            std.debug.print("Table '{s}' created successfully, mounting read-write\n", .{table_name});
            app_state.read_mode = .read_write;
        },
        .view => {
            std.debug.print("Table '{s}' is a view, mounting read-only\n", .{table_name});
            app_state.read_mode = .read_only;
        },
        .table => {
            std.debug.print("Table '{s}' is a table, mounting read-write\n", .{table_name});
            app_state.read_mode = .read_write;
        },
        .unknown => |type_name| {
            std.debug.print("Table '{s}' is of unknown type '{s}', mounting read-only\n", .{ table_name, type_name });
            app_state.read_mode = .read_only;
        },
    }

    // Set global state for FUSE operations
    g_app_state = &app_state;

    // Convert arguments to C format for FUSE
    var c_args = try allocator.alloc([*c]u8, args.len);
    defer allocator.free(c_args);
    
    for (args, 0..) |arg, i| {
        c_args[i] = @constCast(@ptrCast(arg.ptr));
    }
    
    // Start FUSE filesystem with actual command line arguments
    _ = fuse.fuse_main_real_compat25(@intCast(args.len), c_args.ptr, &fuse_operations, @sizeOf(fuse.fuse_operations_compat25));
}

const TableInfo = union(enum) {
    not_found,
    view,
    table,
    unknown: []const u8,
};

fn checkTableType(app_state: *AppState, table_name: []const u8) !TableInfo {
    // Query sqlite_schema to determine table type (equivalent to Haskell query)
    var rows = try app_state.conn.rows("SELECT name, type FROM sqlite_schema WHERE name = ?", .{table_name});
    defer rows.deinit();

    if (rows.next()) |row| {
        const type_str = row.get([]const u8, 1);

        if (std.mem.eql(u8, type_str, "view")) {
            return .view;
        } else if (std.mem.eql(u8, type_str, "table")) {
            return .table;
        } else {
            // Allocate copy of type string since row data is temporary
            const type_copy = try app_state.allocator.dupe(u8, type_str);
            return TableInfo{ .unknown = type_copy };
        }
    } else {
        return .not_found;
    }
}

// Helper function to query file content from database
fn queryFileContent(app_state: *AppState, filename: []const u8) !?[]const u8 {
    var rows = try app_state.conn.rows("SELECT filecontent FROM files WHERE filename = ?", .{filename});
    defer rows.deinit();

    if (rows.next()) |row| {
        const content = row.get([]const u8, 0);
        // Make a copy since row data is temporary
        return try app_state.allocator.dupe(u8, content);
    }

    return null;
}

// Helper function to check if path has nested files (is a directory)
fn hasNestedFiles(app_state: *AppState, path: []const u8) !bool {
    const pattern = try std.fmt.allocPrint(app_state.allocator, "{s}/%", .{path});
    defer app_state.allocator.free(pattern);

    var rows = try app_state.conn.rows("SELECT 1 FROM files WHERE filename LIKE ? LIMIT 1", .{pattern});
    defer rows.deinit();

    return rows.next() != null;
}

// Convert C string to Zig slice (helper for FUSE paths)
fn cStrToSlice(c_str: [*c]const u8) []const u8 {
    return std.mem.span(c_str);
}

// Create the files table if it doesn't exist (equivalent to Haskell's createTestTable)
fn createFilesTable(app_state: *AppState) !void {
    try app_state.conn.exec(
        \\CREATE TABLE IF NOT EXISTS files (
        \\  filename TEXT PRIMARY KEY,
        \\  filecontent BLOB
        \\)
    , .{});
}

// Strip leading slash from path (matching Haskell logic)
fn stripLeadingSlash(path: []const u8) []const u8 {
    if (path.len > 0 and path[0] == '/') {
        return path[1..];
    }
    return path;
}

test "simple test" {
    var list = std.ArrayList(i32).init(std.testing.allocator);
    //defer list.deinit(); // try commenting this out and see if zig detects the memory leak!
    try list.append(42);
    try std.testing.expectEqual(@as(i32, 42), list.pop());
}
