//! `if x is None:` decidido por el tipo.
//!
//! Una función con un parámetro opcional (`def plot(x, y=None)`) se
//! especializa por los tipos de cada llamada: en la especialización donde `y`
//! es `None` (el valor por omisión) la condición `y is None` es siempre
//! verdadera, y en la que `y` es una lista, siempre falsa. La rama que no puede
//! ejecutarse no se comprueba ni se emite: en la especialización con `y = None`
//! la rama `else` haría `for e in y`, que no tiene tipo.
//!
//! Solo se decide sobre un **parámetro que nunca se reasigna** en el cuerpo:
//! entonces su tipo es el mismo en toda la especialización y la decisión es
//! exacta. Una variable local que empieza en `None` y se asigna más tarde no
//! se toca (su tipo se ensancha por el camino).

const std = @import("std");
const ast = @import("ast.zig");
const types = @import("types.zig");
const Node = ast.Node;

/// `x is None`, `x is not None`, `x == None`, `not (x is None)`...
pub fn noneTest(cond: *const Node) ?struct { name: []const u8, true_means_none: bool } {
    if (cond.kind == .unary_op and cond.data.unary_op.op == .not) {
        if (noneTest(cond.data.unary_op.operand)) |inner| {
            return .{ .name = inner.name, .true_means_none = !inner.true_means_none };
        }
        return null;
    }
    if (cond.kind != .binary_op) return null;
    const b = cond.data.binary_op;
    const is_eq = b.op == .is or b.op == .eq;
    const is_ne = b.op == .is_not or b.op == .neq;
    if (!is_eq and !is_ne) return null;
    var name: []const u8 = undefined;
    if (b.left.kind == .identifier and b.right.kind == .none_literal) {
        name = b.left.data.identifier.name;
    } else if (b.right.kind == .identifier and b.left.kind == .none_literal) {
        name = b.right.data.identifier.name;
    } else return null;
    return .{ .name = name, .true_means_none = is_eq };
}

/// `x is NotImplemented` / `x is not Ellipsis` (identity with a singleton
/// other than None, which `noneTest` sees): the name, the singleton's type
/// kind, and whether the test is true when `x` is it.
pub fn singletonIsTest(cond: *const Node) ?struct { name: []const u8, kind: types.TypeKind, true_means_is: bool } {
    if (cond.kind != .binary_op) return null;
    const b = cond.data.binary_op;
    if (b.op != .is and b.op != .is_not) return null;
    const pair: [2]*const Node = if (b.left.kind == .identifier and b.right.kind == .identifier) .{ b.left, b.right } else return null;
    for (0..2) |i| {
        const sing = pair[1 - i].data.identifier.name;
        const kind: types.TypeKind = if (std.mem.eql(u8, sing, "NotImplemented")) .notimplemented else if (std.mem.eql(u8, sing, "Ellipsis")) .ellipsis else continue;
        return .{ .name = pair[i].data.identifier.name, .kind = kind, .true_means_is = b.op == .is };
    }
    return null;
}

/// `isinstance(v, C)` con un nombre y una sola clase: dentro de la rama,
/// si `v` es un valor dinámico, pasa a tener el tipo de `C` (el objeto, el
/// texto, el número). Lo usan el monomorfizador y el generador.
pub fn dynIsinstance(cond: *const Node) ?struct { name: []const u8, cls: []const u8 } {
    if (cond.kind != .call) return null;
    const c = cond.data.call;
    if (c.callee.kind != .identifier or !std.mem.eql(u8, c.callee.data.identifier.name, "isinstance")) return null;
    if (c.args.len != 2 or c.args[0].kind != .identifier or c.args[1].kind != .identifier) return null;
    return .{ .name = c.args[0].data.identifier.name, .cls = c.args[1].data.identifier.name };
}

/// Whether `body` assigns `name` anywhere (`name = ...`, `name += ...`, a
/// tuple target or a `for` variable). An `if isinstance(v, C):` whose branch
/// rebinds `v` keeps `v` dynamic there: the new value need not be a `C`.
pub fn bodyAssigns(body: []const *Node, name: []const u8) bool {
    const W = struct {
        name: []const u8,
        found: bool = false,
        fn visit(w: *@This(), n: *Node) void {
            if (w.found) return;
            switch (n.kind) {
                .assign => if (n.data.assign.target_node == null and std.mem.eql(u8, n.data.assign.target, w.name)) {
                    w.found = true;
                    return;
                },
                .aug_assign => if (n.data.aug_assign.target_node == null and std.mem.eql(u8, n.data.aug_assign.target, w.name)) {
                    w.found = true;
                    return;
                },
                .tuple_unpack => for (n.data.tuple_unpack.targets) |t| if (std.mem.eql(u8, t, w.name)) {
                    w.found = true;
                    return;
                },
                .for_stmt => if (std.mem.eql(u8, n.data.for_stmt.var_name, w.name)) {
                    w.found = true;
                    return;
                },
                .function_def, .class_def, .lambda_expr => return,
                else => {},
            }
            ast.forEachChild(n, w, visit);
        }
    };
    var w = W{ .name = name };
    for (body) |s| w.visit(s);
    return w.found;
}

