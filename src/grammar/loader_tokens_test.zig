const std = @import("std");
const testing = std.testing;
const grammar_model = @import("grammar_model.zig");
const grammar_types = @import("types.zig");
const minish = @import("minish");
const presetComments = @import("preset_comments_test_helpers.zig").presetComments;
const print_helpers = @import("grammar_print_test_helpers.zig");
const set_helpers = @import("token_parts_test_helpers.zig");
const token_parts = @import("token_parts.zig");
const token_vocab = @import("token_vocab.zig");
const gen = minish.gen;
const helpers = @import("loader_test_helpers.zig");
const Grammar = grammar_model.Grammar;
const parseGrammar = helpers.parseGrammar;
const matcherTag = helpers.matcherTag;
const expectGrammarError = helpers.expectGrammarError;

/// A compiled spec and its ASCII members as a byte class (a test view; the
/// code-point set itself is `set`).
const CompiledSet = struct {
    set: token_parts.CodePointSet,
    ascii: token_parts.CharClass,
    ranges: []const token_parts.CpRange,

    fn contains(self: CompiledSet, cp: u21) bool {
        return self.set.contains(cp);
    }
};

/// The ranges live as long as the test process (a few bytes per call), so a
/// test that passes `testing.allocator` has nothing to free.
fn compileCharSet(_: std.mem.Allocator, spec: []const u8) !CompiledSet {
    const set = try token_parts.compileCharSet(std.heap.page_allocator, spec);
    return .{ .set = set, .ascii = set_helpers.asciiView(set), .ranges = set.ranges };
}

test "char-set compiler: literals, ranges, mixed" {
    {
        const cc = (try compileCharSet(testing.allocator, "abc")).ascii;
        try testing.expect(cc.contains('a'));
        try testing.expect(cc.contains('b'));
        try testing.expect(cc.contains('c'));
        try testing.expect(!cc.contains('d'));
    }
    {
        const cc = (try compileCharSet(testing.allocator, "a-z")).ascii;
        try testing.expect(cc.contains('a'));
        try testing.expect(cc.contains('m'));
        try testing.expect(cc.contains('z'));
        try testing.expect(!cc.contains('A'));
        try testing.expect(!cc.contains('{'));
    }
    {
        const cc = (try compileCharSet(testing.allocator, "a-zA-Z0-9_")).ascii;
        try testing.expect(cc.contains('q'));
        try testing.expect(cc.contains('Q'));
        try testing.expect(cc.contains('7'));
        try testing.expect(cc.contains('_'));
        try testing.expect(!cc.contains('-'));
        try testing.expect(!cc.contains(' '));
    }
    {
        const cc = (try compileCharSet(testing.allocator, "-a")).ascii;
        try testing.expect(cc.contains('-'));
        try testing.expect(cc.contains('a'));
    }
}

test "char-set compiler: inverted range rejected" {
    try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, "z-a"));
    try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, "9-0"));
}

// --- charset-escape-and-nonascii-ranges: bug condition exploration (Property 1) ---
// These encode the FIXED behavior and MUST FAIL on unfixed code.

test "char-set exploration E1: escaped dash before a non-ASCII literal does not swallow punctuation" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cs = try compileCharSet(arena.allocator(), "a-zA-Z0-9_\\-" ++ "\xD0\x80");
    try testing.expect(!cs.contains('}'));
    try testing.expect(cs.contains('-') and cs.contains('z') and cs.contains(0x0400));
    try testing.expectEqual(@as(u21, 0x0400), cs.ranges[cs.ranges.len - 1].lo);
}

test "char-set exploration E2: escaped dash is a lone '-' and '\\' is not a member" {
    const cc = (try compileCharSet(testing.allocator, "a-z\\-")).ascii;
    try testing.expect(cc.contains('-'));
    try testing.expect(!cc.contains('\\'));
}

test "char-set exploration E3: non-ASCII range is accepted as a code-point range" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cs = try compileCharSet(arena.allocator(), "Ѐ-ӿ");
    try testing.expect(cs.ranges.len == 1);
    try testing.expectEqual(@as(u21, 0x0400), cs.ranges[0].lo);
    try testing.expectEqual(@as(u21, 0x04FF), cs.ranges[0].hi);
}

test "char-set exploration E4: mixed ASCII/non-ASCII range endpoint is accepted" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cs = try compileCharSet(arena.allocator(), "a-é");
    // One range from 'a' to U+00E9: every code point between is a member.
    try testing.expect(cs.contains('a') and cs.contains('z') and cs.contains(0x80) and cs.contains(0xE9));
    try testing.expect(!cs.contains('A') and !cs.contains(0xEA));
    try testing.expect(cs.ranges.len == 1);
    try testing.expectEqual(@as(u21, 'a'), cs.ranges[0].lo);
    try testing.expectEqual(@as(u21, 0x00E9), cs.ranges[0].hi);
}

test "char-set exploration E5: malformed escapes are rejected" {
    try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, "a\\x"));
    try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, "abc\\"));
}

// --- charset-escape-and-nonascii-ranges: preservation (Property 2) ---
// These pin the behavior of escape-free ASCII specs (and non-ASCII single
// literals) on the pre-fix code and MUST PASS before and after the fix.

test "char-set preservation U1: common ASCII specs compile to expected bitsets" {
    const cc = (try compileCharSet(testing.allocator, "a-zA-Z0-9_")).ascii;
    var count: usize = 0;
    for (cc.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        const expected = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_';
        try testing.expectEqual(expected, b);
        if (b) count += 1;
    }
    try testing.expectEqual(@as(usize, 63), count);

    const au = (try compileCharSet(testing.allocator, "A-Z_")).ascii;
    for (au.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        try testing.expectEqual((c >= 'A' and c <= 'Z') or c == '_', b);
    }
    const dg = (try compileCharSet(testing.allocator, "0-9")).ascii;
    for (dg.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        try testing.expectEqual(c >= '0' and c <= '9', b);
    }
    const pr = (try compileCharSet(testing.allocator, "!-~")).ascii;
    for (pr.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        try testing.expectEqual(c >= 0x21 and c <= 0x7E, b);
    }
}

