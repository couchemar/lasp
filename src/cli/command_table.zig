//! The one description of every command: name, positionals, flags, conflicts,
//! forbids, requires, `needs_grammar` and the texts help and the reference render.
//! Imports only `std`, so `args.zig` (parsing) and the help renderer both read it
//! without a cycle.
//! @alloy_model tests/alloy/cli_flags.als
const std = @import("std");

pub const Command = enum {
    parse,
    parse_dir,
    query,
    enclosing,
    calibrate,
    regions,
    check,
    agents,
    version,
    help,
};

pub const CliError = error{
    NoCommand,
    UnrecognizedCommand,
    FlagBeforeCommand,
    UnrecognizedFlag,
    MissingFilePath,
    MissingDirectoryPath,
    MissingCorpusPath,
    MissingGrammarPath,
    MissingFlagValue,
    MissingSelectorString,
    MissingLineNumber,
    AlternativesOnQuery,
    ResembleOnQuery,
    JsonlWithNamesOnly,
    NamesOnlyOnParseDir,
    GrammarOnParseDir,
    AlternativesWithLineOutput,
    ResembleWithLineOutput,
    JsonlOnNonOutputCommand,
    GrammarAndGrammarDir,
    EmptyFieldName,
    FieldAndFormatConflict,
    FieldOrFormatWithNamesOnly,
    FieldOrFormatWithJsonl,
    ProvenanceWithLineOutput,
    TokensWithNamesOnly,
    TokensWithField,
    TokensWithFormat,
    TokensWithAlternatives,
    TokensWithResemble,
    TokensWithProvenance,
    TokensOnParseDir,
    TokenTextWithoutTokens,
    TokenTextOnParseDir,
    FieldOrFormatOnNonOutputCommand,
    InvalidTemplate,
    OutOfMemory,
};

/// One optional flag: its accepted spellings and what it does.
pub const FlagKind = union(enum) {
    /// Consumes the next argument into a string slot.
    value: Slot,
    /// Consumes the next argument and appends it to a list slot (repeatable).
    values: ListSlot,
    /// Sets a boolean slot.
    flag: BoolSlot,
    /// Rejected outright on this command.
    reject: CliError,
    /// Prints the version and exits before any positional parsing.
    version,
};

pub const Slot = enum { grammar_path, grammar_dir, node_filter, target_path, query_selector, line_text, field_name, format_template_text, output_path, weights_path };
/// Appendable value slots, one list per slot in `ParsedArgs`.
pub const ListSlot = enum { params };
pub const BoolSlot = enum { names_only, jsonl, alternatives, resemble, list_all, has_field, has_format, has_grammar_file, has_grammar_dir, provenance, tokens, token_text, evidence };

pub const FlagSpec = struct {
    spellings: []const []const u8,
    kind: FlagKind,
    /// Value placeholder shown after the long spelling (`<path>`); required for
    /// `.value` and `.values` rows, empty for `.flag` rows.
    value_name: []const u8 = "",
    /// One-line description; required for every visible row.
    summary: []const u8 = "",
};

/// The longest summary a row may carry (the text before any automatic annotation).
pub const max_summary_len = 100;

