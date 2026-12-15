// ---- GPU kernels written by hand: the launch (rt_gpu_launch.zig) ----
//
// Pasted in the program when it launches a `@gpu.kernel`. Each kernel
// variant is a struct `__zyk_zyckN` (codegen/gpu_kernel.zig): `P` its
// parameters, `run` one GPU thread. On the CPU:
//
// - without `gpu.syncthreads()`, the blocks are spread over the cores and
//   each runs its threads one after another (that is all a GPU promises
//   about threads that do not wait for each other);
// - with it, the threads of a block are real threads that wait for each
//   other at every `syncthreads()`, one block after another.
//
// A kernel only computes (codegen checks it), so its threads run without
// the GIL.

const __ZyGpuCtx = struct {
    tid: [3]i64 = .{ 0, 0, 0 },
    bid: [3]i64 = .{ 0, 0, 0 },
    bdim: [3]i64 = .{ 1, 1, 1 },
    gdim: [3]i64 = .{ 1, 1, 1 },
    shared: [16][*]u8 = undefined,
    bar: ?*__ZyGpuBarrier = null,

    fn sync(c: *const __ZyGpuCtx) void {
        if (c.bar) |b| b.wait();
    }
};

/// All the threads of a block wait here until the last one arrives.
const __ZyGpuBarrier = struct {
    n: u32,
    count: std.atomic.Value(u32) = .init(0),
    gen: std.atomic.Value(u32) = .init(0),

    fn wait(b: *__ZyGpuBarrier) void {
        const g = b.gen.load(.acquire);
        if (b.count.fetchAdd(1, .acq_rel) + 1 == b.n) {
            b.count.store(0, .monotonic);
            _ = b.gen.fetchAdd(1, .release);
            return;
        }
        var spins: u32 = 0;
        while (b.gen.load(.acquire) == g) {
            if (spins < 200) {
                spins += 1;
                std.atomic.spinLoopHint();
            } else std.Thread.yield() catch {};
        }
    }
};

/// `grid=`/`block=`: a number or a tuple of up to three.
fn __zy_gpu_dim3(x: anytype) [3]u32 {
    const T = @TypeOf(x);
    var d: [3]u32 = .{ 1, 1, 1 };
    if (comptime @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) {
        const fs = @typeInfo(T).@"struct".fields;
        if (fs.len == 0 or fs.len > 3) __zy_gpu_fail("grid and block are a number or a tuple of 1 to 3 numbers");
        inline for (fs, 0..) |f, i| d[i] = __zy_gpu_dim1(@field(x, f.name));
        return d;
    }
    d[0] = __zy_gpu_dim1(x);
    return d;
}
fn __zy_gpu_dim1(x: anytype) u32 {
    const v = __zy_i64(x);
    if (v < 1 or v > std.math.maxInt(u31)) __zy_gpu_fail("grid and block sizes are at least 1");
    return @intCast(v);
}

fn __zy_gpu_fail(msg: []const u8) noreturn {
    __zy_write_stderr("ValueError: ");
    __zy_write_stderr(msg);
    __zy_write_stderr("\n");
    { __zy_stdout_flush(); std.process.exit(1); }
}

// Python's integer operations, as a kernel computes them (64 bits).
inline fn __zyk_floordiv(a: i64, b: i64) i64 {
    if (b == 0) return 0;
    if (a == std.math.minInt(i64) and b == -1) return a;
    return @divFloor(a, b);
}
inline fn __zyk_mod(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    const T = @TypeOf(a);
    if (comptime @typeInfo(T) == .float) {
        const r = @rem(a, b);
        return if (r != 0 and ((r < 0) != (b < 0))) r + b else r;
    }
    if (b == 0) return 0;
    if (b == -1) return 0;
    const r = @rem(a, b);
    return if (r != 0 and ((r < 0) != (b < 0))) r + b else r;
}
inline fn __zyk_shl(a: i64, b: i64) i64 {
    if (b < 0 or b > 63) return 0;
    return a << @intCast(b);
}
inline fn __zyk_shr(a: i64, b: i64) i64 {
    if (b < 0) return 0;
    return a >> @intCast(@min(b, 63));
}
inline fn __zyk_iabs(a: i64) i64 {
    return if (a < 0) 0 -% a else a;
}
inline fn __zyk_f2i(comptime T: type, x: anytype) T {
    if (std.math.isNan(x)) return 0;
    const lo: @TypeOf(x) = @floatFromInt(std.math.minInt(T));
    const hi: @TypeOf(x) = @floatFromInt(std.math.maxInt(T));
    if (x <= lo) return std.math.minInt(T);
    if (x >= hi) return std.math.maxInt(T);
    return @intFromFloat(x);
}
inline fn __zyk_pow(x: anytype, y: @TypeOf(x)) @TypeOf(x) {
    return std.math.pow(@TypeOf(x), x, y);
}
/// An index into `n` elements: a negative one counts from the end.
inline fn __zyk_ix(i: i64, n: i64) isize {
    return @intCast(if (i < 0) i + n else i);
}

