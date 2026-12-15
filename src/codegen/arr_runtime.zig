// ---- Arrays de math (arr_runtime.zig) ----
//
// Este archivo no se compila con el compilador: se pega tal cual en el
// programa generado cuando el programa usa arrays de `math` (ver codegen/arrays.zig).
// Usa lo que define el preludio (`ZyInt`, `ZyList`, `__zy_gc_atomic`, ...).
//
// Un ndarray es una vista: un puntero a los datos, la forma y los pasos (en
// elementos). El tipo de sus elementos y su número de dimensiones se conocen
// al compilar, así que cada bucle se especializa para ellos.
//
// Las expresiones elemento a elemento no se evalúan operación a operación: el
// generador junta todo el árbol (`(x-1)**2 + (y-1)**2 < 1`) en una sola
// función de elementos y la pasa a `__zy_arr_map` (que llena un array nuevo) o
// a `__zy_arr_reduce` (que ni siquiera lo crea). Sin arrays intermedios, el
// bucle es el que se escribiría a mano en Zig.

fn ZyNd(comptime T: type, comptime N: usize) type {
    return struct {
        const Self = @This();
        pub const Elem = T;
        pub const ndim = N;
        pub const __zy_nd = true;
        /// Its class, as `type(a)` shows it (the name `math.ndarray` the
        /// annotations use), never the Zig type's.
        pub const __zy_typename = "<class 'math.ndarray'>";
        data: [*]T,
        shape: [N]usize,
        strides: [N]isize,
        /// El rango real de un array de rango dinámico (`N == __arr_DYN`: la
        /// forma va rellena por delante con unos). En los demás, `N`.
        rank: u8 = N,

        fn size(s: Self) usize {
            var n: usize = 1;
            inline for (0..N) |d| n *= s.shape[d];
            return n;
        }
        fn contig(s: Self) bool {
            var st: isize = 1;
            var d: usize = N;
            while (d > 0) {
                d -= 1;
                if (s.shape[d] != 1 and s.strides[d] != st) return false;
                st *= @intCast(s.shape[d]);
            }
            return true;
        }
        /// `float(a)`: the element of an array of size 1.
        fn onlyF64(s: Self) f64 {
            return __arr_only_f64(s);
        }
        /// `int(a)`: the element of an array of size 1, as it is; of
        /// another size, the library's TypeError.
        fn onlyElem(s: Self) __zy_RErr!T {
            if (__arr_size_of(s) != 1) return __zy_raise(__ZY_TYPE_ERROR, "only length-1 arrays can be converted to Python scalars");
            return s.data[0];
        }
        fn alloc(shape: [N]usize) Self {
            var n: usize = 1;
            for (shape) |d| n *= d;
            return .{ .data = __arr_alloc(T, n), .shape = shape, .strides = __arr_cstrides(N, shape) };
        }
        fn flat(s: Self) []T {
            return s.data[0..s.size()];
        }
        inline fn at(s: Self, idx: [N]usize) *T {
            var off: isize = 0;
            inline for (0..N) |d| off += @as(isize, @intCast(idx[d])) * s.strides[d];
            return __arr_px(s.data, off);
        }
        /// Una copia contigua (o el mismo array si ya lo es).
        fn contiguous(s: Self) Self {
            if (s.contig()) return s;
            return __arr_copy(s);
        }
        fn __zy_str_m(s: Self) []const u8 {
            if (comptime N == __arr_DYN) return __arr_dyn_format(s, false);
            return __arr_format(s, false);
        }
        fn __zy_repr_m(s: Self) []const u8 {
            if (comptime N == __arr_DYN) return __arr_dyn_format(s, true);
            return __arr_format(s, true);
        }
        fn __zy_abs_m(s: Self) Self {
            return __zy_arr_map(T, N, .{s}, __ArrAbsK);
        }
    };
}

// Los nombres de tipo que usa el generador (`__ZyNd_f64_2`).
const __ZyNd_f64_1 = ZyNd(f64, 1);
const __ZyNd_f64_2 = ZyNd(f64, 2);
const __ZyNd_f64_3 = ZyNd(f64, 3);
const __ZyNd_f64_4 = ZyNd(f64, 4);
const __ZyNd_f64_5 = ZyNd(f64, 5);
const __ZyNd_f64_6 = ZyNd(f64, 6);
const __ZyNd_i64_1 = ZyNd(i64, 1);
const __ZyNd_i64_2 = ZyNd(i64, 2);
const __ZyNd_i64_3 = ZyNd(i64, 3);
const __ZyNd_i64_4 = ZyNd(i64, 4);
const __ZyNd_i64_5 = ZyNd(i64, 5);
const __ZyNd_i64_6 = ZyNd(i64, 6);
const __ZyNd_bool_1 = ZyNd(bool, 1);
const __ZyNd_bool_2 = ZyNd(bool, 2);
const __ZyNd_bool_3 = ZyNd(bool, 3);
const __ZyNd_bool_4 = ZyNd(bool, 4);
const __ZyNd_bool_5 = ZyNd(bool, 5);
const __ZyNd_bool_6 = ZyNd(bool, 6);
const __ZyNd_f32_1 = ZyNd(f32, 1);
const __ZyNd_f32_2 = ZyNd(f32, 2);
const __ZyNd_f32_3 = ZyNd(f32, 3);
const __ZyNd_f32_4 = ZyNd(f32, 4);
const __ZyNd_f32_5 = ZyNd(f32, 5);
const __ZyNd_f32_6 = ZyNd(f32, 6);
const __ZyNd_i32_1 = ZyNd(i32, 1);
const __ZyNd_i32_2 = ZyNd(i32, 2);
const __ZyNd_i32_3 = ZyNd(i32, 3);
const __ZyNd_i32_4 = ZyNd(i32, 4);
const __ZyNd_i32_5 = ZyNd(i32, 5);
const __ZyNd_i32_6 = ZyNd(i32, 6);
const __ZyNd_u8_1 = ZyNd(u8, 1);
const __ZyNd_u8_2 = ZyNd(u8, 2);
const __ZyNd_u8_3 = ZyNd(u8, 3);
const __ZyNd_u8_4 = ZyNd(u8, 4);
const __ZyNd_u8_5 = ZyNd(u8, 5);
const __ZyNd_u8_6 = ZyNd(u8, 6);

const __ZyNd_f64_8 = ZyNd(f64, 8);
const __ZyNd_i64_8 = ZyNd(i64, 8);
const __ZyNd_bool_8 = ZyNd(bool, 8);
const __ZyNd_f32_8 = ZyNd(f32, 8);
const __ZyNd_i32_8 = ZyNd(i32, 8);
const __ZyNd_u8_8 = ZyNd(u8, 8);
const __ZyNd_f16_1 = ZyNd(f16, 1);
const __ZyNd_f16_2 = ZyNd(f16, 2);
const __ZyNd_f16_3 = ZyNd(f16, 3);
const __ZyNd_f16_4 = ZyNd(f16, 4);
const __ZyNd_f16_5 = ZyNd(f16, 5);
const __ZyNd_f16_6 = ZyNd(f16, 6);
const __ZyNd_f16_8 = ZyNd(f16, 8);
const __ZyNd_i16_1 = ZyNd(i16, 1);
const __ZyNd_i16_2 = ZyNd(i16, 2);
const __ZyNd_i16_3 = ZyNd(i16, 3);
const __ZyNd_i16_4 = ZyNd(i16, 4);
const __ZyNd_i16_5 = ZyNd(i16, 5);
const __ZyNd_i16_6 = ZyNd(i16, 6);
const __ZyNd_i16_8 = ZyNd(i16, 8);
const __ZyNd_u16_1 = ZyNd(u16, 1);
const __ZyNd_u16_2 = ZyNd(u16, 2);
const __ZyNd_u16_3 = ZyNd(u16, 3);
const __ZyNd_u16_4 = ZyNd(u16, 4);
const __ZyNd_u16_5 = ZyNd(u16, 5);
const __ZyNd_u16_6 = ZyNd(u16, 6);
const __ZyNd_u16_8 = ZyNd(u16, 8);
const __ZyNd_u32_1 = ZyNd(u32, 1);
const __ZyNd_u32_2 = ZyNd(u32, 2);
const __ZyNd_u32_3 = ZyNd(u32, 3);
const __ZyNd_u32_4 = ZyNd(u32, 4);
const __ZyNd_u32_5 = ZyNd(u32, 5);
const __ZyNd_u32_6 = ZyNd(u32, 6);
const __ZyNd_u32_8 = ZyNd(u32, 8);
const __ZyNd_u64_1 = ZyNd(u64, 1);
const __ZyNd_u64_2 = ZyNd(u64, 2);
const __ZyNd_u64_3 = ZyNd(u64, 3);
const __ZyNd_u64_4 = ZyNd(u64, 4);
const __ZyNd_u64_5 = ZyNd(u64, 5);
const __ZyNd_u64_6 = ZyNd(u64, 6);
const __ZyNd_u64_8 = ZyNd(u64, 8);
const __ZyNd_i8_1 = ZyNd(i8, 1);
const __ZyNd_i8_2 = ZyNd(i8, 2);
const __ZyNd_i8_3 = ZyNd(i8, 3);
const __ZyNd_i8_4 = ZyNd(i8, 4);
const __ZyNd_i8_5 = ZyNd(i8, 5);
const __ZyNd_i8_6 = ZyNd(i8, 6);
const __ZyNd_i8_8 = ZyNd(i8, 8);

// ── Rango dinámico ────────────────────────────────────────────────
//
// `math.zeros(forma)` con `forma` una lista: el número de ejes se sabe al
// ejecutar. Es un `ZyNd(T, 8)` con la forma rellena por delante con unos
// (así el broadcasting y los recorridos elemento a elemento ya son los de
// siempre) y el rango real en `rank`. Lo que depende del rango (imprimir,
// `shape`, índices, ejes) se hace sobre una vista de rango fijo, elegida en
// ejecución: `__arr_dyn_view`.
const __arr_DYN: usize = 8;

/// El rango de un operando: el de un array (el real si es dinámico), 0 un
/// escalar.
fn __arr_rank(x: anytype) usize {
    const X = @TypeOf(x);
    if (comptime !__arr_isNd(X)) return 0;
    if (comptime X.ndim == __arr_DYN) return x.rank;
    return X.ndim;
}

/// El rango del resultado de operar elemento a elemento: el mayor.
fn __arr_max_rank(leaves: anytype) u8 {
    var r: usize = 0;
    inline for (@typeInfo(@TypeOf(leaves)).@"struct".fields) |f| r = @max(r, __arr_rank(@field(leaves, f.name)));
    return @intCast(r);
}

/// Un array dinámico visto con su rango real `r` (fijo).
fn __arr_dyn_view(comptime r: usize, s: anytype) ZyNd(@TypeOf(s).Elem, r) {
    const T = @TypeOf(s).Elem;
    var v: ZyNd(T, r) = .{ .data = s.data, .shape = undefined, .strides = undefined };
    inline for (0..r) |d| {
        v.shape[d] = s.shape[__arr_DYN - r + d];
        v.strides[d] = s.strides[__arr_DYN - r + d];
    }
    return v;
}

/// Un array de rango fijo como dinámico (la forma rellena con unos).
fn __arr_to_dyn(v: anytype) ZyNd(@TypeOf(v).Elem, __arr_DYN) {
    const V = @TypeOf(v);
    if (comptime V.ndim == __arr_DYN) return v;
    var s: ZyNd(V.Elem, __arr_DYN) = .{ .data = v.data, .shape = @splat(1), .strides = @splat(0), .rank = V.ndim };
    inline for (0..V.ndim) |d| {
        s.shape[__arr_DYN - V.ndim + d] = v.shape[d];
        s.strides[__arr_DYN - V.ndim + d] = v.strides[d];
    }
    return s;
}

fn __arr_dyn_format(s: anytype, repr: bool) []const u8 {
    inline for (1..__arr_DYN + 1) |r| {
        if (s.rank == r) return __arr_format(__arr_dyn_view(r, s), repr);
    }
    // Rango 0: el elemento.
    var w = __ZyBuf{};
    if (repr) w.writeAll("array(");
    __zy_print_one(&w, __arr_py(s.data[0]));
    if (repr) w.writeAll(")");
    return __zy_str_dupe(w.bytes());
}

/// Un elemento de una lista de enteros (`ZyInt` o nativo) como i64.
inline fn __arr_int(d: anytype) i64 {
    if (comptime @TypeOf(d) == ZyInt) return d.toI64();
    // (A size held as a dynamic value: a shape built when it runs.)
    if (comptime @TypeOf(d) == ZyAny) return d.asI64();
    return @intCast(d);
}

/// `math.zeros(forma)` / `ones` / `empty` con la forma en una lista.
fn __zy_arr_new_dyn(comptime T: type, shape_list: anytype, comptime fill: ?T) ZyNd(T, __arr_DYN) {
    const xs = shape_list.items.items;
    if (xs.len > __arr_DYN) @panic("ValueError: maximum supported dimension for an ndarray is 8");
    var shape: [__arr_DYN]usize = @splat(1);
    for (xs, 0..) |d, i| {
        const v = __arr_int(d);
        if (v < 0) @panic("ValueError: negative dimensions are not allowed");
        shape[__arr_DYN - xs.len + i] = @intCast(v);
    }
    var a = ZyNd(T, __arr_DYN).alloc(shape);
    a.rank = @intCast(xs.len);
    if (fill) |x| @memset(a.flat(), x);
    return a;
}

/// `a.shape` de un array dinámico: una tupla de largo variable.
fn __zy_arr_dyn_shape(s: anytype) ZyAny {
    var xs = ZyList(ZyAny).init();
    for (s.shape[__arr_DYN - s.rank ..]) |d| xs.append(ZyAny{ .int = ZyInt.fromI64(@intCast(d)) });
    return .{ .tuple = __zy_box_handle(xs) };
}

/// `a.reshape(forma)` con la forma en una lista (el resultado es dinámico).
fn __zy_arr_reshape_dyn(a_in: anytype, shape_list: anytype) ZyNd(@TypeOf(a_in).Elem, __arr_DYN) {
    const a = a_in.contiguous();
    const xs = shape_list.items.items;
    if (xs.len > __arr_DYN) @panic("ValueError: maximum supported dimension for an ndarray is 8");
    var shape: [__arr_DYN]usize = @splat(1);
    var n: usize = 1;
    var infer: ?usize = null;
    for (xs, 0..) |d, i| {
        const v = __arr_int(d);
        const k = __arr_DYN - xs.len + i;
        if (v == -1) {
            infer = k;
            continue;
        }
        shape[k] = @intCast(v);
        n *= @intCast(v);
    }
    const total = a.size();
    if (infer) |k| {
        if (n == 0 or total % n != 0) @panic("ValueError: cannot reshape array");
        shape[k] = total / n;
        n = total;
    }
    if (n != total) {
        var w = __ZyBuf{};
        w.print("ValueError: cannot reshape array of size {d} into the requested shape", .{total});
        @panic(__zy_str_dupe(w.bytes()));
    }
    return .{ .data = a.data, .shape = shape, .strides = __arr_cstrides(__arr_DYN, shape), .rank = @intCast(xs.len) };
}

// pi, e, inf y nan ya los define `math`; esta constante no la tiene.
const __zy_math_euler_gamma: f64 = 0.5772156649015329;

fn __arr_isNd(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_nd");
}

fn __arr_alloc(comptime T: type, n: usize) [*]T {
    const buf = __zy_gc_atomic.alloc(T, @max(n, 1)) catch @panic("MemoryError");
    return buf.ptr;
}

fn __arr_cstrides(comptime N: usize, shape: [N]usize) [N]isize {
    // (Of rank 0: none.)
    if (comptime N == 0) return .{};
    var st: [N]isize = undefined;
    var acc: isize = 1;
    var d: usize = N;
    while (d > 0) {
        d -= 1;
        st[d] = acc;
        acc *= @intCast(shape[d]);
    }
    return st;
}

// ── Escalares ──────────────────────────────────────────────────────

/// El tipo de elemento de un operando: el de un array, o el de un escalar de
/// Python (`int` es i64 dentro de un array).
fn __ArrElem(comptime L: type) type {
    if (comptime __arr_isNd(L)) return L.Elem;
    if (@typeInfo(L) == .optional) return __ArrElem(@typeInfo(L).optional.child);
    if (L == ZyInt or L == comptime_int or @typeInfo(L) == .int) return i64;
    // A float32 scalar (`math.float32(x)`) stays float32, as in the original.
    if (L == f32 or L == f16) return L;
    if (L == comptime_float or @typeInfo(L) == .float) return f64;
    if (L == bool) return bool;
    // A value of any type: a number when it runs (float64).
    if (L == ZyAny) return f64;
    @compileError("math: non-numeric operand: " ++ @typeName(L));
}

/// Un escalar de Python como elemento.
inline fn __arr_sc(x: anytype) __ArrElem(@TypeOf(x)) {
    const L = @TypeOf(x);
    if (comptime @typeInfo(L) == .optional) {
        const v = x orelse @panic("TypeError: int() argument must be a string, a bytes-like object or a real number, not 'NoneType'");
        return __arr_sc1(v);
    }
    return __arr_sc1(x);
}
inline fn __arr_sc1(x: anytype) __ArrElem(@TypeOf(x)) {
    const L = @TypeOf(x);
    if (L == ZyAny) return x.asF64();
    if (L == ZyInt) return x.toI64();
    if (L == bool) return x;
    if (comptime @typeInfo(L) == .int or L == comptime_int) return @intCast(x);
    return x;
}

/// Un elemento como escalar de Python: un i64 es un `int` de Python (ZyInt).
inline fn __arr_py(v: anytype) __ArrPy(@TypeOf(v)) {
    const T = @TypeOf(v);
    if (comptime __arr_isI(T)) return ZyInt.fromI64(@intCast(v));
    return v;
}
/// Un elemento como escalar de Python: los enteros son `int`.
fn __ArrPy(comptime T: type) type {
    return if (__arr_isI(T)) ZyInt else T;
}

// ── Carriles SIMD ─────────────────────────────────────────────────
//
// Las funciones de elementos que emite el generador son genéricas en el
// número de carriles `L`: con L = 1 trabajan con escalares, con L > 1 con
// `@Vector(L, T)`. El runtime las llama con vectores en el bucle principal y
// con escalares en la cola. Todo lo que usan (constantes, conversiones,
// selección, sin/exp/log...) funciona igual en las dos formas.

/// Carriles por iteración: dos registros de doubles.
const __arr_L: usize = (std.simd.suggestVectorLength(f64) orelse 2) * 2;

fn __ArrV(comptime L: usize, comptime T: type) type {
    return if (L == 1) T else @Vector(L, T);
}

/// Una constante en la forma de `L` carriles.
inline fn __arr_c(comptime L: usize, comptime T: type, comptime v: anytype) __ArrV(L, T) {
    const x: T = if (comptime __arr_isF(T) and @TypeOf(v) == comptime_int) @floatFromInt(v) else if (comptime __arr_isI(T) and @TypeOf(v) == comptime_int) @truncate(v) else v;
    return if (L == 1) x else @splat(x);
}

/// Un valor escalar extendido a la forma de `V`.
inline fn __arr_sp(comptime V: type, x: anytype) V {
    if (@typeInfo(V) == .vector) return @splat(@as(@typeInfo(V).vector.child, x));
    return x;
}

fn __ArrLanesOf(comptime V: type) usize {
    return if (@typeInfo(V) == .vector) @typeInfo(V).vector.len else 1;
}
fn __ArrChildOf(comptime V: type) type {
    return if (@typeInfo(V) == .vector) @typeInfo(V).vector.child else V;
}
/// La misma forma que `V` con otro tipo de elemento.
fn __ArrSame(comptime V: type, comptime T: type) type {
    return __ArrV(__ArrLanesOf(V), T);
}

inline fn __arr_sel(c: anytype, a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    if (@typeInfo(@TypeOf(c)) == .vector) return @select(__ArrChildOf(@TypeOf(a)), c, a, b);
    return if (c) a else b;
}
inline fn __arr_and(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    if (@typeInfo(@TypeOf(a)) == .vector) return @select(bool, a, b, @as(@TypeOf(a), @splat(false)));
    return a and b;
}
inline fn __arr_or(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    if (@typeInfo(@TypeOf(a)) == .vector) return @select(bool, a, @as(@TypeOf(a), @splat(true)), b);
    return a or b;
}
inline fn __arr_not(a: anytype) @TypeOf(a) {
    if (@typeInfo(@TypeOf(a)) == .vector) return @select(bool, a, @as(@TypeOf(a), @splat(false)), @as(@TypeOf(a), @splat(true)));
    return !a;
}

/// Convierte un elemento (o un vector de elementos) a otro dtype.
inline fn __arr_isF(comptime T: type) bool {
    return @typeInfo(T) == .float;
}
inline fn __arr_isI(comptime T: type) bool {
    return @typeInfo(T) == .int;
}

inline fn __arr_cv(comptime To: type, v: anytype) __ArrSame(@TypeOf(v), To) {
    const V = @TypeOf(v);
    if (@typeInfo(V) == .vector) {
        const L = @typeInfo(V).vector.len;
        const F = @typeInfo(V).vector.child;
        const R = @Vector(L, To);
        if (F == To) return v;
        if (To == bool) return v != @as(V, @splat(0));
        if (F == bool) return @select(To, v, @as(R, @splat(1)), @as(R, @splat(0)));
        if (comptime __arr_isF(F) and __arr_isF(To)) return @floatCast(v);
        if (comptime __arr_isF(To)) return @floatFromInt(v);
        if (comptime __arr_isI(F)) return __arr_icast(To, v);
        // float → i64: fuera de rango (o NaN) da el mínimo (el comportamiento de x86).
        const w: @Vector(L, f64) = @floatCast(v);
        const ok = @abs(w) < @as(@Vector(L, f64), @splat(9.2233720368547758e18));
        const safe = @select(f64, ok, w, @as(@Vector(L, f64), @splat(0)));
        const r: @Vector(L, i64) = @select(i64, ok, @as(@Vector(L, i64), @intFromFloat(safe)), @as(@Vector(L, i64), @splat(std.math.minInt(i64))));
        return __arr_icast(To, r);
    }
    return __arr_cv1(To, v);
}
inline fn __arr_cv1(comptime To: type, v: anytype) To {
    const F = @TypeOf(v);
    if (F == To) return v;
    if (To == bool) return v != 0;
    if (F == bool) {
        if (comptime __arr_isF(To)) return if (v) 1.0 else 0.0;
        return @intFromBool(v);
    }
    if (comptime __arr_isF(F) and __arr_isF(To)) return @floatCast(v);
    if (comptime __arr_isF(To)) return @floatFromInt(v);
    if (comptime __arr_isI(F)) return __arr_icast(To, v);
    // float → entero: trunca como `astype(int)`.
    const w: f64 = v;
    if (std.math.isNan(w) or @abs(w) >= 9.2233720368547758e18) return __arr_icast(To, @as(i64, std.math.minInt(i64)));
    return __arr_icast(To, @as(i64, @intFromFloat(w)));
}
/// Entero → entero con la semántica de C: se ensancha o se envuelve.
inline fn __arr_icast(comptime To: type, v: anytype) __ArrSame(@TypeOf(v), To) {
    const V = @TypeOf(v);
    const L = comptime __ArrLanesOf(V);
    const F = comptime __ArrChildOf(V);
    if (F == To) return v;
    const tb = comptime @typeInfo(To).int.bits;
    const fb = comptime @typeInfo(F).int.bits;
    if (comptime tb > fb and (@typeInfo(To).int.signedness == .signed or @typeInfo(F).int.signedness == .unsigned)) return @intCast(v);
    const UF = comptime __ArrV(L, std.meta.Int(.unsigned, fb));
    const UW = comptime __ArrV(L, std.meta.Int(.unsigned, @max(fb, tb)));
    const UT = comptime __ArrV(L, std.meta.Int(.unsigned, tb));
    const wide: UW = @intCast(@as(UF, @bitCast(v)));
    const narrow: UT = @truncate(wide);
    return @bitCast(narrow);
}

fn __arr_i(x: anytype) i64 {
    const L = @TypeOf(x);
    if (L == ZyInt) return x.toI64();
    // An index only known when running (a value of any type): its integer.
    if (L == ZyAny) return x.asI64();
    if (L == bool) return @intFromBool(x);
    if (comptime @typeInfo(L) == .optional) return __arr_i(x orelse @panic("TypeError: int() argument must be a string, a bytes-like object or a real number, not 'NoneType'"));
    // An array of one element (an item of an array of any rank, `a[i]`):
    // that element, as an index takes it (`__index__`).
    if (comptime __arr_isNd(L)) {
        if (comptime @typeInfo(L.Elem) == .float) @panic("TypeError: only integer scalar arrays can be converted to a scalar index");
        if (__arr_size_of(x) != 1) @panic("TypeError: only integer scalar arrays can be converted to a scalar index");
        return __arr_i(__arr_first(x));
    }
    return @intCast(x);
}

fn __arr_f(x: anytype) f64 {
    const L = @TypeOf(x);
    if (L == ZyInt) return x.toF64();
    if (L == ZyAny) return x.asF64();
    if (comptime @typeInfo(L) == .optional) return __arr_f(x orelse @panic("TypeError: float() argument must be a string or a real number, not 'NoneType'"));
    if (comptime @typeInfo(L) == .int or L == comptime_int) return @floatFromInt(x);
    if (L == bool) return if (x) 1.0 else 0.0;
    return x;
}

// ── Matemática SIMD ───────────────────────────────────────────────
//
// sin, cos, tan, exp y log escritos sin ramas, para que funcionen igual
// sobre un escalar que sobre un vector (las de libm son escalares: un bucle
// con `@sin` no se vectoriza). Reducción de rango de Cody-Waite y polinomios
// de Taylor largos: error de ~1 ULP.

fn __ArrI(comptime V: type) type {
    return __ArrSame(V, i64);
}
fn __ArrU(comptime V: type) type {
    return __ArrSame(V, u64);
}

inline fn __arr_shr(x: anytype, comptime k: u6) @TypeOf(x) {
    if (@typeInfo(@TypeOf(x)) == .vector) return x >> @as(@Vector(__ArrLanesOf(@TypeOf(x)), u6), @splat(k));
    return x >> k;
}
inline fn __arr_shl(x: anytype, comptime k: u6) @TypeOf(x) {
    if (@typeInfo(@TypeOf(x)) == .vector) return x << @as(@Vector(__ArrLanesOf(@TypeOf(x)), u6), @splat(k));
    return x << k;
}

/// 2^k para k entero en [-1022, 1023].
inline fn __arr_pow2i(k: anytype) __ArrSame(@TypeOf(k), f64) {
    const U = __ArrU(@TypeOf(k));
    const b: U = @bitCast(__arr_shl(k + __arr_sp(@TypeOf(k), 1023), 52));
    return @bitCast(b);
}

/// a·b + c con una sola instrucción (y un solo redondeo) si la CPU tiene FMA;
/// sin ella `@mulAdd` sería una llamada a software, así que ahí se separa.
const __arr_has_fma = blk: {
    const bi = @import("builtin");
    if (bi.cpu.arch == .x86_64) break :blk std.Target.x86.featureSetHas(bi.cpu.features, .fma);
    if (bi.cpu.arch == .aarch64) break :blk true;
    break :blk false;
};
inline fn __arr_fma(a: anytype, b: @TypeOf(a), c: @TypeOf(a)) @TypeOf(a) {
    if (__arr_has_fma) return @mulAdd(@TypeOf(a), a, b, c);
    return a * b + c;
}

/// The array library computes `exp` and `log` of float32 arrays on x86-64
/// with AVX2 and FMA (and AVX-512) with its own approximations, not the C
/// library's: Cody-Waite range reduction and minimax rational polynomials
/// (exp within 2.52 ULP, log within 3.83). The same steps here, in the same
/// order and roundings (each `@mulAdd` one of its fused multiply-adds), so a
/// float32 array gives the same bits as there. Elsewhere it uses the C
/// library's functions: the correctly rounded value, as here.
const __arr_lib32 = blk: {
    const bi = @import("builtin");
    if (bi.cpu.arch != .x86_64) break :blk false;
    break :blk std.Target.x86.featureSetHas(bi.cpu.features, .avx2) and std.Target.x86.featureSetHas(bi.cpu.features, .fma);
};
/// `exp` of float32 elements (a number or a vector of them).
inline fn __arr_exp32(x: anytype) @TypeOf(x) {
    return __arr_lanes32(x, __arr_exp32_1);
}
/// `log` of float32 elements (a number or a vector of them).
inline fn __arr_log32(x: anytype) @TypeOf(x) {
    return __arr_lanes32(x, __arr_log32_1);
}
inline fn __arr_lanes32(x: anytype, comptime f: fn (f32) f32) @TypeOf(x) {
    const X = @TypeOf(x);
    if (comptime @typeInfo(X) != .vector) return f(x);
    var r: X = undefined;
    inline for (0..@typeInfo(X).vector.len) |i| r[i] = f(x[i]);
    return r;
}
fn __arr_exp32_1(x0: f32) f32 {
    if (comptime !__arr_lib32) return @floatCast(@exp(@as(f64, x0)));
    if (x0 != x0) return std.math.nan(f32);
    if (x0 >= 88.72283935546875) return std.math.inf(f32);
    if (x0 <= -103.97208404541015625) return 0.0;
    // k = rint(x / ln 2), by adding and taking away 1.5 * 2^23.
    const magic: f32 = 0x1.800000p+23;
    var q: f32 = x0 * @as(f32, 1.442695040888963407359924681001892137);
    q = (q + magic) - magic;
    // x - k ln 2, ln 2 in two parts (and a third, zero, as it does).
    var x = @mulAdd(f32, q, -6.93145752e-1, x0);
    x = @mulAdd(f32, q, -1.42860677e-6, x);
    x = @mulAdd(f32, q, 0.0, x);
    var num = @mulAdd(f32, 5.082762527590693718096e-04, x, 6.757896990527504603057e-03);
    num = @mulAdd(f32, num, x, 5.114512081637298353406e-02);
    num = @mulAdd(f32, num, x, 2.473615434895520810817e-01);
    num = @mulAdd(f32, num, x, 7.257664613233124478488e-01);
    num = @mulAdd(f32, num, x, 9.999999999980870924916e-01);
    var den = @mulAdd(f32, 2.159509375685829852307e-02, x, -2.742335390411667452936e-01);
    den = @mulAdd(f32, den, x, 1.0);
    return __arr_scalef32(num / den, q);
}
/// `poly * 2^q` by adding `q` to the exponent's bits; below 2^-125 the
/// rest by a division, which makes the subnormal.
fn __arr_scalef32(poly: f32, q0: f32) f32 {
    if (q0 <= -125.0) {
        const diff: u5 = @intFromFloat(-(q0 + 125.0));
        const two: i32 = @as(i32, 1) << diff;
        const bits = @as(i32, @bitCast(poly)) +% (@as(i32, -125) << 23);
        return @as(f32, @bitCast(bits)) / @as(f32, @floatFromInt(two));
    }
    const bits = @as(i32, @bitCast(poly)) +% (@as(i32, @intFromFloat(q0)) << 23);
    return @bitCast(bits);
}
fn __arr_log32_1(x_in: f32) f32 {
    if (comptime !__arr_lib32) return @floatCast(@log(@as(f64, x_in)));
    if (x_in != x_in) return std.math.nan(f32);
    if (x_in < 0.0) return -std.math.nan(f32);
    if (x_in == 0.0) return -std.math.inf(f32);
    if (x_in == std.math.inf(f32)) return std.math.inf(f32);
    // The exponent and the mantissa in [0.5, 1) (a subnormal first scaled
    // by 2^100).
    const sub = x_in < std.math.floatMin(f32);
    const xs: f32 = if (sub) x_in * @as(f32, @bitCast(@as(u32, 0x71800000))) else x_in;
    const b: u32 = @bitCast(xs);
    var e: f32 = @floatFromInt(@as(i32, @intCast(b >> 23)) - 0x7E);
    if (sub) e -= 100.0;
    var m: f32 = @bitCast((b & 0x7fffff) | (126 << 23));
    if (m <= @as(f32, 0.707106781186547524400844362104849039)) {
        m = m + m;
        e = e - 1.0;
    }
    const x = m - 1.0;
    var num = @mulAdd(f32, 2.589979117907922693523e-02, x, 3.808837741388407920751e-01);
    num = @mulAdd(f32, num, x, 1.480000633576506585156e+00);
    num = @mulAdd(f32, num, x, 2.112677543073053063722e+00);
    num = @mulAdd(f32, num, x, 9.999999999999998702752e-01);
    num = @mulAdd(f32, num, x, 0.0);
    var den = @mulAdd(f32, 5.875095403124574342950e-03, x, 1.546476374983906719538e-01);
    den = @mulAdd(f32, den, x, 9.864942958519418960339e-01);
    den = @mulAdd(f32, den, x, 2.453006071784736363091e+00);
    den = @mulAdd(f32, den, x, 2.612677543073109236779e+00);
    den = @mulAdd(f32, den, x, 1.0);
    return @mulAdd(f32, e, @as(f32, 0.693147180559945309417232121458176568), num / den);
}

// Conversiones entre f64 e i64 para enteros pequeños (|k| < 2^51) con el
// número mágico 1.5·2^52: AVX2 no tiene conversión empaquetada de 64 bits y
// `@intFromFloat` sobre un vector se hace carril a carril.
const __arr_magic: f64 = 6755399441055744.0;
const __arr_magic_bits: i64 = @bitCast(__arr_magic);
/// Un float que ya es entero, como i64.
inline fn __arr_f2i(q: anytype) __ArrI(@TypeOf(q)) {
    const I = __ArrI(@TypeOf(q));
    const t = q + __arr_sp(@TypeOf(q), __arr_magic);
    return @as(I, @bitCast(t)) - __arr_sp(I, __arr_magic_bits);
}
/// Un i64 pequeño como float.
inline fn __arr_i2f(k: anytype) __ArrSame(@TypeOf(k), f64) {
    const V = __ArrSame(@TypeOf(k), f64);
    const b = k + __arr_sp(@TypeOf(k), __arr_magic_bits);
    return @as(V, @bitCast(b)) - __arr_sp(V, __arr_magic);
}

