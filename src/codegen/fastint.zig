// Speculative native-int function cloning.
//
// Python `int` is arbitrary precision, so every function over ints is emitted
// with the tagged `ZyInt` representation. For the common case of a *pure*
// integer function (only int params/locals, arithmetic, comparisons, control
// flow and calls to other such functions — e.g. `fib`, `gcd`, `collatz`) that
// costs ~2x against plain Zig on the hot path.
//
// For every such function we additionally emit a clone that computes in raw
// `i64`. Each arithmetic op records overflow (and any condition Python would
// raise on, like a zero divisor) in the global sticky flag `__zy_ovf`; the
// clone checks the flag at every function entry and loop iteration so a wrapped
// value can never drive more than a bounded amount of work. The original
// function name becomes a wrapper that runs the clone and, if the flag was
// raised, re-runs the call with the exact boxed body (`<name>__zs`). Because the
// clone is pure, re-running is unobservable: results are always identical to
// Python's.
//
// A sticky flag is used instead of an error union: measured on `fib(35)`, the
// error-union variant runs at ~80 ms, the flag variant at ~32 ms (plain i64 is
// ~34 ms), since `try` on every recursive call defeats the optimizer.
const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const mono = @import("../mono.zig");
const cg = @import("mod.zig");
const exceptions = @import("exceptions.zig");

const Node = ast.Node;
const Type = types.Type;
const Codegen = cg.Codegen;
const CodegenError = cg.CodegenError;

fn isInt(t: ?*Type) bool {
    const ty = t orelse return false;
    return ty.kind == .int;
}

/// Las listas locales de enteros de la función que se analiza o se emite: en
/// el clon son `[]i64`. (El compilador es de un solo hilo; se fija al entrar en
/// cada función y se limpia al salir.)
var list_locals: ?*std.StringHashMap(void) = null;

fn isListLocal(name: []const u8) bool {
    const ll = list_locals orelse return false;
    return ll.contains(name);
}

fn isIntList(t: ?*Type) bool {
    const ty = t orelse return false;
    if (ty.kind != .list or ty.fixed_len != null) return false;
    const e = ty.elem orelse return false;
    return e.kind == .int and e.int.boxed;
}

/// `list(range(a[, b]))`, `[e] * n` o `[a, b, c]`: cómo se crea una lista
/// local del clon.
const ListCtor = union(enum) { range: []*Node, rep: struct { v: *Node, n: *Node }, lit: []*Node };

fn listCtor(e: *Node) ?ListCtor {
    switch (e.kind) {
        .call => {
            const c = e.data.call;
            if (c.callee.kind != .identifier or !std.mem.eql(u8, c.callee.data.identifier.name, "list")) return null;
            if (c.args.len != 1 or c.kwargs.len != 0 or !isRangeCall(c.args[0])) return null;
            const ra = c.args[0].data.call.args;
            if (ra.len < 1 or ra.len > 2) return null;
            return .{ .range = ra };
        },
        .binary_op => {
            const b = e.data.binary_op;
            if (b.op != .mul) return null;
            if (b.left.kind == .list and b.left.data.list.elements.len == 1) return .{ .rep = .{ .v = b.left.data.list.elements[0], .n = b.right } };
            if (b.right.kind == .list and b.right.data.list.elements.len == 1) return .{ .rep = .{ .v = b.right.data.list.elements[0], .n = b.left } };
            return null;
        },
        .list => {
            for (e.data.list.elements) |x| if (x.kind == .star_expr) return null;
            return .{ .lit = e.data.list.elements };
        },
        else => return null,
    }
}

fn listCtorOk(self: *Codegen, lc: ListCtor, locals: *std.StringHashMap(void)) bool {
    return switch (lc) {
        .range => |ra| blk: {
            for (ra) |a| if (!intExprOk(self, a, locals)) break :blk false;
            break :blk true;
        },
        .rep => |r| intExprOk(self, r.v, locals) and intExprOk(self, r.n, locals),
        .lit => |xs| blk: {
            for (xs) |x| if (!intExprOk(self, x, locals)) break :blk false;
            break :blk true;
        },
    };
}

/// `xs[i]` sobre una lista local del clon.
fn isListIndex(e: *Node) bool {
    return e.kind == .index and e.data.index.target.kind == .identifier and
        isListLocal(e.data.index.target.data.identifier.name);
}

fn isTupleOfInts(t: *Type) bool {
    if (t.kind != .tuple or t.tuple_elems.len == 0) return false;
    for (t.tuple_elems) |e| if (e.kind != .int or !e.int.boxed) return false;
    return true;
}

/// Suffix of the native clone and of the exact (boxed) body.
pub const fast_suffix = "__zf";
pub const slow_suffix = "__zs";

/// Compute the set of eligible function instances (by mangled name) into `out`.
pub fn computeEligible(self: *Codegen, out: *std.StringHashMap(void)) CodegenError!void {
    // Local (per-body) eligibility first; calls are checked against the
    // candidate set afterwards in a fixed point.
    for (self.m.instances.items) |inst| {
        if (try locallyEligible(self, inst)) try out.put(inst.mangled_name, {});
    }
    var changed = true;
    while (changed) {
        changed = false;
        var drop = std.ArrayList([]const u8).empty;
        var it = out.keyIterator();
        while (it.next()) |k| {
            const inst = findInstance(self, k.*) orelse {
                try drop.append(self.arena, k.*);
                continue;
            };
            if (!blockCallsOk(self, inst.body, out)) try drop.append(self.arena, k.*);
        }
        for (drop.items) |d| {
            _ = out.remove(d);
            changed = true;
        }
    }
}

fn findInstance(self: *Codegen, mangled: []const u8) ?mono.Instance {
    if (self.m.instanceNamed(mangled)) |inst| return inst.*;
    return null;
}

fn locallyEligible(self: *Codegen, inst: mono.Instance) CodegenError!bool {
    if (std.mem.eql(u8, inst.base_name, "main")) return false;
    // Esta optimización es para el entero de Python (`ZyInt`): clona el cuerpo
    // con enteros de máquina y vuelve al lento si desborda. Un entero de ancho
    // fijo ya **es** nativo, así que no hay nada que clonar y el envoltorio
    // sobraría (y además no compilaría: sus parámetros no son `ZyInt`).
    // Un entero, o una tupla de enteros (`return checksum, max_flips`).
    if (!((inst.ret.kind == .int and inst.ret.int.boxed) or isTupleOfInts(inst.ret))) return false;
    if (inst.params.len == 0) return false;
    for (inst.params) |p| if (p.ty.kind != .int or !p.ty.int.boxed) return false;
    if (exceptions.funcRaises(self, inst.mangled_name)) return false;
    // Decorated functions are rebound through their decorator; skip them.
    if (self.m.funcs.get(inst.base_name)) |fd| {
        if (fd.kind == .function_def and fd.data.function_def.decorators.len > 0) return false;
    }
    // Reduction loops (`total += ...`) are better served by the i128
    // register accumulators, whose range an i64 clone would overflow midway.
    var locals = std.StringHashMap(void).init(self.arena);
    for (inst.params) |p| try locals.put(p.name, {});
    var lists = std.StringHashMap(void).init(self.arena);
    list_locals = &lists;
    defer list_locals = null;
    if (!try collectLocals(self, inst.body, &locals)) return false;
    // Con listas locales el clon gana más que los acumuladores (que solo
    // tratan los escalares): si una suma desborda `i64`, repite la exacta.
    if (lists.count() == 0) {
        var accs = std.StringHashMap(void).init(self.arena);
        try self.collectI128Accumulators(inst.body, &accs);
        // Solo cuenta un acumulador de verdad: uno que se reasigna dentro de
        // un bucle (`total += x`). Los enteros locales de un cuerpo sin
        // bucles (`t = a * b`) también salen como "seguros en i128", y
        // descartar la función por ellos la dejaba entera en `ZyInt`.
        if (accs.count() != 0 and accInLoop(inst.body, &accs, false)) return false;
    }
    return blockOk(self, inst.body, &locals, 0);
}

