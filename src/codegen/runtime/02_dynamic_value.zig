// ---- runtime/02_dynamic_value.zig ----
// ---- dynamic value (Python `Any`) ----
// A runtime-tagged union backing heterogeneous collections and unresolvable
// unions. It boxes the primitive Python value kinds so a single `ZyList`,
// `ZyDict`, or `ZySet` can hold mixed element types, preserving Python's
// dynamic-typing semantics. The compiler wraps values with `ZyAny.from(...)`
// when the static element type is `dynamic`, and the generic print / repr /
// equality / hash helpers special-case `ZyAny` so it behaves like the value
// it carries.
// El valor dinámico. Guarda escalares y **contenedores dinámicos**: como
// todo lo que vive dentro de un `ZyAny` es a su vez dinámico, el conjunto
// de tipos posibles es cerrado —`ZyList(ZyAny)`, `ZyDict(ZyAny, ZyAny)` y
// `ZySet(ZyAny)`—, así que son tres variantes más y no hacen falta tablas
// de funciones ni punteros opacos. Los tres son un puntero, de modo que la
// unión no crece por ellos y la recursión del tipo se cierra sola.
//
// La decisión se toma **al crear**, nunca convirtiendo después: si dentro
// de un `ZyAny` hubiera un `ZyList(ZyInt)`, `xs.append("hola")` no tendría
// dónde guardar el string, y convertir significaría copiar, que rompe el
// aliasing de Python (`d["tags"].append(x)` tiene que mutar la de dentro).
/// Whether `l op r` on operands of these types goes through `ZyAny.arith`
/// (anything but two plain numbers).
fn __zy_anyop_dyn(comptime L: type, comptime R: type) bool {
    const P = struct {
        fn prim(comptime T: type) bool {
            return switch (@typeInfo(T)) {
                .int, .float, .comptime_int, .comptime_float, .bool => true,
                else => false,
            };
        }
    };
    return L == ZyAny or R == ZyAny or !P.prim(L) or !P.prim(R);
}
const ZyAny = union(enum) {
    none,
    int: ZyInt,
    float: f64,
    boolean: bool,
    str: []const u8,
    // El contenedor se guarda como puntero a su *handle*. Tiene que ser
    // opaco: el tipo del índice hash de un dict se calcula a partir de su
    // tipo de clave, y nombrar aquí `ZyDict(ZyAny, ZyAny)` pediría a Zig
    // resolver `ZyAny` mientras lo está definiendo. Dentro del cuerpo de
    // una función el mismo tipo ya está completo, así que los accesores
    // de abajo castean sin problema.
    list: *anyopaque,
    dict: *anyopaque,
    set: *anyopaque,
    /// Una tupla: sus elementos en una lista que nadie más ve (no se
    /// modifica).
    tuple: *anyopaque,
    /// Una instancia de una clase del programa (`[a, "x", 3]`).
    obj: __ZyObj,

    const __ZSelf = @This();

    fn fromNone() __ZSelf { return .{ .none = {} }; }

    // Box an arbitrary value into a ZyAny. Boxing a ZyAny is the identity.
    fn from(v: anytype) __ZSelf {
        const T = @TypeOf(v);
        if (T == ZyAny) return v;
        if (T == ZyInt) return .{ .int = v };
        // `NotImplemented` and `...`: one object each.
        if (comptime T == __ZyNotImplemented) return .{ .obj = __ZyObj.of(&__zy_notimpl_cell) };
        if (comptime T == __ZyEllipsis) return .{ .obj = __ZyObj.of(&__zy_ellipsis_cell) };
        if (T == bool) return .{ .boolean = v };
        if (comptime isStringType(T)) return .{ .str = v };
        // A `Ptr[T]`: its address, as `.address()` gives it.
        if (comptime @typeInfo(T) == .pointer and (@typeInfo(T).pointer.size == .many or @typeInfo(T).pointer.size == .c)) return .{ .int = ZyInt.fromI64(@intCast(@intFromPtr(v))) };
        if (T == ZyList(ZyAny)) return if (v.is_tuple) .{ .tuple = __zy_box_handle(v) } else .{ .list = __zy_box_handle(v) };
        if (T == ZyDict(ZyAny, ZyAny)) return .{ .dict = __zy_box_handle(v) };
        if (T == ZySet(ZyAny)) return .{ .set = __zy_box_handle(v) };
        // Una tupla con tipos concretos: sus elementos, dinámicos.
        if (comptime __zy_isTupleStruct(T)) {
            var xs = ZyList(ZyAny).init();
            inline for (@typeInfo(T).@"struct".fields) |f| xs.append(__ZSelf.from(@field(v, f.name)));
            return .{ .tuple = __zy_box_handle(xs) };
        }
        // Una instancia (un puntero a la struct de su clase, o la struct
        // misma si la clase es por valor: se copia al montón).
        if (comptime __zy_isObjPtr(T)) return .{ .obj = __ZyObj.of(v) };
        // Una unión polimórfica (`__ZyPoly_Base`): el objeto de la variante.
        if (comptime @typeInfo(T) == .@"union" and std.mem.indexOf(u8, @typeName(T), "__ZyPoly_") != null) {
            switch (v) {
                inline else => |p| return .{ .obj = __ZyObj.of(p) },
            }
        }
        // Closed-set closure tagged union (`__ZyClosU<id>`): unwrap active closure variant.
        if (comptime @typeInfo(T) == .@"union" and @hasDecl(T, "__zy_closure_union")) {
            switch (v) {
                inline else => |c| return __ZSelf.from(c),
            }
        }
        // A bound method: the dynamic one, with its receiver boxed.
        if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_bound_name")) {
            // (One that changes a container of fixed items: itself, by
            // reference, `__ZyBoundM.__zy_by_ref`.)
            if (comptime T.__zy_by_ref) {
                const p = __zy_pool_create(T);
                p.* = v;
                return .{ .obj = __ZyObj.of(p) };
            }
            return __zy_bound_of(__ZSelf.from(v.__self__), T.__zy_bound_name);
        }
        // A function used as a value (`ZyFn`): an object its vtable calls,
        // one per function (`f is g`, `f == g` and a dict keyed by functions
        // see the same object however it was taken: `getattr(m, "f") is m.f`).
        if (comptime @typeInfo(T) == .@"enum" and @hasDecl(T, "__zy_dyncall")) {
            const fields = @typeInfo(T).@"enum".fields;
            const S = struct {
                var cells: [fields.len]T = blk: {
                    var c: [fields.len]T = undefined;
                    for (fields, 0..) |f, i| c[i] = @field(T, f.name);
                    break :blk c;
                };
            };
            // (Its tags are 0, 1, 2... in order: the cell of each.)
            return .{ .obj = __ZyObj.of(&S.cells[@intFromEnum(v)]) };
        }
        if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_pyname")) {
            const p = __zy_pool_create(T);
            p.* = v;
            return .{ .obj = __ZyObj.of(p) };
        }
        // A class of the program as a value (`registry[name] = cls`): its
        // type object, one per class.
        if (comptime T == type) {
            if (comptime @typeInfo(v) == .@"struct" and @hasDecl(v, "__zy_pyname")) return .{ .obj = __ZyObj.of(__zy_class_obj(v)) };
            @compileError("cannot box " ++ @typeName(v) ++ " into ZyAny");
        }
        return switch (@typeInfo(T)) {
            .int, .comptime_int => .{ .int = __zy_zint(v) },
            .float, .comptime_float => .{ .float = @floatCast(v) },
            .bool => .{ .boolean = v },
            .optional => if (v) |__zy_opt| __ZSelf.from(__zy_opt) else .{ .none = {} },
            // `None` también: lo que da una función sin `return` valor
            // (`gather` de una corrutina que no devuelve nada).
            .null, .void => .{ .none = {} },
            // Un objeto del runtime (un hash, un lienzo, una cola): al
            // montón, con su vtable (`__zy_obj_vt`).
            .@"struct" => blk: {
                // A container of items of a fixed type (`list[int]`,
                // `dict[str, int]`, a set): the same container, by reference
                // —a view that converts its items as they are read and
                // stored (`__zy_view_vt`)—, never a copy: Python's identity.
                if (comptime __zy_isTypedContainer(T)) {
                    const p = __zy_pool_create(T);
                    p.* = v;
                    break :blk .{ .obj = .{ .ptr = @ptrCast(p), .vt = __zy_view_vt(T) } };
                }
                // `iter(xs)` held as a dynamic value: the same iterator (its
                // position is shared), an object that iterates and answers
                // `__next__` (`__zy_obj_vt`).
                if (comptime __zy_isPosIter(T)) {
                    const p = __zy_pool_create(T);
                    p.* = v;
                    break :blk .{ .obj = __ZyObj.of(p) };
                }
                // Los demás contenedores tipados no se meten como objeto.
                if (comptime @hasDecl(T, "__ZSelf")) @compileError("cannot box " ++ @typeName(T) ++ " into ZyAny");
                const p = __zy_pool_create(T);
                p.* = v;
                break :blk .{ .obj = __ZyObj.of(p) };
            },
            else => @compileError("cannot box " ++ @typeName(T) ++ " into ZyAny"),
        };
    }

    // Los tres contenedores dinámicos, recuperados de su puntero. Devuelven
    // un puntero al handle, no una copia, para que mutar por aquí mute el
    // contenedor de verdad: `d["tags"].append(x)` es eso.
    fn asList(self: __ZSelf) *ZyList(ZyAny) {
        return @ptrCast(@alignCast(self.list));
    }
    fn asDict(self: __ZSelf) *ZyDict(ZyAny, ZyAny) {
        return @ptrCast(@alignCast(self.dict));
    }
    fn asSet(self: __ZSelf) *ZySet(ZyAny) {
        return @ptrCast(@alignCast(self.set));
    }
    fn asTuple(self: __ZSelf) *ZyList(ZyAny) {
        return @ptrCast(@alignCast(self.tuple));
    }
    /// Los elementos de una lista o una tupla.
    fn seq(self: __ZSelf) *ZyList(ZyAny) {
        return if (self == .tuple) self.asTuple() else self.asList();
    }
    fn isContainer(self: __ZSelf) bool {
        return self == .list or self == .dict or self == .set or self == .tuple;
    }
    /// A typed container held by reference (`__zy_view_vt`): a dynamic
    /// copy of its items, to read them; anything else, itself.
    fn unview(self: __ZSelf) __ZSelf {
        if (self == .obj) if (self.obj.vt.view) |vw| return vw.snapshot(self.obj.ptr);
        return self;
    }
    /// The value of a built-in type it is, for code that needs one (a
    /// method's arguments, `str.join`'s items, `**d`): a typed container
    /// held by reference, a dynamic copy of its items (`unview`); an object
    /// of a subclass of a built-in type (`__ZyObjVT.value`), its value;
    /// anything else, itself. (The protocol's own operations, `==`, `<`,
    /// `hash`, go to the object first: its class may redefine them.)
    fn builtinValue(self: __ZSelf) __ZSelf {
        if (self == .obj) if (self.obj.vt.value) |val| return val(self.obj.ptr);
        return self.unview();
    }
    /// The str it is (a str, or an object of a subclass of `str`); null for
    /// anything else.
    fn strOf(self: __ZSelf) ?[]const u8 {
        const v = self.builtinValue();
        return if (v == .str) v.str else null;
    }
    /// What kind of value it is (`type`, `isinstance`): a typed container
    /// held by reference answers as an empty one of its kind (a tuple, a
    /// deque, a Counter, a frozenset).
    fn kind(self: __ZSelf) __ZSelf {
        if (self == .obj) if (self.obj.vt.view) |vw| return vw.shell(self.obj.ptr);
        return self;
    }
    /// The storage of a container, which is its identity (`is`, `id()`):
    /// the same whether it is held as a dynamic value or by its type.
    fn storageOf(self: __ZSelf) ?usize {
        return switch (self) {
            .list, .tuple => @intFromPtr(self.seq().items),
            .dict => @intFromPtr(self.asDict().items),
            .set => @intFromPtr(self.asSet().items),
            .obj => |o| if (o.vt.view) |vw| vw.storage(o.ptr) else null,
            else => null,
        };
    }

    // Numeric value as f64 (for cross-kind comparison / arithmetic).
    fn asF64(self: __ZSelf) f64 {
        return switch (self) {
            .int => |x| x.toF64(),
            .float => |x| x,
            .boolean => |x| if (x) 1.0 else 0.0,
            // (An object of a subclass of a built-in type: its value's.)
            .obj => |o| if (o.vt.value) |val| val(o.ptr).asF64() else std.math.nan(f64),
            else => std.math.nan(f64),
        };
    }

    fn isNumeric(self: __ZSelf) bool {
        return self == .int or self == .float or self == .boolean;
    }

    /// The order of two numeric values (`__zy_num_order`: exact between an
    /// int and a float, null with a nan).
    fn numOrder(a: __ZSelf, b: __ZSelf) ?std.math.Order {
        return switch (a) {
            .int => |x| numOrderWith(x, b),
            .float => |x| numOrderWith(x, b),
            .boolean => |x| numOrderWith(x, b),
            else => unreachable,
        };
    }
    fn numOrderWith(x: anytype, b: __ZSelf) ?std.math.Order {
        return switch (b) {
            .int => |y| __zy_num_order(x, y),
            .float => |y| __zy_num_order(x, y),
            .boolean => |y| __zy_num_order(x, y),
            else => unreachable,
        };
    }

    // Python truthiness for a dynamic value (an exception its `__bool__`
    // raises: `truthyTry`).
    inline fn truthy(self: __ZSelf) bool {
        return switch (self) {
            .none => false,
            .int => |x| x.r != 0,
            .float => |x| x != 0.0,
            .boolean => |x| x,
            .str => |x| x.len != 0,
            .list => self.asList().len() != 0,
            .dict => self.asDict().len() != 0,
            .set => self.asSet().len() != 0,
            .tuple => self.asTuple().len() != 0,
            .obj => self.truthyObj() catch __zy_unhandled(),
        };
    }
    noinline fn truthyObj(self: __ZSelf) __zy_RErr!bool {
        @branchHint(.cold);
        const o = self.obj;
        return if (o.vt.truth) |t| try t(o.ptr) else if (o.vt.len) |l| (try l(o.ptr)) != 0 else if (self.isBytesLike()) __zy_b_view(self).len != 0 else true;
    }
    inline fn truthyTry(self: __ZSelf) __zy_RErr!bool {
        return switch (self) {
            .none => false,
            .int => |x| x.r != 0,
            .float => |x| x != 0.0,
            .boolean => |x| x,
            .str => |x| x.len != 0,
            .list => self.asList().len() != 0,
            .dict => self.asDict().len() != 0,
            .set => self.asSet().len() != 0,
            .tuple => self.asTuple().len() != 0,
            .obj => self.truthyObj(),
        };
    }
    fn isBytesLike(self: __ZSelf) bool {
        return self == .obj and (self.obj.vt == __zy_obj_vt(ZyBytes) or self.obj.vt == __zy_obj_vt(ZyBytearray));
    }

    // Structural equality with Python's cross-numeric semantics (1 == 1.0,
    // True == 1). Different non-numeric kinds are never equal.
    inline fn eql(a0: __ZSelf, b0: __ZSelf) bool {
        if (a0 == .int and b0 == .int) return a0.int.eq(b0.int);
        if (a0 == .float and b0 == .float) return a0.float == b0.float;
        if (a0 == .str and b0 == .str) return std.mem.eql(u8, a0.str, b0.str);
        if (a0 == .none or b0 == .none) return a0 == .none and b0 == .none;
        return eqlSlow(a0, b0);
    }
    noinline fn eqlSlow(a0: __ZSelf, b0: __ZSelf) bool {
        // (A typed container by reference: by its items.)
        const a = a0.unview();
        const b = b0.unview();
        if (a == .none or b == .none) return a == .none and b == .none;
        if (a.isNumeric() and b.isNumeric()) {
            if (a == .int and b == .int) return a.int.eq(b.int);
            return numOrder(a, b) == .eq;
        }
        if (a == .str and b == .str) return std.mem.eql(u8, a.str, b.str);
        // A dict's keys or items view and a set (or another such view): as
        // sets.
        if ((a == .obj and a.obj.vt.as_set != null) or (b == .obj and b.obj.vt.as_set != null)) {
            const sa = if (a == .obj and a.obj.vt.as_set != null) a.obj.vt.as_set.?(a.obj.ptr) else a;
            const sb = if (b == .obj and b.obj.vt.as_set != null) b.obj.vt.as_set.?(b.obj.ptr) else b;
            if (sa == .set and sb == .set) return ZyAny.eql(sa, sb);
        }
        // Dos objetos: su `__eq__` si lo tienen (y son de la misma clase), si
        // no, identidad.
        if (a == .obj or b == .obj) {
            // An object and another value: the object's `__eq__` with it
            // (through the operator bridge), when it takes that type.
            // The left one's `__eq__`, then the right one's (Python's order,
            // `cmpProto`), through the operator bridge when its
            // specialization takes a value of any type; else the bridge
            // between two objects of the class, else identity.
            if (a != .obj or b != .obj) {
                if ((cmpProto(a, b, 'e') catch __zy_unhandled())) |r| return r.truthy();
                return false;
            }
            if ((cmpProto(a, b, 'e') catch __zy_unhandled())) |r| return r.truthy();
            if (a.obj.ptr == b.obj.ptr) return true;
            return a.obj.vt == b.obj.vt and a.obj.vt.eq(a.obj.ptr, b.obj.ptr);
        }
        // Listas con listas y tuplas con tuplas, elemento a elemento.
        if ((a == .list and b == .list) or (a == .tuple and b == .tuple)) {
            // (A deque equals only a deque.)
            if (a.seq().is_deque != b.seq().is_deque) return false;
            const x = a.seq().slice();
            const y = b.seq().slice();
            if (x.len != y.len) return false;
            for (x, y) |p, q| if (!ZyAny.eql(p, q)) return false;
            return true;
        }
        if (a == .dict and b == .dict) {
            const x = a.asDict();
            const y = b.asDict();
            if (x.len() != y.len()) return false;
            for (x.items.items) |e| {
                if (!e.used) continue;
                const o = y.get(e.key) orelse return false;
                if (!ZyAny.eql(e.value, o)) return false;
            }
            return true;
        }
        if (a == .set and b == .set) {
            const x = a.asSet();
            const y = b.asSet();
            if (x.len() != y.len()) return false;
            for (x.slice()) |e| if (!y.contains(e)) return false;
            return true;
        }
        return false;
    }

    // Three-way comparison for `<`, `<=`, `>`, `>=`. Numeric kinds compare by
    // value (mixing int/float like Python); strings compare lexicographically.
    // Ordering between unrelated kinds is undefined in Python (raises); here
    // we panic to surface the type error rather than silently misbehave.
    /// Whether `order` can compare the two (the kinds it knows how to).
    fn orderable(a: __ZSelf, b: __ZSelf) bool {
        if (a.isNumeric() and b.isNumeric()) return true;
        if (a == .str and b == .str) return true;
        // (An object takes part through its operator, on either side: `b`'s
        // reflected one.)
        if (a == .obj) if (a.obj.vt.binop != null) return true;
        if (b == .obj) if (b.obj.vt.binop != null) return true;
        if ((a == .tuple and b == .tuple) or (a == .list and b == .list)) return true;
        if ((a == .boolean and (b == .boolean or b.isNumeric())) or (b == .boolean and a.isNumeric())) return true;
        return false;
    }
    fn isNotImplemented(v: __ZSelf) bool {
        return v == .obj and v.obj.ptr == @as(*anyopaque, @ptrCast(&__zy_notimpl_cell));
    }
    /// `a < b`, `a <= b`, `a > b`, `a >= b` (`op` 'l', 'L', 'g', 'G') as
    /// Python does them: the left object's method (`__lt__`...), else the
    /// right one's reflected method (`b.__gt__(a)`), each unless it gives
    /// NotImplemented; values of the built-in types by `order`; else the
    /// TypeError.
    /// Whether the right operand goes first in `a op b`: an object of a
    /// proper subclass of the left one's class that defines the reflected
    /// dunder `rname` itself (Python's rule).
    fn rightFirst(a: __ZSelf, b: __ZSelf, rname: []const u8) bool {
        if (a != .obj or b != .obj or a.obj.vt == b.obj.vt or a.obj.vt.mro.len == 0) return false;
        const an = a.obj.vt.mro[0];
        const sub = for (b.obj.vt.mro[@min(1, b.obj.vt.mro.len)..]) |n| {
            if (std.mem.eql(u8, n, an)) break true;
        } else false;
        if (!sub) return false;
        for (b.obj.vt.own) |d| if (std.mem.eql(u8, d, rname)) return true;
        return false;
    }
    /// Python's comparison `a op b` between objects: `a`'s dunder, then
    /// `b`'s mirror (first, by `rightFirst`), NotImplemented passing the
    /// turn; null when neither takes it.
    fn cmpProto(a: __ZSelf, b: __ZSelf, comptime op: u8) __zy_RErr!?__ZSelf {
        const refl: u8 = switch (op) {
            'l' => 'g', 'L' => 'G', 'g' => 'l', 'G' => 'L', 'e' => 'e', 'n' => 'n', else => unreachable,
        };
        const rname = switch (refl) {
            'l' => "__lt__", 'L' => "__le__", 'g' => "__gt__", 'G' => "__ge__", 'e' => "__eq__", else => "__ne__",
        };
        const first = rightFirst(a, b, rname);
        var turn: u8 = 0;
        while (turn < 2) : (turn += 1) {
            const mirror = (turn == 0) == first;
            if (mirror) {
                if (try cmpSlot(b, a, refl)) |r| if (!r.isNotImplemented()) return r;
            } else {
                if (try cmpSlot(a, b, op)) |r| if (!r.isNotImplemented()) return r;
            }
        }
        return null;
    }
    /// `x.<method of op>(y)` for an object `x`, null when its class has none.
    /// A class without `__ne__` has object's: what its `__eq__` gives,
    /// inverted (NotImplemented as is).
    fn cmpSlot(x: __ZSelf, y: __ZSelf, comptime op: u8) __zy_RErr!?__ZSelf {
        if (x != .obj) return null;
        const f = x.obj.vt.binop orelse return null;
        if (try f(x, y, op)) |r| return r;
        if (comptime op == 'n') if (try f(x, y, 'e')) |r| {
            return if (r.isNotImplemented()) r else .{ .boolean = !r.truthy() };
        };
        return null;
    }
    /// `a op b` (`op` 'l', 'L', 'g', 'G', 'e', 'n') between values whose
    /// comparison runs Python's whole protocol (`Node.dyn_proto`): what the
    /// method that takes it gives, any value; none taking it, identity for
    /// `==` / `!=`, else Python's TypeError.
    fn cmpValueTry(a0: __ZSelf, b0: __ZSelf, comptime op: u8) __zy_RErr!__ZSelf {
        const a = a0.unview();
        const b = b0.unview();
        if (try cmpProto(a, b, op)) |r| return r;
        if (comptime op == 'e' or op == 'n') {
            // (No method took it: identity for objects, but a runtime
            // object without operators, its own equality, as `eql`; values,
            // theirs.)
            const same = if (a == .obj or b == .obj)
                (a == .obj and b == .obj and (a.obj.ptr == b.obj.ptr or (a.obj.vt == b.obj.vt and a.obj.vt.binop == null and a.obj.vt.eq(a.obj.ptr, b.obj.ptr))))
            else
                a.eql(b);
            return .{ .boolean = if (comptime op == 'e') same else !same };
        }
        // (No object took it: the values' own order, or the TypeError.)
        return .{ .boolean = try richcmp(a, b, op) };
    }
    fn richcmp(a: __ZSelf, b: __ZSelf, comptime op: u8) __zy_RErr!bool {
        if (try cmpProto(a, b, op)) |r| return r.truthy();
        // (An object no comparison method took: no other order, the
        // TypeError below.)
        if (a.isNumeric() and b.isNumeric()) {
            const no = numOrder(a, b) orelse return false;
            return switch (op) {
                'l' => no == .lt, 'L' => no != .gt, 'g' => no == .gt, else => no != .lt,
            };
        }
        if (orderable(a, b) and a != .obj and b != .obj) {
            const o = order(a, b);
            return switch (op) {
                'l' => o < 0, 'L' => o <= 0, 'g' => o > 0, else => o >= 0,
            };
        }
        const sym = switch (op) {
            'l' => "<", 'L' => "<=", 'g' => ">", else => ">=",
        };
        return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' not supported between instances of '{s}' and '{s}'", .{ sym, __zy_type_repr_name(a.pyType()), __zy_type_repr_name(b.pyType()) }) catch "TypeError");
    }
    fn order(a0: __ZSelf, b0: __ZSelf) i8 {
        const a = a0.unview();
        const b = b0.unview();
        if (a.isNumeric() and b.isNumeric()) {
            if (a == .int and b == .int) {
                return switch (a.int.cmp(b.int)) { .lt => -1, .eq => 0, .gt => 1 };
            }
            return switch (numOrder(a, b) orelse .eq) { .lt => -1, .eq => 0, .gt => 1 };
        }
        if (a == .str and b == .str) {
            return switch (std.mem.order(u8, a.str, b.str)) { .lt => -1, .eq => 0, .gt => 1 };
        }
        // An object on either side: `a < b` by Python's protocol (`a`'s
        // `__lt__`, else `b`'s `__gt__`), then `b < a`.
        if (a == .obj or b == .obj) if (cmpProto(a, b, 'l') catch __zy_unhandled()) |r| {
            if (r.truthy()) return -1;
            if (cmpProto(b, a, 'l') catch __zy_unhandled()) |r2| if (r2.truthy()) return 1;
            return 0;
        };
        // Dos tuplas o dos listas: elemento a elemento, luego la longitud.
        if ((a == .tuple and b == .tuple) or (a == .list and b == .list)) {
            const xs = a.seq().items.items;
            const ys = b.seq().items.items;
            for (xs[0..@min(xs.len, ys.len)], ys[0..@min(xs.len, ys.len)]) |x, y| {
                const o = x.order(y);
                if (o != 0) return o;
            }
            return if (xs.len < ys.len) -1 else if (xs.len > ys.len) 1 else 0;
        }
        if (a == .boolean or b == .boolean) {
            const x: i64 = if (a == .boolean) @intFromBool(a.boolean) else a.asZyInt().toI64();
            const y: i64 = if (b == .boolean) @intFromBool(b.boolean) else b.asZyInt().toI64();
            return if (x < y) -1 else if (x > y) 1 else 0;
        }
        @panic(std.fmt.allocPrint(__zy_str_alloc(), "TypeError: '<' not supported between instances of '{s}' and '{s}'", .{ a.pyType(), b.pyType() }) catch "TypeError: '<' not supported");
    }

    // Aritmética sobre valores dinámicos, con las reglas de Python: dos
    // enteros dan un entero exacto, cualquier float arrastra a float, dos
    // strings se concatenan y `str * int` repite. Un bool es un entero. Lo
    // que Python rechaza con TypeError aquí aborta con ese mismo mensaje:
    // no hay una respuesta silenciosa que sea correcta.
    /// The Python type name of the value (`int`, `str`, `tuple`...).
    fn pyType(self0: __ZSelf) []const u8 {
        const self = self0.kind();
        return switch (self) {
            .none => "NoneType",
            .boolean => "bool",
            // (Its class's name, as Python's messages give it: not its repr;
            // a C type's with its module.)
            .obj => |o| o.vt.tp_name orelse __zy_type_repr_name(o.vt.typename),
            else => @tagName(self),
        };
    }
    /// `a + b` (and the other arithmetic operators) as Python does it, with
    /// its TypeError and ZeroDivisionError as exceptions.
    /// 1 for `bytes`, 2 for `bytearray`, 0 for anything else.
    fn bytesKind(x: __ZSelf) u8 {
        if (x != .obj) return 0;
        if (x.obj.vt == __zy_obj_vt(ZyBytes)) return 1;
        if (x.obj.vt == __zy_obj_vt(ZyBytearray)) return 2;
        return 0;
    }
    /// Whether `a op b` is an operation of the built-in types on these
    /// values (objects with their own operators aside).
    fn arithOk(a: __ZSelf, b: __ZSelf, comptime op: u8) bool {
        if (comptime op == '&' or op == '|' or op == '^' or op == '<' or op == '>') {
            const intlike = (a == .int or a == .boolean) and (b == .int or b == .boolean);
            const sets = (op == '&' or op == '|' or op == '^') and a == .set and b == .set;
            const dicts = op == '|' and a == .dict and b == .dict;
            return intlike or sets or dicts;
        }
        return (a.isNumeric() and b.isNumeric()) or
            (op == '+' and a.bytesKind() != 0 and b.bytesKind() != 0) or
            (op == '*' and (a.bytesKind() != 0 and (b == .int or b == .boolean) or b.bytesKind() != 0 and (a == .int or a == .boolean))) or
            (op == '-' and a == .set and b == .set) or
            (op == '+' and a == .str and b == .str) or
            (op == '*' and ((a == .str or a == .list) and b.isNumeric() or (b == .str or b == .list) and a.isNumeric())) or
            (op == '*' and (a == .tuple and b.isNumeric() or b == .tuple and a.isNumeric())) or
            (op == '+' and a == .list and b == .list) or (op == '+' and a == .tuple and b == .tuple) or (op == 'm' and a == .str);
    }
    inline fn arithTry(a: __ZSelf, b: __ZSelf, comptime op: u8) __zy_RErr!__ZSelf {
        // Hot-path numeric scalar dispatch before object/type-error checks.
        if (a == .int and b == .int) {
            if (comptime op == '+') return .{ .int = ZyInt.add(a.int, b.int) };
            if (comptime op == '-') return .{ .int = ZyInt.sub(a.int, b.int) };
            if (comptime op == '*') return .{ .int = ZyInt.mul(a.int, b.int) };
            if (comptime op == '&') return .{ .int = ZyInt.bit_and(a.int, b.int) };
            if (comptime op == '|') return .{ .int = ZyInt.bit_or(a.int, b.int) };
            if (comptime op == '^') return .{ .int = ZyInt.bit_xor(a.int, b.int) };
            if (comptime op == '/' or op == 'f' or op == 'm') {
                if (b.int.r == 0) return __zy_raise(__ZY_ZERO_DIVISION_ERROR, "division by zero");
                if (comptime op == '/') return .{ .float = ZyInt.truediv(a.int, b.int) };
                if (comptime op == 'f') return .{ .int = a.int.floordiv(b.int) };
                return .{ .int = a.int.mod(b.int) };
            }
            if (comptime op == '<') return .{ .int = try ZyInt.bit_lshiftTry(a.int, b.int) };
            if (comptime op == '>') return .{ .int = try ZyInt.bit_rshiftTry(a.int, b.int) };
        }
        if (a == .float and b == .float) {
            if (comptime op == '+') return .{ .float = a.float + b.float };
            if (comptime op == '-') return .{ .float = a.float - b.float };
            if (comptime op == '*') return .{ .float = a.float * b.float };
            if (comptime op == '/') {
                if (b.float == 0.0) return __zy_raise(__ZY_ZERO_DIVISION_ERROR, "division by zero");
                return .{ .float = a.float / b.float };
            }
        }
        return a.arithTrySlow(b, op);
    }
    noinline fn arithTrySlow(a: __ZSelf, b: __ZSelf, comptime op: u8) __zy_RErr!__ZSelf {
        @branchHint(.cold);
        // An object that defines its own operators (a C extension's).
        const objs = (a == .obj and (a.obj.vt.binop != null or a.obj.vt.toint != null)) or (b == .obj and (b.obj.vt.binop != null or b.obj.vt.toint != null));
        const bitop = op == '&' or op == '|' or op == '^' or op == '<' or op == '>';
        const intlike = (a == .int or a == .boolean) and (b == .int or b == .boolean);
        if (bitop) {
            if (!(objs or arithOk(a, b, op))) {
                const sym = switch (op) {
                    '&' => "&", '|' => "|", '^' => "^", '<' => "<<", else => ">>",
                };
                return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "unsupported operand type(s) for {s}: '{s}' and '{s}'", .{ sym, a.pyType(), b.pyType() }) catch "unsupported operand type(s)");
            }
            if ((op == '<' or op == '>') and intlike and ZyInt.cmp(b.asZyInt(), ZyInt.fromI64(0)) == .lt)
                return __zy_raise(__ZY_VALUE_ERROR, "negative shift count");
            return a.arithImpl(b, op);
        }
        if (!(objs or arithOk(a, b, op))) {
            const sym = switch (op) {
                '+' => "+", '-' => "-", '*' => "*", '/' => "/", 'f' => "//", 'm' => "%", 'p' => "** or pow()", '@' => "@", else => "?",
            };
            return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "unsupported operand type(s) for {s}: '{s}' and '{s}'", .{ sym, a.pyType(), b.pyType() }) catch "unsupported operand type(s)");
        }
        if (!objs and (op == '/' or op == 'f' or op == 'm') and a.isNumeric() and b.isNumeric() and b.asF64() == 0.0) {
            return __zy_raise(__ZY_ZERO_DIVISION_ERROR, "division by zero");
        }
        return a.arithImpl(b, op);
    }
    inline fn arith(a: __ZSelf, b: __ZSelf, comptime op: u8) __ZSelf {
        return a.arithImpl(b, op) catch __zy_unhandled();
    }
    /// `a op= b` (the in-place operator): a list, dict, set or bytearray
    /// changes itself and is the result (`__zy_inplace` of the typed ones);
    /// anything else is `a op b`.
    fn iarithTry(a: __ZSelf, b: __ZSelf, comptime op: u8) __zy_RErr!__ZSelf {
        // A typed container held by reference: the change made on a dynamic
        // copy of its items, then put back in it.
        if (a == .obj) if (a.obj.vt.view) |vw| {
            const s = vw.snapshot(a.obj.ptr);
            if (try s.inplaceOn(b, op)) {
                try vw.writeback(a.obj.ptr, s);
                return a;
            }
            return a.arithTry(b, op);
        };
        if (try a.inplaceOn(b, op)) return a;
        return a.arithTry(b, op);
    }
    fn iarith(a: __ZSelf, b: __ZSelf, comptime op: u8) __ZSelf {
        return a.iarithTry(b, op) catch __zy_unhandled();
    }
    /// `iarithTry` on a built-in mutable value: whether `op` changed it in
    /// place (false: Python's `a op b` decides, a frozenset's, an error).
    fn inplaceOn(a: __ZSelf, b0: __ZSelf, comptime op: u8) __zy_RErr!bool {
        const b = b0.unview();
        const scalar = b == .int or b == .boolean or b == .float or b == .none;
        switch (a) {
            .list => {
                if (op == '+') {
                    if (scalar) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object is not iterable", .{b.pyType()}) catch "object is not iterable");
                    // (A copy: `xs += xs` reads from what is growing.)
                    const more = __zy_alloc_for(__ZSelf).dupe(__ZSelf, b.iterSlice()) catch @panic("MemoryError");
                    const xs = a.asList();
                    for (more) |e| xs.append(e);
                    return true;
                }
                if (op == '*' and (b == .int or b == .boolean)) {
                    a.asList().imul(b.asZyInt());
                    return true;
                }
                return false;
            },
            .dict => {
                const d = a.asDict();
                if (d.hidx.mode == __ZyDictMode.counter) {
                    if (b != .dict or !(op == '+' or op == '-' or op == '&' or op == '|')) return false;
                    // A Counter: only the positive counts stay.
                    const r = (try a.arithTry(b, op)).asDict();
                    d.items.* = r.items.*;
                    d.hidx.takeIndex(r.hidx);
                    d.hidx.dead = r.hidx.dead;
                    return true;
                }
                if (op != '|') return false;
                if (scalar) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object is not iterable", .{b.pyType()}) catch "object is not iterable");
                d.update(b);
                return true;
            },
            .set => {
                const st = a.asSet();
                if (b != .set or st.frozen) return false;
                const o = b.asSet().*;
                switch (op) {
                    '|' => st.update(o),
                    '-' => st.difference_update(o),
                    '&' => st.intersection_update(o),
                    '^' => st.symmetric_difference_update(o),
                    else => return false,
                }
                return true;
            },
            .obj => {
                if (a.bytesKind() != 2) return false;
                const p: *ZyBytearray = @ptrCast(@alignCast(a.obj.ptr));
                if (op == '+' and b.bytesKind() != 0) {
                    p.extend(b);
                    return true;
                }
                if (op == '*' and (b == .int or b == .boolean)) {
                    p.imul(b.asZyInt());
                    return true;
                }
                return false;
            },
            else => return false,
        }
    }
    /// What an object's operator raises goes out (`arithTry`).
    inline fn arithImpl(a: __ZSelf, b: __ZSelf, comptime op: u8) __zy_RErr!__ZSelf {
        // Hot-loop fast paths for numeric scalars: bypass object vtable/bytes/container dispatch.
        if (a == .int and b == .int) {
            if (comptime op == '+') return .{ .int = ZyInt.add(a.int, b.int) };
            if (comptime op == '-') return .{ .int = ZyInt.sub(a.int, b.int) };
            if (comptime op == '*') return .{ .int = ZyInt.mul(a.int, b.int) };
            if (comptime op == '/') {
                if (b.int.r == 0) @panic("ZeroDivisionError: division by zero");
                return .{ .float = ZyInt.truediv(a.int, b.int) };
            }
            if (comptime op == 'f') return .{ .int = a.int.floordiv(b.int) };
            if (comptime op == 'm') return .{ .int = a.int.mod(b.int) };
            if (comptime op == '&') return .{ .int = ZyInt.bit_and(a.int, b.int) };
            if (comptime op == '|') return .{ .int = ZyInt.bit_or(a.int, b.int) };
            if (comptime op == '^') return .{ .int = ZyInt.bit_xor(a.int, b.int) };
            if (comptime op == '<') return .{ .int = try ZyInt.bit_lshiftTry(a.int, b.int) };
            if (comptime op == '>') return .{ .int = try ZyInt.bit_rshiftTry(a.int, b.int) };
        }
        if (a == .float and b == .float) {
            if (comptime op == '+') return .{ .float = a.float + b.float };
            if (comptime op == '-') return .{ .float = a.float - b.float };
            if (comptime op == '*') return .{ .float = a.float * b.float };
            if (comptime op == '/') {
                if (b.float == 0.0) @panic("ZeroDivisionError: division by zero");
                return .{ .float = a.float / b.float };
            }
        }
        return a.arithImplSlow(b, op);
    }
    noinline fn arithImplSlow(a: __ZSelf, b: __ZSelf, comptime op: u8) __zy_RErr!__ZSelf {
        @branchHint(.cold);
        // An object with its own operators: Python's protocol, `a.__op__(b)`
        // then `b.__rop__(a)` (not for two objects of the same class; first,
        // by `rightFirst`), NotImplemented passing the turn; from every one
        // that has the operator, Python's TypeError.
        var declined = false;
        const rname = switch (op) {
            '+' => "__radd__", '-' => "__rsub__", '*' => "__rmul__", '/' => "__rtruediv__", 'f' => "__rfloordiv__", 'm' => "__rmod__", 'p' => "__rpow__", '@' => "__rmatmul__", '&' => "__rand__", '|' => "__ror__", '^' => "__rxor__", '<' => "__rlshift__", '>' => "__rrshift__", else => "",
        };
        const same = a == .obj and b == .obj and a.obj.vt == b.obj.vt;
        const first = rightFirst(a, b, rname);
        var turn: u8 = 0;
        while (turn < 2) : (turn += 1) {
            const refl = (turn == 0) == first;
            if (refl) {
                if (!same) if (b == .obj) if (b.obj.vt.binop) |f| if (try f(a, b, op)) |r| {
                    if (!r.isNotImplemented()) return r;
                    declined = true;
                };
            } else {
                if (a == .obj) if (a.obj.vt.binop) |f| if (try f(a, b, op)) |r| {
                    if (!r.isNotImplemented()) return r;
                    declined = true;
                };
            }
        }
        // An object of a class that takes no part in this operator (no
        // method for it either way, not an integer, not bytes): the
        // TypeError, as when every method declined (`1 - timedelta(1)`).
        const bystander = struct {
            fn of(x: __ZSelf) bool {
                return x == .obj and x.obj.vt.binop != null and x.obj.vt.toint == null and x.obj.vt.view == null and x.bytesKind() == 0;
            }
        }.of;
        if (!declined and (bystander(a) or bystander(b))) declined = true;
        if (declined) {
            const sym = switch (op) {
                '+' => "+", '-' => "-", '*' => "*", '/' => "/", 'f' => "//", 'm' => "%", 'p' => "** or pow()", '@' => "@", '&' => "&", '|' => "|", '^' => "^", '<' => "<<", '>' => ">>", else => "?",
            };
            return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "unsupported operand type(s) for {s}: '{s}' and '{s}'", .{ sym, a.pyType(), b.pyType() }) catch "unsupported operand type(s)");
        }
        // An object that is an integer (an `IntEnum` member): its value.
        // `@` is only an object's (`__matmul__`).
        if (comptime op == '@') @panic("TypeError: unsupported operand type(s) for @");
        if (a == .obj) if (a.obj.vt.toint) |ti| return __ZSelf.arithImpl(.{ .int = ti(a.obj.ptr) }, b, op);
        if (b == .obj) if (b.obj.vt.toint) |ti| return __ZSelf.arithImpl(a, .{ .int = ti(b.obj.ptr) }, op);
        // Bytes-like values: `+` joins them (of the left one's type:
        // `bytearray + bytes` is a bytearray), `* n` repeats one.
        if (op == '+' and a.bytesKind() != 0 and b.bytesKind() != 0) {
            const x = __zy_b_view(a);
            const y = __zy_b_view(b);
            const buf = __zy_str_alloc().alloc(u8, x.len + y.len) catch @panic("MemoryError");
            @memcpy(buf[0..x.len], x);
            @memcpy(buf[x.len..], y);
            return if (a.bytesKind() == 1) __ZSelf.from(ZyBytes{ .data = buf }) else __ZSelf.from(ZyBytearray.fromSlice(buf));
        }
        if (op == '*' and ((a.bytesKind() != 0 and (b == .int or b == .boolean)) or (b.bytesKind() != 0 and (a == .int or a == .boolean)))) {
            const bs = if (a.bytesKind() != 0) a else b;
            const times = if (a.bytesKind() != 0) b else a;
            const rep = try __zy_str_repeat_try(__zy_b_view(bs), try __zy_repeat_count(times), "repeated bytes are too long");
            return if (bs.bytesKind() == 1) __ZSelf.from(ZyBytes{ .data = rep }) else __ZSelf.from(ZyBytearray.fromSlice(rep));
        }
        // `s - t` between sets: the items of `s` not in `t`.
        if (comptime op == '-') if (a == .set and b == .set) {
            var out = ZySet(ZyAny).init();
            for (a.asSet().slice()) |x| if (!b.asSet().contains(x)) out.add(x);
            return .{ .set = __zy_box_handle(out) };
        };
        // Two `Counter`s: `+`, `-`, `&`, `|` count by count, a new Counter
        // of the positive counts, as CPython's.
        if (comptime op == '+' or op == '-' or op == '&' or op == '|') if (a == .dict and b == .dict and a.asDict().hidx.mode == __ZyDictMode.counter) {
            const da = a.asDict();
            const db = b.asDict();
            var d = ZyDict(ZyAny, ZyAny).init();
            d.hidx.mode = __ZyDictMode.counter;
            const zero = ZyAny.from(@as(i64, 0));
            for (da.items.items) |e| if (e.used) {
                const other = db.get(e.key) orelse zero;
                const v = switch (op) {
                    '+' => try e.value.arithImpl(other, '+'),
                    '-' => try e.value.arithImpl(other, '-'),
                    '&' => if (e.value.numOrder(other) == .lt) e.value else other,
                    else => if (e.value.numOrder(other) == .gt) e.value else other,
                };
                if (v.numOrder(zero) == .gt) d.put(e.key, v);
            };
            if (op == '+' or op == '|') for (db.items.items) |e| if (e.used and da.get(e.key) == null) {
                if (e.value.numOrder(zero) == .gt) d.put(e.key, e.value);
            };
            return .{ .dict = __zy_box_handle(d) };
        };
        // `&`, `|`, `^`, `<<`, `>>`: on integers (two bools give a bool),
        // and the set and dict operators.
        if (comptime op == '&' or op == '|' or op == '^' or op == '<' or op == '>') {
            if (a == .boolean and b == .boolean and (op == '&' or op == '|' or op == '^')) {
                return .{ .boolean = switch (op) {
                    '&' => a.boolean and b.boolean,
                    '|' => a.boolean or b.boolean,
                    else => a.boolean != b.boolean,
                } };
            }
            if (a == .set and b == .set) {
                var out = ZySet(ZyAny).init();
                const xs = a.asSet().slice();
                const ys = b.asSet().slice();
                switch (op) {
                    '|' => {
                        for (xs) |x| out.add(x);
                        for (ys) |y| out.add(y);
                    },
                    '&' => for (xs) |x| if (b.asSet().contains(x)) out.add(x),
                    else => {
                        for (xs) |x| if (!b.asSet().contains(x)) out.add(x);
                        for (ys) |y| if (!a.asSet().contains(y)) out.add(y);
                    },
                }
                return .{ .set = __zy_box_handle(out) };
            }
            if (a == .dict and b == .dict and op == '|') {
                var d = ZyDict(ZyAny, ZyAny).init();
                for (a.asDict().items.items) |e| if (e.used) d.put(e.key, e.value);
                for (b.asDict().items.items) |e| if (e.used) d.put(e.key, e.value);
                return .{ .dict = __zy_box_handle(d) };
            }
            if (!((a == .int or a == .boolean) and (b == .int or b == .boolean)))
                @panic("TypeError: unsupported operand type(s) for this operation");
            const x = a.asZyInt();
            const y = b.asZyInt();
            return .{ .int = switch (op) {
                '&' => ZyInt.bit_and(x, y),
                '|' => ZyInt.bit_or(x, y),
                '^' => ZyInt.bit_xor(x, y),
                '<' => try ZyInt.bit_lshiftTry(x, y),
                else => try ZyInt.bit_rshiftTry(x, y),
            } };
        }
        // `fmt % x`: the formatting operator.
        if (op == 'm' and a == .str) return .{ .str = try __zy_pct_val_try(a.str, b) };
        if (a == .str or b == .str) {
            if (op == '+' and a == .str and b == .str) {
                return .{ .str = __zy_concat(a.str, b.str) };
            }
            if (op == '*' and a == .str and b.isNumeric()) {
                return .{ .str = try __zy_str_repeat_try(a.str, try __zy_repeat_count(b), "repeated string is too long") };
            }
            if (op == '*' and b == .str and a.isNumeric()) {
                return .{ .str = try __zy_str_repeat_try(b.str, try __zy_repeat_count(a), "repeated string is too long") };
            }
            @panic("TypeError: unsupported operand type(s) for this operation");
        }
        // Tuplas: lo mismo, en una tupla nueva.
        if (a == .tuple or b == .tuple) {
            var out = ZyList(ZyAny).init();
            out.is_tuple = true;
            if (op == '+' and a == .tuple and b == .tuple) {
                for (a.asTuple().items.items) |x| out.append(x);
                for (b.asTuple().items.items) |x| out.append(x);
                return .{ .tuple = __zy_box_handle(out) };
            }
            if (op == '*' and (a == .tuple) != (b == .tuple)) {
                const l = if (a == .tuple) a else b;
                const k = try __zy_repeat_count(if (a == .tuple) b else a);
                if (k > 0 and l.asTuple().items.items.len > 0 and @as(u64, @intCast(k)) > std.math.maxInt(i64) / @as(u64, l.asTuple().items.items.len)) return __zy_raise(__ZY_MEMORY_ERROR, "");
                var i: i64 = 0;
                while (i < k) : (i += 1) for (l.asTuple().items.items) |x| out.append(x);
                return .{ .tuple = __zy_box_handle(out) };
            }
            @panic("TypeError: unsupported operand type(s) for this operation");
        }
        // Listas: `+` concatena y `*` repite, en una lista nueva.
        if (a == .list or b == .list) {
            var out = ZyList(ZyAny).init();
            if (op == '+' and a == .list and b == .list) {
                for (a.asList().items.items) |x| out.append(x);
                for (b.asList().items.items) |x| out.append(x);
                return .{ .list = __zy_box_handle(out) };
            }
            if (op == '*' and (a == .list) != (b == .list)) {
                const l = if (a == .list) a else b;
                const k = try __zy_repeat_count(if (a == .list) b else a);
                if (k > 0 and l.asList().items.items.len > 0 and @as(u64, @intCast(k)) > std.math.maxInt(i64) / @as(u64, l.asList().items.items.len)) return __zy_raise(__ZY_MEMORY_ERROR, "");
                var i: i64 = 0;
                while (i < k) : (i += 1) for (l.asList().items.items) |x| out.append(x);
                return .{ .list = __zy_box_handle(out) };
            }
            @panic("TypeError: unsupported operand type(s) for this operation");
        }
        if (!a.isNumeric() or !b.isNumeric()) {
            @panic("TypeError: unsupported operand type(s) for this operation");
        }
        // La división verdadera siempre da float, como en Python 3.
        if (op == '/') {
            const y = b.asF64();
            if (y == 0.0) @panic("ZeroDivisionError: division by zero");
            if (a == .int and b == .int) return .{ .float = ZyInt.truediv(a.int, b.int) };
            return .{ .float = a.asF64() / y };
        }
        if (a == .float or b == .float) {
            const x = a.asF64();
            const y = b.asF64();
            if (op == 'p' and x < 0.0 and std.math.isFinite(x) and std.math.isFinite(y) and @trunc(y) != y) {
                return __zy_cpow_neg_any(x, y);
            }
            return .{ .float = switch (op) {
                '+' => x + y,
                '-' => x - y,
                '*' => x * y,
                'f' => blk: {
                    if (y == 0.0) @panic("ZeroDivisionError: division by zero");
                    break :blk __zy_ffloordiv(x, y);
                },
                'm' => blk: {
                    if (y == 0.0) @panic("ZeroDivisionError: division by zero");
                    break :blk __zy_fmod_py(x, y);
                },
                'p' => __zy_c_pow(x, y),
                else => unreachable,
            } };
        }
        const x = a.asZyInt();
        const y = b.asZyInt();
        return .{ .int = switch (op) {
            '+' => ZyInt.add(x, y),
            '-' => ZyInt.sub(x, y),
            '*' => ZyInt.mul(x, y),
            'f' => x.floordiv(y),
            'm' => x.mod(y),
            'p' => __zy_pow2(x, y),
            else => unreachable,
        } };
    }

    fn asZyInt(self: __ZSelf) ZyInt {
        return switch (self) {
            .int => |x| x,
            .boolean => |x| ZyInt.fromI64(if (x) 1 else 0),
            .float => |x| ZyInt.fromI64(@intFromFloat(x)),
            // An object that is an integer (`__index__`, a subclass of
            // `int`), or of a subclass of another built-in type: its value.
            .obj => |o| if (o.vt.toint) |ti| ti(o.ptr) else if (o.vt.value) |val| val(o.ptr).asZyInt() else ZyInt.fromI64(0),
            else => ZyInt.fromI64(0),
        };
    }

    fn asI64(self: __ZSelf) i64 {
        return self.asZyInt().toI64();
    }

    /// `~x`: the int's bitwise inversion (`~True` is -2).
    fn invert(self: __ZSelf) __ZSelf {
        if (self == .int or self == .boolean) return .{ .int = ZyInt.bit_not(self.asZyInt()) };
        // An object: its `__invert__`.
        if (self == .obj) return __zy_dyn_callmethod(self, "__invert__", .{}, __zy_kwdict(.{}));
        @panic("TypeError: bad operand type for unary ~");
    }
    /// `+x`: a number itself (a bool the int), an object's `__pos__`.
    fn pos(self: __ZSelf) __ZSelf {
        return switch (self) {
            .int, .float => self,
            .boolean => |x| .{ .int = ZyInt.fromI64(@intFromBool(x)) },
            .obj => __zy_dyn_callmethod(self, "__pos__", .{}, __zy_kwdict(.{})),
            else => @panic("TypeError: bad operand type for unary +"),
        };
    }
    fn neg(self: __ZSelf) __ZSelf {
        return switch (self) {
            .int => |x| .{ .int = ZyInt.sub(ZyInt.fromI64(0), x) },
            .float => |x| .{ .float = -x },
            .boolean => |x| .{ .int = ZyInt.fromI64(if (x) -1 else 0) },
            // An object (a `Decimal`, a `Fraction`): its `__neg__`.
            .obj => __zy_dyn_callmethod(self, "__neg__", .{}, __zy_kwdict(.{})),
            else => @panic("TypeError: bad operand type for unary -"),
        };
    }

    fn hash(self0: __ZSelf) u64 {
        const self = self0.unview();
        return switch (self) {
            .none => 0,
            // All numeric kinds (int, float, bool) and objects with `__hash__`
            // (complex, Fraction, Decimal, custom classes) hash through CPython's
            // exact modulo-(2**61 - 1) invariant so equal values of any mix of
            // numeric types (e.g. -1, -1.0, -1+0j, 1.5, 1.5+0j, 2**100, float(2**100))
            // always map to the same hash bucket in dicts and sets.
            .int => |x| __zy_hash_i64(__zy_hash_zyint_i64(x)),
            .float => |x| __zy_hash_i64(__zy_hash_f64(x)),
            .boolean => |x| __zy_hash_i64(@intFromBool(x)),
            // (Through `hash(s)`, the int Python gives it: an object whose
            // `__hash__` returns `hash(text)` hashes alike, ElementTree's
            // QName as a key next to its text.)
            .str => |x| __zy_hash_i64(__zy_hash_bytes(x)),
            // Una lista, un dict o un conjunto no son hashables en Python.
            // (A tuple of any length held as its list: as the equal tuple.)
            .list => blk: {
                const xs = self.asList();
                if (!xs.is_tuple) @panic("TypeError: unhashable type: 'list'");
                var h = std.hash.Wyhash.init(0x7475);
                for (xs.items.items) |e| std.hash.autoHash(&h, e.hash());
                break :blk h.final();
            },
            .dict => @panic("TypeError: unhashable type: 'dict'"),
            // A frozenset: its items' hashes in any order (equal sets hash
            // alike); a set has none.
            .set => blk: {
                const st = self.asSet();
                if (!st.frozen) @panic("TypeError: unhashable type: 'set'");
                var h: u64 = 0x6673;
                for (st.slice()) |e| h +%= e.hash() *% 0x9E3779B97F4A7C15;
                break :blk h ^ st.slice().len;
            },
            .tuple => blk: {
                var h = std.hash.Wyhash.init(0x7475);
                for (self.asTuple().slice()) |e| std.hash.autoHash(&h, e.hash());
                break :blk h.final();
            },
            // Its class's `__hash__` (equal objects hash alike, also as a
            // key next to the number it hashes as), else by identity, as
            // `object.__hash__`.
            // (An object of a subclass of a built-in type that does not
            // redefine it: its value's, `hash(MyStr("a")) == hash("a")`.)
            .obj => |o| if (o.vt.hash) |h| __zy_hash_i64(__zy_hash_zyint_i64(h(o.ptr))) else if (o.vt.value != null and !o.vt.unhashable) o.vt.value.?(o.ptr).hash() else @intFromPtr(o.ptr) >> 4,
        };
    }

    fn print(self: __ZSelf, w: *__ZyBuf) void {
        switch (self) {
            .none => w.writeAll("None"),
            .int => |x| x.format(w),
            .float => |x| __zy_print_float(w, x),
            .boolean => |x| w.writeAll(if (x) "True" else "False"),
            .str => |x| w.print("{s}", .{x}),
            // Dentro de un contenedor, Python imprime el `repr` de cada
            // elemento, que es lo que hace el escritor genérico.
            .list => __zy_print_one(w, self.asList().*),
            .dict => __zy_print_one(w, self.asDict().*),
            .set => __zy_print_one(w, self.asSet().*),
            .tuple => {
                const xs = self.asTuple().slice();
                w.writeAll("(");
                for (xs, 0..) |e, i| {
                    if (i > 0) w.writeAll(", ");
                    e.repr(w);
                }
                if (xs.len == 1) w.writeAll(",");
                w.writeAll(")");
            },
            .obj => |o| o.vt.str(o.ptr, w),
        }
    }

    // repr differs from str only for strings (quoted) and None.
    fn repr(self: __ZSelf, w: *__ZyBuf) void {
        switch (self) {
            .str => |x| __zy_write_str_repr(w, x),
            .obj => |o| o.vt.repr(o.ptr, w),
            else => self.print(w),
        }
    }

    fn len(self: __ZSelf) i64 {
        return self.lenTry() catch __zy_unhandled();
    }
    /// `len(x)` where what it raises can be caught: an object's `__len__`
    /// (its TypeError / ValueError, `__zy_len_result_try`), or Python's
    /// TypeError for a value of a type with no length (a number, None).
    fn lenTry(self: __ZSelf) __zy_RErr!i64 {
        return switch (self) {
            .str => |x| @intCast(__zy_str_len(x)),
            .list => @intCast(self.asList().len()),
            .dict => @intCast(self.asDict().len()),
            .set => @intCast(self.asSet().len()),
            .tuple => @intCast(self.asTuple().len()),
            .obj => |o| if (o.vt.len) |f| f(o.ptr) else self.noLen(),
            else => self.noLen(),
        };
    }
    fn noLen(self: __ZSelf) __zy_RErr!i64 {
        return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "object of type '{s}' has no len()", .{self.pyType()}) catch "TypeError");
    }

    /// `v[k]`: índice de lista (con índice negativo, como Python), clave de
    /// dict o carácter de string.
    fn index(self: __ZSelf, k: __ZSelf) __ZSelf {
        if (self == .obj) if (self.obj.vt.getitem) |f| return f(self.obj.ptr, k) catch __zy_unhandled();
        switch (self) {
            .list, .tuple => {
                const xs = self.seq();
                var i = k.asI64();
                const n: i64 = @intCast(xs.len());
                if (i < 0) i += n;
                if (i < 0 or i >= n) @panic(if (self == .tuple) "IndexError: tuple index out of range" else "IndexError: list index out of range");
                return xs.get(i);
            },
            // (A `defaultdict` makes the missing key, a `Counter` gives 0.)
            .dict => return self.asDict().getOrKeyError(k),
            .str => |sv| {
                var i = k.asI64();
                const n: i64 = @intCast(sv.len);
                if (i < 0) i += n;
                if (i < 0 or i >= n) @panic("IndexError: string index out of range");
                const u: usize = @intCast(i);
                return .{ .str = sv[u .. u + 1] };
            },
            else => @panic("TypeError: this dynamic value is not subscriptable"),
        }
    }

    /// `del x[k]` on a dynamic list or dict.
    fn delIndex(self: __ZSelf, k: __ZSelf) void {
        if (self == .obj) if (self.obj.vt.delitem) |f| return f(self.obj.ptr, k) catch __zy_unhandled();
        switch (self) {
            .list => {
                const xs = self.asList();
                if (__zy_slice_key(k)) |s| return __zy_list_delslice(xs, s.start orelse std.math.maxInt(i64), s.stop orelse std.math.minInt(i64), s.step orelse 1);
                var i = k.asI64();
                const n: i64 = @intCast(xs.len());
                if (i < 0) i += n;
                if (i < 0 or i >= n) @panic("IndexError: list assignment index out of range");
                _ = xs.popAt(i);
            },
            .dict => self.asDict().delete(k),
            else => @panic("TypeError: this dynamic value does not support item deletion"),
        }
    }
    fn setIndex(self: __ZSelf, k: __ZSelf, v: __ZSelf) void {
        return self.setIndexTry(k, v) catch __zy_unhandled();
    }
    /// `x[k] = v` where what it raises can be caught: an object's
    /// `__setitem__`, a list's IndexError, a value that takes no items.
    fn setIndexTry(self: __ZSelf, k: __ZSelf, v: __ZSelf) __zy_RErr!void {
        if (self == .obj) if (self.obj.vt.setitem) |f| return f(self.obj.ptr, k, v);
        switch (self) {
            .list => {
                const xs = self.asList();
                if (__zy_slice_key(k)) |s| return __zy_list_setslice_obj(xs, s, v);
                var i = k.asI64();
                const n: i64 = @intCast(xs.len());
                if (i < 0) i += n;
                if (i < 0 or i >= n) return __zy_raise(__ZY_INDEX_ERROR, "list assignment index out of range");
                xs.set(i, v);
            },
            .dict => self.asDict().put(k, v),
            else => return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object does not support item assignment", .{__zy_type_repr_name(__zy_dyn_typename(self))}) catch "TypeError"),
        }
    }

    /// `x in v`.
    fn contains(self: __ZSelf, v: __ZSelf) bool {
        // A typed container held by reference (a dict of int keys passed on
        // as a value of any type): what it holds.
        if (self == .obj) if (self.obj.vt.view != null) return self.unview().contains(v);
        // An object: its `__contains__` (through the operator bridge).
        if (self == .obj) if (self.obj.vt.binop) |f| if (f(self, v, 'c') catch __zy_unhandled()) |r| return r.truthy();
        // Else what going through it gives (its `__iter__`), as Python does.
        if (self == .obj and self.obj.vt.iter != null) {
            for (self.iterSlice()) |x| if (ZyAny.eql(x, v)) return true;
            return false;
        }
        return switch (self) {
            .list, .tuple => blk: {
                const xs = self.seq();
                var i: i64 = 0;
                const n: i64 = @intCast(xs.len());
                while (i < n) : (i += 1) {
                    if (ZyAny.eql(xs.get(i), v)) break :blk true;
                }
                break :blk false;
            },
            .dict => self.asDict().contains(v),
            .set => self.asSet().contains(v),
            .str => |sv| std.mem.indexOf(u8, sv, __zy_str_needle(v)) != null,
            else => @panic("TypeError: argument of this type is not iterable"),
        };
    }

    /// Los métodos de contenedor sobre un valor dinámico. Cuál vale lo
    /// decide el tipo que hay dentro, en ejecución: es el mismo despacho
    /// que hace Python, y por eso están aquí y no repartidos por el
    /// generador.
    /// El método por nombre de un objeto que lo resuelve él mismo (uno de
    /// una extensión de C: `arr.append(x)` sobre un `array.array`).
    fn objCall(self: __ZSelf, name: []const u8, args: anytype) ?__ZSelf {
        return self.objCallTry(name, args) catch __zy_unhandled();
    }
    fn objCallTry(self: __ZSelf, name: []const u8, args: anytype) __zy_RErr!?__ZSelf {
        if (self != .obj) return null;
        const c = self.obj.vt.call orelse return null;
        var xs = ZyList(__ZSelf).init();
        inline for (args) |a| xs.append(a);
        return try c(self.obj.ptr, name, .{ .tuple = __zy_box_handle(xs) }, __ZSelf.fromNone());
    }
    /// The bytearray a dynamic value holds (its methods that change it in
    /// place are these container methods too: `buf.extend(b)`).
    fn bytearrayOf(self: __ZSelf) ?*ZyBytearray {
        if (self != .obj or self.obj.vt != __zy_obj_vt(ZyBytearray)) return null;
        return @ptrCast(@alignCast(self.obj.ptr));
    }
    fn append(self: __ZSelf, v_in: anytype) void {
        const v = __ZSelf.from(v_in);
        if (self.objCall("append", .{v})) |_| return;
        if (self.bytearrayOf()) |ba| return ba.append(v);
        if (self != .list) @panic("AttributeError: this dynamic value has no attribute 'append'");
        self.asList().append(v);
    }
    fn add(self: __ZSelf, v_in: anytype) void {
        self.addTry(v_in) catch __zy_unhandled();
    }
    fn addTry(self: __ZSelf, v_in: anytype) __zy_RErr!void {
        const v = __ZSelf.from(v_in);
        if (try self.objCallTry("add", .{v})) |_| return;
        if (self != .set) return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object has no attribute 'add'", .{__zy_type_repr_name(__zy_dyn_typename(self))}) catch "AttributeError");
        if (self.asSet().frozen) return __zy_raise(__ZY_ATTRIBUTE_ERROR, "'frozenset' object has no attribute 'add'");
        self.asSet().add(v);
    }
    fn insert(self: __ZSelf, i_in: anytype, v_in: anytype) void {
        const i = __ZSelf.from(i_in);
        const v = __ZSelf.from(v_in);
        if (self.objCall("insert", .{ i, v })) |_| return;
        if (self.bytearrayOf()) |ba| return ba.insert(i.asI64(), v);
        if (self != .list) @panic("AttributeError: this dynamic value has no attribute 'insert'");
        self.asList().insert(i.asI64(), v);
    }
    fn pop(self: __ZSelf) __ZSelf {
        if (self.objCall("pop", .{})) |r| return r;
        if (self.bytearrayOf()) |ba| return __ZSelf.from(ba.pop(null));
        return switch (self) {
            .list => self.asList().pop(),
            .set => self.asSet().pop(),
            else => @panic("AttributeError: this dynamic value has no attribute 'pop'"),
        };
    }
    /// `x.pop()` / `x.pop(i)` where what it raises can be caught: an empty
    /// list's IndexError, a missing key's KeyError.
    fn popTry(self: __ZSelf) __zy_RErr!__ZSelf {
        if (self.objCall("pop", .{})) |r| return r;
        if (self.bytearrayOf()) |ba| return __ZSelf.from(try ba.popTry(null));
        return switch (self) {
            .list => self.asList().popTry(),
            .set => self.asSet().popTry(),
            else => __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object has no attribute 'pop'", .{self.pyType()}) catch "AttributeError"),
        };
    }
    fn popAtTry(self: __ZSelf, i: __ZSelf) __zy_RErr!__ZSelf {
        if (self.objCall("pop", .{i})) |r| return r;
        if (self.bytearrayOf()) |ba| return __ZSelf.from(try ba.popTry(i.asI64()));
        if (self == .dict) return self.asDict().popKeyTry(i);
        if (self != .list) return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object has no attribute 'pop'", .{self.pyType()}) catch "AttributeError");
        return self.asList().popAtTry(i.asI64());
    }
    fn popAt(self: __ZSelf, i: __ZSelf) __ZSelf {
        if (self.objCall("pop", .{i})) |r| return r;
        if (self.bytearrayOf()) |ba| return __ZSelf.from(ba.pop(i.asI64()));
        if (self == .dict) return self.asDict().pop(i) orelse @panic("KeyError");
        if (self != .list) @panic("AttributeError: this dynamic value has no attribute 'pop'");
        return self.asList().popAt(i.asI64());
    }
    fn get(self: __ZSelf, k: __ZSelf) ?__ZSelf {
        if (self.objCall("get", .{k})) |r| return if (r == .none) null else r;
        if (self != .dict) @panic("AttributeError: this dynamic value has no attribute 'get'");
        return self.asDict().get(k);
    }
    fn clear(self: __ZSelf) void {
        if (self.objCall("clear", .{})) |_| return;
        if (self.bytearrayOf()) |ba| return ba.clear();
        switch (self) {
            .list => self.asList().clear(),
            .dict => self.asDict().clear(),
            .set => self.asSet().clear(),
            else => @panic("AttributeError: this dynamic value has no attribute 'clear'"),
        }
    }
    /// `d.keys()` / `d.values()` / `d.items()` read as values: of a dict,
    /// its live views (`dict_keys([...])`); of an object, what its method
    /// gives.
    fn keysView(self: __ZSelf) __ZSelf {
        if (self == .dict) return __ZSelf.from(self.asDict().view(.keys));
        return __ZSelf.from(self.keys());
    }
    fn valuesView(self: __ZSelf) __ZSelf {
        if (self == .dict) return __ZSelf.from(self.asDict().view(.values));
        return __ZSelf.from(self.values());
    }
    fn itemsView(self: __ZSelf) __ZSelf {
        if (self == .dict) return __ZSelf.from(self.asDict().view(.items));
        return __ZSelf.from(self.items());
    }
    fn keys(self: __ZSelf) ZyList(__ZSelf) {
        if (self.objCall("keys", .{})) |r| return ZyList(__ZSelf).fromSlice(r.iterSlice());
        if (self != .dict) @panic("AttributeError: this dynamic value has no attribute 'keys'");
        return self.asDict().keysList();
    }
    fn values(self: __ZSelf) ZyList(__ZSelf) {
        if (self.objCall("values", .{})) |r| return ZyList(__ZSelf).fromSlice(r.iterSlice());
        if (self != .dict) @panic("AttributeError: this dynamic value has no attribute 'values'");
        return self.asDict().valuesList();
    }
    fn items(self0: __ZSelf) ZyList(struct { __ZSelf, __ZSelf }) {
        if (self0.objCall("items", .{})) |r| {
            var out = ZyList(struct { __ZSelf, __ZSelf }).init();
            for (r.iterSlice()) |kv| {
                const p = kv.unpack(2, false) catch __zy_unhandled();
                out.append(.{ p[0], p[1] });
            }
            return out;
        }
        const self = self0.builtinValue();
        if (self != .dict) @panic("AttributeError: this dynamic value has no attribute 'items'");
        return self.asDict().itemsList();
    }
    /// `x.remove(v)` where what it raises can be caught: an item it does
    /// not hold (ValueError of a list, KeyError of a set).
    fn removeTry(self: __ZSelf, v_in: anytype) __zy_RErr!void {
        const v = __ZSelf.from(v_in);
        if (self.objCall("remove", .{v})) |_| return;
        if (self.bytearrayOf()) |ba| return ba.removeTry(v);
        return switch (self) {
            .list => self.asList().removeTry(v),
            .set => self.asSet().removeTry(v),
            else => __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object has no attribute 'remove'", .{self.pyType()}) catch "AttributeError"),
        };
    }
    fn remove(self: __ZSelf, v_in: anytype) void {
        const v = __ZSelf.from(v_in);
        if (self.objCall("remove", .{v})) |_| return;
        if (self.bytearrayOf()) |ba| return ba.remove(v);
        switch (self) {
            .list => self.asList().remove(v),
            .set => self.asSet().remove(v),
            else => @panic("AttributeError: this dynamic value has no attribute 'remove'"),
        }
    }
    fn extend(self: __ZSelf, other: __ZSelf) void {
        if (self.objCall("extend", .{other})) |_| return;
        if (self.bytearrayOf()) |ba| return ba.extend(other);
        if (self != .list) @panic("AttributeError: this dynamic value has no attribute 'extend'");
        const xs = self.asList();
        for (other.iterSlice()) |e| xs.append(e);
    }
    fn update(self: __ZSelf, other0: __ZSelf) void {
        const other = other0.builtinValue();
        if (self.objCall("update", .{other})) |_| return;
        switch (self) {
            // The dict's own (a `Counter` counts; pairs too).
            .dict => self.asDict().update(other),
            .set => {
                const st = self.asSet();
                for (other.iterSlice()) |e| st.add(e);
            },
            else => @panic("AttributeError: this dynamic value has no attribute 'update'"),
        }
    }

    /// `a, b = x` / `a, *r = x` on a dynamic value: its items, as many as
    /// the targets take (`n`, or at least `n` with a starred one).
    fn unpack(self: __ZSelf, n: usize, star: bool) __zy_RErr![]const __ZSelf {
        // (What has no items: Python's TypeError, which a handler takes.)
        const iterable = switch (self) {
            .list, .tuple, .set, .dict, .str => true,
            .obj => |o| o.vt.iter != null or o.vt.getitem != null or (comptime @hasDecl(__zy_mod, "__zy_dyn_call_try")) and __zy_getattr_opt(self, "__next__") != null,
            else => false,
        };
        if (!iterable) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "cannot unpack non-iterable {s} object", .{__zy_type_repr_name(__zy_dyn_typename(self))}) catch "cannot unpack non-iterable object");
        const xs = self.iterSlice();
        if (xs.len < n) return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "not enough values to unpack (expected {s}{d}, got {d})", .{ if (star) "at least " else "", n, xs.len }) catch "not enough values to unpack");
        if (!star and xs.len > n) return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "too many values to unpack (expected {d}, got {d})", .{ n, xs.len }) catch "too many values to unpack");
        return xs;
    }

    /// Los elementos, para recorrer con `for`. Un dict da sus claves, como
    /// en Python.
    fn iterSlice(self: __ZSelf) []const __ZSelf {
        if (self == .obj) if (self.obj.vt.iter) |f| return f(self.obj.ptr);
        // (A typed container held by reference: its items.)
        if (self == .obj) if (self.obj.vt.view != null) return self.unview().iterSlice();
        // An object with `__getitem__` and no `__iter__` (ElementTree's
        // `Element`): Python's older protocol, items 0, 1, 2... until
        // IndexError.
        if (self == .obj) if (self.obj.vt.getitem) |gi| {
            var out = ZyList(__ZSelf).init();
            var i: i64 = 0;
            while (true) : (i += 1) {
                const v = gi(self.obj.ptr, .{ .int = ZyInt.fromI64(i) }) catch {
                    if (__zy_exc_isa(__zy_exc.type_id, __ZY_INDEX_ERROR)) break;
                    __zy_unhandled();
                };
                out.append(v);
            }
            return out.slice();
        };
        // An iterator whose `__next__` its class holds as a value
        // (ElementTree's `IterParseIterator.__next__ = gen.__next__`, its
        // `__iter__` the `Iterator` mixin's): called until StopIteration.
        if (self == .obj) if (comptime @hasDecl(__zy_mod, "__zy_dyn_call_try")) if (__zy_getattr_opt(self, "__next__")) |nx| {
            var out = ZyList(__ZSelf).init();
            while (true) {
                const v = __zy_mod.__zy_dyn_call_try(nx, .{}) catch {
                    if (__zy_exc_isa(__zy_exc.type_id, __ZY_STOP_ITERATION)) break;
                    __zy_unhandled();
                };
                out.append(v);
            }
            return out.slice();
        };
        return switch (self) {
            .list => self.asList().slice(),
            .tuple => self.asTuple().slice(),
            .set => self.asSet().slice(),
            .dict => self.asDict().keysList().slice(),
            .str => blk: {
                // Cada carácter (de UTF-8), como un string de uno.
                var out = ZyList(__ZSelf).init();
                var i: usize = 0;
                while (i < self.str.len) {
                    const n = std.unicode.utf8ByteSequenceLength(self.str[i]) catch 1;
                    const end = @min(i + n, self.str.len);
                    out.append(__ZSelf{ .str = self.str[i..end] });
                    i = end;
                }
                break :blk out.slice();
            },
            else => {
                __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object is not iterable", .{__zy_type_repr_name(__zy_dyn_typename(self))}) catch "object is not iterable") catch {};
                __zy_unhandled();
            },
        };
    }
};
/// A dynamic container with the items of a typed one (`list[int]`,
/// `dict[str, int]`, a set): a new container, to read them (what a view,
/// `__zy_view_vt`, gives as its snapshot).
fn __zy_box_copy(v: anytype) ZyAny {
    const T = @TypeOf(v);
    if (comptime __zy_isList(T)) {
        var xs = ZyList(ZyAny).init();
        for (v.items.items) |x| xs.append(ZyAny.from(x));
        // A deque stays one, with its bound.
        xs.is_deque = v.is_deque;
        xs.maxlen1 = v.maxlen1;
        // Una tupla de longitud variable sigue siéndolo.
        if (v.is_tuple) return .{ .tuple = __zy_box_handle(xs) };
        return .{ .list = __zy_box_handle(xs) };
    }
    if (comptime __zy_isDict(T)) {
        const V = @FieldType(T.__ZEntry, "value");
        var d = ZyDict(ZyAny, ZyAny).init();
        var vit = v.iter();
        while (vit.next()) |e| d.put(ZyAny.from(e.key), ZyAny.from(e.value));
        // A Counter, a defaultdict, an OrderedDict stays one.
        const Th = struct {
            fn f(p: ?*const anyopaque) __zy_RErr!ZyAny {
                return ZyAny.from(if (p) |q| try @as(*const fn () __zy_RErr!V, @ptrCast(@alignCast(q)))() else __zy_zero_of(V));
            }
        };
        d.hidx.mode = v.hidx.mode;
        d.hidx.dflt = v.hidx.dflt;
        // (A factory that is a value calls itself already.)
        d.hidx.dflt_box = v.hidx.dflt_box orelse &Th.f;
        return .{ .dict = __zy_box_handle(d) };
    }
    var st = ZySet(ZyAny).init();
    for (v.items.items) |e| st.add(ZyAny.from(e));
    st.frozen = v.frozen;
    return .{ .set = __zy_box_handle(st) };
}
/// Arguments to read: a typed container held by reference among them, its
/// items (`ZyAny.unview`).
fn __zy_unview_all(a: []const ZyAny) []const ZyAny {
    for (a) |v| if (v == .obj and v.obj.vt.view != null) {
        const out = __zy_str_alloc().alloc(ZyAny, a.len) catch @panic("MemoryError");
        for (a, 0..) |w, i| out[i] = w.unview();
        return out;
    };
    return a;
}
/// Arguments to read as values of built-in types (a method of one: what
/// `"abc".startswith(x)` looks at): each one's `ZyAny.builtinValue`.
fn __zy_builtin_values_all(a: []const ZyAny) []const ZyAny {
    for (a) |v| if (v == .obj and (v.obj.vt.view != null or v.obj.vt.value != null)) {
        const out = __zy_str_alloc().alloc(ZyAny, a.len) catch @panic("MemoryError");
        for (a, 0..) |w, i| out[i] = w.builtinValue();
        return out;
    };
    return a;
}
/// A list, dict or set whose items are of a fixed type (not the dynamic
/// containers, `ZyList(ZyAny)`...): what a dynamic value holds by a view.
fn __zy_isTypedContainer(comptime T: type) bool {
    if (comptime @typeInfo(T) != .@"struct" or !@hasField(T, "items") or __zy_isGenerator(T)) return false;
    if (comptime @hasDecl(T, "__ZEntry") and @hasField(T.__ZEntry, "value")) {
        const K = @FieldType(T.__ZEntry, "key");
        const V = @FieldType(T.__ZEntry, "value");
        return T == ZyDict(K, V) and T != ZyDict(ZyAny, ZyAny);
    }
    if (comptime !(@typeInfo(@FieldType(T, "items")) == .pointer)) return false;
    const AL = @typeInfo(@FieldType(T, "items")).pointer.child;
    if (comptime !(@typeInfo(AL) == .@"struct" and @hasField(AL, "items"))) return false;
    const E = @typeInfo(@FieldType(AL, "items")).pointer.child;
    if (comptime T == ZyList(E)) return E != ZyAny;
    if (comptime T == ZySet(E)) return E != ZyAny;
    return false;
}
/// Item `i` of a value unpacked into `n` names (`for a, b in xs`).
fn __zy_unpack_item_try(x: ZyAny, i: usize, n: usize) __zy_RErr!ZyAny {
    const xs = try x.unpack(n, false);
    return xs[i];
}
fn __zy_dyn_unpack(x: anytype, n: usize, star: bool) __zy_RErr![]const ZyAny {
    return ZyAny.from(x).unpack(n, star);
}
/// The starred target of an unpack over a dynamic value: a list.
fn __zy_dyn_list_of(xs: []const ZyAny) ZyAny {
    var out = ZyList(ZyAny).init();
    for (xs) |x| out.append(x);
    return ZyAny.from(out);
}
/// A dynamic value as an optional one: None is null.
fn __zy_dyn_opt(x: ZyAny) ?ZyAny {
    return if (x == .none) null else x;
}

