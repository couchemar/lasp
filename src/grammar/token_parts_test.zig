//! Tests for the part walker, fragment resolution and Node analyses
//! of `token_parts.zig`: one test per error variant reachable at the
//! walker/resolver layer (kind-table variants such as UnknownTokenClass
//! are tested with the vocabulary in `token_vocab_test.zig`), walker
//! normal forms, print/walk round trips, resolution errors and caps,
//! brute-force analyses, late binding, and char-set escapes.

const load_ctx = @import("load_ctx.zig");
const LoadCtx = load_ctx.LoadCtx;
const std = @import("std");
const testing = std.testing;
const H = @import("toml_access_test_helpers.zig");
const printer = @import("grammar_print_test_helpers.zig");
const ta = @import("toml_access.zig");
const tp = @import("token_parts.zig");
const CharClass = tp.CharClass;
const Part = tp.Part;
const Node = tp.Node;

fn childOf(r: ta.Reader, root: ta.Node, key: []const u8) !ta.Node {
    var it = try r.tableEntries(root, .{ .name = "" });
    while (it.next()) |e| {
        if (std.mem.eql(u8, e.key, key)) return e.value;
    }
    return error.InvalidTokenSection;
}

fn walkDoc(a: std.mem.Allocator, doc_src: []const u8, base: []const u8, diag: *ta.Diagnostic) GrammarError!Part {
    const doc = try H.testDoc(doc_src);
    defer doc.deinit();
    const r = ta.Reader{ .diag = diag };
    const node = try childOf(r, H.rootNode(doc), "p");
    const ctx = LoadCtx{ .r = r, .allocator = a };
    return tp.walk(ctx, node, base);
}

const GrammarError = tp.GrammarError;

fn expectWalkError(a: std.mem.Allocator, doc_src: []const u8, base: []const u8, err: GrammarError, want_path: []const u8) !void {
    var diag: ta.Diagnostic = .{};
    try testing.expectError(err, walkDoc(a, doc_src, base, &diag));
    try testing.expectEqualStrings(want_path, diag.path());
}

fn walkOk(a: std.mem.Allocator, doc_src: []const u8, base: []const u8) !Part {
    var diag: ta.Diagnostic = .{};
    return walkDoc(a, doc_src, base, &diag);
}

test "walk: RemovedRecognizer for a removed recognizer key" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectWalkError(arena.allocator(), "p = { char_class_run = { start = \"a\" } }\n", "k", error.RemovedRecognizer, "k.char_class_run");
}

test "walk: UnknownPartKey names the key in the path" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectWalkError(arena.allocator(), "p = { bogus = 1 }\n", "number.match", error.UnknownPartKey, "number.match.bogus");
}

test "walk: nested error path follows list indexes and part keys" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectWalkError(arena.allocator(), "p = [ \"a\", { optional = [ \"x\", { bogus = 1 } ] } ]\n", "number.match", error.UnknownPartKey, "number.match[1].optional[1].bogus");
}

test "walk: AmbiguousPart for two part keys" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectWalkError(arena.allocator(), "p = { text = \"a\", one_of = \"b\" }\n", "k.match", error.AmbiguousPart, "k.match");
}

test "walk: InvalidTokenSection for a non-part value" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectWalkError(arena.allocator(), "p = 5\n", "k.match", error.InvalidTokenSection, "k.match");
}

test "walk: EmptyText for an empty string and empty text" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectWalkError(a, "p = \"\"\n", "k.match", error.EmptyText, "k.match");
    try expectWalkError(a, "p = { text = \"\" }\n", "k.match", error.EmptyText, "k.match.text");
}

test "walk: EmptyCharSet" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectWalkError(arena.allocator(), "p = { one_of = \"\" }\n", "k.match", error.EmptyCharSet, "k.match.one_of");
}

