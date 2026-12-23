//! Frozen reference copies of the code `named-collection-merge` replaces.
//! Test-only: never imported by production code.
//!
//! Each function is a copy of the implementation at the start of the spec, so
//! the property tests can compare the new code against it.

const LoadCtx = @import("load_ctx.zig").LoadCtx;
const schema = @import("grammar_schema");
const std = @import("std");
const ta = @import("toml_access.zig");
const token_vocab = @import("token_vocab.zig");
const tp = @import("token_parts.zig");
const types = @import("types.zig");

const GrammarError = types.GrammarError;
const BracketPair = types.BracketPair;
const CommentConfig = types.CommentConfig;
const CommentKind = types.CommentKind;
const Kind = token_vocab.Kind;
const Vocabulary = token_vocab.Vocabulary;
const Declared = token_vocab.Declared;
const DeclaredKind = token_vocab.DeclaredKind;
const NamedPart = token_vocab.NamedPart;
const Node = ta.Node;

/// The Preset text, embedded independently of the new registry.
pub const preset_text = @embedFile("presets/c_family.toml");

/// The reference keeps the old error names, some of which `GrammarError` no
/// longer has, so the error set is inferred (`anyerror` here).
fn diagFail(diag: *ta.Diagnostic, path: []const u8, err: anyerror) anyerror {
    diag.set(path, .table, 0, 0);
    return err;
}

// ---- vocabulary placement ---------------------------------------------------

pub const PlacedKind = struct {
    name: []const u8,
    declared: ?DeclaredKind,
    base: ?Kind,
};

pub const Placement = struct {
    placed: []PlacedKind,
    frags: []NamedPart,
};

/// Copy of the placement code of `token_vocab.resolveVocabulary` (kinds and
/// fragments).
pub fn referencePlacement(a: std.mem.Allocator, preset: ?*const Vocabulary, declared: Declared, diag: *ta.Diagnostic) !Placement {
    const extending = declared.preset_name != null;
    const base_kinds: []const Kind = if (extending) preset.?.kinds else &.{};
    const base_frags: []const NamedPart = if (extending) preset.?.frags else &.{};
    for (declared.removes) |r| {
        var found = false;
        for (base_kinds) |bk| {
            if (std.mem.eql(u8, bk.name, r)) found = true;
        }
        if (!found) return diagFail(diag, r, error.UnknownRemovedKind);
    }
    // Placement: new kinds first (written order), then surviving base
    // kinds in Preset order with overrides substituted in place.
    var placed: std.ArrayList(PlacedKind) = .empty;
    for (declared.kinds) |dk| {
        var is_override = false;
        for (base_kinds) |bk| {
            if (std.mem.eql(u8, bk.name, dk.name) and !tp.isOneOf(declared.removes, dk.name)) is_override = true;
        }
        if (!is_override) try placed.append(a, .{ .name = dk.name, .declared = dk, .base = null });
    }
    for (base_kinds) |bk| {
        if (tp.isOneOf(declared.removes, bk.name)) continue;
        var override: ?DeclaredKind = null;
        for (declared.kinds) |dk| {
            if (std.mem.eql(u8, dk.name, bk.name)) override = dk;
        }
        try placed.append(a, .{ .name = bk.name, .declared = override, .base = bk });
    }
    // Fragment merge: declared replaces same-named base fragments.
    var merged: std.ArrayList(NamedPart) = .empty;
    for (base_frags) |bf| {
        var shadowed = false;
        for (declared.frags) |df| {
            if (std.mem.eql(u8, df.name, bf.name)) shadowed = true;
        }
        if (!shadowed) try merged.append(a, bf);
    }
    try merged.appendSlice(a, declared.frags);
    return .{ .placed = placed.items, .frags = merged.items };
}

/// Copy of `buildKind` (`token_vocab.zig`).
fn buildKind(a: std.mem.Allocator, dk: DeclaredKind, merged_frags: []const NamedPart, diag: *ta.Diagnostic) !Kind {
    const node = try tp.resolvePart(a, merged_frags, dk.part, diag, if (dk.path.len > 0) dk.path else dk.name);
    var class: token_vocab.TokenClass = undefined;
    var class_declared = false;
    if (dk.class) |declared_class| {
        if (token_vocab.tokenClassByName(dk.name)) |named| {
            if (named != declared_class) return diagFail(diag, dk.name, error.KindClassConflict);
        }
        class = declared_class;
        class_declared = true;
    } else if (token_vocab.tokenClassByName(dk.name)) |named| {
        class = named;
    } else if (tp.finiteLiteral(&node)) {
        class = .symbol;
    } else {
        class = .identifier;
    }
    const program = try tp.compile(a, node, diag, dk.name);
    return .{ .name = dk.name, .class = class, .class_declared = class_declared, .origin = .declared, .part = dk.part, .node = node, .program = program };
}

