// ---- asyncio sobre fibras (rt_async.zig) ----
//
// Se pega en el programa generado (ver codegen/mod.zig). Cada tarea de
// asyncio es una fibra con su propia pila (el mismo cambio de contexto que
// los compartimentos de la fusión, rt_fusion.zig): `await corrutina()` es una
// llamada normal dentro de la tarea, y solo `asyncio.sleep` y la espera de
// otras tareas (`gather`) ceden el turno al bucle de eventos. Sin montón de
// marcos por cada `await` ni máquina de estados: una corrutina cuesta lo que
// una llamada.
//
// El bucle es el de Python: una cola FIFO de tareas listas y temporizadores
// ordenados por plazo (a igual plazo, por orden de creación).

const __ZyAio = struct {
    const STACK: usize = 1 << 20; // se reserva, no se ocupa

    const Task = struct {
        ctx: __ZyFiber.Ctx = .{},
        stack: []u8 = &.{},
        trec: *__ZyTRec,
        go: *const fn (*anyopaque) __zy_RErr!void,
        arg: *anyopaque,
        done: bool = false,
        started: bool = false,
        /// Falló con una excepción (queda en `exc`).
        failed: bool = false,
        exc: ZyExc = .{},
        /// La tarea que espera a esta (`gather`), y cuántas le faltan.
        waiter: ?*Task = null,
        pending: usize = 0,
        /// Está en la cola de listas (no se encola dos veces: la espera con
        /// plazo de `wait_for` puede despertarla por dos lados).
        queued: bool = false,
        /// Abandonada por `wait_for` al vencer el plazo: no vuelve a correr.
        cancelled: bool = false,
        /// `task.cancel()`: en su próximo punto de espera recibe
        /// `CancelledError` (o termina cancelada, si el programa no la captura).
        cancel_req: bool = false,
        /// Terminó con `CancelledError` (`task.cancelled()`).
        was_cancelled: bool = false,
        /// La lista de espera en la que está (una cola, un evento, un candado).
        waiting_on: ?*__ZyAioWaiters = null,
        /// `Task-<n>` (o el nombre que le dieron).
        number: u64 = 0,
        name: ?[]const u8 = null,
        depth: usize = 0,
        frames: [64]__ZyFrame = undefined,
    };
    const Timer = struct { at: i64, seq: u64, t: *Task };

    var ready: std.ArrayList(*Task) = .empty;
    var ready_head: usize = 0;
    var timers: std.ArrayList(Timer) = .empty;
    var seq: u64 = 0;
    var dead: std.ArrayList(*Task) = .empty;
    var task_count: u64 = 0;
    var current: ?*Task = null;
    var starting: ?*Task = null;
    var loop_ctx: __ZyFiber.Ctx = .{};
    var loop_trec: ?*__ZyTRec = null;
    var loop_depth: usize = 0;
    var loop_frames: [64]__ZyFrame = undefined;

    fn A() std.mem.Allocator {
        return std.heap.c_allocator;
    }

    fn spawn(go: *const fn (*anyopaque) __zy_RErr!void, arg: *anyopaque) *Task {
        if (loop_trec == null) {
            if (__zy_trec == null) __zy_trec_register(__ZyGc.stack_base);
            loop_trec = __zy_trec;
        }
        const t = A().create(Task) catch @panic("MemoryError");
        const stack = A().alignedAlloc(u8, .@"16", STACK) catch @panic("MemoryError");
        const top = (@intFromPtr(stack.ptr) + stack.len) & ~@as(usize, 15);
        const r = __ZyGc.side.create(__ZyTRec) catch @panic("MemoryError");
        r.* = .{ .base = top, .sp = top, .exc_lo = @intFromPtr(&__zy_exc), .exc_hi = @intFromPtr(&__zy_exc) + @sizeOf(ZyExc) };
        __zy_trecs.append(__ZyGc.side, r) catch @panic("MemoryError");
        task_count += 1;
        t.* = .{ .trec = r, .go = go, .arg = arg, .stack = stack, .number = task_count };
        t.ctx.sp = __ZyFiber.prepare(stack, @intFromPtr(&entry));
        wake(t);
        return t;
    }

    /// A la cola de listas (una vez; nunca una tarea abandonada).
    fn wake(t: *Task) void {
        if (t.queued or t.cancelled or t.done) return;
        t.queued = true;
        ready.append(A(), t) catch @panic("MemoryError");
    }

    fn entry() callconv(.c) noreturn {
        const t = starting.?;
        starting = null;
        // Cancelled before it ran: it ends at once, cancelled.
        if (t.cancel_req) {
            t.failed = true;
            t.exc = .{ .type_id = __ZY_AIO_CANCELLED };
        } else t.go(t.arg) catch {
            t.failed = true;
            t.exc = __zy_exc;
        };
        finish(t);
        unreachable;
    }

    /// The end of a task: whoever waits for it can go on.
    fn finish(t: *Task) void {
        if (t.failed and t.exc.type_id == __ZY_AIO_CANCELLED) t.was_cancelled = true;
        t.done = true;
        if (t.waiter) |w| {
            w.pending -= 1;
            if (w.pending == 0) wake(w);
        }
        dead.append(A(), t) catch @panic("MemoryError");
        toLoop();
    }

    /// After a wait: whether the task was cancelled meanwhile (the request
    /// is taken: it raises once).
    fn resumed() bool {
        const me = current orelse return false;
        if (!me.cancel_req) return false;
        me.cancel_req = false;
        return true;
    }

    /// `task.cancel()`: false if it already ended. A task waiting somewhere
    /// leaves it and runs, to receive the `CancelledError`.
    fn cancelTask(t: *Task) bool {
        if (t.done or t.cancelled) return false;
        t.cancel_req = true;
        if (current == t) return true;
        if (t.waiting_on) |w| {
            for (w.list.items, 0..) |x, i| if (x == t) {
                _ = w.list.orderedRemove(i);
                break;
            };
            t.waiting_on = null;
        }
        var i: usize = 0;
        while (i < timers.items.len) {
            if (timers.items[i].t == t) _ = timers.orderedRemove(i) else i += 1;
        }
        i = 0;
        while (i < io.items.len) {
            if (io.items[i].t == t) _ = io.orderedRemove(i) else i += 1;
        }
        wake(t);
        return true;
    }

    /// A cancelled wait in code that does not catch `CancelledError` (the
    /// program has no `except` for it): the task ends there, cancelled.
    fn endCancelled() noreturn {
        const me = current.?;
        me.failed = true;
        me.exc = .{ .type_id = __ZY_AIO_CANCELLED };
        finish(me);
        unreachable;
    }

    /// Guardar el estado del que sale (registros y pila para el recolector,
    /// marcos de la traza) y entrar en el otro (null: el bucle).
    fn switchTo(to: ?*Task) void {
        __zy_gil_park();
        const from = current;
        const from_ctx: *__ZyFiber.Ctx = if (from) |f| &f.ctx else &loop_ctx;
        if (from) |f| {
            f.depth = @min(__zy_depth, 64);
            @memcpy(f.frames[0..f.depth], __zy_frames[0..f.depth]);
        } else {
            loop_depth = @min(__zy_depth, 64);
            @memcpy(loop_frames[0..loop_depth], __zy_frames[0..loop_depth]);
        }
        const to_ctx: *__ZyFiber.Ctx = if (to) |t| &t.ctx else &loop_ctx;
        if (to) |t| {
            if (!t.started) {
                t.started = true;
                starting = t;
            }
            __zy_depth = t.depth;
            @memcpy(__zy_frames[0..t.depth], t.frames[0..t.depth]);
            __zy_trec = t.trec;
        } else {
            __zy_depth = loop_depth;
            @memcpy(__zy_frames[0..loop_depth], loop_frames[0..loop_depth]);
            __zy_trec = loop_trec;
        }
        current = to;
        __ZyFiber.__zy_fiber_switch(from_ctx, to_ctx);
    }

    fn toLoop() void {
        switchTo(null);
    }

    /// Libera las pilas de las tareas terminadas (desde el bucle: nadie corre
    /// en ellas).
    fn reap() void {
        for (dead.items) |t| {
            for (__zy_trecs.items, 0..) |x, i| {
                if (x == t.trec) {
                    _ = __zy_trecs.swapRemove(i);
                    break;
                }
            }
            A().free(t.stack);
            t.stack = &.{};
        }
        dead.clearRetainingCapacity();
    }

    /// Los temporizadores vencidos pasan a la cola de listas, por plazo.
    fn fireTimers(now: i64) void {
        while (true) {
            var best: ?usize = null;
            for (timers.items, 0..) |tm, i| {
                if (tm.at > now) continue;
                if (best == null or tm.at < timers.items[best.?].at or
                    (tm.at == timers.items[best.?].at and tm.seq < timers.items[best.?].seq)) best = i;
            }
            const b = best orelse return;
            wake(timers.items[b].t);
            _ = timers.orderedRemove(b);
        }
    }

    // ── Esperas de E/S (streams): un descriptor y lo que se espera de él ──
    const IoWait = struct { fd: c_int, ev: i16, t: *Task };
    var io: std.ArrayList(IoWait) = .empty;
    var since_poll: u32 = 0;
    const io_ok = !__zy_is_wasm;

    /// Despierta las tareas cuyo descriptor está listo. `ms`: cuánto esperar
    /// como mucho (-1: sin límite).
    fn pollIo(ms: c_int) void {
        if (comptime !io_ok) return;
        // Las abandonadas por `wait_for` no se vigilan.
        var k: usize = 0;
        for (io.items) |w| if (!w.t.cancelled) {
            io.items[k] = w;
            k += 1;
        };
        io.shrinkRetainingCapacity(k);
        if (io.items.len == 0) return;
        const fds = A().alloc(__ZyPollFd, io.items.len) catch @panic("MemoryError");
        defer A().free(fds);
        for (io.items, fds) |w, *f| f.* = .{ .fd = w.fd, .events = w.ev, .revents = 0 };
        if (__zy_aio_poll(fds, ms) <= 0) return;
        k = 0;
        for (io.items, fds) |w, f| {
            if (f.revents != 0) {
                wake(w.t);
            } else {
                io.items[k] = w;
                k += 1;
            }
        }
        io.shrinkRetainingCapacity(k);
    }

    /// Esperar a que `fd` pueda leerse (POLLIN) o escribirse (POLLOUT).
    fn waitFd(fd: c_int, ev: i16) void {
        if (comptime !io_ok) return;
        const me = current orelse {
            // Fuera del bucle: esperar aquí mismo.
            var f = [1]__ZyPollFd{.{ .fd = fd, .events = ev, .revents = 0 }};
            _ = __zy_aio_poll(&f, -1);
            return;
        };
        io.append(A(), .{ .fd = fd, .ev = ev, .t = me }) catch @panic("MemoryError");
        toLoop();
    }

    /// El bucle de eventos: hasta que `main` termine.
    fn runLoop(first: *Task) void {
        while (!first.done) {
            fireTimers(__zy_now_ns(true));
            if (ready_head < ready.items.len) {
                // Con tareas listas, mirar la E/S de vez en cuando igualmente.
                since_poll += 1;
                if (io.items.len > 0 and since_poll >= 64) {
                    since_poll = 0;
                    pollIo(0);
                }
                const t = ready.items[ready_head];
                ready_head += 1;
                if (ready_head == ready.items.len) {
                    ready.clearRetainingCapacity();
                    ready_head = 0;
                }
                t.queued = false;
                if (t.cancelled) continue;
                switchTo(t);
                reap();
                continue;
            }
            if (timers.items.len == 0 and io.items.len == 0) {
                __zy_write_stderr("asyncio: every task is waiting and none can wake the others (deadlock)\n");
                { __zy_stdout_flush(); std.process.exit(1); }
            }
            var wait: i64 = -1;
            if (timers.items.len > 0) {
                var next = timers.items[0].at;
                for (timers.items) |tm| next = @min(next, tm.at);
                wait = @max(0, next - __zy_now_ns(true));
            }
            if (io.items.len > 0) {
                since_poll = 0;
                // En milisegundos, redondeando hacia arriba.
                pollIo(if (wait < 0) -1 else @intCast(@min(@divFloor(wait + 999_999, 1_000_000), std.math.maxInt(c_int))));
            } else if (wait > 0) __zy_sleep_raw(@as(f64, @floatFromInt(wait)) / 1e9);
        }
    }

    /// `await asyncio.sleep(d)`: la tarea vuelve a la cola cuando vence.
    /// true: la cancelaron mientras dormía.
    fn sleep(d: f64) bool {
        const t = current orelse {
            __zy_sleep_raw(d);
            return false;
        };
        if (d <= 0) {
            wake(t);
        } else {
            const at = __zy_now_ns(true) + @as(i64, @intFromFloat(d * 1e9));
            seq += 1;
            timers.append(A(), .{ .at = at, .seq = seq, .t = t }) catch @panic("MemoryError");
        }
        toLoop();
        return resumed();
    }
};