test "walk: EmptyMatchList for empty list, optional and choice" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectWalkError(a, "p = []\n", "k.match", error.EmptyMatchList, "k.match");
    try expectWalkError(a, "p = { optional = [] }\n", "k.match", error.EmptyMatchList, "k.match.optional");
    try expectWalkError(a, "p = { choice = [] }\n", "k.match", error.EmptyMatchList, "k.match.choice");
}

test "walk: EmptyUntilClose in string and table forms" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectWalkError(a, "p = { until = \"\" }\n", "k.match", error.EmptyUntilClose, "k.match.until");
    try expectWalkError(a, "p = { until = { close = \"\" } }\n", "k.match", error.EmptyUntilClose, "k.match.until.close");
}

test "walk: InvalidUntilEscape" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectWalkError(arena.allocator(), "p = { until = { close = \"x\", escape = \"ab\" } }\n", "k.match", error.InvalidUntilEscape, "k.match.until.escape");
}

test "walk: InvalidCharSet carries the part path" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectWalkError(arena.allocator(), "p = { one_of = \"z-a\" }\n", "k.match", error.InvalidCharSet, "k.match.one_of");
}

test "walk: WrongValueType for a non-string text" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var diag: ta.Diagnostic = .{};
    try testing.expectError(error.WrongValueType, walkDoc(arena.allocator(), "p = { text = 5 }\n", "k.match", &diag));
    try testing.expectEqualStrings("k.match.text", diag.path());
}

test "walk: normal forms (string, one-element list, sequence)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try walkOk(a, "p = \"ab\"\n", "k.match");
    try testing.expect(s == .text and std.mem.eql(u8, s.text, "ab"));
    const one = try walkOk(a, "p = [ \"ab\" ]\n", "k.match");
    try testing.expect(one == .text and std.mem.eql(u8, one.text, "ab"));
    const seq = try walkOk(a, "p = [ \"a\", \"b\" ]\n", "k.match");
    try testing.expect(seq == .seq and seq.seq.len == 2);
    try testing.expect(seq.seq[0] == .text and std.mem.eql(u8, seq.seq[0].text, "a"));
}

test "walk: normal forms (optional and choice unwrapping)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o1 = try walkOk(a, "p = { optional = \"a\" }\n", "k.match");
    try testing.expect(o1 == .optional and o1.optional.len == 1);
    const o2 = try walkOk(a, "p = { optional = [ \"a\" ] }\n", "k.match");
    try testing.expect(o2 == .optional and o2.optional.len == 1);
    const o3 = try walkOk(a, "p = { optional = [ \"a\", \"b\" ] }\n", "k.match");
    try testing.expect(o3 == .optional and o3.optional.len == 2);
    const ch = try walkOk(a, "p = { choice = [ \"a\", \"b\" ] }\n", "k.match");
    try testing.expect(ch == .choice and ch.choice.len == 2);
    const ch1 = try walkOk(a, "p = { choice = [ \"a\" ] }\n", "k.match");
    try testing.expect(ch1 == .text);
}

test "walk: until string and table forms agree" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const until1 = try walkOk(a, "p = { until = \"x\" }\n", "k.match");
    try testing.expect(until1 == .until and std.mem.eql(u8, until1.until.close, "x") and until1.until.escape == null);
    const until2 = try walkOk(a, "p = { until = { close = \"x\", escape = \"\\\\\" } }\n", "k.match");
    try testing.expect(until2 == .until and until2.until.escape == '\\');
}

test "walk: one_of compiles the char set; fragment stays a reference" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = try walkOk(a, "p = { one_of = \"a-z\" }\n", "k.match");
    try testing.expect(o == .one_of and o.one_of.contains('m') and !o.one_of.contains('A'));
    const f = try walkOk(a, "p = { fragment = \"digits\" }\n", "k.match");
    try testing.expect(f == .fragment and std.mem.eql(u8, f.fragment, "digits"));
}

// ---- equality helpers ------------------------------------------------------

fn classesEqual(x: CharClass, y: CharClass) bool {
    return std.mem.eql(bool, &x.bits, &y.bits);
}