/// Copy of `token_vocab.resolveVocabulary` with the placement taken from
/// `referencePlacement`.
pub fn resolveVocabulary(a: std.mem.Allocator, preset: ?*const Vocabulary, declared: Declared, keyword_words: []const []const u8, diag: *ta.Diagnostic) !Vocabulary {
    for (declared.kinds) |dk| {
        if (tp.isOneOf(&token_vocab.reserved_names, dk.name)) return diagFail(diag, dk.name, error.ReservedKindName);
    }
    for (declared.kinds, 0..) |dk, i| {
        for (declared.kinds[i + 1 ..]) |other| {
            if (std.mem.eql(u8, dk.name, other.name)) return diagFail(diag, dk.name, error.DuplicateKindName);
        }
    }
    if (declared.preset_name != null and preset == null) {
        return diagFail(diag, declared.preset_name.?, error.UnknownPreset);
    }
    const merged_placement = try referencePlacement(a, preset, declared, diag);
    if (merged_placement.placed.len > tp.KIND_CAP) return diagFail(diag, "tokens", error.TokenExpressionTooLarge);
    const placed_names = try a.alloc([]const u8, merged_placement.placed.len);
    for (merged_placement.placed, placed_names) |pk, *slot| slot.* = pk.name;
    try tp.validateFragments(a, merged_placement.frags, placed_names, &token_vocab.class_names, diag, "fragments");
    var kinds: std.ArrayList(Kind) = .empty;
    for (merged_placement.placed) |pk| {
        if (pk.declared) |dk| {
            try kinds.append(a, try buildKind(a, dk, merged_placement.frags, diag));
        } else {
            // Inherited kinds re-resolve against the merged fragment
            // table (late binding): an overridden fragment changes
            // their programs; name, class and class_declared are kept.
            var cloned = pk.base.?;
            cloned.origin = .inherited;
            cloned.node = try tp.resolvePart(a, merged_placement.frags, cloned.part, diag, cloned.name);
            cloned.program = try tp.compile(a, cloned.node, diag, cloned.name);
            try kinds.append(a, cloned);
        }
    }
    if (try token_vocab.implicitKeywordKind(a, kinds.items, keyword_words, diag)) |ik| {
        if (kinds.items.len >= tp.KIND_CAP) return diagFail(diag, "tokens", error.TokenExpressionTooLarge);
        var with_implicit: std.ArrayList(Kind) = .empty;
        try with_implicit.append(a, ik);
        try with_implicit.appendSlice(a, kinds.items);
        kinds = with_implicit;
    }
    return .{ .kinds = kinds.items, .frags = merged_placement.frags, .dispatch = token_vocab.buildDispatch(kinds.items) };
}

/// Copy of `token_vocab.loadPreset`.
pub fn loadPreset(a: std.mem.Allocator, name: []const u8, diag: *ta.Diagnostic) !Vocabulary {
    if (!std.mem.eql(u8, name, "c_family")) {
        return diagFail(diag, name, error.UnknownPreset);
    }
    const doc = try ta.parseDocument(a, preset_text);
    const ctx = LoadCtx.init(diag, a);
    const reader = ta.Reader{ .diag = diag };
    const root = Node.wrap(doc.root);
    const tokens = (try reader.optTable(root, .{ .name = "tokens", .path = "tokens" })) orelse
        return diagFail(diag, "tokens", error.InvalidTokenSection);
    const declared = try token_vocab.parseTokensSection(ctx, tokens);
    var vocab = try resolveVocabulary(a, null, declared, &.{}, diag);
    // Preset kinds are not author-declared: inherited origin keeps them
    // out of resemblance when a grammar uses the Preset whole (no
    // `[tokens]`).
    const mutable = try a.dupe(Kind, vocab.kinds);
    for (mutable) |*k| k.origin = .inherited;
    vocab.kinds = mutable;
    return vocab;
}

// ---- comments ---------------------------------------------------------------

fn rowKey(comptime table: schema.Table, comptime name: []const u8) ta.Key {
    return comptime LoadCtx.key(schema.get(table, name));
}

/// Copy of `loader.presetComments`.
pub fn presetComments(allocator: std.mem.Allocator) anyerror!CommentConfig {
    var diag = ta.Diagnostic{};
    const ctx = LoadCtx.init(&diag, allocator);
    const doc = try ta.parseDocument(allocator, preset_text);
    defer doc.deinit();
    const root = Node.wrap(doc.root);
    const empty_vocab = Vocabulary{ .kinds = &.{}, .frags = &.{}, .dispatch = .{} };
    return parseCommentsSection(ctx, root, &empty_vocab);
}

