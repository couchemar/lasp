const std = @import("std");
const testing = std.testing;
const H = @import("parser_test_helpers.zig");
const minish = @import("minish");
const parser_mod = @import("parser.zig");
const types = @import("types.zig");

const ComparisonOp = types.ComparisonOp;
const ParseError = parser_mod.ParseError;
const freeFilter = H.freeFilter;
const gen = minish.gen;
const parse = parser_mod.parse;

test "parse: type-only selector 'function'" {
    const f = try parse("function", testing.allocator);
    defer freeFilter(f, testing.allocator);

    try testing.expectEqualStrings("function", f.type_selector.named);
    try testing.expectEqual(@as(usize, 0), f.conditions.len);
}

test "parse: wildcard selector '*'" {
    const f = try parse("*", testing.allocator);
    defer freeFilter(f, testing.allocator);

    try testing.expect(f.type_selector == .wildcard);
    try testing.expectEqual(@as(usize, 0), f.conditions.len);
}

test "parse: type + equality condition" {
    const f = try parse("function[name=\"foo\"]", testing.allocator);
    defer freeFilter(f, testing.allocator);

    try testing.expectEqualStrings("function", f.type_selector.named);
    try testing.expectEqual(@as(usize, 1), f.conditions.len);
    try testing.expectEqualStrings("name", f.conditions[0].field);
    try testing.expectEqual(ComparisonOp.eq, f.conditions[0].op);
    try testing.expectEqualStrings("foo", f.conditions[0].value.string);
}

test "parse: type + negation condition" {
    const f = try parse("function[name!=\"print\"]", testing.allocator);
    defer freeFilter(f, testing.allocator);

    try testing.expectEqualStrings("function", f.type_selector.named);
    try testing.expectEqual(@as(usize, 1), f.conditions.len);
    try testing.expectEqualStrings("name", f.conditions[0].field);
    try testing.expectEqual(ComparisonOp.neq, f.conditions[0].op);
    try testing.expectEqualStrings("print", f.conditions[0].value.string);
}

test "parse: type + greater-than condition" {
    const f = try parse("call[confidence>0.7]", testing.allocator);
    defer freeFilter(f, testing.allocator);

    try testing.expectEqualStrings("call", f.type_selector.named);
    try testing.expectEqual(@as(usize, 1), f.conditions.len);
    try testing.expectEqualStrings("confidence", f.conditions[0].field);
    try testing.expectEqual(ComparisonOp.gt, f.conditions[0].op);
    try testing.expect(f.conditions[0].value.number.float == 0.7);
}

test "parse: wildcard + condition" {
    const f = try parse("*[confidence>0.9]", testing.allocator);
    defer freeFilter(f, testing.allocator);

    try testing.expect(f.type_selector == .wildcard);
    try testing.expectEqual(@as(usize, 1), f.conditions.len);
    try testing.expectEqualStrings("confidence", f.conditions[0].field);
    try testing.expectEqual(ComparisonOp.gt, f.conditions[0].op);
    try testing.expect(f.conditions[0].value.number.float == 0.9);
}

test "parse: multiple conditions" {
    const f = try parse("function[name=\"foo\"][confidence>0.8]", testing.allocator);
    defer freeFilter(f, testing.allocator);

    try testing.expectEqualStrings("function", f.type_selector.named);
    try testing.expectEqual(@as(usize, 2), f.conditions.len);

    try testing.expectEqualStrings("name", f.conditions[0].field);
    try testing.expectEqual(ComparisonOp.eq, f.conditions[0].op);
    try testing.expectEqualStrings("foo", f.conditions[0].value.string);

    try testing.expectEqualStrings("confidence", f.conditions[1].field);
    try testing.expectEqual(ComparisonOp.gt, f.conditions[1].op);
    try testing.expect(f.conditions[1].value.number.float == 0.8);
}

test "parse error: empty string" {
    const result = parse("", testing.allocator);
    try testing.expectError(ParseError.EmptySelector, result);
}

test "parse error: whitespace-only string" {
    const result = parse("   ", testing.allocator);
    try testing.expectError(ParseError.EmptySelector, result);
}

test "parse error: unclosed bracket" {
    const result = parse("function[name=\"foo\"", testing.allocator);
    try testing.expectError(ParseError.UnclosedBracket, result);
}

test "parse error: missing field name" {
    const result = parse("function[=\"foo\"]", testing.allocator);
    try testing.expectError(ParseError.MissingFieldName, result);
}

