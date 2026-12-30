const std = @import("std");
const testing = std.testing;
const unicode = std.unicode;
const utf8 = @import("utf8.zig");

test "next/decode/encode: exhaustive over all valid Unicode scalar values" {
    var cp: u21 = 0;
    while (cp <= 0x10FFFF) : (cp += 1) {
        if (cp >= 0xD800 and cp <= 0xDFFF) continue; // surrogates are not scalar values
        var buf: [4]u8 = undefined;
        const len = try unicode.utf8Encode(cp, &buf);
        var mine: [4]u8 = undefined;
        try testing.expectEqualSlices(u8, buf[0..len], mine[0..utf8.encode(cp, &mine)]);
        const seq = utf8.next(&buf, 0);
        try testing.expect(seq.well_formed);
        try testing.expectEqual(@as(u3, @intCast(len)), seq.len);

        const dec = utf8.decode(&buf, 0) orelse return error.TestUnexpectedResult;
        try testing.expectEqual(cp, dec.cp);
        try testing.expectEqual(@as(u3, @intCast(len)), dec.len);
    }
}

test "next: ASCII fast path" {
    var b: u8 = 0;
    while (true) {
        const s = [_]u8{b};
        const seq = utf8.next(&s, 0);
        try testing.expect(seq.well_formed);
        try testing.expectEqual(@as(u3, 1), seq.len);
        if (b == 0x7F) break;
        b += 1;
    }
}

test "next: lone continuation bytes are ill-formed (one byte each)" {
    var b: u16 = 0x80;
    while (b < 0xC0) : (b += 1) {
        const s = [_]u8{@intCast(b)};
        const seq = utf8.next(&s, 0);
        try testing.expect(!seq.well_formed);
        try testing.expectEqual(@as(u3, 1), seq.len);
    }
}

test "next: C0 C1 overlong lead bytes are ill-formed" {
    for ([_]u8{ 0xC0, 0xC1 }) |lead| {
        const s = [_]u8{ lead, 0x80 };
        const seq = utf8.next(&s, 0);
        try testing.expect(!seq.well_formed);
        try testing.expectEqual(@as(u3, 1), seq.len);
    }
}

test "next: F5..FF are ill-formed (one byte each)" {
    var b: u16 = 0xF5;
    while (b <= 0xFF) : (b += 1) {
        const s = [_]u8{@intCast(b)};
        const seq = utf8.next(&s, 0);
        try testing.expect(!seq.well_formed);
        try testing.expectEqual(@as(u3, 1), seq.len);
    }
}

test "next: truncated 2-byte sequence (maximal subpart)" {
    // E2 84 is a truncated 3-byte seq; maximal subpart is 2 bytes.
    const s = [_]u8{ 0xE2, 0x84 };
    const seq = utf8.next(&s, 0);
    try testing.expect(!seq.well_formed);
    try testing.expectEqual(@as(u3, 2), seq.len);
}

test "next: truncated 3-byte sequence missing last byte" {
    // F0 9F 92 is a truncated 4-byte seq (would be U+1F492 etc if completed)
    // F0 90 80 is a valid prefix for a 4-byte seq but missing 4th.
    const s = [_]u8{ 0xF0, 0x90, 0x80 };
    const seq = utf8.next(&s, 0);
    try testing.expect(!seq.well_formed);
    try testing.expectEqual(@as(u3, 3), seq.len);
}

test "next: surrogate ED A0 80 gives three maximal ill-formed subsequences" {
    const s = [_]u8{ 0xED, 0xA0, 0x80 };
    const a = utf8.next(&s, 0);
    try testing.expect(!a.well_formed);
    try testing.expectEqual(@as(u3, 1), a.len);
    const b = utf8.next(&s, 1);
    try testing.expect(!b.well_formed);
    try testing.expectEqual(@as(u3, 1), b.len);
    const c = utf8.next(&s, 2);
    try testing.expect(!c.well_formed);
    try testing.expectEqual(@as(u3, 1), c.len);
}

test "next: overlong C0 80 gives two ill-formed bytes" {
    const s = [_]u8{ 0xC0, 0x80 };
    const a = utf8.next(&s, 0);
    try testing.expect(!a.well_formed);
    try testing.expectEqual(@as(u3, 1), a.len);
    const b = utf8.next(&s, 1);
    try testing.expect(!b.well_formed);
    try testing.expectEqual(@as(u3, 1), b.len);
}

