// ---- runtime/04_iterables_and_functional.zig ----
// ---- Functional builtins (Fase 0) ----
// Generic truthiness over any runtime value, mirroring Python's bool().
// Structural equality (Python `==`) for containers and tuples: same kind,
// same size, and equal elements, compared recursively.
fn __zy_isContainer(comptime __ZT: type) bool {
    return switch (@typeInfo(__ZT)) {
        // (A generator may have a variable called `items`: not a container.)
        .@"struct" => @hasField(__ZT, "items") and !__zy_isGenerator(__ZT),
        else => false,
    };
}

fn __zy_deep_eq(a: anytype, b: anytype) bool {
    // (Two objects of a class with `__eq__`: by its bridge, on the objects.)
    if (comptime __zy_isObjPtr(@TypeOf(a)) and @TypeOf(a) == @TypeOf(b) and @hasDecl(@typeInfo(@TypeOf(a)).pointer.child, "__zy_eq_m") and __zy_by_ptr(@typeInfo(@TypeOf(a)).pointer.child, "__zy_eq_m")) return a.__zy_eq_m(b);
    // (Two objects of a class without `__eq__`, `object()` among them: the
    // same object, as Python's default `==` is.)
    if (comptime __zy_isObjPtr(@TypeOf(a)) and @TypeOf(a) == @TypeOf(b) and @hasDecl(@typeInfo(@TypeOf(a)).pointer.child, "__zy_pyname") and
        !__zy_isContainer(@typeInfo(@TypeOf(a)).pointer.child) and !@hasDecl(@typeInfo(@TypeOf(a)).pointer.child, "__zy_eq_m")) return a == b;
    if (comptime __zy_isObjPtr(@TypeOf(a))) return __zy_deep_eq(a.*, b);
    const __ZA = @TypeOf(a);
    const __ZB = @TypeOf(b);
    // Bytes against a number or a bool: never equal (Python compares them
    // without error).
    if (comptime (__ZA == ZyBytes and (__ZB == bool or __ZB == ZyInt or __ZB == f64 or @typeInfo(__ZB) == .int or @typeInfo(__ZB) == .comptime_int)) or
        (__ZB == ZyBytes and (__ZA == bool or __ZA == ZyInt or __ZA == f64 or @typeInfo(__ZA) == .int or @typeInfo(__ZA) == .comptime_int))) return false;
    // A view of a dict against anything: as a set (keys, items), or itself
    // (values).
    if (comptime @typeInfo(__ZA) == .@"struct" and @hasDecl(__ZA, "__zy_dictview")) return a.eqAny(b);
    if (comptime @typeInfo(__ZB) == .@"struct" and @hasDecl(__ZB, "__zy_dictview")) return b.eqAny(a);
    if (comptime __ZA == __ZB and @typeInfo(__ZA) == .@"struct" and @hasDecl(__ZA, "__zy_eq_m")) return a.__zy_eq_m(b);
    if (comptime __ZA == @TypeOf(null) or __ZB == @TypeOf(null)) {
        if (comptime __ZA == @TypeOf(null) and __ZB == @TypeOf(null)) return true;
        if (comptime @typeInfo(__ZA) == .optional) return a == null;
        if (comptime @typeInfo(__ZB) == .optional) return b == null;
        return false;
    }
    // An optional value (a field that may hold None): its payload, None
    // only equal to None.
    if (comptime @typeInfo(__ZA) == .optional) {
        if (a) |x| return __zy_deep_eq(x, b);
        if (comptime @typeInfo(__ZB) == .optional) return b == null;
        if (comptime __ZB == ZyAny) return b == .none;
        return false;
    }
    if (comptime @typeInfo(__ZB) == .optional) return __zy_deep_eq(b, a);
    if (__ZA == ZyInt and __ZB == ZyInt) return a.eq(b);
    if (comptime __ZA == ZyBytes and __ZB == ZyBytes) return std.mem.eql(u8, a.data, b.data);
    if (comptime __ZA == ZySlice and __ZB == ZySlice) return std.meta.eql(a, b);
    if (__ZA == ZyAny or __ZB == ZyAny) return ZyAny.from(a).eql(ZyAny.from(b));
    if (comptime isStringType(__ZA) and isStringType(__ZB)) return std.mem.eql(u8, a, b);
    if (comptime isStringType(__ZA) != isStringType(__ZB)) return false;
    // Una tupla de longitud variable contra una tupla de Zig: elemento a
    // elemento.
    if (comptime __zy_isContainer(__ZA) and @hasField(__ZA, "is_tuple") and @typeInfo(__ZB) == .@"struct" and @typeInfo(__ZB).@"struct".is_tuple) {
        if (!a.is_tuple or a.items.items.len != @typeInfo(__ZB).@"struct".fields.len) return false;
        inline for (@typeInfo(__ZB).@"struct".fields, 0..) |f, i| {
            _ = f;
            if (!__zy_deep_eq(a.items.items[i], b[i])) return false;
        }
        return true;
    }
    if (comptime __zy_isContainer(__ZB) and @hasField(__ZB, "is_tuple") and @typeInfo(__ZA) == .@"struct" and @typeInfo(__ZA).@"struct".is_tuple) return __zy_deep_eq(b, a);
    if (comptime __zy_isContainer(__ZA) != __zy_isContainer(__ZB)) return false;
    if (comptime __zy_isContainer(__ZA) and @hasDecl(__ZA, "popitem") != @hasDecl(__ZB, "popitem")) return false;
    if (comptime __zy_isContainer(__ZA) and @hasDecl(__ZA, "popitem")) {
        // Two Counters: a missing count is zero (`Counter(a=1) ==
        // Counter(a=1, b=0)`).
        if (a.hidx.mode == __ZyDictMode.counter and b.hidx.mode == __ZyDictMode.counter) return a.ctrLe(b, true) and b.ctrLe(a, true);
        // Dicts: equal when they hold the same key/value pairs (for two
        // OrderedDicts, in the same order, matching CPython).
        if (@constCast(&a).len() != @constCast(&b).len()) return false;
        if (a.hidx.mode == __ZyDictMode.ordered and b.hidx.mode == __ZyDictMode.ordered) {
            var ia = a.iter();
            var ib = b.iter();
            while (ia.next()) |ea| {
                const eb = ib.next() orelse return false;
                if (!__zy_deep_eq(ea.key, eb.key) or !__zy_deep_eq(ea.value, eb.value)) return false;
            }
            return ib.next() == null;
        }
        var ia = a.iter();
        while (ia.next()) |e| {
            const other = @constCast(&b).get(e.key) orelse return false;
            if (!__zy_deep_eq(e.value, other)) return false;
        }
        return true;
    }
    if (comptime __zy_isContainer(__ZA) and @hasDecl(__ZA, "discard") != @hasDecl(__ZB, "discard")) return false;
    if (comptime __zy_isContainer(__ZA) and @hasDecl(__ZA, "discard")) {
        if (a.items.items.len != b.items.items.len) return false;
        // Elements of different types (a dynamic set and an int one): each
        // one looked up by value.
        if (comptime @TypeOf(a.items.items[0]) != @TypeOf(b.items.items[0])) {
            for (a.items.items) |e| {
                var found = false;
                for (b.items.items) |f| if (__zy_deep_eq(e, f)) {
                    found = true;
                    break;
                };
                if (!found) return false;
            }
            return true;
        }
        for (a.items.items) |e| {
            if (!@constCast(&b).contains(e)) return false;
        }
        return true;
    }
    if (comptime __zy_isContainer(__ZA) and @hasDecl(__ZA, "append") != @hasDecl(__ZB, "append")) return false;
    if (comptime __zy_isContainer(__ZA) and @hasDecl(__ZA, "append")) {
        if (comptime @hasField(__ZA, "is_tuple") and @hasField(__ZB, "is_tuple")) {
            if (a.is_tuple != b.is_tuple) return false;
            // (A deque equals only a deque.)
            if (a.is_deque != b.is_deque) return false;
        }
        if (a.items.items.len != b.items.items.len) return false;
        for (a.items.items, b.items.items) |x, y| {
            if (!__zy_deep_eq(x, y)) return false;
        }
        return true;
    }
    const __ZIA = @typeInfo(__ZA);
    if (comptime __ZIA == .@"struct" and __ZIA.@"struct".is_tuple) {
        const __ZIB = @typeInfo(__ZB);
        if (comptime !(__ZIB == .@"struct" and __ZIB.@"struct".is_tuple)) return false;
        if (comptime __ZIA.@"struct".fields.len != __ZIB.@"struct".fields.len) return false;
        inline for (__ZIA.@"struct".fields, 0..) |f, i| {
            _ = f;
            if (!__zy_deep_eq(a[i], b[i])) return false;
        }
        return true;
    }
    // Numbers and everything else compare by value (a float operand makes
    // both sides f64, as Python's numeric tower does).
    const num = struct {
        fn f(comptime T: type) bool {
            return T == ZyInt or T == bool or switch (@typeInfo(T)) {
                .int, .comptime_int, .float, .comptime_float => true,
                else => false,
            };
        }
    }.f;
    // A number and something else: not equal.
    if (comptime num(__ZA) != num(__ZB)) return false;
    if (comptime __ZA == f64 or __ZB == f64 or __ZA == f32 or __ZB == f32) return __zy_num_order(a, b) == .eq;
    if (__ZA == ZyInt or __ZB == ZyInt) return __zy_zint(a).eq(__zy_zint(b));
    // An optional: what it holds; empty, None, which only None equals (two
    // empty optionals: `operator.is_(None, None)`).
    if (comptime @typeInfo(__ZA) == .optional) return if (a) |v| __zy_deep_eq(v, b) else (if (comptime @typeInfo(__ZB) == .optional) b == null else false);
    if (comptime @typeInfo(__ZB) == .optional) return if (b) |v| __zy_deep_eq(a, v) else false;
    // Values of other types are not equal; a runtime object by value (an
    // exception class) is equal to one with the same fields.
    if (comptime __ZA != __ZB) return false;
    if (comptime @typeInfo(__ZA) == .@"struct" or @typeInfo(__ZA) == .@"union") return std.meta.eql(a, b);
    return a == b;
}

fn __zy_isExcValLike(comptime T: type) bool {
    return T == __ZyExcVal or T == ?__ZyExcVal or T == ZyAny;
}
/// What an exception value (typed, optional or dynamic) is, for `is`: None,
/// a built-in exception (by `uid`), an object of the program (an exception
/// of one of its classes too), or another value.
const __ZyExcView = union(enum) { none, uid: u32, obj: *anyopaque, other };
fn __zy_excval_view(x: anytype) __ZyExcView {
    const T = @TypeOf(x);
    if (comptime T == ?__ZyExcVal) return if (x) |e| __zy_excval_view(e) else .none;
    if (comptime T == __ZyExcVal) return if (x.obj) |o| .{ .obj = o } else .{ .uid = x.uid };
    if (x == .none) return .none;
    if (x == .obj and x.obj.vt == __zy_obj_vt(__ZyExcVal)) return __zy_excval_view(@as(*__ZyExcVal, @ptrCast(@alignCast(x.obj.ptr))).*);
    if (x == .obj) return .{ .obj = x.obj.ptr };
    return .other;
}
fn __zy_excview_same(a: __ZyExcView, b: __ZyExcView) bool {
    return switch (a) {
        .none => b == .none,
        .uid => |u| b == .uid and u != 0 and b.uid == u,
        .obj => |p| b == .obj and b.obj == p,
        .other => false,
    };
}

// Python `is`: identity. Containers and strings compare their backing
// storage; immutable scalars compare by value.
fn __zy_identity(a: anytype, b: anytype) bool {
    const __ZA = @TypeOf(a);
    const __ZB = @TypeOf(b);
    // `x is None` con `x` opcional: es preguntar si está vacío. Va antes de
    // la comparación de tipos, que si no daría falso siempre.
    // An optional dynamic value is None too when it holds a dynamic None.
    // What a function without a value gives (`print() is None`).
    if (comptime (__ZA == void and __ZB == @TypeOf(null)) or (__ZB == void and __ZA == @TypeOf(null))) return true;
    if (comptime __ZB == @TypeOf(null) and __ZA == ?ZyAny) return a == null or a.? == .none;
    if (comptime __ZA == @TypeOf(null) and __ZB == ?ZyAny) return b == null or b.? == .none;
    if (comptime __ZB == @TypeOf(null) and @typeInfo(__ZA) == .optional) return a == null;
    if (comptime __ZA == @TypeOf(null) and @typeInfo(__ZB) == .optional) return b == null;
    // Un valor dinámico es None si guarda None.
    if (comptime __ZA == ZyAny and __ZB == @TypeOf(null)) return a == .none;
    if (comptime __ZB == ZyAny and __ZA == @TypeOf(null)) return b == .none;
    // An exception class (one object per class): by which class it is.
    if (comptime __ZA == __ZyExcClass or __ZB == __ZyExcClass) return ZyAny.eql(ZyAny.from(a), ZyAny.from(b));
    // `x is False` / `x is True`: only the bools are those objects.
    if (comptime __ZA == ZyAny and __ZB == bool) return a == .boolean and a.boolean == b;
    if (comptime __ZB == ZyAny and __ZA == bool) return b == .boolean and b.boolean == a;
    // An exception value (typed or optional) against another, or a dynamic
    // value holding one: the same raised object; None only None.
    if (comptime __zy_isExcValLike(__ZA) and __zy_isExcValLike(__ZB) and !(__ZA == ZyAny and __ZB == ZyAny)) {
        return __zy_excview_same(__zy_excval_view(a), __zy_excval_view(b));
    }
    if (comptime __ZA == ZyAny and __ZB == ZyAny) {
        // A built-in function or type as a value is one object per name.
        if (a == .obj and b == .obj and a.obj.vt == __zy_obj_vt(__ZyBuiltinFn) and b.obj.vt == a.obj.vt)
            return std.mem.eql(u8, @as(*__ZyBuiltinFn, @ptrCast(@alignCast(a.obj.ptr))).name, @as(*__ZyBuiltinFn, @ptrCast(@alignCast(b.obj.ptr))).name);
        // Two exception values: the same raised object.
        if ((a == .obj and a.obj.vt == __zy_obj_vt(__ZyExcVal)) or (b == .obj and b.obj.vt == __zy_obj_vt(__ZyExcVal)))
            return __zy_excview_same(__zy_excval_view(a), __zy_excval_view(b));
        // Two containers are the same if they share their storage (held as
        // dynamic values or by reference, `__zy_view_vt`).
        if (a.storageOf()) |sa| return if (b.storageOf()) |sb| sa == sb else false;
        if (b.storageOf() != null) return false;
        if (a == .obj or b == .obj) return a == .obj and b == .obj and a.obj.ptr == b.obj.ptr;
        // `0 is False`: different objects though equal.
        if ((a == .boolean) != (b == .boolean)) return false;
        return ZyAny.eql(a, b);
    }
    if (comptime __ZA == @TypeOf(null) or __ZB == @TypeOf(null)) return __ZA == __ZB;
    // A function value (`ZyFn`) and a dynamic value holding one.
    if (comptime __ZA == ZyAny and @typeInfo(__ZB) == .@"enum" and @hasDecl(__ZB, "__zy_dyncall"))
        return a == .obj and a.obj.vt == __zy_obj_vt(__ZB) and @as(*__ZB, @ptrCast(@alignCast(a.obj.ptr))).* == b;
    if (comptime __ZB == ZyAny and @typeInfo(__ZA) == .@"enum" and @hasDecl(__ZA, "__zy_dyncall"))
        return b == .obj and b.obj.vt == __zy_obj_vt(__ZA) and @as(*__ZA, @ptrCast(@alignCast(b.obj.ptr))).* == a;
    // A dynamic value against an object: the same object if it holds it.
    if (comptime __ZA == ZyAny and __zy_isObjPtr(__ZB)) return a == .obj and a.obj.ptr == @as(*anyopaque, @ptrCast(@constCast(b)));
    if (comptime __ZB == ZyAny and __zy_isObjPtr(__ZA)) return b == .obj and b.obj.ptr == @as(*anyopaque, @ptrCast(@constCast(a)));
    if (comptime __ZA == ZyAny and @typeInfo(__ZB) == .optional) return if (b) |bv| __zy_identity(a, bv) else a == .none;
    if (comptime __ZB == ZyAny and @typeInfo(__ZA) == .optional) return if (a) |av| __zy_identity(av, b) else b == .none;
    if (comptime isStringType(__ZA) and isStringType(__ZB)) return a.ptr == b.ptr and a.len == b.len;
    // An iterator is its shared position.
    if (comptime __zy_isPosIter(__ZA) and __zy_isPosIter(__ZB)) return __ZA == __ZB and a.pos == b.pos;
    if (comptime __ZA == ZyAny and __zy_isPosIter(__ZB))
        return a == .obj and a.obj.vt == __zy_obj_vt(__ZB) and @as(*__ZB, @ptrCast(@alignCast(a.obj.ptr))).pos == b.pos;
    if (comptime __ZB == ZyAny and __zy_isPosIter(__ZA))
        return b == .obj and b.obj.vt == __zy_obj_vt(__ZA) and @as(*__ZA, @ptrCast(@alignCast(b.obj.ptr))).pos == a.pos;
    // A dynamic value against a typed container: the same storage.
    if (comptime __ZA == ZyAny and __zy_isContainer(__ZB) and @typeInfo(@FieldType(__ZB, "items")) == .pointer) return a.storageOf() == @intFromPtr(b.items);
    if (comptime __ZB == ZyAny and __zy_isContainer(__ZA) and @typeInfo(@FieldType(__ZA, "items")) == .pointer) return b.storageOf() == @intFromPtr(a.items);
    if (comptime __zy_isContainer(__ZA) and __zy_isContainer(__ZB)) {
        // Same storage object = same Python object.
        if (comptime __ZA != __ZB) return false;
        return a.items == b.items;
    }
    // Una instancia es un puntero al objeto: `a is b` es comparar punteros,
    // que es justo lo que Python entiende por identidad. Un campo opcional
    // (`?*Obj`) se desenvuelve antes: `x is None` es `x == null`, y
    // comparar uno opcional con uno que no lo es compara los objetos.
    if (comptime @typeInfo(__ZA) == .optional and __zy_isObjPtr(@typeInfo(__ZA).optional.child)) {
        if (comptime __ZB == @TypeOf(null)) return a == null;
        if (a) |av| return __zy_identity(av, b) else return false;
    }
    if (comptime @typeInfo(__ZB) == .optional and __zy_isObjPtr(@typeInfo(__ZB).optional.child)) {
        if (comptime __ZA == @TypeOf(null)) return b == null;
        if (b) |bv| return __zy_identity(a, bv) else return false;
    }
    if (comptime __zy_isObjPtr(__ZA) or __zy_isObjPtr(__ZB)) {
        if (comptime __ZA != __ZB) return false;
        return a == b;
    }
    // `NotImplemented` is one object: only itself is it (or a dynamic value
    // holding it).
    if (comptime (__ZA == __ZyNotImplemented and __ZB == ZyAny) or (__ZB == __ZyNotImplemented and __ZA == ZyAny)) {
        const d: ZyAny = if (comptime __ZA == ZyAny) a else b;
        return d == .obj and d.obj.ptr == @as(*anyopaque, @ptrCast(&__zy_notimpl_cell));
    }
    // (One that may be None, `r = check(o)`: what it holds, below.)
    if (comptime (__ZA == __ZyNotImplemented or __ZB == __ZyNotImplemented) and @typeInfo(__ZA) != .optional and @typeInfo(__ZB) != .optional) return __ZA == __ZB;
    // An optional value (`?bool`, `?ZyInt`): what it holds; None is only None.
    if (comptime @typeInfo(__ZA) == .optional or @typeInfo(__ZB) == .optional) {
        if (comptime @typeInfo(__ZA) == .optional and @typeInfo(__ZB) == .optional) {
            if (a == null or b == null) return a == null and b == null;
            return __zy_identity(a.?, b.?);
        }
        if (comptime @typeInfo(__ZA) == .optional) return if (a) |av| __zy_identity(av, b) else false;
        return if (b) |bv| __zy_identity(a, bv) else false;
    }
    // `1 is True`, `0 is False`, `1 is 1.0`: numbers of two types are two
    // objects, though equal (a bool is only itself).
    if (comptime __zy_num_kind(__ZA) != 0 and __zy_num_kind(__ZB) != 0 and __zy_num_kind(__ZA) != __zy_num_kind(__ZB)) return false;
    return __zy_deep_eq(a, b);
}
/// The Python type of a number of type `T` (an optional one, of what it
/// holds): 'b' bool, 'i' int, 'f' float; 0 for anything else.
fn __zy_num_kind(comptime T: type) u8 {
    const C = if (@typeInfo(T) == .optional) @typeInfo(T).optional.child else T;
    if (C == bool) return 'b';
    if (C == ZyInt or @typeInfo(C) == .int or @typeInfo(C) == .comptime_int) return 'i';
    if (@typeInfo(C) == .float or @typeInfo(C) == .comptime_float) return 'f';
    return 0;
}

