//! Hand-written GPU kernels (`@gpu.kernel`): their own small IR, built from
//! the kernel's definition for the argument types of a launch, and from it
//! the code for each place it can run:
//!
//! - the CPU (`emitHost`, Zig pasted in the program): the reference, and
//!   what runs when there is no GPU; blocks spread over the cores, and the
//!   threads of a block as real threads when the kernel synchronizes them;
//! - CUDA, ROCm, Metal and Vulkan (gpu_kernel_text.zig, gpu_kernel_spirv.zig).
//!
//! What a kernel can do is what a GPU can: scalar arithmetic (`int` is 64
//! bits, `float` is the precision of the kernel's arrays), `math` functions,
//! `if`/`for ... in range`/`while`/`break`/`continue`/`return`, reading and
//! writing array elements (`a[i]`, `a[i, j]`, negative indices count from
//! the end), `len(a)` and `a.shape[k]`, the thread's coordinates
//! (`gpu.thread.x`, `gpu.block.x`, `gpu.block.dim.x`, `gpu.grid.dim.x`, and
//! `.y`/`.z`), `gpu.syncthreads()`, block memory (`gpu.shared(dtype, n)`),
//! atomics (`gpu.atomic_add(a, i, v)` and `_sub`/`_min`/`_max`/`_exchange`,
//! which return the old value) and calls to functions of the program made of
//! assignments and a final `return` (inlined).

const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const arrmod = @import("../stdlib/arrays.zig");
const Node = ast.Node;
const Type = types.Type;

pub const Ty = enum {
    bool,
    u8,
    i32,
    i64,
    f32,
    f64,

    pub fn isFloat(t: Ty) bool {
        return t == .f32 or t == .f64;
    }
    pub fn isInt(t: Ty) bool {
        return t == .u8 or t == .i32 or t == .i64;
    }
    pub fn zig(t: Ty) []const u8 {
        return @tagName(t);
    }
    pub fn bytes(t: Ty) u32 {
        return switch (t) {
            .bool, .u8 => 1,
            .i32, .f32 => 4,
            .i64, .f64 => 8,
        };
    }
};

pub const Special = enum { tid, bid, bdim, gdim };
pub const Bin = enum { add, sub, mul, div, floordiv, mod, pow, min, max, band, bor, bxor, shl, shr };
pub const Cmp = enum { lt, le, gt, ge, eq, ne };
pub const Fn1 = enum { sqrt, exp, exp2, log, log2, log10, sin, cos, tan, asin, acos, atan, sinh, cosh, tanh, floor, ceil, trunc, abs };
pub const Fn2 = enum { atan2, pow, hypot, fmod, copysign };
pub const Atom = enum { add, sub, min, max, exchange };

/// An array: a parameter (global memory) or block memory.
pub const Arr = struct {
    shared: bool,
    id: u32,
};

pub const Expr = struct {
    ty: Ty,
    k: union(enum) {
        lit_i: i64,
        lit_f: f64,
        lit_b: bool,
        param: u32,
        local: u32,
        special: struct { which: Special, axis: u2 },
        bin: struct { op: Bin, a: *Expr, b: *Expr },
        cmp: struct { op: Cmp, a: *Expr, b: *Expr },
        neg: *Expr,
        not: *Expr,
        bnot: *Expr,
        and_: [2]*Expr,
        or_: [2]*Expr,
        select: [3]*Expr,
        call1: struct { f: Fn1, a: *Expr },
        call2: struct { f: Fn2, a: *Expr, b: *Expr },
        /// To `ty`.
        cast: *Expr,
        load: struct { arr: Arr, idx: []*Expr },
        /// `a.shape[axis]` (an `int`).
        shape: struct { arr: Arr, axis: u8 },
        atomic: struct { op: Atom, arr: Arr, idx: []*Expr, val: *Expr },
    },
};

pub const Stmt = union(enum) {
    set: struct { local: u32, val: *Expr },
    store: struct { arr: Arr, idx: []*Expr, val: *Expr },
    if_: struct { cond: *Expr, then: []const Stmt, els: []const Stmt },
    /// `for v in range(start, stop, step)`.
    range: struct { local: u32, start: *Expr, stop: *Expr, step: *Expr, body: []const Stmt },
    while_: struct { cond: *Expr, body: []const Stmt },
    brk,
    cont,
    ret,
    sync,
    eval: *Expr,
};

pub const Param = struct {
    name: []const u8,
    ty: Ty,
    /// 0: a scalar; else an array with these dimensions of `ty` elements.
    ndim: u8 = 0,
};
pub const Local = struct { name: []const u8, ty: Ty };
pub const Shared = struct { name: []const u8, ty: Ty, n: u32 };

pub const Kernel = struct {
    /// The program's name for the kernel.
    py_name: []const u8,
    /// This variant's name in every backend (`zyck0`).
    name: []const u8,
    params: []Param,
    locals: []Local,
    shared: []Shared,
    body: []Stmt,
    /// The precision of `float` in the kernel.
    fty: Ty,
    uses_sync: bool,
    uses_atomics: bool,
};

/// The kernels the program launches, every variant (one per argument types).
pub var kernels: std.ArrayListUnmanaged(Kernel) = .empty;
/// The variants by kernel name and argument types.
var by_sig: std.StringHashMapUnmanaged(u32) = .empty;

pub fn reset() void {
    kernels = .empty;
    by_sig = .empty;
}

pub const Failure = struct { msg: []const u8, node: *Node };
pub var failure: ?Failure = null;

pub const ArgKind = struct { ty: Ty, ndim: u8 };

/// What a launch argument of type `t` is in a kernel; null if it can't be
/// one (the message says why).
pub fn argKind(t: *const Type) ?ArgKind {
    if (arrmod.ndOf(t)) |nd| {
        if (nd.ndim == 0 or nd.ndim > 3) return null;
        return .{ .ty = switch (nd.dtype) {
            .f64 => .f64,
            .f32 => .f32,
            .i64 => .i64,
            .i32 => .i32,
            .u8 => .u8,
            .bool => .bool,
            .f16, .i16, .i8, .u16, .u32, .u64 => return null,
        }, .ndim = nd.ndim };
    }
    return switch (t.kind) {
        .int => .{ .ty = .i64, .ndim = 0 },
        .float => .{ .ty = if (t.float.bits == 32) .f32 else .f64, .ndim = 0 },
        .bool => .{ .ty = .bool, .ndim = 0 },
        else => null,
    };
}

