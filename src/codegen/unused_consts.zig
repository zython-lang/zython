//! Constantes de módulo que nadie usa.
//!
//! Un módulo de declaraciones generado por `zy bindgen` (el de OpenGL tiene
//! más de cinco mil `GL_ALGO = 0x1234`) se importa para usar unas pocas. Cada
//! constante es una variable del módulo: emitirlas todas costaba tiempo de
//! compilación y, pasado cierto número, agotaba la cuota de evaluación de
//! Zig. Una asignación de nivel de módulo cuyo valor es un literal no tiene
//! efectos: si ningún código lee ni escribe ese nombre, no se emite. El
//! resultado del programa es el mismo.

const std = @import("std");
const ast = @import("../ast.zig");
const Node = ast.Node;

pub const Used = std.StringHashMapUnmanaged(void);

const Walk = struct {
    a: std.mem.Allocator,
    used: *Used,
};

/// Todos los nombres que el programa lee o escribe, salvo los destinos de
/// las asignaciones de nivel de módulo (que son las candidatas).
pub fn collect(a: std.mem.Allocator, program: *Node) Used {
    var used: Used = .empty;
    var w = Walk{ .a = a, .used = &used };
    for (program.data.program.body) |st| {
        if (st.kind == .assign and st.data.assign.target_node == null) {
            // El valor sí cuenta (`B = A` lee `A`); el destino, no.
            visit(&w, st.data.assign.value);
            for (st.data.assign.extra_targets) |t| visit(&w, t);
            continue;
        }
        visit(&w, st);
    }
    return used;
}

fn add(w: *Walk, name: []const u8) void {
    w.used.put(w.a, name, {}) catch {};
}

fn visit(w: *Walk, n: *Node) void {
    switch (n.kind) {
        .identifier => add(w, n.data.identifier.name),
        .assign => add(w, n.data.assign.target),
        .aug_assign => add(w, n.data.aug_assign.target),
        .global_stmt => for (n.data.global_stmt.names) |x| add(w, x),
        .nonlocal_stmt => for (n.data.nonlocal_stmt.names) |x| add(w, x),
        .tuple_unpack => for (n.data.tuple_unpack.targets) |x| add(w, x),
        .for_stmt => add(w, n.data.for_stmt.var_name),
        else => {},
    }
    ast.forEachChild(n, w, visit);
}

/// Los nombres que aparecen en los valores por defecto de las funciones y
/// métodos del módulo (`def f(x, kind=U16)`), de una vez.
pub fn collectDefaults(a: std.mem.Allocator, program: *Node) Used {
    var used: Used = .empty;
    var w = Walk{ .a = a, .used = &used };
    for (program.data.program.body) |s| {
        const fns: []*Node = switch (s.kind) {
            .function_def => @as([*]*Node, @ptrCast(@constCast(&s)))[0..1],
            .class_def => s.data.class_def.methods,
            else => continue,
        };
        for (fns) |f| {
            if (f.kind != .function_def) continue;
            for (f.data.function_def.params) |p| {
                if (p.default) |d| visit(&w, d);
            }
        }
    }
    return used;
}

/// ¿Se puede omitir esta sentencia de nivel de módulo?
pub fn droppable(st: *Node, used: *const Used) bool {
    if (st.kind != .assign) return false;
    const a = st.data.assign;
    if (a.target_node != null or a.extra_targets.len > 0) return false;
    if (a.target.len == 0 or used.contains(a.target)) return false;
    return isLiteral(a.value);
}

fn isLiteral(v: *Node) bool {
    return switch (v.kind) {
        .int_literal, .float_literal, .string_literal, .bool_literal, .none_literal => true,
        .unary_op => (v.data.unary_op.op == .neg) and
            (v.data.unary_op.operand.kind == .int_literal or v.data.unary_op.operand.kind == .float_literal),
        else => false,
    };
}
