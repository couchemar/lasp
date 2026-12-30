const std = @import("std");
const testing = std.testing;
const args_mod = @import("args.zig");
const help_render = @import("help_render");
const line_render = @import("line_render.zig");
const minish = @import("minish");
const table = @import("command_table");

const CliError = args_mod.CliError;
const Command = args_mod.Command;
const ErrorDetail = args_mod.ErrorDetail;
const ParsedArgs = args_mod.ParsedArgs;
const command_specs = args_mod.command_specs;
const gen = minish.gen;
const formatCliError = args_mod.formatCliError;
const FlagSpec = table.FlagSpec;
const formatCliErrorDetail = args_mod.formatCliErrorDetail;
const parseArgsAlloc = args_mod.parseArgsAlloc;
const helpScan = args_mod.helpScan;
const isHelpFlag = args_mod.isHelpFlag;
const parseSubcommand = args_mod.parseSubcommand;
const helpText = args_mod.helpText;
const ignoredWithoutGrammar = args_mod.ignoredWithoutGrammar;
const parseArgs = @import("args_test_helpers.zig").parseArgs;
const scanFlags = args_mod.scanFlags;

test "parse command with file path" {
    const args = &[_][]const u8{ "parse", "file.zig" };
    const result = try parseArgs(args);
    try testing.expectEqual(result.command, .parse);
    try testing.expectEqualStrings(result.target_path, "file.zig");
    try testing.expect(result.grammar == null);
    try testing.expect(result.grammar == null);
}

test "parse-dir command with directory path" {
    const args = &[_][]const u8{ "parse-dir", "./src" };
    const result = try parseArgs(args);
    try testing.expectEqual(result.command, .parse_dir);
    try testing.expectEqualStrings(result.target_path, "./src");
}

test "parse with --grammar flag" {
    const args = &[_][]const u8{ "parse", "file.zig", "--grammar", "kw.txt" };
    const result = try parseArgs(args);
    try testing.expectEqualStrings(result.grammar.?.path(false).?, "kw.txt");
}

test "parse with -g short flag" {
    const args = &[_][]const u8{ "parse", "file.zig", "-g", "kw.txt" };
    const result = try parseArgs(args);
    try testing.expectEqualStrings(result.grammar.?.path(false).?, "kw.txt");
}

test "parse with --grammar-dir flag" {
    const args = &[_][]const u8{ "parse-dir", "./repo", "--grammar-dir", "grammars/" };
    const result = try parseArgs(args);
    try testing.expectEqualStrings(result.grammar.?.path(true).?, "grammars/");
}

test "no command returns NoCommand" {
    const args = &[_][]const u8{};
    const result = parseArgs(args);
    try testing.expectError(error.NoCommand, result);
}

test "unrecognized command returns UnrecognizedCommand" {
    const args = &[_][]const u8{ "tokenize", "file.zig" };
    const result = parseArgs(args);
    try testing.expectError(error.UnrecognizedCommand, result);
}

test "parse without file path returns MissingFilePath" {
    const args = &[_][]const u8{"parse"};
    const result = parseArgs(args);
    try testing.expectError(error.MissingFilePath, result);
}

test "calibrate: corpus path, --grammar-dir and -o" {
    const result = try parseArgs(&.{ "calibrate", "corpus", "--grammar-dir", "g", "-o", "out.toml" });
    try testing.expectEqual(Command.calibrate, result.command);
    try testing.expectEqualStrings("corpus", result.target_path);
    try testing.expectEqualStrings("g", result.grammar.?.path(true).?);
    try testing.expectEqualStrings("out.toml", result.output_path.?);
    const long = try parseArgs(&.{ "calibrate", "corpus", "--output", "o.toml" });
    try testing.expectEqualStrings("o.toml", long.output_path.?);
    try testing.expect(long.grammar == null);
}
test "calibrate: missing corpus path and rejected flags" {
    try testing.expectError(error.MissingCorpusPath, parseArgs(&.{"calibrate"}));
    try testing.expectError(error.UnrecognizedFlag, parseArgs(&.{ "calibrate", "c", "--jsonl" }));
    try testing.expectError(error.MissingFlagValue, parseArgs(&.{ "calibrate", "c", "-o" }));
}
test "calibrate --help returns help with calibrate topic" {
    const result = try parseArgs(&.{ "calibrate", "--help" });
    try testing.expect(result.help_topic == .calibrate);
    try testing.expect(std.mem.startsWith(u8, helpText(.calibrate), "lasp calibrate - "));
}
test "parse-dir without directory path returns MissingDirectoryPath" {
    const args = &[_][]const u8{"parse-dir"};
    const result = parseArgs(args);
    try testing.expectError(error.MissingDirectoryPath, result);
}

test "unrecognized flag returns UnrecognizedFlag" {
    const args = &[_][]const u8{ "parse", "file.zig", "--verbose" };
    const result = parseArgs(args);
    try testing.expectError(error.UnrecognizedFlag, result);
}

test "missing flag value returns MissingFlagValue" {
    const args = &[_][]const u8{ "parse", "file.zig", "--grammar" };
    const result = parseArgs(args);
    try testing.expectError(error.MissingFlagValue, result);
}

// Tests for new --node/-n and --names-only flags

test "parse with --node flag stores in node_filter" {
    const args = &[_][]const u8{ "parse", "file.zig", "--node", "function" };
    const result = try parseArgs(args);
    try testing.expectEqualStrings(result.node_filter.?, "function");
}

test "parse with -n short flag stores in node_filter" {
    const args = &[_][]const u8{ "parse", "file.zig", "-n", "call" };
    const result = try parseArgs(args);
    try testing.expectEqualStrings(result.node_filter.?, "call");
}

test "parse with --names-only flag sets names_only true" {
    const args = &[_][]const u8{ "parse", "file.zig", "--names-only" };
    const result = try parseArgs(args);
    try testing.expect(result.flags.names_only == true);
}

test "--node as last arg returns MissingFlagValue" {
    const args = &[_][]const u8{ "parse", "file.zig", "--node" };
    const result = parseArgs(args);
    try testing.expectError(error.MissingFlagValue, result);
}

test "-n as last arg returns MissingFlagValue" {
    const args = &[_][]const u8{ "parse", "file.zig", "-n" };
    const result = parseArgs(args);
    try testing.expectError(error.MissingFlagValue, result);
}

test "\"-\" accepted as valid target_path" {
    const args = &[_][]const u8{ "parse", "-" };
    const result = try parseArgs(args);
    try testing.expectEqualStrings(result.target_path, "-");
}

test "new flags combined with existing --grammar/-g flags" {
    const args = &[_][]const u8{ "parse", "file.zig", "-g", "grammars/zig.toml", "--node", "function", "--names-only" };
    const result = try parseArgs(args);
    try testing.expectEqualStrings(result.grammar.?.path(false).?, "grammars/zig.toml");
    try testing.expectEqualStrings(result.node_filter.?, "function");
    try testing.expect(result.flags.names_only == true);
}

// Tests for query command

test "query with selector + path + grammar" {
    const args = &[_][]const u8{ "query", "function[name=\"foo\"]", "file.zig", "-g", "grammars/zig.toml" };
    const result = try parseArgs(args);
    try testing.expectEqual(result.command, .query);
    try testing.expectEqualStrings(result.query_selector.?, "function[name=\"foo\"]");
    try testing.expectEqualStrings(result.target_path, "file.zig");
    try testing.expectEqualStrings(result.grammar.?.path(false).?, "grammars/zig.toml");
}

