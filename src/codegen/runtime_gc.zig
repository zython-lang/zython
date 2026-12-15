// El montón de Zython y su recolector (nivel 2 de memoria).
//
// El compilador libera lo que demuestra muerto (nivel 1: locales, temporales,
// campos de un solo dueño...). Lo que no puede demostrar —un objeto que salió
// de una lista, un grafo con ciclos, el valor pisado en un diccionario— lo
// recoge este recolector de marcado y barrido. Ver la comparación con el
// conteo de referencias en TODO.md (sección 1).
//
// El montón:
//   - Páginas de 64 KB. Una página pequeña guarda objetos de un solo tamaño
//     (16 a 2048 bytes); un objeto mayor ocupa páginas contiguas enteras.
//   - Metadatos fuera de las páginas, en una tabla indexada por número de
//     página: saber si una palabra apunta a un objeto es una resta, un
//     desplazamiento y una división.
//   - Reservar y liberar es sacar/meter en la lista de libres de su tamaño,
//     igual de rápido que el pool que reemplaza.
//
// El recolector es conservador: toma como puntero cualquier palabra que caiga
// dentro de un objeto vivo del montón (así un puntero interior —una vista de
// una cadena, un entero grande etiquetado— mantiene vivo su objeto). Nunca
// libera de menos; como mucho retiene de más lo que parece apuntado.
//
// Raíces: `.data`/`.bss` del programa, la excepción en curso (`threadlocal`),
// y la pila y los registros del hilo que recoge. Con hilos, cada uno guarda
// su pila y sus registros al soltar el GIL. En WebAssembly las variables viven
// en locales de wasm, que nadie puede leer: allí solo se recoge al volver a
// JavaScript, cuando no queda nada del programa en la pila.
//
// Cuándo: cuando lo vivo duplica lo que quedó tras la recolección anterior
// (con un mínimo). Un programa cuyo nivel 1 ya lo libera todo no llega nunca.

