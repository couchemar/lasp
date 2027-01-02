pub const agents_cmd = @import("cli/agents_cmd.zig");
const build_options = @import("build_options");
pub const calibrate = @import("cli/calibrate.zig");
pub const check_cmd = @import("cli/check_cmd.zig");
pub const cli = @import("cli/args.zig");
pub const diagnostics = @import("cli/diagnostics.zig");
pub const enclosing = @import("cli/enclosing.zig");
pub const engine = @import("parser/engine.zig");
pub const events = @import("parser/events.zig");
pub const grammar_compiler = @import("grammar/compiler.zig");
pub const json = @import("output/json.zig");
pub const line_render = @import("cli/line_render.zig");
pub const query_evaluator = @import("query/evaluator.zig");
pub const query_filter = @import("query/filter.zig");
pub const query_parser = @import("query/parser.zig");
pub const resemblance = @import("parser/resemblance.zig");
const std = @import("std");
pub const tokenizer = @import("parser/tokenizer.zig");
const tv = @import("grammar/token_vocab.zig");
const reportError = diagnostics.reportError;
const fatalError = diagnostics.fatalError;
pub const grammar_set = @import("cli/grammar_set.zig");
pub const output = @import("cli/output.zig");
pub const pipeline = @import("cli/pipeline.zig");
pub const regions_cmd = @import("cli/regions_cmd.zig");
pub const source_reader = @import("cli/source.zig");

pub fn main(init: std.process.Init) !void {
    const io = init.io;

    // 1. Set up arena allocator
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    // 2. Collect CLI args (skip binary name)
    var arg_list: std.ArrayList([]const u8) = .empty;
    var args_iter = try std.process.Args.Iterator.initAllocator(init.minimal.args, allocator);
    defer args_iter.deinit();
    _ = args_iter.next(); // skip binary name
    while (args_iter.next()) |arg| {
        try arg_list.append(allocator, arg);
    }

    // 3. Parse CLI args
    var arg_detail: cli.ErrorDetail = .{};
    const parsed = cli.parseArgsAlloc(allocator, arg_list.items, &arg_detail) catch |err| {
        var buf: [256]u8 = undefined;
        fatalError("{s}", .{cli.formatCliErrorDetail(err, arg_detail, &buf)});
    };

    // 4. Stdout setup
    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = output.stdoutWriter(std.Io.File.stdout(), io, &stdout_buffer);
    const stdout = &stdout_writer.interface;

    run(io, allocator, parsed, stdout) catch |err| switch (err) {
        error.WriteFailed => {
            // A broken pipe (downstream reader closed early) is a normal,
            // expected event in shell pipelines: exit quietly and successfully.
            // Any other write failure (or an unknown cause) stays fatal.
            if (output.shouldCleanExitOnWriteFailed(stdout_writer.err)) return;
            fatalError("{s}", .{@errorName(err)});
        },
        else => return err,
    };
}

/// Everything after stdout setup: help/version early returns, source read,
/// command dispatch, trailing newline, and final flush — verbatim from the
/// original `main` body so non-broken-pipe behavior is byte-identical.
fn run(
    io: std.Io,
    allocator: std.mem.Allocator,
    parsed: cli.ParsedArgs,
    stdout: *std.Io.Writer,
) !void {

    // 4.5 Help report: exits before version and before any file I/O (Req 3, 6).
    if (parsed.command == .help) {
        try stdout.writeAll(cli.helpText(parsed.help_topic));
        try stdout.flush();
        return;
    }

    // 5. Version report: exits before any file I/O
    if (parsed.command == .version) {
        try stdout.print("lasp {s}\n", .{build_options.version});
        try stdout.flush();
        return;
    }

    // 7. Dispatch based on command (source reads live inside the arms that
    // need them: query and single-file parse; parse-dir never reads its target
    // path as a file).
    switch (parsed.command) {
        .query => try runQuery(io, allocator, parsed, stdout),
        .parse, .enclosing => try runSingle(io, allocator, parsed, stdout),
        .parse_dir => try runParseDir(io, allocator, parsed, stdout),
        .calibrate => try calibrate.run(io, allocator, parsed, stdout),
        .regions => try regions_cmd.run(io, allocator, parsed, stdout),
        .check => try check_cmd.run(io, allocator, parsed, stdout),
        .agents => try agents_cmd.run(stdout),
        .version => unreachable,
        .help => unreachable,
    }
    try stdout.flush();
}

