// ---- Bucles paralelos automáticos (rt_spmd.zig) ----
//
// Se pega en el programa generado (ver codegen/mod.zig). El compilador
// (codegen/spmd.zig) convierte un bucle `for ... in range(...)` cuyas vueltas
// son independientes en una función `block` que procesa un tramo de vueltas
// con vectores SIMD y máscaras; aquí se reparte ese trabajo entre los núcleos
// y se juntan los acumuladores. Diseño: docs/DISENO_HARDWARE.md.
//
// La región no tiene efectos visibles: si algo en cualquier lane hubiera sido
// una excepción en Python (dividir por cero, un entero que no cabe en 64
// bits), `block` lo anota en `bad`, el resultado se descarta y el programa
// ejecuta el bucle original, en serie, que lanza lo mismo que Python.

const __zy_spmd_threads = !@import("builtin").single_threaded and !__zy_is_wasm;

/// ¿Multiplica la CPU destino enteros de 64 bits en vectores? AVX2 no (se
/// emula y el bucle en lanes pierde contra el escalar: spmd.zig `intHeavy`);
/// AVX-512DQ sí (`vpmullq`).
const __zy_vmul64 = switch (@import("builtin").cpu.arch) {
    .x86_64 => std.Target.x86.featureSetHas(@import("builtin").cpu.features, .avx512dq),
    else => false,
};

/// `a*b + c` por lane en una instrucción, si la CPU tiene FMA
/// (`__zy_has_fma`, runtime.zig).
inline fn __zy_vfma(a: anytype, b: @TypeOf(a), c: @TypeOf(a)) @TypeOf(a) {
    if (comptime __zy_has_fma) return @mulAdd(@TypeOf(a), a, b, c);
    return a * b + c;
}

/// Algún lane activo cumple la condición.
inline fn __zy_sv_any(m: anytype) bool {
    return @reduce(.Or, m);
}

// ── Aritmética comprobada: solo miran las lanes activas (`m`) ──────────
inline fn __zy_sv_add(a: anytype, b: @TypeOf(a), m: anytype, bad: *bool) @TypeOf(a) {
    const r = @addWithOverflow(a, b);
    bad.* = bad.* or @reduce(.Or, m & (r[1] != @as(@TypeOf(r[1]), @splat(0))));
    return r[0];
}
inline fn __zy_sv_sub(a: anytype, b: @TypeOf(a), m: anytype, bad: *bool) @TypeOf(a) {
    const r = @subWithOverflow(a, b);
    bad.* = bad.* or @reduce(.Or, m & (r[1] != @as(@TypeOf(r[1]), @splat(0))));
    return r[0];
}
inline fn __zy_sv_mul(a: anytype, b: @TypeOf(a), m: anytype, bad: *bool) @TypeOf(a) {
    const V = @TypeOf(a);
    // Lo normal: los dos factores caben en 32 bits y el producto no puede
    // desbordar; se multiplica sin comprobar lane por lane (AVX2 no tiene
    // multiplicación de 64 bits con desbordamiento: se emularía).
    const lo: V = @splat(-(1 << 31));
    const hi: V = @splat(1 << 31);
    const chicos = (a >= lo) & (a < hi) & (b >= lo) & (b < hi);
    if (@reduce(.And, chicos | !m)) return a *% b;
    const r = @mulWithOverflow(a, b);
    bad.* = bad.* or @reduce(.Or, m & (r[1] != @as(@TypeOf(r[1]), @splat(0))));
    return r[0];
}
inline fn __zy_sv_neg(a: anytype, m: anytype, bad: *bool) @TypeOf(a) {
    return __zy_sv_sub(@as(@TypeOf(a), @splat(0)), a, m, bad);
}
/// `//` entre enteros, con el redondeo hacia abajo de Python.
inline fn __zy_sv_floordiv(a: anytype, b: @TypeOf(a), m: anytype, bad: *bool) @TypeOf(a) {
    const V = @TypeOf(a);
    const zero: V = @splat(0);
    const one: V = @splat(1);
    const lo: V = @splat(std.math.minInt(i64));
    const mone: V = @splat(-1);
    bad.* = bad.* or @reduce(.Or, m & (b == zero)) or @reduce(.Or, m & (a == lo) & (b == mone));
    // Las lanes inactivas o inválidas dividen por 1: no pueden atrapar.
    const ok = m & (b != zero) & !((a == lo) & (b == mone));
    return @divFloor(a, @select(i64, ok, b, one));
}
/// `%` entre enteros: el resto con el signo del divisor, como Python.
inline fn __zy_sv_mod(a: anytype, b: @TypeOf(a), m: anytype, bad: *bool) @TypeOf(a) {
    const V = @TypeOf(a);
    const zero: V = @splat(0);
    const one: V = @splat(1);
    bad.* = bad.* or @reduce(.Or, m & (b == zero));
    const ok = m & (b != zero) & (b != @as(V, @splat(-1)));
    const d = @select(i64, ok, b, one);
    return @select(i64, ok, a -% d *% @divFloor(a, d), zero);
}
/// `/`: siempre float; dividir por cero es ZeroDivisionError.
inline fn __zy_sv_fdiv(a: anytype, b: @TypeOf(a), m: anytype, bad: *bool) @TypeOf(a) {
    const V = @TypeOf(a);
    bad.* = bad.* or @reduce(.Or, m & (b == @as(V, @splat(0.0))));
    return a / @select(f64, m, b, @as(V, @splat(1.0)));
}
inline fn __zy_sv_ffloordiv(a: anytype, b: @TypeOf(a), m: anytype, bad: *bool) @TypeOf(a) {
    return @floor(__zy_sv_fdiv(a, b, m, bad));
}
inline fn __zy_sv_fmod(a: anytype, b: @TypeOf(a), m: anytype, bad: *bool) @TypeOf(a) {
    const q = @floor(__zy_sv_fdiv(a, b, m, bad));
    return a - b * q;
}
/// `math.sqrt`: un negativo es ValueError.
inline fn __zy_sv_sqrt(a: anytype, m: anytype, bad: *bool) @TypeOf(a) {
    const V = @TypeOf(a);
    bad.* = bad.* or @reduce(.Or, m & (a < @as(V, @splat(0.0))));
    return @sqrt(@select(f64, m, a, @as(V, @splat(0.0))));
}
// ── Funciones de `math`, con las excepciones de Python como anomalía ──
inline fn __zy_sv_inf(x: anytype) @Vector(@typeInfo(@TypeOf(x)).vector.len, bool) {
    const V = @TypeOf(x);
    return @abs(x) == @as(V, @splat(std.math.inf(f64)));
}
// Versiones vectoriales de exp, log, sin y cos (los algoritmos de fdlibm /
// musl, ~1 ulp): LLVM las calcula lane por lane llamando a la libm escalar.
// Fuera del rango que cubren (argumentos enormes, subnormales), lane por
// lane con la escalar.