/// Una instancia dentro de un valor dinámico: el puntero y la tabla de su
/// clase (nombre, ancestros, cómo imprimirse y compararse). Una tabla por
/// clase, creada al compilar.
const __ZyObjVT = struct {
    typename: []const u8,
    /// An object standing on another's storage that is not that object
    /// (`o.__dict__`): its `id` is not the other's.
    own_id: bool = false,
    /// A class of a module standing for a C module: the name CPython's
    /// messages give a C type (`decimal.Decimal`); null: its own name.
    tp_name: ?[]const u8 = null,
    mro: []const []const u8,
    /// A class of the program: its `__mro__` (C3), as type objects' names.
    py_mro: []const []const u8 = &.{},
    /// Its methods and properties by name (`hasattr`).
    meths: []const []const u8 = &.{},
    /// Its class variables by name (`dir()` of a dynamic value).
    cvars: []const []const u8 = &.{},
    /// A class of the program: its docstring (`C.__doc__`, its own).
    doc: ?[]const u8 = null,
    /// The setter and the deleter of its class's properties by name
    /// (`__zy_setprop_try` / `__zy_delprop_try`): `setattr`/`delattr` by a
    /// name known when the program runs on a value of no fixed type.
    setprop: ?*const fn (*anyopaque, []const u8, ZyAny) __zy_RErr!bool = null,
    /// A generator held as a dynamic value: the StopIteration that ends it,
    /// with what it returned (`__zy_gen_stop`).
    gen_stop: ?*const fn (*anyopaque) __zy_RErr = null,
    /// A task or a coroutine held as a dynamic value: `await` on it (its
    /// result, or what it raised).
    await_fn: ?*const fn (*anyopaque) __zy_RErr!ZyAny = null,
    /// A dict's keys or items view held as a dynamic value: its items as a
    /// set (`d.keys() == {"a"}` compares as sets, as Python's views do).
    as_set: ?*const fn (*anyopaque) ZyAny = null,
    delprop: ?*const fn (*anyopaque, []const u8) __zy_RErr!bool = null,
    /// The reflected and comparison dunders its class defines itself, not
    /// inherited (`__zy_own_dunders`): an object of a subclass that defines
    /// the reflected one goes first in `a op b` (`ZyAny.rightFirst`).
    own: []const []const u8 = &.{},
    str: *const fn (*anyopaque, *__ZyBuf) void,
    repr: *const fn (*anyopaque, *__ZyBuf) void,
    eq: *const fn (*anyopaque, *anyopaque) bool,
    // Reflexión por nombre (`getattr`/`setattr`/`vars` sobre un dinámico).
    getattr: *const fn (*anyopaque, []const u8) ?ZyAny,
    /// A property read by name whose getter may raise: what it raises is
    /// the read's (`__zy_getattr_try`); null when no property has the name.
    getprop_try: ?*const fn (*anyopaque, []const u8) __zy_RErr!?ZyAny = null,
    setattr: *const fn (*anyopaque, []const u8, ZyAny) bool,
    vars: *const fn (*anyopaque) ZyDict([]const u8, ZyAny),
    /// Llamar a un método por nombre (`x.m(*args, **kwargs)`): solo lo
    /// tienen los objetos que no son clases del programa (los de una
    /// extensión de C, rt_capi.zig).
    call: ?*const fn (*anyopaque, []const u8, ZyAny, ZyAny) __zy_RErr!ZyAny = null,
    /// Zero-allocation positional fast path for compiled callables (closures,
    /// lambdas, ZyFn) called without keyword arguments: skips ZyList boxing,
    /// handle allocation, and `__zy_bind_rt`.
    call_fast: ?*const fn (*anyopaque, []const ZyAny) __zy_RErr!ZyAny = null,
    /// Operadores, `len`, `x[k]` y recorrido de esos mismos objetos.
    binop: ?*const fn (ZyAny, ZyAny, u8) __zy_RErr!?ZyAny = null,
    /// (What `__len__` raises, or gives that is no integer, comes out.)
    len: ?*const fn (*anyopaque) __zy_RErr!i64 = null,
    getitem: ?*const fn (*anyopaque, ZyAny) __zy_RErr!ZyAny = null,
    setitem: ?*const fn (*anyopaque, ZyAny, ZyAny) __zy_RErr!void = null,
    delitem: ?*const fn (*anyopaque, ZyAny) __zy_RErr!void = null,
    /// `obj(args)`: its `__call__` (classes.zig `emitItemBridge`).
    callobj: ?*const fn (*anyopaque, []const ZyAny, ZyAny) __zy_RErr!ZyAny = null,
    iter: ?*const fn (*anyopaque) []const ZyAny = null,
    /// The next item of an iterator (a generator, an iterator object), or
    /// null at its end: gone through step by step, as it may never end
    /// (`__ZyAnyIter`).
    step: ?*const fn (*anyopaque) __zy_RErr!?ZyAny = null,
    /// `int(obj)`: its `__int__`.
    toint: ?*const fn (*anyopaque) ZyInt = null,
    /// A `math` array held as a dynamic value: its items as nested lists
    /// (`a.tolist()`), for what makes an array of it again (`math.stack` of
    /// a list of any type, `__zy_arr_from_any`).
    nd_list: ?*const fn (*anyopaque) ZyAny = null,
    /// `hash(obj)`: its class's `__hash__`; `unhashable`: its class defines
    /// `__eq__` and no `__hash__` (Python's `__hash__ = None`).
    hash: ?*const fn (*anyopaque) ZyInt = null,
    unhashable: bool = false,
    /// Free an object of a class of the program held as a value of no fixed
    /// type, whose only owner let it go (a field of no fixed type that owns
    /// it, TODO §7.2): `__zy_free_value` on it.
    free: ?*const fn (*anyopaque) void = null,
    /// An exception class of the program: its id (`raise v` with `v` an
    /// object of it held as a dynamic value, `__zy_raise_dyn`); else 0.
    exc_id: u32 = 0,
    /// `bool(obj)`: its `__bool__` (else its length, else true).
    truth: ?*const fn (*anyopaque) __zy_RErr!bool = null,
    /// `copy.copy(obj)` / `copy.deepcopy(obj)` (`deep`) of an object of a
    /// class of the program held as a dynamic value: a new object.
    copy: ?*const fn (*anyopaque, bool) ZyAny = null,
    /// An object of a class of the program (its type object is its class,
    /// by this table: `__zy_type_of_any`).
    program_class: bool = false,
    /// Its objects have no `__dict__` (`__slots__` all along its MRO).
    no_dict: bool = false,
    /// A class of the program: what it holds itself under a name, not what
    /// it inherits (`__zy_classown`: its class variables and functions). One
    /// level of the lookup along its MRO (rt_rtclass.zig `__zy_vt_lookup`).
    classown: ?*const fn ([]const u8) ?ZyAny = null,
    /// A class of the program that a store by a name known only when it runs
    /// may reach (`setattr(C, name, v)`): the store into the variable it
    /// declares under that name (`__zy_classset`; false: none).
    classset: ?*const fn ([]const u8, ZyAny) bool = null,
    /// The tables of the classes of the program after it in its MRO, in
    /// order (`__zy_mro_vts`).
    mro_vts: []const *const __ZyObjVT = &.{},
    /// The program's own names of the classes of its MRO, the class first
    /// (`__zy_mro_keys`): which class's method a call by name runs.
    keys: []const []const u8 = &.{},
    /// A class of the program: its namespace when the program runs, made on
    /// the first store of a name it does not declare (`C.x = v`,
    /// `setattr(C, ...)`), the same dict as a class made at run time keeps
    /// (rt_rtclass.zig `__zy_class_setattr`).
    ns: ?*?*ZyDict(ZyAny, ZyAny) = null,
    /// Per-class mutation generation counter incremented on any runtime class
    /// attribute mutation or deletion (`C.attr = ...`, `del C.attr`, `setattr`,
    /// `delattr`). Enables a 1-instruction fast-path guard on mutated classes.
    mut_ver: ?*u64 = null,
    /// A function (a def or lambda as a value, a class's function): found in
    /// a class, it binds to the object it is looked up through.
    function: bool = false,
    /// A typed container held by reference (`__zy_view_vt`).
    view: ?*const __ZyViewOps = null,
    /// The MRO of the class's metaclass, when it has one other than `type`
    /// (`__zy_meta_mro`): what the class itself is an instance of.
    meta: []const []const u8 = &.{},
    /// The table of the objects of a class made at run time: its
    /// `__ZyRtClass` (rt_rtclass.zig).
    rt: ?*anyopaque = null,
    /// An object of a subclass of a built-in type (`int`, `str`, `list`...):
    /// the value of that type it is, which code that takes the built-in
    /// type gets (`__zy_dyn_as`) and what its class does not redefine acts
    /// on.
    value: ?*const fn (*anyopaque) ZyAny = null,
    /// `iter(obj)` of an iterable that is not its own iterator: the iterator
    /// its `__iter__` gives, gone through step by step (`for`, `iter()`,
    /// `next()`): it may never end, and what it does runs as it goes.
    iterobj: ?*const fn (*anyopaque) __zy_RErr!ZyAny = null,
    fn isa(vt: *const __ZyObjVT, name: []const u8) bool {
        for (vt.mro) |m| if (std.mem.eql(u8, m, name)) return true;
        return false;
    }
};
const __ZyObj = struct {
    ptr: *anyopaque,
    vt: *const __ZyObjVT,
    fn of(p: anytype) __ZyObj {
        const P = @typeInfo(@TypeOf(p)).pointer.child;
        return .{ .ptr = @ptrCast(@constCast(p)), .vt = __zy_obj_vt(P) };
    }
};
/// `x[k]` sobre un dinámico, capturable: IndexError, KeyError o lo que
/// lance el objeto.
/// The slice object a dynamic key holds (`xs[s]`, `xs[s] = v` with `s` a
/// `slice(...)`), or null.
fn __zy_slice_key(k: ZyAny) ?ZySlice {
    if (k == .obj and k.obj.vt == __zy_obj_vt(ZySlice)) return @as(*ZySlice, @ptrCast(@alignCast(k.obj.ptr))).*;
    return null;
}
/// `enumerate(g)` of a generator, stepped with it (`for i, x in
/// enumerate(g)`): its items with their count, as they come; closing it
/// closes the generator.
fn __ZyEnumLazy(comptime G: type) type {
    const NR = @typeInfo(@TypeOf(G.next)).@"fn".return_type.?;
    const raises = @typeInfo(NR) == .error_union;
    const Opt = if (raises) @typeInfo(NR).error_union.payload else NR;
    const T = @typeInfo(Opt).optional.child;
    const Pair = struct { ZyInt, T };
    return struct {
        g: G,
        k: i64,
        pub fn next(self: *@This()) (if (raises) __zy_RErr!?Pair else ?Pair) {
            const v = (if (comptime raises) try @constCast(&self.g).next() else @constCast(&self.g).next()) orelse return null;
            defer self.k += 1;
            return .{ ZyInt.fromI64(self.k), v };
        }
        pub fn close(self: *@This()) void {
            if (comptime @hasDecl(G, "close")) @constCast(&self.g).close();
        }
    };
}
fn __zy_enumerate_lazy(g: anytype, start: i64) __ZyEnumLazy(@TypeOf(g)) {
    return .{ .g = g, .k = start };
}
fn __zy_any_getitem_try(x: ZyAny, k: ZyAny) __zy_RErr!ZyAny {
    // A built-in generic type subscripted (`list[int]` evaluated where code
    // runs: an annotation): its `GenericAlias`, as `__class_getitem__` gives.
    if (x == .obj and x.obj.vt == __zy_obj_vt(__ZyClassObj)) {
        const co: *__ZyClassObj = @ptrCast(@alignCast(x.obj.ptr));
        if (co.builtin) for ([_][]const u8{ "list", "dict", "set", "frozenset", "tuple", "type" }) |g| if (std.mem.eql(u8, co.__name__, g)) return __zy_sys___zy_generic_alias(x, k);
    }
    switch (x) {
        .obj => |o| if (o.vt.getitem) |f| return f(o.ptr, k),
        .list, .tuple, .str => if (__zy_slice_key(k)) |s| {
            if (s.step != null and s.step.? == 0) return __zy_raise(__ZY_VALUE_ERROR, "slice step cannot be zero");
            return __zy_any_slice(x, s.start orelse std.math.maxInt(i64), s.stop orelse std.math.minInt(i64), s.step orelse 1);
        },
        else => {},
    }
    switch (x) {
        .obj => |o| if (o.vt.getitem) |f| return f(o.ptr, k),
        .list, .tuple => {
            const xs = x.seq();
            var i = k.asI64();
            const n: i64 = @intCast(xs.len());
            if (i < 0) i += n;
            if (i < 0 or i >= n) return __zy_raise(__ZY_INDEX_ERROR, if (x == .tuple) "tuple index out of range" else "list index out of range");
            return xs.get(i);
        },
        // (A `defaultdict` makes the missing key, a `Counter` gives 0.)
        .dict => return x.asDict().getTry(k),
        else => {},
    }
    return x.index(k);
}
/// The methods of a dynamic container that `ZyAny` has itself (what a call
/// of one of them on a dynamic value emits: `d.update(x)`), by name; null
/// for any other.
fn __zy_any_own_method(s: ZyAny, name: []const u8, a: []const ZyAny) ?ZyAny {
    const eq = std.mem.eql;
    const none = ZyAny.fromNone();
    if (a.len == 0) {
        if (eq(u8, name, "pop") and s != .dict) return s.pop();
        if (eq(u8, name, "clear")) {
            s.clear();
            return none;
        }
        // (Views of the dict, as Python's: `dict_keys([...])`, live.)
        if (eq(u8, name, "keys") and s == .dict) return ZyAny.from(s.asDict().view(.keys));
        if (eq(u8, name, "values") and s == .dict) return ZyAny.from(s.asDict().view(.values));
        if (eq(u8, name, "items") and s == .dict) return ZyAny.from(s.asDict().view(.items));
    } else if (a.len == 1) {
        if (eq(u8, name, "append") and s == .list) {
            s.append(a[0]);
            return none;
        }
        if (eq(u8, name, "add") and s == .set) {
            s.add(a[0]);
            return none;
        }
        if (eq(u8, name, "extend") and s == .list) {
            s.extend(a[0]);
            return none;
        }
        if (eq(u8, name, "update") and (s == .dict or s == .set)) {
            s.update(a[0]);
            return none;
        }
    }
    return null;
}
/// `del x[k]` sobre un dinámico, capturable: IndexError, KeyError o lo que
/// lance el objeto.
fn __zy_any_delitem_try(x: ZyAny, k: ZyAny) __zy_RErr!void {
    switch (x) {
        .obj => |o| if (o.vt.delitem) |f| return f(o.ptr, k),
        .list => if (k == .int or k == .boolean) {
            const xs = x.asList();
            var i = k.asI64();
            const n: i64 = @intCast(xs.len());
            if (i < 0) i += n;
            if (i < 0 or i >= n) return __zy_raise(__ZY_INDEX_ERROR, "list assignment index out of range");
            _ = xs.popAt(i);
            return;
        } else if (__zy_slice_key(k)) |s| {
            return __zy_list_delslice(x.asList(), s.start orelse std.math.maxInt(i64), s.stop orelse std.math.minInt(i64), s.step orelse 1);
        },
        .dict => return x.asDict().deleteTry(try __zy_key_hashed_try(k, "dict key")),
        else => {},
    }
    x.delIndex(k);
}
fn __zy_dyn_builtin_method(x: ZyAny, name: []const u8, a0: []const ZyAny) __zy_RErr!?ZyAny {
    // (A method of the builtin types never changes its arguments: it reads
    // their built-in values; what it stores, or compares with `==`, is the
    // argument itself, `a0`.)
    const a = __zy_builtin_values_all(a0);
    const eq = struct {
        fn f(x1: []const u8, y: []const u8) bool {
            return std.mem.eql(u8, x1, y);
        }
    }.f;
    // `s.translate(table)` on a dynamic str.
    if (comptime __zy_dyn_meth_live("translate")) if (x == .str and eq(name, "translate") and a.len == 1) return ZyAny.from(__zy_str_translate(x.str, a0[0]));
    // `s.encode(enc, errors)` and `b.decode(enc, errors)` on dynamic values.
    if (comptime __zy_dyn_meth_live("encode")) if (x == .str and eq(name, "encode") and a.len <= 2) {
        const enc: []const u8 = if (a.len >= 1 and a[0] == .str) a[0].str else "utf-8";
        const errs: []const u8 = if (a.len >= 2 and a[1] == .str) a[1].str else "strict";
        return ZyAny.from(try __zy_str_encode_full_try(x.str, enc, errs));
    };
    // Its protocol's dunders by name (`s.__iter__()`, `d.__getitem__(k)`;
    // the inherited ones of an object of a subclass of a built-in type):
    // the operations they are.
    const coll = x == .str or x == .list or x == .tuple or x == .dict or x == .set or x.isBytesLike();
    // `d.update()`, `d.update(a=1)` (its keywords put in already,
    // `__zy_dyn_kw_positional`): nothing more.
    if ((x == .dict or x == .set) and a.len == 0 and eq(name, "update")) return ZyAny.fromNone();
    if (coll and a.len == 0 and eq(name, "__iter__")) return ZyAny.from(__zy_iter(ZyAny, x));
    if (coll and a.len == 0 and eq(name, "__len__")) return ZyAny.from(x.len());
    if (coll and a.len == 1 and eq(name, "__contains__")) return ZyAny.from(x.contains(if (x == .str) a[0] else a0[0]));
    if (coll and a.len == 1 and eq(name, "__getitem__")) return try __zy_any_getitem_try(x, a[0]);
    if ((x == .list or x == .dict) and a.len == 2 and eq(name, "__setitem__")) {
        x.setIndex(a0[0], a0[1]);
        return ZyAny.fromNone();
    }
    if ((x == .list or x == .dict) and a.len == 1 and eq(name, "__delitem__")) {
        try __zy_any_delitem_try(x, a[0]);
        return ZyAny.fromNone();
    }
    if (x != .obj and a.len == 0 and eq(name, "__repr__")) return ZyAny.from(__zy_repr(x));
    if (x != .obj and a.len == 0 and eq(name, "__str__")) return ZyAny.from(__zy_str(x));
    if (x != .obj and a.len == 0 and eq(name, "__hash__")) return ZyAny.from(try __zy_hash_any(x));
    if (x.isNumeric()) {
        if (a.len == 0 and eq(name, "__round__")) return __zy_round(x, null);
        if (a.len == 1 and eq(name, "__round__")) return __zy_round(x, a[0]);
        if (a.len == 0 and (eq(name, "__int__") or eq(name, "__trunc__") or (eq(name, "__index__") and x != .float))) return ZyAny.from(x.asZyInt());
        if (a.len == 0 and eq(name, "__float__")) return ZyAny.from(x.asF64());
        if (a.len == 0 and eq(name, "__bool__")) return ZyAny.from(x.truthy());
        if (a.len == 0 and eq(name, "__neg__")) return x.neg();
        if (a.len == 0 and eq(name, "__pos__")) return x.pos();
        if (a.len == 0 and eq(name, "__invert__") and x != .float) return x.invert();
        if (a.len == 0 and eq(name, "__abs__")) return if (ZyAny.order(x, ZyAny.from(ZyInt.fromI64(0))) < 0) x.neg() else x.pos();
        if (a.len == 0 and (eq(name, "__floor__") or eq(name, "__ceil__"))) {
            if (x != .float) return ZyAny.from(x.asZyInt());
            return ZyAny.from(ZyInt.fromI128(@intFromFloat(if (eq(name, "__floor__")) @floor(x.float) else @ceil(x.float))));
        }
    }
    // A method of bytes / bytearray.
    if (try __zy_dyn_bytes_method(x, name, a)) |v| return v;
    switch (x) {
        .list, .tuple => {
            const xs = x.seq();
            if (eq(name, "reverse") and a.len == 0) {
                xs.reverse();
                return ZyAny.fromNone();
            }
            if (comptime __zy_dyn_meth_live("sort")) if (eq(name, "sort") and a.len <= 2) {
                const key: ZyAny = if (a.len >= 1) a[0] else ZyAny.fromNone();
                const rev = a.len >= 2 and a[1].truthy();
                if (key == .none and !rev) {
                    xs.sort();
                    return ZyAny.fromNone();
                }
                // Each item's key, computed once; the items ordered by them
                // (stable, also in reverse).
                const items = xs.items.items;
                const keys = __zy_coll_alloc().alloc(ZyAny, items.len) catch @panic("MemoryError");
                for (items, 0..) |e, i| keys[i] = if (key == .none) e else try __zy_dyn_call_try(key, .{e});
                const idx = __zy_coll_alloc().alloc(usize, items.len) catch @panic("MemoryError");
                for (idx, 0..) |*v, i| v.* = i;
                const Ctx = struct {
                    k: []const ZyAny,
                    rev: bool,
                    fn less(c: @This(), i: usize, j: usize) bool {
                        return if (c.rev) __zy_lt(c.k[j], c.k[i]) else __zy_lt(c.k[i], c.k[j]);
                    }
                };
                std.sort.block(usize, idx, Ctx{ .k = keys, .rev = rev }, Ctx.less);
                const old_items = __zy_coll_alloc().dupe(ZyAny, items) catch @panic("MemoryError");
                for (idx, 0..) |src, i| items[i] = old_items[src];
                return ZyAny.fromNone();
            };
            if (eq(name, "copy") and a.len == 0) return ZyAny.from(xs.copy());
            if (eq(name, "count") and a.len == 1) return ZyAny.from(xs.count(a0[0]));
            if (eq(name, "index") and a.len == 1) return ZyAny.from(try xs.indexTry(a0[0]));
            if (eq(name, "remove") and a.len == 1) {
                try xs.removeTry(a0[0]);
                return ZyAny.fromNone();
            }
            if (eq(name, "pop") and a.len == 0) return try xs.popTry();
            if (eq(name, "pop") and a.len == 1) return try xs.popAtTry(a[0].asI64());
            if (eq(name, "append") and a.len == 1) {
                xs.append(a0[0]);
                return ZyAny.fromNone();
            }
            if (eq(name, "insert") and a.len == 2) {
                xs.insert(a[0].asI64(), a0[1]);
                return ZyAny.fromNone();
            }
            if (eq(name, "extend") and a.len == 1) {
                for (a[0].iterSlice()) |e| xs.append(e);
                return ZyAny.fromNone();
            }
            if (eq(name, "clear") and a.len == 0) {
                xs.clear();
                return ZyAny.fromNone();
            }
            // The methods of a deque.
            if (xs.is_deque) {
                if (eq(name, "popleft") and a.len == 0) return try xs.popleftTry();
                if (eq(name, "appendleft") and a.len == 1) {
                    xs.appendleft(a0[0]);
                    return ZyAny.fromNone();
                }
                if (eq(name, "extendleft") and a.len == 1) {
                    for (a[0].iterSlice()) |e| xs.appendleft(e);
                    return ZyAny.fromNone();
                }
                if (eq(name, "rotate") and a.len <= 1) {
                    xs.rotate(if (a.len == 1) a[0].asI64() else 1);
                    return ZyAny.fromNone();
                }
            }
        },
        .str => {
            const any_str_live = comptime (__zy_dyn_meth_live("upper") or __zy_dyn_meth_live("expandtabs") or __zy_dyn_meth_live("translate") or __zy_dyn_meth_live("lower") or __zy_dyn_meth_live("strip") or __zy_dyn_meth_live("lstrip") or __zy_dyn_meth_live("rstrip") or __zy_dyn_meth_live("isspace") or __zy_dyn_meth_live("isascii") or __zy_dyn_meth_live("isalpha") or __zy_dyn_meth_live("isdigit") or __zy_dyn_meth_live("isdecimal") or __zy_dyn_meth_live("isnumeric") or __zy_dyn_meth_live("isalnum") or __zy_dyn_meth_live("isupper") or __zy_dyn_meth_live("islower") or __zy_dyn_meth_live("istitle") or __zy_dyn_meth_live("isidentifier") or __zy_dyn_meth_live("isprintable") or __zy_dyn_meth_live("title") or __zy_dyn_meth_live("capitalize") or __zy_dyn_meth_live("swapcase") or __zy_dyn_meth_live("casefold") or __zy_dyn_meth_live("splitlines") or __zy_dyn_meth_live("count") or __zy_dyn_meth_live("find") or __zy_dyn_meth_live("rfind") or __zy_dyn_meth_live("index") or __zy_dyn_meth_live("rindex") or __zy_dyn_meth_live("startswith") or __zy_dyn_meth_live("endswith") or __zy_dyn_meth_live("removeprefix") or __zy_dyn_meth_live("removesuffix") or __zy_dyn_meth_live("partition") or __zy_dyn_meth_live("rpartition") or __zy_dyn_meth_live("zfill") or __zy_dyn_meth_live("center") or __zy_dyn_meth_live("ljust") or __zy_dyn_meth_live("rjust") or __zy_dyn_meth_live("split") or __zy_dyn_meth_live("rsplit") or __zy_dyn_meth_live("replace") or __zy_dyn_meth_live("join"));
            if (comptime any_str_live) {
                const sv = x.str;
                // A last argument None where the method takes None for its
                // default (`s.strip(None)`, `str.strip` as a value): as left out.
                if (comptime __zy_dyn_meth_live("strip") or __zy_dyn_meth_live("lstrip") or __zy_dyn_meth_live("rstrip") or __zy_dyn_meth_live("split") or __zy_dyn_meth_live("rsplit")) if (a.len > 0 and a[a.len - 1] == .none) for ([_][]const u8{ "strip", "lstrip", "rstrip", "split", "rsplit" }) |m| {
                    if (eq(name, m)) return __zy_dyn_builtin_method(x, name, a0[0 .. a0.len - 1]);
                };
                if (comptime __zy_dyn_meth_live("upper")) if (eq(name, "upper") and a.len == 0) return ZyAny.from(__zy_str_upper(sv));
                if (comptime __zy_dyn_meth_live("expandtabs")) if (eq(name, "expandtabs") and a.len <= 1) return ZyAny.from(__zy_str_expandtabs(sv, if (a.len == 1) a[0].asI64() else 8));
                if (comptime __zy_dyn_meth_live("translate")) if (eq(name, "translate") and a.len == 1 and a[0] == .dict) return ZyAny.from(__zy_str_translate(sv, __ZyTransAny{ .d = a[0] }));
                if (comptime __zy_dyn_meth_live("lower")) if (eq(name, "lower") and a.len == 0) return ZyAny.from(__zy_str_lower(sv));
                if (comptime __zy_dyn_meth_live("strip")) if (eq(name, "strip") and a.len == 0) return ZyAny.from(__zy_str_strip_x(sv, null, true, true));
                if (comptime __zy_dyn_meth_live("lstrip")) if (eq(name, "lstrip") and a.len == 0) return ZyAny.from(__zy_str_strip_x(sv, null, true, false));
                if (comptime __zy_dyn_meth_live("rstrip")) if (eq(name, "rstrip") and a.len == 0) return ZyAny.from(__zy_str_strip_x(sv, null, false, true));
                if (comptime __zy_dyn_meth_live("isspace")) if (eq(name, "isspace") and a.len == 0) {
                    if (sv.len == 0) return ZyAny.from(false);
                    for (sv) |ch| if (!std.ascii.isWhitespace(ch)) return ZyAny.from(false);
                    return ZyAny.from(true);
                };
                if (a.len == 0) {
                    inline for (.{
                        .{ "isascii", __zy_str_isascii },         .{ "isalpha", __zy_str_isalpha_u },
                        .{ "isdigit", __zy_str_isdigit_u },       .{ "isdecimal", __zy_str_isdecimal },
                        .{ "isnumeric", __zy_str_isnumeric },     .{ "isalnum", __zy_str_isalnum_u },
                        .{ "isupper", __zy_str_isupper_u },       .{ "islower", __zy_str_islower_u },
                        .{ "istitle", __zy_str_istitle },         .{ "isidentifier", __zy_str_isidentifier },
                        .{ "isprintable", __zy_str_isprintable }, .{ "title", __zy_str_title },
                        .{ "capitalize", __zy_str_capitalize },   .{ "swapcase", __zy_str_swapcase },
                        .{ "casefold", __zy_str_casefold },
                    }) |m| if (comptime __zy_dyn_meth_live(m[0])) if (eq(name, m[0])) return ZyAny.from(m[1](sv));
                    if (comptime __zy_dyn_meth_live("splitlines")) if (eq(name, "splitlines")) return ZyAny.from(__zy_str_splitlines_x(sv, false));
                }
                // `s.splitlines(keepends)` (also given by name).
                if (comptime __zy_dyn_meth_live("splitlines")) if (eq(name, "splitlines") and a.len == 1) return ZyAny.from(__zy_str_splitlines_x(sv, a[0] != .none and a[0].truthy()));
                // `s.count(sub, start[, end])` and the other searches with a range.
                if (comptime __zy_dyn_meth_live("count") or __zy_dyn_meth_live("find") or __zy_dyn_meth_live("rfind") or __zy_dyn_meth_live("index") or __zy_dyn_meth_live("rindex") or __zy_dyn_meth_live("startswith") or __zy_dyn_meth_live("endswith")) if (a.len >= 2 and a.len <= 3 and a[0] == .str) {
                    const lo: ?i64 = if (a[1] == .none) null else a[1].asI64();
                    const hi: ?i64 = if (a.len < 3 or a[2] == .none) null else a[2].asI64();
                    if (comptime __zy_dyn_meth_live("count")) if (eq(name, "count")) return ZyAny.from(__zy_str_count_x(sv, a[0].str, lo, hi));
                    if (comptime __zy_dyn_meth_live("find")) if (eq(name, "find")) return ZyAny.from(__zy_str_find_x(sv, a[0].str, lo, hi));
                    if (comptime __zy_dyn_meth_live("rfind")) if (eq(name, "rfind")) return ZyAny.from(__zy_str_rfind_x(sv, a[0].str, lo, hi));
                    if (comptime __zy_dyn_meth_live("index")) if (eq(name, "index")) return ZyAny.from(try __zy_str_index_x_try(sv, a[0].str, lo, hi));
                    if (comptime __zy_dyn_meth_live("rindex")) if (eq(name, "rindex")) return ZyAny.from(try __zy_str_rindex_x_try(sv, a[0].str, lo, hi));
                    if (comptime __zy_dyn_meth_live("startswith")) if (eq(name, "startswith")) return ZyAny.from(__zy_str_startswith_x(sv, a[0].str, lo, hi));
                    if (comptime __zy_dyn_meth_live("endswith")) if (eq(name, "endswith")) return ZyAny.from(__zy_str_endswith_x(sv, a[0].str, lo, hi));
                };
                if (a.len == 1 and a[0] == .str) {
                    inline for (.{
                        .{ "count", __zy_str_count },               .{ "rfind", __zy_str_rfind },
                        .{ "removeprefix", __zy_str_removeprefix }, .{ "removesuffix", __zy_str_removesuffix },
                        .{ "partition", __zy_str_partition },       .{ "rpartition", __zy_str_rpartition },
                    }) |m| if (comptime __zy_dyn_meth_live(m[0])) if (eq(name, m[0])) return ZyAny.from(m[1](sv, a[0].str));
                    if (comptime __zy_dyn_meth_live("index")) if (eq(name, "index")) return ZyAny.from(__zy_str_index(sv, a[0].str));
                    if (comptime __zy_dyn_meth_live("strip")) if (eq(name, "strip")) return ZyAny.from(__zy_str_strip_x(sv, a[0].str, true, true));
                    if (comptime __zy_dyn_meth_live("lstrip")) if (eq(name, "lstrip")) return ZyAny.from(__zy_str_strip_x(sv, a[0].str, true, false));
                    if (comptime __zy_dyn_meth_live("rstrip")) if (eq(name, "rstrip")) return ZyAny.from(__zy_str_strip_x(sv, a[0].str, false, true));
                }
                if (comptime __zy_dyn_meth_live("zfill") or __zy_dyn_meth_live("center") or __zy_dyn_meth_live("ljust") or __zy_dyn_meth_live("rjust")) if (a.len >= 1 and a[0].isNumeric()) {
                    if (comptime __zy_dyn_meth_live("zfill")) if (eq(name, "zfill")) return ZyAny.from(__zy_str_zfill(sv, a[0].asI64()));
                    if (comptime __zy_dyn_meth_live("center") or __zy_dyn_meth_live("ljust") or __zy_dyn_meth_live("rjust")) {
                        const fill: []const u8 = if (a.len >= 2 and a[1] == .str) a[1].str else " ";
                        if (comptime __zy_dyn_meth_live("center")) if (eq(name, "center")) return ZyAny.from(__zy_str_center(sv, a[0].asI64(), fill));
                        if (comptime __zy_dyn_meth_live("ljust")) if (eq(name, "ljust")) return ZyAny.from(__zy_str_ljust(sv, a[0].asI64(), fill));
                        if (comptime __zy_dyn_meth_live("rjust")) if (eq(name, "rjust")) return ZyAny.from(__zy_str_rjust(sv, a[0].asI64(), fill));
                    }
                };
                if (comptime __zy_dyn_meth_live("split")) if (eq(name, "split") and a.len == 2 and a[1].isNumeric()) return ZyAny.from(try __zy_str_split_x_try(sv, if (a[0] == .str) a[0].str else null, a[1].asI64()));
                if (comptime __zy_dyn_meth_live("split")) if (eq(name, "split") and a.len == 0) return ZyAny.from(__zy_str_split_x(sv, null, -1));
                // `s.rsplit(sep=None, maxsplit=-1)`.
                if (comptime __zy_dyn_meth_live("rsplit")) if (eq(name, "rsplit") and a.len <= 2 and (a.len == 0 or a[0] == .str or a[0] == .none) and (a.len < 2 or a[1].isNumeric()))
                    return ZyAny.from(try __zy_str_rsplit_x_try(sv, if (a.len >= 1 and a[0] == .str) a[0].str else null, if (a.len == 2) a[1].asI64() else -1));
                if (comptime __zy_dyn_meth_live("replace")) if (eq(name, "replace") and a.len == 3 and a[0] == .str and a[1] == .str and a[2].isNumeric()) return ZyAny.from(__zy_str_replace_x(sv, a[0].str, a[1].str, a[2].asI64()));
                if (comptime __zy_dyn_meth_live("split")) if (eq(name, "split") and a.len == 1 and a[0] == .str) return ZyAny.from(try __zy_str_split_x_try(sv, a[0].str, -1));
                // `s.startswith(("b", "r"))`: any of the texts in the tuple.
                if (comptime __zy_dyn_meth_live("startswith") or __zy_dyn_meth_live("endswith")) if ((eq(name, "startswith") or eq(name, "endswith")) and a.len >= 1 and a.len <= 3 and a[0] == .tuple) {
                    const lo: ?i64 = if (a.len < 2 or a[1] == .none) null else a[1].asI64();
                    const hi: ?i64 = if (a.len < 3 or a[2] == .none) null else a[2].asI64();
                    for (a[0].seq().slice()) |p| {
                        if (p != .str) return __zy_raise(__ZY_TYPE_ERROR, if (eq(name, "startswith")) "tuple for startswith must only contain str" else "tuple for endswith must only contain str");
                        const hit = if (eq(name, "startswith")) __zy_str_startswith_x(sv, p.str, lo, hi) else __zy_str_endswith_x(sv, p.str, lo, hi);
                        if (hit) return ZyAny.from(true);
                    }
                    return ZyAny.from(false);
                };
                if (comptime __zy_dyn_meth_live("startswith")) if (eq(name, "startswith") and a.len == 1 and a[0] == .str) return ZyAny.from(__zy_str_startswith(sv, a[0].str));
                if (comptime __zy_dyn_meth_live("endswith")) if (eq(name, "endswith") and a.len == 1 and a[0] == .str) return ZyAny.from(__zy_str_endswith(sv, a[0].str));
                if (comptime __zy_dyn_meth_live("find")) if (eq(name, "find") and a.len == 1 and a[0] == .str) return ZyAny.from(__zy_str_find(sv, a[0].str));
                if (comptime __zy_dyn_meth_live("replace")) if (eq(name, "replace") and a.len == 2 and a[0] == .str and a[1] == .str) return ZyAny.from(__zy_str_replace(sv, a[0].str, a[1].str));
                if (comptime __zy_dyn_meth_live("join")) if (eq(name, "join") and a.len == 1) {
                    var parts = ZyList([]const u8).init();
                    for (a[0].iterSlice()) |e| parts.append(if (e == .str) e.str else __zy_str(e));
                    return ZyAny.from(__zy_str_join(sv, parts));
                };
            }
        },
        .int, .boolean => {
            const n = if (x == .boolean) ZyInt.fromI64(@intFromBool(x.boolean)) else x.asZyInt();
            if (comptime __zy_dyn_meth_live("bit_length")) if (eq(name, "bit_length") and a.len == 0) return ZyAny.from(__zy_int_bit_length(n));
            if (comptime __zy_dyn_meth_live("bit_count")) if (eq(name, "bit_count") and a.len == 0) return ZyAny.from(__zy_int_bit_count(n));
            // `n.to_bytes(length=1, byteorder="big", *, signed=False)` (a
            // parameter not given is None).
            if (comptime __zy_dyn_meth_live("to_bytes")) if (eq(name, "to_bytes") and a.len <= 3) {
                const length: i64 = if (a.len >= 1 and a[0] != .none) a[0].asI64() else 1;
                const order: []const u8 = if (a.len >= 2 and a[1] == .str) a[1].str else "big";
                const signed = a.len >= 3 and a[2].truthy();
                return ZyAny.from(try __zy_int_to_bytes_try(n, length, order, signed));
            };
            if ((eq(name, "conjugate") or eq(name, "__index__") or eq(name, "__int__")) and a.len == 0) return ZyAny.from(n);
            if (eq(name, "is_integer") and a.len == 0) return ZyAny.from(true);
            if (comptime __zy_dyn_meth_live("as_integer_ratio")) if (eq(name, "as_integer_ratio") and a.len == 0) return ZyAny.from(__zy_int_ratio(n));
        },
        // The methods of a float (nummethods.zig, the same helpers).
        .float => |f| {
            if (comptime __zy_dyn_meth_live("is_integer")) if (eq(name, "is_integer") and a.len == 0) return ZyAny.from(__zy_float_is_integer(f));
            if (comptime __zy_dyn_meth_live("as_integer_ratio")) if (eq(name, "as_integer_ratio") and a.len == 0) return ZyAny.from(try __zy_float_ratio_try(f));
            if (comptime __zy_dyn_meth_live("hex")) if (eq(name, "hex") and a.len == 0) return ZyAny.from(__zy_float_hex(f));
            if (eq(name, "conjugate") and a.len == 0) return ZyAny.from(f);
        },
        .dict => {
            const d = x.asDict();
            // A `Counter`'s own methods.
            if (d.hidx.mode == __ZyDictMode.counter) {
                if (comptime __zy_dyn_meth_live("most_common")) if (eq(name, "most_common") and a.len <= 1) return ZyAny.from(d.most_common(if (a.len == 1 and a[0] != .none) a[0].asI64() else null));
                if (comptime __zy_dyn_meth_live("elements")) if (eq(name, "elements") and a.len == 0) return ZyAny.from(__zy_iter(ZyAny, d.elements()));
                if (comptime __zy_dyn_meth_live("total")) if (eq(name, "total") and a.len == 0) return d.total();
                if (comptime __zy_dyn_meth_live("subtract")) if (eq(name, "subtract") and a.len == 1) {
                    d.subtract(a[0]);
                    return ZyAny.fromNone();
                };
            }
            if (eq(name, "get") and a.len >= 1) return d.get(a[0]) orelse (if (a.len >= 2) a[1] else ZyAny.fromNone());
            if (eq(name, "copy") and a.len == 0) return ZyAny.from(d.copy());
            // `d.pop(k, default)`: the value taken out, or the default.
            if (eq(name, "pop") and a.len == 2) return d.pop(a[0]) orelse a[1];
            if (eq(name, "pop") and a.len == 1) return d.pop(a[0]) orelse return __zy_key_raise(a[0]);
            if (eq(name, "setdefault") and a.len >= 1) {
                if (d.get(a[0])) |v| return v;
                const dv = if (a.len >= 2) a0[1] else ZyAny.fromNone();
                d.put(a0[0], dv);
                return dv;
            }
        },
        .set => {
            const st = x.asSet();
            if (!st.frozen) {
                if (eq(name, "add") and a.len == 1) {
                    st.add(a0[0]);
                    return ZyAny.fromNone();
                }
                if (eq(name, "discard") and a.len == 1) {
                    st.discard(a[0]);
                    return ZyAny.fromNone();
                }
                if (eq(name, "remove") and a.len == 1) {
                    try st.removeTry(a0[0]);
                    return ZyAny.fromNone();
                }
                if (eq(name, "clear") and a.len == 0) {
                    st.clear();
                    return ZyAny.fromNone();
                }
                if (eq(name, "pop") and a.len == 0) return try st.popTry();
                if (eq(name, "update")) {
                    for (a) |o| st.update(o);
                    return ZyAny.fromNone();
                }
                if (eq(name, "intersection_update")) {
                    for (a) |o| st.intersection_update(o);
                    return ZyAny.fromNone();
                }
                if (eq(name, "difference_update")) {
                    for (a) |o| st.difference_update(o);
                    return ZyAny.fromNone();
                }
                if (eq(name, "symmetric_difference_update") and a.len == 1) {
                    st.symmetric_difference_update(a[0]);
                    return ZyAny.fromNone();
                }
            }
            if (eq(name, "copy") and a.len == 0) return ZyAny.from(st.copy());
            if (eq(name, "issuperset") and a.len == 1) return ZyAny.from(st.issuperset(a[0]));
            if (eq(name, "issubset") and a.len == 1) return ZyAny.from(st.issubset(a[0]));
            if (eq(name, "isdisjoint") and a.len == 1) return ZyAny.from(st.isdisjoint(a[0]));
            if (eq(name, "union")) {
                var out = st.copy();
                for (a) |o| out = out.@"union"(o);
                return ZyAny.from(out);
            }
            if (eq(name, "intersection")) {
                var out = st.copy();
                for (a) |o| out = out.intersection(o);
                return ZyAny.from(out);
            }
            if (eq(name, "difference")) {
                var out = st.copy();
                for (a) |o| out = out.difference(o);
                return ZyAny.from(out);
            }
            if (eq(name, "symmetric_difference") and a.len == 1) return ZyAny.from(st.symmetric_difference(a[0]));
        },
        else => {},
    }
    return null;
}

