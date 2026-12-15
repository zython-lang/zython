// Inlining de funciones de una sola expresión.
//
// `def eval_a(i, j): return 1.0 / ((i + j) * (i + j + 1) // 2 + i + 1)`
// llamada dentro de un bucle es el caso típico de código numérico en Python.
// Como llamada, el contador del bucle entra en ella como argumento: el análisis
// de rango lo da por escapado, el bucle entero se queda en enteros de precisión
// arbitraria (`ZyInt`) y la función apila un marco de traceback en cada una de
// sus millones de llamadas. LLVM la inlinearía igualmente, pero ya tarde: las
// operaciones siguen siendo de `ZyInt` y no se vectorizan.
//
// Sustituida en el sitio, la expresión queda a la vista del análisis del bucle,
// que la hace nativa con la guarda de siempre. Es lo que hacen C++ y LLVM, un
// nivel antes: donde todavía se sabe qué es cada entero.
//
// Solo se hace cuando es invisible: la función es `return <expr>` sin nada más,
// no es recursiva, tiene una única especialización (los tipos de los nodos que
// se copian son los suyos), la expresión solo nombra a sus parámetros, y cada
// argumento es un nombre o un literal (copiarlo no evalúa nada dos veces ni
// cambia el orden de evaluación). Lo único que cambia es el marco de un
// traceback si la expresión lanza.
const std = @import("std");
const ast = @import("../ast.zig");
const codegen = @import("mod.zig");

const Node = ast.Node;
const Codegen = codegen.Codegen;

pub fn inlineExprFunctions(self: *Codegen, program: *Node) !void {
    if (codegen.debug_hooks) return;
    var ctx = Ctx{ .self = self };
    for (self.m.instances.items) |inst| ctx.block(inst.body);
    for (self.m.methods.items) |mi| ctx.block(mi.body);
    ctx.block(program.data.program.body);
    if (ctx.err) |e| return e;
}

const Ctx = struct {
    self: *Codegen,
    err: ?anyerror = null,

    fn block(c: *Ctx, body: []*Node) void {
        for (body) |st| c.stmt(st);
    }

    fn stmt(c: *Ctx, st: *Node) void {
        switch (st.kind) {
            .assign => {
                if (st.data.assign.target_node) |tn| c.expr(tn);
                c.expr(st.data.assign.value);
            },
            .aug_assign => {
                if (st.data.aug_assign.target_node) |tn| c.expr(tn);
                c.expr(st.data.aug_assign.value);
            },
            .expr_stmt => c.expr(st.data.expr_stmt.expr),
            .return_stmt => if (st.data.return_stmt.value) |v| c.expr(v),
            .if_stmt => {
                c.expr(st.data.if_stmt.cond);
                c.block(st.data.if_stmt.then_body);
                if (st.data.if_stmt.else_body) |eb| c.block(eb);
            },
            .while_stmt => {
                c.expr(st.data.while_stmt.cond);
                c.block(st.data.while_stmt.body);
            },
            .for_stmt => {
                c.expr(st.data.for_stmt.iter);
                c.block(st.data.for_stmt.body);
            },
            else => {},
        }
    }

    fn expr(c: *Ctx, e: *Node) void {
        switch (e.kind) {
            .binary_op => {
                c.expr(e.data.binary_op.left);
                c.expr(e.data.binary_op.right);
            },
            .unary_op => c.expr(e.data.unary_op.operand),
            .chained_cmp => for (e.data.chained_cmp.operands) |o| c.expr(o),
            .if_expr => {
                c.expr(e.data.if_expr.cond);
                c.expr(e.data.if_expr.then_val);
                c.expr(e.data.if_expr.else_val);
            },
            .index => {
                c.expr(e.data.index.target);
                c.expr(e.data.index.index);
            },
            .member => c.expr(e.data.member.target),
            .call => {
                for (e.data.call.args) |a| c.expr(a);
                c.tryInline(e);
            },
            else => {},
        }
    }

    fn tryInline(c: *Ctx, e: *Node) void {
        const call = e.data.call;
        if (call.callee.kind != .identifier) return;
        if (call.kwargs.len != 0 or call.star_args != null or call.star_kwargs != null) return;
        // The monomorphizer left the specialization's name on the call
        // (`zy_eval_a_int_int`): its own body, typed for these arguments.
        const mangled = call.callee.data.identifier.name;
        const inst = blk: {
            if (c.self.m.instanceNamed(mangled)) |inst| break :blk inst;
            return;
        };
        const name = inst.base_name;
        const fd_node = c.self.m.funcs.get(name) orelse return;
        const fd = fd_node.data.function_def;
        // (A call to an `async def` is a coroutine, never its value.)
        if (fd.decorators.len != 0 or fd.is_generator or fd.is_async or fd.return_annot != null) return;
        if (fd.params.len != call.args.len) return;
        for (fd.params) |p| {
            if (p.type_annot != null or p.is_vararg or p.is_kwarg) return;
        }
        const body_expr = singleReturn(c.self.arena, inst.body) orelse return;
        for (call.args) |a| switch (a.kind) {
            .identifier, .int_literal, .float_literal, .bool_literal, .string_literal, .none_literal => {},
            else => return,
        };
        if (!onlyParams(body_expr, fd.params, name)) return;
        // What a traceback needs if the copy raises: the frames of the
        // functions it came from (each copied node remembers them).
        const fname = codegen.Codegen.displayName(name);
        // (The file of the body the copy comes from: its def's node may be a
        // copy made by an earlier pass, of the program's file.)
        const ffile: []const u8 = if (body_expr.file != e.file) (ast.fileOf(body_expr) orelse "") else "";
        const copy = substituteTracked(c.self, body_expr, fd.params, call.args, .{ .name = fname, .file = ffile, .call_line = @intCast(e.line) }) catch |err| {
            c.err = err;
            return;
        };
        // El nodo de la llamada pasa a ser la expresión: quien lo apunta (el
        // valor de una asignación, un operando) no se entera del cambio. La
        // línea es la del cuerpo, que es la que diría Python si lanza.
        e.* = copy.*;
        // (Its frames go with it: the node in the tree is `e` now.)
        if (c.self.inline_chains.get(copy)) |ch| c.self.inline_chains.put(c.self.arena, e, ch) catch |err| {
            c.err = err;
        };
    }
};