/// Copy of `loader.parseCommentsSection`.
pub fn parseCommentsSection(ctx: LoadCtx, root: Node, vocab: *const Vocabulary) anyerror!CommentConfig {
    const comments_table = (try ctx.r.optTable(root, rowKey(schema.root, "comments"))) orelse return presetComments(ctx.allocator);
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

/// Copy of `loader.parseCommentKinds`.
fn parseCommentKinds(ctx: LoadCtx, comments_node: Node, vocab: *const Vocabulary) ![]const CommentKind {
    const key = rowKey(schema.comments, "kinds");
    const kinds_table = (try ctx.r.optTable(comments_node, key)) orelse return &.{};
    var kinds: std.ArrayList(CommentKind) = .empty;
    var it = try ctx.r.tableEntries(kinds_table, key);
    while (it.next()) |entry| {
        if (kinds.items.len >= 8) return error.TooManyCommentKinds;
        if (entry.key.len == 0 or entry.key.len > 32) return error.InvalidCommentKinds;
        const list_key: ta.Key = .{ .name = entry.key, .invalid = error.InvalidCommentKinds };
        const item_key: ta.Key = .{ .name = entry.key, .invalid = error.InvalidCommentLineType };
        const prefixes = try parsePrefixList(ctx, kinds_table, list_key, item_key);
        try checkCommentKindName(ctx, entry.key, vocab);
        try kinds.append(ctx.allocator, .{ .name = try ctx.allocator.dupe(u8, entry.key), .prefixes = prefixes });
    }
    return kinds.toOwnedSlice(ctx.allocator);
}

/// Copy of `loader.checkCommentKindName`.
fn checkCommentKindName(ctx: LoadCtx, name: []const u8, vocab: *const Vocabulary) !void {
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

/// Copy of `loader.rejectPrefixConflicts`.
fn rejectPrefixConflicts(comments: CommentConfig) !void {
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

/// Copy of `loader.parsePrefixList`.
fn parsePrefixList(ctx: LoadCtx, comments_node: Node, key: ta.Key, item_key: ta.Key) ![]const []const u8 {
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

// ---- brackets ---------------------------------------------------------------

const max_pairs = 16;

/// Copy of `brackets.readPair`.
fn readPair(r: ta.Reader, a: std.mem.Allocator, name: []const u8, entry: Node) !BracketPair {
    const pair_node = switch (entry.tag()) {
        .table => entry,
        else => return error.InvalidBracketPair,
    };
    const open = try r.reqString(pair_node, .{ .name = "open", .path = "[brackets.<name>] open", .invalid = error.InvalidBracketPair }, error.InvalidBracketPair);
    const close = try r.reqString(pair_node, .{ .name = "close", .path = "[brackets.<name>] close", .invalid = error.InvalidBracketPair }, error.InvalidBracketPair);
    if (name.len == 0 or name.len > 32) return error.InvalidBracketPair;
    if (open.len == 0 or open.len > 8 or close.len == 0 or close.len > 8) return error.InvalidBracketPair;
    if (std.mem.eql(u8, open, close)) return error.InvalidBracketPair;
    return .{ .name = try a.dupe(u8, name), .open = try a.dupe(u8, open), .close = try a.dupe(u8, close) };
}

/// Copy of `brackets.presetBrackets`.
pub fn presetBrackets(a: std.mem.Allocator) ![]const BracketPair {
    var doc = ta.parseDocument(a, preset_text) catch return error.InvalidToml;
    defer doc.deinit();
    const root = Node.wrap(doc.root);
    var diag: ta.Diagnostic = .{};
    const r = ta.Reader{ .diag = &diag };
    const brackets_node = (try r.optTable(root, .{ .name = "brackets" })) orelse return &.{};
    var it = try r.tableEntries(brackets_node, .{ .name = "brackets", .path = "brackets", .invalid = error.WrongValueType });
    var out: std.ArrayList(BracketPair) = .empty;
    while (it.next()) |entry| {
        try out.append(a, try readPair(r, a, entry.key, entry.value));
    }
    return try out.toOwnedSlice(a);
}

fn hasName(pairs: []const BracketPair, name: []const u8) bool {
    for (pairs) |p| if (std.mem.eql(u8, p.name, name)) return true;
    return false;
}

/// Copy of `brackets.removedBracketFail`.
fn removedBracketFail(ctx: LoadCtx, name: []const u8) anyerror {
    ctx.diag().set(name, .table, 0, 0);
    return error.UnknownRemovedBracket;
}

/// Copy of `brackets.resolve`.
pub fn bracketsResolve(ctx: LoadCtx, root: Node) ![]const BracketPair {
    const brackets_node = (try ctx.r.optTable(root, .{ .name = "brackets", .path = "brackets", .invalid = error.WrongValueType })) orelse {
        return presetBrackets(ctx.allocator);
    };
    var has_extends = false;
    var remove_names: []const []const u8 = &.{};
    if (brackets_node.has("extends")) {
        has_extends = true;
        const extends_name = try ctx.r.reqString(brackets_node, .{ .name = "extends", .path = "[brackets] extends", .invalid = error.WrongValueType }, error.WrongValueType);
        if (!std.mem.eql(u8, extends_name, "c_family")) return error.UnknownBracketsPreset;
    }
    if (brackets_node.has("remove")) {
        remove_names = (try ctx.r.optStringArray(brackets_node, .{ .name = "remove", .path = "[brackets] remove", .invalid = error.WrongValueType }, ctx.allocator)) orelse &.{};
    }
    // Without `extends` there is no base pair set, so the first removed name has nothing to remove.
    if (!has_extends and remove_names.len > 0) return removedBracketFail(ctx, remove_names[0]);

    var declared: std.ArrayList(BracketPair) = .empty;
    var it = try ctx.r.tableEntries(brackets_node, .{ .name = "brackets", .path = "brackets", .invalid = error.WrongValueType });
    while (it.next()) |entry| {
        if (std.mem.eql(u8, entry.key, "extends") or std.mem.eql(u8, entry.key, "remove")) continue;
        try declared.append(ctx.allocator, try readPair(ctx.r, ctx.allocator, entry.key, entry.value));
    }

    if (!has_extends) {
        if (declared.items.len > max_pairs) return error.InvalidBracketPair;
        try validatePairs(declared.items);
        return try declared.toOwnedSlice(ctx.allocator);
    }

    const base = try presetBrackets(ctx.allocator);
    for (remove_names) |rn| {
        if (!hasName(base, rn)) return removedBracketFail(ctx, rn);
        // Re-declaring a pair and removing it in one section contradict each other.
        if (hasName(declared.items, rn)) return error.InvalidBracketPair;
    }

    // Order: new pairs in written order, then the Preset's pairs (overridden in place, removed dropped).
    var out: std.ArrayList(BracketPair) = .empty;
    for (declared.items) |dp| {
        if (!hasName(base, dp.name)) try out.append(ctx.allocator, dp);
    }
    base_loop: for (base) |bp| {
        for (remove_names) |rn| if (std.mem.eql(u8, bp.name, rn)) continue :base_loop;
        for (declared.items) |dp| {
            if (std.mem.eql(u8, dp.name, bp.name)) {
                try out.append(ctx.allocator, dp);
                continue :base_loop;
            }
        }
        try out.append(ctx.allocator, bp);
    }
    if (out.items.len > max_pairs) return error.InvalidBracketPair;
    try validatePairs(out.items);
    return try out.toOwnedSlice(ctx.allocator);
}

/// Copy of `brackets.validatePairs`.
fn validatePairs(pairs: []const BracketPair) !void {
    for (pairs, 0..) |p, i| {
        for (pairs[0..i]) |q| {
            if (std.mem.eql(u8, p.name, q.name)) return error.InvalidBracketPair;
            if (std.mem.eql(u8, p.open, q.open) or std.mem.eql(u8, p.open, q.close) or
                std.mem.eql(u8, p.close, q.open) or std.mem.eql(u8, p.close, q.close))
                return error.InvalidBracketPair;
        }
    }
}

test "merge reference: the Preset reads through the frozen copies" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var diag: ta.Diagnostic = .{};
    const vocab = try loadPreset(a, "c_family", &diag);
    try std.testing.expect(vocab.kinds.len > 0);
    const comments = try presetComments(a);
    try std.testing.expect(comments.line_prefixes.len > 0);
    const pairs = try presetBrackets(a);
    try std.testing.expect(pairs.len > 0);
    const doc = try ta.parseDocument(a,
        \\[brackets]
        \\extends = "c_family"
        \\[brackets.angle]
        \\open = "<"
        \\close = ">"
    );
    const root = ta.Node.wrap(doc.root);
    const ctx = LoadCtx.init(&diag, a);
    const resolved = try bracketsResolve(ctx, root);
    try std.testing.expectEqual(pairs.len + 1, resolved.len);
}
