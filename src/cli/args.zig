const line_render = @import("line_render.zig");
const std = @import("std");
pub const Command = enum {
    parse,
    parse_dir,
    query,
    enclosing,
    calibrate,
    regions,
    version,
    help,
};

pub const Grammar = union(enum) {
    file: []const u8,
    dir: []const u8,

    /// The file path, or null for a directory grammar.
    pub fn path(self: Grammar, want_dir: bool) ?[]const u8 {
        return switch (self) {
            .file => |f| if (want_dir) null else f,
            .dir => |d| if (want_dir) d else null,
        };
    }
};

pub const Flags = struct {
    names_only: bool = false,
    provenance: bool = false,
    tokens: bool = false,
    jsonl: bool = false,
    alternatives: bool = false,
    resemble: bool = false,
    list_all: bool = false,
    evidence: bool = false,
};

pub const ParsedArgs = struct {
    command: Command,
    target_path: []const u8,
    grammar: ?Grammar = null,
    node_filter: ?[]const u8 = null,
    flags: Flags = .{},
    /// Derived after `scanFlags`: which line-output renderer applies.
    line_render: line_render.LineRenderSpec = .none,
    /// `--field` value (raw; `line_render` is derived from it).
    field_name: ?[]const u8 = null,
    /// `--format` value (raw; `line_render` is derived from it).
    format_template_text: ?[]const u8 = null,
    query_selector: ?[]const u8 = null,
    help_topic: ?Command = null,
    /// enclosing only: raw <line> argument (validated in the command arm).
    line_text: ?[]const u8 = null,
    /// Which grammar flag spellings the scan saw (the slot holds only the last).
    has_grammar_file: bool = false,
    has_grammar_dir: bool = false,
    /// calibrate only: `-o`/`--output` path.
    output_path: ?[]const u8 = null,
    /// regions only: `--weights` path.
    weights_path: ?[]const u8 = null,
    /// Repeatable value flags (`FlagKind.values`), one list per slot.
    params: std.ArrayList([]const u8) = .empty,
};

pub const CliError = error{
    NoCommand,
    UnrecognizedCommand,
    UnrecognizedFlag,
    MissingFilePath,
    MissingDirectoryPath,
    MissingCorpusPath,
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
    FieldOrFormatOnNonOutputCommand,
    InvalidTemplate,
    OutOfMemory,
};

/// Extra detail a `CliError` cannot carry itself (the template byte offset).
pub const ErrorDetail = struct {
    offset: usize = 0,
    empty: bool = false,
    close: bool = false,
    /// Long spelling of the value flag whose value is missing.
    flag: []const u8 = "",
};

pub const general_help_text =
    \\lasp - Language-Agnostic Structural Parser
    \\
    \\Usage:
    \\  lasp parse <file|-> [-g <grammar.toml> | --grammar-dir <dir>] [-n <type>] [--names-only] [--jsonl] [--field <name>] [--format <template>]
    \\  lasp parse-dir <dir> [--grammar-dir <dir>] [--jsonl] [--field <name>] [--format <template>]
    \\  lasp query <selector> <file|-> [-g <grammar.toml> | --grammar-dir <dir>] [--names-only] [--jsonl] [--field <name>] [--format <template>]
    \\  lasp enclosing <file|-> <line> [-g <grammar.toml> | --grammar-dir <dir>] [-n <type>] [--all] [--names-only] [--jsonl] [--field <name>] [--format <template>]
    \\  lasp calibrate <corpus-dir> --grammar-dir <dir> [-o <path>]
    \\  lasp regions <file|-> [--grammar-dir <dir>] [--weights <file>] [--param name=value]... [--jsonl [--evidence]]
    \\  lasp version
    \\  lasp help
    \\
    \\Flags:
    \\  -g, --grammar <path>   Grammar TOML file (structural parsing)
    \\      --grammar-dir <d>  Grammar directory: run every grammar in it (parse-dir, or one file)
    \\  -n, --node <type>      Emit only events of this type (case-insensitive)
    \\      --jsonl          Emit NDJSON (one JSON value per line)
    \\      --field <name>     Print one field value per event (e.g. --field callee)
    \\      --format <tpl>     Print one line per event from a template ({line} {name})
    \\      --resemble         Annotate alternatives with grammar-projected token resemblance
    \\  -V, --version          Print the version and exit
    \\  -h, --help             Print help and exit
    \\
    \\Stdin: use '-' as the file path to read source from standard input.
    \\
    \\Grammars are TOML files with sections [language], [keywords], [[patterns]],
    \\[blocks], [weights], [comments], and [[patterns.constraints]].
    \\
;

pub const parse_help_text =
    \\lasp parse - parse a single file into structural or token events
    \\
    \\Usage:
    \\  lasp parse <file|-> [-g <grammar.toml> | --grammar-dir <dir>] [-n <type>] [--names-only] [--jsonl] [--field <name>] [--format <template>]
    \\
    \\Arguments:
    \\  <file|->   Source file path, or '-' to read from standard input
    \\
    \\Flags:
    \\  -g, --grammar <path>   Grammar TOML file; omit for raw token output
    \\      --grammar-dir <d>  Run every grammar in the directory, ignoring extensions
    \\  -n, --node <type>      Emit only events of this type (case-insensitive)
    \\      --jsonl          Emit NDJSON (one JSON value per line)
    \\      --field <name>     Print one field value per event (e.g. --field callee)
    \\      --format <tpl>     Print one line per event from a template ({line} {name})
    \\      --resemble         Annotate alternatives with grammar-projected token resemblance
    \\      --provenance       Emit the pattern index as "pattern": N in JSON
    \\      --tokens           Print the grammar's token stream instead of events
    \\