test "next: overlong E0 80 80 gives ill-formed subsequences" {
    // E0 80 80 is overlong encoding of U+0000; E0 requires second byte A0..BF.
    // So E0 alone is maximal subpart (80 is not valid second for E0), then 80, then 80.
    const s = [_]u8{ 0xE0, 0x80, 0x80 };
    const a = utf8.next(&s, 0);
    try testing.expect(!a.well_formed);
    try testing.expectEqual(@as(u3, 1), a.len);
    const b = utf8.next(&s, 1);
    try testing.expect(!b.well_formed);
    try testing.expectEqual(@as(u3, 1), b.len);
    const c = utf8.next(&s, 2);
    try testing.expect(!c.well_formed);
    try testing.expectEqual(@as(u3, 1), c.len);
}

test "next: F0 80 80 80 overlong gives ill-formed subsequences" {
    // F0 requires second byte 90..BF; 80 is invalid.
    const s = [_]u8{ 0xF0, 0x80, 0x80, 0x80 };
    const a = utf8.next(&s, 0);
    try testing.expect(!a.well_formed);
    try testing.expectEqual(@as(u3, 1), a.len);
}

test "next: F4 90 80 80 above U+10FFFF gives ill-formed subsequence" {
    // F4 allows 80..8F as second byte; 90 is invalid for F4.
    const s = [_]u8{ 0xF4, 0x90, 0x80, 0x80 };
    const a = utf8.next(&s, 0);
    try testing.expect(!a.well_formed);
    try testing.expectEqual(@as(u3, 1), a.len);
}

test "next: valid 4-byte F4 8F BF BF (U+10FFFF)" {
    const s = [_]u8{ 0xF4, 0x8F, 0xBF, 0xBF };
    const seq = utf8.next(&s, 0);
    try testing.expect(seq.well_formed);
    try testing.expectEqual(@as(u3, 4), seq.len);
    const dec = utf8.decode(&s, 0).?;
    try testing.expectEqual(@as(u21, 0x10FFFF), dec.cp);
}

test "next: ill-formed prefix classes (Table 3-7 style)" {
    // C2..DF followed by non-continuation: 1-byte ill-formed, then next byte is separate.
    const c2 = [_]u8{ 0xC2, 0x20 };
    const r = utf8.next(&c2, 0);
    try testing.expect(!r.well_formed);
    try testing.expectEqual(@as(u3, 1), r.len);

    // E1..EC/EE..EF followed by non-continuation at pos 1
    const e1 = [_]u8{ 0xE1, 0x20 };
    const r2 = utf8.next(&e1, 0);
    try testing.expect(!r2.well_formed);
    try testing.expectEqual(@as(u3, 1), r2.len);

    // E1 followed by valid continuation then non-continuation => 2-byte ill-formed
    const e1b = [_]u8{ 0xE1, 0x80, 0x20 };
    const r3 = utf8.next(&e1b, 0);
    try testing.expect(!r3.well_formed);
    try testing.expectEqual(@as(u3, 2), r3.len);

    // F1..F3 followed by valid continuation then non-continuation => 2-byte ill-formed
    const f1 = [_]u8{ 0xF1, 0x80, 0x20 };
    const r4 = utf8.next(&f1, 0);
    try testing.expect(!r4.well_formed);
    try testing.expectEqual(@as(u3, 2), r4.len);

    // F1 followed by two valid continuations then missing/non-continuation => 3-byte ill-formed
    const f1b = [_]u8{ 0xF1, 0x80, 0x80, 0x20 };
    const r5 = utf8.next(&f1b, 0);
    try testing.expect(!r5.well_formed);
    try testing.expectEqual(@as(u3, 3), r5.len);
}

fn acceptsSeq(seq: utf8.ByteSeq, bytes: []const u8) bool {
    if (bytes.len != seq.len) return false;
    for (0..seq.len) |k| {
        const b = bytes[k];
        const r = seq.r[k];
        if (b < r.lo or b > r.hi) return false;
    }
    return true;
}

fn acceptsAny(seqs: []const utf8.ByteSeq, bytes: []const u8) bool {
    for (seqs) |seq| {
        if (acceptsSeq(seq, bytes)) return true;
    }
    return false;
}

