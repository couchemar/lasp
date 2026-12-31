const std = @import("std");
const testing = std.testing;
const loader = @import("loader.zig");
const lint = @import("lint.zig");
const compiler = @import("compiler.zig");

const parseGrammar = @import("loader_test_helpers.zig").parseGrammar;

fn hasWord(findings: []const lint.Finding, word: []const u8) ?lint.Finding {
    for (findings) |f| {
        if (std.mem.eql(u8, f.word, word)) return f;
    }
    return null;
}

test "undeclaredKeywords: edge-case table" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // "func" undeclared => yes
    {
        const g = try parseGrammar(
            \\[language]
            \\name = "t"
            \\[[patterns]]
            \\type = "function"
            \\sequence = ["func", "$name:IDENTIFIER", "("]
        , alloc);
        const findings = try lint.undeclaredKeywords(alloc, &g);
        try testing.expectEqual(@as(usize, 1), findings.len);
        try testing.expectEqualStrings("func", findings[0].word);
        try testing.expectEqual(@as(usize, 0), findings[0].pattern_index);
        try testing.expectEqual(@as(usize, 1), findings[0].uses);
    }

    // "func" declared => no
    {
        const g = try parseGrammar(
            \\[language]
            \\name = "t"
            \\[keywords]
            \\control = ["func"]
            \\[[patterns]]
            \\type = "function"
            \\sequence = ["func", "$name:IDENTIFIER", "("]
        , alloc);
        const findings = try lint.undeclaredKeywords(alloc, &g);
        try testing.expectEqual(@as(usize, 0), findings.len);
    }

    // "func?" optional undeclared => yes
    {
        const g = try parseGrammar(
            \\[language]
            \\name = "t"
            \\[[patterns]]
            \\type = "function"
            \\sequence = ["func?", "$name:IDENTIFIER"]
        , alloc);
        const findings = try lint.undeclaredKeywords(alloc, &g);
        try testing.expectEqual(@as(usize, 1), findings.len);
        try testing.expectEqualStrings("func", findings[0].word);
    }

    // "func:KEYWORD" matcher shape is equivalent to plain literal "func" (plain literal case above);
    // the `:KEYWORD` suffix is not a parseable sequence form in this DSL.

    // "func:IDENTIFIER" undeclared => no (identifier kind, not relaxable)
    {
        const g = try parseGrammar(
            \\[language]
            \\name = "t"
            \\[[patterns]]
            \\type = "function"
            \\sequence = ["func:IDENTIFIER", "$name:IDENTIFIER"]
        , alloc);
        const findings = try lint.undeclaredKeywords(alloc, &g);
        try testing.expectEqual(@as(usize, 0), findings.len);
    }

    // punctuation literals => no. "->" is punctuation only when the vocabulary
    // tokenizes it as one token; under the bare c_family Preset it is two
    // operator tokens and loads as a keyword literal, so declare a kind for it.
    {
        const g = try parseGrammar(
            \\[language]
            \\name = "t"
            \\[tokens]
            \\extends = "c_family"
            \\arrow = "->"
            \\[[patterns]]
            \\type = "call"
            \\sequence = ["$name:IDENTIFIER", "(", "->", ")"]
        , alloc);
        const findings = try lint.undeclaredKeywords(alloc, &g);
        try testing.expectEqual(@as(usize, 0), findings.len);
    }

    // "->" under the bare c_family Preset is two operator tokens, not one
    // identifier: no finding (the literal-not-a-token lint owns it).
    {
        const g = try parseGrammar(
            \\[language]
            \\name = "t"
            \\[[patterns]]
            \\type = "call"
            \\sequence = ["$name:IDENTIFIER", "(", "->", ")"]
        , alloc);
        const findings = try lint.undeclaredKeywords(alloc, &g);
        try testing.expectEqual(@as(usize, 0), findings.len);
    }
    // a word literal the vocabulary does not tokenize as one identifier
    // ("a-b" is three tokens) => no finding; "func" next to it still is one.
    {
        const g = try parseGrammar(
            \\[language]
            \\name = "t"
            \\[[patterns]]
            \\type = "x"
            \\sequence = ["a-b", "func", "$name:IDENTIFIER"]
        , alloc);
        const findings = try lint.undeclaredKeywords(alloc, &g);
        try testing.expectEqual(@as(usize, 1), findings.len);
        try testing.expectEqualStrings("func", findings[0].word);
        try testing.expectEqual(@as(usize, 1), findings[0].element_index);
    }
    // class wildcards / kind names => no
    {
        const g = try parseGrammar(
            \\[language]
            \\name = "t"
            \\[[patterns]]
            \\type = "x"
            \\sequence = ["identifier", "number", "string"]
        , alloc);
        const findings = try lint.undeclaredKeywords(alloc, &g);
        try testing.expectEqual(@as(usize, 0), findings.len);
    }

    // capture => no
    {
        const g = try parseGrammar(
            \\[language]
            \\name = "t"
            \\[[patterns]]
            \\type = "x"
            \\sequence = ["$name:IDENTIFIER"]
        , alloc);
        const findings = try lint.undeclaredKeywords(alloc, &g);
        try testing.expectEqual(@as(usize, 0), findings.len);
    }

    // byte equality, no case folding: "Func" undeclared when "func" declared
    {
        const g = try parseGrammar(
            \\[language]
            \\name = "t"
            \\[keywords]
            \\control = ["func"]
            \\[[patterns]]
            \\type = "function"
            \\sequence = ["Func", "$name:IDENTIFIER"]
        , alloc);
        const findings = try lint.undeclaredKeywords(alloc, &g);
        try testing.expectEqual(@as(usize, 1), findings.len);
        try testing.expectEqualStrings("Func", findings[0].word);
    }

    // same word in 3 patterns => one finding, uses 3, first pattern/element
    {
        const g = try parseGrammar(
            \\[language]
            \\name = "t"
            \\[[patterns]]
            \\type = "a"
            \\sequence = ["repeat", "$a:IDENTIFIER"]
            \\[[patterns]]
            \\type = "b"
            \\sequence = ["$b:IDENTIFIER", "repeat"]
            \\[[patterns]]
            \\type = "c"
            \\sequence = ["repeat"]
        , alloc);
        const findings = try lint.undeclaredKeywords(alloc, &g);
        try testing.expectEqual(@as(usize, 1), findings.len);
        try testing.expectEqualStrings("repeat", findings[0].word);
        try testing.expectEqual(@as(usize, 0), findings[0].pattern_index);
        try testing.expectEqual(@as(usize, 0), findings[0].element_index);
        try testing.expectEqual(@as(usize, 3), findings[0].uses);
    }

    // keyword literal in one pattern and word:IDENTIFIER in another => one finding (keyword pattern only)
    {
        const g = try parseGrammar(
            \\[language]
            \\name = "t"
            \\[[patterns]]
            \\type = "a"
            \\sequence = ["return", "$a:IDENTIFIER"]
            \\[[patterns]]
            \\type = "b"
            \\sequence = ["return:IDENTIFIER", "$b:IDENTIFIER"]
        , alloc);
        const findings = try lint.undeclaredKeywords(alloc, &g);
        try testing.expectEqual(@as(usize, 1), findings.len);
        try testing.expectEqualStrings("return", findings[0].word);
        try testing.expectEqual(@as(usize, 0), findings[0].pattern_index);
        try testing.expectEqual(@as(usize, 1), findings[0].uses);
    }

    // no [keywords] and no literal words => none
    {
        const g = try parseGrammar(
            \\[language]
            \\name = "t"
            \\[[patterns]]
            \\type = "x"
            \\sequence = ["$name:IDENTIFIER"]
        , alloc);
        const findings = try lint.undeclaredKeywords(alloc, &g);
        try testing.expectEqual(@as(usize, 0), findings.len);
    }
}