// One definition per distinct flag; the per-command arrays below list them.
// A command that means something different calls `describe` at its own row.
const row_grammar: FlagSpec = .{
    .spellings = &.{ "--grammar", "-g" },
    .kind = .{ .value = .grammar_path },
    .value_name = "<path>",
    .summary = "Grammar TOML file; --grammar-dir or a matching default grammar can replace it",
};
const row_grammar_dir: FlagSpec = .{
    .spellings = &.{"--grammar-dir"},
    .kind = .{ .value = .grammar_dir },
    .value_name = "<dir>",
    .summary = "Grammar directory: every grammar runs on a file; on a directory, only those matching by extension",
};
const row_node: FlagSpec = .{
    .spellings = &.{ "--node", "-n" },
    .kind = .{ .value = .node_filter },
    .value_name = "<type>",
    .summary = "Emit only events of this type (ASCII case-insensitive)",
};
const row_names_only: FlagSpec = .{
    .spellings = &.{"--names-only"},
    .kind = .{ .flag = .names_only },
    .summary = "Print the first capture of each event, one per line",
};
const row_jsonl: FlagSpec = .{
    .spellings = &.{"--jsonl"},
    .kind = .{ .flag = .jsonl },
    .summary = "Emit NDJSON (one JSON value per line)",
};
const row_field: FlagSpec = .{
    .spellings = &.{"--field"},
    .kind = .{ .value = .field_name },
    .value_name = "<name>",
    .summary = "Print one field value per event (e.g. --field callee)",
};
const row_format: FlagSpec = .{
    .spellings = &.{"--format"},
    .kind = .{ .value = .format_template_text },
    .value_name = "<template>",
    .summary = "Print one line per event from a template (e.g. {line} {name})",
};
const row_alternatives: FlagSpec = .{
    .spellings = &.{"--alternatives"},
    .kind = .{ .flag = .alternatives },
    .summary = "Emit candidate alternatives for every event",
};
const row_resemble: FlagSpec = .{
    .spellings = &.{"--resemble"},
    .kind = .{ .flag = .resemble },
    .summary = "Annotate alternatives with grammar-projected token resemblance",
};
const row_provenance: FlagSpec = .{
    .spellings = &.{"--provenance"},
    .kind = .{ .flag = .provenance },
    .summary = "Emit the pattern index as \"pattern\": N in JSON",
};
const row_tokens: FlagSpec = .{
    .spellings = &.{"--tokens"},
    .kind = .{ .flag = .tokens },
    .summary = "Print the grammar's token stream instead of events",
};
const row_token_text: FlagSpec = .{
    .spellings = &.{"--token-text"},
    .kind = .{ .flag = .token_text },
    .summary = "With --tokens, add each token's source bytes as \"text\"",
};
const row_all: FlagSpec = .{
    .spellings = &.{"--all"},
    .kind = .{ .flag = .list_all },
    .summary = "Print every containing event, outermost first",
};
const row_output: FlagSpec = .{
    .spellings = &.{ "--output", "-o" },
    .kind = .{ .value = .output_path },
    .value_name = "<path>",
    .summary = "Write the weights table to a file instead of stdout",
};
const row_weights: FlagSpec = .{
    .spellings = &.{"--weights"},
    .kind = .{ .value = .weights_path },
    .value_name = "<file>",
    .summary = "Specificity weights table (default: .lasp/weights.toml when present)",
};
const row_param: FlagSpec = .{
    .spellings = &.{"--param"},
    .kind = .{ .values = .params },
    .value_name = "<name=value>",
    .summary = "Override a threshold; repeatable (window, min_cov, margin, ...)",
};
const row_evidence: FlagSpec = .{
    .spellings = &.{"--evidence"},
    .kind = .{ .flag = .evidence },
    .summary = "With --jsonl, add one evidence record per non-blank line",
};
const row_version: FlagSpec = .{ .spellings = general.version_spellings, .kind = .version };

/// Every distinct flag row, with the one shared description of its spellings.
pub const shared_rows = [_]FlagSpec{
    row_grammar,
    row_grammar_dir,
    row_node,
    row_names_only,
    row_jsonl,
    row_field,
    row_format,
    row_alternatives,
    row_resemble,
    row_provenance,
    row_tokens,
    row_token_text,
    row_all,
    row_output,
    row_weights,
    row_param,
    row_evidence,
};

/// True when an override of `row` repeats its shared summary (a useless override).
pub fn isUselessOverride(row: FlagSpec, summary: []const u8) bool {
    return std.mem.eql(u8, row.summary, summary);
}