test "char-set preservation U2: inverted ranges and empty spec" {
    try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, "z-a"));
    try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, "9-0"));
    // An empty `start` is rejected by the caller (parseTokensSection), not by compileCharSet.
    try expectGrammarError(
        "[tokens]\nid = { one_of = \"\" }\n[[patterns]]\ntype = \"x\"\nsequence = [\"id\"]\n",
        error.EmptyCharSet,
    );
}

test "char-set preservation U7: leading and trailing '-' are literal" {
    for ([_][]const u8{ "-a", "a-" }) |spec| {
        const cc = (try compileCharSet(testing.allocator, spec)).ascii;
        try testing.expect(cc.contains('-'));
        try testing.expect(cc.contains('a'));
        var count: usize = 0;
        for (cc.bits) |b| {
            if (b) count += 1;
        }
        try testing.expectEqual(@as(usize, 2), count);
    }
}

test "char-set preservation U8: non-ASCII single literals are code-point members" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cs = try compileCharSet(arena.allocator(), "a-zé");
    try testing.expect(cs.contains(0xE9) and !cs.contains(0xC3) and !cs.contains(0xA9));
    try testing.expectEqual(@as(usize, 2), cs.ranges.len);
    try testing.expectEqual(@as(u21, 0x00E9), cs.ranges[1].lo);
    try testing.expectEqual(@as(u21, 0x00E9), cs.ranges[1].hi);
    for (cs.ascii.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        try testing.expectEqual(c >= 'a' and c <= 'z', b);
    }
}

/// Preservation items for the model-based properties below: `text` is the
/// escape-free spec fragment, `bytes` its single-byte literal members, and
/// `lo..hi` its ASCII range members (`lo > hi` means none).
const PreserveItem = struct { text: []const u8, bytes: []const u8 = "", lo: u8 = 1, hi: u8 = 0 };

fn expectPreserveModel(items: []const PreserveItem) !void {
    var buf: [128]u8 = undefined;
    var n: usize = 0;
    for (items) |it| {
        @memcpy(buf[n .. n + it.text.len], it.text);
        n += it.text.len;
    }
    const cc = (try compileCharSet(testing.allocator, buf[0..n])).ascii;
    for (cc.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        var expected = false;
        for (items) |it| {
            if ((c >= it.lo and c <= it.hi) or std.mem.indexOfScalar(u8, it.bytes, c) != null) expected = true;
        }
        try testing.expectEqual(expected, b);
    }
}

test "property: P-preserve-ASCII escape-free ASCII specs match the item model" {
    // Single-literal and range items; ranges are always followed by a non-'-' item
    // boundary so no accidental '-' adjacency arises. A literal '-' is covered by U7.
    const table = [_]PreserveItem{
        .{ .text = "a", .bytes = "a" },
        .{ .text = "Z", .bytes = "Z" },
        .{ .text = "_", .bytes = "_" },
        .{ .text = "?", .bytes = "?" },
        .{ .text = "}", .bytes = "}" },
        .{ .text = " ", .bytes = " " },
        .{ .text = "a-z", .lo = 'a', .hi = 'z' },
        .{ .text = "A-Z", .lo = 'A', .hi = 'Z' },
        .{ .text = "0-9", .lo = '0', .hi = '9' },
        .{ .text = "!-~", .lo = 0x21, .hi = 0x7E },
        .{ .text = "0-?", .lo = '0', .hi = '?' },
    };
    const idx_gen = comptime gen.list(u8, gen.intRange(u8, 0, table.len - 1), 0, 12);
    try minish.check(testing.allocator, idx_gen, struct {
        fn prop(idxs: []const u8) !void {
            var items: [12]PreserveItem = undefined;
            for (idxs, 0..) |ix, k| items[k] = table[ix];
            try expectPreserveModel(items[0..idxs.len]);
        }
    }.prop, .{});
}

test "property: P-preserve-nonascii-literals non-ASCII code-point literals become ranges" {
    const table = [_][]const u8{ "é", "Ж", "λ", "ℤ" };
    for (table) |lit| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const cs = try compileCharSet(arena.allocator(), lit);
        try testing.expectEqual(@as(usize, 1), cs.ranges.len);
        try testing.expectEqual(cs.ranges[0].lo, cs.ranges[0].hi);
    }
}

/// What a compiled char set is expected to contain, checked one byte at a time.
const ExpectedCharSet = union(enum) {
    members: []const u8,
    range: struct { lo: u8, hi: u8 },

    fn holds(self: ExpectedCharSet, c: u8) bool {
        return switch (self) {
            .members => |m| std.mem.indexOfScalar(u8, m, c) != null,
            .range => |r| c >= r.lo and c <= r.hi,
        };
    }
};

/// Asserts the compiled set contains exactly the bytes `expected` holds.
fn expectCharSet(spec: []const u8, expected: ExpectedCharSet) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cs = try compileCharSet(arena.allocator(), spec);
    for (cs.ascii.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        try testing.expectEqual(expected.holds(c), b);
    }
    // An ASCII spec holds no code point above 0x7F.
    try testing.expect(cs.ranges[cs.ranges.len - 1].hi < 0x80);
}

/// Asserts the compiled set holds exactly `members` and no other byte.
fn expectExactSet(spec: []const u8, members: []const u8) !void {
    try expectCharSet(spec, .{ .members = members });
}

