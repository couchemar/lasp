//! Test-only `std.json` shape primitives shared by the Alloy solution decoder
//! (`alloy_decode_test_helpers.zig`) and the Quint/ITF trace decoders
//! (`regions/itf_test_helpers.zig`, `regions/quint_decode_test_helpers.zig`).
//! Never imported by a production module. Each decoder keeps its own error
//! name and passes it in (`Invalid`), so a wrong shape stays `error.InvalidInstance` or
//! `error.InvalidTrace` at the call site.

const std = @import("std");

/// Prints the failure detail; the caller returns its own error.
pub fn report(comptime prefix: []const u8, comptime fmt: []const u8, args: anytype) void {
    std.debug.print(prefix ++ fmt ++ "\n", args);
}

/// The reporter of one decoder: `Invalid(error.InvalidTrace).invalid(fmt, args)`
/// prints `InvalidTrace: <detail>` and returns that error.
pub fn Invalid(comptime err: anytype) type {
    return struct {
        pub fn invalid(comptime fmt: []const u8, args: anytype) @TypeOf(err) {
            report(@errorName(err) ++ ": ", fmt, args);
            return err;
        }
    };
}
/// Sorts byte strings (file names, atom names) ascending.
pub fn sortBytes(items: [][]const u8) void {
    std.mem.sort([]const u8, items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
}
pub fn object(v: std.json.Value, what: []const u8, err: anyerror) !std.json.ObjectMap {
    switch (v) {
        .object => |o| return o,
        else => {
            std.debug.print("{s} is not an object\n", .{what});
            return err;
        },
    }
}

pub fn array(v: std.json.Value, what: []const u8, err: anyerror) ![]const std.json.Value {
    switch (v) {
        .array => |a| return a.items,
        else => {
            std.debug.print("{s} is not an array\n", .{what});
            return err;
        },
    }
}
