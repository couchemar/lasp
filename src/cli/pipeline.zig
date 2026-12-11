const cli = @import("args.zig");
const diagnostics = @import("diagnostics.zig");
const std = @import("std");
const fatalError = diagnostics.fatalError;
const selectorErrorMessage = diagnostics.selectorErrorMessage;
const grammar_set = @import("grammar_set.zig");
const source_reader = @import("source.zig");
const LoadedGrammar = grammar_set.LoadedGrammar;
const loader = @import("../grammar/loader.zig");
const Token = tokenizer.Token;
const engine = @import("../parser/engine.zig");
const events = @import("../parser/events.zig");
const query_filter = @import("../query/filter.zig");
const query_parser = @import("../query/parser.zig");
const tokenizer = @import("../parser/tokenizer.zig");

/// What `loadInputs` does when no grammar applies to the target.
pub const GrammarPolicy = enum { raw_tokens_if_none, require_grammar };

pub const Inputs = struct {
    source: []const u8,
    /// One element for an explicit `-g`; the matching default grammars
    /// otherwise. Empty only under `.raw_tokens_if_none`.
    grammars: []const LoadedGrammar,
};

/// The single owner of step order for single-target commands: both explicit
/// arms (a grammar file or a grammar directory) read the source first, then
/// load the grammar set; the default search resolves grammars first (a
/// malformed default is fatal), then `require_grammar` is checked, then the
/// source is read.
pub fn loadInputs(io: std.Io, allocator: std.mem.Allocator, parsed: cli.ParsedArgs, policy: GrammarPolicy) !Inputs {
    if (parsed.grammar) |g| {
        switch (g) {
            .file => |gp| {
                const source = source_reader.readOrFatal(source_reader.readSourceOrStdin, io, allocator, parsed.target_path);
                const lg = try grammar_set.loadGrammarFile(io, allocator, gp, gp);
                const one = try allocator.alloc(LoadedGrammar, 1);
                one[0] = lg;
                return .{ .source = source, .grammars = one };
            },
            .dir => |d| return loadExplicitSet(io, allocator, d, parsed.target_path),
        }
    }
    const set = try grammar_set.resolveDefaultGrammars(io, allocator, parsed.target_path);
    if (set.len == 0 and policy == .require_grammar) {
        fatalError("{s} command requires --grammar/-g flag", .{@tagName(parsed.command)});
    }
    const source = source_reader.readOrFatal(source_reader.readSourceOrStdin, io, allocator, parsed.target_path);
    return .{ .source = source, .grammars = set };
}

/// The Explicit_Set: every grammar of `--grammar-dir` runs on a single target,
/// with no `extensions` gate (the user chose the set). The source is read first
/// so a missing target file is reported before a missing grammar directory.
fn loadExplicitSet(
    io: std.Io,
    allocator: std.mem.Allocator,
    dir: []const u8,
    target_path: []const u8,
) !Inputs {
    const source = source_reader.readOrFatal(source_reader.readSourceOrStdin, io, allocator, target_path);
    const set = grammar_set.loadGrammarsFromDir(io, allocator, dir) catch {
        fatalError("grammar directory not found: {s}", .{dir});
    };
    if (set.len == 0) fatalError("no grammars found in {s}", .{dir});
    return .{ .source = source, .grammars = set };
}

/// Grammars for `parse-dir`: `--grammar-dir` (any load error is fatal), else
/// the default dir (absent is an empty set).
pub fn loadDirGrammars(io: std.Io, allocator: std.mem.Allocator, grammar_dir: ?[]const u8) ![]LoadedGrammar {
    if (grammar_dir) |gdir| {
        return grammar_set.loadGrammarsFromDir(io, allocator, gdir) catch {
            fatalError("grammar directory not found: {s}", .{gdir});
        };
    }
    return grammar_set.loadDefaultGrammars(io, allocator);
}

/// The one Grammar_Tokenizer call: the token stream the engine consumes for
/// this grammar (vocabulary when the grammar declares `[tokens]`, else the
/// keyword table; both with the grammar's `[comments]`).
pub fn grammarTokens(allocator: std.mem.Allocator, lg: LoadedGrammar, source: []const u8) ![]Token {
    const grammar = lg.grammar;
    return if (grammar.tokens) |vocab|
        try tokenizer.tokenizeWithVocab(source, vocab, grammar.keyword_table, grammar.comments, allocator)
    else
        try tokenizer.tokenize(source, grammar.keyword_table, grammar.comments, allocator);
}

/// The resolved output name of each token (decision D6), one per token.
pub fn tokenNames(allocator: std.mem.Allocator, lg: LoadedGrammar, tokens: []const Token) ![]const []const u8 {
    const names = try allocator.alloc([]const u8, tokens.len);
    for (tokens, 0..) |tok, i| names[i] = loader.tokenTypeName(lg.grammar, tok);
    return names;
}

