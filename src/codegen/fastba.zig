//! Native `bytearray` + `i64` loop cloning (`__zba`) with upfront bounds-check
//! elimination.
//!
//! Functions operating over `bytearray`/`bytes` buffers and `int` dimensions
//! (e.g. 2D image filters, stencils, byte convolutions) normally box every
//! pixel read (`src.get(i)` -> `ZyInt`) and check bounds + overflow on every
//! operation. When a function's loops have affine linear indexing into byte
//! buffers and bounded byte arithmetic, we emit a native `[]u8` + `i64` fast
//! path guarded ONCE before any buffer write (zero mutations before the guard,
//! falling back to `<name>__zs` if any bound or invariant is violated).

const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const mono = @import("../mono.zig");
const cg = @import("mod.zig");
const exceptions = @import("exceptions.zig");

const Node = ast.Node;
const Type = types.Type;
const Codegen = cg.Codegen;
const CodegenError = cg.CodegenError;

pub const ba_suffix = "__zba";
pub const slow_suffix = "__zs";

/// Linear offset of an index expression relative to `i = y * w + x`:
/// `idx == (y + dy) * w + (x + dx)`.
const StencilOff = struct { dy: i64, dx: i64 };

/// Extracted structure of a 2D byte-stencil loop:
/// ```python
/// for y in range(lo_y, w - margin_y):
///     for x in range(lo_x, w - margin_x):
///         i = y * w + x
///         s = <weighted sum of src[i + dy*w + dx]>
///         dst[i] = s >> shift
/// ```
/// (Generalized to any sequence of local integer bindings, linear byte reads
/// with constant (dy, dx) offsets, and byte writes in the inner loop.)
const KernelInfo = struct {
    outer_var: []const u8,
    inner_var: []const u8,
    w_param: []const u8,
    lo_y: i64,
    margin_y: i64, // hi_y = w - margin_y
    lo_x: i64,
    margin_x: i64, // hi_x = w - margin_x
    min_dy: i64,
    max_dy: i64,
    min_dx: i64,
    max_dx: i64,
    idx_var: ?[]const u8, // optional `i = y * w + x`
    body_start: usize, // index in inner body after `i = y * w + x`
    inner_body: []*Node,
    ba_params: []const []const u8,
};

pub fn computeEligible(self: *Codegen, out: *std.StringHashMap(void)) CodegenError!void {
    for (self.m.instances.items) |inst| {
        if (try analyze(self, inst) != null) try out.put(inst.mangled_name, {});
    }
}

fn isBoxedInt(t: ?*Type) bool {
    const ty = t orelse return false;
    return ty.kind == .int and ty.int.boxed;
}

fn matchRangeW(iter: *Node, w_name: []const u8) ?struct { lo: i64, margin: i64 } {
    if (iter.kind != .call or iter.data.call.callee.kind != .identifier) return null;
    if (!std.mem.eql(u8, iter.data.call.callee.data.identifier.name, "range")) return null;
    if (iter.data.call.kwargs.len != 0 or iter.data.call.star_args != null) return null;
    const ra = iter.data.call.args;
    if (ra.len < 1 or ra.len > 2) return null;
    const lo: i64 = if (ra.len == 2) blk: {
        if (ra[0].kind != .int_literal) return null;
        const v = ra[0].data.int_literal.value;
        if (v < 0 or v > 1024) return null;
        break :blk @intCast(v);
    } else 0;
    const hi = if (ra.len == 2) ra[1] else ra[0];
    if (hi.kind == .identifier and std.mem.eql(u8, hi.data.identifier.name, w_name)) {
        return .{ .lo = lo, .margin = 0 };
    }
    if (hi.kind == .binary_op and hi.data.binary_op.op == .sub and
        hi.data.binary_op.left.kind == .identifier and std.mem.eql(u8, hi.data.binary_op.left.data.identifier.name, w_name) and
        hi.data.binary_op.right.kind == .int_literal)
    {
        const m = hi.data.binary_op.right.data.int_literal.value;
        if (m < 0 or m > 1024) return null;
        return .{ .lo = lo, .margin = @intCast(m) };
    }
    return null;
}

/// Match `y * w + x` or `x + y * w`.
fn matchLinearIdx(e: *Node, y: []const u8, x: []const u8, w: []const u8) bool {
    if (e.kind != .binary_op or e.data.binary_op.op != .add) return false;
    const l = e.data.binary_op.left;
    const r = e.data.binary_op.right;
    if (r.kind == .identifier and std.mem.eql(u8, r.data.identifier.name, x) and isMulPair(l, y, w)) return true;
    if (l.kind == .identifier and std.mem.eql(u8, l.data.identifier.name, x) and isMulPair(r, y, w)) return true;
    return false;
}

