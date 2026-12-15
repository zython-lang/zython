//! El corte de una tupla fija (`t[1:3]`, `t[::-1]`) con límites constantes.
//!
//! Una tupla fija es un struct de Zig: cada posición tiene su tipo, así que el
//! corte se resuelve al compilar, eligiendo las posiciones. Con límites que no
//! son constantes no se puede (el tipo del resultado dependería del valor).
const std = @import("std");
const ast = @import("ast.zig");
const Node = ast.Node;

fn constInt(n: *const Node) ?i64 {
    if (n.kind == .int_literal) return @intCast(n.data.int_literal.value);
    if (n.kind == .unary_op and n.data.unary_op.op == .neg and n.data.unary_op.operand.kind == .int_literal)
        return -@as(i64, @intCast(n.data.unary_op.operand.data.int_literal.value));
    if (n.kind == .none_literal) return null;
    return null;
}

fn isNone(n: ?*Node) bool {
    const x = n orelse return true;
    return x.kind == .none_literal;
}

/// Las posiciones que toma `s` sobre una tupla de `len` elementos, en orden,
/// o null si algún límite no es constante.
pub fn indices(a: std.mem.Allocator, len: usize, s: ast.Slice) !?[]usize {
    const n: i64 = @intCast(len);
    const step: i64 = if (isNone(s.step)) 1 else (constInt(s.step.?) orelse return null);
    if (step == 0) return null;
    var lo: i64 = undefined;
    var hi: i64 = undefined;
    if (isNone(s.lower)) {
        lo = if (step > 0) 0 else n - 1;
    } else {
        lo = constInt(s.lower.?) orelse return null;
        if (lo < 0) lo += n;
        if (step > 0) lo = std.math.clamp(lo, 0, n) else lo = std.math.clamp(lo, -1, n - 1);
    }
    if (isNone(s.upper)) {
        hi = if (step > 0) n else -1;
    } else {
        hi = constInt(s.upper.?) orelse return null;
        if (hi < 0) hi += n;
        if (step > 0) hi = std.math.clamp(hi, 0, n) else hi = std.math.clamp(hi, -1, n - 1);
    }
    var out = std.ArrayList(usize).empty;
    var i = lo;
    while ((step > 0 and i < hi) or (step < 0 and i > hi)) : (i += step) {
        try out.append(a, @intCast(i));
    }
    return try out.toOwnedSlice(a);
}
