//! Test-side grammar loading: `parseGrammar` wraps `loader.parseGrammarDiag`
//! and discards the `Diagnostic`. Production callers keep `parseGrammarDiag`.
const loader = @import("loader.zig");
const scoring = @import("scoring.zig");
const std = @import("std");

const Grammar = loader.Grammar;
const GrammarError = loader.GrammarError;

/// Parses a TOML grammar from bytes into a Grammar struct; all allocations use
/// `allocator`, and the `Diagnostic` of a `WrongValueType` error is dropped.
pub fn parseGrammar(source: []const u8, allocator: std.mem.Allocator) GrammarError!Grammar {
    var diag: loader.Diagnostic = .{};
    const g = try loader.parseGrammarDiag(source, allocator, &diag);
    // Mirror the production post-load step (grammar_set.loadGrammarFile).
    scoring.applyDerivedFloors(g.patterns, g.weights);
    return g;
}