/// ¿Se reasigna alguno de `accs` dentro de un bucle?
fn accInLoop(body: []*Node, accs: *std.StringHashMap(void), in_loop: bool) bool {
    for (body) |s| {
        switch (s.kind) {
            .assign => if (in_loop and s.data.assign.target_node == null and accs.contains(s.data.assign.target)) return true,
            .aug_assign => if (in_loop and s.data.aug_assign.target_node == null and accs.contains(s.data.aug_assign.target)) return true,
            .if_stmt => {
                if (accInLoop(s.data.if_stmt.then_body, accs, in_loop)) return true;
                if (s.data.if_stmt.else_body) |eb| if (accInLoop(eb, accs, in_loop)) return true;
            },
            // Un `while` no tiene un número de vueltas acotado: sus
            // acumuladores no van a i128 (ver `uncheckedAccsT`), y descartar
            // el clon por ellos dejaba `collatz` entero en `ZyInt`.
            .while_stmt => if (accInLoop(s.data.while_stmt.body, accs, in_loop)) return true,
            .for_stmt => if (accInLoop(s.data.for_stmt.body, accs, true)) return true,
            else => {},
        }
    }
    return false;
}

/// Gather every plainly-assigned local (and `for` variable). Returns false when
/// a local is bound to something that is not an int.
fn collectLocals(self: *Codegen, body: []*Node, locals: *std.StringHashMap(void)) CodegenError!bool {
    for (body) |s| {
        switch (s.kind) {
            .assign => {
                const a = s.data.assign;
                if (a.extra_targets.len != 0) return false;
                // `xs[i] = v` sobre una lista local: no declara nada.
                if (a.target_node) |tn| {
                    if (tn.kind != .index) return false;
                    continue;
                }
                // Una lista local de enteros, creada una sola vez.
                if (isIntList(self.typeOf(a.value))) {
                    if (listCtor(a.value) == null) return false;
                    const ll = list_locals orelse return false;
                    if (ll.contains(a.target) or locals.contains(a.target)) return false;
                    try ll.put(a.target, {});
                    continue;
                }
                if (!isInt(self.typeOf(a.value))) return false;
                if (isListLocal(a.target)) return false;
                try locals.put(a.target, {});
            },
            .if_stmt => {
                if (!try collectLocals(self, s.data.if_stmt.then_body, locals)) return false;
                if (s.data.if_stmt.else_body) |eb| if (!try collectLocals(self, eb, locals)) return false;
            },
            .while_stmt => if (!try collectLocals(self, s.data.while_stmt.body, locals)) return false,
            .for_stmt => {
                try locals.put(s.data.for_stmt.var_name, {});
                if (!try collectLocals(self, s.data.for_stmt.body, locals)) return false;
            },
            else => {},
        }
    }
    return true;
}

fn blockOk(self: *Codegen, body: []*Node, locals: *std.StringHashMap(void), loop_depth: usize) bool {
    for (body) |s| if (!stmtOk(self, s, locals, loop_depth)) return false;
    return true;
}

fn stmtOk(self: *Codegen, s: *Node, locals: *std.StringHashMap(void), loop_depth: usize) bool {
    switch (s.kind) {
        .assign => {
            const a = s.data.assign;
            if (a.target_node) |tn| {
                // `xs[i] = v`.
                if (!isListIndex(tn)) return false;
                return intExprOk(self, tn.data.index.index, locals) and intExprOk(self, a.value, locals);
            }
            if (isListLocal(a.target)) {
                const lc = listCtor(a.value) orelse return false;
                return listCtorOk(self, lc, locals);
            }
            return intExprOk(self, a.value, locals);
        },
        .aug_assign => {
            const a = s.data.aug_assign;
            switch (a.op) {
                .add, .sub, .mul, .floordiv, .mod => {},
                else => return false,
            }
            if (a.target_node) |tn| {
                // `xs[i] += v`.
                if (!isListIndex(tn)) return false;
                return intExprOk(self, tn.data.index.index, locals) and intExprOk(self, a.value, locals);
            }
            if (!locals.contains(a.target)) return false;
            switch (a.op) {
                .add, .sub, .mul, .floordiv, .mod => {},
                else => return false,
            }
            return intExprOk(self, a.value, locals);
        },
        .if_stmt => {
            const f = s.data.if_stmt;
            if (!condOk(self, f.cond, locals)) return false;
            if (!blockOk(self, f.then_body, locals, loop_depth)) return false;
            if (f.else_body) |eb| if (!blockOk(self, eb, locals, loop_depth)) return false;
            return true;
        },
        .while_stmt => {
            const wl = s.data.while_stmt;
            if (wl.orelse_body != null) return false;
            if (!condOk(self, wl.cond, locals)) return false;
            return blockOk(self, wl.body, locals, loop_depth + 1);
        },
        .for_stmt => {
            const f = s.data.for_stmt;
            if (f.orelse_body != null) return false;
            if (!isRangeCall(f.iter)) return false;
            const ra = f.iter.data.call.args;
            if (ra.len < 1 or ra.len > 3) return false;
            if (f.iter.data.call.kwargs.len != 0 or f.iter.data.call.star_args != null) return false;
            for (ra) |a| if (!intExprOk(self, a, locals)) return false;
            return blockOk(self, f.body, locals, loop_depth + 1);
        },
        .return_stmt => {
            const v = s.data.return_stmt.value orelse return false;
            // `return a, b`: una tupla de enteros.
            if (v.kind == .tuple) {
                for (v.data.tuple.elements) |x| if (!intExprOk(self, x, locals)) return false;
                return true;
            }
            return intExprOk(self, v, locals);
        },
        .pass_stmt => return true,
        .break_stmt, .continue_stmt => return loop_depth > 0,
        else => return false,
    }
}

fn isRangeCall(e: *Node) bool {
    return e.kind == .call and e.data.call.callee.kind == .identifier and
        std.mem.eql(u8, e.data.call.callee.data.identifier.name, "range");
}

/// An expression producing an int, computable in i64 with overflow tracking.
fn intExprOk(self: *Codegen, e: *Node, locals: *std.StringHashMap(void)) bool {
    switch (e.kind) {
        .int_literal => {
            const v = e.data.int_literal.value;
            return v >= std.math.minInt(i64) and v <= std.math.maxInt(i64);
        },
        .identifier => return locals.contains(e.data.identifier.name) and isInt(self.typeOf(e)),
        // `xs[i]` de una lista local.
        .index => return isListIndex(e) and intExprOk(self, e.data.index.index, locals),
        .binary_op => {
            const b = e.data.binary_op;
            switch (b.op) {
                .add, .sub, .mul, .floordiv, .mod => {},
                else => return false,
            }
            return intExprOk(self, b.left, locals) and intExprOk(self, b.right, locals);
        },
        .unary_op => {
            const u = e.data.unary_op;
            if (u.op != .neg) return false;
            return intExprOk(self, u.operand, locals);
        },
        .if_expr => {
            const ie = e.data.if_expr;
            return condOk(self, ie.cond, locals) and intExprOk(self, ie.then_val, locals) and
                intExprOk(self, ie.else_val, locals);
        },
        .call => {
            const c = e.data.call;
            if (c.callee.kind != .identifier) return false;
            if (c.kwargs.len != 0 or c.star_args != null or c.star_kwargs != null) return false;
            // `len(xs)` de una lista local.
            if (std.mem.eql(u8, c.callee.data.identifier.name, "len")) {
                return c.args.len == 1 and c.args[0].kind == .identifier and isListLocal(c.args[0].data.identifier.name);
            }
            const inst = findInstance(self, c.callee.data.identifier.name) orelse return false;
            // Una función que devuelve una tupla no es un entero.
            if (inst.ret.kind != .int) return false;
            if (c.args.len != inst.params.len) return false;
            for (c.args) |a| if (!intExprOk(self, a, locals)) return false;
            return true;
        },
        else => return false,
    }
}

