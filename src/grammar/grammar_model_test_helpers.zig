//! Shared generator for grammar-model properties: a model of the grammar
//! text forms, its renderer and the one-key mutations. Test-only.
const minish = @import("minish");
const std = @import("std");

const gen = minish.gen;

pub const LiteralPick = enum { foo, foz };
pub const SeparatorPick = enum { comma, semicolon };
pub const TerminatorPick = enum { dot, semi };
pub const CaptureName = enum { x, y };
pub const TypePick = enum { p, q };
pub const CountNest = enum { none, all, list };
pub const ExtentChoice = enum { none, balanced, terminator };
pub const PriorChoice = enum { none, half, full };

/// The choices the grammar-text generator draws from. `renderGrammar` turns one
/// model into valid grammar TOML text.
pub const GrammarModel = struct {
    literal: LiteralPick,
    separator: SeparatorPick,
    terminator: TerminatorPick,
    capture_name: CaptureName,
    type_name: TypePick,
    with_optional: bool,
    with_text_constraint: bool,
    with_capture_mods: bool,
    with_constraint: bool,
    count_nest: CountNest,
    extent: ExtentChoice,
    with_embed: bool,
    with_leading_comment: bool,
    position_start: bool,
    prior: PriorChoice,
};

pub const grammar_model_gen = gen.structure(GrammarModel, .{
    .literal = gen.enumValue(LiteralPick),
    .separator = gen.enumValue(SeparatorPick),
    .terminator = gen.enumValue(TerminatorPick),
    .capture_name = gen.enumValue(CaptureName),
    .type_name = gen.enumValue(TypePick),
    .with_optional = gen.boolean(),
    .with_text_constraint = gen.boolean(),
    .with_capture_mods = gen.boolean(),
    .with_constraint = gen.boolean(),
    .count_nest = gen.enumValue(CountNest),
    .extent = gen.enumValue(ExtentChoice),
    .with_embed = gen.boolean(),
    .with_leading_comment = gen.boolean(),
    .position_start = gen.boolean(),
    .prior = gen.enumValue(PriorChoice),
});

pub fn separatorText(pick: SeparatorPick) []const u8 {
    return switch (pick) {
        .comma => ",",
        .semicolon => ";",
    };
}

pub fn terminatorText(pick: TerminatorPick) []const u8 {
    return switch (pick) {
        .dot => ".",
        .semi => ";",
    };
}

/// The words the rendered `[keywords]` section declares.
pub const keyword_words = [_][]const u8{ "foo", "foz" };
/// The `[comments]` and `[brackets]` sections `renderGrammar` writes, each
/// once (a property that varies them replaces these exact texts).
pub const comments_section = "[comments]\nline = [\"#\"]\n\n[comments.kinds]\ndoc = [\"##\"]\n\n";
pub const brackets_section = "[brackets]\nextends = \"c_family\"\n\n";

/// Renders one model as valid grammar TOML text.
pub fn renderGrammar(a: std.mem.Allocator, m: GrammarModel) ![]const u8 {
    var aw: std.Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    const capture = @tagName(m.capture_name);

    try w.writeAll("[language]\nname = \"gen\"\nextensions = [\".gen\"]\n\n");
    try w.writeAll("[keywords]\nkw = [");
    for (keyword_words, 0..) |word, i| {
        if (i > 0) try w.writeAll(", ");
        try w.print("\"{s}\"", .{word});
    }
    try w.writeAll("]\n\n");
    try w.writeAll(comments_section);
    try w.writeAll(brackets_section);

    try w.print("[[patterns]]\ntype = \"{s}\"\nsequence = [\"{s}\", \"${s}:IDENTIFIER\", \"(\"", .{ @tagName(m.type_name), @tagName(m.literal), capture });
    try w.writeAll(if (m.with_optional) ", \"bar?\"" else ", \"bar\"");
    if (m.with_text_constraint) try w.writeAll(", \"Config:IDENTIFIER\"");
    try w.writeAll("]\n");
    if (m.position_start) try w.writeAll("position = \"start\"\n");
    switch (m.prior) {
        .none => {},
        .half => try w.writeAll("prior = 0.5\n"),
        .full => try w.writeAll("prior = 2.0\n"),
    }

    if (m.with_capture_mods) {
        try w.print("\n[[patterns.capture]]\nfield = \"{s}\"\nseparator = \".\"\nsuffix = \"!?\"\n", .{capture});
    }
    if (m.with_constraint) {
        try w.writeAll("\n[[patterns.constraints]]\ntype = \"not\"\ndepth = 5\nvalues = [\"a\"]\n");
    }

    try w.print("\n[[patterns.count]]\nfield = \"args\"\nopen = \"(\"\nclose = \")\"\nseparator = \"{s}\"\n", .{separatorText(m.separator)});
    switch (m.count_nest) {
        .none => {},
        .all => try w.writeAll("nest = \"all\"\n"),
        .list => try w.writeAll("nest = [\"square\"]\n"),
    }

    switch (m.extent) {
        .none => {},
        .balanced => try w.writeAll("\n[[patterns.extent]]\nfield = \"body_end\"\nopen = \"{\"\nclose = \"}\"\n"),
        .terminator => try w.print("\n[[patterns.extent]]\nfield = \"line_end\"\nterminator = \"{s}\"\n", .{terminatorText(m.terminator)}),
    }
    if (m.with_embed and m.extent != .none) {
        try w.print("\n[[patterns.embed]]\nlabel = \"{s}\"\nfrom = \"next_line\"\n", .{capture});
    }
    if (m.with_leading_comment) {
        try w.writeAll("\n[[patterns.leading_comment]]\nkind = \"doc\"\nfield = \"doc\"\n");
    }
    return aw.toOwnedSlice();
}

