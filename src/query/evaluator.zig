const events_mod = @import("../parser/events.zig");
const std = @import("std");
const StructuralEvent = events_mod.StructuralEvent;
const CaptureEntry = events_mod.CaptureEntry;
const IntegerField = events_mod.IntegerField;
const filter_mod = @import("filter.zig");
const QueryFilter = filter_mod.QueryFilter;
const TypeSelector = filter_mod.TypeSelector;
const AttributeCondition = filter_mod.AttributeCondition;
const ComparisonOp = filter_mod.ComparisonOp;
const AttributeValue = filter_mod.AttributeValue;
const NumberValue = filter_mod.NumberValue;

/// Filters events against a query filter.
/// Returns a new slice containing only matching events.
/// The returned slice is allocated with the provided allocator.
/// Input events are not modified. Output preserves input order.
pub fn evaluate(
    events_list: []const StructuralEvent,
    query_filter: QueryFilter,
    allocator: std.mem.Allocator,
) ![]const StructuralEvent {
    var result: std.ArrayList(StructuralEvent) = .empty;
    errdefer result.deinit(allocator);

    for (events_list) |event| {
        if (matchesFilter(event, query_filter)) {
            try result.append(allocator, event);
        }
    }

    return result.toOwnedSlice(allocator);
}

/// Tests whether a single event matches the query filter.
fn matchesFilter(event: StructuralEvent, query_filter: QueryFilter) bool {
    // 1. Type match
    switch (query_filter.type_selector) {
        .wildcard => {}, // passes all
        .named => |name| {
            if (!std.ascii.eqlIgnoreCase(event.type_name, name)) {
                return false;
            }
        },
    }

    // 2. Attribute conditions (AND semantics — all must pass)
    for (query_filter.conditions) |cond| {
        if (!matchesCondition(event, cond)) {
            return false;
        }
    }

    return true;
}

/// Tests whether a single event matches a single attribute condition.
/// Resolved_Value: what Field_Resolution yields for a field on an event — a
/// string (capture), an integer (count/extent field), a position (line/col/
/// start/end), a float (the `confidence` built-in), or absent.
pub const ResolvedValue = union(enum) {
    string: []const u8,
    integer: u32,
    position: usize,
    floating: f32,
    absent,
};

/// The single place that maps a condition field name to its value on an event.
/// Resolution order preserves today's precedence: integer fields, the
/// `confidence` built-in, `partial`, string captures, then the position
/// built-ins (a name present nowhere is absent). No per-language or
/// grammar-specific branching (Req 1).
pub fn resolveField(event: StructuralEvent, name: []const u8) ResolvedValue {
    return resolveSourced(event, name).value;
}
/// A resolved value plus how string conditions compare it. Only the event
/// type name folds case (Req 15.3); every other source compares exactly.
const Resolution = struct {
    value: ResolvedValue,
    ignore_case: bool = false,
};
fn resolveSourced(event: StructuralEvent, name: []const u8) Resolution {
    if (lookupInt(event.int_fields, name)) |v| return .{ .value = .{ .integer = v } };
    if (std.mem.eql(u8, name, "confidence")) return .{ .value = .{ .floating = event.confidence } };
    if (event.partial and std.mem.eql(u8, name, "partial")) return .{ .value = .{ .string = "true" } };
    if (lookupCapture(event.captures, name)) |s| return .{ .value = .{ .string = s } };
    if (event.partial and std.mem.eql(u8, name, "matched")) return .{ .value = .{ .integer = @intCast(event.matched) } };
    if (event.partial and std.mem.eql(u8, name, "total")) return .{ .value = .{ .integer = @intCast(event.total) } };
    if (event.unclosed and std.mem.eql(u8, name, "unclosed")) return .{ .value = .{ .string = "true" } };
    if (std.mem.eql(u8, name, "pattern")) return .{ .value = .{ .integer = event.pattern_index } };
    // Built-in names are reserved at grammar load, so no loaded capture shadows them.
    if (std.mem.eql(u8, name, "type")) return .{ .value = .{ .string = event.type_name }, .ignore_case = true };
    if (std.mem.eql(u8, name, "line")) return .{ .value = .{ .position = event.line } };
    if (std.mem.eql(u8, name, "col")) return .{ .value = .{ .position = event.col } };
    if (std.mem.eql(u8, name, "start")) return .{ .value = .{ .position = event.start } };
    if (std.mem.eql(u8, name, "end")) return .{ .value = .{ .position = event.end } };
    return .{ .value = .absent };
}

