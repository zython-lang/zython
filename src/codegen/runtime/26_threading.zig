// ---- runtime/26_threading.zig ----
// ---- threading (FASE I) ----
//
// Hilos de sistema con un **GIL de verdad**: un mutex global que hay que
// sostener para ejecutar código Zython. Es literalmente el modelo de
// Python, y se eligió por lo que garantiza, no por lo que acelera:
//
//   - Los contenedores del runtime quedan seguros sin candado por
//     operación. Sin GIL, `lst.append(x)` desde dos hilos es una carrera
//     de datos, es decir comportamiento **indefinido**, no "un resultado
//     distinto"; y aquí es peor que en Python, porque un string es un
//     slice de 16 bytes y un contenedor un handle, así que una escritura
//     concurrente puede dejar un valor a medio escribir, algo que Python
//     no puede producir porque todo es un puntero de una palabra.
//   - Un programa con carreras se comporta como en Python.
//
// Lo que no hace es acelerar código de CPU, que es exactamente lo que le
// pasa a Python y la razón de que exista `multiprocessing`, que ya
// funciona y sí da paralelismo real.
//
// El precio lo paga **solo** el programa que importa `threading`:
// `__zy_threads` es una constante de compilación y todo lo de aquí
// desaparece cuando es falsa.
/// Mutex y condición propios, sobre atómicos y `yield`. El `std.Io.Mutex`
/// de esta versión de Zig necesita una instancia de `Io`, que arrastraría
/// toda esa maquinaria al binario; aquí la contención es gruesa (un GIL),
/// así que girar cediendo el turno basta y no depende de nada.
const __ZyMutex = struct {
    state: std.atomic.Value(u32) = .init(0),
    fn lock(m: *@This()) void {
        // WebAssembly con hilos: girar un poco y dormir en la palabra
        // (2 = tomado y con alguien esperando).
        if (comptime __zy_wasm_mt) {
            var spins: u32 = 0;
            while (spins < 1000) : (spins += 1) {
                if (m.state.cmpxchgWeak(0, 1, .acquire, .monotonic) == null) return;
                std.atomic.spinLoopHint();
            }
            while (m.state.swap(2, .acquire) != 0) __ZyWasmMt.futexWait(&m.state.raw, 2);
            return;
        }
        while (m.state.cmpxchgWeak(0, 1, .acquire, .monotonic) != null) {
            std.Thread.yield() catch {};
        }
    }
    fn unlock(m: *@This()) void {
        if (comptime __zy_wasm_mt) {
            if (m.state.swap(0, .release) == 2) __ZyWasmMt.futexWake(&m.state.raw);
            return;
        }
        m.state.store(0, .release);
    }
};

/// Una condición como contador de generación: esperar es soltar el mutex y
/// girar hasta que alguien avise, que es lo que hace falta aquí.
const __ZyCond = struct {
    gen: std.atomic.Value(u32) = .init(0),
    fn wait(c: *@This(), m: *__ZyMutex) void {
        const g = c.gen.load(.acquire);
        m.unlock();
        while (c.gen.load(.acquire) == g) std.Thread.yield() catch {};
        m.lock();
    }
    fn signal(c: *@This()) void {
        _ = c.gen.fetchAdd(1, .release);
    }
    fn broadcast(c: *@This()) void {
        _ = c.gen.fetchAdd(1, .release);
    }
};

/// El GIL. En WebAssembly con hilos (rt_wasm_hilos.zig) guarda al soltarse y
/// repone al tomarse lo de cada hilo, que allí no es `threadlocal` de verdad.
const __ZyGilT = struct {
    m: __ZyMutex = .{},
    fn lock(g: *@This()) void {
        g.m.lock();
        if (comptime __zy_wasm_mt) __ZyWasmMt.restore();
    }
    fn unlock(g: *@This()) void {
        if (comptime __zy_wasm_mt) __ZyWasmMt.save();
        g.m.unlock();
    }
};
var __zy_gil: __ZyGilT = .{};
threadlocal var __zy_gil_tick: u32 = 0;
/// Este hilo corre sin el GIL (su función es de cálculo puro: ver
/// codegen/nogil.zig).
threadlocal var __zy_nogil: bool = false;
/// Cuántos hilos sin GIL hay en marcha: mientras haya alguno no se recoge.
var __zy_nogil_active: std.atomic.Value(u32) = .init(0);

/// Lo que el recolector necesita de cada hilo que no es el que recoge: su
/// pila (desde donde soltó el GIL hasta su base), sus registros de ese
/// momento y su excepción en curso (`threadlocal`). Solo se recoge con el
/// GIL en la mano, así que todos los demás están parados en un punto en
/// que guardaron esto.
const __ZyTRec = struct {
    sp: usize = 0,
    base: usize = 0,
    regs: [32]usize = @splat(0),
    exc_lo: usize = 0,
    exc_hi: usize = 0,
};
var __zy_trecs: std.ArrayList(*__ZyTRec) = .empty;
threadlocal var __zy_trec: ?*__ZyTRec = null;
/// Antes de soltar el GIL: registros a memoria y dónde está la pila.
noinline fn __zy_gil_park() void {
    if (__zy_trec) |r| {
        __zy_spill_regs(&r.regs);
        var mark: usize = 0;
        r.sp = @intFromPtr(&mark);
        std.mem.doNotOptimizeAway(&mark);
    }
}
fn __zy_trec_register(base: usize) void {
    const r = __ZyGc.side.create(__ZyTRec) catch @panic("MemoryError");
    r.* = .{ .base = base, .exc_lo = @intFromPtr(&__zy_exc), .exc_hi = @intFromPtr(&__zy_exc) + @sizeOf(ZyExc) };
    __zy_trec = r;
    __zy_trecs.append(__ZyGc.side, r) catch @panic("MemoryError");
}
fn __zy_trec_unregister() void {
    const r = __zy_trec orelse return;
    for (__zy_trecs.items, 0..) |x, i| {
        if (x == r) {
            _ = __zy_trecs.swapRemove(i);
            break;
        }
    }
    __zy_trec = null;
    __ZyGc.side.destroy(r);
}

inline fn __zy_gil_lock() void {
    if (comptime __zy_threads) __zy_gil.lock();
}
inline fn __zy_gil_unlock() void {
    if (comptime __zy_threads) __zy_gil.unlock();
}

/// Punto de cesión en una arista de retroceso de un bucle. Soltar y
/// volver a tomar da ocasión a otro hilo de avanzar; hacerlo en cada
/// vuelta costaría más que el trabajo, así que se hace cada 4096.
inline fn __zy_gil_tick_maybe() void {
    if (comptime !__zy_threads) return;
    __zy_gil_tick +%= 1;
    if (__zy_gil_tick & 0xFFF != 0) return;
    // Un hilo sin GIL no tiene nada que ceder.
    if (__zy_nogil) return;
    __zy_gil_park();
    __zy_gil.unlock();
    std.Thread.yield() catch {};
    __zy_gil.lock();
}

/// Alrededor de una operación que bloquea (dormir, leer de un socket, una
/// petición HTTP) el GIL se suelta: si no, un hilo dormido pararía a todos,
/// que es justo lo que Python evita.
inline fn __zy_gil_begin_blocking() void {
    if (comptime __zy_threads) {
        if (__zy_nogil) return;
        __zy_gil_park();
        __zy_gil.unlock();
    }
}
inline fn __zy_gil_end_blocking() void {
    if (comptime __zy_threads) {
        if (!__zy_nogil) __zy_gil.lock();
    }
}