inline fn __arr_exp(x: anytype) @TypeOf(x) {
    const V = @TypeOf(x);
    // Un escalar (la cola de un bucle, `math.exp(1.0)`), con libm: el mismo
    // resultado que libm, bit a bit.
    if (@typeInfo(V) != .vector) return __zy_c_exp(x);
    const fin = @abs(x) < __arr_sp(V, 1000.0);
    const xs = __arr_sel(fin, x, __arr_sp(V, 0.0));
    const q = @round(xs * __arr_sp(V, 1.4426950408889634));
    var s = __arr_fma(q, __arr_sp(V, -6.93147180369123816490e-01), xs);
    s = __arr_fma(q, __arr_sp(V, -1.90821492927058770002e-10), s);
    // e^s - 1 - s = s^2 (1/2! + s/3! + ... + s^11/13!)
    var u = __arr_sp(V, 1.0 / 6227020800.0);
    u = __arr_fma(u, s, __arr_sp(V, 1.0 / 479001600.0));
    u = __arr_fma(u, s, __arr_sp(V, 1.0 / 39916800.0));
    u = __arr_fma(u, s, __arr_sp(V, 1.0 / 3628800.0));
    u = __arr_fma(u, s, __arr_sp(V, 1.0 / 362880.0));
    u = __arr_fma(u, s, __arr_sp(V, 1.0 / 40320.0));
    u = __arr_fma(u, s, __arr_sp(V, 1.0 / 5040.0));
    u = __arr_fma(u, s, __arr_sp(V, 1.0 / 720.0));
    u = __arr_fma(u, s, __arr_sp(V, 1.0 / 120.0));
    u = __arr_fma(u, s, __arr_sp(V, 1.0 / 24.0));
    u = __arr_fma(u, s, __arr_sp(V, 1.0 / 6.0));
    u = __arr_fma(u, s, __arr_sp(V, 0.5));
    u = __arr_fma(u, s * s, s) + __arr_sp(V, 1.0);
    // Por 2^q en dos mitades (el resultado puede ser subnormal).
    const hf = @floor(q * __arr_sp(V, 0.5));
    var r = u * __arr_pow2i(__arr_f2i(hf)) * __arr_pow2i(__arr_f2i(q - hf));
    r = __arr_sel(x > __arr_sp(V, 709.782712893384), __arr_sp(V, std.math.inf(f64)), r);
    r = __arr_sel(x < __arr_sp(V, -745.1332191019412), __arr_sp(V, 0.0), r);
    return __arr_sel(x != x, x, r);
}

inline fn __arr_exp2(x: anytype) @TypeOf(x) {
    if (@typeInfo(@TypeOf(x)) != .vector) return __zy_c_exp2(x);
    return __arr_exp(x * __arr_sp(@TypeOf(x), std.math.ln2));
}

inline fn __arr_log(x: anytype) @TypeOf(x) {
    const V = @TypeOf(x);
    if (@typeInfo(V) != .vector) return __zy_c_log(x);
    const I = __ArrI(V);
    const U = __ArrU(V);
    const sub = x < __arr_sp(V, 2.2250738585072014e-308);
    const xs = __arr_sel(sub, x * __arr_sp(V, 18014398509481984.0), x);
    const bits: U = @bitCast(xs);
    var e: I = @as(I, @bitCast(__arr_shr(bits, 52) & __arr_sp(U, 0x7ff))) - __arr_sp(I, 1023);
    var m: V = @bitCast((bits & __arr_sp(U, 0x000fffffffffffff)) | __arr_sp(U, 0x3ff0000000000000));
    const big = m > __arr_sp(V, 1.4142135623730951);
    m = __arr_sel(big, m * __arr_sp(V, 0.5), m);
    e = __arr_sel(big, e + __arr_sp(I, 1), e);
    e = __arr_sel(sub, e - __arr_sp(I, 54), e);
    const t = (m - __arr_sp(V, 1.0)) / (m + __arr_sp(V, 1.0));
    const t2 = t * t;
    var p = __arr_sp(V, 1.0 / 23.0);
    p = __arr_fma(p, t2, __arr_sp(V, 1.0 / 21.0));
    p = __arr_fma(p, t2, __arr_sp(V, 1.0 / 19.0));
    p = __arr_fma(p, t2, __arr_sp(V, 1.0 / 17.0));
    p = __arr_fma(p, t2, __arr_sp(V, 1.0 / 15.0));
    p = __arr_fma(p, t2, __arr_sp(V, 1.0 / 13.0));
    p = __arr_fma(p, t2, __arr_sp(V, 1.0 / 11.0));
    p = __arr_fma(p, t2, __arr_sp(V, 1.0 / 9.0));
    p = __arr_fma(p, t2, __arr_sp(V, 1.0 / 7.0));
    p = __arr_fma(p, t2, __arr_sp(V, 1.0 / 5.0));
    p = __arr_fma(p, t2, __arr_sp(V, 1.0 / 3.0));
    const t2x = __arr_sp(V, 2.0) * t;
    const lm = __arr_fma(t2x * t2, p, t2x);
    const ef: V = __arr_i2f(e);
    var r = __arr_fma(ef, __arr_sp(V, 6.93147180369123816490e-01), __arr_fma(ef, __arr_sp(V, 1.90821492927058770002e-10), lm));
    r = __arr_sel(x == __arr_sp(V, 0.0), __arr_sp(V, -std.math.inf(f64)), r);
    r = __arr_sel(x < __arr_sp(V, 0.0), __arr_sp(V, std.math.nan(f64)), r);
    r = __arr_sel(x == __arr_sp(V, std.math.inf(f64)), x, r);
    return __arr_sel(x != x, x, r);
}
inline fn __arr_log2(x: anytype) @TypeOf(x) {
    if (@typeInfo(@TypeOf(x)) != .vector) return __zy_c_log2(x);
    return __arr_log(x) * __arr_sp(@TypeOf(x), 1.4426950408889634);
}
inline fn __arr_log10(x: anytype) @TypeOf(x) {
    if (@typeInfo(@TypeOf(x)) != .vector) return __zy_c_log10(x);
    return __arr_log(x) * __arr_sp(@TypeOf(x), 0.4342944819032518);
}

/// sin y cos de `r` en [-pi/4, pi/4].
inline fn __arr_sin_poly(r: anytype) @TypeOf(r) {
    const V = @TypeOf(r);
    const r2 = r * r;
    var p = __arr_sp(V, -1.0 / 121645100408832000.0);
    p = __arr_fma(p, r2, __arr_sp(V, 1.0 / 355687428096000.0));
    p = __arr_fma(p, r2, __arr_sp(V, -1.0 / 1307674368000.0));
    p = __arr_fma(p, r2, __arr_sp(V, 1.0 / 6227020800.0));
    p = __arr_fma(p, r2, __arr_sp(V, -1.0 / 39916800.0));
    p = __arr_fma(p, r2, __arr_sp(V, 1.0 / 362880.0));
    p = __arr_fma(p, r2, __arr_sp(V, -1.0 / 5040.0));
    p = __arr_fma(p, r2, __arr_sp(V, 1.0 / 120.0));
    p = __arr_fma(p, r2, __arr_sp(V, -1.0 / 6.0));
    return __arr_fma(r * r2, p, r);
}
inline fn __arr_cos_poly(r: anytype) @TypeOf(r) {
    const V = @TypeOf(r);
    const r2 = r * r;
    // cos r = 1 - r²/2 + r⁴ (1/4! - r²/6! + r⁴/8! - ... - r¹⁴/18!)
    var p = __arr_sp(V, -1.0 / 6402373705728000.0);
    p = __arr_fma(p, r2, __arr_sp(V, 1.0 / 20922789888000.0));
    p = __arr_fma(p, r2, __arr_sp(V, -1.0 / 87178291200.0));
    p = __arr_fma(p, r2, __arr_sp(V, 1.0 / 479001600.0));
    p = __arr_fma(p, r2, __arr_sp(V, -1.0 / 3628800.0));
    p = __arr_fma(p, r2, __arr_sp(V, 1.0 / 40320.0));
    p = __arr_fma(p, r2, __arr_sp(V, -1.0 / 720.0));
    p = __arr_fma(p, r2, __arr_sp(V, 1.0 / 24.0));
    const hr2 = __arr_sp(V, 0.5) * r2;
    const w = __arr_sp(V, 1.0) - hr2;
    // 1 - r²/2 + r⁴·p, con la corrección de redondeo de 1 - r²/2.
    return w + __arr_fma(r2 * r2, p, ((__arr_sp(V, 1.0) - w) - hr2));
}

/// Reduce `x` a `r` en [-pi/4, pi/4] y el cuadrante `q` (x = q·pi/2 + r).
/// Válido para |x| < 2^20·pi/2; lo que no, lo calcula libm (carril a carril).
inline fn __arr_rem_pio2(x: anytype) struct { r: @TypeOf(x), q: __ArrI(@TypeOf(x)) } {
    const V = @TypeOf(x);
    const q = @round(x * __arr_sp(V, 6.36619772367581382433e-01));
    var r = __arr_fma(q, __arr_sp(V, -1.57079632673412561417e+00), x);
    r = __arr_fma(q, __arr_sp(V, -6.07710050630396597660e-11), r);
    r = __arr_fma(q, __arr_sp(V, -2.02226624871116645580e-21), r);
    return .{ .r = r, .q = __arr_f2i(q) };
}

const __arr_trig_max: f64 = 1.0e6;

inline fn __arr_trig(x: anytype, comptime which: enum { sin, cos, tan }) @TypeOf(x) {
    const V = @TypeOf(x);
    if (@typeInfo(V) != .vector) return __arr_trig1(x, which);
    const I = __ArrI(V);
    const ok = @abs(x) < __arr_sp(V, __arr_trig_max);
    const xs = __arr_sel(ok, x, __arr_sp(V, 0.0));
    const red = __arr_rem_pio2(xs);
    const s = __arr_sin_poly(red.r);
    const c = __arr_cos_poly(red.r);
    const q = red.q & __arr_sp(I, 3);
    var out: V = undefined;
    switch (which) {
        .sin => {
            // q: 0 → s, 1 → c, 2 → -s, 3 → -c
            const odd = (q & __arr_sp(I, 1)) != __arr_sp(I, 0);
            const neg = (q & __arr_sp(I, 2)) != __arr_sp(I, 0);
            const v = __arr_sel(odd, c, s);
            out = __arr_sel(neg, -v, v);
        },
        .cos => {
            // q: 0 → c, 1 → -s, 2 → -c, 3 → s
            const odd = (q & __arr_sp(I, 1)) != __arr_sp(I, 0);
            const neg = ((q + __arr_sp(I, 1)) & __arr_sp(I, 2)) != __arr_sp(I, 0);
            const v = __arr_sel(odd, s, c);
            out = __arr_sel(neg, -v, v);
        },
        .tan => {
            const odd = (q & __arr_sp(I, 1)) != __arr_sp(I, 0);
            out = __arr_sel(odd, -c / s, s / c);
        },
    }
    // Lo que queda fuera del rango (enorme, inf o NaN), con libm.
    if (@typeInfo(V) == .vector) {
        if (!@reduce(.And, ok)) {
            inline for (0..comptime __ArrLanesOf(V)) |k| {
                if (!ok[k]) out[k] = __arr_trig1(x[k], which);
            }
        }
    }
    return out;
}
fn __arr_trig1(x: f64, comptime which: anytype) f64 {
    return switch (which) {
        .sin => __zy_c_sin(x),
        .cos => __zy_c_cos(x),
        .tan => __zy_c_tan(x),
    };
}
inline fn __arr_sin(x: anytype) @TypeOf(x) {
    return __arr_trig(x, .sin);
}
inline fn __arr_cos(x: anytype) @TypeOf(x) {
    return __arr_trig(x, .cos);
}
inline fn __arr_tan(x: anytype) @TypeOf(x) {
    return __arr_trig(x, .tan);
}

// Las operaciones de elementos que no son un operador de Zig.
inline fn __arr_fdiv(a: f64, b: f64) f64 {
    return a / b;
}
inline fn __arr_floordiv_i(a: i64, b: i64) i64 {
    if (b == 0) return 0;
    if (b == -1) return 0 -% a;
    return @divFloor(a, b);
}
inline fn __arr_floordiv_f(a: f64, b: f64) f64 {
    return @floor(a / b);
}
inline fn __arr_mod_i(a: i64, b: i64) i64 {
    if (b == 0 or b == -1) return 0;
    return @mod(a, b);
}
inline fn __arr_mod_f(a: f64, b: f64) f64 {
    if (b == 0) return std.math.nan(f64);
    const r = @rem(a, b);
    return if (r != 0 and ((r < 0) != (b < 0))) r + b else r;
}
inline fn __arr_pow_i(a: i64, b: i64) i64 {
    if (b < 0) @panic("ValueError: Integers to negative integer powers are not allowed.");
    var base = a;
    var e = b;
    var r: i64 = 1;
    while (e > 0) : (e >>= 1) {
        if (e & 1 != 0) r *%= base;
        base *%= base;
    }
    return r;
}
inline fn __arr_pow_f(a: f64, b: f64) f64 {
    return __zy_c_pow(a, b);
}
/// `math.maximum`: con un NaN, NaN.
inline fn __arr_max(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    const T = __ArrChildOf(@TypeOf(a));
    if (T == bool) return __arr_or(a, b);
    const r = __arr_sel(a >= b, a, b);
    if (comptime !__arr_isF(T)) return r;
    return __arr_sel(a != a, a, __arr_sel(b != b, b, r));
}
inline fn __arr_min(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    const T = __ArrChildOf(@TypeOf(a));
    if (T == bool) return __arr_and(a, b);
    const r = __arr_sel(a <= b, a, b);
    if (comptime !__arr_isF(T)) return r;
    return __arr_sel(a != a, a, __arr_sel(b != b, b, r));
}
inline fn __arr_sign(a: anytype) @TypeOf(a) {
    const V = @TypeOf(a);
    const T = __ArrChildOf(V);
    if (comptime __arr_isI(T) and @typeInfo(T).int.signedness == .unsigned) return __arr_sel(a > __arr_sp(V, 0), __arr_sp(V, 1), __arr_sp(V, 0));
    const r = __arr_sel(a > __arr_sp(V, 0), __arr_sp(V, 1), __arr_sel(a < __arr_sp(V, 0), __arr_sp(V, -1), __arr_sp(V, 0)));
    if (comptime __arr_isF(T)) return __arr_sel(a != a, a, r);
    return r;
}
/// `math.round`/`math.rint` sobre arrays: al par más cercano.
inline fn __arr_rint(a: anytype) @TypeOf(a) {
    const V = @TypeOf(a);
    const half = @abs(a - @trunc(a)) == __arr_sp(V, 0.5);
    return __arr_sel(half, __arr_sp(V, 2.0) * @round(a * __arr_sp(V, 0.5)), @round(a));
}
inline fn __arr_abs(a: anytype) @TypeOf(a) {
    const T = __ArrChildOf(@TypeOf(a));
    if (T == bool) return a;
    if (comptime __arr_isI(T)) {
        if (@typeInfo(T).int.signedness == .unsigned) return a;
        return __arr_sel(a < __arr_sp(@TypeOf(a), 0), __arr_sp(@TypeOf(a), 0) -% a, a);
    }
    return @abs(a);
}

// ── Forma ──────────────────────────────────────────────────────────

/// Una forma de Python (`3`, `(3, 4)`) como `[N]usize`.
fn __arr_shape(comptime N: usize, s: anytype) [N]usize {
    const S = @TypeOf(s);
    var out: [N]usize = undefined;
    if (comptime @typeInfo(S) == .@"struct" and @typeInfo(S).@"struct".is_tuple) {
        const fs = @typeInfo(S).@"struct".fields;
        if (fs.len != N) @compileError("math: forma de largo distinto");
        inline for (fs, 0..) |f, i| out[i] = __arr_dim(@field(s, f.name));
    } else if (comptime __arr_isNd(S)) {
        const n = s.size();
        if (n != N) @panic("ValueError: shape length mismatch");
        for (0..N) |i| out[i] = __arr_dim(s.flat()[i]);
    } else {
        if (N != 1) @compileError("math: forma escalar con varias dimensiones");
        out[0] = __arr_dim(s);
    }
    return out;
}
fn __arr_dim(x: anytype) usize {
    const v = __arr_i(x);
    if (v < 0) @panic("ValueError: negative dimensions are not allowed");
    return @intCast(v);
}

fn __arr_shape_str(shape: []const usize) []const u8 {
    var w = __ZyBuf{};
    w.writeAll("(");
    for (shape, 0..) |d, i| {
        if (i > 0) w.writeAll(", ");
        w.print("{d}", .{d});
    }
    if (shape.len == 1) w.writeAll(",");
    w.writeAll(")");
    return __zy_str_dupe(w.bytes());
}

/// La forma resultante de combinar los operandos (broadcasting).
/// The shape operands broadcast to, or null when they do not (the
/// library's ValueError).
fn __arr_bshape_ok(comptime N: usize, leaves: anytype) ?[N]usize {
    var out: [N]usize = .{1} ** N;
    var set: [N]bool = .{false} ** N;
    inline for (@typeInfo(@TypeOf(leaves)).@"struct".fields) |f| {
        const L = f.type;
        if (comptime __arr_isNd(L)) {
            const K = L.ndim;
            const a = @field(leaves, f.name);
            // (More axes than the result: those in front must be of length
            // 1, as the library drops them, `x[0] = row` with `row` (1, n).)
            const X = if (K > N) K - N else 0;
            inline for (0..X) |k| if (a.shape[k] != 1) return null;
            inline for (X..K) |k| {
                const o = N + k - K;
                const d = a.shape[k];
                if (!set[o] or out[o] == 1) {
                    if (d != 1 or !set[o]) out[o] = d;
                    set[o] = true;
                } else if (d != 1 and d != out[o]) {
                    return null;
                }
            }
        }
    }
    return out;
}

fn __arr_bshape(comptime N: usize, leaves: anytype) [N]usize {
    return __arr_bshape_ok(N, leaves) orelse __arr_broadcast_error(leaves);
}

fn __arr_broadcast_error(leaves: anytype) noreturn {
    @panic(std.mem.concat(__zy_heap, u8, &.{ "ValueError: ", __arr_broadcast_msg(leaves) }) catch "ValueError");
}
/// The library's message for operands that do not broadcast together.
fn __arr_broadcast_msg(leaves: anytype) []const u8 {
    var w = __ZyBuf{};
    w.writeAll("operands could not be broadcast together with shapes ");
    inline for (@typeInfo(@TypeOf(leaves)).@"struct".fields) |f| {
        if (comptime __arr_isNd(f.type)) {
            const a = @field(leaves, f.name);
            w.writeAll(__arr_shape_str(&a.shape));
            w.writeAll(" ");
        }
    }
    return __zy_str_dupe(w.bytes());
}



// ── Construcción ───────────────────────────────────────────────────

/// ¿La forma es una lista (rango dinámico)?
fn __arr_is_list_shape(comptime S: type) bool {
    return @typeInfo(S) == .@"struct" and @hasField(S, "items") and !@hasDecl(S, "__zy_nd");
}
fn __zy_arr_full(comptime T: type, comptime N: usize, shape_in: anytype, v: anytype) ZyNd(T, N) {
    if (comptime N == __arr_DYN and __arr_is_list_shape(@TypeOf(shape_in))) {
        const out = __zy_arr_new_dyn(T, shape_in, null);
        @memset(out.flat(), __arr_cv(T, __arr_sc(v)));
        return out;
    }
    const out = ZyNd(T, N).alloc(__arr_shape(N, shape_in));
    @memset(out.flat(), __arr_cv(T, __arr_sc(v)));
    return out;
}
fn __zy_arr_zeros(comptime T: type, comptime N: usize, shape_in: anytype) ZyNd(T, N) {
    return __zy_arr_full(T, N, shape_in, 0);
}
fn __zy_arr_ones(comptime T: type, comptime N: usize, shape_in: anytype) ZyNd(T, N) {
    return __zy_arr_full(T, N, shape_in, 1);
}
fn __zy_arr_empty(comptime T: type, comptime N: usize, shape_in: anytype) ZyNd(T, N) {
    if (comptime N == __arr_DYN and __arr_is_list_shape(@TypeOf(shape_in))) return __zy_arr_new_dyn(T, shape_in, null);
    return ZyNd(T, N).alloc(__arr_shape(N, shape_in));
}
/// `math.full(shape, v)` with `v` of no fixed type: of the dtype what it
/// holds gives (an int: int64, a float: float64, a bool: bool).
fn __zy_arr_full_any(comptime N: usize, shape_in: anytype, v0: ZyAny) ZyAny {
    const v = v0.unview();
    return switch (v) {
        .int => |x| ZyAny.from(__zy_arr_full(i64, N, shape_in, x.toI64())),
        .boolean => |x| ZyAny.from(__zy_arr_full(bool, N, shape_in, x)),
        .float => |x| ZyAny.from(__zy_arr_full(f64, N, shape_in, x)),
        else => {
            __zy_raise(__ZY_TYPE_ERROR, "math.full(): the fill value is no number") catch {};
            __zy_unhandled();
        },
    };
}
fn __zy_arr_full_like(comptime T: type, a: anytype, v: anytype) ZyNd(T, @TypeOf(a).ndim) {
    var out = ZyNd(T, @TypeOf(a).ndim).alloc(a.shape);
    out.rank = a.rank;
    @memset(out.flat(), __arr_cv(T, __arr_sc(v)));
    return out;
}

fn __zy_arr_arange(comptime T: type, start_in: anytype, stop_in: anytype, step_in: anytype) ZyNd(T, 1) {
    if (comptime __arr_isF(T)) {
        const start = __arr_f(start_in);
        const stop = __arr_f(stop_in);
        const step = __arr_f(step_in);
        if (step == 0) @panic("ZeroDivisionError: division by zero");
        const nf = @ceil((stop - start) / step);
        const n: usize = if (nf > 0) @intFromFloat(nf) else 0;
        const out = ZyNd(T, 1).alloc(.{n});
        for (0..n) |i| out.data[i] = @floatCast(start + @as(f64, @floatFromInt(i)) * step);
        return out;
    } else {
        const start = __arr_i(start_in);
        const stop = __arr_i(stop_in);
        const step = __arr_i(step_in);
        if (step == 0) @panic("ZeroDivisionError: division by zero");
        const span = stop - start;
        const nq = if (step > 0) @divFloor(span + step - 1, step) else @divFloor(span + step + 1, step);
        const n: usize = if (nq > 0) @intCast(nq) else 0;
        const out = ZyNd(T, 1).alloc(.{n});
        for (0..n) |i| out.data[i] = __arr_cv(T, start + @as(i64, @intCast(i)) * step);
        return out;
    }
}

fn __zy_arr_linspace(start_in: anytype, stop_in: anytype, num_in: anytype, endpoint: bool) ZyNd(f64, 1) {
    const start = __arr_f(start_in);
    const stop = __arr_f(stop_in);
    const num_i = __arr_i(num_in);
    if (num_i < 0) @panic("ValueError: Number of samples, -1, must be non-negative.");
    const num: usize = @intCast(num_i);
    const out = ZyNd(f64, 1).alloc(.{num});
    if (num == 0) return out;
    const div: f64 = @floatFromInt(if (endpoint) num - 1 else num);
    const delta = stop - start;
    if (div > 0) {
        const step = delta / div;
        for (0..num) |i| out.data[i] = start + @as(f64, @floatFromInt(i)) * step;
    } else {
        out.data[0] = start;
    }
    if (endpoint and num > 1) out.data[num - 1] = stop;
    return out;
}

fn __zy_arr_eye(comptime T: type, n_in: anytype, m_in: anytype, k_in: anytype) ZyNd(T, 2) {
    const n = __arr_dim(n_in);
    const m = if (@TypeOf(m_in) == @TypeOf(null)) n else __arr_dim(m_in);
    const k = __arr_i(k_in);
    const out = __zy_arr_zeros(T, 2, .{ n, m });
    for (0..n) |i| {
        const j = @as(i64, @intCast(i)) + k;
        if (j >= 0 and j < m) out.data[i * m + @as(usize, @intCast(j))] = __arr_cv(T, @as(i64, 1));
    }
    return out;
}

/// `math.array(lista)`: la forma sale de la lista anidada; tiene que ser
/// rectangular.
fn __zy_arr_array(comptime T: type, comptime N: usize, src: anytype) ZyNd(T, N) {
    const S = @TypeOf(src);
    if (comptime __arr_isNd(S)) return __arr_nd_conv(ZyNd(T, N), __zy_arr_astype(T, src));
    if (comptime S == ZyAny) return __arr_nd_conv(ZyNd(T, N), __zy_arr_from_any(T, src));
    // (A list of values of any type: its rank is known when it runs.)
    if (comptime N == __arr_DYN) return __zy_arr_from_any(T, ZyAny.from(src));

    var shape: [N]usize = undefined;
    __arr_list_shape(N, 0, src, &shape);
    const out = ZyNd(T, N).alloc(shape);
    var i: usize = 0;
    __arr_list_fill(T, N, 0, src, &shape, out.data, &i);
    return out;
}
fn __arr_items(src: anytype) []const __ArrListElem(@TypeOf(src)) {
    const S = @TypeOf(src);
    if (comptime @typeInfo(S) == .@"struct" and @hasField(S, "items")) return src.items.items;
    if (comptime @typeInfo(S) == .pointer) return src;
    @compileError("math.array: expected a list");
}
fn __ArrListElem(comptime S: type) type {
    if (@typeInfo(S) == .@"struct" and @hasField(S, "items")) return @typeInfo(@typeInfo(@FieldType(S, "items")).pointer.child.Slice).pointer.child;
    return @typeInfo(S).pointer.child;
}
fn __arr_isTuple(comptime S: type) bool {
    return @typeInfo(S) == .@"struct" and @typeInfo(S).@"struct".is_tuple;
}
fn __arr_list_shape(comptime N: usize, comptime d: usize, src: anytype, shape: *[N]usize) void {
    if (comptime __arr_isTuple(@TypeOf(src))) {
        shape[d] = src.len;
        if (d + 1 < N) __arr_list_shape(N, d + 1, src[0], shape);
        return;
    }
    // Un array dentro de la lista: su forma, en los ejes que le tocan.
    if (comptime __arr_isNd(@TypeOf(src))) {
        inline for (0..@TypeOf(src).ndim) |k| shape[d + k] = src.shape[k];
        return;
    }
    const xs = __arr_items(src);
    shape[d] = xs.len;
    if (d + 1 < N) {
        if (xs.len == 0) {
            for (d + 1..N) |k| shape[k] = 0;
        } else __arr_list_shape(N, d + 1, xs[0], shape);
    }
}
fn __arr_list_fill(comptime T: type, comptime N: usize, comptime d: usize, src: anytype, shape: *const [N]usize, out: [*]T, i: *usize) void {
    if (comptime __arr_isTuple(@TypeOf(src))) {
        if (src.len != shape[d]) {
            @panic("ValueError: setting an array element with a sequence. The requested array has an inhomogeneous shape.");
        }
        inline for (src) |x| {
            if (d + 1 == N) {
                out[i.*] = __arr_cv(T, __arr_sc(x));
                i.* += 1;
            } else __arr_list_fill(T, N, d + 1, x, shape, out, i);
        }
        return;
    }
    if (comptime __arr_isNd(@TypeOf(src))) {
        inline for (0..@TypeOf(src).ndim) |k| if (src.shape[k] != shape[d + k]) {
            @panic("ValueError: setting an array element with a sequence. The requested array has an inhomogeneous shape.");
        };
        const c = src.contiguous();
        for (c.data[0..c.size()]) |x| {
            out[i.*] = __arr_cv(T, x);
            i.* += 1;
        }
        return;
    }
    const xs = __arr_items(src);
    if (xs.len != shape[d]) {
        @panic("ValueError: setting an array element with a sequence. The requested array has an inhomogeneous shape.");
    }
    if (d + 1 == N) {
        for (xs) |x| {
            // (A value of any type there: the number it holds.)
            out[i.*] = if (comptime @TypeOf(x) == ZyAny) __arr_any_num(T, x) else __arr_cv(T, __arr_sc(x));
            i.* += 1;
        }
    } else {
        for (xs) |x| __arr_list_fill(T, N, d + 1, x, shape, out, i);
    }
}

fn __zy_arr_astype(comptime T: type, a: anytype) ZyNd(T, @TypeOf(a).ndim) {
    return __zy_arr_map(T, @TypeOf(a).ndim, .{a}, __ArrId);
}
/// Como astype, pero sin copiar si ya es de ese dtype (para uso interno).
fn __arr_as(comptime T: type, a: anytype) ZyNd(T, @TypeOf(a).ndim) {
    if (@TypeOf(a).Elem == T) return a;
    return __zy_arr_astype(T, a);
}
fn __arr_copy(a: anytype) @TypeOf(a) {
    return __zy_arr_map(@TypeOf(a).Elem, @TypeOf(a).ndim, .{a}, __ArrId);
}
/// `math.ascontiguousarray(a, dtype)`: `a` itself when it is a C-order run of
/// elements of that dtype, else a copy that is.
fn __zy_arr_ascontiguousarray(comptime T: type, comptime N: usize, src: anytype) ZyNd(T, N) {
    // (A number: an array of that one element.)
    const S = @TypeOf(src);
    if (comptime N == 1 and (@typeInfo(S) == .int or @typeInfo(S) == .float or S == bool or S == ZyInt or S == comptime_int or S == comptime_float)) {
        const o = ZyNd(T, 1).alloc(.{1});
        o.data[0] = __arr_cv(T, __arr_sc(src));
        return o;
    }
    if (comptime __arr_isNd(@TypeOf(src))) {
        if (comptime @TypeOf(src).Elem == T) {
            if (src.contig()) return __arr_nd_conv(ZyNd(T, N), src);
        }
    }
    return __zy_arr_array(T, N, src);
}
/// `math.bincount(x, minlength)`: how many times each value 0.. occurs.
fn __zy_arr_bincount(x_in: anytype, minlength: anytype) ZyNd(i64, 1) {
    const x = __zy_arr_ravel(x_in);
    const n = x.shape[0];
    var top: i64 = -1;
    for (0..n) |i| {
        const v = __arr_cv(i64, x.at(.{i}).*);
        if (v < 0) @panic("ValueError: 'list' argument must have no negative elements");
        if (v > top) top = v;
    }
    const m: usize = @max(@as(usize, @intCast(top + 1)), @as(usize, @intCast(__arr_i(minlength))));
    const out = __zy_arr_zeros(i64, 1, .{m});
    for (0..n) |i| __arr_px(out.data, __arr_cv(i64, x.at(.{i}).*)).* += 1;
    return out;
}
/// `math.fill_diagonal(a, val)`: `val` along the main diagonal, in place.
fn __zy_arr_fill_diagonal(a: anytype, val: anytype) void {
    const A = @TypeOf(a);
    const N = A.ndim;
    if (comptime N < 2) @compileError("math.fill_diagonal: array must be at least 2-d");
    var n: usize = a.shape[0];
    inline for (1..N) |d| n = @min(n, a.shape[d]);
    const v = __arr_cv(A.Elem, __arr_sc(val));
    for (0..n) |i| {
        var idx: [N]usize = undefined;
        inline for (0..N) |d| idx[d] = i;
        a.at(idx).* = v;
    }
}
fn __zy_arr_copy(a: anytype) @TypeOf(a) {
    return __arr_copy(a);
}

fn __zy_arr_tolist(a: anytype) if (@TypeOf(a).ndim == __arr_DYN) ZyAny else __ArrListT(@TypeOf(a).Elem, @TypeOf(a).ndim) {
    const A = @TypeOf(a);
    if (comptime A.ndim == __arr_DYN) return __arr_tolist_dyn(a);
    return __arr_tolist_rec(A.Elem, A.ndim, a.data, a.shape, a.strides);
}
fn __ArrListT(comptime T: type, comptime N: usize) type {
    if (N == 0) return __ArrPy(T);
    return ZyList(__ArrListT(T, N - 1));
}
/// The element `off` places from `p` (a reversed axis steps back: `off`
/// may be negative).
inline fn __arr_px(p: anytype, off: anytype) @TypeOf(&p[0]) {
    return &__arr_off(@TypeOf(p[0]), p, @as(isize, @intCast(off)))[0];
}
fn __arr_tolist_rec(comptime T: type, comptime N: usize, data: [*]T, shape: anytype, strides: anytype) __ArrListT(T, N) {
    var out = __ArrListT(T, N).init();
    const n = shape[0];
    out.reserve(@intCast(n));
    for (0..n) |i| {
        const p = __arr_off(T, data, @as(isize, @intCast(i)) * strides[0]);
        if (N == 1) {
            out.append(__arr_py(p[0]));
        } else {
            out.append(__arr_tolist_rec(T, N - 1, p, shape[1..].*, strides[1..].*));
        }
    }
    return out;
}

/// Lo que da recorrer un ndarray en una comprehension: sus elementos como
/// valores de Python (un vector) o sus filas.
fn __ArrItem(comptime A: type) type {
    // (Of an array of any rank: its rows, of any rank too.)
    if (A.ndim == __arr_DYN) return ZyNd(A.Elem, __arr_DYN);
    return if (A.ndim == 1) __ArrPy(A.Elem) else ZyNd(A.Elem, A.ndim - 1);
}
/// The length of an array's first axis (of one of any rank: its shape is
/// kept at the end of `shape`).
fn __arr_dim0(a: anytype) usize {
    if (comptime @TypeOf(a).ndim == __arr_DYN) {
        if (a.rank == 0) @panic("TypeError: iteration over a 0-d array");
        return a.shape[__arr_DYN - a.rank];
    }
    return a.shape[0];
}
fn __zy_arr_items(a: anytype) []const __ArrItem(@TypeOf(a)) {
    const A = @TypeOf(a);
    const n = __arr_dim0(a);
    const out = __zy_heap.alloc(__ArrItem(A), n) catch @panic("MemoryError");
    for (0..n) |i| out[i] = __zy_arr_get(a, .{@as(i64, @intCast(i))});
    return out;
}

fn __zy_arr_fill(a: anytype, v: anytype) void {
    const A = @TypeOf(a);
    const x = __arr_cv(A.Elem, __arr_sc(v));
    if (a.contig()) {
        @memset(a.flat(), x);
        return;
    }
    __zy_arr_into(a, .{x}, __ArrId);
}

// ── Forma: vistas ──────────────────────────────────────────────────

fn __zy_arr_reshape(comptime M: usize, a: anytype, shape_in: anytype) ZyNd(@TypeOf(a).Elem, M) {
    // La forma en una lista: el rango se sabe al ejecutar.
    if (comptime M == __arr_DYN and __arr_is_list_shape(@TypeOf(shape_in))) return __zy_arr_reshape_dyn(a, shape_in);
    const A = @TypeOf(a);
    var shape: [M]usize = undefined;
    const n = a.size();
    // Un -1 toma lo que falte.
    var known: usize = 1;
    var free: ?usize = null;
    const S = @TypeOf(shape_in);
    var raw: [M]i64 = undefined;
    if (comptime @typeInfo(S) == .@"struct" and @typeInfo(S).@"struct".is_tuple) {
        inline for (@typeInfo(S).@"struct".fields, 0..) |f, i| raw[i] = __arr_i(@field(shape_in, f.name));
    } else raw[0] = __arr_i(shape_in);
    for (raw, 0..) |r, i| {
        if (r == -1) {
            if (free != null) @panic("ValueError: can only specify one unknown dimension");
            free = i;
        } else if (r < 0) {
            @panic("ValueError: negative dimensions are not allowed");
        } else {
            shape[i] = @intCast(r);
            known *= shape[i];
        }
    }
    if (free) |fi| {
        if (known == 0 or n % known != 0) __arr_reshape_error(n, raw[0..]);
        shape[fi] = n / known;
        known *= shape[fi];
    }
    if (known != n) __arr_reshape_error(n, raw[0..]);
    const src = a.contiguous();
    _ = A;
    return .{ .data = src.data, .shape = shape, .strides = __arr_cstrides(M, shape) };
}
fn __arr_reshape_error(n: usize, raw: []const i64) noreturn {
    var w = __ZyBuf{};
    w.print("ValueError: cannot reshape array of size {d} into shape (", .{n});
    for (raw, 0..) |r, i| {
        if (i > 0) w.writeAll(", ");
        w.print("{d}", .{r});
    }
    if (raw.len == 1) w.writeAll(",");
    w.writeAll(")");
    @panic(__zy_str_dupe(w.bytes()));
}