/// ¿Sale siempre este bloque sin caer al final? (`return`, `raise`,
/// `continue`, `break`). Si la rama viva de un `if` decidido sale siempre, lo
/// que sigue al `if` en su bloque es código muerto en esta especialización.
pub fn alwaysExits(body: []const *Node) bool {
    if (body.len == 0) return false;
    const last = body[body.len - 1];
    return switch (last.kind) {
        .return_stmt, .raise_stmt, .continue_stmt, .break_stmt => true,
        .if_stmt => blk: {
            const i = last.data.if_stmt;
            const eb = i.else_body orelse break :blk false;
            break :blk alwaysExits(i.then_body) and alwaysExits(eb);
        },
        else => false,
    };
}

/// The abstract classes of `collections.abc` (`zy_collections_abc__Sequence`,
/// `zy__collections_abc__Sized`): the bare name; null for any other class.
pub fn abcName(cls: []const u8) ?[]const u8 {
    const p0 = std.mem.indexOf(u8, cls, "collections_abc__") orelse return null;
    return cls[p0 + "collections_abc__".len ..];
}

/// The built-in types that are instances of each class of `collections.abc`
/// (CPython 3.14: those it registers, and those with the methods its
/// `__subclasshook__` looks for).
const abc_builtins = [_]struct { []const u8, []const []const u8 }{
    .{ "Hashable", &.{ "str", "bytes", "tuple", "frozenset", "range", "memoryview", "int", "float", "bool", "NoneType", "function", "generator", "slice", "dict_values" } },
    .{ "Iterable", &.{ "str", "bytes", "bytearray", "list", "tuple", "deque", "dict", "set", "frozenset", "range", "memoryview", "generator", "dict_keys", "dict_values", "dict_items" } },
    .{ "Iterator", &.{"generator"} },
    .{ "Generator", &.{"generator"} },
    .{ "Reversible", &.{ "str", "bytes", "bytearray", "list", "tuple", "deque", "dict", "range", "memoryview", "dict_keys", "dict_values", "dict_items" } },
    .{ "Sized", &.{ "str", "bytes", "bytearray", "list", "tuple", "deque", "dict", "set", "frozenset", "range", "memoryview", "dict_keys", "dict_values", "dict_items" } },
    .{ "Container", &.{ "str", "bytes", "bytearray", "list", "tuple", "deque", "dict", "set", "frozenset", "range", "memoryview", "dict_keys", "dict_values", "dict_items" } },
    .{ "Collection", &.{ "str", "bytes", "bytearray", "list", "tuple", "deque", "dict", "set", "frozenset", "range", "memoryview", "dict_keys", "dict_values", "dict_items" } },
    .{ "Callable", &.{"function"} },
    .{ "Sequence", &.{ "str", "bytes", "bytearray", "list", "tuple", "deque", "range", "memoryview" } },
    .{ "MutableSequence", &.{ "bytearray", "list", "deque" } },
    .{ "Buffer", &.{ "bytes", "bytearray", "memoryview" } },
    .{ "ByteString", &.{ "bytes", "bytearray" } },
    .{ "Set", &.{ "set", "frozenset", "dict_keys", "dict_items" } },
    .{ "MutableSet", &.{"set"} },
    .{ "Mapping", &.{"dict"} },
    .{ "MutableMapping", &.{"dict"} },
    .{ "MappingView", &.{ "dict_keys", "dict_values", "dict_items" } },
    .{ "KeysView", &.{"dict_keys"} },
    .{ "ItemsView", &.{"dict_items"} },
    .{ "ValuesView", &.{"dict_values"} },
    .{ "Awaitable", &.{} },
    .{ "Coroutine", &.{} },
    .{ "AsyncIterable", &.{} },
    .{ "AsyncIterator", &.{} },
    .{ "AsyncGenerator", &.{} },
};

/// Whether a value of the built-in type `pyname` (`"list"`, `"dict_keys"`)
/// is an instance of the class `abc` of `collections.abc`; null: `abc` is
/// not one of them.
pub fn abcHasBuiltin(abc: []const u8, pyname: []const u8) ?bool {
    for (abc_builtins) |e| if (std.mem.eql(u8, e[0], abc)) {
        for (e[1]) |n| if (std.mem.eql(u8, n, pyname)) return true;
        return false;
    };
    return null;
}

/// The built-in types a value of type `t` can have when it runs (a list may
/// be a tuple of unknown length or a deque, a set a frozenset); null: not a
/// built-in value.
pub fn builtinNames(t: *const types.Type) ?[]const []const u8 {
    return switch (t.kind) {
        .string => &.{"str"},
        .bytes => &.{"bytes"},
        .bytearray => &.{"bytearray"},
        .list => if (t.fixed_len != null or t.var_tuple) &.{"tuple"} else &.{ "list", "tuple", "deque" },
        .tuple => &.{"tuple"},
        .dict => &.{"dict"},
        .set => &.{ "set", "frozenset" },
        .range => &.{"range"},
        .int => &.{"int"},
        .float => &.{"float"},
        .bool => &.{"bool"},
        .none => &.{"NoneType"},
        .func, .closure, .closure_union => &.{"function"},
        .generator => &.{"generator"},
        .slice => &.{"slice"},
        .dictview => if (std.mem.eql(u8, t.class_name, "dict_keys")) &.{"dict_keys"} else if (std.mem.eql(u8, t.class_name, "dict_values")) &.{"dict_values"} else &.{"dict_items"},
        else => null,
    };
}