fn runQuery(io: std.Io, allocator: std.mem.Allocator, parsed: cli.ParsedArgs, stdout: *std.Io.Writer) !void {
    // A directory target selects directory mode; anything else (a file, a
    // missing path, or `-`) falls through to the single-file path.
    const root = std.Io.Dir.cwd().openDir(io, parsed.target_path, .{ .iterate = true }) catch null;
    if (root) |r| {
        r.close(io);
        return runQueryDir(io, allocator, parsed, stdout);
    }
    return runEvents(.{ .io = io, .allocator = allocator, .parsed = parsed, .stdout = stdout, .policy = .require_grammar, .select = selectQuery });
}

fn runQueryDir(io: std.Io, allocator: std.mem.Allocator, parsed: cli.ParsedArgs, stdout: *std.Io.Writer) !void {
    if (parsed.grammar) |g| {
        switch (g) {
            .file => fatalError("--grammar/-g is not supported when the target is a directory; use --grammar-dir", .{}),
            .dir => {},
        }
    }
    if (parsed.flags.names_only)
        fatalError("--names-only is not supported when the target is a directory", .{});
    return runDir(io, allocator, parsed, stdout, selectDirQuery);
}

fn runSingle(io: std.Io, allocator: std.mem.Allocator, parsed: cli.ParsedArgs, stdout: *std.Io.Writer) !void {
    const is_parse = parsed.command == .parse;
    return runEvents(.{
        .io = io,
        .allocator = allocator,
        .parsed = parsed,
        .stdout = stdout,
        .policy = if (is_parse) .raw_tokens_if_none else .require_grammar,
        .select = if (is_parse) selectParse else selectEnclosing,
    });
}

fn runParseDir(io: std.Io, allocator: std.mem.Allocator, parsed: cli.ParsedArgs, stdout: *std.Io.Writer) !void {
    return runDir(io, allocator, parsed, stdout, selectDirParse);
}

/// The shared shape of the single-target commands: load inputs, resolve the
/// framing, reject names-only with several grammars, build one DirResult per
/// grammar, write once. `select` turns a grammar's events into the payload.
const EventSelect = *const fn (
    std.mem.Allocator,
    []const events.StructuralEvent,
    cli.ParsedArgs,
    []const u8,
) anyerror![]const events.StructuralEvent;

const EventConfig = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    parsed: cli.ParsedArgs,
    stdout: *std.Io.Writer,
    policy: pipeline.GrammarPolicy,
    select: EventSelect,
};

const selectTokens = pipeline.selectTokens;

fn runEvents(cfg: EventConfig) !void {
    const inputs = try pipeline.loadInputs(cfg.io, cfg.allocator, cfg.parsed, cfg.policy);
    if (inputs.grammars.len == 0 and cfg.policy == .raw_tokens_if_none) return runRawTokens(cfg, inputs);
    if (cfg.parsed.flags.tokens) return runGrammarTokens(cfg, inputs);
    return runGrammarEvents(cfg, inputs);
}

/// The text source `--token-text` attaches to token records, or null.
fn tokenTextSource(parsed: cli.ParsedArgs, inputs: pipeline.Inputs) ?[]const u8 {
    return if (parsed.flags.token_text) inputs.source else null;
}

/// One `DirResult` for `file` and a grammar; `payload` fills the events or the
/// token stream.
fn dirResult(
    file: []const u8,
    lg: grammar_set.LoadedGrammar,
    payload: struct { events: []const events.StructuralEvent = &.{}, tokens: ?json.TokenStream = null },
) json.DirResult {
    return .{
        .file = file,
        .grammar = lg.name,
        .language = lg.grammar.language,
        .events = payload.events,
        .tokens = payload.tokens,
    };
}

