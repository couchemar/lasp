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
const rec = @import("../parser/recognizer.zig");
const S = @import("token_parts_test_helpers.zig");
const ta = @import("toml_access.zig");
const tp = @import("token_parts.zig");
const utf8 = @import("../utf8.zig");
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

fn cs(a: std.mem.Allocator, bytes: []const u8) error{OutOfMemory}!tp.CodePointSet {
    return S.ofBytes(a, bytes);
}

fn codePointSetsEqual(x: tp.CodePointSet, y: tp.CodePointSet) bool {
    if (x.ranges.len != y.ranges.len) return false;
    for (x.ranges, y.ranges) |xr, yr| {
        if (xr.lo != yr.lo or xr.hi != yr.hi) return false;
    }
    return true;
}

fn partsEqual(x: Part, y: Part) bool {
    if (std.meta.activeTag(x) != std.meta.activeTag(y)) return false;
    return switch (x) {
        .text => std.mem.eql(u8, x.text, y.text),
        .one_of => codePointSetsEqual(x.one_of, y.one_of),
        .zero_or_more => codePointSetsEqual(x.zero_or_more, y.zero_or_more),
        .one_or_more => codePointSetsEqual(x.one_or_more, y.one_or_more),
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
        .class => codePointSetsEqual(x.class, y.class),
        .lit => std.mem.eql(u8, x.lit, y.lit),
        .class_run => x.class_run.at_least_one == y.class_run.at_least_one and codePointSetsEqual(x.class_run.set, y.class_run.set),
        .until => std.mem.eql(u8, x.until.close, y.until.close) and x.until.escape == y.until.escape,
        .opt => nodesEqual(x.opt, y.opt),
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

fn genPartLeaf(a: std.mem.Allocator, rng: *Rng) error{OutOfMemory}!Part {
    const texts = [_][]const u8{ "a", "ab", "x-y", "a\"b", "back\\slash" };
    const sets = [_][]const u8{ "a", "ab", "0123456789", "x.y" };
    const closes = [_][]const u8{ "x", "\"\"", "ab" };
    const frags = [_][]const u8{ "digits", "ident" };
    return switch (rng.below(7)) {
        0 => .{ .text = texts[rng.below(texts.len)] },
        1 => .{ .one_of = try cs(a, sets[rng.below(sets.len)]) },
        2 => .{ .zero_or_more = try cs(a, sets[rng.below(sets.len)]) },
        3 => .{ .one_or_more = try cs(a, sets[rng.below(sets.len)]) },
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
        0, 1, 2, 3 => try genPartLeaf(a, rng),
        4 => .{ .seq = try genPartSeq(a, rng, depth - 1, 2 + rng.below(2)) },
        5 => .{ .optional = try genPartSeq(a, rng, depth - 1, 1 + rng.below(2)) },
        6 => blk: {
            const n = 2 + rng.below(2);
            const alts = try a.alloc([]const Part, n);
            for (alts) |*slot| slot.* = try genPartSeq(a, rng, depth - 1, 1 + rng.below(2));
            break :blk Part{ .choice = alts };
        },
        else => try genPartLeaf(a, rng),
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
    const digits_v1: Part = .{ .one_or_more = try cs(a, "0123456789") };
    const digits_v2: Part = .{ .one_or_more = try cs(a, "0123456789_") };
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
    for (many) |*slot| slot.* = .{ .class = try cs(a, "x") };
    const big: Node = .{ .seq = many };
    try testing.expectError(error.TokenExpressionTooLarge, tp.compile(a, big, &diag, "k.match"));
    // 65 distinct sets: past the set cap, under the instruction cap.
    const distinct = try a.alloc(Node, 65);
    for (distinct, 0..) |*slot, i| slot.* = .{ .class = try cs(a, &[_]u8{@intCast(i)}) };
    const wide: Node = .{ .seq = distinct };
    diag = .{};
    try testing.expectError(error.TokenExpressionTooLarge, tp.compile(a, wide, &diag, "k.match"));
    // A nullable match is rejected.
    const inner: Node = .{ .class = try cs(a, "x") };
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
        .lit => |s| {
            if (std.mem.startsWith(u8, src[at..], s)) try add(a, out, at + s.len);
        },
        .class => |cps| {
            if (at < src.len) {
                const seq = @import("../utf8.zig").decode(src, at) orelse return;
                if (cps.contains(seq.cp)) try add(a, out, at + seq.len);
            }
        },
        .class_run => |r| {
            var k: usize = at;
            while (k < src.len) {
                const seq = @import("../utf8.zig").decode(src, k) orelse break;
                if (!r.set.contains(seq.cp)) break;
                k += seq.len;
            }
            if (!r.at_least_one) try add(a, out, at);
            var j: usize = at;
            while (j < k) {
                const seq = @import("../utf8.zig").decode(src, j) orelse break;
                j += seq.len;
                try add(a, out, j);
            }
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
        .class, .until => false,
        .lit => |s| s.len == 0,
        .class_run => |r| !r.at_least_one,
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
        .class, .lit => true,
        .class_run, .until => false,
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
    const sets = [_][]const u8{ "a", "b", "ab", "x", "12" };
    const lits = [_][]const u8{ "a", "ab", "x", "b1" };
    const closes = [_][]const u8{ "x", "ab" };
    switch (rng.below(5)) {
        0 => node.* = .{ .class = try cs(a, sets[rng.below(sets.len)]) },
        1 => node.* = .{ .lit = lits[rng.below(lits.len)] },
        2 => node.* = .{ .class_run = .{ .set = try cs(a, sets[rng.below(sets.len)]), .at_least_one = rng.below(2) == 0 } },
        3 => node.* = .{ .until = .{ .close = closes[rng.below(closes.len)], .escape = if (rng.below(2) == 0) '\\' else null } },
        else => node.* = .{ .class = try cs(a, sets[rng.below(sets.len)]) },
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
        .class_run => |r| {
            if (r.at_least_one) return .{ .start = r.set, .cont = r.set };
            return null;
        },
        .seq => |kids| {
            if (kids.len != 2) return null;
            if (kids[0] != .class) return null;
            if (kids[1] != .class_run) return null;
            return .{ .start = kids[0].class, .cont = kids[1].class_run.set };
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
            try testing.expect(codePointSetsEqual(ws.start, got_shape.?.start));
            try testing.expect(codePointSetsEqual(ws.cont, got_shape.?.cont));
        } else {
            try testing.expect(got_shape == null);
        }
    }
}

test "runShape: the two run shapes and near misses" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const seq_node: Node = .{ .seq = &.{ .{ .class = try cs(a, "ab") }, .{ .class_run = .{ .set = try cs(a, "abc"), .at_least_one = false } } } };
    const s1 = tp.runShape(&seq_node) orelse return error.TestExpectedEqual;
    try testing.expect(codePointSetsEqual(s1.start, try cs(a, "ab")));
    try testing.expect(codePointSetsEqual(s1.cont, try cs(a, "abc")));
    const run_node: Node = .{ .class_run = .{ .set = try cs(a, "xy"), .at_least_one = true } };
    const s2 = tp.runShape(&run_node) orelse return error.TestExpectedEqual;
    try testing.expect(codePointSetsEqual(s2.start, try cs(a, "xy")));
    try testing.expect(codePointSetsEqual(s2.cont, try cs(a, "xy")));
    const run0: Node = .{ .class_run = .{ .set = try cs(a, "xy"), .at_least_one = false } };
    try testing.expect(tp.runShape(&run0) == null);
    const seq3: Node = .{ .seq = &.{ .{ .class = try cs(a, "a") }, .{ .class = try cs(a, "b") }, .{ .class_run = .{ .set = try cs(a, "c"), .at_least_one = false } } } };
    try testing.expect(tp.runShape(&seq3) == null);
}

// ---- char-set escapes -------------------------------------------------------

test "charsets: escapes, literal dashes at the ends, ranges, non-ASCII" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dash = try tp.compileCharSet(a, "\\-");
    try testing.expect(dash.contains('-') and !dash.contains('a'));
    const backslash = try tp.compileCharSet(a, "\\\\");
    try testing.expect(backslash.contains('\\') and !backslash.contains('-'));
    const lead = try tp.compileCharSet(a, "-a");
    try testing.expect(lead.contains('-') and lead.contains('a'));
    const trail = try tp.compileCharSet(a, "a-");
    try testing.expect(trail.contains('-') and trail.contains('a'));
    const range = try tp.compileCharSet(a, "a-z");
    try testing.expect(range.contains('m') and !range.contains('A'));
    try testing.expectError(error.InvalidCharSet, tp.compileCharSet(a, "z-a"));
    // A range may cross the ASCII boundary; the set is one range list.
    const mixed = try tp.compileCharSet(a, "a-\xc3\xa9");
    try testing.expect(mixed.contains('a') and mixed.contains('z') and mixed.contains(0x80) and mixed.contains(0xE9));
    try testing.expect(!mixed.contains('A') and !mixed.contains(0xEA));
    try testing.expectEqual(@as(usize, 1), mixed.ranges.len);
    // A non-ASCII literal is its code point, not its bytes.
    const nonascii = try tp.compileCharSet(a, "\xc3\xa9");
    try testing.expect(nonascii.contains(0xE9) and !nonascii.contains(0xC3) and !nonascii.contains(0xA9));
    try testing.expectError(error.InvalidCharSet, tp.compileCharSet(testing.allocator, "\\q"));
}

test "charsets: an ill-formed UTF-8 spec is InvalidCharSet" {
    const specs = [_][]const u8{ "a\xe2\x84", "\xe2\x84-z", "\x80", "a-\xed\xa0\x80", "\xc0\x80", "\xf5" };
    for (specs) |spec| {
        try testing.expectError(error.InvalidCharSet, tp.compileCharSet(testing.allocator, spec));
    }
}

fn encodeCp(cp: u21, buf: *[4]u8) []const u8 {
    return buf[0..utf8.encode(cp, buf)];
}

/// The one property over all code points: the compiled program of a set
/// accepts the encoding of `cp` exactly when the set contains `cp`, and
/// rejects every proper prefix of a multi-byte encoding.
fn expectProgramMatchesSet(a: std.mem.Allocator, spec: []const u8) !void {
    const set = try tp.compileCharSet(a, spec);
    var diag: ta.Diagnostic = .{};
    const node: Node = .{ .class = set };
    const prog = try tp.compile(a, node, &diag, "k.match");
    var stats: rec.Stats = .{};
    var cp: u21 = 0;
    while (cp <= 0x10FFFF) {
        defer cp += if (cp < 0x3000) 1 else 61;
        if (cp >= 0xD800 and cp <= 0xDFFF) continue;
        try expectCp(prog, set, cp, &stats);
    }
    for (set.ranges) |r| {
        edges: for ([_]u21{ r.lo -| 1, r.lo, r.hi, r.hi +| 1 }) |edge| {
            if (edge > 0x10FFFF or (edge >= 0xD800 and edge <= 0xDFFF)) continue :edges;
            try expectCp(prog, set, edge, &stats);
        }
    }
}

fn expectCp(prog: rec.Program, set: tp.CodePointSet, cp: u21, stats: *rec.Stats) !void {
    var buf: [4]u8 = undefined;
    const bytes = encodeCp(cp, &buf);
    const end = rec.match(false, prog, bytes, 0, stats);
    if (set.contains(cp)) {
        try testing.expectEqual(@as(?usize, bytes.len), end);
    } else {
        try testing.expect(end == null);
    }
    for (1..bytes.len) |cut| {
        try testing.expect(rec.match(false, prog, bytes[0..cut], 0, stats) == null);
    }
}

test "lowering: the compiled program accepts encode(cp) iff the set contains cp" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const specs = [_][]const u8{
        "a-zA-Z_", // ASCII only
        "a-\xc3\xa9", // crosses the ASCII boundary
        "\xc2\x80-\xf4\x8f\xbf\xbf", // every non-ASCII scalar value
        "\xed\x9f\xbf-\xee\x80\x80", // U+D7FF to U+E000 spans the surrogate block
        "\xe2\x86\x92", // one member
        "\xce\xb1-\xcf\x89\xe2\x84\xa4", // Greek letters and one more
    };
    for (specs) |spec| try expectProgramMatchesSet(a, spec);
}

test "lowering: a class that needs more than 255 instructions is TokenExpressionTooLarge" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var spec: std.ArrayList(u8) = .empty;
    var i: u21 = 0;
    while (i < 80) : (i += 1) {
        var buf: [4]u8 = undefined;
        try spec.appendSlice(a, encodeCp(0x100 + 2 * i, &buf));
    }
    const set = try tp.compileCharSet(a, spec.items);
    var diag: ta.Diagnostic = .{};
    const node: Node = .{ .class = set };
    try testing.expectError(error.TokenExpressionTooLarge, tp.compile(a, node, &diag, "k.match"));
}

