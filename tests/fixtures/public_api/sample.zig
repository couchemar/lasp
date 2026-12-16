//! Sample module for tools/public_api.sh.
const std = @import("std");

/// Factorial.
/// Recurses into itself.
pub fn fact(n: u32) u32 {
    if (n == 0) return 1;
    return n * fact(n - 1);
}

pub inline fn twice(x: u32) u32 {
    return fact(x) + helper(x);
}

pub fn undocumented() void {
    _ = std.mem.eql(u8, "a", "b");
    twice(1);
}

const Box = struct {
    /// Method in a struct.
    pub fn get(self: Box) void {
        _ = self;
        helper(1);
    }
};

const fake = "/// not a doc";
pub fn afterString() void {}

fn helper(x: u32) u32 {
    return fact(x);
}

test "ignored" {
    pub_in_test();
}