fn __ArrRavelT(comptime A: type) type {
    return if (A == ZyAny) ZyNd(f64, 1) else ZyNd(A.Elem, 1);
}
/// `a.ravel()`: one axis; of a value of no fixed type (numbers, lists of
/// them, an array), the array of it first.
fn __zy_arr_ravel(a: anytype) __ArrRavelT(@TypeOf(a)) {
    if (comptime @TypeOf(a) == ZyAny) return __zy_arr_ravel(__zy_arr_from_any(f64, a));
    const src = a.contiguous();
    return .{ .data = src.data, .shape = .{src.size()}, .strides = .{1} };
}
fn __zy_arr_flatten(a: anytype) ZyNd(@TypeOf(a).Elem, 1) {
    const src = __arr_copy(a);
    return .{ .data = src.data, .shape = .{src.size()}, .strides = .{1} };
}

fn __zy_arr_transpose(a: anytype) @TypeOf(a) {
    const A = @TypeOf(a);
    // Rango dinámico: se invierten solo los ejes de verdad.
    if (comptime A.ndim == __arr_DYN) {
        inline for (1..__arr_DYN + 1) |r| {
            if (a.rank == r) return __arr_to_dyn(__zy_arr_transpose(__arr_dyn_view(r, a)));
        }
        return a;
    }
    var out = a;
    inline for (0..A.ndim) |d| {
        out.shape[d] = a.shape[A.ndim - 1 - d];
        out.strides[d] = a.strides[A.ndim - 1 - d];
    }
    return out;
}

// ── Índices ────────────────────────────────────────────────────────

/// Un corte `inicio:fin:paso` dentro de un índice de array.
const ArrSlice = struct { lo: ?i64, hi: ?i64, step: ?i64 };

/// An index held in a variable (`k = (1, slice(None))`, then `a[k]`): its
/// parts as an index takes them (a `slice` object is a cut).
fn __ArrIxT(comptime T: type) type {
    const fs = @typeInfo(T).@"struct".fields;
    var ts: [fs.len]type = undefined;
    for (fs, 0..) |f, i| ts[i] = if (f.type == ZySlice) ArrSlice else f.type;
    return @Tuple(&ts);
}
fn __arr_ix(t: anytype) __ArrIxT(@TypeOf(t)) {
    var r: __ArrIxT(@TypeOf(t)) = undefined;
    inline for (@typeInfo(@TypeOf(t)).@"struct".fields, 0..) |f, i| {
        const v = @field(t, f.name);
        r[i] = if (comptime f.type == ZySlice) __arr_sl(v.start, v.stop, v.step) else v;
    }
    return r;
}
fn __arr_sl(lo: anytype, hi: anytype, step: anytype) ArrSlice {
    return .{ .lo = __arr_opt_i(lo), .hi = __arr_opt_i(hi), .step = __arr_opt_i(step) };
}
fn __arr_opt_i(x: anytype) ?i64 {
    const X = @TypeOf(x);
    if (X == @TypeOf(null)) return null;
    if (comptime @typeInfo(X) == .optional) return if (x) |v| __arr_i(v) else null;
    return __arr_i(x);
}

/// Cuántas dimensiones quita un índice (los enteros; un corte no quita;
/// un `None`, `math.newaxis`, añade una).
fn __arr_index_drop(comptime I: type) usize {
    var n: usize = 0;
    for (@typeInfo(I).@"struct".fields) |f| {
        if (f.type != ArrSlice and f.type != @TypeOf(null)) n += 1;
    }
    return n;
}
fn __arr_index_new(comptime I: type) usize {
    var n: usize = 0;
    for (@typeInfo(I).@"struct".fields) |f| {
        if (f.type == @TypeOf(null)) n += 1;
    }
    return n;
}
fn __ArrIndexRes(comptime A: type, comptime I: type) type {
    if (A.ndim == __arr_DYN) return ZyNd(A.Elem, __arr_DYN);
    const m = A.ndim - __arr_index_drop(I) + __arr_index_new(I);
    if (m == 0) return __ArrPy(A.Elem);
    return ZyNd(A.Elem, m);
}

fn __arr_index_error(i: i64, axis: usize, n: usize) noreturn {
    var w = __ZyBuf{};
    w.print("IndexError: index {d} is out of bounds for axis {d} with size {d}", .{ i, axis, n });
    @panic(__zy_str_dupe(w.bytes()));
}

inline fn __arr_norm_index(i_in: anytype, axis: usize, n: usize) usize {
    var i = __arr_i(i_in);
    const ni: i64 = @intCast(n);
    if (i < 0) i += ni;
    if (i < 0 or i >= ni) __arr_index_error(__arr_i(i_in), axis, n);
    return @intCast(i);
}

/// Normaliza un corte a (inicio, largo, paso), como `slice.indices(n)`.
fn __arr_slice_norm(s: ArrSlice, n: usize) struct { start: i64, len: usize, step: i64 } {
    const step = s.step orelse 1;
    if (step == 0) @panic("ValueError: slice step cannot be zero");
    const ni: i64 = @intCast(n);
    var lo: i64 = undefined;
    var hi: i64 = undefined;
    if (step > 0) {
        lo = if (s.lo) |v| (if (v < 0) @max(v + ni, 0) else @min(v, ni)) else 0;
        hi = if (s.hi) |v| (if (v < 0) @max(v + ni, 0) else @min(v, ni)) else ni;
        const len: usize = if (hi > lo) @intCast(@divFloor(hi - lo + step - 1, step)) else 0;
        return .{ .start = lo, .len = len, .step = step };
    } else {
        lo = if (s.lo) |v| (if (v < 0) @max(v + ni, -1) else @min(v, ni - 1)) else ni - 1;
        hi = if (s.hi) |v| (if (v < 0) @max(v + ni, -1) else @min(v, ni - 1)) else -1;
        const len: usize = if (lo > hi) @intCast(@divFloor(lo - hi - step - 1, -step)) else 0;
        return .{ .start = lo, .len = len, .step = step };
    }
}

/// `a[i]`, `a[i, j]`, `a[1:3, :]`...: un escalar o una vista.
inline fn __zy_arr_get(a: anytype, idx: anytype) __ArrIndexRes(@TypeOf(a), @TypeOf(idx)) {
    const A = @TypeOf(a);
    const I = @TypeOf(idx);
    if (comptime A.ndim == __arr_DYN) return __arr_dyn_get(a, idx);
    const fs = @typeInfo(I).@"struct".fields;
    const n_new = comptime __arr_index_new(I);
    if (fs.len - n_new > A.ndim) {
        @compileError("IndexError: too many indices for array");
    }
    const M = A.ndim - (comptime __arr_index_drop(I)) + n_new;
    var off: isize = 0;
    var shape: [M]usize = undefined;
    var strides: [M]isize = undefined;
    var o: usize = 0;
    // (`d`: the axis of `a` a part indexes; a `None` indexes none.)
    comptime var d: usize = 0;
    inline for (fs) |f| {
        const comp = @field(idx, f.name);
        if (f.type == @TypeOf(null)) {
            shape[o] = 1;
            strides[o] = 0;
            o += 1;
        } else if (f.type == ArrSlice) {
            const sn = __arr_slice_norm(comp, a.shape[d]);
            off += sn.start * a.strides[d];
            shape[o] = sn.len;
            strides[o] = sn.step * a.strides[d];
            o += 1;
            d += 1;
        } else {
            const i = __arr_norm_index(comp, d, a.shape[d]);
            off += @as(isize, @intCast(i)) * a.strides[d];
            d += 1;
        }
    }
    inline for (fs.len - n_new..A.ndim) |dd| {
        shape[o] = a.shape[dd];
        strides[o] = a.strides[dd];
        o += 1;
    }
    if (M == 0) return __arr_py(__arr_px(a.data, off).*);
    // Un corte que queda vacío puede tener `off` fuera: no se lee nada.
    const base: [*]A.Elem = if (off >= 0) a.data + @as(usize, @intCast(off)) else a.data - @as(usize, @intCast(-off));
    return .{ .data = base, .shape = shape, .strides = strides };
}

/// `a[k]` with `k` an index known only when it runs (an array held as a
/// dynamic value): integers, slices, `None` and `...`, as the original
/// library reads them; always a view (of rank 0 when every axis is indexed,
/// so storing through it writes into `a`). Null: an index with arrays or
/// lists in it (advanced indexing).
fn __zy_arr_view_any(a0: anytype, k0: ZyAny) __zy_RErr!?ZyNd(@TypeOf(a0).Elem, __arr_DYN) {
    const a = __arr_to_dyn(a0);
    const k = k0.unview();
    const one = [1]ZyAny{k};
    const parts: []const ZyAny = if (k == .tuple) k.iterSlice() else &one;
    const vt_sl = __zy_obj_vt(ZySlice);
    const vt_ell = __zy_obj_vt(__ZyEllipsis);
    var n_ax: usize = 0;
    var ell = false;
    for (parts) |p0| {
        const p = p0.unview();
        if (p == .none) continue;
        if (p == .obj and p.obj.vt == vt_ell) {
            if (ell) return __zy_raise(__ZY_INDEX_ERROR, "an index can only have a single ellipsis ('...')");
            ell = true;
        } else if (p == .int or (p == .obj and p.obj.vt == vt_sl)) {
            n_ax += 1;
        } else return null;
    }
    if (n_ax > a.rank) return __zy_raise(__ZY_INDEX_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "too many indices for array: array is {d}-dimensional, but {d} were indexed", .{ a.rank, n_ax }) catch "IndexError");
    const base_d = __arr_DYN - a.rank;
    var d: usize = base_d;
    var off: isize = 0;
    var ks: [2 * __arr_DYN]usize = undefined;
    var kst: [2 * __arr_DYN]isize = undefined;
    var nk: usize = 0;
    for (parts) |p0| {
        const p = p0.unview();
        if (nk >= __arr_DYN and p != .int) return __zy_raise(__ZY_INDEX_ERROR, "number of dimensions must be within [0, 8]");
        if (p == .none) {
            ks[nk] = 1;
            kst[nk] = 0;
            nk += 1;
        } else if (p == .int) {
            const n: i64 = @intCast(a.shape[d]);
            var i = p.asI64();
            if (i < -n or i >= n) return __zy_raise(__ZY_INDEX_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "index {d} is out of bounds for axis {d} with size {d}", .{ i, d - base_d, n }) catch "IndexError");
            if (i < 0) i += n;
            off += @as(isize, @intCast(i)) * a.strides[d];
            d += 1;
        } else if (p.obj.vt == vt_sl) {
            const s: *ZySlice = @ptrCast(@alignCast(p.obj.ptr));
            const sn = __arr_slice_norm(.{ .lo = s.start, .hi = s.stop, .step = s.step }, a.shape[d]);
            off += sn.start * a.strides[d];
            ks[nk] = sn.len;
            kst[nk] = sn.step * a.strides[d];
            nk += 1;
            d += 1;
        } else {
            // `...`: every axis the index does not name.
            for (0..a.rank - n_ax) |_| {
                ks[nk] = a.shape[d];
                kst[nk] = a.strides[d];
                nk += 1;
                d += 1;
            }
        }
    }
    while (d < __arr_DYN) : (d += 1) {
        ks[nk] = a.shape[d];
        kst[nk] = a.strides[d];
        nk += 1;
    }
    if (nk > __arr_DYN) return __zy_raise(__ZY_INDEX_ERROR, "number of dimensions must be within [0, 8]");
    var out: ZyNd(@TypeOf(a0).Elem, __arr_DYN) = .{ .data = undefined, .shape = @splat(1), .strides = @splat(0), .rank = @intCast(nk) };
    for (0..nk) |q| {
        out.shape[__arr_DYN - nk + q] = ks[q];
        out.strides[__arr_DYN - nk + q] = kst[q];
    }
    out.data = if (off >= 0) a.data + @as(usize, @intCast(off)) else a.data - @as(usize, @intCast(-off));
    return out;
}

/// The elements an index with arrays in it names (`a[0, ix]`, `a[mask]`,
/// `a[ix, :, None]`) of an array held as a dynamic value, as the library's
/// advanced indexing: the index arrays (integers, or masks: the positions
/// of their true items) broadcast together, their axes where the first of
/// them is when they are next to each other, else in front; integers among
/// them broadcast as arrays of rank 0. The result's shape and the offset of
/// each of its elements (in `a.data`), in order.
const __ArrFancyAny = struct { shape: [__arr_DYN]usize, rank: usize, offs: []isize };
fn __arr_fancy_any(a: anytype, k0: ZyAny) __zy_RErr!__ArrFancyAny {
    const al = std.heap.c_allocator;
    const k = k0.unview();
    const one = [1]ZyAny{k};
    const raw: []const ZyAny = if (k == .tuple) k.iterSlice() else &one;
    const vt_sl = __zy_obj_vt(ZySlice);
    const vt_ell = __zy_obj_vt(__ZyEllipsis);
    // A part: an axis of `a` taken by an integer, a slice or an index array;
    // or a new axis.
    const Part = struct { kind: u8, ax: usize = 0, start: i64 = 0, step: i64 = 1, len: usize = 1, arr: ?ZyNd(i64, __arr_DYN) = null, i: i64 = 0 };
    var parts = std.ArrayListUnmanaged(Part).empty;
    defer parts.deinit(al);
    var any_arr = false;
    var n_ax: usize = 0;
    for (raw) |p0| {
        const p = p0.unview();
        if (p == .none or (p == .obj and (p.obj.vt == vt_sl or p.obj.vt == vt_ell))) {
            if (p != .none and p.obj.vt == vt_sl) n_ax += 1;
        } else if (p == .int or p == .boolean) {
            n_ax += 1;
        } else {
            any_arr = true;
            const is_mask = p == .obj and p.obj.vt.nd_list != null and blk: {
                const d = p.obj.vt.getattr(p.obj.ptr, "dtype") orelse break :blk false;
                break :blk d == .str and std.mem.eql(u8, d.str, "bool");
            };
            n_ax += if (is_mask) __zy_arr_from_any(bool, p).rank else 1;
        }
    }
    if (n_ax > a.rank) return __zy_raise(__ZY_INDEX_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "too many indices for array: array is {d}-dimensional, but {d} were indexed", .{ a.rank, n_ax }) catch "IndexError");
    const base_d = __arr_DYN - a.rank;
    var d: usize = base_d;
    for (raw) |p0| {
        const p = p0.unview();
        if (p == .none) {
            parts.append(al, .{ .kind = 'n' }) catch @panic("MemoryError");
        } else if (p == .obj and p.obj.vt == vt_ell) {
            for (0..a.rank - n_ax) |_| {
                parts.append(al, .{ .kind = 's', .ax = d, .len = a.shape[d] }) catch @panic("MemoryError");
                d += 1;
            }
        } else if (p == .obj and p.obj.vt == vt_sl) {
            const s: *ZySlice = @ptrCast(@alignCast(p.obj.ptr));
            const sn = __arr_slice_norm(.{ .lo = s.start, .hi = s.stop, .step = s.step }, a.shape[d]);
            parts.append(al, .{ .kind = 's', .ax = d, .start = sn.start, .step = sn.step, .len = sn.len }) catch @panic("MemoryError");
            d += 1;
        } else if (p == .int or p == .boolean) {
            const n: i64 = @intCast(a.shape[d]);
            var i = p.asI64();
            if (i < -n or i >= n) return __zy_raise(__ZY_INDEX_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "index {d} is out of bounds for axis {d} with size {d}", .{ i, d - base_d, n }) catch "IndexError");
            if (i < 0) i += n;
            // (Among index arrays, an integer is one of rank 0.)
            parts.append(al, .{ .kind = if (any_arr) 'a' else 'i', .ax = d, .i = i }) catch @panic("MemoryError");
            d += 1;
        } else {
            const is_mask = p == .obj and p.obj.vt.nd_list != null and blk: {
                const dt = p.obj.vt.getattr(p.obj.ptr, "dtype") orelse break :blk false;
                break :blk dt == .str and std.mem.eql(u8, dt.str, "bool");
            };
            if (is_mask) {
                // A mask of `m` axes: the positions of its true items, one
                // index array per axis.
                const m = __zy_arr_from_any(bool, p);
                const mr: usize = m.rank;
                var cnt: usize = 0;
                for (m.flat()) |x| cnt += @intFromBool(x);
                for (0..mr) |q| {
                    const md = __arr_DYN - mr + q;
                    if (m.shape[md] != a.shape[d + q]) return __zy_raise(__ZY_INDEX_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "boolean index did not match indexed array along axis {d}; size of axis is {d} but size of corresponding boolean axis is {d}", .{ d + q - base_d, a.shape[d + q], m.shape[md] }) catch "IndexError");
                    var shape: [__arr_DYN]usize = @splat(1);
                    shape[__arr_DYN - 1] = cnt;
                    var ix = ZyNd(i64, __arr_DYN).alloc(shape);
                    ix.rank = 1;
                    var w: usize = 0;
                    for (m.flat(), 0..) |x, flat_i| if (x) {
                        // The coordinate on axis `q` of item `flat_i`.
                        var rest = flat_i;
                        var c: usize = 0;
                        var qq: usize = mr;
                        while (qq > 0) {
                            qq -= 1;
                            const len = m.shape[__arr_DYN - mr + qq];
                            if (qq == q) c = rest % len;
                            rest /= len;
                        }
                        ix.data[w] = @intCast(c);
                        w += 1;
                    };
                    parts.append(al, .{ .kind = 'a', .ax = d + q, .arr = ix }) catch @panic("MemoryError");
                }
                d += mr;
            } else {
                const ix = __zy_arr_from_any(i64, p);
                const n: i64 = @intCast(a.shape[d]);
                for (ix.flat()) |*x| {
                    if (x.* < -n or x.* >= n) return __zy_raise(__ZY_INDEX_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "index {d} is out of bounds for axis {d} with size {d}", .{ x.*, d - base_d, n }) catch "IndexError");
                    if (x.* < 0) x.* += n;
                }
                parts.append(al, .{ .kind = 'a', .ax = d, .arr = ix }) catch @panic("MemoryError");
                d += 1;
            }
        }
    }
    // The axes no part names: whole.
    while (d < __arr_DYN) : (d += 1) parts.append(al, .{ .kind = 's', .ax = d, .len = a.shape[d] }) catch @panic("MemoryError");
    // The broadcast shape of the index arrays (right-aligned).
    var bshape: [__arr_DYN]usize = @splat(1);
    var brank: usize = 0;
    for (parts.items) |pt| if (pt.kind == 'a') if (pt.arr) |ix| {
        brank = @max(brank, ix.rank);
        for (0..ix.rank) |q| {
            const dd = __arr_DYN - ix.rank + q;
            const n = ix.shape[dd];
            if (bshape[dd] == 1) {
                bshape[dd] = n;
            } else if (n != 1 and n != bshape[dd]) return __zy_raise(__ZY_INDEX_ERROR, "shape mismatch: indexing arrays could not be broadcast together");
        }
    };
    // Where their axes go: at the first of them if they are next to each
    // other, else in front.
    var first: ?usize = null;
    var last: usize = 0;
    var n_adv: usize = 0;
    for (parts.items, 0..) |pt, pi| if (pt.kind == 'a') {
        if (first == null) first = pi;
        last = pi;
        n_adv += 1;
    };
    const together = first == null or last - first.? + 1 == n_adv;
    // The result's axes: (kind, part) in order; 'b' is the broadcast block.
    var oshape = std.ArrayListUnmanaged(usize).empty;
    defer oshape.deinit(al);
    var opart = std.ArrayListUnmanaged(isize).empty;
    defer opart.deinit(al);
    const put_b = struct {
        fn f(os: *std.ArrayListUnmanaged(usize), op: *std.ArrayListUnmanaged(isize), bs: [__arr_DYN]usize, br: usize) void {
            for (0..br) |q| {
                os.append(std.heap.c_allocator, bs[__arr_DYN - br + q]) catch @panic("MemoryError");
                op.append(std.heap.c_allocator, -1 - @as(isize, @intCast(q))) catch @panic("MemoryError");
            }
        }
    }.f;
    if (!together) put_b(&oshape, &opart, bshape, brank);
    for (parts.items, 0..) |pt, pi| switch (pt.kind) {
        's' => {
            oshape.append(al, pt.len) catch @panic("MemoryError");
            opart.append(al, @intCast(pi)) catch @panic("MemoryError");
        },
        'n' => {
            oshape.append(al, 1) catch @panic("MemoryError");
            opart.append(al, @intCast(pi)) catch @panic("MemoryError");
        },
        'a' => if (together and pi == first.?) put_b(&oshape, &opart, bshape, brank),
        else => {},
    };
    if (oshape.items.len > __arr_DYN) return __zy_raise(__ZY_INDEX_ERROR, "number of dimensions must be within [0, 8]");
    var total: usize = 1;
    for (oshape.items) |n| total *= n;
    const offs = al.alloc(isize, total) catch @panic("MemoryError");
    var idx: [2 * __arr_DYN]usize = @splat(0);
    var bidx: [__arr_DYN]usize = @splat(0);
    const orank = oshape.items.len;
    for (0..total) |r| {
        // The result's multi-index of item `r`.
        var rest = r;
        var q = orank;
        while (q > 0) {
            q -= 1;
            idx[q] = rest % oshape.items[q];
            rest /= oshape.items[q];
        }
        var off: isize = 0;
        for (0..orank) |oq| {
            const pr = opart.items[oq];
            if (pr < 0) {
                bidx[@intCast(-1 - pr)] = idx[oq];
                continue;
            }
            const pt = parts.items[@intCast(pr)];
            if (pt.kind == 's') off += (pt.start + @as(i64, @intCast(idx[oq])) * pt.step) * a.strides[pt.ax];
        }
        for (parts.items) |pt| switch (pt.kind) {
            'i' => off += pt.i * a.strides[pt.ax],
            'a' => if (pt.arr) |ix| {
                // Its item at the broadcast index (its axes right-aligned,
                // those of length 1 repeated).
                var io: usize = 0;
                for (0..ix.rank) |iq| {
                    const dd = __arr_DYN - ix.rank + iq;
                    const bq = brank - ix.rank + iq;
                    const c = if (ix.shape[dd] == 1) 0 else bidx[bq];
                    io = io * ix.shape[dd] + c;
                }
                off += ix.data[io] * a.strides[pt.ax];
            } else {
                off += pt.i * a.strides[pt.ax];
            },
            else => {},
        };
        offs[r] = off;
    }
    var shape: [__arr_DYN]usize = @splat(1);
    for (0..orank) |oq| shape[__arr_DYN - orank + oq] = oshape.items[oq];
    return .{ .shape = shape, .rank = orank, .offs = offs };
}
/// `a[k]` with arrays in the index `k`, `a` held as a dynamic value: a new
/// array (`__arr_fancy_any`).
fn __zy_arr_fancy_get_any(a0: anytype, k: ZyAny) __zy_RErr!ZyNd(@TypeOf(a0).Elem, __arr_DYN) {
    const a = __arr_to_dyn(a0);
    const f = try __arr_fancy_any(a, k);
    defer std.heap.c_allocator.free(f.offs);
    var out = ZyNd(@TypeOf(a0).Elem, __arr_DYN).alloc(f.shape);
    out.rank = @intCast(f.rank);
    for (f.offs, 0..) |off, r| out.data[r] = __arr_px(a.data, off).*;
    return out;
}
/// `a[k] = v` with arrays in the index `k`: `v` (broadcast to the shape the
/// index names) into each element named.
fn __zy_arr_fancy_set_any(a0: anytype, k: ZyAny, v0: ZyAny) __zy_RErr!void {
    const E = @TypeOf(a0).Elem;
    const a = __arr_to_dyn(a0);
    const f = try __arr_fancy_any(a, k);
    defer std.heap.c_allocator.free(f.offs);
    const v = v0.unview();
    if (v.isNumeric()) {
        const x: E = if (comptime @typeInfo(E) == .float) @floatCast(v.asF64()) else if (comptime E == bool) v.truthy() else @intCast(v.asI64());
        for (f.offs) |off| __arr_px(a.data, off).* = x;
        return;
    }
    const vals = __zy_arr_from_any(E, v);
    if (vals.rank > f.rank) return __zy_raise(__ZY_VALUE_ERROR, "shape mismatch: value array could not be broadcast to indexing result");
    for (0..vals.rank) |q| {
        const n = vals.shape[__arr_DYN - vals.rank + q];
        if (n != 1 and n != f.shape[__arr_DYN - vals.rank + q]) return __zy_raise(__ZY_VALUE_ERROR, "shape mismatch: value array could not be broadcast to indexing result");
    }
    for (f.offs, 0..) |off, r| {
        // The value's item for result item `r` (its axes right-aligned).
        var rest = r;
        var vi: usize = 0;
        var mul: usize = 1;
        var q: usize = f.rank;
        while (q > 0) {
            q -= 1;
            const dd = __arr_DYN - f.rank + q;
            const c = rest % f.shape[dd];
            rest /= f.shape[dd];
            if (f.rank - q <= vals.rank) {
                const vn = vals.shape[dd];
                vi += (if (vn == 1) 0 else c) * mul;
                mul *= vn;
            }
        }
        __arr_px(a.data, off).* = vals.data[vi];
    }
}

/// `a[idx]` con `a` de rango dinámico: siempre una vista (también con
/// todos los índices: un array de rango 0 que apunta al elemento, así
/// `a[i, j] = v` escribe en `a`).
fn __arr_dyn_get(a: anytype, idx: anytype) ZyNd(@TypeOf(a).Elem, __arr_DYN) {
    const fs = @typeInfo(@TypeOf(idx)).@"struct".fields;
    if (fs.len > a.rank) @panic("IndexError: too many indices for array");
    const base_d = __arr_DYN - a.rank;
    var off: isize = 0;
    var ks: [__arr_DYN]usize = undefined;
    var kst: [__arr_DYN]isize = undefined;
    var nk: usize = 0;
    inline for (fs, 0..) |f, j| {
        const d = base_d + j;
        const comp = @field(idx, f.name);
        if (f.type == ArrSlice) {
            const sn = __arr_slice_norm(comp, a.shape[d]);
            off += sn.start * a.strides[d];
            ks[nk] = sn.len;
            kst[nk] = sn.step * a.strides[d];
            nk += 1;
        } else {
            const i = __arr_norm_index(comp, j, a.shape[d]);
            off += @as(isize, @intCast(i)) * a.strides[d];
        }
    }
    var d = base_d + fs.len;
    while (d < __arr_DYN) : (d += 1) {
        ks[nk] = a.shape[d];
        kst[nk] = a.strides[d];
        nk += 1;
    }
    var out: ZyNd(@TypeOf(a).Elem, __arr_DYN) = .{ .data = undefined, .shape = @splat(1), .strides = @splat(0), .rank = @intCast(nk) };
    for (0..nk) |q| {
        out.shape[__arr_DYN - nk + q] = ks[q];
        out.strides[__arr_DYN - nk + q] = kst[q];
    }
    out.data = if (off >= 0) a.data + @as(usize, @intCast(off)) else a.data - @as(usize, @intCast(-off));
    return out;
}

/// `a.tolist()` de un array dinámico: listas anidadas tantas como su rango.
fn __arr_tolist_dyn(a: anytype) ZyAny {
    return __arr_tolist_dyn_rec(a, __arr_DYN - a.rank, 0);
}
fn __arr_tolist_dyn_rec(a: anytype, d: usize, off: isize) ZyAny {
    if (d == __arr_DYN) return ZyAny.from(__arr_py(__arr_px(a.data, off).*));
    var xs = ZyList(ZyAny).init();
    for (0..a.shape[d]) |i| xs.append(__arr_tolist_dyn_rec(a, d + 1, off + @as(isize, @intCast(i)) * a.strides[d]));
    return .{ .list = __zy_box_handle(xs) };
}

/// `n - 1` dimensiones (una reducción por eje); dinámico sigue dinámico.
fn __arr_less(comptime n: usize) usize {
    return if (n == __arr_DYN) __arr_DYN else n - 1;
}

/// Un resultado de rango fijo (o un escalar) como array dinámico.
fn __arr_as_dyn(comptime T: type, x: anytype) ZyNd(T, __arr_DYN) {
    if (comptime __arr_isNd(@TypeOf(x))) return __arr_to_dyn(x);
    // Un escalar: un array de rango 0 con ese elemento.
    var s = ZyNd(T, __arr_DYN).alloc(@splat(1));
    s.rank = 0;
    s.data[0] = __arr_cv(T, __arr_sc(x));
    return s;
}

/// `len(a)`: el largo del primer eje (el primero de verdad si es dinámico).
fn __zy_arr_len(a: anytype) ZyInt {
    if (comptime @TypeOf(a).ndim == __arr_DYN) {
        if (a.rank == 0) @panic("TypeError: len() of unsized object");
        return ZyInt.fromI64(@intCast(a.shape[__arr_DYN - a.rank]));
    }
    return ZyInt.fromI64(@intCast(a.shape[0]));
}

/// La forma capturable de `a[idx]` (dentro de un `try` que recoge
/// `IndexError`): comprueba los índices y lanza en vez de abortar.
fn __zy_arr_get_try(a: anytype, idx: anytype) __zy_RErr!__ArrIndexRes(@TypeOf(a), @TypeOf(idx)) {
    // (The parts that index an axis: a `None` adds one.)
    const nidx = comptime blk: {
        var k: usize = 0;
        for (@typeInfo(@TypeOf(idx)).@"struct".fields) |f| if (f.type != @TypeOf(null)) {
            k += 1;
        };
        break :blk k;
    };
    if (comptime @TypeOf(a).ndim == __arr_DYN) {
        // (Each `None` adds an axis: the ranks whose result fits.)
        const n_new = comptime @typeInfo(@TypeOf(idx)).@"struct".fields.len - nidx;
        inline for (nidx..__arr_DYN) |r| {
            if (comptime r + n_new <= __arr_DYN) {
                if (a.rank == r) return __arr_as_dyn(@TypeOf(a).Elem, try __zy_arr_get_try(__arr_dyn_view(r, a), idx));
            }
        }
        return __zy_raise(__ZY_INDEX_ERROR, "too many indices for array");
    }
    try __arr_index_check(a, idx);
    return __zy_arr_get(a, idx);
}

/// The IndexError of an integer part of `idx` out of `a`'s axis (`a` of a
/// fixed rank).
fn __arr_index_check(a: anytype, idx: anytype) __zy_RErr!void {
    comptime var d: usize = 0;
    inline for (@typeInfo(@TypeOf(idx)).@"struct".fields) |f| {
        if (f.type == @TypeOf(null)) continue;
        if (f.type != ArrSlice and comptime !__arr_isNd(f.type) and f.type != ZyAny) {
            const i = __arr_i(@field(idx, f.name));
            const n: i64 = @intCast(a.shape[d]);
            if (i < -n or i >= n) {
                var w = __ZyBuf{};
                w.print("index {d} is out of bounds for axis {d} with size {d}", .{ i, d, n });
                return __zy_raise(__ZY_INDEX_ERROR, __zy_str_dupe(w.bytes()));
            }
        }
        d += 1;
    }
}

/// `a[idx] = v` where a handler takes its IndexError (an integer out of its
/// axis) or its ValueError (a value that does not fit the view).
fn __zy_arr_set_try(a: anytype, idx: anytype, v: anytype) __zy_RErr!void {
    const I = @TypeOf(idx);
    // (A part of no fixed type, or of indices: `__zy_arr_set` decides.)
    if (comptime @typeInfo(I) == .@"struct" and @typeInfo(I).@"struct".is_tuple) {
        if (comptime __arr_any_part(I) != null) return __zy_arr_set(a, idx, v);
        inline for (@typeInfo(I).@"struct".fields) |f| if (comptime __arr_isNd(f.type)) return __zy_arr_set(a, idx, v);
    }
    if (comptime @TypeOf(a).ndim == __arr_DYN) {
        inline for (1..__arr_DYN) |r| {
            if (comptime r >= @typeInfo(I).@"struct".fields.len) {
                if (a.rank == r) return __zy_arr_set_try(__arr_dyn_view(r, a), idx, v);
            }
        }
        return __zy_raise(__ZY_INDEX_ERROR, "too many indices for array");
    }
    try __arr_index_check(a, idx);
    const view = __zy_arr_get(a, idx);
    if (comptime __arr_isNd(@TypeOf(view))) return __zy_arr_into_try(view, .{v}, __ArrId);
    return __zy_arr_set(a, idx, v);
}

/// `a[idx] = v`: un elemento, o una vista a la que se le asigna `v` con
/// broadcasting.
fn __zy_arr_set(a: anytype, idx: anytype, v: anytype) void {
    // A part of the index of no fixed type (`out[:, ix] = v` with `ix` read
    // from a dynamic value): by what it holds when it runs.
    if (comptime @typeInfo(@TypeOf(idx)) == .@"struct" and @typeInfo(@TypeOf(idx)).@"struct".is_tuple) {
        if (comptime __arr_any_part(@TypeOf(idx))) |k| {
            const p = idx[k].unview();
            switch (p) {
                .int, .boolean => return __zy_arr_set(a, __arr_ix_with(idx, k, p.asI64()), v),
                else => {},
            }
            if (p == .obj and p.obj.vt == __zy_obj_vt(ZySlice)) {
                const sl: *ZySlice = @ptrCast(@alignCast(p.obj.ptr));
                return __zy_arr_set(a, __arr_ix_with(idx, k, __arr_sl(sl.start, sl.stop, sl.step)), v);
            }
            // An array or a list: of integers, or a mask of one axis (its
            // positions).
            const is_mask = p == .obj and p.obj.vt.nd_list != null and blk: {
                const d = p.obj.vt.getattr(p.obj.ptr, "dtype") orelse break :blk false;
                break :blk d == .str and std.mem.eql(u8, d.str, "bool");
            };
            const ix = if (is_mask) __arr_to_dyn(__zy_arr_nonzero(__zy_arr_ravel(__zy_arr_from_any(bool, p)))[0]) else __zy_arr_from_any(i64, p);
            // (Indices: a store by them, as the static ones go.)
            return __zy_arr_fancy_set(a, __arr_ix_with(idx, k, ix), v);
        }
    }
    const view = __zy_arr_get(a, idx);
    const Vw = @TypeOf(view);
    if (comptime __arr_isNd(Vw)) {
        __zy_arr_into(view, .{v}, __ArrId);
    } else {
        const A = @TypeOf(a);
        // Recalcula la posición (el get devolvió el valor, no el sitio).
        var off: isize = 0;
        inline for (@typeInfo(@TypeOf(idx)).@"struct".fields, 0..) |f, d| {
            const i = __arr_norm_index(@field(idx, f.name), d, a.shape[d]);
            off += @as(isize, @intCast(i)) * a.strides[d];
        }
        // An array of one element where one goes (`vals[a] = f()`, f giving
        // a 1-element array): that element, as the original library takes it.
        if (comptime __arr_isNd(@TypeOf(v))) {
            if (__arr_size_of(v) != 1) @panic("ValueError: setting an array element with a sequence.");
            __arr_px(a.data, off).* = __arr_cv(A.Elem, __arr_first(v));
        } else __arr_px(a.data, off).* = __arr_cv(A.Elem, __arr_sc(v));
    }
}
/// The truth of an array (`if a:`, `bool(a)`): of one element, that
/// element's; of none or of more, the library's ValueError.
fn __zy_arr_truth_try(a: anytype) __zy_RErr!bool {
    const n = __arr_size_of(a);
    if (n != 1) return __zy_raise(__ZY_VALUE_ERROR, if (n == 0) "The truth value of an empty array is ambiguous. Use `array.size > 0` to check that an array is not empty." else "The truth value of an array with more than one element is ambiguous. Use a.any() or a.all()");
    return __arr_f(__arr_first(a)) != 0;
}
fn __arr_size_of(v: anytype) usize {
    var n: usize = 1;
    if (comptime @TypeOf(v).ndim == __arr_DYN) {
        for (v.shape[__arr_DYN - v.rank ..]) |d| n *= d;
    } else for (v.shape) |d| {
        n *= d;
    }
    return n;
}
/// `keepdims=True` on one axis: the reduced axis back, of length 1.
fn __zy_arr_keep_axis(comptime N: usize, r: anytype, axis_in: anytype) ZyNd(@TypeOf(r).Elem, N) {
    const E = @TypeOf(r).Elem;
    const d = __arr_to_dyn(r);
    const nr: usize = @as(usize, d.rank) + 1;
    var ax = __arr_i(axis_in);
    if (ax < 0) ax += @intCast(nr);
    if (ax < 0 or ax >= @as(i64, @intCast(nr))) @panic("AxisError: axis is out of bounds for array");
    var out: ZyNd(E, __arr_DYN) = .{ .data = d.data, .shape = @splat(1), .strides = @splat(0), .rank = @intCast(nr) };
    var k: usize = 0;
    for (0..nr) |j| {
        const o = __arr_DYN - nr + j;
        if (j == @as(usize, @intCast(ax))) continue;
        out.shape[o] = d.shape[__arr_DYN - d.rank + k];
        out.strides[o] = d.strides[__arr_DYN - d.rank + k];
        k += 1;
    }
    return __arr_nd_conv(ZyNd(E, N), out);
}
/// `keepdims=True` over the whole array: the value, with every axis of
/// length 1 (as many as `src` has).
fn __zy_arr_keep_all(comptime N: usize, v: anytype, src: anytype) ZyNd(__ArrElem(@TypeOf(v)), N) {
    const E = __ArrElem(@TypeOf(v));
    var out: ZyNd(E, __arr_DYN) = ZyNd(E, __arr_DYN).alloc(@splat(1));
    out.data[0] = __arr_sc(v);
    out.rank = if (comptime @TypeOf(src).ndim == __arr_DYN) src.rank else @TypeOf(src).ndim;
    return __arr_nd_conv(ZyNd(E, N), out);
}
/// `float(a)`: the element of an array of size 1.
fn __arr_only_f64(v: anytype) f64 {
    if (__arr_size_of(v) != 1) @panic("TypeError: only length-1 arrays can be converted to Python scalars");
    return __arr_f(v.data[0]);
}
fn __arr_first(v: anytype) @TypeOf(v).Elem {
    return v.data[0];
}