/// An expression used as a condition (a comparison, boolean combination, or
/// the truthiness of an int).
fn condOk(self: *Codegen, e: *Node, locals: *std.StringHashMap(void)) bool {
    switch (e.kind) {
        .bool_literal => return true,
        .binary_op => {
            const b = e.data.binary_op;
            switch (b.op) {
                .eq, .neq, .lt, .gt, .le, .ge => return intExprOk(self, b.left, locals) and intExprOk(self, b.right, locals),
                .logic_and, .logic_or => return condOk(self, b.left, locals) and condOk(self, b.right, locals),
                else => return intExprOk(self, e, locals),
            }
        },
        .unary_op => {
            const u = e.data.unary_op;
            if (u.op == .not) return condOk(self, u.operand, locals);
            return intExprOk(self, e, locals);
        },
        .chained_cmp => {
            for (e.data.chained_cmp.ops) |op| switch (op) {
                .eq, .neq, .lt, .gt, .le, .ge => {},
                else => return false,
            };
            for (e.data.chained_cmp.operands) |o| if (!intExprOk(self, o, locals)) return false;
            return true;
        },
        else => return intExprOk(self, e, locals),
    }
}

/// True when every call in `body` targets a function in `set`.
fn blockCallsOk(self: *Codegen, body: []*Node, set: *std.StringHashMap(void)) bool {
    for (body) |s| if (!nodeCallsOk(self, s, set)) return false;
    return true;
}

fn nodeCallsOk(self: *Codegen, n: *Node, set: *std.StringHashMap(void)) bool {
    switch (n.kind) {
        .call => {
            const c = n.data.call;
            if (isRangeCall(n)) {
                for (c.args) |a| if (!nodeCallsOk(self, a, set)) return false;
                return true;
            }
            // `len(xs)` y `list(range(...))`: los resuelve el propio clon.
            if (c.callee.kind == .identifier and (std.mem.eql(u8, c.callee.data.identifier.name, "len") or
                std.mem.eql(u8, c.callee.data.identifier.name, "list")))
            {
                for (c.args) |a| if (!nodeCallsOk(self, a, set)) return false;
                return true;
            }
            if (!set.contains(c.callee.data.identifier.name)) return false;
            for (c.args) |a| if (!nodeCallsOk(self, a, set)) return false;
            return true;
        },
        .assign => {
            if (n.data.assign.target_node) |tn| if (!nodeCallsOk(self, tn, set)) return false;
            return nodeCallsOk(self, n.data.assign.value, set);
        },
        .aug_assign => {
            if (n.data.aug_assign.target_node) |tn| if (!nodeCallsOk(self, tn, set)) return false;
            return nodeCallsOk(self, n.data.aug_assign.value, set);
        },
        .index => return nodeCallsOk(self, n.data.index.target, set) and nodeCallsOk(self, n.data.index.index, set),
        .list => {
            for (n.data.list.elements) |x| if (!nodeCallsOk(self, x, set)) return false;
            return true;
        },
        .tuple => {
            for (n.data.tuple.elements) |x| if (!nodeCallsOk(self, x, set)) return false;
            return true;
        },
        .return_stmt => return if (n.data.return_stmt.value) |v| nodeCallsOk(self, v, set) else true,
        .if_stmt => {
            const f = n.data.if_stmt;
            if (!nodeCallsOk(self, f.cond, set)) return false;
            if (!blockCallsOk(self, f.then_body, set)) return false;
            if (f.else_body) |eb| if (!blockCallsOk(self, eb, set)) return false;
            return true;
        },
        .while_stmt => return nodeCallsOk(self, n.data.while_stmt.cond, set) and blockCallsOk(self, n.data.while_stmt.body, set),
        .for_stmt => return nodeCallsOk(self, n.data.for_stmt.iter, set) and blockCallsOk(self, n.data.for_stmt.body, set),
        .binary_op => return nodeCallsOk(self, n.data.binary_op.left, set) and nodeCallsOk(self, n.data.binary_op.right, set),
        .unary_op => return nodeCallsOk(self, n.data.unary_op.operand, set),
        .if_expr => {
            const ie = n.data.if_expr;
            return nodeCallsOk(self, ie.cond, set) and nodeCallsOk(self, ie.then_val, set) and nodeCallsOk(self, ie.else_val, set);
        },
        .chained_cmp => {
            for (n.data.chained_cmp.operands) |o| if (!nodeCallsOk(self, o, set)) return false;
            return true;
        },
        else => return true,
    }
}

// ---------------------------------------------------------------------------
// Emission
// ---------------------------------------------------------------------------

fn localName(self: *Codegen, name: []const u8) ![]const u8 {
    return std.fmt.allocPrint(self.arena, "zl_{s}", .{name});
}

/// Emit the native clone `<mangled>__zf` and the wrapper `<mangled>`. The
/// caller then emits the original body under `<mangled>__zs`.
fn cloneRetType(self: *Codegen, ntup: usize) ![]const u8 {
    if (ntup == 0) return "i64";
    var b = std.ArrayList(u8).empty;
    try b.appendSlice(self.arena, "struct { ");
    var t: usize = 0;
    while (t < ntup) : (t += 1) try b.appendSlice(self.arena, if (t == 0) "i64" else ", i64");
    try b.appendSlice(self.arena, " }");
    return b.items;
}

