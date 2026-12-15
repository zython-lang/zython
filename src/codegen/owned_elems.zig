// Listas de cadenas que son dueñas de sus elementos.
//
// `owned.zig` suelta el valor viejo de un campo al pisarlo, pero no los
// elementos de un contenedor. Y hay un patrón de caché muy común:
//
//     if self.last[i] != decl:
//         self.last[i] = decl        # la cadena anterior queda inalcanzable
//
// Un campo `C.f` de tipo `list[str]` es dueño de sus elementos cuando:
//   1. todo lo que entra en él es una cadena recién construida, un literal (que
//      se reconoce al soltar y no se toca, ver `__zy_free_str_owned`) o una
//      local nacida fresca que no se guarda en ningún otro sitio;
//   2. lo que se lee de él solo se usa de paso: comparar un elemento, `len`;
//   3. la lista en sí no sale del objeto.
// Entonces pisar `x.f[i] = v` suelta el elemento anterior. Como en el resto del
// compilador, la lista de lo permitido es corta y cualquier otra aparición del
// campo lo descalifica.
const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const codegen = @import("mod.zig");
const stmts = @import("stmt.zig");

const Node = ast.Node;
const Type = types.Type;
const Codegen = codegen.Codegen;

pub fn compute(self: *Codegen, program: *Node, out: *std.StringHashMap(void)) !void {
    var cand = std.StringHashMap(void).init(self.arena);
    var cit = self.m.class_fields.iterator();
    while (cit.next()) |ce| {
        var fit = ce.value_ptr.*.iterator();
        while (fit.next()) |fe| {
            const t = fe.value_ptr.*;
            if (t.kind == .list and t.elem != null and t.elem.?.kind == .string) {
                try cand.put(try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ ce.key_ptr.*, fe.key_ptr.* }), {});
            }
        }
    }
    if (cand.count() == 0) return;

    var w = Walk{ .self = self, .cand = &cand };
    var ii: usize = 0;
    while (ii < self.m.instances.items.len) : (ii += 1) {
        const inst = self.m.instances.items[ii];
        w.body = inst.body;
        w.block(inst.body);
    }
    var mi_i: usize = 0;
    while (mi_i < self.m.methods.items.len) : (mi_i += 1) {
        const mi = self.m.methods.items[mi_i];
        w.body = mi.body;
        w.block(mi.body);
    }
    w.body = program.data.program.body;
    w.block(program.data.program.body);
    if (w.poison_all) return;
    var it = cand.keyIterator();
    while (it.next()) |k| try out.put(k.*, {});
}

/// La clave del campo si `e` es `algo.f` sobre un candidato.
pub fn fieldKey(self: *Codegen, e: *Node) ?[]const u8 {
    if (e.kind != .member) return null;
    var t = self.typeOf(e.data.member.target) orelse return null;
    if (t.kind == .optional) t = t.elem orelse return null;
    if (t.kind != .instance or t.is_class_ref) return null;
    return std.fmt.allocPrint(self.arena, "{s}.{s}", .{ t.class_name, e.data.member.name }) catch null;
}

/// ¿Es la lista local `name` (de cadenas) dueña de sus elementos dentro de
/// `body`? Las mismas reglas que para un campo, con el nombre en vez del
/// campo. Entonces, al soltar la lista, se sueltan también sus cadenas.
pub fn localOwnsElems(self: *Codegen, body: []*Node, name: []const u8) bool {
    var cand = std.StringHashMap(void).init(self.arena);
    cand.put(name, {}) catch return false;
    var w = Walk{ .self = self, .cand = &cand, .body = body, .local = name };
    w.block(body);
    return !w.poison_all and cand.contains(name);
}

