// Collections codegen: list/dict/set literals and comprehensions. Extracted
// from codegen/mod.zig as part of the Fase 0 reorganization. Free functions
// over `*Codegen`; `emitExpr`/`emitCoerced` in mod.zig delegate here. Calls to
// methods that remain on the struct go through `self.` (e.g. `self.emitExpr`).
const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const arrmod = @import("../stdlib/arrays.zig");

const Node = ast.Node;
const Type = types.Type;
const codegen = @import("mod.zig");
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Scope = @import("scope.zig").Scope;
const expr = @import("expr.zig");

/// Emit the spread of `*iterable` into the collection being built: each item
/// of the iterable is appended/added to `<prefix><n>`.
fn emitSpread(self: *Codegen, n: u32, prefix: []const u8, method: []const u8, iter: *Node, dyn: bool, scope: *Scope) CodegenError!void {
    const m = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("{{ const __sp{d} = ", .{m});
    try self.emitExpr(iter, scope);
    try self.w("; for (__zy_as_slice(__sp{d})) |__e{d}| {{ {s}{d}.{s}(", .{ m, m, prefix, n, method });
    if (dyn) {
        try self.w("ZyAny.from(__e{d})", .{m});
    } else {
        try self.w("__e{d}", .{m});
    }
    try self.ws("); } } ");
}

/// True when `n` is a pure side-effect-free literal (or scalar identifier when
/// `allow_ident` is true) suitable for emitting inside a static/compact table
/// initializer loop instead of N inline `.put`/`.append`/`.add` statements.
fn isSimpleTableExpr(self: *Codegen, n: *Node, allow_ident: bool) bool {
    return switch (n.kind) {
        .string_literal, .float_literal, .bool_literal, .none_literal => true,
        .int_literal => n.data.int_literal.value >= -4611686018427387904 and n.data.int_literal.value <= 4611686018427387903,
        .identifier => allow_ident and !mayBeUnhashable(self, self.typeOf(n)) and blk: {
            const t = self.typeOf(n) orelse break :blk false;
            break :blk t.kind == .int or t.kind == .float or t.kind == .bool or t.kind == .string;
        },
        else => false,
    };
}

pub fn emitList(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const list = node.data.list;
    const lty = self.typeOf(node);
    var et = try listElemTypeName(self, lty);
    // `[s]` with `s` a parameter of no known type (`anytype`): a list of
    // whatever it is.
    if (list.elements.len == 1 and list.elements[0].kind == .identifier) if (scope.lookup(list.elements[0].data.identifier.name)) |st| if (st.kind == .unknown) {
        et = try std.fmt.allocPrint(self.arena, "@TypeOf({s})", .{try self.sanitizeIdent(list.elements[0].data.identifier.name)});
    };
    // Materialize the literal as a growable `ZyList(T)` so the result supports
    // append/insert/pop and indexed mutation. Elements are appended in order
    // inside a labeled block that yields the constructed list.
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    const dyn = isDynamicElem(lty);
    const poly_base = polyElemBase(lty);
    if (list.elements.len >= 16 and poly_base == null and lty != null and lty.?.elem != null and lty.?.elem.?.kind != .unknown) {
        const allow_ident = list.elements.len <= 256 and !dyn;
        var all_simple = true;
        for (list.elements) |e| if (!isSimpleTableExpr(self, e, allow_ident)) {
            all_simple = false;
            break;
        };
        if (all_simple) {
            try self.w("__lblk{d}: {{ const __lp{d} = [_]{s}{{ ", .{ n, n, et });
            for (list.elements, 0..) |e, idx| {
                if (idx > 0) try self.ws(", ");
                try emitElemTyped(self, e, dyn, lty.?.elem, scope);
            }
            try self.w(" }}; var __lst{d} = ZyList({s}).init(); for (__lp{d}) |__e{d}| __lst{d}.append(__e{d}); _ = &__lst{d}; break :__lblk{d} __lst{d}; }}", .{ n, et, n, n, n, n, n, n, n });
            return;
        }
    }
    try self.w("__lblk{d}: {{ var __lst{d} = ZyList({s}).init(); ", .{ n, n, et });
    for (list.elements) |e| {
        // `*iterable` spreads the iterable's items into the literal.
        if (e.kind == .star_expr) {
            try emitSpread(self, n, "__lst", "append", e.data.star_expr.value, dyn, scope);
            continue;
        }
        try self.w("__lst{d}.append(", .{n});
        if (poly_base) |base| {
            try self.emitPolyBox(base, e, scope);
        } else {
            try emitElemTyped(self, e, dyn, if (lty) |l| l.elem else null, scope);
        }
        try self.ws("); ");
    }
    // Take the address so Zig does not warn "never mutated" for empty lists
    // (the result is mutated later through the receiving variable).
    try self.w("_ = &__lst{d}; break :__lblk{d} __lst{d}; }}", .{ n, n, n });
}

/// True when a list/set/dict's element (value) type is the dynamic `ZyAny`.
pub fn isDynamicElem(t: ?*Type) bool {
    // (One never learned lowers to `ZyAny` too: `types.elemTypeName`.)
    return t != null and t.?.elem != null and (t.?.elem.?.kind == .dynamic or t.?.elem.?.kind == .unknown);
}

/// When a list/set's element type is a polymorphic instance, return the common
/// base class name (the tagged union `__ZyPoly_<base>`'s base); else null.
pub fn polyElemBase(t: ?*Type) ?[]const u8 {
    if (t != null and t.?.elem != null and
        t.?.elem.?.kind == .instance and t.?.elem.?.is_polymorphic)
    {
        return t.?.elem.?.class_name;
    }
    return null;
}

/// May a value of type `t` have no hash (a list, dict, set, bytearray; an
/// object of a class with `__eq__` and no `__hash__`, or `__hash__ = None`;
/// a tuple holding one; a value of no fixed type)? As a dict key or a set
/// item it is checked (runtime `__zy_key_hashed_try`). (A set may be a
/// frozenset.)
pub fn mayBeUnhashable(self: *Codegen, t: ?*Type) bool {
    const ty = t orelse return false;
    return switch (ty.kind) {
        .list => ty.fixed_len == null and (!ty.var_tuple or mayBeUnhashable(self, ty.elem)),
        .tuple => for (ty.tuple_elems) |e| {
            if (mayBeUnhashable(self, e)) break true;
        } else false,
        .optional => mayBeUnhashable(self, ty.elem),
        .instance => !ty.is_class_ref and self.m.classes.contains(ty.class_name) and @import("classes.zig").unhashable(self, ty.class_name),
        .dict, .set, .bytearray, .dynamic => true,
        else => false,
    };
}

/// A dict key or set item of type `t` about to be emitted: when it may have
/// no hash, the start of its check, with Python's TypeError where the
/// program catches it (`hashedClose` ends it).
pub const Hashed = struct { on: bool = false, suffix: []const u8 = "" };
pub fn hashedOpen(self: *Codegen, t: ?*Type) CodegenError!Hashed {
    // An object whose class's `__hash__` may raise, where that can be caught:
    // hashed first, its exception Python's (`__zy_key_prehashed_try`; the
    // operation then takes that hash, `__zy_keyHash`).
    if (t) |kt| if (kt.kind == .instance and !kt.is_class_ref and self.m.classMethod(kt.class_name, "__hash__") != null and
        @import("exceptions.zig").methodRaises(self, try std.fmt.allocPrint(self.arena, "{s}___hash__", .{kt.class_name})))
    {
        if (try @import("exceptions.zig").wrapForAny(self)) |wr| {
            try self.ws(wr.prefix);
            try self.ws("__zy_key_prehashed_try(");
            return .{ .on = true, .suffix = wr.suffix };
        }
    };
    if (!mayBeUnhashable(self, t)) return .{};
    const wrap = try @import("exceptions.zig").wrapFor(self, "TypeError");
    if (wrap) |wr| try self.ws(wr.prefix);
    try self.ws(if (wrap != null) "__zy_key_hashed_try(" else "__zy_key_hashed(");
    return .{ .on = true, .suffix = if (wrap) |wr| wr.suffix else "" };
}
/// The end of `hashedOpen`'s check (`what`: "dict key", "set element").
pub fn hashedClose(self: *Codegen, h: Hashed, what: []const u8) CodegenError!void {
    if (!h.on) return;
    try self.w(", \"{s}\")", .{what});
    try self.ws(h.suffix);
}