/// Asserts the compiled set is exactly the inclusive byte range `lo..hi`.
fn expectExactRange(spec: []const u8, lo: u8, hi: u8) !void {
    try expectCharSet(spec, .{ .range = .{ .lo = lo, .hi = hi } });
}

test "char-set U3: escaped '-' is a lone literal" {
    try expectExactSet("\\-", "-");
    try expectExactSet("a\\-z", "a-z");
    const cc = (try compileCharSet(testing.allocator, "a\\-z")).ascii;
    try testing.expect(!cc.contains('b'));
    try testing.expect(!cc.contains('y'));
}

test "char-set U4: escaped backslash and escaped range endpoints" {
    try expectExactSet("\\\\", "\\");
    try expectExactRange("\\\\-a", 0x5C, 0x61);
    try expectExactRange("\\--z", '-', 'z');
}

test "char-set U5: malformed escapes are rejected" {
    for ([_][]const u8{ "\\", "abc\\", "\\x", "\\a-z", "a-\\x", "a-\\" }) |spec| {
        try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, spec));
    }
}

test "char-set U6: descending non-ASCII range endpoints are rejected" {
    for ([_][]const u8{ "é-z", "é-a", "ω-α" }) |spec| {
        try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, spec));
    }
}

test "char-set U7 additions: escaped and doubled '-'" {
    try expectExactSet("\\-a", "-a");
    try expectExactSet("a\\-", "a-");
    try expectExactRange("--a", '-', 'a');
}

test "char-set U8 addition: non-ASCII literal followed by trailing '-'" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const cs = try compileCharSet(arena.allocator(), "é-");
    try testing.expect(cs.contains('-') and cs.contains(0xE9) and !cs.contains(0xC3));
    try testing.expectEqual(@as(usize, 2), cs.ranges.len);
}

test "char-set U9: '-?' is an ordinary range" {
    try expectExactRange("!-?", 0x21, 0x3F);
    const cc = (try compileCharSet(testing.allocator, "0-?")).ascii;
    for (cc.bits, 0..) |b, i| {
        const c: u8 = @intCast(i);
        try testing.expectEqual(c >= '0' and c <= '?', b);
    }
    for ("0123456789:;<=>?") |c| try testing.expect(cc.contains(c));
}

test "char-set U10: 'x-?' is inverted; 'x\\-?' spells three literals" {
    try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, "x-?"));
    try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, "a-?"));
    try expectExactSet("x\\-?", "x-?");
}

const charset_grammar_prefix = "[[patterns]]\ntype = \"t\"\nsequence = [\"ident\"]\n\n[tokens]\n";

test "char-set U11: loader accepts an escaped '-' and rejects a malformed escape" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ok = try parseGrammar(
        charset_grammar_prefix ++
            "ident = { match = [{ one_of = \"a-zA-Z_\" }, { zero_or_more = \"a-zA-Z0-9_\\\\-\" }] }\n",
        arena.allocator(),
    );
    const run = token_parts.runShape(&ok.tokens.kinds[0].node).?;
    try testing.expect(run.cont.contains('-'));
    try testing.expect(!run.cont.contains('\\'));
    try testing.expect(!run.cont.contains('}'));

    try expectGrammarError(
        charset_grammar_prefix ++ "ident = { one_of = \"\\\\x\" }\n",
        error.InvalidCharSet,
    );
}

test "char-set U13: start and continue both reject a malformed escape" {
    try expectGrammarError(
        charset_grammar_prefix ++ "ident = { one_of = \"\\\\x\" }\n",
        error.InvalidCharSet,
    );
    try expectGrammarError(
        charset_grammar_prefix ++ "ident = { match = [{ one_of = \"a-z\" }, { zero_or_more = \"\\\\x\" }] }\n",
        error.InvalidCharSet,
    );
}

// --- charset-escape-and-nonascii-ranges: properties against an independent item model ---

const ModelItem = struct { lo: u8, hi: u8, is_range: bool };

const max_model_items = 8;

/// Decodes random bytes (3 per item) into well-formed items: literal bytes
/// 0x01..0x7F, or ASCII ranges with lo <= hi.
fn decodeModelItems(bytes: []const u8, out: *[max_model_items]ModelItem) usize {
    var n: usize = 0;
    var k: usize = 0;
    while (k + 2 < bytes.len and n < max_model_items) : (k += 3) {
        const lo: u8 = bytes[k + 1] % 0x7F + 1; // 0x01..0x7F
        if (bytes[k] % 2 == 0) {
            out[n] = .{ .lo = lo, .hi = lo, .is_range = false };
        } else {
            const span: u16 = 0x7F - @as(u16, lo) + 1;
            const hi: u8 = @intCast(@as(u16, lo) + bytes[k + 2] % span);
            out[n] = .{ .lo = lo, .hi = hi, .is_range = true };
        }
        n += 1;
    }
    return n;
}

fn appendEscaped(buf: []u8, n: *usize, c: u8) void {
    if (c == '-' or c == '\\') {
        buf[n.*] = '\\';
        n.* += 1;
    }
    buf[n.*] = c;
    n.* += 1;
}

/// Renders items to a spec: a literal '-' or '\\' is escaped, as are range endpoints.
fn renderModelItems(items: []const ModelItem, buf: []u8) []const u8 {
    var n: usize = 0;
    for (items) |it| {
        appendEscaped(buf, &n, it.lo);
        if (it.is_range) {
            buf[n] = '-';
            n += 1;
            appendEscaped(buf, &n, it.hi);
        }
    }
    return buf[0..n];
}

fn inModel(items: []const ModelItem, c: u8) bool {
    for (items) |it| {
        if (c >= it.lo and c <= it.hi) return true;
    }
    return false;
}

const model_gen = gen.list(u8, gen.intRange(u8, 0, 255), 0, max_model_items * 3);

