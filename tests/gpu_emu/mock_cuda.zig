//! Un driver de CUDA simulado (`libcuda.so.1`) para probar rt_cuda.zig sin
//! GPU de NVIDIA. Implementa la parte de la API del driver que usa Zython,
//! con las mismas firmas, y en lugar de la GPU ejecuta cada núcleo en la CPU
//! con su variante `host` (codegen/gpu_llvm.zig, `<núcleo>_emu`), cargada de
//! `ZY_MOCK_CUDA_HOST` (una biblioteca compilada de `kernels_host.ll`).
//!
//! Comprueba lo que exigiría el driver real y deja un registro en
//! `ZY_MOCK_CUDA_LOG`: PTX con `.version` y el `.entry` de cada núcleo que se
//! pide, bloques de 256 hilos, punteros del dispositivo que existen y copias
//! que caben.
const std = @import("std");

const H = ?*anyopaque;
const Dev = u64;

extern "c" fn fflush(f: *std.c.FILE) c_int;

var host_lib: ?*anyopaque = null;
var ptx_text: ?[]const u8 = null;
var log_file: ?*std.c.FILE = null;
var launches: usize = 0;

fn log(comptime fmt: []const u8, args: anytype) void {
    // Las copias (libcublas) abren el registro para añadir.
    if (log_file == null) if (std.c.getenv("ZY_MOCK_CUDA_LOG")) |p| {
        log_file = std.c.fopen(p, "a");
    };
    const f = log_file orelse return;
    var buf: [512]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, fmt ++ "\n", args) catch return;
    _ = std.c.fwrite(s.ptr, 1, s.len, f);
    _ = fflush(f);
}

/// Las reservas del "dispositivo" (memoria normal), para validar punteros.
const Alloc = struct { p: usize, n: usize };
var allocs: [256]Alloc = undefined;
var n_allocs: usize = 0;
export fn zy_mock_find(p: usize, bytes: usize) bool {
    return find(p, bytes);
}
fn find(p: Dev, bytes: usize) bool {
    for (allocs[0..n_allocs]) |a| if (p >= a.p and p + bytes <= a.p + a.n) return true;
    return false;
}

