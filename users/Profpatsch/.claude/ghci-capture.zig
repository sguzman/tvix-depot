const std = @import("std");
const print = std.debug.print;

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    // Parse command line arguments
    const args = try std.process.argsAlloc(allocator);
    const session_name = if (args.len > 1) args[1] else "whatcd-repl";

    // Run tmux capture command
    const tmux_cmd = try std.fmt.allocPrint(allocator, "tmux capture-pane -t {s} -S -500 -p", .{session_name});

    // Execute tmux capture
    var child = std.process.Child.init(&[_][]const u8{ "sh", "-c", tmux_cmd }, allocator);
    child.stdout_behavior = .Pipe;
    child.stderr_behavior = .Pipe;

    try child.spawn();
    
    // Read the output first
    const stdout = child.stdout.?.reader();
    const content = try stdout.readAllAlloc(allocator, 1024 * 1024); // 1MB max
    
    const result = try child.wait();

    if (result != .Exited or result.Exited != 0) {
        std.debug.print("Error: Could not capture from tmux session '{s}'\n", .{session_name});
        
        // Show available sessions
        var list_child = std.process.Child.init(&[_][]const u8{ "tmux", "list-sessions" }, allocator);
        list_child.stdout_behavior = .Inherit;
        list_child.stderr_behavior = .Inherit;
        _ = list_child.spawn() catch {
            std.debug.print("No tmux sessions found\n", .{});
            return;
        };
        _ = try list_child.wait();
        return;
    }

    if (content.len == 0) {
        std.debug.print("Error: No output captured from session '{s}'\n", .{session_name});
        return;
    }

    // Find last occurrence of '\nghci>'
    const needle = "\nghci>";
    const last_prompt_pos = std.mem.lastIndexOf(u8, content, needle);

    if (last_prompt_pos == null) {
        std.debug.print("Warning: No 'ghci>' prompt found. Showing last 500 chars:\n", .{});
        const start = if (content.len > 500) content.len - 500 else 0;
        print("{s}\n", .{content[start..]});
        return;
    }

    // Print everything from the last prompt onwards
    print("{s}", .{content[last_prompt_pos.?..]});
}