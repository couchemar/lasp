//! Feature-contract model, Step_Form decoding and load-time checks.
//!
//! Test-only code, reached from the `main.zig` test block. It parses a Gherkin
//! `.feature` source in-process with the Gherkin grammar (LASP parses; Zig
//! executes), decodes the event stream into Features, Scenarios and Steps, and
//! rejects malformed input loudly. It performs no process I/O.
const compiler = @import("grammar/compiler.zig");
const engine = @import("parser/engine.zig");
const events = @import("parser/events.zig");
const grammar_model = @import("grammar/grammar_model.zig");
const grammar_print = @import("grammar/grammar_print_test_helpers.zig");
const parseGrammar = @import("grammar/loader_test_helpers.zig").parseGrammar;
const std = @import("std");
const tv = @import("grammar/token_vocab.zig");

pub const Keyword = enum { given, when_, then, and_ };

pub const StepForm = union(enum) {
    step_file: []const u8,
    step_file_inline: struct { path: []const u8, body: []const u8 },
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
pub const Env = struct { version: []const u8, root: []const u8 };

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
    inline_file_duplicate,
    inline_file_bad_name,
    inline_file_no_docstring,
    inline_file_after_run,
    inline_file_with_workdir,
    root_escape,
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
    grammar: grammar_model.Grammar,
    automaton: compiler.Automaton,
};

pub fn loadParser(allocator: std.mem.Allocator, grammar_source: []const u8) !Parser {
    const grammar = try parseGrammar(grammar_source, allocator);
    if (!try grammar_print.declaresTokens(grammar_source, allocator)) return error.MissingVocabulary;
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

const capture = events.captureValue;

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
pub const ArgvError = error{ OutOfMemory, BadEscape, RootEscape };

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
pub fn decodeArgv(allocator: std.mem.Allocator, raw: []const u8, env: Env, bad: *[]const u8) ArgvError![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    errdefer out.deinit(allocator);
    var it = std.mem.tokenizeAny(u8, raw, " \t");
    while (it.next()) |tok| {
        const root = rootPrefix(tok);
        if (root == .misplaced) {
            bad.* = tok;
            return error.RootEscape;
        }
        const text = if (root == .leading) root.leading else tok;
        var unused: []const u8 = "";
        const decoded = decodeTextDiag(allocator, text, null, &unused) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadEscape => {
                bad.* = tok;
                return error.BadEscape;
            },
            error.UnknownPlaceholder => unreachable,
        };
        if (root == .leading) {
            if (!rootRestValid(decoded)) {
                bad.* = tok;
                return error.RootEscape;
            }
            try out.append(allocator, try std.mem.concat(allocator, u8, &.{ env.root, decoded }));
        } else try out.append(allocator, decoded);
    }
    return out.toOwnedSlice(allocator);
}

const root_marker = "[ROOT]";

/// Where an unescaped `[ROOT]` sits in `raw` (a `\` escapes the next byte, so `\[ROOT]`
/// is literal). `leading` carries the text after a marker at the start; `misplaced` is a
/// marker anywhere else, including a second one.
fn rootPrefix(raw: []const u8) union(enum) { none, leading: []const u8, misplaced } {
    var leading = false;
    var i: usize = 0;
    while (i < raw.len) {
        if (raw[i] == '\\') {
            i += 2;
            continue;
        }
        if (std.mem.startsWith(u8, raw[i..], root_marker)) {
            if (i != 0) return .misplaced;
            leading = true;
            i += root_marker.len;
            continue;
        }
        i += 1;
    }
    return if (leading) .{ .leading = raw[root_marker.len..] } else .none;
}

/// The text after `[ROOT]`: empty, or `/` followed by segments that are not empty, `.`
/// or `..`, with no backslash. A lexical check; symlinks are not resolved.
fn rootRestValid(rest: []const u8) bool {
    if (rest.len == 0) return true;
    if (rest[0] != '/' or std.mem.indexOfScalar(u8, rest, '\\') != null) return false;
    return segmentsClosed(rest[1..]);
}

/// True when every `/`-separated segment of `path` is non-empty and not `.` or `..`.
fn segmentsClosed(path: []const u8) bool {
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) return false;
    }
    return true;
}

/// A path-check path with `[ROOT]` expanded (the rest taken verbatim), or null on `root_escape`.
fn expandRootPath(allocator: std.mem.Allocator, path: []const u8, env: Env) error{OutOfMemory}!?[]const u8 {
    return switch (rootPrefix(path)) {
        .none => path,
        .misplaced => null,
        .leading => |rest| if (rootRestValid(rest)) try std.mem.concat(allocator, u8, &.{ env.root, rest }) else null,
    };
}