fn partsEqual(x: Part, y: Part) bool {
    if (std.meta.activeTag(x) != std.meta.activeTag(y)) return false;
    return switch (x) {
        .text => std.mem.eql(u8, x.text, y.text),
        .one_of => classesEqual(x.one_of, y.one_of),
        .zero_or_more => classesEqual(x.zero_or_more, y.zero_or_more),
        .one_or_more => classesEqual(x.one_or_more, y.one_or_more),
        .until => std.mem.eql(u8, x.until.close, y.until.close) and x.until.escape == y.until.escape,
        .fragment => std.mem.eql(u8, x.fragment, y.fragment),
        .optional => partsListEqual(x.optional, y.optional),
        .seq => partsListEqual(x.seq, y.seq),
        .choice => blk: {
            if (x.choice.len != y.choice.len) break :blk false;
            for (x.choice, y.choice) |xa, ya| {
                if (!partsListEqual(xa, ya)) break :blk false;
            }
            break :blk true;
        },
    };
}

fn partsListEqual(x: []const Part, y: []const Part) bool {
    if (x.len != y.len) return false;
    for (x, y) |a, b| {
        if (!partsEqual(a, b)) return false;
    }
    return true;
}

fn nodesEqual(x: *const Node, y: *const Node) bool {
    if (std.meta.activeTag(x.*) != std.meta.activeTag(y.*)) return false;
    return switch (x.*) {
        .set => classesEqual(x.set, y.set),
        .lit => std.mem.eql(u8, x.lit, y.lit),
        .run => x.run.at_least_one == y.run.at_least_one and classesEqual(x.run.set, y.run.set),
        .until => std.mem.eql(u8, x.until.close, y.until.close) and x.until.escape == y.until.escape,
        .seq => blk: {
            if (x.seq.len != y.seq.len) break :blk false;
            for (x.seq, y.seq) |*a, *b| {
                if (!nodesEqual(a, b)) break :blk false;
            }
            break :blk true;
        },
        .alt => blk: {
            if (x.alt.len != y.alt.len) break :blk false;
            for (x.alt, y.alt) |*a, *b| {
                if (!nodesEqual(a, b)) break :blk false;
            }
            break :blk true;
        },
        .opt => nodesEqual(x.opt, y.opt),
    };
}

// ---- random Part trees and the print/walk round trip -----------------------

const Rng = struct {
    state: u64,

    fn next(self: *Rng) u64 {
        var x = self.state;
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        self.state = x;
        return x *% 0x2545F4914F6CDD1D;
    }

    fn below(self: *Rng, n: usize) usize {
        return @intCast(self.next() % @as(u64, @intCast(n)));
    }
};

fn genPartLeaf(a: std.mem.Allocator, rng: *Rng) Part {
    _ = a;
    const texts = [_][]const u8{ "a", "ab", "x-y", "a\"b", "back\\slash" };
    const sets = [_]CharClass{ CharClass.of("a"), CharClass.of("ab"), CharClass.of("0123456789"), CharClass.of("x.y") };
    const closes = [_][]const u8{ "x", "\"\"", "ab" };
    const frags = [_][]const u8{ "digits", "ident" };
    return switch (rng.below(7)) {
        0 => .{ .text = texts[rng.below(texts.len)] },
        1 => .{ .one_of = sets[rng.below(sets.len)] },
        2 => .{ .zero_or_more = sets[rng.below(sets.len)] },
        3 => .{ .one_or_more = sets[rng.below(sets.len)] },
        4 => .{ .until = .{ .close = closes[rng.below(closes.len)], .escape = if (rng.below(2) == 0) '\\' else null } },
        5 => .{ .fragment = frags[rng.below(frags.len)] },
        else => .{ .text = texts[rng.below(texts.len)] },
    };
}

fn genPartSeq(a: std.mem.Allocator, rng: *Rng, depth: usize, count: usize) error{OutOfMemory}![]const Part {
    const out = try a.alloc(Part, count);
    for (out) |*slot| slot.* = try genPart(a, rng, depth);
    return out;
}