/// `isinstance(v, abc)` with `v` of the built-in type `t`: decided when every
/// type its value can have gives the same answer; null otherwise, or when
/// `abc` is not a class of `collections.abc`.
pub fn abcInstanceOfBuiltin(abc: []const u8, t: *const types.Type) ?bool {
    const names = builtinNames(t) orelse return null;
    const first = abcHasBuiltin(abc, names[0]) orelse return null;
    for (names[1..]) |n| if (abcHasBuiltin(abc, n).? != first) return null;
    return first;
}

/// The methods `abc`'s `__subclasshook__` looks for: a class that has them
/// is an instance without deriving from it or being registered. null: only
/// derivation and registration count.
fn abcHookMethods(abc: []const u8) ?[]const []const u8 {
    const hooks = [_]struct { []const u8, []const []const u8 }{
        .{ "Iterable", &.{"__iter__"} },
        .{ "Iterator", &.{ "__iter__", "__next__" } },
        .{ "Reversible", &.{ "__reversed__", "__iter__" } },
        .{ "Sized", &.{"__len__"} },
        .{ "Container", &.{"__contains__"} },
        .{ "Collection", &.{ "__len__", "__iter__", "__contains__" } },
        .{ "Callable", &.{"__call__"} },
        .{ "Buffer", &.{"__buffer__"} },
        .{ "Awaitable", &.{"__await__"} },
        .{ "AsyncIterable", &.{"__aiter__"} },
        .{ "AsyncIterator", &.{ "__aiter__", "__anext__" } },
        .{ "Generator", &.{ "__iter__", "__next__", "send", "throw", "close" } },
        .{ "Coroutine", &.{ "__await__", "send", "throw", "close" } },
        .{ "AsyncGenerator", &.{ "__aiter__", "__anext__", "asend", "athrow", "aclose" } },
    };
    for (hooks) |h| if (std.mem.eql(u8, h[0], abc)) return h[1];
    return null;
}

/// `isinstance(obj, C)` with `obj` of the program's class `cls` and `C` the
/// class `abc` of `collections.abc` (named `abc_cls`): deriving from it, or
/// having the methods its `__subclasshook__` looks for. (A registration is
/// rewritten before, `abcRegister`.) null when that can't be told here.
/// `ctx` gives `subclassOf(sub, sup) ?bool`, `hasMethod(cls, name) ?bool`
/// and `hashable(cls) ?bool`.
pub fn abcInstanceOfClass(abc: []const u8, abc_cls: []const u8, cls: []const u8, ctx: anytype) ?bool {
    if (ctx.subclassOf(cls, abc_cls)) |sub| {
        if (sub) return true;
    } else return null;
    // Every class has a `__hash__` unless an `__eq__` of its own drops it.
    if (std.mem.eql(u8, abc, "Hashable")) return ctx.hashable(cls);
    const ms = abcHookMethods(abc) orelse return false;
    for (ms) |m| if (!(ctx.hasMethod(cls, m) orelse return null)) return false;
    return true;
}

