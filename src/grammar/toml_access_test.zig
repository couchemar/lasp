const std = @import("std");
const testing = std.testing;
const ta = @import("toml_access.zig");
const Expected = ta.Expected;
const Diagnostic = ta.Diagnostic;
const Key = ta.Key;
const Node = ta.Node;
const NodeList = ta.NodeList;
const Entry = ta.Entry;
const Iterator = ta.Iterator;
const Reader = ta.Reader;
const parseDocument = ta.parseDocument;
const H = @import("toml_access_test_helpers.zig");
const testDoc = H.testDoc;
const rootNode = H.rootNode;

test "toml_access: parseDocument maps syntax errors to InvalidToml" {
    try testing.expectError(error.InvalidToml, parseDocument(testing.allocator, "a = = ["));
}

test "toml_access: optString absent, correct and wrong tags" {
    const doc = try testDoc("s = \"x\"\nn = 1\nb = true\narr = [\"a\"]\ntb = { a = 1 }\n");
    defer doc.deinit();
    var d: Diagnostic = .{};
    const r = Reader{ .diag = &d };
    const root = rootNode(doc);
    try testing.expectEqual(@as(?[]const u8, null), try r.optString(root, .{ .name = "missing" }));
    try testing.expectEqualStrings("x", (try r.optString(root, .{ .name = "s" })).?);
    for ([_][]const u8{ "n", "b", "arr", "tb" }) |name| {
        try testing.expectError(error.WrongValueType, r.optString(root, .{ .name = name, .path = "p" }));
    }
    try testing.expectError(error.InvalidPriorValue, r.optString(root, .{ .name = "n", .invalid = error.InvalidPriorValue }));
}

test "toml_access: optInt range edges and wrong tags" {
    const doc = try testDoc("lo = 0\nhi = 255\nbelow = -1\nabove = 256\nmin = -9223372036854775808\nmax = 9223372036854775807\nf = 1.5\ns = \"a\"\n");
    defer doc.deinit();
    var d: Diagnostic = .{};
    const r = Reader{ .diag = &d };
    const root = rootNode(doc);
    try testing.expectEqual(@as(?i64, 0), try r.optInt(root, .{ .name = "lo" }, 0, 255));
    try testing.expectEqual(@as(?i64, 255), try r.optInt(root, .{ .name = "hi" }, 0, 255));
    try testing.expectEqual(@as(?i64, null), try r.optInt(root, .{ .name = "nope" }, 0, 255));
    for ([_][]const u8{ "below", "above", "min", "max", "f", "s" }) |name| {
        try testing.expectError(error.WrongValueType, r.optInt(root, .{ .name = name, .path = "depth" }, 0, 255));
    }
    try testing.expectEqual(Expected.integer, d.expected);
    try testing.expectEqual(@as(i64, 0), d.lo);
    try testing.expectEqual(@as(i64, 255), d.hi);
    try testing.expectEqualStrings("depth", d.path());
    try testing.expectEqual(@as(?i64, std.math.maxInt(i64)), try r.optInt(root, .{ .name = "max" }, std.math.minInt(i64), std.math.maxInt(i64)));
    try testing.expectError(error.InvalidExtentAtColumn, r.optInt(root, .{ .name = "above", .invalid = error.InvalidExtentAtColumn }, 0, 255));
}

test "toml_access: optNumber accepts float and integer only" {
    const doc = try testDoc("f = 0.5\ni = 2\ns = \"x\"\n");
    defer doc.deinit();
    var d: Diagnostic = .{};
    const r = Reader{ .diag = &d };
    const root = rootNode(doc);
    try testing.expectEqual(@as(?f32, 0.5), try r.optNumber(root, .{ .name = "f" }));
    try testing.expectEqual(@as(?f32, 2.0), try r.optNumber(root, .{ .name = "i" }));
    try testing.expectEqual(@as(?f32, null), try r.optNumber(root, .{ .name = "none" }));
    try testing.expectError(error.InvalidWeightValue, r.optNumber(root, .{ .name = "s", .invalid = error.InvalidWeightValue }));
}

