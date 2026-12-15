// ---- runtime/18_math.zig ----
// ---- stdlib (FASE G) ----
// Built-in modules: `import math` binds `math.sqrt` to `__zy_math_sqrt`
// (see src/stdlib/mod.zig). Arguments arrive already coerced by codegen.
// ── las funciones de la biblioteca matemática ────────────────────
//
// Tienen que ser **las de la libc del sistema**, que son a las que llama
// Python. Escribir `extern fn exp` no basta: Zig trae su propia `exp`,
// `log`, `sin`, `cos`, `exp2` y `fmod` en compiler_rt, y como están en el
// mismo módulo el enlazador las prefiere. El resultado se parece, pero no
// siempre en el último bit: `math.exp(45.52468004077673)` daba
// 5.903605546814867e+19 en vez de 5.903605546814866e+19, y eso ya es otra
// salida.
//
// Así que el símbolo se busca **saltándose** la definición local, con
// `RTLD_NEXT`, y se guarda la primera vez. Si no aparece —un enlazado
// estático, otra plataforma— se usa la que haya enlazada, que es lo que
// pasaba antes.
const __ZyM1 = *const fn (f64) callconv(.c) f64;
const __ZyM2 = *const fn (f64, f64) callconv(.c) f64;
const __zy_dlsym = @extern(*const fn (?*anyopaque, [*:0]const u8) callconv(.c) ?*anyopaque, .{ .name = "dlsym" });
const __ZY_RTLD_NEXT: ?*anyopaque = @ptrFromInt(@as(usize, @bitCast(@as(isize, -1))));
noinline fn __zy_libm_resolve(name: [*:0]const u8) ?*anyopaque {
    @branchHint(.cold);
    var sym = __zy_dlsym(__ZY_RTLD_NEXT, name);
    if (sym == null) {
        if (__zy_libm_handle()) |h| sym = __zy_dlsym(h, name);
    }
    return sym;
}
inline fn __zy_libm(comptime name: [:0]const u8, comptime F: type, fallback: F) F {
    // Windows no tiene `dlsym`: la de la CRT enlazada. WebAssembly tampoco:
    // la llamada directa (y en línea) a la de compiler_rt.
    if (comptime @import("builtin").os.tag == .windows or __zy_is_wasm) return fallback;
    const S = struct {
        // `name` se menciona aquí a propósito: un struct declarado dentro
        // de una función solo es un tipo distinto por cada parámetro de
        // comptime que **usa**. Sin esta línea todas las funciones
        // compartirían la misma variable y la primera en resolverse se
        // quedaba con todas las demás.
        const which = name;
        var p: ?F = null;
    };
    if (S.p) |f| return f;
    const f: F = if (__zy_libm_resolve(name.ptr)) |raw| @ptrCast(@alignCast(raw)) else fallback;
    S.p = f;
    return f;
}
var __zy_libm_h: ?*anyopaque = null;
var __zy_libm_tried = false;
fn __zy_libm_handle() ?*anyopaque {
    if (__zy_libm_tried) return __zy_libm_h;
    __zy_libm_tried = true;
    const os = @import("builtin").os.tag;
    const names: []const [*:0]const u8 = switch (os) {
        .linux => &.{ "libm.so.6", "libm.so" },
        .macos => &.{"/usr/lib/libSystem.B.dylib"},
        else => &.{},
    };
    for (names) |n| {
        if (std.c.dlopen(n, .{ .LAZY = true })) |h| {
            __zy_libm_h = h;
            break;
        }
    }
    return __zy_libm_h;
}
const __zy_x_exp = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "exp" });
inline fn __zy_c_exp(x: f64) f64 { return __zy_libm("exp", __ZyM1, __zy_x_exp)(x); }
const __zy_x_log = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "log" });
inline fn __zy_c_log(x: f64) f64 { return __zy_libm("log", __ZyM1, __zy_x_log)(x); }
const __zy_x_log2 = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "log2" });
inline fn __zy_c_log2(x: f64) f64 { return __zy_libm("log2", __ZyM1, __zy_x_log2)(x); }
const __zy_x_log10 = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "log10" });
inline fn __zy_c_log10(x: f64) f64 { return __zy_libm("log10", __ZyM1, __zy_x_log10)(x); }
const __zy_x_sin = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "sin" });
inline fn __zy_c_sin(x: f64) f64 {
    if (comptime __zy_is_wasm) return __zy_fast_sincos(x, false);
    return __zy_libm("sin", __ZyM1, __zy_x_sin)(x);
}
const __zy_x_cos = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "cos" });
inline fn __zy_c_cos(x: f64) f64 {
    if (comptime __zy_is_wasm) return __zy_fast_sincos(x, true);
    return __zy_libm("cos", __ZyM1, __zy_x_cos)(x);
}
/// `sin`/`cos` para WebAssembly, donde no hay libm nativa y la de
/// compiler_rt (fdlibm con la reducción completa) tarda ~40 ns: la reducción
/// de Cody-Waite en tres partes de π/2 (exacta hasta |x| < 10⁵, k·parte sin
/// error) y los núcleos de fdlibm sin el término de cola: menos de 1 ulp
/// de error y la mitad de tiempo. Fuera de ese rango, la de siempre.
fn __zy_fast_sincos(x: f64, want_cos: bool) f64 {
    const ax = @abs(x);
    if (!(ax < 1.0e5)) return if (want_cos) __zy_x_cos(x) else __zy_x_sin(x);
    if (x == 0) return if (want_cos) 1.0 else x;
    const kf = @round(x * 0.63661977236758134308);
    // x - k·π/2 en (y0, y1): cada k·parte es exacta, y el error de cada
    // resta se recoge en la cola.
    const a = x - kf * 1.57079632673412561417e+00;
    const b = kf * 6.07710050630396597660e-11;
    const c = a - b;
    const cerr = (a - c) - b;
    const d = kf * 2.02226624871116645580e-21;
    const y0 = c - d;
    const y1 = cerr + ((c - y0) - d);
    const k: i64 = @intFromFloat(kf);
    var q: u32 = @intCast(k & 3);
    if (want_cos) q +%= 1;
    const z = y0 * y0;
    const w = z * z;
    var res: f64 = undefined;
    if (q & 1 == 0) {
        const p = 8.33333333332248946124e-03 + z * (-1.98412698298579493134e-04 + z * 2.75573137070700676789e-06) +
            z * w * (-2.50507602534068634195e-08 + z * 1.58969099521155010221e-10);
        const v = z * y0;
        res = y0 - ((z * (0.5 * y1 - v * p) - y1) - v * -1.66666666666666324348e-01);
    } else {
        const p = z * (4.16666666666666019037e-02 + z * (-1.38888888888741095749e-03 + z * 2.48015872894767294178e-05)) +
            w * w * (-2.75573143513906633035e-07 + z * (2.08757232129817482790e-09 + z * -1.13596475577881948265e-11));
        const hz = 0.5 * z;
        const t = 1.0 - hz;
        res = t + (((1.0 - t) - hz) + (z * p - y0 * y1));
    }
    return if (q & 2 != 0) -res else res;
}
const __zy_x_tan = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "tan" });
fn __zy_c_tan(x: f64) f64 { return __zy_libm("tan", __ZyM1, __zy_x_tan)(x); }
// Los errores de `math`, como en Python: un argumento fuera del dominio es
// ValueError (`math.sqrt(-1)`), un resultado que desborda es
// OverflowError (`math.exp(1000)`). Cada función tiene su forma `_try`,
// que lanza, y la normal, que termina con la traza (el compilador usa la
// primera solo donde un `except` puede recibirla). La comprobación es una
// comparación que casi nunca se cumple, y su rama es fría.
fn __zy_math_repr(x: f64) []const u8 {
    var w = __ZyBuf{};
    __zy_print_float(&w, x);
    return __zy_str_dupe(w.bytes());
}
noinline fn __zy_math_verr(comptime what: []const u8, x: f64) __zy_RErr {
    @branchHint(.cold);
    const msg = std.mem.concat(__zy_str_alloc(), u8, &.{ what, ", got ", __zy_math_repr(x) }) catch what;
    return __zy_raise(__ZY_VALUE_ERROR, msg);
}
noinline fn __zy_math_err(comptime id: u32, comptime msg: []const u8) __zy_RErr {
    @branchHint(.cold);
    return __zy_raise(id, msg);
}
/// Un resultado infinito de un argumento finito: desbordó.
inline fn __zy_math_range(x: f64, r: f64) __zy_RErr!f64 {
    if (std.math.isInf(r) and std.math.isFinite(x)) return __zy_math_err(__ZY_OVERFLOW_ERROR, "math range error");
    return r;
}
/// `a*b + c` en una instrucción (codegen/expr.zig `emitFma`), si la CPU
/// destino la tiene; si no, la cuenta de siempre (una FMA emulada es lenta).
const __zy_has_fma = switch (@import("builtin").cpu.arch) {
    .x86_64 => std.Target.x86.featureSetHas(@import("builtin").cpu.features, .fma),
    .aarch64 => true,
    else => false,
};
inline fn __zy_fma(a: f64, b: f64, c: f64) f64 {
    if (comptime __zy_has_fma) return @mulAdd(f64, a, b, c);
    return a * b + c;
}
/// `zy build` sets this to true in the copy of the program it optimizes
/// with ThinLTO (cli `buildThin`), which links `__zy_radd_f32/f64` from a
/// module of its own: an add whose sum LLVM may regroup (`fadd reassoc`).
const __zy_thin = false;
const __zy_radd_ext = struct {
    extern fn __zy_radd_f32(a: f32, b: f32) f32;
    extern fn __zy_radd_f64(a: f64, b: f64) f64;
    extern fn __zy_rmul_f32(a: f32, b: f32) f32;
    extern fn __zy_rmul_f64(a: f64, b: f64) f64;
    extern fn __zy_rmin_f32(a: f32, b: f32) f32;
    extern fn __zy_rmin_f64(a: f64, b: f64) f64;
    extern fn __zy_rmax_f32(a: f32, b: f32) f32;
    extern fn __zy_rmax_f64(a: f64, b: f64) f64;
};
/// `acc + e` of a `@simd` loop's reduction: in the ThinLTO build an add the
/// loop vectorizer may regroup (C's `#pragma omp simd reduction`); else a
/// plain add.
inline fn __zy_radd(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    const T = @TypeOf(a);
    if (comptime __zy_thin and T == f32) return __zy_radd_ext.__zy_radd_f32(a, b);
    if (comptime __zy_thin and T == f64) return __zy_radd_ext.__zy_radd_f64(a, b);
    return a + b;
}
/// `acc * e`, `min(acc, e)`, `max(acc, e)` of a `@simd` loop's reduction:
/// as `__zy_radd` (the ThinLTO build's may be regrouped), else Python's.
inline fn __zy_rmul(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    const T = @TypeOf(a);
    if (comptime __zy_thin and T == f32) return __zy_radd_ext.__zy_rmul_f32(a, b);
    if (comptime __zy_thin and T == f64) return __zy_radd_ext.__zy_rmul_f64(a, b);
    return a * b;
}
inline fn __zy_rmin(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    const T = @TypeOf(a);
    if (comptime __zy_thin and T == f32) return __zy_radd_ext.__zy_rmin_f32(a, b);
    if (comptime __zy_thin and T == f64) return __zy_radd_ext.__zy_rmin_f64(a, b);
    return if (b < a) b else a;
}
inline fn __zy_rmax(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    const T = @TypeOf(a);
    if (comptime __zy_thin and T == f32) return __zy_radd_ext.__zy_rmax_f32(a, b);
    if (comptime __zy_thin and T == f64) return __zy_radd_ext.__zy_rmax_f64(a, b);
    return if (b > a) b else a;
}
inline fn __zy_fma32(a: f32, b: f32, c: f32) f32 {
    if (comptime __zy_has_fma) return @mulAdd(f32, a, b, c);
    return a * b + c;
}
fn __zy_math_sqrt_try(x: f64) __zy_RErr!f64 {
    if (x < 0.0) return __zy_math_verr("expected a nonnegative input", x);
    return @sqrt(x);
}
fn __zy_math_sqrt(x: f64) f64 { return __zy_math_sqrt_try(x) catch __zy_unhandled(); }
fn __zy_math_fabs(x: f64) f64 { return @abs(x); }
fn __zy_math_exp_try(x: f64) __zy_RErr!f64 { return __zy_math_range(x, __zy_c_exp(x)); }
fn __zy_math_exp(x: f64) f64 { return __zy_math_exp_try(x) catch __zy_unhandled(); }
// `math.log(x)` y `math.log(x, base)`. Python calcula el segundo como el
// cociente de los dos logaritmos naturales, así que aquí igual: pedirle a
// la biblioteca un `log2` para `log(x, 2)` daría otro último bit.
fn __zy_math_log_try(x: f64, base: f64) __zy_RErr!f64 {
    // (Con un argumento entero Python omite el ", got ...": aquí ya llega
    // convertido a float.)
    if (x <= 0.0) return __zy_math_verr("expected a positive input", x);
    if (base == 0.0) return __zy_c_log(x);
    if (base < 0.0) return __zy_math_verr("expected a positive input", base);
    const lb = __zy_c_log(base);
    if (lb == 0.0) return __zy_math_err(__ZY_ZERO_DIVISION_ERROR, "division by zero");
    return __zy_c_log(x) / lb;
}
fn __zy_math_log(x: f64, base: f64) f64 { return __zy_math_log_try(x, base) catch __zy_unhandled(); }
fn __zy_math_log2_try(x: f64) __zy_RErr!f64 {
    if (x <= 0.0) return __zy_math_verr("expected a positive input", x);
    return __zy_c_log2(x);
}
fn __zy_math_log2(x: f64) f64 { return __zy_math_log2_try(x) catch __zy_unhandled(); }
fn __zy_math_log10_try(x: f64) __zy_RErr!f64 {
    if (x <= 0.0) return __zy_math_verr("expected a positive input", x);
    return __zy_c_log10(x);
}
fn __zy_math_log10(x: f64) f64 { return __zy_math_log10_try(x) catch __zy_unhandled(); }
inline fn __zy_math_sin(x: f64) f64 { return __zy_c_sin(x); }
inline fn __zy_math_cos(x: f64) f64 { return __zy_c_cos(x); }
inline fn __zy_math_tan(x: f64) f64 { return __zy_c_tan(x); }
// Estas van a la biblioteca de C, no a la implementación de Zig: es la que
// usa Python, y las dos no coinciden en el último bit. `math.atan(-3.75)`
// daba -1.3101939350475558 en vez de -1.3101939350475555, y eso ya es una
// salida distinta.
const __zy_x_asin = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "asin" });
inline fn __zy_c_asin(x: f64) f64 { return __zy_libm("asin", __ZyM1, __zy_x_asin)(x); }
const __zy_x_acos = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "acos" });
inline fn __zy_c_acos(x: f64) f64 { return __zy_libm("acos", __ZyM1, __zy_x_acos)(x); }
const __zy_x_atan = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "atan" });
inline fn __zy_c_atan(x: f64) f64 { return __zy_libm("atan", __ZyM1, __zy_x_atan)(x); }
const __zy_x_atan2 = @extern(*const fn (f64, f64) callconv(.c) f64, .{ .name = "atan2" });
inline fn __zy_c_atan2(a: f64, b: f64) f64 { return __zy_libm("atan2", __ZyM2, __zy_x_atan2)(a, b); }
const __zy_x_hypot = @extern(*const fn (f64, f64) callconv(.c) f64, .{ .name = "hypot" });
inline fn __zy_c_hypot(a: f64, b: f64) f64 { return __zy_libm("hypot", __ZyM2, __zy_x_hypot)(a, b); }
const __zy_x_pow = @extern(*const fn (f64, f64) callconv(.c) f64, .{ .name = "pow" });
inline fn __zy_c_pow(a: f64, b: f64) f64 { return __zy_libm("pow", __ZyM2, __zy_x_pow)(a, b); }
fn __zy_math_asin_try(x: f64) __zy_RErr!f64 {
    if (x < -1.0 or x > 1.0) return __zy_math_verr("expected a number in range from -1 up to 1", x);
    return __zy_c_asin(x);
}
fn __zy_math_asin(x: f64) f64 { return __zy_math_asin_try(x) catch __zy_unhandled(); }
fn __zy_math_acos_try(x: f64) __zy_RErr!f64 {
    if (x < -1.0 or x > 1.0) return __zy_math_verr("expected a number in range from -1 up to 1", x);
    return __zy_c_acos(x);
}
fn __zy_math_acos(x: f64) f64 { return __zy_math_acos_try(x) catch __zy_unhandled(); }
inline fn __zy_math_atan(x: f64) f64 { return __zy_c_atan(x); }
inline fn __zy_math_atan2(y: f64, x: f64) f64 { return __zy_c_atan2(y, x); }
/// `math.hypot(*coordinates)`: CPython's `vector_norm`, the same last bit
/// (lossless scaling, squaring and summing, then one correction).
fn __zy_math_hypot(xs: []const f64) f64 {
    if (xs.len == 0) return 0.0;
    if (xs.len == 1) return @abs(xs[0]);
    var max: f64 = 0.0;
    var found_nan = false;
    var stack_buf: [16]f64 = undefined;
    const heap = xs.len > stack_buf.len;
    const vec = if (heap) __zy_alloc_for(f64).alloc(f64, xs.len) catch @panic("MemoryError") else stack_buf[0..xs.len];
    defer if (heap) __zy_alloc_for(f64).free(vec);
    for (xs, 0..) |x0, i| {
        const x = @abs(x0);
        vec[i] = x;
        found_nan = found_nan or std.math.isNan(x);
        if (x > max) max = x;
    }
    return __zy_vector_norm(vec, max, found_nan);
}
fn __zy_vector_norm(vec: []f64, max: f64, found_nan: bool) f64 {
    if (std.math.isInf(max)) return max;
    if (found_nan) return std.math.nan(f64);
    if (max == 0.0 or vec.len <= 1) return max;
    const max_e = std.math.frexp(max).exponent;
    if (max_e < -1023) {
        // ldexp(1.0, -max_e) would overflow: subnormals made normal first.
        const dmin = std.math.floatMin(f64);
        for (vec) |*x| x.* /= dmin;
        return dmin * __zy_vector_norm(vec, max / dmin, found_nan);
    }
    const scale = std.math.ldexp(@as(f64, 1.0), -max_e);
    var csum: f64 = 1.0;
    var frac1: f64 = 0.0;
    var frac2: f64 = 0.0;
    for (vec) |x0| {
        const x = x0 * scale;
        const pr_hi = x * x;
        const pr_lo = @mulAdd(f64, x, x, -pr_hi);
        const sm_hi = csum + pr_hi;
        const sm_lo = (csum - sm_hi) + pr_hi;
        csum = sm_hi;
        frac1 += pr_lo;
        frac2 += sm_lo;
    }
    var h = @sqrt(csum - 1.0 + (frac1 + frac2));
    const pr_hi = -h * h;
    const pr_lo = @mulAdd(f64, -h, h, -pr_hi);
    const sm_hi = csum + pr_hi;
    const sm_lo = (csum - sm_hi) + pr_hi;
    csum = sm_hi;
    frac1 += pr_lo;
    frac2 += sm_lo;
    const x = csum - 1.0 + (frac1 + frac2);
    h += x / (2.0 * h);
    return h / scale;
}
/// `math.pow`: 0 a potencia negativa y negativo a potencia no entera
/// son ValueError (no ZeroDivisionError, como `**`); desbordar,
/// OverflowError.
fn __zy_math_pow_try(x: f64, y: f64) __zy_RErr!f64 {
    const r = __zy_c_pow(x, y);
    if (std.math.isFinite(r)) return r;
    if (x == 0.0 and y < 0.0 and std.math.isFinite(y)) return __zy_math_err(__ZY_VALUE_ERROR, "math domain error");
    if (std.math.isNan(r) and !std.math.isNan(x) and !std.math.isNan(y)) return __zy_math_err(__ZY_VALUE_ERROR, "math domain error");
    if (std.math.isInf(r) and std.math.isFinite(x) and std.math.isFinite(y)) return __zy_math_err(__ZY_OVERFLOW_ERROR, "math range error");
    return r;
}
fn __zy_math_pow(x: f64, y: f64) f64 { return __zy_math_pow_try(x, y) catch __zy_unhandled(); }
// `x ** y` con floats, como `float.__pow__` de Python: el resultado es el
// del `pow` de la libm (el mismo que usa Python), `0.0 ** negativo` es
// ZeroDivisionError y un resultado que desborda es OverflowError. Los dos
// errores dan infinito, así que el camino normal solo mira `isFinite`.
//
// `x ** 2` va por `__zy_fsq`: `x*x`, el cuadrado correctamente redondeado,
// como hacen C, LLVM y Codon. El `pow` de glibc a veces da el double de al
// lado (~1 de cada 1.200 valores); no se busca ese último bit sino la
// velocidad: `x*x` se vectoriza y `pow` no.
inline fn __zy_fsq_raw(x: f64) f64 {
    return x * x;
}
inline fn __zy_fsqrt_raw(x: f64) f64 {
    // Python: `(-0.0) ** 0.5 == 0.0` (positive zero).
    return if (x == 0.0) 0.0 else @sqrt(x);
}
inline fn __zy_fsqrt_fatal_at(x: f64, file: []const u8, line: u32) f64 {
    _ = file;
    _ = line;
    return __zy_fsqrt_raw(x);
}
inline fn __zy_fsqrt_at(x: f64, file: []const u8, line: u32) __zy_RErr!f64 {
    _ = file;
    _ = line;
    return __zy_fsqrt_raw(x);
}
inline fn __zy_fsqrt_spec(x: f64, bad: *i64) f64 {
    _ = bad;
    return __zy_fsqrt_raw(x);
}
inline fn __zy_frsqrt_fatal_at(x: f64, file: []const u8, line: u32) f64 {
    if (x == 0.0) return __zy_fpow_fail_fatal(x, -0.5, std.math.inf(f64), file, line);
    return 1.0 / @sqrt(x);
}
inline fn __zy_frsqrt_at(x: f64, file: []const u8, line: u32) __zy_RErr!f64 {
    if (x == 0.0) return __zy_fpow_fail(x, -0.5, std.math.inf(f64), file, line);
    return 1.0 / @sqrt(x);
}
inline fn __zy_frsqrt_spec(x: f64, bad: *i64) f64 {
    const r = 1.0 / @sqrt(x);
    if (x == 0.0) bad.* = @max(bad.*, __ZY_SPEC_BAD);
    return r;
}
inline fn __zy_fcube_fatal_at(x: f64, file: []const u8, line: u32) f64 {
    const r = x * x * x;
    if (std.math.isFinite(r)) return r;
    return __zy_fpow_fail_fatal(x, 3.0, r, file, line);
}
inline fn __zy_fcube_at(x: f64, file: []const u8, line: u32) __zy_RErr!f64 {
    const r = x * x * x;
    if (std.math.isFinite(r)) return r;
    return __zy_fpow_fail(x, 3.0, r, file, line);
}
inline fn __zy_fcube_spec(x: f64, bad: *i64) f64 {
    const r = x * x * x;
    const err = !std.math.isFinite(r) and __zy_fpow_exc(x, 3.0, r) != 0;
    bad.* = @max(bad.*, if (err) __ZY_SPEC_BAD else 0);
    return r;
}
inline fn __zy_fpow15_fatal_at(x: f64, file: []const u8, line: u32) f64 {
    const r = x * __zy_fsqrt_raw(x);
    if (std.math.isFinite(r)) return r;
    return __zy_fpow_fail_fatal(x, 1.5, r, file, line);
}
inline fn __zy_fpow15_at(x: f64, file: []const u8, line: u32) __zy_RErr!f64 {
    const r = x * __zy_fsqrt_raw(x);
    if (std.math.isFinite(r)) return r;
    return __zy_fpow_fail(x, 1.5, r, file, line);
}
inline fn __zy_fpow15_spec(x: f64, bad: *i64) f64 {
    const r = x * __zy_fsqrt_raw(x);
    const err = !std.math.isFinite(r) and __zy_fpow_exc(x, 1.5, r) != 0;
    bad.* = @max(bad.*, if (err) __ZY_SPEC_BAD else 0);
    return r;
}
fn __zy_fpow_exc(x: f64, y: f64, r: f64) u32 {
    if (x == 0.0 and y < 0.0) return __ZY_ZERO_DIVISION_ERROR;
    if (std.math.isInf(r) and std.math.isFinite(x) and std.math.isFinite(y)) return __ZY_OVERFLOW_ERROR;
    return 0;
}
fn __zy_fpow_msg(id: u32) []const u8 {
    return if (id == __ZY_ZERO_DIVISION_ERROR) "zero to a negative power" else "(34, 'Numerical result out of range')";
}
noinline fn __zy_fpow_fail_fatal(x: f64, y: f64, r: f64, file: []const u8, line: u32) f64 {
    @branchHint(.cold);
    const id = __zy_fpow_exc(x, y, r);
    if (id == 0) return r;
    __zy_set_exc(id, __zy_fpow_msg(id), file, line);
    __zy_unhandled();
}
noinline fn __zy_fpow_fail(x: f64, y: f64, r: f64, file: []const u8, line: u32) __zy_RErr!f64 {
    @branchHint(.cold);
    const id = __zy_fpow_exc(x, y, r);
    if (id == 0) return r;
    return __zy_raise_at(id, __zy_fpow_msg(id), file, line);
}
inline fn __zy_fsq_fatal_at(x: f64, file: []const u8, line: u32) f64 {
    const r = __zy_fsq_raw(x);
    if (std.math.isFinite(r)) return r;
    return __zy_fpow_fail_fatal(x, 2.0, r, file, line);
}
inline fn __zy_fsq_at(x: f64, file: []const u8, line: u32) __zy_RErr!f64 {
    const r = __zy_fsq_raw(x);
    if (std.math.isFinite(r)) return r;
    return __zy_fpow_fail(x, 2.0, r, file, line);
}
// Dentro de un bucle especulativo: sin saltos ni llamadas frías, para que
// el bucle se vectorice. `bad` es el máximo de los bits de los resultados
// (una reducción entera, que LLVM vectoriza; la de floats con NaN no): un
// double no negativo ordena igual que sus bits, así que si algún `x*x`
// desbordó, el máximo llega al del infinito y el bucle se repite con la
// versión que lanza. Un `x` infinito también lo dispara; la repetición no
// lanza nada entonces, solo cuesta tiempo.
const __ZY_SPEC_BAD: i64 = 0x7FF0000000000000;
inline fn __zy_fsq_spec(x: f64, bad: *i64) f64 {
    const r = x * x;
    bad.* = @max(bad.*, @as(i64, @bitCast(r)));
    return r;
}
inline fn __zy_fpow_spec(x: f64, y: f64, bad: *i64) f64 {
    const r = __zy_c_pow(x, y);
    const err = !std.math.isFinite(r) and __zy_fpow_exc(x, y, r) != 0;
    bad.* = @max(bad.*, if (err) __ZY_SPEC_BAD else 0);
    return r;
}
inline fn __zy_fpow_fatal_at(x: f64, y: f64, file: []const u8, line: u32) f64 {
    if (y == 0.5 and x >= 0.0) return __zy_fsqrt_raw(x);
    const r = __zy_c_pow(x, y);
    if (std.math.isFinite(r)) return r;
    return __zy_fpow_fail_fatal(x, y, r, file, line);
}
inline fn __zy_fpow_at(x: f64, y: f64, file: []const u8, line: u32) __zy_RErr!f64 {
    if (y == 0.5 and x >= 0.0) return __zy_fsqrt_raw(x);
    const r = __zy_c_pow(x, y);
    if (std.math.isFinite(r)) return r;
    return __zy_fpow_fail(x, y, r, file, line);
}
/// `x ** y` when `x < 0` and `y` is non-integer: returns Python's `complex`
/// `(-x)**y * (cos(pi*y) + i*sin(pi*y))` (`zy_cmath__complex`).
fn __ZyComplexVal() type {
    if (@hasDecl(__zy_mod, "zy_cmath__complex")) {
        const C = __zy_mod.zy_cmath__complex;
        return if (@hasDecl(C, "__zy_value_class")) C else *C;
    }
    return f64;
}
fn __zy_cpow_neg(x: f64, y: f64) __ZyComplexVal() {
    const mag = __zy_c_pow(-x, y);
    const ang = std.math.pi * y;
    const re = mag * @cos(ang);
    const im = mag * @sin(ang);
    if (comptime @hasDecl(__zy_mod, "zy_cmath__complex")) {
        const C = __zy_mod.zy_cmath__complex;
        var v = __zy_zero_of(C);
        v.real = __zy_conv_as(@TypeOf(v.real), re);
        v.imag = __zy_conv_as(@TypeOf(v.imag), im);
        if (comptime @hasDecl(C, "__zy_value_class")) return v;
        const p = __zy_pool_create(C);
        p.* = v;
        return p;
    }
    return std.math.nan(f64);
}
fn __zy_cpow_neg_any(x: f64, y: f64) ZyAny {
    if (comptime @hasDecl(__zy_mod, "zy_cmath__complex")) {
        return ZyAny.from(__zy_cpow_neg(x, y));
    }
    return .{ .float = std.math.nan(f64) };
}
inline fn __zy_fpow_dyn_fatal_at(x: f64, y: f64, file: []const u8, line: u32) ZyAny {
    if (y == 0.5 and x >= 0.0) return .{ .float = __zy_fsqrt_raw(x) };
    if (x < 0.0 and std.math.isFinite(x) and std.math.isFinite(y) and @trunc(y) != y) {
        return __zy_cpow_neg_any(x, y);
    }
    return .{ .float = __zy_fpow_fatal_at(x, y, file, line) };
}
inline fn __zy_fpow_dyn_at(x: f64, y: f64, file: []const u8, line: u32) __zy_RErr!ZyAny {
    if (y == 0.5 and x >= 0.0) return .{ .float = __zy_fsqrt_raw(x) };
    if (x < 0.0 and std.math.isFinite(x) and std.math.isFinite(y) and @trunc(y) != y) {
        return __zy_cpow_neg_any(x, y);
    }
    return .{ .float = try __zy_fpow_at(x, y, file, line) };
}
fn __zy_math_degrees(x: f64) f64 { return x * 180.0 / 3.141592653589793; }
fn __zy_math_radians(x: f64) f64 { return x * 3.141592653589793 / 180.0; }
fn __zy_math_floor(x: anytype) ZyInt { return __zy_math_toint(x, "__floor__", 'f'); }
fn __zy_math_ceil(x: anytype) ZyInt { return __zy_math_toint(x, "__ceil__", 'c'); }
fn __zy_math_trunc(x: anytype) ZyInt { return __zy_math_toint(x, "__trunc__", 't'); }
/// `math.floor/ceil/trunc(x)`: an int as itself; a float rounded (of any
/// size; nan and inf have none); an object (a `Fraction`, a `Decimal`),
/// what its `__floor__`/`__ceil__`/`__trunc__` gives.
fn __zy_math_toint(x: anytype, comptime dunder: []const u8, comptime k: u8) ZyInt {
    const T = @TypeOf(x);
    if (comptime T == ZyAny) {
        if (x == .obj) return __zy_conv_as(ZyInt, __zy_dyn_callmethod(x, dunder, .{}, __zy_kwdict(.{})));
        if (x == .int) return x.int;
        if (x == .boolean) return ZyInt.fromI64(@intFromBool(x.boolean));
        return __zy_math_toint(x.asF64(), dunder, k);
    }
    if (comptime T == ZyInt) return x;
    if (comptime T == bool) return ZyInt.fromI64(@intFromBool(x));
    if (comptime @typeInfo(T) == .int or T == comptime_int) return ZyInt.fromI64(@intCast(x));
    const f: f64 = x;
    return __zy_int_of_float(switch (k) {
        'f' => @floor(f),
        'c' => @ceil(f),
        else => @trunc(f),
    });
}
fn __zy_math_isnan(x: f64) bool { return std.math.isNan(x); }
fn __zy_math_isinf(x: f64) bool { return std.math.isInf(x); }
fn __zy_math_isfinite(x: f64) bool { return std.math.isFinite(x); }
fn __zy_math_isclose(a: f64, b: f64, rel_tol: f64, abs_tol: f64) bool {
    if (a == b) return true;
    if (std.math.isInf(a) or std.math.isInf(b)) return false;
    if (std.math.isNan(a) or std.math.isNan(b)) return false;
    const d = @abs(a - b);
    return d <= @abs(rel_tol * b) or d <= @abs(rel_tol * a) or d <= abs_tol;
}
/// `math.gcd(*integers)`: 0 for none.
fn __zy_math_gcd(xs: []const ZyAny) ZyInt {
    var g = ZyInt.fromI64(0);
    for (xs) |x| g = __zy_gcd2(g, __zy_zint(x));
    return g;
}
/// `math.lcm(*integers)`: 1 for none, 0 if any is 0.
fn __zy_math_lcm(xs: []const ZyAny) ZyInt {
    const zero = ZyInt.fromI64(0);
    var l = ZyInt.fromI64(1);
    for (xs) |x| {
        const z = __zy_zint(x);
        if (z.eq(zero) or l.eq(zero)) {
            l = zero;
            continue;
        }
        const p = ZyInt.mul(l, z);
        l = ZyInt.floordiv(if (p.lt(zero)) p.neg() else p, __zy_gcd2(l, z));
    }
    return l;
}
fn __zy_gcd2(a0: anytype, b0: anytype) ZyInt {
    // Any size of int (Euclid on the arbitrary-precision ints when one is
    // big).
    const za = __zy_zint(a0);
    const zb = __zy_zint(b0);
    if (!za.isBig() and !zb.isBig()) {
        var x = za.small();
        var y = zb.small();
        if (x < 0) x = -x;
        if (y < 0) y = -y;
        while (y != 0) {
            const t = @mod(x, y);
            x = y;
            y = t;
        }
        return ZyInt.fromI64(x);
    }
    const zero = ZyInt.fromI64(0);
    var x = if (za.lt(zero)) za.neg() else za;
    var y = if (zb.lt(zero)) zb.neg() else zb;
    while (!y.eq(zero)) {
        const t = ZyInt.mod(x, y);
        x = y;
        y = t;
    }
    return x;
}
fn __zy_math_factorial(n: i64) ZyInt {
    if (n < 0) @panic("ValueError: factorial() not defined for negative values");
    var acc = ZyInt.fromI64(1);
    var i: i64 = 2;
    while (i <= n) : (i += 1) acc = ZyInt.mul(acc, ZyInt.fromI64(i));
    return acc;
}
// `math.fsum`: la suma **exacta**, no la acumulada.
//
// Es el algoritmo de Shewchuk, el mismo que usa Python: se guarda una
// lista de sumas parciales que no se solapan entre sí, y cada término
// nuevo se reparte entre ellas sin perder nada. `sum([0.1] * 10)` da
// 0.9999999999999999 y `fsum` da 1.0, que es justo la diferencia entre
// las dos funciones y la razón de que esta exista.
fn __zy_math_fsum(xs: anytype) f64 {
    var partials: [64]f64 = undefined;
    var n: usize = 0;
    var special: f64 = 0;   // el infinito o NaN que se haya visto
    var seen_special = false;
    for (__zy_as_slice(xs)) |raw| {
        var x = __zy_toF64(raw);
        if (!std.math.isFinite(x)) {
            if (seen_special and special != x and !std.math.isNan(special)) {
                special = std.math.nan(f64);
            } else {
                special = x;
            }
            seen_special = true;
            continue;
        }
        var i: usize = 0;
        var k: usize = 0;
        while (i < n) : (i += 1) {
            var y = partials[i];
            if (@abs(x) < @abs(y)) {
                const t = x;
                x = y;
                y = t;
            }
            const hi = x + y;
            const lo = y - (hi - x);
            if (lo != 0.0) {
                partials[k] = lo;
                k += 1;
            }
            x = hi;
        }
        n = k;
        if (n < partials.len) {
            partials[n] = x;
            n += 1;
        }
    }
    if (seen_special) return special;
    // The partials summed from the largest down while the sum stays exact,
    // then rounded half-even across the ones left (CPython's math_fsum).
    if (n == 0) return 0.0;
    n -= 1;
    var hi = partials[n];
    var lo: f64 = 0.0;
    while (n > 0) {
        const x = hi;
        n -= 1;
        const y = partials[n];
        hi = x + y;
        lo = y - (hi - x);
        if (lo != 0.0) break;
    }
    if (n > 0 and ((lo < 0.0 and partials[n - 1] < 0.0) or (lo > 0.0 and partials[n - 1] > 0.0))) {
        const y = lo * 2.0;
        const x = hi + y;
        if (y == x - hi) hi = x;
    }
    return hi;
}
/// `math.prod(iterable, *, start=1)`: `start * x0 * x1 ...` with Python's
/// `*` (ints stay ints).
fn __zy_math_prod(xs: anytype, start: anytype) ZyAny {
    var total = ZyAny.from(start);
    for (__zy_as_slice(xs)) |x| total = total.arith(ZyAny.from(x), '*');
    return total;
}
// Las funciones que el compilador no tiene como instrucción se piden a la
// biblioteca matemática de C, que es de donde las saca Python: así el
// último bit coincide en vez de parecerse.
const __zy_x_sinh = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "sinh" });
fn __zy_c_sinh(x: f64) f64 { return __zy_libm("sinh", __ZyM1, __zy_x_sinh)(x); }
const __zy_x_cosh = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "cosh" });
fn __zy_c_cosh(x: f64) f64 { return __zy_libm("cosh", __ZyM1, __zy_x_cosh)(x); }
const __zy_x_tanh = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "tanh" });
fn __zy_c_tanh(x: f64) f64 { return __zy_libm("tanh", __ZyM1, __zy_x_tanh)(x); }
const __zy_x_asinh = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "asinh" });
fn __zy_c_asinh(x: f64) f64 { return __zy_libm("asinh", __ZyM1, __zy_x_asinh)(x); }
const __zy_x_acosh = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "acosh" });
fn __zy_c_acosh(x: f64) f64 { return __zy_libm("acosh", __ZyM1, __zy_x_acosh)(x); }
const __zy_x_atanh = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "atanh" });
fn __zy_c_atanh(x: f64) f64 { return __zy_libm("atanh", __ZyM1, __zy_x_atanh)(x); }
const __zy_x_cbrt = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "cbrt" });
fn __zy_c_cbrt(x: f64) f64 { return __zy_libm("cbrt", __ZyM1, __zy_x_cbrt)(x); }
const __zy_x_exp2 = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "exp2" });
fn __zy_c_exp2(x: f64) f64 { return __zy_libm("exp2", __ZyM1, __zy_x_exp2)(x); }
const __zy_x_expm1 = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "expm1" });
fn __zy_c_expm1(x: f64) f64 { return __zy_libm("expm1", __ZyM1, __zy_x_expm1)(x); }
const __zy_x_log1p = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "log1p" });
fn __zy_c_log1p(x: f64) f64 { return __zy_libm("log1p", __ZyM1, __zy_x_log1p)(x); }
const __zy_x_erf = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "erf" });
fn __zy_c_erf(x: f64) f64 { return __zy_libm("erf", __ZyM1, __zy_x_erf)(x); }
const __zy_x_erfc = @extern(*const fn (f64) callconv(.c) f64, .{ .name = "erfc" });
fn __zy_c_erfc(x: f64) f64 { return __zy_libm("erfc", __ZyM1, __zy_x_erfc)(x); }
const __zy_x_fmod = @extern(*const fn (f64, f64) callconv(.c) f64, .{ .name = "fmod" });
fn __zy_c_fmod(a: f64, b: f64) f64 { return __zy_libm("fmod", __ZyM2, __zy_x_fmod)(a, b); }
const __zy_x_remainder = @extern(*const fn (f64, f64) callconv(.c) f64, .{ .name = "remainder" });
fn __zy_c_remainder(a: f64, b: f64) f64 { return __zy_libm("remainder", __ZyM2, __zy_x_remainder)(a, b); }
const __zy_x_nextafter = @extern(*const fn (f64, f64) callconv(.c) f64, .{ .name = "nextafter" });
fn __zy_c_nextafter(a: f64, b: f64) f64 { return __zy_libm("nextafter", __ZyM2, __zy_x_nextafter)(a, b); }
const __zy_c_ldexp = @extern(*const fn (f64, c_int) callconv(.c) f64, .{ .name = "ldexp" });
const __zy_c_frexp = @extern(*const fn (f64, *c_int) callconv(.c) f64, .{ .name = "frexp" });
const __zy_c_modf = @extern(*const fn (f64, *f64) callconv(.c) f64, .{ .name = "modf" });
fn __zy_math_sinh_try(x: f64) __zy_RErr!f64 { return __zy_math_range(x, __zy_c_sinh(x)); }
fn __zy_math_sinh(x: f64) f64 { return __zy_math_sinh_try(x) catch __zy_unhandled(); }
fn __zy_math_cosh_try(x: f64) __zy_RErr!f64 { return __zy_math_range(x, __zy_c_cosh(x)); }
fn __zy_math_cosh(x: f64) f64 { return __zy_math_cosh_try(x) catch __zy_unhandled(); }
fn __zy_math_tanh(x: f64) f64 { return __zy_c_tanh(x); }
fn __zy_math_asinh(x: f64) f64 { return __zy_c_asinh(x); }
fn __zy_math_acosh_try(x: f64) __zy_RErr!f64 {
    if (x < 1.0) return __zy_math_verr("expected argument value not less than 1", x);
    return __zy_c_acosh(x);
}
fn __zy_math_acosh(x: f64) f64 { return __zy_math_acosh_try(x) catch __zy_unhandled(); }
fn __zy_math_atanh_try(x: f64) __zy_RErr!f64 {
    if (x <= -1.0 or x >= 1.0) return __zy_math_verr("expected a number between -1 and 1", x);
    return __zy_c_atanh(x);
}
fn __zy_math_atanh(x: f64) f64 { return __zy_math_atanh_try(x) catch __zy_unhandled(); }
fn __zy_math_cbrt(x: f64) f64 { return __zy_c_cbrt(x); }
fn __zy_math_exp2_try(x: f64) __zy_RErr!f64 { return __zy_math_range(x, __zy_c_exp2(x)); }
fn __zy_math_exp2(x: f64) f64 { return __zy_math_exp2_try(x) catch __zy_unhandled(); }
fn __zy_math_expm1_try(x: f64) __zy_RErr!f64 { return __zy_math_range(x, __zy_c_expm1(x)); }
fn __zy_math_expm1(x: f64) f64 { return __zy_math_expm1_try(x) catch __zy_unhandled(); }
fn __zy_math_log1p_try(x: f64) __zy_RErr!f64 {
    if (x <= -1.0) return __zy_math_verr("expected argument value > -1", x);
    return __zy_c_log1p(x);
}
fn __zy_math_log1p(x: f64) f64 { return __zy_math_log1p_try(x) catch __zy_unhandled(); }
fn __zy_math_erf(x: f64) f64 { return __zy_c_erf(x); }
fn __zy_math_erfc(x: f64) f64 { return __zy_c_erfc(x); }
// `math.gamma` y `math.lgamma`: la aproximación de Lanczos, con los mismos
// coeficientes y el mismo orden de operaciones que Python.
//
// La `tgamma` de la biblioteca de C no sirve: da otro último bit —
// `math.gamma(0.5)` sale 1.772453850905516 en vez de 1.7724538509055159—
// y eso ya es una salida distinta. Python no la usa por la misma razón.
const __ZY_LANCZOS_G: f64 = 6.024680040776729583740234375;
const __ZY_LANCZOS_G_MH: f64 = 5.524680040776729583740234375;
const __ZY_PI: f64 = 3.141592653589793238462643383279502884197;
const __ZY_LOGPI: f64 = 1.144729885849400174143427351353058711647;
const __zy_lanczos_num = [_]f64{
    23531376880.410759688572007674451636754734846804940,
    42919803642.649098768957899047001988850926355848959,
    35711959237.355668049440185451547166705960488635843,
    17921034426.037209699919755754458931112671403265390,
    6039542586.3520280050642916443072979210699388420708,
    1439720407.3117216736632230727949123939715485786772,
    248874557.86205415651146038641322942321632125127801,
    31426415.585400194380614231628318205362874684987640,
    2876370.6289353724412254090516208496135991145378768,
    186056.26539522349504029498971604569928220784236328,
    8071.6720023658162106380029022722506138218516325024,
    210.82427775157934587250973392071336271166969580291,
    2.5066282746310002701649081771338373386264310793408,
};
const __zy_lanczos_den = [_]f64{
    0.0, 39916800.0, 120543840.0, 150917976.0, 105258076.0, 45995730.0,
    13339535.0, 2637558.0, 357423.0, 32670.0, 1925.0, 66.0, 1.0,
};
/// `gamma(n)` para los enteros pequeños, que es `(n-1)!` exacto.
const __zy_gamma_integral = [_]f64{
    1.0, 1.0, 2.0, 6.0, 24.0, 120.0, 720.0, 5040.0, 40320.0, 362880.0,
    3628800.0, 39916800.0, 479001600.0, 6227020800.0, 87178291200.0,
    1307674368000.0, 20922789888000.0, 355687428096000.0,
    6402373705728000.0, 121645100408832000.0, 2432902008176640000.0,
    51090942171709440000.0, 1124000727777607680000.0,
};
fn __zy_lanczos_sum(x: f64) f64 {
    var num: f64 = 0.0;
    var den: f64 = 0.0;
    if (x < 5.0) {
        var i: usize = __zy_lanczos_num.len;
        while (i > 0) {
            i -= 1;
            num = num * x + __zy_lanczos_num[i];
            den = den * x + __zy_lanczos_den[i];
        }
    } else {
        for (__zy_lanczos_num, __zy_lanczos_den) |n, d| {
            num = num / x + n;
            den = den / x + d;
        }
    }
    return num / den;
}
/// `sin(pi*x)`, calculado por el cuadrante para no perder precisión cerca
/// de los ceros, que es donde la fórmula de reflexión lo mira.
fn __zy_sinpi(x: f64) f64 {
    const y = __zy_c_fmod(@abs(x), 2.0);
    const n: i32 = @intFromFloat(@round(2.0 * y));
    const r: f64 = switch (n) {
        0 => __zy_c_sin(__ZY_PI * y),
        1 => __zy_c_cos(__ZY_PI * (y - 0.5)),
        2 => __zy_c_sin(__ZY_PI * (1.0 - y)),
        3 => -__zy_c_cos(__ZY_PI * (y - 1.5)),
        else => __zy_c_sin(__ZY_PI * (y - 2.0)),
    };
    return std.math.copysign(@as(f64, 1.0), x) * r;
}
/// Un entero no positivo: polo de gamma y lgamma.
inline fn __zy_math_gamma_pole(x: f64) bool {
    return x <= 0.0 and std.math.isFinite(x) and x == @floor(x);
}
fn __zy_math_gamma_try(x: f64) __zy_RErr!f64 {
    if (__zy_math_gamma_pole(x)) return __zy_math_verr("expected a noninteger or positive integer", x);
    return __zy_math_range(x, __zy_math_gamma_raw(x));
}
fn __zy_math_gamma(x: f64) f64 { return __zy_math_gamma_try(x) catch __zy_unhandled(); }
fn __zy_math_lgamma_try(x: f64) __zy_RErr!f64 {
    if (__zy_math_gamma_pole(x)) return __zy_math_verr("expected a noninteger or positive integer", x);
    return __zy_math_range(x, __zy_math_lgamma_raw(x));
}
fn __zy_math_lgamma(x: f64) f64 { return __zy_math_lgamma_try(x) catch __zy_unhandled(); }
fn __zy_math_gamma_raw(x: f64) f64 {
    if (!std.math.isFinite(x)) {
        if (std.math.isNan(x) or x > 0.0) return x;
        return std.math.nan(f64);
    }
    if (x == 0.0) return std.math.copysign(std.math.inf(f64), x);
    if (x == @floor(x)) {
        if (x < 0.0) return std.math.nan(f64);
        if (x <= 23.0) return __zy_gamma_integral[@as(usize, @intFromFloat(x)) - 1];
    }
    const absx = @abs(x);
    if (absx < 1e-20) return 1.0 / x;
    if (absx > 200.0) {
        if (x < 0.0) return 0.0 / __zy_sinpi(x);
        return std.math.inf(f64);
    }
    const y = absx + __ZY_LANCZOS_G_MH;
    // El error de esa suma se recupera y se devuelve al resultado: es lo
    // que le da el último bit.
    var z: f64 = undefined;
    if (absx > __ZY_LANCZOS_G_MH) {
        const q = y - absx;
        z = q - __ZY_LANCZOS_G_MH;
    } else {
        const q = y - __ZY_LANCZOS_G_MH;
        z = q - absx;
    }
    z = z * __ZY_LANCZOS_G / y;
    var r: f64 = undefined;
    if (x < 0.0) {
        r = -__ZY_PI / __zy_sinpi(absx) / absx * __zy_c_exp(y) / __zy_lanczos_sum(absx);
        r -= z * r;
        if (absx < 140.0) {
            r /= __zy_c_pow(y, absx - 0.5);
        } else {
            const sqrtpow = __zy_c_pow(y, absx / 2.0 - 0.25);
            r /= sqrtpow;
            r /= sqrtpow;
        }
    } else {
        r = __zy_lanczos_sum(absx) / __zy_c_exp(y);
        r += z * r;
        if (absx < 140.0) {
            r *= __zy_c_pow(y, absx - 0.5);
        } else {
            const sqrtpow = __zy_c_pow(y, absx / 2.0 - 0.25);
            r *= sqrtpow;
            r *= sqrtpow;
        }
    }
    return r;
}
fn __zy_math_lgamma_raw(x: f64) f64 {
    if (!std.math.isFinite(x)) {
        if (std.math.isNan(x)) return x;
        return std.math.inf(f64);
    }
    if (x == @floor(x) and x <= 2.0) {
        if (x <= 0.0) return std.math.inf(f64);
        return 0.0;
    }
    const absx = @abs(x);
    if (absx < 1e-20) return -__zy_c_log(absx);
    var r = __zy_c_log(__zy_lanczos_sum(absx)) - __ZY_LANCZOS_G;
    r += (absx - 0.5) * (__zy_c_log(absx + __ZY_LANCZOS_G - 0.5) - 1);
    if (x < 0.0) r = __ZY_LOGPI - __zy_c_log(@abs(__zy_sinpi(absx))) - __zy_c_log(absx) - r;
    return r;
}
fn __zy_math_fmod_try(x: f64, y: f64) __zy_RErr!f64 {
    if ((y == 0.0 or std.math.isInf(x)) and !std.math.isNan(x) and !std.math.isNan(y)) return __zy_math_err(__ZY_VALUE_ERROR, "math domain error");
    return __zy_c_fmod(x, y);
}
fn __zy_math_fmod(x: f64, y: f64) f64 { return __zy_math_fmod_try(x, y) catch __zy_unhandled(); }
fn __zy_math_remainder(x: f64, y: f64) f64 { return __zy_c_remainder(x, y); }
/// `math.nextafter(x, y, steps=None)`: with `steps`, that many floats
/// towards `y` (never past it), by CPython's integer steps on the bits.
fn __zy_math_nextafter_try(x: f64, y: f64, steps: ?i64) __zy_RErr!f64 {
    const n = steps orelse return __zy_c_nextafter(x, y);
    if (n < 0) return __zy_raise(__ZY_VALUE_ERROR, "steps must be a non-negative integer");
    const us: u64 = @intCast(n);
    if (us == 0) return x;
    if (std.math.isNan(x)) return x;
    if (std.math.isNan(y)) return y;
    var ux: u64 = @bitCast(x);
    const uy: u64 = @bitCast(y);
    if (ux == uy) return x;
    const sign_bit: u64 = 1 << 63;
    const ax = ux & ~sign_bit;
    const ay = uy & ~sign_bit;
    if (((ux ^ uy) & sign_bit) != 0) {
        if (ax + ay <= us) return y;
        if (ax < us) return @bitCast((uy & sign_bit) | (us - ax));
        ux -= us;
        return @bitCast(ux);
    }
    if (ax > ay) {
        if (ax - ay >= us) {
            ux -= us;
            return @bitCast(ux);
        }
        return y;
    }
    if (ay - ax >= us) {
        ux += us;
        return @bitCast(ux);
    }
    return y;
}
fn __zy_math_nextafter(x: f64, y: f64, steps: ?i64) f64 {
    return __zy_math_nextafter_try(x, y, steps) catch __zy_unhandled();
}
fn __zy_math_copysign(x: f64, y: f64) f64 { return std.math.copysign(x, y); }
fn __zy_math_ldexp_try(x: f64, e: i64) __zy_RErr!f64 { return __zy_math_range(x, __zy_math_ldexp_raw(x, e)); }
fn __zy_math_ldexp(x: f64, e: i64) f64 { return __zy_math_ldexp_try(x, e) catch __zy_unhandled(); }
fn __zy_math_ldexp_raw(x: f64, e: i64) f64 {
    const sgn: f64 = if (std.math.signbit(x)) -1.0 else 1.0;
    if (e > 2147483647) return if (x == 0.0) x else std.math.inf(f64) * sgn;
    if (e < -2147483648) return if (x == 0.0) x else 0.0 * sgn;
    return __zy_c_ldexp(x, @intCast(e));
}
/// `math.ulp(x)`: lo que separa a x de su vecino, alejándose del cero.
fn __zy_math_ulp(x: f64) f64 {
    if (std.math.isNan(x)) return x;
    const a = @abs(x);
    if (std.math.isInf(a)) return a;
    const nxt = __zy_c_nextafter(a, std.math.inf(f64));
    if (std.math.isInf(nxt)) return a - __zy_c_nextafter(a, 0.0);
    return nxt - a;
}
fn __zy_math_frexp(x: f64) struct { f64, ZyInt } {
    if (x == 0.0 or !std.math.isFinite(x)) return .{ x, ZyInt.fromI64(0) };
    var e: c_int = 0;
    const m = __zy_c_frexp(x, &e);
    return .{ m, ZyInt.fromI64(@intCast(e)) };
}
fn __zy_math_modf(x: f64) struct { f64, f64 } {
    var ip: f64 = 0;
    const fp = __zy_c_modf(x, &ip);
    return .{ fp, ip };
}
/// `math.isqrt(n)`: la raíz entera, redondeando hacia abajo.
fn __zy_math_isqrt(n0: anytype) ZyInt {
    const zn = __zy_zint(n0);
    if (zn.lt(ZyInt.fromI64(0))) @panic("ValueError: isqrt() argument must be nonnegative");
    if (zn.isBig()) {
        // Newton on the arbitrary-precision ints.
        const one = ZyInt.fromI64(1);
        const two = ZyInt.fromI64(2);
        var x = zn;
        var y = ZyInt.floordiv(ZyInt.add(x, one), two);
        while (y.lt(x)) {
            x = y;
            y = ZyInt.floordiv(ZyInt.add(x, ZyInt.floordiv(zn, x)), two);
        }
        return x;
    }
    const n = zn.small();
    if (n < 2) return ZyInt.fromI64(n);
    const un: u64 = @intCast(n);
    var r: u64 = @intFromFloat(@sqrt(@as(f64, @floatFromInt(un))));
    // El redondeo del `f64` puede dejarla a uno de distancia: se corrige.
    while (r > 0 and r > un / r) r -= 1;
    while ((r + 1) <= un / (r + 1)) r += 1;
    return ZyInt.fromI64(@intCast(r));
}
/// `math.comb(n, k)`: las combinaciones, sin pasar por el factorial.
fn __zy_math_comb(n: i64, k: i64) ZyInt {
    if (n < 0 or k < 0) @panic("ValueError: comb() arguments must be non-negative");
    if (k > n) return ZyInt.fromI64(0);
    const kk = if (k > n - k) n - k else k;
    var acc = ZyInt.fromI64(1);
    var i: i64 = 0;
    while (i < kk) : (i += 1) {
        acc = ZyInt.mul(acc, ZyInt.fromI64(n - i));
        acc = ZyInt.floordiv(acc, ZyInt.fromI64(i + 1));
    }
    return acc;
}
/// `math.perm(n, k)`: las variaciones. Sin `k`, es `n!`.
fn __zy_math_perm(n: i64, k_opt: ?i64) ZyInt {
    const k = k_opt orelse n;
    if (n < 0 or k < 0) @panic("ValueError: perm() arguments must be non-negative");
    if (k > n) return ZyInt.fromI64(0);
    var acc = ZyInt.fromI64(1);
    var i: i64 = 0;
    while (i < k) : (i += 1) acc = ZyInt.mul(acc, ZyInt.fromI64(n - i));
    return acc;
}
/// `math.sumprod(p, q)`: la suma de los productos, con la misma suma
/// exacta que `fsum`.
fn __zy_math_sumprod(a: anytype, b: anytype) f64 {
    const xa = __zy_as_slice(a);
    const xb = __zy_as_slice(b);
    var partials: [64]f64 = undefined;
    var n: usize = 0;
    var i: usize = 0;
    while (i < @min(xa.len, xb.len)) : (i += 1) {
        var x = __zy_toF64(xa[i]) * __zy_toF64(xb[i]);
        var j: usize = 0;
        var k: usize = 0;
        while (j < n) : (j += 1) {
            var y = partials[j];
            if (@abs(x) < @abs(y)) {
                const t = x;
                x = y;
                y = t;
            }
            const hi = x + y;
            const lo = y - (hi - x);
            if (lo != 0.0) {
                partials[k] = lo;
                k += 1;
            }
            x = hi;
        }
        n = k;
        if (n < partials.len) {
            partials[n] = x;
            n += 1;
        }
    }
    var total: f64 = 0;
    var q = n;
    while (q > 0) {
        q -= 1;
        total += partials[q];
    }
    return total;
}
fn __zy_math_dist(a: anytype, b: anytype) f64 {
    const xa = __zy_as_slice(a);
    const xb = __zy_as_slice(b);
    var acc: f64 = 0;
    var i: usize = 0;
    while (i < @min(xa.len, xb.len)) : (i += 1) {
        const d = __zy_toF64(xa[i]) - __zy_toF64(xb[i]);
        acc += d * d;
    }
    return @sqrt(acc);
}