/// Una corrutina por lanzar: su función (que escribe el resultado en su
/// contexto) y el contexto.
const __ZyAioJob = struct { go: *const fn (*anyopaque) __zy_RErr!void, arg: *anyopaque };
fn __zy_aio_job(p: anytype) __ZyAioJob {
    return .{ .go = @TypeOf(p.*).go, .arg = @ptrCast(p) };
}

/// `asyncio.run(corrutina)`: la lanza como tarea y corre el bucle hasta que
/// termine. Devuelve true si terminó con una excepción (queda en `__zy_exc`).
fn __zy_aio_run(j: __ZyAioJob) bool {
    if (comptime !__ZyFiber.supported) {
        j.go(j.arg) catch return true;
        return false;
    }
    const t = __ZyAio.spawn(j.go, j.arg);
    defer __ZyAio.A().destroy(t);
    __ZyAio.runLoop(t);
    if (t.failed) {
        __zy_exc = t.exc;
        return true;
    }
    return false;
}

/// `await asyncio.gather(a(), b(), ...)`: lanza una tarea por corrutina y
/// espera a todas. Si alguna falló, la primera excepción (en el orden de
/// los argumentos) queda en `__zy_exc` y devuelve true.
fn __zy_aio_gather(jobs: []const __ZyAioJob) bool {
    if (comptime !__ZyFiber.supported) {
        for (jobs) |j| j.go(j.arg) catch return true;
        return false;
    }
    const me = __ZyAio.current orelse {
        // Fuera del bucle (o sin fibras): una detrás de otra.
        for (jobs) |j| j.go(j.arg) catch return true;
        return false;
    };
    const tasks = __ZyAio.A().alloc(*__ZyAio.Task, jobs.len) catch @panic("MemoryError");
    defer __ZyAio.A().free(tasks);
    for (jobs, 0..) |j, i| {
        const t = __ZyAio.spawn(j.go, j.arg);
        t.waiter = me;
        tasks[i] = t;
    }
    me.pending = jobs.len;
    if (jobs.len > 0) __ZyAio.toLoop();
    // Cancelled while waiting: so are the ones still running (they are left
    // to end on their own), and this one raises `CancelledError`.
    if (__ZyAio.resumed()) {
        for (tasks) |t| {
            t.waiter = null;
            _ = __ZyAio.cancelTask(t);
        }
        me.pending = 0;
        __zy_exc = .{ .type_id = __ZY_AIO_CANCELLED };
        return true;
    }
    var failed = false;
    for (tasks) |t| {
        if (t.failed and !failed) {
            __zy_exc = t.exc;
            failed = true;
        }
        __ZyAio.A().destroy(t);
    }
    return failed;
}

