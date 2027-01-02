const grammar_model = @import("../grammar/grammar_model.zig");
const grammar_set = @import("grammar_set.zig");
const json = @import("../output/json.zig");
const minish = @import("minish");
const parseGrammar = @import("../grammar/loader_test_helpers.zig").parseGrammar;
const pipeline = @import("pipeline.zig");
const std = @import("std");
const support = @import("../test_support.zig");
const tokenizer = @import("../parser/tokenizer.zig");
const gen = minish.gen;
const testing = std.testing;
const Token = tokenizer.Token;

const toml_head = "[language]\nname = \"{s}\"\nextensions = [\".t\"]\n[keywords]\nkw = [\"def\"]\n[[patterns]]\ntype = \"decl\"\nsequence = [\"def\", \"$name:IDENTIFIER\"]\n";
const toml_comments = "[comments]\nline = [\"#\"]\n";
const toml_vocab = "[tokens]\nIdent = { match = [{ one_of = \"a-zA-Z_\" }, { zero_or_more = \"a-zA-Z0-9_\" }] }\npunct = { choice = [{ text = \"(\" }, { text = \")\" }, { text = \"#\" }] }\nquoted = { match = [{ text = \"'\" }, { until = \"'\" }] }\n";

fn grammarToml(allocator: std.mem.Allocator, language: []const u8, has_vocab: bool, has_comments: bool) ![]u8 {
    const head = try std.fmt.allocPrint(allocator, toml_head, .{language});
    return std.mem.concat(allocator, u8, &.{
        head,
        if (has_comments) toml_comments else "",
        if (has_vocab) toml_vocab else "",
    });
}

/// Maps arbitrary alphanumeric bytes onto an alphabet that exercises comments,
/// quotes, newlines, keywords and identifiers.
fn shapeSource(allocator: std.mem.Allocator, raw: []const u8) ![]u8 {
    const alphabet = " \n #'()ab_1defx\t";
    const out = try allocator.alloc(u8, raw.len);
    for (raw, 0..) |b, i| out[i] = alphabet[b % alphabet.len];
    return out;
}

fn expectInt(obj: std.json.ObjectMap, key: []const u8, want: usize) !void {
    const v = obj.get(key) orelse return error.MissingKey;
    try testing.expectEqual(@as(i64, @intCast(want)), v.integer);
}

fn countLines(text: []const u8) usize {
    return std.mem.count(u8, text, "\n");
}

