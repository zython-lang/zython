// ---- runtime/29_multiprocessing.zig ----
// ---- multiprocessing (fork + memoria compartida) ----
// No hay hilos con GIL, pero sí procesos: `fork()` duplica el espacio de
// direcciones, así que los hijos leen la lista de entrada sin serializar
// nada y escriben cada resultado en una página MAP_SHARED. Solo se paraleliza
// cuando el resultado es un escalar transferible por valor; con cualquier
// otro tipo (o si falla fork/mmap) se recorre la lista en el proceso actual,
// que da exactamente el mismo resultado.
const __zy_c_fork = @extern(*const fn () callconv(.c) c_int, .{ .name = "fork" });
const __zy_c_waitpid = @extern(*const fn (c_int, ?*c_int, c_int) callconv(.c) c_int, .{ .name = "waitpid" });
const __zy_c_uexit = @extern(*const fn (c_int) callconv(.c) noreturn, .{ .name = "_exit" });

fn __zy_multiprocessing_cpu_count() ZyInt {
    return ZyInt.fromI64(@intCast(std.Thread.getCpuCount() catch 1));
}
const __ZyPool = struct { nproc: i64 = 1 };
/// `Pool(processes=None)`: without it, one per CPU.
fn __zy_multiprocessing_Pool_try(processes: anytype) __zy_RErr!__ZyPool {
    const n = __zy_native_opt_i64(processes) orelse return .{ .nproc = @intCast(std.Thread.getCpuCount() catch 1) };
    if (n < 1) return __zy_raise(__ZY_VALUE_ERROR, "Number of processes must be at least 1");
    return .{ .nproc = n };
}
fn __zy_multiprocessing_Pool(processes: anytype) __ZyPool {
    return __zy_multiprocessing_Pool_try(processes) catch __zy_unhandled();
}
// `Process(target=f, args=(...))`: los argumentos se evalúan y se copian al
// montón en la construcción (como en Python) y el `fork` ocurre en
// `start()`, así que el hijo ve el estado de ese momento. El objeto guarda
// solo un identificador: el pid vive en una tabla global, de modo que
// `start()`/`join()` funcionan también sobre un proceso guardado en una
// lista, donde el receptor no es direccionable.
// En Windows (sin `fork`) cada proceso es un hilo del sistema: corren a
// la vez y se hablan por las mismas colas y tuberías, que ahí viven en
// el montón de este proceso (rt_procesos.zig).
const __ZyProcess = struct {
    id: usize = 0,
    go: *const fn (*anyopaque) void,
    ctx: *anyopaque,
    th: ?__ZyThread = null,
    /// Windows: el dueño de sus extremos de `Pipe` (rt_procesos.zig).
    own: ?*u32 = null,
};
var __zy_mp_pids: std.ArrayList(c_int) = .empty;
/// `p.exitcode` of each process: null until it is joined.
var __zy_mp_codes: std.ArrayList(?i64) = .empty;
fn __zy_mp_make(comptime __ZF: anytype, args: anytype) __ZyProcess {
    const __ZA = @TypeOf(args);
    const __za = __zy_coll_alloc().create(__ZA) catch unreachable;
    __za.* = args;
    const __ZS = struct {
        fn go(raw: *anyopaque) void {
            const p: *__ZA = @ptrCast(@alignCast(raw));
            // En el proceso hijo: con una excepción, su traza y el código
            // de salida 1, como `multiprocessing`.
            if (!__zy_run_target(__ZF, p.*, "Process:\n")) { __zy_stdout_flush(); std.process.exit(1); }
        }
    };
    const id = __zy_mp_pids.items.len;
    __zy_mp_pids.append(__zy_coll_alloc(), -1) catch unreachable;
    __zy_mp_codes.append(__zy_coll_alloc(), null) catch unreachable;
    if (comptime __zy_is_windows) {
        const __ZW = struct {
            fn run(own: *u32, a: __ZA) void {
                const prev = __zy_mp_self;
                __zy_mp_self = own.*;
                _ = __zy_run_target(__ZF, a, "Process:\n");
                __zy_mpc_exit();
                __zy_mp_self = prev;
            }
        };
        const own = __zy_coll_alloc().create(u32) catch @panic("MemoryError");
        own.* = 0;
        return .{ .id = id, .go = __ZS.go, .ctx = @ptrCast(__za), .th = __zy_thread_make(__ZW.run, .{ own, args }), .own = own };
    }
    return .{ .id = id, .go = __ZS.go, .ctx = @ptrCast(__za) };
}
fn __zy_proc_start(p: __ZyProcess) void {
    if (comptime __zy_is_windows) {
        if (p.own) |o| o.* = __zy_mpc_inherit();
        return __zy_thread_start(p.th.?);
    }
    __zy_mpc_before_fork();
    // (What was printed goes out before the child copies it: CPython's
        // `_flush_std_streams()` before `fork`.)
        __zy_stdout_flush();
        const pid = __zy_c_fork();
    if (pid == 0) {
        p.go(p.ctx);
        __zy_mpc_exit();
        { __zy_stdout_flush(); __zy_c_uexit(0); }
    }
    // Sin proceso disponible: se ejecuta aquí, que da el mismo resultado.
    if (pid < 0) {
        __zy_mpc_fork_failed();
        p.go(p.ctx);
        __zy_mp_codes.items[p.id] = 0;
        return;
    }
    __zy_mp_pids.items[p.id] = pid;
}
fn __zy_proc_join(p: __ZyProcess) void {
    __zy_proc_join_opt(p, null);
}
/// `p.join(timeout=None)`: with a timeout, waits at most that long (it may
/// still be running after; `exitcode` stays None).
fn __zy_proc_join_opt(p: __ZyProcess, timeout: anytype) void {
    const wait_ns = __zy_timeout_ns(timeout);
    if (comptime __zy_is_windows) {
        __zy_thread_join_opt(p.th.?, timeout);
        if (!__zy_thread_is_alive(p.th.?)) __zy_mp_codes.items[p.id] = 0;
        return;
    }
    const pid = __zy_mp_pids.items[p.id];
    if (pid <= 0) {
        return;
    }
    var st: c_int = 0;
    if (wait_ns) |w| {
        const deadline = __zy_now_ns(true) + w;
        // WNOHANG: 0 while it runs.
        while (__zy_c_waitpid(pid, &st, 1) == 0) {
            if (__zy_now_ns(true) >= deadline) return;
            __zy_gil_begin_blocking();
            __zy_sleep_raw(0.0005);
            __zy_gil_end_blocking();
        }
    } else {
        _ = __zy_c_waitpid(pid, &st, 0);
    }
    __zy_mp_pids.items[p.id] = -1;
    const sig = st & 0x7f;
    __zy_mp_codes.items[p.id] = if (sig == 0) @as(i64, (st >> 8) & 0xff) else -@as(i64, sig);
}
/// `p.exitcode`: None while it runs (or before `start`), then its exit code
/// (minus the signal that ended it).
fn __zy_proc_exitcode(p: __ZyProcess) ?ZyInt {
    const c = __zy_mp_codes.items[p.id] orelse return null;
    return ZyInt.fromI64(c);
}
fn __zy_proc_is_alive(p: __ZyProcess) bool {
    if (comptime __zy_is_windows) return __zy_thread_is_alive(p.th.?);
    const pid = __zy_mp_pids.items[p.id];
    if (pid <= 0) return false;
    var st: c_int = 0;
    return __zy_c_waitpid(pid, &st, 1) == 0;
}
fn __zy_mp_close(p: __ZyPool) void { _ = p; }
fn __zy_mp_join(p: __ZyPool) void { _ = p; }
fn __zy_mp_terminate(p: __ZyPool) void { _ = p; }