fn genPart(a: std.mem.Allocator, rng: *Rng, depth: usize) error{OutOfMemory}!Part {
    if (depth == 0) return genPartLeaf(a, rng);
    return switch (rng.below(9)) {
        0, 1, 2, 3 => genPartLeaf(a, rng),
        4 => .{ .seq = try genPartSeq(a, rng, depth - 1, 2 + rng.below(2)) },
        5 => .{ .optional = try genPartSeq(a, rng, depth - 1, 1 + rng.below(2)) },
        6 => blk: {
            const n = 2 + rng.below(2);
            const alts = try a.alloc([]const Part, n);
            for (alts) |*slot| slot.* = try genPartSeq(a, rng, depth - 1, 1 + rng.below(2));
            break :blk Part{ .choice = alts };
        },
        else => genPartLeaf(a, rng),
    };
}

test "print/walk: round trip over random normal-form Part trees" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var seed: u64 = 1;
    while (seed != 33) : (seed += 1) {
        var rng = Rng{ .state = seed *% 0x9E3779B97F4A7C15 };
        const part = try genPart(a, &rng, 3);
        var w = std.Io.Writer.Allocating.init(a);
        try printer.printPart(&w.writer, part);
        const printed = try w.toOwnedSlice();
        const doc_src = try std.fmt.allocPrint(a, "p = {s}\n", .{printed});
        const back = try walkOk(a, doc_src, "p");
        try testing.expect(partsEqual(part, back));
    }
}

// ---- fragment resolution ---------------------------------------------------

fn frag(a: std.mem.Allocator, name: []const u8, part: Part) tp.NamedPart {
    _ = a;
    return .{ .name = name, .part = part };
}

test "resolve: unknown fragment reference" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const part: Part = .{ .fragment = "nope" };
    try testing.expectError(error.UnknownFragment, tp.resolvePart(a, &.{}, part, &diag, "k.match"));
    try testing.expectEqualStrings("k.match", diag.path());
    try testing.expectEqualStrings("nope", diag.note());
}

test "resolve: unknown fragment path follows the walk path through seq and optional" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const inner = [_]Part{ .{ .text = "b" }, .{ .fragment = "nope" } };
    const kids = [_]Part{ .{ .text = "a" }, .{ .optional = &inner } };
    try testing.expectError(error.UnknownFragment, tp.resolvePart(a, &.{}, .{ .seq = &kids }, &diag, "k.match"));
    try testing.expectEqualStrings("k.match[1].optional[1]", diag.path());
}

test "resolve: fragment cycle reports a -> b -> a" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const frags = [_]tp.NamedPart{
        frag(a, "a", .{ .fragment = "b" }),
        frag(a, "b", .{ .fragment = "a" }),
    };
    const part: Part = .{ .fragment = "a" };
    try testing.expectError(error.FragmentCycle, tp.resolvePart(a, &frags, part, &diag, "fragments.a"));
    try testing.expectEqualStrings("a -> b -> a", diag.path());
}

test "validate: fragment name collisions with kind, class and reserved names" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const frags = [_]tp.NamedPart{frag(a, "digits", .{ .text = "x" })};
    var diag: ta.Diagnostic = .{};
    try testing.expectError(error.FragmentNameConflict, tp.validateFragments(a, &frags, &.{"digits"}, &.{}, &diag, "fragments"));
    try testing.expectEqualStrings("fragments.digits", diag.path());
    try testing.expectEqualStrings("kind", diag.note());
    diag = .{};
    try testing.expectError(error.FragmentNameConflict, tp.validateFragments(a, &frags, &.{}, &.{"digits"}, &diag, "fragments"));
    const reserved = [_]tp.NamedPart{frag(a, "extends", .{ .text = "x" })};
    diag = .{};
    try testing.expectError(error.FragmentNameConflict, tp.validateFragments(a, &reserved, &.{"extends"}, &.{}, &diag, "fragments"));
    try testing.expectEqualStrings("fragments.extends", diag.path());
}