/// `row` with its own summary, for a command where the flag means something
/// different. The override is visible at the row; repeating the shared text is a
/// compile error.
fn describe(comptime row: FlagSpec, comptime summary: []const u8) FlagSpec {
    if (isUselessOverride(row, summary)) {
        @compileError("useless override of " ++ row.spellings[0] ++ ": the text equals the shared summary");
    }
    var out = row;
    out.summary = summary;
    return out;
}

/// `row` turned into a reject row: the spelling is known, the command refuses it.
fn rejected(row: FlagSpec, err: CliError) FlagSpec {
    return .{ .spellings = row.spellings, .kind = .{ .reject = err } };
}

/// Flags accepted by `parse` and `parse-dir`.
const parse_flag_specs = [_]FlagSpec{
    describe(row_grammar, "Grammar TOML file; without a grammar, raw tokens are printed"),
    row_grammar_dir,
    row_node,
    row_names_only,
    row_jsonl,
    row_field,
    row_format,
    row_alternatives,
    row_resemble,
    row_provenance,
    row_tokens,
    row_token_text,
    row_version,
};

/// Flags accepted by `parse-dir`: `parse_flag_specs` with `-g/--grammar` (row 0)
/// turned into a reject row, because the directory grammars come from
/// `--grammar-dir` or the default directory.
const parse_dir_flag_specs = blk: {
    var specs = parse_flag_specs;
    specs[0] = rejected(row_grammar, error.GrammarOnParseDir);
    break :blk specs;
};
/// Flags accepted by `query` (which rejects the parse-only annotations).
const query_flag_specs = [_]FlagSpec{
    row_grammar,
    row_grammar_dir,
    row_node,
    row_names_only,
    row_jsonl,
    row_field,
    row_format,
    rejected(row_alternatives, error.AlternativesOnQuery),
    rejected(row_resemble, error.ResembleOnQuery),
    row_provenance,
    row_version,
};

/// Flags accepted by `enclosing` (which rejects the parse-only annotations).
const enclosing_flag_specs = [_]FlagSpec{
    row_grammar,
    row_grammar_dir,
    describe(row_node, "Consider only events of this type (ASCII case-insensitive)"),
    row_all,
    row_names_only,
    row_jsonl,
    row_field,
    row_format,
    rejected(row_alternatives, error.AlternativesOnQuery),
    rejected(row_resemble, error.ResembleOnQuery),
    row_provenance,
    row_version,
};

/// Flags accepted by `calibrate`.
const calibrate_flag_specs = [_]FlagSpec{
    describe(row_grammar_dir, "Grammar directory (required); a grammar needs [language] name to be measured"),
    row_output,
    row_version,
};

/// Flags accepted by `agents`: none besides the shared version row.
const agents_flag_specs = [_]FlagSpec{
    row_version,
};

/// Flags accepted by `check`: none besides the shared version row.
const check_flag_specs = [_]FlagSpec{
    row_version,
};
/// Flags accepted by `regions`.
const regions_flag_specs = [_]FlagSpec{
    describe(row_grammar_dir, "Grammar directory (default: .lasp/grammars); every grammar runs"),
    row_weights,
    row_param,
    describe(row_jsonl, "Emit NDJSON: one params record, then region records"),
    row_evidence,
    row_version,
};

/// One positional argument's destination, the error when it is absent and its description.
pub const PositionalSpec = struct {
    slot: Slot,
    missing: CliError,
    /// Display name (`<file|->`).
    name: []const u8 = "",
    /// One-line description.
    summary: []const u8 = "",
};

/// Two boolean slots that may not both be set.
pub const ConflictSpec = struct {
    a: BoolSlot,
    b: BoolSlot,
    err: CliError,
};

/// A boolean slot a command does not accept. Checked after the conflicts, so a
/// conflict outranks a forbid (design D6).
pub const ForbidSpec = struct {
    slot: BoolSlot,
    err: CliError,
};

/// A boolean slot that is accepted only together with another. Checked after the
/// forbids, so a command that does not accept the flag says so first.
pub const RequireSpec = struct {
    slot: BoolSlot,
    needs: BoolSlot,
    err: CliError,
};

