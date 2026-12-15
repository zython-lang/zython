// Expression type inference for the type checker: `infer`/`inferInner` (the
// per-node inference switch), `inferBinary` and `inferCall`, the builtin
// return-type table, and the numeric/assignment unifiers. Extracted from
// typechecker/mod.zig as part of the Fase 0 (0.5) reorganization. These are
// free functions over `*TypeChecker`; the struct in mod.zig keeps thin
// delegating methods so existing `self.infer(...)` call sites (here and in the
// sibling files) keep working. The primitives `classMethod`/`lookupHint`/
// `fail`/`tid` and the `classes`/`funcs`/`store` fields stay on the struct.
const std = @import("std");
const static_none = @import("../static_none.zig");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const stdlib = @import("../stdlib/mod.zig");
const arrmod = @import("../stdlib/arrays.zig");

const Node = ast.Node;
const Type = types.Type;
const tc = @import("mod.zig");
const TypeChecker = tc.TypeChecker;
const TypeError = tc.TypeError;
const Scope = tc.Scope;
const VarInfo = tc.VarInfo;
const isBuiltin = tc.isBuiltin;

/// The numeric/bitwise dunder name for a binary operator, or null.
fn numericDunderName(op: ast.BinOp) ?[]const u8 {
    return switch (op) {
        .add => "__add__",
        .sub => "__sub__",
        .mul => "__mul__",
        .div => "__truediv__",
        .floordiv => "__floordiv__",
        .mod => "__mod__",
        .pow => "__pow__",
        .bit_and => "__and__",
        .bit_or => "__or__",
        .bit_xor => "__xor__",
        .bit_lshift => "__lshift__",
        .bit_rshift => "__rshift__",
        .matmul => "__matmul__",
        else => null,
    };
}

/// The reflected dunder name (e.g. `__radd__`) for a binary operator, or null.
fn reflectedDunderName(op: ast.BinOp) ?[]const u8 {
    return switch (op) {
        .add => "__radd__",
        .sub => "__rsub__",
        .mul => "__rmul__",
        .div => "__rtruediv__",
        .floordiv => "__rfloordiv__",
        .mod => "__rmod__",
        .pow => "__rpow__",
        .bit_and => "__rand__",
        .bit_or => "__ror__",
        .bit_xor => "__rxor__",
        .bit_lshift => "__rlshift__",
        .bit_rshift => "__rrshift__",
        .matmul => "__rmatmul__",
        else => null,
    };
}

/// Compile-time integer of a node (literal or `-literal`), else null.
pub fn constIntOf(node: *Node) ?i128 {
    if (node.kind == .int_literal) return node.data.int_literal.value;
    if (node.kind == .unary_op and node.data.unary_op.op == .neg and
        node.data.unary_op.operand.kind == .int_literal)
    {
        return -node.data.unary_op.operand.data.int_literal.value;
    }
    return null;
}

pub fn infer(self: *TypeChecker, node: *Node, scope: *Scope) TypeError!*Type {
    const t = try inferInner(self, node, scope);
    node.type_id = self.tid(t);
    return t;
}