test "toml_access: optNumber rejects non-finite floats" {
    const doc = try testDoc("n = nan\np = inf\nm = -inf\nbig = 1e300\n");
    defer doc.deinit();
    var d: Diagnostic = .{};
    const r = Reader{ .diag = &d };
    const root = rootNode(doc);
    try testing.expectError(error.InvalidWeightValue, r.optNumber(root, .{ .name = "n", .invalid = error.InvalidWeightValue }));
    try testing.expectError(error.InvalidWeightValue, r.optNumber(root, .{ .name = "p", .invalid = error.InvalidWeightValue }));
    try testing.expectError(error.InvalidWeightValue, r.optNumber(root, .{ .name = "m", .invalid = error.InvalidWeightValue }));
    try testing.expectError(error.InvalidWeightValue, r.optNumber(root, .{ .name = "big", .invalid = error.InvalidWeightValue }));
}

test "toml_access: optBool and optTable and optArray tags" {
    const doc = try testDoc("b = true\nn = 1\nt = { a = 1 }\na = [1, 2]\n");
    defer doc.deinit();
    var d: Diagnostic = .{};
    const r = Reader{ .diag = &d };
    const root = rootNode(doc);
    try testing.expectEqual(@as(?bool, true), try r.optBool(root, .{ .name = "b" }));
    try testing.expectError(error.WrongValueType, r.optBool(root, .{ .name = "n" }));
    try testing.expect((try r.optTable(root, .{ .name = "t" })) != null);
    try testing.expectError(error.WrongValueType, r.optTable(root, .{ .name = "n" }));
    try testing.expectEqual(@as(usize, 2), (try r.optArray(root, .{ .name = "a" })).?.len());
    try testing.expectError(error.WrongValueType, r.optArray(root, .{ .name = "t" }));
    try testing.expectEqual(Expected.array, d.expected);
}

test "toml_access: a scalar given for a table key is a wrong type, not absent" {
    const doc = try testDoc("blocks = 1\n");
    defer doc.deinit();
    var d: Diagnostic = .{};
    const r = Reader{ .diag = &d };
    try testing.expectError(error.WrongValueType, r.optTable(rootNode(doc), .{ .name = "blocks", .path = "blocks" }));
    try testing.expectEqual(Expected.table, d.expected);
    try testing.expectEqualStrings("blocks", d.path());
}

test "toml_access: optStringArray rejects a bad element" {
    const doc = try testDoc("ok = [\"a\", \"b\"]\nbad = [\"a\", 1]\nscalar = \"a\"\n");
    defer doc.deinit();
    var d: Diagnostic = .{};
    const r = Reader{ .diag = &d };
    const root = rootNode(doc);
    const ok = (try r.optStringArray(root, .{ .name = "ok" }, testing.allocator)).?;
    defer testing.allocator.free(ok);
    try testing.expectEqual(@as(usize, 2), ok.len);
    try testing.expectEqualStrings("b", ok[1]);
    try testing.expectError(error.WrongValueType, r.optStringArray(root, .{ .name = "bad", .path = "bad" }, testing.allocator));
    try testing.expectEqual(Expected.string_array, d.expected);
    try testing.expectError(error.InvalidExtensionsList, r.optStringArray(root, .{ .name = "scalar", .invalid = error.InvalidExtensionsList }, testing.allocator));
    try testing.expectEqual(@as(?[]const []const u8, null), try r.optStringArray(root, .{ .name = "none" }, testing.allocator));
}

test "toml_access: optTableArray rejects non-table elements" {
    const doc = try testDoc("good = [{ a = 1 }, { a = 2 }]\nbad = [{ a = 1 }, 2]\nscalar = 1\n");
    defer doc.deinit();
    var d: Diagnostic = .{};
    const r = Reader{ .diag = &d };
    const root = rootNode(doc);
    const good = (try r.optTableArray(root, .{ .name = "good" })).?;
    try testing.expectEqual(@as(usize, 2), good.len());
    try testing.expectError(error.WrongValueType, r.optTableArray(root, .{ .name = "bad" }));
    try testing.expectError(error.WrongValueType, r.optTableArray(root, .{ .name = "scalar" }));
    try testing.expectError(error.MissingPatterns, r.reqTableArray(root, .{ .name = "none" }, error.MissingPatterns));
}

