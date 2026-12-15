//! Los arrays de `math`: sus reglas de tipos.
//!
//! Un ndarray es una instancia de un tipo del runtime cuyo nombre lleva el tipo
//! de sus elementos y su número de dimensiones: `__ZyNd_f64_2` es una matriz de
//! floats. En Zig es `ZyNd(f64, 2)` (runtime_np.zig): un puntero a los datos,
//! la forma y los pasos, con las dimensiones conocidas al compilar, así que cada
//! bucle se especializa. Las reglas de aquí son las habituales de arrays (promoción de
//! tipos, broadcasting, qué devuelve cada operación) y las usan los dos motores
//! de inferencia y el generador: una sola fuente.
//!
//! El programa escribe `import math` y usa `math.array`, `math.zeros`,
//! `math.sin(a)`... Las funciones escalares de `math` siguen siendo las de
//! Python: la llamada va por aquí solo si un argumento es un array o si el
//! nombre no es una función escalar (`useArrayPath`).

const std = @import("std");
const types = @import("../types.zig");
const ast = @import("../ast.zig");
const stdlib = @import("mod.zig");
const Type = types.Type;
const TypeStore = types.TypeStore;

pub const Dtype = enum {
    f64,
    f32,
    f16,
    i64,
    i32,
    i16,
    i8,
    u64,
    u32,
    u16,
    u8,
    bool,

    pub fn zig(d: Dtype) []const u8 {
        return @tagName(d);
    }

    /// Bytes per element.
    pub fn itemsize(d: Dtype) u8 {
        return switch (d) {
            .f64, .i64, .u64 => 8,
            .f32, .i32, .u32 => 4,
            .f16, .i16, .u16 => 2,
            .i8, .u8, .bool => 1,
        };
    }

    /// El nombre que muestra `a.dtype`.
    pub fn pyName(d: Dtype) []const u8 {
        return switch (d) {
            .f64 => "float64",
            .f32 => "float32",
            .i64 => "int64",
            .i32 => "int32",
            .u8 => "uint8",
            .bool => "bool",
            .f16 => "float16",
            .i16 => "int16",
            .u32 => "uint32",
            .u16 => "uint16",
            .u64 => "uint64",
            .i8 => "int8",
        };
    }

    pub fn isFloat(d: Dtype) bool {
        return d == .f64 or d == .f32 or d == .f16;
    }
    pub fn isInt(d: Dtype) bool {
        return d.isSigned() or d.isUnsigned();
    }
    pub fn isSigned(d: Dtype) bool {
        return d == .i64 or d == .i32 or d == .i16 or d == .i8;
    }
    pub fn isUnsigned(d: Dtype) bool {
        return d == .u64 or d == .u32 or d == .u16 or d == .u8;
    }
    /// Su ancho en bits (bool, 8).
    pub fn bits(d: Dtype) u8 {
        return switch (d) {
            .f64, .i64, .u64 => 64,
            .f32, .i32, .u32 => 32,
            .f16, .i16, .u16 => 16,
            .i8, .u8, .bool => 8,
        };
    }
    fn signedOf(b: u8) Dtype {
        return switch (b) {
            8 => .i8,
            16 => .i16,
            32 => .i32,
            else => .i64,
        };
    }
    fn floatOf(b: u8) Dtype {
        return switch (b) {
            16 => .f16,
            32 => .f32,
            else => .f64,
        };
    }

    /// La promoción entre dos arrays, la de Python: bool con cualquiera da
    /// el otro; entre floats o entre enteros del mismo signo, el más ancho;
    /// un entero sin signo con uno con signo, el con signo que los contiene
    /// a los dos; un entero con un float, el float que contiene a los dos
    /// (el del entero: 16 bits para 8, 32 para 16, 64 para más).
    pub fn promote(a: Dtype, b: Dtype) Dtype {
        if (a == b) return a;
        if (a == .bool) return b;
        if (b == .bool) return a;
        if (a.isFloat() and b.isFloat()) return floatOf(@max(a.bits(), b.bits()));
        if (a.isInt() and b.isInt()) {
            if (a.isSigned() == b.isSigned()) return if (a.bits() >= b.bits()) a else b;
            const s = if (a.isSigned()) a else b;
            const u = if (a.isSigned()) b else a;
            return if (s.bits() > u.bits()) s else signedOf(u.bits() * 2);
        }
        const f = if (a.isFloat()) a else b;
        const i = if (a.isFloat()) b else a;
        return floatOf(@max(f.bits(), @min(i.bits() * 2, 64)));
    }

    /// La promoción entre un array y un escalar de Python (que es "débil":
    /// `a_u8 + 1` sigue siendo `u8`, `a_f32 * 2.0` sigue siendo `f32`).
    pub fn promoteWeak(arr: Dtype, scalar: Dtype) Dtype {
        switch (scalar) {
            .bool => return arr,
            .f64, .f32 => return if (arr.isFloat()) arr else .f64,
            else => return if (arr == .bool) .i64 else arr,
        }
    }
};

pub const Nd = struct { dtype: Dtype, ndim: u8, weak: bool = false };

pub const prefix = "__ZyNd_";

/// El nombre de clase de un ndarray.
pub fn className(store: *TypeStore, nd: Nd) ![]const u8 {
    return std.fmt.allocPrint(store.arena, prefix ++ "{s}_{d}", .{ nd.dtype.zig(), nd.ndim });
}

/// ¿Es `t` un ndarray? Su dtype y sus dimensiones.
pub fn ndOf(t: *const Type) ?Nd {
    if (t.kind != .instance or t.is_class_ref) return null;
    return parseName(t.class_name);
}

pub fn parseName(name: []const u8) ?Nd {
    if (!std.mem.startsWith(u8, name, prefix)) return null;
    const rest = name[prefix.len..];
    const us = std.mem.lastIndexOfScalar(u8, rest, '_') orelse return null;
    const d = std.meta.stringToEnum(Dtype, rest[0..us]) orelse return null;
    const n = std.fmt.parseInt(u8, rest[us + 1 ..], 10) catch return null;
    return .{ .dtype = d, .ndim = n };
}

/// El nombre con que se muestra un tipo del runtime de arrays.
pub fn pyName(class_name: []const u8) []const u8 {
    if (std.mem.eql(u8, class_name, rng_class)) return "math.random.Generator";
    if (parseName(class_name) != null) return "array";
    return class_name;
}

/// La expresión Zig del tipo: `ZyNd(f64, 2)`.
pub fn zigTypeName(alloc: std.mem.Allocator, name: []const u8) !?[]const u8 {
    const nd = parseName(name) orelse return null;
    return try std.fmt.allocPrint(alloc, "ZyNd({s}, {d})", .{ nd.dtype.zig(), nd.ndim });
}

/// Un ndarray de estas características; con 0 dimensiones, el escalar de Python.
pub fn ndType(store: *TypeStore, nd: Nd) !*Type {
    if (nd.ndim == 0) return scalarType(store, nd.dtype);
    // More axes than the static ranks have (`w[None, :, :]` in a function
    // that calls itself with it, one more each time): of a rank known when
    // it runs.
    if (nd.ndim > max_static) return store.mkInstance(try className(store, .{ .dtype = nd.dtype, .ndim = DYN, .weak = nd.weak }));
    return store.mkInstance(try className(store, nd));
}

/// The highest rank of an array whose rank is known here (`ZyNd(T, 1..6)`).
pub const max_static: u8 = 6;

/// El tipo de Python de un elemento: `float`, `int` o `bool`.
pub fn scalarType(store: *TypeStore, d: Dtype) !*Type {
    return switch (d) {
        .f64 => store.mkFloat(64),
        // Un elemento `float32` sigue siendo de 32 bits al sacarlo: así se
        // imprime como tal (`0.1`, no `0.10000000149011612`).
        .f32 => store.mkFloat(32),
        .f16 => store.mkFloat(64),
        .i64, .i32, .i16, .i8, .u64, .u32, .u16, .u8 => store.mkInt(64, true),
        .bool => store.mkBool(),
    };
}

/// El dtype de un escalar de Python (o null si no es uno).
pub fn scalarDtype(t: *const Type) ?Dtype {
    return switch (t.kind) {
        .float => if (t.float.bits == 32) .f32 else .f64,
        .int => .i64,
        .bool => .bool,
        // A number that may be None (`[x] if x is not None else []`): the
        // number; a None there is Python's TypeError when it runs.
        .optional => if (t.elem) |e| (if (e.kind == .optional) null else scalarDtype(e)) else null,
        else => null,
    };
}

/// El "número de dimensiones" de un array de rango dinámico: el número de
/// ejes se sabe al ejecutar (`math.zeros(forma)` con `forma` una lista). En el
/// runtime es `ZyNd(T, 8)` con la forma rellena por delante con unos y el
/// rango real en `rank` (arr_runtime.zig). Los estáticos llegan a 6.
pub const DYN: u8 = 8;

/// `n - k` dimensiones (un índice, una reducción por eje); dinámico sigue
/// dinámico.
pub fn dimLess(n: u8, k: u8) u8 {
    return if (n == DYN) DYN else n - k;
}
pub fn dimMore(n: u8, k: u8) u8 {
    return if (n == DYN) DYN else n + k;
}

