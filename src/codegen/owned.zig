//! Campos de los que su objeto es el **dueño único**.
//!
//! El patrón que más memoria pierde en un programa con bucle es éste:
//!
//! ```python
//! self.pendientes = []        # el valor anterior queda inalcanzable
//! ```
//!
//! Para la liberación local de función y de bucle ese valor **escapó** —se
//! guardó en un campo—, así que por definición no puede liberarlo: no sabe si
//! quedaba otra referencia. El resultado es que un bucle de fotogramas tira una
//! lista por vuelta y nadie la recoge nunca.
//!
//! Aquí se demuestra lo que falta, mirando el programa entero y sin coste
//! ninguno en ejecución: ni contadores ni cabeceras, solo una liberación más
//! justo antes de sobrescribir. Un campo `C.x` es del objeto cuando:
//!
//!   1. **todo** lo que se le guarda es un valor recién construido en esa misma
//!      asignación —un literal, un constructor, una llamada que se demuestra
//!      que construye—, nunca `self.x = otro.y` ni `self.x = parametro`; y
//!   2. lo que se **lee** de él no acaba guardado en ningún otro sitio.
//!
//! La segunda es la delicada, así que se comprueba al revés de lo habitual: hay
//! una lista corta de sitios donde leer el campo es inofensivo, y **cualquier
//! otra aparición descalifica el campo**. La lista depende del tipo: indexar,
//! recorrer o llamar a un método de una lista no la retiene, pero hacer lo mismo
//! con una cadena devuelve una **vista** dentro de ella, y con un objeto del
//! programa el método puede guardarse su `self` (ver `safeUse`). Ante la duda no
//! se libera: una fuga es invisible, un use-after-free no.
//!
//! Lo que esto no cubre: los elementos de un contenedor liberado siguen sin
//! liberarse (la misma laguna documentada de nivel 2), y un campo cuya
//! unicidad no se pueda probar se queda como está.

const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const Node = ast.Node;
const Type = types.Type;
const Codegen = @import("mod.zig").Codegen;
const stmts = @import("stmt.zig");
const mono = @import("../mono.zig");

/// La clave con la que se registra un campo: `Clase.campo`.
pub fn key(arena: std.mem.Allocator, class_name: []const u8, field: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "{s}.{s}", .{ class_name, field });
}

/// `self.campo = param` en un `__init__`: el campo es dueño si en **todas** las
/// llamadas al constructor ese argumento es un valor recién construido (o
/// `None`), y el parámetro no se usa para nada más en `__init__`.
const Pending = struct { class_name: []const u8, field: []const u8, param_idx: usize, ty: ?*Type };

const Ctx = struct {
    cg: *Codegen,
    /// Candidatos que siguen en pie. Se empieza con todos los campos de tipo
    /// liberable y se van quitando.
    live: *std.StringHashMap(void),
    /// El método que se recorre (para reconocer `self.x = param`).
    cur: ?mono.MethodInstance = null,
    pending: std.ArrayList(Pending) = .empty,
    /// The calls `C(...)` of the program's code, by the name called (all of
    /// them, also inside another's arguments): what `ctorArgsFresh` looks
    /// at, gathered once.
    calls_by_name: std.StringHashMapUnmanaged(std.ArrayList(*Node)) = .empty,
    /// The body of the function (or method) each of those calls is in, and
    /// its parameters' names (null: the module's code).
    call_body: std.AutoHashMapUnmanaged(*Node, Where) = .empty,
    /// What the next `drop` is for (`ZY_MEM_REPORT`).
    why: []const u8 = "",
    why_line: usize = 0,

    fn drop(self: *Ctx, class_name: []const u8, field: []const u8) void {
        const k = key(self.cg.arena, class_name, field) catch return;
        // (`ZY_MEM_REPORT=1`: why a field is no only owner, the first time.)
        if (@import("mem_graph.zig").enabled and self.live.contains(k))
            std.debug.print("[mem]   not owning: {s} ({s}, line {d})\n", .{ k, self.why, self.why_line });
        _ = self.live.remove(k);
    }

    /// Sin saber de qué clase es el campo no se puede descalificar sólo uno,
    /// así que se quitan todos los que se llamen igual.
    fn dropAllNamed(self: *Ctx, field: []const u8) void {
        var it = self.live.keyIterator();
        var doomed = std.ArrayList([]const u8).empty;
        while (it.next()) |k| {
            const dot = std.mem.lastIndexOfScalar(u8, k.*, '.') orelse continue;
            if (std.mem.eql(u8, k.*[dot + 1 ..], field)) {
                doomed.append(self.cg.arena, k.*) catch return;
            }
        }
        for (doomed.items) |k| _ = self.live.remove(k);
    }

    /// La clase a la que pertenece `obj.campo`, o null si no se sabe.
    fn classOf(self: *Ctx, m: *Node) ?[]const u8 {
        const ot = self.cg.typeOf(m.data.member.target) orelse return null;
        const inst = if (ot.kind == .optional) (ot.elem orelse return null) else ot;
        if (inst.kind != .instance or inst.is_class_ref) return null;
        return inst.class_name;
    }
};

