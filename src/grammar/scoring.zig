const grammar_model = @import("grammar_model.zig");
const schema = @import("grammar_schema");
const std = @import("std");

/// Default confidence floor cap (Requirement 2.5 / D1). One named place (schema row).
pub const floor_cap: f32 = schema.confidence_floor_cap;

/// Weight of one pattern element at exact quality (0 for any/comment).
pub fn elementWeight(kind: grammar_model.KindRef, weights: grammar_model.EvidenceWeights) f32 {
    return switch (kind) {
        .any => 0.0,
        .one => |k| switch (k) {
            .keyword => weights.keyword,
            .identifier => weights.identifier,
            .string => weights.symbol,
            .operator, .symbol, .delimiter, .number => weights.symbol,
            else => 0.0,
        },
        .punctuation => weights.symbol,
        .id => weights.symbol,
        .comment_kind => 0.0,
    };
}

/// Max possible evidence score for a pattern sequence.
pub fn maxScore(sequence: []const grammar_model.SequenceElement, weights: grammar_model.EvidenceWeights) f32 {
    var total: f32 = 0.0;
    for (sequence) |elem| {
        total += elementWeight(elem.matcher.kind, weights);
    }
    return total;
}

/// Admissibility (partial rule): >= 2 required (non-optional) matched elements
/// and at least one literal word among the matched positions.
/// @quint_model tests/quint/floor.qnt
pub fn isAdmissible(sequence: []const grammar_model.SequenceElement, positions: []const usize) bool {
    return admits(requiredMatchCount(sequence, positions), hasLiteralWordMatch(sequence, positions));
}

/// The one admissibility rule over its two facts: the number of matched required
/// elements and whether a literal word is among the matched positions. The
/// engine computes the facts from matched positions, the floor derivation
/// accumulates them over prefixes; both decide here.
pub fn admits(required_matched: usize, has_literal_word: bool) bool {
    return required_matched >= 2 and has_literal_word;
}

/// Number of matched positions that refer to required (non-optional) elements.
pub fn requiredMatchCount(sequence: []const grammar_model.SequenceElement, positions: []const usize) usize {
    var n: usize = 0;
    for (positions) |pos| {
        if (pos < sequence.len and !sequence[pos].is_optional) n += 1;
    }
    return n;
}

/// True when one of `positions` refers to a literal-word element.
pub fn hasLiteralWordMatch(sequence: []const grammar_model.SequenceElement, positions: []const usize) bool {
    for (positions) |pos| {
        if (pos >= sequence.len) continue;
        if (grammar_model.isLiteralWord(sequence[pos])) return true;
    }
    return false;
}

/// True when every required (non-optional) element has a matched position.
pub fn allRequiredMatched(sequence: []const grammar_model.SequenceElement, positions: []const usize) bool {
    for (sequence, 0..) |el, i| {
        if (el.is_optional) continue;
        var found = false;
        for (positions) |p| {
            if (p == i) {
                found = true;
                break;
            }
        }
        if (!found) return false;
    }
    return true;
}

/// Confidence ratio from matched/max weight, capped to [0,1], times prior.
pub fn confidence(matched_weights: f32, max_score: f32, prior: f32) f32 {
    if (max_score <= 0.0) return 0.0;
    const raw = @max(@as(f32, 0.0), matched_weights);
    const evidence = @min(raw / max_score, 1.0);
    return std.math.clamp(evidence * prior, 0.0, 1.0);
}

/// Derived floor: min(cap, c_min * prior), or cap when no admissible prefix exists.
/// c_min is the cheapest admissible reachable exact prefix (required positions in
/// order, optionals skipped or included), before prior; it is 0 when the
/// pattern's max score is 0, since every confidence of such a pattern is 0.
/// @quint_model tests/quint/floor.qnt
pub fn derivedFloor(sequence: []const grammar_model.SequenceElement, weights: grammar_model.EvidenceWeights, prior: f32, cap: f32) f32 {
    const cmin = cheapestAdmissibleRatio(sequence, weights) orelse return cap;
    return @min(cap, cmin * prior);
}

/// Post-load step (one call site): compute and store derived floor per pattern.
pub fn applyDerivedFloors(patterns: []const grammar_model.Pattern, weights: grammar_model.EvidenceWeights) void {
    // Patterns are arena-allocated (mutable memory) but stored as []const in
    // Grammar to avoid const-churn in tests that construct Pattern literals.
    const mutable: []grammar_model.Pattern = @constCast(patterns);
    for (mutable) |*p| {
        p.derived_floor = derivedFloor(p.sequence, weights, p.prior, floor_cap);
    }
}

/// Confidence floor: explicit min_confidence wins; otherwise the pattern's derived
/// floor, or the cap when there is no pattern.
pub fn floorOf(explicit: ?f32, pattern: ?grammar_model.Pattern) f32 {
    return explicit orelse if (pattern) |p| p.derived_floor else floor_cap;
}

/// The engine's floor gate (`bufferCandidate`): a candidate is kept when its
/// confidence reaches the floor in force. Inclusive: a confidence exactly at
/// the floor passes.
/// @quint_model tests/quint/floor.qnt
pub fn meetsFloor(confidence_value: f32, explicit: ?f32, pattern: ?grammar_model.Pattern) bool {
    return confidence_value >= floorOf(explicit, pattern);
}

/// One pass over the sequence; for each prefix length the cheapest admissible
/// state skips every optional element, except that when no required literal word
/// is in the prefix it includes the cheapest optional literal word (weights are
/// non-negative, so one inclusion is the least that can make the prefix
/// admissible). The required count is fixed by the prefix length. Equal to the
/// minimum over every reachable prefix state; `scoring_test.zig` checks it
/// against the enumeration.
fn cheapestAdmissibleRatio(sequence: []const grammar_model.SequenceElement, weights: grammar_model.EvidenceWeights) ?f32 {
    const max = maxScore(sequence, weights);
    var required: usize = 0;
    var required_weight: f32 = 0.0;
    var required_literal = false;
    var cheapest_optional_literal: ?f32 = null;
    var best: ?f32 = null;
    // The empty prefix is never admissible (no required element), so the loop
    // considers the state after each element.
    for (sequence) |el| {
        const w = elementWeight(el.matcher.kind, weights);
        if (el.is_optional) {
            if (grammar_model.isLiteralWord(el)) {
                cheapest_optional_literal = if (cheapest_optional_literal) |c| @min(c, w) else w;
            }
        } else {
            required += 1;
            required_weight += w;
            if (grammar_model.isLiteralWord(el)) required_literal = true;
        }
        consider(required, required_weight, required_literal, cheapest_optional_literal, max, &best);
    }
    return best;
}

/// Ratio of the cheapest admissible state of one prefix, folded into `best`.
fn consider(required: usize, required_weight: f32, required_literal: bool, cheapest_optional_literal: ?f32, max: f32, best: *?f32) void {
    if (!admits(required, required_literal or cheapest_optional_literal != null)) return;
    const extra: f32 = if (required_literal) 0.0 else cheapest_optional_literal orelse return;
    // With max_score 0 every confidence is 0 (`confidence`), so the ratio is 0.
    const ratio = if (max <= 0.0) 0.0 else @min((required_weight + extra) / max, 1.0);
    if (best.*) |b| {
        if (ratio < b) best.* = ratio;
    } else {
        best.* = ratio;
    }
}