fn inferInner(self: *TypeChecker, node: *Node, scope: *Scope) TypeError!*Type {
    switch (node.kind) {
        .int_literal => {
            const info = types.intTypeForValue(node.data.int_literal.value);
            return self.store.mkInt(info.bits, info.signed);
        },
        .float_literal => return self.store.mkFloat(64),
        .string_literal => return if (node.data.string_literal.is_bytes) self.store.mkBytes() else self.store.mkString(),
        .bool_literal => return self.store.mkBool(),
        .none_literal => return self.store.mkNone(),
        .ellipsis_literal => return self.store.mkEllipsis(),
        .identifier => {
            const name = node.data.identifier.name;
            if (scope.lookup(name)) |vi| return vi.ty;
            if (self.lookupHint(name)) |h| return h;
            // A module-level variable, readable from any function (Python
            // only requires `global` to *assign* one).
            if (self.module_scope) |ms| {
                if (ms.lookup(name)) |vi| return vi.ty;
            }
            // Singleton builtins.
            if (std.mem.eql(u8, name, "NotImplemented")) return self.store.mkNotImplemented();
            if (std.mem.eql(u8, name, "Ellipsis")) return self.store.mkEllipsis();
            // A bare class name is a reference to the class itself, used to
            // dispatch @staticmethod / @classmethod calls like `Class.m(...)`.
            if (self.classes.contains(name)) return self.store.mkClassRef(name);
            // Could be a function reference.
            if (self.funcs.contains(name)) return self.store.mkUnknown();
            // Una constante de math usada como valor.
            if (try arrmod.symValueType(self.store, name)) |t| return t;
            // Un atributo o constante de un módulo integrado (`sys.argv`,
            // `sys.platform`) usado como valor.
            if (stdlib.findSymbol(name)) |mem| {
                if (mem.value != null or mem.attr) return stdlib.retType(self.store, mem.ret, mem.obj_type, &.{});
            }
            // Known builtins resolve opaquely.
            if (isBuiltin(name)) return self.store.mkUnknown();
            // Bound nowhere: a NameError when it runs (the monomorphizer
            // writes it so).
            return self.store.mkDynamic();
        },
        .binary_op => return inferBinary(self, node, scope),
        .unary_op => {
            const u = node.data.unary_op;
            const ot = try infer(self, u.operand, scope);
            if (try arrmod.unaryType(self.store, u.op, ot)) |t| return t;
            // Unary operator overloading on instances: __neg__ / __invert__.
            if (ot.kind == .instance) {
                const ud: ?[]const u8 = switch (u.op) {
                    .neg => "__neg__",
                    .bit_not => "__invert__",
                    .pos => "__pos__",
                    else => null,
                };
                if (ud) |dname| {
                    if (self.classMethod(ot.class_name, dname) != null) return self.store.mkUnknown();
                }
            }
            switch (u.op) {
                .neg, .pos => {
                    // `+True` / `-True` are ints.
                    if (ot.kind == .bool) return self.store.mkInt(64, true);
                    const opt_num = ot.kind == .optional and ot.elem != null and ot.elem.?.isNumeric();
                    if (ot.isNumeric() or ot.kind == .unknown or ot.kind == .dynamic or opt_num) return ot;
                    // Anything else: Python's TypeError when it runs (mono).
                    return self.store.mkUnknown();
                },
                .not => {
                    // Python `not x` applies truthiness to any object, so the
                    // operand may be any testable type (number, container,
                    // optional, None, or a class instance defining
                    // `__bool__`/`__len__`), not just a bool.
                    switch (ot.kind) {
                        .bool, .unknown, .dynamic, .int, .float, .instance, .optional, .none, .string, .list, .dict, .set, .tuple, .bytes, .bytearray, .range, .dictview => {},
                        else => return self.fail("'not' requires a bool operand", node.line, node.col, TypeError.InvalidOperation),
                    }
                    return self.store.mkBool();
                },
                .bit_not => return ot,
            }
        },
        .list => {
            const elems = node.data.list.elements;
            if (elems.len == 0) {
                return self.store.mkList(try self.store.mkUnknown());
            }
            var elem_ty = try infer(self, elems[0], scope);
            for (elems[1..]) |e| {
                const et = try infer(self, e, scope);
                // Heterogeneous elements no longer error: they unify to the
                // dynamic value type (Python `Any`), backed at runtime by the
                // ZyAny tagged union, preserving dynamic-typing semantics.
                elem_ty = try unifyElem(self, elem_ty, et);
            }
            return self.store.mkList(elem_ty);
        },
        .index => {
            const idx = node.data.index;
            const tt = try infer(self, idx.target, scope);
            const it = try infer(self, idx.index, scope);
            if (arrmod.ndOf(tt) != null) {
                if (try arrmod.indexType(self.store, tt, it)) |t| return t;
                return self.store.mkUnknown();
            }
            // `xs[s]` con un objeto `slice`.
            if (it.kind == .slice and (tt.kind == .list or tt.kind == .string or tt.kind == .bytes)) return tt;
            if (tt.kind == .list) return tt.elem orelse try self.store.mkUnknown();
            if (tt.kind == .string) return self.store.mkString();
            if (tt.kind == .dict) return tt.elem orelse try self.store.mkUnknown();
            if (tt.kind == .unknown) return self.store.mkUnknown();
            // Indexing a dynamic value yields another dynamic value.
            if (tt.kind == .dynamic) return self.store.mkDynamic();
            // Tuple indexing: a constant index yields that element's type;
            // a non-constant index is the common (first) element type.
            if (tt.kind == .tuple) {
                if (tt.tuple_elems.len == 0) return self.store.mkUnknown();
                if (constIntOf(idx.index)) |v| {
                    const n: i128 = @intCast(tt.tuple_elems.len);
                    const real = if (v < 0) v + n else v;
                    if (real >= 0 and real < n) return tt.tuple_elems[@intCast(real)];
                }
                for (tt.tuple_elems[1..]) |e| if (!e.eql(tt.tuple_elems[0])) return self.store.mkDynamic();
                return tt.tuple_elems[0];
            }
            // bytes/bytearray index a single byte -> int.
            if (tt.kind == .bytes or tt.kind == .bytearray) return self.store.mkInt(64, true);
            // range index -> int.
            if (tt.kind == .range) return self.store.mkInt(64, true);
            // Instance with a __getitem__ overload: element type resolved
            // during monomorphization.
            if (tt.kind == .instance and self.classMethod(tt.class_name, "__getitem__") != null) {
                return self.store.mkUnknown();
            }
            // `time.struct_time`: sus nueve campos enteros.
            if (tt.kind == .instance and std.mem.eql(u8, tt.class_name, "__ZyStructTime")) return self.store.mkInt(64, true);
            // Un namedtuple se indexa como una tupla (el monomorfizador lo
            // convierte en el campo).
            if (tt.kind == .instance) {
                if (self.classes.get(tt.class_name)) |cn| {
                    if (cn.data.class_def.is_namedtuple) return self.store.mkUnknown();
                }
            }
            // `self[k]` in a mixin whose `__getitem__` a subclass defines:
            // the monomorphizer resolves it with the real class.
            if (tt.kind == .instance and node.data.index.target.kind == .identifier and
                std.mem.eql(u8, node.data.index.target.data.identifier.name, "self")) return self.store.mkUnknown();
            // Anything else: the monomorphizer, which sees each
            // specialization's types (this one may be a branch they rule
            // out), decides.
            return self.store.mkUnknown();
        },
        .slice => {
            const s = node.data.slice;
            const tt = try infer(self, s.target, scope);
            if (s.lower) |l| _ = try infer(self, l, scope);
            if (s.upper) |u| _ = try infer(self, u, scope);
            if (s.step) |st| _ = try infer(self, st, scope);
            // Una tupla fija con límites constantes: otra tupla fija.
            if (tt.kind == .tuple) {
                if (try @import("../tupleslice.zig").indices(self.arena, tt.tuple_elems.len, s)) |ix| {
                    const tys = try self.arena.alloc(*Type, ix.len);
                    for (ix, 0..) |k, i| tys[i] = tt.tuple_elems[k];
                    return self.store.mkTuple(tys);
                }
            }
            return tt; // slicing a list/string yields the same container type
        },
        .tuple => {
            const elems = node.data.tuple.elements;
            var tys = try self.arena.alloc(*Type, elems.len);
            for (elems, 0..) |e, i| tys[i] = try infer(self, e, scope);
            return self.store.mkTuple(tys);
        },
        .dict => {
            const entries = node.data.dict.entries;
            if (entries.len == 0) return self.store.mkDict(try self.store.mkUnknown(), try self.store.mkUnknown());
            var kt: ?*Type = null;
            var vt: ?*Type = null;
            for (entries) |e| {
                // `**mapping` contributes the spread dict's key/value types.
                var ek: *Type = undefined;
                var ev: *Type = undefined;
                if (e.key.kind == .star_expr and e.key.data.star_expr.double) {
                    const dt = try infer(self, e.key.data.star_expr.value, scope);
                    ek = if (dt.kind == .dict and dt.key != null) dt.key.? else try self.store.mkUnknown();
                    ev = if (dt.kind == .dict and dt.elem != null) dt.elem.? else try self.store.mkUnknown();
                } else {
                    ek = try infer(self, e.key, scope);
                    ev = try infer(self, e.value, scope);
                }
                kt = if (kt) |prev| try unifyElem(self, prev, ek) else ek;
                vt = if (vt) |prev| try unifyElem(self, prev, ev) else ev;
            }
            return self.store.mkDict(kt.?, vt.?);
        },
        .star_expr => {
            // `*iterable` inside a collection literal contributes the
            // iterable's element type.
            const t = try infer(self, node.data.star_expr.value, scope);
            return iterableElem(self, t);
        },
        .set => {
            const elems = node.data.set.elements;
            if (elems.len == 0) return self.store.mkSet(try self.store.mkUnknown());
            var et = try infer(self, elems[0], scope);
            for (elems[1..]) |e| {
                const x = try infer(self, e, scope);
                et = try unifyElem(self, et, x);
            }
            return self.store.mkSet(et);
        },
        .list_comp, .set_comp => {
            const comp = if (node.kind == .list_comp) node.data.list_comp else node.data.set_comp;
            var inner = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = scope, .comp = true };
            for (comp.clauses) |cl| {
                const it = try infer(self, cl.iter, &inner);
                const elem = iterableElem(self, it);
                try inner.vars.put(cl.var_name, .{ .ty = elem, .declared_line = node.line });
                if (cl.cond) |cnd| _ = try infer(self, cnd, &inner);
            }
            const et = try infer(self, comp.element, &inner);
            return if (node.kind == .list_comp) self.store.mkList(et) else self.store.mkSet(et);
        },
        .dict_comp => {
            const comp = node.data.dict_comp;
            var inner = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = scope, .comp = true };
            for (comp.clauses) |cl| {
                const it = try infer(self, cl.iter, &inner);
                const elem = iterableElem(self, it);
                try inner.vars.put(cl.var_name, .{ .ty = elem, .declared_line = node.line });
                if (cl.cond) |cnd| _ = try infer(self, cnd, &inner);
            }
            const kt = try infer(self, comp.key, &inner);
            const vt = try infer(self, comp.value, &inner);
            return self.store.mkDict(kt, vt);
        },
        .member => {
            // `type(x).__name__`: el nombre del tipo, un texto.
            if (ast.isTypeNameAccess(node)) {
                _ = infer(self, node.data.member.target, scope) catch {};
                return self.store.mkString();
            }
            const tt = infer(self, node.data.member.target, scope) catch try self.store.mkUnknown();
            if (try arrmod.attrType(self.store, tt, node.data.member.name)) |t| return t;
            // `d.maxlen` de un `deque`.
            if (tt.kind == .list and std.mem.eql(u8, node.data.member.name, "maxlen")) return self.store.mkOptional(try self.store.mkInt(64, true));
            if (tt.kind == .instance) {
                // Field access: look up declared instance fields.
                if (self.classes.get(tt.class_name)) |cnode| {
                    const cd = cnode.data.class_def;
                    for (cd.fields) |f| {
                        if (std.mem.eql(u8, f, node.data.member.name)) {
                            // Field types are resolved during monomorphization.
                            return self.store.mkUnknown();
                        }
                    }
                }
                // Bound method or inherited member: opaque here.
                return self.store.mkUnknown();
            }
            // Member access on an imported module is opaque (returns unknown).
            return self.store.mkUnknown();
        },
        .call => return inferCall(self, node, scope),
        .yield_expr => {
            // The value of a `yield` expression is the element type yielded.
            // `yield`-as-expression (x = yield) evaluates to None in Python,
            // but for typing we surface the yielded value's type.
            // `yield from gen()` is what the sub-generator returns, which
            // only mono knows: opaque here.
            if (node.data.yield_expr.is_from) {
                if (node.data.yield_expr.value) |v| _ = try infer(self, v, scope);
                return self.store.mkUnknown();
            }
            if (node.data.yield_expr.value) |v| return infer(self, v, scope);
            return self.store.mkVoid();
        },
        .if_expr => {
            _ = try infer(self, node.data.if_expr.cond, scope);
            const tt = try infer(self, node.data.if_expr.then_val, scope);
            const et = try infer(self, node.data.if_expr.else_val, scope);
            return ternaryType(self.store, tt, et);
        },
        .del_stmt => {
            // Infer the target so its type is annotated for codegen (e.g.
            // `del d[k]` needs the dict type on the index target).
            _ = infer(self, node.data.del_stmt.target, scope) catch {};
            return self.store.mkVoid();
        },
        .global_stmt, .nonlocal_stmt => return self.store.mkVoid(),
        .tuple_unpack => {
            _ = try infer(self, node.data.tuple_unpack.value, scope);
            return self.store.mkVoid();
        },
        .chained_cmp => {
            for (node.data.chained_cmp.operands) |op| _ = try infer(self, op, scope);
            return self.store.mkBool();
        },
        .walrus_expr => {
            const we = node.data.walrus_expr;
            const vt = try infer(self, we.value, scope);
            var ts = scope;
            while (ts.comp and ts.parent != null) ts = ts.parent.?;
            try ts.vars.put(we.name, .{ .ty = vt, .declared_line = node.line });
            return vt;
        },
        .fstring => {
            for (node.data.fstring.parts) |p| {
                _ = try infer(self, p, scope);
                if (p.format_spec_node) |sn| _ = try infer(self, sn, scope);
            }
            return self.store.mkString();
        },
        else => return self.store.mkUnknown(),
    }
}

