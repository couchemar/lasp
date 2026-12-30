const std = @import("std");
const types = @import("types.zig");
const utf8 = @import("../utf8.zig");
const QueryFilter = types.QueryFilter;
const TypeSelector = types.TypeSelector;
const AttributeCondition = types.AttributeCondition;
const ComparisonOp = types.ComparisonOp;
const AttributeValue = types.AttributeValue;
const NumberValue = types.NumberValue;

pub const ParseError = error{
    EmptySelector,
    UnclosedBracket,
    MissingFieldName,
    MissingOperator,
    MissingValue,
    UnclosedQuote,
    InvalidOperator,
    InvalidNumericValue,
    UnexpectedCharacter,
    ExpectedQuotedValue,
    OutOfMemory,
};

/// Reads the operator sigil at `pos` and advances past it. Returns the parsed
/// ComparisonOp. A `~`/`^`/`$`/`!` not followed by `=` is InvalidOperator, as
/// is any other lead byte (Req 9).
fn readOperator(trimmed: []const u8, pos: *usize) ParseError!ComparisonOp {
    const c = trimmed[pos.*];
    switch (c) {
        '=' => {
            pos.* += 1;
            return .eq;
        },
        '<' => {
            if (pos.* + 1 < trimmed.len and trimmed[pos.* + 1] == '=') {
                pos.* += 2;
                return .lte;
            }
            pos.* += 1;
            return .lt;
        },
        '>' => {
            if (pos.* + 1 < trimmed.len and trimmed[pos.* + 1] == '=') {
                pos.* += 2;
                return .gte;
            }
            pos.* += 1;
            return .gt;
        },
        '!' => {
            if (pos.* + 1 >= trimmed.len or trimmed[pos.* + 1] != '=') return ParseError.InvalidOperator;
            pos.* += 2;
            return .neq;
        },
        '~' => {
            if (pos.* + 1 >= trimmed.len or trimmed[pos.* + 1] != '=') return ParseError.InvalidOperator;
            pos.* += 2;
            return .contains;
        },
        '^' => {
            if (pos.* + 1 >= trimmed.len or trimmed[pos.* + 1] != '=') return ParseError.InvalidOperator;
            pos.* += 2;
            return .prefix;
        },
        '$' => {
            if (pos.* + 1 >= trimmed.len or trimmed[pos.* + 1] != '=') return ParseError.InvalidOperator;
            pos.* += 2;
            return .suffix;
        },
        else => return ParseError.InvalidOperator,
    }
}

/// Reads a quoted string starting at the opening `"` at `pos`; advances past
/// the closing quote and returns the duped content. Unclosed → UnclosedQuote.
fn readQuotedString(trimmed: []const u8, pos: *usize, allocator: std.mem.Allocator) ParseError![]const u8 {
    std.debug.assert(trimmed[pos.*] == '"');
    pos.* += 1; // skip opening quote
    const val_start = pos.*;
    while (pos.* < trimmed.len and trimmed[pos.*] != '"') : (pos.* += 1) {}
    if (pos.* >= trimmed.len) return ParseError.UnclosedQuote;
    const val_str = trimmed[val_start..pos.*];
    pos.* += 1; // skip closing quote
    return allocator.dupe(u8, val_str) catch ParseError.OutOfMemory;
}

/// Reads one unquoted numeral: `float` always, plus `exact` when the numeral
/// is an integer that fits in i64 (no fraction, no exponent).
fn readNumber(raw: []const u8) ParseError!NumberValue {
    if (raw.len == 0) return ParseError.MissingValue;
    const float = std.fmt.parseFloat(f32, raw) catch return ParseError.InvalidNumericValue;
    const exact: ?i64 = std.fmt.parseInt(i64, raw, 10) catch null;
    return .{ .float = float, .exact = exact };
}

/// Parses a selector string into a QueryFilter.
/// All strings in the returned QueryFilter are allocated with the provided allocator.
pub fn parse(selector: []const u8, allocator: std.mem.Allocator) ParseError!QueryFilter {
    // Trim leading/trailing whitespace
    const trimmed = std.mem.trim(u8, selector, " \t\r\n");
    if (trimmed.len == 0) return ParseError.EmptySelector;

    var pos: usize = 0;
    const type_selector = try parseTypeSelector(trimmed, &pos, allocator);

    var conditions: std.ArrayList(AttributeCondition) = .empty;
    errdefer {
        for (conditions.items) |cond| {
            allocator.free(cond.field);
            switch (cond.value) {
                .string => |s| allocator.free(s),
                .number => {},
            }
        }
        conditions.deinit(allocator);
        switch (type_selector) {
            .named => |n| allocator.free(n),
            .wildcard => {},
        }
    }

    while (pos < trimmed.len) {
        const cond = try parseCondition(trimmed, &pos, allocator);
        conditions.append(allocator, cond) catch {
            allocator.free(cond.field);
            switch (cond.value) {
                .string => |s| allocator.free(s),
                .number => {},
            }
            return ParseError.OutOfMemory;
        };
    }

    return QueryFilter{
        .type_selector = type_selector,
        .conditions = conditions.toOwnedSlice(allocator) catch return ParseError.OutOfMemory,
    };
}

