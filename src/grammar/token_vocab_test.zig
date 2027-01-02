//! Tests for vocabulary resolution (task token-vocabulary 5.5):
//! the c_family Preset, `parseTokensSection` variants deferred from
//! 5.3, resolution operations, class derivation, and the implicit
//! keyword kind.

const load_ctx = @import("load_ctx.zig");
const LoadCtx = load_ctx.LoadCtx;
const presetComments = @import("preset_comments_test_helpers.zig").presetComments;
const std = @import("std");
const types = @import("types.zig");
const testing = std.testing;
const H = @import("toml_access_test_helpers.zig");
const loader = @import("loader.zig");
const parseGrammar = @import("loader_test_helpers.zig").parseGrammar;
const presetHelper = @import("preset_comments_test_helpers.zig");
const set_helpers = @import("token_parts_test_helpers.zig");

fn cs(a: std.mem.Allocator, bytes: []const u8) error{OutOfMemory}!tp.CodePointSet {
    return set_helpers.ofBytes(a, bytes);
}
const rec = @import("../parser/recognizer.zig");
const ta = @import("toml_access.zig");
const tp = @import("token_parts.zig");
const tv = @import("token_vocab.zig");

fn matchEnd(kind: tv.Kind, src: []const u8) ?usize {
    var stats: rec.Stats = .{};
    return rec.match(false, kind.program, src, 0, &stats);
}

fn kindByName(vocab: tv.Vocabulary, name: []const u8) tv.Kind {
    for (vocab.kinds) |k| {
        if (std.mem.eql(u8, k.name, name)) return k;
    }
    unreachable;
}

test "preset: c_family loads with legacy order, classes and origins" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const vocab = (try presetHelper.presetVocabulary(a, &diag));
    const want_names = [_][]const u8{ "string", "number", "identifier", "operator", "delimiter", "symbol" };
    try testing.expectEqual(want_names.len, vocab.kinds.len);
    for (want_names, vocab.kinds) |want, kind| {
        try testing.expectEqualStrings(want, kind.name);
        try testing.expectEqual(tv.tokenClassByName(want).?, kind.class);
        try testing.expectEqual(tv.Origin.inherited, kind.origin);
        try testing.expect(!kind.class_declared);
    }
}

test "preset: programs match the built-in profile samples" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const vocab = (try presetHelper.presetVocabulary(a, &diag));
    const number = kindByName(vocab, "number");
    try testing.expectEqual(@as(?usize, 2), matchEnd(number, "1."));
    try testing.expectEqual(@as(?usize, 3), matchEnd(number, "1.5"));
    try testing.expectEqual(@as(?usize, 6), matchEnd(kindByName(vocab, "string"), "\"a\\\"b\""));
    try testing.expectEqual(@as(?usize, 3), matchEnd(kindByName(vocab, "string"), "'q'"));
    try testing.expectEqual(@as(?usize, 3), matchEnd(kindByName(vocab, "identifier"), "a_b"));
    try testing.expectEqual(@as(?usize, 1), matchEnd(kindByName(vocab, "operator"), "-"));
    try testing.expectEqual(@as(?usize, 1), matchEnd(kindByName(vocab, "delimiter"), "("));
    try testing.expectEqual(@as(?usize, 1), matchEnd(kindByName(vocab, "symbol"), ","));
}

test "loadPreset: UnknownPreset lists extends path" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var diag: ta.Diagnostic = .{};
    try testing.expectError(error.UnknownPreset, loader.loadPreset(load_ctx.LoadCtx.init(&diag, arena.allocator()), "bogus"));
    try testing.expectEqualStrings("bogus", diag.path());
}

fn parseDoc(a: std.mem.Allocator, doc_src: []const u8, diag: *ta.Diagnostic) GrammarError!tv.Declared {
    const doc = try H.testDoc(doc_src);
    defer doc.deinit();
    const r = ta.Reader{ .diag = diag };
    const tokens = (try r.optTable(H.rootNode(doc), .{ .name = "tokens", .path = "tokens" })).?;
    const ctx = LoadCtx{ .r = r, .allocator = a };
    return tv.parseTokensSection(ctx, tokens);
}

