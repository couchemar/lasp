const std = @import("std");
const testing = std.testing;
const grammar_model = @import("grammar_model.zig");
const minish = @import("minish");
const pattern_parser = @import("pattern_parser.zig");
const print_helpers = @import("grammar_print_test_helpers.zig");
const token_vocab = @import("token_vocab.zig");
const gen = minish.gen;
const helpers = @import("loader_test_helpers.zig");
const Capture = grammar_model.Capture;
const parseSequenceElementK = pattern_parser.parseSequenceElementK;
const parseGrammar = helpers.parseGrammar;
const matcherTag = helpers.matcherTag;
const presetVocab = helpers.presetVocab;
const expectGrammarError = helpers.expectGrammarError;
const plain_pat = helpers.plain_pat;
const kinds_head = helpers.kinds_head;
const doc_pat = helpers.doc_pat;

const empty_vocab: token_vocab.Vocabulary = .{ .kinds = &.{}, .frags = &.{}, .dispatch = .{} };

// Feature: operator-token-matching, Unit: parseSequenceElement routing
// **Validates: Requirements 5.1, 5.2, 5.3, 5.4**
test "parseSequenceElement: operator characters route to symbol_literal" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Punctuation is what the vocabulary tokenizes as one operator, symbol or
    // delimiter token: here the Preset's.
    const vocab = try presetVocab(alloc);
    const ops = "+-*/=<>!&|^%~";
    for (ops) |c| {
        const s = [1]u8{c};
        const res = try parseSequenceElementK(&s, 0, alloc, &vocab, &.{});
        try testing.expect(res.element.matcher.kind == .punctuation);
        try testing.expectEqualStrings(&s, res.element.matcher.text.exact);
    }

    // Existing symbol/delimiter characters continue to route identically.
    const sym_delim = "(){}[],;:.@?";
    for (sym_delim) |c| {
        const s = [1]u8{c};
        const res = try parseSequenceElementK(&s, 0, alloc, &vocab, &.{});
        try testing.expect(res.element.matcher.kind == .punctuation);
        try testing.expectEqualStrings(&s, res.element.matcher.text.exact);
    }
}

test "parseSequenceElement: non-punctuation routes to non-punctuation matchers" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    {
        const res = try parseSequenceElementK("module", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .keyword);
        try testing.expectEqualStrings("module", res.element.matcher.text.exact);
    }
    {
        const res = try parseSequenceElementK("$name:IDENTIFIER", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.capture != null);
        try testing.expectEqualStrings("name", res.element.matcher.capture.?.field_name);
    }
    {
        const res = try parseSequenceElementK("Config:IDENTIFIER", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .identifier and res.element.matcher.text == .exact);
        try testing.expectEqualStrings("Config", res.element.matcher.text.exact);
    }
    {
        const res = try parseSequenceElementK("identifier", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .identifier);
    }
}

test "parseSequenceElement: optional suffix preserved on punctuation routing" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const vocab = try presetVocab(alloc);
    const res = try parseSequenceElementK("-?", 0, alloc, &vocab, &.{});
    try testing.expect(res.element.is_optional);
    try testing.expect(res.element.matcher.kind == .punctuation);
    try testing.expectEqualStrings("-", res.element.matcher.text.exact);
}

// Feature: operator-token-matching, Property 4: Loader routes punctuation characters
// to the punctuation matcher
// **Validates: Requirements 5.1, 5.2, 5.3, 5.4**
test "property: loader routes punctuation characters to the punctuation matcher" {
    const punct = "(){}[],;:.@?+-*/=<>!&|^%~";
    const idx_gen = gen.intRange(u8, 0, punct.len - 1);

    try minish.check(testing.allocator, idx_gen, struct {
        fn prop(idx: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const c = punct[idx];
            const s = [1]u8{c};
            const vocab = try presetVocab(alloc);
            const res = try parseSequenceElementK(&s, 0, alloc, &vocab, &.{});
            try testing.expect(res.element.matcher.kind == .punctuation);
            try testing.expectEqualStrings(&s, res.element.matcher.text.exact);
        }
    }.prop, .{ .num_runs = 100 });

    const word_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });
    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const res = try parseSequenceElementK(word, 0, alloc, &empty_vocab, &.{});
            if (std.mem.eql(u8, word, "identifier")) {
                try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .identifier);
            } else {
                try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .keyword);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: number-token-primitive, Unit: loader parse and format
// **Validates: Requirements 1.1, 2.1, 2.2, 7.1, 7.2, 8.3**
test "parseSequenceElement: number parses to non-capturing number matcher" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    {
        const res = try parseSequenceElementK("number", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .number);
        try testing.expect(!res.element.is_optional);
        try testing.expect(res.capture == null);
    }
    {
        const res = try parseSequenceElementK("number?", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .number);
        try testing.expect(res.element.is_optional);
        try testing.expect(res.capture == null);
    }
}

