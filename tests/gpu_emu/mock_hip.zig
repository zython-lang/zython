//! ROCm simulado (`libamdhip64.so` y `libhiprtc.so`, la misma biblioteca con
//! los dos nombres) para probar rt_hip.zig sin GPU de AMD.
//!
//! `hiprtcCompileProgram` compila de verdad el texto recibido: con `clang++`
//! para la CPU, precedido de `ZY_MOCK_HIP_PRELUDE` (hip_cpu_prelude.h: un
//! hilo real por hilo de GPU y barreras de verdad) y con un envoltorio
//! `<núcleo>_emu` por núcleo que recibe los parámetros como
//! `hipModuleLaunchKernel` (se sacan de la firma de cada `__global__`). El
//! "código" es la ruta de la biblioteca resultante.
//!
//! Registro en `ZY_MOCK_HIP_LOG` (compilaciones, núcleos, lanzamientos) y
//! las mismas comprobaciones que el driver de CUDA simulado.
const std = @import("std");

const H = ?*anyopaque;
extern "c" fn fflush(f: *std.c.FILE) c_int;
extern "c" fn system(cmd: [*:0]const u8) c_int;

var log_file: ?*std.c.FILE = null;
fn log(comptime fmt: []const u8, args: anytype) void {
    // Cada biblioteca (libamdhip64 y libhiprtc son copias) abre el registro.
    if (log_file == null) if (std.c.getenv("ZY_MOCK_HIP_LOG")) |p| {
        log_file = std.c.fopen(p, "a");
    };
    const f = log_file orelse return;
    var buf: [512]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, fmt ++ "\n", args) catch return;
    _ = std.c.fwrite(s.ptr, 1, s.len, f);
    _ = fflush(f);
}
const A = std.heap.c_allocator;

