//! The pattern-table parsers: sequence elements, capture/count/extent/embed/
//! constraint/leading-comment tables and the shared delimiter/field-claim
//! checks. Builds `grammar_model` values from TOML through `load_ctx.LoadCtx`.
//! Never imports `loader.zig`.
const brackets_mod = @import("brackets.zig");
const grammar_model = @import("grammar_model.zig");
const load_ctx = @import("load_ctx.zig");
const schema = @import("grammar_schema");
const std = @import("std");
const token_vocab = @import("token_vocab.zig");
const toml_access = @import("toml_access.zig");
const types = @import("types.zig");
const utf8 = @import("../utf8.zig");

const Capture = grammar_model.Capture;
const CommentConfig = types.CommentConfig;
const CommentRunSpec = grammar_model.CommentRunSpec;
const ComposableMatcher = grammar_model.ComposableMatcher;
const Constraint = grammar_model.Constraint;
const ConstraintType = grammar_model.ConstraintType;
const CountSpec = grammar_model.CountSpec;
const EmbedFrom = grammar_model.EmbedFrom;
const EmbedSpec = grammar_model.EmbedSpec;
const ExtentMode = grammar_model.ExtentMode;
const ExtentSpec = grammar_model.ExtentSpec;
const GrammarError = types.GrammarError;
const KindRef = grammar_model.KindRef;
const LoadCtx = load_ctx.LoadCtx;
const Node = toml_access.Node;
const Pattern = grammar_model.Pattern;
const PositionConstraint = grammar_model.PositionConstraint;
const Reader = toml_access.Reader;
const SequenceElement = grammar_model.SequenceElement;
const TextConstraint = grammar_model.TextConstraint;
const hasRow = load_ctx.hasRow;
const rowKey = load_ctx.rowKey;
const rowMissing = load_ctx.rowMissing;

/// The punctuation rule: a quoted literal is punctuation when the grammar's
/// own vocabulary tokenizes it as exactly one token that spans the whole
/// literal and whose class is operator, symbol or delimiter. No character
/// table: the literal's script and length do not matter.
fn isPunctuation(s: []const u8, vocab: *const token_vocab.Vocabulary, allocator: std.mem.Allocator) GrammarError!bool {
    const toks = try token_vocab.tokenize(s, vocab, null, CommentConfig.none, allocator, null);
    defer allocator.free(toks);
    if (toks.len != 1 or toks[0].start != 0 or toks[0].end != s.len) return false;
    return switch (toks[0].kind) {
        .operator, .symbol, .delimiter => true,
        else => false,
    };
}

/// Resolves a kind name against the fixed default Kind_Table. Unknown name → null.
/// The single resolution point a later grammar-defined-token-kinds feature swaps.
fn resolveKind(name: []const u8) ?KindRef {
    if (std.mem.eql(u8, name, "IDENTIFIER")) return .{ .one = .identifier };
    if (std.mem.eql(u8, name, "NUMBER")) return .{ .one = .number };
    if (std.mem.eql(u8, name, "STRING")) return .{ .one = .string };
    return null;
}

/// Resolves a kind name against the default table first, then the grammar's
/// resolved [tokens] vocabulary, then the `[comments.kinds]` names
/// (`comment_kinds[i]` is kind id `i + 1`). Unknown name → null.
fn vocabKindRef(name: []const u8, vocab: *const token_vocab.Vocabulary, comment_kinds: []const []const u8) ?KindRef {
    if (resolveKind(name)) |r| return r;
    for (vocab.kinds, 0..) |def, id| {
        if (std.mem.eql(u8, def.name, name)) return .{ .id = id };
    }
    for (comment_kinds, 0..) |ck, i| {
        if (std.mem.eql(u8, ck, name)) return .{ .comment_kind = i + 1 };
    }
    return null;
}

/// Parses the tail of a $field:KIND sequence element: only bare "KIND" is
/// accepted (single-token capture); any `(` is rejected. Separator/suffix
/// behavior comes from `[[patterns.capture]]` tables, not from the tail.
fn parseCaptureTail(tail: []const u8, vocab: *const token_vocab.Vocabulary, comment_kinds: []const []const u8) GrammarError!KindRef {
    if (std.mem.indexOfScalar(u8, tail, '(') != null) return error.ParenthesizedCaptureParam;
    return vocabKindRef(tail, vocab, comment_kinds) orelse error.InvalidKindName;
}