fn isMulPair(e: *Node, a: []const u8, b: []const u8) bool {
    if (e.kind != .binary_op or e.data.binary_op.op != .mul) return false;
    const l = e.data.binary_op.left;
    const r = e.data.binary_op.right;
    if (l.kind != .identifier or r.kind != .identifier) return false;
    return (std.mem.eql(u8, l.data.identifier.name, a) and std.mem.eql(u8, r.data.identifier.name, b)) or
        (std.mem.eql(u8, l.data.identifier.name, b) and std.mem.eql(u8, r.data.identifier.name, a));
}

/// Extract `(dy, dx)` offset from an index expression relative to `idx_var`
/// (`i`, `i - w - 1`, `i + w + 1`, `i - 1`, `i + 1`, `y * w + x + c`, ...).
fn extractStencilOff(e: *Node, idx_var: ?[]const u8, y: []const u8, x: []const u8, w: []const u8) ?StencilOff {
    if (idx_var) |iv| {
        if (e.kind == .identifier and std.mem.eql(u8, e.data.identifier.name, iv)) return .{ .dy = 0, .dx = 0 };
    }
    if (matchLinearIdx(e, y, x, w)) return .{ .dy = 0, .dx = 0 };
    if (e.kind == .binary_op and (e.data.binary_op.op == .add or e.data.binary_op.op == .sub)) {
        const sign: i64 = if (e.data.binary_op.op == .add) 1 else -1;
        const base = extractStencilOff(e.data.binary_op.left, idx_var, y, x, w) orelse return null;
        const r = e.data.binary_op.right;
        if (r.kind == .int_literal) {
            const v = r.data.int_literal.value;
            if (v < -1024 or v > 1024) return null;
            return .{ .dy = base.dy, .dx = base.dx + sign * @as(i64, @intCast(v)) };
        }
        if (r.kind == .identifier and std.mem.eql(u8, r.data.identifier.name, w)) {
            return .{ .dy = base.dy + sign, .dx = base.dx };
        }
        return null;
    }
    return null;
}

/// Compute an upper bound on `|expr|` (in i64) when every bytearray read is in
/// `[0, 255]`, and simultaneously record `(min/max dy, min/max dx)` of every
/// bytearray read. Returns null if the expression is unsupported or may
/// overflow 30-bit safety bounds.
const BoundsAcc = struct {
    min_dy: i64 = 0,
    max_dy: i64 = 0,
    min_dx: i64 = 0,
    max_dx: i64 = 0,
    locals: *std.StringHashMap(i64),
    ba_set: *const std.StringHashMap(void),
    idx_var: ?[]const u8,
    y: []const u8,
    x: []const u8,
    w: []const u8,
};

fn exprMaxAbs(e: *Node, acc: *BoundsAcc) ?i64 {
    switch (e.kind) {
        .int_literal => {
            const v = e.data.int_literal.value;
            if (v < -1000000 or v > 1000000) return null;
            return @intCast(@abs(v));
        },
        .identifier => return acc.locals.get(e.data.identifier.name),
        .index => {
            const ix = e.data.index;
            if (ix.target.kind != .identifier or !acc.ba_set.contains(ix.target.data.identifier.name)) return null;
            const off = extractStencilOff(ix.index, acc.idx_var, acc.y, acc.x, acc.w) orelse return null;
            acc.min_dy = @min(acc.min_dy, off.dy);
            acc.max_dy = @max(acc.max_dy, off.dy);
            acc.min_dx = @min(acc.min_dx, off.dx);
            acc.max_dx = @max(acc.max_dx, off.dx);
            return 255;
        },
        .binary_op => {
            const b = e.data.binary_op;
            const l = exprMaxAbs(b.left, acc) orelse return null;
            const r = exprMaxAbs(b.right, acc) orelse return null;
            const res: i128 = switch (b.op) {
                .add, .sub => @as(i128, l) + @as(i128, r),
                .mul => @as(i128, l) * @as(i128, r),
                .bit_rshift => blk: {
                    if (b.right.kind != .int_literal) return null;
                    const sh = b.right.data.int_literal.value;
                    if (sh < 0 or sh > 30) return null;
                    break :blk @as(i128, l) >> @as(u6, @intCast(sh));
                },
                .bit_and => @min(l, r),
                .floordiv => blk: {
                    if (b.right.kind != .int_literal or b.right.data.int_literal.value <= 0) return null;
                    break :blk @divTrunc(@as(i128, l), b.right.data.int_literal.value);
                },
                else => return null,
            };
            if (res > (1 << 30)) return null;
            return @intCast(res);
        },
        else => return null,
    }
}