test "property: P-truth compileCharSet equals the bitset computed from the items" {
    try minish.check(testing.allocator, comptime model_gen, struct {
        fn prop(bytes: []const u8) !void {
            var items: [max_model_items]ModelItem = undefined;
            const n = decodeModelItems(bytes, &items);
            var buf: [max_model_items * 6]u8 = undefined;
            const spec = renderModelItems(items[0..n], &buf);
            const cc = (try compileCharSet(testing.allocator, spec)).ascii;
            for (cc.bits, 0..) |b, i| {
                try testing.expectEqual(inModel(items[0..n], @intCast(i)), b);
            }
        }
    }.prop, .{});
}

test "property: P-no-leak no byte outside the declared items is in the set" {
    try minish.check(testing.allocator, comptime model_gen, struct {
        fn prop(bytes: []const u8) !void {
            var items: [max_model_items]ModelItem = undefined;
            const n = decodeModelItems(bytes, &items);
            var buf: [max_model_items * 6]u8 = undefined;
            const spec = renderModelItems(items[0..n], &buf);
            const cc = (try compileCharSet(testing.allocator, spec)).ascii;
            for (cc.bits, 0..) |b, i| {
                if (b) try testing.expect(inModel(items[0..n], @intCast(i)));
            }
        }
    }.prop, .{});
}

test "property: P-nonascii-reject a range with an ill-formed UTF-8 endpoint is rejected" {
    // Non-ASCII code points are accepted; ill-formed UTF-8 bytes are not.
    const tails = [_][]const u8{ "é-z", "\xFF-\xFF", "a-\x80", "\x80-a" };
    const g = comptime gen.tuple2(
        []const u8,
        u8,
        gen.list(u8, gen.intRange(u8, 0, 255), 0, max_model_items * 3),
        gen.intRange(u8, 0, tails.len - 1),
    );
    try minish.check(testing.allocator, g, struct {
        fn prop(arg: struct { []const u8, u8 }) !void {
            var items: [max_model_items]ModelItem = undefined;
            const n = decodeModelItems(arg[0], &items);
            var buf: [max_model_items * 6 + 8]u8 = undefined;
            const head = renderModelItems(items[0..n], &buf);
            const tail = tails[arg[1]];
            @memcpy(buf[head.len .. head.len + tail.len], tail);
            try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, buf[0 .. head.len + tail.len]));
        }
    }.prop, .{});
}

test "property: P-escape-reject a trailing '\\' or '\\' before another byte is rejected" {
    const g = comptime gen.tuple2(
        []const u8,
        u8,
        gen.list(u8, gen.intRange(u8, 0, 255), 0, max_model_items * 3),
        gen.intRange(u8, 0, 255),
    );
    try minish.check(testing.allocator, g, struct {
        fn prop(arg: struct { []const u8, u8 }) !void {
            var items: [max_model_items]ModelItem = undefined;
            const n = decodeModelItems(arg[0], &items);
            var buf: [max_model_items * 6 + 2]u8 = undefined;
            const head = renderModelItems(items[0..n], &buf);
            // arg[1] % 129 == 128 selects the trailing-lone-'\\' case; anything else
            // picks a byte that is neither '-' nor '\\'.
            const sel = arg[1] % 129;
            var len = head.len;
            buf[len] = '\\';
            len += 1;
            if (sel != 128) {
                var c: u8 = sel;
                if (c == '-' or c == '\\') c = 'x';
                buf[len] = c;
                len += 1;
            }
            try testing.expectError(error.InvalidCharSet, compileCharSet(testing.allocator, buf[0..len]));
        }
    }.prop, .{});
}

test "parseGrammar: [tokens] custom kinds parse into vocabulary" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["ident", "$v:ident", "->", "quoted"]
        \\
        \\[tokens]
        \\ident = { match = [{ one_of = "a-zA-Z_" }, { zero_or_more = "a-zA-Z0-9_" }] }
        \\number = { match = [{ one_of = "0-9" }, { zero_or_more = "0-9" }] }
        \\quoted = { match = [{ text = "'" }, { until = "'" }] }
        \\arrow = { choice = [{ text = "->" }, { text = "=>" }] }
    ;
    const grammar = try parseGrammar(source, alloc);
    const vocab = grammar.tokens;
    try testing.expectEqual(@as(usize, 4), vocab.kinds.len);

    // Declaration order preserved as priority.
    try testing.expectEqualStrings("ident", vocab.kinds[0].name);
    try testing.expectEqualStrings("number", vocab.kinds[1].name);
    try testing.expectEqualStrings("quoted", vocab.kinds[2].name);
    try testing.expectEqualStrings("arrow", vocab.kinds[3].name);

    const run0 = token_parts.runShape(&vocab.kinds[0].node).?;
    try testing.expect(run0.start.contains('A'));
    try testing.expect(run0.start.contains('_'));
    try testing.expect(run0.cont.contains('9'));
    const run1 = token_parts.runShape(&vocab.kinds[1].node).?;
    try testing.expect(run1.start.contains('5'));
    try testing.expect(!run1.cont.contains('.'));
    try testing.expect(vocab.kinds[2].class == .identifier); // custom delimited kinds derive identifier
    try testing.expectEqual(@as(usize, 2), vocab.kinds[3].part.choice.len);

    // Sequence matchers: bare custom kind references resolve to .id.
    const seq = grammar.patterns[0].sequence;
    try testing.expectEqual(@as(usize, 4), seq.len);
    try testing.expect(seq[0].matcher.kind == .id and seq[0].matcher.kind.id == 0);
    try testing.expect(seq[1].matcher.kind == .id and seq[1].matcher.kind.id == 0);
    try testing.expect(seq[1].matcher.capture != null);
    try testing.expect(seq[3].matcher.kind == .id and seq[3].matcher.kind.id == 2);
}