/// Types a `ZyAny` can hold, so mixed `and`/`or` operands can share one.
/// El tipo de `a if c else b`: el de las dos ramas si coinciden; con `None`
/// en una, un opcional; y dos escalares distintos (`0 if c else 1.5`,
/// `1 if c else "a"`) dan un valor dinámico, como en Python, donde cada rama
/// conserva su tipo.
pub fn ternaryType(store: *types.TypeStore, a: *Type, b: *Type) !*Type {
    if (a.eql(b)) return a;
    if (a.kind == .unknown) return b;
    if (b.kind == .unknown) return a;
    if (a.kind == .none and b.kind != .none) return if (b.kind == .optional or b.kind == .dynamic) b else try store.mkOptional(b);
    if (b.kind == .none and a.kind != .none) return if (a.kind == .optional or a.kind == .dynamic) a else try store.mkOptional(a);
    if (a.kind == .optional and a.elem != null and a.elem.?.eql(b)) return a;
    if (b.kind == .optional and b.elem != null and b.elem.?.eql(a)) return b;
    if (a.kind == .dynamic or b.kind == .dynamic) return try store.mkDynamic();
    // Two different functions: a function value that may be either.
    if (a.kind == .func and b.kind == .func and a.ret == null and b.ret == null) return try store.mkFunc();
    // `list[str]` and `list[str | None]` (two `re.split`s): the optional one.
    if (a.kind == .list and b.kind == .list and a.elem != null and b.elem != null) {
        const ae = a.elem.?;
        const be = b.elem.?;
        if (be.kind == .optional and be.elem != null and be.elem.?.eql(ae)) return b;
        if (ae.kind == .optional and ae.elem != null and ae.elem.?.eql(be)) return a;
    }
    // `[] if p else names`: the empty literal has no element type of its own.
    if (a.kind == b.kind and (a.kind == .list or a.kind == .set or a.kind == .dict)) {
        if (a.elem == null or a.elem.?.kind == .unknown) return b;
        if (b.elem == null or b.elem.?.kind == .unknown) return a;
    }
    // Dos enteros de distinto ancho: el mayor.
    if (a.kind == .int and b.kind == .int) return try store.mkInt(64, true);
    if (a.kind == .float and b.kind == .float) return a;
    switch (a.kind) {
        .int, .float, .bool, .string => switch (b.kind) {
            .int, .float, .bool, .string => return try store.mkDynamic(),
            else => {},
        },
        else => {},
    }
    // A tuple or a list (`(1, "a") if c else [1, 2]`): values of either
    // kind, decided at run time.
    if (a.kind != b.kind and valueKind(a.kind) and valueKind(b.kind)) return try store.mkDynamic();
    // Objects of two unrelated classes (`A(k) if c else B(k)`).
    if (a.kind == .instance and b.kind == .instance and !a.is_class_ref and !b.is_class_ref and
        !a.is_polymorphic and !b.is_polymorphic and !std.mem.eql(u8, a.class_name, b.class_name)) return try store.mkDynamic();
    // A function or something else (`_identity if t is None else t` with `t`
    // a text in this specialization): either, at run time.
    if ((a.kind == .func) != (b.kind == .func)) return try store.mkDynamic();
    return a;
}

fn valueKind(k: types.TypeKind) bool {
    return switch (k) {
        .int, .float, .bool, .string, .list, .tuple, .dict, .set, .bytes => true,
        else => false,
    };
}

fn scalarKind(k: types.TypeKind) bool {
    return switch (k) {
        .int, .float, .bool, .string, .none, .dynamic => true,
        else => false,
    };
}

/// El nombre de un tipo como lo escribe Python en sus mensajes.
fn pyTypeName(t: *const Type) []const u8 {
    return switch (t.kind) {
        .int => "int",
        .float => "float",
        .bool => "bool",
        .string => "str",
        .list => "list",
        .dict => "dict",
        .set => "set",
        .tuple => "tuple",
        .none, .void => "NoneType",
        .bytes => "bytes",
        .bytearray => "bytearray",
        .instance => ast.displayName(t.class_name),
        else => @tagName(t.kind),
    };
}

/// Operands of types the operator does not take (`'get' + None`): Python's
/// TypeError, when it runs (a `try` may expect it); a value of any type here.
fn operandError(self: *TypeChecker, node: *Node, sym: []const u8, lt: *const Type, rt: *const Type) TypeError!*Type {
    _ = node;
    _ = sym;
    _ = lt;
    _ = rt;
    return self.store.mkDynamic();
}

fn opSym(op: ast.BinOp) []const u8 {
    return switch (op) {
        .add => "+",
        .sub => "-",
        .mul => "*",
        .div => "/",
        .floordiv => "//",
        .mod => "%",
        .pow => "** or pow()",
        else => @tagName(op),
    };
}

/// Lo que static_none.zig necesita del verificador: el tipo de una variable
/// del ámbito, si es concreto.
pub const TcCtx = struct {
    scope: *Scope,
    pub fn ty(ctx: TcCtx, name: []const u8) ?*const types.Type {
        const vi = ctx.scope.lookup(name) orelse return null;
        if (vi.ty.kind == .unknown) return null;
        return vi.ty;
    }
};

