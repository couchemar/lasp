const set_helpers = @import("../grammar/token_parts_test_helpers.zig");
const std = @import("std");
const token_parts = @import("../grammar/token_parts.zig");

/// The code-point set whose members are the ASCII bytes of `spec`. The
/// ranges are never freed (a few bytes per call in a test process).
pub fn ccOf(spec: []const u8) error{OutOfMemory}!token_parts.CodePointSet {
    return set_helpers.ofBytes(std.heap.page_allocator, spec);
}

/// The code-point set of a char-set spec, written as in a grammar.
pub fn setOfSpec(spec: []const u8) !token_parts.CodePointSet {
    return token_parts.compileCharSet(std.heap.page_allocator, spec);
}
