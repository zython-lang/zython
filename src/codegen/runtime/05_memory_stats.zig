// ---- runtime/05_memory_stats.zig ----
// ---- String methods (Fase 0) ----
// Fresh strings come from a reusing general-purpose allocator. The page
// allocator used before cost an mmap syscall and a whole 4 KiB page per
// string (e.g. every `str(i)` or concatenation in a loop).
// ── Perfilado de memoria (ZY_MEMSTATS=1) ─────────────────────────
//
// Un asignador que cuenta bytes y se acuerda de quién los pidió. Se elige
// al arrancar, así que cuando está apagado el camino caliente no tiene ni
// una comprobación de más: `__zy_coll_alloc()` devuelve el asignador de
// siempre.
//
// Sirve para responder la única pregunta que importa cuando un programa
// crece sin parar: **qué sigue vivo y quién lo reservó**. Las direcciones
// que imprime se traducen con `addr2line -e <programa> -f -C <dirección>`.
var __zy_ms_on = false;
var __zy_ms_str: usize = 0;
var __zy_ms_str_free: usize = 0;
var __zy_ms_coll: usize = 0;
var __zy_ms_coll_free: usize = 0;
var __zy_ms_pool: usize = 0;
const __ZY_MS_LIVE = 1 << 22;
var __zy_ms_lptr: []usize = &.{};
var __zy_ms_lsite: []usize = &.{};
var __zy_ms_llen: []u32 = &.{};
const __ZY_MS_SITES = 4096;
// Las tablas se reservan al arrancar y solo si el perfilador está
// encendido. Declaradas como arrays fijos ocupaban 240 KB en **todos**
// los programas —y 64 KB de ellos dentro del archivo, porque un array de
// `[]const u8` inicializado con `""` no es todo ceros y no cabe en
// `.bss`—, para una herramienta que solo se usa con `ZY_MEMSTATS=1`.
var __zy_ms_saddr: []usize = &.{};
var __zy_ms_slive: []usize = &.{};
var __zy_ms_sn: []usize = &.{};
var __zy_ms_plive: []usize = &.{};
var __zy_ms_pn: []usize = &.{};
var __zy_ms_sname: [][]const u8 = &.{};
var __zy_ms_sline: []u32 = &.{};
fn __zy_ms_site(a: usize) usize {
    var i = (a >> 3) % __ZY_MS_SITES;
    var g: usize = 0;
    while (g < __ZY_MS_SITES) : (g += 1) {
        if (__zy_ms_saddr[i] == 0 or __zy_ms_saddr[i] == a) { __zy_ms_saddr[i] = a; return i; }
        i = (i + 1) % __ZY_MS_SITES;
    }
    return 0;
}
// El sitio que de verdad interesa no es la dirección de retorno del
// asignador —que el inlineado de Zig vuelve ilegible— sino la línea de
// Zython que estaba corriendo. La pila de marcos ya la lleva puesta el
// programa para los `Traceback`, así que basta con leer su cima.
// `ZY_MEMSTATS_UP=n` atribuye cada reserva al marco n niveles más arriba:
// con 1, a quien llamó a la función que reserva. Es lo que hace falta
// cuando la que reserva es un ayudante (`utf8_str`) y la pregunta es quién
// se queda con lo que devuelve.
var __zy_ms_up: usize = 0;
fn __zy_ms_cursite(ra: usize) usize {
    if (__zy_depth == 0 or __zy_depth > __zy_frames.len) return __zy_ms_site(ra);
    const f = __zy_frames[__zy_depth - 1 - @min(__zy_ms_up, __zy_depth - 1)];
    const key = (@intFromPtr(f.name.ptr) ^ (@as(usize, f.line) *% 0x9E3779B1));
    var i = (key >> 3) % __ZY_MS_SITES;
    var g: usize = 0;
    while (g < __ZY_MS_SITES) : (g += 1) {
        if (__zy_ms_sname[i].len == 0) {
            __zy_ms_sname[i] = f.name;
            __zy_ms_sline[i] = f.line;
            return i;
        }
        if (__zy_ms_sline[i] == f.line and __zy_ms_sname[i].ptr == f.name.ptr) return i;
        i = (i + 1) % __ZY_MS_SITES;
    }
    return 0;
}
fn __zy_ms_slot(p: usize) usize {
    var i = (p >> 4) % __ZY_MS_LIVE;
    var g: usize = 0;
    while (g < __ZY_MS_LIVE) : (g += 1) {
        if (__zy_ms_lptr[i] == 0 or __zy_ms_lptr[i] == p) return i;
        i = (i + 1) % __ZY_MS_LIVE;
    }
    return 0;
}
const __ZyMsAlloc = struct {
    which: u8,
    fn alloc(ctx: *anyopaque, len: usize, a: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *const @This() = @ptrCast(@alignCast(ctx));
        if (self.which == 0) __zy_ms_str += len else __zy_ms_coll += len;
        const r = __zy_heap.vtable.alloc(__zy_heap.ptr, len, a, ra);
        if (r) |pp| {
            const i = __zy_ms_slot(@intFromPtr(pp));
            __zy_ms_lptr[i] = @intFromPtr(pp);
            __zy_ms_llen[i] = @truncate(len);
            const sx = __zy_ms_cursite(ra);
            __zy_ms_lsite[i] = sx;
            __zy_ms_slive[sx] += len;
            __zy_ms_sn[sx] += 1;
        }
        return r;
    }
    fn resize(ctx: *anyopaque, buf: []u8, a: std.mem.Alignment, new_len: usize, ra: usize) bool {
        _ = ctx;
        return __zy_heap.vtable.resize(__zy_heap.ptr, buf, a, new_len, ra);
    }
    fn remap(ctx: *anyopaque, buf: []u8, a: std.mem.Alignment, new_len: usize, ra: usize) ?[*]u8 {
        const self: *const @This() = @ptrCast(@alignCast(ctx));
        if (new_len > buf.len) {
            if (self.which == 0) __zy_ms_str += new_len - buf.len else __zy_ms_coll += new_len - buf.len;
        }
        const r = __zy_heap.vtable.remap(__zy_heap.ptr, buf, a, new_len, ra);
        if (r) |pp| {
            const old = __zy_ms_slot(@intFromPtr(buf.ptr));
            if (__zy_ms_lptr[old] == @intFromPtr(buf.ptr)) __zy_ms_lptr[old] = 0;
            const i = __zy_ms_slot(@intFromPtr(pp));
            __zy_ms_lptr[i] = @intFromPtr(pp);
            __zy_ms_llen[i] = @truncate(new_len);
            const sx = __zy_ms_cursite(ra);
            __zy_ms_lsite[i] = sx;
            __zy_ms_slive[sx] += new_len;
            __zy_ms_sn[sx] += 1;
        }
        return r;
    }
    fn free(ctx: *anyopaque, buf: []u8, a: std.mem.Alignment, ra: usize) void {
        const self: *const @This() = @ptrCast(@alignCast(ctx));
        if (self.which == 0) __zy_ms_str_free += buf.len else __zy_ms_coll_free += buf.len;
        const i = __zy_ms_slot(@intFromPtr(buf.ptr));
        if (__zy_ms_lptr[i] == @intFromPtr(buf.ptr)) {
            const sx = __zy_ms_lsite[i];
            __zy_ms_slive[sx] -|= __zy_ms_llen[i];
            __zy_ms_lptr[i] = 0;
        }
        __zy_heap.vtable.free(__zy_heap.ptr, buf, a, ra);
    }
    const vt = std.mem.Allocator.VTable{ .alloc = alloc, .resize = resize, .remap = remap, .free = free };
};
var __zy_ms_ctx_str = __ZyMsAlloc{ .which = 0 };
var __zy_ms_ctx_coll = __ZyMsAlloc{ .which = 1 };
// El texto no contiene punteros: el recolector lo marca sin recorrerlo.
var __zy_a_str: std.mem.Allocator = __zy_gc_atomic;
var __zy_a_coll: std.mem.Allocator = __zy_heap;
fn __zy_mem_init() void {
    // WASI: el anfitrión preabre `/` y dice cuál es el directorio actual.
    if (__zy_is_wasm) {
        if (std.c.getenv("ZY_WASI_CWD")) |d| _ = std.c.chdir(d);
    }
    const v = std.c.getenv("ZY_MEMSTATS") orelse return;
    if (std.mem.span(v).len == 0) return;
    if (std.c.getenv("ZY_MEMSTATS_UP")) |up| __zy_ms_up = std.fmt.parseInt(usize, std.mem.span(up), 10) catch 0;
    __zy_ms_lptr = __zy_heap.alloc(usize, __ZY_MS_LIVE) catch return;
    __zy_ms_lsite = __zy_heap.alloc(usize, __ZY_MS_LIVE) catch return;
    __zy_ms_llen = __zy_heap.alloc(u32, __ZY_MS_LIVE) catch return;
    @memset(__zy_ms_lptr, 0);
    const ga = __zy_heap;
    __zy_ms_saddr = ga.alloc(usize, __ZY_MS_SITES) catch return;
    __zy_ms_slive = ga.alloc(usize, __ZY_MS_SITES) catch return;
    __zy_ms_sn = ga.alloc(usize, __ZY_MS_SITES) catch return;
    __zy_ms_plive = ga.alloc(usize, __ZY_MS_SITES) catch return;
    __zy_ms_pn = ga.alloc(usize, __ZY_MS_SITES) catch return;
    __zy_ms_sname = ga.alloc([]const u8, __ZY_MS_SITES) catch return;
    __zy_ms_sline = ga.alloc(u32, __ZY_MS_SITES) catch return;
    @memset(__zy_ms_saddr, 0);
    @memset(__zy_ms_slive, 0);
    @memset(__zy_ms_sn, 0);
    @memset(__zy_ms_plive, 0);
    @memset(__zy_ms_pn, 0);
    @memset(__zy_ms_sline, 0);
    for (__zy_ms_sname) |*n| n.* = "";
    __zy_ms_on = true;
    __zy_a_str = .{ .ptr = &__zy_ms_ctx_str, .vtable = &__ZyMsAlloc.vt };
    __zy_a_coll = .{ .ptr = &__zy_ms_ctx_coll, .vtable = &__ZyMsAlloc.vt };
}
/// `printf` de diagnóstico a stderr, sin pasar por `std.debug.print`.
///
/// `std.debug.print` toma el candado de stderr de la biblioteca estándar,
/// y ese candado arrastra al binario la implementación de E/S completa de
/// Zig: con ella entran el resolutor de DNS, el lanzador de procesos y el
/// creador de ficheros, porque todos cuelgan de la misma tabla de
/// funciones. Son ~90 KB en **todos** los programas, por un mensaje que
/// solo se imprime con `ZY_MEMSTATS=1`.
fn __zy_eprint(comptime fmt: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, fmt, args) catch return;
    __zy_write_stderr(text);
}
fn __zy_mem_report() void {
    if (__ZyGc.stats) __zy_eprint("[gc] end: {d} KB live, {d} pages, {d} collections\n", .{ __ZyGc.live >> 10, __ZyGc.top, __ZyGc.collections });
    if (__ZyGc.sites_on) __ZyGc.sitesReport();
    if (!__zy_ms_on) return;
    __zy_eprint("\n[memstats] texto: {d} reservados, {d} liberados, {d} vivos\n", .{
        __zy_ms_str, __zy_ms_str_free, __zy_ms_str -| __zy_ms_str_free });
    __zy_eprint("[memstats] contenedores: {d} reservados, {d} liberados, {d} vivos\n", .{
        __zy_ms_coll, __zy_ms_coll_free, __zy_ms_coll -| __zy_ms_coll_free });
    __zy_eprint("[memstats] pool de objetos: {d}\n", .{__zy_ms_pool});
    const __ms_top: usize = if (std.c.getenv("ZY_MEMSTATS_ALL") != null) 200 else 16;
    var top: usize = 0;
    while (top < __ms_top) : (top += 1) {
        var best: usize = 0;
        var bi: usize = 0;
        var i: usize = 0;
        while (i < __ZY_MS_SITES) : (i += 1) {
            if (__zy_ms_slive[i] > best) { best = __zy_ms_slive[i]; bi = i; }
        }
        if (best == 0) break;
        if (__zy_ms_sname[bi].len > 0) {
            __zy_eprint("[memstats] {s}:{d}  vivos={d}  reservas={d}\n", .{ __zy_ms_sname[bi], __zy_ms_sline[bi], best, __zy_ms_sn[bi] });
        } else {
            __zy_eprint("[memstats] 0x{x}  vivos={d}  reservas={d}\n", .{ __zy_ms_saddr[bi], best, __zy_ms_sn[bi] });
        }
        __zy_ms_slive[bi] = 0;
    }
    __zy_ms_report_pool();
}
fn __zy_ms_report_pool() void {
    const __ms_ptop: usize = if (std.c.getenv("ZY_MEMSTATS_ALL") != null) 200 else 12;
    var top: usize = 0;
    while (top < __ms_ptop) : (top += 1) {
        var best: usize = 0;
        var bi: usize = 0;
        var i: usize = 0;
        while (i < __ZY_MS_SITES) : (i += 1) {
            if (__zy_ms_plive[i] > best) { best = __zy_ms_plive[i]; bi = i; }
        }
        if (best == 0) break;
        __zy_eprint("[memstats] pool {s}:{d}  vivos={d}  reservas={d}\n", .{ __zy_ms_sname[bi], __zy_ms_sline[bi], best, __zy_ms_pn[bi] });
        __zy_ms_plive[bi] = 0;
    }
}

