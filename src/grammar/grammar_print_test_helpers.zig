//! Test-side grammar printer (spec grammar-load-cleanup, Phase A).
//!
//! The printer (`formatGrammar` and its section writers), the part printer
//! (`printPart` and the char-set spec writer) and the TOML string escaper
//! live here as test support. `PrintInput` pairs the parsed `Grammar` with the
//! two declared facts the production struct no longer carries: the
//! `[keywords]` categories and the declared `[tokens]` section.
const json_escape = @import("../output/json_escape.zig");
const load_ctx = @import("load_ctx.zig");
const loader = @import("loader.zig");
const std = @import("std");
const token_parts = @import("token_parts.zig");
const token_vocab = @import("token_vocab.zig");
const toml_access = @import("toml_access.zig");
const LoadCtx = load_ctx.LoadCtx;

const CharClass = token_parts.CharClass;
const Part = token_parts.Part;
const Grammar = loader.Grammar;
const Pattern = loader.Pattern;
const EvidenceWeights = loader.EvidenceWeights;

pub const KeywordCategory = struct {
    name: []const u8,
    keywords: []const []const u8,
};

pub const PrintInput = struct {
    grammar: loader.Grammar,
    keyword_categories: []const KeywordCategory = &.{},
    declared: token_vocab.Declared = .{ .preset_name = null, .removes = &.{}, .kinds = &.{}, .frags = &.{} },
    declares_brackets: bool = false,
};

/// Builds the test-side input from a grammar source: the parsed grammar plus
/// the `[keywords]` categories (file order) and declared `[tokens]` section
/// re-read from the same bytes (test code only).
pub fn inputFromSource(source: []const u8, allocator: std.mem.Allocator) !PrintInput {
    const grammar = try loader.parseGrammar(source, allocator);
    var doc = try toml_access.parseDocument(allocator, source);
    defer doc.deinit();
    const root = toml_access.Node.wrap(doc.root);
    var diag: toml_access.Diagnostic = .{};
    const r = toml_access.Reader{ .diag = &diag };
    const keywords_key: toml_access.Key = .{ .name = "keywords", .path = "keywords" };
    var categories: std.ArrayList(KeywordCategory) = .empty;
    if (try r.optTable(root, keywords_key)) |kw_table| {
        var kw_it = try r.tableEntries(kw_table, keywords_key);
        while (kw_it.next()) |entry| {
            var path_buf: [128]u8 = undefined;
            const kw_path = std.fmt.bufPrint(&path_buf, "[keywords] {s}", .{entry.key}) catch "[keywords]";
            const items = (try r.optStringArray(kw_table, .{ .name = entry.key, .path = kw_path }, allocator)).?;
            defer allocator.free(items);
            const kws = try allocator.alloc([]const u8, items.len);
            for (items, 0..) |item, i| kws[i] = try allocator.dupe(u8, item);
            try categories.append(allocator, .{
                .name = try allocator.dupe(u8, entry.key),
                .keywords = kws,
            });
        }
    }
    const declared: token_vocab.Declared = if (try r.optTable(root, .{ .name = "tokens", .path = "tokens" })) |tokens_node|
        try token_vocab.parseTokensSection(LoadCtx{ .r = r, .allocator = allocator }, tokens_node)
    else
        .{ .preset_name = null, .removes = &.{}, .kinds = &.{}, .frags = &.{} };
    return .{
        .grammar = grammar,
        .keyword_categories = try categories.toOwnedSlice(allocator),
        .declared = declared,
    };
}

/// True when the source declares a `[tokens]` section with any of its four
/// fields (matching the removed `Grammar.tokens_declared` test).
pub fn declaresTokens(source: []const u8, allocator: std.mem.Allocator) !bool {
    const input = try inputFromSource(source, allocator);
    const d = input.declared;
    return d.preset_name != null or d.removes.len != 0 or d.kinds.len != 0 or d.frags.len != 0;
}

/// Writes `s` as the body of a TOML basic string, without surrounding quotes:
/// the JSON escape table (every escape in it is valid TOML) plus DEL (0x7F),
/// which TOML forbids raw and JSON allows.
fn writeTomlEscaped(w: anytype, s: []const u8) !void {
    var rest = s;
    while (std.mem.indexOfScalar(u8, rest, 0x7F)) |del| {
        try json_escape.writeJsonEscaped(w, rest[0..del]);
        try w.writeAll("\\u007f");
        rest = rest[del + 1 ..];
    }
    try json_escape.writeJsonEscaped(w, rest);
}