// ── Corrutinas y tareas como valores ─────────────────────────────────
//
// `c = f(x)` sin `await`: el contexto (los argumentos ya evaluados y el
// hueco del resultado) va al montón, y la corrutina es su tarea por lanzar.
// `await c` la ejecuta aquí mismo; `asyncio.gather(*cs)` lanza una tarea por
// cada una; `asyncio.create_task(c)` la lanza ya y da la tarea.

fn __ZyCoro(comptime T: type) type {
    return struct {
        pub const __zy_pytype = "coroutine";
        job: __ZyAioJob,
        out: *T,
    };
}
fn __ZyTask(comptime T: type) type {
    return struct {
        pub const __zy_pytype = "Task";
        pub const __zy_typename = "<class '_asyncio.Task'>";
        t: ?*__ZyAio.Task = null,
        out: *T,
        done_now: bool = false,
        failed_now: bool = false,
        exc: ZyExc = .{},
    };
}
fn __zy_aio_new(v: anytype) *@TypeOf(v) {
    const p = __ZyAio.A().create(@TypeOf(v)) catch @panic("MemoryError");
    p.* = v;
    return p;
}
fn __ZyCoroRes(comptime C: type) type {
    return @typeInfo(@FieldType(C, "out")).pointer.child;
}

/// `await c` de una corrutina guardada: corre en la tarea actual.
fn __zy_coro_await(c: anytype) __zy_RErr!__ZyCoroRes(@TypeOf(c)) {
    try c.job.go(c.job.arg);
    return c.out.*;
}

/// `asyncio.create_task(c)`: la corrutina pasa a la cola de listas.
fn __zy_asyncio_create_task(c: anytype) *__ZyTask(__ZyCoroRes(@TypeOf(c))) {
    const h = __zy_aio_new(__ZyTask(__ZyCoroRes(@TypeOf(c))){ .out = c.out });
    if (comptime !__ZyFiber.supported) {
        // Sin fibras: se ejecuta en el acto.
        c.job.go(c.job.arg) catch {
            h.failed_now = true;
            h.exc = __zy_exc;
        };
        h.done_now = true;
        return h;
    }
    h.t = __ZyAio.spawn(c.job.go, c.job.arg);
    return h;
}

/// `await tarea`: espera a que termine (si no terminó ya).
/// `await x` with `x` of no fixed type: a task's or a coroutine's result
/// (what it raised goes on); anything else, CPython's TypeError.
fn __zy_dyn_await_try(v: ZyAny) __zy_RErr!ZyAny {
    if (v == .obj) if (v.obj.vt.await_fn) |f| return f(v.obj.ptr);
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object can't be awaited", .{v.pyType()}) catch "object can't be awaited");
}
fn __zy_task_await(h: anytype) __zy_RErr!@typeInfo(@FieldType(@TypeOf(h.*), "out")).pointer.child {
    if (h.t) |t| {
        if (!t.done) {
            const me = __ZyAio.current orelse @panic("RuntimeError: await on a task outside the asyncio event loop");
            t.waiter = me;
            me.pending = 1;
            __ZyAio.toLoop();
            // Cancelled while waiting (the awaited task too, as in CPython).
            if (__ZyAio.resumed()) {
                t.waiter = null;
                me.pending = 0;
                _ = __ZyAio.cancelTask(t);
                return __zy_raise(__ZY_AIO_CANCELLED, "");
            }
        }
        if (t.failed) {
            __zy_exc = t.exc;
            return error.ZyRaise;
        }
    } else if (h.failed_now) {
        __zy_exc = h.exc;
        return error.ZyRaise;
    }
    return h.out.*;
}

/// Wait for these tasks (`gather` over tasks). true: this task was cancelled
/// meanwhile (so are those still running; `CancelledError` is in `__zy_exc`).
fn __zy_aio_await_all(ts: []const ?*__ZyAio.Task) bool {
    const me = (if (comptime __ZyFiber.supported) __ZyAio.current else null) orelse return false;
    var pending: usize = 0;
    for (ts) |mt| if (mt) |t| if (!t.done) {
        t.waiter = me;
        pending += 1;
    };
    me.pending = pending;
    if (pending > 0) __ZyAio.toLoop();
    if (__ZyAio.resumed()) {
        for (ts) |mt| if (mt) |t| if (!t.done) {
            t.waiter = null;
            _ = __ZyAio.cancelTask(t);
        };
        me.pending = 0;
        __zy_exc = .{ .type_id = __ZY_AIO_CANCELLED };
        return true;
    }
    return false;
}
/// An exception a task ended with, as a value (`return_exceptions=True`).
fn __zy_exc_as_value(e: ZyExc) ZyAny {
    const saved = __zy_exc;
    defer __zy_exc = saved;
    __zy_exc = e;
    return ZyAny.from(__zy_exc_val());
}
/// `gather(*xs)` with `xs` tasks or coroutines (each made a task): their
/// results in `out`, in order. true: it raises (`__zy_exc`).
fn __zy_aio_gather_list(xs: anytype, out: anytype, ret_exc: bool) bool {
    const items = xs.items.items;
    const E = @typeInfo(@TypeOf(items)).pointer.child;
    const H = if (comptime @typeInfo(E) == .pointer) E else @TypeOf(__zy_asyncio_create_task(@as(E, undefined)));
    const hs = __ZyAio.A().alloc(H, items.len) catch @panic("MemoryError");
    defer __ZyAio.A().free(hs);
    const ts = __ZyAio.A().alloc(?*__ZyAio.Task, items.len) catch @panic("MemoryError");
    defer __ZyAio.A().free(ts);
    for (items, 0..) |x, i| {
        hs[i] = if (comptime @typeInfo(E) == .pointer) x else __zy_asyncio_create_task(x);
        ts[i] = hs[i].t;
    }
    if (__zy_aio_await_all(ts)) return true;
    const O = @typeInfo(@TypeOf(out.items.items)).pointer.child;
    for (hs) |h| {
        if (__zy_task_end(h)) |e| {
            if (!ret_exc) {
                __zy_exc = e;
                return true;
            }
            out.append(__zy_conv_as(O, __zy_exc_as_value(e)));
        } else out.append(__zy_conv_as(O, h.out.*));
    }
    return false;
}

// ── Los métodos de una tarea (`asyncio.Task`) ───────────────────────

