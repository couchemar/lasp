const comment_run_index = @import("comment_run_index.zig");
const engine_candidates = @import("engine_candidates.zig");
const minish = @import("minish");
const presetHelper = @import("../grammar/preset_comments_test_helpers.zig");
const std = @import("std");
const ta = @import("../grammar/toml_access.zig");
const tokenizer = @import("tokenizer.zig");
const tv = @import("../grammar/token_vocab.zig");
const types = @import("../grammar/types.zig");
const testing = std.testing;
const gen = minish.gen;
const CommentKind = types.CommentKind;
const Token = tokenizer.Token;
const RunRange = comment_run_index.RunRange;

const doc_kind_prefixes: []const []const u8 = &.{ "///", "//>" };
const module_kind_prefixes: []const []const u8 = &.{"//!"};
const run_kinds = [_]CommentKind{
    .{ .name = "doc", .prefixes = doc_kind_prefixes },
    .{ .name = "module_doc", .prefixes = module_kind_prefixes },
};
const run_cfg = tokenizer.CommentConfig{
    .line_prefixes = &.{ "//", "////" },
    .kinds = &run_kinds,
    .block_open = "/*",
    .block_close = "*/",
};
const doc_id: usize = 1;
const module_id: usize = 2;

fn runTokens(a: std.mem.Allocator, source: []const u8) ![]const Token {
    var diag: ta.Diagnostic = .{};
    const preset = (try presetHelper.presetVocabulary(a, &diag));
    return tv.tokenize(source, &preset, null, run_cfg, a, null);
}

fn prefixesOf(kind_id: usize) []const []const u8 {
    return run_kinds[kind_id - 1].prefixes;
}

/// The comment text attached to a match whose first token is the first
/// content token of `line` (1-based), or null.
fn textAbove(source: []const u8, line: usize, kind_id: usize, join: []const u8) !?[]const u8 {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tokens = try runTokens(a, source);
    const key = comment_run_index.RunKey{ .kind_id = kind_id, .join = join };
    var idx = try comment_run_index.build(a, tokens, key);
    for (tokens, 0..) |t, i| {
        if (t.line != line or t.kind == .newline or t.kind == .indent) continue;
        const run = idx.lookupRun(i, t.line) orelse return null;
        const text = try idx.text(a, tokens, source, key, prefixesOf(kind_id), run, null);
        return try testing.allocator.dupe(u8, text);
    }
    return error.NoTokenOnLine;
}

fn expectRun(want: ?[]const u8, source: []const u8, line: usize) !void {
    try expectRunWith(want, source, line, doc_id, "\n");
}

fn expectRunWith(want: ?[]const u8, source: []const u8, line: usize, kind_id: usize, join: []const u8) !void {
    const got = try textAbove(source, line, kind_id, join);
    defer if (got) |g| testing.allocator.free(g);
    if (want) |w| {
        try testing.expect(got != null);
        try testing.expectEqualStrings(w, got.?);
    } else try testing.expect(got == null);
}

