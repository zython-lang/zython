// ---- Fusión: canales entre compartimentos del mismo ejecutable (rt_fusion.zig) ----
//
// Se pega en el programa generado (ver codegen/mod.zig); solo actúa si el
// ejecutable se construyó fusionando varios programas
// (`zy build a.py b.py`, constante `__zy_fused`). Diseño y mediciones:
// docs/INVESTIGACION_BYPASS.md, sección 9.
//
// Cada programa es un compartimento (su propio hilo, sus propios nombres).
// Un socket entre compartimentos no es un socket: `listen` en (host, puerto)
// registra el puerto en un espacio de puertos **del propio ejecutable** —no se
// abre ningún puerto del sistema, nadie de fuera puede conectar—, y `connect`
// a ese puerto desde otro compartimento crea un canal en memoria: dos colas de
// trozos de bytes. Sin kernel, sin pila de red, sin superficie de ataque.
//
// Se conserva lo que un programa puede observar de un flujo TCP: bytes en
// orden, `recv` que devuelve lo que haya (hasta n), fin de flujo (`""`) al
// cerrar el otro lado y reinicio (ConnectionResetError) si cerró sin leerlo
// todo y aquí se sigue escribiendo.

// ── Fibras: compartimentos con pila propia en un solo hilo ─────────────
//
// Fase 3 de la fusión (docs/INVESTIGACION_BYPASS.md §9, experimento E11):
// cada compartimento corre en su pila y el runtime cambia de una a otra sin
// el sistema. Enviar a un compartimento que espera ese canal es **saltar a
// su código** (entrega directa): 25 ns la petición/respuesta, medido.
//
// El cambio de contexto guarda los registros que la convención de llamada
// manda conservar, cambia el puntero de pila y vuelve con `ret` al punto
// donde se paró la otra pila. x86-64 System V (Linux, macOS Intel), Windows
// x64 (con xmm6–15 y los límites de pila del bloque del hilo) y ARM64.

