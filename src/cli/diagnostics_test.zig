const std = @import("std");
const testing = std.testing;
const diag_mod = @import("diagnostics.zig");
const loader = @import("../grammar/loader.zig");

const Diagnostic = loader.Diagnostic;
const fatalError = diag_mod.fatalError;
const grammarErrorDetail = diag_mod.grammarErrorDetail;
const grammarErrorMessage = diag_mod.grammarErrorMessage;
const selectorErrorMessage = diag_mod.selectorErrorMessage;

test "grammarErrorDetail: one message per expected type" {
    var buf: [256]u8 = undefined;
    var d: Diagnostic = .{};
    d.set("k", .string, 0, 0);
    try std.testing.expectEqualStrings("invalid value for 'k': expected a string", grammarErrorDetail(error.WrongValueType, &d, &buf));
    d.set("k", .string_array, 0, 0);
    try std.testing.expectEqualStrings("invalid value for 'k': expected an array of strings", grammarErrorDetail(error.WrongValueType, &d, &buf));
    d.set("k", .integer, 0, 255);
    try std.testing.expectEqualStrings("invalid value for 'k': expected an integer from 0 to 255", grammarErrorDetail(error.WrongValueType, &d, &buf));
    d.set("k", .number, 0, 0);
    try std.testing.expectEqualStrings("invalid value for 'k': expected a number", grammarErrorDetail(error.WrongValueType, &d, &buf));
    d.set("k", .boolean, 0, 0);
    try std.testing.expectEqualStrings("invalid value for 'k': expected a boolean", grammarErrorDetail(error.WrongValueType, &d, &buf));
    d.set("k", .table, 0, 0);
    try std.testing.expectEqualStrings("invalid value for 'k': expected a table", grammarErrorDetail(error.WrongValueType, &d, &buf));
    d.set("k", .table_array, 0, 0);
    try std.testing.expectEqualStrings("invalid value for 'k': expected an array of tables", grammarErrorDetail(error.WrongValueType, &d, &buf));
    d.set("k", .array, 0, 0);
    try std.testing.expectEqualStrings("invalid value for 'k': expected an array", grammarErrorDetail(error.WrongValueType, &d, &buf));
}

test "grammarErrorDetail: small buffer falls back, other errors unchanged" {
    var small: [4]u8 = undefined;
    var d: Diagnostic = .{};
    d.set("patterns[].type", .string, 0, 0);
    try std.testing.expectEqualStrings("invalid value type", grammarErrorDetail(error.WrongValueType, &d, &small));
    try std.testing.expectEqualStrings(grammarErrorMessage(error.InvalidConstraintDepth), grammarErrorDetail(error.InvalidConstraintDepth, &d, &small));
}

test "selectorErrorMessage: nine-operator and generic numeric text" {
    try std.testing.expectEqualStrings(
        "invalid operator, expected '=', '!=', '>', '>=', '<', '<=', '~=', '^=', or '$='",
        selectorErrorMessage(error.InvalidOperator),
    );
    try std.testing.expectEqualStrings("invalid numeric value", selectorErrorMessage(error.InvalidNumericValue));
}
