//! The grammar loader: orchestration, flat sections (`[language]`,
//! `[keywords]`, `[blocks]`, `[weights]`, `[comments]`, `[tokens]`), Presets
//! and the parse entry points. The model types live in `grammar_model.zig`
//! and the pattern-table parsers in `pattern_parser.zig`; this module imports
//! both and re-exports neither.
const brackets_mod = @import("brackets.zig");
const grammar_model = @import("grammar_model.zig");
const load_ctx = @import("load_ctx.zig");
const pattern_parser = @import("pattern_parser.zig");
const presets = @import("presets.zig");
const schema = @import("grammar_schema");
const std = @import("std");
const token_vocab = @import("token_vocab.zig");
const toml_access = @import("toml_access.zig");
const types = @import("types.zig");

const BlockConfig = grammar_model.BlockConfig;
const CommentConfig = types.CommentConfig;
const CommentKind = types.CommentKind;
const CommentRunSpec = grammar_model.CommentRunSpec;
const Diagnostic = toml_access.Diagnostic;
const EvidenceWeights = grammar_model.EvidenceWeights;
const Grammar = grammar_model.Grammar;
const GrammarError = types.GrammarError;
const LoadCtx = load_ctx.LoadCtx;
const Node = toml_access.Node;
const Pattern = grammar_model.Pattern;
const checkBounded = pattern_parser.checkBounded;
const parsePattern = pattern_parser.parsePattern;
const rowKey = load_ctx.rowKey;
const rowMissing = load_ctx.rowMissing;

/// The grammar's resolved token vocabulary: the `c_family` Preset when
/// `[tokens]` is absent, otherwise the declared section resolved over its
/// `extends` base (no base when `extends` is absent).
fn loadTokens(ctx: LoadCtx, root: Node, keyword_table: []const []const u8, preset_cache: *PresetCache) GrammarError!token_vocab.Vocabulary {
    comptime std.debug.assert(sectionMerge("tokens") == .extend);
    const tokens_node = (try ctx.r.optTable(root, rowKey(schema.root, "tokens"))) orelse {
        return (try preset_cache.get(presets.default_name)).vocabulary;
    };
    const declared = try token_vocab.parseTokensSection(ctx, tokens_node);
    var preset: ?token_vocab.Vocabulary = null;
    if (declared.preset_name) |name| {
        if (presets.find(name) == null) {
            ctx.diag().setNote("[tokens]");
            ctx.diag().set(name, .table, 0, 0);
            return error.UnknownPreset;
        }
        preset = (try preset_cache.get(name)).vocabulary;
    }
    return token_vocab.resolveVocabulary(ctx.allocator, if (preset) |*p| p else null, declared, keyword_table, ctx.diag());
}

/// The merge rule a root section row declares.
fn sectionMerge(comptime id: []const u8) schema.Merge {
    return schema.get(schema.root, id).merge;
}

/// Every row whose merge is not `override` has one implementation, named here
/// (`<table id>.<row name>`). A new such row with no entry fails the build.
const merge_implementations = [_][]const u8{ "root.tokens", "root.brackets", "root.comments" };

comptime {
    for (schema.tables) |table| {
        for (table.keys) |row| {
            if (row.merge != .override) {
                const id = std.fmt.comptimePrint("{s}.{s}", .{ table.id, row.name });
                var implemented = false;
                for (merge_implementations) |known| {
                    if (std.mem.eql(u8, known, id)) implemented = true;
                }
                if (!implemented) @compileError("grammar schema: merge rule of " ++ id ++ " has no implementation");
            }
        }
    }
}

