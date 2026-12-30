//! Vocabulary resolution: a `Declared` section (extends, remove, kinds
//! and fragments) resolved against a Preset into an ordered
//! `Vocabulary` of kinds with classes, origins, resolved nodes and
//! compiled programs. One pure function; the Alloy replay gates it.
//! @alloy_model tests/alloy/token_vocab.als

const collection = @import("collection.zig");
const load_ctx = @import("load_ctx.zig");
const rec = @import("../parser/recognizer.zig");
const schema = @import("grammar_schema");
const std = @import("std");
const ta = @import("toml_access.zig");
const tokenizer = @import("../parser/tokenizer.zig");
const tp = @import("token_parts.zig");
const LoadCtx = load_ctx.LoadCtx;
const types = @import("types.zig");
const utf8 = @import("../utf8.zig");

pub const GrammarError = types.GrammarError;
pub const TokenClass = tokenizer.TokenKind;
pub const Part = tp.Part;
pub const NamedPart = tp.NamedPart;

pub const class_names = [_][]const u8{ "identifier", "keyword", "symbol", "string", "number", "operator", "delimiter" };

pub fn tokenClassByName(name: []const u8) ?TokenClass {
    for (class_names) |cn| {
        if (std.mem.eql(u8, cn, name)) return std.meta.stringToEnum(TokenClass, cn).?;
    }
    return null;
}

pub const DeclaredKind = struct {
    name: []const u8,
    class: ?TokenClass,
    part: Part,
    /// TOML path of the kind's value (`k` or `k.match`), the base for
    /// reference diagnostics; empty means the kind name.
    path: []const u8 = "",
};

pub const Declared = struct {
    preset_name: ?[]const u8,
    removes: []const []const u8,
    kinds: []const DeclaredKind,
    frags: []const NamedPart,
};

pub const Origin = enum { declared, inherited };

pub const Kind = struct {
    name: []const u8,
    class: TokenClass,
    class_declared: bool,
    origin: Origin,
    part: Part,
    /// Derived: the compiled recognizer and program of `part`. Equal parts
    /// compile to equal programs, so they are not part of the model.
    node: tp.Node,
    program: rec.Program,

    pub const eql_derived = .{ "node", "program" };
};

pub const Vocabulary = struct {
    kinds: []const Kind,
    frags: []const NamedPart,
    /// Derived: built from the kinds' first-byte sets by `buildDispatch`.
    dispatch: Dispatch,

    pub const eql_derived = .{"dispatch"};
};

/// Per-byte candidate bitsets over kind indices, built once per
/// vocabulary from each kind's first-byte set.
pub const Dispatch = struct {
    bits: [256][4]u64 = [_][4]u64{.{ 0, 0, 0, 0 }} ** 256,

    pub fn has(d: *const Dispatch, byte: u8, kind_index: usize) bool {
        return (d.bits[byte][kind_index / 64] >> @intCast(kind_index % 64)) & 1 == 1;
    }

    /// The kind index when exactly one kind is dispatched on `byte`.
    pub fn only(d: *const Dispatch, byte: u8) ?usize {
        const words = d.bits[byte];
        var total: usize = 0;
        var found: usize = 0;
        for (words, 0..) |w, wi| {
            total += @popCount(w);
            if (w != 0) found = wi * 64 + @ctz(w);
        }
        return if (total == 1) found else null;
    }

    pub fn add(d: *Dispatch, byte: u8, kind_index: usize) void {
        d.bits[byte][kind_index / 64] |= @as(u64, 1) << @intCast(kind_index % 64);
    }
};

pub fn buildDispatch(kinds: []const Kind) Dispatch {
    var d: Dispatch = .{};
    for (kinds, 0..) |kind, idx| {
        const fs = tp.firstSet(&kind.node);
        for (0..256) |b| {
            if (fs.contains(@intCast(b))) d.add(@intCast(b), idx);
        }
    }
    return d;
}

pub const reserved_names = [_][]const u8{ "extends", "remove", "fragments" };

fn diagFail(diag: *ta.Diagnostic, path: []const u8, err: GrammarError) GrammarError {
    diag.set(path, .table, 0, 0);
    return err;
}