export fn cuInit(flags: u32) i32 {
    if (flags != 0) return 1;
    if (std.c.getenv("ZY_MOCK_CUDA_LOG")) |p| log_file = std.c.fopen(p, "a");
    const hl = std.c.getenv("ZY_MOCK_CUDA_HOST") orelse return 100; // CUDA_ERROR_NO_DEVICE
    host_lib = std.c.dlopen(hl, .{ .NOW = true });
    if (host_lib == null) return 100;
    log("cuInit", .{});
    return 0;
}
export fn cuDeviceGetCount(n: *i32) i32 {
    n.* = 1;
    return 0;
}
export fn cuDeviceGet(d: *i32, ord: i32) i32 {
    if (ord != 0) return 101;
    d.* = 0;
    return 0;
}
export fn cuDeviceGetAttribute(v: *i32, attr: i32, d: i32) i32 {
    _ = d;
    // 87: relación de rendimiento f32/f64; `ZY_MOCK_CUDA_F64=1` finge una
    // GPU de cálculo.
    v.* = if (attr == 87) (if (std.c.getenv("ZY_MOCK_CUDA_F64") != null) 2 else 32) else 0;
    return 0;
}
export fn cuDevicePrimaryCtxRetain(c: *H, d: i32) i32 {
    _ = d;
    c.* = @ptrFromInt(0x1000);
    return 0;
}
export fn cuCtxSetCurrent(c: H) i32 {
    return if (c == null) 1 else 0;
}
export fn cuModuleLoadData(m: *H, image: ?*const anyopaque) i32 {
    const s = std.mem.span(@as([*:0]const u8, @ptrCast(image orelse return 1)));
    if (std.mem.indexOf(u8, s, ".version") == null or std.mem.indexOf(u8, s, ".entry") == null) {
        log("cuModuleLoadData: no es PTX", .{});
        return 200; // CUDA_ERROR_INVALID_IMAGE
    }
    ptx_text = s;
    log("cuModuleLoadData: {d} bytes", .{s.len});
    m.* = @ptrFromInt(0x2000);
    return 0;
}
const Fn = struct {
    emu: *const fn ([*]?*anyopaque, u32, u32) callconv(.c) void,
    /// A hand-written kernel (`zyck…`): `<name>_emu(params)` runs one GPU
    /// thread, whose coordinates are in the library's `zy_emu_ids`.
    custom: ?*const fn ([*]?*anyopaque) callconv(.c) void = null,
};
var fns: [64]Fn = undefined;
var n_fns: usize = 0;
export fn cuModuleGetFunction(f: *H, m: H, name: [*:0]const u8) i32 {
    _ = m;
    const ptx = ptx_text orelse return 1;
    var want: [128]u8 = undefined;
    const needle = std.fmt.bufPrint(&want, ".entry {s}(", .{std.mem.span(name)}) catch return 1;
    if (std.mem.indexOf(u8, ptx, needle) == null) {
        log("cuModuleGetFunction: {s} no está en el PTX", .{std.mem.span(name)});
        return 500; // CUDA_ERROR_NOT_FOUND
    }
    var sym: [128]u8 = undefined;
    const sn = std.fmt.bufPrintZ(&sym, "{s}_emu", .{std.mem.span(name)}) catch return 1;
    const p = std.c.dlsym(host_lib, sn) orelse return 500;
    fns[n_fns] = .{ .emu = @ptrCast(p) };
    if (std.mem.startsWith(u8, std.mem.span(name), "zyck")) {
        fns[n_fns].custom = @ptrCast(p);
        // The block's barrier, for `gpu.syncthreads()`.
        if (std.c.dlsym(host_lib, "zy_emu_sync_fn")) |sp| {
            const slot: *?*const fn () callconv(.c) void = @ptrCast(@alignCast(sp));
            slot.* = &emuSync;
        }
    }
    f.* = @ptrCast(&fns[n_fns]);
    n_fns += 1;
    log("cuModuleGetFunction: {s}", .{std.mem.span(name)});
    return 0;
}
export fn cuMemAlloc_v2(p: *Dev, bytes: usize) i32 {
    const m = std.c.malloc(bytes) orelse return 2;
    p.* = @intFromPtr(m);
    allocs[n_allocs] = .{ .p = @intFromPtr(m), .n = bytes };
    n_allocs += 1;
    return 0;
}
export fn cuMemFree_v2(p: Dev) i32 {
    for (allocs[0..n_allocs], 0..) |a, i| if (a.p == p) {
        std.c.free(@ptrFromInt(p));
        allocs[i] = allocs[n_allocs - 1];
        n_allocs -= 1;
        return 0;
    };
    return 1;
}
export fn cuMemcpyHtoD_v2(dst: Dev, src: ?*const anyopaque, bytes: usize) i32 {
    if (!find(dst, bytes)) {
        log("cuMemcpyHtoD: destino fuera de una reserva", .{});
        return 1;
    }
    @memcpy(@as([*]u8, @ptrFromInt(dst))[0..bytes], @as([*]const u8, @ptrCast(src.?))[0..bytes]);
    return 0;
}
export fn cuMemcpyDtoH_v2(dst: ?*anyopaque, src: Dev, bytes: usize) i32 {
    if (!find(src, bytes)) {
        log("cuMemcpyDtoH: origen fuera de una reserva", .{});
        return 1;
    }
    @memcpy(@as([*]u8, @ptrCast(dst.?))[0..bytes], @as([*]const u8, @ptrFromInt(src))[0..bytes]);
    return 0;
}
export fn cuLaunchKernel(f: H, gx: u32, gy: u32, gz: u32, bx: u32, by: u32, bz: u32, shmem: u32, stream: H, params: ?[*]?*anyopaque, extra: ?[*]?*anyopaque) i32 {
    _ = stream;
    if (extra != null or params == null) return 1;
    {
        const fc: *Fn = @ptrCast(@alignCast(f.?));
        if (fc.custom != null) return launchCustom(fc, .{ gx, gy, gz }, .{ bx, by, bz }, params.?);
    }
    if (bx != 256 or by != 1 or bz != 1 or gy != 1 or gz != 1 or shmem != 0 or gx == 0) {
        log("cuLaunchKernel: forma inesperada {d}x{d}x{d} / {d}x{d}x{d}", .{ gx, gy, gz, bx, by, bz });
        return 1;
    }
    const fnp: *Fn = @ptrCast(@alignCast(f.?));
    var b: u32 = 0;
    while (b < gx) : (b += 1) fnp.emu(params.?, b, bx);
    launches += 1;
    log("cuLaunchKernel: {d} bloques", .{gx});
    return 0;
}