/// Tests whether a single event matches a single attribute condition.
/// Dispatch is by operator family over the resolved value: string operators
/// (eq/neq/contains/prefix/suffix) apply a text predicate; ordering operators
/// (gt/gte/lt/lte) and numeric eq/neq apply one numeric predicate.
pub fn matchesCondition(event: StructuralEvent, cond: AttributeCondition) bool {
    const resolution = resolveSourced(event, cond.field);
    const resolved = resolution.value;
    return switch (cond.op) {
        // String operators: compare the resolved STRING value.
        .eq, .neq, .contains, .prefix, .suffix => blk: {
            // Numeric eq/neq against an unquoted number keep the numeric path
            // (Req 3.3). A string capture is never equal to a number (Req 6.1).
            if ((cond.op == .eq or cond.op == .neq) and cond.value == .number) {
                if (resolved == .string) break :blk cond.op == .neq;
                break :blk numericCompare(resolved, cond.op, cond.value.number);
            }
            const needle = cond.value.string; // substring ops are always .string (parser-enforced)
            break :blk switch (resolved) {
                .string => |s| if (resolution.ignore_case)
                    stringPredicateIgnoreCase(cond.op, s, needle)
                else
                    stringPredicate(cond.op, s, needle),
                // absent / non-string: eq→false, neq→true, substring ops→false
                else => cond.op == .neq,
            };
        },
        // Ordering operators: compare the resolved NUMERIC value.
        .gt, .gte, .lt, .lte => numericCompare(resolved, cond.op, cond.value.number),
    };
}

fn stringPredicate(op: ComparisonOp, haystack: []const u8, needle: []const u8) bool {
    return switch (op) {
        .eq => std.mem.eql(u8, haystack, needle),
        .neq => !std.mem.eql(u8, haystack, needle),
        .contains => std.mem.indexOf(u8, haystack, needle) != null,
        .prefix => std.mem.startsWith(u8, haystack, needle),
        .suffix => std.mem.endsWith(u8, haystack, needle),
        else => unreachable,
    };
}

/// The `type` field compares like the type selector: ASCII case-insensitive.
/// The only field with this rule (Req 15.3).
fn stringPredicateIgnoreCase(op: ComparisonOp, haystack: []const u8, needle: []const u8) bool {
    return switch (op) {
        .eq => std.ascii.eqlIgnoreCase(haystack, needle),
        .neq => !std.ascii.eqlIgnoreCase(haystack, needle),
        .contains => std.ascii.indexOfIgnoreCase(haystack, needle) != null,
        .prefix => std.ascii.startsWithIgnoreCase(haystack, needle),
        .suffix => std.ascii.endsWithIgnoreCase(haystack, needle),
        else => unreachable,
    };
}

/// One numeric comparison for every ordering operator and numeric eq/neq.
/// Integer and position fields compare exactly through i64 when the numeral
/// had an exact integer form; every other source uses the f32 path.
fn numericCompare(resolved: ResolvedValue, op: ComparisonOp, n: NumberValue) bool {
    const exact_cmp: ?std.math.Order = blk: {
        const exact = n.exact orelse break :blk null;
        const lhs: i64 = switch (resolved) {
            .integer => |v| @intCast(v),
            .position => |v| @intCast(v), // LASP offsets fit in i64
            else => break :blk null,
        };
        break :blk std.math.order(lhs, exact);
    };
    const order: std.math.Order = exact_cmp orelse blk: {
        const lhs: f32 = switch (resolved) {
            .integer => |v| @floatFromInt(v),
            .position => |v| @floatFromInt(v),
            .floating => |f| f,
            .string => |s| std.fmt.parseFloat(f32, s) catch return isAbsentResult(op),
            .absent => return isAbsentResult(op),
        };
        break :blk std.math.order(lhs, n.float);
    };
    return switch (op) {
        .gt => order == .gt,
        .gte => order != .lt,
        .lt => order == .lt,
        .lte => order != .gt,
        .eq => order == .eq,
        .neq => order != .eq,
        else => unreachable,
    };
}

/// An absent or non-numeric value satisfies only `!=`; every other numeric
/// operator excludes the event.
fn isAbsentResult(op: ComparisonOp) bool {
    return op == .neq;
}

/// Looks up a field name in the integer-field slice.
pub fn lookupInt(int_fields: []const IntegerField, field: []const u8) ?u32 {
    for (int_fields) |f| {
        if (std.mem.eql(u8, f.field_name, field)) {
            return f.value;
        }
    }
    return null;
}

/// Looks up a field name in the captures slice.
pub fn lookupCapture(captures: []const CaptureEntry, field: []const u8) ?[]const u8 {
    for (captures) |cap| {
        if (std.mem.eql(u8, cap.field_name, field)) {
            return cap.value;
        }
    }
    return null;
}