/// Un hilo como lo ve Python: un objeto por hilo, con identidad
/// (`current_thread() is t`), su `__dict__` y lo que CPython da en `Thread`
/// (`name`, `ident`, `daemon`). Vive en el montón del recolector y lo
/// alcanza su casilla de `__zy_threads_tab`.
const __ZyThreadObj = struct {
    pub const __zy_pytype = "Thread";
    pub const __zy_typename = "<class 'threading.Thread'>";
    /// The main thread is a `threading._MainThread` (a Thread).
    pub fn __zy_typename_m(self: *const __ZyThreadObj) []const u8 {
        return if (self.main) "<class 'threading._MainThread'>" else __zy_typename;
    }
    /// CPython's `Thread.__repr__`: `<Thread(Thread-1 (work), started 1234)>`.
    pub fn __zy_repr_m(self: *const __ZyThreadObj) []const u8 {
        const cls = if (self.main) "_MainThread" else "Thread";
        var status: []const u8 = "initial";
        if (self.main or self.started) status = "started";
        if (!self.main and self.started and __zy_threads_tab.items[self.id].done) status = "stopped";
        const daemon: []const u8 = if (self.daemon) " daemon" else "";
        const id = self.ident.load(.acquire);
        if (id != 0) return std.fmt.allocPrint(__zy_str_alloc(), "<{s}({s}, {s}{s} {d})>", .{ cls, self.name, status, daemon, id }) catch "<Thread>";
        return std.fmt.allocPrint(__zy_str_alloc(), "<{s}({s}, {s}{s})>", .{ cls, self.name, status, daemon }) catch "<Thread>";
    }
    pub fn __zy_str_m(self: *const __ZyThreadObj) []const u8 {
        return self.__zy_repr_m();
    }
    /// Its attributes, its own (`t.__dict__`, `setattr(t, ...)`).
    pub const __zy_has_dict = true;
    id: usize = 0,
    go: *const fn (*anyopaque) void = undefined,
    ctx: *anyopaque = undefined,
    /// La función es de cálculo puro: el hilo corre sin el GIL, en
    /// paralelo de verdad con los demás.
    nogil: bool = false,
    /// Un compartimento de un ejecutable fusionado: corre como fibra
    /// (pila propia, entrega directa; rt_fusion.zig).
    fiber: bool = false,
    name: []const u8 = "",
    daemon: bool = false,
    /// `get_ident()` del hilo, que él mismo escribe al arrancar (0: aún no).
    /// (As wide as the id, `__zy_self_id`: wasm32 has no 64-bit atomics.)
    ident: std.atomic.Value(usize) = .init(0),
    /// El hilo principal (`main_thread()`): no tiene casilla.
    main: bool = false,
    /// `start()` ya se llamó.
    started: bool = false,
};
const __ZyThread = *__ZyThreadObj;
/// El hilo que corre este código (null: el principal, o uno que no lanzó
/// Zython).
threadlocal var __zy_cur_thread: ?*__ZyThreadObj = null;
var __zy_main_thread_obj: ?*__ZyThreadObj = null;

const __ZyThreadSlot = struct {
    handle: ?__ZyOsThread = null,
    /// El nombre de la función objetivo (`Thread-1 (work)` en el informe).
    target: []const u8 = "",
    done: bool = false,
    fiber: bool = false,
    /// Los argumentos del hilo, alcanzables desde aquí (una global) hasta
    /// que termine: el recolector no ve la pila de un hilo que aún no ha
    /// empezado.
    ctx: ?*anyopaque = null,
    /// Su objeto (`current_thread()`), alcanzable desde aquí.
    obj: ?*__ZyThreadObj = null,
};
var __zy_threads_tab = std.ArrayList(__ZyThreadSlot).empty;

/// `Thread(target=f, args=(...))`: el objetivo es una función, no un
/// valor, así que llega como parámetro comptime y los argumentos se
/// copian al montón, igual que en `multiprocessing.Process`.
fn __zy_thread_make(comptime __ZF: anytype, args: anytype) __ZyThread {
    const __ZA = @TypeOf(args);
    const __za = __zy_coll_alloc().create(__ZA) catch @panic("MemoryError");
    __za.* = args;
    const __ZS = struct {
        fn go(raw: *anyopaque) void {
            const p: *__ZA = @ptrCast(@alignCast(raw));
            var n: usize = 0;
            var tname: []const u8 = "";
            for (__zy_threads_tab.items, 0..) |sl, i| {
                if (sl.ctx == raw) {
                    n = i + 1;
                    tname = sl.target;
                }
            }
            var hb: [160]u8 = undefined;
            const header = if (tname.len > 0)
                std.fmt.bufPrint(&hb, "Exception in thread Thread-{d} ({s}):\n", .{ n, tname }) catch "Exception in thread:\n"
            else
                std.fmt.bufPrint(&hb, "Exception in thread Thread-{d}:\n", .{n}) catch "Exception in thread:\n";
            _ = __zy_run_target(__ZF, p.*, header);
        }
    };
    const id = __zy_threads_tab.items.len;
    const o = __zy_coll_alloc().create(__ZyThreadObj) catch @panic("MemoryError");
    o.* = .{ .id = id, .go = __ZS.go, .ctx = @ptrCast(__za), .name = std.fmt.allocPrint(__zy_str_alloc(), "Thread-{d}", .{id + 1}) catch @panic("MemoryError") };
    __zy_threads_tab.append(__zy_coll_alloc(), .{ .ctx = @ptrCast(__za), .obj = o }) catch @panic("MemoryError");
    return o;
}
/// Dynamic `threading.Thread(*pos, **kw)`: supports positional `(group, target,
/// name, args, kwargs)` and keyword arguments, or `Thread()` with no target.
fn __zy_thread_dyn_run(target: ZyAny, args: ZyAny, kwargs: ZyAny) void {
    if (target == .none) return;
    var xs = ZyList(ZyAny).init();
    if (args != .none) for (args.iterSlice()) |a| xs.append(a);
    const kw = if (kwargs == .dict) kwargs else ZyAny.fromNone();
    _ = __zy_call_obj_try(target, xs, kw) catch {};
}
fn __zy_thread_make_dyn(pos: ZyAny, kw: ZyAny) __ZyThread {
    const ps = if (pos != .none) pos.iterSlice() else &[_]ZyAny{};
    var target: ZyAny = if (ps.len >= 2) ps[1] else ZyAny.fromNone();
    var name: ZyAny = if (ps.len >= 3) ps[2] else ZyAny.fromNone();
    var args: ZyAny = if (ps.len >= 4) ps[3] else ZyAny.fromNone();
    var kwargs: ZyAny = if (ps.len >= 5) ps[4] else ZyAny.fromNone();
    var daemon: ZyAny = if (ps.len >= 6) ps[5] else ZyAny.fromNone();
    if (kw == .dict) {
        const d = kw.asDict();
        if (d.get(ZyAny.from("target"))) |v| target = v;
        if (d.get(ZyAny.from("name"))) |v| name = v;
        if (d.get(ZyAny.from("args"))) |v| args = v;
        if (d.get(ZyAny.from("kwargs"))) |v| kwargs = v;
        if (d.get(ZyAny.from("daemon"))) |v| daemon = v;
    }
    const t = __zy_thread_make(__zy_thread_dyn_run, .{ target, args, kwargs });
    if (name != .none) t.name = __zy_str(name);
    if (daemon != .none) t.daemon = daemon.truthy();
    return t;
}
/// Como `__zy_thread_make`, para una función que el compilador demostró
/// de cálculo puro (no crea objetos, no hace E/S, no redimensiona
/// contenedores): el hilo correrá sin el GIL.
/// El nombre de la función del hilo, para su informe de excepción.
fn __zy_thread_named(t: __ZyThread, name: []const u8) __ZyThread {
    __zy_threads_tab.items[t.id].target = name;
    // CPython: `Thread-1 (work)`.
    t.name = std.fmt.allocPrint(__zy_str_alloc(), "Thread-{d} ({s})", .{ t.id + 1, name }) catch @panic("MemoryError");
    return t;
}
/// `Thread(..., name=n, daemon=d)`: null where the call does not give it.
fn __zy_thread_opts(t: __ZyThread, name: anytype, daemon: anytype) __ZyThread {
    if (comptime @TypeOf(name) != @TypeOf(null)) t.name = __zy_str(name);
    if (comptime @TypeOf(daemon) != @TypeOf(null)) t.daemon = __zy_truthy(daemon);
    return t;
}
/// The thread object of the thread that runs this (`threading.current_thread()`).
fn __zy_threading_current_thread() __ZyThread {
    return __zy_cur_thread orelse __zy_threading_main_thread();
}
/// `threading.main_thread()`: made by the main thread itself, the first
/// time it asks or starts another thread.
fn __zy_threading_main_thread() __ZyThread {
    if (__zy_main_thread_obj) |o| return o;
    const o = __zy_coll_alloc().create(__ZyThreadObj) catch @panic("MemoryError");
    o.* = .{ .name = "MainThread", .main = true };
    o.ident.store(@intCast(__zy_self_id()), .release);
    __zy_main_thread_obj = o;
    return o;
}
/// What the thread `t` runs as (`current_thread()` inside it), and its
/// `ident`, set by the thread itself.
fn __zy_thread_enter(id: usize) ?*__ZyThreadObj {
    const prev = __zy_cur_thread;
    const o = __zy_threads_tab.items[id].obj;
    __zy_cur_thread = o;
    if (o) |ob| ob.ident.store(@intCast(__zy_self_id()), .release);
    return prev;
}
fn __zy_thread_name(t: __ZyThread) []const u8 {
    return t.name;
}
fn __zy_thread_daemon(t: __ZyThread) bool {
    return t.daemon;
}
/// `t.daemon = v` (before `start()`, as CPython's RuntimeError says).
fn __zy_thread_set_daemon_try(t: __ZyThread, v: anytype) __zy_RErr!void {
    if (t.started) return __zy_raise(__ZY_RUNTIME_ERROR, "cannot set daemon status of active thread");
    t.daemon = __zy_truthy(v);
}
fn __zy_thread_set_daemon(t: __ZyThread, v: anytype) void {
    __zy_thread_set_daemon_try(t, v) catch __zy_unhandled();
}
/// `t.name = v`.
fn __zy_thread_set_name(t: __ZyThread, v: anytype) void {
    t.name = __zy_str(v);
}
/// `t.ident`: None before `start()`; after, the thread's `get_ident()`
/// (it writes it as it starts: until then this waits, without the GIL).
fn __zy_thread_ident(t: __ZyThread) ?ZyInt {
    if (!t.main and !t.started) return null;
    while (t.ident.load(.acquire) == 0) {
        __zy_gil_begin_blocking();
        std.Thread.yield() catch {};
        __zy_gil_end_blocking();
    }
    return ZyInt.fromI64(@intCast(t.ident.load(.acquire)));
}
fn __zy_thread_make_nogil(comptime __ZF: anytype, args: anytype) __ZyThread {
    var t = __zy_thread_make(__ZF, args);
    t.nogil = true;
    return t;
}
/// Un compartimento de un ejecutable fusionado (`zy build a.py b.py`):
/// una fibra donde el cambio de contexto propio existe; si no, un hilo.
fn __zy_thread_make_comp(comptime __ZF: anytype, args: anytype) __ZyThread {
    var t = __zy_thread_make(__ZF, args);
    // En WebAssembly el entorno (JSPI) arranca cada compartimento en su
    // pila suspendible; aquí solo se anota (rt_fusion.zig, __ZyWasmComp).
    t.fiber = __ZyFiber.supported or __zy_wasm_fused;
    if (t.fiber) __zy_threads_tab.items[t.id].fiber = true;
    return t;
}