/// Advanced indexing: an index with arrays of integers among its parts
/// (`a[idx]`, `a[:, idx]`, `a[b, ids]`, `t[c0, c1]`), as the original
/// library does it: the integer parts broadcast together; their dimensions
/// go where the first of them is when they are next to each other, first
/// otherwise; slices and the axes not named keep theirs.
fn __arr_has_adv(comptime I: type) bool {
    inline for (@typeInfo(I).@"struct".fields) |f| if (comptime __arr_isNd(f.type)) return true;
    return false;
}
fn __arr_adv_nd(comptime I: type) usize {
    var k: usize = 0;
    for (@typeInfo(I).@"struct".fields) |f| if (__arr_isNd(f.type)) {
        k = @max(k, f.type.ndim);
    };
    return k;
}
/// A `None` among the parts of an advanced index (`m[i0, None]`): an axis
/// of length 1 inserted there in a view of the array, and a full slice in
/// its place in the index; the library takes it the same way (a `None`
/// separates the integer parts as a slice does).
fn __arr_nnull(comptime I: type) usize {
    return comptime blk: {
        var k: usize = 0;
        for (@typeInfo(I).@"struct".fields) |f| if (f.type == @TypeOf(null)) {
            k += 1;
        };
        break :blk k;
    };
}
/// The first part of an index of no fixed type (a `ZyAny`): its position.
fn __arr_any_part(comptime I: type) ?usize {
    return comptime blk: {
        for (@typeInfo(I).@"struct".fields, 0..) |f, k| if (f.type == ZyAny) break :blk k;
        break :blk null;
    };
}
/// The first part of an index that is an array of integers of a rank known
/// only when it runs (`b[:, ix]` with `ix` of such a rank): its position.
fn __arr_dyn_part(comptime I: type) ?usize {
    return comptime blk: {
        for (@typeInfo(I).@"struct".fields, 0..) |f, k| if (__arr_isNd(f.type) and f.type.ndim == __arr_DYN) break :blk k;
        break :blk null;
    };
}
/// The index with part `k` of type `T` instead (a view of that part at a
/// fixed rank).
fn __ArrIxWith(comptime I: type, comptime k: usize, comptime T: type) type {
    const fs = @typeInfo(I).@"struct".fields;
    var ts: [fs.len]type = undefined;
    for (fs, 0..) |f, i| ts[i] = if (i == k) T else f.type;
    return @Tuple(&ts);
}
fn __arr_ix_with(idx: anytype, comptime k: usize, part: anytype) __ArrIxWith(@TypeOf(idx), k, @TypeOf(part)) {
    var r: __ArrIxWith(@TypeOf(idx), k, @TypeOf(part)) = undefined;
    inline for (@typeInfo(@TypeOf(idx)).@"struct".fields, 0..) |f, i| {
        r[i] = if (comptime i == k) part else @field(idx, f.name);
    }
    return r;
}
fn __ArrNoNullIx(comptime I: type) type {
    const fs = @typeInfo(I).@"struct".fields;
    var ts: [fs.len]type = undefined;
    for (fs, 0..) |f, i| ts[i] = if (f.type == @TypeOf(null)) ArrSlice else f.type;
    return @Tuple(&ts);
}
fn __arr_no_null_ix(idx: anytype) __ArrNoNullIx(@TypeOf(idx)) {
    var r: __ArrNoNullIx(@TypeOf(idx)) = undefined;
    inline for (@typeInfo(@TypeOf(idx)).@"struct".fields, 0..) |f, i| {
        r[i] = if (comptime f.type == @TypeOf(null)) ArrSlice{ .lo = null, .hi = null, .step = null } else @field(idx, f.name);
    }
    return r;
}
fn __arr_newaxes(a: anytype, comptime I: type) ZyNd(@TypeOf(a).Elem, @TypeOf(a).ndim + __arr_nnull(I)) {
    const N = @TypeOf(a).ndim;
    var out: ZyNd(@TypeOf(a).Elem, N + __arr_nnull(I)) = .{ .data = a.data, .shape = undefined, .strides = undefined };
    comptime var d: usize = 0;
    comptime var o: usize = 0;
    inline for (@typeInfo(I).@"struct".fields) |f| {
        if (comptime f.type == @TypeOf(null)) {
            out.shape[o] = 1;
            out.strides[o] = 0;
        } else {
            out.shape[o] = a.shape[d];
            out.strides[o] = a.strides[d];
            d += 1;
        }
        o += 1;
    }
    inline for (d..N) |dd| {
        out.shape[o] = a.shape[dd];
        out.strides[o] = a.strides[dd];
        o += 1;
    }
    return out;
}
fn __ArrFancyRes(comptime A: type, comptime I: type) type {
    // (An array, or an index array, whose rank is known when it runs: the
    // result's too.)
    if (A.ndim == __arr_DYN or __arr_dyn_part(I) != null) return ZyNd(A.Elem, __arr_DYN);
    if (__arr_nnull(I) > 0) return __ArrFancyRes(ZyNd(A.Elem, A.ndim + __arr_nnull(I)), __ArrNoNullIx(I));
    const fs = @typeInfo(I).@"struct".fields;
    if (fs.len > A.ndim) @compileError("IndexError: too many indices for array");
    var nsl: usize = 0;
    for (fs) |f| if (f.type == ArrSlice) {
        nsl += 1;
    };
    return ZyNd(A.Elem, nsl + (A.ndim - fs.len) + __arr_adv_nd(I));
}

/// The offsets in `a` of the elements `a[idx]` names, in the result's
/// order, and the result's shape.
fn __arr_fancy_offsets(a: anytype, idx: anytype, comptime R: usize, shape_out: *[R]usize) []isize {
    const A = @TypeOf(a);
    const I = @TypeOf(idx);
    const fs = @typeInfo(I).@"struct".fields;
    const N = A.ndim;
    const K = comptime __arr_adv_nd(I);
    const info = comptime blk: {
        var first: ?usize = null;
        var last: usize = 0;
        var n: usize = 0;
        for (fs, 0..) |f, d| if (f.type != ArrSlice) {
            if (first == null) first = d;
            last = d;
            n += 1;
        };
        break :blk .{ .first = first orelse 0, .together = first != null and last - first.? + 1 == n };
    };
    // The shape the integer parts broadcast to.
    var bshape: [K]usize = @splat(1);
    inline for (fs) |f| if (comptime __arr_isNd(f.type)) {
        const p = @field(idx, f.name);
        const k = @TypeOf(p).ndim;
        inline for (0..k) |q| {
            const dv = p.shape[q];
            const bq = K - k + q;
            if (bshape[bq] == 1) {
                bshape[bq] = dv;
            } else if (dv != 1 and dv != bshape[bq]) @panic("IndexError: shape mismatch: indexing arrays could not be broadcast together");
        }
    };
    // The axes that slices (or nothing) index.
    var is_adv: [N]bool = @splat(false);
    var st0: [N]i64 = undefined;
    var stp: [N]i64 = undefined;
    var sln: [N]usize = undefined;
    inline for (0..N) |d| {
        if (d < fs.len) {
            const F = fs[d].type;
            if (F == ArrSlice) {
                const sn = __arr_slice_norm(@field(idx, fs[d].name), a.shape[d]);
                st0[d] = sn.start;
                stp[d] = sn.step;
                sln[d] = sn.len;
            } else is_adv[d] = true;
        } else {
            st0[d] = 0;
            stp[d] = 1;
            sln[d] = a.shape[d];
        }
    }
    // The result's dimensions: where each axis's coordinate is.
    var rpos: [N]usize = @splat(0);
    var adv_pos: usize = 0;
    var o: usize = 0;
    for (0..N) |d| {
        if ((info.together and d == info.first) or (!info.together and d == 0)) {
            adv_pos = o;
            for (0..K) |q| shape_out[o + q] = bshape[q];
            o += K;
        }
        if (is_adv[d]) continue;
        rpos[d] = o;
        shape_out[o] = sln[d];
        o += 1;
    }
    var total: usize = 1;
    for (shape_out.*) |x| total *= x;
    const offs = __zy_gc_atomic.alloc(isize, @max(total, 1)) catch @panic("MemoryError");
    var co: [R]usize = @splat(0);
    for (0..total) |r| {
        var off: isize = 0;
        for (0..N) |d| if (!is_adv[d]) {
            off += (st0[d] + @as(i64, @intCast(co[rpos[d]])) * stp[d]) * a.strides[d];
        };
        inline for (fs, 0..) |f, d| if (comptime f.type != ArrSlice) {
            const p = @field(idx, f.name);
            const v: i64 = if (comptime __arr_isNd(f.type)) iv: {
                const k = @TypeOf(p).ndim;
                var eo: isize = 0;
                inline for (0..k) |q| {
                    const c = if (p.shape[q] == 1) 0 else co[adv_pos + K - k + q];
                    eo += @as(isize, @intCast(c)) * p.strides[q];
                }
                break :iv __arr_i(__arr_px(p.data, eo).*);
            } else __arr_i(p);
            off += @as(isize, @intCast(__arr_norm_index(v, d, a.shape[d]))) * a.strides[d];
        };
        offs[r] = off;
        // The next coordinates (the last dimension fastest).
        var q: usize = R;
        while (q > 0) {
            q -= 1;
            co[q] += 1;
            if (co[q] < shape_out[q]) break;
            co[q] = 0;
        }
    }
    return offs[0..total];
}

/// `a[idx]` with integer arrays in the index: a new array.
fn __zy_arr_fancy_get(a: anytype, idx: anytype) __ArrFancyRes(@TypeOf(a), @TypeOf(idx)) {
    // An index array of a rank known when it runs: at its rank.
    if (comptime __arr_dyn_part(@TypeOf(idx))) |k| {
        const p = idx[k];
        inline for (1..__arr_DYN) |r| {
            const I2 = __ArrIxWith(@TypeOf(idx), k, ZyNd(@TypeOf(p).Elem, r));
            if (comptime @TypeOf(a).ndim == __arr_DYN or __ArrFancyRes(@TypeOf(a), I2).ndim <= __arr_DYN) {
                if (p.rank == r) return __arr_to_dyn(__zy_arr_fancy_get(a, __arr_ix_with(idx, k, __arr_dyn_view(r, p))));
            }
        }
        @panic("IndexError: too many indices for array");
    }
    if (comptime @TypeOf(a).ndim == __arr_DYN) {
        // At the array's rank when it runs.
        const nf = comptime @typeInfo(@TypeOf(idx)).@"struct".fields.len - __arr_nnull(@TypeOf(idx));
        inline for (1..__arr_DYN) |r| {
            if (comptime r >= nf and __ArrFancyRes(ZyNd(@TypeOf(a).Elem, r), @TypeOf(idx)).ndim < __arr_DYN) {
                if (a.rank == r) return __arr_to_dyn(__zy_arr_fancy_get(__arr_dyn_view(r, a), idx));
            }
        }
        @panic("IndexError: too many indices for array");
    }
    if (comptime __arr_nnull(@TypeOf(idx)) > 0) return __zy_arr_fancy_get(__arr_newaxes(a, @TypeOf(idx)), __arr_no_null_ix(idx));
    const Res = __ArrFancyRes(@TypeOf(a), @TypeOf(idx));
    var shape: [Res.ndim]usize = undefined;
    const offs = __arr_fancy_offsets(a, idx, Res.ndim, &shape);
    const out = Res.alloc(shape);
    for (offs, 0..) |off, r| out.data[r] = __arr_px(a.data, off).*;
    return out;
}

/// `a[idx] = v` with integer arrays in the index: `v` (a value, or an
/// array that broadcasts to the indexed shape) into each element named.
fn __zy_arr_fancy_set(a: anytype, idx: anytype, v: anytype) void {
    // A value of any type: an array of the rank it has (0: a number).
    if (comptime @TypeOf(v) == ZyAny) return __zy_arr_fancy_set(a, idx, __zy_arr_from_any(@TypeOf(a).Elem, v));
    if (comptime __arr_dyn_part(@TypeOf(idx))) |k| {
        const p = idx[k];
        inline for (1..__arr_DYN) |r| {
            const I2 = __ArrIxWith(@TypeOf(idx), k, ZyNd(@TypeOf(p).Elem, r));
            if (comptime @TypeOf(a).ndim == __arr_DYN or __ArrFancyRes(@TypeOf(a), I2).ndim <= __arr_DYN) {
                if (p.rank == r) return __zy_arr_fancy_set(a, __arr_ix_with(idx, k, __arr_dyn_view(r, p)), v);
            }
        }
        @panic("IndexError: too many indices for array");
    }
    if (comptime @TypeOf(a).ndim == __arr_DYN) {
        // At the array's rank when it runs (a view: same elements).
        const nf = comptime @typeInfo(@TypeOf(idx)).@"struct".fields.len - __arr_nnull(@TypeOf(idx));
        inline for (1..__arr_DYN) |r| {
            if (comptime r >= nf and __ArrFancyRes(ZyNd(@TypeOf(a).Elem, r), @TypeOf(idx)).ndim < __arr_DYN) {
                if (a.rank == r) return __zy_arr_fancy_set(__arr_dyn_view(r, a), idx, v);
            }
        }
        @panic("IndexError: too many indices for array");
    }
    if (comptime __arr_nnull(@TypeOf(idx)) > 0) return __zy_arr_fancy_set(__arr_newaxes(a, @TypeOf(idx)), __arr_no_null_ix(idx), v);
    // A value of any rank: at its rank when it runs (a view).
    if (comptime __arr_isNd(@TypeOf(v)) and @TypeOf(v).ndim == __arr_DYN) {
        inline for (0..__arr_DYN) |r| {
            if (v.rank == r) return __zy_arr_fancy_set(a, idx, __arr_dyn_view(r, v));
        }
        @panic("ValueError: could not broadcast input array into the indexed shape");
    }
    const A = @TypeOf(a);
    const Res = __ArrFancyRes(A, @TypeOf(idx));
    const R = Res.ndim;
    var shape: [R]usize = undefined;
    const offs = __arr_fancy_offsets(a, idx, R, &shape);
    const V = @TypeOf(v);
    if (comptime !__arr_isNd(V)) {
        const x = __arr_cv(A.Elem, __arr_sc(v));
        for (offs) |off| __arr_px(a.data, off).* = x;
        return;
    }
    const k = V.ndim;
    if (k > R) @panic("ValueError: could not broadcast input array into the indexed shape");
    inline for (0..k) |q| {
        if (v.shape[q] != 1 and v.shape[q] != shape[R - k + q]) @panic("ValueError: shape mismatch: value array could not be broadcast to indexing result");
    }
    var co: [R]usize = @splat(0);
    for (offs) |off| {
        var eo: isize = 0;
        inline for (0..k) |q| {
            const c = if (v.shape[q] == 1) 0 else co[R - k + q];
            eo += @as(isize, @intCast(c)) * v.strides[q];
        }
        __arr_px(a.data, off).* = __arr_cv(A.Elem, __arr_px(v.data, eo).*);
        var q: usize = R;
        while (q > 0) {
            q -= 1;
            co[q] += 1;
            if (co[q] < shape[q]) break;
            co[q] = 0;
        }
    }
}

/// `a[mascara]`: los elementos donde la máscara es True, en un vector.
fn __zy_arr_mask_get(a: anytype, m: anytype) ZyNd(@TypeOf(a).Elem, 1) {
    // (An array or a mask of a rank known when it runs: at that rank.)
    if (comptime @TypeOf(a).ndim == __arr_DYN) {
        // (A mask of a fixed rank: the array at that rank.)
        inline for (1..__arr_DYN) |r| {
            if (comptime @TypeOf(m).ndim == __arr_DYN or @TypeOf(m).ndim == r) {
                if (a.rank == r) return __zy_arr_mask_get(__arr_dyn_view(r, a), m);
            }
        }
        @panic("IndexError: too many indices for array: array is 0-dimensional, but 1 were indexed");
    }
    if (comptime @TypeOf(m).ndim == __arr_DYN) {
        // (The array is of a fixed rank here: the mask at that rank.)
        inline for (1..__arr_DYN) |r| {
            if (comptime @TypeOf(a).ndim == r) {
                if (m.rank == r) return __zy_arr_mask_get(a, __arr_dyn_view(r, m));
            }
        }
        @panic("IndexError: boolean index did not match indexed array");
    }
    const A = @TypeOf(a);
    __arr_mask_check(a, m);
    const cnt: usize = @intCast(__arr_reduce_shape(.count, bool, @TypeOf(m).ndim, .{m}, m.shape, __ArrId));
    const out = ZyNd(A.Elem, 1).alloc(.{cnt});
    const Sink = struct {
        o: [*]A.Elem,
        i: usize = 0,
        inline fn put(s: *@This(), args: anytype) void {
            if (args[1]) {
                s.o[s.i] = args[0];
                s.i += 1;
            }
        }
    };
    var sink = Sink{ .o = out.data };
    __arr_walk(A.ndim, .{ a, m }, a.shape, &sink);
    return out;
}

/// `a[mascara] = v`.
fn __zy_arr_mask_set(a: anytype, m: anytype, v: anytype) void {
    // A value of any type: an array of the rank it has; a number (rank 0)
    // goes into every place the mask takes.
    if (comptime @TypeOf(v) == ZyAny) {
        const x = __zy_arr_from_any(@TypeOf(a).Elem, v);
        return if (x.rank == 0) __zy_arr_mask_set(a, m, x.data[0]) else __zy_arr_mask_set(a, m, x);
    }
    // (An array or a mask of a rank known when it runs: at that rank.)
    if (comptime @TypeOf(a).ndim == __arr_DYN) {
        // (A mask of a fixed rank: the array at that rank.)
        inline for (1..__arr_DYN) |r| {
            if (comptime @TypeOf(m).ndim == __arr_DYN or @TypeOf(m).ndim == r) {
                if (a.rank == r) return __zy_arr_mask_set(__arr_dyn_view(r, a), m, v);
            }
        }
        @panic("IndexError: too many indices for array: array is 0-dimensional, but 1 were indexed");
    }
    if (comptime @TypeOf(m).ndim == __arr_DYN) {
        // (The array is of a fixed rank here: the mask at that rank.)
        inline for (1..__arr_DYN) |r| {
            if (comptime @TypeOf(a).ndim == r) {
                if (m.rank == r) return __zy_arr_mask_set(a, __arr_dyn_view(r, m), v);
            }
        }
        @panic("IndexError: boolean index did not match indexed array");
    }
    const A = @TypeOf(a);
    __arr_mask_check(a, m);
    const V = @TypeOf(v);
    const is_arr = comptime __arr_isNd(V);
    const src = if (is_arr) v.contiguous() else {};
    const x = if (is_arr) {} else __arr_cv(A.Elem, __arr_sc(v));
    var i: usize = 0;
    var idx: [A.ndim]usize = .{0} ** A.ndim;
    const n = a.size();
    var k: usize = 0;
    while (k < n) : (k += 1) {
        if (m.at(idx).*) {
            if (is_arr) {
                if (i >= src.size()) @panic("ValueError: boolean array indexing assignment cannot assign values to the mask's True entries");
                a.at(idx).* = __arr_cv(A.Elem, src.data[i]);
                i += 1;
            } else a.at(idx).* = x;
        }
        var d: usize = A.ndim;
        while (d > 0) {
            d -= 1;
            idx[d] += 1;
            if (idx[d] < a.shape[d]) break;
            idx[d] = 0;
        }
    }
}

fn __arr_mask_check(a: anytype, m: anytype) void {
    const A = @TypeOf(a);
    const M = @TypeOf(m);
    if (A.ndim != M.ndim or !std.mem.eql(usize, &a.shape, &m.shape)) {
        var w = __ZyBuf{};
        w.print("IndexError: boolean index did not match indexed array; dimension is {d} but corresponding boolean dimension is {d}", .{ a.shape[0], m.shape[0] });
        @panic(__zy_str_dupe(w.bytes()));
    }
}

/// `a[indices]` con un array de enteros: toma esas filas.
fn __zy_arr_take(a: anytype, ix: anytype) ZyNd(@TypeOf(a).Elem, @TypeOf(a).ndim) {
    const A = @TypeOf(a);
    const src = ix.contiguous();
    const n = src.size();
    // Of any rank: its rows, one per index, stacked (`math.asarray`).
    if (comptime A.ndim == __arr_DYN) {
        var xs = ZyList(ZyAny).init();
        for (0..n) |k| {
            const i = __arr_norm_index(src.data[k], 0, __arr_dim0(a));
            xs.append(ZyAny.from(__zy_arr_get(a, .{@as(i64, @intCast(i))})));
        }
        return __zy_arr_from_any(A.Elem, ZyAny.from(xs));
    }
    var shape = a.shape;
    shape[0] = n;
    const out = ZyNd(A.Elem, A.ndim).alloc(shape);
    var row: usize = 1;
    inline for (1..A.ndim) |d| row *= a.shape[d];
    for (0..n) |k| {
        const i = __arr_norm_index(src.data[k], 0, a.shape[0]);
        const rv = __zy_arr_get(a, .{@as(i64, @intCast(i))});
        if (A.ndim == 1) {
            out.data[k] = __arr_cv(A.Elem, __arr_sc(rv));
        } else {
            const dst = ZyNd(A.Elem, A.ndim - 1){ .data = out.data + k * row, .shape = shape[1..].*, .strides = __arr_cstrides(A.ndim - 1, shape[1..].*) };
            __zy_arr_into(dst, .{rv}, __ArrId);
        }
    }
    return out;
}

// ── Álgebra ────────────────────────────────────────────────────────

fn __ArrMatRes(comptime A: type, comptime B: type) type {
    const T = __ArrPromote(A.Elem, B.Elem);
    if (A.ndim == __arr_DYN or B.ndim == __arr_DYN) return ZyNd(T, __arr_DYN);
    if (A.ndim == 1 and B.ndim == 1) return __ArrPy(T);
    if (A.ndim == 1 or B.ndim == 1) return ZyNd(T, 1);
    return ZyNd(T, 2);
}

fn __arr_matmul_error(a_shape: []const usize, b_shape: []const usize) noreturn {
    var w = __ZyBuf{};
    w.writeAll("ValueError: matmul: Input operand 1 has a mismatch in its core dimension 0, with gufunc signature (n?,k),(k,m?)->(n?,m?) (size ");
    w.print("{d} is different from {d})", .{ b_shape[0], a_shape[a_shape.len - 1] });
    @panic(__zy_str_dupe(w.bytes()));
}

/// `a @ b`, `math.dot(a, b)`.
fn __zy_arr_matmul(a_in: anytype, b_in: anytype) __ArrMatRes(@TypeOf(a_in), @TypeOf(b_in)) {
    const A = @TypeOf(a_in);
    const B = @TypeOf(b_in);
    const T = __ArrPromote(A.Elem, B.Elem);
    // Rango dinámico: vectores o matrices vistos con su rango real.
    if (comptime A.ndim == __arr_DYN) {
        inline for (1..3) |r| {
            if (a_in.rank == r) return __arr_as_dyn(T, __zy_arr_matmul(__arr_dyn_view(r, a_in), b_in));
        }
        @panic("ValueError: matmul: only vectors and matrices are supported");
    }
    if (comptime B.ndim == __arr_DYN) {
        inline for (1..3) |r| {
            if (b_in.rank == r) return __arr_as_dyn(T, __zy_arr_matmul(a_in, __arr_dyn_view(r, b_in)));
        }
        @panic("ValueError: matmul: only vectors and matrices are supported");
    }
    // Dos matrices float32 contiguas y grandes: en la GPU si la hay
    // (rt_gpu.zig, núcleo gpu/matmul.comp).
    if (comptime A.Elem == f32 and B.Elem == f32 and A.ndim == 2 and B.ndim == 2) {
        if (a_in.contig() and b_in.contig() and a_in.shape[1] == b_in.shape[0]) {
            const out = __zy_arr_empty(f32, 2, .{ a_in.shape[0], b_in.shape[1] });
            if (__zy_gpu_matmul(a_in.data, b_in.data, out.data, a_in.shape[0], b_in.shape[1], a_in.shape[1])) return out;
        }
    }
    // float32 se acumula en f64 (el GEMM es de doubles); los enteros en i64.
    const Acc = if (__arr_isF(T)) f64 else i64;
    // El GEMM acepta cualquier paso; el bucle de enteros quiere datos contiguos.
    const a = if (Acc == f64) __arr_as(Acc, a_in) else __arr_as(Acc, a_in).contiguous();
    const b = if (Acc == f64) __arr_as(Acc, b_in) else __arr_as(Acc, b_in).contiguous();
    if (A.ndim == 1 and B.ndim == 1) {
        if (a.shape[0] != b.shape[0]) {
            var w = __ZyBuf{};
            w.print("ValueError: shapes ({d},) and ({d},) not aligned: {d} (dim 0) != {d} (dim 0)", .{ a.shape[0], b.shape[0], a.shape[0], b.shape[0] });
            @panic(__zy_str_dupe(w.bytes()));
        }
        const s = __arr_reduce_shape(.sum, Acc, 1, .{ a, b }, a.shape, __ArrMulK);
        return __arr_py(__arr_cv(T, s));
    }
    // Todo como matrices: un vector a la izquierda es una fila, a la
    // derecha una columna.
    const n: usize = if (A.ndim == 1) 1 else a.shape[0];
    const k: usize = a.shape[A.ndim - 1];
    const kb: usize = b.shape[0];
    const m: usize = if (B.ndim == 1) 1 else b.shape[1];
    if (k != kb) __arr_matmul_error(&a.shape, &b.shape);
    // El GEMM escribe todo C en su primera pasada: no hace falta ponerlo a cero
    // (salvo con k = 0, donde no hay pasada).
    const out = if (Acc == f64 and k > 0) __zy_arr_empty(Acc, 2, .{ n, m }) else __zy_arr_zeros(Acc, 2, .{ n, m });
    const o = out.data;
    if (Acc == f64) {
        // El producto de floats con el GEMM por bloques (arr_kernels.zig).
        const as0: isize = if (A.ndim == 1) 0 else a.strides[0];
        const as1: isize = a.strides[A.ndim - 1];
        const bs0: isize = b.strides[0];
        const bs1: isize = if (B.ndim == 1) 1 else b.strides[1];
        __arr_gemm(n, m, k, a.data, as0, as1, b.data, bs0, bs1, o, m);
        if (A.ndim == 1) return __arr_as(T, ZyNd(f64, 1){ .data = o, .shape = .{m}, .strides = .{1} });
        if (B.ndim == 1) return __arr_as(T, ZyNd(f64, 1){ .data = o, .shape = .{n}, .strides = .{1} });
        return __arr_as(T, out);
    }
    // i-k-j: la fila de `b` y la del resultado se recorren seguidas, y el
    // bucle interior se vectoriza.
    const bs0: usize = @intCast(b.strides[0]);
    const bs1: usize = if (B.ndim == 1) 1 else @intCast(b.strides[1]);
    const as0: usize = if (A.ndim == 1) 0 else @intCast(a.strides[0]);
    const as1: usize = @intCast(a.strides[A.ndim - 1]);
    const bd = b.data;
    const ad = a.data;
    const KB = 256;
    var kk: usize = 0;
    while (kk < k) : (kk += KB) {
        const kend = @min(kk + KB, k);
        for (0..n) |i| {
            const orow = o + i * m;
            for (kk..kend) |p| {
                const av = ad[i * as0 + p * as1];
                const brow = bd + p * bs0;
                if (bs1 == 1) {
                    for (0..m) |j| orow[j] = if (Acc == f64) orow[j] + av * brow[j] else orow[j] +% av *% brow[j];
                } else {
                    for (0..m) |j| orow[j] = if (Acc == f64) orow[j] + av * brow[j * bs1] else orow[j] +% av *% brow[j * bs1];
                }
            }
        }
    }
    const R = __ArrMatRes(A, B);
    if (A.ndim == 1) return __arr_as(T, ZyNd(Acc, 1){ .data = o, .shape = .{m}, .strides = .{1} });
    if (B.ndim == 1) return __arr_as(T, ZyNd(Acc, 1){ .data = o, .shape = .{n}, .strides = .{1} });
    _ = R;
    return __arr_as(T, out);
}

/// x·y (con desbordamiento circular en enteros).
const __ArrMulK = struct {
    pub const vec = true;
    pub fn F(comptime L: usize) type {
        _ = L;
        return struct {
            inline fn f(x: anytype, y: @TypeOf(x)) @TypeOf(x) {
                return __arr_mul(x, y);
            }
        };
    }
};
/// x² como float.
const __ArrSqK = struct {
    pub const vec = true;
    pub fn F(comptime L: usize) type {
        _ = L;
        return struct {
            inline fn f(x: anytype) __ArrSame(@TypeOf(x), f64) {
                const v = __arr_cv(f64, x);
                return v * v;
            }
        };
    }
};

/// `math.linalg.norm(a)`: la norma de Frobenius / euclídea.
fn __zy_arr_norm(a: anytype) f64 {
    return @sqrt(__arr_reduce_shape(.sum, f64, @TypeOf(a).ndim, .{a}, a.shape, __ArrSqK));
}

/// Descomposición LU con pivoteo parcial (en una copia). Devuelve el signo
/// de la permutación, o 0 si la matriz es singular.
fn __arr_lu(m: ZyNd(f64, 2), piv: []usize) f64 {
    const n = m.shape[0];
    var sign: f64 = 1;
    for (0..n) |i| piv[i] = i;
    for (0..n) |c| {
        var best = c;
        var bv = @abs(m.data[c * n + c]);
        for (c + 1..n) |r| {
            const v = @abs(m.data[r * n + c]);
            if (v > bv) {
                bv = v;
                best = r;
            }
        }
        if (bv == 0) return 0;
        if (best != c) {
            for (0..n) |j| std.mem.swap(f64, &m.data[c * n + j], &m.data[best * n + j]);
            std.mem.swap(usize, &piv[c], &piv[best]);
            sign = -sign;
        }
        const d = m.data[c * n + c];
        for (c + 1..n) |r| {
            const fct = m.data[r * n + c] / d;
            m.data[r * n + c] = fct;
            if (fct != 0) for (c + 1..n) |j| {
                m.data[r * n + j] -= fct * m.data[c * n + j];
            };
        }
    }
    return sign;
}

fn __arr_square(a: anytype) ZyNd(f64, 2) {
    if (a.shape[0] != a.shape[1]) @panic("LinAlgError: Last 2 dimensions of the array must be square");
    return __zy_arr_astype(f64, a);
}

fn __zy_arr_det(a: anytype) f64 {
    const m = __arr_square(a);
    const n = m.shape[0];
    const piv = __zy_heap.alloc(usize, @max(n, 1)) catch @panic("MemoryError");
    defer __zy_heap.free(piv);
    const sign = __arr_lu(m, piv);
    if (sign == 0) return 0;
    var d: f64 = sign;
    for (0..n) |i| d *= m.data[i * n + i];
    return d;
}

/// Resuelve `a x = b` (b un vector o una matriz).
fn __zy_arr_solve(a: anytype, b: anytype) ZyNd(f64, @TypeOf(b).ndim) {
    const m = __arr_square(a);
    const n = m.shape[0];
    const piv = __zy_heap.alloc(usize, @max(n, 1)) catch @panic("MemoryError");
    defer __zy_heap.free(piv);
    if (__arr_lu(m, piv) == 0) @panic("LinAlgError: Singular matrix");
    const B = @TypeOf(b);
    const cols: usize = if (B.ndim == 1) 1 else b.shape[1];
    if (b.shape[0] != n) @panic("ValueError: solve: Input operand 1 has a mismatch in its core dimension 0");
    const src = __zy_arr_astype(f64, b);
    const out = ZyNd(f64, B.ndim).alloc(b.shape);
    for (0..cols) |c| {
        // Permuta, luego sustitución hacia delante y hacia atrás.
        for (0..n) |i| out.data[i * cols + c] = src.data[piv[i] * cols + c];
        for (0..n) |i| {
            var s = out.data[i * cols + c];
            for (0..i) |j| s -= m.data[i * n + j] * out.data[j * cols + c];
            out.data[i * cols + c] = s;
        }
        var i: usize = n;
        while (i > 0) {
            i -= 1;
            var s = out.data[i * cols + c];
            for (i + 1..n) |j| s -= m.data[i * n + j] * out.data[j * cols + c];
            out.data[i * cols + c] = s / m.data[i * n + i];
        }
    }
    return out;
}

fn __zy_arr_inv(a: anytype) ZyNd(f64, 2) {
    const n = a.shape[0];
    return __zy_arr_solve(a, __zy_arr_eye(f64, n, null, 0));
}

// ── Orden y otras ──────────────────────────────────────────────────

fn __arr_lt(comptime T: type) fn (void, T, T) bool {
    return struct {
        fn lt(_: void, x: T, y: T) bool {
            if (comptime __arr_isF(T)) {
                // NaN al final.
                if (y != y) return x == x;
                return x < y;
            }
            if (T == bool) return !x and y;
            return x < y;
        }
    }.lt;
}