/// Step 1: read the type selector up to the first `[` (or end of string).
fn parseTypeSelector(trimmed: []const u8, pos: *usize, allocator: std.mem.Allocator) ParseError!TypeSelector {
    const type_start = pos.*;
    while (pos.* < trimmed.len and trimmed[pos.*] != '[') : (pos.* += 1) {}
    const type_raw = std.mem.trim(u8, trimmed[type_start..pos.*], " \t\r\n");
    if (type_raw.len == 0) return ParseError.EmptySelector;
    if (std.mem.eql(u8, type_raw, "*")) return .wildcard;
    const name = allocator.dupe(u8, type_raw) catch return ParseError.OutOfMemory;
    return .{ .named = name };
}

/// The syntax characters that end a selector field name: the operator
/// characters, the brackets and whitespace.
const selector_name_stops = "=!~^$<>[] \t\r\n";

/// One `[field<op>value]` condition. Allocates `field` and any string value.
fn parseCondition(trimmed: []const u8, pos: *usize, allocator: std.mem.Allocator) ParseError!AttributeCondition {
    if (trimmed[pos.*] != '[') return ParseError.UnexpectedCharacter;
    pos.* += 1; // skip '['

    // 2a. Read the field name: the shared name rule (`utf8.nameLen`)
    const field_start = pos.*;
    pos.* += utf8.nameLen(trimmed[pos.*..], selector_name_stops);
    const field_name = trimmed[field_start..pos.*];
    if (field_name.len == 0) return ParseError.MissingFieldName;
    if (pos.* >= trimmed.len) return ParseError.UnclosedBracket;

    // 2b. Read operator
    if (trimmed[pos.*] == ']') return ParseError.MissingOperator;
    const op = try readOperator(trimmed, pos);
    if (pos.* >= trimmed.len) return ParseError.UnclosedBracket;

    // 2c. Read value
    const value = try parseValue(op, trimmed, pos, allocator);

    // 2d. Expect ']'
    if (pos.* >= trimmed.len or trimmed[pos.*] != ']') {
        switch (value) {
            .string => |s| allocator.free(s),
            .number => {},
        }
        return ParseError.UnclosedBracket;
    }
    pos.* += 1; // skip ']'

    const field_duped = allocator.dupe(u8, field_name) catch {
        switch (value) {
            .string => |s| allocator.free(s),
            .number => {},
        }
        return ParseError.OutOfMemory;
    };
    return .{ .field = field_duped, .op = op, .value = value };
}

fn parseValue(op: ComparisonOp, trimmed: []const u8, pos: *usize, allocator: std.mem.Allocator) ParseError!AttributeValue {
    return switch (op) {
        .eq, .neq => blk: {
            // Quoted string value, or unquoted numeric value (count fields).
            if (trimmed[pos.*] != '"') {
                const val_start = pos.*;
                while (pos.* < trimmed.len and trimmed[pos.*] != ']') : (pos.* += 1) {}
                const val_raw = std.mem.trim(u8, trimmed[val_start..pos.*], " \t");
                break :blk .{ .number = try readNumber(val_raw) };
            }
            break :blk .{ .string = try readQuotedString(trimmed, pos, allocator) };
        },
        .gt, .lt, .lte, .gte => blk: {
            // Ordering operators read one unquoted number.
            const val_start = pos.*;
            while (pos.* < trimmed.len and trimmed[pos.*] != ']') : (pos.* += 1) {}
            const val_raw = std.mem.trim(u8, trimmed[val_start..pos.*], " \t");
            break :blk .{ .number = try readNumber(val_raw) };
        },
        .contains, .prefix, .suffix => blk: {
            // Substring operators accept a quoted string value ONLY (Req 7).
            if (trimmed[pos.*] != '"') return ParseError.ExpectedQuotedValue;
            break :blk .{ .string = try readQuotedString(trimmed, pos, allocator) };
        },
    };
}
