const std = @import("std");
const types = @import("types.zig");
const QueryFilter = types.QueryFilter;

pub fn freeFilter(f: QueryFilter, allocator: std.mem.Allocator) void {
    switch (f.type_selector) {
        .named => |n| allocator.free(n),
        .wildcard => {},
    }
    for (f.conditions) |cond| {
        allocator.free(cond.field);
        switch (cond.value) {
            .string => |s| allocator.free(s),
            .number => {},
        }
    }
    allocator.free(f.conditions);
}