/// The parameters of the builtin types' methods that can be given by name,
/// in their positional order (CPython's signatures; `sort`'s are
/// keyword-only, kept here in that order for `__zy_dyn_builtin_method`).
const __zy_meth_kwparams = .{
    .{ "sort", .{ "key", "reverse" } },
    .{ "split", .{ "sep", "maxsplit" } },
    .{ "rsplit", .{ "sep", "maxsplit" } },
    .{ "splitlines", .{"keepends"} },
    .{ "encode", .{ "encoding", "errors" } },
    .{ "decode", .{ "encoding", "errors" } },
    .{ "replace", .{ "old", "new", "count" } },
    .{ "expandtabs", .{"tabsize"} },
    .{ "to_bytes", .{ "length", "byteorder", "signed" } },
};
/// `x.m(a, k=v)` on a dynamic value of a builtin type: the arguments given
/// by name put in their positions (a parameter not given is None, as each
/// method takes it to mean its default). `dict.update(k=v)` takes them as
/// items.
fn __zy_dyn_kw_positional(x: ZyAny, name: []const u8, pos: []const ZyAny, kw: ZyAny) __zy_RErr![]const ZyAny {
    if (kw != .dict) return pos;
    const kd = kw.asDict();
    var nkw: usize = 0;
    for (kd.items.items) |e| if (e.used) {
        nkw += 1;
    };
    if (nkw == 0) return pos;
    if (x == .dict and std.mem.eql(u8, name, "update")) {
        for (kd.items.items) |e| if (e.used) x.asDict().put(e.key, e.value);
        return pos;
    }
    inline for (__zy_meth_kwparams) |m| if (comptime __zy_dyn_meth_live(m[0])) if (std.mem.eql(u8, name, m[0])) {
        const ps = m[1];
        var out = ZyList(ZyAny).init();
        for (pos) |v| out.append(v);
        var used: usize = 0;
        inline for (ps, 0..) |pn, i| {
            var found: ?ZyAny = null;
            for (kd.items.items) |e| if (e.used and e.key == .str and std.mem.eql(u8, e.key.str, pn)) {
                found = e.value;
            };
            if (found) |v| {
                if (i < pos.len) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}() got multiple values for argument '{s}'", .{ name, pn }) catch "TypeError");
                while (out.items.items.len < i) out.append(ZyAny.fromNone());
                out.append(v);
                used += 1;
            }
        }
        if (used == nkw) return out.items.items;
        return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}() got an unexpected keyword argument", .{name}) catch "TypeError");
    };
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}() takes no keyword arguments", .{name}) catch "TypeError");
}
/// The classes built directly on class object `co`: the program's (by its
/// table of bases, `__zy_class_bases`), then those made when it runs, in
/// the order they were made.
fn __zy_class_subclasses(co: *__ZyClassObj) ZyList(ZyAny) {
    var l = ZyList(ZyAny).init();
    if (co.__zy_rt == null) if (comptime @hasDecl(__zy_mod, "__zy_class_bases")) for (__zy_mod.__zy_class_bases) |cb| {
        if (std.mem.eql(u8, cb[1], co.__name__)) l.append(ZyAny{ .obj = __ZyObj.of(__zy_class_named(cb[0])) });
    };
    if (comptime @hasDecl(__zy_mod, "__ZyRtClass")) for (__zy_class_reg.items) |c| if (c.__zy_rt) |r| {
        const rt: *__zy_mod.__ZyRtClass = @ptrCast(@alignCast(r));
        for (rt.bases) |b| if (b == .obj and b.obj.ptr == @as(*anyopaque, @ptrCast(co))) {
            l.append(ZyAny{ .obj = __ZyObj.of(c) });
            break;
        };
    };
    return l;
}
/// `x.m(*args, **kwargs)` sobre un dinámico cuyo método no es de un
/// contenedor: un objeto con `call` en su tabla (los de una extensión de
/// C) lo resuelve por nombre.
fn __zy_dyn_callmethod_try(x: ZyAny, name: []const u8, args: anytype, kwargs: ZyAny) __zy_RErr!ZyAny {
    // `C.__subclasses__()` of a class object known only when it runs.
    if (x == .obj and x.obj.vt == __zy_obj_vt(__ZyClassObj) and args.len == 0 and std.mem.eql(u8, name, "__subclasses__"))
        return ZyAny.from(__zy_class_subclasses(@ptrCast(@alignCast(x.obj.ptr))));
    // `C.mro()` of a class object: its `__mro__` as a list.
    if (x == .obj and x.obj.vt == __zy_obj_vt(__ZyClassObj) and args.len == 0 and std.mem.eql(u8, name, "mro")) {
        const co: *__ZyClassObj = @ptrCast(@alignCast(x.obj.ptr));
        if (co.__zy_getprop("__mro__")) |t| {
            var l = ZyList(ZyAny).init();
            for (t.iterSlice()) |c| l.append(c);
            return ZyAny.from(l);
        }
    }
    if (x == .obj) if (__zy_call_hook_by_name(x, name)) |c| return c(x.obj.ptr, name, ZyAny.from(args), kwargs);
    // Stack-allocated argument slice (zero heap allocs on dynamic method calls).
    var av_buf: [args.len]ZyAny = undefined;
    inline for (args, 0..) |a, ai| av_buf[ai] = ZyAny.from(a);
    const av: []const ZyAny = &av_buf;
    // A method of an object of the program, by name (`__zy_eval_meths`),
    // its keywords bound by CPython's rule.
    if (x == .obj) if (try __zy_meth_call_kw(x, name, av, kwargs)) |v| return v;
    // An attribute that holds something callable (`a.type(text)` with
    // `type` a field): read, then called, as Python does.
    // (By its class's `__getattr__` too.)
    if (comptime @hasDecl(@This(), "__zy_dyn_call_kw_try")) if (x == .obj) if (try __zy_getattr_full_try(x, name)) |f| return @This().__zy_dyn_call_kw_try(f, args, kwargs);
    if (try __zy_dyn_builtin_method(x, name, try __zy_dyn_kw_positional(x, name, av, kwargs))) |r| return r;
    if (__zy_builtin_based_data(x)) |d| return __zy_dyn_callmethod_try(d, name, args, kwargs);
    const tn = __zy_type_repr_name(__zy_dyn_typename(x));
    return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object has no attribute '{s}'", .{ tn, name }) catch "AttributeError");
}
threadlocal var __zy_based_data_busy: bool = false;
/// The value of an object of a class of the program built on a built-in
/// type (`class S(str)`, kept in `self.data`): a method of the type its
/// class does not define is the type's, on it (`s.encode()`).
fn __zy_builtin_based_data(x: ZyAny) ?ZyAny {
    if (x != .obj or !x.obj.vt.program_class) return null;
    const value_types = [_][]const u8{ "int", "float", "complex", "str", "bytes", "bytearray", "tuple", "list", "dict", "set", "frozenset" };
    var based = false;
    for (x.obj.vt.mro) |n| {
        for (value_types) |t| if (std.mem.eql(u8, n, t)) {
            based = true;
        };
    }
    if (!based) return null;
    // (Asking for its `data` asks this again when it has none, a named
    // tuple with `tuple` in its MRO: then it is no such object.)
    if (__zy_based_data_busy) return null;
    __zy_based_data_busy = true;
    defer __zy_based_data_busy = false;
    // (Only the value it keeps, a built-in one.)
    const d = x.obj.vt.getattr(x.obj.ptr, "data") orelse return null;
    if (d == .obj and (d.obj.ptr == x.obj.ptr or d.obj.vt.program_class)) return null;
    return d;
}
/// `x.m(a, *xs, k=v, **d)` with `x` dynamic: the expanded arguments are
/// joined at run time (`str.format` takes the keywords too).
fn __zy_dyn_callmethod_star_try(x: ZyAny, name: []const u8, pos: anytype, star: anytype, kwargs: ZyAny, dstar: anytype) __zy_RErr!ZyAny {
    var xs = ZyList(ZyAny).init();
    xs.is_tuple = true;
    inline for (pos) |p| xs.append(ZyAny.from(p));
    if (comptime @TypeOf(star) != @TypeOf(null)) {
        for (ZyAny.from(star).iterSlice()) |v| xs.append(v);
    }
    var kw = kwargs;
    if (comptime @TypeOf(dstar) != @TypeOf(null)) {
        const dv = ZyAny.from(dstar).builtinValue();
        if (dv != .dict) return __zy_raise(__ZY_TYPE_ERROR, "argument after ** must be a mapping");
        for (dv.asDict().items.items) |e| if (e.used) kw.asDict().put(e.key, e.value);
    }
    if (x == .str and std.mem.eql(u8, name, "format")) {
        var kd = ZyDict([]const u8, ZyAny).init();
        for (kw.asDict().items.items) |e| if (e.used) {
            kd.put(e.key.strOf() orelse return __zy_raise(__ZY_TYPE_ERROR, "keywords must be strings"), e.value);
        };
        var st = __ZyFmtState{};
        return .{ .str = try __zy_fmt_apply(x.str, @as([]const ZyAny, xs.items.items), kd, &st, 0) };
    }
    if (x == .obj) if (__zy_call_hook_by_name(x, name)) |c| return c(x.obj.ptr, name, .{ .tuple = __zy_box_handle(xs) }, kw);
    if (x == .obj) if (try __zy_meth_call_kw(x, name, xs.items.items, kw)) |v| return v;
    if (try __zy_dyn_builtin_method(x, name, try __zy_dyn_kw_positional(x, name, xs.items.items, kw))) |r| return r;
    if (__zy_builtin_based_data(x)) |d| return __zy_dyn_callmethod_star_try(d, name, .{}, ZyAny{ .tuple = __zy_box_handle(xs) }, kw, null);
    const tn = __zy_type_repr_name(__zy_dyn_typename(x));
    return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object has no attribute '{s}'", .{ tn, name }) catch "AttributeError");
}
/// The table's hook for `x.name(...)`: an object whose methods it calls
/// by name (a C extension's, an iterator's); a function's calls the
/// function itself, so only for `__call__` (its other attributes are
/// looked up: `f.cache_info()`).
fn __zy_call_hook_by_name(x: ZyAny, name: []const u8) ?*const fn (*anyopaque, []const u8, ZyAny, ZyAny) __zy_RErr!ZyAny {
    const c = x.obj.vt.call orelse return null;
    if (x.obj.vt.function and !std.mem.eql(u8, name, "__call__")) return null;
    return c;
}
fn __zy_dyn_callmethod_star(x: ZyAny, name: []const u8, pos: anytype, star: anytype, kwargs: ZyAny, dstar: anytype) ZyAny {
    return __zy_dyn_callmethod_star_try(x, name, pos, star, kwargs, dstar) catch __zy_unhandled();
}
fn __zy_dyn_callmethod(x: ZyAny, name: []const u8, args: anytype, kwargs: ZyAny) ZyAny {
    return __zy_dyn_callmethod_try(x, name, args, kwargs) catch __zy_unhandled();
}
/// Los argumentos por nombre de una llamada dinámica: `.{ .{"k", v}, ... }`.
fn __zy_kwdict(pairs: anytype) ZyAny {
    var d = ZyDict(ZyAny, ZyAny).init();
    inline for (pairs) |p| d.put(ZyAny.from(p[0]), ZyAny.from(p[1]));
    return ZyAny.from(d);
}
/// El nombre de un tipo del runtime para Python: `__zy_pytype` si lo
/// declara, si no el de Zig sin `__Zy` (`__ZyHash` → `Hash`).
fn __zy_rt_name(comptime P: type) []const u8 {
    if (@hasDecl(P, "__zy_pytype")) return P.__zy_pytype;
    const full = @typeName(P);
    const base = if (std.mem.lastIndexOfScalar(u8, full, '.')) |i| full[i + 1 ..] else full;
    return if (std.mem.startsWith(u8, base, "__Zy")) base[4..] else base;
}
/// `type(x)` of a runtime object (a socket, a task): `<class '...'>` as the
/// object itself names its type (`__zy_typename`, `__zy_pytype`), the text
/// its vtable and `repr` use too.
fn __zy_rt_typename(comptime T: type) []const u8 {
    const P = if (@typeInfo(T) == .pointer) @typeInfo(T).pointer.child else T;
    if (@hasDecl(P, "__zy_typename")) return P.__zy_typename;
    // A closure or a lambda: a function, as `type(f)` of a `def` is.
    if (@hasDecl(P, "__zy_function")) return "<class 'function'>";
    // A class named for Python: of its module (`object()` is a builtin).
    if (@hasDecl(P, "__zy_pyname")) return comptime "<class '" ++ (if (@hasDecl(P, "__zy_builtin_obj") or (@hasDecl(P, "__zy_module") and std.mem.eql(u8, P.__zy_module, "builtins"))) "" else (if (@hasDecl(P, "__zy_module")) P.__zy_module else "__main__") ++ ".") ++ P.__zy_pyname ++ "'>";
    return comptime "<class '" ++ __zy_rt_name(P) ++ "'>";
}
/// The same for a value: the object may name its own type
/// (`__zy_typename_m`: the main thread is a `_MainThread`).
fn __zy_rt_typename_v(x: anytype) []const u8 {
    const T = @TypeOf(x);
    const P = if (@typeInfo(T) == .pointer) @typeInfo(T).pointer.child else T;
    if (comptime @hasDecl(P, "__zy_typename_m")) return x.__zy_typename_m();
    return __zy_rt_typename(T);
}
/// What a typed container held by reference adds to its table
/// (`__zy_view_vt`).
const __ZyViewOps = struct {
    /// A dynamic container with its items: a copy, to read them.
    snapshot: *const fn (*anyopaque) ZyAny,
    /// Its items replaced by those of the dynamic container `d`: a change
    /// made on a snapshot (a method by name) put back in it.
    writeback: *const fn (*anyopaque, ZyAny) __zy_RErr!void,
    /// Its storage, which is its identity (`is`, `id()`).
    storage: *const fn (*anyopaque) usize,
    /// An empty dynamic container of its kind (a tuple, a deque, a Counter,
    /// a frozenset): what `type()` and `isinstance` look at.
    shell: *const fn (*anyopaque) ZyAny,
};

/// An item of a dynamic value stored in a container of items of type `E`:
/// the item, or Python's TypeError when it is of another type (the
/// container was typed by what the program stores in it).
fn __zy_view_item(comptime E: type, v: ZyAny) __zy_RErr!E {
    // (Exactly of its type: a bool is not stored as the int it equals, nor
    // an int as a float; the item keeps what it is.)
    const exact = switch (comptime @typeInfo(E)) {
        .int => v == .int,
        .float => v == .float,
        .bool => v == .boolean,
        else => if (comptime E == ZyInt) v == .int else true,
    };
    if (comptime __zy_view_storable(E)) if (exact) {
        if (__ze_arg(E, v)) |x| return x;
        if (__zy_view_fits(E, v)) return __zy_dyn_as(E, v);
    };
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "a '{s}' cannot be stored in this container, whose items are of another type", .{__zy_type_repr_name(__zy_dyn_typename(v))}) catch "TypeError");
}

/// Whether an item of type `E` can be made from a dynamic value: a number,
/// a bool, a text, a dynamic value, an object of a class of the program, a
/// container or a tuple of those, or an optional one. (Items of other types
/// —a bound method, a generator— are stored only by the code that typed
/// them; through a dynamic value, it is the TypeError above.)
fn __zy_view_storable(comptime E: type) bool {
    if (comptime E == ZyAny or E == ZyInt or E == bool or isStringType(E)) return true;
    if (comptime @typeInfo(E) == .int or @typeInfo(E) == .float) return true;
    if (comptime @typeInfo(E) == .optional) return __zy_view_storable(@typeInfo(E).optional.child);
    if (comptime __zy_isObjPtr(E)) return @hasDecl(@typeInfo(E).pointer.child, "__zy_mro");
    if (comptime @typeInfo(E) == .@"struct" and @typeInfo(E).@"struct".is_tuple) {
        inline for (@typeInfo(E).@"struct".fields) |f| if (!__zy_view_storable(f.type)) return false;
        return true;
    }
    if (comptime __zy_isTypedContainer(E)) return true;
    return E == ZyList(ZyAny) or E == ZyDict(ZyAny, ZyAny) or E == ZySet(ZyAny);
}

/// Whether `v` is a value of type `E` that `__ze_arg` does not take: a
/// tuple of fixed shape (item by item), a number of another width.
fn __zy_view_fits(comptime E: type, v0: ZyAny) bool {
    if (comptime @typeInfo(E) == .int) return v0 == .int or v0 == .boolean;
    if (comptime @typeInfo(E) == .float) return v0.isNumeric();
    if (comptime @typeInfo(E) == .@"struct" and @typeInfo(E).@"struct".is_tuple) {
        const v = v0.builtinValue();
        if (v != .tuple and v != .list) return false;
        const xs = v.seq().slice();
        const fs = @typeInfo(E).@"struct".fields;
        if (xs.len != fs.len) return false;
        inline for (fs, 0..) |f, i| if (__ze_arg(f.type, xs[i]) == null and !__zy_view_fits(f.type, xs[i])) return false;
        return true;
    }
    return false;
}

/// The table of a typed container `T` (`list[int]`, `dict[str, int]`, a
/// set) held by reference in a dynamic value: the same container —its
/// storage, so its identity—, its items converted as they are read and
/// stored. Indexing, `len`, `append` work on it directly; the rest of what
/// a container does is done on a snapshot of its items (and a method that
/// changes them puts them back).
fn __zy_view_vt(comptime T: type) *const __ZyObjVT {
    const is_dict = comptime __zy_isDict(T);
    const is_list = comptime __zy_isList(T);
    const F = struct {
        fn hdr(p: *anyopaque) *T {
            return @ptrCast(@alignCast(p));
        }
        fn snapshot(p: *anyopaque) ZyAny {
            return __zy_box_copy(hdr(p).*);
        }
        fn writeback(p: *anyopaque, d: ZyAny) __zy_RErr!void {
            const h = hdr(p);
            // Converted first, into a new container, then moved into the
            // storage it has: a value of another type leaves it as it was.
            var tmp = T.init();
            if (comptime is_dict) {
                const K = @FieldType(T.__ZEntry, "key");
                const V = @FieldType(T.__ZEntry, "value");
                var dit = d.asDict().iter();
                while (dit.next()) |e| tmp.put(try __zy_view_item(K, e.key), try __zy_view_item(V, e.value));
                tmp.hidx.mode = h.hidx.mode;
                tmp.hidx.dflt = h.hidx.dflt;
                tmp.hidx.dflt_box = h.hidx.dflt_box;
                h.items.* = tmp.items.*;
                h.hidx.* = tmp.hidx.*;
            } else if (comptime is_list) {
                for (d.iterSlice()) |e| tmp.append(try __zy_view_item(T.ElemT, e));
                h.items.* = tmp.items.*;
            } else {
                const E = @typeInfo(@FieldType(@typeInfo(@FieldType(T, "items")).pointer.child, "items")).pointer.child;
                for (d.iterSlice()) |e| tmp.add(try __zy_view_item(E, e));
                h.items.* = tmp.items.*;
                h.hidx.* = tmp.hidx.*;
            }
        }
        fn storage(p: *anyopaque) usize {
            return @intFromPtr(hdr(p).items);
        }
        fn shell(p: *anyopaque) ZyAny {
            const h = hdr(p);
            if (comptime is_dict) {
                var d = ZyDict(ZyAny, ZyAny).init();
                d.hidx.mode = h.hidx.mode;
                return .{ .dict = __zy_box_handle(d) };
            } else if (comptime is_list) {
                var xs = ZyList(ZyAny).init();
                xs.is_deque = h.is_deque;
                xs.maxlen1 = h.maxlen1;
                if (h.is_tuple) return .{ .tuple = __zy_box_handle(xs) };
                return .{ .list = __zy_box_handle(xs) };
            } else {
                var st = ZySet(ZyAny).init();
                st.frozen = h.frozen;
                return .{ .set = __zy_box_handle(st) };
            }
        }
        fn str(p: *anyopaque, w: *__ZyBuf) void {
            snapshot(p).print(w);
        }
        fn eq(a: *anyopaque, b: *anyopaque) bool {
            return ZyAny.eql(snapshot(a), snapshot(b));
        }
        fn getattr(p: *anyopaque, name: []const u8) ?ZyAny {
            _ = p;
            _ = name;
            return null;
        }
        fn setattr(p: *anyopaque, name: []const u8, v: ZyAny) bool {
            _ = p;
            _ = name;
            _ = v;
            return false;
        }
        fn vars(p: *anyopaque) ZyDict([]const u8, ZyAny) {
            _ = p;
            return ZyDict([]const u8, ZyAny).init();
        }
        /// The methods that only read it: no need to put its items back.
        fn readsOnly(name: []const u8) bool {
            for ([_][]const u8{ "get", "count", "index", "copy", "keys", "values", "items", "isdisjoint", "issubset", "issuperset", "union", "intersection", "difference", "symmetric_difference", "__len__", "__contains__", "__getitem__", "__iter__", "__repr__", "__str__" }) |m| {
                if (std.mem.eql(u8, m, name)) return true;
            }
            return false;
        }
        fn call(p: *anyopaque, name: []const u8, args: ZyAny, kw: ZyAny) __zy_RErr!ZyAny {
            const h = hdr(p);
            const xs = args.iterSlice();
            const no_kw = kw != .dict or kw.asDict().len() == 0;
            if (comptime is_list) if (no_kw and xs.len == 1 and std.mem.eql(u8, name, "append")) {
                if (h.is_tuple) return __zy_raise(__ZY_ATTRIBUTE_ERROR, "'tuple' object has no attribute 'append'");
                h.append(try __zy_view_item(T.ElemT, xs[0]));
                return ZyAny.fromNone();
            };
            const s = snapshot(p);
            // The methods a dynamic container has itself (`ZyAny.update`),
            // as the call of one on it does; else by name.
            const r = (if (no_kw) __zy_any_own_method(s, name, xs) else null) orelse
                try __zy_dyn_callmethod_star_try(s, name, .{}, args, if (kw == .dict) kw else ZyAny.from(ZyDict(ZyAny, ZyAny).init()), null);
            if (!readsOnly(name)) try writeback(p, s);
            return r;
        }
        fn binop(a: ZyAny, b: ZyAny, op: u8) __zy_RErr!?ZyAny {
            const sa = a.unview();
            const sb = b.unview();
            switch (op) {
                'c' => return ZyAny.from(sa.contains(sb)),
                'e' => return ZyAny.from(ZyAny.eql(sa, sb)),
                'n' => return ZyAny.from(!ZyAny.eql(sa, sb)),
                inline 'l', 'L', 'g', 'G' => |c| return ZyAny.from(try ZyAny.richcmp(sa, sb, c)),
                inline '+', '-', '*', '/', 'f', 'm', 'p', '&', '|', '^', '<', '>', '@' => |c| return try sa.arithImpl(sb, c),
                else => return null,
            }
        }
        fn len(p: *anyopaque) __zy_RErr!i64 {
            return @intCast(hdr(p).len());
        }
        fn getitem(p: *anyopaque, k: ZyAny) __zy_RErr!ZyAny {
            const h = hdr(p);
            if (comptime is_list) if (k == .int or k == .boolean) {
                var i = k.asI64();
                const n: i64 = @intCast(h.len());
                if (i < 0) i += n;
                if (i < 0 or i >= n) return __zy_raise(__ZY_INDEX_ERROR, if (h.is_tuple) "tuple index out of range" else "list index out of range");
                return ZyAny.from(h.get(i));
            };
            if (comptime is_dict and __zy_view_storable(@FieldType(T.__ZEntry, "key"))) if (__ze_arg(@FieldType(T.__ZEntry, "key"), k)) |kk| {
                if (h.get(kk)) |v| return ZyAny.from(v);
                // A missing key of a `defaultdict` / `Counter`: made in the
                // dict itself, the value stored given back.
                if (h.hidx.mode != 0 and h.hidx.mode != __ZyDictMode.ordered) return ZyAny.from(try h.getTry(kk));
            };
            // (A slice, a missing key —a defaultdict's default goes in—.)
            const s = snapshot(p);
            const r = try __zy_any_getitem_try(s, k);
            if (comptime is_dict) if (h.hidx.mode != 0) try writeback(p, s);
            return r;
        }
        fn setitem(p: *anyopaque, k: ZyAny, v: ZyAny) __zy_RErr!void {
            const h = hdr(p);
            if (comptime is_list) if (k == .int or k == .boolean) {
                if (h.is_tuple) return __zy_raise(__ZY_TYPE_ERROR, "'tuple' object does not support item assignment");
                var i = k.asI64();
                const n: i64 = @intCast(h.len());
                if (i < 0) i += n;
                if (i < 0 or i >= n) return __zy_raise(__ZY_INDEX_ERROR, "list assignment index out of range");
                h.set(i, try __zy_view_item(T.ElemT, v));
                return;
            };
            if (comptime is_dict) {
                h.put(try __zy_view_item(@FieldType(T.__ZEntry, "key"), k), try __zy_view_item(@FieldType(T.__ZEntry, "value"), v));
                return;
            }
            const s = snapshot(p);
            s.setIndex(k, v);
            try writeback(p, s);
        }
        fn delitem(p: *anyopaque, k: ZyAny) __zy_RErr!void {
            const s = snapshot(p);
            try __zy_any_delitem_try(s, k);
            try writeback(p, s);
        }
        fn iter(p: *anyopaque) []const ZyAny {
            return snapshot(p).iterSlice();
        }
        fn truth(p: *anyopaque) __zy_RErr!bool {
            return hdr(p).len() != 0;
        }
        const ops = __ZyViewOps{ .snapshot = snapshot, .writeback = writeback, .storage = storage, .shell = shell };
        const vt = __ZyObjVT{
            .typename = if (is_dict) "<class 'dict'>" else if (is_list) "<class 'list'>" else "<class 'set'>",
            .mro = if (is_dict) &[_][]const u8{ "dict", "object" } else if (is_list) &[_][]const u8{ "list", "object" } else &[_][]const u8{ "set", "object" },
            .str = str,
            .repr = str,
            .eq = eq,
            .getattr = getattr,
            .setattr = setattr,
            .vars = vars,
            .call = call,
            .binop = binop,
            .len = len,
            .getitem = getitem,
            .setitem = setitem,
            .delitem = delitem,
            .iter = iter,
            .truth = truth,
            .view = &ops,
        };
    };
    return &F.vt;
}

