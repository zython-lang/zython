// ---- ROCm/HIP: los mismos núcleos de arrays en una GPU de AMD (rt_hip.zig) ----
//
// Se pega en el programa junto a rt_gpu.zig (Vulkan) y rt_cuda.zig. Los
// árboles de arrays que van a la GPU traen el nombre de su núcleo; el texto
// de todos (C++ de HIP, codegen/gpu_cpp.zig) va en `__zy_hip_src`. La primera
// vez, `hiprtc` (la compilación en ejecución que trae ROCm) lo compila para
// la GPU que haya, y el código se guarda en `~/.cache/zython/hip-<clave>.co`
// (la clave: el texto y el nombre de la GPU): las siguientes ejecuciones lo
// cargan directamente.
//
// - Sin dependencia al enlazar: `libamdhip64` y `libhiprtc` se abren en
//   ejecución (Linux y Windows). Sin ROCm, Vulkan o la CPU.
// - Memoria: búferes del dispositivo por argumento, reutilizados; se copian
//   las entradas y se trae el resultado. Tramos de 16 M elementos.
// - f64: se mide una vez (el mismo núcleo de 64 multiplicaciones y sumas en
//   f32 y en f64); solo si f64 tarda como mucho 2,5 veces más.
// - `ZY_GPU_BACKEND=hip` la elige (y salta CUDA y Vulkan); `ZY_GPU=2` informa.