/// El `return <expr>` de una función que no hace nada más (se admite un
/// docstring delante), o una asignación local temporal única seguida de
/// `return <expr>` donde ese local aparece una vez (`t = e1; return e2`).
fn singleReturn(a: std.mem.Allocator, body: []*Node) ?*Node {
    var rest = body;
    if (rest.len >= 2 and rest[0].kind == .expr_stmt and rest[0].data.expr_stmt.expr.kind == .string_literal) rest = rest[1..];
    if (rest.len == 1 and rest[0].kind == .return_stmt) return rest[0].data.return_stmt.value;
    if (rest.len == 2 and rest[0].kind == .assign and rest[1].kind == .return_stmt) {
        const asn = rest[0].data.assign;
        const ret_v = rest[1].data.return_stmt.value orelse return null;
        if (asn.target_node != null or asn.extra_targets.len != 0 or asn.target.len == 0) return null;
        if (countIdRefs(ret_v, asn.target) != 1) return null;
        const p = [_]ast.Param{.{ .name = asn.target }};
        var av = [_]*Node{asn.value};
        return substitute(a, ret_v, &p, &av) catch null;
    }
    return null;
}

fn countIdRefs(e: *Node, name: []const u8) usize {
    return switch (e.kind) {
        .identifier => if (std.mem.eql(u8, e.data.identifier.name, name)) 1 else 0,
        .binary_op => countIdRefs(e.data.binary_op.left, name) + countIdRefs(e.data.binary_op.right, name),
        .unary_op => countIdRefs(e.data.unary_op.operand, name),
        .if_expr => countIdRefs(e.data.if_expr.cond, name) + countIdRefs(e.data.if_expr.then_val, name) + countIdRefs(e.data.if_expr.else_val, name),
        .chained_cmp => blk: {
            var n: usize = 0;
            for (e.data.chained_cmp.operands) |o| n += countIdRefs(o, name);
            break :blk n;
        },
        else => 2,
    };
}

/// La expresión solo nombra parámetros, literales, operadores e índices: nada
/// que en el llamante pudiera significar otra cosa (un global tapado por una
/// local del llamante) ni una llamada a la propia función.
fn onlyParams(e: *Node, params: []const ast.Param, self_name: []const u8) bool {
    return switch (e.kind) {
        .identifier => blk: {
            for (params) |p| {
                if (std.mem.eql(u8, p.name, e.data.identifier.name)) break :blk true;
            }
            break :blk false;
        },
        .int_literal, .float_literal, .bool_literal, .string_literal, .none_literal => true,
        .binary_op => onlyParams(e.data.binary_op.left, params, self_name) and onlyParams(e.data.binary_op.right, params, self_name),
        .unary_op => onlyParams(e.data.unary_op.operand, params, self_name),
        .chained_cmp => blk: {
            for (e.data.chained_cmp.operands) |o| {
                if (!onlyParams(o, params, self_name)) break :blk false;
            }
            break :blk true;
        },
        .if_expr => onlyParams(e.data.if_expr.cond, params, self_name) and
            onlyParams(e.data.if_expr.then_val, params, self_name) and
            onlyParams(e.data.if_expr.else_val, params, self_name),
        // (An index may raise IndexError/KeyError: the function keeps its
        // call, and its frame, for the traceback.)
        .index => false,
        else => false,
    };
}

