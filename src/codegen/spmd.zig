//! Bucles paralelos automáticos: SIMD con máscaras + núcleos, sin cambiar el
//! Python (docs/DISENO_HARDWARE.md).
//!
//! Un `for v in range(...)` dentro de una función se transforma si sus vueltas
//! son independientes:
//!   - cada variable que escribe nace en la propia vuelta (se asigna antes de
//!     leerse en esa vuelta) y no se usa fuera del bucle;
//!   - o es un **acumulador** entero que solo se toca con `+=`/`-=` y no se lee
//!     dentro del bucle;
//!   - todo lo demás que lee existía antes y no cambia (valores uniformes).
//! El cuerpo tiene que estar en un subconjunto numérico: enteros, floats y
//! bools; aritmética, comparaciones, `and`/`or`/`not`, `x if c else y`;
//! `if`, `while`, y a lo sumo un `for` interno sobre `range`; `abs`, `min`,
//! `max`, `float` y `math.sqrt`.
//!
//! Se genera una función `block` que procesa un tramo de vueltas: si hay un
//! `for` interno, las vueltas externas se reparten entre núcleos y el interno
//! va en lanes SIMD; si no, el propio bucle va en lanes. Cada `if`/`while`
//! corre con la máscara de sus lanes activas. La aritmética entera se comprueba
//! (desbordar, dividir por cero): si pasa, la región se descarta y se ejecuta
//! el bucle original, que lanza la excepción de Python (rt_spmd.zig).

const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const codegen = @import("mod.zig");
const stmt_mod = @import("stmt.zig");
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Node = ast.Node;
const Scope = @import("scope.zig").Scope;

// Lanes por vuelta: 8 × 64 bits. No es el ancho de un registro sino el de
// dos (AVX2): en bucles cuyo estado depende de la vuelta anterior (z = z² + c)
// la CPU espera la latencia de cada operación, y dos cadenas independientes la
// esconden. Medido en Mandelbrot: 4 lanes 192 ms, 8 lanes 146 ms, 16 lanes
// 172 ms (faltan registros) en un núcleo (docs/DISENO_HARDWARE.md).
const L = 8;
/// Vueltas externas por grupo en *unroll-and-jam*.
const JAM = 4;

const Kind = enum {
    int,
    float,
    boolean,
    fn zig(k: Kind) []const u8 {
        return switch (k) {
            .int => "i64",
            .float => "f64",
            .boolean => "bool",
        };
    }
    fn zero(k: Kind) []const u8 {
        return switch (k) {
            .int => "0",
            .float => "0.0",
            .boolean => "false",
        };
    }
};

/// Una variable de la región: su tipo, su ancho y si es de las lanes (del
/// bucle en lanes o del `for` interno) o de la vuelta externa.
const Local = struct {
    kind: Kind,
    width: u8,
    lane: bool = false,
    /// Contador escalar de un `for` anidado de límites uniformes: lo declara
    /// el propio bucle al emitirse.
    nested: bool = false,
};
const Uniform = struct { name: []const u8, kind: Kind, node: *Node };
/// Una lista que existía antes del bucle: se lee con cualquier índice, y si
/// se escribe, solo en la casilla de la vuelta (`ys[i]`).
const ListUse = struct { name: []const u8, kind: Kind, node: *Node, written: bool = false };

pub const Plan = struct {
    outer: *Node,
    inner: ?*Node,
    /// El bucle de vuelta atrás si no es `outer`: un `for x in xs` que se
    /// analizó como `for i in range(len(xs)): x = xs[i]` (stmt.zig
    /// `listForAsRange`) vuelve a su forma original.
    fallback: ?*Node = null,
    /// El contador de un `while` contado que la vuelta atrás tiene que dejar
    /// con su valor (también si sale una excepción a medio bucle).
    fallback_writeback: ?[]const u8 = null,
    /// Lanes de esta región: `L`, o 1 si el cuerpo en lanes va mejor en
    /// escalar (ver `intHeavy`); entonces solo se reparte entre núcleos.
    lw: u8 = L,
    /// Vueltas externas que se hacen a la vez (*unroll-and-jam*, ver `Em`):
    /// 1, o `JAM` si los bucles interiores no dependen de la vuelta externa
    /// y dentro hay un `for` cuyos datos comparten (matmul: cada `b[k][j]`
    /// sirve para `JAM` filas).
    jam: u8 = 1,
    /// El cuerpo multiplica enteros (`intHeavy`) y no hay `for` interno: en
    /// lanes solo si la CPU para la que se compila multiplica enteros de 64
    /// bits en vectores (AVX-512DQ, `__zy_vmul64`); si no, el bucle queda
    /// como está. Se decide al compilar el Zig, para la CPU destino.
    vmul_only: bool = false,
    locals: std.StringArrayHashMapUnmanaged(Local) = .empty,
    uniforms: std.StringArrayHashMapUnmanaged(Uniform) = .empty,
    /// Acumuladores y su tipo (el de la variable antes del bucle).
    reds: std.StringArrayHashMapUnmanaged(Kind) = .empty,
    /// Acumuladores del `for` interno: `s = 0.0` en la vuelta externa, solo
    /// `s += v` dentro del interno (sin leerla ahí). El interno los suma
    /// por lanes y al terminar los vuelca en `s`.
    ireds: std.StringArrayHashMapUnmanaged(Kind) = .empty,
    lists: std.StringArrayHashMapUnmanaged(ListUse) = .empty,
    /// Listas de listas (`a[i][k]`); `kind` es el de los elementos.
    lists2: std.StringArrayHashMapUnmanaged(ListUse) = .empty,
    /// Accesos a listas de listas escritas: fila y columna.
    written2: std.ArrayListUnmanaged(WIdx2) = .empty,
    /// Bucles `for` dentro de las lanes, y si sus límites son iguales en
    /// todas las lanes (entonces el contador es un escalar).
    nested: std.AutoArrayHashMapUnmanaged(*Node, bool) = .empty,
    /// Los accesos a listas escritas (índice y si está en el `for` interno),
    /// para comprobar que cada vuelta toca solo su casilla.
    written_idx: std.ArrayListUnmanaged(WIdx) = .empty,
};
const WIdx = struct { list: []const u8, index: *Node, in_inner: bool };
const WIdx2 = struct { list: []const u8, row: *Node, col: *Node, write: bool };

/// Tipo de elemento de una lista de listas de enteros o floats de 64 bits.
fn list2Kind(cg: *Codegen, n: *Node) ?Kind {
    const t = cg.typeOf(n) orelse return null;
    if (t.kind != .list) return null;
    const r = t.elem orelse return null;
    if (r.kind != .list) return null;
    const e = r.elem orelse return null;
    return switch (e.kind) {
        .int => .int,
        .float => if (e.float.bits == 64) .float else null,
        else => null,
    };
}

/// Tipo de elemento de una lista, si es de enteros o floats de 64 bits.
fn listKind(cg: *Codegen, n: *Node) ?Kind {
    const t = cg.typeOf(n) orelse return null;
    if (t.kind != .list) return null;
    const e = t.elem orelse return null;
    return switch (e.kind) {
        .int => .int,
        .float => if (e.float.bits == 64) .float else null,
        else => null,
    };
}

fn kindOf(cg: *Codegen, n: *Node) ?Kind {
    const t = cg.typeOf(n) orelse return null;
    return switch (t.kind) {
        .int => .int,
        .float => if (t.float.bits == 64) .float else null,
        .bool => .boolean,
        else => null,
    };
}

fn isRange(n: *Node) bool {
    if (n.kind != .call) return false;
    const c = n.data.call;
    if (c.callee.kind != .identifier or !std.mem.eql(u8, c.callee.data.identifier.name, "range")) return false;
    return c.args.len >= 1 and c.args.len <= 3 and c.kwargs.len == 0 and c.star_args == null;
}

// ── Análisis ────────────────────────────────────────────────────────────

const Ana = struct {
    cg: *Codegen,
    a: std.mem.Allocator,
    p: *Plan,
    ok: bool = true,
    /// Nombres escritos en el bucle (con `=`, como variable de un `for`).
    assigned: std.StringHashMapUnmanaged(void) = .empty,
    /// Nombres escritos con `+=`/`-=`.
    augmented: std.StringHashMapUnmanaged(void) = .empty,
    /// Nombres leídos.
    read: std.StringHashMapUnmanaged(void) = .empty,
    /// Nombres escritos dentro del `for` interno.
    inner_assigned: std.StringHashMapUnmanaged(void) = .empty,
    /// ¿La sentencia que se recorre está dentro del `for` interno?
    inner_now: bool = false,
    /// Nombres asignados con `=` dentro del `for` interno.
    inner_plain: std.StringHashMapUnmanaged(void) = .empty,

    fn fail(an: *Ana) void {
        an.ok = false;
    }

    /// Una lista de listas usada en el bucle (`a[i][k]`, `c[i][j] = v`).
    fn useList2(an: *Ana, target: *Node, row: *Node, col: *Node, write: bool) void {
        if (target.kind != .identifier) return an.fail();
        const nm = target.data.identifier.name;
        const k = list2Kind(an.cg, target) orelse return an.fail();
        if (kindOf(an.cg, row) != .int or kindOf(an.cg, col) != .int) return an.fail();
        const gop = an.p.lists2.getOrPut(an.a, nm) catch return an.fail();
        if (!gop.found_existing) gop.value_ptr.* = .{ .name = nm, .kind = k, .node = target };
        if (write) gop.value_ptr.written = true;
        an.p.written2.append(an.a, .{ .list = nm, .row = row, .col = col, .write = write }) catch an.fail();
        an.expr(row);
        an.expr(col);
    }

    /// Una lista usada en el bucle (`xs[i]`, `len(xs)`, `ys[i] = v`).
    fn useList(an: *Ana, target: *Node, index: ?*Node, write: bool) void {
        if (target.kind != .identifier) return an.fail();
        const nm = target.data.identifier.name;
        const k = listKind(an.cg, target) orelse return an.fail();
        const gop = an.p.lists.getOrPut(an.a, nm) catch return an.fail();
        if (!gop.found_existing) gop.value_ptr.* = .{ .name = nm, .kind = k, .node = target };
        if (write) gop.value_ptr.written = true;
        if (index) |ix| {
            an.p.written_idx.append(an.a, .{ .list = nm, .index = ix, .in_inner = an.inner_now }) catch an.fail();
            an.expr(ix);
        }
    }

    fn put(an: *Ana, m: *std.StringHashMapUnmanaged(void), name: []const u8) void {
        m.put(an.a, name, {}) catch an.fail();
    }

    /// Primera pasada: qué se escribe y qué se lee, y que todo esté en el
    /// subconjunto.
    fn stmts(an: *Ana, body: []*Node, in_inner: bool) void {
        for (body) |s| an.stmt(s, in_inner);
    }

    fn stmt(an: *Ana, s: *Node, in_inner: bool) void {
        if (!an.ok) return;
        an.inner_now = in_inner;
        switch (s.kind) {
            .assign => {
                const a = s.data.assign;
                if (a.extra_targets.len > 0 or a.bare_annot) return an.fail();
                if (a.target_node) |tn| {
                    // `ys[i] = v`: el valor tiene el tipo del elemento.
                    if (tn.kind != .index) return an.fail();
                    const ix = tn.data.index;
                    if (ix.target.kind == .index) {
                        // c[i][j] = v
                        const inner = ix.target.data.index;
                        an.useList2(inner.target, inner.index, ix.index, true);
                        const k = list2Kind(an.cg, inner.target) orelse return an.fail();
                        const vk = kindOf(an.cg, a.value) orelse return an.fail();
                        if (vk != k and !(k == .float and vk == .int)) return an.fail();
                        an.expr(a.value);
                        return;
                    }
                    an.useList(ix.target, ix.index, true);
                    const k = listKind(an.cg, ix.target) orelse return an.fail();
                    const vk = kindOf(an.cg, a.value) orelse return an.fail();
                    if (vk != k and !(k == .float and vk == .int)) return an.fail();
                    an.expr(a.value);
                    return;
                }
                if (a.target.len == 0) return an.fail();
                an.put(&an.assigned, a.target);
                if (in_inner) {
                    an.put(&an.inner_assigned, a.target);
                    an.put(&an.inner_plain, a.target);
                }
                an.expr(a.value);
            },
            .aug_assign => {
                const a = s.data.aug_assign;
                switch (a.op) {
                    .add, .sub, .mul, .div, .floordiv, .mod => {},
                    else => return an.fail(),
                }
                if (a.target_node) |tn| {
                    // `ys[i] += v`: lee y escribe la casilla de la vuelta.
                    if (tn.kind != .index) return an.fail();
                    const ix = tn.data.index;
                    an.useList(ix.target, ix.index, true);
                    const k = listKind(an.cg, ix.target) orelse return an.fail();
                    const vk = kindOf(an.cg, a.value) orelse return an.fail();
                    // El elemento no cambia de tipo.
                    if (k == .int and (vk == .float or a.op == .div)) return an.fail();
                    an.expr(a.value);
                    return;
                }
                an.put(&an.augmented, a.target);
                if (in_inner) an.put(&an.inner_assigned, a.target);
                an.expr(a.value);
            },
            .if_stmt => {
                const f = s.data.if_stmt;
                an.expr(f.cond);
                an.stmts(f.then_body, in_inner);
                if (f.else_body) |eb| an.stmts(eb, in_inner);
            },
            .while_stmt => {
                const w = s.data.while_stmt;
                if (w.orelse_body != null) return an.fail();
                an.expr(w.cond);
                an.stmts(w.body, in_inner);
            },
            .for_stmt => {
                const f = s.data.for_stmt;
                if (!in_inner and an.p.inner == s) {
                    // El `for` interno elegido: sus vueltas van en lanes.
                    for (f.iter.data.call.args) |x| an.expr(x);
                    an.put(&an.assigned, f.var_name);
                    an.put(&an.inner_assigned, f.var_name);
                    an.stmts(f.body, true);
                    return;
                }
                // Un `for` dentro de las lanes: cada grupo de lanes lo
                // recorre entero. Paso literal (se sabe hacia dónde va).
                const in_lanes = in_inner or an.p.inner == null;
                if (!in_lanes or f.orelse_body != null or !isRange(f.iter)) return an.fail();
                const args = f.iter.data.call.args;
                if (args.len == 3 and (args[2].kind != .int_literal or args[2].data.int_literal.value == 0)) return an.fail();
                for (args) |x| an.expr(x);
                an.put(&an.assigned, f.var_name);
                if (in_inner) an.put(&an.inner_assigned, f.var_name);
                an.p.nested.put(an.a, s, false) catch return an.fail();
                an.stmts(f.body, in_inner);
            },
            .pass_stmt => {},
            else => an.fail(),
        }
    }

    fn expr(an: *Ana, e: *Node) void {
        if (!an.ok) return;
        if (kindOf(an.cg, e) == null) return an.fail();
        switch (e.kind) {
            .int_literal => if (e.data.int_literal.value > std.math.maxInt(i64) or e.data.int_literal.value < std.math.minInt(i64)) an.fail(),
            .float_literal, .bool_literal => {},
            .identifier => an.put(&an.read, e.data.identifier.name),
            .index => {
                const ix = e.data.index;
                if (ix.index.kind == .slice) return an.fail();
                if (ix.target.kind == .index) {
                    // a[i][k]
                    const inner = ix.target.data.index;
                    if (inner.index.kind == .slice) return an.fail();
                    return an.useList2(inner.target, inner.index, ix.index, false);
                }
                if (kindOf(an.cg, ix.index) != .int) return an.fail();
                // Todos los accesos quedan anotados: si la lista resulta
                // escrita, sus lecturas tienen que ser de la casilla de la
                // vuelta (se comprueba en `plan`).
                an.useList(ix.target, ix.index, false);
            },
            .binary_op => {
                const b = e.data.binary_op;
                switch (b.op) {
                    .add, .sub, .mul, .div, .floordiv, .mod, .eq, .neq, .lt, .gt, .le, .ge => {},
                    .logic_and, .logic_or => {
                        if (kindOf(an.cg, b.left) != .boolean or kindOf(an.cg, b.right) != .boolean) return an.fail();
                    },
                    .pow => {
                        // Solo potencias pequeñas literales: multiplicaciones.
                        if (b.right.kind != .int_literal) return an.fail();
                        const x = b.right.data.int_literal.value;
                        if (x < 1 or x > 4) return an.fail();
                    },
                    else => return an.fail(),
                }
                an.expr(b.left);
                an.expr(b.right);
            },
            .unary_op => {
                const u = e.data.unary_op;
                switch (u.op) {
                    .neg => {},
                    .not => if (kindOf(an.cg, u.operand) != .boolean) return an.fail(),
                    else => return an.fail(),
                }
                an.expr(u.operand);
            },
            .chained_cmp => {
                for (e.data.chained_cmp.ops) |op| switch (op) {
                    .eq, .neq, .lt, .gt, .le, .ge => {},
                    else => return an.fail(),
                };
                for (e.data.chained_cmp.operands) |o| an.expr(o);
            },
            .if_expr => {
                const f = e.data.if_expr;
                an.expr(f.cond);
                an.expr(f.then_val);
                an.expr(f.else_val);
            },
            .call => {
                const c = e.data.call;
                if (c.callee.kind != .identifier or c.kwargs.len > 0 or c.star_args != null) return an.fail();
                const name = c.callee.data.identifier.name;
                if (std.mem.eql(u8, name, "len")) {
                    if (c.args.len != 1 or an.cg.m.classes.contains(name)) return an.fail();
                    return an.useList(c.args[0], null, false);
                }
                if (mathFn(name)) |mf| {
                    if (c.args.len != mf.args) return an.fail();
                    for (c.args) |x| {
                        const xk = kindOf(an.cg, x) orelse return an.fail();
                        if (xk == .boolean) return an.fail();
                    }
                    for (c.args) |x| an.expr(x);
                    return;
                }
                const one = std.mem.eql(u8, name, "abs") or std.mem.eql(u8, name, "float") or std.mem.eql(u8, name, "__zy_math_sqrt");
                const two = std.mem.eql(u8, name, "min") or std.mem.eql(u8, name, "max");
                if (one and c.args.len != 1) return an.fail();
                if (two) {
                    if (c.args.len != 2) return an.fail();
                    if (kindOf(an.cg, c.args[0]) != kindOf(an.cg, c.args[1])) return an.fail();
                }
                if (!one and !two) return an.fail();
                if (an.cg.m.classes.contains(name)) return an.fail();
                for (c.args) |x| an.expr(x);
            },
            else => an.fail(),
        }
    }
};

