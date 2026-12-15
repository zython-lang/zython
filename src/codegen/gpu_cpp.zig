//! Núcleos de GPU como código fuente C++ en dos dialectos:
//!
//! - **HIP** (ROCm, AMD): el programa lo lleva como texto y `hiprtc` (la
//!   compilación en ejecución que trae ROCm) lo compila la primera vez para
//!   la GPU que haya (rt_hip.zig; el código resultante se guarda en caché).
//! - **MSL** (Metal, Apple): lo compila Metal al arrancar (rt_metal.zig).
//!
//! El mismo árbol que el emisor SPIR-V y el de CUDA (`spirv.Kernel`), con la
//! misma semántica y los mismos parámetros en el mismo orden:
//!
//!     out, entrada₀..ₖ, n, base, escalar₀..ⱼ
//!
//! Las matemáticas son las de la biblioteca del dialecto (`sinf`, `powf`...
//! en HIP; `precise::sin`... en Metal): precisas, sin reducción de rango
//! propia. En las pruebas (tests/gpu_emu) el mismo texto se compila para la
//! CPU con un preludio que da los bloques y las barreras con hilos reales.
const std = @import("std");
const spirv = @import("spirv.zig");

pub const Dialect = enum { hip, metal };

pub const Named = @import("gpu_llvm.zig").Named;

const Gen = struct {
    a: std.mem.Allocator,
    out: std.ArrayListUnmanaged(u8) = .empty,
    d: Dialect,
    k: spirv.Kernel,
    t: []const u8,

    fn w(g: *Gen, comptime fmt: []const u8, args: anytype) !void {
        try g.out.print(g.a, fmt, args);
    }
    fn lit(g: *Gen, x: f64) ![]const u8 {
        if (g.k.int32) return std.fmt.allocPrint(g.a, "{d}", .{@as(i32, @intFromFloat(x))});
        if (g.k.f64) {
            if (std.math.isInf(x)) return if (x > 0) "INFINITY" else "(-INFINITY)";
            return std.fmt.allocPrint(g.a, "{e}", .{x});
        }
        const f: f32 = @floatCast(x);
        if (std.math.isInf(f)) return if (f > 0) "INFINITY" else "(-INFINITY)";
        // Todas las cifras que hacen falta para el mismo f32, con sufijo.
        return std.fmt.allocPrint(g.a, "{e}f", .{f});
    }
    fn fn1(g: *Gen, name: []const u8) []const u8 {
        // HIP: la versión f32 lleva sufijo `f`; Metal las sobrecarga.
        return switch (g.d) {
            .hip => if (g.k.f64) name else std.fmt.allocPrint(g.a, "{s}f", .{name}) catch name,
            .metal => std.fmt.allocPrint(g.a, "precise::{s}", .{name}) catch name,
        };
    }

    fn expr(g: *Gen, e: *const spirv.Expr) anyerror![]const u8 {
        return switch (e.*) {
            .array => |k| std.fmt.allocPrint(g.a, "a{d}[i]", .{k}),
            .scalar => |k| std.fmt.allocPrint(g.a, "s{d}", .{k}),
            .lit => |x| g.lit(x),
            .bin => |b| blk: {
                const x = try g.expr(b.a);
                const y = try g.expr(b.b);
                if (g.k.int32) break :blk switch (b.op) {
                    // Con vuelta al desbordar, como en la CPU: en unsigned.
                    .add => std.fmt.allocPrint(g.a, "(int)((unsigned)({s}) + (unsigned)({s}))", .{ x, y }),
                    .sub => std.fmt.allocPrint(g.a, "(int)((unsigned)({s}) - (unsigned)({s}))", .{ x, y }),
                    .mul => std.fmt.allocPrint(g.a, "(int)((unsigned)({s}) * (unsigned)({s}))", .{ x, y }),
                    .min => std.fmt.allocPrint(g.a, "min({s}, {s})", .{ x, y }),
                    .max => std.fmt.allocPrint(g.a, "max({s}, {s})", .{ x, y }),
                    else => error.Unsupported,
                };
                break :blk switch (b.op) {
                    .add => std.fmt.allocPrint(g.a, "({s} + {s})", .{ x, y }),
                    .sub => std.fmt.allocPrint(g.a, "({s} - {s})", .{ x, y }),
                    .mul => std.fmt.allocPrint(g.a, "({s} * {s})", .{ x, y }),
                    .div => std.fmt.allocPrint(g.a, "({s} / {s})", .{ x, y }),
                    .min => std.fmt.allocPrint(g.a, "{s}({s}, {s})", .{ if (g.d == .hip) g.fn1("fmin") else "fmin", x, y }),
                    .max => std.fmt.allocPrint(g.a, "{s}({s}, {s})", .{ if (g.d == .hip) g.fn1("fmax") else "fmax", x, y }),
                    .pow => if (g.k.f64) error.Unsupported else std.fmt.allocPrint(g.a, "{s}({s}, {s})", .{ g.fn1("pow"), x, y }),
                };
            },
            .un => |u| blk: {
                const x = try g.expr(u.a);
                if (g.k.int32) break :blk switch (u.op) {
                    .neg => std.fmt.allocPrint(g.a, "(int)(0u - (unsigned)({s}))", .{x}),
                    // abs(INT_MIN) = INT_MIN, como la CPU (con vuelta).
                    .abs => std.fmt.allocPrint(g.a, "(({s}) < 0 ? (int)(0u - (unsigned)({s})) : ({s}))", .{ x, x, x }),
                    else => error.Unsupported,
                };
                if (u.op == .neg) break :blk std.fmt.allocPrint(g.a, "(-{s})", .{x});
                if (g.k.f64) switch (u.op) {
                    .abs, .sqrt, .floor => {},
                    else => break :blk error.Unsupported,
                };
                const name: []const u8 = switch (u.op) {
                    .abs => "fabs",
                    .sqrt => "sqrt",
                    .floor => "floor",
                    .exp => "exp",
                    .log => "log",
                    .sin => "sin",
                    .cos => "cos",
                    .tan => "tan",
                    .neg => unreachable,
                };
                break :blk std.fmt.allocPrint(g.a, "{s}({s})", .{ g.fn1(name), x });
            },
            .lt_select => |s| std.fmt.allocPrint(g.a, "(({s}) < ({s}) ? ({s}) : ({s}))", .{ try g.expr(s.a), try g.expr(s.b), try g.expr(s.c), try g.expr(s.d) }),
        };
    }
};

