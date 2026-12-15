//! Emulador de los núcleos de GPU de CUDA (`zig build gpu-emu`): sin GPU de
//! NVIDIA, comprueba lo que se ejecutaría en ella.
//!
//!  1. El módulo LLVM IR de NVPTX (codegen/gpu_llvm.zig) pasa por `zig cc`
//!     a PTX (lo mismo que hace `zy build`), y cada núcleo es un `.entry`.
//!  2. El mismo núcleo en su variante `host` (una función por bloque, con el
//!     árbol de la reducción en el mismo orden) se compila para la CPU, se
//!     carga y se ejecuta bloque a bloque, como lo lanzaría el driver.
//!  3. El resultado se compara con el árbol evaluado directamente aquí.
const std = @import("std");
const spirv = @import("codegen/spirv.zig");
const spirv_vm = @import("spirv_vm.zig");
const gl = @import("codegen/gpu_llvm.zig");

const E = spirv.Expr;

fn arr(a: std.mem.Allocator, k: u32) !*const E {
    const e = try a.create(E);
    e.* = .{ .array = k };
    return e;
}
fn sc(a: std.mem.Allocator, k: u32) !*const E {
    const e = try a.create(E);
    e.* = .{ .scalar = k };
    return e;
}
fn lit(a: std.mem.Allocator, x: f64) !*const E {
    const e = try a.create(E);
    e.* = .{ .lit = x };
    return e;
}
fn bin(a: std.mem.Allocator, op: spirv.Bin, x: *const E, y: *const E) !*const E {
    const e = try a.create(E);
    e.* = .{ .bin = .{ .op = op, .a = x, .b = y } };
    return e;
}
fn un(a: std.mem.Allocator, op: spirv.Un, x: *const E) !*const E {
    const e = try a.create(E);
    e.* = .{ .un = .{ .op = op, .a = x } };
    return e;
}
fn sel(a: std.mem.Allocator, x: *const E, y: *const E, c: *const E, d: *const E) !*const E {
    const e = try a.create(E);
    e.* = .{ .lt_select = .{ .a = x, .b = y, .c = c, .d = d } };
    return e;
}

/// El árbol evaluado en la CPU, en el tipo del núcleo.
fn evalF(comptime T: type, e: *const E, ins: []const []const T, scs: []const T, i: usize) T {
    return switch (e.*) {
        .array => |k| ins[k][i],
        .scalar => |k| scs[k],
        .lit => |x| @floatCast(x),
        .bin => |b| blk: {
            const x = evalF(T, b.a, ins, scs, i);
            const y = evalF(T, b.b, ins, scs, i);
            break :blk switch (b.op) {
                .add => x + y,
                .sub => x - y,
                .mul => x * y,
                .div => x / y,
                .min => @min(x, y),
                .max => @max(x, y),
                .pow => std.math.pow(T, x, y),
            };
        },
        .un => |u| blk: {
            const x = evalF(T, u.a, ins, scs, i);
            break :blk switch (u.op) {
                .neg => -x,
                .abs => @abs(x),
                .sqrt => @sqrt(x),
                .exp => @exp(x),
                .log => @log(x),
                .sin => @sin(x),
                .cos => @cos(x),
                .tan => @tan(x),
                .floor => @floor(x),
            };
        },
        .lt_select => |s| if (evalF(T, s.a, ins, scs, i) < evalF(T, s.b, ins, scs, i)) evalF(T, s.c, ins, scs, i) else evalF(T, s.d, ins, scs, i),
    };
}
fn evalI(e: *const E, ins: []const []const i32, scs: []const i32, i: usize) i32 {
    return switch (e.*) {
        .array => |k| ins[k][i],
        .scalar => |k| scs[k],
        .lit => |x| @intFromFloat(x),
        .bin => |b| blk: {
            const x = evalI(b.a, ins, scs, i);
            const y = evalI(b.b, ins, scs, i);
            break :blk switch (b.op) {
                .add => x +% y,
                .sub => x -% y,
                .mul => x *% y,
                .min => @min(x, y),
                .max => @max(x, y),
                else => unreachable,
            };
        },
        .un => |u| blk: {
            const x = evalI(u.a, ins, scs, i);
            break :blk switch (u.op) {
                .neg => 0 -% x,
                .abs => if (x == std.math.minInt(i32)) x else @intCast(@abs(x)),
                else => unreachable,
            };
        },
        .lt_select => |s| if (evalI(s.a, ins, scs, i) < evalI(s.b, ins, scs, i)) evalI(s.c, ins, scs, i) else evalI(s.d, ins, scs, i),
    };
}