/// Parses a TOML grammar file from bytes into a Grammar struct.
/// All allocations use the provided arena allocator.
/// The TOML Document's internal arena is freed before returning;
/// all strings are duped into the caller's allocator.
/// Fills `diag` when the error is `WrongValueType`.
pub fn parseGrammarDiag(source: []const u8, allocator: std.mem.Allocator, diag: *Diagnostic) GrammarError!Grammar {
    var preset_parses: usize = 0;
    return parseGrammarCounting(source, allocator, diag, &preset_parses);
}
/// Same as `parseGrammarDiag`, and sets `preset_parses` to the number of
/// Presets the load parsed (a grammar that states every section itself parses none).
pub fn parseGrammarCounting(source: []const u8, allocator: std.mem.Allocator, diag: *Diagnostic, preset_parses: *usize) GrammarError!Grammar {
    const ctx = LoadCtx.init(diag, allocator);
    var doc = try toml_access.parseDocument(allocator, source);
    defer doc.deinit();

    const root = ctx.enter(schema.root, Node.wrap(doc.root));

    // The Presets of this load, each parsed at most once, on first use.
    var preset = PresetCache{ .ctx = ctx };
    defer preset_parses.* = preset.parses;

    const language = try parseLanguageSection(ctx, root);
    const keyword_table = try parseKeywordsSection(ctx, root);
    const tokens_vocab = try loadTokens(ctx, root, keyword_table, &preset);
    const brackets = try brackets_mod.resolve(ctx, root, &preset);
    const comment_kinds = commentKindNames(ctx, root);
    const parsed_patterns = try parsePatternsSection(ctx, root, &tokens_vocab, comment_kinds, brackets);
    const blocks = try parseBlocksSection(ctx, root);
    const comments = try parseCommentsSection(ctx, root, &tokens_vocab, &preset);
    const weights_section = try parseWeightsSection(ctx, root);
    const patterns = try resolveLeadingKinds(ctx.allocator, parsed_patterns, comments);

    return Grammar{
        .language = language.name,
        .keyword_table = keyword_table,
        .patterns = patterns,
        .blocks = blocks,
        .weights = weights_section.weights,
        .min_confidence = weights_section.min_confidence,
        .comments = comments,
        .tokens = tokens_vocab,
        .extensions = language.extensions,
        .prose_role = language.prose_role,
        .brackets = brackets,
    };
}

/// The `[language]` section: an optional name, an optional extension list and
/// an optional prose role.
const LanguageSection = struct {
    name: ?[]const u8,
    extensions: []const []const u8,
    prose_role: bool,
};

fn parseLanguageSection(ctx: LoadCtx, root: Node) GrammarError!LanguageSection {
    const lang_table = if (try ctx.r.optTable(root, rowKey(schema.root, "language"))) |lt| ctx.enter(schema.language, lt) else null;
    const language_name: ?[]const u8 = if (lang_table) |lt| blk: {
        if (try ctx.read(?[]const u8, lt, schema.language, "name")) |name_val| {
            if (std.mem.trim(u8, name_val, " \t\r\n").len == 0) return error.EmptyLanguageName;
            break :blk try ctx.allocator.dupe(u8, name_val);
        }
        break :blk null;
    } else null;

    const extensions = blk: {
        if (lang_table) |lt| {
            if (try ctx.r.optStringArray(lt, rowKey(schema.language, "extensions"), ctx.allocator)) |items| {
                defer ctx.allocator.free(items);
                var exts: std.ArrayList([]const u8) = .empty;
                for (items) |item| {
                    if (item.len == 0) return error.InvalidExtensionsList;
                    try exts.append(ctx.allocator, try ctx.allocator.dupe(u8, item));
                }
                break :blk try exts.toOwnedSlice(ctx.allocator);
            }
        }
        break :blk schema.defaultStrings(schema.language, "extensions");
    };
    const prose_role = if (lang_table) |lt| blk: {
        const role = try ctx.read(?[]const u8, lt, schema.language, "role");
        if (role) |value| {
            try ctx.requireAscii(schema.language, "role", value);
            if (std.mem.eql(u8, value, "prose")) break :blk true;
            return error.InvalidLanguageRole;
        }
        break :blk false;
    } else false;
    return .{ .name = language_name, .extensions = extensions, .prose_role = prose_role };
}