test "parseSequenceElement: near-miss number strings fall through to keyword literal" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const near_misses = [_][]const u8{ "numbers", "number2", "Number" };
    for (near_misses) |nm| {
        const res = try parseSequenceElementK(nm, 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .keyword);
        try testing.expectEqualStrings(nm, res.element.matcher.text.exact);
    }
}

test "formatGrammar: number emits number / number?" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "num"
        \\sequence = ["number", "number?"]
    ;
    const input = try print_helpers.inputFromSource(source, alloc);
    const formatted = try print_helpers.formatGrammar(input, alloc);
    try testing.expect(std.mem.indexOf(u8, formatted, "\"number\", \"number?\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "\"number?\"") != null);
}

// Feature: number-token-primitive, Property 1: `number` and `number?` parse to a
// non-capturing number matcher
// **Validates: Requirements 1.1, 1.2, 1.3, 2.1, 2.2**
test "property: number and number? parse to a non-capturing number matcher" {
    const opt_gen = gen.boolean();

    try minish.check(testing.allocator, opt_gen, struct {
        fn prop(optional: bool) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const elem_text = if (optional) "number?" else "number";
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"num\"\nsequence = [\"{s}\"]\n", .{elem_text});
            const grammar = try parseGrammar(source, alloc);
            const elem = grammar.patterns[0].sequence[0];
            try testing.expect(elem.matcher.kind == .one and elem.matcher.kind.one == .number);
            try testing.expectEqual(optional, elem.is_optional);
            try testing.expectEqual(@as(usize, 0), grammar.patterns[0].captures.len);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: number-token-primitive, Property 2: existing primitives are unaffected by the
// number branch
// **Validates: Requirements 3.1, 3.2, 3.3, 3.4, 3.5, 8.1**
test "property: existing primitives are unaffected by the number branch" {
    const punct = "(){}[],;:.@?+-*/=<>!&|^%~";
    const tuple_gen = comptime gen.tuple2(
        u8,
        []const u8,
        gen.intRange(u8, 0, 4),
        gen.string(.{ .min_len = 2, .max_len = 8, .charset = .alpha }),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, []const u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const form: []const u8 = switch (vals[0]) {
                0 => "identifier",
                1 => "Config:IDENTIFIER",
                2 => "$name:IDENTIFIER",
                3 => &[1]u8{punct[vals[0]]},
                else => vals[1],
            };
            if (std.mem.eql(u8, form, "number")) return;

            const vocab = try presetVocab(alloc);
            const res = try parseSequenceElementK(form, 0, alloc, &vocab, &.{});
            switch (vals[0]) {
                0 => try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .identifier),
                1 => {
                    try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .identifier and res.element.matcher.text == .exact);
                    try testing.expectEqualStrings("Config", res.element.matcher.text.exact);
                },
                2 => {
                    try testing.expect(res.element.matcher.capture != null);
                    try testing.expectEqualStrings("name", res.element.matcher.capture.?.field_name);
                },
                3 => {
                    try testing.expect(res.element.matcher.kind == .punctuation);
                    try testing.expectEqualStrings(&[1]u8{punct[vals[0]]}, res.element.matcher.text.exact);
                },
                else => try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .keyword),
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: number-token-primitive, Property 6: round-trip through grammar formatting
// **Validates: Requirements 7.1, 7.2, 7.3**
test "property: round-trip through grammar formatting" {
    const opt_gen = gen.boolean();

    try minish.check(testing.allocator, opt_gen, struct {
        fn prop(optional: bool) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const seq = if (optional)
                "[\"fn\", \"number?\", \"$name:IDENTIFIER\", \"(\", \"number\"]"
            else
                "[\"fn\", \"number\", \"$name:IDENTIFIER\", \"(\"]";
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = {s}\n", .{seq});
            const grammar = try parseGrammar(source, alloc);
            const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, alloc), alloc);
            const re = try parseGrammar(formatted, alloc);

            try testing.expectEqual(@as(usize, 1), re.patterns.len);
            try testing.expectEqual(grammar.patterns[0].sequence.len, re.patterns[0].sequence.len);
            for (grammar.patterns[0].sequence, re.patterns[0].sequence) |a, b| {
                try testing.expectEqual(a.is_optional, b.is_optional);
                try testing.expectEqual(@as(u8, matcherTag(a.matcher)), @as(u8, matcherTag(b.matcher)));
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: number-token-primitive, Property 7: grammars without number are byte-for-byte
// stable (the new branch is never taken)
// **Validates: Requirements 8.1, 8.2**
test "property: grammars without number are stable through formatting" {
    const word_gen = gen.string(.{ .min_len = 2, .max_len = 8, .charset = .alpha });

    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            if (std.mem.eql(u8, word, "number") or std.mem.eql(u8, word, "identifier")) return;
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"{s}\", \"$name:IDENTIFIER\", \"(\"]\n", .{word});
            const grammar = try parseGrammar(source, alloc);
            const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, alloc), alloc);
            // The number branch must never contribute: no bare "number" primitive in output.
            try testing.expect(std.mem.indexOf(u8, formatted, "\"number\"") == null);
            try testing.expect(std.mem.indexOf(u8, formatted, "\"number?\"") == null);
            // Re-parse is stable.
            const re = try parseGrammar(formatted, alloc);
            try testing.expectEqual(grammar.patterns[0].sequence.len, re.patterns[0].sequence.len);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: plain-toml-capture-tables, Unit: bare captures + removed sublanguage
test "parseSequenceElement: bare captures only; '(' rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const res = try parseSequenceElementK("$name:IDENTIFIER", 0, alloc, &empty_vocab, &.{});
    try testing.expect(res.element.matcher.capture != null);
    try testing.expectEqualStrings("name", res.element.matcher.capture.?.field_name);
    try testing.expect(res.element.matcher.capture.?.separator == null);
    try testing.expect(res.element.matcher.capture.?.suffix_set == null);

    try testing.expectError(error.ParenthesizedCaptureParam, parseSequenceElementK("$name:IDENTIFIER(sep=\".\")", 0, alloc, &empty_vocab, &.{}));
    try testing.expectError(error.ParenthesizedCaptureParam, parseSequenceElementK("$name:IDENTIFIER(suffix=\"!?\")", 0, alloc, &empty_vocab, &.{}));
}

test "parseGrammar: Phase B capture table attaches separator/suffix" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$a:IDENTIFIER", "$b:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "b"
        \\separator = "."
        \\suffix = "!?"
    ;
    const grammar = try parseGrammar(source, alloc);
    const caps = grammar.patterns[0].captures;
    try testing.expectEqual(@as(usize, 2), caps.len);
    try testing.expect(caps[1].separator != null);
    try testing.expectEqualStrings(".", caps[1].separator.?);
    try testing.expectEqualStrings("!?", caps[1].suffix_set.?);
    try testing.expect(caps[0].separator == null);
}

