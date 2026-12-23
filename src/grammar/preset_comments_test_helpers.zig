//! Test helper: the comment syntax of the Preset, read through the loader so
//! no test keeps its own copy of the Preset values. Tests that mean "no
//! comment syntax" use `CommentConfig.none` or state their own config.
const load_ctx = @import("load_ctx.zig");
const loader = @import("loader.zig");
const std = @import("std");
const token_vocab = @import("token_vocab.zig");
const toml_access = @import("toml_access.zig");
const types = @import("types.zig");

/// The Preset's `[comments]` as `loader.loadPreset` returns it. The strings
/// come from `std.heap.smp_allocator` and live for the process (a few bytes
/// per call, which a test run never frees).
pub fn presetComments() types.CommentConfig {
    var diag: toml_access.Diagnostic = .{};
    const preset = loader.loadPreset(load_ctx.LoadCtx.init(&diag, std.heap.smp_allocator), "c_family") catch |err|
        std.process.fatal("cannot load the Preset comments: {s}", .{@errorName(err)});
    return preset.comments;
}

/// The Preset's token vocabulary as `loader.loadPreset` returns it.
pub fn presetVocabulary(a: std.mem.Allocator, diag: *toml_access.Diagnostic) !token_vocab.Vocabulary {
    return (try loader.loadPreset(load_ctx.LoadCtx.init(diag, a), "c_family")).vocabulary;
}
