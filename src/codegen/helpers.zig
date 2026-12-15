//! Operator helpers for the generator: dunder names of operators and their Zig spelling.

const ast = @import("../ast.zig");

/// The Python numeric dunder method name for a binary arithmetic operator,
/// or null if the operator has no instance-overloadable arithmetic dunder.
pub fn binDunder(op: ast.BinOp) ?[]const u8 {
    return switch (op) {
        .add => "__add__",
        .sub => "__sub__",
        .mul => "__mul__",
        .div => "__truediv__",
        .floordiv => "__floordiv__",
        .mod => "__mod__",
        .pow => "__pow__",
        .bit_and => "__and__",
        .bit_or => "__or__",
        .bit_xor => "__xor__",
        .bit_lshift => "__lshift__",
        .bit_rshift => "__rshift__",
        .matmul => "__matmul__",
        else => null,
    };
}

/// The reflected Python numeric dunder (e.g. `__radd__`) for a binary
/// arithmetic operator, used when the right operand is the instance.
pub fn binReflectedDunder(op: ast.BinOp) ?[]const u8 {
    return switch (op) {
        .add => "__radd__",
        .sub => "__rsub__",
        .mul => "__rmul__",
        .div => "__rtruediv__",
        .floordiv => "__rfloordiv__",
        .mod => "__rmod__",
        .pow => "__rpow__",
        .bit_and => "__rand__",
        .bit_or => "__ror__",
        .bit_xor => "__rxor__",
        .bit_lshift => "__rlshift__",
        .bit_rshift => "__rrshift__",
        .matmul => "__rmatmul__",
        else => null,
    };
}

/// The Python comparison dunder method name for a comparison operator.
pub fn cmpDunder(op: ast.BinOp) ?[]const u8 {
    return switch (op) {
        .eq => "__eq__",
        .neq => "__ne__",
        .lt => "__lt__",
        .gt => "__gt__",
        .le => "__le__",
        .ge => "__ge__",
        else => null,
    };
}

pub fn zigBinOp(op: ast.BinOp) []const u8 {
    return switch (op) {
        .add => "+",
        .sub => "-",
        .mul => "*",
        .div => "/", // handled specially in emitBinary
        .floordiv => "/", // handled specially
        .pow => "*", // handled specially
        .mod => "%", // handled specially
        .eq => "==",
        .neq => "!=",
        .lt => "<",
        .gt => ">",
        .le => "<=",
        .ge => ">=",
        .is => "==",
        .is_not => "!=",
        .in => "==", // handled specially
        .not_in => "!=", // handled specially
        .logic_and => "and",
        .logic_or => "or",
        .bit_and => "&",
        .bit_or => "|",
        .bit_xor => "^",
        .bit_lshift => "<<",
        .bit_rshift => ">>",
        .matmul => "@", // handled specially (arrays / __matmul__)
    };
}