test "parseGrammar: Phase B validation" {
    // Unknown field.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$a:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "zz"
        \\separator = "."
    , error.UnknownCaptureField);

    // Duplicate table for same field.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$a:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "a"
        \\separator = "."
        \\
        \\[[patterns.capture]]
        \\field = "a"
        \\suffix = "!"
    , error.DuplicateCaptureField);

    // Neither separator nor suffix.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$a:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "a"
    , error.InvalidCaptureTable);
}

test "parseGrammar: Phase C count tables parse in order" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.count]]
        \\field = "args"
        \\open = "("
        \\close = ")"
        \\separator = ","
        \\
        \\[[patterns.count]]
        \\field = "params"
        \\open = "["
        \\close = "]"
        \\separator = ";"
    ;
    const grammar = try parseGrammar(source, alloc);
    const specs = grammar.patterns[0].count_specs;
    try testing.expectEqual(@as(usize, 2), specs.len);
    try testing.expectEqualStrings("args", specs[0].field);
    try testing.expectEqualStrings("(", specs[0].open);
    try testing.expectEqualStrings(")", specs[0].close);
    try testing.expectEqualStrings(",", specs[0].separator);
    try testing.expectEqualStrings("params", specs[1].field);
}

test "parseGrammar: Phase C validation" {
    // Field collides with a capture.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$a:IDENTIFIER"]
        \\
        \\[[patterns.count]]
        \\field = "a"
        \\open = "("
        \\close = ")"
        \\separator = ","
    , error.DuplicateCountField);

    // Duplicate count fields.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\field = "n"
        \\open = "("
        \\close = ")"
        \\separator = ","
        \\
        \\[[patterns.count]]
        \\field = "n"
        \\open = "["
        \\close = "]"
        \\separator = ";"
    , error.DuplicateCountField);

    // Missing required field.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\open = "("
        \\close = ")"
        \\separator = ","
    , error.InvalidCountTable);

    // Empty separator.
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\field = "n"
        \\open = "("
        \\close = ")"
        \\separator = ""
    , error.InvalidCountTable);
}

test "formatGrammar: emits bare captures plus capture/count tables" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$a:IDENTIFIER", "$b:IDENTIFIER"]
        \\
        \\[[patterns.capture]]
        \\field = "b"
        \\separator = "."
        \\suffix = "!?"
        \\
        \\[[patterns.count]]
        \\field = "n"
        \\open = "("
        \\close = ")"
        \\separator = ","
    ;
    const input = try print_helpers.inputFromSource(source, alloc);
    const formatted = try print_helpers.formatGrammar(input, alloc);

    // Bare captures only in sequence; no parameterized form anywhere.
    try testing.expect(std.mem.indexOf(u8, formatted, "$a:IDENTIFIER\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "$b:IDENTIFIER\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "IDENTIFIER(") == null);

    // Tables emitted.
    try testing.expect(std.mem.indexOf(u8, formatted, "[[patterns.capture]]") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "field = \"b\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "separator = \".\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "suffix = \"!?\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "[[patterns.count]]") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "field = \"n\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "open = \"(\"") != null);
}

