//! ¿Puede un hilo correr sin el GIL?
//!
//! `threading.Thread(target=f, ...)` corre con el GIL, como en Python: un solo
//! hilo ejecuta código Zython a la vez, y así un programa que comparte una
//! lista entre hilos (`resultados.append(x)` desde varios) es correcto. Pero
//! una función que solo **calcula** —números, índices sobre listas y arrays
//! que ya existen— no necesita esa exclusión: no crea objetos, no toca la
//! estructura de ningún contenedor y no hace E/S. Un hilo con una función así
//! corre sin el GIL, en paralelo de verdad con los demás (el trabajo de un
//! motor de juegos repartido entre núcleos), y el resultado es el mismo que
//! con el GIL salvo en los datos que el propio programa comparte sin
//! sincronizar, igual que en C o en el Python sin GIL.
//!
//! Se decide al compilar, sobre el cuerpo tipado de la especialización. Lo
//! permitido es deliberadamente poco:
//!   - asignaciones a locales de valores escalares (int, float, bool) o de
//!     referencias ya existentes, y `+=` y demás sobre escalares;
//!   - `xs[i]` y `xs[i] = v` sobre listas y arrays de escalares (sin cambiar
//!     su tamaño), `obj.campo` y `obj.campo = v` con campos escalares;
//!   - aritmética, comparaciones, `if`/`while`/`for` sobre `range` o sobre
//!     una lista o un array de escalares, `return`;
//!   - llamadas a funciones del programa que cumplan lo mismo, a las
//!     funciones escalares de `math` y a `abs`, `min`, `max`, `int`,
//!     `float`, `bool`, `len`.
//! Todo lo demás (crear listas o textos, métodos, `print`, excepciones,
//! `global`...) deja el hilo con el GIL. Un entero que desborda a entero
//! grande sí reserva: esa reserva toma el GIL (runtime_gc.zig).

const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const mono = @import("../mono.zig");
const arrmod = @import("../stdlib/arrays.zig");
const codegen = @import("mod.zig");
const Codegen = codegen.Codegen;
const Node = ast.Node;
const Type = types.Type;

const Ctx = struct {
    cg: *Codegen,
    /// Funciones en análisis (recursión: se suponen buenas mientras tanto).
    visiting: std.StringHashMapUnmanaged(void) = .empty,
    /// Nombres asignados en el cuerpo: los locales.
    locals: std.StringHashMapUnmanaged(void) = .empty,
};

/// ¿La función `name` (el nombre de su especialización, o el base) puede
/// correr sin el GIL?
pub fn targetIsNogil(cg: *Codegen, name: []const u8) bool {
    var c = Ctx{ .cg = cg };
    return fnSafe(&c, name);
}

fn fnSafe(c: *Ctx, name: []const u8) bool {
    if (c.visiting.contains(name)) return true;
    // Los tipos de los nodos del cuerpo son los de una especialización: con
    // varias de la misma función no se sabe de cuál, y se descarta.
    var match: ?mono.Instance = null;
    var base: ?[]const u8 = null;
    for (c.cg.m.instances.items) |inst| {
        if (!std.mem.eql(u8, inst.mangled_name, name) and !std.mem.eql(u8, inst.base_name, name)) continue;
        if (match != null) return false;
        match = inst;
        base = inst.base_name;
    }
    const inst = match orelse return false;
    for (c.cg.m.instances.items) |other| {
        if (std.mem.eql(u8, other.base_name, base.?) and !std.mem.eql(u8, other.mangled_name, inst.mangled_name)) {
            if (@import("../mono/instances.zig").trace_dyn) std.debug.print("zy: not nogil: {s} has several specializations\n", .{base.?});
            return false;
        }
    }
    return instSafe(c, inst);
}