/// `par(range(a, b, s), num_threads, schedule, chunk_size)` (desugar
/// `parLoops`): los tramos `(lo, hi, paso)` en que se reparte el rango.
/// `static`: un tramo por hilo (o de `chunk_size`); `dynamic`: tramos de
/// `chunk_size` (o unos 8 por hilo) que cada hilo toma al quedar libre;
/// `guided`: tramos que empiezan grandes y van menguando.
fn __zy_par_chunks(a: anytype, b: anytype, s: anytype, nt_in: anytype, sched: anytype, chunk_in: anytype) ZyList(struct { ZyInt, ZyInt, ZyInt }) {
    const T3 = struct { ZyInt, ZyInt, ZyInt };
    var out = ZyList(T3).init();
    const start = __zy_par_i64(a);
    const stop = __zy_par_i64(b);
    const step = __zy_par_i64(s);
    if (step == 0) return out;
    const count: i64 = if (step > 0)
        (if (stop > start) @divFloor(stop - start + step - 1, step) else 0)
    else
        (if (stop < start) @divFloor(start - stop - step - 1, -step) else 0);
    if (count <= 0) return out;
    const cpus: i64 = @intCast(std.Thread.getCpuCount() catch 1);
    const nt = @max(1, if (__zy_par_i64(nt_in) > 0) __zy_par_i64(nt_in) else cpus);
    const chunk = __zy_par_i64(chunk_in);
    const sd: []const u8 = if (comptime @TypeOf(sched) == ZyAny) (if (sched == .str) sched.str else "static") else sched;
    var i: i64 = 0;
    while (i < count) {
        const left = count - i;
        const size: i64 = if (std.mem.eql(u8, sd, "dynamic"))
            (if (chunk > 0) chunk else @max(1, @divFloor(count, nt * 8)))
        else if (std.mem.eql(u8, sd, "guided"))
            @max(if (chunk > 0) chunk else 1, @divFloor(left, 2 * nt))
        else
            (if (chunk > 0) chunk else @divFloor(count + nt - 1, nt));
        const n = @min(@max(size, 1), left);
        out.append(.{ ZyInt.fromI64(start + i * step), ZyInt.fromI64(start + (i + n) * step), ZyInt.fromI64(step) });
        i += n;
    }
    return out;
}
fn __zy_par_i64(x: anytype) i64 {
    const T = @TypeOf(x);
    if (comptime T == ZyInt) return x.small();
    if (comptime T == ZyAny) return if (x == .int) x.int.small() else 0;
    if (comptime T == bool) return @intFromBool(x);
    if (comptime @typeInfo(T) == .int or @typeInfo(T) == .comptime_int) return @intCast(x);
    return 0;
}
/// La identidad de una reducción de `par(...)` del tipo de `x`: 0 para
/// `+`, `-`, `|`, `^`; 1 para `*`; todo unos para `&`; un texto o una
/// lista vacíos para `+` sobre ellos.
fn __zy_par_zero(x: anytype, op: []const u8) @TypeOf(x) {
    const T = @TypeOf(x);
    // (The operations are fixed names: "add", "mul", "and", "or", "xor",
    // "max", "min"; two letters tell them apart, with no string compare in
    // a loop that starts reductions often.)
    const mul = op.len == 3 and op[0] == 'm' and op[1] == 'u';
    const all = op.len == 3 and op[0] == 'a' and op[1] == 'n';
    const v: i64 = if (mul) 1 else if (all) -1 else 0;
    if (comptime T == ZyInt) return ZyInt.fromI64(v);
    if (comptime T == ZyAny) return ZyAny.from(ZyInt.fromI64(v));
    if (comptime T == bool) return all;
    if (comptime @typeInfo(T) == .int) return @truncate(v);
    if (comptime @typeInfo(T) == .float) return @floatFromInt(v);
    if (comptime isStringType(T)) return "";
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "init")) return T.init();
    return x;
}
/// The threads of `par` loops: started the first time and asleep between
/// loops, as OpenMP's team is (making and joining threads for every loop
/// cost more than a kernel's loop takes when it runs thousands of times).
/// One loop at a time uses them: a `par` inside another, or one in a
/// second thread meanwhile, runs in the thread that reaches it.
const __ZyParPool = struct {
    const Job = *const fn (*anyopaque) void;
    /// 1 while a loop has the pool.
    var owner: std.atomic.Value(u32) = .init(0);
    /// Bumped once per loop: what wakes the workers.
    var gen: std.atomic.Value(u32) = .init(0);
    /// Workers yet to finish the current loop.
    var pending: std.atomic.Value(u32) = .init(0);
    var job: Job = undefined;
    var ctx: *anyopaque = undefined;
    /// How many workers take part in the current loop (the others wake
    /// and sleep again).
    var want: u32 = 0;
    var workers: u32 = 0;
    var cpus: usize = 0;
    /// The process the workers belong to (a forked child has none).
    var pid: i64 = 0;

    const Nt = struct {
        extern "ntdll" fn RtlWaitOnAddress(addr: *const anyopaque, cmp: *const anyopaque, size: usize, timeout: ?*const i64) callconv(.winapi) i32;
        extern "ntdll" fn RtlWakeAddressAll(addr: *const anyopaque) callconv(.winapi) void;
    };
    /// Waits while `w` holds `v`: a short spin (the next loop often comes
    /// at once), then asleep in the kernel.
    fn waitWhile(w: *std.atomic.Value(u32), v: u32) void {
        var spins: u32 = 0;
        while (spins < 4000) : (spins += 1) {
            if (w.load(.acquire) != v) return;
            std.atomic.spinLoopHint();
        }
        while (w.load(.acquire) == v) {
            switch (comptime @import("builtin").os.tag) {
                .linux => _ = std.os.linux.syscall4(.futex, @intFromPtr(&w.raw), 128, v, 0),
                .windows => {
                    const cmp = v;
                    _ = Nt.RtlWaitOnAddress(&w.raw, &cmp, 4, null);
                },
                else => std.Thread.yield() catch {},
            }
        }
    }
    fn wakeAll(w: *std.atomic.Value(u32)) void {
        switch (comptime @import("builtin").os.tag) {
            .linux => _ = std.os.linux.syscall3(.futex, @intFromPtr(&w.raw), 129, std.math.maxInt(i32)),
            .windows => Nt.RtlWakeAddressAll(&w.raw),
            else => {},
        }
    }
    fn worker(id: u32, gen0: u32) void {
        __zy_nogil = true;
        var seen = gen0;
        while (true) {
            waitWhile(&gen, seen);
            seen = gen.load(.acquire);
            if (id < want) job(ctx);
            if (pending.fetchSub(1, .acq_rel) == 1) wakeAll(&pending);
        }
    }
    fn curPid() i64 {
        if (comptime __zy_is_windows or __zy_is_wasm) return 1;
        return @intCast(std.c.getpid());
    }
    /// `j(c)` in the caller and in `n - 1` workers, until each returns;
    /// false (nothing ran): the pool is taken, the caller runs it alone.
    fn run(n: usize, j: Job, c: *anyopaque) bool {
        if (owner.cmpxchgStrong(0, 1, .acquire, .monotonic) != null) return false;
        defer owner.store(0, .release);
        const me = curPid();
        if (pid != me) {
            pid = me;
            workers = 0;
        }
        const need: u32 = @intCast(@min(n -| 1, 63));
        while (workers < need) : (workers += 1) {
            _ = __ZyAuxThread.spawn(worker, .{ workers, gen.load(.acquire) }) catch break;
        }
        if (workers == 0) return false;
        job = j;
        ctx = c;
        want = need;
        pending.store(workers, .release);
        _ = gen.fetchAdd(1, .acq_rel);
        wakeAll(&gen);
        j(c);
        while (true) {
            const p = pending.load(.acquire);
            if (p == 0) break;
            waitWhile(&pending, p);
        }
        return true;
    }
    fn cpuCount() usize {
        if (cpus == 0) cpus = std.Thread.getCpuCount() catch 1;
        return cpus;
    }
};