/// Dónde aparece la lectura de un campo. Que leerlo ahí sea inofensivo
/// depende de la posición **y** del tipo del campo.
const Pos = enum {
    /// Cualquier otro sitio: el valor puede acabar guardado donde sea.
    generic,
    /// `len(self.x)`: solo mide.
    len_arg,
    /// `self.x.metodo(...)`: el campo es el receptor.
    receiver,
    /// `self.x[i]`: se saca un elemento.
    index_target,
    /// `d[self.x]`: la clave de una búsqueda.
    index_key,
    /// `for v in self.x` o una cláusula de comprensión: se recorre.
    iter,
    /// Operando de `+`, `==`, `in`...: el resultado es un valor nuevo.
    value_operand,
    /// `if self.x:`: solo se pregunta si está vacío.
    cond,
    /// `self.x.campo`: se lee un campo del objeto, no el objeto.
    member_target,
};

/// ¿Leer un campo de este tipo en esta posición deja su valor donde estaba?
///
/// Lo que decide casi todo es si la operación devuelve una **vista**. Un método
/// de lista o de diccionario no devuelve el contenedor, pero `s.strip()`,
/// `s[i]` o recorrer una cadena devuelven trozos que apuntan dentro de ella: si
/// alguien se los guarda, soltar la cadena los dejaría colgando. Y un método de
/// un objeto del programa puede guardarse su `self`, así que tampoco es
/// inocuo sin mirar el método.
fn safeUse(t: ?*Type, pos: Pos) bool {
    const ty = t orelse return false;
    const container = switch (ty.kind) {
        .list, .dict, .set, .bytearray => true,
        else => false,
    };
    return switch (pos) {
        .generic => false,
        .len_arg, .index_key, .value_operand, .cond => true,
        .receiver, .index_target, .iter => container,
        .member_target => ty.kind == .instance,
    };
}

/// Whether every version of the methods named `mname` of the program's
/// classes is known not to keep its receiver (`param_escapes`, parameter 0),
/// with at least one such method.
pub fn methodKeepsNoReceiver(cg: *Codegen, mname: []const u8) bool {
    const Guard = struct {
        var active: [32][]const u8 = undefined;
        var depth: usize = 0;
    };
    if (Guard.depth >= Guard.active.len) return false;
    for (Guard.active[0..Guard.depth]) |prev| {
        if (std.mem.eql(u8, prev, mname)) return false;
    }
    Guard.active[Guard.depth] = mname;
    Guard.depth += 1;
    defer Guard.depth -= 1;

    var any = false;
    for (cg.m.methods.items) |mi| {
        if (!std.mem.eql(u8, mi.method_name, mname)) continue;
        // (`param_escapes` takes every method's `self` as kept, by policy:
        // here the body itself is asked; a call of another method on `self`
        // counts as keeping it.)
        if (mi.is_static or mi.is_class or mi.params.len == 0 or mi.ret.kind == .generator) return false;
        if (stmts.instEscapesBlock(cg, mi.body, mi.params[0].name)) {
            if (@import("mem_graph.zig").enabled) std.debug.print("[mem]   method {s} may keep its self\n", .{mi.mangled_name});
            return false;
        }
        any = true;
    }
    return any;
}

fn fieldTypeOfAny(ctx: *Ctx, m: *Node) ?*Type {
    if (m.kind != .member) return null;
    const cn = ctx.classOf(m) orelse return null;
    const fm = ctx.cg.m.class_fields.get(cn) orelse return null;
    return fm.get(m.data.member.name);
}

/// Como `poison`, pero sabiendo en qué posición está `e`: si es la lectura de
/// un campo y esa posición es inofensiva para su tipo, el campo sobrevive y
/// solo se mira el objeto del que se lee.
fn poisonAt(ctx: *Ctx, e: *Node, pos: Pos) void {
    if (e.kind == .member and safeUse(fieldTypeOfAny(ctx, e), pos)) {
        poisonAt(ctx, e.data.member.target, .member_target);
        return;
    }
    poison(ctx, e);
}

