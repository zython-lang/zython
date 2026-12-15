//! Bucles paralelos sobre objetos: `for p in puntos: p.paso(dt)` reparte la
//! lista entre núcleos, sin cambiar el Python (docs/DISENO_HARDWARE.md).
//!
//! Cada vuelta llama a métodos de su propio objeto. Si esos métodos solo leen
//! y escriben campos numéricos de `self` (y locales numéricos), las vueltas
//! son independientes siempre que la lista no repita un objeto, y eso se
//! comprueba al ejecutar (rt_spmd.zig, `__zy_par_distinct`). Lo que tiene que
//! cumplir el método (`methodOk`):
//!   - no lanza (su función no devuelve error: un fallo como dividir por cero
//!     fuera de un `try` termina el programa igual que en serie);
//!   - no reserva memoria ni toca nada compartido: sentencias `=`/`op=` sobre
//!     locales o campos de `self`, `if`, `while`, `for` sobre `range`,
//!     `return`, `pass`, `break`, `continue`; expresiones float/bool con
//!     enteros solo como literales, nombres y comparaciones (la aritmética de
//!     enteros puede crecer a entero grande, que reserva);
//!   - una sola especialización (los tipos de su cuerpo son los suyos).
//! Los argumentos de la llamada son literales o nombres que el bucle no
//! cambia: se evalúan una vez.
//!
//! Se mide la primera tanda en serie y solo se reparte si lo que queda da
//! para amortizar los hilos (el mismo criterio que `__zy_spmd_run`).

const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const codegen = @import("mod.zig");
const desugar = @import("../desugar.zig");
const exceptions = @import("exceptions.zig");
const mono = @import("../mono/mod.zig");
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Node = ast.Node;
const Scope = @import("scope.zig").Scope;

/// Emite el bucle en paralelo si se puede. false: no se emitió nada.
pub fn tryEmit(cg: *Codegen, node: *Node, scope: *Scope) CodegenError!bool {
    if (codegen.spmd_off or codegen.fused or cg.uses_threading) return false;
    if (cg.cur_captures != null or cg.range_writeback != null) return false;
    const f = node.data.for_stmt;
    if (f.orelse_body != null or f.var_name.len == 0 or f.body.len == 0) return false;
    if (f.iter.kind != .identifier) return false;
    const lt = cg.typeOf(f.iter) orelse return false;
    if (lt.kind != .list) return false;
    const et = lt.elem orelse return false;
    if (et.kind != .instance or et.is_class_ref or et.is_polymorphic) return false;
    const cls = et.class_name;

    // Cada sentencia: `v.metodo(args)` con args uniformes.
    const mis = try cg.arena.alloc(mono.MethodInstance, f.body.len);
    for (f.body, 0..) |s, i| {
        if (s.kind != .expr_stmt) return false;
        const e = s.data.expr_stmt.expr;
        if (e.kind != .call) return false;
        const c = e.data.call;
        if (c.kwargs.len != 0 or c.star_args != null or c.star_kwargs != null) return false;
        if (c.callee.kind != .member) return false;
        const tgt = c.callee.data.member.target;
        if (tgt.kind != .identifier or !std.mem.eql(u8, tgt.data.identifier.name, f.var_name)) return false;
        for (c.args) |a| if (!uniformArg(a, f.var_name)) return false;
        mis[i] = onlyInstance(cg, cls, c.callee.data.member.name) orelse return false;
        const mi = mis[i];
        if (mi.is_static or mi.is_class or mi.is_property or mi.is_setter or mi.is_deleter) return false;
        if (mi.params.len != c.args.len + 1) return false;
        if (exceptions.methodRaises(cg, mi.mangled_name)) return false;
        if (!methodOk(cg, mi)) return false;
    }
    // La variable del bucle no se lee después (quedaría con el último).
    const outer: []*Node = @constCast(cg.spmd_fn_body orelse (cg.top_body orelse return false));
    if (desugar.usedOutside(outer, node, f.var_name)) return false;

    const id = cg.tmp_counter;
    cg.tmp_counter += 1;
    const elem_ty = try cg.paramTypeName(et);
    try cg.writeIndent();
    try cg.ws("{\n");
    cg.indent += 1;
    try cg.writeIndent();
    try cg.w("const __po_l{d} = @constCast(&(", .{id});
    try cg.emitExpr(f.iter, scope);
    try cg.ws(")).slice();\n");
    // Los argumentos, en un struct: se evalúan una vez.
    try cg.writeIndent();
    try cg.w("const __Po{d} = struct {{", .{id});
    for (f.body, 0..) |s, i| {
        const c = s.data.expr_stmt.expr.data.call;
        for (c.args, 0..) |_, j| {
            try cg.w(" a{d}_{d}: {s},", .{ i, j, try cg.paramTypeName(mis[i].params[j + 1].ty) });
        }
    }
    try cg.ws("\n");
    cg.indent += 1;
    try cg.writeIndent();
    try cg.w("fn f(p: {s}, c: *const @This()) void {{\n", .{elem_ty});
    cg.indent += 1;
    var nargs: usize = 0;
    for (f.body) |s| nargs += s.data.expr_stmt.expr.data.call.args.len;
    if (nargs == 0) {
        try cg.writeIndent();
        try cg.ws("_ = c;\n");
    }
    for (f.body, 0..) |s, i| {
        const c = s.data.expr_stmt.expr.data.call;
        try cg.writeIndent();
        try cg.w("_ = {s}(p", .{mis[i].mangled_name});
        for (c.args, 0..) |_, j| try cg.w(", c.a{d}_{d}", .{ i, j });
        try cg.ws(");\n");
    }
    cg.indent -= 1;
    try cg.writeIndent();
    try cg.ws("}\n");
    cg.indent -= 1;
    try cg.writeIndent();
    try cg.ws("};\n");
    try cg.writeIndent();
    try cg.w("const __po_c{d}: __Po{d} = .{{", .{ id, id });
    for (f.body, 0..) |s, i| {
        const c = s.data.expr_stmt.expr.data.call;
        for (c.args, 0..) |a, j| {
            try cg.w(" .a{d}_{d} = ", .{ i, j });
            try cg.emitExpr(a, scope);
            try cg.ws(",");
        }
    }
    try cg.ws(" };\n");
    try cg.writeIndent();
    try cg.w("__zy_par_each({s}, __po_l{d}, __Po{d}, &__po_c{d}, __Po{d}.f);\n", .{ elem_ty, id, id, id, id });
    cg.indent -= 1;
    try cg.writeIndent();
    try cg.ws("}\n");
    return true;
}

