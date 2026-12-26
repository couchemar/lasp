const help_render = @import("help_render");
const line_render = @import("line_render.zig");
const std = @import("std");
const table = @import("command_table");

pub const Command = table.Command;
pub const CliError = table.CliError;
const Slot = table.Slot;
const ListSlot = table.ListSlot;
const BoolSlot = table.BoolSlot;
const FlagSpec = table.FlagSpec;
const CommandSpec = table.CommandSpec;
pub const command_specs = table.command_specs;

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
    token_text: bool = false,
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

/// Extra detail a `CliError` cannot carry itself (the template byte offset).
pub const ErrorDetail = struct {
    offset: usize = 0,
    empty: bool = false,
    close: bool = false,
    /// Long spelling of the value flag whose value is missing.
    flag: []const u8 = "",
};

/// The general help, rendered from the command table at compile time.
const general_help: []const u8 = help_render.generalHelp();

/// Returns the help text for a given topic. null → general help.
pub fn helpText(topic: ?Command) []const u8 {
    const t = topic orelse return general_help;
    inline for (command_specs) |s| {
        if (s.command == t) {
            return if (s.global) general_help else comptime help_render.commandHelp(s);
        }
    }
    return general_help;
}

/// Returns a human-readable error message for a CliError.
pub fn formatCliError(err: CliError) []const u8 {
    return switch (err) {
        error.GrammarAndGrammarDir => "-g/--grammar and --grammar-dir are mutually exclusive",
        error.NoCommand => general_help,
        error.UnrecognizedCommand => "unrecognized command",
        // Body before the flag name; `formatCliErrorDetail` appends `ErrorDetail.flag`.
        error.FlagBeforeCommand => "expected a command before",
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
        error.TokenTextWithoutTokens => "--token-text requires --tokens",
        error.TokenTextOnParseDir => "--token-text is only supported on parse",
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
    if (err == error.FlagBeforeCommand)
        return std.fmt.bufPrint(buf, "{s} {s}", .{ formatCliError(err), detail.flag }) catch formatCliError(err);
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
        .token_text => out.flags.token_text = value,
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
        .token_text => out.flags.token_text,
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

/// True when `arg` may stand first: a command name or alias, or a global flag
/// spelling (`--help`, `-h`, `--version`, `-V`) from the command table.
fn isCommandToken(arg: []const u8) bool {
    if (findSpec(arg) != null) return true;
    for (table.general.global_flags) |g| {
        if (matchesAny(g.spellings, arg)) return true;
    }
    return false;
}
/// The error for a first token that is not a command: a leading flag is named
/// in `detail.flag`, anything else is an unrecognized command.
fn unknownCommand(arg: []const u8, detail: *ErrorDetail) CliError {
    if (arg.len > 1 and arg[0] == '-') {
        detail.flag = arg;
        return error.FlagBeforeCommand;
    }
    return error.UnrecognizedCommand;
}
const longSpelling = table.longSpelling;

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
pub fn scanFlags(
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
    if (hasJsonl(args) and (hasVersionFlag(args) or helpScan(args)))
        return error.JsonlOnNonOutputCommand;
    if (hasAnyFlag(args, "--field", "--format") and (hasVersionFlag(args) or helpScan(args)))
        return error.FieldOrFormatOnNonOutputCommand;
    if (helpScan(args)) {
        if (hasJsonl(args)) return error.JsonlOnNonOutputCommand;
        if (hasAnyFlag(args, "--field", "--format")) return error.FieldOrFormatOnNonOutputCommand;
        if (!isCommandToken(args[0])) return unknownCommand(args[0], detail);
        return ParsedArgs{
            .command = .help,
            .target_path = "",
            .help_topic = parseSubcommand(args[0]),
        };
    }

    const spec = findSpec(args[0]) orelse return unknownCommand(args[0], detail);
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
    for (spec.requires) |r| {
        if (slotEnabled(&parsed, r.slot) and !slotEnabled(&parsed, r.needs)) return r.err;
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

pub fn parseCommand(arg: []const u8) ?Command {
    return (findSpec(arg) orelse return null).command;
}

/// Returns true if `arg` is a spelling of the help global flag (exact string
/// equality against the command table's `help_spellings`).
pub fn isHelpFlag(arg: []const u8) bool {
    return matchesAny(table.general.help_spellings, arg);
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
    return hasFlag(args, a) or hasFlag(args, b);
}

/// Returns true if any argument in `args` is the `--jsonl` flag.
fn hasJsonl(args: []const []const u8) bool {
    return hasFlag(args, "--jsonl");
}

/// True when any argument is a spelling of the version global flag
/// (read from the command table, not hardcoded here).
fn hasVersionFlag(args: []const []const u8) bool {
    for (args) |arg| {
        if (matchesAny(table.general.version_spellings, arg)) return true;
    }
    return false;
}

/// Maps a token to a subcommand topic (only `parse`/`parse-dir`/`query`).
/// Returns `null` for any other input (including `help`, `version`, `--help`, etc.).
pub fn parseSubcommand(arg: []const u8) ?Command {
    const s = findSpec(arg) orelse return null;
    return if (s.global) null else s.command;
}