/// True when a dict's key type is the dynamic `ZyAny`.
pub fn isDynamicKey(t: ?*Type) bool {
    return t != null and t.?.key != null and (t.?.key.?.kind == .dynamic or t.?.key.?.kind == .unknown);
}

/// Emit a collection element, wrapping it in `ZyAny.from(...)` when the target
/// element type is the dynamic value type so heterogeneous collections store a
/// uniform `ZyAny`. Otherwise emit the value directly.
/// Como `emitElem`, pero sabiendo el tipo que el contenedor espera. Hace falta
/// para un literal vacío dentro de otro literal (`{"a": ["b"], "d": []}`): por
/// su cuenta, `[]` cae en el tipo por defecto y no encaja con el del dict.
pub fn emitElemTyped(self: *Codegen, e: *Node, dyn: bool, want: ?*Type, scope: *Scope) CodegenError!void {
    if (!dyn) {
        if (want) |w| {
            const empty = switch (e.kind) {
                .list => e.data.list.elements.len == 0,
                .dict => e.data.dict.entries.len == 0,
                .set => e.data.set.elements.len == 0,
                else => false,
            };
            if (empty and (w.kind == .list or w.kind == .set or w.kind == .dict)) {
                try self.w("{s}.init()", .{try types.zigTypeName(self.arena, w)});
                return;
            }
            // El elemento se coacciona al tipo del contenedor: una tupla con
            // una posición dinámica necesita que esa posición se envuelva, y
            // un entero que entra en una lista de floats, que se convierta.
            try self.emitCoerced(e, w, scope);
            return;
        }
        try self.emitExpr(e, scope);
        return;
    }
    return emitElem(self, e, dyn, scope);
}

/// The key of a lookup (`d.get(k)`, `d.pop(k)`, `k in d`). Of a dict whose
/// key type was never learned: as a value of any type (`ZyAny`).
pub fn emitLookupKey(self: *Codegen, recv_ty: *Type, e: *Node, dyn: bool, scope: *Scope) CodegenError!void {
    // A key that may have no hash: checked first (`{1: 2}.get([])` is
    // Python's TypeError).
    const h = try hashedOpen(self, self.typeOf(e));
    try emitLookupKeyRaw(self, recv_ty, e, dyn, scope);
    try hashedClose(self, h, if (recv_ty.kind == .set) "set element" else "dict key");
}

fn emitLookupKeyRaw(self: *Codegen, recv_ty: *Type, e: *Node, dyn: bool, scope: *Scope) CodegenError!void {
    const unknown_key = if (recv_ty.key) |k| k.kind == .unknown else (recv_ty.elem == null or recv_ty.elem.?.kind == .unknown);
    // (A key type never learned: the dict's keys are of any type, `ZyAny`,
    // as its type lowers. It may still hold some: a store mono did not type,
    // `cls.handlers.setdefault(k, [])` through a captured class.)
    if (unknown_key) return @import("widen.zig").emitAsAny(self, e, scope);
    return emitElem(self, e, dyn, scope);
}

pub fn emitElem(self: *Codegen, e: *Node, dyn: bool, scope: *Scope) CodegenError!void {
    if (!dyn) {
        try self.emitExpr(e, scope);
        return;
    }
    // A bare `None` literal has no payload type to infer; route it through the
    // dedicated none constructor.
    if (e.kind == .none_literal) {
        try self.ws("ZyAny.fromNone()");
        return;
    }
    try @import("widen.zig").emitAsAny(self, e, scope);
}

pub fn listElemTypeName(self: *Codegen, lty: ?*Type) ![]const u8 {
    if (lty != null and (lty.?.kind == .list or lty.?.kind == .set) and lty.?.elem != null) {
        return elemTypeName(self, lty.?.elem.?);
    }
    return "ZyInt";
}

/// An element type nothing ever pinned down (`xs = []` that is only passed
/// around): its items, should any come, are of any type.
pub fn elemTypeName(self: *Codegen, t: *Type) ![]const u8 {
    if (t.kind == .unknown) return "ZyAny";
    return types.zigTypeName(self.arena, t);
}

/// Emit a dict literal as an inline block building a ZyDict(K, V).
pub fn emitDictLiteral(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const ty = self.typeOf(node);
    const kt = if (ty != null and ty.?.kind == .dict and ty.?.key != null) try elemTypeName(self, ty.?.key.?) else "ZyInt";
    const vt = if (ty != null and ty.?.kind == .dict and ty.?.elem != null) try elemTypeName(self, ty.?.elem.?) else "ZyInt";
    const dyn_k = isDynamicKey(ty);
    const dyn_v = isDynamicElem(ty);
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    // Large constant/scalar dict literals (e.g. locale_alias, encodings.aliases,
    // errno.errorcode, user lookup tables): emit a static table + 1-line loop
    // instead of N inline `.put(...)` calls that cause O(N^2) LLVM compile times.
    if (node.data.dict.entries.len >= 12 and ty != null and ty.?.kind == .dict and ty.?.key != null and ty.?.elem != null and
        ty.?.key.?.kind != .unknown and ty.?.elem.?.kind != .unknown)
    {
        const allow_ident = node.data.dict.entries.len <= 256 and !dyn_k and !dyn_v;
        var all_simple = true;
        for (node.data.dict.entries) |e| {
            if (!isSimpleTableExpr(self, e.key, allow_ident) or !isSimpleTableExpr(self, e.value, allow_ident)) {
                all_simple = false;
                break;
            }
        }
        if (all_simple) {
            try self.w("__dblk{d}: {{ const __dp{d} = [_]struct {{ {s}, {s} }}{{ ", .{ n, n, kt, vt });
            for (node.data.dict.entries, 0..) |e, idx| {
                if (idx > 0) try self.ws(", ");
                try self.ws(".{ ");
                try emitElemTyped(self, e.key, dyn_k, ty.?.key, scope);
                try self.ws(", ");
                try emitElemTyped(self, e.value, dyn_v, ty.?.elem, scope);
                try self.ws(" }");
            }
            try self.w(" }}; var __d{d} = ZyDict({s}, {s}).init(); for (__dp{d}) |__e{d}| __d{d}.put(__e{d}[0], __e{d}[1]); _ = &__d{d}; break :__dblk{d} __d{d}; }}", .{ n, kt, vt, n, n, n, n, n, n, n, n });
            return;
        }
    }
    try self.w("__dblk{d}: {{ var __d{d} = ZyDict({s}, {s}).init(); ", .{ n, n, kt, vt });
    for (node.data.dict.entries) |e| {
        // `**mapping` copies every entry of the spread dict, later entries
        // overriding earlier ones (Python semantics).
        if (e.key.kind == .star_expr and e.key.data.star_expr.double) {
            const m = self.tmp_counter;
            self.tmp_counter += 1;
            try self.w("{{ const __sp{d} = ", .{m});
            // A value of no fixed type: the dict it holds.
            const sp_dyn = if (self.typeOf(e.key.data.star_expr.value)) |st| st.kind == .dynamic else false;
            // (Its TypeError goes where the program catches it.)
            const sp_wrap: @import("exceptions.zig").RaiseWrap = if (!sp_dyn) .{} else if (self.cur_can_raise or self.cur_try_label != null)
                try @import("exceptions.zig").raiseWrap(self)
            else
                .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
            if (sp_dyn) try self.w("{s}__zy_any_spread_dict_try(", .{sp_wrap.prefix});
            try self.emitExpr(e.key.data.star_expr.value, scope);
            if (sp_dyn) try self.w("){s}", .{sp_wrap.suffix});
            try self.w("; for (__sp{d}.items.items) |__e{d}| {{ if (__e{d}.used) __d{d}.put(__e{d}.key, __e{d}.value); }} }} ", .{ m, m, m, n, m, m });
            continue;
        }
        try self.w("__d{d}.put(", .{n});
        const hk = try hashedOpen(self, if (ty) |d| d.key else null);
        try emitElemTyped(self, e.key, dyn_k, if (ty) |d| d.key else null, scope);
        try hashedClose(self, hk, "dict key");
        try self.ws(", ");
        try emitElemTyped(self, e.value, dyn_v, if (ty) |d| d.elem else null, scope);
        try self.ws("); ");
    }
    // Suppress "local never mutated" for empty literals; the result is
    // returned by value and mutated through the receiving variable.
    try self.w("_ = &__d{d}; break :__dblk{d} __d{d}; }}", .{ n, n, n });
}

