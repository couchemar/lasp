const args = @import("args.zig");
const calibration = @import("../evidence/calibration.zig");
const diagnostics = @import("diagnostics.zig");
const grammar_set = @import("grammar_set.zig");
const pipeline = @import("pipeline.zig");
const shape = @import("../evidence/shape.zig");
const source_reader = @import("source.zig");
const specificity = @import("../evidence/specificity.zig");
const std = @import("std");
const weights_table = @import("../evidence/weights_table.zig");

const LoadedGrammar = grammar_set.LoadedGrammar;
const fatalError = diagnostics.fatalError;

/// How a corpus file is labeled: the language shared by every matching grammar
/// that has one, or why it has none.
pub const Label = union(enum) {
    language: []const u8,
    ambiguous,
    unlabeled,
};

/// The one labeling rule: grammars whose `extensions` match the basename and
/// that carry a language association vote; one distinct name labels the file,
/// two or more make it ambiguous, none leave it unlabeled.
pub fn labelFor(set: []const LoadedGrammar, basename: []const u8) Label {
    var found: ?[]const u8 = null;
    for (set) |lg| {
        if (!grammar_set.grammarMatches(lg.grammar, basename)) continue;
        const name = lg.grammar.language orelse continue;
        if (found) |prev| {
            if (!std.mem.eql(u8, prev, name)) return .ambiguous;
        } else {
            found = name;
        }
    }
    return if (found) |name| .{ .language = name } else .unlabeled;
}

const LabeledFile = struct {
    language: []const u8,
    source: []const u8,
};

/// The labeled files, the skipped ones, and the non-blank line count per
/// language (sorted by language name).
const Corpus = struct {
    files: []const LabeledFile,
    skipped: []const calibration.SkippedFile,
    languages: []const calibration.LangLines,
};

/// A line is counted when it has at least one non-whitespace byte; only `\n`
/// ends a line (decision D7).
fn nonBlankLines(source: []const u8) u64 {
    var count: u64 = 0;
    var it = std.mem.splitScalar(u8, source, '\n');
    while (it.next()) |line| {
        for (line) |c| {
            if (!std.ascii.isWhitespace(c)) {
                count += 1;
                break;
            }
        }
    }
    return count;
}

fn addLines(allocator: std.mem.Allocator, languages: *std.ArrayList(calibration.LangLines), language: []const u8, lines: u64) !void {
    for (languages.items) |*l| {
        if (std.mem.eql(u8, l.language, language)) {
            l.lines += lines;
            return;
        }
    }
    try languages.append(allocator, .{ .language = language, .lines = lines });
}

fn languageLessThan(_: void, a: calibration.LangLines, b: calibration.LangLines) bool {
    return std.mem.lessThan(u8, a.language, b.language);
}

fn labelCorpus(io: std.Io, allocator: std.mem.Allocator, set: []const LoadedGrammar, corpus_dir: []const u8, paths: []const []const u8) !Corpus {
    var files: std.ArrayList(LabeledFile) = .empty;
    var skipped: std.ArrayList(calibration.SkippedFile) = .empty;
    var languages: std.ArrayList(calibration.LangLines) = .empty;
    for (paths) |rel| {
        switch (labelFor(set, grammar_set.fileBasename(rel))) {
            .ambiguous => try skipped.append(allocator, .{ .file = rel, .reason = .ambiguous }),
            .unlabeled => try skipped.append(allocator, .{ .file = rel, .reason = .unlabeled }),
            .language => |language| {
                const full_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ corpus_dir, rel });
                const source = source_reader.readOrFatal(source_reader.readSourceFile, io, allocator, full_path);
                try files.append(allocator, .{ .language = language, .source = source });
                try addLines(allocator, &languages, language, nonBlankLines(source));
            },
        }
    }
    std.mem.sort(calibration.LangLines, languages.items, {}, languageLessThan);
    return .{ .files = files.items, .skipped = skipped.items, .languages = languages.items };
}

/// Adds the distinct start lines of every pattern's events on one file to
/// `counts` (indexed by pattern index): a line counts once per pattern however
/// many events start on it.
fn countFile(allocator: std.mem.Allocator, lg: LoadedGrammar, file: LabeledFile, counts: []specificity.Counts) !void {
    const found = try pipeline.parseEvents(allocator, lg, file.source, null, false, false);
    const keys = try allocator.alloc(u64, found.len);
    for (found, keys) |event, *key| key.* = (@as(u64, event.pattern_index) << 32) | @as(u64, event.line);
    std.mem.sort(u64, keys, {}, std.sort.asc(u64));
    const own = if (lg.grammar.language) |name| std.mem.eql(u8, name, file.language) else false;
    for (keys, 0..) |key, i| {
        if (i > 0 and keys[i - 1] == key) continue;
        const c = &counts[@intCast(key >> 32)];
        if (own) c.own += 1 else c.other += 1;
    }
}