// ---- part printer -----------------------------------------------------------

/// Worst case of `writeCharSetSpec`: two bytes per member, five per two-member range.
const max_spec_len = 640;

/// The exact inverse of `SpecItems`: writes the spec text of `cc` with the
/// spec's own escapes, so `compileCharSet` of the text gives `cc` back.
fn writeCharSetSpec(cc: CharClass, w: anytype) !void {
    var b: usize = 0;
    while (b < 256) {
        if (!cc.contains(@intCast(b))) {
            b += 1;
            continue;
        }
        var run_end = b + 1;
        while (run_end < 256 and cc.contains(@intCast(run_end))) run_end += 1;
        if (b < 0x80 and run_end - b >= 2) {
            const ascii_end = @min(run_end, 0x80);
            try writeSpecAtom(@intCast(b), w);
            if (ascii_end - b >= 2) {
                try w.writeByte('-');
                try writeSpecAtom(@intCast(ascii_end - 1), w);
            }
            b = ascii_end;
        } else {
            try writeSpecAtom(@intCast(b), w);
            b += 1;
        }
    }
}

fn writeSpecAtom(c: u8, w: anytype) !void {
    if (c == '-' or c == '\\') try w.writeByte('\\');
    try w.writeByte(c);
}

/// Writes the char-set spec of `cc` as the body of a TOML basic string.
fn writeSpecString(cc: CharClass, w: anytype) !void {
    var buf: [max_spec_len]u8 = undefined;
    var spec: std.Io.Writer = .fixed(&buf);
    try writeCharSetSpec(cc, &spec);
    try writeTomlEscaped(w, spec.buffered());
}

// ---- printer ----------------------------------------------------------------

fn printTomlString(w: anytype, s: []const u8) error{WriteFailed}!void {
    try w.writeByte('"');
    try writeTomlEscaped(w, s);
    try w.writeByte('"');
}

fn printPartList(w: anytype, parts: []const Part) error{ OutOfMemory, WriteFailed }!void {
    try w.writeByte('[');
    for (parts, 0..) |part, i| {
        if (i > 0) try w.writeAll(", ");
        try printPart(w, part);
    }
    try w.writeByte(']');
}

fn printPartOrList(w: anytype, parts: []const Part) error{ OutOfMemory, WriteFailed }!void {
    if (parts.len == 1) {
        try printPart(w, parts[0]);
    } else {
        try printPartList(w, parts);
    }
}

/// Writes `part` as a TOML part value; the exact inverse of `walk`.
pub fn printPart(w: anytype, part: Part) error{ OutOfMemory, WriteFailed }!void {
    switch (part) {
        .text => |s| try printTomlString(w, s),
        .one_of => |cc| {
            try w.writeAll("{ one_of = \"");
            try writeSpecString(cc, w);
            try w.writeAll("\" }");
        },
        .zero_or_more => |cc| {
            try w.writeAll("{ zero_or_more = \"");
            try writeSpecString(cc, w);
            try w.writeAll("\" }");
        },
        .one_or_more => |cc| {
            try w.writeAll("{ one_or_more = \"");
            try writeSpecString(cc, w);
            try w.writeAll("\" }");
        },
        .fragment => |name| {
            try w.writeAll("{ fragment = ");
            try printTomlString(w, name);
            try w.writeAll(" }");
        },
        .until => |u| {
            try w.writeAll("{ until = ");
            if (u.escape) |esc| {
                try w.writeAll("{ close = ");
                try printTomlString(w, u.close);
                try w.writeAll(", escape = ");
                try printTomlString(w, &.{esc});
                try w.writeAll(" } }");
            } else {
                try printTomlString(w, u.close);
                try w.writeAll(" }");
            }
        },
        .optional => |parts| {
            try w.writeAll("{ optional = ");
            try printPartOrList(w, parts);
            try w.writeAll(" }");
        },
        .choice => |alts| {
            try w.writeAll("{ choice = [");
            for (alts, 0..) |alt, i| {
                if (i > 0) try w.writeAll(", ");
                try printPartOrList(w, alt);
            }
            try w.writeAll("] }");
        },
        .seq => |parts| try printPartList(w, parts),
    }
}