const Case = struct { name: []const u8, k: spirv.Kernel };

fn run(io: std.Io, a: std.mem.Allocator, argv: []const []const u8) !void {
    const r = try std.process.run(a, io, .{ .argv = argv });
    if (r.term != .exited or r.term.exited != 0) {
        std.debug.print("falló: {s}\n{s}\n", .{ argv[0], r.stderr });
        return error.CommandFailed;
    }
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();

    // Los núcleos de prueba: todas las operaciones de cada variante.
    const x0 = try arr(a, 0);
    const x1 = try arr(a, 1);
    var cases: std.ArrayList(Case) = .empty;
    // f32 elemento a elemento: la onda del E14 y el resto de operaciones.
    const onda = try bin(a, .add, try bin(a, .mul, try un(a, .sin, x0), try un(a, .exp, try bin(a, .div, try un(a, .neg, x1), try lit(a, 2)))), try un(a, .sqrt, try un(a, .abs, x0)));
    try cases.append(a, .{ .name = "k_onda", .k = .{ .n_arrays = 2, .n_scalars = 0, .body = onda } });
    const resto = try sel(a, x0, try sc(a, 0), try bin(a, .max, try un(a, .cos, x0), try un(a, .log, try bin(a, .add, try un(a, .abs, x1), try lit(a, 1)))), try bin(a, .sub, try un(a, .floor, x1), try bin(a, .min, try un(a, .tan, try bin(a, .mul, x0, try lit(a, 0.1))), try sc(a, 1))));
    try cases.append(a, .{ .name = "k_resto", .k = .{ .n_arrays = 2, .n_scalars = 2, .body = resto } });
    const potencias = try bin(a, .add, try bin(a, .pow, try un(a, .abs, x0), try lit(a, 1.5)), try bin(a, .pow, x1, try lit(a, 3)));
    try cases.append(a, .{ .name = "k_pow", .k = .{ .n_arrays = 2, .n_scalars = 0, .body = potencias } });
    // f64 (sin funciones trascendentes).
    try cases.append(a, .{ .name = "k_f64", .k = .{ .n_arrays = 2, .n_scalars = 1, .f64 = true, .body = try sel(a, x0, x1, try un(a, .sqrt, try un(a, .abs, try bin(a, .mul, x0, x1))), try bin(a, .add, try un(a, .floor, x0), try sc(a, 0))) } });
    // int32 con vuelta al desbordar.
    try cases.append(a, .{ .name = "k_i32", .k = .{ .n_arrays = 2, .n_scalars = 1, .int32 = true, .body = try bin(a, .add, try bin(a, .mul, x0, x1), try sel(a, x0, try sc(a, 0), try un(a, .abs, x1), try bin(a, .max, try un(a, .neg, x0), try lit(a, 7)))) } });
    // Reducciones.
    try cases.append(a, .{ .name = "k_sum", .k = .{ .n_arrays = 2, .n_scalars = 0, .reduce = .sum, .body = onda } });
    try cases.append(a, .{ .name = "k_min", .k = .{ .n_arrays = 2, .n_scalars = 0, .reduce = .min, .body = try bin(a, .mul, x0, x1) } });
    try cases.append(a, .{ .name = "k_max", .k = .{ .n_arrays = 2, .n_scalars = 0, .reduce = .max, .f64 = true, .body = try bin(a, .sub, x0, x1) } });

    var named: std.ArrayList(gl.Named) = .empty;
    for (cases.items) |c| try named.append(a, .{ .name = c.name, .k = c.k });

    var tmp_buf: [256]u8 = undefined;
    const dir = std.fmt.bufPrint(&tmp_buf, "/tmp/zy-gpu-emu-{d}", .{std.os.linux.getpid()}) catch unreachable;
    try std.Io.Dir.cwd().createDirPath(io, dir);

    // 1. PTX.
    const ll_nv = try gl.emitModule(a, named.items, .nvptx);
    const p_nv = try std.fmt.allocPrint(a, "{s}/k.ll", .{dir});
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = p_nv, .data = ll_nv });
    const p_ptx = try std.fmt.allocPrint(a, "{s}/k.ptx", .{dir});
    try run(io, a, &.{ "zig", "cc", "-target", "nvptx64-cuda", "-mcpu=sm_52", "-O2", "-S", p_nv, "-o", p_ptx });
    const ptx = try std.Io.Dir.cwd().readFileAlloc(io, p_ptx, a, .unlimited);
    var entries: usize = 0;
    var it = std.mem.splitSequence(u8, ptx, ".entry ");
    _ = it.next();
    while (it.next()) |_| entries += 1;
    std.debug.print("PTX: {d} bytes, {d} núcleos (.entry)\n", .{ ptx.len, entries });
    if (entries != cases.items.len) return error.MissingEntries;

    // 2. El emulador: la variante host como biblioteca.
    const ll_h = try gl.emitModule(a, named.items, .host);
    const p_h = try std.fmt.allocPrint(a, "{s}/h.ll", .{dir});
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = p_h, .data = ll_h });
    const p_so = try std.fmt.allocPrint(a, "{s}/h.so", .{dir});
    try run(io, a, &.{ "zig", "cc", "-shared", "-fPIC", "-O2", p_h, "-o", p_so, "-lm" });
    var lib = try std.DynLib.open(p_so);
    defer lib.close();

    // 3. Datos y comparación. n no múltiplo de 256, varios bloques, base > 0
    // (un segundo tramo), como en rt_gpu.
    const n: u32 = 1000;
    const base: u32 = 256;
    var fallos: usize = 0;
    var prng = std.Random.DefaultPrng.init(42);
    const rnd = prng.random();
    for (cases.items) |c| {
        const k = c.k;
        const bname = try std.fmt.allocPrintSentinel(a, "{s}_block", .{c.name}, 0);
        const blocks: u32 = (n - base + 255) / 256;
        if (k.int32) {
            const F = *const fn ([*]i32, [*]const i32, [*]const i32, u32, u32, i32, u32, u32) callconv(.c) void;
            const f = lib.lookup(F, bname) orelse return error.NoSymbol;
            const xa = try a.alloc(i32, n);
            const xb = try a.alloc(i32, n);
            for (xa, xb) |*p, *q| {
                p.* = rnd.int(i32);
                q.* = rnd.intRangeAtMost(i32, -100000, 100000);
            }
            const out = try a.alloc(i32, n);
            @memset(out, 0);
            const s0: i32 = 12345;
            for (0..blocks) |b| f(out.ptr, xa.ptr, xb.ptr, n, base, s0, @intCast(b), 256);
            for (base..n) |i| {
                const want = evalI(k.body, &.{ xa, xb }, &.{s0}, i);
                if (out[i] != want) {
                    fallos += 1;
                    if (fallos < 5) std.debug.print("{s}[{d}]: {d} != {d}\n", .{ c.name, i, out[i], want });
                }
            }
            std.debug.print("ok {s} (int32, exacto)\n", .{c.name});
            // 4. SPIR-V CPU interpreter check for int32 kernel.
            {
                const spv_words = try spirv.emitKernel(a, k);
                const vm = try spirv_vm.Module.parse(a, spv_words);
                const spv_out = try a.alloc(i32, n);
                @memset(spv_out, 0);
                var pc = std.ArrayList(u8).empty;
                try appendU64(&pc, a, @intFromPtr(spv_out.ptr));
                try appendU64(&pc, a, @intFromPtr(xa.ptr));
                try appendU64(&pc, a, @intFromPtr(xb.ptr));
                try appendU32(&pc, a, n);
                try appendU32(&pc, a, base);
                try appendU32(&pc, a, @bitCast(s0));
                try vm.dispatch(.{ blocks, 1, 1 }, pc.items);
                for (base..n) |i| {
                    const want = evalI(k.body, &.{ xa, xb }, &.{s0}, i);
                    if (spv_out[i] != want) {
                        fallos += 1;
                        std.debug.print("spirv-vm {s}[{d}]: {d} != {d}\n", .{ c.name, i, spv_out[i], want });
                        break;
                    }
                }
                std.debug.print("ok spirv-vm {s} (int32, exacto)\n", .{c.name});
            }
            continue;
        }
        inline for (.{ f32, f64 }) |T| if ((T == f64) == k.f64) {
            const xa = try a.alloc(T, n);
            const xb = try a.alloc(T, n);
            for (xa, xb) |*p, *q| {
                p.* = @floatCast(rnd.float(f64) * 20 - 10);
                q.* = @floatCast(rnd.float(f64) * 6 - 3);
            }
            const scs = [_]T{ 0.5, 0.25 };
            const out = try a.alloc(T, n);
            @memset(out, 0);
            const ns = k.n_scalars;
            if (k.reduce) |red| {
                const F = *const fn ([*]T, [*]const T, [*]const T, u32, u32, u32, u32) callconv(.c) void;
                const f = lib.lookup(F, bname) orelse return error.NoSymbol;
                for (0..blocks) |b| f(out.ptr, xa.ptr, xb.ptr, n, base, @intCast(b), 256);
                // Los parciales van en out[base/256 + bloque].
                var got: f64 = if (red == .sum) 0 else out[base / 256];
                for (0..blocks) |b| {
                    const pv: f64 = out[base / 256 + b];
                    got = switch (red) {
                        .sum => got + pv,
                        .min => @min(got, pv),
                        .max => @max(got, pv),
                    };
                }
                var want: f64 = switch (red) {
                    .sum => 0,
                    .min => std.math.inf(f64),
                    .max => -std.math.inf(f64),
                };
                for (base..n) |i| {
                    const v: f64 = evalF(T, k.body, &.{ xa, xb }, &scs, i);
                    want = switch (red) {
                        .sum => want + v,
                        .min => @min(want, v),
                        .max => @max(want, v),
                    };
                }
                const tol: f64 = if (T == f32) 1e-4 else 1e-12;
                if (@abs(got - want) > tol * @max(1.0, @abs(want))) {
                    fallos += 1;
                    std.debug.print("{s}: {d} != {d}\n", .{ c.name, got, want });
                } else std.debug.print("ok {s} ({s}, {d} bloques)\n", .{ c.name, @typeName(T), blocks });
                // SPIR-V CPU interpreter reduction check (exercises Workgroup shared memory + ControlBarrier).
                const spv_words = try spirv.emitKernel(a, k);
                const vm = try spirv_vm.Module.parse(a, spv_words);
                const spv_out = try a.alloc(T, n);
                @memset(spv_out, 0);
                var pc = std.ArrayList(u8).empty;
                try appendU64(&pc, a, @intFromPtr(spv_out.ptr));
                try appendU64(&pc, a, @intFromPtr(xa.ptr));
                try appendU64(&pc, a, @intFromPtr(xb.ptr));
                try appendU32(&pc, a, n);
                try appendU32(&pc, a, base);
                try vm.dispatch(.{ blocks, 1, 1 }, pc.items);
                var sgot: f64 = if (red == .sum) 0 else spv_out[base / 256];
                for (0..blocks) |b| {
                    const pv: f64 = spv_out[base / 256 + b];
                    sgot = switch (red) {
                        .sum => sgot + pv,
                        .min => @min(sgot, pv),
                        .max => @max(sgot, pv),
                    };
                }
                if (@abs(sgot - want) > tol * @max(1.0, @abs(want))) {
                    fallos += 1;
                    std.debug.print("spirv-vm {s}: {d} != {d}\n", .{ c.name, sgot, want });
                } else std.debug.print("ok spirv-vm {s} ({s}, {d} bloques)\n", .{ c.name, @typeName(T), blocks });
            } else {
                try elementwise(T, lib, bname, c, xa, xb, &scs, out, n, base, blocks, ns, &fallos);
                // SPIR-V CPU interpreter elementwise check.
                const spv_words = try spirv.emitKernel(a, k);
                const vm = try spirv_vm.Module.parse(a, spv_words);
                const spv_out = try a.alloc(T, n);
                @memset(spv_out, 0);
                var pc = std.ArrayList(u8).empty;
                try appendU64(&pc, a, @intFromPtr(spv_out.ptr));
                try appendU64(&pc, a, @intFromPtr(xa.ptr));
                try appendU64(&pc, a, @intFromPtr(xb.ptr));
                try appendU32(&pc, a, n);
                try appendU32(&pc, a, base);
                for (0..ns) |si| {
                    if (T == f64) try appendU64(&pc, a, @bitCast(scs[si])) else try appendU32(&pc, a, @bitCast(scs[si]));
                }
                try vm.dispatch(.{ blocks, 1, 1 }, pc.items);
                var peor: f64 = 0;
                for (base..n) |i| {
                    const want: f64 = evalF(T, k.body, &.{ xa, xb }, &scs, i);
                    const sgot: f64 = spv_out[i];
                    if (std.math.isNan(want) and std.math.isNan(sgot)) continue;
                    peor = @max(peor, @abs(sgot - want) / @max(1.0, @abs(want)));
                }
                const tol: f64 = if (T == f32) 1e-5 else 1e-14;
                if (peor > tol) {
                    fallos += 1;
                    std.debug.print("spirv-vm {s}: error relativo {e}\n", .{ c.name, peor });
                } else std.debug.print("ok spirv-vm {s} ({s}, error {e})\n", .{ c.name, @typeName(T), peor });
            }
        };
    }
    std.debug.print("gpu-emu: {d} fallos\n", .{fallos});
    if (fallos != 0) std.process.exit(1);
}

