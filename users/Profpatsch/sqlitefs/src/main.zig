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

// File/directory entry types
const EntryType = enum {
    regular_file,
    directory,
};

// Result type for file info queries
const FileInfo = struct {
    content: []const u8,
    has_nested: bool,
};

const FileQueryResult = union(enum) {
    not_found,
    found: FileInfo,
};

// File handle state (equivalent to Haskell's State)
const FileState = struct {
    content: []const u8,
    read_write: ReadWriteMode,

    const Self = @This();

    pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
        allocator.free(self.content);
    }
};

// Read/write mode for individual files (equivalent to Haskell's ReadWrite)
const ReadWriteMode = enum {
    write_only,
    read_write,
    read_only,
};

// Bitfields from C struct fuse_file_info (packed into u32, lowest bit first)
const FuseFileInfoBitfields = packed struct(u32) {
    direct_io: u1,
    keep_cache: u1,
    flush: u1,
    nonseekable: u1,
    flock_release: u1,
    padding: u27,
};

// Zig equivalent of C struct fuse_file_info from fuse_common.h
const FuseFileInfo = extern struct {
    flags: c_int,
    fh_old: c_ulong,
    writepage: c_int,
    bitfields: FuseFileInfoBitfields,
    fh: u64,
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
    const state = g_app_state orelse return -fuse.ENOENT;
    const path_slice = cStrToSlice(path);
    std.debug.print("fuse_getattr: {s}\n", .{path_slice});

    // Special case for root directory
    if (std.mem.eql(u8, path_slice, "/")) {
        std.debug.print("fuse_getattr: root directory\n", .{});
        fillFileStat(stbuf, state.read_mode, 0, .directory);
        return 0;
    }

    // Strip leading slash and query database
    const filename = stripLeadingSlash(path_slice);

    // Query for file content and check for nested files
    const file_info = queryFileInfo(state, filename) catch |err| {
        std.debug.print("fuse_getattr: database error: {}\n", .{err});
        return -fuse.EIO;
    };

    switch (file_info) {
        .not_found => {
            // File not found in database, check if it's a directory prefix
            if (hasNestedFiles(state, filename)) |has_nested| {
                if (has_nested) {
                    std.debug.print("fuse_getattr: directory found (prefix): {s}\n", .{path_slice});
                    fillFileStat(stbuf, state.read_mode, 0, .directory);
                    return 0;
                }
            } else |err| {
                std.debug.print("fuse_getattr: database error checking nested: {}\n", .{err});
            }

            std.debug.print("fuse_getattr: file not found: {s}\n", .{path_slice});
            return -fuse.ENOENT;
        },
        .found => |info| {
            std.debug.print("fuse_getattr: file found: {s}\n", .{path_slice});
            const entry_type: EntryType = if (info.has_nested) .directory else .regular_file;
            fillFileStat(stbuf, state.read_mode, info.content.len, entry_type);
            return 0;
        },
    }
}