/// `isinstance(p, str)` / `isinstance(p, (int, float))` sobre un parámetro
/// de tipo conocido (un integrado: una clase del usuario puede heredar, y eso
/// lo resuelve la ejecución).
fn decideIsinstance(cond: *const Node, body: []const *Node, ctx: anytype, comptime paramTy: anytype) ?bool {
    if (cond.kind != .call) return null;
    const c = cond.data.call;
    if (c.callee.kind != .identifier or !std.mem.eql(u8, c.callee.data.identifier.name, "isinstance")) return null;
    if (c.args.len != 2) return null;
    const ty: *const types.Type = paramExprType(c.args[0], body, ctx, paramTy) orelse return null;
    const kind: types.TypeKind = ty.kind;
    const names: []const *Node = if (c.args[1].kind == .tuple) c.args[1].data.tuple.elements else (&[_]*Node{c.args[1]})[0..];
    // Una instancia (de una clase del programa o un array): no es de ningún
    // tipo integrado, y de una clase del programa lo dice la jerarquía (el
    // contexto la conoce: `subclassOf`). Así una función puede tratar un
    // float y una instancia por separado (math.autograd, `leaf`).
    if (kind == .instance and !ty.is_class_ref and !ty.is_polymorphic and @hasDecl(@TypeOf(ctx), "subclassOf")) {
        for (names) |n| {
            if (n.kind != .identifier) return null;
            const tn = n.data.identifier.name;
            // A built-in type: only a class built on it (`class L(list)`, a
            // named tuple is a `tuple`).
            if (builtinKind(tn) != null) {
                if (comptime !@hasDecl(@TypeOf(ctx), "builtinBased")) continue;
                if (ctx.builtinBased(ty.class_name, tn) orelse return null) return true;
                continue;
            }
            // A class of `collections.abc`: also by the methods it has.
            if (abcName(tn)) |abc| {
                if (!@hasDecl(@TypeOf(ctx), "hasMethod")) return null;
                if (abcInstanceOfClass(abc, tn, ty.class_name, ctx) orelse return null) return true;
                continue;
            }
            const sub = ctx.subclassOf(ty.class_name, tn) orelse return null;
            if (sub) return true;
        }
        return false;
    }
    switch (kind) {
        .string, .list, .tuple, .dict, .set, .int, .float, .bool, .none, .bytes, .bytearray, .slice, .range => {},
        .closure, .closure_union, .func, .generator => {},
        else => return null,
    }
    for (names) |n| {
        if (n.kind != .identifier) return null;
        const tn = n.data.identifier.name;
        // A class of `collections.abc`: the built-in types are registered
        // as its subclasses (or have the methods it looks for).
        if (abcName(tn)) |abc| {
            if (abcInstanceOfBuiltin(abc, ty) orelse return null) return true;
            continue;
        }
        // Una función, una lambda o un generador no es de ningún tipo
        // integrado de datos (ni de una clase del programa: se decide al
        // ejecutar).
        if (kind == .closure or kind == .closure_union or kind == .func or kind == .generator) {
            if (builtinKind(tn) == null) return null;
            continue;
        }
        const k: ?types.TypeKind = if (std.mem.eql(u8, tn, "str")) .string else if (std.mem.eql(u8, tn, "list")) .list else if (std.mem.eql(u8, tn, "tuple")) .tuple else if (std.mem.eql(u8, tn, "dict")) .dict else if (std.mem.eql(u8, tn, "set")) .set else if (std.mem.eql(u8, tn, "int")) .int else if (std.mem.eql(u8, tn, "float")) .float else if (std.mem.eql(u8, tn, "bool")) .bool else if (std.mem.eql(u8, tn, "bytes")) .bytes else if (std.mem.eql(u8, tn, "bytearray")) .bytearray else if (std.mem.eql(u8, tn, "slice")) .slice else if (std.mem.eql(u8, tn, "range")) .range else null;
        // Una clase del programa: un valor integrado no es instancia suya.
        if (k == null and @hasDecl(@TypeOf(ctx), "subclassOf")) {
            if (ctx.subclassOf(tn, tn) != null) continue;
        }
        const want = k orelse return null;
        // By the built-in types a value of this type can have when it runs
        // (a list may be a tuple of any length or a deque): true when all
        // of them are the class, left to the run when some are.
        if (builtinNames(ty)) |bn| {
            var some = false;
            var all = true;
            for (bn) |x| {
                // (`bool` is an `int` in Python.)
                if (std.mem.eql(u8, x, tn) or (want == .int and std.mem.eql(u8, x, "bool"))) some = true else all = false;
            }
            if (all) return true;
            if (some) return null;
            continue;
        }
        if (kind == want or (want == .int and kind == .bool)) return true;
    }
    return false;
}

/// `type(x).__name__ == "dict"` (what desugar makes of `type(x) is dict`)
/// with `x` a parameter of a known builtin type: decided per specialization.
/// `type(x) is dict`, `type(x) == str`, `issubclass(type(x), dict)` (also
/// through `typ = type(x)` bound once): decided by the static type of `x`
/// when every type its value can have at run time gives the same answer
/// (a `list` may be a `deque`, a `dict` a `Counter`...).
fn decideTypeName(cond: *const Node, body: []const *Node, ctx: anytype, comptime paramTy: anytype) ?bool {
    var negate = false;
    var subject: *const Node = undefined;
    var tname: []const u8 = undefined;
    var subclass = false;
    if (cond.kind == .binary_op) {
        const b = cond.data.binary_op;
        if (b.op != .eq and b.op != .neq and b.op != .is and b.op != .is_not) return null;
        negate = b.op == .neq or b.op == .is_not;
        if (b.right.kind == .identifier and builtinKind(b.right.data.identifier.name) != null) {
            subject = b.left;
            tname = b.right.data.identifier.name;
        } else if (b.left.kind == .identifier and builtinKind(b.left.data.identifier.name) != null) {
            subject = b.right;
            tname = b.left.data.identifier.name;
        } else return null;
    } else if (cond.kind == .call and cond.data.call.callee.kind == .identifier and
        std.mem.eql(u8, cond.data.call.callee.data.identifier.name, "issubclass") and cond.data.call.args.len == 2 and
        cond.data.call.args[1].kind == .identifier and builtinKind(cond.data.call.args[1].data.identifier.name) != null)
    {
        subject = cond.data.call.args[0];
        tname = cond.data.call.args[1].data.identifier.name;
        subclass = true;
    } else return null;
    const arg = typeCallArg(subject, body) orelse return null;
    const ty: *const types.Type = paramExprType(arg, body, ctx, paramTy) orelse return null;
    // An object of a class: its type is that class or a subclass, never a
    // built-in type; a subclass of one only if the class is built on it
    // (`class L(list)`, a named tuple).
    if (ty.kind == .instance and !ty.is_class_ref) {
        if (!subclass) return negate;
        if (comptime !@hasDecl(@TypeOf(ctx), "builtinBased")) return null;
        const r = ctx.builtinBased(ty.class_name, tname) orelse return null;
        return if (negate) !r else r;
    }
    // The names of the types its value can have when it runs.
    const names: []const []const u8 = switch (ty.kind) {
        .string => &.{"str"},
        .list => if (ty.fixed_len != null) &.{"tuple"} else &.{ "list", "deque" },
        .tuple => &.{"tuple"},
        .dict => &.{ "dict", "Counter", "defaultdict", "OrderedDict" },
        .set => &.{ "set", "frozenset" },
        .int => &.{"int"},
        .float => &.{"float"},
        .bool => &.{"bool"},
        .bytes => &.{"bytes"},
        .bytearray => &.{"bytearray"},
        .none => &.{"NoneType"},
        else => return null,
    };
    var yes: usize = 0;
    for (names) |n| {
        const hit = if (subclass) isSubclassName(n, tname) else std.mem.eql(u8, n, tname);
        if (hit) yes += 1;
    }
    const r: bool = if (yes == names.len) true else if (yes == 0) false else return null;
    return if (negate) !r else r;
}