test "validate: a cycle that exists only in the merged table" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Preset: a -> b (acyclic alone). Declared override: b -> a.
    // Merged: a -> b -> a.
    const merged = [_]tp.NamedPart{
        frag(a, "a", .{ .seq = &.{ .{ .fragment = "b" }, .{ .text = "x" } } }),
        frag(a, "b", .{ .seq = &.{ .{ .fragment = "a" }, .{ .text = "y" } } }),
    };
    var diag: ta.Diagnostic = .{};
    try testing.expectError(error.FragmentCycle, tp.validateFragments(a, &merged, &.{}, &.{}, &diag, "fragments"));
}

test "validate: more than 255 fragments is too large" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const frags = try a.alloc(tp.NamedPart, 256);
    for (frags, 0..) |*slot, i| {
        const nm = try std.fmt.allocPrint(a, "f{d}", .{i});
        slot.* = frag(a, nm, .{ .text = "x" });
    }
    var diag: ta.Diagnostic = .{};
    try testing.expectError(error.TokenExpressionTooLarge, tp.validateFragments(a, frags, &.{}, &.{}, &diag, "fragments"));
}

test "resolve: a doubling fragment chain stops at the instruction cap" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const frags = try a.alloc(tp.NamedPart, 9);
    frags[0] = frag(a, "f0", .{ .text = "x" });
    for (frags[1..], 1..) |*slot, i| {
        const prev = try std.fmt.allocPrint(a, "f{d}", .{i - 1});
        const nm = try std.fmt.allocPrint(a, "f{d}", .{i});
        const pair = try a.alloc(Part, 2);
        pair[0] = .{ .fragment = prev };
        pair[1] = .{ .fragment = prev };
        slot.* = frag(a, nm, .{ .seq = pair });
    }
    var diag: ta.Diagnostic = .{};
    const part: Part = .{ .fragment = "f8" };
    try testing.expectError(error.TokenExpressionTooLarge, tp.resolvePart(a, frags, part, &diag, "k.match"));
}

test "resolve: nesting deeper than 32 is too deep" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cur: Part = .{ .text = "x" };
    for (0..40) |_| {
        const slice = try a.alloc(Part, 1);
        slice[0] = cur;
        cur = .{ .optional = slice };
    }
    var diag: ta.Diagnostic = .{};
    try testing.expectError(error.TokenExpressionTooDeep, tp.resolvePart(a, &.{}, cur, &diag, "k.match"));
}

test "resolve: late binding (an override equals rewriting every reference)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const digits_v1: Part = .{ .one_or_more = CharClass.of("0123456789") };
    const digits_v2: Part = .{ .one_or_more = CharClass.of("0123456789_") };
    const core_seq = try a.alloc(Part, 2);
    core_seq[0] = .{ .fragment = "digits" };
    core_seq[1] = .{ .text = "!" };
    const core: Part = .{ .seq = core_seq };
    const part: Part = .{ .fragment = "core" };
    const frags_v1 = [_]tp.NamedPart{ frag(a, "digits", digits_v1), frag(a, "core", core) };
    const frags_v2 = [_]tp.NamedPart{ frag(a, "digits", digits_v2), frag(a, "core", core) };
    var diag: ta.Diagnostic = .{};
    const n1 = try tp.resolvePart(a, &frags_v1, part, &diag, "k.match");
    const n2 = try tp.resolvePart(a, &frags_v2, part, &diag, "k.match");
    const rewritten_seq = try a.alloc(Part, 2);
    rewritten_seq[0] = digits_v2;
    rewritten_seq[1] = .{ .text = "!" };
    const rewritten: Part = .{ .seq = rewritten_seq };
    const n3 = try tp.resolvePart(a, &frags_v1, rewritten, &diag, "k.match");
    try testing.expect(!nodesEqual(&n1, &n2));
    try testing.expect(nodesEqual(&n2, &n3));
}

// ---- limits at compile time ------------------------------------------------

