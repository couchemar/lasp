//! Feature-contract model, Step_Form decoding and load-time checks.
//!
//! Test-only code, reached from the `main.zig` test block. It parses a Gherkin
//! `.feature` source in-process with the Gherkin grammar (LASP parses; Zig
//! executes), decodes the event stream into Features, Scenarios and Steps, and
//! rejects malformed input loudly. It performs no process I/O.
const compiler = @import("grammar/compiler.zig");
const engine = @import("parser/engine.zig");
const events = @import("parser/events.zig");
const loader = @import("grammar/loader.zig");
const std = @import("std");
const tokenizer = @import("parser/tokenizer.zig");

pub const Keyword = enum { given, when_, then, and_ };

pub const StepForm = union(enum) {
    step_file: []const u8,
    step_grammar: []const u8,
    step_run: []const []const u8,
    step_run_stdin: struct { argv: []const []const u8, body: []const u8 },
    step_exit: i32,
    step_stdout_doc: []const u8,
    step_stdout: []const u8,
    step_stdout_contains: []const u8,
    step_stdout_empty,
    step_stderr_contains: []const u8,
    step_stderr_empty,
    step_run_no_args,
    step_stderr_doc: []const u8,
    step_stderr: []const u8,
    step_stdout_not_contains: []const u8,
    step_stderr_not_contains: []const u8,
    step_workdir: []const u8,
};

/// Build-time facts the decoder substitutes into inline expected text.
pub const Env = struct { version: []const u8 };

/// The Step_Form type names, derived from `StepForm` so the vocabulary has one source.
pub const step_form_names = blk: {
    const fields = @typeInfo(StepForm).@"union".fields;
    var names: [fields.len][]const u8 = undefined;
    for (fields, 0..) |f, i| names[i] = f.name;
    break :blk names;
};

pub const Step = struct {
    /// Written keyword (Given/When/Then/And).
    keyword: Keyword,
    /// Effective_Keyword: `And` resolves to the previous Step's effective keyword.
    effective: Keyword,
    /// Step_Line, 1-based.
    line: usize,
    /// Source slice of the step, for error messages.
    raw: []const u8,
    /// `null` is the only representation of an unknown step.
    form: ?StepForm,
    /// Dedented Docstring bytes (docstring forms only).
    doc: ?[]const u8,
};

pub const Scenario = struct { name: []const u8, steps: []const Step };
pub const Feature = struct { path: []const u8, name: []const u8, scenarios: []const Scenario };

pub const LoadErrorKind = enum {
    unknown_step,
    unknown_structural,
    cross_line,
    unclosed_docstring,
    unclosed_quote,
    bad_escape,
    empty_argv,
    space_in_path,
    bad_exit_code,
    empty_name,
    and_first,
    no_scenarios,
    missing_feature,
    extra_feature,
    step_outside_scenario,
    unknown_placeholder,
    empty_text,
    workdir_not_first,
    workdir_outside_fixtures,
    workdir_missing,
};

pub const LoadError = struct {
    file: []const u8,
    line: usize,
    kind: LoadErrorKind,
    /// The offending source text (slice of the source or of the arena).
    text: []const u8,
};

/// A compiled grammar ready to parse `.feature` sources.
pub const Parser = struct {
    grammar: loader.Grammar,
    automaton: compiler.Automaton,
};

pub fn loadParser(allocator: std.mem.Allocator, grammar_source: []const u8) !Parser {
    const grammar = try loader.parseGrammar(grammar_source, allocator);
    if (grammar.tokens == null) return error.MissingVocabulary;
    const automaton = try compiler.compile(grammar.patterns, allocator);
    return .{ .grammar = grammar, .automaton = automaton };
}

pub const Invalid = struct { kind: LoadErrorKind, text: []const u8 };
pub const Decoded = union(enum) {
    form: StepForm,
    /// The type name is not a Step_Form, or a required capture is absent.
    unknown,
    invalid: Invalid,
};

fn capture(captures: []const events.CaptureEntry, field: []const u8) ?[]const u8 {
    for (captures) |c| {
        if (std.mem.eql(u8, c.field_name, field)) return c.value;
    }
    return null;
}

/// `"x"` to `x`; null when the first and last bytes are not both a quote (D2-A).
fn unquote(raw: []const u8) ?[]const u8 {
    if (raw.len < 2 or raw[0] != '"' or raw[raw.len - 1] != '"') return null;
    return raw[1 .. raw.len - 1];
}

/// True when `text` holds an odd number of unescaped double quotes.
fn hasUnclosedQuote(text: []const u8) bool {
    var open = false;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] == '\\') {
            i += 1;
        } else if (text[i] == '"') {
            open = !open;
        }
    }
    return open;
}

fn isFenced(raw: []const u8) bool {
    return raw.len >= 6 and std.mem.startsWith(u8, raw, "\"\"\"") and std.mem.endsWith(u8, raw, "\"\"\"");
}

fn isBlank(s: []const u8) bool {
    for (s) |c| {
        if (c != ' ' and c != '\t' and c != '\r') return false;
    }
    return true;
}

fn firstLine(s: []const u8) []const u8 {
    const nl = std.mem.indexOfScalar(u8, s, '\n') orelse s.len;
    return s[0..nl];
}

pub const TextError = error{ OutOfMemory, BadEscape, UnknownPlaceholder };

/// The value of a defined placeholder name, or null. One arm per name.
fn placeholderValue(name: []const u8, env: Env) ?[]const u8 {
    if (std.mem.eql(u8, name, "VERSION")) return env.version;
    return null;
}

/// Length of a marker-shaped group `[NAME]` at the start of `text` (`[A-Z][A-Z0-9_]*`), or null.
fn markerLen(text: []const u8) ?usize {
    if (text.len < 3 or text[0] != '[') return null;
    if (text[1] < 'A' or text[1] > 'Z') return null;
    var i: usize = 2;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if ((c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_') continue;
        return if (c == ']') i + 1 else null;
    }
    return null;
}

/// The one reader of `\` and `[` for inline strings (argv tokens included). Escapes:
/// `\n \t \" \\ \[`; any other escape or a lone trailing backslash is `BadEscape`. With
/// `env != null`, an unescaped marker-shaped group `[NAME]` is replaced by its value, or is
/// `UnknownPlaceholder` when the name is not defined (`bad` then holds `[NAME]`). Any other
/// `[` is literal. `{`, `}` and `]` are always literal.
pub fn decodeTextDiag(allocator: std.mem.Allocator, inner: []const u8, env: ?Env, bad: *[]const u8) TextError![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < inner.len) {
        const c = inner[i];
        if (c == '\\') {
            if (i + 1 >= inner.len) {
                bad.* = inner[i..];
                return error.BadEscape;
            }
            const decoded: u8 = switch (inner[i + 1]) {
                'n' => '\n',
                't' => '\t',
                '"' => '"',
                '\\' => '\\',
                '[' => '[',
                else => {
                    bad.* = inner[i .. i + 2];
                    return error.BadEscape;
                },
            };
            try out.append(allocator, decoded);
            i += 2;
            continue;
        }
        if (c == '[') if (env) |e| if (markerLen(inner[i..])) |n| {
            const group = inner[i .. i + n];
            const value = placeholderValue(group[1 .. group.len - 1], e) orelse {
                bad.* = group;
                return error.UnknownPlaceholder;
            };
            try out.appendSlice(allocator, value);
            i += n;
            continue;
        };
        try out.append(allocator, c);
        i += 1;
    }
    return out.toOwnedSlice(allocator);
}

pub fn decodeText(allocator: std.mem.Allocator, inner: []const u8, env: ?Env) TextError![]u8 {
    var bad: []const u8 = "";
    return decodeTextDiag(allocator, inner, env, &bad);
}

/// Escape decoding without placeholders (`decodeText` with no environment).
pub fn decodeEscapes(allocator: std.mem.Allocator, text: []const u8) error{ OutOfMemory, BadEscape }![]u8 {
    return decodeText(allocator, text, null) catch |e| switch (e) {
        error.UnknownPlaceholder => unreachable,
        else => |other| other,
    };
}

fn stripIndent(line: []const u8, indent: []const u8) []const u8 {
    if (std.mem.startsWith(u8, line, indent)) return line[indent.len..];
    var n: usize = 0;
    while (n < line.len and n < indent.len and (line[n] == ' ' or line[n] == '\t')) n += 1;
    return line[n..];
}