/// No grammar applies: default-profile token output.
fn runRawTokens(cfg: EventConfig, inputs: pipeline.Inputs) !void {
    const allocator = cfg.allocator;
    const parsed = cfg.parsed;
    const framing = output.framingOf(parsed);
    const preset = pipeline.loadBuiltinPreset(allocator);
    pipeline.rejectFlagsWithoutGrammar(parsed, inputs.grammars.len);
    const tokens = try tv.tokenize(inputs.source, &preset.vocabulary, null, preset.comments, allocator, null);
    if (!parsed.flags.tokens) return output.write(cfg.stdout, .{ .tokens = .{ .tokens = tokens, .names = null, .text_source = null } }, framing);
    // --tokens: the same --node filter as under a grammar, on built-in names.
    const names = try allocator.alloc([]const u8, tokens.len);
    for (tokens, 0..) |tok, i| names[i] = tokenizer.tokenKindName(tok.kind);
    const chosen = try selectTokens(allocator, tokens, names, parsed.node_filter);
    return output.write(cfg.stdout, .{ .tokens = .{ .tokens = chosen.tokens, .names = null, .text_source = tokenTextSource(parsed, inputs) } }, framing);
}

/// --tokens: one token stream per grammar, names resolved in the grammar
/// layer (D6), the case-insensitive --node filter applied to both.
fn runGrammarTokens(cfg: EventConfig, inputs: pipeline.Inputs) !void {
    const allocator = cfg.allocator;
    const parsed = cfg.parsed;
    const text_source = tokenTextSource(parsed, inputs);
    var token_results: std.ArrayList(json.DirResult) = .empty;
    for (inputs.grammars) |lg| {
        const tokens = try pipeline.grammarTokens(allocator, lg, inputs.source);
        const names = try pipeline.tokenNames(allocator, lg, tokens);
        const chosen = try selectTokens(allocator, tokens, names, parsed.node_filter);
        try token_results.append(allocator, dirResult(parsed.target_path, lg, .{
            .tokens = .{ .tokens = chosen.tokens, .names = chosen.names, .text_source = text_source },
        }));
    }
    return output.write(cfg.stdout, output.forTokens(token_results.items, output.serializeOptsOf(parsed)), output.framingOf(parsed));
}

/// Events per grammar. Names-only with several grammars is rejected after the
/// first payload is built, so a bad selector is still reported first (error
/// precedence).
fn runGrammarEvents(cfg: EventConfig, inputs: pipeline.Inputs) !void {
    const allocator = cfg.allocator;
    const parsed = cfg.parsed;
    // Output switches come from the parsed flags for every command; `query`
    // and `enclosing` never see --alternatives/--resemble (rejected at parse).
    var results: std.ArrayList(json.DirResult) = .empty;
    for (inputs.grammars) |lg| {
        const found = try pipeline.parseEvents(allocator, lg, inputs.source, .{ .node_filter = parsed.node_filter, .alternatives = parsed.flags.alternatives, .resemble = parsed.flags.resemble });
        const chosen = try cfg.select(allocator, found, parsed, inputs.source);
        if (results.items.len == 0) pipeline.rejectNamesOnlyMulti(parsed, inputs.grammars.len);
        try results.append(allocator, dirResult(parsed.target_path, lg, .{ .events = chosen }));
    }
    if (!line_render.isNone(parsed.line_render))
        return line_render.writeAll(cfg.stdout, results.items, parsed.line_render);
    try output.write(cfg.stdout, output.forGrammars(results.items, output.serializeOptsOf(parsed)), output.framingOf(parsed));
}

/// The shared shape of the directory commands: load grammars, walk the target,
/// match each file to its grammars, read and parse it, then write the entries.
/// `select` returns null to omit a pair.
const DirSelect = *const fn (
    std.mem.Allocator,
    grammar_set.LoadedGrammar,
    []const u8,
    []const u8,
    cli.ParsedArgs,
) anyerror!?[]const events.StructuralEvent;