// ── HIP ────────────────────────────────────────────────────────────────
export fn hipInit(flags: u32) i32 {
    if (flags != 0) return 1;
    log("hipInit", .{});
    return 0;
}
export fn hipGetDeviceCount(n: *i32) i32 {
    n.* = 1;
    return 0;
}
export fn hipSetDevice(d: i32) i32 {
    return if (d == 0) 0 else 1;
}
export fn hipDeviceGetName(buf: [*]u8, len: i32, d: i32) i32 {
    _ = d;
    const name = "Zython mock gfx1030";
    if (len <= name.len) return 1;
    @memcpy(buf[0..name.len], name);
    buf[name.len] = 0;
    return 0;
}
export fn hipModuleLoadData(m: *H, image: ?*const anyopaque) i32 {
    const path: [*:0]const u8 = @ptrCast(image orelse return 1);
    const h = std.c.dlopen(path, .{ .NOW = true }) orelse {
        log("hipModuleLoadData: no se pudo cargar {s}", .{std.mem.span(path)});
        return 200;
    };
    m.* = h;
    log("hipModuleLoadData", .{});
    return 0;
}
const Fn = struct {
    emu: *const fn ([*]?*anyopaque, u32, u32, u32, u32, u32, u32, u32, u32, u32) callconv(.c) void,
    /// A hand-written kernel (`zyck…`): any grid and block.
    custom: bool = false,
};
var fns: [64]Fn = undefined;
var n_fns: usize = 0;
export fn hipModuleGetFunction(f: *H, m: H, name: [*:0]const u8) i32 {
    var sym: [128]u8 = undefined;
    const sn = std.fmt.bufPrintZ(&sym, "{s}_emu", .{std.mem.span(name)}) catch return 1;
    const p = std.c.dlsym(m, sn) orelse {
        log("hipModuleGetFunction: {s} no está", .{std.mem.span(name)});
        return 500;
    };
    fns[n_fns] = .{ .emu = @ptrCast(p), .custom = std.mem.startsWith(u8, std.mem.span(name), "zyck") };
    f.* = @ptrCast(&fns[n_fns]);
    n_fns += 1;
    log("hipModuleGetFunction: {s}", .{std.mem.span(name)});
    return 0;
}
const Alloc = struct { p: usize, n: usize };
var allocs: [256]Alloc = undefined;
var n_allocs: usize = 0;
export fn zy_mock_find(p: usize, bytes: usize) bool {
    return find(p, bytes);
}
fn find(p: usize, bytes: usize) bool {
    for (allocs[0..n_allocs]) |a| if (p >= a.p and p + bytes <= a.p + a.n) return true;
    return false;
}
export fn hipMalloc(p: *H, bytes: usize) i32 {
    const m = std.c.malloc(bytes) orelse return 2;
    p.* = m;
    allocs[n_allocs] = .{ .p = @intFromPtr(m), .n = bytes };
    n_allocs += 1;
    return 0;
}
export fn hipFree(p: H) i32 {
    for (allocs[0..n_allocs], 0..) |a, i| if (a.p == @intFromPtr(p)) {
        std.c.free(p);
        allocs[i] = allocs[n_allocs - 1];
        n_allocs -= 1;
        return 0;
    };
    return 1;
}
export fn hipMemcpyHtoD(dst: H, src: ?*const anyopaque, bytes: usize) i32 {
    if (!find(@intFromPtr(dst), bytes)) {
        log("hipMemcpyHtoD: destino fuera de una reserva", .{});
        return 1;
    }
    @memcpy(@as([*]u8, @ptrCast(dst.?))[0..bytes], @as([*]const u8, @ptrCast(src.?))[0..bytes]);
    return 0;
}
export fn hipMemcpyDtoH(dst: ?*anyopaque, src: H, bytes: usize) i32 {
    if (!find(@intFromPtr(src), bytes)) {
        log("hipMemcpyDtoH: origen fuera de una reserva", .{});
        return 1;
    }
    @memcpy(@as([*]u8, @ptrCast(dst.?))[0..bytes], @as([*]const u8, @ptrCast(src.?))[0..bytes]);
    return 0;
}
export fn hipModuleLaunchKernel(f: H, gx: u32, gy: u32, gz: u32, bx: u32, by: u32, bz: u32, shmem: u32, stream: H, params: ?[*]?*anyopaque, extra: ?[*]?*anyopaque) i32 {
    _ = stream;
    if (extra != null or params == null) return 1;
    const fnp: *Fn = @ptrCast(@alignCast(f.?));
    if (fnp.custom) {
        const bt = bx * by * bz;
        if (bt == 0 or bt > 1024 or gx == 0 or gy == 0 or gz == 0 or shmem != 0) {
            log("hipModuleLaunchKernel: forma inválida", .{});
            return 1;
        }
    } else if (bx != 256 or by != 1 or bz != 1 or gy != 1 or gz != 1 or shmem != 0 or gx == 0) {
        log("hipModuleLaunchKernel: forma inesperada", .{});
        return 1;
    }
    var z: u32 = 0;
    while (z < gz) : (z += 1) {
        var y: u32 = 0;
        while (y < gy) : (y += 1) {
            var x: u32 = 0;
            while (x < gx) : (x += 1) fnp.emu(params.?, x, y, z, bx, by, bz, gx, gy, gz);
        }
    }
    log("hipModuleLaunchKernel: {d} bloques", .{gx * gy * gz});
    return 0;
}
export fn hipDeviceSynchronize() i32 {
    return 0;
}