/// A flag that has an effect only when a grammar applies: the command rejects
/// it, naming `fix`, when the target resolves to no grammar.
pub const NeedsGrammarSpec = struct {
    /// Long spelling of a row in the command's `flags`.
    flag: []const u8,
    fix: []const u8,
    /// The fix for a stdin target (`-`), which never reads the default
    /// directory; null when the command takes no stdin or `fix` applies there.
    fix_stdin: ?[]const u8 = null,
    /// The flag still filters tokens under `--tokens`, so it is kept there.
    with_tokens: bool = false,
};
const fix_parse = "-g/--grammar, --grammar-dir, or add grammars to .lasp/grammars";
const fix_parse_stdin = "-g/--grammar or --grammar-dir";
const fix_dir = "--grammar-dir or add grammars to .lasp/grammars";
/// The single description of a command: name, positionals, flags, conflicts,
/// forbids and the texts help renders.
pub const CommandSpec = struct {
    command: Command,
    name: []const u8,
    /// Extra spellings that resolve to this command (`--version`, `-V`).
    aliases: []const []const u8 = &.{},
    /// True for `version`/`help`: no positionals, no flags, no help topic.
    global: bool = false,
    positionals: []const PositionalSpec = &.{},
    flags: []const FlagSpec = &.{},
    conflicts: []const ConflictSpec = &.{},
    forbids: []const ForbidSpec = &.{},
    requires: []const RequireSpec = &.{},
    /// Flags accepted only when a grammar applies; checked once the grammars are resolved.
    needs_grammar: []const NeedsGrammarSpec = &.{},
    /// One-line description of the command (the title line of its help).
    summary: []const u8 = "",
    /// The usage line, `lasp <name> ...`.
    usage: []const u8 = "",
    /// Text printed after the flags (for example the empty-result rule).
    notes: []const u8 = "",
};

const summary_file = "Source file path, or '-' to read from standard input";

