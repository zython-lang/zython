//! Hand-written kernels (gpu_kernel.zig) in LLVM IR, for CUDA: `zy build`
//! lowers the module to PTX with `zig cc` (cli `emitCudaPtx`), and the
//! driver finishes it for the GPU it finds. The same IR with `Target.host`
//! runs on the CPU against the simulated driver of the tests
//! (tests/gpu_emu/mock_cuda.zig), which gives the thread coordinates and the
//! barrier (`zy_emu_sreg`, `zy_emu_sync`).
//!
//! The parameters, for every backend (rt_gpu_launch.zig passes them):
//!
//!     array:  data pointer, shape[0..ndim] (i64), strides[0..ndim] (i64,
//!             in elements)
//!     scalar: i64, float, double, or i32 for a bool
//!
//! Math in f32 is the GPU's own approximations (like the array kernels,
//! gpu_llvm.zig); `float64` has no transcendental functions on the GPU, so a
//! kernel that needs one in f64 (or `asin`/`acos`/`atan`) is not in the CUDA
//! module: it runs on another backend or on the CPU.

const std = @import("std");
const gk = @import("gpu_kernel.zig");
const Ty = gk.Ty;
const Expr = gk.Expr;
const Stmt = gk.Stmt;
const Kernel = gk.Kernel;

pub const Target = enum { nvptx, host };

/// Whether CUDA can run `k` (see the module comment).
pub fn supported(k: *const Kernel) bool {
    for (k.body) |s| if (!stmtOk(k, s)) return false;
    return true;
}
fn stmtOk(k: *const Kernel, s: Stmt) bool {
    return switch (s) {
        .set => |x| exprOk(k, x.val),
        .store => |x| exprOk(k, x.val) and allOk(k, x.idx),
        .if_ => |x| blk: {
            if (!exprOk(k, x.cond)) break :blk false;
            for (x.then) |y| if (!stmtOk(k, y)) break :blk false;
            for (x.els) |y| if (!stmtOk(k, y)) break :blk false;
            break :blk true;
        },
        .range => |x| blk: {
            if (!exprOk(k, x.start) or !exprOk(k, x.stop) or !exprOk(k, x.step)) break :blk false;
            for (x.body) |y| if (!stmtOk(k, y)) break :blk false;
            break :blk true;
        },
        .while_ => |x| blk: {
            if (!exprOk(k, x.cond)) break :blk false;
            for (x.body) |y| if (!stmtOk(k, y)) break :blk false;
            break :blk true;
        },
        .eval => |x| exprOk(k, x),
        else => true,
    };
}
fn allOk(k: *const Kernel, es: []const *Expr) bool {
    for (es) |e| if (!exprOk(k, e)) return false;
    return true;
}
fn exprOk(k: *const Kernel, e: *const Expr) bool {
    return switch (e.k) {
        .lit_i, .lit_f, .lit_b, .param, .local, .special, .shape => true,
        .bin => |b| (b.op != .pow) and exprOk(k, b.a) and exprOk(k, b.b),
        .cmp => |c| exprOk(k, c.a) and exprOk(k, c.b),
        .neg, .not, .bnot, .cast => |x| exprOk(k, x),
        .and_, .or_ => |xs| exprOk(k, xs[0]) and exprOk(k, xs[1]),
        .select => |xs| exprOk(k, xs[0]) and exprOk(k, xs[1]) and exprOk(k, xs[2]),
        .call1 => |c| exprOk(k, c.a) and switch (c.f) {
            .sqrt, .floor, .ceil, .trunc, .abs => true,
            .exp, .exp2, .log, .log2, .log10, .sin, .cos, .tan, .sinh, .cosh, .tanh => c.a.ty == .f32,
            .asin, .acos, .atan => false,
        },
        .call2 => |c| exprOk(k, c.a) and exprOk(k, c.b) and switch (c.f) {
            .hypot, .fmod, .copysign => true,
            .pow => c.a.ty == .f32,
            .atan2 => false,
        },
        .load => |l| allOk(k, l.idx),
        .atomic => |at| allOk(k, at.idx) and exprOk(k, at.val),
    };
}

fn llt(t: Ty) []const u8 {
    return switch (t) {
        .bool => "i1",
        .u8 => "i8",
        .i32 => "i32",
        .i64 => "i64",
        .f32 => "float",
        .f64 => "double",
    };
}
/// In memory, a bool is a byte (as in the arrays).
fn memt(t: Ty) []const u8 {
    return if (t == .bool) "i8" else llt(t);
}