/// Parses a `[tokens]` table into a `Declared` section (kinds in written
/// order, then `[tokens.fragments]`; `extends`/`remove` are read here
/// and acted on by `resolveVocabulary`).
pub fn parseTokensSection(ctx: LoadCtx, tokens: ta.Node) GrammarError!Declared {
    const extends_key = comptime LoadCtx.key(schema.get(schema.tokens, "extends"));
    const remove_key = comptime LoadCtx.key(schema.get(schema.tokens, "remove"));
    var preset_name: ?[]const u8 = null;
    if (try ctx.r.optString(tokens, extends_key)) |s| {
        try ta.requireAsciiValue(ctx.diag(), "[tokens] extends", s);
        preset_name = try ctx.allocator.dupe(u8, s);
    }
    var removes: []const []const u8 = &.{};
    if (try ctx.r.optStringArray(tokens, remove_key, ctx.allocator)) |arr| {
        const duped = try ctx.allocator.alloc([]const u8, arr.len);
        for (duped, arr) |*slot, s| slot.* = try ctx.allocator.dupe(u8, s);
        removes = duped;
    }
    // Before any kind is read, so this error precedes every kind error.
    if (collection.removeWithoutExtends(preset_name != null, removes)) |failure| {
        return tokensMergeError(ctx.diag(), failure);
    }
    var kinds: std.ArrayList(DeclaredKind) = .empty;
    var frags: std.ArrayList(NamedPart) = .empty;
    var it = try ctx.r.tableEntries(tokens, .{ .name = "" });
    while (it.next()) |e| {
        if (std.mem.eql(u8, e.key, extends_key.name) or std.mem.eql(u8, e.key, remove_key.name)) continue;
        if (std.mem.eql(u8, e.key, "fragments")) {
            if (e.value.tag() != .table) {
                return diagFail(ctx.diag(), "fragments", error.InvalidTokenSection);
            }
            var fit = try ctx.r.tableEntries(e.value, .{ .name = "" });
            while (fit.next()) |fe| {
                const base = try std.fmt.allocPrint(ctx.allocator, "fragments.{s}", .{fe.key});
                const part = try tp.walk(ctx, fe.value, base);
                try frags.append(ctx.allocator, .{ .name = try ctx.allocator.dupe(u8, fe.key), .part = part });
            }
            continue;
        }
        if (e.key.len == 0) return diagFail(ctx.diag(), "tokens", error.EmptyKindName);
        for (kinds.items) |k| {
            if (std.mem.eql(u8, k.name, e.key)) return diagFail(ctx.diag(), e.key, error.DuplicateKindName);
        }
        if (kinds.items.len >= tp.KIND_CAP) return diagFail(ctx.diag(), "tokens", error.TokenExpressionTooLarge);
        const name = try ctx.allocator.dupe(u8, e.key);
        const kv = try walkKindEntry(ctx, e.value, name);
        try kinds.append(ctx.allocator, .{ .name = name, .class = kv.class, .part = kv.part, .path = kv.path });
    }
    return .{ .preset_name = preset_name, .removes = removes, .kinds = kinds.items, .frags = frags.items };
}

const KindEntry = struct { part: Part, class: ?TokenClass, path: []const u8 };