test "toml_access: reqString returns the caller's missing error only when absent" {
    const doc = try testDoc("s = \"x\"\nn = 1\n");
    defer doc.deinit();
    var d: Diagnostic = .{};
    const r = Reader{ .diag = &d };
    const root = rootNode(doc);
    try testing.expectEqualStrings("x", try r.reqString(root, .{ .name = "s" }, error.InvalidCountTable));
    try testing.expectError(error.InvalidCountTable, r.reqString(root, .{ .name = "none" }, error.InvalidCountTable));
    try testing.expectError(error.WrongValueType, r.reqString(root, .{ .name = "n" }, error.InvalidCountTable));
}

test "toml_access: tableEntries iterates in order and rejects non-tables" {
    const doc = try testDoc("[t]\na = 1\nb = 2\n");
    defer doc.deinit();
    var d: Diagnostic = .{};
    const r = Reader{ .diag = &d };
    const root = rootNode(doc);
    const t = (try r.optTable(root, .{ .name = "t" })).?;
    var it = try r.tableEntries(t, .{ .name = "t" });
    try testing.expectEqualStrings("a", it.next().?.key);
    try testing.expectEqualStrings("b", it.next().?.key);
    try testing.expect(it.next() == null);
    const doc2 = try testDoc("t = 1\n");
    defer doc2.deinit();
    try testing.expectError(error.WrongValueType, r.tableEntries(Node.wrap(doc2.root.get("t").?), .{ .name = "t" }));
}

test "toml_access: Diagnostic path survives freeing the document" {
    var d: Diagnostic = .{};
    const r = Reader{ .diag = &d };
    {
        const doc = try testDoc("k = 1\n");
        defer doc.deinit();
        var buf: [16]u8 = undefined;
        const p = try std.fmt.bufPrint(&buf, "[{s}] {s}", .{ "sec", "k" });
        try testing.expectError(error.WrongValueType, r.optString(rootNode(doc), .{ .name = "k", .path = p }));
    }
    try testing.expectEqualStrings("[sec] k", d.path());
}

test "toml_access: a 200-byte path truncates without failure" {
    const long = "x" ** 200;
    const doc = try testDoc("k = 1\n");
    defer doc.deinit();
    var d: Diagnostic = .{};
    const r = Reader{ .diag = &d };
    try testing.expectError(error.WrongValueType, r.optString(rootNode(doc), .{ .name = "k", .path = long }));
    try testing.expectEqual(@as(usize, 96), d.path().len);
}

test "toml_access: guarded variants leave the diagnostic untouched" {
    const doc = try testDoc("k = 1\n");
    defer doc.deinit();
    var d: Diagnostic = .{};
    const r = Reader{ .diag = &d };
    try testing.expectError(error.InvalidCountTable, r.optString(rootNode(doc), .{ .name = "k", .path = "p", .invalid = error.InvalidCountTable }));
    try testing.expectEqual(@as(usize, 0), d.path().len);
}

test "toml_access: optStringOrStrings accepts string, array, rejects wrong type and non-string item" {
    const doc = try testDoc("s = \"none\"\na = [\"x\", \"y\"]\nbad = 1\nmixed = [\"x\", 1]\n");
    defer doc.deinit();
    var d: Diagnostic = .{};
    const r = Reader{ .diag = &d };
    const root = rootNode(doc);

    const s = (try r.optStringOrStrings(root, .{ .name = "s" }, testing.allocator)).?;
    try testing.expectEqualStrings("none", s.one);

    const a = (try r.optStringOrStrings(root, .{ .name = "a" }, testing.allocator)).?;
    defer testing.allocator.free(a.many);
    try testing.expectEqual(@as(usize, 2), a.many.len);
    try testing.expectEqualStrings("x", a.many[0]);
    try testing.expectEqualStrings("y", a.many[1]);

    try testing.expectError(error.InvalidNestKey, r.optStringOrStrings(root, .{ .name = "bad", .path = "nest", .invalid = error.InvalidNestKey }, testing.allocator));
    try testing.expectError(error.InvalidNestKey, r.optStringOrStrings(root, .{ .name = "mixed", .path = "nest2", .invalid = error.InvalidNestKey }, testing.allocator));
    try testing.expect((try r.optStringOrStrings(root, .{ .name = "none" }, testing.allocator)) == null);
}
