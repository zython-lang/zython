// ---- Hilos reales en WebAssembly (rt_wasm_hilos.zig) ----
//
// Se pega en el programa generado. Con `+atomics` y memoria compartida (el
// CLI genera `program.threads.wasm`), cada `threading.Thread` es un Worker
// del anfitrión con la misma memoria y su propia pila. El módulo sigue
// compilado para un hilo (`-fsingle-threaded`: el asignador de libc de wasm
// no admite más), así que solo uno corre a la vez: el GIL. Y como
// `threadlocal` es memoria común en un módulo así, el GIL guarda al soltarse
// y repone al tomarse lo que es de cada hilo (la excepción en curso, la
// traza, el registro para el recolector). Cada hilo se reconoce por su pila
// (la de cada Worker es un tramo distinto de la memoria).

const __zy_wasm_mt = __zy_is_wasm and std.Target.wasm.featureSetHas(@import("builtin").cpu.features, .atomics);

const __ZyWasmMt = struct {
    const STACK: usize = 1 << 20;
    const MAX = 64;
    const imp = struct {
        /// El anfitrión crea un Worker que llamará a `zy_thread_entry(ctx)`
        /// con una pila nueva; devuelve el tope de esa pila (0: no pudo).
        extern "env" fn zy_thread_spawn(ctx: u32) u32;
    };

    const Slot = struct {
        lo: usize = 0,
        hi: usize = 0,
        used: bool = false,
        exc: ZyExc = .{},
        handling: [32]ZyExc = undefined,
        handling_n: usize = 0,
        depth: usize = 0,
        frames: [64]__ZyFrame = undefined,
        raise_depth: usize = 0,
        raise_frames: [64]__ZyFrame = undefined,
        line_sink: u32 = 0,
        free_depth: u32 = 0,
        trec: ?*__ZyTRec = null,
        cur_thread: ?*__ZyThreadObj = null,
        bridge_catch: u32 = 0,
        bridge_raised: bool = false,
        nogil: bool = false,
        tick: u32 = 0,
    };
    /// El 0 es el hilo principal (cualquier pila que no sea de otro).
    var slots: [MAX]Slot = @splat(.{});

    fn me() usize {
        var mark: u8 = 0;
        const sp = @intFromPtr(&mark);
        std.mem.doNotOptimizeAway(&mark);
        for (slots[1..], 1..) |*s, i| {
            if (s.used and sp >= s.lo and sp < s.hi) return i;
        }
        return 0;
    }

    fn save() void {
        const s = &slots[me()];
        s.exc = __zy_exc;
        s.handling_n = __zy_handling_n;
        const hn = @min(__zy_handling_n, 32);
        @memcpy(s.handling[0..hn], __zy_handling[0..hn]);
        s.depth = __zy_depth;
        const d = @min(__zy_depth, 64);
        @memcpy(s.frames[0..d], __zy_frames[0..d]);
        s.raise_depth = __zy_raise_depth;
        const rd = @min(__zy_raise_depth, 64);
        @memcpy(s.raise_frames[0..rd], __zy_raise_frames[0..rd]);
        s.line_sink = __zy_line_sink;
        s.free_depth = __zy_free_depth;
        s.trec = __zy_trec;
        s.cur_thread = __zy_cur_thread;
        s.bridge_catch = __zy_bridge_catch;
        s.bridge_raised = __zy_bridge_raised;
        s.nogil = __zy_nogil;
        s.tick = __zy_gil_tick;
    }

    fn restore() void {
        const s = &slots[me()];
        __zy_exc = s.exc;
        __zy_handling_n = s.handling_n;
        const hn = @min(s.handling_n, 32);
        @memcpy(__zy_handling[0..hn], s.handling[0..hn]);
        __zy_depth = s.depth;
        const d = @min(s.depth, 64);
        @memcpy(__zy_frames[0..d], s.frames[0..d]);
        __zy_raise_depth = s.raise_depth;
        const rd = @min(s.raise_depth, 64);
        @memcpy(__zy_raise_frames[0..rd], s.raise_frames[0..rd]);
        __zy_line_sink = s.line_sink;
        __zy_free_depth = s.free_depth;
        __zy_trec = s.trec;
        __zy_cur_thread = s.cur_thread;
        __zy_bridge_catch = s.bridge_catch;
        __zy_bridge_raised = s.bridge_raised;
        __zy_nogil = s.nogil;
        __zy_gil_tick = s.tick;
    }

    fn futexWait(p: *u32, expected: u32) void {
        _ = asm volatile (
            \\ local.get %[ptr]
            \\ local.get %[expected]
            \\ i64.const -1
            \\ memory.atomic.wait32 0
            \\ local.set %[ret]
            : [ret] "=r" (-> u32),
            : [ptr] "r" (p),
              [expected] "r" (expected),
        );
    }
    fn futexWake(p: *u32) void {
        _ = asm volatile (
            \\ local.get %[ptr]
            \\ i32.const 1
            \\ memory.atomic.notify 0
            \\ local.set %[ret]
            : [ret] "=r" (-> u32),
            : [ptr] "r" (p),
        );
    }

    const Ctx = struct {
        arg: __ZyThreadArg,
        slot: usize = 0,
        done: u32 = 0,
    };

    fn spawn(arg: __ZyThreadArg) !*Ctx {
        var i: usize = 1;
        while (i < MAX) : (i += 1) {
            if (!slots[i].used) break;
        } else return error.SystemResources;
        const c = try std.heap.c_allocator.create(Ctx);
        c.* = .{ .arg = arg, .slot = i };
        // Reservado antes de que el Worker arranque (su pila ya es suya).
        slots[i] = .{ .used = true };
        const top: usize = imp.zy_thread_spawn(@intCast(@intFromPtr(c)));
        if (top == 0) {
            slots[i].used = false;
            std.heap.c_allocator.destroy(c);
            return error.SystemResources;
        }
        slots[i].lo = top - STACK;
        slots[i].hi = top;
        return c;
    }

    /// Lo llama el Worker (ya con su pila): el cuerpo del hilo, con el GIL.
    fn entry(p: u32) callconv(.c) void {
        const c: *Ctx = @ptrFromInt(p);
        // El anfitrión devuelve el tope de la pila antes de que el Worker
        // corra, pero por si acaso: esperar a que el tramo esté anotado.
        while (@atomicLoad(usize, &slots[c.slot].hi, .acquire) == 0) std.atomic.spinLoopHint();
        __zy_thread_body(c.arg);
        slots[c.slot].used = false;
        @atomicStore(u32, &c.done, 1, .release);
        futexWake(&c.done);
    }

    fn join(c: *Ctx) void {
        while (@atomicLoad(u32, &c.done, .acquire) == 0) futexWait(&c.done, 0);
        std.heap.c_allocator.destroy(c);
    }

    /// La pila de este Worker: cada instancia del módulo tiene su propio
    /// `__stack_pointer`, pero la memoria es una; el anfitrión le da un trozo.
    fn setStack(sp: u32) callconv(.c) void {
        asm volatile (
            \\ local.get %[sp]
            \\ global.set __stack_pointer
            :
            : [sp] "r" (sp),
        );
    }
};

// De nivel superior: se exportan aunque el programa no nombre `__ZyWasmMt`
// (un ejecutable fusionado con hilos usa `zy_set_stack` para sus Workers).
comptime {
    if (__zy_wasm_mt) {
        @export(&__ZyWasmMt.entry, .{ .name = "zy_thread_entry" });
        @export(&__ZyWasmMt.setStack, .{ .name = "zy_set_stack" });
    }
}