fn walkKindEntry(ctx: LoadCtx, node: ta.Node, name: []const u8) GrammarError!KindEntry {
    if (node.tag() != .table) {
        return .{ .part = try tp.walk(ctx, node, name), .class = null, .path = name };
    }
    var it = try ctx.r.tableEntries(node, .{ .name = "" });
    var entries: std.ArrayList(ta.Entry) = .empty;
    while (it.next()) |e| try entries.append(ctx.allocator, e);
    var class_name: ?[]const u8 = null;
    var match_node: ?ta.Node = null;
    for (entries.items) |e| {
        if (std.mem.eql(u8, e.key, "match")) {
            match_node = e.value;
        } else if (std.mem.eql(u8, e.key, "class")) {
            const p = try std.fmt.allocPrint(ctx.allocator, "{s}.class", .{name});
            class_name = try ctx.allocator.dupe(u8, try stringOrFailDiag(ctx.r, e.value, p));
        }
    }
    const class = try resolveClassName(class_name, name, ctx.diag(), ctx.allocator);
    if (match_node) |mn| {
        for (entries.items) |e| {
            if (std.mem.eql(u8, e.key, "match") or std.mem.eql(u8, e.key, "class")) continue;
            const p = try std.fmt.allocPrint(ctx.allocator, "{s}.{s}", .{ name, e.key });
            return diagFail(ctx.diag(), p, error.InvalidTokenSection);
        }
        const base = try std.fmt.allocPrint(ctx.allocator, "{s}.match", .{name});
        return .{ .part = try tp.walk(ctx, mn, base), .class = class, .path = base };
    }
    const kv = try tp.walkKindValue(ctx, node, name);
    return .{ .part = kv.part, .class = class, .path = name };
}

fn stringOrFailDiag(reader: ta.Reader, node: ta.Node, path: []const u8) GrammarError![]const u8 {
    return node.stringValue() orelse {
        reader.diag.set(path, .string, 0, 0);
        return error.WrongValueType;
    };
}

fn resolveClassName(class_name: ?[]const u8, kind_name: []const u8, diag: *ta.Diagnostic, a: std.mem.Allocator) GrammarError!?TokenClass {
    const cn = class_name orelse return null;
    if (utf8.firstNonAscii(cn) != null) {
        try ta.requireAsciiValue(diag, try std.fmt.allocPrint(a, "{s}.class", .{kind_name}), cn);
    }
    return tokenClassByName(cn) orelse blk: {
        const p = try std.fmt.allocPrint(a, "{s}.class", .{kind_name});
        break :blk diagFail(diag, p, error.UnknownTokenClass);
    };
}

// ---- resolution --------------------------------------------------------------

const PlacedKind = struct {
    name: []const u8,
    declared: ?DeclaredKind,
    base: ?Kind,
};

fn buildKind(a: std.mem.Allocator, dk: DeclaredKind, merged_frags: []const NamedPart, diag: *ta.Diagnostic) GrammarError!Kind {
    const node = try tp.resolvePart(a, merged_frags, dk.part, diag, if (dk.path.len > 0) dk.path else dk.name);
    var class: TokenClass = undefined;
    var class_declared = false;
    if (dk.class) |declared_class| {
        if (tokenClassByName(dk.name)) |named| {
            if (named != declared_class) return diagFail(diag, dk.name, error.KindClassConflict);
        }
        class = declared_class;
        class_declared = true;
    } else if (tokenClassByName(dk.name)) |named| {
        class = named;
    } else if (tp.finiteLiteral(&node)) {
        class = .symbol;
    } else {
        class = .identifier;
    }
    const program = try tp.compile(a, node, diag, dk.name);
    return .{ .name = dk.name, .class = class, .class_declared = class_declared, .origin = .declared, .part = dk.part, .node = node, .program = program };
}

/// The implicit `keyword` kind: every keyword word no identifier-class
/// kind matches in full becomes a literal alternative, placed first.
pub fn implicitKeywordKind(a: std.mem.Allocator, kinds: []const Kind, words: []const []const u8, diag: *ta.Diagnostic) GrammarError!?Kind {
    var alts: std.ArrayList(Part) = .empty;
    var nodes: std.ArrayList(tp.Node) = .empty;
    words: for (words) |word| {
        if (word.len == 0) continue :words;
        var matched = false;
        kinds_loop: for (kinds) |k| {
            if (k.class != .identifier) continue :kinds_loop;
            var stats: rec.Stats = .{};
            if (rec.match(false, k.program, word, 0, &stats) == word.len) matched = true;
        }
        if (!matched) {
            try alts.append(a, .{ .text = word });
            try nodes.append(a, .{ .lit = word });
        }
    }
    if (alts.items.len == 0) return null;
    const node: tp.Node = if (nodes.items.len == 1) nodes.items[0] else .{ .alt = nodes.items };
    var part: Part = alts.items[0];
    if (alts.items.len > 1) {
        const wrapped = try a.alloc([]const Part, alts.items.len);
        for (wrapped, alts.items) |*slot, alt| {
            const one = try a.alloc(Part, 1);
            one[0] = alt;
            slot.* = one;
        }
        part = .{ .choice = wrapped };
    }
    const program = try tp.compile(a, node, diag, "keyword");
    return .{ .name = "keyword", .class = .keyword, .class_declared = false, .origin = .declared, .part = part, .node = node, .program = program };
}