/// `Pool.map` de una función cuyo resultado tiene punteros (texto, listas,
/// tuplas, dicts): cada hijo escribe sus resultados en formato plano en
/// su propia región compartida (rt_procesos.zig, `__ZyWire`) y el padre
/// los reconstruye en su montón. La región se reserva, no se ocupa. Si un
/// hijo no termina bien o su tramo no cabe, ese tramo se calcula aquí,
/// que da el mismo resultado.
fn __zy_mp_map_wire(p: __ZyPool, comptime __ZF: anytype, s: anytype) ZyList(__zy_MpResult(@TypeOf(__ZF))) {
    const __ZR = __zy_MpResult(@TypeOf(__ZF));
    var out = ZyList(__ZR).init();
    const n = s.len;
    var k: usize = @intCast(if (p.nproc > 0) p.nproc else 1);
    if (k > n) k = n;
    const REG: usize = 256 << 20;
    const region = if (k > 1) std.posix.mmap(null, k * REG, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED, .ANONYMOUS = true, .NORESERVE = true }, -1, 0) catch null else null;
    const reg = region orelse {
        out.reserve(@intCast(n));
        for (s) |x| out.append(__zy_mp_call(__ZF, x));
        return out;
    };
    defer std.posix.munmap(reg);
    const pids = __zy_coll_alloc().alloc(c_int, k) catch @panic("MemoryError");
    defer __zy_coll_alloc().free(pids);
    const chunk = (n + k - 1) / k;
    var i: usize = 0;
    while (i < k) : (i += 1) {
        pids[i] = -1;
        const lo = i * chunk;
        if (lo >= n) continue;
        const hi = @min(lo + chunk, n);
        // (What was printed goes out before the child copies it: CPython's
        // `_flush_std_streams()` before `fork`.)
        __zy_stdout_flush();
        const pid = __zy_c_fork();
        if (pid == 0) {
            // Cabecera: 8 bytes de estado (1 = completo) y 8 de longitud.
            const mine = reg[i * REG ..][0..REG];
            var w: __ZyWire.W = .{ .buf = mine[16..] };
            var j = lo;
            while (j < hi and !w.over) : (j += 1) __ZyWire.put(&w, __zy_mp_call_child(__ZF, s[j]));
            if (!w.over) {
                std.mem.writeInt(u64, mine[8..16], w.len, .little);
                @atomicStore(u64, @as(*u64, @ptrCast(@alignCast(mine.ptr))), 1, .release);
            }
            { __zy_stdout_flush(); __zy_c_uexit(0); }
        }
        pids[i] = pid;
    }
    out.reserve(@intCast(n));
    i = 0;
    while (i < k) : (i += 1) {
        const lo = i * chunk;
        if (lo >= n) break;
        const hi = @min(lo + chunk, n);
        if (pids[i] > 0) {
            var st: c_int = 0;
            _ = __zy_c_waitpid(pids[i], &st, 0);
        }
        const mine = reg[i * REG ..][0..REG];
        if (pids[i] > 0 and @atomicLoad(u64, @as(*u64, @ptrCast(@alignCast(mine.ptr))), .acquire) == 1) {
            const len = std.mem.readInt(u64, mine[8..16], .little);
            var r: __ZyWire.R = .{ .buf = mine[16..][0..@intCast(len)] };
            var j = lo;
            while (j < hi) : (j += 1) out.append(__ZyWire.get(__ZR, &r));
        } else {
            var j = lo;
            while (j < hi) : (j += 1) out.append(__zy_mp_call(__ZF, s[j]));
        }
    }
    return out;
}