/// `math.sort(a)`: una copia ordenada a lo largo del último eje.
fn __zy_arr_sort(a: anytype) @TypeOf(a) {
    const A = @TypeOf(a);
    const out = __arr_copy(a);
    const n = a.shape[A.ndim - 1];
    if (n == 0) return out;
    const rows = out.size() / n;
    for (0..rows) |r| std.sort.pdq(A.Elem, out.data[r * n .. (r + 1) * n], {}, __arr_lt(A.Elem));
    return out;
}
fn __zy_arr_sort_inplace(a: anytype) void {
    const s = __zy_arr_sort(a);
    __zy_arr_into(a, .{s}, __ArrId);
}

/// `math.argsort(a, axis)`: en cada línea del eje, las posiciones que la
/// ordenan; estable (las iguales, en su orden).
fn __zy_arr_argsort(a: anytype, axis_in: anytype) ZyNd(i64, @TypeOf(a).ndim) {
    const A = @TypeOf(a);
    const N = A.ndim;
    const k = if (comptime N == __arr_DYN) __arr_DYN - a.rank + __arr_axis_n(a.rank, axis_in) else __arr_axis(N, axis_in);
    var out = ZyNd(i64, N).alloc(a.shape);
    if (comptime N == __arr_DYN) out.rank = a.rank;
    if (out.size() == 0) return out;
    const n = a.shape[k];
    const line = __zy_heap.alloc(i64, n) catch @panic("MemoryError");
    defer __zy_heap.free(line);
    const Ctx = struct {
        data: [*]A.Elem,
        base: isize,
        step: isize,
        fn lt(c: @This(), x: i64, y: i64) bool {
            return __arr_lt(A.Elem)({}, __arr_px(c.data, c.base + x * c.step).*, __arr_px(c.data, c.base + y * c.step).*);
        }
    };
    // Cada línea: las posiciones con la coordenada del eje en 0.
    var idx: [N]usize = @splat(0);
    while (true) {
        var ao: isize = 0;
        var oo: isize = 0;
        inline for (0..N) |d| {
            ao += @as(isize, @intCast(idx[d])) * a.strides[d];
            oo += @as(isize, @intCast(idx[d])) * out.strides[d];
        }
        for (line, 0..) |*t, i| t.* = @intCast(i);
        std.sort.block(i64, line, Ctx{ .data = a.data, .base = ao, .step = a.strides[k] }, Ctx.lt);
        for (line, 0..) |t, i| __arr_px(out.data, oo + @as(isize, @intCast(i)) * out.strides[k]).* = t;
        // La siguiente línea (el eje `k` no avanza).
        var d: usize = N;
        while (d > 0) {
            d -= 1;
            if (d == k) continue;
            idx[d] += 1;
            if (idx[d] < a.shape[d]) break;
            idx[d] = 0;
        } else return out;
    }
}

/// `math.concatenate((a, b))` of parts of no fixed type (arrays, lists of
/// numbers): of the dtype they give together (integers, int64; any float,
/// float64; only booleans, bool), as the library promotes them.
fn __zy_arr_concat_any(parts: anytype, axis: anytype) ZyAny {
    var kind: u8 = 0; // 0 bool, 1 int, 2 float
    inline for (parts) |p0| {
        const p = p0.unview();
        if (p == .obj and p.obj.vt.nd_list != null) {
            const d = p.obj.vt.getattr(p.obj.ptr, "dtype") orelse ZyAny.from("float64");
            const dn: []const u8 = if (d == .str) d.str else "float64";
            if (std.mem.startsWith(u8, dn, "float")) kind = 2 else if (!std.mem.eql(u8, dn, "bool") and kind < 1) kind = 1;
        } else __arr_any_kind(p, &kind);
    }
    return switch (kind) {
        0 => ZyAny.from(__arr_concat_as(bool, parts, axis)),
        1 => ZyAny.from(__arr_concat_as(i64, parts, axis)),
        else => ZyAny.from(__arr_concat_as(f64, parts, axis)),
    };
}
/// The widest kind of number in a value (0 bool, 1 int, 2 float).
fn __arr_any_kind(v0: ZyAny, kind: *u8) void {
    const v = __arr_any_lists(v0).unview();
    switch (v) {
        .float => kind.* = 2,
        .int => if (kind.* < 1) {
            kind.* = 1;
        },
        .list, .tuple => for (v.iterSlice()) |x| __arr_any_kind(x, kind),
        else => {},
    }
}
fn __arr_concat_as(comptime T: type, parts: anytype, axis: anytype) ZyNd(T, __arr_DYN) {
    var xs: std.meta.Tuple(&([_]type{ZyNd(T, __arr_DYN)} ** parts.len)) = undefined;
    inline for (parts, 0..) |p, i| xs[i] = __zy_arr_from_any(T, p);
    return __zy_arr_concatenate(xs, axis);
}
fn __zy_arr_concatenate(xs: anytype, axis_in: anytype) __ArrSeqElem(@TypeOf(xs)) {
    const R = __ArrSeqElem(@TypeOf(xs));
    const N = R.ndim;
    const items = __arr_seq_items(xs);
    if (items.len == 0) @panic("ValueError: need at least one array to concatenate");
    // Rango dinámico: el eje lógico es el físico desplazado; todos con el
    // mismo rango.
    const axis = if (comptime N == __arr_DYN) blk: {
        for (items) |it| if (it.rank != items[0].rank) @panic("ValueError: all the input arrays must have same number of dimensions");
        break :blk __arr_DYN - items[0].rank + __arr_axis_n(items[0].rank, axis_in);
    } else __arr_axis(N, axis_in);
    var shape = items[0].shape;
    shape[axis] = 0;
    for (items) |it| {
        for (0..N) |d| if (d != axis and it.shape[d] != items[0].shape[d]) {
            @panic("ValueError: all the input array dimensions except for the concatenation axis must match exactly");
        };
        shape[axis] += it.shape[axis];
    }
    var out = R.alloc(shape);
    if (comptime N == __arr_DYN) out.rank = items[0].rank;
    var at: i64 = 0;
    for (items) |it| {
        var view = out;
        view.shape[axis] = it.shape[axis];
        view.data = out.data + @as(usize, @intCast(at * out.strides[axis]));
        __zy_arr_into(view, .{it}, __ArrId);
        at += @intCast(it.shape[axis]);
    }
    return out;
}
/// `math.stack(xs)` (`vstack`) of arrays whose rank is known when the
/// program runs: a new first dimension (`vstack` of 2-d or more: their
/// concatenation).
fn __zy_arr_stack_dyn(xs: anytype, comptime vstack: bool) __ArrSeqElem(@TypeOf(xs)) {
    const R = __ArrSeqElem(@TypeOf(xs));
    const items = __arr_seq_items(xs);
    if (items.len == 0) @panic("ValueError: need at least one array to stack");
    const r: usize = items[0].rank;
    if (vstack and r >= 2) return __zy_arr_concatenate(xs, 0);
    if (r + 1 > __arr_DYN) @panic("ValueError: maximum supported dimension for an ndarray is 8");
    var shape = items[0].shape;
    shape[__arr_DYN - r - 1] = items.len;
    var out = R.alloc(shape);
    out.rank = @intCast(r + 1);
    for (items, 0..) |it, i| {
        if (it.rank != r or !std.mem.eql(usize, &it.shape, &items[0].shape)) @panic("ValueError: all input arrays must have the same shape");
        const view = __zy_arr_get(out, .{@as(i64, @intCast(i))});
        __zy_arr_into(view, .{it}, __ArrId);
    }
    return out;
}
fn __ArrSeqElem(comptime S: type) type {
    if (@typeInfo(S) == .@"struct" and @typeInfo(S).@"struct".is_tuple) {
        // (The first item that is an array, past any of no fixed type.)
        const fs = @typeInfo(S).@"struct".fields;
        for (fs) |f| if (f.type != ZyAny) return f.type;
        return fs[0].type;
    }
    return __ArrListElem(S);
}
fn __arr_seq_items(xs: anytype) []const __ArrSeqElem(@TypeOf(xs)) {
    const S = @TypeOf(xs);
    if (comptime @typeInfo(S) == .@"struct" and @typeInfo(S).@"struct".is_tuple) {
        const fs = @typeInfo(S).@"struct".fields;
        const E = __ArrSeqElem(S);
        const arr = __zy_heap.alloc(E, fs.len) catch @panic("MemoryError");
        // (An item of no fixed type among arrays: as the array it holds.)
        inline for (fs, 0..) |f, i| arr[i] = __zy_conv_as(E, @field(xs, f.name));
        return arr;
    }
    return __arr_items(xs);
}

/// `math.stack(xs)` / `math.vstack(xs)` de vectores: una fila por vector.
fn __zy_arr_stack(xs: anytype) ZyNd(__ArrSeqElem(@TypeOf(xs)).Elem, __ArrSeqElem(@TypeOf(xs)).ndim + 1) {
    const E = __ArrSeqElem(@TypeOf(xs));
    const items = __arr_seq_items(xs);
    if (items.len == 0) @panic("ValueError: need at least one array to stack");
    var shape: [E.ndim + 1]usize = undefined;
    shape[0] = items.len;
    inline for (0..E.ndim) |d| shape[d + 1] = items[0].shape[d];
    const out = ZyNd(E.Elem, E.ndim + 1).alloc(shape);
    for (items, 0..) |it, i| {
        if (!std.mem.eql(usize, &it.shape, &items[0].shape)) @panic("ValueError: all input arrays must have the same shape");
        const view = __zy_arr_get(out, .{@as(i64, @intCast(i))});
        __zy_arr_into(view, .{it}, __ArrId);
    }
    return out;
}

// ── Números aleatorios ─────────────────────────────────────────────

/// El generador de `math.random.default_rng()`: PCG64 (XSL-RR 128/64)
/// sembrado por SeedSequence, con los algoritmos de Python para cada
/// distribución: la misma semilla da los mismos números que en Python.
const __ZyArrRngState = struct {
    state: u128,
    inc: u128,
    /// La mitad alta de la última salida de 64 bits: el siguiente entero de
    /// 32 bits (`next32`).
    has32: bool = false,
    buf32: u32 = 0,

    const mult: u128 = 0x2360ED051FC65DA44385DF649FCCF645;

    /// Sembrado con las palabras de 32 bits de la entropía: SeedSequence las
    /// mezcla en un depósito de cuatro palabras, del que salen el estado y el
    /// incremento de 128 bits.
    fn init(entropy: []const u32) __ZyArrRngState {
        var w: [8]u32 = undefined;
        __arr_seed_seq(entropy, &w);
        var v: [4]u64 = undefined;
        for (&v, 0..) |*x, k| x.* = @as(u64, w[2 * k]) | (@as(u64, w[2 * k + 1]) << 32);
        var r: __ZyArrRngState = .{ .state = 0, .inc = (((@as(u128, v[2]) << 64) | v[3]) << 1) | 1 };
        r.step();
        r.state +%= (@as(u128, v[0]) << 64) | v[1];
        r.step();
        return r;
    }
    /// Sembrado con un entero no negativo (sus palabras de 32 bits, de la
    /// más baja a la más alta; el 0 es una).
    fn fromInt(seed: i64) __ZyArrRngState {
        if (seed < 0) @panic("ValueError: expected non-negative integer");
        const u: u64 = @intCast(seed);
        const words = [2]u32{ @truncate(u), @truncate(u >> 32) };
        return init(words[0..if (u >> 32 != 0) 2 else 1]);
    }
    inline fn step(r: *__ZyArrRngState) void {
        r.state = r.state *% mult +% r.inc;
    }
    inline fn next(r: *__ZyArrRngState) u64 {
        r.step();
        const x: u64 = @truncate((r.state >> 64) ^ r.state);
        return std.math.rotr(u64, x, @as(u6, @intCast(r.state >> 122)));
    }
    /// Un entero de 32 bits: la mitad baja de una salida, y la alta la vez
    /// siguiente.
    inline fn next32(r: *__ZyArrRngState) u32 {
        if (r.has32) {
            r.has32 = false;
            return r.buf32;
        }
        const n = r.next();
        r.has32 = true;
        r.buf32 = @truncate(n >> 32);
        return @truncate(n);
    }
    inline fn float(r: *__ZyArrRngState) f64 {
        return @as(f64, @floatFromInt(r.next() >> 11)) * (1.0 / 9007199254740992.0);
    }
    /// Una normal estándar por el método del ziggurat (`__arr_zig`): casi
    /// siempre una sola salida de 64 bits (la caja, el signo y la abscisa).
    fn normal(r: *__ZyArrRngState) f64 {
        const Z = __arr_zig;
        while (true) {
            var u = r.next();
            const idx: usize = @intCast(u & 0xff);
            u >>= 8;
            const rabs = (u >> 1) & 0x000f_ffff_ffff_ffff;
            var x = @as(f64, @floatFromInt(rabs)) * Z.wi[idx];
            if (u & 1 != 0) x = -x;
            if (rabs < Z.ki[idx]) return x;
            if (idx == 0) {
                // La cola, más allá de `r`.
                while (true) {
                    const xx = -std.math.log1p(-r.float()) / Z.r;
                    const yy = -std.math.log1p(-r.float());
                    if (yy + yy > xx * xx) return if ((rabs >> 8) & 1 != 0) -(Z.r + xx) else Z.r + xx;
                }
            }
            if ((Z.fi[idx - 1] - Z.fi[idx]) * r.float() + Z.fi[idx] < @exp(-0.5 * x * x)) return x;
        }
    }
    /// Un entero uniforme en [0, rng]: multiplicación de Lemire con rechazo,
    /// con enteros de 32 bits si el rango cabe en ellos.
    fn bounded(r: *__ZyArrRngState, rng: u64) u64 {
        if (rng == 0) return 0;
        if (rng <= 0xFFFF_FFFF) {
            if (rng == 0xFFFF_FFFF) return r.next32();
            const ex: u32 = @intCast(rng + 1);
            var m: u64 = @as(u64, r.next32()) * ex;
            var left: u32 = @truncate(m);
            if (left < ex) {
                const t = (0 -% ex) % ex;
                while (left < t) {
                    m = @as(u64, r.next32()) * ex;
                    left = @truncate(m);
                }
            }
            return m >> 32;
        }
        if (rng == 0xFFFF_FFFF_FFFF_FFFF) return r.next();
        const ex = rng + 1;
        var m: u128 = @as(u128, r.next()) * ex;
        var left: u64 = @truncate(m);
        if (left < ex) {
            const t = (0 -% ex) % ex;
            while (left < t) {
                m = @as(u128, r.next()) * ex;
                left = @truncate(m);
            }
        }
        return @intCast(m >> 64);
    }
    /// Un entero uniforme en [0, n).
    fn below(r: *__ZyArrRngState, n: u64) u64 {
        return if (n == 0) 0 else r.bounded(n - 1);
    }
    /// Un entero uniforme en [0, max] por máscara y rechazo (el de `shuffle`
    /// y `permutation`).
    fn interval(r: *__ZyArrRngState, max: u64) u64 {
        if (max == 0) return 0;
        var mask = max;
        inline for (.{ 1, 2, 4, 8, 16, 32 }) |k| mask |= mask >> k;
        if (max <= 0xFFFF_FFFF) {
            while (true) {
                const v = r.next32() & mask;
                if (v <= max) return v;
            }
        }
        while (true) {
            const v = r.next() & mask;
            if (v <= max) return v;
        }
    }
};
const __ZyArrRng = *__ZyArrRngState;

/// Las tablas del ziggurat de la normal (Marsaglia y Tsang): 256 cajas de
/// área `v`, la de abajo con la cola desde `r`; de cada una, su abscisa por
/// 2^-52 (`wi`), la densidad allí (`fi`) y hasta dónde cae entera dentro de
/// la curva (`ki`). Calculadas al compilar.
const __arr_zig = blk: {
    @setEvalBranchQuota(100_000);
    const r: f64 = 3.6541528853610087963519472518;
    const v: f64 = 0.004928673233974655;
    const m1: f64 = 4503599627370496.0;
    var ki: [256]u64 = undefined;
    var wi: [256]f64 = undefined;
    var fi: [256]f64 = undefined;
    var dn = r;
    var tn = dn;
    const q = v / @exp(-0.5 * dn * dn);
    ki[0] = @intFromFloat((dn / q) * m1);
    ki[1] = 0;
    wi[0] = q / m1;
    wi[255] = dn / m1;
    fi[0] = 1.0;
    fi[255] = @exp(-0.5 * dn * dn);
    var i: usize = 254;
    while (i >= 1) : (i -= 1) {
        dn = @sqrt(-2.0 * @log(v / dn + @exp(-0.5 * dn * dn)));
        ki[i + 1] = @intFromFloat((dn / tn) * m1);
        tn = dn;
        fi[i] = @exp(-0.5 * dn * dn);
        wi[i] = dn / m1;
    }
    break :blk .{ .r = r, .ki = ki, .wi = wi, .fi = fi };
};

/// SeedSequence: las palabras de la entropía, mezcladas en un depósito de
/// cuatro, y de él las palabras de estado `out`.
fn __arr_seed_seq(entropy: []const u32, out: []u32) void {
    const H = struct {
        fn hashmix(v0: u32, h: *u32) u32 {
            var v = v0 ^ h.*;
            h.* *%= 0x931e8875;
            v *%= h.*;
            return v ^ (v >> 16);
        }
        fn mix(x: u32, y: u32) u32 {
            const v = (0xca01f9dd *% x) -% (0x4973f715 *% y);
            return v ^ (v >> 16);
        }
    };
    var pool: [4]u32 = undefined;
    var h: u32 = 0x43b0d7e5;
    for (&pool, 0..) |*m, i| m.* = H.hashmix(if (i < entropy.len) entropy[i] else 0, &h);
    for (0..4) |src| for (0..4) |dst| if (src != dst) {
        pool[dst] = H.mix(pool[dst], H.hashmix(pool[src], &h));
    };
    if (entropy.len > 4) for (entropy[4..]) |e| for (0..4) |dst| {
        pool[dst] = H.mix(pool[dst], H.hashmix(e, &h));
    };
    var hb: u32 = 0x8b51f9dd;
    for (out, 0..) |*o, i| {
        var v = pool[i % 4] ^ hb;
        hb *%= 0x58f38ded;
        v *%= hb;
        o.* = v ^ (v >> 16);
    }
}

/// Sin semilla: de la hora (no se repite entre ejecuciones).
fn __arr_rng_unseeded() __ZyArrRngState {
    const t: u64 = @bitCast(__zy_now_ns(false));
    const words = [2]u32{ @truncate(t), @truncate(t >> 32) };
    return __ZyArrRngState.init(&words);
}

fn __zy_math_random_default_rng(seed: anytype) __ZyArrRng {
    const p = __zy_gc_atomic.create(__ZyArrRngState) catch @panic("MemoryError");
    const S = @TypeOf(seed);
    p.* = if (S == @TypeOf(null)) __arr_rng_unseeded() else if (comptime @typeInfo(S) == .optional) (if (seed) |v| __ZyArrRngState.fromInt(__arr_i(v)) else __arr_rng_unseeded()) else __ZyArrRngState.fromInt(__arr_i(seed));
    return p;
}

/// The generator of `math.random`'s own functions (`seed`, `rand`, `randn`,
/// `randint`, `shuffle`...): the library's legacy one, a Mersenne Twister
/// (MT19937, `random`'s `__ZyMT`) drawn from as the library draws (53-bit
/// doubles from two words, the polar method's normals two at a time,
/// integers by mask and rejection), so a seed gives its sequence.
const __ZyArrLegacy = struct {
    mt: __ZyMT = .{},
    gauss: ?f64 = null,

    inline fn next32(r: *__ZyArrLegacy) u32 {
        return r.mt.next32();
    }
    inline fn next(r: *__ZyArrLegacy) u64 {
        const hi: u64 = r.mt.next32();
        return (hi << 32) | r.mt.next32();
    }
    inline fn float(r: *__ZyArrLegacy) f64 {
        return r.mt.random();
    }
    fn normal(r: *__ZyArrLegacy) f64 {
        if (r.gauss) |g| {
            r.gauss = null;
            return g;
        }
        while (true) {
            const x1 = 2.0 * r.float() - 1.0;
            const x2 = 2.0 * r.float() - 1.0;
            const r2 = x1 * x1 + x2 * x2;
            if (r2 >= 1.0 or r2 == 0.0) continue;
            const f = @sqrt(-2.0 * @log(r2) / r2);
            r.gauss = f * x1;
            return f * x2;
        }
    }
    /// A uniform integer in [0, rng], by mask and rejection.
    fn bounded(r: *__ZyArrLegacy, rng: u64) u64 {
        if (rng == 0) return 0;
        if (rng == 0xFFFF_FFFF) return r.next32();
        if (rng == 0xFFFF_FFFF_FFFF_FFFF) return r.next();
        return r.interval(rng);
    }
    fn below(r: *__ZyArrLegacy, n: u64) u64 {
        return if (n == 0) 0 else r.bounded(n - 1);
    }
    fn interval(r: *__ZyArrLegacy, max: u64) u64 {
        if (max == 0) return 0;
        var mask = max;
        inline for (.{ 1, 2, 4, 8, 16, 32 }) |k| mask |= mask >> k;
        if (max <= 0xFFFF_FFFF) {
            while (true) {
                const v = r.next32() & mask;
                if (v <= max) return v;
            }
        }
        while (true) {
            const v = r.next() & mask;
            if (v <= max) return v;
        }
    }
};
var __zy_arr_global_rng: __ZyArrLegacy = .{};
fn __arr_grng() *__ZyArrLegacy {
    return &__zy_arr_global_rng;
}
/// `math.random.seed(s)`: an integer in [0, 2**32) seeds the words as the
/// library does; a sequence of them, by its words.
fn __zy_math_random_seed(seed: anytype) void {
    __zy_math_random_seed_try(seed) catch __zy_unhandled();
}
fn __zy_math_random_seed_try(seed: anytype) __zy_RErr!void {
    const r = &__zy_arr_global_rng;
    r.gauss = null;
    const S = @TypeOf(seed);
    if (comptime S == @TypeOf(null)) {
        __zy_mt_seed_os(&r.mt);
        return;
    }
    const s = __arr_i(seed);
    if (s < 0 or s > 0xFFFF_FFFF) return __zy_raise(__ZY_VALUE_ERROR, "Seed must be between 0 and 2**32 - 1");
    r.mt.initGenrand(@intCast(s));
    r.mt.gauss_next = null;
}

/// Llena un array nuevo de forma `shape` con `gen(rng)`.
fn __arr_rand_fill(comptime T: type, comptime N: usize, r: anytype, shape_in: anytype, ctx: anytype, comptime gen: anytype) ZyNd(T, N) {
    const out = ZyNd(T, N).alloc(__arr_shape(N, shape_in));
    for (out.flat()) |*x| {
        const g = gen(r, ctx);
        x.* = if (comptime @typeInfo(T) == .int and @TypeOf(g) != T) @intCast(g) else g;
    }
    return out;
}

fn __arr_gen_float(r: anytype, _: void) f64 {
    return r.float();
}
fn __arr_gen_normal(r: anytype, c: [2]f64) f64 {
    return c[0] + c[1] * r.normal();
}
fn __arr_gen_uniform(r: anytype, c: [2]f64) f64 {
    return c[0] + (c[1] - c[0]) * r.float();
}
fn __arr_gen_exp(r: anytype, scale: f64) f64 {
    return -scale * @log(1.0 - r.float());
}
/// Un entero de `integers`: `off` más uno uniforme en [0, rng].
fn __arr_gen_int(r: anytype, b: __ArrIntBounds) i64 {
    return b.off +% @as(i64, @bitCast(r.bounded(b.rng)));
}

fn __zy_arr_rand_random(comptime N: usize, r: anytype, shape_in: anytype) ZyNd(f64, N) {
    return __arr_rand_fill(f64, N, r, shape_in, {}, __arr_gen_float);
}
fn __zy_arr_rand_normal(comptime N: usize, r: anytype, loc: anytype, scale: anytype, shape_in: anytype) ZyNd(f64, N) {
    return __arr_rand_fill(f64, N, r, shape_in, [2]f64{ __arr_f(loc), __arr_f(scale) }, __arr_gen_normal);
}
fn __zy_arr_rand_uniform(comptime N: usize, r: anytype, lo: anytype, hi: anytype, shape_in: anytype) ZyNd(f64, N) {
    return __arr_rand_fill(f64, N, r, shape_in, [2]f64{ __arr_f(lo), __arr_f(hi) }, __arr_gen_uniform);
}
fn __zy_arr_rand_exponential(comptime N: usize, r: anytype, scale: anytype, shape_in: anytype) ZyNd(f64, N) {
    return __arr_rand_fill(f64, N, r, shape_in, __arr_f(scale), __arr_gen_exp);
}
const __ArrIntBounds = struct { off: i64, rng: u64 };
/// [lo, hi) (`endpoint`: [lo, hi]); sin `hi`, desde 0 hasta `lo`.
fn __arr_int_bounds(lo: anytype, hi: anytype, endpoint: bool) __zy_RErr!__ArrIntBounds {
    const H = @TypeOf(hi);
    const b: [2]i64 = if (H == @TypeOf(null)) .{ 0, __arr_i(lo) } else .{ __arr_i(lo), __arr_i(hi) };
    // (With low 0, the default, it is said of high, as Python says it.)
    if (if (endpoint) b[1] < b[0] else b[1] <= b[0]) return __zy_raise(__ZY_VALUE_ERROR, if (b[0] == 0)
        (if (endpoint) "high < 0" else "high <= 0")
    else if (endpoint) "low > high" else "low >= high");
    const span: u64 = @bitCast(b[1] -% b[0]);
    return .{ .off = b[0], .rng = if (endpoint) span else span - 1 };
}
fn __zy_arr_rand_integers_try(comptime T: type, comptime N: usize, r: anytype, lo: anytype, hi: anytype, shape_in: anytype, endpoint: bool) __zy_RErr!ZyNd(T, N) {
    return __arr_rand_fill(T, N, r, shape_in, try __arr_int_bounds(lo, hi, endpoint), __arr_gen_int);
}
fn __zy_arr_rand_integers(comptime T: type, comptime N: usize, r: anytype, lo: anytype, hi: anytype, shape_in: anytype, endpoint: bool) ZyNd(T, N) {
    return __zy_arr_rand_integers_try(T, N, r, lo, hi, shape_in, endpoint) catch __zy_unhandled();
}

// Los escalares (sin `size`).
fn __zy_arr_rand_random1(r: anytype) f64 {
    return r.float();
}
fn __zy_arr_rand_normal1(r: anytype, loc: anytype, scale: anytype) f64 {
    return __arr_f(loc) + __arr_f(scale) * r.normal();
}
fn __zy_arr_rand_uniform1(r: anytype, lo: anytype, hi: anytype) f64 {
    return __arr_gen_uniform(r, .{ __arr_f(lo), __arr_f(hi) });
}
fn __zy_arr_rand_exponential1(r: anytype, scale: anytype) f64 {
    return __arr_gen_exp(r, __arr_f(scale));
}
fn __zy_arr_rand_integers1_try(r: anytype, lo: anytype, hi: anytype, endpoint: bool) __zy_RErr!ZyInt {
    return ZyInt.fromI64(__arr_gen_int(r, try __arr_int_bounds(lo, hi, endpoint)));
}
fn __zy_arr_rand_integers1(r: anytype, lo: anytype, hi: anytype, endpoint: bool) ZyInt {
    return __zy_arr_rand_integers1_try(r, lo, hi, endpoint) catch __zy_unhandled();
}

fn __zy_arr_rand_shuffle(r: anytype, a: anytype) void {
    const A = @TypeOf(a);
    if (A.ndim != 1) @compileError("math.random: shuffle solo acepta vectores");
    const n = a.shape[0];
    if (n < 2) return;
    var i: usize = n - 1;
    while (i > 0) : (i -= 1) {
        const j: usize = @intCast(r.interval(i));
        std.mem.swap(A.Elem, a.at(.{i}), a.at(.{j}));
    }
}
fn __zy_arr_rand_permutation(r: anytype, x: anytype) __ArrPermRes(@TypeOf(x)) {
    const X = @TypeOf(x);
    if (comptime __arr_isNd(X)) {
        const out = __arr_copy(x);
        __zy_arr_rand_shuffle(r, out);
        return out;
    } else {
        const out = __zy_arr_arange(i64, 0, x, 1);
        __zy_arr_rand_shuffle(r, out);
        return out;
    }
}
fn __ArrPermRes(comptime X: type) type {
    return if (__arr_isNd(X)) X else ZyNd(i64, 1);
}
fn __zy_arr_rand_choice(r: anytype, x: anytype, p: anytype) __ArrPy(__ArrChoiceElem(@TypeOf(x))) {
    return __zy_arr_rand_choice_try(r, x, p) catch __zy_unhandled();
}
fn __zy_arr_rand_choice_try(r: anytype, x: anytype, p: anytype) __zy_RErr!__ArrPy(__ArrChoiceElem(@TypeOf(x))) {
    const X = @TypeOf(x);
    const pop: u64 = if (comptime __arr_isNd(X)) blk: {
        if (x.shape[0] == 0) return __zy_raise(__ZY_VALUE_ERROR, "a cannot be empty unless no samples are taken");
        break :blk x.shape[0];
    } else blk: {
        const n = __arr_i(x);
        if (n <= 0) return __zy_raise(__ZY_VALUE_ERROR, "a must be a positive integer unless no samples are taken");
        break :blk @intCast(n);
    };
    const k = if (try __arr_choice_p(p, pop)) |ps| blk: {
        defer __zy_heap.free(ps);
        break :blk __arr_choice_cdf_pick(ps, r.float());
    } else r.below(pop);
    if (comptime __arr_isNd(X)) return __arr_py(x.at(.{@as(usize, @intCast(k))}).*);
    return ZyInt.fromI64(@intCast(k));
}
fn __zy_arr_rand_choice_n(comptime N: usize, r: anytype, x: anytype, shape_in: anytype, replace: bool, p: anytype, shuffle: bool) ZyNd(__ArrChoiceElem(@TypeOf(x)), N) {
    return __zy_arr_rand_choice_n_try(N, r, x, shape_in, replace, p, shuffle) catch __zy_unhandled();
}
fn __zy_arr_rand_choice_n_try(comptime N: usize, r: anytype, x: anytype, shape_in: anytype, replace: bool, p: anytype, shuffle: bool) __zy_RErr!ZyNd(__ArrChoiceElem(@TypeOf(x)), N) {
    const X = @TypeOf(x);
    const T = __ArrChoiceElem(X);
    const out = ZyNd(T, N).alloc(__arr_shape(N, shape_in));
    const flat = out.flat();
    const pop: u64 = if (comptime __arr_isNd(X)) x.shape[0] else blk: {
        const n = __arr_i(x);
        if (n < 0) return __zy_raise(__ZY_VALUE_ERROR, "a must be a positive integer unless no samples are taken");
        break :blk @intCast(n);
    };
    if (pop == 0 and flat.len > 0) return __zy_raise(__ZY_VALUE_ERROR, if (comptime __arr_isNd(X)) "a cannot be empty unless no samples are taken" else "a must be a positive integer unless no samples are taken");
    if (try __arr_choice_p(p, pop)) |ps| {
        defer __zy_heap.free(ps);
        if (replace) {
            const cdf = __arr_choice_cdf(ps);
            defer __zy_heap.free(cdf);
            for (flat) |*v| v.* = __arr_choice_pick(x, __arr_search_right(cdf, r.float()));
            return out;
        }
        const idx = try __arr_choice_idx_p(r, ps, flat.len);
        defer __zy_heap.free(idx);
        for (flat, idx) |*v, k| v.* = __arr_choice_pick(x, k);
        return out;
    }
    if (replace) {
        for (flat) |*v| v.* = __arr_choice_pick(x, r.below(pop));
        return out;
    }
    const idx = try __arr_choice_idx(r, pop, flat.len, shuffle);
    defer __zy_heap.free(idx);
    for (flat, idx) |*v, k| v.* = __arr_choice_pick(x, k);
    return out;
}
/// Las probabilidades `p` de `choice` (null sin ellas) como floats,
/// comprobadas como en Python: una dimensión, tantas como la población, sin
/// NaN ni negativas, y que sumen 1 (salvo un error de redondeo).
fn __arr_choice_p(p: anytype, pop: u64) __zy_RErr!?[]f64 {
    const P = @TypeOf(p);
    if (P == @TypeOf(null)) return null;
    if (comptime @typeInfo(P) == .optional) return if (p) |q| try __arr_choice_p(q, pop) else null;
    var atol: f64 = @sqrt(std.math.floatEps(f64));
    const xs: []f64 = if (comptime __arr_isNd(P)) blk: {
        if (P.ndim != 1) return __zy_raise(__ZY_VALUE_ERROR, "p must be 1-dimensional");
        if (P.Elem == f32) atol = @max(atol, @sqrt(@as(f64, std.math.floatEps(f32))));
        const out = __zy_heap.alloc(f64, p.shape[0]) catch @panic("MemoryError");
        for (out, 0..) |*o, i| o.* = __arr_f(p.at(.{i}).*);
        break :blk out;
    } else blk: {
        const items = p.items.items;
        if (comptime __arr_isNd(@TypeOf(items[0])) or __zy_isContainer(@TypeOf(items[0]))) return __zy_raise(__ZY_VALUE_ERROR, "p must be 1-dimensional");
        const out = __zy_heap.alloc(f64, items.len) catch @panic("MemoryError");
        for (out, items) |*o, v| o.* = __arr_f(v);
        break :blk out;
    };
    if (xs.len != pop) return __zy_raise(__ZY_VALUE_ERROR, "a and p must have same size");
    // (La suma de Kahan.)
    var sum: f64 = if (xs.len > 0) xs[0] else 0;
    var c: f64 = 0;
    if (xs.len > 1) for (xs[1..]) |v| {
        const y = v - c;
        const t = sum + y;
        c = (t - sum) - y;
        sum = t;
    };
    if (std.math.isNan(sum)) return __zy_raise(__ZY_VALUE_ERROR, "Probabilities contain NaN");
    for (xs) |v| if (v < 0) return __zy_raise(__ZY_VALUE_ERROR, "Probabilities are not non-negative");
    if (@abs(sum - 1.0) > atol) return __zy_raise(__ZY_VALUE_ERROR, "Probabilities do not sum to 1. See Notes section of docstring for more information.");
    return xs;
}
/// La suma acumulada de `p`, dividida por la última.
fn __arr_choice_cdf(p: []const f64) []f64 {
    const cdf = __zy_heap.alloc(f64, p.len) catch @panic("MemoryError");
    var acc: f64 = 0;
    for (cdf, p) |*o, v| {
        acc += v;
        o.* = acc;
    }
    const last = cdf[cdf.len - 1];
    for (cdf) |*o| o.* /= last;
    return cdf;
}
/// Cuántos de `cdf` (ordenados) son <= `u`: dónde cae `u`.
fn __arr_search_right(cdf: []const f64, u: f64) u64 {
    var lo: usize = 0;
    var hi: usize = cdf.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (cdf[mid] <= u) lo = mid + 1 else hi = mid;
    }
    return lo;
}
fn __arr_choice_cdf_pick(p: []const f64, u: f64) u64 {
    const cdf = __arr_choice_cdf(p);
    defer __zy_heap.free(cdf);
    return __arr_search_right(cdf, u);
}
/// `size` posiciones distintas con probabilidades `p` (que se modifica): por
/// rondas, se sortean las que faltan con las ya salidas a probabilidad 0 y
/// se queda la primera vez que sale cada una.
fn __arr_choice_idx_p(r: anytype, p: []f64, size: usize) __zy_RErr![]u64 {
    if (size > p.len) return __zy_raise(__ZY_VALUE_ERROR, "Cannot take a larger sample than population when replace is False");
    var nonzero: usize = 0;
    for (p) |v| nonzero += @intFromBool(v > 0);
    if (nonzero < size) return __zy_raise(__ZY_VALUE_ERROR, "Fewer non-zero entries in p than size");
    const found = __zy_heap.alloc(u64, size) catch @panic("MemoryError");
    const xs = __zy_heap.alloc(f64, size) catch @panic("MemoryError");
    defer __zy_heap.free(xs);
    var n: usize = 0;
    while (n < size) {
        const want = size - n;
        for (xs[0..want]) |*x| x.* = r.float();
        for (found[0..n]) |f| p[@intCast(f)] = 0;
        const cdf = __arr_choice_cdf(p);
        defer __zy_heap.free(cdf);
        const start = n;
        for (xs[0..want]) |x| {
            const k = __arr_search_right(cdf, x);
            for (found[start..n]) |f| {
                if (f == k) break;
            } else {
                found[n] = k;
                n += 1;
            }
        }
    }
    return found;
}
fn __arr_choice_pick(x: anytype, k: u64) __ArrChoiceElem(@TypeOf(x)) {
    if (comptime __arr_isNd(@TypeOf(x))) return x.at(.{@as(usize, @intCast(k))}).*;
    return @intCast(k);
}
/// `size` posiciones distintas de [0, pop) (`choice(..., replace=False)`):
/// con una población grande de la que se toma mucho, las últimas de una
/// mezcla de la cola; si no, por el algoritmo de Floyd sobre una tabla hash
/// (y mezcladas, con `shuffle`).
fn __arr_choice_idx(r: anytype, pop: u64, size: usize, shuffle: bool) __zy_RErr![]u64 {
    if (size > pop) return __zy_raise(__ZY_VALUE_ERROR, "Cannot take a larger sample than population when replace is False");
    const out = __zy_heap.alloc(u64, size) catch @panic("MemoryError");
    if (pop > 10000 and size > pop / 50) {
        const all = __zy_heap.alloc(u64, @intCast(pop)) catch @panic("MemoryError");
        defer __zy_heap.free(all);
        for (all, 0..) |*v, i| v.* = i;
        const first = @max(pop - size, 1);
        var i = pop - 1;
        while (i >= first) : (i -= 1) std.mem.swap(u64, &all[@intCast(i)], &all[@intCast(r.bounded(i))]);
        @memcpy(out, all[@intCast(pop - size)..]);
        return out;
    }
    const empty = std.math.maxInt(u64);
    var mask: u64 = @intFromFloat(1.2 * @as(f64, @floatFromInt(size)));
    inline for (.{ 1, 2, 4, 8, 16, 32 }) |k| mask |= mask >> k;
    const set = __zy_heap.alloc(u64, @intCast(mask + 1)) catch @panic("MemoryError");
    defer __zy_heap.free(set);
    @memset(set, empty);
    var j = pop - size;
    while (j < pop) : (j += 1) {
        const val = r.bounded(j);
        var loc = val & mask;
        while (set[@intCast(loc)] != empty and set[@intCast(loc)] != val) loc = (loc + 1) & mask;
        // (Ya salió: entra `j`, que no puede haber salido.)
        const got = if (set[@intCast(loc)] == empty) val else blk: {
            loc = j & mask;
            while (set[@intCast(loc)] != empty) loc = (loc + 1) & mask;
            break :blk j;
        };
        set[@intCast(loc)] = got;
        out[@intCast(j - (pop - size))] = got;
    }
    if (shuffle and size > 1) {
        var i: usize = size - 1;
        while (i >= 1) : (i -= 1) std.mem.swap(u64, &out[i], &out[@intCast(r.bounded(i))]);
    }
    return out;
}
fn __ArrChoiceElem(comptime X: type) type {
    return if (__arr_isNd(X)) X.Elem else i64;
}