/// Decodes a fenced Docstring token (`"""` ... `"""`). `indent` is the opening fence's
/// indentation when the fence is the first non-space text on its line, else null.
/// Fence on its own line: strip `indent` from each content line, join with `\n`, and add a
/// trailing `\n` when the closing fence is on its own line. Anything else is byte-verbatim.
pub fn decodeDocstring(allocator: std.mem.Allocator, raw: []const u8, indent: ?[]const u8) ![]u8 {
    if (!isFenced(raw)) return allocator.dupe(u8, raw);
    const inner = raw[3 .. raw.len - 3];
    const ind = indent orelse return allocator.dupe(u8, inner);
    if (inner.len == 0 or inner[0] != '\n') return allocator.dupe(u8, inner);
    const region = inner[1..];
    const last_nl = std.mem.lastIndexOfScalar(u8, region, '\n');
    const tail = if (last_nl) |p| region[p + 1 ..] else region;
    const closing_own = isBlank(tail);
    if (closing_own and last_nl == null) return allocator.alloc(u8, 0);
    const body = if (closing_own) region[0..last_nl.?] else region;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var it = std.mem.splitScalar(u8, body, '\n');
    var first = true;
    while (it.next()) |line| {
        if (!first) try out.append(allocator, '\n');
        first = false;
        try out.appendSlice(allocator, stripIndent(line, ind));
    }
    if (closing_own) try out.append(allocator, '\n');
    return out.toOwnedSlice(allocator);
}

/// Splits `raw` on spaces and tabs (empty tokens dropped), then decodes each token with the
/// Escape_Table (no placeholders). Decoded bytes are never split again. `bad` names the raw
/// token of a `BadEscape`.
pub fn decodeArgv(allocator: std.mem.Allocator, raw: []const u8, bad: *[]const u8) TextError![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    errdefer out.deinit(allocator);
    var it = std.mem.tokenizeAny(u8, raw, " \t");
    while (it.next()) |tok| {
        var unused: []const u8 = "";
        const decoded = decodeTextDiag(allocator, tok, null, &unused) catch |e| {
            if (e == error.BadEscape) bad.* = tok;
            return e;
        };
        try out.append(allocator, decoded);
    }
    return out.toOwnedSlice(allocator);
}

/// `path` must be `tests/fixtures/<one or more segments>`: no leading `/`, no empty, `.` or
/// `..` segment, no backslash. Spaces and tabs are `space_in_path`, checked first.
pub fn validateWorkdir(path: []const u8) ?LoadErrorKind {
    if (std.mem.indexOfAny(u8, path, " \t") != null) return .space_in_path;
    const prefix = "tests/fixtures/";
    if (!std.mem.startsWith(u8, path, prefix)) return .workdir_outside_fixtures;
    if (std.mem.indexOfScalar(u8, path, '\\') != null) return .workdir_outside_fixtures;
    const rest = path[prefix.len..];
    if (rest.len == 0) return .workdir_outside_fixtures;
    var it = std.mem.splitScalar(u8, rest, '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) return .workdir_outside_fixtures;
    }
    return null;
}

fn invalid(kind: LoadErrorKind, text: []const u8) Decoded {
    return .{ .invalid = .{ .kind = kind, .text = text } };
}

/// Where a capture sits at the end of a step: the capture is the pattern's last element, so
/// it occupies `source[ev_end - raw.len .. ev_end]`. Null when that does not hold.
fn trailingStart(source: []const u8, ev_end: usize, raw: []const u8) ?usize {
    if (ev_end > source.len or raw.len > ev_end) return null;
    const s = ev_end - raw.len;
    if (!std.mem.eql(u8, source[s..ev_end], raw)) return null;
    return s;
}

fn fenceIndent(source: []const u8, ev_end: usize, raw: []const u8) ?[]const u8 {
    const s = trailingStart(source, ev_end, raw) orelse return null;
    const ls = if (std.mem.lastIndexOfScalar(u8, source[0..s], '\n')) |p| p + 1 else 0;
    const prefix = source[ls..s];
    return if (isBlank(prefix)) prefix else null;
}

/// Decodes one step event into a `StepForm`. Total: arbitrary captures give a form,
/// `.unknown` or `.invalid`; only allocation can fail.
pub fn decodeForm(
    allocator: std.mem.Allocator,
    type_name: []const u8,
    captures: []const events.CaptureEntry,
    source: []const u8,
    ev_end: usize,
    env: Env,
) error{OutOfMemory}!Decoded {
    const tag = std.meta.stringToEnum(std.meta.Tag(StepForm), type_name) orelse return .unknown;
    switch (tag) {
        .step_file, .step_grammar => {
            const raw = capture(captures, "path") orelse return .unknown;
            const path = unquote(raw) orelse return invalid(.unclosed_quote, raw);
            if (std.mem.indexOfAny(u8, path, " \t") != null) return invalid(.space_in_path, path);
            return .{ .form = if (tag == .step_file) .{ .step_file = path } else .{ .step_grammar = path } };
        },
        .step_run => {
            const raw = capture(captures, "argv") orelse return .unknown;
            const argv = unquote(raw) orelse return invalid(.unclosed_quote, raw);
            if (isBlank(argv)) return invalid(.empty_argv, raw);
            var bad: []const u8 = "";
            const toks = decodeArgv(allocator, argv, &bad) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.BadEscape => return invalid(.bad_escape, bad),
                error.UnknownPlaceholder => unreachable,
            };
            return .{ .form = .{ .step_run = toks } };
        },
        .step_run_stdin => {
            const raw_argv = capture(captures, "argv") orelse return .unknown;
            const raw_body = capture(captures, "body") orelse return .unknown;
            const argv = unquote(raw_argv) orelse return invalid(.unclosed_quote, raw_argv);
            if (!isFenced(raw_body)) return invalid(.unclosed_docstring, firstLine(raw_body));
            if (isBlank(argv)) return invalid(.empty_argv, raw_argv);
            var bad: []const u8 = "";
            const toks = decodeArgv(allocator, argv, &bad) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.BadEscape => return invalid(.bad_escape, bad),
                error.UnknownPlaceholder => unreachable,
            };
            const body = try decodeDocstring(allocator, raw_body, fenceIndent(source, ev_end, raw_body));
            return .{ .form = .{ .step_run_stdin = .{ .argv = toks, .body = body } } };
        },
        .step_exit => {
            const raw = capture(captures, "code") orelse return .unknown;
            if (raw.len == 0) return invalid(.bad_exit_code, raw);
            for (raw) |c| {
                if (c < '0' or c > '9') return invalid(.bad_exit_code, raw);
            }
            if (trailingStart(source, ev_end, raw)) |s| {
                if (s > 0) {
                    const prev = source[s - 1];
                    if (prev != ' ' and prev != '\t' and prev != '\n' and prev != '\r') {
                        return invalid(.bad_exit_code, source[s - 1 .. ev_end]);
                    }
                }
            }
            var n: u32 = 0;
            for (raw) |c| {
                n = n * 10 + (c - '0');
                if (n > 255) return invalid(.bad_exit_code, raw);
            }
            return .{ .form = .{ .step_exit = @intCast(n) } };
        },
        .step_stdout_doc, .step_stderr_doc => {
            const raw = capture(captures, "body") orelse return .unknown;
            if (!isFenced(raw)) return invalid(.unclosed_docstring, firstLine(raw));
            const body = try decodeDocstring(allocator, raw, fenceIndent(source, ev_end, raw));
            return .{ .form = if (tag == .step_stdout_doc) .{ .step_stdout_doc = body } else .{ .step_stderr_doc = body } };
        },
        .step_stdout,
        .step_stdout_contains,
        .step_stderr_contains,
        .step_stderr,
        .step_stdout_not_contains,
        .step_stderr_not_contains,
        => {
            const raw = capture(captures, "text") orelse return .unknown;
            const inner = unquote(raw) orelse return invalid(.unclosed_quote, raw);
            var bad: []const u8 = "";
            const text = decodeTextDiag(allocator, inner, env, &bad) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.BadEscape => return invalid(.bad_escape, inner),
                error.UnknownPlaceholder => return invalid(.unknown_placeholder, bad),
            };
            if ((tag == .step_stdout_not_contains or tag == .step_stderr_not_contains) and text.len == 0)
                return invalid(.empty_text, raw);
            return .{ .form = switch (tag) {
                .step_stdout => .{ .step_stdout = text },
                .step_stdout_contains => .{ .step_stdout_contains = text },
                .step_stderr_contains => .{ .step_stderr_contains = text },
                .step_stderr => .{ .step_stderr = text },
                .step_stdout_not_contains => .{ .step_stdout_not_contains = text },
                else => .{ .step_stderr_not_contains = text },
            } };
        },
        .step_workdir => {
            const raw = capture(captures, "path") orelse return .unknown;
            const path = unquote(raw) orelse return invalid(.unclosed_quote, raw);
            if (validateWorkdir(path)) |kind| return invalid(kind, path);
            return .{ .form = .{ .step_workdir = path } };
        },
        .step_run_no_args => return .{ .form = .step_run_no_args },
        .step_stdout_empty => return .{ .form = .step_stdout_empty },
        .step_stderr_empty => return .{ .form = .step_stderr_empty },
    }
}

