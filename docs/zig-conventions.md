# Zig Coding Conventions for LASP
## Memory Management
- Use `std.heap.ArenaAllocator` as the primary allocation strategy for parsing workloads
- Arena init: `std.heap.ArenaAllocator.init(std.heap.page_allocator)`, no wrapper struct needed in 0.16
- Always `defer arena.deinit()` immediately after creation
- Prefer slice indices (`start: usize, end: usize`) over string copies for token representation
- Avoid heap allocations in hot paths (tokenizer loop, automaton stepping)

## Data Structures
- Use `union(enum)` for tagged unions
- Use `?T` (optionals) for nullable fields
- Prefer fixed-size arrays or slices over dynamic ArrayLists in performance-critical structures
- Use `[]const u8` for string references; never allocate strings in token/event structs

## Error Handling
- Use Zig error unions (`!T`) for all fallible operations
- Define domain-specific error sets per module (e.g., `TokenizerError`, `GrammarError`)
- Propagate errors with `try`; avoid silent swallowing
- Use `@panic` only for truly unrecoverable states, never in library code

## Naming
- Types: PascalCase (`TokenKind`, `ParseEvent`)
- Functions: camelCase (`addPattern`, `findOrCreateTransition`)
- Constants: snake_case (`max_token_length`)
- File names: snake_case matching module name (`tokenizer.zig`, `compiler.zig`)

## Module Organization
- One primary public type or concept per file
- Keep `pub` surface minimal; only expose what other modules need
- Use `@import` with relative paths within the same package
- Tests go in sibling `*_test.zig` files (see `testing.md`)

## Performance Rules
- The parser engine loop steps each token at most `L + 2` times (`L` the longest pattern sequence): no backtracking in the automaton, and a failed attempt rewinds at most to the token after its start
- Automaton transitions: linear scan is acceptable for small transition counts; consider a hash map only if profiling shows a bottleneck
- Tokenizer scans bytes in a single pass and steps by code point where text matters (`src/utf8.zig`)
- Each `Scan_Index` (balanced, terminator, comment run) is built in one pass per distinct spec and answers lookups in O(1)

## Comptime Usage
- Use `comptime` for compile-time-known dispatch tables (e.g., TokenKind switch arms, static keyword sets)
- Do NOT use `comptime` for grammar data; grammars are loaded at runtime from external files
- Comptime string operations are fine for build-time configuration, not for parsing logic

## Formatting and lint
- Run `zig fmt <file>` (or `zig fmt src/`) after writing or modifying `.zig` files; the canonical style is whatever `zig fmt` produces
- `zig build lint -Dlint=true` runs zlinter over `src/`; the rule set and the reason for the flag are in `AGENTS.md`
- Before finishing a change, run the gates and read the reports listed in `AGENTS.md` "Code-quality checks" (`tools/*.sh`); in a spec, the gate task lists them

## Build
- Zig version is 0.16.0. Commands and dependency pins are in `AGENTS.md` and `build.zig.zon`
- `flake.nix` pins the toolchain with `pkgs.zig_0_16` (nixos-unstable's default `zig` is 0.17); the 0.17 migration is tracked in `backlog.md`
- Keep `flake.nix` and `build.zig` in sync when changing build configuration

## Zig 0.16 API Patterns
- Main: `pub fn main(init: std.process.Init) !void` receives `init.io` for I/O
- File I/O: `std.Io.Dir.cwd().openFile(io, path, .{})`, `file.reader(io, &buffer)`
- Stdout: `std.Io.File.stdout().writerStreaming(io, &buffer)` (through `output.stdoutWriter`); the positional `writer` starts at offset 0 and overwrites a redirected file
- Arena: `std.heap.ArenaAllocator.init(std.heap.page_allocator)` (no wrapping needed)
- Args: `std.process.Args.Iterator.initAllocator(init.minimal.args, allocator)`
- Fatal: `std.process.fatal("{s}", .{msg})` (noreturn, no need for explicit exit)
- Child processes: `std.process.run(allocator, io, .{ .argv = ... })` or `std.process.spawn(io, .{ ... })`
- Tests: `std.testing.io` provides an `Io` instance for test code