test "property: capture/count tables survive the round-trip" {
    const tuple_gen = comptime gen.tuple2(
        []const u8,
        []const u8,
        gen.string(.{ .min_len = 1, .max_len = 4, .charset = .alphanumeric }),
        gen.string(.{ .min_len = 1, .max_len = 4, .charset = .alphanumeric }),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { []const u8, []const u8 }) !void {
            const sep = vals[0];
            const suffix = vals[1];
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"$a:IDENTIFIER\"]\n\n[[patterns.capture]]\nfield = \"a\"\nseparator = \"{s}\"\nsuffix = \"{s}\"\n\n[[patterns.count]]\nfield = \"n\"\nopen = \"(\"\nclose = \")\"\nseparator = \"{s}\"\n", .{ sep, suffix, sep });
            const grammar = try parseGrammar(source, alloc);
            const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, alloc), alloc);
            const re = try parseGrammar(formatted, alloc);

            const a = grammar.patterns[0].captures[0];
            const b = re.patterns[0].captures[0];
            try testing.expectEqualStrings(a.field_name, b.field_name);
            try testing.expectEqualStrings(sep, b.separator.?);
            try testing.expectEqualStrings(suffix, b.suffix_set.?);
            try testing.expectEqual(grammar.patterns[0].count_specs.len, re.patterns[0].count_specs.len);
            try testing.expectEqualStrings(grammar.patterns[0].count_specs[0].field, re.patterns[0].count_specs[0].field);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: per-pattern-priors, Unit: prior parsing and validation
// **Validates: Requirements 1.1, 1.2, 1.3, 2.1, 2.2, 2.3, 2.4**
test "parseGrammar: prior parsing" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    {
        const source =
            \\[[patterns]]
            \\type = "t"
            \\sequence = ["identifier"]
            \\prior = 0.5
        ;
        const grammar = try parseGrammar(source, alloc);
        try testing.expectApproxEqRel(@as(f32, 0.5), grammar.patterns[0].prior, 0.001);
    }
    {
        const source =
            \\[[patterns]]
            \\type = "t"
            \\sequence = ["identifier"]
            \\prior = 2
        ;
        const grammar = try parseGrammar(source, alloc);
        try testing.expectApproxEqRel(@as(f32, 2.0), grammar.patterns[0].prior, 0.001);
    }
    {
        const source =
            \\[[patterns]]
            \\type = "t"
            \\sequence = ["identifier"]
        ;
        const grammar = try parseGrammar(source, alloc);
        try testing.expectApproxEqRel(@as(f32, 1.0), grammar.patterns[0].prior, 0.001);
    }
}

test "parseGrammar: invalid prior values rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const bad = [_][]const u8{ "0.0", "-0.1", "2.5", "\"x\"" };
    for (bad) |val| {
        const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\nprior = {s}\n", .{val});
        const result = parseGrammar(source, alloc);
        try testing.expectError(error.InvalidPriorValue, result);
    }
}