fn __zy_false_eq(_: *anyopaque, _: *anyopaque) bool {
    return false;
}
fn __zy_noop_setattr(_: *anyopaque, _: []const u8, _: ZyAny) bool {
    return false;
}
fn __zy_empty_vars(_: *anyopaque) ZyDict([]const u8, ZyAny) {
    return ZyDict([]const u8, ZyAny).init();
}

fn __zy_obj_vt(comptime P0: type) *const __ZyObjVT {
    // (A pointer to the object's type, as a dispatcher may name it: the type.)
    if (comptime @typeInfo(P0) == .pointer and @typeInfo(P0).pointer.size == .one) return __zy_obj_vt(@typeInfo(P0).pointer.child);
    const P = P0;
    const F = struct {
        fn str(p: *anyopaque, w: *__ZyBuf) void {
            const o: *P = @ptrCast(@alignCast(p));
            if (comptime !@hasDecl(P, "__zy_pyname") and !@hasDecl(P, "__zy_prints")) {
                if (comptime @hasDecl(P, "__zy_str_m")) return w.writeAll(o.__zy_str_m());
                return rtRepr(p, w);
            }
            __zy_print_one(w, o);
        }
        fn repr(p: *anyopaque, w: *__ZyBuf) void {
            const o: *P = @ptrCast(@alignCast(p));
            if (comptime !@hasDecl(P, "__zy_pyname") and !@hasDecl(P, "__zy_prints")) {
                if (comptime @hasDecl(P, "__zy_repr_m")) return w.writeAll(o.__zy_repr_m());
                return rtRepr(p, w);
            }
            __zy_print_repr(w, o);
        }
        /// Un objeto del runtime (un hash, un lienzo): `<nombre object at 0x…>`.
        fn rtRepr(p: *anyopaque, w: *__ZyBuf) void {
            var buf: [96]u8 = undefined;
            w.writeAll(std.fmt.bufPrint(&buf, "<{s} object at 0x{x}>", .{ __zy_rt_name(P), @intFromPtr(p) }) catch "<object>");
        }
        fn eq(a: *anyopaque, b: *anyopaque) bool {
            if (comptime !@hasDecl(P, "__zy_eq_m")) return false;
            const x: *P = @ptrCast(@alignCast(a));
            const y: *P = @ptrCast(@alignCast(b));
            return if (comptime __zy_by_ptr(P, "__zy_eq_m")) x.__zy_eq_m(y) else x.__zy_eq_m(y.*);
        }
        /// Its class's namespace (one per class: `P` in it).
        const Ns = struct {
            const _class = P;
            var v: ?*ZyDict(ZyAny, ZyAny) = null;
            var mut_ver: u64 = 0;
        };
        const vt = __ZyObjVT{
            .typename = __zy_rt_typename(P),
            .tp_name = if (@hasDecl(P, "__zy_tp_name")) P.__zy_tp_name else null,
            .mro = if (@hasDecl(P, "__zy_mro")) &P.__zy_mro else &[_][]const u8{ __zy_rt_name(P), "object" },
            .py_mro = if (@hasDecl(P, "__zy_py_mro")) &P.__zy_py_mro else &.{},
            .program_class = @hasDecl(P, "__zy_mro") and @hasDecl(P, "__zy_pyname"),
            .no_dict = @hasDecl(P, "__zy_no_dict"),
            .meths = if (@hasDecl(P, "__zy_method_names")) &P.__zy_method_names else if (rtMethods()) __zy_mod.__zy_rt_method_names(P) else &.{},
            .doc = if (@hasDecl(P, "__zy_class_doc")) P.__zy_class_doc else null,
            .cvars = if (@hasDecl(P, "__zy_classvar_names")) &P.__zy_classvar_names else &.{},
            .gen_stop = if (@typeInfo(P) == .@"struct" and (@hasField(P, "__has_ret") or @hasDecl(P, "__zy_gen_handle"))) struct {
                fn f(p: *anyopaque) __zy_RErr {
                    return __zy_gen_stop(@as(*P, @ptrCast(@alignCast(p))));
                }
            }.f else null,
            .as_set = if (@typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_dictview") and P.__zy_view_which != .values) struct {
                fn f(p: *anyopaque) ZyAny {
                    const o: *P = @ptrCast(@alignCast(p));
                    var st = ZySet(ZyAny).init();
                    for (o.slice()) |x| st.add(ZyAny.from(x));
                    return ZyAny.from(st);
                }
            }.f else null,
            .await_fn = if (@hasDecl(__zy_mod, "__zy_task_await") and @typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_pytype") and @hasField(P, "out") and
                (std.mem.eql(u8, P.__zy_pytype, "Task") or std.mem.eql(u8, P.__zy_pytype, "coroutine"))) struct {
                fn f(p: *anyopaque) __zy_RErr!ZyAny {
                    const o: *P = @ptrCast(@alignCast(p));
                    const r = if (comptime std.mem.eql(u8, P.__zy_pytype, "Task")) try __zy_mod.__zy_task_await(o) else try __zy_mod.__zy_coro_await(o);
                    if (comptime @TypeOf(r) == void) return ZyAny.fromNone();
                    return ZyAny.from(r);
                }
            }.f else null,
            .setprop = if (@hasDecl(P, "__zy_setprop_try")) struct {
                fn f(p: *anyopaque, name: []const u8, v: ZyAny) __zy_RErr!bool {
                    return @as(*P, @ptrCast(@alignCast(p))).__zy_setprop_try(name, v);
                }
            }.f else null,
            .delprop = if (@hasDecl(P, "__zy_delprop_try")) struct {
                fn f(p: *anyopaque, name: []const u8) __zy_RErr!bool {
                    return @as(*P, @ptrCast(@alignCast(p))).__zy_delprop_try(name);
                }
            }.f else null,
            .own = if (@hasDecl(P, "__zy_own_dunders")) &P.__zy_own_dunders else &.{},
            .meta = if (@hasDecl(P, "__zy_meta_mro")) &P.__zy_meta_mro else &.{},
            .str = str,
            .repr = repr,
            .eq = if (@hasDecl(P, "__zy_eq_m")) eq else __zy_false_eq,
            .getattr = getattr,
            .getprop_try = if (@typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_getprop_try")) getpropTry else null,
            .setattr = if (__zy_is_fn(P) or @hasDecl(P, "__zy_pyname")) setattr else __zy_noop_setattr,
            .vars = if (@hasDecl(P, "__zy_pyname")) vars else __zy_empty_vars,
            .len = if (@hasDecl(P, "__zy_prints")) lenF else if (@hasDecl(P, "__zy_len_p")) lenU else if (@typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_nd")) lenNd else null,
            .getitem = if (@hasDecl(P, "__zy_prints")) getitemF else if (@hasDecl(P, "__zy_getitem_p")) getitemU else if (@typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_nd")) getitemNd else null,
            .setitem = if (@hasDecl(P, "__zy_setitem_p")) setitemU else if (@hasDecl(P, "__zy_prints") and @hasDecl(P, "set")) setitemF else if (@typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_nd")) setitemNd else null,
            .delitem = if (@hasDecl(P, "__zy_delitem_p")) delitemU else null,
            .callobj = if (@hasDecl(P, "__zy_call_p")) callU else null,
            .iter = if (@hasDecl(P, "__zy_prints")) iterF else if (@hasDecl(P, "__zy_iter_p")) iterU else if (__zy_isGenerator(P)) genIterF else if (__zy_isPosIter(P)) posIterF else if (P == ZyRange) rangeIterF else null,
            .step = if (@hasDecl(P, "__zy_prints") or @hasDecl(P, "__zy_iter_p")) null else if (__zy_isGenerator(P) or __zy_isPosIter(P)) stepF else null,
            .toint = if (@hasDecl(P, "__zy_int_p")) tointF else null,
            .value = if (builtinBased()) dataValue else null,
            .nd_list = if (@typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_nd")) struct {
                fn f(p: *anyopaque) ZyAny {
                    return ZyAny.from(__zy_mod.__zy_arr_tolist(@as(*P, @ptrCast(@alignCast(p))).*));
                }
            }.f else null,
            .hash = if (@hasDecl(P, "__zy_hash_m")) hashF else null,
            .truth = if (@hasDecl(P, "__zy_bool_p")) truthF else if (@typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_nd")) truthNd else null,
            .copy = if (@hasDecl(__zy_mod, "__zy_has_copy") and __zy_mod.__zy_has_copy and @typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_mro") and @hasDecl(P, "__zy_pyname") and !@hasDecl(P, "__zy_value_class")) struct {
                fn f(p: *anyopaque, deep: bool) ZyAny {
                    const o: *P = @ptrCast(@alignCast(p));
                    return ZyAny.from(if (deep) __zy_copy_deepcopy(o) else __zy_copy_copy(o));
                }
            }.f else null,
            .exc_id = if (@hasDecl(P, "__zy_exc_id")) P.__zy_exc_id else 0,
            .unhashable = @hasDecl(P, "__zy_unhashable"),
            .free = if (@typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_mro") and @hasDecl(P, "__zy_pyname") and !@hasDecl(P, "__zy_value_class")) struct {
                fn f(p: *anyopaque) void {
                    __zy_free_value(@as(*P, @ptrCast(@alignCast(p))));
                }
            }.f else null,
            .classown = if (@hasDecl(P, "__zy_classown")) P.__zy_classown else null,
            .classset = if (@hasDecl(P, "__zy_classset")) P.__zy_classset else null,
            .mro_vts = if (@hasDecl(P, "__zy_mro_vts")) &P.__zy_mro_vts else &.{},
            .keys = if (@hasDecl(P, "__zy_mro_keys")) &P.__zy_mro_keys else &.{},
            .ns = if (@hasDecl(P, "__zy_mro") and @hasDecl(P, "__zy_pyname")) &Ns.v else null,
            .mut_ver = if (@hasDecl(P, "__zy_mro") and @hasDecl(P, "__zy_pyname")) &Ns.mut_ver else null,
            .function = @hasDecl(P, "__zy_function") or @hasDecl(P, "__zy_fn_pyname"),
            .binop = if (P == ZyBytes) bytesOp else if (P == __ZyClassObj or P == __ZyUnionType) typeOp else if (@hasDecl(P, "__zy_binop_p") or @hasDecl(P, "__zy_rbinop_p")) userOp else if (@typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_nd")) ndOp else null,
            // Una clase cuyas instancias recibe una extensión de C: sus
            // métodos por nombre (codegen/classes.zig: `emitDynCall`).
            .call = if (@hasDecl(P, "__zy_dyncall")) P.__zy_dyncall else if (__zy_isGenerator(P) or __zy_isPosIter(P)) iterCall else if (@typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_nd")) ndCall else if (rtMethods()) rtCall else null,
            .call_fast = if (@hasDecl(P, "__zy_dyncall_fast")) P.__zy_dyncall_fast else null,
        };
        /// A class of the program built on a built-in type (`class S(str)`,
        /// on `UserString`): its objects are values of it, kept in `data`.
        fn builtinBased() bool {
            if (comptime @typeInfo(P) != .@"struct" or !@hasDecl(P, "__zy_mro") or !@hasDecl(P, "__zy_pyname") or !@hasField(P, "data")) return false;
            const value_types = [_][]const u8{ "int", "float", "complex", "str", "bytes", "bytearray", "tuple", "list", "dict", "set", "frozenset" };
            inline for (P.__zy_mro) |n| inline for (value_types) |t| if (comptime std.mem.eql(u8, n, t)) return true;
            return false;
        }
        fn dataValue(p: *anyopaque) ZyAny {
            return ZyAny.from(@as(*P, @ptrCast(@alignCast(p))).data);
        }
        /// An object of the runtime with methods in its table (a lock).
        fn rtMethods() bool {
            if (comptime @typeInfo(P) != .@"struct" or @hasDecl(P, "__zy_pyname")) return false;
            const R = __zy_mod;
            if (comptime !@hasDecl(R, "__zy_rt_has_methods")) return false;
            return comptime R.__zy_rt_has_methods(P);
        }
        fn rtCall(p: *anyopaque, name: []const u8, args: ZyAny, _: ZyAny) __zy_RErr!ZyAny {
            const R = __zy_mod;
            if (try R.__zy_rt_callmethod(P, @ptrCast(@alignCast(p)), name, args.iterSlice())) |v| return v;
            return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object has no attribute '{s}'", .{ __zy_rt_name(P), name }) catch "AttributeError");
        }
        /// A `math` array held as a dynamic value: its methods by name
        /// (`a = getattr(obj, n); a.astype(math.float64).sum()`).
        fn ndCall(p: *anyopaque, name: []const u8, args: ZyAny, kwargs: ZyAny) __zy_RErr!ZyAny {
            const R = __zy_mod;
            const a: *P = @ptrCast(@alignCast(p));
            const xs = args.iterSlice();
            const kw = kwargs.unview();
            // `math.maximum(a, v)` and kin: element by element, with a number
            // or another array (`__zy_arr_dyn_binop`).
            inline for (.{ .{ "maximum", 'M' }, .{ "fmax", 'M' }, .{ "minimum", 'N' }, .{ "fmin", 'N' } }) |mm| {
                if (xs.len == 1 and std.mem.eql(u8, name, mm[0])) {
                    return R.__zy_arr_dyn_binop(a.*, xs[0], true, mm[1]) orelse __zy_raise(__ZY_TYPE_ERROR, "ufunc '" ++ mm[0] ++ "' did not contain a loop with signature matching types");
                }
            }
            // A reduction, its axis given by position or by name, and
            // `keepdims=True` (the reduced axes stay, of length 1).
            // (By the library's name; `count_nonzero` counts, `amin`/`amax`
            // are `min`/`max`: the static path's names, arrays.zig.)
            inline for (.{ .{ "sum", "sum" }, .{ "prod", "prod" }, .{ "min", "min" }, .{ "amin", "min" }, .{ "max", "max" }, .{ "amax", "max" }, .{ "any", "any" }, .{ "all", "all" }, .{ "mean", "mean" }, .{ "count_nonzero", "count" }, .{ "argmin", "argmin" }, .{ "argmax", "argmax" } }) |nop| {
                if (xs.len <= 1 and std.mem.eql(u8, name, nop[0])) {
                    const ROp = @field(R.ArrRed, nop[1]);
                    const ax: ZyAny = if (xs.len == 1) xs[0] else if (kw == .dict) (kw.asDict().get(ZyAny.from("axis")) orelse ZyAny.fromNone()) else ZyAny.fromNone();
                    const keep = kw == .dict and if (kw.asDict().get(ZyAny.from("keepdims"))) |k| k.truthy() else false;
                    const axv = ax.unview();
                    // (On a vector, axis 0 is the whole array.)
                    if (axv == .none or (comptime P.ndim == 1)) {
                        if (axv != .none) {
                            const i = axv.asI64();
                            if (i != 0 and i != -1) return __zy_raise(__ZY_INDEX_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "axis {d} is out of bounds for array of dimension 1", .{i}) catch "AxisError");
                        }
                        const r = R.__zy_arr_red(ROp, a.*);
                        if (keep) return ZyAny.from(R.__zy_arr_keep_all(P.ndim, r, a.*));
                        return ZyAny.from(r);
                    }
                    const i = axv.asI64();
                    const r = R.__zy_arr_red_axis(ROp, a.*, i);
                    if (keep) return ZyAny.from(R.__zy_arr_keep_axis(P.ndim, r, i));
                    return ZyAny.from(r);
                }
            }
            // An argument given by position (at `i`) or by name.
            const argOf = struct {
                fn f(xs_: []const ZyAny, kw_: ZyAny, i: usize, nm: []const u8) ZyAny {
                    if (xs_.len > i) return xs_[i].unview();
                    if (kw_ == .dict) if (kw_.asDict().get(ZyAny.from(nm))) |v| return v.unview();
                    return ZyAny.fromNone();
                }
            }.f;
            // `math.average(a, axis=None, weights=None)`: along an axis, or of
            // every element (a number); the weights any array-like.
            if (std.mem.eql(u8, name, "average") and xs.len <= 2) {
                const ax = argOf(xs, kw, 0, "axis");
                const w = argOf(xs, kw, 1, "weights");
                const flat = R.__arr_to_dyn(R.__zy_arr_ravel(a.*));
                if (ax == .none) {
                    const r = if (w == .none) R.__zy_arr_average(f64, flat, @as(i64, -1), null) else R.__zy_arr_average(f64, flat, @as(i64, -1), R.__zy_arr_from_any(f64, w));
                    return ZyAny.from(R.__arr_first(r));
                }
                const axi = ax.asI64();
                if (w == .none) return ZyAny.from(R.__zy_arr_average(f64, R.__arr_to_dyn(a.*), axi, null));
                return ZyAny.from(R.__zy_arr_average(f64, R.__arr_to_dyn(a.*), axi, R.__zy_arr_from_any(f64, w)));
            }
            // `std`/`var`, with `ddof` by name (0 if not).
            inline for (.{ "std", "var" }) |op| {
                if (xs.len == 0 and std.mem.eql(u8, name, op)) {
                    const dd: i64 = if (kw == .dict) (if (kw.asDict().get(ZyAny.from("ddof"))) |d| d.unview().asI64() else 0) else 0;
                    return ZyAny.from(@field(R, "__zy_arr_" ++ op)(a.*, dd));
                }
            }
            // `math.clip(a, lo, hi)`: the larger of each item and `lo`, then
            // the smaller of that and `hi` (either None: no bound there).
            if (std.mem.eql(u8, name, "clip") and xs.len <= 2) {
                const lo = argOf(xs, kw, 0, "a_min");
                const hi = argOf(xs, kw, 1, "a_max");
                const none_kw = ZyAny.fromNone();
                var r: ZyAny = if (lo == .none) ZyAny.from(R.__zy_arr_copy(a.*)) else (R.__zy_arr_dyn_binop(a.*, lo, true, 'M') orelse return __zy_raise(__ZY_TYPE_ERROR, "ufunc 'clip' did not contain a loop with signature matching types"));
                if (hi != .none) r = R.__zy_math_dyn("minimum", .{ r, hi }, none_kw);
                return r;
            }
            // `math.cumsum(a, axis)`, `math.cumprod(a, axis)`: of the
            // flattened array without an axis.
            inline for (.{ .{ "cumsum", false }, .{ "cumprod", true } }) |cc| {
                if (std.mem.eql(u8, name, cc[0]) and xs.len <= 1) {
                    const ax = argOf(xs, kw, 0, "axis");
                    if (ax == .none or (comptime P.ndim == 1)) return ZyAny.from(R.__zy_arr_cum(cc[1], a.*));
                    return ZyAny.from(R.__zy_arr_cum_axis(cc[1], a.*, ax.asI64()));
                }
            }
            // `math.nan_to_num(a, nan=0.0, posinf=None, neginf=None)`: the
            // largest finite numbers of its dtype for the infinities not given.
            if (std.mem.eql(u8, name, "nan_to_num") and xs.len <= 1) {
                if (comptime !R.__arr_isF(P.Elem)) return ZyAny.from(R.__zy_arr_copy(a.*));
                const nv = argOf(&.{}, kw, 0, "nan");
                const pv = argOf(&.{}, kw, 0, "posinf");
                const mv = argOf(&.{}, kw, 0, "neginf");
                const big: f64 = @floatCast(std.math.floatMax(P.Elem));
                return ZyAny.from(R.__zy_arr_nan_to_num(a.*, if (nv == .none) 0.0 else nv.asF64(), if (pv == .none) big else pv.asF64(), if (mv == .none) -big else mv.asF64()));
            }
            // `math.nonzero(a)`, `math.where(a)`: the indices of what is not
            // zero, one array per axis (of the rank it has when it runs).
            if ((std.mem.eql(u8, name, "nonzero") or std.mem.eql(u8, name, "where")) and xs.len == 0) {
                var out = ZyList(ZyAny).init();
                if (comptime P.ndim == R.__arr_DYN) {
                    inline for (1..R.__arr_DYN) |r| {
                        if (a.rank == r) {
                            const t = R.__zy_arr_nonzero(R.__arr_dyn_view(r, a.*));
                            inline for (0..r) |d| out.append(ZyAny.from(t[d]));
                        }
                    }
                } else {
                    const t = R.__zy_arr_nonzero(a.*);
                    inline for (0..P.ndim) |d| out.append(ZyAny.from(t[d]));
                }
                return ZyAny{ .tuple = __zy_box_handle(out) };
            }
            // `math.where(c, x, y)`: `x` where `c` is true, else `y`, broadcast
            // together, of the dtype the two give (float64 with a float).
            if (std.mem.eql(u8, name, "where") and xs.len == 2) {
                const x = xs[0].unview();
                const y = xs[1].unview();
                const floatish = struct {
                    fn f(v: ZyAny) bool {
                        if (v == .float) return true;
                        if (v == .obj and v.obj.vt.nd_list != null) if (v.obj.vt.getattr(v.obj.ptr, "dtype")) |d| return d == .str and std.mem.startsWith(u8, d.str, "float");
                        return false;
                    }
                }.f;
                const leaf = struct {
                    fn f(comptime T: type, v: ZyAny) __zy_mod.ZyNd(T, __zy_mod.__arr_DYN) {
                        if (v == .obj or v == .list or v == .tuple) return __zy_mod.__zy_arr_from_any(T, v);
                        return __zy_mod.__arr_as_dyn(T, if (comptime @typeInfo(T) == .float) @as(T, @floatCast(v.asF64())) else @as(T, @intCast(v.asI64())));
                    }
                }.f;
                inline for (.{ f64, i64 }) |T| {
                    if ((T == f64) == (floatish(x) or floatish(y))) {
                        const c = R.__arr_to_dyn(R.__arr_as(T, a.*));
                        return ZyAny.from(R.__zy_arr_map(T, R.__arr_DYN, .{ c, leaf(T, x), leaf(T, y) }, R.__ArrSelK));
                    }
                }
                unreachable;
            }
            // `math.broadcast_to(a, shape)`: a view of the rank the shape has.
            if (std.mem.eql(u8, name, "broadcast_to") and xs.len <= 1) {
                const sh = R.__zy_arr_from_any(i64, argOf(xs, kw, 0, "shape"));
                const m = sh.size();
                inline for (1..7) |M| {
                    if (comptime (P.ndim == R.__arr_DYN or M >= P.ndim)) {
                        if (m == M) return ZyAny.from(R.__zy_arr_broadcast_to(M, a.*, sh));
                    }
                }
                return __zy_raise(__ZY_VALUE_ERROR, "input operand has more dimensions than allowed by the axis remapping");
            }
            if (xs.len == 0) {
                if (std.mem.eql(u8, name, "tolist")) return ZyAny.from(R.__zy_arr_tolist(a.*));
                if (std.mem.eql(u8, name, "copy")) return ZyAny.from(R.__zy_arr_copy(a.*));
                if (std.mem.eql(u8, name, "ravel")) return ZyAny.from(R.__zy_arr_ravel(a.*));
                if (std.mem.eql(u8, name, "flatten")) return ZyAny.from(R.__zy_arr_flatten(a.*));
                // `math.zeros_like(v)` and its kin: of its dtype and shape.
                if (std.mem.eql(u8, name, "zeros_like") or std.mem.eql(u8, name, "empty_like")) return ZyAny.from(R.__zy_arr_full_like(P.Elem, a.*, 0));
                if (std.mem.eql(u8, name, "ones_like")) return ZyAny.from(R.__zy_arr_full_like(P.Elem, a.*, 1));
                // (`math.abs(v)` and the other functions of elements:
                // `__zy_math_dyn`.)
                inline for (R.__arr_named_ops) |op| {
                    if (std.mem.eql(u8, name, op)) return R.__zy_arr_named(op, a.*);
                }
                inline for (R.__arr_pred_ops) |op| {
                    if (std.mem.eql(u8, name, op)) return R.__zy_arr_pred(op, a.*);
                }
                // The reductions that leave NaN out, and the median.
                inline for (.{ "nanmax", "nanmin", "nansum", "nanmean", "median" }) |op| {
                    if (std.mem.eql(u8, name, op)) return ZyAny.from(@field(R, "__zy_arr_" ++ op)(a.*));
                }
                if (std.mem.eql(u8, name, "__abs__")) return R.__zy_arr_named("abs", a.*);
                if (std.mem.eql(u8, name, "__neg__")) return R.__zy_arr_named("negative", a.*);
                // `~a`: the logical not of booleans, the bitwise one of
                // integers; of floats, the library's TypeError.
                if (std.mem.eql(u8, name, "__invert__")) {
                    if (comptime P.Elem == bool) return R.__zy_arr_pred("logical_not", a.*);
                    if (comptime @typeInfo(P.Elem) == .int) return R.__zy_arr_named("invert", a.*);
                    return __zy_raise(__ZY_TYPE_ERROR, "ufunc 'invert' not supported for the input types, and the inputs could not be safely coerced to any supported types according to the casting rule ''safe''");
                }
            }
            // `a.reshape(shape)`, the shape a list or a tuple, or its sizes
            // one by one: an array of rank known when it runs.
            if (std.mem.eql(u8, name, "reshape") and xs.len >= 1) {
                var dims = ZyList(ZyAny).init();
                const one = xs[0].unview();
                if (xs.len == 1 and (one == .list or one == .tuple)) {
                    for (one.iterSlice()) |d| dims.append(d);
                } else for (xs) |d| dims.append(d);
                return ZyAny.from(R.__zy_arr_reshape_dyn(a.*, dims));
            }
            if (std.mem.eql(u8, name, "astype") and xs.len == 1) {
                // The dtype: its name (`math.float32` as a value), or a
                // built-in type (`float`, `int`, `bool`).
                const d = xs[0].unview();
                const dn: []const u8 = if (d == .str) d.str else if (d == .obj and d.obj.vt == __zy_obj_vt(__ZyClassObj)) @as(*__ZyClassObj, @ptrCast(@alignCast(d.obj.ptr))).__name__ else "";
                const key: []const u8 = if (std.mem.eql(u8, dn, "float") or std.mem.eql(u8, dn, "double")) "float64" else if (std.mem.eql(u8, dn, "int") or std.mem.eql(u8, dn, "intp")) "int64" else if (std.mem.eql(u8, dn, "bool_")) "bool" else if (std.mem.eql(u8, dn, "single")) "float32" else dn;
                inline for (.{ f64, f32, i64, i32, i16, i8, u8, u16, u32, u64, bool }) |T| {
                    if (std.mem.eql(u8, key, R.__zy_arr_dtype_name(T))) return ZyAny.from(R.__zy_arr_astype(T, a.*));
                }
                return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "data type '{s}' not understood", .{dn}) catch "TypeError");
            }
            return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object has no attribute '{s}'", .{ __zy_rt_name(P), name }) catch "AttributeError");
        }
        fn getpropTry(p: *anyopaque, name: []const u8) __zy_RErr!?ZyAny {
            const o: *P = @ptrCast(@alignCast(p));
            return o.__zy_getprop_try(name);
        }
        /// An iterator's own methods by name (`it.__next__` held in a
        /// dynamic value).
        fn iterCall(p: *anyopaque, name: []const u8, args: ZyAny, _: ZyAny) __zy_RErr!ZyAny {
            const o: *P = @ptrCast(@alignCast(p));
            const n = args.iterSlice().len;
            if (std.mem.eql(u8, name, "__next__") and n == 0) return ZyAny.from(try __zy_next_try(o));
            if (std.mem.eql(u8, name, "__iter__") and n == 0) return .{ .obj = __ZyObj.of(o) };
            if (comptime __zy_isGenerator(P)) {
                if (std.mem.eql(u8, name, "send") and n == 1) {
                    const S = @typeInfo(@typeInfo(@TypeOf(P.send)).@"fn".params[1].type.?).optional.child;
                    const a = args.iterSlice()[0];
                    return ZyAny.from(try __zy_gen_send(o, if (a == .none) null else __zy_conv_as(S, a)));
                }
                if (std.mem.eql(u8, name, "close") and n == 0) {
                    o.close();
                    return ZyAny.fromNone();
                }
                // `g.throw(exc)` (contextlib's `__exit__`): `exc` raised where
                // the generator waits; its next value, or what it raises.
                if (std.mem.eql(u8, name, "throw") and n >= 1) {
                    __zy_raise_dyn(args.iterSlice()[0], "", 0);
                    // (Ended instead: StopIteration, which `__exit__` takes
                    // as the exception handled.)
                    return ZyAny.from(try __zy_gen_thrown(o));
                }
            }
            return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object has no attribute '{s}'", .{ __zy_rt_name(P), name }) catch "AttributeError");
        }
        /// What is left of an iterator, used up.
        fn posIterF(p: *anyopaque) []const ZyAny {
            const o: *P = @ptrCast(@alignCast(p));
            var out = ZyList(ZyAny).init();
            while (o.next()) |v| out.append(ZyAny.from(v));
            return out.slice();
        }
        /// `int | str`: the union of the types.
        fn typeOp(a: ZyAny, b: ZyAny, op: u8) __zy_RErr!?ZyAny {
            if (op != '|') return null;
            return __zy_type_union(a, b);
        }
        /// `b1 + b2`, `b * n` y comparaciones de bytes dinámicos.
        fn bytesOp(a: ZyAny, b: ZyAny, op: u8) __zy_RErr!?ZyAny {
            const vt_b = __zy_obj_vt(ZyBytes);
            const x: ?[]const u8 = if (a == .obj and a.obj.vt == vt_b) @as(*ZyBytes, @ptrCast(@alignCast(a.obj.ptr))).data else null;
            const y: ?[]const u8 = if (b == .obj and b.obj.vt == vt_b) @as(*ZyBytes, @ptrCast(@alignCast(b.obj.ptr))).data else null;
            // `b' ' in data`, `32 in data`.
            if (op == 'c' and x != null) {
                if (y != null) return ZyAny.from(std.mem.indexOf(u8, x.?, y.?) != null);
                if (b == .int) {
                    const k = b.asI64();
                    return ZyAny.from(k >= 0 and k < 256 and std.mem.indexOfScalar(u8, x.?, @intCast(k)) != null);
                }
                return null;
            }
            if (op == '+' and x != null and y != null) {
                const r = std.mem.concat(__zy_str_alloc(), u8, &.{ x.?, y.? }) catch return null;
                return ZyAny.from(ZyBytes.fromSlice(r));
            }
            if (op == '*' and (x != null) != (y != null)) {
                const d = x orelse y.?;
                const k = (if (x != null) b else a).asI64();
                var out: std.ArrayListUnmanaged(u8) = .empty;
                var i: i64 = 0;
                while (i < k) : (i += 1) out.appendSlice(__zy_str_alloc(), d) catch return null;
                return ZyAny.from(ZyBytes.fromSlice(out.items));
            }
            return null;
        }
        // Un valor del runtime dentro de un dinámico (los bytes que da una
        // extensión de C): `len`, `x[i]` y `for`.
        fn lenF(p: *anyopaque) __zy_RErr!i64 {
            return @as(*P, @ptrCast(@alignCast(p))).len();
        }
        fn getitemF(p: *anyopaque, k: ZyAny) __zy_RErr!ZyAny {
            const o: *P = @ptrCast(@alignCast(p));
            var i = k.asI64();
            const n = o.len();
            if (i < 0) i += n;
            if (i < 0 or i >= n) return __zy_raise(__ZY_INDEX_ERROR, "index out of range");
            return ZyAny.from(o.get(i));
        }
        /// `ba[i] = b` of a `bytearray` held as a dynamic value.
        fn setitemF(p: *anyopaque, k: ZyAny, v: ZyAny) __zy_RErr!void {
            const o: *P = @ptrCast(@alignCast(p));
            var i = k.asI64();
            const n = o.len();
            if (i < 0) i += n;
            if (i < 0 or i >= n) return __zy_raise(__ZY_INDEX_ERROR, "bytearray index out of range");
            const b = v.asI64();
            if (b < 0 or b > 255) return __zy_raise(__ZY_VALUE_ERROR, "byte must be in range(0, 256)");
            o.set(i, b);
        }
        // An object of the program with container dunders (classes.zig
        // `emitItemBridge`).
        /// A `math` array: the length of its first axis (none for one of
        /// rank 0, the library's TypeError).
        fn lenNd(p: *anyopaque) __zy_RErr!i64 {
            const a: *P = @ptrCast(@alignCast(p));
            const rank: usize = if (comptime P.ndim == __zy_mod.__arr_DYN) a.rank else P.ndim;
            if (rank == 0) return __zy_raise(__ZY_TYPE_ERROR, "len() of unsized object");
            return @intCast(__zy_mod.__arr_dim0(a.*));
        }
        fn lenU(p: *anyopaque) __zy_RErr!i64 {
            return P.__zy_len_p(@ptrCast(@alignCast(p)));
        }
        fn iterU(p: *anyopaque) []const ZyAny {
            return P.__zy_iter_p(@ptrCast(@alignCast(p)));
        }
        fn getitemU(p: *anyopaque, k: ZyAny) __zy_RErr!ZyAny {
            return P.__zy_getitem_p(@ptrCast(@alignCast(p)), k);
        }
        fn setitemU(p: *anyopaque, k: ZyAny, v: ZyAny) __zy_RErr!void {
            return P.__zy_setitem_p(@ptrCast(@alignCast(p)), k, v);
        }
        fn callU(p: *anyopaque, a: []const ZyAny, kw: ZyAny) __zy_RErr!ZyAny {
            return P.__zy_call_p(@ptrCast(@alignCast(p)), a, kw);
        }
        fn delitemU(p: *anyopaque, k: ZyAny) __zy_RErr!void {
            return P.__zy_delitem_p(@ptrCast(@alignCast(p)), k);
        }
        fn iterF(p: *anyopaque) []const ZyAny {
            const o: *P = @ptrCast(@alignCast(p));
            var out = ZyList(ZyAny).init();
            var i: i64 = 0;
            while (i < o.len()) : (i += 1) out.append(ZyAny.from(o.get(i)));
            return out.slice();
        }
        /// The truth of a `math` array held as a dynamic value: its one
        /// element's; of more or fewer, the library's ValueError.
        fn truthNd(p: *anyopaque) __zy_RErr!bool {
            return __zy_mod.__zy_arr_truth_try(@as(*P, @ptrCast(@alignCast(p))).*);
        }
        /// `a[k]` of a `math` array held as a dynamic value: the view the
        /// index names (`__zy_arr_view_any`), its element when every axis is
        /// indexed.
        fn getitemNd(p: *anyopaque, k: ZyAny) __zy_RErr!ZyAny {
            const a: *P = @ptrCast(@alignCast(p));
            // (Arrays in the index: the elements they name, a new array.)
            const v = (try __zy_mod.__zy_arr_view_any(a.*, k)) orelse return ZyAny.from(try __zy_mod.__zy_arr_fancy_get_any(a.*, k));
            if (v.rank == 0) return ZyAny.from(v.data[0]);
            return ZyAny.from(v);
        }
        /// `a[k] = v`: `v` (a number, an array, nested lists) broadcast into
        /// the view the index names.
        fn setitemNd(p: *anyopaque, k: ZyAny, v0: ZyAny) __zy_RErr!void {
            const R = __zy_mod;
            const a: *P = @ptrCast(@alignCast(p));
            const E = P.Elem;
            const view = (try R.__zy_arr_view_any(a.*, k)) orelse return R.__zy_arr_fancy_set_any(a.*, k, v0);
            const v = v0.unview();
            if (v.isNumeric()) {
                const x: E = if (comptime @typeInfo(E) == .float) @floatCast(v.asF64()) else if (comptime E == bool) v.truthy() else @intCast(v.asI64());
                R.__zy_arr_into(view, .{x}, R.__ArrId);
                return;
            }
            if (v != .list and v != .tuple and !(v == .obj and v.obj.vt.nd_list != null)) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "float() argument must be a string or a real number, not '{s}'", .{v.pyType()}) catch "TypeError");
            R.__zy_arr_into(view, .{R.__zy_arr_from_any(E, v)}, R.__ArrId);
        }
        /// `a op b` with a `math` array of this type on either side (held as
        /// a dynamic value): the arrays' arithmetic (`__zy_arr_dyn_binop`).
        fn ndOp(a: ZyAny, b: ZyAny, op: u8) __zy_RErr!?ZyAny {
            const R = __zy_mod;
            const vt_self = __zy_obj_vt(P);
            if (a == .obj and a.obj.vt == vt_self) return R.__zy_arr_dyn_binop(@as(*P, @ptrCast(@alignCast(a.obj.ptr))).*, b, true, op);
            if (b == .obj and b.obj.vt == vt_self) return R.__zy_arr_dyn_binop(@as(*P, @ptrCast(@alignCast(b.obj.ptr))).*, a, false, op);
            return null;
        }
        /// `a op b` with an object of this class on either side: its dunder.
        fn userOp(a: ZyAny, b: ZyAny, op: u8) __zy_RErr!?ZyAny {
            const vt_self = __zy_obj_vt(P);
            if (comptime @hasDecl(P, "__zy_binop_p")) if (a == .obj and a.obj.vt == vt_self) {
                const o: *P = @ptrCast(@alignCast(a.obj.ptr));
                if (try o.__zy_binop_p(b, op)) |r| return r;
            };
            if (comptime @hasDecl(P, "__zy_rbinop_p")) if (b == .obj and b.obj.vt == vt_self) {
                const o: *P = @ptrCast(@alignCast(b.obj.ptr));
                if (try o.__zy_rbinop_p(a, op)) |r| return r;
            };
            return null;
        }
        fn tointF(p: *anyopaque) ZyInt {
            const o: *P = @ptrCast(@alignCast(p));
            return o.__zy_int_p();
        }
        fn truthF(p: *anyopaque) __zy_RErr!bool {
            const o: *P = @ptrCast(@alignCast(p));
            return o.__zy_bool_p();
        }
        fn hashF(p: *anyopaque) ZyInt {
            const o: *P = @ptrCast(@alignCast(p));
            return o.__zy_hash_m();
        }
        /// A range held as a dynamic value: its numbers.
        fn rangeIterF(p: *anyopaque) []const ZyAny {
            const r: *ZyRange = @ptrCast(@alignCast(p));
            var out = ZyList(ZyAny).init();
            var i = r.start;
            while (if (r.step > 0) i < r.stop else i > r.stop) : (i += r.step) out.append(ZyAny.from(ZyInt.fromI64(i)));
            return out.slice();
        }
        /// The next item of a generator or an iterator held as a dynamic
        /// value (what its body raises goes out).
        fn stepF(p: *anyopaque) __zy_RErr!?ZyAny {
            const g: *P = @ptrCast(@alignCast(p));
            const r = g.next();
            const v = if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
            return if (v) |x| ZyAny.from(x) else null;
        }
        /// A generator held as a dynamic value: what it still yields.
        fn genIterF(p: *anyopaque) []const ZyAny {
            const g: *P = @ptrCast(@alignCast(p));
            var out = ZyList(ZyAny).init();
            while (__zy_gstep(g)) |v| out.append(ZyAny.from(v));
            return out.slice();
        }
        fn getattr(p: *anyopaque, name: []const u8) ?ZyAny {
            // A function: its attributes (`__zy_fattrs`).
            if (comptime __zy_is_fn(P)) return __zy_getattr_opt(@as(*P, @ptrCast(@alignCast(p))), name);
            // A built-in exception value boxed in ZyAny (e.g. ExceptionGroup sub-exceptions, `__traceback__`).
            if (comptime P == __ZyExcVal) return __zy_getattr_opt(@as(*P, @ptrCast(@alignCast(p))).*, name);
            // A generator boxed in ZyAny (`gi_running`, `gi_suspended`, `gi_frame`).
            if (comptime @typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_gi")) return __zy_getattr_opt(@as(*P, @ptrCast(@alignCast(p))), name);
            // A slice object boxed in ZyAny (`start`, `stop`, `step`).
            if (comptime P == ZySlice) {
                const s: *const ZySlice = @ptrCast(@alignCast(p));
                if (std.mem.eql(u8, name, "start")) return ZyAny.from(__zy_slice_part(s.start));
                if (std.mem.eql(u8, name, "stop")) return ZyAny.from(__zy_slice_part(s.stop));
                if (std.mem.eql(u8, name, "step")) return ZyAny.from(__zy_slice_part(s.step));
                return null;
            }
            // A `math` array held as a dynamic value: its shape, rank, size
            // and dtype.
            if (comptime @typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_nd")) {
                const R = __zy_mod;
                const a: *P = @ptrCast(@alignCast(p));
                if (std.mem.eql(u8, name, "shape")) return ZyAny.from(R.__zy_arr_shape_tuple(a.*));
                if (std.mem.eql(u8, name, "ndim")) return ZyAny.from(ZyInt.fromI64(@intCast(if (P.ndim == R.__arr_DYN) a.rank else P.ndim)));
                if (std.mem.eql(u8, name, "size")) return ZyAny.from(ZyInt.fromI64(@intCast(R.__arr_size_of(a.*))));
                if (std.mem.eql(u8, name, "itemsize")) return ZyAny.from(ZyInt.fromI64(@sizeOf(P.Elem)));
                if (std.mem.eql(u8, name, "nbytes")) return ZyAny.from(ZyInt.fromI64(@intCast(R.__arr_size_of(a.*) * @sizeOf(P.Elem))));
                if (std.mem.eql(u8, name, "dtype")) return ZyAny.from(R.__zy_arr_dtype_name(P.Elem));
                if (std.mem.eql(u8, name, "ctypes")) return ZyAny.from(R.__zy_arr_ctypes(a.*));
                if (std.mem.eql(u8, name, "T")) return ZyAny.from(R.__zy_arr_transpose(a.*));
                return null;
            }
            // An object of the runtime: the attributes of its table.
            if (comptime !@hasDecl(P, "__zy_pyname")) {
                const R = __zy_mod;
                if (comptime @hasDecl(R, "__zy_rt_getattr")) return R.__zy_rt_getattr(P, @ptrCast(@alignCast(p)), name);
                return null;
            }
            // (One that names its Python type too, no class of the program, a
            // property: its table's first.)
            if (comptime !@hasDecl(P, "__zy_mro")) {
                const R = __zy_mod;
                if (comptime @hasDecl(R, "__zy_rt_getattr")) if (R.__zy_rt_getattr(P, @ptrCast(@alignCast(p)), name)) |v| return v;
            }
            const o: *P = @ptrCast(@alignCast(p));
            // An exception of the program: `e.args` unless it has its own.
            if (comptime @hasField(P, "__zy_msg") and !@hasField(P, "args")) {
                if (std.mem.eql(u8, name, "args")) return __zy_uexc_args(o);
            }
            // (Its chain: of the exception it was caught as.)
            if (comptime @hasField(P, "__zy_excv")) {
                inline for (.{ "__cause__", "__context__", "__suppress_context__", "__traceback__" }) |nm| {
                    if (std.mem.eql(u8, name, nm)) return __zy_uexc_chain(nm, o);
                }
            }
            return __zy_getattr_opt(o, name);
        }
        fn setattr(p: *anyopaque, name: []const u8, v: ZyAny) bool {
            if (comptime __zy_is_fn(P)) return __zy_setattr_ok(@as(*P, @ptrCast(@alignCast(p))), name, v);
            if (comptime !@hasDecl(P, "__zy_pyname")) return false;
            return __zy_setattr_ok(@as(*P, @ptrCast(@alignCast(p))), name, v);
        }
        fn vars(p: *anyopaque) ZyDict([]const u8, ZyAny) {
            if (comptime !@hasDecl(P, "__zy_pyname")) return ZyDict([]const u8, ZyAny).init();
            return __zy_vars(@as(*P, @ptrCast(@alignCast(p))));
        }
    };
    return &F.vt;
}
// ── Métodos de los números (src/nummethods.zig) ──────────────────────
fn __zy_num_self(x: anytype) @TypeOf(x) {
    return x;
}
/// `n.__index__()`: the int (a bool is 0 or 1).
fn __zy_int_index(x: anytype) ZyInt {
    const T = @TypeOf(x);
    if (comptime T == ZyInt) return x;
    if (comptime T == bool) return ZyInt.fromI64(@intFromBool(x));
    return ZyInt.fromI64(@intCast(x));
}
fn __zy_int_bit_length(x: anytype) ZyInt {
    // A machine integer: the bits of its magnitude, in one instruction.
    if (comptime @TypeOf(x) != ZyInt) {
        const m = @abs(x);
        return ZyInt.fromI64(@as(i64, @bitSizeOf(@TypeOf(m))) - @as(i64, @clz(m)));
    }
    if (x.isBig()) return ZyInt.fromI64(@intCast(x.bigPtr().toConst().bitCountAbs()));
    return ZyInt.fromI64(64 - @as(i64, @clz(@abs(x.small()))));
}
fn __zy_int_bit_count(x: anytype) ZyInt {
    if (comptime @TypeOf(x) != ZyInt) return ZyInt.fromI64(@popCount(@abs(x)));
    if (x.isBig()) {
        var n: i64 = 0;
        for (x.bigPtr().toConst().limbs) |l| n += @popCount(l);
        return ZyInt.fromI64(n);
    }
    return ZyInt.fromI64(@popCount(@abs(x.small())));
}
/// `n.to_bytes(length, byteorder, signed=...)`, para enteros de cualquier
/// tamaño (complemento a dos).
fn __zy_int_to_bytes_try(x: ZyInt, length: i64, order: []const u8, signed: bool) __zy_RErr!ZyBytes {
    if (length < 0) return __zy_raise(__ZY_VALUE_ERROR, "length argument must be non-negative");
    const little = std.mem.eql(u8, order, "little");
    if (!little and !std.mem.eql(u8, order, "big")) return __zy_raise(__ZY_VALUE_ERROR, "byteorder must be either 'little' or 'big'");
    var m = x.toTemp();
    defer m.deinit();
    const c = m.toConst();
    if (!signed and !c.positive and !c.eqlZero()) return __zy_raise(__ZY_OVERFLOW_ERROR, "can't convert negative int to unsigned");
    const need: usize = if (signed) c.bitCountTwosComp() else c.bitCountAbs();
    const len: usize = @intCast(length);
    if (need > len * 8) return __zy_raise(__ZY_OVERFLOW_ERROR, "int too big to convert");
    const buf = __zy_str_alloc().alloc(u8, len) catch @panic("MemoryError");
    @memset(buf, if (c.positive or c.eqlZero()) 0 else 0xFF);
    if (len > 0) c.writeTwosComplement(buf, if (little) .little else .big);
    return ZyBytes.fromSlice(buf);
}
fn __zy_int_to_bytes(x: ZyInt, length: i64, order: []const u8, signed: bool) ZyBytes {
    return __zy_int_to_bytes_try(x, length, order, signed) catch __zy_unhandled();
}
/// `int.from_bytes(bytes, byteorder, signed=...)`.
fn __zy_int_from_bytes_try(b: anytype, order: []const u8, signed: bool) __zy_RErr!ZyInt {
    const data = try __zy_bytes_of_ints(b);
    const little = std.mem.eql(u8, order, "little");
    if (!little and !std.mem.eql(u8, order, "big")) return __zy_raise(__ZY_VALUE_ERROR, "byteorder must be either 'little' or 'big'");
    if (data.len == 0) return ZyInt.fromI64(0);
    const bits = data.len * 8;
    const Big = std.math.big.int;
    const limbs = __zy_str_alloc().alloc(std.math.big.Limb, Big.calcTwosCompLimbCount(bits)) catch @panic("MemoryError");
    var mut = Big.Mutable{ .limbs = limbs, .len = limbs.len, .positive = true };
    mut.readTwosComplement(data, bits, if (little) .little else .big, if (signed) .signed else .unsigned);
    var man = mut.toConst().toManaged(ZyInt.alloc()) catch @panic("MemoryError");
    return ZyInt.fromManaged(&man);
}
fn __zy_int_from_bytes(b: anytype, order: []const u8, signed: bool) ZyInt {
    return __zy_int_from_bytes_try(b, order, signed) catch __zy_unhandled();
}
fn __zy_int_is_integer(x: ZyInt) bool {
    _ = x;
    return true;
}
fn __zy_int_ratio(x: ZyInt) struct { ZyInt, ZyInt } {
    return .{ x, ZyInt.fromI64(1) };
}
fn __zy_float_is_integer(x: anytype) bool {
    const v: f64 = @floatCast(x);
    return std.math.isFinite(v) and v == @trunc(v);
}
/// `x.hex()`: `0x1.8000000000000p+1`, como Python.
fn __zy_float_hex(x: anytype) []const u8 {
    const v: f64 = @floatCast(x);
    if (std.math.isNan(v)) return "nan";
    if (std.math.isInf(v)) return if (v < 0) "-inf" else "inf";
    const bits: u64 = @bitCast(v);
    const neg = (bits >> 63) != 0;
    const be: i64 = @intCast((bits >> 52) & 0x7ff);
    const mant = bits & ((@as(u64, 1) << 52) - 1);
    var w = __ZyBuf{};
    if (neg) w.writeAll("-");
    if (be == 0 and mant == 0) {
        w.writeAll("0x0.0p+0");
    } else {
        const lead: u8 = if (be == 0) '0' else '1';
        const e: i64 = if (be == 0) -1022 else be - 1023;
        w.print("0x{c}.{x:0>13}p{c}{d}", .{ lead, mant, @as(u8, if (e < 0) '-' else '+'), @abs(e) });
    }
    return __zy_str_dupe(w.bytes());
}
/// `float.fromhex(s)`.
fn __zy_float_fromhex_try(s: []const u8) __zy_RErr!f64 {
    var t = std.mem.trim(u8, s, " \t\n\r");
    var neg = false;
    if (t.len > 0 and (t[0] == '-' or t[0] == '+')) {
        neg = t[0] == '-';
        t = t[1..];
    }
    if (std.ascii.eqlIgnoreCase(t, "inf") or std.ascii.eqlIgnoreCase(t, "infinity")) return if (neg) -std.math.inf(f64) else std.math.inf(f64);
    if (std.ascii.eqlIgnoreCase(t, "nan")) return std.math.nan(f64);
    if (t.len >= 2 and t[0] == '0' and (t[1] == 'x' or t[1] == 'X')) t = t[2..];
    var buf: [512]u8 = undefined;
    const has_p = std.mem.indexOfAny(u8, t, "pP") != null;
    const txt = std.fmt.bufPrint(&buf, "0x{s}{s}", .{ t, if (has_p) "" else "p0" }) catch return __zy_raise(__ZY_VALUE_ERROR, "invalid hexadecimal floating-point string");
    if (t.len == 0 or t[0] == 'p' or t[0] == 'P') return __zy_raise(__ZY_VALUE_ERROR, "invalid hexadecimal floating-point string");
    const v = std.fmt.parseFloat(f64, txt) catch return __zy_raise(__ZY_VALUE_ERROR, "invalid hexadecimal floating-point string");
    return if (neg) -v else v;
}
fn __zy_float_fromhex(s: []const u8) f64 {
    return __zy_float_fromhex_try(s) catch __zy_unhandled();
}
/// `x.as_integer_ratio()`: la fracción exacta, reducida.
fn __zy_float_ratio(x: anytype) struct { ZyInt, ZyInt } {
    return __zy_float_ratio_try(x) catch __zy_unhandled();
}
fn __zy_float_ratio_try(x: anytype) __zy_RErr!struct { ZyInt, ZyInt } {
    const v: f64 = @floatCast(x);
    if (std.math.isInf(v)) return __zy_raise(__ZY_OVERFLOW_ERROR, "cannot convert Infinity to integer ratio");
    if (std.math.isNan(v)) return __zy_raise(__ZY_VALUE_ERROR, "cannot convert NaN to integer ratio");
    if (v == 0) return .{ ZyInt.fromI64(0), ZyInt.fromI64(1) };
    const fr = std.math.frexp(v);
    // v = n * 2**e con n entero de hasta 53 bits.
    var n: i64 = @intFromFloat(std.math.ldexp(fr.significand, 53));
    var e: i64 = fr.exponent - 53;
    while (e < 0 and (n & 1) == 0) {
        n >>= 1;
        e += 1;
    }
    if (e >= 0) return .{ ZyInt.mul(ZyInt.fromI64(n), ZyInt.powi(ZyInt.fromI64(2), ZyInt.fromI64(e))), ZyInt.fromI64(1) };
    return .{ ZyInt.fromI64(n), ZyInt.powi(ZyInt.fromI64(2), ZyInt.fromI64(-e)) };
}

/// `dict(v)` with `v` dynamic: a copy of the dict it holds, or the dict
/// built from the (key, value) pairs of the list or tuple it holds.
/// `dict(*args, **kwargs)`: from the one positional argument there may be
/// (a dict or pairs), then the keywords; more than one is CPython's
/// TypeError.
fn __zy_dict_star(comptime D: type, star: anytype, dstar: anytype) __zy_RErr!D {
    var d = D.init();
    const K = @FieldType(D.__ZEntry, "key");
    const V = @FieldType(D.__ZEntry, "value");
    if (comptime @TypeOf(star) != @TypeOf(null)) {
        const xs = ZyAny.from(star).iterSlice();
        if (xs.len > 1) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "dict expected at most 1 argument, got {d}", .{xs.len}) catch "TypeError");
        if (xs.len == 1) {
            const src = __zy_dyn_dict(xs[0]);
            for (src.items.items) |e| if (e.used) d.put(__zy_conv_as(K, e.key), __zy_conv_as(V, e.value));
        }
    }
    if (comptime @TypeOf(dstar) != @TypeOf(null)) {
        const src = __zy_dyn_dict(ZyAny.from(dstar));
        for (src.items.items) |e| if (e.used) d.put(__zy_conv_as(K, e.key), __zy_conv_as(V, e.value));
    }
    return d;
}
fn __zy_dyn_dict(v0: ZyAny) ZyDict(ZyAny, ZyAny) {
    var d = ZyDict(ZyAny, ZyAny).init();
    // (A subclass of `dict`, `list` or `tuple`: its value.)
    const v = v0.builtinValue();
    switch (v) {
        .dict => {
            const src = v.asDict();
            for (src.items.items) |e| d.put(e.key, e.value);
        },
        .list, .tuple => for (v.seq().items.items) |p| {
            const kv = p.seq();
            if (kv.items.items.len != 2) @panic("ValueError: dictionary update sequence element has wrong length");
            d.put(kv.items.items[0], kv.items.items[1]);
        },
        .obj => {
            // A mapping (an object with `keys()`, `collections.abc.Mapping`):
            // each key with its item; any other iterable: its pairs.
            if (__zy_rt_has(v, "keys")) {
                const ks = __zy_dyn_callmethod_try(v, "keys", .{}, ZyAny.fromNone()) catch __zy_unhandled();
                for (ks.iterSlice()) |k| d.put(k, __zy_any_getitem_try(v, k) catch __zy_unhandled());
            } else for (v.iterSlice()) |p| {
                const kv = p.unpack(2, false) catch __zy_unhandled();
                d.put(kv[0], kv[1]);
            }
        },
        else => @panic("TypeError: cannot convert this object to a dictionary"),
    }
    return d;
}
/// Dentro de `if isinstance(v, C):` con `v` dinámico: lo que guarda, ya
/// con su tipo (el objeto, el texto, el número...).
/// `t[i]` con `i` en ejecución sobre una tupla de Zig: el campo `i`
/// (dinámico si los campos tienen tipos distintos).
fn __zy_TupleAt(comptime dyn: bool, comptime T: type) type {
    const fs = @typeInfo(T).@"struct".fields;
    return if (dyn or fs.len == 0) ZyAny else fs[0].type;
}
fn __zy_tuple_at_try(comptime dyn: bool, t: anytype, i_in: i64) __zy_RErr!__zy_TupleAt(dyn, @TypeOf(t)) {
    const fs = @typeInfo(@TypeOf(t)).@"struct".fields;
    const n: i64 = @intCast(fs.len);
    const i = if (i_in < 0) i_in + n else i_in;
    inline for (fs, 0..) |f, k| {
        if (i == k) return if (dyn) ZyAny.from(@field(t, f.name)) else @field(t, f.name);
    }
    return __zy_raise(__ZY_INDEX_ERROR, "tuple index out of range");
}
fn __zy_tuple_at(comptime dyn: bool, t: anytype, i: i64) __zy_TupleAt(dyn, @TypeOf(t)) {
    return __zy_tuple_at_try(dyn, t, i) catch __zy_unhandled();
}
/// Whether a value of type `T` is an object of a class (a pointer to one,
/// a hierarchy's union of them, maybe None).
fn __zy_holdsObject(comptime T: type) bool {
    if (__zy_isObjPtr(T)) return true;
    if (@typeInfo(T) == .@"union" and @hasDecl(T, "__zy_poly")) return true;
    if (@typeInfo(T) == .optional) return __zy_holdsObject(@typeInfo(T).optional.child);
    return false;
}
fn __zy_dyn_as(comptime T: type, v0: ZyAny) T {
    if (T == ZyAny) return v0;
    // An object of a subclass of a built-in type, where that type goes: its
    // value. (Where an object of a class goes, or one of a hierarchy's,
    // itself.)
    if (comptime !__zy_holdsObject(T)) if (v0 == .obj) if (v0.obj.vt.value) |val| return __zy_dyn_as(T, val(v0.obj.ptr));
    // A typed container held by reference: itself, if it is of this type
    // (the same object); else its items, converted below.
    if (comptime __zy_isTypedContainer(T)) if (v0 == .obj and v0.obj.vt == __zy_view_vt(T)) return @as(*T, @ptrCast(@alignCast(v0.obj.ptr))).*;
    const v = if (comptime __zy_isContainer(T)) v0.builtinValue() else v0;
    if (comptime T == ZyList(ZyAny)) return if (v == .list or v == .tuple) v.seq().* else ZyList(ZyAny).fromSlice(v.iterSlice());
    if (comptime T == ZyDict(ZyAny, ZyAny)) return v.asDict().*;
    if (comptime T == ZySet(ZyAny)) return v.asSet().*;
    // An object of the class (or of a subclass): itself; anything else is
    // no such object (never memory read as one).
    if (comptime __zy_isObjPtr(T)) {
        const P = @typeInfo(T).pointer.child;
        if (v == .obj and (v.obj.vt == __zy_obj_vt(P) or v.obj.vt.isa(__zy_obj_vt(P).mro[0]))) return @ptrCast(@alignCast(v.obj.ptr));
        __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "expected a '{s}' object, got '{s}'", .{ __zy_type_repr_name(__zy_obj_vt(P).typename), __zy_type_repr_name(__zy_dyn_typename(v)) }) catch "TypeError") catch {};
        __zy_unhandled();
    }
    // Una clase con subclases o unión de closures: la variante que es de verdad.
    if (comptime @typeInfo(T) == .@"union") {
        if (comptime @hasDecl(T, "__zy_closure_union")) {
            if (v == .obj) {
                inline for (@typeInfo(T).@"union".fields) |f| {
                    if (comptime f.type != void) {
                        if (v.obj.vt == __zy_obj_vt(f.type))
                            return @unionInit(T, f.name, @as(*f.type, @ptrCast(@alignCast(v.obj.ptr))).*);
                    }
                }
            }
            __zy_raise(__ZY_TYPE_ERROR, "a value of another type where a function is expected") catch {};
            __zy_unhandled();
        }
        inline for (@typeInfo(T).@"union".fields) |f| {
            if (v.obj.vt == __zy_obj_vt(@typeInfo(f.type).pointer.child))
                return @unionInit(T, f.name, @ptrCast(@alignCast(v.obj.ptr)));
        }
        unreachable;
    }
    // A typed bound method (`__ZyBoundM(R, m)`): boxed as itself when
    // `__zy_by_ref` is true, or as a dynamic `__ZyBound` otherwise.
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_bound_name")) {
        if (comptime T.__zy_by_ref) {
            if (v == .obj and v.obj.vt == __zy_obj_vt(T)) return @as(*T, @ptrCast(@alignCast(v.obj.ptr))).*;
        }
        if (comptime @hasDecl(@This(), "__ZyBound")) {
            if (v == .obj and v.obj.vt == __zy_obj_vt(__ZyBound)) {
                const bm: *__ZyBound = @ptrCast(@alignCast(v.obj.ptr));
                if (std.mem.eql(u8, bm.__name__, T.__zy_bound_name))
                    return .{ .__self__ = __zy_dyn_as(@FieldType(T, "__self__"), bm.__self__) };
            }
        }
        __zy_raise(__ZY_TYPE_ERROR, "a value of another type where a bound method is expected") catch {};
        __zy_unhandled();
    }
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_pyname")) {
        const p: *T = @ptrCast(@alignCast(v.obj.ptr));
        return p.*;
    }
    // A function of the program used as a value (`ZyFn`): the one the
    // dynamic value holds (`ZyAny.from` keeps it as an object).
    if (comptime @typeInfo(T) == .@"enum" and @hasDecl(T, "__zy_dyncall")) {
        if (v == .obj and v.obj.vt == __zy_obj_vt(T)) return @as(*T, @ptrCast(@alignCast(v.obj.ptr))).*;
        __zy_raise(__ZY_TYPE_ERROR, "a value of another type where a function is expected") catch {};
        __zy_unhandled();
    }
    // An object of the runtime held by value (bytes, a file...): the one the
    // dynamic value holds, when it is of that type.
    if (comptime @typeInfo(T) == .@"struct" and !__zy_isContainer(T) and !(@typeInfo(T).@"struct".is_tuple) and T != ZyInt) {
        if (v == .obj and v.obj.vt == __zy_obj_vt(T)) return @as(*T, @ptrCast(@alignCast(v.obj.ptr))).*;
        // Text as bytes is not the same value: Python's TypeError.
        if (comptime T == ZyBytes) {
            __zy_raise(__ZY_TYPE_ERROR, "a bytes-like object is required") catch {};
            __zy_unhandled();
        }
    }
    if (comptime T == ZyInt) return if (v == .boolean) ZyInt.fromI64(@intFromBool(v.boolean)) else v.int;
    // A number into a number type of any width: what it holds, converted
    // (an int that does not fit is an OverflowError).
    if (comptime @typeInfo(T) == .int or @typeInfo(T) == .float) return switch (v) {
        .int => |n| __zy_conv_as(T, n),
        .boolean => |b| __zy_conv_as(T, b),
        .float => |f| if (comptime @typeInfo(T) == .float) @floatCast(f) else {
            __zy_raise(__ZY_TYPE_ERROR, "'float' object cannot be interpreted as an integer") catch {};
            __zy_unhandled();
        },
        else => {
            __zy_raise(__ZY_TYPE_ERROR, "a value of another type where a number is expected") catch {};
            __zy_unhandled();
        },
    };
    if (comptime T == bool) return v.boolean;
    if (comptime isStringType(T)) return v.str;
    // A `Ptr[T]` held as its address.
    if (comptime @typeInfo(T) == .pointer and (@typeInfo(T).pointer.size == .many or @typeInfo(T).pointer.size == .c)) return @ptrFromInt(@as(usize, @intCast(v.asI64())));
    // Un opcional: None, o lo que guarda con el tipo de dentro.
    if (comptime @typeInfo(T) == .optional) {
        if (v == .none) return null;
        return __zy_dyn_as(@typeInfo(T).optional.child, v);
    }
    if (comptime T == void) return {};
    // A typed list, set or dict (`setattr` on a `list[Node]` field): built
    // element by element.
    if (comptime @typeInfo(T) == .@"struct" and __zy_isDict(T)) {
        var out = T.init();
        const src = v.asDict();
        for (src.items.items) |e| if (e.used) out.put(__zy_dyn_as(@FieldType(T.__ZEntry, "key"), e.key), __zy_dyn_as(@FieldType(T.__ZEntry, "value"), e.value));
        return out;
    }
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "ElemT") and __zy_isList(T)) {
        var out = T.init();
        for (v.iterSlice()) |e| out.append(__zy_dyn_as(T.ElemT, e));
        return out;
    }
    if (comptime @typeInfo(T) == .@"struct" and __zy_isSet(T)) {
        var out = T.init();
        for (v.iterSlice()) |e| out.add(__zy_dyn_as(@TypeOf(out.items.items[0]), e));
        return out;
    }
    if (comptime T == ZyAny) return v;
    // A tuple of fixed shape (`a, b = t` with `t` dynamic): item by item.
    if (comptime @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) {
        const xs = v.iterSlice();
        const fs = @typeInfo(T).@"struct".fields;
        if (xs.len != fs.len) {
            __zy_raise(__ZY_TYPE_ERROR, "a value of another type") catch {};
            __zy_unhandled();
        }
        var out: T = undefined;
        inline for (fs, 0..) |f, i| @field(out, f.name) = __zy_dyn_as(f.type, xs[i]);
        return out;
    }
    @panic("TypeError: a value of another type");
}