pub const command_specs = [_]CommandSpec{
    .{
        .command = .parse,
        .name = "parse",
        .summary = "parse a single file into structural or token events",
        .usage = "lasp parse <file|-> [-g <grammar.toml> | --grammar-dir <dir>] [-n <type>] [--names-only] [--jsonl] [--field <name>] [--format <template>]",
        .positionals = &.{.{ .slot = .target_path, .missing = error.MissingFilePath, .name = "<file|->", .summary = summary_file }},
        .flags = &parse_flag_specs,
        .conflicts = &.{
            .{ .a = .names_only, .b = .jsonl, .err = error.JsonlWithNamesOnly },
            .{ .a = .has_field, .b = .has_format, .err = error.FieldAndFormatConflict },
            .{ .a = .names_only, .b = .has_field, .err = error.FieldOrFormatWithNamesOnly },
            .{ .a = .names_only, .b = .has_format, .err = error.FieldOrFormatWithNamesOnly },
            .{ .a = .jsonl, .b = .has_field, .err = error.FieldOrFormatWithJsonl },
            .{ .a = .jsonl, .b = .has_format, .err = error.FieldOrFormatWithJsonl },
            .{ .a = .has_grammar_file, .b = .has_grammar_dir, .err = error.GrammarAndGrammarDir },
            .{ .a = .provenance, .b = .names_only, .err = error.ProvenanceWithLineOutput },
            .{ .a = .provenance, .b = .has_field, .err = error.ProvenanceWithLineOutput },
            .{ .a = .provenance, .b = .has_format, .err = error.ProvenanceWithLineOutput },
            .{ .a = .tokens, .b = .names_only, .err = error.TokensWithNamesOnly },
            .{ .a = .tokens, .b = .has_field, .err = error.TokensWithField },
            .{ .a = .tokens, .b = .has_format, .err = error.TokensWithFormat },
            .{ .a = .tokens, .b = .alternatives, .err = error.TokensWithAlternatives },
            .{ .a = .tokens, .b = .resemble, .err = error.TokensWithResemble },
            .{ .a = .tokens, .b = .provenance, .err = error.TokensWithProvenance },
            .{ .a = .alternatives, .b = .names_only, .err = error.AlternativesWithLineOutput },
            .{ .a = .alternatives, .b = .has_field, .err = error.AlternativesWithLineOutput },
            .{ .a = .alternatives, .b = .has_format, .err = error.AlternativesWithLineOutput },
            .{ .a = .resemble, .b = .names_only, .err = error.ResembleWithLineOutput },
            .{ .a = .resemble, .b = .has_field, .err = error.ResembleWithLineOutput },
            .{ .a = .resemble, .b = .has_format, .err = error.ResembleWithLineOutput },
        },
        .requires = &.{
            .{ .slot = .token_text, .needs = .tokens, .err = error.TokenTextWithoutTokens },
        },
        .needs_grammar = &.{
            .{ .flag = "--field", .fix = fix_parse, .fix_stdin = fix_parse_stdin },
            .{ .flag = "--format", .fix = fix_parse, .fix_stdin = fix_parse_stdin },
            .{ .flag = "--node", .fix = "-g/--grammar, --grammar-dir, --tokens, or add grammars to .lasp/grammars", .fix_stdin = "-g/--grammar, --grammar-dir, or --tokens", .with_tokens = true },
            .{ .flag = "--names-only", .fix = fix_parse, .fix_stdin = fix_parse_stdin },
            .{ .flag = "--alternatives", .fix = fix_parse, .fix_stdin = fix_parse_stdin },
            .{ .flag = "--resemble", .fix = fix_parse, .fix_stdin = fix_parse_stdin },
            .{ .flag = "--provenance", .fix = fix_parse, .fix_stdin = fix_parse_stdin },
        },
    },
    .{
        .command = .parse_dir,
        .name = "parse-dir",
        .summary = "parse all files in a directory",
        .usage = "lasp parse-dir <dir> [--grammar-dir <dir>] [--jsonl] [--field <name>] [--format <template>]",
        .positionals = &.{.{ .slot = .target_path, .missing = error.MissingDirectoryPath, .name = "<dir>", .summary = "Directory to parse" }},
        .flags = &parse_dir_flag_specs,
        .conflicts = &.{
            .{ .a = .names_only, .b = .jsonl, .err = error.JsonlWithNamesOnly },
            .{ .a = .has_field, .b = .has_format, .err = error.FieldAndFormatConflict },
            .{ .a = .names_only, .b = .has_field, .err = error.FieldOrFormatWithNamesOnly },
            .{ .a = .names_only, .b = .has_format, .err = error.FieldOrFormatWithNamesOnly },
            .{ .a = .jsonl, .b = .has_field, .err = error.FieldOrFormatWithJsonl },
            .{ .a = .jsonl, .b = .has_format, .err = error.FieldOrFormatWithJsonl },
            .{ .a = .provenance, .b = .names_only, .err = error.ProvenanceWithLineOutput },
            .{ .a = .provenance, .b = .has_field, .err = error.ProvenanceWithLineOutput },
            .{ .a = .provenance, .b = .has_format, .err = error.ProvenanceWithLineOutput },
            .{ .a = .alternatives, .b = .has_field, .err = error.AlternativesWithLineOutput },
            .{ .a = .alternatives, .b = .has_format, .err = error.AlternativesWithLineOutput },
            .{ .a = .resemble, .b = .has_field, .err = error.ResembleWithLineOutput },
            .{ .a = .resemble, .b = .has_format, .err = error.ResembleWithLineOutput },
        },
        .forbids = &.{ .{ .slot = .names_only, .err = error.NamesOnlyOnParseDir }, .{ .slot = .tokens, .err = error.TokensOnParseDir }, .{ .slot = .token_text, .err = error.TokenTextOnParseDir } },
        .needs_grammar = &.{
            .{ .flag = "--field", .fix = fix_dir },
            .{ .flag = "--format", .fix = fix_dir },
            .{ .flag = "--node", .fix = fix_dir },
            .{ .flag = "--alternatives", .fix = fix_dir },
            .{ .flag = "--resemble", .fix = fix_dir },
            .{ .flag = "--provenance", .fix = fix_dir },
        },
    },
    .{
        .command = .query,
        .name = "query",
        .summary = "filter structural events with a CSS-like selector",
        .usage = "lasp query <selector> <file|-> [-g <grammar.toml> | --grammar-dir <dir>] [--names-only] [--jsonl] [--field <name>] [--format <template>]",
        .positionals = &.{
            .{ .slot = .query_selector, .missing = error.MissingSelectorString, .name = "<selector>", .summary = "e.g. 'function', 'function[name=\"foo\"]', '*[confidence>0.8]'" },
            .{ .slot = .target_path, .missing = error.MissingFilePath, .name = "<file|->", .summary = summary_file },
        },
        .flags = &query_flag_specs,
        .conflicts = &.{
            .{ .a = .names_only, .b = .jsonl, .err = error.JsonlWithNamesOnly },
            .{ .a = .has_field, .b = .has_format, .err = error.FieldAndFormatConflict },
            .{ .a = .names_only, .b = .has_field, .err = error.FieldOrFormatWithNamesOnly },
            .{ .a = .names_only, .b = .has_format, .err = error.FieldOrFormatWithNamesOnly },
            .{ .a = .jsonl, .b = .has_field, .err = error.FieldOrFormatWithJsonl },
            .{ .a = .jsonl, .b = .has_format, .err = error.FieldOrFormatWithJsonl },
            .{ .a = .has_grammar_file, .b = .has_grammar_dir, .err = error.GrammarAndGrammarDir },
            .{ .a = .provenance, .b = .names_only, .err = error.ProvenanceWithLineOutput },
            .{ .a = .provenance, .b = .has_field, .err = error.ProvenanceWithLineOutput },
            .{ .a = .provenance, .b = .has_format, .err = error.ProvenanceWithLineOutput },
        },
        .needs_grammar = &.{
            .{ .flag = "--field", .fix = fix_dir },
            .{ .flag = "--format", .fix = fix_dir },
            .{ .flag = "--node", .fix = fix_dir },
            .{ .flag = "--provenance", .fix = fix_dir },
        },
    },
    .{
        .command = .enclosing,
        .name = "enclosing",
        .summary = "find the innermost structural event covering a line",
        .usage = "lasp enclosing <file|-> <line> [-g <grammar.toml> | --grammar-dir <dir>] [-n <type>] [--all] [--names-only] [--jsonl] [--field <name>] [--format <template>]",
        .notes = "No containing event is an empty result with exit code 0.",
        .positionals = &.{
            .{ .slot = .target_path, .missing = error.MissingFilePath, .name = "<file|->", .summary = summary_file },
            .{ .slot = .line_text, .missing = error.MissingLineNumber, .name = "<line>", .summary = "1-based line number" },
        },
        .flags = &enclosing_flag_specs,
        .conflicts = &.{
            .{ .a = .names_only, .b = .jsonl, .err = error.JsonlWithNamesOnly },
            .{ .a = .has_field, .b = .has_format, .err = error.FieldAndFormatConflict },
            .{ .a = .names_only, .b = .has_field, .err = error.FieldOrFormatWithNamesOnly },
            .{ .a = .names_only, .b = .has_format, .err = error.FieldOrFormatWithNamesOnly },
            .{ .a = .jsonl, .b = .has_field, .err = error.FieldOrFormatWithJsonl },
            .{ .a = .jsonl, .b = .has_format, .err = error.FieldOrFormatWithJsonl },
            .{ .a = .has_grammar_file, .b = .has_grammar_dir, .err = error.GrammarAndGrammarDir },
            .{ .a = .provenance, .b = .names_only, .err = error.ProvenanceWithLineOutput },
            .{ .a = .provenance, .b = .has_field, .err = error.ProvenanceWithLineOutput },
            .{ .a = .provenance, .b = .has_format, .err = error.ProvenanceWithLineOutput },
        },
    },
    .{
        .command = .calibrate,
        .name = "calibrate",
        .summary = "measure per-pattern specificity from a labeled corpus",
        .usage = "lasp calibrate <corpus-dir> --grammar-dir <dir> [-o <path>]",
        .positionals = &.{.{ .slot = .target_path, .missing = error.MissingCorpusPath, .name = "<corpus-dir>", .summary = "Directory of source files to label and measure" }},
        .flags = &calibrate_flag_specs,
    },
    .{
        .command = .regions,
        .name = "regions",
        .summary = "discover which grammars explain which parts of a file",
        .usage = "lasp regions <file|-> [--grammar-dir <dir>] [--weights <file>] [--param name=value]... [--jsonl [--evidence]]",
        .positionals = &.{.{ .slot = .target_path, .missing = error.MissingFilePath, .name = "<file|->", .summary = summary_file }},
        .flags = &regions_flag_specs,
    },
    .{
        .command = .check,
        .name = "check",
        .summary = "lint a grammar for undeclared keyword literals",
        .usage = "lasp check <grammar>",
        .positionals = &.{.{ .slot = .target_path, .missing = error.MissingGrammarPath, .name = "<grammar>", .summary = "Grammar TOML file to lint" }},
        .flags = &check_flag_specs,
    },
    .{
        .command = .agents,
        .name = "agents",
        .summary = "print the AGENTS.md guide for projects that use lasp",
        .usage = "lasp agents",
        .notes = "Prints to standard output; redirect it to write the file: lasp agents > AGENTS.md.",
        .flags = &agents_flag_specs,
    },
    .{
        .command = .version,
        .name = "version",
        .aliases = general.version_spellings,
        .global = true,
        .usage = "lasp version",
    },
    .{
        .command = .help,
        .name = "help",
        .global = true,
        .usage = "lasp help",
    },
};