test "comment run index: runs and adjacency (Requirement 5)" {
    // Two consecutive lines join with a newline.
    try expectRun("a\nb", "/// a\n/// b\nfn x", 3);
    // A blank line ends the run; the line above the match decides.
    try expectRun("b", "/// a\n\n/// b\nfn x", 4);
    try expectRun(null, "/// a\n\nfn x", 3);
    // A plain comment between ends it.
    try expectRun("b", "/// a\n// p\n/// b\nfn x", 4);
    try expectRun(null, "/// a\n// p\nfn x", 3);
    // A trailing comment is not Standalone.
    try expectRun(null, "x /// t\nfn y", 2);
    try expectRun(null, "/// a\nx /// t\nfn y", 3);
    // A comment of another kind ends the run and never joins it.
    try expectRun("b", "/// a\n//! m\n/// b\nfn x", 4);
    try expectRun(null, "//! m\nfn x", 2);
    try expectRunWith("m", "/// a\n//! m\nfn x", 3, module_id, "\n");
    // `////` is a plain comment (longest prefix), so it ends a `///` run.
    try expectRun("b", "/// a\n//// f\n/// b\nfn x", 4);
    // CRLF: one trailing carriage return removed per line.
    try expectRun("a\nb", "/// a\r\n/// b\r\nfn x", 3);
    // `///` alone is an empty line; a run of one empty line is present and empty.
    try expectRun("\nb", "///\n/// b\nfn x", 3);
    try expectRun("", "///\nfn x", 2);
    // join.
    try expectRunWith("a b", "/// a\n/// b\nfn x", 3, doc_id, " ");
    // A run at EOF attaches to nothing; a match on line 1 has no run.
    try expectRun(null, "fn x\n/// a", 1);
    try expectRun(null, "fn x", 1);
    // A comment on line 1 attaches to a match on line 2; indented lines are Standalone.
    try expectRun("a", "/// a\nfn x", 2);
    try expectRun("a\nb", "  /// a\n\t/// b\n  fn x", 3);
    // Maximal runs: a match that starts on a run line has no run above it.
    try expectRun(null, "/// a\n/// b", 2);
    // One kind with two prefixes of the same length forms one run and strips whichever each line has.
    try expectRun("a\nb", "/// a\n//> b\nfn x", 3);
}

test "comment run index: text rule (D8)" {
    const p: []const []const u8 = &.{"///"};
    try testing.expectEqualStrings("x", comment_run_index.lineText("/// x", p));
    try testing.expectEqualStrings(" x", comment_run_index.lineText("///  x", p));
    try testing.expectEqualStrings("x", comment_run_index.lineText("///x", p));
    try testing.expectEqualStrings("\tx", comment_run_index.lineText("///\tx", p));
    try testing.expectEqualStrings("x  ", comment_run_index.lineText("/// x  ", p));
    try testing.expectEqualStrings("x", comment_run_index.lineText("/// x\r", p));
    try testing.expectEqualStrings("", comment_run_index.lineText("///", p));
    try testing.expectEqualStrings("", comment_run_index.lineText("/// ", p));
    try testing.expectEqualStrings("   code", comment_run_index.lineText("///    code", p));
    // The longest listed prefix is removed.
    const two: []const []const u8 = &.{ "//", "///" };
    try testing.expectEqualStrings("x", comment_run_index.lineText("/// x", two));
}

test "comment run index: the joined text is built once per run and shared (Requirement 7.2)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = "/// a\n/// b\nfn x fn y";
    const tokens = try runTokens(a, source);
    const key = comment_run_index.RunKey{ .kind_id = doc_id, .join = "\n" };
    var idx = try comment_run_index.build(a, tokens, key);
    var bytes: usize = 0;
    var first: ?[]const u8 = null;
    for (tokens, 0..) |t, i| {
        if (t.line != 3 or t.kind == .newline) continue;
        const run = idx.lookupRun(i, t.line).?;
        const text = try idx.text(a, tokens, source, key, prefixesOf(doc_id), run, &bytes);
        if (first) |f| try testing.expect(f.ptr == text.ptr) else first = text;
    }
    try testing.expectEqualStrings("a\nb", first.?);
    try testing.expectEqual(@as(usize, 3), bytes);
}

// --- Property: the index equals the backward-scan reference (Requirement 5, 7.5) ---

/// Lines the random streams are made of: comments of both kinds, plain
/// comments, `////`, blank lines, code, trailing comments, indented and CRLF
/// comment lines.
const stream_lines = [_][]const u8{ "/// a", "///", "//! m", "// p", "//// f", "", "fn x", "x /// t", "  /// i", "/// c\r", "fn y fn z", "//> g" };

/// One answer per token: the run attached to a match starting at that token.
const RunsFn = fn (std.mem.Allocator, []const Token, usize) anyerror![]const ?RunRange;

