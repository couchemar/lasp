const std = @import("std");
const testing = std.testing;
const H = @import("resemblance_test_helpers.zig");
const minish = @import("minish");
const parseGrammar = @import("../grammar/loader_test_helpers.zig").parseGrammar;
const resemblance = @import("resemblance.zig");
const token_vocab = @import("../grammar/token_vocab.zig");

const Resemblance_Floor = resemblance.Resemblance_Floor;
const ccOf = H.ccOf;
const gen = minish.gen;
const membership = resemblance.membership;
const resembledKind = resemblance.resembledKind;

fn vocabOf(a: std.mem.Allocator, tokens_toml: []const u8) !token_vocab.Vocabulary {
    const src = try std.fmt.allocPrint(a, "[language]\nname = \"t\"\n[[patterns]]\ntype = \"t\"\nsequence = [\"$x:IDENTIFIER\"]\n[tokens]\n{s}\n", .{tokens_toml});
    const g = try parseGrammar(src, a);
    return g.tokens;
}

test "membership: no membership is 0.0" {
    const start = try ccOf("ab");
    const cont = try ccOf("ab");
    try testing.expectApproxEqRel(@as(f32, 0.0), membership("xyz", start, cont), 0.0001);
    try testing.expectApproxEqRel(@as(f32, 0.0), membership("", start, cont), 0.0001);
}

test "membership: single-char token uses start test only" {
    const start = try ccOf("ab");
    const cont = try ccOf("z");
    try testing.expectApproxEqRel(@as(f32, 1.0), membership("a", start, cont), 0.0001);
    try testing.expectApproxEqRel(@as(f32, 0.0), membership("z", start, cont), 0.0001);
}

test "membership: monotonic in continue fraction" {
    const start = try ccOf("a");
    const cont = try ccOf("bc");
    // "ab" → 0.5×1 + 0.5×1 = 1.0; "abc" → 0.5×1 + 0.5×(1/2) = 0.75.
    const hi = membership("ab", start, cont);
    const lo = membership("abc", start, cont);
    try testing.expect(hi >= lo);
    // First-char membership gates: "xbc" (start fails) scores below "abc".
    const start_fail = membership("xbc", start, cont);
    try testing.expect(lo >= start_fail);
}

test "resembledKind: argmax over char-class kinds with tie-break by order" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const vocab = try vocabOf(a, "words = { match = [{ one_of = \"ab\" }, { zero_or_more = \"ab\" }] }\nnums = { match = [{ one_of = \"0\" }, { zero_or_more = \"01\" }] }\nquoted = { match = [{ text = \"'\" }, { until = \"'\" }] }");
    // "0a1" scores highest against nums (first '0' in start, 1/2 continue).
    const hit = resembledKind("0a1", &vocab).?;
    try testing.expectEqual(@as(usize, 1), hit.kind_index);
    try testing.expectApproxEqRel(@as(f32, 0.5 + 0.5 * 0.5), hit.score, 0.0001);

    // Tie between two identical axes → earlier kind wins.
    const tie_vocab = try vocabOf(a, "a = { match = [{ one_of = \"x\" }, { zero_or_more = \"x\" }] }\nb = { match = [{ one_of = \"x\" }, { zero_or_more = \"x\" }] }");
    const tie = resembledKind("xx", &tie_vocab).?;
    try testing.expectEqual(@as(usize, 0), tie.kind_index);
}

test "resembledKind: floor rejection and empty vocabulary" {
    // Floor is 0.5; "xab" has no start membership and only 1/2 continue → 0.25.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const vocab = try vocabOf(a, "w = { match = [{ one_of = \"a\" }, { zero_or_more = \"a\" }] }");
    try testing.expect(resembledKind("xab", &vocab) == null);

    // Vocabulary with no char-class kinds → no resemblance.
    const no_cc = try vocabOf(a, "q = { match = [{ text = \"'\" }, { until = \"'\" }] }\nl = { choice = [{ text = \"->\" }] }");
    try testing.expect(resembledKind("anything", &no_cc) == null);
}

// --- Property Tests ---