/// A flag every command accepts through the global prescan (`-V`, `-h`); help
/// renders these rows in one footer instead of once per command.
pub const GlobalFlag = struct {
    spellings: []const []const u8,
    summary: []const u8,
};

/// The texts only the general help prints.
pub const general = struct {
    pub const title = "lasp - Language-Agnostic Structural Parser";
    /// The only definition of the version and help spellings; every check
    /// and help row reads them from here.
    pub const version_spellings: []const []const u8 = &.{ "--version", "-V" };
    pub const help_spellings: []const []const u8 = &.{ "--help", "-h" };
    pub const global_flags = [_]GlobalFlag{
        .{ .spellings = version_spellings, .summary = "Print the version and exit" },
        .{ .spellings = help_spellings, .summary = "Print help and exit" },
    };
    pub const pointer = "Run 'lasp <command> --help' for the flags of each command.";
    pub const notes =
        \\Stdin: use '-' as the file path to read source from standard input.
        \\
        \\Grammars are TOML files with sections [language], [keywords], [[patterns]],
        \\[blocks], [weights], [comments], and [[patterns.constraints]].
    ;
};

/// The long spelling of a flag (`-n` reports `--node`).
pub fn longSpelling(spec: FlagSpec) []const u8 {
    for (spec.spellings) |s| {
        if (std.mem.startsWith(u8, s, "--")) {
            return s;
        }
    }
    return spec.spellings[0];
}