/// Emit a set literal as an inline block building a ZySet(E).
pub fn emitSetLiteral(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const ty = self.typeOf(node);
    const et = if (ty != null and ty.?.kind == .set and ty.?.elem != null) try elemTypeName(self, ty.?.elem.?) else "ZyInt";
    const dyn = isDynamicElem(ty);
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    if (node.data.set.elements.len >= 16 and ty != null and ty.?.kind == .set and ty.?.elem != null and ty.?.elem.?.kind != .unknown) {
        const allow_ident = node.data.set.elements.len <= 256 and !dyn;
        var all_simple = true;
        for (node.data.set.elements) |e| if (!isSimpleTableExpr(self, e, allow_ident)) {
            all_simple = false;
            break;
        };
        if (all_simple) {
            try self.w("__sblk{d}: {{ const __sp{d} = [_]{s}{{ ", .{ n, n, et });
            for (node.data.set.elements, 0..) |e, idx| {
                if (idx > 0) try self.ws(", ");
                try emitElem(self, e, dyn, scope);
            }
            try self.w(" }}; var __s{d} = ZySet({s}).init(); for (__sp{d}) |__e{d}| __s{d}.add(__e{d}); _ = &__s{d}; break :__sblk{d} __s{d}; }}", .{ n, et, n, n, n, n, n, n, n });
            return;
        }
    }
    try self.w("__sblk{d}: {{ var __s{d} = ZySet({s}).init(); ", .{ n, n, et });
    for (node.data.set.elements) |e| {
        if (e.kind == .star_expr) {
            try emitSpread(self, n, "__s", "add", e.data.star_expr.value, dyn, scope);
            continue;
        }
        try self.w("__s{d}.add(", .{n});
        const hs = try hashedOpen(self, if (ty) |st| st.elem else null);
        try emitElem(self, e, dyn, scope);
        try hashedClose(self, hs, "set element");
        try self.ws("); ");
    }
    try self.w("_ = &__s{d}; break :__sblk{d} __s{d}; }}", .{ n, n, n });
}

/// Emit the iterable of a comprehension clause, unwrapping a set's backing
/// slice so `for` works over the underlying items.
pub fn emitCompIterable(self: *Codegen, iter: *Node, scope: *Scope) CodegenError!void {
    const t = self.typeOf(iter);
    if (t != null and t.?.kind == .set) {
        try self.ws("@constCast(&");
        try self.emitExpr(iter, scope);
        try self.ws(").slice()");
        return;
    }
    // A ZyList(T) iterable exposes its backing slice via `.slice()`, so the
    // comprehension's `for` loop iterates the underlying elements.
    if (t != null and t.?.kind == .list) {
        try self.ws("@constCast(&");
        try self.emitExpr(iter, scope);
        try self.ws(").slice()");
        return;
    }
    // Un dict se recorre por sus claves, en orden de inserción.
    if (t != null and t.?.kind == .dict) {
        try self.ws("@constCast(&(");
        try self.emitExpr(iter, scope);
        try self.ws(").keysList()).slice()");
        return;
    }
    // A text file: its lines (`[l.strip() for l in f]`).
    if (t != null and t.?.kind == .instance and std.mem.eql(u8, t.?.class_name, "__ZyFile")) {
        try self.ws("@constCast(&__zy_file_readlines(");
        try self.emitExpr(iter, scope);
        try self.ws(")).slice()");
        return;
    }
    // Un generador se vacía en una lista y se recorre su slice: `for` de Zig no
    // sabe consumir un generador, y la comprehension lo consume entero.
    if (t != null and t.?.kind == .generator) {
        try self.ws("@constCast(&__zy_gen_list(");
        try self.emitExpr(iter, scope);
        try self.ws(")).slice()");
        return;
    }
    // Un ndarray: sus elementos (como valores de Python) o sus filas.
    if (t != null and arrmod.ndOf(t.?) != null) {
        try self.ws("__zy_arr_items(");
        try self.emitExpr(iter, scope);
        try self.ws(")");
        return;
    }
    // Un texto da sus caracteres como textos de uno, no sus bytes.
    if (t != null and t.?.kind == .string) {
        try self.ws("__zy_str_chars(");
        try self.emitExpr(iter, scope);
        try self.ws(")");
        return;
    }
    // Un objeto con `__iter__`/`__next__`: recorrido entero.
    if (self.typeOf(iter)) |it_t| if (it_t.kind == .instance and !it_t.is_class_ref and self.m.classMethod(it_t.class_name, "__iter__") != null) {
        try self.ws("(");
        _ = try @import("call.zig").emitIterObjAsList(self, iter, scope);
        try self.ws(").items.items");
        return;
    };
    // An object whose class has no `__iter__` (`for v in self` in a mixin
    // whose subclasses have it): its object's, by its class's table when it
    // runs (`__zy_as_slice`), else Python's TypeError.
    if (t != null and t.?.kind == .instance and !t.?.is_class_ref and self.m.classes.contains(t.?.class_name) and
        self.m.classMethod(t.?.class_name, "__iter__") == null)
    {
        try self.ws("__zy_as_slice(");
        try self.emitExpr(iter, scope);
        try self.ws(")");
        return;
    }
    // `bytes` / `bytearray` dan sus bytes como enteros.
    if (t != null and (t.?.kind == .bytes or t.?.kind == .bytearray)) {
        try self.ws("__zy_b_ints(");
        try self.emitExpr(iter, scope);
        try self.ws(")");
        return;
    }
    // Un valor dinámico decide en ejecución qué recorre (como en un `for`).
    if (t != null and t.?.kind == .dynamic) {
        try self.emitExpr(iter, scope);
        try self.ws(".iterSlice()");
        return;
    }
    // A ZyRange is materialized to a backing slice so the comprehension's
    // `for` loop can iterate it (Zig cannot `for` over a ZyRange directly);
    // so is a view of a dict (what the dict holds now).
    if (t != null and (t.?.kind == .range or t.?.kind == .dictview)) {
        try self.ws("__zy_as_slice(");
        try self.emitExpr(iter, scope);
        try self.ws(")");
        return;
    }
    try self.emitExpr(iter, scope);
}

/// ¿Se recorre una tupla? Una tupla de Zig es una estructura con campos
/// numerados, no una secuencia: solo se puede recorrer con `inline for`, que
/// desenrolla el bucle en tiempo de compilación. Es lo que hace falta para
/// `[f(v) for v in par]` cuando `par` es un `(a, b)`.
fn compIterIsTuple(self: *Codegen, iter: *Node) bool {
    const t = self.typeOf(iter) orelse return false;
    return t.kind == .tuple;
}

pub fn emitListComp(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    // Ni los alias ni el **ámbito** de las variables de una comprehension salen
    // de ella: en Python 3 no se filtran. Sin el ámbito propio, un `for e in
    // ...` posterior creía que `e` ya estaba declarada y emitía una asignación
    // a una variable que no existía.
    const saved_alias = try self.snapshotAliases();
    defer self.restoreAliases(saved_alias);
    const comp = node.data.list_comp;
    const ty = self.typeOf(node);
    const et = if (ty != null and ty.?.kind == .list and ty.?.elem != null) try elemTypeName(self, ty.?.elem.?) else "ZyInt";
    // Los tramos de un bucle `par(...)`: en paralelo (par_loops.zig).
    if (try @import("par_loops.zig").tryEmit(self, node, et, scope)) return;
    const dyn = isDynamicElem(ty);
    // Nested comprehensions must not share the accumulator name or block
    // label, so each one gets a unique suffix.
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    // The accumulator never escapes and is never rebound, so its storage
    // pointer is loop-invariant: take it once instead of per append.
    try self.w("__cblk{d}: {{ const __lb{d} = ZyList({s}).init(); const __al{d} = __lb{d}.items; ", .{ n, n, et, n, n });
    var cscope = Scope.initChild(self.arena, scope);
    try emitCompListLoops(self, comp.clauses, comp.element, dyn, &cscope, 0, n);
    try self.w("break :__cblk{d} __lb{d}; }}", .{ n, n });
}