/// Un operando de una operación con arrays: un ndarray o un escalar.
fn operand(t: *const Type) ?Nd {
    if (ndOf(t)) |nd| return nd;
    if (scalarDtype(t)) |d| return .{ .dtype = d, .ndim = 0, .weak = true };
    return null;
}
/// An operand beside others (`args`): a value of no fixed type next to an
/// array known here is an operand of the tree too, an array or a number
/// when it runs (codegen `emitLeaves`: the array of it); with no array, the
/// call is decided when it runs (null here).
fn operandIn(t: *const Type, args: []const *const Type) ?Nd {
    if (t.kind == .dynamic) {
        for (args) |a| if (ndOf(a) != null) return .{ .dtype = .f64, .ndim = 0, .weak = true };
        return null;
    }
    return operand(t);
}

/// How many of the first positional arguments of a function of the library
/// are arrays it takes as any array-like (a list or tuple of arrays or
/// numbers is the array of them): its reductions and its functions of
/// elements.
pub fn arrayLikeArgs(name: []const u8) usize {
    const n = symName(name) orelse name;
    if (inList(&binary_fns, n)) return 2;
    if (reductionOf(n) != null or inList(&unary_same, n) or inList(&unary_float, n) or inList(&unary_bool, n)) return 1;
    inline for (.{ "nan_to_num", "cumsum", "cumprod", "sort", "argsort", "std", "var", "median", "average", "ravel", "diff", "unique", "nansum", "nanmax", "nanmin", "nanmean", "broadcast_to", "clip", "copy" }) |f| {
        if (std.mem.eql(u8, n, f)) return 1;
    }
    return 0;
}

/// Whether a value of type `t` is an array-like that is no array: a list
/// or tuple of arrays or numbers (nested or not).
pub fn isArrayLikeList(t: *const Type) bool {
    if (t.kind != .list and t.kind != .tuple) return false;
    // (A list of values of no fixed type, or not known even once the types
    // settle: an array of a rank known when it runs, `asarray`.)
    if (t.kind == .list) if (t.elem) |e| if (e.kind == .dynamic or e.kind == .unknown) return true;
    // (Arrays of a rank known when it runs: one axis more, also known then.)
    if (t.kind == .list) if (t.elem) |e| if (ndOf(e)) |x| if (x.ndim == DYN) return true;
    return nestedList(t) != null;
}

/// How many positional arguments a function of the library takes, when that
/// is fixed (`math.outer(*ws)` binds two).
pub fn fixedArity(name: []const u8) ?usize {
    const n = symName(name) orelse name;
    if (ufuncBinOp(n) != null) return 2;
    inline for (.{ "outer", "dot", "matmul", "maximum", "minimum", "fmax", "fmin", "arctan2", "hypot", "power", "logical_and", "logical_or", "logical_xor", "copysign" }) |f| {
        if (std.mem.eql(u8, n, f)) return 2;
    }
    return null;
}

/// The rank `einsum`'s output has: its subscripts after `->`, or (none
/// given) the letters of the inputs that appear once.
pub fn einsumOutRank(spec: []const u8) ?u8 {
    if (std.mem.indexOf(u8, spec, "->")) |i| {
        var n: u8 = 0;
        for (spec[i + 2 ..]) |ch| if (std.ascii.isAlphabetic(ch)) {
            n += 1;
        };
        return n;
    }
    var counts = [_]u8{0} ** 128;
    for (spec) |ch| if (std.ascii.isAlphabetic(ch)) {
        counts[ch] += 1;
    };
    var n: u8 = 0;
    for (counts) |k| if (k == 1) {
        n += 1;
    };
    return n;
}

/// The operator a function of the library is (`math.add` is `+`).
pub fn ufuncBinOp(name: []const u8) ?ast.BinOp {
    const pairs = .{
        .{ "add", ast.BinOp.add },               .{ "subtract", ast.BinOp.sub },
        .{ "multiply", ast.BinOp.mul },          .{ "divide", ast.BinOp.div },
        .{ "true_divide", ast.BinOp.div },       .{ "floor_divide", ast.BinOp.floordiv },
        .{ "mod", ast.BinOp.mod },               .{ "remainder", ast.BinOp.mod },
        .{ "greater", ast.BinOp.gt },            .{ "less", ast.BinOp.lt },
        .{ "equal", ast.BinOp.eq },              .{ "not_equal", ast.BinOp.neq },
        .{ "greater_equal", ast.BinOp.ge },      .{ "less_equal", ast.BinOp.le },
        .{ "bitwise_and", ast.BinOp.bit_and },   .{ "bitwise_or", ast.BinOp.bit_or },
        .{ "bitwise_xor", ast.BinOp.bit_xor },   .{ "left_shift", ast.BinOp.bit_lshift },
        .{ "right_shift", ast.BinOp.bit_rshift },
    };
    const n = symName(name) orelse name;
    inline for (pairs) |p| if (std.mem.eql(u8, n, p[0])) return p[1];
    return null;
}

/// El dtype común de dos operandos (un escalar de Python es "débil").
pub fn combine(l: Nd, r: Nd) Dtype {
    if (l.weak and !r.weak) return Dtype.promoteWeak(r.dtype, l.dtype);
    if (r.weak and !l.weak) return Dtype.promoteWeak(l.dtype, r.dtype);
    return Dtype.promote(l.dtype, r.dtype);
}

/// El tipo de `a op b` con algún ndarray, o null si no hay ninguno.
pub fn binaryType(store: *TypeStore, op: ast.BinOp, lt: *const Type, rt: *const Type) !?*Type {
    if (ndOf(lt) == null and ndOf(rt) == null) return null;
    // (An operand of no fixed type may hold an array too: the operation
    // when it runs, `ndOp`.)
    if (lt.kind == .dynamic or rt.kind == .dynamic) return null;
    const l = operand(lt) orelse return null;
    const r = operand(rt) orelse return null;
    const ndim = @max(l.ndim, r.ndim);
    const d = combine(l, r);
    const res: Dtype = switch (op) {
        .eq, .neq, .lt, .gt, .le, .ge => .bool,
        // La división verdadera da floats (los de 32 bits se quedan en 32).
        .div => if (d.isFloat()) d else .f64,
        // bool con bool se queda en bool (`|` y `&` lógicos; `+` es "o").
        .add, .mul, .bit_and, .bit_or, .bit_xor => d,
        .sub, .floordiv, .mod, .pow => if (d == .bool) .i64 else d,
        // Shifts: of integers (booleans as int64).
        .bit_lshift, .bit_rshift => if (d.isFloat()) return null else if (d == .bool) .i64 else d,
        // `a @ b`: producto de matrices.
        .matmul => return try matmulType(store, l, r),
        else => return null,
    };
    return try ndType(store, .{ .dtype = res, .ndim = ndim });
}

fn matmulType(store: *TypeStore, l: Nd, r: Nd) !?*Type {
    if (l.ndim == 0 or r.ndim == 0) return null;
    const d = combine(l, r);
    const res = if (d == .bool) Dtype.bool else d;
    // 1x1 → escalar; 2x1 / 1x2 → vector; 2x2 → matriz.
    const ndim: u8 = if (l.ndim == DYN or r.ndim == DYN) DYN else if (l.ndim == 1 and r.ndim == 1) 0 else if (l.ndim == 1 or r.ndim == 1) 1 else 2;
    return try ndType(store, .{ .dtype = res, .ndim = ndim });
}

/// `-a`, `+a`, `~a` sobre un ndarray.
pub fn unaryType(store: *TypeStore, op: ast.UnOp, t: *const Type) !?*Type {
    const nd = ndOf(t) orelse return null;
    return switch (op) {
        .neg => try ndType(store, .{ .dtype = if (nd.dtype == .bool) .i64 else nd.dtype, .ndim = nd.ndim }),
        .bit_not => try ndType(store, nd),
        .pos => try ndType(store, .{ .dtype = if (nd.dtype == .bool) .i64 else nd.dtype, .ndim = nd.ndim }),
        .not => null,
    };
}

/// Lo que da recorrer un ndarray con `for`: sus filas (o sus elementos si es
/// un vector).
pub fn iterType(store: *TypeStore, t: *const Type) !?*Type {
    const nd = ndOf(t) orelse return null;
    return try ndType(store, .{ .dtype = nd.dtype, .ndim = dimLess(nd.ndim, 1) });
}