// ---- grammar printer --------------------------------------------------------

pub fn formatGrammar(input: PrintInput, allocator: std.mem.Allocator) ![]const u8 {
    var aw: std.Io.Writer.Allocating = .init(allocator);
    const w = &aw.writer;
    const grammar = input.grammar;
    try writeLanguageSection(w, grammar);
    try writeKeywordsSection(w, input);
    try writeBracketsSection(w, input);
    try writePatternsSection(w, grammar);
    try writeBlocksSection(w, grammar);
    try writeCommentsSection(w, grammar);
    try writeWeightsSection(w, grammar);
    try writeTokensSection(w, input);
    return aw.toOwnedSlice();
}

fn writeLanguageSection(w: anytype, grammar: Grammar) !void {
    if (grammar.language == null and !grammar.prose_role) return;
    try w.writeAll("[language]\n");
    if (grammar.language) |name| {
        try w.writeAll("name = \"");
        try writeTomlEscaped(w, name);
        try w.writeAll("\"\n");
    }
    if (grammar.extensions.len > 0) {
        try w.writeAll("extensions = [");
        for (grammar.extensions, 0..) |ext, i| {
            if (i > 0) try w.writeAll(", ");
            try w.writeAll("\"");
            try writeTomlEscaped(w, ext);
            try w.writeAll("\"");
        }
        try w.writeAll("]\n");
    }
    if (grammar.prose_role) try w.writeAll("role = \"prose\"\n");
    try w.writeAll("\n");
}

fn writeKeywordsSection(w: anytype, input: PrintInput) !void {
    if (input.keyword_categories.len > 0) {
        try w.writeAll("[keywords]\n");
        for (input.keyword_categories) |cat| {
            try w.writeAll(cat.name);
            try w.writeAll(" = [");
            for (cat.keywords, 0..) |kw, i| {
                if (i > 0) try w.writeAll(", ");
                try w.writeAll("\"");
                try writeTomlEscaped(w, kw);
                try w.writeAll("\"");
            }
            try w.writeAll("]\n");
        }
        try w.writeAll("\n");
    }
}

fn writePatternsSection(w: anytype, grammar: Grammar) !void {
    for (grammar.patterns) |pattern| try writePattern(w, grammar, pattern);
}

fn writePattern(w: anytype, grammar: Grammar, pattern: Pattern) !void {
    try w.writeAll("[[patterns]]\ntype = \"");
    try writeTomlEscaped(w, pattern.type_name);
    try w.writeAll("\"\n");
    try writeSequence(w, grammar, pattern);
    if (pattern.position) |pos| {
        switch (pos) {
            .start => try w.writeAll("position = \"start\"\n"),
        }
    }
    if (pattern.prior != 1.0) try w.print("prior = {d}\n", .{pattern.prior});
    try writeConstraints(w, pattern);
    try writeCaptureTables(w, pattern);
    try writeCountTables(w, pattern);
    try writeExtentTable(w, pattern);
    try writeEmbedTable(w, pattern);
    try writeLeadingComments(w, pattern);
    try w.writeAll("\n");
}