/// Segunda pasada: cada lectura de una variable del bucle ocurre después de
/// que la vuelta la haya asignado (si no, arrastraría el valor de la vuelta
/// anterior: las vueltas no serían independientes).
const Def = struct {
    an: *Ana,
    fn stmts(d: *Def, body: []*Node, da: *std.StringHashMapUnmanaged(void)) void {
        for (body) |s| d.stmt(s, da);
    }
    fn uses(d: *Def, e: *Node, da: *std.StringHashMapUnmanaged(void)) void {
        const Ctx = struct { d: *Def, da: *std.StringHashMapUnmanaged(void) };
        const visit = struct {
            fn f(c: Ctx, n: *Node) void {
                if (n.kind == .identifier) {
                    const nm = n.data.identifier.name;
                    const an = c.d.an;
                    if ((an.assigned.contains(nm) or an.augmented.contains(nm)) and !an.p.reds.contains(nm) and !c.da.contains(nm)) an.fail();
                    return;
                }
                ast.forEachChild(n, c, f);
            }
        }.f;
        visit(.{ .d = d, .da = da }, e);
    }
    fn copy(d: *Def, da: *std.StringHashMapUnmanaged(void)) std.StringHashMapUnmanaged(void) {
        return da.clone(d.an.a) catch blk: {
            d.an.fail();
            break :blk .empty;
        };
    }
    fn stmt(d: *Def, s: *Node, da: *std.StringHashMapUnmanaged(void)) void {
        const an = d.an;
        if (!an.ok) return;
        switch (s.kind) {
            .assign => {
                d.uses(s.data.assign.value, da);
                if (s.data.assign.target_node) |tn| {
                    d.uses(tn, da);
                    return;
                }
                da.put(an.a, s.data.assign.target, {}) catch an.fail();
            },
            .aug_assign => {
                const a = s.data.aug_assign;
                d.uses(a.value, da);
                if (a.target_node) |tn| {
                    d.uses(tn, da);
                    return;
                }
                if (!an.p.reds.contains(a.target) and !da.contains(a.target)) an.fail();
            },
            .if_stmt => {
                const f = s.data.if_stmt;
                d.uses(f.cond, da);
                var t = d.copy(da);
                d.stmts(f.then_body, &t);
                var e = d.copy(da);
                if (f.else_body) |eb| d.stmts(eb, &e);
                // Asignado después del `if`: lo que asignan las dos ramas.
                var it = t.keyIterator();
                while (it.next()) |k| {
                    if (e.contains(k.*)) da.put(an.a, k.*, {}) catch an.fail();
                }
            },
            .while_stmt => {
                const w = s.data.while_stmt;
                d.uses(w.cond, da);
                var b = d.copy(da);
                d.stmts(w.body, &b);
            },
            .for_stmt => {
                const f = s.data.for_stmt;
                for (f.iter.data.call.args) |x| d.uses(x, da);
                var b = d.copy(da);
                b.put(an.a, f.var_name, {}) catch an.fail();
                d.stmts(f.body, &b);
            },
            else => {},
        }
    }
};

/// ¿Aparece `name` en la función fuera del bucle?
/// El bucle original mientras se planifica su forma reescrita (lo pone
/// stmt.zig alrededor de la llamada a `plan`).
pub var alt_loop: ?*Node = null;

fn usedOutside(body: []const *Node, loop: *Node, name: []const u8) bool {
    const Ctx = struct { loop: *Node, name: []const u8, hit: *bool };
    const visit = struct {
        fn f(c: Ctx, n: *Node) void {
            if (n == c.loop or c.hit.*) return;
            // El bucle original de una forma reescrita (`for x in xs` como
            // bucle por índice, ver stmt.zig `listForAsRange`): es el mismo.
            if (alt_loop != null and n == alt_loop.?) return;
            const hit = switch (n.kind) {
                .identifier => std.mem.eql(u8, n.data.identifier.name, c.name),
                .assign => n.data.assign.target_node == null and std.mem.eql(u8, n.data.assign.target, c.name),
                .aug_assign => n.data.aug_assign.target_node == null and std.mem.eql(u8, n.data.aug_assign.target, c.name),
                .for_stmt => std.mem.eql(u8, n.data.for_stmt.var_name, c.name),
                .tuple_unpack => blk: {
                    for (n.data.tuple_unpack.targets) |t| if (std.mem.eql(u8, t, c.name)) break :blk true;
                    break :blk false;
                },
                .global_stmt, .nonlocal_stmt => blk: {
                    const ns = if (n.kind == .global_stmt) n.data.global_stmt.names else n.data.nonlocal_stmt.names;
                    for (ns) |t| if (std.mem.eql(u8, t, c.name)) break :blk true;
                    break :blk false;
                },
                else => false,
            };
            if (hit) {
                c.hit.* = true;
                return;
            }
            ast.forEachChild(n, c, f);
        }
    }.f;
    var hit = false;
    for (body) |s| visit(.{ .loop = loop, .name = name, .hit = &hit }, s);
    return hit;
}

/// Kind de una variable del bucle: el de todas sus asignaciones, que tienen
/// que coincidir.
fn localKinds(cg: *Codegen, an: *Ana, body: []*Node) void {
    for (body) |s| {
        if (!an.ok) return;
        switch (s.kind) {
            .assign => {
                const a = s.data.assign;
                if (a.target_node != null) continue;
                const k = kindOf(cg, s) orelse kindOf(cg, a.value) orelse return an.fail();
                const gop = an.p.locals.getOrPut(an.a, a.target) catch return an.fail();
                if (gop.found_existing) {
                    if (gop.value_ptr.kind != k) return an.fail();
                } else gop.value_ptr.* = .{ .kind = k, .width = 0 };
            },
            .if_stmt => {
                localKinds(cg, an, s.data.if_stmt.then_body);
                if (s.data.if_stmt.else_body) |eb| localKinds(cg, an, eb);
            },
            .while_stmt => localKinds(cg, an, s.data.while_stmt.body),
            .for_stmt => {
                const gop = an.p.locals.getOrPut(an.a, s.data.for_stmt.var_name) catch return an.fail();
                // Dos `for k` seguidos usan el mismo nombre: vale si es entero.
                if (gop.found_existing and gop.value_ptr.kind != .int) return an.fail();
                if (!gop.found_existing) gop.value_ptr.* = .{ .kind = .int, .width = 0 };
                localKinds(cg, an, s.data.for_stmt.body);
            },
            else => {},
        }
    }
}

/// ¿Se puede transformar este `for`? Devuelve el plan, o null.
pub fn plan(cg: *Codegen, node: *Node, scope: *Scope) ?*Plan {
    if (codegen.spmd_off) return null;
    const fn_body = cg.spmd_fn_body orelse return null;
    if (cg.spmd_done.contains(node)) return null;
    if (cg.cur_captures != null) return null;
    // Un `while` contado convertido en `for` escribe el contador al salir
    // (stmt.zig, emitCountedWhile): eso no es una vuelta independiente.
    if (cg.range_writeback != null) return null;
    const f = node.data.for_stmt;
    if (f.orelse_body != null or !isRange(f.iter)) return null;
    const a = cg.arena;
    const p = a.create(Plan) catch return null;
    p.* = .{ .outer = node, .inner = null };

    // El `for` interno: uno solo, directamente en el cuerpo, sin más `for`
    // dentro. Si no hay ninguno, el bucle entero va en lanes.
    var nfor: usize = 0;
    for (f.body) |s| if (s.kind == .for_stmt) {
        nfor += 1;
        p.inner = s;
    };
    if (nfor > 1) return null;
    if (p.inner) |in| {
        const fi = in.data.for_stmt;
        if (fi.orelse_body != null or !isRange(fi.iter)) return null;
    }
    // Lo que va en lanes: el `for` interno, o el bucle entero.
    // Un cuerpo en lanes que va mejor en escalar: con `for` interno, el
    // interno en escalar y el externo repartido entre núcleos; sin él, el
    // bucle se deja como está (un solo nivel en escalar no gana nada).
    if (intHeavy(cg, if (p.inner) |in| in.data.for_stmt.body else f.body)) {
        if (p.inner == null) p.vmul_only = true else p.lw = 1;
    }

    var an: Ana = .{ .cg = cg, .a = a, .p = p };
    // Los límites del bucle externo los calcula el código normal antes de
    // la región (`range(len(xs))` vale): solo tienen que ser enteros.
    for (f.iter.data.call.args) |x| if (kindOf(cg, x) != .int) return null;
    const bound_reads: std.StringHashMapUnmanaged(void) = .empty;
    an.put(&an.assigned, f.var_name);
    an.stmts(f.body, false);
    if (!an.ok) return null;

    // Una lista escrita: cada vuelta toca solo su casilla (`ys[i]`, con `i`
    // la variable del bucle externo, fuera del `for` interno), y se lee solo
    // ahí. Así ninguna vuelta ve lo que escribe otra.
    for (p.written_idx.items) |wi| {
        const l = p.lists.get(wi.list).?;
        if (!l.written) continue;
        if (wi.index.kind != .identifier or !std.mem.eql(u8, wi.index.data.identifier.name, f.var_name)) return null;
        if (wi.in_inner) return null;
    }
    // (`len(ys)` sí vale: solo se asignan casillas, el tamaño no cambia.)

    // Acumuladores: solo `+=`/`-=`, nunca asignados ni leídos, y definidos
    // fuera (en Python `x += 1` sin `x` previo es un error). Enteros
    // (exactos en cualquier orden) o floats (se suman por tramos, en orden:
    // el mismo resultado con cualquier número de núcleos).
    var ait = an.augmented.keyIterator();
    while (ait.next()) |k| {
        const nm = k.*;
        if (an.assigned.contains(nm)) continue; // variable del bucle
        if (an.read.contains(nm)) return null;
        if (!usedOutside(fn_body, node, nm)) return null;
        if (cg.addr_taken.contains(nm)) return null;
        const t = scope.lookup(nm) orelse return null;
        const rk: Kind = switch (t.kind) {
            .int => .int,
            .float => if (t.float.bits == 64) .float else return null,
            else => return null,
        };
        p.reds.put(a, nm, rk) catch return null;
    }
    if (!augOpsAreReductions(cg, p, f.body)) return null;

    localKinds(cg, &an, f.body);
    if (!an.ok) return null;
    const lv = p.locals.getOrPut(a, f.var_name) catch return null;
    if (lv.found_existing) return null;
    lv.value_ptr.* = .{ .kind = .int, .width = 0 };
    // Toda variable escrita con `+=` que no es acumulador tiene que tener un
    // kind por su `=` (se lee antes de sumarse: lo comprueba `Def`).
    var ait2 = an.augmented.keyIterator();
    while (ait2.next()) |k| {
        if (p.reds.contains(k.*)) continue;
        if (!p.locals.contains(k.*)) return null;
    }
    if (!augKeepsKind(cg, p, f.body)) return null;

    // Acumuladores del `for` interno (matriz por vector: `s = 0.0`, luego
    // `for j: s += a[i][j] * v[j]`, luego `out[i] = s`).
    if (p.inner) |in| {
        const ib = in.data.for_stmt.body;
        var iit0 = an.inner_assigned.keyIterator();
        while (iit0.next()) |k| {
            const nm = k.*;
            if (p.reds.contains(nm) or an.inner_plain.contains(nm)) continue;
            if (findReadIn(ib, nm) != null) continue;
            if (!assignedOutsideInner(f.body, in, nm)) continue;
            const l = p.locals.get(nm) orelse continue;
            if (l.kind == .boolean) continue;
            if (!augOnlyAddSub(ib, nm)) return null;
            p.ireds.put(a, nm, l.kind) catch return null;
        }
    }

    // Anchuras: con `for` interno, lo del cuerpo externo va de a una vuelta
    // (1 lane) y lo del interno en lanes (L); sin él, todo en lanes.
    var lit = p.locals.iterator();
    while (lit.next()) |e| {
        const nm = e.key_ptr.*;
        if (p.inner == null or (an.inner_assigned.contains(nm) and !p.ireds.contains(nm))) {
            e.value_ptr.width = p.lw;
            e.value_ptr.lane = true;
        } else {
            e.value_ptr.width = 1;
        }
        // Las variables del bucle no se ven fuera de él.
        if (usedOutside(fn_body, node, nm)) return null;
        if (cg.addr_taken.contains(nm) or bound_reads.contains(nm)) return null;
    }

    // Los `for` dentro de las lanes (en orden: de fuera hacia dentro): si
    // sus límites son iguales en todas las lanes y su variable no se lee
    // fuera de él, el contador es un escalar.
    for (p.nested.keys(), p.nested.values()) |fnode, *uniform| {
        const fs = fnode.data.for_stmt;
        var all = true;
        for (fs.iter.data.call.args) |x| if (!laneUniform(p, x)) {
            all = false;
        };
        const region = if (p.inner) |in| in.data.for_stmt.body else f.body;
        if (all and countReads(region, fs.var_name) == countReads(fs.body, fs.var_name) and
            p.locals.get(fs.var_name).?.kind == .int and !loopVarReused(p, fnode))
        {
            uniform.* = true;
            p.locals.getPtr(fs.var_name).?.* = .{ .kind = .int, .width = 1, .lane = false, .nested = true };
        }
    }

    // Unroll-and-jam: los límites del `for` interno y de algún `for` anidado
    // de contador escalar dentro de él no dependen de la vuelta externa.
    if (p.inner) |in| {
        var inner_ok = true;
        for (in.data.for_stmt.iter.data.call.args) |x| if (!readsNoLocals(p, x)) {
            inner_ok = false;
        };
        if (inner_ok) {
            for (p.nested.keys(), p.nested.values()) |fnode, uni| {
                if (!uni) continue;
                var ok = true;
                for (fnode.data.for_stmt.iter.data.call.args) |x| if (!readsNoLocals(p, x)) {
                    ok = false;
                };
                if (ok) p.jam = JAM;
            }
        }
    }

    // Una lista de listas escrita: solo `c[i][j]`, con `i` la variable del
    // bucle externo y `j` la del interno de paso 1 (cada vuelta, su casilla).
    for (p.written2.items) |wi| {
        const l = p.lists2.get(wi.list).?;
        if (!l.written) continue;
        const in = p.inner orelse return null;
        const fi = in.data.for_stmt;
        if (!unitStep(fi.iter.data.call.args)) return null;
        if (wi.row.kind != .identifier or !std.mem.eql(u8, wi.row.data.identifier.name, f.var_name)) return null;
        if (wi.col.kind != .identifier or !std.mem.eql(u8, wi.col.data.identifier.name, fi.var_name)) return null;
    }
    if (p.inner) |in| {
        // Lo escrito dentro del interno no puede leerse en el externo fuera
        // de él (tiene un valor por lane).
        var outer_reads: std.StringHashMapUnmanaged(void) = .empty;
        var oan: Ana = .{ .cg = cg, .a = a, .p = p };
        for (f.body) |s| {
            if (s == in) {
                for (s.data.for_stmt.iter.data.call.args) |x| oan.expr(x);
                continue;
            }
            oan.stmt(s, false);
        }
        outer_reads = oan.read;
        var iit = an.inner_assigned.keyIterator();
        while (iit.next()) |k| {
            if (p.reds.contains(k.*) or p.ireds.contains(k.*)) continue;
            if (outer_reads.contains(k.*)) return null;
            if (oan.assigned.contains(k.*) or oan.augmented.contains(k.*)) return null;
        }
    }

    // Asignación antes de uso, en cada vuelta.
    var def: Def = .{ .an = &an };
    var da: std.StringHashMapUnmanaged(void) = .empty;
    da.put(a, f.var_name, {}) catch return null;
    def.stmts(f.body, &da);
    if (!an.ok) return null;

    // Lo demás que se lee es uniforme: un escalar que existía antes.
    var rit = an.read.keyIterator();
    var names = std.ArrayListUnmanaged([]const u8).empty;
    while (rit.next()) |k| names.append(a, k.*) catch return null;
    for (names.items) |nm| {
        if (p.locals.contains(nm) or p.reds.contains(nm) or p.lists.contains(nm) or p.lists2.contains(nm)) continue;
        if (p.uniforms.contains(nm)) continue;
        const rn = findRead(f.iter, nm) orelse findReadIn(f.body, nm) orelse return null;
        const k = kindOf(cg, rn) orelse return null;
        p.uniforms.put(a, nm, .{ .name = nm, .kind = k, .node = rn }) catch return null;
    }
    return p;
}