fn parseKeywordsSection(ctx: LoadCtx, root: Node) GrammarError![]const []const u8 {
    var all_keywords: std.ArrayList([]const u8) = .empty;

    const keywords_key = rowKey(schema.root, "keywords");
    if (try ctx.r.optTable(root, keywords_key)) |keywords_node| {
        const kw_table = ctx.enter(schema.keywords, keywords_node);
        var kw_it = try ctx.r.tableEntries(kw_table, keywords_key);
        while (kw_it.next()) |entry| {
            var path_buf: [128]u8 = undefined;
            const kw_path = std.fmt.bufPrint(&path_buf, schema.keywords.open_keys.?.path_prefix ++ "{s}", .{entry.key}) catch "[keywords]";
            const items = (try ctx.r.optStringArray(kw_table, .{ .name = entry.key, .path = kw_path }, ctx.allocator)).?;
            defer ctx.allocator.free(items);
            for (items) |item| {
                const kw = try ctx.allocator.dupe(u8, item);
                try all_keywords.append(ctx.allocator, kw);
            }
        }
    }
    return all_keywords.toOwnedSlice(ctx.allocator);
}

fn parsePatternsSection(
    ctx: LoadCtx,
    root: Node,
    tokens_vocab: *const token_vocab.Vocabulary,
    comment_kinds: []const []const u8,
    brackets: []const types.BracketPair,
) GrammarError![]const Pattern {
    const patterns_list = try ctx.r.reqTableArray(root, rowKey(schema.root, "patterns"), rowMissing(schema.root, "patterns"));
    var patterns: std.ArrayList(Pattern) = .empty;

    for (0..patterns_list.len()) |pattern_idx| {
        try patterns.append(ctx.allocator, try parsePattern(ctx, patterns_list.at(pattern_idx), tokens_vocab, comment_kinds, brackets));
    }
    return try patterns.toOwnedSlice(ctx.allocator);
}

/// The keys of `[comments.kinds]` in table order (kind id = index + 1), read
/// without raising: an ill-shaped table yields none and the full parse of
/// `[comments]` reports it later, in its original place. Patterns are parsed
/// before `[comments]`, so references to a kind need the names first.
fn commentKindNames(ctx: LoadCtx, root: Node) []const []const u8 {
    const comments_table = (ctx.r.optTable(root, rowKey(schema.root, "comments")) catch return &.{}) orelse return &.{};
    const kinds_key = rowKey(schema.comments, "kinds");
    const kinds_table = (ctx.r.optTable(comments_table, kinds_key) catch return &.{}) orelse return &.{};
    var names: std.ArrayList([]const u8) = .empty;
    var it = ctx.r.tableEntries(kinds_table, kinds_key) catch return &.{};
    while (it.next()) |entry| {
        names.append(ctx.allocator, ctx.allocator.dupe(u8, entry.key) catch return &.{}) catch return &.{};
    }
    return names.items;
}

/// Fills `kind_id` and `prefixes` of every `[[patterns.leading_comment]]`
/// from `[comments.kinds]`; a kind that is not declared there is
/// `UnknownCommentKind`. Runs after the patterns and the comments are parsed,
/// so the order in which existing errors win is unchanged.
fn resolveLeadingKinds(allocator: std.mem.Allocator, patterns: []const Pattern, comments: CommentConfig) GrammarError![]const Pattern {
    const out = try allocator.alloc(Pattern, patterns.len);
    for (patterns, out) |p, *o| {
        o.* = p;
        if (p.comment_runs.len == 0) continue;
        const runs = try allocator.alloc(CommentRunSpec, p.comment_runs.len);
        for (p.comment_runs, runs) |spec, *r| {
            r.* = spec;
            const id = for (comments.kinds, 1..) |k, kid| {
                if (std.mem.eql(u8, k.name, spec.kind)) break kid;
            } else return error.UnknownCommentKind;
            r.kind_id = id;
            r.prefixes = comments.kinds[id - 1].prefixes;
        }
        o.comment_runs = runs;
    }
    return out;
}