fn indexRuns(a: std.mem.Allocator, tokens: []const Token, kind_id: usize) ![]const ?RunRange {
    const idx = try comment_run_index.build(a, tokens, .{ .kind_id = kind_id, .join = "\n" });
    const out = try a.alloc(?RunRange, tokens.len);
    for (tokens, 0..) |t, i| out[i] = if (idx.lookupRun(i, t.line)) |r| idx.range(r) else null;
    return out;
}

const Bug = enum { off_by_one, trailing_counted, blank_allowed };

/// A brute-force backward scan with one deliberate defect (a Mutant).
fn mutantRuns(comptime bug: Bug) RunsFn {
    return struct {
        fn qualifiesM(tokens: []const Token, i: usize, kind_id: usize) bool {
            if (bug == .trailing_counted) {
                const t = tokens[i];
                return t.kind == .comment and t.kind_id == kind_id;
            }
            return comment_run_index.qualifies(tokens, i, kind_id);
        }
        fn one(tokens: []const Token, origin: usize, kind_id: usize) ?RunRange {
            const origin_line = tokens[origin].line;
            var j: usize = origin + 1;
            while (j > 0 and tokens[j - 1].line == origin_line) : (j -= 1) {
                if (qualifiesM(tokens, j - 1, kind_id)) return null;
            }
            var expected: usize = if (bug == .off_by_one) origin_line -| 2 else origin_line -| 1;
            var out: ?RunRange = null;
            while (j > 0 and expected > 0) {
                const k = j - 1;
                const t = tokens[k];
                if (t.kind == .newline or t.kind == .indent) {
                    j -= 1;
                    continue;
                }
                if (bug != .blank_allowed and t.line != expected) break;
                if (!qualifiesM(tokens, k, kind_id)) break;
                const last: u32 = if (out) |o| o.last_tok else @intCast(k);
                out = .{ .first_tok = @intCast(k), .last_tok = last };
                expected = t.line - 1;
                j -= 1;
            }
            return out;
        }
        fn runs(a: std.mem.Allocator, tokens: []const Token, kind_id: usize) ![]const ?RunRange {
            const out = try a.alloc(?RunRange, tokens.len);
            for (out, 0..) |*o, i| o.* = one(tokens, i, kind_id);
            return out;
        }
    }.runs;
}

fn runsProperty(comptime impl: RunsFn) type {
    return struct {
        fn prop(picks: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var src: std.ArrayList(u8) = .empty;
            for (picks, 0..) |p, k| {
                if (k > 0) try src.append(a, '\n');
                try src.appendSlice(a, stream_lines[p]);
            }
            const tokens = try runTokens(a, src.items);
            for ([_]usize{ doc_id, module_id }) |kind_id| {
                const got = try impl(a, tokens, kind_id);
                tok: for (tokens, 0..) |t, i| {
                    if (t.kind == .newline or t.kind == .indent) continue :tok;
                    const want = engine_candidates.referenceCommentRun(tokens, i, t.line, kind_id);
                    const g = got[i];
                    if ((want == null) != (g == null)) return error.RunDiffersFromReference;
                    if (want) |w| {
                        if (w.first_tok != g.?.first_tok or w.last_tok != g.?.last_tok) return error.RunDiffersFromReference;
                    }
                }
            }
        }
    };
}

const picks_gen = gen.list(u8, gen.intRange(u8, 0, stream_lines.len - 1), 0, 24);

// Feature: doc-comments, Property 3: the CommentRunIndex equals the backward-scan reference
test "property: comment run index lookups equal referenceCommentRun (Requirement 5, 7.5)" {
    try minish.check(testing.allocator, comptime picks_gen, runsProperty(indexRuns).prop, .{ .num_runs = 400 });
}

test "property mutants: off-by-one, trailing-counted and blank-allowed runs fail the reference property (Requirement 12.3)" {
    inline for (.{ Bug.off_by_one, Bug.trailing_counted, Bug.blank_allowed }) |bug| {
        try testing.expectError(error.RunDiffersFromReference, minish.check(testing.allocator, comptime picks_gen, runsProperty(mutantRuns(bug)).prop, .{ .num_runs = 400, .seed = 11 }));
    }
}