fn instSafe(c: *Ctx, inst: mono.Instance) bool {
    c.visiting.put(c.cg.arena, inst.mangled_name, {}) catch return false;
    c.visiting.put(c.cg.arena, inst.base_name, {}) catch return false;
    // Los locales de esta función (el análisis de cada una empieza de cero).
    const saved = c.locals;
    c.locals = .empty;
    defer c.locals = saved;
    for (inst.params) |p| c.locals.put(c.cg.arena, p.name, {}) catch return false;
    // Un valor devuelto que no es escalar tendría que haberse creado aquí o
    // venir de fuera; basta con que el cuerpo no cree nada. El cuerpo es el
    // que emite el generador.
    if (inst.body.len == 0) return false;
    return blockSafe(c, inst.body);
}

fn blockSafe(c: *Ctx, body: []*Node) bool {
    for (body) |s| if (!stmtSafe(c, s)) {
        // `ZY_TRACE_DYN=1`: what keeps a function under the GIL.
        if (@import("../mono/instances.zig").trace_dyn) std.debug.print("zy: not nogil: {s} at line {d}\n", .{ @tagName(s.kind), s.line });
        return false;
    };
    return true;
}

fn isScalar(t: ?*Type) bool {
    const x = t orelse return false;
    return switch (x.kind) {
        .int, .float, .bool, .none => true,
        // A `Ptr[T]` is an address: a value like a number.
        .instance => isPtr(x),
        else => false,
    };
}

/// `Ptr[T]` (zython.lowlevel): memory the program manages, read and written
/// in place.
fn isPtr(t: *Type) bool {
    return t.kind == .instance and t.elem != null and std.mem.eql(u8, t.class_name, "__ZyPtr");
}

/// Una lista (o un array de `math`) cuyos elementos son escalares; o un
/// `Ptr[T]`, cuyos elementos lo son.
fn isScalarSeq(t: ?*Type) bool {
    const x = t orelse return false;
    if (x.kind == .list) return isScalar(x.elem);
    if (isPtr(x)) return true;
    return arrmod.ndOf(x) != null;
}

/// The `zython.lowlevel` operations that only compute or take memory from
/// `calloc` or the stack (desugar `lowlevel`).
fn isLowlevelOp(name: []const u8) bool {
    const ops = [_][]const u8{ "__zy_ll_new", "__zy_ll_at", "__zy_ll_stack", "__zy_ll_static", "__zy_ll_sizeof", "__zy_ll_offsetof", "__zy_ll_wrap" };
    for (ops) |o| if (std.mem.eql(u8, name, o)) return true;
    return false;
}

fn stmtSafe(c: *Ctx, n: *Node) bool {
    const cg = c.cg;
    switch (n.kind) {
        .pass_stmt, .break_stmt, .continue_stmt => return true,
        .expr_stmt => {
            const e = n.data.expr_stmt.expr;
            // El docstring.
            if (e.kind == .string_literal) return true;
            return e.kind == .call and exprSafe(c, e);
        },
        .return_stmt => {
            const v = n.data.return_stmt.value orelse return true;
            return exprSafe(c, v);
        },
        .assign => {
            const a = n.data.assign;
            if (a.extra_targets.len > 0) return false;
            if (!exprSafe(c, a.value)) return false;
            if (a.target_node) |tn| return storeSafe(c, tn, a.value);
            c.locals.put(cg.arena, a.target, {}) catch return false;
            return true;
        },
        .aug_assign => {
            const a = n.data.aug_assign;
            if (!exprSafe(c, a.value) or !isScalar(cg.typeOf(a.value))) return false;
            if (a.target_node) |tn| return storeSafe(c, tn, a.value);
            // `x += 1` sobre un global no es un local: sin `global` no se
            // puede escribir, así que es un local.
            return true;
        },
        .if_stmt => {
            const s = n.data.if_stmt;
            if (!exprSafe(c, s.cond) or !blockSafe(c, s.then_body)) return false;
            if (s.else_body) |eb| return blockSafe(c, eb);
            return true;
        },
        .while_stmt => {
            const s = n.data.while_stmt;
            if (!exprSafe(c, s.cond) or !blockSafe(c, s.body)) return false;
            if (s.orelse_body) |eb| return blockSafe(c, eb);
            return true;
        },
        .for_stmt => {
            const s = n.data.for_stmt;
            const it = s.iter;
            const range_iter = it.kind == .call and it.data.call.callee.kind == .identifier and
                std.mem.eql(u8, it.data.call.callee.data.identifier.name, "range");
            if (range_iter) {
                for (it.data.call.args) |x| if (!exprSafe(c, x)) return false;
            } else {
                // Recorrer una lista o un array que ya existe (no se crea nada).
                if (!(it.kind == .identifier or it.kind == .member)) return false;
                if (!isScalarSeq(cg.typeOf(it)) or !exprSafe(c, it)) return false;
                // Un array de más de una dimensión da filas (vistas nuevas).
                if (arrmod.ndOf(cg.typeOf(it).?)) |nd| if (nd.ndim != 1) return false;
            }
            c.locals.put(cg.arena, s.var_name, {}) catch return false;
            if (!blockSafe(c, s.body)) return false;
            if (s.orelse_body) |eb| return blockSafe(c, eb);
            return true;
        },
        // `with critical():` in a parallel loop (the program's lock,
        // desugar `parLoops`): a real mutex, one thread at a time.
        .with_stmt => {
            const w = n.data.with_stmt;
            for (w.items) |it| {
                if (it.var_name != null or it.expr.kind != .identifier) return false;
                if (!std.mem.eql(u8, it.expr.data.identifier.name, "__zy_par_crit")) return false;
            }
            return blockSafe(c, w.body);
        },
        .tuple_unpack => {
            const u = n.data.tuple_unpack;
            if (u.star_index != null) return false;
            // Solo `a, b = x, y` (una tupla literal: vive en la pila).
            if (u.value.kind != .tuple) return false;
            for (u.value.data.tuple.elements) |e| if (!exprSafe(c, e) or !isScalar(cg.typeOf(e))) return false;
            for (u.targets) |t| c.locals.put(cg.arena, t, {}) catch return false;
            return true;
        },
        else => return false,
    }
}