fn parseBlocksSection(ctx: LoadCtx, root: Node) GrammarError!BlockConfig {
    var blocks = BlockConfig{};
    if (try ctx.r.optTable(root, rowKey(schema.root, "blocks"))) |blocks_node| {
        const blocks_table = ctx.enter(schema.blocks, blocks_node);
        if (try ctx.read(?[]const u8, blocks_table, schema.blocks, "open")) |v| {
            if (v.len > 0) blocks.open = try ctx.allocator.dupe(u8, v);
        }
        if (try ctx.read(?[]const u8, blocks_table, schema.blocks, "close")) |v| {
            if (v.len > 0) blocks.close = try ctx.allocator.dupe(u8, v);
        }
    }
    return blocks;
}

/// One shipped Preset, read once: every layer a grammar can inherit.
pub const Preset = struct {
    vocabulary: token_vocab.Vocabulary,
    comments: CommentConfig,
    pairs: []const types.BracketPair,
};

/// The empty Preset: a cache that never loads, used while the Preset document
/// itself is parsed (its layers cannot fall back to another Preset).
const empty_preset = Preset{
    .vocabulary = .{ .kinds = &.{}, .frags = &.{}, .dispatch = .{} },
    .comments = CommentConfig.none,
    .pairs = &.{},
};

/// The one Preset reader: finds `name` in `presets.registry` and parses its
/// text once. Each layer goes through the function a grammar's own section
/// uses. `UnknownPreset` names `name` and lists `presets.available`.
pub fn loadPreset(ctx: LoadCtx, name: []const u8) GrammarError!Preset {
    const entry = presets.find(name) orelse {
        ctx.diag().setNote("[tokens]");
        ctx.diag().set(name, .table, 0, 0);
        return error.UnknownPreset;
    };
    var doc = try toml_access.parseDocument(ctx.allocator, entry.text);
    defer doc.deinit();
    const root = toml_access.Node.wrap(doc.root);
    const preset_ctx = LoadCtx.init(ctx.diag(), ctx.allocator);
    const tokens_node = (try preset_ctx.r.optTable(root, .{ .name = "tokens", .path = "tokens" })) orelse
        return error.InvalidTokenSection;
    const declared = try token_vocab.parseTokensSection(preset_ctx, tokens_node);
    var vocabulary = try token_vocab.resolveVocabulary(ctx.allocator, null, declared, &.{}, ctx.diag());
    // Preset kinds are not author-declared: inherited origin keeps them out of
    // resemblance when a grammar uses the Preset whole (no `[tokens]`).
    const mutable = try ctx.allocator.dupe(token_vocab.Kind, vocabulary.kinds);
    for (mutable) |*k| k.origin = .inherited;
    vocabulary.kinds = mutable;
    var no_other_preset = PresetCache{ .ctx = preset_ctx, .slot = empty_preset };
    const comments = try parseCommentsSection(preset_ctx, root, &vocabulary, &no_other_preset);
    const pairs = try brackets_mod.resolve(preset_ctx, root, &no_other_preset);
    return .{ .vocabulary = vocabulary, .comments = comments, .pairs = pairs };
}

/// The Presets of one grammar load, each parsed on first use. One Preset
/// ships, so there is one slot and `name` is only checked by `loadPreset`.
/// When a second Preset ships, key the slot by name and pass the base per name.
const PresetCache = struct {
    ctx: LoadCtx,
    slot: ?Preset = null,
    /// How many times `loadPreset` ran for this load.
    parses: usize = 0,
    fn get(self: *PresetCache, name: []const u8) GrammarError!Preset {
        if (self.slot) |preset| return preset;
        const preset = try loadPreset(self.ctx, name);
        self.parses += 1;
        self.slot = preset;
        return preset;
    }
    /// The pair set of the named Preset (the base `brackets.resolve` asks for).
    pub fn pairs(self: *PresetCache, name: []const u8) GrammarError![]const types.BracketPair {
        return (try self.get(name)).pairs;
    }
};