fn inferBinary(self: *TypeChecker, node: *Node, scope: *Scope) TypeError!*Type {
    const b = node.data.binary_op;
    var lt = try infer(self, b.left, scope);
    // `isinstance(v, list) and v[0]` con `v` de otro tipo: el lado derecho
    // no se evalúa nunca y no se comprueba.
    if (static_none.shortCircuit(node, &.{}, TcCtx{ .scope = scope }, TcCtx.ty) != null) return self.store.mkBool();
    var rt = try infer(self, b.right, scope);
    // Python treats `bool` as a subtype of `int`: arithmetic and bitwise
    // operators promote True/False to 1/0 (e.g. `True + True == 2`). For these
    // operators a bool operand is treated as an int.
    switch (b.op) {
        .add, .sub, .mul, .div, .floordiv, .mod, .pow, .bit_and, .bit_or, .bit_xor, .bit_lshift, .bit_rshift => {
            // `x + 1` with `x` optional (checked by the program, or a
            // TypeError when it is None): the operation on its content.
            if (lt.kind == .optional and lt.elem != null) lt = lt.elem.?;
            if (rt.kind == .optional and rt.elem != null) rt = rt.elem.?;
            if (lt.kind == .bool) lt = try self.store.mkInt(64, true);
            if (rt.kind == .bool) rt = try self.store.mkInt(64, true);
            // `c1 + c2`, `-`, `&`, `|` entre `Counter` (dicts del runtime).
            if (lt.kind == .dict and rt.kind == .dict and (b.op == .add or b.op == .sub or b.op == .bit_and or b.op == .bit_or)) return lt;
        },
        else => {},
    }

    // A dynamic (ZyAny) operand makes the result dynamic for value-producing
    // operators and bool for comparisons/membership/identity. The concrete
    // operation is resolved at runtime by ZyAny's operator helpers.
    if (lt.kind == .dynamic or rt.kind == .dynamic) {
        switch (b.op) {
            .eq, .neq, .lt, .gt, .le, .ge, .is, .is_not, .in, .not_in, .logic_and, .logic_or => return self.store.mkBool(),
            else => return self.store.mkDynamic(),
        }
    }

    // Instance operator overloading: when an operand is an instance whose class
    // defines the operator's dunder (e.g. __add__ / reflected __radd__), the
    // operation is valid. The precise return type is computed during
    // monomorphization, so report `unknown` here to defer to it.
    if (numericDunderName(b.op)) |dname| {
        if (lt.kind == .instance and self.classMethod(lt.class_name, dname) != null) {
            return self.store.mkUnknown();
        }
        if (rt.kind == .instance) {
            if (reflectedDunderName(b.op)) |rname| {
                if (self.classMethod(rt.class_name, rname) != null) return self.store.mkUnknown();
            }
        }
    }

    // Un array de math (stdlib/arrays.zig).
    if (try arrmod.binaryType(self.store, b.op, lt, rt)) |t| return t;
    switch (b.op) {
        .matmul => {
            if (lt.kind == .unknown or rt.kind == .unknown) return self.store.mkUnknown();
            // (Python's TypeError when it runs: the monomorphizer's.)
            return self.store.mkDynamic();
        },
        .add => {
            // String concatenation and list concatenation are allowed.
            if (lt.kind == .string and rt.kind == .string) return self.store.mkString();
            if (lt.kind == .bytes and rt.kind == .bytes) return lt;
            if ((lt.kind == .bytes or lt.kind == .bytearray) and (rt.kind == .bytes or rt.kind == .bytearray)) return lt;
            if (lt.kind == .list and rt.kind == .list) return lt;
            // `t + (c,)` with `t` a tuple of unknown length (a list that
            // prints as a tuple): monomorphization joins them.
            if (lt.kind == .list and rt.kind == .tuple and b.right.kind == .tuple) return self.store.mkUnknown();
            // `(a, b) + (c,)`: una tupla con los elementos de las dos.
            if (lt.kind == .tuple and rt.kind == .tuple) {
                const els = try self.store.arena.alloc(*Type, lt.tuple_elems.len + rt.tuple_elems.len);
                @memcpy(els[0..lt.tuple_elems.len], lt.tuple_elems);
                @memcpy(els[lt.tuple_elems.len..], rt.tuple_elems);
                return self.store.mkTuple(els);
            }
            if (lt.kind == .unknown or rt.kind == .unknown) {
                return if (lt.kind != .unknown) lt else rt;
            }
            if (!lt.isNumeric() or !rt.isNumeric()) {
                return operandError(self, node, "+", lt, rt);
            }
            return unifyNumeric(self, lt, rt) orelse {
                return self.fail("incompatible numeric types in arithmetic", node.line, node.col, TypeError.TypeMismatch);
            };
        },
        .mul => {
            // `(1, 2) * 3`: the tuple repeated (a literal count).
            if ((lt.kind == .tuple and b.right.kind == .int_literal) or (rt.kind == .tuple and b.left.kind == .int_literal)) {
                const tt = if (lt.kind == .tuple) lt else rt;
                const lit = if (lt.kind == .tuple) b.right else b.left;
                const k: usize = if (lit.data.int_literal.value > 0) @intCast(@min(lit.data.int_literal.value, 4096)) else 0;
                const els = try self.store.arena.alloc(*Type, tt.tuple_elems.len * k);
                for (0..k) |r| @memcpy(els[r * tt.tuple_elems.len .. (r + 1) * tt.tuple_elems.len], tt.tuple_elems);
                return self.store.mkTuple(els);
            }
            // List repetition: `list * n` and `n * list` (Python semantics).
            if (lt.kind == .list and rt.kind == .int) return lt;
            if (lt.kind == .int and rt.kind == .list) return rt;
            // String repetition: `str * n` and `n * str`.
            if (lt.kind == .string and rt.kind == .int) return self.store.mkString();
            if (lt.kind == .int and rt.kind == .string) return self.store.mkString();
            // `bytes * n` y `n * bytes`.
            if (lt.kind == .bytes and rt.kind == .int) return lt;
            if (lt.kind == .int and rt.kind == .bytes) return rt;
            if (lt.kind == .unknown or rt.kind == .unknown) {
                // `unknown * int`: a number, or a str/list/bytes repeated.
                const known = if (lt.kind != .unknown) lt else rt;
                if (known.kind == .int or known.kind == .bool) return self.store.mkUnknown();
                return known;
            }
            if (!lt.isNumeric() or !rt.isNumeric()) {
                return operandError(self, node, "*", lt, rt);
            }
            return unifyNumeric(self, lt, rt) orelse {
                return self.fail("incompatible numeric types in arithmetic", node.line, node.col, TypeError.TypeMismatch);
            };
        },
        .sub, .mod, .floordiv => {
            // Set difference: `set - set` yields a fresh set.
            if (b.op == .sub and lt.kind == .set and rt.kind == .set) return lt;
            // `"%s" % valor`: formato al estilo de Python, no aritmética.
            if (b.op == .mod and lt.kind == .string) return self.store.mkString();
            if (b.op == .mod and lt.kind == .bytes) return lt; // `b"GET %d" % n`
            if (lt.kind == .unknown or rt.kind == .unknown) {
                return if (lt.kind != .unknown) lt else rt;
            }
            if (!lt.isNumeric() or !rt.isNumeric()) {
                return operandError(self, node, opSym(b.op), lt, rt);
            }
            return unifyNumeric(self, lt, rt) orelse {
                return self.fail("incompatible numeric types in arithmetic", node.line, node.col, TypeError.TypeMismatch);
            };
        },
        .div => {
            // Python true division always yields float.
            if (lt.kind == .unknown or rt.kind == .unknown) return self.store.mkFloat(64);
            if (!lt.isNumeric() or !rt.isNumeric()) {
                return operandError(self, node, "/", lt, rt);
            }
            return self.store.mkFloat(64);
        },
        .pow => {
            if (lt.kind == .unknown or rt.kind == .unknown) {
                return if (lt.kind != .unknown) lt else rt;
            }
            if (!lt.isNumeric() or !rt.isNumeric()) {
                return operandError(self, node, "** or pow()", lt, rt);
            }
            if (lt.kind == .float or rt.kind == .float) return self.store.mkFloat(64);
            // `2 ** -1` es 0.5: un exponente entero negativo da float.
            if (ast.isNegIntLiteral(b.right)) return self.store.mkFloat(64);
            return unifyNumeric(self, lt, rt) orelse lt;
        },
        .eq, .neq, .lt, .gt, .le, .ge => {
            // An instance operand with a comparison dunder (or reflected) makes
            // the comparison valid regardless of the other operand's kind.
            const has_cmp_dunder = (lt.kind == .instance or rt.kind == .instance);
            if (!has_cmp_dunder and lt.kind != .unknown and rt.kind != .unknown) {
                // Python compares across the numeric tower (`1 == 1.0`,
                // `0 == False`), and `==`/`!=` between any two objects is a
                // plain False/True rather than an error.
                const numeric_l = lt.isNumeric() or lt.kind == .bool;
                const numeric_r = rt.isNumeric() or rt.kind == .bool;
                // An optional (or dynamic) side: the payload is compared, and
                // a None there is Python's TypeError at run time.
                const loose = lt.kind == .optional or rt.kind == .optional or lt.kind == .dynamic or rt.kind == .dynamic or
                    lt.kind == .none or rt.kind == .none;
                // (A tuple and a list: Python's TypeError when it runs, which
                // the monomorphizer writes; a tuple of any length is a list
                // kind, compared as a tuple.)
                const seqs = (lt.kind == .list or lt.kind == .tuple) and (rt.kind == .list or rt.kind == .tuple);
                if ((!numeric_l or !numeric_r) and !loose and !seqs) {
                    if (lt.kind != rt.kind and b.op != .eq and b.op != .neq) {
                        return self.fail("comparison requires operands of the same kind", node.line, node.col, TypeError.TypeMismatch);
                    }
                }
            }
            return self.store.mkBool();
        },
        .is, .is_not, .in, .not_in => {
            return self.store.mkBool();
        },
        .logic_and, .logic_or => {
            // Python's `and`/`or` yield one of their operands, not a bool:
            // `a and b` is `a` when `a` is falsy, else `b` (and the mirror for
            // `or`). The result type is therefore the two operands' common
            // type: the same type, the wider number, or the dynamic value when
            // they are different scalars.
            if (lt.kind == .unknown) return rt;
            if (rt.kind == .unknown) return lt;
            if (lt.eql(rt)) return lt;
            // `x or 0` con `x` opcional: None es falso, así que el resultado
            // es el valor de `x` o el de la derecha (`int`); `x and y` puede
            // dar el None de `x` (un opcional del tipo de `y`).
            if (lt.kind == .optional and lt.elem != null) {
                const inner = lt.elem.?;
                if (inner.eql(rt) or (inner.isNumeric() and rt.isNumeric() and inner.kind == rt.kind)) {
                    const common = rt;
                    return if (b.op == .logic_or) common else try self.store.mkOptional(common);
                }
                // Escalares distintos (`Optional[float]` y un int): uno de los
                // dos tal cual, dinámico (como entre escalares sin opcional).
                if (scalarKind(inner.kind) and scalarKind(rt.kind)) return self.store.mkDynamic();
            }
            // `and`/`or` dan uno de los operandos tal cual: `0.0 or 1` es el
            // entero 1. Solo dos enteros (o dos floats) comparten tipo.
            if (lt.isNumeric() and rt.isNumeric() and lt.kind == rt.kind) {
                if (lt.kind == .float) return self.store.mkFloat(64);
                return self.store.mkInt(64, true);
            }
            if (scalarKind(lt.kind) and scalarKind(rt.kind)) return self.store.mkDynamic();
            // Same container kind with different element types: keep the left
            // one (both lower to the same Zig type only when they match).
            if (lt.kind == rt.kind) return lt;
            // Anything else (`group and not done`, a list and a bool): one of
            // the operands as it is, a dynamic value. In a condition only
            // their truth is used.
            return self.store.mkDynamic();
        },
        .bit_and, .bit_or, .bit_xor, .bit_lshift, .bit_rshift => {
            // Set algebra via operators: `|` union, `&` intersection,
            // `^` symmetric difference all yield a fresh set.
            if ((b.op == .bit_or or b.op == .bit_and or b.op == .bit_xor) and
                lt.kind == .set and rt.kind == .set)
            {
                return lt;
            }
            // Dict merge `a | b` (PEP 584) yields a fresh dict.
            if (b.op == .bit_or and lt.kind == .dict and rt.kind == .dict) return lt;
            return if (lt.kind != .unknown) lt else rt;
        },
    }
}