/// Resolves a `Declared` section against a Preset vocabulary (null =
/// replace) into an ordered `Vocabulary`. `keyword_words` feeds the
/// implicit keyword kind.
pub fn resolveVocabulary(a: std.mem.Allocator, preset: ?*const Vocabulary, declared: Declared, keyword_words: []const []const u8, diag: *ta.Diagnostic) GrammarError!Vocabulary {
    for (declared.kinds) |dk| {
        if (tp.isOneOf(&reserved_names, dk.name)) return diagFail(diag, dk.name, error.ReservedKindName);
    }
    for (declared.kinds, 0..) |dk, i| {
        for (declared.kinds[i + 1 ..]) |other| {
            if (std.mem.eql(u8, dk.name, other.name)) return diagFail(diag, dk.name, error.DuplicateKindName);
        }
    }
    if (declared.preset_name != null and preset == null) {
        diag.setNote("[tokens]");
        return diagFail(diag, declared.preset_name.?, error.UnknownPreset);
    }
    const extending = declared.preset_name != null;
    const base_kinds: []const Kind = if (extending) preset.?.kinds else &.{};
    const base_frags: []const NamedPart = if (extending) preset.?.frags else &.{};

    var failure: ?collection.MergeFailure = null;
    // Kinds: new kinds first (written order), then surviving base kinds in
    // Preset order with overrides substituted in place. `[tokens] remove`
    // applies to kinds only.
    var declared_placed: std.ArrayList(PlacedKind) = .empty;
    for (declared.kinds) |dk| try declared_placed.append(a, .{ .name = dk.name, .declared = dk, .base = null });
    const base_placed = try a.alloc(PlacedKind, base_kinds.len);
    for (base_kinds, base_placed) |bk, *slot| slot.* = .{ .name = bk.name, .declared = null, .base = bk };
    const placed = collection.mergeCollection(PlacedKind, a, base_placed, .{ .items = declared_placed.items, .extending = extending, .removes = declared.removes }, &failure) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.MergeFailed => return tokensMergeError(diag, failure.?),
    };
    if (placed.len > tp.KIND_CAP) return diagFail(diag, "tokens", error.TokenExpressionTooLarge);
    // Fragment merge: one rule, no remove list.
    const merged = collection.mergeCollection(NamedPart, a, base_frags, .{ .items = declared.frags, .extending = extending, .removes = &.{} }, &failure) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.MergeFailed => unreachable,
    };
    const placed_names = try a.alloc([]const u8, placed.len);
    for (placed, placed_names) |pk, *slot| slot.* = pk.name;
    try tp.validateFragments(a, merged, placed_names, &class_names, diag, "fragments");
    var kinds: std.ArrayList(Kind) = .empty;
    for (placed) |pk| {
        if (pk.declared) |dk| {
            try kinds.append(a, try buildKind(a, dk, merged, diag));
        } else {
            // Inherited kinds re-resolve against the merged fragment
            // table (late binding): an overridden fragment changes
            // their programs; name, class and class_declared are kept.
            var cloned = pk.base.?;
            cloned.origin = .inherited;
            cloned.node = try tp.resolvePart(a, merged, cloned.part, diag, cloned.name);
            cloned.program = try tp.compile(a, cloned.node, diag, cloned.name);
            try kinds.append(a, cloned);
        }
    }
    if (try implicitKeywordKind(a, kinds.items, keyword_words, diag)) |ik| {
        if (kinds.items.len >= tp.KIND_CAP) return diagFail(diag, "tokens", error.TokenExpressionTooLarge);
        var with_implicit: std.ArrayList(Kind) = .empty;
        try with_implicit.append(a, ik);
        try with_implicit.appendSlice(a, kinds.items);
        kinds = with_implicit;
    }
    return .{ .kinds = kinds.items, .frags = merged, .dispatch = buildDispatch(kinds.items) };
}

