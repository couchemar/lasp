const std = @import("std");
const testing = std.testing;

const presets = @import("presets.zig");

test "presets: find by name and the available list" {
    const entry = presets.find("c_family") orelse return error.PresetNotFound;
    try testing.expectEqualStrings("c_family", entry.name);
    try testing.expect(entry.text.len > 0);
    try testing.expect(presets.find("nope") == null);
    try testing.expectEqualStrings("c_family", presets.available);
}
