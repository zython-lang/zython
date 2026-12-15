// ---- Arrays de math: núcleos (arr_kernels.zig) ----
//
// Una función de elementos es un tipo `K` con:
//   - `vec`: si se puede evaluar sobre vectores,
//   - `F(L)`: el struct con `f`, la función para `L` carriles (1 = escalar).
// El generador emite una por cada árbol fusionado; el runtime la llama con
// vectores de `__arr_L` carriles en el bucle principal y con escalares en la
// cola y en los recorridos que no son contiguos.

/// La identidad (copiar, convertir, reducir un array tal cual).
const __ArrId = struct {
    pub const vec = true;
    pub fn F(comptime L: usize) type {
        _ = L;
        return struct {
            inline fn f(x: anytype) @TypeOf(x) {
                return x;
            }
        };
    }
};
/// |x| (el `abs()` de Python sobre un array).
const __ArrAbsK = struct {
    pub const vec = true;
    pub fn F(comptime L: usize) type {
        _ = L;
        return struct {
            inline fn f(x: anytype) @TypeOf(x) {
                return __arr_abs(x);
            }
        };
    }
};

// ── Operandos ─────────────────────────────────────────────────────

fn __ArrPrepT(comptime Ls: type) type {
    const fs = @typeInfo(Ls).@"struct".fields;
    var ts: [fs.len]type = undefined;
    for (fs, 0..) |f, i| ts[i] = if (__arr_isNd(f.type)) f.type else if (__arr_isOptNd(f.type)) @typeInfo(f.type).optional.child else if (f.type == ZyAny) ZyNd(f64, __arr_DYN) else __ArrElem(f.type);
    return @Tuple(&ts);
}
/// An array that may be None (`Optional[ndarray]`): the array (None,
/// Python's TypeError).
fn __arr_isOptNd(comptime T: type) bool {
    return @typeInfo(T) == .optional and __arr_isNd(@typeInfo(T).optional.child);
}
/// Los operandos listos: los escalares de Python pasan a su tipo de elemento.
inline fn __arr_prep(leaves: anytype) __ArrPrepT(@TypeOf(leaves)) {
    var r: __ArrPrepT(@TypeOf(leaves)) = undefined;
    inline for (@typeInfo(@TypeOf(leaves)).@"struct".fields, 0..) |f, i| {
        if (comptime __arr_isNd(f.type)) {
            r[i] = @field(leaves, f.name);
        } else if (comptime __arr_isOptNd(f.type)) {
            r[i] = @field(leaves, f.name) orelse @panic("TypeError: unsupported operand type(s) for an array operation: 'NoneType'");
        } else if (comptime f.type == ZyAny) {
            // A value of any type: an array (one held as a dynamic value, a
            // list) or a number, as an array of the rank it has (0: a
            // number).
            r[i] = __zy_arr_from_any(f64, @field(leaves, f.name));
        } else r[i] = __arr_sc(@field(leaves, f.name));
    }
    return r;
}

/// The operands for a result of rank `N`: an array whose rank is known when
/// it runs is seen with `N` axes (its first ones, of length 1, broadcast).
fn __ArrPrepNT(comptime N: usize, comptime Ls: type) type {
    const P = __ArrPrepT(Ls);
    if (N == __arr_DYN) return P;
    const fs = @typeInfo(P).@"struct".fields;
    var ts: [fs.len]type = undefined;
    for (fs, 0..) |f, i| ts[i] = if (__arr_isNd(f.type) and f.type.ndim == __arr_DYN) ZyNd(f.type.Elem, N) else f.type;
    return @Tuple(&ts);
}
inline fn __arr_prepN(comptime N: usize, leaves_in: anytype) __ArrPrepNT(N, @TypeOf(leaves_in)) {
    const leaves = __arr_prep(leaves_in);
    if (comptime N == __arr_DYN) return leaves;
    var r: __ArrPrepNT(N, @TypeOf(leaves_in)) = undefined;
    inline for (@typeInfo(@TypeOf(leaves)).@"struct".fields, 0..) |f, i| {
        if (comptime __arr_isNd(f.type) and f.type.ndim == __arr_DYN) {
            const a = leaves[i];
            if (a.rank > N) __arr_broadcast_error(leaves);
            r[i] = .{ .data = a.data, .shape = a.shape[__arr_DYN - N ..][0..N].*, .strides = a.strides[__arr_DYN - N ..][0..N].* };
        } else r[i] = leaves[i];
    }
    return r;
}

fn __arr_nleaves(comptime Ls: type) usize {
    return @typeInfo(Ls).@"struct".fields.len;
}

fn __ArrLeafElem(comptime T: type) type {
    return if (__arr_isNd(T)) T.Elem else T;
}

/// Los argumentos de `f` para `L` carriles.
fn __ArrArgsT(comptime L: usize, comptime Ls: type) type {
    const fs = @typeInfo(Ls).@"struct".fields;
    var ts: [fs.len]type = undefined;
    for (fs, 0..) |f, i| ts[i] = __ArrV(L, __ArrLeafElem(f.type));
    return @Tuple(&ts);
}

/// Un puntero desplazado `off` elementos (que puede ser negativo: una vista
/// con paso negativo).
inline fn __arr_off(comptime T: type, p: [*]T, off: isize) [*]T {
    const a: isize = @bitCast(@intFromPtr(p));
    return @ptrFromInt(@as(usize, @bitCast(a +% off *% @as(isize, @sizeOf(T)))));
}

/// Los `L` elementos de cada operando desde la posición plana `i` (todos los
/// arrays contiguos y con la forma del resultado).
inline fn __arr_args_flat(comptime L: usize, leaves: anytype, i: usize) __ArrArgsT(L, @TypeOf(leaves)) {
    var r: __ArrArgsT(L, @TypeOf(leaves)) = undefined;
    inline for (@typeInfo(@TypeOf(leaves)).@"struct".fields, 0..) |f, k| {
        const x = @field(leaves, f.name);
        if (comptime __arr_isNd(f.type)) {
            if (L == 1) r[k] = x.data[i] else r[k] = x.data[i..][0..L].*;
        } else {
            if (L == 1) r[k] = x else r[k] = @splat(x);
        }
    }
    return r;
}

/// Los `L` elementos de cada operando en una fila: `ptrs[k]` apunta al
/// primero de la fila, `st[k]` es el paso en la fila (0 = repetido).
inline fn __arr_args_row(comptime L: usize, leaves: anytype, ptrs: anytype, st: anytype, j: usize) __ArrArgsT(L, @TypeOf(leaves)) {
    var r: __ArrArgsT(L, @TypeOf(leaves)) = undefined;
    inline for (@typeInfo(@TypeOf(leaves)).@"struct".fields, 0..) |f, k| {
        const x = @field(leaves, f.name);
        if (comptime __arr_isNd(f.type)) {
            const p = ptrs[k];
            if (L == 1) {
                r[k] = __arr_off(f.type.Elem, p, @as(isize, @intCast(j)) * st[k])[0];
            } else if (st[k] == 0) {
                r[k] = @splat(p[0]);
            } else {
                r[k] = p[j..][0..L].*;
            }
        } else {
            if (L == 1) r[k] = x else r[k] = @splat(x);
        }
    }
    return r;
}

