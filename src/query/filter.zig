const std = @import("std");
const types = @import("types.zig");

// --- Data Types ---

pub const ComparisonOp = types.ComparisonOp;
pub const AttributeValue = types.AttributeValue;
pub const NumberValue = types.NumberValue;
pub const AttributeCondition = types.AttributeCondition;
pub const TypeSelector = types.TypeSelector;
pub const QueryFilter = types.QueryFilter;

// --- Format Function ---

/// Formats a QueryFilter back into a valid selector string.
/// Allocates the result string using the provided allocator.
pub fn format(filter: QueryFilter, allocator: std.mem.Allocator) ![]const u8 {
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);

    // Write type selector
    switch (filter.type_selector) {
        .wildcard => try buf.appendSlice(allocator, "*"),
        .named => |name| try buf.appendSlice(allocator, name),
    }

    // Write attribute conditions
    for (filter.conditions) |cond| {
        try buf.append(allocator, '[');
        try buf.appendSlice(allocator, cond.field);

        // Write operator
        switch (cond.op) {
            .eq => try buf.append(allocator, '='),
            .neq => try buf.appendSlice(allocator, "!="),
            .gt => try buf.append(allocator, '>'),
            .gte => try buf.appendSlice(allocator, ">="),
            .lt => try buf.append(allocator, '<'),
            .lte => try buf.appendSlice(allocator, "<="),
            .contains => try buf.appendSlice(allocator, "~="),
            .prefix => try buf.appendSlice(allocator, "^="),
            .suffix => try buf.appendSlice(allocator, "$="),
        }

        // Write value
        switch (cond.value) {
            .string => |s| {
                try buf.append(allocator, '"');
                try buf.appendSlice(allocator, s);
                try buf.append(allocator, '"');
            },
            .number => |n| {
                var num_buf: [32]u8 = undefined;
                // Render the exact integer when present so a round trip keeps
                // exactness; non-integers keep the two-decimal form.
                const num_str = if (n.exact) |e|
                    try std.fmt.bufPrint(&num_buf, "{d}", .{e})
                else
                    try std.fmt.bufPrint(&num_buf, "{d:.2}", .{n.float});
                try buf.appendSlice(allocator, num_str);
            },
        }

        try buf.append(allocator, ']');
    }

    return buf.toOwnedSlice(allocator);
}