/// `x -= v` / `x += v` en acumuladores; ningún otro operador.
fn augOpsAreReductions(cg: *Codegen, p: *Plan, body: []*Node) bool {
    for (body) |s| {
        switch (s.kind) {
            .aug_assign => {
                const a = s.data.aug_assign;
                if (p.reds.get(a.target)) |rk| {
                    if (a.op != .add and a.op != .sub) return false;
                    const vk = kindOf(cg, a.value) orelse return false;
                    // Un entero que recibe un float pasaría a ser float.
                    if (rk == .int and vk == .float) return false;
                }
            },
            .if_stmt => {
                if (!augOpsAreReductions(cg, p, s.data.if_stmt.then_body)) return false;
                if (s.data.if_stmt.else_body) |eb| if (!augOpsAreReductions(cg, p, eb)) return false;
            },
            .while_stmt => if (!augOpsAreReductions(cg, p, s.data.while_stmt.body)) return false,
            .for_stmt => if (!augOpsAreReductions(cg, p, s.data.for_stmt.body)) return false,
            else => {},
        }
    }
    return true;
}

/// `x op= v` sobre una variable del bucle no cambia su tipo (si lo cambiara,
/// en Python la variable pasaría a guardar otra cosa).
fn augKeepsKind(cg: *Codegen, p: *Plan, body: []*Node) bool {
    for (body) |s| {
        switch (s.kind) {
            .aug_assign => {
                const a = s.data.aug_assign;
                if (a.target_node != null or p.reds.contains(a.target)) continue;
                const l = p.locals.get(a.target) orelse return false;
                if (l.kind == .boolean) return false;
                const vk = kindOf(cg, a.value) orelse return false;
                const r: Kind = if (a.op == .div or l.kind == .float or vk == .float) .float else .int;
                if (r != l.kind) return false;
            },
            .if_stmt => {
                if (!augKeepsKind(cg, p, s.data.if_stmt.then_body)) return false;
                if (s.data.if_stmt.else_body) |eb| if (!augKeepsKind(cg, p, eb)) return false;
            },
            .while_stmt => if (!augKeepsKind(cg, p, s.data.while_stmt.body)) return false,
            .for_stmt => if (!augKeepsKind(cg, p, s.data.for_stmt.body)) return false,
            else => {},
        }
    }
    return true;
}

fn findRead(e: *Node, name: []const u8) ?*Node {
    const Ctx = struct { name: []const u8, out: *?*Node };
    const visit = struct {
        fn f(c: Ctx, n: *Node) void {
            if (c.out.* != null) return;
            if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, c.name)) {
                c.out.* = n;
                return;
            }
            ast.forEachChild(n, c, f);
        }
    }.f;
    var out: ?*Node = null;
    visit(.{ .name = name, .out = &out }, e);
    return out;
}

fn findReadIn(body: []*Node, name: []const u8) ?*Node {
    for (body) |s| if (findRead(s, name)) |n| return n;
    return null;
}

// ── Análisis finos para la emisión ──────────────────────────────────────

/// Lecturas de `name` en `body` (un `x += v` también lee `x`).
fn countReads(body: []*Node, name: []const u8) usize {
    const Ctx = struct { name: []const u8, n: *usize };
    const visit = struct {
        fn f(c: Ctx, n: *Node) void {
            switch (n.kind) {
                .identifier => if (std.mem.eql(u8, n.data.identifier.name, c.name)) {
                    c.n.* += 1;
                },
                .aug_assign => if (n.data.aug_assign.target_node == null and std.mem.eql(u8, n.data.aug_assign.target, c.name)) {
                    c.n.* += 1;
                },
                else => {},
            }
            ast.forEachChild(n, c, f);
        }
    }.f;
    var n: usize = 0;
    for (body) |s| visit(.{ .name = name, .n = &n }, s);
    return n;
}

fn readsIn(e: *Node, name: []const u8) bool {
    return findRead(e, name) != null;
}

/// Recorre `body` en orden: ¿se asigna `name` antes de cada lectura?
fn daBeforeRead(body: []*Node, name: []const u8, assigned: *bool) bool {
    for (body) |s| {
        switch (s.kind) {
            .assign => {
                if (!assigned.* and readsIn(s.data.assign.value, name)) return false;
                if (s.data.assign.target_node == null and std.mem.eql(u8, s.data.assign.target, name)) assigned.* = true;
                if (s.data.assign.target_node) |tn| if (!assigned.* and readsIn(tn, name)) return false;
            },
            .aug_assign => {
                const a = s.data.aug_assign;
                if (!assigned.* and (readsIn(a.value, name) or (a.target_node == null and std.mem.eql(u8, a.target, name)))) return false;
                if (a.target_node) |tn| if (!assigned.* and readsIn(tn, name)) return false;
            },
            .if_stmt => {
                const f = s.data.if_stmt;
                if (!assigned.* and readsIn(f.cond, name)) return false;
                var t = assigned.*;
                if (!daBeforeRead(f.then_body, name, &t)) return false;
                var el = assigned.*;
                if (f.else_body) |eb| if (!daBeforeRead(eb, name, &el)) return false;
                assigned.* = t and el;
            },
            .while_stmt => {
                const w = s.data.while_stmt;
                if (!assigned.* and readsIn(w.cond, name)) return false;
                // Una lectura al principio del cuerpo de algo asignado al final
                // leería lo de la vuelta anterior: `b` empieza como al entrar.
                var b = assigned.*;
                if (!daBeforeRead(w.body, name, &b)) return false;
            },
            .for_stmt => {
                const f = s.data.for_stmt;
                if (!assigned.*) {
                    for (f.iter.data.call.args) |x| if (readsIn(x, name)) return false;
                }
                var b = assigned.*;
                if (!daBeforeRead(f.body, name, &b)) return false;
            },
            else => {},
        }
    }
    return true;
}

/// `x += 1` en un `while` cuya condición exige `x < U` (conjunción de
/// primer nivel), con `U` que no cambia en el bucle y un único `+= 1` sobre
/// `x` en la vuelta: `x + 1 <= U`, no puede desbordar.
fn safeIncs(cg: *Codegen, a: std.mem.Allocator, w: *Node, out: *std.StringHashMapUnmanaged(void)) void {
    const wl = w.data.while_stmt;
    var conj = std.ArrayListUnmanaged(*Node).empty;
    collectConj(a, wl.cond, &conj);
    for (conj.items) |c| {
        if (c.kind != .binary_op) continue;
        const b = c.data.binary_op;
        var x: ?[]const u8 = null;
        var bound: ?*Node = null;
        if (b.op == .lt and b.left.kind == .identifier) {
            x = b.left.data.identifier.name;
            bound = b.right;
        } else if (b.op == .gt and b.right.kind == .identifier) {
            x = b.right.data.identifier.name;
            bound = b.left;
        }
        const name = x orelse continue;
        if (kindOf(cg, b.left) != .int or kindOf(cg, b.right) != .int) continue;
        // Lo que `U` lee no se escribe en la vuelta.
        if (writesAny(wl.body, bound.?)) continue;
        // Un solo `x += 1` y ninguna otra escritura de `x`.
        var incs: usize = 0;
        var others: usize = 0;
        countWrites(wl.body, name, &incs, &others);
        if (incs == 1 and others == 0) out.put(a, name, {}) catch {};
    }
}

fn collectConj(a: std.mem.Allocator, e: *Node, out: *std.ArrayListUnmanaged(*Node)) void {
    if (e.kind == .binary_op and e.data.binary_op.op == .logic_and) {
        collectConj(a, e.data.binary_op.left, out);
        collectConj(a, e.data.binary_op.right, out);
        return;
    }
    out.append(a, e) catch {};
}

fn countWrites(body: []*Node, name: []const u8, incs: *usize, others: *usize) void {
    for (body) |s| {
        switch (s.kind) {
            .assign => if (s.data.assign.target_node == null and std.mem.eql(u8, s.data.assign.target, name)) {
                others.* += 1;
            },
            .aug_assign => {
                const a = s.data.aug_assign;
                if (a.target_node != null or !std.mem.eql(u8, a.target, name)) continue;
                if (a.op == .add and a.value.kind == .int_literal and a.value.data.int_literal.value == 1) incs.* += 1 else others.* += 1;
            },
            // Dentro de otro bucle podría sumar más de una vez por vuelta.
            .while_stmt, .for_stmt => {
                var i: usize = 0;
                var o: usize = 0;
                countWrites(if (s.kind == .while_stmt) s.data.while_stmt.body else s.data.for_stmt.body, name, &i, &o);
                others.* += i + o;
            },
            .if_stmt => {
                countWrites(s.data.if_stmt.then_body, name, incs, others);
                if (s.data.if_stmt.else_body) |eb| countWrites(eb, name, incs, others);
            },
            else => {},
        }
    }
}

/// ¿Escribe `body` alguna variable que `e` lee?
fn writesAny(body: []*Node, e: *Node) bool {
    const Ctx = struct { body: []*Node, hit: *bool };
    const visit = struct {
        fn f(c: Ctx, n: *Node) void {
            if (c.hit.* ) return;
            if (n.kind == .identifier) {
                var i: usize = 0;
                var o: usize = 0;
                countWrites(c.body, n.data.identifier.name, &i, &o);
                if (i + o > 0) c.hit.* = true;
                return;
            }
            ast.forEachChild(n, c, f);
        }
    }.f;
    var hit = false;
    visit(.{ .body = body, .hit = &hit }, e);
    return hit;
}

/// ¿Puede la emisión de `e` anotar una anomalía (`bad`)?
fn exprChecks(cg: *Codegen, e: *Node) bool {
    switch (e.kind) {
        // Una lectura de lista comprueba límites.
        .index => return true,
        .binary_op => {
            const b = e.data.binary_op;
            const k = kindOf(cg, e);
            switch (b.op) {
                .div => return true,
                .floordiv, .mod => if (!(k == .int and posIntLit(b.right))) return true,
                .add, .sub, .mul => if (k == .int) return true,
                .pow => if (k == .int) return true,
                else => {},
            }
            return exprChecks(cg, b.left) or exprChecks(cg, b.right);
        },
        .unary_op => {
            const u = e.data.unary_op;
            if (u.op == .neg and kindOf(cg, e) == .int) return true;
            return exprChecks(cg, u.operand);
        },
        .call => {
            const c = e.data.call;
            const name = c.callee.data.identifier.name;
            if (std.mem.eql(u8, name, "__zy_math_sqrt")) return true;
            if (mathFn(name)) |mf| if (mathChecks(mf)) return true;
            if (std.mem.eql(u8, name, "abs") and kindOf(cg, e) == .int) return true;
            for (c.args) |x| if (exprChecks(cg, x)) return true;
            return false;
        },
        .chained_cmp => {
            for (e.data.chained_cmp.operands) |o| if (exprChecks(cg, o)) return true;
            return false;
        },
        .if_expr => {
            const f = e.data.if_expr;
            return exprChecks(cg, f.cond) or exprChecks(cg, f.then_val) or exprChecks(cg, f.else_val);
        },
        else => return false,
    }
}

fn bodyChecks(cg: *Codegen, p: *Plan, safe: *const std.StringHashMapUnmanaged(void), body: []*Node) bool {
    for (body) |s| {
        switch (s.kind) {
            .assign => if (s.data.assign.target_node != null or exprChecks(cg, s.data.assign.value)) return true,
            .aug_assign => {
                const a = s.data.aug_assign;
                if (a.target_node != null) return true;
                if (p.reds.get(a.target) orelse p.ireds.get(a.target)) |rk| {
                    if (rk == .int and !smallRed(cg, a)) return true;
                    if (exprChecks(cg, a.value)) return true;
                    continue;
                }
                if (safe.contains(a.target)) continue;
                if (exprChecks(cg, a.value)) return true;
                const l = p.locals.get(a.target) orelse return true;
                if (l.kind == .int or a.op == .div or a.op == .floordiv or a.op == .mod) return true;
            },
            .if_stmt => {
                const f = s.data.if_stmt;
                if (exprChecks(cg, f.cond) or bodyChecks(cg, p, safe, f.then_body)) return true;
                if (f.else_body) |eb| if (bodyChecks(cg, p, safe, eb)) return true;
            },
            .while_stmt => {
                const w = s.data.while_stmt;
                if (exprChecks(cg, w.cond) or bodyChecks(cg, p, safe, w.body)) return true;
            },
            .for_stmt => return true,
            else => {},
        }
    }
    return false;
}

// ── Emisión ─────────────────────────────────────────────────────────────

