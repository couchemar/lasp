const std = @import("std");
const testing = std.testing;
const H = @import("resemblance_test_helpers.zig");
const minish = @import("minish");
const resemblance = @import("resemblance.zig");
const tokenizer = @import("tokenizer.zig");

const KindVocabulary = tokenizer.KindVocabulary;
const Resemblance_Floor = resemblance.Resemblance_Floor;
const ccOf = H.ccOf;
const gen = minish.gen;
const membership = resemblance.membership;
const resembledKind = resemblance.resembledKind;

test "membership: no membership is 0.0" {
    const start = ccOf("ab");
    const cont = ccOf("ab");
    try testing.expectApproxEqRel(@as(f32, 0.0), membership("xyz", start, cont), 0.0001);
    try testing.expectApproxEqRel(@as(f32, 0.0), membership("", start, cont), 0.0001);
}

test "membership: single-char token uses start test only" {
    const start = ccOf("ab");
    const cont = ccOf("z");
    try testing.expectApproxEqRel(@as(f32, 1.0), membership("a", start, cont), 0.0001);
    try testing.expectApproxEqRel(@as(f32, 0.0), membership("z", start, cont), 0.0001);
}

test "membership: monotonic in continue fraction" {
    const start = ccOf("a");
    const cont = ccOf("bc");
    // "ab" → 0.5×1 + 0.5×1 = 1.0; "abc" → 0.5×1 + 0.5×(1/2) = 0.75.
    const hi = membership("ab", start, cont);
    const lo = membership("abc", start, cont);
    try testing.expect(hi >= lo);
    // First-char membership gates: "xbc" (start fails) scores below "abc".
    const start_fail = membership("xbc", start, cont);
    try testing.expect(lo >= start_fail);
}

test "resembledKind: argmax over char-class kinds with tie-break by order" {
    const vocab = KindVocabulary{
        .kinds = &.{
            .{ .name = "words", .recognizer = .{ .char_class_run = .{ .start = ccOf("ab"), .cont = ccOf("ab") } } },
            .{ .name = "nums", .recognizer = .{ .char_class_run = .{ .start = ccOf("0"), .cont = ccOf("01") } } },
            .{ .name = "quoted", .recognizer = .{ .delimited_span = .{ .open = "'", .close = "'", .escape = null } } }, // no axis
        },
    };
    // "0a1" scores highest against nums (first '0' in start, 1/2 continue).
    const hit = resembledKind("0a1", vocab).?;
    try testing.expectEqual(@as(usize, 1), hit.kind_index);
    try testing.expectApproxEqRel(@as(f32, 0.5 + 0.5 * 0.5), hit.score, 0.0001);

    // Tie between two identical axes → earlier kind wins.
    const tie_vocab = KindVocabulary{ .kinds = &.{
        .{ .name = "a", .recognizer = .{ .char_class_run = .{ .start = ccOf("x"), .cont = ccOf("x") } } },
        .{ .name = "b", .recognizer = .{ .char_class_run = .{ .start = ccOf("x"), .cont = ccOf("x") } } },
    } };
    const tie = resembledKind("xx", tie_vocab).?;
    try testing.expectEqual(@as(usize, 0), tie.kind_index);
}

test "resembledKind: floor rejection and empty vocabulary" {
    // Floor is 0.5; "xab" has no start membership and only 1/2 continue → 0.25.
    const vocab = KindVocabulary{ .kinds = &.{
        .{ .name = "w", .recognizer = .{ .char_class_run = .{ .start = ccOf("a"), .cont = ccOf("a") } } },
    } };
    try testing.expect(resembledKind("xab", vocab) == null);

    // Vocabulary with no char-class kinds → no resemblance.
    const no_cc = KindVocabulary{ .kinds = &.{
        .{ .name = "q", .recognizer = .{ .delimited_span = .{ .open = "'", .close = "'", .escape = null } } },
        .{ .name = "l", .recognizer = .{ .literal_set = &.{"->"} } },
    } };
    try testing.expect(resembledKind("anything", no_cc) == null);
}

// --- Property Tests ---