/// 2^n para `n` en el rango normal, construido en los bits.
inline fn __zy_vm_pow2(n: anytype) @Vector(@typeInfo(@TypeOf(n)).vector.len, f64) {
    const W = @typeInfo(@TypeOf(n)).vector.len;
    const bits = (n +% @as(@Vector(W, i64), @splat(1023))) << @splat(52);
    return @bitCast(bits);
}

fn __zy_vm_exp(x: anytype) @TypeOf(x) {
    const V = @TypeOf(x);
    const W = @typeInfo(V).vector.len;
    // Solo el rango donde el resultado es normal; lo demás, escalar.
    const lo: V = @splat(-708.0);
    const hi: V = @splat(709.0);
    const en = (x > lo) & (x < hi);
    if (!@reduce(.And, en)) {
        var r = x;
        inline for (0..W) |q| r[q] = @exp(x[q]);
        return r;
    }
    const ln2hi: V = @splat(6.93147180369123816490e-01);
    const ln2lo: V = @splat(1.90821492927058770002e-10);
    const inv_ln2: V = @splat(1.44269504088896338700e+00);
    const kf = @round(x * inv_ln2);
    const hi_ = x - kf * ln2hi;
    const lo_ = kf * ln2lo;
    const r = hi_ - lo_;
    const z = r * r;
    const P1: V = @splat(1.66666666666666019037e-01);
    const P2: V = @splat(-2.77777777770155933842e-03);
    const P3: V = @splat(6.61375632143793436117e-05);
    const P4: V = @splat(-1.65339022054652515390e-06);
    const P5: V = @splat(4.13813679705723846039e-08);
    const c = r - z * (P1 + z * (P2 + z * (P3 + z * (P4 + z * P5))));
    const one: V = @splat(1.0);
    const two: V = @splat(2.0);
    const y = one - ((lo_ - (r * c) / (two - c)) - hi_);
    const k: @Vector(W, i64) = @intFromFloat(kf);
    return y * __zy_vm_pow2(k);
}

fn __zy_vm_log(x: anytype) @TypeOf(x) {
    const V = @TypeOf(x);
    const W = @typeInfo(V).vector.len;
    const I = @Vector(W, i64);
    // Solo normales positivos finitos; lo demás, escalar.
    const tiny: V = @splat(2.2250738585072014e-308);
    const big: V = @splat(std.math.floatMax(f64));
    const en = (x >= tiny) & (x <= big);
    if (!@reduce(.And, en)) {
        var r = x;
        inline for (0..W) |q| r[q] = @log(x[q]);
        return r;
    }
    const bits: I = @bitCast(x);
    // x = 2^k * m, m en [sqrt(2)/2, sqrt(2)).
    var hx = bits >> @splat(32);
    hx +%= @splat(0x3ff00000 - 0x3fe6a09e);
    const k = (hx >> @splat(20)) - @as(I, @splat(0x3ff));
    hx = (hx & @as(I, @splat(0x000fffff))) + @as(I, @splat(0x3fe6a09e));
    const mbits = (hx << @splat(32)) | (bits & @as(I, @splat(0xffffffff)));
    const mm: V = @bitCast(mbits);
    const f = mm - @as(V, @splat(1.0));
    const hfsq = @as(V, @splat(0.5)) * f * f;
    const s = f / (@as(V, @splat(2.0)) + f);
    const z = s * s;
    const w = z * z;
    const Lg1: V = @splat(6.666666666666735130e-01);
    const Lg2: V = @splat(3.999999999940941908e-01);
    const Lg3: V = @splat(2.857142874366239149e-01);
    const Lg4: V = @splat(2.222219843214978396e-01);
    const Lg5: V = @splat(1.818357216161805012e-01);
    const Lg6: V = @splat(1.531383769920937332e-01);
    const Lg7: V = @splat(1.479819860511658591e-01);
    const t1 = w * (Lg2 + w * (Lg4 + w * Lg6));
    const t2 = z * (Lg1 + w * (Lg3 + w * (Lg5 + w * Lg7)));
    const R = t2 + t1;
    const dk: V = @floatFromInt(k);
    const ln2hi: V = @splat(6.93147180369123816490e-01);
    const ln2lo: V = @splat(1.90821492927058770002e-10);
    return dk * ln2hi - ((hfsq - (s * (hfsq + R) + dk * ln2lo)) - f);
}