/// Corre `f` sobre cada tramo, repartiendo los tramos entre núcleos (cada
/// hilo toma el siguiente libre). `f` es de cálculo puro (codegen/nogil.zig):
/// corre sin el GIL. Cada resultado va a su casilla, en orden de tramo.
fn __zy_par_chunks_run(comptime Ch: type, comptime R: type, chunks: []const Ch, out: []R, comptime C: type, c: *const C, comptime f: fn (Ch, *const C) R) void {
    const n = chunks.len;
    if (n == 0) return;
    const nt = @min(@min(__ZyParPool.cpuCount(), n), 64);
    if (nt <= 1 or (comptime __zy_is_wasm)) {
        for (chunks, 0..) |ch, i| out[i] = f(ch, c);
        return;
    }
    const Sh = struct {
        chunks: []const Ch,
        out: []R,
        c: *const C,
        next: std.atomic.Value(usize),
        fn work(sh: *@This()) void {
            const was = __zy_nogil;
            __zy_nogil = true;
            defer __zy_nogil = was;
            while (true) {
                const i = sh.next.fetchAdd(1, .monotonic);
                if (i >= sh.chunks.len) break;
                sh.out[i] = f(sh.chunks[i], sh.c);
            }
        }
    };
    var sh: Sh = .{ .chunks = chunks, .out = out, .c = c, .next = .init(0) };
    _ = __zy_nogil_active.fetchAdd(1, .monotonic);
    defer _ = __zy_nogil_active.fetchSub(1, .monotonic);
    const W = struct {
        fn go(p: *anyopaque) void {
            Sh.work(@ptrCast(@alignCast(p)));
        }
    };
    if (!__ZyParPool.run(nt, W.go, &sh)) Sh.work(&sh);
}

/// `__zy_par_chunks_run` for tranches that may raise: the first exception
/// stops the tranches not yet begun and is raised by the caller's thread
/// once the others end (an exception is per thread: `__zy_exc`).
fn __zy_par_chunks_run_try(comptime Ch: type, comptime R: type, chunks: []const Ch, out: []R, comptime C: type, c: *const C, comptime f: fn (Ch, *const C) __zy_RErr!R) __zy_RErr!void {
    const n = chunks.len;
    if (n == 0) return;
    const nt = @min(@min(__ZyParPool.cpuCount(), n), 64);
    if (nt <= 1 or (comptime __zy_is_wasm)) {
        for (chunks, 0..) |ch, i| out[i] = try f(ch, c);
        return;
    }
    const Sh = struct {
        chunks: []const Ch,
        out: []R,
        c: *const C,
        next: std.atomic.Value(usize),
        failed: std.atomic.Value(bool) = .init(false),
        err: __zy_RErr = undefined,
        exc: ZyExc = undefined,
        fn work(sh: *@This()) void {
            const was = __zy_nogil;
            __zy_nogil = true;
            defer __zy_nogil = was;
            while (true) {
                const i = sh.next.fetchAdd(1, .monotonic);
                if (i >= sh.chunks.len) break;
                sh.out[i] = f(sh.chunks[i], sh.c) catch |e| {
                    if (sh.failed.cmpxchgStrong(false, true, .acq_rel, .acquire) == null) {
                        sh.err = e;
                        sh.exc = __zy_exc;
                    }
                    sh.next.store(sh.chunks.len, .monotonic);
                    break;
                };
            }
        }
    };
    var sh: Sh = .{ .chunks = chunks, .out = out, .c = c, .next = .init(0) };
    {
        _ = __zy_nogil_active.fetchAdd(1, .monotonic);
        defer _ = __zy_nogil_active.fetchSub(1, .monotonic);
        const W = struct {
            fn go(p: *anyopaque) void {
                Sh.work(@ptrCast(@alignCast(p)));
            }
        };
        if (!__ZyParPool.run(nt, W.go, &sh)) Sh.work(&sh);
    }
    if (sh.failed.load(.acquire)) {
        __zy_exc = sh.exc;
        return sh.err;
    }
}

const __ZyThreadArg = struct { id: usize, go: *const fn (*anyopaque) void, ctx: *anyopaque };

fn __zy_thread_body_nogil(a: __ZyThreadArg) void {
    __zy_nogil = true;
    _ = __zy_thread_enter(a.id);
    a.go(a.ctx);
    std.mem.doNotOptimizeAway(&a);
    // `done` lo lee `is_alive` con el GIL: se escribe con él.
    __zy_gil.lock();
    __zy_threads_tab.items[a.id].done = true;
    __zy_gil.unlock();
    _ = __zy_nogil_active.fetchSub(1, .release);
}

fn __zy_thread_body(a: __ZyThreadArg) void {
    // Todo código Zython corre con el GIL en la mano.
    __zy_gil.lock();
    // La base de su pila para el recolector: este marco entero (con `a`,
    // que guarda los argumentos del hilo) queda por debajo.
    __zy_trec_register(@frameAddress() + 2 * @sizeOf(usize));
    _ = __zy_thread_enter(a.id);
    a.go(a.ctx);
    std.mem.doNotOptimizeAway(&a);
    __zy_threads_tab.items[a.id].done = true;
    __zy_trec_unregister();
    __zy_gil.unlock();
}

fn __zy_thread_start(t: __ZyThread) void {
    __zy_thread_start_try(t) catch __zy_unhandled();
}
fn __zy_thread_start_try(t: __ZyThread) __zy_RErr!void {
    // Un compartimento: se prepara su fibra; corre cuando el principal
    // espera (`join`) o cuando otro le cede el turno.
    if (t.fiber) {
        // A fiber runs on this same system thread.
        t.ident.store(@intCast(__zy_self_id()), .release);
        if (comptime __zy_wasm_fused) {
            __ZyWasmComp.add(t.go, t.ctx, t.id);
        } else {
            __ZyFiber.spawn(t.go, t.ctx, t.id);
        }
        return;
    }
    if (t.main or t.started) return __zy_raise(__ZY_RUNTIME_ERROR, "threads can only be started once");
    t.started = true;
    // El objeto del hilo principal lo hace él, antes que otro hilo.
    _ = __zy_threading_main_thread();
    if (comptime !__zy_threads) {
        const prev = __zy_thread_enter(t.id);
        t.go(t.ctx);
        __zy_cur_thread = prev;
        __zy_threads_tab.items[t.id].done = true;
        return;
    }
    // El hilo principal se registra al lanzar el primero: desde entonces
    // otro hilo puede recoger y tiene que ver su pila.
    if (__zy_trec == null) __zy_trec_register(__ZyGc.stack_base);
    const arg = __ZyThreadArg{ .id = t.id, .go = t.go, .ctx = t.ctx };
    // Se cuenta antes de lanzarlo, con el GIL en la mano: ninguna
    // recolección puede empezar entre medias.
    // En WebAssembly todos con GIL (el asignador de allí es de un hilo).
    const nogil = t.nogil and !__zy_is_wasm;
    if (nogil) _ = __zy_nogil_active.fetchAdd(1, .acq_rel);
    const h = __ZyOsThread.spawn(arg, nogil) catch {
        if (nogil) _ = __zy_nogil_active.fetchSub(1, .release);
        // No thread to be had (no memory for its stack, or a thread limit):
        // raise CPython's RuntimeError with the thread not started. Running
        // the body inline instead would hang if it waits for another thread.
        t.started = false;
        return __zy_raise(__ZY_RUNTIME_ERROR, "can't start new thread");
    };
    __zy_threads_tab.items[t.id].handle = h;
}

