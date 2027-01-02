const std = @import("std");
const testing = std.testing;

const minish = @import("minish");
const scan_index = @import("scan_index.zig");
const scan_ref = @import("scan_reference_test_helpers.zig");
const tokenizer = @import("tokenizer.zig");
const types = @import("../grammar/types.zig");

const presetComments = @import("../grammar/preset_comments_test_helpers.zig").presetComments;

fn presetTokens(a: std.mem.Allocator, source: []const u8, kt: ?[]const []const u8, comments: tokenizer.CommentConfig) ![]tokenizer.Token {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const preset = (try presetHelper.presetVocabulary(aa, &diag));
    const toks = try tv.tokenize(source, &preset, kt, comments, aa, null);
    return a.dupe(tokenizer.Token, toks);
}
const grammar_model = @import("../grammar/grammar_model.zig");
const ta = @import("../grammar/toml_access.zig");
const tv = @import("../grammar/token_vocab.zig");
const gen = minish.gen;

const Token = tokenizer.Token;

fn tokensFrom(source: []const u8, allocator: std.mem.Allocator) ![]Token {
    return try presetTokens(allocator, source, null, presetComments());
}

const paren: types.BracketPair = .{ .name = "paren", .open = "(", .close = ")" };
const square: types.BracketPair = .{ .name = "square", .open = "[", .close = "]" };
const brace: types.BracketPair = .{ .name = "brace", .open = "{", .close = "}" };
const bracket_pairs = [_]types.BracketPair{ paren, square, brace };

/// A key over one of the three pairs, with a nest set chosen by `nest_mode`
/// (0 none, 1 the other two pairs, 2 the next pair). `nest_buf` backs the nest slice.
fn pairKey(pick: usize, nest_mode: usize, nest_buf: *[2]types.BracketPair) scan_index.BalancedKey {
    const own = bracket_pairs[pick % bracket_pairs.len];
    var nest_len: usize = 0;
    if (nest_mode % 3 == 1) {
        for (bracket_pairs) |p| {
            if (std.mem.eql(u8, p.open, own.open)) continue;
            nest_buf[nest_len] = p;
            nest_len += 1;
        }
    } else if (nest_mode % 3 == 2) {
        nest_buf[0] = bracket_pairs[(pick + 1) % bracket_pairs.len];
        nest_len = 1;
    }
    return .{ .open = own.open, .close = own.close, .separator = ",", .nest = nest_buf[0..nest_len] };
}

fn expectRegionsEqual(want: scan_ref.Region, got: scan_index.Region) !void {
    try testing.expectEqual(want.found_open, got.found_open);
    try testing.expectEqual(want.closed, got.closed);
    try testing.expectEqual(want.close_end, got.close_end);
    try testing.expectEqual(want.separators, got.separators);
    try testing.expectEqual(want.has_content, got.has_content);
}

/// The new region rules: the index against the per-candidate reference `balancedRegion`.
fn checkNewRules(a: std.mem.Allocator, source: []const u8, key: scan_index.BalancedKey, pick: usize, pick2: usize) !void {
    const tokens = try tokensFrom(source, a);
    const idx = try scan_index.buildBalanced(a, tokens, source, key);
    const search_from = pick % (tokens.len + 1);
    const match_last: usize = if (tokens.len == 0) 0 else pick2 % tokens.len;
    const got = idx.region(match_last, search_from, tokens);
    const want = scan_ref.balancedRegion(tokens, source, match_last, search_from, key.open, key.close, key.separator, key.nest);
    try expectRegionsEqual(want, got);
}

/// Can the OLD scans be the oracle for this stream? They know no trivia, no nest set and no
/// own pair nested in its own region (the old scan counted depth, the index counts it as content).
fn oldScansApply(tokens: []const Token, source: []const u8, key: scan_index.BalancedKey, search_from: usize) bool {
    if (key.nest.len != 0) return false;
    for (tokens) |t| if (tokenizer.isTrivia(t.kind)) return false;
    if (std.mem.eql(u8, key.open, key.close)) return true;
    var i = search_from;
    while (i < tokens.len and !std.mem.eql(u8, source[tokens[i].start..tokens[i].end], key.open)) i += 1;
    var depth: usize = 1;
    i += 1;
    while (i < tokens.len) : (i += 1) {
        const t = source[tokens[i].start..tokens[i].end];
        if (std.mem.eql(u8, t, key.close)) {
            depth -= 1;
            if (depth == 0) return true;
        } else if (std.mem.eql(u8, t, key.open)) {
            return false;
        }
    }
    return true;
}