test "parse error: missing operator (field then close bracket)" {
    const result = parse("function[name]", testing.allocator);
    try testing.expectError(ParseError.MissingOperator, result);
}

test "parse error: unclosed quote" {
    const result = parse("function[name=\"foo]", testing.allocator);
    try testing.expectError(ParseError.UnclosedQuote, result);
}

test "parse error: invalid operator" {
    const result = parse("function[name~\"foo\"]", testing.allocator);
    try testing.expectError(ParseError.InvalidOperator, result);
}

test "parse error: invalid numeric value" {
    const result = parse("call[confidence>abc]", testing.allocator);
    try testing.expectError(ParseError.InvalidNumericValue, result);
}

// Feature: plain-toml-capture-tables, Unit: unquoted numeric values for =/!=
// **Validates: Requirement 8.1**
test "parse: unquoted numeric values for eq/neq" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    {
        const f = try parse("fn[args=2]", alloc);
        try testing.expectEqual(.eq, f.conditions[0].op);
        try testing.expect(f.conditions[0].value == .number);
        try testing.expectApproxEqRel(@as(f32, 2.0), f.conditions[0].value.number.float, 0.001);
    }
    {
        const f = try parse("fn[args!=0]", alloc);
        try testing.expectEqual(.neq, f.conditions[0].op);
        try testing.expect(f.conditions[0].value == .number);
    }
    {
        const f = try parse("fn[args=\"2\"]", alloc);
        try testing.expect(f.conditions[0].value == .string);
        try testing.expectEqualStrings("2", f.conditions[0].value.string);
    }
    {
        try testing.expectError(ParseError.InvalidNumericValue, parse("fn[args=abc]", alloc));
    }
}

// --- Substring operator parsing (Spec: query-comparison-operators) ---

test "parse: contains/prefix/suffix sigils with quoted values" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    {
        const f = try parse("function[name~=\"dead\"]", alloc);
        try testing.expectEqual(ComparisonOp.contains, f.conditions[0].op);
        try testing.expect(f.conditions[0].value == .string);
        try testing.expectEqualStrings("dead", f.conditions[0].value.string);
    }
    {
        const f = try parse("function[name^=\"test_\"]", alloc);
        try testing.expectEqual(ComparisonOp.prefix, f.conditions[0].op);
        try testing.expectEqualStrings("test_", f.conditions[0].value.string);
    }
    {
        const f = try parse("call[callee$=\"export_quotes\"]", alloc);
        try testing.expectEqual(ComparisonOp.suffix, f.conditions[0].op);
        try testing.expectEqualStrings("export_quotes", f.conditions[0].value.string);
    }
}

test "parse error: lone ~/^/$ sigil is InvalidOperator" {
    try testing.expectError(ParseError.InvalidOperator, parse("function[name~\"x\"]", testing.allocator));
    try testing.expectError(ParseError.InvalidOperator, parse("function[name^\"x\"]", testing.allocator));
    try testing.expectError(ParseError.InvalidOperator, parse("function[name$\"x\"]", testing.allocator));
    try testing.expectError(ParseError.InvalidOperator, parse("function[name!\"x\"]", testing.allocator));
}

test "parse error: substring operator with unquoted value is ExpectedQuotedValue" {
    try testing.expectError(ParseError.ExpectedQuotedValue, parse("function[name~=dead]", testing.allocator));
    try testing.expectError(ParseError.ExpectedQuotedValue, parse("function[name^=test_]", testing.allocator));
    try testing.expectError(ParseError.ExpectedQuotedValue, parse("call[callee$=export_quotes]", testing.allocator));
}

test "parse: substring ops inherit unclosed-quote handling" {
    try testing.expectError(ParseError.UnclosedQuote, parse("function[name~=\"dead]", testing.allocator));
}

// --- Spec: query-comparison-operators property tests ---

