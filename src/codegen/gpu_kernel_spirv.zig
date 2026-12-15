//! Hand-written kernels (gpu_kernel.zig) as SPIR-V, for Vulkan: our own
//! emitter, like the one of the array kernels (spirv.zig), with structured
//! control flow for `if`/loops/`break`/`continue`.
//!
//! - Arrays are GPU addresses (`bufferDeviceAddress`) of the program's own
//!   memory (imported, rt_gpu.zig): nothing is copied.
//! - Every parameter is a push constant in an 8-byte slot, in order: per
//!   array its address, shape[0..ndim] and strides[0..ndim] (i64); per
//!   scalar an i64, a float (low half), a double or an i32 for a bool.
//! - The block's shape is a specialization constant (ids 0, 1, 2): one
//!   pipeline per kernel and block shape (rt_gpu.zig).
//!
//! Vulkan has no portable byte storage, 64-bit atomics or float64
//! transcendental functions, and no float atomics on block memory: a kernel
//! that needs one is not compiled for Vulkan (`supported`) and runs on
//! another backend or on the CPU.

const std = @import("std");
const gk = @import("gpu_kernel.zig");
const Ty = gk.Ty;
const Expr = gk.Expr;
const Stmt = gk.Stmt;
const Kernel = gk.Kernel;

/// The most push-constant bytes every Vulkan device has.
pub const max_push: u32 = 128;

pub fn pushSize(k: *const Kernel) u32 {
    var n: u32 = 0;
    for (k.params) |p| n += if (p.ndim > 0) 8 * (1 + 2 * @as(u32, p.ndim)) else 8;
    return n;
}

pub fn supported(k: *const Kernel) bool {
    if (pushSize(k) > max_push) return false;
    for (k.params) |p| if (p.ty == .u8 or (p.ndim > 0 and p.ty == .bool)) return false;
    for (k.shared) |s| if (s.ty == .u8 or s.ty == .bool) return false;
    return blockOk(k, k.body);
}
fn blockOk(k: *const Kernel, ss: []const Stmt) bool {
    for (ss) |s| if (!stmtOk(k, s)) return false;
    return true;
}
fn stmtOk(k: *const Kernel, s: Stmt) bool {
    return switch (s) {
        .set => |x| exprOk(k, x.val),
        .store => |x| exprOk(k, x.val) and allOk(k, x.idx),
        .if_ => |x| exprOk(k, x.cond) and blockOk(k, x.then) and blockOk(k, x.els),
        .range => |x| exprOk(k, x.start) and exprOk(k, x.stop) and exprOk(k, x.step) and blockOk(k, x.body),
        .while_ => |x| exprOk(k, x.cond) and blockOk(k, x.body),
        .eval => |x| exprOk(k, x),
        else => true,
    };
}
fn allOk(k: *const Kernel, es: []const *Expr) bool {
    for (es) |e| if (!exprOk(k, e)) return false;
    return true;
}
fn exprOk(k: *const Kernel, e: *const Expr) bool {
    if (e.ty == .u8) return false;
    return switch (e.k) {
        .lit_i, .lit_f, .lit_b, .param, .local, .special, .shape => true,
        .bin => |b| (b.op != .pow or e.ty == .f32) and exprOk(k, b.a) and exprOk(k, b.b),
        .cmp => |c| exprOk(k, c.a) and exprOk(k, c.b),
        .neg, .not, .bnot, .cast => |x| exprOk(k, x),
        .and_, .or_ => |xs| exprOk(k, xs[0]) and exprOk(k, xs[1]),
        .select => |xs| exprOk(k, xs[0]) and exprOk(k, xs[1]) and exprOk(k, xs[2]),
        .call1 => |c| exprOk(k, c.a) and switch (c.f) {
            .sqrt, .floor, .ceil, .trunc, .abs => true,
            else => c.a.ty == .f32,
        },
        .call2 => |c| exprOk(k, c.a) and exprOk(k, c.b) and switch (c.f) {
            .fmod, .copysign, .hypot => true,
            .pow, .atan2 => c.a.ty == .f32,
        },
        .load => |l| allOk(k, l.idx),
        .atomic => |at| allOk(k, at.idx) and exprOk(k, at.val) and (e.ty == .i32 or (e.ty == .f32 and !at.arr.shared)),
    };
}

const Op = struct {
    const Extension = 10;
    const ExtInstImport = 11;
    const ExtInst = 12;
    const MemoryModel = 14;
    const EntryPoint = 15;
    const ExecutionMode = 16;
    const Capability = 17;
    const TypeVoid = 19;
    const TypeBool = 20;
    const TypeInt = 21;
    const TypeFloat = 22;
    const TypeVector = 23;
    const TypeArray = 28;
    const TypeStruct = 30;
    const TypePointer = 32;
    const TypeFunction = 33;
    const ConstantTrue = 41;
    const ConstantFalse = 42;
    const Constant = 43;
    const SpecConstant = 50;
    const SpecConstantComposite = 51;
    const Function = 54;
    const FunctionEnd = 56;
    const Variable = 59;
    const Load = 61;
    const Store = 62;
    const AccessChain = 65;
    const PtrAccessChain = 67;
    const Decorate = 71;
    const MemberDecorate = 72;
    const CompositeExtract = 81;
    const ConvertFToS = 110;
    const ConvertSToF = 111;
    const SConvert = 114;
    const FConvert = 115;
    const ConvertUToPtr = 120;
    const Bitcast = 124;
    const SNegate = 126;
    const FNegate = 127;
    const IAdd = 128;
    const FAdd = 129;
    const ISub = 130;
    const FSub = 131;
    const IMul = 132;
    const FMul = 133;
    const SDiv = 135;
    const FDiv = 136;
    const SRem = 138;
    const FMod = 141;
    const IsNan = 156;
    const LogicalNotEqual = 165;
    const LogicalOr = 166;
    const LogicalAnd = 167;
    const LogicalNot = 168;
    const Select = 169;
    const IEqual = 170;
    const INotEqual = 171;
    const UGreaterThan = 172;
    const SGreaterThan = 173;
    const SGreaterThanEqual = 175;
    const SLessThan = 177;
    const SLessThanEqual = 179;
    const FOrdEqual = 180;
    const FUnordNotEqual = 183;
    const FOrdLessThan = 184;
    const FOrdGreaterThan = 186;
    const FOrdLessThanEqual = 188;
    const FOrdGreaterThanEqual = 190;
    const ShiftRightArithmetic = 195;
    const ShiftLeftLogical = 196;
    const BitwiseOr = 197;
    const BitwiseXor = 198;
    const BitwiseAnd = 199;
    const Not = 200;
    const ControlBarrier = 224;
    const AtomicExchange = 229;
    const AtomicCompareExchange = 230;
    const AtomicIAdd = 234;
    const AtomicISub = 235;
    const AtomicSMin = 236;
    const AtomicSMax = 238;
    const Phi = 245;
    const LoopMerge = 246;
    const SelectionMerge = 247;
    const Label = 248;
    const Branch = 249;
    const BranchConditional = 250;
    const Return = 253;
    const Unreachable = 255;
};

