// Clases por valor.
//
// En Python todo objeto es una referencia, y por eso Zython representa cada
// instancia como un puntero a un objeto en el montón. Para una clase que nunca
// cambia después de construirse —un `Color`, un `Vec2`, un `Rect`— esa
// referencia no se puede observar: dos nombres que apuntan al mismo objeto o a
// dos copias iguales se comportan igual si nadie modifica el objeto ni mira su
// identidad. Esas clases se emiten como `struct` por valor, como los `struct`
// de Swift o de Mojo: sin reserva en el montón, sin nada que liberar (ni que
// fugar) y con los campos en registros.
//
// Una clase es por valor solo si se cumple todo esto, mirado en **cada**
// especialización (el mismo cuerpo puede recibir un `Color` en una y un `Vec`
// en otra):
//   - Sin herencia en ninguna dirección, no es una excepción ni tiene layout de C.
//   - Sus campos solo se asignan en su `__init__`, y solo a través de `self`.
//   - En `__init__`, `self` no se usa para otra cosa que leer o escribir sus
//     campos y llamar a sus métodos: pasarlo o guardarlo dejaría ver un objeto
//     a medio construir.
//   - Nadie mira su identidad: no hay `is` entre objetos, ni `id()`, ni `==`
//     sin `__eq__` propio (en Python compara identidad), ni hash por identidad
//     (clave de dict o elemento de set sin `__hash__`).
//   - No se contiene a sí misma y tiene pocos campos (se copia al pasarla).
// Si aparece un nodo que el recorrido no conoce, no se arriesga: ninguna clase
// es por valor.
const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const codegen = @import("mod.zig");

const Node = ast.Node;
const Type = types.Type;
const Codegen = codegen.Codegen;

const max_fields: usize = 8;

pub fn compute(self: *Codegen, program: *Node, out: *std.StringHashMap(void)) !void {
    var cand = std.StringHashMap(void).init(self.arena);
    var cit = self.m.classes.iterator();
    while (cit.next()) |e| {
        if (classEligible(self, e.key_ptr.*, e.value_ptr.*)) try cand.put(e.key_ptr.*, {});
    }
    if (cand.count() == 0) return;
    // An object that may be held as a dynamic value: one object however it
    // is reached (`id(x._obj)` of weakref.ref, `is` on dynamic values).
    {
        var bit = self.m.boxed_classes.keyIterator();
        while (bit.next()) |k| _ = cand.remove(k.*);
    }
    // A class subject to dynamic class/instance attribute mutation must keep
    // heap pointer identity so `self` inside dynamically patched methods is the
    // exact same object and mutations persist.
    {
        var drop_mut = std.ArrayList([]const u8).empty;
        var kit = cand.keyIterator();
        while (kit.next()) |k| if (self.m.isClassMutated(k.*)) try drop_mut.append(self.arena, k.*);
        for (drop_mut.items) |k| _ = cand.remove(k);
    }
    // A field holding a closure (which may capture `self`): by pointer, or
    // the struct would contain itself.
    {
        var drop = std.ArrayList([]const u8).empty;
        var kit = cand.keyIterator();
        while (kit.next()) |k| if (self.m.class_fields.get(k.*)) |fm| {
            var fit = fm.valueIterator();
            while (fit.next()) |ft| if (ft.*.kind == .closure) {
                try drop.append(self.arena, k.*);
                break;
            };
        };
        for (drop.items) |k| _ = cand.remove(k);
    }

    // Hash por identidad: una clave de dict o un elemento de set de la clase.
    for (self.store.types.items) |t| {
        switch (t.kind) {
            .dict => if (t.key) |k| dropIfIdentityHashed(self, &cand, k),
            .set => if (t.elem) |el| dropIfIdentityHashed(self, &cand, el),
            else => {},
        }
    }

    var w = Walk{ .self = self, .cand = &cand };
    var ii: usize = 0;
    while (ii < self.m.instances.items.len) : (ii += 1) {
        const inst = self.m.instances.items[ii];
        w.init_of = null;
        w.block(inst.body);
    }
    var mi_i: usize = 0;
    while (mi_i < self.m.methods.items.len) : (mi_i += 1) {
        const mi = self.m.methods.items[mi_i];
        w.init_of = if (std.mem.eql(u8, mi.method_name, "__init__")) mi.class_name else null;
        w.block(mi.body);
    }
    w.init_of = null;
    w.block(program.data.program.body);
    if (w.poison_all) return;

    var it = cand.keyIterator();
    while (it.next()) |k| try out.put(k.*, {});
}