fn __ZyTaskRes(comptime H: type) type {
    return @typeInfo(@FieldType(@typeInfo(H).pointer.child, "out")).pointer.child;
}
/// `task.cancel(msg=None)`: false if it already ended.
fn __zy_task_cancel(h: anytype, msg: anytype) bool {
    _ = msg;
    if (h.t) |t| return __ZyAio.cancelTask(t);
    return false;
}
fn __zy_task_cancelled(h: anytype) bool {
    if (h.t) |t| return t.done and t.was_cancelled;
    return false;
}
fn __zy_task_done(h: anytype) bool {
    if (h.t) |t| return t.done;
    return h.done_now;
}
fn __zy_task_get_name(h: anytype) []const u8 {
    const t = h.t orelse return "Task-1";
    return t.name orelse (std.fmt.allocPrint(__zy_str_alloc(), "Task-{d}", .{t.number}) catch "Task");
}
fn __zy_task_set_name(h: anytype, v: anytype) void {
    if (h.t) |t| t.name = __zy_str(v);
}
/// What the task ended with: its exception (`failed`), or null.
fn __zy_task_end(h: anytype) ?ZyExc {
    if (h.t) |t| return if (t.failed) t.exc else null;
    return if (h.failed_now) h.exc else null;
}
/// `task.result()`: its value; its exception raised again; `CancelledError`
/// if it was cancelled; `InvalidStateError` while it runs.
fn __zy_task_result_try(h: anytype) __zy_RErr!__ZyTaskRes(@TypeOf(h)) {
    if (!__zy_task_done(h)) return __zy_raise(__ZY_AIO_INVALID_STATE, "Result is not set.");
    if (__zy_task_end(h)) |e| {
        __zy_exc = e;
        return error.ZyRaise;
    }
    return h.out.*;
}
fn __zy_task_result(h: anytype) __ZyTaskRes(@TypeOf(h)) {
    return __zy_task_result_try(h) catch __zy_unhandled();
}
/// `task.exception()`: the exception it ended with, or None.
fn __zy_task_exception_try(h: anytype) __zy_RErr!?__ZyExcVal {
    if (!__zy_task_done(h)) return __zy_raise(__ZY_AIO_INVALID_STATE, "Exception is not set.");
    const e = __zy_task_end(h) orelse return null;
    if (e.type_id == __ZY_AIO_CANCELLED) {
        __zy_exc = e;
        return error.ZyRaise;
    }
    const saved = __zy_exc;
    defer __zy_exc = saved;
    __zy_exc = e;
    return __zy_exc_val();
}
fn __zy_task_exception(h: anytype) ?__ZyExcVal {
    return __zy_task_exception_try(h) catch __zy_unhandled();
}

/// `await asyncio.gather(*cs)`: los resultados en `out`, en orden. true si
/// alguna falló (la primera excepción queda en `__zy_exc`).
fn __zy_aio_gather_coros(cs: anytype, out: anytype) bool {
    const items = cs.items.items;
    const jobs = __ZyAio.A().alloc(__ZyAioJob, items.len) catch @panic("MemoryError");
    defer __ZyAio.A().free(jobs);
    for (items, 0..) |c, i| jobs[i] = c.job;
    const failed = __zy_aio_gather(jobs);
    if (!failed) {
        for (items) |c| out.append(c.out.*);
    }
    return failed;
}

fn __zy_asyncio_sleep_try(d: f64, result: anytype) __zy_RErr!@TypeOf(result) {
    if (comptime !__ZyFiber.supported) {
        __zy_sleep_raw(d);
        return result;
    }
    if (__ZyAio.sleep(d)) return __zy_raise(__ZY_AIO_CANCELLED, "");
    return result;
}
fn __zy_asyncio_sleep(d: f64, result: anytype) @TypeOf(result) {
    if (comptime !__ZyFiber.supported) {
        __zy_sleep_raw(d);
        return result;
    }
    if (__ZyAio.sleep(d)) __ZyAio.endCancelled();
    return result;
}

// ── Plazos, colas y eventos ──────────────────────────────────────────

/// Tareas que esperan algo (un hueco en la cola, un valor, un evento), en
/// orden de llegada.
const __ZyAioWaiters = struct {
    list: std.ArrayList(*__ZyAio.Task) = .empty,

    /// true: the task was cancelled while it waited.
    fn wait(w: *__ZyAioWaiters) bool {
        const me = __ZyAio.current orelse {
            __zy_write_stderr("RuntimeError: an asyncio wait outside its event loop (nothing could wake it)\n");
            { __zy_stdout_flush(); std.process.exit(1); }
        };
        w.list.append(__ZyAio.A(), me) catch @panic("MemoryError");
        me.waiting_on = w;
        __ZyAio.toLoop();
        me.waiting_on = null;
        return __ZyAio.resumed();
    }
    fn wakeOne(w: *__ZyAioWaiters) void {
        while (w.list.items.len > 0) {
            const t = w.list.orderedRemove(0);
            if (t.cancelled) continue;
            __ZyAio.wake(t);
            return;
        }
    }
    fn wakeAll(w: *__ZyAioWaiters) void {
        for (w.list.items) |t| __ZyAio.wake(t);
        w.list.clearRetainingCapacity();
    }
};

/// `await asyncio.wait_for(corrutina, plazo)`: la corrutina corre como tarea
/// y esta espera a que termine o a que venza el plazo. Si vence, la tarea se
/// abandona (no vuelve a correr) y se lanza `TimeoutError`. true si terminó
/// con una excepción (queda en `__zy_exc`).
fn __zy_aio_wait_for(j: __ZyAioJob, timeout: ?f64) bool {
    const me = (if (comptime __ZyFiber.supported) __ZyAio.current else null) orelse {
        // Fuera del bucle: en el acto, sin plazo.
        j.go(j.arg) catch return true;
        return false;
    };
    const t = __ZyAio.spawn(j.go, j.arg);
    t.waiter = me;
    me.pending = 1;
    var tseq: u64 = 0;
    if (timeout) |d| {
        __ZyAio.seq += 1;
        tseq = __ZyAio.seq;
        const at = __zy_now_ns(true) + @as(i64, @intFromFloat(@max(d, 0.0) * 1e9));
        __ZyAio.timers.append(__ZyAio.A(), .{ .at = at, .seq = tseq, .t = me }) catch @panic("MemoryError");
    }
    __ZyAio.toLoop();
    // Cancelled while waiting: the inner task too, and `CancelledError`.
    if (__ZyAio.resumed()) {
        for (__ZyAio.timers.items, 0..) |tm, i| {
            if (tm.seq == tseq and tm.t == me) {
                _ = __ZyAio.timers.orderedRemove(i);
                break;
            }
        }
        t.waiter = null;
        me.pending = 0;
        _ = __ZyAio.cancelTask(t);
        __zy_exc = .{ .type_id = __ZY_AIO_CANCELLED };
        return true;
    }
    if (t.done) {
        // Terminó antes: su temporizador sobra.
        for (__ZyAio.timers.items, 0..) |tm, i| {
            if (tm.seq == tseq and tm.t == me) {
                _ = __ZyAio.timers.orderedRemove(i);
                break;
            }
        }
        defer __ZyAio.A().destroy(t);
        if (t.failed) {
            __zy_exc = t.exc;
            return true;
        }
        return false;
    }
    // Venció el plazo. La tarea no se libera: puede seguir apuntada en una
    // cola o un temporizador, que la saltan (`cancelled`); su pila sí.
    t.waiter = null;
    t.cancelled = true;
    me.pending = 0;
    __ZyAio.dead.append(__ZyAio.A(), t) catch @panic("MemoryError");
    __zy_raise(__ZY_TIMEOUT_ERROR, "") catch {};
    return true;
}

fn __zy_aio_timeout(t: anytype) ?f64 {
    const T = @TypeOf(t);
    if (T == @TypeOf(null)) return null;
    if (comptime @typeInfo(T) == .optional) return if (t) |v| __zy_aio_timeout(v) else null;
    if (T == ZyInt) return t.toF64();
    return switch (@typeInfo(T)) {
        .int, .comptime_int => @floatFromInt(t),
        else => @floatCast(t),
    };
}