fn fuse_readdir(path: [*c]const u8, buf: ?*anyopaque, filler: fuse.fuse_fill_dir_t, offset: fuse.off_t, fi: ?*fuse.struct_fuse_file_info) callconv(.C) c_int {
    const state = g_app_state orelse return -fuse.ENOENT;
    const path_slice = cStrToSlice(path);
    _ = fi;

    std.debug.print("fuse_readdir: {s} (offset: {})\n", .{ path_slice, offset });

    // Use FUSE readdir mode 1: ignore offset parameter, pass 0 to filler
    // This reads the whole directory in a single operation
    // If offset > 0, this is a continuation call - return no more entries
    if (offset > 0) {
        std.debug.print("fuse_readdir: offset > 0, no more entries\n", .{});
        return 0;
    }

    // Determine path parameter for SQL query
    const path_param = if (std.mem.eql(u8, path_slice, "/")) "" else stripLeadingSlash(path_slice);

    var file_count: usize = 0;
    var rows = state.conn.rows(
        \\SELECT filename, filecontent, COALESCE((SELECT 1 FROM files WHERE filename LIKE f.filename || '/%' LIMIT 1), 0) as has_nested
        \\FROM files f
        \\WHERE CASE
        \\  WHEN ? = '' THEN
        \\    -- Root directory: show files without slashes AND directories (files with exactly one slash)
        \\    (filename NOT LIKE '%/%' OR (filename LIKE '%/%' AND filename NOT LIKE '%/%/%'))
        \\  ELSE
        \\    -- Subdirectory: original logic
        \\    ((filename = ? OR filename LIKE ? || '/%') AND filename NOT LIKE ? || '/%/%')
        \\  END
        \\ORDER BY filename
    , .{ path_param, path_param, path_param, path_param }) catch |err| {
        std.debug.print("fuse_readdir: database error: {}\n", .{err});
        return -fuse.EIO;
    };
    defer rows.deinit();

    // Track which entries we've already added to avoid duplicates
    var seen_entries = std.ArrayList([]const u8).init(state.allocator);
    defer {
        for (seen_entries.items) |entry| {
            state.allocator.free(entry);
        }
        seen_entries.deinit();
    }

    // Process files immediately with no memory allocation needed
    while (rows.next()) |row| {
        const filename = row.get([]const u8, 0);

        // For directory listings, we need to extract the appropriate name for the display
        const display_name = if (std.mem.eql(u8, path_slice, "/")) blk: {
            // Root directory: check if filename contains a slash
            if (std.mem.indexOf(u8, filename, "/")) |slash_pos| {
                // Show only the directory name, not the full path
                break :blk filename[0..slash_pos];
            } else {
                // File without slash: show as-is
                break :blk filename;
            }
        } else blk: {
            // Non-root directory: strip the directory prefix from filenames
            const dir_path = stripLeadingSlash(path_slice);
            const prefix = std.fmt.allocPrint(state.allocator, "{s}/", .{dir_path}) catch {
                // Fallback on allocation error
                break :blk filename;
            };
            defer state.allocator.free(prefix);

            if (std.mem.startsWith(u8, filename, prefix)) {
                // Strip the directory prefix (e.g., "dir/file.txt" -> "file.txt")
                break :blk filename[prefix.len..];
            } else {
                // Fallback: show as-is
                break :blk filename;
            }
        };

        // Check if we've already added this entry
        var already_seen = false;
        for (seen_entries.items) |seen| {
            if (std.mem.eql(u8, seen, display_name)) {
                already_seen = true;
                break;
            }
        }

        if (already_seen) {
            std.debug.print("fuse_readdir: skipping duplicate: '{s}'\n", .{display_name});
            continue;
        }

        std.debug.print("fuse_readdir: adding file: '{s}' (display: '{s}')\n", .{ filename, display_name });

        // Remember this entry
        const entry_copy = state.allocator.dupe(u8, display_name) catch continue;
        seen_entries.append(entry_copy) catch {
            state.allocator.free(entry_copy);
            continue;
        };

        // Convert to null-terminated string for FUSE
        const filename_z = state.allocator.dupeZ(u8, display_name) catch continue;
        defer state.allocator.free(filename_z);

        if (filler.?(buf, filename_z.ptr, null, 0) != 0) {
            std.debug.print("fuse_readdir: filler returned error, stopping\n", .{});
            return -fuse.EIO;
        }
        file_count += 1;
    }

    std.debug.print("fuse_readdir: listed {} files in {s}\n", .{ file_count, path_slice });
    return 0;
}

fn fuse_open(path: [*c]const u8, fi: ?*fuse.struct_fuse_file_info) callconv(.C) c_int {
    const state = g_app_state orelse return -fuse.ENOENT;
    const path_slice = cStrToSlice(path);
    const file_info: *FuseFileInfo = @ptrCast(@alignCast(fi orelse return -fuse.EIO));

    std.debug.print("fuse_open: {s} (flags: 0x{X})\n", .{ path_slice, file_info.flags });

    // Check for unsupported flags (equivalent to Haskell's flag validation)
    const unsupported_flags = file_info.flags & ~@as(c_int, fuse.O_ACCMODE);
    if (unsupported_flags != 0) {
        std.debug.print("WARN fuse_open: unsupported flags: 0x{X} (access mode: {})\n", .{ unsupported_flags, file_info.flags & fuse.O_ACCMODE });
    }

    // Determine read/write mode based on app state and open mode
    const open_mode = file_info.flags & fuse.O_ACCMODE;
    const read_write_mode = determineReadWriteMode(state.read_mode, open_mode);

    // Strip leading slash and query file content
    const filename = stripLeadingSlash(path_slice);
    const content = queryFileContent(state, filename) catch |err| {
        std.debug.print("fuse_open: database error: {}\n", .{err});
        return -fuse.EIO;
    };

    if (content == null) {
        std.debug.print("fuse_open: file not found: {s}\n", .{path_slice});
        return -fuse.ENOENT;
    }

    // Create file state and store in file handle
    const file_state = state.allocator.create(FileState) catch {
        if (content) |c| state.allocator.free(c);
        return -fuse.ENOMEM;
    };

    file_state.* = FileState{
        .content = content.?,
        .read_write = read_write_mode,
    };

    // Store pointer to file state in FUSE file handle
    file_info.fh = @intFromPtr(file_state);

    const bitfield_value = @as(u32, @bitCast(file_info.bitfields));
    std.debug.print("fuse_open: file opened successfully: {s} (bitfields: 0x{X})\n", .{ path_slice, bitfield_value });
    return 0;
}