test "undeclaredKeywords: findings ordered by first use" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const g = try parseGrammar(
        \\[language]
        \\name = "t"
        \\[[patterns]]
        \\type = "function"
        \\sequence = ["func", "$name:IDENTIFIER", "("]
        \\[[patterns]]
        \\type = "abc"
        \\sequence = ["aa", "bb", "cc"]
    , alloc);
    const findings = try lint.undeclaredKeywords(alloc, &g);
    try testing.expectEqual(@as(usize, 4), findings.len);
    try testing.expectEqualStrings("func", findings[0].word);
    try testing.expectEqualStrings("aa", findings[1].word);
    try testing.expectEqualStrings("bb", findings[2].word);
    try testing.expectEqualStrings("cc", findings[3].word);
}

test "undeclaredKeywords pairing: reports iff engine relaxes an identifier of that text" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const g = try parseGrammar(
        \\[language]
        \\name = "t"
        \\[keywords]
        \\control = ["known"]
        \\[[patterns]]
        \\type = "a"
        \\sequence = ["func", "func?", "func:IDENTIFIER", "(", "identifier", "$name:IDENTIFIER", "known", "Func"]
    , alloc);

    const findings = try lint.undeclaredKeywords(alloc, &g);

    // check each element: lint reports iff relaxed match on identifier token of same text
    for (g.patterns) |pat| {
        for (pat.sequence) |el| {
            const text = switch (el.matcher.text) {
                .exact => |t| t,
                .any => continue,
            };
            const tok = compiler.TokenView{ .kind = .identifier, .kind_id = 0, .text = text };
            const q = compiler.LaspSpec.match(.{ .kind = el.matcher.kind, .text = el.matcher.text, .has_capture = el.matcher.capture != null }, tok);
            const relaxed = if (q) |qq| qq == .relaxed_match else false;

            const reported_word = hasWord(findings, text) != null;
            // A relaxable undeclared element's word must be reported; a declared or non-relaxable one must not,
            // except when another relaxable element shares the same word.
            if (relaxed) {
                const declared = std.mem.eql(u8, text, "known");
                try testing.expect(reported_word != declared);
            } else {
                // "func:IDENTIFIER" is not relaxable but shares text "func" which IS reported by other elements.
                if (!std.mem.eql(u8, text, "func")) {
                    try testing.expect(!reported_word or std.mem.eql(u8, text, "Func"));
                }
            }
        }
    }
}

test "undeclaredKeywords: shipped grammars have no findings" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var dir = try std.Io.Dir.cwd().openDir(testing.io, "examples/grammars", .{ .iterate = true });
    defer dir.close(testing.io);
    var it = dir.iterate();
    while (try it.next(testing.io)) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".toml")) continue;
        const path = try std.fmt.allocPrint(a, "examples/grammars/{s}", .{entry.name});
        const source = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, a, .limited(1 << 20));
        const g = try parseGrammar(source, a);
        const findings = try lint.undeclaredKeywords(a, &g);
        if (findings.len != 0) {
            std.debug.print("{s}: unexpected undeclared keyword \"{s}\" (pattern {d})\n", .{
                path,
                findings[0].word,
                findings[0].pattern_index,
            });
        }
        try testing.expectEqual(@as(usize, 0), findings.len);
    }
}
