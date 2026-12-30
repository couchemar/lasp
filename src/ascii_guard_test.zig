//! Guard for the ASCII downgrade: production code outside `utf8.zig` and
//! `output/json_escape.zig` uses an ASCII text test (`std.ascii.` or a
//! comparison with 0x80/0x7F) only where an ASCII vocabulary is documented.
//! A new site fails here: call `utf8.requireAscii` or add the site below with
//! the vocabulary it belongs to.

const std = @import("std");
const testing = std.testing;

const Allowed = struct { path: []const u8, count: usize, vocabulary: []const u8 };

const allowed = [_]Allowed{
    .{ .path = "src/cli/calibrate.zig", .count = 1, .vocabulary = "ASCII whitespace (non-blank lines)" },
    .{ .path = "src/cli/enclosing.zig", .count = 1, .vocabulary = "numerals (the enclosing line)" },
    .{ .path = "src/cli/pipeline.zig", .count = 2, .vocabulary = "ASCII case fold of type" },
    .{ .path = "src/evidence/weights_table.zig", .count = 1, .vocabulary = "TOML bare keys" },
    .{ .path = "src/query/evaluator.zig", .count = 6, .vocabulary = "ASCII case fold of type" },
    .{ .path = "src/regions/evidence.zig", .count = 1, .vocabulary = "ASCII whitespace (evidence bytes)" },
};

const exempt = [_][]const u8{ "src/utf8.zig", "src/output/json_escape.zig" };

const needles = [_][]const u8{ "std.ascii.", "< 0x80", ">= 0x80", "<= 0x7F", "> 0x7F", "<= 0x7f", "> 0x7f" };

fn isTestFile(path: []const u8) bool {
    return std.mem.endsWith(u8, path, "_test.zig") or std.mem.endsWith(u8, path, "_test_helpers.zig") or
        std.mem.eql(u8, path, "src/feature.zig") or std.mem.eql(u8, path, "src/test_support.zig");
}

fn countSites(text: []const u8) usize {
    var n: usize = 0;
    for (needles) |needle| n += std.mem.count(u8, text, needle);
    return n;
}

fn allowedCount(path: []const u8) usize {
    for (allowed) |entry| {
        if (std.mem.eql(u8, entry.path, path)) return entry.count;
    }
    return 0;
}

fn scan(a: std.mem.Allocator, dir_path: []const u8, failures: *usize) !void {
    var dir = try std.Io.Dir.cwd().openDir(testing.io, dir_path, .{ .iterate = true });
    defer dir.close(testing.io);
    var it = dir.iterate();
    while (try it.next(testing.io)) |entry| {
        const path = try std.fmt.allocPrint(a, "{s}/{s}", .{ dir_path, entry.name });
        switch (entry.kind) {
            .directory => try scan(a, path, failures),
            .file => {
                if (!std.mem.endsWith(u8, path, ".zig") or isTestFile(path)) continue;
                var skip = false;
                for (exempt) |e| skip = skip or std.mem.eql(u8, e, path);
                if (skip) continue;
                const file = try std.Io.Dir.cwd().openFile(testing.io, path, .{});
                defer file.close(testing.io);
                var buf: [8192]u8 = undefined;
                var reader = file.reader(testing.io, &buf);
                const text = try reader.interface.allocRemaining(a, .limited(16 * 1024 * 1024));
                const got = countSites(text);
                const want = allowedCount(path);
                if (got != want) {
                    std.debug.print("ASCII text test sites in {s}: {d}, allowed {d}\n", .{ path, got, want });
                    failures.* += 1;
                }
            },
            else => {},
        }
    }
}

test "ascii guard: ASCII text tests appear only at documented ASCII vocabularies" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var failures: usize = 0;
    try scan(arena.allocator(), "src", &failures);
    try testing.expectEqual(@as(usize, 0), failures);
}