pub fn emitCompListLoops(self: *Codegen, clauses: []ast.CompClause, element: *Node, dyn: bool, scope: *Scope, idx: usize, n: u32) CodegenError!void {
    if (idx >= clauses.len) {
        try self.w("__al{d}.append(__zy_coll_alloc(), ", .{n});
        try emitElem(self, element, dyn, scope);
        try self.ws(") catch @panic(\"MemoryError\"); ");
        return;
    }
    const cl = clauses[idx];
    if (idx == clauses.len - 1) {
        if (try emitCompRangeSplit(self, cl, CompTail{ .list = .{ .element = element, .dyn = dyn, .n = n } }, clauses.len == 1, scope)) return;
    }
    const range_loop = try openCompLoop(self, cl, scope);
    try bindCompVar(self, cl, scope);
    if (cl.cond) |cnd| {
        // `if x` con `x` un número, un texto o una lista: su verdad de Python.
        try self.ws("if (");
        try self.emitTruthy(cnd, scope);
        try self.ws(") { ");
    }
    try emitCompListLoops(self, clauses, element, dyn, scope, idx + 1, n);
    if (cl.cond != null) try self.ws("} ");
    try self.ws("} ");
    if (range_loop) try self.ws("} ");
}

pub fn emitSetComp(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    // Ni los alias ni el **ámbito** de las variables de una comprehension salen
    // de ella: en Python 3 no se filtran. Sin el ámbito propio, un `for e in
    // ...` posterior creía que `e` ya estaba declarada y emitía una asignación
    // a una variable que no existía.
    const saved_alias = try self.snapshotAliases();
    defer self.restoreAliases(saved_alias);
    const comp = node.data.set_comp;
    const ty = self.typeOf(node);
    const et = if (ty != null and ty.?.kind == .set and ty.?.elem != null) try elemTypeName(self, ty.?.elem.?) else "ZyInt";
    const dyn = isDynamicElem(ty);
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("__cblk{d}: {{ var __sc{d} = ZySet({s}).init(); ", .{ n, n, et });
    var cscope = Scope.initChild(self.arena, scope);
    try emitCompSetLoops(self, comp.clauses, comp.element, dyn, &cscope, 0, n);
    try self.w("break :__cblk{d} __sc{d}; }}", .{ n, n });
}

pub fn emitCompSetLoops(self: *Codegen, clauses: []ast.CompClause, element: *Node, dyn: bool, scope: *Scope, idx: usize, n: u32) CodegenError!void {
    if (idx >= clauses.len) {
        try self.w("__sc{d}.add(", .{n});
        try emitElem(self, element, dyn, scope);
        try self.ws("); ");
        return;
    }
    const cl = clauses[idx];
    if (idx == clauses.len - 1) {
        if (try emitCompRangeSplit(self, cl, CompTail{ .set = .{ .element = element, .dyn = dyn, .n = n } }, clauses.len == 1, scope)) return;
    }
    const range_loop = try openCompLoop(self, cl, scope);
    try bindCompVar(self, cl, scope);
    if (cl.cond) |cnd| {
        // `if x` con `x` un número, un texto o una lista: su verdad de Python.
        try self.ws("if (");
        try self.emitTruthy(cnd, scope);
        try self.ws(") { ");
    }
    try emitCompSetLoops(self, clauses, element, dyn, scope, idx + 1, n);
    if (cl.cond != null) try self.ws("} ");
    try self.ws("} ");
    if (range_loop) try self.ws("} ");
}

pub fn emitDictComp(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    // Ni los alias ni el **ámbito** de las variables de una comprehension salen
    // de ella: en Python 3 no se filtran. Sin el ámbito propio, un `for e in
    // ...` posterior creía que `e` ya estaba declarada y emitía una asignación
    // a una variable que no existía.
    const saved_alias = try self.snapshotAliases();
    defer self.restoreAliases(saved_alias);
    const comp = node.data.dict_comp;
    const ty = self.typeOf(node);
    const kt = if (ty != null and ty.?.kind == .dict and ty.?.key != null) try elemTypeName(self, ty.?.key.?) else "ZyInt";
    const vt = if (ty != null and ty.?.kind == .dict and ty.?.elem != null) try elemTypeName(self, ty.?.elem.?) else "ZyInt";
    const dyn_k = isDynamicKey(ty);
    const dyn_v = isDynamicElem(ty);
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("__cblk{d}: {{ var __dc{d} = ZyDict({s}, {s}).init(); ", .{ n, n, kt, vt });
    var cscope = Scope.initChild(self.arena, scope);
    try emitCompDictLoops(self, comp.clauses, comp.key, comp.value, dyn_k, dyn_v, &cscope, 0, n);
    try self.w("break :__cblk{d} __dc{d}; }}", .{ n, n });
}

pub fn emitCompDictLoops(self: *Codegen, clauses: []ast.CompClause, key: *Node, value: *Node, dyn_k: bool, dyn_v: bool, scope: *Scope, idx: usize, n: u32) CodegenError!void {
    if (idx >= clauses.len) {
        try self.w("__dc{d}.put(", .{n});
        try emitElem(self, key, dyn_k, scope);
        try self.ws(", ");
        try emitElem(self, value, dyn_v, scope);
        try self.ws("); ");
        return;
    }
    const cl = clauses[idx];
    if (idx == clauses.len - 1) {
        if (try emitCompRangeSplit(self, cl, CompTail{ .dict = .{ .key = key, .value = value, .dyn_k = dyn_k, .dyn_v = dyn_v, .n = n } }, clauses.len == 1, scope)) return;
    }
    const range_loop = try openCompLoop(self, cl, scope);
    try bindCompVar(self, cl, scope);
    if (cl.cond) |cnd| {
        // `if x` con `x` un número, un texto o una lista: su verdad de Python.
        try self.ws("if (");
        try self.emitTruthy(cnd, scope);
        try self.ws(") { ");
    }
    try emitCompDictLoops(self, clauses, key, value, dyn_k, dyn_v, scope, idx + 1, n);
    if (cl.cond != null) try self.ws("} ");
    try self.ws("} ");
    if (range_loop) try self.ws("} ");
}

/// What a comprehension does with each element it produces.
pub const CompTail = union(enum) {
    list: struct { element: *Node, dyn: bool, n: u32 },
    /// `sum/any/all/min/max` de una comprensión: acumular, no guardar.
    reduce: struct {
        element: *Node,
        op: ReduceOp,
        sum_mode: SumMode,
        dyn: bool,
        has_key: bool = false,
        key_raises: bool = false,
        n: u32,
    },
    set: struct { element: *Node, dyn: bool, n: u32 },
    dict: struct { key: *Node, value: *Node, dyn_k: bool, dyn_v: bool, n: u32 },
};

pub const SumMode = enum { none, int_boxed, int_native, bool_cnt, float_f64, float_f32, dyn_any, list_extend };