/// Los pasos de cada operando sobre la forma del resultado (0 donde se
/// repite por broadcasting).
fn __arr_bstrides(comptime N: usize, leaves: anytype, shape: [N]usize) [__arr_nleaves(@TypeOf(leaves))][N]isize {
    var st: [__arr_nleaves(@TypeOf(leaves))][N]isize = undefined;
    inline for (@typeInfo(@TypeOf(leaves)).@"struct".fields, 0..) |f, k| {
        st[k] = .{0} ** N;
        if (comptime __arr_isNd(f.type)) {
            const K = f.type.ndim;
            const a = @field(leaves, f.name);
            // (Axes in front past the result's: of length 1, `__arr_bshape`.)
            inline for ((if (K > N) K - N else 0)..K) |j| {
                const o = N + j - K;
                st[k][o] = if (a.shape[j] == 1 and shape[o] != 1) 0 else a.strides[j];
            }
        }
    }
    return st;
}

/// ¿Todos los arrays tienen exactamente la forma del resultado y son
/// contiguos? Entonces el núcleo es un bucle plano.
fn __arr_all_flat(comptime N: usize, leaves: anytype, shape: [N]usize) bool {
    inline for (@typeInfo(@TypeOf(leaves)).@"struct".fields) |f| {
        if (comptime __arr_isNd(f.type)) {
            if (f.type.ndim != N) return false;
            const a = @field(leaves, f.name);
            if (!std.mem.eql(usize, &a.shape, &shape)) return false;
            if (!a.contig()) return false;
        }
    }
    return true;
}

/// El recorrido general (broadcasting, vistas, pasos): fila a fila (la
/// última dimensión). Para cada fila llama a `sink.row(ptrs, st_inner, len)`
/// con el puntero de cada operando al inicio de la fila, su paso dentro de
/// ella y el largo. Los pasos dentro de la fila son los mismos en todas.
inline fn __arr_rows(comptime N: usize, leaves: anytype, shape: [N]usize, sink: anytype) void {
    const Ls = @TypeOf(leaves);
    const NL = comptime __arr_nleaves(Ls);
    const st = __arr_bstrides(N, leaves, shape);
    const inner = shape[N - 1];
    var total: usize = 1;
    for (shape) |d| total *= d;
    if (total == 0) return;
    const rows = total / inner;
    var inner_st: [NL]isize = undefined;
    inline for (0..NL) |k| inner_st[k] = st[k][N - 1];
    var idx: [N]usize = .{0} ** N;
    var r: usize = 0;
    while (r < rows) : (r += 1) {
        var ptrs: __ArrPtrsT(Ls) = undefined;
        inline for (@typeInfo(Ls).@"struct".fields, 0..) |f, k| {
            if (comptime __arr_isNd(f.type)) {
                var off: isize = 0;
                inline for (0..N - 1) |d| off += @as(isize, @intCast(idx[d])) * st[k][d];
                ptrs[k] = __arr_off(f.type.Elem, @field(leaves, f.name).data, off);
            } else ptrs[k] = {};
        }
        sink.row(ptrs, inner_st, inner);
        if (N > 1) {
            var d: usize = N - 1;
            while (d > 0) {
                d -= 1;
                idx[d] += 1;
                if (idx[d] < shape[d]) break;
                idx[d] = 0;
            }
        }
    }
}
fn __ArrPtrsT(comptime Ls: type) type {
    const fs = @typeInfo(Ls).@"struct".fields;
    var ts: [fs.len]type = undefined;
    for (fs, 0..) |f, i| ts[i] = if (__arr_isNd(f.type)) [*]f.type.Elem else void;
    return @Tuple(&ts);
}

/// ¿Se puede vectorizar una fila? Todos los pasos 1 (contiguo) o 0 (un
/// valor repetido).
fn __arr_row_vec_ok(st: anytype) bool {
    for (st) |s| if (s != 0 and s != 1) return false;
    return true;
}

/// Recorre la forma elemento a elemento con `sink.put(args)` (los casos
/// que no son calientes: máscaras, sumas acumuladas).
inline fn __arr_walk(comptime N: usize, leaves: anytype, shape: [N]usize, sink: anytype) void {
    const Ls = @TypeOf(leaves);
    const Row = struct {
        s: @TypeOf(sink),
        lv: Ls,
        inline fn row(self: *@This(), ptrs: anytype, st: anytype, len: usize) void {
            var j: usize = 0;
            while (j < len) : (j += 1) self.s.put(__arr_args_row(1, self.lv, ptrs, st, j));
        }
    };
    var rs = Row{ .s = sink, .lv = leaves };
    __arr_rows(N, leaves, shape, &rs);
}

// ── Hilos ─────────────────────────────────────────────────────────
//
// Un array grande se reparte entre todos los núcleos. Los hilos se crean la
// primera vez que hacen falta y esperan en un futex (sin gastar CPU) entre un
// trabajo y otro. No tocan el montón de Python: solo leen y escriben los
// datos de los arrays, y el hilo que los lanza espera a que acaben, así que ni
// el recolector ni el GIL se enteran.

const __arr_os = @import("builtin").os.tag;
const __arr_par_ok = !@import("builtin").single_threaded and
    (__arr_os == .linux or __arr_os == .windows or __arr_os == .macos);

/// Por debajo de esto no compensa despertar a nadie.
const __arr_par_min: usize = 1 << 16;

/// Esperar a que cambie un entero sin gastar CPU: el futex de Linux, y sus
/// equivalentes en Windows (`WaitOnAddress`) y macOS (`__ulock_wait`).
const __ArrWinSync = struct {
    extern "api-ms-win-core-synch-l1-2-0" fn WaitOnAddress(addr: *const anyopaque, cmp: *const anyopaque, size: usize, ms: u32) callconv(.winapi) c_int;
    extern "api-ms-win-core-synch-l1-2-0" fn WakeByAddressSingle(addr: *const anyopaque) callconv(.winapi) void;
    extern "api-ms-win-core-synch-l1-2-0" fn WakeByAddressAll(addr: *const anyopaque) callconv(.winapi) void;
};
const __arr_ulock_wait = @extern(*const fn (u32, *const anyopaque, u64, u32) callconv(.c) c_int, .{ .name = "__ulock_wait" });
const __arr_ulock_wake = @extern(*const fn (u32, *const anyopaque, u64) callconv(.c) c_int, .{ .name = "__ulock_wake" });

inline fn __arr_futex_wait(p: *const std.atomic.Value(u32), v: u32) void {
    switch (__arr_os) {
        .windows => {
            const cmp = v;
            _ = __ArrWinSync.WaitOnAddress(&p.raw, &cmp, 4, 0xFFFFFFFF);
        },
        // UL_COMPARE_AND_WAIT
        .macos => _ = __arr_ulock_wait(1, &p.raw, v, 0),
        else => _ = std.os.linux.futex_4arg(&p.raw, .{ .cmd = .WAIT, .private = true }, v, null),
    }
}
inline fn __arr_futex_wake(p: *const std.atomic.Value(u32), n: u32) void {
    switch (__arr_os) {
        .windows => if (n == 1) __ArrWinSync.WakeByAddressSingle(&p.raw) else __ArrWinSync.WakeByAddressAll(&p.raw),
        // UL_COMPARE_AND_WAIT, más ULF_WAKE_ALL para todos.
        .macos => _ = __arr_ulock_wake(if (n == 1) 1 else 1 | 0x100, &p.raw, 0),
        else => _ = std.os.linux.futex_3arg(&p.raw, .{ .cmd = .WAKE, .private = true }, n),
    }
}