test "compile: instruction, set and nullable limits" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    // 300 one-byte sets in a sequence: past the instruction cap.
    const many = try a.alloc(Node, 300);
    for (many) |*slot| slot.* = .{ .set = CharClass.single('x') };
    const big: Node = .{ .seq = many };
    try testing.expectError(error.TokenExpressionTooLarge, tp.compile(a, big, &diag, "k.match"));
    // 65 distinct sets: past the set cap, under the instruction cap.
    const distinct = try a.alloc(Node, 65);
    for (distinct, 0..) |*slot, i| slot.* = .{ .set = CharClass.single(@intCast(i)) };
    const wide: Node = .{ .seq = distinct };
    diag = .{};
    try testing.expectError(error.TokenExpressionTooLarge, tp.compile(a, wide, &diag, "k.match"));
    // A nullable match is rejected.
    const inner: Node = .{ .set = CharClass.single('x') };
    const opt_inner = try a.create(Node);
    opt_inner.* = inner;
    const nullable_node: Node = .{ .opt = opt_inner };
    diag = .{};
    try testing.expectError(error.NullableTokenExpression, tp.compile(a, nullable_node, &diag, "k.match"));
    try testing.expectEqualStrings("k.match", diag.path());
}

// ---- analyses against brute force ------------------------------------------

fn untilEndT(u: tp.Until, src: []const u8, at: usize) usize {
    var i = at;
    while (true) {
        if (i >= src.len) return src.len;
        if (u.escape) |esc| {
            if (src[i] == esc) {
                i += 2;
                continue;
            }
        }
        if (std.mem.startsWith(u8, src[i..], u.close)) return i + u.close.len;
        i += 1;
    }
}

fn endsT(a: std.mem.Allocator, node: *const Node, src: []const u8, at: usize, out: *std.ArrayList(usize)) !void {
    const add = struct {
        fn f(arena: std.mem.Allocator, acc: *std.ArrayList(usize), v: usize) !void {
            for (acc.items) |e| {
                if (e == v) return;
            }
            try acc.append(arena, v);
        }
    }.f;
    switch (node.*) {
        .set => |cc| {
            if (src.len > at and cc.contains(src[at])) try add(a, out, at + 1);
        },
        .lit => |s| {
            if (std.mem.startsWith(u8, src[at..], s)) try add(a, out, at + s.len);
        },
        .run => |r| {
            var k: usize = 0;
            while (src.len > at + k and r.set.contains(src[at + k])) : (k += 1) {}
            var n: usize = if (r.at_least_one) 1 else 0;
            while (n != k + 1) : (n += 1) try add(a, out, at + n);
        },
        .until => |u| try add(a, out, untilEndT(u, src, at)),
        .seq => |kids| {
            var current: std.ArrayList(usize) = .empty;
            try current.append(a, at);
            for (kids) |kid| {
                var next: std.ArrayList(usize) = .empty;
                for (current.items) |p| try endsT(a, &kid, src, p, &next);
                current = next;
            }
            for (current.items) |e| try add(a, out, e);
        },
        .alt => |kids| {
            for (kids) |kid| try endsT(a, &kid, src, at, out);
        },
        .opt => |child| {
            try add(a, out, at);
            try endsT(a, child, src, at, out);
        },
    }
}

fn accepted(a: std.mem.Allocator, node: *const Node, src: []const u8) !bool {
    var ends: std.ArrayList(usize) = .empty;
    try endsT(a, node, src, 0, &ends);
    for (ends.items) |e| {
        if (e == src.len) return true;
    }
    return false;
}

fn containsUntil(node: *const Node) bool {
    return switch (node.*) {
        .until => true,
        .seq => blk: {
            for (node.seq) |kid| {
                if (containsUntil(&kid)) break :blk true;
            }
            break :blk false;
        },
        .alt => blk: {
            for (node.alt) |kid| {
                if (containsUntil(&kid)) break :blk true;
            }
            break :blk false;
        },
        .opt => containsUntil(node.opt),
        else => false,
    };
}