;

pub const parse_dir_help_text =
    \\lasp parse-dir - parse all files in a directory
    \\
    \\Usage:
    \\  lasp parse-dir <dir> [--grammar-dir <dir>] [--jsonl] [--field <name>] [--format <template>]
    \\
    \\Arguments:
    \\  <dir>   Directory to parse
    \\
    \\Flags:
    \\      --grammar-dir <d>  Run every grammar in the directory, ignoring extensions
    \\      --jsonl          Emit NDJSON (one JSON value per line)
    \\      --field <name>     Print one field value per event (e.g. --field callee)
    \\      --format <tpl>     Print one line per event from a template ({file}:{line})
    \\      --alternatives     Emit candidate alternatives for every event
    \\      --resemble         Annotate alternatives with grammar-projected token resemblance
    \\      --provenance       Emit the pattern index as "pattern": N in JSON
    \\
;

pub const calibrate_help_text =
    \\lasp calibrate - measure per-pattern specificity from a labeled corpus
    \\
    \\Usage:
    \\  lasp calibrate <corpus-dir> --grammar-dir <dir> [-o <path>]
    \\
    \\Arguments:
    \\  <corpus-dir>   Directory of source files to label and measure
    \\
    \\Flags:
    \\      --grammar-dir <dir>   Grammar directory (required); a grammar needs [language] name to be measured
    \\  -o, --output <path>       Write the weights table to a file instead of stdout
    \\
;

pub const regions_help_text =
    \\lasp regions - discover which grammars explain which parts of a file
    \\
    \\Usage:
    \\  lasp regions <file|-> [--grammar-dir <dir>] [--weights <file>] [--param name=value]... [--jsonl [--evidence]]
    \\
    \\Arguments:
    \\  <file|->   Source file path, or '-' to read from standard input
    \\
    \\Flags:
    \\      --grammar-dir <d>  Grammar directory (default: .lasp/grammars); every grammar runs
    \\      --weights <path>   Specificity weights table (default: .lasp/weights.toml when present)
    \\      --param <name=v>   Override a threshold; repeatable (window, min_cov, margin, ...)
    \\      --jsonl            Emit NDJSON: one params record, then region records
    \\      --evidence         With --jsonl, add one evidence record per non-blank line
    \\  -V, --version          Print the version and exit
    \\
;

pub const query_help_text =
    \\lasp query - filter structural events with a CSS-like selector
    \\
    \\Usage:
    \\  lasp query <selector> <file|-> [-g <grammar.toml> | --grammar-dir <dir>] [--names-only] [--jsonl] [--field <name>] [--format <template>]
    \\
    \\Arguments:
    \\  <selector>   e.g. 'function', 'function[name="foo"]', '*[confidence>0.8]'
    \\  <file|->     Source file path, or '-' to read from standard input
    \\
    \\Flags:
    \\  -g, --grammar <path>   Grammar TOML file; or use --grammar-dir, or a matching default
    \\      --grammar-dir <d>  Run every grammar in the directory, ignoring extensions
    \\      --jsonl          Emit NDJSON (one JSON value per line)
    \\      --field <name>     Print one field value per event (e.g. --field callee)
    \\      --format <tpl>     Print one line per event from a template ({type}:{callee})
    \\      --provenance       Emit the pattern index as "pattern": N in JSON
    \\
;

pub const enclosing_help_text =
    \\lasp enclosing - find the innermost structural event covering a line
    \\
    \\Usage:
    \\  lasp enclosing <file|-> <line> [-g <grammar.toml> | --grammar-dir <dir>] [-n <type>] [--all] [--names-only] [--jsonl] [--field <name>] [--format <template>]
    \\
    \\Arguments:
    \\  <file|->   Source file path, or '-' to read from standard input
    \\  <line>     1-based line number
    \\
    \\Flags:
    \\  -g, --grammar <path>   Grammar TOML file; or use --grammar-dir, or a matching default
    \\      --grammar-dir <d>  Run every grammar in the directory, ignoring extensions
    \\  -n, --node <type>      Consider only events of this type (case-insensitive)
    \\      --all              Print every containing event, outermost first
    \\      --names-only       Print the first capture of each event, one per line
    \\      --field <name>     Print one field value per event (e.g. --field name)
    \\      --format <tpl>     Print one line per event from a template ({line} {name})
    \\      --jsonl            Emit NDJSON (one JSON value per line)
    \\      --provenance       Emit the pattern index as "pattern": N in JSON
    \\
    \\No containing event is an empty result with exit code 0.
    \\
;

/// Returns the help text for a given topic. null → general help.
pub fn helpText(topic: ?Command) []const u8 {
    const t = topic orelse return general_help_text;
    for (command_specs) |s| {
        if (s.command == t) return s.help;
    }
    return general_help_text;
}