const ExtentKeys = struct { open: bool, close: bool, terminator: bool, terminator_capture: bool, at_column: bool };
const ExtentKind = enum { balanced, terminator, terminator_capture };

/// The mode matrix: pure; picks the extent mode from the keys present, applying
/// the six conflict and completeness rules in order.
fn extentKind(keys: ExtentKeys) GrammarError!ExtentKind {
    if (keys.terminator_capture and (keys.terminator or keys.open or keys.close)) return error.TerminatorCaptureConflict;
    if (keys.terminator and (keys.open or keys.close)) return error.ExtentModeConflict;
    if (!keys.open and !keys.close and !keys.terminator and !keys.terminator_capture) return error.ExtentNoMode;
    if (keys.open != keys.close) return error.ExtentIncompleteBalanced;
    if (keys.at_column and !keys.terminator and !keys.terminator_capture) return error.ExtentAtColumnWithoutTerminator;
    if (keys.terminator) return .terminator;
    if (keys.terminator_capture) return .terminator_capture;
    return .balanced;
}

fn terminatorMode(ctx: LoadCtx, et: Node, claims: FieldClaims, kind: ExtentKind, at_column: bool) GrammarError!ExtentMode {
    var terminator: []const u8 = "";
    var terminator_capture: ?[]const u8 = null;
    if (kind == .terminator) {
        terminator = try readDelimiter(ctx, et, schema.patterns_extent, "terminator");
    } else {
        const cap_name = try ctx.r.reqString(et, comptime rowKey(schema.patterns_extent, "terminator_capture"), error.InvalidExtentDelimiter);
        if (cap_name.len == 0) return error.InvalidExtentDelimiter;
        if (findCapture(claims.captures, cap_name) == null) return error.TerminatorCaptureNotCapture;
        terminator_capture = try ctx.allocator.dupe(u8, cap_name);
    }
    var at_col: ?u16 = null;
    if (at_column) {
        const col = (try ctx.r.optInt(et, comptime rowKey(schema.patterns_extent, "at_column"), 0, 65535)).?;
        at_col = std.math.cast(u16, col) orelse return error.InvalidExtentAtColumn;
    }
    return .{ .terminator = .{
        .terminator = terminator,
        .capture = terminator_capture,
        .at_column = at_col,
    } };
}

fn balancedMode(ctx: LoadCtx, et: Node, brackets: []const types.BracketPair, nest_spec: brackets_mod.NestSpec) GrammarError!ExtentMode {
    const open_delim = try readDelimiter(ctx, et, schema.patterns_extent, "open");
    const close_delim = try readDelimiter(ctx, et, schema.patterns_extent, "close");
    const nest = try brackets_mod.resolveNest(ctx, brackets, open_delim, close_delim, nest_spec);
    return .{ .balanced = .{
        .open = open_delim,
        .close = close_delim,
        .nest = nest,
    } };
}

/// Parses and validates the optional `[[patterns.extent]]` table on a pattern.
/// Absent/invalid-length-0 ⇒ null (byte-identical path). Runs after captures
/// and count specs exist so field-collision checks see both lists.
fn parseExtentSpec(
    ctx: LoadCtx,
    pattern_table: Node,
    claims: FieldClaims,
    brackets: []const types.BracketPair,
) GrammarError!?ExtentSpec {
    const extent_list = (try ctx.r.optTableArray(pattern_table, rowKey(schema.patterns, "extent"))) orelse return null;
    if (extent_list.len() > 1) return error.TooManyExtentTables;
    if (extent_list.len() == 0) return null;
    const et = ctx.enter(schema.patterns_extent, extent_list.at(0));

    const field_row = comptime schema.get(schema.patterns_extent, "field");
    const field_str = try ctx.r.reqString(et, comptime rowKey(schema.patterns_extent, "field"), @field(GrammarError, field_row.missing));
    try checkBounded(field_str, 64, error.InvalidExtentField);
    try rejectReserved(ctx.r, field_str, error.ReservedFieldName);
    const field = try ctx.allocator.dupe(u8, field_str);

    const keys: ExtentKeys = .{
        .open = hasRow(et, schema.patterns_extent, "open"),
        .close = hasRow(et, schema.patterns_extent, "close"),
        .terminator = hasRow(et, schema.patterns_extent, "terminator"),
        .terminator_capture = hasRow(et, schema.patterns_extent, "terminator_capture"),
        .at_column = hasRow(et, schema.patterns_extent, "at_column"),
    };
    const kind = try extentKind(keys);

    const nest_spec = try brackets_mod.readNest(ctx, et, schema.patterns_extent);
    switch (nest_spec) {
        .none => {},
        else => if (kind != .balanced) return error.ExtentNestWithoutBalanced,
    }

    const mode: ExtentMode = switch (kind) {
        .balanced => try balancedMode(ctx, et, brackets, nest_spec),
        .terminator, .terminator_capture => try terminatorMode(ctx, et, claims, kind, keys.at_column),
    };

    try claimField(.{ .captures = claims.captures, .counts = claims.counts }, field, error.DuplicateExtentField);

    return .{ .field = field, .mode = mode };
}