// ── rocBLAS (la misma biblioteca copiada como librocblas.so) ──────────
export fn rocblas_create_handle(h: *H) i32 {
    h.* = @ptrFromInt(0x3000);
    return 0;
}
export fn rocblas_sgemm(h: H, ta: i32, tb: i32, m: i32, n: i32, k: i32, alpha: *const f32, pa: H, lda: i32, pb: H, ldb: i32, beta: *const f32, pc: H, ldc: i32) i32 {
    if (h == null) return 1;
    return sgemmCpu(ta, tb, 111, m, n, k, alpha, @intFromPtr(pa), lda, @intFromPtr(pb), ldb, beta, @intFromPtr(pc), ldc);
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
    const main_lib = std.c.dlopen("libamdhip64.so", .{ .LAZY = true, .NOLOAD = true }) orelse return 1;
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


// ── hiprtc ─────────────────────────────────────────────────────────────
const Prog = struct { src: []const u8, code: ?[:0]u8 = null };

export fn hiprtcCreateProgram(p: *H, src: [*:0]const u8, name: [*:0]const u8, nh: i32, hs: ?*const anyopaque, hn: ?*const anyopaque) i32 {
    _ = name;
    _ = hs;
    _ = hn;
    if (nh != 0) return 1;
    const pr = A.create(Prog) catch return 1;
    pr.* = .{ .src = A.dupe(u8, std.mem.span(src)) catch return 1 };
    p.* = pr;
    return 0;
}
export fn hiprtcDestroyProgram(p: *H) i32 {
    p.* = null;
    return 0;
}

/// Los envoltorios `<núcleo>_emu`, sacados de cada firma
/// `extern "C" __global__ void <núcleo>(<tipo> <nombre>, ...)`.
fn wrappers(src: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    const key = "extern \"C\" __global__ void ";
    var rest = src;
    while (std.mem.indexOf(u8, rest, key)) |at| {
        rest = rest[at + key.len ..];
        const lp = std.mem.indexOfScalar(u8, rest, '(') orelse break;
        const name = rest[0..lp];
        const rp = std.mem.indexOfScalar(u8, rest, ')') orelse break;
        const params = rest[lp + 1 .. rp];
        try out.print(A, "extern \"C\" void {s}_emu(void** p, unsigned bx, unsigned by, unsigned bz, unsigned dx, unsigned dy, unsigned dz, unsigned gx, unsigned gy, unsigned gz) {{\n", .{name});
        var names: std.ArrayListUnmanaged([]const u8) = .empty;
        var it = std.mem.splitSequence(u8, params, ", ");
        var j: usize = 0;
        while (it.next()) |decl0| : (j += 1) {
            const decl = std.mem.trim(u8, decl0, " ");
            const sp = std.mem.lastIndexOfScalar(u8, decl, ' ') orelse return error.BadSignature;
            const pname = decl[sp + 1 ..];
            var ty = decl[0..sp];
            if (std.mem.endsWith(u8, ty, " __restrict__")) ty = ty[0 .. ty.len - " __restrict__".len];
            try out.print(A, "  {s} v{d} = *({s}*)p[{d}];\n", .{ ty, j, ty, j });
            _ = pname;
            try names.append(A, try std.fmt.allocPrint(A, "v{d}", .{j}));
        }
        try out.print(A, "  zy_run_block3({{bx, by, bz}}, {{dx, dy, dz}}, {{gx, gy, gz}}, [=] {{ {s}(", .{name});
        for (names.items, 0..) |n, k| try out.print(A, "{s}{s}", .{ if (k > 0) ", " else "", n });
        try out.appendSlice(A, "); });\n}\n\n");
    }
    return out.items;
}

export fn hiprtcCompileProgram(p: H, nopt: i32, opts: ?[*]const [*:0]const u8) i32 {
    _ = nopt;
    _ = opts;
    const pr: *Prog = @ptrCast(@alignCast(p.?));
    const prelude = std.c.getenv("ZY_MOCK_HIP_PRELUDE") orelse return 1;
    const dir = std.c.getenv("ZY_MOCK_HIP_DIR") orelse return 1;
    var buf: [512]u8 = undefined;
    const cpp = std.fmt.bufPrintZ(&buf, "{s}/k.cpp", .{std.mem.span(dir)}) catch return 1;
    const f = std.c.fopen(cpp, "w") orelse return 1;
    const w = wrappers(pr.src) catch return 1;
    _ = std.c.fwrite(pr.src.ptr, 1, pr.src.len, f);
    _ = std.c.fwrite(w.ptr, 1, w.len, f);
    _ = std.c.fclose(f);
    var so_buf: [512]u8 = undefined;
    const so = std.fmt.bufPrintZ(&so_buf, "{s}/k.so", .{std.mem.span(dir)}) catch return 1;
    var cmd: [2048]u8 = undefined;
    const c = std.fmt.bufPrintZ(&cmd, "clang++ -std=c++20 -O1 -shared -fPIC -include {s} {s} -o {s} -lpthread 2> {s}/cc.log", .{ std.mem.span(prelude), cpp, so, std.mem.span(dir) }) catch return 1;
    if (system(c) != 0) {
        log("hiprtcCompileProgram: falló (ver cc.log)", .{});
        return 6; // HIPRTC_ERROR_COMPILATION
    }
    pr.code = A.dupeZ(u8, so) catch return 1;
    log("hiprtcCompileProgram", .{});
    return 0;
}
export fn hiprtcGetCodeSize(p: H, n: *usize) i32 {
    const pr: *Prog = @ptrCast(@alignCast(p.?));
    n.* = (pr.code orelse return 1).len + 1;
    return 0;
}
export fn hiprtcGetCode(p: H, out: [*]u8) i32 {
    const pr: *Prog = @ptrCast(@alignCast(p.?));
    const code = pr.code orelse return 1;
    @memcpy(out[0 .. code.len + 1], code[0 .. code.len + 1]);
    return 0;
}
export fn hiprtcGetProgramLogSize(p: H, n: *usize) i32 {
    _ = p;
    n.* = 1;
    return 0;
}
export fn hiprtcGetProgramLog(p: H, out: [*]u8) i32 {
    _ = p;
    out[0] = 0;
    return 0;
}