// ── Impresión ──────────────────────────────────────────────────────

/// Cómo se escribe cada float de un array: se miran todos los valores (los
/// que se muestran) y elige notación, ancho y decimales comunes.
const ArrFloatFmt = struct {
    exp: bool = false,
    pad_left: usize = 0,
    pad_right: usize = 0,
    /// En notación científica: decimales de la mantisa (todos iguales).
    precision: usize = 0,
    exp_size: usize = 2,
};

/// Las cifras de `v` en forma posicional con como mucho 8 decimales, la
/// representación más corta que lo identifica (`dragon4_positional` con
/// `unique=True, precision=8, trim='.'`).
fn __arr_pos_str(buf: []u8, v: anytype) []const u8 {
    // La más corta que vuelve al mismo número.
    const shortest = std.fmt.bufPrint(buf, "{d}", .{v}) catch return "?";
    const dot = std.mem.indexOfScalar(u8, shortest, '.');
    const frac = if (dot) |d| shortest.len - d - 1 else 0;
    var s: []const u8 = shortest;
    if (frac > 8) {
        s = std.fmt.bufPrint(buf, "{d:.8}", .{v}) catch return "?";
        // Quita los ceros finales (se queda el punto).
        var end = s.len;
        while (end > 0 and s[end - 1] == '0') end -= 1;
        s = s[0..end];
    }
    if (std.mem.indexOfScalar(u8, s, '.') == null) {
        // "3" → "3."
        buf[s.len] = '.';
        return buf[0 .. s.len + 1];
    }
    return s;
}

/// Mantisa y exponente en notación científica, la más corta (como mucho 8
/// decimales en la mantisa).
const ArrSciParts = struct { mant: []const u8, exp: i32 };
fn __arr_sci_parts(buf: []u8, v: anytype) ArrSciParts {
    var s = std.fmt.bufPrint(buf, "{e}", .{v}) catch return .{ .mant = "?", .exp = 0 };
    var at = std.mem.indexOfScalar(u8, s, 'e') orelse s.len;
    const dot = std.mem.indexOfScalar(u8, s[0..at], '.');
    const frac = if (dot) |d| at - d - 1 else 0;
    if (frac > 8) {
        s = std.fmt.bufPrint(buf, "{e:.8}", .{v}) catch return .{ .mant = "?", .exp = 0 };
        at = std.mem.indexOfScalar(u8, s, 'e') orelse s.len;
        var end = at;
        while (end > 0 and s[end - 1] == '0') end -= 1;
        const exp = std.fmt.parseInt(i32, s[at + 1 ..], 10) catch 0;
        return .{ .mant = s[0..end], .exp = exp };
    }
    const exp = std.fmt.parseInt(i32, s[at + 1 ..], 10) catch 0;
    return .{ .mant = s[0..at], .exp = exp };
}

/// `vals`: los valores mostrados (float64 o float32: cada uno con su
/// representación más corta).
fn __arr_float_fmt(vals: anytype) ArrFloatFmt {
    var f = ArrFloatFmt{};
    var any_finite = false;
    var maxv: f64 = 0;
    var minv: f64 = std.math.inf(f64);
    var any_nonzero = false;
    var neg_inf = false;
    var any_nonfinite = false;
    for (vals) |v| {
        if (!std.math.isFinite(v)) {
            any_nonfinite = true;
            if (std.math.isInf(v) and v < 0) neg_inf = true;
            continue;
        }
        any_finite = true;
        const a = @abs(v);
        if (a != 0) {
            any_nonzero = true;
            maxv = @max(maxv, a);
            minv = @min(minv, a);
        }
    }
    if (any_nonzero and (maxv >= 1e8 or minv < 0.0001 or maxv / minv > 1000.0)) f.exp = true;
    var buf: [64]u8 = undefined;
    if (!any_finite) {
        f.pad_left = 0;
        f.pad_right = 0;
    } else if (f.exp) {
        var prec: usize = 0;
        var pl: usize = 0;
        var es: usize = 0;
        for (vals) |v| {
            if (!std.math.isFinite(v)) continue;
            const p = __arr_sci_parts(&buf, v);
            const dot = std.mem.indexOfScalar(u8, p.mant, '.');
            const ip = if (dot) |d| d else p.mant.len;
            const fp = if (dot) |d| p.mant.len - d - 1 else 0;
            prec = @max(prec, fp);
            pl = @max(pl, ip);
            const mag: u32 = @abs(p.exp);
            const digits: usize = if (mag < 100) 2 else if (mag < 1000) 3 else 4;
            es = @max(es, digits);
        }
        f.precision = prec;
        f.pad_left = pl;
        f.exp_size = es;
        f.pad_right = es + 2 + prec;
    } else {
        var pl: usize = 0;
        var pr: usize = 0;
        for (vals) |v| {
            if (!std.math.isFinite(v)) continue;
            const s = __arr_pos_str(&buf, v);
            const dot = std.mem.indexOfScalar(u8, s, '.').?;
            pl = @max(pl, dot);
            pr = @max(pr, s.len - dot - 1);
        }
        f.pad_left = pl;
        f.pad_right = pr;
    }
    if (any_nonfinite) {
        const offset = f.pad_right + 1;
        const need_nan: usize = if (3 > offset) 3 - offset else 0;
        const inf_len: usize = 3 + @as(usize, @intFromBool(neg_inf));
        const need_inf: usize = if (inf_len > offset) inf_len - offset else 0;
        f.pad_left = @max(f.pad_left, @max(need_nan, need_inf));
    }
    return f;
}

fn __arr_write_float(w: *__ZyBuf, f: ArrFloatFmt, v: anytype) void {
    var buf: [64]u8 = undefined;
    if (!std.math.isFinite(v)) {
        const s: []const u8 = if (std.math.isNan(v)) "nan" else if (v < 0) "-inf" else "inf";
        const width = f.pad_left + f.pad_right + 1;
        var k: usize = s.len;
        while (k < width) : (k += 1) w.writeAll(" ");
        w.writeAll(s);
        return;
    }
    if (f.exp) {
        const p = __arr_sci_parts(&buf, v);
        const dot = std.mem.indexOfScalar(u8, p.mant, '.');
        const ip = if (dot) |d| p.mant[0..d] else p.mant;
        const fp = if (dot) |d| p.mant[d + 1 ..] else "";
        var k: usize = ip.len;
        while (k < f.pad_left) : (k += 1) w.writeAll(" ");
        w.writeAll(ip);
        w.writeAll(".");
        w.writeAll(fp);
        k = fp.len;
        while (k < f.precision) : (k += 1) w.writeAll("0");
        w.writeAll(if (p.exp < 0) "e-" else "e+");
        const mag: u32 = @abs(p.exp);
        var tmp: [16]u8 = undefined;
        const ds = std.fmt.bufPrint(&tmp, "{d}", .{mag}) catch "0";
        k = ds.len;
        while (k < f.exp_size) : (k += 1) w.writeAll("0");
        w.writeAll(ds);
        return;
    }
    const s = __arr_pos_str(&buf, v);
    const dot = std.mem.indexOfScalar(u8, s, '.').?;
    var k: usize = dot;
    while (k < f.pad_left) : (k += 1) w.writeAll(" ");
    w.writeAll(s);
    k = s.len - dot - 1;
    while (k < f.pad_right) : (k += 1) w.writeAll(" ");
}

/// Un elemento ya formateado (con su relleno) para el recorrido que parte
/// las líneas.
fn __arr_elem_str(comptime T: type, fmt: anytype, v: T) []const u8 {
    var w = __ZyBuf{};
    if (comptime __arr_isF(T)) {
        __arr_write_float(&w, fmt, v);
    } else if (T == bool) {
        w.writeAll(if (v) " True" else "False");
    } else {
        var tmp: [32]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "{d}", .{v}) catch "?";
        var k: usize = s.len;
        while (k < fmt) : (k += 1) w.writeAll(" ");
        w.writeAll(s);
    }
    return __zy_str_dupe(w.bytes());
}

const __arr_edge = 3;
const __arr_threshold = 1000;

/// Los valores que se muestran (con `...` si el array es grande, solo los
/// tres primeros y los tres últimos de cada eje).
fn __arr_shown(comptime T: type, comptime N: usize, a: ZyNd(T, N), summary: bool, out: *std.ArrayList(T)) void {
    if (N == 1) {
        const n = a.shape[0];
        if (summary and n > 2 * __arr_edge) {
            for (0..__arr_edge) |i| out.append(__zy_heap, a.at(.{i}).*) catch {};
            for (n - __arr_edge..n) |i| out.append(__zy_heap, a.at(.{i}).*) catch {};
        } else {
            for (0..n) |i| out.append(__zy_heap, a.at(.{i}).*) catch {};
        }
        return;
    } else {
        const n = a.shape[0];
        const Sub = ZyNd(T, N - 1);
        var i: usize = 0;
        while (i < n) : (i += 1) {
            if (summary and n > 2 * __arr_edge and i == __arr_edge) i = n - __arr_edge;
            const sub = Sub{ .data = __arr_off(T, a.data, @as(isize, @intCast(i)) * a.strides[0]), .shape = a.shape[1..].*, .strides = a.strides[1..].* };
            __arr_shown(T, N - 1, sub, summary, out);
        }
    }
}

fn __arr_extend_line(s: *std.ArrayList(u8), line: *std.ArrayList(u8), word: []const u8, width: usize, prefix: []const u8) void {
    var wrap = line.items.len + word.len > width;
    if (line.items.len <= prefix.len) wrap = false;
    if (wrap) {
        const trimmed = std.mem.trimEnd(u8, line.items, " ");
        s.appendSlice(__zy_heap, trimmed) catch {};
        s.append(__zy_heap, '\n') catch {};
        line.clearRetainingCapacity();
        line.appendSlice(__zy_heap, prefix) catch {};
    }
    line.appendSlice(__zy_heap, word) catch {};
}

fn __arr_rec(comptime T: type, comptime N: usize, a: ZyNd(T, N), fmt: anytype, hanging: []const u8, width: usize, sep: []const u8, summary: bool) []const u8 {
    var s: std.ArrayList(u8) = .empty;
    const next_hanging = std.mem.concat(__zy_heap, u8, &.{ hanging, " " }) catch "";
    const next_width = width - 1;
    const n = a.shape[0];
    const show_summary = summary and 2 * __arr_edge < n;
    const leading: usize = if (show_summary) __arr_edge else 0;
    const trailing: usize = if (show_summary) __arr_edge else n;
    const sep_r = std.mem.trimEnd(u8, sep, " ");
    if (N == 1) {
        const elem_width = width - @max(sep_r.len, 1);
        var line: std.ArrayList(u8) = .empty;
        line.appendSlice(__zy_heap, hanging) catch {};
        for (0..leading) |i| {
            __arr_extend_line(&s, &line, __arr_elem_str(T, fmt, a.at(.{i}).*), elem_width, hanging);
            line.appendSlice(__zy_heap, sep) catch {};
        }
        if (show_summary) {
            __arr_extend_line(&s, &line, "...", elem_width, hanging);
            line.appendSlice(__zy_heap, sep) catch {};
        }
        var i: usize = trailing;
        while (i > 1) : (i -= 1) {
            __arr_extend_line(&s, &line, __arr_elem_str(T, fmt, a.at(.{n - i}).*), elem_width, hanging);
            line.appendSlice(__zy_heap, sep) catch {};
        }
        if (n > 0) __arr_extend_line(&s, &line, __arr_elem_str(T, fmt, a.at(.{n - 1}).*), elem_width, hanging);
        s.appendSlice(__zy_heap, line.items) catch {};
    } else {
        const Sub = ZyNd(T, N - 1);
        var line_sep: std.ArrayList(u8) = .empty;
        line_sep.appendSlice(__zy_heap, sep_r) catch {};
        for (0..N - 1) |_| line_sep.append(__zy_heap, '\n') catch {};
        const sub = struct {
            fn at(x: ZyNd(T, N), i: usize) Sub {
                return .{ .data = __arr_off(T, x.data, @as(isize, @intCast(i)) * x.strides[0]), .shape = x.shape[1..].*, .strides = x.strides[1..].* };
            }
        };
        for (0..leading) |i| {
            s.appendSlice(__zy_heap, hanging) catch {};
            s.appendSlice(__zy_heap, __arr_rec(T, N - 1, sub.at(a, i), fmt, next_hanging, next_width, sep, summary)) catch {};
            s.appendSlice(__zy_heap, line_sep.items) catch {};
        }
        if (show_summary) {
            s.appendSlice(__zy_heap, hanging) catch {};
            s.appendSlice(__zy_heap, "...") catch {};
            s.appendSlice(__zy_heap, line_sep.items) catch {};
        }
        var i: usize = trailing;
        while (i > 1) : (i -= 1) {
            s.appendSlice(__zy_heap, hanging) catch {};
            s.appendSlice(__zy_heap, __arr_rec(T, N - 1, sub.at(a, n - i), fmt, next_hanging, next_width, sep, summary)) catch {};
            s.appendSlice(__zy_heap, line_sep.items) catch {};
        }
        s.appendSlice(__zy_heap, hanging) catch {};
        if (n > 0) s.appendSlice(__zy_heap, __arr_rec(T, N - 1, sub.at(a, n - 1), fmt, next_hanging, next_width, sep, summary)) catch {};
    }
    var out: std.ArrayList(u8) = .empty;
    out.append(__zy_heap, '[') catch {};
    out.appendSlice(__zy_heap, s.items[@min(hanging.len, s.items.len)..]) catch {};
    out.append(__zy_heap, ']') catch {};
    return out.items;
}

/// `str(a)` (`repr=false`) y `repr(a)`.
fn __arr_format(a: anytype, repr: bool) []const u8 {
    const A = @TypeOf(a);
    const T = A.Elem;
    const N = A.ndim;
    if (a.size() == 0) {
        if (!repr) return "[]";
        var w = __ZyBuf{};
        w.writeAll("array([], ");
        if (N > 1) {
            w.writeAll("shape=");
            w.writeAll(__arr_shape_str(&a.shape));
            w.writeAll(", ");
        }
        w.writeAll("dtype=");
        w.writeAll(__zy_arr_dtype_name(T));
        w.writeAll(")");
        return __zy_str_dupe(w.bytes());
    }
    const summary = a.size() > __arr_threshold;
    var shown: std.ArrayList(T) = .empty;
    __arr_shown(T, N, a, summary, &shown);
    const fmt = if (comptime __arr_isF(T)) __arr_float_fmt(shown.items) else if (T == bool) @as(usize, 5) else blk: {
        var mx: usize = 0;
        var tmp: [32]u8 = undefined;
        for (shown.items) |v| {
            const s = std.fmt.bufPrint(&tmp, "{d}", .{v}) catch "";
            mx = @max(mx, s.len);
        }
        break :blk mx;
    };
    const sep: []const u8 = if (repr) ", " else " ";
    const prefix: []const u8 = if (repr) "       " else " ";
    const width: usize = if (repr) 74 else 75;
    const body = __arr_rec(T, N, a, fmt, prefix, width, sep, summary);
    if (!repr) return body;
    // Los dtypes que no son los de por defecto se nombran.
    const tail: []const u8 = if (T == f64 or T == i64 or T == bool) ")" else ", dtype=" ++ comptime __zy_arr_dtype_name(T) ++ ")";
    return std.mem.concat(__zy_str_alloc(), u8, &.{ "array(", body, tail }) catch "?";
}

fn __zy_arr_dtype_name(comptime T: type) []const u8 {
    return switch (T) {
        f64 => "float64",
        f32 => "float32",
        i64 => "int64",
        i32 => "int32",
        u8 => "uint8",
        f16 => "float16",
        i16 => "int16",
        u16 => "uint16",
        u32 => "uint32",
        u64 => "uint64",
        i8 => "int8",
        else => "bool",
    };
}

/// `math.copyto(dst, src)`: `src` (an array that broadcasts to `dst`, or a
/// number) into `dst`.
fn __zy_arr_copyto(dst: anytype, src: anytype) void {
    // (`dst[...] = src`: an array held as a dynamic value, by its
    // `__setitem__`; a source of no fixed type, the array of it first.)
    if (comptime @TypeOf(dst) == ZyAny) return dst.setIndex(ZyAny.from(__zy_Ellipsis), ZyAny.from(src));
    if (comptime @TypeOf(src) == ZyAny) return __zy_arr_into(dst, .{__zy_arr_from_any(@TypeOf(dst).Elem, src)}, __ArrId);
    __zy_arr_into(dst, .{src}, __ArrId);
}

/// `math.searchsorted(a, v, side)`: where each value of `v` goes in the
/// sorted vector `a` to keep it sorted (before equal ones, `left`; after,
/// `right`).
fn __ArrSearchRes(comptime V: type) type {
    return if (__arr_isNd(V)) ZyNd(i64, V.ndim) else ZyInt;
}
fn __arr_lt_any(x: anytype, y: anytype) bool {
    const X = @TypeOf(x);
    const Y = @TypeOf(y);
    if (comptime (@typeInfo(X) == .int or X == bool) and (@typeInfo(Y) == .int or Y == ZyInt or Y == comptime_int))
        return __zy_wide_int(x) < __zy_wide_int(y);
    return __arr_f(x) < __arr_f(y);
}
fn __arr_search1(s: anytype, x: anytype, left: bool) i64 {
    var lo: usize = 0;
    var hi: usize = s.shape[0];
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const e = s.at(.{mid}).*;
        const go_right = if (left) __arr_lt_any(e, x) else !__arr_lt_any(x, e);
        if (go_right) lo = mid + 1 else hi = mid;
    }
    return @intCast(lo);
}
fn __zy_arr_searchsorted(a_in: anytype, v: anytype, left: bool) __ArrSearchRes(@TypeOf(v)) {
    const s = __zy_arr_ravel(a_in);
    const V = @TypeOf(v);
    if (comptime __arr_isNd(V)) {
        const vc = v.contiguous();
        var out = ZyNd(i64, V.ndim).alloc(v.shape);
        if (comptime V.ndim == __arr_DYN) out.rank = v.rank;
        for (0..vc.size()) |i| out.data[i] = __arr_search1(s, vc.data[i], left);
        return out;
    }
    return ZyInt.fromI64(__arr_search1(s, v, left));
}

/// `math.isin(element, test_elements)`: whether each item of `element` is
/// among `test_elements` (an array, or a list of numbers).
fn __ArrIsinRes(comptime E: type) type {
    return if (__arr_isNd(E)) ZyNd(bool, E.ndim) else bool;
}
fn __zy_arr_isin(el: anytype, tests_in: anytype) __ArrIsinRes(@TypeOf(el)) {
    const T = @TypeOf(tests_in);
    const t = if (comptime __arr_isNd(T)) __zy_arr_ravel(tests_in) else __zy_arr_ravel(__zy_arr_from_any(f64, ZyAny.from(tests_in)));
    const E = @TypeOf(el);
    const Has = struct {
        fn f(tt: anytype, x: anytype) bool {
            for (0..tt.shape[0]) |j| {
                const y = tt.at(.{j}).*;
                if (!__arr_lt_any(y, x) and !__arr_lt_any(x, y)) return true;
            }
            return false;
        }
    };
    if (comptime __arr_isNd(E)) {
        const ec = el.contiguous();
        var out = ZyNd(bool, E.ndim).alloc(el.shape);
        if (comptime E.ndim == __arr_DYN) out.rank = el.rank;
        for (0..ec.size()) |i| out.data[i] = Has.f(t, ec.data[i]);
        return out;
    }
    return Has.f(t, el);
}

/// `math.moveaxis(a, source, destination)`: a view with axis `source` at
/// `destination`, the others in their order.
fn __zy_arr_moveaxis(a: anytype, src_in: anytype, dst_in: anytype) @TypeOf(a) {
    const A = @TypeOf(a);
    if (comptime A.ndim == __arr_DYN) {
        inline for (1..__arr_DYN) |r| {
            if (a.rank == r) return __arr_to_dyn(__zy_arr_moveaxis(__arr_dyn_view(r, a), src_in, dst_in));
        }
        @panic("ValueError: moveaxis of an array of rank 0");
    }
    const N = A.ndim;
    const src = __arr_axis(N, src_in);
    const dst = __arr_axis(N, dst_in);
    var order: [N]usize = undefined;
    var k: usize = 0;
    for (0..N) |d| if (d != src) {
        order[k] = d;
        k += 1;
    };
    // `src` inserted at `dst`.
    var perm: [N]usize = undefined;
    var j: usize = 0;
    for (0..N) |d| {
        if (d == dst) {
            perm[d] = src;
        } else {
            perm[d] = order[j];
            j += 1;
        }
    }
    var out = a;
    for (0..N) |d| {
        out.shape[d] = a.shape[perm[d]];
        out.strides[d] = a.strides[perm[d]];
    }
    return out;
}

/// `math.pad(a, pad_width, constant_values=c)`: `a` inside a larger array
/// filled with `c` (`pad_width` an int, a pair, or a pair per axis).
fn __arr_pad_pair(w: anytype, comptime d: usize) [2]usize {
    const W = @TypeOf(w);
    if (comptime W == ZyAny) {
        const v = w.unview();
        if (v == .int) return .{ @intCast(v.asI64()), @intCast(v.asI64()) };
        const xs = v.iterSlice();
        if (xs.len == 2 and xs[0].unview() == .int) return .{ @intCast(xs[0].asI64()), @intCast(xs[1].asI64()) };
        return __arr_pad_pair(xs[if (xs.len == 1) 0 else d], 0);
    }
    if (comptime @typeInfo(W) == .@"struct" and @typeInfo(W).@"struct".is_tuple) {
        const fs = @typeInfo(W).@"struct".fields;
        if (comptime fs.len == 2 and !(@typeInfo(fs[0].type) == .@"struct" and @typeInfo(fs[0].type).@"struct".is_tuple))
            return .{ @intCast(__arr_i(w[0])), @intCast(__arr_i(w[1])) };
        if (comptime fs.len == 1) return __arr_pad_pair(w[0], d);
        // (One pair per axis: an array of another rank, Python's ValueError.)
        return if (comptime d < fs.len) __arr_pad_pair(w[d], d) else @panic("ValueError: operands could not be broadcast together with remapped shapes [original->remapped]");
    }
    const n: usize = @intCast(__arr_i(w));
    return .{ n, n };
}
fn __zy_arr_pad(a: anytype, w: anytype, cv: anytype, mode: anytype) @TypeOf(a) {
    const A = @TypeOf(a);
    if (comptime A.ndim == __arr_DYN) {
        inline for (1..__arr_DYN) |r| {
            if (a.rank == r) return __arr_to_dyn(__zy_arr_pad(__arr_dyn_view(r, a), w, cv, mode));
        }
        @panic("ValueError: pad of an array of rank 0");
    }
    if (!std.mem.eql(u8, __zy_conv_as([]const u8, mode), "constant")) {
        __zy_raise(__ZY_VALUE_ERROR, "mode: only 'constant' padding is made here") catch {};
        __zy_unhandled();
    }
    const N = A.ndim;
    var shape: [N]usize = undefined;
    var before: [N]usize = undefined;
    inline for (0..N) |d| {
        const pw = __arr_pad_pair(w, d);
        before[d] = pw[0];
        shape[d] = a.shape[d] + pw[0] + pw[1];
    }
    const out = A.alloc(shape);
    __zy_arr_into(out, .{__arr_cv(A.Elem, __arr_sc(cv))}, __ArrId);
    var off: isize = 0;
    for (0..N) |d| off += @as(isize, @intCast(before[d])) * out.strides[d];
    const inner = A{ .data = __arr_off(A.Elem, out.data, off), .shape = a.shape, .strides = out.strides };
    __zy_arr_into(inner, .{a}, __ArrId);
    return out;
}

/// `math.column_stack(xs)`: vectors as the columns of a matrix (matrices
/// side by side).
fn __zy_arr_column_stack(xs: anytype) ZyNd(__ArrSeqElem(@TypeOf(xs)).Elem, 2) {
    const E = __ArrSeqElem(@TypeOf(xs)).Elem;
    const items = __arr_seq_items(xs);
    if (items.len == 0) @panic("ValueError: need at least one array to stack");
    var cols: usize = 0;
    var rows: usize = 0;
    for (items) |it| {
        const v = __arr_to_dyn(it);
        const r: usize = v.shape[__arr_DYN - v.rank];
        const c: usize = if (v.rank >= 2) v.shape[__arr_DYN - v.rank + 1] else 1;
        if (cols == 0) rows = r else if (r != rows) @panic("ValueError: all the input array dimensions except for the concatenation axis must match exactly");
        cols += c;
    }
    const out = ZyNd(E, 2).alloc(.{ rows, cols });
    var c0: usize = 0;
    for (items) |it| {
        const v = __arr_to_dyn(it);
        const c: usize = if (v.rank >= 2) v.shape[__arr_DYN - v.rank + 1] else 1;
        for (0..rows) |i| for (0..c) |j| {
            var off: isize = @as(isize, @intCast(i)) * v.strides[__arr_DYN - v.rank];
            if (v.rank >= 2) off += @as(isize, @intCast(j)) * v.strides[__arr_DYN - v.rank + 1];
            out.data[i * cols + c0 + j] = __arr_px(v.data, off).*;
        };
        c0 += c;
    }
    return out;
}

/// `math.einsum(spec, *operands)`: the sum over the letters the output does
/// not keep of the products of the operands' items, indexed by the letters
/// of `spec` (parsed when the program is built).
const __ArrEinSpec = struct { ins: []const []const u8, out: []const u8, letters: []const u8 };
fn __arr_ein_parse(comptime spec: []const u8) __ArrEinSpec {
    comptime {
        @setEvalBranchQuota(100_000);
        var ins: []const []const u8 = &.{};
        const arrow = std.mem.indexOf(u8, spec, "->");
        const lhs = if (arrow) |i| spec[0..i] else spec;
        var it = std.mem.splitScalar(u8, lhs, ',');
        while (it.next()) |part| {
            var p: []const u8 = "";
            for (part) |ch| if (std.ascii.isAlphabetic(ch)) {
                p = p ++ &[_]u8{ch};
            };
            ins = ins ++ &[_][]const u8{p};
        }
        var letters: []const u8 = "";
        for (ins) |p| for (p) |ch| if (std.mem.indexOfScalar(u8, letters, ch) == null) {
            letters = letters ++ &[_]u8{ch};
        };
        var out: []const u8 = "";
        if (arrow) |i| {
            for (spec[i + 2 ..]) |ch| if (std.ascii.isAlphabetic(ch)) {
                out = out ++ &[_]u8{ch};
            };
        } else {
            // (Implicit: the letters seen once, in order.)
            var a: u8 = 'A';
            while (a <= 'z') : (a += 1) {
                var n: usize = 0;
                for (ins) |p| for (p) |ch| if (ch == a) {
                    n += 1;
                };
                if (n == 1) out = out ++ &[_]u8{a};
            }
        }
        return .{ .ins = ins, .out = out, .letters = letters };
    }
}
fn __ArrEinRes(comptime T: type, comptime spec: []const u8) type {
    const n = __arr_ein_parse(spec).out.len;
    return if (n == 0) __ArrPy(T) else ZyNd(T, n);
}
fn __ArrEinFixed(comptime spec: []const u8, comptime Ops: type) type {
    const P = __arr_ein_parse(spec);
    const fs = @typeInfo(Ops).@"struct".fields;
    var ts: [fs.len]type = undefined;
    for (fs, 0..) |f, k| ts[k] = ZyNd(f.type.Elem, P.ins[k].len);
    return @Tuple(&ts);
}
fn __zy_arr_einsum(comptime T: type, comptime spec: []const u8, ops: anytype) __ArrEinRes(T, spec) {
    const P = comptime __arr_ein_parse(spec);
    const L = P.letters.len;
    const li = struct {
        fn f(comptime ch: u8) usize {
            return comptime std.mem.indexOfScalar(u8, P.letters, ch).?;
        }
    }.f;
    // Each operand at the rank its subscripts give.
    var fx: __ArrEinFixed(spec, @TypeOf(ops)) = undefined;
    inline for (@typeInfo(@TypeOf(ops)).@"struct".fields, 0..) |f, k| {
        const op = @field(ops, f.name);
        if (comptime f.type.ndim == __arr_DYN) {
            if (op.rank != P.ins[k].len) @panic("ValueError: einstein sum subscripts string contains too many subscripts for operand");
            fx[k] = __arr_dyn_view(P.ins[k].len, op);
        } else {
            if (comptime f.type.ndim != P.ins[k].len) @compileError("einsum: the subscripts do not match an operand's rank");
            fx[k] = op;
        }
    }
    var size: [L]usize = @splat(1);
    inline for (0..P.ins.len) |k| {
        inline for (P.ins[k], 0..) |ch, d| size[li(ch)] = fx[k].shape[d];
    }
    const NO = P.out.len;
    var oshape: [@max(NO, 1)]usize = @splat(1);
    inline for (P.out, 0..) |ch, d| oshape[d] = size[li(ch)];
    const acc = __arr_alloc(T, blk: {
        var n: usize = 1;
        for (oshape[0..NO]) |x| n *= x;
        break :blk @max(n, 1);
    });
    var total: usize = 1;
    for (size) |x| total *= x;
    for (acc[0..@max(blk2: {
        var n: usize = 1;
        for (oshape[0..NO]) |x| n *= x;
        break :blk2 n;
    }, 1)]) |*x| x.* = 0;
    var idx: [L]usize = @splat(0);
    var t: usize = 0;
    while (t < total) : (t += 1) {
        var prod: T = 1;
        inline for (0..P.ins.len) |k| {
            var off: isize = 0;
            inline for (P.ins[k], 0..) |ch, d| off += @as(isize, @intCast(idx[li(ch)])) * fx[k].strides[d];
            prod = prod * __arr_cv(T, __arr_px(fx[k].data, off).*);
        }
        var o: usize = 0;
        inline for (P.out, 0..) |ch, d| o = o * oshape[d] + idx[li(ch)];
        acc[o] = acc[o] + prod;
        var q: usize = L;
        while (q > 0) {
            q -= 1;
            idx[q] += 1;
            if (idx[q] < size[q]) break;
            idx[q] = 0;
        }
    }
    if (comptime NO == 0) return __arr_py(acc[0]);
    return .{ .data = acc, .shape = oshape, .strides = __arr_cstrides(NO, oshape) };
}

/// `a.tobytes()`: the bytes of its elements, in C order (the machine's).
fn __zy_arr_tobytes(a: anytype) ZyBytes {
    const src = a.contiguous();
    return ZyBytes.fromSlice(std.mem.sliceAsBytes(src.data[0..src.size()]));
}

/// `a.ctypes`: the address of its elements (`.data`), as C code takes it.
const __ZyNdCtypes = struct {
    addr: usize,
};
fn __zy_arr_ctypes(a: anytype) __ZyNdCtypes {
    return .{ .addr = @intFromPtr(a.data) };
}
fn __zy_ndctypes_data(c: __ZyNdCtypes) ZyInt {
    return ZyInt.fromI64(@bitCast(@as(u64, c.addr)));
}
fn __zy_arr_shape_tuple(a: anytype) if (@TypeOf(a).ndim == __arr_DYN) ZyAny else __ArrShapeT(@TypeOf(a).ndim) {
    if (comptime @TypeOf(a).ndim == __arr_DYN) return __zy_arr_dyn_shape(a);
    var r: __ArrShapeT(@TypeOf(a).ndim) = undefined;
    inline for (0..@TypeOf(a).ndim) |d| r[d] = ZyInt.fromI64(@intCast(a.shape[d]));
    return r;
}
fn __ArrShapeT(comptime N: usize) type {
    const ts: [N]type = .{ZyInt} ** N;
    return @Tuple(&ts);
}

