const loader = @import("loader.zig");
const merge_ref = @import("merge_reference_test_helpers.zig");
const minish = @import("minish");
const model = @import("grammar_model_test_helpers.zig");
const parseGrammar = @import("loader_test_helpers.zig").parseGrammar;
const std = @import("std");
const testing = std.testing;
const token_vocab = @import("token_vocab.zig");
const types = @import("types.zig");
const gen = minish.gen;
const LoadCtx = @import("load_ctx.zig").LoadCtx;
const ta = @import("toml_access.zig");

/// What the generated `[brackets]` section is.
const BracketsPick = enum {
    /// No `[brackets]` section: the Preset's pairs.
    absent,
    /// Own pairs, no `extends`.
    no_extends,
    /// `extends` plus a new pair.
    new_pair,
    /// `extends` plus a pair with a Preset pair's name.
    override,
    /// `extends` plus `remove` of a Preset pair.
    remove,
};

/// The generated `[tokens]`, `[tokens.fragments]`, `[comments]` and
/// `[brackets]` sections, drawn over the Preset's names.
const OverlayModel = struct {
    extending: bool,
    remove_symbol: bool,
    new_word: bool,
    override_number: bool,
    override_digits: bool,
    comments_present: bool,
    comments_line: bool,
    comments_kinds: bool,
    comments_block_open: bool,
    comments_block_close: bool,
    brackets: BracketsPick,
};

const overlay_gen = gen.structure(OverlayModel, .{
    .extending = gen.boolean(),
    .remove_symbol = gen.boolean(),
    .new_word = gen.boolean(),
    .override_number = gen.boolean(),
    .override_digits = gen.boolean(),
    .comments_present = gen.boolean(),
    .comments_line = gen.boolean(),
    .comments_kinds = gen.boolean(),
    .comments_block_open = gen.boolean(),
    .comments_block_close = gen.boolean(),
    .brackets = gen.enumValue(BracketsPick),
});

/// `remove` is written only with `extends`: without it the section is a load
/// error in both paths (pinned by the scenarios and Property 3), and the
/// cases spent there would not compare a loaded result.
fn writesRemove(m: OverlayModel) bool {
    return m.remove_symbol and m.extending;
}

/// Does the rendered grammar have a `[comments.kinds]` table with `doc`? The
/// Preset's comments, used when the section is absent, declare no kinds.
fn hasDocKind(m: OverlayModel) bool {
    return m.comments_present and m.comments_kinds;
}

/// Does the resolved pair set keep a pair named `square`?
fn hasSquare(m: OverlayModel) bool {
    return m.brackets != .remove;
}

fn renderTokens(w: *std.Io.Writer, m: OverlayModel) !void {
    try w.writeAll("[tokens]\n");
    if (m.extending) try w.writeAll("extends = \"c_family\"\n");
    if (writesRemove(m)) try w.writeAll("remove = [\"symbol\"]\n");
    if (m.new_word) try w.writeAll("word = { one_or_more = \"a-z\" }\n");
    if (m.override_number) try w.writeAll("number = { one_or_more = \"0-9\" }\n");
    if (m.override_digits) try w.writeAll("\n[tokens.fragments]\ndigits = { one_or_more = \"0-9_\" }\n");
    try w.writeAll("\n");
}

fn renderComments(w: *std.Io.Writer, m: OverlayModel) !void {
    if (!m.comments_present) return;
    try w.writeAll("[comments]\n");
    if (m.comments_line) try w.writeAll("line = [\"#\"]\n");
    if (m.comments_block_open) try w.writeAll("block_open = \"/*\"\n");
    if (m.comments_block_close) try w.writeAll("block_close = \"*/\"\n");
    if (m.comments_kinds) try w.writeAll("\n[comments.kinds]\ndoc = [\"##\"]\n");
    try w.writeAll("\n");
}

fn renderBrackets(w: *std.Io.Writer, m: OverlayModel) !void {
    switch (m.brackets) {
        .absent => {},
        .no_extends => try w.writeAll("[brackets]\nsquare = { open = \"[\", close = \"]\" }\nangle = { open = \"<\", close = \">\" }\n\n"),
        .new_pair => try w.writeAll("[brackets]\nextends = \"c_family\"\nangle = { open = \"<\", close = \">\" }\n\n"),
        .override => try w.writeAll("[brackets]\nextends = \"c_family\"\nsquare = { open = \"<:\", close = \":>\" }\n\n"),
        .remove => try w.writeAll("[brackets]\nextends = \"c_family\"\nremove = [\"square\"]\n\n"),
    }
}

fn renderOverlay(a: std.mem.Allocator, m: OverlayModel) ![]const u8 {
    var aw: std.Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    try renderTokens(w, m);
    try renderComments(w, m);
    try renderBrackets(w, m);
    return aw.toOwnedSlice();
}