/// Nanosegundos del reloj de pared o del monótono. En WebAssembly va directo
/// a `clock_time_get` de WASI: en wasi-libc `clockid_t` es un puntero y la
/// declaración de `std.c.clock_gettime` pasa un entero; con LTO esa firma
/// incompatible se vuelve código inalcanzable.
fn __zy_now_ns(monotonic: bool) i64 {
    if (__zy_is_wasm) {
        var ns: u64 = 0;
        _ = std.os.wasi.clock_time_get(if (monotonic) .MONOTONIC else .REALTIME, 1, &ns);
        return @intCast(ns);
    }
    if (comptime @import("builtin").os.tag == .windows) return __ZyWinClock.now(monotonic);
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(if (monotonic) .MONOTONIC else .REALTIME, &ts);
    return @as(i64, ts.sec) * 1_000_000_000 + @as(i64, ts.nsec);
}
/// Windows: el contador de rendimiento (monótono) y la hora del sistema
/// (en unidades de 100 ns desde 1601).
const __ZyWinClock = struct {
    extern "kernel32" fn QueryPerformanceCounter(out: *i64) callconv(.winapi) c_int;
    extern "kernel32" fn QueryPerformanceFrequency(out: *i64) callconv(.winapi) c_int;
    extern "kernel32" fn GetSystemTimePreciseAsFileTime(out: *u64) callconv(.winapi) void;
    extern "kernel32" fn Sleep(ms: u32) callconv(.winapi) void;
    extern "kernel32" fn GetCurrentProcess() callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GetCurrentThread() callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GetProcessTimes(h: ?*anyopaque, c: *u64, e: *u64, k: *u64, u: *u64) callconv(.winapi) c_int;
    extern "kernel32" fn GetThreadTimes(h: ?*anyopaque, c: *u64, e: *u64, k: *u64, u: *u64) callconv(.winapi) c_int;
    /// The CPU time (kernel and user) of the process or of this thread.
    fn cpu(thread: bool) i64 {
        var c: u64 = 0;
        var e: u64 = 0;
        var k: u64 = 0;
        var u: u64 = 0;
        _ = if (thread) GetThreadTimes(GetCurrentThread(), &c, &e, &k, &u) else GetProcessTimes(GetCurrentProcess(), &c, &e, &k, &u);
        return @intCast((k + u) * 100);
    }
    fn now(monotonic: bool) i64 {
        if (monotonic) {
            var c: i64 = 0;
            var f: i64 = 1;
            _ = QueryPerformanceCounter(&c);
            _ = QueryPerformanceFrequency(&f);
            return @intCast(@divTrunc(@as(i128, c) * 1_000_000_000, f));
        }
        var ft: u64 = 0;
        GetSystemTimePreciseAsFileTime(&ft);
        return (@as(i64, @intCast(ft)) - 116444736000000000) * 100;
    }
};
/// The CPU time of the process (`thread`: of this thread) in nanoseconds:
/// `time.process_time`, `time.thread_time`.
fn __zy_cpu_ns(thread: bool) i64 {
    if (__zy_is_wasm) {
        var ns: u64 = 0;
        _ = std.os.wasi.clock_time_get(if (thread) .THREAD_CPUTIME_ID else .PROCESS_CPUTIME_ID, 1, &ns);
        return @intCast(ns);
    }
    if (comptime @import("builtin").os.tag == .windows) return __ZyWinClock.cpu(thread);
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(if (thread) .THREAD_CPUTIME_ID else .PROCESS_CPUTIME_ID, &ts);
    return @as(i64, ts.sec) * 1_000_000_000 + @as(i64, ts.nsec);
}
fn __zy_time_process_time() f64 { return @as(f64, @floatFromInt(__zy_cpu_ns(false))) / 1e9; }
fn __zy_time_thread_time() f64 { return @as(f64, @floatFromInt(__zy_cpu_ns(true))) / 1e9; }
fn __zy_time_process_time_ns() ZyInt { return ZyInt.fromI64(__zy_cpu_ns(false)); }
fn __zy_time_thread_time_ns() ZyInt { return ZyInt.fromI64(__zy_cpu_ns(true)); }
fn __zy_time_monotonic_ns() ZyInt { return ZyInt.fromI64(__zy_now_ns(true)); }

fn __zy_clock(comptime monotonic: bool) f64 {
    return @as(f64, @floatFromInt(__zy_now_ns(monotonic))) / 1e9;
}
fn __zy_time_time() f64 { return __zy_clock(false); }
fn __zy_time_monotonic() f64 { return __zy_clock(true); }
fn __zy_time_perf_counter() f64 { return __zy_clock(true); }
fn __zy_time_time_ns() ZyInt {
    return ZyInt.fromI64(__zy_now_ns(false));
}
/// `time.sleep`: los demás hilos corren mientras este duerme (el
/// runtime, que ya soltó el GIL, llama a `__zy_sleep_raw`).
fn __zy_time_sleep(seconds: f64) void {
    __zy_gil_begin_blocking();
    defer __zy_gil_end_blocking();
    __zy_sleep_raw(seconds);
}