/// `a[i]`, `a[i, j]`, `a[1:3]`, `a[:, 0]`, `a[mascara]`.
pub fn indexType(store: *TypeStore, target: *const Type, index: *const Type) !?*Type {
    const nd = ndOf(target) orelse return null;
    // A part of no fixed type: an integer, a slice, indices or a mask when
    // it runs, so an element or an array: a value of any type (codegen
    // takes it by the array's own `__getitem__`).
    if (indexHasDynamic(index)) return try store.mkDynamic();
    // Una máscara de booleanos da un vector; un array de enteros, sus
    // dimensiones en lugar del primer eje.
    if (ndOf(index)) |ix| {
        // (A mask gives a vector; integers into an array, or with indices,
        // of a rank known when it runs: a rank known when it runs too.)
        if (ix.dtype == .bool) return try ndType(store, .{ .dtype = nd.dtype, .ndim = 1 });
        if (nd.ndim == DYN or ix.ndim == DYN) return try ndType(store, .{ .dtype = nd.dtype, .ndim = DYN });
        return try ndType(store, .{ .dtype = nd.dtype, .ndim = nd.ndim - 1 + ix.ndim });
    }
    // A list of integers (`v[[0, 2]]`): a vector of indices.
    if (index.kind == .list and index.elem != null and index.elem.?.kind == .int) {
        if (nd.ndim == DYN) return try ndType(store, nd);
        return try ndType(store, nd);
    }
    // Rango dinámico: el resultado también (el rango lo sabe el runtime).
    if (nd.ndim == DYN) return try ndType(store, nd);
    var drop: u8 = 0;
    // Advanced indexing (integer arrays among the parts): the slices, the
    // axes not named and the dimensions the arrays broadcast to.
    var adv: u8 = 0;
    var has_arr = false;
    var new_axes: u8 = 0;
    // An integer that may be None: the integer (None, Python's error).
    const isOptInt = struct {
        fn f(t: *const Type) bool {
            return t.kind == .optional and t.elem != null and t.elem.?.kind == .int;
        }
    }.f;
    if (isOptInt(index)) drop = 1;
    if (!isOptInt(index)) switch (index.kind) {
        .int => drop = 1,
        .slice => drop = 0,
        .tuple => {
            for (index.tuple_elems) |e| if (isOptInt(e)) {
                drop += 1;
            } else switch (e.kind) {
                .int => drop += 1,
                .slice => {},
                // `None` (`math.newaxis`): a new axis of length 1.
                .none => new_axes += 1,
                // A list of integers among the parts: a vector of indices.
                .list => {
                    if (e.elem == null or e.elem.?.kind != .int) return null;
                    has_arr = true;
                    drop += 1;
                    adv = @max(adv, 1);
                },
                else => {
                    const ex = ndOf(e) orelse return null;
                    // (An index array of a rank known when it runs: the
                    // result's too, runtime `__arr_dyn_part`.)
                    if (ex.ndim == DYN) return try ndType(store, .{ .dtype = nd.dtype, .ndim = DYN });
                    // A boolean mask among the parts: the positions where
                    // it is true (only a vector here).
                    if (ex.dtype == .bool and ex.ndim != 1) return null;
                    has_arr = true;
                    drop += 1;
                    adv = @max(adv, if (ex.dtype == .bool) 1 else ex.ndim);
                },
            };
            if (index.tuple_elems.len - new_axes > nd.ndim) return null;
        },
        // `a[None]`: a new first axis.
        .none => new_axes = 1,
        else => return null,
    };
    // (A `None` among them: an axis of length 1 more, runtime
    // `__arr_newaxes`.)
    if (has_arr) return try ndType(store, .{ .dtype = nd.dtype, .ndim = nd.ndim - drop + adv + new_axes });
    if (drop > nd.ndim) return null;
    return try ndType(store, .{ .dtype = nd.dtype, .ndim = nd.ndim - drop + new_axes });
}

/// Whether an index (or a part of it) is of no fixed type.
pub fn indexHasDynamic(index: *const Type) bool {
    if (index.kind == .dynamic) return true;
    if (index.kind == .tuple) for (index.tuple_elems) |e| if (e.kind == .dynamic) return true;
    return false;
}

/// Cuántas dimensiones da una forma: un entero es 1, una tupla su largo.
pub fn shapeDims(t: *const Type) ?u8 {
    return switch (t.kind) {
        // (A size only known when running: an integer.)
        .int, .dynamic => 1,
        .tuple => @intCast(t.tuple_elems.len),
        // Una lista de enteros: tantos ejes como elementos, al ejecutar.
        // (Una lista vacía, `[]`, es la forma de un array de rango 0.)
        .list => if (t.elem == null or t.elem.?.kind == .int or t.elem.?.kind == .unknown) DYN else null,
        else => null,
    };
}

/// Profundidad y tipo base de una lista anidada (`[[1.0, 2.0], [3.0, 4.0]]`).
/// `nestedList` for codegen: the dtype and rank of a list of numbers.
pub fn nestedListNd(t: *const Type) ?Nd {
    return nestedList(t);
}

fn nestedList(t: *const Type) ?Nd {
    switch (t.kind) {
        .list => {
            const inner = nestedList(t.elem orelse return null) orelse return null;
            return .{ .dtype = inner.dtype, .ndim = inner.ndim + 1 };
        },
        // Una tupla cuyos elementos son del mismo rango (`[(0, 1), (2, 3)]`)
        // es un eje más, como una lista.
        .tuple => {
            if (t.tuple_elems.len == 0) return null;
            var acc: ?Nd = null;
            for (t.tuple_elems) |e| {
                const inner = nestedList(e) orelse return null;
                if (acc) |a| {
                    if (a.ndim != inner.ndim) return null;
                    acc = .{ .dtype = Dtype.promote(a.dtype, inner.dtype), .ndim = a.ndim };
                } else acc = inner;
            }
            const a = acc.?;
            return .{ .dtype = a.dtype, .ndim = a.ndim + 1 };
        },
        else => {
            // Un array dentro de la lista (`math.array([a, b])`): sus ejes
            // van detrás de los de la lista.
            if (ndOf(t)) |inner| {
                if (inner.ndim == DYN) return null;
                return inner;
            }
            // Un escalar suelto: `math.array(3.0)` es un array de 0
            // dimensiones, que aquí es el escalar.
            const d = scalarDtype(t) orelse return null;
            return .{ .dtype = d, .ndim = 0 };
        },
    }
}

/// El dtype pedido con `dtype=` (un nombre: `float`, `int`, `bool`,
/// `math.float64`...). Null si no se pidió ninguno.
pub fn dtypeOfName(name: []const u8) ?Dtype {
    // (Its name without the module's prefix: `__zy_math_bool_` is `bool_`,
    // `__zy_zython_lowlevel_f32` is `f32`.)
    const ll = "_lowlevel_";
    const n = symName(name) orelse if (std.mem.indexOf(u8, name, ll)) |i| name[i + ll.len ..] else name;
    if (std.mem.eql(u8, n, "float") or is(n, .float64) or is(n, .double)) return .f64;
    if (std.mem.eql(u8, n, "int") or is(n, .int64) or is(n, .intp)) return .i64;
    if (std.mem.eql(u8, n, "bool") or is(n, .bool_)) return .bool;
    if (is(n, .float32) or std.mem.eql(u8, n, "f32") or is(n, .single)) return .f32;
    if (is(n, .int32) or std.mem.eql(u8, n, "i32")) return .i32;
    if (is(n, .uint8) or std.mem.eql(u8, n, "u8")) return .u8;
    if (is(n, .int16) or is(n, .short) or std.mem.eql(u8, n, "i16")) return .i16;
    if (is(n, .uint16) or is(n, .ushort) or std.mem.eql(u8, n, "u16")) return .u16;
    if (is(n, .uint32) or std.mem.eql(u8, n, "u32")) return .u32;
    if (is(n, .uint64) or is(n, .ulonglong) or std.mem.eql(u8, n, "u64")) return .u64;
    if (is(n, .int8) or is(n, .byte) or std.mem.eql(u8, n, "i8")) return .i8;
    if (is(n, .float16) or is(n, .half) or std.mem.eql(u8, n, "f16")) return .f16;
    if (std.mem.eql(u8, n, "f64")) return .f64;
    if (std.mem.eql(u8, n, "i64")) return .i64;
    // The library's type codes (`'<f8'`, `'i4'`, `'u1'`, `'?'`), in the
    // machine's byte order (`<`, `=`, `|` or none).
    const code = if (n.len > 1 and (n[0] == '<' or n[0] == '=' or n[0] == '|')) n[1..] else n;
    const codes = .{
        .{ "f8", Dtype.f64 }, .{ "f4", Dtype.f32 }, .{ "f2", Dtype.f16 },
        .{ "i8", Dtype.i64 }, .{ "i4", Dtype.i32 }, .{ "i2", Dtype.i16 },
        .{ "i1", Dtype.i8 },  .{ "u8", Dtype.u64 }, .{ "u4", Dtype.u32 },
        .{ "u2", Dtype.u16 }, .{ "u1", Dtype.u8 },  .{ "b1", Dtype.bool },
        .{ "?", Dtype.bool }, .{ "d", Dtype.f64 },  .{ "f", Dtype.f32 },
    };
    inline for (codes) |c| if (std.mem.eql(u8, code, c[0])) return c[1];
    return null;
}

/// El símbolo de un miembro del módulo: `math.zeros` es `__zy_math_zeros`.
pub const sym_prefix = "__zy_math_";

/// El nombre dentro de `math` de un símbolo (`zeros`, `random_default_rng`),
/// o null si no es de `math`.
pub fn symName(sym: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, sym, sym_prefix)) return null;
    return sym[sym_prefix.len..];
}

// ── Los miembros ──────────────────────────────────────────────────