/// Un literal, o un nombre que no es la variable del bucle (el cuerpo solo
/// llama a métodos del objeto: no reasigna nombres).
fn uniformArg(a: *Node, var_name: []const u8) bool {
    return switch (a.kind) {
        .int_literal, .float_literal, .bool_literal => true,
        .identifier => !std.mem.eql(u8, a.data.identifier.name, var_name),
        .unary_op => a.data.unary_op.op == .neg and (a.data.unary_op.operand.kind == .int_literal or a.data.unary_op.operand.kind == .float_literal),
        else => false,
    };
}

/// La especialización del método, si hay una sola con ese cuerpo.
fn onlyInstance(cg: *Codegen, cls: []const u8, name: []const u8) ?mono.MethodInstance {
    var found: ?mono.MethodInstance = null;
    for (cg.m.methods.items) |mi| {
        if (!std.mem.eql(u8, mi.method_name, name)) continue;
        if (std.mem.eql(u8, mi.class_name, cls)) {
            if (found != null) return null;
            found = mi;
        }
    }
    const fm = found orelse return null;
    // Otra clase que hereda el mismo cuerpo: sus nodos tendrían otros tipos.
    for (cg.m.methods.items) |mi| {
        if (std.mem.eql(u8, mi.method_name, name) and std.mem.eql(u8, mi.def_class, fm.def_class) and
            !std.mem.eql(u8, mi.class_name, cls)) return null;
    }
    return fm;
}

const Ctx = struct {
    cg: *Codegen,
    self_name: []const u8,
    /// Variables de `for ... in range(...)` del método: enteros sin aritmética.
    range_vars: [8][]const u8 = undefined,
    n_range: usize = 0,
};

fn methodOk(cg: *Codegen, mi: mono.MethodInstance) bool {
    for (mi.params[1..]) |p| if (!scalarKind(p.ty)) return false;
    var ctx: Ctx = .{ .cg = cg, .self_name = mi.params[0].name };
    return blockOk(&ctx, mi.body);
}

fn scalarKind(t: *types.Type) bool {
    return t.kind == .float or t.kind == .bool or t.kind == .int;
}

fn blockOk(c: *Ctx, body: []const *Node) bool {
    for (body) |s| if (!stmtOk(c, s)) return false;
    return true;
}

fn stmtOk(c: *Ctx, s: *Node) bool {
    switch (s.kind) {
        .pass_stmt, .break_stmt, .continue_stmt => return true,
        .expr_stmt => return s.data.expr_stmt.expr.kind == .string_literal, // docstring
        .return_stmt => return if (s.data.return_stmt.value) |v| exprOk(c, v) else true,
        .assign => {
            const a = s.data.assign;
            if (a.extra_targets.len != 0) return false;
            if (a.target_node) |t| {
                if (!selfField(c, t)) return false;
            } else if (std.mem.eql(u8, a.target, c.self_name)) return false;
            return exprOk(c, a.value) and valueKind(c, a.value);
        },
        .aug_assign => {
            const a = s.data.aug_assign;
            if (a.target_node) |t| {
                if (!selfField(c, t)) return false;
                const ft = c.cg.typeOf(t) orelse return false;
                if (ft.kind != .float) return false;
            } else {
                if (std.mem.eql(u8, a.target, c.self_name)) return false;
            }
            // `x op= e` es `x = x op e`: la operación en float.
            return exprOk(c, a.value) and valueKind(c, a.value) and floatAug(c, s);
        },
        .if_stmt => {
            const i = s.data.if_stmt;
            if (!exprOk(c, i.cond)) return false;
            if (!blockOk(c, i.then_body)) return false;
            if (i.else_body) |eb| if (!blockOk(c, eb)) return false;
            return true;
        },
        .while_stmt => {
            const w = s.data.while_stmt;
            if (w.orelse_body != null) return false;
            return exprOk(c, w.cond) and blockOk(c, w.body);
        },
        .for_stmt => {
            const f = s.data.for_stmt;
            if (f.orelse_body != null or f.iter.kind != .call) return false;
            const r = f.iter.data.call;
            if (r.callee.kind != .identifier or !std.mem.eql(u8, r.callee.data.identifier.name, "range")) return false;
            if (r.args.len == 0 or r.args.len > 3 or r.kwargs.len != 0) return false;
            for (r.args) |a| if (!intLeaf(c, a)) return false;
            if (c.n_range >= c.range_vars.len) return false;
            c.range_vars[c.n_range] = f.var_name;
            c.n_range += 1;
            defer c.n_range -= 1;
            return blockOk(c, f.body);
        },
        else => return false,
    }
}