const Em = struct {
    cg: *Codegen,
    p: *Plan,
    /// Las sentencias de una vuelta (del bucle en lanes o de la vuelta
    /// externa): donde se buscan las lecturas de una variable.
    region: []*Node = &.{},
    /// El cuerpo que se está emitiendo (el de la vuelta, un `if` o un
    /// `while`): una asignación a una variable que solo vive en él no
    /// necesita conservar el valor de las lanes inactivas.
    body: []*Node = &.{},
    /// Variables con un `+= 1` que no puede desbordar (ver `safeIncs`).
    safe: std.StringHashMapUnmanaged(void) = .empty,
    /// La variable del bucle que va en lanes, la expresión escalar de su
    /// valor en la primera lane, y si su paso es 1 (sabido al compilar):
    /// entonces `xs[v + c]` son casillas contiguas.
    lane_var: ?[]const u8 = null,
    lane_first: []const u8 = "",
    lane_unit: bool = false,
    /// Profundidad de `intBits` a través de variables (corta ciclos).
    bits_depth: u8 = 0,
    /// La máscara de la vuelta en lanes (solo apaga las lanes de la cola,
    /// más allá del final del rango). Esas lanes nunca llegan a nada
    /// visible (las escrituras y los acumuladores van con máscara), así que
    /// asignar con esta máscara no necesita `@select`.
    m_top: []const u8 = "",
    /// Filas de listas de listas que se resuelven una vez por vuelta
    /// externa (el nodo `a[i]` → el nombre de la fila ya buscada).
    hoisted: std.AutoArrayHashMapUnmanaged(*Node, []const u8) = .empty,
    /// *Unroll-and-jam*: con `jam > 1`, la región hace `jam` vueltas externas
    /// a la vez dentro de los mismos bucles interiores. Cada variable propia
    /// de una vuelta es un array (`__l_s[__t]`) y cada sentencia de una
    /// vuelta se emite dentro de `inline for (0..jam) |__t|`; los bucles
    /// compartidos (`shared`) se emiten una vez.
    jam: u8 = 1,
    in_copy: bool = false,
    shared: std.StringHashMapUnmanaged(void) = .empty,
    /// Qué suposiciones de 29 bits usa alguna operación sin comprobar: esas
    /// (y solo esas) se comprueban en ejecución.
    record: bool = false,
    bits_uniform: std.StringHashMapUnmanaged(void) = .empty,
    bits_outer: bool = false,
    bits_inner: bool = false,

    /// El nombre Zig de una variable de la región (con `[__t]` si es propia
    /// de cada vuelta en modo *jam*).
    fn ln(e: *Em, nm: []const u8) CodegenError![]const u8 {
        if (e.jam > 1 and !e.shared.contains(nm)) return std.fmt.allocPrint(e.cg.arena, "__l_{s}[__t]", .{nm});
        return std.fmt.allocPrint(e.cg.arena, "__l_{s}", .{nm});
    }

    /// ¿Es `n` igual en todas las vueltas externas del grupo? Solo lee
    /// valores uniformes, literales y variables compartidas.
    fn copyInvariant(e: *Em, n: *Node) bool {
        switch (n.kind) {
            .int_literal, .float_literal, .bool_literal => return true,
            .identifier => {
                const nm = n.data.identifier.name;
                if (e.p.uniforms.contains(nm) or e.shared.contains(nm)) return true;
                return !e.p.locals.contains(nm) and !e.p.reds.contains(nm) and !e.p.ireds.contains(nm);
            },
            else => {
                const Ctx = struct { e: *Em, ok: *bool };
                const visit = struct {
                    fn f(c: Ctx, x: *Node) void {
                        if (!c.ok.*) return;
                        if (!c.e.copyInvariant(x)) c.ok.* = false;
                    }
                }.f;
                var ok = true;
                ast.forEachChild(n, Ctx{ .e = e, .ok = &ok }, visit);
                return ok;
            },
        }
    }

    /// ¿Se emite `s` una sola vez para todo el grupo? El `for` interno, y
    /// los `for` anidados de contador escalar con límites iguales en el
    /// grupo.
    fn isSharedLoop(e: *Em, s: *Node) bool {
        if (s.kind != .for_stmt) return false;
        if (e.p.inner == s) return true;
        const uni = e.p.nested.get(s) orelse return false;
        if (!uni) return false;
        for (s.data.for_stmt.iter.data.call.args) |x| if (!e.copyInvariant(x)) return false;
        return true;
    }

    /// ¿Depende `e` solo de la variable del bucle externo (si no va en
    /// lanes), de valores uniformes y de literales? Entonces se puede
    /// calcular al empezar cada vuelta externa.
    fn outerOnly(e: *Em, n: *Node) bool {
        switch (n.kind) {
            .int_literal, .bool_literal => return true,
            .identifier => {
                const nm = n.data.identifier.name;
                if (e.p.uniforms.contains(nm)) return true;
                if (e.p.inner != null and std.mem.eql(u8, nm, e.p.outer.data.for_stmt.var_name)) return true;
                return false;
            },
            .binary_op => {
                const b = n.data.binary_op;
                return switch (b.op) {
                    .add, .sub, .mul => e.outerOnly(b.left) and e.outerOnly(b.right),
                    else => false,
                };
            },
            else => return false,
        }
    }

    /// Busca las filas que se pueden resolver una vez por vuelta externa.
    fn collectHoists(e: *Em, body: []*Node) CodegenError!void {
        const Ctx = struct { e: *Em, err: *bool };
        const visit = struct {
            fn f(c: Ctx, n: *Node) void {
                if (n.kind == .index and n.data.index.target.kind == .index) {
                    const inner = n.data.index.target;
                    if (!c.e.hoisted.contains(inner) and c.e.outerOnly(inner.data.index.index)) {
                        const name = c.e.fresh("__hr") catch {
                            c.err.* = true;
                            return;
                        };
                        c.e.hoisted.put(c.e.cg.arena, inner, name) catch {
                            c.err.* = true;
                        };
                    }
                }
                ast.forEachChild(n, c, f);
            }
        }.f;
        var err = false;
        for (body) |s| visit(.{ .e = e, .err = &err }, s);
        if (err) return error.OutOfMemory;
    }

    /// El nombre de la fila resuelta cuyo índice es `row`, si la hay.
    fn hoistedFor(e: *Em, row: *Node) ?[]const u8 {
        for (e.hoisted.keys(), e.hoisted.values()) |inner, name| {
            if (inner.data.index.index == row) {
                if (e.jam > 1) return std.fmt.allocPrint(e.cg.arena, "{s}[__t]", .{name}) catch null;
                return name;
            }
        }
        return null;
    }

    /// Declara las filas resueltas (al empezar la vuelta externa).
    fn emitHoists(e: *Em) CodegenError!void {
        for (e.hoisted.keys(), e.hoisted.values()) |inner, name| {
            const nm = inner.data.index.target.data.identifier.name;
            try e.line();
            if (e.jam > 1) {
                // Una fila por cada vuelta del grupo.
                try e.cg.w("var {s}: [{d}]@TypeOf(__zy_sv_row(__in.p_{s}, __in.n_{s}, 0)) = undefined; _ = &{s};\n", .{ name, e.jam, nm, nm, name });
                try e.line();
                try e.cg.w("inline for (0..{d}) |__t| {{ {s}[__t] = __zy_sv_row(__in.p_{s}, __in.n_{s}, ", .{ e.jam, name, nm, nm });
                try e.scalarInt(inner.data.index.index);
                try e.cg.ws("); }\n");
                continue;
            }
            try e.cg.w("const {s} = __zy_sv_row(__in.p_{s}, __in.n_{s}, ", .{ name, nm, nm });
            try e.scalarInt(inner.data.index.index);
            try e.cg.w("); _ = &{s};\n", .{name});
        }
    }

    /// Pasada previa: decide qué operaciones van sin comprobar y anota las
    /// suposiciones que eso necesita.
    fn prescan(e: *Em, body: []*Node) void {
        const Ctx = struct { e: *Em };
        const visit = struct {
            fn f(c: Ctx, n: *Node) void {
                if (n.kind == .binary_op or n.kind == .unary_op) _ = c.e.intSafe(n);
                ast.forEachChild(n, c, f);
            }
        }.f;
        for (body) |s| visit(.{ .e = e }, s);
    }

    /// Si `ix` es `v`, `v + c` o `v - c` (`v` la variable de las lanes de
    /// paso 1, `c` un literal, un valor uniforme o una variable de la vuelta
    /// externa), el índice escalar de la primera lane.
    fn contigFirst(e: *Em, ix: *Node) CodegenError!?[]const u8 {
        const lv = e.lane_var orelse return null;
        if (!e.lane_unit) return null;
        const a = e.cg.arena;
        if (ix.kind == .identifier and std.mem.eql(u8, ix.data.identifier.name, lv)) return e.lane_first;
        if (ix.kind != .binary_op) return null;
        const b = ix.data.binary_op;
        if (b.op != .add and b.op != .sub) return null;
        const var_left = b.left.kind == .identifier and std.mem.eql(u8, b.left.data.identifier.name, lv);
        const var_right = b.op == .add and b.right.kind == .identifier and std.mem.eql(u8, b.right.data.identifier.name, lv);
        if (!var_left and !var_right) return null;
        const other = if (var_left) b.right else b.left;
        const c: []const u8 = switch (other.kind) {
            .int_literal => try std.fmt.allocPrint(a, "{d}", .{other.data.int_literal.value}),
            .identifier => blk: {
                const nm = other.data.identifier.name;
                if (e.p.uniforms.get(nm)) |u| {
                    if (u.kind != .int) return null;
                    break :blk try std.fmt.allocPrint(a, "__in.u_{s}", .{nm});
                }
                if (e.p.locals.get(nm)) |l| {
                    if (l.width != 1 or l.kind != .int) return null;
                    break :blk try std.fmt.allocPrint(a, "{s}[0]", .{try e.ln(nm)});
                }
                return null;
            },
            else => return null,
        };
        return try std.fmt.allocPrint(a, "({s} {s} {s})", .{ e.lane_first, if (b.op == .add) "+" else "-", c });
    }

    /// Cota de bits de un entero (sin el signo), o null si no se conoce. Las
    /// variables de los bucles y los enteros uniformes caben en 29 bits (se
    /// comprueba al entrar en la región y al empezar el `for` interno); una
    /// suma añade un bit y un producto suma los de los factores. Con la cota
    /// en 62 bits o menos, la operación no puede desbordar: sin comprobar.
    fn intBits(e: *Em, n: *Node) ?u16 {
        switch (n.kind) {
            .int_literal => {
                const v = n.data.int_literal.value;
                const a: u128 = @intCast(if (v < 0) -v else v);
                return @intCast(128 - @clz(a));
            },
            .bool_literal => return 1,
            .identifier => {
                const nm = n.data.identifier.name;
                if (e.p.uniforms.get(nm)) |u| {
                    if (u.kind == .boolean) return 1;
                    if (u.kind != .int) return null;
                    if (e.record) e.bits_uniform.put(e.cg.arena, nm, {}) catch {};
                    return 29;
                }
                const l = e.p.locals.get(nm) orelse return null;
                if (l.kind == .boolean) return 1;
                if (std.mem.eql(u8, nm, e.p.outer.data.for_stmt.var_name)) {
                    if (e.record) e.bits_outer = true;
                    return 29;
                }
                if (e.p.inner) |in| if (std.mem.eql(u8, nm, in.data.for_stmt.var_name)) {
                    if (e.record) e.bits_inner = true;
                    return 29;
                };
                // Una variable asignada una sola vez: la cota de su valor.
                const def = e.singleDef(nm) orelse return null;
                if (e.bits_depth > 8) return null;
                e.bits_depth += 1;
                defer e.bits_depth -= 1;
                return e.intBits(def);
            },
            .binary_op => {
                const b = n.data.binary_op;
                if (kindOf(e.cg, n) != .int) return null;
                const l = e.intBits(b.left) orelse return null;
                const r = e.intBits(b.right) orelse return null;
                return switch (b.op) {
                    .add, .sub => @max(l, r) + 1,
                    .mul => l + r,
                    .floordiv, .mod => if (posIntLit(b.right)) l else null,
                    else => null,
                };
            },
            .unary_op => {
                const u = n.data.unary_op;
                if (u.op != .neg) return null;
                return e.intBits(u.operand);
            },
            else => return null,
        }
    }

    /// El valor de `name` si se asigna una sola vez en la región (y nunca
    /// con `+=`).
    fn singleDef(e: *Em, name: []const u8) ?*Node {
        var found: ?*Node = null;
        var count: usize = 0;
        defsIn(e.p.outer.data.for_stmt.body, name, &found, &count);
        return if (count == 1) found else null;
    }

    /// ¿Se sabe que `n` (entero) no desborda?
    /// ¿Se puede calcular `n` en i128 sin desbordar (sumas, restas y
    /// productos de enteros con cota), y el resultado de `parent` (su `%` o
    /// `//` entre un literal) cabe en i64? Anota las suposiciones como
    /// `intSafe`.
    fn wideSafe(e: *Em, n: *Node, parent: ast.BinaryOp) bool {
        const b = e.intBits(n) orelse return false;
        if (b > 126) return false;
        if (!e.onlyRing(n)) return false;
        if (parent.op == .floordiv) {
            const lb = e.intBits(parent.right) orelse return false;
            if (b - @min(b, lb - 1) > 62) return false;
        }
        e.record = true;
        _ = e.intBits(n);
        e.record = false;
        return true;
    }

    /// Solo `+ - *` de enteros hasta las hojas (lo que `exprWide` sabe).
    fn onlyRing(e: *Em, n: *Node) bool {
        if (n.kind == .binary_op and e.kd(n) == .int) {
            const b = n.data.binary_op;
            if (b.op == .add or b.op == .sub or b.op == .mul) return e.onlyRing(b.left) and e.onlyRing(b.right);
        }
        return true;
    }

    /// `n` en carriles de i128: las operaciones sin comprobar (no desbordan:
    /// `wideSafe`), las hojas ensanchadas.
    fn exprWide(e: *Em, n: *Node, w: u8, m: []const u8) CodegenError!void {
        const cg = e.cg;
        if (n.kind == .binary_op and e.kd(n) == .int) {
            const b = n.data.binary_op;
            if (b.op == .add or b.op == .sub or b.op == .mul) {
                try cg.ws("(");
                try e.exprWide(b.left, w, m);
                try cg.w(" {s} ", .{switch (b.op) {
                    .add => "+%",
                    .sub => "-%",
                    else => "*%",
                }});
                try e.exprWide(b.right, w, m);
                try cg.ws(")");
                return;
            }
        }
        try cg.w("@as(@Vector({d}, i128), @intCast(", .{w});
        try e.exprAs(n, .int, w, m);
        try cg.ws("))");
    }

    fn intSafe(e: *Em, n: *Node) bool {
        const b = e.intBits(n) orelse return false;
        if (b > 62) return false;
        // Seguro: anotar las suposiciones que lo hacen seguro.
        e.record = true;
        _ = e.intBits(n);
        e.record = false;
        return true;
    }

    /// ¿`name` solo se lee dentro de `e.body`, y ahí siempre después de
    /// asignarse? Entonces sus lanes inactivas no importan.
    fn localToBody(e: *Em, name: []const u8) bool {
        if (countReads(e.region, name) != countReads(e.body, name)) return false;
        var assigned = false;
        return daBeforeRead(e.body, name, &assigned);
    }

    fn vt(e: *Em, k: Kind, w: u8) CodegenError!void {
        try e.cg.w("@Vector({d}, {s})", .{ w, k.zig() });
    }

    fn splat(e: *Em, k: Kind, w: u8) CodegenError!void {
        try e.cg.ws("@as(");
        try e.vt(k, w);
        try e.cg.ws(", @splat(");
    }

    fn fresh(e: *Em, prefix: []const u8) ![]const u8 {
        const n = e.cg.tmp_counter;
        e.cg.tmp_counter += 1;
        return std.fmt.allocPrint(e.cg.arena, "{s}{d}", .{ prefix, n });
    }

    fn kd(e: *Em, n: *Node) Kind {
        return kindOf(e.cg, n) orelse .int;
    }

    /// `n` como vector de `want` y anchura `w`, con las lanes activas `m`.
    fn exprAs(e: *Em, n: *Node, want: Kind, w: u8, m: []const u8) CodegenError!void {
        const k = e.kd(n);
        if (k == want) return e.expr(n, w, m);
        if (want == .float and k == .int) {
            // Un literal se convierte al compilar.
            if (n.kind == .int_literal) {
                try e.splat(.float, w);
                return e.cg.w("@as(f64, {d}.0)))", .{n.data.int_literal.value});
            }
            try e.cg.ws("__zy_sv_i2f(");
            try e.expr(n, w, m);
            return e.cg.ws(")");
        }
        if (want == .float and k == .boolean) {
            try e.cg.ws("@select(f64, ");
            try e.expr(n, w, m);
            try e.cg.w(", @as(@Vector({d}, f64), @splat(1.0)), @as(@Vector({d}, f64), @splat(0.0)))", .{ w, w });
            return;
        }
        if (want == .int and k == .boolean) {
            try e.cg.ws("@select(i64, ");
            try e.expr(n, w, m);
            try e.cg.w(", @as(@Vector({d}, i64), @splat(1)), @as(@Vector({d}, i64), @splat(0)))", .{ w, w });
            return;
        }
        if (want == .boolean) {
            // Verdad de Python: distinto de cero.
            try e.cg.ws("(");
            try e.expr(n, w, m);
            try e.cg.ws(" != ");
            try e.splat(k, w);
            try e.cg.w("{s})))", .{k.zero()});
            return;
        }
        return error.UnsupportedConstruct;
    }

    fn expr(e: *Em, n: *Node, w: u8, m: []const u8) CodegenError!void {
        const cg = e.cg;
        switch (n.kind) {
            .int_literal => {
                try e.splat(.int, w);
                try cg.w("{d}))", .{n.data.int_literal.value});
            },
            .float_literal => {
                try e.splat(.float, w);
                try cg.w("@as(f64, {e})))", .{n.data.float_literal.value});
            },
            .bool_literal => {
                try e.splat(.boolean, w);
                try cg.w("{}))", .{n.data.bool_literal.value});
            },
            .identifier => {
                const nm = n.data.identifier.name;
                if (e.p.locals.get(nm)) |l| {
                    if (l.width == w) return cg.ws(try e.ln(nm));
                    try e.splat(l.kind, w);
                    return cg.w("{s}[0]))", .{try e.ln(nm)});
                }
                const u = e.p.uniforms.get(nm).?;
                try e.splat(u.kind, w);
                try cg.w("__in.u_{s}))", .{nm});
            },
            .index => {
                const ix = n.data.index;
                if (ix.target.kind == .index) return e.load2(ix.target.data.index, ix.index, w, m);
                const nm = ix.target.data.identifier.name;
                if (w == e.p.lw) if (try e.contigFirst(ix.index)) |first| {
                    try cg.w("__zy_sv_ldc(__in.p_{s}, __in.n_{s}, {s}, ", .{ nm, nm, first });
                    try e.exprAs(ix.index, .int, w, m);
                    return cg.w(", {s}, __bad)", .{m});
                };
                try cg.w("__zy_sv_ld(__in.p_{s}, __in.n_{s}, ", .{ nm, nm });
                try e.exprAs(ix.index, .int, w, m);
                try cg.w(", {s}, __bad)", .{m});
            },
            .binary_op => try e.binop(n, w, m),
            .unary_op => {
                const u = n.data.unary_op;
                const k = e.kd(n);
                switch (u.op) {
                    .neg => if (k == .int and e.intSafe(n)) {
                        try cg.ws("(");
                        try e.splat(.int, w);
                        try cg.ws("0)) -% ");
                        try e.exprAs(u.operand, .int, w, m);
                        try cg.ws(")");
                    } else if (k == .int) {
                        try cg.ws("__zy_sv_neg(");
                        try e.exprAs(u.operand, .int, w, m);
                        try cg.w(", {s}, __bad)", .{m});
                    } else {
                        try cg.ws("(-");
                        try e.exprAs(u.operand, .float, w, m);
                        try cg.ws(")");
                    },
                    .not => {
                        try cg.ws("(!");
                        try e.exprAs(u.operand, .boolean, w, m);
                        try cg.ws(")");
                    },
                    else => return error.UnsupportedConstruct,
                }
            },
            .chained_cmp => {
                // a < b < c: cada operando una vez, y los de la derecha solo
                // en las lanes donde lo anterior fue cierto.
                const c = n.data.chained_cmp;
                const lbl = try e.fresh("__cc");
                try cg.w("{s}: {{ ", .{lbl});
                var mask: []const u8 = m;
                var prev: []const u8 = "";
                var prevk: Kind = .int;
                var acc: []const u8 = "";
                for (c.operands, 0..) |o, i| {
                    const ok_ = e.kd(o);
                    const v = try e.fresh("__co");
                    if (i == 0) {
                        try cg.w("const {s} = ", .{v});
                        try e.expr(o, w, mask);
                        try cg.ws("; ");
                        prev = v;
                        prevk = ok_;
                        continue;
                    }
                    const ck: Kind = if (prevk == .float or ok_ == .float) .float else if (prevk == .boolean and ok_ == .boolean) .boolean else .int;
                    try cg.w("const {s} = ", .{v});
                    try e.exprAs(o, ck, w, mask);
                    try cg.ws("; ");
                    const r = try e.fresh("__cr");
                    try cg.w("const {s} = (", .{r});
                    try e.conv(prev, prevk, ck, w);
                    try cg.w(" {s} ", .{cmpStr(c.ops[i - 1])});
                    try cg.w("{s});", .{v});
                    const nm = try e.fresh("__cm");
                    try cg.w(" const {s} = {s} & {s}; _ = &{s}; ", .{ nm, mask, r, nm });
                    mask = nm;
                    acc = if (acc.len == 0) r else try std.fmt.allocPrint(cg.arena, "{s} & {s}", .{ acc, r });
                    // El siguiente se compara con este, en su tipo propio.
                    prev = v;
                    prevk = ck;
                }
                try cg.w("break :{s} {s}; }}", .{ lbl, acc });
            },
            .if_expr => {
                const f = n.data.if_expr;
                const k = e.kd(n);
                const lbl = try e.fresh("__ie");
                const c = try e.fresh("__ic");
                const mt = try e.fresh("__it");
                const mf = try e.fresh("__if");
                try cg.w("{s}: {{ const {s} = ", .{ lbl, c });
                try e.exprAs(f.cond, .boolean, w, m);
                try cg.w("; const {s} = {s} & {s}; const {s} = {s} & !{s}; _ = &{s}; _ = &{s}; break :{s} @select({s}, {s}, ", .{ mt, m, c, mf, m, c, mt, mf, lbl, k.zig(), c });
                try e.exprAs(f.then_val, k, w, mt);
                try cg.ws(", ");
                try e.exprAs(f.else_val, k, w, mf);
                try cg.ws("); }");
            },
            .call => {
                const c = n.data.call;
                const name = c.callee.data.identifier.name;
                const k = e.kd(n);
                if (std.mem.eql(u8, name, "len")) {
                    try e.splat(.int, w);
                    return cg.w("__in.n_{s}))", .{c.args[0].data.identifier.name});
                }
                if (std.mem.eql(u8, name, "float")) return e.exprAs(c.args[0], .float, w, m);
                if (mathFn(name)) |mf| {
                    try cg.ws(mf.emit);
                    for (c.args, 0..) |x, i| {
                        if (i > 0) try cg.ws(", ");
                        try e.exprAs(x, .float, w, m);
                    }
                    if (mathChecks(mf)) try cg.w(", {s}, __bad", .{m});
                    return cg.ws(")");
                }
                if (std.mem.eql(u8, name, "__zy_math_sqrt")) {
                    try cg.ws("__zy_sv_sqrt(");
                    try e.exprAs(c.args[0], .float, w, m);
                    return cg.w(", {s}, __bad)", .{m});
                }
                if (std.mem.eql(u8, name, "abs")) {
                    if (k == .int) {
                        try cg.ws("__zy_sv_iabs(");
                        try e.exprAs(c.args[0], .int, w, m);
                        return cg.w(", {s}, __bad)", .{m});
                    }
                    try cg.ws("@abs(");
                    try e.exprAs(c.args[0], .float, w, m);
                    return cg.ws(")");
                }
                // min / max, los dos del mismo tipo.
                try cg.w("@{s}(", .{name});
                try e.exprAs(c.args[0], k, w, m);
                try cg.ws(", ");
                try e.exprAs(c.args[1], k, w, m);
                try cg.ws(")");
            },
            else => return error.UnsupportedConstruct,
        }
    }

    /// Un nombre ya evaluado (`v`, de kind `from`) como `to`.
    fn conv(e: *Em, v: []const u8, from: Kind, to: Kind, w: u8) CodegenError!void {
        _ = w;
        if (from == to) return e.cg.ws(v);
        if (to == .float and from == .int) return e.cg.w("__zy_sv_i2f({s})", .{v});
        return e.cg.ws(v);
    }

    fn cmpStr(op: ast.BinOp) []const u8 {
        return switch (op) {
            .eq => "==",
            .neq => "!=",
            .lt => "<",
            .gt => ">",
            .le => "<=",
            .ge => ">=",
            else => "==",
        };
    }

    fn binop(e: *Em, n: *Node, w: u8, m: []const u8) CodegenError!void {
        const cg = e.cg;
        const b = n.data.binary_op;
        const kl = e.kd(b.left);
        const kr = e.kd(b.right);
        switch (b.op) {
            .logic_and, .logic_or => {
                const lbl = try e.fresh("__lb");
                const c1 = try e.fresh("__l1");
                const m2 = try e.fresh("__lm");
                try cg.w("{s}: {{ const {s} = ", .{ lbl, c1 });
                try e.exprAs(b.left, .boolean, w, m);
                if (b.op == .logic_and) {
                    try cg.w("; const {s} = {s} & {s}; _ = &{s}; break :{s} {s} & ", .{ m2, m, c1, m2, lbl, c1 });
                } else {
                    try cg.w("; const {s} = {s} & !{s}; _ = &{s}; break :{s} {s} | ", .{ m2, m, c1, m2, lbl, c1 });
                }
                try cg.ws("(");
                try e.exprAs(b.right, .boolean, w, m2);
                try cg.ws("); }");
            },
            .eq, .neq, .lt, .gt, .le, .ge => {
                const ck: Kind = if (kl == .float or kr == .float) .float else if (kl == .boolean and kr == .boolean) .boolean else .int;
                try cg.ws("(");
                try e.exprAs(b.left, ck, w, m);
                try cg.w(" {s} ", .{cmpStr(b.op)});
                try e.exprAs(b.right, ck, w, m);
                try cg.ws(")");
            },
            .pow => {
                const k = e.kd(n);
                const times: usize = @intCast(b.right.data.int_literal.value);
                if (times == 1) return e.exprAs(b.left, k, w, m);
                const lbl = try e.fresh("__pw");
                const x = try e.fresh("__px");
                try cg.w("{s}: {{ const {s} = ", .{ lbl, x });
                try e.exprAs(b.left, k, w, m);
                try cg.w("; break :{s} ", .{lbl});
                if (k == .int) {
                    // x * x * ... comprobado.
                    for (1..times) |_| try cg.ws("__zy_sv_mul(");
                    try cg.ws(x);
                    for (1..times) |_| try cg.w(", {s}, {s}, __bad)", .{ x, m });
                } else {
                    try cg.ws(x);
                    for (1..times) |_| try cg.w(" * {s}", .{x});
                }
                try cg.ws("; }");
            },
            .div => {
                try cg.ws("__zy_sv_fdiv(");
                try e.exprAs(b.left, .float, w, m);
                try cg.ws(", ");
                try e.exprAs(b.right, .float, w, m);
                try cg.w(", {s}, __bad)", .{m});
            },
            .add, .sub, .mul, .floordiv, .mod => {
                const k = e.kd(n);
                if (k == .int and (b.op == .floordiv or b.op == .mod) and posIntLit(b.right) and !e.intSafe(b.left)) {
                    // `(i * i * i) % M`: el operando puede pasar de 62 bits
                    // pero no de 126: en carriles de i128, y el resultado
                    // (que cabe) de vuelta a i64. Sin esto, el desbordamiento
                    // mandaba el bloque entero al camino exacto (`ZyInt`).
                    if (e.wideSafe(b.left, b)) {
                        try cg.w("@as(@Vector({d}, i64), @intCast(@{s}(", .{ w, if (b.op == .floordiv) "divFloor" else "mod" });
                        try e.exprWide(b.left, w, m);
                        try cg.w(", @as(@Vector({d}, i128), @splat({d})))))", .{ w, b.right.data.int_literal.value });
                        return;
                    }
                }
                if (k == .int and (b.op == .floordiv or b.op == .mod) and posIntLit(b.right)) {
                    // Entre un literal positivo: no puede ser división por
                    // cero ni desbordar, y LLVM la convierte en
                    // desplazamientos y multiplicaciones (`@mod` con divisor
                    // positivo es el `%` de Python).
                    try cg.w("@{s}(", .{if (b.op == .floordiv) "divFloor" else "mod"});
                    try e.exprAs(b.left, .int, w, m);
                    try cg.ws(", ");
                    try e.exprAs(b.right, .int, w, m);
                    try cg.ws(")");
                    return;
                }
                if (k == .int and (b.op == .add or b.op == .sub or b.op == .mul) and e.intSafe(n)) {
                    // Cota de bits ≤ 62: no puede desbordar (ver `intBits`).
                    try cg.ws("(");
                    try e.exprAs(b.left, .int, w, m);
                    try cg.w(" {s} ", .{switch (b.op) {
                        .add => "+%",
                        .sub => "-%",
                        else => "*%",
                    }});
                    try e.exprAs(b.right, .int, w, m);
                    try cg.ws(")");
                    return;
                }
                if (k == .int) {
                    const f = switch (b.op) {
                        .add => "__zy_sv_add",
                        .sub => "__zy_sv_sub",
                        .mul => "__zy_sv_mul",
                        .floordiv => "__zy_sv_floordiv",
                        else => "__zy_sv_mod",
                    };
                    try cg.w("{s}(", .{f});
                    try e.exprAs(b.left, .int, w, m);
                    try cg.ws(", ");
                    try e.exprAs(b.right, .int, w, m);
                    try cg.w(", {s}, __bad)", .{m});
                    return;
                }
                if (b.op == .floordiv or b.op == .mod) {
                    try cg.w("{s}(", .{if (b.op == .floordiv) "__zy_sv_ffloordiv" else "__zy_sv_fmod"});
                    try e.exprAs(b.left, .float, w, m);
                    try cg.ws(", ");
                    try e.exprAs(b.right, .float, w, m);
                    try cg.w(", {s}, __bad)", .{m});
                    return;
                }
                // `a*b ± c` y `c ± a*b`: una FMA por lane (como el escalar,
                // codegen/expr.zig `emitFma`).
                if (b.op == .add or b.op == .sub) {
                    const isMul = struct {
                        fn f(em: *Em, x: *Node) bool {
                            return x.kind == .binary_op and x.data.binary_op.op == .mul and em.kd(x) == .float;
                        }
                    }.f;
                    const lm = isMul(e, b.left);
                    if (lm or isMul(e, b.right)) {
                        const mb = if (lm) b.left.data.binary_op else b.right.data.binary_op;
                        const other = if (lm) b.right else b.left;
                        try cg.ws("__zy_vfma(");
                        if (!lm and b.op == .sub) try cg.ws("-");
                        try e.exprAs(mb.left, .float, w, m);
                        try cg.ws(", ");
                        try e.exprAs(mb.right, .float, w, m);
                        try cg.ws(", ");
                        if (lm and b.op == .sub) try cg.ws("-");
                        try e.exprAs(other, .float, w, m);
                        try cg.ws(")");
                        return;
                    }
                }
                const op: []const u8 = switch (b.op) {
                    .add => "+",
                    .sub => "-",
                    else => "*",
                };
                try cg.ws("(");
                try e.exprAs(b.left, .float, w, m);
                try cg.w(" {s} ", .{op});
                try e.exprAs(b.right, .float, w, m);
                try cg.ws(")");
            },
            else => return error.UnsupportedConstruct,
        }
    }

    /// Un escalar entero, igual en todas las lanes (`laneUniform`).
    fn scalarInt(e: *Em, n: *Node) CodegenError!void {
        try e.cg.ws("(");
        try e.exprAs(n, .int, 1, "__mu");
        try e.cg.ws(")[0]");
    }

    /// `a[r][c]`: fila y columna iguales en todas las lanes (un valor),
    /// fila igual y columnas contiguas (una carga), o lane por lane.
    fn load2(e: *Em, inner: ast.Index, col: *Node, w: u8, m: []const u8) CodegenError!void {
        const cg = e.cg;
        const nm = inner.target.data.identifier.name;
        const row = inner.index;
        // La fila ya resuelta para esta vuelta externa.
        if (e.hoistedFor(row)) |hr| {
            if (laneUniform(e.p, col)) {
                try cg.w("__zy_sv_ldrs({d}, {s}, ", .{ w, hr });
                try e.scalarInt(col);
                return cg.w(", {s}, __bad)", .{m});
            }
            if (w == e.p.lw) if (try e.contigFirst(col)) |first| {
                try cg.w("__zy_sv_ldrc({s}, {s}, ", .{ hr, first });
                try e.exprAs(col, .int, w, m);
                return cg.w(", {s}, __bad)", .{m});
            };
            try cg.w("__zy_sv_ldrg({s}, ", .{hr});
            try e.exprAs(col, .int, w, m);
            return cg.w(", {s}, __bad)", .{m});
        }
        if (laneUniform(e.p, row)) {
            if (laneUniform(e.p, col)) {
                try cg.w("__zy_sv_ld2s({d}, __in.p_{s}, __in.n_{s}, ", .{ w, nm, nm });
                try e.scalarInt(row);
                try cg.ws(", ");
                try e.scalarInt(col);
                return cg.w(", {s}, __bad)", .{m});
            }
            if (w == e.p.lw) if (try e.contigFirst(col)) |first| {
                try cg.w("__zy_sv_ldtc(__in.t_{s}, __in.n_{s}, ", .{ nm, nm });
                try e.scalarInt(row);
                try cg.w(", {s}, ", .{first});
                try e.exprAs(col, .int, w, m);
                return cg.w(", {s}, __bad)", .{m});
            };
        }
        try cg.w("__zy_sv_ld2(__in.p_{s}, __in.n_{s}, ", .{ nm, nm });
        try e.exprAs(row, .int, w, m);
        try cg.ws(", ");
        try e.exprAs(col, .int, w, m);
        try cg.w(", {s}, __bad)", .{m});
    }

    /// El principio de una escritura en `nm`: contigua si se puede.
    fn storeHead(e: *Em, nm: []const u8, index: *Node, w: u8) CodegenError!void {
        if (w == e.p.lw) if (try e.contigFirst(index)) |first| {
            return e.cg.w("__zy_sv_stc(__in.p_{s}, __in.n_{s}, {s}, ", .{ nm, nm, first });
        };
        try e.cg.w("__zy_sv_st(__in.p_{s}, __in.n_{s}, ", .{ nm, nm });
    }

    fn line(e: *Em) CodegenError!void {
        try e.cg.writeIndent();
    }

    fn stmts(e: *Em, body: []*Node, w: u8, m: []const u8) CodegenError!void {
        const saved = e.body;
        e.body = body;
        defer e.body = saved;
        for (body) |s| {
            // En modo *jam*, lo que no es un bucle compartido se hace una
            // vez por cada vuelta del grupo.
            if (e.jam > 1 and !e.in_copy and !e.isSharedLoop(s)) {
                try e.line();
                try e.cg.w("inline for (0..{d}) |__t| {{\n", .{e.jam});
                e.cg.indent += 1;
                e.in_copy = true;
                try e.stmt(s, w, m);
                e.in_copy = false;
                e.cg.indent -= 1;
                try e.line();
                try e.cg.ws("}\n");
                continue;
            }
            try e.stmt(s, w, m);
        }
    }

    /// Declara las variables de las lanes (`lane`) o las de la vuelta
    /// externa.
    fn declLocals(e: *Em, lane: bool, names: []const []const u8) CodegenError!void {
        for (names) |nm| {
            const l = e.p.locals.get(nm).?;
            if (l.lane != lane or l.nested) continue;
            try e.line();
            if (e.jam > 1 and !e.shared.contains(nm)) {
                // Una por cada vuelta del grupo.
                try e.cg.w("var __l_{s}: [{d}]", .{ nm, e.jam });
                try e.vt(l.kind, l.width);
                try e.cg.ws(" = .{@as(");
                try e.vt(l.kind, l.width);
                try e.cg.w(", @splat({s}))}} ** {d}; _ = &__l_{s};\n", .{ l.kind.zero(), e.jam, nm });
                continue;
            }
            try e.cg.w("var __l_{s}: ", .{nm});
            try e.vt(l.kind, l.width);
            try e.cg.w(" = @splat({s}); _ = &__l_{s};\n", .{ l.kind.zero(), nm });
        }
    }

    fn stmt(e: *Em, s: *Node, w: u8, m: []const u8) CodegenError!void {
        const cg = e.cg;
        switch (s.kind) {
            .assign => {
                const a = s.data.assign;
                if (a.target_node) |tn| {
                    const ix = tn.data.index;
                    if (ix.target.kind == .index) {
                        // c[i][j] = v: fila `i` (la vuelta externa), columnas
                        // contiguas `j` (las lanes, de paso 1; ver `plan`).
                        const inner = ix.target.data.index;
                        const nm2 = inner.target.data.identifier.name;
                        const lk2 = e.p.lists2.get(nm2).?.kind;
                        const first = (try e.contigFirst(ix.index)) orelse return error.UnsupportedConstruct;
                        try e.line();
                        if (e.hoistedFor(inner.index)) |hr| {
                            try cg.w("__zy_sv_strc({s}, {s}, ", .{ hr, first });
                        } else {
                            try cg.w("__zy_sv_st2c(__in.p_{s}, __in.n_{s}, ", .{ nm2, nm2 });
                            try e.scalarInt(inner.index);
                            try cg.w(", {s}, ", .{first});
                        }
                        try e.exprAs(ix.index, .int, w, m);
                        try cg.ws(", ");
                        try e.exprAs(a.value, lk2, w, m);
                        try cg.w(", {s}, __bad);\n", .{m});
                        return;
                    }
                    // ys[i] = v
                    const nm = ix.target.data.identifier.name;
                    const lk = e.p.lists.get(nm).?.kind;
                    try e.line();
                    try e.storeHead(nm, ix.index, w);
                    try e.exprAs(ix.index, .int, w, m);
                    try cg.ws(", ");
                    try e.exprAs(a.value, lk, w, m);
                    try cg.w(", {s}, __bad);\n", .{m});
                    return;
                }
                const l = e.p.locals.get(a.target).?;
                const dst = try e.ln(a.target);
                try e.line();
                if (std.mem.eql(u8, m, e.m_top) or e.localToBody(a.target)) {
                    // Nadie mira sus lanes inactivas: sin `@select`.
                    try cg.w("{s} = ", .{dst});
                    try e.exprAs(a.value, l.kind, w, m);
                    try cg.ws(";\n");
                    return;
                }
                try cg.w("{s} = @select({s}, {s}, ", .{ dst, l.kind.zig(), m });
                try e.exprAs(a.value, l.kind, w, m);
                try cg.w(", {s});\n", .{dst});
            },
            .aug_assign => {
                const a = s.data.aug_assign;
                if (a.target_node) |tn| {
                    // ys[i] op= v  →  ys[i] = ys[i] op v
                    const ix = tn.data.index;
                    const nm = ix.target.data.identifier.name;
                    const lk = e.p.lists.get(nm).?.kind;
                    var bin: Node = s.*;
                    bin.kind = .binary_op;
                    bin.data = .{ .binary_op = .{ .op = a.op, .left = tn, .right = a.value } };
                    bin.type_id = typeIdOf(cg, lk);
                    try e.line();
                    try e.storeHead(nm, ix.index, w);
                    try e.exprAs(ix.index, .int, w, m);
                    try cg.ws(", ");
                    try e.binop(&bin, w, m);
                    try cg.w(", {s}, __bad);\n", .{m});
                    return;
                }
                if (e.p.reds.get(a.target) orelse e.p.ireds.get(a.target)) |rk| {
                    // Acumulador del bucle entero (por lanes o de la vuelta
                    // externa) o del `for` interno.
                    const is_ired = e.p.ireds.contains(a.target);
                    const acc = try std.fmt.allocPrint(cg.arena, "{s}{s}{s}", .{
                        if (is_ired) "__ir_" else if (w == e.p.lw) "__ra_" else "__rs_",
                        a.target,
                        // Los del `for` interno son de cada vuelta del grupo.
                        if (is_ired and e.jam > 1) "[__t]" else "",
                    });
                    try e.line();
                    if (rk == .float) {
                        try cg.w("{s} = {s} {s} @select(f64, {s}, ", .{ acc, acc, if (a.op == .add) "+" else "-", m });
                        try e.exprAs(a.value, .float, w, m);
                        try cg.w(", @as(@Vector({d}, f64), @splat(0.0)));\n", .{w});
                        return;
                    }
                    if (smallRed(cg, a)) {
                        try cg.w("{s} {s}= @select(i64, {s}, ", .{ acc, if (a.op == .add) "+%" else "-%", m });
                        try e.exprAs(a.value, .int, w, m);
                        try cg.w(", @as(@Vector({d}, i64), @splat(0)));\n", .{w});
                        return;
                    }
                    try cg.w("{s} = {s}({s}, @select(i64, {s}, ", .{ acc, if (a.op == .add) "__zy_sv_add" else "__zy_sv_sub", acc, m });
                    try e.exprAs(a.value, .int, w, m);
                    try cg.w(", @as(@Vector({d}, i64), @splat(0))), {s}, __bad);\n", .{ w, m });
                    return;
                }
                const l = e.p.locals.get(a.target).?;
                if (e.safe.contains(a.target)) {
                    // `x += 1` que no puede desbordar (ver `safeIncs`).
                    try e.line();
                    const d = try e.ln(a.target);
                    try cg.w("{s} = @select(i64, {s}, {s} +% @as(@Vector({d}, i64), @splat(1)), {s});\n", .{ d, m, d, w, d });
                    return;
                }
                // x op= v  →  x = x op v, sobre un nodo sintético.
                var ident: Node = s.*;
                ident.kind = .identifier;
                ident.data = .{ .identifier = .{ .name = a.target } };
                ident.type_id = typeIdOf(cg, l.kind);
                var bin: Node = s.*;
                bin.kind = .binary_op;
                bin.data = .{ .binary_op = .{ .op = a.op, .left = &ident, .right = a.value } };
                bin.type_id = typeIdOf(cg, if (a.op == .div) .float else l.kind);
                if (e.kd(&bin) != l.kind) return error.UnsupportedConstruct;
                try e.line();
                const dst = try e.ln(a.target);
                if (std.mem.eql(u8, m, e.m_top)) {
                    try cg.w("{s} = ", .{dst});
                    try e.binop(&bin, w, m);
                    try cg.ws(";\n");
                    return;
                }
                try cg.w("{s} = @select({s}, {s}, ", .{ dst, l.kind.zig(), m });
                try e.binop(&bin, w, m);
                try cg.w(", {s});\n", .{dst});
            },
            .if_stmt => {
                const f = s.data.if_stmt;
                const c = try e.fresh("__c");
                const mt = try e.fresh("__mt");
                try e.line();
                try cg.w("{{ const {s} = ", .{c});
                try e.exprAs(f.cond, .boolean, w, m);
                try cg.w("; const {s} = {s} & {s};\n", .{ mt, m, c });
                cg.indent += 1;
                try e.line();
                // Un cuerpo barato (sin bucles ni comprobaciones) se ejecuta
                // siempre, con su máscara: más barato que la rama.
                const cheap_t = !hasLoop(f.then_body) and !bodyChecks(cg, e.p, &e.safe, f.then_body);
                if (cheap_t) try cg.ws("{\n") else try cg.w("if (__zy_sv_any({s})) {{\n", .{mt});
                cg.indent += 1;
                try e.stmts(f.then_body, w, mt);
                cg.indent -= 1;
                try e.line();
                try cg.ws("}\n");
                if (f.else_body) |eb| {
                    const mf = try e.fresh("__mf");
                    try e.line();
                    try cg.w("const {s} = {s} & !{s};\n", .{ mf, m, c });
                    try e.line();
                    const cheap_f = !hasLoop(eb) and !bodyChecks(cg, e.p, &e.safe, eb);
                    if (cheap_f) try cg.ws("{\n") else try cg.w("if (__zy_sv_any({s})) {{\n", .{mf});
                    cg.indent += 1;
                    try e.stmts(eb, w, mf);
                    cg.indent -= 1;
                    try e.line();
                    try cg.ws("}\n");
                }
                cg.indent -= 1;
                try e.line();
                try cg.ws("}\n");
            },
            .while_stmt => {
                const wl = s.data.while_stmt;
                const mw = try e.fresh("__mw");
                const c = try e.fresh("__c");
                // Incrementos que no pueden desbordar, en este bucle.
                const saved_safe = e.safe;
                e.safe = e.safe.clone(cg.arena) catch return error.OutOfMemory;
                defer e.safe = saved_safe;
                safeIncs(cg, cg.arena, s, &e.safe);
                try e.line();
                try cg.w("{{ var {s} = {s};\n", .{ mw, m });
                cg.indent += 1;
                try e.line();
                try cg.ws("while (true) {\n");
                cg.indent += 1;
                // Si nada en la vuelta puede anotar una anomalía, `bad` no
                // cambia dentro: no hace falta mirarlo en cada vuelta.
                if (exprChecks(cg, wl.cond) or bodyChecks(cg, e.p, &e.safe, wl.body)) {
                    try e.line();
                    try cg.ws("if (__bad.*) return;\n");
                }
                try e.line();
                try cg.w("const {s} = ", .{c});
                try e.exprAs(wl.cond, .boolean, w, mw);
                try cg.w(";\n", .{});
                try e.line();
                try cg.w("{s} = {s} & {s};\n", .{ mw, mw, c });
                try e.line();
                try cg.w("if (!__zy_sv_any({s})) break;\n", .{mw});
                try e.stmts(wl.body, w, mw);
                cg.indent -= 1;
                try e.line();
                try cg.ws("}\n");
                cg.indent -= 1;
                try e.line();
                try cg.ws("}\n");
            },
            .for_stmt => if (e.p.inner == s) try e.innerFor(s, m) else try e.nestedFor(s, w, m),
            .pass_stmt => {},
            else => return error.UnsupportedConstruct,
        }
    }


    /// Un `for` dentro de las lanes: cada grupo de lanes lo recorre entero.
    /// Con límites uniformes, un contador escalar (todas las lanes a la
    /// vez); si no, un contador por lane con máscara, como un `while`.
    fn nestedFor(e: *Em, s: *Node, w: u8, m: []const u8) CodegenError!void {
        const cg = e.cg;
        const f = s.data.for_stmt;
        const args = f.iter.data.call.args;
        const step: i128 = if (args.len == 3) args[2].data.int_literal.value else 1;
        const lo: ?*Node = if (args.len >= 2) args[0] else null;
        const hi = if (args.len >= 2) args[1] else args[0];
        const uniform = e.p.nested.get(s).?;
        const checks = bodyChecks(cg, e.p, &e.safe, f.body);
        const fb = try e.fresh("__fb");
        const fc = try e.fresh("__fc");
        try e.line();
        try cg.ws("{\n");
        cg.indent += 1;
        if (uniform) {
            try e.line();
            try cg.w("var {s}: i64 = ", .{fc});
            if (lo) |l| {
                try cg.ws("(");
                try e.exprAs(l, .int, 1, "__mu");
                try cg.ws(")[0]");
            } else try cg.ws("0");
            try cg.w("; const {s}: i64 = (", .{fb});
            try e.exprAs(hi, .int, 1, "__mu");
            try cg.ws(")[0];\n");
            try e.line();
            try cg.w("while ({s} {s} {s}) : ({s} += {d}) {{\n", .{ fc, if (step > 0) "<" else ">", fb, fc, step });
            cg.indent += 1;
            if (checks) {
                try e.line();
                try cg.ws("if (__bad.*) return;\n");
            }
            try e.line();
            try cg.w("var __l_{s}: @Vector(1, i64) = @splat({s}); _ = &__l_{s};\n", .{ f.var_name, fc, f.var_name });
            try e.stmts(f.body, w, m);
        } else {
            const mf = try e.fresh("__mf");
            try e.line();
            try cg.w("var {s} = ", .{fc});
            if (lo) |l| try e.exprAs(l, .int, w, m) else {
                try e.splat(.int, w);
                try cg.ws("0))");
            }
            try cg.w("; const {s} = ", .{fb});
            try e.exprAs(hi, .int, w, m);
            try cg.w("; var {s} = {s};\n", .{ mf, m });
            try e.line();
            try cg.ws("while (true) {\n");
            cg.indent += 1;
            if (checks) {
                try e.line();
                try cg.ws("if (__bad.*) return;\n");
            }
            try e.line();
            try cg.w("{s} = {s} & ({s} {s} {s});\n", .{ mf, mf, fc, if (step > 0) "<" else ">", fb });
            try e.line();
            try cg.w("if (!__zy_sv_any({s})) break;\n", .{mf});
            try e.line();
            const kv = try e.ln(f.var_name);
            try cg.w("{s} = @select(i64, {s}, {s}, {s});\n", .{ kv, mf, fc, kv });
            try e.stmts(f.body, w, mf);
            try e.line();
            try cg.w("{s} +%= @as(@Vector({d}, i64), @splat({d}));\n", .{ fc, w, step });
        }
        cg.indent -= 1;
        try e.line();
        try cg.ws("}\n");
        cg.indent -= 1;
        try e.line();
        try cg.ws("}\n");
    }

    /// El `for` interno: sus vueltas en lanes.
    fn innerFor(e: *Em, s: *Node, m: []const u8) CodegenError!void {
        const cg = e.cg;
        const f = s.data.for_stmt;
        const args = f.iter.data.call.args;
        try e.line();
        try cg.ws("{\n");
        cg.indent += 1;
        try e.line();
        try cg.ws("const __ja: i64 = ");
        if (args.len == 1) try cg.ws("0") else {
            try cg.ws("(");
            try e.exprAs(args[0], .int, 1, m);
            try cg.ws(")[0]");
        }
        try cg.ws(";\n");
        try e.line();
        try cg.ws("const __jb: i64 = (");
        try e.exprAs(if (args.len == 1) args[0] else args[1], .int, 1, m);
        try cg.ws(")[0];\n");
        try e.line();
        try cg.ws("const __js: i64 = ");
        if (args.len == 3) {
            try cg.ws("(");
            try e.exprAs(args[2], .int, 1, m);
            try cg.ws(")[0]");
        } else try cg.ws("1");
        try cg.ws(";\n");
        try e.line();
        try cg.ws("if (__js == 0) { __bad.* = true; return; }\n");
        if (e.bits_inner) {
            // Las operaciones sin comprobar cuentan con que la variable del
            // interno cabe en 29 bits.
            try e.line();
            try cg.ws("if (@abs(__ja) >= (1 << 29) or @abs(__jb) >= (1 << 29)) { __bad.* = true; return; }\n");
        }
        try e.line();
        try cg.ws("const __jn = __zy_spmd_range_len(__ja, __jb, __js);\n");
        try e.line();
        try cg.ws("var __j: i64 = 0;\n");
        try e.line();
        const lw = e.p.lw;
        try cg.w("const __iotajs = __iota * @as(@Vector({d}, i64), @splat(__js));\n", .{lw});
        // Los acumuladores del interno, por lanes.
        for (e.p.ireds.keys(), e.p.ireds.values()) |r, rk| {
            try e.line();
            if (e.jam > 1) {
                try cg.w("var __ir_{s}: [{d}]@Vector({d}, {s}) = .{{@as(@Vector({d}, {s}), @splat({s}))}} ** {d};\n", .{ r, e.jam, lw, rk.zig(), lw, rk.zig(), rk.zero(), e.jam });
                continue;
            }
            try cg.w("var __ir_{s}: @Vector({d}, {s}) = @splat({s});\n", .{ r, lw, rk.zig(), rk.zero() });
        }
        try e.line();
        try cg.w("while (__j < __jn) : (__j += {d}) {{\n", .{lw});
        cg.indent += 1;
        try e.line();
        try cg.ws("if (__bad.*) return;\n");
        try e.line();
        try cg.w("const __jdx = @as(@Vector({d}, i64), @splat(__j)) + __iota;\n", .{lw});
        const mi = try e.fresh("__mi");
        try e.line();
        try cg.w("const {s} = __jdx < @as(@Vector({d}, i64), @splat(__jn)); _ = &{s};\n", .{ mi, lw, mi });
        try e.declLocals(true, e.p.locals.keys());
        try e.line();
        try cg.w("__l_{s} = @as(@Vector({d}, i64), @splat(__ja + __j * __js)) + __iotajs;\n", .{ f.var_name, lw });
        const saved_region = e.region;
        const saved_lane = .{ e.lane_var, e.lane_first, e.lane_unit };
        e.region = f.body;
        e.lane_var = f.var_name;
        e.lane_first = "(__ja + __j * __js)";
        e.lane_unit = unitStep(args);
        defer {
            e.region = saved_region;
            e.lane_var = saved_lane[0];
            e.lane_first = saved_lane[1];
            e.lane_unit = saved_lane[2];
        }
        const saved_top = e.m_top;
        e.m_top = mi;
        try e.stmts(f.body, lw, mi);
        e.m_top = saved_top;
        cg.indent -= 1;
        try e.line();
        try cg.ws("}\n");
        // Volcar los acumuladores en su variable (floats en orden de lane;
        // enteros comprobados).
        for (e.p.ireds.keys(), e.p.ireds.values()) |r, rk| {
            try e.line();
            const lv = try e.ln(r);
            const ir = try std.fmt.allocPrint(cg.arena, "__ir_{s}{s}", .{ r, if (e.jam > 1) "[__t]" else "" });
            if (e.jam > 1) try cg.w("inline for (0..{d}) |__t| ", .{e.jam});
            if (rk == .float) {
                try cg.w("{{ var __s: f64 = {s}[0]; inline for (0..{d}) |__q| __s += {s}[__q]; {s}[0] = __s; }}\n", .{ lv, lw, ir, lv });
            } else {
                try cg.w("{{ var __s: i64 = {s}[0]; inline for (0..{d}) |__q| {{ const __o = @addWithOverflow(__s, {s}[__q]); if (__o[1] != 0) __bad.* = true; __s = __o[0]; }} {s}[0] = __s; }}\n", .{ lv, lw, ir, lv });
            }
        }
        cg.indent -= 1;
        try e.line();
        try cg.ws("}\n");
    }
};

