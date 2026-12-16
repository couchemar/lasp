const std = @import("std");

const testing = std.testing;

pub const CapStatus = enum { ok, warn, fail };

/// Reads `NAME=number` assignments (column-0, uppercase name) from
/// `tools/caps.inc` text; any other line is ignored. A missing required
/// name is `error.MissingCap`.
fn parseCaps(_: std.mem.Allocator, text: []const u8) !struct {
    quint_traces_cap: u64,
    alloy_instances_cap: u64,
    warn_percent: u64,
} {
    var quint: ?u64 = null;
    var alloy: ?u64 = null;
    var warn: ?u64 = null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = if (std.mem.endsWith(u8, raw, "\r")) raw[0 .. raw.len - 1] else raw;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const name = line[0..eq];
        if (name.len == 0) continue;
        var upper = true;
        for (name) |c| {
            if (!((c >= 'A' and c <= 'Z') or c == '_')) {
                upper = false;
                break;
            }
        }
        if (!upper) continue;
        const value = std.fmt.parseInt(u64, std.mem.trim(u8, line[eq + 1 ..], " \t"), 10) catch continue;
        if (std.mem.eql(u8, name, "QUINT_TRACES_CAP")) {
            quint = value;
        } else if (std.mem.eql(u8, name, "ALLOY_INSTANCES_CAP")) {
            alloy = value;
        } else if (std.mem.eql(u8, name, "CAP_WARN_PERCENT")) {
            warn = value;
        }
    }
    return .{
        .quint_traces_cap = quint orelse return error.MissingCap,
        .alloy_instances_cap = alloy orelse return error.MissingCap,
        .warn_percent = warn orelse return error.MissingCap,
    };
}

/// The D6 rule: fail above the cap, warn from the warn percent up to
/// the cap, ok below it.
fn capStatus(bytes: u64, cap: u64, warn_percent: u64) CapStatus {
    if (bytes > cap) return .fail;
    if (cap == 0) return .ok;
    if (bytes * 100 >= warn_percent * cap) return .warn;
    return .ok;
}

test "caps: rule at the boundaries" {
    // Below warn, at warn, at cap, above cap (D6).
    try testing.expectEqual(CapStatus.ok, capStatus(50, 100, 80));
    try testing.expectEqual(CapStatus.warn, capStatus(80, 100, 80));
    try testing.expectEqual(CapStatus.warn, capStatus(100, 100, 80));
    try testing.expectEqual(CapStatus.fail, capStatus(101, 100, 80));
}

test "caps: parser reads names and rejects a missing one" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\# comment
        \\QUINT_TRACES_CAP=1048576
        \\ALLOY_INSTANCES_CAP=524288
        \\CAP_WARN_PERCENT=80
        \\
        \\cap_line() {
        \\    local x=1
        \\}
        \\
    ;
    const caps = try parseCaps(a, text);
    try testing.expectEqual(@as(u64, 1048576), caps.quint_traces_cap);
    try testing.expectEqual(@as(u64, 524288), caps.alloy_instances_cap);
    try testing.expectEqual(@as(u64, 80), caps.warn_percent);
    try testing.expectError(error.MissingCap, parseCaps(a, "QUINT_TRACES_CAP=1\n"));
}

fn dirBytes(a: std.mem.Allocator, dir_path: []const u8) !u64 {
    var dir = try std.Io.Dir.cwd().openDir(std.testing.io, dir_path, .{ .iterate = true });
    defer dir.close(std.testing.io);
    var total: u64 = 0;
    var it = dir.iterate();
    while (try it.next(std.testing.io)) |entry| {
        const path = try std.fmt.allocPrint(a, "{s}/{s}", .{ dir_path, entry.name });
        switch (entry.kind) {
            .directory => total += try dirBytes(a, path),
            .file => {
                var f = try std.Io.Dir.cwd().openFile(std.testing.io, path, .{});
                defer f.close(std.testing.io);
                const st = try f.stat(std.testing.io);
                total += @intCast(st.size);
            },
            else => {},
        }
    }
    return total;
}

test "caps: the real artifact directories stay within their caps" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const file = try std.Io.Dir.cwd().openFile(std.testing.io, "tools/caps.inc", .{});
    defer file.close(std.testing.io);
    var buf: [8192]u8 = undefined;
    var reader = file.reader(std.testing.io, &buf);
    const text = try reader.interface.allocRemaining(a, .limited(64 * 1024));
    const caps = try parseCaps(a, text);
    const quint_bytes = try dirBytes(a, "tests/quint/traces");
    const alloy_bytes = try dirBytes(a, "tests/alloy/instances");
    std.debug.print("cap quint_traces bytes={d} cap={d} status={s}\n", .{ quint_bytes, caps.quint_traces_cap, @tagName(capStatus(quint_bytes, caps.quint_traces_cap, caps.warn_percent)) });
    std.debug.print("cap alloy_instances bytes={d} cap={d} status={s}\n", .{ alloy_bytes, caps.alloy_instances_cap, @tagName(capStatus(alloy_bytes, caps.alloy_instances_cap, caps.warn_percent)) });
    try testing.expect(capStatus(quint_bytes, caps.quint_traces_cap, caps.warn_percent) != .fail);
    try testing.expect(capStatus(alloy_bytes, caps.alloy_instances_cap, caps.warn_percent) != .fail);
}