const Case = struct {
    grammar: model.GrammarModel,
    overlay: OverlayModel,
};

const case_gen = gen.structure(Case, .{
    .grammar = model.grammar_model_gen,
    .overlay = overlay_gen,
});

/// Replaces the one occurrence of `needle` in `text` with `replacement`.
fn replaceOnce(a: std.mem.Allocator, text: []const u8, needle: []const u8, replacement: []const u8) ![]const u8 {
    const at = std.mem.indexOf(u8, text, needle) orelse return error.SectionNotRendered;
    return std.mem.concat(a, u8, &.{ text[0..at], replacement, text[at + needle.len ..] });
}

/// The grammar text of a case: the generated grammar with its fixed
/// `[comments]` and `[brackets]` sections replaced by the overlay's sections.
/// A pattern that names the `doc` comment kind or the `square` pair drops
/// that reference when the overlay has neither.
fn caseText(a: std.mem.Allocator, c: Case) ![]const u8 {
    var g = c.grammar;
    if (!hasDocKind(c.overlay)) g.with_leading_comment = false;
    if (!hasSquare(c.overlay) and g.count_nest == .list) g.count_nest = .all;
    const base = try model.renderGrammar(a, g);
    const without_comments = try replaceOnce(a, base, model.comments_section, "");
    const without_brackets = try replaceOnce(a, without_comments, model.brackets_section, "");
    return std.mem.concat(a, u8, &.{ without_brackets, try renderOverlay(a, c.overlay) });
}

const Reference = struct {
    vocab: token_vocab.Vocabulary,
    comments: types.CommentConfig,
    pairs: []const types.BracketPair,
};

/// The old path: the frozen readers over the same text (no patterns needed).
fn referenceLoad(a: std.mem.Allocator, source: []const u8) !Reference {
    var diag: ta.Diagnostic = .{};
    const ctx = LoadCtx.init(&diag, a);
    const doc = try ta.parseDocument(a, source);
    const root = ta.Node.wrap(doc.root);
    const preset_vocab = try merge_ref.loadPreset(a, "c_family", &diag);
    var vocab = preset_vocab;
    if (try ctx.r.optTable(root, .{ .name = "tokens", .path = "tokens" })) |tokens_node| {
        const declared = try token_vocab.parseTokensSection(ctx, tokens_node);
        var base = preset_vocab;
        vocab = try merge_ref.resolveVocabulary(a, &base, declared, &model.keyword_words, &diag);
    }
    const comments = try merge_ref.parseCommentsSection(ctx, root, &vocab);
    const pairs = try merge_ref.bracketsResolve(ctx, root);
    return .{ .vocab = vocab, .comments = comments, .pairs = pairs };
}

/// Does the frozen path load the case? Coverage predicates count on it, so a
/// counter is a count of compared cases, never of skipped ones.
fn referenceLoads(c: Case) bool {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const text = caseText(a, c) catch return false;
    _ = referenceLoad(a, text) catch return false;
    return true;
}

fn loadedKindNew(c: Case) bool {
    return c.overlay.extending and c.overlay.new_word and referenceLoads(c);
}
fn loadedKindOverride(c: Case) bool {
    return c.overlay.extending and c.overlay.override_number and referenceLoads(c);
}
fn loadedKindRemoved(c: Case) bool {
    return writesRemove(c.overlay) and referenceLoads(c);
}
fn loadedKindNoExtends(c: Case) bool {
    return !c.overlay.extending and referenceLoads(c);
}
fn loadedFragmentOverride(c: Case) bool {
    return c.overlay.extending and c.overlay.override_digits and referenceLoads(c);
}
fn loadedPairsAbsent(c: Case) bool {
    return c.overlay.brackets == .absent and referenceLoads(c);
}
fn loadedPairNew(c: Case) bool {
    return c.overlay.brackets == .new_pair and referenceLoads(c);
}
fn loadedPairOverride(c: Case) bool {
    return c.overlay.brackets == .override and referenceLoads(c);
}
fn loadedPairRemoved(c: Case) bool {
    return c.overlay.brackets == .remove and referenceLoads(c);
}
fn loadedPairsNoExtends(c: Case) bool {
    return c.overlay.brackets == .no_extends and referenceLoads(c);
}
fn loadedCommentsAbsent(c: Case) bool {
    return !c.overlay.comments_present and referenceLoads(c);
}
fn loadedCommentsPresent(c: Case) bool {
    return c.overlay.comments_present and referenceLoads(c);
}

/// Fragments compare as a set by name (their order is what the one merge rule
/// changes).
fn expectFragmentSet(new: []const token_vocab.NamedPart, old: []const token_vocab.NamedPart) !void {
    try testing.expectEqual(old.len, new.len);
    for (old) |o| {
        var found = false;
        for (new) |n| {
            if (std.mem.eql(u8, n.name, o.name)) {
                found = true;
                try testing.expect(types.deepEql(@TypeOf(o.part), n.part, o.part));
            }
        }
        try testing.expect(found);
    }
}