fn poison(ctx: *Ctx, e: *Node) void {
    // Sin `else` a proposito: si el lenguaje gana un tipo de nodo, el
    // compilador obliga a decidir aqui que hacer con el. Un `else` que no hace
    // nada dejaria pasar, sin decir nada, un campo leido en un sitio que no se
    // miro, y eso es un use-after-free esperando.
    switch (e.kind) {
        .member => {
            ctx.why = "read where its value may be kept";
            ctx.why_line = e.line;
            if (ctx.classOf(e)) |cn| {
                ctx.drop(cn, e.data.member.name);
            } else {
                ctx.dropAllNamed(e.data.member.name);
            }
            poisonAt(ctx, e.data.member.target, .member_target);
        },
        .index => {
            poisonAt(ctx, e.data.index.target, .index_target);
            poisonAt(ctx, e.data.index.index, .index_key);
        },
        .call => {
            const c = e.data.call;
            if (c.callee.kind == .identifier and c.args.len == 1 and c.kwargs.len == 0 and
                std.mem.eql(u8, c.callee.data.identifier.name, "len"))
            {
                poisonAt(ctx, c.args[0], .len_arg);
                return;
            }
            // `print` escribe y olvida: no se queda con nada de lo que recibe.
            if (c.callee.kind == .identifier and
                std.mem.eql(u8, c.callee.data.identifier.name, "print"))
            {
                for (c.args) |a| poisonAt(ctx, a, .len_arg);
                for (c.kwargs) |kw| poison(ctx, kw.value);
                if (c.star_args) |sa| poison(ctx, sa);
                return;
            }
            if (c.callee.kind == .member) {
                const recv = c.callee.data.member.target;
                // `self.l.eval(p)`: a method of the program none of whose
                // versions keeps its `self` only reads the object of the
                // field (the field keeps its value).
                if (recv.kind == .member and methodKeepsNoReceiver(ctx.cg, c.callee.data.member.name)) {
                    poisonAt(ctx, recv.data.member.target, .member_target);
                } else poisonAt(ctx, recv, .receiver);
            } else {
                poison(ctx, c.callee);
            }
            // Una función del programa que no se queda el parámetro
            // (`check(node.left)`): leer el campo para pasárselo lo deja donde
            // estaba.
            if (c.callee.kind == .identifier and c.kwargs.len == 0 and c.star_args == null) {
                const mangled = c.callee.data.identifier.name;
                const known = if (ctx.cg.param_escapes) |pe| pe.contains(mangled) else false;                if (known) {
                    for (c.args, 0..) |a, i| {
                        if (a.kind == .member and !stmts.paramEscapes(ctx.cg, mangled, i)) {
                            poisonAt(ctx, a.data.member.target, .member_target);
                        } else poison(ctx, a);
                    }
                    if (c.star_kwargs) |sk| poison(ctx, sk);
                    return;
                }
            }
            for (c.args) |a| poison(ctx, a);
            for (c.kwargs) |kw| poison(ctx, kw.value);
            if (c.star_args) |sa| poison(ctx, sa);
            if (c.star_kwargs) |sk| poison(ctx, sk);
        },
        .binary_op => {
            const b = e.data.binary_op;
            // `a or b` y `a and b` devuelven uno de los dos operandos, no un
            // valor nuevo: el campo puede salir tal cual.
            if (b.op == .logic_and or b.op == .logic_or) {
                poison(ctx, b.left);
                poison(ctx, b.right);
            } else {
                poisonAt(ctx, b.left, .value_operand);
                poisonAt(ctx, b.right, .value_operand);
            }
        },
        .unary_op => poisonAt(ctx, e.data.unary_op.operand, .value_operand),
        .if_expr => {
            poisonAt(ctx, e.data.if_expr.cond, .cond);
            poison(ctx, e.data.if_expr.then_val);
            poison(ctx, e.data.if_expr.else_val);
        },
        .slice => {
            // Cortar una lista la copia; cortar una cadena devuelve una vista.
            poisonAt(ctx, e.data.slice.target, .index_target);
            if (e.data.slice.lower) |x| poison(ctx, x);
            if (e.data.slice.upper) |x| poison(ctx, x);
            if (e.data.slice.step) |x| poison(ctx, x);
        },
        .list => for (e.data.list.elements) |x| poison(ctx, x),
        .tuple => for (e.data.tuple.elements) |x| poison(ctx, x),
        .set => for (e.data.set.elements) |x| poison(ctx, x),
        .dict => for (e.data.dict.entries) |en| {
            poison(ctx, en.key);
            poison(ctx, en.value);
        },
        .list_comp, .set_comp => {
            const cp = if (e.kind == .list_comp) e.data.list_comp else e.data.set_comp;
            poison(ctx, cp.element);
            for (cp.clauses) |cl| {
                poisonAt(ctx, cl.iter, .iter);
                if (cl.cond) |cd| poisonAt(ctx, cd, .cond);
            }
        },
        .dict_comp => {
            const dc = e.data.dict_comp;
            poison(ctx, dc.key);
            poison(ctx, dc.value);
            for (dc.clauses) |cl| {
                poisonAt(ctx, cl.iter, .iter);
                if (cl.cond) |cd| poisonAt(ctx, cd, .cond);
            }
        },
        .chained_cmp => for (e.data.chained_cmp.operands) |x| poisonAt(ctx, x, .value_operand),
        .fstring => for (e.data.fstring.parts) |x| poison(ctx, x),
        .star_expr => poison(ctx, e.data.star_expr.value),
        .lambda_expr => poison(ctx, e.data.lambda_expr.body),
        .yield_expr => if (e.data.yield_expr.value) |v| poison(ctx, v),
        .walrus_expr => poison(ctx, e.data.walrus_expr.value),
        .int_literal,
        .float_literal,
        .string_literal,
        .bool_literal,
        .none_literal,
        .ellipsis_literal,
        .identifier,
        => {},
        // Sentencias: no aparecen como expresion, pero si alguna llega aqui se
        // recorre entera como tal.
        .program,
        .function_def,
        .class_def,
        .assign,
        .aug_assign,
        .if_stmt,
        .while_stmt,
        .for_stmt,
        .return_stmt,
        .import_stmt,
        .break_stmt,
        .continue_stmt,
        .pass_stmt,
        .assert_stmt,
        .try_stmt,
        .raise_stmt,
        .match_stmt,
        .expr_stmt,
        .with_stmt,
        .tuple_unpack,
        .global_stmt,
        .nonlocal_stmt,
        .del_stmt,
        => walkStmt(ctx, e),
    }
}