/// sin y cos a la vez: reducción por π/2 en tres partes (Cody-Waite) y los
/// núcleos de musl. Vale para |x| < 2^20 · π/2.
fn __zy_vm_sincos(comptime want_sin: bool, x: anytype) @TypeOf(x) {
    const V = @TypeOf(x);
    const W = @typeInfo(V).vector.len;
    const I = @Vector(W, i64);
    const lim: V = @splat(1.6e6);
    if (!@reduce(.And, @abs(x) < lim)) {
        var r = x;
        inline for (0..W) |q| r[q] = if (want_sin) @sin(x[q]) else @cos(x[q]);
        return r;
    }
    const nf = @round(x * @as(V, @splat(6.36619772367581382433e-01)));
    const r = ((x - nf * @as(V, @splat(1.57079632673412561417e+00))) -
        nf * @as(V, @splat(6.07710050630396597660e-11))) -
        nf * @as(V, @splat(2.02226624871116645580e-21));
    const n: I = @intFromFloat(nf);
    const z = r * r;
    // sin(r)
    const S1: V = @splat(-1.66666666666666324348e-01);
    const S2: V = @splat(8.33333333332248946124e-03);
    const S3: V = @splat(-1.98412698298579493134e-04);
    const S4: V = @splat(2.75573137070700676789e-06);
    const S5: V = @splat(-2.50507602534068634195e-08);
    const S6: V = @splat(1.58969099521155010221e-10);
    const sr = r + r * z * (S1 + z * (S2 + z * (S3 + z * (S4 + z * (S5 + z * S6)))));
    // cos(r)
    const C1: V = @splat(4.16666666666666019037e-02);
    const C2: V = @splat(-1.38888888888741095749e-03);
    const C3: V = @splat(2.48015872894767294178e-05);
    const C4: V = @splat(-2.75573143513906633035e-07);
    const C5: V = @splat(2.08757232129817482790e-09);
    const C6: V = @splat(-1.13596475577881948265e-11);
    const cz = z * (C1 + z * (C2 + z * (C3 + z * (C4 + z * (C5 + z * C6)))));
    const hz = @as(V, @splat(0.5)) * z;
    const one: V = @splat(1.0);
    const wv = one - hz;
    const cr = wv + (((one - wv) - hz) + z * cz);
    // Cuadrante: sin → (sr, cr, -sr, -cr); cos → (cr, -sr, -cr, sr).
    const q = if (want_sin) n & @as(I, @splat(3)) else (n +% @as(I, @splat(1))) & @as(I, @splat(3));
    const use_cos = (q & @as(I, @splat(1))) != @as(I, @splat(0));
    const neg = (q & @as(I, @splat(2))) != @as(I, @splat(0));
    const v = @select(f64, use_cos, cr, sr);
    return @select(f64, neg, -v, v);
}

/// `math.exp`: un resultado que desborda es OverflowError.
inline fn __zy_sv_exp(x: anytype, m: anytype, bad: *bool) @TypeOf(x) {
    // Las lanes inactivas con un valor neutro (no fuerzan la vía escalar).
    const r = __zy_vm_exp(@select(f64, m, x, @as(@TypeOf(x), @splat(0.0))));
    bad.* = bad.* or @reduce(.Or, m & __zy_sv_inf(r) & !__zy_sv_inf(x));
    return r;
}
/// `math.log`, `log2`, `log10`: fuera del dominio (x <= 0) es ValueError.
inline fn __zy_sv_log(comptime which: u8, x: anytype, m: anytype, bad: *bool) @TypeOf(x) {
    const V = @TypeOf(x);
    bad.* = bad.* or @reduce(.Or, m & (x <= @as(V, @splat(0.0))));
    const y = @select(f64, m, x, @as(V, @splat(1.0)));
    return switch (which) {
        'e' => __zy_vm_log(y),
        '2' => @log2(y),
        else => @log10(y),
    };
}
/// `math.sin`, `cos`, `tan`: de un infinito es ValueError.
inline fn __zy_sv_trig(comptime which: u8, x: anytype, m: anytype, bad: *bool) @TypeOf(x) {
    bad.* = bad.* or @reduce(.Or, m & __zy_sv_inf(x));
    const y = @select(f64, m, x, @as(@TypeOf(x), @splat(0.0)));
    return switch (which) {
        's' => __zy_vm_sincos(true, y),
        'c' => __zy_vm_sincos(false, y),
        else => @tan(y),
    };
}
/// Funciones sin versión vectorial en Zig: lane por lane.
inline fn __zy_sv_map1(comptime f: fn (f64) f64, x: anytype) @TypeOf(x) {
    var r = x;
    inline for (0..@typeInfo(@TypeOf(x)).vector.len) |q| r[q] = f(x[q]);
    return r;
}
inline fn __zy_sv_map2(comptime f: fn (f64, f64) f64, x: anytype, y: @TypeOf(x)) @TypeOf(x) {
    var r = x;
    inline for (0..@typeInfo(@TypeOf(x)).vector.len) |q| r[q] = f(x[q], y[q]);
    return r;
}
fn __zy_sv_atan1(x: f64) f64 {
    return std.math.atan(x);
}
fn __zy_sv_atan2f(y: f64, x: f64) f64 {
    return std.math.atan2(y, x);
}
fn __zy_sv_hypotf(x: f64, y: f64) f64 {
    return std.math.hypot(x, y);
}
/// `math.floor`, `ceil`, `trunc`: un entero; de un infinito o NaN es un
/// error, y uno enorme sería un entero grande: anomalía.
inline fn __zy_sv_round(comptime which: u8, x: anytype, m: anytype, bad: *bool) @Vector(@typeInfo(@TypeOf(x)).vector.len, i64) {
    const V = @TypeOf(x);
    const r = switch (which) {
        'f' => @floor(x),
        'c' => @ceil(x),
        else => @trunc(x),
    };
    const lim: V = @splat(4.0e18);
    const ok = (r < lim) & (r > -lim); // también descarta NaN
    bad.* = bad.* or @reduce(.Or, m & !ok);
    return @intFromFloat(@select(f64, ok, r, @as(V, @splat(0.0))));
}