fn isStructural(type_name: []const u8) bool {
    return std.mem.eql(u8, type_name, "feature") or std.mem.eql(u8, type_name, "scenario");
}

fn isStepType(type_name: []const u8) bool {
    return std.mem.startsWith(u8, type_name, "step_");
}

fn keywordOf(text: []const u8) ?Keyword {
    if (std.mem.startsWith(u8, text, "Given")) return .given;
    if (std.mem.startsWith(u8, text, "When")) return .when_;
    if (std.mem.startsWith(u8, text, "Then")) return .then;
    if (std.mem.startsWith(u8, text, "And")) return .and_;
    return null;
}

fn startLess(_: void, a: events.StructuralEvent, b: events.StructuralEvent) bool {
    return a.start < b.start;
}

fn fail(diag: *LoadError, file: []const u8, line: usize, kind: LoadErrorKind, text: []const u8) error{LoadFailed} {
    diag.* = .{ .file = file, .line = line, .kind = kind, .text = text };
    return error.LoadFailed;
}

fn lineEndAt(source: []const u8, pos: usize) usize {
    return std.mem.indexOfScalarPos(u8, source, pos, '\n') orelse source.len;
}

/// Parses `source` in-process and decodes it. Any problem is `error.LoadFailed` with `diag` filled.
/// Phases, in order: event decoding, quote-closure and cross-line checks (D1-A, D2-A), the
/// Coverage_Check, then Feature/Scenario/Step assembly.
pub fn loadFeature(
    allocator: std.mem.Allocator,
    parser: Parser,
    path: []const u8,
    source: []const u8,
    diag: *LoadError,
    env: Env,
) !Feature {
    _ = parser.grammar.tokens orelse return error.MissingVocabulary;
    const evs = try decodeFeatureEvents(allocator, parser, source);
    const forms = try checkQuoteClosureAndCrossLine(allocator, evs, source, diag, path, env);
    try checkCoverage(allocator, evs, source, diag, path);
    return assembleFeature(allocator, evs, forms, source, diag, path);
}

/// Parses `source` and keeps the events that carry structure, dropping the events
/// that start inside a structural name (the rest of its line).
fn decodeFeatureEvents(
    allocator: std.mem.Allocator,
    parser: Parser,
    source: []const u8,
) ![]const events.StructuralEvent {
    const sorted = try parseSorted(allocator, parser, source);

    // A name is the rest of its line, so events that start inside it are part of the name.
    var evs: std.ArrayList(events.StructuralEvent) = .empty;
    var name_event: ?events.StructuralEvent = null;
    for (sorted) |ev| {
        if (name_event) |ne| {
            if (ev.line == ne.line and ev.start >= ne.end) continue;
        }
        if (isStructural(ev.type_name)) name_event = ev;
        try evs.append(allocator, ev);
    }
    return evs.toOwnedSlice(allocator);
}

/// Phase A: quote-closure checks and decoding, then the cross-line check. Returns
/// one decoded form per event (null where the event is not a step).
fn checkQuoteClosureAndCrossLine(
    allocator: std.mem.Allocator,
    evs: []const events.StructuralEvent,
    source: []const u8,
    diag: *LoadError,
    path: []const u8,
    env: Env,
) ![]?StepForm {
    const forms = try allocator.alloc(?StepForm, evs.len);
    @memset(forms, null);
    for (evs, 0..) |ev, idx| {
        const structural = isStructural(ev.type_name);
        if (!structural and !isStepType(ev.type_name)) continue;
        const span = source[ev.start..ev.end];
        // A name is the rest of its line and is not a capture, so check its quotes here:
        // an unclosed `"` would otherwise swallow the next lines and surface as unknown_step there.
        if (structural and hasUnclosedQuote(source[ev.end..lineEndAt(source, ev.end)])) {
            const name = std.mem.trim(u8, source[ev.end..lineEndAt(source, ev.end)], " \t\r");
            return fail(diag, path, ev.line, .unclosed_quote, name);
        }
        // Quote closure and decoding first, so an unclosed quote is named as such
        // rather than as the cross-line span it causes.
        if (!structural) switch (try decodeForm(allocator, ev.type_name, ev.captures, source, ev.end, env)) {
            .form => |f| forms[idx] = f,
            .unknown => return fail(diag, path, ev.line, .unknown_step, span),
            .invalid => |inv| return fail(diag, path, ev.line, inv.kind, inv.text),
        };
        if (std.mem.indexOfScalar(u8, span, '\n') != null) {
            var allowed = false;
            const doc_type = std.mem.eql(u8, ev.type_name, "step_run_stdin") or std.mem.eql(u8, ev.type_name, "step_stdout_doc") or
                std.mem.eql(u8, ev.type_name, "step_stderr_doc");
            if (doc_type) {
                if (capture(ev.captures, "body")) |body| {
                    if (body.len <= span.len and std.mem.endsWith(u8, span, body)) {
                        const prefix = std.mem.trimEnd(u8, span[0 .. span.len - body.len], " \t\r\n");
                        allowed = std.mem.indexOfScalar(u8, prefix, '\n') == null;
                    }
                }
            }
            if (!allowed) return fail(diag, path, ev.line, .cross_line, span);
        }
    }
    return forms;
}

/// Phase B: Coverage_Check. Structural events cover the rest of their line (the name).
fn checkCoverage(
    allocator: std.mem.Allocator,
    evs: []const events.StructuralEvent,
    source: []const u8,
    diag: *LoadError,
    path: []const u8,
) !void {
    const covered = try allocator.alloc(bool, source.len);
    @memset(covered, false);
    for (evs) |ev| {
        const end = if (isStructural(ev.type_name)) lineEndAt(source, ev.end) else ev.end;
        @memset(covered[ev.start..end], true);
    }
    var line_start: usize = 0;
    var line_no: usize = 1;
    while (true) {
        const line_end = lineEndAt(source, line_start);
        check: {
            var fs = line_start;
            while (fs < line_end and (source[fs] == ' ' or source[fs] == '\t' or source[fs] == '\r')) fs += 1;
            if (fs == line_end) break :check;
            if (source[fs] == '#' and !covered[fs]) break :check;
            var cut = line_end;
            var i = fs;
            while (i < line_end) : (i += 1) {
                if (source[i] == '#' and !covered[i]) {
                    cut = i;
                    break;
                }
            }
            const sig_end = fs + std.mem.trimEnd(u8, source[fs..cut], " \t\r").len;
            var k = fs;
            while (k < sig_end) : (k += 1) {
                if (!covered[k]) {
                    const word = source[fs..sig_end];
                    const structural = source[fs] == '@' or source[fs] == '|' or
                        std.mem.startsWith(u8, word, "Scenario") or std.mem.startsWith(u8, word, "Background") or
                        std.mem.startsWith(u8, word, "Examples") or std.mem.startsWith(u8, word, "Rule") or
                        std.mem.startsWith(u8, word, "Feature");
                    return fail(diag, path, line_no, if (structural) .unknown_structural else .unknown_step, std.mem.trimStart(u8, source[k..sig_end], " \t\r"));
                }
            }
        }
        if (line_end >= source.len) break;
        line_start = line_end + 1;
        line_no += 1;
    }
}

/// Phase C: assemble the Feature from the decoded events and forms.
fn assembleFeature(
    allocator: std.mem.Allocator,
    evs: []const events.StructuralEvent,
    forms: []const ?StepForm,
    source: []const u8,
    diag: *LoadError,
    path: []const u8,
) !Feature {
    var feature_name: ?[]const u8 = null;
    var scenarios: std.ArrayList(Scenario) = .empty;
    var steps: std.ArrayList(Step) = .empty;
    var scenario_name: ?[]const u8 = null;
    for (evs, 0..) |ev, idx| {
        if (isStructural(ev.type_name)) {
            const rest = std.mem.trim(u8, source[ev.end..lineEndAt(source, ev.end)], " \t\r");
            if (rest.len == 0) return fail(diag, path, ev.line, .empty_name, source[ev.start..ev.end]);
            if (std.mem.eql(u8, ev.type_name, "feature")) {
                if (feature_name != null) return fail(diag, path, ev.line, .extra_feature, rest);
                feature_name = rest;
            } else {
                if (feature_name == null) return fail(diag, path, ev.line, .missing_feature, rest);
                if (scenario_name) |n| try scenarios.append(allocator, .{ .name = n, .steps = try steps.toOwnedSlice(allocator) });
                scenario_name = rest;
            }
            continue;
        }
        const form = forms[idx] orelse continue;
        const raw = source[ev.start..ev.end];
        if (scenario_name == null) return fail(diag, path, ev.line, .step_outside_scenario, raw);
        const keyword = keywordOf(raw) orelse return fail(diag, path, ev.line, .unknown_step, raw);
        const effective: Keyword = if (keyword == .and_) blk: {
            if (steps.items.len == 0) return fail(diag, path, ev.line, .and_first, raw);
            break :blk steps.items[steps.items.len - 1].effective;
        } else keyword;
        if (form == .step_workdir and steps.items.len != 0) return fail(diag, path, ev.line, .workdir_not_first, raw);
        const doc: ?[]const u8 = switch (form) {
            .step_stdout_doc, .step_stderr_doc => |b| b,
            .step_run_stdin => |r| r.body,
            else => null,
        };
        try steps.append(allocator, .{ .keyword = keyword, .effective = effective, .line = ev.line, .raw = raw, .form = form, .doc = doc });
    }
    if (scenario_name) |n| try scenarios.append(allocator, .{ .name = n, .steps = try steps.toOwnedSlice(allocator) });
    const fname = feature_name orelse return fail(diag, path, 1, .missing_feature, "");
    if (scenarios.items.len == 0) return fail(diag, path, 1, .no_scenarios, fname);
    return .{ .path = path, .name = fname, .scenarios = try scenarios.toOwnedSlice(allocator) };
}