fn walkExpr(ctx: *Ctx, e: *Node) void {
    poison(ctx, e);
}

fn walkBody(ctx: *Ctx, body: []*Node) void {
    for (body) |st| walkStmt(ctx, st);
}

fn walkStmt(ctx: *Ctx, st: *Node) void {
    switch (st.kind) {
        .assign => {
            const a = st.data.assign;
            if (a.target_node) |tn| {
                if (tn.kind == .member) {
                    // El destino: aqui el campo no se lee, se pisa. Lo que si
                    // cuenta es el objeto sobre el que se pisa y el valor.
                    poison(ctx, tn.data.member.target);
                    // Si lo que se guarda no esta recien construido, el campo
                    // comparte el valor con quien se lo paso.
                    const cn = ctx.classOf(tn);
                    const ft = fieldTypeOf(ctx, tn);
                    // (`self.l = None`: no value is shared by storing None.)
                    ctx.why = "a value stored in it is not newly made";
                    ctx.why_line = st.line;
                    if (a.value.kind != .none_literal and !freshFor(ctx, a.value, ft)) {
                        if (initParamStore(ctx, tn, a.value)) |pidx| {
                            // Se decide al final, mirando las llamadas.
                            ctx.pending.append(ctx.cg.arena, .{ .class_name = cn.?, .field = tn.data.member.name, .param_idx = pidx, .ty = ft }) catch {};
                        } else if (cn) |c| ctx.drop(c, tn.data.member.name) else ctx.dropAllNamed(tn.data.member.name);
                    }
                    walkExpr(ctx, a.value);
                    return;
                }
                if (tn.kind == .index) {
                    // `self.x[i] = v`: se escribe un elemento. La clave, en
                    // cambio, sí se queda guardada: `d[self.s] = v` mete la
                    // cadena del campo en el diccionario.
                    poisonAt(ctx, tn.data.index.target, .index_target);
                    poison(ctx, tn.data.index.index);
                    walkExpr(ctx, a.value);
                    return;
                }
                poison(ctx, tn);
            }
            walkExpr(ctx, a.value);
        },
        .aug_assign => {
            const a = st.data.aug_assign;
            if (a.target_node) |tn| poison(ctx, tn);
            walkExpr(ctx, a.value);
        },
        .tuple_unpack => poison(ctx, st.data.tuple_unpack.value),
        .expr_stmt => walkExpr(ctx, st.data.expr_stmt.expr),
        .return_stmt => if (st.data.return_stmt.value) |v| poison(ctx, v),
        .if_stmt => {
            poisonAt(ctx, st.data.if_stmt.cond, .cond);
            walkBody(ctx, st.data.if_stmt.then_body);
            if (st.data.if_stmt.else_body) |eb| walkBody(ctx, eb);
        },
        .while_stmt => {
            poisonAt(ctx, st.data.while_stmt.cond, .cond);
            walkBody(ctx, st.data.while_stmt.body);
            if (st.data.while_stmt.orelse_body) |eb| walkBody(ctx, eb);
        },
        .for_stmt => {
            // `for v in self.x:` recorre, no se queda con el contenedor.
            const f = st.data.for_stmt;
            poisonAt(ctx, f.iter, .iter);
            walkBody(ctx, f.body);
            if (f.orelse_body) |eb| walkBody(ctx, eb);
        },
        .with_stmt => {
            for (st.data.with_stmt.items) |it| poison(ctx, it.expr);
            walkBody(ctx, st.data.with_stmt.body);
        },
        .try_stmt => {
            const t = st.data.try_stmt;
            walkBody(ctx, t.body);
            for (t.handlers) |h| walkBody(ctx, h.body);
            if (t.orelse_body) |eb| walkBody(ctx, eb);
            if (t.finally_body) |fb| walkBody(ctx, fb);
            if (t.handlers.len == 0) if (t.except_body) |xb| walkBody(ctx, xb);
        },
        .match_stmt => {
            const m = st.data.match_stmt;
            poison(ctx, m.subject);
            for (m.cases) |cs| {
                poison(ctx, cs.pattern);
                if (cs.guard) |g| poison(ctx, g);
                walkBody(ctx, cs.body);
            }
        },
        .assert_stmt => {
            poison(ctx, st.data.assert_stmt.cond);
            if (st.data.assert_stmt.msg) |mm| poison(ctx, mm);
        },
        .raise_stmt => {
            if (st.data.raise_stmt.value) |e| poison(ctx, e);
            if (st.data.raise_stmt.cause) |e| poison(ctx, e);
        },
        .del_stmt => poison(ctx, st.data.del_stmt.target),
        .function_def => walkBody(ctx, st.data.function_def.body),
        .class_def => for (st.data.class_def.methods) |m| walkStmt(ctx, m),
        .program => walkBody(ctx, st.data.program.body),
        .import_stmt,
        .break_stmt,
        .continue_stmt,
        .pass_stmt,
        .global_stmt,
        .nonlocal_stmt,
        => {},
        // Expresiones sueltas en posicion de sentencia.
        .call,
        .binary_op,
        .unary_op,
        .list,
        .tuple,
        .dict,
        .set,
        .list_comp,
        .set_comp,
        .dict_comp,
        .index,
        .slice,
        .member,
        .int_literal,
        .float_literal,
        .string_literal,
        .bool_literal,
        .none_literal,
        .ellipsis_literal,
        .identifier,
        .lambda_expr,
        .yield_expr,
        .if_expr,
        .chained_cmp,
        .fstring,
        .walrus_expr,
        .star_expr,
        => walkExpr(ctx, st),
    }
}