/// Lo que se guarda es float o bool (un entero calculado podría crecer).
fn valueKind(c: *Ctx, v: *Node) bool {
    const t = c.cg.typeOf(v) orelse return false;
    if (t.kind == .float or t.kind == .bool) return true;
    return t.kind == .int and intLeaf(c, v);
}

/// `x op= e` con `x` float.
fn floatAug(c: *Ctx, s: *Node) bool {
    const a = s.data.aug_assign;
    const t = if (a.target_node) |tn| c.cg.typeOf(tn) else c.cg.typeOf(a.value);
    const tt = t orelse return false;
    if (a.target_node == null) {
        // Un local: su tipo es el de la suma; basta con que el valor sea
        // float (un `int += float` sería un float, que Zython no admite en
        // un local entero).
        return tt.kind == .float;
    }
    return tt.kind == .float;
}

/// `self.campo` con el campo numérico.
fn selfField(c: *Ctx, t: *Node) bool {
    if (t.kind != .member) return false;
    const m = t.data.member;
    if (m.target.kind != .identifier or !std.mem.eql(u8, m.target.data.identifier.name, c.self_name)) return false;
    const ft = c.cg.typeOf(t) orelse return false;
    return ft.kind == .float or ft.kind == .bool;
}

/// Un entero que se lee sin calcular: literal, nombre o campo.
fn intLeaf(c: *Ctx, e: *Node) bool {
    return switch (e.kind) {
        .int_literal => true,
        .identifier => !std.mem.eql(u8, e.data.identifier.name, c.self_name),
        else => false,
    };
}

fn exprOk(c: *Ctx, e: *Node) bool {
    const t = c.cg.typeOf(e);
    switch (e.kind) {
        .int_literal, .float_literal, .bool_literal => return true,
        .identifier => {
            if (std.mem.eql(u8, e.data.identifier.name, c.self_name)) return false;
            const tt = t orelse return false;
            return scalarKind(tt);
        },
        .member => return selfField(c, e),
        .unary_op => {
            const u = e.data.unary_op;
            if (u.op == .bit_not) return false;
            const tt = t orelse return false;
            if (u.op == .neg and tt.kind != .float) return false;
            return exprOk(c, u.operand);
        },
        .binary_op => {
            const b = e.data.binary_op;
            switch (b.op) {
                .add, .sub, .mul, .div, .floordiv, .pow, .mod => {
                    const tt = t orelse return false;
                    if (tt.kind != .float) return false;
                },
                .eq, .neq, .lt, .gt, .le, .ge, .logic_and, .logic_or => {},
                else => return false,
            }
            return exprOk(c, b.left) and exprOk(c, b.right);
        },
        .chained_cmp => {
            for (e.data.chained_cmp.ops) |op| switch (op) {
                .eq, .neq, .lt, .gt, .le, .ge => {},
                else => return false,
            };
            for (e.data.chained_cmp.operands) |o| if (!exprOk(c, o)) return false;
            return true;
        },
        .if_expr => {
            const i = e.data.if_expr;
            return exprOk(c, i.cond) and exprOk(c, i.then_val) and exprOk(c, i.else_val);
        },
        .call => {
            const k = e.data.call;
            if (k.kwargs.len != 0 or k.star_args != null or k.callee.kind != .identifier) return false;
            const tt = t orelse return false;
            if (tt.kind != .float) return false;
            const name = k.callee.data.identifier.name;
            const ok_names = [_][]const u8{
                "float",           "abs",            "min",            "max",
                "__zy_math_sqrt",  "__zy_math_sin",  "__zy_math_cos",  "__zy_math_tan",
                "__zy_math_exp",   "__zy_math_log",  "__zy_math_fabs", "__zy_math_atan",
                "__zy_math_atan2", "__zy_math_hypot", "__zy_math_asin", "__zy_math_acos",
                "__zy_math_sinh",  "__zy_math_cosh", "__zy_math_tanh",
            };
            var ok = false;
            for (ok_names) |n| if (std.mem.eql(u8, n, name)) {
                ok = true;
            };
            if (!ok) return false;
            for (k.args) |a| if (!exprOk(c, a)) return false;
            return true;
        },
        else => return false,
    }
}