const __ZyAioQueueS = struct {
    items: std.ArrayList(ZyAny) = .empty,
    head: usize = 0,
    maxsize: usize = 0,
    /// `Queue` (first in, first out), `LifoQueue` or `PriorityQueue` (the
    /// smallest first, kept as `heapq` keeps a heap: the same order).
    kind: enum { fifo, lifo, priority } = .fifo,
    unfinished: usize = 0,
    getters: __ZyAioWaiters = .{},
    putters: __ZyAioWaiters = .{},
    joiners: __ZyAioWaiters = .{},

    fn size(q: *const __ZyAioQueueS) usize {
        return q.items.items.len - q.head;
    }
    fn full(q: *const __ZyAioQueueS) bool {
        return q.maxsize > 0 and q.size() >= q.maxsize;
    }
    fn push(q: *__ZyAioQueueS, v: ZyAny) void {
        q.items.append(__zy_coll_alloc(), v) catch @panic("MemoryError");
        if (q.kind == .priority) siftDown(q.items.items, 0, q.items.items.len - 1);
        q.unfinished += 1;
        q.getters.wakeOne();
    }
    // `heapq`'s `_siftdown` and `_siftup`, as CPython writes them.
    fn siftDown(h: []ZyAny, start: usize, pos0: usize) void {
        var pos = pos0;
        const item = h[pos];
        while (pos > start) {
            const parent = (pos - 1) >> 1;
            if (item.order(h[parent]) < 0) {
                h[pos] = h[parent];
                pos = parent;
                continue;
            }
            break;
        }
        h[pos] = item;
    }
    fn siftUp(h: []ZyAny, pos0: usize) void {
        var pos = pos0;
        const end = h.len;
        const start = pos;
        const item = h[pos];
        var child = 2 * pos + 1;
        while (child < end) {
            const right = child + 1;
            if (right < end and !(h[child].order(h[right]) < 0)) child = right;
            h[pos] = h[child];
            pos = child;
            child = 2 * pos + 1;
        }
        h[pos] = item;
        siftDown(h, start, pos);
    }
    fn pop(q: *__ZyAioQueueS) ZyAny {
        if (q.kind == .lifo) {
            const v = q.items.pop().?;
            q.putters.wakeOne();
            return v;
        }
        if (q.kind == .priority) {
            const last = q.items.pop().?;
            var v = last;
            if (q.items.items.len > 0) {
                v = q.items.items[0];
                q.items.items[0] = last;
                siftUp(q.items.items, 0);
            }
            q.putters.wakeOne();
            return v;
        }
        const v = q.items.items[q.head];
        q.head += 1;
        // Lo ya sacado se descarta de vez en cuando (no en cada `get`).
        if (q.head >= 64 and q.head * 2 >= q.items.items.len) {
            const rest = q.items.items.len - q.head;
            std.mem.copyForwards(ZyAny, q.items.items[0..rest], q.items.items[q.head..]);
            q.items.shrinkRetainingCapacity(rest);
            q.head = 0;
        }
        q.putters.wakeOne();
        return v;
    }
};
const __ZyAioQueue = struct { p: *__ZyAioQueueS };

fn __zy_asyncio_Queue(maxsize: i64) __ZyAioQueue {
    const p = __zy_coll_alloc().create(__ZyAioQueueS) catch @panic("MemoryError");
    p.* = .{ .maxsize = @intCast(@max(maxsize, 0)) };
    return .{ .p = p };
}
fn __zy_asyncio_LifoQueue(maxsize: i64) __ZyAioQueue {
    const q = __zy_asyncio_Queue(maxsize);
    q.p.kind = .lifo;
    return q;
}
fn __zy_asyncio_PriorityQueue(maxsize: i64) __ZyAioQueue {
    const q = __zy_asyncio_Queue(maxsize);
    q.p.kind = .priority;
    return q;
}

/// `asyncio.Semaphore(value)` / `BoundedSemaphore(value)`, as CPython's:
/// `release` gives the unit to the first waiter at once (`value` drops when
/// it is woken), and a woken waiter counts as waiting until it runs.
const __ZyAioSemS = struct { value: i64, bound: ?i64 = null, waiters: __ZyAioWaiters = .{}, woken: usize = 0 };
const __ZyAioSem = struct {
    pub const __zy_pytype = "Semaphore";
    pub const __zy_typename = "<class 'asyncio.locks.Semaphore'>";
    p: *__ZyAioSemS,
};
fn __zy_asyncio_Semaphore_try(value: i64) __zy_RErr!__ZyAioSem {
    if (value < 0) return __zy_raise(__ZY_VALUE_ERROR, "Semaphore initial value must be >= 0");
    const p = __zy_coll_alloc().create(__ZyAioSemS) catch @panic("MemoryError");
    p.* = .{ .value = value };
    return .{ .p = p };
}
fn __zy_asyncio_Semaphore(value: i64) __ZyAioSem {
    return __zy_asyncio_Semaphore_try(value) catch __zy_unhandled();
}
fn __zy_asyncio_BoundedSemaphore_try(value: i64) __zy_RErr!__ZyAioSem {
    const s = try __zy_asyncio_Semaphore_try(value);
    s.p.bound = value;
    return s;
}
fn __zy_asyncio_BoundedSemaphore(value: i64) __ZyAioSem {
    return __zy_asyncio_BoundedSemaphore_try(value) catch __zy_unhandled();
}
/// The first waiter gets a unit (`_wake_up_next`). false: none waits.
fn __zy_aiosem_wake_next(s: __ZyAioSem) bool {
    if (s.p.waiters.list.items.len == 0) return false;
    s.p.value -= 1;
    s.p.woken += 1;
    s.p.waiters.wakeOne();
    return true;
}
/// true: cancelled while waiting.
fn __zy_aiosem_wait(s: __ZyAioSem) bool {
    if (!__zy_aiosem_locked(s)) {
        s.p.value -= 1;
        return false;
    }
    if (s.p.waiters.wait()) return true;
    s.p.woken -= 1;
    // Units freed meanwhile go to those still waiting.
    while (s.p.value > 0) if (!__zy_aiosem_wake_next(s)) break;
    return false;
}
fn __zy_aiosem_acquire_try(s: __ZyAioSem) __zy_RErr!bool {
    if (__zy_aiosem_wait(s)) return __zy_raise(__ZY_AIO_CANCELLED, "");
    return true;
}
fn __zy_aiosem_acquire(s: __ZyAioSem) bool {
    if (__zy_aiosem_wait(s)) __ZyAio.endCancelled();
    return true;
}
fn __zy_aiosem_release_try(s: __ZyAioSem) __zy_RErr!void {
    if (s.p.bound) |b| if (s.p.value >= b) return __zy_raise(__ZY_VALUE_ERROR, "BoundedSemaphore released too many times");
    s.p.value += 1;
    _ = __zy_aiosem_wake_next(s);
}
fn __zy_aiosem_release(s: __ZyAioSem) void {
    __zy_aiosem_release_try(s) catch __zy_unhandled();
}
/// `locked()`: no unit free, or tasks waiting for one (woken ones too, until
/// they run).
fn __zy_aiosem_locked(s: __ZyAioSem) bool {
    return s.p.value == 0 or s.p.waiters.list.items.len > 0 or s.p.woken > 0;
}
/// `await q.put(v)`: si está llena, espera un hueco.
fn __zy_aioq_put_try(q: __ZyAioQueue, v: anytype) __zy_RErr!void {
    while (q.p.full()) if (q.p.putters.wait()) return __zy_raise(__ZY_AIO_CANCELLED, "");
    q.p.push(ZyAny.from(v));
}
fn __zy_aioq_put(q: __ZyAioQueue, v: anytype) void {
    while (q.p.full()) if (q.p.putters.wait()) __ZyAio.endCancelled();
    q.p.push(ZyAny.from(v));
}
fn __zy_aioq_put_nowait_try(q: __ZyAioQueue, v: anytype) __zy_RErr!void {
    if (q.p.full()) return __zy_raise(__ZY_AIO_QUEUE_FULL, "");
    q.p.push(ZyAny.from(v));
}
fn __zy_aioq_put_nowait(q: __ZyAioQueue, v: anytype) void {
    __zy_aioq_put_nowait_try(q, v) catch __zy_unhandled();
}
/// `await q.get()`: si está vacía, espera un valor.
fn __zy_aioq_get_try(q: __ZyAioQueue) __zy_RErr!ZyAny {
    while (q.p.size() == 0) if (q.p.getters.wait()) return __zy_raise(__ZY_AIO_CANCELLED, "");
    return q.p.pop();
}
fn __zy_aioq_get(q: __ZyAioQueue) ZyAny {
    while (q.p.size() == 0) if (q.p.getters.wait()) __ZyAio.endCancelled();
    return q.p.pop();
}
fn __zy_aioq_get_nowait_try(q: __ZyAioQueue) __zy_RErr!ZyAny {
    if (q.p.size() == 0) return __zy_raise(__ZY_AIO_QUEUE_EMPTY, "");
    return q.p.pop();
}
fn __zy_aioq_get_nowait(q: __ZyAioQueue) ZyAny {
    return __zy_aioq_get_nowait_try(q) catch __zy_unhandled();
}
fn __zy_aioq_qsize(q: __ZyAioQueue) ZyInt {
    return ZyInt.fromI64(@intCast(q.p.size()));
}
fn __zy_aioq_empty(q: __ZyAioQueue) bool {
    return q.p.size() == 0;
}
fn __zy_aioq_full(q: __ZyAioQueue) bool {
    return q.p.full();
}
fn __zy_aioq_task_done(q: __ZyAioQueue) void {
    if (q.p.unfinished == 0) {
        __zy_write_stderr("ValueError: task_done() called too many times\n");
        { __zy_stdout_flush(); std.process.exit(1); }
    }
    q.p.unfinished -= 1;
    if (q.p.unfinished == 0) q.p.joiners.wakeAll();
}
/// `await q.join()`: hasta que cada valor puesto tenga su `task_done()`.
fn __zy_aioq_join_try(q: __ZyAioQueue) __zy_RErr!void {
    while (q.p.unfinished > 0) if (q.p.joiners.wait()) return __zy_raise(__ZY_AIO_CANCELLED, "");
}
fn __zy_aioq_join(q: __ZyAioQueue) void {
    while (q.p.unfinished > 0) if (q.p.joiners.wait()) __ZyAio.endCancelled();
}