/// `C` names a subclass of `T` among the builtin types.
fn isSubclassName(c: []const u8, t: []const u8) bool {
    const eq = std.mem.eql;
    if (eq(u8, c, t) or eq(u8, t, "object")) return true;
    if (eq(u8, t, "int") and eq(u8, c, "bool")) return true;
    if (eq(u8, t, "dict")) return eq(u8, c, "Counter") or eq(u8, c, "defaultdict") or eq(u8, c, "OrderedDict");
    return false;
}

/// The `x` of `type(x)`, directly or through a name bound once to it.
fn typeCallArg(n: *const Node, body: []const *Node) ?*const Node {
    const isTypeCall = struct {
        fn f(x: *const Node) ?*const Node {
            if (x.kind != .call or x.data.call.callee.kind != .identifier or x.data.call.args.len != 1) return null;
            if (!std.mem.eql(u8, x.data.call.callee.data.identifier.name, "type")) return null;
            return x.data.call.args[0];
        }
    }.f;
    if (isTypeCall(n)) |a| return a;
    if (n.kind != .identifier) return null;
    const name = n.data.identifier.name;
    var found: ?*const Node = null;
    var count: usize = 0;
    const C = struct {
        name: []const u8,
        found: *?*const Node,
        count: *usize,
        fn go(c: @This(), x: *Node) void {
            switch (x.kind) {
                .function_def, .class_def, .lambda_expr => return,
                .assign => if (x.data.assign.target_node == null and std.mem.eql(u8, x.data.assign.target, c.name)) {
                    c.count.* += 1;
                    c.found.* = x.data.assign.value;
                },
                .aug_assign => if (x.data.aug_assign.target_node == null and std.mem.eql(u8, x.data.aug_assign.target, c.name)) {
                    c.count.* += 2;
                },
                .tuple_unpack => for (x.data.tuple_unpack.targets) |t| if (std.mem.eql(u8, t, c.name)) {
                    c.count.* += 2;
                },
                .for_stmt => if (std.mem.eql(u8, x.data.for_stmt.var_name, c.name)) {
                    c.count.* += 2;
                },
                else => {},
            }
            ast.forEachChild(x, c, go);
        }
    };
    for (body) |st| C.go(.{ .name = name, .found = &found, .count = &count }, @constCast(st));
    if (count != 1) return null;
    const v = found orelse return null;
    return isTypeCall(v);
}

/// `type(x) is type(y)` (what desugar makes of `x.__class__ is
/// y.__class__`), also `==` and the negations, with `x` and `y` objects of
/// the program's classes that no class derives from: each object is of
/// exactly its class, so the test is whether the classes are one. (A class
/// with subclasses may hold an object of any of them: decided when it
/// runs.) `ctx` gives `hasSubclasses(cls) ?bool`.
fn decideSameType(cond: *const Node, body: []const *Node, ctx: anytype, comptime paramTy: anytype) ?bool {
    if (comptime !@hasDecl(@TypeOf(ctx), "hasSubclasses")) return null;
    if (cond.kind != .binary_op) return null;
    const b = cond.data.binary_op;
    if (b.op != .eq and b.op != .neq and b.op != .is and b.op != .is_not) return null;
    const negate = b.op == .neq or b.op == .is_not;
    const xa = typeCallArg(b.left, body) orelse return null;
    const ya = typeCallArg(b.right, body) orelse return null;
    const xt: *const types.Type = paramExprType(xa, body, ctx, paramTy) orelse return null;
    const yt: *const types.Type = paramExprType(ya, body, ctx, paramTy) orelse return null;
    for ([_]*const types.Type{ xt, yt }) |t| {
        if (t.kind != .instance or t.is_class_ref or t.is_polymorphic) return null;
        if (ctx.hasSubclasses(t.class_name) orelse return null) return null;
    }
    const same = std.mem.eql(u8, xt.class_name, yt.class_name);
    return if (negate) !same else same;
}