fn writeSequence(w: anytype, grammar: Grammar, pattern: Pattern) !void {
    try w.writeAll("sequence = [");
    for (pattern.sequence, 0..) |elem, i| {
        if (i > 0) try w.writeAll(", ");
        try w.writeAll("\"");
        const m = elem.matcher;
        if (m.capture) |cap| {
            // Capture: bare $field:KIND (the separator/suffix parameter form
            // was removed; modifiers emit as [[patterns.capture]] tables).
            try w.writeAll("$");
            try writeTomlEscaped(w, cap.field_name);
            try w.writeAll(":");
            if (m.kind == .one) {
                switch (m.kind.one) {
                    .identifier => try w.writeAll("IDENTIFIER"),
                    .number => try w.writeAll("NUMBER"),
                    .string => try w.writeAll("STRING"),
                    else => {},
                }
            } else if (m.kind == .id) {
                try writeTomlEscaped(w, loader.vocabKindName(grammar, m.kind.id));
            } else if (m.kind == .comment_kind) {
                try writeTomlEscaped(w, grammar.comments.kinds[m.kind.comment_kind - 1].name);
            }
        } else switch (m.kind) {
            .any => {},
            .one => |k| switch (k) {
                .identifier => switch (m.text) {
                    .any => try w.writeAll("identifier"),
                    .exact => |t| {
                        try writeTomlEscaped(w, t);
                        try w.writeAll(":IDENTIFIER");
                    },
                },
                .number => switch (m.text) {
                    .any => try w.writeAll("number"),
                    .exact => |t| {
                        try writeTomlEscaped(w, t);
                        try w.writeAll(":NUMBER");
                    },
                },
                .string => switch (m.text) {
                    .any => try w.writeAll("string"),
                    .exact => |t| {
                        try writeTomlEscaped(w, t);
                        try w.writeAll(":STRING");
                    },
                },
                .keyword => {
                    if (m.text == .exact) try writeTomlEscaped(w, m.text.exact);
                },
                .operator, .symbol, .delimiter => {
                    if (m.text == .exact) try writeTomlEscaped(w, m.text.exact);
                },
                else => {},
            },
            .punctuation => {
                if (m.text == .exact) try writeTomlEscaped(w, m.text.exact);
            },
            .id => |id| {
                try writeTomlEscaped(w, loader.vocabKindName(grammar, id));
            },
            .comment_kind => |id| {
                try writeTomlEscaped(w, grammar.comments.kinds[id - 1].name);
            },
        }
        if (elem.is_optional) try w.writeAll("?");
        try w.writeAll("\"");
    }
    try w.writeAll("]\n");
}

fn writeConstraints(w: anytype, pattern: Pattern) !void {
    for (pattern.constraints) |constraint| {
        try w.writeAll("\n[[patterns.constraints]]\n");
        try w.writeAll("type = \"");
        switch (constraint.type) {
            .not => try w.writeAll("not"),
        }
        try w.writeAll("\"\n");
        try w.print("depth = {d}\n", .{constraint.depth});
        if (constraint.field) |field| {
            try w.writeAll("field = \"");
            try writeTomlEscaped(w, field);
            try w.writeAll("\"\n");
        }
        try w.writeAll("values = [");
        for (constraint.values, 0..) |val, j| {
            if (j > 0) try w.writeAll(", ");
            try w.writeAll("\"");
            try writeTomlEscaped(w, val);
            try w.writeAll("\"");
        }
        try w.writeAll("]\n");
    }
}

fn writeCaptureTables(w: anytype, pattern: Pattern) !void {
    captures: for (pattern.captures) |cap| {
        if (cap.separator == null and cap.suffix_set == null) continue :captures;
        try w.writeAll("\n[[patterns.capture]]\n");
        try w.writeAll("field = \"");
        try writeTomlEscaped(w, cap.field_name);
        try w.writeAll("\"\n");
        if (cap.separator) |sep| {
            try w.writeAll("separator = \"");
            try writeTomlEscaped(w, sep);
            try w.writeAll("\"\n");
        }
        if (cap.suffix_set) |suf| {
            try w.writeAll("suffix = \"");
            try writeTomlEscaped(w, suf);
            try w.writeAll("\"\n");
        }
    }
}

fn writeCountTables(w: anytype, pattern: Pattern) !void {
    for (pattern.count_specs) |spec| {
        try w.writeAll("\n[[patterns.count]]\n");
        try w.writeAll("field = \"");
        try writeTomlEscaped(w, spec.field);
        try w.writeAll("\"\n");
        try w.writeAll("open = \"");
        try writeTomlEscaped(w, spec.open);
        try w.writeAll("\"\n");
        try w.writeAll("close = \"");
        try writeTomlEscaped(w, spec.close);
        try w.writeAll("\"\n");
        try w.writeAll("separator = \"");
        try writeTomlEscaped(w, spec.separator);
        try w.writeAll("\"\n");
        if (spec.nest.len > 0) {
            try w.writeAll("nest = [");
            for (spec.nest, 0..) |p, i| {
                if (i > 0) try w.writeAll(", ");
                try w.writeAll("\"");
                try writeTomlEscaped(w, p.name);
                try w.writeAll("\"");
            }
            try w.writeAll("]\n");
        }
    }
}

