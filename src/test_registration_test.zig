const std = @import("std");
const support = @import("test_support.zig");

const testing = std.testing;

/// One candidate file under `src/`: `path` relative to `src/` with `/`
/// separators; `has_test` is whether the file contains a column-0
/// `test ` line (read only for `*_test_helpers.zig` files).
pub const TestFile = struct {
    path: []const u8,
    has_test: bool,
};

fn basenameOf(path: []const u8) []const u8 {
    const i = std.mem.lastIndexOfScalar(u8, path, '/') orelse return path;
    return path[i + 1 ..];
}

/// The relative paths that must be registered in `main_text` and are
/// not. A test block starts at a column-0 `test ` line and ends at
/// the next line that is exactly `}`; a path counts when a line in a
/// block contains `@import("<path>")` as a whole quoted string.
fn unregistered(a: std.mem.Allocator, files: []const TestFile, main_text: []const u8) ![]const []const u8 {
    var blocks: std.ArrayList([]const u8) = .empty;
    var in_block = false;
    var block_start: usize = 0;
    var lines = std.mem.splitScalar(u8, main_text, '\n');
    var offset: usize = 0;
    while (lines.next()) |line| {
        defer offset += line.len + 1;
        if (!in_block and std.mem.startsWith(u8, line, "test ")) {
            in_block = true;
            block_start = offset;
        } else if (in_block and std.mem.eql(u8, line, "}")) {
            try blocks.append(a, main_text[block_start..offset]);
            in_block = false;
        }
    }
    var out: std.ArrayList([]const u8) = .empty;
    for (files) |f| {
        if (!mustRegister(f)) continue;
        const needle = try std.fmt.allocPrint(a, "@import(\"{s}\")", .{f.path});
        var registered = false;
        for (blocks.items) |block| {
            if (std.mem.indexOf(u8, block, needle) != null) {
                registered = true;
                break;
            }
        }
        if (!registered) try out.append(a, f.path);
    }
    return out.items;
}

fn mustRegister(f: TestFile) bool {
    const base = basenameOf(f.path);
    if (std.mem.endsWith(u8, base, "_test_helpers.zig")) return f.has_test;
    return std.mem.endsWith(u8, base, "_test.zig");
}

fn fileHasTest(a: std.mem.Allocator, path: []const u8) !bool {
    const file = try std.Io.Dir.cwd().openFile(std.testing.io, path, .{});
    defer file.close(std.testing.io);
    var buf: [8192]u8 = undefined;
    var reader = file.reader(std.testing.io, &buf);
    const bytes = try reader.interface.allocRemaining(a, .limited(1024 * 1024));
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "test ")) return true;
    }
    return false;
}

fn collectInto(a: std.mem.Allocator, out: *std.ArrayList(TestFile), dir_path: []const u8, prefix: []const u8) !void {
    var dir = try std.Io.Dir.cwd().openDir(std.testing.io, dir_path, .{ .iterate = true });
    defer dir.close(std.testing.io);
    var it = dir.iterate();
    while (try it.next(std.testing.io)) |entry| {
        const rel = if (prefix.len == 0) try a.dupe(u8, entry.name) else try std.fmt.allocPrint(a, "{s}/{s}", .{ prefix, entry.name });
        const full = try std.fmt.allocPrint(a, "{s}/{s}", .{ dir_path, entry.name });
        switch (entry.kind) {
            .directory => try collectInto(a, out, full, rel),
            .file => {
                if (std.mem.endsWith(u8, entry.name, "_test.zig")) {
                    try out.append(a, .{ .path = rel, .has_test = true });
                } else if (std.mem.endsWith(u8, entry.name, "_test_helpers.zig")) {
                    try out.append(a, .{ .path = rel, .has_test = try fileHasTest(a, full) });
                }
            },
            else => {},
        }
    }
}

/// Walks `dir_path` recursively collecting every `*_test.zig` file and
/// every `*_test_helpers.zig` file (with its has-test flag).
fn collect(a: std.mem.Allocator, dir_path: []const u8) ![]TestFile {
    var out: std.ArrayList(TestFile) = .empty;
    try collectInto(a, &out, dir_path, "");
    return out.items;
}

