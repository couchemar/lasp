const diagnostics = @import("diagnostics.zig");
const grammar_compiler = @import("../grammar/compiler.zig");
const grammar_loader = @import("../grammar/loader.zig");
const scoring = @import("../grammar/scoring.zig");
const specificity = @import("../evidence/specificity.zig");
const std = @import("std");
const fatalError = diagnostics.fatalError;
const grammarErrorDetail = diagnostics.grammarErrorDetail;
const grammar_model = @import("../grammar/grammar_model.zig");
const readSourceFile = @import("source.zig").readSourceFile;
const toml_access = @import("../grammar/toml_access.zig");
/// Suffix match test in `--grammar-dir` extension matching. The dot-less form
/// (e.g. `erl`) is the broader documented suffix.
pub fn basenameMatchesExtension(basename: []const u8, ext: []const u8) bool {
    return std.mem.endsWith(u8, basename, ext);
}

/// Byte-order comparator for `[]const u8` (`std.mem.lessThan`), the single
/// deterministic order used for grammar names, directory paths and file lists.
pub fn byteLessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

pub const default_grammar_dir = ".lasp/grammars";
pub const default_weights_path = ".lasp/weights.toml";

pub const LoadedGrammar = struct {
    name: []const u8,
    grammar: grammar_model.Grammar,
    automaton: grammar_compiler.Automaton,
    /// Wyhash of the grammar file bytes, computed once in `loadGrammarFile`.
    hash: u64,

    /// Identity (file basename) and file hash as plain values for `src/evidence/`.
    pub fn ref(self: LoadedGrammar) specificity.GrammarRef {
        return .{ .identity = self.name, .hash = self.hash };
    }
};

/// Loads every *.toml from gdir (sorted by filename), compiling each automaton
/// once. Fatal (existing messages, naming the offending path) on read/parse
/// failure; only a missing/not-a-directory gdir yields error.GrammarDirNotFound.
pub fn loadGrammarsFromDir(io: std.Io, allocator: std.mem.Allocator, gdir: []const u8) ![]LoadedGrammar {
    var handle = std.Io.Dir.cwd().openDir(io, gdir, .{ .iterate = true }) catch return error.GrammarDirNotFound;
    defer handle.close(io);

    // Deterministic order: sort the *.toml basenames.
    var names: std.ArrayList([]const u8) = .empty;
    var it = handle.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.name, ".toml")) continue;
        try names.append(allocator, try allocator.dupe(u8, entry.name));
    }
    std.mem.sort([]const u8, names.items, {}, byteLessThan);

    var loaded: std.ArrayList(LoadedGrammar) = .empty;
    for (names.items) |name| {
        const path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ gdir, name });
        try loaded.append(allocator, try loadGrammarFile(io, allocator, path, name));
    }
    return try loaded.toOwnedSlice(allocator);
}

/// The only place a grammar file becomes a compiled grammar. Fatal (existing
/// messages, naming `path`) on read or parse failure.
pub fn loadGrammarFile(io: std.Io, allocator: std.mem.Allocator, path: []const u8, name: []const u8) !LoadedGrammar {
    const grammar_source = readSourceFile(io, allocator, path) catch {
        fatalError("failed to read grammar file: {s}", .{path});
    };
    var diag: toml_access.Diagnostic = .{};
    const grammar = grammar_loader.parseGrammarDiag(grammar_source, allocator, &diag) catch |err| {
        var detail_buf: [256]u8 = undefined;
        const msg: []const u8 = grammarErrorDetail(err, &diag, &detail_buf);
        fatalError("{s}: {s}", .{ msg, path });
    };
    // Post-load step (design C2, task 3.4): derive per-pattern floors once.
    scoring.applyDerivedFloors(grammar.patterns, grammar.weights);
    return .{
        .name = name,
        .grammar = grammar,
        .automaton = try grammar_compiler.compile(grammar.patterns, allocator),
        .hash = std.hash.Wyhash.hash(0, grammar_source),
    };
}

/// The only extension-match rule: a grammar with no extensions never matches;
/// otherwise any extension that suffix-matches the basename.
pub fn grammarMatches(grammar: grammar_model.Grammar, basename: []const u8) bool {
    for (grammar.extensions) |ext| {
        if (basenameMatchesExtension(basename, ext)) return true;
    }
    return false;
}

/// The one decision behind the directory-mode hint: the set is non-empty, the
/// target has at least one file, and no file matches any grammar. An empty
/// target has nothing to be misconfigured, so it gets no hint.
pub fn noFileMatches(set: []const LoadedGrammar, paths: []const []const u8) bool {
    if (set.len == 0 or paths.len == 0) return false;
    for (paths) |rel| {
        const base = fileBasename(rel);
        for (set) |lg| {
            if (grammarMatches(lg.grammar, base)) return false;
        }
    }
    return true;
}
/// True when at least one grammar of the set declares no extensions.
pub fn anyLacksExtensions(set: []const LoadedGrammar) bool {
    for (set) |lg| {
        if (lg.grammar.extensions.len == 0) return true;
    }
    return false;
}
/// Grammars of the default dir (.lasp/grammars); an absent or not-a-directory
/// default yields an empty slice.
pub fn loadDefaultGrammars(io: std.Io, allocator: std.mem.Allocator) ![]LoadedGrammar {
    return loadGrammarsFromDir(io, allocator, default_grammar_dir) catch |e| switch (e) {
        error.GrammarDirNotFound => &.{},
        else => return e,
    };
}

/// Last path segment; posix separator only (targets are CLI paths).
pub fn fileBasename(path: []const u8) []const u8 {
    return if (std.mem.lastIndexOfScalar(u8, path, '/')) |i| path[i + 1 ..] else path;
}

/// Default grammar set for a single target file: all grammars from
/// .lasp/grammars whose extensions suffix-match the target's basename.
/// Empty for stdin ("-", no basename; the default dir is not loaded) and for
/// an absent default dir.
pub fn resolveDefaultGrammars(io: std.Io, allocator: std.mem.Allocator, target_path: []const u8) ![]LoadedGrammar {
    if (std.mem.eql(u8, target_path, "-")) return &.{};
    const loaded = try loadDefaultGrammars(io, allocator);
    const base = fileBasename(target_path);
    var matches: std.ArrayList(LoadedGrammar) = .empty;
    for (loaded) |lg| {
        if (grammarMatches(lg.grammar, base)) try matches.append(allocator, lg);
    }
    return try matches.toOwnedSlice(allocator);
}