/// The variant of `def` for these arguments (built the first time); its index
/// in `kernels`, or an error with `failure` set.
pub fn variant(a: std.mem.Allocator, def: *Node, args: []const ArgKind, funcs: *const std.StringHashMap(*Node)) !u32 {
    const fd = def.data.function_def;
    var sig = std.ArrayList(u8).empty;
    try sig.appendSlice(a, fd.name);
    for (args) |k| try sig.print(a, ":{s}{d}", .{ k.ty.zig(), k.ndim });
    if (by_sig.get(sig.items)) |i| return i;
    if (fd.params.len != args.len) {
        failure = .{ .msg = try std.fmt.allocPrint(a, "kernel '{s}' takes {d} arguments, the launch gives {d}", .{ ast.displayName(fd.name), fd.params.len, args.len }), .node = def };
        return error.Kernel;
    }
    var params = try a.alloc(Param, args.len);
    // `float` is f64 when an array is; else f32 when an array is f32.
    var fty: Ty = .f64;
    var any64 = false;
    var any32 = false;
    for (args, 0..) |k, i| {
        params[i] = .{ .name = fd.params[i].name, .ty = k.ty, .ndim = k.ndim };
        if (k.ndim > 0 and k.ty == .f64) any64 = true;
        if (k.ndim > 0 and k.ty == .f32) any32 = true;
    }
    if (!any64 and any32) fty = .f32;
    // Scalar floats take the kernel's precision (like a Python float with
    // a float32 array).
    for (params) |*p| if (p.ndim == 0 and p.ty.isFloat()) {
        p.ty = fty;
    };
    var b = Builder{ .a = a, .params = params, .fty = fty, .funcs = funcs };
    // Locals widen (bool < int < float) until their types settle.
    var round: u32 = 0;
    var body: []Stmt = &.{};
    while (true) : (round += 1) {
        b.changed = false;
        b.shared = .empty;
        b.uses_sync = false;
        b.uses_atomics = false;
        b.inline_depth = 0;
        b.inline_n = 0;
        b.ntemp = 0;
        body = try b.block(fd.body);
        if (!b.changed or round > 8) break;
    }
    const k = Kernel{
        .py_name = fd.name,
        .name = try std.fmt.allocPrint(a, "zyck{d}", .{kernels.items.len}),
        .params = params,
        .locals = b.locals.items,
        .shared = b.shared.items,
        .body = body,
        .fty = fty,
        .uses_sync = b.uses_sync,
        .uses_atomics = b.uses_atomics,
    };
    const idx: u32 = @intCast(kernels.items.len);
    try kernels.append(a, k);
    try by_sig.put(a, sig.items, idx);
    return idx;
}

const Err = error{ OutOfMemory, Kernel };