/// Los miembros de `math` que da la ruta de arrays (los escalares de Python
/// están en la tabla de stdlib/mod.zig). Es la única lista: el enlazador
/// decide con ella si `math.x` existe (si no, AttributeError al ejecutar), y
/// los tipos y el generador comparan con sus campos (`is(nm, .zeros)`), así
/// que un nombre que se trate en un sitio y no esté aquí no compila.
pub const Fn = enum {
    // Construcción.
    zeros, ones, empty, full, zeros_like, ones_like, empty_like, full_like,
    array, asarray, ascontiguousarray, copy, arange, linspace, eye, identity,
    // Álgebra, acumulados, forma.
    dot, matmul, cumsum, cumprod, sort, argsort, ravel, transpose, reshape,
    concatenate, stack, vstack, hstack, unique, median, diff, trace, flip,
    copyto, searchsorted, einsum, isin, moveaxis, pad, column_stack,
    argwhere, array_equal, outer, percentile, quantile, tile, repeat, meshgrid,
    nonzero, where, clip, allclose, std, @"var", bincount, fill_diagonal,
    load, save, take_along_axis, put_along_axis, nan_to_num, nanmax, nanmin, nansum, nanmean,
    average, tensordot, triu_indices, ix_, broadcast_to,
    // Reducciones.
    sum, prod, min, amin, max, amax, any, all, mean, count_nonzero, argmin, argmax,
    // Elemento a elemento: dan floats.
    sin, cos, tan, arcsin, arccos, arctan, sinh, cosh, tanh, exp, log, log2,
    log10, sqrt, exp2, log1p, expm1, radians, degrees, deg2rad, rad2deg,
    arcsinh, arccosh, arctanh, cbrt,
    // Elemento a elemento: conservan el dtype.
    abs, absolute, negative, square, floor, ceil, round, around, rint, trunc,
    sign, positive, fabs,
    // Elemento a elemento: dan booleanos.
    isnan, isinf, isfinite, logical_not,
    // Elemento a elemento, de dos operandos.
    isclose, maximum, minimum, arctan2, hypot, power, add, subtract, multiply,
    divide, true_divide, floor_divide, mod, remainder, fmax, fmin, logical_and,
    logical_or, logical_xor, greater, less, equal, not_equal, greater_equal,
    less_equal, copysign, bitwise_and, bitwise_or, bitwise_xor, left_shift,
    right_shift, invert, bitwise_not, flatnonzero,
    // Constantes.
    pi, e, inf, nan, euler_gamma,
    // Tipos de elemento (`dtype=math.float64`).
    float64, double, int64, intp, bool_, float32, single, int32, uint8,
    int16, short, uint16, ushort, uint32, float16, half, uint64, ulonglong,
    int8, byte, floating,
};

/// Los de `math.random` (también los métodos del generador).
pub const RandomFn = enum {
    default_rng, seed, rand, randn, random, random_sample, standard_normal,
    uniform, normal, exponential, integers, randint, permutation, shuffle, choice,
};

/// Los de `math.linalg`.
pub const LinalgFn = enum { norm, det, inv, solve };

/// Nombres de métodos de un array que no son miembros del módulo.
pub const Method = enum { astype, flatten };

pub const unary_float = [_]Fn{ .sin, .cos, .tan, .arcsin, .arccos, .arctan, .sinh, .cosh, .tanh, .exp, .log, .log2, .log10, .sqrt, .exp2, .log1p, .expm1, .radians, .degrees, .deg2rad, .rad2deg, .arcsinh, .arccosh, .arctanh, .cbrt };
pub const unary_same = [_]Fn{ .abs, .absolute, .negative, .square, .floor, .ceil, .round, .around, .rint, .trunc, .sign, .positive, .fabs };
pub const unary_bool = [_]Fn{ .isnan, .isinf, .isfinite, .logical_not };
pub const binary_fns = [_]Fn{ .isclose, .maximum, .minimum, .arctan2, .hypot, .power, .add, .subtract, .multiply, .divide, .true_divide, .floor_divide, .mod, .remainder, .fmax, .fmin, .logical_and, .logical_or, .logical_xor, .greater, .less, .equal, .not_equal, .greater_equal, .less_equal, .copysign, .bitwise_and, .bitwise_or, .bitwise_xor, .left_shift, .right_shift };
pub const constants = [_]Fn{ .pi, .e, .inf, .nan, .euler_gamma };

/// ¿Es `name` el miembro `f`?
pub fn is(name: []const u8, comptime f: Fn) bool {
    return std.mem.eql(u8, name, @tagName(f));
}

pub fn isR(name: []const u8, comptime f: RandomFn) bool {
    return std.mem.eql(u8, name, @tagName(f));
}

pub fn isL(name: []const u8, comptime f: LinalgFn) bool {
    return std.mem.eql(u8, name, @tagName(f));
}

pub fn isM(name: []const u8, comptime f: Method) bool {
    return std.mem.eql(u8, name, @tagName(f));
}

/// ¿Está `name` en `list`?
pub fn inList(list: []const Fn, name: []const u8) bool {
    for (list) |f| if (std.mem.eql(u8, name, @tagName(f))) return true;
    return false;
}

/// Los miembros de cada módulo de arrays (`Module.open` en stdlib/mod.zig).
pub fn mathMember(name: []const u8) bool {
    return std.meta.stringToEnum(Fn, name) != null;
}

pub fn randomMember(name: []const u8) bool {
    return std.meta.stringToEnum(RandomFn, name) != null;
}

/// `math.polynomial.legendre`.
pub fn legendreMember(name: []const u8) bool {
    return std.mem.eql(u8, name, "leggauss");
}

pub fn linalgMember(name: []const u8) bool {
    return std.meta.stringToEnum(LinalgFn, name) != null;
}

/// ¿Va esta llamada por la ruta de arrays? Sí si el nombre no es una función
/// escalar de `math` (`math.zeros`, `math.random.default_rng`) o si algún
/// argumento es un array (`math.sin(a)`). `math.sqrt(2.0)` sigue siendo la
/// función escalar de Python.
pub fn useArrayPath(sym: []const u8, args: []const *const Type, arrays: bool) bool {
    const nm = symName(sym) orelse return false;
    if (stdlib.findSymbol(sym) == null) return true;
    for (args) |a| if (ndOf(a) != null) return true;
    // A value of no fixed type: the array's function or the number's,
    // decided when it runs (runtime `__zy_math_dyn`), in a program that
    // has arrays (`arrays`); in one with none, the number's.
    if (arrays and args.len >= 1 and dynDispatched(nm) and anyDynamicNoArray(args)) return true;
    return false;
}

/// Whether a call has an argument of no fixed type and none that is an
/// array known here (`math.maximum(x, v)` with `v` of any type): the
/// function decided when it runs (`__zy_math_dyn`).
pub fn anyDynamicNoArray(args: []const *const Type) bool {
    var dyn = false;
    for (args) |a| {
        if (ndOf(a) != null) return false;
        if (a.kind == .dynamic) dyn = true;
    }
    return dyn;
}

/// The functions of `math` a value of no fixed type takes by what it holds
/// when it runs (runtime `__zy_math_dyn`): an array by its own methods
/// (`ndCall`: reductions, functions of elements), a number by its own.
pub fn dynDispatched(nm: []const u8) bool {
    const names = [_][]const u8{ "sum", "prod", "min", "amin", "max", "amax", "any", "all", "mean", "count_nonzero", "argmin", "argmax", "ravel", "copy", "abs", "absolute", "fabs", "negative", "square", "sqrt", "exp", "log", "log2", "log10", "sin", "cos", "tan", "tanh", "sinh", "cosh", "floor", "ceil", "trunc", "isnan", "isinf", "isfinite", "logical_not", "nanmax", "nanmin", "nansum", "nanmean", "median", "std", "var", "average", "zeros_like", "ones_like", "empty_like", "maximum", "minimum", "fmax", "fmin", "clip", "cumsum", "cumprod", "nan_to_num", "broadcast_to", "nonzero", "where" };
    for (names) |n| if (std.mem.eql(u8, n, nm)) return true;
    return false;
}

/// The library's abstract scalar types (`math.integer`, `math.floating`):
/// the Python types its scalars are here (an item of an int array is an
/// `int`), so `isinstance(v, (int, math.integer))` reads as written.
pub const scalar_type_aliases = [_][2][]const u8{
    .{ "__zy_math_integer", "int" },
    .{ "__zy_math_signedinteger", "int" },
    .{ "__zy_math_unsignedinteger", "int" },
};

/// El generador de `math.random.default_rng()`.
pub const rng_class = "__ZyArrRng";

/// Lo que una llamada trae por nombre y cambia su tipo.
pub const Kw = struct {
    /// `dtype=...`.
    dtype: ?Dtype = null,
    /// `size=...` (las funciones de números aleatorios).
    size: ?*const Type = null,
    /// `axis=...`.
    axis: bool = false,
    /// `keepdims=True`.
    keepdims: bool = false,
    /// `weights=...` (`average`, `bincount`); an Optional one, what it holds.
    weights: ?*const Type = null,
    /// `einsum`'s subscripts (`'iw,iw->i'`), when a literal gives them.
    subscripts: ?[]const u8 = null,
};

/// El dtype que nombra una expresión: `float`, `math.float64`, `"int64"`.
pub fn dtypeOfNode(n: *const ast.Node) ?Dtype {
    return switch (n.kind) {
        .identifier => dtypeOfName(n.data.identifier.name),
        .string_literal => dtypeOfName(n.data.string_literal.value),
        .member => dtypeOfName(n.data.member.name),
        // `math.float32 if f else math.uint16`: either, so the one that holds
        // both (the arrays it makes are of one type here).
        .if_expr => blk: {
            const a = dtypeOfNode(n.data.if_expr.then_val) orelse break :blk null;
            const b = dtypeOfNode(n.data.if_expr.else_val) orelse break :blk null;
            break :blk Dtype.promote(a, b);
        },
        else => null,
    };
}

/// The dtype a `dtype=` argument names: a dtype written there, or a
/// variable of the function given dtypes (`arr_dtype = math.float32 if f
/// else math.uint16`; `ctx.dtypeOfVar`).
fn dtypeArg(n: *const ast.Node, ctx: anytype) ?Dtype {
    if (dtypeOfNode(n)) |d| return d;
    if (comptime @hasDecl(@TypeOf(ctx), "dtypeOfVar")) if (n.kind == .identifier) return ctx.dtypeOfVar(n.data.identifier.name);
    return null;
}