fn builtinKind(tn: []const u8) ?types.TypeKind {
    const pairs = .{
        .{ "str", types.TypeKind.string }, .{ "list", types.TypeKind.list }, .{ "tuple", types.TypeKind.tuple },
        .{ "dict", types.TypeKind.dict },  .{ "set", types.TypeKind.set },   .{ "int", types.TypeKind.int },
        .{ "float", types.TypeKind.float }, .{ "bool", types.TypeKind.bool }, .{ "bytes", types.TypeKind.bytes },
        .{ "bytearray", types.TypeKind.bytearray }, .{ "slice", types.TypeKind.slice },
        .{ "range", types.TypeKind.range },
    };
    inline for (pairs) |p| if (std.mem.eql(u8, tn, p[0])) return p[1];
    return null;
}

/// El tipo de una expresión que solo depende de parámetros que no se
/// reasignan: el parámetro mismo, o un índice suyo (`x[0]`: el elemento de
/// una lista, la posición de una tupla). Fijo en toda la especialización.
fn paramExprType(e: *const Node, body: []const *Node, ctx: anytype, comptime paramTy: anytype) ?*const types.Type {
    switch (e.kind) {
        .identifier => {
            const name = e.data.identifier.name;
            const t: *const types.Type = paramTy(ctx, name) orelse return null;
            // (A type of the flow at this point needs no guard against
            // earlier assignments.)
            if (!@hasDecl(@TypeOf(ctx), "flow_typed") and bindsBefore(body, name, e)) return null;
            return t;
        },
        .index => {
            const tt = paramExprType(e.data.index.target, body, ctx, paramTy) orelse return null;
            if (tt.kind == .list) return tt.elem;
            if (tt.kind == .tuple and e.data.index.index.kind == .int_literal) {
                const i = e.data.index.index.data.int_literal.value;
                if (i >= 0 and i < tt.tuple_elems.len) return tt.tuple_elems[@intCast(i)];
            }
            return null;
        },
        else => return null,
    }
}

/// ¿Ata `name` alguna sentencia de `body` (asignación, `for`, `with`,
/// `except ... as`, desempaquetado, `global`...)? En la duda, sí.
fn containsNode(n: *const Node, target: *const Node) bool {
    const C = struct {
        t: *const Node,
        found: bool = false,
        fn go(c: *@This(), x: *Node) void {
            if (c.found) return;
            if (x == c.t) {
                c.found = true;
                return;
            }
            ast.forEachChild(x, c, @This().go);
        }
    };
    var c = C{ .t = target };
    C.go(&c, @constCast(n));
    return c.found;
}

/// Is `name` bound before `at` is reached (in the statements that run
/// before it, or anywhere in a loop around it)? When `at` is not in `body`,
/// whether it is bound anywhere.
pub fn bindsBefore(body: []const *Node, name: []const u8, at: *const Node) bool {
    for (body) |t| {
        if (!containsNode(t, at)) {
            if (binds(&.{t}, name)) return true;
            continue;
        }
        return switch (t.kind) {
            .if_stmt => blk: {
                const i = t.data.if_stmt;
                if (containsNode(i.cond, at)) break :blk false;
                if (bindsBefore(i.then_body, name, at)) break :blk true;
                if (i.else_body) |eb| break :blk bindsBefore(eb, name, at);
                break :blk false;
            },
            .while_stmt, .for_stmt => binds(&.{t}, name),
            .try_stmt => blk: {
                const tr = t.data.try_stmt;
                for (tr.body) |x| if (containsNode(x, at)) break :blk bindsBefore(tr.body, name, at);
                break :blk binds(&.{t}, name);
            },
            .with_stmt => bindsBefore(t.data.with_stmt.body, name, at),
            else => false,
        };
    }
    return binds(body, name);
}

pub fn binds(body: []const *Node, name: []const u8) bool {
    // El sujeto de un `match` (desugar.zig) se asigna una sola vez, al
    // empezar: su tipo es el de toda la sentencia.
    if (isMatchSubject(name)) return false;
    for (body) |t| {
        switch (t.kind) {
            .assign => {
                const a = t.data.assign;
                if (a.target_node == null and std.mem.eql(u8, a.target, name)) return true;
                for (a.extra_targets) |x| if (x.kind == .identifier and std.mem.eql(u8, x.data.identifier.name, name)) return true;
                if (a.target_node) |tn| if (tn.kind == .tuple) {
                    for (tn.data.tuple.elements) |e| if (e.kind == .identifier and std.mem.eql(u8, e.data.identifier.name, name)) return true;
                };
            },
            .aug_assign => if (t.data.aug_assign.target_node == null and std.mem.eql(u8, t.data.aug_assign.target, name)) return true,
            .tuple_unpack => for (t.data.tuple_unpack.targets) |x| if (std.mem.eql(u8, x, name)) return true,
            .if_stmt => {
                if (binds(t.data.if_stmt.then_body, name)) return true;
                if (t.data.if_stmt.else_body) |eb| if (binds(eb, name)) return true;
            },
            .while_stmt => {
                if (binds(t.data.while_stmt.body, name)) return true;
                if (t.data.while_stmt.orelse_body) |ob| if (binds(ob, name)) return true;
            },
            .for_stmt => {
                if (std.mem.eql(u8, t.data.for_stmt.var_name, name)) return true;
                if (binds(t.data.for_stmt.body, name)) return true;
                if (t.data.for_stmt.orelse_body) |ob| if (binds(ob, name)) return true;
            },
            .try_stmt => {
                const s = t.data.try_stmt;
                if (binds(s.body, name)) return true;
                for (s.handlers) |h| {
                    if (h.name) |hn| if (std.mem.eql(u8, hn, name)) return true;
                    if (binds(h.body, name)) return true;
                }
                if (s.orelse_body) |b| if (binds(b, name)) return true;
                if (s.finally_body) |b| if (binds(b, name)) return true;
                if (s.except_body) |b| if (binds(b, name)) return true;
            },
            .with_stmt => {
                for (t.data.with_stmt.items) |it| if (it.var_name) |vn| if (std.mem.eql(u8, vn, name)) return true;
                if (binds(t.data.with_stmt.body, name)) return true;
            },
            // `global`/`nonlocal`, `match` y cualquier otra forma: en la duda,
            // se da por reasignado.
            .global_stmt, .nonlocal_stmt, .match_stmt => return true,
            else => {},
        }
    }
    return false;
}