const __ZyAioEventS = struct { flag: bool = false, waiters: __ZyAioWaiters = .{} };
const __ZyAioEvent = struct { p: *__ZyAioEventS };

fn __zy_asyncio_Event() __ZyAioEvent {
    const p = __zy_coll_alloc().create(__ZyAioEventS) catch @panic("MemoryError");
    p.* = .{};
    return .{ .p = p };
}
fn __zy_aioe_set(e: __ZyAioEvent) void {
    e.p.flag = true;
    e.p.waiters.wakeAll();
}
fn __zy_aioe_clear(e: __ZyAioEvent) void {
    e.p.flag = false;
}
fn __zy_aioe_is_set(e: __ZyAioEvent) bool {
    return e.p.flag;
}
/// `await e.wait()`: hasta que alguien haga `set()`. Da True, como Python.
fn __zy_aioe_wait_try(e: __ZyAioEvent) __zy_RErr!bool {
    if (!e.p.flag) if (e.p.waiters.wait()) return __zy_raise(__ZY_AIO_CANCELLED, "");
    return true;
}
fn __zy_aioe_wait(e: __ZyAioEvent) bool {
    if (!e.p.flag) if (e.p.waiters.wait()) __ZyAio.endCancelled();
    return true;
}

const __ZyAioLockS = struct { held: bool = false, waiters: __ZyAioWaiters = .{} };
const __ZyAioLock = struct { p: *__ZyAioLockS };

fn __zy_asyncio_Lock() __ZyAioLock {
    const p = __zy_coll_alloc().create(__ZyAioLockS) catch @panic("MemoryError");
    p.* = .{};
    return .{ .p = p };
}
/// `await lock.acquire()` / `async with lock`: waits while another task holds it.
fn __zy_aiol_acquire_try(l: __ZyAioLock) __zy_RErr!bool {
    while (l.p.held) if (l.p.waiters.wait()) return __zy_raise(__ZY_AIO_CANCELLED, "");
    l.p.held = true;
    return true;
}
fn __zy_aiol_acquire(l: __ZyAioLock) bool {
    while (l.p.held) if (l.p.waiters.wait()) __ZyAio.endCancelled();
    l.p.held = true;
    return true;
}
fn __zy_aiol_release_try(l: __ZyAioLock) __zy_RErr!void {
    if (!l.p.held) return __zy_raise(__ZY_RUNTIME_ERROR, "Lock is not acquired.");
    l.p.held = false;
    l.p.waiters.wakeOne();
}
fn __zy_aiol_release(l: __ZyAioLock) void {
    __zy_aiol_release_try(l) catch __zy_unhandled();
}
fn __zy_aiol_locked(l: __ZyAioLock) bool {
    return l.p.held;
}

// ── Streams: `open_connection` / `start_server` ─────────────────────
//
// Sockets del sistema en modo no bloqueante: una lectura o escritura que no
// puede seguir espera en el bucle (`__ZyAio.waitFd`) y deja correr a las
// demás tareas. En Windows con `ioctlsocket` y `WSAPoll`. En WASM (sin
// sockets del sistema) son bloqueantes.

const __ZY_POLLIN: i16 = 0x001;
const __ZY_POLLOUT: i16 = 0x004;

/// El `struct pollfd` de POSIX.
const __ZyPollFd = extern struct { fd: c_int, events: i16, revents: i16 };

/// `poll`; en Windows `WSAPoll`, cuyos bits de lectura y escritura son otros.
fn __zy_aio_poll(fds: []__ZyPollFd, ms: c_int) c_int {
    if (comptime !__zy_is_windows) return std.c.poll(@ptrCast(fds.ptr), @intCast(fds.len), ms);
    const ws = __ZyAio.A().alloc(__ZyWs.PollFd, fds.len) catch @panic("MemoryError");
    defer __ZyAio.A().free(ws);
    for (fds, ws) |f, *w| {
        var ev: i16 = 0;
        if (f.events & __ZY_POLLIN != 0) ev |= 0x0300; // POLLRDNORM | POLLRDBAND
        if (f.events & __ZY_POLLOUT != 0) ev |= 0x0010; // POLLWRNORM
        w.* = .{ .fd = __ZyWs.h(f.fd), .events = ev, .revents = 0 };
    }
    const r = __ZyWs.WSAPoll(ws.ptr, @intCast(ws.len), ms);
    for (fds, ws) |*f, w| f.revents = w.revents;
    return r;
}

