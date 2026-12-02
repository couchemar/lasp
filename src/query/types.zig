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
};

pub const AttributeValue = union(enum) {
    string: []const u8, // for eq/neq comparisons
    number: f32, // for gt comparisons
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
