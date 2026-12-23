//! The shipped Presets: one registry, found by name.
const std = @import("std");

/// One shipped Preset: its name and its embedded TOML text.
pub const Entry = struct {
    name: []const u8,
    text: []const u8,
};

/// Every shipped Preset; `extends` accepts exactly these names.
pub const registry = [_]Entry{
    .{ .name = "c_family", .text = @embedFile("presets/c_family.toml") },
};

/// The Preset a grammar inherits whole when a section is absent.
pub const default_name = registry[0].name;
/// The Preset named `name`, if shipped.
pub fn find(name: []const u8) ?Entry {
    for (registry) |entry| {
        if (std.mem.eql(u8, entry.name, name)) return entry;
    }
    return null;
}

/// The names for the "available: ..." part of the unknown-preset message.
pub const available: []const u8 = blk: {
    var names: []const u8 = "";
    for (registry, 0..) |entry, i| {
        if (i > 0) names = names ++ ", ";
        names = names ++ entry.name;
    }
    break :blk names;
};