test "parseGrammar: [tokens] validation errors" {
    // Duplicate kind names cannot be expressed in TOML (the parser rejects duplicate
    // keys as InvalidToml before the loader sees them); the DuplicateKindName guard
    // remains as defense-in-depth for non-TOML frontends.

    // Empty kind name.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\"" = { one_of = "a-z" }
    , error.EmptyKindName);

    // Zero recognizers on a kind.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { }
    , error.AmbiguousPart);

    // Multiple recognizers on a kind.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { char_class_run = { start = "a-z" }, literal_set = ["x"] }
    , error.RemovedRecognizer);

    // Empty char-class start set.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { one_of = "" }
    , error.EmptyCharSet);

    // Inverted char-class range.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { one_of = "z-a" }
    , error.InvalidCharSet);

    // Empty span open/close.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { match = [{ text = "" }, { until = "'" }] }
    , error.EmptyText);

    // Until escape must be exactly one character (one code point).
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { until = { close = "'", escape = "" } }
    , error.InvalidUntilEscape);
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { until = { close = "'", escape = "ab" } }
    , error.InvalidUntilEscape);

    // Empty char set.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { one_of = "" }
    , error.EmptyCharSet);
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { one_of = "z-a" }
    , error.InvalidCharSet);
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { one_of = "\\x" }
    , error.InvalidCharSet);
    // Empty literal set / member.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { choice = [] }
    , error.EmptyMatchList);
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[tokens]
        \\a = { choice = [{ text = "" }] }
    , error.EmptyText);
}

test "parseGrammar: [tokens] absent yields the Preset vocabulary" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const input = try print_helpers.inputFromSource("[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\n", arena.allocator());
    try testing.expect(input.grammar.tokens.kinds.len != 0);
    try testing.expectEqual(@as(usize, 0), input.declared.kinds.len);
}

test "formatGrammar: [tokens] round-trips to an equivalent vocabulary" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["ident", "number", "$s:quoted", "arrow"]
        \\
        \\[tokens]
        \\ident = { match = [{ one_of = "a-zA-Z_" }, { zero_or_more = "a-zA-Z0-9_" }] }
        \\number = { match = [{ one_of = "0-9" }, { zero_or_more = "0-9." }] }
        \\quoted = { match = [{ text = "'" }, { until = { close = "'", escape = "\\" } }] }
        \\arrow = { choice = [{ text = "->" }, { text = "=>" }] }
    ;
    const grammar = try parseGrammar(source, alloc);
    const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, alloc), alloc);
    const re = try parseGrammar(formatted, alloc);

    const v1 = grammar.tokens;
    const v2 = re.tokens;
    try testing.expectEqual(v1.kinds.len, v2.kinds.len);
    for (v1.kinds, v2.kinds) |a, b| {
        try testing.expectEqualStrings(a.name, b.name);
        try testing.expectEqual(a.class, b.class);
    }
    try testing.expectEqualStrings(formatted, try print_helpers.formatGrammar(try print_helpers.inputFromSource(formatted, alloc), alloc));

    // Matchers survive with identical kind ids.
    try testing.expectEqual(grammar.patterns[0].sequence.len, re.patterns[0].sequence.len);
    for (grammar.patterns[0].sequence, re.patterns[0].sequence) |a, b| {
        try testing.expectEqual(@as(u8, matcherTag(a.matcher)), @as(u8, matcherTag(b.matcher)));
        if (a.matcher.kind == .id) {
            try testing.expect(b.matcher.kind == .id and b.matcher.kind.id == a.matcher.kind.id);
        }
    }
}

test "formatGrammar: default-profile grammar emits no [tokens]" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource("[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\n", alloc), alloc);
    try testing.expect(std.mem.indexOf(u8, formatted, "[tokens]") == null);
}

// Feature: configurable-token-kinds, Property 6: Custom-kind matching and capture
test "property: custom kind bare reference resolves to kind id" {
    const word_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });

    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            if (std.mem.eql(u8, word, "identifier") or std.mem.eql(u8, word, "number") or std.mem.eql(u8, word, "string")) return;
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"{s}\"]\n\n[tokens]\n{s} = {{ match = [{{ one_of = \"a-z\" }}, {{ zero_or_more = \"a-z\" }}] }}\n", .{ word, word });
            const grammar = try parseGrammar(source, alloc);
            const elem = grammar.patterns[0].sequence[0];
            try testing.expect(elem.matcher.kind == .id);
            try testing.expectEqual(@as(usize, 0), elem.matcher.kind.id);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-token-kinds, Property 7: Unknown-kind reference rejected
