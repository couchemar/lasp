//! Test-side grammar loading: `parseGrammar` wraps `loader.parseGrammarDiag`
//! and discards the `Diagnostic`. Production callers keep `parseGrammarDiag`.
const loader = @import("loader.zig");
const preset_comments = @import("preset_comments_test_helpers.zig");
const scoring = @import("scoring.zig");
const std = @import("std");
const testing = std.testing;
const grammar_model = @import("grammar_model.zig");
const token_vocab = @import("token_vocab.zig");
const toml_access = @import("toml_access.zig");
const types = @import("types.zig");

const Grammar = grammar_model.Grammar;
const GrammarError = types.GrammarError;

/// Parses a TOML grammar from bytes into a Grammar struct; all allocations use
/// `allocator`, and the `Diagnostic` of a `WrongValueType` error is dropped.
pub fn parseGrammar(source: []const u8, allocator: std.mem.Allocator) GrammarError!Grammar {
    var diag: toml_access.Diagnostic = .{};
    const g = try loader.parseGrammarDiag(source, allocator, &diag);
    // Mirror the production post-load step (grammar_set.loadGrammarFile).
    scoring.applyDerivedFloors(g.patterns, g.weights);
    return g;
}

// Shared assertions and fixtures for the split loader tests.
pub const char_pat = "[[patterns]]\ntype = \"t\"\nsequence = [\"$n:IDENTIFIER\"]\n";
pub const plain_pat = "[[patterns]]\ntype = \"t\"\nsequence = [\"(\"]\n";
pub const kinds_head = "[comments]\nline = [\"//\"]\n\n[comments.kinds]\ndoc = [\"///\"]\nmodule_doc = [\"//!\"]\n\n";
pub const doc_pat = "[[patterns]]\ntype = \"fn\"\nsequence = [\"fn\", \"$name:IDENTIFIER\"]\n";

pub fn matcherTag(m: grammar_model.ComposableMatcher) u8 {
    const kind_tag: u8 = switch (m.kind) {
        .any => 0,
        .one => |k| switch (k) {
            .keyword => 1,
            .operator, .symbol, .delimiter => 2,
            .identifier => 3,
            .number => 4,
            .string => 5,
            else => 6,
        },
        .punctuation => 2,
        .id => 7,
        .comment_kind => 8,
    };
    const text_tag: u8 = switch (m.text) {
        .any => 0,
        .exact => 1,
    };
    return kind_tag * 4 + text_tag;
}

/// The Preset's vocabulary: the one that decides which quoted literals are punctuation.
pub fn presetVocab(a: std.mem.Allocator) !token_vocab.Vocabulary {
    var diag: toml_access.Diagnostic = .{};
    return preset_comments.presetVocabulary(a, &diag);
}

pub fn expectGrammarError(source: []const u8, expected: anyerror) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectError(expected, parseGrammar(source, arena.allocator()));
}

pub fn expectLoadErrorWith(expected: GrammarError, head: []const u8, pattern: []const u8, tail: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const source = try std.fmt.allocPrint(arena.allocator(), "{s}{s}{s}", .{ head, pattern, tail });
    try testing.expectError(expected, parseGrammar(source, arena.allocator()));
}
