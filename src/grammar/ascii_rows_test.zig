//! The ASCII downgrade is structural: every Schema_Table row marked `ascii`
//! and the two enum-valued readers outside the table (`extends`, class names)
//! reject a non-ASCII value with `NotAscii`. A marked row without a grammar
//! here, or whose reader does not call the check, fails this test.

const loader = @import("loader.zig");
const schema = @import("grammar_schema");
const std = @import("std");
const ta = @import("toml_access.zig");
const testing = std.testing;

const Case = struct { key: []const u8, grammar: []const u8 };

const fn_pattern = "[[patterns]]\ntype = \"t\"\nsequence = [\"fn\"]\n";

/// One grammar per checked site; `ａ`, `ｐ`, `ｓ`, `ｅ`, `ｃ`, `ｏ` are full-width letters.
const row_cases = [_]Case{
    .{ .key = "language.role", .grammar = "[language]\nrole = \"ｐrose\"\n" ++ fn_pattern },
    .{ .key = "patterns.position", .grammar = fn_pattern ++ "position = \"ｓtart\"\n" },
    .{ .key = "patterns.count.nest", .grammar = fn_pattern ++ "[[patterns.count]]\nfield = \"n\"\nopen = \"(\"\nclose = \")\"\nseparator = \",\"\nnest = \"ａll\"\n" },
    .{ .key = "patterns.extent.nest", .grammar = fn_pattern ++ "[[patterns.extent]]\nfield = \"e\"\nopen = \"(\"\nclose = \")\"\nnest = \"ａll\"\n" },
    .{ .key = "patterns.embed.from", .grammar = fn_pattern ++ "[[patterns.extent]]\nfield = \"e\"\nopen = \"(\"\nclose = \")\"\n[[patterns.embed]]\nfrom = \"ｅnd\"\n" },
};

/// The readers outside the Schema_Table attribute, named here.
const reader_cases = [_]Case{
    .{ .key = "[tokens] extends", .grammar = "[tokens]\nextends = \"ｃ_family\"\n" ++ fn_pattern },
    .{ .key = "[brackets] extends", .grammar = "[brackets]\nextends = \"ｃ_family\"\n" ++ fn_pattern },
    .{ .key = "class names", .grammar = "[tokens]\nw = { one_of = \"a\", class = \"ｏperator\" }\n" ++ fn_pattern },
};

fn expectNotAscii(case: Case) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var diag: ta.Diagnostic = .{};
    _ = loader.parseGrammarDiag(case.grammar, arena.allocator(), &diag) catch |err| {
        if (err == error.NotAscii) return;
        std.debug.print("{s}: expected NotAscii, got {s}\n", .{ case.key, @errorName(err) });
        return error.TestUnexpectedResult;
    };
    std.debug.print("{s}: a non-ASCII value loaded\n", .{case.key});
    return error.TestUnexpectedResult;
}

fn caseFor(comptime key: []const u8) ?Case {
    for (row_cases) |case| {
        if (std.mem.eql(u8, case.key, key)) return case;
    }
    return null;
}

test "ascii rows: every row marked ascii rejects a non-ASCII value with NotAscii" {
    var marked: usize = 0;
    inline for (schema.tables) |table| {
        inline for (table.keys) |row| {
            if (row.ascii) {
                const key = table.id ++ "." ++ row.name;
                const case = comptime caseFor(key) orelse @compileError("no NotAscii case for the ascii row " ++ key);
                try expectNotAscii(case);
                marked += 1;
            }
        }
    }
    try testing.expectEqual(row_cases.len, marked);
}

test "ascii rows: extends and class names reject a non-ASCII value with NotAscii" {
    for (reader_cases) |case| try expectNotAscii(case);
}
