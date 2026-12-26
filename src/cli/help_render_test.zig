const render = @import("help_render");
const std = @import("std");
const table = @import("command_table");

const testing = std.testing;

fn commandNamed(comptime name: []const u8) table.CommandSpec {
    inline for (table.command_specs) |s| {
        if (comptime std.mem.eql(u8, s.name, name)) {
            return s;
        }
    }
    @compileError("no command named " ++ name);
}

fn hasSpelling(f: table.FlagSpec, sp: []const u8) bool {
    for (f.spellings) |s| {
        if (std.mem.eql(u8, s, sp)) {
            return true;
        }
    }
    return false;
}

fn visibleHas(comptime name: []const u8, comptime spelling: []const u8) bool {
    const spec = comptime commandNamed(name);
    inline for (comptime render.visibleFlags(spec)) |f| {
        if (hasSpelling(f, spelling)) {
            return true;
        }
    }
    return false;
}

/// True when `tok` occurs in `text` as a whole flag token (not inside a longer spelling).
fn hasToken(text: []const u8, tok: []const u8) bool {
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, text, from, tok)) |at| {
        from = at + 1;
        const before_ok = at == 0 or switch (text[at - 1]) {
            ' ', '[', '(', '\n', '|' => true,
            else => false,
        };
        const end = at + tok.len;
        const after_ok = end >= text.len or !(std.ascii.isAlphanumeric(text[end]) or text[end] == '-');
        if (before_ok and after_ok) {
            return true;
        }
    }
    return false;
}

/// Column at which the line containing `summary` has it.
fn columnOf(text: []const u8, summary: []const u8) !usize {
    const at = std.mem.indexOf(u8, text, summary) orelse return error.SummaryMissing;
    const line_start = if (std.mem.lastIndexOfScalar(u8, text[0..at], '\n')) |i| i + 1 else 0;
    return at - line_start;
}

/// Width of a rendered spelling cell: flag cells without a short spelling reserve four columns.
fn cellWidth(row: render.Row, is_flag: bool) usize {
    return row.cell.len + if (is_flag and !row.short) @as(usize, 4) else 0;
}

fn expectAligned(text: []const u8, rows: []const render.Row, is_flag: bool) !void {
    var widest: usize = 0;
    for (rows) |r| {
        widest = @max(widest, cellWidth(r, is_flag));
    }
    for (rows) |r| {
        try testing.expectEqual(2 + widest + 2, try columnOf(text, r.summary));
    }
}

test "visibility: the three former help gaps are listed" {
    try testing.expect(visibleHas("parse", "--alternatives"));
    try testing.expect(visibleHas("parse", "--names-only"));
    try testing.expect(visibleHas("parse-dir", "--node"));
    try testing.expect(visibleHas("parse-dir", "-n"));
    try testing.expect(visibleHas("query", "--node"));
    try testing.expect(visibleHas("query", "-n"));
}

test "visibility: reject rows, forbidden slots and version rows are hidden" {
    try testing.expect(!visibleHas("parse-dir", "--grammar"));
    try testing.expect(!visibleHas("parse-dir", "-g"));
    try testing.expect(!visibleHas("parse-dir", "--names-only"));
    try testing.expect(!visibleHas("parse-dir", "--tokens"));
    try testing.expect(!visibleHas("query", "--alternatives"));
    try testing.expect(!visibleHas("query", "--resemble"));
    try testing.expect(!visibleHas("enclosing", "--alternatives"));
    try testing.expect(!visibleHas("enclosing", "--resemble"));
    inline for (table.command_specs) |spec| {
        try testing.expect(!visibleHas(spec.name, "--version"));
    }
}

test "visibility: the rule is the kind and the forbid list, in one function" {
    inline for (table.command_specs) |spec| {
        var expected: usize = 0;
        inline for (spec.flags) |f| {
            if (render.isVisible(spec, f)) {
                expected += 1;
            }
        }
        try testing.expectEqual(expected, comptime render.visibleFlags(spec).len);
    }
    // Every row of `parse` except the version row is visible; `parse-dir` loses the rejected `-g`, `--names-only` and `--tokens`.
    try testing.expectEqual(@as(usize, 12), comptime render.visibleFlags(commandNamed("parse")).len);
    try testing.expectEqual(@as(usize, 8), comptime render.visibleFlags(commandNamed("parse-dir")).len);
}

test "every visible row has a summary, a placeholder when it takes a value" {
    inline for (table.command_specs) |spec| {
        inline for (comptime render.visibleFlags(spec)) |f| {
            try testing.expect(f.summary.len > 0);
            switch (f.kind) {
                .value, .values => try testing.expect(f.value_name.len > 0),
                else => try testing.expectEqual(@as(usize, 0), f.value_name.len),
            }
        }
        inline for (spec.positionals) |p| {
            try testing.expect(p.name.len > 0);
            try testing.expect(p.summary.len > 0);
        }
        if (!spec.global) {
            try testing.expect(spec.summary.len > 0);
            try testing.expect(spec.usage.len > 0);
        }
    }
}

