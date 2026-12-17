//! Module header.
//! Second header line.

/// Adds two numbers.
/// Uses the allocator "a".
pub fn add(a: i32, b: i32) i32 {
    return a + b;
}

/// Lost above a blank line.

pub fn blank() void {}

/// Broken by a plain comment.
// plain
pub fn plain() void {}

/// Broken by a four-slash line.
//// four
pub fn four() void {}

//! Module text is another kind.
pub fn module() void {}

const x = 1; /// trailing
pub fn trailing() void {}

/// Documented helper,
/// joined with a space.
fn helper() void {}

// TODO: tidy up
fn later() void {}

/// A_documented_struct.
const Point = struct {};

pub fn undocumented() void {}

/// A partial declaration.
pub fn
