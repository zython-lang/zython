// ---- Procesos: valores y canales entre procesos (rt_procesos.zig) ----
//
// Se pega en el programa generado (ver codegen/mod.zig). Diseño y
// mediciones: docs/INVESTIGACION_BYPASS.md, sección 10.
//
// `multiprocessing` crea los hijos con `fork`, así que una región de memoria
// compartida creada antes del `fork` la ven padre e hijos en la misma
// dirección, sin archivo, sin nombre y sin puerto: nadie de fuera puede
// abrirla. Por ahí viajan los valores, escritos en un formato plano (sin
// punteros) que el otro proceso vuelve a construir en su propio montón. Es lo
// que en CPython hace `pickle` por una tubería del kernel, sin la tubería.

/// Formato plano de un valor Zython: escalares tal cual, textos con su
/// longitud, colecciones con su tamaño y sus elementos en orden.
const __ZyWire = struct {
    /// El elemento de una lista o un conjunto, o la entrada de un dict: el
    /// hijo de `items.items` (un `*std.ArrayList(E)`).
    fn Elem(comptime T: type) type {
        const L = @typeInfo(@FieldType(T, "items")).pointer.child;
        return @typeInfo(@FieldType(L, "items")).pointer.child;
    }

    /// ¿Se puede escribir un valor de este tipo? (Lo demás se calcula en el
    /// propio proceso, que da el mismo resultado.)
    fn able(comptime T: type) bool {
        if (T == ZyInt or T == bool or T == void) return true;
        if (comptime isStringType(T)) return true;
        return switch (@typeInfo(T)) {
            .int, .float => true,
            .optional => |o| able(o.child),
            .@"struct" => blk: {
                if (__zy_isDict(T)) {
                    const E = Elem(T);
                    break :blk able(@FieldType(E, "key")) and able(@FieldType(E, "value"));
                }
                if (__zy_isList(T) or __zy_isSet(T)) {
                    break :blk able(Elem(T));
                }
                if (__zy_isTupleStruct(T)) {
                    inline for (@typeInfo(T).@"struct".fields) |f| {
                        if (!able(f.type)) break :blk false;
                    }
                    break :blk true;
                }
                break :blk false;
            },
            else => false,
        };
    }

    /// Escritor sobre un búfer fijo (la región compartida). Si no cabe, lo
    /// anota y deja de escribir: el lector lo sabrá y el valor se calculará
    /// en el otro lado.
    const W = struct {
        buf: []u8,
        len: usize = 0,
        over: bool = false,
        fn raw(w: *W, bytes: []const u8) void {
            if (w.over) return;
            if (w.len + bytes.len > w.buf.len) {
                w.over = true;
                return;
            }
            @memcpy(w.buf[w.len..][0..bytes.len], bytes);
            w.len += bytes.len;
        }
        fn num(w: *W, v: anytype) void {
            w.raw(std.mem.asBytes(&v));
        }
    };

    const R = struct {
        buf: []const u8,
        pos: usize = 0,
        fn raw(r: *R, n: usize) []const u8 {
            const s = r.buf[r.pos..][0..n];
            r.pos += n;
            return s;
        }
        fn num(r: *R, comptime T: type) T {
            var v: T = undefined;
            @memcpy(std.mem.asBytes(&v), r.raw(@sizeOf(T)));
            return v;
        }
    };

    /// Escritor que crece (para los mensajes de una cola: se reutiliza).
    const G = struct {
        list: std.ArrayList(u8) = .empty,
        fn raw(g: *G, bytes: []const u8) void {
            g.list.appendSlice(__zy_coll_alloc(), bytes) catch @panic("MemoryError");
        }
        fn num(g: *G, v: anytype) void {
            g.raw(std.mem.asBytes(&v));
        }
    };

    fn put(w: anytype, v: anytype) void {
        const T = @TypeOf(v);
        if (T == void) return;
        if (T == ZyInt) {
            if (!v.isBig()) {
                w.num(@as(u8, 0));
                w.num(v.r);
                return;
            }
            // Un entero grande vive en el montón de este proceso: viaja en
            // decimal (es raro, y así no depende de la forma de sus limbs).
            var b: __ZyBuf = .{};
            v.format(&b);
            w.num(@as(u8, 1));
            w.num(@as(u64, b.bytes().len));
            w.raw(b.bytes());
            return;
        }
        if (T == bool) return w.num(@as(u8, @intFromBool(v)));
        if (comptime isStringType(T)) {
            const s: []const u8 = v;
            w.num(@as(u64, s.len));
            w.raw(s);
            return;
        }
        switch (@typeInfo(T)) {
            .int, .float => return w.num(v),
            .optional => {
                if (v) |inner| {
                    w.num(@as(u8, 1));
                    put(w, inner);
                } else w.num(@as(u8, 0));
                return;
            },
            else => {},
        }
        if (comptime __zy_isDict(T)) {
            var n: u64 = 0;
            for (v.items.items) |e| n += @intFromBool(e.used);
            w.num(n);
            for (v.items.items) |e| {
                if (!e.used) continue;
                put(w, e.key);
                put(w, e.value);
            }
            return;
        }
        if (comptime __zy_isList(T) or __zy_isSet(T)) {
            const xs = v.items.items;
            w.num(@as(u64, xs.len));
            const E = @TypeOf(xs[0]);
            // Números sin punteros: el bloque entero de una vez.
            if (comptime @typeInfo(E) == .int or @typeInfo(E) == .float) {
                w.raw(std.mem.sliceAsBytes(xs));
                return;
            }
            for (xs) |e| put(w, e);
            return;
        }
        if (comptime __zy_isTupleStruct(T)) {
            inline for (@typeInfo(T).@"struct".fields) |f| put(w, @field(v, f.name));
            return;
        }
        @compileError("__ZyWire.put: tipo sin formato plano");
    }

    fn get(comptime T: type, r: *R) T {
        if (T == void) return {};
        if (T == ZyInt) {
            if (r.num(u8) == 0) return .{ .r = r.num(i64) };
            const n: usize = @intCast(r.num(u64));
            return __zy_parse_int(r.raw(n), 10).?;
        }
        if (T == bool) return r.num(u8) != 0;
        if (comptime isStringType(T)) {
            const n: usize = @intCast(r.num(u64));
            return __zy_str_dupe(r.raw(n));
        }
        switch (@typeInfo(T)) {
            .int, .float => return r.num(T),
            .optional => |o| return if (r.num(u8) == 0) null else get(o.child, r),
            else => {},
        }
        if (comptime __zy_isDict(T)) {
            const E = Elem(T);
            var d = T.init();
            var n = r.num(u64);
            while (n > 0) : (n -= 1) {
                const k = get(@FieldType(E, "key"), r);
                d.put(k, get(@FieldType(E, "value"), r));
            }
            return d;
        }
        if (comptime __zy_isList(T) or __zy_isSet(T)) {
            const E = Elem(T);
            var xs = T.init();
            const n: usize = @intCast(r.num(u64));
            if (comptime __zy_isList(T) and (@typeInfo(E) == .int or @typeInfo(E) == .float)) {
                const bytes = r.raw(n * @sizeOf(E));
                xs.items.ensureTotalCapacity(__zy_alloc_for(E), n) catch @panic("MemoryError");
                xs.items.items.len = n;
                @memcpy(std.mem.sliceAsBytes(xs.items.items), bytes);
                return xs;
            }
            if (comptime __zy_isList(T)) xs.reserve(@intCast(n));
            var k: usize = 0;
            while (k < n) : (k += 1) {
                if (comptime __zy_isList(T)) xs.append(get(E, r)) else xs.add(get(E, r));
            }
            return xs;
        }
        if (comptime __zy_isTupleStruct(T)) {
            var t: T = undefined;
            inline for (@typeInfo(T).@"struct".fields) |f| @field(t, f.name) = get(f.type, r);
            return t;
        }
        @compileError("__ZyWire.get: tipo sin formato plano");
    }

    // ── Con etiqueta: el otro lado no conoce el tipo (una cola de valores
    // cualesquiera) y lo reconstruye como valor dinámico (`ZyAny`).
    const T_NONE = 0;
    const T_INT = 1;
    const T_BIG = 2;
    const T_FLOAT = 3;
    const T_BOOL = 4;
    const T_STR = 5;
    const T_LIST = 6;
    const T_TUPLE = 7;
    const T_DICT = 8;
    const T_SET = 9;

    fn putAny(w: anytype, v: anytype) void {
        const T = @TypeOf(v);
        if (T == ZyAny) {
            // (A typed container by reference: its items.)
            const v1 = v.builtinValue();
            switch (v1) {
                .none => w.num(@as(u8, T_NONE)),
                .int => |x| putAny(w, x),
                .float => |x| putAny(w, x),
                .boolean => |x| putAny(w, x),
                .str => |x| putAny(w, x),
                .list => putSeq(w, T_LIST, v1.asList().slice()),
                .tuple => putSeq(w, T_TUPLE, v1.asTuple().slice()),
                .set => putSeq(w, T_SET, v1.asSet().slice()),
                .dict => putAny(w, v1.asDict().*),
                .obj => @panic("multiprocessing: an instance of a class cannot be sent to another process"),
            }
            return;
        }
        if (T == @TypeOf(null) or T == void) return w.num(@as(u8, T_NONE));
        if (T == ZyInt) {
            if (!v.isBig()) {
                w.num(@as(u8, T_INT));
                w.num(v.r);
                return;
            }
            var b: __ZyBuf = .{};
            v.format(&b);
            w.num(@as(u8, T_BIG));
            w.num(@as(u64, b.bytes().len));
            w.raw(b.bytes());
            return;
        }
        if (T == bool) {
            w.num(@as(u8, T_BOOL));
            return w.num(@as(u8, @intFromBool(v)));
        }
        if (comptime isStringType(T)) {
            const s: []const u8 = v;
            w.num(@as(u8, T_STR));
            w.num(@as(u64, s.len));
            w.raw(s);
            return;
        }
        switch (@typeInfo(T)) {
            .int, .comptime_int => return putAny(w, __zy_zint(v)),
            .float, .comptime_float => {
                w.num(@as(u8, T_FLOAT));
                return w.num(@as(f64, v));
            },
            .optional => {
                if (v) |inner| putAny(w, inner) else w.num(@as(u8, T_NONE));
                return;
            },
            else => {},
        }
        if (comptime __zy_isDict(T)) {
            var n: u64 = 0;
            for (v.items.items) |e| n += @intFromBool(e.used);
            w.num(@as(u8, T_DICT));
            w.num(n);
            for (v.items.items) |e| {
                if (!e.used) continue;
                putAny(w, e.key);
                putAny(w, e.value);
            }
            return;
        }
        if (comptime __zy_isList(T)) return putSeq(w, T_LIST, v.items.items);
        if (comptime __zy_isSet(T)) return putSeq(w, T_SET, v.items.items);
        if (comptime __zy_isTupleStruct(T)) {
            const fields = @typeInfo(T).@"struct".fields;
            w.num(@as(u8, T_TUPLE));
            w.num(@as(u64, fields.len));
            inline for (fields) |f| putAny(w, @field(v, f.name));
            return;
        }
        @compileError("cannot send to another process a value of type " ++ @typeName(T));
    }

    fn putSeq(w: anytype, tag: u8, xs: anytype) void {
        w.num(tag);
        w.num(@as(u64, xs.len));
        for (xs) |e| putAny(w, e);
    }

    fn getAny(r: *R) ZyAny {
        const tag = r.num(u8);
        switch (tag) {
            T_NONE => return ZyAny.fromNone(),
            T_INT => return .{ .int = .{ .r = r.num(i64) } },
            T_BIG => {
                const n: usize = @intCast(r.num(u64));
                return .{ .int = __zy_parse_int(r.raw(n), 10).? };
            },
            T_FLOAT => return .{ .float = r.num(f64) },
            T_BOOL => return .{ .boolean = r.num(u8) != 0 },
            T_STR => {
                const n: usize = @intCast(r.num(u64));
                return .{ .str = __zy_str_dupe(r.raw(n)) };
            },
            T_LIST, T_TUPLE, T_SET => {
                const n: usize = @intCast(r.num(u64));
                if (tag == T_SET) {
                    var st = ZySet(ZyAny).init();
                    var k: usize = 0;
                    while (k < n) : (k += 1) st.add(getAny(r));
                    return .{ .set = __zy_box_handle(st) };
                }
                var xs = ZyList(ZyAny).init();
                xs.reserve(@intCast(n));
                var k: usize = 0;
                while (k < n) : (k += 1) xs.append(getAny(r));
                return if (tag == T_TUPLE) .{ .tuple = __zy_box_handle(xs) } else .{ .list = __zy_box_handle(xs) };
            },
            T_DICT => {
                var d = ZyDict(ZyAny, ZyAny).init();
                var n = r.num(u64);
                while (n > 0) : (n -= 1) {
                    const k = getAny(r);
                    d.put(k, getAny(r));
                }
                return .{ .dict = __zy_box_handle(d) };
            },
            else => @panic("multiprocessing: corrupted message"),
        }
    }
};