/// `path` must be `tests/fixtures/<one or more segments>`: no leading `/`, no empty, `.` or
/// `..` segment, no backslash. Spaces and tabs are `space_in_path`, checked first.
pub fn validateWorkdir(path: []const u8) ?LoadErrorKind {
    if (std.mem.indexOfAny(u8, path, " \t") != null) return .space_in_path;
    const prefix = "tests/fixtures/";
    if (!std.mem.startsWith(u8, path, prefix)) return .workdir_outside_fixtures;
    if (std.mem.indexOfScalar(u8, path, '\\') != null) return .workdir_outside_fixtures;
    const rest = path[prefix.len..];
    if (rest.len == 0 or !segmentsClosed(rest)) return .workdir_outside_fixtures;
    return null;
}

/// An inline file name is relative and closed: not empty, no leading `/`, no empty, `.`
/// or `..` segment, no backslash, no NUL and no `[ROOT]`. The scratch directory is fresh
/// and holds only declared regular files, so such a name cannot leave it. Spaces are
/// checked by the caller (`space_in_path`).
pub fn validateInlineName(path: []const u8) ?LoadErrorKind {
    if (path.len == 0 or path[0] == '/') return .inline_file_bad_name;
    if (std.mem.indexOfAny(u8, path, "\\\x00") != null) return .inline_file_bad_name;
    if (std.mem.indexOf(u8, path, root_marker) != null) return .inline_file_bad_name;
    if (!segmentsClosed(path)) return .inline_file_bad_name;
    return null;
}

/// True when `name` equals an earlier inline name or one is a directory prefix of the
/// other (`a` and `a/b`): the only place the conflict rule is written.
pub fn nameConflicts(existing: []const []const u8, name: []const u8) bool {
    for (existing) |e| {
        if (std.mem.eql(u8, e, name) or isDirPrefix(e, name) or isDirPrefix(name, e)) return true;
    }
    return false;
}

fn isDirPrefix(dir: []const u8, path: []const u8) bool {
    return path.len > dir.len and std.mem.startsWith(u8, path, dir) and path[dir.len] == '/';
}