const Walk = struct {
    self: *Codegen,
    cand: *std.StringHashMap(void),
    /// Cuerpo de la función que se recorre: para mirar si una local que se
    /// guarda en la lista escapa a otro sitio.
    body: []*Node = &.{},
    poison_all: bool = false,
    /// Modo lista local: el nombre de la variable en vez de campos.
    local: ?[]const u8 = null,

    fn candKey(w: *Walk, e: *Node) ?[]const u8 {
        if (w.local) |nm| {
            if (e.kind == .identifier and std.mem.eql(u8, e.data.identifier.name, nm) and w.cand.contains(nm)) return nm;
            return null;
        }
        const k = fieldKey(w.self, e) orelse return null;
        return if (w.cand.contains(k)) k else null;
    }

    fn drop(w: *Walk, k: []const u8) void {
        _ = w.cand.remove(k);
    }

    fn block(w: *Walk, body: []*Node) void {
        for (body) |st| w.stmt(st);
    }

    /// ¿Se puede guardar `v` en la lista y soltarlo al pisarlo? `st` es la
    /// sentencia que lo guarda.
    fn storeOk(w: *Walk, v: *Node, st: *Node) bool {
        if (v.kind == .string_literal) return true;
        const t = w.self.typeOf(v) orelse return false;
        if (t.kind != .string) return false;
        if (v.kind == .identifier) {
            const name = v.data.identifier.name;
            // `u = "em" if em else "px"`: una local que solo guarda literales.
            // Soltar un literal no hace nada (`__zy_free_str_owned` lo reconoce).
            if (literalOnlyLocal(w.body, name)) return true;
            if (!stmts.bornFreshStrPub(w.self, w.body, name)) return false;
            // La única salida de la local tiene que ser esta: se mira el
            // cuerpo con esta sentencia neutralizada.
            const saved = st.*;
            st.* = .{ .kind = .pass_stmt, .line = st.line, .col = st.col, .data = .{ .pass_stmt = {} } };
            defer st.* = saved;
            return !stmts.strEscapesBlockPub(w.self, w.body, name);
        }
        return stmts.freshStringPub(w.self, v, t);
    }

    fn stmt(w: *Walk, st: *Node) void {
        if (w.poison_all) return;
        switch (st.kind) {
            .assign => {
                const a = st.data.assign;
                // Modo local: `parts = [...]` (re)crea la lista; cualquier otro
                // valor la haría compartir sus elementos.
                if (w.local) |nm| {
                    if (a.target_node == null and std.mem.eql(u8, a.target, nm)) {
                        if (!literalList(a.value)) w.drop(nm);
                        return;
                    }
                }
                if (a.target_node) |tn| {
                    // `x.f[i] = v`
                    if (tn.kind == .index) {
                        if (w.candKey(tn.data.index.target)) |k| {
                            if (!w.storeOk(a.value, st)) w.drop(k);
                            w.expr(tn.data.index.index);
                            // El valor guardado no es un uso suelto de sí mismo.
                            if (a.value.kind != .identifier) w.expr(a.value);
                            return;
                        }
                    }
                    // `x.f = [...]`: solo una lista vacía o de literales.
                    if (w.candKey(tn)) |k| {
                        if (!literalList(a.value)) w.drop(k);
                        w.expr(tn.data.member.target);
                        return;
                    }
                    w.expr(tn);
                }
                w.expr(a.value);
            },
            .aug_assign => {
                if (st.data.aug_assign.target_node) |tn| w.expr(tn);
                w.expr(st.data.aug_assign.value);
            },
            .expr_stmt => {
                const e = st.data.expr_stmt.expr;
                if (e.kind == .call and e.data.call.callee.kind == .member) {
                    const c = e.data.call;
                    const recv = c.callee.data.member.target;
                    if (w.candKey(recv)) |k| {
                        const m = c.callee.data.member.name;
                        if (std.mem.eql(u8, m, "append") and c.args.len == 1) {
                            if (!w.storeOk(c.args[0], st)) w.drop(k);
                            if (c.args[0].kind != .identifier) w.expr(c.args[0]);
                            return;
                        }
                        // Quitar elementos sin usarlos: se pierden (no se
                        // sueltan), que es seguro.
                        if (std.mem.eql(u8, m, "clear") or std.mem.eql(u8, m, "pop")) {
                            for (c.args) |a| w.expr(a);
                            return;
                        }
                        w.drop(k);
                        return;
                    }
                }
                w.expr(e);
            },
            .return_stmt => if (st.data.return_stmt.value) |v| w.expr(v),
            .if_stmt => {
                w.expr(st.data.if_stmt.cond);
                w.block(st.data.if_stmt.then_body);
                if (st.data.if_stmt.else_body) |eb| w.block(eb);
            },
            .while_stmt => {
                w.expr(st.data.while_stmt.cond);
                w.block(st.data.while_stmt.body);
                if (st.data.while_stmt.orelse_body) |ob| w.block(ob);
            },
            .for_stmt => {
                w.expr(st.data.for_stmt.iter);
                w.block(st.data.for_stmt.body);
                if (st.data.for_stmt.orelse_body) |ob| w.block(ob);
            },
            .try_stmt => {
                const t = st.data.try_stmt;
                w.block(t.body);
                for (t.handlers) |h| w.block(h.body);
                if (t.orelse_body) |b| w.block(b);
                if (t.finally_body) |b| w.block(b);
                if (t.handlers.len == 0) if (t.except_body) |b| w.block(b);
            },
            .with_stmt => {
                for (st.data.with_stmt.items) |it| w.expr(it.expr);
                w.block(st.data.with_stmt.body);
            },
            .assert_stmt => {
                w.expr(st.data.assert_stmt.cond);
                if (st.data.assert_stmt.msg) |m| w.expr(m);
            },
            .raise_stmt => if (st.data.raise_stmt.value) |v| w.expr(v),
            .tuple_unpack => w.expr(st.data.tuple_unpack.value),
            .match_stmt => {
                w.expr(st.data.match_stmt.subject);
                for (st.data.match_stmt.cases) |c| {
                    if (c.guard) |g| w.expr(g);
                    w.block(c.body);
                }
            },
            .del_stmt => w.expr(st.data.del_stmt.target),
            .pass_stmt, .break_stmt, .continue_stmt, .import_stmt, .global_stmt,
            .nonlocal_stmt, .function_def, .class_def,
            => {},
            else => w.poison_all = true,
        }
    }

    /// Un operando de comparación: `x.f[i]` se lee y se suelta ahí mismo.
    fn operand(w: *Walk, e: *Node) void {
        if (e.kind == .index and w.candKey(e.data.index.target) != null) {
            w.expr(e.data.index.index);
            return;
        }
        w.expr(e);
    }

    fn expr(w: *Walk, e: *Node) void {
        if (w.poison_all) return;
        if (w.candKey(e)) |k| {
            // Cualquier aparición que no sea una de las permitidas.
            w.drop(k);
            return;
        }
        switch (e.kind) {
            .identifier, .int_literal, .float_literal, .string_literal, .bool_literal,
            .none_literal, .ellipsis_literal,
            => {},
            .member => w.expr(e.data.member.target),
            .binary_op => {
                const b = e.data.binary_op;
                switch (b.op) {
                    .eq, .neq, .lt, .gt, .le, .ge => {
                        w.operand(b.left);
                        w.operand(b.right);
                    },
                    else => {
                        w.expr(b.left);
                        w.expr(b.right);
                    },
                }
            },
            .chained_cmp => for (e.data.chained_cmp.operands) |o| w.operand(o),
            .unary_op => w.expr(e.data.unary_op.operand),
            .call => {
                const c = e.data.call;
                // `len(x.f)`
                if (c.callee.kind == .identifier and std.mem.eql(u8, c.callee.data.identifier.name, "len") and
                    c.args.len == 1 and w.candKey(c.args[0]) != null) return;
                // `sep.join(xs)` copia los elementos a una cadena nueva.
                if (c.callee.kind == .member and std.mem.eql(u8, c.callee.data.member.name, "join") and
                    c.args.len == 1 and w.candKey(c.args[0]) != null)
                {
                    w.expr(c.callee.data.member.target);
                    return;
                }
                // `print(x.f[i])` solo lee el elemento.
                if (c.callee.kind == .identifier and std.mem.eql(u8, c.callee.data.identifier.name, "print")) {
                    for (c.args) |a| {
                        // La lista entera también: se imprime y ya.
                        if (w.candKey(a) != null) continue;
                        w.operand(a);
                    }
                    for (c.kwargs) |kw| w.expr(kw.value);
                    return;
                }
                w.expr(c.callee);
                for (c.args) |a| w.expr(a);
                for (c.kwargs) |kw| w.expr(kw.value);
                if (c.star_args) |s| w.expr(s);
                if (c.star_kwargs) |s| w.expr(s);
            },
            .index => {
                w.expr(e.data.index.target);
                w.expr(e.data.index.index);
            },
            .slice => {
                const s = e.data.slice;
                w.expr(s.target);
                if (s.lower) |x| w.expr(x);
                if (s.upper) |x| w.expr(x);
                if (s.step) |x| w.expr(x);
            },
            .list => for (e.data.list.elements) |x| w.expr(x),
            .tuple => for (e.data.tuple.elements) |x| w.expr(x),
            .set => for (e.data.set.elements) |x| w.expr(x),
            .dict => for (e.data.dict.entries) |en| {
                w.expr(en.key);
                w.expr(en.value);
            },
            .list_comp, .set_comp => {
                const c = if (e.kind == .list_comp) e.data.list_comp else e.data.set_comp;
                w.expr(c.element);
                for (c.clauses) |cl| {
                    w.expr(cl.iter);
                    if (cl.cond) |x| w.expr(x);
                }
            },
            .dict_comp => {
                const c = e.data.dict_comp;
                w.expr(c.key);
                w.expr(c.value);
                for (c.clauses) |cl| {
                    w.expr(cl.iter);
                    if (cl.cond) |x| w.expr(x);
                }
            },
            .lambda_expr => w.expr(e.data.lambda_expr.body),
            .fstring => for (e.data.fstring.parts) |p| w.expr(p),
            .yield_expr => if (e.data.yield_expr.value) |v| w.expr(v),
            .if_expr => {
                w.expr(e.data.if_expr.cond);
                w.expr(e.data.if_expr.then_val);
                w.expr(e.data.if_expr.else_val);
            },
            .walrus_expr => w.expr(e.data.walrus_expr.value),
            .star_expr => w.expr(e.data.star_expr.value),
            else => w.poison_all = true,
        }
    }
};

