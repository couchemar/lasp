const std = @import("std");
const testing = std.testing;
const grammar_model = @import("grammar_model.zig");
const loader = @import("loader.zig");
const minish = @import("minish");
const print_helpers = @import("grammar_print_test_helpers.zig");
const toml_access = @import("toml_access.zig");
const gen = minish.gen;
const helpers = @import("loader_test_helpers.zig");
const Diagnostic = toml_access.Diagnostic;
const EvidenceWeights = grammar_model.EvidenceWeights;
const Constraint = grammar_model.Constraint;
const Pattern = grammar_model.Pattern;
const parseGrammar = helpers.parseGrammar;
const expectGrammarError = helpers.expectGrammarError;
const expectLoadErrorWith = helpers.expectLoadErrorWith;
const char_pat = helpers.char_pat;
const plain_pat = helpers.plain_pat;
const parseGrammarDiag = loader.parseGrammarDiag;

test "characterize: omitted optional keys load as before" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const input = try print_helpers.inputFromSource(plain_pat, a);
    const g = input.grammar;
    try testing.expect(g.language == null);
    try testing.expectEqual(@as(usize, 0), g.extensions.len);
    try testing.expectEqual(@as(usize, 0), input.keyword_categories.len);
    try testing.expectEqual(@as(usize, 0), g.keyword_table.len);
    try testing.expect(g.blocks.open == null and g.blocks.close == null);
    try testing.expect(input.declared.kinds.len == 0 and input.declared.preset_name == null);
    try testing.expectEqual((EvidenceWeights{}).keyword, g.weights.keyword);
    try testing.expectEqual((EvidenceWeights{}).relaxed_keyword, g.weights.relaxed_keyword);
    try testing.expectEqual(@as(usize, 2), g.comments.line_prefixes.len);
    try testing.expectEqualStrings("/*", g.comments.block_open.?);
    const p = g.patterns[0];
    try testing.expect(p.position == null and p.extent == null);
    try testing.expectEqual(@as(f32, 1.0), p.prior);
    try testing.expectEqual(@as(usize, 0), p.constraints.len);
    try testing.expectEqual(@as(usize, 0), p.captures.len);
    try testing.expectEqual(@as(usize, 0), p.count_specs.len);
}

test "characterize: omitted keys inside present sections load as before" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // [language] without name or extensions.
    const g1 = try parseGrammar("[language]\n" ++ plain_pat, a);
    try testing.expect(g1.language == null);
    try testing.expectEqual(@as(usize, 0), g1.extensions.len);
    // [blocks] with only open.
    const g2 = try parseGrammar("[blocks]\nopen = \"{\"\n" ++ plain_pat, a);
    try testing.expectEqualStrings("{", g2.blocks.open.?);
    try testing.expect(g2.blocks.close == null);
    // Empty [comments] overrides the default with no recognition.
    const g3 = try parseGrammar("[comments]\n" ++ plain_pat, a);
    try testing.expectEqual(@as(usize, 0), g3.comments.line_prefixes.len);
    try testing.expect(g3.comments.block_open == null and g3.comments.block_close == null);
    // Partial [weights] keeps defaults for the omitted keys.
    const g4 = try parseGrammar("[weights]\nkeyword = 0.25\n" ++ plain_pat, a);
    try testing.expectEqual(@as(f32, 0.25), g4.weights.keyword);
    try testing.expectEqual((EvidenceWeights{}).identifier, g4.weights.identifier);
    // Integer weights and priors load as numbers.
    const g5 = try parseGrammar("[weights]\nsymbol = 1\n\n[[patterns]]\ntype = \"t\"\nsequence = [\"(\"]\nprior = 2\n", a);
    try testing.expectEqual(@as(f32, 1.0), g5.weights.symbol);
    try testing.expectEqual(@as(f32, 2.0), g5.patterns[0].prior);
    // Constraint without field at depth > 0, pattern with position.
    const g6 = try parseGrammar(plain_pat ++ "position = \"start\"\n\n[[patterns.constraints]]\ntype = \"not\"\ndepth = 1\nvalues = [\"x\"]\n", a);
    try testing.expect(g6.patterns[0].position.? == .start);
    try testing.expect(g6.patterns[0].constraints[0].field == null);
    try testing.expectEqual(@as(u8, 1), g6.patterns[0].constraints[0].depth);
    // Extent terminator without at_column.
    const g7 = try parseGrammar(plain_pat ++ "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\n", a);
    try testing.expect(g7.patterns[0].extent.?.mode.terminator.at_column == null);
    // Tokens: an until span without escape, a run shape without a continue part.
    const g8 = try parseGrammar("[tokens]\ns = { match = [{ text = \"'\" }, { until = \"'\" }] }\nw = { match = [{ one_of = \"a-z\" }, { zero_or_more = \"a-z\" }] }\n" ++ plain_pat, a);
    try testing.expectEqual(@as(usize, 2), g8.tokens.kinds.len);
}