fn runDir(
    io: std.Io,
    allocator: std.mem.Allocator,
    parsed: cli.ParsedArgs,
    stdout: *std.Io.Writer,
    select: DirSelect,
) !void {
    const grammar_dir: ?[]const u8 = if (parsed.grammar) |g| switch (g) {
        .dir => |d| d,
        .file => null,
    } else null;
    const loaded = try pipeline.loadDirGrammars(io, allocator, grammar_dir);
    var root = std.Io.Dir.cwd().openDir(io, parsed.target_path, .{ .iterate = true }) catch {
        fatalError("directory not found: {s}", .{parsed.target_path});
    };
    defer root.close(io);
    const paths = try pipeline.collectDirFiles(io, allocator, root, parsed.target_path);
    pipeline.rejectFlagsWithoutGrammar(parsed, loaded.len);
    pipeline.hintIfNoFileMatches(loaded, paths, parsed.target_path);
    var entries: std.ArrayList(json.DirResult) = .empty;
    for (paths) |rel| {
        const base = grammar_set.fileBasename(rel);
        loaded: for (loaded) |lg| {
            if (!grammar_set.grammarMatches(lg.grammar, base)) continue :loaded;
            // Paths are relative to the target; read through the target path so
            // cwd-relative and absolute targets both work.
            const full_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ parsed.target_path, rel });
            const source = source_reader.readOrFatal(source_reader.readSourceFile, io, allocator, full_path);
            const chosen = try select(allocator, lg, source, rel, parsed);
            if (chosen) |ev| try entries.append(allocator, dirResult(rel, lg, .{ .events = ev }));
        }
    }
    if (!line_render.isNone(parsed.line_render))
        return line_render.writeAll(stdout, entries.items, parsed.line_render);
    try output.write(stdout, .{ .dir_results = .{ .entries = entries.items, .opts = output.serializeOptsOf(parsed) } }, output.framingOf(parsed));
}

fn selectQuery(allocator: std.mem.Allocator, found: []const events.StructuralEvent, parsed: cli.ParsedArgs, source: []const u8) ![]const events.StructuralEvent {
    _ = source;
    const filter = pipeline.parseSelectorOrFatal(allocator, parsed.query_selector);
    return query_evaluator.evaluate(found, filter, allocator);
}

fn selectEnclosing(allocator: std.mem.Allocator, found: []const events.StructuralEvent, parsed: cli.ParsedArgs, source: []const u8) ![]const events.StructuralEvent {
    const line = enclosing.parseLine(parsed.line_text.?) orelse
        diagnostics.fatalInvalidLine(parsed.line_text.?);
    const span = switch (enclosing.lineSpan(source, line)) {
        .span => |s| s,
        .past_end => |count| diagnostics.fatalLinePastEnd(line, count),
    };
    return if (parsed.flags.list_all)
        try enclosing.containing(allocator, found, span)
    else if (enclosing.innermost(found, span)) |e|
        try allocator.dupe(events.StructuralEvent, &.{e})
    else
        &.{};
}

fn selectParse(allocator: std.mem.Allocator, found: []const events.StructuralEvent, parsed: cli.ParsedArgs, source: []const u8) ![]const events.StructuralEvent {
    _ = allocator;
    _ = parsed;
    _ = source;
    return found;
}

fn selectDirQuery(allocator: std.mem.Allocator, lg: grammar_set.LoadedGrammar, source: []const u8, rel: []const u8, parsed: cli.ParsedArgs) !?[]const events.StructuralEvent {
    _ = rel;
    const filter = pipeline.parseSelectorOrFatal(allocator, parsed.query_selector);
    const found = try pipeline.parseEvents(allocator, lg, source, .{ .node_filter = parsed.node_filter });
    const matched = try query_evaluator.evaluate(found, filter, allocator);
    if (matched.len == 0) return null; // only pairs with matches (D3)
    return matched;
}

fn selectDirParse(allocator: std.mem.Allocator, lg: grammar_set.LoadedGrammar, source: []const u8, rel: []const u8, parsed: cli.ParsedArgs) !?[]const events.StructuralEvent {
    _ = rel;
    return try pipeline.parseEvents(allocator, lg, source, .{ .node_filter = parsed.node_filter, .alternatives = parsed.flags.alternatives, .resemble = parsed.flags.resemble });
}

test {
    std.testing.refAllDecls(@This());
}