fn parseCommentsSection(ctx: LoadCtx, root: Node, vocab: *const token_vocab.Vocabulary, preset_cache: *PresetCache) GrammarError!CommentConfig {
    comptime std.debug.assert(sectionMerge("comments") == .replace);
    const comments_table = (try ctx.r.optTable(root, rowKey(schema.root, "comments"))) orelse return (try preset_cache.get(presets.default_name)).comments;
    const comments_node = ctx.enter(schema.comments, comments_table);
    // Explicit [comments] section exists, so we start with empty config
    // (overrides defaults / replace semantics).
    var comments = CommentConfig.none;

    // Line comment prefixes, then the named kinds (same list rules); an
    // absent key leaves the list empty.
    const line_key = rowKey(schema.comments, "line");
    comments.line_prefixes = try parsePrefixList(ctx, comments_node, line_key, line_key);
    comments.kinds = try parseCommentKinds(ctx, comments_node, vocab);

    // Parse block comment delimiters
    const open_key = rowKey(schema.comments, "block_open");
    const close_key = rowKey(schema.comments, "block_close");
    const has_open = comments_node.has(open_key.name);
    const has_close = comments_node.has(close_key.name);

    if (has_open and !has_close) return error.UnpairedBlockDelimiter;
    if (!has_open and has_close) return error.UnpairedBlockDelimiter;

    if (has_open and has_close) {
        const open = try ctx.r.reqString(comments_node, open_key, error.InvalidCommentBlockType);
        const close = try ctx.r.reqString(comments_node, close_key, error.InvalidCommentBlockType);

        if (open.len == 0 and close.len == 0) {
            // Both empty strings -> treat as absent (already null)
        } else {
            if (open.len == 0 or close.len == 0) {
                // Only one is empty -> treat as absent pair (already null)
            } else {
                if (open.len > 8) return error.BlockDelimiterTooLong;
                if (close.len > 8) return error.BlockDelimiterTooLong;

                comments.block_open = try ctx.allocator.dupe(u8, open);
                comments.block_close = try ctx.allocator.dupe(u8, close);
            }
        }
    }
    // else: no block keys -> null (already set above)

    try rejectPrefixConflicts(comments);
    return comments;
}

/// `[comments.kinds]`: kind name to prefix list, at most 8 kinds in table
/// order (kind id = index + 1). Names are 1-32 bytes, not reserved (`extends`,
/// `remove`, `fragments`, a Class name) and not a `[tokens]` kind name.
fn parseCommentKinds(ctx: LoadCtx, comments_node: Node, vocab: *const token_vocab.Vocabulary) GrammarError![]const CommentKind {
    const key = rowKey(schema.comments, "kinds");
    const kinds_table = (try ctx.r.optTable(comments_node, key)) orelse return &.{};
    var kinds: std.ArrayList(CommentKind) = .empty;
    var it = try ctx.r.tableEntries(kinds_table, key);
    while (it.next()) |entry| {
        if (kinds.items.len >= 8) return error.TooManyCommentKinds;
        try checkBounded(entry.key, 32, error.InvalidCommentKinds);
        const list_key: toml_access.Key = .{ .name = entry.key, .invalid = error.InvalidCommentKinds };
        const item_key: toml_access.Key = .{ .name = entry.key, .invalid = error.InvalidCommentLineType };
        const prefixes = try parsePrefixList(ctx, kinds_table, list_key, item_key);
        try checkCommentKindName(ctx, entry.key, vocab);
        try kinds.append(ctx.allocator, .{ .name = try ctx.allocator.dupe(u8, entry.key), .prefixes = prefixes });
    }
    return kinds.toOwnedSlice(ctx.allocator);
}