/// `self.campo = p` dentro de `__init__`, con `p` un parámetro que no se usa
/// para nada más: el índice del parámetro (contando `self`), o null.
fn initParamStore(ctx: *Ctx, tn: *Node, value: *Node) ?usize {
    const mi = ctx.cur orelse return null;
    if (!std.mem.eql(u8, mi.method_name, "__init__")) return null;
    if (mi.params.len == 0 or value.kind != .identifier) return null;
    // (Its version for a receiver of any type, mono `dynReceiverMethods`,
    // stores into whatever object it gets: not this class's field.)
    if (ctx.classOf(tn) == null) return null;
    const tgt = tn.data.member.target;
    if (tgt.kind != .identifier or !std.mem.eql(u8, tgt.data.identifier.name, mi.params[0].name)) return null;
    const pname = value.data.identifier.name;
    for (mi.params[1..], 1..) |p, i| {
        if (!std.mem.eql(u8, p.name, pname)) continue;
        if (countUses(mi.body, pname) != 1) return null;
        return i;
    }
    return null;
}

fn countUses(body: []*Node, name: []const u8) usize {
    const C = struct {
        name: []const u8,
        n: usize = 0,
        fn visit(c: *@This(), n: *Node) void {
            if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, c.name)) c.n += 1;
            if (n.kind == .assign and n.data.assign.target_node == null and std.mem.eql(u8, n.data.assign.target, c.name)) c.n += 1;
            ast.forEachChild(n, c, visit);
        }
    };
    var c = C{ .name = name };
    for (body) |st| C.visit(&c, st);
    return c.n;
}

