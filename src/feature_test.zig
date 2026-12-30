const std = @import("std");
const testing = std.testing;
const minish = @import("minish");
const gen = minish.gen;

const events = @import("parser/events.zig");
const parseGrammar = @import("grammar/loader_test_helpers.zig").parseGrammar;

const feature = @import("feature.zig");
const Feature = feature.Feature;
const Step = feature.Step;
const StepForm = feature.StepForm;
const Parser = feature.Parser;
const LoadError = feature.LoadError;
const LoadErrorKind = feature.LoadErrorKind;
const Env = feature.Env;
const Keyword = feature.Keyword;
const step_form_names = feature.step_form_names;
const loadParser = feature.loadParser;
const loadFeature = feature.loadFeature;
const decodeText = feature.decodeText;
const decodeDocstring = feature.decodeDocstring;
const isStructural = feature.isStructural;
const startLess = feature.startLess;
const isStepType = feature.isStepType;
const keywordOf = feature.keywordOf;
const writeQuoted = feature.writeQuoted;
const writeArgvList = feature.writeArgvList;
const keywordWord = feature.keywordWord;
const decodeArgv = feature.decodeArgv;
const validateWorkdir = feature.validateWorkdir;
const validateInlineName = feature.validateInlineName;
const nameConflicts = feature.nameConflicts;
const decodeForm = feature.decodeForm;
const parseSorted = feature.parseSorted;
pub fn decodeEscapes(allocator: std.mem.Allocator, text: []const u8) error{ OutOfMemory, BadEscape }![]u8 {
    return decodeText(allocator, text, null) catch |e| switch (e) {
        error.UnknownPlaceholder => unreachable,
        else => |other| other,
    };
}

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
                .step_file_inline => |r| {
                    try w.writeByte(' ');
                    try writeQuoted(w, r.path);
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

const prelude = "Feature: f\n  Scenario: s\n";
const test_env: Env = .{ .version = "9.9.9-test", .root = "/repo" };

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
    try testing.expectEqual(@as(usize, 2), (try decodeArgv(a, "  a\tb ", test_env, &bad)).len);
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
    try testing.expectEqual(@as(usize, 8), f.scenarios.len);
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
    // Golden: the decoded sample is the permanent guard for all forms.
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
            const got = try decodeArgv(a, text, test_env, &bad);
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
    try testing.expectError(error.BadEscape, decodeArgv(a, "x y\\", test_env, &lone));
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

/// Grammar pattern types that are error shapes of a form, not vocabulary forms.
const error_shape_types = [_][]const u8{"step_file_inline_bare"};
fn stepFormKnown(name: []const u8) bool {
    for (step_form_names) |n| if (std.mem.eql(u8, n, name)) return true;
    for (error_shape_types) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

/// Asserts that the grammar's `step_*` pattern types (each counted once) equal the
/// Step_Forms the decoder and Runner handle. Names the missing forms on both sides.
fn expectVocabularyParity(a: std.mem.Allocator, grammar_source: []const u8) !void {
    const grammar = try parseGrammar(grammar_source, a);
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
// Spec: feature-inline-fixtures. The inline-file form, its load errors and `[ROOT]`.
fn inlineStep(a: std.mem.Allocator, keyword: []const u8, name: []const u8, body: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "    {s} a file \"{s}\" with:\n      \"\"\"\n      {s}\n      \"\"\"\n", .{ keyword, name, body });
}
test "feature: step_file_inline decodes path and dedented body" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    const steps = try stepsOf(a, p, "    Given a file \"x/g.toml\" with:\n" ++
        "      \"\"\"\n" ++
        "      [keywords]\n" ++
        "        a = 1  # \"q\"\n" ++
        "      \"\"\"\n" ++
        "    And a file \"empty\" with:\n" ++
        "      \"\"\"\n" ++
        "      \"\"\"\n");
    try testing.expectEqual(@as(usize, 2), steps.len);
    const f = steps[0].form.?.step_file_inline;
    try testing.expectEqualStrings("x/g.toml", f.path);
    try testing.expectEqualStrings("[keywords]\n  a = 1  # \"q\"\n", f.body);
    try testing.expectEqualStrings(f.body, steps[0].doc.?);
    try testing.expectEqual(@as(usize, 3), steps[0].line);
    try testing.expectEqual(@as(usize, 8), steps[1].line);
    try testing.expectEqual(Keyword.and_, steps[1].keyword);
    try testing.expectEqual(Keyword.given, steps[1].effective);
    try testing.expectEqualStrings("", steps[1].form.?.step_file_inline.body);
    // Every keyword leads the form.
    for ([_][]const u8{ "Given", "When", "Then", "And" }) |kw| {
        const text = try std.mem.concat(a, u8, &.{ prelude, "    Given a file \"first\"\n", try inlineStep(a, kw, "x", "y") });
        var diag: LoadError = undefined;
        const fl = try loadText(a, p, text, &diag);
        try testing.expectEqualStrings("y\n", fl.scenarios[0].steps[1].form.?.step_file_inline.body);
    }
}
test "feature: validateInlineName shapes" {
    for ([_][]const u8{ "a", "a.toml", "a/b/c.toml", ".lasp/grammars/x.toml", "a.b", "..a", "a..", "-x", "[ROO]", "ROOT" }) |good| {
        try testing.expectEqual(@as(?LoadErrorKind, null), validateInlineName(good));
    }
    for ([_][]const u8{ "", "/", "/a", "a/", "a//b", ".", "..", "./a", "a/.", "../a", "a/../b", "a\\b", "a\x00b", "[ROOT]", "[ROOT]/a", "a[ROOT]" }) |bad| {
        try testing.expectEqual(@as(?LoadErrorKind, .inline_file_bad_name), validateInlineName(bad));
    }
}
// Feature: feature-inline-fixtures, Property 3: an accepted name has no empty, `.` or `..`
// segment, no backslash, NUL or `[ROOT]`, and is not absolute; so it cannot leave the scratch directory.
test "property: validateInlineName accepts exactly the closed shapes (P3)" {
    const t = comptime gen.string(.{ .min_len = 0, .max_len = 14, .charset = .custom, .custom_chars = "ab./\\[]ROT" });
    try minish.check(testing.allocator, t, struct {
        fn prop(name: []const u8) !void {
            var ok = name.len != 0 and name[0] != '/' and std.mem.indexOfAny(u8, name, "\\\x00") == null and
                std.mem.indexOf(u8, name, "[ROOT]") == null;
            var it = std.mem.splitScalar(u8, name, '/');
            while (it.next()) |seg| {
                if (seg.len == 0 or std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) ok = false;
            }
            const got = validateInlineName(name);
            try testing.expectEqual(ok, got == null);
        }
    }.prop, .{ .num_runs = 300 });
}
test "feature: nameConflicts covers equal names and directory prefixes" {
    const have = [_][]const u8{ "a/b", "g.toml" };
    try testing.expect(nameConflicts(&have, "g.toml"));
    try testing.expect(nameConflicts(&have, "a/b"));
    try testing.expect(nameConflicts(&have, "a"));
    try testing.expect(nameConflicts(&have, "g.toml/x"));
    try testing.expect(nameConflicts(&have, "a/b/c"));
    try testing.expect(!nameConflicts(&have, "a/c"));
    try testing.expect(!nameConflicts(&have, "ab"));
    try testing.expect(!nameConflicts(&have, "g.tomlx"));
    try testing.expect(!nameConflicts(&.{}, "a"));
}
test "feature: inline file load errors" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    // `with:` without a docstring.
    try expectBodyFails(a, p, "    Given a file \"x\" with:\n    When I run \"a\"\n", .inline_file_no_docstring, 3);
    try expectBodyFails(a, p, "    Given a file \"x\" with:\n", .inline_file_no_docstring, 3);
    // Bad names, at the step's line.
    for ([_][]const u8{ "", "/abs", "a/../b", "../a", "a//b", "./a", "a/", "a\\\\b", "[ROOT]/x", "a[ROOT]" }) |bad| {
        try expectBodyFails(a, p, try inlineStep(a, "Given", bad, "x"), .inline_file_bad_name, 3);
    }
    try expectBodyFails(a, p, try inlineStep(a, "Given", "a b", "x"), .space_in_path, 3);
    try expectBodyFails(a, p, "    Given a file \"a\\\"\n", .unclosed_quote, 3);
    // Duplicates and prefix clashes, reported at the second step.
    const one = try inlineStep(a, "Given", "a", "x");
    try expectBodyFails(a, p, try std.mem.concat(a, u8, &.{ one, try inlineStep(a, "And", "a", "y") }), .inline_file_duplicate, 7);
    try expectBodyFails(a, p, try std.mem.concat(a, u8, &.{ one, try inlineStep(a, "And", "a/b", "y") }), .inline_file_duplicate, 7);
    try expectBodyFails(a, p, try std.mem.concat(a, u8, &.{ try inlineStep(a, "Given", "a/b", "x"), try inlineStep(a, "And", "a", "y") }), .inline_file_duplicate, 7);
    // The same name in two Scenarios is fine.
    var diag: LoadError = undefined;
    const two = try std.mem.concat(a, u8, &.{ prelude, one, "  Scenario: t\n", one });
    try testing.expectEqual(@as(usize, 2), (try loadText(a, p, two, &diag)).scenarios.len);
    // After the first run step (every run form), and with a working directory.
    try expectBodyFails(a, p, "    When I run \"a\"\n" ++ "    And a file \"x\" with:\n      \"\"\"\n      y\n      \"\"\"\n", .inline_file_after_run, 4);
    try expectBodyFails(a, p, "    When I run with no arguments\n" ++ "    And a file \"x\" with:\n      \"\"\"\n      y\n      \"\"\"\n", .inline_file_after_run, 4);
    try expectBodyFails(a, p, "    When I run \"a\" with stdin:\n      \"\"\"\n      s\n      \"\"\"\n" ++ "    And a file \"x\" with:\n      \"\"\"\n      y\n      \"\"\"\n", .inline_file_after_run, 7);
    try expectBodyFails(a, p, "    Given the working directory \"tests/fixtures/cwd/x\"\n" ++ "    And a file \"x\" with:\n      \"\"\"\n      y\n      \"\"\"\n", .inline_file_with_workdir, 4);
    // A later Scenario starts fresh: a run in the first one does not forbid a file in the second.
    const fresh = try std.mem.concat(a, u8, &.{ prelude, "    When I run \"a\"\n  Scenario: t\n", one });
    try testing.expectEqual(@as(usize, 2), (try loadText(a, p, fresh, &diag)).scenarios.len);
}
test "feature: [ROOT] expands in argv and path-check paths only" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    const ok = try expectDecoded(a, p, "    When I run \"parse [ROOT]/examples/g.toml -g [ROOT] \\[ROOT]/a [VERSION]\"\n", .step_run);
    try testing.expectEqual(@as(usize, 6), ok.step_run.len);
    try testing.expectEqualStrings("/repo/examples/g.toml", ok.step_run[1]);
    try testing.expectEqualStrings("/repo", ok.step_run[3]);
    try testing.expectEqualStrings("[ROOT]/a", ok.step_run[4]);
    try testing.expectEqualStrings("[VERSION]", ok.step_run[5]);
    const sin = try expectDecoded(a, p, "    When I run \"parse - -g [ROOT]/x.toml\" with stdin:\n      \"\"\"\n      [ROOT]/b\n      \"\"\"\n", .step_run_stdin);
    try testing.expectEqualStrings("/repo/x.toml", sin.step_run_stdin.argv[3]);
    try testing.expectEqualStrings("[ROOT]/b\n", sin.step_run_stdin.body);
    const file = try expectDecoded(a, p, "    Given a file \"[ROOT]/tests/x\"\n", .step_file);
    try testing.expectEqualStrings("/repo/tests/x", file.step_file);
    const grammar = try expectDecoded(a, p, "    Given the grammar \"[ROOT]/examples/grammars/zig.toml\"\n", .step_grammar);
    try testing.expectEqualStrings("/repo/examples/grammars/zig.toml", grammar.step_grammar);
    // Not defined in expected text.
    try expectBodyFails(a, p, "    Then stdout is \"[ROOT]/a\"\n", .unknown_placeholder, 3);
    try expectBodyFails(a, p, "    Then stderr contains \"x [ROOT]\"\n", .unknown_placeholder, 3);
    // Not expanded in a docstring, which stays verbatim.
    const doc = try expectDecoded(a, p, "    Then stdout is:\n      \"\"\"\n      [ROOT]\n      \"\"\"\n", .step_stdout_doc);
    try testing.expectEqualStrings("[ROOT]\n", doc.step_stdout_doc);
    // The inline file name is not a path-check path: `[ROOT]` there is a bad name (above).
}
test "feature: [ROOT] misplaced or leaving the repository is root_escape" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try testParser(a);
    for ([_][]const u8{ "--x=[ROOT]/a", "[ROOT]/../x", "[ROOT]x", "[ROOT]//a", "[ROOT]/", "[ROOT]/./a", "[ROOT]/a/..", "[ROOT]/a//b", "a[ROOT]", "[ROOT]/a\\\\b" }) |bad| {
        const line = try std.fmt.allocPrint(a, "    When I run \"parse {s}\"\n", .{bad});
        try expectBodyFails(a, p, line, .root_escape, 3);
        const stdin = try std.fmt.allocPrint(a, "    When I run \"parse {s}\" with stdin:\n      \"\"\"\n      x\n      \"\"\"\n", .{bad});
        try expectBodyFails(a, p, stdin, .root_escape, 3);
    }
    for ([_][]const u8{ "--x=[ROOT]/a", "[ROOT]/../x", "[ROOT]x", "[ROOT]//a", "a[ROOT]" }) |bad| {
        try expectBodyFails(a, p, try std.fmt.allocPrint(a, "    Given a file \"{s}\"\n", .{bad}), .root_escape, 3);
        try expectBodyFails(a, p, try std.fmt.allocPrint(a, "    Given the grammar \"{s}\"\n", .{bad}), .root_escape, 3);
    }
    // The load error names the offending token.
    var diag: LoadError = undefined;
    const text = try std.mem.concat(a, u8, &.{ prelude, "    When I run \"parse ok --x=[ROOT]/a\"\n" });
    try testing.expectError(error.LoadFailed, loadText(a, p, text, &diag));
    try testing.expectEqualStrings("--x=[ROOT]/a", diag.text);
}