/// Runs kernel `K` over `grid` blocks of `block` threads each.
fn __zy_gpu_launch(comptime K: type, grid: [3]u32, block: [3]u32, p: K.P) void {
    const bt: u64 = @as(u64, block[0]) * block[1] * block[2];
    const nb: u64 = @as(u64, grid[0]) * grid[1] * grid[2];
    if (bt > 1024) __zy_gpu_fail("a block has at most 1024 threads");
    // A GPU first, when there is one for this kernel.
    if (__zy_gpu_kernel_on_gpu(K, grid, block, &p)) return;
    const base = __ZyGpuCtx{
        .bdim = .{ block[0], block[1], block[2] },
        .gdim = .{ grid[0], grid[1], grid[2] },
    };
    const was = __zy_nogil;
    __zy_nogil = true;
    defer __zy_nogil = was;
    if (comptime !K.uses_sync) {
        __zy_gpu_cpu_blocks(K, base, nb, &p);
        return;
    }
    __zy_gpu_cpu_synced(K, base, nb, @intCast(bt), &p);
}

fn __zy_gpu_block_coords(c: *__ZyGpuCtx, b: u64) void {
    const gx: u64 = @intCast(c.gdim[0]);
    const gy: u64 = @intCast(c.gdim[1]);
    c.bid = .{ @intCast(b % gx), @intCast((b / gx) % gy), @intCast(b / (gx * gy)) };
}

/// Blocks over the cores; each block's threads in order.
fn __zy_gpu_cpu_blocks(comptime K: type, base: __ZyGpuCtx, nb: u64, p: *const K.P) void {
    const Sh = struct {
        base: __ZyGpuCtx,
        nb: u64,
        p: *const K.P,
        next: std.atomic.Value(u64) = .init(0),
        fn work(sh: *@This()) void {
            const was = __zy_nogil;
            __zy_nogil = true;
            defer __zy_nogil = was;
            var c = sh.base;
            var mem: [K.shared_bytes.len][]align(16) u8 = undefined;
            inline for (K.shared_bytes, 0..) |n, i| {
                mem[i] = std.heap.page_allocator.alignedAlloc(u8, .@"16", n) catch __zy_gpu_fail("no memory for the kernel's block memory");
                c.shared[i] = mem[i].ptr;
            }
            defer inline for (0..K.shared_bytes.len) |i| std.heap.page_allocator.free(mem[i]);
            while (true) {
                const b = sh.next.fetchAdd(1, .monotonic);
                if (b >= sh.nb) break;
                __zy_gpu_block_coords(&c, b);
                var z: i64 = 0;
                while (z < c.bdim[2]) : (z += 1) {
                    var y: i64 = 0;
                    while (y < c.bdim[1]) : (y += 1) {
                        var x: i64 = 0;
                        while (x < c.bdim[0]) : (x += 1) {
                            c.tid = .{ x, y, z };
                            K.run(&c, sh.p);
                        }
                    }
                }
            }
        }
    };
    var sh = Sh{ .base = base, .nb = nb, .p = p };
    const cpus = std.Thread.getCpuCount() catch 1;
    const nt: usize = @intCast(@min(@min(cpus, nb), 64));
    if (nt <= 1 or (comptime __zy_is_wasm)) {
        sh.work();
        return;
    }
    var ths: [64]?std.Thread = @splat(null);
    for (1..nt) |t| ths[t] = std.Thread.spawn(.{ .stack_size = 2 << 20 }, Sh.work, .{&sh}) catch null;
    sh.work();
    for (1..nt) |t| if (ths[t]) |th| th.join();
}