/// True when `e` is guaranteed to be non-negative (all terms added/multiplied/shifted
/// from non-negative literals and byte reads).
fn exprNonNeg(e: *Node, nonneg: *const std.StringHashMap(void), ba_set: *const std.StringHashMap(void)) bool {
    return switch (e.kind) {
        .int_literal => e.data.int_literal.value >= 0,
        .identifier => nonneg.contains(e.data.identifier.name),
        .index => e.data.index.target.kind == .identifier and ba_set.contains(e.data.index.target.data.identifier.name),
        .binary_op => switch (e.data.binary_op.op) {
            .add, .mul, .bit_rshift, .bit_and, .floordiv => exprNonNeg(e.data.binary_op.left, nonneg, ba_set) and exprNonNeg(e.data.binary_op.right, nonneg, ba_set),
            else => false,
        },
        else => false,
    };
}

fn analyze(self: *Codegen, inst: mono.Instance) CodegenError!?KernelInfo {
    if (std.mem.eql(u8, inst.base_name, "main")) return null;
    if (inst.ret.kind != .void and inst.ret.kind != .none) return null;
    if (std.mem.eql(u8, inst.mangled_name, "__zy_dead")) return null;
    if (self.fast_funcs) |ff| if (ff.contains(inst.mangled_name)) return null;
    if (self.fast_u64_funcs) |fu| if (fu.contains(inst.mangled_name)) return null;
    if (self.m.funcs.get(inst.base_name)) |fd| {
        if (fd.kind == .function_def) {
            const fdef = fd.data.function_def;
            if (fdef.decorators.len > 0 or fdef.is_generator or fdef.is_async) return null;
            if (cg.externSymbol(fdef) != null) return null;
        }
    }
    // Require bytearray/bytes params plus exactly one boxed int dimension param `w`.
    var ba_list = std.ArrayList([]const u8).empty;
    var ba_set = std.StringHashMap(void).init(self.arena);
    var w_param: ?[]const u8 = null;
    var has_mut_ba = false;
    for (inst.params) |p| {
        if (p.ty.kind == .bytearray) {
            has_mut_ba = true;
            try ba_list.append(self.arena, p.name);
            try ba_set.put(p.name, {});
        } else if (p.ty.kind == .bytes) {
            try ba_list.append(self.arena, p.name);
            try ba_set.put(p.name, {});
        } else if (isBoxedInt(p.ty)) {
            if (w_param != null) return null;
            w_param = p.name;
        } else return null;
    }
    if (!has_mut_ba or w_param == null) return null;
    const w = w_param.?;

    // Skip leading docstring if any.
    var body = inst.body;
    if (body.len >= 1 and body[0].kind == .expr_stmt and body[0].data.expr_stmt.expr.kind == .string_literal) {
        body = body[1..];
    }
    if (body.len != 1 or body[0].kind != .for_stmt) return null;
    const outer = body[0].data.for_stmt;
    if (outer.orelse_body != null or outer.body.len != 1 or outer.body[0].kind != .for_stmt) return null;
    const inner = outer.body[0].data.for_stmt;
    if (inner.orelse_body != null or inner.body.len == 0) return null;
    if (std.mem.eql(u8, outer.var_name, inner.var_name)) return null;

    const ry = matchRangeW(outer.iter, w) orelse return null;
    const rx = matchRangeW(inner.iter, w) orelse return null;

    var idx_var: ?[]const u8 = null;
    var start_i: usize = 0;
    if (inner.body[0].kind == .assign and inner.body[0].data.assign.target_node == null and
        inner.body[0].data.assign.extra_targets.len == 0 and
        matchLinearIdx(inner.body[0].data.assign.value, outer.var_name, inner.var_name, w))
    {
        idx_var = inner.body[0].data.assign.target;
        start_i = 1;
    }
    if (start_i >= inner.body.len) return null;

    var locals_max = std.StringHashMap(i64).init(self.arena);
    var locals_nn = std.StringHashMap(void).init(self.arena);
    var acc = BoundsAcc{
        .locals = &locals_max,
        .ba_set = &ba_set,
        .idx_var = idx_var,
        .y = outer.var_name,
        .x = inner.var_name,
        .w = w,
    };
    var has_write = false;
    for (inner.body[start_i..]) |st| {
        if (st.kind != .assign or st.data.assign.extra_targets.len != 0) return null;
        const a = st.data.assign;
        if (a.target_node) |tn| {
            if (tn.kind != .index or tn.data.index.target.kind != .identifier) return null;
            const bname = tn.data.index.target.data.identifier.name;
            // Must be a mutable bytearray param.
            var is_mut = false;
            for (inst.params) |p| if (p.ty.kind == .bytearray and std.mem.eql(u8, p.name, bname)) {
                is_mut = true;
            };
            if (!is_mut) return null;
            const off = extractStencilOff(tn.data.index.index, idx_var, outer.var_name, inner.var_name, w) orelse return null;
            acc.min_dy = @min(acc.min_dy, off.dy);
            acc.max_dy = @max(acc.max_dy, off.dy);
            acc.min_dx = @min(acc.min_dx, off.dx);
            acc.max_dx = @max(acc.max_dx, off.dx);
            const mv = exprMaxAbs(a.value, &acc) orelse return null;
            if (mv > 255 or !exprNonNeg(a.value, &locals_nn, &ba_set)) return null;
            has_write = true;
        } else {
            if (a.target.len == 0 or ba_set.contains(a.target)) return null;
            if (std.mem.eql(u8, a.target, outer.var_name) or std.mem.eql(u8, a.target, inner.var_name) or std.mem.eql(u8, a.target, w)) return null;
            if (idx_var) |iv| if (std.mem.eql(u8, a.target, iv)) return null;
            if (locals_max.contains(a.target)) return null;
            const mv = exprMaxAbs(a.value, &acc) orelse return null;
            try locals_max.put(a.target, mv);
            if (exprNonNeg(a.value, &locals_nn, &ba_set)) try locals_nn.put(a.target, {});
        }
    }
    if (!has_write) return null;
    // Check that the stencil fits inside `[0, w) x [0, w)` for the loop ranges!
    if (ry.lo + acc.min_dy < 0) return null;
    if (rx.lo + acc.min_dx < 0) return null;
    if (acc.max_dy > ry.margin) return null;
    if (acc.max_dx > rx.margin) return null;

    return .{
        .outer_var = outer.var_name,
        .inner_var = inner.var_name,
        .w_param = w,
        .lo_y = ry.lo,
        .margin_y = ry.margin,
        .lo_x = rx.lo,
        .margin_x = rx.margin,
        .min_dy = acc.min_dy,
        .max_dy = acc.max_dy,
        .min_dx = acc.min_dx,
        .max_dx = acc.max_dx,
        .idx_var = idx_var,
        .body_start = start_i,
        .inner_body = inner.body,
        .ba_params = ba_list.items,
    };
}