fn __zy_aio_nonblock(fd: c_int) void {
    if (comptime !__ZyAio.io_ok) return;
    if (comptime __zy_is_windows) {
        var on: u32 = 1;
        _ = __ZyWs.ioctlsocket(__ZyWs.h(fd), @bitCast(@as(u32, 0x8004667E)), &on); // FIONBIO
        return;
    }
    const fl = std.c.fcntl(fd, std.c.F.GETFL);
    const nb: c_int = @bitCast(@as(u32, @bitCast(std.c.O{ .NONBLOCK = true })));
    _ = std.c.fcntl(fd, std.c.F.SETFL, fl | nb);
}
fn __zy_aio_again() bool {
    if (comptime !__ZyAio.io_ok) return false;
    if (comptime __zy_is_windows) {
        // WSAEWOULDBLOCK, WSAEINPROGRESS, WSAEALREADY, WSAEINTR.
        const e = __ZyWs.WSAGetLastError();
        return e == 10035 or e == 10036 or e == 10037 or e == 10004;
    }
    const e = __zy_c_errno();
    return e == @intFromEnum(std.c.E.AGAIN) or e == @intFromEnum(std.c.E.INPROGRESS) or e == @intFromEnum(std.c.E.INTR);
}
/// El error pendiente de un `connect` no bloqueante (0: conectado).
fn __zy_aio_so_error(fd: c_int) c_int {
    var e: c_int = 0;
    if (comptime __zy_is_windows) {
        var len: c_int = @sizeOf(c_int);
        _ = __ZyWs.getsockopt(__ZyWs.h(fd), 0xffff, 0x1007, @ptrCast(&e), &len); // SOL_SOCKET, SO_ERROR
        if (e != 0) __ZyWs.WSASetLastError(e);
        return e;
    }
    var len: std.c.socklen_t = @sizeOf(c_int);
    _ = std.c.getsockopt(fd, std.c.SOL.SOCKET, std.c.SO.ERROR, @ptrCast(&e), &len);
    if (e != 0) std.c._errno().* = e;
    return e;
}

const __ZyAioStreamS = struct {
    fd: c_int,
    rbuf: std.ArrayList(u8) = .empty,
    rpos: usize = 0,
    eof: bool = false,
    wbuf: std.ArrayList(u8) = .empty,
    closed: bool = false,

    fn avail(s: *const __ZyAioStreamS) []const u8 {
        return s.rbuf.items[s.rpos..];
    }
    /// Leer lo que haya (esperando si aún no hay nada). false: fin.
    fn fill(s: *__ZyAioStreamS) __zy_RErr!bool {
        if (s.eof) return false;
        if (s.rpos > 0 and s.rpos * 2 >= s.rbuf.items.len) {
            const rest = s.rbuf.items.len - s.rpos;
            std.mem.copyForwards(u8, s.rbuf.items[0..rest], s.rbuf.items[s.rpos..]);
            s.rbuf.shrinkRetainingCapacity(rest);
            s.rpos = 0;
        }
        while (true) {
            s.rbuf.ensureUnusedCapacity(__ZyAio.A(), 65536) catch @panic("MemoryError");
            const dst = s.rbuf.unusedCapacitySlice();
            const n = __zy_c_recv(s.fd, dst.ptr, dst.len, 0);
            if (n > 0) {
                s.rbuf.items.len += @intCast(n);
                return true;
            }
            if (n == 0) {
                s.eof = true;
                return false;
            }
            if (!__zy_aio_again()) return __zy_sock_err("recv");
            __ZyAio.waitFd(s.fd, __ZY_POLLIN);
        }
    }
    fn take(s: *__ZyAioStreamS, n: usize) ZyBytes {
        const out = __zy_str_alloc().dupe(u8, s.rbuf.items[s.rpos .. s.rpos + n]) catch @panic("MemoryError");
        s.rpos += n;
        return .{ .data = out };
    }
    /// Enviar lo pendiente sin esperar. true: no queda nada.
    fn flushSome(s: *__ZyAioStreamS) __zy_RErr!bool {
        var sent: usize = 0;
        defer {
            const rest = s.wbuf.items.len - sent;
            std.mem.copyForwards(u8, s.wbuf.items[0..rest], s.wbuf.items[sent..]);
            s.wbuf.shrinkRetainingCapacity(rest);
        }
        while (sent < s.wbuf.items.len) {
            // MSG_NOSIGNAL: un par cerrado es un error, no una señal.
            const flags: c_int = if (comptime __ZyAio.io_ok and @import("builtin").os.tag == .linux) 0x4000 else 0;
            const n = __zy_c_send(s.fd, s.wbuf.items.ptr + sent, s.wbuf.items.len - sent, flags);
            if (n > 0) {
                sent += @intCast(n);
                continue;
            }
            if (n < 0 and __zy_aio_again()) return false;
            return __zy_sock_err("send");
        }
        return true;
    }
    fn drain(s: *__ZyAioStreamS) __zy_RErr!void {
        while (!try s.flushSome()) __ZyAio.waitFd(s.fd, __ZY_POLLOUT);
    }
};
const __ZyAioReader = struct { p: *__ZyAioStreamS };
const __ZyAioWriter = struct { p: *__ZyAioStreamS };

fn __zy_aio_stream(fd: c_int) struct { __ZyAioReader, __ZyAioWriter } {
    const p = __ZyAio.A().create(__ZyAioStreamS) catch @panic("MemoryError");
    p.* = .{ .fd = fd };
    return .{ .{ .p = p }, .{ .p = p } };
}

/// El `(host, puerto)` como dirección: `localhost` y "" son 127.0.0.1.
fn __zy_aio_addr(host: []const u8, port: i64) __ZySockAddrIn {
    const h: []const u8 = if (host.len == 0 or std.mem.eql(u8, host, "localhost")) "127.0.0.1" else host;
    return __zy_sock_addr(.{ h, ZyInt.fromI64(port) });
}

fn __zy_asyncio_open_connection_try(host: anytype, port: i64) __zy_RErr!struct { __ZyAioReader, __ZyAioWriter } {
    const fd = __zy_c_socket(2, 1, 0);
    if (fd < 0) return __zy_sock_err("socket");
    __zy_aio_nonblock(fd);
    const sa = __zy_aio_addr(host, port);
    if (__zy_c_connect(fd, &sa, @sizeOf(__ZySockAddrIn)) != 0) {
        if (!__zy_aio_again()) {
            const err = __zy_sock_err("connect");
            _ = __zy_c_sock_close(fd);
            return err;
        }
        // Conectando: se sabe cómo acabó cuando se puede escribir.
        __ZyAio.waitFd(fd, __ZY_POLLOUT);
        if (comptime __ZyAio.io_ok) {
            if (__zy_aio_so_error(fd) != 0) {
                const err = __zy_sock_err("connect");
                _ = __zy_c_sock_close(fd);
                return err;
            }
        }
    }
    return __zy_aio_stream(fd);
}
fn __zy_asyncio_open_connection(host: anytype, port: i64) struct { __ZyAioReader, __ZyAioWriter } {
    return __zy_asyncio_open_connection_try(host, port) catch __zy_unhandled();
}

