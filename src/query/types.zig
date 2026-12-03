//! Shared query types with no dependencies.
//!
//! The selector parser and the formatter both reference these, so they live
//! here to keep the module import graph acyclic.

pub const ComparisonOp = enum {
    eq, // =
    neq, // !=
    gt, // >
    contains, // ~=
    prefix, // ^=
    suffix, // $=
    lt, // <
    lte, // <=
    gte, // >=
};

/// A parsed numeral: the float used by the pre-existing comparison path, plus
/// an exact integer when the numeral had no fraction or exponent.
pub const NumberValue = struct {
    float: f32,
    exact: ?i64 = null,
};

pub const AttributeValue = union(enum) {
    string: []const u8, // for eq/neq comparisons
    number: NumberValue, // for ordering comparisons and numeric eq/neq
};

pub const AttributeCondition = struct {
    field: []const u8,
    op: ComparisonOp,
    value: AttributeValue,
};

pub const TypeSelector = union(enum) {
    wildcard: void, // *
    named: []const u8, // e.g., "function"
};

pub const QueryFilter = struct {
    type_selector: TypeSelector,
    conditions: []const AttributeCondition,
};
