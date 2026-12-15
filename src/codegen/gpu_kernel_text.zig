//! Hand-written kernels (gpu_kernel.zig) as C++ source in two dialects,
//! next to the array kernels of gpu_cpp.zig in the same files:
//!
//! - **HIP** (ROCm): compiled by `hiprtc` on the first run (rt_hip.zig);
//!   the parameters are those of every backend (gpu_kernel_llvm.zig).
//! - **MSL** (Metal): arrays are buffers 0..k-1, and every other value
//!   (shapes, strides, scalars) one 8-byte slot of a `constant` struct in
//!   buffer k, in parameter order (a float takes the low half of its slot).
//!   Metal has neither `float64` nor 64-bit atomics: a kernel that needs
//!   them is not in the Metal source (`supportedMetal`).
//!
//! Atomics other than a float add are compare-and-swap loops, the same on
//! every GPU.

const std = @import("std");
const gk = @import("gpu_kernel.zig");
const Ty = gk.Ty;
const Expr = gk.Expr;
const Stmt = gk.Stmt;
const Kernel = gk.Kernel;

pub const Dialect = enum { hip, metal };

/// Whether Metal can run `k`.
pub fn supportedMetal(k: *const Kernel) bool {
    if (k.fty == .f64) return false;
    for (k.params) |p| if (p.ty == .f64) return false;
    for (k.locals) |l| if (l.ty == .f64) return false;
    for (k.shared) |s| if (s.ty == .f64) return false;
    for (k.body) |s| if (!stmtMetal(s)) return false;
    return true;
}
fn stmtMetal(s: Stmt) bool {
    return switch (s) {
        .set => |x| exprMetal(x.val),
        .store => |x| exprMetal(x.val) and allMetal(x.idx),
        .if_ => |x| exprMetal(x.cond) and blockMetal(x.then) and blockMetal(x.els),
        .range => |x| exprMetal(x.start) and exprMetal(x.stop) and exprMetal(x.step) and blockMetal(x.body),
        .while_ => |x| exprMetal(x.cond) and blockMetal(x.body),
        .eval => |x| exprMetal(x),
        else => true,
    };
}
fn blockMetal(ss: []const Stmt) bool {
    for (ss) |s| if (!stmtMetal(s)) return false;
    return true;
}
fn allMetal(es: []const *Expr) bool {
    for (es) |e| if (!exprMetal(e)) return false;
    return true;
}
fn exprMetal(e: *const Expr) bool {
    if (e.ty == .f64) return false;
    return switch (e.k) {
        .lit_i, .lit_f, .lit_b, .param, .local, .special, .shape => true,
        .bin => |b| exprMetal(b.a) and exprMetal(b.b),
        .cmp => |c| exprMetal(c.a) and exprMetal(c.b),
        .neg, .not, .bnot, .cast => |x| exprMetal(x),
        .and_, .or_ => |xs| exprMetal(xs[0]) and exprMetal(xs[1]),
        .select => |xs| exprMetal(xs[0]) and exprMetal(xs[1]) and exprMetal(xs[2]),
        .call1 => |c| exprMetal(c.a),
        .call2 => |c| exprMetal(c.a) and exprMetal(c.b),
        .load => |l| allMetal(l.idx),
        // 32-bit atomics only.
        .atomic => |at| (e.ty == .i32 or e.ty == .f32) and allMetal(at.idx) and exprMetal(at.val),
    };
}

fn isTranscendental(n: []const u8) bool {
    const names = [_][]const u8{ "sin", "cos", "tan", "exp", "exp2", "log", "log2", "log10", "pow", "asin", "acos", "atan", "atan2", "sinh", "cosh", "tanh", "sqrt", "hypot" };
    for (names) |x| if (std.mem.eql(u8, x, n)) return true;
    return false;
}