fn fuse_read(path: [*c]const u8, buf: [*c]u8, size: usize, offset: fuse.off_t, fi: ?*fuse.struct_fuse_file_info) callconv(.C) c_int {
    const path_slice = cStrToSlice(path);
    const file_info: *FuseFileInfo = @ptrCast(@alignCast(fi orelse return -fuse.EIO));

    std.debug.print("fuse_read: {s} (size: {}, offset: {})\n", .{ path_slice, size, offset });

    // Get the FileState from the file handle
    const file_state: *FileState = @ptrFromInt(file_info.fh);

    // Calculate the slice to read (equivalent to Haskell's B.take . B.drop logic)
    const content = file_state.content;
    const start_offset = @min(@as(usize, @intCast(@max(offset, 0))), content.len);
    const available_bytes = content.len - start_offset;
    const bytes_to_read = @min(size, available_bytes);

    // Copy the requested data to the buffer
    if (bytes_to_read > 0) {
        const source_slice = content[start_offset .. start_offset + bytes_to_read];
        @memcpy(buf[0..bytes_to_read], source_slice);
    }

    std.debug.print("fuse_read: read {} bytes from offset {}\n", .{ bytes_to_read, start_offset });
    return @intCast(bytes_to_read);
}

fn fuse_release(path: [*c]const u8, fi: ?*fuse.struct_fuse_file_info) callconv(.C) c_int {
    const state = g_app_state orelse return -fuse.EIO;
    const path_slice = cStrToSlice(path);
    const file_info: *FuseFileInfo = @ptrCast(@alignCast(fi orelse return -fuse.EIO));

    std.debug.print("fuse_release: {s}\n", .{path_slice});

    // Clean up the FileState
    if (file_info.fh != 0) {
        const file_state: *FileState = @ptrFromInt(file_info.fh);
        file_state.deinit(state.allocator);
        state.allocator.destroy(file_state);
        file_info.fh = 0;
    }

    std.debug.print("fuse_release: file closed successfully: {s}\n", .{path_slice});
    return 0;
}