/// True if `body` may mutate dict `name` via subscript store/delete, mutating
/// method (`update`/`setdefault`/`pop`/`popitem`/`clear`), or passing `name` as
/// a regular call argument (not `**name` unpacking, which only reads it).
fn mutatesDict(body: []const *Node, name: []const u8) bool {
    const W = struct {
        name: []const u8,
        found: bool = false,
        fn isName(n: *const Node, nm: []const u8) bool {
            return n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, nm);
        }
        fn visit(w: *@This(), n: *Node) void {
            if (w.found) return;
            switch (n.kind) {
                .function_def, .class_def, .lambda_expr => return,
                .assign => if (n.data.assign.target_node) |tn| {
                    if (tn.kind == .index and isName(tn.data.index.target, w.name)) {
                        w.found = true;
                        return;
                    }
                },
                .aug_assign => if (n.data.aug_assign.target_node) |tn| {
                    if (tn.kind == .index and isName(tn.data.index.target, w.name)) {
                        w.found = true;
                        return;
                    }
                },
                .del_stmt => {
                    const dt = n.data.del_stmt.target;
                    if (isName(dt, w.name) or (dt.kind == .index and isName(dt.data.index.target, w.name))) {
                        w.found = true;
                        return;
                    }
                },
                .call => {
                    const c = n.data.call;
                    if (c.callee.kind == .member and isName(c.callee.data.member.target, w.name)) {
                        const mn = c.callee.data.member.name;
                        if (std.mem.eql(u8, mn, "update") or std.mem.eql(u8, mn, "setdefault") or
                            std.mem.eql(u8, mn, "pop") or std.mem.eql(u8, mn, "popitem") or std.mem.eql(u8, mn, "clear"))
                        {
                            w.found = true;
                            return;
                        }
                    }
                    for (c.args) |a| if (isName(a, w.name)) {
                        w.found = true;
                        return;
                    };
                    for (c.kwargs) |kw| if (isName(kw.value, w.name)) {
                        w.found = true;
                        return;
                    };
                },
                else => {},
            }
            ast.forEachChild(n, w, visit);
        }
    };
    var w = W{ .name = name };
    for (body) |st| w.visit(@constCast(st));
    return w.found;
}

/// `x == <non-None literal>` / `x != <non-None literal>` when `x` is provably
/// always `None` (static type `.none` or optional of void/none). In Python,
/// `None` is never equal to a str, int, float, bool, or bytes literal.
fn decideNoneEqLit(cond: *const Node, body: []const *Node, ctx: anytype, comptime paramTy: anytype) ?bool {
    if (cond.kind != .binary_op) return null;
    const b = cond.data.binary_op;
    if (b.op != .eq and b.op != .neq) return null;
    const is_lit = struct {
        fn f(n: *const Node) bool {
            return switch (n.kind) {
                .string_literal, .int_literal, .float_literal, .bool_literal, .ellipsis_literal => true,
                else => false,
            };
        }
    }.f;
    const subject: *const Node = if (is_lit(b.right)) b.left else if (is_lit(b.left)) b.right else return null;
    const ty: *const types.Type = blk: {
        if (paramExprType(subject, body, ctx, paramTy)) |t| break :blk t;
        if (subject.kind == .member and comptime @hasDecl(@TypeOf(ctx), "memberType")) {
            const mt = subject.data.member;
            if (paramExprType(mt.target, body, ctx, paramTy)) |tt| {
                if (ctx.memberType(tt, mt.name)) |ft| break :blk ft;
            }
        }
        return null;
    };
    const always_none = ty.kind == .none or (ty.kind == .optional and (ty.elem == null or ty.elem.?.kind == .void or ty.elem.?.kind == .none));
    if (!always_none) return null;
    return b.op == .neq;
}