/// ¿Es `e` igual en todas las lanes? Lee solo valores uniformes, literales,
/// variables de la vuelta externa y contadores escalares de `for` anidados.
fn laneUniform(p: *Plan, e: *Node) bool {
    switch (e.kind) {
        .int_literal, .float_literal, .bool_literal => return true,
        .identifier => {
            const nm = e.data.identifier.name;
            if (p.uniforms.contains(nm)) return true;
            if (p.locals.get(nm)) |l| return !l.lane or l.nested;
            // Un valor que existía antes (aún no está en `uniforms` cuando
            // se decide: se añade al final de `plan`).
            return !p.reds.contains(nm) and !p.ireds.contains(nm);
        },
        else => {
            const Ctx = struct { p: *Plan, ok: *bool };
            const visit = struct {
                fn f(c: Ctx, n: *Node) void {
                    if (!c.ok.*) return;
                    if (!laneUniform(c.p, n)) c.ok.* = false;
                }
            }.f;
            var ok = true;
            ast.forEachChild(e, Ctx{ .p = p, .ok = &ok }, visit);
            return ok;
        },
    }
}

/// ¿No lee `e` ninguna variable de la región? (Solo valores de antes del
/// bucle y literales.)
fn readsNoLocals(p: *Plan, e: *Node) bool {
    if (e.kind == .identifier) {
        const nm = e.data.identifier.name;
        return !p.locals.contains(nm) and !p.reds.contains(nm) and !p.ireds.contains(nm);
    }
    const Ctx = struct { p: *Plan, ok: *bool };
    const visit = struct {
        fn f(c: Ctx, n: *Node) void {
            if (!c.ok.*) return;
            if (!readsNoLocals(c.p, n)) c.ok.* = false;
        }
    }.f;
    var ok = true;
    ast.forEachChild(e, Ctx{ .p = p, .ok = &ok }, visit);
    return ok;
}