/// Lo que `arrmod.readKw` necesita para tipar un argumento por nombre.
const ArrCtx = struct {
    tc: *TypeChecker,
    scope: *Scope,
    fn tyOf(ctx: ArrCtx, n: *Node) TypeError!*Type {
        return infer(ctx.tc, n, ctx.scope);
    }
};

fn inferCall(self: *TypeChecker, node: *Node, scope: *Scope) TypeError!*Type {
    const c = node.data.call;
    var arg_types = try self.arena.alloc(*Type, c.args.len);
    for (c.args, 0..) |arg, i| {
        arg_types[i] = try infer(self, arg, scope);
    }
    // direct function call by name
    if (c.callee.kind == .identifier) {
        const name = c.callee.data.identifier.name;
        // Class constructor call: ClassName(args) -> instance.
        if (self.classes.contains(name)) {
            return self.store.mkInstance(name);
        }
        if (self.funcs.get(name)) |fdn| {
            // A generator function call yields a generator object. Returning a
            // concrete generator kind (element type resolved during
            // monomorphization) lets `g = gen()` be inferred and `g.send(...)`
            // / `next(g)` type-check.
            if (fdn.data.function_def.is_generator) {
                return self.store.mkGenerator(try self.store.mkUnknown(), 0);
            }
            // Return type resolved during monomorphization; here unknown.
            return self.store.mkUnknown();
        }
        if (std.mem.eql(u8, name, "open") and stdlib.binaryOpenMode(c)) return self.store.mkInstance("__ZyFileB");
        if (try builtinReturnType(self, name, arg_types)) |bt| return bt;
        if (arrmod.useArrayPath(name, arg_types, true)) {
            const kw = try arrmod.readCallKw(c, name, ArrCtx{ .tc = self, .scope = scope }, ArrCtx.tyOf);
            if (try arrmod.symCallType(self.store, name, arg_types, kw)) |t| return t;
            return self.store.mkUnknown();
        }
        // Un módulo integrado que devuelve un objeto (`hashlib.sha256(x)`) se
        // tipa como instancia de su tipo del runtime, para que una colección
        // vacía pueda inferir su tipo de elemento a partir del uso.
        // El tipo sale de la misma tabla que usa el monomorfizador: si el
        // typechecker no lo sabe, `t0 = time.time()` fuera de una función se
        // queda sin tipo y no compila.
        // `collections`: una lista (deque) o un dict; los tipos de dentro los
        // fija el monomorfizador.
        if (std.mem.startsWith(u8, name, "__zy_collections_")) {
            if (std.mem.eql(u8, name, "__zy_collections_deque")) {
                const et = if (arg_types.len >= 1 and arg_types[0].kind == .list) arg_types[0].elem orelse try self.store.mkUnknown() else try self.store.mkUnknown();
                return self.store.mkList(et);
            }
            if (!std.mem.eql(u8, name, "__zy_collections_namedtuple"))
                return self.store.mkDict(try self.store.mkUnknown(), try self.store.mkUnknown());
        }
        if (stdlib.findSymbol(name)) |mem| return stdlib.retType(self.store, mem.ret, mem.obj_type, arg_types);
        return self.store.mkUnknown();
    }
    // String methods (Fase 0): give precise return types so codegen and
    // downstream inference (e.g. `for c in s.split()`) work without monomorph.
    if (c.callee.kind == .member) {
        const recv_ty = infer(self, c.callee.data.member.target, scope) catch try self.store.mkUnknown();
        // Un método de un valor dinámico (`d.items()` con `d` de json o de
        // una extensión de C): lo que da también es dinámico.
        if (recv_ty.kind == .dynamic) return self.store.mkDynamic();
        if (recv_ty.kind == .generator) {
            const gmn = c.callee.data.member.name;
            if (std.mem.eql(u8, gmn, "send") or std.mem.eql(u8, gmn, "throw"))
                return recv_ty.elem orelse try self.store.mkUnknown();
            if (std.mem.eql(u8, gmn, "close")) return try self.store.mkVoid();
        }
        if (recv_ty.kind == .string) {
            if (try stringMethodReturnType(self, c.callee.data.member.name)) |rt| return rt;
        }
        // `s.indices(n)` of a slice object: `(start, stop, step)`.
        if (recv_ty.kind == .slice and std.mem.eql(u8, c.callee.data.member.name, "indices"))
                    {
                        const es = try self.arena.alloc(*Type, 3);
                        for (es) |*e| e.* = try self.store.mkInt(64, true);
                        return try self.store.mkTuple(es);
                    }
        if (recv_ty.kind == .int or recv_ty.kind == .bool or recv_ty.kind == .float) {
            if (@import("../nummethods.zig").find(if (recv_ty.kind == .float) .float else .int, c.callee.data.member.name)) |nm| {
                return switch (nm.ret) {
                    .int => try self.store.mkInt(64, true),
                    .float => try self.store.mkFloat(64),
                    .bool => try self.store.mkBool(),
                    .str => try self.store.mkString(),
                    .bytes => try self.store.mkBytes(),
                    .int_pair => blk: {
                        const es = try self.arena.alloc(*Type, 2);
                        es[0] = try self.store.mkInt(64, true);
                        es[1] = try self.store.mkInt(64, true);
                        break :blk try self.store.mkTuple(es);
                    },
                };
            }
        }
        if (recv_ty.kind == .instance) {
            const kw = try arrmod.readCallKw(c, c.callee.data.member.name, ArrCtx{ .tc = self, .scope = scope }, ArrCtx.tyOf);
            if (try arrmod.methodType(self.store, recv_ty, c.callee.data.member.name, arg_types, kw)) |t| return t;
        }
        if (recv_ty.kind == .dict or recv_ty.kind == .set) {
            // Infer the default-argument type (e.g. `get(k, 0)`'s `0`) so that
            // `get`/`setdefault`/`pop` can return a non-optional, concretely
            // typed value when a default is supplied.
            var default_ty: ?*Type = null;
            if (c.args.len >= 2) default_ty = infer(self, c.args[1], scope) catch null;
            if (try collectionMethodReturnType(self, recv_ty, c.callee.data.member.name, default_ty)) |rt| return rt;
        }
        if (recv_ty.kind == .bytes or recv_ty.kind == .bytearray) {
            if (std.mem.eql(u8, c.callee.data.member.name, "decode")) return try self.store.mkString();
        }
        if (recv_ty.kind == .bytearray) {
            const mn = c.callee.data.member.name;
            if (std.mem.eql(u8, mn, "append") or std.mem.eql(u8, mn, "extend") or
                std.mem.eql(u8, mn, "insert") or std.mem.eql(u8, mn, "clear"))
                return try self.store.mkVoid();
            if (std.mem.eql(u8, mn, "pop") or std.mem.eql(u8, mn, "index") or
                std.mem.eql(u8, mn, "count"))
                return try self.store.mkInt(64, true);
        }
    }

    // member call (e.g. instance.method() or module.func()) is opaque here;
    // return types are resolved during monomorphization.
    return self.store.mkUnknown();
}