pub fn emitCloneAndWrapper(self: *Codegen, inst: mono.Instance) CodegenError!void {
    // Clone.
    try self.w("fn {s}" ++ fast_suffix ++ "(", .{inst.mangled_name});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        try self.w("{s}: i64", .{try localName(self, p.name)});
    }
    // Un entero, o una tupla de enteros como `struct { i64, ... }`.
    const ntup: usize = if (inst.ret.kind == .tuple) inst.ret.tuple_elems.len else 0;
    const ret_zig = try cloneRetType(self, ntup);
    try self.w(") {s} {{\n", .{ret_zig});
    var locals = std.StringHashMap(void).init(self.arena);
    for (inst.params) |p| try locals.put(p.name, {});
    var params_set = std.StringHashMap(void).init(self.arena);
    for (inst.params) |p| try params_set.put(p.name, {});
    var lists = std.StringHashMap(void).init(self.arena);
    list_locals = &lists;
    defer list_locals = null;
    _ = try collectLocals(self, inst.body, &locals);
    // Las listas locales: `[]i64` del montón, soltadas al salir.
    var lli = lists.keyIterator();
    while (lli.next()) |k| {
        const ln = try localName(self, k.*);
        try self.w("    var {s}: []i64 = &.{{}};\n    defer __zf_list_free({s});\n", .{ ln, ln });
    }
    const tre = if (ntup == 0) treOp(inst) else null;
    const unchecked = tre != null and tre.? == .add and treUnchecked(inst);
    // Params are immutable in Zig; shadow the ones the body reassigns (todos,
    // si la recursión se convierte en bucle: cada vuelta los reasigna).
    for (inst.params) |p| {
        const ln = try localName(self, p.name);
        if (tre != null or assignsName(inst.body, p.name)) {
            try self.w("    var {s}_m: i64 = {s};\n", .{ ln, ln });
        } else {
            try self.w("    _ = &{s};\n", .{ln});
        }
    }
    if (tre) |op| {
        // Para la suma, el acumulador es `i128` y no se comprueba en cada
        // vuelta: cada vuelta le suma un `i64`, así que llegar a 2^127
        // exigiría más de 2^64 vueltas (siglos). Se comprueba una vez, al
        // devolver. El producto crece demasiado rápido para eso.
        try self.w("    var __acc: {s} = {s};\n", .{ if (op == .add and !unchecked) "i128" else "i64", if (op == .add) "0" else "1" });
    }
    var lit = locals.keyIterator();
    while (lit.next()) |k| {
        if (params_set.contains(k.*)) continue;
        const ln = try localName(self, k.*);
        try self.w("    var {s}: i64 = 0;\n    _ = &{s};\n", .{ ln, ln });
    }
    // No flag test at function entry: it costs ~20% on recursive code, and
    // the loops (the only place a wrapped value can drive unbounded work
    // without recursing) already test the flag every iteration.
    const fail = try std.fmt.allocPrint(self.arena, "return __zf_fail({s})", .{ret_zig});
    var ctx = Ctx{ .self = self, .inst = inst, .params = &params_set, .tre = tre, .unchecked = unchecked, .fail = fail };
    const saved_indent = self.indent;
    self.indent = 1;
    if (tre != null) {
        try self.ws("    __tre: while (true) {\n");
        self.indent = 2;
    }
    try emitBlock(&ctx, inst.body);
    // Falling off the end is only reachable when some path does not return
    // (Zig rejects the statement as unreachable code otherwise). Python
    // devuelve None, que aquí no puede pasar (la función es entera); el 0 es
    // el valor que la versión exacta nunca ve distinto porque no llega aquí.
    if (!alwaysReturns(inst.body)) {
        try self.writeIndent();
        // Con acumulador el resultado es `acc op 0`.
        if (ntup > 0) {
            try self.ws("return .{");
            var t: usize = 0;
            while (t < ntup) : (t += 1) try self.ws(if (t == 0) "0" else ", 0");
            try self.ws("};\n");
        } else {
            try self.ws(if (tre == null) "return 0;\n" else if (unchecked) "return __acc;\n" else if (tre.? == .add) "return __zf_acc_out_o(__acc) orelse return __zf_fail(i64);\n" else "return 0;\n");
        }
    }
    if (tre != null) try self.ws("    }\n");
    self.indent = saved_indent;
    try self.ws("}\n\n");

    // Wrapper with the original signature.
    try self.w("fn {s}(", .{inst.mangled_name});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        try self.w("{s}: ZyInt", .{try self.sanitizeIdent(p.name)});
    }
    try self.w(") {s} {{\n    if (", .{if (ntup > 0) try self.retTypeName(inst.ret) else "ZyInt"});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(" and ");
        try self.w("!{s}.isBig()", .{try self.sanitizeIdent(p.name)});
    }
    try self.ws(") {\n        const __saved = __zy_ovf;\n        __zy_ovf = false;\n");
    try self.w("        const __r = {s}" ++ fast_suffix ++ "(", .{inst.mangled_name});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        try self.w("{s}.small()", .{try self.sanitizeIdent(p.name)});
    }
    try self.ws(");\n        const __bad = __zy_ovf;\n        __zy_ovf = __saved;\n");
    if (ntup > 0) {
        try self.ws("        if (!__bad) return .{");
        var t: usize = 0;
        while (t < ntup) : (t += 1) try self.w("{s}ZyInt.fromI64(__r[{d}])", .{ if (t == 0) "" else ", ", t });
        try self.ws("};\n    }\n");
    } else {
        try self.ws("        if (!__bad) return ZyInt.fromI64(__r);\n    }\n");
    }
    try self.w("    return {s}" ++ slow_suffix ++ "(", .{inst.mangled_name});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        try self.ws(try self.sanitizeIdent(p.name));
    }
    try self.ws(");\n}\n\n");
}

/// Suffix of the bounded clone (no overflow checks at all).
pub const bounded_suffix = "__zb";

/// ¿Admite la función un clon acotado? Cuerpo de asignaciones enteras, `if`
/// y `return`, sin bucles, sin llamadas ni listas, y `//`/`%` solo entre
/// literales positivos (lo que el análisis de rango de stmt.zig recorre).
pub fn boundedCandidate(inst: mono.Instance) bool {
    if (inst.ret.kind != .int or !inst.ret.int.boxed) return false;
    return boundedBody(inst.body);
}

fn boundedBody(body: []*Node) bool {
    for (body) |st| switch (st.kind) {
        .assign => {
            const a = st.data.assign;
            if (a.target_node != null or a.extra_targets.len != 0) return false;
            if (!boundedExpr(a.value)) return false;
        },
        .return_stmt => if (st.data.return_stmt.value) |v| {
            if (!boundedExpr(v)) return false;
        } else return false,
        .if_stmt => {
            const f = st.data.if_stmt;
            if (!boundedExpr(f.cond)) return false;
            if (!boundedBody(f.then_body)) return false;
            if (f.else_body) |eb| if (!boundedBody(eb)) return false;
        },
        .pass_stmt => {},
        else => return false,
    };
    return true;
}

fn boundedExpr(e: *Node) bool {
    return switch (e.kind) {
        .identifier, .int_literal, .bool_literal => true,
        .binary_op => blk: {
            const b = e.data.binary_op;
            switch (b.op) {
                .add, .sub, .mul, .eq, .neq, .lt, .gt, .le, .ge, .logic_and, .logic_or => {},
                .floordiv, .mod => if (b.right.kind != .int_literal or b.right.data.int_literal.value <= 0) break :blk false,
                else => break :blk false,
            }
            break :blk boundedExpr(b.left) and boundedExpr(b.right);
        },
        .unary_op => e.data.unary_op.op == .neg or e.data.unary_op.op == .not,
        .if_expr => boundedExpr(e.data.if_expr.cond) and boundedExpr(e.data.if_expr.then_val) and boundedExpr(e.data.if_expr.else_val),
        else => false,
    };
}

/// El clon acotado: como el `__zf`, sin comprobar nada (solo se llama
/// cuando el análisis de rango demostró que ningún valor pasa de 62 bits).
pub fn emitBounded(self: *Codegen, inst: mono.Instance) CodegenError!void {
    try self.w("fn {s}" ++ bounded_suffix ++ "(", .{inst.mangled_name});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        try self.w("{s}: i64", .{try localName(self, p.name)});
    }
    try self.ws(") i64 {\n");
    var locals = std.StringHashMap(void).init(self.arena);
    for (inst.params) |p| try locals.put(p.name, {});
    var params_set = std.StringHashMap(void).init(self.arena);
    for (inst.params) |p| try params_set.put(p.name, {});
    var lists = std.StringHashMap(void).init(self.arena);
    list_locals = &lists;
    defer list_locals = null;
    _ = try collectLocals(self, inst.body, &locals);
    for (inst.params) |p| {
        const ln = try localName(self, p.name);
        if (assignsName(inst.body, p.name)) {
            try self.w("    var {s}_m: i64 = {s};\n", .{ ln, ln });
        } else {
            try self.w("    _ = &{s};\n", .{ln});
        }
    }
    var lit = locals.keyIterator();
    while (lit.next()) |k| {
        if (params_set.contains(k.*)) continue;
        const ln = try localName(self, k.*);
        try self.w("    var {s}: i64 = 0;\n    _ = &{s};\n", .{ ln, ln });
    }
    var ctx = Ctx{ .self = self, .inst = inst, .params = &params_set, .unchecked = true, .bounded = true, .fail = "return 0" };
    const saved_indent = self.indent;
    self.indent = 1;
    try emitBlock(&ctx, inst.body);
    if (!alwaysReturns(inst.body)) {
        try self.writeIndent();
        try self.ws("return 0;\n");
    }
    self.indent = saved_indent;
    try self.ws("}\n\n");
}