const GrammarError = tv.GrammarError;

test "parseTokensSection: kinds, fragments, extends and remove" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const d = try parseDoc(a, "[tokens]\nextends = \"c_family\"\nremove = [\"symbol\"]\nnum = { match = [{ one_or_more = \"0-9\" }], class = \"number\" }\nword = { one_of = \"a-z\" }\n\n[tokens.fragments]\ndigits = { one_or_more = \"0-9\" }\n", &diag);
    try testing.expectEqualStrings("c_family", d.preset_name.?);
    try testing.expectEqual(@as(usize, 1), d.removes.len);
    try testing.expectEqualStrings("symbol", d.removes[0]);
    try testing.expectEqual(@as(usize, 2), d.kinds.len);
    try testing.expectEqualStrings("num", d.kinds[0].name);
    try testing.expectEqual(tv.TokenClass.number, d.kinds[0].class.?);
    try testing.expectEqualStrings("word", d.kinds[1].name);
    try testing.expect(d.kinds[1].class == null);
    try testing.expectEqual(@as(usize, 1), d.frags.len);
    try testing.expectEqualStrings("digits", d.frags[0].name);
}

test "parseTokensSection: UnknownTokenClass" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var diag: ta.Diagnostic = .{};
    try testing.expectError(error.UnknownTokenClass, parseDoc(arena.allocator(), "[tokens]\nk = { one_of = \"a\", class = \"bogus\" }\n", &diag));
    try testing.expectEqualStrings("k.class", diag.path());
}

test "parseTokensSection: match with a part sibling is InvalidTokenSection" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var diag: ta.Diagnostic = .{};
    try testing.expectError(error.InvalidTokenSection, parseDoc(arena.allocator(), "[tokens]\nk = { match = \"a\", text = \"b\" }\n", &diag));
    try testing.expectEqualStrings("k.text", diag.path());
}

test "parseTokensSection: EmptyKindName for a quoted empty key" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var diag: ta.Diagnostic = .{};
    try testing.expectError(error.EmptyKindName, parseDoc(arena.allocator(), "[tokens]\n\"\" = \"x\"\n", &diag));
}

test "resolve: KindClassConflict, ReservedKindName, DuplicateKindName, UnknownRemovedName" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const conflict = tv.Declared{ .preset_name = null, .removes = &.{}, .kinds = &.{.{ .name = "number", .class = .symbol, .part = .{ .one_of = try cs(a, "x") } }}, .frags = &.{} };
    try testing.expectError(error.KindClassConflict, tv.resolveVocabulary(a, null, conflict, &.{}, &diag));
    try testing.expectEqualStrings("number", diag.path());
    diag = .{};
    const reserved = tv.Declared{ .preset_name = null, .removes = &.{}, .kinds = &.{.{ .name = "extends", .class = null, .part = .{ .text = "x" } }}, .frags = &.{} };
    try testing.expectError(error.ReservedKindName, tv.resolveVocabulary(a, null, reserved, &.{}, &diag));
    diag = .{};
    const reserved_remove = tv.Declared{ .preset_name = null, .removes = &.{}, .kinds = &.{.{ .name = "remove", .class = null, .part = .{ .text = "x" } }}, .frags = &.{} };
    try testing.expectError(error.ReservedKindName, tv.resolveVocabulary(a, null, reserved_remove, &.{}, &diag));
    diag = .{};
    const reserved_frags = tv.Declared{ .preset_name = null, .removes = &.{}, .kinds = &.{.{ .name = "fragments", .class = null, .part = .{ .text = "x" } }}, .frags = &.{} };
    try testing.expectError(error.ReservedKindName, tv.resolveVocabulary(a, null, reserved_frags, &.{}, &diag));
    diag = .{};
    const dup = tv.Declared{ .preset_name = null, .removes = &.{}, .kinds = &.{
        .{ .name = "k", .class = null, .part = .{ .text = "x" } },
        .{ .name = "k", .class = null, .part = .{ .text = "y" } },
    }, .frags = &.{} };
    try testing.expectError(error.DuplicateKindName, tv.resolveVocabulary(a, null, dup, &.{}, &diag));
    const base = (try presetHelper.presetVocabulary(a, &diag));
    diag = .{};
    const bad_remove = tv.Declared{ .preset_name = "c_family", .removes = &.{"bogus"}, .kinds = &.{}, .frags = &.{} };
    try testing.expectError(error.UnknownRemovedName, tv.resolveVocabulary(a, &base, bad_remove, &.{}, &diag));
    try testing.expectEqualStrings("bogus", diag.path());
    diag = .{};
    const remove_frag = tv.Declared{ .preset_name = "c_family", .removes = &.{"digits"}, .kinds = &.{}, .frags = &.{} };
    try testing.expectError(error.UnknownRemovedName, tv.resolveVocabulary(a, &base, remove_frag, &.{}, &diag));
    try testing.expectEqualStrings("digits", diag.path());
}

