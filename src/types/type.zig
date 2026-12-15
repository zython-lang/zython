//! `Type`: kinds and payloads of Zython types.

const std = @import("std");

pub const TypeKind = enum {
    unknown, // unresolved type variable
    int, // sized integer
    float, // f32/f64
    bool,
    string, // []u8
    list, // []T
    dict, // {K: V} -> ZyDict(K, V)
    set, // {E} -> ZySet(E)
    void, // no value (e.g. function returning nothing)
    func,
    closure, // lambda value: capturing struct with a `call` method
    closure_union, // closed-set tagged union of heterogeneous closures (`__ZyClosU<id>`)
    bound, // a method taken as a value (`f = obj.m`): the receiver's type in
    // `elem`, the method's name in `class_name`. Calling it is calling the
    // method on `f.__self__`.
    instance, // user-defined class instance
    generator, // generator value: resumable state-machine struct with `next()`
    none, // the `None` literal before its concrete optional type is known
    optional, // ?T -> a value that is either `None` or a `T` (stored in `elem`)
    tuple, // immutable, hashable fixed-arity sequence (elements in `tuple_elems`)
    bytes, // immutable byte string -> runtime ZyBytes
    bytearray, // mutable byte string -> runtime ZyBytearray
    range, // lazy arithmetic sequence object -> runtime ZyRange
    dictview, // `d.keys()` / `d.values()` / `d.items()`: a live view of a dict
    // (its key type in `key`, its value type in `elem`, which view in
    // `class_name`: "dict_keys", "dict_values" or "dict_items"; what it gives
    // when iterated in `ret`) -> runtime ZyDictView(K, V, kind)
    slice, // a slice object (start/stop/step) -> runtime ZySlice
    ellipsis, // the `...` (Ellipsis) singleton
    notimplemented, // the `NotImplemented` singleton
    dynamic, // a runtime-tagged dynamic value (Python `Any`) -> runtime ZyAny.
    // Used for heterogeneous collections and unresolvable unions so they keep
    // Python's dynamic-typing semantics instead of being rejected at compile
    // time. Unlike `unknown` (an unresolved type variable that gets refined),
    // `dynamic` is a concrete, lowerable type backed by the ZyAny tagged union.
};

pub const IntInfo = struct {
    bits: u8, // 8,16,32,64
    signed: bool,
    /// When true this integer uses Zython's arbitrary-precision boxed `ZyInt`
    /// representation (default for Python-style literals/arithmetic). When false
    /// it is a fixed-width native Zig integer (only via explicit annotations).
    boxed: bool = true,
};

pub const FloatInfo = struct {
    bits: u8, // 32 or 64
};