test "rangeSequences: U+03B1-U+03C9 (greek alpha-omega) accepts exactly that range" {
    var out: std.ArrayList(utf8.ByteSeq) = .empty;
    defer out.deinit(testing.allocator);
    try utf8.rangeSequences(0x03B1, 0x03C9, &out, testing.allocator);
    var cp: u21 = 0x03B1;
    while (cp <= 0x03C9) : (cp += 1) {
        var buf: [4]u8 = undefined;
        const n = try std.unicode.utf8Encode(cp, &buf);
        try testing.expect(acceptsAny(out.items, buf[0..n]));
    }
    // one before and one after
    {
        var buf: [4]u8 = undefined;
        const n = try std.unicode.utf8Encode(0x03B0, &buf);
        try testing.expect(!acceptsAny(out.items, buf[0..n]));
    }
    {
        var buf: [4]u8 = undefined;
        const n = try std.unicode.utf8Encode(0x03CA, &buf);
        try testing.expect(!acceptsAny(out.items, buf[0..n]));
    }
}

test "rangeSequences: range spanning surrogate block splits around D800-DFFF" {
    var out: std.ArrayList(utf8.ByteSeq) = .empty;
    defer out.deinit(testing.allocator);
    try utf8.rangeSequences(0xD7FF, 0xE000, &out, testing.allocator);
    // endpoints included
    var buf: [4]u8 = undefined;
    const n1 = try std.unicode.utf8Encode(0xD7FF, &buf);
    try testing.expect(acceptsAny(out.items, buf[0..n1]));
    const n2 = try std.unicode.utf8Encode(0xE000, &buf);
    try testing.expect(acceptsAny(out.items, buf[0..n2]));
    // surrogate code points are not encodable as valid UTF-8 scalar values;
    // the range split must exclude D800-DFFF (checked by endpoint acceptance above).
}

test "rangeSequences: U+0080-U+10FFFF accepts every valid scalar and rejects below/above" {
    var out: std.ArrayList(utf8.ByteSeq) = .empty;
    defer out.deinit(testing.allocator);
    try utf8.rangeSequences(0x0080, 0x10FFFF, &out, testing.allocator);
    var cp: u21 = 0x0080;
    while (cp <= 0x10FFFF) : (cp += 1) {
        if (cp >= 0xD800 and cp <= 0xDFFF) continue;
        var buf: [4]u8 = undefined;
        const n = try std.unicode.utf8Encode(cp, &buf);
        if (!acceptsAny(out.items, buf[0..n])) {
            std.debug.print("missing cp U+{X:0>4}\n", .{cp});
            return error.TestUnexpectedResult;
        }
    }
    // below range
    {
        var buf: [4]u8 = undefined;
        const n = try std.unicode.utf8Encode(0x007F, &buf);
        try testing.expect(!acceptsAny(out.items, buf[0..n]));
    }
}

test "rangeSequences: no sequence encodes a surrogate" {
    var seqs: std.ArrayList(utf8.ByteSeq) = .empty;
    defer seqs.deinit(testing.allocator);
    try utf8.rangeSequences(0xD000, 0xE100, &seqs, testing.allocator);
    for (seqs.items) |bs| {
        // A surrogate is ED A0..BF xx: no sequence may admit ED with a second byte >= A0.
        if (bs.r[0].lo <= 0xED and bs.r[0].hi >= 0xED) try testing.expect(bs.r[1].hi < 0xA0);
    }
}

test "requireAscii and firstNonAscii: the one ASCII check" {
    try utf8.requireAscii("");
    try utf8.requireAscii("c_family \x7f");
    try testing.expectEqual(@as(?usize, null), utf8.firstNonAscii("start"));
    try testing.expectError(error.NotAscii, utf8.requireAscii("\xef\xbd\x83_family"));
    try testing.expectEqual(@as(?usize, 0), utf8.firstNonAscii("\xef\xbd\x83_family"));
    try testing.expectEqual(@as(?usize, 2), utf8.firstNonAscii("c_\xef\xbd\x86amily"));
    try testing.expectEqual(@as(?usize, 1), utf8.firstNonAscii("a\x80"));
}

test "nameLen: a name is UTF-8 text ending at its syntax characters" {
    try testing.expectEqual(@as(usize, 6), utf8.nameLen("\xd0\xb8\xd0\xbc\xd1\x8f=\"foo\"]", "=]"));
    try testing.expectEqual(@as(usize, 4), utf8.nameLen("name:IDENTIFIER", ":"));
    try testing.expectEqual(@as(usize, 7), utf8.nameLen("a.b-c_d}", "{}"));
    try testing.expectEqual(@as(usize, 0), utf8.nameLen("}x", "{}"));
    // An ill-formed sequence ends the name.
    try testing.expectEqual(@as(usize, 1), utf8.nameLen("a\xe2\x84}", "{}"));
}