test "help names every visible row: cell and summary" {
    inline for (table.command_specs) |spec| {
        if (!spec.global) {
            const text = comptime render.commandHelp(spec);
            try testing.expect(text.len > 0);
            const rows = comptime render.visibleFlags(spec);
            inline for (rows) |f| {
                const row = comptime render.flagRow(spec, f);
                try testing.expect(row.cell.len > 0);
                try testing.expect(std.mem.indexOf(u8, text, row.cell) != null);
                try testing.expect(std.mem.indexOf(u8, text, row.summary) != null);
            }
            inline for (spec.positionals) |p| {
                const row = comptime render.argRow(p);
                try testing.expect(std.mem.indexOf(u8, text, row.cell) != null);
                try testing.expect(std.mem.indexOf(u8, text, row.summary) != null);
            }
        }
    }
}

test "help names no hidden spelling" {
    inline for (table.command_specs) |spec| {
        if (!spec.global) {
            const text = comptime render.commandHelp(spec);
            try testing.expect(text.len > 0);
            inline for (spec.flags) |f| {
                if (!(comptime render.isVisible(spec, f)) and f.kind != .version) {
                    inline for (f.spellings) |sp| {
                        try testing.expect(!hasToken(text, sp));
                    }
                }
            }
        }
    }
}

test "help layout: one pad column per section" {
    inline for (table.command_specs) |spec| {
        if (!spec.global) {
            const text = comptime render.commandHelp(spec);
            try testing.expect(text.len > 0);
            var flag_rows: [spec.flags.len]render.Row = undefined;
            const visible = comptime render.visibleFlags(spec);
            inline for (visible, 0..) |f, i| {
                flag_rows[i] = comptime render.flagRow(spec, f);
            }
            try expectAligned(text, flag_rows[0..visible.len], true);
            var arg_rows: [spec.positionals.len]render.Row = undefined;
            inline for (spec.positionals, 0..) |p, i| {
                arg_rows[i] = comptime render.argRow(p);
            }
            try expectAligned(text, &arg_rows, false);
        }
    }
}

test "help layout: the global flags footer ends every command's flags" {
    inline for (table.command_specs) |spec| {
        if (!spec.global) {
            const text = comptime render.commandHelp(spec);
            try testing.expect(std.mem.indexOf(u8, text, "\n\nGlobal flags:\n  -V, --version  Print the version and exit\n  -h, --help     Print help and exit\n") != null);
            // The first section after the usage is the first one the command has.
            const first_section = if (spec.positionals.len > 0) "Arguments:\n" else if ((comptime render.visibleFlags(spec)).len > 0) "Flags:\n" else "Global flags:\n";
            try testing.expect(std.mem.startsWith(u8, text, "lasp " ++ spec.name ++ " - " ++ spec.summary ++ "\n\nUsage:\n  " ++ spec.usage ++ "\n\n" ++ first_section));
        }
    }
    const enclosing = comptime render.commandHelp(commandNamed("enclosing"));
    try testing.expect(std.mem.endsWith(u8, enclosing, "\n\nNo containing event is an empty result with exit code 0.\n"));
}

test "needs_grammar rows carry the automatic annotation and no other row does" {
    inline for (table.command_specs) |spec| {
        inline for (comptime render.visibleFlags(spec)) |f| {
            const row = comptime render.flagRow(spec, f);
            var needs = false;
            inline for (spec.needs_grammar) |r| {
                if (std.mem.eql(u8, r.flag, f.spellings[0]) or hasSpelling(f, r.flag)) {
                    needs = true;
                }
            }
            try testing.expectEqual(needs, std.mem.endsWith(u8, row.summary, " (needs a grammar)"));
        }
    }
}

test "a flag described in several commands has one summary except for the listed overrides" {
    var overrides: usize = 0;
    inline for (table.command_specs) |spec| {
        inline for (comptime render.visibleFlags(spec)) |f| {
            inline for (table.shared_rows) |shared| {
                if (std.mem.eql(u8, shared.spellings[0], f.spellings[0]) and !std.mem.eql(u8, shared.summary, f.summary)) {
                    overrides += 1;
                }
            }
        }
    }
    // parse --grammar, calibrate and regions --grammar-dir, enclosing --node, regions --jsonl.
    try testing.expectEqual(@as(usize, 5), overrides);
}

test "an override that repeats the shared summary is useless" {
    try testing.expect(table.isUselessOverride(table.shared_rows[0], table.shared_rows[0].summary));
    try testing.expect(!table.isUselessOverride(table.shared_rows[0], "different text"));
}