test "resolve: more than 255 kinds is too large" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const kinds = try a.alloc(tv.DeclaredKind, 256);
    for (kinds, 0..) |*slot, i| {
        slot.* = .{ .name = try std.fmt.allocPrint(a, "k{d}", .{i}), .class = null, .part = .{ .text = "x" } };
    }
    var diag: ta.Diagnostic = .{};
    const d = tv.Declared{ .preset_name = null, .removes = &.{}, .kinds = kinds, .frags = &.{} };
    try testing.expectError(error.TokenExpressionTooLarge, tv.resolveVocabulary(a, null, d, &.{}, &diag));
}

test "resolve: extend overrides in place, new kinds first, remove drops" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const base = (try presetHelper.presetVocabulary(a, &diag));
    const d2 = tv.Declared{
        .preset_name = "c_family",
        .removes = &.{"symbol"},
        .kinds = &.{
            .{ .name = "number", .class = null, .part = .{ .one_or_more = try cs(a, "0123456789") } },
            .{ .name = "extra", .class = null, .part = .{ .text = "zz" } },
        },
        .frags = &.{},
    };
    const vocab = try tv.resolveVocabulary(a, &base, d2, &.{}, &diag);
    const want = [_][]const u8{ "extra", "string", "number", "identifier", "operator", "delimiter" };
    try testing.expectEqual(want.len, vocab.kinds.len);
    for (want, vocab.kinds) |w, k| try testing.expectEqualStrings(w, k.name);
    try testing.expectEqual(tv.Origin.declared, kindByName(vocab, "number").origin);
    try testing.expectEqual(tv.Origin.inherited, kindByName(vocab, "string").origin);
    try testing.expectEqual(@as(?usize, 2), matchEnd(kindByName(vocab, "number"), "42"));
}

test "resolve: a fragment override reaches an inherited kind" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const base = (try presetHelper.presetVocabulary(a, &diag));
    const digits_seq = try a.alloc(tp.Part, 2);
    digits_seq[0] = .{ .one_of = try cs(a, "0123456789") };
    digits_seq[1] = .{ .zero_or_more = try cs(a, "0123456789_") };
    const d = tv.Declared{
        .preset_name = "c_family",
        .removes = &.{},
        .kinds = &.{},
        .frags = &.{.{ .name = "digits", .part = .{ .seq = digits_seq } }},
    };
    const vocab = try tv.resolveVocabulary(a, &base, d, &.{}, &diag);
    try testing.expectEqual(@as(?usize, 5), matchEnd(kindByName(vocab, "number"), "1_000"));
}

test "resolve: class derivation (name, finite literal, run, written)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const d = tv.Declared{
        .preset_name = null,
        .removes = &.{},
        .kinds = &.{
            .{ .name = "number", .class = null, .part = .{ .one_or_more = try cs(a, "0123456789") } },
            .{ .name = "foo", .class = null, .part = .{ .one_of = try cs(a, "ab") } },
            .{ .name = "bar", .class = null, .part = .{ .one_or_more = try cs(a, "ab") } },
            .{ .name = "quoted", .class = .string, .part = .{ .text = "x" } },
        },
        .frags = &.{},
    };
    const vocab = try tv.resolveVocabulary(a, null, d, &.{}, &diag);
    try testing.expectEqual(tv.TokenClass.number, kindByName(vocab, "number").class);
    try testing.expectEqual(tv.TokenClass.symbol, kindByName(vocab, "foo").class);
    try testing.expectEqual(tv.TokenClass.identifier, kindByName(vocab, "bar").class);
    const quoted = kindByName(vocab, "quoted");
    try testing.expectEqual(tv.TokenClass.string, quoted.class);
    try testing.expect(quoted.class_declared);
}