/// Parses and validates the optional `[[patterns.embed]]` table. It requires
/// an extent on the same pattern (the Interior is the extent's interior) and,
/// when `label` is present, that it names a declared capture.
fn parseEmbedSpec(
    ctx: LoadCtx,
    pattern_table: Node,
    captures: []const Capture,
    extent: ?ExtentSpec,
) GrammarError!?EmbedSpec {
    const embed_list = (try ctx.r.optTableArray(pattern_table, rowKey(schema.patterns, "embed"))) orelse return null;
    if (embed_list.len() > 1) return error.DuplicateEmbedTable;
    if (embed_list.len() == 0) return null;
    if (extent == null) return error.EmbedWithoutExtent;
    const et = ctx.enter(schema.patterns_embed, embed_list.at(0));

    const label = if (try ctx.read(?[]const u8, et, schema.patterns_embed, "label")) |name| blk: {
        if (findCapture(captures, name) == null) return error.EmbedLabelNotCapture;
        break :blk try ctx.allocator.dupe(u8, name);
    } else null;

    const from_text = (try ctx.read(?[]const u8, et, schema.patterns_embed, "from")).?;
    try ctx.requireAscii(schema.patterns_embed, "from", from_text);
    const from = std.meta.stringToEnum(EmbedFrom, from_text) orelse return error.InvalidEmbedFrom;

    return .{ .label = label, .from = from };
}

const SequenceElementResult = struct {
    element: SequenceElement,
    capture: ?Capture,
};