/// El valor que tiene siempre `cond` en esta especialización, o null si
/// depende de la ejecución. `param_ty` da el tipo de un parámetro (null si el
/// nombre no es un parámetro); `body` es el cuerpo de la función.
pub fn decide(cond: *const Node, body: []const *Node, ctx: anytype, comptime paramTy: anytype) ?bool {
    // `a and b` / `a or b`: decidido si lo decide una parte (un falso en un
    // `and`, un cierto en un `or`) o las dos.
    if (cond.kind == .binary_op and (cond.data.binary_op.op == .logic_and or cond.data.binary_op.op == .logic_or)) {
        const is_and = cond.data.binary_op.op == .logic_and;
        const l = decide(cond.data.binary_op.left, body, ctx, paramTy);
        const r = decide(cond.data.binary_op.right, body, ctx, paramTy);
        if (is_and) {
            if (l == false or r == false) return false;
            if (l == true and r == true) return true;
        } else {
            if (l == true or r == true) return true;
            if (l == false and r == false) return false;
        }
        return null;
    }
    if (cond.kind == .unary_op and cond.data.unary_op.op == .not) {
        if (decide(cond.data.unary_op.operand, body, ctx, paramTy)) |v| return !v;
        return null;
    }
    // `__zy_static_bytes(p)` (stdlib/re.py): true when the parameter is
    // bytes for the compiler; a value of no fixed type is false.
    if (cond.kind == .call and cond.data.call.callee.kind == .identifier and
        std.mem.eql(u8, cond.data.call.callee.data.identifier.name, "__zy_static_bytes") and cond.data.call.args.len == 1)
    {
        const a = cond.data.call.args[0];
        if (a.kind != .identifier) return false;
        const ty: *const types.Type = paramTy(ctx, a.data.identifier.name) orelse return false;
        return ty.kind == .bytes;
    }
    if (decideIsinstance(cond, body, ctx, paramTy)) |v| return v;
    if (decideTypeName(cond, body, ctx, paramTy)) |v| return v;
    if (decideSameType(cond, body, ctx, paramTy)) |v| return v;
    if (decideNoneEqLit(cond, body, ctx, paramTy)) |v| return v;
    // A value that is always None here is false (`prefixes or ()`), and an
    // unmutated `**kwargs` collector that no call ever populates is always empty (`not kw`).
    if (cond.kind == .identifier) {
        if (paramExprType(cond, body, ctx, paramTy)) |t| {
            if (t.kind == .none or (t.kind == .optional and (t.elem == null or t.elem.?.kind == .void or t.elem.?.kind == .none))) return false;
        }
        if (comptime @hasDecl(@TypeOf(ctx), "emptyKwarg")) {
            const nm = cond.data.identifier.name;
            if (ctx.emptyKwarg(nm) and !binds(body, nm) and !mutatesDict(body, nm)) return false;
        }
    }
    // `x is NotImplemented` / `x is Ellipsis`: decided by `x`'s type, as
    // the test with None below.
    if (singletonIsTest(cond)) |st| {
        const ty: *const types.Type = paramTy(ctx, st.name) orelse return null;
        const is: bool = if (ty.kind == st.kind) true else switch (ty.kind) {
            .optional, .unknown, .dynamic => return null,
            else => false,
        };
        if (!@hasDecl(@TypeOf(ctx), "flow_typed") and binds(body, st.name)) return null;
        return if (st.true_means_is) is else !is;
    }
    const t = noneTest(cond) orelse return null;
    const ty: *const types.Type = paramTy(ctx, t.name) orelse return null;
    const is_none: bool = switch (ty.kind) {
        .none => true,
        .optional, .unknown, .dynamic => return null,
        else => false,
    };
    if (!@hasDecl(@TypeOf(ctx), "flow_typed") and binds(body, t.name)) return null;
    return if (t.true_means_none) is_none else !is_none;
}

/// Las variables con que desugar.zig guarda el sujeto de un `match`.
pub const match_prefix = "__zy_match";

pub fn isMatchSubject(name: []const u8) bool {
    return std.mem.startsWith(u8, name, match_prefix);
}

/// `a and b` con `a` siempre falso, o `a or b` con `a` siempre cierto: `b`
/// no se evalúa nunca en esta especialización, y no tiene por qué tener tipo
/// (`isinstance(v, list) and v[0] == 1` con `v` un int). Devuelve el valor
/// de la expresión, o null si hay que mirar `b`.
pub fn shortCircuit(node: *const Node, body: []const *Node, ctx: anytype, comptime paramTy: anytype) ?bool {
    if (node.kind != .binary_op) return null;
    const b = node.data.binary_op;
    if (b.op != .logic_and and b.op != .logic_or) return null;
    const l = decide(b.left, body, ctx, paramTy) orelse return null;
    if (b.op == .logic_and and !l) return false;
    if (b.op == .logic_or and l) return true;
    return null;
}

/// ¿Devuelve el cuerpo `None` de forma explícita (`return None` o un
/// `return` sin valor)? En el `__next__` de un iterador eso es el fin de la
/// iteración (la convención de Zython anterior a `StopIteration`); sin ese
/// `return`, un `None` que salga de `__next__` es un elemento más.
pub fn returnsNoneLiteral(body: []const *Node) bool {
    const W = struct {
        found: bool = false,
        fn visit(w: *@This(), n: *Node) void {
            if (w.found) return;
            switch (n.kind) {
                .return_stmt => {
                    const v = n.data.return_stmt.value;
                    if (v == null or v.?.kind == .none_literal) w.found = true;
                    return;
                },
                .function_def, .class_def, .lambda_expr => return,
                else => {},
            }
            ast.forEachChild(n, w, visit);
        }
    };
    var w = W{};
    for (body) |st| w.visit(st);
    return w.found;
}