test "print/walk: a code-point spec round-trips through the printer" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const set = try tp.compileCharSet(a, "a-z\xce\xb1-\xcf\x89\\-\xe2\x86\x92");
    const part: Part = .{ .one_or_more = set };
    var w = std.Io.Writer.Allocating.init(a);
    try printer.printPart(&w.writer, part);
    const doc_src = try std.fmt.allocPrint(a, "p = {s}\n", .{try w.toOwnedSlice()});
    const back = try walkOk(a, doc_src, "p");
    try testing.expect(partsEqual(part, back));
}

test "firstSet: the exact first bytes of the encodings of the members" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const specs = [_][]const u8{
        "a-z",
        "a-\xc3\xa9",
        "\xc2\x80-\xf4\x8f\xbf\xbf",
        "\xed\x9f\xbf-\xee\x80\x80",
        "\xce\xb1-\xcf\x89\xe2\x84\xa4",
        "\xf0\x9f\x98\x80",
    };
    for (specs) |spec| {
        const set = try tp.compileCharSet(a, spec);
        var expected: CharClass = .{};
        var cp: u21 = 0;
        cps: while (cp <= 0x10FFFF) : (cp += 1) {
            if (cp >= 0xD800 and cp <= 0xDFFF) continue :cps;
            if (!set.contains(cp)) continue :cps;
            var buf: [4]u8 = undefined;
            expected.set(encodeCp(cp, &buf)[0]);
        }
        const node: Node = .{ .class = set };
        try testing.expectEqualSlices(bool, &expected.bits, &tp.firstSet(&node).bits);
        const run: Node = .{ .class_run = .{ .set = set, .at_least_one = true } };
        try testing.expectEqualSlices(bool, &expected.bits, &tp.firstSet(&run).bits);
    }
}