/// The differential: on streams the old scans understand, the index gives the old values at
/// count, extent and region level. Returns false when the stream is outside that shape.
fn checkAgainstOldScans(a: std.mem.Allocator, source: []const u8, key: scan_index.BalancedKey, pick: usize) !bool {
    const tokens = try tokensFrom(source, a);
    const search_from = pick % (tokens.len + 1);
    if (!oldScansApply(tokens, source, key, search_from)) return false;
    const idx = try scan_index.buildBalanced(a, tokens, source, key);
    // No match on an own open: the start is the first open at or after search_from.
    const got = idx.region(tokens.len, search_from, tokens);
    const old = scan_ref.balancedScan(tokens, source, search_from, key.open, key.close, key.separator);
    try testing.expectEqual(old.found_open, got.found_open);
    try testing.expectEqual(old.closed, got.closed);
    try testing.expectEqual(old.close_end, got.close_end);
    try testing.expectEqual(old.separators, got.separators);
    try testing.expectEqual(old.saw_content, got.has_content);
    if (key.separator) |sep| {
        const spec: grammar_model.CountSpec = .{ .field = "n", .open = key.open, .close = key.close, .separator = sep };
        try testing.expectEqual(scan_ref.countRegionScan(tokens, source, search_from, spec).count, got.items());
    }
    const ext: grammar_model.ExtentSpec = .{ .field = "e", .mode = .{ .balanced = .{ .open = key.open, .close = key.close } } };
    try testing.expectEqual(scan_ref.computeExtent(ext, tokens, source, search_from), got.close_end);
    return true;
}

const diff_keys = [_]scan_index.BalancedKey{
    .{ .open = "{", .close = "}", .separator = "," },
    .{ .open = "{", .close = "}", .separator = null },
    .{ .open = "[", .close = "]", .separator = "," },
    .{ .open = "(", .close = ")", .separator = "," },
    .{ .open = "{", .close = "{", .separator = "," },
    .{ .open = ",", .close = ",", .separator = null },
    .{ .open = "a", .close = "a", .separator = "b" },
    .{ .open = "a", .close = "b", .separator = "," },
};

const terminator_keys = [_]scan_index.TerminatorKey{
    .{ .terminator = ".", .at_column = null },
    .{ .terminator = ".", .at_column = 0 },
    .{ .terminator = ".", .at_column = 3 },
    .{ .terminator = "a", .at_column = null },
};

// Feature: unclosed-extents, Property 1: Scan_Index equals the reference scans
test "property: scan index equals the old scans where they apply, and the terminator scan" {
    const tuple_gen = comptime gen.tuple3(
        u8,
        u8,
        []const u8,
        gen.intRange(u8, 0, 255),
        gen.intRange(u8, 0, 255),
        gen.string(.{ .min_len = 0, .max_len = 32, .charset = .custom, .custom_chars = "ab {}[](),." }),
    );
    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, u8, []const u8 }) !void {
            const source = vals[2];
            var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const pick: usize = vals[0];
            const key_pick: usize = vals[1];
            _ = try checkAgainstOldScans(a, source, diff_keys[key_pick % diff_keys.len], pick);
            const tokens = try tokensFrom(source, a);
            const search_from = pick % (tokens.len + 1);
            const tkey = terminator_keys[key_pick % terminator_keys.len];
            const tidx = try scan_index.buildTerminator(a, tokens, source, tkey);
            const want_end = scan_ref.terminatorScan(tokens, source, search_from, tkey.terminator, tkey.at_column);
            try testing.expectEqual(want_end, tidx.scan(search_from, tokens));
            const term_ext: grammar_model.ExtentSpec = .{ .field = "e", .mode = .{ .terminator = .{ .terminator = tkey.terminator, .at_column = tkey.at_column } } };
            try testing.expectEqual(scan_ref.computeExtent(term_ext, tokens, source, search_from), tidx.scan(search_from, tokens));
        }
    }.prop, .{ .num_runs = 300 });
}