const __ArrPool = struct {
    var started: bool = false;
    var workers: u32 = 0;
    var gen: std.atomic.Value(u32) = .init(0);
    var left: std.atomic.Value(u32) = .init(0);
    var next: std.atomic.Value(usize) = .init(0);
    var nchunks: usize = 0;
    var job: *const fn (*const anyopaque, usize) void = undefined;
    var ctx: *const anyopaque = undefined;

    fn start() void {
        started = true;
        const n = std.Thread.getCpuCount() catch 1;
        const want = @min(n, 32);
        var i: usize = 1;
        while (i < want) : (i += 1) {
            // La pila por defecto: con un tamaño propio `pthread_create`
            // fallaba aquí (memoria virtual, solo ocupa lo que se toca).
            const t = std.Thread.spawn(.{}, worker, .{}) catch break;
            t.detach();
            workers += 1;
        }
    }
    fn worker() void {
        var seen: u32 = 0;
        while (true) {
            var g = gen.load(.acquire);
            while (g == seen) {
                __arr_futex_wait(&gen, seen);
                g = gen.load(.acquire);
            }
            seen = g;
            chunks();
            if (left.fetchSub(1, .acq_rel) == 1) __arr_futex_wake(&left, 1);
        }
    }
    fn chunks() void {
        while (true) {
            const i = next.fetchAdd(1, .monotonic);
            if (i >= nchunks) return;
            job(ctx, i);
        }
    }
    /// Ejecuta `j(c, i)` para i en [0, n), repartido entre los hilos (el
    /// que llama también trabaja). Vuelve cuando han acabado todos.
    fn run(n: usize, c: *const anyopaque, j: *const fn (*const anyopaque, usize) void) void {
        if (!started) start();
        if (workers == 0 or n < 2) {
            for (0..n) |i| j(c, i);
            return;
        }
        job = j;
        ctx = c;
        nchunks = n;
        next.store(0, .monotonic);
        left.store(workers, .monotonic);
        _ = gen.fetchAdd(1, .release);
        // El kernel lee la cuenta como `int`: maxInt(u32) sería -1, que
        // despierta a uno solo.
        __arr_futex_wake(&gen, std.math.maxInt(i32));
        chunks();
        var spins: usize = 0;
        while (true) {
            const l = left.load(.acquire);
            if (l == 0) break;
            if (spins < 2000) {
                spins += 1;
                std.atomic.spinLoopHint();
            } else __arr_futex_wait(&left, l);
        }
    }
    fn threads() usize {
        if (!started) start();
        return workers + 1;
    }
};

/// En cuántos trozos partir `n` elementos (múltiplo de `__arr_L` cada uno).
fn __arr_par_split(n: usize) usize {
    const t = __ArrPool.threads();
    // Varios trozos por hilo para repartir bien si uno va más lento.
    var chunk = std.math.divCeil(usize, n, t * 4) catch n;
    chunk = @max(chunk, __arr_par_min / 4);
    chunk = std.mem.alignForward(usize, chunk, __arr_L);
    return chunk;
}

// ── Elemento a elemento ───────────────────────────────────────────

/// Un array nuevo con `K` aplicada elemento a elemento a los operandos.
fn __zy_arr_map(comptime R: type, comptime N: usize, leaves_in: anytype, comptime K: type) ZyNd(R, N) {
    const leaves = __arr_prepN(N, leaves_in);
    const shape = __arr_bshape(N, leaves);
    var out = ZyNd(R, N).alloc(shape);
    // Rango dinámico: el mayor de los operandos (arr_runtime.zig).
    if (comptime N == __arr_DYN) out.rank = __arr_max_rank(leaves);
    __arr_run(R, N, out, leaves, K);
    return out;
}

/// `__zy_arr_map` where a handler takes the ValueError of operands that do
/// not broadcast together (the library's exception, not the end).
fn __zy_arr_map_try(comptime R: type, comptime N: usize, leaves_in: anytype, comptime K: type) __zy_RErr!ZyNd(R, N) {
    const leaves = __arr_prepN(N, leaves_in);
    if (__arr_bshape_ok(N, leaves) == null) return __zy_raise(__ZY_VALUE_ERROR, __arr_broadcast_msg(leaves));
    return __zy_arr_map(R, N, leaves_in, K);
}
/// `__zy_arr_into` where a handler takes the ValueError of a value that
/// does not fit the place it goes.
fn __zy_arr_into_try(dst: anytype, leaves_in: anytype, comptime K: type) __zy_RErr!void {
    const D = @TypeOf(dst);
    const leaves = __arr_prepN(D.ndim, leaves_in);
    const shape = __arr_bshape_ok(D.ndim, leaves) orelse return __zy_raise(__ZY_VALUE_ERROR, __arr_broadcast_msg(leaves));
    inline for (0..D.ndim) |d| {
        if (shape[d] != dst.shape[d] and shape[d] != 1) return __zy_raise(__ZY_VALUE_ERROR, __arr_broadcast_msg(.{ dst, leaves[0] }));
    }
    return __zy_arr_into(dst, leaves_in, K);
}

/// Escribe `K(operandos)` en `dst` (que puede ser una vista): `a[1:3] = b*2`,
/// `a += 1`.
fn __zy_arr_into(dst: anytype, leaves_in: anytype, comptime K: type) void {
    const D = @TypeOf(dst);
    const leaves = __arr_prepN(D.ndim, leaves_in);
    // La forma de los operandos tiene que caber en la del destino.
    const shape = __arr_bshape(D.ndim, leaves);
    inline for (0..D.ndim) |d| {
        if (shape[d] != dst.shape[d] and shape[d] != 1) __arr_broadcast_error(.{ dst, leaves[0] });
    }
    __arr_run(D.Elem, D.ndim, dst, leaves, K);
}

/// El bucle plano de un núcleo sobre [lo, hi).
inline fn __arr_run_flat(comptime R: type, o: [*]R, leaves: anytype, comptime K: type, lo: usize, hi: usize) void {
    const L = __arr_L;
    var i: usize = lo;
    if (K.vec) {
        while (i + L <= hi) : (i += L) {
            o[i..][0..L].* = __arr_cv(R, @call(.always_inline, K.F(L).f, __arr_args_flat(L, leaves, i)));
        }
    }
    while (i < hi) : (i += 1) o[i] = __arr_cv(R, @call(.always_inline, K.F(1).f, __arr_args_flat(1, leaves, i)));
}