fn elemT(k: spirv.Kernel) []const u8 {
    return if (k.int32) "int" else if (k.f64) "double" else "float";
}

fn emitOne(g: *Gen, name: []const u8) !void {
    const k = g.k;
    if (k.int32 and k.reduce != null) return error.Unsupported;
    const local = k.local_size;
    const t = g.t;
    // Firma.
    switch (g.d) {
        .hip => {
            try g.w("extern \"C\" __global__ void {s}({s}* __restrict__ out", .{ name, t });
            for (0..k.n_arrays) |j| try g.w(", const {s}* __restrict__ a{d}", .{ t, j });
            try g.w(", unsigned n, unsigned base", .{});
            for (0..k.n_scalars) |j| try g.w(", {s} s{d}", .{ t, j });
            try g.w(") {{\n  unsigned tid = threadIdx.x;\n  unsigned bid = blockIdx.x;\n  unsigned i = base + bid * blockDim.x + tid;\n", .{});
        },
        .metal => {
            // Metal: búferes numerados; `n`, `base` y los escalares, en un
            // búfer de constantes cada uno (setBytes).
            try g.w("kernel void {s}(device {s}* out [[buffer(0)]]", .{ name, t });
            var slot: usize = 1;
            for (0..k.n_arrays) |j| {
                try g.w(", device const {s}* a{d} [[buffer({d})]]", .{ t, j, slot });
                slot += 1;
            }
            try g.w(", constant uint& n [[buffer({d})]], constant uint& base [[buffer({d})]]", .{ slot, slot + 1 });
            slot += 2;
            for (0..k.n_scalars) |j| {
                try g.w(", constant {s}& s{d} [[buffer({d})]]", .{ t, j, slot });
                slot += 1;
            }
            try g.w(", uint tid [[thread_position_in_threadgroup]], uint bid [[threadgroup_position_in_grid]], uint bdim [[threads_per_threadgroup]]) {{\n  uint i = base + bid * bdim + tid;\n", .{});
        },
    }
    if (k.reduce) |red| {
        const neutral: []const u8 = switch (red) {
            .sum => try g.lit(0),
            .min => "INFINITY",
            .max => "(-INFINITY)",
        };
        switch (g.d) {
            .hip => try g.w("  __shared__ {s} sh[{d}];\n", .{ t, local }),
            .metal => try g.w("  threadgroup {s} sh[{d}];\n", .{ t, local }),
        }
        try g.w("  {s} v = {s};\n  if (i < n) v = {s};\n  sh[tid] = v;\n", .{ t, neutral, try g.expr(k.body) });
        const bar: []const u8 = switch (g.d) {
            .hip => "__syncthreads();",
            .metal => "threadgroup_barrier(mem_flags::mem_threadgroup);",
        };
        var step: u32 = local / 2;
        while (step >= 1) : (step /= 2) {
            const comb: []const u8 = switch (red) {
                .sum => try std.fmt.allocPrint(g.a, "sh[tid] + sh[tid + {d}]", .{step}),
                .min => try std.fmt.allocPrint(g.a, "fmin(sh[tid], sh[tid + {d}])", .{step}),
                .max => try std.fmt.allocPrint(g.a, "fmax(sh[tid], sh[tid + {d}])", .{step}),
            };
            try g.w("  {s}\n  if (tid < {d}) sh[tid] = {s};\n", .{ bar, step, comb });
            if (step == 1) break;
        }
        try g.w("  if (tid == 0) out[base / {d} + bid] = sh[0];\n}}\n\n", .{local});
    } else {
        try g.w("  if (i < n) out[i] = {s};\n}}\n\n", .{try g.expr(k.body)});
    }
}