/// Un canal de mensajes entre procesos: un anillo de bytes en memoria
/// compartida (creado antes del `fork`, así que padre e hijos lo ven en la
/// misma dirección). Cada mensaje es su longitud y sus bytes. Un cerrojo de
/// giro protege solo la copia; esperar es girar un poco y después dormir en
/// el propio contador (futex en Linux, ulock en macOS) hasta que cambie.
const __ZyMpRing = extern struct {
    lock: std.atomic.Value(u32) = .init(0),
    sleepers: std.atomic.Value(u32) = .init(0),
    head: std.atomic.Value(u64) = .init(0),
    tail: std.atomic.Value(u64) = .init(0),
    count: std.atomic.Value(u64) = .init(0),
    /// Los extremos de envío abiertos, en todos los procesos (solo `Pipe`):
    /// con cero y el anillo vacío, `recv` lanza `EOFError`.
    writers: std.atomic.Value(u32) = .init(0),

    const CAP: usize = 64 << 20; // se reserva, no se ocupa
    const HDR: usize = 4096;
    const SPIN = 20_000;
    const is_mac = @import("builtin").os.tag.isDarwin();
    const shared = !__zy_is_windows and !__zy_is_wasm;

    fn create() *__ZyMpRing {
        const total = HDR + CAP;
        const mem: []align(4096) u8 = if (comptime shared)
            std.posix.mmap(null, total, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED, .ANONYMOUS = true, .NORESERVE = true }, -1, 0) catch @panic("MemoryError")
        else
            // Sin `fork` (Windows, WebAssembly) todos los procesos son este.
            __zy_coll_alloc().alignedAlloc(u8, .fromByteUnits(4096), total) catch @panic("MemoryError");
        const r: *__ZyMpRing = @ptrCast(mem.ptr);
        r.* = .{};
        return r;
    }

    fn data(r: *__ZyMpRing) [*]u8 {
        return @as([*]u8, @ptrCast(r)) + HDR;
    }

    fn acquire(r: *__ZyMpRing) void {
        var spins: u32 = 0;
        while (r.lock.cmpxchgWeak(0, 1, .acquire, .monotonic) != null) {
            spins += 1;
            if (spins < 1000) std.atomic.spinLoopHint() else std.Thread.yield() catch {};
        }
    }
    fn release(r: *__ZyMpRing) void {
        r.lock.store(0, .release);
    }

    fn copyIn(r: *__ZyMpRing, pos: u64, bytes: []const u8) void {
        const off: usize = @intCast(pos % CAP);
        const first = @min(bytes.len, CAP - off);
        @memcpy(r.data()[off..][0..first], bytes[0..first]);
        if (first < bytes.len) @memcpy(r.data()[0 .. bytes.len - first], bytes[first..]);
    }
    fn copyOut(r: *__ZyMpRing, pos: u64, out: []u8) void {
        const off: usize = @intCast(pos % CAP);
        const first = @min(out.len, CAP - off);
        @memcpy(out[0..first], r.data()[off..][0..first]);
        if (first < out.len) @memcpy(out[first..], r.data()[0 .. out.len - first]);
    }

    /// Espera a que `v` deje de valer `old`.
    fn waitChange(r: *__ZyMpRing, v: *std.atomic.Value(u64), old: u64) void {
        while (v.load(.acquire) == old) r.waitOnce(v, old);
    }
    /// Espera un rato (girando y después durmiendo hasta 20 ms) o hasta que
    /// `v` deje de valer `old`, lo que llegue antes.
    fn waitOnce(r: *__ZyMpRing, v: *std.atomic.Value(u64), old: u64) void {
        var spins: u32 = 0;
        while (v.load(.acquire) == old) {
            if (spins < SPIN) {
                spins += 1;
                std.atomic.spinLoopHint();
                continue;
            }
            // Un hilo con el GIL no puede dormir con él.
            __zy_gil_begin_blocking();
            defer __zy_gil_end_blocking();
            if (comptime !shared) {
                // Solo un proceso: espera a otro hilo (o a nadie).
                if (comptime __zy_is_wasm) @panic("multiprocessing: the queue is empty and nothing else can write to it");
                __zy_sleep_raw(0.001);
                return;
            }
            _ = r.sleepers.fetchAdd(1, .seq_cst);
            if (v.load(.seq_cst) == old) {
                const lo: *const u32 = @ptrCast(&v.raw);
                if (is_mac) {
                    _ = __zy_rd_ulock_wait(3, @constCast(lo), @as(u32, @truncate(old)), 20_000);
                } else {
                    var ts = std.os.linux.timespec{ .sec = 0, .nsec = 20_000_000 };
                    _ = std.os.linux.futex_4arg(lo, .{ .cmd = .WAIT, .private = false }, @truncate(old), &ts);
                }
            }
            _ = r.sleepers.fetchSub(1, .seq_cst);
            return;
        }
    }
    fn wake(r: *__ZyMpRing, v: *std.atomic.Value(u64)) void {
        if (comptime !shared) return;
        if (r.sleepers.load(.seq_cst) == 0) return;
        const lo: *const u32 = @ptrCast(&v.raw);
        if (is_mac) {
            _ = __zy_rd_ulock_wake(3 | 0x100, @constCast(lo), 0); // ULF_WAKE_ALL
        } else {
            _ = std.os.linux.futex_3arg(lo, .{ .cmd = .WAKE, .private = false }, std.math.maxInt(i32));
        }
    }

    fn push(r: *__ZyMpRing, msg: []const u8) void {
        _ = r.pushLimited(msg, 0);
    }

    /// Saca un mensaje a `out` (que se reutiliza). Con `block` en falso,
    /// devuelve falso si no hay ninguno.
    fn pop(r: *__ZyMpRing, out: *std.ArrayList(u8), block: bool) bool {
        while (true) {
            r.acquire();
            const h = r.head.load(.monotonic);
            const t = r.tail.load(.acquire);
            if (h != t) {
                var len: u64 = 0;
                r.copyOut(h, std.mem.asBytes(&len));
                out.resize(__zy_coll_alloc(), @intCast(len)) catch @panic("MemoryError");
                r.copyOut(h + 8, out.items);
                _ = r.count.fetchSub(1, .monotonic);
                r.head.store(h + 8 + len, .release);
                r.release();
                r.wake(&r.head);
                return true;
            }
            r.release();
            if (!block) return false;
            r.waitChange(&r.tail, t);
        }
    }

    /// `push` into a queue of at most `max` messages (0: no limit): false,
    /// without pushing, while it holds that many.
    fn pushLimited(r: *__ZyMpRing, msg: []const u8, max: u64) bool {
        const need: u64 = 8 + msg.len;
        if (need > CAP) @panic("ValueError: the object is too large to send to another process");
        while (true) {
            r.acquire();
            if (max > 0 and r.count.load(.monotonic) >= max) {
                r.release();
                return false;
            }
            const h = r.head.load(.acquire);
            const t = r.tail.load(.monotonic);
            if (t - h + need <= CAP) {
                var len: u64 = msg.len;
                r.copyIn(t, std.mem.asBytes(&len));
                r.copyIn(t + 8, msg);
                _ = r.count.fetchAdd(1, .monotonic);
                r.tail.store(t + need, .release);
                r.release();
                r.wake(&r.tail);
                return true;
            }
            r.release();
            r.waitChange(&r.head, h);
        }
    }
    fn send(r: *__ZyMpRing, v: anytype) void {
        var g: __ZyWire.G = .{};
        defer g.list.deinit(__zy_coll_alloc());
        __ZyWire.putAny(&g, v);
        r.push(g.list.items);
    }
    fn recv(r: *__ZyMpRing) ZyAny {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(__zy_coll_alloc());
        _ = r.pop(&buf, true);
        var rd: __ZyWire.R = .{ .buf = buf.items };
        return __ZyWire.getAny(&rd);
    }
};