pub const TokenSelection = struct { tokens: []const Token, names: []const []const u8 };
/// The `--node` filter for a token stream: keep the tokens whose resolved type
/// name equals the filter, case-insensitively, names and tokens in step. With
/// no filter the stream is returned unchanged. The one selection function for
/// every `--tokens` path, with or without a grammar.
pub fn selectTokens(allocator: std.mem.Allocator, tokens: []const Token, names: []const []const u8, filter: ?[]const u8) !TokenSelection {
    const want = filter orelse return .{ .tokens = tokens, .names = names };
    var kept: std.ArrayList(Token) = .empty;
    var kept_names: std.ArrayList([]const u8) = .empty;
    for (tokens, names) |tok, name| {
        if (std.ascii.eqlIgnoreCase(name, want)) {
            try kept.append(allocator, tok);
            try kept_names.append(allocator, name);
        }
    }
    return .{ .tokens = try kept.toOwnedSlice(allocator), .names = try kept_names.toOwnedSlice(allocator) };
}
/// The output-shaping options shared by `parseEvents` and `parseTokens`.
pub const ParseOptions = struct {
    node_filter: ?[]const u8 = null,
    alternatives: bool = false,
    resemble: bool = false,
};

/// Source + compiled grammar to structural events: tokenize (vocabulary when
/// the grammar declares `[tokens]`), then `parseTokens`.
pub fn parseEvents(
    allocator: std.mem.Allocator,
    lg: LoadedGrammar,
    source: []const u8,
    opts: ParseOptions,
) ![]events.StructuralEvent {
    const tokens = try grammarTokens(allocator, lg, source);
    return parseTokens(allocator, lg, source, tokens, opts);
}

/// Tokens + compiled grammar to structural events: `engine.parse`, then the
/// case-insensitive `--node` filter. Callers that already tokenized (the
/// Regions_Command reuses the tokens for events, opaque bytes and comments)
/// call this directly so one token stream feeds every consumer.
pub fn parseTokens(
    allocator: std.mem.Allocator,
    lg: LoadedGrammar,
    source: []const u8,
    tokens: []const Token,
    opts: ParseOptions,
) ![]events.StructuralEvent {
    const grammar = lg.grammar;
    // --resemble implies collecting alternatives so resemblance candidates are
    // surfaced through the alternatives path.
    const collect_alternatives = opts.alternatives or opts.resemble;
    var structural_events = try engine.parse(.{ .automaton = lg.automaton, .tokens = tokens, .source = source, .patterns = grammar.patterns, .vocab = grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = opts.resemble, .collect_alternatives = collect_alternatives }, allocator);

    if (opts.node_filter) |filter| {
        var filtered_events: std.ArrayList(events.StructuralEvent) = .empty;
        defer filtered_events.deinit(allocator);
        for (structural_events) |event| {
            if (std.ascii.eqlIgnoreCase(event.type_name, filter)) {
                try filtered_events.append(allocator, event);
            }
        }
        structural_events = try filtered_events.toOwnedSlice(allocator);
    }
    return structural_events;
}

pub fn parseSelectorOrFatal(allocator: std.mem.Allocator, selector: ?[]const u8) query_filter.QueryFilter {
    const text = selector orelse {
        fatalError("query command requires a selector string", .{});
    };
    return query_parser.parse(text, allocator) catch |err| {
        const msg: []const u8 = selectorErrorMessage(err);
        fatalError("{s}", .{msg});
    };
}

pub fn rejectNamesOnlyMulti(parsed: cli.ParsedArgs, grammar_count: usize) void {
    if (parsed.flags.names_only and grammar_count > 1) {
        fatalError("--names-only requires a single grammar (pass -g/--grammar)", .{});
    }
}

/// A flag the command accepts only when a grammar applies (`needs_grammar` in
/// `command_specs`) is a usage error when no grammar was found at all, for
/// single-file and directory targets alike.
pub fn rejectFlagsWithoutGrammar(parsed: cli.ParsedArgs, grammar_count: usize) void {
    if (grammar_count > 0) return;
    var buf: [256]u8 = undefined;
    if (cli.ignoredWithoutGrammar(parsed, &buf)) |msg| fatalError("{s}", .{msg});
}

/// Orders `paths` in byte order (`std.mem.lessThan`), the one place that
/// decides the `parse-dir` file order.
pub fn sortDirPaths(paths: [][]const u8) void {
    std.mem.sort([]const u8, paths, {}, grammar_set.byteLessThan);
}