const Glsl = struct {
    const Trunc = 3;
    const FAbs = 4;
    const SAbs = 5;
    const Floor = 8;
    const Ceil = 9;
    const Sin = 13;
    const Cos = 14;
    const Tan = 15;
    const Asin = 16;
    const Acos = 17;
    const Atan = 18;
    const Sinh = 19;
    const Cosh = 20;
    const Tanh = 21;
    const Atan2 = 25;
    const Pow = 26;
    const Exp = 27;
    const Log = 28;
    const Exp2 = 29;
    const Log2 = 30;
    const Sqrt = 31;
    const FMin = 37;
    const SMin = 39;
    const FMax = 40;
    const SMax = 42;
};

const SC = struct {
    const Input = 1;
    const Workgroup = 4;
    const Function = 7;
    const PushConstant = 9;
    const PSB = 5349;
};

const Sec = std.ArrayListUnmanaged(u32);

const Gen = struct {
    a: std.mem.Allocator,
    k: *const Kernel,
    next: u32 = 1,
    caps: Sec = .empty,
    exts: Sec = .empty,
    imports: Sec = .empty,
    model: Sec = .empty,
    entry: Sec = .empty,
    modes: Sec = .empty,
    decos: Sec = .empty,
    types: Sec = .empty,
    vars: Sec = .empty,
    code: Sec = .empty,
    glsl: u32 = 0,
    t_void: u32 = 0,
    t_bool: u32 = 0,
    t_u32: u32 = 0,
    t_i32: u32 = 0,
    t_i64: u32 = 0,
    t_u64: u32 = 0,
    t_f32: u32 = 0,
    t_f64: u32 = 0,
    t_v3u: u32 = 0,
    v_lid: u32 = 0,
    v_wid: u32 = 0,
    v_nwg: u32 = 0,
    v_pc: u32 = 0,
    c_wgsize: u32 = 0,
    ptrs: std.AutoHashMapUnmanaged([2]u32, u32) = .empty,
    consts: std.AutoHashMapUnmanaged([3]u32, u32) = .empty,
    /// The push-constant member of each value: per param, its first.
    pc_first: []u32 = &.{},
    /// Each push-constant member's type.
    pc_types: std.ArrayListUnmanaged(u32) = .empty,
    locals: []u32 = &.{},
    shared: []u32 = &.{},
    shared_arr_t: []u32 = &.{},
    cur: u32 = 0,
    loops: std.ArrayListUnmanaged(struct { brk: u32, cont: u32 }) = .empty,

    fn id(g: *Gen) u32 {
        const r = g.next;
        g.next += 1;
        return r;
    }
    fn op(g: *Gen, sec: *Sec, code: u16, operands: []const u32) !void {
        try sec.append(g.a, (@as(u32, @intCast(operands.len + 1)) << 16) | code);
        try sec.appendSlice(g.a, operands);
    }
    fn strWords(g: *Gen, s: []const u8) ![]u32 {
        const n = s.len / 4 + 1;
        const w = try g.a.alloc(u32, n);
        @memset(w, 0);
        @memcpy(std.mem.sliceAsBytes(w)[0..s.len], s);
        return w;
    }

    fn ty(g: *Gen, t: Ty) u32 {
        return switch (t) {
            .bool => g.t_bool,
            .i32 => g.t_i32,
            .i64 => g.t_i64,
            .f32 => g.t_f32,
            .f64 => g.t_f64,
            .u8 => unreachable,
        };
    }
    fn ptr(g: *Gen, sc: u32, pointee: u32, stride: u32) !u32 {
        if (g.ptrs.get(.{ sc, pointee })) |p| return p;
        const p = g.id();
        try g.op(&g.types, Op.TypePointer, &.{ p, sc, pointee });
        if (stride > 0) try g.op(&g.decos, Op.Decorate, &.{ p, 6, stride }); // ArrayStride
        try g.ptrs.put(g.a, .{ sc, pointee }, p);
        return p;
    }
    fn constU32(g: *Gen, t: u32, v: u32) !u32 {
        if (g.consts.get(.{ t, v, 0 })) |c| return c;
        const c = g.id();
        try g.op(&g.types, Op.Constant, &.{ t, c, v });
        try g.consts.put(g.a, .{ t, v, 0 }, c);
        return c;
    }
    fn const64(g: *Gen, t: u32, v: u64) !u32 {
        const lo: u32 = @truncate(v);
        const hi: u32 = @truncate(v >> 32);
        if (g.consts.get(.{ t, lo, hi | 0x80000000 })) |c| if (g.consts.get(.{ t, lo, hi }) == null or true) return c;
        const c = g.id();
        try g.op(&g.types, Op.Constant, &.{ t, c, lo, hi });
        try g.consts.put(g.a, .{ t, lo, hi | 0x80000000 }, c);
        return c;
    }
    fn constOf(g: *Gen, t: Ty, x: f64) !u32 {
        return switch (t) {
            .bool => g.boolConst(x != 0),
            .i32 => g.constU32(g.t_i32, @bitCast(@as(i32, @intFromFloat(x)))),
            .i64 => g.const64(g.t_i64, @bitCast(@as(i64, @intFromFloat(x)))),
            .f32 => g.constU32(g.t_f32, @bitCast(@as(f32, @floatCast(x)))),
            .f64 => g.const64(g.t_f64, @bitCast(x)),
            .u8 => unreachable,
        };
    }
    fn i64c(g: *Gen, v: i64) !u32 {
        return g.const64(g.t_i64, @bitCast(v));
    }
    fn boolConst(g: *Gen, v: bool) !u32 {
        const key = [3]u32{ g.t_bool, @intFromBool(v), 0 };
        if (g.consts.get(key)) |c| return c;
        const c = g.id();
        try g.op(&g.types, if (v) Op.ConstantTrue else Op.ConstantFalse, &.{ g.t_bool, c });
        try g.consts.put(g.a, key, c);
        return c;
    }

    fn un(g: *Gen, code: u16, t: u32, x: u32) !u32 {
        const r = g.id();
        try g.op(&g.code, code, &.{ t, r, x });
        return r;
    }
    fn bin(g: *Gen, code: u16, t: u32, x: u32, y: u32) !u32 {
        const r = g.id();
        try g.op(&g.code, code, &.{ t, r, x, y });
        return r;
    }
    fn ext1(g: *Gen, inst: u32, t: u32, x: u32) !u32 {
        const r = g.id();
        try g.op(&g.code, Op.ExtInst, &.{ t, r, g.glsl, inst, x });
        return r;
    }
    fn ext2(g: *Gen, inst: u32, t: u32, x: u32, y: u32) !u32 {
        const r = g.id();
        try g.op(&g.code, Op.ExtInst, &.{ t, r, g.glsl, inst, x, y });
        return r;
    }
    fn sel(g: *Gen, t: u32, c: u32, x: u32, y: u32) !u32 {
        const r = g.id();
        try g.op(&g.code, Op.Select, &.{ t, r, c, x, y });
        return r;
    }
    fn label(g: *Gen, l: u32) !void {
        try g.op(&g.code, Op.Label, &.{l});
        g.cur = l;
    }

    // ── Values ────────────────────────────────────────────────────────
    fn pcLoad(g: *Gen, member: u32) !u32 {
        const t = g.pc_types.items[member];
        const p = g.id();
        try g.op(&g.code, Op.AccessChain, &.{ try g.ptr(SC.PushConstant, t, 0), p, g.v_pc, try g.constU32(g.t_u32, member) });
        const v = g.id();
        try g.op(&g.code, Op.Load, &.{ t, v, p });
        return v;
    }
    fn special(g: *Gen, which: gk.Special, axis: u2) !u32 {
        const v3 = switch (which) {
            .tid, .bid, .gdim => blk: {
                const v = g.id();
                try g.op(&g.code, Op.Load, &.{ g.t_v3u, v, switch (which) {
                    .tid => g.v_lid,
                    .bid => g.v_wid,
                    else => g.v_nwg,
                } });
                break :blk v;
            },
            .bdim => g.c_wgsize,
        };
        const c = g.id();
        try g.op(&g.code, Op.CompositeExtract, &.{ g.t_u32, c, v3, axis });
        // u32 to i64: zero-extended (an unsigned convert).
        const r = g.id();
        try g.op(&g.code, 113, &.{ g.t_u64, r, c }); // OpUConvert
        return g.un(Op.Bitcast, g.t_i64, r);
    }

    /// The element's pointer: indices (negative ones from the end) by
    /// strides.
    fn elemPtr(g: *Gen, ar: gk.Arr, idx: []const *Expr) !u32 {
        if (ar.shared) {
            const s = g.k.shared[ar.id];
            const ix0 = try g.expr(idx[0]);
            const neg = try g.bin(Op.SLessThan, g.t_bool, ix0, try g.i64c(0));
            const i = try g.sel(g.t_i64, neg, try g.bin(Op.IAdd, g.t_i64, ix0, try g.i64c(s.n)), ix0);
            const p = g.id();
            try g.op(&g.code, Op.AccessChain, &.{ try g.ptr(SC.Workgroup, g.ty(s.ty), 0), p, g.shared[ar.id], i });
            return p;
        }
        const pa = g.k.params[ar.id];
        const first = g.pc_first[ar.id];
        var off: ?u32 = null;
        for (idx, 0..) |ie, d| {
            const ix0 = try g.expr(ie);
            const n = try g.pcLoad(first + 1 + @as(u32, @intCast(d)));
            const st = try g.pcLoad(first + 1 + pa.ndim + @as(u32, @intCast(d)));
            const neg = try g.bin(Op.SLessThan, g.t_bool, ix0, try g.i64c(0));
            const i = try g.sel(g.t_i64, neg, try g.bin(Op.IAdd, g.t_i64, ix0, n), ix0);
            const term = try g.bin(Op.IMul, g.t_i64, i, st);
            off = if (off) |o| try g.bin(Op.IAdd, g.t_i64, o, term) else term;
        }
        const et = g.ty(pa.ty);
        const pt = try g.ptr(SC.PSB, et, pa.ty.bytes());
        const addr = try g.pcLoad(first);
        const p0 = try g.un(Op.ConvertUToPtr, pt, addr);
        const p = g.id();
        try g.op(&g.code, Op.PtrAccessChain, &.{ pt, p, p0, off.? });
        return p;
    }
    fn loadAt(g: *Gen, ar: gk.Arr, p: u32, t: Ty) !u32 {
        const v = g.id();
        if (ar.shared) try g.op(&g.code, Op.Load, &.{ g.ty(t), v, p }) else try g.op(&g.code, Op.Load, &.{ g.ty(t), v, p, 2, t.bytes() });
        return v;
    }

    fn castTo(g: *Gen, x: u32, from: Ty, to: Ty) !u32 {
        if (from == to) return x;
        if (to == .bool) {
            if (from.isFloat()) return g.bin(Op.FUnordNotEqual, g.t_bool, x, try g.constOf(from, 0));
            return g.bin(Op.INotEqual, g.t_bool, x, try g.constOf(from, 0));
        }
        if (from == .bool) return g.sel(g.ty(to), x, try g.constOf(to, 1), try g.constOf(to, 0));
        if (from.isFloat() and to.isFloat()) return g.un(Op.FConvert, g.ty(to), x);
        if (from.isFloat()) {
            // Saturating, NaN to 0 (as on the CPU).
            const lo: f64 = if (to == .i64) -9223372036854775808.0 else -2147483648.0;
            const hi: f64 = if (to == .i64) 9223372036854775807.0 else 2147483647.0;
            const ft = g.ty(from);
            const below = try g.bin(Op.FOrdLessThanEqual, g.t_bool, x, try g.constOf(from, lo));
            const above = try g.bin(Op.FOrdGreaterThanEqual, g.t_bool, x, try g.constOf(from, hi));
            const nan = try g.un(Op.IsNan, g.t_bool, x);
            const safe0 = try g.sel(ft, below, try g.constOf(from, 0), x);
            const safe1 = try g.sel(ft, above, try g.constOf(from, 0), safe0);
            const safe = try g.sel(ft, nan, try g.constOf(from, 0), safe1);
            const r0 = try g.un(Op.ConvertFToS, g.ty(to), safe);
            const minv = if (to == .i64) try g.i64c(std.math.minInt(i64)) else try g.constU32(g.t_i32, 0x80000000);
            const maxv = if (to == .i64) try g.i64c(std.math.maxInt(i64)) else try g.constU32(g.t_i32, 0x7FFFFFFF);
            const r1 = try g.sel(g.ty(to), below, minv, r0);
            return g.sel(g.ty(to), above, maxv, r1);
        }
        if (to.isFloat()) return g.un(Op.ConvertSToF, g.ty(to), x);
        return g.un(Op.SConvert, g.ty(to), x);
    }

    fn ibin(g: *Gen, bop: gk.Bin, x: u32, y: u32) !u32 {
        const t = g.t_i64;
        switch (bop) {
            .add => return g.bin(Op.IAdd, t, x, y),
            .sub => return g.bin(Op.ISub, t, x, y),
            .mul => return g.bin(Op.IMul, t, x, y),
            .band => return g.bin(Op.BitwiseAnd, t, x, y),
            .bor => return g.bin(Op.BitwiseOr, t, x, y),
            .bxor => return g.bin(Op.BitwiseXor, t, x, y),
            .min => return g.ext2(Glsl.SMin, t, x, y),
            .max => return g.ext2(Glsl.SMax, t, x, y),
            .shl => {
                const bad = try g.bin(Op.UGreaterThan, g.t_bool, y, try g.i64c(63));
                const s = try g.sel(t, bad, try g.i64c(0), y);
                return g.sel(t, bad, try g.i64c(0), try g.bin(Op.ShiftLeftLogical, t, x, s));
            },
            .shr => {
                const neg = try g.bin(Op.SLessThan, g.t_bool, y, try g.i64c(0));
                const big = try g.bin(Op.SGreaterThan, g.t_bool, y, try g.i64c(63));
                const s0 = try g.sel(t, big, try g.i64c(63), y);
                const s = try g.sel(t, neg, try g.i64c(0), s0);
                return g.sel(t, neg, try g.i64c(0), try g.bin(Op.ShiftRightArithmetic, t, x, s));
            },
            .floordiv, .mod => {
                const bz = try g.bin(Op.IEqual, g.t_bool, y, try g.i64c(0));
                const bm1 = try g.bin(Op.IEqual, g.t_bool, y, try g.i64c(-1));
                const bad = try g.bin(Op.LogicalOr, g.t_bool, bz, bm1);
                const d = try g.sel(t, bad, try g.i64c(1), y);
                const q0 = try g.bin(Op.SDiv, t, x, d);
                const r0 = try g.bin(Op.SRem, t, x, d);
                const rnz = try g.bin(Op.INotEqual, g.t_bool, r0, try g.i64c(0));
                const sx = try g.bin(Op.BitwiseXor, t, r0, y);
                const sneg = try g.bin(Op.SLessThan, g.t_bool, sx, try g.i64c(0));
                const adj = try g.bin(Op.LogicalAnd, g.t_bool, rnz, sneg);
                if (bop == .floordiv) {
                    const q = try g.sel(t, adj, try g.bin(Op.ISub, t, q0, try g.i64c(1)), q0);
                    const qm = try g.sel(t, bm1, try g.un(Op.SNegate, t, x), q);
                    return g.sel(t, bz, try g.i64c(0), qm);
                }
                const r = try g.sel(t, adj, try g.bin(Op.IAdd, t, r0, y), r0);
                return g.sel(t, bad, try g.i64c(0), r);
            },
            .div, .pow => unreachable,
        }
    }

    fn fbin(g: *Gen, bop: gk.Bin, ft: Ty, x: u32, y: u32) !u32 {
        const t = g.ty(ft);
        return switch (bop) {
            .add => g.bin(Op.FAdd, t, x, y),
            .sub => g.bin(Op.FSub, t, x, y),
            .mul => g.bin(Op.FMul, t, x, y),
            .div => g.bin(Op.FDiv, t, x, y),
            .min => g.ext2(Glsl.FMin, t, x, y),
            .max => g.ext2(Glsl.FMax, t, x, y),
            .pow => g.ext2(Glsl.Pow, t, x, y),
            .floordiv => g.ext1(Glsl.Floor, t, try g.bin(Op.FDiv, t, x, y)),
            // OpFMod: the remainder with the divisor's sign, as Python's.
            .mod => g.bin(Op.FMod, t, x, y),
            else => unreachable,
        };
    }

    fn expr(g: *Gen, e: *const Expr) anyerror!u32 {
        const t = g.ty(e.ty);
        switch (e.k) {
            .lit_i => |x| return g.constOf(e.ty, @floatFromInt(x)),
            .lit_f => |x| return switch (e.ty) {
                .f32 => g.constU32(g.t_f32, @bitCast(@as(f32, @floatCast(x)))),
                else => g.const64(g.t_f64, @bitCast(x)),
            },
            .lit_b => |x| return g.boolConst(x),
            .param => |i| {
                const v = try g.pcLoad(g.pc_first[i]);
                if (e.ty == .bool) return g.bin(Op.INotEqual, g.t_bool, v, try g.constU32(g.t_i32, 0));
                return v;
            },
            .local => |i| {
                const v = g.id();
                try g.op(&g.code, Op.Load, &.{ t, v, g.locals[i] });
                return v;
            },
            .special => |s| return g.special(s.which, s.axis),
            .bin => |b| {
                const x = try g.expr(b.a);
                const y = try g.expr(b.b);
                if (e.ty == .bool) return g.bin(switch (b.op) {
                    .band => Op.LogicalAnd,
                    .bor => Op.LogicalOr,
                    else => Op.LogicalNotEqual,
                }, t, x, y);
                if (e.ty.isFloat()) return g.fbin(b.op, e.ty, x, y);
                return g.ibin(b.op, x, y);
            },
            .cmp => |c| {
                const x = try g.expr(c.a);
                const y = try g.expr(c.b);
                const ct = c.a.ty;
                if (ct == .bool) return g.bin(switch (c.op) {
                    .eq => 164, // OpLogicalEqual
                    .ne => Op.LogicalNotEqual,
                    else => blk: {
                        // Ordering bools: as integers.
                        break :blk 0;
                    },
                }, g.t_bool, x, y) catch unreachable;
                if (ct.isFloat()) return g.bin(switch (c.op) {
                    .lt => Op.FOrdLessThan,
                    .le => Op.FOrdLessThanEqual,
                    .gt => Op.FOrdGreaterThan,
                    .ge => Op.FOrdGreaterThanEqual,
                    .eq => Op.FOrdEqual,
                    .ne => Op.FUnordNotEqual,
                }, g.t_bool, x, y);
                return g.bin(switch (c.op) {
                    .lt => Op.SLessThan,
                    .le => Op.SLessThanEqual,
                    .gt => Op.SGreaterThan,
                    .ge => Op.SGreaterThanEqual,
                    .eq => Op.IEqual,
                    .ne => Op.INotEqual,
                }, g.t_bool, x, y);
            },
            .neg => |x| return g.un(if (e.ty.isFloat()) Op.FNegate else Op.SNegate, t, try g.expr(x)),
            .not => |x| return g.un(Op.LogicalNot, t, try g.expr(x)),
            .bnot => |x| return g.un(Op.Not, t, try g.expr(x)),
            .and_, .or_ => |xs| {
                // The right side only when it decides.
                const is_and = e.k == .and_;
                const x = try g.expr(xs[0]);
                const from = g.cur;
                const l_rhs = g.id();
                const l_done = g.id();
                try g.op(&g.code, Op.SelectionMerge, &.{ l_done, 0 });
                if (is_and) try g.op(&g.code, Op.BranchConditional, &.{ x, l_rhs, l_done }) else try g.op(&g.code, Op.BranchConditional, &.{ x, l_done, l_rhs });
                try g.label(l_rhs);
                const y = try g.expr(xs[1]);
                const yb = g.cur;
                try g.op(&g.code, Op.Branch, &.{l_done});
                try g.label(l_done);
                const r = g.id();
                try g.op(&g.code, Op.Phi, &.{ g.t_bool, r, try g.boolConst(!is_and), from, y, yb });
                return r;
            },
            .select => |xs| {
                const c = try g.expr(xs[0]);
                const lt = g.id();
                const lf = g.id();
                const ld = g.id();
                try g.op(&g.code, Op.SelectionMerge, &.{ ld, 0 });
                try g.op(&g.code, Op.BranchConditional, &.{ c, lt, lf });
                try g.label(lt);
                const x = try g.expr(xs[1]);
                const xb = g.cur;
                try g.op(&g.code, Op.Branch, &.{ld});
                try g.label(lf);
                const y = try g.expr(xs[2]);
                const yb = g.cur;
                try g.op(&g.code, Op.Branch, &.{ld});
                try g.label(ld);
                const r = g.id();
                try g.op(&g.code, Op.Phi, &.{ t, r, x, xb, y, yb });
                return r;
            },
            .call1 => |c| {
                const x = try g.expr(c.a);
                if (c.f == .abs) return g.ext1(if (e.ty.isFloat()) Glsl.FAbs else Glsl.SAbs, t, x);
                return g.ext1(switch (c.f) {
                    .sqrt => Glsl.Sqrt,
                    .floor => Glsl.Floor,
                    .ceil => Glsl.Ceil,
                    .trunc => Glsl.Trunc,
                    .exp => Glsl.Exp,
                    .exp2 => Glsl.Exp2,
                    .log => Glsl.Log,
                    .log2 => Glsl.Log2,
                    .log10 => {
                        const l2 = try g.ext1(Glsl.Log2, t, x);
                        return g.bin(Op.FMul, t, l2, try g.constOf(e.ty, 0.30102999566398120));
                    },
                    .sin => Glsl.Sin,
                    .cos => Glsl.Cos,
                    .tan => Glsl.Tan,
                    .asin => Glsl.Asin,
                    .acos => Glsl.Acos,
                    .atan => Glsl.Atan,
                    .sinh => Glsl.Sinh,
                    .cosh => Glsl.Cosh,
                    .tanh => Glsl.Tanh,
                    .abs => unreachable,
                }, t, x);
            },
            .call2 => |c| {
                const x = try g.expr(c.a);
                const y = try g.expr(c.b);
                return switch (c.f) {
                    .pow => g.ext2(Glsl.Pow, t, x, y),
                    .atan2 => g.ext2(Glsl.Atan2, t, x, y),
                    .hypot => g.ext1(Glsl.Sqrt, t, try g.bin(Op.FAdd, t, try g.bin(Op.FMul, t, x, x), try g.bin(Op.FMul, t, y, y))),
                    // C's fmod: the dividend's sign (x - y·trunc(x/y)).
                    .fmod => blk: {
                        const q = try g.ext1(Glsl.Trunc, t, try g.bin(Op.FDiv, t, x, y));
                        break :blk g.bin(Op.FSub, t, x, try g.bin(Op.FMul, t, y, q));
                    },
                    .copysign => blk: {
                        const ax = try g.ext1(Glsl.FAbs, t, x);
                        // y's sign bit, -0.0 included.
                        const it = if (e.ty == .f32) g.t_u32 else g.t_u64;
                        const yb = try g.un(Op.Bitcast, it, y);
                        const sign = if (e.ty == .f32) try g.constU32(g.t_u32, 0x80000000) else try g.const64(g.t_u64, 0x8000000000000000);
                        const sb = try g.bin(Op.BitwiseAnd, it, yb, sign);
                        const ab = try g.un(Op.Bitcast, it, ax);
                        break :blk g.un(Op.Bitcast, t, try g.bin(Op.BitwiseOr, it, ab, sb));
                    },
                };
            },
            .cast => |x| return g.castTo(try g.expr(x), x.ty, e.ty),
            .load => |l| {
                const p = try g.elemPtr(l.arr, l.idx);
                return g.loadAt(l.arr, p, e.ty);
            },
            .shape => |s| {
                if (s.arr.shared) return g.i64c(g.k.shared[s.arr.id].n);
                return g.pcLoad(g.pc_first[s.arr.id] + 1 + s.axis);
            },
            .atomic => |at| {
                const p = try g.elemPtr(at.arr, at.idx);
                const v = try g.expr(at.val);
                const scope = try g.constU32(g.t_u32, if (at.arr.shared) 2 else 1); // Workgroup / Device
                const sem = try g.constU32(g.t_u32, 0); // relaxed
                if (e.ty == .i32) {
                    const r = g.id();
                    try g.op(&g.code, switch (at.op) {
                        .add => Op.AtomicIAdd,
                        .sub => Op.AtomicISub,
                        .min => Op.AtomicSMin,
                        .max => Op.AtomicSMax,
                        .exchange => Op.AtomicExchange,
                    }, &.{ t, r, p, scope, sem, v });
                    return r;
                }
                // float32 in device memory: compare-and-swap on its bits.
                const pu = try g.un(Op.Bitcast, try g.ptr(SC.PSB, g.t_u32, 4), p);
                const l_head = g.id();
                const l_body = g.id();
                const l_cont = g.id();
                const l_done = g.id();
                const before = g.cur;
                const old0 = g.id();
                try g.op(&g.code, 227, &.{ g.t_u32, old0, pu, scope, sem }); // OpAtomicLoad
                try g.op(&g.code, Op.Branch, &.{l_head});
                try g.label(l_head);
                const seen = g.id();
                const next_seen = g.id();
                try g.op(&g.code, Op.Phi, &.{ g.t_u32, seen, old0, before, next_seen, l_cont });
                try g.op(&g.code, Op.LoopMerge, &.{ l_done, l_cont, 0 });
                try g.op(&g.code, Op.Branch, &.{l_body});
                try g.label(l_body);
                const cur = try g.un(Op.Bitcast, g.t_f32, seen);
                const nv = switch (at.op) {
                    .add => try g.bin(Op.FAdd, g.t_f32, cur, v),
                    .sub => try g.bin(Op.FSub, g.t_f32, cur, v),
                    .min => try g.ext2(Glsl.FMin, g.t_f32, cur, v),
                    .max => try g.ext2(Glsl.FMax, g.t_f32, cur, v),
                    .exchange => v,
                };
                const nb = try g.un(Op.Bitcast, g.t_u32, nv);
                try g.op(&g.code, Op.AtomicCompareExchange, &.{ g.t_u32, next_seen, pu, scope, sem, sem, nb, seen });
                try g.op(&g.code, Op.Branch, &.{l_cont});
                try g.label(l_cont);
                const same = try g.bin(Op.IEqual, g.t_bool, next_seen, seen);
                try g.op(&g.code, Op.BranchConditional, &.{ same, l_done, l_head });
                try g.label(l_done);
                return g.un(Op.Bitcast, g.t_f32, seen);
            },
        }
    }

    /// The statements; true when they end in a jump (the rest is never
    /// reached and is not emitted).
    fn stmts(g: *Gen, ss: []const Stmt) anyerror!bool {
        for (ss) |s| if (try g.stmt(s)) return true;
        return false;
    }

    fn stmt(g: *Gen, s: Stmt) anyerror!bool {
        switch (s) {
            .set => |x| {
                const v = try g.expr(x.val);
                try g.op(&g.code, Op.Store, &.{ g.locals[x.local], v });
            },
            .store => |x| {
                const v = try g.expr(x.val);
                const p = try g.elemPtr(x.arr, x.idx);
                if (x.arr.shared) {
                    try g.op(&g.code, Op.Store, &.{ p, v });
                } else try g.op(&g.code, Op.Store, &.{ p, v, 2, g.k.params[x.arr.id].ty.bytes() });
            },
            .if_ => |x| {
                const c = try g.expr(x.cond);
                const lt = g.id();
                const le = g.id();
                const ld = g.id();
                try g.op(&g.code, Op.SelectionMerge, &.{ ld, 0 });
                try g.op(&g.code, Op.BranchConditional, &.{ c, lt, if (x.els.len > 0) le else ld });
                try g.label(lt);
                const t_done = try g.stmts(x.then);
                if (!t_done) try g.op(&g.code, Op.Branch, &.{ld});
                var e_done = false;
                if (x.els.len > 0) {
                    try g.label(le);
                    e_done = try g.stmts(x.els);
                    if (!e_done) try g.op(&g.code, Op.Branch, &.{ld});
                }
                try g.label(ld);
                if (t_done and e_done) {
                    try g.op(&g.code, Op.Unreachable, &.{});
                    return true;
                }
            },
            .range => |x| {
                const start = try g.expr(x.start);
                const stop = try g.expr(x.stop);
                const step = try g.expr(x.step);
                const it_var = g.id();
                try g.op(&g.vars, Op.Variable, &.{ try g.ptr(SC.Function, g.t_i64, 0), it_var, SC.Function });
                try g.op(&g.code, Op.Store, &.{ it_var, start });
                const up = try g.bin(Op.SGreaterThan, g.t_bool, step, try g.i64c(0));
                const l_head = g.id();
                const l_cond = g.id();
                const l_body = g.id();
                const l_cont = g.id();
                const l_done = g.id();
                try g.op(&g.code, Op.Branch, &.{l_head});
                try g.label(l_head);
                try g.op(&g.code, Op.LoopMerge, &.{ l_done, l_cont, 0 });
                try g.op(&g.code, Op.Branch, &.{l_cond});
                try g.label(l_cond);
                const cur = g.id();
                try g.op(&g.code, Op.Load, &.{ g.t_i64, cur, it_var });
                const c1 = try g.bin(Op.SLessThan, g.t_bool, cur, stop);
                const c2 = try g.bin(Op.SGreaterThan, g.t_bool, cur, stop);
                const c = try g.sel(g.t_bool, up, c1, c2);
                try g.op(&g.code, Op.BranchConditional, &.{ c, l_body, l_done });
                try g.label(l_body);
                try g.op(&g.code, Op.Store, &.{ g.locals[x.local], cur });
                try g.loops.append(g.a, .{ .brk = l_done, .cont = l_cont });
                const done = try g.stmts(x.body);
                _ = g.loops.pop();
                if (!done) try g.op(&g.code, Op.Branch, &.{l_cont});
                try g.label(l_cont);
                const c3 = g.id();
                try g.op(&g.code, Op.Load, &.{ g.t_i64, c3, it_var });
                try g.op(&g.code, Op.Store, &.{ it_var, try g.bin(Op.IAdd, g.t_i64, c3, step) });
                try g.op(&g.code, Op.Branch, &.{l_head});
                try g.label(l_done);
            },
            .while_ => |x| {
                const l_head = g.id();
                const l_cond = g.id();
                const l_body = g.id();
                const l_cont = g.id();
                const l_done = g.id();
                try g.op(&g.code, Op.Branch, &.{l_head});
                try g.label(l_head);
                try g.op(&g.code, Op.LoopMerge, &.{ l_done, l_cont, 0 });
                try g.op(&g.code, Op.Branch, &.{l_cond});
                try g.label(l_cond);
                const c = try g.expr(x.cond);
                try g.op(&g.code, Op.BranchConditional, &.{ c, l_body, l_done });
                try g.label(l_body);
                try g.loops.append(g.a, .{ .brk = l_done, .cont = l_cont });
                const done = try g.stmts(x.body);
                _ = g.loops.pop();
                if (!done) try g.op(&g.code, Op.Branch, &.{l_cont});
                try g.label(l_cont);
                try g.op(&g.code, Op.Branch, &.{l_head});
                try g.label(l_done);
            },
            .brk => {
                try g.op(&g.code, Op.Branch, &.{g.loops.items[g.loops.items.len - 1].brk});
                return true;
            },
            .cont => {
                try g.op(&g.code, Op.Branch, &.{g.loops.items[g.loops.items.len - 1].cont});
                return true;
            },
            .ret => {
                try g.op(&g.code, Op.Return, &.{});
                return true;
            },
            .sync => {
                // Every thread of the block, and the memory of the block and
                // of the device it wrote.
                const wg = try g.constU32(g.t_u32, 2);
                const sem = try g.constU32(g.t_u32, 0x8 | 0x40 | 0x100); // AcquireRelease | Uniform | Workgroup
                try g.op(&g.code, Op.ControlBarrier, &.{ wg, wg, sem });
            },
            .eval => |x| _ = try g.expr(x),
        }
        return false;
    }
};