inline fn __zy_sv_iabs(a: anytype, m: anytype, bad: *bool) @TypeOf(a) {
    const V = @TypeOf(a);
    bad.* = bad.* or @reduce(.Or, m & (a == @as(V, @splat(std.math.minInt(i64)))));
    return @select(i64, a < @as(V, @splat(0)), @as(V, @splat(0)) -% a, a);
}

/// Entero → float en lanes. AVX2 no tiene esa conversión para 64 bits (se
/// hace lane por lane, extrayendo e insertando): con |x| < 2^51, sumar un
/// número mágico a los bits y restarlo como float da el valor exacto con dos
/// instrucciones vectoriales.
inline fn __zy_sv_i2f(x: anytype) @Vector(@typeInfo(@TypeOf(x)).vector.len, f64) {
    const W = @typeInfo(@TypeOf(x)).vector.len;
    const V = @Vector(W, i64);
    const F = @Vector(W, f64);
    if (W == 1) return @floatFromInt(x);
    const lim: V = @splat(1 << 51);
    if (@reduce(.And, (x < lim) & (x > -lim))) {
        const magic: V = @splat(0x4338000000000000);
        const f: F = @bitCast(x +% magic);
        return f - @as(F, @splat(6755399441055744.0));
    }
    return @floatFromInt(x);
}

// ── Listas ─────────────────────────────────────────────────────────────
/// El tipo de elemento de una lista (`ZyList(T)` o un slice nativo).
fn __zy_spmd_elem(comptime T: type) type {
    if (@typeInfo(T) == .pointer) return @typeInfo(T).pointer.child;
    return @typeInfo(@FieldType(@typeInfo(@FieldType(T, "items")).pointer.child, "items")).pointer.child;
}
/// Sus elementos, como slice.
fn __zy_spmd_slice(x: anytype) []__zy_spmd_elem(@TypeOf(x)) {
    if (@typeInfo(@TypeOf(x)) == .pointer) return @constCast(x);
    return x.items.items;
}
/// El valor de lane de un elemento: un ZyInt pequeño como i64 (uno grande
/// es una anomalía), el resto tal cual.
inline fn __zy_sv_V(comptime E: type) type {
    return if (E == ZyInt) i64 else E;
}
/// `xs[first + q]` para las W lanes, sabiendo en compilación que son
/// contiguas (el índice es la variable del bucle, de paso 1, más una
/// constante). Dentro de la lista: una sola carga, sin mirar lane por lane
/// (leer lanes inactivas no hace daño). En los bordes, lane por lane.
inline fn __zy_sv_ldc(ptr: anytype, len: i64, first: i64, idx: anytype, m: anytype, bad: *bool) @Vector(@typeInfo(@TypeOf(idx)).vector.len, __zy_sv_V(@TypeOf(ptr[0]))) {
    const E = @TypeOf(ptr[0]);
    const W = @typeInfo(@TypeOf(idx)).vector.len;
    if (first >= 0 and first + W <= len) {
        const u: usize = @intCast(first);
        if (E == ZyInt) {
            const raw: @Vector(W, i64) = @bitCast(ptr[u..][0..W].*);
            // Un entero grande en una lane activa es una anomalía.
            bad.* = bad.* or @reduce(.Or, m & ((raw & @as(@Vector(W, i64), @splat(1))) != @as(@Vector(W, i64), @splat(0))));
            return raw >> @splat(1);
        }
        return ptr[u..][0..W].*;
    }
    return __zy_sv_ld(ptr, len, idx, m, bad);
}
/// `xs[idx]` en las lanes activas, con los índices negativos de Python y
/// comprobando límites, lane por lane.
inline fn __zy_sv_ld(ptr: anytype, len: i64, idx: anytype, m: anytype, bad: *bool) @Vector(@typeInfo(@TypeOf(idx)).vector.len, __zy_sv_V(@TypeOf(ptr[0]))) {
    const E = @TypeOf(ptr[0]);
    const W = @typeInfo(@TypeOf(idx)).vector.len;
    const R = @Vector(W, __zy_sv_V(E));
    var r: R = @splat(0);
    inline for (0..W) |q| {
        if (m[q]) {
            var k = idx[q];
            if (k < 0) k += len;
            if (k < 0 or k >= len) {
                bad.* = true;
            } else {
                const e = ptr[@intCast(k)];
                if (E == ZyInt) {
                    if (e.isBig()) bad.* = true else r[q] = e.small();
                } else r[q] = e;
            }
        }
    }
    return r;
}
/// `xs[first + q] = v` con lanes contiguas (ver `__zy_sv_ldc`): con todas
/// las lanes activas y dentro de la lista, una sola escritura.
inline fn __zy_sv_stc(ptr: anytype, len: i64, first: i64, idx: anytype, v: anytype, m: anytype, bad: *bool) void {
    const E = @TypeOf(ptr[0]);
    const W = @typeInfo(@TypeOf(idx)).vector.len;
    if (first >= 0 and first + W <= len and @reduce(.And, m)) {
        const u: usize = @intCast(first);
        if (E == ZyInt) {
            const lo: @Vector(W, i64) = @splat(-(1 << 62));
            const hi: @Vector(W, i64) = @splat(1 << 62);
            if (@reduce(.Or, (v < lo) | (v >= hi))) {
                bad.* = true;
                return;
            }
            ptr[u..][0..W].* = @bitCast(v << @splat(1));
            return;
        }
        ptr[u..][0..W].* = v;
        return;
    }
    __zy_sv_st(ptr, len, idx, v, m, bad);
}
/// `xs[idx] = v` en las lanes activas.
inline fn __zy_sv_st(ptr: anytype, len: i64, idx: anytype, v: anytype, m: anytype, bad: *bool) void {
    const E = @TypeOf(ptr[0]);
    const W = @typeInfo(@TypeOf(idx)).vector.len;
    inline for (0..W) |q| {
        if (m[q]) {
            var k = idx[q];
            if (k < 0) k += len;
            if (k < 0 or k >= len) {
                bad.* = true;
            } else if (E == ZyInt) {
                // Un entero que no cabe en el pequeño sería un entero grande.
                if (v[q] < -(1 << 62) or v[q] >= (1 << 62)) bad.* = true else ptr[@intCast(k)] = ZyInt.fromI64(v[q]);
            } else {
                ptr[@intCast(k)] = v[q];
            }
        }
    }
}