test {
    // Pull in tests from all modules.
    _ = cli;
    _ = tokenizer;
    _ = resemblance;
    _ = @import("grammar/toml_access.zig");
    _ = @import("main_test.zig");
    _ = @import("feature.zig");
    _ = @import("feature_test.zig");
    _ = @import("parser/scan_index_test.zig");
    _ = @import("parser/pairing_reference_test_helpers.zig");
    _ = @import("parser/pairing_reference_test.zig");
    _ = @import("parser/comment_run_index_test.zig");
    _ = @import("parser/unclosed_test.zig");
    _ = @import("parser/provenance_test.zig");
    _ = @import("output/json_test.zig");
    _ = @import("output/json_escape_test.zig");
    _ = @import("utf8_test.zig");
    _ = @import("markdown_test.zig");
    _ = @import("grammar/loader_test.zig");
    _ = @import("grammar/loader_comments_test.zig");
    _ = @import("grammar/loader_pattern_test.zig");
    _ = @import("grammar/loader_tokens_test.zig");
    _ = @import("grammar/loader_characterize_test.zig");
    _ = @import("grammar/lint_test.zig");
    _ = @import("grammar/loader_validation_test.zig");
    _ = @import("grammar/grammar_defaults_test.zig");
    _ = @import("grammar/grammar_keys_test.zig");
    _ = @import("grammar/brackets_test.zig");
    _ = @import("parser/engine_test.zig");
    _ = @import("parser/engine_candidates_test.zig");
    _ = @import("parser/engine_characterize_test.zig");
    _ = @import("parser/engine_comments_test.zig");
    _ = @import("parser/engine_constraints_test.zig");
    _ = @import("parser/engine_containers_test.zig");
    _ = @import("parser/engine_partial_test.zig");
    _ = @import("parser/engine_property_test.zig");
    _ = @import("parser/engine_resemble_test.zig");
    _ = @import("parser/engine_rewind_test.zig");
    _ = @import("parser/engine_scans_test.zig");
    _ = @import("parser/engine_scoring_test.zig");
    _ = @import("parser/engine_span_test.zig");
    _ = @import("parser/engine_unions_test.zig");
    _ = @import("cli/output_test.zig");
    _ = @import("cli/tokens_test.zig");
    _ = @import("cli/grammar_set_test.zig");
    _ = @import("cli/calibrate_test.zig");
    _ = @import("evidence/specificity_test.zig");
    _ = @import("evidence/shape_test.zig");
    _ = @import("evidence/weights_table_test.zig");
    _ = @import("cli/line_render_test.zig");
    _ = @import("cli/enclosing_test.zig");
    _ = @import("grammar/toml_access_test.zig");
    _ = @import("grammar/types_test.zig");
    _ = @import("grammar/grammar_model_test.zig");
    _ = @import("grammar/merge_reference_test_helpers.zig");
    _ = @import("grammar/collection_test.zig");
    _ = @import("grammar/merge_rows_test.zig");
    _ = @import("grammar/merge_equivalence_test.zig");
    _ = @import("grammar/presets_test.zig");
    _ = @import("grammar/token_parts_test.zig");
    _ = @import("ascii_guard_test.zig");
    _ = @import("grammar/ascii_rows_test.zig");
    _ = @import("grammar/program_equality_test.zig");
    _ = @import("grammar/token_vocab_test.zig");
    _ = @import("parser/tokenizer_test.zig");
    _ = @import("parser/tokenizer_equivalence_test.zig");
    _ = @import("parser/recognizer_test.zig");
    _ = @import("query/evaluator_test.zig");
    _ = @import("parser/resemblance_test.zig");
    _ = @import("query/parser_test.zig");
    _ = @import("regions/regions_test.zig");
    _ = @import("alloy_decode_test_helpers.zig");
    _ = @import("alloy_replay_test.zig");
    _ = @import("regions/itf_test_helpers.zig");
    _ = @import("regions/quint_decode_test_helpers.zig");
    _ = @import("regions/quint_replay_test.zig");
    _ = @import("parser/floor_replay_test.zig");
    _ = @import("regions/hints_test.zig");
    _ = @import("cli/regions_cmd_test.zig");
    _ = @import("cli/regions_equivalence_reference_test_helpers.zig");
    _ = @import("cli/help_render_test.zig");
    _ = @import("cli/command_table_test.zig");
    _ = @import("cli/usage_docs_test.zig");
    _ = @import("cli/agents_cmd_test.zig");
    _ = @import("cli/args_test.zig");
    _ = @import("automaton_test.zig");
    _ = @import("automaton_reference_test.zig");
    _ = @import("grammar/compiler_test.zig");
    _ = @import("grammar/scoring_test.zig");
    _ = @import("query/filter_test.zig");
    _ = @import("cli/pipeline_test.zig");
    _ = @import("cli/diagnostics_test.zig");
    _ = @import("parser/events_test.zig");
    _ = @import("test_registration_test.zig");
    _ = @import("caps_test.zig");
}