// Feature: grammar-projected-resemblance, Property 1: Grammar-projected basis
test "property: vector has one axis per char-class kind only" {
    const alpha_gen = gen.string(.{ .min_len = 1, .max_len = 8, .charset = .alpha });
    try minish.check(testing.allocator, alpha_gen, struct {
        fn prop(token: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const vocab = try vocabOf(arena.allocator(), "word = { match = [{ one_of = \"ab\" }, { zero_or_more = \"ab\" }] }\nq = { match = [{ text = \"'\" }, { until = \"'\" }] }\nl = { choice = [{ text = \"->\" }] }\ncc2 = { match = [{ one_of = \"xy\" }, { zero_or_more = \"xy\" }] }");
            const hit = resembledKind(token, &vocab);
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
            const start = try ccOf("ab");
            const cont = try ccOf("ab01");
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
            const start = try ccOf("ab");
            const cont = try ccOf("ab");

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
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const vocab = try vocabOf(arena.allocator(), "a = { match = [{ one_of = \"abc\" }, { zero_or_more = \"abc\" }] }\nb = { match = [{ one_of = \"abc\" }, { zero_or_more = \"abc\" }] }");
            const hit = resembledKind(token, &vocab);
            if (hit) |h| {
                // Both axes are identical → tie must resolve to the earlier kind.
                try testing.expectEqual(@as(usize, 0), h.kind_index);
                try testing.expect(h.score >= Resemblance_Floor);
            } else {
                // Below floor means the argmax is below floor.
                const s = membership(token, try ccOf("abc"), try ccOf("abc"));
                try testing.expect(s < Resemblance_Floor);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

test "resembledKind: inherited Preset kinds take no part" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const word_toml = "word = { match = [{ one_of = \"a-z\" }, { zero_or_more = \"a-z\" }] }";
    const plain = try vocabOf(a, word_toml);
    const extended = try vocabOf(a, "extends = \"c_family\"\n" ++ word_toml);
    const h_plain = resembledKind("ab1", &plain).?;
    const h_ext = resembledKind("ab1", &extended).?;
    try testing.expectApproxEqRel(h_plain.score, h_ext.score, 0.0001);
    try testing.expectEqual(h_plain.kind_index, h_ext.kind_index);
    const inherited_only = try vocabOf(a, "extends = \"c_family\"");
    try testing.expect(resembledKind("abc123", &inherited_only) == null);
    const frag_override = try vocabOf(a, "extends = \"c_family\"\n\n[tokens.fragments]\nident_rest = { zero_or_more = \"a-z0-9_\" }");
    try testing.expect(resembledKind("abc123", &frag_override) == null);
}

test "resembledKind: a fragment-reference kind scores like its inlined spelling" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const inlined = try vocabOf(a, "w = { match = [{ one_of = \"ab\" }, { zero_or_more = \"ab01\" }] }");
    const via_frag = try vocabOf(a, "w = { fragment = \"run\" }\n\n[tokens.fragments]\nrun = [{ one_of = \"ab\" }, { zero_or_more = \"ab01\" }]");
    const h1 = resembledKind("ab1", &inlined).?;
    const h2 = resembledKind("ab1", &via_frag).?;
    try testing.expectEqual(h1.kind_index, h2.kind_index);
    try testing.expectApproxEqRel(h1.score, h2.score, 0.0001);
}

test "membership: the same letters score the same in ASCII and in Greek" {
    const latin = membership("ad", try H.setOfSpec("a-c"), try H.setOfSpec("a-c"));
    const greek = membership("\xce\xb1\xce\xb4", try H.setOfSpec("\xce\xb1-\xce\xb3"), try H.setOfSpec("\xce\xb1-\xce\xb3"));
    try testing.expectApproxEqRel(@as(f32, 0.5), latin, 0.0001);
    try testing.expectApproxEqRel(latin, greek, 0.0001);
    const all_in = membership("\xce\xb1\xce\xb2\xce\xb3", try H.setOfSpec("\xce\xb1-\xce\xb3"), try H.setOfSpec("\xce\xb1-\xce\xb3"));
    try testing.expectApproxEqRel(@as(f32, 1.0), all_in, 0.0001);
}

test "membership: an ill-formed sequence is one non-member character" {
    const set = try H.setOfSpec("a");
    // `a` then the maximal ill-formed subsequence `e2 84`: one character, not a member.
    try testing.expectApproxEqRel(@as(f32, 0.5), membership("a\xe2\x84", set, set), 0.0001);
    // A single ill-formed character is a start-set miss.
    try testing.expectApproxEqRel(@as(f32, 0.0), membership("\xe2\x84", set, set), 0.0001);
}