/// ¿Hay otro `for` anidado con la misma variable? (Entonces no se hace
/// escalar: los dos tendrían que compartirla.)
fn loopVarReused(p: *Plan, fnode: *Node) bool {
    const nm = fnode.data.for_stmt.var_name;
    for (p.nested.keys()) |o| {
        if (o != fnode and std.mem.eql(u8, o.data.for_stmt.var_name, nm)) return true;
    }
    return false;
}

/// Las asignaciones a `name` en `body` (cualquier profundidad); un `+=`
/// cuenta como dos (nunca es "una sola vez").
fn defsIn(body: []*Node, name: []const u8, found: *?*Node, count: *usize) void {
    for (body) |s| switch (s.kind) {
        .assign => if (s.data.assign.target_node == null and std.mem.eql(u8, s.data.assign.target, name)) {
            found.* = s.data.assign.value;
            count.* += 1;
        },
        .aug_assign => if (s.data.aug_assign.target_node == null and std.mem.eql(u8, s.data.aug_assign.target, name)) {
            count.* += 2;
        },
        .if_stmt => {
            defsIn(s.data.if_stmt.then_body, name, found, count);
            if (s.data.if_stmt.else_body) |eb| defsIn(eb, name, found, count);
        },
        .while_stmt => defsIn(s.data.while_stmt.body, name, found, count),
        .for_stmt => {
            if (std.mem.eql(u8, s.data.for_stmt.var_name, name)) count.* += 2;
            defsIn(s.data.for_stmt.body, name, found, count);
        },
        else => {},
    };
}