const Builder = struct {
    a: std.mem.Allocator,
    params: []Param,
    fty: Ty,
    funcs: *const std.StringHashMap(*Node),
    locals: std.ArrayListUnmanaged(Local) = .empty,
    shared: std.ArrayListUnmanaged(Shared) = .empty,
    changed: bool = false,
    uses_sync: bool = false,
    uses_atomics: bool = false,
    /// Inlined calls: their parameter names map to these locals.
    renames: std.ArrayListUnmanaged(struct { from: []const u8, to: []const u8 }) = .empty,
    inline_depth: u32 = 0,
    inline_n: u32 = 0,
    ntemp: u32 = 0,

    fn fail(b: *Builder, n: *Node, comptime fmt: []const u8, args: anytype) Err {
        failure = .{ .msg = try std.fmt.allocPrint(b.a, fmt, args), .node = n };
        return error.Kernel;
    }

    fn mk(b: *Builder, e: Expr) !*Expr {
        const p = try b.a.create(Expr);
        p.* = e;
        return p;
    }

    fn name(b: *Builder, n: []const u8) []const u8 {
        var i = b.renames.items.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, b.renames.items[i].from, n)) return b.renames.items[i].to;
        }
        return n;
    }

    fn findLocal(b: *Builder, n: []const u8) ?u32 {
        for (b.locals.items, 0..) |l, i| if (std.mem.eql(u8, l.name, n)) return @intCast(i);
        return null;
    }
    fn findParam(b: *Builder, n: []const u8) ?u32 {
        for (b.params, 0..) |p, i| if (std.mem.eql(u8, p.name, n)) return @intCast(i);
        return null;
    }
    fn findShared(b: *Builder, n: []const u8) ?u32 {
        for (b.shared.items, 0..) |s, i| if (std.mem.eql(u8, s.name, n)) return @intCast(i);
        return null;
    }

    /// The local `n` holding values of `t` (widening it if it held less).
    fn local(b: *Builder, n: []const u8, t: Ty) !u32 {
        if (b.findLocal(n)) |i| {
            const cur = b.locals.items[i].ty;
            const w = widen(cur, t);
            if (w != cur) {
                b.locals.items[i].ty = w;
                b.changed = true;
            }
            return i;
        }
        try b.locals.append(b.a, .{ .name = n, .ty = t });
        b.changed = true;
        return @intCast(b.locals.items.len - 1);
    }

    /// A local of the compiler's own (for a value computed by statements).
    fn temp(b: *Builder, t: Ty) !u32 {
        b.ntemp += 1;
        return b.local(try std.fmt.allocPrint(b.a, "__zyk_t{d}", .{b.ntemp}), t);
    }

    fn rank(t: Ty) u8 {
        return switch (t) {
            .bool => 0,
            .u8, .i32, .i64 => 1,
            .f32, .f64 => 2,
        };
    }
    /// The type that holds both (Python's numeric tower, kernel widths).
    fn widen(x: Ty, y: Ty) Ty {
        if (x == y) return x;
        if (x.isFloat() and y.isFloat()) return .f64;
        if (rank(x) >= rank(y)) return if (x.isInt()) .i64 else x;
        return if (y.isInt()) .i64 else y;
    }
    /// The type arithmetic on `t` computes in: `int` for small ints and bools.
    fn arith(b: *Builder, t: Ty) Ty {
        _ = b;
        return switch (t) {
            .bool, .u8, .i32, .i64 => .i64,
            else => t,
        };
    }

    fn cast(b: *Builder, e: *Expr, t: Ty) !*Expr {
        if (e.ty == t) return e;
        // A literal changes type in place.
        switch (e.k) {
            .lit_i => |v| if (t.isFloat()) return b.mk(.{ .ty = t, .k = .{ .lit_f = @floatFromInt(v) } }),
            .lit_f => |v| if (t.isFloat()) return b.mk(.{ .ty = t, .k = .{ .lit_f = v } }),
            else => {},
        }
        return b.mk(.{ .ty = t, .k = .{ .cast = e } });
    }

    /// The truth of a value (`x != 0`).
    fn truth(b: *Builder, e: *Expr) !*Expr {
        if (e.ty == .bool) return e;
        const zero = if (e.ty.isFloat()) try b.mk(.{ .ty = e.ty, .k = .{ .lit_f = 0 } }) else try b.mk(.{ .ty = e.ty, .k = .{ .lit_i = 0 } });
        return b.mk(.{ .ty = .bool, .k = .{ .cmp = .{ .op = .ne, .a = e, .b = zero } } });
    }

    fn isLiteral(e: *const Expr) bool {
        return e.k == .lit_i or e.k == .lit_f;
    }

    /// Both operands in one type: the wider, but a float literal takes the
    /// other's float precision (a Python float next to a float32 value).
    fn unify(b: *Builder, x: *Expr, y: *Expr) !struct { *Expr, *Expr, Ty } {
        var t = widen(b.arith(x.ty), b.arith(y.ty));
        if (t.isFloat()) {
            if (isLiteral(y) and x.ty.isFloat()) t = x.ty else if (isLiteral(x) and y.ty.isFloat()) t = y.ty;
            // Floats in the kernel are of its precision.
            if (t == .f64 and b.fty == .f32 and x.ty != .f64 and y.ty != .f64) t = .f32;
        }
        return .{ try b.cast(x, t), try b.cast(y, t), t };
    }

    fn block(b: *Builder, body: []*Node) Err![]Stmt {
        var out = std.ArrayListUnmanaged(Stmt).empty;
        for (body) |st| try b.stmt(st, &out);
        return out.items;
    }

    fn isGpu(n: *Node, what: []const u8) bool {
        return n.kind == .identifier and std.mem.startsWith(u8, n.data.identifier.name, "__zy_gpu_") and
            std.mem.eql(u8, n.data.identifier.name["__zy_gpu_".len..], what);
    }

    fn stmt(b: *Builder, st: *Node, out: *std.ArrayListUnmanaged(Stmt)) Err!void {
        switch (st.kind) {
            .pass_stmt => {},
            .expr_stmt => {
                const e = st.data.expr_stmt.expr;
                // A docstring.
                if (e.kind == .string_literal) return;
                if (e.kind == .call and isGpu(e.data.call.callee, "syncthreads")) {
                    b.uses_sync = true;
                    try out.append(b.a, .sync);
                    return;
                }
                if (e.kind == .call and e.data.call.callee.kind == .identifier and b.funcs.contains(e.data.call.callee.data.identifier.name)) {
                    _ = try b.inlineCall(e, out);
                    return;
                }
                try out.append(b.a, .{ .eval = try b.expr(e, out) });
            },
            .assign => {
                const as = st.data.assign;
                if (as.target_node) |tn| {
                    if (as.extra_targets.len > 0) return b.fail(st, "in a kernel, assign one target at a time", .{});
                    return b.storeTo(tn, try b.expr(as.value, out), out);
                }
                if (as.extra_targets.len > 0) return b.fail(st, "in a kernel, assign one target at a time", .{});
                // `t = gpu.shared(math.float32, 256)`: block memory.
                if (as.value.kind == .call and isGpu(as.value.data.call.callee, "shared")) {
                    const c = as.value.data.call;
                    if (c.args.len != 2) return b.fail(st, "gpu.shared(dtype, n): the element type and how many", .{});
                    const dt = dtypeOf(c.args[0]) orelse return b.fail(c.args[0], "gpu.shared: the element type is a math dtype (math.float32...)", .{});
                    const n = constInt(c.args[1]) orelse return b.fail(c.args[1], "gpu.shared: the size is a number known when compiling", .{});
                    if (n <= 0 or n > 1 << 16) return b.fail(c.args[1], "gpu.shared: the size has to be between 1 and 65536", .{});
                    const nm = b.name(as.target);
                    if (b.findShared(nm) != null) return b.fail(st, "block memory '{s}' is created once", .{ast.displayName(nm)});
                    try b.shared.append(b.a, .{ .name = nm, .ty = dt, .n = @intCast(n) });
                    return;
                }
                const v = try b.expr(as.value, out);
                const nm = b.name(as.target);
                if (b.findParam(nm) != null and b.params[b.findParam(nm).?].ndim > 0)
                    return b.fail(st, "an array parameter of a kernel cannot be rebound", .{});
                if (b.findParam(nm)) |pi| {
                    // A parameter reassigned: from here on a local.
                    _ = pi;
                    return b.fail(st, "a kernel's parameter '{s}' cannot be reassigned (use another name)", .{ast.displayName(nm)});
                }
                const li = try b.local(nm, b.arith(v.ty));
                try out.append(b.a, .{ .set = .{ .local = li, .val = try b.cast(v, b.locals.items[li].ty) } });
            },
            .aug_assign => {
                const aa = st.data.aug_assign;
                const tgt: *Node = aa.target_node orelse blk: {
                    const id = try b.a.create(Node);
                    id.* = .{ .kind = .identifier, .line = st.line, .col = st.col, .file = st.file, .data = .{ .identifier = .{ .name = aa.target } } };
                    break :blk id;
                };
                const cur = try b.expr(tgt, out);
                const val = try b.binop(st, aa.op, cur, try b.expr(aa.value, out));
                if (aa.target_node != null) return b.storeTo(tgt, val, out);
                const nm = b.name(aa.target);
                if (b.findParam(nm) != null) return b.fail(st, "a kernel's parameter '{s}' cannot be reassigned (use another name)", .{ast.displayName(nm)});
                const li = try b.local(nm, b.arith(val.ty));
                try out.append(b.a, .{ .set = .{ .local = li, .val = try b.cast(val, b.locals.items[li].ty) } });
            },
            .if_stmt => {
                const s = st.data.if_stmt;
                const c = try b.truth(try b.expr(s.cond, out));
                const then = try b.block(s.then_body);
                const els = if (s.else_body) |eb| try b.block(eb) else &[_]Stmt{};
                try out.append(b.a, .{ .if_ = .{ .cond = c, .then = then, .els = els } });
            },
            .while_stmt => {
                const s = st.data.while_stmt;
                if (s.orelse_body != null) return b.fail(st, "in a kernel, a loop has no else:", .{});
                // The condition is evaluated in the loop: statements it needs
                // (an inlined call) are not allowed there.
                var pre = std.ArrayListUnmanaged(Stmt).empty;
                const c = try b.truth(try b.expr(s.cond, &pre));
                if (pre.items.len > 0) return b.fail(s.cond, "in a kernel, a while condition cannot call a function", .{});
                try out.append(b.a, .{ .while_ = .{ .cond = c, .body = try b.block(s.body) } });
            },
            .for_stmt => {
                const s = st.data.for_stmt;
                if (s.orelse_body != null) return b.fail(st, "in a kernel, a loop has no else:", .{});
                const it = s.iter;
                if (it.kind != .call or it.data.call.callee.kind != .identifier or !std.mem.eql(u8, it.data.call.callee.data.identifier.name, "range") or
                    it.data.call.args.len == 0 or it.data.call.args.len > 3)
                    return b.fail(st, "in a kernel, a for loop goes over range(...)", .{});
                const ra = it.data.call.args;
                var start = try b.mk(.{ .ty = .i64, .k = .{ .lit_i = 0 } });
                var stop: *Expr = undefined;
                var step = try b.mk(.{ .ty = .i64, .k = .{ .lit_i = 1 } });
                if (ra.len == 1) stop = try b.intExpr(ra[0], out) else {
                    start = try b.intExpr(ra[0], out);
                    stop = try b.intExpr(ra[1], out);
                    if (ra.len == 3) step = try b.intExpr(ra[2], out);
                }
                if (step.k == .lit_i and step.k.lit_i == 0) return b.fail(ra[2], "range() arg 3 must not be zero", .{});
                const li = try b.local(b.name(s.var_name), .i64);
                try out.append(b.a, .{ .range = .{ .local = li, .start = start, .stop = stop, .step = step, .body = try b.block(s.body) } });
            },
            .break_stmt => try out.append(b.a, .brk),
            .continue_stmt => try out.append(b.a, .cont),
            .return_stmt => {
                if (b.inline_depth > 0) return b.fail(st, "an inlined function returns only at its end", .{});
                if (st.data.return_stmt.value) |v| if (v.kind != .none_literal) return b.fail(st, "a kernel returns nothing: it writes its results into arrays", .{});
                try out.append(b.a, .ret);
            },
            else => return b.fail(st, "this statement cannot run in a GPU kernel", .{}),
        }
    }

    fn intExpr(b: *Builder, n: *Node, out: *std.ArrayListUnmanaged(Stmt)) Err!*Expr {
        const e = try b.expr(n, out);
        if (!e.ty.isInt() and e.ty != .bool) return b.fail(n, "an integer is needed here", .{});
        return b.cast(e, .i64);
    }

    /// `a[i] = v` / `a[i, j] = v`.
    fn storeTo(b: *Builder, tn: *Node, v: *Expr, out: *std.ArrayListUnmanaged(Stmt)) Err!void {
        if (tn.kind != .index) return b.fail(tn, "in a kernel, assign to a local or to an array element", .{});
        const ar = try b.arrayOf(tn.data.index.target);
        const idx = try b.indices(tn.data.index.index, ar, out);
        try out.append(b.a, .{ .store = .{ .arr = ar.arr, .idx = idx, .val = try b.cast(v, ar.ty) } });
    }

    const ArrInfo = struct { arr: Arr, ty: Ty, ndim: u8 };
    fn arrayOf(b: *Builder, n: *Node) Err!ArrInfo {
        if (n.kind == .identifier) {
            const nm = b.name(n.data.identifier.name);
            if (b.findShared(nm)) |i| return .{ .arr = .{ .shared = true, .id = i }, .ty = b.shared.items[i].ty, .ndim = 1 };
            if (b.findParam(nm)) |i| if (b.params[i].ndim > 0) return .{ .arr = .{ .shared = false, .id = i }, .ty = b.params[i].ty, .ndim = b.params[i].ndim };
        }
        return b.fail(n, "an array parameter or block memory is needed here", .{});
    }

    fn indices(b: *Builder, ix: *Node, ar: ArrInfo, out: *std.ArrayListUnmanaged(Stmt)) Err![]*Expr {
        const items: []*Node = if (ix.kind == .tuple) ix.data.tuple.elements else @constCast(&[_]*Node{ix});
        if (items.len != ar.ndim) return b.fail(ix, "this array has {d} dimension{s}: index it with {d} number{s}", .{ ar.ndim, if (ar.ndim == 1) "" else "s", ar.ndim, if (ar.ndim == 1) "" else "s" });
        const idx = try b.a.alloc(*Expr, items.len);
        for (items, 0..) |it, i| {
            if (it.kind == .slice) return b.fail(it, "in a kernel, index one element at a time", .{});
            idx[i] = try b.intExpr(it, out);
        }
        return idx;
    }

    fn binop(b: *Builder, at: *Node, op: ast.BinOp, x0: *Expr, y0: *Expr) Err!*Expr {
        switch (op) {
            .eq, .neq, .lt, .gt, .le, .ge => {
                const u = try b.unify(x0, y0);
                const c: Cmp = switch (op) {
                    .eq => .eq,
                    .neq => .ne,
                    .lt => .lt,
                    .gt => .gt,
                    .le => .le,
                    else => .ge,
                };
                return b.mk(.{ .ty = .bool, .k = .{ .cmp = .{ .op = c, .a = u[0], .b = u[1] } } });
            },
            .logic_and, .logic_or => {
                const x = try b.truth(x0);
                const y = try b.truth(y0);
                return b.mk(.{ .ty = .bool, .k = if (op == .logic_and) .{ .and_ = .{ x, y } } else .{ .or_ = .{ x, y } } });
            },
            .div => {
                const t = if (x0.ty == .f64 or y0.ty == .f64) (if (b.fty == .f32 and !(x0.ty == .f64 and !isLiteral(x0)) and !(y0.ty == .f64 and !isLiteral(y0))) Ty.f32 else Ty.f64) else if (x0.ty == .f32 or y0.ty == .f32) Ty.f32 else b.fty;
                return b.mk(.{ .ty = t, .k = .{ .bin = .{ .op = .div, .a = try b.cast(x0, t), .b = try b.cast(y0, t) } } });
            },
            .pow => {
                // An int to a small literal power: products, as Python's int.
                if (b.arith(x0.ty) == .i64 and y0.k == .lit_i and y0.k.lit_i >= 0 and y0.k.lit_i <= 16) {
                    const x = try b.cast(x0, .i64);
                    var r = try b.mk(.{ .ty = .i64, .k = .{ .lit_i = 1 } });
                    var k: i64 = 0;
                    while (k < y0.k.lit_i) : (k += 1) r = if (k == 0) x else try b.mk(.{ .ty = .i64, .k = .{ .bin = .{ .op = .mul, .a = r, .b = x } } });
                    return r;
                }
                if (b.arith(x0.ty) == .i64 and b.arith(y0.ty) == .i64)
                    return b.fail(at, "in a kernel, int ** int needs a literal exponent from 0 to 16 (or use floats)", .{});
                const u = try b.unify(x0, y0);
                const t = if (u[2].isFloat()) u[2] else b.fty;
                return b.mk(.{ .ty = t, .k = .{ .call2 = .{ .f = .pow, .a = try b.cast(u[0], t), .b = try b.cast(u[1], t) } } });
            },
            .bit_and, .bit_or, .bit_xor, .bit_lshift, .bit_rshift => {
                if (x0.ty == .bool and y0.ty == .bool and (op == .bit_and or op == .bit_or or op == .bit_xor)) {
                    const bo: Bin = if (op == .bit_and) .band else if (op == .bit_or) .bor else .bxor;
                    return b.mk(.{ .ty = .bool, .k = .{ .bin = .{ .op = bo, .a = x0, .b = y0 } } });
                }
                if (!(x0.ty.isInt() or x0.ty == .bool) or !(y0.ty.isInt() or y0.ty == .bool)) return b.fail(at, "bitwise operators need integers", .{});
                const bo: Bin = switch (op) {
                    .bit_and => .band,
                    .bit_or => .bor,
                    .bit_xor => .bxor,
                    .bit_lshift => .shl,
                    else => .shr,
                };
                return b.mk(.{ .ty = .i64, .k = .{ .bin = .{ .op = bo, .a = try b.cast(x0, .i64), .b = try b.cast(y0, .i64) } } });
            },
            .add, .sub, .mul, .floordiv, .mod => {
                const u = try b.unify(x0, y0);
                const bo: Bin = switch (op) {
                    .add => .add,
                    .sub => .sub,
                    .mul => .mul,
                    .floordiv => .floordiv,
                    else => .mod,
                };
                return b.mk(.{ .ty = u[2], .k = .{ .bin = .{ .op = bo, .a = u[0], .b = u[1] } } });
            },
            else => return b.fail(at, "this operator cannot be used in a GPU kernel", .{}),
        }
    }

    fn expr(b: *Builder, n: *Node, out: *std.ArrayListUnmanaged(Stmt)) Err!*Expr {
        switch (n.kind) {
            .int_literal => {
                const v = n.data.int_literal;
                if (v.big or v.value > std.math.maxInt(i64) or v.value < std.math.minInt(i64)) return b.fail(n, "this number does not fit in a kernel's int (64 bits)", .{});
                return b.mk(.{ .ty = .i64, .k = .{ .lit_i = @intCast(v.value) } });
            },
            .float_literal => return b.mk(.{ .ty = b.fty, .k = .{ .lit_f = n.data.float_literal.value } }),
            .bool_literal => return b.mk(.{ .ty = .bool, .k = .{ .lit_b = n.data.bool_literal.value } }),
            .identifier => {
                const nm = b.name(n.data.identifier.name);
                if (b.findLocal(nm)) |i| return b.mk(.{ .ty = b.locals.items[i].ty, .k = .{ .local = i } });
                if (b.findParam(nm)) |i| {
                    if (b.params[i].ndim > 0) return b.fail(n, "an array is used by its elements in a kernel (a[i])", .{});
                    return b.mk(.{ .ty = b.params[i].ty, .k = .{ .param = i } });
                }
                if (std.mem.eql(u8, nm, "__zy_math_pi")) return b.mk(.{ .ty = b.fty, .k = .{ .lit_f = std.math.pi } });
                if (std.mem.eql(u8, nm, "__zy_math_e")) return b.mk(.{ .ty = b.fty, .k = .{ .lit_f = std.math.e } });
                if (std.mem.eql(u8, nm, "__zy_math_tau")) return b.mk(.{ .ty = b.fty, .k = .{ .lit_f = std.math.tau } });
                if (std.mem.eql(u8, nm, "__zy_math_inf")) return b.mk(.{ .ty = b.fty, .k = .{ .lit_f = std.math.inf(f64) } });
                if (std.mem.eql(u8, nm, "__zy_math_nan")) return b.mk(.{ .ty = b.fty, .k = .{ .lit_f = std.math.nan(f64) } });
                if (b.findShared(nm) != null) return b.fail(n, "block memory is used by its elements (t[i])", .{});
                return b.fail(n, "'{s}' is not known in this kernel (a kernel sees its parameters and its own variables)", .{ast.displayName(nm)});
            },
            .member => {
                const m = n.data.member;
                // gpu.thread.x, gpu.block.x, gpu.block.dim.x, gpu.grid.dim.x
                const axis: ?u2 = if (std.mem.eql(u8, m.name, "x")) 0 else if (std.mem.eql(u8, m.name, "y")) 1 else if (std.mem.eql(u8, m.name, "z")) 2 else null;
                if (axis) |ax| {
                    const t = m.target;
                    if (isGpu(t, "thread")) return b.mk(.{ .ty = .i64, .k = .{ .special = .{ .which = .tid, .axis = ax } } });
                    if (isGpu(t, "block")) return b.mk(.{ .ty = .i64, .k = .{ .special = .{ .which = .bid, .axis = ax } } });
                    if (t.kind == .member and std.mem.eql(u8, t.data.member.name, "dim")) {
                        if (isGpu(t.data.member.target, "block")) return b.mk(.{ .ty = .i64, .k = .{ .special = .{ .which = .bdim, .axis = ax } } });
                        if (isGpu(t.data.member.target, "grid")) return b.mk(.{ .ty = .i64, .k = .{ .special = .{ .which = .gdim, .axis = ax } } });
                    }
                }
                return b.fail(n, "this cannot be used in a GPU kernel", .{});
            },
            .index => {
                const ix = n.data.index;
                // a.shape[k]
                if (ix.target.kind == .member and std.mem.eql(u8, ix.target.data.member.name, "shape")) {
                    const ar = try b.arrayOf(ix.target.data.member.target);
                    const k = constInt(ix.index) orelse return b.fail(ix.index, "a.shape[k]: k is a number", .{});
                    if (k < 0 or k >= ar.ndim) return b.fail(ix.index, "tuple index out of range", .{});
                    return b.mk(.{ .ty = .i64, .k = .{ .shape = .{ .arr = ar.arr, .axis = @intCast(k) } } });
                }
                const ar = try b.arrayOf(ix.target);
                const idx = try b.indices(ix.index, ar, out);
                return b.mk(.{ .ty = ar.ty, .k = .{ .load = .{ .arr = ar.arr, .idx = idx } } });
            },
            .binary_op => {
                const bo = n.data.binary_op;
                if (bo.op == .logic_and or bo.op == .logic_or) {
                    const x = try b.truth(try b.expr(bo.left, out));
                    var rs = std.ArrayListUnmanaged(Stmt).empty;
                    const y = try b.truth(try b.expr(bo.right, &rs));
                    if (rs.items.len == 0) return b.binop(n, bo.op, x, y);
                    // The right side only when it decides.
                    const li = try b.temp(.bool);
                    try out.append(b.a, .{ .set = .{ .local = li, .val = x } });
                    try rs.append(b.a, .{ .set = .{ .local = li, .val = y } });
                    const lv = try b.mk(.{ .ty = .bool, .k = .{ .local = li } });
                    const cond = if (bo.op == .logic_and) lv else try b.mk(.{ .ty = .bool, .k = .{ .not = lv } });
                    try out.append(b.a, .{ .if_ = .{ .cond = cond, .then = rs.items, .els = &.{} } });
                    return b.mk(.{ .ty = .bool, .k = .{ .local = li } });
                }
                return b.binop(n, bo.op, try b.expr(bo.left, out), try b.expr(bo.right, out));
            },
            .chained_cmp => {
                const cc = n.data.chained_cmp;
                var acc: ?*Expr = null;
                var prev = try b.expr(cc.operands[0], out);
                for (cc.ops, 0..) |op, i| {
                    const nxt = try b.expr(cc.operands[i + 1], out);
                    const c = try b.binop(n, op, prev, nxt);
                    acc = if (acc) |x| try b.mk(.{ .ty = .bool, .k = .{ .and_ = .{ x, c } } }) else c;
                    prev = nxt;
                }
                return acc.?;
            },
            .unary_op => {
                const u = n.data.unary_op;
                const x = try b.expr(u.operand, out);
                switch (u.op) {
                    .neg => {
                        if (x.k == .lit_i) return b.mk(.{ .ty = .i64, .k = .{ .lit_i = -%x.k.lit_i } });
                        if (x.k == .lit_f) return b.mk(.{ .ty = x.ty, .k = .{ .lit_f = -x.k.lit_f } });
                        const y = try b.cast(x, b.arith(x.ty));
                        return b.mk(.{ .ty = y.ty, .k = .{ .neg = y } });
                    },
                    .not => return b.mk(.{ .ty = .bool, .k = .{ .not = try b.truth(x) } }),
                    .pos => return b.cast(x, b.arith(x.ty)),
                    .bit_not => {
                        if (!(x.ty.isInt() or x.ty == .bool)) return b.fail(n, "~ needs an integer", .{});
                        return b.mk(.{ .ty = .i64, .k = .{ .bnot = try b.cast(x, .i64) } });
                    },
                }
            },
            .if_expr => {
                const ie = n.data.if_expr;
                const c = try b.truth(try b.expr(ie.cond, out));
                // Each side evaluated only when chosen: with statements of
                // its own (an inlined call), an `if` into a local.
                var ts = std.ArrayListUnmanaged(Stmt).empty;
                var es = std.ArrayListUnmanaged(Stmt).empty;
                const u = try b.unify(try b.expr(ie.then_val, &ts), try b.expr(ie.else_val, &es));
                if (ts.items.len == 0 and es.items.len == 0) return b.mk(.{ .ty = u[2], .k = .{ .select = .{ c, u[0], u[1] } } });
                const li = try b.temp(u[2]);
                try ts.append(b.a, .{ .set = .{ .local = li, .val = try b.cast(u[0], b.locals.items[li].ty) } });
                try es.append(b.a, .{ .set = .{ .local = li, .val = try b.cast(u[1], b.locals.items[li].ty) } });
                try out.append(b.a, .{ .if_ = .{ .cond = c, .then = ts.items, .els = es.items } });
                return b.mk(.{ .ty = b.locals.items[li].ty, .k = .{ .local = li } });
            },
            .call => return b.call(n, out),
            else => return b.fail(n, "this expression cannot be used in a GPU kernel", .{}),
        }
    }

    fn call(b: *Builder, n: *Node, out: *std.ArrayListUnmanaged(Stmt)) Err!*Expr {
        const c = n.data.call;
        if (c.kwargs.len > 0 or c.star_args != null) return b.fail(n, "in a kernel, functions take their arguments by position", .{});
        if (c.callee.kind != .identifier) return b.fail(n, "this call cannot be made in a GPU kernel", .{});
        const fname = c.callee.data.identifier.name;
        // Atomics.
        inline for (.{ .{ "atomic_add", Atom.add }, .{ "atomic_sub", Atom.sub }, .{ "atomic_min", Atom.min }, .{ "atomic_max", Atom.max }, .{ "atomic_exchange", Atom.exchange } }) |p| {
            if (isGpu(c.callee, p[0])) {
                if (c.args.len != 3) return b.fail(n, "gpu." ++ p[0] ++ "(array, index, value)", .{});
                const ar = try b.arrayOf(c.args[0]);
                if (ar.ty == .bool or ar.ty == .u8) return b.fail(n, "atomics work on int32, int64, float32 and float64 arrays", .{});
                const idx = try b.indices(c.args[1], ar, out);
                const v = try b.cast(try b.expr(c.args[2], out), ar.ty);
                b.uses_atomics = true;
                return b.mk(.{ .ty = ar.ty, .k = .{ .atomic = .{ .op = p[1], .arr = ar.arr, .idx = idx, .val = v } } });
            }
        }
        if (std.mem.startsWith(u8, fname, "__zy_gpu_")) return b.fail(n, "gpu.{s} is not a function to call here", .{fname["__zy_gpu_".len..]});
        // len(a)
        if (std.mem.eql(u8, fname, "len") and c.args.len == 1) {
            const ar = try b.arrayOf(c.args[0]);
            return b.mk(.{ .ty = .i64, .k = .{ .shape = .{ .arr = ar.arr, .axis = 0 } } });
        }
        if ((std.mem.eql(u8, fname, "int") or std.mem.eql(u8, fname, "float") or std.mem.eql(u8, fname, "bool")) and c.args.len == 1) {
            const x = try b.expr(c.args[0], out);
            if (fname[0] == 'i') {
                if (x.ty.isFloat()) return b.mk(.{ .ty = .i64, .k = .{ .cast = try b.mk(.{ .ty = x.ty, .k = .{ .call1 = .{ .f = .trunc, .a = x } } }) } });
                return b.cast(x, .i64);
            }
            if (fname[0] == 'f') return b.cast(x, if (x.ty.isFloat()) x.ty else b.fty);
            return b.truth(x);
        }
        if ((std.mem.eql(u8, fname, "min") or std.mem.eql(u8, fname, "max")) and c.args.len >= 2) {
            var acc = try b.expr(c.args[0], out);
            for (c.args[1..]) |arg| {
                const u = try b.unify(acc, try b.expr(arg, out));
                acc = try b.mk(.{ .ty = u[2], .k = .{ .bin = .{ .op = if (fname[1] == 'i') .min else .max, .a = u[0], .b = u[1] } } });
            }
            return acc;
        }
        if (std.mem.eql(u8, fname, "abs") and c.args.len == 1) {
            const x = try b.expr(c.args[0], out);
            const y = try b.cast(x, b.arith(x.ty));
            return b.mk(.{ .ty = y.ty, .k = .{ .call1 = .{ .f = .abs, .a = y } } });
        }
        if (std.mem.startsWith(u8, fname, arrmod.sym_prefix)) {
            const m = fname[arrmod.sym_prefix.len..];
            const f1 = std.meta.stringToEnum(Fn1, m) orelse if (std.mem.eql(u8, m, "fabs")) Fn1.abs else null;
            if (f1) |f| if (c.args.len == 1) {
                const x = try b.expr(c.args[0], out);
                // floor/ceil/trunc of a float give an int, as in Python.
                const t = if (x.ty.isFloat()) x.ty else b.fty;
                const r = try b.mk(.{ .ty = t, .k = .{ .call1 = .{ .f = f, .a = try b.cast(x, t) } } });
                if (f == .floor or f == .ceil or f == .trunc) return b.mk(.{ .ty = .i64, .k = .{ .cast = r } });
                return r;
            };
            const f2 = std.meta.stringToEnum(Fn2, m);
            if (f2) |f| if (c.args.len == 2) {
                const u = try b.unify(try b.expr(c.args[0], out), try b.expr(c.args[1], out));
                const t = if (u[2].isFloat()) u[2] else b.fty;
                return b.mk(.{ .ty = t, .k = .{ .call2 = .{ .f = f, .a = try b.cast(u[0], t), .b = try b.cast(u[1], t) } } });
            };
            return b.fail(n, "math.{s} cannot be used in a GPU kernel", .{m});
        }
        if (b.funcs.contains(fname)) return (try b.inlineCall(n, out)) orelse b.fail(n, "'{s}' returns nothing to use here", .{ast.displayName(fname)});
        return b.fail(n, "'{s}' cannot be called in a GPU kernel", .{ast.displayName(fname)});
    }

    /// A call to a function of the program, inlined: its parameters become
    /// locals, its body is the kernel's, its final `return` the value.
    fn inlineCall(b: *Builder, n: *Node, out: *std.ArrayListUnmanaged(Stmt)) Err!?*Expr {
        const c = n.data.call;
        const def = b.funcs.get(c.callee.data.identifier.name).?;
        const fd = def.data.function_def;
        if (b.inline_depth > 8) return b.fail(n, "a function called from a kernel cannot call itself", .{});
        if (fd.is_generator or fd.is_async or fd.params.len != c.args.len) return b.fail(n, "'{s}' cannot be inlined into a kernel (it takes {d} arguments)", .{ ast.displayName(fd.name), fd.params.len });
        b.inline_n += 1;
        const tag = b.inline_n;
        const mark = b.renames.items.len;
        // Arguments first, in the caller's names.
        var vals = try b.a.alloc(*Expr, c.args.len);
        for (c.args, 0..) |arg, i| vals[i] = try b.expr(arg, out);
        for (fd.params, 0..) |p, i| {
            const ln = try std.fmt.allocPrint(b.a, "__zyk_{s}_{d}_{s}", .{ fd.name, tag, p.name });
            const li = try b.local(ln, b.arith(vals[i].ty));
            try out.append(b.a, .{ .set = .{ .local = li, .val = try b.cast(vals[i], b.locals.items[li].ty) } });
            try b.renames.append(b.a, .{ .from = p.name, .to = ln });
        }
        // Its own variables: renamed too.
        for (fd.body) |st| try b.renameAssigned(st, fd.name, tag);
        defer b.renames.shrinkRetainingCapacity(mark);
        b.inline_depth += 1;
        defer b.inline_depth -= 1;
        const body = fd.body;
        var result: ?*Expr = null;
        for (body, 0..) |st, i| {
            if (st.kind == .return_stmt and i == body.len - 1) {
                if (st.data.return_stmt.value) |v| result = try b.expr(v, out);
                break;
            }
            try b.stmt(st, out);
        }
        return result;
    }

    fn renameAssigned(b: *Builder, st: *Node, fname: []const u8, tag: u32) Err!void {
        const R = struct {
            b: *Builder,
            fname: []const u8,
            tag: u32,
            err: bool = false,
            fn add(r: *@This(), nm: []const u8) void {
                for (r.b.renames.items) |x| if (std.mem.eql(u8, x.from, nm)) return;
                const ln = std.fmt.allocPrint(r.b.a, "__zyk_{s}_{d}_{s}", .{ r.fname, r.tag, nm }) catch {
                    r.err = true;
                    return;
                };
                r.b.renames.append(r.b.a, .{ .from = nm, .to = ln }) catch {
                    r.err = true;
                };
            }
            fn go(r: *@This(), x: *Node) void {
                switch (x.kind) {
                    .function_def, .class_def, .lambda_expr => return,
                    .assign => if (x.data.assign.target_node == null) r.add(x.data.assign.target),
                    .aug_assign => if (x.data.aug_assign.target_node == null) r.add(x.data.aug_assign.target),
                    .for_stmt => r.add(x.data.for_stmt.var_name),
                    else => {},
                }
                ast.forEachChild(x, r, go);
            }
        };
        var r = R{ .b = b, .fname = fname, .tag = tag };
        R.go(&r, st);
        if (r.err) return error.OutOfMemory;
    }
};