/// El código fuente con todos los núcleos del programa.
pub fn emitSource(a: std.mem.Allocator, kernels: []const Named, d: Dialect) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    switch (d) {
        // hiprtc ya trae los tipos y las funciones del dispositivo.
        .hip => try out.appendSlice(a, "// Núcleos de Zython (HIP; compilados en ejecución con hiprtc).\n#ifndef INFINITY\n#define INFINITY __builtin_huge_valf()\n#endif\n\n"),
        .metal => try out.appendSlice(a, "// Núcleos de Zython (Metal).\n#include <metal_stdlib>\nusing namespace metal;\n\n"),
    }
    for (kernels) |nk| {
        if (!supported(nk.k, d)) continue;
        var g = Gen{ .a = a, .d = d, .k = nk.k, .t = elemT(nk.k) };
        try emitOne(&g, nk.name);
        try out.appendSlice(a, g.out.items);
    }
    // HIP: los núcleos con que el runtime mide si f64 compensa (64
    // multiplicaciones y sumas por elemento, desenrolladas: sin bucles).
    if (d == .hip) for ([_][]const u8{ "float", "double" }, [_][]const u8{ "zybench32", "zybench64" }) |t, name| {
        try out.print(a, "extern \"C\" __global__ void {s}({s}* __restrict__ out, const {s}* __restrict__ a0, unsigned n, unsigned base) {{\n  unsigned i = base + blockIdx.x * blockDim.x + threadIdx.x;\n  if (i >= n) return;\n  {s} x = a0[i];\n  {s} v = x;\n", .{ name, t, t, t, t });
        for (0..64) |_| try out.appendSlice(a, "  v = v * x + x;\n");
        try out.appendSlice(a, "  out[i] = v;\n}\n\n");
    };
    return out.items;
}

/// ¿Tiene el dialecto todo lo que usa el núcleo? (Lo mismo que el de CUDA:
/// f64 sin funciones trascendentes; `int32` sin reducción. Metal no tiene
/// `double` en las GPU de Apple: sin f64.)
pub fn supported(k: spirv.Kernel, d: Dialect) bool {
    if (d == .metal and k.f64) return false;
    return @import("gpu_llvm.zig").supported(k);
}
