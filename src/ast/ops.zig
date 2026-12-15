//! Binary and unary operators of the AST and their Python spelling.


pub const BinOp = enum {
    add,
    sub,
    mul,
    div, // true division (Python /) -> float
    floordiv, // floor division (Python //)
    pow, // exponentiation (Python **)
    mod,
    eq,
    neq,
    lt,
    gt,
    le,
    ge,
    is, // identity comparison
    is_not,
    in, // membership
    not_in,
    logic_and,
    logic_or,
    bit_and,
    bit_or,
    bit_xor,
    bit_lshift,
    bit_rshift,
    matmul, // `a @ b` (Python 3.5+, PEP 465)
};

pub const UnOp = enum {
    neg,
    not,
    bit_not,
    /// `+x`: a number itself (`+True` is 1), an object's `__pos__`.
    pos,
};

pub fn binOpStr(op: BinOp) []const u8 {
    return switch (op) {
        .add => "+",
        .sub => "-",
        .mul => "*",
        .div => "/",
        .floordiv => "//",
        .pow => "**",
        .mod => "%",
        .eq => "==",
        .neq => "!=",
        .lt => "<",
        .gt => ">",
        .le => "<=",
        .ge => ">=",
        .is => "is",
        .is_not => "is not",
        .in => "in",
        .not_in => "not in",
        .logic_and => "and",
        .logic_or => "or",
        .bit_and => "&",
        .bit_or => "|",
        .bit_xor => "^",
        .bit_lshift => "<<",
        .bit_rshift => ">>",
        .matmul => "@",
    };
}