/// Copia profunda de `e` con cada parámetro sustituido por (una copia de) su
/// argumento.
fn substitute(a: std.mem.Allocator, e: *Node, params: []const ast.Param, args: []*Node) !*Node {
    if (e.kind == .identifier) {
        for (params, 0..) |p, i| {
            if (std.mem.eql(u8, p.name, e.data.identifier.name)) {
                const n = try a.create(Node);
                n.* = args[i].*;
                return n;
            }
        }
    }
    const n = try a.create(Node);
    n.* = e.*;
    switch (e.kind) {
        .binary_op => {
            n.data.binary_op.left = try substitute(a, e.data.binary_op.left, params, args);
            n.data.binary_op.right = try substitute(a, e.data.binary_op.right, params, args);
        },
        .unary_op => n.data.unary_op.operand = try substitute(a, e.data.unary_op.operand, params, args),
        .chained_cmp => {
            const ops = try a.alloc(*Node, e.data.chained_cmp.operands.len);
            for (e.data.chained_cmp.operands, 0..) |o, i| ops[i] = try substitute(a, o, params, args);
            n.data.chained_cmp.operands = ops;
        },
        .if_expr => {
            n.data.if_expr.cond = try substitute(a, e.data.if_expr.cond, params, args);
            n.data.if_expr.then_val = try substitute(a, e.data.if_expr.then_val, params, args);
            n.data.if_expr.else_val = try substitute(a, e.data.if_expr.else_val, params, args);
        },
        .index => {
            n.data.index.target = try substitute(a, e.data.index.target, params, args);
            n.data.index.index = try substitute(a, e.data.index.index, params, args);
        },
        else => {},
    }
    return n;
}


pub const InlFrame = struct { name: []const u8, file: []const u8, line: u32 };
/// The frames of the inlined functions a copied node comes from (outermost
/// first), and the line of the call in the function it now is in.
pub const InlChain = struct { frames: []const InlFrame, caller_line: u32 };

const Origin = struct { name: []const u8, file: []const u8, call_line: u32 };

/// `substitute`, recording each copied node's chain in `self.inline_chains`.
fn substituteTracked(self: *Codegen, e: *Node, params: []const ast.Param, args: []*Node, o: Origin) !*Node {
    const copy = try substitute(self.arena, e, params, args);
    try track(self, e, copy, params, o);
    return copy;
}

fn track(self: *Codegen, orig: *Node, copy: *Node, params: []const ast.Param, o: Origin) !void {
    // A parameter replaced by an argument is the caller's node: no chain.
    if (orig.kind == .identifier) for (params) |p| {
        if (std.mem.eql(u8, p.name, orig.data.identifier.name)) return;
    };
    const old = self.inline_chains.get(orig);
    const here: u32 = if (old) |oc| oc.caller_line else @intCast(orig.line);
    const n_old = if (old) |oc| oc.frames.len else 0;
    const frames = try self.arena.alloc(InlFrame, 1 + n_old);
    frames[0] = .{ .name = o.name, .file = o.file, .line = here };
    if (old) |oc| @memcpy(frames[1..], oc.frames);
    try self.inline_chains.put(self.arena, copy, .{ .frames = frames, .caller_line = o.call_line });
    switch (orig.kind) {
        .binary_op => {
            try track(self, orig.data.binary_op.left, copy.data.binary_op.left, params, o);
            try track(self, orig.data.binary_op.right, copy.data.binary_op.right, params, o);
        },
        .unary_op => try track(self, orig.data.unary_op.operand, copy.data.unary_op.operand, params, o),
        .chained_cmp => for (orig.data.chained_cmp.operands, copy.data.chained_cmp.operands) |x, y| try track(self, x, y, params, o),
        .if_expr => {
            try track(self, orig.data.if_expr.cond, copy.data.if_expr.cond, params, o);
            try track(self, orig.data.if_expr.then_val, copy.data.if_expr.then_val, params, o);
            try track(self, orig.data.if_expr.else_val, copy.data.if_expr.else_val, params, o);
        },
        .index => {
            try track(self, orig.data.index.target, copy.data.index.target, params, o);
            try track(self, orig.data.index.index, copy.data.index.index, params, o);
        },
        else => {},
    }
}