const __zy_fiber_asm = switch (@import("builtin").cpu.arch) {
    // Windows x64: además de los enteros que conserva System V, rdi, rsi y
    // xmm6–15; y los límites de la pila en el bloque del hilo (gs:[8] base,
    // gs:[0x10] límite), que el despachador de excepciones comprueba.
    .x86_64 => if (__zy_is_wasm) "" else if (@import("builtin").os.tag == .windows)
    \\ .text
    \\ .globl __zy_fiber_switch
    \\ __zy_fiber_switch:
    \\ pushq %rbp
    \\ pushq %rbx
    \\ pushq %rdi
    \\ pushq %rsi
    \\ pushq %r12
    \\ pushq %r13
    \\ pushq %r14
    \\ pushq %r15
    \\ movq %gs:8, %rax
    \\ pushq %rax
    \\ movq %gs:16, %rax
    \\ pushq %rax
    \\ subq $160, %rsp
    \\ movups %xmm6, 0(%rsp)
    \\ movups %xmm7, 16(%rsp)
    \\ movups %xmm8, 32(%rsp)
    \\ movups %xmm9, 48(%rsp)
    \\ movups %xmm10, 64(%rsp)
    \\ movups %xmm11, 80(%rsp)
    \\ movups %xmm12, 96(%rsp)
    \\ movups %xmm13, 112(%rsp)
    \\ movups %xmm14, 128(%rsp)
    \\ movups %xmm15, 144(%rsp)
    \\ movq %rsp, (%rcx)
    \\ movq (%rdx), %rsp
    \\ movups 0(%rsp), %xmm6
    \\ movups 16(%rsp), %xmm7
    \\ movups 32(%rsp), %xmm8
    \\ movups 48(%rsp), %xmm9
    \\ movups 64(%rsp), %xmm10
    \\ movups 80(%rsp), %xmm11
    \\ movups 96(%rsp), %xmm12
    \\ movups 112(%rsp), %xmm13
    \\ movups 128(%rsp), %xmm14
    \\ movups 144(%rsp), %xmm15
    \\ addq $160, %rsp
    \\ popq %rax
    \\ movq %rax, %gs:16
    \\ popq %rax
    \\ movq %rax, %gs:8
    \\ popq %r15
    \\ popq %r14
    \\ popq %r13
    \\ popq %r12
    \\ popq %rsi
    \\ popq %rdi
    \\ popq %rbx
    \\ popq %rbp
    \\ retq
    // (System V: a naked function, `__zy_fiber_switch_sysv`, below.)
    else
    "",
    .aarch64 =>
    (if (@import("builtin").os.tag == .macos) " .text\n .globl ___zy_fiber_switch\n ___zy_fiber_switch:\n" else " .text\n .globl __zy_fiber_switch\n __zy_fiber_switch:\n") ++
        \\ sub sp, sp, #176
        \\ stp x19, x20, [sp, #0]
        \\ stp x21, x22, [sp, #16]
        \\ stp x23, x24, [sp, #32]
        \\ stp x25, x26, [sp, #48]
        \\ stp x27, x28, [sp, #64]
        \\ stp x29, x30, [sp, #80]
        \\ stp d8, d9, [sp, #96]
        \\ stp d10, d11, [sp, #112]
        \\ stp d12, d13, [sp, #128]
        \\ stp d14, d15, [sp, #144]
        \\ mov x9, sp
        \\ str x9, [x0]
        \\ ldr x9, [x1]
        \\ mov sp, x9
        \\ ldp x19, x20, [sp, #0]
        \\ ldp x21, x22, [sp, #16]
        \\ ldp x23, x24, [sp, #32]
        \\ ldp x25, x26, [sp, #48]
        \\ ldp x27, x28, [sp, #64]
        \\ ldp x29, x30, [sp, #80]
        \\ ldp d8, d9, [sp, #96]
        \\ ldp d10, d11, [sp, #112]
        \\ ldp d12, d13, [sp, #128]
        \\ ldp d14, d15, [sp, #144]
        \\ add sp, sp, #176
        \\ ret
    ,
    else => "",
};
comptime {
    asm (if (__zy_fused_parallel and __zy_comp_index != 0) "" else __zy_fiber_asm);
}

// x86-64 System V (Linux, macOS Intel): a naked function, no global
// assembly, which Zig's own x86 backend (debug builds) takes as LLVM does,
// and no symbol each compartment of a fused executable would define again.
const __zy_fiber_naked = @import("builtin").cpu.arch == .x86_64 and !__zy_is_wasm and @import("builtin").os.tag != .windows;
fn __zy_fiber_switch_sysv() callconv(.naked) void {
    asm volatile (
        \\ pushq %%rbp
        \\ pushq %%rbx
        \\ pushq %%r12
        \\ pushq %%r13
        \\ pushq %%r14
        \\ pushq %%r15
        \\ movq %%rsp, (%%rdi)
        \\ movq (%%rsi), %%rsp
        \\ popq %%r15
        \\ popq %%r14
        \\ popq %%r13
        \\ popq %%r12
        \\ popq %%rbx
        \\ popq %%rbp
        \\ retq
    );
}

const __ZyFiber = struct {
    const supported = __zy_fiber_naked or __zy_fiber_asm.len > 0;
    const STACK: usize = 8 << 20; // como la pila de un hilo; se reserva, no se ocupa

    const Ctx = extern struct { sp: usize = 0 };
    // (Elsewhere the global assembly's symbol.)
    const __zy_fiber_switch: *const fn (*Ctx, *Ctx) callconv(.c) void = if (__zy_fiber_naked) @ptrCast(&__zy_fiber_switch_sysv) else @extern(*const fn (*Ctx, *Ctx) callconv(.c) void, .{ .name = "__zy_fiber_switch" });

    const Fiber = struct {
        ctx: Ctx = .{},
        stack: []u8 = &.{},
        trec: *__ZyTRec,
        go: *const fn (*anyopaque) void,
        arg: *anyopaque,
        tid: usize, // su entrada en la tabla de hilos
        done: bool = false,
        ready: bool = true,
        /// Ya entró en `entry` (la primera entrada pasa la fibra por `starting`).
        started: bool = false,
        /// Los marcos de su traza mientras está parada (se guardan al salir).
        depth: usize = 0,
        frames: [64]__ZyFrame = undefined,
    };

    var fibers: std.ArrayList(*Fiber) = .empty;
    /// La fibra que corre, o null si corre el programa principal.
    var current: ?*Fiber = null;
    var main_ctx: Ctx = .{};
    var main_trec: ?*__ZyTRec = null;
    var main_depth: usize = 0;
    var main_frames: [64]__ZyFrame = undefined;
    var starting: ?*Fiber = null;
    var next_rr: usize = 0;

    fn A() std.mem.Allocator {
        return std.heap.c_allocator;
    }

    /// Guardar el estado del que sale (pila para el recolector, marcos de la
    /// traza) y entrar en el otro.
    fn switchTo(to: ?*Fiber) void {
        const from = current;
        // Registros y pila del que sale, para el recolector.
        __zy_gil_park();
        const from_ctx: *Ctx = if (from) |f| &f.ctx else &main_ctx;
        if (from) |f| {
            f.depth = @min(__zy_depth, 64);
            @memcpy(f.frames[0..f.depth], __zy_frames[0..f.depth]);
        } else {
            main_depth = @min(__zy_depth, 64);
            @memcpy(main_frames[0..main_depth], __zy_frames[0..main_depth]);
        }
        const to_ctx: *Ctx = if (to) |t| &t.ctx else &main_ctx;
        if (to) |t| {
            __zy_depth = t.depth;
            @memcpy(__zy_frames[0..t.depth], t.frames[0..t.depth]);
            __zy_trec = t.trec;
        } else {
            __zy_depth = main_depth;
            @memcpy(__zy_frames[0..main_depth], main_frames[0..main_depth]);
            __zy_trec = main_trec;
        }
        current = to;
        // Sin cambio de contexto propio (WebAssembly) nunca se llega aquí;
        // así la llamada ni se genera (sería una importación sin nadie).
        if (comptime supported) __zy_fiber_switch(from_ctx, to_ctx) else unreachable;
    }

    fn entry() callconv(.c) noreturn {
        const f = starting.?;
        starting = null;
        f.go(f.arg);
        finish(f);
    }

    /// Un compartimento terminó: sus conexiones se cierran (el otro lado lo
    /// ve como la muerte de un proceso) y no se vuelve nunca a su pila.
    fn finish(f: *Fiber) noreturn {
        f.done = true;
        f.ready = false;
        __zy_threads_tab.items[f.tid].done = true;
        __ZyFu.closeOwnedBy(f);
        resumeFiber(pickReady());
        unreachable;
    }

    /// Algún compartimento terminó por una excepción sin capturar: el
    /// ejecutable acaba con estado 1, como ese proceso.
    var failed = false;

    /// Una excepción sin capturar en el compartimento actual (su traza ya
    /// está escrita): termina él, no el ejecutable.
    fn dieCurrent() noreturn {
        failed = true;
        __zy_depth = 0;
        finish(current.?);
    }

    /// Prepara la pila para que el primer cambio hacia ella entre en `entry`.
    fn spawn(go: *const fn (*anyopaque) void, arg: *anyopaque, tid: usize) void {
        if (main_trec == null) {
            if (__zy_trec == null) __zy_trec_register(__ZyGc.stack_base);
            main_trec = __zy_trec;
        }
        const f = A().create(Fiber) catch @panic("MemoryError");
        const stack = A().alignedAlloc(u8, .@"16", STACK) catch @panic("MemoryError");
        const top = (@intFromPtr(stack.ptr) + stack.len) & ~@as(usize, 15);
        // El registro de pila de la fibra para el recolector.
        const r = __ZyGc.side.create(__ZyTRec) catch @panic("MemoryError");
        r.* = .{ .base = top, .sp = top, .exc_lo = @intFromPtr(&__zy_exc), .exc_hi = @intFromPtr(&__zy_exc) + @sizeOf(ZyExc) };
        __zy_trecs.append(__ZyGc.side, r) catch @panic("MemoryError");
        f.* = .{ .trec = r, .go = go, .arg = arg, .tid = tid, .stack = stack };
        f.ctx.sp = prepare(stack, @intFromPtr(&entry));
        fibers.append(A(), f) catch @panic("MemoryError");
    }

    /// Deja en lo alto de `stack` el marco que `__zy_fiber_switch` espera
    /// encontrar, con la vuelta a `go`: el primer cambio hacia esa pila entra
    /// en `go`. Devuelve el puntero de pila inicial. Lo usan los
    /// compartimentos y las tareas de asyncio (rt_async.zig).
    fn prepare(stack: []u8, go: usize) usize {
        const top = (@intFromPtr(stack.ptr) + stack.len) & ~@as(usize, 15);
        const arch = @import("builtin").cpu.arch;
        if (arch == .x86_64 and @import("builtin").os.tag == .windows) {
            // 160 B de xmm, límite y base de la pila, 8 registros, la vuelta
            // a `go` y, encima, los 32 B de sombra que Win64 da al llamado.
            const frame: [*]usize = @ptrFromInt(top - 288);
            @memset(frame[0..36], 0);
            frame[20] = @intFromPtr(stack.ptr); // gs:[0x10], límite
            frame[21] = top; // gs:[8], base
            frame[30] = go;
            return top - 288;
        } else if (arch == .x86_64) {
            const words: [*]usize = @ptrFromInt(top - 8 * 8);
            for (0..6) |k| words[k] = 0;
            words[6] = go;
            words[7] = 0;
            return top - 8 * 8;
        } else {
            const frame: [*]usize = @ptrFromInt(top - 176);
            @memset(frame[0..22], 0);
            frame[11] = go; // x30: la vuelta
            return top - 176;
        }
    }

    /// La siguiente fibra lista (en orden circular), o null.
    fn pickReady() ?*Fiber {
        const n = fibers.items.len;
        var k: usize = 0;
        while (k < n) : (k += 1) {
            const f = fibers.items[(next_rr + k) % n];
            if (f.ready and !f.done and f != current) {
                next_rr = (next_rr + k + 1) % n;
                return f;
            }
        }
        return null;
    }

    /// `join` de un compartimento desde el programa principal: corre las
    /// fibras hasta que termine.
    fn runUntil(tid: usize) void {
        while (!__zy_threads_tab.items[tid].done) {
            const f = pickReady() orelse {
                __zy_write_stderr("fusion: every program is waiting and none can wake the others (deadlock)\n");
                { __zy_stdout_flush(); std.process.exit(1); }
            };
            resumeFiber(f);
        }
    }

    /// Entrar en `to` (null: el programa principal). La primera vez, por
    /// `entry`.
    fn resumeFiber(to: ?*Fiber) void {
        if (to) |t| {
            if (!t.started) {
                t.started = true;
                starting = t;
            }
        }
        switchTo(to);
    }

    /// La fibra actual espera (alguien la marcará lista): cede a otra lista
    /// o al programa principal.
    fn block() void {
        current.?.ready = false;
        resumeFiber(pickReady());
    }

    /// Entrega directa: `to` esperaba lo que acabamos de enviar; se salta a
    /// su código y la actual queda lista para seguir después.
    fn handoff(to: *Fiber) void {
        to.ready = true;
        if (current == null) return; // desde el principal: la despertará el planificador
        resumeFiber(to);
    }

    /// Ceder el turno sin esperar a nada.
    fn yield() void {
        if (current == null) return;
        if (pickReady()) |o| resumeFiber(o);
    }
};

// ── Compartimentos en WebAssembly (JSPI) ─────────────────────────────
//
// WebAssembly no deja cambiar de pila desde el propio módulo. Cada
// compartimento corre en una llamada distinta a la exportación
// `zy_comp_run(i)`, que el entorno (Node o el navegador) envuelve con
// `WebAssembly.promising`: cada una tiene su pila suspendible. Esperar
// (nada que leer, nadie escuchando todavía) es llamar al import
// `zy_wait`, envuelto con `WebAssembly.Suspending`: la pila de ese
// compartimento se suspende hasta que otro envía o cierra algo
// (`zy_notify`). Todo en una sola memoria, sin hilos ni sockets.
const __zy_wasm_fused = __zy_is_wasm and __zy_fused;
/// Compartimentos de wasm en hilos (Workers con memoria compartida): si se
/// compila con atómicas (el CLI lo hace con `ZY_WASM_THREADS=1`).
const __zy_wasm_threads = __zy_wasm_fused and std.Target.wasm.featureSetHas(@import("builtin").cpu.features, .atomics);

const __ZyWasmComp = struct {
    const Comp = struct { go: *const fn (*anyopaque) void, arg: *anyopaque, tid: usize };
    var comps: std.ArrayList(Comp) = .empty;
    /// El compartimento que corre (se restaura al volver de una espera:
    /// las pilas se entrelazan).
    var current: usize = 0;
    /// Los marcos de la traza de cada compartimento mientras espera.
    var saved_depth: [64]usize = @splat(0);
    var saved_frames: [64][16]__ZyFrame = undefined;

    const imp = struct {
        /// Suspende la pila del compartimento `me` hasta que lo despierten.
        extern "env" fn zy_wait(me: u32) void;
        /// Despierta a todos los que esperan (una conexión, un cierre).
        extern "env" fn zy_notify() void;
        /// Despierta solo al compartimento `i` (un envío a quien espera ese
        /// canal): los demás no se reanudan para nada.
        extern "env" fn zy_notify_one(i: u32) void;
        /// Lanza una excepción de JavaScript: deshace la pila de este
        /// compartimento hasta su `zy_comp_run`.
        extern "env" fn zy_comp_die() void;
    };
    /// Dentro de `zy_comp_run` (no en el programa principal).
    var in_comp = false;

    /// Una excepción sin capturar en el compartimento actual (la traza ya
    /// está escrita): termina él, no el programa.
    fn die() noreturn {
        // Its connections close now, as a process's sockets do when it
        // exits: what another compartment does next sees them closed.
        __ZyFu.closeOwnedByWasm(current);
        imp.zy_comp_die();
        unreachable;
    }

    /// El entorno avisa de que el compartimento `i` murió: sus conexiones
    /// se cierran.
    fn closed(i: u32) callconv(.c) void {
        __zy_threads_tab.items[comps.items[i].tid].done = true;
        __ZyFu.closeOwnedByWasm(i);
        notify();
        // Con hilos, el que murió tenía el turno: pasa al siguiente.
        if (comptime __zy_wasm_threads) Th.finish(i);
    }

    fn add(go: *const fn (*anyopaque) void, arg: *anyopaque, tid: usize) void {
        comps.append(std.heap.c_allocator, .{ .go = go, .arg = arg, .tid = tid }) catch @panic("MemoryError");
    }

    /// Each compartment's own stack in the linear memory (JSPI): JSPI
    /// suspends a compartment's wasm stack but not that one, which
    /// `__stack_pointer` makes one for all; another compartment that ran
    /// deeper while it waited would write over its frames. (With threads,
    /// each Worker's instance has its own: `zy_set_stack`.)
    const comp_stack: usize = 8 << 20;
    inline fn getSp() [*]u8 {
        return asm (
            \\ global.get __stack_pointer
            \\ local.set %[sp]
            : [sp] "=r" (-> [*]u8),
        );
    }
    inline fn setSp(sp: [*]u8) void {
        asm volatile (
            \\ local.get %[sp]
            \\ global.set __stack_pointer
            :
            : [sp] "r" (sp),
        );
    }

    /// Esperar a que otro compartimento haga algo (suspende esta pila).
    fn wait() void {
        const me = current;
        const d = @min(__zy_depth, 16);
        if (me < 64) {
            saved_depth[me] = d;
            @memcpy(saved_frames[me][0..d], __zy_frames[0..d]);
        }
        if (comptime __zy_wasm_threads) {
            Th.wait(me);
        } else {
            // (Its stack pointer back: another compartment ran meanwhile.)
            const sp = getSp();
            imp.zy_wait(@intCast(me));
            setSp(sp);
        }
        current = me;
        if (me < 64) {
            __zy_depth = saved_depth[me];
            @memcpy(__zy_frames[0..saved_depth[me]], saved_frames[me][0..saved_depth[me]]);
        }
    }

    fn notify() void {
        if (comptime __zy_wasm_threads) return Th.notifyAll();
        if (comptime __zy_wasm_fused) imp.zy_notify();
    }

    fn notifyOne(i: usize) void {
        if (comptime __zy_wasm_threads) return Th.notifyOne(i);
        if (comptime __zy_wasm_fused) imp.zy_notify_one(@intCast(i));
    }

    // ── Compartimentos en hilos (Workers con memoria compartida) ──────
    //
    // Experimento E16 (docs/INVESTIGACION_BYPASS.md §9.4f): cada
    // compartimento corre en su propio Worker, con la misma memoria. Uno
    // solo corre a la vez —el turno (`go[i]`) hace de GIL—, así que el
    // runtime de un hilo sigue valiendo tal cual. Esperar es pasar el turno
    // al siguiente listo y dormir en la palabra propia (primero girando: la
    // respuesta suele llegar en décimas de microsegundo). Todo dentro de
    // wasm: sin promesas ni bucle de eventos.
    const Th = struct {
        const MAX = 64;
        const READY: u8 = 0;
        const WAITING: u8 = 1;
        const DONE: u8 = 2;
        /// El turno de cada compartimento: 1 = le toca.
        var go: [MAX]u32 align(64) = @splat(0);
        var state: [MAX]u8 = @splat(READY);
        /// Vueltas de espera activa antes de dormir en la palabra.
        const SPIN: u32 = 20000;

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

        /// Esperar el turno.
        fn acquire(me: usize) void {
            var i: u32 = 0;
            while (i < SPIN) : (i += 1) {
                if (@atomicLoad(u32, &go[me], .acquire) == 1) break;
                std.atomic.spinLoopHint();
            } else {
                while (@atomicLoad(u32, &go[me], .acquire) != 1) futexWait(&go[me], 0);
            }
            @atomicStore(u32, &go[me], 0, .monotonic);
        }

        /// Dar el turno al siguiente compartimento listo (en orden, desde el
        /// que lo suelta). false: no hay ninguno.
        fn handoff(from: usize) bool {
            const n = comps.items.len;
            var k: usize = 1;
            while (k <= n) : (k += 1) {
                const j = (from + k) % n;
                if (@atomicLoad(u8, &state[j], .acquire) == READY) {
                    @atomicStore(u32, &go[j], 1, .release);
                    futexWake(&go[j]);
                    return true;
                }
            }
            return false;
        }

        fn wait(me: usize) void {
            @atomicStore(u8, &state[me], WAITING, .release);
            if (!handoff(me)) {
                // Nadie más puede correr: si todos esperan, bloqueo mutuo.
                __zy_write_stderr("fusion: every program is waiting and none can wake the others (deadlock)\n");
                { __zy_stdout_flush(); std.process.exit(1); }
            }
            acquire(me);
        }

        fn notifyOne(i: usize) void {
            if (i < MAX and @atomicLoad(u8, &state[i], .acquire) == WAITING)
                @atomicStore(u8, &state[i], READY, .release);
        }

        fn notifyAll() void {
            for (comps.items, 0..) |_, i| Th.notifyOne(i);
        }

        /// Un compartimento terminó: el turno pasa al siguiente.
        fn finish(me: usize) void {
            @atomicStore(u8, &state[me], DONE, .release);
            _ = handoff(me);
        }
    };

    fn count() callconv(.c) u32 {
        return @intCast(comps.items.len);
    }

    fn run(i: u32) callconv(.c) void {
        // Con hilos: esperar el turno (el primero lo tiene de entrada).
        if (comptime __zy_wasm_threads) Th.acquire(i);
        // With JSPI, a stack of its own (`comp_stack`).
        const entry_sp = if (comptime __zy_wasm_threads) {} else getSp();
        if (comptime !__zy_wasm_threads) {
            const st = std.heap.c_allocator.alignedAlloc(u8, .@"16", comp_stack) catch @panic("MemoryError");
            setSp(st.ptr + st.len);
        }
        defer if (comptime !__zy_wasm_threads) setSp(entry_sp);
        current = i;
        in_comp = true;
        __zy_depth = 0;
        const c = comps.items[i];
        c.go(c.arg);
        __zy_threads_tab.items[c.tid].done = true;
        __ZyFu.closeOwnedByWasm(i);
        notify();
        if (comptime __zy_wasm_threads) Th.finish(i);
    }

    /// Con hilos: el primer compartimento tiene el turno (lo llama el
    /// anfitrión tras `_start`, antes de lanzar los Workers).
    fn threadsInit() callconv(.c) void {
        if (comptime __zy_wasm_threads) @atomicStore(u32, &Th.go[0], 1, .release);
    }

    comptime {
        if (__zy_wasm_fused) {
            @export(&count, .{ .name = "zy_comp_count" });
            @export(&run, .{ .name = "zy_comp_run" });
            @export(&closed, .{ .name = "zy_comp_closed" });
        }
        if (__zy_wasm_threads) {
            @export(&threadsInit, .{ .name = "zy_threads_init" });
        }
    }
};

/// Las tablas de canales: una sola para todo el ejecutable. En la fusión en
/// paralelo cada compartimento es su propio archivo Zig con su runtime (cli:
/// `fusionParallel`): todos usan la del compartimento 0, que la raíz
/// (`main.zig`) publica como `__zy_fu`.
const __ZyFu = if (__zy_fused_parallel and __zy_comp_index != 0) @import("root").__zy_fu else __ZyFuImpl;

/// En la fusión en paralelo: el compartimento que corre en este hilo (lo
/// pone la raíz al lanzarlo). Dueño de las conexiones que abre.
pub threadlocal var __zy_par_self: usize = std.math.maxInt(usize);

pub const __ZyFuImpl = struct {
    const Pipe = struct {
        m: __ZyMutex = .{},
        c: __ZyCond = .{},
        chunks: std.ArrayList([]const u8) = .empty,
        head: usize = 0, // primer trozo sin leer entero
        off: usize = 0, // bytes ya leídos de ese trozo
        /// El escritor cerró: 1 fin de flujo, 2 reinicio.
        writer_closed: u8 = 0,
        reader_closed: bool = false,
        /// La fibra que espera leer de aquí (modo fibras).
        waiter: ?*__ZyFiber.Fiber = null,
        /// El compartimento de wasm que espera leer de aquí, si alguno.
        waiter_wasm: usize = std.math.maxInt(usize),

        fn unread(p: *Pipe) bool {
            return p.head < p.chunks.items.len;
        }
    };
    const End = struct {
        in: *Pipe,
        out: *Pipe,
        reset: bool = false,
        /// El compartimento que lo usa: al terminar, sus conexiones se
        /// cierran (el otro lado lo ve como la muerte de un proceso).
        owner: ?*__ZyFiber.Fiber = null,
        /// Lo mismo en WebAssembly (índice del compartimento).
        owner_wasm: usize = std.math.maxInt(usize),
    };
    const Listener = struct {
        port: u16,
        m: __ZyMutex = .{},
        c: __ZyCond = .{},
        pending: std.ArrayList(c_int) = .empty,
        closed: bool = false,
        waiter: ?*__ZyFiber.Fiber = null,
    };

    /// ¿Corre en una fibra? Entonces todo pasa en un solo hilo: nada de
    /// cerrojos, y esperar es ceder el turno.
    inline fn fib() bool {
        return __ZyFiber.supported and __ZyFiber.current != null;
    }

    /// Despierta (sin cambiar de fibra) a quien esperaba en `w`.
    fn wake(w: *?*__ZyFiber.Fiber) void {
        if (w.*) |f| {
            f.ready = true;
            w.* = null;
        }
    }

    /// Al terminar un compartimento, sus conexiones se cierran.
    pub fn closeOwnedBy(f: *__ZyFiber.Fiber) void {
        var fds = std.ArrayList(c_int).empty;
        defer fds.deinit(std.heap.c_allocator);
        var it = ends.iterator();
        while (it.next()) |kv| {
            if (kv.value_ptr.*.owner == f) fds.append(std.heap.c_allocator, kv.key_ptr.*) catch {};
        }
        for (fds.items) |fd| _ = close(fd);
    }

    pub fn closeOwnedByWasm(i: usize) void {
        var fds = std.ArrayList(c_int).empty;
        defer fds.deinit(std.heap.c_allocator);
        var it = ends.iterator();
        while (it.next()) |kv| {
            if (kv.value_ptr.*.owner_wasm == i) fds.append(std.heap.c_allocator, kv.key_ptr.*) catch {};
        }
        for (fds.items) |fd| _ = close(fd);
    }

    // Las tablas viven en el montón recogido y cuelgan de estas globales:
    // el recolector las ve (y todo lo que cuelga de ellas).
    var mu: __ZyMutex = .{};
    var bound: std.AutoHashMapUnmanaged(c_int, u16) = .empty;
    var ports: std.AutoHashMapUnmanaged(u16, *Listener) = .empty;
    var listeners: std.AutoHashMapUnmanaged(c_int, *Listener) = .empty;
    var ends: std.AutoHashMapUnmanaged(c_int, *End) = .empty;

    fn A() std.mem.Allocator {
        // En paralelo varios hilos las tocan: el montón de intercambio es
        // `malloc` (el recogido de cada compartimento es solo suyo).
        if (comptime __zy_fused_parallel) return std.heap.c_allocator;
        return __zy_coll_alloc();
    }

    /// Soltar el GIL mientras se espera un canal (no en paralelo: cada
    /// compartimento tiene el suyo y estas tablas son de todos).
    inline fn blockBegin() void {
        if (comptime !__zy_fused_parallel) __zy_gil_begin_blocking();
    }
    inline fn blockEnd() void {
        if (comptime !__zy_fused_parallel) __zy_gil_end_blocking();
    }

    fn local(host: []const u8) bool {
        return host.len == 0 or std.mem.eql(u8, host, "127.0.0.1") or
            std.mem.eql(u8, host, "localhost") or std.mem.eql(u8, host, "0.0.0.0");
    }

    /// Un descriptor que sirve de identidad a un extremo aceptado (un socket
    /// del sistema sin dirección ni conexión: no expone nada).
    fn token() c_int {
        // En WebAssembly no hay sockets del sistema: basta un número único.
        if (comptime __zy_is_wasm) {
            next_fake += 1;
            return next_fake;
        }
        return __zy_c_socket(2, 1, 0);
    }
    var next_fake: c_int = 1 << 20;

    // ── servidor ──────────────────────────────────────────────────────
    pub fn bind(fd: c_int, host: []const u8, port: i64) bool {
        if (comptime !__zy_fused) return false;
        if (!local(host) or port <= 0 or port > 65535) return false;
        mu.lock();
        defer mu.unlock();
        bound.put(A(), fd, @intCast(port)) catch return false;
        return true;
    }

    pub fn listen(fd: c_int) bool {
        if (comptime !__zy_fused) return false;
        mu.lock();
        defer mu.unlock();
        const port = bound.get(fd) orelse return false;
        const l = A().create(Listener) catch return false;
        l.* = .{ .port = port };
        ports.put(A(), port, l) catch return false;
        listeners.put(A(), fd, l) catch return false;
        // Quien esperaba para conectar a este puerto puede seguir.
        __ZyWasmComp.notify();
        return true;
    }

    /// El descriptor de la próxima conexión de otro compartimento, o null si
    /// `fd` no es un puerto interno.
    pub fn accept(fd: c_int) ?c_int {
        if (comptime !__zy_fused) return null;
        mu.lock();
        const l = listeners.get(fd);
        mu.unlock();
        const lis = l orelse return null;
        if (comptime __zy_wasm_fused) {
            while (lis.pending.items.len == 0) __ZyWasmComp.wait();
            const t = lis.pending.orderedRemove(0);
            if (ends.get(t)) |e| e.owner_wasm = __ZyWasmComp.current;
            return t;
        }
        if (fib()) {
            while (lis.pending.items.len == 0) {
                lis.waiter = __ZyFiber.current;
                __ZyFiber.block();
            }
            const t = lis.pending.orderedRemove(0);
            if (ends.get(t)) |e| e.owner = __ZyFiber.current;
            return t;
        }
        blockBegin();
        lis.m.lock();
        while (lis.pending.items.len == 0) lis.c.wait(&lis.m);
        const t = lis.pending.orderedRemove(0);
        lis.m.unlock();
        blockEnd();
        // En paralelo, la conexión es del compartimento que acepta.
        if (comptime __zy_fused_parallel) {
            mu.lock();
            if (ends.get(t)) |e| e.owner_wasm = __zy_par_self;
            mu.unlock();
        }
        return t;
    }

    // ── cliente ───────────────────────────────────────────────────────
    /// Conecta con el compartimento que escucha en `port`. Los
    /// compartimentos arrancan a la vez: si todavía nadie escucha, se le da
    /// un momento (hasta 2 s) antes de ir al sistema.
    pub fn connect(fd: c_int, host: []const u8, port: i64) bool {
        if (comptime !__zy_fused) return false;
        if (!local(host) or port <= 0 or port > 65535) return false;
        const p: u16 = @intCast(port);
        var lis: ?*Listener = null;
        var waited: u32 = 0;
        while (true) {
            mu.lock();
            lis = ports.get(p);
            mu.unlock();
            if (lis != null or waited >= 2000) break;
            if (comptime __zy_wasm_fused) {
                __ZyWasmComp.wait();
            } else if (fib()) {
                // Que corran los demás compartimentos (el que va a escuchar).
                if (__ZyFiber.pickReady() == null) break;
                __ZyFiber.yield();
            } else {
                blockBegin();
                __zy_sleep_raw(0.001);
                blockEnd();
            }
            waited += 1;
        }
        const l = lis orelse return false;
        const a = A().create(Pipe) catch return false; // cliente → servidor
        const b = A().create(Pipe) catch return false; // servidor → cliente
        a.* = .{};
        b.* = .{};
        const cli = A().create(End) catch return false;
        const srv = A().create(End) catch return false;
        cli.* = .{ .in = b, .out = a, .owner = __ZyFiber.current, .owner_wasm = if (__zy_wasm_fused) __ZyWasmComp.current else if (__zy_fused_parallel) __zy_par_self else std.math.maxInt(usize) };
        srv.* = .{ .in = a, .out = b };
        const t = token();
        mu.lock();
        ends.put(A(), fd, cli) catch {};
        ends.put(A(), t, srv) catch {};
        mu.unlock();
        if (comptime __zy_wasm_fused) {
            l.pending.append(A(), t) catch {};
            __ZyWasmComp.notify();
            return true;
        }
        if (fib()) {
            l.pending.append(A(), t) catch {};
            if (l.waiter) |w| {
                l.waiter = null;
                __ZyFiber.handoff(w); // el servidor acepta ya
            }
            return true;
        }
        l.m.lock();
        l.pending.append(A(), t) catch {};
        l.m.unlock();
        l.c.signal();
        return true;
    }

    // ── datos ─────────────────────────────────────────────────────────
    pub fn get(fd: c_int) ?*End {
        if (comptime !__zy_fused) return null;
        mu.lock();
        defer mu.unlock();
        return ends.get(fd);
    }

    /// false: el otro lado ya reinició la conexión (el envío falla).
    pub fn send(e: *End, data: []const u8) bool {
        const p = e.out;
        if (comptime __zy_wasm_fused) {
            if (e.reset) return false;
            if (p.reader_closed) {
                e.reset = true;
                return true;
            }
            const copy = A().dupe(u8, data) catch @panic("MemoryError");
            p.chunks.append(A(), copy) catch @panic("MemoryError");
            // Solo al que espera este canal (si alguno): los demás
            // compartimentos no se reanudan para volver a dormirse.
            if (p.waiter_wasm != std.math.maxInt(usize)) {
                const w = p.waiter_wasm;
                p.waiter_wasm = std.math.maxInt(usize);
                __ZyWasmComp.notifyOne(w);
            }
            return true;
        }
        const single = fib();
        if (!single) p.m.lock();
        if (e.reset) {
            if (!single) p.m.unlock();
            return false;
        }
        if (p.reader_closed) {
            // Como TCP: este envío "sale"; lo siguiente es el reinicio.
            e.reset = true;
            if (!single) p.m.unlock();
            return true;
        }
        // Una copia (el compilador puede soltar `data` al volver): el
        // receptor recibe un trozo que es solo suyo.
        const copy = A().dupe(u8, data) catch @panic("MemoryError");
        p.chunks.append(A(), copy) catch @panic("MemoryError");
        if (single) {
            // Entrega directa: si el otro compartimento espera esto, se salta
            // a su código ahora mismo.
            if (p.waiter) |w| {
                p.waiter = null;
                __ZyFiber.handoff(w);
            }
            return true;
        }
        p.m.unlock();
        p.c.signal();
        return true;
    }

    /// Hasta `max` bytes (espera si no hay). "" al fin del flujo; null si la
    /// conexión se reinició.
    pub fn recv(e: *End, max: usize) ?[]const u8 {
        if (e.reset) return null;
        const p = e.in;
        if (comptime __zy_wasm_fused) {
            while (!p.unread() and p.writer_closed == 0) {
                p.waiter_wasm = __ZyWasmComp.current;
                __ZyWasmComp.wait();
            }
            p.waiter_wasm = std.math.maxInt(usize);
            return take(p, max);
        }
        if (fib()) {
            while (!p.unread() and p.writer_closed == 0) {
                p.waiter = __ZyFiber.current;
                __ZyFiber.block();
            }
            return take(p, max);
        }
        blockBegin();
        // En paralelo el otro compartimento corre en otro núcleo y suele
        // contestar en décimas de microsegundo: primero se gira (sin
        // cerrojo: solo se mira si hay algo), luego se duerme.
        if (comptime __zy_fused_parallel) {
            var spin: u32 = 0;
            while (spin < 20000) : (spin += 1) {
                if (@atomicLoad(usize, &p.chunks.items.len, .acquire) > @atomicLoad(usize, &p.head, .monotonic) or
                    @atomicLoad(u8, &p.writer_closed, .acquire) != 0) break;
                std.atomic.spinLoopHint();
            }
        }
        p.m.lock();
        while (!p.unread() and p.writer_closed == 0) p.c.wait(&p.m);
        defer {
            p.m.unlock();
            blockEnd();
        }
        return take(p, max);
    }

    /// Lo que se puede leer ahora de `p` (hay datos o está cerrada).
    fn take(p: *Pipe, max: usize) ?[]const u8 {
        if (!p.unread()) return if (p.writer_closed == 2) null else "";
        const ch = p.chunks.items[p.head];
        const rest = ch[p.off..];
        if (p.off == 0 and rest.len <= max) {
            // El trozo entero, tal cual (es solo de este lado).
            p.head += 1;
            return ch;
        }
        const n = @min(rest.len, max);
        const out = A().dupe(u8, rest[0..n]) catch @panic("MemoryError");
        p.off += n;
        if (p.off == ch.len) {
            p.head += 1;
            p.off = 0;
            if (comptime __zy_fused_parallel) A().free(ch);
        }
        return out;
    }

    pub fn close(fd: c_int) bool {
        if (comptime !__zy_fused) return false;
        mu.lock();
        const le = listeners.fetchRemove(fd);
        const ee = ends.fetchRemove(fd);
        if (le) |kv| _ = ports.remove(kv.value.port);
        _ = bound.remove(fd);
        mu.unlock();
        if (le != null) {
            _ = __zy_c_sock_close(fd);
            return true;
        }
        const e = (ee orelse return false).value;
        // Cerrar con datos sin leer es un reinicio para el otro lado.
        e.in.m.lock();
        const unread = e.in.unread();
        e.in.reader_closed = true;
        e.in.m.unlock();
        e.in.c.signal();
        e.out.m.lock();
        e.out.writer_closed = if (unread) 2 else 1;
        e.out.m.unlock();
        e.out.c.signal();
        // En modo fibras, quien esperaba en el otro extremo pasa a estar
        // listo (verá el fin de flujo o el reinicio).
        wake(&e.out.waiter);
        wake(&e.in.waiter);
        __ZyWasmComp.notify();
        _ = __zy_c_sock_close(fd);
        return true;
    }
};