fn linesOutside(languages: []const calibration.LangLines, language: []const u8) u64 {
    var total: u64 = 0;
    for (languages) |l| {
        if (!std.mem.eql(u8, l.language, language)) total += l.lines;
    }
    return total;
}

fn buildCalibration(allocator: std.mem.Allocator, grammar_dir: []const u8, set: []const LoadedGrammar, corpus: Corpus) !calibration.Calibration {
    var entries: std.ArrayList(calibration.Entry) = .empty;
    var skipped_grammars: std.ArrayList(calibration.SkippedGrammar) = .empty;
    var no_other: std.ArrayList([]const u8) = .empty;
    for (set) |lg| {
        if (lg.grammar.prose_role) {
            try skipped_grammars.append(allocator, .{ .grammar = lg.name, .reason = .prose_role });
            continue;
        }
        const language = lg.grammar.language orelse {
            try skipped_grammars.append(allocator, .{ .grammar = lg.name, .reason = .no_language });
            continue;
        };
        const patterns = lg.grammar.patterns;
        const counts = try allocator.alloc(specificity.Counts, patterns.len);
        @memset(counts, .{});
        for (corpus.files) |file| try countFile(allocator, lg, file, counts);
        const lines_other = linesOutside(corpus.languages, language);
        if (lines_other == 0) try no_other.append(allocator, lg.name);
        var hex_buf: [16]u8 = undefined;
        const hash_hex = try allocator.dupe(u8, specificity.hashHex(lg.hash, &hex_buf));
        for (patterns, counts, 0..) |pattern, c, i| {
            try entries.append(allocator, .{
                .grammar = lg.name,
                .grammar_hash = hash_hex,
                .pattern = @intCast(i),
                .type_name = pattern.type_name,
                .category = shape.shapeCategory(pattern, lg.grammar.tokens),
                .n_fire_own = c.own,
                .n_fire_other = c.other,
                .lines_other = lines_other,
                .weight = if (c.own + c.other == 0) null else specificity.weight(lines_other, c.other),
            });
        }
    }
    return .{
        .grammar_dir = grammar_dir,
        .labeled_files = @intCast(corpus.files.len),
        .languages = corpus.languages,
        .skipped = corpus.skipped,
        .skipped_grammars = skipped_grammars.items,
        .no_other_language = no_other.items,
        .entries = entries.items,
    };
}

fn writeToFile(io: std.Io, path: []const u8, table: calibration.Calibration) void {
    const file = std.Io.Dir.cwd().createFile(io, path, .{}) catch {
        fatalError("failed to write file: {s}", .{path});
    };
    defer file.close(io);
    var buf: [4096]u8 = undefined;
    var w = file.writer(io, &buf);
    weights_table.writeTable(&w.interface, table) catch {
        fatalError("failed to write file: {s}", .{path});
    };
    w.interface.flush() catch {
        fatalError("failed to write file: {s}", .{path});
    };
}

/// `lasp calibrate <corpus-dir> --grammar-dir <dir> [-o <path>]`.
pub fn run(io: std.Io, allocator: std.mem.Allocator, parsed: args.ParsedArgs, stdout: *std.Io.Writer) !void {
    const grammar_dir = if (parsed.grammar) |g| g.path(true) else null;
    const gdir = grammar_dir orelse fatalError("calibrate command requires --grammar-dir", .{});
    var root = std.Io.Dir.cwd().openDir(io, parsed.target_path, .{ .iterate = true }) catch {
        fatalError("directory not found: {s}", .{parsed.target_path});
    };
    defer root.close(io);
    const set = try pipeline.loadDirGrammars(io, allocator, gdir);
    const paths = try pipeline.collectDirFiles(io, allocator, root, parsed.target_path);
    const corpus = try labelCorpus(io, allocator, set, parsed.target_path, paths);
    if (corpus.files.len == 0)
        fatalError("no labeled corpus files (check grammar extensions and [language] name)", .{});
    const table = try buildCalibration(allocator, gdir, set, corpus);
    if (parsed.output_path) |path| return writeToFile(io, path, table);
    try weights_table.writeTable(stdout, table);
}
