const args_mod = @import("args.zig");
const std = @import("std");

const CliError = args_mod.CliError;
const ErrorDetail = args_mod.ErrorDetail;
const ParsedArgs = args_mod.ParsedArgs;

/// `parseArgsAlloc` over `std.heap.page_allocator` with a throwaway
/// `ErrorDetail`, for tests that only need the parsed result or the error.
/// Receives args[1..] (binary name already stripped).
pub fn parseArgs(args: []const []const u8) CliError!ParsedArgs {
    var detail: ErrorDetail = .{};
    return args_mod.parseArgsAlloc(std.heap.page_allocator, args, &detail);
}