pub fn hasOptional(m: GrammarModel) bool {
    return m.with_optional;
}
pub fn hasCaptureMods(m: GrammarModel) bool {
    return m.with_capture_mods;
}
pub fn hasCountNest(m: GrammarModel) bool {
    return m.count_nest != .none;
}
pub fn hasBalancedExtent(m: GrammarModel) bool {
    return m.extent == .balanced;
}
pub fn hasTerminatorExtent(m: GrammarModel) bool {
    return m.extent == .terminator;
}
pub fn hasConstraint(m: GrammarModel) bool {
    return m.with_constraint;
}
pub fn hasEmbed(m: GrammarModel) bool {
    return m.with_embed and m.extent != .none;
}
pub fn hasLeadingComment(m: GrammarModel) bool {
    return m.with_leading_comment;
}

// ---- Property 1 ------------------------------------------------------------

/// A layout-only variant of `text`: a comment line, a blank line after every
/// line, and two keys of the count table in another order. TOML gives it the
/// same meaning.
pub fn layoutVariant(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    var aw: std.Io.Writer.Allocating = .init(a);
    const w = &aw.writer;
    try w.writeAll("# a layout-only variant: extra whitespace, a comment, keys reordered\n\n");
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (std.mem.eql(u8, line, "separator = \",\"") or std.mem.eql(u8, line, "separator = \";\"")) {
            try w.print("{s}\n\nopen = \"(\"\n\nclose = \")\"\n\n", .{line});
            continue;
        }
        if (std.mem.startsWith(u8, line, "open = \"(\"") or std.mem.startsWith(u8, line, "close = \")\"")) continue;
        try w.print("{s}\n\n", .{line});
    }
    return aw.toOwnedSlice();
}

// ---- Property 2 ------------------------------------------------------------

pub const Mutation = enum { literal, optional, separator, extent, prior, capture, type };

pub const MutationCase = struct {
    grammar: GrammarModel,
    mutation: Mutation,
};

pub const mutation_case_gen = gen.structure(MutationCase, .{
    .grammar = grammar_model_gen,
    .mutation = gen.enumValue(Mutation),
});

pub fn nextEnum(comptime E: type, v: E) E {
    const fields = @typeInfo(E).@"enum".fields;
    const i: usize = @intFromEnum(v);
    return @enumFromInt((i + 1) % fields.len);
}

/// Applies one mutation of a compared key. Every arm changes exactly one key:
/// a literal's text, `?` on the `bar` element, the count separator, an extent key,
/// `prior`, a capture name or a `type`.
pub fn applyMutation(m: GrammarModel, which: Mutation) GrammarModel {
    var out = m;
    switch (which) {
        .literal => out.literal = nextEnum(LiteralPick, m.literal),
        .optional => out.with_optional = !m.with_optional,
        .separator => out.separator = nextEnum(SeparatorPick, m.separator),
        .extent => {
            if (m.extent == .terminator) {
                out.terminator = nextEnum(TerminatorPick, m.terminator);
            } else {
                // `renderGrammar` writes an embed table only with an extent, so
                // clear the flag when the original had none: the text then
                // differs by the extent table alone.
                if (m.extent == .none) out.with_embed = false;
                out.extent = .terminator;
            }
        },
        .prior => out.prior = nextEnum(PriorChoice, m.prior),
        .capture => out.capture_name = nextEnum(CaptureName, m.capture_name),
        .type => out.type_name = nextEnum(TypePick, m.type_name),
    }
    return out;
}