/// `isinstance(x, C)` con `x` dinámico: según lo que guarda. `bool` es
/// también `int`, como en Python.
/// A class held as a value is an instance of `type`, and of its metaclass
/// and that one's bases (`__ZyObjVT.meta`).
fn __zy_class_isa(c: *const __ZyClassObj, name: []const u8) bool {
    if (std.mem.eql(u8, name, "type")) return true;
    if (c.vt) |vt| for (vt.meta) |m| if (std.mem.eql(u8, m, name)) return true;
    return false;
}
fn __zy_dyn_isinstance(v: ZyAny, comptime names: []const []const u8) bool {
    inline for (names) |n| {
        const hit = switch (v) {
            .none => comptime std.mem.eql(u8, n, "NoneType"),
            .int => comptime std.mem.eql(u8, n, "int"),
            .boolean => comptime (std.mem.eql(u8, n, "bool") or std.mem.eql(u8, n, "int")),
            .float => comptime (std.mem.eql(u8, n, "float") or std.mem.eql(u8, n, "floating") or std.mem.eql(u8, n, "float64")),
            .str => comptime std.mem.eql(u8, n, "str"),
            // (A tuple built at run time is a list marked as a tuple.)
            .list => if (v.seq().is_tuple) comptime std.mem.eql(u8, n, "tuple") else if (v.asList().is_deque) comptime std.mem.endsWith(u8, n, "collections_deque") else comptime std.mem.eql(u8, n, "list"),
            // A Counter, a defaultdict, an OrderedDict: a dict of its class.
            .dict => std.mem.eql(u8, n, "dict") or switch (v.asDict().hidx.mode) {
                0 => false,
                __ZyDictMode.counter => std.mem.endsWith(u8, n, "collections_Counter"),
                __ZyDictMode.ordered => std.mem.endsWith(u8, n, "collections_OrderedDict"),
                else => std.mem.endsWith(u8, n, "collections_defaultdict"),
            },
            // A frozenset is not a set (nor the other way round).
            .set => if (v.asSet().frozen) comptime std.mem.eql(u8, n, "frozenset") else comptime std.mem.eql(u8, n, "set"),
            .tuple => comptime std.mem.eql(u8, n, "tuple"),
            // (A typed container by reference: as one of its kind.)
            // (An exception value: by its class's hierarchy.)
            .obj => |o| if (o.vt.view != null) __zy_dyn_isinstance(v.kind(), &.{n}) else if (o.vt == __zy_obj_vt(__ZyClassObj)) __zy_class_isa(@ptrCast(@alignCast(o.ptr)), n) else if (o.vt == __zy_obj_vt(__ZyExcVal)) __zy_exc_isa_name(@as(*__ZyExcVal, @ptrCast(@alignCast(o.ptr))).type_id, n) else if (o.vt == __zy_obj_vt(__ZyExcClass)) comptime std.mem.eql(u8, n, "type") else o.vt.isa(n),
        };
        if (hit or comptime std.mem.eql(u8, n, "object")) return true;
    }
    return false;
}