fn dtypeOf(n: *Node) ?Ty {
    const nm = switch (n.kind) {
        .identifier => n.data.identifier.name,
        .member => n.data.member.name,
        .string_literal => n.data.string_literal.value,
        else => return null,
    };
    const d = arrmod.dtypeOfName(nm) orelse return null;
    return switch (d) {
        .f64 => .f64,
        .f32 => .f32,
        .i64 => .i64,
        .i32 => .i32,
        .u8 => .u8,
        .bool => .bool,
        .f16, .i16, .i8, .u16, .u32, .u64 => null,
    };
}

fn constInt(n: *Node) ?i64 {
    return switch (n.kind) {
        .int_literal => if (n.data.int_literal.big) null else std.math.cast(i64, n.data.int_literal.value),
        .binary_op => blk: {
            const x = constInt(n.data.binary_op.left) orelse break :blk null;
            const y = constInt(n.data.binary_op.right) orelse break :blk null;
            break :blk switch (n.data.binary_op.op) {
                .mul => x * y,
                .add => x + y,
                .sub => x - y,
                .floordiv => if (y != 0) @divFloor(x, y) else null,
                .bit_lshift => if (y >= 0 and y < 32) x << @intCast(y) else null,
                else => null,
            };
        },
        else => null,
    };
}