/// Mirrors Zig's noreturn analysis of the emitted clone: a block always
/// returns when its last statement is a `return`, or an `if`/`else` whose
/// branches both always return. Loops never count (their conditions are
/// runtime flag tests).
fn alwaysReturns(body: []*Node) bool {
    if (body.len == 0) return false;
    const last = body[body.len - 1];
    switch (last.kind) {
        .return_stmt => return true,
        .if_stmt => {
            const f = last.data.if_stmt;
            const eb = f.else_body orelse return false;
            return alwaysReturns(f.then_body) and alwaysReturns(eb);
        },
        else => return false,
    }
}

fn assignsName(body: []*Node, name: []const u8) bool {
    for (body) |s| {
        switch (s.kind) {
            .assign => if (s.data.assign.target_node == null and std.mem.eql(u8, s.data.assign.target, name)) return true,
            .aug_assign => if (s.data.aug_assign.target_node == null and std.mem.eql(u8, s.data.aug_assign.target, name)) return true,
            .if_stmt => {
                if (assignsName(s.data.if_stmt.then_body, name)) return true;
                if (s.data.if_stmt.else_body) |eb| if (assignsName(eb, name)) return true;
            },
            .while_stmt => if (assignsName(s.data.while_stmt.body, name)) return true,
            .for_stmt => {
                if (std.mem.eql(u8, s.data.for_stmt.var_name, name)) return true;
                if (assignsName(s.data.for_stmt.body, name)) return true;
            },
            else => {},
        }
    }
    return false;
}

const Ctx = struct {
    self: *Codegen,
    inst: mono.Instance,
    params: *std.StringHashMap(void),
    loop_counter: u32 = 0,
    /// La recursión de cola con acumulador (`treOp`), si aplica.
    tre: ?ast.BinOp = null,
    /// Aritmética sin comprobar (`treUnchecked` demostró que no desborda).
    unchecked: bool = false,
    /// Cómo sale el clon ante un fallo: `return __zf_fail(<tipo>)`.
    fail: []const u8 = "",
    /// El clon acotado (`__zb`): el análisis de rango demostró que nada
    /// desborda, así que también el producto va sin comprobar.
    bounded: bool = false,
    /// Los `i += 1` / `j -= 1` que la guarda del `while` hace seguros
    /// (`markGuardedSteps`): van sin comprobar.
    guarded: std.AutoHashMapUnmanaged(*const Node, void) = .empty,
    /// Contadores de un `for ... in range(a, b)` de paso 1 (-1) que el
    /// cuerpo no reasigna: `i < b <= máx`, así que `i + 1` no desborda
    /// (`i - 1` con paso -1). La rotación de fannkuch: `perm1[i + 1]`.
    step_up: std.ArrayListUnmanaged([]const u8) = .empty,
    step_down: std.ArrayListUnmanaged([]const u8) = .empty,
};

fn inNames(names: []const []const u8, n: []const u8) bool {
    for (names) |x| if (std.mem.eql(u8, x, n)) return true;
    return false;
}

/// `while i < j:` (o `j > i`): mientras ni `i` ni `j` cambien antes en el
/// cuerpo, `i += 1` no desborda (i < j <= máx) y `j -= 1` tampoco
/// (j > i >= mín); cada lado por separado, porque la guarda habla de los
/// valores de antes de la vuelta. Es el bucle de dos punteros (el volteo de
/// fannkuch, la búsqueda binaria): sin la comprobación, LLVM lo trata como
/// un bucle contado. Se para en la primera sentencia compuesta.
fn markGuardedSteps(ctx: *Ctx, cond: *Node, body: []*Node) CodegenError!void {
    if (cond.kind != .binary_op) return;
    const b = cond.data.binary_op;
    if (b.left.kind != .identifier or b.right.kind != .identifier) return;
    const lo, const hi = switch (b.op) {
        .lt => .{ b.left.data.identifier.name, b.right.data.identifier.name },
        .gt => .{ b.right.data.identifier.name, b.left.data.identifier.name },
        else => return,
    };
    if (std.mem.eql(u8, lo, hi)) return;
    var lo_done = false;
    var hi_done = false;
    for (body) |st| switch (st.kind) {
        .aug_assign => {
            const a = st.data.aug_assign;
            if (a.target_node != null) continue;
            const one = a.value.kind == .int_literal and a.value.data.int_literal.value == 1;
            if (std.mem.eql(u8, a.target, lo)) {
                if (one and a.op == .add and !lo_done) try ctx.guarded.put(ctx.self.arena, st, {});
                lo_done = true;
            } else if (std.mem.eql(u8, a.target, hi)) {
                if (one and a.op == .sub and !hi_done) try ctx.guarded.put(ctx.self.arena, st, {});
                hi_done = true;
            }
        },
        .assign => {
            const a = st.data.assign;
            if (a.extra_targets.len != 0) return;
            if (a.target_node != null) continue;
            if (std.mem.eql(u8, a.target, lo)) lo_done = true;
            if (std.mem.eql(u8, a.target, hi)) hi_done = true;
        },
        .expr_stmt, .pass_stmt => {},
        else => return,
    };
}

/// ¿Se puede convertir la recursión en un bucle con acumulador?
///
/// Cuando cada `return` recursivo tiene la forma `A + f(args)` (o `A * f(...)`,
/// o con los operandos al revés) con la misma operación en todos, el valor es
/// `A1 op A2 op ... op base`, y se puede ir acumulando: la llamada de la
/// derecha se convierte en reasignar los parámetros y volver a empezar. Es la
/// transformación que LLVM hace sola sobre `+` sin comprobar, y que la
/// comprobación de desbordamiento le impide. Aquí el acumulador se sigue
/// comprobando: si da la vuelta, salta la versión exacta. El orden distinto de
/// las sumas no cambia el resultado (un valor que cabe es exacto), y el clon no
/// tiene efectos que pudieran observarse en otro orden.
fn treOp(inst: mono.Instance) ?ast.BinOp {
    var op: ?ast.BinOp = null;
    if (!treScan(inst.body, inst.mangled_name, inst.params.len, &op)) return null;
    return op;
}

/// ¿Es exacta la versión sin ninguna comprobación?
///
/// Con la recursión convertida en suma acumulada, el resultado es la suma de
/// lo que devuelven las hojas (los `return` sin llamada) más las constantes que
/// suma cada vuelta. Si en toda llamada **recursiva** eso está acotado por una
/// constante pequeña B, el valor (y cada suma parcial) cabe en `B * llamadas`,
/// y pasar de 2^63 con B ≤ 16 exigiría 2^59 llamadas: más de 18 años de
/// ejecución. Entonces la aritmética sin comprobar es exacta en cualquier
/// programa que termine, y el clon queda igual que el de C.
///
/// Se reconoce la forma de `fib`: un parámetro `p`; al principio, `if` que
/// comparan `p` con una constante y devuelven un literal o `p`; al final,
/// `return` de una suma de llamadas `f(p - c)` (c ≥ 1 constante) y literales.
/// Llegar al `return` final implica que ninguna base se cumplió (`p ≥ L`),
/// así que cada llamada recursiva recibe `p ≥ L - cmax`, y con eso se acota lo
/// que devuelve cada base.
fn treUnchecked(inst: mono.Instance) bool {
    if (inst.params.len != 1) return false;
    const pname = inst.params[0].name;
    const body = inst.body;
    if (body.len < 2) return false;
    const last = body[body.len - 1];
    if (last.kind != .return_stmt) return false;
    const fin = last.data.return_stmt.value orelse return false;
    var cmax: i128 = 0;
    var consts: i128 = 0;
    if (!sumOfCalls(fin, inst.mangled_name, pname, &cmax, &consts)) return false;
    if (cmax < 1) return false;
    // Cotas de `p` en el `return` final: ninguna base se cumplió.
    var lo: ?i128 = null;
    const Base = struct { op: ast.BinOp, k: i128, ret: *Node };
    var bases = std.ArrayList(Base).empty;
    defer bases.deinit(std.heap.page_allocator);
    for (body[0 .. body.len - 1]) |s| {
        if (s.kind != .if_stmt) return false;
        const f = s.data.if_stmt;
        if (f.else_body != null or f.then_body.len != 1) return false;
        const r = f.then_body[0];
        if (r.kind != .return_stmt) return false;
        const rv = r.data.return_stmt.value orelse return false;
        const c = paramCmp(f.cond, pname) orelse return false;
        bases.append(std.heap.page_allocator, .{ .op = c.op, .k = c.k, .ret = rv }) catch return false;
        const l: ?i128 = switch (c.op) {
            .lt => c.k,
            .le => c.k + 1,
            else => null,
        };
        if (l) |v| lo = if (lo) |cur| @max(cur, v) else v;
    }
    const L = lo orelse return false;
    const callee_lo = L - cmax;
    var bound: i128 = 0;
    for (bases.items) |b| {
        const hi: i128 = switch (b.op) {
            .lt => b.k - 1,
            .le => b.k,
            .eq => b.k,
            else => return false,
        };
        const blo: i128 = if (b.op == .eq) b.k else callee_lo;
        if (hi < blo) continue; // ninguna llamada recursiva llega a esta base
        const m: i128 = switch (b.ret.kind) {
            .int_literal => @intCast(@abs(b.ret.data.int_literal.value)),
            .identifier => if (std.mem.eql(u8, b.ret.data.identifier.name, pname)) @intCast(@min(@max(@abs(blo), @abs(hi)), 1 << 64)) else return false,
            else => return false,
        };
        bound = @max(bound, m);
    }
    return bound + consts <= 16;
}