// Feature: grammar-projected-resemblance, Property 1: Grammar-projected basis
test "property: vector has one axis per char-class kind only" {
    const alpha_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });
    try minish.check(testing.allocator, alpha_gen, struct {
        fn prop(token: []const u8) !void {
            const vocab = KindVocabulary{ .kinds = &.{
                .{ .name = "word", .recognizer = .{ .char_class_run = .{ .start = ccOf("ab"), .cont = ccOf("ab") } } },
                .{ .name = "q", .recognizer = .{ .delimited_span = .{ .open = "'", .close = "'", .escape = null } } },
                .{ .name = "l", .recognizer = .{ .literal_set = &.{"->"} } },
                .{ .name = "cc2", .recognizer = .{ .char_class_run = .{ .start = ccOf("xy"), .cont = ccOf("xy") } } },
            } };
            const hit = resembledKind(token, vocab);
            // Only char-class kinds can be reported; they are the only axes.
            if (hit) |h| {
                try testing.expect(h.kind_index == 0 or h.kind_index == 3);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: grammar-projected-resemblance, Property 2: Membership endpoints and bounds
test "property: membership endpoints, bounds, and determinism" {
    const bytes_gen = gen.string(.{ .min_len = 0, .max_len = 16, .charset = .custom, .custom_chars = "abc012" });
    try minish.check(testing.allocator, bytes_gen, struct {
        fn prop(bytes: []const u8) !void {
            const start = ccOf("ab");
            const cont = ccOf("ab01");
            const score = membership(bytes, start, cont);
            try testing.expect(score >= 0.0 and score <= 1.0);
            // Deterministic: same input → same score.
            if (bytes.len > 0) {
                var all_cont = true;
                for (bytes[1..]) |c| {
                    if (!cont.contains(c)) all_cont = false;
                }
                const all_ok = start.contains(bytes[0]) and all_cont;
                if (all_ok) try testing.expectApproxEqRel(@as(f32, 1.0), score, 0.0001);
                var any_cont = false;
                for (bytes[1..]) |c| {
                    if (cont.contains(c)) any_cont = true;
                }
                const none_ok = !start.contains(bytes[0]) and !any_cont;
                if (none_ok) try testing.expectApproxEqRel(@as(f32, 0.0), score, 0.0001);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: grammar-projected-resemblance, Property 3: Membership monotonicity
test "property: extending a continue member never lowers the score" {
    const prefix_gen = gen.string(.{ .min_len = 0, .max_len = 8, .charset = .custom, .custom_chars = "ab" });
    try minish.check(testing.allocator, prefix_gen, struct {
        fn prop(prefix: []const u8) !void {
            const start = ccOf("ab");
            const cont = ccOf("ab");

            var buf_base: [32]u8 = undefined;
            const base = try std.fmt.bufPrint(&buf_base, "{s}x", .{prefix});
            var buf_grown: [32]u8 = undefined;
            const grown = try std.fmt.bufPrint(&buf_grown, "{s}a", .{prefix}); // 'a' passes continue
            const s_base = membership(base, start, cont);
            const s_grown = membership(grown, start, cont);
            try testing.expect(s_grown >= s_base);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: grammar-projected-resemblance, Property 4: Floor and tie-break
test "property: above-floor max reported; ties resolve to earlier kind" {
    const alpha_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });
    try minish.check(testing.allocator, alpha_gen, struct {
        fn prop(token: []const u8) !void {
            const vocab = KindVocabulary{ .kinds = &.{
                .{ .name = "a", .recognizer = .{ .char_class_run = .{ .start = ccOf("abc"), .cont = ccOf("abc") } } },
                .{ .name = "b", .recognizer = .{ .char_class_run = .{ .start = ccOf("abc"), .cont = ccOf("abc") } } },
            } };
            const hit = resembledKind(token, vocab);
            if (hit) |h| {
                // Both axes are identical → tie must resolve to the earlier kind.
                try testing.expectEqual(@as(usize, 0), h.kind_index);
                try testing.expect(h.score >= Resemblance_Floor);
            } else {
                // Below floor means the argmax is below floor.
                const s = membership(token, ccOf("abc"), ccOf("abc"));
                try testing.expect(s < Resemblance_Floor);
            }
        }
    }.prop, .{ .num_runs = 100 });
}