/// Lee los argumentos por nombre de una llamada. `tyOf` da el tipo de un
/// valor (cada motor de inferencia pasa el suyo).
pub fn readKw(kwargs: []const ast.KwArg, ctx: anytype, comptime tyOf: anytype) !Kw {
    var kw = Kw{};
    for (kwargs) |k| {
        if (std.mem.eql(u8, k.name, "dtype")) {
            kw.dtype = dtypeArg(k.value, ctx);
        } else if (std.mem.eql(u8, k.name, "size")) {
            kw.size = try tyOf(ctx, k.value);
        } else if (std.mem.eql(u8, k.name, "axis")) {
            kw.axis = k.value.kind != .none_literal;
        } else if (std.mem.eql(u8, k.name, "keepdims")) {
            kw.keepdims = k.value.kind == .bool_literal and k.value.data.bool_literal.value;
        } else if (std.mem.eql(u8, k.name, "weights")) {
            const wt = try tyOf(ctx, k.value);
            kw.weights = if (wt.kind == .optional and wt.elem != null) wt.elem.? else wt;
        } else {
            // (Any other is typed too, as the call passes it on:
            // `choice(a, p=math.array(ps))`.)
            _ = try tyOf(ctx, k.value);
        }
    }
    return kw;
}

/// Como `readKw`, más el dtype que algunas funciones admiten en su lugar
/// posicional (`math.zeros(3, int)`, `a.astype(float)`).
pub fn readCallKw(c: ast.Call, name: []const u8, ctx: anytype, comptime tyOf: anytype) !Kw {
    var kw = try readKw(c.kwargs, ctx, tyOf);
    if (is(symName(name) orelse name, .einsum) and c.args.len >= 1 and c.args[0].kind == .string_literal) kw.subscripts = c.args[0].data.string_literal.value;
    if (kw.dtype == null) {
        if (dtypePos(name)) |p| {
            if (p < c.args.len) kw.dtype = dtypeArg(c.args[p], ctx);
        }
    }
    return kw;
}

/// En qué posición recibe `dtype` una función (o un método) de arrays.
pub fn dtypePos(name: []const u8) ?usize {
    const base = symName(name) orelse name;
    if (isM(base, .astype) or std.mem.eql(u8, base, "view")) return 0;
    if (is(base, .zeros) or is(base, .ones) or is(base, .empty) or is(base, .array) or
        is(base, .asarray) or is(base, .ascontiguousarray) or is(base, .zeros_like) or is(base, .ones_like) or is(base, .empty_like)) return 1;
    if (is(base, .full)) return 2;
    return null;
}

/// Una llamada de `math.random` (la API antigua, con estado global) o un método
/// del generador: `size` da la forma; sin ella sale un escalar.
fn randomType(store: *TypeStore, name: []const u8, args: []const *const Type, kw: Kw) !?*Type {
    // Las que reciben la forma como argumentos sueltos: `rand(3, 4)`.
    if (isR(name, .rand) or isR(name, .randn)) {
        if (args.len == 0) return try store.mkFloat(64);
        return try ndType(store, .{ .dtype = .f64, .ndim = @intCast(args.len) });
    }
    // Las que reciben la forma en su primera posición.
    if (isR(name, .random) or isR(name, .random_sample) or isR(name, .standard_normal)) {
        const sz = kw.size orelse (if (args.len > 0) args[0] else null);
        if (sz) |s| return try ndType(store, .{ .dtype = .f64, .ndim = shapeDims(s) orelse return null });
        return try store.mkFloat(64);
    }
    // `uniform(low, high, size)`, `normal(loc, scale, size)`.
    if (isR(name, .uniform) or isR(name, .normal) or isR(name, .exponential)) {
        const pos: usize = if (isR(name, .exponential)) 1 else 2;
        const sz = kw.size orelse (if (args.len > pos) args[pos] else null);
        if (sz) |s| return try ndType(store, .{ .dtype = .f64, .ndim = shapeDims(s) orelse return null });
        return try store.mkFloat(64);
    }
    // `integers(low, high, size)`, `randint(low, high, size)`.
    if (isR(name, .integers) or isR(name, .randint)) {
        const sz = kw.size orelse (if (args.len > 2) args[2] else null);
        if (sz) |s| return try ndType(store, .{ .dtype = kw.dtype orelse .i64, .ndim = shapeDims(s) orelse return null });
        return try store.mkInt(64, true);
    }
    if (isR(name, .permutation)) {
        if (args.len < 1) return null;
        if (args[0].kind == .int) return try ndType(store, .{ .dtype = .i64, .ndim = 1 });
        const nd = ndOf(args[0]) orelse return null;
        return try ndType(store, nd);
    }
    if (isR(name, .shuffle) or isR(name, .seed)) return try store.mkVoid();
    if (isR(name, .choice)) {
        if (args.len < 1) return null;
        const sz = kw.size orelse (if (args.len > 1) args[1] else null);
        // (Of an int, an array, or a list of numbers: `choice(avail, ...)`.)
        const d: Dtype = if (args[0].kind == .int) .i64 else if (ndOf(args[0])) |x| x.dtype else if (nestedList(args[0])) |x| x.dtype else return null;
        if (sz) |s| return try ndType(store, .{ .dtype = d, .ndim = shapeDims(s) orelse return null });
        return try scalarType(store, d);
    }
    return null;
}

/// El tipo de una llamada a un símbolo de arrays (`__zy_math_zeros`).
pub fn symCallType(store: *TypeStore, sym: []const u8, args: []const *const Type, kw: Kw) !?*Type {
    const name = symName(sym) orelse return null;
    if (std.mem.startsWith(u8, name, "random_")) {
        const rn = name["random_".len..];
        if (isR(rn, .default_rng)) return try store.mkInstance(rng_class);
        return randomType(store, rn, args, kw);
    }
    // `einsum('iw,iw->i', a, b)`: of the output's subscripts' rank, of
    // the operands' promoted dtype.
    if (is(name, .einsum)) {
        const spec = kw.subscripts orelse return null;
        if (args.len < 2) return null;
        var d: ?Dtype = null;
        for (args[1..]) |a| {
            const x = ndOf(a) orelse return null;
            d = if (d) |p| Dtype.promote(p, x.dtype) else x.dtype;
        }
        const n = einsumOutRank(spec) orelse return null;
        const dd = if (d.? == .bool) Dtype.i64 else d.?;
        if (n == 0) return try scalarType(store, dd);
        return try ndType(store, .{ .dtype = dd, .ndim = n });
    }
    if (std.mem.eql(u8, name, "polynomial_legendre_leggauss")) {
        const elems = try store.arena.alloc(*Type, 2);
        elems[0] = try ndType(store, .{ .dtype = .f64, .ndim = 1 });
        elems[1] = try ndType(store, .{ .dtype = .f64, .ndim = 1 });
        return try store.mkTuple(elems);
    }
    // The ones with `axis=` that are no reduction.
    if (is(name, .average)) {
        if (args.len < 1) return null;
        const a = ndOf(args[0]) orelse return null;
        var d: Dtype = if (a.dtype.isFloat()) a.dtype else .f64;
        if (kw.weights) |w| if (ndOf(w)) |wn| {
            if (wn.dtype != d) d = .f64;
        };
        if (!kw.axis) return try store.mkFloat(64);
        if (a.ndim == 0) return null;
        return try ndType(store, .{ .dtype = d, .ndim = dimLess(a.ndim, 1) });
    }
    if (is(name, .take_along_axis)) {
        if (args.len < 2) return null;
        const a = ndOf(args[0]) orelse return null;
        // (Indices of no fixed type: an array when it runs, of `a`'s rank.)
        if (ndOf(args[1]) == null and args[1].kind != .dynamic) return null;
        return try ndType(store, a);
    }
    if (is(name, .put_along_axis)) {
        if (args.len < 3 or ndOf(args[0]) == null or (ndOf(args[1]) == null and args[1].kind != .dynamic)) return null;
        return try store.mkVoid();
    }
    if (std.mem.startsWith(u8, name, "linalg_")) {
        const ln = name["linalg_".len..];
        if (args.len < 1) return null;
        const a = ndOf(args[0]) orelse return null;
        if (isL(ln, .norm)) {
            if (kw.axis) return try ndType(store, .{ .dtype = .f64, .ndim = dimLess(a.ndim, 1) });
            return try store.mkFloat(64);
        }
        if (isL(ln, .det)) return try store.mkFloat(64);
        if (isL(ln, .inv)) return try ndType(store, .{ .dtype = .f64, .ndim = 2 });
        if (isL(ln, .solve)) {
            if (args.len < 2) return null;
            const b = ndOf(args[1]) orelse return null;
            return try ndType(store, .{ .dtype = .f64, .ndim = b.ndim });
        }
        return null;
    }
    // Las constantes.
    if (args.len == 0 and kw.dtype == null) {
        if (is(name, .pi) or is(name, .e) or is(name, .inf) or is(name, .nan)) return try store.mkFloat(64);
    }
    // A value of no fixed type with an axis or `keepdims`: an array or a
    // number by what it holds when it runs (a dynamic result).
    if (args.len >= 1 and args[0].kind == .dynamic and (kw.axis or kw.keepdims)) return null;
    // Las reducciones con `axis=` (o `keepdims=True`) son las mismas que el
    // método.
    if ((kw.axis or kw.keepdims) and args.len >= 1) {
        if (ndOf(args[0]) != null) return methodType(store, args[0], name, args[1..], kw);
    }
    if (is(name, .bincount) and kw.weights != null) return try ndType(store, .{ .dtype = .f64, .ndim = 1 });
    return callType(store, name, args, kw.dtype);
}

/// The reductions (`math.sum(a, axis=k)`, `a.max(axis=k)`): the one list the
/// types and the generator read (`reductionOf`).
pub const Red = enum { sum, prod, min, max, any, all, mean, count, argmin, argmax, bor, band, bxor };