// ── Más funciones ──────────────────────────────────────────────────

fn __zy_arr_array_equal(a: anytype, b: anytype) bool {
    const A = @TypeOf(a);
    const B = @TypeOf(b);
    if (A.ndim != B.ndim) return false;
    if (!std.mem.eql(usize, &a.shape, &b.shape)) return false;
    return __arr_reduce_shape(.all, bool, A.ndim, .{ a, b }, a.shape, __ArrEqK);
}
const __ArrEqK = struct {
    pub const vec = true;
    pub fn F(comptime L: usize) type {
        _ = L;
        return struct {
            inline fn f(x: anytype, y: anytype) __ArrSame(@TypeOf(x), bool) {
                const T = if (__arr_isF(__ArrChildOf(@TypeOf(x))) or __arr_isF(__ArrChildOf(@TypeOf(y)))) f64 else i64;
                return __arr_cv(T, x) == __arr_cv(T, y);
            }
        };
    }
};

/// `math.outer(a, b)`: a[i]·b[j].
fn __zy_arr_outer(a_in: anytype, b_in: anytype) ZyNd(__ArrPromote(@TypeOf(a_in).Elem, @TypeOf(b_in).Elem), 2) {
    const T = __ArrPromote(@TypeOf(a_in).Elem, @TypeOf(b_in).Elem);
    const a = __zy_arr_ravel(a_in);
    const b = __zy_arr_ravel(b_in);
    const m = a.shape[0];
    const n = b.shape[0];
    const out = ZyNd(T, 2).alloc(.{ m, n });
    for (0..m) |i| {
        const x = __arr_cv(T, a.data[i]);
        for (0..n) |j| {
            const y = __arr_cv(T, b.data[j]);
            out.data[i * n + j] = __arr_mul(x, y);
        }
    }
    return out;
}
/// El dtype común de dos dtypes (las reglas de `Dtype.promote`).
fn __ArrPromote(comptime A: type, comptime B: type) type {
    if (A == B) return A;
    if (A == bool) return B;
    if (B == bool) return A;
    const ab = @bitSizeOf(A);
    const bb = @bitSizeOf(B);
    if (__arr_isF(A) and __arr_isF(B)) return if (ab >= bb) A else B;
    if (__arr_isI(A) and __arr_isI(B)) {
        const sa = @typeInfo(A).int.signedness == .signed;
        const sb = @typeInfo(B).int.signedness == .signed;
        if (sa == sb) return if (ab >= bb) A else B;
        const S = if (sa) A else B;
        const U = if (sa) B else A;
        return if (@bitSizeOf(S) > @bitSizeOf(U)) S else std.meta.Int(.signed, @min(@bitSizeOf(U) * 2, 64));
    }
    const Fl = if (__arr_isF(A)) A else B;
    const In = if (__arr_isF(A)) B else A;
    return std.meta.Float(@max(@bitSizeOf(Fl), @min(@bitSizeOf(In) * 2, 64)));
}
/// Un producto con desbordamiento circular en enteros.
inline fn __arr_mul(x: anytype, y: @TypeOf(x)) @TypeOf(x) {
    const T = __ArrChildOf(@TypeOf(x));
    if (T == bool) return __arr_and(x, y);
    return if (comptime __arr_isF(T)) x * y else x *% y;
}

/// `math.unique(a)`: los valores distintos, ordenados.
fn __zy_arr_unique(a: anytype) ZyNd(@TypeOf(a).Elem, 1) {
    const s = __zy_arr_sort(__zy_arr_flatten(a));
    const n = s.shape[0];
    const out = ZyNd(@TypeOf(a).Elem, 1).alloc(.{n});
    var k: usize = 0;
    for (0..n) |i| {
        const v = s.data[i];
        if (k == 0 or !__arr_same(out.data[k - 1], v)) {
            out.data[k] = v;
            k += 1;
        }
    }
    return .{ .data = out.data, .shape = .{k}, .strides = .{1} };
}
inline fn __arr_same(a: anytype, b: @TypeOf(a)) bool {
    if (comptime __arr_isF(@TypeOf(a))) return a == b or (a != a and b != b);
    return a == b;
}

/// Los valores ordenados como floats (para la mediana y los percentiles).
fn __arr_sorted_f(a: anytype) ZyNd(f64, 1) {
    return __zy_arr_sort(__zy_arr_astype(f64, __zy_arr_flatten(a)));
}
/// El cuantil `q` (en [0, 1]) con interpolación lineal (el método por
/// omisión habitual).
fn __arr_quantile_sorted(s: ZyNd(f64, 1), q: f64) f64 {
    const n = s.shape[0];
    if (n == 0) return std.math.nan(f64);
    if (s.data[n - 1] != s.data[n - 1]) return std.math.nan(f64);
    const pos = q * @as(f64, @floatFromInt(n - 1));
    const lo: usize = @intFromFloat(@floor(pos));
    const hi = @min(lo + 1, n - 1);
    const frac = pos - @as(f64, @floatFromInt(lo));
    const a = s.data[lo];
    const b = s.data[hi];
    // Interpolación exacta en los extremos.
    const d = b - a;
    const r = a + d * frac;
    return if (frac >= 0.5) b - d * (1.0 - frac) else r;
}
fn __zy_arr_median(a: anytype) f64 {
    return __arr_quantile_sorted(__arr_sorted_f(a), 0.5);
}
fn __zy_arr_percentile(a: anytype, q: anytype) f64 {
    const qq = __arr_f(q);
    if (qq < 0 or qq > 100) @panic("ValueError: Percentiles must be in the range [0, 100]");
    return __arr_quantile_sorted(__arr_sorted_f(a), qq / 100.0);
}
fn __zy_arr_quantile(a: anytype, q: anytype) f64 {
    const qq = __arr_f(q);
    if (qq < 0 or qq > 1) @panic("ValueError: Quantiles must be in the range [0, 1]");
    return __arr_quantile_sorted(__arr_sorted_f(a), qq);
}

/// `math.diff(a)`: diferencias consecutivas a lo largo del último eje.
fn __zy_arr_diff(a_in: anytype) @TypeOf(a_in) {
    const A = @TypeOf(a_in);
    const N = A.ndim;
    const a = a_in.contiguous();
    const n = a.shape[N - 1];
    var shape = a.shape;
    shape[N - 1] = if (n > 0) n - 1 else 0;
    const out = A.alloc(shape);
    const rows = if (n == 0) 0 else a.size() / n;
    const m = shape[N - 1];
    for (0..rows) |r| {
        const src = a.data + r * n;
        const dst = out.data + r * m;
        for (0..m) |i| dst[i] = if (comptime __arr_isF(A.Elem)) src[i + 1] - src[i] else if (A.Elem == bool) (src[i + 1] != src[i]) else src[i + 1] -% src[i];
    }
    return out;
}

/// `math.trace(a)`: la suma de la diagonal.
fn __zy_arr_trace(a: anytype) __ArrPy(__ArrAcc(.sum, @TypeOf(a).Elem)) {
    const R = __ArrAcc(.sum, @TypeOf(a).Elem);
    var s: R = 0;
    const n = @min(a.shape[0], a.shape[1]);
    for (0..n) |i| {
        const v = __arr_cv(R, a.at(.{ i, i }).*);
        if (comptime __arr_isF(R)) s += v else s +%= v;
    }
    return __arr_py(s);
}

/// `math.flip(a)`: todos los ejes al revés (una vista).
fn __zy_arr_flip(a: anytype) @TypeOf(a) {
    const A = @TypeOf(a);
    var out = a;
    var off: isize = 0;
    inline for (0..A.ndim) |d| {
        if (a.shape[d] > 0) off += @as(isize, @intCast(a.shape[d] - 1)) * a.strides[d];
        out.strides[d] = -a.strides[d];
    }
    out.data = __arr_off(A.Elem, a.data, off);
    return out;
}

/// `math.tile(a, n)` y `math.repeat(a, n)` (sobre el array aplanado).
fn __zy_arr_tile(a_in: anytype, reps: anytype) ZyNd(@TypeOf(a_in).Elem, 1) {
    const a = __zy_arr_ravel(a_in);
    const r = __arr_dim(reps);
    const n = a.shape[0];
    const out = ZyNd(@TypeOf(a_in).Elem, 1).alloc(.{n * r});
    for (0..r) |k| @memcpy(out.data[k * n .. (k + 1) * n], a.data[0..n]);
    return out;
}
fn __zy_arr_repeat(a_in: anytype, reps: anytype) ZyNd(@TypeOf(a_in).Elem, 1) {
    const a = __zy_arr_ravel(a_in);
    const r = __arr_dim(reps);
    const n = a.shape[0];
    const out = ZyNd(@TypeOf(a_in).Elem, 1).alloc(.{n * r});
    for (0..n) |i| @memset(out.data[i * r .. (i + 1) * r], a.data[i]);
    return out;
}

/// `math.meshgrid(x, y)`: (X, Y) con forma (len(y), len(x)).
fn __zy_arr_meshgrid(x_in: anytype, y_in: anytype) struct { ZyNd(@TypeOf(x_in).Elem, 2), ZyNd(@TypeOf(y_in).Elem, 2) } {
    const x = __zy_arr_ravel(x_in);
    const y = __zy_arr_ravel(y_in);
    const nx = x.shape[0];
    const ny = y.shape[0];
    const X = ZyNd(@TypeOf(x_in).Elem, 2).alloc(.{ ny, nx });
    const Y = ZyNd(@TypeOf(y_in).Elem, 2).alloc(.{ ny, nx });
    for (0..ny) |i| {
        @memcpy(X.data[i * nx .. (i + 1) * nx], x.data[0..nx]);
        @memset(Y.data[i * nx .. (i + 1) * nx], y.data[i]);
    }
    return .{ X, Y };
}

/// `math.nonzero(a)`: los índices de los elementos no nulos, uno por eje.
fn __zy_arr_nonzero(a: anytype) __ArrNonzeroT(@TypeOf(a).ndim) {
    const A = @TypeOf(a);
    const N = A.ndim;
    // An array of a rank known when it runs: the indices of its axes first,
    // as many as it has (its shape is kept at the end of `shape`; the rest
    // of the tuple, empty).
    if (comptime N == __arr_DYN) {
        var out: __ArrNonzeroT(N) = undefined;
        inline for (0..N) |d| out[d] = ZyNd(i64, 1).alloc(.{0});
        inline for (1..__arr_DYN) |r| {
            if (a.rank == r) {
                const t = __zy_arr_nonzero(__arr_dyn_view(r, a));
                inline for (0..r) |d| out[d] = t[d];
            }
        }
        return out;
    }
    const cnt: usize = @intCast(__arr_reduce_shape(.count, A.Elem, N, .{a}, a.shape, __ArrId));
    var out: __ArrNonzeroT(N) = undefined;
    inline for (0..N) |d| out[d] = ZyNd(i64, 1).alloc(.{cnt});
    var idx: [N]usize = .{0} ** N;
    var k: usize = 0;
    const total = a.size();
    var t: usize = 0;
    while (t < total) : (t += 1) {
        if (__arr_cv(bool, a.at(idx).*)) {
            inline for (0..N) |d| out[d].data[k] = @intCast(idx[d]);
            k += 1;
        }
        var d: usize = N;
        while (d > 0) {
            d -= 1;
            idx[d] += 1;
            if (idx[d] < a.shape[d]) break;
            idx[d] = 0;
        }
    }
    return out;
}
fn __ArrNonzeroT(comptime N: usize) type {
    const ts: [N]type = .{ZyNd(i64, 1)} ** N;
    return @Tuple(&ts);
}
fn __zy_arr_argwhere(a: anytype) ZyNd(i64, 2) {
    const N = @TypeOf(a).ndim;
    const nz = __zy_arr_nonzero(a);
    const cnt = nz[0].shape[0];
    const out = ZyNd(i64, 2).alloc(.{ cnt, N });
    for (0..cnt) |i| {
        inline for (0..N) |d| out.data[i * N + d] = nz[d].data[i];
    }
    return out;
}

/// `math.linalg.norm(a, axis=k)`.
fn __zy_arr_norm_axis(a: anytype, axis: anytype) ZyNd(f64, @TypeOf(a).ndim - 1) {
    const sq = __zy_arr_map(f64, @TypeOf(a).ndim, .{a}, __ArrSqK);
    const s = __zy_arr_red_axis(.sum, sq, axis);
    return __zy_arr_map(f64, @TypeOf(a).ndim - 1, .{s}, __ArrSqrtK);
}
const __ArrSqrtK = struct {
    pub const vec = true;
    pub fn F(comptime L: usize) type {
        _ = L;
        return struct {
            inline fn f(x: anytype) @TypeOf(x) {
                return @sqrt(x);
            }
        };
    }
};

// ── .npy files (math.save / math.load) ─────────────────────────────

fn __arr_npy_read_all(path: []const u8) []u8 {
    const z = __zy_str_alloc().dupeZ(u8, path) catch @panic("MemoryError");
    const f = std.c.fopen(z.ptr, "rb") orelse {
        __zy_open_err(path) catch {};
        __zy_unhandled();
    };
    defer _ = std.c.fclose(f);
    _ = __zy_c_fseek(@ptrCast(f), 0, 2);
    const n: usize = @intCast(@max(__zy_c_ftell(@ptrCast(f)), 0));
    _ = __zy_c_fseek(@ptrCast(f), 0, 0);
    const buf = __zy_gc_atomic.alloc(u8, @max(n, 1)) catch @panic("MemoryError");
    if (std.c.fread(buf.ptr, 1, n, f) != n) @panic("OSError: failed to read the file");
    return buf[0..n];
}

fn __arr_npy_bad(msg: []const u8) noreturn {
    var w = __ZyBuf{};
    w.print("ValueError: {s}", .{msg});
    @panic(__zy_str_dupe(w.bytes()));
}

/// The value of `'key':` in the header's dict text.
fn __arr_npy_field(hdr: []const u8, key: []const u8) []const u8 {
    var i: usize = 0;
    while (i + key.len + 2 <= hdr.len) : (i += 1) {
        if ((hdr[i] == '\'' or hdr[i] == '"') and std.mem.startsWith(u8, hdr[i + 1 ..], key) and i + 1 + key.len < hdr.len and hdr[i + 1 + key.len] == hdr[i]) {
            var j = i + 2 + key.len;
            while (j < hdr.len and (hdr[j] == ':' or hdr[j] == ' ')) j += 1;
            return hdr[j..];
        }
    }
    __arr_npy_bad("the header of the .npy file has no such field");
}

/// One element of the file as a float64 (any fixed-size number type the
/// file names, in either byte order).
inline fn __arr_npy_elem(comptime E: type, p: []const u8, swap: bool) f64 {
    var raw: [@sizeOf(E)]u8 = p[0..@sizeOf(E)].*;
    if (swap) std.mem.reverse(u8, &raw);
    const v: E = @bitCast(raw);
    if (comptime @typeInfo(E) == .float) return @floatCast(v);
    if (comptime E == u8 or @typeInfo(E) == .int) return @floatFromInt(v);
    unreachable;
}

/// `math.load(path)`: the array a `.npy` file holds (versions 1 to 3, C or
/// Fortran order, any byte order), as float64; a dtype with no exact value
/// there (complex numbers, objects, text) is a ValueError.
fn __zy_arr_load(path_in: anytype) ZyNd(f64, __arr_DYN) {
    const path: []const u8 = __zy_path_of(path_in) catch __zy_unhandled();
    const data = __arr_npy_read_all(path);
    if (data.len < 10 or !std.mem.eql(u8, data[0..6], "\x93NUMPY")) __arr_npy_bad("the file is not a .npy file");
    const major = data[6];
    var hlen: usize = undefined;
    var start: usize = undefined;
    if (major == 1) {
        hlen = std.mem.readInt(u16, data[8..10], .little);
        start = 10;
    } else {
        if (data.len < 12) __arr_npy_bad("the file is not a .npy file");
        hlen = std.mem.readInt(u32, data[8..12], .little);
        start = 12;
    }
    if (start + hlen > data.len) __arr_npy_bad("the header of the .npy file is cut short");
    const hdr = data[start .. start + hlen];
    const body = data[start + hlen ..];
    // 'descr': '<f8'
    const dv = __arr_npy_field(hdr, "descr");
    if (dv.len < 4 or (dv[0] != '\'' and dv[0] != '"')) __arr_npy_bad("only .npy files of a simple number type can be loaded");
    const order = dv[1];
    const kind = dv[2];
    var size: usize = 0;
    var k: usize = 3;
    while (k < dv.len and dv[k] >= '0' and dv[k] <= '9') : (k += 1) size = size * 10 + (dv[k] - '0');
    const swap = (order == '>' and @import("builtin").cpu.arch.endian() == .little) or (order == '<' and @import("builtin").cpu.arch.endian() == .big);
    const fortran = std.mem.startsWith(u8, __arr_npy_field(hdr, "fortran_order"), "True");
    // 'shape': (169, 11)
    const sv = __arr_npy_field(hdr, "shape");
    var dims: [__arr_DYN]usize = undefined;
    var nd: usize = 0;
    var q: usize = 1;
    while (q < sv.len and sv[q] != ')') {
        if (sv[q] >= '0' and sv[q] <= '9') {
            var x: usize = 0;
            while (q < sv.len and sv[q] >= '0' and sv[q] <= '9') : (q += 1) x = x * 10 + (sv[q] - '0');
            if (nd == __arr_DYN) __arr_npy_bad("maximum supported dimension for an ndarray is 8");
            dims[nd] = x;
            nd += 1;
        } else q += 1;
    }
    var shape: [__arr_DYN]usize = @splat(1);
    for (0..nd) |i| shape[__arr_DYN - nd + i] = dims[i];
    var out = ZyNd(f64, __arr_DYN).alloc(shape);
    out.rank = @intCast(nd);
    const total = out.size();
    if (body.len < total * size) __arr_npy_bad("the data of the .npy file is cut short");
    var vals = __zy_gc_atomic.alloc(f64, @max(total, 1)) catch @panic("MemoryError");
    for (0..total) |i| {
        const p = body[i * size ..];
        vals[i] = switch (kind) {
            'f' => switch (size) {
                2 => __arr_npy_elem(f16, p, swap),
                4 => __arr_npy_elem(f32, p, swap),
                8 => __arr_npy_elem(f64, p, swap),
                else => __arr_npy_bad("only .npy files of a simple number type can be loaded"),
            },
            'i' => switch (size) {
                1 => __arr_npy_elem(i8, p, swap),
                2 => __arr_npy_elem(i16, p, swap),
                4 => __arr_npy_elem(i32, p, swap),
                8 => __arr_npy_elem(i64, p, swap),
                else => __arr_npy_bad("only .npy files of a simple number type can be loaded"),
            },
            'u' => switch (size) {
                1 => __arr_npy_elem(u8, p, swap),
                2 => __arr_npy_elem(u16, p, swap),
                4 => __arr_npy_elem(u32, p, swap),
                8 => __arr_npy_elem(u64, p, swap),
                else => __arr_npy_bad("only .npy files of a simple number type can be loaded"),
            },
            'b' => if (p[0] != 0) 1.0 else 0.0,
            else => __arr_npy_bad("only .npy files of a simple number type can be loaded"),
        };
    }
    if (!fortran or nd < 2) {
        @memcpy(out.flat(), vals[0..total]);
    } else {
        // Fortran order: the first axis varies fastest in the file.
        var co: [__arr_DYN]usize = @splat(0);
        for (0..total) |i| {
            var off: usize = 0;
            var mul: usize = 1;
            for (0..nd) |a| {
                off += co[a] * mul;
                mul *= dims[a];
            }
            out.flat()[i] = vals[off];
            var a: usize = nd;
            while (a > 0) {
                a -= 1;
                co[a] += 1;
                if (co[a] < dims[a]) break;
                co[a] = 0;
            }
        }
    }
    return out;
}

fn __arr_npy_descr(comptime T: type) []const u8 {
    const le = @import("builtin").cpu.arch.endian() == .little;
    return switch (T) {
        f64 => if (le) "<f8" else ">f8",
        f32 => if (le) "<f4" else ">f4",
        f16 => if (le) "<f2" else ">f2",
        i64 => if (le) "<i8" else ">i8",
        i32 => if (le) "<i4" else ">i4",
        i16 => if (le) "<i2" else ">i2",
        u16 => if (le) "<u2" else ">u2",
        u32 => if (le) "<u4" else ">u4",
        u8 => "|u1",
        bool => "|b1",
        else => @compileError("math.save: this dtype cannot be saved"),
    };
}

/// `math.save(path, a)`: `a` in a `.npy` file (version 1, C order, the
/// header padded to 64 bytes as the original writes it); `.npy` is added to
/// a name without it.
fn __zy_arr_save(path_in: anytype, a: anytype) void {
    const A = @TypeOf(a);
    const path0: []const u8 = __zy_path_of(path_in) catch __zy_unhandled();
    const path = if (std.mem.endsWith(u8, path0, ".npy")) path0 else std.mem.concat(__zy_str_alloc(), u8, &.{ path0, ".npy" }) catch @panic("MemoryError");
    var hdr = __ZyBuf{};
    hdr.print("{{'descr': '{s}', 'fortran_order': False, 'shape': (", .{__arr_npy_descr(A.Elem)});
    const rank: usize = if (comptime A.ndim == __arr_DYN) a.rank else A.ndim;
    const first = A.ndim - rank;
    for (0..rank) |i| {
        if (i > 0) hdr.writeAll(", ");
        hdr.print("{d}", .{a.shape[first + i]});
    }
    if (rank == 1) hdr.writeAll(",");
    hdr.writeAll("), }");
    // Magic (6) + version (2) + length (2) + header + '\n', to a multiple of 64.
    const used = 10 + hdr.bytes().len + 1;
    const pad = (64 - used % 64) % 64;
    for (0..pad) |_| hdr.writeAll(" ");
    hdr.writeAll("\n");
    const h = hdr.bytes();
    const z = __zy_str_alloc().dupeZ(u8, path) catch @panic("MemoryError");
    const f = std.c.fopen(z.ptr, "wb") orelse {
        __zy_open_err(path) catch {};
        __zy_unhandled();
    };
    defer _ = std.c.fclose(f);
    var pre: [10]u8 = .{ 0x93, 'N', 'U', 'M', 'P', 'Y', 1, 0, 0, 0 };
    std.mem.writeInt(u16, pre[8..10], @intCast(h.len), .little);
    _ = std.c.fwrite(&pre, 1, 10, f);
    _ = std.c.fwrite(h.ptr, 1, h.len, f);
    const c = a.contiguous();
    const n = c.size();
    _ = std.c.fwrite(@ptrCast(c.data), @sizeOf(A.Elem), n, f);
}

// ── Functions the solver port needed (take/put along an axis, nan-aware
// reductions, weighted averages, tensordot, index helpers, leggauss) ──

/// `math.bincount(x, weights=w, minlength=m)`: the sum of the weights of
/// each value (float64).
fn __zy_arr_bincount_w(x_in: anytype, w_in: anytype, minlength: anytype) ZyNd(f64, 1) {
    const x = __zy_arr_ravel(x_in);
    const w = __zy_arr_ravel(w_in);
    const n = x.shape[0];
    if (w.shape[0] != n) @panic("ValueError: The weights and list don't have the same length.");
    var top: i64 = -1;
    for (0..n) |i| {
        const v = __arr_cv(i64, x.at(.{i}).*);
        if (v < 0) @panic("ValueError: 'list' argument must have no negative elements");
        if (v > top) top = v;
    }
    const m: usize = @max(@as(usize, @intCast(top + 1)), @as(usize, @intCast(__arr_i(minlength))));
    const out = __zy_arr_zeros(f64, 1, .{m});
    for (0..n) |i| __arr_px(out.data, __arr_cv(i64, x.at(.{i}).*)).* += __arr_f(w.at(.{i}).*);
    return out;
}

fn __arr_axis_of(comptime N: usize, axis_in: anytype) usize {
    var ax = __arr_i(axis_in);
    if (ax < 0) ax += @intCast(N);
    if (ax < 0 or ax >= @as(i64, @intCast(N))) @panic("AxisError: axis is out of bounds for array");
    return @intCast(ax);
}

/// `math.take_along_axis(a, idx, axis)`: along `axis`, the elements `idx`
/// names; on the other axes `a` and `idx` broadcast.
fn __zy_arr_take_along_axis(a: anytype, idx: anytype, axis_in: anytype) ZyNd(@TypeOf(a).Elem, @TypeOf(a).ndim) {
    const A = @TypeOf(a);
    const N = A.ndim;
    // Indices of no fixed type, or of a rank known when it runs: at `a`'s.
    if (comptime @TypeOf(idx) == ZyAny) return __zy_arr_take_along_axis(a, __zy_arr_from_any(i64, idx), axis_in);
    if (comptime @TypeOf(idx).ndim == __arr_DYN and N != __arr_DYN) {
        if (idx.rank != N) @panic("ValueError: `indices` and `arr` must have the same number of dimensions");
        return __zy_arr_take_along_axis(a, __arr_dyn_view(N, idx), axis_in);
    }
    if (comptime @TypeOf(idx).ndim != N) @compileError("math.take_along_axis: `indices` and `arr` must have the same number of dimensions");
    const ax = __arr_axis_of(N, axis_in);
    var shape: [N]usize = undefined;
    for (0..N) |d| {
        if (d == ax) {
            shape[d] = idx.shape[d];
        } else if (a.shape[d] == idx.shape[d] or idx.shape[d] == 1) {
            shape[d] = a.shape[d];
        } else if (a.shape[d] == 1) {
            shape[d] = idx.shape[d];
        } else @panic("ValueError: shape mismatch: indexing arrays could not be broadcast together");
    }
    const out = ZyNd(A.Elem, N).alloc(shape);
    var co: [N]usize = @splat(0);
    const total = out.size();
    for (0..total) |r| {
        var io: isize = 0;
        var ao: isize = 0;
        for (0..N) |d| {
            const ci = if (idx.shape[d] == 1) 0 else co[d];
            io += @as(isize, @intCast(ci)) * idx.strides[d];
            if (d != ax) ao += @as(isize, @intCast(if (a.shape[d] == 1) 0 else co[d])) * a.strides[d];
        }
        const k = __arr_norm_index(__arr_px(idx.data, io).*, ax, a.shape[ax]);
        ao += @as(isize, @intCast(k)) * a.strides[ax];
        out.data[r] = __arr_px(a.data, ao).*;
        var q: usize = N;
        while (q > 0) {
            q -= 1;
            co[q] += 1;
            if (co[q] < shape[q]) break;
            co[q] = 0;
        }
    }
    return out;
}

/// `math.put_along_axis(a, idx, vals, axis)`: in place, the elements `idx`
/// names along `axis` set from `vals` (broadcast).
fn __zy_arr_put_along_axis(a: anytype, idx: anytype, vals: anytype, axis_in: anytype) void {
    const A = @TypeOf(a);
    const N = A.ndim;
    if (comptime @TypeOf(idx) == ZyAny) return __zy_arr_put_along_axis(a, __zy_arr_from_any(i64, idx), vals, axis_in);
    if (comptime @TypeOf(idx).ndim == __arr_DYN and N != __arr_DYN) {
        if (idx.rank != N) @panic("ValueError: `indices` and `arr` must have the same number of dimensions");
        return __zy_arr_put_along_axis(a, __arr_dyn_view(N, idx), vals, axis_in);
    }
    if (comptime @TypeOf(idx).ndim != N) @compileError("math.put_along_axis: `indices` and `arr` must have the same number of dimensions");
    const ax = __arr_axis_of(N, axis_in);
    const V = @TypeOf(vals);
    var co: [N]usize = @splat(0);
    var total: usize = 1;
    for (0..N) |d| total *= idx.shape[d];
    for (0..total) |_| {
        var io: isize = 0;
        var ao: isize = 0;
        for (0..N) |d| {
            io += @as(isize, @intCast(co[d])) * idx.strides[d];
            if (d != ax) ao += @as(isize, @intCast(co[d])) * a.strides[d];
        }
        const k = __arr_norm_index(__arr_px(idx.data, io).*, ax, a.shape[ax]);
        ao += @as(isize, @intCast(k)) * a.strides[ax];
        const v = if (comptime __arr_isNd(V)) blk: {
            const K = V.ndim;
            var vo: isize = 0;
            inline for (0..K) |q| {
                const c = if (vals.shape[q] == 1) 0 else co[N - K + q];
                vo += @as(isize, @intCast(c)) * vals.strides[q];
            }
            break :blk __arr_cv(A.Elem, __arr_px(vals.data, vo).*);
        } else __arr_cv(A.Elem, __arr_sc(vals));
        __arr_px(a.data, ao).* = v;
        var q: usize = N;
        while (q > 0) {
            q -= 1;
            co[q] += 1;
            if (co[q] < idx.shape[q]) break;
            co[q] = 0;
        }
    }
}

/// `math.nan_to_num(x, nan=0.0, posinf=None, neginf=None)`: a copy with NaN
/// and the infinities replaced (by default the largest finite values).
fn __zy_arr_nan_to_num(x: anytype, nan_v: anytype, posinf: anytype, neginf: anytype) ZyNd(@TypeOf(x).Elem, @TypeOf(x).ndim) {
    const X = @TypeOf(x);
    const T = X.Elem;
    var out = __zy_arr_copy(x);
    if (comptime !__arr_isF(T)) return out;
    const nv: T = @floatCast(__arr_f(nan_v));
    const pv: T = if (comptime @TypeOf(posinf) == @TypeOf(null)) std.math.floatMax(T) else @floatCast(__arr_f(posinf));
    const mv: T = if (comptime @TypeOf(neginf) == @TypeOf(null)) -std.math.floatMax(T) else @floatCast(__arr_f(neginf));
    for (out.flat()) |*e| {
        if (std.math.isNan(e.*)) {
            e.* = nv;
        } else if (std.math.isInf(e.*)) e.* = if (e.* > 0) pv else mv;
    }
    return out;
}

fn __ArrNanRes(comptime T: type) type {
    return if (__arr_isF(T)) f64 else ZyInt;
}

/// `math.nanmax(a)`: the largest element, NaN left out (NaN if all are).
fn __zy_arr_nanmax(a: anytype) __ArrNanRes(@TypeOf(a).Elem) {
    return __arr_nan_ext(a, true);
}
/// `math.nanmin(a)`: the smallest element, NaN left out (NaN if all are).
fn __zy_arr_nanmin(a: anytype) __ArrNanRes(@TypeOf(a).Elem) {
    return __arr_nan_ext(a, false);
}
fn __arr_nan_ext(a: anytype, comptime max: bool) __ArrNanRes(@TypeOf(a).Elem) {
    const T = @TypeOf(a).Elem;
    const c = a.contiguous();
    const xs = c.data[0..c.size()];
    if (xs.len == 0) @panic("ValueError: zero-size array to reduction operation " ++ (if (max) "fmax" else "fmin") ++ " which has no identity");
    if (comptime __arr_isF(T)) {
        var best: f64 = std.math.nan(f64);
        for (xs) |e| {
            const v: f64 = @floatCast(e);
            if (std.math.isNan(v)) continue;
            if (std.math.isNan(best) or (if (max) v > best else v < best)) best = v;
        }
        return best;
    } else {
        var best: i64 = __arr_i(xs[0]);
        for (xs) |e| best = if (max) @max(best, __arr_i(e)) else @min(best, __arr_i(e));
        return ZyInt.fromI64(best);
    }
}

/// `math.nanmean(a)`: the mean of what is not NaN (NaN if nothing is), of
/// a float array's own precision (a float32 one's mean is a float32).
fn __zy_arr_nanmean(a: anytype) f64 {
    const c = a.contiguous();
    var s: f64 = 0;
    var n: usize = 0;
    for (c.data[0..c.size()]) |e| {
        const v = __arr_f(e);
        if (std.math.isNan(v)) continue;
        s += v;
        n += 1;
    }
    if (n == 0) return std.math.nan(f64);
    const m = s / @as(f64, @floatFromInt(n));
    const E = @TypeOf(a).Elem;
    return if (comptime __arr_isF(E)) @floatCast(@as(E, @floatCast(m))) else m;
}

/// `math.nansum(a)`: the sum, NaN counted as 0.
fn __zy_arr_nansum(a: anytype) __ArrNanRes(@TypeOf(a).Elem) {
    const T = @TypeOf(a).Elem;
    const c = a.contiguous();
    const xs = c.data[0..c.size()];
    if (comptime __arr_isF(T)) {
        var s: f64 = 0;
        for (xs) |e| {
            const v: f64 = @floatCast(e);
            if (!std.math.isNan(v)) s += v;
        }
        return s;
    } else {
        var s: i64 = 0;
        for (xs) |e| s += __arr_i(e);
        return ZyInt.fromI64(s);
    }
}

/// Item `k` of a vector of weights (of one of any rank too: its last axis).
fn __arr_weight_at(w: anytype, k: usize) f64 {
    const st = if (comptime @TypeOf(w).ndim == __arr_DYN) w.strides[__arr_DYN - 1] else w.strides[0];
    return __arr_f(__arr_px(w.data, @as(isize, @intCast(k)) * st).*);
}

/// `math.average(a, axis=k, weights=w)`: the (weighted) mean along `axis`;
/// `w` is None or a vector as long as that axis (or of `a`'s shape).
/// (Of an array of any rank: one of any rank, its rank less one.)
fn __zy_arr_average(comptime R: type, a: anytype, axis_in: anytype, w: anytype) ZyNd(R, if (@TypeOf(a).ndim == __arr_DYN) __arr_DYN else @TypeOf(a).ndim - 1) {
    const A = @TypeOf(a);
    if (comptime A.ndim == __arr_DYN) {
        inline for (1..__arr_DYN) |r| {
            if (a.rank == r) return __arr_to_dyn(__zy_arr_average(R, __arr_dyn_view(r, a), axis_in, w));
        }
        @panic("AxisError: axis is out of bounds for array of dimension 0");
    }
    const N = A.ndim;
    const ax = __arr_axis_of(N, axis_in);
    var shape: [N - 1]usize = undefined;
    // (A vector gives an array of rank 0: no shape.)
    if (comptime N > 1) {
        var o: usize = 0;
        for (0..N) |d| if (d != ax) {
            shape[o] = a.shape[d];
            o += 1;
        };
    }
    const out = ZyNd(R, N - 1).alloc(shape);
    const W = @TypeOf(w);
    const has_w = comptime W != @TypeOf(null) and !(@typeInfo(W) == .optional and @typeInfo(W).optional.child == void);
    const wv = if (comptime @typeInfo(W) == .optional) w else w;
    const n = a.shape[ax];
    if (n == 0) @panic("ZeroDivisionError: division by zero");
    var co: [N]usize = @splat(0);
    for (0..out.size()) |r| {
        var num: f64 = 0;
        var den: f64 = 0;
        for (0..n) |k| {
            co[ax] = k;
            var off: isize = 0;
            for (0..N) |d| off += @as(isize, @intCast(co[d])) * a.strides[d];
            const x = __arr_f(__arr_px(a.data, off).*);
            var wk: f64 = 1.0;
            if (comptime has_w) {
                if (comptime @typeInfo(W) == .optional) {
                    if (wv) |ww| wk = __arr_weight_at(ww, k);
                } else wk = __arr_weight_at(wv, k);
            }
            num += x * wk;
            den += wk;
        }
        if (den == 0) @panic("ZeroDivisionError: Weights sum to zero, can't be normalized");
        out.data[r] = @floatCast(num / den);
        co[ax] = 0;
        var q: usize = N;
        while (q > 0) {
            q -= 1;
            if (q == ax) continue;
            co[q] += 1;
            if (co[q] < a.shape[q]) break;
            co[q] = 0;
        }
    }
    return out;
}