/// Return type of a builtin dict/set method, or null if `mname` is not one for
/// that collection kind. Gives codegen precise types for the values produced
/// by Fase 1 methods (e.g. `s.union(t)` -> set, `d.get(k)` -> ?V).
fn collectionMethodReturnType(self: *TypeChecker, recv: *Type, mname: []const u8, default_ty: ?*Type) TypeError!?*Type {
    const v = recv.elem orelse try self.store.mkUnknown();
    if (recv.kind == .dict) {
        // get(k) -> ?V (a missing key yields None). get(k, default) -> V (or the
        // default's type when V is unknown, e.g. an empty dict literal), and it
        // is non-optional because the default is returned on a miss (unless the
        // default is itself None). Mirrors the monomorphizer's resolution so the
        // typechecker accepts `d.get(k, 0) + 1`.
        if (std.mem.eql(u8, mname, "get")) {
            if (default_ty) |dt| {
                if (v.kind == .unknown) return dt;
                if (dt.kind == .none) return try self.store.mkOptional(v);
                return v;
            }
            return try self.store.mkOptional(v);
        }
        // pop(k)/setdefault(k, d)/d[k] -> V (or default's type when V unknown).
        if (std.mem.eql(u8, mname, "pop") or std.mem.eql(u8, mname, "setdefault")) {
            if (default_ty) |dt| {
                if (v.kind == .unknown) return dt;
            }
            return v;
        }
        // copy() -> a dict of the same key/value types.
        if (std.mem.eql(u8, mname, "copy")) {
            return try self.store.mkDict(recv.key orelse try self.store.mkUnknown(), v);
        }
        if (std.mem.eql(u8, mname, "contains")) return try self.store.mkBool();
        // items()/keys()/values(): las vistas, como la lista de lo que dan
        // (lo mismo que el monomorfizador y el runtime, `itemsList`...).
        const kt = recv.key orelse try self.store.mkUnknown();
        if (std.mem.eql(u8, mname, "items")) return try self.store.mkDictView("dict_items", kt, v);
        if (std.mem.eql(u8, mname, "keys")) return try self.store.mkDictView("dict_keys", kt, v);
        if (std.mem.eql(u8, mname, "values")) return try self.store.mkDictView("dict_values", kt, v);
        if (std.mem.eql(u8, mname, "popitem")) {
            const pair = try self.arena.alloc(*Type, 2);
            pair[0] = kt;
            pair[1] = v;
            return try self.store.mkTuple(pair);
        }
        // update/clear -> None.
        if (std.mem.eql(u8, mname, "update") or std.mem.eql(u8, mname, "clear")) return try self.store.mkVoid();
        return null;
    }
    // set
    // Methods returning a fresh set.
    const set_methods = [_][]const u8{
        "copy", "union", "intersection", "difference", "symmetric_difference",
    };
    for (set_methods) |m| {
        if (std.mem.eql(u8, mname, m)) return try self.store.mkSet(v);
    }
    // Predicates returning bool.
    const bool_methods = [_][]const u8{ "issubset", "issuperset", "isdisjoint", "contains" };
    for (bool_methods) |m| {
        if (std.mem.eql(u8, mname, m)) return try self.store.mkBool();
    }
    // pop() -> the element type.
    if (std.mem.eql(u8, mname, "pop")) return v;
    // add/remove/discard/clear -> None.
    const void_methods = [_][]const u8{ "add", "remove", "discard", "clear" };
    for (void_methods) |m| {
        if (std.mem.eql(u8, mname, m)) return try self.store.mkVoid();
    }
    return null;
}

/// Return type of a builtin string method, or null if `mname` is not one.
fn stringMethodReturnType(self: *TypeChecker, mname: []const u8) TypeError!?*Type {
    // Methods returning a new string.
    const str_methods = [_][]const u8{
        "upper",  "lower",      "title",  "capitalize", "swapcase",
        "strip",  "lstrip",     "rstrip", "replace",    "zfill",
        "ljust",  "rjust",      "center", "join",
        "format", "format_map", "casefold", "expandtabs",
        "removeprefix", "removesuffix", "translate",
    };
    if (std.mem.eql(u8, mname, "encode")) return try self.store.mkBytes();
    if (std.mem.eql(u8, mname, "maketrans")) return try self.store.mkDict(try self.store.mkInt(64, true), try self.store.mkDynamic());
    for (str_methods) |m| {
        if (std.mem.eql(u8, mname, m)) return try self.store.mkString();
    }
    // Methods returning a bool.
    const bool_methods = [_][]const u8{
        "isdigit",   "isalpha",   "isalnum",    "isspace",
        "islower",   "isupper",   "startswith", "endswith",
        "isdecimal", "isnumeric", "isascii",    "istitle",
        "isprintable", "isidentifier",
    };
    for (bool_methods) |m| {
        if (std.mem.eql(u8, mname, m)) return try self.store.mkBool();
    }
    // Methods returning an int.
    const int_methods = [_][]const u8{ "find", "rfind", "index", "rindex", "count" };
    for (int_methods) |m| {
        if (std.mem.eql(u8, mname, m)) return try self.store.mkInt(64, true);
    }
    // Methods returning a list[str].
    // `partition`/`rpartition` devuelven tres trozos: antes, separador y
    // después. Es una tupla, no una lista: su tamaño es siempre tres.
    if (std.mem.eql(u8, mname, "partition") or std.mem.eql(u8, mname, "rpartition")) {
        const st = try self.store.mkString();
        const trio = try self.store.arena.alloc(*Type, 3);
        trio[0] = st;
        trio[1] = st;
        trio[2] = st;
        return try self.store.mkTuple(trio);
    }
    const list_methods = [_][]const u8{ "split", "rsplit", "splitlines" };
    for (list_methods) |m| {
        if (std.mem.eql(u8, mname, m)) return try self.store.mkList(try self.store.mkString());
    }
    return null;
}

/// The element type produced by iterating a value of type `t` (list/set/range
/// element, or a string's 1-char string). Falls back to `unknown`.
fn iterableElem(self: *TypeChecker, t: *Type) *Type {
    if (t.kind == .dictview) return t.ret.?;
    if ((t.kind == .list or t.kind == .set or t.kind == .range) and t.elem != null) return t.elem.?;
    if (t.kind == .string) return self.store.mkString() catch t;
    if (arrmod.iterType(self.store, t) catch null) |et| return et;
    return self.store.mkUnknown() catch t;
}

/// Like `iterableElem`, but without an allocator failure path (used where the
/// caller already has a store handle implicitly). Returns the element type or
/// the value itself when no element type is known.
fn iterableElem2(t: *Type) *Type {
    if (t.kind == .dictview) return t.ret.?;
    if ((t.kind == .list or t.kind == .set or t.kind == .range) and t.elem != null) return t.elem.?;
    return t;
}