/// Returns a human-readable error message for a CliError.
pub fn formatCliError(err: CliError) []const u8 {
    return switch (err) {
        error.GrammarAndGrammarDir => "-g/--grammar and --grammar-dir are mutually exclusive",
        error.NoCommand => general_help_text,
        error.UnrecognizedCommand => "unrecognized command",
        error.UnrecognizedFlag => "unrecognized flag",
        error.MissingFilePath => "command requires a file path",
        error.MissingDirectoryPath => "parse-dir command requires a directory path",
        error.MissingCorpusPath => "calibrate command requires a corpus directory",
        // Body after the flag name; `formatCliErrorDetail` always prefixes
        // `ErrorDetail.flag` (Req 20.5).
        error.MissingFlagValue => "requires a value",
        error.MissingSelectorString => "query command requires a selector string",
        error.MissingLineNumber => "enclosing command requires a line number",
        error.AlternativesOnQuery => "--alternatives is supported on the parse command only",
        error.ResembleOnQuery => "--resemble is supported on the parse command only",
        error.JsonlWithNamesOnly => "--jsonl and --names-only are mutually exclusive",
        error.NamesOnlyOnParseDir => "--names-only is not supported on parse-dir",
        error.GrammarOnParseDir => "-g/--grammar is not supported on parse-dir; use --grammar-dir",
        error.AlternativesWithLineOutput => "--alternatives is only valid with JSON output",
        error.ResembleWithLineOutput => "--resemble is only valid with JSON output",
        error.JsonlOnNonOutputCommand => "--jsonl is only supported on parse, parse-dir, and query commands",
        error.EmptyFieldName => "--field requires a non-empty name",
        error.FieldAndFormatConflict => "--field and --format are mutually exclusive",
        error.FieldOrFormatWithNamesOnly => "--field/--format and --names-only are mutually exclusive",
        error.FieldOrFormatWithJsonl => "--field/--format and --jsonl are mutually exclusive",
        error.ProvenanceWithLineOutput => "--provenance is only valid with JSON output",
        error.TokensWithNamesOnly => "--tokens and --names-only are mutually exclusive",
        error.TokensWithField => "--tokens and --field are mutually exclusive",
        error.TokensWithFormat => "--tokens and --format are mutually exclusive",
        error.TokensWithAlternatives => "--tokens and --alternatives are mutually exclusive",
        error.TokensWithResemble => "--tokens and --resemble are mutually exclusive",
        error.TokensWithProvenance => "--tokens and --provenance are mutually exclusive",
        error.TokensOnParseDir => "--tokens is only supported on parse",
        error.FieldOrFormatOnNonOutputCommand => "--field/--format is only supported on parse, parse-dir, query, and enclosing commands",
        error.InvalidTemplate => "invalid --format template",
        error.OutOfMemory => "out of memory",
    };
}

/// `formatCliError`, with the template byte offset `parseArgsDetail` recorded.
/// Every message body still comes from `formatCliError`; the `error: ` prefix
/// stays in `diagnostics.errorLineFormat` (Req 10.5).
pub fn formatCliErrorDetail(err: CliError, detail: ErrorDetail, buf: []u8) []const u8 {
    if (err == error.MissingFlagValue)
        return std.fmt.bufPrint(buf, "{s} {s}", .{ detail.flag, formatCliError(err) }) catch formatCliError(err);
    if (err != error.InvalidTemplate) return formatCliError(err);
    const body = if (detail.empty)
        std.fmt.bufPrint(buf, "invalid --format template: empty placeholder at byte {d}", .{detail.offset}) catch
            return formatCliError(err)
    else if (detail.close)
        std.fmt.bufPrint(buf, "invalid --format template: unescaped '}}' at byte {d}", .{detail.offset}) catch
            return formatCliError(err)
    else
        std.fmt.bufPrint(buf, "invalid --format template: unescaped '{{' at byte {d}", .{detail.offset}) catch
            return formatCliError(err);
    return body;
}