/// One thread per GPU thread of a block, waiting for each other at
/// `syncthreads()`; the blocks one after another.
fn __zy_gpu_cpu_synced(comptime K: type, base: __ZyGpuCtx, nb: u64, bt: u32, p: *const K.P) void {
    var bar = __ZyGpuBarrier{ .n = bt };
    var mem: [K.shared_bytes.len][]align(16) u8 = undefined;
    var ctx0 = base;
    inline for (K.shared_bytes, 0..) |n, i| {
        mem[i] = std.heap.page_allocator.alignedAlloc(u8, .@"16", n) catch __zy_gpu_fail("no memory for the kernel's block memory");
        ctx0.shared[i] = mem[i].ptr;
    }
    defer inline for (0..K.shared_bytes.len) |i| std.heap.page_allocator.free(mem[i]);
    ctx0.bar = &bar;
    const W = struct {
        fn work(c0: __ZyGpuCtx, t: u32, nbk: u64, pp: *const K.P, b: *__ZyGpuBarrier) void {
            const was = __zy_nogil;
            __zy_nogil = true;
            defer __zy_nogil = was;
            var c = c0;
            const bx: u32 = @intCast(c.bdim[0]);
            const by: u32 = @intCast(c.bdim[1]);
            c.tid = .{ @intCast(t % bx), @intCast((t / bx) % by), @intCast(t / (bx * by)) };
            var blk: u64 = 0;
            while (blk < nbk) : (blk += 1) {
                __zy_gpu_block_coords(&c, blk);
                K.run(&c, pp);
                // The block ends for everyone before the next one uses the
                // same block memory.
                b.wait();
            }
        }
    };
    const ths = std.heap.page_allocator.alloc(?std.Thread, bt) catch __zy_gpu_fail("no memory for the kernel's threads");
    defer std.heap.page_allocator.free(ths);
    // (2 MB each: glibc takes the program's thread-local storage, some
    // hundreds of KB, out of a thread's stack.)
    for (1..bt) |t| {
        ths[t] = std.Thread.spawn(.{ .stack_size = 2 << 20 }, W.work, .{ ctx0, @as(u32, @intCast(t)), nb, p, &bar }) catch
            __zy_gpu_fail("the kernel's threads could not be started");
    }
    W.work(ctx0, 0, nb, p, &bar);
    for (1..bt) |t| if (ths[t]) |th| th.join();
}

/// On a GPU: CUDA, ROCm or Metal, the first there is that has the kernel;
/// false: the CPU. Arrays are copied to the GPU and the ones the kernel
/// writes back; a view that is not contiguous, or two arguments that share
/// memory, keep it on the CPU (where they mean what they say).
fn __zy_gpu_kernel_on_gpu(comptime K: type, grid: [3]u32, block: [3]u32, p: *const K.P) bool {
    if (comptime !__ZyGpu.enabled and !__ZyMetal.enabled) return false;
    _ = __ZyGpu.envOnce();
    if (__ZyGpu.disabled) return false;
    const fields = @typeInfo(K.P).@"struct".fields;
    if (fields.len > 16) return false;
    // Contiguous, and no two arrays overlapping.
    var lo: [fields.len]usize = @splat(0);
    var hi: [fields.len]usize = @splat(0);
    inline for (fields, 0..) |fld, i| {
        const v = @field(p.*, fld.name);
        if (comptime @typeInfo(@TypeOf(v)) == .@"struct" and @hasDecl(@TypeOf(v), "__zy_nd")) {
            if (!v.contig()) return false;
            lo[i] = @intFromPtr(v.data);
            hi[i] = lo[i] + v.size() * @sizeOf(@TypeOf(v).Elem);
        }
    }
    for (0..fields.len) |i| for (0..i) |j| {
        if (lo[i] < hi[j] and lo[j] < hi[i]) return false;
    };
    if (comptime __ZyGpu.enabled) {
        if (K.on_cuda and __zy_gpu_launch_dev(__ZyCuda, K, grid, block, p)) {
            __ZyGpu.note("kernel {s}: cuda", .{K.py_name});
            return true;
        }
        if (__zy_gpu_launch_dev(__ZyHip, K, grid, block, p)) {
            __ZyGpu.note("kernel {s}: hip", .{K.py_name});
            return true;
        }
    }
    if (comptime __ZyMetal.enabled) {
        if (K.on_metal and __zy_gpu_launch_metal(K, grid, block, p)) return true;
    }
    if (comptime __ZyGpu.enabled) {
        if (K.spirv.len > 0 and __zy_gpu_launch_vk(K, grid, block, p)) {
            __ZyGpu.note("kernel {s}: vulkan", .{K.py_name});
            return true;
        }
    }
    __ZyGpu.note("kernel {s}: cpu", .{K.py_name});
    return false;
}