test "resolve: implicit keyword kind from unmatched keyword words" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const d = tv.Declared{
        .preset_name = null,
        .removes = &.{},
        .kinds = &.{.{ .name = "ident", .class = .identifier, .part = .{ .seq = &.{ .{ .one_of = try cs(a, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_") }, .{ .zero_or_more = try cs(a, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_0123456789") } } } }},
        .frags = &.{},
    };
    const vocab = try tv.resolveVocabulary(a, null, d, &.{ "-module", "given" }, &diag);
    try testing.expectEqual(@as(usize, 2), vocab.kinds.len);
    const first = vocab.kinds[0];
    try testing.expectEqualStrings("keyword", first.name);
    try testing.expectEqual(tv.TokenClass.keyword, first.class);
    try testing.expectEqual(@as(?usize, 7), matchEnd(first, "-module"));
    try testing.expectEqual(@as(?usize, null), matchEnd(first, "given"));
    const plain = try tv.resolveVocabulary(a, null, d, &.{}, &diag);
    try testing.expectEqual(@as(usize, 1), plain.kinds.len);
}

// ---- tokenize -------------------------------------------

const TokWant = struct { kind: tv.TokenClass, start: usize, end: usize, kind_id: usize };

fn expectTokens(a: std.mem.Allocator, src: []const u8, vocab: *const tv.Vocabulary, kt: ?[]const []const u8, want: []const TokWant) !void {
    const toks = try tv.tokenize(src, vocab, kt, presetComments(), a, null);
    try testing.expectEqual(want.len, toks.len);
    for (want, toks) |w, tok| {
        try testing.expectEqual(w.kind, tok.kind);
        try testing.expectEqual(w.start, tok.start);
        try testing.expectEqual(w.end, tok.end);
        try testing.expectEqual(w.kind_id, tok.kind_id);
    }
}

test "tokenize: preset sample covers identifier, string escapes, classes" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const vocab = (try presetHelper.presetVocabulary(a, &diag));
    try expectTokens(a, "fn add() { return \"a\\\"b\"; } + ;", &vocab, null, &.{
        .{ .kind = .identifier, .start = 0, .end = 2, .kind_id = 2 },
        .{ .kind = .identifier, .start = 3, .end = 6, .kind_id = 2 },
        .{ .kind = .delimiter, .start = 6, .end = 7, .kind_id = 4 },
        .{ .kind = .delimiter, .start = 7, .end = 8, .kind_id = 4 },
        .{ .kind = .delimiter, .start = 9, .end = 10, .kind_id = 4 },
        .{ .kind = .identifier, .start = 11, .end = 17, .kind_id = 2 },
        .{ .kind = .string, .start = 18, .end = 24, .kind_id = 0 },
        .{ .kind = .symbol, .start = 24, .end = 25, .kind_id = 5 },
        .{ .kind = .delimiter, .start = 26, .end = 27, .kind_id = 4 },
        .{ .kind = .operator, .start = 28, .end = 29, .kind_id = 3 },
        .{ .kind = .symbol, .start = 30, .end = 31, .kind_id = 5 },
    });
}

test "tokenize: numbers keep the built-in fraction rule" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const vocab = (try presetHelper.presetVocabulary(a, &diag));
    try expectTokens(a, "1. 1.5e3 0x1F", &vocab, null, &.{
        .{ .kind = .number, .start = 0, .end = 2, .kind_id = 1 },
        .{ .kind = .number, .start = 3, .end = 6, .kind_id = 1 },
        .{ .kind = .identifier, .start = 6, .end = 8, .kind_id = 2 },
        .{ .kind = .number, .start = 9, .end = 10, .kind_id = 1 },
        .{ .kind = .identifier, .start = 10, .end = 13, .kind_id = 2 },
    });
}