/// `xs[i] = v` / `obj.campo = v`: escribir un escalar donde ya hay sitio.
fn storeSafe(c: *Ctx, tn: *Node, value: *Node) bool {
    const cg = c.cg;
    if (!isScalar(cg.typeOf(value))) return false;
    switch (tn.kind) {
        .index => {
            const ix = tn.data.index;
            if (!isScalarSeq(cg.typeOf(ix.target))) return false;
            if (arrmod.ndOf(cg.typeOf(ix.target).?)) |nd| if (nd.ndim != 1) return false;
            return exprSafe(c, ix.target) and exprSafe(c, ix.index) and isIntType(cg.typeOf(ix.index));
        },
        .member => return fieldSafe(c, tn),
        else => return false,
    }
}

fn isIntType(t: ?*Type) bool {
    const x = t orelse return false;
    return x.kind == .int or x.kind == .bool;
}

/// `obj.campo`, con `campo` un campo escalar de verdad (no una propiedad,
/// que sería una llamada escondida).
fn fieldSafe(c: *Ctx, m: *Node) bool {
    const cg = c.cg;
    const mm = m.data.member;
    if (!isScalar(cg.typeOf(m))) return false;
    const ot = cg.typeOf(mm.target) orelse return false;
    if (ot.kind != .instance) return false;
    const fields = cg.m.class_fields.get(ot.class_name) orelse return false;
    if (!fields.contains(mm.name)) return false;
    return exprSafe(c, mm.target);
}

const scalar_builtins = [_][]const u8{ "abs", "min", "max", "int", "float", "bool", "len", "round" };