test "scan index: open == close pairs occurrences" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = "a { b { c } d }";
    const tokens = try tokensFrom(source, a);
    const idx = try scan_index.buildBalanced(a, tokens, source, .{ .open = "{", .close = "}", .separator = null });
    const r = idx.region(tokens.len, 0, tokens);
    try testing.expect(r.found_open);
    try testing.expect(r.closed);
    try testing.expectEqual(@as(usize, source.len), r.close_end);
}

test "scan index: a stray close before the first open is ignored" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = "} a { b }";
    const tokens = try tokensFrom(source, a);
    const idx = try scan_index.buildBalanced(a, tokens, source, .{ .open = "{", .close = "}", .separator = null });
    const r = idx.region(tokens.len, 0, tokens);
    try testing.expect(r.found_open);
    try testing.expect(r.closed);
    try testing.expectEqual(@as(usize, source.len), r.close_end);
}

test "scan index: an unclosed open stays unclosed" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = "a { b";
    const tokens = try tokensFrom(source, a);
    const idx = try scan_index.buildBalanced(a, tokens, source, .{ .open = "{", .close = "}", .separator = null });
    const r = idx.region(tokens.len, 0, tokens);
    try testing.expect(r.found_open);
    try testing.expect(!r.closed);
    try testing.expectEqual(@as(usize, source.len), r.close_end);
}

test "isTrivia classifies token kinds" {
    try testing.expect(tokenizer.isTrivia(.newline));
    try testing.expect(tokenizer.isTrivia(.indent));
    try testing.expect(tokenizer.isTrivia(.comment));
    try testing.expect(!tokenizer.isTrivia(.identifier));
    try testing.expect(!tokenizer.isTrivia(.keyword));
    try testing.expect(!tokenizer.isTrivia(.symbol));
    try testing.expect(!tokenizer.isTrivia(.string));
    try testing.expect(!tokenizer.isTrivia(.number));
    try testing.expect(!tokenizer.isTrivia(.operator));
    try testing.expect(!tokenizer.isTrivia(.delimiter));
}

test "BalancedKey equality compares texts and nest" {
    const a = scan_index.BalancedKey{ .open = "(", .close = ")", .separator = ",", .nest = &.{} };
    const b = scan_index.BalancedKey{ .open = "(", .close = ")", .separator = ",", .nest = &.{} };
    try testing.expect(types.deepEqlIn(.equivalence, scan_index.BalancedKey, a, b));
    const c = scan_index.BalancedKey{ .open = "[", .close = "]", .separator = ",", .nest = &.{} };
    try testing.expect(!types.deepEqlIn(.equivalence, scan_index.BalancedKey, a, c));
    const nest1 = [_]types.BracketPair{.{ .name = "square", .open = "[", .close = "]" }};
    const d = scan_index.BalancedKey{ .open = "(", .close = ")", .separator = ",", .nest = &nest1 };
    try testing.expect(!types.deepEqlIn(.equivalence, scan_index.BalancedKey, a, d));
    const e = scan_index.BalancedKey{ .open = "(", .close = ")", .separator = ",", .nest = &nest1 };
    try testing.expect(types.deepEqlIn(.equivalence, scan_index.BalancedKey, d, e));
}

test "Region.items: 0 when no content, else separators + 1" {
    try testing.expectEqual(@as(u32, 0), (scan_index.Region{ .found_open = true, .closed = true, .close_end = 1, .separators = 0, .has_content = false }).items());
    try testing.expectEqual(@as(u32, 1), (scan_index.Region{ .found_open = true, .closed = true, .close_end = 1, .separators = 0, .has_content = true }).items());
    try testing.expectEqual(@as(u32, 3), (scan_index.Region{ .found_open = true, .closed = true, .close_end = 1, .separators = 2, .has_content = true }).items());
}