// Feature: per-pattern-priors, Property 4: Prior validation accepts in-range and rejects out-of-range
// **Validates: Requirements 2.1, 2.2, 2.3, 2.4**
test "property: prior validation accepts in-range and rejects out-of-range" {
    const tuple_gen = comptime gen.tuple2(
        i32,
        u8,
        gen.intRange(i32, -50, 50),
        gen.intRange(u8, 0, 2),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { i32, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const value: f32 = 1.0 + @as(f32, @floatFromInt(vals[0])) / 50.0;
            const text: []const u8 = switch (vals[1]) {
                0 => try std.fmt.allocPrint(alloc, "{d}", .{value}),
                1 => try std.fmt.allocPrint(alloc, "0", .{}),
                else => "\"x\"",
            };
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\nprior = {s}\n", .{text});
            const result = parseGrammar(source, alloc);
            const valid = vals[1] == 0 and value > 0.0 and value <= 2.0;
            if (valid) {
                const grammar = try result;
                try testing.expectApproxEqRel(value, grammar.patterns[0].prior, 0.001);
            } else {
                try testing.expectError(error.InvalidPriorValue, result);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: per-pattern-priors, Property 6: Round-trip preserves prior
// **Validates: Requirements 6.1, 6.2, 6.3**
test "property: round-trip preserves prior" {
    const prior_val_gen = gen.intRange(u16, 1, 200);

    try minish.check(testing.allocator, prior_val_gen, struct {
        fn prop(pct: u16) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const prior: f32 = @as(f32, @floatFromInt(pct)) / 100.0;
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\nprior = {d}\n", .{prior});
            const input = try print_helpers.inputFromSource(source, alloc);
            const formatted = try print_helpers.formatGrammar(input, alloc);
            const re = try parseGrammar(formatted, alloc);
            try testing.expectApproxEqRel(prior, re.patterns[0].prior, 0.001);

            // Default prior omits the key; re-parse restores 1.0.
            const source_default = "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\n";
            const input_default = try print_helpers.inputFromSource(source_default, alloc);
            const formatted_def = try print_helpers.formatGrammar(input_default, alloc);
            try testing.expect(std.mem.indexOf(u8, formatted_def, "prior =") == null);
            const re_def = try parseGrammar(formatted_def, alloc);
            try testing.expectApproxEqRel(@as(f32, 1.0), re_def.patterns[0].prior, 0.001);
        }
    }.prop, .{ .num_runs = 100 });
}

test "formatGrammar: prior emitted before constraints and only when non-default" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\prior = 0.4
        \\[[patterns.constraints]]
        \\type = "not"
        \\depth = 1
        \\values = ["fun"]
    ;
    const input = try print_helpers.inputFromSource(source, alloc);
    const formatted = try print_helpers.formatGrammar(input, alloc);
    const prior_pos = std.mem.indexOf(u8, formatted, "prior = 0.4").?;
    const constraints_pos = std.mem.indexOf(u8, formatted, "[[patterns.constraints]]").?;
    try testing.expect(prior_pos < constraints_pos);
}

// Feature: composable-matcher-model, Unit: new surface forms
// **Validates: Requirements 3.1, 3.2, 3.4, 4.1, 4.4, 9.1, 9.2**
test "parseSequenceElement: typed captures and kind wildcards" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    {
        const res = try parseSequenceElementK("$n:NUMBER", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .number);
        try testing.expect(res.element.matcher.capture != null);
        try testing.expectEqualStrings("n", res.element.matcher.capture.?.field_name);
    }
    {
        const res = try parseSequenceElementK("$s:STRING", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .string);
        try testing.expect(res.element.matcher.capture != null);
        try testing.expectEqualStrings("s", res.element.matcher.capture.?.field_name);
    }
    {
        const res = try parseSequenceElementK("string", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .string);
        try testing.expect(res.element.matcher.text == .any);
        try testing.expect(res.element.matcher.capture == null);
    }
    {
        const res = try parseSequenceElementK("limit:NUMBER", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .number);
        try testing.expect(res.element.matcher.text == .exact);
        try testing.expectEqualStrings("limit", res.element.matcher.text.exact);
        try testing.expect(res.element.matcher.capture == null);
    }
    {
        const res = try parseSequenceElementK("tag:STRING", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.matcher.kind == .one and res.element.matcher.kind.one == .string);
        try testing.expect(res.element.matcher.text == .exact);
        try testing.expectEqualStrings("tag", res.element.matcher.text.exact);
    }
    {
        const bad = [_][]const u8{ "$f:BOGUS", "Name:BOGUS" };
        for (bad) |elem| {
            try testing.expectError(error.InvalidKindName, parseSequenceElementK(elem, 0, alloc, &empty_vocab, &.{}));
        }
    }
}

// Feature: composable-matcher-model, Property 8: Unknown-kind rejection
// **Validates: Requirements 3.4, 9.2**
test "property: unknown kind names are rejected" {
    const word_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });

    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"$f:{s}\"]\n", .{word});
            const result = parseGrammar(source, alloc);
            if (std.mem.eql(u8, word, "IDENTIFIER") or std.mem.eql(u8, word, "NUMBER") or std.mem.eql(u8, word, "STRING")) {
                const grammar = try result;
                try testing.expect(grammar.patterns[0].captures.len > 0);
            } else {
                try testing.expectError(error.InvalidKindName, result);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: composable-matcher-model, Property 6: new-form round-trip
// **Validates: Requirements 7.1, 7.4**
test "property: new surface forms round-trip" {
    const word_gen = gen.string(.{ .min_len = 1, .max_len = 6, .charset = .alpha });

    try minish.check(testing.allocator, word_gen, struct {
        fn prop(word: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"$a:NUMBER\", \"$b:STRING\", \"string\", \"{s}:NUMBER\"]\n", .{word});
            const grammar = try parseGrammar(source, alloc);
            const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, alloc), alloc);
            const re = try parseGrammar(formatted, alloc);
            try testing.expectEqual(grammar.patterns[0].sequence.len, re.patterns[0].sequence.len);
            for (grammar.patterns[0].sequence, re.patterns[0].sequence) |a, b| {
                try testing.expectEqual(matcherTag(a.matcher), matcherTag(b.matcher));
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// --- configurable-token-kinds loader tests ---

test "parseGrammar: balanced extent table parses and leaves sequence untouched" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier", "$n:IDENTIFIER"]
        \\
        \\[[patterns.extent]]
        \\field = "body"
        \\open = "{"
        \\close = "}"
    ;
    const grammar = try parseGrammar(source, alloc);
    const ext = grammar.patterns[0].extent.?;
    try testing.expectEqualStrings("body", ext.field);
    try testing.expect(ext.mode == .balanced);
    try testing.expectEqualStrings("{", ext.mode.balanced.open);
    try testing.expectEqualStrings("}", ext.mode.balanced.close);
    try testing.expectEqual(@as(usize, 2), grammar.patterns[0].sequence.len);
}

test "parseGrammar: terminator extent with and without at_column" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const with_col =
        \\[[patterns]]
        \\type = "clause"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "region"
        \\terminator = "."
        \\at_column = 0
    ;
    const g1 = try parseGrammar(with_col, alloc);
    const t1 = g1.patterns[0].extent.?.mode.terminator;
    try testing.expectEqualStrings(".", t1.terminator);
    try testing.expectEqual(@as(?u16, 0), t1.at_column);

    const no_col =
        \\[[patterns]]
        \\type = "clause"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "region"
        \\terminator = "."
    ;
    const g2 = try parseGrammar(no_col, alloc);
    const t2 = g2.patterns[0].extent.?.mode.terminator;
    try testing.expectEqual(@as(?u16, null), t2.at_column);
}

test "formatGrammar: emits both extent modes; round-trips" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const source =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "body"
        \\open = "{"
        \\close = "}"
        \\
        \\[[patterns]]
        \\type = "clause"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "region"
        \\terminator = "."
        \\at_column = 0
    ;
    const input = try print_helpers.inputFromSource(source, alloc);
    const formatted = try print_helpers.formatGrammar(input, alloc);
    try testing.expect(std.mem.indexOf(u8, formatted, "[[patterns.extent]]") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "open = \"{\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "terminator = \".\"") != null);
    try testing.expect(std.mem.indexOf(u8, formatted, "at_column = 0") != null);

    const re = try parseGrammar(formatted, alloc);
    const e1 = re.patterns[0].extent.?;
    try testing.expectEqualStrings("body", e1.field);
    try testing.expect(e1.mode == .balanced);
    const e2 = re.patterns[1].extent.?;
    try testing.expectEqualStrings("region", e2.field);
    try testing.expect(e2.mode == .terminator);
    try testing.expectEqual(@as(?u16, 0), e2.mode.terminator.at_column);
}