/// Parses a single pattern sequence string into a SequenceElement.
/// Handles trailing `?` suffix for optional elements. The grammar's
/// `[comments.kinds]` names are a second source of kind references
/// (`comment_kinds[i]` is kind id `i + 1`); `&.{}` for none.
pub fn parseSequenceElementK(raw: []const u8, position: usize, allocator: std.mem.Allocator, vocab: *const token_vocab.Vocabulary, comment_kinds: []const []const u8) GrammarError!SequenceElementResult {
    // Check for trailing `?` suffix (optional element)
    var s = raw;
    var optional = false;
    if (s.len > 1 and s[s.len - 1] == '?') {
        optional = true;
        s = s[0 .. s.len - 1];
    }

    // Capture: $field:KIND — kind resolved via vocabKindRef.
    if (s.len > 0 and s[0] == '$') {
        // The field name: the shared name rule, ended by `:`.
        const colon_idx = 1 + utf8.nameLen(s[1..], ":");
        if (colon_idx >= s.len or s[colon_idx] != ':') return error.InvalidCaptureFormat;
        if (colon_idx < 2) return error.InvalidCaptureFormat; // need at least $x
        const field_name = try allocator.dupe(u8, s[1..colon_idx]);
        const tail = s[colon_idx + 1 ..];
        const kind = try parseCaptureTail(tail, vocab, comment_kinds);
        const cap = Capture{
            .field_name = field_name,
            .position = position,
        };
        const matcher = ComposableMatcher{ .kind = kind, .capture = cap };
        return .{ .element = .{ .matcher = matcher, .is_optional = optional }, .capture = cap };
    }
    // Kind wildcards: identifier, number (string added in task 5)
    if (std.mem.eql(u8, s, "identifier")) {
        return .{ .element = .{ .matcher = .{ .kind = .{ .one = .identifier } }, .is_optional = optional }, .capture = null };
    }
    if (std.mem.eql(u8, s, "number")) {
        return .{ .element = .{ .matcher = .{ .kind = .{ .one = .number } }, .is_optional = optional }, .capture = null };
    }
    if (std.mem.eql(u8, s, "string")) {
        return .{ .element = .{ .matcher = .{ .kind = .{ .one = .string } }, .is_optional = optional }, .capture = null };
    }
    // Grammar vocabulary kind wildcards: bare kind name matches any token of that kind.
    {
        for (vocab.kinds, 0..) |def, id| {
            if (std.mem.eql(u8, s, def.name)) {
                return .{ .element = .{ .matcher = .{ .kind = .{ .id = id } }, .is_optional = optional }, .capture = null };
            }
        }
        for (comment_kinds, 0..) |name, i| {
            if (std.mem.eql(u8, s, name)) {
                return .{ .element = .{ .matcher = .{ .kind = .{ .comment_kind = i + 1 } }, .is_optional = optional }, .capture = null };
            }
        }
    }
    // EXACT KIND matching (Name:KIND) — not starting with '$'
    if (s[0] != '$') {
        const colon_idx = utf8.nameLen(s, ":");
        if (colon_idx < s.len and s[colon_idx] == ':') {
            if (colon_idx > 0) {
                const kind_name = s[colon_idx + 1 ..];
                if (kind_name.len == 0) return error.InvalidKindName;
                const kind = vocabKindRef(kind_name, vocab, comment_kinds) orelse return error.InvalidKindName;
                const exact_text = try allocator.dupe(u8, s[0..colon_idx]);
                return .{ .element = .{ .matcher = .{ .kind = kind, .text = .{ .exact = exact_text } }, .is_optional = optional }, .capture = null };
            }
        }
    }
    // Punctuation literal: one operator, symbol or delimiter token of the vocabulary.
    if (try isPunctuation(s, vocab, allocator)) {
        return .{ .element = .{ .matcher = .{ .kind = .punctuation, .text = .{ .exact = try allocator.dupe(u8, s) } }, .is_optional = optional }, .capture = null };
    }
    // Keyword literal
    return .{ .element = .{ .matcher = .{ .kind = .{ .one = .keyword }, .text = .{ .exact = try allocator.dupe(u8, s) } }, .is_optional = optional }, .capture = null };
}

pub fn parsePattern(
    ctx: LoadCtx,
    pattern_table_in: Node,
    tokens_vocab: *const token_vocab.Vocabulary,
    comment_kinds: []const []const u8,
    brackets: []const types.BracketPair,
) GrammarError!Pattern {
    const pattern_table = ctx.enter(schema.patterns, pattern_table_in);
    const type_name = if (try ctx.r.optString(pattern_table, rowKey(schema.patterns, "type"))) |t|
        try ctx.allocator.dupe(u8, t)
    else
        return rowMissing(schema.patterns, "type");

    const seq_key = rowKey(schema.patterns, "sequence");
    const seq_val = (try ctx.r.optArrayExpecting(pattern_table, seq_key, .string_array)) orelse return rowMissing(schema.patterns, "sequence");
    if (seq_val.len() == 0) return rowMissing(schema.patterns, "sequence");

    var matchers: std.ArrayList(SequenceElement) = .empty;
    var captures: std.ArrayList(Capture) = .empty;

    for (0..seq_val.len()) |idx| {
        const item = try ctx.r.stringItemOf(seq_val.at(idx), seq_key);
        const result = try parseSequenceElementK(item, idx, ctx.allocator, tokens_vocab, comment_kinds);
        try matchers.append(ctx.allocator, result.element);
        if (result.capture) |cap| {
            try rejectReserved(ctx.r, cap.field_name, error.ReservedCaptureName);
            try captures.append(ctx.allocator, cap);
        }
    }

    // Phase B: [[patterns.capture]] tables — attach separator/suffix to a
    // field already declared bare in `sequence`.
    try applyCaptureTables(ctx, pattern_table, captures.items);

    const base_claims: FieldClaims = .{ .captures = captures.items };

    // Phase C: [[patterns.count]] tables.
    const count_specs = try parseCountTables(ctx, pattern_table, base_claims, brackets);

    // Phase D: [[patterns.extent]] tables (validated after captures and
    // count specs exist so field collisions are caught deterministically).
    const extent_spec = try parseExtentSpec(ctx, pattern_table, .{ .captures = captures.items, .counts = count_specs }, brackets);
    const embed_spec = try parseEmbedSpec(ctx, pattern_table, captures.items, extent_spec);

    // Phase E: [[patterns.leading_comment]] tables (after every other field
    // source, so collisions with captures, counts and the extent are all visible).
    const comment_runs = try parseLeadingComments(ctx, pattern_table, .{ .captures = captures.items, .counts = count_specs, .extent = extent_spec });

    return .{
        .comment_runs = comment_runs,
        .type_name = type_name,
        .sequence = try matchers.toOwnedSlice(ctx.allocator),
        .captures = try captures.toOwnedSlice(ctx.allocator),
        .count_specs = count_specs,
        .extent = extent_spec,
        .embed = embed_spec,
        .position = try parsePatternPosition(ctx, pattern_table),
        .prior = try parsePatternPrior(ctx, pattern_table),
        .constraints = try parsePatternConstraints(ctx, pattern_table),
    };
}

