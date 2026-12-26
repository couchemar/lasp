const std = @import("std");
const table = @import("command_table");

const testing = std.testing;

/// A valid command to break one rule at a time.
const good_flag: table.FlagSpec = .{
    .spellings = &.{ "--output", "-o" },
    .kind = .{ .value = .output_path },
    .value_name = "<path>",
    .summary = "Write the table to a file",
};
const good_switch: table.FlagSpec = .{
    .spellings = &.{"--jsonl"},
    .kind = .{ .flag = .jsonl },
    .summary = "Emit NDJSON",
};
const good_positional: table.PositionalSpec = .{
    .slot = .target_path,
    .missing = error.MissingFilePath,
    .name = "<file>",
    .summary = "Source file",
};

fn spec(flags: []const table.FlagSpec) table.CommandSpec {
    return .{
        .command = .calibrate,
        .name = "demo",
        .summary = "demonstrate",
        .usage = "lasp demo <file>",
        .positionals = &.{good_positional},
        .flags = flags,
    };
}

fn kindOf(s: table.CommandSpec) ?table.ProblemKind {
    return if (table.firstProblem(s)) |p| p.kind else null;
}

test "the real table has no authoring problem" {
    for (table.command_specs) |s| {
        try testing.expect(table.firstProblem(s) == null);
    }
}

test "a valid command passes" {
    try testing.expect(table.firstProblem(spec(&.{ good_flag, good_switch })) == null);
}

test "a visible row without a summary is a problem naming the first spelling" {
    var bad = good_flag;
    bad.summary = "";
    const p = table.firstProblem(spec(&.{bad})).?;
    try testing.expectEqual(table.ProblemKind.empty_summary, p.kind);
    try testing.expectEqualStrings("demo", p.command);
    try testing.expectEqualStrings("--output", p.what);
}

test "a summary with a newline or a bar, or past the limit, is a problem" {
    var bad = good_switch;
    bad.summary = "two\nlines";
    try testing.expectEqual(table.ProblemKind.bad_summary_text, kindOf(spec(&.{bad})).?);
    bad.summary = "a | b";
    try testing.expectEqual(table.ProblemKind.bad_summary_text, kindOf(spec(&.{bad})).?);
    bad.summary = "x" ** (table.max_summary_len + 1);
    try testing.expectEqual(table.ProblemKind.summary_too_long, kindOf(spec(&.{bad})).?);
    bad.summary = "x" ** table.max_summary_len;
    try testing.expect(kindOf(spec(&.{bad})) == null);
}

test "a value row needs a placeholder and a boolean row has none" {
    var no_name = good_flag;
    no_name.value_name = "";
    try testing.expectEqual(table.ProblemKind.missing_value_name, kindOf(spec(&.{no_name})).?);
    var stray = good_switch;
    stray.value_name = "<x>";
    try testing.expectEqual(table.ProblemKind.unexpected_value_name, kindOf(spec(&.{stray})).?);
}

test "hidden rows need no summary" {
    const reject: table.FlagSpec = .{ .spellings = &.{"--gone"}, .kind = .{ .reject = error.GrammarOnParseDir } };
    const version: table.FlagSpec = .{ .spellings = &.{ "--version", "-V" }, .kind = .version };
    try testing.expect(table.firstProblem(spec(&.{ reject, version })) == null);
    var forbidden = spec(&.{good_switch});
    forbidden.forbids = &.{.{ .slot = .jsonl, .err = error.NamesOnlyOnParseDir }};
    var unsummarized = good_switch;
    unsummarized.summary = "";
    forbidden.flags = &.{unsummarized};
    try testing.expect(table.firstProblem(forbidden) == null);
}

test "a command needs a summary and a usage line, a positional a name and a summary" {
    var s = spec(&.{good_flag});
    s.summary = "";
    try testing.expectEqual(table.ProblemKind.missing_command_summary, kindOf(s).?);
    s = spec(&.{good_flag});
    s.usage = "";
    try testing.expectEqual(table.ProblemKind.missing_usage, kindOf(s).?);
    s = spec(&.{good_flag});
    s.positionals = &.{.{ .slot = .target_path, .missing = error.MissingFilePath, .name = "", .summary = "x" }};
    try testing.expectEqual(table.ProblemKind.missing_positional_name, kindOf(s).?);
    s.positionals = &.{.{ .slot = .target_path, .missing = error.MissingFilePath, .name = "<f>", .summary = "" }};
    try testing.expectEqual(table.ProblemKind.empty_summary, kindOf(s).?);
}

test "a needs_grammar rule must name a flag the command accepts" {
    var s = spec(&.{good_switch});
    s.needs_grammar = &.{.{ .flag = "--jsonl", .fix = "x" }};
    try testing.expect(table.firstProblem(s) == null);
    s.needs_grammar = &.{.{ .flag = "--nope", .fix = "x" }};
    const p = table.firstProblem(s).?;
    try testing.expectEqual(table.ProblemKind.stale_needs_grammar, p.kind);
    try testing.expectEqualStrings("--nope", p.what);
}

test "a useless override repeats the shared summary" {
    try testing.expect(table.isUselessOverride(good_flag, good_flag.summary));
    try testing.expect(!table.isUselessOverride(good_flag, "Other text"));
}

test "every shared row is described once and the shared list names each flag once" {
    for (table.shared_rows, 0..) |a, i| {
        try testing.expect(a.summary.len > 0);
        for (table.shared_rows[i + 1 ..]) |b| {
            try testing.expect(!std.mem.eql(u8, a.spellings[0], b.spellings[0]));
        }
    }
}

test "a require row must name slots set by accepted flag rows" {
    const token_text_flag = table.FlagSpec{ .spellings = &.{"--token-text"}, .kind = .{ .flag = .token_text }, .summary = "t" };
    const tokens_flag = table.FlagSpec{ .spellings = &.{"--tokens"}, .kind = .{ .flag = .tokens }, .summary = "s" };
    var s = spec(&.{ token_text_flag, tokens_flag });
    s.requires = &.{.{ .slot = .token_text, .needs = .tokens, .err = error.TokenTextWithoutTokens }};
    try testing.expect(table.firstProblem(s) == null);

    var bad = spec(&.{token_text_flag});
    bad.requires = &.{.{ .slot = .token_text, .needs = .tokens, .err = error.TokenTextWithoutTokens }};
    const p = table.firstProblem(bad).?;
    try testing.expectEqual(table.ProblemKind.require_slot_unset, p.kind);
}

test "parse help lists --token-text and parse-dir does not" {
    const parse_spec = for (table.command_specs) |s| {
        if (s.command == .parse) break s;
    } else unreachable;
    const parse_dir_spec = for (table.command_specs) |s| {
        if (s.command == .parse_dir) break s;
    } else unreachable;
    var parse_has = false;
    for (parse_spec.flags) |f| {
        if (table.isVisibleFlag(parse_spec, f) and std.mem.eql(u8, table.longSpelling(f), "--token-text")) parse_has = true;
    }
    try testing.expect(parse_has);
    var dir_has = false;
    for (parse_dir_spec.flags) |f| {
        if (table.isVisibleFlag(parse_dir_spec, f) and std.mem.eql(u8, table.longSpelling(f), "--token-text")) dir_has = true;
    }
    try testing.expect(!dir_has);
}