/// `piece` repeated `times` times.
fn repeated(a: std.mem.Allocator, piece: []const u8, times: usize) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (0..times) |_| try out.appendSlice(a, piece);
    return out.items;
}

const Built = struct { stack_ops: u32, tokens: usize };

fn buildOps(a: std.mem.Allocator, source: []const u8, nest: []const types.BracketPair) !Built {
    const tokens = try tokensFrom(source, a);
    const idx = try scan_index.buildBalanced(a, tokens, source, .{ .open = "(", .close = ")", .separator = null, .nest = nest });
    return .{ .stack_ops = idx.stack_ops, .tokens = tokens.len };
}

test "balanced index counter: N opens then N closers is 2N stack ops and doubles with N" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const small = try buildOps(a, try std.mem.concat(a, u8, &.{ try repeated(a, "(", 3000), try repeated(a, ")", 3000) }), &.{});
    const large = try buildOps(a, try std.mem.concat(a, u8, &.{ try repeated(a, "(", 6000), try repeated(a, ")", 6000) }), &.{});
    try testing.expectEqual(@as(usize, 6000), small.tokens);
    try testing.expectEqual(@as(u32, 6000), small.stack_ops);
    try testing.expectEqual(@as(u32, 12000), large.stack_ops);
    try testing.expectEqual(2 * small.stack_ops, large.stack_ops);
}

test "balanced index counter: a run of opens popped by one nest closer, repeated, stays linear" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const nest = [_]types.BracketPair{square};
    // Each block: `[`, 1000 `(`, `]`: the `]` pops every `(` above its `[` once.
    const block = try std.mem.concat(a, u8, &.{ "[", try repeated(a, "(", 1000), "]" });
    const small = try buildOps(a, try repeated(a, block, 4), &nest);
    const large = try buildOps(a, try repeated(a, block, 8), &nest);
    try testing.expectEqual(@as(u32, 4 * 2 * 1001), small.stack_ops);
    try testing.expectEqual(@as(u32, 8 * 2 * 1001), large.stack_ops);
    try testing.expectEqual(2 * small.stack_ops, large.stack_ops);
    try testing.expect(large.stack_ops <= 2 * large.tokens);
}

test "balanced index counter: a run of stray closers does no stack work" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const nest = [_]types.BracketPair{square};
    const own_strays = try buildOps(a, try repeated(a, ")", 5000), &.{});
    const nest_strays = try buildOps(a, try repeated(a, "]", 5000), &nest);
    try testing.expectEqual(@as(usize, 5000), own_strays.tokens);
    try testing.expectEqual(@as(u32, 0), own_strays.stack_ops);
    try testing.expectEqual(@as(u32, 0), nest_strays.stack_ops);
}

test "balanced index counter: stray closers between opens add no pops" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const nest = [_]types.BracketPair{square};
    // `(` then 4000 strays `]` (no `[` open) then `)`: two pushes-or-pops pairs in total.
    const src = try std.mem.concat(a, u8, &.{ "(", try repeated(a, "]", 4000), ")" });
    const built = try buildOps(a, src, &nest);
    try testing.expectEqual(@as(u32, 2), built.stack_ops);
}

/// What a generated case exercised, so a run that never reaches a rule fails.
const Tally = struct {
    cases: usize = 0,
    comments: usize = 0,
    same_text: usize = 0,
    own_open_at_match_last: usize = 0,
    recovery: usize = 0,
    stray: usize = 0,
    nested_own: usize = 0,
    old_scans_compared: usize = 0,
};