/// `f(p - c) + f(p - c') + 3 ...`: solo sumas de llamadas a sí misma con
/// `p - c` (c ≥ 1) y literales, con al menos una llamada.
fn sumOfCalls(e: *Node, name: []const u8, pname: []const u8, cmax: *i128, consts: *i128) bool {
    switch (e.kind) {
        .binary_op => {
            const b = e.data.binary_op;
            if (b.op != .add) return false;
            return sumOfCalls(b.left, name, pname, cmax, consts) and sumOfCalls(b.right, name, pname, cmax, consts);
        },
        .int_literal => {
            consts.* += @intCast(@abs(e.data.int_literal.value));
            return true;
        },
        .call => {
            if (!isSelfCall(e, name) or e.data.call.args.len != 1) return false;
            const a = e.data.call.args[0];
            if (a.kind != .binary_op or a.data.binary_op.op != .sub) return false;
            const l = a.data.binary_op.left;
            const r = a.data.binary_op.right;
            if (l.kind != .identifier or !std.mem.eql(u8, l.data.identifier.name, pname)) return false;
            if (r.kind != .int_literal or r.data.int_literal.value < 1) return false;
            cmax.* = @max(cmax.*, r.data.int_literal.value);
            return true;
        },
        else => return false,
    }
}

/// `p < K`, `p <= K`, `p == K` (o con la constante a la izquierda).
fn paramCmp(e: *Node, pname: []const u8) ?struct { op: ast.BinOp, k: i128 } {
    if (e.kind != .binary_op) return null;
    const b = e.data.binary_op;
    const isP = struct {
        fn f(n: *Node, p: []const u8) bool {
            return n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, p);
        }
    }.f;
    if (isP(b.left, pname) and b.right.kind == .int_literal) {
        return switch (b.op) {
            .lt, .le, .eq => .{ .op = b.op, .k = b.right.data.int_literal.value },
            else => null,
        };
    }
    if (isP(b.right, pname) and b.left.kind == .int_literal) {
        const k = b.left.data.int_literal.value;
        return switch (b.op) {
            .gt => .{ .op = .lt, .k = k }, // K > p
            .ge => .{ .op = .le, .k = k }, // K >= p
            .eq => .{ .op = .eq, .k = k },
            else => null,
        };
    }
    return null;
}

fn isSelfCall(e: *Node, name: []const u8) bool {
    return e.kind == .call and e.data.call.callee.kind == .identifier and
        std.mem.eql(u8, e.data.call.callee.data.identifier.name, name) and
        e.data.call.kwargs.len == 0 and e.data.call.star_args == null;
}

/// El operando que es la llamada de cola en `return A op f(...)`, o null.
fn tailOperand(v: *Node, name: []const u8) ?*Node {
    if (v.kind != .binary_op) return null;
    const b = v.data.binary_op;
    if (b.op != .add and b.op != .mul) return null;
    if (isSelfCall(b.right, name)) return b.right;
    if (isSelfCall(b.left, name)) return b.left;
    return null;
}

fn treScan(body: []*Node, name: []const u8, nparams: usize, op: *?ast.BinOp) bool {
    for (body) |s| {
        switch (s.kind) {
            .return_stmt => {
                const v = s.data.return_stmt.value orelse return false;
                if (tailOperand(v, name)) |tail| {
                    // Todos los parámetros por posición: cada uno se reasigna.
                    if (tail.data.call.args.len != nparams) return false;
                    const o = v.data.binary_op.op;
                    if (op.*) |prev| {
                        if (prev != o) return false;
                    } else op.* = o;
                }
            },
            .if_stmt => {
                if (!treScan(s.data.if_stmt.then_body, name, nparams, op)) return false;
                if (s.data.if_stmt.else_body) |eb| if (!treScan(eb, name, nparams, op)) return false;
            },
            .while_stmt => if (!treScan(s.data.while_stmt.body, name, nparams, op)) return false,
            .for_stmt => if (!treScan(s.data.for_stmt.body, name, nparams, op)) return false,
            else => {},
        }
    }
    return true;
}

/// The Zig name a Python local reads/writes in the clone. Reassigned params
/// live in a `_m` shadow.
fn varRef(ctx: *Ctx, name: []const u8) ![]const u8 {
    const ln = try localName(ctx.self, name);
    if (ctx.params.contains(name) and (ctx.tre != null or assignsName(ctx.inst.body, name))) {
        return std.fmt.allocPrint(ctx.self.arena, "{s}_m", .{ln});
    }
    return ln;
}

fn emitBlock(ctx: *Ctx, body: []*Node) CodegenError!void {
    for (body) |s| try emitStmt(ctx, s);
}