fn __zy_truthy(v: anytype) bool {
    if (comptime __zy_isObjPtr(@TypeOf(v))) return __zy_truthy(v.*);
    const T = @TypeOf(v);
    if (T == bool) return v;
    if (T == ZyInt) return !v.eq(ZyInt.fromI64(0));
    if (T == ZyAny) return v.truthy();
    if (comptime isStringType(T)) return v.len != 0;
    // None es falso, y si no lo es manda lo que guarda ("" y 0 son falsos).
    if (comptime @typeInfo(T) == .optional) return if (v) |inner| __zy_truthy(inner) else false;
    if (comptime @typeInfo(T) == .@"struct" and @hasField(T, "items")) return @constCast(&v).len() != 0;
    // Sized builtins without an items buffer: false when empty.
    if (T == ZyBytes or T == ZyRange) return v.len() != 0;
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_dictview")) return v.len() != 0;
    // A tuple of fixed length: true unless it is `()`.
    if (comptime @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) return @typeInfo(T).@"struct".fields.len != 0;
    return switch (@typeInfo(T)) {
        .int, .comptime_int => v != 0,
        .float, .comptime_float => v != 0.0,
        .bool => v,
        .null, .void => false,
        else => true,
    };
}

// These eagerly materialize a ZyList from any iterable (a ZyList, a raw
// slice, a ZyRange, or another value exposing `.slice()`), matching the
// observable output of Python's lazy iterators while keeping the result a
// value that the rest of the codebase can iterate, index, and print.

// Normalize any iterable to a slice for internal looping. Returns a slice of
// the element type. ZyList -> backing items; ZyRange -> a materialized slice
// of ZyInt; a raw slice passes through.
fn __zy_as_slice(xs: anytype) @TypeOf(__zy_as_slice_impl(xs)) {
    const r = __zy_as_slice_impl(xs);
    // Going through an iterator uses it up (`list(it)`, `sum(it)`).
    __zy_advance(xs, r.len);
    return r;
}
fn __zy_isPosIter(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "next") and @hasField(T, "pos") and !__zy_isGenerator(T);
}
/// What is left to go through, without using it up: a consumer that stops
/// early (`zip`) takes it and then `__zy_advance`s by what it took.
fn __zy_view(xs: anytype) @TypeOf(__zy_as_slice_impl(xs)) {
    return __zy_as_slice_impl(xs);
}
/// `k` items of an iterator taken (nothing for any other iterable).
fn __zy_advance(xs: anytype, k: usize) void {
    if (comptime __zy_isPosIter(@TypeOf(xs))) xs.pos.* += k;
}
/// Vacía un generador en una lista. Una comprehension consume el generador
/// entero, y Zig no sabe recorrer con `for` algo que no sea un slice, así
/// que se materializa primero (es lo mismo que hace `list(gen)`).
fn __zy_GenElem(comptime __ZG: type) type {
    var R = @typeInfo(@TypeOf(__ZG.next)).@"fn".return_type.?;
    if (@typeInfo(R) == .error_union) R = @typeInfo(R).error_union.payload;
    return @typeInfo(R).optional.child;
}
/// A generator's item when its items are None: what was yielded is made
/// (and dropped).
inline fn __zy_none_item(x: anytype) void {
    _ = x;
}
/// Un paso de un generador. Si su cuerpo lanza, la excepción sale como la
/// de Python (la traza); la forma capturable es `__zy_gen_list_try`.
inline fn __zy_gstep(it: anytype) ?__zy_GenElem(@TypeOf(it.*)) {
    const r = it.next();
    if (comptime @typeInfo(@TypeOf(r)) == .error_union) return r catch __zy_unhandled();
    return r;
}
/// `list(g)` de un generador que puede lanzar: la excepción se propaga.
fn __zy_GenListT(comptime T: type) type {
    return if (__zy_isGenerator(T)) ZyList(__zy_GenElem(T)) else T;
}
fn __zy_gen_list_try(g: anytype) __zy_RErr!__zy_GenListT(@TypeOf(g)) {
    // Ya materializado por otra ruta: tal cual.
    if (comptime !__zy_isGenerator(@TypeOf(g))) return g;
    var it = g;
    var out = ZyList(__zy_GenElem(@TypeOf(g))).init();
    while (try it.next()) |v| out.append(v);
    return out;
}
/// `a, b = g` / `a, *r = g` with `g` a generator: its items as Python takes
/// them. `n` (the targets without a star) and, with a starred target, all
/// the rest; fewer is the ValueError, and so (without a star) is one more.
fn __zy_gen_unpack(g: anytype, n: usize, star: bool) __zy_RErr!ZyList(__zy_GenElem(@TypeOf(g))) {
    var it = g;
    var out = ZyList(__zy_GenElem(@TypeOf(g))).init();
    while (star or out.len() < n) {
        const r = it.next();
        const o = if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
        out.append(o orelse break);
    }
    const got: usize = @intCast(out.len());
    if (got < n) return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "not enough values to unpack (expected {s}{d}, got {d})", .{ if (star) "at least " else "", n, got }) catch "not enough values to unpack");
    if (!star) {
        const r = it.next();
        const o = if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
        if (o != null) return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "too many values to unpack (expected {d})", .{n}) catch "too many values to unpack");
    }
    return out;
}
/// `a, b = xs` / `a, *r = xs` with `xs` a list, or the list of what a str,
/// dict, set or range gives: the ValueError when the count does not fit
/// (`sized`: a list or tuple, whose length "too many" tells, as CPython's).
fn __zy_unpack_seq(xs: anytype, n: usize, star: bool, sized: bool) __zy_RErr!@TypeOf(xs) {
    const got: usize = @intCast(xs.len());
    if (got < n) return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "not enough values to unpack (expected {s}{d}, got {d})", .{ if (star) "at least " else "", n, got }) catch "not enough values to unpack");
    if (!star and got > n) {
        if (sized) return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "too many values to unpack (expected {d}, got {d})", .{ n, got }) catch "too many values to unpack");
        return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "too many values to unpack (expected {d})", .{n}) catch "too many values to unpack");
    }
    return xs;
}
fn __zy_gen_list(g: anytype) ZyList(__zy_GenElem(@TypeOf(g))) {
    var it = g;
    var out = ZyList(__zy_GenElem(@TypeOf(g))).init();
    while (__zy_gstep(&it)) |v| out.append(v);
    return out;
}

/// Un iterador sobre una secuencia ya materializada, con la misma interfaz
/// que un generador (`next()`). Sirve para que `yield from` tenga un solo
/// camino: en Python delega en **cualquier** iterable, no solo en otro
/// generador.
fn __ZySliceIter(comptime __ZT: type) type {
    return struct {
        s: []const __ZT = &.{},
        i: usize = 0,
        fn next(self: *@This()) ?__ZT {
            if (self.i >= self.s.len) return null;
            defer self.i += 1;
            return self.s[self.i];
        }
    };
}

/// El tipo de iterador que corresponde a un iterable: el generador mismo,
/// o un iterador sobre su secuencia.
fn __ZyIterOf(comptime __ZT: type) type {
    if (comptime __zy_isGenerator(__ZT)) return __ZT;
    return __ZySliceIter(__zy_ElemOf(__ZT));
}

/// The sub-iterator of a `yield from`: on the heap for a recursive
/// generator (the field is a pointer to its own struct type).
fn __zy_yfrom_init(comptime F: type, sub: anytype) F {
    // (Already on the heap: a variable of the generator's own type.)
    if (comptime @TypeOf(sub) == F) return sub;
    if (comptime @typeInfo(F) == .pointer) {
        const p = __zy_pool_create(@typeInfo(F).pointer.child);
        p.* = sub;
        return p;
    }
    return __zy_iter_of(sub);
}
/// The next step of `yield from sub`: what was sent to the delegating
/// generator goes on to `sub` (`sub.send(v)`, its `next()` for None), as
/// Python's delegation; an iterator that is no generator takes `next()`.
fn __zy_yfrom_next(sub: anytype, sent: anytype) @TypeOf(sub.*.next()) {
    const S = @typeInfo(@TypeOf(sub)).pointer.child;
    const G = if (comptime @typeInfo(S) == .pointer) @typeInfo(S).pointer.child else S;
    if (comptime @typeInfo(G) == .@"struct" and @hasDecl(G, "send") and @typeInfo(@TypeOf(sent)) == .optional) {
        const P = @typeInfo(@TypeOf(G.send)).@"fn".params[1].type.?;
        const X = @typeInfo(P).optional.child;
        if (sent) |v| return sub.*.send(__zy_conv_as(X, v));
        return sub.*.send(null);
    }
    return sub.*.next();
}
fn __zy_iter_of(xs: anytype) __ZyIterOf(@TypeOf(xs)) {
    const T = @TypeOf(xs);
    if (comptime __zy_isGenerator(T)) return xs;
    return .{ .s = __zy_as_slice(xs) };
}

fn __zy_as_slice_impl(xs: anytype) []const __zy_ElemOf(@TypeOf(xs)) {
    const T = @TypeOf(xs);
    // An optional: what it holds; None is Python's TypeError.
    if (comptime @typeInfo(T) == .optional) {
        if (xs) |v| return __zy_as_slice_impl(v);
        __zy_raise(__ZY_TYPE_ERROR, "'NoneType' object is not iterable") catch {};
        __zy_unhandled();
    }
    // None as a value of its own (what a call that gives nothing gives).
    if (comptime T == void or T == @TypeOf(null)) {
        __zy_raise(__ZY_TYPE_ERROR, "'NoneType' object is not iterable") catch {};
        __zy_unhandled();
    }
    // An object of the program: by its iteration protocol (its table).
    if (comptime __zy_isObjPtr(T) and @hasDecl(@typeInfo(T).pointer.child, "__zy_pyname")) return ZyAny.from(xs).iterSlice();
    // A text file: its lines, with their line endings.
    if (T == __ZyFile) return __zy_file_readlines(xs).items.items;
    // A tuple of one element type: its elements.
    if (comptime @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) {
        var out = ZyList(__zy_ElemOf(T)).init();
        inline for (xs) |x| out.append(x);
        return out.items.items;
    }
    // Un dict se recorre por sus claves.
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "keysList")) return xs.keysList().items.items;
    // Un iterador (`iter(xs)`): lo que le queda.
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "next") and @hasField(T, "pos") and !__zy_isGenerator(T)) return xs.items[xs.pos.*..];
    // Un texto se recorre por caracteres, que en UTF-8 no son bytes
    // sueltos. Va lo primero porque a un literal de texto no se le puede
    // preguntar por `@hasField`.
    if (comptime isStringType(T)) {
        var out = ZyList([]const u8).init();
        var i: usize = 0;
        while (i < xs.len) {
            const n = __zy_utf8_size(xs[i]);
            out.append(xs[i .. i + n]);
            i += n;
        }
        return out.items.items;
    }
    if (comptime @hasField(T, "items") and !__zy_isGenerator(T)) return xs.items.items;
    // A view of a dict: what the dict holds now.
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_dictview")) return xs.slice();
    if (T == ZyRange) {
        var out = ZyList(ZyInt).init();
        var i = xs.start;
        if (xs.step > 0) { while (i < xs.stop) : (i += xs.step) out.append(ZyInt.fromI64(i)); }
        else if (xs.step < 0) { while (i > xs.stop) : (i += xs.step) out.append(ZyInt.fromI64(i)); }
        return out.items.items;
    }
    // Un valor dinámico decide en ejecución qué está recorriendo.
    if (T == ZyAny) return xs.iterSlice();
    // Un generador se agota para poder recorrerlo como una secuencia, que
    // es lo que hacen `enumerate(gen)`, `zip(gen, ...)` y `sorted(gen)`.
    if (comptime __zy_isGenerator(T)) {
        var it = xs;
        var out = ZyList(__zy_GenElem(T)).init();
        while (__zy_gstep(&it)) |v| out.append(v);
        return out.items.items;
    }
    // Bytes: their bytes (Python gives them as ints).
    if (comptime T == ZyBytes) return xs.data;
    if (comptime @typeInfo(T) == .pointer) return xs;
    // Nothing that iterates (a number): Python's TypeError when it runs.
    __zy_not_iterable(xs);
}
/// Python's TypeError for iterating what does not iterate (`for c in 5`).
fn __zy_not_iterable(x: anytype) noreturn {
    const full = __zy_dyn_typename(ZyAny.from(x));
    // (`<class 'int'>`: the name between the quotes.)
    const name = if (std.mem.indexOfScalar(u8, full, '\'')) |a| (if (std.mem.lastIndexOfScalar(u8, full, '\'')) |b| full[a + 1 .. b] else full) else full;
    const msg = std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object is not iterable", .{name}) catch "object is not iterable";
    __zy_raise(__ZY_TYPE_ERROR, msg) catch {};
    __zy_unhandled();
}
// The element type produced by iterating a value of type T.
fn __zy_ElemOf(comptime __ZT: type) type {
    // An optional: what it holds (None does not iterate).
    if (@typeInfo(__ZT) == .optional) return __zy_ElemOf(@typeInfo(__ZT).optional.child);
    // An object of the program: what its `__iter__` gives, of any type.
    if (__zy_isObjPtr(__ZT) and @hasDecl(@typeInfo(__ZT).pointer.child, "__zy_pyname")) return ZyAny;
    if (__ZT == ZyRange) return ZyInt;
    if (@typeInfo(__ZT) == .@"struct" and @hasDecl(__ZT, "__zy_dictview")) return __ZT.Item;
    if (__ZT == ZyAny) return ZyAny;
    // (None, in a branch that never runs: what would iterate it is the
    // TypeError, its items of no type.)
    if (__ZT == void or __ZT == @TypeOf(null)) return ZyAny;
    if (__ZT == ZyBytes) return u8;
    // A text file gives its lines.
    if (__ZT == __ZyFile) return []const u8;
    if (comptime __zy_isGenerator(__ZT)) return __zy_GenElem(__ZT);
    // Recorrer un texto da textos de un carácter: Python no tiene un tipo
    // aparte para el carácter.
    if (comptime isStringType(__ZT)) return []const u8;
    // Un dict da sus claves.
    if (comptime @typeInfo(__ZT) == .@"struct" and @hasDecl(__ZT, "keysList")) return @typeInfo(@TypeOf(__ZT.keysList)).@"fn".return_type.?.ElemT;
    // Un iterador (`iter(xs)`): su elemento.
    if (comptime @typeInfo(__ZT) == .@"struct" and @hasDecl(__ZT, "next") and @hasField(__ZT, "pos") and !__zy_isGenerator(__ZT)) return @typeInfo(@FieldType(__ZT, "items")).pointer.child;
    if (@hasField(__ZT, "items") and !__zy_isGenerator(__ZT)) {
        // `items` is a pointer to the shared ArrayList (see ZyList): walk
        // the field types rather than any value.
        const __ZP = @FieldType(__ZT, "items");
        const __ZAL = if (@typeInfo(__ZP) == .pointer) @typeInfo(__ZP).pointer.child else __ZP;
        return @typeInfo(@FieldType(__ZAL, "items")).pointer.child;
    }
    if (@typeInfo(__ZT) == .pointer) return @typeInfo(__ZT).pointer.child;
    // A tuple: the type of all its items; of items of different types, a
    // dynamic value (as mono's `tupleItemType` gives them).
    if (comptime @typeInfo(__ZT) == .@"struct" and @typeInfo(__ZT).@"struct".is_tuple) {
        const fields = @typeInfo(__ZT).@"struct".fields;
        if (fields.len == 0) return ZyInt;
        for (fields[1..]) |f| if (f.type != fields[0].type) return ZyAny;
        return fields[0].type;
    }
    return __ZT;
}

/// View `xs` as a slice of `E` without consuming iterators. For heterogeneous
/// Zig tuple structs (e.g. `(lam1, lam2, None)` whose elements unify to
/// `?__ZyClosU`, or `(1, 2.5)` unifying to `f64`), converts each field directly
/// at comptime via `__zy_conv_as(E, field)` without boxing through `ZyAny`.
fn __zy_view_as(comptime E: type, xs: anytype) []const E {
    const T = @TypeOf(xs);
    if (comptime @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) {
        const fields = @typeInfo(T).@"struct".fields;
        if (comptime fields.len == 0) return &.{};
        const buf = __zy_coll_alloc().alloc(E, fields.len) catch @panic("MemoryError");
        inline for (fields, 0..) |f, idx| buf[idx] = __zy_conv_as(E, @field(xs, f.name));
        return buf;
    }
    const s = __zy_view(xs);
    if (comptime std.meta.Elem(@TypeOf(s)) == E) return s;
    const buf = __zy_coll_alloc().alloc(E, s.len) catch @panic("MemoryError");
    for (s, 0..) |v, idx| buf[idx] = __zy_conv_as(E, v);
    return buf;
}

// enumerate(it, start) -> list[(int, E)].
fn __zy_enumerate(comptime __ZE: type, xs: anytype, start: i64) ZyList(struct { ZyInt, __ZE }) {
    var out = ZyList(struct { ZyInt, __ZE }).init();
    var i: i64 = start;
    const s = __zy_view_as(__ZE, xs);
    __zy_advance(xs, s.len);
    for (s) |x| { out.append(.{ ZyInt.fromI64(i), x }); i += 1; }
    return out;
}