test "tokenize: unclosed string runs to EOF; multiline span keeps positions" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const vocab = (try presetHelper.presetVocabulary(a, &diag));
    try expectTokens(a, "\"open", &vocab, null, &.{
        .{ .kind = .string, .start = 0, .end = 5, .kind_id = 0 },
    });
    const toks = try tv.tokenize("\"a\nb\" x", &vocab, null, presetComments(), a, null);
    try testing.expectEqual(@as(usize, 2), toks.len);
    try testing.expectEqual(@as(usize, 5), toks[0].end);
    try testing.expectEqual(@as(usize, 2), toks[1].line);
    try testing.expectEqual(@as(usize, 3), toks[1].col);
    try testing.expectEqual(@as(usize, 6), toks[1].start);
}

test "tokenize: comments, skipped bytes and the keyword overlay" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const vocab = (try presetHelper.presetVocabulary(a, &diag));
    try expectTokens(a, "// hi\nx", &vocab, null, &.{
        .{ .kind = .comment, .start = 0, .end = 5, .kind_id = 0 },
        .{ .kind = .newline, .start = 5, .end = 6, .kind_id = 0 },
        .{ .kind = .identifier, .start = 6, .end = 7, .kind_id = 2 },
    });
    try expectTokens(a, "$x", &vocab, null, &.{
        .{ .kind = .identifier, .start = 1, .end = 2, .kind_id = 2 },
    });
    var stats_toks = try tv.tokenize("fn x", &vocab, &.{"fn"}, presetComments(), a, null);
    try testing.expectEqual(tv.TokenClass.keyword, stats_toks[0].kind);
    stats_toks = try tv.tokenize("fn x", &vocab, null, presetComments(), a, null);
    try testing.expectEqual(tv.TokenClass.identifier, stats_toks[0].kind);
}

test "tokenize: custom vocabulary (multi-char operators, sigil)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const alpha = try cs(a, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_");
    const alpha_num = try cs(a, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_0123456789");
    const sigil_seq = try a.alloc(tp.Part, 2);
    sigil_seq[0] = .{ .text = "$" };
    sigil_seq[1] = .{ .seq = &.{ .{ .one_of = alpha }, .{ .zero_or_more = alpha_num } } };
    const d = tv.Declared{
        .preset_name = null,
        .removes = &.{},
        .kinds = &.{
            .{ .name = "ident", .class = .identifier, .part = .{ .seq = &.{ .{ .one_of = alpha }, .{ .zero_or_more = alpha_num } } } },
            .{ .name = "op", .class = .symbol, .part = .{ .choice = &.{ &.{.{ .text = "->" }}, &.{.{ .text = "<<-" }}, &.{.{ .text = "+" }} } } },
            .{ .name = "sigil", .class = .symbol, .part = .{ .seq = sigil_seq } },
        },
        .frags = &.{},
    };
    const vocab = try tv.resolveVocabulary(a, null, d, &.{}, &diag);
    try expectTokens(a, "$foo -> <<-", &vocab, null, &.{
        .{ .kind = .symbol, .start = 0, .end = 4, .kind_id = 2 },
        .{ .kind = .symbol, .start = 5, .end = 7, .kind_id = 1 },
        .{ .kind = .symbol, .start = 8, .end = 11, .kind_id = 1 },
    });
}

// ---- linear counter gate -----------------------------------------

fn collectAll(a: std.mem.Allocator, dir_path: []const u8, out: *std.ArrayList([]const u8)) !void {
    var dir = std.Io.Dir.cwd().openDir(std.testing.io, dir_path, .{ .iterate = true }) catch return;
    defer dir.close(std.testing.io);
    var it = dir.iterate();
    while (try it.next(std.testing.io)) |entry| {
        const path = try std.fmt.allocPrint(a, "{s}/{s}", .{ dir_path, entry.name });
        switch (entry.kind) {
            .directory => try collectAll(a, path, out),
            .file => try out.append(a, path),
            else => {},
        }
    }
}

