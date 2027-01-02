//! Frozen reference copies of the spec comparisons that `grammar-model-core`
//! replaces with `types.deepEql`. Test-only: never imported by production code.
//!
//! Each function is a copy of the implementation it replaces, with the spec
//! methods written as free functions and their own copy of the old deep-compare,
//! so this file does not depend on the code it replaces.
const std = @import("std");

const grammar_model = @import("../grammar/grammar_model.zig");
const types = @import("../grammar/types.zig");

/// Copy of `src/regions/types.zig` `sameOptionalText`.
pub fn sameOptionalText(a: ?[]const u8, b: ?[]const u8) bool {
    if (a == null or b == null) return a == null and b == null;
    return std.mem.eql(u8, a.?, b.?);
}

/// Copy of `src/grammar/types.zig` `BracketPair.eql`: texts only, the name is a label.
pub fn bracketPairEql(a: types.BracketPair, b: types.BracketPair) bool {
    return std.mem.eql(u8, a.open, b.open) and std.mem.eql(u8, a.close, b.close);
}

/// The old deep-compare over a slice of `BracketPair`: element by element, each
/// element through its declared `eql`.
pub fn bracketPairSliceEql(a: []const types.BracketPair, b: []const types.BracketPair) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (!bracketPairEql(x, y)) return false;
    }
    return true;
}

/// Copy of `src/grammar/grammar_model.zig` `CountSpec.sameSpec`, with the old deep-compare written out.
pub fn countSpecSameSpec(a: grammar_model.CountSpec, b: grammar_model.CountSpec) bool {
    return std.mem.eql(u8, a.field, b.field) and
        std.mem.eql(u8, a.open, b.open) and
        std.mem.eql(u8, a.close, b.close) and
        std.mem.eql(u8, a.separator, b.separator) and
        bracketPairSliceEql(a.nest, b.nest);
}

/// Copy of `src/grammar/grammar_model.zig` `ExtentSpec.sameSpec`, with the old deep-compare written out.
pub fn extentSpecSameSpec(a: grammar_model.ExtentSpec, b: grammar_model.ExtentSpec) bool {
    if (!std.mem.eql(u8, a.field, b.field)) return false;
    return switch (a.mode) {
        .balanced => |x| switch (b.mode) {
            .balanced => |y| std.mem.eql(u8, x.open, y.open) and std.mem.eql(u8, x.close, y.close) and
                bracketPairSliceEql(x.nest, y.nest),
            .terminator => false,
        },
        .terminator => |x| switch (b.mode) {
            .terminator => |y| std.mem.eql(u8, x.terminator, y.terminator) and
                sameOptionalText(x.capture, y.capture) and x.at_column == y.at_column,
            .balanced => false,
        },
    };
}

/// Copy of `src/cli/regions_cmd.zig` `sameKind`.
pub fn sameKind(a: grammar_model.KindRef, b: grammar_model.KindRef) bool {
    return switch (a) {
        .any => b == .any,
        .one => |x| switch (b) {
            .one => |y| x == y,
            else => false,
        },
        .punctuation => b == .punctuation,
        .id => |x| switch (b) {
            .id => |y| x == y,
            else => false,
        },
        .comment_kind => |x| switch (b) {
            .comment_kind => |y| x == y,
            else => false,
        },
    };
}

/// Copy of `src/cli/regions_cmd.zig` `sameText`.
pub fn sameText(a: grammar_model.TextConstraint, b: grammar_model.TextConstraint) bool {
    return switch (a) {
        .any => b == .any,
        .exact => |x| switch (b) {
            .exact => |y| std.mem.eql(u8, x, y),
            else => false,
        },
    };
}

/// Copy of `src/cli/regions_cmd.zig` `sameCapture`.
pub fn sameCapture(a: ?grammar_model.Capture, b: ?grammar_model.Capture) bool {
    if (a == null or b == null) return a == null and b == null;
    const x = a.?;
    const y = b.?;
    return x.position == y.position and
        sameOptionalText(x.separator, y.separator) and
        sameOptionalText(x.suffix_set, y.suffix_set);
}

/// Copy of `src/cli/regions_cmd.zig` `samePattern`, the pattern-equivalence rule.
pub fn samePattern(a: grammar_model.Pattern, b: grammar_model.Pattern) bool {
    if (a.sequence.len != b.sequence.len) return false;
    for (a.sequence, b.sequence) |x, y| {
        if (!sameKind(x.matcher.kind, y.matcher.kind)) return false;
        if (!sameText(x.matcher.text, y.matcher.text)) return false;
        if (!sameCapture(x.matcher.capture, y.matcher.capture)) return false;
        if (x.is_optional != y.is_optional) return false;
    }
    if (a.count_specs.len != b.count_specs.len) return false;
    for (a.count_specs, b.count_specs) |x, y| {
        if (!countSpecSameSpec(x, y)) return false;
    }
    if ((a.extent == null) != (b.extent == null)) return false;
    if (a.extent) |x| {
        if (!extentSpecSameSpec(x, b.extent.?)) return false;
    }
    return true;
}
