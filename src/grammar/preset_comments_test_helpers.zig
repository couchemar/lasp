//! Test helper: the comment syntax of the Preset, read through the loader so
//! no test keeps its own copy of the Preset values. Tests that mean "no
//! comment syntax" use `CommentConfig.none` or state their own config.
const loader = @import("loader.zig");
const std = @import("std");
const types = @import("types.zig");

/// The Preset's `[comments]` as `loader.presetComments` returns it. The
/// strings come from `std.heap.smp_allocator` and live for the process (a
/// few bytes per call, which a test run never frees).
pub fn presetComments() types.CommentConfig {
    return loader.presetComments(std.heap.smp_allocator) catch |err|
        std.process.fatal("cannot load the Preset comments: {s}", .{@errorName(err)});
}