fn __arr_run(comptime R: type, comptime N: usize, dst: ZyNd(R, N), leaves: anytype, comptime K: type) void {
    const n = dst.size();
    if (n == 0) return;
    const L = __arr_L;
    if (dst.contig() and __arr_all_flat(N, leaves, dst.shape)) {
        // Un núcleo float32 que el compilador supo llevar a la GPU (trae su
        // SPIR-V): ahí, si el array es grande y hay GPU (rt_gpu.zig).
        if (comptime (R == f32 or R == f64 or R == i32) and @hasDecl(K, "gpu")) {
            if (__zy_gpu_arr_run(R, K, dst.data, leaves, n)) return;
        }
        if (__arr_par_ok and n >= __arr_par_min) {
            const Ctx = struct {
                o: [*]R,
                lv: @TypeOf(leaves),
                n: usize,
                chunk: usize,
                fn job(p: *const anyopaque, ci: usize) void {
                    const c: *const @This() = @ptrCast(@alignCast(p));
                    const lo = ci * c.chunk;
                    __arr_run_flat(R, c.o, c.lv, K, lo, @min(lo + c.chunk, c.n));
                }
            };
            const chunk = __arr_par_split(n);
            const c = Ctx{ .o = dst.data, .lv = leaves, .n = n, .chunk = chunk };
            __ArrPool.run(std.math.divCeil(usize, n, chunk) catch 1, &c, Ctx.job);
            return;
        }
        __arr_run_flat(R, dst.data, leaves, K, 0, n);
        return;
    }
    // El caso general: fila a fila; el destino es un operando más (el
    // primero), del que solo se usa el puntero.
    const all = .{dst} ++ leaves;
    const Ls = @TypeOf(leaves);
    const Sink = struct {
        lv: Ls,
        inline fn row(s: *@This(), ptrs: anytype, st: anytype, len: usize) void {
            const NL = comptime __arr_nleaves(Ls);
            var lp: __ArrPtrsT(Ls) = undefined;
            var ls: [NL]isize = undefined;
            inline for (0..NL) |k| {
                lp[k] = ptrs[k + 1];
                ls[k] = st[k + 1];
            }
            const o = ptrs[0];
            const os = st[0];
            var j: usize = 0;
            if (K.vec and os == 1 and __arr_row_vec_ok(ls)) {
                while (j + L <= len) : (j += L) {
                    o[j..][0..L].* = __arr_cv(R, @call(.always_inline, K.F(L).f, __arr_args_row(L, s.lv, lp, ls, j)));
                }
            }
            while (j < len) : (j += 1) {
                __arr_off(R, o, @as(isize, @intCast(j)) * os)[0] = __arr_cv(R, @call(.always_inline, K.F(1).f, __arr_args_row(1, s.lv, lp, ls, j)));
            }
        }
    };
    var sink = Sink{ .lv = leaves };
    __arr_rows(N, all, dst.shape, &sink);
}

// ── Reducciones ────────────────────────────────────────────────────

const ArrRed = enum { sum, prod, min, max, any, all, mean, count, argmin, argmax, bor, band, bxor };

/// El tipo del resultado de una reducción.
fn __ArrAcc(comptime op: ArrRed, comptime E: type) type {
    return switch (op) {
        .sum, .prod => if (__arr_isF(E)) E else i64,
        .min, .max, .bor, .band, .bxor => E,
        .any, .all => bool,
        .mean => if (E == f32) f32 else f64,
        .count, .argmin, .argmax => i64,
    };
}
/// El acumulador de la reducción de todo el array: las sumas de floats se
/// llevan en f64 (float32 no pierde precisión en arrays grandes).
fn __ArrAccIn(comptime op: ArrRed, comptime E: type) type {
    return switch (op) {
        .count => i64,
        .sum, .prod, .mean => if (__arr_isF(E) or op == .mean) f64 else i64,
        else => __ArrAcc(op, E),
    };
}

fn __arr_red_name(comptime op: ArrRed) []const u8 {
    return switch (op) {
        .min => "minimum",
        .max => "maximum",
        .argmin => "argmin",
        .argmax => "argmax",
        .bor => "bitwise_or",
        .band => "bitwise_and",
        .bxor => "bitwise_xor",
        else => @tagName(op),
    };
}

/// El neutro de cada reducción (el de min/max es el extremo opuesto: el
/// array vacío ya se descartó antes).
fn __arr_red_init(comptime op: ArrRed, comptime A: type) A {
    return switch (op) {
        .sum, .mean, .count => 0,
        .prod => 1,
        .any => false,
        .all => true,
        .max => if (comptime __arr_isF(A)) -std.math.inf(A) else if (A == bool) false else std.math.minInt(A),
        .min => if (comptime __arr_isF(A)) std.math.inf(A) else if (A == bool) true else std.math.maxInt(A),
        // (The bits of integers: none set, all set.)
        .bor, .bxor => if (A == bool) false else 0,
        .band => if (A == bool) true else ~@as(A, 0),
        else => unreachable,
    };
}

/// Un valor de la función de elementos, llevado al acumulador.
inline fn __arr_red_cv(comptime op: ArrRed, comptime A: type, e: anytype) __ArrSame(@TypeOf(e), A) {
    if (op == .count) return __arr_cv(i64, __arr_cv(bool, e));
    return __arr_cv(A, e);
}

/// Combina dos acumuladores (o dos vectores de acumuladores).
inline fn __arr_red_comb(comptime op: ArrRed, a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    const T = __ArrChildOf(@TypeOf(a));
    return switch (op) {
        .sum, .mean, .count => if (comptime __arr_isF(T)) a + b else a +% b,
        .prod => if (comptime __arr_isF(T)) a * b else a *% b,
        .max => __arr_max(a, b),
        .min => __arr_min(a, b),
        .any => __arr_or(a, b),
        .all => __arr_and(a, b),
        .bor => if (comptime T == bool) __arr_or(a, b) else a | b,
        .band => if (comptime T == bool) __arr_and(a, b) else a & b,
        .bxor => __arr_bxor(a, b),
        else => unreachable,
    };
}
/// `a ^ b` of integers (of booleans, `!=`), lane by lane too.
inline fn __arr_bxor(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    if (comptime __ArrChildOf(@TypeOf(a)) == bool) return a != b;
    return a ^ b;
}

/// Reduce `K(operandos)` sin crear el array: `(x < 1).sum()`.
fn __zy_arr_reduce(comptime op: ArrRed, comptime E: type, comptime N: usize, leaves_in: anytype, comptime K: type) __ArrPy(__ArrAcc(op, E)) {
    const leaves = __arr_prepN(N, leaves_in);
    const shape = __arr_bshape(N, leaves);
    return __arr_py(__arr_reduce_shape(op, E, N, leaves, shape, K));
}