/// The reduction `<ufunc>.reduce` is (`math.maximum.reduce(xs)` is
/// `max(xs, axis=0)`), by the function's name; the name of the reduction
/// the program calls for it (the bit ones have no other name: `__bor`...).
pub fn ufuncReduce(ufunc: []const u8) ?[]const u8 {
    const pairs = .{
        .{ "maximum", "max" },    .{ "fmax", "max" },          .{ "minimum", "min" },     .{ "fmin", "min" },
        .{ "add", "sum" },        .{ "multiply", "prod" },     .{ "logical_and", "all" }, .{ "logical_or", "any" },
        .{ "bitwise_or", "__bor" }, .{ "bitwise_and", "__band" }, .{ "bitwise_xor", "__bxor" },
    };
    const n = symName(ufunc) orelse return null;
    inline for (pairs) |p| if (std.mem.eql(u8, n, p[0])) return p[1];
    return null;
}

pub fn reductionOf(name: []const u8) ?Red {
    if (std.mem.eql(u8, symName(name) orelse name, "__bor")) return .bor;
    if (std.mem.eql(u8, symName(name) orelse name, "__band")) return .band;
    if (std.mem.eql(u8, symName(name) orelse name, "__bxor")) return .bxor;
    if (is(name, .sum)) return .sum;
    if (is(name, .prod)) return .prod;
    if (is(name, .min) or is(name, .amin)) return .min;
    if (is(name, .max) or is(name, .amax)) return .max;
    if (is(name, .any)) return .any;
    if (is(name, .all)) return .all;
    if (is(name, .mean)) return .mean;
    if (is(name, .count_nonzero)) return .count;
    if (is(name, .argmin)) return .argmin;
    if (is(name, .argmax)) return .argmax;
    return null;
}

/// The dtype of reduction `r` of an array of dtype `d`.
fn reductionDtype(r: Red, d: Dtype) Dtype {
    return switch (r) {
        .mean => if (d == .f32) .f32 else .f64,
        .argmin, .argmax, .count => .i64,
        .all, .any => .bool,
        .sum, .prod => if (!d.isFloat()) .i64 else d,
        .min, .max, .bor, .band, .bxor => d,
    };
}

/// El tipo de una constante del módulo (`math.pi`) usada como valor.
pub fn symValueType(store: *TypeStore, sym: []const u8) !?*Type {
    const name = symName(sym) orelse return null;
    if (inList(&constants, name)) return try store.mkFloat(64);
    // `math.float32` as a value: its name, as `a.dtype` gives it.
    if (dtypeCall(name) != null) return try store.mkString();
    return null;
}

/// El tipo de una función del módulo (`math.zeros((3, 4))`). `args` son los
/// tipos de los argumentos posicionales; `dt` el dtype pedido por nombre.
/// `math.float32(x)`, `math.int64(x)`...: a dtype called as a function.
pub fn dtypeCall(fname: []const u8) ?Dtype {
    const names = [_][]const u8{ "float64", "double", "int64", "intp", "bool_", "float32", "single", "int32", "uint8", "int16", "short", "uint16", "ushort", "uint32", "float16", "half", "uint64", "ulonglong", "int8", "byte" };
    for (names) |nm| if (std.mem.eql(u8, nm, fname)) return dtypeOfName(fname);
    return null;
}