/// The one visibility rule: help and the generated reference list a row when
/// the command accepts it (a value, repeatable value or boolean row) and does
/// not forbid its slot. Reject rows and version rows are never listed.
pub fn isVisibleFlag(spec: CommandSpec, f: FlagSpec) bool {
    return switch (f.kind) {
        .value, .values => true,
        .flag => |slot| for (spec.forbids) |fb| {
            if (fb.slot == slot) {
                break false;
            }
        } else true,
        .reject, .version => false,
    };
}

pub const ProblemKind = enum {
    empty_summary,
    bad_summary_text,
    summary_too_long,
    missing_value_name,
    unexpected_value_name,
    missing_command_summary,
    missing_usage,
    missing_positional_name,
    stale_needs_grammar,
    require_slot_unset,
};

/// A table row that breaks an authoring rule: which rule, in which command, at what.
pub const Problem = struct {
    kind: ProblemKind,
    command: []const u8,
    /// First spelling, positional name or flag named by the failing row.
    what: []const u8,
};

/// The rule a summary breaks, or null.
pub fn summaryProblem(summary: []const u8) ?ProblemKind {
    if (summary.len == 0) {
        return .empty_summary;
    }
    if (std.mem.indexOfAny(u8, summary, "\n|") != null) {
        return .bad_summary_text;
    }
    if (summary.len > max_summary_len) {
        return .summary_too_long;
    }
    return null;
}