/// ¿Se asigna `name` en el cuerpo externo, fuera del `for` interno?
fn assignedOutsideInner(body: []*Node, inner: *Node, name: []const u8) bool {
    for (body) |s| {
        if (s == inner) continue;
        var i: usize = 0;
        var o: usize = 0;
        countWrites(@constCast(&[_]*Node{s}), name, &i, &o);
        if (i + o > 0) return true;
    }
    return false;
}

/// ¿Solo `+=`/`-=` sobre `name` en `body`?
fn augOnlyAddSub(body: []*Node, name: []const u8) bool {
    for (body) |s| {
        switch (s.kind) {
            .aug_assign => {
                const a = s.data.aug_assign;
                if (a.target_node == null and std.mem.eql(u8, a.target, name) and a.op != .add and a.op != .sub) return false;
            },
            .if_stmt => {
                if (!augOnlyAddSub(s.data.if_stmt.then_body, name)) return false;
                if (s.data.if_stmt.else_body) |eb| if (!augOnlyAddSub(eb, name)) return false;
            },
            .while_stmt => if (!augOnlyAddSub(s.data.while_stmt.body, name)) return false,
            else => {},
        }
    }
    return true;
}

/// ¿Multiplica `e` dos enteros que no son constantes?
fn hasIntMul(cg: *Codegen, e: *Node) bool {
    const Ctx = struct { cg: *Codegen, hit: *bool };
    const visit = struct {
        fn f(c: Ctx, n: *Node) void {
            if (c.hit.*) return;
            if (n.kind == .binary_op) {
                const b = n.data.binary_op;
                if ((b.op == .mul or b.op == .floordiv or b.op == .mod) and kindOf(c.cg, n) == .int and
                    b.left.kind != .int_literal and b.right.kind != .int_literal)
                {
                    c.hit.* = true;
                    return;
                }
            }
            ast.forEachChild(n, c, f);
        }
    }.f;
    var hit = false;
    visit(.{ .cg = cg, .hit = &hit }, e);
    return hit;
}

/// Coste: un cuerpo en lanes sin `while` que multiplica enteros variables
/// va peor en SIMD que en escalar en AVX2 (no hay multiplicación de 64 bits
/// en vectores: se emula). Medido en spectral_norm: 200 ms en escalar,
/// 510 ms en lanes. Ahí se deja el bucle como está.
fn intHeavy(cg: *Codegen, body: []*Node) bool {
    if (hasLoop(body)) return false;
    for (body) |s| if (hasIntMul(cg, s)) return true;
    return false;
}

/// Las funciones de `math` que van en lanes: cuántos argumentos (floats) y
/// cómo se emiten (ver rt_spmd.zig).
const MathFn = struct { args: u8, emit: []const u8, int_result: bool = false };
fn mathFn(name: []const u8) ?MathFn {
    const table = [_]struct { []const u8, MathFn }{
        .{ "__zy_math_fabs", .{ .args = 1, .emit = "@abs(" } },
        .{ "__zy_math_exp", .{ .args = 1, .emit = "__zy_sv_exp(" } },
        .{ "__zy_math_log", .{ .args = 1, .emit = "__zy_sv_log('e', " } },
        .{ "__zy_math_log2", .{ .args = 1, .emit = "__zy_sv_log('2', " } },
        .{ "__zy_math_log10", .{ .args = 1, .emit = "__zy_sv_log('t', " } },
        .{ "__zy_math_sin", .{ .args = 1, .emit = "__zy_sv_trig('s', " } },
        .{ "__zy_math_cos", .{ .args = 1, .emit = "__zy_sv_trig('c', " } },
        .{ "__zy_math_tan", .{ .args = 1, .emit = "__zy_sv_trig('t', " } },
        .{ "__zy_math_atan", .{ .args = 1, .emit = "__zy_sv_map1(__zy_sv_atan1, " } },
        .{ "__zy_math_atan2", .{ .args = 2, .emit = "__zy_sv_map2(__zy_sv_atan2f, " } },
        .{ "__zy_math_hypot", .{ .args = 2, .emit = "__zy_sv_map2(__zy_sv_hypotf, " } },
        .{ "__zy_math_floor", .{ .args = 1, .emit = "__zy_sv_round('f', ", .int_result = true } },
        .{ "__zy_math_ceil", .{ .args = 1, .emit = "__zy_sv_round('c', ", .int_result = true } },
        .{ "__zy_math_trunc", .{ .args = 1, .emit = "__zy_sv_round('t', ", .int_result = true } },
    };
    for (table) |t| if (std.mem.eql(u8, t[0], name)) return t[1];
    return null;
}

/// ¿Recibe la función de `math` la máscara y la anomalía? (Las que pueden
/// fallar en Python.)
fn mathChecks(mf: MathFn) bool {
    return std.mem.startsWith(u8, mf.emit, "__zy_sv_exp") or std.mem.startsWith(u8, mf.emit, "__zy_sv_log") or
        std.mem.startsWith(u8, mf.emit, "__zy_sv_trig") or std.mem.startsWith(u8, mf.emit, "__zy_sv_round");
}

fn posIntLit(n: *Node) bool {
    return n.kind == .int_literal and n.data.int_literal.value > 0;
}

/// ¿`range(...)` tiene paso 1, sabido al compilar?
fn unitStep(args: []*Node) bool {
    if (args.len < 3) return true;
    return args[2].kind == .int_literal and args[2].data.int_literal.value == 1;
}

/// `acc += c` con `c` un literal pequeño o un bool: no puede desbordar
/// dentro de un tramo (haría falta más de 2^42 vueltas), se suma sin
/// comprobar.
fn smallRed(cg: *Codegen, a: ast.AugAssign) bool {
    if (kindOf(cg, a.value) == .boolean) return true;
    if (a.value.kind != .int_literal) return false;
    const v = a.value.data.int_literal.value;
    return v >= -(1 << 20) and v <= (1 << 20);
}

fn hasLoop(body: []*Node) bool {
    for (body) |s| switch (s.kind) {
        .while_stmt, .for_stmt => return true,
        .if_stmt => {
            if (hasLoop(s.data.if_stmt.then_body)) return true;
            if (s.data.if_stmt.else_body) |eb| if (hasLoop(eb)) return true;
        },
        else => {},
    };
    return false;
}

fn typeIdOf(cg: *Codegen, k: Kind) @FieldType(Node, "type_id") {
    const t = switch (k) {
        .int => cg.store.mkInt(64, true),
        .float => cg.store.mkFloat(64),
        .boolean => cg.store.mkBool(),
    } catch return 0;
    return @intCast(cg.store.indexOf(t));
}