const max_delimiter_bytes = 8;

/// The one length rule: 1 to `max` bytes, else `err`.
pub fn checkBounded(text: []const u8, max: usize, err: GrammarError) GrammarError!void {
    if (text.len == 0 or text.len > max) return err;
}

/// A required string row of `table`, 1 to `max_delimiter_bytes` bytes, copied into the load allocator.
/// The error (wrong type, absent, empty, too long) is the row's `err`.
fn readDelimiter(ctx: LoadCtx, node: Node, comptime table: schema.Table, comptime row_name: []const u8) GrammarError![]const u8 {
    const row = comptime schema.get(table, row_name);
    comptime std.debug.assert(row.missing.len == 0 or std.mem.eql(u8, row.missing, row.err));
    const text = try ctx.r.reqString(node, comptime rowKey(table, row_name), @field(GrammarError, row.err));
    try checkBounded(text, max_delimiter_bytes, @field(GrammarError, row.err));
    return try ctx.allocator.dupe(u8, text);
}

/// The same for an optional row: null when the key is absent.
fn readOptDelimiter(ctx: LoadCtx, node: Node, comptime table: schema.Table, comptime row_name: []const u8) GrammarError!?[]const u8 {
    const row = comptime schema.get(table, row_name);
    const text = (try ctx.r.optString(node, comptime rowKey(table, row_name))) orelse return null;
    try checkBounded(text, max_delimiter_bytes, @field(GrammarError, row.err));
    return try ctx.allocator.dupe(u8, text);
}

/// Names of the fields already declared on one pattern.
const FieldClaims = struct {
    captures: []const Capture = &.{},
    counts: []const CountSpec = &.{},
    extent: ?ExtentSpec = null,
    comment_runs: []const CommentRunSpec = &.{},
};

/// The one duplicate-field check; `err` is the error of the table that claims `name`.
fn claimField(claims: FieldClaims, name: []const u8, err: GrammarError) GrammarError!void {
    for (claims.captures) |cap| {
        if (std.mem.eql(u8, cap.field_name, name)) return err;
    }
    for (claims.counts) |spec| {
        if (std.mem.eql(u8, spec.field, name)) return err;
    }
    if (claims.extent) |ext| {
        if (std.mem.eql(u8, ext.field, name)) return err;
    }
    for (claims.comment_runs) |spec| {
        if (std.mem.eql(u8, spec.field, name)) return err;
    }
}

/// Index of the first capture named `name`.
fn findCapture(captures: []const Capture, name: []const u8) ?usize {
    for (captures, 0..) |cap, i| {
        if (std.mem.eql(u8, cap.field_name, name)) return i;
    }
    return null;
}

/// The one reserved-name check: a capture or integer field named like a key
/// the event serializer writes itself fails with `err`, naming the field in `r.diag`.
fn rejectReserved(r: Reader, name: []const u8, err: GrammarError) GrammarError!void {
    if (!types.isReservedEventKey(name)) return;
    r.diag.set(name, .string, 0, 0);
    return err;
}