test "characterize: guarded rows keep their variant (extensions, comments, weights, prior)" {
    // Row 3: [language] extensions.
    try expectLoadErrorWith(error.InvalidExtensionsList, "[language]\nextensions = \"erl\"\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidExtensionsList, "[language]\nextensions = [1]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidExtensionsList, "[language]\nextensions = [\"\"]\n\n", plain_pat, "");
    // Row 30: [comments] line.
    try expectLoadErrorWith(error.InvalidCommentLineType, "[comments]\nline = \"//\"\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidCommentLineType, "[comments]\nline = [1]\n\n", plain_pat, "");
    // Row 32: [comments] block_open / block_close.
    try expectLoadErrorWith(error.InvalidCommentBlockType, "[comments]\nblock_open = 1\nblock_close = \"*/\"\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidCommentBlockType, "[comments]\nblock_open = \"/*\"\nblock_close = 1\n\n", plain_pat, "");
    // Row 34: [weights].
    try expectLoadErrorWith(error.InvalidWeightValue, "[weights]\nkeyword = \"x\"\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidWeightValue, "[weights]\nidentifier = true\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidWeightValue, "[weights]\nsymbol = -1\n\n", plain_pat, "");
    try expectLoadErrorWith(error.InvalidWeightValue, "[weights]\nrelaxed_keyword = [1]\n\n", plain_pat, "");
    // Row 21: prior.
    try expectLoadErrorWith(error.InvalidPriorValue, "", plain_pat, "prior = \"x\"\n");
    try expectLoadErrorWith(error.InvalidPriorValue, "", plain_pat, "prior = 0\n");
    try expectLoadErrorWith(error.InvalidPriorValue, "", plain_pat, "prior = 2.5\n");
    try expectLoadErrorWith(error.InvalidPriorValue, "", plain_pat, "prior = true\n");
}

test "characterize: guarded rows keep their variant (tokens)" {
    // Row 8: [tokens] entries and recognizer fields.
    try expectLoadErrorWith(error.InvalidTokenSection, "[tokens]\na = 1\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\nchar_class_run = 1\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\nchar_class_run = { continue = \"a\" }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\nchar_class_run = { start = 1 }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\nchar_class_run = { start = \"\" }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\nchar_class_run = { start = \"a\", continue = 1 }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\ndelimited_span = 1\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\ndelimited_span = { open = \"'\" }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\ndelimited_span = { open = 1, close = \"'\" }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\ndelimited_span = { open = \"\", close = \"'\" }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\ndelimited_span = { open = \"'\", close = \"'\", escape = \"ab\" }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\ndelimited_span = { open = \"'\", close = \"'\", escape = 1 }\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\nliteral_set = \"x\"\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\nliteral_set = []\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\nliteral_set = [\"\"]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\nliteral_set = [1]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.AmbiguousPart, "[tokens.a]\n\n", plain_pat, "");
    try expectLoadErrorWith(error.RemovedRecognizer, "[tokens.a]\nliteral_set = [\"x\"]\nchar_class_run = { start = \"a\" }\n\n", plain_pat, "");
}

test "characterize: guarded rows keep their variant (capture, count, extent)" {
    // Row 15: [[patterns.capture]].
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = 1\nseparator = \".\"\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = \"\"\nseparator = \".\"\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nseparator = \".\"\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = \"n\"\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = \"n\"\nseparator = 1\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = \"n\"\nseparator = \"\"\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = \"n\"\nsuffix = \"123456789\"\n");
    try expectLoadErrorWith(error.InvalidCaptureTable, "", char_pat, "\n[[patterns.capture]]\nfield = \"n\"\nsuffix = 1\n");
    try expectLoadErrorWith(error.UnknownCaptureField, "", char_pat, "\n[[patterns.capture]]\nfield = \"zz\"\nsuffix = \"!\"\n");
    // Row 17: [[patterns.count]].
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = 1\nopen = \"(\"\nclose = \")\"\nseparator = \",\"\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nopen = \"(\"\nclose = \")\"\nseparator = \",\"\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = \"c\"\nopen = 1\nclose = \")\"\nseparator = \",\"\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = \"c\"\nclose = \")\"\nseparator = \",\"\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = \"c\"\nopen = \"(\"\nclose = \"\"\nseparator = \",\"\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = \"c\"\nopen = \"(\"\nclose = \")\"\nseparator = \"123456789\"\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = \"c\"\nopen = \"(\"\nclose = \")\"\nseparator = 1\n");
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "\n[[patterns.count]]\nfield = \"c\"\nopen = \"(\"\nclose = \")\"\n");
    // Row 19: [[patterns.extent]].
    try expectLoadErrorWith(error.InvalidExtentField, "", plain_pat, "\n[[patterns.extent]]\nfield = 1\nopen = \"{\"\nclose = \"}\"\n");
    try expectLoadErrorWith(error.InvalidExtentField, "", plain_pat, "\n[[patterns.extent]]\nopen = \"{\"\nclose = \"}\"\n");
    try expectLoadErrorWith(error.InvalidExtentDelimiter, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nterminator = 1\n");
    try expectLoadErrorWith(error.InvalidExtentDelimiter, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \"\"\n");
    try expectLoadErrorWith(error.InvalidExtentDelimiter, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nopen = 1\nclose = \"}\"\n");
    try expectLoadErrorWith(error.InvalidExtentDelimiter, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nopen = \"{\"\nclose = 1\n");
    try expectLoadErrorWith(error.InvalidExtentAtColumn, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\nat_column = \"0\"\n");
    try expectLoadErrorWith(error.InvalidExtentAtColumn, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\nat_column = -1\n");
    try expectLoadErrorWith(error.InvalidExtentAtColumn, "", plain_pat, "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\nat_column = 65536\n");
    // Boundary values stay valid.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g0 = try parseGrammar(plain_pat ++ "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\nat_column = 0\n", a);
    try testing.expectEqual(@as(?u16, 0), g0.patterns[0].extent.?.mode.terminator.at_column);
    const g1 = try parseGrammar(plain_pat ++ "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\nat_column = 65535\n", a);
    try testing.expectEqual(@as(?u16, 65535), g1.patterns[0].extent.?.mode.terminator.at_column);
}

test "characterize: non-type errors do not move" {
    try expectGrammarError("[language]\nname = \"x\"\n", error.MissingPatterns);
    try expectGrammarError("[[patterns\n", error.InvalidToml);
    try expectGrammarError("[[patterns]]\ntype = \"t\"\nsequence = []\n", error.EmptyPatternSequence);
    try expectLoadErrorWith(error.DeprecatedField, "", plain_pat, "exclude = [\"x\"]\n");
    try expectLoadErrorWith(error.DeprecatedField, "", plain_pat, "not_preceded_by = [\"x\"]\n");
    try expectLoadErrorWith(error.InvalidPositionValue, "", plain_pat, "position = \"end\"\n");
    try expectLoadErrorWith(error.InvalidConstraintType, "", plain_pat, "\n[[patterns.constraints]]\ntype = \"only\"\ndepth = 1\nvalues = [\"x\"]\n");
    try expectLoadErrorWith(error.InvalidConstraintType, "", plain_pat, "\n[[patterns.constraints]]\ndepth = 1\nvalues = [\"x\"]\n");
    try expectLoadErrorWith(error.InvalidConstraintDepth, "", plain_pat, "\n[[patterns.constraints]]\ntype = \"not\"\nvalues = [\"x\"]\n");
    try expectLoadErrorWith(error.InvalidConstraintDepth, "", plain_pat, "\n[[patterns.constraints]]\ntype = \"not\"\ndepth = 0\nvalues = [\"x\"]\n");
    try expectLoadErrorWith(error.InvalidConstraintField, "", plain_pat, "\n[[patterns.constraints]]\ntype = \"not\"\ndepth = 1\nfield = \"n\"\nvalues = [\"x\"]\n");
    try expectLoadErrorWith(error.InvalidConstraintValues, "", plain_pat, "\n[[patterns.constraints]]\ntype = \"not\"\ndepth = 1\n");
    try expectLoadErrorWith(error.InvalidConstraintValues, "", plain_pat, "\n[[patterns.constraints]]\ntype = \"not\"\ndepth = 1\nvalues = []\n");
    try expectGrammarError("[[patterns]]\ntype = \"t\"\nsequence = [\"$n\"]\n", error.InvalidCaptureFormat);
    try expectGrammarError("[[patterns]]\ntype = \"t\"\nsequence = [\"$n:IDENTIFIER(x)\"]\n", error.ParenthesizedCaptureParam);
    try expectGrammarError("[comments]\nblock_open = \"/*\"\n" ++ plain_pat, error.UnpairedBlockDelimiter);
    try expectGrammarError("[comments]\nline = [\"123456789\"]\n" ++ plain_pat, error.CommentPrefixTooLong);
}

test "characterize: a guarded fault is reported before a later unchecked fault" {
    // Language extensions (guarded) come before keywords (unchecked).
    try expectGrammarError("keywords = 1\n\n[language]\nextensions = 1\n\n" ++ plain_pat, error.InvalidExtensionsList);
    // Within one pattern: prior (guarded) is read before constraints (unchecked).
    try expectLoadErrorWith(error.InvalidPriorValue, "", plain_pat, "prior = \"x\"\nconstraints = 1\n");
    // Position (named variant) is read before prior and constraints.
    try expectLoadErrorWith(error.InvalidPositionValue, "", plain_pat, "position = \"end\"\nprior = \"x\"\nconstraints = 1\n");
    // Count table (guarded) is read before extent (unchecked).
    try expectLoadErrorWith(error.InvalidCountTable, "", plain_pat, "extent = 1\n\n[[patterns.count]]\nfield = 1\n");
}

// --- loader-typed-accessors, task 6: in-process property tests (after the fix) ---
// One row per audited key. `pre` precedes the `key = value` line, `post` follows
// it, so every row builds a complete grammar. `path` is the diagnostic path of
// the key when a wrong value is reported as `WrongValueType`; rows that keep an
// existing variant leave it empty. `valid` is a correctly typed, in-range value.
const WrongExpected = enum { string, string_array, table, table_array, boolean, integer, number };

const TypedSite = struct {
    pre: []const u8,
    key: []const u8,
    post: []const u8,
    expected: WrongExpected,
    path: []const u8,
    valid: []const u8,
};

const ext_pre = plain_pat ++ "[[patterns.extent]]\nfield = \"b\"\nterminator = \".\"\n";

const typed_sites = [_]TypedSite{
    .{ .pre = "", .key = "language", .post = plain_pat, .expected = .table, .path = "language", .valid = "{ name = \"x\" }" },
    .{ .pre = "[language]\n", .key = "name", .post = plain_pat, .expected = .string, .path = "[language] name", .valid = "\"x\"" },
    .{ .pre = "", .key = "keywords", .post = plain_pat, .expected = .table, .path = "keywords", .valid = "{ function = [\"fn\"] }" },
    .{ .pre = "[keywords]\n", .key = "function", .post = plain_pat, .expected = .string_array, .path = "[keywords] function", .valid = "[\"fn\"]" },
    .{ .pre = "", .key = "tokens", .post = plain_pat, .expected = .table, .path = "tokens", .valid = "{ ident = { one_of = \"a-z\" } }" },
    .{ .pre = "", .key = "blocks", .post = plain_pat, .expected = .table, .path = "blocks", .valid = "{ open = \"{\", close = \"}\" }" },
    .{ .pre = "[blocks]\n", .key = "open", .post = plain_pat, .expected = .string, .path = "[blocks] open", .valid = "\"{\"" },
    .{ .pre = "", .key = "comments", .post = plain_pat, .expected = .table, .path = "comments", .valid = "{ line = [\"#\"] }" },
    .{ .pre = "", .key = "weights", .post = plain_pat, .expected = .table, .path = "weights", .valid = "{ keyword = 0.5 }" },
    .{ .pre = "[weights]\n", .key = "keyword", .post = plain_pat, .expected = .number, .path = "", .valid = "0.5" },
    .{ .pre = "[[patterns]]\n", .key = "type", .post = "sequence = [\"(\"]\n", .expected = .string, .path = "patterns[].type", .valid = "\"t\"" },
    .{ .pre = "[[patterns]]\ntype = \"t\"\n", .key = "sequence", .post = "", .expected = .string_array, .path = "patterns[].sequence", .valid = "[\"(\"]" },
    .{ .pre = plain_pat, .key = "capture", .post = "", .expected = .table_array, .path = "patterns[].capture", .valid = "[]" },
    .{ .pre = plain_pat, .key = "count", .post = "", .expected = .table_array, .path = "patterns[].count", .valid = "[{ field = \"n\", open = \"(\", close = \")\", separator = \",\" }]" },
    .{ .pre = plain_pat, .key = "extent", .post = "", .expected = .table_array, .path = "patterns[].extent", .valid = "[{ field = \"b\", terminator = \".\" }]" },
    .{ .pre = plain_pat, .key = "constraints", .post = "", .expected = .table_array, .path = "patterns[].constraints", .valid = "[{ type = \"not\", depth = 1, values = [\"x\"] }]" },
    .{ .pre = plain_pat, .key = "position", .post = "", .expected = .string, .path = "", .valid = "\"start\"" },
    .{ .pre = plain_pat, .key = "prior", .post = "", .expected = .number, .path = "", .valid = "1.0" },
    .{ .pre = plain_pat ++ "[[patterns.constraints]]\ntype = \"not\"\nvalues = [\"x\"]\n", .key = "depth", .post = "", .expected = .integer, .path = "", .valid = "1" },
    .{ .pre = plain_pat ++ "[[patterns.constraints]]\ntype = \"not\"\ndepth = 0\nvalues = [\"x\"]\n", .key = "field", .post = "", .expected = .string, .path = "", .valid = "\"x\"" },
    .{ .pre = plain_pat ++ "[[patterns.constraints]]\ntype = \"not\"\ndepth = 1\n", .key = "values", .post = "", .expected = .string_array, .path = "", .valid = "[\"x\"]" },
    .{ .pre = plain_pat ++ "[[patterns.constraints]]\ndepth = 1\nvalues = [\"x\"]\n", .key = "type", .post = "", .expected = .string, .path = "", .valid = "\"not\"" },
    .{ .pre = ext_pre, .key = "at_column", .post = "", .expected = .integer, .path = "", .valid = "5" },
};

const WrongKind = enum { int, negative, too_large, float, boolean, string, array, table };

const wrong_kind_text = [_][]const u8{ "1", "-1", "99999999999", "1.5", "true", "\"s\"", "[1]", "{ a = 1 }" };

/// True when `kind` is a different TOML tag than the site expects, or an
/// integer outside the site's range. Valid or unjudgeable values return false.
fn isWrongForSite(site: TypedSite, kind: WrongKind) bool {
    return switch (site.expected) {
        .string => kind != .string,
        .string_array, .table_array => true,
        .table => kind != .table,
        .boolean => kind != .boolean,
        .integer => kind != .int,
        // Both TOML numbers load as a number; only the other tags are wrong.
        .number => switch (kind) {
            .boolean, .string, .array, .table => true,
            else => false,
        },
    };
}

fn buildSiteGrammar(alloc: std.mem.Allocator, site: TypedSite, value: []const u8) ![]const u8 {
    return std.fmt.allocPrint(alloc, "{s}{s} = {s}\n{s}", .{ site.pre, site.key, value, site.post });
}

// Feature: loader-typed-accessors, Property 1: a wrong type or range is a grammar error
// **Validates: Requirements 2.1, 2.2, 2.3, 2.4, 2.5, 2.6, 2.7, 2.9**
test "property: wrong value at any audited site is a grammar error" {
    const pair_gen = comptime gen.tuple2(u8, u8, gen.intRange(u8, 0, typed_sites.len - 1), gen.intRange(u8, 0, wrong_kind_text.len - 1));
    try minish.check(testing.allocator, pair_gen, struct {
        fn prop(vals: struct { u8, u8 }) !void {
            const site = typed_sites[vals[0]];
            const kind: WrongKind = @enumFromInt(vals[1]);
            if (!isWrongForSite(site, kind)) return;
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try buildSiteGrammar(alloc, site, wrong_kind_text[vals[1]]);
            var diag: Diagnostic = .{};
            if (parseGrammarDiag(source, alloc, &diag)) |_| {
                std.debug.print("accepted a wrong value: {s}\n", .{source});
                return error.TestUnexpectedResult;
            } else |err| {
                if (err == error.WrongValueType) {
                    testing.expectEqualStrings(site.path, diag.path()) catch |e| {
                        std.debug.print("grammar: {s}\n", .{source});
                        return e;
                    };
                }
            }
        }
    }.prop, .{ .num_runs = 600 });
}

// Feature: loader-typed-accessors, Property 2: valid values still load
// **Validates: Requirements 3.1, 3.2**
test "property: a correctly typed value loads at every audited site" {
    const site_gen = comptime gen.intRange(u8, 0, typed_sites.len - 1);
    try minish.check(testing.allocator, site_gen, struct {
        fn prop(idx: u8) !void {
            const site = typed_sites[idx];
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try buildSiteGrammar(alloc, site, site.valid);
            var diag: Diagnostic = .{};
            _ = parseGrammarDiag(source, alloc, &diag) catch |err| {
                std.debug.print("rejected a valid value ({s}): {s}\n", .{ @errorName(err), source });
                return err;
            };
        }
    }.prop, .{ .num_runs = 100 });
}

fn depthGrammar(alloc: std.mem.Allocator, depth: i64) ![]const u8 {
    // Depth 0 needs a `field`; every other depth must not have one.
    const field_line: []const u8 = if (depth == 0) "field = \"name\"\n" else "";
    return std.fmt.allocPrint(
        alloc,
        "[[patterns]]\ntype = \"t\"\nsequence = [\"$name:IDENTIFIER\"]\n[[patterns.constraints]]\ntype = \"not\"\ndepth = {d}\n{s}values = [\"x\"]\n",
        .{ depth, field_line },
    );
}

fn expectDepthRejected(alloc: std.mem.Allocator, depth: i64) !void {
    const source = try depthGrammar(alloc, depth);
    var diag: Diagnostic = .{};
    try testing.expectError(error.InvalidConstraintDepth, parseGrammarDiag(source, alloc, &diag));
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings(
        "invalid constraint depth (expected an integer from 0 to 255)",
        diagnostics.grammarErrorDetail(error.InvalidConstraintDepth, &diag, &buf),
    );
}

const diagnostics = @import("../cli/diagnostics.zig");

// Feature: loader-typed-accessors, Property 2: integer boundary, no wrap or truncation
// **Validates: Requirements 2.4, 3.1**
test "property: constraint depth outside 0..255 is rejected with the range message" {
    const neg_gen = comptime gen.intRange(i64, -100000, -1);
    try minish.check(testing.allocator, neg_gen, struct {
        fn prop(depth: i64) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            try expectDepthRejected(arena.allocator(), depth);
        }
    }.prop, .{ .num_runs = 100 });
    const big_gen = comptime gen.intRange(i64, 256, 1 << 40);
    try minish.check(testing.allocator, big_gen, struct {
        fn prop(depth: i64) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            try expectDepthRejected(arena.allocator(), depth);
        }
    }.prop, .{ .num_runs = 100 });
    // Edges, including values that would wrap if truncated to u8 (256 -> 0, 511 -> 255).
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for ([_]i64{ -1, 256, 257, 511, 65536, std.math.maxInt(i64), std.math.minInt(i64) + 1 }) |d| {
        try expectDepthRejected(arena.allocator(), d);
    }
}

