//! Test-side builders and views for `token_parts.CodePointSet`.

const std = @import("std");
const tp = @import("token_parts.zig");

/// The set of the ASCII members of `cc` (bytes at or above 0x80 are not text and are ignored).
pub fn ofClass(a: std.mem.Allocator, cc: tp.CharClass) !tp.CodePointSet {
    var ranges: std.ArrayList(tp.CpRange) = .empty;
    var cp: u21 = 0;
    while (cp < 0x80) : (cp += 1) {
        if (!cc.contains(@intCast(cp))) continue;
        if (ranges.items.len > 0 and ranges.items[ranges.items.len - 1].hi + 1 == cp) {
            ranges.items[ranges.items.len - 1].hi = cp;
        } else {
            try ranges.append(a, .{ .lo = cp, .hi = cp });
        }
    }
    return .{ .ranges = try ranges.toOwnedSlice(a) };
}

/// The byte class whose members are the bytes of `bytes`.
pub fn classOf(bytes: []const u8) tp.CharClass {
    var cc: tp.CharClass = .{};
    for (bytes) |b| cc.set(b);
    return cc;
}

/// The set whose members are the ASCII bytes of `bytes`.
pub fn ofBytes(a: std.mem.Allocator, bytes: []const u8) !tp.CodePointSet {
    return ofClass(a, classOf(bytes));
}

/// The ASCII members of `set` as a byte class (a view for assertions).
pub fn asciiView(set: tp.CodePointSet) tp.CharClass {
    var cc: tp.CharClass = .{};
    var cp: u8 = 0;
    while (cp < 0x80) : (cp += 1) {
        if (set.contains(cp)) cc.set(cp);
    }
    return cc;
}