/// Observation only (not an oracle): which rules the stream reaches for `key`.
fn observe(a: std.mem.Allocator, tokens: []const Token, source: []const u8, key: scan_index.BalancedKey, match_last: usize, tally: *Tally) !void {
    tally.cases += 1;
    for (tokens) |t| {
        if (t.kind == .comment) {
            tally.comments += 1;
            break;
        }
    }
    if (std.mem.eql(u8, key.open, key.close)) {
        tally.same_text += 1;
        return;
    }
    if (match_last < tokens.len and std.mem.eql(u8, source[tokens[match_last].start..tokens[match_last].end], key.open)) tally.own_open_at_match_last += 1;
    var stack: std.ArrayList(usize) = .empty;
    var own_on_stack: usize = 0;
    var saw_recovery = false;
    var saw_stray = false;
    var saw_nested_own = false;
    scan: for (tokens) |t| {
        const s = source[t.start..t.end];
        var pair_id: ?usize = null;
        var is_close = false;
        if (std.mem.eql(u8, s, key.open)) pair_id = 0;
        if (std.mem.eql(u8, s, key.close)) {
            pair_id = 0;
            is_close = true;
        }
        for (key.nest, 1..) |p, id| {
            if (std.mem.eql(u8, s, p.open)) pair_id = id;
            if (std.mem.eql(u8, s, p.close)) {
                pair_id = id;
                is_close = true;
            }
        }
        const id = pair_id orelse continue :scan;
        if (!is_close) {
            if (id == 0 and own_on_stack > 0) saw_nested_own = true;
            if (id == 0) own_on_stack += 1;
            try stack.append(a, id);
            continue;
        }
        var found: ?usize = null;
        var k = stack.items.len;
        while (k > 0) {
            k -= 1;
            if (stack.items[k] == id) {
                found = k;
                break;
            }
        }
        const at = found orelse {
            saw_stray = true;
            continue :scan;
        };
        if (at + 1 != stack.items.len) saw_recovery = true;
        for (stack.items[at..]) |e| if (e == 0) {
            own_on_stack -= 1;
        };
        stack.shrinkRetainingCapacity(at);
    }
    if (saw_recovery) tally.recovery += 1;
    if (saw_stray) tally.stray += 1;
    if (saw_nested_own) tally.nested_own += 1;
}

const corpus_pieces = [_][]const u8{ "a", "b", "x", "(", ")", "[", "]", "{", "}", ",", " ", "\n", "/* c */", "// c\n", "((", "))" };

test "generated streams reach every rule and agree with the references" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var prng = std.Random.DefaultPrng.init(0x5ca1ab1e);
    const rng = prng.random();
    var tally: Tally = .{};
    for (0..1500) |_| {
        var src: std.ArrayList(u8) = .empty;
        const len = rng.uintLessThan(usize, 18);
        for (0..len) |_| try src.appendSlice(a, corpus_pieces[rng.uintLessThan(usize, corpus_pieces.len)]);
        const pick = rng.uintLessThan(usize, 256);
        const pick2 = rng.uintLessThan(usize, 256);
        var nest_buf: [2]types.BracketPair = undefined;
        const key = if (rng.uintLessThan(usize, 8) == 0)
            scan_index.BalancedKey{ .open = "a", .close = "a", .separator = "," }
        else
            pairKey(pick, rng.uintLessThan(usize, 3), &nest_buf);
        try checkNewRules(a, src.items, key, pick, pick2);
        const tokens = try tokensFrom(src.items, a);
        const match_last: usize = if (tokens.len == 0) 0 else pick2 % tokens.len;
        try observe(a, tokens, src.items, key, match_last, &tally);
        const diff_key = diff_keys[rng.uintLessThan(usize, diff_keys.len)];
        if (try checkAgainstOldScans(a, src.items, diff_key, pick)) tally.old_scans_compared += 1;
    }
    try testing.expect(tally.comments > 0);
    try testing.expect(tally.same_text > 0);
    try testing.expect(tally.own_open_at_match_last > 0);
    try testing.expect(tally.recovery > 0);
    try testing.expect(tally.stray > 0);
    try testing.expect(tally.nested_own > 0);
    try testing.expect(tally.old_scans_compared > 0);
}

