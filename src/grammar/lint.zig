const grammar_model = @import("grammar_model.zig");
const std = @import("std");
const token_parts = @import("token_parts.zig");
const token_vocab = @import("token_vocab.zig");
const types = @import("types.zig");

pub const Finding = struct {
    word: []const u8,
    pattern_index: usize,
    element_index: usize,
    uses: usize,
};

/// Returns undeclared keyword-literal findings, ordered by first use.
pub fn undeclaredKeywords(allocator: std.mem.Allocator, grammar: *const grammar_model.Grammar) ![]Finding {
    var findings: std.ArrayList(Finding) = .empty;
    errdefer findings.deinit(allocator);

    for (grammar.patterns, 0..) |pat, pi| {
        elements: for (pat.sequence, 0..) |el, ei| {
            if (!grammar_model.relaxable(el.matcher.kind, el.matcher.text)) continue :elements;
            const word = el.matcher.text.exact;
            if (token_parts.isOneOf(grammar.keyword_table, word)) continue :elements;
            if (!try isIdentifierShaped(allocator, &grammar.tokens, word)) continue :elements;

            var found = false;
            for (findings.items) |*f| {
                if (std.mem.eql(u8, f.word, word)) {
                    f.uses += 1;
                    found = true;
                    break;
                }
            }
            if (!found) {
                try findings.append(allocator, .{
                    .word = word,
                    .pattern_index = pi,
                    .element_index = ei,
                    .uses = 1,
                });
            }
        }
    }

    return findings.toOwnedSlice(allocator);
}

/// True when the grammar's own vocabulary tokenizes `word` as exactly one
/// identifier token spanning all of it: the only text the engine can match
/// relaxed against an identifier token.
fn isIdentifierShaped(allocator: std.mem.Allocator, vocab: *const token_vocab.Vocabulary, word: []const u8) !bool {
    const toks = try token_vocab.tokenize(word, vocab, null, types.CommentConfig.none, allocator, null);
    defer allocator.free(toks);
    return toks.len == 1 and toks[0].kind == .identifier and toks[0].start == 0 and toks[0].end == word.len;
}