// Zig's compiler_rt `memset` (the one a program gets) stores a byte at a time:
// `[True] * n`, a slot cleared, a buffer filled ran at ~4 instructions a byte.
// An executable on ELF gets this one instead (compiler_rt's is weak): words of
// 8 bytes. (`volatile`: LLVM would otherwise see the loops as a `memset` and
// call this very function from itself.)
comptime {
    const b = @import("builtin");
    // Only provide a fallback memset when not linking libc; otherwise let
    // glibc/musl/CRT supply its tuned AVX2/AVX-512/ERMS memset.
    if (b.output_mode == .Exe and b.object_format == .elf and b.mode != .Debug and !b.link_libc)
        @export(&__zy_memset, .{ .name = "memset", .linkage = .weak });
}
fn __zy_memset(dest: ?[*]u8, c: u8, len: usize) callconv(.c) ?[*]u8 {
    @setRuntimeSafety(false);
    const d = dest orelse return dest;
    var i: usize = 0;
    if (len >= 16) {
        const w: u64 = @as(u64, c) *% 0x0101010101010101;
        // (Up to an 8-byte boundary, then whole words.)
        while (@intFromPtr(d + i) & 7 != 0) : (i += 1) @as(*volatile u8, @ptrCast(d + i)).* = c;
        const words: [*]volatile u64 = @ptrCast(@alignCast(d + i));
        const nw = (len - i) / 8;
        var k: usize = 0;
        while (k < nw) : (k += 1) words[k] = w;
        i += nw * 8;
    }
    while (i < len) : (i += 1) @as(*volatile u8, @ptrCast(d + i)).* = c;
    return dest;
}