/// Todas las llamadas al constructor de `class_name`: sus argumentos en la
/// posición `idx` (sin contar `self`) tienen que ser nuevos o `None`.
fn ctorArgsFresh(ctx: *Ctx, class_name: []const u8, idx: usize) bool {
    const cg = ctx.cg;
    if (ctx.calls_by_name.get(class_name)) |calls| for (calls.items) |n| {
        const call = n.data.call;
        if (call.kwargs.len != 0 or call.star_args != null or idx > call.args.len) return false;
        const a = call.args[idx - 1];
        // Con el tipo del argumento (el del campo puede ser opcional).
        if (a.kind == .identifier and movedFreshLocal(ctx, n, a.data.identifier.name)) continue;
        if (a.kind != .none_literal and !freshFor(ctx, a, null)) return false;
    };
    // Una subclase puede construir a través de `super().__init__(...)`: sin
    // mirar esas llamadas no se sabe qué llega; se descarta.
    var it = cg.m.classes.iterator();
    while (it.next()) |e| {
        const cd = e.value_ptr.*.data.class_def;
        if (cd.base) |b| if (std.mem.eql(u8, b, class_name)) return false;
    }
    return true;
}

/// Fills `Ctx.calls_by_name` from the module's code and every
/// specialization's body.
const Where = struct { body: []*Node, params: []const []const u8 };

fn collectCalls(ctx: *Ctx) std.mem.Allocator.Error!void {
    const C = struct {
        ctx: *Ctx,
        err: ?std.mem.Allocator.Error = null,
        where: ?Where = null,
        fn visit(c: *@This(), n: *Node) void {
            if (n.kind == .call and n.data.call.callee.kind == .identifier) {
                if (c.where) |w| c.ctx.call_body.put(c.ctx.cg.arena, n, w) catch |e| {
                    c.err = e;
                };
                const g = c.ctx.calls_by_name.getOrPut(c.ctx.cg.arena, n.data.call.callee.data.identifier.name) catch |e| {
                    c.err = e;
                    return;
                };
                if (!g.found_existing) g.value_ptr.* = .empty;
                g.value_ptr.append(c.ctx.cg.arena, n) catch |e| {
                    c.err = e;
                };
            }
            ast.forEachChild(n, c, visit);
        }
    };
    var c = C{ .ctx = ctx };
    const cg = ctx.cg;
    // (Of the module's own code: a function or a class written there is a
    // template; what runs is each specialization, visited below.)
    if (cg.top_body) |tb| for (tb) |st| if (st.kind != .function_def and st.kind != .class_def) C.visit(&c, st);
    for (cg.m.instances.items) |inst| {
        c.where = .{ .body = inst.body, .params = try paramNames(cg, inst.params) };
        for (inst.body) |st| C.visit(&c, st);
    }
    for (cg.m.methods.items) |mi| {
        c.where = .{ .body = mi.body, .params = try paramNames(cg, mi.params) };
        for (mi.body) |st| C.visit(&c, st);
    }
    c.where = null;
    if (c.err) |e| return e;
}

fn paramNames(cg: *Codegen, ps: anytype) std.mem.Allocator.Error![]const []const u8 {
    const out = try cg.arena.alloc([]const u8, ps.len);
    for (ps, 0..) |p, i| out[i] = p.name;
    return out;
}

