const calibration = @import("calibration.zig");
const grammar_model = @import("../grammar/grammar_model.zig");
const shape = @import("shape.zig");
const specificity = @import("specificity.zig");
const std = @import("std");
const token_vocab = @import("../grammar/token_vocab.zig");
const toml_access = @import("../grammar/toml_access.zig");
const types = @import("../grammar/types.zig");

pub const Calibration = calibration.Calibration;
pub const Entry = calibration.Entry;
pub const Diagnostic = toml_access.Diagnostic;

/// The only Weights_Table format version this build writes and reads.
pub const format_version: i64 = 1;

pub const LoadError = types.GrammarError || error{ UnsupportedFormat, WeightOutOfRange, MissingKey, UnknownCategory };

// --- Writer ---

/// Writes `s` as a TOML basic string: `"` and `\` escaped, `\b \t \n \f \r`
/// by name, every other control byte (0x00-0x1F, 0x7F) as `\u00XX`.
pub fn writeTomlString(w: *std.Io.Writer, s: []const u8) std.Io.Writer.Error!void {
    try w.writeByte('"');
    for (s) |c| {
        switch (c) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            0x08 => try w.writeAll("\\b"),
            '\t' => try w.writeAll("\\t"),
            '\n' => try w.writeAll("\\n"),
            0x0C => try w.writeAll("\\f"),
            '\r' => try w.writeAll("\\r"),
            0x00...0x07, 0x0B, 0x0E...0x1F, 0x7F => try w.print("\\u{X:0>4}", .{c}),
            else => try w.writeByte(c),
        }
    }
    try w.writeByte('"');
}

fn isBareKey(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| {
        const ok = std.ascii.isAlphanumeric(c) or c == '_' or c == '-';
        if (!ok) return false;
    }
    return true;
}

fn writeTomlKey(w: *std.Io.Writer, key: []const u8) std.Io.Writer.Error!void {
    if (isBareKey(key)) {
        try w.writeAll(key);
    } else {
        try writeTomlString(w, key);
    }
}

fn writeMeta(w: *std.Io.Writer, table: Calibration) std.Io.Writer.Error!void {
    try w.print("[meta]\nformat = {d}\ngrammar_dir = ", .{format_version});
    try writeTomlString(w, table.grammar_dir);
    try w.print("\nlabeled_files = {d}\nskipped = [", .{table.labeled_files});
    for (table.skipped, 0..) |s, i| {
        try w.writeAll(if (i == 0) " { file = " else ", { file = ");
        try writeTomlString(w, s.file);
        try w.print(", reason = \"{s}\" }}", .{@tagName(s.reason)});
    }
    try w.writeAll(if (table.skipped.len == 0) "]\nskipped_grammars = [" else " ]\nskipped_grammars = [");
    for (table.skipped_grammars, 0..) |s, i| {
        try w.writeAll(if (i == 0) " { grammar = " else ", { grammar = ");
        try writeTomlString(w, s.grammar);
        try w.print(", reason = \"{s}\" }}", .{@tagName(s.reason)});
    }
    try w.writeAll(if (table.skipped_grammars.len == 0) "]\nno_other_language = [" else " ]\nno_other_language = [");
    for (table.no_other_language, 0..) |name, i| {
        try w.writeAll(if (i == 0) " " else ", ");
        try writeTomlString(w, name);
    }
    try w.writeAll(if (table.no_other_language.len == 0) "]\n[meta.lines]\n" else " ]\n[meta.lines]\n");
    for (table.languages) |l| {
        try writeTomlKey(w, l.language);
        try w.print(" = {d}\n", .{l.lines});
    }
}

fn writeEntry(w: *std.Io.Writer, e: Entry) std.Io.Writer.Error!void {
    try w.writeAll("[[pattern]]\ngrammar = ");
    try writeTomlString(w, e.grammar);
    try w.writeAll("\ngrammar_hash = ");
    try writeTomlString(w, e.grammar_hash);
    try w.print("\npattern = {d}\ntype = ", .{e.pattern});
    try writeTomlString(w, e.type_name);
    try w.print("\ncategory = \"{s}\"\nn_fire_own = {d}\nn_fire_other = {d}\nlines_other = {d}\n", .{
        shape.categoryName(e.category), e.n_fire_own, e.n_fire_other, e.lines_other,
    });
    if (e.weight) |wt| try w.print("weight = {d:.4}\n", .{wt});
}

/// Writes the Weights_Table: `[meta]`, `[meta.lines]`, then one `[[pattern]]`
/// per entry in the order given, `weight` with exactly four decimals.
pub fn writeTable(w: *std.Io.Writer, table: Calibration) std.Io.Writer.Error!void {
    try writeMeta(w, table);
    for (table.entries) |e| try writeEntry(w, e);
}

// --- Loader ---