/// Un hilo del sistema. En Windows se crea con `CreateThread` y su
/// contexto vive en el montón de C hasta el `join` (el `std.Thread` de
/// esta versión de Zig soltaba su contexto antes de que el hilo lo leyera
/// a veces, bajo Wine); en el resto, `std.Thread`.
const __ZyOsThread = struct {
    th: if (__zy_is_windows) *anyopaque else if (__zy_is_wasm) void else std.Thread,
    ctx: if (__zy_is_windows) *__ZyWinThreadCtx else if (__zy_is_wasm) *__ZyWasmMt.Ctx else void,

    fn spawn(arg: __ZyThreadArg, nogil: bool) !__ZyOsThread {
        // WebAssembly con hilos: un Worker del anfitrión (siempre con GIL).
        if (comptime __zy_is_wasm) {
            if (comptime __zy_wasm_mt) return .{ .th = {}, .ctx = try __ZyWasmMt.spawn(arg) } else return error.SystemResources;
        }
        if (comptime __zy_is_windows) {
            const c = try std.heap.c_allocator.create(__ZyWinThreadCtx);
            c.* = .{ .arg = arg, .nogil = nogil };
            const h = __ZyWinThreadCtx.CreateThread(null, 16 << 20, __ZyWinThreadCtx.entry, c, 0, null) orelse {
                std.heap.c_allocator.destroy(c);
                return error.SystemResources;
            };
            return .{ .th = h, .ctx = c };
        }
        const th = if (nogil) try std.Thread.spawn(.{}, __zy_thread_body_nogil, .{arg}) else try std.Thread.spawn(.{}, __zy_thread_body, .{arg});
        return .{ .th = th, .ctx = {} };
    }

    fn join(self: __ZyOsThread) void {
        if (comptime __zy_is_wasm) {
            if (comptime __zy_wasm_mt) __ZyWasmMt.join(self.ctx);
            return;
        }
        if (comptime __zy_is_windows) {
            _ = __ZyWinThreadCtx.WaitForSingleObject(self.th, 0xFFFFFFFF);
            _ = __ZyWinThreadCtx.CloseHandle(self.th);
            std.heap.c_allocator.destroy(self.ctx);
            return;
        }
        self.th.join();
    }
};
/// Un hilo auxiliar del runtime (lectores de `subprocess`, bucles
/// paralelos). En Windows con `CreateThread` y una espera infinita de
/// verdad: el `join` de `std.Thread` de esta versión de Zig pasa un plazo
/// "infinito" que Wine da por vencido al instante, y soltaba el contexto
/// con el hilo aún vivo. El contexto lo libera el propio hilo al copiarlo.
const __ZyAuxThread = struct {
    h: if (__zy_is_windows) *anyopaque else std.Thread,

    fn spawn(comptime f: anytype, args: anytype) !__ZyAuxThread {
        if (comptime __zy_is_windows) {
            const Box = struct {
                a: @TypeOf(args),
                fn entry(p: ?*anyopaque) callconv(.winapi) u32 {
                    const b: *@This() = @ptrCast(@alignCast(p.?));
                    const a = b.a;
                    std.heap.c_allocator.destroy(b);
                    _ = @call(.auto, f, a);
                    return 0;
                }
            };
            const b = try std.heap.c_allocator.create(Box);
            b.* = .{ .a = args };
            const h = __ZyWinThreadCtx.CreateThread(null, 16 << 20, Box.entry, b, 0, null) orelse {
                std.heap.c_allocator.destroy(b);
                return error.SystemResources;
            };
            return .{ .h = h };
        }
        return .{ .h = try std.Thread.spawn(.{}, f, args) };
    }

    fn join(self: __ZyAuxThread) void {
        if (comptime __zy_is_windows) {
            _ = __ZyWinThreadCtx.WaitForSingleObject(self.h, 0xFFFFFFFF);
            _ = __ZyWinThreadCtx.CloseHandle(self.h);
        } else self.h.join();
    }

    fn detach(self: __ZyAuxThread) void {
        if (comptime __zy_is_windows) {
            _ = __ZyWinThreadCtx.CloseHandle(self.h);
        } else self.h.detach();
    }
};

const __zy_is_windows = @import("builtin").os.tag == .windows;
const __ZyWinThreadCtx = struct {
    arg: __ZyThreadArg,
    nogil: bool,
    extern "kernel32" fn CreateThread(attr: ?*anyopaque, stack: usize, start: *const fn (?*anyopaque) callconv(.winapi) u32, param: ?*anyopaque, flags: u32, id: ?*u32) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn WaitForSingleObject(h: *anyopaque, ms: u32) callconv(.winapi) u32;
    extern "kernel32" fn CloseHandle(h: *anyopaque) callconv(.winapi) c_int;
    fn entry(p: ?*anyopaque) callconv(.winapi) u32 {
        const c: *__ZyWinThreadCtx = @ptrCast(@alignCast(p.?));
        if (c.nogil) __zy_thread_body_nogil(c.arg) else __zy_thread_body(c.arg);
        return 0;
    }
};

fn __zy_thread_join(t: __ZyThread) void {
    __zy_thread_join_try(t) catch __zy_unhandled();
}
/// `t.join(timeout=None)`: with a timeout, waits at most that long (the
/// thread may still be running after; `is_alive()` tells).
fn __zy_thread_join_opt_try(t: __ZyThread, timeout: anytype) __zy_RErr!void {
    const wait_ns = __zy_timeout_ns(timeout) orelse return __zy_thread_join_try(t);
    if (t.main or __zy_cur_thread == t) return __zy_raise(__ZY_RUNTIME_ERROR, "cannot join current thread");
    if (__zy_threads_tab.items[t.id].fiber) return __zy_thread_join_try(t);
    if (!t.started) return __zy_raise(__ZY_RUNTIME_ERROR, "cannot join thread before it is started");
    if (__zy_threads_tab.items[t.id].handle == null) return;
    const deadline = __zy_now_ns(true) + wait_ns;
    while (!@atomicLoad(bool, &__zy_threads_tab.items[t.id].done, .acquire)) {
        if (__zy_now_ns(true) >= deadline) return;
        __zy_gil_begin_blocking();
        __zy_sleep_raw(0.0005);
        __zy_gil_end_blocking();
    }
    return __zy_thread_join_try(t);
}
fn __zy_thread_join_opt(t: __ZyThread, timeout: anytype) void {
    __zy_thread_join_opt_try(t, timeout) catch __zy_unhandled();
}
fn __zy_thread_join_try(t: __ZyThread) __zy_RErr!void {
    if (t.main or __zy_cur_thread == t) return __zy_raise(__ZY_RUNTIME_ERROR, "cannot join current thread");
    if (__zy_threads_tab.items[t.id].fiber) {
        // En WebAssembly los corre el entorno al volver de `_start`.
        if (comptime !__zy_wasm_fused) __ZyFiber.runUntil(t.id);
        return;
    }
    if (!t.started) return __zy_raise(__ZY_RUNTIME_ERROR, "cannot join thread before it is started");
    const slot = &__zy_threads_tab.items[t.id];
    const h = slot.handle orelse return;
    slot.handle = null;
    // Esperar es bloquear: hay que soltar el GIL o el hilo esperado no
    // podría avanzar nunca.
    __zy_gil_begin_blocking();
    h.join();
    __zy_gil_end_blocking();
}

fn __zy_thread_is_alive(t: __ZyThread) bool {
    if (t.main) return true;
    const slot = &__zy_threads_tab.items[t.id];
    return slot.handle != null and !slot.done;
}

/// Un candado explícito. Con GIL sigue haciendo falta: protege una
/// **sección** de varias operaciones, que el GIL no hace atómica porque lo
/// suelta en los puntos de cesión.
const __ZyLock = struct {
    m: *__ZyMutex,
    depth: *u32,
    owner: *usize,
    reentrant: bool = false,
};

fn __zy_threading_Lock() __ZyLock {
    return __zy_lock_new(false);
}
fn __zy_threading_RLock() __ZyLock {
    return __zy_lock_new(true);
}
fn __zy_lock_new(reentrant: bool) __ZyLock {
    const a = __zy_coll_alloc();
    const m = a.create(__ZyMutex) catch @panic("MemoryError");
    m.* = .{};
    const d = a.create(u32) catch @panic("MemoryError");
    d.* = 0;
    const o = a.create(usize) catch @panic("MemoryError");
    o.* = 0;
    return .{ .m = m, .depth = d, .owner = o, .reentrant = reentrant };
}

fn __zy_self_id() usize {
    if (comptime !__zy_threads) return 1;
    if (comptime __zy_wasm_mt) return __ZyWasmMt.me() + 1;
    return @as(usize, std.Thread.getCurrentId()) +% 1;
}