/// `return C(a, b)` with `a` a local of the function the call is in that
/// only ever holds a newly built value (`a = build(d - 1, s)`) and is used
/// nowhere else than as a direct argument of a constructor in a `return`
/// (so at most one of those runs, and nothing reads it after): the value
/// moves into the object.
fn movedFreshLocal(ctx: *Ctx, call: *Node, name: []const u8) bool {
    const w = ctx.call_body.get(call) orelse return false;
    for (w.params) |p| if (std.mem.eql(u8, p, name)) return false;
    var assigned = false;
    if (!stmts.localAssignsFreshPub(ctx.cg, w.body, name, &assigned) or !assigned) return false;
    const U = struct {
        ctx: *Ctx,
        name: []const u8,
        ok: bool = true,
        /// The constructor calls of `return` statements: their direct
        /// arguments named `name` are the allowed uses.
        allowed: std.AutoHashMapUnmanaged(*Node, void) = .empty,
        fn ctorArgs(u: *@This(), v: *Node) void {
            if (!stmts.isCtorCall(u.ctx.cg, v)) return;
            for (v.data.call.args) |a| if (a.kind == .identifier and std.mem.eql(u8, a.data.identifier.name, u.name)) {
                u.allowed.put(u.ctx.cg.arena, a, {}) catch {
                    u.ok = false;
                };
            };
        }
        fn mentions(u: *@This(), n: *Node) bool {
            if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, u.name)) return true;
            var f = false;
            const F = struct {
                name: []const u8,
                f: *bool,
                fn go(x: @This(), m: *Node) void {
                    if (m.kind == .identifier and std.mem.eql(u8, m.data.identifier.name, x.name)) x.f.* = true;
                    if (m.kind == .assign and m.data.assign.target_node == null and std.mem.eql(u8, m.data.assign.target, x.name)) x.f.* = true;
                    ast.forEachChild(m, x, go);
                }
            };
            ast.forEachChild(n, F{ .name = u.name, .f = &f }, F.go);
            return f;
        }
        fn rebinds(u: *@This(), st: *Node) bool {
            return st.kind == .assign and st.data.assign.target_node == null and std.mem.eql(u8, st.data.assign.target, u.name);
        }
        /// The moves of one block: `return C(..., name)`, `return name`,
        /// `name = C(..., name, ...)`, and `x = C(..., name, ...)` right
        /// after `name` was bound again in the same block and with `name`
        /// not used again after it there (each run of it moves a value no
        /// one else holds).
        fn block(u: *@This(), sts: []*Node) void {
            for (sts, 0..) |st, i| {
                if (st.kind == .return_stmt) if (st.data.return_stmt.value) |v| {
                    u.ctorArgs(v);
                    if (v.kind == .identifier and std.mem.eql(u8, v.data.identifier.name, u.name)) u.allowed.put(u.ctx.cg.arena, v, {}) catch {
                        u.ok = false;
                    };
                };
                if (st.kind == .assign and st.data.assign.target_node == null and stmts.isCtorCall(u.ctx.cg, st.data.assign.value)) {
                    if (std.mem.eql(u8, st.data.assign.target, u.name)) {
                        u.ctorArgs(st.data.assign.value);
                    } else {
                        // Bound again earlier in this block, not used between.
                        var j = i;
                        var fresh_before = false;
                        while (j > 0) {
                            j -= 1;
                            if (u.rebinds(sts[j])) {
                                fresh_before = true;
                                break;
                            }
                            if (u.mentions(sts[j])) break;
                        }
                        var used_after = false;
                        for (sts[i + 1 ..]) |later| {
                            if (u.rebinds(later)) break;
                            if (u.mentions(later)) used_after = true;
                        }
                        if (fresh_before and !used_after) u.ctorArgs(st.data.assign.value);
                    }
                }
                switch (st.kind) {
                    .if_stmt => {
                        u.block(st.data.if_stmt.then_body);
                        if (st.data.if_stmt.else_body) |eb| u.block(eb);
                    },
                    .while_stmt => u.block(st.data.while_stmt.body),
                    .for_stmt => u.block(st.data.for_stmt.body),
                    else => {},
                }
            }
        }
        fn use(u: *@This(), n: *Node) void {
            if (!u.ok) return;
            if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, u.name) and !u.allowed.contains(n)) {
                u.ok = false;
                return;
            }
            // (A nested function or lambda reading it: not a move.)
            if (n.kind == .lambda_expr or n.kind == .function_def) {
                var f = false;
                const F = struct {
                    name: []const u8,
                    f: *bool,
                    fn go(x: @This(), m: *Node) void {
                        if (m.kind == .identifier and std.mem.eql(u8, m.data.identifier.name, x.name)) x.f.* = true;
                        ast.forEachChild(m, x, go);
                    }
                };
                ast.forEachChild(n, F{ .name = u.name, .f = &f }, F.go);
                if (f) u.ok = false;
                return;
            }
            ast.forEachChild(n, u, use);
        }
    };
    var u = U{ .ctx = ctx, .name = name };
    u.block(w.body);
    for (w.body) |st| U.use(&u, st);
    return u.ok;
}

/// A call of a constructor by its specialized name (`zy__make_C`, a class's
/// own name after mono).
fn isCtor(cg: *Codegen, nm: []const u8) bool {
    for (cg.m.instances.items) |inst| if (std.mem.eql(u8, inst.mangled_name, nm)) return cg.m.classes.contains(inst.base_name);
    return false;
}

fn fieldTypeOf(ctx: *Ctx, tn: *Node) ?*Type {
    const cn = ctx.classOf(tn) orelse return null;
    const fm = ctx.cg.m.class_fields.get(cn) orelse return null;
    return fm.get(tn.data.member.name);
}

