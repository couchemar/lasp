const token_parts = @import("../grammar/token_parts.zig");
const token_vocab = @import("../grammar/token_vocab.zig");
const CharClass = token_parts.CharClass;

// --- Grammar-Projected Resemblance ---
//
// Scores a token's partial membership against the grammar's own char-class
// kinds (relaxed recognition). Pure, allocation-free, deterministic.

/// Weight of the first-character (start set) membership test.
pub const W_START: f32 = 0.5;
/// Weight of the continue-set membership fraction.
pub const W_CONT: f32 = 0.5;
/// Minimum top Membership_Score below which no resemblance is reported.
pub const Resemblance_Floor: f32 = 0.5;

/// A token's best resembled char-class kind.
pub const ResemblanceHit = struct {
    kind_index: usize,
    score: f32,
};

/// Partial-membership score of `bytes` against a char-class kind.
///
/// - Empty token → 0.0.
/// - Single character → start-set membership only (1.0 or 0.0).
/// - Longer tokens → weighted blend: W_START × first-char membership +
///   W_CONT × (fraction of the remaining characters in the continue set).
/// - Full satisfaction (first in start, all rest in cont) → 1.0; no
///   membership → 0.0; monotonic in both components; always in [0, 1].
pub fn membership(bytes: []const u8, start: CharClass, cont: CharClass) f32 {
    if (bytes.len == 0) return 0.0;
    const first_ok: f32 = if (start.contains(bytes[0])) 1.0 else 0.0;
    if (bytes.len == 1) return first_ok;

    var in_cont: usize = 0;
    for (bytes[1..]) |c| {
        if (cont.contains(c)) in_cont += 1;
    }
    const cont_frac = @as(f32, @floatFromInt(in_cont)) / @as(f32, @floatFromInt(bytes.len - 1));
    return W_START * first_ok + W_CONT * cont_frac;
}

/// Computes the Resemblance_Vector over the vocabulary's declared
/// char-class kinds and returns the Resembled_Kind (argmax, tie-broken by
/// vocabulary order) when the top score clears the floor. Inherited Preset
/// kinds never take part, even when a fragment they use was
/// overridden; grammars without `[tokens]` therefore resemble nothing, as
/// before. Grammar with no declared char-class kinds → null.
pub fn resembledKind(bytes: []const u8, vocab: *const token_vocab.Vocabulary) ?ResemblanceHit {
    var best_index: usize = 0;
    var best_score: f32 = 0.0;
    var found = false;

    for (vocab.kinds, 0..) |def, idx| {
        if (def.origin == .inherited) continue;
        const run = token_parts.runShape(&def.node) orelse continue;
        const score = membership(bytes, run.start, run.cont);
        // consistent with recognizer priority (vocabulary order).
        if (!found or score > best_score) {
            best_index = idx;
            best_score = score;
            found = true;
        }
    }

    if (!found or best_score < Resemblance_Floor) return null;
    return .{ .kind_index = best_index, .score = best_score };
}