fn __zy_lock_acquire(l: __ZyLock) bool {
    if (comptime !__zy_threads) {
        l.depth.* += 1;
        return true;
    }
    const me = __zy_self_id();
    if (l.reentrant and l.owner.* == me and l.depth.* > 0) {
        l.depth.* += 1;
        return true;
    }
    __zy_gil_begin_blocking();
    l.m.lock();
    __zy_gil_end_blocking();
    l.owner.* = me;
    l.depth.* = 1;
    return true;
}

fn __zy_lock_release(l: __ZyLock) void {
    if (l.depth.* == 0) return;
    l.depth.* -= 1;
    if (l.depth.* != 0) return;
    l.owner.* = 0;
    if (comptime __zy_threads) l.m.unlock();
}

fn __zy_lock_locked(l: __ZyLock) bool { return l.depth.* > 0; }

/// `lock._at_fork_reinit()`: unlocked again, as a new lock (in the child of
/// a fork, where the thread that held it is gone).
fn __zy_lock_at_fork_reinit(l: __ZyLock) void {
    l.m.* = .{};
    l.depth.* = 0;
    l.owner.* = 0;
}

/// `lock.acquire(blocking=True, timeout=-1)`: without blocking, one try;
/// with a timeout, tries until it runs out (without the GIL meanwhile).
fn __zy_lock_acquire_opt(l: __ZyLock, blocking: anytype, timeout: anytype) bool {
    const block = __zy_truthy(blocking);
    const secs = __zy_lock_secs(timeout);
    if (block and secs < 0) return __zy_lock_acquire(l);
    const me = __zy_self_id();
    if (l.reentrant and l.owner.* == me and l.depth.* > 0) {
        l.depth.* += 1;
        return true;
    }
    if (comptime !__zy_threads) {
        if (l.depth.* > 0) return false;
        l.depth.* = 1;
        return true;
    }
    const deadline = __zy_now_ns(true) + @as(i64, @intFromFloat(@max(secs, 0) * 1e9));
    while (true) {
        if (l.m.state.cmpxchgStrong(0, 1, .acquire, .monotonic) == null) {
            l.owner.* = me;
            l.depth.* = 1;
            return true;
        }
        if (!block or __zy_now_ns(true) >= deadline) return false;
        __zy_gil_begin_blocking();
        __zy_sleep_raw(0.0001);
        __zy_gil_end_blocking();
    }
}
/// A timeout in seconds, of whatever numeric type it comes in.
fn __zy_lock_secs(x: anytype) f64 {
    const T = @TypeOf(x);
    if (comptime T == ZyInt) return @floatFromInt(x.small());
    if (comptime T == ZyAny) return if (x == .none) -1 else x.asF64();
    if (comptime T == bool) return if (x) 1 else 0;
    if (comptime @typeInfo(T) == .optional) return if (x) |v| __zy_lock_secs(v) else -1;
    if (comptime @typeInfo(T) == .float or @typeInfo(T) == .comptime_float) return @floatCast(x);
    if (comptime @typeInfo(T) == .int or @typeInfo(T) == .comptime_int) return @floatFromInt(x);
    return -1;
}
/// What `Condition` asks of its lock (CPython's RLock has the same): held
/// by this thread (a plain Lock: held at all), released whatever its depth,
/// and taken again to that depth.
fn __zy_lock_is_owned(l: __ZyLock) bool {
    if (l.reentrant) return l.depth.* > 0 and l.owner.* == __zy_self_id();
    return l.depth.* > 0;
}
fn __zy_lock_release_save(l: __ZyLock) ZyInt {
    const d = l.depth.*;
    if (d == 0) return ZyInt.fromI64(0);
    l.depth.* = 1;
    __zy_lock_release(l);
    return ZyInt.fromI64(d);
}
fn __zy_lock_acquire_restore(l: __ZyLock, state: anytype) void {
    _ = __zy_lock_acquire(l);
    const d: i64 = if (comptime @TypeOf(state) == ZyInt) state.small() else if (comptime @TypeOf(state) == ZyAny) state.asI64() else @intCast(state);
    if (d > 1) l.depth.* = @intCast(d);
}

/// Un semáforo, un evento y una barrera, sobre el mismo patrón: esperar
/// **siempre** suelta el GIL, o el hilo que tendría que despertarnos no
/// podría correr.
const __ZySemaphore = struct {
    m: *__ZyMutex,
    c: *__ZyCond,
    n: *i64,
    /// A BoundedSemaphore's initial value (null: a Semaphore).
    bound: ?i64 = null,
};
/// `Semaphore(value=1)`.
fn __zy_threading_Semaphore_try(value: i64) __zy_RErr!__ZySemaphore {
    if (value < 0) return __zy_raise(__ZY_VALUE_ERROR, "semaphore initial value must be >= 0");
    const a = __zy_coll_alloc();
    const m = a.create(__ZyMutex) catch @panic("MemoryError");
    m.* = .{};
    const c = a.create(__ZyCond) catch @panic("MemoryError");
    c.* = .{};
    const n = a.create(i64) catch @panic("MemoryError");
    n.* = value;
    return .{ .m = m, .c = c, .n = n };
}
fn __zy_threading_Semaphore(value: i64) __ZySemaphore {
    return __zy_threading_Semaphore_try(value) catch __zy_unhandled();
}
/// `BoundedSemaphore(value=1)`: releasing past its initial value is a
/// ValueError.
fn __zy_threading_BoundedSemaphore_try(value: i64) __zy_RErr!__ZySemaphore {
    var s = try __zy_threading_Semaphore_try(value);
    s.bound = value;
    return s;
}
fn __zy_threading_BoundedSemaphore(value: i64) __ZySemaphore {
    return __zy_threading_BoundedSemaphore_try(value) catch __zy_unhandled();
}
/// `with sem:`.
fn __zy_sem_acquire(s: __ZySemaphore) bool {
    __zy_gil_begin_blocking();
    s.m.lock();
    while (s.n.* <= 0) s.c.wait(s.m);
    s.n.* -= 1;
    s.m.unlock();
    __zy_gil_end_blocking();
    return true;
}
/// `sem.acquire(blocking=True, timeout=None)`: whether it got it.
fn __zy_sem_acquire_opt_try(s: __ZySemaphore, blocking: anytype, timeout: anytype) __zy_RErr!bool {
    const block = __zy_truthy(blocking);
    const wait_ns = try __zy_timeout_ns_try(timeout);
    if (!block and wait_ns != null) return __zy_raise(__ZY_VALUE_ERROR, "can't specify timeout for non-blocking acquire");
    if (block and wait_ns == null) return __zy_sem_acquire(s);
    const deadline = __zy_now_ns(true) + (wait_ns orelse 0);
    __zy_gil_begin_blocking();
    defer __zy_gil_end_blocking();
    while (true) {
        s.m.lock();
        if (s.n.* > 0) {
            s.n.* -= 1;
            s.m.unlock();
            return true;
        }
        s.m.unlock();
        if (!block or __zy_now_ns(true) >= deadline) return false;
        __zy_sleep_raw(0.0005);
    }
}
fn __zy_sem_acquire_opt(s: __ZySemaphore, blocking: anytype, timeout: anytype) bool {
    return __zy_sem_acquire_opt_try(s, blocking, timeout) catch __zy_unhandled();
}
/// `sem.release(n=1)`.
fn __zy_sem_release_n_try(s: __ZySemaphore, n: i64) __zy_RErr!void {
    if (n < 1) return __zy_raise(__ZY_VALUE_ERROR, "n must be one or more");
    s.m.lock();
    if (s.bound) |b| if (s.n.* + n > b) {
        s.m.unlock();
        return __zy_raise(__ZY_VALUE_ERROR, "Semaphore released too many times");
    };
    s.n.* += n;
    s.m.unlock();
    s.c.broadcast();
}
fn __zy_sem_release_n(s: __ZySemaphore, n: i64) void {
    __zy_sem_release_n_try(s, n) catch __zy_unhandled();
}
/// The end of `with sem:`.
fn __zy_sem_release(s: __ZySemaphore) void {
    __zy_sem_release_n(s, 1);
}

const __ZyEvent = struct {
    m: *__ZyMutex,
    c: *__ZyCond,
    flag: *bool,
};
fn __zy_threading_Event() __ZyEvent {
    const a = __zy_coll_alloc();
    const m = a.create(__ZyMutex) catch @panic("MemoryError");
    m.* = .{};
    const c = a.create(__ZyCond) catch @panic("MemoryError");
    c.* = .{};
    const f = a.create(bool) catch @panic("MemoryError");
    f.* = false;
    return .{ .m = m, .c = c, .flag = f };
}
fn __zy_event_set(e: __ZyEvent) void {
    e.m.lock();
    e.flag.* = true;
    e.m.unlock();
    e.c.broadcast();
}
fn __zy_event_clear(e: __ZyEvent) void {
    e.m.lock();
    e.flag.* = false;
    e.m.unlock();
}
fn __zy_event_is_set(e: __ZyEvent) bool { return e.flag.*; }
/// `e.wait(timeout=None)`: the flag when it returns (False: the timeout ran
/// out first).
fn __zy_event_wait(e: __ZyEvent, timeout: anytype) bool {
    const wait_ns = __zy_timeout_ns(timeout);
    __zy_gil_begin_blocking();
    defer __zy_gil_end_blocking();
    e.m.lock();
    defer e.m.unlock();
    const deadline = __zy_now_ns(true) + (wait_ns orelse 0);
    while (!e.flag.*) {
        if (wait_ns == null) {
            e.c.wait(e.m);
            continue;
        }
        if (__zy_now_ns(true) >= deadline) return false;
        e.m.unlock();
        __zy_sleep_raw(0.0005);
        e.m.lock();
    }
    return true;
}