fn readWhole(a: std.mem.Allocator, path: []const u8) ![]u8 {
    const file = try std.Io.Dir.cwd().openFile(std.testing.io, path, .{});
    defer file.close(std.testing.io);
    var buf: [8192]u8 = undefined;
    var reader = file.reader(std.testing.io, &buf);
    return reader.interface.allocRemaining(a, .limited(1024 * 1024));
}

const block32 =
    \\const x = @import("top_test.zig");
    \\
    \\test {
    \\    _ = @import("a_test.zig");
    \\    _ = @import("grammar/loader_test.zig");
    \\    _ = @import("h_test_helpers.zig");
    \\}
    \\
;

test "registration guard: literal cases over main text and file list" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // All registered (helper without a test block is not required).
    const all = [_]TestFile{
        .{ .path = "a_test.zig", .has_test = true },
        .{ .path = "grammar/loader_test.zig", .has_test = true },
        .{ .path = "h_test_helpers.zig", .has_test = true },
        .{ .path = "plain_test_helpers.zig", .has_test = false },
    };
    try testing.expectEqual(@as(usize, 0), (try unregistered(a, &all, block32)).len);
    // One missing.
    const missing = [_]TestFile{
        .{ .path = "a_test.zig", .has_test = true },
        .{ .path = "gone_test.zig", .has_test = true },
    };
    const found = try unregistered(a, &missing, block32);
    try testing.expectEqual(@as(usize, 1), found.len);
    try testing.expectEqualStrings("gone_test.zig", found[0]);
    // A top-level import does not count.
    const top = [_]TestFile{.{ .path = "top_test.zig", .has_test = true }};
    const found_top = try unregistered(a, &top, block32);
    try testing.expectEqual(@as(usize, 1), found_top.len);
    try testing.expectEqualStrings("top_test.zig", found_top[0]);
    // Paths are exact: grammar/loader_test.zig registered, a root
    // loader_test.zig is a different file.
    const root_loader = [_]TestFile{.{ .path = "loader_test.zig", .has_test = true }};
    const found_root = try unregistered(a, &root_loader, block32);
    try testing.expectEqual(@as(usize, 1), found_root.len);
    try testing.expectEqualStrings("loader_test.zig", found_root[0]);
    // A helper with a test block must be registered; without, not.
    const helper = [_]TestFile{.{ .path = "plain_test_helpers.zig", .has_test = true }};
    const found_helper = try unregistered(a, &helper, block32);
    try testing.expectEqual(@as(usize, 1), found_helper.len);
    try testing.expectEqualStrings("plain_test_helpers.zig", found_helper[0]);
}

test "registration guard: sandbox tree reports the unregistered file" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var sb = try support.Sandbox.init(a);
    defer sb.deinit();
    const io = std.testing.io;
    try sb.tmp.dir.createDir(io, "src", .default_dir);
    try support.writeFixtureFile(sb.tmp.dir, io, "src/main.zig", "test {\n    _ = @import(\"a_test.zig\");\n}\n");
    try support.writeFixtureFile(sb.tmp.dir, io, "src/a_test.zig", "const std = @import(\"std\");\ntest \"a\" {}\n");
    try support.writeFixtureFile(sb.tmp.dir, io, "src/b_test.zig", "const std = @import(\"std\");\ntest \"b\" {}\n");
    const src_dir = try sb.join("src");
    const files = try collect(a, src_dir);
    const main_text = try readWhole(a, try sb.join("src/main.zig"));
    const found = try unregistered(a, files, main_text);
    try testing.expectEqual(@as(usize, 1), found.len);
    try testing.expectEqualStrings("b_test.zig", found[0]);
}

test "registration guard: the real tree is fully registered" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = try collect(a, "src");
    var test_count: usize = 0;
    var seen_main = false;
    for (files) |f| {
        if (std.mem.endsWith(u8, basenameOf(f.path), "_test.zig")) test_count += 1;
        if (std.mem.eql(u8, f.path, "main_test.zig")) seen_main = true;
    }
    try testing.expect(test_count >= 40);
    try testing.expect(seen_main);
    const main_text = try readWhole(a, "src/main.zig");
    const found = try unregistered(a, files, main_text);
    for (found) |path| {
        std.debug.print("src/{s} is not imported from a test block of src/main.zig; add: _ = @import(\"{s}\");\n", .{ path, path });
    }
    try testing.expectEqual(@as(usize, 0), found.len);
}