// ── The CPU: Zig pasted in the program ────────────────────────────────

const Host = struct {
    a: std.mem.Allocator,
    k: *const Kernel,
    out: std.ArrayListUnmanaged(u8) = .empty,
    ind: usize = 2,

    fn w(h: *Host, comptime fmt: []const u8, args: anytype) !void {
        try h.out.appendNTimes(h.a, ' ', h.ind * 4);
        try h.out.print(h.a, fmt, args);
    }
    fn p(h: *Host, comptime fmt: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(h.a, fmt, args);
    }

    fn arrData(h: *Host, ar: Arr) ![]const u8 {
        return if (ar.shared) h.p("s{d}", .{ar.id}) else h.p("p.p{d}.data", .{ar.id});
    }
    /// The element's offset: indices (negative ones from the end) by strides.
    fn offset(h: *Host, ar: Arr, idx: []*Expr) ![]const u8 {
        var s = std.ArrayListUnmanaged(u8).empty;
        for (idx, 0..) |ie, d| {
            const iv = try h.expr(ie);
            const ext = if (ar.shared) try h.p("{d}", .{h.k.shared[ar.id].n}) else try h.p("@as(i64, @intCast(p.p{d}.shape[{d}]))", .{ ar.id, d });
            const ix = try h.p("__zyk_ix({s}, {s})", .{ iv, ext });
            if (d > 0) try s.appendSlice(h.a, " + ");
            if (ar.shared) try s.appendSlice(h.a, ix) else try s.print(h.a, "{s} * p.p{d}.strides[{d}]", .{ ix, ar.id, d });
        }
        return s.items;
    }

    fn lit(h: *Host, t: Ty, v: f64) ![]const u8 {
        if (std.math.isNan(v)) return h.p("std.math.nan({s})", .{t.zig()});
        if (std.math.isInf(v)) return h.p("{s}std.math.inf({s})", .{ if (v < 0) "-" else "", t.zig() });
        return h.p("@as({s}, {e})", .{ t.zig(), v });
    }

    fn expr(h: *Host, e: *const Expr) error{OutOfMemory}![]const u8 {
        const t = e.ty.zig();
        return switch (e.k) {
            .lit_i => |v| h.p("@as({s}, {d})", .{ t, v }),
            .lit_f => |v| h.lit(e.ty, v),
            .lit_b => |v| if (v) "true" else "false",
            .param => |i| h.p("p.p{d}", .{i}),
            .local => |i| h.p("l{d}", .{i}),
            .special => |s| h.p("c.{s}[{d}]", .{ @tagName(s.which), s.axis }),
            .bin => |b| blk: {
                const x = try h.expr(b.a);
                const y = try h.expr(b.b);
                const fl = e.ty.isFloat();
                break :blk switch (b.op) {
                    .add => h.p("({s} {s} {s})", .{ x, if (fl) "+" else "+%", y }),
                    .sub => h.p("({s} {s} {s})", .{ x, if (fl) "-" else "-%", y }),
                    .mul => h.p("({s} {s} {s})", .{ x, if (fl) "*" else "*%", y }),
                    .div => h.p("({s} / {s})", .{ x, y }),
                    .floordiv => if (fl) h.p("@floor({s} / {s})", .{ x, y }) else h.p("__zyk_floordiv({s}, {s})", .{ x, y }),
                    .mod => h.p("__zyk_mod({s}, {s})", .{ x, y }),
                    .pow => unreachable,
                    .min => h.p("@min({s}, {s})", .{ x, y }),
                    .max => h.p("@max({s}, {s})", .{ x, y }),
                    .band => h.p("({s} {s} {s})", .{ x, if (e.ty == .bool) "and" else "&", y }),
                    .bor => h.p("({s} {s} {s})", .{ x, if (e.ty == .bool) "or" else "|", y }),
                    .bxor => h.p("({s} {s} {s})", .{ x, if (e.ty == .bool) "!=" else "^", y }),
                    .shl => h.p("__zyk_shl({s}, {s})", .{ x, y }),
                    .shr => h.p("__zyk_shr({s}, {s})", .{ x, y }),
                };
            },
            .cmp => |c| h.p("({s} {s} {s})", .{ try h.expr(c.a), switch (c.op) {
                .lt => "<",
                .le => "<=",
                .gt => ">",
                .ge => ">=",
                .eq => "==",
                .ne => "!=",
            }, try h.expr(c.b) }),
            .neg => |x| h.p("({s}{s})", .{ if (e.ty.isFloat()) "-" else "0 -% ", try h.expr(x) }),
            .not => |x| h.p("(!{s})", .{try h.expr(x)}),
            .bnot => |x| h.p("(~{s})", .{try h.expr(x)}),
            .and_ => |xs| h.p("({s} and {s})", .{ try h.expr(xs[0]), try h.expr(xs[1]) }),
            .or_ => |xs| h.p("({s} or {s})", .{ try h.expr(xs[0]), try h.expr(xs[1]) }),
            .select => |xs| h.p("(if ({s}) {s} else {s})", .{ try h.expr(xs[0]), try h.expr(xs[1]), try h.expr(xs[2]) }),
            .call1 => |c| blk: {
                const x = try h.expr(c.a);
                break :blk switch (c.f) {
                    .sqrt, .exp, .exp2, .log, .log2, .log10, .sin, .cos, .tan, .floor, .ceil, .trunc => h.p("@{s}({s})", .{ @tagName(c.f), x }),
                    .abs => if (e.ty.isFloat()) h.p("@abs({s})", .{x}) else h.p("__zyk_iabs({s})", .{x}),
                    .asin, .acos, .atan, .sinh, .cosh, .tanh => h.p("std.math.{s}({s})", .{ @tagName(c.f), x }),
                };
            },
            .call2 => |c| blk: {
                const x = try h.expr(c.a);
                const y = try h.expr(c.b);
                break :blk switch (c.f) {
                    .atan2 => h.p("std.math.atan2({s}, {s})", .{ x, y }),
                    .pow => h.p("__zyk_pow({s}, {s})", .{ x, y }),
                    .hypot => h.p("std.math.hypot({s}, {s})", .{ x, y }),
                    .fmod => h.p("@rem({s}, {s})", .{ x, y }),
                    .copysign => h.p("std.math.copysign({s}, {s})", .{ x, y }),
                };
            },
            .cast => |x| blk: {
                const s = try h.expr(x);
                const from = x.ty;
                const to = e.ty;
                if (from == .bool) break :blk if (to.isFloat()) h.p("@as({s}, @floatFromInt(@intFromBool({s})))", .{ t, s }) else h.p("@as({s}, @intFromBool({s}))", .{ t, s });
                if (to == .bool) break :blk h.p("({s} != 0)", .{s});
                if (from.isFloat() and to.isFloat()) break :blk h.p("@as({s}, @floatCast({s}))", .{ t, s });
                if (from.isFloat()) break :blk h.p("__zyk_f2i({s}, {s})", .{ t, s });
                if (to.isFloat()) break :blk h.p("@as({s}, @floatFromInt({s}))", .{ t, s });
                break :blk h.p("@as({s}, @truncate({s}))", .{ t, s });
            },
            .load => |l| h.p("{s}[@intCast({s})]", .{ try h.arrData(l.arr), try h.offset(l.arr, l.idx) }),
            .shape => |s| if (s.arr.shared) h.p("@as(i64, {d})", .{h.k.shared[s.arr.id].n}) else h.p("@as(i64, @intCast(p.p{d}.shape[{d}]))", .{ s.arr.id, s.axis }),
            .atomic => |at| h.p("@atomicRmw({s}, &{s}[@intCast({s})], .{s}, {s}, .monotonic)", .{ t, try h.arrData(at.arr), try h.offset(at.arr, at.idx), switch (at.op) {
                .add => "Add",
                .sub => "Sub",
                .min => "Min",
                .max => "Max",
                .exchange => "Xchg",
            }, try h.expr(at.val) }),
        };
    }

    fn stmts(h: *Host, ss: []const Stmt) error{OutOfMemory}!void {
        for (ss) |s| try h.stmt(s);
    }

    fn stmt(h: *Host, s: Stmt) error{OutOfMemory}!void {
        switch (s) {
            .set => |x| try h.w("l{d} = {s};\n", .{ x.local, try h.expr(x.val) }),
            .store => |x| try h.w("{s}[@intCast({s})] = {s};\n", .{ try h.arrData(x.arr), try h.offset(x.arr, x.idx), try h.expr(x.val) }),
            .if_ => |x| {
                try h.w("if ({s}) {{\n", .{try h.expr(x.cond)});
                h.ind += 1;
                try h.stmts(x.then);
                h.ind -= 1;
                if (x.els.len > 0) {
                    try h.w("}} else {{\n", .{});
                    h.ind += 1;
                    try h.stmts(x.els);
                    h.ind -= 1;
                }
                try h.w("}}\n", .{});
            },
            .range => |x| {
                try h.w("{{\n", .{});
                h.ind += 1;
                try h.w("var it: i64 = {s};\n", .{try h.expr(x.start)});
                try h.w("const stop: i64 = {s};\n", .{try h.expr(x.stop)});
                try h.w("const step: i64 = {s};\n", .{try h.expr(x.step)});
                try h.w("while (if (step > 0) it < stop else it > stop) : (it += step) {{\n", .{});
                h.ind += 1;
                try h.w("l{d} = it;\n", .{x.local});
                try h.stmts(x.body);
                h.ind -= 1;
                try h.w("}}\n", .{});
                h.ind -= 1;
                try h.w("}}\n", .{});
            },
            .while_ => |x| {
                try h.w("while ({s}) {{\n", .{try h.expr(x.cond)});
                h.ind += 1;
                try h.stmts(x.body);
                h.ind -= 1;
                try h.w("}}\n", .{});
            },
            .brk => try h.w("break;\n", .{}),
            .cont => try h.w("continue;\n", .{}),
            .ret => try h.w("return;\n", .{}),
            .sync => try h.w("c.sync();\n", .{}),
            .eval => |x| try h.w("_ = {s};\n", .{try h.expr(x)}),
        }
    }
};