fn classEligible(self: *Codegen, name: []const u8, node: *Node) bool {
    const cd = node.data.class_def;
    if (cd.base != null or cd.bases.len != 0 or cd.decorators.len != 0) return false;
    // Immutable slotted classes qualify as value classes unless they opt into
    // a dynamic `__dict__` or `__weakref__` slot (or have empty slots).
    if (cd.slots) |sl| {
        if (sl.len == 0) return false;
        for (sl) |s| {
            if (std.mem.eql(u8, s, "__dict__") or std.mem.eql(u8, s, "__weakref__")) return false;
        }
    }
    if (std.mem.startsWith(u8, name, "__Zy")) return false;
    // `__new__` decides identity (a singleton, a cache): a heap object.
    for (cd.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, "zy__new")) return false;
    // Nadie hereda de ella.
    var it = self.m.classes.iterator();
    while (it.next()) |e| {
        const other = e.value_ptr.*.data.class_def;
        if (other.base) |b| if (std.mem.eql(u8, b, name)) return false;
        for (other.bases) |b| if (std.mem.eql(u8, b, name)) return false;
    }
    // Una clase con layout de C cruza la frontera como la describe su
    // declaración; y una excepción tiene identidad (se lanza, se captura).
    for (cd.class_attrs) |a| {
        if (a.kind == .expr_stmt and a.data.expr_stmt.expr.kind == .string_literal and
            std.mem.indexOf(u8, a.data.expr_stmt.expr.data.string_literal.value, "clayout") != null) return false;
    }
    if (self.m.class_fields.get(name)) |fm| {
        if (fm.contains("__zy_msg")) return false;
        if (fm.count() > max_fields) return false;
        var fit = fm.iterator();
        while (fit.next()) |f| {
            if (cd.slots) |sl| {
                var in_sl = false;
                for (sl) |s| if (std.mem.eql(u8, s, f.key_ptr.*)) {
                    in_sl = true;
                    break;
                };
                if (!in_sl) return false;
            }
            if (typeMentions(f.value_ptr.*, name)) return false;
            // Un campo que cambia por dentro (una lista, un iterador que
            // avanza): en una copia, el cambio se perdería.
            switch (f.value_ptr.*.kind) {
                .list, .dict, .set, .generator, .bytearray, .dynamic => return false,
                else => {},
            }
        }
    } else return false;
    for (cd.methods) |m| {
        const mname = m.data.function_def.name;
        if (std.mem.eql(u8, mname, "__del__") or std.mem.eql(u8, mname, "__setattr__") or
            std.mem.eql(u8, mname, "__delattr__")) return false;
    }
    return true;
}

/// El campo contiene la propia clase (directo u opcional): por valor sería un
/// struct infinito. Dentro de una colección no, que es una referencia.
fn typeMentions(t: *Type, name: []const u8) bool {
    return switch (t.kind) {
        .instance => std.mem.eql(u8, t.class_name, name),
        .optional => if (t.elem) |e| typeMentions(e, name) else false,
        .tuple => blk: {
            for (t.tuple_elems) |e| if (typeMentions(e, name)) break :blk true;
            break :blk false;
        },
        else => false,
    };
}

fn classOf(t: ?*Type) ?[]const u8 {
    var ty = t orelse return null;
    if (ty.kind == .optional) ty = ty.elem orelse return null;
    if (ty.kind != .instance or ty.is_class_ref) return null;
    return ty.class_name;
}

fn dropIfIdentityHashed(self: *Codegen, cand: *std.StringHashMap(void), t: *Type) void {
    const cn = classOf(t) orelse return;
    if (self.m.classMethod(cn, "__hash__") != null and self.m.classMethod(cn, "__eq__") != null) return;
    _ = cand.remove(cn);
}