test "property: region() matches balancedRegion reference (new rules)" {
    const tuple_gen = comptime gen.tuple3(
        u8,
        u8,
        []const u8,
        gen.intRange(u8, 0, 255),
        gen.intRange(u8, 0, 255),
        gen.string(.{ .min_len = 0, .max_len = 48, .charset = .custom, .custom_chars = "ab()[]{}, \n/x" }),
    );
    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, u8, []const u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer arena.deinit();
            // All arithmetic on the generated bytes is done in usize: a byte of 255 must not overflow.
            const pick: usize = vals[0];
            const pick2: usize = vals[1];
            var nest_buf: [2]types.BracketPair = undefined;
            const key = pairKey(pick, pick2, &nest_buf);
            try checkNewRules(arena.allocator(), vals[2], key, pick, pick2);
        }
    }.prop, .{ .num_runs = 300 });
}

test "property: generated bytes at the edge of u8 do not overflow the key arithmetic" {
    var nest_buf: [2]types.BracketPair = undefined;
    for ([_]usize{ 0, 1, 254, 255 }) |pick| {
        for ([_]usize{ 0, 1, 2, 254, 255 }) |mode| {
            const key = pairKey(pick, mode, &nest_buf);
            try testing.expect(key.open.len == 1);
        }
    }
}

// ---- grammar-model-core, Property 6 ----------------------------------------

const comment_run_index = @import("comment_run_index.zig");
const presetHelper = @import("../grammar/preset_comments_test_helpers.zig");

const bracket_pair_gen = gen.structure(types.BracketPair, .{
    .name = gen.string(.{ .min_len = 0, .max_len = 3, .charset = .custom, .custom_chars = "abc" }),
    .open = gen.string(.{ .min_len = 0, .max_len = 2, .charset = .custom, .custom_chars = "()[]" }),
    .close = gen.string(.{ .min_len = 0, .max_len = 2, .charset = .custom, .custom_chars = "()[]" }),
});

const balanced_key_gen = gen.structure(scan_index.BalancedKey, .{
    .open = gen.string(.{ .min_len = 0, .max_len = 2, .charset = .custom, .custom_chars = "()[]" }),
    .close = gen.string(.{ .min_len = 0, .max_len = 2, .charset = .custom, .custom_chars = "()[]" }),
    .separator = gen.optional([]const u8, gen.string(.{ .min_len = 0, .max_len = 1, .charset = .custom, .custom_chars = ",;" })),
    .nest = gen.list(types.BracketPair, bracket_pair_gen, 0, 3),
});

const terminator_key_gen = gen.structure(scan_index.TerminatorKey, .{
    .terminator = gen.string(.{ .min_len = 0, .max_len = 2, .charset = .custom, .custom_chars = ".;" }),
    .at_column = gen.optional(u16, gen.intRange(u16, 0, 8)),
});

const run_key_gen = gen.structure(comment_run_index.RunKey, .{
    .kind_id = gen.intRange(usize, 0, 5),
    .join = gen.string(.{ .min_len = 0, .max_len = 2, .charset = .custom, .custom_chars = "\\n " }),
});

/// How the second key of a pair relates to the first. The pairs are generated
/// by relation, because two independent keys almost never agree.
const KeyRelation = enum {
    /// The same key.
    same,
    /// Nest pairs renamed only: texts equal, names differ (the case the
    /// equivalence view exists for).
    renamed,
    /// Exactly one field changed.
    mutated,
    /// Drawn independently.
    independent,
};

const KeyCase = struct {
    ba: scan_index.BalancedKey,
    bb: scan_index.BalancedKey,
    ta: scan_index.TerminatorKey,
    tb: scan_index.TerminatorKey,
    ra: comment_run_index.RunKey,
    rb: comment_run_index.RunKey,
    relation: KeyRelation,
    /// Picks the one field a `mutated` pair changes.
    which: u8,
};

const key_case_gen = gen.structure(KeyCase, .{
    .ba = balanced_key_gen,
    .bb = balanced_key_gen,
    .ta = terminator_key_gen,
    .tb = terminator_key_gen,
    .ra = run_key_gen,
    .rb = run_key_gen,
    .relation = gen.enumValue(KeyRelation),
    .which = gen.intRange(u8, 0, 255),
});