fn exprSafe(c: *Ctx, n: *Node) bool {
    const cg = c.cg;
    switch (n.kind) {
        .int_literal, .float_literal, .bool_literal, .none_literal => return true,
        .identifier => return true,
        .binary_op => {
            const b = n.data.binary_op;
            if (b.op == .matmul or b.op == .in or b.op == .not_in) return false;
            if (!isScalar(cg.typeOf(b.left)) or !isScalar(cg.typeOf(b.right))) return false;
            return exprSafe(c, b.left) and exprSafe(c, b.right);
        },
        .unary_op => {
            const u = n.data.unary_op;
            return isScalar(cg.typeOf(u.operand)) and exprSafe(c, u.operand);
        },
        .chained_cmp => {
            for (n.data.chained_cmp.operands) |o| if (!isScalar(cg.typeOf(o)) or !exprSafe(c, o)) return false;
            return true;
        },
        .if_expr => {
            const e = n.data.if_expr;
            return exprSafe(c, e.cond) and exprSafe(c, e.then_val) and exprSafe(c, e.else_val);
        },
        .index => {
            const ix = n.data.index;
            if (!isScalarSeq(cg.typeOf(ix.target)) or !isScalar(cg.typeOf(n))) return false;
            return isIntType(cg.typeOf(ix.index)) and exprSafe(c, ix.target) and exprSafe(c, ix.index);
        },
        .member => return fieldSafe(c, n),
        // A tuple of numbers (a parallel loop's tranche returns its
        // reductions so): a value, nothing allocated.
        .tuple => {
            const t = cg.typeOf(n) orelse return false;
            if (t.kind != .tuple) return false;
            for (n.data.tuple.elements) |e| if (!isScalar(cg.typeOf(e)) or !exprSafe(c, e)) return false;
            return true;
        },
        .call => {
            const call = n.data.call;
            // `Ptr[T].stack(n, zero=False)`.
            if (call.callee.kind == .identifier and std.mem.eql(u8, call.callee.data.identifier.name, "__zy_ll_stack") and call.star_args == null and call.star_kwargs == null) {
                for (call.kwargs) |kw| if (kw.value.kind != .bool_literal) return false;
            } else if (call.kwargs.len > 0 or call.star_args != null or call.star_kwargs != null) return false;
            // `Ptr[T](p)` (the address seen as `T`; with a size, memory from
            // `calloc`, which any thread may call), `Ptr[T].stack(n)`,
            // `.at(addr)`, `sizeof(T)`... (desugar `lowlevel`: the type goes
            // first, as its text).
            if (call.callee.kind == .identifier and isLowlevelOp(call.callee.data.identifier.name)) {
                for (call.args, 0..) |a, i| {
                    if (i == 0 and a.kind == .string_literal) continue;
                    if (!exprSafe(c, a) or !isScalar(cg.typeOf(a))) return false;
                }
                return true;
            }
            // `p.address()`, `p.free()` (C's `free`, which any thread may
            // call).
            if (call.callee.kind == .member) {
                const m = call.callee.data.member;
                const t = cg.typeOf(m.target) orelse return false;
                if (!isPtr(t) or call.args.len != 0) return false;
                if (!std.mem.eql(u8, m.name, "address") and !std.mem.eql(u8, m.name, "free")) return false;
                return exprSafe(c, m.target);
            }
            if (call.callee.kind != .identifier) return false;
            // The identity a parallel loop's reduction starts from
            // (`__zy_par_zero(acc, "add")`): the zero of a number's type.
            if (std.mem.eql(u8, call.callee.data.identifier.name, "__zy_par_zero") and call.args.len == 2 and call.args[1].kind == .string_literal)
                return isScalar(cg.typeOf(n)) and exprSafe(c, call.args[0]);
            for (call.args) |a| if (!exprSafe(c, a)) return false;
            const name = call.callee.data.identifier.name;
            for (scalar_builtins) |b| if (std.mem.eql(u8, name, b)) {
                if (std.mem.eql(u8, name, "len")) return call.args.len == 1 and isScalarSeq(cg.typeOf(call.args[0]));
                for (call.args) |a| if (!isScalar(cg.typeOf(a))) return false;
                return isScalar(cg.typeOf(n));
            };
            // Las funciones escalares de `math` (`math.sqrt(x)` con un float).
            if (std.mem.startsWith(u8, name, "__zy_math_")) {
                for (call.args) |a| if (!isScalar(cg.typeOf(a))) return false;
                return isScalar(cg.typeOf(n));
            }
            // Una función del programa: su cuerpo tiene que cumplir lo mismo.
            // Los argumentos que no son escalares son referencias a lo que ya
            // existe (una lista, un array): no se copian.
            return fnSafe(c, name);
        },
        else => return false,
    }
}