fn emitStmt(ctx: *Ctx, s: *Node) CodegenError!void {
    const self = ctx.self;
    switch (s.kind) {
        .assign => {
            const a = s.data.assign;
            try self.writeIndent();
            if (a.target_node) |tn| {
                // `xs[i] = v`.
                try self.w("if (!__zf_st_o({s}, ", .{try localName(self, tn.data.index.target.data.identifier.name)});
                try emitInt(ctx, tn.data.index.index);
                try self.ws(", ");
                try emitInt(ctx, a.value);
                try self.w(")) {s};\n", .{ctx.fail});
                return;
            }
            if (isListLocal(a.target)) {
                // Se crea (o se vuelve a crear en otra vuelta: la anterior se suelta).
                const ln = try localName(self, a.target);
                try self.w("__zf_list_free({s});\n", .{ln});
                try self.writeIndent();
                try self.w("{s} = ", .{ln});
                switch (listCtor(a.value).?) {
                    .range => |ra| {
                        try self.ws("__zf_list_range(");
                        if (ra.len == 2) try emitInt(ctx, ra[0]) else try self.ws("0");
                        try self.ws(", ");
                        try emitInt(ctx, if (ra.len == 2) ra[1] else ra[0]);
                        try self.ws(")");
                    },
                    .rep => |r| {
                        try self.ws("__zf_list_rep(");
                        try emitInt(ctx, r.v);
                        try self.ws(", ");
                        try emitInt(ctx, r.n);
                        try self.ws(")");
                    },
                    .lit => |xs| {
                        try self.ws("__zf_list_from(&[_]i64{");
                        for (xs, 0..) |x, i| {
                            if (i > 0) try self.ws(", ");
                            try emitInt(ctx, x);
                        }
                        try self.ws("})");
                    },
                }
                try self.ws(";\n");
                // Sin memoria para la lista: que lo decida la versión exacta.
                try self.writeIndent();
                try self.w("if (__zy_ovf) {s};\n", .{ctx.fail});
                return;
            }
            try self.w("{s} = ", .{try varRef(ctx, a.target)});
            try emitInt(ctx, a.value);
            try self.ws(";\n");
        },
        .aug_assign => {
            const a = s.data.aug_assign;
            if (a.target_node) |tn| {
                // `xs[i] op= v`: el índice se evalúa una vez.
                const ln = try localName(self, tn.data.index.target.data.identifier.name);
                const id = ctx.loop_counter;
                ctx.loop_counter += 1;
                try self.writeIndent();
                try self.w("{{ const __ix{d} = ", .{id});
                try emitInt(ctx, tn.data.index.index);
                try self.w("; const __cur{d} = __zf_ld_o({s}, __ix{d}) orelse {s}; ", .{ id, ln, id, ctx.fail });
                try self.w("if (!__zf_st_o({s}, __ix{d}, {s}(__cur{d}, ", .{ ln, id, opFn(a.op), id });
                try emitInt(ctx, a.value);
                try self.w(") orelse {s})) {s}; }}\n", .{ ctx.fail, ctx.fail });
                return;
            }
            const v = try varRef(ctx, a.target);
            try self.writeIndent();
            if (ctx.guarded.contains(s)) {
                try self.w("{s} {s}= 1;\n", .{ v, if (a.op == .add) "+" else "-" });
                return;
            }
            try self.w("{s} = {s}({s}, ", .{ v, opFn(a.op), v });
            try emitInt(ctx, a.value);
            try self.w(") orelse {s};\n", .{ctx.fail});
        },
        .if_stmt => {
            const f = s.data.if_stmt;
            try self.writeIndent();
            try self.ws("if (");
            try emitCond(ctx, f.cond);
            try self.ws(") {\n");
            self.indent += 1;
            try emitBlock(ctx, f.then_body);
            self.indent -= 1;
            try self.writeIndent();
            if (f.else_body) |eb| {
                try self.ws("} else {\n");
                self.indent += 1;
                try emitBlock(ctx, eb);
                self.indent -= 1;
                try self.writeIndent();
            }
            try self.ws("}\n");
        },
        .while_stmt => {
            const wl = s.data.while_stmt;
            try self.writeIndent();
            // Sin mirar la bandera: cualquier fallo ya salió de la función.
            try markGuardedSteps(ctx, wl.cond, wl.body);
            try self.ws("while (");
            try emitCond(ctx, wl.cond);
            try self.ws(") {\n");
            self.indent += 1;
            try emitBlock(ctx, wl.body);
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("}\n");
        },
        .for_stmt => {
            // Python evaluates range() bounds once; the loop variable is
            // rebound from a hidden counter every iteration, so assignments
            // to it inside the body do not affect iteration.
            const f = s.data.for_stmt;
            const ra = f.iter.data.call.args;
            const n = ctx.loop_counter;
            ctx.loop_counter += 1;
            try self.writeIndent();
            try self.w("{{ var __c{d}: i64 = ", .{n});
            if (ra.len >= 2) try emitInt(ctx, ra[0]) else try self.ws("0");
            try self.w("; const __e{d}: i64 = ", .{n});
            try emitInt(ctx, if (ra.len >= 2) ra[1] else ra[0]);
            try self.w("; const __s{d}: i64 = ", .{n});
            if (ra.len == 3) try emitInt(ctx, ra[2]) else try self.ws("1");
            // range(..., step=0) raises ValueError in Python: defer to the
            // exact path, which raises it.
            try self.w("; if (__s{d} == 0) {s};\n", .{ n, ctx.fail });
            self.indent += 1;
            try self.writeIndent();
            // Con el paso literal, la condición de un solo lado; y con paso
            // ±1 el contador no puede desbordar (`c < e` antes de sumar):
            // sin comprobar, LLVM ve un bucle contado (`perm[i] = perm1[i]`
            // se vuelve una copia de bloque).
            const step_lit: ?i128 = if (ra.len < 3) 1 else if (ra[2].kind == .int_literal) ra[2].data.int_literal.value else if (ra[2].kind == .unary_op and ra[2].data.unary_op.op == .neg and ra[2].data.unary_op.operand.kind == .int_literal) -ra[2].data.unary_op.operand.data.int_literal.value else null;
            if (step_lit) |sl| {
                const cmp: []const u8 = if (sl > 0) "<" else ">";
                if (sl == 1 or sl == -1) {
                    try self.w("while (__c{d} {s} __e{d}) : (__c{d} += __s{d}) {{\n", .{ n, cmp, n, n, n });
                } else {
                    try self.w("while (__c{d} {s} __e{d}) : (__c{d} = __zf_add_o(__c{d}, __s{d}) orelse {s}) {{\n", .{ n, cmp, n, n, n, n, ctx.fail });
                }
            } else try self.w("while ((__s{d} > 0 and __c{d} < __e{d}) or (__s{d} < 0 and __c{d} > __e{d})) : (__c{d} = __zf_add_o(__c{d}, __s{d}) orelse {s}) {{\n", .{ n, n, n, n, n, n, n, n, n, ctx.fail });
            self.indent += 1;
            try self.writeIndent();
            try self.w("{s} = __c{d};\n", .{ try varRef(ctx, f.var_name), n });
            const bounded_iv = step_lit != null and (step_lit.? == 1 or step_lit.? == -1) and !assignsName(f.body, f.var_name);
            const ivs = if (step_lit != null and step_lit.? > 0) &ctx.step_up else &ctx.step_down;
            if (bounded_iv) try ivs.append(self.arena, f.var_name);
            try emitBlock(ctx, f.body);
            if (bounded_iv) _ = ivs.pop();
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("}\n");
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("}\n");
        },
        .return_stmt => {
            const v = s.data.return_stmt.value.?;
            if (v.kind == .tuple) {
                try self.writeIndent();
                try self.ws("return .{");
                for (v.data.tuple.elements, 0..) |x, i| {
                    if (i > 0) try self.ws(", ");
                    try emitInt(ctx, x);
                }
                try self.ws("};\n");
                return;
            }
            if (ctx.tre) |op| {
                const opf = opFn(op);
                if (tailOperand(v, ctx.inst.mangled_name)) |tail| {
                    // `return A op f(args)`: acc = acc op A; params = args;
                    // otra vuelta. Los argumentos se evalúan con los
                    // parámetros de esta vuelta, antes de reasignarlos.
                    const b = v.data.binary_op;
                    const other = if (tail == b.right) b.left else b.right;
                    const id = ctx.loop_counter;
                    ctx.loop_counter += 1;
                    try self.writeIndent();
                    try self.ws("{\n");
                    self.indent += 1;
                    for (tail.data.call.args, 0..) |a, i| {
                        try self.writeIndent();
                        try self.w("const __ta{d}_{d}: i64 = ", .{ id, i });
                        try emitInt(ctx, a);
                        try self.ws(";\n");
                    }
                    try self.writeIndent();
                    if (op == .add) {
                        try self.ws("__acc +%= ");
                        try emitInt(ctx, other);
                        try self.ws(";\n");
                    } else {
                        try self.w("__acc = {s}(__acc, ", .{opf});
                        try emitInt(ctx, other);
                        try self.w(") orelse {s};\n", .{ctx.fail});
                    }
                    for (ctx.inst.params, 0..) |p, i| {
                        try self.writeIndent();
                        try self.w("{s} = __ta{d}_{d};\n", .{ try varRef(ctx, p.name), id, i });
                    }
                    try self.writeIndent();
                    try self.ws("continue :__tre;\n");
                    self.indent -= 1;
                    try self.writeIndent();
                    try self.ws("}\n");
                    return;
                }
                try self.writeIndent();
                if (op == .add and ctx.unchecked) {
                    try self.ws("return (__acc +% ");
                    try emitInt(ctx, v);
                    try self.ws(");\n");
                    return;
                }
                if (op == .add) {
                    try self.ws("return __zf_acc_out_o(__acc +% ");
                } else {
                    try self.w("return {s}(__acc, ", .{opf});
                }
                try emitInt(ctx, v);
                try self.w(") orelse {s};\n", .{ctx.fail});
                return;
            }
            try self.writeIndent();
            try self.ws("return ");
            try emitInt(ctx, v);
            try self.ws(";\n");
        },
        .pass_stmt => {},
        .break_stmt => {
            try self.writeIndent();
            try self.ws("break;\n");
        },
        .continue_stmt => {
            try self.writeIndent();
            try self.ws("continue;\n");
        },
        else => return error.UnsupportedConstruct,
    }
}