test "property: unknown custom kind reference rejected" {
    const word_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });

    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            if (std.mem.eql(u8, word, "IDENTIFIER") or std.mem.eql(u8, word, "NUMBER") or std.mem.eql(u8, word, "STRING")) return;
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"$f:{s}\"]\n\n[tokens]\nother = {{ match = [{{ one_of = \"a-z\" }}, {{ zero_or_more = \"a-z\" }}] }}\n", .{word});
            const result = parseGrammar(source, alloc);
            if (!std.mem.eql(u8, word, "other")) {
                try testing.expectError(error.InvalidKindName, result);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-token-kinds, Property 9: [tokens] validation rejects malformed declarations
test "property: [tokens] validation rejects malformed declarations" {
    const bad_sources = [_][]const u8{
        "[tokens]\na = { char_class_run = { start = \"\" } }\n",
        "[tokens]\na = { char_class_run = { start = \"z-a\" } }\n",
        "[tokens]\na = { char_class_run = { start = \"a-z\" }, literal_set = [\"x\"] }\n",
        "[tokens]\na = { delimited_span = { open = \"\", close = \"'\" } }\n",
        "[tokens]\na = { literal_set = [] }\n",
        "[tokens]\na = { literal_set = [\"\"] }\n",
        "[tokens]\n\"\" = { char_class_run = { start = \"a-z\" } }\n",
    };
    const idx_gen = gen.intRange(u8, 0, bad_sources.len - 1);

    try minish.check(testing.allocator, idx_gen, struct {
        fn prop(idx: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\n{s}", .{bad_sources[idx]});
            const result = parseGrammar(source, alloc);
            if (result) |_| {
                try testing.expect(false); // malformed declaration must fail
            } else |e| {
                switch (e) {
                    error.InvalidCharSet, error.RemovedRecognizer, error.EmptyKindName => {},
                    else => return e,
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: configurable-token-kinds, Property 10: [tokens] round-trip
test "property: [tokens] round-trip preserves vocabulary" {
    const tuple_gen = comptime gen.tuple2(
        []const u8,
        []const u8,
        gen.string(.{ .min_len = 1, .max_len = 6, .charset = .alpha }),
        gen.string(.{ .min_len = 1, .max_len = 4, .charset = .alpha }),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { []const u8, []const u8 }) !void {
            const name = vals[0];
            const lit = vals[1];
            if (std.mem.eql(u8, name, "identifier")) return;
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"{s}\", \"$f:{s}\"]\n\n[tokens]\n{s} = {{ choice = [{{ text = \"{s}\" }}] }}\n", .{ name, name, name, lit });
            const grammar = try parseGrammar(source, alloc);
            const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, alloc), alloc);
            const re = try parseGrammar(formatted, alloc);

            try testing.expectEqual(grammar.tokens.kinds.len, re.tokens.kinds.len);
            try testing.expectEqualStrings(grammar.tokens.kinds[0].name, re.tokens.kinds[0].name);
            switch (re.tokens.kinds[0].part) {
                .text => |txt| try testing.expectEqualStrings(lit, txt),
                .choice => |alts| try testing.expectEqualStrings(lit, alts[0][0].text),
                else => return error.UnexpectedPart,
            }
            try testing.expectEqual(grammar.patterns[0].sequence.len, re.patterns[0].sequence.len);
            for (grammar.patterns[0].sequence, re.patterns[0].sequence) |a, b| {
                try testing.expectEqual(@as(u8, matcherTag(a.matcher)), @as(u8, matcherTag(b.matcher)));
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: region-extent, Unit: loader data model + validation
// **Validates: Requirements 1.1-1.6, 6.1-6.9**

test "formatGrammar: control chars in strings render escaped and round-trip" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const input = try print_helpers.inputFromSource(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$x:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "x"
        \\separator = "\n\t\"\\"
        \\
    , a);
    const text = try print_helpers.formatGrammar(input, a);
    try testing.expect(std.mem.indexOf(u8, text, "separator = \"\\n\\t\\\"\\\\\"\n") != null);
    const back = try parseGrammar(text, a);
    try testing.expectEqualStrings(input.grammar.patterns[0].captures[0].separator.?, back.patterns[0].captures[0].separator.?);
}

/// parse -> format -> parse -> format: the text is a fixed point and both
/// parses carry the same vocabulary. Returns the first parse's formatted text.
fn expectFormatRoundTrip(source: []const u8, a: std.mem.Allocator) ![]const u8 {
    const g1 = try parseGrammar(source, a);
    const text1 = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, a), a);
    const g2 = try parseGrammar(text1, a);
    const text2 = try print_helpers.formatGrammar(try print_helpers.inputFromSource(text1, a), a);
    try testing.expectEqualStrings(text1, text2);
    try testing.expectEqual(g1.patterns.len, g2.patterns.len);
    for (g1.patterns, g2.patterns) |p1, p2| try testing.expectEqualStrings(p1.type_name, p2.type_name);
    try testing.expectEqual(g1.tokens.kinds.len, g2.tokens.kinds.len);
    for (g1.tokens.kinds, g2.tokens.kinds) |k1, k2| {
        try testing.expectEqualStrings(k1.name, k2.name);
        try testing.expectEqual(k1.class, k2.class);
    }
    return text1;
}

test "property: formatGrammar round-trips random [tokens] grammars, declared and resolved" {
    const cfg_gen = comptime gen.tuple2(u64, u64, gen.intRange(u64, 0, std.math.maxInt(u64)), gen.intRange(u64, 0, std.math.maxInt(u64)));
    try minish.check(testing.allocator, cfg_gen, struct {
        fn prop(vals: struct { u64, u64 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const v1 = vals[0];
            const v2 = vals[1];
            const b0: u8 = @intCast(v1 & 0xFF);
            const b1: u8 = @intCast((v1 >> 8) & 0xFF);
            const b2: u8 = @intCast((v1 >> 16) & 0xFF);
            const b3: u8 = @intCast((v1 >> 24) & 0xFF);
            const b4: u8 = @intCast((v1 >> 32) & 0xFF);
            const use_extends = (v2 & 1) != 0;
            const use_frags = (v2 & 2) != 0;
            const specs = [_][]const u8{ "a-z", "0-9", "ab_", "A-Z" };
            const names = [_][]const u8{ "alpha", "beta", "ga mma.x" };
            const classes = [_][]const u8{ "identifier", "number", "string", "symbol" };
            const n_kinds: usize = 1 + b0 % 3;
            var w: std.Io.Writer.Allocating = .init(a);
            const wr = &w.writer;
            try wr.print("[language]\nname = \"t\"\nextensions = [\".t\"]\n\n[[patterns]]\ntype = \"t\"\nsequence = [\"{s}\"", .{names[0]});
            if (n_kinds > 1) try wr.print(", \"$cap:{s}\"", .{names[1]});
            try wr.writeAll("]\n\n[tokens]\n");
            if (use_extends) {
                try wr.writeAll("extends = \"c_family\"\n");
                if ((v2 & 12) != 0) {
                    try wr.writeAll("remove = [");
                    if ((v2 & 4) != 0) try wr.writeAll("\"symbol\"");
                    if ((v2 & 12) == 12) try wr.writeAll(", ");
                    if ((v2 & 8) != 0) try wr.writeAll("\"delimiter\"");
                    try wr.writeAll("]\n");
                }
            }
            for (0..n_kinds) |i| {
                const tmpl = (@as(usize, b1) + i * 7) % 6;
                const spec = specs[(b2 + i) % specs.len];
                const spec2 = specs[(b3 + i) % specs.len];
                const parts: []const u8 = switch (tmpl) {
                    0 => try std.fmt.allocPrint(a, "{{ text = \"x{d}\" }}", .{i}),
                    1 => try std.fmt.allocPrint(a, "{{ one_of = \"{s}\" }}, {{ zero_or_more = \"{s}\" }}", .{ spec, spec2 }),
                    2 => "{ choice = [{ text = \"!\" }, { text = \"?\" }] }",
                    3 => "{ text = \"'\" }, { until = \"'\" }",
                    4 => try std.fmt.allocPrint(a, "{{ one_of = \"{s}\" }}, {{ optional = [{{ text = \"!\" }}] }}", .{spec}),
                    else => if (use_frags) "{ fragment = \"frag 0.x\" }" else "{ text = \"x\" }",
                };
                const pick_class = (b4 + i) % 3 == 0;
                if (pick_class) {
                    try wr.print("\"{s}\" = {{ match = [{s}], class = \"{s}\" }}\n", .{ names[i], parts, classes[(b4 + i) % classes.len] });
                } else {
                    try wr.print("\"{s}\" = {{ match = [{s}] }}\n", .{ names[i], parts });
                }
            }
            if (use_frags) {
                try wr.print("\n[tokens.fragments]\n\"frag 0.x\" = {{ one_of = \"{s}\" }}\n", .{specs[b3 % specs.len]});
                if (b4 % 2 == 0) try wr.writeAll("frag1 = [{ fragment = \"frag 0.x\" }, { text = \"z\" }]\n");
            }
            const source = w.written();
            const g1 = try print_helpers.inputFromSource(source, a);
            const text1 = try print_helpers.formatGrammar(g1, a);
            const g2 = try print_helpers.inputFromSource(text1, a);
            const text2 = try print_helpers.formatGrammar(g2, a);
            try testing.expectEqualStrings(text1, text2);
            const d1 = g1.declared;
            const d2 = g2.declared;
            try testing.expectEqual(d1.preset_name == null, d2.preset_name == null);
            if (d1.preset_name) |n1| try testing.expectEqualStrings(n1, d2.preset_name.?);
            try testing.expectEqual(d1.removes.len, d2.removes.len);
            for (d1.removes, d2.removes) |r1, r2| try testing.expectEqualStrings(r1, r2);
            try testing.expectEqual(d1.kinds.len, d2.kinds.len);
            for (d1.kinds, d2.kinds) |k1, k2| {
                try testing.expectEqualStrings(k1.name, k2.name);
                try testing.expectEqual(k1.class == null, k2.class == null);
                if (k1.class) |c1| try testing.expectEqual(c1, k2.class.?);
                try testing.expect(grammar_types.deepEql(token_parts.Part, k1.part, k2.part));
            }
            try testing.expectEqual(d1.frags.len, d2.frags.len);
            for (d1.frags, d2.frags) |f1, f2| {
                try testing.expectEqualStrings(f1.name, f2.name);
                try testing.expect(grammar_types.deepEql(token_parts.Part, f1.part, f2.part));
            }
            try testing.expectEqual(g1.grammar.tokens.kinds.len, g2.grammar.tokens.kinds.len);
            for (g1.grammar.tokens.kinds, g2.grammar.tokens.kinds) |k1, k2| {
                try testing.expectEqualStrings(k1.name, k2.name);
                try testing.expectEqual(k1.class, k2.class);
                try testing.expectEqual(k1.class_declared, k2.class_declared);
                try testing.expectEqual(k1.origin, k2.origin);
            }
            try testing.expectEqual(g1.grammar.tokens.frags.len, g2.grammar.tokens.frags.len);
            for (g1.grammar.tokens.frags, g2.grammar.tokens.frags) |f1, f2| {
                try testing.expectEqualStrings(f1.name, f2.name);
                try testing.expect(grammar_types.deepEql(token_parts.Part, f1.part, f2.part));
            }
        }
    }.prop, .{ .num_runs = 100 });
}

test "formatGrammar: char-set spec with literal backslash and dash round-trips" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    _ = try expectFormatRoundTrip(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["fn"]
        \\
        \\[tokens]
        \\word = { match = [{ one_of = "a-z\\-" }, { zero_or_more = "a-z0-9_\\-\\\\" }] }
        \\
    , arena.allocator());
}

test "formatGrammar: literal dash between other items stays a literal" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    _ = try expectFormatRoundTrip(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["fn"]
        \\
        \\[tokens]
        \\word = { match = [{ one_of = "!\\-a" }, { zero_or_more = "!\\-a" }] }
        \\
    , arena.allocator());
}

test "formatGrammar: newline and DEL in a char-set spec round-trip" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    _ = try expectFormatRoundTrip(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["fn"]
        \\
        \\[tokens]
        \\word = { match = [{ one_of = "a\n\u007F" }, { zero_or_more = "a\u007F-\u007F" }] }
        \\
    , arena.allocator());
}

test "formatGrammar: a code-point range crossing 0x80 renders as one loadable range" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const set = try token_parts.compileCharSet(a, "~-\xc2\x81");
    const declared = token_vocab.Declared{ .preset_name = null, .removes = &.{}, .kinds = &.{.{ .name = "w", .class = null, .part = .{ .seq = &.{ .{ .one_of = set }, .{ .zero_or_more = set } } } }}, .frags = &.{} };
    const g = Grammar{
        .comments = presetComments(),
        .language = null,
        .keyword_table = &.{},
        .patterns = &.{.{
            .type_name = "t",
            .sequence = &.{.{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = "fn" } } }},
            .captures = &.{},
        }},
        .blocks = .{},
    };
    // One range over code points: the printer has no split at 0x80.
    const text = try print_helpers.formatGrammar(.{ .grammar = g, .declared = declared }, a);
    try testing.expect(std.mem.indexOf(u8, text, "\"~-\xc2\x81\"") != null);
    const back = try parseGrammar(text, a);
    try testing.expectEqualSlices(token_parts.CpRange, set.ranges, back.tokens.kinds[0].part.seq[0].one_of.ranges);
}