const Gen = struct {
    a: std.mem.Allocator,
    k: *const Kernel,
    d: Dialect,
    out: std.ArrayListUnmanaged(u8) = .empty,
    ind: usize = 1,
    tmp: u32 = 0,

    fn w(g: *Gen, comptime fmt: []const u8, args: anytype) !void {
        try g.out.appendNTimes(g.a, ' ', g.ind * 4);
        try g.out.print(g.a, fmt, args);
    }
    fn p(g: *Gen, comptime fmt: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(g.a, fmt, args);
    }

    fn ct(g: *Gen, t: Ty) []const u8 {
        return switch (t) {
            .bool => "bool",
            .u8 => if (g.d == .metal) "uchar" else "unsigned char",
            .i32 => "int",
            .i64 => if (g.d == .metal) "long" else "long long",
            .f32 => "float",
            .f64 => "double",
        };
    }
    /// The element type in memory (a bool is a byte, as in the arrays).
    fn mt(g: *Gen, t: Ty) []const u8 {
        return if (t == .bool) g.ct(.u8) else g.ct(t);
    }

    fn lit(g: *Gen, t: Ty, x: f64) ![]const u8 {
        if (std.math.isNan(x)) return if (t == .f32) "(0.0f/0.0f)" else "(0.0/0.0)";
        if (std.math.isInf(x)) return if (t == .f32) (if (x > 0) "INFINITY" else "(-INFINITY)") else (if (x > 0) "((double)INFINITY)" else "(-(double)INFINITY)");
        if (t == .f32) return g.p("{e}f", .{@as(f32, @floatCast(x))});
        return g.p("{e}", .{x});
    }

    fn special(g: *Gen, which: gk.Special, axis: u2) ![]const u8 {
        const ax = "xyz"[axis];
        return switch (g.d) {
            .hip => g.p("((long long){s}.{c})", .{ switch (which) {
                .tid => "threadIdx",
                .bid => "blockIdx",
                .bdim => "blockDim",
                .gdim => "gridDim",
            }, ax }),
            .metal => g.p("((long)zy_{s}.{c})", .{ @tagName(which), ax }),
        };
    }

    fn shapeRef(g: *Gen, arr: u32, d: usize, stride: bool) ![]const u8 {
        return switch (g.d) {
            .hip => g.p("a{d}_{c}{d}", .{ arr, @as(u8, if (stride) 't' else 'n'), d }),
            .metal => g.p("zy_args.a{d}_{c}{d}", .{ arr, @as(u8, if (stride) 't' else 'n'), d }),
        };
    }

    fn elem(g: *Gen, ar: gk.Arr, idx: []const *Expr) ![]const u8 {
        var off = std.ArrayListUnmanaged(u8).empty;
        for (idx, 0..) |ie, d| {
            const iv = try g.expr(ie);
            const ext = if (ar.shared) try g.p("{d}", .{g.k.shared[ar.id].n}) else try g.shapeRef(ar.id, d, false);
            if (d > 0) try off.appendSlice(g.a, " + ");
            if (ar.shared) try off.print(g.a, "zy_ix({s}, {s})", .{ iv, ext }) else try off.print(g.a, "zy_ix({s}, {s}) * {s}", .{ iv, ext, try g.shapeRef(ar.id, d, true) });
        }
        if (ar.shared) return g.p("s{d}[{s}]", .{ ar.id, off.items });
        return g.p("a{d}[{s}]", .{ ar.id, off.items });
    }

    fn fname(g: *Gen, base: []const u8, t: Ty) ![]const u8 {
        return switch (g.d) {
            .hip => if (t == .f32) g.p("{s}f", .{base}) else base,
            // The transcendental ones in their precise versions (Metal
            // compiles the plain ones as fast-math approximations).
            .metal => if (isTranscendental(base)) g.p("precise::{s}", .{base}) else base,
        };
    }

    fn expr(g: *Gen, e: *const Expr) error{OutOfMemory}![]const u8 {
        const t = e.ty;
        return switch (e.k) {
            .lit_i => |x| if (g.d == .metal) g.p("{d}L", .{x}) else g.p("{d}LL", .{x}),
            .lit_f => |x| g.lit(t, x),
            .lit_b => |x| if (x) "true" else "false",
            .param => |i| if (g.d == .metal) (if (t == .bool) g.p("(zy_args.p{d} != 0)", .{i}) else g.p("zy_args.p{d}", .{i})) else (if (t == .bool) g.p("(p{d} != 0)", .{i}) else g.p("p{d}", .{i})),
            .local => |i| g.p("l{d}", .{i}),
            .special => |s| g.special(s.which, s.axis),
            .bin => |b| blk: {
                const x = try g.expr(b.a);
                const y = try g.expr(b.b);
                const fl = t.isFloat();
                break :blk switch (b.op) {
                    .add => if (fl) g.p("({s} + {s})", .{ x, y }) else g.p("zy_add({s}, {s})", .{ x, y }),
                    .sub => if (fl) g.p("({s} - {s})", .{ x, y }) else g.p("zy_sub({s}, {s})", .{ x, y }),
                    .mul => if (fl) g.p("({s} * {s})", .{ x, y }) else g.p("zy_mul({s}, {s})", .{ x, y }),
                    .div => g.p("({s} / {s})", .{ x, y }),
                    .floordiv => if (fl) g.p("{s}({s} / {s})", .{ try g.fname("floor", t), x, y }) else g.p("zy_floordiv({s}, {s})", .{ x, y }),
                    .mod => if (fl) g.p("zy_fmod_py({s}, {s})", .{ x, y }) else g.p("zy_mod({s}, {s})", .{ x, y }),
                    .pow => g.p("{s}({s}, {s})", .{ try g.fname("pow", t), x, y }),
                    .min => if (fl) g.p("{s}({s}, {s})", .{ try g.fname("fmin", t), x, y }) else g.p("zy_imin({s}, {s})", .{ x, y }),
                    .max => if (fl) g.p("{s}({s}, {s})", .{ try g.fname("fmax", t), x, y }) else g.p("zy_imax({s}, {s})", .{ x, y }),
                    .band => g.p("({s} & {s})", .{ x, y }),
                    .bor => g.p("({s} | {s})", .{ x, y }),
                    .bxor => g.p("({s} ^ {s})", .{ x, y }),
                    .shl => g.p("zy_shl({s}, {s})", .{ x, y }),
                    .shr => g.p("zy_shr({s}, {s})", .{ x, y }),
                };
            },
            .cmp => |c| g.p("({s} {s} {s})", .{ try g.expr(c.a), switch (c.op) {
                .lt => "<",
                .le => "<=",
                .gt => ">",
                .ge => ">=",
                .eq => "==",
                .ne => "!=",
            }, try g.expr(c.b) }),
            .neg => |x| if (t.isFloat()) g.p("(-{s})", .{try g.expr(x)}) else g.p("zy_sub(0, {s})", .{try g.expr(x)}),
            .not => |x| g.p("(!{s})", .{try g.expr(x)}),
            .bnot => |x| g.p("(~{s})", .{try g.expr(x)}),
            .and_ => |xs| g.p("({s} && {s})", .{ try g.expr(xs[0]), try g.expr(xs[1]) }),
            .or_ => |xs| g.p("({s} || {s})", .{ try g.expr(xs[0]), try g.expr(xs[1]) }),
            .select => |xs| g.p("({s} ? {s} : {s})", .{ try g.expr(xs[0]), try g.expr(xs[1]), try g.expr(xs[2]) }),
            .call1 => |c| blk: {
                const x = try g.expr(c.a);
                if (c.f == .abs) break :blk if (t.isFloat()) g.p("{s}({s})", .{ try g.fname("fabs", t), x }) else g.p("zy_iabs({s})", .{x});
                break :blk g.p("{s}({s})", .{ try g.fname(@tagName(c.f), t), x });
            },
            .call2 => |c| g.p("{s}({s}, {s})", .{ try g.fname(@tagName(c.f), t), try g.expr(c.a), try g.expr(c.b) }),
            .cast => |x| blk: {
                const s = try g.expr(x);
                if (t == .bool) break :blk g.p("({s} != 0)", .{s});
                if (x.ty.isFloat() and t.isInt()) break :blk g.p("zy_f2i_{s}({s})", .{ if (t == .i64) "i64" else if (t == .i32) "i32" else "u8", s });
                break :blk g.p("(({s}){s})", .{ g.ct(t), s });
            },
            .load => |l| if (t == .bool) g.p("({s} != 0)", .{try g.elem(l.arr, l.idx)}) else g.elem(l.arr, l.idx),
            .shape => |s| if (s.arr.shared) g.p("{d}", .{g.k.shared[s.arr.id].n}) else g.shapeRef(s.arr.id, s.axis, false),
            .atomic => |at| blk: {
                const el = try g.elem(at.arr, at.idx);
                // Metal: one helper per address space (block or device memory).
                const sfx: []const u8 = if (g.d == .hip) "" else if (at.arr.shared) "_t" else "_d";
                break :blk g.p("zy_atomic_{s}{s}(&{s}, {s})", .{ @tagName(at.op), sfx, el, try g.expr(at.val) });
            },
        };
    }

    fn stmts(g: *Gen, ss: []const Stmt) error{OutOfMemory}!void {
        for (ss) |s| try g.stmt(s);
    }
    fn stmt(g: *Gen, s: Stmt) error{OutOfMemory}!void {
        switch (s) {
            .set => |x| try g.w("l{d} = {s};\n", .{ x.local, try g.expr(x.val) }),
            .store => |x| {
                const et = if (x.arr.shared) g.k.shared[x.arr.id].ty else g.k.params[x.arr.id].ty;
                const v = try g.expr(x.val);
                try g.w("{s} = {s};\n", .{ try g.elem(x.arr, x.idx), if (et == .bool) try g.p("({s})({s} ? 1 : 0)", .{ g.mt(.bool), v }) else v });
            },
            .if_ => |x| {
                try g.w("if ({s}) {{\n", .{try g.expr(x.cond)});
                g.ind += 1;
                try g.stmts(x.then);
                g.ind -= 1;
                if (x.els.len > 0) {
                    try g.w("}} else {{\n", .{});
                    g.ind += 1;
                    try g.stmts(x.els);
                    g.ind -= 1;
                }
                try g.w("}}\n", .{});
            },
            .range => |x| {
                g.tmp += 1;
                const n = g.tmp;
                const lt = g.ct(.i64);
                try g.w("{{\n", .{});
                g.ind += 1;
                try g.w("const {s} zy_stop{d} = {s};\n", .{ lt, n, try g.expr(x.stop) });
                try g.w("const {s} zy_step{d} = {s};\n", .{ lt, n, try g.expr(x.step) });
                try g.w("for ({s} zy_it{d} = {s}; zy_step{d} > 0 ? zy_it{d} < zy_stop{d} : zy_it{d} > zy_stop{d}; zy_it{d} += zy_step{d}) {{\n", .{ lt, n, try g.expr(x.start), n, n, n, n, n, n, n });
                g.ind += 1;
                try g.w("l{d} = zy_it{d};\n", .{ x.local, n });
                try g.stmts(x.body);
                g.ind -= 1;
                try g.w("}}\n", .{});
                g.ind -= 1;
                try g.w("}}\n", .{});
            },
            .while_ => |x| {
                try g.w("while ({s}) {{\n", .{try g.expr(x.cond)});
                g.ind += 1;
                try g.stmts(x.body);
                g.ind -= 1;
                try g.w("}}\n", .{});
            },
            .brk => try g.w("break;\n", .{}),
            .cont => try g.w("continue;\n", .{}),
            .ret => try g.w("return;\n", .{}),
            .sync => try g.w("{s};\n", .{if (g.d == .hip) "__syncthreads()" else "threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device)"}),
            .eval => |x| try g.w("(void){s};\n", .{try g.expr(x)}),
        }
    }
};