/// What `zip` took from each of its inputs (`lens`, what each had left)
/// after `n` rounds: each round takes one item from every input in order, and
/// the round that finds the first exhausted input has already taken one from
/// the inputs before it.
fn __zy_zip_took(ins: anytype, lens: []const usize, n: usize) void {
    var first: usize = lens.len;
    for (lens, 0..) |l, k| if (l == n) {
        first = k;
        break;
    };
    inline for (@typeInfo(@TypeOf(ins)).@"struct".fields, 0..) |f, k| {
        __zy_advance(@field(ins, f.name), if (k < first) n + 1 else n);
    }
}
/// An input `zip` takes from item by item: an iterator or a generator (one
/// object, maybe the same one twice: `zip(it, it)`; maybe endless).
fn __zy_zipIsStep(comptime T: type) bool {
    // (A dynamic value may hold an iterator: taken from one item at a time,
    // `__zy_any_iter`, as much as zip takes.)
    return __zy_isPosIter(T) or __zy_isGenerator(T) or T == ZyAny;
}
fn __zy_zipAnyStep(comptime Ins: type) bool {
    inline for (@typeInfo(Ins).@"struct".fields) |f| if (__zy_zipIsStep(f.type)) return true;
    return false;
}
fn __zy_ZipViewsAs(comptime OutT: type, comptime Ins: type) type {
    const fields = @typeInfo(Ins).@"struct".fields;
    const out_fields = @typeInfo(OutT).@"struct".fields;
    var ts: [fields.len]type = undefined;
    for (fields, 0..) |f, k| ts[k] = if (f.type == ZyAny) __ZyAnyIter else if (__zy_zipIsStep(f.type)) void else []const out_fields[k].type;
    return std.meta.Tuple(&ts);
}
/// `zip` as Python's: round after round, one item from each input in
/// order, until one has none.
fn __zy_zip_stepped(comptime T: type, ins: anytype) ZyList(T) {
    var out = ZyList(T).init();
    const fields = @typeInfo(@TypeOf(ins)).@"struct".fields;
    const out_fields = @typeInfo(T).@"struct".fields;
    var views: __zy_ZipViewsAs(T, @TypeOf(ins)) = undefined;
    inline for (fields, 0..) |f, k| {
        if (comptime f.type == ZyAny) views[k] = __zy_any_iter(@field(ins, f.name)) else if (comptime !__zy_zipIsStep(f.type)) views[k] = __zy_view_as(out_fields[k].type, @field(ins, f.name));
    }
    var i: usize = 0;
    outer: while (true) : (i += 1) {
        var t: T = undefined;
        inline for (fields, 0..) |f, k| {
            const x = @field(ins, f.name);
            if (comptime __zy_isPosIter(f.type)) {
                if (x.pos.* >= x.items.len) break :outer;
                t[k] = __zy_conv_as(@TypeOf(t[k]), x.items[x.pos.*]);
                x.pos.* += 1;
            } else if (comptime __zy_isGenerator(f.type)) {
                var g = x;
                t[k] = __zy_conv_as(@TypeOf(t[k]), __zy_gstep(&g) orelse break :outer);
            } else if (comptime f.type == ZyAny) {
                t[k] = __zy_conv_as(@TypeOf(t[k]), (views[k].next() catch __zy_unhandled()) orelse break :outer);
            } else {
                if (i >= views[k].len) break :outer;
                t[k] = views[k][i];
            }
        }
        out.append(t);
    }
    return out;
}
// zip(a, b) -> list[(A, B)], truncating to the shorter input.
fn __zy_zip2(comptime __ZA: type, comptime __ZB: type, a: anytype, b: anytype) ZyList(struct { __ZA, __ZB }) {
    if (comptime __zy_zipIsStep(@TypeOf(a)) or __zy_zipIsStep(@TypeOf(b))) return __zy_zip_stepped(struct { __ZA, __ZB }, .{ a, b });
    var out = ZyList(struct { __ZA, __ZB }).init();
    const sa = __zy_view_as(__ZA, a);
    const sb = __zy_view_as(__ZB, b);
    const n = @min(sa.len, sb.len);
    out.items.ensureTotalCapacity(__zy_alloc_for(struct { __ZA, __ZB }), n) catch @panic("MemoryError");
    var i: usize = 0;
    while (i < n) : (i += 1) out.items.appendAssumeCapacity(.{ sa[i], sb[i] });
    __zy_zip_took(.{ a, b }, &.{ sa.len, sb.len }, n);
    return out;
}

/// `zip(a)`, `zip(a, b, c, d, ...)`: tuplas de tantos elementos como
/// entradas (`T` es el struct de la tupla).
fn __zy_zipn(comptime T: type, ins: anytype) ZyList(T) {
    if (comptime __zy_zipAnyStep(@TypeOf(ins))) return __zy_zip_stepped(T, ins);
    var out = ZyList(T).init();
    const fields = @typeInfo(@TypeOf(ins)).@"struct".fields;
    if (fields.len == 0) return out;
    const out_fields = @typeInfo(T).@"struct".fields;
    var views: __zy_ZipViewsAs(T, @TypeOf(ins)) = undefined;
    var n: usize = std.math.maxInt(usize);
    var lens: [fields.len]usize = undefined;
    inline for (fields, 0..) |f, k| {
        views[k] = __zy_view_as(out_fields[k].type, @field(ins, f.name));
        lens[k] = views[k].len;
        n = @min(n, lens[k]);
    }
    out.items.ensureTotalCapacity(__zy_alloc_for(T), n) catch @panic("MemoryError");
    var i: usize = 0;
    while (i < n) : (i += 1) {
        var t: T = undefined;
        inline for (fields, 0..) |_, k| t[k] = views[k][i];
        out.items.appendAssumeCapacity(t);
    }
    __zy_zip_took(ins, &lens, n);
    return out;
}
/// `zip(*filas)`: las columnas, cada una una tupla (de largo variable).
fn __zy_zip_star(comptime E: type, rows: anytype) ZyList(ZyList(E)) {
    var out = ZyList(ZyList(E)).init();
    const rs = __zy_as_slice(rows);
    if (rs.len == 0) return out;
    // Rows that are iterators (`zip(*[iter(xs)] * 2)`, the same one in
    // each): round after round, one item from each in order.
    if (comptime __zy_isPosIter(@TypeOf(rs[0])) or __zy_isGenerator(@TypeOf(rs[0]))) {
        outer: while (true) {
            var col = ZyList(E).init();
            for (rs) |r| {
                if (comptime __zy_isPosIter(@TypeOf(r))) {
                    if (r.pos.* >= r.items.len) break :outer;
                    col.append(__zy_conv_as(E, r.items[r.pos.*]));
                    r.pos.* += 1;
                } else {
                    var g = r;
                    col.append(__zy_conv_as(E, __zy_gstep(&g) orelse break :outer));
                }
            }
            col.is_tuple = true;
            out.append(col);
        }
        return out;
    }
    var n: usize = std.math.maxInt(usize);
    for (rs) |r| n = @min(n, __zy_view(r).len);
    var i: usize = 0;
    while (i < n) : (i += 1) {
        var col = ZyList(E).init();
        for (rs) |r| col.append(__zy_view_as(E, r)[i]);
        col.is_tuple = true;
        out.append(col);
    }
    return out;
}
/// `zip(..., strict=True)`: todas las entradas del mismo largo, o ValueError.
fn __zy_zip_strict_check(lens: []const usize) __zy_RErr!void {
    for (lens[1..], 2..) |l, k| {
        if (l == lens[0]) continue;
        var buf: [80]u8 = undefined;
        const m = std.fmt.bufPrint(&buf, "zip() argument {d} is {s} than argument 1", .{ k, if (l < lens[0]) "shorter" else "longer" }) catch "zip() arguments differ in length";
        return __zy_raise(__ZY_VALUE_ERROR, __zy_str_alloc().dupe(u8, m) catch m);
    }
}
fn __zy_zip2_strict_try(comptime __ZA: type, comptime __ZB: type, a: anytype, b: anytype) __zy_RErr!ZyList(struct { __ZA, __ZB }) {
    try __zy_zip_strict_check(&.{ __zy_view(a).len, __zy_view(b).len });
    return __zy_zip2(__ZA, __ZB, a, b);
}
fn __zy_zip3_strict_try(comptime __ZA: type, comptime __ZB: type, comptime __ZC: type, a: anytype, b: anytype, c: anytype) __zy_RErr!ZyList(struct { __ZA, __ZB, __ZC }) {
    try __zy_zip_strict_check(&.{ __zy_view(a).len, __zy_view(b).len, __zy_view(c).len });
    return __zy_zip3(__ZA, __ZB, __ZC, a, b, c);
}
// zip(a, b, c) -> list[(__ZA, __ZB, C)].
fn __zy_zip3(comptime __ZA: type, comptime __ZB: type, comptime __ZC: type, a: anytype, b: anytype, c: anytype) ZyList(struct { __ZA, __ZB, __ZC }) {
    if (comptime __zy_zipAnyStep(@TypeOf(.{ a, b, c }))) return __zy_zip_stepped(struct { __ZA, __ZB, __ZC }, .{ a, b, c });
    var out = ZyList(struct { __ZA, __ZB, __ZC }).init();
    const sa = __zy_view(a);
    const sb = __zy_view(b);
    const sc = __zy_view(c);
    const n = @min(sa.len, @min(sb.len, sc.len));
    out.items.ensureTotalCapacity(__zy_alloc_for(struct { __ZA, __ZB, __ZC }), n) catch @panic("MemoryError");
    var i: usize = 0;
    while (i < n) : (i += 1) out.items.appendAssumeCapacity(.{ sa[i], sb[i], sc[i] });
    __zy_zip_took(.{ a, b, c }, &.{ sa.len, sb.len, sc.len }, n);
    return out;
}

// map(f, it) -> list[R]. R is inferred from `f.call(<element>)`, so the
// caller need not know the closure's return type statically. `f` is a
// closure value exposing `.call(x)`.
fn __zy_MapResult(comptime __ZF: type, comptime __ZXS: type) type {
    const E = __zy_ElemOf(__ZXS);
    return @TypeOf(@as(__ZF, undefined).call(@as(E, undefined)));
}
fn __zy_map(f: anytype, xs: anytype) ZyList(__zy_MapResult(@TypeOf(f), @TypeOf(xs))) {
    const __ZR = __zy_MapResult(@TypeOf(f), @TypeOf(xs));
    var out = ZyList(__ZR).init();
    const s = __zy_as_slice(xs);
    out.items.ensureTotalCapacity(__zy_alloc_for(__ZR), s.len) catch @panic("MemoryError");
    for (s) |x| out.items.appendAssumeCapacity(f.call(x));
    return out;
}

/// `map(f, xs)` with a function that raises under a `try` (its `call_try`).
fn __zy_map_try(f: anytype, xs: anytype) __zy_RErr!ZyList(__zy_key_ret(@TypeOf(f), __zy_ElemOf(@TypeOf(xs)))) {
    const __ZR = __zy_key_ret(@TypeOf(f), __zy_ElemOf(@TypeOf(xs)));
    var out = ZyList(__ZR).init();
    const s = __zy_as_slice(xs);
    out.items.ensureTotalCapacity(__zy_alloc_for(__ZR), s.len) catch @panic("MemoryError");
    for (s) |x| out.items.appendAssumeCapacity(try __zy_kcall_try(f, x));
    return out;
}
/// `filter(f, xs)` likewise.
fn __zy_filter_try(f: anytype, xs: anytype) __zy_RErr!ZyList(__zy_ElemOf(@TypeOf(xs))) {
    var out = ZyList(__zy_ElemOf(@TypeOf(xs))).init();
    for (__zy_as_slice(xs)) |x| {
        if (__zy_truthy(try __zy_kcall_try(f, x))) out.append(x);
    }
    return out;
}
// filter(f, it) -> list[E], keeping x where f(x) is truthy. The element
// type is inferred from the iterable.
fn __zy_filter(f: anytype, xs: anytype) ZyList(__zy_ElemOf(@TypeOf(xs))) {
    const E = __zy_ElemOf(@TypeOf(xs));
    var out = ZyList(E).init();
    const s = __zy_as_slice(xs);
    for (s) |x| { if (__zy_truthy(f.call(x))) out.append(x); }
    return out;
}

// any(it) / all(it): streaming truthiness reduction with early short-circuit
// (never materializes generators, iterators, or ranges into a list).
fn __zy_any(xs: anytype) bool {
    const T = @TypeOf(xs);
    if (comptime __zy_isGenerator(T)) {
        var it = xs;
        while (__zy_gstep(&it)) |x| { if (__zy_truthy(x)) return true; }
        return false;
    }
    if (comptime __zy_isPosIter(T)) {
        var it = xs;
        while (it.next()) |x| { if (__zy_truthy(x)) return true; }
        return false;
    }
    if (comptime T == ZyRange) {
        var i = xs.start;
        if (xs.step > 0) { while (i < xs.stop) : (i += xs.step) { if (i != 0) return true; } }
        else if (xs.step < 0) { while (i > xs.stop) : (i += xs.step) { if (i != 0) return true; } }
        return false;
    }
    if (comptime T == ZyAny) {
        var it = __zy_any_iter(xs);
        while (it.next() catch __zy_unhandled()) |x| { if (x.truthy()) return true; }
        return false;
    }
    const s = __zy_as_slice(xs);
    for (s) |x| { if (__zy_truthy(x)) return true; }
    return false;
}
fn __zy_all(xs: anytype) bool {
    const T = @TypeOf(xs);
    if (comptime __zy_isGenerator(T)) {
        var it = xs;
        while (__zy_gstep(&it)) |x| { if (!__zy_truthy(x)) return false; }
        return true;
    }
    if (comptime __zy_isPosIter(T)) {
        var it = xs;
        while (it.next()) |x| { if (!__zy_truthy(x)) return false; }
        return true;
    }
    if (comptime T == ZyRange) {
        var i = xs.start;
        if (xs.step > 0) { while (i < xs.stop) : (i += xs.step) { if (i == 0) return false; } }
        else if (xs.step < 0) { while (i > xs.stop) : (i += xs.step) { if (i == 0) return false; } }
        return true;
    }
    if (comptime T == ZyAny) {
        var it = __zy_any_iter(xs);
        while (it.next() catch __zy_unhandled()) |x| { if (!x.truthy()) return false; }
        return true;
    }
    const s = __zy_as_slice(xs);
    for (s) |x| { if (!__zy_truthy(x)) return false; }
    return true;
}

// sum(it, start): numeric reduction beginning at `start`.
/// Lo que produce un generador (sin el opcional ni el error).
fn __zy_SendT(comptime G: type) type {
    const R = @typeInfo(@TypeOf(G.send)).@"fn".return_type.?;
    const O = if (@typeInfo(R) == .error_union) @typeInfo(R).error_union.payload else R;
    return @typeInfo(O).optional.child;
}
/// `g.send(v)`: el siguiente valor, o StopIteration si ya terminó.
fn __zy_gen_send(g: anytype, v: anytype) __zy_RErr!__zy_SendT(@TypeOf(g.*)) {
    const r = if (comptime @typeInfo(@typeInfo(@TypeOf(@TypeOf(g.*).send)).@"fn".return_type.?) == .error_union) try g.send(v) else g.send(v);
    return r orelse __zy_gen_stop(g);
}
/// The StopIteration that tells an iterator ended; of a generator that
/// returned a value (`return "x"`), with it (`StopIteration.value`,
/// its `args`), as Python's.
/// A generator's state, on the heap (its handle is the generator).
fn __zy_gen_alloc(comptime S: type) *S {
    return __zy_coll_alloc().create(S) catch @panic("MemoryError");
}
fn __zy_gen_stop(g: anytype) __zy_RErr {
    const G = @typeInfo(@TypeOf(g)).pointer.child;
    // (A generator: of the state its handle points to.)
    if (comptime @typeInfo(G) == .@"struct" and @hasDecl(G, "__zy_gen_handle")) return __zy_gen_stop(g.p);
    if (comptime @typeInfo(G) == .@"struct" and @hasField(G, "__has_ret")) if (g.__has_ret and !__zy_is_none(g.__ret)) {
        const e = __zy_raise(__ZY_STOP_ITERATION, __zy_str(g.__ret));
        __zy_exc_set_args(.{g.__ret});
        return e;
    };
    return __zy_raise(__ZY_STOP_ITERATION, "");
}
/// `g.throw(e)`: the next value the generator gives after taking `e`;
/// StopIteration when it ends instead (Python's), with what it returned.
fn __zy_gen_thrown(g: anytype) __zy_RErr!@typeInfo(@typeInfo(@typeInfo(@TypeOf(@TypeOf(g.*).throw)).@"fn".return_type.?).error_union.payload).optional.child {
    const v = try g.throw();
    return v orelse __zy_gen_stop(g);
}
/// ¿Tiene la clase el `__add__` entre dos de sus objetos (`sum`)?
fn __zy_hasAddM(comptime E: type) bool {
    const O = if (@typeInfo(E) == .pointer and @typeInfo(E).pointer.size == .one) @typeInfo(E).pointer.child else E;
    return @typeInfo(O) == .@"struct" and @hasDecl(O, "__zy_add_m");
}
fn __zy_addM(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    // (An object of the program: what its `__add__` gives, on the objects.)
    return a.__zy_add_m(b);
}
/// `sum(objetos)`: `0 + a + b + ...` con su `__add__` (el `0` inicial es
/// el elemento neutro: se empieza por el primero; sin ninguno, el valor
/// a ceros de la clase).
fn __zy_sum_objs(comptime E: type, s: []const E) E {
    // Values of no fixed type: `0 + x0 + x1 + ...` as Python adds them
    // (`x0.__radd__(0)` first; `sum([])` is 0).
    if (comptime E == ZyAny) {
        var t = ZyAny.from(ZyInt.fromI64(0));
        for (s) |x| t = t.arith(x, '+');
        return t;
    }
    if (s.len == 0) {
        if (comptime @typeInfo(E) == .pointer) {
            const r = __zy_pool_create(@typeInfo(E).pointer.child);
            r.* = __zy_zero_of(@typeInfo(E).pointer.child);
            return r;
        }
        return std.mem.zeroes(E);
    }
    var total = s[0];
    for (s[1..]) |x| total = __zy_addM(total, x);
    return total;
}
/// `sum(xs, start)`: of the start's type, or of no fixed type when the
/// items have none (`sum(v, 0)` of a dynamic `v`).
fn __zy_SumStartOf(comptime X: type, comptime S: type) type {
    if (S != ZyAny and !__zy_hasAddM(S) and __zy_ElemOf(X) == ZyAny) return ZyAny;
    return S;
}

fn __zy_sum_start(xs: anytype, start: anytype) __zy_SumStartOf(@TypeOf(xs), @TypeOf(start)) {
    if (comptime __zy_SumStartOf(@TypeOf(xs), @TypeOf(start)) != @TypeOf(start)) return __zy_sum_start(xs, ZyAny.from(start));
    const T = @TypeOf(xs);
    const S = @TypeOf(start);
    // Stream generators, iterators, ranges, and boxed dynamic iterators in O(1) memory.
    if (comptime __zy_isGenerator(T) or __zy_isPosIter(T) or T == ZyRange or T == ZyAny) {
        var it = if (comptime T == ZyAny) __zy_any_iter(xs) else if (comptime T == ZyRange) xs.iter() else xs;
        if (comptime __zy_hasAddM(S)) {
            var total = start;
            while (if (comptime T == ZyAny) (it.next() catch __zy_unhandled()) else if (comptime __zy_isGenerator(T)) __zy_gstep(&it) else it.next()) |x| total = __zy_addM(total, x);
            return total;
        }
        if (comptime @typeInfo(S) == .@"struct" and @hasDecl(S, "ctrBin")) {
            var total = start;
            while (if (comptime T == ZyAny) (it.next() catch __zy_unhandled()) else if (comptime __zy_isGenerator(T)) __zy_gstep(&it) else it.next()) |x| total = total.ctrBin(__zy_conv_as(S, x), '+');
            return total;
        }
        if (comptime __zy_isContainer(S) and @hasDecl(S, "extend")) {
            var out = start.copy();
            while (if (comptime T == ZyAny) (it.next() catch __zy_unhandled()) else if (comptime __zy_isGenerator(T)) __zy_gstep(&it) else it.next()) |x| out.extend(x);
            return out;
        }
        if (comptime S == ZyAny) {
            var acc = __ZyAnySum.init(start);
            while (if (comptime T == ZyAny) (it.next() catch __zy_unhandled()) else if (comptime __zy_isGenerator(T)) __zy_gstep(&it) else it.next()) |x| acc.add(ZyAny.from(x));
            return acc.finish();
        }
        if (comptime S == ZyInt) {
            var total = start;
            var acc: i128 = 0;
            while (if (comptime T == ZyAny) (it.next() catch __zy_unhandled()) else if (comptime __zy_isGenerator(T)) __zy_gstep(&it) else it.next()) |x| {
                const zi = __zy_zint(x);
                if (zi.isBig()) {
                    total = ZyInt.add(total, zi);
                } else {
                    const o = @addWithOverflow(acc, @as(i128, zi.small()));
                    if (o[1] != 0) {
                        total = ZyInt.add(total, ZyInt.fromI128(acc));
                        acc = zi.small();
                    } else acc = o[0];
                }
            }
            return if (acc == 0) total else ZyInt.add(total, ZyInt.fromI128(acc));
        }
        if (comptime S == f64) {
            var total: f64 = start;
            var c: f64 = 0.0;
            while (if (comptime T == ZyAny) (it.next() catch __zy_unhandled()) else if (comptime __zy_isGenerator(T)) __zy_gstep(&it) else it.next()) |x| {
                const v: f64 = __zy_toF64(x);
                const t = total + v;
                if (std.math.isFinite(t)) {
                    if (@abs(total) >= @abs(v)) c += (total - t) + v else c += (v - t) + total;
                } else c = 0.0;
                total = t;
            }
            return total + c;
        }
        var total = start;
        while (if (comptime T == ZyAny) (it.next() catch __zy_unhandled()) else if (comptime __zy_isGenerator(T)) __zy_gstep(&it) else it.next()) |x| total += x;
        return total;
    }
    const s = __zy_as_slice(xs);
    var total = start;
    if (comptime __zy_hasAddM(S)) {
        for (s) |x| total = __zy_addM(total, x);
        return total;
    }
    // `sum(counters, Counter())`: their counts added, as `+` of Counters.
    if (comptime @typeInfo(S) == .@"struct" and @hasDecl(S, "ctrBin")) {
        for (s) |x| total = total.ctrBin(__zy_conv_as(S, x), '+');
        return total;
    }
    // `sum(listas, [])`: una lista nueva con todas, una tras otra.
    if (comptime __zy_isContainer(S) and @hasDecl(S, "extend")) {
        var out = start.copy();
        for (s) |x| out.extend(x);
        return out;
    }
    if (comptime S == ZyAny) {
        // (A start of no fixed type: `+` of whatever it holds, with Neumaier
        // compensated float summation when summing floats.)
        if (comptime @TypeOf(s) == []const ZyAny or @TypeOf(s) == []ZyAny) {
            return __zy_sum_any_slice(s, start);
        }
        var acc = __ZyAnySum.init(start);
        for (s) |x| acc.add(ZyAny.from(x));
        return acc.finish();
    } else if (comptime S == ZyInt) {
        if (comptime @TypeOf(s) == []const ZyInt or @TypeOf(s) == []ZyInt) return __zy_sum_zint_slice(s, start);
        for (s) |x| total = total.add(__zy_zint(x));
    } else if (comptime S == f64 and (@TypeOf(s) == []const f64 or @TypeOf(s) == []f64)) {
        total = __zy_fsum_slice(s, start);
    } else {
        for (s) |x| total += x;
    }
    return total;
}

// Streaming min/max core over any iterable (generator, iterator, range, ZyAny,
// or slice) in O(1) memory, returning null when the iterable is empty.
fn __zy_minmax_opt(comptime is_min: bool, xs: anytype) __zy_RErr!?__zy_ElemOf(@TypeOf(xs)) {
    const T = @TypeOf(xs);
    const E = __zy_ElemOf(T);
    if (comptime T == ZyRange) {
        const n = xs.len();
        if (n <= 0) return null;
        const last = xs.start + (n - 1) * xs.step;
        return ZyInt.fromI64(if (is_min) (if (xs.step > 0) xs.start else last) else (if (xs.step > 0) last else xs.start));
    }
    if (comptime __zy_isGenerator(T) or __zy_isPosIter(T)) {
        var it = xs;
        var best: ?E = null;
        while (if (comptime __zy_isGenerator(T)) __zy_gstep(&it) else it.next()) |x| {
            if (best == null or (if (is_min) __zy_lt(x, best.?) else __zy_lt(best.?, x))) best = x;
        }
        return best;
    }
    if (comptime T == ZyAny) {
        var it = __zy_any_iter(xs);
        var best: ?ZyAny = null;
        while (try it.next()) |x| {
            if (best == null or (if (is_min) __zy_lt(x, best.?) else __zy_lt(best.?, x))) best = x;
        }
        return best;
    }
    const s = __zy_as_slice(xs);
    if (s.len == 0) return null;
    var best = s[0];
    for (s[1..]) |x| {
        if (if (is_min) __zy_lt(x, best) else __zy_lt(best, x)) best = x;
    }
    return best;
}

fn __zy_minmax_key_opt(comptime is_min: bool, comptime try_key: bool, xs: anytype, f: anytype) __zy_RErr!?__zy_ElemOf(@TypeOf(xs)) {
    const T = @TypeOf(xs);
    const E = __zy_ElemOf(T);
    const K = if (try_key) __zy_key_ret(@TypeOf(f), E) else @TypeOf(f.call(@as(E, undefined)));
    if (comptime __zy_isGenerator(T) or __zy_isPosIter(T) or T == ZyRange or T == ZyAny) {
        var it = if (comptime T == ZyAny) __zy_any_iter(xs) else if (comptime T == ZyRange) xs.iter() else xs;
        var has = false;
        var best: E = undefined;
        var best_k: K = undefined;
        while (if (comptime T == ZyAny) try it.next() else if (comptime __zy_isGenerator(T)) __zy_gstep(&it) else it.next()) |x| {
            const k = if (try_key) try __zy_kcall_try(f, x) else f.call(x);
            if (!has or (if (is_min) __zy_lt(k, best_k) else __zy_lt(best_k, k))) {
                best = x;
                best_k = k;
                has = true;
            }
        }
        return if (has) best else null;
    }
    const s = __zy_as_slice(xs);
    if (s.len == 0) return null;
    var best = s[0];
    var best_k: K = if (try_key) try __zy_kcall_try(f, best) else f.call(best);
    for (s[1..]) |x| {
        const k = if (try_key) try __zy_kcall_try(f, x) else f.call(x);
        if (if (is_min) __zy_lt(k, best_k) else __zy_lt(best_k, k)) {
            best = x;
            best_k = k;
        }
    }
    return best;
}

// min/max over an iterable (no key). Panics on an empty iterable, matching
// Python's ValueError.
/// `min(xs)` / `max(xs)` under a `try`: an empty one is the ValueError it
/// can catch.
fn __zy_min_iter_try(xs: anytype) __zy_RErr!__zy_ElemOf(@TypeOf(xs)) {
    return (try __zy_minmax_opt(true, xs)) orelse __zy_raise(__ZY_VALUE_ERROR, "min() iterable argument is empty");
}
fn __zy_max_iter_try(xs: anytype) __zy_RErr!__zy_ElemOf(@TypeOf(xs)) {
    return (try __zy_minmax_opt(false, xs)) orelse __zy_raise(__ZY_VALUE_ERROR, "max() iterable argument is empty");
}
fn __zy_min_iter(xs: anytype) __zy_ElemOf(@TypeOf(xs)) {
    return (__zy_minmax_opt(true, xs) catch __zy_unhandled()) orelse @panic("ValueError: min() iterable argument is empty");
}
fn __zy_max_iter(xs: anytype) __zy_ElemOf(@TypeOf(xs)) {
    return (__zy_minmax_opt(false, xs) catch __zy_unhandled()) orelse @panic("ValueError: max() iterable argument is empty");
}
// min/max over an iterable with a default returned for an empty sequence.
fn __zy_min_iter_def(xs: anytype, default: anytype) @TypeOf(default) {
    const best = (__zy_minmax_opt(true, xs) catch __zy_unhandled()) orelse return default;
    return __zy_conv_as(@TypeOf(default), best);
}
fn __zy_max_iter_def(xs: anytype, default: anytype) @TypeOf(default) {
    const best = (__zy_minmax_opt(false, xs) catch __zy_unhandled()) orelse return default;
    return __zy_conv_as(@TypeOf(default), best);
}

// min/max over an iterable with a key function and a default for empties.
// `f` exposes `.call(x)` returning a comparable key.
fn __zy_min_key(xs: anytype, f: anytype, default: anytype) @TypeOf(default) {
    const best = (__zy_minmax_key_opt(true, false, xs, f) catch __zy_unhandled()) orelse return default;
    return __zy_conv_as(@TypeOf(default), best);
}
fn __zy_max_key(xs: anytype, f: anytype, default: anytype) @TypeOf(default) {
    const best = (__zy_minmax_key_opt(false, false, xs, f) catch __zy_unhandled()) orelse return default;
    return __zy_conv_as(@TypeOf(default), best);
}

// min/max with a key but no default: panics on empty, returns the element.
fn __zy_min_key_nd(xs: anytype, f: anytype) __zy_ElemOf(@TypeOf(xs)) {
    return (__zy_minmax_key_opt(true, false, xs, f) catch __zy_unhandled()) orelse @panic("ValueError: min() iterable argument is empty");
}
fn __zy_max_key_nd(xs: anytype, f: anytype) __zy_ElemOf(@TypeOf(xs)) {
    return (__zy_minmax_key_opt(false, false, xs, f) catch __zy_unhandled()) orelse @panic("ValueError: max() iterable argument is empty");
}

// sorted(it, key=f, reverse=r): a fresh ZyList sorted by the key function
// using Decorate-Sort-Undecorate (exact N key invocations, matching CPython).
fn __zy_sorted_key(comptime __ZE: type, xs: anytype, f: anytype, reverse: bool) ZyList(__ZE) {
    const out = __zy_list_copy(__ZE, xs);
    const items = out.items.items;
    if (items.len <= 1) return out;
    const K = @TypeOf(f.call(@as(__ZE, undefined)));
    const ka = __zy_alloc_for(K);
    const keys = ka.alloc(K, items.len) catch @panic("MemoryError");
    defer ka.free(keys);
    for (items, 0..) |x, i| keys[i] = f.call(x);
    const ia = __zy_alloc_for(usize);
    const idx = ia.alloc(usize, items.len) catch @panic("MemoryError");
    defer ia.free(idx);
    for (idx, 0..) |*v, i| v.* = i;
    const Ctx = struct {
        keys: []K,
        rev: bool,
        fn less(c: @This(), a: usize, b: usize) bool {
            return if (c.rev) __zy_lt(c.keys[b], c.keys[a]) else __zy_lt(c.keys[a], c.keys[b]);
        }
    };
    std.mem.sort(usize, idx, Ctx{ .keys = keys, .rev = reverse }, Ctx.less);
    const ea = __zy_alloc_for(__ZE);
    const tmp = ea.dupe(__ZE, items) catch @panic("MemoryError");
    defer ea.free(tmp);
    for (idx, 0..) |j, i| items[i] = tmp[j];
    return out;
}