// ── Listas de listas ───────────────────────────────────────────────────
/// La fila `r` de una lista de listas, como slice (o null si `r` se sale).
inline fn __zy_sv_row(rows: anytype, nrows: i64, r0: i64) ?[]__zy_spmd_elem(@TypeOf(rows[0])) {
    var r = r0;
    if (r < 0) r += nrows;
    if (r < 0 or r >= nrows) return null;
    return __zy_spmd_slice(rows[@intCast(r)]);
}
/// `xs[r][c + q]` con la fila igual en todas las lanes y las columnas
/// contiguas (`b[k][j]`, `j` la variable de las lanes).
inline fn __zy_sv_ld2c(rows: anytype, nrows: i64, r: i64, first: i64, idx: anytype, m: anytype, bad: *bool) @Vector(@typeInfo(@TypeOf(idx)).vector.len, __zy_sv_V(__zy_spmd_elem(@TypeOf(rows[0])))) {
    const row = __zy_sv_row(rows, nrows, r) orelse {
        bad.* = bad.* or @reduce(.Or, m);
        return @splat(0);
    };
    return __zy_sv_ldc(row.ptr, @intCast(row.len), first, idx, m, bad);
}
/// `xs[r][c]` igual en todas las lanes: un valor.
inline fn __zy_sv_ld2s(comptime W: usize, rows: anytype, nrows: i64, r: i64, c0: i64, m: anytype, bad: *bool) @Vector(W, __zy_sv_V(__zy_spmd_elem(@TypeOf(rows[0])))) {
    const E = __zy_spmd_elem(@TypeOf(rows[0]));
    if (!@reduce(.Or, m)) return @splat(0);
    const row = __zy_sv_row(rows, nrows, r) orelse {
        bad.* = true;
        return @splat(0);
    };
    var c = c0;
    if (c < 0) c += @intCast(row.len);
    if (c < 0 or c >= row.len) {
        bad.* = true;
        return @splat(0);
    }
    const e = row[@intCast(c)];
    if (E == ZyInt) {
        if (e.isBig()) {
            bad.* = true;
            return @splat(0);
        }
        return @splat(e.small());
    }
    return @splat(e);
}
/// `xs[r][c]` con fila y columna de cada lane.
inline fn __zy_sv_ld2(rows: anytype, nrows: i64, r: anytype, c: anytype, m: anytype, bad: *bool) @Vector(@typeInfo(@TypeOf(r)).vector.len, __zy_sv_V(__zy_spmd_elem(@TypeOf(rows[0])))) {
    const W = @typeInfo(@TypeOf(r)).vector.len;
    var out: @Vector(W, __zy_sv_V(__zy_spmd_elem(@TypeOf(rows[0])))) = @splat(0);
    inline for (0..W) |q| {
        if (m[q]) {
            const one: @Vector(1, bool) = @splat(true);
            out[q] = __zy_sv_ld2s(1, rows, nrows, r[q], c[q], one, bad)[0];
        }
    }
    return out;
}
/// `xs[r][c + q] = v` con la fila igual en todas las lanes.
inline fn __zy_sv_st2c(rows: anytype, nrows: i64, r: i64, first: i64, idx: anytype, v: anytype, m: anytype, bad: *bool) void {
    const row = __zy_sv_row(rows, nrows, r) orelse {
        bad.* = bad.* or @reduce(.Or, m);
        return;
    };
    __zy_sv_stc(row.ptr, @intCast(row.len), first, idx, v, m, bad);
}