/// A comment kind name must stay unambiguous in patterns, by the existing
/// kind-name rules: a reserved word (`extends`, `remove`, `fragments`) or a
/// Class name is `ReservedKindName`, a `[tokens]` kind name is
/// `DuplicateKindName`; the diagnostic names the kind.
fn checkCommentKindName(ctx: LoadCtx, name: []const u8, vocab: *const token_vocab.Vocabulary) GrammarError!void {
    for (token_vocab.reserved_names ++ token_vocab.class_names) |reserved| {
        if (std.mem.eql(u8, reserved, name)) {
            ctx.diag().set(name, .string, 0, 0);
            return error.ReservedKindName;
        }
    }
    for (vocab.kinds) |def| {
        if (std.mem.eql(u8, def.name, name)) {
            ctx.diag().set(name, .string, 0, 0);
            return error.DuplicateKindName;
        }
    }
}

/// One prefix text belongs to one list: the same prefix in two lists (`line`
/// and the kinds), or equal to the block opener, is `CommentPrefixConflict`.
fn rejectPrefixConflicts(comments: CommentConfig) GrammarError!void {
    for (comments.kinds, 0..) |kind, ki| {
        for (kind.prefixes) |p| {
            for (comments.line_prefixes) |line| {
                if (std.mem.eql(u8, p, line)) return error.CommentPrefixConflict;
            }
            if (comments.block_open) |open| {
                if (std.mem.eql(u8, p, open)) return error.CommentPrefixConflict;
            }
            for (comments.kinds[ki + 1 ..]) |other| {
                for (other.prefixes) |q| {
                    if (std.mem.eql(u8, p, q)) return error.CommentPrefixConflict;
                }
            }
        }
    }
}

/// A `[comments]` prefix list (`line`, or one kind of `kinds`): at most 16
/// entries, each 1-8 bytes, empty entries skipped. Empty when the key is absent.
fn parsePrefixList(ctx: LoadCtx, comments_node: Node, key: toml_access.Key, item_key: toml_access.Key) GrammarError![]const []const u8 {
    const val = try ctx.r.optArray(comments_node, key) orelse return &.{};
    if (val.len() > 16) return error.TooManyLinePrefixes;
    var prefixes: std.ArrayList([]const u8) = .empty;
    for (0..val.len()) |i| {
        const prefix = try ctx.r.stringOf(val.at(i), item_key);
        if (prefix.len == 0) continue; // Skip empty entries
        if (prefix.len > 8) return error.CommentPrefixTooLong;
        try prefixes.append(ctx.allocator, try ctx.allocator.dupe(u8, prefix));
    }
    return prefixes.toOwnedSlice(ctx.allocator);
}

const WeightsSection = struct {
    weights: EvidenceWeights,
    min_confidence: ?f32,
};

fn parseWeightsSection(ctx: LoadCtx, root: Node) GrammarError!WeightsSection {
    const r = ctx.r;
    var w = EvidenceWeights{};
    var min_confidence: ?f32 = null;
    if (try r.optTable(root, rowKey(schema.root, "weights"))) |weights_node| {
        const wn = ctx.enter(schema.weights, weights_node);
        inline for (schema.weights.keys) |row| {
            if (comptime std.mem.eql(u8, row.name, "min_confidence")) {
                const k = comptime LoadCtx.key(row);
                if (try r.optNumber(wn, k)) |v| {
                    if (!std.math.isFinite(v) or v < 0.0 or v > 1.0) return @field(GrammarError, row.err);
                    min_confidence = v;
                }
                continue;
            }
            const v = try ctx.read(f32, wn, schema.weights, row.name);
            if (v < 0.0) return @field(GrammarError, row.err);
            @field(w, row.name) = v;
        }
    }
    return .{ .weights = w, .min_confidence = min_confidence };
}