fn writeExtentTable(w: anytype, pattern: Pattern) !void {
    if (pattern.extent) |ext| {
        try w.writeAll("\n[[patterns.extent]]\n");
        try w.writeAll("field = \"");
        try writeTomlEscaped(w, ext.field);
        try w.writeAll("\"\n");
        switch (ext.mode) {
            .balanced => |b| {
                try w.writeAll("open = \"");
                try writeTomlEscaped(w, b.open);
                try w.writeAll("\"\n");
                try w.writeAll("close = \"");
                try writeTomlEscaped(w, b.close);
                try w.writeAll("\"\n");
                if (b.nest.len > 0) {
                    try w.writeAll("nest = [");
                    for (b.nest, 0..) |p, i| {
                        if (i > 0) try w.writeAll(", ");
                        try w.writeAll("\"");
                        try writeTomlEscaped(w, p.name);
                        try w.writeAll("\"");
                    }
                    try w.writeAll("]\n");
                }
            },
            .terminator => |t| {
                if (t.capture) |cap| {
                    try w.writeAll("terminator_capture = \"");
                    try writeTomlEscaped(w, cap);
                    try w.writeAll("\"\n");
                } else {
                    try w.writeAll("terminator = \"");
                    try writeTomlEscaped(w, t.terminator);
                    try w.writeAll("\"\n");
                }
                if (t.at_column) |c| {
                    try w.print("at_column = {d}\n", .{c});
                }
            },
        }
    }
}

fn writeLeadingComments(w: anytype, pattern: Pattern) !void {
    for (pattern.comment_runs) |spec| {
        try w.writeAll("\n[[patterns.leading_comment]]\n");
        try w.writeAll("kind = \"");
        try writeTomlEscaped(w, spec.kind);
        try w.writeAll("\"\nfield = \"");
        try writeTomlEscaped(w, spec.field);
        try w.writeAll("\"\njoin = \"");
        try writeTomlEscaped(w, spec.join);
        try w.writeAll("\"\n");
    }
}

fn writeEmbedTable(w: anytype, pattern: Pattern) !void {
    const embed = pattern.embed orelse return;
    try w.writeAll("\n[[patterns.embed]]\n");
    if (embed.label) |label| {
        try w.writeAll("label = \"");
        try writeTomlEscaped(w, label);
        try w.writeAll("\"\n");
    }
    if (embed.from == .end) try w.writeAll("from = \"end\"\n");
}

fn writeBlocksSection(w: anytype, grammar: Grammar) !void {
    if (grammar.blocks.open != null or grammar.blocks.close != null or grammar.blocks.indentation) {
        try w.writeAll("[blocks]\n");
        if (grammar.blocks.open) |open| {
            try w.writeAll("open = \"");
            try writeTomlEscaped(w, open);
            try w.writeAll("\"\n");
        }
        if (grammar.blocks.close) |close| {
            try w.writeAll("close = \"");
            try writeTomlEscaped(w, close);
            try w.writeAll("\"\n");
        }
        if (grammar.blocks.indentation) {
            try w.writeAll("indentation = true\n");
        }
    }
}

fn writeCommentsSection(w: anytype, grammar: Grammar) !void {
    // always serialize when present (even if equals default)
    const c = grammar.comments;
    if (c.line_prefixes.len > 0 or c.kinds.len > 0 or c.block_open != null) {
        try w.writeAll("\n[comments]\n");

        try writePrefixList(w, "line", c.line_prefixes);

        // block delimiters
        if (grammar.comments.block_open) |open| {
            try w.writeAll("block_open = \"");
            try writeTomlEscaped(w, open);
            try w.writeAll("\"\n");
        }
        if (grammar.comments.block_close) |close| {
            try w.writeAll("block_close = \"");
            try writeTomlEscaped(w, close);
            try w.writeAll("\"\n");
        }

        // named kinds: a sub-table after the section's own keys
        if (c.kinds.len > 0) try w.writeAll("\n[comments.kinds]\n");
        for (c.kinds) |kind| {
            try w.writeAll("\"");
            try writeTomlEscaped(w, kind.name);
            try w.writeAll("\" = [");
            for (kind.prefixes, 0..) |prefix, i| {
                if (i > 0) try w.writeAll(", ");
                try w.writeAll("\"");
                try writeTomlEscaped(w, prefix);
                try w.writeAll("\"");
            }
            try w.writeAll("]\n");
        }
    }
}