// ── multiprocessing.Queue ──────────────────────────────────────────────
const __ZyMpQueue = struct {
    r: *__ZyMpRing,
    /// At most this many items (0 or less: no limit).
    maxsize: i64 = 0,
};
/// `multiprocessing.Queue(maxsize=0)`.
fn __zy_mp_Queue(maxsize: i64) __ZyMpQueue {
    return .{ .r = __ZyMpRing.create(), .maxsize = maxsize };
}
/// `multiprocessing.SimpleQueue()`.
fn __zy_mp_SimpleQueue() __ZyMpQueue {
    return __zy_mp_Queue(0);
}
/// `q.put(obj, block=True, timeout=None)`: when the queue is full, waits
/// (`block`) up to `timeout` seconds, then `queue.Full`.
fn __zy_mpq_put_try(q: __ZyMpQueue, v: anytype, block: anytype, timeout: anytype) __zy_RErr!void {
    const max: u64 = if (q.maxsize > 0) @intCast(q.maxsize) else 0;
    if (max == 0) return q.r.send(v);
    const wait_ns = if (__zy_truthy(block)) try __zy_timeout_ns_try(timeout) else 0;
    const deadline = __zy_now_ns(true) + (wait_ns orelse 0);
    var g: __ZyWire.G = .{};
    defer g.list.deinit(__zy_coll_alloc());
    __ZyWire.putAny(&g, v);
    while (!q.r.pushLimited(g.list.items, max)) {
        if (!__zy_truthy(block) or (wait_ns != null and __zy_now_ns(true) >= deadline)) return __zy_raise(__ZY_QUEUE_FULL, "");
        q.r.waitOnce(&q.r.head, q.r.head.load(.acquire));
    }
}
fn __zy_mpq_put(q: __ZyMpQueue, v: anytype, block: anytype, timeout: anytype) void {
    __zy_mpq_put_try(q, v, block, timeout) catch __zy_unhandled();
}
fn __zy_mpq_put_nowait_try(q: __ZyMpQueue, v: anytype) __zy_RErr!void {
    return __zy_mpq_put_try(q, v, false, null);
}
fn __zy_mpq_put_nowait(q: __ZyMpQueue, v: anytype) void {
    __zy_mpq_put_nowait_try(q, v) catch __zy_unhandled();
}
/// `q.get(block=True, timeout=None)`: sin nada que sacar y sin esperar (o
/// pasado el plazo), `queue.Empty`, como Python.
fn __zy_mpq_get_try(q: __ZyMpQueue, block: anytype, timeout: anytype) __zy_RErr!ZyAny {
    const wait_ns = __zy_timeout_ns(timeout);
    if (__zy_truthy(block) and wait_ns == null) return q.r.recv();
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(__zy_coll_alloc());
    const deadline = __zy_now_ns(true) + (wait_ns orelse 0);
    while (!q.r.pop(&buf, false)) {
        if (!__zy_truthy(block) or __zy_now_ns(true) >= deadline) return __zy_raise(__ZY_QUEUE_EMPTY, "");
        __zy_gil_begin_blocking();
        std.Thread.yield() catch {};
        __zy_gil_end_blocking();
    }
    var rd: __ZyWire.R = .{ .buf = buf.items };
    return __ZyWire.getAny(&rd);
}
fn __zy_mpq_get(q: __ZyMpQueue, block: anytype, timeout: anytype) ZyAny {
    return __zy_mpq_get_try(q, block, timeout) catch __zy_unhandled();
}
fn __zy_mpq_get_nowait_try(q: __ZyMpQueue) __zy_RErr!ZyAny {
    return __zy_mpq_get_try(q, false, null);
}
fn __zy_mpq_get_nowait(q: __ZyMpQueue) ZyAny {
    return __zy_mpq_get_try(q, false, null) catch __zy_unhandled();
}
fn __zy_mpq_qsize(q: __ZyMpQueue) ZyInt {
    return ZyInt.fromI64(@intCast(q.r.count.load(.acquire)));
}
fn __zy_mpq_empty(q: __ZyMpQueue) bool {
    return q.r.count.load(.acquire) == 0;
}
fn __zy_mpq_close(q: __ZyMpQueue) void {
    _ = q;
}

