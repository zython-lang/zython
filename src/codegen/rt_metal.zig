// ---- Metal: los mismos núcleos de arrays en la GPU de un Mac (rt_metal.zig) ----
//
// Se pega en el programa junto a rt_gpu.zig. En macOS, los árboles de arrays
// que van a la GPU tienen su núcleo en el texto MSL del programa
// (`__zy_msl_src`, codegen/gpu_cpp.zig); Metal lo compila al arrancar
// (`newLibraryWithSource:`), una vez.
//
// - Sin enlazar frameworks: Metal y el runtime de Objective-C se abren en
//   ejecución (`dlopen`) y los métodos se llaman con `objc_msgSend`.
// - Memoria: búferes compartidos (en Apple Silicon la CPU y la GPU ven la
//   misma memoria); se copian las entradas y se trae el resultado.
// - Metal no tiene `double` en las GPU de Apple: solo float32 e int32.
// - Tramos de 16 M elementos por despacho; `ZY_GPU_BACKEND=metal` la elige.

const __ZyMetal = struct {
    const enabled = @import("builtin").os.tag == .macos and @sizeOf(usize) == 8;
    const CHUNK: u32 = 16 << 20;
    const Id = ?*anyopaque;
    const Sel = ?*anyopaque;
    const MTLSize = extern struct { w: u64, h: u64, d: u64 };

    var state: enum { unknown, on, off } = .unknown;
    var msg: ?*const anyopaque = null;
    var sel_reg: *const fn ([*:0]const u8) callconv(.c) Sel = undefined;
    var get_class: *const fn ([*:0]const u8) callconv(.c) Id = undefined;
    var pool_push: *const fn () callconv(.c) ?*anyopaque = undefined;
    var pool_pop: *const fn (?*anyopaque) callconv(.c) void = undefined;
    var device: Id = null;
    var queue: Id = null;
    var library: Id = null;
    const Pso = struct { name: [*:0]const u8, pso: Id };
    var psos: [64]Pso = undefined;
    var n_psos: usize = 0;

    fn fnOf(comptime T: type) T {
        return @ptrCast(@alignCast(msg.?));
    }
    fn sel(name: [*:0]const u8) Sel {
        return sel_reg(name);
    }
    fn send0(obj: Id, s: [*:0]const u8) Id {
        return fnOf(*const fn (Id, Sel) callconv(.c) Id)(obj, sel(s));
    }
    fn sendV(obj: Id, s: [*:0]const u8) void {
        fnOf(*const fn (Id, Sel) callconv(.c) void)(obj, sel(s));
    }
    fn nsString(s: [*:0]const u8) Id {
        return fnOf(*const fn (Id, Sel, [*:0]const u8) callconv(.c) Id)(get_class("NSString"), sel("stringWithUTF8String:"), s);
    }

    fn ready() bool {
        if (comptime !enabled) return false;
        switch (state) {
            .on => return true,
            .off => return false,
            .unknown => {},
        }
        state = .off;
        if (std.c.getenv("ZY_GPU_BACKEND")) |b| if (!std.mem.eql(u8, std.mem.span(b), "metal")) return false;
        _ = __ZyGpu.envOnce();
        if (__ZyGpu.disabled) return false;
        if (!start()) {
            __ZyGpu.note("metal: not available", .{});
            return false;
        }
        state = .on;
        return true;
    }

    fn start() bool {
        const objc = std.c.dlopen("/usr/lib/libobjc.A.dylib", .{ .LAZY = true }) orelse return false;
        _ = std.c.dlopen("/System/Library/Frameworks/Foundation.framework/Foundation", .{ .LAZY = true }) orelse return false;
        const metal = std.c.dlopen("/System/Library/Frameworks/Metal.framework/Metal", .{ .LAZY = true }) orelse return false;
        msg = std.c.dlsym(objc, "objc_msgSend") orelse return false;
        sel_reg = @ptrCast(@alignCast(std.c.dlsym(objc, "sel_registerName") orelse return false));
        get_class = @ptrCast(@alignCast(std.c.dlsym(objc, "objc_getClass") orelse return false));
        pool_push = @ptrCast(@alignCast(std.c.dlsym(objc, "objc_autoreleasePoolPush") orelse return false));
        pool_pop = @ptrCast(@alignCast(std.c.dlsym(objc, "objc_autoreleasePoolPop") orelse return false));
        const create: *const fn () callconv(.c) Id = @ptrCast(@alignCast(std.c.dlsym(metal, "MTLCreateSystemDefaultDevice") orelse return false));
        device = create() orelse return false;
        queue = send0(device, "newCommandQueue") orelse return false;
        const pool = pool_push();
        defer pool_pop(pool);
        // Sin núcleos propios (solo `a @ b`), no hay biblioteca que compilar.
        if (__zy_msl_src.len > 0) {
            const src = std.heap.c_allocator.dupeZ(u8, __zy_msl_src) catch return false;
            var err: Id = null;
            library = fnOf(*const fn (Id, Sel, Id, Id, *Id) callconv(.c) Id)(device, sel("newLibraryWithSource:options:error:"), nsString(src.ptr), null, &err) orelse {
                __ZyGpu.note("metal: the kernels did not compile", .{});
                return false;
            };
        }
        return true;
    }

    // ── `a @ b` float32: un núcleo propio por bloques de 16×16 ───────────
    pub const matmul_src =
        \\#include <metal_stdlib>
        \\using namespace metal;
        \\kernel void zy_matmul(device const float* A [[buffer(0)]], device const float* B [[buffer(1)]], device float* C [[buffer(2)]],
        \\                      constant uint& M [[buffer(3)]], constant uint& N [[buffer(4)]], constant uint& K [[buffer(5)]],
        \\                      uint2 gid [[threadgroup_position_in_grid]], uint2 lid [[thread_position_in_threadgroup]]) {
        \\  threadgroup float As[16][16];
        \\  threadgroup float Bs[16][16];
        \\  uint row = gid.y * 16 + lid.y;
        \\  uint col = gid.x * 16 + lid.x;
        \\  float acc = 0.0f;
        \\  for (uint t = 0; t < K; t += 16) {
        \\    As[lid.y][lid.x] = (row < M && t + lid.x < K) ? A[row * K + t + lid.x] : 0.0f;
        \\    Bs[lid.y][lid.x] = (col < N && t + lid.y < K) ? B[(t + lid.y) * N + col] : 0.0f;
        \\    threadgroup_barrier(mem_flags::mem_threadgroup);
        \\    for (uint i = 0; i < 16; i++) acc += As[lid.y][i] * Bs[i][lid.x];
        \\    threadgroup_barrier(mem_flags::mem_threadgroup);
        \\  }
        \\  if (row < M && col < N) C[row * N + col] = acc;
        \\}
    ;
    var mm_pso: Id = null;
    var mm_state: enum { unknown, on, off } = .unknown;
    fn matmulPso() Id {
        switch (mm_state) {
            .on => return mm_pso,
            .off => return null,
            .unknown => {},
        }
        mm_state = .off;
        const pool = pool_push();
        defer pool_pop(pool);
        var err: Id = null;
        const lib = fnOf(*const fn (Id, Sel, Id, Id, *Id) callconv(.c) Id)(device, sel("newLibraryWithSource:options:error:"), nsString(matmul_src), null, &err) orelse return null;
        const f = fnOf(*const fn (Id, Sel, Id) callconv(.c) Id)(lib, sel("newFunctionWithName:"), nsString("zy_matmul")) orelse return null;
        mm_pso = fnOf(*const fn (Id, Sel, Id, *Id) callconv(.c) Id)(device, sel("newComputePipelineStateWithFunction:error:"), f, &err) orelse return null;
        mm_state = .on;
        return mm_pso;
    }
    /// `c = a @ b` (fila mayor, m×k por k×n).
    fn matmul(a: [*]const f32, b: [*]const f32, c: [*]f32, m: usize, n: usize, k: usize) bool {
        if (!ready()) return false;
        if (m > std.math.maxInt(u32) or n > std.math.maxInt(u32) or k > std.math.maxInt(u32)) return false;
        const pso = matmulPso() orelse return false;
        const pool = pool_push();
        defer pool_pop(pool);
        const new_bytes = fnOf(*const fn (Id, Sel, ?*const anyopaque, u64, u64) callconv(.c) Id);
        const new_len = fnOf(*const fn (Id, Sel, u64, u64) callconv(.c) Id);
        const ba = new_bytes(device, sel("newBufferWithBytes:length:options:"), a, m * k * 4, 0) orelse return false;
        defer sendV(ba, "release");
        const bb = new_bytes(device, sel("newBufferWithBytes:length:options:"), b, k * n * 4, 0) orelse return false;
        defer sendV(bb, "release");
        const bc = new_len(device, sel("newBufferWithLength:options:"), m * n * 4, 0) orelse return false;
        defer sendV(bc, "release");
        const cmd = send0(queue, "commandBuffer") orelse return false;
        const enc = send0(cmd, "computeCommandEncoder") orelse return false;
        fnOf(*const fn (Id, Sel, Id) callconv(.c) void)(enc, sel("setComputePipelineState:"), pso);
        const set_buf = fnOf(*const fn (Id, Sel, Id, u64, u64) callconv(.c) void);
        const set_bytes = fnOf(*const fn (Id, Sel, ?*const anyopaque, u64, u64) callconv(.c) void);
        set_buf(enc, sel("setBuffer:offset:atIndex:"), ba, 0, 0);
        set_buf(enc, sel("setBuffer:offset:atIndex:"), bb, 0, 1);
        set_buf(enc, sel("setBuffer:offset:atIndex:"), bc, 0, 2);
        const dims = [3]u32{ @intCast(m), @intCast(n), @intCast(k) };
        for (&dims, 0..) |*d, i| set_bytes(enc, sel("setBytes:length:atIndex:"), d, 4, 3 + i);
        fnOf(*const fn (Id, Sel, MTLSize, MTLSize) callconv(.c) void)(enc, sel("dispatchThreadgroups:threadsPerThreadgroup:"), .{ .w = (n + 15) / 16, .h = (m + 15) / 16, .d = 1 }, .{ .w = 16, .h = 16, .d = 1 });
        sendV(enc, "endEncoding");
        sendV(cmd, "commit");
        sendV(cmd, "waitUntilCompleted");
        if (fnOf(*const fn (Id, Sel) callconv(.c) i64)(cmd, sel("status")) != 4) return false;
        const p: [*]const f32 = @ptrCast(@alignCast(fnOf(*const fn (Id, Sel) callconv(.c) ?*anyopaque)(bc, sel("contents")) orelse return false));
        @memcpy(c[0 .. m * n], p[0 .. m * n]);
        return true;
    }

    fn pipeline(name: [*:0]const u8) Id {
        for (psos[0..n_psos]) |p| if (p.name == name) return p.pso;
        const f = fnOf(*const fn (Id, Sel, Id) callconv(.c) Id)(library, sel("newFunctionWithName:"), nsString(name)) orelse return null;
        var err: Id = null;
        const pso = fnOf(*const fn (Id, Sel, Id, *Id) callconv(.c) Id)(device, sel("newComputePipelineStateWithFunction:error:"), f, &err) orelse return null;
        // Los núcleos (y sus reducciones) usan grupos de 256 hilos: uno que
        // pide demasiados registros puede no admitirlos, y entonces va por la
        // CPU.
        if (fnOf(*const fn (Id, Sel) callconv(.c) u64)(pso, sel("maxTotalThreadsPerThreadgroup")) < 256) return null;
        if (n_psos < psos.len) {
            psos[n_psos] = .{ .name = name, .pso = pso };
            n_psos += 1;
        }
        return pso;
    }

    /// Como `__ZyCuda.run`: el núcleo `name` sobre `n` elementos. `n`,
    /// `base` y los escalares van como constantes (`setBytes`).
    fn run(name: [*:0]const u8, esize: usize, dst: [*]u8, out_len: usize, ins: []const [*]const u8, scalars: []const u8, n: usize) bool {
        if (!ready() or library == null) return false;
        if (n > std.math.maxInt(u32) or ins.len > 28) return false;
        const pso = pipeline(name) orelse return false;
        const pool = pool_push();
        defer pool_pop(pool);
        const bytes: u64 = n * esize;
        const new_bytes = fnOf(*const fn (Id, Sel, ?*const anyopaque, u64, u64) callconv(.c) Id);
        const new_len = fnOf(*const fn (Id, Sel, u64, u64) callconv(.c) Id);
        const out = new_len(device, sel("newBufferWithLength:options:"), @max(out_len * esize, 16), 0) orelse return false;
        defer sendV(out, "release");
        var bufs: [28]Id = undefined;
        var n_bufs: usize = 0;
        defer for (bufs[0..n_bufs]) |b| sendV(b, "release");
        for (ins) |p| {
            bufs[n_bufs] = new_bytes(device, sel("newBufferWithBytes:length:options:"), p, bytes, 0) orelse return false;
            n_bufs += 1;
        }
        const set_buf = fnOf(*const fn (Id, Sel, Id, u64, u64) callconv(.c) void);
        const set_bytes = fnOf(*const fn (Id, Sel, ?*const anyopaque, u64, u64) callconv(.c) void);
        const dispatch = fnOf(*const fn (Id, Sel, MTLSize, MTLSize) callconv(.c) void);
        var start_i: usize = 0;
        const cmd = send0(queue, "commandBuffer") orelse return false;
        const enc = send0(cmd, "computeCommandEncoder") orelse return false;
        fnOf(*const fn (Id, Sel, Id) callconv(.c) void)(enc, sel("setComputePipelineState:"), pso);
        set_buf(enc, sel("setBuffer:offset:atIndex:"), out, 0, 0);
        for (bufs[0..ins.len], 0..) |b, k| set_buf(enc, sel("setBuffer:offset:atIndex:"), b, 0, k + 1);
        const n32: u32 = @intCast(n);
        const i_n: u64 = 1 + ins.len;
        set_bytes(enc, sel("setBytes:length:atIndex:"), &n32, 4, i_n);
        var off: usize = 0;
        var slot: u64 = i_n + 2;
        while (off < scalars.len) : (off += esize) {
            set_bytes(enc, sel("setBytes:length:atIndex:"), scalars.ptr + off, esize, slot);
            slot += 1;
        }
        while (start_i < n) : (start_i += CHUNK) {
            const base: u32 = @intCast(start_i);
            set_bytes(enc, sel("setBytes:length:atIndex:"), &base, 4, i_n + 1);
            const cnt = @min(CHUNK, n - start_i);
            dispatch(enc, sel("dispatchThreadgroups:threadsPerThreadgroup:"), .{ .w = (cnt + 255) / 256, .h = 1, .d = 1 }, .{ .w = 256, .h = 1, .d = 1 });
        }
        sendV(enc, "endEncoding");
        sendV(cmd, "commit");
        sendV(cmd, "waitUntilCompleted");
        const status = fnOf(*const fn (Id, Sel) callconv(.c) i64)(cmd, sel("status"));
        if (status != 4) { // MTLCommandBufferStatusCompleted
            state = .off;
            return false;
        }
        const p: [*]const u8 = @ptrCast(fnOf(*const fn (Id, Sel) callconv(.c) ?*anyopaque)(out, sel("contents")) orelse return false);
        @memcpy(dst[0 .. out_len * esize], p[0 .. out_len * esize]);
        return true;
    }

    /// A hand-written kernel (rt_gpu_launch.zig): arrays in buffers 0..k-1
    /// (the written ones copied back), every other value in one struct of
    /// 8-byte slots in buffer k (gpu_kernel_text.zig).
    const KArr = struct { ptr: [*]u8, bytes: usize, written: bool };
    fn kRun(name: [*:0]const u8, grid: [3]u32, block: [3]u32, arrays: []const KArr, args: []const u64) bool {
        if (!ready() or library == null) return false;
        if (arrays.len > 30) return false;
        const f = fnOf(*const fn (Id, Sel, Id) callconv(.c) Id)(library, sel("newFunctionWithName:"), nsString(name)) orelse return false;
        var err: Id = null;
        const pso = fnOf(*const fn (Id, Sel, Id, *Id) callconv(.c) Id)(device, sel("newComputePipelineStateWithFunction:error:"), f, &err) orelse return false;
        defer sendV(pso, "release");
        const bt: u64 = @as(u64, block[0]) * block[1] * block[2];
        if (fnOf(*const fn (Id, Sel) callconv(.c) u64)(pso, sel("maxTotalThreadsPerThreadgroup")) < bt) return false;
        const pool = pool_push();
        defer pool_pop(pool);
        const new_bytes = fnOf(*const fn (Id, Sel, ?*const anyopaque, u64, u64) callconv(.c) Id);
        var bufs: [30]Id = undefined;
        var n_bufs: usize = 0;
        defer for (bufs[0..n_bufs]) |b| sendV(b, "release");
        for (arrays) |ar| {
            bufs[n_bufs] = new_bytes(device, sel("newBufferWithBytes:length:options:"), ar.ptr, @max(ar.bytes, 16), 0) orelse return false;
            n_bufs += 1;
        }
        const set_buf = fnOf(*const fn (Id, Sel, Id, u64, u64) callconv(.c) void);
        const set_bytes = fnOf(*const fn (Id, Sel, ?*const anyopaque, u64, u64) callconv(.c) void);
        const dispatch = fnOf(*const fn (Id, Sel, MTLSize, MTLSize) callconv(.c) void);
        const cmd = send0(queue, "commandBuffer") orelse return false;
        const enc = send0(cmd, "computeCommandEncoder") orelse return false;
        fnOf(*const fn (Id, Sel, Id) callconv(.c) void)(enc, sel("setComputePipelineState:"), pso);
        for (bufs[0..n_bufs], 0..) |b, k| set_buf(enc, sel("setBuffer:offset:atIndex:"), b, 0, k);
        set_bytes(enc, sel("setBytes:length:atIndex:"), args.ptr, args.len * 8, arrays.len);
        dispatch(enc, sel("dispatchThreadgroups:threadsPerThreadgroup:"), .{ .w = grid[0], .h = grid[1], .d = grid[2] }, .{ .w = block[0], .h = block[1], .d = block[2] });
        sendV(enc, "endEncoding");
        sendV(cmd, "commit");
        sendV(cmd, "waitUntilCompleted");
        if (fnOf(*const fn (Id, Sel) callconv(.c) i64)(cmd, sel("status")) != 4) {
            state = .off;
            return false;
        }
        for (arrays, 0..) |ar, k| if (ar.written and ar.bytes > 0) {
            const q: [*]const u8 = @ptrCast(fnOf(*const fn (Id, Sel) callconv(.c) ?*anyopaque)(bufs[k], sel("contents")) orelse return false);
            @memcpy(ar.ptr[0..ar.bytes], q[0..ar.bytes]);
        };
        return true;
    }
};