fn emitCompTail(self: *Codegen, tail: CompTail, scope: *Scope) CodegenError!void {
    switch (tail) {
        .list => |t| {
            try self.w("__al{d}.append(__zy_coll_alloc(), ", .{t.n});
            try emitElem(self, t.element, t.dyn, scope);
            try self.ws(") catch @panic(\"MemoryError\"); ");
        },
        .set => |t| {
            try self.w("__sc{d}.add(", .{t.n});
            try emitElem(self, t.element, t.dyn, scope);
            try self.ws("); ");
        },
        .dict => |t| {
            try self.w("__dc{d}.put(", .{t.n});
            try emitElem(self, t.key, t.dyn_k, scope);
            try self.ws(", ");
            try emitElem(self, t.value, t.dyn_v, scope);
            try self.ws("); ");
        },
        .reduce => |t| switch (t.op) {
            .sum => switch (t.sum_mode) {
                .int_boxed => {
                    // En un i128 mientras quepa (sin reservar memoria en cada
                    // vuelta); el resto, en el entero grande.
                    try self.w("{{ const __x{d}: ZyInt = ", .{t.n});
                    try emitElem(self, t.element, false, scope);
                    try self.w("; if (__x{d}.isBig()) {{ __rv{d} = ZyInt.add(__rv{d}, __x{d}); }} else {{ const __o{d} = @addWithOverflow(__ra{d}, @as(i128, __x{d}.small())); if (__o{d}[1] != 0) {{ __rv{d} = ZyInt.add(__rv{d}, ZyInt.fromI128(__ra{d})); __ra{d} = __x{d}.small(); }} else __ra{d} = __o{d}[0]; }} }} ", .{ t.n, t.n, t.n, t.n, t.n, t.n, t.n, t.n, t.n, t.n, t.n, t.n, t.n, t.n, t.n });
                },
                .int_native => {
                    try self.w("__rv{d} += ", .{t.n});
                    try emitElem(self, t.element, false, scope);
                    try self.ws("; ");
                },
                .bool_cnt => {
                    try self.w("__ra{d} += @intFromBool(", .{t.n});
                    try emitElem(self, t.element, false, scope);
                    try self.ws("); ");
                },
                .float_f64, .float_f32 => {
                    // La suma compensada de Neumaier, como `sum()` de CPython.
                    try self.w("{{ const __x{d}: f64 = ", .{t.n});
                    try emitElem(self, t.element, false, scope);
                    try self.w("; const __t{d} = __rv{d} + __x{d}; if (std.math.isFinite(__t{d})) {{ if (@abs(__rv{d}) >= @abs(__x{d})) {{ __rc{d} += (__rv{d} - __t{d}) + __x{d}; }} else {{ __rc{d} += (__x{d} - __t{d}) + __rv{d}; }} }} else {{ __rc{d} = 0.0; }} __rv{d} = __t{d}; }} ", .{ t.n, t.n, t.n, t.n, t.n, t.n, t.n, t.n, t.n, t.n, t.n, t.n, t.n, t.n, t.n, t.n, t.n });
                },
                .dyn_any => {
                    try self.w("__ra{d}.add(", .{t.n});
                    try emitElem(self, t.element, true, scope);
                    try self.ws("); ");
                },
                .list_extend => {
                    try self.w("__rv{d}.extend(", .{t.n});
                    try emitElem(self, t.element, false, scope);
                    try self.ws("); ");
                },
                .none => unreachable,
            },
            // Como el generador de Python: se para en cuanto sabe la respuesta.
            .any => {
                try self.ws("if (");
                try self.emitTruthy(t.element, scope);
                try self.w(") break :__rd{d} true; ", .{t.n});
            },
            .all => {
                try self.ws("if (!(");
                try self.emitTruthy(t.element, scope);
                try self.w(")) break :__rd{d} false; ", .{t.n});
            },
            .min, .max => {
                try self.w("{{ const __x{d} = ", .{t.n});
                try emitElem(self, t.element, t.dyn, scope);
                if (t.has_key) {
                    const exc = @import("exceptions.zig");
                    const kwr: exc.RaiseWrap = if (t.key_raises) try exc.raiseWrap(self) else .{};
                    if (t.key_raises) {
                        try self.w("; const __k{d} = {s}__zy_kcall_try(__rkf{d}, __x{d}){s}", .{ t.n, kwr.prefix, t.n, t.n, kwr.suffix });
                    } else {
                        try self.w("; const __k{d} = __rkf{d}.call(__x{d})", .{ t.n, t.n, t.n });
                    }
                    if (t.op == .max) {
                        try self.w("; if (!__rh{d} or __zy_lt(__rk{d}, __k{d})) {{ __rv{d} = __x{d}; __rk{d} = __k{d}; __rh{d} = true; }} }} ", .{ t.n, t.n, t.n, t.n, t.n, t.n, t.n, t.n });
                    } else {
                        try self.w("; if (!__rh{d} or __zy_lt(__k{d}, __rk{d})) {{ __rv{d} = __x{d}; __rk{d} = __k{d}; __rh{d} = true; }} }} ", .{ t.n, t.n, t.n, t.n, t.n, t.n, t.n, t.n });
                    }
                } else if (t.op == .max) {
                    try self.w("; if (__rv{d} == null or __zy_lt(__rv{d}.?, __x{d})) __rv{d} = __x{d}; }} ", .{ t.n, t.n, t.n, t.n, t.n });
                } else {
                    try self.w("; if (__rv{d} == null or __zy_lt(__x{d}, __rv{d}.?)) __rv{d} = __x{d}; }} ", .{ t.n, t.n, t.n, t.n, t.n });
                }
            },
        },
    }
}

pub const ReduceOp = enum { sum, any, all, min, max };

pub const ReduceOpts = struct {
    start: ?*Node = null,
    default: ?*Node = null,
    key: ?*Node = null,
    key_raises: bool = false,
    result_ty: ?*Type = null,
};

/// ¿`enumerate(xs[, start])` sobre una lista que se puede recorrer con su
/// índice (ver `openEnumerateFor`)?
pub fn enumerateApplies(self: *Codegen, iter: *Node) bool {
    if (iter.kind != .call) return false;
    const c = iter.data.call;
    if (c.callee.kind != .identifier or !std.mem.eql(u8, c.callee.data.identifier.name, "enumerate")) return false;
    if (c.args.len < 1 or c.args.len > 2 or c.kwargs.len != 0 or c.star_args != null) return false;
    const lt = self.typeOf(c.args[0]) orelse return false;
    if (lt.kind != .list or lt.fixed_len != null or lt.elem == null) return false;
    if (self.nodeIsNativeIntList(c.args[0])) return false;
    if (c.args.len == 2 and c.args[1].kind != .int_literal and c.args[1].kind != .identifier) return false;
    const tt = self.typeOf(iter) orelse return false;
    return tt.kind == .list and tt.elem != null and tt.elem.?.kind == .tuple;
}

/// `for x in enumerate(xs)`: la lista con su índice, sin construir la de
/// pares (`__zy_enumerate`: 16 bytes por elemento, 1,6 GB para una criba de
/// 10⁸). Escribe `for (<xs>, 0..) |..| { const <cap>: <par> = .{i, x}; `;
/// quien llama cierra la llave.
pub fn openEnumerateFor(self: *Codegen, iter: *Node, cap: []const u8, scope: *Scope) CodegenError!void {
    const c = iter.data.call;
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    var tn = try elemTypeName(self, self.typeOf(iter).?.elem.?);
    // An element type not resolved here: the list's own.
    if (std.mem.indexOf(u8, tn, "anytype") != null)
        tn = try std.fmt.allocPrint(self.arena, "struct {{ ZyInt, @TypeOf(__ee{d}) }}", .{n});
    try self.ws("for (@constCast(&");
    try self.emitExpr(c.args[0], scope);
    // (With a start, which may be negative or anything: Python's int of
    // the sum; without, the position itself, `fromIndex`.)
    if (c.args.len == 2) {
        try self.w(").slice(), 0..) |__ee{d}, __ek{d}| {{ const {s}: {s} = .{{ ZyInt.fromI64(@as(i64, @intCast(__ek{d})) + ", .{ n, n, cap, tn, n });
        try self.emitAsI64(c.args[1], scope);
    } else try self.w(").slice(), 0..) |__ee{d}, __ek{d}| {{ const {s}: {s} = .{{ ZyInt.fromIndex(__ek{d}", .{ n, n, cap, tn, n });
    try self.w("), __ee{d} }}; _ = &{s}; ", .{ n, cap });
}

/// `sum/any/all/min/max(<comprehension>)` —una expresión generadora como
/// argumento—: un bucle que acumula, sin construir la lista. Con mil
/// millones de elementos la lista no cabe en memoria; y `any`/`all` se paran
/// en el primer elemento que decide, como el generador de Python (si el
/// elemento tiene efectos, se ve la diferencia). Funciona con cualquier tipo
/// de elemento, incluido `ZyAny`. Devuelve false, sin escribir nada, si no aplica.
pub fn emitCompReduce(self: *Codegen, node: *Node, op: ReduceOp, scope: *Scope) CodegenError!bool {
    return emitCompReduceOpts(self, node, op, .{}, scope);
}