fn opFn(op: ast.BinOp) []const u8 {
    return switch (op) {
        .add => "__zf_add_o",
        .sub => "__zf_sub_o",
        .mul => "__zf_mul_o",
        .floordiv => "__zf_floordiv_o",
        .mod => "__zf_mod_o",
        else => unreachable,
    };
}

fn cmpStr(op: ast.BinOp) []const u8 {
    return switch (op) {
        .eq => "==",
        .neq => "!=",
        .lt => "<",
        .gt => ">",
        .le => "<=",
        .ge => ">=",
        else => unreachable,
    };
}

fn emitInt(ctx: *Ctx, e: *Node) CodegenError!void {
    const self = ctx.self;
    switch (e.kind) {
        .int_literal => try self.w("@as(i64, {d})", .{e.data.int_literal.value}),
        .identifier => try self.ws(try varRef(ctx, e.data.identifier.name)),
        .binary_op => {
            const b = e.data.binary_op;
            if ((ctx.unchecked and (b.op == .add or b.op == .sub)) or (ctx.bounded and b.op == .mul)) {
                try self.ws("(");
                try emitInt(ctx, b.left);
                try self.ws(switch (b.op) {
                    .add => " +% ",
                    .sub => " -% ",
                    else => " *% ",
                });
                try emitInt(ctx, b.right);
                try self.ws(")");
                return;
            }
            const one_r = b.right.kind == .int_literal and b.right.data.int_literal.value == 1;
            const one_l = b.left.kind == .int_literal and b.left.data.int_literal.value == 1;
            const safe_step = switch (b.op) {
                .add => (one_r and b.left.kind == .identifier and inNames(ctx.step_up.items, b.left.data.identifier.name)) or
                    (one_l and b.right.kind == .identifier and inNames(ctx.step_up.items, b.right.data.identifier.name)),
                .sub => one_r and b.left.kind == .identifier and inNames(ctx.step_down.items, b.left.data.identifier.name),
                else => false,
            };
            if (safe_step) {
                try self.ws("(");
                try emitInt(ctx, b.left);
                try self.ws(if (b.op == .add) " + " else " - ");
                try emitInt(ctx, b.right);
                try self.ws(")");
                return;
            }
            // Entre un literal positivo, `//` y `%` no fallan nunca.
            if (ctx.bounded and (b.op == .floordiv or b.op == .mod) and b.right.kind == .int_literal and b.right.data.int_literal.value > 0) {
                try self.ws(if (b.op == .floordiv) "@divFloor(" else "@mod(");
                try emitInt(ctx, b.left);
                try self.ws(", ");
                try emitInt(ctx, b.right);
                try self.ws(")");
                return;
            }
            try self.w("({s}(", .{opFn(b.op)});
            try emitInt(ctx, b.left);
            try self.ws(", ");
            try emitInt(ctx, b.right);
            try self.w(") orelse {s})", .{ctx.fail});
        },
        .unary_op => {
            try self.ws("(__zf_neg_o(");
            try emitInt(ctx, e.data.unary_op.operand);
            try self.w(") orelse {s})", .{ctx.fail});
        },
        .if_expr => {
            const ie = e.data.if_expr;
            try self.ws("(if (");
            try emitCond(ctx, ie.cond);
            try self.ws(") ");
            try emitInt(ctx, ie.then_val);
            try self.ws(" else ");
            try emitInt(ctx, ie.else_val);
            try self.ws(")");
        },
        .index => {
            try self.w("(__zf_ld_o({s}, ", .{try localName(self, e.data.index.target.data.identifier.name)});
            try emitInt(ctx, e.data.index.index);
            try self.w(") orelse {s})", .{ctx.fail});
        },
        .call => {
            const c = e.data.call;
            if (std.mem.eql(u8, c.callee.data.identifier.name, "len")) {
                try self.w("@as(i64, @intCast({s}.len))", .{try localName(self, c.args[0].data.identifier.name)});
                return;
            }
            // Una llamada a otro clon que falló devuelve cero con la bandera
            // encendida: se sale también. (No hace falta en la recursión que
            // `treUnchecked` demostró exacta.)
            const check = !ctx.unchecked;
            if (check) try self.ws("(__zf_chk(");
            try self.w("{s}" ++ fast_suffix ++ "(", .{c.callee.data.identifier.name});
            for (c.args, 0..) |a, i| {
                if (i > 0) try self.ws(", ");
                try emitInt(ctx, a);
            }
            try self.ws(")");
            if (check) try self.w(") orelse {s})", .{ctx.fail});
        },
        else => return error.UnsupportedConstruct,
    }
}

fn emitCond(ctx: *Ctx, e: *Node) CodegenError!void {
    const self = ctx.self;
    if (e.decided) |v| return self.ws(if (v) "true" else "false");
    switch (e.kind) {
        .bool_literal => try self.ws(if (e.data.bool_literal.value) "true" else "false"),
        .binary_op => {
            const b = e.data.binary_op;
            switch (b.op) {
                .eq, .neq, .lt, .gt, .le, .ge => {
                    try self.ws("(");
                    try emitInt(ctx, b.left);
                    try self.w(" {s} ", .{cmpStr(b.op)});
                    try emitInt(ctx, b.right);
                    try self.ws(")");
                },
                .logic_and, .logic_or => {
                    try self.ws("(");
                    try emitCond(ctx, b.left);
                    try self.ws(if (b.op == .logic_and) " and " else " or ");
                    try emitCond(ctx, b.right);
                    try self.ws(")");
                },
                else => {
                    try self.ws("(");
                    try emitInt(ctx, e);
                    try self.ws(" != 0)");
                },
            }
        },
        .unary_op => {
            if (e.data.unary_op.op == .not) {
                try self.ws("!(");
                try emitCond(ctx, e.data.unary_op.operand);
                try self.ws(")");
            } else {
                try self.ws("(");
                try emitInt(ctx, e);
                try self.ws(" != 0)");
            }
        },
        .chained_cmp => {
            // Operands are pure, so evaluating a middle operand twice is
            // unobservable.
            const cc = e.data.chained_cmp;
            try self.ws("(");
            for (cc.ops, 0..) |op, i| {
                if (i > 0) try self.ws(" and ");
                try self.ws("(");
                try emitInt(ctx, cc.operands[i]);
                try self.w(" {s} ", .{cmpStr(op)});
                try emitInt(ctx, cc.operands[i + 1]);
                try self.ws(")");
            }
            try self.ws(")");
        },
        else => {
            try self.ws("(");
            try emitInt(ctx, e);
            try self.ws(" != 0)");
        },
    }
}