test "formatGrammar: DEL in a string renders escaped and round-trips" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const text = try expectFormatRoundTrip(
        \\[[patterns]]
        \\type = "t\u007Fx"
        \\sequence = ["fn"]
        \\
    , arena.allocator());
    try testing.expect(std.mem.indexOfScalar(u8, text, 0x7F) == null);
}

// Feature: formatGrammar escaping, Property 12: round-trip preservation of
// char-set specs and strings. Source bytes cover `-`, `\`, `"`, control bytes
// and DEL; the set also gets one range.
test "property: formatGrammar round-trips char-set specs and strings" {
    const tricky = "a-z\\\"\x00\x01\x08\x09\x0a\x1f\x7f!~ 0";
    const str_gen = comptime gen.string(.{ .min_len = 1, .max_len = 8, .charset = .custom, .custom_chars = tricky });
    const gen_in = comptime gen.tuple3(
        []const u8,
        []const u8,
        struct { u8, u8 },
        str_gen,
        str_gen,
        gen.tuple2(u8, u8, gen.intRange(u8, 0, 127), gen.intRange(u8, 0, 127)),
    );
    try minish.check(testing.allocator, gen_in, struct {
        fn prop(input: struct { []const u8, []const u8, struct { u8, u8 } }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const lits, const text, const range = input;
            var cc = token_parts.CharClass{};
            cc.set('a');
            for (lits) |b| cc.set(b);
            if (range[0] <= range[1]) {
                for (range[0]..@as(usize, range[1]) + 1) |b| cc.set(@intCast(b));
            }
            const set = try set_helpers.ofClass(a, cc);
            const declared = token_vocab.Declared{ .preset_name = null, .removes = &.{}, .kinds = &.{
                .{ .name = "w", .class = null, .part = .{ .seq = &.{ .{ .one_of = set }, .{ .zero_or_more = set } } } },
                .{ .name = "d", .class = null, .part = .{ .seq = &.{ .{ .text = text }, .{ .until = .{ .close = lits, .escape = lits[0] } } } } },
                .{ .name = "l", .class = null, .part = .{ .choice = &.{ &.{.{ .text = text }}, &.{.{ .text = lits }} } } },
                .{ .name = "n", .class = null, .part = .{ .seq = &.{ .{ .one_of = set }, .{ .zero_or_more = set }, .{ .optional = &.{.{ .text = lits[0..1] }} }, .{ .optional = &.{.{ .one_of = set }} } } } },
            }, .frags = &.{} };
            const g = Grammar{
                .comments = presetComments(),
                .language = null,
                .keyword_table = &.{},
                .patterns = &.{.{
                    .type_name = text,
                    .sequence = &.{.{ .matcher = .{ .kind = .{ .one = .identifier }, .capture = .{ .field_name = "x", .position = 0 } } }},
                    .captures = &.{.{ .field_name = "x", .position = 0, .separator = lits }},
                }},
                .blocks = .{},
            };
            const text1 = try print_helpers.formatGrammar(.{ .grammar = g, .declared = declared }, a);
            const back = try parseGrammar(text1, a);
            try testing.expectEqualStrings(text1, try print_helpers.formatGrammar(try print_helpers.inputFromSource(text1, a), a));
            try testing.expectEqualStrings(text, back.patterns[0].type_name);
            try testing.expectEqualStrings(lits, back.patterns[0].captures[0].separator.?);
            const kinds = back.tokens.kinds;
            try testing.expectEqual(@as(usize, 4), kinds.len);
            try testing.expectEqualStrings("w", kinds[0].name);
            try testing.expectEqualStrings("d", kinds[1].name);
            try testing.expectEqualStrings("l", kinds[2].name);
            try testing.expectEqualStrings("n", kinds[3].name);
        }
    }.prop, .{ .num_runs = 200 });
}

test "parseGrammar: new-form [tokens] section loads" {
    const source =
        \\[language]
        \\name = "t"
        \\extensions = [".t"]
        \\
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[tokens]
        \\extends = "c_family"
        \\remove = ["symbol"]
        \\num = { match = [{ one_or_more = "0-9" }], class = "number" }
        \\word = { one_of = "a-z" }
        \\
        \\[tokens.fragments]
        \\digits = { one_or_more = "0-9" }
    ;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const grammar = try parseGrammar(source, arena.allocator());
    try testing.expect(grammar.tokens.kinds.len != 0);
}

test "formatGrammar: fragment references print as references" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\[language]
        \\name = "t"
        \\extensions = [".t"]
        \\
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["w"]
        \\
        \\[tokens]
        \\w = { fragment = "run" }
        \\
        \\[tokens.fragments]
        \\run = { fragment = "wordrun" }
        \\wordrun = [{ one_of = "a-z" }, { zero_or_more = "a-z0-9_" }]
        \\
    ;
    const text = try expectFormatRoundTrip(src, a);
    try std.testing.expect(std.mem.indexOf(u8, text, "{ fragment = \"run\" }") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "{ fragment = \"wordrun\" }") != null);
}