pub fn emitCompReduceOpts(self: *Codegen, node: *Node, op: ReduceOp, opts: ReduceOpts, scope: *Scope) CodegenError!bool {
    if (node.kind != .list_comp) return false;
    const comp = node.data.list_comp;
    const ty = self.typeOf(node) orelse return false;
    if (ty.kind != .list or ty.elem == null) return false;
    const dyn = isDynamicElem(ty);
    const ek = ty.elem.?.kind;
    var sum_mode: SumMode = .none;
    if (op == .sum) {
        if (opts.start) |st| {
            const st_ty = opts.result_ty orelse self.typeOf(st);
            if (dyn or (st_ty != null and st_ty.?.kind == .dynamic)) {
                sum_mode = .dyn_any;
            } else if (st_ty != null and st_ty.?.kind == .int and st_ty.?.int.boxed and ek == .int and ty.elem.?.int.boxed) {
                sum_mode = .int_boxed;
            } else if (st_ty != null and st_ty.?.kind == .float and ek == .float) {
                sum_mode = if (st_ty.?.float.bits == 32) .float_f32 else .float_f64;
            } else if (st_ty != null and st_ty.?.kind == .list and st_ty.?.fixed_len == null and ek == .list) {
                sum_mode = .list_extend;
            } else {
                // Custom objects with __add__, Counter, etc.: fall back to streaming runtime if needed
                return false;
            }
        } else if (dyn) {
            sum_mode = .dyn_any;
        } else if (ek == .int) {
            sum_mode = if (ty.elem.?.int.boxed) .int_boxed else .int_native;
        } else if (ek == .float) {
            sum_mode = if (ty.elem.?.float.bits == 32) .float_f32 else .float_f64;
        } else if (ek == .bool) {
            sum_mode = .bool_cnt;
        } else {
            return false;
        }
    }
    const et = try elemTypeName(self, ty.elem.?);
    const saved_alias = try self.snapshotAliases();
    defer self.restoreAliases(saved_alias);
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    // `min`/`max` de nada (sin default): ValueError, capturable si un `try` lo espera.
    const need_empty_err = (op == .min or op == .max) and opts.default == null;
    const wrap = if (need_empty_err) try @import("exceptions.zig").wrapFor(self, "ValueError") else null;
    if (wrap) |wr| try self.ws(wr.prefix);
    switch (op) {
        .sum => switch (sum_mode) {
            .int_boxed => {
                try self.w("__rd{d}: {{ var __rv{d}: ZyInt = ", .{ n, n });
                if (opts.start) |st| try self.emitCoerced(st, opts.result_ty, scope) else try self.ws("ZyInt.fromI64(0)");
                try self.w("; var __ra{d}: i128 = 0; ", .{n});
            },
            .int_native => {
                try self.w("__rd{d}: {{ var __rv{d}: {s} = 0; ", .{ n, n, et });
            },
            .bool_cnt => {
                try self.w("__rd{d}: {{ var __ra{d}: i64 = 0; ", .{ n, n });
            },
            .float_f64, .float_f32 => {
                try self.w("__rd{d}: {{ var __rv{d}: f64 = ", .{ n, n });
                if (opts.start) |st| try self.emitAsF64(st, scope) else try self.ws("0.0");
                try self.w("; var __rc{d}: f64 = 0.0; ", .{n});
            },
            .dyn_any => {
                try self.w("__rd{d}: {{ var __ra{d} = __ZyAnySum.init(", .{ n, n });
                if (opts.start) |st| {
                    try self.ws("ZyAny.from(");
                    try self.emitExpr(st, scope);
                    try self.ws(")");
                } else {
                    try self.ws("ZyAny.from(ZyInt.fromI64(0))");
                }
                try self.ws("); ");
            },
            .list_extend => {
                try self.w("__rd{d}: {{ var __rv{d} = (", .{ n, n });
                try self.emitCoerced(opts.start.?, opts.result_ty, scope);
                try self.ws(").copy(); ");
            },
            .none => unreachable,
        },
        .any, .all => try self.w("__rd{d}: {{ ", .{n}),
        .min, .max => {
            try self.w("__rd{d}: {{ ", .{n});
            if (opts.default) |d| {
                try self.w("const __rdef{d} = ", .{n});
                try self.emitCoerced(d, opts.result_ty, scope);
                try self.ws("; ");
            }
            if (opts.key) |kf| {
                try self.w("const __rkf{d} = ", .{n});
                try @import("call/iterable_builtins.zig").emitCallableArg(self, kf, scope);
                try self.w("; var __rh{d}: bool = false; var __rv{d}: {s} = undefined; var __rk{d}: {s} = undefined; ", .{
                    n,
                    n,
                    et,
                    n,
                    if (opts.key_raises)
                        try std.fmt.allocPrint(self.arena, "__zy_key_ret(@TypeOf(__rkf{d}), {s})", .{ n, et })
                    else
                        try std.fmt.allocPrint(self.arena, "@TypeOf(__rkf{d}.call(@as({s}, undefined)))", .{ n, et }),
                });
            } else {
                try self.w("var __rv{d}: ?{s} = null; ", .{ n, et });
            }
        },
    }
    var cscope = Scope.initChild(self.arena, scope);
    try emitCompTailLoops(self, comp.clauses, CompTail{ .reduce = .{
        .element = comp.element,
        .op = op,
        .sum_mode = sum_mode,
        .dyn = dyn,
        .has_key = opts.key != null,
        .key_raises = opts.key_raises,
        .n = n,
    } }, &cscope, 0);
    switch (op) {
        .sum => switch (sum_mode) {
            .int_boxed => try self.w("break :__rd{d} if (__ra{d} == 0) __rv{d} else ZyInt.add(__rv{d}, ZyInt.fromI128(__ra{d})); }}", .{ n, n, n, n, n }),
            .int_native => try self.w("break :__rd{d} __rv{d}; }}", .{ n, n }),
            .bool_cnt => try self.w("break :__rd{d} ZyInt.fromI64(__ra{d}); }}", .{ n, n }),
            .float_f64 => try self.w("break :__rd{d} __rv{d} + __rc{d}; }}", .{ n, n, n }),
            .float_f32 => try self.w("break :__rd{d} @as(f32, @floatCast(__rv{d} + __rc{d})); }}", .{ n, n, n }),
            .dyn_any => try self.w("break :__rd{d} __ra{d}.finish(); }}", .{ n, n }),
            .list_extend => try self.w("break :__rd{d} __rv{d}; }}", .{ n, n }),
            .none => unreachable,
        },
        .any => try self.w("break :__rd{d} false; }}", .{n}),
        .all => try self.w("break :__rd{d} true; }}", .{n}),
        .min, .max => {
            if (opts.default != null) {
                if (opts.key != null) {
                    try self.w("break :__rd{d} if (__rh{d}) __zy_conv_as(@TypeOf(__rdef{d}), __rv{d}) else __rdef{d}; }}", .{ n, n, n, n, n });
                } else {
                    try self.w("break :__rd{d} if (__rv{d}) |__v{d}| __zy_conv_as(@TypeOf(__rdef{d}), __v{d}) else __rdef{d}; }}", .{ n, n, n, n, n, n });
                }
            } else {
                const msg = if (op == .min) "min() iterable argument is empty" else "max() iterable argument is empty";
                if (opts.key != null) {
                    if (wrap) |wr| {
                        try self.w("break :__rd{d} if (__rh{d}) __rv{d} else __zy_raise(__ZY_VALUE_ERROR, \"{s}\"); }}", .{ n, n, n, msg });
                        try self.ws(wr.suffix);
                    } else try self.w("break :__rd{d} if (__rh{d}) __rv{d} else @panic(\"ValueError: {s}\"); }}", .{ n, n, n, msg });
                } else if (wrap) |wr| {
                    try self.w("break :__rd{d} if (__rv{d}) |__v{d}| __v{d} else __zy_raise(__ZY_VALUE_ERROR, \"{s}\"); }}", .{ n, n, n, n, msg });
                    try self.ws(wr.suffix);
                } else try self.w("break :__rd{d} __rv{d} orelse @panic(\"ValueError: {s}\"); }}", .{ n, n, msg });
            }
        },
    }
    return true;
}

/// Los bucles de las cláusulas con un final cualquiera (`CompTail`).
fn emitCompTailLoops(self: *Codegen, clauses: []ast.CompClause, tail: CompTail, scope: *Scope, idx: usize) CodegenError!void {
    if (idx >= clauses.len) return emitCompTail(self, tail, scope);
    const cl = clauses[idx];
    if (idx == clauses.len - 1) {
        if (try emitCompRangeSplit(self, cl, tail, clauses.len == 1, scope)) return;
    }
    const range_loop = try openCompLoop(self, cl, scope);
    try bindCompVar(self, cl, scope);
    if (cl.cond) |cnd| {
        try self.ws("if (");
        try self.emitTruthy(cnd, scope);
        try self.ws(") { ");
    }
    try emitCompTailLoops(self, clauses, tail, scope, idx + 1);
    if (cl.cond != null) try self.ws("} ");
    try self.ws("} ");
    if (range_loop) try self.ws("} ");
}