const Gen = struct {
    a: std.mem.Allocator,
    k: *const Kernel,
    target: Target,
    out: std.ArrayListUnmanaged(u8) = .empty,
    decls: *std.StringHashMapUnmanaged(void),
    tmp: u32 = 0,
    lbl: u32 = 0,
    /// The block being emitted into (for phi).
    cur: []const u8 = "entry",
    /// Allocas of the entry block found while emitting the body.
    allocs: std.ArrayListUnmanaged(u8) = .empty,
    /// The innermost loop: where `break` and `continue` go.
    loops: std.ArrayListUnmanaged(struct { brk: []const u8, cont: []const u8 }) = .empty,

    fn w(g: *Gen, comptime fmt: []const u8, args: anytype) !void {
        try g.out.print(g.a, fmt, args);
    }
    fn v(g: *Gen) ![]const u8 {
        g.tmp += 1;
        return std.fmt.allocPrint(g.a, "%v{d}", .{g.tmp});
    }
    fn label(g: *Gen, what: []const u8) ![]const u8 {
        g.lbl += 1;
        return std.fmt.allocPrint(g.a, "{s}{d}", .{ what, g.lbl });
    }
    fn need(g: *Gen, decl: []const u8) !void {
        try g.decls.put(g.a, decl, {});
    }
    fn gptr(g: *Gen) []const u8 {
        return if (g.target == .nvptx) "ptr addrspace(1)" else "ptr";
    }
    fn sptr(g: *Gen) []const u8 {
        return if (g.target == .nvptx) "ptr addrspace(3)" else "ptr";
    }
    fn startBlock(g: *Gen, l: []const u8) !void {
        try g.w("{s}:\n", .{l});
    }
    /// After a `br`/`ret`: a block of its own for whatever follows.
    fn dead(g: *Gen) !void {
        try g.startBlock(try g.label("dead"));
    }

    fn lit(g: *Gen, t: Ty, x: f64) ![]const u8 {
        if (t.isInt()) return std.fmt.allocPrint(g.a, "{d}", .{@as(i64, @intFromFloat(x))});
        const d: f64 = if (t == .f64) x else @as(f64, @as(f32, @floatCast(x)));
        return std.fmt.allocPrint(g.a, "0x{X:0>16}", .{@as(u64, @bitCast(d))});
    }
    fn intr(g: *Gen, base: []const u8, t: Ty) ![]const u8 {
        return std.fmt.allocPrint(g.a, "llvm.{s}.{s}", .{ base, if (t == .f32) "f32" else if (t == .f64) "f64" else llt(t) });
    }
    fn call1(g: *Gen, f: []const u8, t: Ty, x: []const u8) ![]const u8 {
        const r = try g.v();
        try g.w("  {s} = call {s} @{s}({s} {s})\n", .{ r, llt(t), f, llt(t), x });
        try g.need(try std.fmt.allocPrint(g.a, "declare {s} @{s}({s})", .{ llt(t), f, llt(t) }));
        return r;
    }
    fn call2(g: *Gen, f: []const u8, t: Ty, x: []const u8, y: []const u8) ![]const u8 {
        const r = try g.v();
        try g.w("  {s} = call {s} @{s}({s} {s}, {s} {s})\n", .{ r, llt(t), f, llt(t), x, llt(t), y });
        try g.need(try std.fmt.allocPrint(g.a, "declare {s} @{s}({s}, {s})", .{ llt(t), f, llt(t), llt(t) }));
        return r;
    }
    fn op2(g: *Gen, op: []const u8, t: Ty, x: []const u8, y: []const u8) ![]const u8 {
        const r = try g.v();
        try g.w("  {s} = {s} {s} {s}, {s}\n", .{ r, op, llt(t), x, y });
        return r;
    }
    fn sel(g: *Gen, c: []const u8, t: Ty, x: []const u8, y: []const u8) ![]const u8 {
        const r = try g.v();
        try g.w("  {s} = select i1 {s}, {s} {s}, {s} {s}\n", .{ r, c, llt(t), x, llt(t), y });
        return r;
    }
    fn icmp(g: *Gen, pred: []const u8, t: Ty, x: []const u8, y: []const u8) ![]const u8 {
        const r = try g.v();
        try g.w("  {s} = icmp {s} {s} {s}, {s}\n", .{ r, pred, llt(t), x, y });
        return r;
    }
    fn fcmp(g: *Gen, pred: []const u8, t: Ty, x: []const u8, y: []const u8) ![]const u8 {
        const r = try g.v();
        try g.w("  {s} = fcmp {s} {s} {s}, {s}\n", .{ r, pred, llt(t), x, y });
        return r;
    }

    // ── f32 math on the GPU ───────────────────────────────────────────
    fn approx(g: *Gen, which: enum { sin, cos, ex2, lg2 }, x: []const u8) ![]const u8 {
        return switch (g.target) {
            .nvptx => g.call1(switch (which) {
                .sin => "llvm.nvvm.sin.approx.f",
                .cos => "llvm.nvvm.cos.approx.f",
                .ex2 => "llvm.nvvm.ex2.approx.f",
                .lg2 => "llvm.nvvm.lg2.approx.f",
            }, .f32, x),
            .host => g.call1(switch (which) {
                .sin => "llvm.sin.f32",
                .cos => "llvm.cos.f32",
                .ex2 => "llvm.exp2.f32",
                .lg2 => "llvm.log2.f32",
            }, .f32, x),
        };
    }
    fn fma(g: *Gen, x: []const u8, y: []const u8, z: []const u8) ![]const u8 {
        const r = try g.v();
        try g.w("  {s} = call float @llvm.fma.f32(float {s}, float {s}, float {s})\n", .{ r, x, y, z });
        try g.need("declare float @llvm.fma.f32(float, float, float)");
        return r;
    }
    /// `x` reduced to [-π, π] (Cody-Waite, 2π in two parts).
    fn reduce2pi(g: *Gen, x: []const u8) ![]const u8 {
        const q0 = try g.op2("fmul", .f32, x, try g.lit(.f32, 0.15915494309189535));
        const q = try g.call1("llvm.rint.f32", .f32, q0);
        const hi: f32 = 6.28318548202514648;
        const lo: f32 = @floatCast(2.0 * std.math.pi - @as(f64, hi));
        const nq = try g.op2("fsub", .f32, try g.lit(.f32, -0.0), q);
        const r1 = try g.fma(nq, try g.lit(.f32, hi), x);
        return g.fma(nq, try g.lit(.f32, lo), r1);
    }
    fn expf(g: *Gen, x: []const u8) ![]const u8 {
        return g.approx(.ex2, try g.op2("fmul", .f32, x, try g.lit(.f32, std.math.log2e)));
    }
    fn powf(g: *Gen, x: []const u8, y: []const u8) ![]const u8 {
        // |x|^y by ex2(y·lg2|x|); signed when the base is negative and the
        // exponent an integer (odd: negative), NaN when not; x^0 = 1.
        const ax = try g.call1("llvm.fabs.f32", .f32, x);
        const l = try g.approx(.lg2, ax);
        const r = try g.approx(.ex2, try g.op2("fmul", .f32, y, l));
        const yr = try g.call1("llvm.rint.f32", .f32, y);
        const yint = try g.fcmp("oeq", .f32, yr, y);
        const hy = try g.op2("fmul", .f32, y, try g.lit(.f32, 0.5));
        const hyr = try g.call1("llvm.rint.f32", .f32, hy);
        const odd0 = try g.fcmp("une", .f32, hyr, hy);
        const odd = try g.v();
        try g.w("  {s} = and i1 {s}, {s}\n", .{ odd, yint, odd0 });
        const neg = try g.fcmp("olt", .f32, x, try g.lit(.f32, 0));
        const nr = try g.op2("fsub", .f32, try g.lit(.f32, -0.0), r);
        const signed = try g.sel(odd, .f32, nr, r);
        const negres = try g.sel(yint, .f32, signed, "0x7FF8000000000000");
        const res = try g.sel(neg, .f32, negres, r);
        const y0 = try g.fcmp("oeq", .f32, y, try g.lit(.f32, 0));
        return g.sel(y0, .f32, try g.lit(.f32, 1), res);
    }

    fn math1(g: *Gen, f: gk.Fn1, t: Ty, x: []const u8) ![]const u8 {
        switch (f) {
            .sqrt => return g.call1(try g.intr("sqrt", t), t, x),
            .floor => return g.call1(try g.intr("floor", t), t, x),
            .ceil => return g.call1(try g.intr("ceil", t), t, x),
            .trunc => return g.call1(try g.intr("trunc", t), t, x),
            .abs => {
                if (t.isFloat()) return g.call1(try g.intr("fabs", t), t, x);
                const r = try g.v();
                try g.w("  {s} = call i64 @llvm.abs.i64(i64 {s}, i1 false)\n", .{ r, x });
                try g.need("declare i64 @llvm.abs.i64(i64, i1)");
                return r;
            },
            else => {},
        }
        // f32 from here (`supported` keeps f64 away).
        return switch (f) {
            .exp => g.expf(x),
            .exp2 => g.approx(.ex2, x),
            .log => g.op2("fmul", .f32, try g.approx(.lg2, x), try g.lit(.f32, std.math.ln2)),
            .log2 => g.approx(.lg2, x),
            .log10 => g.op2("fmul", .f32, try g.approx(.lg2, x), try g.lit(.f32, 0.30102999566398120)),
            .sin => g.approx(.sin, try g.reduce2pi(x)),
            .cos => g.approx(.cos, try g.reduce2pi(x)),
            .tan => blk: {
                const r = try g.reduce2pi(x);
                break :blk g.op2("fdiv", .f32, try g.approx(.sin, r), try g.approx(.cos, r));
            },
            .sinh, .cosh => blk: {
                const e = try g.expf(x);
                const ie = try g.op2("fdiv", .f32, try g.lit(.f32, 1), e);
                const s = try g.op2(if (f == .sinh) "fsub" else "fadd", .f32, e, ie);
                break :blk g.op2("fmul", .f32, s, try g.lit(.f32, 0.5));
            },
            .tanh => blk: {
                // 1 - 2/(e^2x + 1), exact at ±infinity.
                const e2 = try g.expf(try g.op2("fmul", .f32, x, try g.lit(.f32, 2)));
                const d = try g.op2("fadd", .f32, e2, try g.lit(.f32, 1));
                const q = try g.op2("fdiv", .f32, try g.lit(.f32, 2), d);
                break :blk g.op2("fsub", .f32, try g.lit(.f32, 1), q);
            },
            else => unreachable,
        };
    }

    // ── Arrays ────────────────────────────────────────────────────────
    /// The element's pointer: indices (negative ones from the end) by
    /// strides.
    fn elemPtr(g: *Gen, ar: gk.Arr, idx: []const *Expr) ![]const u8 {
        const et = memt(if (ar.shared) g.k.shared[ar.id].ty else g.k.params[ar.id].ty);
        var off: ?[]const u8 = null;
        for (idx, 0..) |ie, d| {
            const ix0 = try g.expr(ie);
            const ext = if (ar.shared) try std.fmt.allocPrint(g.a, "{d}", .{g.k.shared[ar.id].n}) else try std.fmt.allocPrint(g.a, "%a{d}_n{d}", .{ ar.id, d });
            const neg = try g.icmp("slt", .i64, ix0, "0");
            const wrapped = try g.op2("add", .i64, ix0, ext);
            const i = try g.sel(neg, .i64, wrapped, ix0);
            const term = if (ar.shared) i else try g.op2("mul", .i64, i, try std.fmt.allocPrint(g.a, "%a{d}_t{d}", .{ ar.id, d }));
            off = if (off) |o| try g.op2("add", .i64, o, term) else term;
        }
        const p = try g.v();
        if (ar.shared) {
            try g.w("  {s} = getelementptr {s}, {s} @{s}_s{d}, i64 {s}\n", .{ p, et, g.sptr(), g.k.name, ar.id, off.? });
        } else {
            try g.w("  {s} = getelementptr {s}, {s} %a{d}, i64 {s}\n", .{ p, et, g.gptr(), ar.id, off.? });
        }
        return p;
    }
    fn ptrT(g: *Gen, ar: gk.Arr) []const u8 {
        return if (ar.shared) g.sptr() else g.gptr();
    }

    fn special(g: *Gen, which: gk.Special, axis: u2) ![]const u8 {
        const r32 = try g.v();
        switch (g.target) {
            .nvptx => {
                const reg = switch (which) {
                    .tid => "tid",
                    .bid => "ctaid",
                    .bdim => "ntid",
                    .gdim => "nctaid",
                };
                const ax = "xyz"[axis];
                const f = try std.fmt.allocPrint(g.a, "llvm.nvvm.read.ptx.sreg.{s}.{c}", .{ reg, ax });
                try g.w("  {s} = call i32 @{s}()\n", .{ r32, f });
                try g.need(try std.fmt.allocPrint(g.a, "declare i32 @{s}()", .{f}));
            },
            .host => {
                // The simulated driver writes each thread's coordinates
                // into its own copy of `zy_emu_ids`.
                const pp = try g.v();
                try g.w("  {s} = call ptr @llvm.threadlocal.address.p0(ptr @zy_emu_ids)\n", .{pp});
                try g.need("declare ptr @llvm.threadlocal.address.p0(ptr)");
                const ep = try g.v();
                try g.w("  {s} = getelementptr [12 x i32], ptr {s}, i64 0, i64 {d}\n", .{ ep, pp, @as(u32, @intFromEnum(which)) * 3 + axis });
                try g.w("  {s} = load i32, ptr {s}\n", .{ r32, ep });
            },
        }
        const r = try g.v();
        try g.w("  {s} = zext i32 {s} to i64\n", .{ r, r32 });
        return r;
    }

    fn castTo(g: *Gen, x: []const u8, from: Ty, to: Ty) ![]const u8 {
        if (from == to) return x;
        const r = try g.v();
        if (to == .bool) {
            return if (from.isFloat()) g.fcmp("une", from, x, try g.lit(from, 0)) else g.icmp("ne", from, x, "0");
        }
        if (from == .bool) {
            try g.w("  {s} = {s} i1 {s} to {s}\n", .{ r, if (to.isFloat()) "uitofp" else "zext", x, llt(to) });
            return r;
        }
        if (from.isFloat() and to.isFloat()) {
            try g.w("  {s} = {s} {s} {s} to {s}\n", .{ r, if (to == .f64) "fpext" else "fptrunc", llt(from), x, llt(to) });
            return r;
        }
        if (from.isFloat()) {
            // Saturating, NaN to 0 (as on the CPU).
            const f = try std.fmt.allocPrint(g.a, "llvm.fptosi.sat.{s}.{s}", .{ llt(to), if (from == .f32) "f32" else "f64" });
            try g.w("  {s} = call {s} @{s}({s} {s})\n", .{ r, llt(to), f, llt(from), x });
            try g.need(try std.fmt.allocPrint(g.a, "declare {s} @{s}({s})", .{ llt(to), f, llt(from) }));
            return r;
        }
        if (to.isFloat()) {
            try g.w("  {s} = {s} {s} {s} to {s}\n", .{ r, if (from == .u8) "uitofp" else "sitofp", llt(from), x, llt(to) });
            return r;
        }
        const fb = from.bytes();
        const tb = to.bytes();
        if (tb < fb) {
            try g.w("  {s} = trunc {s} {s} to {s}\n", .{ r, llt(from), x, llt(to) });
        } else {
            try g.w("  {s} = {s} {s} {s} to {s}\n", .{ r, if (from == .u8) "zext" else "sext", llt(from), x, llt(to) });
        }
        return r;
    }

    fn ibin(g: *Gen, op: gk.Bin, x: []const u8, y: []const u8) ![]const u8 {
        switch (op) {
            .add => return g.op2("add", .i64, x, y),
            .sub => return g.op2("sub", .i64, x, y),
            .mul => return g.op2("mul", .i64, x, y),
            .band => return g.op2("and", .i64, x, y),
            .bor => return g.op2("or", .i64, x, y),
            .bxor => return g.op2("xor", .i64, x, y),
            .min => return g.call2("llvm.smin.i64", .i64, x, y),
            .max => return g.call2("llvm.smax.i64", .i64, x, y),
            .shl => {
                const bad = try g.icmp("ugt", .i64, y, "63");
                const s = try g.sel(bad, .i64, "0", y);
                return g.sel(bad, .i64, "0", try g.op2("shl", .i64, x, s));
            },
            .shr => {
                const neg = try g.icmp("slt", .i64, y, "0");
                const s = try g.call2("llvm.umin.i64", .i64, y, "63");
                const s2 = try g.sel(neg, .i64, "0", s);
                return g.sel(neg, .i64, "0", try g.op2("ashr", .i64, x, s2));
            },
            .floordiv, .mod => {
                // Python's: rounded down, the remainder with the divisor's
                // sign; by 0 (and the overflowing -1) as on the CPU.
                const bz = try g.icmp("eq", .i64, y, "0");
                const bm1 = try g.icmp("eq", .i64, y, "-1");
                const bad = try g.op2("or", .bool, bz, bm1);
                const d = try g.sel(bad, .i64, "1", y);
                const q0 = try g.op2("sdiv", .i64, x, d);
                const r0 = try g.op2("srem", .i64, x, d);
                const rnz = try g.icmp("ne", .i64, r0, "0");
                const sx = try g.op2("xor", .i64, r0, y);
                const sneg = try g.icmp("slt", .i64, sx, "0");
                const adj = try g.op2("and", .bool, rnz, sneg);
                if (op == .floordiv) {
                    const q1 = try g.op2("sub", .i64, q0, "1");
                    const q = try g.sel(adj, .i64, q1, q0);
                    const negx = try g.op2("sub", .i64, "0", x);
                    const qm = try g.sel(bm1, .i64, negx, q);
                    return g.sel(bz, .i64, "0", qm);
                }
                const r1 = try g.op2("add", .i64, r0, y);
                const r = try g.sel(adj, .i64, r1, r0);
                return g.sel(bad, .i64, "0", r);
            },
            .div, .pow => unreachable,
        }
    }

    fn fbin(g: *Gen, op: gk.Bin, t: Ty, x: []const u8, y: []const u8) ![]const u8 {
        return switch (op) {
            .add => g.op2("fadd", t, x, y),
            .sub => g.op2("fsub", t, x, y),
            .mul => g.op2("fmul", t, x, y),
            .div => g.op2("fdiv", t, x, y),
            .min => g.call2(try g.intr("minnum", t), t, x, y),
            .max => g.call2(try g.intr("maxnum", t), t, x, y),
            .floordiv => g.call1(try g.intr("floor", t), t, try g.op2("fdiv", t, x, y)),
            .mod => blk: {
                const r0 = try g.op2("frem", t, x, y);
                const rnz = try g.fcmp("une", t, r0, try g.lit(t, 0));
                const rn = try g.fcmp("olt", t, r0, try g.lit(t, 0));
                const bn = try g.fcmp("olt", t, y, try g.lit(t, 0));
                const diff = try g.op2("xor", .bool, rn, bn);
                const adj = try g.op2("and", .bool, rnz, diff);
                break :blk g.sel(adj, t, try g.op2("fadd", t, r0, y), r0);
            },
            else => unreachable,
        };
    }

    fn expr(g: *Gen, e: *const Expr) anyerror![]const u8 {
        const t = e.ty;
        switch (e.k) {
            .lit_i => |x| return std.fmt.allocPrint(g.a, "{d}", .{x}),
            .lit_f => |x| return g.lit(t, x),
            .lit_b => |x| return if (x) "true" else "false",
            .param => |i| {
                if (t == .bool) return g.icmp("ne", .i32, try std.fmt.allocPrint(g.a, "%p{d}", .{i}), "0");
                return std.fmt.allocPrint(g.a, "%p{d}", .{i});
            },
            .local => |i| {
                const r = try g.v();
                try g.w("  {s} = load {s}, ptr %l{d}\n", .{ r, llt(t), i });
                return r;
            },
            .special => |s| return g.special(s.which, s.axis),
            .bin => |b| {
                const x = try g.expr(b.a);
                const y = try g.expr(b.b);
                if (t == .bool) return g.op2(switch (b.op) {
                    .band => "and",
                    .bor => "or",
                    else => "xor",
                }, .bool, x, y);
                if (t.isFloat()) {
                    if (b.op == .pow) return g.powf(x, y);
                    return g.fbin(b.op, t, x, y);
                }
                return g.ibin(b.op, x, y);
            },
            .cmp => |c| {
                const x = try g.expr(c.a);
                const y = try g.expr(c.b);
                const ct = c.a.ty;
                if (ct.isFloat()) return g.fcmp(switch (c.op) {
                    .lt => "olt",
                    .le => "ole",
                    .gt => "ogt",
                    .ge => "oge",
                    .eq => "oeq",
                    .ne => "une",
                }, ct, x, y);
                return g.icmp(switch (c.op) {
                    .lt => if (ct == .u8 or ct == .bool) "ult" else "slt",
                    .le => if (ct == .u8 or ct == .bool) "ule" else "sle",
                    .gt => if (ct == .u8 or ct == .bool) "ugt" else "sgt",
                    .ge => if (ct == .u8 or ct == .bool) "uge" else "sge",
                    .eq => "eq",
                    .ne => "ne",
                }, ct, x, y);
            },
            .neg => |x| {
                const s = try g.expr(x);
                if (t.isFloat()) {
                    const r = try g.v();
                    try g.w("  {s} = fneg {s} {s}\n", .{ r, llt(t), s });
                    return r;
                }
                return g.op2("sub", t, "0", s);
            },
            .not => |x| return g.op2("xor", .bool, try g.expr(x), "true"),
            .bnot => |x| return g.op2("xor", .i64, try g.expr(x), "-1"),
            .and_, .or_ => |xs| {
                // Short-circuit: the right side only when it decides.
                const is_and = e.k == .and_;
                const x = try g.expr(xs[0]);
                const from = try g.curBlock();
                const rhs = try g.label("sc");
                const done = try g.label("scd");
                if (is_and) try g.w("  br i1 {s}, label %{s}, label %{s}\n", .{ x, rhs, done }) else try g.w("  br i1 {s}, label %{s}, label %{s}\n", .{ x, done, rhs });
                try g.startBlock(rhs);
                g.cur = rhs;
                const y = try g.expr(xs[1]);
                const yb = try g.curBlock();
                try g.w("  br label %{s}\n", .{done});
                try g.startBlock(done);
                g.cur = done;
                const r = try g.v();
                try g.w("  {s} = phi i1 [ {s}, %{s} ], [ {s}, %{s} ]\n", .{ r, if (is_and) "false" else "true", from, y, yb });
                return r;
            },
            .select => |xs| {
                const c = try g.expr(xs[0]);
                const lt = try g.label("st");
                const lf = try g.label("sf");
                const done = try g.label("sd");
                try g.w("  br i1 {s}, label %{s}, label %{s}\n", .{ c, lt, lf });
                try g.startBlock(lt);
                g.cur = lt;
                const x = try g.expr(xs[1]);
                const xb = try g.curBlock();
                try g.w("  br label %{s}\n", .{done});
                try g.startBlock(lf);
                g.cur = lf;
                const y = try g.expr(xs[2]);
                const yb = try g.curBlock();
                try g.w("  br label %{s}\n", .{done});
                try g.startBlock(done);
                g.cur = done;
                const r = try g.v();
                try g.w("  {s} = phi {s} [ {s}, %{s} ], [ {s}, %{s} ]\n", .{ r, llt(t), x, xb, y, yb });
                return r;
            },
            .call1 => |c| return g.math1(c.f, t, try g.expr(c.a)),
            .call2 => |c| {
                const x = try g.expr(c.a);
                const y = try g.expr(c.b);
                return switch (c.f) {
                    .pow => g.powf(x, y),
                    .hypot => g.call1(try g.intr("sqrt", t), t, try g.op2("fadd", t, try g.op2("fmul", t, x, x), try g.op2("fmul", t, y, y))),
                    .fmod => g.op2("frem", t, x, y),
                    .copysign => g.call2(try g.intr("copysign", t), t, x, y),
                    .atan2 => unreachable,
                };
            },
            .cast => |x| return g.castTo(try g.expr(x), x.ty, t),
            .load => |l| {
                const p = try g.elemPtr(l.arr, l.idx);
                const r = try g.v();
                const mt = memt(t);
                try g.w("  {s} = load {s}, {s} {s}\n", .{ r, mt, g.ptrT(l.arr), p });
                if (t == .bool) return g.icmp("ne", .u8, r, "0");
                return r;
            },
            .shape => |s| {
                if (s.arr.shared) return std.fmt.allocPrint(g.a, "{d}", .{g.k.shared[s.arr.id].n});
                return std.fmt.allocPrint(g.a, "%a{d}_n{d}", .{ s.arr.id, s.axis });
            },
            .atomic => |at| {
                const p = try g.elemPtr(at.arr, at.idx);
                const val = try g.expr(at.val);
                const fl = t.isFloat();
                const op = switch (at.op) {
                    .add => if (fl) "fadd" else "add",
                    .sub => if (fl) "fsub" else "sub",
                    .min => if (fl) "fmin" else "min",
                    .max => if (fl) "fmax" else "max",
                    .exchange => "xchg",
                };
                const r = try g.v();
                try g.w("  {s} = atomicrmw {s} {s} {s}, {s} {s} monotonic\n", .{ r, op, g.ptrT(at.arr), p, llt(t), val });
                return r;
            },
        }
    }

    fn curBlock(g: *Gen) ![]const u8 {
        return g.cur;
    }

    fn stmts(g: *Gen, ss: []const Stmt) anyerror!void {
        for (ss) |s| try g.stmt(s);
    }

    fn begin(g: *Gen, l: []const u8) !void {
        try g.startBlock(l);
        g.cur = l;
    }

    fn stmt(g: *Gen, s: Stmt) anyerror!void {
        switch (s) {
            .set => |x| {
                const val = try g.expr(x.val);
                try g.w("  store {s} {s}, ptr %l{d}\n", .{ llt(g.k.locals[x.local].ty), val, x.local });
            },
            .store => |x| {
                const et = if (x.arr.shared) g.k.shared[x.arr.id].ty else g.k.params[x.arr.id].ty;
                var val = try g.expr(x.val);
                const p = try g.elemPtr(x.arr, x.idx);
                if (et == .bool) {
                    const r = try g.v();
                    try g.w("  {s} = zext i1 {s} to i8\n", .{ r, val });
                    val = r;
                }
                try g.w("  store {s} {s}, {s} {s}\n", .{ memt(et), val, g.ptrT(x.arr), p });
            },
            .if_ => |x| {
                const c = try g.expr(x.cond);
                const lt = try g.label("then");
                const le = try g.label("else");
                const done = try g.label("endif");
                try g.w("  br i1 {s}, label %{s}, label %{s}\n", .{ c, lt, if (x.els.len > 0) le else done });
                try g.begin(lt);
                try g.stmts(x.then);
                try g.w("  br label %{s}\n", .{done});
                if (x.els.len > 0) {
                    try g.begin(le);
                    try g.stmts(x.els);
                    try g.w("  br label %{s}\n", .{done});
                }
                try g.begin(done);
            },
            .range => |x| {
                const start = try g.expr(x.start);
                const stop = try g.expr(x.stop);
                const step = try g.expr(x.step);
                g.tmp += 1;
                const it = try std.fmt.allocPrint(g.a, "%it{d}", .{g.tmp});
                // In the entry block: a loop inside a loop does not grow
                // the stack.
                try g.allocs.print(g.a, "  {s} = alloca i64\n", .{it});
                try g.w("  store i64 {s}, ptr {s}\n", .{ start, it });
                const lc = try g.label("rcond");
                const lb = try g.label("rbody");
                const li = try g.label("rinc");
                const lx = try g.label("rend");
                try g.w("  br label %{s}\n", .{lc});
                try g.begin(lc);
                const cur = try g.v();
                try g.w("  {s} = load i64, ptr {s}\n", .{ cur, it });
                const up = try g.icmp("sgt", .i64, step, "0");
                const c1 = try g.icmp("slt", .i64, cur, stop);
                const c2 = try g.icmp("sgt", .i64, cur, stop);
                const c = try g.sel(up, .bool, c1, c2);
                try g.w("  br i1 {s}, label %{s}, label %{s}\n", .{ c, lb, lx });
                try g.begin(lb);
                try g.w("  store i64 {s}, ptr %l{d}\n", .{ cur, x.local });
                try g.loops.append(g.a, .{ .brk = lx, .cont = li });
                try g.stmts(x.body);
                _ = g.loops.pop();
                try g.w("  br label %{s}\n", .{li});
                try g.begin(li);
                const c3 = try g.v();
                try g.w("  {s} = load i64, ptr {s}\n", .{ c3, it });
                const nx = try g.op2("add", .i64, c3, step);
                try g.w("  store i64 {s}, ptr {s}\n", .{ nx, it });
                try g.w("  br label %{s}\n", .{lc});
                try g.begin(lx);
            },
            .while_ => |x| {
                const lc = try g.label("wcond");
                const lb = try g.label("wbody");
                const lx = try g.label("wend");
                try g.w("  br label %{s}\n", .{lc});
                try g.begin(lc);
                const c = try g.expr(x.cond);
                try g.w("  br i1 {s}, label %{s}, label %{s}\n", .{ c, lb, lx });
                try g.begin(lb);
                try g.loops.append(g.a, .{ .brk = lx, .cont = lc });
                try g.stmts(x.body);
                _ = g.loops.pop();
                try g.w("  br label %{s}\n", .{lc});
                try g.begin(lx);
            },
            .brk => {
                try g.w("  br label %{s}\n", .{g.loops.items[g.loops.items.len - 1].brk});
                try g.begin(try g.label("dead"));
            },
            .cont => {
                try g.w("  br label %{s}\n", .{g.loops.items[g.loops.items.len - 1].cont});
                try g.begin(try g.label("dead"));
            },
            .ret => {
                try g.w("  ret void\n", .{});
                try g.begin(try g.label("dead"));
            },
            .sync => switch (g.target) {
                .nvptx => {
                    try g.w("  call void @llvm.nvvm.barrier0()\n", .{});
                    try g.need("declare void @llvm.nvvm.barrier0()");
                },
                .host => {
                    const f = try g.v();
                    try g.w("  {s} = load ptr, ptr @zy_emu_sync_fn\n", .{f});
                    try g.w("  call void {s}()\n", .{f});
                },
            },
            .eval => |x| _ = try g.expr(x),
        }
    }
};

