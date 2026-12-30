//! Typed reads over parsed TOML values for the grammar loader.
//!
//! This is the only file that reads `toml.Value` union payloads for the
//! loader. Callers hold values as opaque `Node`s and read them through a
//! `Reader`, so every read checks the active tag first. A wrong tag (or an
//! integer outside the requested range) returns the error named by the
//! `Key`; when that error is `WrongValueType` the `Diagnostic` is filled with
//! the key path and the expected type.
const GrammarError = @import("types.zig").GrammarError;
const std = @import("std");
const toml = @import("toml");
const utf8 = @import("../utf8.zig");

pub const Expected = enum { string, string_array, integer, number, boolean, table, table_array, array };

/// Filled when an accessor returns `error.WrongValueType`. The path is copied
/// into a fixed buffer because the TOML document is freed before the grammar
/// loader returns.
pub const Diagnostic = struct {
    path_buf: [96]u8 = undefined,
    path_len: usize = 0,
    /// Optional second fact for an error message (a fragment name, or what
    /// a name clashes with); empty when the error needs only the path.
    note_buf: [48]u8 = undefined,
    note_len: usize = 0,
    expected: Expected = .string,
    /// Integer range, valid when `expected == .integer`.
    lo: i64 = 0,
    hi: i64 = 0,

    pub fn path(self: *const Diagnostic) []const u8 {
        return self.path_buf[0..self.path_len];
    }

    pub fn note(self: *const Diagnostic) []const u8 {
        return self.note_buf[0..self.note_len];
    }

    pub fn setNote(self: *Diagnostic, text: []const u8) void {
        const n = @min(text.len, self.note_buf.len);
        @memcpy(self.note_buf[0..n], text[0..n]);
        self.note_len = n;
    }

    pub fn set(self: *Diagnostic, display_path: []const u8, expected: Expected, lo: i64, hi: i64) void {
        const n = @min(display_path.len, self.path_buf.len);
        @memcpy(self.path_buf[0..n], display_path[0..n]);
        self.path_len = n;
        self.expected = expected;
        self.lo = lo;
        self.hi = hi;
    }
};

/// The ASCII downgrade at a grammar value: `value`, read at `display_path`,
/// is from an ASCII vocabulary. A non-ASCII byte is `NotAscii` with the path,
/// the value and the byte offset in the diagnostic.
pub fn requireAsciiValue(diag: *Diagnostic, display_path: []const u8, value: []const u8) GrammarError!void {
    utf8.requireAscii(value) catch {
        diag.set(display_path, .string, @intCast(utf8.firstNonAscii(value).?), 0);
        diag.setNote(value);
        return error.NotAscii;
    };
}

/// Describes one key: the TOML key to look up, the path shown in messages,
/// and the error returned for a wrong tag or an out-of-range integer.
pub const Key = struct {
    name: []const u8,
    path: []const u8 = "",
    invalid: GrammarError = error.WrongValueType,
};

/// Opaque handle to a parsed TOML value. The payload is never read outside
/// this file.
pub const Node = struct {
    _v: *const toml.Value,

    pub fn wrap(v: *const toml.Value) Node {
        return .{ ._v = v };
    }

    /// True when the receiver is a table that holds `name`.
    pub fn has(self: Node, name: []const u8) bool {
        return self._v.get(name) != null;
    }

    pub const Tag = enum { string, integer, float, boolean, table, array, other };

    /// The coarse value kind the part walker dispatches on.
    pub fn tag(self: Node) Tag {
        return switch (std.meta.activeTag(self._v.*)) {
            .string => .string,
            .integer => .integer,
            .float => .float,
            .bool => .boolean,
            .table => .table,
            .array => .array,
            else => .other,
        };
    }

    pub fn stringValue(self: Node) ?[]const u8 {
        return switch (self._v.*) {
            .string => |s| s,
            else => null,
        };
    }

    pub fn arrayValue(self: Node) ?NodeList {
        return switch (self._v.*) {
            .array => |a| NodeList{ ._items = a.items.items },
            else => null,
        };
    }
};

/// Read-only view of a TOML array's elements.
pub const NodeList = struct {
    _items: []const toml.Value,

    pub fn len(self: NodeList) usize {
        return self._items.len;
    }

    pub fn at(self: NodeList, i: usize) Node {
        return .{ ._v = &self._items[i] };
    }
};

/// One `key = value` entry of a table.
pub const Entry = struct {
    key: []const u8,
    value: Node,
};

pub const Iterator = struct {
    _it: std.StringArrayHashMapUnmanaged(*toml.Value).Iterator,

    pub fn next(self: *Iterator) ?Entry {
        const e = self._it.next() orelse return null;
        return .{ .key = e.key_ptr.*, .value = Node.wrap(e.value_ptr.*) };
    }
};

/// Parses a TOML document. The caller owns the result and frees it with
/// `deinit`. Syntax errors map to `InvalidToml`.
pub fn parseDocument(allocator: std.mem.Allocator, source: []const u8) GrammarError!*toml.Document {
    return toml.parse(allocator, source, .{}) catch return error.InvalidToml;
}