const embed_pat = "[[patterns]]\ntype = \"t\"\nsequence = [\"$name:IDENTIFIER\"]\n";

const embed_extent = "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\n";

test "parseGrammar: [[patterns.embed]] stores label and from" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const g = try parseGrammar(embed_pat ++ embed_extent ++ "\n[[patterns.embed]]\nlabel = \"name\"\nfrom = \"end\"\n", arena.allocator());
    const embed = g.patterns[0].embed.?;
    try testing.expectEqualStrings("name", embed.label.?);
    try testing.expectEqual(grammar_model.EmbedFrom.end, embed.from);
}

test "parseGrammar: [[patterns.embed]] defaults to next_line and no label" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const g = try parseGrammar(embed_pat ++ embed_extent ++ "\n[[patterns.embed]]\n", arena.allocator());
    const embed = g.patterns[0].embed.?;
    try testing.expect(embed.label == null);
    try testing.expectEqual(grammar_model.EmbedFrom.next_line, embed.from);
}

test "parseGrammar: [[patterns.embed]] validation errors" {
    try expectGrammarError(embed_pat ++ "\n[[patterns.embed]]\n", error.EmbedWithoutExtent);
    try expectGrammarError(embed_pat ++ embed_extent ++ "\n[[patterns.embed]]\nlabel = \"nope\"\n", error.EmbedLabelNotCapture);
    try expectGrammarError(embed_pat ++ embed_extent ++ "\n[[patterns.embed]]\nfrom = \"middle\"\n", error.InvalidEmbedFrom);
    try expectGrammarError(embed_pat ++ embed_extent ++ "\n[[patterns.embed]]\n\n[[patterns.embed]]\n", error.DuplicateEmbedTable);
}

test "formatGrammar: emits [[patterns.embed]] and round-trips it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const input = try print_helpers.inputFromSource(embed_pat ++ embed_extent ++ "\n[[patterns.embed]]\nlabel = \"name\"\nfrom = \"end\"\n", a);
    const text = try print_helpers.formatGrammar(input, a);
    try testing.expect(std.mem.indexOf(u8, text, "[[patterns.embed]]") != null);
    const back = try parseGrammar(text, a);
    try testing.expectEqualStrings("name", back.patterns[0].embed.?.label.?);
    try testing.expectEqual(grammar_model.EmbedFrom.end, back.patterns[0].embed.?.from);
}

test "parseGrammar: [[patterns.extent]] terminator_capture names a capture" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const g = try parseGrammar(embed_pat ++ "\n[[patterns.extent]]\nfield = \"e\"\nterminator_capture = \"name\"\n", arena.allocator());
    const t = g.patterns[0].extent.?.mode.terminator;
    try testing.expectEqualStrings("name", t.capture.?);
    try testing.expectEqualStrings("", t.terminator);
}

test "parseGrammar: terminator_capture validation" {
    try expectGrammarError(embed_pat ++ "\n[[patterns.extent]]\nfield = \"e\"\nterminator_capture = \"nope\"\n", error.TerminatorCaptureNotCapture);
    try expectGrammarError(embed_pat ++ "\n[[patterns.extent]]\nfield = \"e\"\nterminator = \".\"\nterminator_capture = \"name\"\n", error.TerminatorCaptureConflict);
    try expectGrammarError(embed_pat ++ "\n[[patterns.extent]]\nfield = \"e\"\nopen = \"{\"\nclose = \"}\"\nterminator_capture = \"name\"\n", error.TerminatorCaptureConflict);
}