test "query missing selector returns MissingSelectorString" {
    const args = &[_][]const u8{"query"};
    const result = parseArgs(args);
    try testing.expectError(error.MissingSelectorString, result);
}

test "query missing path returns MissingFilePath" {
    const args = &[_][]const u8{ "query", "function" };
    const result = parseArgs(args);
    try testing.expectError(error.MissingFilePath, result);
}

test "query missing grammar value returns MissingFlagValue" {
    const args = &[_][]const u8{ "query", "function", "file.zig", "--grammar" };
    const result = parseArgs(args);
    try testing.expectError(error.MissingFlagValue, result);
}

test "query with --names-only" {
    const args = &[_][]const u8{ "query", "function", "file.zig", "-g", "grammar.toml", "--names-only" };
    const result = try parseArgs(args);
    try testing.expectEqual(result.command, .query);
    try testing.expectEqualStrings(result.query_selector.?, "function");
    try testing.expectEqualStrings(result.target_path, "file.zig");
    try testing.expectEqualStrings(result.grammar.?.path(false).?, "grammar.toml");
    try testing.expect(result.flags.names_only == true);
}

test "query with stdin pipe" {
    const args = &[_][]const u8{ "query", "*[confidence>0.5]", "-", "-g", "grammar.toml" };
    const result = try parseArgs(args);
    try testing.expectEqual(result.command, .query);
    try testing.expectEqualStrings(result.query_selector.?, "*[confidence>0.5]");
    try testing.expectEqualStrings(result.target_path, "-");
}

test "query unrecognized flag returns UnrecognizedFlag" {
    const args = &[_][]const u8{ "query", "function", "file.zig", "--bogus" };
    const result = parseArgs(args);
    try testing.expectError(error.UnrecognizedFlag, result);
}

// --- Property Tests ---