// ── multiprocessing.Pipe: dos extremos, cada uno con un anillo por sentido ──
const __ZyMpConn = struct { tx: *__ZyMpRing, rx: *__ZyMpRing };
/// Los extremos de envío que este proceso tiene abiertos. Un hijo hereda la
/// lista con el `fork` (y sus extremos): `Process.start` suma uno a cada
/// anillo antes de crearlo, y el hijo los descuenta al cerrar o al terminar.
///
/// En Windows los procesos son hilos de este mismo proceso y la lista es una
/// sola: cada extremo lleva su dueño (`__zy_mp_self`, 0 el principal). Un
/// hijo recibe al arrancar una copia de los de su padre y cierra las suyas
/// al terminar, así que cerrar el del padre no cierra el del hijo.
const __ZyMpcEnt = struct { r: *__ZyMpRing, owner: u32 };
var __zy_mpc_open: std.ArrayList(__ZyMpcEnt) = .empty;
threadlocal var __zy_mp_self: u32 = 0;
var __zy_mp_next_self: u32 = 0;
fn __zy_mp_Pipe() struct { __ZyMpConn, __ZyMpConn } {
    const a = __ZyMpRing.create();
    const b = __ZyMpRing.create();
    a.writers.store(1, .release);
    b.writers.store(1, .release);
    __zy_mpc_open.appendSlice(__zy_coll_alloc(), &.{ .{ .r = a, .owner = __zy_mp_self }, .{ .r = b, .owner = __zy_mp_self } }) catch @panic("MemoryError");
    return .{ .{ .tx = a, .rx = b }, .{ .tx = b, .rx = a } };
}
/// Antes de un `fork`: el hijo tendrá una copia de cada extremo abierto.
fn __zy_mpc_before_fork() void {
    for (__zy_mpc_open.items) |e| _ = e.r.writers.fetchAdd(1, .acq_rel);
}
/// El `fork` falló: no hay copias.
fn __zy_mpc_fork_failed() void {
    for (__zy_mpc_open.items) |e| _ = e.r.writers.fetchSub(1, .acq_rel);
}
/// Windows: un proceso-hilo nuevo; hereda una copia de cada extremo abierto
/// de quien lo lanza. Devuelve su dueño.
fn __zy_mpc_inherit() u32 {
    __zy_mp_next_self += 1;
    const child = __zy_mp_next_self;
    const n = __zy_mpc_open.items.len;
    for (0..n) |i| {
        const e = __zy_mpc_open.items[i];
        if (e.owner != __zy_mp_self) continue;
        _ = e.r.writers.fetchAdd(1, .acq_rel);
        __zy_mpc_open.append(__zy_coll_alloc(), .{ .r = e.r, .owner = child }) catch @panic("MemoryError");
    }
    return child;
}
/// Un proceso hijo termina: cierra lo que siga abierto.
fn __zy_mpc_exit() void {
    var i: usize = 0;
    while (i < __zy_mpc_open.items.len) {
        const e = __zy_mpc_open.items[i];
        if (e.owner != __zy_mp_self) {
            i += 1;
            continue;
        }
        _ = __zy_mpc_open.swapRemove(i);
        _ = e.r.writers.fetchSub(1, .acq_rel);
        e.r.wake(&e.r.tail);
    }
}
fn __zy_mpc_send(c: __ZyMpConn, v: anytype) void {
    c.tx.send(v);
}
/// `conn.recv()`: el siguiente mensaje; sin ninguno y con todos los extremos
/// de envío cerrados, `EOFError`, como Python.
fn __zy_mpc_recv_try(c: __ZyMpConn) __zy_RErr!ZyAny {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(__zy_coll_alloc());
    while (true) {
        const t = c.rx.tail.load(.acquire);
        if (c.rx.pop(&buf, false)) break;
        if (c.rx.writers.load(.acquire) == 0) {
            if (c.rx.pop(&buf, false)) break;
            return __zy_raise(__ZY_EOF_ERROR, "");
        }
        c.rx.waitOnce(&c.rx.tail, t);
    }
    var rd: __ZyWire.R = .{ .buf = buf.items };
    return __ZyWire.getAny(&rd);
}
fn __zy_mpc_recv(c: __ZyMpConn) ZyAny {
    return __zy_mpc_recv_try(c) catch __zy_unhandled();
}
/// `conn.poll(timeout=0.0)`: whether there is something to read, waiting
/// up to `timeout` seconds (None: until there is).
fn __zy_mpc_poll(c: __ZyMpConn, timeout: anytype) bool {
    const wait_ns = __zy_timeout_ns(timeout);
    const deadline = __zy_now_ns(true) + (wait_ns orelse 0);
    while (c.rx.count.load(.acquire) == 0) {
        if (wait_ns != null and __zy_now_ns(true) >= deadline) return false;
        // Nobody left to write: nothing will come (`recv` raises EOFError).
        if (c.rx.writers.load(.acquire) == 0 and c.rx.head.load(.acquire) == c.rx.tail.load(.acquire)) return true;
        c.rx.waitOnce(&c.rx.tail, c.rx.tail.load(.acquire));
    }
    return true;
}
fn __zy_mpc_close(c: __ZyMpConn) void {
    // El de este proceso; si no tiene, cualquiera (un hilo de `threading`).
    var pick: ?usize = null;
    for (__zy_mpc_open.items, 0..) |e, i| {
        if (e.r != c.tx) continue;
        if (e.owner == __zy_mp_self) {
            pick = i;
            break;
        }
        if (pick == null) pick = i;
    }
    const i = pick orelse return;
    const r = __zy_mpc_open.swapRemove(i).r;
    _ = r.writers.fetchSub(1, .acq_rel);
    r.wake(&r.tail);
}