pub fn emitCloneAndWrapper(self: *Codegen, inst: mono.Instance) CodegenError!void {
    const k = (try analyze(self, inst)).?;
    const raises = exceptions.funcRaises(self, inst.mangled_name);
    const ret_sig: []const u8 = if (raises) "__zy_RErr!void" else "void";

    // Native unchecked inner kernel taking raw slices and `w: usize`.
    try self.w("fn {s}" ++ ba_suffix ++ "(", .{inst.mangled_name});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        if (p.ty.kind == .bytearray) {
            try self.w("zba_{s}: []u8", .{p.name});
        } else if (p.ty.kind == .bytes) {
            try self.w("zba_{s}: []const u8", .{p.name});
        } else {
            try self.w("zba_{s}: usize", .{p.name});
        }
    }
    try self.ws(") void {\n");
    for (inst.params) |p| try self.w("    _ = &zba_{s};\n", .{p.name});
    try self.w("    const __w = zba_{s};\n", .{k.w_param});
    try self.w("    if (__w <= {d} or __w <= {d}) return;\n", .{ k.lo_y + k.margin_y, k.lo_x + k.margin_x });
    try self.w("    const __ye: usize = __w - {d};\n    const __xe: usize = __w - {d};\n", .{ k.margin_y, k.margin_x });
    try self.w("    var __y: usize = {d};\n    while (__y < __ye) : (__y += 1) {{\n", .{k.lo_y});
    try self.ws("        const __row: usize = __y * __w;\n");
    try self.w("        var __x: usize = {d};\n        while (__x < __xe) : (__x += 1) {{\n", .{k.lo_x});
    try self.ws("            const __idx: usize = __row + __x;\n            _ = &__idx;\n");
    for (k.inner_body[k.body_start..]) |st| {
        const a = st.data.assign;
        if (a.target_node) |tn| {
            const bname = tn.data.index.target.data.identifier.name;
            const off = extractStencilOff(tn.data.index.index, k.idx_var, k.outer_var, k.inner_var, k.w_param).?;
            try self.w("            zba_{s}[", .{bname});
            try emitOffsetIdx(self, off);
            try self.ws("] = @intCast(");
            try emitKernelExpr(self, a.value, k);
            try self.ws(");\n");
        } else {
            try self.w("            const zl_{s}: i64 = ", .{a.target});
            try emitKernelExpr(self, a.value, k);
            try self.ws(";\n");
        }
    }
    try self.ws("        }\n    }\n}\n\n");

    // Wrapper: checks upfront that `w` is a non-negative small int <= 46340 and
    // every buffer has length >= w * w (zero writes performed before the check!).
    try self.w("fn {s}(", .{inst.mangled_name});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        const tn = try self.paramTypeName(p.ty);
        try self.w("{s}: {s}", .{ try self.sanitizeIdent(p.name), tn });
    }
    try self.w(") {s} {{\n", .{ret_sig});
    const wn = try self.sanitizeIdent(k.w_param);
    try self.w("    if (!{s}.isBig()) {{\n", .{wn});
    try self.w("        const __wi = {s}.small();\n", .{wn});
    try self.ws("        if (__wi >= 0 and __wi <= 46340) {\n");
    try self.ws("            const __wu: usize = @intCast(__wi);\n");
    try self.ws("            const __need: usize = __wu * __wu;\n");
    try self.ws("            if (");
    var first = true;
    for (inst.params) |p| {
        if (p.ty.kind != .bytearray and p.ty.kind != .bytes) continue;
        if (!first) try self.ws(" and ");
        first = false;
        const pn = try self.sanitizeIdent(p.name);
        if (p.ty.kind == .bytearray) {
            try self.w("{s}.items.items.len >= __need", .{pn});
        } else {
            try self.w("{s}.data.len >= __need", .{pn});
        }
    }
    try self.w(") {{\n                {s}" ++ ba_suffix ++ "(", .{inst.mangled_name});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        const pn = try self.sanitizeIdent(p.name);
        if (p.ty.kind == .bytearray) {
            try self.w("{s}.items.items", .{pn});
        } else if (p.ty.kind == .bytes) {
            try self.w("{s}.data", .{pn});
        } else {
            try self.ws("__wu");
        }
    }
    try self.ws(");\n                return;\n            }\n        }\n    }\n");
    try self.w("    return {s}" ++ slow_suffix ++ "(", .{inst.mangled_name});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        try self.ws(try self.sanitizeIdent(p.name));
    }
    try self.ws(");\n}\n\n");
}