// Feature: grammar-token-output, Property 1: printed tokens are the engine's tokens
test "property: --tokens --jsonl prints grammarTokens, --node keeps the case-insensitive subsequence" {
    const cfg_gen = comptime gen.tuple3(
        u8,
        []const u8,
        u8,
        gen.intRange(u8, 0, 3),
        gen.string(.{ .min_len = 0, .max_len = 40, .charset = .alphanumeric }),
        gen.intRange(u8, 0, 255),
    );
    try minish.check(testing.allocator, cfg_gen, struct {
        fn prop(vals: struct { u8, []const u8, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const io = testing.io;
            var sb = try support.Sandbox.init(testing.allocator);
            defer sb.deinit();
            const src = try shapeSource(alloc, vals[1]);
            try support.writeFixtureFile(sb.tmp.dir, io, "g.toml", try grammarToml(alloc, "p", vals[0] & 1 != 0, vals[0] & 2 != 0));
            try support.writeFixtureFile(sb.tmp.dir, io, "s.t", src);
            const gpath = try sb.join("g.toml");
            defer testing.allocator.free(gpath);
            const lg = try grammar_set.loadGrammarFile(io, alloc, gpath, "g.toml");
            const toks = try pipeline.grammarTokens(alloc, lg, src);
            const names = try pipeline.tokenNames(alloc, lg, toks);
            const filters = [_]?[]const u8{ null, "comment", "IDENT", "identifier", "Keyword", "newline" };
            const filter = filters[vals[2] % filters.len];

            var want: std.ArrayList(usize) = .empty;
            for (toks, names, 0..) |_, name, i| {
                if (filter == null or std.ascii.eqlIgnoreCase(name, filter.?)) try want.append(alloc, i);
            }

            var args: std.ArrayList([]const u8) = .empty;
            try args.appendSlice(alloc, &.{ "parse", "s.t", "-g", "g.toml", "--tokens", "--jsonl" });
            if (filter) |f| try args.appendSlice(alloc, &.{ "--node", f });
            const r = try support.runLasp(alloc, args.items, sb.active());
            try testing.expectEqual(@as(usize, want.items.len), countLines(r.stdout));

            var lines = std.mem.splitScalar(u8, r.stdout, '\n');
            for (want.items) |i| {
                const line = lines.next() orelse return error.TooFewLines;
                const parsed = try std.json.parseFromSliceLeaky(std.json.Value, alloc, line, .{});
                const obj = parsed.object;
                try expectInt(obj, "start", toks[i].start);
                try expectInt(obj, "end", toks[i].end);
                try expectInt(obj, "line", toks[i].line);
                try expectInt(obj, "col", toks[i].col);
                try testing.expectEqualStrings(names[i], obj.get("type").?.string);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: grammar-token-output, Property 2: type names resolve back
test "property: every printed type is the declared kind name of the token's kind_id or the built-in name" {
    const cfg_gen = comptime gen.tuple2(
        bool,
        []const u8,
        gen.boolean(),
        gen.string(.{ .min_len = 0, .max_len = 60, .charset = .alphanumeric }),
    );
    try minish.check(testing.allocator, cfg_gen, struct {
        fn prop(vals: struct { bool, []const u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const src = try shapeSource(alloc, vals[1]);
            const toml = try grammarToml(alloc, "p", true, vals[0]);
            const g = try parseGrammar(toml, alloc);
            const lg: grammar_set.LoadedGrammar = .{ .name = "g.toml", .grammar = g, .automaton = undefined, .hash = 0 };
            const toks = try pipeline.grammarTokens(alloc, lg, src);
            const names = try pipeline.tokenNames(alloc, lg, toks);

            var out: std.Io.Writer.Allocating = .init(alloc);
            try json.serializeTokensNdjson(.{ .tokens = toks, .names = names }, &out.writer);
            var lines = std.mem.splitScalar(u8, out.written(), '\n');
            const kinds = g.tokens.kinds;
            for (toks) |tok| {
                const line = lines.next() orelse return error.TooFewLines;
                const printed = (try std.json.parseFromSliceLeaky(std.json.Value, alloc, line, .{})).object.get("type").?.string;
                try testing.expectEqualStrings(grammar_model.tokenTypeName(g, tok), printed);
                switch (tok.kind) {
                    .comment, .newline, .indent, .keyword => try testing.expectEqualStrings(tokenizer.tokenKindName(tok.kind), printed),
                    else => try testing.expectEqualStrings(kinds[tok.kind_id].name, printed),
                }
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: grammar-token-output, Property 3: multi-grammar token records
test "property: several grammars give one record per grammar in filename order" {
    const cfg_gen = comptime gen.tuple2(
        u8,
        []const u8,
        gen.intRange(u8, 1, 3),
        gen.string(.{ .min_len = 0, .max_len = 30, .charset = .alphanumeric }),
    );
    try minish.check(testing.allocator, cfg_gen, struct {
        fn prop(vals: struct { u8, []const u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const io = testing.io;
            const n: usize = vals[0];
            var sb = try support.Sandbox.init(testing.allocator);
            defer sb.deinit();
            const src = try shapeSource(alloc, vals[1]);
            try support.writeFixtureFile(sb.tmp.dir, io, "s.t", src);
            try sb.tmp.dir.createDir(io, "gd", .default_dir);
            var counts: [3]usize = undefined;
            var total: usize = 0;
            for (0..n) |i| {
                const file = try std.fmt.allocPrint(alloc, "g{d}.toml", .{i});
                const lang = try std.fmt.allocPrint(alloc, "p{d}", .{i});
                const toml = try grammarToml(alloc, lang, i % 2 == 0, i != 1);
                const rel = try std.fmt.allocPrint(alloc, "gd/{s}", .{file});
                try support.writeFixtureFile(sb.tmp.dir, io, rel, toml);
                const abs = try sb.join(rel);
                defer testing.allocator.free(abs);
                const lg = try grammar_set.loadGrammarFile(io, alloc, abs, file);
                counts[i] = (try pipeline.grammarTokens(alloc, lg, src)).len;
                total += counts[i];
            }

            const wrapped = try support.runLasp(alloc, &.{ "parse", "s.t", "--grammar-dir", "gd", "--tokens" }, sb.active());
            const doc = try std.json.parseFromSliceLeaky(std.json.Value, alloc, wrapped.stdout, .{});
            if (n == 1) {
                try testing.expectEqual(counts[0], doc.object.get("tokens").?.array.items.len);
            } else {
                try testing.expectEqual(n, doc.array.items.len);
                for (doc.array.items, 0..) |rec, i| {
                    try testing.expectEqualStrings("s.t", rec.object.get("file").?.string);
                    try testing.expectEqualStrings(try std.fmt.allocPrint(alloc, "g{d}.toml", .{i}), rec.object.get("grammar").?.string);
                    try testing.expectEqualStrings(try std.fmt.allocPrint(alloc, "p{d}", .{i}), rec.object.get("language").?.string);
                    try testing.expectEqual(counts[i], rec.object.get("tokens").?.array.items.len);
                }
            }

            const nd = try support.runLasp(alloc, &.{ "parse", "s.t", "--grammar-dir", "gd", "--tokens", "--jsonl" }, sb.active());
            try testing.expectEqual(total, countLines(nd.stdout));
            if (n > 1) {
                var lines = std.mem.splitScalar(u8, nd.stdout, '\n');
                var seen: usize = 0;
                while (lines.next()) |line| {
                    if (line.len == 0) continue;
                    const obj = (try std.json.parseFromSliceLeaky(std.json.Value, alloc, line, .{})).object;
                    try testing.expect(obj.get("file") != null);
                    try testing.expect(obj.get("grammar") != null);
                    seen += 1;
                }
                try testing.expectEqual(total, seen);
            }
        }
    }.prop, .{ .num_runs = 100 });
}

test "tokenTypeName: built-in names, keyword overlay, vocabulary id 0" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const vocab = try parseGrammar(try grammarToml(alloc, "p", true, true), alloc);
    const plain = try parseGrammar(try grammarToml(alloc, "p", false, true), alloc);
    const base: Token = .{ .kind = .identifier, .start = 0, .end = 1, .line = 1, .col = 0 };
    inline for (.{ .comment, .newline, .indent, .keyword }) |kind| {
        var tok = base;
        tok.kind = kind;
        try testing.expectEqualStrings(tokenizer.tokenKindName(kind), grammar_model.tokenTypeName(vocab, tok));
    }
    // kind_id 0 is a valid vocabulary index: only a content token takes the declared name.
    try testing.expectEqualStrings("Ident", grammar_model.tokenTypeName(vocab, base));
    var punct = base;
    punct.kind = .symbol;
    punct.kind_id = 1;
    try testing.expectEqualStrings("punct", grammar_model.tokenTypeName(vocab, punct));
    // A grammar without [tokens] resolves the Preset vocabulary: kind_id
    // names the Preset kind at that index (string=0, number=1).
    punct.kind_id = 1;
    try testing.expectEqualStrings("number", grammar_model.tokenTypeName(plain, punct));
    try testing.expectEqualStrings("string", grammar_model.tokenTypeName(plain, base));
}

test "selectTokens: case-insensitive filter keeps tokens and names in step" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const toks = [_]Token{
        .{ .kind = .comment, .start = 0, .end = 2, .line = 1, .col = 0 },
        .{ .kind = .identifier, .start = 3, .end = 4, .line = 1, .col = 3 },
        .{ .kind = .comment, .start = 5, .end = 7, .line = 2, .col = 0 },
    };
    const names = [_][]const u8{ "comment", "ident", "comment" };
    const all = try pipeline.selectTokens(alloc, &toks, &names, null);
    try testing.expectEqual(@as(usize, 3), all.tokens.len);
    const some = try pipeline.selectTokens(alloc, &toks, &names, "COMMENT");
    try testing.expectEqual(@as(usize, 2), some.tokens.len);
    try testing.expectEqual(@as(usize, 5), some.tokens[1].start);
    try testing.expectEqualStrings("comment", some.names[1]);
    const none = try pipeline.selectTokens(alloc, &toks, &names, "nosuch");
    try testing.expectEqual(@as(usize, 0), none.tokens.len);
    try testing.expectEqual(@as(usize, 0), none.names.len);
}

test "serializeDirResults and NDJSON in tokens mode carry the envelope and resolved names" {
    const toks = [_]Token{.{ .kind = .identifier, .start = 0, .end = 1, .line = 1, .col = 0 }};
    const names = [_][]const u8{"ident"};
    const entries = [_]json.DirResult{.{
        .file = "f.t",
        .grammar = "g.toml",
        .language = "L",
        .tokens = .{ .tokens = &toks, .names = &names },
    }};
    var wrapped: std.Io.Writer.Allocating = .init(testing.allocator);
    defer wrapped.deinit();
    try json.serializeDirResults(&entries, .{}, &wrapped.writer);
    try testing.expectEqualStrings(
        "[ { \"file\": \"f.t\", \"grammar\": \"g.toml\", \"language\": \"L\", \"tokens\": [ { \"type\": \"ident\", \"start\": 0, \"end\": 1, \"line\": 1, \"col\": 0 } ] } ]",
        wrapped.written(),
    );
    var nd: std.Io.Writer.Allocating = .init(testing.allocator);
    defer nd.deinit();
    try json.serializeDirResultsNdjson(&entries, .{}, &nd.writer);
    try testing.expectEqualStrings(
        "{ \"file\": \"f.t\", \"grammar\": \"g.toml\", \"language\": \"L\", \"type\": \"ident\", \"start\": 0, \"end\": 1, \"line\": 1, \"col\": 0 }\n",
        nd.written(),
    );
}

// Feature: token-text-field, Property 1: decoded text equals source[start..end] over shaped sources.
test "property: --tokens --jsonl --token-text yields text equal to source[start..end]" {
    const cfg_gen = comptime gen.tuple3(
        u8,
        []const u8,
        u8,
        gen.intRange(u8, 0, 3),
        gen.string(.{ .min_len = 0, .max_len = 40, .charset = .alphanumeric }),
        gen.intRange(u8, 0, 255),
    );
    try minish.check(testing.allocator, cfg_gen, struct {
        fn prop(vals: struct { u8, []const u8, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const alloc = arena.allocator();
            const io = testing.io;
            var sb = try support.Sandbox.init(testing.allocator);
            defer sb.deinit();
            const src = try shapeSource(alloc, vals[1]);
            try support.writeFixtureFile(sb.tmp.dir, io, "g.toml", try grammarToml(alloc, "p", vals[0] & 1 != 0, vals[0] & 2 != 0));
            try support.writeFixtureFile(sb.tmp.dir, io, "s.t", src);
            const gpath = try sb.join("g.toml");
            defer testing.allocator.free(gpath);
            const lg = try grammar_set.loadGrammarFile(io, alloc, gpath, "g.toml");
            const toks = try pipeline.grammarTokens(alloc, lg, src);
            const names = try pipeline.tokenNames(alloc, lg, toks);
            const filters = [_]?[]const u8{ null, "comment", "IDENT", "identifier", "Keyword", "newline" };
            const filter = filters[vals[2] % filters.len];

            var want: std.ArrayList(usize) = .empty;
            for (toks, names, 0..) |_, name, i| {
                if (filter == null or std.ascii.eqlIgnoreCase(name, filter.?)) try want.append(alloc, i);
            }

            var args: std.ArrayList([]const u8) = .empty;
            try args.appendSlice(alloc, &.{ "parse", "s.t", "-g", "g.toml", "--tokens", "--jsonl", "--token-text" });
            if (filter) |f| try args.appendSlice(alloc, &.{ "--node", f });
            const r = try support.runLasp(alloc, args.items, sb.active());
            try testing.expectEqual(@as(usize, want.items.len), countLines(r.stdout));

            var lines = std.mem.splitScalar(u8, r.stdout, '\n');
            var text_sum: usize = 0;
            for (want.items) |i| {
                const line = lines.next() orelse return error.TooFewLines;
                const parsed = try std.json.parseFromSliceLeaky(std.json.Value, alloc, line, .{});
                const obj = parsed.object;
                try expectInt(obj, "start", toks[i].start);
                try expectInt(obj, "end", toks[i].end);
                const text = obj.get("text").?.string;
                try testing.expectEqualStrings(src[toks[i].start..toks[i].end], text);
                text_sum += text.len;
            }
            // Feature: token-text-field, Property 5: text bytes sum to at most source length.
            try testing.expect(text_sum <= src.len);
        }
    }.prop, .{ .num_runs = 100 });
}