fn applyCaptureTables(
    ctx: LoadCtx,
    pattern_table: Node,
    captures: []Capture,
) GrammarError!void {
    if (try ctx.r.optTableArray(pattern_table, rowKey(schema.patterns, "capture"))) |capture_val| {
        for (0..capture_val.len()) |ct_idx| {
            const ct = ctx.enter(schema.patterns_capture, capture_val.at(ct_idx));
            const field_row = comptime schema.get(schema.patterns_capture, "field");
            const field = try ctx.r.reqString(ct, comptime rowKey(schema.patterns_capture, "field"), @field(GrammarError, field_row.missing));
            if (field.len == 0) return @field(GrammarError, field_row.missing);

            const cap_idx = findCapture(captures, field) orelse return error.UnknownCaptureField;
            const cap = &captures[cap_idx];
            if (cap.separator != null or cap.suffix_set != null) return error.DuplicateCaptureField;
            const sep_row = comptime schema.get(schema.patterns_capture, "separator");
            const suf_row = comptime schema.get(schema.patterns_capture, "suffix");
            const sep_has = ct.has(sep_row.name);
            const suf_has = ct.has(suf_row.name);
            if (!sep_has and !suf_has) return error.InvalidCaptureTable;
            if (try readOptDelimiter(ctx, ct, schema.patterns_capture, "separator")) |sep| {
                cap.separator = sep;
            }
            if (try readOptDelimiter(ctx, ct, schema.patterns_capture, "suffix")) |suf| {
                cap.suffix_set = suf;
            }
        }
    }
}

fn parseCountTables(
    ctx: LoadCtx,
    pattern_table: Node,
    claims: FieldClaims,
    brackets: []const types.BracketPair,
) GrammarError![]const CountSpec {
    var count_specs: std.ArrayList(CountSpec) = .empty;
    if (try ctx.r.optTableArray(pattern_table, rowKey(schema.patterns, "count"))) |count_val| {
        if (count_val.len() > 16) return error.TooManyCountTables;
        for (0..count_val.len()) |ct_idx| {
            const ct = ctx.enter(schema.patterns_count, count_val.at(ct_idx));
            const field_row = comptime schema.get(schema.patterns_count, "field");
            const field = try ctx.r.reqString(ct, comptime rowKey(schema.patterns_count, "field"), @field(GrammarError, field_row.missing));
            if (field.len == 0) return error.InvalidCountTable;
            try rejectReserved(ctx.r, field, error.ReservedFieldName);

            try claimField(.{ .captures = claims.captures, .counts = count_specs.items }, field, error.DuplicateCountField);

            const open = try readDelimiter(ctx, ct, schema.patterns_count, "open");
            const close = try readDelimiter(ctx, ct, schema.patterns_count, "close");
            const separator = try readDelimiter(ctx, ct, schema.patterns_count, "separator");

            const nest_spec = try brackets_mod.readNest(ctx, ct, schema.patterns_count);
            const nest = try brackets_mod.resolveNest(ctx, brackets, open, close, nest_spec);

            try count_specs.append(ctx.allocator, .{
                .field = try ctx.allocator.dupe(u8, field),
                .open = open,
                .close = close,
                .separator = separator,
                .nest = nest,
            });
        }
    }
    return try count_specs.toOwnedSlice(ctx.allocator);
}

/// A `[[patterns.leading_comment]]` string of 1 to `max` bytes; wrong type,
/// empty or too long is `InvalidLeadingComment`. Absent is null.
fn leadingString(ctx: LoadCtx, table: Node, comptime field_name: []const u8, max: usize) GrammarError!?[]const u8 {
    const v = (try ctx.r.optString(table, comptime rowKey(schema.patterns_leading_comment, field_name))) orelse return null;
    try checkBounded(v, max, error.InvalidLeadingComment);
    return try ctx.allocator.dupe(u8, v);
}