const __ZyHip = struct {
    const enabled = __ZyGpu.enabled;
    const CHUNK: u32 = 16 << 20;
    const H = ?*anyopaque;
    const Dev = ?*anyopaque; // hipDeviceptr_t

    const F = struct {
        var Init: *const fn (u32) callconv(.c) i32 = undefined;
        var GetDeviceCount: *const fn (*i32) callconv(.c) i32 = undefined;
        var SetDevice: *const fn (i32) callconv(.c) i32 = undefined;
        var DeviceGetName: *const fn ([*]u8, i32, i32) callconv(.c) i32 = undefined;
        var ModuleLoadData: *const fn (*H, ?*const anyopaque) callconv(.c) i32 = undefined;
        var ModuleGetFunction: *const fn (*H, H, [*:0]const u8) callconv(.c) i32 = undefined;
        var Malloc: *const fn (*Dev, usize) callconv(.c) i32 = undefined;
        var Free: *const fn (Dev) callconv(.c) i32 = undefined;
        var MemcpyHtoD: *const fn (Dev, ?*const anyopaque, usize) callconv(.c) i32 = undefined;
        var MemcpyDtoH: *const fn (?*anyopaque, Dev, usize) callconv(.c) i32 = undefined;
        var ModuleLaunchKernel: *const fn (H, u32, u32, u32, u32, u32, u32, u32, H, ?[*]?*anyopaque, ?[*]?*anyopaque) callconv(.c) i32 = undefined;
        var DeviceSynchronize: *const fn () callconv(.c) i32 = undefined;
        var RuntimeGetVersion: ?*const fn (*i32) callconv(.c) i32 = null;
        // hiprtc
        var CreateProgram: *const fn (*H, [*:0]const u8, [*:0]const u8, i32, ?*const anyopaque, ?*const anyopaque) callconv(.c) i32 = undefined;
        var CompileProgram: *const fn (H, i32, ?[*]const [*:0]const u8) callconv(.c) i32 = undefined;
        var GetCodeSize: *const fn (H, *usize) callconv(.c) i32 = undefined;
        var GetCode: *const fn (H, [*]u8) callconv(.c) i32 = undefined;
        var GetProgramLogSize: *const fn (H, *usize) callconv(.c) i32 = undefined;
        var GetProgramLog: *const fn (H, [*]u8) callconv(.c) i32 = undefined;
        var DestroyProgram: *const fn (*H) callconv(.c) i32 = undefined;
    };

    var state: enum { unknown, on, off } = .unknown;
    var module: H = null;
    var f64_fast = false;
    const Fn = struct { name: [*:0]const u8, f: H };
    var fns: [64]Fn = undefined;
    var n_fns: usize = 0;
    const Buf = struct { ptr: Dev = null, size: usize = 0 };
    var bufs: [16]Buf = @splat(.{});

    fn open(names: []const [:0]const u8) ?*anyopaque {
        for (names) |n| {
            const h = if (comptime __ZyGpu.is_win) __ZyGpu.Win.LoadLibraryA(n) else std.c.dlopen(n, .{ .LAZY = true });
            if (h != null) return h;
        }
        return null;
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
        if (std.c.getenv("ZY_GPU_BACKEND")) |b| if (!std.mem.eql(u8, std.mem.span(b), "hip")) return false;
        _ = __ZyGpu.envOnce();
        if (__ZyGpu.disabled) return false;
        if (!start()) {
            __ZyGpu.note("hip: not available", .{});
            return false;
        }
        state = .on;
        if (module != null) f64_fast = f64Decide();
        return true;
    }

    fn start() bool {
        const win = comptime __ZyGpu.is_win;
        const hip = open(if (win) &.{"amdhip64.dll", "amdhip64_6.dll"} else &.{ "libamdhip64.so", "libamdhip64.so.6", "libamdhip64.so.5" }) orelse return false;
        F.Init = get(hip, @TypeOf(F.Init), "hipInit") orelse return false;
        F.GetDeviceCount = get(hip, @TypeOf(F.GetDeviceCount), "hipGetDeviceCount") orelse return false;
        F.SetDevice = get(hip, @TypeOf(F.SetDevice), "hipSetDevice") orelse return false;
        F.DeviceGetName = get(hip, @TypeOf(F.DeviceGetName), "hipDeviceGetName") orelse return false;
        F.ModuleLoadData = get(hip, @TypeOf(F.ModuleLoadData), "hipModuleLoadData") orelse return false;
        F.ModuleGetFunction = get(hip, @TypeOf(F.ModuleGetFunction), "hipModuleGetFunction") orelse return false;
        F.Malloc = get(hip, @TypeOf(F.Malloc), "hipMalloc") orelse return false;
        F.Free = get(hip, @TypeOf(F.Free), "hipFree") orelse return false;
        F.MemcpyHtoD = get(hip, @TypeOf(F.MemcpyHtoD), "hipMemcpyHtoD") orelse return false;
        F.MemcpyDtoH = get(hip, @TypeOf(F.MemcpyDtoH), "hipMemcpyDtoH") orelse return false;
        F.ModuleLaunchKernel = get(hip, @TypeOf(F.ModuleLaunchKernel), "hipModuleLaunchKernel") orelse return false;
        F.DeviceSynchronize = get(hip, @TypeOf(F.DeviceSynchronize), "hipDeviceSynchronize") orelse return false;
        F.RuntimeGetVersion = get(hip, *const fn (*i32) callconv(.c) i32, "hipRuntimeGetVersion");
        if (F.Init(0) != 0) return false;
        var count: i32 = 0;
        if (F.GetDeviceCount(&count) != 0 or count == 0) return false;
        if (F.SetDevice(0) != 0) return false;
        var dname: [256]u8 = @splat(0);
        _ = F.DeviceGetName(&dname, dname.len, 0);
        // Sin núcleos propios (solo `a @ b`), ni hiprtc ni módulo.
        if (__zy_hip_src.len > 0) {
            const rtc = open(if (win) &.{ "hiprtc0605.dll", "hiprtc0604.dll", "hiprtc0603.dll", "hiprtc0602.dll", "hiprtc0601.dll", "hiprtc0600.dll", "hiprtc0507.dll", "hiprtc.dll" } else &.{ "libhiprtc.so", "libhiprtc.so.6", "libhiprtc.so.5" }) orelse return false;
            F.CreateProgram = get(rtc, @TypeOf(F.CreateProgram), "hiprtcCreateProgram") orelse return false;
            F.CompileProgram = get(rtc, @TypeOf(F.CompileProgram), "hiprtcCompileProgram") orelse return false;
            F.GetCodeSize = get(rtc, @TypeOf(F.GetCodeSize), "hiprtcGetCodeSize") orelse return false;
            F.GetCode = get(rtc, @TypeOf(F.GetCode), "hiprtcGetCode") orelse return false;
            F.GetProgramLogSize = get(rtc, @TypeOf(F.GetProgramLogSize), "hiprtcGetProgramLogSize") orelse return false;
            F.GetProgramLog = get(rtc, @TypeOf(F.GetProgramLog), "hiprtcGetProgramLog") orelse return false;
            F.DestroyProgram = get(rtc, @TypeOf(F.DestroyProgram), "hiprtcDestroyProgram") orelse return false;
            var code = codeObject(std.mem.sliceTo(&dname, 0), false) orelse return false;
            if (F.ModuleLoadData(&module, code.ptr) != 0) {
                // Un código guardado por otra versión de ROCm: se compila de
                // nuevo (y se reemplaza en la caché).
                code = codeObject(std.mem.sliceTo(&dname, 0), true) orelse return false;
                if (F.ModuleLoadData(&module, code.ptr) != 0) {
                    __ZyGpu.note("hip: the runtime did not accept the code", .{});
                    return false;
                }
            }
        }
        __ZyGpu.note("hip: {s}", .{std.mem.sliceTo(&dname, 0)});
        return true;
    }

    /// El código de los núcleos para esta GPU: de la caché, o compilado ahora
    /// con hiprtc (y guardado).
    fn codeObject(dname: []const u8, fresh: bool) ?[]const u8 {
        var h = std.hash.Wyhash.init(0x5a79);
        h.update(__zy_hip_src);
        h.update(dname);
        // La versión de ROCm: el formato del código cambia entre versiones.
        var ver: i32 = 0;
        if (F.RuntimeGetVersion) |rv| _ = rv(&ver);
        h.update(std.mem.asBytes(&ver));
        const key = h.final();
        var pbuf: [512]u8 = undefined;
        const path = cachePath(&pbuf, key);
        if (!fresh) if (path) |p| if (readAll(p)) |c| return c;
        const src = std.heap.c_allocator.dupeZ(u8, __zy_hip_src) catch return null;
        var prog: H = null;
        if (F.CreateProgram(&prog, src.ptr, "zython.hip", 0, null, null) != 0) return null;
        defer _ = F.DestroyProgram(&prog);
        const opts = [_][*:0]const u8{ "-O3", "-std=c++17" };
        if (F.CompileProgram(prog, opts.len, &opts) != 0) {
            var ls: usize = 0;
            if (__ZyGpu.verbose and F.GetProgramLogSize(prog, &ls) == 0 and ls > 0) {
                const log = std.heap.c_allocator.alloc(u8, ls) catch return null;
                if (F.GetProgramLog(prog, log.ptr) == 0) __zy_write_stderr(log);
            }
            __ZyGpu.note("hip: hiprtc could not compile the kernels", .{});
            return null;
        }
        var size: usize = 0;
        if (F.GetCodeSize(prog, &size) != 0 or size == 0) return null;
        const code = std.heap.c_allocator.alloc(u8, size) catch return null;
        if (F.GetCode(prog, code.ptr) != 0) return null;
        if (path) |p| writeAll(p, code);
        return code;
    }
    fn cachePath(buf: *[512]u8, key: u64) ?[:0]const u8 {
        const win = comptime __ZyGpu.is_win;
        if (std.c.getenv(if (win) "LOCALAPPDATA" else "XDG_CACHE_HOME")) |d|
            return std.fmt.bufPrintZ(buf, "{s}/zython/hip-{x}.co", .{ std.mem.span(d), key }) catch null;
        if (win) return null;
        const home = std.c.getenv("HOME") orelse return null;
        return std.fmt.bufPrintZ(buf, "{s}/.cache/zython/hip-{x}.co", .{ std.mem.span(home), key }) catch null;
    }
    fn readAll(path: [:0]const u8) ?[]const u8 {
        const f = std.c.fopen(path.ptr, "rb") orelse return null;
        defer _ = std.c.fclose(f);
        var list: std.ArrayListUnmanaged(u8) = .empty;
        var chunk: [65536]u8 = undefined;
        while (true) {
            const n = std.c.fread(&chunk, 1, chunk.len, f);
            if (n == 0) break;
            list.appendSlice(std.heap.c_allocator, chunk[0..n]) catch return null;
        }
        if (list.items.len == 0) return null;
        return list.items;
    }
    fn writeAll(path: [:0]const u8, data: []const u8) void {
        // El directorio (`.cache/zython`), como la caché de f64 de Vulkan.
        __ZyGpu.writeCache(path, 0);
        const f = std.c.fopen(path.ptr, "wb") orelse return;
        defer _ = std.c.fclose(f);
        _ = std.c.fwrite(data.ptr, 1, data.len, f);
    }

    /// ¿f64 a velocidad útil? Se mide con los núcleos de prueba del propio
    /// texto (`zybench32`/`zybench64`).
    fn f64Decide() bool {
        if (__ZyGpu.min_n == 1) return true;
        const n: usize = 1 << 20;
        const t32 = bench(f32, "zybench32", n) orelse return false;
        const t64 = bench(f64, "zybench64", n) orelse return false;
        __ZyGpu.note("hip f64: {d} µs, f32: {d} µs", .{ t64 / 1000, t32 / 1000 });
        return t64 * 2 <= t32 * 5;
    }
    fn bench(comptime T: type, name: [*:0]const u8, n: usize) ?u64 {
        const buf = std.heap.c_allocator.alloc(T, n) catch return null;
        defer std.heap.c_allocator.free(buf);
        @memset(buf, 1);
        const ins = [_][*]const u8{@ptrCast(buf.ptr)};
        var best: u64 = std.math.maxInt(u64);
        for (0..3) |_| {
            const t0 = __zy_now_ns(true);
            if (!run(name, @sizeOf(T), @ptrCast(buf.ptr), n, &ins, &.{}, n)) return null;
            best = @min(best, @as(u64, @intCast(__zy_now_ns(true) - t0)));
        }
        return best;
    }

    // ── `a @ b` float32 con rocBLAS (viene con ROCm) ─────────────────────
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
        const h = open(if (comptime __ZyGpu.is_win) &.{"rocblas.dll"} else &.{ "librocblas.so", "librocblas.so.4", "librocblas.so.3" }) orelse return false;
        const create = get(h, *const fn (*H) callconv(.c) i32, "rocblas_create_handle") orelse return false;
        Sgemm = get(h, @TypeOf(Sgemm), "rocblas_sgemm") orelse return false;
        if (create(&blas_handle) != 0) return false;
        blas_state = .on;
        return true;
    }
    /// `c = a @ b` (fila mayor, m×k por k×n).
    fn matmul(a: [*]const f32, b: [*]const f32, c: [*]f32, m: usize, n: usize, k: usize) bool {
        if (!ready() or !blas()) return false;
        const lim: usize = std.math.maxInt(i32);
        if (m > lim or n > lim or k > lim) return false;
        const da = ensure(1, m * k * 4) orelse return false;
        const db = ensure(2, k * n * 4) orelse return false;
        const dc = ensure(0, m * n * 4) orelse return false;
        if (F.MemcpyHtoD(da, a, m * k * 4) != 0 or F.MemcpyHtoD(db, b, k * n * 4) != 0) return false;
        const one: f32 = 1;
        const zero: f32 = 0;
        // rocBLAS es por columnas (`rocblas_operation_none` = 111): Cᵀ = Bᵀ·Aᵀ.
        if (Sgemm(blas_handle, 111, 111, @intCast(n), @intCast(m), @intCast(k), &one, db, @intCast(n), da, @intCast(k), &zero, dc, @intCast(n)) != 0) return false;
        if (F.DeviceSynchronize() != 0) {
            state = .off;
            return false;
        }
        return F.MemcpyDtoH(c, dc, m * n * 4) == 0;
    }

    // The uniform face the hand-written kernels use (rt_gpu_launch.zig).
    fn kReady() bool {
        return ready() and module != null;
    }
    fn kLaunch(f: H, g: [3]u32, b: [3]u32, params: [*]?*anyopaque) bool {
        return F.ModuleLaunchKernel(f, g[0], g[1], g[2], b[0], b[1], b[2], 0, null, params, null) == 0;
    }
    fn kSync() bool {
        if (F.DeviceSynchronize() != 0) {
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
    fn ensure(slot: usize, bytes: usize) Dev {
        const b = &bufs[slot];
        if (b.size >= bytes and b.ptr != null) return b.ptr;
        if (b.ptr != null) _ = F.Free(b.ptr);
        b.* = .{};
        var p: Dev = null;
        if (F.Malloc(&p, @max(bytes, 256)) != 0) return null;
        b.* = .{ .ptr = p, .size = @max(bytes, 256) };
        return p;
    }

    /// Como `__ZyCuda.run`: el núcleo `name` sobre `n` elementos.
    fn run(name: [*:0]const u8, esize: usize, dst: [*]u8, out_len: usize, ins: []const [*]const u8, scalars: []const u8, n: usize) bool {
        if (!ready() or module == null) return false;
        if (n > std.math.maxInt(u32) or ins.len + 1 > bufs.len) return false;
        const f = function(name) orelse return false;
        const bytes = n * esize;
        const d_out = ensure(0, out_len * esize) orelse return false;
        var d_ins: [15]Dev = undefined;
        for (ins, 0..) |p, k| {
            d_ins[k] = ensure(k + 1, bytes) orelse return false;
            if (F.MemcpyHtoD(d_ins[k], p, bytes) != 0) return false;
        }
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
            if (F.ModuleLaunchKernel(f, blocks, 1, 1, 256, 1, 1, 0, null, &params, null) != 0) return false;
        }
        if (F.DeviceSynchronize() != 0) {
            state = .off;
            return false;
        }
        return F.MemcpyDtoH(dst, d_out, out_len * esize) == 0;
    }
};
