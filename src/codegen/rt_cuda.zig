// ---- CUDA: los mismos núcleos de arrays en una GPU de NVIDIA (rt_cuda.zig) ----
//
// Se pega en el programa junto a rt_gpu.zig (Vulkan). Los árboles de arrays
// que van a la GPU traen, además de su SPIR-V, el nombre de su núcleo en el
// módulo PTX del programa (`__zy_cuda_ptx`: lo genera `zy build` desde el
// LLVM IR de codegen/gpu_llvm.zig con `zig cc`). Si hay una GPU de NVIDIA con
// su driver, van por CUDA; si no, por Vulkan; si no, en la CPU.
//
// - Sin dependencia al enlazar: el driver (`libcuda.so.1`, `nvcuda.dll`) se
//   abre en ejecución. No hace falta el kit de CUDA: el driver compila el
//   PTX al cargarlo.
// - Memoria: búferes del dispositivo por argumento, reutilizados (crecen si
//   hace falta); se copian las entradas y se trae el resultado.
// - Seguro: tramos de 16 M elementos por lanzamiento (unos ms cada uno).
// - `ZY_GPU_BACKEND=vulkan` (o `cpu`) salta CUDA; `ZY_GPU=2` informa.

const __ZyCuda = struct {
    const enabled = __ZyGpu.enabled;
    const CHUNK: u32 = 16 << 20;
    const H = ?*anyopaque;
    const Dev = u64; // CUdeviceptr

    const F = struct {
        var Init: *const fn (u32) callconv(.c) i32 = undefined;
        var DeviceGetCount: *const fn (*i32) callconv(.c) i32 = undefined;
        var DeviceGet: *const fn (*i32, i32) callconv(.c) i32 = undefined;
        var DeviceGetAttribute: *const fn (*i32, i32, i32) callconv(.c) i32 = undefined;
        var DevicePrimaryCtxRetain: *const fn (*H, i32) callconv(.c) i32 = undefined;
        var CtxSetCurrent: *const fn (H) callconv(.c) i32 = undefined;
        var ModuleLoadData: *const fn (*H, ?*const anyopaque) callconv(.c) i32 = undefined;
        var ModuleGetFunction: *const fn (*H, H, [*:0]const u8) callconv(.c) i32 = undefined;
        var MemAlloc: *const fn (*Dev, usize) callconv(.c) i32 = undefined;
        var MemFree: *const fn (Dev) callconv(.c) i32 = undefined;
        var MemcpyHtoD: *const fn (Dev, ?*const anyopaque, usize) callconv(.c) i32 = undefined;
        var MemcpyDtoH: *const fn (?*anyopaque, Dev, usize) callconv(.c) i32 = undefined;
        var LaunchKernel: *const fn (H, u32, u32, u32, u32, u32, u32, u32, H, ?[*]?*anyopaque, ?[*]?*anyopaque) callconv(.c) i32 = undefined;
        var CtxSynchronize: *const fn () callconv(.c) i32 = undefined;
    };

    var state: enum { unknown, on, off } = .unknown;
    var ctx: H = null;
    var module: H = null;
    var dev: i32 = 0;
    /// f64 a velocidad útil (GPU de cálculo): lo dice el propio driver.
    var f64_fast = false;

    const Fn = struct { name: [*:0]const u8, f: H };
    var fns: [64]Fn = undefined;
    var n_fns: usize = 0;

    /// Un búfer del dispositivo por argumento (0 = destino).
    const Buf = struct { ptr: Dev = 0, size: usize = 0 };
    var bufs: [16]Buf = @splat(.{});

    fn lib() ?*anyopaque {
        if (comptime __ZyGpu.is_win) return __ZyGpu.Win.LoadLibraryA("nvcuda.dll");
        return std.c.dlopen("libcuda.so.1", .{ .LAZY = true });
    }
    fn get(h: *anyopaque, comptime T: type, name: [:0]const u8) ?T {
        const p = if (comptime __ZyGpu.is_win) __ZyGpu.Win.GetProcAddress(h, name) else std.c.dlsym(h, name);
        return @ptrCast(@alignCast(p orelse return null));
    }

    fn ready() bool {
        if (comptime !enabled) return false;
        switch (state) {
            .on => return true,
            .off => return false,
            .unknown => {},
        }
        state = .off;
        if (std.c.getenv("ZY_GPU_BACKEND")) |b| if (!std.mem.eql(u8, std.mem.span(b), "cuda")) return false;
        // `ZY_GPU` (0: nada; 1: también arrays pequeños; 2: informa), como Vulkan.
        _ = __ZyGpu.envOnce();
        if (__ZyGpu.disabled) return false;
        if (!start()) {
            __ZyGpu.note("cuda: not available", .{});
            return false;
        }
        state = .on;
        __ZyGpu.note("cuda: GPU {d}, f64 {s}", .{ dev, if (f64_fast) "fast" else "slow (CPU)" });
        return true;
    }

    fn start() bool {
        const h = lib() orelse return false;
        F.Init = get(h, @TypeOf(F.Init), "cuInit") orelse return false;
        F.DeviceGetCount = get(h, @TypeOf(F.DeviceGetCount), "cuDeviceGetCount") orelse return false;
        F.DeviceGet = get(h, @TypeOf(F.DeviceGet), "cuDeviceGet") orelse return false;
        F.DeviceGetAttribute = get(h, @TypeOf(F.DeviceGetAttribute), "cuDeviceGetAttribute") orelse return false;
        F.DevicePrimaryCtxRetain = get(h, @TypeOf(F.DevicePrimaryCtxRetain), "cuDevicePrimaryCtxRetain") orelse return false;
        F.CtxSetCurrent = get(h, @TypeOf(F.CtxSetCurrent), "cuCtxSetCurrent") orelse return false;
        F.ModuleLoadData = get(h, @TypeOf(F.ModuleLoadData), "cuModuleLoadData") orelse return false;
        F.ModuleGetFunction = get(h, @TypeOf(F.ModuleGetFunction), "cuModuleGetFunction") orelse return false;
        F.MemAlloc = get(h, @TypeOf(F.MemAlloc), "cuMemAlloc_v2") orelse return false;
        F.MemFree = get(h, @TypeOf(F.MemFree), "cuMemFree_v2") orelse return false;
        F.MemcpyHtoD = get(h, @TypeOf(F.MemcpyHtoD), "cuMemcpyHtoD_v2") orelse return false;
        F.MemcpyDtoH = get(h, @TypeOf(F.MemcpyDtoH), "cuMemcpyDtoH_v2") orelse return false;
        F.LaunchKernel = get(h, @TypeOf(F.LaunchKernel), "cuLaunchKernel") orelse return false;
        F.CtxSynchronize = get(h, @TypeOf(F.CtxSynchronize), "cuCtxSynchronize") orelse return false;
        if (F.Init(0) != 0) return false;
        var count: i32 = 0;
        if (F.DeviceGetCount(&count) != 0 or count == 0) return false;
        if (F.DeviceGet(&dev, 0) != 0) return false;
        if (F.DevicePrimaryCtxRetain(&ctx, dev) != 0) return false;
        if (F.CtxSetCurrent(ctx) != 0) return false;
        // El driver compila el PTX para esta GPU (necesita el texto con su
        // cero). Sin núcleos propios (solo `a @ b`), no hay módulo.
        if (__zy_cuda_ptx.len > 0) {
            const ptx = std.heap.c_allocator.dupeZ(u8, __zy_cuda_ptx) catch return false;
            if (F.ModuleLoadData(&module, ptx.ptr) != 0) {
                __ZyGpu.note("cuda: the driver did not accept the PTX", .{});
                return false;
            }
        }
        // CU_DEVICE_ATTRIBUTE_SINGLE_TO_DOUBLE_PRECISION_PERF_RATIO (87): 2 en
        // las GPU de cálculo, 32–64 en las de escritorio.
        var ratio: i32 = 64;
        if (F.DeviceGetAttribute(&ratio, 87, dev) == 0 and ratio > 0 and ratio <= 3) f64_fast = true;
        if (__ZyGpu.min_n == 1) f64_fast = true;
        return true;
    }

    // ── `a @ b` float32 con cuBLAS (si está: viene con el kit de CUDA y con
    // muchas bibliotecas de cálculo) ─────────────────────────────────────
    var blas_state: enum { unknown, on, off } = .unknown;
    var blas_handle: H = null;
    var Sgemm: *const fn (H, i32, i32, i32, i32, i32, *const f32, Dev, i32, Dev, i32, *const f32, Dev, i32) callconv(.c) i32 = undefined;
    fn blas() bool {
        switch (blas_state) {
            .on => return true,
            .off => return false,
            .unknown => {},
        }
        blas_state = .off;
        const names: []const [:0]const u8 = if (comptime __ZyGpu.is_win) &.{ "cublas64_12.dll", "cublas64_11.dll" } else &.{ "libcublas.so.12", "libcublas.so.11", "libcublas.so" };
        var h: ?*anyopaque = null;
        for (names) |nm| {
            h = if (comptime __ZyGpu.is_win) __ZyGpu.Win.LoadLibraryA(nm) else std.c.dlopen(nm, .{ .LAZY = true });
            if (h != null) break;
        }
        const lib_h = h orelse return false;
        const create = get(lib_h, *const fn (*H) callconv(.c) i32, "cublasCreate_v2") orelse return false;
        Sgemm = get(lib_h, @TypeOf(Sgemm), "cublasSgemm_v2") orelse return false;
        if (create(&blas_handle) != 0) return false;
        blas_state = .on;
        return true;
    }
    /// `c = a @ b` (fila mayor, m×k por k×n).
    /// El contexto es por hilo en CUDA: un hilo del programa (`threading`)
    /// que llega aquí por primera vez no tiene ninguno.
    fn bind() bool {
        return F.CtxSetCurrent(ctx) == 0;
    }

    fn matmul(a: [*]const f32, b: [*]const f32, c: [*]f32, m: usize, n: usize, k: usize) bool {
        if (!ready() or !bind() or !blas()) return false;
        const lim: usize = std.math.maxInt(i32);
        if (m > lim or n > lim or k > lim) return false;
        const da = ensure(1, m * k * 4) orelse return false;
        const db = ensure(2, k * n * 4) orelse return false;
        const dc = ensure(0, m * n * 4) orelse return false;
        if (F.MemcpyHtoD(da, a, m * k * 4) != 0 or F.MemcpyHtoD(db, b, k * n * 4) != 0) return false;
        const one: f32 = 1;
        const zero: f32 = 0;
        // cuBLAS es por columnas: Cᵀ = Bᵀ·Aᵀ es, en memoria, C por filas.
        if (Sgemm(blas_handle, 0, 0, @intCast(n), @intCast(m), @intCast(k), &one, db, @intCast(n), da, @intCast(k), &zero, dc, @intCast(n)) != 0) return false;
        if (F.CtxSynchronize() != 0) {
            state = .off;
            return false;
        }
        return F.MemcpyDtoH(c, dc, m * n * 4) == 0;
    }

    // The uniform face the hand-written kernels use (rt_gpu_launch.zig).
    fn kReady() bool {
        return ready() and module != null and bind();
    }
    fn kLaunch(f: H, g: [3]u32, b: [3]u32, params: [*]?*anyopaque) bool {
        return F.LaunchKernel(f, g[0], g[1], g[2], b[0], b[1], b[2], 0, null, params, null) == 0;
    }
    fn kSync() bool {
        if (F.CtxSynchronize() != 0) {
            state = .off;
            return false;
        }
        return true;
    }
    fn kToDev(d: Dev, src: [*]const u8, n: usize) bool {
        return F.MemcpyHtoD(d, src, n) == 0;
    }
    fn kToHost(dst: [*]u8, d: Dev, n: usize) bool {
        return F.MemcpyDtoH(dst, d, n) == 0;
    }

    fn function(name: [*:0]const u8) H {
        for (fns[0..n_fns]) |e| if (e.name == name) return e.f;
        var f: H = null;
        if (F.ModuleGetFunction(&f, module, name) != 0) return null;
        if (n_fns < fns.len) {
            fns[n_fns] = .{ .name = name, .f = f };
            n_fns += 1;
        }
        return f;
    }

    fn ensure(slot: usize, bytes: usize) ?Dev {
        const b = &bufs[slot];
        if (b.size >= bytes and b.ptr != 0) return b.ptr;
        if (b.ptr != 0) _ = F.MemFree(b.ptr);
        b.* = .{};
        var p: Dev = 0;
        if (F.MemAlloc(&p, @max(bytes, 256)) != 0) return null;
        b.* = .{ .ptr = p, .size = @max(bytes, 256) };
        return p;
    }

    /// Un núcleo del módulo sobre `n` elementos: `ins` (punteros de la CPU,
    /// `n` elementos de `esize` bytes cada uno), escalares ya en bytes y el
    /// destino (`out_len` elementos: `n`, o un parcial por grupo de 256).
    fn run(name: [*:0]const u8, esize: usize, dst: [*]u8, out_len: usize, ins: []const [*]const u8, scalars: []const u8, n: usize) bool {
        if (!ready() or module == null or !bind()) return false;
        if (n > std.math.maxInt(u32) or ins.len + 1 > bufs.len) return false;
        const f = function(name) orelse return false;
        const bytes = n * esize;
        const d_out = ensure(0, out_len * esize) orelse return false;
        var d_ins: [15]Dev = undefined;
        for (ins, 0..) |p, k| {
            d_ins[k] = ensure(k + 1, bytes) orelse return false;
            if (F.MemcpyHtoD(d_ins[k], p, bytes) != 0) return false;
        }
        // Los parámetros: punteros a cada valor, en el orden del núcleo.
        var params: [40]?*anyopaque = undefined;
        var np: usize = 0;
        var d_out_v = d_out;
        params[np] = @ptrCast(&d_out_v);
        np += 1;
        for (0..ins.len) |k| {
            params[np] = @ptrCast(&d_ins[k]);
            np += 1;
        }
        var n32: u32 = @intCast(n);
        var base: u32 = 0;
        params[np] = @ptrCast(&n32);
        params[np + 1] = @ptrCast(&base);
        np += 2;
        var off: usize = 0;
        while (off < scalars.len) : (off += esize) {
            params[np] = @ptrCast(@constCast(scalars.ptr + off));
            np += 1;
        }
        var start_i: usize = 0;
        while (start_i < n) : (start_i += CHUNK) {
            base = @intCast(start_i);
            const cnt = @min(CHUNK, n - start_i);
            const blocks: u32 = @intCast((cnt + 255) / 256);
            if (F.LaunchKernel(f, blocks, 1, 1, 256, 1, 1, 0, null, &params, null) != 0) return false;
        }
        if (F.CtxSynchronize() != 0) {
            // Un fallo en la GPU: fuera CUDA para el resto del programa.
            state = .off;
            return false;
        }
        return F.MemcpyDtoH(dst, d_out, out_len * esize) == 0;
    }
};