/// Metal: the arrays, and the other values in 8-byte slots in parameter
/// order (gpu_kernel_text.zig).
fn __zy_gpu_launch_metal(comptime K: type, grid: [3]u32, block: [3]u32, p: *const K.P) bool {
    const fields = @typeInfo(K.P).@"struct".fields;
    var arrays: [fields.len]__ZyMetal.KArr = undefined;
    var na: usize = 0;
    var args: [fields.len * 6 + 1]u64 = undefined;
    var nv: usize = 0;
    inline for (fields, 0..) |fld, i| {
        const v = @field(p.*, fld.name);
        const V = @TypeOf(v);
        if (comptime @typeInfo(V) == .@"struct" and @hasDecl(V, "__zy_nd")) {
            arrays[na] = .{ .ptr = @ptrCast(v.data), .bytes = v.size() * @sizeOf(V.Elem), .written = K.written[i] };
            na += 1;
            inline for (0..V.ndim) |d| {
                args[nv] = @bitCast(@as(i64, @intCast(v.shape[d])));
                nv += 1;
            }
            inline for (0..V.ndim) |d| {
                args[nv] = @bitCast(@as(i64, @intCast(v.strides[d])));
                nv += 1;
            }
        } else {
            args[nv] = 0;
            const slot: [*]u8 = @ptrCast(&args[nv]);
            if (comptime V == bool) {
                const x: i32 = @intFromBool(v);
                @memcpy(slot[0..4], std.mem.asBytes(&x));
            } else @memcpy(slot[0..@sizeOf(V)], std.mem.asBytes(&v));
            nv += 1;
        }
    }
    args[nv] = 0;
    nv += 1;
    if (!__ZyMetal.kRun(K.name, grid, block, arrays[0..na], args[0..nv])) return false;
    __ZyGpu.note("kernel {s}: metal", .{K.py_name});
    return true;
}

/// CUDA and ROCm: buffers on the device, the parameters as pointers to
/// their values (gpu_kernel_llvm.zig gives the order), launch, wait, and
/// the written arrays back.
fn __zy_gpu_launch_dev(comptime B: type, comptime K: type, grid: [3]u32, block: [3]u32, p: *const K.P) bool {
    if (!B.kReady()) return false;
    const f = B.function(K.name) orelse return false;
    const fields = @typeInfo(K.P).@"struct".fields;
    var devs: [fields.len]B.Dev = undefined;
    // Each value in a slot of 8 bytes (a 4-byte one in its low half).
    var vals: [fields.len * 7]u64 = undefined;
    var params: [fields.len * 7]?*anyopaque = undefined;
    var np: usize = 0;
    var nv: usize = 0;
    inline for (fields, 0..) |fld, i| {
        const v = @field(p.*, fld.name);
        const V = @TypeOf(v);
        if (comptime @typeInfo(V) == .@"struct" and @hasDecl(V, "__zy_nd")) {
            const bytes = v.size() * @sizeOf(V.Elem);
            devs[i] = B.ensure(i, bytes) orelse return false;
            if (bytes > 0 and !B.kToDev(devs[i], @ptrCast(v.data), bytes)) return false;
            params[np] = @ptrCast(&devs[i]);
            np += 1;
            inline for (0..V.ndim) |d| {
                vals[nv] = @bitCast(@as(i64, @intCast(v.shape[d])));
                params[np] = @ptrCast(&vals[nv]);
                nv += 1;
                np += 1;
            }
            inline for (0..V.ndim) |d| {
                vals[nv] = @bitCast(@as(i64, @intCast(v.strides[d])));
                params[np] = @ptrCast(&vals[nv]);
                nv += 1;
                np += 1;
            }
        } else {
            vals[nv] = 0;
            const slot: [*]u8 = @ptrCast(&vals[nv]);
            if (comptime V == bool) {
                const x: i32 = @intFromBool(v);
                @memcpy(slot[0..4], std.mem.asBytes(&x));
            } else @memcpy(slot[0..@sizeOf(V)], std.mem.asBytes(&v));
            params[np] = @ptrCast(&vals[nv]);
            nv += 1;
            np += 1;
        }
    }
    if (!B.kLaunch(f, grid, block, &params)) return false;
    if (!B.kSync()) return false;
    inline for (fields, 0..) |fld, i| {
        const v = @field(p.*, fld.name);
        const V = @TypeOf(v);
        if (comptime @typeInfo(V) == .@"struct" and @hasDecl(V, "__zy_nd")) {
            if (K.written[i]) {
                const bytes = v.size() * @sizeOf(V.Elem);
                if (bytes > 0 and !B.kToHost(@ptrCast(v.data), devs[i], bytes)) return false;
            }
        }
    }
    return true;
}