/// The helpers the kernels use, once per source (Python's integer
/// operations, indices, conversions, atomics).
pub fn prelude(d: Dialect) []const u8 {
    return switch (d) {
        .hip => hip_prelude,
        .metal => metal_prelude,
    };
}

const hip_prelude =
    \\#define ZY_I64 long long
    \\#define ZY_DEV __device__ inline
    \\ZY_DEV ZY_I64 zy_add(ZY_I64 a, ZY_I64 b) { return (ZY_I64)((unsigned long long)a + (unsigned long long)b); }
    \\ZY_DEV ZY_I64 zy_sub(ZY_I64 a, ZY_I64 b) { return (ZY_I64)((unsigned long long)a - (unsigned long long)b); }
    \\ZY_DEV ZY_I64 zy_mul(ZY_I64 a, ZY_I64 b) { return (ZY_I64)((unsigned long long)a * (unsigned long long)b); }
    \\ZY_DEV ZY_I64 zy_floordiv(ZY_I64 a, ZY_I64 b) { if (b == 0) return 0; if (b == -1) return zy_sub(0, a); ZY_I64 q = a / b, r = a % b; return (r != 0 && ((r ^ b) < 0)) ? q - 1 : q; }
    \\ZY_DEV ZY_I64 zy_mod(ZY_I64 a, ZY_I64 b) { if (b == 0 || b == -1) return 0; ZY_I64 r = a % b; return (r != 0 && ((r ^ b) < 0)) ? r + b : r; }
    \\ZY_DEV float zy_fmod_py(float a, float b) { float r = fmodf(a, b); return (r != 0 && ((r < 0) != (b < 0))) ? r + b : r; }
    \\ZY_DEV double zy_fmod_py(double a, double b) { double r = fmod(a, b); return (r != 0 && ((r < 0) != (b < 0))) ? r + b : r; }
    \\ZY_DEV ZY_I64 zy_imin(ZY_I64 a, ZY_I64 b) { return a < b ? a : b; }
    \\ZY_DEV ZY_I64 zy_imax(ZY_I64 a, ZY_I64 b) { return a > b ? a : b; }
    \\ZY_DEV ZY_I64 zy_iabs(ZY_I64 a) { return a < 0 ? zy_sub(0, a) : a; }
    \\ZY_DEV ZY_I64 zy_shl(ZY_I64 a, ZY_I64 b) { return (b < 0 || b > 63) ? 0 : (ZY_I64)((unsigned long long)a << b); }
    \\ZY_DEV ZY_I64 zy_shr(ZY_I64 a, ZY_I64 b) { return b < 0 ? 0 : a >> (b > 63 ? 63 : b); }
    \\ZY_DEV ZY_I64 zy_ix(ZY_I64 i, ZY_I64 n) { return i < 0 ? i + n : i; }
    \\ZY_DEV ZY_I64 zy_f2i_i64(double x) { if (x != x) return 0; if (x <= -9223372036854775808.0) return (ZY_I64)0x8000000000000000ULL; if (x >= 9223372036854775807.0) return 0x7FFFFFFFFFFFFFFFLL; return (ZY_I64)x; }
    \\ZY_DEV int zy_f2i_i32(double x) { if (x != x) return 0; if (x <= -2147483648.0) return (int)0x80000000U; if (x >= 2147483647.0) return 2147483647; return (int)x; }
    \\ZY_DEV unsigned char zy_f2i_u8(double x) { if (x != x || x <= 0) return 0; if (x >= 255.0) return 255; return (unsigned char)x; }
    \\ZY_DEV float zy_atomic_add(float* p, float v) { return atomicAdd(p, v); }
    \\ZY_DEV double zy_atomic_add(double* p, double v) { return atomicAdd(p, v); }
    \\#define ZY_CAS64(name, T, toU, fromU, expr) ZY_DEV T name(T* p, T v) { unsigned long long* q = (unsigned long long*)p; unsigned long long old = *q, seen; do { seen = old; T cur = fromU(seen); T nv = (expr); old = atomicCAS(q, seen, toU(nv)); } while (old != seen); return fromU(old); }
    \\#define ZY_CAS32(name, T, toU, fromU, expr) ZY_DEV T name(T* p, T v) { unsigned int* q = (unsigned int*)p; unsigned int old = *q, seen; do { seen = old; T cur = fromU(seen); T nv = (expr); old = atomicCAS(q, seen, toU(nv)); } while (old != seen); return fromU(old); }
    \\#define ZY_U64(x) ((unsigned long long)(x))
    \\#define ZY_S64(x) ((ZY_I64)(x))
    \\#define ZY_U32(x) ((unsigned int)(x))
    \\#define ZY_S32(x) ((int)(x))
    \\ZY_CAS64(zy_atomic_add, ZY_I64, ZY_U64, ZY_S64, zy_add(cur, v))
    \\ZY_CAS64(zy_atomic_sub, ZY_I64, ZY_U64, ZY_S64, zy_sub(cur, v))
    \\ZY_CAS64(zy_atomic_min, ZY_I64, ZY_U64, ZY_S64, cur < v ? cur : v)
    \\ZY_CAS64(zy_atomic_max, ZY_I64, ZY_U64, ZY_S64, cur > v ? cur : v)
    \\ZY_CAS64(zy_atomic_exchange, ZY_I64, ZY_U64, ZY_S64, v)
    \\ZY_CAS32(zy_atomic_add, int, ZY_U32, ZY_S32, (int)((unsigned)cur + (unsigned)v))
    \\ZY_CAS32(zy_atomic_sub, int, ZY_U32, ZY_S32, (int)((unsigned)cur - (unsigned)v))
    \\ZY_CAS32(zy_atomic_min, int, ZY_U32, ZY_S32, cur < v ? cur : v)
    \\ZY_CAS32(zy_atomic_max, int, ZY_U32, ZY_S32, cur > v ? cur : v)
    \\ZY_CAS32(zy_atomic_exchange, int, ZY_U32, ZY_S32, v)
    \\ZY_CAS32(zy_atomic_sub, float, __float_as_uint, __uint_as_float, cur - v)
    \\ZY_CAS32(zy_atomic_min, float, __float_as_uint, __uint_as_float, fminf(cur, v))
    \\ZY_CAS32(zy_atomic_max, float, __float_as_uint, __uint_as_float, fmaxf(cur, v))
    \\ZY_CAS32(zy_atomic_exchange, float, __float_as_uint, __uint_as_float, v)
    \\ZY_CAS64(zy_atomic_sub, double, __double_as_longlong, __longlong_as_double, cur - v)
    \\ZY_CAS64(zy_atomic_min, double, __double_as_longlong, __longlong_as_double, fmin(cur, v))
    \\ZY_CAS64(zy_atomic_max, double, __double_as_longlong, __longlong_as_double, fmax(cur, v))
    \\ZY_CAS64(zy_atomic_exchange, double, __double_as_longlong, __longlong_as_double, v)
    \\