fn keywordWord(k: Keyword) []const u8 {
    return switch (k) {
        .given => "Given",
        .when_ => "When",
        .then => "Then",
        .and_ => "And",
    };
}

fn writeQuoted(w: *std.Io.Writer, bytes: []const u8) !void {
    try w.print("\"{f}\"", .{std.zig.fmtString(bytes)});
}

fn writeArgvList(w: *std.Io.Writer, argv: []const []const u8) !void {
    try w.writeByte('[');
    for (argv, 0..) |t, i| {
        if (i != 0) try w.writeByte(' ');
        try writeQuoted(w, t);
    }
    try w.writeByte(']');
}

/// Renders every step as stable text: `<line> <effective keyword> <form name> <payload>`.
/// Payload bytes are escaped with `std.zig.fmtString`; argv is a list of escaped tokens.
pub fn formatSteps(allocator: std.mem.Allocator, f: Feature) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(allocator);
    errdefer aw.deinit();
    const w = &aw.writer;
    for (f.scenarios) |sc| {
        try w.print("scenario ", .{});
        try writeQuoted(w, sc.name);
        try w.writeByte('\n');
        steps: for (sc.steps) |st| {
            const form = st.form orelse {
                try w.print("{d} {s} unknown\n", .{ st.line, keywordWord(st.effective) });
                continue :steps;
            };
            try w.print("{d} {s} {s}", .{ st.line, keywordWord(st.effective), @tagName(form) });
            switch (form) {
                .step_file,
                .step_grammar,
                .step_stdout_doc,
                .step_stdout,
                .step_stdout_contains,
                .step_stderr_contains,
                .step_stderr_doc,
                .step_stderr,
                .step_stdout_not_contains,
                .step_stderr_not_contains,
                .step_workdir,
                => |text| {
                    try w.writeByte(' ');
                    try writeQuoted(w, text);
                },
                .step_run => |argv| {
                    try w.writeByte(' ');
                    try writeArgvList(w, argv);
                },
                .step_run_stdin => |r| {
                    try w.writeByte(' ');
                    try writeArgvList(w, r.argv);
                    try w.writeByte(' ');
                    try writeQuoted(w, r.body);
                },
                .step_exit => |code| try w.print(" {d}", .{code}),
                .step_stdout_empty, .step_stderr_empty, .step_run_no_args => {},
            }
            try w.writeByte('\n');
        }
    }
    return aw.toOwnedSlice();
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

const testing = std.testing;
const minish = @import("minish");
const gen = minish.gen;

const prelude = "Feature: f\n  Scenario: s\n";
const test_env: Env = .{ .version = "9.9.9-test" };

fn testParser(a: std.mem.Allocator) !Parser {
    const src = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/features/gherkin.toml", a, .limited(1 << 20));
    return loadParser(a, src);
}

fn loadText(a: std.mem.Allocator, p: Parser, text: []const u8, diag: *LoadError) !Feature {
    return loadFeature(a, p, "t.feature", text, diag, test_env);
}

fn stepsOf(a: std.mem.Allocator, p: Parser, body: []const u8) ![]const Step {
    const text = try std.mem.concat(a, u8, &.{ prelude, body });
    var diag: LoadError = undefined;
    const f = loadText(a, p, text, &diag) catch |e| {
        if (e == error.LoadFailed) std.debug.print("unexpected load error {s} line {d}: {s}\n", .{ @tagName(diag.kind), diag.line, diag.text });
        return e;
    };
    return f.scenarios[0].steps;
}

fn expectFails(a: std.mem.Allocator, p: Parser, text: []const u8, kind: LoadErrorKind, line: usize) !void {
    var diag: LoadError = undefined;
    if (loadText(a, p, text, &diag)) |_| {
        return error.TestExpectedLoadError;
    } else |e| {
        try testing.expectEqual(error.LoadFailed, e);
        try testing.expectEqual(kind, diag.kind);
        try testing.expectEqual(line, diag.line);
    }
}

fn expectBodyFails(a: std.mem.Allocator, p: Parser, body: []const u8, kind: LoadErrorKind, line: usize) !void {
    const text = try std.mem.concat(a, u8, &.{ prelude, body });
    try expectFails(a, p, text, kind, line);
}

test "feature: step_file decodes path" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const steps = try stepsOf(a, try testParser(a), "    Given a file \"tests/fixtures/sample.zig\"\n");
    try testing.expectEqualStrings("tests/fixtures/sample.zig", steps[0].form.?.step_file);
    try testing.expectEqual(@as(usize, 3), steps[0].line);
}

test "feature: step_grammar decodes path" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const steps = try stepsOf(a, try testParser(a), "    Given the grammar \"examples/grammars/zig.toml\"\n");
    try testing.expectEqualStrings("examples/grammars/zig.toml", steps[0].form.?.step_grammar);
}

test "feature: step_run decodes argv" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const steps = try stepsOf(a, try testParser(a), "    When I run \"parse a  -g b\"\n");
    const argv = steps[0].form.?.step_run;
    try testing.expectEqual(@as(usize, 4), argv.len);
    try testing.expectEqualStrings("parse", argv[0]);
    try testing.expectEqualStrings("-g", argv[2]);
}

test "feature: step_run_stdin decodes argv and dedented body" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const steps = try stepsOf(a, try testParser(a), "    When I run \"parse -\" with stdin:\n" ++
        "      \"\"\"\n" ++
        "      fn add() void {}  # not a comment \"quoted\"\n" ++
        "        Then stdout is \"x\"\n" ++
        "      \"\"\"\n");
    const f = steps[0].form.?.step_run_stdin;
    try testing.expectEqual(@as(usize, 2), f.argv.len);
    try testing.expectEqualStrings("parse", f.argv[0]);
    try testing.expectEqualStrings("-", f.argv[1]);
    try testing.expectEqualStrings("fn add() void {}  # not a comment \"quoted\"\n  Then stdout is \"x\"\n", f.body);
    try testing.expectEqualStrings(f.body, steps[0].doc.?);
}

test "feature: step_exit decodes code" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const steps = try stepsOf(a, try testParser(a), "    Then the exit code is 0\n    Then the exit code is 255\n");
    try testing.expectEqual(@as(i32, 0), steps[0].form.?.step_exit);
    try testing.expectEqual(@as(i32, 255), steps[1].form.?.step_exit);
}

test "feature: step_stdout_doc decodes docstring" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const steps = try stepsOf(a, try testParser(a), "    Then stdout is:\n      \"\"\"\n      a \"b\" # c\n      \"\"\"\n");
    try testing.expectEqualStrings("a \"b\" # c\n", steps[0].form.?.step_stdout_doc);
}

test "feature: step_stdout decodes escaped text" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const steps = try stepsOf(a, try testParser(a), "    Then stdout is \"a\\n\\t\\\"q\\\"\\\\\"\n");
    try testing.expectEqualStrings("a\n\t\"q\"\\", steps[0].form.?.step_stdout);
}

test "feature: step_stdout_contains decodes text" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const steps = try stepsOf(a, try testParser(a), "    Then stdout contains \"add\"\n");
    try testing.expectEqualStrings("add", steps[0].form.?.step_stdout_contains);
}

test "feature: step_stdout_empty decodes" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const steps = try stepsOf(a, try testParser(a), "    Then stdout is empty\n");
    try testing.expectEqual(StepForm.step_stdout_empty, steps[0].form.?);
}

test "feature: step_stderr_contains decodes text" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const steps = try stepsOf(a, try testParser(a), "    Then stderr contains \"error: x\"\n");
    try testing.expectEqualStrings("error: x", steps[0].form.?.step_stderr_contains);
}

test "feature: step_stderr_empty decodes" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const steps = try stepsOf(a, try testParser(a), "    Then stderr is empty\n");
    try testing.expectEqual(StepForm.step_stderr_empty, steps[0].form.?);
}