/// ¿Es este valor uno recién construido, del tipo que guarda el campo?
fn freshFor(ctx: *Ctx, v: *Node, ft: ?*Type) bool {
    // Un campo opcional recibe el valor de dentro: se juzga con ese tipo.
    // (A field of no fixed type: by the value's own type.)
    const t0 = (if (ft) |f| (if (f.kind == .dynamic) null else f) else null) orelse ctx.cg.typeOf(v) orelse return false;
    const t = if (t0.kind == .optional) (t0.elem orelse return false) else t0;
    return stmts.freshContainerPub(ctx.cg, v, t) or
        stmts.freshInstancePub(ctx.cg, v, t) or
        stmts.freshStringPub(ctx.cg, v, t);
}

/// ¿Vale la pena seguirle la pista a un campo de este tipo? Solo los que
/// tienen algo que liberar.
fn freeableKind(t: *Type) bool {
    return switch (t.kind) {
        .list, .dict, .set, .bytearray, .string, .instance => true,
        // A value of no fixed type: an object it holds (`Add(l, r)` with
        // nodes of several classes), freed by its class (`vt.free`).
        .dynamic => true,
        // `self.hijo = None` o un nodo: lo de dentro, si lo hay.
        .optional => if (t.elem) |e| freeableKind(e) else false,
        else => false,
    };
}

/// Recorre el programa entero y deja en `out` los campos cuyo objeto es el
/// dueño único de su valor.
pub fn compute(self: *Codegen, program: *Node, out: *std.StringHashMap(void)) !void {
    // 1. Todos los campos liberables entran como candidatos.
    var it = self.m.class_fields.iterator();
    while (it.next()) |e| {
        const cn = e.key_ptr.*;
        var fit = e.value_ptr.*.iterator();
        while (fit.next()) |f| {
            const ft = f.value_ptr.*;
            if (!freeableKind(ft)) continue;
            // Una instancia de una clase con `__del__` o polimórfica se deja
            // en paz: liberarla tiene efectos que no se ven aquí.
            const inner = if (ft.kind == .optional) (ft.elem orelse continue) else ft;
            if (inner.kind == .instance and inner.is_polymorphic) continue;
            // Freeing the old value before a reassignment needs an old value:
            // only fields every `__init__` of the class sets up front (a field
            // first set in another method holds uninitialised memory until
            // then).
            if (!initAlwaysSets(self, cn, f.key_ptr.*)) continue;
            try out.put(try key(self.arena, cn, f.key_ptr.*), {});
        }
    }
    if (out.count() == 0) return;

    var ctx = Ctx{ .cg = self, .live = out };
    // 2. Y se van cayendo con cada uso que no esté en la lista blanca. Las
    // funciones y los métodos se recorren por sus especializaciones (con el
    // método en curso a mano); del nivel del módulo, solo lo demás.
    for (program.data.program.body) |st| {
        if (st.kind == .function_def or st.kind == .class_def) continue;
        walkStmt(&ctx, st);
    }
    for (self.m.instances.items) |inst| walkBody(&ctx, inst.body);
    for (self.m.methods.items) |mi| {
        ctx.cur = mi;
        walkBody(&ctx, mi.body);
        ctx.cur = null;
    }
    // 3. `self.x = param` en `__init__`: dueño solo si todas las llamadas al
    // constructor le pasan algo recién construido.
    if (ctx.pending.items.len > 0) try collectCalls(&ctx);
    for (ctx.pending.items) |p| {
        ctx.why = "a constructor call gives it a value not newly made";
        ctx.why_line = 0;
        if (!ctorArgsFresh(&ctx, p.class_name, p.param_idx)) ctx.drop(p.class_name, p.field);
    }
}

/// Whether the `__init__` that builds a `class_name` (its own or the nearest
/// inherited one) assigns `self.<field>` at the top level of its body, so the
/// field always holds a value once the object exists.
fn initAlwaysSets(self: *Codegen, class_name: []const u8, field: []const u8) bool {
    const m = self.m.classMethod(class_name, "__init__") orelse return false;
    for (m.data.function_def.body) |st| {
        if (st.kind != .assign) continue;
        const a = st.data.assign;
        var tns: [8]?*Node = .{null} ** 8;
        tns[0] = a.target_node;
        for (a.extra_targets, 0..) |t, i| if (i + 1 < tns.len) {
            tns[i + 1] = t;
        };
        for (tns) |maybe| {
            const tn = maybe orelse continue;
            if (tn.kind == .member and tn.data.member.target.kind == .identifier and
                std.mem.eql(u8, tn.data.member.target.data.identifier.name, "self") and
                std.mem.eql(u8, tn.data.member.name, field)) return true;
        }
    }
    return false;
}