// The same with a key function that raises under a `try` (its
// `call_try`): every key first (as CPython does), so an exception leaves
// before anything is sorted.
/// What the key function `F` gives for an item of type `X`.
fn __zy_key_ret(comptime F: type, comptime X: type) type {
    return @typeInfo(@TypeOf(@as(F, undefined).call_try(@as(X, undefined)))).error_union.payload;
}
/// `f.call_try(x)` (its specialization for the item's type).
inline fn __zy_kcall_try(f: anytype, x: anytype) __zy_RErr!__zy_key_ret(@TypeOf(f), @TypeOf(x)) {
    return f.call_try(x);
}
fn __zy_sorted_key_try(comptime __ZE: type, xs: anytype, f: anytype, reverse: bool) __zy_RErr!ZyList(__ZE) {
    const out = __zy_list_copy(__ZE, xs);
    const items = out.items.items;
    if (items.len <= 1) return out;
    const K = __zy_key_ret(@TypeOf(f), __ZE);
    const ka = __zy_alloc_for(K);
    const keys = ka.alloc(K, items.len) catch @panic("MemoryError");
    defer ka.free(keys);
    for (items, 0..) |x, i| keys[i] = try __zy_kcall_try(f, x);
    const ia = __zy_alloc_for(usize);
    const idx = ia.alloc(usize, items.len) catch @panic("MemoryError");
    defer ia.free(idx);
    for (idx, 0..) |*v, i| v.* = i;
    const Ctx = struct {
        keys: []K,
        rev: bool,
        fn less(c: @This(), a: usize, b: usize) bool {
            return if (c.rev) __zy_lt(c.keys[b], c.keys[a]) else __zy_lt(c.keys[a], c.keys[b]);
        }
    };
    std.mem.sort(usize, idx, Ctx{ .keys = keys, .rev = reverse }, Ctx.less);
    const ea = __zy_alloc_for(__ZE);
    const tmp = ea.dupe(__ZE, items) catch @panic("MemoryError");
    defer ea.free(tmp);
    for (idx, 0..) |j, i| items[i] = tmp[j];
    return out;
}
fn __zy_min_key_try(xs: anytype, f: anytype, default: anytype) __zy_RErr!@TypeOf(default) {
    return __zy_minmax_key_try(true, xs, f, default);
}
fn __zy_max_key_try(xs: anytype, f: anytype, default: anytype) __zy_RErr!@TypeOf(default) {
    return __zy_minmax_key_try(false, xs, f, default);
}
fn __zy_minmax_key_try(comptime is_min: bool, xs: anytype, f: anytype, default: anytype) __zy_RErr!@TypeOf(default) {
    const best = (try __zy_minmax_key_opt(is_min, true, xs, f)) orelse return default;
    return __zy_conv_as(@TypeOf(default), best);
}
fn __zy_min_key_nd_try(xs: anytype, f: anytype) __zy_RErr!__zy_ElemOf(@TypeOf(xs)) {
    return (try __zy_minmax_key_opt(true, true, xs, f)) orelse __zy_raise(__ZY_VALUE_ERROR, "min() iterable argument is empty");
}
fn __zy_max_key_nd_try(xs: anytype, f: anytype) __zy_RErr!__zy_ElemOf(@TypeOf(xs)) {
    return (try __zy_minmax_key_opt(false, true, xs, f)) orelse __zy_raise(__ZY_VALUE_ERROR, "max() iterable argument is empty");
}

// sorted(it, reverse=r): a fresh ZyList sorted by natural order.
fn __zy_sorted_rev(comptime __ZE: type, xs: anytype, reverse: bool) ZyList(__ZE) {
    const out = __zy_list_copy(__ZE, xs);
    const __ZCtx = struct {
        rev: bool,
        fn less(ctx: @This(), a: __ZE, b: __ZE) bool {
            return if (ctx.rev) __zy_lt(b, a) else __zy_lt(a, b);
        }
    };
    std.mem.sort(__ZE, out.items.items, __ZCtx{ .rev = reverse }, __ZCtx.less);
    return out;
}

/// `sorted(xs)` of dynamic values under a `try`: Python's TypeError when two
/// of them do not order, catchable.
fn __zy_sorted_rev_try(comptime __ZE: type, xs: anytype, reverse: bool) __zy_RErr!ZyList(__ZE) {
    // Materialize `xs` ONCE before validation so iterators/generators are not
    // consumed twice (the second pass would see an exhausted iterator).
    const out = __zy_list_copy(__ZE, xs);
    const items = out.items.items;
    if (comptime __ZE == ZyAny) {
        if (items.len > 1) for (items[1..]) |x| if (!x.orderable(items[0])) {
            return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'<' not supported between instances of '{s}' and '{s}'", .{ x.pyType(), items[0].pyType() }) catch "'<' not supported");
        };
    }
    // None among two or more (an optional or a None-only list), or two
    // dicts: no order.
    if (comptime __ZE == void or @typeInfo(__ZE) == .optional) {
        if (items.len > 1) for (items) |x| {
            if (comptime __ZE == void) return __zy_raise(__ZY_TYPE_ERROR, "'<' not supported between instances of 'NoneType' and 'NoneType'");
            if (x == null) return __zy_raise(__ZY_TYPE_ERROR, "'<' not supported between instances of 'NoneType' and 'NoneType'");
        };
    }
    if (comptime @typeInfo(__ZE) == .@"struct" and __zy_isDict(__ZE)) {
        if (items.len > 1) return __zy_raise(__ZY_TYPE_ERROR, "'<' not supported between instances of 'dict' and 'dict'");
    }
    const __ZCtx = struct {
        rev: bool,
        fn less(ctx: @This(), a: __ZE, b: __ZE) bool {
            return if (ctx.rev) __zy_lt(b, a) else __zy_lt(a, b);
        }
    };
    std.mem.sort(__ZE, out.items.items, __ZCtx{ .rev = reverse }, __ZCtx.less);
    return out;
}

// A lazy iterator over a materialized slice: backs `iter(x)` / `next(it)`.
fn __ZyIter(comptime __ZE: type) type {
    return struct {
        const __ZSelf = @This();
        pub const __zy_pytype = "list_iterator";
        items: []const __ZE,
        // Shared by every copy: an iterator is one object in Python
        // (`j = it; next(j)` advances `it` too; so does a closure over it).
        pos: *usize,
        fn next(self: *__ZSelf) ?__ZE {
            if (self.pos.* >= self.items.len) return null;
            const v = self.items[self.pos.*];
            self.pos.* += 1;
            return v;
        }
    };
}

/// `for x in v` with `v` a dynamic value: an iterator (a generator, an
/// iterator object) step by step —it may never end, and a `break` leaves the
/// rest in it—; anything else by its items.
const __ZyAnyIter = struct {
    src: ZyAny = .none,
    /// An iterable whose iterator (`__ZyObjVT.iterobj`) is asked for at the
    /// first step (the start of the `for`).
    iterable: ZyAny = .none,
    items: []const ZyAny = &.{},
    i: usize = 0,
    fn next(self: *@This()) __zy_RErr!?ZyAny {
        if (self.iterable == .obj) {
            const v = self.iterable;
            self.iterable = .none;
            self.src = try __zy_iter_of_try(v);
        }
        if (self.src == .obj) return __zy_iter_step_try(self.src);
        if (self.i >= self.items.len) return null;
        defer self.i += 1;
        return self.items[self.i];
    }
};
fn __zy_any_iter(v0: anytype) __ZyAnyIter {
    const v = ZyAny.from(v0);
    if (v == .obj) if (v.obj.vt.step != null) return .{ .src = v };
    if (v == .obj) if (v.obj.vt.iterobj != null) return .{ .iterable = v };
    // (An iterator object of the program: its `__next__`, one step at a
    // time; it may never end.)
    if (v == .obj and v.obj.vt.program_class and __zy_rt_has(v, "__next__")) return .{ .src = v };
    return .{ .items = v.iterSlice() };
}
/// The next item of iterator `it` (null at its end): its table's `step`, or
/// its `__next__` by name (an iterator object of the program's).
fn __zy_iter_step_try(it: ZyAny) __zy_RErr!?ZyAny {
    if (it.obj.vt.step) |f| return f(it.obj.ptr);
    return __zy_dyn_callmethod_try(it, "__next__", .{}, ZyAny.fromNone()) catch |e| {
        if (__zy_exc_isa(__zy_exc.type_id, __ZY_STOP_ITERATION)) return null;
        return e;
    };
}
/// The iterator `__iter__` of `x` gives (`__ZyObjVT.iterobj`); Python's
/// TypeError when it is not an iterator.
fn __zy_iter_of_try(x: ZyAny) __zy_RErr!ZyAny {
    const it = try x.obj.vt.iterobj.?(x.obj.ptr);
    if (it == .obj and (it.obj.vt.step != null or __zy_rt_has(it, "__next__"))) return it;
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "iter() returned non-iterator of type '{s}'", .{__zy_type_repr_name(__zy_dyn_typename(it))}) catch "TypeError");
}
/// `iter(x)` of a value of any type: an object's own iterator (its
/// `__iter__`, stepped by `next()`), an iterator itself, else one over
/// its items.
fn __zy_iter_any_try(x: ZyAny) __zy_RErr!ZyAny {
    if (x == .obj) {
        if (x.obj.vt.step != null) return x;
        if (x.obj.vt.iterobj != null) return __zy_iter_of_try(x);
    }
    return ZyAny.from(__zy_iter(ZyAny, x));
}

// iter(x): build an iterator object over any iterable.
fn __zy_iter(comptime __ZE: type, xs: anytype) __ZyIter(__ZE) {
    const T = @TypeOf(xs);
    // Items of another type (a dynamic value's): each one as an item.
    if (comptime __zy_ElemOf(T) != __ZE and !(__zy_isPosIter(T) and T == __ZyIter(__ZE)) and !(@typeInfo(T) == .@"struct" and @hasDecl(T, "keysList"))) {
        const src = __zy_as_slice(xs);
        var out = ZyList(__ZE).init();
        for (src) |x| out.append(__zy_conv_as(__ZE, x));
        return __zy_iter(__ZE, out);
    }
    // Un dict se recorre por sus claves.
    // `iter(it)` of an iterator is the iterator itself.
    if (comptime __zy_isPosIter(T) and T == __ZyIter(__ZE)) return xs;
    const pos = __zy_coll_alloc().create(usize) catch @panic("MemoryError");
    pos.* = 0;
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "keysList")) return .{ .items = xs.keysList().items.items, .pos = pos };
    return .{ .items = __zy_as_slice(xs), .pos = pos };
}

// The element type yielded by an iterator pointer type (the child of the
// optional returned by its `next` method).
fn __zy_IterElem(comptime ItPtr: type) type {
    const Child = @typeInfo(ItPtr).pointer.child;
    if (Child == ZyAny) return ZyAny;
    if (@typeInfo(Child) == .optional) return __zy_IterElem(*@typeInfo(Child).optional.child);
    var ret = @typeInfo(@TypeOf(Child.next)).@"fn".return_type.?;
    if (@typeInfo(ret) == .error_union) ret = @typeInfo(ret).error_union.payload;
    return @typeInfo(ret).optional.child;
}
// next(it): advance the iterator; StopIteration on exhaustion.
fn __zy_next(it: anytype) __zy_IterElem(@TypeOf(it)) {
    return __zy_next_try(it) catch __zy_unhandled();
}
/// Frame object returned by `gen.gi_frame` and `tb.tb_frame`.
const __ZyFrameObj = struct {
    pub const __zy_pyname = "frame";
    f_lineno: ZyInt = ZyInt.fromI64(0),
    f_lasti: ZyInt = ZyInt.fromI64(-1),
    f_back: ZyAny = ZyAny.fromNone(),
    f_locals_d: ?ZyAny = null,
    fn __zy_getprop(self: *@This(), name: []const u8) ?ZyAny {
        if (std.mem.eql(u8, name, "f_locals")) {
            if (self.f_locals_d) |d| return d;
            return ZyAny.from(ZyDict(ZyAny, ZyAny).init());
        }
        return null;
    }
    fn __zy_repr_m(self: @This()) []const u8 {
        return std.fmt.allocPrint(__zy_str_alloc(), "<frame at 0x{x}, line {d}>", .{ @intFromPtr(&self), self.f_lineno.toI64() }) catch "<frame>";
    }
};
fn __zy_gen_frame(g: anytype) ZyAny {
    const T = @TypeOf(g);
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_gi_frame")) return g.__zy_gi_frame();
    if (comptime @typeInfo(T) == .pointer) return __zy_gen_frame(g.*);
    return ZyAny.fromNone();
}
fn __zy_tb_first_lineno(tb: []const u8) i64 {
    const ln = std.mem.indexOf(u8, tb, ", line ") orelse return 0;
    var e = ln + 7;
    while (e < tb.len and tb[e] >= '0' and tb[e] <= '9') e += 1;
    return std.fmt.parseInt(i64, tb[ln + 7 .. e], 10) catch 0;
}
fn __zy_tb_frame(tb: []const u8) ZyAny {
    const fp = __zy_pool_create(__ZyFrameObj);
    fp.* = .{ .f_lineno = ZyInt.fromI64(__zy_tb_first_lineno(tb)), .f_lasti = ZyInt.fromI64(0) };
    return .{ .obj = __ZyObj.of(fp) };
}
/// `g.gi_running` (k 0) / `g.gi_suspended` (k 1) of a generator: from its
/// state machine; one with no such state (a built-in iterator) is neither.
fn __zy_gen_flag(g: anytype, comptime k: u8) bool {
    const T = @TypeOf(g);
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_gi")) return g.__zy_gi(k);
    if (comptime @typeInfo(T) == .pointer) return __zy_gen_flag(g.*, k);
    return false;
}
/// `x in it` of a generator or an iterator: its items one by one, stopping
/// at the first equal one, as Python's `in` does (an endless one finds what
/// it holds; StopIteration ends it with False).
fn __zy_in_iter_try(it0: anytype, needle: anytype) __zy_RErr!bool {
    var it = it0;
    while (true) {
        const x = __zy_next_try(&it) catch |e| {
            if (e == error.ZyRaise and __zy_exc_isa(__zy_exc.type_id, __ZY_STOP_ITERATION)) return false;
            return e;
        };
        if (__zy_memEql(x, needle)) return true;
    }
}
/// `next(it)` capturable: StopIteration al agotarse, o la excepción del
/// cuerpo del generador.
fn __zy_next_try(it: anytype) __zy_RErr!__zy_IterElem(@TypeOf(it)) {
    // An optional iterator: the one it holds; `next(None)` is a TypeError.
    if (comptime @typeInfo(@typeInfo(@TypeOf(it)).pointer.child) == .optional) {
        if (it.*) |*v| return __zy_next_try(v);
        return __zy_raise(__ZY_TYPE_ERROR, "'NoneType' object is not an iterator");
    }
    // A dynamic value: its next item (its table's `step`), else its
    // `__next__`, whatever it holds.
    if (comptime @typeInfo(@TypeOf(it)).pointer.child == ZyAny) {
        if (it.* == .obj) if (it.obj.vt.step) |f| return (try f(it.obj.ptr)) orelse
            (if (it.obj.vt.gen_stop) |gs| gs(it.obj.ptr) else __zy_raise(__ZY_STOP_ITERATION, ""));
        return __zy_dyn_callmethod_try(it.*, "__next__", .{}, ZyAny.fromNone());
    }
    const r = it.next();
    const v = if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
    return v orelse __zy_gen_stop(it);
}

/// What `next(it, default)` gives: of a dynamic iterator, a dynamic value.
fn __zy_NextDefT(comptime I: type, comptime D: type) type {
    return if (@typeInfo(I).pointer.child == ZyAny) ZyAny else D;
}
// next(it, default): advance the iterator, returning `default` on exhaustion.
fn __zy_next_default(it: anytype, default: anytype) __zy_NextDefT(@TypeOf(it), @TypeOf(default)) {
    // A dynamic value: its `__next__` (of any type, as the default);
    // StopIteration gives the default.
    if (comptime @typeInfo(@TypeOf(it)).pointer.child == ZyAny) {
        return __zy_dyn_callmethod_try(it.*, "__next__", .{}, ZyAny.fromNone()) catch {
            if (__zy_exc.type_id == __ZY_STOP_ITERATION) return ZyAny.from(default);
            __zy_unhandled();
        };
    }
    const r = it.next();
    const o = if (comptime @typeInfo(@TypeOf(r)) == .error_union) (r catch __zy_unhandled()) else r;
    if (o) |v| {
        if (comptime @TypeOf(default) == ZyAny) return ZyAny.from(v);
        return v;
    }
    return default;
}

// Generic length of any value, used by `key=len`. Mirrors len() over
// strings/slices (byte/element count) and runtime containers (`.len()`).
fn __zy_len_any(x: anytype) ZyInt {
    return __zy_len_try(x) catch __zy_unhandled();
}
/// (A value of any other type —a number, a tuple, an optional— as the
/// dynamic value it is: its length, or the TypeError of one with none.)
fn __zy_len_plain(x: anytype) __zy_RErr!ZyInt {
    const T = @TypeOf(x);
    if (comptime isStringType(T)) return ZyInt.fromI64(@intCast(x.len));
    if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .slice)
        return ZyInt.fromI64(@intCast(x.len));
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "len"))
        return ZyInt.fromI64(@intCast(@constCast(&x).len()));
    return ZyInt.fromI64(try ZyAny.from(x).lenTry());
}

/// `len(x)` of a value the types left of any kind (a dynamic one, or what a
/// variable holds here): what an object's `__len__` raises comes out
/// (`ZyAny.lenTry`).
fn __zy_len_try(x: anytype) __zy_RErr!ZyInt {
    // (An object of the program: its `__len__`, by its class's table.)
    if (comptime @TypeOf(x) == ZyAny or (__zy_isObjPtr(@TypeOf(x)) and @hasDecl(@typeInfo(@TypeOf(x)).pointer.child, "__zy_pyname")))
        return ZyInt.fromI64(try ZyAny.from(x).lenTry());
    return __zy_len_plain(x);
}

// Callable adapters wrapping builtins so they can be passed where a closure
// with `.call(x)` is expected (e.g. `key=len`, `map(str, xs)`).
const __ZyKeyLen = struct {
    fn call(_: @This(), x: anytype) ZyInt {
        return __zy_len_any(x);
    }
    /// (Under a `try`: the TypeError of an item with no length goes there.)
    fn call_try(_: @This(), x: anytype) __zy_RErr!ZyInt {
        return __zy_len_try(x);
    }
};
/// A key (or `filter`) function that is None: the item itself.
const __ZyKeyNone = struct {
    fn call(_: @This(), x: anytype) @TypeOf(x) {
        return x;
    }
};
/// A key (or `filter`) function that may be None (`key=key` with a parameter
/// `key=None`): None is the item itself, otherwise the function's result; as
/// dynamic values, which order and test like the values they hold.
fn __ZyKeyOpt(comptime F: type) type {
    return struct {
        f: ?F,
        fn Ret(comptime X: type) type {
            const R = @TypeOf(@as(F, undefined).call(@as(X, undefined)));
            return if (@typeInfo(R) == .error_union) __zy_RErr!ZyAny else ZyAny;
        }
        fn call(self: @This(), x: anytype) Ret(@TypeOf(x)) {
            if (self.f) |g| {
                const r = g.call(x);
                if (comptime @typeInfo(@TypeOf(r)) == .error_union) return ZyAny.from(try r);
                return ZyAny.from(r);
            }
            return ZyAny.from(x);
        }
    };
}
fn __zy_key_opt(f: anytype) __ZyKeyOpt(@typeInfo(@TypeOf(f)).optional.child) {
    return .{ .f = f };
}
const __ZyKeyAbs = struct { fn call(_: @This(), x: anytype) @TypeOf(__zy_abs(x)) { return __zy_abs(x); } };
/// Envuelve una función con nombre para pasarla como `key=`. Los lambdas
/// ya llegan como un valor con `.call`; una función del usuario no es un
/// valor en Zython, así que se le pone esa misma forma.
fn __ZyFnKey(comptime f: anytype) type {
    return struct {
        fn call(_: @This(), x: anytype) @TypeOf(f(x)) { return f(x); }
    };
}
/// A named key function with several specializations (the node names the
/// last one the monomorphizer saw): the one whose parameter takes the
/// element, or the dynamic one.
fn __zy_pick_fn(comptime fs: anytype, comptime X: type) usize {
    inline for (fs, 0..) |f, i| {
        if (@typeInfo(@TypeOf(f)).@"fn".params[0].type == X) return i;
    }
    inline for (fs, 0..) |f, i| {
        if (@typeInfo(@TypeOf(f)).@"fn".params[0].type == ZyAny) return i;
    }
    return 0;
}
fn __ZyFnKeyMulti(comptime fs: anytype) type {
    return struct {
        fn arg(x: anytype) @typeInfo(@TypeOf(fs[__zy_pick_fn(fs, @TypeOf(x))])).@"fn".params[0].type.? {
            return __zy_conv_as(@typeInfo(@TypeOf(fs[__zy_pick_fn(fs, @TypeOf(x))])).@"fn".params[0].type.?, x);
        }
        fn call(_: @This(), x: anytype) @TypeOf(fs[__zy_pick_fn(fs, @TypeOf(x))](arg(x))) {
            return fs[__zy_pick_fn(fs, @TypeOf(x))](arg(x));
        }
    };
}

/// Copia `bytes` en una reserva del tamaño exacto. Todo productor de
/// strings pasa por aquí: devolver un subslice de un buffer mayor haría
/// imposible liberarlo después (el asignador deduce el tamaño de la
/// longitud, así que liberar el prefijo de una reserva de 64 bytes
/// corrompe el montón).
fn __zy_str_dupe(bytes: []const u8) []const u8 {
    const out = __zy_str_alloc().alloc(u8, bytes.len) catch return "?";
    @memcpy(out, bytes);
    return out;
}

/// Concatenación que además libera los operandos de los que es dueña. Un
/// `str(i)` dentro de `"fila-" + str(i)` solo existe para esta llamada: sin
/// esto cada iteración deja atrás ese temporal. Las banderas siempre son
/// literales en el punto de llamada, así que no cuestan nada.
/// `s += x` on a text variable that owns the buffer it grew (`cap` is that
/// buffer's size, 0 when the variable holds a text it did not grow): the
/// text goes after it, growing the buffer geometrically when full, so a text
/// built in a loop costs linear time. See codegen/strbuild.zig.
fn __zy_str_iadd(s: *[]const u8, cap: *usize, x_in: anytype) void {
    const x = __zy_conv_as([]const u8, x_in);
    const n = s.len + x.len;
    if (n <= cap.*) {
        const p: [*]u8 = @constCast(s.ptr);
        @memcpy(p[s.len..n], x);
        s.* = p[0..n];
        return;
    }
    const nc = @max(n * 2, 32);
    const buf = __zy_str_alloc().alloc(u8, nc) catch @panic("MemoryError");
    @memcpy(buf[0..s.len], s.*);
    @memcpy(buf[s.len..n], x);
    s.* = buf[0..n];
    cap.* = nc;
}

/// The texts of `parts` (a tuple) joined with one allocation and one copy
/// (`a + b + c`, an f-string). A part whose `own` flag is set was built for
/// this expression only (`str(i)`), and is freed. A part that is not text is
/// a TypeError, as in Python.
fn __zy_concat_n(parts: anytype, comptime own: anytype) []const u8 {
    var total: usize = 0;
    inline for (parts) |p| total += __zy_conv_as([]const u8, p).len;
    const buf = __zy_str_alloc().alloc(u8, total) catch @panic("MemoryError");
    var off: usize = 0;
    inline for (parts, 0..) |p, i| {
        const s = __zy_conv_as([]const u8, p);
        @memcpy(buf[off..][0..s.len], s);
        off += s.len;
        if (comptime own[i]) if (s.len > 0) __zy_str_alloc().free(@constCast(s));
    }
    return buf;
}

fn __zy_concat_own(a: []const u8, b: []const u8, own_a: bool, own_b: bool) []const u8 {
    const buf = __zy_str_alloc().alloc(u8, a.len + b.len) catch @panic("MemoryError");
    @memcpy(buf[0..a.len], a);
    @memcpy(buf[a.len..], b);
    if (own_a and a.len > 0) __zy_str_alloc().free(@constCast(a));
    if (own_b and b.len > 0) __zy_str_alloc().free(@constCast(b));
    return buf;
}

fn __zy_concat(a: []const u8, b: []const u8) []const u8 {
    const buf = __zy_str_alloc().alloc(u8, a.len + b.len) catch @panic("MemoryError");
    @memcpy(buf[0..a.len], a);
    @memcpy(buf[a.len..], b);
    return buf;
}
/// The bytes `int.from_bytes` reads: a bytes-like object, or any iterable of
/// ints in 0..255 (`int.from_bytes(map(int, parts), "big")`).
fn __zy_bytes_of_ints(b: anytype) __zy_RErr![]const u8 {
    const T = @TypeOf(b);
    // A generator (`int.from_bytes(map(f, xs), 'big')`): the ints it gives.
    if (comptime __zy_isGenerator(T)) return __zy_bytes_of_ints(try __zy_gen_list_try(b));
    const is_ints = comptime blk: {
        if (@typeInfo(T) != .@"struct" or !@hasField(T, "items") or !@hasDecl(T, "slice")) break :blk false;
        const E = @typeInfo(@TypeOf(@constCast(&b).slice())).pointer.child;
        break :blk E == ZyInt or E == i64 or E == ZyAny;
    };
    if (comptime !is_ints) return __zy_b_view(b);
    const xs = @constCast(&b).slice();
    const out = __zy_str_alloc().alloc(u8, xs.len) catch @panic("MemoryError");
    for (xs, 0..) |x, i| {
        const v: i64 = if (comptime @TypeOf(x) == i64) x else if (comptime @TypeOf(x) == ZyAny) x.asI64() else x.toI64();
        if (v < 0 or v > 255) return __zy_raise(__ZY_VALUE_ERROR, "bytes must be in range(0, 256)");
        out[i] = @intCast(v);
    }
    return out;
}
/// An optional the program reads as its value: the value (None is the
/// TypeError Python gives comparing it).
/// A function value that may be None (`func=None`, called where it is not):
/// the function, or TypeError.
/// The class name of an object (of a polymorphic value: of its variant).
fn __zy_obj_pyname(x: anytype) []const u8 {
    const T = @TypeOf(x);
    if (comptime @typeInfo(T) == .@"union") {
        switch (x) {
            inline else => |p| return __zy_obj_pyname(p),
        }
    }
    if (comptime @typeInfo(T) == .pointer) return @typeInfo(T).pointer.child.__zy_pyname;
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_pyname")) return T.__zy_pyname;
    return "object";
}
inline fn __zy_unopt_fn(x: anytype) __zy_UnoptT(@TypeOf(x)) {
    if (comptime @typeInfo(@TypeOf(x)) != .optional) return x;
    return x orelse @panic("TypeError: 'NoneType' object is not callable");
}
inline fn __zy_unopt(x: anytype) __zy_UnoptT(@TypeOf(x)) {
    if (comptime @typeInfo(@TypeOf(x)) != .optional) return x;
    return x orelse @panic("TypeError: '<' not supported between instances of 'NoneType' and 'int'");
}
fn __zy_UnoptT(comptime T: type) type {
    return if (@typeInfo(T) == .optional) @typeInfo(T).optional.child else T;
}
/// What `__eq__` gave, as the bool `==` is: `NotImplemented` (dynamic) is
/// "not equal" (the identity fallback was already tried by the caller).
inline fn __zy_eq_result(r: anytype) bool {
    if (comptime @TypeOf(r) == bool) return r;
    if (comptime @TypeOf(r) == __ZyNotImplemented) return false;
    if (comptime @TypeOf(r) == ZyAny) return r == .boolean and r.boolean;
    return __zy_truthy(r);
}
/// A pointer to a value, or to what an optional holds.
inline fn __zy_unopt_ptr(p: anytype) __zy_UnoptPtr(@TypeOf(p)) {
    if (comptime @typeInfo(@typeInfo(@TypeOf(p)).pointer.child) == .optional) return @constCast(&(p.*.?));
    // A function held in a cell (a name its function binds after the
    // nested def that calls it): the function itself.
    if (comptime __zy_isFnCell(@typeInfo(@TypeOf(p)).pointer.child)) return @constCast(p.*);
    return @constCast(p);
}
fn __zy_isFnCell(comptime C: type) bool {
    if (@typeInfo(C) != .pointer or @typeInfo(C).pointer.size != .one) return false;
    const T = @typeInfo(C).pointer.child;
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "call");
}
fn __zy_UnoptPtr(comptime P: type) type {
    const C = @typeInfo(P).pointer.child;
    if (__zy_isFnCell(C)) return *@typeInfo(C).pointer.child;
    return if (@typeInfo(C) == .optional) *@typeInfo(C).optional.child else *C;
}