const Walk = struct {
    self: *Codegen,
    cand: *std.StringHashMap(void),
    /// Clase cuyo `__init__` se está recorriendo.
    init_of: ?[]const u8 = null,
    /// Inside a function or class nested in the body walked: what it does
    /// runs later (a closure), not while `__init__` builds the object.
    in_nested: bool = false,
    poison_all: bool = false,

    fn drop(w: *Walk, t: ?*Type) void {
        const cn = classOf(t) orelse return;
        _ = w.cand.remove(cn);
    }

    /// Shown as text (`print(x)`, `repr(x)`, `f"{x}"`): an object whose
    /// class has no `__repr__` (nor `__str__`, as a string) shows its address,
    /// its identity. Inside a container, its elements by their repr.
    fn shown(w: *Walk, t: ?*Type, as_str: bool) void {
        const ty = t orelse return;
        switch (ty.kind) {
            .instance => if (!ty.is_class_ref and w.cand.contains(ty.class_name)) {
                const cn = ty.class_name;
                if (w.self.m.classMethod(cn, "__repr__") == null and (!as_str or w.self.m.classMethod(cn, "__str__") == null)) _ = w.cand.remove(cn);
            },
            .optional, .list, .set => w.shown(ty.elem, false),
            .dict => {
                w.shown(ty.key, false);
                w.shown(ty.elem, false);
            },
            .tuple => for (ty.tuple_elems) |e| w.shown(e, false),
            else => {},
        }
    }

    fn block(w: *Walk, body: []*Node) void {
        for (body) |st| w.node(st);
    }

    fn opt(w: *Walk, n: ?*Node) void {
        if (n) |x| w.node(x);
    }

    /// Escritura en `target`: un campo de una clase candidata solo se puede
    /// escribir desde su `__init__` y a través de `self`.
    fn write(w: *Walk, target: *Node) void {
        if (target.kind == .member) {
            const owner = target.data.member.target;
            if (classOf(w.self.typeOf(owner))) |cn| {
                const ok = if (w.init_of) |ic|
                    !w.in_nested and std.mem.eql(u8, ic, cn) and owner.kind == .identifier and
                        std.mem.eql(u8, owner.data.identifier.name, "self")
                else
                    false;
                if (!ok) _ = w.cand.remove(cn);
            }
            // El dueño se lee, pero no como un uso suelto de `self`.
            if (owner.kind != .identifier) w.node(owner);
            return;
        }
        w.node(target);
    }

    fn node(w: *Walk, n: *Node) void {
        if (w.poison_all) return;
        switch (n.kind) {
            // Hojas.
            .int_literal, .float_literal, .string_literal, .bool_literal, .none_literal,
            .ellipsis_literal, .import_stmt, .break_stmt, .continue_stmt, .pass_stmt,
            .global_stmt, .nonlocal_stmt,
            => {},
            // A nested def or class: its decorators and defaults run here,
            // its body later, where it may store into the objects it
            // reaches (`self.n += i` in a closure of a method).
            .function_def => {
                const fd = n.data.function_def;
                for (fd.decorators) |d| w.node(d);
                for (fd.params) |p| w.opt(p.default);
                const saved = w.in_nested;
                w.in_nested = true;
                defer w.in_nested = saved;
                w.block(fd.body);
            },
            .class_def => {
                const cd = n.data.class_def;
                for (cd.decorators) |d| w.node(d);
                const saved = w.in_nested;
                w.in_nested = true;
                defer w.in_nested = saved;
                w.block(cd.class_attrs);
                w.block(cd.methods);
            },
            .identifier => {
                // Un `self` suelto dentro de `__init__` deja escapar el objeto a
                // medio construir (lo guarda, lo pasa, lo devuelve).
                if (w.init_of) |ic| {
                    if (std.mem.eql(u8, n.data.identifier.name, "self")) _ = w.cand.remove(ic);
                }
            },
            .member => {
                // `self.x` (leer un campo o tomar un método) no es un uso suelto.
                const t = n.data.member.target;
                if (t.kind == .identifier) return;
                w.node(t);
            },
            .assign => {
                const a = n.data.assign;
                if (a.target_node) |tn| w.write(tn);
                w.node(a.value);
            },
            .aug_assign => {
                const a = n.data.aug_assign;
                if (a.target_node) |tn| w.write(tn);
                w.node(a.value);
            },
            .del_stmt => {
                const t = n.data.del_stmt.target;
                if (t.kind == .member) w.drop(w.self.typeOf(t.data.member.target));
                w.node(t);
            },
            .binary_op => {
                const b = n.data.binary_op;
                w.compare(b.op, b.left, b.right);
                w.node(b.left);
                w.node(b.right);
            },
            .chained_cmp => {
                const c = n.data.chained_cmp;
                for (c.ops, 0..) |op, i| {
                    if (i + 1 < c.operands.len) w.compare(op, c.operands[i], c.operands[i + 1]);
                }
                for (c.operands) |o| w.node(o);
            },
            .unary_op => w.node(n.data.unary_op.operand),
            .call => {
                const c = n.data.call;
                if (c.callee.kind == .identifier) {
                    const nm = c.callee.data.identifier.name;
                    if (std.mem.eql(u8, nm, "id") or std.mem.eql(u8, nm, "setattr") or std.mem.eql(u8, nm, "__zy_rawsetattr") or std.mem.eql(u8, nm, "__zy_dictsetattr") or
                        std.mem.eql(u8, nm, "delattr") or std.mem.eql(u8, nm, "vars"))
                    {
                        for (c.args) |a| w.drop(w.self.typeOf(a));
                    }
                    // An object's own attributes (a non-data descriptor's or
                    // a `cached_property`'s value, desugar): kept by its
                    // identity, a heap object's.
                    if ((std.mem.eql(u8, nm, "__zy_own_or") or std.mem.eql(u8, nm, "__zy_own_keep") or std.mem.eql(u8, nm, "__zy_dictdelattr")) and c.args.len > 0)
                        w.drop(w.self.typeOf(c.args[0]));
                    // `object.__new__(C)`: an object no `__init__` built,
                    // its fields unset until stored (a heap object).
                    if (std.mem.eql(u8, nm, "__zy_rawnew")) {
                        w.drop(w.self.typeOf(n));
                        // Of a class held as a value: any class built from one.
                        if (w.self.typeOf(n)) |t| if (t.kind == .dynamic) for (w.self.m.instances.items) |inst| if (std.mem.startsWith(u8, inst.base_name, "__zy_ctor_")) {
                            _ = w.cand.remove(inst.base_name["__zy_ctor_".len..]);
                        };
                    }
                    const as_str = std.mem.eql(u8, nm, "print") or std.mem.eql(u8, nm, "str") or std.mem.eql(u8, nm, "format");
                    if (as_str or std.mem.eql(u8, nm, "repr") or std.mem.eql(u8, nm, "ascii")) {
                        for (c.args) |a| w.shown(w.self.typeOf(a), as_str);
                    }
                    if (std.mem.eql(u8, nm, "hash")) {
                        for (c.args) |a| if (classOf(w.self.typeOf(a))) |cn| {
                            if (w.self.m.classMethod(cn, "__hash__") == null) _ = w.cand.remove(cn);
                        };
                    }
                }
                // `object.__eq__(o, p)`, `object.__hash__(o)`... (also what
                // `o.__eq__(p)` inherited from `object` becomes): by identity.
                if (c.callee.kind == .member and c.callee.data.member.target.kind == .identifier and
                    std.mem.eql(u8, c.callee.data.member.target.data.identifier.name, "object"))
                {
                    for (c.args) |a| w.drop(w.self.typeOf(a));
                }
                // `self.metodo(...)` en `__init__`: el receptor no es un uso suelto.
                if (c.callee.kind == .member) {
                    const t = c.callee.data.member.target;
                    if (t.kind != .identifier) w.node(t);
                } else w.node(c.callee);
                for (c.args) |a| w.node(a);
                for (c.kwargs) |kw| w.node(kw.value);
                w.opt(c.star_args);
                w.opt(c.star_kwargs);
            },
            .index => {
                w.node(n.data.index.target);
                w.node(n.data.index.index);
            },
            .slice => {
                const s = n.data.slice;
                w.node(s.target);
                w.opt(s.lower);
                w.opt(s.upper);
                w.opt(s.step);
            },
            .list => for (n.data.list.elements) |x| w.node(x),
            .tuple => for (n.data.tuple.elements) |x| w.node(x),
            .set => for (n.data.set.elements) |x| w.node(x),
            .dict => for (n.data.dict.entries) |en| {
                w.node(en.key);
                w.node(en.value);
            },
            .list_comp, .set_comp => {
                const c = if (n.kind == .list_comp) n.data.list_comp else n.data.set_comp;
                w.node(c.element);
                for (c.clauses) |cl| {
                    w.node(cl.iter);
                    w.opt(cl.cond);
                }
            },
            .dict_comp => {
                const c = n.data.dict_comp;
                w.node(c.key);
                w.node(c.value);
                for (c.clauses) |cl| {
                    w.node(cl.iter);
                    w.opt(cl.cond);
                }
            },
            .lambda_expr => w.node(n.data.lambda_expr.body),
            .fstring => for (n.data.fstring.parts, 0..) |p, i| {
                if (i % 2 == 1) w.shown(w.self.typeOf(p), true);
                w.node(p);
            },
            .yield_expr => w.opt(n.data.yield_expr.value),
            .if_expr => {
                const ie = n.data.if_expr;
                w.node(ie.cond);
                w.node(ie.then_val);
                w.node(ie.else_val);
            },
            .walrus_expr => w.node(n.data.walrus_expr.value),
            .star_expr => w.node(n.data.star_expr.value),
            .expr_stmt => w.node(n.data.expr_stmt.expr),
            .return_stmt => w.opt(n.data.return_stmt.value),
            .assert_stmt => {
                w.node(n.data.assert_stmt.cond);
                w.opt(n.data.assert_stmt.msg);
            },
            .raise_stmt => {
                w.opt(n.data.raise_stmt.value);
                w.opt(n.data.raise_stmt.cause);
            },
            .tuple_unpack => w.node(n.data.tuple_unpack.value),
            .if_stmt => {
                const f = n.data.if_stmt;
                w.node(f.cond);
                w.block(f.then_body);
                if (f.else_body) |eb| w.block(eb);
            },
            .while_stmt => {
                const f = n.data.while_stmt;
                w.node(f.cond);
                w.block(f.body);
                if (f.orelse_body) |ob| w.block(ob);
            },
            .for_stmt => {
                const f = n.data.for_stmt;
                w.node(f.iter);
                w.block(f.body);
                if (f.orelse_body) |ob| w.block(ob);
            },
            .with_stmt => {
                for (n.data.with_stmt.items) |it| w.node(it.expr);
                w.block(n.data.with_stmt.body);
            },
            .try_stmt => {
                const t = n.data.try_stmt;
                w.block(t.body);
                for (t.handlers) |h| w.block(h.body);
                if (t.orelse_body) |b| w.block(b);
                if (t.finally_body) |b| w.block(b);
                if (t.handlers.len == 0) if (t.except_body) |b| w.block(b);
            },
            .match_stmt => {
                const m = n.data.match_stmt;
                w.node(m.subject);
                for (m.cases) |c| {
                    w.node(c.pattern);
                    w.opt(c.guard);
                    w.block(c.body);
                }
            },
            else => w.poison_all = true,
        }
    }

    /// `is` entre objetos, o `==` sin `__eq__` propio: comparan identidad.
    fn compare(w: *Walk, op: ast.BinOp, l: *Node, r: *Node) void {
        const is_id = op == .is or op == .is_not;
        const is_eq = op == .eq or op == .neq;
        if (!is_id and !is_eq) return;
        if (is_id and (l.kind == .none_literal or r.kind == .none_literal)) return;
        for ([_]*Node{ l, r }) |side| {
            const cn = classOf(w.self.typeOf(side)) orelse continue;
            if (is_id or w.self.m.classMethod(cn, "__eq__") == null) _ = w.cand.remove(cn);
        }
    }
};