/// Return type of a known builtin given its argument types, or null if unknown.
pub fn builtinReturnType(self: *TypeChecker, name: []const u8, args: []const *Type) TypeError!?*Type {
    // `await x` y `asyncio.gather(...)` (ver mono/instances.zig).
    if (std.mem.eql(u8, name, "__zy_await")) {
        if (args.len != 1) return try self.store.mkUnknown();
        if (args[0].kind == .instance and args[0].elem != null) return args[0].elem.?;
        return args[0];
    }
    if (std.mem.eql(u8, name, "__zy_asyncio_create_task")) return try self.store.mkUnknown();
    if (std.mem.eql(u8, name, "__zy_asyncio_gather")) return try self.store.mkList(try stdlib.gatherElem(self.store, args));
    if (std.mem.eql(u8, name, "len")) return try self.store.mkInt(64, false);
    if (std.mem.eql(u8, name, "slice")) return try self.store.mkSlice();
    if (std.mem.eql(u8, name, "print")) return try self.store.mkVoid();
    if (std.mem.eql(u8, name, "int")) return try self.store.mkInt(64, true);
    if (std.mem.eql(u8, name, "float")) return try self.store.mkFloat(64);
    if (std.mem.eql(u8, name, "bool")) return try self.store.mkBool();
    // isinstance(obj, Cls) / issubclass(A, B): a runtime-style predicate
    // resolved statically from the known instance/class types -> bool.
    if (std.mem.eql(u8, name, "isinstance") or std.mem.eql(u8, name, "issubclass")) return try self.store.mkBool();
    if (std.mem.eql(u8, name, "str") or std.mem.eql(u8, name, "repr") or std.mem.eql(u8, name, "ascii")) return try self.store.mkString();
    // `open(ruta[, modo])` devuelve un fichero: un objeto integrado del runtime.
    if (std.mem.eql(u8, name, "open")) return try self.store.mkInstance("__ZyFile");
    if (std.mem.eql(u8, name, "abs")) {
        if (args.len == 1) return args[0];
        return try self.store.mkInt(64, true);
    }
    // ord(s) -> int; chr(i) / bin / hex / oct -> str; id(x) -> int.
    if (std.mem.eql(u8, name, "ord") or std.mem.eql(u8, name, "id")) return try self.store.mkInt(64, true);
    if (std.mem.eql(u8, name, "chr") or std.mem.eql(u8, name, "bin") or
        std.mem.eql(u8, name, "hex") or std.mem.eql(u8, name, "oct")) return try self.store.mkString();
    // hasattr / callable -> bool; setattr -> None; getattr -> attr type
    // (unknown here, resolved by codegen); format -> str.
    if (std.mem.eql(u8, name, "hasattr") or std.mem.eql(u8, name, "callable")) return try self.store.mkBool();
    if (std.mem.eql(u8, name, "setattr") or std.mem.eql(u8, name, "__zy_rawsetattr") or std.mem.eql(u8, name, "__zy_dictsetattr")) return try self.store.mkVoid();
    if (std.mem.eql(u8, name, "getattr")) return try self.store.mkUnknown();
    if (std.mem.eql(u8, name, "format")) return try self.store.mkString();
    if (std.mem.eql(u8, name, "sum")) {
        // sum(it, start) -> start's type; sum(it) -> the element type.
        if (args.len >= 2) return args[1];
        if (args.len >= 1 and args[0].kind == .list and args[0].elem != null) return args[0].elem.?;
        if (args.len >= 1 and (args[0].kind == .set or args[0].kind == .range) and args[0].elem != null) return args[0].elem.?;
        return try self.store.mkInt(64, true);
    }
    if (std.mem.eql(u8, name, "min") or std.mem.eql(u8, name, "max")) {
        // Of a value that may be None: the items of what it holds (None
        // itself is a TypeError when it runs).
        if (args.len == 1 and args[0].kind == .optional and args[0].elem != null) {
            var inner = [_]*Type{args[0].elem.?};
            return builtinReturnType(self, name, inner[0..]);
        }
        // min/max(iterable[, key=, default=]) -> the element type.
        if (args.len == 1 and (args[0].kind == .list or args[0].kind == .set or args[0].kind == .range) and args[0].elem != null) return args[0].elem.?;
        // min/max(a, b, ...) over scalars -> the (widened) common type;
        // numbers of two kinds, whichever wins as it is (any type).
        if (args.len >= 1 and args[0].isNumeric()) {
            for (args[1..]) |a| if (a.isNumeric() and a.kind != args[0].kind) return try self.store.mkDynamic();
            return args[0];
        }
        if (args.len >= 1 and args[0].elem != null) return args[0].elem.?;
        return try self.store.mkInt(64, true);
    }
    if (std.mem.eql(u8, name, "range")) return try self.store.mkRange();
    if (std.mem.eql(u8, name, "object") and args.len == 0) return try self.store.mkInstance("__ZyObject");
    if (std.mem.eql(u8, name, "bytes")) return try self.store.mkBytes();
    if (std.mem.eql(u8, name, "bytearray")) return try self.store.mkBytearray();
    if (std.mem.eql(u8, name, "tuple")) {
        // tuple(): vacía; de una tupla, la misma; de otro iterable, una tupla
        // de longitud variable (el monomorfizador sabe su elemento).
        if (args.len == 0) return try self.store.mkTuple(&.{});
        if (args[0].kind == .tuple) return args[0];
        return try self.store.mkVarTuple(try self.store.mkUnknown());
    }
    // list(x)/sorted(x)/reversed(x): a fresh list with the same element type
    // as the (list) argument; otherwise an unknown-element list.
    if (std.mem.eql(u8, name, "list") or std.mem.eql(u8, name, "sorted") or std.mem.eql(u8, name, "reversed")) {
        if (args.len == 1 and (args[0].kind == .list or args[0].kind == .set or args[0].kind == .generator))
            return try self.store.mkList(args[0].elem orelse try self.store.mkUnknown());
        // Un dict se recorre por sus claves; un texto, por sus caracteres; un
        // range, por enteros.
        if (args.len == 1 and args[0].kind == .dict) return try self.store.mkList(args[0].key orelse try self.store.mkUnknown());
        if (args.len == 1 and args[0].kind == .string) return try self.store.mkList(try self.store.mkString());
        if (args.len == 1 and args[0].kind == .range) return try self.store.mkList(try self.store.mkInt(64, true));
        if (args.len == 0) return try self.store.mkList(try self.store.mkUnknown());
        return try self.store.mkList(try self.store.mkUnknown());
    }
    if (std.mem.eql(u8, name, "round")) {
        // round(x, ndigits) -> float (int si `x` es entero o `ndigits` es
        // None); round(x) -> int.
        if (args.len >= 2 and (args[0].kind == .int or args[0].kind == .bool or args[1].kind == .none)) return try self.store.mkInt(64, true);
        if (args.len >= 2) return try self.store.mkFloat(64);
        return try self.store.mkInt(64, true);
    }
    if (std.mem.eql(u8, name, "pow")) {
        // pow(b, e, m) -> int; pow(b, e) follows `**` (float if any operand is
        // float, else int).
        if (args.len >= 3) return try self.store.mkInt(64, true);
        if (args.len >= 2 and (args[0].kind == .float or args[1].kind == .float))
            return try self.store.mkFloat(64);
        return try self.store.mkInt(64, true);
    }
    // enumerate(it[, start]) -> list[(int, E)]. The element is a 2-tuple so
    // `for i, v in enumerate(xs)` unpacking resolves both positions.
    if (std.mem.eql(u8, name, "enumerate")) {
        const elem = if (args.len >= 1) iterableElem(self, args[0]) else try self.store.mkUnknown();
        var tup = try self.arena.alloc(*Type, 2);
        tup[0] = try self.store.mkInt(64, true);
        tup[1] = elem;
        return try self.store.mkList(try self.store.mkTuple(tup));
    }
    // zip(a, b[, c]) -> list[(A, B[, C])].
    if (std.mem.eql(u8, name, "zip")) {
        if (args.len >= 2) {
            var tup = try self.arena.alloc(*Type, args.len);
            for (args, 0..) |a, i| tup[i] = iterableElem(self, a);
            return try self.store.mkList(try self.store.mkTuple(tup));
        }
        return try self.store.mkList(try self.store.mkUnknown());
    }
    // map(f, it) -> list[R]; without static knowledge of f's return type the
    // element type is unknown (resolved during monomorphization of the lambda).
    if (std.mem.eql(u8, name, "map")) {
        if (args.len >= 1 and args[0].kind == .closure and args[0].ret != null)
            return try self.store.mkList(args[0].ret.?);
        return try self.store.mkList(try self.store.mkUnknown());
    }
    // filter(f, it) -> list[E], same element type as the iterable.
    if (std.mem.eql(u8, name, "filter")) {
        if (args.len >= 2) return try self.store.mkList(iterableElem2(args[1]));
        return try self.store.mkList(try self.store.mkUnknown());
    }
    // any(it) / all(it) -> bool.
    if (std.mem.eql(u8, name, "any") or std.mem.eql(u8, name, "all")) return try self.store.mkBool();
    // iter(it): an iterator whose elements are the iterable's element type.
    // Modeled as a generator so for-loops drive it via `.next()`.
    if (std.mem.eql(u8, name, "iter")) {
        if (args.len >= 1) return try self.store.mkGenerator(iterableElem(self, args[0]), types.TypeStore.iter_gen_id);
        return try self.store.mkUnknown();
    }
    // next(it[, default]) -> the iterator's element type (or unknown).
    if (std.mem.eql(u8, name, "next")) {
        if (args.len >= 1 and args[0].kind == .generator and args[0].elem != null) return args[0].elem.?;
        if (args.len >= 2) return args[1];
        return try self.store.mkUnknown();
    }
    // set(x)/frozenset(x): a set with the argument's element type (works for a
    // list or set argument); set()/frozenset() -> empty set.
    if (std.mem.eql(u8, name, "set") or std.mem.eql(u8, name, "frozenset")) {
        if (args.len == 1 and (args[0].kind == .list or args[0].kind == .set))
            return try self.store.mkSet(args[0].elem orelse try self.store.mkUnknown());
        return try self.store.mkSet(try self.store.mkUnknown());
    }
    // dict()/dict([(k, v), ...]): a dict whose key/value types come from the
    // pair element types when the argument is a list/set of 2-tuples; otherwise
    // an unknown-typed empty dict.
    if (std.mem.eql(u8, name, "dict")) {
        // `dict(d)`: una copia, del mismo tipo.
        if (args.len == 1 and args[0].kind == .dict) return args[0];
        // (What going through it gives: a dict's view gives its items.)
        const pairs: ?*Type = if (args.len != 1) null else if (args[0].kind == .list or args[0].kind == .set or args[0].kind == .generator) args[0].elem else if (args[0].kind == .dictview) args[0].ret else null;
        if (pairs != null and pairs.?.kind == .tuple and pairs.?.tuple_elems.len == 2) {
            const te = pairs.?.tuple_elems;
            return try self.store.mkDict(te[0], te[1]);
        }
        return try self.store.mkDict(try self.store.mkUnknown(), try self.store.mkUnknown());
    }
    // Reflexión (los mismos tipos que el monomorfizador, mono/instances.zig).
    if (std.mem.eql(u8, name, "vars") or std.mem.eql(u8, name, "globals") or std.mem.eql(u8, name, "locals"))
        return try self.store.mkDict(try self.store.mkString(), try self.store.mkDynamic());
    if (std.mem.eql(u8, name, "getattr") or std.mem.eql(u8, name, "eval")) return try self.store.mkDynamic();
    if (std.mem.eql(u8, name, "hasattr")) return try self.store.mkBool();
    // input(prompt='') -> str.
    if (std.mem.eql(u8, name, "input")) return try self.store.mkString();
    // dir(obj) -> list[str].
    if (std.mem.eql(u8, name, "dir")) return try self.store.mkList(try self.store.mkString());
    // delattr(obj, name): modeled as a no-op evaluating to the receiver value
    // (non-void so it is emitted as `_ = <receiver>;`).
    if (std.mem.eql(u8, name, "delattr")) {
        if (args.len >= 1) return args[0];
        return try self.store.mkUnknown();
    }
    return null;
}