/// `math.tensordot(a, b, axes=(i, j))`: the sum over axis i of `a` and axis
/// j of `b`; the other axes of `a`, then those of `b`.
fn __zy_arr_tensordot(comptime R: type, a: anytype, b: anytype, ia_in: anytype, ib_in: anytype) ZyNd(R, @TypeOf(a).ndim + @TypeOf(b).ndim - 2) {
    const NA = @TypeOf(a).ndim;
    const NB = @TypeOf(b).ndim;
    const M = NA + NB - 2;
    const ia = __arr_axis_of(NA, ia_in);
    const ib = __arr_axis_of(NB, ib_in);
    const K = a.shape[ia];
    if (b.shape[ib] != K) @panic("ValueError: shape-mismatch for sum");
    var shape: [M]usize = undefined;
    var o: usize = 0;
    for (0..NA) |d| if (d != ia) {
        shape[o] = a.shape[d];
        o += 1;
    };
    for (0..NB) |d| if (d != ib) {
        shape[o] = b.shape[d];
        o += 1;
    };
    const out = ZyNd(R, M).alloc(shape);
    var co: [M]usize = @splat(0);
    for (0..out.size()) |r| {
        var abase: isize = 0;
        var bbase: isize = 0;
        var q: usize = 0;
        for (0..NA) |d| if (d != ia) {
            abase += @as(isize, @intCast(co[q])) * a.strides[d];
            q += 1;
        };
        for (0..NB) |d| if (d != ib) {
            bbase += @as(isize, @intCast(co[q])) * b.strides[d];
            q += 1;
        };
        var s: f64 = 0;
        for (0..K) |k| {
            const ki: isize = @intCast(k);
            s += __arr_f(__arr_px(a.data, abase + ki * a.strides[ia]).*) * __arr_f(__arr_px(b.data, bbase + ki * b.strides[ib]).*);
        }
        out.data[r] = @floatCast(s);
        var z: usize = M;
        while (z > 0) {
            z -= 1;
            co[z] += 1;
            if (co[z] < shape[z]) break;
            co[z] = 0;
        }
    }
    return out;
}

/// `math.triu_indices(n, k=0)`: the rows and the columns of the upper
/// triangle from the k-th diagonal, row by row.
fn __zy_arr_triu_indices(n_in: anytype, k_in: anytype) @Tuple(&.{ ZyNd(i64, 1), ZyNd(i64, 1) }) {
    const n: i64 = __arr_i(n_in);
    const k: i64 = __arr_i(k_in);
    var cnt: usize = 0;
    var i: i64 = 0;
    while (i < n) : (i += 1) {
        const j0 = @max(i + k, 0);
        if (j0 < n) cnt += @intCast(n - j0);
    }
    const rows = ZyNd(i64, 1).alloc(.{cnt});
    const cols = ZyNd(i64, 1).alloc(.{cnt});
    var p: usize = 0;
    i = 0;
    while (i < n) : (i += 1) {
        var j = @max(i + k, 0);
        while (j < n) : (j += 1) {
            rows.data[p] = i;
            cols.data[p] = j;
            p += 1;
        }
    }
    return .{ rows, cols };
}

/// `math.ix_(a, b)`: `a` as a column and `b` as a row, to index the grid
/// they make (`m[math.ix_(r, c)]`).
fn __zy_arr_ix2(a_in: anytype, b_in: anytype) @Tuple(&.{ ZyNd(@TypeOf(a_in).Elem, 2), ZyNd(@TypeOf(b_in).Elem, 2) }) {
    const a = a_in.contiguous();
    const b = b_in.contiguous();
    const ca = ZyNd(@TypeOf(a_in).Elem, 2){ .data = a.data, .shape = .{ a.shape[0], 1 }, .strides = .{ 1, 1 } };
    const rb = ZyNd(@TypeOf(b_in).Elem, 2){ .data = b.data, .shape = .{ 1, b.shape[0] }, .strides = .{ 1, 1 } };
    return .{ ca, rb };
}

/// `math.broadcast_to(a, shape)`: a read-only view of `a` with that shape
/// (the new or unit axes repeat it).
fn __zy_arr_broadcast_to(comptime M: usize, a: anytype, shape_in: anytype) ZyNd(@TypeOf(a).Elem, M) {
    const N = @TypeOf(a).ndim;
    // (Of an array of rank known when it runs: at that rank, which may not
    // be more than the shape's.)
    if (comptime N == __arr_DYN and M != __arr_DYN) {
        inline for (0..M + 1) |r| {
            if (a.rank == r) return __zy_arr_broadcast_to(M, __arr_dyn_view(r, a), shape_in);
        }
        @panic("ValueError: input operand has more dimensions than allowed by the axis remapping");
    }
    if (comptime N > M) @compileError("math.broadcast_to: the shape has fewer dimensions than the array");
    const shape = __arr_shape(M, shape_in);
    var st: [M]isize = @splat(0);
    inline for (0..N) |q| {
        const d = M - N + q;
        if (a.shape[q] == shape[d]) {
            st[d] = a.strides[q];
        } else if (a.shape[q] != 1) @panic("ValueError: operands could not be broadcast together with remapped shapes");
    }
    return .{ .data = a.data, .shape = shape, .strides = st };
}

/// `math.polynomial.legendre.leggauss(n)`: the n Gauss-Legendre nodes on
/// [-1, 1] (ascending) and their weights.
fn __zy_arr_leggauss(n_in: anytype) @Tuple(&.{ ZyNd(f64, 1), ZyNd(f64, 1) }) {
    const n_i = __arr_i(n_in);
    if (n_i < 1) @panic("ValueError: deg must be a positive integer");
    const n: usize = @intCast(n_i);
    const xs = ZyNd(f64, 1).alloc(.{n});
    const ws = ZyNd(f64, 1).alloc(.{n});
    const nf: f64 = @floatFromInt(n);
    for (0..n) |i| {
        // Newton's method on P_n from the classic first guess.
        var x = @cos(std.math.pi * (@as(f64, @floatFromInt(i)) + 0.75) / (nf + 0.5));
        var dp: f64 = 0;
        var it: usize = 0;
        while (it < 100) : (it += 1) {
            var p0: f64 = 1.0;
            var p1: f64 = x;
            var k: usize = 2;
            while (k <= n) : (k += 1) {
                const kf: f64 = @floatFromInt(k);
                const p2 = ((2.0 * kf - 1.0) * x * p1 - (kf - 1.0) * p0) / kf;
                p0 = p1;
                p1 = p2;
            }
            const pn = if (n == 1) x else p1;
            const pm = if (n == 1) 1.0 else p0;
            dp = nf * (x * pn - pm) / (x * x - 1.0);
            const dx = pn / dp;
            x -= dx;
            if (@abs(dx) < 1e-16) break;
        }
        // Ascending order: the guesses go from +1 down.
        xs.data[n - 1 - i] = x;
        ws.data[n - 1 - i] = 2.0 / ((1.0 - x * x) * dp * dp);
    }
    return .{ xs, ws };
}

/// `a.view(dtype)`: the same memory read as another dtype of the same size.
fn __zy_arr_view(comptime T: type, a: anytype) ZyNd(T, @TypeOf(a).ndim) {
    const A = @TypeOf(a);
    if (comptime @sizeOf(T) != @sizeOf(A.Elem)) @compileError("math: view to a dtype of another size");
    var out: ZyNd(T, A.ndim) = .{ .data = @ptrCast(@alignCast(a.data)), .shape = a.shape, .strides = a.strides };
    out.rank = a.rank;
    return out;
}

/// An array into a variable or field of another array type (one that holds
/// arrays of both: the promoted dtype, or any rank): converted, a copy when
/// the dtype changes (as `astype`), the same memory otherwise.
fn __arr_nd_conv(comptime T: type, x: anytype) T {
    const X = @TypeOf(x);
    if (comptime X == T) return x;
    if (comptime X.Elem == T.Elem) {
        if (comptime T.ndim == __arr_DYN) return __arr_to_dyn(x);
        if (comptime X.ndim == __arr_DYN) {
            if (x.rank != T.ndim) @panic("ValueError: the array has another number of dimensions");
            return __arr_dyn_view(T.ndim, x);
        }
        @compileError("math: no conversion between these arrays");
    }
    const same = __arr_nd_conv(ZyNd(X.Elem, T.ndim), x);
    var out = ZyNd(T.Elem, T.ndim).alloc(same.shape);
    out.rank = same.rank;
    const c = same.contiguous();
    for (c.data[0..c.size()], 0..) |v, i| out.data[i] = __arr_cv(T.Elem, v);
    return out;
}

/// `math.float32(x)`, `math.int64(x)`...: the number as that dtype (a
/// Python `int` for the integer ones, as reading an element gives).
fn __zy_arr_scalar_of(comptime T: type, x: anytype) __ArrPy(T) {
    const X = @TypeOf(x);
    if (comptime T == bool) {
        if (comptime X == ZyAny) return x.truthy();
        return __arr_f(x) != 0;
    }
    if (comptime __arr_isF(T)) return @floatCast(__arr_f(x));
    // An integer dtype: a float truncates toward zero; the value wraps to
    // the dtype's width, as the original does.
    const v: i64 = if (comptime X == ZyAny) (if (x == .float) @intFromFloat(@trunc(x.float)) else x.asI64()) else if (comptime @typeInfo(X) == .float or X == comptime_float) @intFromFloat(@trunc(x)) else __arr_i(x);
    const w: T = __arr_int_low(T, v);
    return __arr_py(w);
}

/// `math.asarray(v, dtype)` of a value of any type (nested lists or tuples of
/// numbers, as `json.loads` gives them): an array of that dtype and of the
/// rank the value has.
/// `math.f(v, ...)` with `v` a dynamic value: by what it holds when it
/// runs, as Python does. An array goes to its own methods by name (the
/// vtable's `call`, `ndCall`); a number or a list is first the array of it.
fn __zy_math_dyn(comptime name: []const u8, args: anytype, kw: ZyAny) ZyAny {
    const x0 = args[0].unview();
    // An object that is no array (a tensor of the program): its own method
    // of that name, as the library calls it (`math.tanh(t)` is `t.tanh()`).
    if (x0 == .obj and x0.obj.vt.nd_list == null) {
        var ms = ZyList(ZyAny).init();
        inline for (1..args.len) |i| ms.append(args[i]);
        return __zy_dyn_callmethod_star_try(x0, name, .{}, ZyAny{ .tuple = __zy_box_handle(ms) }, kw, null) catch __zy_unhandled();
    }
    const x = if (x0 == .obj and x0.obj.vt.nd_list != null) x0 else switch (x0) {
        .int => ZyAny.from(__zy_arr_from_any(i64, x0)),
        .boolean => ZyAny.from(__zy_arr_from_any(bool, x0)),
        else => ZyAny.from(__zy_arr_from_any(f64, x0)),
    };
    var rest = ZyList(ZyAny).init();
    inline for (1..args.len) |i| rest.append(args[i]);
    const c = x.obj.vt.call orelse @panic("TypeError: this value is not an array");
    const r = c(x.obj.ptr, name, .{ .tuple = __zy_box_handle(rest) }, kw) catch __zy_unhandled();
    // A number given (not an array): a number back, as `math`'s function of
    // a number gives (the array of rank 0 it went through, as its element).
    if (x0 != .obj) if (r == .obj) if (r.obj.vt.nd_list) |nl| {
        const v = nl(r.obj.ptr);
        if (v != .list and v != .tuple) return v;
    };
    return r;
}
/// `c ? x : y` of three items of one type (`math.where` on arrays held as
/// dynamic values: `c` is the condition in that type, true where not zero).
const __ArrSelK = struct {
    pub const vec = false;
    pub fn F(comptime L: usize) type {
        _ = L;
        return struct {
            inline fn f(c: anytype, x: @TypeOf(c), y: @TypeOf(c)) @TypeOf(c) {
                return if (c != 0) x else y;
            }
        };
    }
};
/// `a op b` with one of them an array held as a dynamic value (its vtable's
/// `binop`, `ndOp`): the other operand an array of the dtype the two give (a
/// Python int keeps the array's, a float makes it a float; another array of
/// the same dtype keeps it, else float64, or int64 for two integer ones;
/// true division of integers is float64), broadcast as the array's own
/// arithmetic. Null: an operator arrays do not take here, or an operand that
/// is no number nor array (Python's TypeError then).
fn __zy_arr_dyn_binop(x: anytype, other0: ZyAny, x_left: bool, op: u8) ?ZyAny {
    const E = @TypeOf(x).Elem;
    const o = other0.unview();
    const o_nd = o == .obj and o.obj.vt.nd_list != null;
    if (!o_nd and o != .int and o != .float and o != .boolean) return null;
    const o_dt: []const u8 = if (o_nd) blk: {
        const d = o.obj.vt.getattr(o.obj.ptr, "dtype") orelse break :blk "";
        break :blk if (d == .str) d.str else "";
    } else "";
    // Booleans with booleans: `&`/`*` both, `|`/`+` either, `^` one of
    // them, booleans as the library gives (other operators: as integers).
    if (comptime E == bool) if (o == .boolean or (o_nd and std.mem.eql(u8, o_dt, "bool"))) {
        inline for ("&|^+*") |c| if (op == c) {
            const od = if (o == .obj) __zy_arr_from_any(bool, o) else __arr_as_dyn(bool, o.boolean);
            return ZyAny.from(__zy_arr_map(bool, __arr_DYN, .{ __arr_to_dyn(x), od }, __ArrDynBoolK(c)));
        };
    };
    const e_float = comptime __arr_isF(E);
    const o_float = o == .float or (o_nd and std.mem.startsWith(u8, o_dt, "float"));
    const keep = E != bool and ((o_nd and std.mem.eql(u8, o_dt, __zy_arr_dtype_name(E))) or (!o_nd and (e_float or o != .float)));
    // (0: the array's own dtype, 1: float64, 2: int64.)
    var which: u8 = if (keep) 0 else if (e_float or o_float) 1 else 2;
    if (op == '/' and !(which == 0 and e_float) and which != 1) which = 1;
    return switch (which) {
        0 => if (comptime E == bool) null else __arr_dyn_binop_in(E, x, o, x_left, op),
        1 => __arr_dyn_binop_in(f64, x, o, x_left, op),
        else => __arr_dyn_binop_in(i64, x, o, x_left, op),
    };
}
fn __arr_dyn_binop_in(comptime T: type, x: anytype, o: ZyAny, x_left: bool, op: u8) ?ZyAny {
    const xd = __arr_to_dyn(__arr_as(T, x));
    const od = if (o == .obj) __zy_arr_from_any(T, o) else __arr_as_dyn(T, if (comptime __arr_isF(T)) @as(T, @floatCast(o.asF64())) else @as(T, @intCast(o.asI64())));
    inline for ("+-*/fmp&|^<>MN") |c| if (op == c) {
        if (c == '/' and !comptime __arr_isF(T)) return null;
        // (Bits: of integers only, the library's TypeError for floats.)
        if ((c == '&' or c == '|' or c == '^' or c == '<' or c == '>') and comptime __arr_isF(T)) return null;
        return ZyAny.from(if (x_left) __zy_arr_map(T, __arr_DYN, .{ xd, od }, __ArrDynBinK(c)) else __zy_arr_map(T, __arr_DYN, .{ od, xd }, __ArrDynBinK(c)));
    };
    // `a @ b`: the product of matrices (or of vectors), of ranks known when
    // it runs.
    if (op == '@') return ZyAny.from(if (x_left) __zy_arr_matmul(xd, od) else __zy_arr_matmul(od, xd));
    // A comparison (the codes of `ZyAny.cmpProto`): an array of truth
    // values.
    inline for ("lLgGen") |c| if (op == c) {
        return ZyAny.from(if (x_left) __zy_arr_map(bool, __arr_DYN, .{ xd, od }, __ArrDynCmpK(c)) else __zy_arr_map(bool, __arr_DYN, .{ od, xd }, __ArrDynCmpK(c)));
    };
    return null;
}
/// The comparison of two elements `op` names ('l' <, 'L' <=, 'g' >, 'G' >=,
/// 'e' ==, 'n' !=).
fn __ArrDynCmpK(comptime op: u8) type {
    return struct {
        pub const vec = false;
        pub fn F(comptime L: usize) type {
            _ = L;
            return struct {
                inline fn f(a0: anytype, b0: @TypeOf(a0)) bool {
                    const a = if (comptime @TypeOf(a0) == bool) @intFromBool(a0) else a0;
                    const b = if (comptime @TypeOf(b0) == bool) @intFromBool(b0) else b0;
                    return switch (op) {
                        'l' => a < b,
                        'L' => a <= b,
                        'g' => a > b,
                        'G' => a >= b,
                        'e' => a == b,
                        else => a != b,
                    };
                }
            };
        }
    };
}
/// The operation of two elements `op` names (the codes of `ZyAny`'s
/// arithmetic: `f` floor division, `m` modulo);
/// an integer one wraps as the array's own arithmetic does, and a division
/// of integers by zero gives 0, as the library's.
/// `a op b` of booleans (`__zy_arr_dyn_binop`); each is its own mirror, so
/// the order of the operands does not count.
fn __ArrDynBoolK(comptime op: u8) type {
    return struct {
        pub const vec = false;
        pub fn F(comptime L: usize) type {
            _ = L;
            return struct {
                inline fn f(a: bool, b: bool) bool {
                    return switch (op) {
                        '&', '*' => a and b,
                        '|', '+' => a or b,
                        '^' => a != b,
                        else => @compileError("no boolean operator"),
                    };
                }
            };
        }
    };
}
fn __ArrDynBinK(comptime op: u8) type {
    return struct {
        pub const vec = true;
        pub fn F(comptime L: usize) type {
            _ = L;
            return struct {
                inline fn f(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
                    const X = @TypeOf(a);
                    const vec_t = @typeInfo(X) == .vector;
                    const El = if (vec_t) @typeInfo(X).vector.child else X;
                    const fl = @typeInfo(El) == .float;
                    switch (op) {
                        '+' => return if (fl) a + b else a +% b,
                        '-' => return if (fl) a - b else a -% b,
                        '*' => return if (fl) a * b else a *% b,
                        '/' => return a / b,
                        // (`**`: lane by lane, as the library's power.)
                        'p' => {
                            var r: X = a;
                            if (comptime vec_t) {
                                inline for (0..@typeInfo(X).vector.len) |i| r[i] = __arr_pow1(a[i], b[i]);
                            } else r = __arr_pow1(a, b);
                            return r;
                        },
                        'f', 'm' => {
                            if (comptime fl) {
                                const q = @floor(a / b);
                                return if (op == 'f') q else a - q * b;
                            }
                            // (Integers: lane by lane, a zero divisor gives 0.)
                            var r: X = a;
                            if (comptime vec_t) {
                                inline for (0..@typeInfo(X).vector.len) |i| r[i] = __arr_int_fm(op, a[i], b[i]);
                            } else r = __arr_int_fm(op, a, b);
                            return r;
                        },
                        // `maximum` / `minimum`, element by element.
                        'M' => return @max(a, b),
                        'N' => return @min(a, b),
                        // Bits of integers (`&`, `|`, `^`, `<<`, `>>`), lane by
                        // lane (a shift past the width gives 0, or -1 shifting
                        // a negative right).
                        '&', '|', '^', '<', '>' => {
                            var r: X = a;
                            if (comptime vec_t) {
                                inline for (0..@typeInfo(X).vector.len) |i| r[i] = __arr_bits1(op, a[i], b[i]);
                            } else r = __arr_bits1(op, a, b);
                            return r;
                        },
                        else => unreachable,
                    }
                }
            };
        }
    };
}
inline fn __arr_bits1(comptime op: u8, a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    const T = @TypeOf(a);
    if (comptime @typeInfo(T) != .int) return a;
    const W = @typeInfo(T).int.bits;
    return switch (op) {
        '&' => a & b,
        '|' => a | b,
        '^' => a ^ b,
        '<' => if (b < 0 or b >= W) 0 else a << @intCast(b),
        else => if (b < 0 or b >= W) (if (a < 0) -1 else 0) else a >> @intCast(b),
    };
}
/// `a ** b` of two elements: a float's power, or an integer's by repeated
/// squaring (wrapping, as the array's arithmetic; a negative exponent of an
/// integer gives 0, the library's error aside).
inline fn __arr_pow1(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    const T = @TypeOf(a);
    if (comptime @typeInfo(T) == .float) return std.math.pow(T, a, b);
    if (b < 0) return 0;
    var base = a;
    var e = b;
    var r: T = 1;
    while (e > 0) : (e >>= 1) {
        if (e & 1 != 0) r *%= base;
        base *%= base;
    }
    return r;
}
inline fn __arr_int_fm(comptime op: u8, a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    if (b == 0) return 0;
    const q = @divFloor(a, b);
    return if (op == 'f') q else a - q * b;
}
/// The function of elements `op` names (`__zy_math_dyn`, `ndCall`).
fn __ArrNamedK(comptime op: []const u8) type {
    return struct {
        pub const vec = true;
        pub fn F(comptime L: usize) type {
            _ = L;
            return struct {
                inline fn f(x: anytype) @TypeOf(x) {
                    const eq = std.mem.eql;
                    if (comptime eq(u8, op, "abs") or eq(u8, op, "absolute") or eq(u8, op, "fabs")) return __arr_abs(x);
                    // (Integers wrap, as the array's own arithmetic does.)
                    const X = @TypeOf(x);
                    const E = if (@typeInfo(X) == .vector) @typeInfo(X).vector.child else X;
                    if (comptime eq(u8, op, "negative")) return if (comptime @typeInfo(E) == .float) -x else std.mem.zeroes(X) -% x;
                    if (comptime eq(u8, op, "square")) return if (comptime @typeInfo(E) == .float) x * x else x *% x;
                    if (comptime eq(u8, op, "invert")) return ~x;
                    if (comptime eq(u8, op, "sqrt")) return @sqrt(x);
                    if (comptime eq(u8, op, "exp")) return if (comptime E == f32) __arr_exp32(x) else @exp(x);
                    if (comptime eq(u8, op, "log")) return if (comptime E == f32) __arr_log32(x) else @log(x);
                    if (comptime eq(u8, op, "log2")) return @log2(x);
                    if (comptime eq(u8, op, "log10")) return @log10(x);
                    if (comptime eq(u8, op, "sin")) return @sin(x);
                    // (By `exp`, which goes lane by lane in a vector:
                    // tanh x = 1 - 2 / (e^2x + 1), and the halves of e^x and
                    // e^-x.)
                    const one: X = if (comptime @typeInfo(X) == .vector) @splat(1) else 1;
                    if (comptime eq(u8, op, "tanh")) return one - (one + one) / (@exp(x + x) + one);
                    if (comptime eq(u8, op, "sinh")) return (@exp(x) - @exp(-x)) / (one + one);
                    if (comptime eq(u8, op, "cosh")) return (@exp(x) + @exp(-x)) / (one + one);
                    if (comptime eq(u8, op, "cos")) return @cos(x);
                    if (comptime eq(u8, op, "tan")) return @tan(x);
                    if (comptime eq(u8, op, "floor")) return @floor(x);
                    if (comptime eq(u8, op, "ceil")) return @ceil(x);
                    if (comptime eq(u8, op, "trunc")) return @trunc(x);
                    @compileError("no element function " ++ op);
                }
            };
        }
    };
}
/// Whether `__ArrNamedK(op)` keeps an integer array's dtype (else its
/// elements go to float64 first, as in Python).
fn __arr_named_int_ok(comptime op: []const u8) bool {
    const eq = std.mem.eql;
    return eq(u8, op, "abs") or eq(u8, op, "absolute") or eq(u8, op, "negative") or eq(u8, op, "square") or eq(u8, op, "invert");
}
const __arr_named_ops = .{ "abs", "absolute", "fabs", "negative", "square", "sqrt", "exp", "log", "log2", "log10", "sin", "cos", "tan", "tanh", "sinh", "cosh", "floor", "ceil", "trunc" };
/// The test of elements `op` names (`__zy_math_dyn`, `ndCall`): booleans,
/// as the library's `isnan`/`isinf`/`isfinite`/`logical_not` give (an
/// integer is finite and no NaN).
fn __ArrPredK(comptime op: []const u8) type {
    return struct {
        pub const vec = false;
        pub fn F(comptime L: usize) type {
            _ = L;
            return struct {
                inline fn f(x: anytype) bool {
                    const eq = std.mem.eql;
                    const X = @TypeOf(x);
                    if (comptime eq(u8, op, "logical_not")) return if (comptime X == bool) !x else x == 0;
                    if (comptime @typeInfo(X) != .float) return comptime eq(u8, op, "isfinite");
                    if (comptime eq(u8, op, "isnan")) return std.math.isNan(x);
                    if (comptime eq(u8, op, "isinf")) return std.math.isInf(x);
                    if (comptime eq(u8, op, "isfinite")) return std.math.isFinite(x);
                    @compileError("no element test " ++ op);
                }
            };
        }
    };
}
const __arr_pred_ops = .{ "isnan", "isinf", "isfinite", "logical_not" };
/// `op(a)` of an array of any dtype: an array of booleans of its shape.
fn __zy_arr_pred(comptime op: []const u8, a: anytype) ZyAny {
    return ZyAny.from(__zy_arr_map(bool, @TypeOf(a).ndim, .{a}, __ArrPredK(op)));
}
/// `op(a)` of an array of any dtype: `__ArrNamedK` over it.
fn __zy_arr_named(comptime op: []const u8, a: anytype) ZyAny {
    const A = @TypeOf(a);
    if (comptime __arr_isF(A.Elem)) return ZyAny.from(__zy_arr_map(A.Elem, A.ndim, .{a}, __ArrNamedK(op)));
    if (comptime A.Elem != bool and __arr_named_int_ok(op)) return ZyAny.from(__zy_arr_map(A.Elem, A.ndim, .{a}, __ArrNamedK(op)));
    return ZyAny.from(__zy_arr_map(f64, A.ndim, .{__zy_arr_astype(f64, a)}, __ArrNamedK(op)));
}
fn __zy_arr_from_any(comptime T: type, v0: ZyAny) ZyNd(T, __arr_DYN) {
    // (Arrays held as dynamic values, anywhere in it: their items.)
    const v = __arr_any_lists(v0);
    var dims: [__arr_DYN]usize = undefined;
    var nd: usize = 0;
    var cur = v.unview();
    while (cur == .list or cur == .tuple) {
        const xs = cur.seq().items.items;
        if (nd == __arr_DYN) @panic("ValueError: maximum supported dimension for an ndarray is 8");
        dims[nd] = xs.len;
        nd += 1;
        if (xs.len == 0) break;
        cur = xs[0].unview();
    }
    var shape: [__arr_DYN]usize = @splat(1);
    for (0..nd) |q| shape[__arr_DYN - nd + q] = dims[q];
    var out = ZyNd(T, __arr_DYN).alloc(shape);
    out.rank = @intCast(nd);
    var i: usize = 0;
    __arr_any_fill(T, v, 0, dims[0..nd], out.data, &i);
    return out;
}
/// `v` with every array in it (a dynamic value: `ZyObjVT.nd_list`) as its
/// nested lists.
fn __arr_any_lists(v0: ZyAny) ZyAny {
    const v = v0.unview();
    if (v == .obj) if (v.obj.vt.nd_list) |f| return f(v.obj.ptr);
    if (v != .list and v != .tuple) return v;
    const xs = v.seq().items.items;
    var any = false;
    for (xs) |x| {
        const u = x.unview();
        if (u == .obj or u == .list or u == .tuple) any = true;
    }
    if (!any) return v;
    var out = ZyList(ZyAny).init();
    for (xs) |x| out.append(__arr_any_lists(x));
    return if (v == .tuple) ZyAny{ .tuple = __zy_box_handle(out) } else ZyAny.from(out);
}
/// The low bits of `v` as the integer type `T` (of any width and sign), as
/// the library's conversion of an int to a narrower dtype.
inline fn __arr_int_low(comptime T: type, v: i64) T {
    const signed = comptime @typeInfo(T).int.signedness == .signed;
    if (comptime @bitSizeOf(T) == 64) return @bitCast(v);
    if (comptime @bitSizeOf(T) > 64) return if (signed) v else @as(u64, @bitCast(v));
    if (comptime signed) return @truncate(v);
    return @truncate(@as(u64, @bitCast(v)));
}
fn __arr_any_fill(comptime T: type, v0: ZyAny, d: usize, dims: []const usize, out: [*]T, i: *usize) void {
    const v = v0.unview();
    if (d == dims.len) {
        out[i.*] = switch (v) {
            .int => |x| if (comptime __arr_isF(T)) @floatCast(x.toF64()) else if (comptime T == bool) !x.eq(ZyInt.fromI64(0)) else __arr_int_low(T, x.toI64()),
            .float => |x| if (comptime __arr_isF(T)) @floatCast(x) else if (comptime T == bool) x != 0 else __arr_int_low(T, @as(i64, @intFromFloat(@trunc(x)))),
            .boolean => |x| if (comptime __arr_isF(T)) (if (x) 1.0 else 0.0) else if (comptime T == bool) x else @intFromBool(x),
            else => @panic("TypeError: math.asarray: expected numbers (nested lists or tuples of them)"),
        };
        i.* += 1;
        return;
    }
    if (v != .list and v != .tuple) @panic("ValueError: setting an array element with a sequence. The requested array has an inhomogeneous shape.");
    const xs = v.seq().items.items;
    if (xs.len != dims[d]) @panic("ValueError: setting an array element with a sequence. The requested array has an inhomogeneous shape.");
    for (xs) |x| __arr_any_fill(T, x, d + 1, dims, out, i);
}

fn __arr_any_num(comptime T: type, v0: ZyAny) T {
    const v = v0.unview();
    return switch (v) {
        .int => |x| if (comptime __arr_isF(T)) @floatCast(x.toF64()) else if (comptime T == bool) !x.eq(ZyInt.fromI64(0)) else __arr_int_low(T, x.toI64()),
        .float => |x| if (comptime __arr_isF(T)) @floatCast(x) else if (comptime T == bool) x != 0 else __arr_int_low(T, @as(i64, @intFromFloat(@trunc(x)))),
        .boolean => |x| if (comptime __arr_isF(T)) (if (x) 1.0 else 0.0) else if (comptime T == bool) x else @intFromBool(x),
        else => @panic("TypeError: math.asarray: expected numbers (nested lists or tuples of them)"),
    };
}

// The dtypes as values (`arr_dtype = math.float32`): their names, as
// `a.dtype` gives them.
const __zy_math_float64: []const u8 = "float64";
const __zy_math_double: []const u8 = "float64";
const __zy_math_float32: []const u8 = "float32";
const __zy_math_single: []const u8 = "float32";
const __zy_math_float16: []const u8 = "float16";
const __zy_math_half: []const u8 = "float16";
const __zy_math_int64: []const u8 = "int64";
const __zy_math_intp: []const u8 = "int64";
const __zy_math_int32: []const u8 = "int32";
const __zy_math_int16: []const u8 = "int16";
const __zy_math_short: []const u8 = "int16";
const __zy_math_uint32: []const u8 = "uint32";
const __zy_math_uint64: []const u8 = "uint64";
const __zy_math_ulonglong: []const u8 = "uint64";
const __zy_math_int8: []const u8 = "int8";
const __zy_math_byte: []const u8 = "int8";
const __zy_math_uint16: []const u8 = "uint16";
const __zy_math_ushort: []const u8 = "uint16";
const __zy_math_uint8: []const u8 = "uint8";
const __zy_math_bool_: []const u8 = "bool";

/// The logical shape and strides of an array (of any rank, or a fixed one).
fn __arr_logical(a: anytype, shape: *[__arr_DYN]usize, strides: *[__arr_DYN]isize) usize {
    const A = @TypeOf(a);
    if (comptime A.ndim == __arr_DYN) {
        const r: usize = a.rank;
        for (0..r) |q| {
            shape[q] = a.shape[__arr_DYN - r + q];
            strides[q] = a.strides[__arr_DYN - r + q];
        }
        return r;
    }
    for (0..A.ndim) |q| {
        shape[q] = a.shape[q];
        strides[q] = a.strides[q];
    }
    return A.ndim;
}

/// `math.tensordot(a, b, axes=(i, j))` with an operand of any rank: the
/// same sum, the result of any rank.
fn __zy_arr_tensordot_dyn(comptime R: type, a: anytype, b: anytype, ia_in: anytype, ib_in: anytype) ZyNd(R, __arr_DYN) {
    var ash: [__arr_DYN]usize = undefined;
    var ast_: [__arr_DYN]isize = undefined;
    var bsh: [__arr_DYN]usize = undefined;
    var bst: [__arr_DYN]isize = undefined;
    const na = __arr_logical(a, &ash, &ast_);
    const nb = __arr_logical(b, &bsh, &bst);
    var ia = __arr_i(ia_in);
    var ib = __arr_i(ib_in);
    if (ia < 0) ia += @intCast(na);
    if (ib < 0) ib += @intCast(nb);
    if (ia < 0 or ia >= @as(i64, @intCast(na)) or ib < 0 or ib >= @as(i64, @intCast(nb))) @panic("AxisError: axis is out of bounds for array");
    const ua: usize = @intCast(ia);
    const ub: usize = @intCast(ib);
    const K = ash[ua];
    if (bsh[ub] != K) @panic("ValueError: shape-mismatch for sum");
    const m = na + nb - 2;
    if (m > __arr_DYN) @panic("ValueError: maximum supported dimension for an ndarray is 8");
    var rshape: [__arr_DYN]usize = undefined;
    var o: usize = 0;
    for (0..na) |d| if (d != ua) {
        rshape[o] = ash[d];
        o += 1;
    };
    for (0..nb) |d| if (d != ub) {
        rshape[o] = bsh[d];
        o += 1;
    };
    var shape: [__arr_DYN]usize = @splat(1);
    for (0..m) |q| shape[__arr_DYN - m + q] = rshape[q];
    var out = ZyNd(R, __arr_DYN).alloc(shape);
    out.rank = @intCast(m);
    var co: [__arr_DYN]usize = @splat(0);
    const total = out.size();
    for (0..total) |r| {
        var abase: isize = 0;
        var bbase: isize = 0;
        var q: usize = 0;
        for (0..na) |d| if (d != ua) {
            abase += @as(isize, @intCast(co[q])) * ast_[d];
            q += 1;
        };
        for (0..nb) |d| if (d != ub) {
            bbase += @as(isize, @intCast(co[q])) * bst[d];
            q += 1;
        };
        var sacc: f64 = 0;
        for (0..K) |k| {
            const ki: isize = @intCast(k);
            sacc += __arr_f(__arr_px(a.data, abase + ki * ast_[ua]).*) * __arr_f(__arr_px(b.data, bbase + ki * bst[ub]).*);
        }
        out.data[r] = @floatCast(sacc);
        var z: usize = m;
        while (z > 0) {
            z -= 1;
            co[z] += 1;
            if (co[z] < rshape[z]) break;
            co[z] = 0;
        }
    }
    return out;
}