/// Una fila de una lista de listas, ya resuelta: sus elementos y cuántos.
fn __ZyRow(comptime E: type) type {
    return struct { ptr: [*]E, len: i64 };
}
/// Tabla contigua con las filas de una lista de listas, hecha al entrar en
/// la región: cada fila es una `ZyList` que apunta a otra parte del montón,
/// y buscarla en cada vuelta (`b[k]`) son dos lecturas dependientes a
/// memoria dispersa; con la tabla, una lectura secuencial.
fn __zy_spmd_rowtab(rows: anytype, nrows: i64) ?[]__ZyRow(__zy_spmd_elem(@TypeOf(rows[0]))) {
    const E = __zy_spmd_elem(@TypeOf(rows[0]));
    const n: usize = @intCast(nrows);
    const t = std.heap.c_allocator.alloc(__ZyRow(E), n) catch return null;
    for (0..n) |k| {
        const s = __zy_spmd_slice(rows[k]);
        t[k] = .{ .ptr = s.ptr, .len = @intCast(s.len) };
    }
    return t;
}
inline fn __zy_sv_trow(tab: anytype, nrows: i64, r0: i64) ?@TypeOf(tab[0]) {
    var r = r0;
    if (r < 0) r += nrows;
    if (r < 0 or r >= nrows) return null;
    return tab[@intCast(r)];
}
/// `b[r][c + q]` con la tabla de filas: fila igual en todas las lanes y
/// columnas contiguas.
inline fn __zy_sv_ldtc(tab: anytype, nrows: i64, r: i64, first: i64, idx: anytype, m: anytype, bad: *bool) @Vector(@typeInfo(@TypeOf(idx)).vector.len, __zy_sv_V(@typeInfo(@FieldType(@TypeOf(tab[0]), "ptr")).pointer.child)) {
    const row = __zy_sv_trow(tab, nrows, r) orelse {
        bad.* = bad.* or @reduce(.Or, m);
        return @splat(0);
    };
    return __zy_sv_ldc(row.ptr, row.len, first, idx, m, bad);
}

// Con la fila ya resuelta una vez por vuelta externa (`a[i]` no cambia
// mientras se recorren `j` y `k`): solo queda comprobar la columna.
inline fn __zy_sv_ldrs(comptime W: usize, row: anytype, c0: i64, m: anytype, bad: *bool) @Vector(W, __zy_sv_V(@typeInfo(@TypeOf(row.?)).pointer.child)) {
    const E = @typeInfo(@TypeOf(row.?)).pointer.child;
    const r = row orelse {
        bad.* = bad.* or @reduce(.Or, m);
        return @splat(0);
    };
    var c = c0;
    if (c < 0) c += @intCast(r.len);
    if (c < 0 or c >= r.len) {
        bad.* = bad.* or @reduce(.Or, m);
        return @splat(0);
    }
    const e = r[@intCast(c)];
    if (E == ZyInt) {
        if (e.isBig()) {
            bad.* = bad.* or @reduce(.Or, m);
            return @splat(0);
        }
        return @splat(e.small());
    }
    return @splat(e);
}
inline fn __zy_sv_ldrc(row: anytype, first: i64, idx: anytype, m: anytype, bad: *bool) @Vector(@typeInfo(@TypeOf(idx)).vector.len, __zy_sv_V(@typeInfo(@TypeOf(row.?)).pointer.child)) {
    const r = row orelse {
        bad.* = bad.* or @reduce(.Or, m);
        return @splat(0);
    };
    return __zy_sv_ldc(r.ptr, @intCast(r.len), first, idx, m, bad);
}
inline fn __zy_sv_ldrg(row: anytype, idx: anytype, m: anytype, bad: *bool) @Vector(@typeInfo(@TypeOf(idx)).vector.len, __zy_sv_V(@typeInfo(@TypeOf(row.?)).pointer.child)) {
    const r = row orelse {
        bad.* = bad.* or @reduce(.Or, m);
        return @splat(0);
    };
    return __zy_sv_ld(r.ptr, @intCast(r.len), idx, m, bad);
}
inline fn __zy_sv_strc(row: anytype, first: i64, idx: anytype, v: anytype, m: anytype, bad: *bool) void {
    const r = row orelse {
        bad.* = bad.* or @reduce(.Or, m);
        return;
    };
    __zy_sv_stc(r.ptr, @intCast(r.len), first, idx, v, m, bad);
}

/// Las filas de una lista de listas que se escribe tienen que ser objetos
/// distintos entre sí (`[[0.0] * n] * n` repite la misma fila) y distintos
/// de todo lo que se lee: si no, una vuelta vería lo que escribe otra.
/// Devuelve las direcciones de sus filas, ordenadas, o null si se repiten.
fn __zy_spmd_rows_sorted(rows: anytype, nrows: i64) ?[]usize {
    const n: usize = @intCast(nrows);
    const out = std.heap.c_allocator.alloc(usize, n) catch return null;
    for (0..n) |k| out[k] = @intFromPtr(__zy_spmd_slice(rows[k]).ptr);
    std.mem.sort(usize, out, {}, std.sort.asc(usize));
    var k: usize = 1;
    while (k < n) : (k += 1) {
        if (out[k] == out[k - 1]) {
            std.heap.c_allocator.free(out);
            return null;
        }
    }
    return out;
}
fn __zy_spmd_has(sorted: []const usize, p: usize) bool {
    var lo: usize = 0;
    var hi: usize = sorted.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (sorted[mid] == p) return true;
        if (sorted[mid] < p) lo = mid + 1 else hi = mid;
    }
    return false;
}
/// ¿Alguna fila de `rows` está en `sorted`?
fn __zy_spmd_rows_meet(sorted: []const usize, rows: anytype, nrows: i64) bool {
    for (0..@as(usize, @intCast(nrows))) |k| {
        if (__zy_spmd_has(sorted, @intFromPtr(__zy_spmd_slice(rows[k]).ptr))) return true;
    }
    return false;
}
/// Copia de las filas de una lista de listas (para restaurarla si la
/// región se descarta).
fn __zy_spmd_rows_snap(rows: anytype, nrows: i64) ?[][]__zy_spmd_elem(@TypeOf(rows[0])) {
    const E = __zy_spmd_elem(@TypeOf(rows[0]));
    const n: usize = @intCast(nrows);
    const out = std.heap.c_allocator.alloc([]E, n) catch return null;
    for (0..n) |k| {
        out[k] = std.heap.c_allocator.dupe(E, __zy_spmd_slice(rows[k])) catch {
            for (out[0..k]) |s| std.heap.c_allocator.free(s);
            std.heap.c_allocator.free(out);
            return null;
        };
    }
    return out;
}
fn __zy_spmd_rows_restore(rows: anytype, snap: anytype, restore: bool) void {
    for (snap, 0..) |s, k| {
        if (restore) @memcpy(__zy_spmd_slice(rows[k])[0..s.len], s);
        std.heap.c_allocator.free(s);
    }
    std.heap.c_allocator.free(snap);
}