fn markWritten(ss: []const Stmt, wr: []bool) void {
    for (ss) |st| switch (st) {
        .store => |x| {
            if (!x.arr.shared) wr[x.arr.id] = true;
            markExpr(x.val, wr);
            for (x.idx) |e| markExpr(e, wr);
        },
        .set => |x| markExpr(x.val, wr),
        .if_ => |x| {
            markExpr(x.cond, wr);
            markWritten(x.then, wr);
            markWritten(x.els, wr);
        },
        .range => |x| markWritten(x.body, wr),
        .while_ => |x| {
            markExpr(x.cond, wr);
            markWritten(x.body, wr);
        },
        .eval => |x| markExpr(x, wr),
        else => {},
    };
}
/// Atomics write too, wherever they are.
fn markExpr(e: *const Expr, wr: []bool) void {
    switch (e.k) {
        .atomic => |at| {
            if (!at.arr.shared) wr[at.arr.id] = true;
            markExpr(at.val, wr);
            for (at.idx) |x| markExpr(x, wr);
        },
        .bin => |b| {
            markExpr(b.a, wr);
            markExpr(b.b, wr);
        },
        .cmp => |c| {
            markExpr(c.a, wr);
            markExpr(c.b, wr);
        },
        .neg, .not, .bnot, .cast => |x| markExpr(x, wr),
        .and_, .or_ => |xs| for (xs) |x| markExpr(x, wr),
        .select => |xs| for (xs) |x| markExpr(x, wr),
        .call1 => |c| markExpr(c.a, wr),
        .call2 => |c| {
            markExpr(c.a, wr);
            markExpr(c.b, wr);
        },
        .load => |l| for (l.idx) |x| markExpr(x, wr),
        else => {},
    }
}