/// One optional flag: its accepted spellings and what it does.
const FlagKind = union(enum) {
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

const Slot = enum { grammar_path, grammar_dir, node_filter, target_path, query_selector, line_text, field_name, format_template_text, output_path, weights_path };
/// Appendable value slots, one list per slot in `ParsedArgs`.
const ListSlot = enum { params };
const BoolSlot = enum { names_only, jsonl, alternatives, resemble, list_all, has_field, has_format, has_grammar_file, has_grammar_dir, provenance, tokens, evidence };

const FlagSpec = struct {
    spellings: []const []const u8,
    kind: FlagKind,
};

/// Flags accepted by `parse` and `parse-dir`.
const parse_flag_specs = [_]FlagSpec{
    .{ .spellings = &.{ "--grammar", "-g" }, .kind = .{ .value = .grammar_path } },
    .{ .spellings = &.{"--grammar-dir"}, .kind = .{ .value = .grammar_dir } },
    .{ .spellings = &.{ "--node", "-n" }, .kind = .{ .value = .node_filter } },
    .{ .spellings = &.{"--names-only"}, .kind = .{ .flag = .names_only } },
    .{ .spellings = &.{"--jsonl"}, .kind = .{ .flag = .jsonl } },
    .{ .spellings = &.{"--field"}, .kind = .{ .value = .field_name } },
    .{ .spellings = &.{"--format"}, .kind = .{ .value = .format_template_text } },
    .{ .spellings = &.{"--alternatives"}, .kind = .{ .flag = .alternatives } },
    .{ .spellings = &.{"--resemble"}, .kind = .{ .flag = .resemble } },
    .{ .spellings = &.{"--provenance"}, .kind = .{ .flag = .provenance } },
    .{ .spellings = &.{"--tokens"}, .kind = .{ .flag = .tokens } },
    .{ .spellings = &.{ "--version", "-V" }, .kind = .version },
};

/// Flags accepted by `parse-dir`: `parse_flag_specs` with `-g/--grammar` (row 0)
/// turned into a reject row, because the directory grammars come from
/// `--grammar-dir` or the default directory.
const parse_dir_flag_specs = blk: {
    var specs = parse_flag_specs;
    specs[0] = .{ .spellings = parse_flag_specs[0].spellings, .kind = .{ .reject = error.GrammarOnParseDir } };
    break :blk specs;
};
/// Flags accepted by `query` (which rejects the parse-only annotations).
const query_flag_specs = [_]FlagSpec{
    .{ .spellings = &.{ "--grammar", "-g" }, .kind = .{ .value = .grammar_path } },
    .{ .spellings = &.{"--names-only"}, .kind = .{ .flag = .names_only } },
    .{ .spellings = &.{"--jsonl"}, .kind = .{ .flag = .jsonl } },
    .{ .spellings = &.{"--field"}, .kind = .{ .value = .field_name } },
    .{ .spellings = &.{"--format"}, .kind = .{ .value = .format_template_text } },
    .{ .spellings = &.{ "--node", "-n" }, .kind = .{ .value = .node_filter } },
    .{ .spellings = &.{"--grammar-dir"}, .kind = .{ .value = .grammar_dir } },
    .{ .spellings = &.{"--alternatives"}, .kind = .{ .reject = error.AlternativesOnQuery } },
    .{ .spellings = &.{"--resemble"}, .kind = .{ .reject = error.ResembleOnQuery } },
    .{ .spellings = &.{"--provenance"}, .kind = .{ .flag = .provenance } },
    .{ .spellings = &.{ "--version", "-V" }, .kind = .version },
};

/// Flags accepted by `enclosing` (which rejects the parse-only annotations).
const enclosing_flag_specs = [_]FlagSpec{
    .{ .spellings = &.{ "--grammar", "-g" }, .kind = .{ .value = .grammar_path } },
    .{ .spellings = &.{"--grammar-dir"}, .kind = .{ .value = .grammar_dir } },
    .{ .spellings = &.{ "--node", "-n" }, .kind = .{ .value = .node_filter } },
    .{ .spellings = &.{"--all"}, .kind = .{ .flag = .list_all } },
    .{ .spellings = &.{"--names-only"}, .kind = .{ .flag = .names_only } },
    .{ .spellings = &.{"--jsonl"}, .kind = .{ .flag = .jsonl } },
    .{ .spellings = &.{"--field"}, .kind = .{ .value = .field_name } },
    .{ .spellings = &.{"--format"}, .kind = .{ .value = .format_template_text } },
    .{ .spellings = &.{"--alternatives"}, .kind = .{ .reject = error.AlternativesOnQuery } },
    .{ .spellings = &.{"--resemble"}, .kind = .{ .reject = error.ResembleOnQuery } },
    .{ .spellings = &.{"--provenance"}, .kind = .{ .flag = .provenance } },
    .{ .spellings = &.{ "--version", "-V" }, .kind = .version },
};

/// Flags accepted by `calibrate`.
const calibrate_flag_specs = [_]FlagSpec{
    .{ .spellings = &.{"--grammar-dir"}, .kind = .{ .value = .grammar_dir } },
    .{ .spellings = &.{ "--output", "-o" }, .kind = .{ .value = .output_path } },
    .{ .spellings = &.{ "--version", "-V" }, .kind = .version },
};

/// Flags accepted by `regions`.
const regions_flag_specs = [_]FlagSpec{
    .{ .spellings = &.{"--grammar-dir"}, .kind = .{ .value = .grammar_dir } },
    .{ .spellings = &.{"--weights"}, .kind = .{ .value = .weights_path } },
    .{ .spellings = &.{"--param"}, .kind = .{ .values = .params } },
    .{ .spellings = &.{"--jsonl"}, .kind = .{ .flag = .jsonl } },
    .{ .spellings = &.{"--evidence"}, .kind = .{ .flag = .evidence } },
    .{ .spellings = &.{ "--version", "-V" }, .kind = .version },
};
/// One positional argument's destination and the error when it is absent.
const PositionalSpec = struct {
    slot: Slot,
    missing: CliError,
};

/// Two boolean slots that may not both be set.
const ConflictSpec = struct {
    a: BoolSlot,
    b: BoolSlot,
    err: CliError,
};

/// A boolean slot a command does not accept. Checked after the conflicts, so a
/// conflict outranks a forbid (design D6).
const ForbidSpec = struct {
    slot: BoolSlot,
    err: CliError,
};

/// A flag that has an effect only when a grammar applies: the command rejects
/// it, naming `fix`, when the target resolves to no grammar.
const NeedsGrammarSpec = struct {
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
/// forbids and help.
const CommandSpec = struct {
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
    /// Flags accepted only when a grammar applies; checked once the grammars are resolved.
    needs_grammar: []const NeedsGrammarSpec = &.{},
    help: []const u8,
    /// Accepted spellings deliberately absent from `help`; the help-coverage
    /// test skips them (design D8-C).
    help_exempt: []const []const u8 = &.{},
};

const command_specs = [_]CommandSpec{
    .{
        .command = .parse,
        .name = "parse",
        .positionals = &.{.{ .slot = .target_path, .missing = error.MissingFilePath }},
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
        .needs_grammar = &.{
            .{ .flag = "--field", .fix = fix_parse, .fix_stdin = fix_parse_stdin },
            .{ .flag = "--format", .fix = fix_parse, .fix_stdin = fix_parse_stdin },
            .{ .flag = "--node", .fix = "-g/--grammar, --grammar-dir, --tokens, or add grammars to .lasp/grammars", .fix_stdin = "-g/--grammar, --grammar-dir, or --tokens", .with_tokens = true },
            .{ .flag = "--names-only", .fix = fix_parse, .fix_stdin = fix_parse_stdin },
            .{ .flag = "--alternatives", .fix = fix_parse, .fix_stdin = fix_parse_stdin },
            .{ .flag = "--resemble", .fix = fix_parse, .fix_stdin = fix_parse_stdin },
            .{ .flag = "--provenance", .fix = fix_parse, .fix_stdin = fix_parse_stdin },
        },
        .help = parse_help_text,
        // Accepted; absent from help, documented in AGENT_USAGE.md.
        .help_exempt = &.{"--alternatives"},
    },
    .{
        .command = .parse_dir,
        .name = "parse-dir",
        .positionals = &.{.{ .slot = .target_path, .missing = error.MissingDirectoryPath }},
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
        .forbids = &.{ .{ .slot = .names_only, .err = error.NamesOnlyOnParseDir }, .{ .slot = .tokens, .err = error.TokensOnParseDir } },
        .needs_grammar = &.{
            .{ .flag = "--field", .fix = fix_dir },
            .{ .flag = "--format", .fix = fix_dir },
            .{ .flag = "--node", .fix = fix_dir },
            .{ .flag = "--alternatives", .fix = fix_dir },
            .{ .flag = "--resemble", .fix = fix_dir },
            .{ .flag = "--provenance", .fix = fix_dir },
        },
        .help = parse_dir_help_text,
        // `-n` stays exempt: accepted, absent from help, documented in AGENT_USAGE.md.
        .help_exempt = &.{ "-n", "--node" },
    },
    .{
        .command = .query,
        .name = "query",
        .positionals = &.{
            .{ .slot = .query_selector, .missing = error.MissingSelectorString },
            .{ .slot = .target_path, .missing = error.MissingFilePath },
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
        .help = query_help_text,
        // Accepted; absent from help, documented in AGENT_USAGE.md (D8 table).
        .help_exempt = &.{ "-n", "--node" },
    },
    .{
        .command = .enclosing,
        .name = "enclosing",
        .positionals = &.{
            .{ .slot = .target_path, .missing = error.MissingFilePath },
            .{ .slot = .line_text, .missing = error.MissingLineNumber },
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
        .help = enclosing_help_text,
    },
    .{
        .command = .calibrate,
        .name = "calibrate",
        .positionals = &.{.{ .slot = .target_path, .missing = error.MissingCorpusPath }},
        .flags = &calibrate_flag_specs,
        .help = calibrate_help_text,
    },
    .{
        .command = .regions,
        .name = "regions",
        .positionals = &.{.{ .slot = .target_path, .missing = error.MissingFilePath }},
        .flags = &regions_flag_specs,
        .help = regions_help_text,
    },
    .{
        .command = .version,
        .name = "version",
        .aliases = &.{ "--version", "-V" },
        .global = true,
        .help = general_help_text,
    },
    .{
        .command = .help,
        .name = "help",
        .global = true,
        .help = general_help_text,
    },
};

/// The message for the first flag in `parsed` that has no effect because no
/// grammar applies, or null. The caller checks this only when no grammar
/// applies (after the target is read and the grammars are resolved).
pub fn ignoredWithoutGrammar(parsed: ParsedArgs, buf: []u8) ?[]const u8 {
    specs: for (command_specs) |spec| {
        if (spec.command != parsed.command) continue :specs;
        rules: for (spec.needs_grammar) |r| {
            if (!flagUsed(spec, &parsed, r.flag)) continue :rules;
            if (r.with_tokens and parsed.flags.tokens) continue :rules;
            const stdin = std.mem.eql(u8, parsed.target_path, "-");
            const fix = if (stdin) r.fix_stdin orelse r.fix else r.fix;
            return std.fmt.bufPrint(buf, "{s} has no effect on {s} without a grammar; pass {s}", .{ r.flag, spec.name, fix }) catch "flag has no effect without a grammar";
        }
    }
    return null;
}
/// True when `parsed` set the flag with long spelling `long`, read through the
/// slot the command's own flag row names for it.
fn flagUsed(spec: CommandSpec, parsed: *const ParsedArgs, long: []const u8) bool {
    for (spec.flags) |f| {
        if (!std.mem.eql(u8, longSpelling(f), long)) continue;
        return switch (f.kind) {
            .flag => |slot| slotEnabled(parsed, slot),
            .value => |slot| slotValue(parsed, slot) != null,
            else => false,
        };
    }
    return false;
}
fn matchesAny(spellings: []const []const u8, arg: []const u8) bool {
    for (spellings) |s| {
        if (std.mem.eql(u8, s, arg)) return true;
    }
    return false;
}

fn setSlot(out: *ParsedArgs, slot: Slot, value: []const u8) void {
    switch (slot) {
        .grammar_path => {
            out.grammar = .{ .file = value };
            out.has_grammar_file = true;
        },
        .grammar_dir => {
            out.grammar = .{ .dir = value };
            out.has_grammar_dir = true;
        },
        .node_filter => out.node_filter = value,
        .target_path => out.target_path = value,
        .query_selector => out.query_selector = value,
        .line_text => out.line_text = value,
        .field_name => out.field_name = value,
        .format_template_text => out.format_template_text = value,
        .output_path => out.output_path = value,
        .weights_path => out.weights_path = value,
    }
}

/// The value `setSlot` stored in `slot`, or null when the flag was not given.
fn slotValue(out: *const ParsedArgs, slot: Slot) ?[]const u8 {
    return switch (slot) {
        .grammar_path => if (out.grammar) |g| switch (g) {
            .file => |p| p,
            .dir => null,
        } else null,
        .grammar_dir => if (out.grammar) |g| switch (g) {
            .dir => |p| p,
            .file => null,
        } else null,
        .node_filter => out.node_filter,
        .target_path => out.target_path,
        .query_selector => out.query_selector,
        .line_text => out.line_text,
        .field_name => out.field_name,
        .format_template_text => out.format_template_text,
        .output_path => out.output_path,
        .weights_path => out.weights_path,
    };
}
/// Appends one occurrence of a repeatable value flag to its list slot.
fn appendSlot(allocator: std.mem.Allocator, out: *ParsedArgs, slot: ListSlot, value: []const u8) !void {
    switch (slot) {
        .params => try out.params.append(allocator, value),
    }
}

fn setBoolSlot(out: *ParsedArgs, slot: BoolSlot, value: bool) void {
    switch (slot) {
        .names_only => out.flags.names_only = value,
        .jsonl => out.flags.jsonl = value,
        .alternatives => out.flags.alternatives = value,
        .resemble => out.flags.resemble = value,
        .provenance => out.flags.provenance = value,
        .tokens => out.flags.tokens = value,
        .evidence => out.flags.evidence = value,
        .list_all => out.flags.list_all = value,
        // Derived from the string slots; never stored (see `slotEnabled`).
        .has_field, .has_format, .has_grammar_file, .has_grammar_dir => unreachable,
    }
}

fn slotEnabled(out: *const ParsedArgs, slot: BoolSlot) bool {
    return switch (slot) {
        .names_only => out.flags.names_only,
        .jsonl => out.flags.jsonl,
        .alternatives => out.flags.alternatives,
        .resemble => out.flags.resemble,
        .provenance => out.flags.provenance,
        .tokens => out.flags.tokens,
        .evidence => out.flags.evidence,
        .list_all => out.flags.list_all,
        .has_field => out.field_name != null,
        .has_format => out.format_template_text != null,
        .has_grammar_file => out.has_grammar_file,
        .has_grammar_dir => out.has_grammar_dir,
    };
}

fn findSpec(name: []const u8) ?CommandSpec {
    for (command_specs) |s| {
        if (std.mem.eql(u8, s.name, name)) return s;
        for (s.aliases) |a| {
            if (std.mem.eql(u8, a, name)) return s;
        }
    }
    return null;
}

/// The long spelling of a value flag (`-n` reports `--node`).
fn longSpelling(spec: FlagSpec) []const u8 {
    for (spec.spellings) |s| {
        if (std.mem.startsWith(u8, s, "--")) return s;
    }
    return spec.spellings[0];
}

/// True when `arg` is any flag spelling of this command.
fn isFlagSpelling(specs: []const FlagSpec, arg: []const u8) bool {
    for (specs) |s| {
        if (matchesAny(s.spellings, arg)) return true;
    }
    return false;
}

/// Records which flag is missing its value and returns the error.
fn missingValue(spec: FlagSpec, detail: *ErrorDetail) CliError {
    detail.flag = longSpelling(spec);
    return error.MissingFlagValue;
}

/// Scans `args[start..]` against `specs`, writing each flag into `out`.
/// Returns `null` when the scan completes, or a finished `ParsedArgs` when a
/// version flag short-circuits the command. `out` is only read for the
/// `--jsonl`-before-`--version` check.
fn scanFlags(
    allocator: std.mem.Allocator,
    args: []const []const u8,
    start: usize,
    specs: []const FlagSpec,
    out: *ParsedArgs,
    detail: *ErrorDetail,
) CliError!?ParsedArgs {
    var i: usize = start;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        specs: for (specs) |spec| {
            if (!matchesAny(spec.spellings, arg)) continue :specs;
            switch (spec.kind) {
                .value => |slot| {
                    i += 1;
                    if (i >= args.len) return missingValue(spec, detail);
                    // A following flag spelling of this command is a missing value.
                    if (isFlagSpelling(specs, args[i])) return missingValue(spec, detail);
                    setSlot(out, slot, args[i]);
                },
                .values => |slot| {
                    i += 1;
                    if (i >= args.len) return missingValue(spec, detail);
                    if (isFlagSpelling(specs, args[i])) return missingValue(spec, detail);
                    try appendSlot(allocator, out, slot, args[i]);
                },
                .flag => |slot| setBoolSlot(out, slot, true),
                .reject => |err| return err,
                .version => {
                    if (out.flags.jsonl or hasJsonl(args)) return error.JsonlOnNonOutputCommand;
                    return ParsedArgs{ .command = .version, .target_path = "" };
                },
            }
            break;
        } else return error.UnrecognizedFlag;
    }
    return null;
}

/// Parses command-line arguments into a ParsedArgs struct.
/// Receives args[1..] (binary name already stripped).
/// Returns CliError on invalid input. Does not allocate.
pub fn parseArgs(args: []const []const u8) CliError!ParsedArgs {
    var detail: ErrorDetail = .{};
    return parseArgsAlloc(std.heap.page_allocator, args, &detail);
}

/// `parseArgs`, with an allocator for the compiled `--format` template and
/// the `ErrorDetail` the template error carries (Req 4.6: the template is
/// validated before any source file or grammar is read).
pub fn parseArgsAlloc(
    allocator: std.mem.Allocator,
    args: []const []const u8,
    detail: *ErrorDetail,
) CliError!ParsedArgs {
    if (args.len == 0) return error.NoCommand;

    // Global prescan — help/version precedence and the
    // `--jsonl`/`--field`/`--format`-with-help/version rejections run before
    // command lookup.
    if (hasJsonl(args) and (hasAnyFlag(args, "--version", "-V") or helpScan(args)))
        return error.JsonlOnNonOutputCommand;
    if (hasAnyFlag(args, "--field", "--format") and (hasAnyFlag(args, "--version", "-V") or helpScan(args)))
        return error.FieldOrFormatOnNonOutputCommand;
    if (helpScan(args)) {
        if (hasJsonl(args)) return error.JsonlOnNonOutputCommand;
        if (hasAnyFlag(args, "--field", "--format")) return error.FieldOrFormatOnNonOutputCommand;
        return ParsedArgs{
            .command = .help,
            .target_path = "",
            .help_topic = parseSubcommand(args[0]),
        };
    }

    const spec = findSpec(args[0]) orelse return error.UnrecognizedCommand;
    if (spec.global) {
        if (hasJsonl(args)) return error.JsonlOnNonOutputCommand;
        if (hasAnyFlag(args, "--field", "--format")) return error.FieldOrFormatOnNonOutputCommand;
        return ParsedArgs{ .command = spec.command, .target_path = "" };
    }

    var parsed = ParsedArgs{ .command = spec.command, .target_path = "" };
    var i: usize = 1;
    for (spec.positionals) |p| {
        if (i >= args.len) return p.missing;
        setSlot(&parsed, p.slot, args[i]);
        i += 1;
    }
    if (try scanFlags(allocator, args, i, spec.flags, &parsed, detail)) |early| return early;
    try applyLineRender(allocator, &parsed, detail);

    for (spec.conflicts) |c| {
        if (slotEnabled(&parsed, c.a) and slotEnabled(&parsed, c.b)) return c.err;
    }
    for (spec.forbids) |f| {
        if (slotEnabled(&parsed, f.slot)) return f.err;
    }
    return parsed;
}

/// The one place the three line-output facts become the single render spec.
fn applyLineRender(allocator: std.mem.Allocator, out: *ParsedArgs, detail: *ErrorDetail) CliError!void {
    if (out.format_template_text) |text| {
        switch (line_render.compileTemplate(text, allocator) catch return error.OutOfMemory) {
            .ok => |t| out.line_render = .{ .format = t },
            .invalid => |e| {
                detail.* = .{ .offset = e.offset, .empty = e.empty, .close = e.close };
                return error.InvalidTemplate;
            },
        }
        return;
    }
    if (out.field_name) |name| {
        if (name.len == 0) return error.EmptyFieldName;
        out.line_render = .{ .field = name };
        return;
    }
    if (out.flags.names_only) out.line_render = .names_only;
}

fn parseCommand(arg: []const u8) ?Command {
    return (findSpec(arg) orelse return null).command;
}

/// Returns true if `arg` is the `--help` or `-h` flag (exact string equality).
pub fn isHelpFlag(arg: []const u8) bool {
    return std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h");
}

/// Returns true if any argument in `args` is a Help_Flag.
/// Pure, allocation-free linear scan.
pub fn helpScan(args: []const []const u8) bool {
    for (args) |arg| {
        if (isHelpFlag(arg)) return true;
    }
    return false;
}

/// True when any argument equals `name`.
fn hasFlag(args: []const []const u8, name: []const u8) bool {
    return matchesAny(args, name);
}

/// True when any argument equals `a` or `b`.
fn hasAnyFlag(args: []const []const u8, a: []const u8, b: []const u8) bool {
    for (args) |arg| {
        if (std.mem.eql(u8, arg, a) or std.mem.eql(u8, arg, b)) return true;
    }
    return false;
}

/// Returns true if any argument in `args` is the `--jsonl` flag.
fn hasJsonl(args: []const []const u8) bool {
    return hasFlag(args, "--jsonl");
}

/// Maps a token to a subcommand topic (only `parse`/`parse-dir`/`query`).
/// Returns `null` for any other input (including `help`, `version`, `--help`, etc.).
pub fn parseSubcommand(arg: []const u8) ?Command {
    const s = findSpec(arg) orelse return null;
    return if (s.global) null else s.command;
}

// --- Unit Tests ---

const testing = std.testing;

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
    try testing.expect(std.mem.eql(u8, helpText(.calibrate), calibrate_help_text));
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

const minish = @import("minish");
const gen = minish.gen;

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
    try testing.expectEqualStrings(error_text, general_help_text);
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

test "general_help_text contains all command names" {
    const help = general_help_text;
    try testing.expect(std.mem.indexOf(u8, help, "parse") != null);
    try testing.expect(std.mem.indexOf(u8, help, "parse-dir") != null);
    try testing.expect(std.mem.indexOf(u8, help, "query") != null);
    try testing.expect(std.mem.indexOf(u8, help, "version") != null);
    try testing.expect(std.mem.indexOf(u8, help, "help") != null);
}

test "general_help_text contains all flag spellings" {
    const help = general_help_text;
    // -g/--grammar flags
    try testing.expect(std.mem.indexOf(u8, help, "-g") != null);
    try testing.expect(std.mem.indexOf(u8, help, "--grammar") != null);
    // --grammar-dir flag
    try testing.expect(std.mem.indexOf(u8, help, "--grammar-dir") != null);
    // -n/--node flags
    try testing.expect(std.mem.indexOf(u8, help, "-n") != null);
    try testing.expect(std.mem.indexOf(u8, help, "--node") != null);
    // --names-only flag
    try testing.expect(std.mem.indexOf(u8, help, "--names-only") != null);
    // -V/--version flags
    try testing.expect(std.mem.indexOf(u8, help, "-V") != null);
    try testing.expect(std.mem.indexOf(u8, help, "--version") != null);
    // -h/--help flags
    try testing.expect(std.mem.indexOf(u8, help, "-h") != null);
    try testing.expect(std.mem.indexOf(u8, help, "--help") != null);
}

test "general_help_text contains stdin '-' note" {
    const help = general_help_text;
    try testing.expect(std.mem.indexOf(u8, help, "Stdin:") != null);
    try testing.expect(std.mem.indexOf(u8, help, "'-'") != null);
}

test "general_help_text contains all grammar section tokens" {
    const help = general_help_text;
    try testing.expect(std.mem.indexOf(u8, help, "[language]") != null);
    try testing.expect(std.mem.indexOf(u8, help, "[keywords]") != null);
    try testing.expect(std.mem.indexOf(u8, help, "[[patterns]]") != null);
    try testing.expect(std.mem.indexOf(u8, help, "[blocks]") != null);
    try testing.expect(std.mem.indexOf(u8, help, "[weights]") != null);
    try testing.expect(std.mem.indexOf(u8, help, "[comments]") != null);
    try testing.expect(std.mem.indexOf(u8, help, "[[patterns.constraints]]") != null);
}

test "query_help_text mentions selector argument and -g flag" {
    const help = query_help_text;
    try testing.expect(std.mem.indexOf(u8, help, "<selector>") != null);
    try testing.expect(std.mem.indexOf(u8, help, "-g") != null);
    try testing.expect(std.mem.indexOf(u8, help, "--grammar") != null);
}

test "parse_help_text mentions -n/--node and --names-only flags" {
    const help = parse_help_text;
    try testing.expect(std.mem.indexOf(u8, help, "-n") != null);
    try testing.expect(std.mem.indexOf(u8, help, "--node") != null);
    try testing.expect(std.mem.indexOf(u8, help, "--names-only") != null);
}

test "parse_dir_help_text mentions --grammar-dir flag" {
    const help = parse_dir_help_text;
    try testing.expect(std.mem.indexOf(u8, help, "--grammar-dir") != null);
}

test "helpText function returns correct texts for various inputs" {
    // null returns general help text
    try testing.expect(std.mem.eql(u8, helpText(null), general_help_text));

    // .parse returns parse_help_text
    try testing.expect(std.mem.eql(u8, helpText(.parse), parse_help_text));

    // .parse_dir returns parse_dir_help_text
    try testing.expect(std.mem.eql(u8, helpText(.parse_dir), parse_dir_help_text));

    // .query returns query_help_text
    try testing.expect(std.mem.eql(u8, helpText(.query), query_help_text));

    // .version returns general_help_text (else clause)
    try testing.expect(std.mem.eql(u8, helpText(.version), general_help_text));

    // .help returns general_help_text (else clause)
    try testing.expect(std.mem.eql(u8, helpText(.help), general_help_text));
}

test "helpText function edge cases" {
    // Verify that all Command enum values are handled
    const commands = std.enums.values(Command);
    for (commands) |cmd| {
        _ = helpText(cmd); // Should not crash
    }

    // Verify null returns general help (already tested above)
    const null_help = helpText(null);
    try testing.expect(std.mem.eql(u8, null_help, general_help_text));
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
            const result = try parseArgs(args);
            try testing.expectEqual(result.command, .help);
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
    try testing.expect(std.mem.indexOf(u8, general_help_text, "--resemble") != null);
    try testing.expect(std.mem.indexOf(u8, parse_help_text, "--resemble") != null);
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
    try testing.expect(std.mem.indexOf(u8, general_help_text, "--jsonl") != null);
    try testing.expect(std.mem.indexOf(u8, parse_help_text, "--jsonl") != null);
    try testing.expect(std.mem.indexOf(u8, parse_dir_help_text, "--jsonl") != null);
    try testing.expect(std.mem.indexOf(u8, query_help_text, "--jsonl") != null);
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
    try testing.expectEqualStrings(enclosing_help_text, helpText(.enclosing));
    try testing.expectEqualStrings("enclosing command requires a line number", formatCliError(error.MissingLineNumber));
}

test "command_specs: every command has one spec and names round-trip" {
    for (command_specs) |s| {
        try testing.expect(parseCommand(s.name) == s.command);
        for (s.aliases) |a| try testing.expect(parseCommand(a) == s.command);
        if (s.global) {
            try testing.expect(parseSubcommand(s.name) == null);
        } else {
            try testing.expect(parseSubcommand(s.name) == s.command);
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

test "command_specs: help lists every documented flag spelling" {
    specs: for (command_specs) |s| {
        if (s.global) continue :specs;
        flags: for (s.flags) |f| {
            switch (f.kind) {
                .reject, .version => continue :flags,
                .flag => |slot| {
                    var forbidden = false;
                    for (s.forbids) |fb| {
                        if (fb.slot == slot) forbidden = true;
                    }
                    if (forbidden) continue :flags;
                },
                .value => {},
                .values => {},
            }
            spellings: for (f.spellings) |sp| {
                var exempt = false;
                for (s.help_exempt) |e| {
                    if (std.mem.eql(u8, e, sp)) exempt = true;
                }
                if (exempt) continue :spellings;
                try testing.expect(std.mem.indexOf(u8, s.help, sp) != null);
            }
        }
    }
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
test "needs_grammar rows name a flag the command accepts" {
    for (command_specs) |s| {
        for (s.needs_grammar) |r| {
            var found = false;
            for (s.flags) |f| {
                if (std.mem.eql(u8, longSpelling(f), r.flag)) {
                    found = true;
                    try testing.expect(f.kind == .flag or f.kind == .value);
                }
            }
            try testing.expect(found);
        }
    }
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