fn __arr_reduce_shape(comptime op: ArrRed, comptime E: type, comptime N: usize, leaves: anytype, shape: [N]usize, comptime K: type) __ArrAcc(op, E) {
    var n: usize = 1;
    for (shape) |d| n *= d;
    if (n == 0) {
        switch (op) {
            .min, .max, .argmin, .argmax => @panic("ValueError: zero-size array to reduction operation " ++ comptime __arr_red_name(op) ++ " which has no identity"),
            .mean => return std.math.nan(__ArrAcc(op, E)),
            else => {},
        }
    }
    if (op == .argmin or op == .argmax) return __arr_argred(op, E, N, leaves, shape, K);
    const A = __ArrAccIn(op, E);
    const L = __arr_L;
    var total: A = __arr_red_init(op, A);
    if (__arr_all_flat(N, leaves, shape)) {
        // Un árbol float que el compilador supo llevar a la GPU como
        // reducción (`gpu_red`): parciales por grupo allí, combinados aquí.
        if (comptime (op == .sum or op == .mean or op == .min or op == .max) and (E == f32 or E == f64) and @hasDecl(K, "gpu_red")) {
            if (__zy_gpu_arr_red(E, op, K, leaves, n)) |t| {
                if (op == .mean) return __arr_cv(__ArrAcc(op, E), t / @as(f64, @floatFromInt(n)));
                return __arr_cv(__ArrAcc(op, E), t);
            }
        }
        if (__arr_par_ok and n >= __arr_par_min) {
            // Un parcial por trozo, combinados en orden: el resultado no
            // depende de qué hilo acabó antes.
            const MAXC = 512;
            const Ctx = struct {
                lv: @TypeOf(leaves),
                n: usize,
                chunk: usize,
                parts: [MAXC]A = undefined,
                fn job(p: *const anyopaque, ci: usize) void {
                    const c: *@This() = @ptrCast(@alignCast(@constCast(p)));
                    const lo = ci * c.chunk;
                    c.parts[ci] = __arr_reduce_flat(op, A, c.lv, K, lo, @min(lo + c.chunk, c.n));
                }
            };
            var chunk = __arr_par_split(n);
            if (std.math.divCeil(usize, n, chunk) catch 1 > MAXC) chunk = std.mem.alignForward(usize, std.math.divCeil(usize, n, MAXC) catch n, L);
            const nch = std.math.divCeil(usize, n, chunk) catch 1;
            var c = Ctx{ .lv = leaves, .n = n, .chunk = chunk };
            __ArrPool.run(nch, &c, Ctx.job);
            for (c.parts[0..nch]) |p| total = __arr_red_comb(op, total, p);
        } else {
            total = __arr_reduce_flat(op, A, leaves, K, 0, n);
        }
    } else {
        const Ls = @TypeOf(leaves);
        const Sink = struct {
            lv: Ls,
            t: A,
            inline fn row(s: *@This(), ptrs: anytype, st: anytype, len: usize) void {
                var j: usize = 0;
                if (K.vec and __arr_row_vec_ok(st) and len >= L) {
                    var acc: @Vector(L, A) = @splat(__arr_red_init(op, A));
                    while (j + L <= len) : (j += L) {
                        const e = @call(.always_inline, K.F(L).f, __arr_args_row(L, s.lv, ptrs, st, j));
                        acc = __arr_red_comb(op, acc, __arr_red_cv(op, A, e));
                    }
                    inline for (0..L) |k| s.t = __arr_red_comb(op, s.t, acc[k]);
                }
                while (j < len) : (j += 1) {
                    const e = @call(.always_inline, K.F(1).f, __arr_args_row(1, s.lv, ptrs, st, j));
                    s.t = __arr_red_comb(op, s.t, __arr_red_cv(op, A, e));
                }
            }
        };
        var sink = Sink{ .lv = leaves, .t = total };
        __arr_rows(N, leaves, shape, &sink);
        total = sink.t;
    }
    if (op == .mean) return __arr_cv(__ArrAcc(op, E), total / @as(f64, @floatFromInt(n)));
    return __arr_cv(__ArrAcc(op, E), total);
}

/// La reducción plana de [lo, hi) (sin la división final de la media).
inline fn __arr_reduce_flat(comptime op: ArrRed, comptime A: type, leaves: anytype, comptime K: type, lo: usize, hi: usize) A {
    const L = __arr_L;
    var total: A = __arr_red_init(op, A);
    var i: usize = lo;
    if (K.vec and hi - lo >= L) {
        var acc: @Vector(L, A) = @splat(__arr_red_init(op, A));
        while (i + L <= hi) : (i += L) {
            const e = @call(.always_inline, K.F(L).f, __arr_args_flat(L, leaves, i));
            acc = __arr_red_comb(op, acc, __arr_red_cv(op, A, e));
        }
        inline for (0..L) |k| total = __arr_red_comb(op, total, acc[k]);
    }
    while (i < hi) : (i += 1) {
        const e = @call(.always_inline, K.F(1).f, __arr_args_flat(1, leaves, i));
        total = __arr_red_comb(op, total, __arr_red_cv(op, A, e));
    }
    return total;
}

/// argmin/argmax: la posición plana del primer extremo (un NaN gana).
fn __arr_argred(comptime op: ArrRed, comptime E: type, comptime N: usize, leaves: anytype, shape: [N]usize, comptime K: type) i64 {
    const Sink = struct {
        best: E = undefined,
        at: i64 = 0,
        i: i64 = 0,
        inline fn put(s: *@This(), args: anytype) void {
            const e: E = @call(.always_inline, K.F(1).f, args);
            if (s.i == 0) {
                s.best = e;
            } else if (__arr_isF(E) and s.best != s.best) {
                // Un NaN ya encontrado gana.
            } else {
                const better = if (E == bool)
                    (if (op == .argmax) (e and !s.best) else (!e and s.best))
                else if (__arr_isF(E) and e != e)
                    true
                else if (op == .argmax) e > s.best else e < s.best;
                if (better) {
                    s.best = e;
                    s.at = s.i;
                }
            }
            s.i += 1;
        }
    };
    var sink = Sink{};
    __arr_walk(N, leaves, shape, &sink);
    return sink.at;
}

/// La reducción de un array ya hecho (`a.sum()` sobre una variable).
fn __zy_arr_red(comptime op: ArrRed, a: anytype) __ArrPy(__ArrAcc(op, @TypeOf(a).Elem)) {
    const A = @TypeOf(a);
    return __zy_arr_reduce(op, A.Elem, A.ndim, .{a}, __ArrId);
}

/// (x - m)² de cada elemento.
const __ArrSqDev = struct {
    pub const vec = true;
    pub fn F(comptime L: usize) type {
        return struct {
            inline fn f(x: anytype, m: __ArrV(L, f64)) __ArrV(L, f64) {
                const d = __arr_cv(f64, x) - m;
                return d * d;
            }
        };
    }
};

/// `std` y `var` (con `ddof`): dos pasadas (más exacto que una).
fn __zy_arr_var(a: anytype, ddof: anytype) __ArrAcc(.mean, @TypeOf(a).Elem) {
    const A = @TypeOf(a);
    const n = a.size();
    const m: f64 = __arr_reduce_shape(.mean, A.Elem, A.ndim, .{a}, a.shape, __ArrId);
    const s = __arr_reduce_shape(.sum, f64, A.ndim, .{ a, m }, a.shape, __ArrSqDev);
    const den = @as(f64, @floatFromInt(n)) - @as(f64, @floatFromInt(__arr_i(ddof)));
    return __arr_cv(__ArrAcc(.mean, A.Elem), s / den);
}
fn __zy_arr_std(a: anytype, ddof: anytype) __ArrAcc(.mean, @TypeOf(a).Elem) {
    return @sqrt(__zy_arr_var(a, ddof));
}