pub const Reader = struct {
    diag: *Diagnostic,

    fn fail(r: Reader, k: Key, expected: Expected, lo: i64, hi: i64) GrammarError {
        if (k.invalid == error.WrongValueType) r.diag.set(k.path, expected, lo, hi);
        return k.invalid;
    }

    fn lookup(t: Node, k: Key) ?*const toml.Value {
        return t._v.get(k.name);
    }

    // --- Reads of a node itself (array items, table entries) ---

    pub fn stringOf(r: Reader, n: Node, k: Key) GrammarError![]const u8 {
        return switch (n._v.*) {
            .string => |s| s,
            else => r.fail(k, .string, 0, 0),
        };
    }

    /// Like `stringOf`, for an item of an array of strings: a wrong tag reports
    /// the whole value as an array of strings.
    pub fn stringItemOf(r: Reader, n: Node, k: Key) GrammarError![]const u8 {
        return r.stringOf(n, k) catch |e| switch (e) {
            error.WrongValueType => r.fail(k, .string_array, 0, 0),
            else => e,
        };
    }

    pub fn tableOf(r: Reader, n: Node, k: Key) GrammarError!Node {
        return switch (n._v.*) {
            .table => n,
            else => r.fail(k, .table, 0, 0),
        };
    }

    /// An array of strings read from `list`; the returned slice is allocated
    /// from `allocator` and the strings still point into the document.
    fn stringItems(r: Reader, list: NodeList, k: Key, allocator: std.mem.Allocator) GrammarError![]const []const u8 {
        const out = try allocator.alloc([]const u8, list.len());
        errdefer allocator.free(out);
        for (0..list.len()) |i| {
            out[i] = try r.stringItemOf(list.at(i), k);
        }
        return out;
    }

    // --- Optional keyed reads: null means the key is absent ---

    pub fn optString(r: Reader, t: Node, k: Key) GrammarError!?[]const u8 {
        const v = lookup(t, k) orelse return null;
        return try r.stringOf(Node.wrap(v), k);
    }

    pub fn optArray(r: Reader, t: Node, k: Key) GrammarError!?NodeList {
        return r.optArrayExpecting(t, k, .array);
    }

    /// Like `optArray`; a non-array value is reported as `expected` (for
    /// callers that read the items as strings or tables next).
    pub fn optArrayExpecting(r: Reader, t: Node, k: Key, expected: Expected) GrammarError!?NodeList {
        const v = lookup(t, k) orelse return null;
        return switch (v.*) {
            .array => |a| NodeList{ ._items = a.items.items },
            else => r.fail(k, expected, 0, 0),
        };
    }

    /// Array whose items must all be strings. The returned slice is allocated
    /// from `allocator`; the strings still point into the document.
    pub fn optStringArray(r: Reader, t: Node, k: Key, allocator: std.mem.Allocator) GrammarError!?[]const []const u8 {
        const list = (try r.optArrayExpecting(t, k, .string_array)) orelse return null;
        return try r.stringItems(list, k, allocator);
    }

    pub const StringOrStrings = union(enum) { one: []const u8, many: []const []const u8 };

    /// A string or an array of strings. A wrong type is `k.invalid`.
    pub fn optStringOrStrings(r: Reader, t: Node, k: Key, allocator: std.mem.Allocator) GrammarError!?StringOrStrings {
        const v = lookup(t, k) orelse return null;
        return switch (v.*) {
            .string => .{ .one = v.string },
            .array => |a| .{ .many = try r.stringItems(NodeList{ ._items = a.items.items }, k, allocator) },
            else => r.fail(k, .string_array, 0, 0),
        };
    }

    /// Integer within `lo..hi` (inclusive). A float, another tag, or an
    /// out-of-range integer returns `k.invalid`.
    pub fn optInt(r: Reader, t: Node, k: Key, lo: i64, hi: i64) GrammarError!?i64 {
        const v = lookup(t, k) orelse return null;
        return switch (v.*) {
            .integer => |i| if (i < lo or i > hi) r.fail(k, .integer, lo, hi) else i,
            else => r.fail(k, .integer, lo, hi),
        };
    }

    /// A float or an integer, as an f32. Non-finite floats (nan, inf, -inf,
    /// and finite f64 values too large for f32) fail like a wrong type.
    pub fn optNumber(r: Reader, t: Node, k: Key) GrammarError!?f32 {
        const v = lookup(t, k) orelse return null;
        return switch (v.*) {
            .float => |f| blk: {
                const cast = @as(f32, @floatCast(f));
                if (!std.math.isFinite(cast)) return r.fail(k, .number, 0, 0);
                break :blk cast;
            },
            .integer => |i| @as(f32, @floatFromInt(i)),
            else => r.fail(k, .number, 0, 0),
        };
    }

    pub fn optBool(r: Reader, t: Node, k: Key) GrammarError!?bool {
        const v = lookup(t, k) orelse return null;
        return switch (v.*) {
            .bool => |b| b,
            else => r.fail(k, .boolean, 0, 0),
        };
    }

    pub fn optTable(r: Reader, t: Node, k: Key) GrammarError!?Node {
        const v = lookup(t, k) orelse return null;
        return try r.tableOf(Node.wrap(v), k);
    }

    /// Array of tables: the value must be an array and every element a table.
    pub fn optTableArray(r: Reader, t: Node, k: Key) GrammarError!?NodeList {
        const list = (try r.optArrayExpecting(t, k, .table_array)) orelse return null;
        for (0..list.len()) |i| {
            _ = r.tableOf(list.at(i), k) catch |e| switch (e) {
                error.WrongValueType => return r.fail(k, .table_array, 0, 0),
                else => return e,
            };
        }
        return list;
    }

    /// Iterates the entries of a table node; the node must be a table.
    pub fn tableEntries(r: Reader, t: Node, k: Key) GrammarError!Iterator {
        return switch (t._v.*) {
            .table => |tb| Iterator{ ._it = tb.map.iterator() },
            else => r.fail(k, .table, 0, 0),
        };
    }

    // --- Required keyed reads: absent returns `missing` ---

    pub fn reqString(r: Reader, t: Node, k: Key, missing: GrammarError) GrammarError![]const u8 {
        return (try r.optString(t, k)) orelse missing;
    }

    pub fn reqTableArray(r: Reader, t: Node, k: Key, missing: GrammarError) GrammarError!NodeList {
        return (try r.optTableArray(t, k)) orelse missing;
    }
};