test "feature: And takes the previous step's effective keyword" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    const steps = try stepsOf(a, p, "    When I run \"parse a\"\n    And stdout is empty\n    Then the exit code is 0\n    And stderr is empty\n");
    try testing.expectEqual(Keyword.and_, steps[1].keyword);
    try testing.expectEqual(Keyword.when_, steps[1].effective);
    try testing.expectEqual(Keyword.then, steps[3].effective);
    try expectBodyFails(a, p, "    And stdout is empty\n", .and_first, 3);
}

test "feature: names may contain structural and step words" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    var diag: LoadError = undefined;
    const f = try loadText(a, p, "Feature: Feature Scenario: Given\n  Scenario: Then stdout is empty and Scenario: x\n    Given I run \"a\"\n", &diag);
    try testing.expectEqualStrings("Feature Scenario: Given", f.name);
    try testing.expectEqualStrings("Then stdout is empty and Scenario: x", f.scenarios[0].name);
    try testing.expectEqual(@as(usize, 1), f.scenarios[0].steps.len);
}

test "feature: empty Feature and Scenario names are rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    try expectFails(a, p, "Feature:\n  Scenario: s\n    Given I run \"a\"\n", .empty_name, 1);
    try expectFails(a, p, "Feature: f\n  Scenario:   \n    Given I run \"a\"\n", .empty_name, 2);
}

test "feature: missing Feature, no Scenario and a second Feature are rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    try expectFails(a, p, "# only a comment\n", .missing_feature, 1);
    try expectFails(a, p, "Feature: f\n# nothing here\n", .no_scenarios, 1);
    try expectFails(a, p, "Feature: f\nFeature: g\n  Scenario: s\n    Given I run \"a\"\n", .extra_feature, 2);
    try expectFails(a, p, "Feature: f\n    Given I run \"a\"\n  Scenario: s\n", .step_outside_scenario, 2);
}

test "feature: docstring dedent and trailing newline rule" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("a\n  b\n", try decodeDocstring(a, "\"\"\"\n    a\n      b\n    \"\"\"", "    "));
    // Closing fence on a content line: no trailing newline.
    try testing.expectEqualStrings("a\nb", try decodeDocstring(a, "\"\"\"\n  a\n  b\"\"\"", "  "));
    // Inline docstring is verbatim.
    try testing.expectEqualStrings("d", try decodeDocstring(a, "\"\"\"d\"\"\"", null));
    // Empty block.
    try testing.expectEqualStrings("", try decodeDocstring(a, "\"\"\"\n\"\"\"", ""));
    // A short line is stripped of the whitespace it has; no escape processing.
    try testing.expectEqualStrings("\n\\n\n", try decodeDocstring(a, "\"\"\"\n  \n  \\n\n  \"\"\"", "  "));
    const p = try testParser(a);
    const steps = try stepsOf(a, p, "    Then stdout is: \"\"\"d\"\"\"\n");
    try testing.expectEqualStrings("d", steps[0].form.?.step_stdout_doc);
}

test "feature: escapes decode and unknown escapes are rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("\n", try decodeEscapes(a, "\\n"));
    try testing.expectEqualStrings("\t", try decodeEscapes(a, "\\t"));
    try testing.expectEqualStrings("\"", try decodeEscapes(a, "\\\""));
    try testing.expectEqualStrings("\\", try decodeEscapes(a, "\\\\"));
    try testing.expectError(error.BadEscape, decodeEscapes(a, "\\x"));
    try testing.expectError(error.BadEscape, decodeEscapes(a, "ab\\"));
    try expectBodyFails(a, try testParser(a), "    Then stdout is \"a\\qb\"\n", .bad_escape, 3);
}

test "feature: argv split, empty argv and space in path" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    var bad: []const u8 = "";
    try testing.expectEqual(@as(usize, 2), (try decodeArgv(a, "  a\tb ", &bad)).len);
    try expectBodyFails(a, p, "    When I run \"   \"\n", .empty_argv, 3);
    try expectBodyFails(a, p, "    Given a file \"my file.txt\"\n", .space_in_path, 3);
    try expectBodyFails(a, p, "    Given the grammar \"a b.toml\"\n", .space_in_path, 3);
}

test "feature: exit code range and unclaimed byte" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    try expectBodyFails(a, p, "    Then the exit code is 256\n", .bad_exit_code, 3);
    try expectBodyFails(a, p, "    Then the exit code is -1\n", .bad_exit_code, 3);
}

test "feature: Coverage_Check accepts comments, blanks, trailing comments and quoted hashes" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const steps = try stepsOf(a, try testParser(a), "\n" ++
        "    # a comment line\n" ++
        "    Then stdout is empty   # trailing\n" ++
        "    Then stdout is \"a # b\"\n" ++
        "    Then stdout is:\n" ++
        "      \"\"\"\n" ++
        "      # inside\n" ++
        "      Then stdout is bogus\n" ++
        "\n" ++
        "      \"\"\"  # after the fence\n");
    try testing.expectEqual(@as(usize, 3), steps.len);
    try testing.expectEqualStrings("a # b", steps[1].form.?.step_stdout);
    try testing.expectEqualStrings("# inside\nThen stdout is bogus\n\n", steps[2].form.?.step_stdout_doc);
}

test "feature: Coverage_Check rejects uncovered and partially covered lines" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    try expectBodyFails(a, p, "    Then stdout iss \"x\"\n", .unknown_step, 3);
    try expectBodyFails(a, p, "    Then stdout is empty\n    Then stdout is empty trailing junk\n", .unknown_step, 4);
    var diag: LoadError = undefined;
    const text = try std.mem.concat(a, u8, &.{ prelude, "    Then stdout is empty trailing junk\n" });
    try testing.expectError(error.LoadFailed, loadText(a, p, text, &diag));
    try testing.expectEqualStrings("trailing junk", diag.text);
}

test "feature: cross-line step spans are rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    try expectBodyFails(a, p, "    Then stdout is\n      \"x\"\n", .cross_line, 3);
    try expectBodyFails(a, p, "    When I run\n      \"parse a\"\n", .cross_line, 3);
    try expectBodyFails(a, p, "    Then the exit code is\n      5\n", .cross_line, 3);
    try expectBodyFails(a, p, "    When I run \"a\" with\n      stdin:\n      \"\"\"\n      x\n      \"\"\"\n", .cross_line, 3);
    // The docstring crossing is legitimate.
    _ = try stepsOf(a, p, "    When I run \"a\" with stdin:\n      \"\"\"\n      x\n      \"\"\"\n");
}

test "feature: unclosed quote and docstring are rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    // A dangling quote in a name is reported at the name's line, not at the line it swallows.
    try expectFails(a, p, "Feature: f\n  Scenario: say \"hi\n    Then stdout is empty\n    Then stderr is empty\n", .unclosed_quote, 2);
    try expectBodyFails(a, p, "    Then stdout is \"x\n", .unclosed_quote, 3);
    try expectBodyFails(a, p, "    Then stdout is:\n      \"\"\"\n      x\n    Then stdout is empty\n", .unclosed_docstring, 3);
}

test "feature: unclosed quote in a Feature name is reported at the name" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    const text = "Feature: say \"hi\n  Scenario: s\n    Then stdout is empty\n";
    try expectFails(a, p, text, .unclosed_quote, 1);
    var diag: LoadError = undefined;
    try testing.expectError(error.LoadFailed, loadText(a, p, text, &diag));
    try testing.expectEqualStrings("say \"hi", diag.text);
}
test "feature: a closed quoted word in a name is accepted" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    var diag: LoadError = undefined;
    const f = try loadText(a, p, "Feature: f \"x\"\n  Scenario: say \"hi\" twice\n    Then stdout is empty\n", &diag);
    try testing.expectEqualStrings("say \"hi\" twice", f.scenarios[0].name);
}
test "feature: unknown structural keywords are rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    try expectBodyFails(a, p, "  Scenario Outline: x\n", .unknown_structural, 3);
    try expectFails(a, p, "Feature: f\n  Background:\n  Scenario: s\n    Given I run \"a\"\n", .unknown_structural, 2);
    try expectBodyFails(a, p, "  @smoke\n", .unknown_structural, 3);
}