// ── Entrada y salida de la región ──────────────────────────────────────
/// Un valor entero del programa como i64, o null si no cabe (entero grande).
fn __zy_spmd_in_i64(x: anytype) ?i64 {
    const T = @TypeOf(x);
    if (T == ZyInt) return if (x.isBig()) null else x.small();
    if (T == bool) return @intFromBool(x);
    return switch (@typeInfo(T)) {
        .int, .comptime_int => std.math.cast(i64, x),
        else => null,
    };
}
fn __zy_spmd_in_f64(x: anytype) ?f64 {
    const T = @TypeOf(x);
    return switch (@typeInfo(T)) {
        .float, .comptime_float => @floatCast(x),
        else => null,
    };
}
fn __zy_spmd_in_bool(x: anytype) ?bool {
    return if (@TypeOf(x) == bool) x else null;
}
/// `acc += v` al terminar, en la representación que tenga `acc`.
fn __zy_spmd_commit(p: anytype, v: anytype) void {
    const T = @TypeOf(p.*);
    if (@TypeOf(v) == f64) {
        p.* += v;
    } else if (T == ZyInt) {
        ZyInt.iadd(p, ZyInt.fromI64(v));
    } else {
        p.* += @intCast(v);
    }
}
/// Vueltas de `range(a, b, s)` (s != 0).
fn __zy_spmd_range_len(a: i64, b: i64, s: i64) i64 {
    if (s > 0) return if (b > a) @divFloor(b - a - 1, s) + 1 else 0;
    return if (a > b) @divFloor(a - b - 1, -s) + 1 else 0;
}

// ── Reparto entre núcleos ──────────────────────────────────────────────
var __zy_spmd_ncpu: usize = 0;

/// Núcleos para los bucles paralelos (una vez). ZY_HILOS=n los limita.
fn __zy_spmd_cpus() usize {
    if (__zy_spmd_ncpu == 0) {
        __zy_spmd_ncpu = std.Thread.getCpuCount() catch 1;
        if (!__zy_is_wasm and !__zy_is_windows) {
            if (std.c.getenv("ZY_HILOS")) |s| {
                if (std.fmt.parseInt(usize, std.mem.span(s), 10)) |v| {
                    if (v >= 1) __zy_spmd_ncpu = v;
                } else |_| {}
            }
        }
    }
    return __zy_spmd_ncpu;
}

/// ¿Son distintos todos los objetos de la lista? Si uno se repite, dos
/// vueltas lo cambiarían a la vez. Los objetos de una clase están al menos a
/// su tamaño de distancia, así que `(dirección - mínima) / tamaño` es una
/// casilla distinta para cada uno: un mapa de bits sobre ese rango. Si el
/// rango es mucho mayor que la lista (objetos muy dispersos), no se comprueba
/// y el bucle va en serie.
fn __zy_par_distinct(comptime T: type, items: []const T) bool {
    const size: usize = @max(1, @sizeOf(@typeInfo(T).pointer.child));
    var lo: usize = std.math.maxInt(usize);
    var hi: usize = 0;
    for (items) |it| {
        const a = @intFromPtr(it);
        lo = @min(lo, a);
        hi = @max(hi, a);
    }
    const slots = (hi - lo) / size + 1;
    if (slots > 64 * items.len + 4096 or slots > (1 << 31)) return false;
    const words = std.heap.c_allocator.alloc(u64, (slots + 63) / 64) catch return false;
    defer std.heap.c_allocator.free(words);
    @memset(words, 0);
    for (items) |it| {
        const k = (@intFromPtr(it) - lo) / size;
        const bit = @as(u64, 1) << @intCast(k & 63);
        if (words[k / 64] & bit != 0) return false;
        words[k / 64] |= bit;
    }
    return true;
}

