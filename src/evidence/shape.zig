const grammar_model = @import("../grammar/grammar_model.zig");
const token_vocab = @import("../grammar/token_vocab.zig");

/// Corpus-free class of how distinctive a compiled pattern's shape is (decision D4).
pub const ShapeCategory = enum { word, opseq, @"struct", sigil, generic };

/// Derives the category from the pattern's sequence elements and the grammar's
/// token vocabulary, checked in the order word, opseq, struct, sigil, generic.
/// This is the only place a Shape_Category is computed.
pub fn shapeCategory(pattern: grammar_model.Pattern, vocab: *const token_vocab.Vocabulary) ShapeCategory {
    const seq = pattern.sequence;
    for (seq) |el| {
        if (grammar_model.isLiteralWord(el)) return .word;
    }
    if (seq.len >= 2) {
        for (seq[0 .. seq.len - 1], seq[1..]) |a, b| {
            if (isLiteralPunct(a) and isLiteralPunct(b)) return .opseq;
        }
    }
    for (seq, 0..) |el, i| {
        if (!isStructKind(el, vocab)) continue;
        if (i > 0 and isLiteralPunct(seq[i - 1])) return .@"struct";
        if (i + 1 < seq.len and isLiteralPunct(seq[i + 1])) return .@"struct";
    }
    if (seq.len >= 2 and isLiteralPunct(seq[0]) and isIdentifierCapture(seq[1])) return .sigil;
    return .generic;
}

/// Fallback weight for a pattern the corpus never exercised: 0 for `generic`, 1 otherwise.
pub fn fallbackWeight(category: ShapeCategory) f32 {
    return switch (category) {
        .generic => 0.0,
        .word, .opseq, .@"struct", .sigil => 1.0,
    };
}

/// The name written to the Weights_Table `category` key.
pub fn categoryName(category: ShapeCategory) []const u8 {
    return @tagName(category);
}

fn isLiteralPunct(el: grammar_model.SequenceElement) bool {
    const exact = switch (el.matcher.text) {
        .exact => true,
        .any => false,
    };
    return exact and el.matcher.kind == .punctuation;
}

fn isIdentifierCapture(el: grammar_model.SequenceElement) bool {
    if (el.matcher.capture == null) return false;
    return switch (el.matcher.kind) {
        .one => |k| k == .identifier,
        else => false,
    };
}

/// A built-in string or number kind, or a vocabulary kind recognized as a delimited span.
fn isStructKind(el: grammar_model.SequenceElement, vocab: *const token_vocab.Vocabulary) bool {
    return switch (el.matcher.kind) {
        .one => |k| k == .string or k == .number,
        .id => |id| spanKind(id, vocab),
        .any, .punctuation, .comment_kind => false,
    };
}

fn spanKind(id: usize, vocab: *const token_vocab.Vocabulary) bool {
    if (vocab.kinds.len > id) return vocab.kinds[id].class == .string;
    return false;
}