/// `decodeArgv` with its errors turned into load-error causes.
fn argvOrInvalid(allocator: std.mem.Allocator, argv: []const u8, env: Env) error{OutOfMemory}!union(enum) { argv: []const []const u8, invalid: Invalid } {
    var bad: []const u8 = "";
    const toks = decodeArgv(allocator, argv, env, &bad) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.BadEscape => return .{ .invalid = .{ .kind = .bad_escape, .text = bad } },
        error.RootEscape => return .{ .invalid = .{ .kind = .root_escape, .text = bad } },
    };
    return .{ .argv = toks };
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
    if (std.mem.eql(u8, type_name, "step_file_inline_bare")) {
        const raw = capture(captures, "path") orelse return .unknown;
        return invalid(.inline_file_no_docstring, raw);
    }
    const tag = std.meta.stringToEnum(std.meta.Tag(StepForm), type_name) orelse return .unknown;
    switch (tag) {
        .step_file, .step_grammar => {
            const raw = capture(captures, "path") orelse return .unknown;
            const verbatim = unquote(raw) orelse return invalid(.unclosed_quote, raw);
            if (std.mem.indexOfAny(u8, verbatim, " \t") != null) return invalid(.space_in_path, verbatim);
            const path = try expandRootPath(allocator, verbatim, env) orelse return invalid(.root_escape, verbatim);
            return .{ .form = if (tag == .step_file) .{ .step_file = path } else .{ .step_grammar = path } };
        },
        .step_file_inline => {
            const raw_path = capture(captures, "path") orelse return .unknown;
            const raw_body = capture(captures, "body") orelse return .unknown;
            const path = unquote(raw_path) orelse return invalid(.unclosed_quote, raw_path);
            if (std.mem.indexOfAny(u8, path, " \t") != null) return invalid(.space_in_path, path);
            if (validateInlineName(path)) |kind| return invalid(kind, path);
            if (!isFenced(raw_body)) return invalid(.unclosed_docstring, firstLine(raw_body));
            const body = try decodeDocstring(allocator, raw_body, fenceIndent(source, ev_end, raw_body));
            return .{ .form = .{ .step_file_inline = .{ .path = path, .body = body } } };
        },
        .step_run => {
            const raw = capture(captures, "argv") orelse return .unknown;
            const argv = unquote(raw) orelse return invalid(.unclosed_quote, raw);
            if (isBlank(argv)) return invalid(.empty_argv, raw);
            const toks = switch (try argvOrInvalid(allocator, argv, env)) {
                .argv => |t| t,
                .invalid => |inv| return .{ .invalid = inv },
            };
            return .{ .form = .{ .step_run = toks } };
        },
        .step_run_stdin => {
            const raw_argv = capture(captures, "argv") orelse return .unknown;
            const raw_body = capture(captures, "body") orelse return .unknown;
            const argv = unquote(raw_argv) orelse return invalid(.unclosed_quote, raw_argv);
            if (!isFenced(raw_body)) return invalid(.unclosed_docstring, firstLine(raw_body));
            if (isBlank(argv)) return invalid(.empty_argv, raw_argv);
            const toks = switch (try argvOrInvalid(allocator, argv, env)) {
                .argv => |t| t,
                .invalid => |inv| return .{ .invalid = inv },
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

pub fn isStructural(type_name: []const u8) bool {
    const names = [_][]const u8{ "feature", "scenario" };
    for (names) |name| {
        if (std.mem.eql(u8, type_name, name)) return true;
    }
    return false;
}

pub fn isStepType(type_name: []const u8) bool {
    return std.mem.startsWith(u8, type_name, "step_");
}

pub fn keywordOf(text: []const u8) ?Keyword {
    if (std.mem.startsWith(u8, text, "Given")) return .given;
    if (std.mem.startsWith(u8, text, "When")) return .when_;
    if (std.mem.startsWith(u8, text, "Then")) return .then;
    if (std.mem.startsWith(u8, text, "And")) return .and_;
    return null;
}

pub fn startLess(_: void, a: events.StructuralEvent, b: events.StructuralEvent) bool {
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
    const evs = try decodeFeatureEvents(allocator, parser, source);
    const forms = try checkQuoteClosureAndCrossLine(allocator, evs, source, diag, path, env);
    try checkCoverage(allocator, evs, source, diag, path);
    return assembleFeature(allocator, evs, forms, source, diag, path);
}

/// Parses and sorts complete events. Partial Gherkin prefixes are not feature structure
/// or steps and must not participate in loading or feature-contract assertions.
pub fn parseSorted(a: std.mem.Allocator, p: Parser, source: []const u8) ![]events.StructuralEvent {
    const grammar = p.grammar;
    const tokens = try tv.tokenize(source, &grammar.tokens, grammar.keyword_table, grammar.comments, a, null);
    const parsed = try engine.parse(.{ .automaton = p.automaton, .tokens = tokens, .source = source, .patterns = grammar.patterns, .vocab = &grammar.tokens, .blocks = grammar.blocks, .weights = grammar.weights, .min_confidence = grammar.min_confidence, .resemble = false, .collect_alternatives = false }, a);
    var sorted: std.ArrayList(events.StructuralEvent) = .empty;
    for (parsed) |ev| {
        if (!ev.partial) try sorted.append(a, ev);
    }
    const result = try sorted.toOwnedSlice(a);
    std.mem.sort(events.StructuralEvent, result, {}, startLess);
    return result;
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
            const doc_type = if (forms[idx]) |f| switch (f) {
                .step_run_stdin, .step_stdout_doc, .step_stderr_doc, .step_file_inline => true,
                else => false,
            } else false;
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
    // Per-Scenario facts for the inline file checks.
    var seen_run = false;
    var inline_names: std.ArrayList([]const u8) = .empty;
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
                seen_run = false;
                inline_names.clearRetainingCapacity();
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
        switch (form) {
            .step_run, .step_run_stdin, .step_run_no_args => seen_run = true,
            .step_file_inline => |f| {
                const head = std.mem.trimEnd(u8, std.mem.sliceTo(raw, '\n'), " \t\r");
                if (seen_run) return fail(diag, path, ev.line, .inline_file_after_run, head);
                if (steps.items.len != 0 and steps.items[0].form.? == .step_workdir)
                    return fail(diag, path, ev.line, .inline_file_with_workdir, head);
                if (nameConflicts(inline_names.items, f.path)) return fail(diag, path, ev.line, .inline_file_duplicate, f.path);
                try inline_names.append(allocator, f.path);
            },
            else => {},
        }
        const doc: ?[]const u8 = switch (form) {
            .step_stdout_doc, .step_stderr_doc => |b| b,
            .step_run_stdin => |r| r.body,
            .step_file_inline => |f| f.body,
            else => null,
        };
        try steps.append(allocator, .{ .keyword = keyword, .effective = effective, .line = ev.line, .raw = raw, .form = form, .doc = doc });
    }
    if (scenario_name) |n| try scenarios.append(allocator, .{ .name = n, .steps = try steps.toOwnedSlice(allocator) });
    const fname = feature_name orelse return fail(diag, path, 1, .missing_feature, "");
    if (scenarios.items.len == 0) return fail(diag, path, 1, .no_scenarios, fname);
    return .{ .path = path, .name = fname, .scenarios = try scenarios.toOwnedSlice(allocator) };
}

pub fn keywordWord(k: Keyword) []const u8 {
    return switch (k) {
        .given => "Given",
        .when_ => "When",
        .then => "Then",
        .and_ => "And",
    };
}

pub fn writeQuoted(w: *std.Io.Writer, bytes: []const u8) !void {
    try w.print("\"{f}\"", .{std.zig.fmtString(bytes)});
}

pub fn writeArgvList(w: *std.Io.Writer, argv: []const []const u8) !void {
    try w.writeByte('[');
    for (argv, 0..) |t, i| {
        if (i != 0) try w.writeByte(' ');
        try writeQuoted(w, t);
    }
    try w.writeByte(']');
}
