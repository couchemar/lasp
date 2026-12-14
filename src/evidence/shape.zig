const loader = @import("../grammar/loader.zig");
const tokenizer = @import("../parser/tokenizer.zig");

/// Corpus-free class of how distinctive a compiled pattern's shape is (decision D4).
pub const ShapeCategory = enum { word, opseq, @"struct", sigil, generic };

/// Derives the category from the pattern's sequence elements and the grammar's
/// token vocabulary, checked in the order word, opseq, struct, sigil, generic.
/// This is the only place a Shape_Category is computed.
pub fn shapeCategory(pattern: loader.Pattern, vocab: ?tokenizer.KindVocabulary) ShapeCategory {
    const seq = pattern.sequence;
    for (seq) |el| {
        if (loader.isLiteralWord(el)) return .word;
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

fn isLiteralPunct(el: loader.SequenceElement) bool {
    const exact = switch (el.matcher.text) {
        .exact => true,
        .any => false,
    };
    return exact and el.matcher.kind == .punctuation;
}

fn isIdentifierCapture(el: loader.SequenceElement) bool {
    if (el.matcher.capture == null) return false;
    return switch (el.matcher.kind) {
        .one => |k| k == .identifier,
        else => false,
    };
}

/// A built-in string or number kind, or a vocabulary kind recognized as a delimited span.
fn isStructKind(el: loader.SequenceElement, vocab: ?tokenizer.KindVocabulary) bool {
    return switch (el.matcher.kind) {
        .one => |k| k == .string or k == .number,
        .id => |id| spanKind(id, vocab),
        .any, .punctuation => false,
    };
}

fn spanKind(id: usize, vocab: ?tokenizer.KindVocabulary) bool {
    const v = vocab orelse return false;
    if (id >= v.kinds.len) return false;
    return switch (v.kinds[id].recognizer) {
        .delimited_span => true,
        .char_class_run, .number_run, .literal_set => false,
    };
}