test "usage lines name only visible spellings" {
    inline for (table.command_specs) |spec| {
        if (!spec.global) {
            try testing.expect(spec.usage.len > 0);
            var i: usize = 0;
            while (i < spec.usage.len) {
                if (flagTokenEnd(spec.usage, i)) |end| {
                    try testing.expect(visibleSpelling(spec, spec.usage[i..end]));
                    i = end;
                } else {
                    i += 1;
                }
            }
        }
    }
}

/// End of the flag token starting at `i` in a usage line, or null when none starts there.
fn flagTokenEnd(usage: []const u8, i: usize) ?usize {
    if (usage[i] != '-' or i == 0 or i + 1 >= usage.len) {
        return null;
    }
    if (usage[i - 1] != ' ' and usage[i - 1] != '[') {
        return null;
    }
    if (!std.ascii.isAlphabetic(usage[i + 1]) and usage[i + 1] != '-') {
        return null;
    }
    var end = i;
    while (end < usage.len and (std.ascii.isAlphanumeric(usage[end]) or usage[end] == '-')) {
        end += 1;
    }
    return end;
}

fn visibleSpelling(comptime spec: table.CommandSpec, tok: []const u8) bool {
    inline for (comptime render.visibleFlags(spec)) |f| {
        if (hasSpelling(f, tok)) {
            return true;
        }
    }
    return false;
}

test "Markdown table: header, escaping and one line per row" {
    const parse = comptime commandNamed("parse");
    const md = comptime render.renderMarkdown(parse);
    try testing.expect(std.mem.startsWith(u8, md, "| Argument / flag | Meaning |\n|---|---|\n"));
    try testing.expect(std.mem.indexOf(u8, md, "| `<file\\|->` | Source file path, or '-' to read from standard input |\n") != null);
    try testing.expect(std.mem.indexOf(u8, md, "| `-g, --grammar <path>` | ") != null);
    try testing.expect(std.mem.indexOf(u8, md, "| `--field <name>` | Print one field value per event (e.g. --field callee) (needs a grammar) |\n") != null);
    try testing.expectEqual(@as(usize, 2 + 1 + 12), std.mem.count(u8, md, "\n"));
    const query = comptime render.renderMarkdown(commandNamed("query"));
    try testing.expect(std.mem.indexOf(u8, query, "| `<selector>` | e.g. 'function', 'function[name=\"foo\"]', '*[confidence>0.8]' |\n") != null);
}

test "Markdown and help list the same rows with the same summaries" {
    inline for (table.command_specs) |spec| {
        if (!spec.global) {
            const text = comptime render.commandHelp(spec);
            const md = comptime render.renderMarkdown(spec);
            try testing.expect(md.len > 0);
            inline for (comptime render.visibleFlags(spec)) |f| {
                const row = comptime render.flagRow(spec, f);
                try testing.expect(std.mem.indexOf(u8, text, row.summary) != null);
                try testing.expect(std.mem.indexOf(u8, md, row.summary) != null);
            }
        }
    }
}

test "rendering is deterministic" {
    inline for (table.command_specs) |spec| {
        if (!spec.global) {
            const a = comptime render.commandHelp(spec);
            const b = comptime render.commandHelp(spec);
            try testing.expect(a.len > 0);
            try testing.expectEqualStrings(a, b);
            try testing.expectEqualStrings(comptime render.renderMarkdown(spec), comptime render.renderMarkdown(spec));
        }
    }
}

test "general help lists the usage lines in table order, the global flags and the notes" {
    const text = comptime render.generalHelp();
    try testing.expect(std.mem.startsWith(u8, text, "lasp - Language-Agnostic Structural Parser\n\nUsage:\n"));
    var from: usize = 0;
    inline for (table.command_specs) |spec| {
        if (!spec.global) {
            const at = std.mem.indexOfPos(u8, text, from, spec.usage) orelse return error.UsageMissing;
            from = at + spec.usage.len;
        }
    }
    try testing.expect(std.mem.indexOf(u8, text, "  lasp version\n  lasp help\n") != null);
    try testing.expect(std.mem.indexOf(u8, text, "\n\nFlags:\n  -V, --version  Print the version and exit\n  -h, --help     Print help and exit\n") != null);
    try testing.expect(std.mem.indexOf(u8, text, "lasp <command> --help") != null);
    try testing.expect(std.mem.indexOf(u8, text, "Stdin: use '-' as the file path to read source from standard input.") != null);
    try testing.expect(std.mem.indexOf(u8, text, "[blocks], [weights], [comments], and [[patterns.constraints]].\n") != null);
    // The general help lists no per-command flag row.
    try testing.expect(std.mem.indexOf(u8, text, "--grammar-dir <dir>  ") == null);
}