/// `key = ["a", "b"]`, omitted when `prefixes` is empty.
fn writePrefixList(w: anytype, key: []const u8, prefixes: []const []const u8) !void {
    if (prefixes.len == 0) return;
    try w.writeAll(key);
    try w.writeAll(" = [");
    for (prefixes, 0..) |prefix, i| {
        if (i > 0) try w.writeAll(", ");
        try w.writeAll("\"");
        // Escape backslash and double-quote characters
        try writeTomlEscaped(w, prefix);
        try w.writeAll("\"");
    }
    try w.writeAll("]\n");
}

fn writeWeightsSection(w: anytype, grammar: Grammar) !void {
    // only serialize when values differ from defaults
    const defaults = EvidenceWeights{};
    const wts = grammar.weights;
    if (wts.keyword != defaults.keyword or
        wts.identifier != defaults.identifier or
        wts.symbol != defaults.symbol or
        wts.block != defaults.block or
        wts.relaxed_keyword != defaults.relaxed_keyword)
    {
        try w.writeAll("\n[weights]\n");
        if (wts.keyword != defaults.keyword) {
            try w.print("keyword = {d}\n", .{wts.keyword});
        }
        if (wts.identifier != defaults.identifier) {
            try w.print("identifier = {d}\n", .{wts.identifier});
        }
        if (wts.symbol != defaults.symbol) {
            try w.print("symbol = {d}\n", .{wts.symbol});
        }
        if (wts.block != defaults.block) {
            try w.print("block = {d}\n", .{wts.block});
        }
        if (wts.relaxed_keyword != defaults.relaxed_keyword) {
            try w.print("relaxed_keyword = {d}\n", .{wts.relaxed_keyword});
        }
    }
}

/// Writes a TOML key: bare when it is non-empty and made of `A-Za-z0-9_-`,
/// otherwise a quoted, escaped string (kind and fragment names may hold
/// spaces and dots).
fn writeTomlKey(w: anytype, name: []const u8) !void {
    var bare = name.len > 0;
    for (name) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-') bare = false;
    }
    if (bare) return w.writeAll(name);
    try w.writeAll("\"");
    try writeTomlEscaped(w, name);
    try w.writeAll("\"");
}
fn writeBracketsSection(w: anytype, input: PrintInput) !void {
    if (!input.declares_brackets) return;
    if (input.grammar.brackets.len == 0) return;
    // Print resolved pairs as explicit pair tables (canonical form).
    try w.writeAll("[brackets]\n\n");
    for (input.grammar.brackets) |p| {
        try w.print("[brackets.{s}]\n", .{p.name});
        try w.writeAll("open = \"");
        try writeTomlEscaped(w, p.open);
        try w.writeAll("\"\nclose = \"");
        try writeTomlEscaped(w, p.close);
        try w.writeAll("\"\n\n");
    }
}

fn writeTokensSection(w: anytype, input: PrintInput) !void {
    const d = input.declared;
    const has = d.preset_name != null or d.removes.len != 0 or d.kinds.len != 0 or d.frags.len != 0;
    if (!has) return;
    try w.writeAll("\n[tokens]\n");
    if (d.preset_name) |name| {
        try w.writeAll("extends = \"");
        try writeTomlEscaped(w, name);
        try w.writeAll("\"\n");
    }
    if (d.removes.len != 0) {
        try w.writeAll("remove = [");
        for (d.removes, 0..) |name, i| {
            if (i > 0) try w.writeAll(", ");
            try w.writeAll("\"");
            try writeTomlEscaped(w, name);
            try w.writeAll("\"");
        }
        try w.writeAll("]\n");
    }
    for (d.kinds) |dk| {
        try writeTomlKey(w, dk.name);
        try w.writeAll(" = ");
        if (dk.class) |cls| {
            try w.writeAll("{ match = [");
            try printPart(w, dk.part);
            try w.writeAll("], class = \"");
            try w.writeAll(@tagName(cls));
            try w.writeAll("\" }\n");
        } else {
            try printPart(w, dk.part);
            try w.writeAll("\n");
        }
    }
    if (d.frags.len != 0) {
        try w.writeAll("\n[tokens.fragments]\n");
        for (d.frags) |f| {
            try writeTomlKey(w, f.name);
            try w.writeAll(" = ");
            try printPart(w, f.part);
            try w.writeAll("\n");
        }
    }
}