const __ZyBarrier = struct {
    m: *__ZyMutex,
    c: *__ZyCond,
    parties: i64,
    count: *i64,
    gen: *u64,
};
fn __zy_threading_Barrier_try(parties: i64) __zy_RErr!__ZyBarrier {
    if (parties < 1) return __zy_raise(__ZY_VALUE_ERROR, "parties must be >= 1");
    const a = __zy_coll_alloc();
    const m = a.create(__ZyMutex) catch @panic("MemoryError");
    m.* = .{};
    const c = a.create(__ZyCond) catch @panic("MemoryError");
    c.* = .{};
    const n = a.create(i64) catch @panic("MemoryError");
    n.* = 0;
    const g = a.create(u64) catch @panic("MemoryError");
    g.* = 0;
    return .{ .m = m, .c = c, .parties = parties, .count = n, .gen = g };
}
fn __zy_threading_Barrier(parties: i64) __ZyBarrier {
    return __zy_threading_Barrier_try(parties) catch __zy_unhandled();
}
fn __zy_barrier_wait(b: __ZyBarrier) ZyInt {
    __zy_gil_begin_blocking();
    b.m.lock();
    const my_gen = b.gen.*;
    b.count.* += 1;
    const idx = b.parties - b.count.*;
    if (b.count.* >= b.parties) {
        b.count.* = 0;
        b.gen.* +%= 1;
        b.m.unlock();
        b.c.broadcast();
    } else {
        while (b.gen.* == my_gen) b.c.wait(b.m);
        b.m.unlock();
    }
    __zy_gil_end_blocking();
    return ZyInt.fromI64(idx);
}

/// Lock-free single-producer single-consumer power-of-two ring buffer
/// (MIT, adapted from spsc-queue). Used ONLY for in-process `queue.Queue`
/// when the compiler proves single-producer single-consumer access (never
/// for `multiprocessing` or fusion channels).
const __ZySpscRing = struct {
    const cache_line = 64;
    buf: []ZyAny,
    mask: usize,
    logical_cap: usize,
    write_idx: std.atomic.Value(usize) align(cache_line) = std.atomic.Value(usize).init(0),
    cached_read: usize = 0,
    read_idx: std.atomic.Value(usize) align(cache_line) = std.atomic.Value(usize).init(0),
    cached_write: usize = 0,
    waiters: std.atomic.Value(i32) align(cache_line) = std.atomic.Value(i32).init(0),

    fn create(maxsize: i64) *__ZySpscRing {
        const a = __zy_coll_alloc();
        const logical: usize = if (maxsize > 0) @intCast(maxsize) else 4096;
        var cap: usize = 16;
        while (cap < logical) cap <<= 1;
        const r = a.create(__ZySpscRing) catch @panic("MemoryError");
        const buf = a.alloc(ZyAny, cap) catch @panic("MemoryError");
        @memset(buf, ZyAny.fromNone());
        r.* = .{ .buf = buf, .mask = cap - 1, .logical_cap = logical };
        return r;
    }

    inline fn count(self: *__ZySpscRing) usize {
        const w = self.write_idx.load(.acquire);
        const rd = self.read_idx.load(.acquire);
        return w -% rd;
    }

    fn tryPush(self: *__ZySpscRing, item: ZyAny) bool {
        const w = self.write_idx.load(.monotonic);
        if (w -% self.cached_read >= self.logical_cap) {
            self.cached_read = self.read_idx.load(.acquire);
            if (w -% self.cached_read >= self.logical_cap) return false;
        }
        self.buf[w & self.mask] = item;
        self.write_idx.store(w +% 1, .release);
        return true;
    }

    fn tryPop(self: *__ZySpscRing) ?ZyAny {
        const rd = self.read_idx.load(.monotonic);
        if (rd == self.cached_write) {
            self.cached_write = self.write_idx.load(.acquire);
            if (rd == self.cached_write) return null;
        }
        const v = self.buf[rd & self.mask];
        self.buf[rd & self.mask] = ZyAny.fromNone();
        self.read_idx.store(rd +% 1, .release);
        return v;
    }
};