/// Una reducción a lo largo de un eje: quita esa dimensión.
///
/// El array se ve como [fuera, eje, dentro]: para cada bloque de `fuera`,
/// cada fila del eje se combina con el acumulador del bloque, que tiene el
/// largo de `dentro`. Así se lee la memoria en orden y el bucle interior se
/// vectoriza, sea cual sea el eje.
fn __zy_arr_red_axis(comptime op: ArrRed, a_in: anytype, axis_in: anytype) ZyNd(__ArrAcc(op, @TypeOf(a_in).Elem), __arr_less(@TypeOf(a_in).ndim)) {
    const A = @TypeOf(a_in);
    // Rango dinámico: sobre la vista de su rango real.
    if (comptime A.ndim == __arr_DYN) {
        const R = __ArrAcc(op, A.Elem);
        if (a_in.rank == 1) return __arr_as_dyn(R, __zy_arr_red(op, __arr_dyn_view(1, a_in)));
        inline for (2..__arr_DYN + 1) |r| {
            if (a_in.rank == r) return __arr_as_dyn(R, __zy_arr_red_axis(op, __arr_dyn_view(r, a_in), axis_in));
        }
        @panic("AxisError: axis is out of bounds for array of dimension 0");
    }
    const N = A.ndim;
    const E = A.Elem;
    const R = __ArrAcc(op, E);
    const axis = __arr_axis(N, axis_in);
    var oshape: [N - 1]usize = undefined;
    {
        var j: usize = 0;
        for (0..N) |d| if (d != axis) {
            oshape[j] = a_in.shape[d];
            j += 1;
        };
    }
    const out = ZyNd(R, N - 1).alloc(oshape);
    const m = a_in.shape[axis];
    if (m == 0) {
        switch (op) {
            .min, .max, .argmin, .argmax => @panic("ValueError: zero-size array to reduction operation " ++ comptime __arr_red_name(op) ++ " which has no identity"),
            else => {},
        }
    }
    const a = a_in.contiguous();
    var outer: usize = 1;
    for (0..axis) |d| outer *= a.shape[d];
    var inner: usize = 1;
    for (axis + 1..N) |d| inner *= a.shape[d];
    const o = out.data;
    if (op == .argmin or op == .argmax) {
        for (0..outer) |b| {
            for (0..inner) |j| {
                const v = ZyNd(E, 1){ .data = a.data + b * m * inner + j, .shape = .{m}, .strides = .{@intCast(inner)} };
                o[b * inner + j] = __arr_argred(op, E, 1, .{v}, v.shape, __ArrId);
            }
        }
        return out;
    }
    const Acc = if (op == .count) i64 else R;
    const L = __arr_L;
    for (0..outer) |b| {
        const blk = o + b * inner;
        const src = a.data + b * m * inner;
        if (inner == 1) {
            // El eje es el último: cada resultado es una reducción plana.
            const v = ZyNd(E, 1){ .data = src, .shape = .{m}, .strides = .{1} };
            blk[0] = __arr_reduce_shape(op, E, 1, .{v}, v.shape, __ArrId);
            continue;
        }
        for (0..inner) |j| blk[j] = __arr_red_init(op, Acc);
        for (0..m) |i| {
            const row = src + i * inner;
            var j: usize = 0;
            while (j + L <= inner) : (j += L) {
                const e: @Vector(L, E) = row[j..][0..L].*;
                const cur: @Vector(L, Acc) = blk[j..][0..L].*;
                blk[j..][0..L].* = __arr_red_comb(op, cur, __arr_red_cv(op, Acc, e));
            }
            while (j < inner) : (j += 1) blk[j] = __arr_red_comb(op, blk[j], __arr_red_cv(op, Acc, row[j]));
        }
        if (op == .mean) {
            const den: Acc = @floatFromInt(m);
            for (0..inner) |j| blk[j] /= den;
        }
    }
    return out;
}

fn __arr_axis(comptime N: usize, axis_in: anytype) usize {
    return __arr_axis_n(N, axis_in);
}
/// El eje normalizado para un rango que se sabe al ejecutar.
fn __arr_axis_n(n: usize, axis_in: anytype) usize {
    const N = n;
    var ax = __arr_i(axis_in);
    if (ax < 0) ax += @intCast(N);
    if (ax < 0 or ax >= N) {
        var w = __ZyBuf{};
        w.print("AxisError: axis {d} is out of bounds for array of dimension {d}", .{ __arr_i(axis_in), N });
        @panic(__zy_str_dupe(w.bytes()));
    }
    return @intCast(ax);
}

/// `cumsum`/`cumprod` (sobre el array aplanado).
fn __zy_arr_cum(comptime prod: bool, a_in: anytype) ZyNd(__ArrAcc(.sum, @TypeOf(a_in).Elem), 1) {
    const A = @TypeOf(a_in);
    const R = __ArrAcc(.sum, A.Elem);
    const a = a_in.contiguous();
    const n = a.size();
    const out = ZyNd(R, 1).alloc(.{n});
    var t: R = if (prod) 1 else 0;
    for (0..n) |i| {
        const e = __arr_cv(R, a.data[i]);
        if (comptime __arr_isF(R)) {
            if (prod) t *= e else t += e;
        } else {
            if (prod) t *%= e else t +%= e;
        }
        out.data[i] = t;
    }
    return out;
}

/// `cumsum(a, axis=k)` / `cumprod`: along one axis, the shape kept.
fn __zy_arr_cum_axis(comptime prod: bool, a_in: anytype, axis_in: anytype) ZyNd(__ArrAcc(.sum, @TypeOf(a_in).Elem), @TypeOf(a_in).ndim) {
    const A = @TypeOf(a_in);
    const N = A.ndim;
    const R = __ArrAcc(.sum, A.Elem);
    if (comptime N == __arr_DYN) {
        inline for (1..__arr_DYN) |r| {
            if (a_in.rank == r) return __arr_to_dyn(__zy_arr_cum_axis(prod, __arr_dyn_view(r, a_in), axis_in));
        }
        return __arr_to_dyn(__zy_arr_cum(prod, a_in));
    }
    const a = a_in.contiguous();
    var ax = __arr_i(axis_in);
    if (ax < 0) ax += @intCast(N);
    if (ax < 0 or ax >= @as(i64, @intCast(N))) @panic("AxisError: axis is out of bounds for array");
    const axu: usize = @intCast(ax);
    const out = ZyNd(R, N).alloc(a.shape);
    var outer: usize = 1;
    var inner: usize = 1;
    for (0..N) |d| {
        if (d < axu) outer *= a.shape[d] else if (d > axu) inner *= a.shape[d];
    }
    const len = a.shape[axu];
    for (0..outer) |o| {
        for (0..inner) |i| {
            var t: R = if (prod) 1 else 0;
            for (0..len) |k| {
                const idx = (o * len + k) * inner + i;
                const e = __arr_cv(R, a.data[idx]);
                if (comptime __arr_isF(R)) {
                    if (prod) t *= e else t += e;
                } else {
                    if (prod) t *%= e else t +%= e;
                }
                out.data[idx] = t;
            }
        }
    }
    return out;
}

// ── Producto de matrices ──────────────────────────────────────────
//
// GEMM por bloques al estilo de BLIS: B se empaqueta en paneles de NR
// columnas, A en paneles de MR filas, y un micro-núcleo de MR×NR acumula en
// registros (12 vectores de 4 doubles) con FMA. Los bloques de filas de A se
// reparten entre los hilos; el panel de B es compartido.

const __arr_MR = 6;
const __arr_NR = 8;
const __arr_KC = 256;
const __arr_MC = 72;
const __arr_NC = 4096;