/// The second key of a balanced pair by relation. `nest_buf` backs the nest
/// slice; the generated texts never contain `<`, so each mutation changes its
/// field.
fn relatedBalanced(c: KeyCase, nest_buf: *[4]types.BracketPair) scan_index.BalancedKey {
    var b = c.ba;
    switch (c.relation) {
        .same => {},
        .independent => b = c.bb,
        .renamed => {
            for (c.ba.nest, 0..) |pair, i| {
                nest_buf[i] = .{ .name = "renamed", .open = pair.open, .close = pair.close };
            }
            b.nest = nest_buf[0..c.ba.nest.len];
        },
        .mutated => switch (c.which % 4) {
            0 => b.open = "<",
            1 => b.close = "<",
            2 => b.separator = if (c.ba.separator == null) "," else null,
            else => {
                @memcpy(nest_buf[0..c.ba.nest.len], c.ba.nest);
                if (c.ba.nest.len == 0) {
                    nest_buf[0] = .{ .name = "n", .open = "(", .close = ")" };
                    b.nest = nest_buf[0..1];
                } else {
                    nest_buf[0].open = "<";
                    b.nest = nest_buf[0..c.ba.nest.len];
                }
            },
        },
    }
    return b;
}

fn relatedTerminator(c: KeyCase) scan_index.TerminatorKey {
    var b = c.ta;
    switch (c.relation) {
        .same, .renamed => {},
        .independent => b = c.tb,
        .mutated => if (c.which % 2 == 0) {
            b.terminator = "<";
        } else {
            b.at_column = if (c.ta.at_column == null) 0 else null;
        },
    }
    return b;
}

fn relatedRun(c: KeyCase) comment_run_index.RunKey {
    var b = c.ra;
    switch (c.relation) {
        .same, .renamed => {},
        .independent => b = c.rb,
        .mutated => if (c.which % 2 == 0) {
            b.kind_id += 1;
        } else {
            b.join = "<";
        },
    }
    return b;
}

fn keysEqual(c: KeyCase) bool {
    return c.relation == .same or c.relation == .renamed;
}

fn keysDiffer(c: KeyCase) bool {
    return c.relation == .mutated;
}

fn namesDifferButEqual(c: KeyCase) bool {
    return c.relation == .renamed and c.ba.nest.len > 0;
}

// Feature: grammar-model-core, Property 6: Scan-index cache keys are unchanged
test "property: scan-index cache keys are unchanged" {
    var coverage = [_]minish.Coverage(KeyCase){
        .{ .label = "equal", .predicate = keysEqual },
        .{ .label = "unequal", .predicate = keysDiffer },
        .{ .label = "names differ, equal", .predicate = namesDifferButEqual },
    };
    try minish.checkWithCoverage(testing.allocator, key_case_gen, struct {
        fn prop(c: KeyCase) !void {
            var nest_buf: [4]types.BracketPair = undefined;
            const bb = relatedBalanced(c, &nest_buf);
            const tb = relatedTerminator(c);
            const rb = relatedRun(c);
            const balanced = types.deepEqlIn(.equivalence, scan_index.BalancedKey, c.ba, bb);
            try testing.expectEqual(scan_ref.balancedKeyEql(c.ba, bb), balanced);
            const terminator = types.deepEql(scan_index.TerminatorKey, c.ta, tb);
            try testing.expectEqual(scan_ref.terminatorKeyEql(c.ta, tb), terminator);
            const run = types.deepEql(comment_run_index.RunKey, c.ra, rb);
            try testing.expectEqual(scan_ref.runKeyEql(c.ra, rb), run);
            if (keysEqual(c)) {
                try testing.expect(balanced and terminator and run);
            }
            if (keysDiffer(c)) {
                try testing.expect(!balanced or !terminator or !run);
            }
            if (namesDifferButEqual(c)) {
                try testing.expect(!types.deepEqlIn(.model, scan_index.BalancedKey, c.ba, bb));
            }
        }
    }.prop, &coverage, .{ .num_runs = 300 });
    for (coverage) |category| {
        if (category.hits == 0) std.debug.print("no hit for {s}\n", .{category.label});
        try testing.expect(category.hits > 0);
    }
}