fn readFile(a: std.mem.Allocator, path: []const u8) ![]const u8 {
    const file = try std.Io.Dir.cwd().openFile(std.testing.io, path, .{});
    defer file.close(std.testing.io);
    var buf: [8192]u8 = undefined;
    var reader = file.reader(std.testing.io, &buf);
    return reader.interface.allocRemaining(a, .limited(16 * 1024 * 1024));
}

/// The stated constant of the linear counter gate: for the
/// Preset and every shipped grammar's resolved vocabulary, bytes
/// examined stay within this multiple of the input length on their
/// fixtures.
const counter_c: usize = 16;

test "counter gate: preset bytes examined are linear on the corpus" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const vocab = (try presetHelper.presetVocabulary(a, &diag));
    var files: std.ArrayList([]const u8) = .empty;
    try collectAll(a, "src", &files);
    try collectAll(a, "tests/fixtures", &files);
    try collectAll(a, "examples", &files);
    try collectAll(a, "docs", &files);
    var checked: usize = 0;
    var max_ratio: usize = 0;
    for (files.items) |path| {
        const is_src_zig = std.mem.startsWith(u8, path, "src/") and std.mem.endsWith(u8, path, ".zig");
        if (!is_src_zig and !std.mem.startsWith(u8, path, "tests/fixtures/") and !std.mem.startsWith(u8, path, "examples/") and !std.mem.startsWith(u8, path, "docs/")) continue;
        const bytes = try readFile(a, path);
        var stats: rec.Stats = .{};
        _ = try tv.tokenize(bytes, &vocab, null, presetComments(), a, &stats);
        const n = @max(bytes.len, 1);
        if (stats.bytes_examined / n > max_ratio) max_ratio = stats.bytes_examined / n;
        try testing.expect(stats.bytes_examined <= counter_c * n);
        checked += 1;
    }
    std.debug.print("counter gate preset: {d} files, max bytes/len ratio {d} (c = {d})\n", .{ checked, max_ratio, counter_c });
    try testing.expect(checked > 300);
}

test "counter gate: every shipped grammar is linear through its resolved vocabulary" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var grammars: std.ArrayList([]const u8) = .empty;
    try collectAll(a, "examples/grammars", &grammars);
    try grammars.append(a, "tests/features/gherkin.toml");
    var corpus: std.ArrayList([]const u8) = .empty;
    try collectAll(a, "tests/fixtures", &corpus);
    try collectAll(a, "examples", &corpus);
    var expected: usize = 0;
    for (grammars.items) |gpath| {
        if (std.mem.endsWith(u8, gpath, ".toml")) expected += 1;
    }
    var checked: usize = 0;
    for (grammars.items) |gpath| {
        if (!std.mem.endsWith(u8, gpath, ".toml")) continue;
        const gsrc = try readFile(a, gpath);
        const grammar = try parseGrammar(gsrc, a);
        var fixture: []const u8 = "src/main.zig";
        outer: for (corpus.items) |candidate| {
            for (grammar.extensions) |ext| {
                if (std.mem.endsWith(u8, candidate, ext)) {
                    fixture = candidate;
                    break :outer;
                }
            }
        }
        const bytes = try readFile(a, fixture);
        var stats: rec.Stats = .{};
        _ = try tv.tokenize(bytes, &grammar.tokens, grammar.keyword_table, grammar.comments, a, &stats);
        const n = @max(bytes.len, 1);
        try testing.expect(stats.bytes_examined <= counter_c * n);
        checked += 1;
    }
    std.debug.print("counter gate shipped grammars: {d} checked (c = {d})\n", .{ checked, counter_c });
    try testing.expect(checked > 0);
    try testing.expectEqual(expected, checked);
}

