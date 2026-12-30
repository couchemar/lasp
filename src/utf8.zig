const std = @import("std");

pub const Seq = struct {
    len: u3,
    well_formed: bool,
};

pub const ByteRange = struct { lo: u8, hi: u8 };
pub const ByteSeq = struct { len: u3, r: [4]ByteRange };

/// Writes the UTF-8 encoding of the scalar value `cp` to `out` and returns
/// its length. The caller passes a scalar value (at most 0x10FFFF, not a
/// surrogate); the one encoder that cannot fail.
pub fn encode(cp: u21, out: *[4]u8) u3 {
    std.debug.assert(cp <= 0x10FFFF and !(cp >= 0xD800 and cp <= 0xDFFF));
    if (cp < 0x80) {
        out[0] = @intCast(cp);
        return 1;
    }
    if (cp < 0x800) {
        out[0] = 0xC0 | @as(u8, @intCast(cp >> 6));
        out[1] = 0x80 | @as(u8, @intCast(cp & 0x3F));
        return 2;
    }
    if (cp < 0x10000) {
        out[0] = 0xE0 | @as(u8, @intCast(cp >> 12));
        out[1] = 0x80 | @as(u8, @intCast((cp >> 6) & 0x3F));
        out[2] = 0x80 | @as(u8, @intCast(cp & 0x3F));
        return 3;
    }
    out[0] = 0xF0 | @as(u8, @intCast(cp >> 18));
    out[1] = 0x80 | @as(u8, @intCast((cp >> 12) & 0x3F));
    out[2] = 0x80 | @as(u8, @intCast((cp >> 6) & 0x3F));
    out[3] = 0x80 | @as(u8, @intCast(cp & 0x3F));
    return 4;
}

fn pushSeq(out: *std.ArrayList(ByteSeq), a: std.mem.Allocator, lo: u21, hi: u21) !void {
    var lb: [4]u8 = undefined;
    var hb: [4]u8 = undefined;
    const n = encode(lo, &lb);
    const m = encode(hi, &hb);
    std.debug.assert(n == m);
    var seq: ByteSeq = .{ .len = @intCast(n), .r = @splat(.{ .lo = 0, .hi = 0 }) };
    for (0..n) |k| seq.r[k] = .{ .lo = lb[k], .hi = hb[k] };
    try out.append(a, seq);
}

/// Splits [lo, hi] into byte sequences whose union encodes exactly the
/// scalar values of the range. The surrogate block D800-DFFF is excluded
/// here, not by the caller. Each sequence is a product of byte ranges, so a
/// byte-class program can match it.
pub fn rangeSequences(lo: u21, hi: u21, out: *std.ArrayList(ByteSeq), a: std.mem.Allocator) std.mem.Allocator.Error!void {
    if (lo > hi) return;
    if (lo <= 0xDFFF and hi >= 0xD800) {
        if (lo < 0xD800) try rangeSequences(lo, 0xD7FF, out, a);
        if (hi > 0xDFFF) try rangeSequences(0xE000, hi, out, a);
        return;
    }
    // Same encoded length on both ends.
    for ([_]u21{ 0x7F, 0x7FF, 0xFFFF }) |max| {
        if (lo <= max and max < hi) {
            try rangeSequences(lo, max, out, a);
            try rangeSequences(max + 1, hi, out, a);
            return;
        }
    }
    if (hi < 0x80) return pushSeq(out, a, lo, hi);
    // Split until every continuation byte position is a full or equal range.
    var i: u5 = 1;
    while (i < 4) : (i += 1) {
        const m: u21 = (@as(u21, 1) << (6 * i)) - 1;
        if ((lo & ~m) == (hi & ~m)) continue;
        if ((lo & m) != 0) {
            try rangeSequences(lo, lo | m, out, a);
            try rangeSequences((lo | m) + 1, hi, out, a);
            return;
        }
        if ((hi & m) != m) {
            try rangeSequences(lo, (hi & ~m) - 1, out, a);
            try rangeSequences(hi & ~m, hi, out, a);
            return;
        }
    }
    try pushSeq(out, a, lo, hi);
}

/// The one name rule: the length of the name at the start of `s`. A name is
/// UTF-8 text that ends at the first of its context's syntax characters
/// (`stops`, ASCII: `:` in a sequence element, `{` `}` in a template, the
/// operators in a selector) or at an ill-formed sequence.
pub fn nameLen(s: []const u8, comptime stops: []const u8) usize {
    var i: usize = 0;
    while (i < s.len) {
        if (std.mem.indexOfScalar(u8, stops, s[i]) != null) break;
        const seq = next(s, i);
        if (!seq.well_formed) break;
        i += seq.len;
    }
    return i;
}

/// Offset of the first byte at or above 0x80, or null for an ASCII string.
/// The one ASCII test of the downgrade check.
pub fn firstNonAscii(s: []const u8) ?usize {
    for (s, 0..) |b, i| {
        if (b >= 0x80) return i;
    }
    return null;
}

/// The one ASCII check: a value that is an ASCII vocabulary must pass it.
pub fn requireAscii(s: []const u8) error{NotAscii}!void {
    if (firstNonAscii(s) != null) return error.NotAscii;
}

fn isContinuation(b: u8) bool {
    return b >= 0x80 and b <= 0xBF;
}

fn validSecond(b0: u8, b1: u8) bool {
    return switch (b0) {
        0xC2...0xDF => isContinuation(b1),
        0xE0 => b1 >= 0xA0 and b1 <= 0xBF,
        0xE1...0xEC, 0xEE...0xEF => isContinuation(b1),
        0xED => b1 >= 0x80 and b1 <= 0x9F,
        0xF0 => b1 >= 0x90 and b1 <= 0xBF,
        0xF1...0xF3 => isContinuation(b1),
        0xF4 => b1 >= 0x80 and b1 <= 0x8F,
        else => false,
    };
}

/// Returns the length and validity of the UTF-8 sequence (or maximal ill-formed
/// subsequence, per Unicode Table 3-7) starting at `i`. `i` must be < `s.len`.
pub fn next(s: []const u8, i: usize) Seq {
    const b0 = s[i];
    if (b0 <= 0x7F) return .{ .len = 1, .well_formed = true };

    const expected: u3 = switch (b0) {
        0xC2...0xDF => 2,
        0xE0...0xEF => 3,
        0xF0...0xF4 => 4,
        else => return .{ .len = 1, .well_formed = false }, // 80..BF, C0,C1, F5..FF
    };

    if (i + 1 >= s.len) return .{ .len = 1, .well_formed = false };
    const b1 = s[i + 1];
    if (!validSecond(b0, b1)) return .{ .len = 1, .well_formed = false };
    if (expected == 2) return .{ .len = 2, .well_formed = true };

    if (i + 2 >= s.len) return .{ .len = 2, .well_formed = false };
    const b2 = s[i + 2];
    if (!isContinuation(b2)) return .{ .len = 2, .well_formed = false };
    if (expected == 3) return .{ .len = 3, .well_formed = true };

    if (i + 3 >= s.len) return .{ .len = 3, .well_formed = false };
    const b3 = s[i + 3];
    if (!isContinuation(b3)) return .{ .len = 3, .well_formed = false };
    return .{ .len = 4, .well_formed = true };
}

/// Decodes one code point at `i`. Returns null when ill-formed.
pub fn decode(s: []const u8, i: usize) ?struct { cp: u21, len: u3 } {
    const seq = next(s, i);
    if (!seq.well_formed) return null;
    const cp = std.unicode.utf8Decode(s[i..][0..seq.len]) catch return null;
    return .{ .cp = cp, .len = seq.len };
}