/// True when some row of `spec.flags` has the long spelling `long` and takes a value or sets a flag.
fn hasAcceptedFlag(spec: CommandSpec, long: []const u8) bool {
    for (spec.flags) |f| {
        if (std.mem.eql(u8, longSpelling(f), long) and (f.kind == .flag or f.kind == .value)) {
            return true;
        }
    }
    return false;
}

/// True when some accepted flag row of `spec.flags` sets `slot`.
fn hasSlotFlag(spec: CommandSpec, slot: BoolSlot) bool {
    for (spec.flags) |f| {
        if (f.kind == .flag and f.kind.flag == slot) return true;
    }
    return false;
}

/// The first authoring rule `spec` breaks, or null. Pure, so tests can feed it a bad table value.
pub fn firstProblem(spec: CommandSpec) ?Problem {
    if (spec.usage.len == 0) {
        return .{ .kind = .missing_usage, .command = spec.name, .what = spec.name };
    }
    if (!spec.global and spec.summary.len == 0) {
        return .{ .kind = .missing_command_summary, .command = spec.name, .what = spec.name };
    }
    for (spec.flags) |f| {
        if (isVisibleFlag(spec, f)) {
            if (summaryProblem(f.summary)) |kind| {
                return .{ .kind = kind, .command = spec.name, .what = f.spellings[0] };
            }
            const takes_value = f.kind == .value or f.kind == .values;
            if (takes_value and f.value_name.len == 0) {
                return .{ .kind = .missing_value_name, .command = spec.name, .what = f.spellings[0] };
            }
            if (!takes_value and f.value_name.len != 0) {
                return .{ .kind = .unexpected_value_name, .command = spec.name, .what = f.spellings[0] };
            }
        }
    }
    for (spec.positionals) |p| {
        if (p.name.len == 0) {
            return .{ .kind = .missing_positional_name, .command = spec.name, .what = "positional" };
        }
        if (summaryProblem(p.summary)) |kind| {
            return .{ .kind = kind, .command = spec.name, .what = p.name };
        }
    }
    for (spec.needs_grammar) |r| {
        if (!hasAcceptedFlag(spec, r.flag)) {
            return .{ .kind = .stale_needs_grammar, .command = spec.name, .what = r.flag };
        }
    }
    for (spec.requires) |r| {
        if (!hasSlotFlag(spec, r.slot) or !hasSlotFlag(spec, r.needs)) {
            return .{ .kind = .require_slot_unset, .command = spec.name, .what = @tagName(r.slot) };
        }
    }
    return null;
}

/// Fails the build, naming the command and the row, when any command of
/// `command_specs` breaks an authoring rule.
pub fn validateTable() void {
    comptime {
        @setEvalBranchQuota(200_000);
        for (command_specs) |spec| {
            if (firstProblem(spec)) |p| {
                @compileError(std.fmt.comptimePrint("command table: {s}: {s} at {s}", .{ p.command, @tagName(p.kind), p.what }));
            }
        }
    }
}