test "property: constraint depth inside 0..255 loads with exactly that depth" {
    const depth_gen = comptime gen.intRange(u8, 0, 255);
    try minish.check(testing.allocator, depth_gen, struct {
        fn prop(depth: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try depthGrammar(alloc, depth);
            const g = try parseGrammar(source, alloc);
            try testing.expectEqual(@as(usize, 1), g.patterns[0].constraints.len);
            try testing.expectEqual(depth, g.patterns[0].constraints[0].depth);
        }
    }.prop, .{ .num_runs = 256 });
}

// Feature: loader-typed-accessors, Property 2: check order is unchanged by the fix
// **Validates: Requirements 3.2**
test "order of checks: a guarded fault wins over a later wrong-typed value" {
    // Constraint `type` (guarded) is read before `depth`, `field` and `values`.
    try expectLoadErrorWith(error.InvalidConstraintType, "", plain_pat, "[[patterns.constraints]]\ntype = \"bad\"\ndepth = \"x\"\nfield = 1\nvalues = 1\n");
    // Constraint `depth` is read before `field` and `values`.
    try expectLoadErrorWith(error.InvalidConstraintDepth, "", plain_pat, "[[patterns.constraints]]\ntype = \"not\"\ndepth = 300\nfield = 1\nvalues = 1\n");
    // Pattern `position` (guarded) is read before a non-array `constraints`.
    try expectLoadErrorWith(error.InvalidPositionValue, "", plain_pat, "position = 1\nconstraints = 1\n");
    // Language extensions (guarded) before a scalar `keywords` section.
    try expectGrammarError("keywords = 1\n\n[language]\nextensions = [1]\n\n" ++ plain_pat, error.InvalidExtensionsList);
}