// ── Hand-written kernels: every block with one real thread per GPU
// thread, and a real barrier ──────────────────────────────────────────
const Bar = struct {
    n: u32 = 0,
    count: std.atomic.Value(u32) = .init(0),
    gen: std.atomic.Value(u32) = .init(0),
};
var bar: Bar = .{};
fn emuSync() callconv(.c) void {
    const g = bar.gen.load(.acquire);
    if (bar.count.fetchAdd(1, .acq_rel) + 1 == bar.n) {
        bar.count.store(0, .monotonic);
        _ = bar.gen.fetchAdd(1, .release);
        return;
    }
    while (bar.gen.load(.acquire) == g) std.Thread.yield() catch {};
}
const Thr = struct { ids: [12]u32, f: *const fn ([*]?*anyopaque) callconv(.c) void, params: [*]?*anyopaque };
fn emuThread(t: Thr) void {
    // This thread's own copy of the library's thread-local `zy_emu_ids`.
    const p = std.c.dlsym(host_lib, "zy_emu_ids") orelse return;
    const ids: *[12]u32 = @ptrCast(@alignCast(p));
    ids.* = t.ids;
    t.f(t.params);
}
fn launchCustom(fnp: *Fn, g: [3]u32, b: [3]u32, params: [*]?*anyopaque) i32 {
    const bt = b[0] * b[1] * b[2];
    if (bt == 0 or bt > 1024 or g[0] == 0 or g[1] == 0 or g[2] == 0) {
        log("cuLaunchKernel: forma inválida {d}x{d}x{d} / {d}x{d}x{d}", .{ g[0], g[1], g[2], b[0], b[1], b[2] });
        return 1;
    }
    var ths: [1024]std.Thread = undefined;
    var bz: u32 = 0;
    while (bz < g[2]) : (bz += 1) {
        var by: u32 = 0;
        while (by < g[1]) : (by += 1) {
            var bx: u32 = 0;
            while (bx < g[0]) : (bx += 1) {
                bar = .{ .n = bt };
                for (0..bt) |ti| {
                    const t: u32 = @intCast(ti);
                    const ids = [12]u32{ t % b[0], (t / b[0]) % b[1], t / (b[0] * b[1]), bx, by, bz, b[0], b[1], b[2], g[0], g[1], g[2] };
                    // Big stacks: the program's thread-local storage comes
                    // out of them.
                    ths[ti] = std.Thread.spawn(.{ .stack_size = 4 << 20 }, emuThread, .{Thr{ .ids = ids, .f = fnp.custom.?, .params = params }}) catch {
                        log("cuLaunchKernel: no se pudo crear el hilo {d}", .{ti});
                        return 2;
                    };
                }
                for (ths[0..bt]) |th| th.join();
            }
        }
    }
    launches += 1;
    log("cuLaunchKernel: {d}x{d}x{d} bloques de {d}x{d}x{d}", .{ g[0], g[1], g[2], b[0], b[1], b[2] });
    return 0;
}
export fn cuCtxSynchronize() i32 {
    return 0;
}

// ── cuBLAS (la misma biblioteca copiada como libcublas.so.12) ─────────
export fn cublasCreate_v2(h: *H) i32 {
    h.* = @ptrFromInt(0x3000);
    return 0;
}
export fn cublasSgemm_v2(h: H, ta: i32, tb: i32, m: i32, n: i32, k: i32, alpha: *const f32, pa: Dev, lda: i32, pb: Dev, ldb: i32, beta: *const f32, pc: Dev, ldc: i32) i32 {
    if (h == null) return 1;
    return sgemmCpu(ta, tb, 0, m, n, k, alpha, pa, lda, pb, ldb, beta, pc, ldc);
}
/// `sgemm` por columnas (el de cuBLAS y rocBLAS) en la CPU, con las
/// comprobaciones del de verdad: dimensiones de reserva y punteros del
/// dispositivo.
fn sgemmCpu(ta: i32, tb: i32, none: i32, m: i32, n: i32, k: i32, alpha: *const f32, pa: usize, lda: i32, pb: usize, ldb: i32, beta: *const f32, pc: usize, ldc: i32) i32 {
    if (ta != none or tb != none) {
        log("sgemm: traspuestas inesperadas", .{});
        return 1;
    }
    if (lda < @max(1, m) or ldb < @max(1, k) or ldc < @max(1, m)) {
        log("sgemm: lda/ldb/ldc inválidos", .{});
        return 1;
    }
    const mu: usize = @intCast(m);
    const nu: usize = @intCast(n);
    const ku: usize = @intCast(k);
    // Las reservas las hizo la biblioteca del runtime (otra copia de ésta):
    // se consultan a través de ella.
    const main_lib = std.c.dlopen("libcuda.so.1", .{ .LAZY = true, .NOLOAD = true }) orelse return 1;
    const mf: *const fn (usize, usize) callconv(.c) bool = @ptrCast(@alignCast(std.c.dlsym(main_lib, "zy_mock_find") orelse return 1));
    if (!mf(pa, @as(usize, @intCast(lda)) * ku * 4) or !mf(pb, @as(usize, @intCast(ldb)) * nu * 4) or !mf(pc, @as(usize, @intCast(ldc)) * nu * 4)) {
        log("sgemm: punteros fuera de una reserva", .{});
        return 1;
    }
    const a: [*]const f32 = @ptrFromInt(pa);
    const b: [*]const f32 = @ptrFromInt(pb);
    const c: [*]f32 = @ptrFromInt(pc);
    for (0..nu) |j| for (0..mu) |i| {
        var s: f32 = 0;
        for (0..ku) |l| s += a[i + l * @as(usize, @intCast(lda))] * b[l + j * @as(usize, @intCast(ldb))];
        const ci = i + j * @as(usize, @intCast(ldc));
        c[ci] = alpha.* * s + (if (beta.* == 0) 0 else beta.* * c[ci]);
    };
    log("sgemm {d}x{d}x{d}", .{ m, n, k });
    return 0;
}