/// A loaded Weights_Table: the entries, in file order.
pub const WeightsTable = struct {
    entries: []const Entry,

    /// Parses a Weights_Table through the TOML access layer. Every string is
    /// duplicated into `allocator`, so pass an arena. On a validation error
    /// `diag` names the offending key.
    pub fn load(allocator: std.mem.Allocator, bytes: []const u8, diag: *Diagnostic) LoadError!WeightsTable {
        const r = toml_access.Reader{ .diag = diag };
        var doc = try toml_access.parseDocument(allocator, bytes);
        defer doc.deinit();
        const root = toml_access.Node.wrap(doc.root);
        try checkFormat(r, root, diag);
        const list = (try r.optTableArray(root, .{ .name = "pattern", .path = "pattern" })) orelse return .{ .entries = &.{} };
        const entries = try allocator.alloc(Entry, list.len());
        for (entries, 0..) |*e, i| e.* = try loadEntry(.{ .diag = diag, .table = list.at(i), .index = i }, allocator);
        return .{ .entries = entries };
    }

    /// The weight a consumer uses for a pattern of a loaded grammar: the
    /// measured weight when the table has one for (grammar identity, pattern
    /// index) and its grammar hash matches the loaded file, else the
    /// Shape_Category fallback.
    pub fn effective(self: WeightsTable, grammar: specificity.GrammarRef, pattern_index: u32, pattern: grammar_model.Pattern, vocab: *const token_vocab.Vocabulary) f32 {
        var hex_buf: [16]u8 = undefined;
        const hex = specificity.hashHex(grammar.hash, &hex_buf);
        for (self.entries) |e| {
            if (e.pattern != pattern_index or !std.mem.eql(u8, e.grammar, grammar.identity)) continue;
            if (!std.mem.eql(u8, e.grammar_hash, hex)) break;
            if (e.weight) |wt| return wt;
            break;
        }
        return shape.fallbackWeight(shape.shapeCategory(pattern, vocab));
    }

    /// Identities of the grammars in `set` that have table entries whose hash
    /// differs from the loaded file's hash (their entries are ignored).
    /// Caller owns the returned slice; the strings are borrowed from `set`.
    pub fn staleGrammars(self: WeightsTable, allocator: std.mem.Allocator, set: []const specificity.GrammarRef) std.mem.Allocator.Error![]const []const u8 {
        var stale: std.ArrayList([]const u8) = .empty;
        errdefer stale.deinit(allocator);
        for (set) |g| {
            var hex_buf: [16]u8 = undefined;
            const hex = specificity.hashHex(g.hash, &hex_buf);
            entries: for (self.entries) |e| {
                if (!std.mem.eql(u8, e.grammar, g.identity)) continue :entries;
                if (std.mem.eql(u8, e.grammar_hash, hex)) continue :entries;
                try stale.append(allocator, g.identity);
                break;
            }
        }
        return stale.toOwnedSlice(allocator);
    }
};

fn checkFormat(r: toml_access.Reader, root: toml_access.Node, diag: *Diagnostic) LoadError!void {
    const meta = (try r.optTable(root, .{ .name = "meta", .path = "meta" })) orelse return missingKey(diag, "meta");
    const format = (try r.optInt(meta, .{ .name = "format", .path = "meta.format" }, std.math.minInt(i64), std.math.maxInt(i64))) orelse
        return missingKey(diag, "meta.format");
    if (format != format_version) {
        diag.set("meta.format", .integer, format_version, format_version);
        return error.UnsupportedFormat;
    }
}

fn missingKey(diag: *Diagnostic, path: []const u8) error{MissingKey} {
    diag.set(path, .string, 0, 0);
    return error.MissingKey;
}

/// Reads the keys of one `[[pattern]]` entry; every error names `pattern[i].key`.
const EntryReader = struct {
    diag: *Diagnostic,
    table: toml_access.Node,
    index: usize,

    fn reader(self: EntryReader) toml_access.Reader {
        return .{ .diag = self.diag };
    }

    fn path(self: EntryReader, buf: []u8, key: []const u8) []const u8 {
        return std.fmt.bufPrint(buf, "pattern[{d}].{s}", .{ self.index, key }) catch "pattern";
    }

    fn text(self: EntryReader, key: []const u8) LoadError![]const u8 {
        var buf: [96]u8 = undefined;
        const p = self.path(&buf, key);
        return (try self.reader().optString(self.table, .{ .name = key, .path = p })) orelse missingKey(self.diag, p);
    }

    fn int(self: EntryReader, key: []const u8, hi: i64) LoadError!i64 {
        var buf: [96]u8 = undefined;
        const p = self.path(&buf, key);
        return (try self.reader().optInt(self.table, .{ .name = key, .path = p }, 0, hi)) orelse missingKey(self.diag, p);
    }

    fn category(self: EntryReader) LoadError!shape.ShapeCategory {
        const name = try self.text("category");
        return std.meta.stringToEnum(shape.ShapeCategory, name) orelse {
            var buf: [96]u8 = undefined;
            self.diag.set(self.path(&buf, "category"), .string, 0, 0);
            return error.UnknownCategory;
        };
    }

    fn weight(self: EntryReader) LoadError!?f32 {
        var buf: [96]u8 = undefined;
        const p = self.path(&buf, "weight");
        const wt = (try self.reader().optNumber(self.table, .{ .name = "weight", .path = p })) orelse return null;
        if (!(wt >= 0.0 and wt <= 1.0)) {
            self.diag.set(p, .number, 0, 1);
            return error.WeightOutOfRange;
        }
        return wt;
    }
};

fn loadEntry(er: EntryReader, allocator: std.mem.Allocator) LoadError!Entry {
    const grammar = try allocator.dupe(u8, try er.text("grammar"));
    const grammar_hash = try allocator.dupe(u8, try er.text("grammar_hash"));
    const type_name = try allocator.dupe(u8, try er.text("type"));
    const category = try er.category();
    const weight = try er.weight();
    return .{
        .grammar = grammar,
        .grammar_hash = grammar_hash,
        .pattern = @intCast(try er.int("pattern", std.math.maxInt(u32))),
        .type_name = type_name,
        .category = category,
        .n_fire_own = @intCast(try er.int("n_fire_own", std.math.maxInt(u32))),
        .n_fire_other = @intCast(try er.int("n_fire_other", std.math.maxInt(u32))),
        .lines_other = @intCast(try er.int("lines_other", std.math.maxInt(i64))),
        .weight = weight,
    };
}