fn nullableBrute(node: *const Node) bool {
    return switch (node.*) {
        .set, .until => false,
        .lit => |s| s.len == 0,
        .run => |r| !r.at_least_one,
        .opt => true,
        .seq => blk: {
            for (node.seq) |kid| {
                if (!nullableBrute(&kid)) break :blk false;
            }
            break :blk true;
        },
        .alt => blk: {
            for (node.alt) |kid| {
                if (nullableBrute(&kid)) break :blk true;
            }
            break :blk false;
        },
    };
}

fn finiteBrute(node: *const Node) bool {
    return switch (node.*) {
        .set, .lit => true,
        .run, .until => false,
        .opt => finiteBrute(node.opt),
        .seq => blk: {
            for (node.seq) |kid| {
                if (!finiteBrute(&kid)) break :blk false;
            }
            break :blk true;
        },
        .alt => blk: {
            for (node.alt) |kid| {
                if (!finiteBrute(&kid)) break :blk false;
            }
            break :blk true;
        },
    };
}

fn genNodeLeaf(a: std.mem.Allocator, rng: *Rng) !*Node {
    const node = try a.create(Node);
    const sets = [_]CharClass{ CharClass.of("a"), CharClass.of("b"), CharClass.of("ab"), CharClass.of("x"), CharClass.of("12") };
    const lits = [_][]const u8{ "a", "ab", "x", "b1" };
    const closes = [_][]const u8{ "x", "ab" };
    switch (rng.below(5)) {
        0 => node.* = .{ .set = sets[rng.below(sets.len)] },
        1 => node.* = .{ .lit = lits[rng.below(lits.len)] },
        2 => node.* = .{ .run = .{ .set = sets[rng.below(sets.len)], .at_least_one = rng.below(2) == 0 } },
        3 => node.* = .{ .until = .{ .close = closes[rng.below(closes.len)], .escape = if (rng.below(2) == 0) '\\' else null } },
        else => node.* = .{ .set = sets[rng.below(sets.len)] },
    }
    return node;
}

fn genNode(a: std.mem.Allocator, rng: *Rng, depth: usize) !*Node {
    if (depth == 0) return genNodeLeaf(a, rng);
    return switch (rng.below(7)) {
        0, 1, 2, 3 => genNodeLeaf(a, rng),
        4 => blk: {
            const node = try a.create(Node);
            const nk = 2 + rng.below(2);
            const kids = try a.alloc(Node, nk);
            for (kids) |*kid| kid.* = (try genNode(a, rng, depth - 1)).*;
            node.* = .{ .seq = kids };
            break :blk node;
        },
        5 => blk: {
            const node = try a.create(Node);
            const nk = 2 + rng.below(2);
            const kids = try a.alloc(Node, nk);
            for (kids) |*kid| kid.* = (try genNode(a, rng, depth - 1)).*;
            node.* = .{ .alt = kids };
            break :blk node;
        },
        else => blk: {
            const node = try a.create(Node);
            node.* = .{ .opt = try genNode(a, rng, depth - 1) };
            break :blk node;
        },
    };
}

fn shapeBrute(node: *const Node) ?tp.RunShape {
    switch (node.*) {
        .run => |r| {
            if (r.at_least_one) return .{ .start = r.set, .cont = r.set };
            return null;
        },
        .seq => |kids| {
            if (kids.len != 2) return null;
            if (kids[0] != .set) return null;
            if (kids[1] != .run) return null;
            return .{ .start = kids[0].set, .cont = kids[1].run.set };
        },
        else => return null,
    }
}