pub const Type = struct {
    kind: TypeKind,
    /// Su posición + 1 en `TypeStore.types` (0: no está). La pone
    /// `TypeStore.alloc`; una copia por valor la arrastra, así que quien la
    /// usa comprueba que sigue siendo la suya (`TypeStore.indexOf`).
    store_index: usize = 0,
    int: IntInfo = .{ .bits = 64, .signed = true },
    float: FloatInfo = .{ .bits = 64 },
    elem: ?*Type = null, // for list/set element, and dict value
    key: ?*Type = null, // for dict key
    // For func type
    params: []*Type = &.{},
    ret: ?*Type = null,
    // For instance type: the class name.
    class_name: []const u8 = "",
    // For instance type: when true this is a *reference to the class itself*
    // (e.g. the bare name `Math`), not an instance. Used to dispatch
    // @staticmethod / @classmethod calls like `Math.add(...)`.
    is_class_ref: bool = false,
    // For instance type: when true this instance is used *polymorphically*
    // (e.g. as the element type of a list holding mixed subclasses with a
    // common base). `class_name` is the common base class. The codegen lowers
    // this to a tagged union `__ZyPoly_<Base>` and routes method calls through
    // virtual dispatcher functions that switch on the active variant.
    is_polymorphic: bool = false,
    // For closure type: the lambda AST node (stored opaquely to avoid a circular
    // import with ast.zig) and a unique id used to name its generated struct.
    lambda_node: ?*anyopaque = null,
    closure_id: usize = 0,
    // For closure_union type: canonical sorted member closure types and unique union id.
    union_members: []*Type = &.{},
    union_id: usize = 0,
    // For closure type: the lexical definition scope (opaque `*Scope`), so a
    // call site can resolve captured free variables (the enclosing function's
    // parameters/locals) that are not visible at the call site. Null for
    // closures whose body has no free variables.
    def_scope: ?*anyopaque = null,
    // For generator type: the unique id used to name its generated state-machine
    // struct. The element type is stored in `elem`.
    gen_id: usize = 0,
    // For tuple type: the element types in positional order. A tuple's type is
    // structural (its arity and per-element types), making it immutable and
    // hashable when its elements are.
    tuple_elems: []*Type = &.{},
    /// Longitud de un array de tamaño fijo (`array[f32, 16]`). Solo la lleva
    /// una lista, y la convierte en un `[N]T` de Zig —un valor, no un handle al
    /// montón—, que es lo que hace falta para no bajar al montón dentro de un
    /// bucle caliente y para la ABI de C.
    fixed_len: ?u32 = null,
    /// A list kind that is a tuple of any length (`tuple(xs)`, `tuple[T,
    /// ...]`, a tuple that grows with another shape): Python's tuple, held
    /// as a list of its items (a `ZyList` with `is_tuple`). Not a list for
    /// the language: it compares, hashes and prints as a tuple.
    var_tuple: bool = false,
    /// A container type the program declared (`d: dict[str, T] = {}`): a
    /// decision, not an inference. What goes in converts to it; it does not
    /// widen.
    fixed: bool = false,
    // For closure type (nested `def`): the captured free variables, recorded
    // during codegen so the named `__ZyClosureN` struct can declare matching
    // fields and the call site can initialize them. Names and types are
    // positionally aligned.
    capture_names: [][]const u8 = &.{},
    capture_types: []*Type = &.{},
    /// Los nombres capturados que la función anidada **asigna** (los declarados
    /// `nonlocal`). Se capturan por puntero, no por valor: asignarlos tiene que
    /// verse desde fuera, que es toda la gracia del idioma del contador.
    capture_by_ref: [][]const u8 = &.{},

    /// The type becomes what `t` is, in place (whoever holds it sees it),
    /// and stays the store's entry it was (`TypeStore.indexOf`).
    pub fn becomes(self: *Type, t: *const Type) void {
        const idx = self.store_index;
        self.* = t.*;
        self.store_index = idx;
    }

    pub fn isNumeric(self: *const Type) bool {
        return self.kind == .int or self.kind == .float;
    }

    /// The `None` literal, or an optional that may currently hold None.
    pub fn isNoneLike(self: *const Type) bool {
        return self.kind == .none or self.kind == .optional;
    }

    /// For an optional, the wrapped (non-None) type; otherwise the type itself.
    pub fn unwrapOptional(self: *const Type) *const Type {
        if (self.kind == .optional) {
            if (self.elem) |e| return e;
        }
        return self;
    }

    pub fn eql(a: *const Type, b: *const Type) bool {
        if (a.kind != b.kind) return false;
        switch (a.kind) {
            .int => return a.int.bits == b.int.bits and a.int.signed == b.int.signed,
            .float => return a.float.bits == b.float.bits,
            .list, .set => {
                if (a.var_tuple != b.var_tuple) return false;
                if (a.elem == null or b.elem == null) return a.elem == b.elem;
                return a.elem.?.eql(b.elem.?);
            },
            .dict => {
                const ka = a.key orelse return false;
                const kb = b.key orelse return false;
                const va = a.elem orelse return false;
                const vb = b.elem orelse return false;
                return ka.eql(kb) and va.eql(vb);
            },
            .dictview => {
                if (!std.mem.eql(u8, a.class_name, b.class_name)) return false;
                const ka = a.key orelse return false;
                const kb = b.key orelse return false;
                const va = a.elem orelse return false;
                const vb = b.elem orelse return false;
                return ka.eql(kb) and va.eql(vb);
            },
            .instance => {
                if (!std.mem.eql(u8, a.class_name, b.class_name) or
                    a.is_polymorphic != b.is_polymorphic or a.is_class_ref != b.is_class_ref) return false;
                // A SIMD vector: also its number of lanes.
                if (a.fixed_len != b.fixed_len) return false;
                // Una corrutina o una tarea de asyncio: también su resultado.
                if (a.elem != null and b.elem != null) return a.elem.?.eql(b.elem.?);
                return a.elem == b.elem;
            },
            .closure => return a.closure_id == b.closure_id,
            .closure_union => return a.union_id == b.union_id,
            .bound => return std.mem.eql(u8, a.class_name, b.class_name) and a.elem.?.eql(b.elem.?),
            // A function value that names its function (see mono's
            // `recordFnFlow`) is its own type for specialization.
            .func => return std.mem.eql(u8, a.class_name, b.class_name) and (a.ret == null) == (b.ret == null),
            // (The runtime's iterator, `iter(xs)`, is one for each item
            // type: `TypeStore.iter_gen_id` names them all.)
            // (One generator's type as a pass of the monomorphizer learns
            // more of what it gives: another type, so what holds it learns it.)
            .generator => {
                if (a.gen_id != b.gen_id) return false;
                if (a.elem == null or b.elem == null) {
                    if (a.elem != b.elem) return false;
                } else if (!a.elem.?.eql(b.elem.?)) return false;
                if (a.ret == null or b.ret == null) return a.ret == b.ret;
                return a.ret.?.eql(b.ret.?);
            },
            .optional => {
                if (a.elem == null or b.elem == null) return a.elem == b.elem;
                return a.elem.?.eql(b.elem.?);
            },
            .tuple => {
                if (a.tuple_elems.len != b.tuple_elems.len) return false;
                for (a.tuple_elems, b.tuple_elems) |ea, eb| {
                    if (!ea.eql(eb)) return false;
                }
                return true;
            },
            else => return true,
        }
    }
};