/// `queue.Queue`: una cola con espera. Los elementos son dinámicos, que es
/// lo que permite meter cualquier cosa sin decidir el tipo por adelantado,
/// igual que en Python.
const __ZyQueue = struct {
    m: *__ZyMutex,
    c: *__ZyCond,
    items: *std.ArrayList(ZyAny),
    head: *usize,
    /// At most this many items (0 or less: no limit).
    maxsize: i64 = 0,
    /// Items put and not yet marked done (`task_done`, `join`).
    unfinished: *isize,
    /// Non-null when proven single-producer single-consumer in-process.
    spsc: ?*__ZySpscRing = null,
};
/// `queue.Queue(maxsize=0)`.
fn __zy_queue_Queue(maxsize: i64) __ZyQueue {
    const a = __zy_coll_alloc();
    const m = a.create(__ZyMutex) catch @panic("MemoryError");
    m.* = .{};
    const c = a.create(__ZyCond) catch @panic("MemoryError");
    c.* = .{};
    const it = a.create(std.ArrayList(ZyAny)) catch @panic("MemoryError");
    it.* = .empty;
    const h = a.create(usize) catch @panic("MemoryError");
    h.* = 0;
    const u = a.create(isize) catch @panic("MemoryError");
    u.* = 0;
    return .{ .m = m, .c = c, .items = it, .head = h, .maxsize = maxsize, .unfinished = u, .spsc = null };
}
/// Lock-free SPSC-specialized `queue.Queue(maxsize)` emitted when the compiler
/// proves a single producer and single consumer inside the process.
fn __zy_queue_Queue_spsc(maxsize: i64) __ZyQueue {
    var q = __zy_queue_Queue(maxsize);
    if (maxsize > 0 and maxsize <= 1 << 20) q.spsc = __ZySpscRing.create(maxsize);
    return q;
}
/// `queue.SimpleQueue()`: no limit.
fn __zy_queue_SimpleQueue() __ZyQueue {
    return __zy_queue_Queue(0);
}
/// `q.put(item, block=True, timeout=None)`: when the queue is full, waits
/// (`block`) up to `timeout` seconds, then `queue.Full`.
fn __zy_queue_put_try(q: __ZyQueue, v: anytype, block: anytype, timeout: anytype) __zy_RErr!void {
    const wait_ns = if (__zy_truthy(block)) try __zy_timeout_ns_try(timeout) else 0;
    const deadline = __zy_now_ns(true) + (wait_ns orelse 0);
    if (q.spsc) |ring| {
        const item = ZyAny.from(v);
        var blocking = false;
        defer if (blocking) __zy_gil_end_blocking();
        while (true) {
            if (ring.tryPush(item)) {
                _ = @atomicRmw(isize, q.unfinished, .Add, 1, .acq_rel);
                if (ring.waiters.load(.seq_cst) > 0) {
                    q.m.lock();
                    q.m.unlock();
                    q.c.signal();
                }
                return;
            }
            if (!__zy_truthy(block) or (wait_ns != null and __zy_now_ns(true) >= deadline)) return __zy_raise(__ZY_QUEUE_FULL, "");
            if (!blocking) {
                __zy_gil_begin_blocking();
                blocking = true;
            }
            std.Thread.yield() catch {};
        }
    }
    var blocking = false;
    defer if (blocking) __zy_gil_end_blocking();
    while (true) {
        q.m.lock();
        if (q.maxsize <= 0 or @as(i64, @intCast(q.items.items.len - q.head.*)) < q.maxsize) {
            q.items.append(__zy_coll_alloc(), ZyAny.from(v)) catch @panic("MemoryError");
            q.unfinished.* += 1;
            q.m.unlock();
            q.c.signal();
            return;
        }
        q.m.unlock();
        if (!__zy_truthy(block) or (wait_ns != null and __zy_now_ns(true) >= deadline)) return __zy_raise(__ZY_QUEUE_FULL, "");
        if (!blocking) {
            __zy_gil_begin_blocking();
            blocking = true;
        }
        __zy_sleep_raw(0.0005);
    }
}
fn __zy_queue_put(q: __ZyQueue, v: anytype, block: anytype, timeout: anytype) void {
    __zy_queue_put_try(q, v, block, timeout) catch __zy_unhandled();
}
fn __zy_queue_put_nowait_try(q: __ZyQueue, v: anytype) __zy_RErr!void {
    return __zy_queue_put_try(q, v, false, null);
}
fn __zy_queue_put_nowait(q: __ZyQueue, v: anytype) void {
    __zy_queue_put_nowait_try(q, v) catch __zy_unhandled();
}
/// Segundos de `timeout` (None: sin límite), como nanosegundos.
fn __zy_timeout_ns(t: anytype) ?i64 {
    const T = @TypeOf(t);
    if (T == @TypeOf(null)) return null;
    if (comptime @typeInfo(T) == .optional) return if (t) |v| __zy_timeout_ns(v) else null;
    if (comptime T == ZyAny) return if (t == .none) null else __zy_timeout_ns(t.asF64());
    // (A value that is no number, in a branch of a dispatcher that never
    // runs for it: as a dynamic one.)
    if (comptime T != ZyInt and @typeInfo(T) != .int and @typeInfo(T) != .comptime_int and @typeInfo(T) != .bool and
        @typeInfo(T) != .float and @typeInfo(T) != .comptime_float) return __zy_timeout_ns(ZyAny.from(t));
    const secs: f64 = if (T == ZyInt) t.toF64() else switch (@typeInfo(T)) {
        .int, .comptime_int => @floatFromInt(t),
        .bool => if (t) 1.0 else 0.0,
        else => @floatCast(t),
    };
    return @intFromFloat(@max(secs, 0.0) * 1e9);
}
/// The same where CPython takes no negative one (`queue`, `Semaphore`).
/// A timeout that is no number (what a call by name may pass, `q.get(k, {})`):
/// Python's TypeError, comparing it with 0.
fn __zy_timeout_ns_try(t: anytype) __zy_RErr!?i64 {
    const T = @TypeOf(t);
    const number = comptime switch (@typeInfo(T)) {
        .null, .optional, .int, .comptime_int, .float, .comptime_float, .bool => true,
        else => T == ZyInt or T == ZyAny,
    };
    if (comptime !number) return __zy_timeout_ns_try(ZyAny.from(t));
    if (comptime T == ZyAny) if (t != .none and !t.isNumeric() and !(t == .obj and t.obj.vt.value != null))
        return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'<' not supported between instances of '{s}' and 'int'", .{__zy_type_repr_name(t.pyType())}) catch "TypeError");
    if (comptime @TypeOf(t) != @TypeOf(null)) {
        if (__zy_timeout_ns(t) != null and __zy_lock_secs(t) < 0) return __zy_raise(__ZY_VALUE_ERROR, "'timeout' must be a non-negative number");
    }
    return __zy_timeout_ns(t);
}
/// `q.get(block=True, timeout=None)`: sin nada que sacar y sin esperar
/// (o pasado el plazo), `queue.Empty`, como Python.
fn __zy_queue_get_try(q: __ZyQueue, block: anytype, timeout: anytype) __zy_RErr!ZyAny {
    // (Without waiting, Python does not look at the timeout.)
    const wait_ns = if (__zy_truthy(block)) try __zy_timeout_ns_try(timeout) else null;
    const deadline: ?i64 = if (wait_ns) |w| __zy_now_ns(true) + w else null;
    if (q.spsc) |ring| {
        if (ring.tryPop()) |v| return v;
        if (!__zy_truthy(block)) return __zy_raise(__ZY_QUEUE_EMPTY, "");
        _ = ring.waiters.fetchAdd(1, .seq_cst);
        defer _ = ring.waiters.fetchSub(1, .seq_cst);
        if (ring.tryPop()) |v| return v;
        __zy_gil_begin_blocking();
        defer __zy_gil_end_blocking();
        q.m.lock();
        while (true) {
            if (ring.tryPop()) |v| {
                q.m.unlock();
                return v;
            }
            const expired = if (deadline) |d| __zy_now_ns(true) >= d else false;
            if (expired) {
                q.m.unlock();
                return __zy_raise(__ZY_QUEUE_EMPTY, "");
            }
            if (deadline == null) {
                q.c.wait(q.m);
            } else {
                q.m.unlock();
                std.Thread.yield() catch {};
                q.m.lock();
            }
        }
    }
    __zy_gil_begin_blocking();
    q.m.lock();
    while (q.head.* >= q.items.items.len) {
        const expired = if (deadline) |d| __zy_now_ns(true) >= d else false;
        if (!__zy_truthy(block) or expired) {
            q.m.unlock();
            __zy_gil_end_blocking();
            return __zy_raise(__ZY_QUEUE_EMPTY, "");
        }
        if (deadline == null) {
            q.c.wait(q.m);
        } else {
            // Con plazo: mirar de vez en cuando (la condición no sabe de plazos).
            q.m.unlock();
            std.Thread.yield() catch {};
            q.m.lock();
        }
    }
    const v = q.items.items[q.head.*];
    q.head.* += 1;
    q.m.unlock();
    __zy_gil_end_blocking();
    return v;
}
fn __zy_queue_get(q: __ZyQueue, block: anytype, timeout: anytype) ZyAny {
    return __zy_queue_get_try(q, block, timeout) catch __zy_unhandled();
}
fn __zy_queue_get_nowait_try(q: __ZyQueue) __zy_RErr!ZyAny {
    return __zy_queue_get_try(q, false, null);
}
fn __zy_queue_get_nowait(q: __ZyQueue) ZyAny {
    return __zy_queue_get_try(q, false, null) catch __zy_unhandled();
}
fn __zy_queue_qsize(q: __ZyQueue) ZyInt {
    if (q.spsc) |ring| return ZyInt.fromI64(@intCast(ring.count()));
    q.m.lock();
    defer q.m.unlock();
    return ZyInt.fromI64(@intCast(q.items.items.len - q.head.*));
}
fn __zy_threading_active_count() ZyInt {
    var n: i64 = 1; // el hilo principal
    for (__zy_threads_tab.items) |s| {
        if (s.handle != null and !s.done) n += 1;
    }
    return ZyInt.fromI64(n);
}
fn __zy_threading_get_ident() ZyInt {
    return ZyInt.fromI64(@intCast(__zy_self_id()));
}

/// `q.full()`: as many items as `maxsize` (never, with no limit).
fn __zy_queue_full(q: __ZyQueue) bool {
    if (q.spsc) |ring| return q.maxsize > 0 and @as(i64, @intCast(ring.count())) >= q.maxsize;
    q.m.lock();
    defer q.m.unlock();
    return q.maxsize > 0 and @as(i64, @intCast(q.items.items.len - q.head.*)) >= q.maxsize;
}
/// `q.maxsize`.
fn __zy_queue_maxsize(q: __ZyQueue) ZyInt {
    return ZyInt.fromI64(q.maxsize);
}
/// `q.task_done()`: one item put is done; more than were put is a
/// ValueError.
fn __zy_queue_task_done_try(q: __ZyQueue) __zy_RErr!void {
    if (q.spsc != null) {
        const prev = @atomicRmw(isize, q.unfinished, .Sub, 1, .acq_rel);
        if (prev <= 0) {
            _ = @atomicRmw(isize, q.unfinished, .Add, 1, .acq_rel);
            return __zy_raise(__ZY_VALUE_ERROR, "task_done() called too many times");
        }
        return;
    }
    q.m.lock();
    defer q.m.unlock();
    if (q.unfinished.* <= 0) return __zy_raise(__ZY_VALUE_ERROR, "task_done() called too many times");
    q.unfinished.* -= 1;
}
fn __zy_queue_task_done(q: __ZyQueue) void {
    __zy_queue_task_done_try(q) catch __zy_unhandled();
}
/// `q.join()`: until every item put is marked done.
fn __zy_queue_join(q: __ZyQueue) void {
    var blocking = false;
    defer if (blocking) __zy_gil_end_blocking();
    while (true) {
        const left = if (q.spsc != null) @atomicLoad(isize, q.unfinished, .acquire) else blk: {
            q.m.lock();
            const l = q.unfinished.*;
            q.m.unlock();
            break :blk l;
        };
        if (left <= 0) return;
        if (!blocking) {
            __zy_gil_begin_blocking();
            blocking = true;
        }
        __zy_sleep_raw(0.0005);
    }
}
fn __zy_queue_empty(q: __ZyQueue) bool {
    if (q.spsc) |ring| return ring.count() == 0;
    q.m.lock();
    defer q.m.unlock();
    return q.head.* >= q.items.items.len;
}