// Feature: phase1-tokenizer-cli, Property 1: Valid command parsing
test "property: valid command parsing" {
    const path_gen = gen.string(.{ .min_len = 1, .max_len = 64, .charset = .alphanumeric });

    // Test "parse" command with random paths
    try minish.check(testing.allocator, path_gen, struct {
        fn prop(path: []const u8) !void {
            const args = &[_][]const u8{ "parse", path };
            const result = try parseArgs(args);
            try testing.expectEqual(result.command, .parse);
            try testing.expectEqualStrings(result.target_path, path);
        }
    }.prop, .{ .num_runs = 100 });

    // Test "parse-dir" command with random paths
    try minish.check(testing.allocator, path_gen, struct {
        fn prop(path: []const u8) !void {
            const args = &[_][]const u8{ "parse-dir", path };
            const result = try parseArgs(args);
            try testing.expectEqual(result.command, .parse_dir);
            try testing.expectEqualStrings(result.target_path, path);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase1-tokenizer-cli, Property 2: Valid flag parsing
test "property: valid flag parsing" {
    const path_gen = gen.string(.{ .min_len = 1, .max_len = 64, .charset = .alphanumeric });

    // --grammar flag
    try minish.check(testing.allocator, path_gen, struct {
        fn prop(grammar_path: []const u8) !void {
            const args = &[_][]const u8{ "parse", "file.zig", "--grammar", grammar_path };
            const result = try parseArgs(args);
            try testing.expectEqualStrings(result.grammar.?.path(false).?, grammar_path);
            try testing.expect(result.grammar.?.path(true) == null);
        }
    }.prop, .{ .num_runs = 100 });

    // -g short flag
    try minish.check(testing.allocator, path_gen, struct {
        fn prop(grammar_path: []const u8) !void {
            const args = &[_][]const u8{ "parse", "file.zig", "-g", grammar_path };
            const result = try parseArgs(args);
            try testing.expectEqualStrings(result.grammar.?.path(false).?, grammar_path);
        }
    }.prop, .{ .num_runs = 100 });

    // --grammar-dir flag
    try minish.check(testing.allocator, path_gen, struct {
        fn prop(grammar_dir: []const u8) !void {
            const args = &[_][]const u8{ "parse-dir", "./repo", "--grammar-dir", grammar_dir };
            const result = try parseArgs(args);
            try testing.expectEqualStrings(result.grammar.?.path(true).?, grammar_dir);
            try testing.expect(result.grammar.?.path(false) == null);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: phase1-tokenizer-cli, Property 3: Invalid CLI input rejection
test "property: invalid CLI input rejection" {
    const str_gen = gen.string(.{ .min_len = 1, .max_len = 32, .charset = .alphanumeric });

    try minish.check(testing.allocator, str_gen, struct {
        fn prop(cmd: []const u8) !void {
            // Skip if the random string happens to be a valid command
            if (std.mem.eql(u8, cmd, "parse") or std.mem.eql(u8, cmd, "parse-dir") or std.mem.eql(u8, cmd, "query") or std.mem.eql(u8, cmd, "version")) return;

            const args = &[_][]const u8{ cmd, "some/path" };
            const result = parseArgs(args);
            try testing.expectError(error.UnrecognizedCommand, result);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: composable-cli-primitives, Property 1: New flag parsing round-trip
test "property: new flag parsing round-trip" {
    const node_filter_gen = gen.string(.{ .min_len = 1, .max_len = 32, .charset = .alphanumeric });

    // Test --node flag with random node filter values
    try minish.check(testing.allocator, node_filter_gen, struct {
        fn prop(node_filter: []const u8) !void {
            const args = &[_][]const u8{ "parse", "file.zig", "--node", node_filter };
            const result = try parseArgs(args);
            try testing.expectEqualStrings(result.node_filter.?, node_filter);
            try testing.expect(result.flags.names_only == false);
        }
    }.prop, .{ .num_runs = 100 });

    // Test -n short flag produces identical results to --node
    try minish.check(testing.allocator, node_filter_gen, struct {
        fn prop(node_filter: []const u8) !void {
            const args_long = &[_][]const u8{ "parse", "file.zig", "--node", node_filter };
            const args_short = &[_][]const u8{ "parse", "file.zig", "-n", node_filter };
            const result_long = try parseArgs(args_long);
            const result_short = try parseArgs(args_short);
            try testing.expectEqualStrings(result_long.node_filter.?, result_short.node_filter.?);
        }
    }.prop, .{ .num_runs = 100 });

    // Test --names-only flag (always true when present, so just verify it works)
    {
        const args = &[_][]const u8{ "parse", "file.zig", "--names-only" };
        const result = try parseArgs(args);
        try testing.expect(result.flags.names_only == true);
        try testing.expect(result.node_filter == null);
    }

    // Test combined --node and --names-only
    try minish.check(testing.allocator, node_filter_gen, struct {
        fn prop(node_filter: []const u8) !void {
            const args = &[_][]const u8{ "parse", "file.zig", "--node", node_filter, "--names-only" };
            const result = try parseArgs(args);
            try testing.expectEqualStrings(result.node_filter.?, node_filter);
            try testing.expect(result.flags.names_only == true);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: composable-cli-primitives, Property 2: Flag order independence
test "property: flag order independence" {
    // Test that --grammar, --node, --names-only can appear in any order
    const grammar_path = "grammars/zig.toml";
    const node_filter = "function";

    // All permutations of flags
    const perm1 = &[_][]const u8{ "parse", "file.zig", "--grammar", grammar_path, "--node", node_filter, "--names-only" };
    const perm2 = &[_][]const u8{ "parse", "file.zig", "--node", node_filter, "--grammar", grammar_path, "--names-only" };
    const perm3 = &[_][]const u8{ "parse", "file.zig", "--names-only", "--grammar", grammar_path, "--node", node_filter };
    const perm4 = &[_][]const u8{ "parse", "file.zig", "--node", node_filter, "--names-only", "--grammar", grammar_path };
    const perm5 = &[_][]const u8{ "parse", "file.zig", "--names-only", "--node", node_filter, "--grammar", grammar_path };
    const perm6 = &[_][]const u8{ "parse", "file.zig", "--grammar", grammar_path, "--names-only", "--node", node_filter };

    const r1 = try parseArgs(perm1);
    const r2 = try parseArgs(perm2);
    const r3 = try parseArgs(perm3);
    const r4 = try parseArgs(perm4);
    const r5 = try parseArgs(perm5);
    const r6 = try parseArgs(perm6);

    // All should have identical values
    try testing.expectEqualStrings(r1.grammar.?.path(false).?, r2.grammar.?.path(false).?);
    try testing.expectEqualStrings(r1.grammar.?.path(false).?, r3.grammar.?.path(false).?);
    try testing.expectEqualStrings(r1.grammar.?.path(false).?, r4.grammar.?.path(false).?);
    try testing.expectEqualStrings(r1.grammar.?.path(false).?, r5.grammar.?.path(false).?);
    try testing.expectEqualStrings(r1.grammar.?.path(false).?, r6.grammar.?.path(false).?);

    try testing.expectEqualStrings(r1.node_filter.?, r2.node_filter.?);
    try testing.expectEqualStrings(r1.node_filter.?, r3.node_filter.?);
    try testing.expectEqualStrings(r1.node_filter.?, r4.node_filter.?);
    try testing.expectEqualStrings(r1.node_filter.?, r5.node_filter.?);
    try testing.expectEqualStrings(r1.node_filter.?, r6.node_filter.?);

    try testing.expect(r1.flags.names_only == r2.flags.names_only);
    try testing.expect(r1.flags.names_only == r3.flags.names_only);
    try testing.expect(r1.flags.names_only == r4.flags.names_only);
    try testing.expect(r1.flags.names_only == r5.flags.names_only);
    try testing.expect(r1.flags.names_only == r6.flags.names_only);
}

// --- Version Command Tests ---

test "--version flag returns version command" {
    const args = &[_][]const u8{"--version"};
    const result = try parseArgs(args);
    try testing.expectEqual(result.command, .version);
}

test "-V short flag returns version command" {
    const args = &[_][]const u8{"-V"};
    const result = try parseArgs(args);
    try testing.expectEqual(result.command, .version);
}

test "version subcommand returns version command" {
    const args = &[_][]const u8{"version"};
    const result = try parseArgs(args);
    try testing.expectEqual(result.command, .version);
}

test "--version accepted among parse flags" {
    const args = &[_][]const u8{ "parse", "file.zig", "-g", "grammar.toml", "--version" };
    const result = try parseArgs(args);
    try testing.expectEqual(result.command, .version);
}

test "--version accepted among query flags" {
    const args = &[_][]const u8{ "query", "function", "file.zig", "-V" };
    const result = try parseArgs(args);
    try testing.expectEqual(result.command, .version);
}

// --- Help Command Tests ---

test "lasp help command returns help with no topic" {
    const args = &[_][]const u8{"help"};
    const result = try parseArgs(args);
    try testing.expectEqual(result.command, .help);
    try testing.expect(result.help_topic == null);
}

test "lone -h flag returns help with no topic" {
    const args = &[_][]const u8{"-h"};
    const result = try parseArgs(args);
    try testing.expectEqual(result.command, .help);
    try testing.expect(result.help_topic == null);
}

test "lone --help flag returns help with no topic" {
    const args = &[_][]const u8{"--help"};
    const result = try parseArgs(args);
    try testing.expectEqual(result.command, .help);
    try testing.expect(result.help_topic == null);
}

test "parse --help returns help with parse topic" {
    const args = &[_][]const u8{ "parse", "--help" };
    const result = try parseArgs(args);
    try testing.expectEqual(result.command, .help);
    try testing.expect(result.help_topic == .parse);
}

test "query --help returns help with query topic" {
    const args = &[_][]const u8{ "query", "--help" };
    const result = try parseArgs(args);
    try testing.expectEqual(result.command, .help);
    try testing.expect(result.help_topic == .query);
}

test "parse-dir --help returns help with parse_dir topic" {
    const args = &[_][]const u8{ "parse-dir", "--help" };
    const result = try parseArgs(args);
    try testing.expectEqual(result.command, .help);
    try testing.expect(result.help_topic == .parse_dir);
}

test "help flag after other flags returns correct topic" {
    const args = &[_][]const u8{ "parse", "file.zig", "-g", "grammar.toml", "--help" };
    const result = try parseArgs(args);
    try testing.expectEqual(result.command, .help);
    try testing.expect(result.help_topic == .parse);
}

test "both flags --help --version returns help (help wins)" {
    const args = &[_][]const u8{ "--help", "--version" };
    const result = try parseArgs(args);
    try testing.expectEqual(result.command, .help);
    try testing.expect(result.help_topic == null);
}

test "both flags --version --help returns help (help wins)" {
    const args = &[_][]const u8{ "--version", "--help" };
    const result = try parseArgs(args);
    try testing.expectEqual(result.command, .help);
    try testing.expect(result.help_topic == null);
}

test "parseArgs with empty array returns NoCommand" {
    const args = &[_][]const u8{};
    const result = parseArgs(args);
    try testing.expectError(error.NoCommand, result);
}

test "formatCliError for NoCommand returns general help text" {
    const error_text = formatCliError(error.NoCommand);
    try testing.expectEqualStrings(error_text, helpText(null));
}

test "isHelpFlag recognizes --help and -h" {
    try testing.expect(isHelpFlag("--help") == true);
    try testing.expect(isHelpFlag("-h") == true);
    try testing.expect(isHelpFlag("help") == false);
    try testing.expect(isHelpFlag("--version") == false);
    try testing.expect(isHelpFlag("parse") == false);
    try testing.expect(isHelpFlag("") == false);
}

test "helpScan detects help flags in array" {
    try testing.expect(helpScan(&.{"--help"}) == true);
    try testing.expect(helpScan(&.{"-h"}) == true);
    try testing.expect(helpScan(&.{ "parse", "--help" }) == true);
    try testing.expect(helpScan(&.{ "parse", "file.zig", "-h", "-g", "grammar.toml" }) == true);
    try testing.expect(helpScan(&.{ "parse", "file.zig" }) == false);
    try testing.expect(helpScan(&.{"--version"}) == false);
    try testing.expect(helpScan(&.{}) == false);
}

test "parseSubcommand maps subcommands correctly" {
    try testing.expect(parseSubcommand("parse") == .parse);
    try testing.expect(parseSubcommand("parse-dir") == .parse_dir);
    try testing.expect(parseSubcommand("query") == .query);
    try testing.expect(parseSubcommand("help") == null);
    try testing.expect(parseSubcommand("version") == null);
    try testing.expect(parseSubcommand("--help") == null);
    try testing.expect(parseSubcommand("foo") == null);
    try testing.expect(parseSubcommand("") == null);
}

// --- Help Text Content Assertion Tests ---

test "general help contains all command names" {
    const help = helpText(null);
    try testing.expect(std.mem.indexOf(u8, help, "parse") != null);
    try testing.expect(std.mem.indexOf(u8, help, "parse-dir") != null);
    try testing.expect(std.mem.indexOf(u8, help, "query") != null);
    try testing.expect(std.mem.indexOf(u8, help, "version") != null);
    try testing.expect(std.mem.indexOf(u8, help, "help") != null);
}

test "general help contains the usage flag spellings and the global flags" {
    const help = helpText(null);
    // -g/--grammar flags
    try testing.expect(std.mem.indexOf(u8, help, "-g") != null);
    try testing.expect(std.mem.indexOf(u8, help, "--grammar") != null);
    // --grammar-dir flag
    try testing.expect(std.mem.indexOf(u8, help, "--grammar-dir") != null);
    // -n (the per-command flag lists are in `lasp <command> --help`)
    try testing.expect(std.mem.indexOf(u8, help, "-n") != null);
    // --names-only flag
    try testing.expect(std.mem.indexOf(u8, help, "--names-only") != null);
    // -V/--version flags
    try testing.expect(std.mem.indexOf(u8, help, "-V") != null);
    try testing.expect(std.mem.indexOf(u8, help, "--version") != null);
    // -h/--help flags
    try testing.expect(std.mem.indexOf(u8, help, "-h") != null);
    try testing.expect(std.mem.indexOf(u8, help, "--help") != null);
}

test "general help contains stdin '-' note" {
    const help = helpText(null);
    try testing.expect(std.mem.indexOf(u8, help, "Stdin:") != null);
    try testing.expect(std.mem.indexOf(u8, help, "'-'") != null);
}

test "general help contains all grammar section tokens" {
    const help = helpText(null);
    try testing.expect(std.mem.indexOf(u8, help, "[language]") != null);
    try testing.expect(std.mem.indexOf(u8, help, "[keywords]") != null);
    try testing.expect(std.mem.indexOf(u8, help, "[[patterns]]") != null);
    try testing.expect(std.mem.indexOf(u8, help, "[blocks]") != null);
    try testing.expect(std.mem.indexOf(u8, help, "[weights]") != null);
    try testing.expect(std.mem.indexOf(u8, help, "[comments]") != null);
    try testing.expect(std.mem.indexOf(u8, help, "[[patterns.constraints]]") != null);
}

test "query help mentions selector argument and -g flag" {
    const help = helpText(.query);
    try testing.expect(std.mem.indexOf(u8, help, "<selector>") != null);
    try testing.expect(std.mem.indexOf(u8, help, "-g") != null);
    try testing.expect(std.mem.indexOf(u8, help, "--grammar") != null);
}

test "parse help mentions -n/--node and --names-only flags" {
    const help = helpText(.parse);
    try testing.expect(std.mem.indexOf(u8, help, "-n") != null);
    try testing.expect(std.mem.indexOf(u8, help, "--node") != null);
    try testing.expect(std.mem.indexOf(u8, help, "--names-only") != null);
}

test "parse-dir help mentions --grammar-dir flag" {
    const help = helpText(.parse_dir);
    try testing.expect(std.mem.indexOf(u8, help, "--grammar-dir") != null);
}

test "helpText returns the rendered text of each topic" {
    try testing.expectEqualStrings(comptime help_render.generalHelp(), helpText(null));
    inline for (command_specs) |s| {
        const want = if (s.global) comptime help_render.generalHelp() else comptime help_render.commandHelp(s);
        try testing.expectEqualStrings(want, helpText(s.command));
    }
}

test "helpText function edge cases" {
    // Verify that all Command enum values are handled
    const commands = std.enums.values(Command);
    for (commands) |cmd| {
        _ = helpText(cmd); // Should not crash
    }

    // Verify null returns general help (already tested above)
    const null_help = helpText(null);
    try testing.expect(std.mem.eql(u8, null_help, comptime help_render.generalHelp()));
}

// --- CLI Help Text Property Tests ---

// Feature: cli-help-text, Property 1: Help flag short-circuits to the help command
test "property: help flag short-circuits to the help command" {
    const string_gen = gen.string(.{ .min_len = 1, .max_len = 16, .charset = .alphanumeric });

    try minish.check(testing.allocator, string_gen, struct {
        fn prop(random_string: []const u8) !void {
            // Generate a random position for help flag (0-2)
            // Use a deterministic hash of the string to choose position
            var hash: u32 = 0;
            for (random_string) |c| {
                hash = hash *% 31 + @as(u32, c);
            }
            const help_pos = hash % 3; // 0, 1, or 2

            // Choose which help flag to use
            const use_long_help = (hash >> 8) % 2 == 0;
            const help_flag = if (use_long_help) "--help" else "-h";

            // Build args array with help flag at chosen position
            var args_buf: [4][]const u8 = undefined;
            var args_len: usize = 0;

            // Add some dummy tokens
            const dummy1 = "dummy1";
            const dummy2 = "dummy2";

            switch (help_pos) {
                0 => {
                    args_buf[0] = help_flag;
                    args_buf[1] = dummy1;
                    args_buf[2] = dummy2;
                    args_len = 3;
                },
                1 => {
                    args_buf[0] = dummy1;
                    args_buf[1] = help_flag;
                    args_buf[2] = dummy2;
                    args_len = 3;
                },
                2 => {
                    args_buf[0] = dummy1;
                    args_buf[1] = dummy2;
                    args_buf[2] = help_flag;
                    args_len = 3;
                },
                else => unreachable,
            }

            const args = args_buf[0..args_len];
            if (help_pos == 0) {
                const result = try parseArgs(args);
                try testing.expectEqual(result.command, .help);
            } else {
                // An unknown command token is rejected even with --help.
                try testing.expectError(error.UnrecognizedCommand, parseArgs(args));
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: cli-help-text, Property 2: Per-subcommand help routing
test "property: per-subcommand help routing" {
    const subcommand_gen = gen.string(.{ .min_len = 1, .max_len = 16, .charset = .alphanumeric });

    try minish.check(testing.allocator, subcommand_gen, struct {
        fn prop(random_string: []const u8) !void {
            // Map random string to one of the subcommands
            var hash: u32 = 0;
            for (random_string) |c| {
                hash = hash *% 31 + @as(u32, c);
            }

            const subcommands = [_][]const u8{ "parse", "parse-dir", "query" };
            const sub_idx = hash % subcommands.len;
            const subcommand = subcommands[sub_idx];

            // Choose which help flag to use
            const use_long_help = (hash >> 8) % 2 == 0;
            const help_flag = if (use_long_help) "--help" else "-h";

            // Build args: subcommand followed by help flag
            const args = &[_][]const u8{ subcommand, help_flag };

            // Parse and verify
            const result = try parseArgs(args);
            try testing.expectEqual(result.command, .help);

            // Check help_topic matches subcommand
            const expected_topic = switch (sub_idx) {
                0 => Command.parse,
                1 => Command.parse_dir,
                2 => Command.query,
                else => unreachable,
            };
            try testing.expect(result.help_topic == expected_topic);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: cli-help-text, Property 3: Help takes precedence over version
test "property: help takes precedence over version" {
    const string_gen = gen.string(.{ .min_len = 1, .max_len = 16, .charset = .alphanumeric });

    try minish.check(testing.allocator, string_gen, struct {
        fn prop(random_string: []const u8) !void {
            // Use hash to determine flag choices and order
            var hash: u32 = 0;
            for (random_string) |c| {
                hash = hash *% 31 + @as(u32, c);
            }

            // Choose flag types
            const use_long_help = (hash >> 8) % 2 == 0;
            const use_long_version = (hash >> 9) % 2 == 0;
            const help_first = (hash >> 10) % 2 == 0;

            const help_flag = if (use_long_help) "--help" else "-h";
            const version_flag = if (use_long_version) "--version" else "-V";

            // Build args with both flags
            const args = if (help_first)
                &[_][]const u8{ help_flag, version_flag }
            else
                &[_][]const u8{ version_flag, help_flag };

            // Parse and verify help takes precedence
            const result = try parseArgs(args);
            try testing.expectEqual(result.command, .help);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: cli-help-text, Property 4: Non-subcommand help requests yield general help
test "property: non-subcommand help requests yield general help" {
    const string_gen = gen.string(.{ .min_len = 1, .max_len = 16, .charset = .alphanumeric });

    try minish.check(testing.allocator, string_gen, struct {
        fn prop(random_string: []const u8) !void {
            // Use hash to determine type of help request
            var hash: u32 = 0;
            for (random_string) |c| {
                hash = hash *% 31 + @as(u32, c);
            }

            const request_type = hash % 3; // 0, 1, or 2

            const args = switch (request_type) {
                0 => &[_][]const u8{"--help"},
                1 => &[_][]const u8{"-h"},
                2 => &[_][]const u8{"help"},
                else => unreachable,
            };

            // Parse and verify
            const result = try parseArgs(args);
            try testing.expectEqual(result.command, .help);
            try testing.expect(result.help_topic == null);
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: cli-help-text, Property 5: Non-help parsing is preserved
test "property: non-help parsing is preserved" {
    const string_gen = gen.string(.{ .min_len = 1, .max_len = 16, .charset = .alphanumeric });

    try minish.check(testing.allocator, string_gen, struct {
        fn prop(random_string: []const u8) !void {
            // Use hash to generate different argument patterns
            var hash: u32 = 0;
            for (random_string) |c| {
                hash = hash *% 31 + @as(u32, c);
            }

            // Generate different argument patterns that don't contain help flags
            // and don't start with "help"
            const pattern = hash % 4;

            switch (pattern) {
                0 => {
                    // Empty args -> NoCommand error
                    const args = &[_][]const u8{};
                    const result = parseArgs(args);
                    try testing.expectError(error.NoCommand, result);
                },
                1 => {
                    // Valid parse command
                    const args = &[_][]const u8{ "parse", "file.zig" };
                    const result = try parseArgs(args);
                    try testing.expectEqual(result.command, .parse);
                    try testing.expect(result.help_topic == null);
                },
                2 => {
                    // Valid parse-dir command
                    const args = &[_][]const u8{ "parse-dir", "src/" };
                    const result = try parseArgs(args);
                    try testing.expectEqual(result.command, .parse_dir);
                    try testing.expect(result.help_topic == null);
                },
                3 => {
                    // Valid query command
                    const args = &[_][]const u8{ "query", "function", "file.zig", "-g", "grammar.toml" };
                    const result = try parseArgs(args);
                    try testing.expectEqual(result.command, .query);
                    try testing.expect(result.help_topic == null);
                },
                else => unreachable,
            }
        }
    }.prop, .{ .num_runs = 100 });
}

// Feature: same-type-pattern-union, Requirement 7.3: union semantics add no new CLI flag.
test "--union style flags are unrecognized" {
    const parse_args = &[_][]const u8{ "parse", "file.zig", "--union" };
    try testing.expectError(error.UnrecognizedFlag, parseArgs(parse_args));
    const query_args = &[_][]const u8{ "query", "function", "file.zig", "-g", "grammar.toml", "--union" };
    try testing.expectError(error.UnrecognizedFlag, parseArgs(query_args));
}

// Feature: competing-candidate-emission, Unit: flag parsing
// **Validates: Requirements 1.1, 1.5, 6.2, 8.2**
test "--alternatives sets flag on parse" {
    const args = &[_][]const u8{ "parse", "file.zig", "--alternatives" };
    const result = try parseArgs(args);
    try testing.expect(result.flags.alternatives);
}

test "--alternatives=value is unrecognized" {
    const args = &[_][]const u8{ "parse", "file.zig", "--alternatives=5" };
    try testing.expectError(error.UnrecognizedFlag, parseArgs(args));
}

test "--alternatives on query is rejected" {
    const args = &[_][]const u8{ "query", "function", "file.zig", "-g", "g.toml", "--alternatives" };
    try testing.expectError(error.AlternativesOnQuery, parseArgs(args));
}

test "--alternatives composes with other flags" {
    const args = &[_][]const u8{ "parse", "file.zig", "-g", "g.toml", "--node", "function", "--jsonl", "--alternatives" };
    const result = try parseArgs(args);
    try testing.expect(result.flags.alternatives);
    try testing.expect(result.flags.jsonl);
    try testing.expectEqualStrings("function", result.node_filter.?);
    // Line output prints no alternatives, so the combination is rejected.
    try testing.expectError(error.AlternativesWithLineOutput, parseArgs(&.{ "parse", "file.zig", "-g", "g.toml", "--names-only", "--alternatives" }));
}

test "formatCliError: AlternativesOnQuery message" {
    try testing.expectEqualStrings("--alternatives is supported on the parse command only", formatCliError(error.AlternativesOnQuery));
}

// Feature: grammar-projected-resemblance, Unit: flag parsing
// **Validates: Requirement 5.2**
test "--resemble sets flag on parse" {
    const args = &[_][]const u8{ "parse", "file.zig", "--resemble" };
    const result = try parseArgs(args);
    try testing.expect(result.flags.resemble);
}

test "--resemble on query is rejected" {
    const args = &[_][]const u8{ "query", "function", "file.zig", "-g", "g.toml", "--resemble" };
    try testing.expectError(error.ResembleOnQuery, parseArgs(args));
}

test "--resemble composes with -g and --node" {
    const args = &[_][]const u8{ "parse", "file.zig", "-g", "g.toml", "--node", "function", "--resemble" };
    const result = try parseArgs(args);
    try testing.expect(result.flags.resemble);
    try testing.expectEqualStrings("function", result.node_filter.?);
    try testing.expectEqualStrings("g.toml", result.grammar.?.path(false).?);
}

test "formatCliError: ResembleOnQuery message" {
    try testing.expectEqualStrings("--resemble is supported on the parse command only", formatCliError(error.ResembleOnQuery));
}

test "help text mentions --resemble" {
    try testing.expect(std.mem.indexOf(u8, helpText(.parse), "--resemble") != null);
    try testing.expect(std.mem.indexOf(u8, helpText(.parse_dir), "--resemble") != null);
}

// --- `--jsonl` flag tests (Spec: ndjson-output) ---

test "--jsonl sets jsonl on parse" {
    const args = &[_][]const u8{ "parse", "file.zig", "--jsonl" };
    const result = try parseArgs(args);
    try testing.expect(result.flags.jsonl);
    try testing.expect(!result.flags.names_only);
}

test "--jsonl accepted order-independently on parse-dir and query" {
    const r1 = try parseArgs(&.{ "parse-dir", "src", "--grammar-dir", "g", "--jsonl" });
    try testing.expect(r1.flags.jsonl);
    const r2 = try parseArgs(&.{ "query", "function", "file.zig", "-g", "g.toml", "--jsonl" });
    try testing.expect(r2.flags.jsonl);
    const r3 = try parseArgs(&.{ "parse", "file.zig", "--node", "fn", "--jsonl", "-g", "g.toml" });
    try testing.expect(r3.flags.jsonl);
}

test "--jsonl with --names-only is a usage error on all output commands" {
    try testing.expectError(error.JsonlWithNamesOnly, parseArgs(&.{ "parse", "file.zig", "--jsonl", "--names-only" }));
    try testing.expectError(error.JsonlWithNamesOnly, parseArgs(&.{ "parse", "file.zig", "--names-only", "--jsonl" }));
    try testing.expectError(error.JsonlWithNamesOnly, parseArgs(&.{ "parse-dir", "src", "--jsonl", "--names-only" }));
    try testing.expectError(error.JsonlWithNamesOnly, parseArgs(&.{ "query", "function", "file.zig", "-g", "g.toml", "--jsonl", "--names-only" }));
    try testing.expectError(error.JsonlWithNamesOnly, parseArgs(&.{ "query", "function", "file.zig", "-g", "g.toml", "--names-only", "--jsonl" }));
}

test "--jsonl on version/help is a usage error" {
    try testing.expectError(error.JsonlOnNonOutputCommand, parseArgs(&.{ "help", "--jsonl" }));
    try testing.expectError(error.JsonlOnNonOutputCommand, parseArgs(&.{ "version", "--jsonl" }));
    try testing.expectError(error.JsonlOnNonOutputCommand, parseArgs(&.{ "--jsonl", "--help" }));
    try testing.expectError(error.JsonlOnNonOutputCommand, parseArgs(&.{ "--jsonl", "--version" }));
    try testing.expectError(error.JsonlOnNonOutputCommand, parseArgs(&.{ "parse", "file.zig", "--version", "--jsonl" }));
    try testing.expectError(error.JsonlOnNonOutputCommand, parseArgs(&.{ "query", "function", "file.zig", "-g", "g.toml", "--jsonl", "-V" }));
}

test "formatCliError: jsonl messages" {
    try testing.expectEqualStrings("--jsonl and --names-only are mutually exclusive", formatCliError(error.JsonlWithNamesOnly));
    try testing.expectEqualStrings("--jsonl is only supported on parse, parse-dir, and query commands", formatCliError(error.JsonlOnNonOutputCommand));
}

test "help texts mention --jsonl" {
    try testing.expect(std.mem.indexOf(u8, helpText(null), "--jsonl") != null);
    try testing.expect(std.mem.indexOf(u8, helpText(.parse), "--jsonl") != null);
    try testing.expect(std.mem.indexOf(u8, helpText(.parse_dir), "--jsonl") != null);
    try testing.expect(std.mem.indexOf(u8, helpText(.query), "--jsonl") != null);
}

// Feature: ndjson-output, Property 7: jsonl plus names-only is a usage error
test "property: jsonl plus names-only is a usage error (order-independent)" {
    const tuple_gen = gen.tuple3(u8, u8, u16, gen.intRange(u8, 0, 5), gen.intRange(u8, 0, 5), gen.intRange(u16, 0, 1000));
    try minish.check(testing.allocator, tuple_gen, struct {
        fn prop(vals: struct { u8, u8, u16 }) !void {
            const cmds = [_][]const u8{ "parse", "parse-dir", "query" };
            const cmd = cmds[vals[2] % 3];
            const pre = switch (cmd[0]) {
                'p' => if (std.mem.eql(u8, cmd, "parse-dir")) &[_][]const u8{ cmd, "src" } else &[_][]const u8{ cmd, "f.zig" },
                else => &[_][]const u8{ cmd, "function", "f.zig" },
            };
            var buf: [6][]const u8 = undefined;
            var args_len: usize = 0;
            for (pre) |p| {
                buf[args_len] = p;
                args_len += 1;
            }
            if (vals[0] % 2 == 0) {
                buf[args_len] = "--jsonl";
                args_len += 1;
                buf[args_len] = "--names-only";
                args_len += 1;
            } else {
                buf[args_len] = "--names-only";
                args_len += 1;
                buf[args_len] = "--jsonl";
                args_len += 1;
            }
            _ = vals[1];
            const result = parseArgs(buf[0..args_len]);
            try testing.expectError(error.JsonlWithNamesOnly, result);
        }
    }.prop, .{ .num_runs = 100 });
}
test "--names-only is accepted on parse and query, rejected on parse-dir" {
    try testing.expect((try parseArgs(&.{ "parse", "file.zig", "--names-only" })).flags.names_only);
    try testing.expect((try parseArgs(&.{ "query", "function", "file.zig", "-g", "g.toml", "--names-only" })).flags.names_only);
    try testing.expectError(error.NamesOnlyOnParseDir, parseArgs(&.{ "parse-dir", "src", "--names-only" }));
    try testing.expectError(error.NamesOnlyOnParseDir, parseArgs(&.{ "parse-dir", "src", "--grammar-dir", "g", "--names-only" }));
}
test "formatCliError: NamesOnlyOnParseDir message" {
    try testing.expectEqualStrings("--names-only is not supported on parse-dir", formatCliError(error.NamesOnlyOnParseDir));
}

test "enclosing: positionals and flags" {
    const parsed = try parseArgs(&.{ "enclosing", "file.zig", "12", "-g", "g.toml", "--all", "--node", "function" });
    try testing.expect(parsed.command == .enclosing);
    try testing.expectEqualStrings("file.zig", parsed.target_path);
    try testing.expectEqualStrings("12", parsed.line_text.?);
    try testing.expect(parsed.flags.list_all);
    try testing.expectEqualStrings("function", parsed.node_filter.?);
}

test "enclosing: flags in any order after the two positionals; flags first are rejected as on query" {
    const a = try parseArgs(&.{ "enclosing", "f.zig", "3", "--all", "-n", "function", "-g", "g.toml", "--names-only" });
    const b = try parseArgs(&.{ "enclosing", "f.zig", "3", "--names-only", "-g", "g.toml", "-n", "function", "--all" });
    for ([_]ParsedArgs{ a, b }) |p| {
        try testing.expectEqualStrings("f.zig", p.target_path);
        try testing.expectEqualStrings("3", p.line_text.?);
        try testing.expectEqualStrings("g.toml", p.grammar.?.path(false).?);
        try testing.expectEqualStrings("function", p.node_filter.?);
        try testing.expect(p.flags.list_all);
        try testing.expect(p.flags.names_only);
    }
    try testing.expectError(error.UnrecognizedFlag, parseArgs(&.{ "enclosing", "-g", "g.toml", "f.zig", "3" }));
    try testing.expectError(error.UnrecognizedFlag, parseArgs(&.{ "enclosing", "f.zig", "-g", "g.toml", "3" }));
    try testing.expectError(error.UnrecognizedFlag, parseArgs(&.{ "query", "-g", "g.toml", "function", "f.zig" }));
}
test "enclosing: missing positionals and reused rejections" {
    try testing.expectError(error.MissingFilePath, parseArgs(&.{"enclosing"}));
    try testing.expectError(error.MissingLineNumber, parseArgs(&.{ "enclosing", "file.zig" }));
    try testing.expectError(error.AlternativesOnQuery, parseArgs(&.{ "enclosing", "f", "1", "-g", "g", "--alternatives" }));
    try testing.expectError(error.ResembleOnQuery, parseArgs(&.{ "enclosing", "f", "1", "-g", "g", "--resemble" }));
    try testing.expectError(error.JsonlWithNamesOnly, parseArgs(&.{ "enclosing", "f", "1", "-g", "g", "--jsonl", "--names-only" }));
}

test "enclosing: help topic and message" {
    try testing.expect(parseSubcommand("enclosing") == .enclosing);
    try testing.expect(std.mem.startsWith(u8, helpText(.enclosing), "lasp enclosing - "));
    try testing.expectEqualStrings("enclosing command requires a line number", formatCliError(error.MissingLineNumber));
}

test "command_specs: every command has one spec and names round-trip" {
    for (command_specs) |s| {
        if (s.global) {
            try testing.expect((try parseArgs(&.{s.name})).command == s.command);
            for (s.aliases) |a| try testing.expect((try parseArgs(&.{a})).command == s.command);
            try testing.expect(parseSubcommand(s.name) == null);
        } else {
            try testing.expect(parseSubcommand(s.name) == s.command);
            try testing.expect((try parseArgs(&.{ s.name, "--help" })).help_topic == s.command);
            for (s.aliases) |a| try testing.expect((try parseArgs(&.{ a, "--help" })).help_topic == s.command);
        }
    }
    var seen = [_]bool{false} ** @typeInfo(Command).@"enum".fields.len;
    for (command_specs) |s| seen[@intFromEnum(s.command)] = true;
    for (seen) |v| try testing.expect(v);
}

test "command_specs: every flag spelling is accepted by its command" {
    for (command_specs) |s| {
        if (s.global) continue;
        for (s.flags) |f| {
            for (f.spellings) |sp| {
                var buf: [2][]const u8 = undefined;
                buf[0] = sp;
                var n: usize = 1;
                switch (f.kind) {
                    .value, .values => {
                        buf[1] = "V";
                        n = 2;
                    },
                    else => {},
                }
                const argv = buf[0..n];
                var out = ParsedArgs{ .command = s.command, .target_path = "" };
                defer out.params.deinit(testing.allocator);
                var detail: ErrorDetail = .{};
                switch (f.kind) {
                    .reject => |e| try testing.expectError(e, scanFlags(testing.allocator, argv, 0, s.flags, &out, &detail)),
                    .version => {},
                    else => try testing.expect((try scanFlags(testing.allocator, argv, 0, s.flags, &out, &detail)) == null),
                }
            }
        }
    }
}

test "command_specs: a spelling a command does not list is rejected" {
    try testing.expectError(error.UnrecognizedFlag, parseArgs(&.{ "query", "sel", "F", "--bogus" }));
    try testing.expectError(error.UnrecognizedFlag, parseArgs(&.{ "parse", "F", "--all" }));
    {
        const r = try parseArgs(&.{ "enclosing", "F", "1", "--grammar-dir", "d" });
        try testing.expectEqualStrings("d", r.grammar.?.path(true).?);
    }
}

test "command_specs: conflicts and forbids yield their declared errors" {
    try testing.expectError(error.JsonlWithNamesOnly, parseArgs(&.{ "parse", "F", "--jsonl", "--names-only" }));
    try testing.expectError(error.JsonlWithNamesOnly, parseArgs(&.{ "query", "sel", "F", "--jsonl", "--names-only" }));
    try testing.expectError(error.NamesOnlyOnParseDir, parseArgs(&.{ "parse-dir", "d", "--names-only" }));
    // D6 precedence: conflict before forbid, unrecognized flag before forbid.
    try testing.expectError(error.JsonlWithNamesOnly, parseArgs(&.{ "parse-dir", "d", "--names-only", "--jsonl" }));
    try testing.expectError(error.UnrecognizedFlag, parseArgs(&.{ "parse-dir", "d", "--names-only", "--bogus" }));
}

test "scanFlags: a repeatable value flag appends every occurrence" {
    const specs = [_]FlagSpec{.{ .spellings = &.{"--param"}, .kind = .{ .values = .params } }};
    var out = ParsedArgs{ .command = .parse, .target_path = "" };
    var detail: ErrorDetail = .{};
    try testing.expect((try scanFlags(testing.allocator, &.{ "--param", "a=1", "--param", "b=2" }, 0, &specs, &out, &detail)) == null);
    defer out.params.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 2), out.params.items.len);
    try testing.expectEqualStrings("a=1", out.params.items[0]);
    try testing.expectEqualStrings("b=2", out.params.items[1]);
}

test "--field with an empty name is a usage error" {
    try testing.expectError(error.EmptyFieldName, parseArgs(&.{ "parse", "f.zig", "--field", "" }));
}

test "--format with an unescaped brace reports InvalidTemplate" {
    try testing.expectError(error.InvalidTemplate, parseArgs(&.{ "parse", "f.zig", "--format", "{" }));
    try testing.expectError(error.InvalidTemplate, parseArgs(&.{ "parse", "f.zig", "--format", "}" }));
    try testing.expectError(error.InvalidTemplate, parseArgs(&.{ "parse", "f.zig", "--format", "{}" }));
}

test "formatCliErrorDetail names the template byte offset" {
    var buf: [128]u8 = undefined;
    const open = formatCliErrorDetail(error.InvalidTemplate, .{ .offset = 3 }, &buf);
    try testing.expectEqualStrings("invalid --format template: unescaped '{' at byte 3", open);
    const close = formatCliErrorDetail(error.InvalidTemplate, .{ .offset = 4, .close = true }, &buf);
    try testing.expectEqualStrings("invalid --format template: unescaped '}' at byte 4", close);
    const empty = formatCliErrorDetail(error.InvalidTemplate, .{ .offset = 5, .empty = true }, &buf);
    try testing.expectEqualStrings("invalid --format template: empty placeholder at byte 5", empty);
}

test "--field and --format conflict with each other, --names-only and --jsonl" {
    try testing.expectError(error.FieldAndFormatConflict, parseArgs(&.{ "parse", "f", "--field", "a", "--format", "b" }));
    try testing.expectError(error.FieldOrFormatWithNamesOnly, parseArgs(&.{ "parse", "f", "--field", "a", "--names-only" }));
    try testing.expectError(error.FieldOrFormatWithNamesOnly, parseArgs(&.{ "parse", "f", "--format", "a", "--names-only" }));
    try testing.expectError(error.FieldOrFormatWithJsonl, parseArgs(&.{ "parse", "f", "--field", "a", "--jsonl" }));
    try testing.expectError(error.FieldOrFormatWithJsonl, parseArgs(&.{ "parse", "f", "--format", "a", "--jsonl" }));
}

test "--field and --format are rejected on version and help" {
    try testing.expectError(error.FieldOrFormatOnNonOutputCommand, parseArgs(&.{ "version", "--field", "x" }));
    try testing.expectError(error.FieldOrFormatOnNonOutputCommand, parseArgs(&.{ "help", "--format", "x" }));
    try testing.expectError(error.FieldOrFormatOnNonOutputCommand, parseArgs(&.{ "--field", "x", "--version" }));
}

test "the same value flag twice keeps the last value" {
    const parsed = try parseArgs(&.{ "parse", "f", "--field", "a", "--field", "b" });
    try testing.expectEqualStrings("b", parsed.line_render.field);
    const parsed_fmt = try parseArgs(&.{ "parse", "f", "--format", "{a}", "--format", "{b}" });
    switch (parsed_fmt.line_render) {
        .format => |t| try testing.expectEqual(@as(usize, 1), t.segments.len),
        else => return error.TestUnexpectedResult,
    }
}

test "line render spec is derived from the three facts" {
    const none = try parseArgs(&.{ "parse", "f" });
    try testing.expect(line_render.isNone(none.line_render));
    const names = try parseArgs(&.{ "parse", "f", "--names-only" });
    try testing.expect(names.line_render == .names_only);
    const field = try parseArgs(&.{ "parse", "f", "--field", "callee" });
    try testing.expectEqualStrings("callee", field.line_render.field);
}

test "conflict outranks forbid for --names-only on parse-dir" {
    try testing.expectError(error.JsonlWithNamesOnly, parseArgs(&.{ "parse-dir", "d", "--names-only", "--jsonl" }));
    try testing.expectError(error.NamesOnlyOnParseDir, parseArgs(&.{ "parse-dir", "d", "--names-only" }));
}

test "a missing value names the long flag" {
    var detail: ErrorDetail = .{};
    try testing.expectError(
        error.MissingFlagValue,
        parseArgsAlloc(std.heap.page_allocator, &.{ "parse", "f", "-n" }, &detail),
    );
    try testing.expectEqualStrings("--node", detail.flag);
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("--node requires a value", formatCliErrorDetail(error.MissingFlagValue, detail, &buf));
}

test "a following flag spelling is a missing value" {
    var detail: ErrorDetail = .{};
    try testing.expectError(
        error.MissingFlagValue,
        parseArgsAlloc(std.heap.page_allocator, &.{ "parse", "f", "--field", "-n" }, &detail),
    );
    try testing.expectEqualStrings("--field", detail.flag);
    var detail2: ErrorDetail = .{};
    try testing.expectError(
        error.MissingFlagValue,
        parseArgsAlloc(std.heap.page_allocator, &.{ "parse", "f", "-g", "--names-only" }, &detail2),
    );
    try testing.expectEqualStrings("--grammar", detail2.flag);
}

test "a value starting with a dash is accepted when it is not a flag" {
    const parsed = try parseArgs(&.{ "parse", "f", "--format", "-{name}" });
    switch (parsed.line_render) {
        .format => |t| try testing.expectEqual(@as(usize, 2), t.segments.len),
        else => return error.TestUnexpectedResult,
    }
}

test "-g and --grammar-dir are mutually exclusive on single-file commands" {
    try testing.expectError(error.GrammarAndGrammarDir, parseArgs(&.{ "parse", "f", "-g", "g.toml", "--grammar-dir", "d" }));
    try testing.expectError(error.GrammarAndGrammarDir, parseArgs(&.{ "query", "sel", "f", "-g", "g.toml", "--grammar-dir", "d" }));
    try testing.expectError(error.GrammarAndGrammarDir, parseArgs(&.{ "enclosing", "f", "1", "-g", "g.toml", "--grammar-dir", "d" }));
    // parse-dir rejects the grammar file outright, with or without --grammar-dir.
    try testing.expectError(error.GrammarOnParseDir, parseArgs(&.{ "parse-dir", "d", "-g", "g.toml", "--grammar-dir", "d2" }));
    try testing.expectError(error.GrammarOnParseDir, parseArgs(&.{ "parse-dir", "d", "--grammar", "g.toml" }));
}
test "alternatives and resemble conflict with line output" {
    try testing.expectError(error.AlternativesWithLineOutput, parseArgs(&.{ "parse", "f", "--alternatives", "--names-only" }));
    try testing.expectError(error.ResembleWithLineOutput, parseArgs(&.{ "parse", "f", "--resemble", "--field", "name" }));
    try testing.expectError(error.AlternativesWithLineOutput, parseArgs(&.{ "parse-dir", "d", "--alternatives", "--format", "{file}" }));
    try testing.expectError(error.NamesOnlyOnParseDir, parseArgs(&.{ "parse-dir", "d", "--alternatives", "--names-only" }));
}
test "ignoredWithoutGrammar names the flag, command and fix" {
    var buf: [256]u8 = undefined;
    const node = try parseArgs(&.{ "parse", "f", "-n", "function" });
    try testing.expectEqualStrings(
        "--node has no effect on parse without a grammar; pass -g/--grammar, --grammar-dir, --tokens, or add grammars to .lasp/grammars",
        ignoredWithoutGrammar(node, &buf).?,
    );
    const stdin = try parseArgs(&.{ "parse", "-", "--provenance" });
    try testing.expectEqualStrings(
        "--provenance has no effect on parse without a grammar; pass -g/--grammar or --grammar-dir",
        ignoredWithoutGrammar(stdin, &buf).?,
    );
    const tokens = try parseArgs(&.{ "parse", "f", "-n", "function", "--tokens" });
    try testing.expect(ignoredWithoutGrammar(tokens, &buf) == null);
    const dir = try parseArgs(&.{ "parse-dir", "d", "--resemble" });
    try testing.expectEqualStrings(
        "--resemble has no effect on parse-dir without a grammar; pass --grammar-dir or add grammars to .lasp/grammars",
        ignoredWithoutGrammar(dir, &buf).?,
    );
    const plain = try parseArgs(&.{ "parse", "f" });
    try testing.expect(ignoredWithoutGrammar(plain, &buf) == null);
}

test "grammar-dir help lines are present" {
    for ([_]Command{ .parse, .query, .enclosing }) |cmd| {
        const text = helpText(cmd);
        try testing.expect(std.mem.indexOf(u8, text, "--grammar-dir") != null);
    }
}

test "token-text requires --tokens on parse" {
    try testing.expectError(error.TokenTextWithoutTokens, parseArgs(&.{ "parse", "f.zig", "--token-text" }));
    try testing.expectError(error.TokenTextWithoutTokens, parseArgs(&.{ "parse", "f.zig", "-g", "g.toml", "--token-text" }));
    const ok = try parseArgs(&.{ "parse", "f.zig", "--tokens", "--token-text" });
    try testing.expect(ok.flags.tokens);
    try testing.expect(ok.flags.token_text);
}

test "token-text is forbidden on parse-dir" {
    try testing.expectError(error.TokenTextOnParseDir, parseArgs(&.{ "parse-dir", "d", "--token-text" }));
    try testing.expectError(error.TokenTextOnParseDir, parseArgs(&.{ "parse-dir", "d", "--grammar-dir", "g", "--token-text" }));
    // tokens forbid comes before token_text forbid
    try testing.expectError(error.TokensOnParseDir, parseArgs(&.{ "parse-dir", "d", "--tokens", "--token-text" }));
}

test "token-text precedence: conflict over requires" {
    try testing.expectError(error.TokensWithNamesOnly, parseArgs(&.{ "parse", "f.zig", "-g", "g.toml", "--tokens", "--token-text", "--names-only" }));
}

test "token-text flag is unrecognized on query and enclosing" {
    try testing.expectError(error.UnrecognizedFlag, parseArgs(&.{ "query", "*", "f.zig", "-g", "g.toml", "--token-text" }));
    try testing.expectError(error.UnrecognizedFlag, parseArgs(&.{ "enclosing", "f.zig", "1", "-g", "g.toml", "--token-text" }));
}