// Feature: query-comparison-operators, Property 4: Substring operators parse
// only quoted values
test "property: substring operators parse only quoted values (P4)" {
    const tuple_gen = comptime gen.tuple3(
        u8,
        []const u8,
        []const u8,
        gen.intRange(u8, 0, 2),
        gen.string(.{ .min_len = 0, .max_len = 10, .charset = .alphanumeric }),
        gen.string(.{ .min_len = 1, .max_len = 6, .charset = .alpha }),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, []const u8, []const u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const sigil = switch (vals[0]) {
                0 => "~=",
                1 => "^=",
                else => "$=",
            };
            const quoted = try std.fmt.allocPrint(alloc, "function[name{s}\"{s}\"]", .{ sigil, vals[1] });
            const f = try parse(quoted, alloc);
            const op: ComparisonOp = switch (vals[0]) {
                0 => .contains,
                1 => .prefix,
                else => .suffix,
            };
            try testing.expectEqual(op, f.conditions[0].op);
            try testing.expect(f.conditions[0].value == .string);
            try testing.expectEqualStrings(vals[1], f.conditions[0].value.string);

            const unquoted = try std.fmt.allocPrint(alloc, "function[name{s}{s}]", .{ sigil, vals[2] });
            try testing.expectError(ParseError.ExpectedQuotedValue, parse(unquoted, alloc));
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: query-comparison-operators, Property 6: Invalid operator sigils are
// rejected without crashing
test "property: invalid operator sigils are rejected without crashing (P6)" {
    const tuple_gen = comptime gen.tuple2(
        []const u8,
        []const u8,
        gen.string(.{ .min_len = 1, .max_len = 2, .charset = .alpha }),
        gen.string(.{ .min_len = 1, .max_len = 6, .charset = .alphanumeric }),
    );

    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { []const u8, []const u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const alloc = arena.allocator();

            const s = try std.fmt.allocPrint(alloc, "function[name{s}\"{s}\"]", .{ vals[0], vals[1] });
            // Any sigil that is not exactly one of the six valid forms is a
            // parse error; never a crash.
            // Quoted-value-valid sigils: = != ~= ^= $= (gt takes an unquoted
            // number, so with a quoted value it must error — never crash).
            const valid = std.mem.eql(u8, vals[0], "=") or
                std.mem.eql(u8, vals[0], "!=") or
                std.mem.eql(u8, vals[0], "~=") or
                std.mem.eql(u8, vals[0], "^=") or
                std.mem.eql(u8, vals[0], "$=");
            const result = parse(s, alloc);
            if (valid) {
                _ = try result;
            } else {
                const r = result catch return; // parse error → property holds
                _ = r;
                return error.ShouldHaveFailed;
            }
        }
    }.prop, .{ .num_runs = 100 });
}

test "parser: >= and <= lex as one operator" {
    const f = try parse("function[line>=3]", testing.allocator);
    defer freeFilter(f, testing.allocator);
    try testing.expect(f.conditions[0].op == .gte);
    const f2 = try parse("function[line<=3]", testing.allocator);
    defer freeFilter(f2, testing.allocator);
    try testing.expect(f2.conditions[0].op == .lte);
}

test "parser: < and > alone still lex" {
    const f = try parse("function[line<3]", testing.allocator);
    defer freeFilter(f, testing.allocator);
    try testing.expect(f.conditions[0].op == .lt);
    const f2 = try parse("function[line>3]", testing.allocator);
    defer freeFilter(f2, testing.allocator);
    try testing.expect(f2.conditions[0].op == .gt);
}

test "parser: exact integer tracking" {
    const f = try parse("function[line>50]", testing.allocator);
    defer freeFilter(f, testing.allocator);
    try testing.expectEqual(@as(?i64, 50), f.conditions[0].value.number.exact);
    const f2 = try parse("function[line>2.5]", testing.allocator);
    defer freeFilter(f2, testing.allocator);
    try testing.expect(f2.conditions[0].value.number.exact == null);
    const f3 = try parse("function[line>1e3]", testing.allocator);
    defer freeFilter(f3, testing.allocator);
    try testing.expect(f3.conditions[0].value.number.exact == null);
    const f4 = try parse("function[line>-3]", testing.allocator);
    defer freeFilter(f4, testing.allocator);
    try testing.expectEqual(@as(?i64, -3), f4.conditions[0].value.number.exact);
    const f5 = try parse("function[line>16777217]", testing.allocator);
    defer freeFilter(f5, testing.allocator);
    try testing.expectEqual(@as(?i64, 16777217), f5.conditions[0].value.number.exact);
}

test "parser: ordering operator value errors" {
    try testing.expectError(error.MissingValue, parse("function[line<]", testing.allocator));
    try testing.expectError(error.InvalidNumericValue, parse("function[line<abc]", testing.allocator));
    try testing.expectError(error.InvalidNumericValue, parse("function[line<\"3\"]", testing.allocator));
}