const fuse_operations = fuse.fuse_operations_compat25{
    .getattr = fuse_getattr,
    .readdir = fuse_readdir,
    .open = fuse_open,
    .read = fuse_read,
    .release = fuse_release,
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

// Combined query for file content and nested file detection (equivalent to Haskell's myFuseGetFileStat query)
fn queryFileInfo(app_state: *AppState, filename: []const u8) !FileQueryResult {
    var rows = try app_state.conn.rows(
        \\SELECT filecontent, (SELECT 1 FROM files WHERE filename LIKE ? || '/%' LIMIT 1) as has_nested
        \\FROM files
        \\WHERE filename = ?
        \\LIMIT 1
    , .{ filename, filename });
    defer rows.deinit();

    if (rows.next()) |row| {
        const content = row.get([]const u8, 0);
        const has_nested_raw = row.get(?i64, 1);
        const has_nested = has_nested_raw != null;

        // Make a copy since row data is temporary
        const content_copy = try app_state.allocator.dupe(u8, content);

        return FileQueryResult{ .found = FileInfo{
            .content = content_copy,
            .has_nested = has_nested,
        } };
    }

    return .not_found;
}

// Helper function to query file content from database (kept for compatibility)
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

// Determine read/write mode based on app state and open flags (equivalent to Haskell logic)
fn determineReadWriteMode(env_mode: EnvReadMode, open_mode: c_int) ReadWriteMode {
    switch (env_mode) {
        .read_write => {
            switch (open_mode) {
                fuse.O_RDONLY => {
                    std.debug.print("fuse_open: opening file in read-only mode on read-write file system\n", .{});
                    return .read_only;
                },
                fuse.O_WRONLY => {
                    std.debug.print("fuse_open: opening file in write-only mode on read-write file system\n", .{});
                    return .write_only;
                },
                fuse.O_RDWR => {
                    std.debug.print("fuse_open: opening file in read-write mode on read-write file system\n", .{});
                    return .read_write;
                },
                else => {
                    std.debug.print("fuse_open: unknown open mode {}, defaulting to read-only\n", .{open_mode});
                    return .read_only;
                },
            }
        },
        .read_only => {
            switch (open_mode) {
                fuse.O_RDONLY => {
                    std.debug.print("fuse_open: opening file in read-only mode on read-only file system\n", .{});
                    return .read_only;
                },
                fuse.O_WRONLY => {
                    std.debug.print("fuse_open: cannot open file in write-only mode on read-only file system\n", .{});
                    return .read_only;
                },
                fuse.O_RDWR => {
                    std.debug.print("fuse_open: cannot open file in read-write mode on read-only file system\n", .{});
                    return .read_only;
                },
                else => {
                    std.debug.print("fuse_open: unknown open mode {}, defaulting to read-only\n", .{open_mode});
                    return .read_only;
                },
            }
        },
    }
}

// Fill FUSE stat structure (equivalent to Haskell's fileStat function)
fn fillFileStat(stbuf: [*c]fuse.struct_stat, read_mode: EnvReadMode, file_size: usize, entry_type: EntryType) void {
    // Clear the stat buffer first
    @memset(@as([*]u8, @ptrCast(stbuf))[0..@sizeOf(fuse.struct_stat)], 0);

    // Set file type
    switch (entry_type) {
        .regular_file => stbuf.*.st_mode = fuse.S_IFREG,
        .directory => stbuf.*.st_mode = fuse.S_IFDIR,
    }

    // Set permissions based on read/write mode
    switch (read_mode) {
        .read_write => {
            stbuf.*.st_mode |= fuse.S_IRUSR | fuse.S_IWUSR | fuse.S_IRGRP | fuse.S_IWGRP | fuse.S_IROTH;
        },
        .read_only => {
            stbuf.*.st_mode |= fuse.S_IRUSR | fuse.S_IRGRP | fuse.S_IROTH;
        },
    }

    // Set file properties
    stbuf.*.st_nlink = 1;
    stbuf.*.st_size = @intCast(file_size);
    stbuf.*.st_blocks = @intCast((file_size + 511) / 512); // Round up to 512-byte blocks

    // TODO: Set timestamps - field names may vary by system
    // stbuf.*.st_atime = 0;
    // stbuf.*.st_mtime = 0;
    // stbuf.*.st_ctime = 0;
}

test "FuseFileInfoBitfields packing" {
    // Test that our packed struct matches C bitfield layout (little-endian bit order)
    var bitfields: FuseFileInfoBitfields = std.mem.zeroes(FuseFileInfoBitfields);

    // Test individual bits are in the correct positions
    bitfields.direct_io = 1;
    try std.testing.expectEqual(@as(u32, 0x1), @as(u32, @bitCast(bitfields)));

    bitfields = std.mem.zeroes(FuseFileInfoBitfields);
    bitfields.keep_cache = 1;
    try std.testing.expectEqual(@as(u32, 0x2), @as(u32, @bitCast(bitfields)));

    bitfields = std.mem.zeroes(FuseFileInfoBitfields);
    bitfields.flush = 1;
    try std.testing.expectEqual(@as(u32, 0x4), @as(u32, @bitCast(bitfields)));

    bitfields = std.mem.zeroes(FuseFileInfoBitfields);
    bitfields.nonseekable = 1;
    try std.testing.expectEqual(@as(u32, 0x8), @as(u32, @bitCast(bitfields)));

    bitfields = std.mem.zeroes(FuseFileInfoBitfields);
    bitfields.flock_release = 1;
    try std.testing.expectEqual(@as(u32, 0x10), @as(u32, @bitCast(bitfields)));
}