fn emitOffsetIdx(self: *Codegen, off: StencilOff) CodegenError!void {
    try self.ws("__idx");
    if (off.dy > 0) {
        if (off.dy == 1) try self.ws(" + __w") else try self.w(" + {d} * __w", .{off.dy});
    } else if (off.dy < 0) {
        if (off.dy == -1) try self.ws(" - __w") else try self.w(" - {d} * __w", .{-off.dy});
    }
    if (off.dx > 0) {
        try self.w(" + {d}", .{off.dx});
    } else if (off.dx < 0) {
        try self.w(" - {d}", .{-off.dx});
    }
}

fn emitKernelExpr(self: *Codegen, e: *Node, k: KernelInfo) CodegenError!void {
    switch (e.kind) {
        .int_literal => try self.w("@as(i64, {d})", .{e.data.int_literal.value}),
        .identifier => try self.w("zl_{s}", .{e.data.identifier.name}),
        .index => {
            const ix = e.data.index;
            const bname = ix.target.data.identifier.name;
            const off = extractStencilOff(ix.index, k.idx_var, k.outer_var, k.inner_var, k.w_param).?;
            try self.w("@as(i64, zba_{s}[", .{bname});
            try emitOffsetIdx(self, off);
            try self.ws("])");
        },
        .binary_op => {
            const b = e.data.binary_op;
            if (b.op == .bit_rshift) {
                try self.ws("(");
                try emitKernelExpr(self, b.left, k);
                try self.w(" >> {d})", .{@as(u6, @intCast(b.right.data.int_literal.value))});
                return;
            }
            if (b.op == .floordiv) {
                try self.ws("@divFloor(");
                try emitKernelExpr(self, b.left, k);
                try self.ws(", ");
                try emitKernelExpr(self, b.right, k);
                try self.ws(")");
                return;
            }
            const sym: []const u8 = switch (b.op) {
                .add => "+",
                .sub => "-",
                .mul => "*",
                .bit_and => "&",
                else => unreachable,
            };
            try self.ws("(");
            try emitKernelExpr(self, b.left, k);
            try self.w(" {s} ", .{sym});
            try emitKernelExpr(self, b.right, k);
            try self.ws(")");
        },
        else => return error.UnsupportedConstruct,
    }
}