/// Emite el bucle transformado, con el original como vuelta atrás.
pub fn emit(cg: *Codegen, node: *Node, p: *Plan, scope: *Scope) CodegenError!void {
    const f = node.data.for_stmt;
    const id = cg.tmp_counter;
    cg.tmp_counter += 1;
    var e: Em = .{ .cg = cg, .p = p, .region = f.body };
    e.prescan(f.body);
    try e.collectHoists(f.body);
    const case_a = p.inner == null;

    try cg.writeIndent();
    try cg.ws("{\n");
    cg.indent += 1;
    // La región, como tipo local con su función de tramo. Es genérica en el
    // tipo de elemento de cada lista (`ZyInt`, `i64` o `f64`: depende de cómo
    // guarde el programa esa lista), que se le pasa desde aquí.
    try cg.writeIndent();
    try cg.w("const __SP{d} = (struct {{ fn __make(", .{id});
    // Todas las listas (de valores y de listas): cada una con su tipo.
    var all = std.ArrayListUnmanaged(ListUse).empty;
    try all.appendSlice(cg.arena, p.lists.values());
    try all.appendSlice(cg.arena, p.lists2.values());
    for (all.items, 0..) |_, li| try cg.w("{s}comptime __E{d}: type", .{ if (li > 0) ", " else "", li });
    try cg.ws(") type { return struct {\n");
    cg.indent += 1;
    try cg.writeIndent();
    try cg.ws("const __In = struct { lo: i64, st: i64");
    for (p.uniforms.values()) |u| try cg.w(", u_{s}: {s}", .{ u.name, u.kind.zig() });
    for (all.items, 0..) |l, li| try cg.w(", p_{s}: [*]__E{d}, n_{s}: i64", .{ l.name, li, l.name });
    // La tabla de filas de cada lista de listas.
    for (all.items[p.lists.count()..], p.lists.count()..) |l, li| try cg.w(", t_{s}: [*]const __ZyRow(__zy_spmd_elem(__E{d}))", .{ l.name, li });
    try cg.ws(" };\n");
    try cg.writeIndent();
    try cg.ws("const __Out = struct { _z: i64 = 0");
    for (p.reds.keys(), p.reds.values()) |r, rk| try cg.w(", r_{s}: {s} = {s}", .{ r, rk.zig(), rk.zero() });
    try cg.ws(" };\n");
    try cg.writeIndent();
    // Vueltas por tramo: bastantes para que el coste fijo de un tramo (la
    // llamada, su casilla de acumuladores) no se note en un bucle ligero, y
    // pocas para repartir bien entre núcleos. Con `for` interno, una vuelta
    // externa ya es mucho trabajo.
    try cg.w("const __BLOCK: i64 = {d};\n", .{if (case_a) @as(u32, 4096) else p.jam});
    try cg.writeIndent();
    try cg.ws("fn __add(__a: *__Out, __b: __Out) bool {\n");
    for (p.reds.keys(), p.reds.values()) |r, rk| {
        try cg.writeIndent();
        if (rk == .float) {
            try cg.w("    __a.r_{s} += __b.r_{s};\n", .{ r, r });
            continue;
        }
        try cg.w("    {{ const __s = @addWithOverflow(__a.r_{s}, __b.r_{s}); if (__s[1] != 0) return false; __a.r_{s} = __s[0]; }}\n", .{ r, r, r });
    }
    try cg.writeIndent();
    try cg.ws("    _ = &__a; _ = &__b; return true;\n");
    try cg.writeIndent();
    try cg.ws("}\n");
    try cg.writeIndent();
    try cg.ws("fn __block(__inp: *const __In, __b0: i64, __b1: i64, __out: *__Out, __badp: *bool) void {\n");
    cg.indent += 1;
    // Copias locales: `__in`, para que LLVM no vuelva a leer sus campos en
    // cada vuelta, y la anomalía, que así vive en un registro (cada
    // operación comprobada la acumula sin saltos) y se publica al salir.
    try cg.writeIndent();
    try cg.ws("const __in = __inp.*;\n");
    try cg.writeIndent();
    try cg.ws("var __badl = false; const __bad = &__badl; defer if (__badl) { __badp.* = true; };\n");
    // Máscara de una lane: para calcular lo que es igual en todas.
    try cg.writeIndent();
    try cg.ws("const __mu: @Vector(1, bool) = @splat(true); _ = &__mu;\n");
    try cg.writeIndent();
    try cg.w("const __iota: @Vector({d}, i64) = std.simd.iota(i64, {d}); _ = &__iota; _ = &__in; _ = &__out; _ = &__bad;\n", .{ p.lw, p.lw });
    for (p.reds.keys(), p.reds.values()) |r, rk| {
        try cg.writeIndent();
        try cg.w("var __ra_{s}: @Vector({d}, {s}) = @splat({s}); var __rs_{s}: @Vector(1, {s}) = @splat({s}); _ = &__ra_{s}; _ = &__rs_{s};\n", .{ r, p.lw, rk.zig(), rk.zero(), r, rk.zig(), rk.zero(), r, r });
    }
    try cg.writeIndent();
    try cg.ws("var __i = __b0;\n");
    try cg.writeIndent();
    try cg.w("const __iotast = __iota * @as(@Vector({d}, i64), @splat(__in.st)); _ = &__iotast;\n", .{p.lw});
    // Sin bucle externo, las filas fijas dependen solo de valores uniformes:
    // una vez por tramo.
    if (case_a) try e.emitHoists();
    if (case_a) {
        try cg.writeIndent();
        try cg.w("while (__i < __b1) : (__i += {d}) {{\n", .{p.lw});
        cg.indent += 1;
        try cg.writeIndent();
        try cg.ws("if (__bad.*) return;\n");
        try cg.writeIndent();
        try cg.w("const __idx = @as(@Vector({d}, i64), @splat(__i)) + __iota;\n", .{p.lw});
        try cg.writeIndent();
        try cg.w("const __m0 = __idx < @as(@Vector({d}, i64), @splat(__b1)); _ = &__m0;\n", .{p.lw});
        try e.declLocals(true, p.locals.keys());
        try cg.writeIndent();
        // Sin multiplicar vectores de 64 bits por vuelta (AVX2 no la tiene).
        try cg.w("__l_{s} = @as(@Vector({d}, i64), @splat(__in.lo + __i * __in.st)) + __iotast;\n", .{ f.var_name, p.lw });
        e.lane_var = f.var_name;
        e.lane_first = "(__in.lo + __i * __in.st)";
        e.lane_unit = unitStep(f.iter.data.call.args);
        e.m_top = "__m0";
        try e.stmts(f.body, p.lw, "__m0");
    } else {
        if (p.jam > 1) {
            // Grupos de `jam` vueltas externas dentro de los mismos bucles
            // interiores (ver `Em.jam`); lo que sobre, de una en una abajo.
            try cg.writeIndent();
            try cg.w("while (__i + {d} <= __b1) : (__i += {d}) {{\n", .{ p.jam, p.jam });
            cg.indent += 1;
            try cg.writeIndent();
            try cg.ws("if (__bad.*) return;\n");
            try cg.writeIndent();
            try cg.ws("const __m0: @Vector(1, bool) = @splat(true); _ = &__m0;\n");
            e.jam = p.jam;
            e.shared.clearRetainingCapacity();
            try e.shared.put(cg.arena, p.inner.?.data.for_stmt.var_name, {});
            for (p.nested.keys(), p.nested.values()) |fnode, uni| {
                if (uni) try e.shared.put(cg.arena, fnode.data.for_stmt.var_name, {});
            }
            try e.declLocals(false, p.locals.keys());
            try cg.writeIndent();
            try cg.w("inline for (0..{d}) |__t| {{ __l_{s}[__t] = @splat(__in.lo + (__i + __t) * __in.st); }}\n", .{ p.jam, f.var_name });
            try e.emitHoists();
            e.m_top = "__m0";
            try e.stmts(f.body, 1, "__m0");
            e.jam = 1;
            cg.indent -= 1;
            try cg.writeIndent();
            try cg.ws("}\n");
        }
        try cg.writeIndent();
        try cg.ws("while (__i < __b1) : (__i += 1) {\n");
        cg.indent += 1;
        try cg.writeIndent();
        try cg.ws("if (__bad.*) return;\n");
        try cg.writeIndent();
        try cg.ws("const __m0: @Vector(1, bool) = @splat(true); _ = &__m0;\n");
        try e.declLocals(false, p.locals.keys());
        try cg.writeIndent();
        try cg.w("__l_{s} = @splat(__in.lo + __i * __in.st);\n", .{f.var_name});
        try e.emitHoists();
        e.m_top = "__m0";
        try e.stmts(f.body, 1, "__m0");
    }
    cg.indent -= 1;
    try cg.writeIndent();
    try cg.ws("}\n");
    // Los acumuladores de este tramo, a `__out` (enteros comprobados; floats
    // lane a lane, en orden).
    for (p.reds.keys(), p.reds.values()) |r, rk| {
        try cg.writeIndent();
        if (rk == .float) {
            try cg.w("{{ var __s: f64 = __rs_{s}[0]; inline for (0..{d}) |__q| __s += __ra_{s}[__q]; __out.r_{s} += __s; }}\n", .{ r, p.lw, r, r });
            continue;
        }
        try cg.w("{{ var __s: i64 = __rs_{s}[0]; inline for (0..{d}) |__q| {{ const __t = @addWithOverflow(__s, __ra_{s}[__q]); if (__t[1] != 0) __bad.* = true; __s = __t[0]; }} const __u = @addWithOverflow(__out.r_{s}, __s); if (__u[1] != 0) __bad.* = true; __out.r_{s} = __u[0]; }}\n", .{ r, p.lw, r, r, r });
    }
    cg.indent -= 1;
    try cg.writeIndent();
    try cg.ws("}\n");
    cg.indent -= 1;
    try cg.writeIndent();
    try cg.ws("}; } }).__make(");
    for (all.items, 0..) |l, li| {
        if (li > 0) try cg.ws(", ");
        try cg.ws("__zy_spmd_elem(@TypeOf(");
        try cg.emitExpr(l.node, scope);
        try cg.ws("))");
    }
    try cg.ws(");\n");

    // Entrada: los límites del bucle y los valores uniformes.
    const args = f.iter.data.call.args;
    try cg.writeIndent();
    try cg.w("var __spin{d}: __SP{d}.__In = undefined;\n", .{ id, id });
    try cg.writeIndent();
    // Solo donde la CPU multiplica enteros de 64 bits en vectores (ver
    // `Plan.vmul_only`); si no, el bucle original, sin coste.
    try cg.w("var __spok{d} = {s};\n", .{ id, if (p.vmul_only) "__zy_vmul64" else "true" });
    try cg.writeIndent();
    try cg.w("var __sphi{d}: i64 = 0;\n", .{id});
    const Bound = struct { field: []const u8, node: ?*Node, default: []const u8 };
    const bounds = [_]Bound{
        .{ .field = "lo", .node = if (args.len >= 2) args[0] else null, .default = "0" },
        .{ .field = "hi", .node = if (args.len >= 2) args[1] else args[0], .default = "0" },
        .{ .field = "st", .node = if (args.len == 3) args[2] else null, .default = "1" },
    };
    for (bounds) |bd| {
        const dst = if (std.mem.eql(u8, bd.field, "hi")) try std.fmt.allocPrint(cg.arena, "__sphi{d}", .{id}) else try std.fmt.allocPrint(cg.arena, "__spin{d}.{s}", .{ id, bd.field });
        try cg.writeIndent();
        if (bd.node) |bn| {
            try cg.ws("if (__zy_spmd_in_i64(");
            try cg.emitExpr(bn, scope);
            try cg.w(")) |__v| {s} = __v else __spok{d} = false;\n", .{ dst, id });
        } else try cg.w("{s} = {s};\n", .{ dst, bd.default });
    }
    try cg.writeIndent();
    try cg.w("if (__spin{d}.st == 0) __spok{d} = false;\n", .{ id, id });
    if (e.bits_outer) {
        // Las operaciones sin comprobar cuentan con que la variable del
        // bucle cabe en 29 bits.
        try cg.writeIndent();
        try cg.w("if (@abs(__spin{d}.lo) >= (1 << 29) or @abs(__sphi{d}) >= (1 << 29)) __spok{d} = false;\n", .{ id, id, id });
    }
    for (p.uniforms.values()) |u| {
        try cg.writeIndent();
        try cg.w("if (__zy_spmd_in_{s}(", .{switch (u.kind) {
            .int => "i64",
            .float => "f64",
            .boolean => "bool",
        }});
        try cg.emitExpr(u.node, scope);
        try cg.w(")) |__v| __spin{d}.u_{s} = __v else __spok{d} = false;\n", .{ id, u.name, id });
        if (e.bits_uniform.contains(u.name)) {
            try cg.writeIndent();
            try cg.w("if (__spok{d} and @abs(__spin{d}.u_{s}) >= (1 << 29)) __spok{d} = false;\n", .{ id, id, u.name, id });
        }
    }
    // Las listas: sus elementos (o filas) y su tamaño.
    for (all.items) |l| {
        try cg.writeIndent();
        try cg.ws("{ const __sl = __zy_spmd_slice(");
        try cg.emitExpr(l.node, scope);
        try cg.w("); __spin{d}.p_{s} = __sl.ptr; __spin{d}.n_{s} = @intCast(__sl.len); }}\n", .{ id, l.name, id, l.name });
    }
    // Una lista escrita que es el mismo objeto que otra de las que se leen
    // (`ys = xs`): las vueltas ya no serían independientes.
    for (p.lists.values()) |wl| {
        if (!wl.written) continue;
        for (p.lists.values()) |ol| {
            if (std.mem.eql(u8, ol.name, wl.name)) continue;
            try cg.writeIndent();
            try cg.w("if (@intFromPtr(__spin{d}.p_{s}) == @intFromPtr(__spin{d}.p_{s})) __spok{d} = false;\n", .{ id, wl.name, id, ol.name, id });
        }
    }
    // Las tablas de filas.
    for (p.lists2.values()) |l| {
        try cg.writeIndent();
        try cg.w("const __tab{d}_{s} = __zy_spmd_rowtab(__spin{d}.p_{s}, if (__spok{d}) __spin{d}.n_{s} else 0);\n", .{ id, l.name, id, l.name, id, id, l.name });
        try cg.writeIndent();
        try cg.w("if (__tab{d}_{s}) |__t| {{ __spin{d}.t_{s} = __t.ptr; }} else __spok{d} = false;\n", .{ id, l.name, id, l.name, id });
    }
    // Una lista escrita que es una fila de una lista de listas que se lee.
    for (p.lists.values()) |wl| {
        if (!wl.written) continue;
        for (p.lists2.values()) |rl| {
            try cg.writeIndent();
            try cg.w("if (__spok{d}) for (0..@intCast(__spin{d}.n_{s})) |__k| {{ if (@intFromPtr(__zy_spmd_slice(__spin{d}.p_{s}[__k]).ptr) == @intFromPtr(__spin{d}.p_{s})) __spok{d} = false; }}\n", .{ id, id, rl.name, id, rl.name, id, wl.name, id });
        }
    }
    // Una lista de listas escrita: sus filas, distintas entre sí y de todo
    // lo que se lee; y su copia.
    for (p.lists2.values()) |wl| {
        if (!wl.written) continue;
        try cg.writeIndent();
        try cg.w("var __rw{d}_{s}: ?[]usize = null;\n", .{ id, wl.name });
        try cg.writeIndent();
        try cg.w("if (__spok{d}) {{ __rw{d}_{s} = __zy_spmd_rows_sorted(__spin{d}.p_{s}, __spin{d}.n_{s}); if (__rw{d}_{s} == null) __spok{d} = false; }}\n", .{ id, id, wl.name, id, wl.name, id, wl.name, id, wl.name, id });
        try cg.writeIndent();
        try cg.w("if (__rw{d}_{s}) |__srt| {{\n", .{ id, wl.name });
        for (p.lists2.values()) |ol| {
            if (std.mem.eql(u8, ol.name, wl.name)) continue;
            try cg.writeIndent();
            try cg.w("    if (__zy_spmd_rows_meet(__srt, __spin{d}.p_{s}, __spin{d}.n_{s})) __spok{d} = false;\n", .{ id, ol.name, id, ol.name, id });
        }
        for (p.lists.values()) |ol| {
            try cg.writeIndent();
            try cg.w("    if (__zy_spmd_has(__srt, @intFromPtr(__spin{d}.p_{s}))) __spok{d} = false;\n", .{ id, ol.name, id });
        }
        try cg.writeIndent();
        try cg.ws("    _ = &__srt;\n");
        try cg.writeIndent();
        try cg.ws("}\n");
        try cg.writeIndent();
        try cg.w("const __snap2{d}_{s} = __zy_spmd_rows_snap(__spin{d}.p_{s}, if (__spok{d}) __spin{d}.n_{s} else 0);\n", .{ id, wl.name, id, wl.name, id, id, wl.name });
        try cg.writeIndent();
        try cg.w("if (__snap2{d}_{s} == null) __spok{d} = false;\n", .{ id, wl.name, id });
    }
    // Copia de lo que se va a escribir: si la región se descarta, se
    // restaura antes de ejecutar el bucle original.
    for (p.lists.values()) |wl| {
        if (!wl.written) continue;
        try cg.writeIndent();
        try cg.w("var __snap{d}_{s}: ?[]@TypeOf(__spin{d}.p_{s}[0]) = null;\n", .{ id, wl.name, id, wl.name });
        try cg.writeIndent();
        try cg.w("if (__spok{d}) {{ __snap{d}_{s} = std.heap.c_allocator.dupe(@TypeOf(__spin{d}.p_{s}[0]), __spin{d}.p_{s}[0..@intCast(__spin{d}.n_{s})]) catch null; if (__snap{d}_{s} == null) __spok{d} = false; }}\n", .{ id, id, wl.name, id, wl.name, id, wl.name, id, wl.name, id, wl.name, id });
    }
    try cg.writeIndent();
    try cg.w("if (__spok{d}) {{\n", .{id});
    try cg.writeIndent();
    try cg.w("    if (__zy_spmd_run(__SP{d}, &__spin{d}, if (__spok{d}) __zy_spmd_range_len(__spin{d}.lo, __sphi{d}, __spin{d}.st) else 0)) |__r| {{\n", .{ id, id, id, id, id, id });
    for (p.reds.keys()) |r| {
        try cg.writeIndent();
        const target = cg.name_alias.get(r) orelse try cg.sanitizeIdent(r);
        try cg.w("        __zy_spmd_commit(&{s}, __r.r_{s});\n", .{ target, r });
    }
    try cg.writeIndent();
    try cg.ws("        _ = &__r;\n");
    try cg.writeIndent();
    try cg.w("    }} else __spok{d} = false;\n", .{id});
    try cg.writeIndent();
    try cg.ws("}\n");
    for (p.lists.values()) |wl| {
        if (!wl.written) continue;
        try cg.writeIndent();
        try cg.w("if (__snap{d}_{s}) |__sn| {{ if (!__spok{d}) @memcpy(__spin{d}.p_{s}[0..__sn.len], __sn); std.heap.c_allocator.free(__sn); }}\n", .{ id, wl.name, id, id, wl.name });
    }
    for (p.lists2.values()) |l| {
        try cg.writeIndent();
        try cg.w("if (__tab{d}_{s}) |__t| std.heap.c_allocator.free(__t);\n", .{ id, l.name });
    }
    for (p.lists2.values()) |wl| {
        if (!wl.written) continue;
        try cg.writeIndent();
        try cg.w("if (__snap2{d}_{s}) |__sn| __zy_spmd_rows_restore(__spin{d}.p_{s}, __sn, !__spok{d});\n", .{ id, wl.name, id, wl.name, id });
        try cg.writeIndent();
        try cg.w("if (__rw{d}_{s}) |__srt| std.heap.c_allocator.free(__srt);\n", .{ id, wl.name });
    }
    // Vuelta atrás: el bucle original.
    try cg.writeIndent();
    try cg.w("if (!__spok{d}) {{\n", .{id});
    cg.indent += 1;
    const fb = p.fallback orelse node;
    try cg.spmd_done.put(cg.arena, fb, {});
    const saved_wb = cg.range_writeback;
    cg.range_writeback = p.fallback_writeback;
    try stmt_mod.emitStmt(cg, fb, scope);
    cg.range_writeback = saved_wb;
    cg.indent -= 1;
    try cg.writeIndent();
    try cg.ws("}\n");
    cg.indent -= 1;
    try cg.writeIndent();
    try cg.ws("}\n");
}