test "feature: tracked fixtures load with the real grammar" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    var diag: LoadError = undefined;
    const sample = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/fixtures/gherkin_sample.feature", a, .limited(1 << 20));
    const f = loadText(a, p, sample, &diag) catch |e| {
        std.debug.print("load error {s} line {d}: {s}\n", .{ @tagName(diag.kind), diag.line, diag.text });
        return e;
    };
    try testing.expectEqualStrings("Parse output framing", f.name);
    try testing.expectEqual(@as(usize, 7), f.scenarios.len);
    var seen = [_]bool{false} ** step_form_names.len;
    for (f.scenarios) |sc| for (sc.steps) |st| {
        seen[@intFromEnum(std.meta.activeTag(st.form.?))] = true;
    };
    for (seen) |s| try testing.expect(s);

    const prefix = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/fixtures/gherkin_prefix.feature", a, .limited(1 << 20));
    // `When I run "a" with stdin` without the colon is a step_run plus uncovered junk.
    try expectFails(a, p, prefix, .unknown_step, 3);
    const bare = "    When I run \"a\" with stdin\n";
    const at = std.mem.indexOf(u8, prefix, bare).?;
    const trimmed = try std.mem.concat(a, u8, &.{ prefix[0..at], prefix[at + bare.len ..] });
    const g = loadText(a, p, trimmed, &diag) catch |e| {
        std.debug.print("load error {s} line {d}: {s}\n", .{ @tagName(diag.kind), diag.line, diag.text });
        return e;
    };
    const Tag = std.meta.Tag(StepForm);
    const want = [_]Tag{ .step_stdout_doc, .step_stdout_doc, .step_stdout, .step_run_stdin, .step_run };
    const got = g.scenarios[0].steps;
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, st| try testing.expectEqual(w, std.meta.activeTag(st.form.?));

    // The v2 prefix fixture stops at its incomplete line (`When I run with no`, line 20).
    const prefix2 = try readTracked(a, prefix_v2_path);
    try expectFails(a, p, prefix2, .unknown_step, 20);
    // Golden: the decoded sample is the permanent guard for all seventeen forms.
    const golden = try readTracked(a, "tests/fixtures/gherkin_sample.decoded.txt");
    try testing.expectEqualStrings(golden, try formatSteps(a, f));
}

// Feature: feature-vocabulary-v2, Property 1: decoding never panics on arbitrary captures over
// all Step_Forms plus a bogus name; it yields a Step_Form, an unknown step or an invalid step.
// **Validates: Requirements 3.1, 7.1**
test "property: decodeForm is total on arbitrary captures (P1)" {
    const t = comptime gen.tuple3(
        u8,
        []const u8,
        []const u8,
        gen.intRange(u8, 0, (step_form_names.len + 1) * 3 - 1),
        gen.string(.{ .min_len = 0, .max_len = 24, .charset = .custom, .custom_chars = "ab 09\"\\\n#-:" }),
        gen.string(.{ .min_len = 0, .max_len = 24, .charset = .custom, .custom_chars = "ab 09\"\\\n#-:" }),
    );
    try minish.check(testing.allocator, t, struct {
        fn prop(v: struct { u8, []const u8, []const u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const n_forms = step_form_names.len;
            const type_idx = v[0] % (n_forms + 1);
            const wrap = v[0] / (n_forms + 1);
            const wrapped = switch (wrap) {
                0 => v[1],
                1 => try std.fmt.allocPrint(a, "\"{s}\"", .{v[1]}),
                else => try std.fmt.allocPrint(a, "\"\"\"{s}\"\"\"", .{v[1]}),
            };
            const caps = [_]events.CaptureEntry{
                .{ .field_name = "path", .value = wrapped },
                .{ .field_name = "argv", .value = wrapped },
                .{ .field_name = "text", .value = wrapped },
                .{ .field_name = "body", .value = wrapped },
                .{ .field_name = "code", .value = v[2] },
            };
            const source = try std.mem.concat(a, u8, &.{ v[2], wrapped });
            const type_name = if (type_idx == n_forms) "bogus" else step_form_names[type_idx];
            const r = try decodeForm(a, type_name, &caps, source, source.len, test_env);
            if (type_idx == n_forms) try testing.expect(r == .unknown);
            // The capture-free forms always give a form.
            if (std.mem.eql(u8, type_name, "step_stdout_empty") or std.mem.eql(u8, type_name, "step_stderr_empty") or
                std.mem.eql(u8, type_name, "step_run_no_args")) try testing.expect(r == .form);
        }
    }.prop, .{ .num_runs = 200 });
}

// Feature: feature-contract, Property 2: dedent(indent(content)) == content
// **Validates: Requirements 2.5**
test "property: docstring dedent round-trips (P2)" {
    const t = comptime gen.tuple2(
        []const u8,
        u8,
        gen.string(.{ .min_len = 0, .max_len = 60, .charset = .custom, .custom_chars = "ab c#\\\t\n" }),
        gen.intRange(u8, 0, 8),
    );
    try minish.check(testing.allocator, t, struct {
        fn prop(v: struct { []const u8, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const content = try std.mem.concat(a, u8, &.{ v[0], "\n" });
            const indent = try a.alloc(u8, v[1]);
            @memset(indent, ' ');
            var raw: std.ArrayList(u8) = .empty;
            try raw.appendSlice(a, "\"\"\"\n");
            var it = std.mem.splitScalar(u8, v[0], '\n');
            while (it.next()) |line| {
                try raw.appendSlice(a, indent);
                try raw.appendSlice(a, line);
                try raw.append(a, '\n');
            }
            try raw.appendSlice(a, indent);
            try raw.appendSlice(a, "\"\"\"");
            const got = try decodeDocstring(a, raw.items, indent);
            try testing.expectEqualStrings(content, got);
        }
    }.prop, .{ .num_runs = 200 });
}

// Feature: feature-vocabulary-v2, Property 3: escape decoding is total on text without a lone
// trailing backslash and rejects every unknown escape
// **Validates: Requirement 1.2**
test "property: escape decoding is total and rejects unknown escapes (P3)" {
    const pieces = comptime gen.list(u8, gen.intRange(u8, 0, 7), 0, 20);
    const t = comptime gen.tuple2([]const u8, u8, pieces, gen.intRange(u8, 0, 255));
    try minish.check(testing.allocator, t, struct {
        fn prop(v: struct { []const u8, u8 }) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const enc = [_][]const u8{ "a", "\\n", "\\t", "\\\"", "\\\\", "b ", "#", "\\[" };
            const dec = [_][]const u8{ "a", "\n", "\t", "\"", "\\", "b ", "#", "[" };
            var text: std.ArrayList(u8) = .empty;
            var want: std.ArrayList(u8) = .empty;
            for (v[0]) |piece| {
                try text.appendSlice(a, enc[piece % 8]);
                try want.appendSlice(a, dec[piece % 8]);
            }
            // Total on valid text.
            try testing.expectEqualStrings(want.items, try decodeEscapes(a, text.items));
            // Every backslash followed by a byte outside n, t, quote, backslash is rejected.
            const bad = v[1];
            if (bad != 'n' and bad != 't' and bad != '"' and bad != '\\' and bad != '[') {
                try text.append(a, '\\');
                try text.append(a, bad);
                try testing.expectError(error.BadEscape, decodeEscapes(a, text.items));
            }
        }
    }.prop, .{ .num_runs = 200 });
}

// Feature: feature-vocabulary-v2, Property 4: for generated argv text with no backslash,
// `decodeArgv` equals the v1 split on spaces and tabs.
// **Validates: Requirements 1.8, 9.4**
test "property: decodeArgv equals the v1 split without a backslash (P4)" {
    const t = comptime gen.string(.{ .min_len = 0, .max_len = 40, .charset = .custom, .custom_chars = "ab -./=[]{}\t\"#:" });
    try minish.check(testing.allocator, t, struct {
        fn prop(text: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var bad: []const u8 = "";
            const got = try decodeArgv(a, text, &bad);
            var it = std.mem.tokenizeAny(u8, text, " \t");
            var n: usize = 0;
            while (it.next()) |tok| : (n += 1) {
                try testing.expect(n < got.len);
                try testing.expectEqualStrings(tok, got[n]);
            }
            try testing.expectEqual(n, got.len);
        }
    }.prop, .{ .num_runs = 200 });
}

// Feature: feature-vocabulary-v2, Property 5: inline text without `\` and without a
// marker-shaped group decodes to itself (the charset has no uppercase letter, so no `[NAME]`).
// **Validates: Requirement 5.3**
test "property: decodeText leaves text without backslash or marker unchanged (P5)" {
    const t = comptime gen.string(.{ .min_len = 0, .max_len = 40, .charset = .custom, .custom_chars = "ab 019[]{}\"#:,-_" });
    try minish.check(testing.allocator, t, struct {
        fn prop(text: []const u8) !void {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            try testing.expectEqualStrings(text, try decodeText(a, text, test_env));
        }
    }.prop, .{ .num_runs = 200 });
}

fn expectDecoded(a: std.mem.Allocator, p: Parser, line: []const u8, tag: std.meta.Tag(StepForm)) !StepForm {
    const steps = try stepsOf(a, p, line);
    try testing.expectEqual(@as(usize, 1), steps.len);
    try testing.expectEqual(tag, std.meta.activeTag(steps[0].form.?));
    return steps[0].form.?;
}

test "feature: new forms decode from parsed snippets" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    _ = try expectDecoded(a, p, "    When I run with no arguments\n", .step_run_no_args);
    const doc = try expectDecoded(a, p, "    Then stderr is:\n      \"\"\"\n      error: x\n      \"\"\"\n", .step_stderr_doc);
    try testing.expectEqualStrings("error: x\n", doc.step_stderr_doc);
    const se = try expectDecoded(a, p, "    Then stderr is \"error: x\\n\"\n", .step_stderr);
    try testing.expectEqualStrings("error: x\n", se.step_stderr);
    const so = try expectDecoded(a, p, "    Then stdout does not contain \"error:\"\n", .step_stdout_not_contains);
    try testing.expectEqualStrings("error:", so.step_stdout_not_contains);
    const sr = try expectDecoded(a, p, "    Then stderr does not contain \"boom\"\n", .step_stderr_not_contains);
    try testing.expectEqualStrings("boom", sr.step_stderr_not_contains);
    const wd = try expectDecoded(a, p, "    Given the working directory \"tests/fixtures/cwd/default_single\"\n", .step_workdir);
    try testing.expectEqualStrings("tests/fixtures/cwd/default_single", wd.step_workdir);
    // The stderr docstring may cross lines like the stdout one.
    const steps = try stepsOf(a, p, "    Then stderr is:\n      \"\"\"\n      y\n      \"\"\"\n");
    try testing.expectEqualStrings("y\n", steps[0].doc.?);
}