fn appendU32(buf: *std.ArrayList(u8), a: std.mem.Allocator, v: u32) !void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, v, .little);
    try buf.appendSlice(a, &b);
}

fn appendU64(buf: *std.ArrayList(u8), a: std.mem.Allocator, v: u64) !void {
    var b: [8]u8 = undefined;
    std.mem.writeInt(u64, &b, v, .little);
    try buf.appendSlice(a, &b);
}

fn elementwise(comptime T: type, lib: std.DynLib, bname: [:0]const u8, c: Case, xa: []T, xb: []T, scs: []const T, out: []T, n: u32, base: u32, blocks: u32, ns: u32, fallos: *usize) !void {
    var libm = lib;
    const k = c.k;
            switch (ns) {
                0 => {
                    const F = *const fn ([*]T, [*]const T, [*]const T, u32, u32, u32, u32) callconv(.c) void;
                    const f = libm.lookup(F, bname) orelse return error.NoSymbol;
                    for (0..blocks) |b| f(out.ptr, xa.ptr, xb.ptr, n, base, @intCast(b), 256);
                },
                1 => {
                    const F = *const fn ([*]T, [*]const T, [*]const T, u32, u32, T, u32, u32) callconv(.c) void;
                    const f = libm.lookup(F, bname) orelse return error.NoSymbol;
                    for (0..blocks) |b| f(out.ptr, xa.ptr, xb.ptr, n, base, scs[0], @intCast(b), 256);
                },
                else => {
                    const F = *const fn ([*]T, [*]const T, [*]const T, u32, u32, T, T, u32, u32) callconv(.c) void;
                    const f = libm.lookup(F, bname) orelse return error.NoSymbol;
                    for (0..blocks) |b| f(out.ptr, xa.ptr, xb.ptr, n, base, scs[0], scs[1], @intCast(b), 256);
                },
            }
            var peor: f64 = 0;
            for (base..n) |i| {
                const want: f64 = evalF(T, k.body, &.{ xa, xb }, scs, i);
                const got: f64 = out[i];
                if (std.math.isNan(want) and std.math.isNan(got)) continue;
                const err = @abs(got - want) / @max(1.0, @abs(want));
                peor = @max(peor, err);
            }
            const tol: f64 = if (T == f32) 1e-5 else 1e-14;
            if (peor > tol) {
                fallos.* += 1;
                std.debug.print("{s}: error relativo {e}\n", .{ c.name, peor });
            } else std.debug.print("ok {s} ({s}, error {e})\n", .{ c.name, @typeName(T), peor });
            // Fuera de [base, n) no se escribe nada.
            for (0..base) |i| if (out[i] != 0) {
                fallos.* += 1;
                std.debug.print("{s}: escribió fuera del tramo en {d}\n", .{ c.name, i });
                break;
            };
}