// C1 worst case, stated: for a run of length N that no `!`
// terminates, with a byte-at-a-time consumer kind also in the
// vocabulary, bytes_examined stays within (N^2/2, N^2 + 2N] and
// more than triples when N doubles - the documented quadratic
// bound for this shape (docs/grammar-dsl.md, "Complexity").
test "counter gate: adversarial failing attempt scans far (C1 worst case)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const lower = try cs(a, "abcdefghijklmnopqrstuvwxyz");
    const runbang_seq = try a.alloc(tp.Part, 2);
    runbang_seq[0] = .{ .one_or_more = lower };
    runbang_seq[1] = .{ .text = "!" };
    const run64 = try a.alloc(u8, 64);
    @memset(run64, 'a');
    const run128 = try a.alloc(u8, 128);
    @memset(run128, 'a');
    // The byte-at-a-time consumer (one_of letter): runbang rescans
    // the run at every position, O(N^2) bytes examined.
    const d2 = tv.Declared{
        .preset_name = null,
        .removes = &.{},
        .kinds = &.{
            .{ .name = "runbang", .class = null, .part = .{ .seq = runbang_seq } },
            .{ .name = "letter", .class = null, .part = .{ .one_of = lower } },
        },
        .frags = &.{},
    };
    const vocab2 = try tv.resolveVocabulary(a, null, d2, &.{}, &diag);
    var s64: rec.Stats = .{};
    const toks = try tv.tokenize(run64, &vocab2, null, types.CommentConfig.none, a, &s64);
    try testing.expectEqual(@as(usize, 64), toks.len);
    try testing.expectEqual(@as(usize, 128), s64.attempts);
    // Quadratic witness: runbang rescans sum_{p}(64-p) bytes alone.
    try testing.expect(s64.bytes_examined > 64 * 64 / 2);
    try testing.expect(s64.bytes_examined < 64 * 64 + 2 * 64);
    var s128: rec.Stats = .{};
    _ = try tv.tokenize(run128, &vocab2, null, types.CommentConfig.none, a, &s128);
    try testing.expect(s128.bytes_examined > 3 * s64.bytes_examined);
}

test "preset text printed in docs/grammar-dsl.md matches the shipped Preset file" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const doc = try readFile(a, "docs/grammar-dsl.md");
    const start_marker = "<!-- preset:c_family:start -->";
    const end_marker = "<!-- preset:c_family:end -->";
    const s = std.mem.indexOf(u8, doc, start_marker) orelse return error.MissingPresetMarkers;
    const e = std.mem.indexOf(u8, doc, end_marker) orelse return error.MissingPresetMarkers;
    const block = doc[s + start_marker.len .. e];
    const fence_open = std.mem.indexOf(u8, block, "```toml\n") orelse return error.MissingPresetMarkers;
    const fence_close = std.mem.indexOf(u8, block[fence_open + "```toml\n".len ..], "\n```") orelse return error.MissingPresetMarkers;
    const printed = std.mem.trim(u8, block[fence_open + "```toml\n".len .. fence_open + "```toml\n".len + fence_close], " \t\r\n");
    const shipped = try readFile(a, "src/grammar/presets/c_family.toml");
    try testing.expectEqualStrings(std.mem.trim(u8, shipped, " \t\r\n"), printed);
}

test "dispatch: no kind is dispatched on a continuation byte" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\[language]
        \\name = "t"
        \\[tokens]
        \\extends = "c_family"
        \\[tokens.fragments]
        \\ident_first = { one_of = "a-zA-Z_α-ω" }
        \\ident_rest = { zero_or_more = "a-zA-Z0-9_α-ω" }
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$x:IDENTIFIER"]
        \\
    ;
    const g = try parseGrammar(src, a);
    var byte: usize = 0x80;
    while (byte <= 0xBF) : (byte += 1) {
        for (g.tokens.kinds, 0..) |_, idx| {
            try testing.expect(!g.tokens.dispatch.has(@intCast(byte), idx));
        }
    }
}

test "tokenize: unclaimed input advances one code point or one ill-formed subsequence" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: ta.Diagnostic = .{};
    const vocab = try presetHelper.presetVocabulary(a, &diag);
    // `é` (2 bytes), `→` (3 bytes) and the ill-formed `e2 84` are unclaimed by the Preset.
    const source = "a \xc3\xa9 b \xe2\x86\x92 c \xe2\x84 d";
    const toks = try tv.tokenize(source, &vocab, null, presetComments(), a, null);
    try testing.expectEqual(@as(usize, 4), toks.len);
    const starts = [_]usize{ 0, 5, 11, 16 };
    for (toks, starts) |t, s| {
        try testing.expectEqual(s, t.start);
        try testing.expectEqual(s + 1, t.end);
    }
}