/// The SPIR-V module (words) of `k`; call only when `supported(k)`.
pub fn emit(a: std.mem.Allocator, k: *const Kernel) ![]u32 {
    var g = Gen{ .a = a, .k = k };
    try g.op(&g.caps, Op.Capability, &.{1}); // Shader
    try g.op(&g.caps, Op.Capability, &.{11}); // Int64
    try g.op(&g.caps, Op.Capability, &.{5347}); // PhysicalStorageBufferAddresses
    var f64_used = k.fty == .f64;
    for (k.params) |p| if (p.ty == .f64) {
        f64_used = true;
    };
    for (k.locals) |l| if (l.ty == .f64) {
        f64_used = true;
    };
    if (f64_used) try g.op(&g.caps, Op.Capability, &.{10}); // Float64
    g.glsl = g.id();
    {
        const w = try g.strWords("GLSL.std.450");
        const ops = try a.alloc(u32, 1 + w.len);
        ops[0] = g.glsl;
        @memcpy(ops[1..], w);
        try g.op(&g.imports, Op.ExtInstImport, ops);
    }
    try g.op(&g.model, Op.MemoryModel, &.{ 5348, 1 }); // PhysicalStorageBuffer64, GLSL450

    g.t_void = g.id();
    try g.op(&g.types, Op.TypeVoid, &.{g.t_void});
    const t_fn = g.id();
    try g.op(&g.types, Op.TypeFunction, &.{ t_fn, g.t_void });
    g.t_bool = g.id();
    try g.op(&g.types, Op.TypeBool, &.{g.t_bool});
    g.t_u32 = g.id();
    try g.op(&g.types, Op.TypeInt, &.{ g.t_u32, 32, 0 });
    g.t_i32 = g.id();
    try g.op(&g.types, Op.TypeInt, &.{ g.t_i32, 32, 1 });
    g.t_u64 = g.id();
    try g.op(&g.types, Op.TypeInt, &.{ g.t_u64, 64, 0 });
    g.t_i64 = g.id();
    try g.op(&g.types, Op.TypeInt, &.{ g.t_i64, 64, 1 });
    g.t_f32 = g.id();
    try g.op(&g.types, Op.TypeFloat, &.{ g.t_f32, 32 });
    if (f64_used) {
        g.t_f64 = g.id();
        try g.op(&g.types, Op.TypeFloat, &.{ g.t_f64, 64 });
    }
    g.t_v3u = g.id();
    try g.op(&g.types, Op.TypeVector, &.{ g.t_v3u, g.t_u32, 3 });

    // The block's shape: specialization constants 0, 1, 2.
    var spec: [3]u32 = undefined;
    for (&spec, 0..) |*sid, i| {
        sid.* = g.id();
        try g.op(&g.types, Op.SpecConstant, &.{ g.t_u32, sid.*, 1 });
        try g.op(&g.decos, Op.Decorate, &.{ sid.*, 1, @intCast(i) }); // SpecId
    }
    g.c_wgsize = g.id();
    try g.op(&g.types, Op.SpecConstantComposite, &.{ g.t_v3u, g.c_wgsize, spec[0], spec[1], spec[2] });
    try g.op(&g.decos, Op.Decorate, &.{ g.c_wgsize, 11, 25 }); // BuiltIn WorkgroupSize

    // Push constants: one 8-byte slot per value.
    g.pc_first = try a.alloc(u32, k.params.len);
    for (k.params, 0..) |p, i| {
        g.pc_first[i] = @intCast(g.pc_types.items.len);
        if (p.ndim > 0) {
            try g.pc_types.append(a, g.t_u64);
            for (0..2 * @as(usize, p.ndim)) |_| try g.pc_types.append(a, g.t_i64);
        } else try g.pc_types.append(a, switch (p.ty) {
            .bool, .i32 => g.t_i32,
            .i64 => g.t_i64,
            .f32 => g.t_f32,
            .f64 => g.t_f64,
            .u8 => unreachable,
        });
    }
    const t_pc = g.id();
    {
        const members = try a.alloc(u32, 1 + g.pc_types.items.len);
        members[0] = t_pc;
        @memcpy(members[1..], g.pc_types.items);
        try g.op(&g.types, Op.TypeStruct, members);
        for (0..g.pc_types.items.len) |i| try g.op(&g.decos, Op.MemberDecorate, &.{ t_pc, @intCast(i), 35, @intCast(8 * i) }); // Offset
        try g.op(&g.decos, Op.Decorate, &.{ t_pc, 2 }); // Block
    }
    var iface = std.ArrayListUnmanaged(u32).empty;
    if (g.pc_types.items.len > 0) {
        g.v_pc = g.id();
        try g.op(&g.types, Op.Variable, &.{ try g.ptr(SC.PushConstant, t_pc, 0), g.v_pc, SC.PushConstant });
        try iface.append(a, g.v_pc);
    }
    const p_in = try g.ptr(SC.Input, g.t_v3u, 0);
    inline for (.{ .{ "v_lid", 27 }, .{ "v_wid", 26 }, .{ "v_nwg", 24 } }) |bi| {
        const v = g.id();
        @field(g, bi[0]) = v;
        try g.op(&g.types, Op.Variable, &.{ p_in, v, SC.Input });
        try g.op(&g.decos, Op.Decorate, &.{ v, 11, bi[1] }); // BuiltIn
        try iface.append(a, v);
    }
    // Block memory.
    g.shared = try a.alloc(u32, k.shared.len);
    for (k.shared, 0..) |s, i| {
        const t_arr = g.id();
        try g.op(&g.types, Op.TypeArray, &.{ t_arr, g.ty(s.ty), try g.constU32(g.t_u32, s.n) });
        g.shared[i] = g.id();
        try g.op(&g.types, Op.Variable, &.{ try g.ptr(SC.Workgroup, t_arr, 0), g.shared[i], SC.Workgroup });
        try iface.append(a, g.shared[i]);
    }
    // The function: its locals first, then the body.
    const f_main = g.id();
    g.locals = try a.alloc(u32, k.locals.len);
    for (k.locals, 0..) |l, i| {
        g.locals[i] = g.id();
        try g.op(&g.vars, Op.Variable, &.{ try g.ptr(SC.Function, g.ty(l.ty), 0), g.locals[i], SC.Function });
    }
    const l_entry = g.id();
    g.cur = l_entry;
    const done = try g.stmts(k.body);
    if (!done) try g.op(&g.code, Op.Return, &.{});

    {
        const w = try g.strWords("main");
        const ops = try a.alloc(u32, 2 + w.len + iface.items.len);
        ops[0] = 5; // GLCompute
        ops[1] = f_main;
        @memcpy(ops[2 .. 2 + w.len], w);
        @memcpy(ops[2 + w.len ..], iface.items);
        try g.op(&g.entry, Op.EntryPoint, ops);
    }
    var out: Sec = .empty;
    try out.appendSlice(a, &.{ 0x07230203, 0x00010500, 0x5A590001, g.next, 0 });
    for ([_]*Sec{ &g.caps, &g.exts, &g.imports, &g.model, &g.entry, &g.modes, &g.decos, &g.types }) |s| try out.appendSlice(a, s.items);
    // OpFunction, the entry label, the variables, the code.
    try out.appendSlice(a, &.{ (5 << 16) | Op.Function, g.t_void, f_main, 0, t_fn });
    try out.appendSlice(a, &.{ (2 << 16) | Op.Label, l_entry });
    try out.appendSlice(a, g.vars.items);
    try out.appendSlice(a, g.code.items);
    try out.append(a, (1 << 16) | Op.FunctionEnd);
    return out.items;
}