/// C[m×n] = A[m×k] · B[k×n] (A y B con pasos cualesquiera; C contigua, no
/// hace falta que venga a cero).
fn __arr_gemm(m: usize, n: usize, k: usize, a: [*]const f64, as0: isize, as1: isize, b: [*]const f64, bs0: isize, bs1: isize, c: [*]f64, ldc: usize) void {
    if (m == 0 or n == 0 or k == 0) return;
    const par = __arr_par_ok and m * n * k >= 1 << 18;
    const NR = __arr_NR;
    const KC = __arr_KC;
    const MC = __arr_MC;
    const ncap = @min(n, __arr_NC);
    const npan = std.math.divCeil(usize, ncap, NR) catch 1;
    const bp = __zy_gc_atomic.alloc(f64, npan * NR * KC) catch @panic("MemoryError");
    defer __zy_gc_atomic.free(bp);
    var jc: usize = 0;
    while (jc < n) : (jc += __arr_NC) {
        const nc = @min(__arr_NC, n - jc);
        var pc: usize = 0;
        while (pc < k) : (pc += KC) {
            const kc = @min(KC, k - pc);
            // El panel de B, empaquetado entre todos (un trozo de NR columnas
            // por tarea).
            const Pack = struct {
                kc: usize,
                nc: usize,
                b: [*]const f64,
                bs0: isize,
                bs1: isize,
                pc: usize,
                jc: usize,
                out: [*]f64,
                fn run(p: *const anyopaque, g: usize) void {
                    const j: *const @This() = @ptrCast(@alignCast(p));
                    const G = 8 * NR;
                    const lo = g * G;
                    const w = @min(G, j.nc - lo);
                    __arr_pack_b(j.kc, w, j.b, j.bs0, j.bs1, j.pc, j.jc + lo, j.out + lo * j.kc);
                }
            };
            const pack = Pack{ .kc = kc, .nc = nc, .b = b, .bs0 = bs0, .bs1 = bs1, .pc = pc, .jc = jc, .out = bp.ptr };
            const ngrp = std.math.divCeil(usize, nc, 8 * NR) catch 1;
            if (par and ngrp > 1) __ArrPool.run(ngrp, &pack, Pack.run) else for (0..ngrp) |g| Pack.run(&pack, g);
            const Job = struct {
                m: usize,
                nc: usize,
                kc: usize,
                a: [*]const f64,
                as0: isize,
                as1: isize,
                pc: usize,
                jc: usize,
                bp: [*]const f64,
                c: [*]f64,
                ldc: usize,
                fn run(p: *const anyopaque, blk: usize) void {
                    const j: *const @This() = @ptrCast(@alignCast(p));
                    const ic = blk * MC;
                    const mc = @min(MC, j.m - ic);
                    var ap: [MC * KC]f64 align(64) = undefined;
                    __arr_pack_a(j.kc, mc, j.a, j.as0, j.as1, ic, j.pc, &ap);
                    // La primera pasada sobre K escribe C; las demás suman.
                    if (j.pc == 0) {
                        __arr_gemm_block(true, mc, j.nc, j.kc, &ap, j.bp, j.c + ic * j.ldc + j.jc, j.ldc);
                    } else {
                        __arr_gemm_block(false, mc, j.nc, j.kc, &ap, j.bp, j.c + ic * j.ldc + j.jc, j.ldc);
                    }
                }
            };
            const job = Job{ .m = m, .nc = nc, .kc = kc, .a = a, .as0 = as0, .as1 = as1, .pc = pc, .jc = jc, .bp = bp.ptr, .c = c, .ldc = ldc };
            const nblk = std.math.divCeil(usize, m, MC) catch 1;
            if (par and nblk > 1) {
                __ArrPool.run(nblk, &job, Job.run);
            } else {
                for (0..nblk) |blk| Job.run(&job, blk);
            }
        }
    }
}

/// B[pc.., jc..] (kc×nc) en paneles de NR columnas: para cada p, NR valores
/// seguidos (con ceros al final del último panel).
fn __arr_pack_b(kc: usize, nc: usize, b: [*]const f64, bs0: isize, bs1: isize, pc: usize, jc: usize, out: [*]f64) void {
    const NR = __arr_NR;
    var jr: usize = 0;
    var o: usize = 0;
    while (jr < nc) : (jr += NR) {
        const nr = @min(NR, nc - jr);
        for (0..kc) |p| {
            const row = __arr_off(f64, @constCast(b), @as(isize, @intCast(pc + p)) * bs0);
            if (nr == NR and bs1 == 1) {
                const src = row + jc + jr;
                inline for (0..NR) |q| out[o + q] = src[q];
            } else {
                for (0..NR) |q| out[o + q] = if (q < nr) __arr_off(f64, row, @as(isize, @intCast(jc + jr + q)) * bs1)[0] else 0;
            }
            o += NR;
        }
    }
}

/// A[ic.., pc..] (mc×kc) en paneles de MR filas: para cada p, MR valores
/// seguidos (con ceros al final del último panel).
fn __arr_pack_a(kc: usize, mc: usize, a: [*]const f64, as0: isize, as1: isize, ic: usize, pc: usize, out: [*]f64) void {
    const MR = __arr_MR;
    var ir: usize = 0;
    var o: usize = 0;
    while (ir < mc) : (ir += MR) {
        const mr = @min(MR, mc - ir);
        for (0..kc) |p| {
            for (0..MR) |r| {
                out[o + r] = if (r < mr) __arr_off(f64, @constCast(a), @as(isize, @intCast(ic + ir + r)) * as0 + @as(isize, @intCast(pc + p)) * as1)[0] else 0;
            }
            o += MR;
        }
    }
}

fn __arr_gemm_block(comptime first: bool, mc: usize, nc: usize, kc: usize, ap: [*]const f64, bp: [*]const f64, c: [*]f64, ldc: usize) void {
    const MR = __arr_MR;
    const NR = __arr_NR;
    var jr: usize = 0;
    while (jr < nc) : (jr += NR) {
        const nr = @min(NR, nc - jr);
        var ir: usize = 0;
        while (ir < mc) : (ir += MR) {
            const mr = @min(MR, mc - ir);
            __arr_micro(first, kc, ap + ir * kc, bp + jr * kc, c + ir * ldc + jr, ldc, mr, nr);
        }
    }
}

/// El micro-núcleo: C[mr×nr] (+)= Ap·Bp, con MR×NR acumuladores en
/// registros. `first`: escribe en vez de sumar.
inline fn __arr_micro(comptime first: bool, kc: usize, ap: [*]const f64, bp: [*]const f64, c: [*]f64, ldc: usize, mr: usize, nr: usize) void {
    const MR = __arr_MR;
    const V = @Vector(4, f64);
    var acc: [MR][2]V = undefined;
    inline for (0..MR) |r| {
        acc[r][0] = @splat(0);
        acc[r][1] = @splat(0);
    }
    var p: usize = 0;
    while (p < kc) : (p += 1) {
        const b0: V = bp[p * 8 ..][0..4].*;
        const b1: V = bp[p * 8 + 4 ..][0..4].*;
        inline for (0..MR) |r| {
            const av: V = @splat(ap[p * MR + r]);
            acc[r][0] = __arr_fma(av, b0, acc[r][0]);
            acc[r][1] = __arr_fma(av, b1, acc[r][1]);
        }
    }
    if (mr == MR and nr == 8) {
        inline for (0..MR) |r| {
            const row = c + r * ldc;
            if (first) {
                row[0..4].* = acc[r][0];
                row[4..8].* = acc[r][1];
            } else {
                row[0..4].* = @as(V, row[0..4].*) + acc[r][0];
                row[4..8].* = @as(V, row[4..8].*) + acc[r][1];
            }
        }
    } else {
        inline for (0..MR) |r| {
            if (r < mr) {
                const row = c + r * ldc;
                const t0: [4]f64 = acc[r][0];
                const t1: [4]f64 = acc[r][1];
                for (0..nr) |q| {
                    const v = if (q < 4) t0[q] else t1[q - 4];
                    if (first) row[q] = v else row[q] += v;
                }
            }
        }
    }
}