/// `await reader.read(n)`: hasta `n` bytes (lo que haya, esperando si no hay
/// nada); con `n` < 0, todo hasta el final. `b""` al final.
fn __zy_aior_read_try(r: __ZyAioReader, n: i64) __zy_RErr!ZyBytes {
    const s = r.p;
    if (n < 0) {
        while (try s.fill()) {}
        return s.take(s.avail().len);
    }
    if (n == 0) return .{ .data = "" };
    if (s.avail().len == 0) _ = try s.fill();
    return s.take(@min(s.avail().len, @as(usize, @intCast(n))));
}
fn __zy_aior_read(r: __ZyAioReader, n: i64) ZyBytes {
    return __zy_aior_read_try(r, n) catch __zy_unhandled();
}
/// `await reader.readline()`: hasta el `\n` incluido (o lo que quede al
/// final).
fn __zy_aior_readline_try(r: __ZyAioReader) __zy_RErr!ZyBytes {
    const s = r.p;
    var from: usize = 0;
    while (true) {
        if (std.mem.indexOfScalarPos(u8, s.avail(), from, '\n')) |i| return s.take(i + 1);
        from = s.avail().len;
        if (!try s.fill()) return s.take(s.avail().len);
    }
}
fn __zy_aior_readline(r: __ZyAioReader) ZyBytes {
    return __zy_aior_readline_try(r) catch __zy_unhandled();
}
/// `await reader.readexactly(n)`: justo `n` bytes; si antes llega el final,
/// `IncompleteReadError` (un `EOFError`).
fn __zy_aior_readexactly_try(r: __ZyAioReader, n: i64) __zy_RErr!ZyBytes {
    const s = r.p;
    const want: usize = @intCast(@max(n, 0));
    while (s.avail().len < want) {
        if (!try s.fill()) {
            var buf: [96]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, "{d} bytes read on a total of {d} expected bytes", .{ s.avail().len, want }) catch "";
            return __zy_raise(__ZY_EOF_ERROR, __zy_str_alloc().dupe(u8, msg) catch "");
        }
    }
    return s.take(want);
}
fn __zy_aior_readexactly(r: __ZyAioReader, n: i64) ZyBytes {
    return __zy_aior_readexactly_try(r, n) catch __zy_unhandled();
}
fn __zy_aior_at_eof(r: __ZyAioReader) bool {
    return r.p.eof and r.p.avail().len == 0;
}

/// `writer.write(datos)`: al búfer, y se envía lo que se pueda ya.
fn __zy_aiow_write(w: __ZyAioWriter, data: anytype) void {
    if (w.p.closed) return;
    w.p.wbuf.appendSlice(__ZyAio.A(), __zy_bytes_of(data)) catch @panic("MemoryError");
    // Un error de envío sale en `drain()`, como en Python.
    _ = w.p.flushSome() catch false;
}
fn __zy_aiow_writelines(w: __ZyAioWriter, lines: anytype) void {
    for (lines.items.items) |x| __zy_aiow_write(w, x);
}
fn __zy_aiow_drain_try(w: __ZyAioWriter) __zy_RErr!void {
    if (w.p.closed) return;
    try w.p.drain();
}
fn __zy_aiow_drain(w: __ZyAioWriter) void {
    __zy_aiow_drain_try(w) catch __zy_unhandled();
}
/// `writer.close()`: lo pendiente se envía antes de cerrar.
fn __zy_aiow_close(w: __ZyAioWriter) void {
    const s = w.p;
    if (s.closed) return;
    s.drain() catch {};
    s.closed = true;
    _ = __zy_c_sock_close(s.fd);
    s.rbuf.deinit(__ZyAio.A());
    s.wbuf.deinit(__ZyAio.A());
    s.rbuf = .empty;
    s.wbuf = .empty;
    s.rpos = 0;
    s.eof = true;
}
fn __zy_aiow_wait_closed(w: __ZyAioWriter) void {
    _ = w;
}
fn __zy_aiow_is_closing(w: __ZyAioWriter) bool {
    return w.p.closed;
}
fn __zy_aiow_can_write_eof(w: __ZyAioWriter) bool {
    return !w.p.closed;
}
/// `writer.write_eof()`: el otro lado lee el final; aún se puede leer.
fn __zy_aiow_write_eof(w: __ZyAioWriter) void {
    const s = w.p;
    if (s.closed) return;
    s.drain() catch {};
    if (comptime __zy_is_windows) {
        _ = __ZyWs.shutdown(__ZyWs.h(s.fd), 1); // SD_SEND
    } else if (comptime __ZyAio.io_ok) _ = std.c.shutdown(s.fd, 1);
}

/// El manejador de `start_server`, ya especializado con `(reader, writer)`.
const __ZyAioHandler = *const fn (__ZyAioReader, __ZyAioWriter) __zy_RErr!void;

const __ZyAioServerS = struct {
    fd: c_int,
    handler: __ZyAioHandler,
    closed: bool = false,
    closers: __ZyAioWaiters = .{},
};
const __ZyAioServer = struct { p: *__ZyAioServerS };

const __ZyAioConn = struct {
    h: __ZyAioHandler,
    r: __ZyAioReader,
    w: __ZyAioWriter,
    fn go(arg: *anyopaque) __zy_RErr!void {
        const c: *__ZyAioConn = @ptrCast(@alignCast(arg));
        defer __ZyAio.A().destroy(c);
        try c.h(c.r, c.w);
    }
};

/// La tarea que acepta conexiones: una tarea por conexión, con el manejador.
fn __zy_aio_accept_loop(arg: *anyopaque) __zy_RErr!void {
    const sv: *__ZyAioServerS = @ptrCast(@alignCast(arg));
    while (!sv.closed) {
        const fd = __zy_c_accept(sv.fd, null, null);
        if (fd < 0) {
            if (sv.closed) return;
            if (__zy_aio_again()) {
                __ZyAio.waitFd(sv.fd, __ZY_POLLIN);
                continue;
            }
            return __zy_sock_err("accept");
        }
        __zy_aio_nonblock(fd);
        const rw = __zy_aio_stream(fd);
        const c = __ZyAio.A().create(__ZyAioConn) catch @panic("MemoryError");
        c.* = .{ .h = sv.handler, .r = rw[0], .w = rw[1] };
        _ = __ZyAio.spawn(__ZyAioConn.go, @ptrCast(c));
    }
}

fn __zy_asyncio_start_server_try(h: __ZyAioHandler, host: anytype, port: i64) __zy_RErr!__ZyAioServer {
    const fd = __zy_c_socket(2, 1, 0);
    if (fd < 0) return __zy_sock_err("socket");
    // (En Windows SO_REUSEADDR deja robar un puerto en uso: Python no lo pone.)
    if (comptime __ZyAio.io_ok and !__zy_is_windows) {
        const one: c_int = 1;
        _ = std.c.setsockopt(fd, std.c.SOL.SOCKET, std.c.SO.REUSEADDR, @ptrCast(&one), @sizeOf(c_int));
    }
    const sa = __zy_aio_addr(host, port);
    if (__zy_c_bind(fd, &sa, @sizeOf(__ZySockAddrIn)) != 0 or __zy_c_listen(fd, 128) != 0) {
        const err = __zy_sock_err("bind");
        _ = __zy_c_sock_close(fd);
        return err;
    }
    __zy_aio_nonblock(fd);
    const p = __ZyAio.A().create(__ZyAioServerS) catch @panic("MemoryError");
    p.* = .{ .fd = fd, .handler = h };
    // Acepta desde ya, como Python (serve_forever solo espera).
    if (comptime __ZyFiber.supported) _ = __ZyAio.spawn(__zy_aio_accept_loop, @ptrCast(p));
    return .{ .p = p };
}
fn __zy_asyncio_start_server(h: __ZyAioHandler, host: anytype, port: i64) __ZyAioServer {
    return __zy_asyncio_start_server_try(h, host, port) catch __zy_unhandled();
}
/// `await server.serve_forever()`: hasta que alguien lo cierre.
fn __zy_aios_serve_forever(s: __ZyAioServer) void {
    if (comptime !__ZyFiber.supported) {
        __zy_aio_accept_loop(@ptrCast(s.p)) catch {};
        return;
    }
    while (!s.p.closed) if (s.p.closers.wait()) __ZyAio.endCancelled();
}
fn __zy_aios_close(s: __ZyAioServer) void {
    if (s.p.closed) return;
    s.p.closed = true;
    _ = __zy_c_sock_close(s.p.fd);
    s.p.closers.wakeAll();
}
fn __zy_aios_wait_closed(s: __ZyAioServer) void {
    _ = s;
}
fn __zy_aios_is_serving(s: __ZyAioServer) bool {
    return !s.p.closed;
}