fn parseLeadingComments(
    ctx: LoadCtx,
    pattern_table: Node,
    claims: FieldClaims,
) GrammarError![]const CommentRunSpec {
    const tables = (try ctx.r.optTableArray(pattern_table, rowKey(schema.patterns, "leading_comment"))) orelse return &.{};
    if (tables.len() > 4) return error.TooManyLeadingComments;
    var specs: std.ArrayList(CommentRunSpec) = .empty;
    for (0..tables.len()) |idx| {
        const lt = ctx.enter(schema.patterns_leading_comment, tables.at(idx));
        const kind = (try leadingString(ctx, lt, "kind", 32)) orelse return rowMissing(schema.patterns_leading_comment, "kind");
        const field = (try leadingString(ctx, lt, "field", 64)) orelse return rowMissing(schema.patterns_leading_comment, "field");
        try rejectReserved(ctx.r, field, error.ReservedFieldName);
        try claimField(.{ .captures = claims.captures, .counts = claims.counts, .extent = claims.extent, .comment_runs = specs.items }, field, error.DuplicateLeadingCommentField);
        const default_join = comptime schema.defaultScalar(?[]const u8, schema.patterns_leading_comment, "join").?;
        const join = (try leadingString(ctx, lt, "join", 8)) orelse default_join;
        try specs.append(ctx.allocator, .{ .field = field, .kind = kind, .join = join });
    }
    return specs.toOwnedSlice(ctx.allocator);
}

fn parsePatternPosition(ctx: LoadCtx, pattern_table: Node) GrammarError!?PositionConstraint {
    if (try ctx.r.optString(pattern_table, rowKey(schema.patterns, "position"))) |pos_val| {
        try ctx.requireAscii(schema.patterns, "position", pos_val);
        if (std.mem.eql(u8, pos_val, "start")) return .start;
        return error.InvalidPositionValue;
    }
    return null;
}

fn parsePatternPrior(ctx: LoadCtx, pattern_table: Node) GrammarError!f32 {
    const val = try ctx.read(f32, pattern_table, schema.patterns, "prior");
    if (val <= 0.0 or val > 2.0) return error.InvalidPriorValue;
    return val;
}

fn parsePatternConstraints(
    ctx: LoadCtx,
    pattern_table: Node,
) GrammarError![]const Constraint {
    // Reject deprecated fields
    if (hasRow(pattern_table, schema.patterns, "exclude")) return error.DeprecatedField;
    if (hasRow(pattern_table, schema.patterns, "not_preceded_by")) return error.DeprecatedField;

    if (try ctx.r.optTableArray(pattern_table, rowKey(schema.patterns, "constraints"))) |constraints_val| {
        var constraint_list: std.ArrayList(Constraint) = .empty;
        for (0..constraints_val.len()) |ct_idx| {
            const ct = ctx.enter(schema.patterns_constraints, constraints_val.at(ct_idx));
            // Parse type
            const type_row = comptime schema.get(schema.patterns_constraints, "type");
            const type_str = try ctx.r.reqString(ct, comptime rowKey(schema.patterns_constraints, "type"), @field(GrammarError, type_row.missing));
            const constraint_type: ConstraintType = if (std.mem.eql(u8, type_str, "not"))
                .not
            else
                return error.InvalidConstraintType;

            // Parse depth
            const depth_row = comptime schema.get(schema.patterns_constraints, "depth");
            const depth_val = (try ctx.r.optInt(ct, comptime rowKey(schema.patterns_constraints, "depth"), 0, 255)) orelse return @field(GrammarError, depth_row.missing);
            const depth: u8 = std.math.cast(u8, depth_val) orelse return error.InvalidConstraintDepth;

            // Parse field (optional)
            const field: ?[]const u8 = if (try ctx.r.optString(ct, comptime rowKey(schema.patterns_constraints, "field"))) |f|
                try ctx.allocator.dupe(u8, f)
            else
                null;

            // Validate depth/field combination
            if (depth == 0 and field == null) return error.InvalidConstraintDepth;
            if (depth > 0 and field != null) return error.InvalidConstraintField;

            // Parse values
            const values_row = comptime schema.get(schema.patterns_constraints, "values");
            const values_key = comptime rowKey(schema.patterns_constraints, "values");
            const values_val = (try ctx.r.optArray(ct, values_key)) orelse return @field(GrammarError, values_row.missing);
            if (values_val.len() == 0) return error.InvalidConstraintValues;
            var vals: std.ArrayList([]const u8) = .empty;
            for (0..values_val.len()) |vi| {
                const item = try ctx.r.stringOf(values_val.at(vi), values_key);
                try vals.append(ctx.allocator, try ctx.allocator.dupe(u8, item));
            }

            try constraint_list.append(ctx.allocator, .{
                .type = constraint_type,
                .depth = depth,
                .field = field,
                .values = try vals.toOwnedSlice(ctx.allocator),
            });
        }
        return try constraint_list.toOwnedSlice(ctx.allocator);
    }
    return &.{};
}