pub fn callType(store: *TypeStore, fname: []const u8, args: []const *const Type, dt: ?Dtype) !?*Type {
    // A dtype called: the number as that type, or the array converted.
    if (dtypeCall(fname)) |d| {
        if (args.len != 1) return null;
        if (ndOf(args[0])) |a| return try ndType(store, .{ .dtype = d, .ndim = a.ndim });
        return switch (args[0].kind) {
            .int, .float, .bool, .dynamic => try scalarType(store, d),
            else => null,
        };
    }
    // Construcción.
    if (is(fname, .zeros) or is(fname, .ones) or is(fname, .empty)) {
        if (args.len < 1) return null;
        const n = shapeDims(args[0]) orelse return null;
        return try ndType(store, .{ .dtype = dt orelse .f64, .ndim = n });
    }
    if (is(fname, .full)) {
        if (args.len < 2) return null;
        const n = shapeDims(args[0]) orelse return null;
        // (A fill of no fixed type: the dtype what it holds gives, when it
        // runs, `__zy_arr_full_any`.)
        if (dt == null and args[1].kind == .dynamic) return try store.mkDynamic();
        const d = dt orelse scalarDtype(args[1]) orelse return null;
        return try ndType(store, .{ .dtype = d, .ndim = n });
    }
    // (`full_like(a, v)`: of `a`'s dtype and shape, as the library makes it.)
    if (is(fname, .zeros_like) or is(fname, .ones_like) or is(fname, .empty_like) or is(fname, .full_like) or is(fname, .copy)) {
        if (args.len < 1) return null;
        // (Of a number: a number of its dtype, or the one asked for.)
        if (scalarDtype(args[0])) |sd| if (ndOf(args[0]) == null) return try scalarType(store, dt orelse sd);
        const nd = ndOf(args[0]) orelse return null;
        return try ndType(store, .{ .dtype = dt orelse nd.dtype, .ndim = nd.ndim });
    }
    if (is(fname, .bincount)) return try ndType(store, .{ .dtype = .i64, .ndim = 1 });
    if (is(fname, .nan_to_num)) {
        if (args.len < 1) return null;
        return try ndType(store, ndOf(args[0]) orelse return null);
    }
    if (is(fname, .nanmax) or is(fname, .nanmin) or is(fname, .nansum)) {
        if (args.len < 1) return null;
        const a = ndOf(args[0]) orelse return null;
        return if (a.dtype.isFloat()) try store.mkFloat(64) else try store.mkInt(64, true);
    }
    if (is(fname, .nanmean)) {
        if (args.len < 1 or ndOf(args[0]) == null) return null;
        return try store.mkFloat(64);
    }
    if (is(fname, .tensordot)) {
        if (args.len < 2) return null;
        const a = ndOf(args[0]) orelse return null;
        const b = ndOf(args[1]) orelse return null;
        const d = Dtype.promote(a.dtype, b.dtype);
        // (An operand of any rank: the result too, its axes known when it runs.)
        if (a.ndim == DYN or b.ndim == DYN) return try ndType(store, .{ .dtype = if (d.isFloat()) d else .f64, .ndim = DYN });
        if (a.ndim + b.ndim < 3) return null;
        return try ndType(store, .{ .dtype = if (d.isFloat()) d else .f64, .ndim = a.ndim + b.ndim - 2 });
    }
    if (is(fname, .triu_indices)) {
        const elems = try store.arena.alloc(*Type, 2);
        elems[0] = try ndType(store, .{ .dtype = .i64, .ndim = 1 });
        elems[1] = try ndType(store, .{ .dtype = .i64, .ndim = 1 });
        return try store.mkTuple(elems);
    }
    if (is(fname, .ix_)) {
        if (args.len != 2) return null;
        const elems = try store.arena.alloc(*Type, 2);
        for (args[0..2], 0..) |x, i| {
            const xn = ndOf(x) orelse return null;
            if (xn.ndim != 1) return null;
            elems[i] = try ndType(store, .{ .dtype = xn.dtype, .ndim = 2 });
        }
        return try store.mkTuple(elems);
    }
    if (is(fname, .broadcast_to)) {
        if (args.len < 2) return null;
        const a = ndOf(args[0]) orelse return null;
        const n = shapeDims(args[1]) orelse return null;
        // (Of an array of rank known when it runs: the shape's, checked
        // when it runs.)
        if (n == DYN or (a.ndim != DYN and n < a.ndim)) return null;
        return try ndType(store, .{ .dtype = a.dtype, .ndim = n });
    }
    if (is(fname, .fill_diagonal)) return try store.mkVoid();
    // `load`: the file decides the dtype and the axes when it runs: float64
    // of any rank (an exact conversion; see __zy_arr_load).
    if (is(fname, .load)) return try ndType(store, .{ .dtype = .f64, .ndim = DYN });
    if (is(fname, .save)) {
        if (args.len < 2 or ndOf(args[1]) == null) return null;
        return try store.mkVoid();
    }
    if (is(fname, .array) or is(fname, .asarray) or is(fname, .ascontiguousarray)) {
        if (args.len < 1) return null;
        // (`ascontiguousarray` of a number: an array of one element; its
        // result has one axis at least, as the library makes it.)
        if (is(fname, .ascontiguousarray) and ndOf(args[0]) == null) if (scalarDtype(args[0])) |sd| return try ndType(store, .{ .dtype = dt orelse sd, .ndim = 1 });
        // A value of any type (lists of numbers from `json.loads`): its rank
        // is known when it runs; float64 unless a dtype is asked for.
        if (args[0].kind == .dynamic) return try ndType(store, .{ .dtype = dt orelse .f64, .ndim = DYN });
        // A list (of lists...) whose items are of any type: an item may be
        // a list too, so the rank is known when it runs; float64 unless a
        // dtype is asked for.
        {
            var cur: *const Type = args[0];
            var depth: u8 = 0;
            while (cur.kind == .list and cur.elem != null) : (depth += 1) cur = cur.elem.?;
            // (Items not known even once the types settle: of no fixed type.)
            if ((cur.kind == .dynamic or cur.kind == .unknown) and depth > 0) return try ndType(store, .{ .dtype = dt orelse .f64, .ndim = DYN });
            // (Arrays of a rank known when it runs, in a list: so is this.)
            if (depth > 0) if (ndOf(cur)) |x| if (x.ndim == DYN) return try ndType(store, .{ .dtype = dt orelse x.dtype, .ndim = DYN });
        }
        if (ndOf(args[0])) |nd| return try ndType(store, .{ .dtype = dt orelse nd.dtype, .ndim = nd.ndim });
        const nd = nestedList(args[0]) orelse return null;
        return try ndType(store, .{ .dtype = dt orelse nd.dtype, .ndim = nd.ndim });
    }
    if (is(fname, .arange)) {
        var d: Dtype = .i64;
        for (args) |a| {
            // (A bound only known when running: an integer.)
            if (a.kind == .dynamic) continue;
            const ad = scalarDtype(a) orelse return null;
            if (ad == .f64) d = .f64;
        }
        return try ndType(store, .{ .dtype = dt orelse d, .ndim = 1 });
    }
    if (is(fname, .linspace)) return try ndType(store, .{ .dtype = .f64, .ndim = 1 });
    if (is(fname, .eye) or is(fname, .identity)) return try ndType(store, .{ .dtype = dt orelse .f64, .ndim = 2 });
    // Element by element, booleans (`isnan(a)`).
    if (inList(&unary_bool, fname)) {
        if (args.len < 1) return null;
        const a = operand(args[0]) orelse return null;
        return try ndType(store, .{ .dtype = .bool, .ndim = a.ndim });
    }
    // Funciones elemento a elemento que dan floats.
    if (inList(&unary_float, fname) or is(fname, .fabs)) {
        if (args.len < 1) return null;
        const a = operand(args[0]) orelse return null;
        return try ndType(store, .{ .dtype = if (a.dtype == .f32) .f32 else .f64, .ndim = a.ndim });
    }
    // `clip(x, lo, hi)`: the three broadcast together (bounds that are
    // arrays give the result their axes).
    if (is(fname, .clip) and args.len == 3) {
        const a = operand(args[0]) orelse return null;
        var cur = a;
        for (args[1..]) |b| if (ndOf(b)) |bn| {
            cur = .{ .dtype = combine(cur, bn), .ndim = if (cur.ndim == DYN or bn.ndim == DYN) DYN else @max(cur.ndim, bn.ndim) };
        };
        return try ndType(store, .{ .dtype = cur.dtype, .ndim = cur.ndim });
    }
    // Las que conservan el dtype.
    if ((inList(&unary_same, fname) and !is(fname, .fabs)) or is(fname, .clip)) {
        if (args.len < 1) return null;
        const a = operand(args[0]) orelse return null;
        return try ndType(store, .{ .dtype = if (a.dtype == .bool and !is(fname, .clip)) .i64 else a.dtype, .ndim = a.ndim });
    }
    // The functions of the operators (`math.add(a, 2)`, `math.left_shift`):
    // as the operator gives; the logical ones, truth values.
    if (ufuncBinOp(fname)) |op| {
        if (args.len < 2) return null;
        return binaryType(store, op, args[0], args[1]);
    }
    if (is(fname, .logical_and) or is(fname, .logical_or) or is(fname, .logical_xor)) {
        if (args.len < 2) return null;
        const a = operandIn(args[0], args) orelse return null;
        const b = operandIn(args[1], args) orelse return null;
        return try ndType(store, .{ .dtype = .bool, .ndim = @max(a.ndim, b.ndim) });
    }
    // `~a` as a function: of its dtype (booleans stay booleans).
    if (is(fname, .invert) or is(fname, .bitwise_not)) {
        if (args.len < 1) return null;
        const a = ndOf(args[0]) orelse return null;
        if (a.dtype.isFloat()) return null;
        return try ndType(store, a);
    }
    // (Of an array, or of a list or tuple of numbers, as the library takes
    // any array-like.)
    // `copyto(dst, src)`: `src` into `dst`, nothing returned.
    if (is(fname, .copyto)) {
        if (args.len < 2 or (ndOf(args[0]) == null and args[0].kind != .dynamic)) return null;
        return try store.mkVoid();
    }
    // `searchsorted(a, v)`: where each value goes (of `v`'s shape).
    if (is(fname, .searchsorted)) {
        if (args.len < 2) return null;
        if (ndOf(args[1])) |v| return try ndType(store, .{ .dtype = .i64, .ndim = v.ndim });
        if (args[1].kind == .list or args[1].kind == .tuple) {
            const v = nestedList(args[1]) orelse return null;
            return try ndType(store, .{ .dtype = .i64, .ndim = v.ndim });
        }
        return try store.mkInt(64, true);
    }
    // `isin(element, test_elements)`: of `element`'s shape, truth values.
    if (is(fname, .isin)) {
        if (args.len < 2) return null;
        if (ndOf(args[0])) |e| return try ndType(store, .{ .dtype = .bool, .ndim = e.ndim });
        return try store.mkBool();
    }
    if (is(fname, .moveaxis) or is(fname, .pad)) {
        if (args.len < 2) return null;
        return try ndType(store, ndOf(args[0]) orelse return null);
    }
    // `column_stack(xs)`: vectors as the columns of a matrix.
    if (is(fname, .column_stack)) {
        if (args.len < 1 or (args[0].kind != .list and args[0].kind != .tuple)) return null;
        const e = if (args[0].kind == .list) args[0].elem orelse return null else (if (args[0].tuple_elems.len > 0) args[0].tuple_elems[0] else return null);
        const x = ndOf(e) orelse return null;
        return try ndType(store, .{ .dtype = x.dtype, .ndim = 2 });
    }
    if (is(fname, .flatnonzero)) {
        if (args.len < 1) return null;
        // (A number: the array of it, of one item.)
        if (ndOf(args[0]) == null and scalarDtype(args[0]) == null and args[0].kind != .tuple and args[0].kind != .list and args[0].kind != .dynamic) return null;
        return try ndType(store, .{ .dtype = .i64, .ndim = 1 });
    }
    if (is(fname, .maximum) or is(fname, .minimum) or is(fname, .arctan2) or is(fname, .hypot) or is(fname, .power)) {
        if (args.len < 2) return null;
        const a = operandIn(args[0], args) orelse return null;
        const b = operandIn(args[1], args) orelse return null;
        const d = if (is(fname, .arctan2) or is(fname, .hypot)) Dtype.f64 else combine(a, b);
        return try ndType(store, .{ .dtype = d, .ndim = @max(a.ndim, b.ndim) });
    }
    if (is(fname, .where) and args.len >= 3) {
        const c = operandIn(args[0], args) orelse return null;
        const a = operandIn(args[1], args) orelse return null;
        const b = operandIn(args[2], args) orelse return null;
        return try ndType(store, .{ .dtype = combine(a, b), .ndim = @max(c.ndim, @max(a.ndim, b.ndim)) });
    }
    if (is(fname, .dot) or is(fname, .matmul)) {
        if (args.len < 2) return null;
        const a = operandIn(args[0], args) orelse return null;
        const b = operandIn(args[1], args) orelse return null;
        return try matmulType(store, a, b);
    }
    // Reducciones de todo el array.
    if (is(fname, .sum) or is(fname, .prod) or is(fname, .min) or is(fname, .max) or
        is(fname, .amin) or is(fname, .amax))
    {
        if (args.len < 1) return null;
        const a = operand(args[0]) orelse return null;
        const d: Dtype = if (!a.dtype.isFloat() and (is(fname, .sum) or is(fname, .prod))) .i64 else a.dtype;
        return try scalarType(store, d);
    }
    if (is(fname, .mean) or is(fname, .std) or is(fname, .@"var")) {
        // float32 da float32; lo demás, float64.
        if (args.len >= 1) if (ndOf(args[0])) |a| if (a.dtype == .f32) return try store.mkFloat(32);
        return try store.mkFloat(64);
    }
    if (is(fname, .median)) return try store.mkFloat(64);
    if (is(fname, .argmax) or is(fname, .argmin) or is(fname, .count_nonzero)) return try store.mkInt(64, true);
    if (is(fname, .all) or is(fname, .any)) return try store.mkBool();
    if (is(fname, .cumsum) or is(fname, .sort) or is(fname, .ravel) or isM(fname, .flatten)) {
        if (args.len < 1) return null;
        const a = ndOf(args[0]) orelse return null;
        const d: Dtype = if (!a.dtype.isFloat() and is(fname, .cumsum)) .i64 else a.dtype;
        const n: u8 = if (is(fname, .sort)) a.ndim else 1;
        return try ndType(store, .{ .dtype = d, .ndim = n });
    }
    if (is(fname, .allclose) or is(fname, .array_equal)) return try store.mkBool();
    if (is(fname, .isclose)) {
        if (args.len < 2) return null;
        const a = operandIn(args[0], args) orelse return null;
        const b = operandIn(args[1], args) orelse return null;
        return try ndType(store, .{ .dtype = .bool, .ndim = @max(a.ndim, b.ndim) });
    }
    if (is(fname, .outer)) {
        if (args.len < 2) return null;
        const a = ndOf(args[0]) orelse return null;
        const b = ndOf(args[1]) orelse return null;
        return try ndType(store, .{ .dtype = Dtype.promote(a.dtype, b.dtype), .ndim = 2 });
    }
    if (is(fname, .unique) or is(fname, .tile) or is(fname, .repeat)) {
        if (args.len < 1) return null;
        const a = ndOf(args[0]) orelse return null;
        return try ndType(store, .{ .dtype = a.dtype, .ndim = 1 });
    }
    if (is(fname, .median) or is(fname, .percentile) or is(fname, .quantile)) return try store.mkFloat(64);
    if (is(fname, .diff) or is(fname, .flip)) {
        if (args.len < 1) return null;
        const a = ndOf(args[0]) orelse return null;
        return try ndType(store, .{ .dtype = if (is(fname, .diff) and a.dtype == .bool) .bool else a.dtype, .ndim = a.ndim });
    }
    if (is(fname, .trace)) {
        if (args.len < 1) return null;
        const a = ndOf(args[0]) orelse return null;
        return try scalarType(store, if (a.dtype == .bool) .i64 else a.dtype);
    }
    if (is(fname, .meshgrid)) {
        if (args.len < 2) return null;
        const a = ndOf(args[0]) orelse return null;
        const b = ndOf(args[1]) orelse return null;
        const elems = try store.arena.alloc(*Type, 2);
        elems[0] = try ndType(store, .{ .dtype = a.dtype, .ndim = 2 });
        elems[1] = try ndType(store, .{ .dtype = b.dtype, .ndim = 2 });
        return try store.mkTuple(elems);
    }
    if (is(fname, .nonzero) or (is(fname, .where) and args.len == 1) or is(fname, .argwhere)) {
        if (args.len < 1) return null;
        const a = ndOf(args[0]) orelse return null;
        if (is(fname, .argwhere)) return try ndType(store, .{ .dtype = .i64, .ndim = 2 });
        const elems = try store.arena.alloc(*Type, a.ndim);
        for (elems) |*e| e.* = try ndType(store, .{ .dtype = .i64, .ndim = 1 });
        return try store.mkTuple(elems);
    }
    if (is(fname, .argsort)) {
        if (args.len < 1) return null;
        const a = ndOf(args[0]) orelse return null;
        return try ndType(store, .{ .dtype = .i64, .ndim = a.ndim });
    }
    if (is(fname, .concatenate) or is(fname, .hstack)) {
        if (args.len < 1 or args[0].kind != .list and args[0].kind != .tuple) return null;
        if (args[0].kind == .tuple) {
            // `(lista, array, ...)`: each one as an array (a list of numbers
            // is a vector), all of the promoted type.
            var res: ?Nd = null;
            var weak = false;
            for (args[0].tuple_elems) |e| {
                // A list of values of any type beside arrays (`[H]`): a
                // vector of their dtype, its values converted when it runs.
                if (e.kind == .list and e.elem != null and e.elem.?.kind == .dynamic) {
                    weak = true;
                    continue;
                }
                // A part of no fixed type (an array when it runs): of the
                // others' type, converted when it runs (codegen
                // `__zy_arr_array`).
                if (e.kind == .dynamic) continue;
                const x = ndOf(e) orelse nestedList(e) orelse return null;
                if (x.ndim == 0) return null;
                res = if (res) |r| Nd{ .dtype = Dtype.promote(r.dtype, x.dtype), .ndim = r.ndim } else x;
            }
            // (Parts all of no fixed type: the array they make when it runs,
            // of the dtype they give, `__zy_arr_concat_any`.)
            const r = res orelse return try store.mkDynamic();
            if (weak and r.ndim != 1) return null;
            return try ndType(store, r);
        }
        const e = args[0].elem orelse return null;
        const a = ndOf(e) orelse return null;
        return try ndType(store, a);
    }
    if (is(fname, .stack) or is(fname, .vstack)) {
        if (args.len < 1 or args[0].kind != .list and args[0].kind != .tuple) return null;
        const e = if (args[0].kind == .list) args[0].elem orelse return null else (if (args[0].tuple_elems.len > 0) args[0].tuple_elems[0] else return null);
        // Items of any type (arrays held as dynamic values): `stack` along
        // the first axis, an array of their rank and one more, known when it
        // runs.
        // (Items not known even once the types settle: of no fixed type.)
        if ((e.kind == .dynamic or e.kind == .unknown) and is(fname, .stack)) return try ndType(store, .{ .dtype = .f64, .ndim = DYN });
        const a = ndOf(e) orelse return null;
        return try ndType(store, .{ .dtype = a.dtype, .ndim = if (is(fname, .vstack) and a.ndim == 2) 2 else dimMore(a.ndim, 1) });
    }
    if (is(fname, .transpose)) {
        if (args.len < 1) return null;
        const a = ndOf(args[0]) orelse return null;
        return try ndType(store, a);
    }
    return null;
}