/// What the CPU variant of the module needs once: each thread's coordinates
/// and the block's barrier, given by the simulated driver.
pub const host_globals =
    \\@zy_emu_ids = thread_local global [12 x i32] zeroinitializer
    \\@zy_emu_sync_fn = global ptr null
    \\
;

/// The kernel's function (and its block memory), its declarations into
/// `decls`.
pub fn emitKernel(a: std.mem.Allocator, k: *const Kernel, target: Target, decls: *std.StringHashMapUnmanaged(void)) ![]const u8 {
    var g = Gen{ .a = a, .k = k, .target = target, .decls = decls };
    for (k.shared, 0..) |s, i| {
        if (target == .nvptx) {
            try g.w("@{s}_s{d} = internal addrspace(3) global [{d} x {s}] undef, align 16\n", .{ k.name, i, s.n, memt(s.ty) });
        } else {
            try g.w("@{s}_s{d} = internal global [{d} x {s}] zeroinitializer, align 16\n", .{ k.name, i, s.n, memt(s.ty) });
        }
    }
    try g.w("define void @{s}(", .{k.name});
    for (k.params, 0..) |p, i| {
        if (i > 0) try g.w(", ", .{});
        if (p.ndim > 0) {
            try g.w("{s} %a{d}", .{ g.gptr(), i });
            for (0..p.ndim) |d| try g.w(", i64 %a{d}_n{d}", .{ i, d });
            for (0..p.ndim) |d| try g.w(", i64 %a{d}_t{d}", .{ i, d });
        } else {
            try g.w("{s} %p{d}", .{ if (p.ty == .bool) "i32" else llt(p.ty), i });
        }
    }
    try g.w(") {{\nentry:\n", .{});
    for (k.locals, 0..) |l, i| try g.w("  %l{d} = alloca {s}\n", .{ i, llt(l.ty) });
    const head = g.out.items.len;
    try g.stmts(k.body);
    try g.w("  ret void\n}}\n\n", .{});
    try g.out.insertSlice(a, head, g.allocs.items);
    // The simulated driver calls every kernel the same way: one pointer to
    // the parameters, each a pointer to its value (like `cuLaunchKernel`).
    if (target == .host) {
        try g.w("define void @{s}_emu(ptr %ps) {{\nentry:\n", .{k.name});
        var args = std.ArrayListUnmanaged(u8).empty;
        var j: usize = 0;
        for (k.params, 0..) |pa, i| {
            const n_vals: usize = if (pa.ndim > 0) 1 + 2 * @as(usize, pa.ndim) else 1;
            for (0..n_vals) |x| {
                const ty: []const u8 = if (pa.ndim > 0) (if (x == 0) "ptr" else "i64") else if (pa.ty == .bool) "i32" else llt(pa.ty);
                try g.w("  %q{d} = getelementptr ptr, ptr %ps, i64 {d}\n  %r{d} = load ptr, ptr %q{d}\n  %x{d} = load {s}, ptr %r{d}\n", .{ j, j, j, j, j, ty, j });
                try args.print(a, "{s}{s} %x{d}", .{ if (j > 0) ", " else "", ty, j });
                j += 1;
            }
            _ = i;
        }
        try g.w("  call void @{s}({s})\n  ret void\n}}\n\n", .{ k.name, args.items });
    }
    return g.out.items;
}