pub const text =
    \\// ---- Montón y recolector (runtime_gc.zig) ----
    \\const __ZyGc = struct {
    \\    const SHIFT = 16;
    \\    const PAGE: usize = 1 << SHIFT;
    \\    const MAX_SMALL: usize = 2048;
    \\    /// Región reservada en nativo (memoria virtual; solo ocupa lo que se toca).
    \\    const REGION: usize = 64 << 30;
    \\    const MAX_PAGES: usize = if (__zy_is_wasm) 65536 else REGION >> SHIFT;
    \\    /// Las páginas de la región que se consiguió reservar.
    \\    var max_pages: usize = MAX_PAGES;
    \\    const classes = [_]u32{ 16, 32, 48, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512, 640, 768, 896, 1024, 1280, 1536, 1792, 2048 };
    \\    const NC = classes.len;
    \\    /// Una lista de libres por clase y por "atómico": un objeto sin punteros
    \\    /// (floats, texto, listas de números) vive en páginas que se marcan sin
    \\    /// recorrerlas. La lista `l` es la clase `l % NC`; atómica si `l >= NC`.
    \\    const NL = 2 * NC;
    \\    inline fn listSize(l: usize) usize {
    \\        return classes[if (l >= NC) l - NC else l];
    \\    }
    \\    /// ¿Puede un valor de tipo T contener un puntero al montón? (Un `ZyInt`
    \\    /// sí: un entero grande es un puntero etiquetado.)
    \\    fn ptrFree(comptime T: type) bool {
    \\        if (T == ZyInt) return false;
    \\        return switch (@typeInfo(T)) {
    \\            .int, .float, .bool, .@"enum", .void, .comptime_int, .comptime_float => true,
    \\            .array => |a| ptrFree(a.child),
    \\            .vector => true,
    \\            .optional => |o| ptrFree(o.child),
    \\            .@"struct" => |s| blk: {
    \\                if (s.layout == .@"packed") break :blk false;
    \\                inline for (s.fields) |f| {
    \\                    if (!ptrFree(f.type)) break :blk false;
    \\                }
    \\                break :blk true;
    \\            },
    \\            else => false,
    \\        };
    \\    }
    \\    const class_of: [MAX_SMALL / 16 + 1]u8 = blk: {
    \\        @setEvalBranchQuota(20000);
    \\        var t: [MAX_SMALL / 16 + 1]u8 = undefined;
    \\        for (&t, 0..) |*e, i| {
    \\            var c: usize = 0;
    \\            while (classes[c] < i * 16) c += 1;
    \\            e.* = c;
    \\        }
    \\        break :blk t;
    \\    };
    \\    /// División exacta por el tamaño de hueco con una multiplicación: para
    \\    /// x < 2^16 y d < 2^L, `(x * ceil(2^(16+L) / d)) >> (16+L)` es `x / d`.
    \\    const recip = blk: {
    \\        var m: [NC]u64 = undefined;
    \\        var s: [NC]u6 = undefined;
    \\        for (classes, 0..) |d, i| {
    \\            var l: u6 = 0;
    \\            while ((@as(u64, 1) << l) < d) l += 1;
    \\            s[i] = 16 + l;
    \\            m[i] = ((@as(u64, 1) << s[i]) + d - 1) / d;
    \\        }
    \\        break :blk .{ m, s };
    \\    };
    \\    /// El hueco de la página al que cae `off`, para la lista `l`.
    \\    inline fn slotOf(off: usize, l: usize) usize {
    \\        const c = if (l >= NC) l - NC else l;
    \\        return @intCast((@as(u64, off) * recip[0][c]) >> recip[1][c]);
    \\    }
    \\    /// Palabras de 64 bits necesarias para el mapa de bits de cada clase (1..64).
    \\    const class_words: [NC]usize = blk: {
    \\        var t: [NC]usize = undefined;
    \\        for (classes, 0..) |sz, i| t[i] = ((PAGE / sz) + 63) >> 6;
    \\        break :blk t;
    \\    };
    \\    inline fn listWords(l: usize) usize {
    \\        return class_words[if (l >= NC) l - NC else l];
    \\    }
    \\    const NO_PAGE: u32 = std.math.maxInt(u32);
    \\    const Kind = enum(u8) { none, small, large, cont };
    \\    const Meta = struct {
    \\        kind: Kind = .none,
    \\        /// Páginas pequeñas: la lista (clase + atómica) de sus huecos.
    \\        class: u8 = 0,
    \\        /// Marcado: en grandes, el bloque vive; en pequeñas, al menos un hueco vivió.
    \\        marked: bool = false,
    \\        /// Sin punteros dentro: se marca sin recorrer.
    \\        atomic: bool = false,
    \\        /// Páginas pequeñas: falso si aún esperan barrido perezoso en `sweep_head`.
    \\        swept: bool = true,
    \\        /// Páginas pequeñas: huecos ya repartidos. Grandes: páginas que ocupa.
    \\        n: u32 = 0,
    \\        /// Continuación de un objeto grande: su primera página.
    \\        first: u32 = 0,
    \\        /// Siguiente página pendiente de barrido perezoso de la misma clase.
    \\        sweep_next: u32 = NO_PAGE,
    \\        /// Páginas pequeñas: bits de ocupado (`[0..w]`) y de marcado (`[w..2*w]`).
    \\        bits: ?[*]u64 = null,
    \\    };
    \\
    \\    var base: usize = 0;
    \\    var meta: [*]Meta = undefined;
    \\    /// Páginas usadas (nativo: la siguiente página nueva de la región).
    \\    var top: usize = 0;
    \\    var ready = false;
    \\    var free_head: [NL]usize = .{0} ** NL;
    \\    var bump: [NL]usize = .{0} ** NL;
    \\    var bump_end: [NL]usize = .{0} ** NL;
    \\    /// True cuando la página actual de `bump[l]` vino recién del sistema (ya a cero).
    \\    var bump_zeroed: [NL]bool = .{false} ** NL;
    \\    /// Páginas pequeñas pendientes de barrido perezoso por clase.
    \\    var sweep_head: [NL]u32 = .{NO_PAGE} ** NL;
    \\    /// Caché de segmentos estáticos escribibles (`.data`/`.bss`) calculados una vez.
    \\    var static_roots: [16][2]usize = undefined;
    \\    var static_roots_len: usize = 0;
    \\    var static_roots_ready = false;
    \\    /// El `ptr` del asignador de reservas sin punteros (texto, números).
    \\    var atomic_tag: u8 = 0;
    \\    /// Un bit por página ya usada alguna vez que ahora está libre. Sirve
    \\    /// para páginas sueltas y para tramos contiguos (objetos grandes).
    \\    var free_bits: std.ArrayList(u64) = .empty;
    \\    var free_count: usize = 0;
    \\    var free_hint: usize = 0;
    \\    /// Páginas libres cuya memoria ya se devolvió al sistema.
    \\    var cold_bits: std.ArrayList(u64) = .empty;
    \\    var cold_count: usize = 0;
    \\    /// Las páginas libres al terminar la recolección anterior: solo lo que
    \\    /// sigue libre una recolección después se devuelve al sistema. Un búfer
    \\    /// que se libera y se vuelve a pedir en cada vuelta nunca paga los
    \\    /// fallos de página de nuevo.
    \\    var aged_bits: std.ArrayList(u64) = .empty;
    \\    var live: usize = 0;
    \\    var next_gc: usize = 8 << 20;
    \\    var min_gc: usize = 8 << 20;
    \\    /// Se recoge cuando lo reservado llega a `factor` veces lo que quedó
    \\    /// vivo (`ZY_GC_FACTOR`).
    \\    /// 3 (como `GOGC=200`): con 2, un programa con mucho vivo de larga
    \\    /// vida (un árbol grande) pasaba la mitad del tiempo remarcándolo.
    \\    var factor: usize = 3;
    \\    var collecting = false;
    \\    var enabled = true;
    \\    var stats = false;
    \\    var collections: usize = 0;
    \\    var stack_base: usize = 0;
    \\
    \\    /// Metadatos y bits viven fuera del montón recogido.
    \\    const side = std.heap.c_allocator;
    \\
    \\    /// Windows no tiene `mmap`: se reserva el espacio de direcciones con
    \\    /// `VirtualAlloc` y cada página se confirma al entregarla (`newPages`).
    \\    const is_windows = @import("builtin").os.tag == .windows;
    \\    const Win = struct {
    \\        const MEM_COMMIT: u32 = 0x1000;
    \\        const MEM_RESERVE: u32 = 0x2000;
    \\        const MEM_DECOMMIT: u32 = 0x4000;
    \\        const PAGE_NOACCESS: u32 = 0x01;
    \\        const PAGE_READWRITE: u32 = 0x04;
    \\        extern "kernel32" fn VirtualAlloc(addr: ?*anyopaque, size: usize, kind: u32, protect: u32) callconv(.winapi) ?*anyopaque;
    \\        extern "kernel32" fn VirtualFree(addr: ?*anyopaque, size: usize, kind: u32) callconv(.winapi) c_int;
    \\    };
    \\
    \\    fn init() void {
    \\        if (ready) return;
    \\        ready = true;
    \\        if (__zy_is_wasm) {
    \\            const m = side.alloc(Meta, MAX_PAGES) catch @panic("MemoryError");
    \\            @memset(m, .{});
    \\            meta = m.ptr;
    \\        } else if (is_windows) {
    \\            var size: usize = REGION;
    \\            const r = while (true) {
    \\                if (Win.VirtualAlloc(null, size + PAGE, Win.MEM_RESERVE, Win.PAGE_NOACCESS)) |m| break m;
    \\                if (size <= 256 << 20) @panic("MemoryError: could not reserve the heap");
    \\                size /= 4;
    \\            };
    \\            max_pages = size >> SHIFT;
    \\            base = std.mem.alignForward(usize, @intFromPtr(r), PAGE);
    \\            const mt = Win.VirtualAlloc(null, max_pages * @sizeOf(Meta), Win.MEM_RESERVE | Win.MEM_COMMIT, Win.PAGE_READWRITE) orelse @panic("MemoryError");
    \\            meta = @ptrCast(@alignCast(mt));
    \\        } else {
    \\            const flags: std.posix.MAP = .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .NORESERVE = true };
    \\            const prot: std.posix.PROT = .{ .READ = true, .WRITE = true };
    \\            // 64 GB de espacio de direcciones (no de memoria). Si el sistema no
    \\            // lo deja (overcommit estricto, `ulimit -v`, valgrind), menos.
    \\            var size: usize = REGION;
    \\            // Under an address-space limit (`ulimit -v`): reserve at most half of
    \\            // it, leaving the rest for thread stacks, code, and C's heap.
    \\            if (comptime @hasDecl(std.posix.rlimit_resource, "AS") or @hasField(std.posix.rlimit_resource, "AS")) {
    \\                if (std.posix.getrlimit(.AS)) |rl| {
    \\                    if (rl.cur != std.posix.RLIM.INFINITY) {
    \\                        const half: usize = @intCast(@min(@as(u64, size), @as(u64, rl.cur) / 2));
    \\                        size = @max(256 << 20, std.mem.alignBackward(usize, half, PAGE));
    \\                    }
    \\                } else |_| {}
    \\            }
    \\            const r = while (true) {
    \\                if (std.posix.mmap(null, size + PAGE, prot, flags, -1, 0)) |m| break m else |_| {}
    \\                if (size <= 256 << 20) @panic("MemoryError: could not reserve the heap");
    \\                size /= 4;
    \\            };
    \\            max_pages = size >> SHIFT;
    \\            base = std.mem.alignForward(usize, @intFromPtr(r.ptr), PAGE);
    \\            const mt = std.posix.mmap(null, max_pages * @sizeOf(Meta), prot, flags, -1, 0) catch @panic("MemoryError");
    \\            meta = @ptrCast(@alignCast(mt.ptr));
    \\            // Sin páginas enormes transparentes: tocar la primera página de
    \\            // cada reserva metía 2 MB de golpe en la memoria del proceso.
    \\            if (@import("builtin").os.tag == .linux) {
    \\                std.posix.madvise(r.ptr, r.len, std.posix.MADV.NOHUGEPAGE) catch {};
    \\                std.posix.madvise(mt.ptr, mt.len, std.posix.MADV.NOHUGEPAGE) catch {};
    \\            }
    \\        }
    \\        if (std.c.getenv("ZY_GC")) |v| enabled = !std.mem.eql(u8, std.mem.span(v), "0");
    \\        stats = std.c.getenv("ZY_GC_STATS") != null;
    \\        check = std.c.getenv("ZY_GC_CHECK") != null;
    \\        sites_on = std.c.getenv("ZY_GC_SITES") != null;
    \\        if (std.c.getenv("ZY_GC_FACTOR")) |v| factor = @max(2, std.fmt.parseInt(usize, std.mem.span(v), 10) catch 2);
    \\        // Umbral mínimo en KB (por defecto 8 MB): para pruebas que quieren
    \\        // ver recolecciones frecuentes.
    \\        if (std.c.getenv("ZY_GC_MIN_KB")) |v| {
    \\            min_gc = (std.fmt.parseInt(usize, std.mem.span(v), 10) catch 8192) << 10;
    \\            next_gc = min_gc;
    \\        }
    \\    }
    \\
    \\    inline fn pageAddr(p: usize) usize {
    \\        return base + (p << SHIFT);
    \\    }
    \\
    \\    inline fn isFree(p: usize) bool {
    \\        return p >> 6 < free_bits.items.len and free_bits.items[p >> 6] & (@as(u64, 1) << @intCast(p & 63)) != 0;
    \\    }
    \\    fn setFree(p: usize, on: bool) void {
    \\        const w = p >> 6;
    \\        while (free_bits.items.len <= w) free_bits.append(side, 0) catch @panic("MemoryError");
    \\        const bit = @as(u64, 1) << @intCast(p & 63);
    \\        if (on) free_bits.items[w] |= bit else free_bits.items[w] &= ~bit;
    \\    }
    \\
    \\    inline fn isCold(p: usize) bool {
    \\        return p >> 6 < cold_bits.items.len and cold_bits.items[p >> 6] & (@as(u64, 1) << @intCast(p & 63)) != 0;
    \\    }
    \\    fn setCold(p: usize, on: bool) void {
    \\        const w = p >> 6;
    \\        while (cold_bits.items.len <= w) cold_bits.append(side, 0) catch @panic("MemoryError");
    \\        const bit = @as(u64, 1) << @intCast(p & 63);
    \\        if (on) cold_bits.items[w] |= bit else cold_bits.items[w] &= ~bit;
    \\    }
    \\
    \\    /// Indica si la última página entregada por `newPages(1)` venía ya puesta a cero por el SO.
    \\    var last_page_zeroed: bool = false;
    \\
    \\    /// Un tramo de `n` páginas libres ya usadas, o null.
    \\    fn takeFree(n: usize) ?usize {
    \\        if (free_count < n) return null;
    \\        const total = free_bits.items.len * 64;
    \\        var p: usize = if (n == 1) free_hint else 0;
    \\        var run: usize = 0;
    \\        var start: usize = 0;
    \\        var scanned: usize = 0;
    \\        while (scanned < total) : (scanned += 1) {
    \\            if (p >= total) {
    \\                p = 0;
    \\                run = 0;
    \\            }
    \\            // Saltar palabras enteras sin nada libre.
    \\            if (p & 63 == 0 and free_bits.items[p >> 6] == 0) {
    \\                p += 64;
    \\                scanned += 63;
    \\                run = 0;
    \\                continue;
    \\            }
    \\            if (isFree(p)) {
    \\                if (run == 0) start = p;
    \\                run += 1;
    \\                if (run == n) {
    \\                    var all_cold = true;
    \\                    var i: usize = start;
    \\                    while (i < start + n) : (i += 1) {
    \\                        setFree(i, false);
    \\                        if (isCold(i)) {
    \\                            setCold(i, false);
    \\                            cold_count -= 1;
    \\                        } else all_cold = false;
    \\                    }
    \\                    free_count -= n;
    \\                    free_hint = start + n;
    \\                    last_page_zeroed = all_cold and !__zy_is_wasm;
    \\                    return start;
    \\                }
    \\            } else run = 0;
    \\            p += 1;
    \\        }
    \\        return null;
    \\    }
    \\
    \\    /// `n` páginas contiguas: primero de las liberadas, si no nuevas.
    \\    fn newPages(n: usize) ?usize {
    \\        if (is_windows) {
    \\            const p = newPagesRaw(n) orelse return null;
    \\            // Confirmar lo ya confirmado no hace nada; una página devuelta
    \\            // al sistema (`trimFree`) vuelve a cero, como en Linux.
    \\            _ = Win.VirtualAlloc(@ptrFromInt(pageAddr(p)), n * PAGE, Win.MEM_COMMIT, Win.PAGE_READWRITE) orelse return null;
    \\            return p;
    \\        }
    \\        return newPagesRaw(n);
    \\    }
    \\
    \\    fn newPagesRaw(n: usize) ?usize {
    \\        if (takeFree(n)) |p| return p;
    \\        if (__zy_is_wasm) {
    \\            const old = @wasmMemoryGrow(0, n);
    \\            if (old < 0) return null;
    \\            const p: usize = @intCast(old);
    \\            if (p + n > top) top = p + n;
    \\            last_page_zeroed = true;
    \\            return p;
    \\        }
    \\        if (top + n > max_pages) return null;
    \\        const p = top;
    \\        top += n;
    \\        last_page_zeroed = true;
    \\        return p;
    \\    }
    \\
    \\    /// La página queda libre para reutilizar. Su memoria sigue ocupada: se
    \\    /// devuelve al sistema en lote al final de una recolección (una llamada
    \\    /// al sistema por página liberada costaba más que el programa entero).
    \\    fn releasePage(p: usize) void {
    \\        meta[p] = .{};
    \\        setFree(p, true);
    \\        free_count += 1;
    \\        if (p < free_hint) free_hint = p;
    \\    }
    \\
    \\    /// Si las páginas libres pasan de la mitad de lo vivo (y de 16 MB),
    \\    /// el exceso vuelve al sistema (siguen libres: al tocarlas otra vez el
    \\    /// sistema las da a cero).
    \\    fn trimFree() void {
    \\        if (__zy_is_wasm) return;
    \\        defer {
    \\            aged_bits.clearRetainingCapacity();
    \\            aged_bits.appendSlice(side, free_bits.items) catch {};
    \\        }
    \\        const keep = @max(@as(usize, 16 << 20), live / 2) / PAGE;
    \\        const warm = free_count - cold_count;
    \\        if (warm <= keep) return;
    \\        var extra = warm - keep;
    \\        const aged = struct {
    \\            fn f(p: usize) bool {
    \\                return p >> 6 < aged_bits.items.len and aged_bits.items[p >> 6] & (@as(u64, 1) << @intCast(p & 63)) != 0;
    \\            }
    \\        }.f;
    \\        var p: usize = top;
    \\        while (p > 0 and extra > 0) {
    \\            p -= 1;
    \\            if (!isFree(p) or isCold(p) or !aged(p)) continue;
    \\            // Tramos contiguos en una sola llamada.
    \\            var q = p;
    \\            while (q > 0 and extra > 1 and isFree(q - 1) and !isCold(q - 1) and aged(q - 1)) : (extra -= 1) q -= 1;
    \\            // Estas páginas vuelven al sistema: si la GPU las tenía
    \\            // importadas, deja de valer (rt_gpu.zig). Mientras solo se
    \\            // liberan para reutilizar, la importación sirve para la
    \\            // siguiente reserva en el mismo sitio.
    \\            __zy_gpu_forget(pageAddr(q), (p - q + 1) * PAGE);
    \\            if (is_windows) {
    \\                _ = Win.VirtualFree(@ptrFromInt(pageAddr(q)), (p - q + 1) * PAGE, Win.MEM_DECOMMIT);
    \\            } else {
    \\                std.posix.madvise(@ptrFromInt(pageAddr(q)), (p - q + 1) * PAGE, std.posix.MADV.DONTNEED) catch {};
    \\            }
    \\            var i = q;
    \\            while (i <= p) : (i += 1) setCold(i, true);
    \\            cold_count += p - q + 1;
    \\            extra -= 1;
    \\            p = q;
    \\        }
    \\    }
    \\
    \\    /// Un hilo sin GIL (ver `__zy_thread_body_nogil`) casi nunca reserva
    \\    /// —el compilador solo lo lanza así si su función no crea objetos—,
    \\    /// pero un entero que desborda a entero grande o el mensaje de una
    \\    /// excepción sí: esa reserva toma el GIL, como cualquier otra.
    \\    inline fn nogilEnter() bool {
    \\        if (comptime __zy_threads) {
    \\            if (__zy_nogil) {
    \\                __zy_gil.lock();
    \\                return true;
    \\            }
    \\        }
    \\        return false;
    \\    }
    \\    inline fn nogilLeave(took: bool) void {
    \\        if (comptime __zy_threads) {
    \\            if (took) __zy_gil.unlock();
    \\        }
    \\    }
    \\
    \\    fn allocFn(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, _: usize) ?[*]u8 {
    \\        const took = nogilEnter();
    \\        defer nogilLeave(took);
    \\        const atomic = ctx == @as(*anyopaque, @ptrCast(&atomic_tag));
    \\        if (len <= MAX_SMALL and alignment.toByteUnits() <= 16) {
    \\            const l = @as(usize, class_of[(len + 15) >> 4]) + if (atomic) NC else 0;
    \\            var is_zero = false;
    \\            const p = allocSmallEx(l, &is_zero) orelse return null;
    \\            // Un búfer que puede guardar punteros sale a cero salvo que venga de página virgen del SO.
    \\            if (!atomic and !is_zero) zeroSlot(p, l);
    \\            if (sites_on) siteAlloc(@intFromPtr(p), listSize(l));
    \\            return p;
    \\        }
    \\        const p = allocLarge(len, atomic) orelse return null;
    \\        if (sites_on) siteAlloc(@intFromPtr(p), (len + PAGE - 1) / PAGE * PAGE);
    \\        return p;
    \\    }
    \\
    \\    // `ZY_GC_SITES=1`: what the collector finds unreachable, counted by the
    \\    // place that made it (a few return addresses, read off the frame
    \\    // pointers), and printed at the end: where the program still leaves
    \\    // garbage behind. Its tables live outside the collected heap.
    \\    var sites_on = false;
    \\    const NF = 16;
    \\    const Site = struct { frames: [NF]usize, made: usize = 0, garbage: usize = 0, n: usize = 0 };
    \\    var site_list: std.ArrayListUnmanaged(Site) = .empty;
    \\    var site_ids: std.AutoHashMapUnmanaged([NF]usize, u32) = .empty;
    \\    var site_of: std.AutoHashMapUnmanaged(usize, u32) = .empty;
    \\    noinline fn siteAlloc(a: usize, size: usize) void {
    \\        var fr: [NF]usize = .{0} ** NF;
    \\        var fp: usize = @frameAddress();
    \\        var i: usize = 0;
    \\        var skip: usize = 1;
    \\        while (i < NF and fp != 0 and fp % @sizeOf(usize) == 0) {
    \\            const next = @as(*const usize, @ptrFromInt(fp)).*;
    \\            const ra = @as(*const usize, @ptrFromInt(fp + @sizeOf(usize))).*;
    \\            if (ra == 0) break;
    \\            if (skip > 0) skip -= 1 else {
    \\                fr[i] = ra;
    \\                i += 1;
    \\            }
    \\            if (next <= fp) break;
    \\            fp = next;
    \\        }
    \\        const pa = std.heap.page_allocator;
    \\        const g = site_ids.getOrPut(pa, fr) catch return;
    \\        if (!g.found_existing) {
    \\            g.value_ptr.* = @intCast(site_list.items.len);
    \\            site_list.append(pa, .{ .frames = fr }) catch return;
    \\        }
    \\        const s = &site_list.items[g.value_ptr.*];
    \\        s.made += size;
    \\        s.n += 1;
    \\        site_of.put(pa, a, g.value_ptr.*) catch {};
    \\    }
    \\    fn siteGone(a: usize, garbage: usize) void {
    \\        const kv = site_of.fetchRemove(a) orelse return;
    \\        site_list.items[kv.value].garbage += garbage;
    \\    }
    \\    fn sitesReport() void {
    \\        const items = site_list.items;
    \\        // Insertion sort (small diagnostic table) avoids pulling 130 KB of
    \\        // `std.sort.block` LLVM IR into every compiled program.
    \\        var ii: usize = 1;
    \\        while (ii < items.len) : (ii += 1) {
    \\            const key = items[ii];
    \\            var jj = ii;
    \\            while (jj > 0 and items[jj - 1].garbage < key.garbage) : (jj -= 1) {
    \\                items[jj] = items[jj - 1];
    \\            }
    \\            items[jj] = key;
    \\        }
    \\        var total: usize = 0;
    \\        for (items) |s| total += s.garbage;
    \\        // Addresses relative to where the program was loaded (`addr2line -e`).
    \\        const load: usize = if (@import("builtin").os.tag == .linux) @intFromPtr(@extern(*const u8, .{ .name = "__ehdr_start" })) else 0;
    \\        __zy_eprint("[gc] garbage by place made: {d} KB in all\n", .{total >> 10});
    \\        for (items[0..@min(items.len, 25)]) |s| {
    \\            if (s.garbage == 0) break;
    \\            __zy_eprint("[gc]   {d} KB of {d} KB made ({d} blocks):", .{ s.garbage >> 10, s.made >> 10, s.n });
    \\            for (s.frames) |f| {
    \\                if (f == 0) break;
    \\                __zy_eprint(" 0x{x}", .{f -% load});
    \\            }
    \\            __zy_eprint("\n", .{});
    \\        }
    \\    }
    \\
    \\    /// A slot of list `l` (not atomic) cleared, with the length known when
    \\    /// compiling for each class: a few stores, not a byte loop.
    \\    inline fn zeroSlot(p: [*]u8, l: usize) void {
    \\        switch (l) {
    \\            inline 0...NC - 1 => |c| @memset(p[0..classes[c]], 0),
    \\            else => @memset(p[0..listSize(l)], 0),
    \\        }
    \\    }
    \\
    \\    /// El camino caliente: sacar de la lista de libres o avanzar en la
    \\    /// página que se está repartiendo. Todo en línea; solo una página nueva
    \\    /// (o barrido perezoso / recolección) sale de aquí.
    \\    inline fn allocSmallEx(l: usize, is_zero: *bool) ?[*]u8 {
    \\        const size = listSize(l);
    \\        const h = free_head[l];
    \\        if (h != 0) {
    \\            free_head[l] = @as(*const usize, @ptrFromInt(h)).*;
    \\            live += size;
    \\            if (check) @as(*usize, @ptrFromInt(h + 8)).* = 0;
    \\            is_zero.* = false;
    \\            return @ptrFromInt(h);
    \\        }
    \\        const a = bump[l];
    \\        if (a + size <= bump_end[l]) {
    \\            bump[l] = a + size;
    \\            live += size;
    \\            is_zero.* = bump_zeroed[l];
    \\            return @ptrFromInt(a);
    \\        }
    \\        return allocSlow(l, is_zero);
    \\    }
    \\
    \\    inline fn allocSmall(l: usize) ?[*]u8 {
    \\        var z = false;
    \\        return allocSmallEx(l, &z);
    \\    }
    \\
    \\    /// Reserva directa de un objeto de tipo conocido: camino rápido en línea
    \\    /// sin llamada `noinline` y con borrado en tiempo de compilación solo
    \\    /// cuando hace falta (nunca sobre páginas recién entregadas por el SO).
    \\    inline fn create(comptime T: type) *T {
    \\        if (comptime @sizeOf(T) > MAX_SMALL or @alignOf(T) > 16) return __zy_heap.create(T) catch @panic("MemoryError");
    \\        const l = comptime @as(usize, class_of[(@sizeOf(T) + 15) >> 4]) + if (ptrFree(T)) NC else 0;
    \\        const size = comptime listSize(l);
    \\        const from: usize = comptime if (ptrFree(T)) size else if (hasPadding(T)) 0 else @sizeOf(T);
    \\        const took = nogilEnter();
    \\        defer nogilLeave(took);
    \\        var is_zero = false;
    \\        const p = allocSmallEx(l, &is_zero) orelse @panic("MemoryError");
    \\        if (comptime from < size) {
    \\            if (!is_zero) @memset(p[from..size], 0);
    \\        }
    \\        if (sites_on) siteAlloc(@intFromPtr(p), size);
    \\        return @ptrCast(@alignCast(p));
    \\    }
    \\
    \\    fn hasPadding(comptime T: type) bool {
    \\        switch (@typeInfo(T)) {
    \\            .@"struct" => |st| {
    \\                var sum: usize = 0;
    \\                for (st.fields) |f| {
    \\                    if (f.is_comptime) continue;
    \\                    if (hasPadding(f.type)) return true;
    \\                    sum += @sizeOf(f.type);
    \\                }
    \\                return sum != @sizeOf(T);
    \\            },
    \\            .optional => |o| return @typeInfo(o.child) != .pointer,
    \\            .array => |a| return hasPadding(a.child),
    \\            .@"union", .error_union => return true,
    \\            else => return false,
    \\        }
    \\    }
    \\
    \\    /// Barrido perezoso de una sola página pendiente de la clase `l` hacia `free_head[l]`.
    \\    noinline fn sweepOne(l: usize) bool {
    \\        while (sweep_head[l] != NO_PAGE) {
    \\            const p: usize = sweep_head[l];
    \\            const m = &meta[p];
    \\            sweep_head[l] = m.sweep_next;
    \\            m.sweep_next = NO_PAGE;
    \\            m.swept = true;
    \\            if (m.kind != .small or m.class != l) continue;
    \\            const bits = m.bits orelse continue;
    \\            const size = listSize(l);
    \\            const nw = (@as(usize, m.n) + 63) >> 6;
    \\            var head = free_head[l];
    \\            var added = false;
    \\            var wi: usize = nw;
    \\            while (wi > 0) {
    \\                wi -= 1;
    \\                const occ = bits[wi];
    \\                const lim: usize = @min(64, @as(usize, m.n) - wi * 64);
    \\                const valid: u64 = if (lim == 64) ~@as(u64, 0) else (@as(u64, 1) << @intCast(lim)) - 1;
    \\                var dead = ~occ & valid;
    \\                if (dead == 0) continue;
    \\                added = true;
    \\                const pbase = pageAddr(p) + wi * 64 * size;
    \\                while (dead != 0) {
    \\                    const hb: usize = 63 - @clz(dead);
    \\                    dead &= ~(@as(u64, 1) << @intCast(hb));
    \\                    const a = pbase + hb * size;
    \\                    @as(*usize, @ptrFromInt(a)).* = head;
    \\                    head = a;
    \\                }
    \\            }
    \\            free_head[l] = head;
    \\            if (added) return true;
    \\        }
    \\        return false;
    \\    }
    \\
    \\    noinline fn allocSlow(l: usize, is_zero: *bool) ?[*]u8 {
    \\        @branchHint(.cold);
    \\        const size = listSize(l);
    \\        if (!ready) init();
    \\        maybeCollect();
    \\        if (free_head[l] != 0) return allocSmallEx(l, is_zero);
    \\        if (sweepOne(l)) return allocSmallEx(l, is_zero);
    \\        const p = newPages(1) orelse return null;
    \\        const nslots: u32 = @intCast(PAGE / size);
    \\        meta[p] = .{ .kind = .small, .class = @intCast(l), .n = nslots, .atomic = l >= NC, .swept = true };
    \\        bump[l] = pageAddr(p) + size;
    \\        bump_end[l] = pageAddr(p) + @as(usize, nslots) * size;
    \\        bump_zeroed[l] = last_page_zeroed;
    \\        is_zero.* = last_page_zeroed;
    \\        live += size;
    \\        return @ptrFromInt(pageAddr(p));
    \\    }
    \\
    \\    noinline fn allocLarge(len: usize, atomic: bool) ?[*]u8 {
    \\        if (!ready) init();
    \\        maybeCollect();
    \\        const n = (len + PAGE - 1) / PAGE;
    \\        const p = newPages(n) orelse return null;
    \\        // Una reserva de varios MB sí va con páginas enormes (la región
    \\        // entera va sin ellas, ver `init`): la va a tocar casi entera, y
    \\        // recorrerla con paso (la criba: `xs[i*i::i] = ...` sobre 100 MB)
    \\        // era un fallo de TLB por escritura: 1,86 → 1,1 s.
    \\        if (@import("builtin").os.tag == .linux and n * PAGE >= 4 << 20) {
    \\            const huge: usize = 2 << 20;
    \\            const lo = std.mem.alignForward(usize, pageAddr(p), huge);
    \\            const hi = std.mem.alignBackward(usize, pageAddr(p) + n * PAGE, huge);
    \\            if (hi > lo) std.posix.madvise(@ptrFromInt(lo), hi - lo, std.posix.MADV.HUGEPAGE) catch {};
    \\        }
    \\        meta[p] = .{ .kind = .large, .n = @intCast(n), .atomic = atomic };
    \\        var i: usize = 1;
    \\        while (i < n) : (i += 1) meta[p + i] = .{ .kind = .cont, .first = @intCast(p) };
    \\        if (!atomic and !last_page_zeroed) @memset(@as([*]u8, @ptrFromInt(pageAddr(p)))[0 .. n * PAGE], 0);
    \\        live += n * PAGE;
    \\        return @ptrFromInt(pageAddr(p));
    \\    }
    \\
    \\    /// La reserva grande (páginas enteras) que contiene `a`: la que la
    \\    /// GPU importa sin copiar (rt_gpu.zig).
    \\    fn largeSpan(a: usize) ?struct { lo: usize, len: usize } {
    \\        if (!ready) return null;
    \\        const p0 = pageOf(a) orelse return null;
    \\        const p: usize = switch (meta[p0].kind) {
    \\            .large => p0,
    \\            .cont => meta[p0].first,
    \\            else => return null,
    \\        };
    \\        return .{ .lo = pageAddr(p), .len = @as(usize, meta[p].n) * PAGE };
    \\    }
    \\
    \\    /// El número de página de `a`, si es del montón.
    \\    inline fn pageOf(a: usize) ?usize {
    \\        const off = a -% base;
    \\        if (off >= (top << SHIFT)) return null;
    \\        return off >> SHIFT;
    \\    }
    \\
    \\    /// Freeing an object of a type known when compiling (`__zy_pool_return`):
    \\    /// it starts its slot, its page is small; straight onto the free list,
    \\    /// with none of `freeFn`'s questions. Anything else, by `freeFn`.
    \\    inline fn destroyObj(comptime T: type, p: *T) void {
    \\        if (comptime @sizeOf(T) > MAX_SMALL or @alignOf(T) > 16 or __zy_memcheck != 0) return __zy_heap.destroy(p);
    \\        const a = @intFromPtr(p);
    \\        const pg = pageOf(a) orelse return __zy_heap.destroy(p);
    \\        const m = &meta[pg];
    \\        if (m.kind != .small or check or sites_on) return __zy_heap.destroy(p);
    \\        const took = nogilEnter();
    \\        defer nogilLeave(took);
    \\        const l = m.class;
    \\        @as(*usize, @ptrFromInt(a)).* = free_head[l];
    \\        free_head[l] = a;
    \\        live -|= listSize(l);
    \\    }
    \\
    \\    fn freeFn(_: *anyopaque, buf: []u8, _: std.mem.Alignment, _: usize) void {
    \\        // `--memcheck` (mode 1): nothing the program frees is returned.
    \\        if (__zy_memcheck == 1) return;
    \\        const took = nogilEnter();
    \\        defer nogilLeave(took);
    \\        const a = @intFromPtr(buf.ptr);
    \\        if (sites_on) _ = site_of.remove(a);
    \\        // Lo que no es del montón (un literal de texto) no se libera; una
    \\        // vista de archivo (rt_vistas.zig) se deshace.
    \\        const p = pageOf(a) orelse {
    \\            _ = __ZyView.release(a, buf.len);
    \\            return;
    \\        };
    \\        const m = &meta[p];
    \\        switch (m.kind) {
    \\            .small => {
    \\                const l = m.class;
    \\                if (__zy_memcheck == 2) {
    \\                    // `--memcheck` (mode 2): the freed slot is filled and
    \\                    // quarantined: it is never handed out again. Freed
    \\                    // again: the compiler freed what it had freed.
    \\                    const q0 = pageAddr(p) + slotOf(a - pageAddr(p), l) * listSize(l);
    \\                    if (@as(*const usize, @ptrFromInt(q0)).* == QUARANTINED) @panic("--memcheck: freed twice");
    \\                    @memset(@as([*]u8, @ptrFromInt(q0))[0..listSize(l)], 0xDB);
    \\                    return;
    \\                }
    \\                if (check) checkFree(a, p, l);
    \\                // Un búfer cuyo principio avanzó (`deque.popleft`) se libera
    \\                // desde el principio de su casilla.
    \\                const a0 = pageAddr(p) + slotOf(a - pageAddr(p), l) * listSize(l);
    \\                @as(*usize, @ptrFromInt(a0)).* = free_head[l];
    \\                free_head[l] = a0;
    \\                live -|= listSize(l);
    \\            },
    \\            .large => {
    \\                if (__zy_memcheck == 2) {
    \\                    if (@as(*const usize, @ptrFromInt(pageAddr(p))).* == QUARANTINED) @panic("--memcheck: freed twice");
    \\                    @memset(@as([*]u8, @ptrFromInt(pageAddr(p)))[0 .. @as(usize, meta[p].n) * PAGE], 0xDB);
    \\                    return;
    \\                }
    \\                freeLarge(p);
    \\            },
    \\            else => {},
    \\        }
    \\    }
    \\
    \\    /// `--memcheck` (mode 2): a block the program freed starts with this
    \\    /// word; the collector leaves it out of the free lists.
    \\    const QUARANTINED: usize = @truncate(@as(u64, 0xdbdb_dbdb_dbdb_dbdb));
    \\
    \\    /// `ZY_GC_CHECK=1`: una liberación que no es el principio de un hueco
    \\    /// (un puntero interior: una vista de una cadena) o que libera algo ya
    \\    /// libre es un error del compilador que corrompería el montón. Se
    \\    /// informa con la dirección de quien llamó.
    \\    var check = false;
    \\    const POISON: usize = @truncate(@as(u64, 0x5a5a_5a5a_5a5a_5a5a));
    \\    noinline fn checkFree(a: usize, p: usize, l: usize) void {
    \\        const size = listSize(l);
    \\        const off = a - pageAddr(p);
    \\        if (off % size != 0) {
    \\            __zy_eprint("[gc] free of an interior pointer 0x{x} (slot of {d}) from 0x{x}\n", .{ a, size, @returnAddress() });
    \\            return;
    \\        }
    \\        if (size >= 16) {
    \\            const w: *usize = @ptrFromInt(a + 8);
    \\            if (w.* == POISON) __zy_eprint("[gc] double free 0x{x} from 0x{x}\n", .{ a, @returnAddress() });
    \\            if (w.* == SWEPT) __zy_eprint("[gc] the program frees memory the collector already reclaimed 0x{x} from 0x{x}\n", .{ a, @returnAddress() });
    \\            w.* = POISON;
    \\        }
    \\    }
    \\    const SWEPT: usize = @truncate(@as(u64, 0xa5a5_a5a5_a5a5_a5a5));
    \\
    \\    fn freeLarge(p: usize) void {
    \\        const n: usize = meta[p].n;
    \\        live -|= n * PAGE;
    \\        if (!__zy_is_wasm and n >= 4) {
    \\            __zy_gpu_forget(pageAddr(p), n * PAGE);
    \\            if (is_windows) {
    \\                _ = Win.VirtualFree(@ptrFromInt(pageAddr(p)), n * PAGE, Win.MEM_DECOMMIT);
    \\            } else {
    \\                std.posix.madvise(@ptrFromInt(pageAddr(p)), n * PAGE, std.posix.MADV.DONTNEED) catch {};
    \\            }
    \\            if (p + n == top) {
    \\                var i: usize = 0;
    \\                while (i < n) : (i += 1) meta[p + i] = .{};
    \\                top = p;
    \\                return;
    \\            }
    \\            var i: usize = 0;
    \\            while (i < n) : (i += 1) {
    \\                releasePage(p + i);
    \\                setCold(p + i, true);
    \\                cold_count += 1;
    \\            }
    \\            return;
    \\        }
    \\        var i: usize = 0;
    \\        while (i < n) : (i += 1) releasePage(p + i);
    \\    }
    \\
    \\    /// Los bytes que quedan desde `a` hasta el final de su bloque. `a`
    \\    /// puede apuntar dentro del bloque (un `deque` al que `popleft` le
    \\    /// avanzó el principio).
    \\    fn capacity(a: usize) usize {
    \\        const p = pageOf(a) orelse return 0;
    \\        const m = meta[p];
    \\        return switch (m.kind) {
    \\            .small => blk: {
    \\                const size = listSize(m.class);
    \\                const s = slotOf(a - pageAddr(p), m.class);
    \\                const end = pageAddr(p) + (s + 1) * size;
    \\                break :blk end - a;
    \\            },
    \\            .large => pageAddr(p) + @as(usize, m.n) * PAGE - a,
    \\            else => 0,
    \\        };
    \\    }
    \\
    \\    fn resizeFn(_: *anyopaque, buf: []u8, _: std.mem.Alignment, new_len: usize, _: usize) bool {
    \\        const a = @intFromPtr(buf.ptr);
    \\        if (new_len <= capacity(a)) return true;
    \\        if (__zy_is_wasm or __zy_memcheck != 0) return false;
    \\        const took = nogilEnter();
    \\        defer nogilLeave(took);
    \\        const p = pageOf(a) orelse return false;
    \\        const m = &meta[p];
    \\        if (m.kind != .large or a != pageAddr(p)) return false;
    \\        const old_n: usize = m.n;
    \\        const need_n = (new_len + PAGE - 1) / PAGE;
    \\        if (need_n <= old_n) return true;
    \\        const extra = need_n - old_n;
    \\        const end_p = p + old_n;
    \\        if (end_p == top) {
    \\            if (top + extra > max_pages) return false;
    \\            if (is_windows) {
    \\                _ = Win.VirtualAlloc(@ptrFromInt(pageAddr(end_p)), extra * PAGE, Win.MEM_COMMIT, Win.PAGE_READWRITE) orelse return false;
    \\            }
    \\            top += extra;
    \\        } else {
    \\            if (end_p + extra > top) return false;
    \\            var k: usize = 0;
    \\            while (k < extra) : (k += 1) {
    \\                if (!isFree(end_p + k)) return false;
    \\            }
    \\            if (is_windows) {
    \\                _ = Win.VirtualAlloc(@ptrFromInt(pageAddr(end_p)), extra * PAGE, Win.MEM_COMMIT, Win.PAGE_READWRITE) orelse return false;
    \\            }
    \\            k = 0;
    \\            while (k < extra) : (k += 1) {
    \\                const pg = end_p + k;
    \\                setFree(pg, false);
    \\                if (isCold(pg)) {
    \\                    setCold(pg, false);
    \\                    cold_count -= 1;
    \\                } else if (!m.atomic) {
    \\                    @memset(@as([*]u8, @ptrFromInt(pageAddr(pg)))[0..PAGE], 0);
    \\                }
    \\            }
    \\            free_count -= extra;
    \\        }
    \\        meta[p].n = @intCast(need_n);
    \\        var i: usize = old_n;
    \\        while (i < need_n) : (i += 1) meta[p + i] = .{ .kind = .cont, .first = @intCast(p) };
    \\        live += extra * PAGE;
    \\        return true;
    \\    }
    \\
    \\    fn remapFn(ctx: *anyopaque, buf: []u8, al: std.mem.Alignment, new_len: usize, ra: usize) ?[*]u8 {
    \\        return if (resizeFn(ctx, buf, al, new_len, ra)) buf.ptr else null;
    \\    }
    \\
    \\    const vtable = std.mem.Allocator.VTable{ .alloc = allocFn, .resize = resizeFn, .remap = remapFn, .free = freeFn };
    \\
    \\    // ── Recolección ─────────────────────────────────────────────────
    \\
    \\    var mark_stack: std.ArrayList([2]usize) = .empty;
    \\    /// Rangos que el programa pide recorrer además de las raíces fijas.
    \\    var extra_roots: std.ArrayList([2]usize) = .empty;
    \\    /// Objects of a class with `__del__`, and how to call it: a collection
    \\    /// that finds one unreachable calls it (after the sweep, everything it
    \\    /// reaches kept for it), and the next one frees it if it is still
    \\    /// unreachable, as a Python without reference counts does.
    \\    var finalizers: std.AutoHashMapUnmanaged(usize, *const fn (usize) void) = .empty;
    \\    const Due = struct { p: usize, f: *const fn (usize) void };
    \\    var due: std.ArrayListUnmanaged(Due) = .empty;
    \\    fn addFinalizer(p: usize, f: *const fn (usize) void) void {
    \\        finalizers.put(std.heap.c_allocator, p, f) catch @panic("MemoryError");
    \\    }
    \\    /// Its finalizer, taken out (null: none, or already called).
    \\    fn takeFinalizer(p: usize) ?*const fn (usize) void {
    \\        const kv = finalizers.fetchRemove(p) orelse return null;
    \\        return kv.value;
    \\    }
    \\    /// The finalizers of the objects the marking did not reach: taken out
    \\    /// of the table, and each object marked with what it reaches.
    \\    fn takeDue() void {
    \\        if (finalizers.count() == 0) return;
    \\        var it = finalizers.iterator();
    \\        while (it.next()) |e| if (!isMarked(e.key_ptr.*)) due.append(std.heap.c_allocator, .{ .p = e.key_ptr.*, .f = e.value_ptr.* }) catch @panic("MemoryError");
    \\        for (due.items) |d| {
    \\            _ = finalizers.remove(d.p);
    \\            var w = d.p;
    \\            scanRange(@intFromPtr(&w), @intFromPtr(&w) + @sizeOf(usize));
    \\        }
    \\        drain();
    \\    }
    \\    /// The bytes of the marked objects (`sweep` counts the same).
    \\    fn markedBytes() usize {
    \\        var n: usize = 0;
    \\        var p: usize = 0;
    \\        while (p < top) : (p += 1) {
    \\            const m = &meta[p];
    \\            switch (m.kind) {
    \\                .small => {
    \\                    if (!m.marked) continue;
    \\                    const bits = m.bits orelse continue;
    \\                    const words = listWords(m.class);
    \\                    const nw = (@as(usize, m.n) + 63) >> 6;
    \\                    var used: usize = 0;
    \\                    for (bits[words .. words + nw]) |w| used += @popCount(w);
    \\                    n += used * listSize(m.class);
    \\                },
    \\                .large => if (m.marked) {
    \\                    n += @as(usize, m.n) * PAGE;
    \\                },
    \\                else => {},
    \\            }
    \\        }
    \\        return n;
    \\    }
    \\    /// The `__del__` of each object found unreachable (no collection runs
    \\    /// meanwhile).
    \\    fn runDue() void {
    \\        while (due.pop()) |d| {
    \\            finalized += 1;
    \\            d.f(d.p);
    \\        }
    \\    }
    \\    /// How many `__del__` the collections have called.
    \\    var finalized: usize = 0;
    \\
    \\    inline fn maybeCollect() void {
    \\        if (live >= next_gc and enabled and !collecting and !__zy_is_wasm) collectHere();
    \\    }
    \\
    \\    /// Recoge desde aquí: los registros van a la pila y se recorre desde este
    \\    /// marco hasta la base de la pila del programa.
    \\    noinline fn collectHere() void {
    \\        var regs: [32]usize = undefined;
    \\        __zy_spill_regs(&regs);
    \\        const sp = @intFromPtr(&regs);
    \\        collect(sp);
    \\        std.mem.doNotOptimizeAway(&regs);
    \\    }
    \\
    \\    /// Las variables globales del programa (`.data` y `.bss`) como raíces.
    \\    /// Los enlazadores de ELF dan sus límites como símbolos; en Windows y
    \\    /// macOS se leen las secciones escribibles de la propia imagen.
    \\    fn scanStatic() void {
    \\        const os = @import("builtin").os.tag;
    \\        if (os == .windows) {
    \\            // PE: cabecera DOS → cabecera NT → tabla de secciones.
    \\            const img: [*]const u8 = @ptrCast(&__ImageBase);
    \\            const nt = img + std.mem.readInt(u32, img[0x3C..][0..4], .little);
    \\            const nsec = std.mem.readInt(u16, nt[6..][0..2], .little);
    \\            const opt_size = std.mem.readInt(u16, nt[20..][0..2], .little);
    \\            var sec = nt + 24 + opt_size;
    \\            var i: usize = 0;
    \\            while (i < nsec) : (i += 1) {
    \\                const vsize = std.mem.readInt(u32, sec[8..][0..4], .little);
    \\                const vaddr = std.mem.readInt(u32, sec[12..][0..4], .little);
    \\                const chars = std.mem.readInt(u32, sec[36..][0..4], .little);
    \\                // IMAGE_SCN_MEM_WRITE
    \\                if (chars & 0x80000000 != 0) scanRange(@intFromPtr(img) + vaddr, @intFromPtr(img) + vaddr + vsize);
    \\                sec += 40;
    \\            }
    \\        } else if (os == .macos or os == .ios) {
    \\            // Mach-O: los segmentos `__DATA*` de la imagen principal.
    \\            const hdr: [*]const u8 = @ptrCast(__zy_dyld_get_image_header(0));
    \\            const slide: usize = @bitCast(__zy_dyld_get_image_vmaddr_slide(0));
    \\            const ncmds = std.mem.readInt(u32, hdr[16..][0..4], .little);
    \\            var cmd = hdr + 32;
    \\            var i: usize = 0;
    \\            while (i < ncmds) : (i += 1) {
    \\                const kind = std.mem.readInt(u32, cmd[0..4], .little);
    \\                const size = std.mem.readInt(u32, cmd[4..8], .little);
    \\                // LC_SEGMENT_64
    \\                if (kind == 0x19 and std.mem.startsWith(u8, cmd[8..24], "__DATA")) {
    \\                    const vmaddr = std.mem.readInt(u64, cmd[24..32], .little);
    \\                    const vmsize = std.mem.readInt(u64, cmd[32..40], .little);
    \\                    scanRange(@as(usize, @intCast(vmaddr)) +% slide, @as(usize, @intCast(vmaddr + vmsize)) +% slide);
    \\                }
    \\                cmd += size;
    \\            }
    \\        } else {
    \\            // ELF: caché una sola vez de los segmentos `PT_LOAD` escribibles.
    \\            if (!static_roots_ready) {
    \\                static_roots_ready = true;
    \\                const Done = error{Done};
    \\                std.posix.dl_iterate_phdr({}, Done, struct {
    \\                    fn each(info: *std.posix.dl_phdr_info, _: usize, _: void) Done!void {
    \\                        for (info.phdr[0..info.phnum]) |ph| {
    \\                            if (ph.type != .LOAD or !ph.flags.W) continue;
    \\                            const lo = info.addr + ph.vaddr;
    \\                            if (static_roots_len < static_roots.len) {
    \\                                static_roots[static_roots_len] = .{ lo, lo + ph.memsz };
    \\                                static_roots_len += 1;
    \\                            }
    \\                        }
    \\                        return error.Done;
    \\                    }
    \\                }.each) catch {};
    \\            }
    \\            for (static_roots[0..static_roots_len]) |r| scanRange(r[0], r[1]);
    \\        }
    \\    }
    \\
    \\    fn collect(sp: usize) void {
    \\        // Con un hilo sin GIL en marcha no se recoge: su pila cambia
    \\        // mientras se recorrería. Se recoge después; el montón crece un
    \\        // poco entre tanto (esos hilos casi no reservan).
    \\        if (comptime __zy_threads) {
    \\            if (__zy_nogil_active.load(.acquire) != 0) return;
    \\        }
    \\        collecting = true;
    \\        defer collecting = false;
    \\        collections += 1;
    \\        const before = live;
    \\        const t0 = if (stats) __zy_now_ns(true) else 0;
    \\        prepare();
    \\        const t1 = if (stats) __zy_now_ns(true) else 0;
    \\        // Raíces.
    \\        if (!__zy_is_wasm) {
    \\            scanStatic();
    \\            // La pila de este hilo, hasta su base.
    \\            const my_base = if (__zy_trec) |r| r.base else stack_base;
    \\            if (my_base > sp) scanRange(sp, my_base);
    \\            // Los demás hilos, parados donde soltaron el GIL.
    \\            for (__zy_trecs.items) |r| {
    \\                if (__zy_trec != null and r == __zy_trec.?) continue;
    \\                if (r.base > r.sp and r.sp != 0) scanRange(r.sp, r.base);
    \\                scanRange(@intFromPtr(&r.regs), @intFromPtr(&r.regs) + @sizeOf(@TypeOf(r.regs)));
    \\                scanRange(r.exc_lo, r.exc_hi);
    \\            }
    \\        } else {
    \\            scanRange(@intFromPtr(&__global_base), @intFromPtr(&__data_end));
    \\        }
    \\        scanRange(@intFromPtr(&__zy_exc), @intFromPtr(&__zy_exc) + @sizeOf(@TypeOf(__zy_exc)));
    \\        if (__zy_arena_buf_ptr) |ab| if (__zy_arena_top > 0) scanRange(@intFromPtr(ab), @intFromPtr(ab) + __zy_arena_top);
    \\        for (extra_roots.items) |r| scanRange(r[0], r[1]);
    \\        drain();
    \\        // Tabla débil de atributos extra (runtime.zig, `__ZyXattr`).
    \\        __ZyXattr.gcTrace();
    \\        // (What the roots reach, before what objects due for `__del__`
    \\        // keep one collection more: the next threshold is of that, or
    \\        // the kept garbage would raise it, collection after collection.)
    \\        const reached = if (finalizers.count() > 0) markedBytes() else 0;
    \\        takeDue();
    \\        const t2 = if (stats) __zy_now_ns(true) else 0;
    \\        sweep();
    \\        const t3 = if (stats) __zy_now_ns(true) else 0;
    \\        trimFree();
    \\        next_gc = @max(min_gc, (if (reached > 0) reached else live) * factor);
    \\        if (next_gc <= live) next_gc = live + min_gc;
    \\        runDue();
    \\        if (stats) __zy_eprint("[gc] #{d}: {d} KB -> {d} KB vivos (preparar {d} us, marcar {d} us, barrer {d} us, recortar {d} us; {d} con __del__, {d} llamados, {d} raíces externas)\n", .{
    \\            collections, before >> 10, live >> 10, @divTrunc(t1 - t0, 1000), @divTrunc(t2 - t1, 1000), @divTrunc(t3 - t2, 1000), @divTrunc(__zy_now_ns(true) - t3, 1000), finalizers.count(), finalized, extra_roots.items.len });
    \\    }
    \\
    \\    /// Bits de ocupado: todo lo repartido, menos lo que está en las listas de
    \\    /// libres (las páginas pendientes de barrido perezoso ya traen su mapa
    \\    /// exacto de ocupados). Marcas a cero.
    \\    fn prepare() void {
    \\        var c: usize = 0;
    \\        while (c < NL) : (c += 1) {
    \\            if (bump_end[c] == 0) continue;
    \\            const p = (bump_end[c] - 1 - base) >> SHIFT;
    \\            meta[p].n = @intCast((bump[c] - pageAddr(p)) / listSize(c));
    \\        }
    \\        var p: usize = 0;
    \\        while (p < top) : (p += 1) {
    \\            const m = &meta[p];
    \\            m.marked = false;
    \\            if (m.kind != .small) continue;
    \\            const words = listWords(m.class);
    \\            if (m.bits == null) {
    \\                const b = side.alloc(u64, words * 2) catch @panic("MemoryError");
    \\                m.bits = b.ptr;
    \\                m.swept = true;
    \\            }
    \\            const bits = m.bits.?;
    \\            const nw = (@as(usize, m.n) + 63) >> 6;
    \\            if (m.swept) {
    \\                // Ocupado = los `n` primeros huecos (palabras enteras de unos y
    \\                // la última parcial).
    \\                const full = m.n >> 6;
    \\                if (full > 0) @memset(bits[0..full], ~@as(u64, 0));
    \\                if (m.n & 63 != 0) {
    \\                    bits[full] = (@as(u64, 1) << @intCast(m.n & 63)) - 1;
    \\                    if (full + 1 < words) @memset(bits[full + 1 .. words], 0);
    \\                } else if (full < words) {
    \\                    @memset(bits[full..words], 0);
    \\                }
    \\            }
    \\            if (nw > 0) @memset(bits[words .. words + nw], 0);
    \\        }
    \\        c = 0;
    \\        while (c < NL) : (c += 1) {
    \\            var h = free_head[c];
    \\            while (h != 0) {
    \\                const pg = (h - base) >> SHIFT;
    \\                const s = slotOf(h - pageAddr(pg), c);
    \\                meta[pg].bits.?[s >> 6] &= ~(@as(u64, 1) << @intCast(s & 63));
    \\                h = @as(*const usize, @ptrFromInt(h)).*;
    \\            }
    \\        }
    \\    }
    \\
    \\    inline fn pushMark(lo: usize, hi: usize) void {
    \\        const len = mark_stack.items.len;
    \\        if (len < mark_stack.capacity) {
    \\            mark_stack.items.ptr[len] = .{ lo, hi };
    \\            mark_stack.items.len = len + 1;
    \\            return;
    \\        }
    \\        pushMarkSlow(lo, hi);
    \\    }
    \\
    \\    noinline fn pushMarkSlow(lo: usize, hi: usize) void {
    \\        @branchHint(.cold);
    \\        mark_stack.append(side, .{ lo, hi }) catch @panic("MemoryError");
    \\    }
    \\
    \\    fn scanRange(lo: usize, hi: usize) void {
    \\        const b = base;
    \\        const span = top << SHIFT;
    \\        const mp = meta;
    \\        var a = std.mem.alignForward(usize, lo, @sizeOf(usize));
    \\        // Desenrollado x4: el 95%+ de las palabras no apuntan al montón y se
    \\        // descartan con una resta y comparación sin tocar `meta`.
    \\        while (a + 4 * @sizeOf(usize) <= hi) : (a += 4 * @sizeOf(usize)) {
    \\            const ptr: [*]const usize = @ptrFromInt(a);
    \\            const o0 = ptr[0] -% b;
    \\            if (o0 < span) markOff(o0, b, mp);
    \\            const o1 = ptr[1] -% b;
    \\            if (o1 < span) markOff(o1, b, mp);
    \\            const o2 = ptr[2] -% b;
    \\            if (o2 < span) markOff(o2, b, mp);
    \\            const o3 = ptr[3] -% b;
    \\            if (o3 < span) markOff(o3, b, mp);
    \\        }
    \\        while (a + @sizeOf(usize) <= hi) : (a += @sizeOf(usize)) {
    \\            const o = @as(*const usize, @ptrFromInt(a)).* -% b;
    \\            if (o < span) markOff(o, b, mp);
    \\        }
    \\    }
    \\
    \\    inline fn candidate(w: usize) void {
    \\        const off = w -% base;
    \\        if (off < (top << SHIFT)) markOff(off, base, meta);
    \\    }
    \\
    \\    noinline fn markOff(off: usize, b: usize, mp: [*]Meta) void {
    \\        var p = off >> SHIFT;
    \\        var m = &mp[p];
    \\        switch (m.kind) {
    \\            .small => {
    \\                const cls = m.class;
    \\                const is_atomic = cls >= NC;
    \\                const c: usize = if (is_atomic) cls - NC else cls;
    \\                const s = slotOf(off & (PAGE - 1), c);
    \\                if (s >= m.n) return;
    \\                const bits = m.bits.?;
    \\                const wi = s >> 6;
    \\                const bit = @as(u64, 1) << @intCast(s & 63);
    \\                if (bits[wi] & bit == 0) return;
    \\                const words = class_words[c];
    \\                if (bits[words + wi] & bit != 0) return;
    \\                bits[words + wi] |= bit;
    \\                if (!m.marked) m.marked = true;
    \\                if (is_atomic) return;
    \\                const size = classes[c];
    \\                const start = b + (p << SHIFT) + s * size;
    \\                pushMark(start, start + size);
    \\            },
    \\            .cont, .large => {
    \\                if (m.kind == .cont) {
    \\                    p = m.first;
    \\                    m = &mp[p];
    \\                }
    \\                if (m.marked) return;
    \\                m.marked = true;
    \\                if (m.atomic) return;
    \\                const start = b + (p << SHIFT);
    \\                pushMark(start, start + @as(usize, m.n) * PAGE);
    \\            },
    \\            .none => {},
    \\        }
    \\    }
    \\
    \\    /// ¿Quedó marcado (vivo) el objeto que contiene `w`? Lo que no es del
    \\    /// montón cuenta como vivo.
    \\    fn isMarked(w: usize) bool {
    \\        var p = pageOf(w) orelse return true;
    \\        var m = &meta[p];
    \\        switch (m.kind) {
    \\            .small => {
    \\                const s = slotOf(w - pageAddr(p), m.class);
    \\                if (s >= m.n) return true;
    \\                const words = listWords(m.class);
    \\                return m.bits.?[words + (s >> 6)] & (@as(u64, 1) << @intCast(s & 63)) != 0;
    \\            },
    \\            .cont, .large => {
    \\                if (m.kind == .cont) {
    \\                    p = m.first;
    \\                    m = &meta[p];
    \\                }
    \\                return m.marked;
    \\            },
    \\            .none => return true,
    \\        }
    \\    }
    \\
    \\    fn countLarge() usize {
    \\        var n: usize = 0;
    \\        var p: usize = 0;
    \\        while (p < top) : (p += 1) {
    \\            if (meta[p].kind == .large and meta[p].marked) n += 1;
    \\        }
    \\        return n;
    \\    }
    \\
    \\    fn drain() void {
    \\        // Al sacar un objeto se pide a la caché el que saldrá unos pasos
    \\        // después: recorrer un árbol es sobre todo esperar a la memoria.
    \\        while (mark_stack.items.len > 0) {
    \\            const n = mark_stack.items.len;
    \\            const r = mark_stack.items[n - 1];
    \\            mark_stack.items.len = n - 1;
    \\            if (n > 8) @prefetch(@as([*]const u8, @ptrFromInt(mark_stack.items[n - 8][0])), .{});
    \\            scanRange(r[0], r[1]);
    \\        }
    \\    }
    \\
    \\    /// Barrido: las páginas 100% muertas se liberan en O(1) sin tocar su
    \\    /// memoria; las 100% vivas se saltan; las parciales se encolan para
    \\    /// barrido perezoso por clase (sin contaminar caché ni escribir enlaces
    \\    /// en páginas frías). En modos de comprobación (`check`/`sites`/`memcheck`)
    \\    /// se barre todo de forma exacta como antes.
    \\    fn sweep() void {
    \\        const eager_all = check or sites_on or __zy_memcheck == 2;
    \\        var c: usize = 0;
    \\        while (c < NL) : (c += 1) {
    \\            free_head[c] = 0;
    \\            sweep_head[c] = NO_PAGE;
    \\        }
    \\        live = 0;
    \\        var p: usize = top;
    \\        while (p > 0) {
    \\            p -= 1;
    \\            const m = &meta[p];
    \\            switch (m.kind) {
    \\                .small => {
    \\                    const bits = m.bits.?;
    \\                    const cls = m.class;
    \\                    const words = listWords(cls);
    \\                    const size = listSize(cls);
    \\                    const is_bump = bump_end[cls] != 0 and (bump_end[cls] - 1 - base) >> SHIFT == p;
    \\                    // Camino rápido 1: página 100% muerta (sin ningún bit marcado).
    \\                    // Se devuelve entera en O(1) sin tocar un solo byte de los 64 KB.
    \\                    if (!m.marked and !is_bump and !eager_all) {
    \\                        const bs: []u64 = bits[0 .. words * 2];
    \\                        side.free(bs);
    \\                        releasePage(p);
    \\                        continue;
    \\                    }
    \\                    const nw = (@as(usize, m.n) + 63) >> 6;
    \\                    if (!is_bump and !eager_all) {
    \\                        var used: usize = 0;
    \\                        for (bits[words .. words + nw]) |mk| used += @popCount(mk);
    \\                        if (used == 0) {
    \\                            const bs: []u64 = bits[0 .. words * 2];
    \\                            side.free(bs);
    \\                            releasePage(p);
    \\                            continue;
    \\                        }
    \\                        live += used * size;
    \\                        if (used == m.n) {
    \\                            // Camino rápido 2: página 100% viva, nada que barrer.
    \\                            m.swept = true;
    \\                            m.sweep_next = NO_PAGE;
    \\                        } else {
    \\                            // Camino rápido 3: barrido perezoso — copiar marcas a ocupados
    \\                            // y diferir el enlace de libres hasta que la clase necesite memoria.
    \\                            @memcpy(bits[0..nw], bits[words .. words + nw]);
    \\                            m.swept = false;
    \\                            m.sweep_next = sweep_head[cls];
    \\                            sweep_head[cls] = @intCast(p);
    \\                        }
    \\                        continue;
    \\                    }
    \\                    // Página activa de `bump` o modo diagnóstico: barrido inmediato.
    \\                    m.swept = true;
    \\                    m.sweep_next = NO_PAGE;
    \\                    var used: usize = 0;
    \\                    var quarantined: usize = 0;
    \\                    var wi: usize = nw;
    \\                    while (wi > 0) {
    \\                        wi -= 1;
    \\                        const marks = bits[words + wi];
    \\                        used += @popCount(marks);
    \\                        const lim: usize = @min(64, @as(usize, m.n) - wi * 64);
    \\                        const valid: u64 = if (lim == 64) ~@as(u64, 0) else (@as(u64, 1) << @intCast(lim)) - 1;
    \\                        var dead = ~marks & valid;
    \\                        while (dead != 0) {
    \\                            const hb: usize = 63 - @clz(dead);
    \\                            dead &= ~(@as(u64, 1) << @intCast(hb));
    \\                            const a = pageAddr(p) + (wi * 64 + hb) * size;
    \\                            if (__zy_memcheck == 2 and @as(*const usize, @ptrFromInt(a)).* == QUARANTINED) {
    \\                                quarantined += 1;
    \\                                continue;
    \\                            }
    \\                            if (check and bits[wi] & (@as(u64, 1) << @intCast(hb)) != 0) @as(*usize, @ptrFromInt(a + 8)).* = SWEPT;
    \\                            if (sites_on) siteGone(a, size);
    \\                            @as(*usize, @ptrFromInt(a)).* = free_head[cls];
    \\                            free_head[cls] = a;
    \\                        }
    \\                    }
    \\                    live += used * size;
    \\                    if (used == 0 and quarantined == 0 and !is_bump) {
    \\                        var q: usize = m.n;
    \\                        const h = &free_head[cls];
    \\                        while (q > 0) : (q -= 1) h.* = @as(*const usize, @ptrFromInt(h.*)).*;
    \\                        const bs: []u64 = bits[0 .. words * 2];
    \\                        side.free(bs);
    \\                        releasePage(p);
    \\                    }
    \\                },
    \\                .large => {
    \\                    if (m.marked) {
    \\                        live += @as(usize, m.n) * PAGE;
    \\                    } else if (__zy_memcheck == 2 and @as(*const usize, @ptrFromInt(pageAddr(p))).* == QUARANTINED) {
    \\                        // `--memcheck` (mode 2): kept, filled with 0xDB.
    \\                    } else {
    \\                        if (sites_on) siteGone(pageAddr(p), @as(usize, m.n) * PAGE);
    \\                        freeLarge(p);
    \\                    }
    \\                },
    \\                else => {},
    \\            }
    \\        }
    \\        // La página que se está repartiendo vuelve a tener todo su resto por
    \\        // repartir.
    \\        c = 0;
    \\        while (c < NL) : (c += 1) {
    \\            if (bump_end[c] == 0) continue;
    \\            const p2 = (bump_end[c] - 1 - base) >> SHIFT;
    \\            meta[p2].n = @intCast(PAGE / listSize(c));
    \\        }
    \\    }
    \\};
    \\var __zy_gc_normal_tag: u8 = 0;
    \\const __zy_gc_allocator: std.mem.Allocator = .{ .ptr = &__zy_gc_normal_tag, .vtable = &__ZyGc.vtable };
    \\/// Para lo que no puede contener punteros (texto, números): el recolector
    \\/// lo marca sin recorrerlo.
    \\const __zy_gc_atomic: std.mem.Allocator = .{ .ptr = &__ZyGc.atomic_tag, .vtable = &__ZyGc.vtable };
    \\/// El asignador para un búfer de elementos `T`.
    \\inline fn __zy_alloc_for(comptime T: type) std.mem.Allocator {
    \\    @setEvalBranchQuota(100000);
    \\    if (comptime __ZyGc.ptrFree(T)) {
    \\        if (__zy_ms_on) return __zy_coll_alloc();
    \\        return __zy_gc_atomic;
    \\    }
    \\    return __zy_coll_alloc();
    \\}
    \\extern const __global_base: u8;
    \\extern const __data_end: u8;
    \\// La cabecera de la imagen en Windows (la define el enlazador de COFF).
    \\extern const __ImageBase: u8;
    \\// La imagen principal en macOS.
    \\const __zy_dyld_get_image_header = @extern(*const fn (u32) callconv(.c) ?*const anyopaque, .{ .name = "_dyld_get_image_header" });
    \\const __zy_dyld_get_image_vmaddr_slide = @extern(*const fn (u32) callconv(.c) isize, .{ .name = "_dyld_get_image_vmaddr_slide" });
    \\
    \\/// Los registros que conservan valor entre llamadas, a memoria: lo que un
    \\/// marco superior tenga solo en un registro también se ve al recorrer la pila.
    \\inline fn __zy_spill_regs(out: *[32]usize) void {
    \\    // Cada registro se lee como salida de un `asm` vacío: sin operandos de
    \\    // memoria, que el backend propio de Zig (modo Debug) no acepta.
    \\    const arch = @import("builtin").cpu.arch;
    \\    if (arch == .x86_64) {
    \\        out[0] = asm volatile ("" : [r] "={rbx}" (-> usize));
    \\        // El puntero de marco no se puede declarar como salida de un `asm`.
    \\        out[1] = @frameAddress();
    \\        out[2] = asm volatile ("" : [r] "={r12}" (-> usize));
    \\        out[3] = asm volatile ("" : [r] "={r13}" (-> usize));
    \\        out[4] = asm volatile ("" : [r] "={r14}" (-> usize));
    \\        out[5] = asm volatile ("" : [r] "={r15}" (-> usize));
    \\        // En Windows x64 también se conservan rdi y rsi.
    \\        out[6] = asm volatile ("" : [r] "={rdi}" (-> usize));
    \\        out[7] = asm volatile ("" : [r] "={rsi}" (-> usize));
    \\    } else if (arch == .aarch64) {
    \\        out[0] = asm volatile ("" : [r] "={x19}" (-> usize));
    \\        out[1] = asm volatile ("" : [r] "={x20}" (-> usize));
    \\        out[2] = asm volatile ("" : [r] "={x21}" (-> usize));
    \\        out[3] = asm volatile ("" : [r] "={x22}" (-> usize));
    \\        out[4] = asm volatile ("" : [r] "={x23}" (-> usize));
    \\        out[5] = asm volatile ("" : [r] "={x24}" (-> usize));
    \\        out[6] = asm volatile ("" : [r] "={x25}" (-> usize));
    \\        out[7] = asm volatile ("" : [r] "={x26}" (-> usize));
    \\        out[8] = asm volatile ("" : [r] "={x27}" (-> usize));
    \\        out[9] = asm volatile ("" : [r] "={x28}" (-> usize));
    \\        out[10] = @frameAddress();
    \\    }
    \\}
    \\
    \\/// En WebAssembly se recoge al volver a JavaScript (fin de un `export:`).
    \\fn __zy_gc_boundary() void {
    \\    if (!__zy_is_wasm) return;
    \\    if (__ZyGc.live >= __ZyGc.next_gc and __ZyGc.enabled and !__ZyGc.collecting) __ZyGc.collect(0);
    \\}
    \\
    \\/// Scope bump-stack arena for non-escaping local/per-frame allocations
    \\/// (goose §7). O(1) single-write reset on scope or frame exit; active
    \\/// prefix `[0..__zy_arena_top]` is scanned as a GC root so arena objects
    \\/// can safely reference GC values, and overflow falls back to `__zy_heap`.
    \\const __ZY_ARENA_CAP: usize = 4 << 20;
    \\threadlocal var __zy_arena_buf_ptr: ?[*]u8 = null;
    \\threadlocal var __zy_arena_top: usize = 0;
    \\inline fn __zy_arena_mark() usize {
    \\    return __zy_arena_top;
    \\}
    \\inline fn __zy_arena_reset(m: usize) void {
    \\    __zy_arena_top = m;
    \\}
    \\fn __zy_arena_ensure() ?[*]u8 {
    \\    if (__zy_arena_buf_ptr) |p| return p;
    \\    const sl = __ZyGc.side.alloc(u8, __ZY_ARENA_CAP) catch return null;
    \\    __zy_arena_buf_ptr = sl.ptr;
    \\    return sl.ptr;
    \\}
    \\fn __zy_arena_alloc_bytes(n: usize, align_val: usize) ?[*]u8 {
    \\    if (__zy_memcheck != 0 or __zy_is_wasm) return null;
    \\    const base = __zy_arena_ensure() orelse return null;
    \\    const a = std.mem.alignForward(usize, __zy_arena_top, align_val);
    \\    if (a + n > __ZY_ARENA_CAP) return null;
    \\    __zy_arena_top = a + n;
    \\    const p = base + a;
    \\    @memset(p[0..n], 0);
    \\    return p;
    \\}
    \\fn __zy_arena_create(comptime T: type) *T {
    \\    if (__zy_arena_alloc_bytes(@sizeOf(T), @max(@alignOf(T), 8))) |raw| {
    \\        return @ptrCast(@alignCast(raw));
    \\    }
    \\    return __zy_pool_create(T);
    \\}
    \\
;