/// Un valor solo cruza la frontera del proceso si cabe en la página
/// compartida sin punteros. ZyInt cabe cuando es pequeño (etiqueta 0); el
/// caso grande es un puntero al montón del hijo y se recalcula en el padre.
fn __zy_mp_shareable(comptime __ZR: type) bool {
    if (__ZR == ZyInt or __ZR == bool) return true;
    return switch (@typeInfo(__ZR)) { .int, .float => true, else => false };
}
fn __zy_mp_lost(v: anytype) bool {
    if (@TypeOf(v) == ZyInt) return v.isBig();
    return false;
}
/// El resultado de la función de `map` (sin la unión de error si puede
/// lanzar).
fn __zy_MpResult(comptime __ZF: type) type {
    const R = @typeInfo(__ZF).@"fn".return_type.?;
    return switch (@typeInfo(R)) {
        .error_union => |e| e.payload,
        else => R,
    };
}
/// Llamar a la función de `map` en el padre: una excepción sale como no
/// capturada, con su traza.
inline fn __zy_mp_call(comptime __ZF: anytype, x: anytype) __zy_MpResult(@TypeOf(__ZF)) {
    if (comptime @typeInfo(@typeInfo(@TypeOf(__ZF)).@"fn".return_type.?) == .error_union) return __ZF(x) catch __zy_unhandled();
    return __ZF(x);
}
/// En un hijo: si lanza, el hijo termina con estado 1 sin escribir nada y
/// el padre recalcula su tramo, así que la traza sale una vez, del padre,
/// como en CPython.
inline fn __zy_mp_call_child(comptime __ZF: anytype, x: anytype) __zy_MpResult(@TypeOf(__ZF)) {
    if (comptime @typeInfo(@typeInfo(@TypeOf(__ZF)).@"fn".return_type.?) == .error_union) return __ZF(x) catch __zy_c_uexit(1);
    return __ZF(x);
}
fn __zy_mp_map(p: __ZyPool, comptime __ZF: anytype, xs: anytype) ZyList(__zy_MpResult(@TypeOf(__ZF))) {
    const __ZR = __zy_MpResult(@TypeOf(__ZF));
    const s = __zy_as_slice(xs);
    var out = ZyList(__ZR).init();
    const n = s.len;
    if (!comptime __zy_mp_shareable(__ZR)) {
        if (comptime __ZyWire.able(__ZR) and !__zy_is_windows and !__zy_is_wasm) return __zy_mp_map_wire(p, __ZF, s);
        for (s) |x| out.append(__zy_mp_call(__ZF, x));
        return out;
    }
    var k: usize = @intCast(if (p.nproc > 0) p.nproc else 1);
    if (k > n) k = n;
    // Windows no tiene `fork`: se calcula aquí, con el mismo resultado.
    if (comptime __zy_is_windows) {
        for (s) |x| out.append(__zy_mp_call(__ZF, x));
        return out;
    }
    if (k <= 1) {
        for (s) |x| out.append(__zy_mp_call(__ZF, x));
        return out;
    }
    const page = std.posix.mmap(null, n * @sizeOf(__ZR), .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED, .ANONYMOUS = true }, -1, 0) catch {
        for (s) |x| out.append(__zy_mp_call(__ZF, x));
        return out;
    };
    defer std.posix.munmap(page);
    const res: [*]__ZR = @ptrCast(@alignCast(page.ptr));
    const pids = __zy_coll_alloc().alloc(c_int, k) catch {
        for (s) |x| out.append(__zy_mp_call(__ZF, x));
        return out;
    };
    defer __zy_coll_alloc().free(pids);
    const chunk = (n + k - 1) / k;
    var i: usize = 0;
    while (i < k) : (i += 1) {
        pids[i] = -1;
        const lo = i * chunk;
        if (lo >= n) continue;
        const hi = @min(lo + chunk, n);
        // (What was printed goes out before the child copies it: CPython's
        // `_flush_std_streams()` before `fork`.)
        __zy_stdout_flush();
        const pid = __zy_c_fork();
        if (pid == 0) {
            var j = lo;
            while (j < hi) : (j += 1) res[j] = __zy_mp_call_child(__ZF, s[j]);
            { __zy_stdout_flush(); __zy_c_uexit(0); }
        }
        pids[i] = pid;
    }
    // Por tramos, en orden: el de un hijo que no terminó bien (una
    // excepción) o que no se pudo crear se calcula aquí, que da el mismo
    // resultado o la misma excepción.
    out.reserve(@intCast(n));
    i = 0;
    while (i < k) : (i += 1) {
        const lo = i * chunk;
        if (lo >= n) break;
        const hi = @min(lo + chunk, n);
        var st: c_int = -1;
        if (pids[i] > 0) _ = __zy_c_waitpid(pids[i], &st, 0);
        var j = lo;
        while (j < hi) : (j += 1) {
            // Un entero grande vive en el montón del hijo: se recalcula aquí.
            out.append(if (st != 0 or __zy_mp_lost(res[j])) __zy_mp_call(__ZF, s[j]) else res[j]);
        }
    }
    return out;
}

// ---- end prelude ----