/// El mismo árbol por CUDA, HIP o Metal (el primero que haya): punteros de
/// la CPU (se copian) y escalares.
fn __zy_gpu_cuda_run(comptime T: type, kname: [*:0]const u8, dst: [*]T, out_len: usize, leaves: anytype, n: usize) bool {
    const use_cuda = __ZyCuda.ready() and (T != f64 or __ZyCuda.f64_fast);
    const use_hip = !use_cuda and __ZyHip.ready() and (T != f64 or __ZyHip.f64_fast);
    // Metal: sin `double` en las GPU de Apple.
    const use_metal = !use_cuda and !use_hip and T != f64 and __ZyMetal.ready();
    if (!use_cuda and !use_hip and !use_metal) return false;
    const fs = @typeInfo(@TypeOf(leaves)).@"struct".fields;
    comptime var na: usize = 0;
    comptime var ns: usize = 0;
    inline for (fs) |f| {
        if (comptime __arr_isNd(f.type)) na += 1 else ns += 1;
    }
    var ins: [na][*]const u8 = undefined;
    var scal: [ns]T = undefined;
    comptime var ia: usize = 0;
    comptime var is: usize = 0;
    inline for (fs) |f| {
        const v = @field(leaves, f.name);
        if (comptime __arr_isNd(f.type)) {
            if (comptime f.type.Elem != T) return false;
            ins[ia] = @ptrCast(v.data);
            ia += 1;
        } else {
            scal[is] = __arr_cv(T, v);
            is += 1;
        }
    }
    const t0 = if (__ZyGpu.verbose) __zy_now_ns(true) else 0;
    const done = if (use_cuda)
        __ZyCuda.run(kname, @sizeOf(T), @ptrCast(dst), out_len, &ins, std.mem.sliceAsBytes(&scal), n)
    else if (use_hip)
        __ZyHip.run(kname, @sizeOf(T), @ptrCast(dst), out_len, &ins, std.mem.sliceAsBytes(&scal), n)
    else
        __ZyMetal.run(kname, @sizeOf(T), @ptrCast(dst), out_len, &ins, std.mem.sliceAsBytes(&scal), n);
    if (__ZyGpu.verbose) __ZyGpu.note("{s} {s} n={d}: {s} in {d} µs", .{ if (use_cuda) "cuda" else if (use_hip) "hip" else "metal", std.mem.span(kname), n, if (done) "done" else "not run", @divTrunc(__zy_now_ns(true) - t0, 1000) });
    return done;
}

/// Una reducción en la GPU (`K.gpu_red`): cada grupo de 256 elementos deja
/// su parcial en un array que aquí se combina (en f64, como en la CPU).
fn __zy_gpu_arr_red(comptime T: type, comptime op: ArrRed, comptime K: type, leaves: anytype, n: usize) ?f64 {
    if (comptime !__ZyGpu.enabled) return null;
    _ = __ZyGpu.envOnce();
    if (comptime @hasDecl(K, "gpu_red_approx") and K.gpu_red_approx) {
        if (!__ZyGpu.forced) return null;
    }
    if (n < __ZyGpu.min_n) return null;
    const t0 = if (__ZyGpu.verbose) __zy_now_ns(true) else 0;
    const groups = (n + 255) / 256;
    const parts = __arr_alloc(T, groups);
    if (!__zy_gpu_arr_run_k(T, &K.gpu_red, if (@hasDecl(K, "cuda_red")) K.cuda_red else null, parts, groups, leaves, n)) return null;
    defer if (__ZyGpu.verbose) __ZyGpu.note("integer reduction: {d} µs", .{@divTrunc(__zy_now_ns(true) - t0, 1000)});
    var t: f64 = switch (op) {
        .min => std.math.inf(f64),
        .max => -std.math.inf(f64),
        else => 0,
    };
    for (parts[0..groups]) |p| {
        const v: f64 = @floatCast(p);
        t = switch (op) {
            .min => @min(t, v),
            .max => @max(t, v),
            else => t + v,
        };
    }
    return t;
}

/// Un núcleo de arrays en la GPU: `K.gpu` (SPIR-V) sobre `dst` y los
/// operandos (arrays planos del mismo tamaño y escalares). true si lo hizo.
fn __zy_gpu_arr_run(comptime T: type, comptime K: type, dst: [*]T, leaves: anytype, n: usize) bool {
    if (comptime @hasDecl(K, "gpu_approx") and K.gpu_approx) {
        _ = __ZyGpu.envOnce();
        if (!__ZyGpu.forced) return false;
    }
    return __zy_gpu_arr_run_k(T, &K.gpu, if (@hasDecl(K, "cuda")) K.cuda else null, dst, n, leaves, n);
}
/// `out_len`: elementos del destino (`n`, o un parcial por grupo de 256 en
/// una reducción). Primero CUDA (si el árbol tiene núcleo PTX y hay GPU de
/// NVIDIA), luego Vulkan.
fn __zy_gpu_arr_run_k(comptime T: type, spv: []const u32, cuda: ?[*:0]const u8, dst: [*]T, out_len: usize, leaves: anytype, n: usize) bool {
    if (comptime !__ZyGpu.enabled and !__ZyMetal.enabled) return false;
    _ = __ZyGpu.envOnce();
    if (n < __ZyGpu.min_n) return false;
    if (cuda) |kname| if (__zy_gpu_cuda_run(T, kname, dst, out_len, leaves, n)) return true;
    if (comptime !__ZyGpu.enabled) return false;
    // f64 solo en una GPU que lo haga rápido (medido la primera vez; antes
    // de arrancar Vulkan, que la decisión guardada puede ahorrarse).
    if (comptime T == f64) if (!__ZyGpu.f64Fast()) return false;
    if (!__ZyGpu.ready()) return false;
    const Ls = @TypeOf(leaves);
    const fs = @typeInfo(Ls).@"struct".fields;
    comptime var na: usize = 0;
    comptime var ns: usize = 0;
    inline for (fs) |f| {
        if (comptime __arr_isNd(f.type)) na += 1 else ns += 1;
    }
    var addrs: [1 + na]u64 = undefined;
    var scal: [ns]T = undefined;
    addrs[0] = __ZyGpu.addr(@intFromPtr(dst)) orelse {
        __ZyGpu.note("n={d}: the destination cannot be imported", .{n});
        return false;
    };
    comptime var ia: usize = 1;
    comptime var is: usize = 0;
    inline for (fs) |f| {
        const v = @field(leaves, f.name);
        if (comptime __arr_isNd(f.type)) {
            if (comptime f.type.Elem != T) return false;
            addrs[ia] = __ZyGpu.addr(@intFromPtr(v.data)) orelse {
                __ZyGpu.note("n={d}: an operand cannot be imported", .{n});
                return false;
            };
            ia += 1;
        } else {
            scal[is] = __arr_cv(T, v);
            is += 1;
        }
    }
    const t0 = if (__ZyGpu.verbose) __zy_now_ns(true) else 0;
    const done = __ZyGpu.run(spv, &addrs, std.mem.sliceAsBytes(&scal), n);
    if (__ZyGpu.verbose) __ZyGpu.note("n={d}: {s} in {d} µs", .{ n, if (done) "GPU" else "failed", @divTrunc(__zy_now_ns(true) - t0, 1000) });
    return done;
}