/// The kernel as a Zig struct for the CPU runtime (rt_gpu_launch.zig):
/// `P` (its parameters), `run` (one thread), and what the launch needs.
pub fn emitHost(a: std.mem.Allocator, k: *const Kernel) ![]const u8 {
    var h = Host{ .a = a, .k = k };
    try h.out.print(a, "const __zyk_{s} = struct {{\n", .{k.name});
    try h.out.print(a, "    pub const name = \"{s}\";\n    pub const py_name = \"{s}\";\n", .{ k.name, ast.displayName(k.py_name) });
    try h.out.print(a, "    pub const uses_sync = {};\n", .{k.uses_sync});
    try h.out.print(a, "    pub const on_cuda = {};\n    pub const on_metal = {};\n", .{ @import("gpu_kernel_llvm.zig").supported(k), @import("gpu_kernel_text.zig").supportedMetal(k) });
    // Vulkan: the SPIR-V itself, in the program.
    const ks = @import("gpu_kernel_spirv.zig");
    try h.out.appendSlice(a, "    pub const spirv = [_]u32{");
    if (ks.supported(k)) {
        const words = try ks.emit(a, k);
        for (words, 0..) |wd, i| try h.out.print(a, "{s}0x{x}", .{ if (i > 0) "," else "", wd });
    }
    try h.out.appendSlice(a, "};\n");
    // The arrays the kernel writes: the ones that come back from the GPU.
    const wr = try a.alloc(bool, k.params.len);
    @memset(wr, false);
    markWritten(k.body, wr);
    try h.out.appendSlice(a, "    pub const written = [_]bool{");
    for (wr, 0..) |x, i| try h.out.print(a, "{s}{}", .{ if (i > 0) ", " else "", x });
    try h.out.appendSlice(a, "};\n");
    try h.out.appendSlice(a, "    pub const shared_bytes = [_]usize{");
    for (k.shared, 0..) |s, i| try h.out.print(a, "{s}{d}", .{ if (i > 0) ", " else "", s.n * s.ty.bytes() });
    try h.out.appendSlice(a, "};\n    pub const P = struct {\n");
    for (k.params, 0..) |p, i| {
        if (p.ndim > 0) try h.out.print(a, "        p{d}: ZyNd({s}, {d}),\n", .{ i, p.ty.zig(), p.ndim }) else try h.out.print(a, "        p{d}: {s},\n", .{ i, p.ty.zig() });
    }
    try h.out.appendSlice(a, "    };\n");
    try h.out.appendSlice(a, "    pub fn run(c: *const __ZyGpuCtx, p: *const P) void {\n");
    try h.out.appendSlice(a, "        _ = &c;\n        _ = &p;\n");
    for (k.locals, 0..) |l, i| try h.out.print(a, "        var l{d}: {s} = {s};\n        _ = &l{d};\n", .{ i, l.ty.zig(), if (l.ty == .bool) "false" else "0", i });
    for (k.shared, 0..) |s, i| try h.out.print(a, "        const s{d}: [*]{s} = @ptrCast(@alignCast(c.shared[{d}]));\n", .{ i, s.ty.zig(), i });
    try h.stmts(k.body);
    try h.out.appendSlice(a, "    }\n");
    try h.out.appendSlice(a, "};\n");
    return h.out.items;
}