/// The last clause of a comprehension over `range(...)`: when the counter
/// never needs to be a boxed ZyInt and its arithmetic fits an i64 (the same
/// conditions as a `for` loop, see stmt.emitRangeFor), emit a native-counter
/// loop guarded by the bounds fitting 2^31, with the exact ZyInt-counter loop
/// as the other branch. Returns false when it does not apply.
fn emitCompRangeSplit(self: *Codegen, cl: ast.CompClause, tail: CompTail, only_clause: bool, scope: *Scope) CodegenError!bool {
    const it = cl.iter;
    if (it.kind != .call or it.data.call.callee.kind != .identifier or
        !std.mem.eql(u8, it.data.call.callee.data.identifier.name, "range")) return false;
    const ra = it.data.call.args;
    if (ra.len < 1 or ra.len > 3 or it.data.call.kwargs.len != 0 or it.data.call.star_args != null) return false;

    // Would the counter have to be a boxed int?
    var native_scope = Scope.initChild(self.arena, scope);
    try native_scope.put(cl.var_name, try self.store.mkNativeInt(64, true));
    const parts: [3]?*Node = .{
        switch (tail) {
            .list => |t| t.element,
            .set => |t| t.element,
            .dict => |t| t.key,
            .reduce => |t| t.element,
        },
        switch (tail) {
            .dict => |t| t.value,
            else => null,
        },
        cl.cond,
    };
    for (parts) |p| if (p) |e| {
        if (self.loopVarEscapesExpr(e, cl.var_name, true)) return false;
    };
    // `sum` de enteros de una expresión nativa: el contador más ancho con el
    // que todo aún cabe en 63 bits (`x * x`: 31, y `range(10**9)` entra).
    // Con el contador bajo 2^b y cada elemento bajo 2^63, la suma de a lo
    // sumo 2^(b+1) elementos cabe en un i128: se acumula sin comprobar nada
    // y LLVM puede cerrar el bucle en una fórmula.
    const sum_native = switch (tail) {
        .reduce => |t| t.op == .sum and t.sum_mode == .int_boxed and expr.isNativeIntExpr(t.element, &native_scope),
        else => false,
    };
    const saved_bits = Codegen.iv_bits;
    defer Codegen.iv_bits = saved_bits;
    var nb = Codegen.native_iv_bits;
    if (sum_native) {
        var b: u32 = 62;
        while (b > nb) : (b -= 1) {
            Codegen.iv_bits = b;
            if (partsBitsOk(self, &parts, &native_scope, cl.var_name)) break;
        }
        nb = b;
    }
    Codegen.iv_bits = nb;
    if (!partsBitsOk(self, &parts, &native_scope, cl.var_name)) return false;

    const n = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("{{ const __ql{d}: ZyInt = ", .{n});
    if (ra.len >= 2) try self.emitAsZyInt(ra[0], scope) else try self.ws("ZyInt.fromI64(0)");
    try self.w("; const __qh{d}: ZyInt = ", .{n});
    try self.emitAsZyInt(if (ra.len >= 2) ra[1] else ra[0], scope);
    try self.w("; const __qs{d}: ZyInt = ", .{n});
    if (ra.len == 3) try self.emitAsZyInt(ra[2], scope) else try self.ws("ZyInt.fromI64(1)");
    try self.ws("; ");
    try emitRangeStepCheck(self, n);
    // El mismo límite que da por hecho el análisis de bits del cuerpo.
    try self.w("if (__ql{d}.fitsBits({d}) and __qh{d}.fitsBits({d}) and __qs{d}.fitsBits({d})) {{ ", .{ n, nb, n, nb, n, nb });
    try self.w("var __qc{d}: i64 = __ql{d}.small(); const __qe{d}: i64 = __qh{d}.small(); const __qt{d}: i64 = __qs{d}.small(); ", .{ n, n, n, n, n, n });
    // A single range clause without a condition produces a known number of
    // elements: take the whole block once and fill it, so the loop writes
    // straight into the buffer instead of going through `append` (which
    // reloads the list's pointer/length every iteration).
    var buffered: ?u32 = null;
    if (cl.cond == null and only_clause) {
        switch (tail) {
            .list => |t| {
                try self.w("const __cnt{d}: usize = @intCast(@max(0, @divTrunc(__qe{d} - __qc{d} + __qt{d} - (if (__qt{d} > 0) @as(i64, 1) else @as(i64, -1)), __qt{d}))); ", .{ n, n, n, n, n, n });
                try self.w("const __buf{d} = __al{d}.addManyAsSlice(__zy_coll_alloc(), __cnt{d}) catch @panic(\"MemoryError\"); var __ix{d}: usize = 0; ", .{ n, t.n, n, n });
                buffered = n;
            },
            else => {},
        }
    }
    const vname = try compCaptureName(self, cl.var_name, scope);
    if (sum_native) {
        // Un bucle por signo del paso y el contador en i128: con la
        // condición de un solo lado y el elemento calculado en 128 bits (no
        // extendido desde 64), LLVM reconoce el polinomio y cierra la suma
        // en una fórmula (`sum(x * x for x in range(10**9))`: 0,48 s → 0).
        const sides = [_][3][]const u8{ .{ "if (", "> 0", "<" }, .{ "} else if (", "< 0", ">" } };
        for (sides) |sd| {
            try self.w("{s}__qt{d} {s}) {{ while (__qc{d} {s} __qe{d}) : (__qc{d} += __qt{d}) {{ const {s}: i128 = __qc{d}; _ = &{s}; ", .{ sd[0], n, sd[1], n, sd[2], n, n, n, vname, n, vname });
            if (cl.cond) |cnd| {
                try self.ws("if (");
                try self.emitTruthy(cnd, &native_scope);
                try self.ws(") ");
            }
            try self.w("__ra{d} += @as(i128, ", .{tail.reduce.n});
            // (The element in i128 as it is, not narrowed to i64 through a
            // check: that check keeps LLVM from closing the sum.)
            const el = tail.reduce.element;
            if (el.kind == .binary_op and self.nodeIsBoxedInt(el) and @import("expr.zig").wideIntExpr(self, el, &native_scope))
                try self.emitAsI128(el, &native_scope)
            else
                try self.emitAsI64(el, &native_scope);
            try self.ws("); } ");
        }
    } else {
        try self.w("while ((__qt{d} > 0 and __qc{d} < __qe{d}) or (__qt{d} < 0 and __qc{d} > __qe{d})) : (__qc{d} += __qt{d}) {{ const {s} = __qc{d}; _ = &{s}; ", .{ n, n, n, n, n, n, n, n, vname, n, vname });
        if (buffered) |bn| {
            try self.w("__buf{d}[__ix{d}] = ", .{ bn, bn });
            switch (tail) {
                .list => |t| try emitElem(self, t.element, t.dyn, &native_scope),
                else => unreachable,
            }
            try self.w("; __ix{d} += 1; ", .{bn});
        } else {
            try emitCompClauseTail(self, cl, tail, &native_scope);
        }
    }
    Codegen.iv_bits = saved_bits;
    try self.ws("} } else { @branchHint(.cold); ");
    var boxed_scope = Scope.initChild(self.arena, scope);
    try bindCompVar(self, cl, &boxed_scope);
    try self.w("var __qb{d}: ZyInt = __ql{d}; const __qp{d} = ZyInt.cmp(__qs{d}, ZyInt.fromI64(0)) == .gt; ", .{ n, n, n, n });
    try self.w("while (if (__qp{d}) ZyInt.cmp(__qb{d}, __qh{d}) == .lt else ZyInt.cmp(__qb{d}, __qh{d}) == .gt) : (__qb{d} = ZyInt.add(__qb{d}, __qs{d})) {{ const {s}: ZyInt = __qb{d}; _ = &{s}; ", .{ n, n, n, n, n, n, n, n, vname, n, vname });
    try emitCompClauseTail(self, cl, tail, &boxed_scope);
    try self.ws("} } } ");
    return true;
}

/// `range(a, b, 0)`: ValueError, capturable si un `try` lo espera.
fn emitRangeStepCheck(self: *Codegen, n: u32) CodegenError!void {
    if (try @import("exceptions.zig").wrapFor(self, "ValueError")) |wr| {
        try self.w("{s}__zy_range_step(__qs{d}){s}; ", .{ wr.prefix, n, wr.suffix });
    } else try self.w("if (ZyInt.cmp(__qs{d}, ZyInt.fromI64(0)) == .eq) @panic(\"ValueError: range() arg 3 must not be zero\"); ", .{n});
}