test "formatGrammar: terminator_capture round-trips" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const input = try print_helpers.inputFromSource(embed_pat ++ "\n[[patterns.extent]]\nfield = \"e\"\nterminator_capture = \"name\"\nat_column = 0\n", a);
    const text = try print_helpers.formatGrammar(input, a);
    try testing.expect(std.mem.indexOf(u8, text, "terminator_capture = \"name\"") != null);
    const back = try parseGrammar(text, a);
    const t = back.patterns[0].extent.?.mode.terminator;
    try testing.expectEqualStrings("name", t.capture.?);
    try testing.expectEqual(@as(?u16, 0), t.at_column);
}

test "parseGrammar: extent validation errors" {
    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "x"
        \\open = "{"
        \\close = "}"
        \\terminator = "."
    , error.ExtentModeConflict);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "x"
    , error.ExtentNoMode);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "x"
        \\open = "{"
    , error.ExtentIncompleteBalanced);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = ""
        \\open = "{"
        \\close = "}"
    , error.InvalidExtentField);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "x"
        \\terminator = ""
    , error.InvalidExtentDelimiter);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "x"
        \\open = "{"
        \\close = "}"
        \\at_column = 0
    , error.ExtentAtColumnWithoutTerminator);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "x"
        \\terminator = "."
        \\at_column = 70000
    , error.InvalidExtentAtColumn);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["$n:IDENTIFIER"]
        \\
        \\[[patterns.extent]]
        \\field = "n"
        \\open = "{"
        \\close = "}"
    , error.DuplicateExtentField);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.count]]
        \\field = "args"
        \\open = "("
        \\close = ")"
        \\separator = ","
        \\
        \\[[patterns.extent]]
        \\field = "args"
        \\open = "{"
        \\close = "}"
    , error.DuplicateExtentField);

    try expectGrammarError(
        \\[[patterns]]
        \\type = "t"
        \\sequence = ["identifier"]
        \\
        \\[[patterns.extent]]
        \\field = "a"
        \\open = "{"
        \\close = "}"
        \\
        \\[[patterns.extent]]
        \\field = "b"
        \\terminator = "."
    , error.TooManyExtentTables);
}