test "feature: escapes in argv and in inline text" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    const run = try expectDecoded(a, p, "    When I run \"query function[name=\\\"add\\\"] a\\tb\\\\c\\[d\\ne\"\n", .step_run);
    const argv = run.step_run;
    // A decoded tab or newline stays inside its token and is never split again.
    try testing.expectEqual(@as(usize, 3), argv.len);
    try testing.expectEqualStrings("query", argv[0]);
    try testing.expectEqualStrings("function[name=\"add\"]", argv[1]);
    try testing.expectEqualStrings("a\tb\\c[d\ne", argv[2]);
    const sin = try expectDecoded(a, p, "    When I run \"x\\\"y\" with stdin:\n      \"\"\"\n      b\n      \"\"\"\n", .step_run_stdin);
    try testing.expectEqualStrings("x\"y", sin.step_run_stdin.argv[0]);
    for ([_][]const u8{ "stdout is", "stdout contains", "stderr is", "stderr contains", "stdout does not contain", "stderr does not contain" }) |lead| {
        const line = try std.fmt.allocPrint(a, "    Then {s} \"\\n\\t\\\"\\\\\\[\"\n", .{lead});
        const steps = try stepsOf(a, p, line);
        const text = switch (steps[0].form.?) {
            .step_stdout => |t| t,
            .step_stdout_contains => |t| t,
            .step_stderr => |t| t,
            .step_stderr_contains => |t| t,
            .step_stdout_not_contains => |t| t,
            .step_stderr_not_contains => |t| t,
            else => return error.TestUnexpectedResult,
        };
        try testing.expectEqualStrings("\n\t\"\\[", text);
    }
    // argv: a bad escape names the raw token; a lone trailing backslash is bad too.
    try expectBodyFails(a, p, "    When I run \"parse a\\qb\"\n", .bad_escape, 3);
    var lone: []const u8 = "";
    try testing.expectError(error.BadEscape, decodeArgv(a, "x y\\", &lone));
    try testing.expectEqualStrings("y\\", lone);
    try expectBodyFails(a, p, "    When I run \"parse a\\{\"\n", .bad_escape, 3);
    try expectBodyFails(a, p, "    When I run \"parse -\" with stdin:\n      \"\"\"\n      x\n      \"\"\"\n    When I run \"p a\\q\"\n", .bad_escape, 7);
    var diag: LoadError = undefined;
    const text = try std.mem.concat(a, u8, &.{ prelude, "    When I run \"parse a\\qb c\"\n" });
    try testing.expectError(error.LoadFailed, loadText(a, p, text, &diag));
    try testing.expectEqualStrings("a\\q", diag.text[0..3]);
    // A blank argv stays empty_argv; `I run ""` is not "no arguments".
    try expectBodyFails(a, p, "    When I run \"\"\n", .empty_argv, 3);
}

test "feature: placeholders" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    try testing.expectEqualStrings("lasp 9.9.9-test\n", try decodeText(a, "lasp [VERSION]\\n", test_env));
    for ([_][]const u8{ "[Version]", "[name]", "[]", "[\"a\"]", "[1, 2]", "{version}", "[ ]", "[", "[V", "[VERSION", "{}", "]" }) |lit| {
        try testing.expectEqualStrings(lit, try decodeText(a, lit, test_env));
    }
    try testing.expectEqualStrings("[VERSION]", try decodeText(a, "\\[VERSION]", test_env));
    try testing.expectError(error.BadEscape, decodeText(a, "\\{", test_env));
    // No environment: a marker-shaped group is literal (argv).
    try testing.expectEqualStrings("[VERSION]", try decodeText(a, "[VERSION]", null));
    // Through the loader: substitution in inline text of every inline form.
    const so = try expectDecoded(a, p, "    Then stdout is \"[VERSION]\"\n", .step_stdout);
    try testing.expectEqualStrings("9.9.9-test", so.step_stdout);
    const se = try expectDecoded(a, p, "    Then stderr contains \"v[VERSION]!\"\n", .step_stderr_contains);
    try testing.expectEqualStrings("v9.9.9-test!", se.step_stderr_contains);
    // No substitution in argv, paths or docstrings.
    const run = try expectDecoded(a, p, "    When I run \"[VERSION]\"\n", .step_run);
    try testing.expectEqualStrings("[VERSION]", run.step_run[0]);
    const file = try expectDecoded(a, p, "    Given a file \"[VERSION]\"\n", .step_file);
    try testing.expectEqualStrings("[VERSION]", file.step_file);
    const doc = try expectDecoded(a, p, "    Then stdout is:\n      \"\"\"\n      [VERSION]\n      \"\"\"\n", .step_stdout_doc);
    try testing.expectEqualStrings("[VERSION]\n", doc.step_stdout_doc);
    // Unknown marker-shaped names are load errors naming the marker.
    try expectBodyFails(a, p, "    Then stdout is \"[VERSON]\"\n", .unknown_placeholder, 3);
    try expectBodyFails(a, p, "    Then stderr does not contain \"x [NOPE] y\"\n", .unknown_placeholder, 3);
    var diag: LoadError = undefined;
    const text = try std.mem.concat(a, u8, &.{ prelude, "    Then stdout is \"[NAME]\"\n" });
    try testing.expectError(error.LoadFailed, loadText(a, p, text, &diag));
    try testing.expectEqualStrings("[NAME]", diag.text);
}

test "feature: not-contains with empty text is empty_text" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    try expectBodyFails(a, p, "    Then stdout does not contain \"\"\n", .empty_text, 3);
    try expectBodyFails(a, p, "    Then stderr does not contain \"\"\n", .empty_text, 3);
    // The positive forms accept empty text, as in v1.
    _ = try expectDecoded(a, p, "    Then stdout contains \"\"\n", .step_stdout_contains);
}

test "feature: validateWorkdir shapes" {
    try testing.expectEqual(@as(?LoadErrorKind, null), validateWorkdir("tests/fixtures/cwd"));
    try testing.expectEqual(@as(?LoadErrorKind, null), validateWorkdir("tests/fixtures/cwd/default_single"));
    for ([_][]const u8{
        "tests/fixtures",
        "tests/fixtures/",
        "tests/fixtures/cwd/",
        "tests/fixtures//cwd",
        "tests/fixtures/../x",
        "tests/fixtures/cwd/..",
        "tests/fixtures/./cwd",
        "/tests/fixtures/cwd",
        "tests/features/cwd",
        "src",
        "tests/fixtures/a\\b",
        "x/tests/fixtures/cwd",
    }) |bad| try testing.expectEqual(@as(?LoadErrorKind, .workdir_outside_fixtures), validateWorkdir(bad));
    try testing.expectEqual(@as(?LoadErrorKind, .space_in_path), validateWorkdir("tests/fixtures/a b"));
    try testing.expectEqual(@as(?LoadErrorKind, .space_in_path), validateWorkdir("tests/fixtures/a\tb"));
}

test "feature: working directory load errors" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    try expectBodyFails(a, p, "    Given the working directory \"src\"\n", .workdir_outside_fixtures, 3);
    try expectBodyFails(a, p, "    Given the working directory \"tests/fixtures/../x\"\n", .workdir_outside_fixtures, 3);
    try expectBodyFails(a, p, "    Given the working directory \"tests/fixtures/a b\"\n", .space_in_path, 3);
    // First step only, at most once.
    const wd = "    Given the working directory \"tests/fixtures/cwd/x\"\n";
    try expectBodyFails(a, p, "    When I run \"a\"\n" ++ wd, .workdir_not_first, 4);
    try expectBodyFails(a, p, wd ++ wd, .workdir_not_first, 4);
    try expectBodyFails(a, p, "    Given a file \"p\"\n    When the working directory \"tests/fixtures/cwd/x\"\n", .workdir_not_first, 4);
    // `And` cannot start a Scenario, so a leading And workdir is and_first.
    try expectBodyFails(a, p, "    And the working directory \"tests/fixtures/cwd/x\"\n", .and_first, 3);
    // A second Scenario may start with its own working directory.
    var diag: LoadError = undefined;
    const text = try std.mem.concat(a, u8, &.{ prelude, wd, "    When I run \"a\"\n  Scenario: t\n", wd });
    const f = try loadText(a, p, text, &diag);
    try testing.expectEqual(@as(usize, 2), f.scenarios.len);
}