const num_runs = 200;

// Feature: named-collection-merge, Property 4: Grammars that load today load the same
test "property: grammars that load today load the same" {
    var coverage = [_]minish.Coverage(Case){
        .{ .label = "loaded", .predicate = referenceLoads },
        .{ .label = "kind new", .predicate = loadedKindNew },
        .{ .label = "kind override", .predicate = loadedKindOverride },
        .{ .label = "kind removed", .predicate = loadedKindRemoved },
        .{ .label = "kinds no extends", .predicate = loadedKindNoExtends },
        .{ .label = "fragment override", .predicate = loadedFragmentOverride },
        .{ .label = "pairs absent", .predicate = loadedPairsAbsent },
        .{ .label = "pair new", .predicate = loadedPairNew },
        .{ .label = "pair override", .predicate = loadedPairOverride },
        .{ .label = "pair removed", .predicate = loadedPairRemoved },
        .{ .label = "pairs no extends", .predicate = loadedPairsNoExtends },
        .{ .label = "comments absent", .predicate = loadedCommentsAbsent },
        .{ .label = "comments present", .predicate = loadedCommentsPresent },
    };
    try minish.checkWithCoverage(testing.allocator, case_gen, struct {
        fn prop(c: Case) !void {
            var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena_state.deinit();
            const a = arena_state.allocator();
            const text = try caseText(a, c);
            const reference = referenceLoad(a, text) catch {
                // A text the frozen path rejects is rejected by the new one too.
                if (parseGrammar(text, a)) |_| return error.NewPathLoadsRejectedText else |_| return;
            };
            const loaded = try parseGrammar(text, a);
            if (!types.deepEql([]const token_vocab.Kind, loaded.tokens.kinds, reference.vocab.kinds)) {
                std.debug.print("DIFF vocab ({d} vs {d}) overlay:\n{s}\nnew:", .{ loaded.tokens.kinds.len, reference.vocab.kinds.len, try renderOverlay(a, c.overlay) });
                for (loaded.tokens.kinds) |k| std.debug.print(" {s}", .{k.name});
                std.debug.print("\nold:", .{});
                for (reference.vocab.kinds) |k| std.debug.print(" {s}", .{k.name});
                std.debug.print("\n", .{});
                return error.VocabDiffers;
            }
            expectFragmentSet(loaded.tokens.frags, reference.vocab.frags) catch |err| {
                std.debug.print("DIFF frags ({d} vs {d})\n", .{ loaded.tokens.frags.len, reference.vocab.frags.len });
                return err;
            };
            if (!types.deepEql(types.CommentConfig, loaded.comments, reference.comments)) {
                std.debug.print("DIFF comments overlay:\n{s}\n", .{try renderOverlay(a, c.overlay)});
                return error.CommentsDiffer;
            }
            if (!types.deepEql([]const types.BracketPair, loaded.brackets, reference.pairs)) {
                std.debug.print("DIFF pairs ({d} vs {d}) overlay:\n{s}\n", .{ loaded.brackets.len, reference.pairs.len, try renderOverlay(a, c.overlay) });
                return error.PairsDiffer;
            }
        }
    }.prop, &coverage, .{ .num_runs = num_runs });
    for (coverage) |category| {
        if (category.hits == 0) std.debug.print("no hit for {s}\n", .{category.label});
        try testing.expect(category.hits > 0);
    }
    // A clear majority of the cases is compared, so skipping a rejected text
    // cannot make the property vacuous.
    try testing.expect(coverage[0].hits * 5 >= num_runs * 3);
}

test "loader: a grammar with its own [tokens], [comments] and [brackets] parses no Preset" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const own =
        \\[tokens]
        \\identifier = { one_or_more = "a-z" }
        \\[comments]
        \\line = ["#"]
        \\[brackets]
        \\paren = { open = "(", close = ")" }
        \\[[patterns]]
        \\type = "x"
        \\sequence = ["identifier"]
        \\
    ;
    var diag: ta.Diagnostic = .{};
    var parses: usize = 99;
    _ = try loader.parseGrammarCounting(own, a, &diag, &parses);
    try testing.expectEqual(@as(usize, 0), parses);
    // Each section that needs the Preset shares one parse.
    const inherits =
        \\[brackets]
        \\extends = "c_family"
        \\[[patterns]]
        \\type = "x"
        \\sequence = ["identifier"]
        \\
    ;
    _ = try loader.parseGrammarCounting(inherits, a, &diag, &parses);
    try testing.expectEqual(@as(usize, 1), parses);
}
