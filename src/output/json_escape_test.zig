const std = @import("std");
const testing = std.testing;
const unicode = std.unicode;
const json_escape = @import("json_escape.zig");

fn escapeAlloc(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(allocator);
    errdefer aw.deinit();
    try json_escape.writeJsonEscaped(&aw.writer, input);
    return aw.toOwnedSlice();
}

test "writeJsonEscaped: ASCII passthrough and JSON escapes unchanged" {
    const out = try escapeAlloc(testing.allocator, "hello \"world\"\\\n\t");
    defer testing.allocator.free(out);
    try testing.expectEqualStrings("hello \\\"world\\\"\\\\\\n\\t", out);
}

test "writeJsonEscaped: well-formed UTF-8 passthrough" {
    const cases = [_][]const u8{
        "café",
        "λ→",
        "ℕ",
        "A → B",
        "\xEF\xBF\xBD", // U+FFFD is a valid UTF-8 sequence and must pass through
    };
    for (cases) |input| {
        const out = try escapeAlloc(testing.allocator, input);
        defer testing.allocator.free(out);
        try testing.expectEqualStrings(input, out);
    }
}

test "writeJsonEscaped: ill-formed bytes are replaced by U+FFFD escape" {
    // Truncated 2-byte sequence (maximal subpart = 2 bytes) => one replacement.
    {
        const input = &[_]u8{ 'a', 0xE2, 0x84, 'b' };
        const out = try escapeAlloc(testing.allocator, input);
        defer testing.allocator.free(out);
        try testing.expectEqualStrings("a\\ufffdb", out);
    }
    // Lone continuation byte.
    {
        const input = &[_]u8{ 'x', 0x80, 'y' };
        const out = try escapeAlloc(testing.allocator, input);
        defer testing.allocator.free(out);
        try testing.expectEqualStrings("x\\ufffdy", out);
    }
    // Surrogate ED A0 80 => three replacements (one per maximal ill-formed subsequence).
    {
        const input = &[_]u8{ '#', ' ', 0xED, 0xA0, 0x80 };
        const out = try escapeAlloc(testing.allocator, input);
        defer testing.allocator.free(out);
        try testing.expectEqualStrings("# \\ufffd\\ufffd\\ufffd", out);
    }
    // Overlong C0 80 => two replacements.
    {
        const input = &[_]u8{ 0xC0, 0x80 };
        const out = try escapeAlloc(testing.allocator, input);
        defer testing.allocator.free(out);
        try testing.expectEqualStrings("\\ufffd\\ufffd", out);
    }
    // F5..FF => one replacement each.
    {
        const input = &[_]u8{ 0xF5, 0x20, 0xFF };
        const out = try escapeAlloc(testing.allocator, input);
        defer testing.allocator.free(out);
        try testing.expectEqualStrings("\\ufffd \\ufffd", out);
    }
}

test "writeJsonEscaped: mixed valid and ill-formed bytes" {
    // "hi " + truncated E2 84 + space + valid λ (CE BB) + "!"
    const input = &[_]u8{ 'h', 'i', ' ', 0xE2, 0x84, ' ', 0xCE, 0xBB, '!' };
    const out = try escapeAlloc(testing.allocator, input);
    defer testing.allocator.free(out);
    try testing.expectEqualStrings("hi \\ufffd λ!", out);
}

test "writeJsonEscaped: output is always valid UTF-8 (property)" {
    var prng = std.Random.DefaultPrng.init(0x5eed1234);
    const random = prng.random();
    var input_buf: [64]u8 = undefined;
    var i: usize = 0;
    while (i < 2000) : (i += 1) {
        const len = random.uintLessThan(usize, input_buf.len + 1);
        for (input_buf[0..len]) |*b| b.* = random.int(u8);
        const input = input_buf[0..len];
        const out = try escapeAlloc(testing.allocator, input);
        defer testing.allocator.free(out);
        try testing.expect(unicode.utf8ValidateSlice(out));
    }
}

test "writeJsonEscaped: well-formed bytes are preserved (property)" {
    // For random well-formed UTF-8 inputs, output equals input (no escapes needed
    // beyond ASCII JSON escapes, which we avoid by restricting to non-control
    // non-quote non-backslash code points).
    var prng = std.Random.DefaultPrng.init(0xa11ce55);
    const random = prng.random();
    var input_buf: [128]u8 = undefined;
    var i: usize = 0;
    while (i < 1000) : (i += 1) {
        var len: usize = 0;
        const n = random.uintLessThan(usize, 20);
        cp_loop: for (0..n) |_| {
            const cp = randomCp(random);
            var enc: [4]u8 = undefined;
            const elen = unicode.utf8Encode(cp, &enc) catch continue :cp_loop;
            if (len + elen > input_buf.len) break;
            @memcpy(input_buf[len..][0..elen], enc[0..elen]);
            len += elen;
        }
        const input = input_buf[0..len];
        try testing.expect(unicode.utf8ValidateSlice(input));
        const out = try escapeAlloc(testing.allocator, input);
        defer testing.allocator.free(out);
        try testing.expectEqualStrings(input, out);
    }
}

fn randomCp(random: std.Random) u21 {
    // Pick code points that do not need JSON escaping and are valid scalars.
    // Avoid control chars, DEL, quote, backslash.
    while (true) {
        const v = random.uintLessThan(u21, 0x110000);
        if (v >= 0xD800 and v <= 0xDFFF) continue;
        if (v < 0x20) continue;
        if (v == '"') continue;
        if (v == '\\') continue;
        if (v == 0x7F) continue; // DEL passes through but keep simple
        return v;
    }
}