/// Toda asignación a `name` en `body` (a cualquier profundidad) es un literal
/// de texto o un `a if c else b` de literales, y hay al menos una.
fn literalOnlyLocal(body: []*Node, name: []const u8) bool {
    var seen = false;
    return literalAssigns(body, name, &seen) and seen;
}

fn literalAssigns(body: []*Node, name: []const u8, seen: *bool) bool {
    for (body) |st| switch (st.kind) {
        .assign => {
            const a = st.data.assign;
            if (a.target_node != null or !std.mem.eql(u8, a.target, name)) continue;
            if (!isLiteralStr(a.value)) return false;
            seen.* = true;
        },
        .aug_assign => if (st.data.aug_assign.target_node == null and std.mem.eql(u8, st.data.aug_assign.target, name)) return false,
        .if_stmt => {
            if (!literalAssigns(st.data.if_stmt.then_body, name, seen)) return false;
            if (st.data.if_stmt.else_body) |eb| if (!literalAssigns(eb, name, seen)) return false;
        },
        .while_stmt => if (!literalAssigns(st.data.while_stmt.body, name, seen)) return false,
        .for_stmt => {
            if (std.mem.eql(u8, st.data.for_stmt.var_name, name)) return false;
            if (!literalAssigns(st.data.for_stmt.body, name, seen)) return false;
        },
        .try_stmt, .with_stmt, .match_stmt, .tuple_unpack => return false,
        else => {},
    };
    return true;
}

fn isLiteralStr(e: *Node) bool {
    return switch (e.kind) {
        .string_literal => true,
        .if_expr => isLiteralStr(e.data.if_expr.then_val) and isLiteralStr(e.data.if_expr.else_val),
        else => false,
    };
}

fn literalList(e: *Node) bool {
    if (e.kind != .list) return false;
    for (e.data.list.elements) |x| if (x.kind != .string_literal) return false;
    return true;
}
