const cli = @import("args.zig");
const diagnostics = @import("diagnostics.zig");
const std = @import("std");
const fatalError = diagnostics.fatalError;
const selectorErrorMessage = diagnostics.selectorErrorMessage;
const grammar_set = @import("grammar_set.zig");
const source_reader = @import("source.zig");
const LoadedGrammar = grammar_set.LoadedGrammar;
const loader = @import("../grammar/loader.zig");
const ta = @import("../grammar/toml_access.zig");
const tv = @import("../grammar/token_vocab.zig");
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

/// The built-in `c_family` Preset, resolved once per run by the caller and
/// held for the run (no global cache). A load failure is an internal error:
/// the Preset ships embedded in the binary.
pub fn loadPresetVocab(allocator: std.mem.Allocator) tv.Vocabulary {
    var diag: ta.Diagnostic = .{};
    return tv.loadPreset(allocator, "c_family", &diag) catch {
        fatalError("internal error: built-in token preset failed to load", .{});
    };
}

/// The built-in `c_family` comment syntax (from the Preset's `[comments]`),
/// resolved once per run when no grammar applies. A load failure is an
/// internal error: the Preset ships embedded in the binary.
pub fn loadPresetComments(allocator: std.mem.Allocator) loader.CommentConfig {
    return loader.presetComments(allocator) catch {
        fatalError("internal error: built-in comment preset failed to load", .{});
    };
}

/// The one Grammar_Tokenizer call: the token stream the engine consumes for
/// this grammar (the declared vocabulary when the grammar has `[tokens]`,
/// else the caller-held Preset; both with keyword overlay and the grammar's
/// `[comments]`).
pub fn grammarTokens(allocator: std.mem.Allocator, lg: LoadedGrammar, source: []const u8) ![]Token {
    const grammar = lg.grammar;
    return tv.tokenize(source, &grammar.tokens, grammar.keyword_table, grammar.comments, allocator, null);
}

/// The resolved output name of each token, one per token.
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
    var structural_events = try engine.parse(.{ .automaton = lg.automaton, .tokens = tokens, .source = source, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = opts.resemble, .collect_alternatives = collect_alternatives }, allocator);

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

/// The directory-mode hint: when `grammar_set.noFileMatches` holds, one stderr
/// line naming the cause. Stdout and the exit code are untouched. The second
/// clause appears only when some grammar declares no extensions.
pub fn hintIfNoFileMatches(set: []const LoadedGrammar, paths: []const []const u8, target_path: []const u8) void {
    if (!grammar_set.noFileMatches(set, paths)) return;
    if (grammar_set.anyLacksExtensions(set)) {
        diagnostics.reportHint("no file under {s} matches the extensions of any grammar; grammars without [language] extensions never match in directory mode", .{target_path});
    } else {
        diagnostics.reportHint("no file under {s} matches the extensions of any grammar", .{target_path});
    }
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