/// Vulkan: the arrays where they are (their memory imported, rt_gpu.zig),
/// every value a push constant in an 8-byte slot (gpu_kernel_spirv.zig).
fn __zy_gpu_launch_vk(comptime K: type, grid: [3]u32, block: [3]u32, p: *const K.P) bool {
    if (!__ZyGpu.ready()) return false;
    const fields = @typeInfo(K.P).@"struct".fields;
    var push: [128]u8 align(8) = undefined;
    var off: usize = 0;
    // Arrays copied through a staging buffer (index of the slot), to copy
    // back the written ones.
    var staged: [fields.len]?*__ZyGpu.Stage = @splat(null);
    inline for (fields, 0..) |fld, i| {
        const v = @field(p.*, fld.name);
        const V = @TypeOf(v);
        if (comptime @typeInfo(V) == .@"struct" and @hasDecl(V, "__zy_nd")) {
            const bytes = v.size() * @sizeOf(V.Elem);
            const ad = __ZyGpu.addr(@intFromPtr(v.data)) orelse blk: {
                const st = __ZyGpu.stage(i, bytes) orelse return false;
                if (bytes > 0) @memcpy(st.ptr[0..bytes], @as([*]const u8, @ptrCast(v.data))[0..bytes]);
                staged[i] = st;
                break :blk st.gpu;
            };
            if (off + 8 * (1 + 2 * V.ndim) > push.len) return false;
            @memcpy(push[off..][0..8], std.mem.asBytes(&ad));
            off += 8;
            inline for (0..V.ndim) |d| {
                const x: i64 = @intCast(v.shape[d]);
                @memcpy(push[off..][0..8], std.mem.asBytes(&x));
                off += 8;
            }
            inline for (0..V.ndim) |d| {
                const x: i64 = @intCast(v.strides[d]);
                @memcpy(push[off..][0..8], std.mem.asBytes(&x));
                off += 8;
            }
        } else {
            if (off + 8 > push.len) return false;
            @memset(push[off..][0..8], 0);
            if (comptime V == bool) {
                const x: i32 = @intFromBool(v);
                @memcpy(push[off..][0..4], std.mem.asBytes(&x));
            } else @memcpy(push[off..][0..@sizeOf(V)], std.mem.asBytes(&v));
            off += 8;
        }
    }
    if (!__ZyGpu.kRun(&K.spirv, push[0..off], grid, block)) return false;
    inline for (fields, 0..) |fld, i| {
        const v = @field(p.*, fld.name);
        const V = @TypeOf(v);
        if (comptime @typeInfo(V) == .@"struct" and @hasDecl(V, "__zy_nd")) {
            if (K.written[i]) if (staged[i]) |st| {
                const bytes = v.size() * @sizeOf(V.Elem);
                if (bytes > 0) @memcpy(@as([*]u8, @ptrCast(v.data))[0..bytes], st.ptr[0..bytes]);
            };
        }
    }
    return true;
}