fn partsBitsOk(self: *Codegen, parts: []const ?*Node, scope: *Scope, iv: []const u8) bool {
    for (parts) |p| if (p) |e| if (!self.nativeIvExprBitsOk(e, scope, iv)) return false;
    return true;
}

fn emitCompClauseTail(self: *Codegen, cl: ast.CompClause, tail: CompTail, scope: *Scope) CodegenError!void {
    if (cl.cond) |cnd| {
        // `if x` con `x` un número, un texto o una lista: su verdad de Python.
        try self.ws("if (");
        try self.emitTruthy(cnd, scope);
        try self.ws(") { ");
    }
    try emitCompTail(self, tail, scope);
    if (cl.cond != null) try self.ws("} ");
}

/// A comprehension clause `for v in range(...)` iterates a counter instead of
/// materializing the range as a list. Opens `{ ...bounds...; while (...) {`
/// and binds `v`; the caller closes both braces. Returns false (writing
/// nothing) for any other iterable.
/// Opens the loop of one clause of a comprehension; true when it opened a
/// block around it too (the caller closes one more brace). A generator or an
/// object with `__iter__`/`__next__` gives each item when the loop gets to
/// it: the element of one item runs before the next item is made, as in
/// Python (a group of `itertools.groupby` read in the element, a generator
/// that prints).
fn openCompLoop(self: *Codegen, cl: ast.CompClause, scope: *Scope) CodegenError!bool {
    if (try openCompRange(self, cl, scope)) return true;
    if (try openCompPull(self, cl, scope)) return true;
    if (enumerateApplies(self, cl.iter)) {
        try openEnumerateFor(self, cl.iter, try compCaptureName(self, cl.var_name, scope), scope);
        return false;
    }
    try self.ws(if (compIterIsTuple(self, cl.iter)) "inline for (" else "for (");
    try emitCompIterable(self, cl.iter, scope);
    // `_ = &v` keeps Zig quiet when the element ignores the loop variable
    // (`[0.0 for j in range(n)]`).
    const cap = try compCaptureName(self, cl.var_name, scope);
    try self.w(") |{s}| {{ _ = &{s}; ", .{ cap, cap });
    return false;
}

/// `{ var g = <generator>; while (step(&g)) |v| {` / the same through an
/// object's `__iter__` and `__next__` (`iterable_builtins.iterObjParts`).
fn openCompPull(self: *Codegen, cl: ast.CompClause, scope: *Scope) CodegenError!bool {
    const t = self.typeOf(cl.iter) orelse return false;
    if (t.kind == .generator) {
        const k = self.tmp_counter;
        self.tmp_counter += 1;
        try self.w("{{ var __gp{d} = ", .{k});
        try self.emitExpr(cl.iter, scope);
        const cap = try compCaptureName(self, cl.var_name, scope);
        const exc = @import("exceptions.zig");
        if (exc.genRaises(self, t) and (self.cur_can_raise or self.cur_try_label != null)) {
            const rw = try exc.raiseWrap(self);
            try self.w("; while ({s}__gp{d}.next(){s}) |{s}| {{ _ = &{s}; ", .{ rw.prefix, k, rw.suffix, cap, cap });
        } else {
            try self.w("; while (__zy_gstep(&__gp{d})) |{s}| {{ _ = &{s}; ", .{ k, cap, cap });
        }
        return true;
    }
    // A value of any type: one step at a time too, as a `for` takes it
    // (`__zy_any_iter`: an iterator object of the program by its
    // `__next__`; it may never end).
    if (t.kind == .dynamic) {
        const k = self.tmp_counter;
        self.tmp_counter += 1;
        try self.w("{{ var __ai{d} = __zy_any_iter(", .{k});
        try self.emitExpr(cl.iter, scope);
        const exc = @import("exceptions.zig");
        const rw: exc.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null) try exc.raiseWrap(self) else .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
        const cap = try compCaptureName(self, cl.var_name, scope);
        try self.w("); while ({s}__ai{d}.next(){s}) |{s}| {{ _ = &{s}; ", .{ rw.prefix, k, rw.suffix, cap, cap });
        return true;
    }
    const ib = @import("call/iterable_builtins.zig");
    const parts = (try ib.iterObjParts(self, cl.iter)) orelse return false;
    const k = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("{{ const __oi{d} = {s}___iter__(", .{ k, parts.obj_class });
    try self.emitExpr(cl.iter, scope);
    try self.ws(")");
    if (parts.iter_raises) try self.w(" catch {{ {s} }}", .{parts.fail});
    const cap = try compCaptureName(self, cl.var_name, scope);
    if (parts.raises) {
        try self.w("; while (true) {{ const __os{d} = {s}___next__(__oi{d}) catch {{ if (__zy_exc_isa(__zy_exc.type_id, __ZY_STOP_ITERATION)) break; {s} }}; ", .{ k, parts.iter_class, k, parts.fail });
        try self.w("const {s} = __os{d} orelse break; _ = &{s}; ", .{ cap, k, cap });
    } else {
        try self.w("; while ({s}___next__(__oi{d})) |{s}| {{ _ = &{s}; ", .{ parts.iter_class, k, cap, cap });
    }
    return true;
}

fn openCompRange(self: *Codegen, cl: ast.CompClause, scope: *Scope) CodegenError!bool {
    const it = cl.iter;
    if (it.kind != .call or it.data.call.callee.kind != .identifier or
        !std.mem.eql(u8, it.data.call.callee.data.identifier.name, "range")) return false;
    const ra = it.data.call.args;
    if (ra.len < 1 or ra.len > 3 or it.data.call.kwargs.len != 0 or it.data.call.star_args != null) return false;
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("{{ const __ql{d}: ZyInt = ", .{n});
    if (ra.len >= 2) try self.emitAsZyInt(ra[0], scope) else try self.ws("ZyInt.fromI64(0)");
    try self.w("; const __qh{d}: ZyInt = ", .{n});
    try self.emitAsZyInt(if (ra.len >= 2) ra[1] else ra[0], scope);
    try self.w("; const __qs{d}: ZyInt = ", .{n});
    if (ra.len == 3) try self.emitAsZyInt(ra[2], scope) else try self.ws("ZyInt.fromI64(1)");
    try self.ws("; ");
    try emitRangeStepCheck(self, n);
    try self.w("const __qp{d} = ZyInt.cmp(__qs{d}, ZyInt.fromI64(0)) == .gt; var __qc{d}: ZyInt = __ql{d}; ", .{ n, n, n, n });
    try self.w("while (if (__qp{d}) ZyInt.cmp(__qc{d}, __qh{d}) == .lt else ZyInt.cmp(__qc{d}, __qh{d}) == .gt) : (__qc{d} = ZyInt.add(__qc{d}, __qs{d})) {{ ", .{ n, n, n, n, n, n, n, n });
    const vname = try compCaptureName(self, cl.var_name, scope);
    try self.w("const {s}: ZyInt = __qc{d}; _ = &{s}; ", .{ vname, n, vname });
    return true;
}

/// Register a comprehension loop variable's type in scope so nested
/// expressions can resolve it.
/// Nombre con el que se emite la variable de una comprehension. En Python 3 no
/// se filtra fuera, así que si el nombre ya existe en el ámbito se usa otro y se
/// deja un alias mientras dure el cuerpo: Zig prohíbe el sombreado.
pub fn compCaptureName(self: *Codegen, name: []const u8, scope: *Scope) ![]const u8 {
    if (!scope.has(name)) return self.sanitizeIdent(name);
    const fresh = try self.freshName(name);
    try self.name_alias.put(name, fresh);
    return fresh;
}

pub fn bindCompVar(self: *Codegen, cl: ast.CompClause, scope: *Scope) CodegenError!void {
    // (A name: its variable's type where the comprehension is, which holds
    // every binding of it: a list of objects of a hierarchy.)
    const it_ty = (if (cl.iter.kind == .identifier) scope.lookup(cl.iter.data.identifier.name) else null) orelse self.typeOf(cl.iter);
    const elem_ty: *Type = blk: {
        if (it_ty) |t| {
            if ((t.kind == .list or t.kind == .set or t.kind == .range or t.kind == .generator) and t.elem != null) break :blk t.elem.?;
            if (t.kind == .dictview) break :blk t.ret.?;
            if (t.kind == .string) break :blk try self.store.mkString();
        }
        break :blk try self.store.mkUnknown();
    };
    try scope.put(cl.var_name, elem_ty);
}