/// A class held as a value: its name (printing as `<class '__main__.C'>`).
/// One object per class, so `is` holds.
const __ZyClassObj = struct {
    pub const __zy_pyname = "type";
    /// Calling the class builds an instance (`__zy_class_call`).
    pub const __zy_dyncall = __zy_class_call;
    __name__: []const u8,
    /// A built-in class (`KeyError`, `object`): no module in its repr.
    builtin: bool = false,
    /// Its module: `builtins`, `collections`, the program's `__main__`.
    __module__: []const u8 = "__main__",
    /// A class of the program: the vtable of its instances, which is the
    /// class (two classes may share a module and a name: one redefined, or
    /// rebound by an import). Null for one known only by name.
    vt: ?*const __ZyObjVT = null,
    /// A class made when the program runs: its `__ZyRtClass`
    /// (rt_rtclass.zig).
    __zy_rt: ?*anyopaque = null,
    fn __zy_repr_m(self: @This()) []const u8 {
        if (self.__zy_rt) |r| return std.fmt.allocPrint(__zy_str_alloc(), "<class '{s}.{s}'>", .{ self.__module__, @as(*__zy_mod.__ZyRtClass, @ptrCast(@alignCast(r))).qualname }) catch "<class>";
        const builtin = self.builtin or std.mem.eql(u8, self.__name__, "object") or std.mem.eql(u8, self.__name__, "int") or std.mem.eql(u8, self.__name__, "str") or std.mem.eql(u8, self.__name__, "Exception");
        if (builtin) return std.fmt.allocPrint(__zy_str_alloc(), "<class '{s}'>", .{self.__name__}) catch "<class>";
        if (!std.mem.eql(u8, self.__module__, "__main__")) return std.fmt.allocPrint(__zy_str_alloc(), "<class '{s}.{s}'>", .{ self.__module__, self.__name__ }) catch "<class>";
        return std.fmt.allocPrint(__zy_str_alloc(), "<class '__main__.{s}'>", .{self.__name__}) catch "<class>";
    }
    fn __zy_str_m(self: @This()) []const u8 {
        return self.__zy_repr_m();
    }
    /// `C.name = v`: in its namespace (`__zy_class_setattr`).
    fn __zy_setprop(self: *@This(), name: []const u8, v: ZyAny) bool {
        return __zy_mod.__zy_class_setattr(self, name, v);
    }
    /// `int.__new__`, `object.__init__`: the type's methods, one object
    /// each (`base.__init__ != object.__init__` compares them).
    /// What the class holds (its class variables and functions, through
    /// `__get__`: `C.m` the function, `C.cm` bound to the class).
    fn __zy_getprop(self: *@This(), name: []const u8) ?ZyAny {
        if (comptime @hasDecl(__zy_mod, "__zy_has_rt_classes") and __zy_mod.__zy_has_rt_classes) {
            if (self.__zy_rt) |r| return __zy_mod.__zy_rt_class_attr(@ptrCast(@alignCast(r)), name) catch __zy_unhandled();
        }
        // `type(x).__mro__` of a class of the program: tuples of type objects.
        if (std.mem.eql(u8, name, "__mro__")) if (self.vt) |vt| if (vt.py_mro.len > 0) return .{ .tuple = __zy_box_handle(__zy_class_tuple(vt.py_mro)) };
        // A built-in type's: `bool` is an `int`, an `OrderedDict` a `dict`,
        // every other one an `object` (functools' singledispatch walks it).
        if (self.vt == null or self.builtin) if (std.mem.eql(u8, name, "__mro__") or std.mem.eql(u8, name, "__bases__") or std.mem.eql(u8, name, "__base__")) {
            var xs = ZyList(ZyAny).init();
            var cur: ?[]const u8 = self.__name__;
            while (cur) |n| {
                xs.append(__zy_type_named(n));
                cur = __zy_builtin_base(n);
            }
            if (std.mem.eql(u8, name, "__mro__")) return .{ .tuple = __zy_box_handle(xs) };
            const items = xs.items.items;
            if (std.mem.eql(u8, name, "__base__")) return if (items.len > 1) items[1] else ZyAny.fromNone();
            var bs = ZyList(ZyAny).init();
            if (items.len > 1) bs.append(items[1]);
            return .{ .tuple = __zy_box_handle(bs) };
        };
        // Enum classes held as values: `__members__` returns `_member_map_`.
        if (std.mem.eql(u8, name, "__members__")) if (self.vt) |vt| if (!self.builtin and vt.isa("Enum")) if (vt.classown) |own| if (own("_member_map_")) |mm| return mm;
        // PEP 649: a class's own `__annotations__` (never inherited from bases).
        if (std.mem.eql(u8, name, "__annotations__")) if (self.vt) |vt| if (!self.builtin) {
            if (__zy_mod.__zy_vt_own(vt, "__annotations__")) |v| return v;
            return ZyAny.from(ZyDict(ZyAny, ZyAny).init());
        };
        // What it holds along its MRO (rt_rtclass.zig `__zy_vt_lookup`).
        if (self.vt) |vt| if (!self.builtin) if (__zy_mod.__zy_vt_lookup(vt, name)) |v|
            return __zy_mod.__zy_rt_get(v, ZyAny.fromNone(), .{ .obj = __ZyObj.of(self) }) catch __zy_unhandled();
        // What `type` gives every class (its classes are all at the top
        // level of their module).
        if (std.mem.eql(u8, name, "__qualname__")) return .{ .str = self.__name__ };
        // A class of the program: its own docstring (None without one), not
        // `object`'s.
        if (std.mem.eql(u8, name, "__doc__")) if (self.vt) |vt| if (!self.builtin) return if (vt.doc) |d| ZyAny.from(d) else ZyAny.fromNone();
        // What its type gives it (`str.join`, `int.__add__`; a class of the
        // program, `object`'s).
        if (!__zy_type_has(if (self.vt != null and !self.builtin) "object" else self.__name__, name)) return null;
        const R = __zy_mod;
        if (comptime !@hasDecl(R, "__ZyBuiltinFn")) return null;
        const S = struct {
            var map: std.StringHashMapUnmanaged(*R.__ZyBuiltinFn) = .empty;
        };
        // A class of the program has these from `object`, the same objects
        // (`C.__new__ is object.__new__`), but for the ones bound to the
        // class (`C.__init_subclass__`).
        const bound = std.mem.eql(u8, name, "__init_subclass__") or std.mem.eql(u8, name, "__subclasshook__");
        const owner = if (self.vt != null and !self.builtin and !bound) "object" else self.__name__;
        const key = std.fmt.allocPrint(__zy_str_alloc(), "{s}.{s}", .{ owner, name }) catch return null;
        const g = S.map.getOrPut(__zy_heap, key) catch return null;
        if (!g.found_existing) {
            const p = __zy_pool_create(R.__ZyBuiltinFn);
            p.* = .{ .name = key };
            g.value_ptr.* = p;
        }
        return .{ .obj = __ZyObj.of(g.value_ptr.*) };
    }
};
/// The base of a built-in type (none for `object`).
fn __zy_builtin_base(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "object")) return null;
    if (std.mem.eql(u8, name, "bool")) return "int";
    if (std.mem.eql(u8, name, "OrderedDict") or std.mem.eql(u8, name, "defaultdict")) return "dict";
    return "object";
}
/// `dir()` of the built-in types, as CPython 3.14 gives it
/// (codegen/builtin_dir.zig, written next to the program).
const __zy_builtin_dir = @import("zy_builtin_dir.zig");
/// Whether a class has `name` from its type: a built-in type, what
/// `dir()` of it lists; any other class, `object`'s. Reading anything else
/// of a class is an AttributeError, as in Python.
fn __zy_type_has(type_name: []const u8, name: []const u8) bool {
    const ns = __zy_builtin_dir.names(type_name) orelse __zy_builtin_dir.names("object").?;
    for (ns) |m| if (std.mem.eql(u8, m, name)) return true;
    return false;
}
/// `isinstance(x, classes)` with the classes as a value (a type, a tuple or a
/// union of them): `x`'s class or one of its bases among them.
fn __zy_isinstance_rt(x: ZyAny, cls: ZyAny) bool {
    if (cls == .tuple or cls == .list) {
        for (cls.iterSlice()) |c| if (__zy_isinstance_rt(x, c)) return true;
        return false;
    }
    if (cls == .obj and cls.obj.vt == __zy_obj_vt(__ZyUnionType)) {
        const u: *__ZyUnionType = @ptrCast(@alignCast(cls.obj.ptr));
        for (u.__args__.items.items) |c| if (__zy_isinstance_rt(x, c)) return true;
        return false;
    }
    if (cls == .none) return x == .none;
    // An exception class held as a value (`__ZyExcClass`): an exception of
    // it or of a subclass.
    if (cls == .obj and cls.obj.vt == __zy_obj_vt(__ZyExcClass)) {
        const want: u32 = @as(*__ZyExcClass, @ptrCast(@alignCast(cls.obj.ptr))).id;
        if (x == .obj and x.obj.vt == __zy_obj_vt(__ZyExcVal)) return __zy_exc_isa(@as(*__ZyExcVal, @ptrCast(@alignCast(x.obj.ptr))).type_id, want);
        if (x == .obj) if (x.obj.vt.mro.len > 0) {
            const nm = __zy_exc_short_name(want);
            // (The table names a class of the program by its linked name,
            // `zy_<module>__<Name>`.)
            for (x.obj.vt.mro) |m| if (std.mem.eql(u8, m, nm) or (m.len > nm.len + 2 and std.mem.endsWith(u8, m, nm) and std.mem.eql(u8, m[m.len - nm.len - 2 .. m.len - nm.len], "__"))) return true;
        };
        return false;
    }
    if (cls != .obj or cls.obj.vt != __zy_obj_vt(__ZyClassObj)) {
        __zy_raise(__ZY_TYPE_ERROR, "isinstance() arg 2 must be a type, a tuple of types, or a union") catch {};
        __zy_unhandled();
    }
    const wc = @as(*__ZyClassObj, @ptrCast(@alignCast(cls.obj.ptr)));
    const want = wc.__name__;
    const eq = std.mem.eql;
    if (eq(u8, want, "object") and wc.__zy_rt == null) return true;
    // An object of a class made at run time: its MRO, by identity.
    if (comptime @hasDecl(__zy_mod, "__zy_rt_isinstance")) if (__zy_mod.__zy_rt_isinstance(x, cls)) |b| return b;
    if (wc.__zy_rt != null) return false;
    // A class: an instance of `type` and of its metaclass.
    if (x == .obj and x.obj.vt == __zy_obj_vt(__ZyClassObj)) return __zy_class_isa(@ptrCast(@alignCast(x.obj.ptr)), want);
    // An object of the program: its class (the type itself), then its bases
    // (its table's MRO, by name).
    if (x == .obj) {
        if (wc.vt) |v| {
            if (x.obj.vt == v) return true;
            // Another class of the same name is not this one.
            for (x.obj.vt.mro[1..]) |m| if (eq(u8, m, want)) return true;
            return false;
        }
        for (x.obj.vt.mro) |m| if (eq(u8, m, want)) return true;
        // (By the name `type(x)` gives: a function's is `function` or
        // `builtin_function_or_method`, `__zy_dyn_typename`.)
        const tn = __zy_type_repr_name(__zy_dyn_typename(x));
        return eq(u8, tn, want);
    }
    const tn = __zy_type_repr_name(__zy_dyn_typename(x));
    if (eq(u8, tn, want)) return true;
    if (eq(u8, want, "floating")) return eq(u8, tn, "float") or eq(u8, tn, "float32") or eq(u8, tn, "float64");
    if (eq(u8, want, "float64") and eq(u8, tn, "float")) return true;
    if (eq(u8, want, "int") and eq(u8, tn, "bool")) return true;
    if (eq(u8, want, "dict")) return eq(u8, tn, "Counter") or eq(u8, tn, "defaultdict") or eq(u8, tn, "OrderedDict");
    return false;
}
/// `callable(x)` for a value of any type: a function, a class, a bound
/// method, a built-in (a table that calls and lists no methods), or an
/// object whose class has `__call__`.
fn __zy_callable_rt(x: ZyAny) bool {
    if (x != .obj) return false;
    const vt = x.obj.vt;
    if (vt.program_class and vt.rt == null) {
        if (__zy_vt_has_ns_override(vt, "__call__")) return __zy_vt_lookup(vt, "__call__") != null;
        for (vt.meths) |m| if (std.mem.eql(u8, m, "__call__")) return true;
        return false;
    }
    if (vt.function or vt.callobj != null) return true;
    for (vt.meths) |m| if (std.mem.eql(u8, m, "__call__")) return true;
    return !vt.program_class and vt.call != null and vt.meths.len == 0;
}
/// `issubclass(a, b)` with either class known only when it runs: `a` a
/// class object, `b` one, or a tuple (or union) of them.
fn __zy_issubclass_rt(a: ZyAny, b: ZyAny) bool {
    if (b == .tuple or b == .list) {
        for (b.iterSlice()) |c| if (__zy_issubclass_rt(a, c)) return true;
        return false;
    }
    if (b == .obj and b.obj.vt == __zy_obj_vt(__ZyUnionType)) {
        const u: *__ZyUnionType = @ptrCast(@alignCast(b.obj.ptr));
        for (u.__args__.items.items) |c| if (__zy_issubclass_rt(a, c)) return true;
        return false;
    }
    const cls_vt = __zy_obj_vt(__ZyClassObj);
    // An exception class (`category` given `UserWarning`): by the hierarchy
    // of exception ids, which the program's exception classes have too.
    const exc_vt = __zy_obj_vt(__ZyExcClass);
    const a_exc = a == .obj and a.obj.vt == exc_vt;
    const b_exc = b == .obj and b.obj.vt == exc_vt;
    if (a_exc or b_exc) {
        if (!a_exc and (a != .obj or a.obj.vt != cls_vt)) {
            __zy_raise(__ZY_TYPE_ERROR, "issubclass() arg 1 must be a class") catch {};
            __zy_unhandled();
        }
        if (!b_exc and (b != .obj or b.obj.vt != cls_vt)) {
            __zy_raise(__ZY_TYPE_ERROR, "issubclass() arg 2 must be a class, a tuple of classes, or a union") catch {};
            __zy_unhandled();
        }
        const aid = __zy_exc_class_id(a);
        const bid = __zy_exc_class_id(b);
        if (aid != 0 and bid != 0) return __zy_exc_isa(aid, bid);
        if (b_exc) return false;
        const bc: *__ZyClassObj = @ptrCast(@alignCast(b.obj.ptr));
        return std.mem.eql(u8, bc.__name__, "object") and bc.__zy_rt == null;
    }
    if (a != .obj or a.obj.vt != cls_vt) {
        __zy_raise(__ZY_TYPE_ERROR, "issubclass() arg 1 must be a class") catch {};
        __zy_unhandled();
    }
    if (b != .obj or b.obj.vt != cls_vt) {
        __zy_raise(__ZY_TYPE_ERROR, "issubclass() arg 2 must be a class, a tuple of classes, or a union") catch {};
        __zy_unhandled();
    }
    const ac: *__ZyClassObj = @ptrCast(@alignCast(a.obj.ptr));
    const bc: *__ZyClassObj = @ptrCast(@alignCast(b.obj.ptr));
    const eq = std.mem.eql;
    if (ac == bc or (eq(u8, bc.__name__, "object") and bc.__zy_rt == null)) return true;
    // A class made at run time: its MRO, by identity.
    if (comptime @hasDecl(__zy_mod, "__zy_rt_issubclass")) if (__zy_mod.__zy_rt_issubclass(a, b)) |r| return r;
    if (bc.__zy_rt != null) return false;
    // A class of the program: its MRO, by name (the first entry is itself).
    if (ac.vt) |v| {
        if (bc.vt) |w| if (v == w) return true;
        for (v.mro[1..]) |m| if (eq(u8, m, bc.__name__)) return true;
        return false;
    }
    if (eq(u8, ac.__name__, bc.__name__) and ac.builtin == bc.builtin) return true;
    return eq(u8, bc.__name__, "int") and eq(u8, ac.__name__, "bool");
}
/// `int | str`: a union of types (`types.UnionType`).
const __ZyUnionType = struct {
    pub const __zy_pyname = "UnionType";
    pub const __zy_typename = "<class 'types.UnionType'>";
    __args__: ZyList(ZyAny),
    fn __zy_repr_m(self: @This()) []const u8 {
        var out: std.ArrayListUnmanaged(u8) = .empty;
        for (self.__args__.items.items, 0..) |a, i| {
            if (i > 0) out.appendSlice(__zy_str_alloc(), " | ") catch {};
            const n: []const u8 = if (a == .none) "None" else if (a == .obj and a.obj.vt == __zy_obj_vt(__ZyClassObj)) blk: {
                const c: *__ZyClassObj = @ptrCast(@alignCast(a.obj.ptr));
                if (std.mem.eql(u8, c.__name__, "NoneType")) break :blk "None";
                break :blk if (c.builtin) c.__name__ else std.fmt.allocPrint(__zy_str_alloc(), "{s}.{s}", .{ c.__module__, c.__name__ }) catch c.__name__;
            } else __zy_repr(a);
            out.appendSlice(__zy_str_alloc(), n) catch {};
        }
        return out.items;
    }
    fn __zy_str_m(self: @This()) []const u8 {
        return self.__zy_repr_m();
    }
};
/// `a | b` with types (or None, or unions) on both sides: their union.
fn __zy_type_union(a: ZyAny, b: ZyAny) ?ZyAny {
    const part = struct {
        fn ok(x: ZyAny) bool {
            return x == .none or (x == .obj and (x.obj.vt == __zy_obj_vt(__ZyClassObj) or x.obj.vt == __zy_obj_vt(__ZyUnionType)));
        }
        fn add(out: *ZyList(ZyAny), x: ZyAny) void {
            if (x == .obj and x.obj.vt == __zy_obj_vt(__ZyUnionType)) {
                const u: *__ZyUnionType = @ptrCast(@alignCast(x.obj.ptr));
                for (u.__args__.items.items) |y| add(out, y);
                return;
            }
            const item = if (x == .none) __zy_type_named("NoneType") else x;
            for (out.items.items) |y| if (ZyAny.eql(item, y)) return;
            out.append(item);
        }
    };
    if (!part.ok(a) or !part.ok(b)) return null;
    var args = ZyList(ZyAny).init();
    args.is_tuple = true;
    part.add(&args, a);
    part.add(&args, b);
    const p = __zy_pool_create(__ZyUnionType);
    p.* = .{ .__args__ = args };
    return .{ .obj = __ZyObj.of(p) };
}
/// An optional just set to null that holds its payload inline (not a
/// pointer, whose null is all zero already): its bytes zeroed, so the
/// conservative collector no longer sees what it held. (Zero bytes are
/// null too.)
fn __zy_clear_optional(p: anytype) void {
    const T = @TypeOf(p.*);
    if (comptime @typeInfo(T) != .optional) return;
    if (comptime @typeInfo(@typeInfo(T).optional.child) == .pointer) return;
    @memset(std.mem.asBytes(p), 0);
}
/// The type object of a class of the program: one per type (not per name).
fn __zy_class_obj(comptime C: type) *__ZyClassObj {
    const vt = __zy_obj_vt(C);
    for (__zy_class_reg.items) |c| if (c.vt == vt) return c;
    // A name looked up before (`type(x)` by its name) that is this class.
    const module: []const u8 = if (comptime @hasDecl(C, "__zy_module")) C.__zy_module else "__main__";
    for (__zy_class_reg.items) |c| if (c.vt == null and !c.builtin and std.mem.eql(u8, c.__name__, C.__zy_pyname) and std.mem.eql(u8, c.__module__, module)) {
        c.vt = vt;
        return c;
    };
    const p = __zy_coll_alloc().create(__ZyClassObj) catch @panic("MemoryError");
    p.* = .{ .__name__ = C.__zy_pyname, .__module__ = module, .vt = vt, .builtin = std.mem.eql(u8, module, "builtins") };
    __zy_class_reg.append(__zy_coll_alloc(), p) catch @panic("MemoryError");
    return p;
}
/// The type object of the class whose instances have this table (made the
/// first time: its name and module are those of its repr).
fn __zy_class_of_vt(vt: *const __ZyObjVT) *__ZyClassObj {
    for (__zy_class_reg.items) |c| if (c.vt == vt) return c;
    const full = vt.typename;
    const inner = full["<class '".len .. full.len - "'>".len];
    const dot = std.mem.lastIndexOfScalar(u8, inner, '.');
    const p = __zy_coll_alloc().create(__ZyClassObj) catch @panic("MemoryError");
    p.* = .{ .__name__ = if (dot) |d| inner[d + 1 ..] else inner, .__module__ = if (dot) |d| inner[0..d] else "__main__", .vt = vt };
    __zy_class_reg.append(__zy_coll_alloc(), p) catch @panic("MemoryError");
    return p;
}
/// `type(x)`: of an object of the program, its class (the type itself, not
/// one of its name); of anything else, the type its name gives.
fn __zy_type_of_any(x: ZyAny) ZyAny {
    if (x == .obj and x.obj.vt.program_class) return .{ .obj = __ZyObj.of(__zy_class_of_vt(x.obj.vt)) };
    return __zy_type_named(__zy_type_repr_name(__zy_dyn_typename(x)));
}
var __zy_class_reg: std.ArrayList(*__ZyClassObj) = .empty;
/// The type object of the class with that name (one per name).
fn __zy_class_named(name: []const u8) *__ZyClassObj {
    // (A class made at run time is not found by its name.)
    for (__zy_class_reg.items) |c| if (c.__zy_rt == null and std.mem.eql(u8, c.__name__, name)) return c;
    const p = __zy_coll_alloc().create(__ZyClassObj) catch @panic("MemoryError");
    p.* = .{ .__name__ = name };
    // A class of a module: that module's.
    if (comptime @hasDecl(@This(), "__zy_class_modules")) for (@This().__zy_class_modules) |cm| if (std.mem.eql(u8, cm[0], name)) {
        p.__module__ = cm[1];
    };
    __zy_class_reg.append(__zy_coll_alloc(), p) catch @panic("MemoryError");
    return p;
}
/// `type(x)` of a runtime object (a task, a socket): the type object as the
/// object names its type (`__zy_rt_typename`: `<class '_asyncio.Task'>` is
/// `Task` of module `_asyncio`; with no module, a builtin).
fn __zy_rt_type(x: anytype) ZyAny {
    const full = __zy_rt_typename_v(x);
    const inner = full["<class '".len .. full.len - "'>".len];
    const dot = std.mem.lastIndexOfScalar(u8, inner, '.');
    const name = if (dot) |d| inner[d + 1 ..] else inner;
    const c = __zy_class_named(name);
    if (dot) |d| {
        c.__module__ = inner[0..d];
    } else {
        c.__module__ = "builtins";
        c.builtin = true;
    }
    return .{ .obj = __ZyObj.of(c) };
}
/// `type(x)`: the type object of the type with that name, the one the name
/// itself gives (`type(5) is int`, `dispatch[type(obj)]`).
fn __zy_type_named(name: []const u8) ZyAny {
    const c = __zy_class_named(name);
    if (!c.builtin and std.mem.eql(u8, c.__module__, "__main__")) {
        const eq = std.mem.eql;
        for ([_][]const u8{ "deque", "Counter", "defaultdict", "OrderedDict" }) |n| if (eq(u8, n, name)) {
            c.__module__ = "collections";
        };
        if (eq(u8, c.__module__, "__main__")) {
            for ([_][]const u8{ "int", "float", "complex", "bool", "str", "bytes", "bytearray", "list", "tuple", "dict", "set", "frozenset", "range", "slice", "NoneType", "object", "type", "function", "method", "builtin_function_or_method", "generator", "coroutine", "async_generator", "memoryview", "list_iterator", "NotImplementedType", "ellipsis", "zip", "map", "filter", "enumerate", "reversed", "cell", "code", "frame" }) |n| if (eq(u8, n, name)) {
                c.builtin = true;
            };
            // A built-in exception: of `builtins`, or of the module its name
            // says (`json.decoder.JSONDecodeError`, `_queue.Empty`), by its
            // whole name or its own.
            var id: u32 = 1;
            while (!c.builtin and id < __ZY_FIRST_USER_EXC) : (id += 1) {
                const full = __zy_exc_name(id);
                if (!eq(u8, full, name) and !eq(u8, __zy_exc_short_name(id), name)) continue;
                // (A module's prints with it: `<class 'json.decoder.JSONDecodeError'>`.)
                if (std.mem.lastIndexOfScalar(u8, full, '.')) |d| {
                    c.__module__ = full[0..d];
                    c.__name__ = full[d + 1 ..];
                    break;
                }
                c.builtin = true;
            }
            if (c.builtin) c.__module__ = "builtins";
        }
    }
    return .{ .obj = __ZyObj.of(c) };
}
/// The type object of a type of a module (`math.float32`, the type of a
/// machine float of 32 bits).
fn __zy_type_named_in(name: []const u8, module: []const u8) ZyAny {
    const c = __zy_class_named(name);
    c.__module__ = module;
    return .{ .obj = __ZyObj.of(c) };
}
/// `C.__mro__` / `C.__bases__`: a tuple of type objects.
fn __zy_class_tuple(names: []const []const u8) ZyList(ZyAny) {
    var xs = ZyList(ZyAny).init();
    xs.is_tuple = true;
    for (names) |n| xs.append(ZyAny{ .obj = __ZyObj.of(__zy_class_named(n)) });
    return xs;
}
/// `C.__mro__` / `C.__bases__` of a class of the program: its classes'
/// objects (each with its table), `object` by its name.
fn __zy_class_objs_tuple(comptime cs: anytype) ZyList(ZyAny) {
    var xs = ZyList(ZyAny).init();
    xs.is_tuple = true;
    inline for (cs) |c| {
        if (comptime @TypeOf(c) == type) {
            xs.append(ZyAny{ .obj = __ZyObj.of(__zy_class_obj(c)) });
        } else {
            const o = __zy_class_named(c);
            o.builtin = true;
            o.__module__ = "builtins";
            xs.append(ZyAny{ .obj = __ZyObj.of(o) });
        }
    }
    return xs;
}
/// `KeyError.__mro__`: the same tuple, of built-in classes.
fn __zy_builtin_class_tuple(names: []const []const u8) ZyList(ZyAny) {
    for (names) |n| {
        const c = __zy_class_named(n);
        c.builtin = true;
        c.__module__ = "builtins";
    }
    return __zy_class_tuple(names);
}