/// Merge two collection-element types. Identical (or numerically compatible)
/// types collapse to a single concrete type; an `unknown` placeholder yields
/// the other side; anything genuinely heterogeneous (e.g. int + str) unifies to
/// the dynamic value type (Python `Any`), backed at runtime by `ZyAny`. This is
/// what lets lists/dicts/sets hold mixed element types instead of being
/// rejected as non-homogeneous.
pub fn unifyElem(self: *TypeChecker, a: *Type, b: *Type) TypeError!*Type {
    if (a.kind == .dynamic or b.kind == .dynamic) return self.store.mkDynamic();
    if (a.kind == .unknown) return b;
    if (b.kind == .unknown) return a;
    if (a.eql(b)) return a;
    // `T` y `None` unifican en `?T`, que es lo que Python tiene ahí: una
    // función que devuelve el objeto o `None`, una lista con huecos. Sin esto
    // caían al valor dinámico, que no sabe guardar un objeto.
    if (a.kind == .none and b.kind != .none) return self.store.mkOptional(b);
    if (b.kind == .none and a.kind != .none) return self.store.mkOptional(a);
    if (a.kind == .optional and b.kind != .optional and a.elem != null and a.elem.?.eql(b)) return a;
    if (b.kind == .optional and a.kind != .optional and b.elem != null and b.elem.?.eql(a)) return b;
    if (a.isNumeric() and b.isNumeric()) {
        // `[1, 2.5]`: cada elemento guarda lo suyo (ver mono `unifyElem`).
        if (a.kind != b.kind) return self.store.mkDynamic();
        if (unifyNumeric(self, a, b)) |n| return n;
    }
    // Dos colecciones de la misma clase unifican por dentro: `["b"]` y `[]` dan
    // `list[str]`, no un valor dinámico (que además no se puede recorrer).
    if (a.kind == b.kind) {
        switch (a.kind) {
            .list, .set => {
                const ae = a.elem orelse return b;
                const be = b.elem orelse return a;
                const e = try unifyElem(self, ae, be);
                return if (a.kind == .list) self.store.mkList(e) else self.store.mkSet(e);
            },
            .dict => {
                const ak = a.key orelse return b;
                const bk = b.key orelse return a;
                const ae = a.elem orelse return b;
                const be = b.elem orelse return a;
                return self.store.mkDict(try unifyElem(self, ak, bk), try unifyElem(self, ae, be));
            },
            // Dos tuplas de la misma longitud unifican **posición a posición**:
            // `("push", 3)` y `("op", "+")` dan `tuple[str, dinámico]`, que es
            // lo que Python tiene ahí.
            .tuple => {
                if (a.tuple_elems.len == b.tuple_elems.len) {
                    const elems = try self.arena.alloc(*Type, a.tuple_elems.len);
                    for (a.tuple_elems, b.tuple_elems, 0..) |ae, be, i| {
                        elems[i] = try unifyElem(self, ae, be);
                    }
                    return self.store.mkTuple(elems);
                }
            },
            else => {},
        }
    }
    // Two related class instances (e.g. Dog and Cat both derive from Animal)
    // unify to a *polymorphic* instance of their nearest common base, lowered
    // to a tagged union with virtual dispatch rather than collapsing to the
    // scalar `ZyAny`.
    if (a.kind == .instance and b.kind == .instance and
        !a.is_class_ref and !b.is_class_ref)
    {
        if (commonBase(self, a.class_name, b.class_name)) |base| {
            return self.store.mkPolyInstance(base);
        }
    }
    return self.store.mkDynamic();
}

/// Walk the base chain of `a` (including `a` itself) and return the first class
/// that is also an ancestor of `b` (or `b` itself). Returns null when the two
/// classes share no common ancestor. Uses the single-inheritance `base` chain
/// first, then falls back to all `bases` for multiple inheritance.
pub fn commonBase(self: *TypeChecker, a_name: []const u8, b_name: []const u8) ?[]const u8 {
    var cur: ?[]const u8 = a_name;
    var guard: usize = 0;
    while (cur) |cn| {
        if (guard > 64) break;
        guard += 1;
        if (isAncestorOrSelf(self, cn, b_name)) return cn;
        cur = self.parentOf(cn);
    }
    return null;
}

/// True when `anc` is `name` or appears anywhere in `name`'s ancestor chain.
fn isAncestorOrSelf(self: *TypeChecker, anc: []const u8, name: []const u8) bool {
    var cur: ?[]const u8 = name;
    var guard: usize = 0;
    while (cur) |cn| {
        if (guard > 64) break;
        guard += 1;
        if (std.mem.eql(u8, cn, anc)) return true;
        // Check secondary bases (multiple inheritance) for a match too.
        if (self.classes.get(cn)) |cnode| {
            for (cnode.data.class_def.bases) |bn| {
                if (std.mem.eql(u8, bn, anc)) return true;
            }
        }
        cur = self.parentOf(cn);
    }
    return false;
}

/// Merge two numeric types choosing the widening result.
/// Returns null if incompatible (e.g. int vs bool).
pub fn unifyNumeric(self: *TypeChecker, a: *Type, b: *Type) ?*Type {
    if (a.eql(b)) return a;
    if (a.kind == .unknown) return b;
    if (b.kind == .unknown) return a;
    if (a.kind == .float or b.kind == .float) {
        if (a.kind == .float and b.kind == .float) {
            const bits = @max(a.float.bits, b.float.bits);
            return self.store.mkFloat(bits) catch null;
        }
        if (a.kind == .float and b.kind == .int) return a;
        if (b.kind == .float and a.kind == .int) return b;
    }
    if (a.kind == .int and b.kind == .int) {
        const signed = a.int.signed or b.int.signed;
        var bits = @max(a.int.bits, b.int.bits);
        // if mixing signed/unsigned, widen one step to stay safe
        if (a.int.signed != b.int.signed and bits < 64) bits *= 2;
        return self.store.mkInt(bits, signed) catch null;
    }
    return null;
}

/// Unify the existing declared type of a variable with a newly assigned
/// value type, mirroring Python's dynamic but predictable behaviour:
///   - identical types stay as-is
///   - same-kind numeric types widen (i32 -> i64), but an `int` variable does
///     NOT silently become `float` (and vice versa): that is a type change and
///     is rejected, matching Python's predictable, statically-sound model.
///   - mixing `None` with a concrete `T` (in either order) yields `?T`;
///     assigning `None`/`T` to an existing `?T` stays `?T`
/// Returns the unified type, or null if the two are genuinely incompatible.
pub fn unifyAssign(self: *TypeChecker, existing: *Type, value: *Type) ?*Type {
    if (existing.eql(value)) return existing;

    // None / optional handling.
    if (existing.kind == .none and value.kind == .none) return existing;
    if (existing.kind == .optional or value.kind == .optional or
        existing.kind == .none or value.kind == .none)
    {
        // Determine the concrete payload type (the non-None side).
        const ea: ?*Type = if (existing.kind == .optional) existing.elem else if (existing.kind == .none) null else existing;
        const va: ?*Type = if (value.kind == .optional) value.elem else if (value.kind == .none) null else value;
        const payload = ea orelse va;
        if (payload) |p| {
            // If both sides carry a payload they must be compatible.
            if (ea != null and va != null and !ea.?.eql(va.?)) {
                const num = unifyAssignNumeric(self, ea.?, va.?) orelse return null;
                return self.store.mkOptional(num) catch null;
            }
            return self.store.mkOptional(p) catch null;
        }
        // Both are None-like without a concrete payload yet.
        return self.store.mkNone() catch null;
    }

    return unifyAssignNumeric(self, existing, value);
}

/// Numeric unification for *reassignment*. A plain sequential reassignment at
/// the same block level must not cross the int/float boundary (that is a
/// `VariableTypeChange`, keeping static codegen sound). However, when the two
/// assignments come from mutually-exclusive branches (`branch_depth > 0`) — a
/// variable set to a float in one arm and an int in another — Python's dynamic
/// semantics legitimately unify them to the widened (float) type, so there we
/// fall back to the general `unifyNumeric` promotion.
fn unifyAssignNumeric(self: *TypeChecker, existing: *Type, value: *Type) ?*Type {
    if (existing.kind == .int and value.kind == .int) return unifyNumeric(self, existing, value);
    if (existing.kind == .float and value.kind == .float) return unifyNumeric(self, existing, value);
    if (existing.kind == .unknown or value.kind == .unknown) return unifyNumeric(self, existing, value);
    // Cross-kind (int <-> float): only allowed inside branch bodies.
    if (self.branch_depth > 0 and existing.isNumeric() and value.isNumeric()) {
        return unifyNumeric(self, existing, value);
    }
    return null;
}