// Feature: region-extent, Property 12: Malformed extent tables are rejected at
// load time
test "property: malformed extent tables are rejected at load time" {
    const bad_tables = [_][]const u8{
        "open = \"{\"\nclose = \"}\"\nterminator = \".\"",
        "field = \"x\"",
        "field = \"x\"\nopen = \"{\"",
        "field = \"\"\nopen = \"{\"\nclose = \"}\"",
        "field = \"x\"\nterminator = \"\"",
        "field = \"x\"\nopen = \"{\"\nclose = \"}\"\nat_column = 0",
        "field = \"x\"\nterminator = \".\"\nat_column = 70000",
        "field = \"x\"\nterminator = \".\"\nat_column = -1",
    };
    const idx_gen = gen.intRange(u8, 0, bad_tables.len - 1);

    try minish.check(testing.allocator, idx_gen, struct {
        fn prop(idx: u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\n\n[[patterns.extent]]\n{s}\n", .{bad_tables[idx]});
            const result = parseGrammar(source, alloc);
            if (result) |g| {
                try testing.expect(g.patterns[0].extent == null);
            } else |e| {
                switch (e) {
                    error.ExtentModeConflict,
                    error.ExtentNoMode,
                    error.ExtentIncompleteBalanced,
                    error.InvalidExtentField,
                    error.InvalidExtentDelimiter,
                    error.ExtentAtColumnWithoutTerminator,
                    error.InvalidExtentAtColumn,
                    error.DuplicateExtentField,
                    => {},
                    else => return e,
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: region-extent, Property 13: Extent values are grammar-driven (round-
// trip half)
test "property: extent tables round-trip unchanged" {
    const text_gen = gen.string(.{ .min_len = 1, .max_len = 4, .charset = .alphanumeric });
    try minish.check(testing.allocator, text_gen, struct {
        fn prop(tok: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const source = try std.fmt.allocPrint(alloc, "[[patterns]]\ntype = \"t\"\nsequence = [\"identifier\"]\n\n[[patterns.extent]]\nfield = \"n\"\nopen = \"{s}\"\nclose = \"{s}\"\n", .{ tok, tok });
            const grammar = try parseGrammar(source, alloc);
            const formatted = try print_helpers.formatGrammar(try print_helpers.inputFromSource(source, alloc), alloc);
            const re = try parseGrammar(formatted, alloc);
            const a = grammar.patterns[0].extent.?;
            const b = re.patterns[0].extent.?;
            try testing.expectEqualStrings(a.field, b.field);
            try testing.expect(a.mode == .balanced and b.mode == .balanced);
            try testing.expectEqualStrings(a.mode.balanced.open, b.mode.balanced.open);
            try testing.expectEqualStrings(a.mode.balanced.close, b.mode.balanced.close);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: pattern-provenance, Req 2.2: `pattern` is a reserved event key, so a
// capture, count field or extent field cannot carry it.
test "parseGrammar: a count, extent or capture named pattern is rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const count_src =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["fn", "$n:IDENTIFIER", "("]
        \\
        \\[[patterns.count]]
        \\field = "pattern"
        \\open = "("
        \\close = ")"
        \\separator = ","
    ;
    try testing.expectError(error.ReservedFieldName, parseGrammar(count_src, arena.allocator()));
    const extent_src =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["fn", "$n:IDENTIFIER"]
        \\
        \\[[patterns.extent]]
        \\field = "pattern"
        \\open = "{"
        \\close = "}"
    ;
    try testing.expectError(error.ReservedFieldName, parseGrammar(extent_src, arena.allocator()));
    const capture_src =
        \\[[patterns]]
        \\type = "fn"
        \\sequence = ["fn", "$pattern:IDENTIFIER"]
    ;
    try testing.expectError(error.ReservedCaptureName, parseGrammar(capture_src, arena.allocator()));
}

test "parseGrammar: a capture, count, extent or leading-comment field named block_end loads" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const types = @import("types.zig");
    try testing.expect(!types.isReservedEventKey("block_end"));
    try testing.expect(types.isReservedEventKey("block_start"));
    const capture = try parseGrammar("[[patterns]]\ntype = \"fn\"\nsequence = [\"fn\", \"$block_end:IDENTIFIER\"]\n", a);
    try testing.expectEqualStrings("block_end", capture.patterns[0].captures[0].field_name);
    const count = try parseGrammar(plain_pat ++ "\n[[patterns.count]]\nfield = \"block_end\"\nopen = \"(\"\nclose = \")\"\nseparator = \",\"\n", a);
    try testing.expectEqual(@as(usize, 1), count.patterns[0].count_specs.len);
    const extent = try parseGrammar(plain_pat ++ "\n[[patterns.extent]]\nfield = \"block_end\"\nopen = \"{\"\nclose = \"}\"\n", a);
    try testing.expect(extent.patterns[0].extent != null);
    const lead = try parseGrammar(kinds_head ++ doc_pat ++ "\n[[patterns.leading_comment]]\nkind = \"doc\"\nfield = \"block_end\"\n", a);
    try testing.expectEqual(@as(usize, 1), lead.patterns[0].comment_runs.len);
}

// confidence-docs-and-keyword-lint task 1.1: relaxable() classifies element forms.
// Red until task 2.1 adds grammar_model.relaxable (compile error counts as red).
test "relaxable: every parseSequenceElementK element form" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const vocab = try presetVocab(alloc);

    // Plain literal: keyword + exact text.
    {
        const res = try parseSequenceElementK("func", 0, alloc, &empty_vocab, &.{});
        try testing.expect(grammar_model.relaxable(res.element.matcher.kind, res.element.matcher.text));
    }
    // Optional literal: matcher is the same; optional flag does not change relaxability.
    {
        const res = try parseSequenceElementK("func?", 0, alloc, &empty_vocab, &.{});
        try testing.expect(res.element.is_optional);
        try testing.expect(grammar_model.relaxable(res.element.matcher.kind, res.element.matcher.text));
    }
    // word:IDENTIFIER: exact-text identifier matcher (full match, not relaxed).
    {
        const res = try parseSequenceElementK("func:IDENTIFIER", 0, alloc, &empty_vocab, &.{});
        try testing.expect(!grammar_model.relaxable(res.element.matcher.kind, res.element.matcher.text));
    }
    // Punctuation literal.
    {
        const res = try parseSequenceElementK("(", 0, alloc, &vocab, &.{});
        try testing.expect(!grammar_model.relaxable(res.element.matcher.kind, res.element.matcher.text));
    }
    // Class wildcards (identifier / number / string).
    {
        const id = try parseSequenceElementK("identifier", 0, alloc, &empty_vocab, &.{});
        try testing.expect(!grammar_model.relaxable(id.element.matcher.kind, id.element.matcher.text));
        const num = try parseSequenceElementK("number", 0, alloc, &empty_vocab, &.{});
        try testing.expect(!grammar_model.relaxable(num.element.matcher.kind, num.element.matcher.text));
        const str = try parseSequenceElementK("string", 0, alloc, &empty_vocab, &.{});
        try testing.expect(!grammar_model.relaxable(str.element.matcher.kind, str.element.matcher.text));
    }
    // Vocabulary kind wildcard (named comment kind form).
    {
        const res = try parseSequenceElementK("line", 0, alloc, &empty_vocab, &.{"line"});
        try testing.expect(!grammar_model.relaxable(res.element.matcher.kind, res.element.matcher.text));
    }
    // Capture.
    {
        const res = try parseSequenceElementK("$name:IDENTIFIER", 0, alloc, &empty_vocab, &.{});
        try testing.expect(!grammar_model.relaxable(res.element.matcher.kind, res.element.matcher.text));
    }
}