/// El tipo de `a.metodo(...)`.
pub fn methodType(store: *TypeStore, recv: *const Type, name: []const u8, args: []const *const Type, kw: Kw) !?*Type {
    if (recv.kind == .instance and std.mem.eql(u8, recv.class_name, rng_class)) return randomType(store, name, args, kw);
    const nd = ndOf(recv) orelse return null;
    const eq = std.mem.eql;
    if (eq(u8, name, "astype")) {
        const d = kw.dtype orelse return null;
        return try ndType(store, .{ .dtype = d, .ndim = nd.ndim });
    }
    // `a.view(dtype)`: the same bytes as another dtype of the same size.
    if (eq(u8, name, "view")) {
        const d = kw.dtype orelse return null;
        if (d.itemsize() != nd.dtype.itemsize()) return null;
        return try ndType(store, .{ .dtype = d, .ndim = nd.ndim });
    }
    // `keepdims=True` sin eje: el valor, con cada eje de largo 1.
    if (kw.keepdims and !kw.axis) if (reductionOf(name)) |r| {
        return try ndType(store, .{ .dtype = reductionDtype(r, nd.dtype), .ndim = nd.ndim });
    };
    // Las reducciones con `axis=` quitan una dimensión.
    if (kw.axis) if (reductionOf(name)) |r| {
        return try ndType(store, .{ .dtype = reductionDtype(r, nd.dtype), .ndim = if (kw.keepdims) nd.ndim else dimLess(nd.ndim, 1) });
    };
    if (kw.axis) {
        const reds = [_][]const u8{ "sum", "prod", "min", "max", "mean", "std", "var", "argmax", "argmin", "cumsum", "cumprod", "all", "any" };
        for (reds) |r| if (eq(u8, name, r)) {
            if (eq(u8, name, "cumsum") or eq(u8, name, "cumprod")) return try ndType(store, .{ .dtype = if (!nd.dtype.isFloat()) .i64 else nd.dtype, .ndim = nd.ndim });
            const d: Dtype = if (eq(u8, name, "mean") or eq(u8, name, "std") or eq(u8, name, "var"))
                (if (nd.dtype == .f32) Dtype.f32 else .f64)
            else if (eq(u8, name, "argmax") or eq(u8, name, "argmin"))
                .i64
            else if (eq(u8, name, "all") or eq(u8, name, "any"))
                .bool
            else if (!nd.dtype.isFloat() and (eq(u8, name, "sum") or eq(u8, name, "prod")))
                .i64
            else
                nd.dtype;
            return try ndType(store, .{ .dtype = d, .ndim = if (kw.keepdims) nd.ndim else dimLess(nd.ndim, 1) });
        };
    }
    if (eq(u8, name, "reshape")) {
        const n: u8 = if (args.len == 1) shapeDims(args[0]) orelse return null else @intCast(args.len);
        return try ndType(store, .{ .dtype = nd.dtype, .ndim = n });
    }
    if (eq(u8, name, "copy") or eq(u8, name, "transpose")) return try ndType(store, nd);
    if (eq(u8, name, "flatten") or eq(u8, name, "ravel")) return try ndType(store, .{ .dtype = nd.dtype, .ndim = 1 });
    // `a.tobytes()`: its elements' bytes, in C order.
    if (eq(u8, name, "tobytes")) return try store.mkBytes();
    if (eq(u8, name, "tolist")) {
        // Rango dinámico: la profundidad se sabe al ejecutar.
        if (nd.ndim == DYN) return try store.mkDynamic();
        var t = try scalarType(store, nd.dtype);
        var i: u8 = 0;
        while (i < nd.ndim) : (i += 1) t = try store.mkList(t);
        return t;
    }
    if (eq(u8, name, "item")) return try scalarType(store, nd.dtype);
    if (eq(u8, name, "fill") or eq(u8, name, "sort")) return try store.mkVoid();
    if (eq(u8, name, "dot")) {
        if (args.len < 1) return null;
        const b = operand(args[0]) orelse return null;
        return try matmulType(store, nd, b);
    }
    if (eq(u8, name, "clip")) return try ndType(store, nd);
    var one = [_]*const Type{recv};
    return callType(store, name, &one, null);
}

/// El tipo de `a.atributo`.
pub fn attrType(store: *TypeStore, recv: *const Type, name: []const u8) !?*Type {
    const nd = ndOf(recv) orelse return null;
    const eq = std.mem.eql;
    if (eq(u8, name, "T")) return try ndType(store, nd);
    if (eq(u8, name, "size") or eq(u8, name, "ndim") or eq(u8, name, "itemsize") or eq(u8, name, "nbytes")) return try store.mkInt(64, true);
    if (eq(u8, name, "shape")) {
        // Rango dinámico: una tupla de largo variable (un valor dinámico).
        if (nd.ndim == DYN) return try store.mkDynamic();
        const elems = try store.arena.alloc(*Type, nd.ndim);
        for (elems) |*e| e.* = try store.mkInt(64, true);
        return try store.mkTuple(elems);
    }
    if (eq(u8, name, "dtype")) return try store.mkString();
    // `a.ctypes.data`: where its elements are (`__ZyNdCtypes`).
    if (eq(u8, name, "ctypes")) return try store.mkInstance("__ZyNdCtypes");
    return null;
}