/// `for p in xs: p.metodo(...)` repartido entre núcleos (par_obj.zig). `f`
/// hace la vuelta de un objeto; `C` lleva los argumentos, ya evaluados.
fn __zy_par_each(comptime T: type, items: []T, comptime C: type, c: *const C, comptime f: fn (T, *const C) void) void {
    const n = items.len;
    const first = @min(n, 64);
    const t0 = __zy_now_ns(true);
    for (items[0..first]) |it| f(it, c);
    if (first == n) return;
    const dt = __zy_now_ns(true) - t0;
    const rest = items[first..];
    const ncpu = __zy_spmd_cpus();
    // Lo que queda, estimado por la primera tanda, tiene que pasar de 200 µs.
    const est = @divFloor(dt * @as(i64, @intCast(rest.len)), @as(i64, @intCast(first)));
    if (!__zy_spmd_threads or ncpu < 2 or est < 200_000 or !__zy_par_distinct(T, items)) {
        for (rest) |it| f(it, c);
        return;
    }
    const nt: usize = @min(ncpu, 64);
    // Unos 8 tramos por hilo: reparto por turnos sin que uno lento frene.
    const B: usize = @max(16, rest.len / (nt * 8));
    const Shared = struct {
        items: []T,
        c: *const C,
        b: usize,
        next: std.atomic.Value(usize),
        fn work(sh: *@This()) void {
            while (true) {
                const lo = sh.next.fetchAdd(sh.b, .monotonic);
                if (lo >= sh.items.len) break;
                for (sh.items[lo..@min(lo + sh.b, sh.items.len)]) |it| f(it, sh.c);
            }
        }
    };
    var sh: Shared = .{ .items = rest, .c = c, .b = B, .next = .init(0) };
    var ths: [64]?__ZyAuxThread = undefined;
    for (1..nt) |t| ths[t] = __ZyAuxThread.spawn(Shared.work, .{&sh}) catch null;
    Shared.work(&sh);
    for (1..nt) |t| if (ths[t]) |th| th.join();
}

/// Ejecuta `S.__block` sobre las vueltas [0, n) en tramos. El primer tramo
/// corre aquí y se cronometra: si lo que queda no llega a ~200 µs no
/// compensa despertar otros núcleos. Si hace falta, cada núcleo toma el
/// siguiente tramo libre (el trabajo por vuelta puede ser muy desigual).
///
/// Cada tramo acumula en su propia casilla y las casillas se suman en orden
/// de tramo, igual en serie que en paralelo: una suma de floats da el mismo
/// resultado con 1 núcleo o con 16, en cada ejecución.
///
/// Devuelve los acumuladores, o null si algo habría sido una excepción (el
/// programa ejecuta entonces el bucle original).
fn __zy_spmd_run(comptime S: type, in: *const S.__In, n: i64) ?S.__Out {
    var total: S.__Out = std.mem.zeroes(S.__Out);
    if (n <= 0) return total;
    // Como mucho 64 Ki tramos (sus casillas), agrandándolos si hace falta.
    const MAXB: i64 = 65536;
    var B: i64 = S.__BLOCK;
    if (@divFloor(n + B - 1, B) > MAXB) {
        const want = @divFloor(n + MAXB - 1, MAXB);
        B = S.__BLOCK * @divFloor(want + S.__BLOCK - 1, S.__BLOCK);
    }
    const nblocks = @divFloor(n + B - 1, B);
    var bad = false;
    const t0 = __zy_now_ns(true);
    S.__block(in, 0, @min(B, n), &total, &bad);
    if (bad) return null;
    if (nblocks == 1) return total;
    const dt = __zy_now_ns(true) - t0;
    const ncpu = __zy_spmd_cpus();
    const outs_opt: ?[]S.__Out = if (!__zy_spmd_threads or ncpu < 2 or dt * (nblocks - 1) < 200_000)
        null
    else
        std.heap.c_allocator.alloc(S.__Out, @intCast(nblocks)) catch null;
    const outs = outs_opt orelse {
        // En serie, en este hilo.
        var b: i64 = 1;
        while (b < nblocks) : (b += 1) {
            var o: S.__Out = std.mem.zeroes(S.__Out);
            S.__block(in, b * B, @min(b * B + B, n), &o, &bad);
            if (bad) return null;
            if (!S.__add(&total, o)) return null;
        }
        return total;
    };
    defer std.heap.c_allocator.free(outs);
    @memset(outs, std.mem.zeroes(S.__Out));
    const Shared = struct {
        in: *const S.__In,
        n: i64,
        b: i64,
        nblocks: i64,
        outs: []S.__Out,
        next: std.atomic.Value(i64),
        bad: std.atomic.Value(bool),
    };
    const W = struct {
        fn work(sh: *Shared) void {
            while (!sh.bad.load(.monotonic)) {
                const b = sh.next.fetchAdd(1, .monotonic);
                if (b >= sh.nblocks) break;
                var lb = false;
                S.__block(sh.in, b * sh.b, @min(b * sh.b + sh.b, sh.n), &sh.outs[@intCast(b)], &lb);
                if (lb) sh.bad.store(true, .monotonic);
            }
        }
    };
    var sh: Shared = .{ .in = in, .n = n, .b = B, .nblocks = nblocks, .outs = outs, .next = .init(1), .bad = .init(false) };
    const MAXT = 64;
    const nt: usize = @intCast(@min(@as(i64, @intCast(@min(ncpu, MAXT))), nblocks - 1));
    var ths: [MAXT]?__ZyAuxThread = undefined;
    for (1..nt) |t| ths[t] = __ZyAuxThread.spawn(W.work, .{&sh}) catch null;
    W.work(&sh);
    for (1..nt) |t| if (ths[t]) |th| th.join();
    if (sh.bad.load(.monotonic)) return null;
    // En orden de tramo: el mismo resultado que en serie.
    for (outs[1..]) |o| if (!S.__add(&total, o)) return null;
    return total;
}