/// Walks `root` and returns the relative paths of its regular files, ordered
/// by `sortDirPaths`. The only caller of the directory walker for `parse-dir`.
pub fn collectDirFiles(io: std.Io, allocator: std.mem.Allocator, root: std.Io.Dir, target_path: []const u8) ![][]const u8 {
    var paths: std.ArrayList([]const u8) = .empty;
    var walker = root.walk(allocator) catch {
        fatalError("directory not found: {s}", .{target_path});
    };
    defer walker.deinit();
    while (walker.next(io) catch null) |entry| {
        if (entry.kind != .file) continue;
        // The walker reuses its path buffer on the next `next()` call, so the
        // list must own its strings.
        try paths.append(allocator, try allocator.dupe(u8, entry.path));
    }
    sortDirPaths(paths.items);
    return paths.items;
}
test "parseEvents equals the inline query sequence" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const grammar_compiler = @import("../grammar/compiler.zig");
    const grammar_loader = @import("../grammar/loader.zig");
    const grammar_source =
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["fn", "$name:IDENTIFIER", "("]
        \\
        \\[[patterns]]
        \\type = "call"
        \\sequence = ["$callee:IDENTIFIER", "("]
        \\
    ;
    const grammar = try grammar_loader.parseGrammar(grammar_source, a);
    const automaton = try grammar_compiler.compile(grammar.patterns, a);
    const lg: LoadedGrammar = .{ .name = "t", .grammar = grammar, .automaton = automaton, .hash = 0 };
    const src = "fn add(a) {}\nfn sub(b) { add(b) }\n";

    const got = try parseEvents(a, lg, src, .{});

    const tokens = try tokenizer.tokenize(src, grammar.keyword_table, grammar.comments, a);
    const want = try engine.parse(.{ .automaton = automaton, .tokens = tokens, .source = src, .patterns = grammar.patterns, .vocab = grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, a);

    try std.testing.expect(want.len > 0);
    try std.testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try std.testing.expectEqualStrings(w.type_name, g.type_name);
        try std.testing.expectEqual(w.start, g.start);
        try std.testing.expectEqual(w.end, g.end);
        try std.testing.expectEqual(w.line, g.line);
        try std.testing.expectEqual(w.confidence, g.confidence);
        try std.testing.expectEqual(w.captures.len, g.captures.len);
        for (w.captures, g.captures) |wc, gc| try std.testing.expectEqualStrings(wc.value, gc.value);
    }
}
test "sortDirPaths sorts a reversed list in byte order" {
    var paths = [_][]const u8{ "d", "c", "b", "a" };
    sortDirPaths(&paths);
    try std.testing.expectEqualSlices([]const u8, &.{ "a", "b", "c", "d" }, &paths);
}
test "sortDirPaths sorts the dir_order names in byte order" {
    var paths = [_][]const u8{ "b.erl", "a/x.erl", "Z.erl", "a.erl", "a-b/x.erl" };
    sortDirPaths(&paths);
    const expected = [_][]const u8{ "Z.erl", "a-b/x.erl", "a.erl", "a/x.erl", "b.erl" };
    try std.testing.expectEqualSlices([]const u8, &expected, &paths);
}
test "sortDirPaths pins the D1 byte-order example" {
    var paths = [_][]const u8{ "a/x.erl", "a.erl", "a-b/x.erl" };
    sortDirPaths(&paths);
    try std.testing.expectEqualSlices([]const u8, &.{ "a-b/x.erl", "a.erl", "a/x.erl" }, &paths);
}
test "sortDirPaths keeps an empty list and a single path" {
    var none = [_][]const u8{};
    sortDirPaths(&none);
    try std.testing.expectEqual(@as(usize, 0), none.len);
    var one = [_][]const u8{"only.erl"};
    sortDirPaths(&one);
    try std.testing.expectEqualSlices([]const u8, &.{"only.erl"}, &one);
}
test "fileBasename of a walker path equals the walker basename" {
    try std.testing.expectEqualStrings("c.erl", grammar_set.fileBasename("sub/c.erl"));
    try std.testing.expectEqualStrings("a.erl", grammar_set.fileBasename("a.erl"));
}
const minish = @import("minish");
const gen = minish.gen;
test "property: sortDirPaths returns a sorted permutation, whatever the input order" {
    const t = gen.string(.{ .min_len = 0, .max_len = 40, .charset = .custom, .custom_chars = "ab-./Z," });
    try minish.check(std.testing.allocator, t, struct {
        fn prop(data: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            // `,` separates the generated paths.
            var list: std.ArrayList([]const u8) = .empty;
            var it = std.mem.splitScalar(u8, data, ',');
            while (it.next()) |p| try list.append(a, p);
            const original = try a.dupe([]const u8, list.items);
            const reversed = try a.dupe([]const u8, list.items);
            std.mem.reverse([]const u8, reversed);
            sortDirPaths(list.items);
            sortDirPaths(reversed);
            // Non-decreasing under byte order.
            for (list.items[1..], 0..) |p, i| {
                try std.testing.expect(!std.mem.lessThan(u8, p, list.items[i]));
            }
            // Same result from a differently ordered copy.
            try std.testing.expectEqual(list.items.len, reversed.len);
            for (list.items, reversed) |x, y| try std.testing.expectEqualStrings(x, y);
            // Every input path is still present (same length, same members).
            try std.testing.expectEqual(original.len, list.items.len);
            for (original) |o| {
                var found = false;
                for (list.items) |p| {
                    if (std.mem.eql(u8, o, p)) found = true;
                }
                try std.testing.expect(found);
            }
        }
    }.prop, .{ .num_runs = 100 });
}