// Task 4: vocabulary parity and Step_Score tests (spec: feature-contract, Req 3.4, 3.6).
// The helpers take the grammar source so a scratch copy can be checked in negative runs;
// the committed tests read the tracked paths only.
const gherkin_grammar_path = "tests/features/gherkin.toml";
const sample_path = "tests/fixtures/gherkin_sample.feature";
const prefix_path = "tests/fixtures/gherkin_prefix.feature";
const prefix_v2_path = "tests/fixtures/gherkin_prefix_v2.feature";

fn readTracked(a: std.mem.Allocator, path: []const u8) ![]const u8 {
    return std.Io.Dir.cwd().readFileAlloc(testing.io, path, a, .limited(1 << 20));
}

fn stepFormKnown(name: []const u8) bool {
    for (step_form_names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

/// Asserts that the grammar's `step_*` pattern types (each counted once) equal the
/// Step_Forms the decoder and Runner handle. Names the missing forms on both sides.
fn expectVocabularyParity(a: std.mem.Allocator, grammar_source: []const u8) !void {
    const grammar = try loader.parseGrammar(grammar_source, a);
    var grammar_only: std.ArrayList([]const u8) = .empty;
    var seen: std.ArrayList([]const u8) = .empty;
    for (grammar.patterns) |pat| {
        if (isStructural(pat.type_name)) continue;
        var dup = false;
        for (seen.items) |s| {
            if (std.mem.eql(u8, s, pat.type_name)) dup = true;
        }
        if (dup) continue;
        try seen.append(a, pat.type_name);
        if (!stepFormKnown(pat.type_name)) try grammar_only.append(a, pat.type_name);
    }
    var runner_only: std.ArrayList([]const u8) = .empty;
    for (step_form_names) |n| {
        var found = false;
        for (seen.items) |s| {
            if (std.mem.eql(u8, s, n)) found = true;
        }
        if (!found) try runner_only.append(a, n);
    }
    if (grammar_only.items.len == 0 and runner_only.items.len == 0) return;
    std.debug.print("vocabulary parity mismatch\n  in grammar, not handled by the Runner:", .{});
    for (grammar_only.items) |n| std.debug.print(" {s}", .{n});
    std.debug.print("\n  handled by the Runner, missing from the grammar:", .{});
    for (runner_only.items) |n| std.debug.print(" {s}", .{n});
    std.debug.print("\n", .{});
    return error.VocabularyMismatch;
}

/// Parses and sorts complete events. Partial Gherkin prefixes are not feature structure
/// or steps and must not participate in loading or feature-contract assertions.
fn parseSorted(a: std.mem.Allocator, p: Parser, source: []const u8) ![]events.StructuralEvent {
    const grammar = p.grammar;
    const tokens = try tokenizer.tokenizeWithVocab(source, grammar.tokens.?, grammar.keyword_table, grammar.comments, a);
    const parsed = try engine.parse(.{ .automaton = p.automaton, .tokens = tokens, .source = source, .patterns = grammar.patterns, .vocab = grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .resemble = false, .collect_alternatives = false }, a);
    var sorted: std.ArrayList(events.StructuralEvent) = .empty;
    for (parsed) |ev| {
        if (!ev.partial) try sorted.append(a, ev);
    }
    const result = try sorted.toOwnedSlice(a);
    std.mem.sort(events.StructuralEvent, result, {}, startLess);
    return result;
}

fn expectEventConfidences(sorted: []const events.StructuralEvent, label: []const u8) !void {
    for (sorted) |ev| {
        if (ev.confidence < 0.995 or ev.confidence > 1.005) {
            std.debug.print("{s}: event {s} at line {d} has confidence {d:.2}, expected 1.00\n", .{ label, ev.type_name, ev.line, ev.confidence });
            return error.StepScoreBelowOne;
        }
    }
}

fn markCovered(covered: *[step_form_names.len][4]bool, source: []const u8, evs: []const events.StructuralEvent) void {
    for (evs) |ev| {
        if (!isStepType(ev.type_name)) continue;
        const kw = keywordOf(source[ev.start..ev.end]) orelse continue;
        for (step_form_names, 0..) |n, i| {
            if (std.mem.eql(u8, n, ev.type_name)) covered[i][@intFromEnum(kw)] = true;
        }
    }
}

/// Asserts the step events of `evs` are exactly `want` in line order (one per step line),
/// and that none starts on a line in `silent_lines`.
fn expectStepSequence(a: std.mem.Allocator, evs: []const events.StructuralEvent, want: []const []const u8, silent_lines: []const usize, label: []const u8) !void {
    var got: std.ArrayList([]const u8) = .empty;
    for (evs) |ev| {
        if (!isStepType(ev.type_name)) continue;
        for (silent_lines) |l| {
            if (ev.line == l) {
                std.debug.print("{s}: line {d} must match no form, got {s}\n", .{ label, l, ev.type_name });
                return error.LongerFormLost;
            }
        }
        try got.append(a, ev.type_name);
    }
    if (got.items.len != want.len) {
        std.debug.print("{s}: expected {d} step events, got {d}:", .{ label, want.len, got.items.len });
        for (got.items) |n| std.debug.print(" {s}", .{n});
        std.debug.print("\n", .{});
        return error.LongerFormLost;
    }
    for (want, got.items) |w, g| {
        if (!std.mem.eql(u8, w, g)) {
            std.debug.print("{s}: expected {s}, got {s} (sequence mismatch)\n", .{ label, w, g });
            return error.LongerFormLost;
        }
    }
}

/// Req 7.5, 7.6: every event scores 1.00, the longer forms win on both prefix fixtures, and
/// every Step_Form appears under each Step_Keyword in the sample and the v2 prefix fixture
/// together (`And the working directory` can only appear in the parse-only prefix fixture).
fn expectStepScores(a: std.mem.Allocator, grammar_source: []const u8) !void {
    const p = try loadParser(a, grammar_source);
    const sample = try readTracked(a, sample_path);
    const sample_events = try parseSorted(a, p, sample);
    try expectEventConfidences(sample_events, "sample");
    const prefix2 = try readTracked(a, prefix_v2_path);
    const prefix2_events = try parseSorted(a, p, prefix2);
    try expectEventConfidences(prefix2_events, "prefix_v2");

    var covered = [_][4]bool{[_]bool{false} ** 4} ** step_form_names.len;
    markCovered(&covered, sample, sample_events);
    markCovered(&covered, prefix2, prefix2_events);
    var missing = false;
    for (step_form_names, 0..) |n, i| {
        for (std.enums.values(Keyword)) |kw| {
            if (!covered[i][@intFromEnum(kw)]) {
                std.debug.print("sample: no {s} event under {s}\n", .{ n, @tagName(kw) });
                missing = true;
            }
        }
    }
    if (missing) return error.StepFormNotCovered;

    const prefix = try readTracked(a, prefix_path);
    const prefix_events = try parseSorted(a, p, prefix);
    try expectEventConfidences(prefix_events, "prefix");
    // The longer form wins where both could match, so each step line has exactly one
    // step event: run (no colon), doc, doc, plain stdout, run_stdin, run.
    try expectStepSequence(a, prefix_events, &.{ "step_run", "step_stdout_doc", "step_stdout_doc", "step_stdout", "step_run_stdin", "step_run" }, &.{}, "prefix");
    // v2: stderr is / is empty / is: ; contains / does not contain ; run / run "a" / with no
    // arguments. Line 20 (`When I run with no`) is incomplete and yields no event.
    try expectStepSequence(a, prefix2_events, &.{
        "step_run_no_args",
        "step_stderr_empty",
        "step_stderr",
        "step_stderr_doc",
        "step_stderr_not_contains",
        "step_stderr_contains",
        "step_stdout_not_contains",
        "step_stdout_empty",
        "step_run",
        "step_run_stdin",
        "step_workdir",
    }, &.{20}, "prefix_v2");
}

test "feature: grammar step types equal the Runner's Step_Form set" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectVocabularyParity(a, try readTracked(a, gherkin_grammar_path));
}

test "feature: Step_Score is 1.00 and longer forms win on the tracked fixtures" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectStepScores(a, try readTracked(a, gherkin_grammar_path));
}