/// Maps a merge failure of a `[tokens]` collection to its grammar error.
fn tokensMergeError(diag: *ta.Diagnostic, failure: collection.MergeFailure) GrammarError {
    switch (failure) {
        .remove_without_extends => |name| {
            diag.setNote("[tokens] remove");
            diag.set(name, .table, 0, 0);
            return error.RemoveWithoutExtends;
        },
        .unknown_removed => |name| {
            diag.setNote("[tokens] remove: no kind");
            diag.set(name, .table, 0, 0);
            return error.UnknownRemovedName;
        },
        .declared_and_removed => |name| {
            diag.setNote("[tokens]");
            diag.set(name, .table, 0, 0);
            return error.DeclaredAndRemoved;
        },
    }
}

// ---- Preset loading ------------------------------------------------------------

// ---- tokenization over a resolved vocabulary ----------------------------

/// The `[keywords]` overlay in one place: an identifier-class token
/// whose text is in the table emits as a keyword token.
pub fn promote(class: TokenClass, text: []const u8, keyword_table: ?[]const []const u8) TokenClass {
    if (class != .identifier) return class;
    const kt = keyword_table orelse return class;
    for (kt) |w| {
        if (std.mem.eql(u8, w, text)) return .keyword;
    }
    return class;
}

/// Tokenizes with a resolved vocabulary: per position, kinds whose
/// first-byte dispatch entry holds the byte run their programs, the
/// `Chooser` (rule `longest`: the longest match wins, ties go to the
/// earlier kind) picks the winner, and
/// unmatched bytes skip by one. Structural tokens come from the shared
/// `Scanner`.
pub fn tokenize(source: []const u8, vocab: *const Vocabulary, keyword_table: ?[]const []const u8, comments: types.CommentConfig, allocator: std.mem.Allocator, stats: ?*rec.Stats) ![]tokenizer.Token {
    if (source.len == 0) return &.{};
    var sc = tokenizer.Scanner.init(source, comments, allocator);
    var dummy_stats: rec.Stats = .{};
    scan: while (!sc.done()) {
        if (try sc.stepStructural()) continue :scan;
        const i = sc.i;
        // Fast path: one dispatched kind means the winner rule has nothing
        // to choose between, so run that kind alone.
        if (vocab.dispatch.only(source[i])) |idx| {
            const end_opt = if (stats) |s| rec.match(true, vocab.kinds[idx].program, source, i, s) else rec.match(false, vocab.kinds[idx].program, source, i, &dummy_stats);
            const end = end_opt orelse i;
            if (end > i) {
                const kind = vocab.kinds[idx];
                try sc.emit(promote(kind.class, source[i..end], keyword_table), i, end, idx);
            } else {
                sc.skipUnclaimed();
            }
            continue :scan;
        }
        var cands: [255]rec.Candidate = undefined;
        var ends: [255]usize = undefined;
        var ncand: usize = 0;
        kinds: for (vocab.kinds, 0..) |kind, idx| {
            if (!vocab.dispatch.has(source[i], idx)) continue :kinds;
            const end_opt = if (stats) |s| rec.match(true, kind.program, source, i, s) else rec.match(false, kind.program, source, i, &dummy_stats);
            if (end_opt) |end| {
                if (end > i) {
                    cands[ncand] = .{ .kind_index = @intCast(idx), .len = end - i };
                    ends[ncand] = end;
                    ncand += 1;
                }
            }
        }
        const winner = rec.choose(.longest, cands[0..ncand]) orelse {
            sc.skipUnclaimed();
            continue :scan;
        };
        var end: usize = i;
        for (cands[0..ncand], ends[0..ncand]) |cand, cand_end| {
            if (cand.kind_index == winner) end = cand_end;
        }
        const kind = vocab.kinds[winner];
        try sc.emit(promote(kind.class, source[i..end], keyword_table), i, end, winner);
    }
    return sc.finish();
}