test "analyses: nullable, finiteLiteral, firstSet and runShape match brute force" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const alphabet = "abx12";
    var buf: [4]u8 = undefined;
    var seed: u64 = 1;
    while (seed != 41) : (seed += 1) {
        var rng = Rng{ .state = seed *% 0x9E3779B97F4A7C15 };
        const tree = try genNode(a, &rng, 3);
        // nullable: structural (the scan oracle accepts an empty
        // until at EOF, which the load rule excludes).
        try testing.expectEqual(nullableBrute(tree), tp.nullable(tree));
        // finiteLiteral: structural definition (lit/set/opt/seq/alt only).
        try testing.expectEqual(finiteBrute(tree), tp.finiteLiteral(tree));
        // firstSet: bytes that start an accepted string (len 1..4 over the
        // alphabet); bits outside the alphabet are only allowed with until.
        var brute_first: CharClass = .{};
        for (1..5) |len| {
            var idx: usize = 0;
            const total = std.math.pow(usize, alphabet.len, len);
            while (idx != total) : (idx += 1) {
                var v = idx;
                for (buf[0..len]) |*b| {
                    b.* = alphabet[v % alphabet.len];
                    v /= alphabet.len;
                }
                if (try accepted(a, tree, buf[0..len])) brute_first.set(buf[0]);
            }
        }
        const got_first = tp.firstSet(tree);
        for (alphabet) |b| {
            try testing.expectEqual(brute_first.contains(b), got_first.contains(b));
        }
        if (!containsUntil(tree)) {
            try testing.expectEqual(brute_first.bits, got_first.bits);
        }
        // runShape: the two resolved run shapes, through any wrapping.
        const want_shape = shapeBrute(tree);
        const got_shape = tp.runShape(tree);
        if (want_shape) |ws| {
            try testing.expect(got_shape != null);
            try testing.expect(classesEqual(ws.start, got_shape.?.start));
            try testing.expect(classesEqual(ws.cont, got_shape.?.cont));
        } else {
            try testing.expect(got_shape == null);
        }
    }
}

test "runShape: the two run shapes and near misses" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const seq_node: Node = .{ .seq = &.{ .{ .set = CharClass.of("ab") }, .{ .run = .{ .set = CharClass.of("abc"), .at_least_one = false } } } };
    const s1 = tp.runShape(&seq_node) orelse return error.TestExpectedEqual;
    try testing.expect(classesEqual(s1.start, CharClass.of("ab")));
    try testing.expect(classesEqual(s1.cont, CharClass.of("abc")));
    const run_node: Node = .{ .run = .{ .set = CharClass.of("xy"), .at_least_one = true } };
    const s2 = tp.runShape(&run_node) orelse return error.TestExpectedEqual;
    try testing.expect(classesEqual(s2.start, CharClass.of("xy")));
    try testing.expect(classesEqual(s2.cont, CharClass.of("xy")));
    const run0: Node = .{ .run = .{ .set = CharClass.of("xy"), .at_least_one = false } };
    try testing.expect(tp.runShape(&run0) == null);
    const seq3: Node = .{ .seq = &.{ .{ .set = CharClass.single('a') }, .{ .set = CharClass.single('b') }, .{ .run = .{ .set = CharClass.single('c'), .at_least_one = false } } } };
    try testing.expect(tp.runShape(&seq3) == null);
    _ = a;
}

// ---- char-set escapes -------------------------------------------------------

test "charsets: escapes, literal dashes at the ends, ranges, non-ASCII" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = a;
    const dash = try tp.compileCharSet("\\-");
    try testing.expect(dash.contains('-') and !dash.contains('a'));
    const backslash = try tp.compileCharSet("\\\\");
    try testing.expect(backslash.contains('\\') and !backslash.contains('-'));
    const lead = try tp.compileCharSet("-a");
    try testing.expect(lead.contains('-') and lead.contains('a'));
    const trail = try tp.compileCharSet("a-");
    try testing.expect(trail.contains('-') and trail.contains('a'));
    const range = try tp.compileCharSet("a-z");
    try testing.expect(range.contains('m') and !range.contains('A'));
    try testing.expectError(error.InvalidCharSet, tp.compileCharSet("z-a"));
    try testing.expectError(error.InvalidCharSet, tp.compileCharSet("a-\xc3\xa9"));
    const nonascii = try tp.compileCharSet("\xc3\xa9");
    try testing.expect(nonascii.contains(0xC3) and nonascii.contains(0xA9));
    try testing.expectError(error.InvalidCharSet, tp.compileCharSet("\\q"));
}