;

const metal_prelude =
    \\#include <metal_stdlib>
    \\using namespace metal;
    \\#ifndef ZY_TG
    \\#define ZY_TG threadgroup
    \\#endif
    \\inline long zy_add(long a, long b) { return as_type<long>(as_type<ulong>(a) + as_type<ulong>(b)); }
    \\inline long zy_sub(long a, long b) { return as_type<long>(as_type<ulong>(a) - as_type<ulong>(b)); }
    \\inline long zy_mul(long a, long b) { return as_type<long>(as_type<ulong>(a) * as_type<ulong>(b)); }
    \\inline long zy_floordiv(long a, long b) { if (b == 0) return 0; if (b == -1) return zy_sub(0, a); long q = a / b, r = a % b; return (r != 0 && ((r ^ b) < 0)) ? q - 1 : q; }
    \\inline long zy_mod(long a, long b) { if (b == 0 || b == -1) return 0; long r = a % b; return (r != 0 && ((r ^ b) < 0)) ? r + b : r; }
    \\inline float zy_fmod_py(float a, float b) { float r = fmod(a, b); return (r != 0 && ((r < 0) != (b < 0))) ? r + b : r; }
    \\inline long zy_imin(long a, long b) { return a < b ? a : b; }
    \\inline long zy_imax(long a, long b) { return a > b ? a : b; }
    \\inline long zy_iabs(long a) { return a < 0 ? zy_sub(0, a) : a; }
    \\inline long zy_shl(long a, long b) { return (b < 0 || b > 63) ? 0 : as_type<long>(as_type<ulong>(a) << b); }
    \\inline long zy_shr(long a, long b) { return b < 0 ? 0 : a >> (b > 63 ? 63 : b); }
    \\inline long zy_ix(long i, long n) { return i < 0 ? i + n : i; }
    \\inline long zy_f2i_i64(float x) { if (x != x) return 0; if (x <= -9223372036854775808.0f) return as_type<long>(0x8000000000000000UL); if (x >= 9223372036854775807.0f) return 0x7FFFFFFFFFFFFFFFL; return (long)x; }
    \\inline int zy_f2i_i32(float x) { if (x != x) return 0; if (x <= -2147483648.0f) return as_type<int>(0x80000000U); if (x >= 2147483647.0f) return 2147483647; return (int)x; }
    \\inline uchar zy_f2i_u8(float x) { if (x != x || x <= 0) return 0; if (x >= 255.0f) return 255; return (uchar)x; }
    \\#define ZY_ATOM_I32(name, AS, OP) inline int name(AS int* p, int v) { return OP((AS atomic_int*)p, v, memory_order_relaxed); }
    \\#define ZY_ATOM_F32(name, AS, EXPR) inline float name(AS float* p, float v) { AS atomic_uint* q = (AS atomic_uint*)p; uint old = atomic_load_explicit(q, memory_order_relaxed); while (true) { float cur = as_type<float>(old); float nv = (EXPR); if (atomic_compare_exchange_weak_explicit(q, &old, as_type<uint>(nv), memory_order_relaxed, memory_order_relaxed)) return cur; } }
    \\#define ZY_ATOMS(sfx, AS) \
    \\ZY_ATOM_I32(zy_atomic_add##sfx, AS, atomic_fetch_add_explicit) ZY_ATOM_I32(zy_atomic_sub##sfx, AS, atomic_fetch_sub_explicit) \
    \\ZY_ATOM_I32(zy_atomic_min##sfx, AS, atomic_fetch_min_explicit) ZY_ATOM_I32(zy_atomic_max##sfx, AS, atomic_fetch_max_explicit) \
    \\ZY_ATOM_I32(zy_atomic_exchange##sfx, AS, atomic_exchange_explicit) \
    \\ZY_ATOM_F32(zy_atomic_add##sfx, AS, cur + v) ZY_ATOM_F32(zy_atomic_sub##sfx, AS, cur - v) \
    \\ZY_ATOM_F32(zy_atomic_min##sfx, AS, fmin(cur, v)) ZY_ATOM_F32(zy_atomic_max##sfx, AS, fmax(cur, v)) \
    \\ZY_ATOM_F32(zy_atomic_exchange##sfx, AS, v)
    \\ZY_ATOMS(_d, device)
    \\ZY_ATOMS(_t, ZY_TG)
    \\
;

/// The kernel's function in the dialect.
pub fn emitKernel(a: std.mem.Allocator, k: *const Kernel, d: Dialect) ![]const u8 {
    var g = Gen{ .a = a, .k = k, .d = d };
    switch (d) {
        .hip => {
            try g.out.print(a, "extern \"C\" __global__ void {s}(", .{k.name});
            for (k.params, 0..) |pa, i| {
                if (i > 0) try g.out.appendSlice(a, ", ");
                if (pa.ndim > 0) {
                    try g.out.print(a, "{s}* a{d}", .{ g.mt(pa.ty), i });
                    for (0..pa.ndim) |x| try g.out.print(a, ", long long a{d}_n{d}", .{ i, x });
                    for (0..pa.ndim) |x| try g.out.print(a, ", long long a{d}_t{d}", .{ i, x });
                } else try g.out.print(a, "{s} p{d}", .{ if (pa.ty == .bool) "int" else g.ct(pa.ty), i });
            }
            try g.out.appendSlice(a, ") {\n");
            for (k.shared, 0..) |s, i| try g.w("__shared__ {s} s{d}[{d}];\n", .{ g.mt(s.ty), i, s.n });
        },
        .metal => {
            // The values that are not arrays, in one struct of 8-byte slots.
            try g.out.print(a, "struct {s}_args {{", .{k.name});
            for (k.params, 0..) |pa, i| {
                if (pa.ndim > 0) {
                    for (0..pa.ndim) |x| try g.out.print(a, " long a{d}_n{d};", .{ i, x });
                    for (0..pa.ndim) |x| try g.out.print(a, " long a{d}_t{d};", .{ i, x });
                } else switch (pa.ty) {
                    .f32 => try g.out.print(a, " float p{d}; float p{d}_pad;", .{ i, i }),
                    .bool, .i32 => try g.out.print(a, " int p{d}; int p{d}_pad;", .{ i, i }),
                    else => try g.out.print(a, " long p{d};", .{i}),
                }
            }
            try g.out.appendSlice(a, " long zy_end; };\n");
            try g.out.print(a, "kernel void {s}(", .{k.name});
            var nb: usize = 0;
            for (k.params, 0..) |pa, i| if (pa.ndim > 0) {
                try g.out.print(a, "device {s}* a{d} [[buffer({d})]], ", .{ g.mt(pa.ty), i, nb });
                nb += 1;
            };
            try g.out.print(a, "constant {s}_args& zy_args [[buffer({d})]], uint3 zy_tid [[thread_position_in_threadgroup]], uint3 zy_bid [[threadgroup_position_in_grid]], uint3 zy_bdim [[threads_per_threadgroup]], uint3 zy_gdim [[threadgroups_per_grid]]) {{\n", .{ k.name, nb });
            for (k.shared, 0..) |s, i| try g.w("threadgroup {s} s{d}[{d}];\n", .{ g.mt(s.ty), i, s.n });
        },
    }
    for (k.locals, 0..) |l, i| try g.w("{s} l{d} = {s};\n", .{ g.ct(l.ty), i, if (l.ty == .bool) "false" else "0" });
    try g.stmts(k.body);
    try g.out.appendSlice(a, "}\n\n");
    return g.out.items;
}
