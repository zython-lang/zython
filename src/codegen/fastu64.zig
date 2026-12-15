//! Native 64-bit unsigned integer cloning (`__zu`), read-only module integer
//! constant propagation, masked 64-bit arithmetic, and local `u64` variable
//! unboxing.
//!
//! Python's arbitrary-precision `int` uses a 63-bit signed small representation
//! (`ZyInt`), so 64-bit unsigned bit-twiddling (`x ^= (x << 13) & 0xFFFFFFFFFFFFFFFF`,
//! FNV-1a hashes, LCGs, checksums) allocates heap big-ints for 75% of all
//! values. When analysis proves that a function or local variable stays within
//! `[0, 2^64)` (or an expression is masked by a constant in `[0, 2^64)`), we
//! compute directly in raw `u64` registers with exact Python semantics and
//! zero heap allocations.

const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const mono = @import("../mono.zig");
const cg = @import("mod.zig");
const Scope = @import("scope.zig").Scope;
const exceptions = @import("exceptions.zig");
const expr_mod = @import("expr.zig");

const Node = ast.Node;
const Type = types.Type;
const Codegen = cg.Codegen;
const CodegenError = cg.CodegenError;

pub const u64_suffix = "__zu";
pub const slow_suffix = "__zs";

const u64_max_i128: i128 = std.math.maxInt(u64);
const small_max_i128: i128 = (@as(i128, 1) << 62) - 1;

// ---------------------------------------------------------------------------
// Read-only module integer constants
// ---------------------------------------------------------------------------

/// Collect module-level scalar integer constants (`M = 0xFFFFFFFFFFFFFFFF`,
/// `PASSES = 16`, ...) that are unconditionally assigned once at top level and
/// never mutated or declared `global` anywhere in the program.
pub fn collectModuleIntConsts(
    self: *Codegen,
    program: *Node,
    keep_consts: bool,
    out: *std.StringHashMap(i128),
) CodegenError!void {
    if (keep_consts) return;
    var declared_global = std.StringHashMap(void).init(self.arena);
    var bad = std.StringHashMap(void).init(self.arena);

    // Any name declared `global` inside any function/method may be mutated.
    for (program.data.program.body) |st| {
        if (st.kind == .function_def) try self.collectGlobalNames(st.data.function_def.body, &declared_global);
        if (st.kind == .class_def) for (st.data.class_def.methods) |m| {
            if (m.kind == .function_def) try self.collectGlobalNames(m.data.function_def.body, &declared_global);
        };
    }

    // Walk top-level statements (outside module blocks too, skipping nested
    // control flow for writes and disqualifying any name written more than
    // once or inside a conditional/loop/try block).
    var seen_top = std.StringHashMap(i128).init(self.arena);
    var in_module = false;
    for (program.data.program.body) |st| {
        if (st.kind == .expr_stmt and st.data.expr_stmt.expr.kind == .string_literal) {
            const sv = st.data.expr_stmt.expr.data.string_literal.value;
            if (std.mem.startsWith(u8, sv, "\x00module:")) {
                in_module = true;
                continue;
            }
            if (std.mem.startsWith(u8, sv, "\x00endmodule:")) {
                in_module = false;
                continue;
            }
        }
        if (in_module) continue;
        switch (st.kind) {
            .function_def, .class_def => {},
            .assign => {
                const a = st.data.assign;
                if (a.target_node == null and a.extra_targets.len == 0 and a.type_annot == null and a.target.len > 0) {
                    if (literalI128(a.value)) |val| {
                        if (seen_top.contains(a.target)) {
                            try bad.put(a.target, {});
                        } else {
                            try seen_top.put(a.target, val);
                        }
                    } else {
                        try bad.put(a.target, {});
                    }
                } else {
                    if (a.target.len > 0) try bad.put(a.target, {});
                    for (a.extra_targets) |et| if (et.kind == .identifier) try bad.put(et.data.identifier.name, {});
                }
            },
            else => try markTopWrites(self.arena, st, &bad),
        }
    }

    var it = seen_top.iterator();
    while (it.next()) |e| {
        const nm = e.key_ptr.*;
        if (bad.contains(nm) or declared_global.contains(nm)) continue;
        try out.put(nm, e.value_ptr.*);
    }
}

fn markTopWrites(a: std.mem.Allocator, st: *Node, bad: *std.StringHashMap(void)) CodegenError!void {
    switch (st.kind) {
        .assign => {
            if (st.data.assign.target.len > 0) try bad.put(st.data.assign.target, {});
            for (st.data.assign.extra_targets) |et| if (et.kind == .identifier) try bad.put(et.data.identifier.name, {});
        },
        .aug_assign => if (st.data.aug_assign.target.len > 0) try bad.put(st.data.aug_assign.target, {}),
        .tuple_unpack => for (st.data.tuple_unpack.targets) |t| if (t.len > 0) try bad.put(t, {}),
        .del_stmt => if (st.data.del_stmt.target.kind == .identifier) try bad.put(st.data.del_stmt.target.data.identifier.name, {}),
        .if_stmt => {
            for (st.data.if_stmt.then_body) |x| try markTopWrites(a, x, bad);
            if (st.data.if_stmt.else_body) |eb| for (eb) |x| try markTopWrites(a, x, bad);
        },
        .for_stmt => {
            if (st.data.for_stmt.var_name.len > 0) try bad.put(st.data.for_stmt.var_name, {});
            for (st.data.for_stmt.body) |x| try markTopWrites(a, x, bad);
            if (st.data.for_stmt.orelse_body) |ob| for (ob) |x| try markTopWrites(a, x, bad);
        },
        .while_stmt => {
            for (st.data.while_stmt.body) |x| try markTopWrites(a, x, bad);
            if (st.data.while_stmt.orelse_body) |ob| for (ob) |x| try markTopWrites(a, x, bad);
        },
        .with_stmt => {
            for (st.data.with_stmt.items) |it| if (it.var_name) |vn| try bad.put(vn, {});
            for (st.data.with_stmt.body) |x| try markTopWrites(a, x, bad);
        },
        .try_stmt => {
            const t = st.data.try_stmt;
            for (t.body) |x| try markTopWrites(a, x, bad);
            for (t.handlers) |h| {
                if (h.name) |vn| try bad.put(vn, {});
                for (h.body) |x| try markTopWrites(a, x, bad);
            }
            if (t.except_body) |eb| for (eb) |x| try markTopWrites(a, x, bad);
            if (t.orelse_body) |ob| for (ob) |x| try markTopWrites(a, x, bad);
            if (t.finally_body) |fb| for (fb) |x| try markTopWrites(a, x, bad);
        },
        .match_stmt => {
            for (st.data.match_stmt.cases) |cs| for (cs.body) |x| try markTopWrites(a, x, bad);
        },
        else => {},
    }
}

fn literalI128(n: *const Node) ?i128 {
    if (n.kind == .int_literal) return n.data.int_literal.value;
    if (n.kind == .unary_op and n.data.unary_op.op == .neg and n.data.unary_op.operand.kind == .int_literal) {
        return -n.data.unary_op.operand.data.int_literal.value;
    }
    return null;
}

fn shadowedInScope(self: *Codegen, scope: ?*Scope, name: []const u8) bool {
    var cur = scope;
    while (cur) |sc| : (cur = sc.parent) {
        if (self.module_scope != null and sc == self.module_scope.?) return false;
        if (sc.vars.contains(name)) return true;
    }
    return false;
}

/// Compile-time integer constant value of `node` (literal, negated literal, or
/// unshadowed read-only module integer constant).
pub fn constIntVal(self: *Codegen, node: *const Node, scope: ?*Scope) ?i128 {
    if (literalI128(node)) |v| return v;
    if (node.kind == .identifier) {
        const nm = node.data.identifier.name;
        if (shadowedInScope(self, scope, nm)) return null;
        if (self.module_int_consts) |mc| return mc.get(nm);
    }
    return null;
}

fn constIntValLocal(self: *Codegen, node: *const Node, locals: *const std.StringHashMap(void)) ?i128 {
    if (literalI128(node)) |v| return v;
    if (node.kind == .identifier) {
        const nm = node.data.identifier.name;
        if (locals.contains(nm)) return null;
        if (self.module_int_consts) |mc| return mc.get(nm);
    }
    return null;
}

// ---------------------------------------------------------------------------
// Native u64 function cloning (`<mangled>__zu`)
// ---------------------------------------------------------------------------

pub fn computeEligible(self: *Codegen, out: *std.StringHashMap(void)) CodegenError!void {
    for (self.m.instances.items) |inst| {
        if (try locallyEligible(self, inst)) try out.put(inst.mangled_name, {});
    }
    var changed = true;
    while (changed) {
        changed = false;
        var drop = std.ArrayList([]const u8).empty;
        var it = out.keyIterator();
        while (it.next()) |k| {
            const inst = self.m.instanceNamed(k.*) orelse {
                try drop.append(self.arena, k.*);
                continue;
            };
            if (!fnBlockCallsOk(inst.body, out)) try drop.append(self.arena, k.*);
        }
        for (drop.items) |d| {
            _ = out.remove(d);
            changed = true;
        }
    }
}

fn isBoxedInt(t: ?*Type) bool {
    const ty = t orelse return false;
    return ty.kind == .int and ty.int.boxed;
}

fn locallyEligible(self: *Codegen, inst: mono.Instance) CodegenError!bool {
    if (std.mem.eql(u8, inst.base_name, "main")) return false;
    if (std.mem.eql(u8, inst.mangled_name, "__zy_dead")) return false;
    if (self.fast_funcs) |ff| if (ff.contains(inst.mangled_name)) return false;
    if (!isBoxedInt(inst.ret)) return false;
    if (inst.params.len == 0) return false;
    if (exceptions.funcRaises(self, inst.mangled_name)) return false;
    if (self.m.funcs.get(inst.base_name)) |fd| {
        if (fd.kind == .function_def) {
            const fdef = fd.data.function_def;
            if (fdef.decorators.len > 0 or fdef.is_generator or fdef.is_async) return false;
            if (cg.externSymbol(fdef) != null) return false;
        }
    }
    var u64_locals = std.StringHashMap(void).init(self.arena);
    var bytes_params = std.StringHashMap(void).init(self.arena);
    for (inst.params) |p| {
        if (isBoxedInt(p.ty)) {
            try u64_locals.put(p.name, {});
        } else if (p.ty.kind == .bytes) {
            try bytes_params.put(p.name, {});
        } else {
            return false;
        }
    }
    if (!try collectFnLocals(self, inst.body, &u64_locals, &bytes_params)) return false;
    return fnBlockOk(self, inst.body, &u64_locals, &bytes_params, 0);
}

fn collectFnLocals(
    self: *Codegen,
    body: []*Node,
    u64_locals: *std.StringHashMap(void),
    bytes_params: *const std.StringHashMap(void),
) CodegenError!bool {
    for (body) |s| switch (s.kind) {
        .assign => {
            const a = s.data.assign;
            if (a.target_node != null or a.extra_targets.len != 0 or a.target.len == 0) return false;
            if (bytes_params.contains(a.target)) return false;
            if (!isBoxedInt(self.typeOf(a.value))) return false;
            try u64_locals.put(a.target, {});
        },
        .if_stmt => {
            if (!try collectFnLocals(self, s.data.if_stmt.then_body, u64_locals, bytes_params)) return false;
            if (s.data.if_stmt.else_body) |eb| if (!try collectFnLocals(self, eb, u64_locals, bytes_params)) return false;
        },
        .for_stmt => {
            const f = s.data.for_stmt;
            if (f.orelse_body != null or f.var_name.len == 0) return false;
            if (bytes_params.contains(f.var_name)) return false;
            try u64_locals.put(f.var_name, {});
            if (!try collectFnLocals(self, f.body, u64_locals, bytes_params)) return false;
        },
        .while_stmt => {
            if (s.data.while_stmt.orelse_body != null) return false;
            if (!try collectFnLocals(self, s.data.while_stmt.body, u64_locals, bytes_params)) return false;
        },
        else => {},
    };
    return true;
}

fn fnBlockOk(
    self: *Codegen,
    body: []*Node,
    locals: *const std.StringHashMap(void),
    bytes_params: *const std.StringHashMap(void),
    depth: usize,
) bool {
    for (body) |s| if (!fnStmtOk(self, s, locals, bytes_params, depth)) return false;
    return true;
}

fn fnStmtOk(
    self: *Codegen,
    s: *Node,
    locals: *const std.StringHashMap(void),
    bytes_params: *const std.StringHashMap(void),
    depth: usize,
) bool {
    switch (s.kind) {
        .assign => {
            const a = s.data.assign;
            if (a.target_node != null or a.extra_targets.len != 0) return false;
            return fnU64ExprOk(self, a.value, locals, bytes_params);
        },
        .aug_assign => {
            const a = s.data.aug_assign;
            if (a.target_node != null or !locals.contains(a.target)) return false;
            switch (a.op) {
                .bit_xor, .bit_and, .bit_or, .bit_rshift => {},
                else => return false,
            }
            return fnU64ExprOk(self, a.value, locals, bytes_params);
        },
        .if_stmt => {
            const f = s.data.if_stmt;
            if (!fnCondOk(self, f.cond, locals, bytes_params)) return false;
            if (!fnBlockOk(self, f.then_body, locals, bytes_params, depth)) return false;
            if (f.else_body) |eb| if (!fnBlockOk(self, eb, locals, bytes_params, depth)) return false;
            return true;
        },
        .for_stmt => {
            const f = s.data.for_stmt;
            if (f.orelse_body != null) return false;
            if (f.iter.kind == .identifier and bytes_params.contains(f.iter.data.identifier.name)) {
                return fnBlockOk(self, f.body, locals, bytes_params, depth + 1);
            }
            if (f.iter.kind == .call and f.iter.data.call.callee.kind == .identifier and
                std.mem.eql(u8, f.iter.data.call.callee.data.identifier.name, "range") and
                f.iter.data.call.kwargs.len == 0 and f.iter.data.call.star_args == null)
            {
                const ra = f.iter.data.call.args;
                if (ra.len < 1 or ra.len > 2) return false;
                for (ra) |a| if (!fnU64ExprOk(self, a, locals, bytes_params)) return false;
                return fnBlockOk(self, f.body, locals, bytes_params, depth + 1);
            }
            return false;
        },
        .while_stmt => {
            const w = s.data.while_stmt;
            if (w.orelse_body != null) return false;
            return fnCondOk(self, w.cond, locals, bytes_params) and fnBlockOk(self, w.body, locals, bytes_params, depth + 1);
        },
        .return_stmt => {
            const v = s.data.return_stmt.value orelse return false;
            return fnU64ExprOk(self, v, locals, bytes_params);
        },
        .pass_stmt => return true,
        .break_stmt, .continue_stmt => return depth > 0,
        .expr_stmt => return s.data.expr_stmt.expr.kind == .string_literal,
        else => return false,
    }
}

fn fnU64ExprOk(
    self: *Codegen,
    e: *Node,
    locals: *const std.StringHashMap(void),
    bytes_params: *const std.StringHashMap(void),
) bool {
    if (constIntValLocal(self, e, locals)) |v| return v >= 0 and v <= u64_max_i128;
    switch (e.kind) {
        .identifier => return locals.contains(e.data.identifier.name),
        .binary_op => {
            const b = e.data.binary_op;
            if (b.op == .bit_and) {
                if (constIntValLocal(self, b.right, locals)) |m| if (m >= 0 and m <= u64_max_i128) {
                    return fnMod64ExprOk(self, b.left, locals, bytes_params);
                };
                if (constIntValLocal(self, b.left, locals)) |m| if (m >= 0 and m <= u64_max_i128) {
                    return fnMod64ExprOk(self, b.right, locals, bytes_params);
                };
                return fnU64ExprOk(self, b.left, locals, bytes_params) and fnU64ExprOk(self, b.right, locals, bytes_params);
            }
            switch (b.op) {
                .bit_or, .bit_xor, .bit_rshift => return fnU64ExprOk(self, b.left, locals, bytes_params) and fnU64ExprOk(self, b.right, locals, bytes_params),
                .floordiv, .mod => {
                    const rv = constIntValLocal(self, b.right, locals) orelse return false;
                    if (rv <= 0 or rv > u64_max_i128) return false;
                    return fnU64ExprOk(self, b.left, locals, bytes_params);
                },
                else => return false,
            }
        },
        .if_expr => {
            const ie = e.data.if_expr;
            return fnCondOk(self, ie.cond, locals, bytes_params) and
                fnU64ExprOk(self, ie.then_val, locals, bytes_params) and
                fnU64ExprOk(self, ie.else_val, locals, bytes_params);
        },
        .call => {
            const c = e.data.call;
            if (c.callee.kind != .identifier or c.kwargs.len != 0 or c.star_args != null or c.star_kwargs != null) return false;
            const inst = self.m.instanceNamed(c.callee.data.identifier.name) orelse return false;
            if (!isBoxedInt(inst.ret) or inst.params.len != c.args.len) return false;
            for (inst.params, c.args) |p, a| {
                if (p.ty.kind == .bytes) {
                    if (a.kind != .identifier or !bytes_params.contains(a.data.identifier.name)) return false;
                } else if (isBoxedInt(p.ty)) {
                    if (!fnU64ExprOk(self, a, locals, bytes_params)) return false;
                } else return false;
            }
            return true;
        },
        else => return false,
    }
}

fn fnMod64ExprOk(
    self: *Codegen,
    e: *Node,
    locals: *const std.StringHashMap(void),
    bytes_params: *const std.StringHashMap(void),
) bool {
    if (fnU64ExprOk(self, e, locals, bytes_params)) return true;
    if (constIntValLocal(self, e, locals)) |v| return v >= std.math.minInt(i64) and v <= u64_max_i128;
    switch (e.kind) {
        .binary_op => {
            const b = e.data.binary_op;
            return switch (b.op) {
                .add, .sub, .mul => fnMod64ExprOk(self, b.left, locals, bytes_params) and fnMod64ExprOk(self, b.right, locals, bytes_params),
                .bit_lshift => fnMod64ExprOk(self, b.left, locals, bytes_params) and fnU64ExprOk(self, b.right, locals, bytes_params),
                else => false,
            };
        },
        .unary_op => return e.data.unary_op.op == .neg and fnMod64ExprOk(self, e.data.unary_op.operand, locals, bytes_params),
        else => return false,
    }
}

fn fnCondOk(
    self: *Codegen,
    e: *Node,
    locals: *const std.StringHashMap(void),
    bytes_params: *const std.StringHashMap(void),
) bool {
    switch (e.kind) {
        .bool_literal => return true,
        .binary_op => {
            const b = e.data.binary_op;
            return switch (b.op) {
                .eq, .neq, .lt, .gt, .le, .ge => fnU64ExprOk(self, b.left, locals, bytes_params) and fnU64ExprOk(self, b.right, locals, bytes_params),
                .logic_and, .logic_or => fnCondOk(self, b.left, locals, bytes_params) and fnCondOk(self, b.right, locals, bytes_params),
                else => fnU64ExprOk(self, e, locals, bytes_params),
            };
        },
        .unary_op => return if (e.data.unary_op.op == .not) fnCondOk(self, e.data.unary_op.operand, locals, bytes_params) else fnU64ExprOk(self, e, locals, bytes_params),
        else => return fnU64ExprOk(self, e, locals, bytes_params),
    }
}

fn fnBlockCallsOk(body: []*Node, set: *const std.StringHashMap(void)) bool {
    for (body) |s| if (!fnNodeCallsOk(s, set)) return false;
    return true;
}

fn fnNodeCallsOk(n: *Node, set: *const std.StringHashMap(void)) bool {
    switch (n.kind) {
        .call => {
            const c = n.data.call;
            if (c.callee.kind == .identifier and std.mem.eql(u8, c.callee.data.identifier.name, "range")) {
                for (c.args) |a| if (!fnNodeCallsOk(a, set)) return false;
                return true;
            }
            if (c.callee.kind != .identifier or !set.contains(c.callee.data.identifier.name)) return false;
            for (c.args) |a| if (!fnNodeCallsOk(a, set)) return false;
            return true;
        },
        .assign => return fnNodeCallsOk(n.data.assign.value, set),
        .aug_assign => return fnNodeCallsOk(n.data.aug_assign.value, set),
        .return_stmt => return if (n.data.return_stmt.value) |v| fnNodeCallsOk(v, set) else true,
        .if_stmt => {
            const f = n.data.if_stmt;
            if (!fnNodeCallsOk(f.cond, set) or !fnBlockCallsOk(f.then_body, set)) return false;
            if (f.else_body) |eb| if (!fnBlockCallsOk(eb, set)) return false;
            return true;
        },
        .for_stmt => return fnNodeCallsOk(n.data.for_stmt.iter, set) and fnBlockCallsOk(n.data.for_stmt.body, set),
        .while_stmt => return fnNodeCallsOk(n.data.while_stmt.cond, set) and fnBlockCallsOk(n.data.while_stmt.body, set),
        .binary_op => return fnNodeCallsOk(n.data.binary_op.left, set) and fnNodeCallsOk(n.data.binary_op.right, set),
        .unary_op => return fnNodeCallsOk(n.data.unary_op.operand, set),
        .if_expr => {
            const ie = n.data.if_expr;
            return fnNodeCallsOk(ie.cond, set) and fnNodeCallsOk(ie.then_val, set) and fnNodeCallsOk(ie.else_val, set);
        },
        else => return true,
    }
}

fn fnBodyHasCall(body: []*Node) bool {
    const C = struct {
        hit: bool = false,
        fn go(c: *@This(), n: *Node) void {
            if (c.hit) return;
            if (n.kind == .call and !(n.data.call.callee.kind == .identifier and std.mem.eql(u8, n.data.call.callee.data.identifier.name, "range"))) {
                c.hit = true;
                return;
            }
            ast.forEachChild(n, c, go);
        }
    };
    var c = C{};
    for (body) |st| C.go(&c, st);
    return c.hit;
}

/// Emit `<mangled>__zu` (native u64 clone) and the wrapper `<mangled>`.
/// Returns true if the caller must also emit the exact fallback `<mangled>__zs`.
pub fn emitCloneAndWrapper(self: *Codegen, inst: mono.Instance) CodegenError!bool {
    var u64_locals = std.StringHashMap(void).init(self.arena);
    var params_set = std.StringHashMap(void).init(self.arena);
    var bytes_params = std.StringHashMap(void).init(self.arena);
    var has_int_param = false;
    for (inst.params) |p| {
        if (isBoxedInt(p.ty)) {
            has_int_param = true;
            try u64_locals.put(p.name, {});
            try params_set.put(p.name, {});
        } else if (p.ty.kind == .bytes) {
            try bytes_params.put(p.name, {});
        }
    }
    _ = try collectFnLocals(self, inst.body, &u64_locals, &bytes_params);

    const kw: []const u8 = if (fnBodyHasCall(inst.body)) "fn" else "inline fn";
    try self.w("{s} {s}" ++ u64_suffix ++ "(", .{ kw, inst.mangled_name });
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        if (p.ty.kind == .bytes) {
            try self.w("zu_{s}: ZyBytes", .{p.name});
        } else {
            try self.w("zu_{s}: u64", .{p.name});
        }
    }
    try self.ws(") u64 {\n");
    for (inst.params) |p| {
        if (p.ty.kind == .bytes) {
            try self.w("    _ = &zu_{s};\n", .{p.name});
        } else if (Codegen.paramRebound(inst.body, p.name)) {
            try self.w("    var zu_{s}_m: u64 = zu_{s};\n    _ = &zu_{s}_m;\n", .{ p.name, p.name, p.name });
        } else {
            try self.w("    _ = &zu_{s};\n", .{p.name});
        }
    }
    var lit = u64_locals.keyIterator();
    while (lit.next()) |k| {
        if (params_set.contains(k.*)) continue;
        try self.w("    var zu_{s}: u64 = 0;\n    _ = &zu_{s};\n", .{ k.*, k.* });
    }
    var ctx = FnCtx{
        .self = self,
        .inst = inst,
        .locals = &u64_locals,
        .params = &params_set,
        .bytes_params = &bytes_params,
    };
    const saved_indent = self.indent;
    self.indent = 1;
    try emitFnBlock(&ctx, inst.body);
    if (!fnAlwaysReturns(inst.body)) {
        try self.writeIndent();
        try self.ws("return 0;\n");
    }
    self.indent = saved_indent;
    try self.ws("}\n\n");

    // Wrapper under original mangled name.
    try self.w("fn {s}(", .{inst.mangled_name});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        const tn = if (p.ty.kind == .bytes) "ZyBytes" else "ZyInt";
        try self.w("{s}: {s}", .{ try self.sanitizeIdent(p.name), tn });
    }
    try self.ws(") ZyInt {\n");
    if (!has_int_param) {
        try self.w("    return ZyInt.fromWord({s}" ++ u64_suffix ++ "(", .{inst.mangled_name});
        for (inst.params, 0..) |p, i| {
            if (i > 0) try self.ws(", ");
            try self.ws(try self.sanitizeIdent(p.name));
        }
        try self.ws("));\n}\n\n");
        return false;
    }
    for (inst.params, 0..) |p, i| {
        if (isBoxedInt(p.ty)) {
            try self.w("    const __uw{d} = {s}.word();\n", .{ i, try self.sanitizeIdent(p.name) });
        }
    }
    try self.ws("    if (");
    var first = true;
    for (inst.params, 0..) |p, i| {
        if (!isBoxedInt(p.ty)) continue;
        if (!first) try self.ws(" and ");
        first = false;
        try self.w("__uw{d} != null", .{i});
    }
    try self.w(") return ZyInt.fromWord({s}" ++ u64_suffix ++ "(", .{inst.mangled_name});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        if (isBoxedInt(p.ty)) {
            try self.w("__uw{d}.?", .{i});
        } else {
            try self.ws(try self.sanitizeIdent(p.name));
        }
    }
    try self.w("));\n    return {s}" ++ slow_suffix ++ "(", .{inst.mangled_name});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        try self.ws(try self.sanitizeIdent(p.name));
    }
    try self.ws(");\n}\n\n");
    return true;
}

const FnCtx = struct {
    self: *Codegen,
    inst: mono.Instance,
    locals: *const std.StringHashMap(void),
    params: *const std.StringHashMap(void),
    bytes_params: *const std.StringHashMap(void),
    loop_id: u32 = 0,
};

fn fnAlwaysReturns(body: []*Node) bool {
    if (body.len == 0) return false;
    const last = body[body.len - 1];
    return switch (last.kind) {
        .return_stmt => true,
        .if_stmt => if (last.data.if_stmt.else_body) |eb| fnAlwaysReturns(last.data.if_stmt.then_body) and fnAlwaysReturns(eb) else false,
        else => false,
    };
}

fn fnVarRef(ctx: *FnCtx, name: []const u8) ![]const u8 {
    if (ctx.params.contains(name) and Codegen.paramRebound(ctx.inst.body, name)) {
        return std.fmt.allocPrint(ctx.self.arena, "zu_{s}_m", .{name});
    }
    return std.fmt.allocPrint(ctx.self.arena, "zu_{s}", .{name});
}

fn emitFnBlock(ctx: *FnCtx, body: []*Node) CodegenError!void {
    for (body) |s| try emitFnStmt(ctx, s);
}

fn emitFnStmt(ctx: *FnCtx, s: *Node) CodegenError!void {
    const self = ctx.self;
    switch (s.kind) {
        .assign => {
            try self.writeIndent();
            try self.w("{s} = ", .{try fnVarRef(ctx, s.data.assign.target)});
            try emitFnU64(ctx, s.data.assign.value);
            try self.ws(";\n");
        },
        .aug_assign => {
            const a = s.data.aug_assign;
            const vr = try fnVarRef(ctx, a.target);
            try self.writeIndent();
            if (a.op == .bit_rshift) {
                try self.w("{s} = __zy_u64_shr({s}, ", .{ vr, vr });
                try emitFnU64(ctx, a.value);
                try self.ws(");\n");
            } else {
                const sym: []const u8 = switch (a.op) {
                    .bit_xor => "^=",
                    .bit_and => "&=",
                    .bit_or => "|=",
                    else => unreachable,
                };
                try self.w("{s} {s} ", .{ vr, sym });
                try emitFnU64(ctx, a.value);
                try self.ws(";\n");
            }
        },
        .if_stmt => {
            const f = s.data.if_stmt;
            try self.writeIndent();
            try self.ws("if (");
            try emitFnCond(ctx, f.cond);
            try self.ws(") {\n");
            self.indent += 1;
            try emitFnBlock(ctx, f.then_body);
            self.indent -= 1;
            try self.writeIndent();
            if (f.else_body) |eb| {
                try self.ws("} else {\n");
                self.indent += 1;
                try emitFnBlock(ctx, eb);
                self.indent -= 1;
                try self.writeIndent();
            }
            try self.ws("}\n");
        },
        .for_stmt => {
            const f = s.data.for_stmt;
            const n = ctx.loop_id;
            ctx.loop_id += 1;
            if (f.iter.kind == .identifier and ctx.bytes_params.contains(f.iter.data.identifier.name)) {
                try self.writeIndent();
                try self.w("for (zu_{s}.data) |__zub{d}| {{\n", .{ f.iter.data.identifier.name, n });
                self.indent += 1;
                try self.writeIndent();
                try self.w("{s} = __zub{d};\n", .{ try fnVarRef(ctx, f.var_name), n });
                try emitFnBlock(ctx, f.body);
                self.indent -= 1;
                try self.writeIndent();
                try self.ws("}\n");
            } else {
                const ra = f.iter.data.call.args;
                try self.writeIndent();
                try self.w("{{ var __zuc{d}: u64 = ", .{n});
                if (ra.len >= 2) try emitFnU64(ctx, ra[0]) else try self.ws("0");
                try self.w("; const __zue{d}: u64 = ", .{n});
                try emitFnU64(ctx, if (ra.len >= 2) ra[1] else ra[0]);
                try self.w("; while (__zuc{d} < __zue{d}) : (__zuc{d} += 1) {{\n", .{ n, n, n });
                self.indent += 1;
                try self.writeIndent();
                try self.w("{s} = __zuc{d};\n", .{ try fnVarRef(ctx, f.var_name), n });
                try emitFnBlock(ctx, f.body);
                self.indent -= 1;
                try self.writeIndent();
                try self.ws("} }\n");
            }
        },
        .while_stmt => {
            try self.writeIndent();
            try self.ws("while (");
            try emitFnCond(ctx, s.data.while_stmt.cond);
            try self.ws(") {\n");
            self.indent += 1;
            try emitFnBlock(ctx, s.data.while_stmt.body);
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("}\n");
        },
        .return_stmt => {
            try self.writeIndent();
            try self.ws("return ");
            try emitFnU64(ctx, s.data.return_stmt.value.?);
            try self.ws(";\n");
        },
        .break_stmt => {
            try self.writeIndent();
            try self.ws("break;\n");
        },
        .continue_stmt => {
            try self.writeIndent();
            try self.ws("continue;\n");
        },
        .pass_stmt, .expr_stmt => {},
        else => return error.UnsupportedConstruct,
    }
}

fn emitFnU64(ctx: *FnCtx, e: *Node) CodegenError!void {
    const self = ctx.self;
    if (constIntValLocal(self, e, ctx.locals)) |v| {
        try self.w("@as(u64, {d})", .{@as(u64, @intCast(v))});
        return;
    }
    switch (e.kind) {
        .identifier => try self.ws(try fnVarRef(ctx, e.data.identifier.name)),
        .binary_op => {
            const b = e.data.binary_op;
            if (b.op == .bit_and) {
                if (constIntValLocal(self, b.right, ctx.locals)) |m| if (m >= 0 and m <= u64_max_i128) {
                    const mu: u64 = @intCast(m);
                    if (mu == std.math.maxInt(u64)) {
                        try emitFnMod64(ctx, b.left);
                    } else {
                        try self.ws("(");
                        try emitFnMod64(ctx, b.left);
                        try self.w(" & @as(u64, {d}))", .{mu});
                    }
                    return;
                };
                if (constIntValLocal(self, b.left, ctx.locals)) |m| if (m >= 0 and m <= u64_max_i128) {
                    const mu: u64 = @intCast(m);
                    if (mu == std.math.maxInt(u64)) {
                        try emitFnMod64(ctx, b.right);
                    } else {
                        try self.ws("(");
                        try emitFnMod64(ctx, b.right);
                        try self.w(" & @as(u64, {d}))", .{mu});
                    }
                    return;
                };
            }
            if (b.op == .bit_rshift) {
                try self.ws("__zy_u64_shr(");
                try emitFnU64(ctx, b.left);
                try self.ws(", ");
                try emitFnU64(ctx, b.right);
                try self.ws(")");
                return;
            }
            const sym: []const u8 = switch (b.op) {
                .bit_and => "&",
                .bit_or => "|",
                .bit_xor => "^",
                .floordiv => "/",
                .mod => "%",
                else => unreachable,
            };
            try self.ws("(");
            try emitFnU64(ctx, b.left);
            try self.w(" {s} ", .{sym});
            try emitFnU64(ctx, b.right);
            try self.ws(")");
        },
        .if_expr => {
            try self.ws("(if (");
            try emitFnCond(ctx, e.data.if_expr.cond);
            try self.ws(") ");
            try emitFnU64(ctx, e.data.if_expr.then_val);
            try self.ws(" else ");
            try emitFnU64(ctx, e.data.if_expr.else_val);
            try self.ws(")");
        },
        .call => {
            const c = e.data.call;
            try self.w("{s}" ++ u64_suffix ++ "(", .{c.callee.data.identifier.name});
            const inst = self.m.instanceNamed(c.callee.data.identifier.name).?;
            for (inst.params, c.args, 0..) |p, a, i| {
                if (i > 0) try self.ws(", ");
                if (p.ty.kind == .bytes) {
                    try self.w("zu_{s}", .{a.data.identifier.name});
                } else {
                    try emitFnU64(ctx, a);
                }
            }
            try self.ws(")");
        },
        else => return error.UnsupportedConstruct,
    }
}

fn emitFnMod64(ctx: *FnCtx, e: *Node) CodegenError!void {
    const self = ctx.self;
    if (fnU64ExprOk(self, e, ctx.locals, ctx.bytes_params)) return emitFnU64(ctx, e);
    if (constIntValLocal(self, e, ctx.locals)) |v| {
        const u: u64 = if (v >= 0) @intCast(v) else @bitCast(@as(i64, @intCast(v)));
        try self.w("@as(u64, {d})", .{u});
        return;
    }
    switch (e.kind) {
        .binary_op => {
            const b = e.data.binary_op;
            if (b.op == .bit_lshift) {
                try self.ws("__zy_u64_shl(");
                try emitFnMod64(ctx, b.left);
                try self.ws(", ");
                try emitFnU64(ctx, b.right);
                try self.ws(")");
                return;
            }
            const sym: []const u8 = switch (b.op) {
                .add => "+%",
                .sub => "-%",
                .mul => "*%",
                else => unreachable,
            };
            try self.ws("(");
            try emitFnMod64(ctx, b.left);
            try self.w(" {s} ", .{sym});
            try emitFnMod64(ctx, b.right);
            try self.ws(")");
        },
        .unary_op => {
            try self.ws("(@as(u64, 0) -% ");
            try emitFnMod64(ctx, e.data.unary_op.operand);
            try self.ws(")");
        },
        else => return error.UnsupportedConstruct,
    }
}

fn emitFnCond(ctx: *FnCtx, e: *Node) CodegenError!void {
    const self = ctx.self;
    switch (e.kind) {
        .bool_literal => try self.ws(if (e.data.bool_literal.value) "true" else "false"),
        .binary_op => {
            const b = e.data.binary_op;
            switch (b.op) {
                .eq, .neq, .lt, .gt, .le, .ge => {
                    const sym: []const u8 = switch (b.op) {
                        .eq => "==",
                        .neq => "!=",
                        .lt => "<",
                        .gt => ">",
                        .le => "<=",
                        .ge => ">=",
                        else => unreachable,
                    };
                    try self.ws("(");
                    try emitFnU64(ctx, b.left);
                    try self.w(" {s} ", .{sym});
                    try emitFnU64(ctx, b.right);
                    try self.ws(")");
                },
                .logic_and, .logic_or => {
                    try self.ws("(");
                    try emitFnCond(ctx, b.left);
                    try self.ws(if (b.op == .logic_and) " and " else " or ");
                    try emitFnCond(ctx, b.right);
                    try self.ws(")");
                },
                else => {
                    try self.ws("(");
                    try emitFnU64(ctx, e);
                    try self.ws(" != 0)");
                },
            }
        },
        .unary_op => {
            if (e.data.unary_op.op == .not) {
                try self.ws("!(");
                try emitFnCond(ctx, e.data.unary_op.operand);
                try self.ws(")");
            } else {
                try self.ws("(");
                try emitFnU64(ctx, e);
                try self.ws(" != 0)");
            }
        },
        else => {
            try self.ws("(");
            try emitFnU64(ctx, e);
            try self.ws(" != 0)");
        },
    }
}

// ---------------------------------------------------------------------------
// Local u64 variable promotion (for arbitrary functions & methods)
// ---------------------------------------------------------------------------

/// Populate `out` with top-level boxed-int locals in `body` whose every
/// assignment keeps them in `[0, 2^64)` so they can live in raw `u64`
/// registers with zero heap allocations.
pub fn collectU64Locals(
    self: *Codegen,
    body: []*Node,
    scope: *Scope,
    out: *std.StringHashMap(void),
) CodegenError!void {
    if (self.cur_gen_fields != null) return;
    // Skip functions that inspect `locals()` or contain closures/nested defs
    // that could capture variables.
    var bad = std.StringHashMap(void).init(self.arena);
    if (!try scanDisqualified(self, body, &bad)) return;

    // Gather candidate top-level locals declared by plain assignments.
    var cands = std.StringHashMap(void).init(self.arena);
    var first_seen = std.StringHashMap(void).init(self.arena);
    for (body, 0..) |st, i| {
        if (st.kind != .assign) continue;
        const a = st.data.assign;
        if (a.target_node != null or a.extra_targets.len != 0 or a.target.len == 0 or a.type_annot != null) continue;
        if (st.rebinds) {
            try bad.put(a.target, {});
            continue;
        }
        if (first_seen.contains(a.target)) continue;
        try first_seen.put(a.target, {});
        if (self.declaredEarlier(body[0..i], a.target)) continue;
        if (scope.has(a.target)) continue;
        if (self.zig_globals) |zg| if (zg.contains(a.target)) continue;
        if (self.addr_taken.contains(a.target)) continue;
        if (self.isI128Acc(a.target)) continue;
        if (bad.contains(a.target)) continue;
        const decl_t = self.typeOf(st) orelse self.typeOf(a.value);
        if (!isBoxedInt(decl_t)) continue;
        // Require at least one masked-u64 or fastu64 assignment so we only
        // promote genuine 64-bit unsigned state variables (not ordinary small
        // counters like `hits = 0; hits += 1` which stay inline small ZyInt).
        try cands.put(a.target, {});
    }
    if (cands.count() == 0) return;

    // Fixed-point: drop any candidate that receives a non-u64 assignment.
    var changed = true;
    while (changed) {
        changed = false;
        var drop = std.ArrayList([]const u8).empty;
        var it = cands.keyIterator();
        while (it.next()) |k| {
            var has_u64_op = false;
            if (!blockAssignsU64(self, body, k.*, scope, &cands, &has_u64_op) or !has_u64_op) {
                try drop.append(self.arena, k.*);
            }
        }
        for (drop.items) |d| {
            _ = cands.remove(d);
            changed = true;
        }
    }

    var it = cands.keyIterator();
    while (it.next()) |k| try out.put(k.*, {});
}

fn scanDisqualified(self: *Codegen, body: []*Node, bad: *std.StringHashMap(void)) CodegenError!bool {
    const Ctx = struct {
        bad: *std.StringHashMap(void),
        has_locals_call: bool = false,
        fn go(c: *@This(), n: *Node) void {
            if (c.has_locals_call) return;
            switch (n.kind) {
                .call => if (n.data.call.callee.kind == .identifier) {
                    const fnm = n.data.call.callee.data.identifier.name;
                    if (std.mem.eql(u8, fnm, "locals") or std.mem.eql(u8, fnm, "globals") or
                        std.mem.eql(u8, fnm, "eval") or std.mem.eql(u8, fnm, "exec"))
                    {
                        c.has_locals_call = true;
                        return;
                    }
                },
                .function_def => {
                    // Any name referenced inside a nested def is disqualified.
                    markAllIdents(n, c.bad);
                    return;
                },
                .lambda_expr => {
                    markAllIdents(n, c.bad);
                    return;
                },
                .class_def => {
                    markAllIdents(n, c.bad);
                    return;
                },
                .list_comp, .set_comp, .dict_comp => {
                    markAllIdents(n, c.bad);
                    return;
                },
                .global_stmt => for (n.data.global_stmt.names) |nm| c.bad.put(nm, {}) catch {},
                .nonlocal_stmt => for (n.data.nonlocal_stmt.names) |nm| c.bad.put(nm, {}) catch {},
                .for_stmt => {
                    var fit = std.mem.splitScalar(u8, n.data.for_stmt.var_name, ',');
                    while (fit.next()) |part| {
                        const nm = std.mem.trim(u8, part, " \t()");
                        if (nm.len > 0) c.bad.put(nm, {}) catch {};
                    }
                },
                .tuple_unpack => for (n.data.tuple_unpack.targets) |t| if (t.len > 0) c.bad.put(t, {}) catch {},
                .with_stmt => for (n.data.with_stmt.items) |it| if (it.var_name) |vn| c.bad.put(vn, {}) catch {},
                .del_stmt => if (n.data.del_stmt.target.kind == .identifier) c.bad.put(n.data.del_stmt.target.data.identifier.name, {}) catch {},
                .try_stmt => for (n.data.try_stmt.handlers) |h| if (h.name) |vn| c.bad.put(vn, {}) catch {},
                .walrus_expr => if (n.data.walrus_expr.name.len > 0) c.bad.put(n.data.walrus_expr.name, {}) catch {},
                .assign => if (n.rebinds or n.data.assign.extra_targets.len != 0) {
                    if (n.data.assign.target.len > 0) c.bad.put(n.data.assign.target, {}) catch {};
                    for (n.data.assign.extra_targets) |et| if (et.kind == .identifier) c.bad.put(et.data.identifier.name, {}) catch {};
                },
                else => {},
            }
            ast.forEachChild(n, c, go);
        }
        fn markAllIdents(n: *Node, b: *std.StringHashMap(void)) void {
            const M = struct {
                b: *std.StringHashMap(void),
                fn walk(m: *@This(), x: *Node) void {
                    if (x.kind == .identifier) m.b.put(x.data.identifier.name, {}) catch {};
                    ast.forEachChild(x, m, walk);
                }
            };
            var m = M{ .b = b };
            M.walk(&m, n);
        }
    };
    _ = self;
    var c = Ctx{ .bad = bad };
    for (body) |st| Ctx.go(&c, st);
    return !c.has_locals_call;
}

fn blockAssignsU64(
    self: *Codegen,
    body: []*Node,
    name: []const u8,
    scope: *Scope,
    cands: *const std.StringHashMap(void),
    has_u64_op: *bool,
) bool {
    for (body) |st| switch (st.kind) {
        .assign => {
            const a = st.data.assign;
            if (a.target_node == null and std.mem.eql(u8, a.target, name)) {
                if (st.rebinds or a.extra_targets.len != 0) return false;
                if (!u64ExprOkSet(self, a.value, scope, cands)) return false;
                if (exprUsesU64Feature(self, a.value, scope, cands)) has_u64_op.* = true;
            }
        },
        .aug_assign => {
            const a = st.data.aug_assign;
            if (a.target_node == null and std.mem.eql(u8, a.target, name)) {
                switch (a.op) {
                    .bit_xor, .bit_and, .bit_or, .bit_rshift => {},
                    else => return false,
                }
                if (!u64ExprOkSet(self, a.value, scope, cands)) return false;
                has_u64_op.* = true;
            }
        },
        .if_stmt => {
            if (!blockAssignsU64(self, st.data.if_stmt.then_body, name, scope, cands, has_u64_op)) return false;
            if (st.data.if_stmt.else_body) |eb| if (!blockAssignsU64(self, eb, name, scope, cands, has_u64_op)) return false;
        },
        .for_stmt => {
            if (!blockAssignsU64(self, st.data.for_stmt.body, name, scope, cands, has_u64_op)) return false;
            if (st.data.for_stmt.orelse_body) |ob| if (!blockAssignsU64(self, ob, name, scope, cands, has_u64_op)) return false;
        },
        .while_stmt => {
            if (!blockAssignsU64(self, st.data.while_stmt.body, name, scope, cands, has_u64_op)) return false;
            if (st.data.while_stmt.orelse_body) |ob| if (!blockAssignsU64(self, ob, name, scope, cands, has_u64_op)) return false;
        },
        .with_stmt => if (!blockAssignsU64(self, st.data.with_stmt.body, name, scope, cands, has_u64_op)) return false,
        .try_stmt => {
            const tr = st.data.try_stmt;
            if (!blockAssignsU64(self, tr.body, name, scope, cands, has_u64_op)) return false;
            for (tr.handlers) |h| if (!blockAssignsU64(self, h.body, name, scope, cands, has_u64_op)) return false;
            if (tr.except_body) |eb| if (!blockAssignsU64(self, eb, name, scope, cands, has_u64_op)) return false;
            if (tr.orelse_body) |ob| if (!blockAssignsU64(self, ob, name, scope, cands, has_u64_op)) return false;
            if (tr.finally_body) |fb| if (!blockAssignsU64(self, fb, name, scope, cands, has_u64_op)) return false;
        },
        .match_stmt => for (st.data.match_stmt.cases) |cs| if (!blockAssignsU64(self, cs.body, name, scope, cands, has_u64_op)) return false,
        else => {},
    };
    return true;
}

/// True when `e` performs a 64-bit unsigned operation (masked op, call to a
/// `fastu64` function, or large unsigned literal >= 2^62).
fn exprUsesU64Feature(self: *Codegen, e: *Node, scope: *Scope, cands: *const std.StringHashMap(void)) bool {
    if (constIntVal(self, e, scope)) |v| return v > small_max_i128 and v <= u64_max_i128;
    return switch (e.kind) {
        .call => blk: {
            const c = e.data.call;
            if (c.callee.kind == .identifier) {
                if (self.fast_u64_funcs) |fu| if (fu.contains(c.callee.data.identifier.name)) break :blk true;
            }
            break :blk false;
        },
        .binary_op => blk: {
            const b = e.data.binary_op;
            if (b.op == .bit_and) {
                if (constIntVal(self, b.right, scope)) |m| if (m > small_max_i128 and m <= u64_max_i128) break :blk true;
                if (constIntVal(self, b.left, scope)) |m| if (m > small_max_i128 and m <= u64_max_i128) break :blk true;
            }
            break :blk exprUsesU64Feature(self, b.left, scope, cands) or exprUsesU64Feature(self, b.right, scope, cands);
        },
        .identifier => cands.contains(e.data.identifier.name),
        else => false,
    };
}

// ---------------------------------------------------------------------------
// Expression analysis & emission in regular functions/methods
// ---------------------------------------------------------------------------

pub fn isU64Expr(self: *Codegen, e: *Node, scope: *Scope) bool {
    return u64ExprOkSet(self, e, scope, self.u64_vars);
}

fn u64ExprOkSet(self: *Codegen, e: *Node, scope: *Scope, u64_set: ?*const std.StringHashMap(void)) bool {
    if (constIntVal(self, e, scope)) |v| return v >= 0 and v <= u64_max_i128;
    switch (e.kind) {
        .identifier => {
            const nm = e.data.identifier.name;
            if (u64_set) |s| if (s.contains(nm)) return true;
            return false;
        },
        .binary_op => {
            if (e.target != null) return false;
            const b = e.data.binary_op;
            const lt = self.typeOf(b.left);
            const rt = self.typeOf(b.right);
            if (lt == null or rt == null or lt.?.kind != .int or rt.?.kind != .int) return false;
            if (b.op == .bit_and) {
                if (constIntVal(self, b.right, scope)) |m| if (m >= 0 and m <= u64_max_i128) {
                    return mod64ExprOkSet(self, b.left, scope, u64_set);
                };
                if (constIntVal(self, b.left, scope)) |m| if (m >= 0 and m <= u64_max_i128) {
                    return mod64ExprOkSet(self, b.right, scope, u64_set);
                };
                return u64ExprOkSet(self, b.left, scope, u64_set) and u64ExprOkSet(self, b.right, scope, u64_set);
            }
            return switch (b.op) {
                .bit_or, .bit_xor, .bit_rshift => u64ExprOkSet(self, b.left, scope, u64_set) and u64ExprOkSet(self, b.right, scope, u64_set),
                .floordiv, .mod => blk: {
                    const rv = constIntVal(self, b.right, scope) orelse break :blk false;
                    if (rv <= 0 or rv > u64_max_i128) break :blk false;
                    break :blk u64ExprOkSet(self, b.left, scope, u64_set);
                },
                else => false,
            };
        },
        .call => return u64CallReadySet(self, e.data.call, scope, u64_set),
        else => return false,
    }
}

fn mod64ExprOkSet(self: *Codegen, e: *Node, scope: *Scope, u64_set: ?*const std.StringHashMap(void)) bool {
    if (u64ExprOkSet(self, e, scope, u64_set)) return true;
    if (constIntVal(self, e, scope)) |v| return v >= std.math.minInt(i64) and v <= u64_max_i128;
    switch (e.kind) {
        .binary_op => {
            if (e.target != null) return false;
            const b = e.data.binary_op;
            const lt = self.typeOf(b.left);
            const rt = self.typeOf(b.right);
            if (lt == null or rt == null or lt.?.kind != .int or rt.?.kind != .int) return false;
            return switch (b.op) {
                .add, .sub, .mul => mod64ExprOkSet(self, b.left, scope, u64_set) and mod64ExprOkSet(self, b.right, scope, u64_set),
                .bit_lshift => mod64ExprOkSet(self, b.left, scope, u64_set) and u64ExprOkSet(self, b.right, scope, u64_set),
                else => false,
            };
        },
        .unary_op => {
            const u = e.data.unary_op;
            if (u.op != .neg) return false;
            const ut = self.typeOf(u.operand) orelse return false;
            if (ut.kind != .int) return false;
            return mod64ExprOkSet(self, u.operand, scope, u64_set);
        },
        else => {
            // Any pure or side-effecting Python int expression: exact low 64
            // bits via `ZyInt.low64()` or native `@bitCast`.
            const t = self.typeOf(e) orelse return false;
            return t.kind == .int and (t.int.boxed or (t.int.signed and t.int.bits <= 64));
        },
    }
}

pub fn u64CallReady(self: *Codegen, c: ast.Call, scope: *Scope) bool {
    return u64CallReadySet(self, c, scope, self.u64_vars);
}

fn u64CallReadySet(self: *Codegen, c: ast.Call, scope: *Scope, u64_set: ?*const std.StringHashMap(void)) bool {
    const fu = self.fast_u64_funcs orelse return false;
    if (c.callee.kind != .identifier or c.kwargs.len != 0 or c.star_args != null or c.star_kwargs != null) return false;
    const nm = c.callee.data.identifier.name;
    if (!fu.contains(nm)) return false;
    const inst = self.m.instanceNamed(nm) orelse return false;
    if (inst.params.len != c.args.len) return false;
    for (inst.params, c.args) |p, a| {
        if (p.ty.kind == .bytes) {
            const at = self.typeOf(a) orelse return false;
            if (at.kind != .bytes) return false;
        } else if (isBoxedInt(p.ty)) {
            if (!u64ExprOkSet(self, a, scope, u64_set)) return false;
        } else return false;
    }
    return true;
}

/// Emit a direct call to `<mangled>__zu(...)` producing a raw `u64`.
pub fn emitU64Call(self: *Codegen, c: ast.Call, scope: *Scope) CodegenError!void {
    const nm = c.callee.data.identifier.name;
    const inst = self.m.instanceNamed(nm).?;
    try self.w("{s}" ++ u64_suffix ++ "(", .{nm});
    for (inst.params, c.args, 0..) |p, a, i| {
        if (i > 0) try self.ws(", ");
        if (p.ty.kind == .bytes) {
            try self.emitExpr(a, scope);
        } else {
            try emitAsU64(self, a, scope);
        }
    }
    try self.ws(")");
}

/// Emit an expression proven by `isU64Expr` as a raw `u64`.
pub fn emitAsU64(self: *Codegen, e: *Node, scope: *Scope) CodegenError!void {
    if (constIntVal(self, e, scope)) |v| {
        try self.w("@as(u64, {d})", .{@as(u64, @intCast(v))});
        return;
    }
    switch (e.kind) {
        .identifier => {
            try self.ws(try self.sanitizeIdent(e.data.identifier.name));
        },
        .binary_op => {
            const b = e.data.binary_op;
            if (b.op == .bit_and) {
                if (constIntVal(self, b.right, scope)) |m| if (m >= 0 and m <= u64_max_i128) {
                    const mu: u64 = @intCast(m);
                    if (mu == std.math.maxInt(u64)) {
                        try emitMod64(self, b.left, scope);
                    } else {
                        try self.ws("(");
                        try emitMod64(self, b.left, scope);
                        try self.w(" & @as(u64, {d}))", .{mu});
                    }
                    return;
                };
                if (constIntVal(self, b.left, scope)) |m| if (m >= 0 and m <= u64_max_i128) {
                    const mu: u64 = @intCast(m);
                    if (mu == std.math.maxInt(u64)) {
                        try emitMod64(self, b.right, scope);
                    } else {
                        try self.ws("(");
                        try emitMod64(self, b.right, scope);
                        try self.w(" & @as(u64, {d}))", .{mu});
                    }
                    return;
                };
            }
            if (b.op == .bit_rshift) {
                try self.ws("__zy_u64_shr(");
                try emitAsU64(self, b.left, scope);
                try self.ws(", ");
                try emitAsU64(self, b.right, scope);
                try self.ws(")");
                return;
            }
            const sym: []const u8 = switch (b.op) {
                .bit_and => "&",
                .bit_or => "|",
                .bit_xor => "^",
                .floordiv => "/",
                .mod => "%",
                else => unreachable,
            };
            try self.ws("(");
            try emitAsU64(self, b.left, scope);
            try self.w(" {s} ", .{sym});
            try emitAsU64(self, b.right, scope);
            try self.ws(")");
        },
        .call => try emitU64Call(self, e.data.call, scope),
        else => unreachable,
    }
}

/// Emit an expression's exact low 64 two's-complement bits as `u64`.
fn emitMod64(self: *Codegen, e: *Node, scope: *Scope) CodegenError!void {
    if (isU64Expr(self, e, scope)) return emitAsU64(self, e, scope);
    if (constIntVal(self, e, scope)) |v| {
        const u: u64 = if (v >= 0) @intCast(v) else @bitCast(@as(i64, @intCast(v)));
        try self.w("@as(u64, {d})", .{u});
        return;
    }
    switch (e.kind) {
        .binary_op => {
            const b = e.data.binary_op;
            if (b.op == .bit_lshift) {
                try self.ws("__zy_u64_shl(");
                try emitMod64(self, b.left, scope);
                try self.ws(", ");
                try emitAsU64(self, b.right, scope);
                try self.ws(")");
                return;
            }
            if (b.op == .add or b.op == .sub or b.op == .mul) {
                const sym: []const u8 = switch (b.op) {
                    .add => "+%",
                    .sub => "-%",
                    .mul => "*%",
                    else => unreachable,
                };
                try self.ws("(");
                try emitMod64(self, b.left, scope);
                try self.w(" {s} ", .{sym});
                try emitMod64(self, b.right, scope);
                try self.ws(")");
                return;
            }
        },
        .unary_op => if (e.data.unary_op.op == .neg) {
            try self.ws("(@as(u64, 0) -% ");
            try emitMod64(self, e.data.unary_op.operand, scope);
            try self.ws(")");
            return;
        },
        else => {},
    }
    // General leaf: native integer -> bitCast, boxed ZyInt -> .low64().
    if (expr_mod.isNativeIntExpr(e, scope)) {
        try self.ws("@as(u64, @bitCast(@as(i64, ");
        try expr_mod.emitNativeInt(self, e, scope);
        try self.ws(")))");
        return;
    }
    if (expr_mod.identIsNativeInt(self, e, scope)) {
        try self.ws("@as(u64, @bitCast(@as(i64, @intCast(");
        try self.emitExpr(e, scope);
        try self.ws("))))");
        return;
    }
    try self.ws("(");
    try self.emitAsZyInt(e, scope);
    try self.ws(").low64()");
}

/// True when `e` references a promoted `u64` local, a `fastu64` call, or a
/// 64-bit mask constant (so we don't perturb ordinary small-int expressions).
fn mentionsU64(self: *Codegen, e: *Node, scope: *Scope) bool {
    if (e.kind == .identifier) {
        if (self.isU64Var(e.data.identifier.name)) return true;
        if (constIntVal(self, e, scope)) |v| return v > small_max_i128 and v <= u64_max_i128;
        return false;
    }
    if (e.kind == .int_literal) return e.data.int_literal.value > small_max_i128 and e.data.int_literal.value <= u64_max_i128;
    if (e.kind == .call) return u64CallReady(self, e.data.call, scope);
    if (e.kind == .binary_op) return mentionsU64(self, e.data.binary_op.left, scope) or mentionsU64(self, e.data.binary_op.right, scope);
    return false;
}

/// Fast path in `expr.emitBinary` for masked 64-bit ops and operations over
/// `u64`-proven values (`r % 1000`, `r % keys`, `(r >> 8) % 26`, `(a * b) & M`,
/// `(r >> 40) % 16 == 0`, etc.). Returns true if emitted.
pub fn emitBinaryU64(self: *Codegen, node: *Node, scope: *Scope) CodegenError!bool {
    const b = node.data.binary_op;
    switch (b.op) {
        .bit_and => {
            // `(expr) & mask` where `0 <= mask <= 2^64 - 1`: exact low 64 bits
            // with zero intermediate big-int allocations!
            const mask_right = constIntVal(self, b.right, scope);
            const mask_left = constIntVal(self, b.left, scope);
            const has_mask = (mask_right != null and mask_right.? >= 0 and mask_right.? <= u64_max_i128) or
                (mask_left != null and mask_left.? >= 0 and mask_left.? <= u64_max_i128);
            if (has_mask and isU64Expr(self, node, scope)) {
                const mval: i128 = if (mask_right != null and mask_right.? >= 0 and mask_right.? <= u64_max_i128) mask_right.? else mask_left.?;
                if (mval <= small_max_i128) {
                    try self.ws("ZyInt.fromI64(@intCast(");
                    try emitAsU64(self, node, scope);
                    try self.ws("))");
                } else {
                    try self.ws("ZyInt.fromWord(");
                    try emitAsU64(self, node, scope);
                    try self.ws(")");
                }
                return true;
            }
            if (isU64Expr(self, node, scope) and mentionsU64(self, node, scope)) {
                try self.ws("ZyInt.fromWord(");
                try emitAsU64(self, node, scope);
                try self.ws(")");
                return true;
            }
        },
        .bit_or, .bit_xor, .bit_rshift => {
            if (isU64Expr(self, node, scope) and mentionsU64(self, node, scope)) {
                try self.ws("ZyInt.fromWord(");
                try emitAsU64(self, node, scope);
                try self.ws(")");
                return true;
            }
        },
        .mod => {
            if (isU64Expr(self, b.left, scope) and mentionsU64(self, b.left, scope)) {
                if (constIntVal(self, b.right, scope)) |rv| if (rv > 0 and rv <= u64_max_i128) {
                    if (rv <= small_max_i128 + 1) {
                        try self.ws("ZyInt.fromI64(@intCast((");
                        try emitAsU64(self, b.left, scope);
                        try self.w(") % @as(u64, {d})))", .{@as(u64, @intCast(rv))});
                    } else {
                        try self.ws("ZyInt.fromWord((");
                        try emitAsU64(self, b.left, scope);
                        try self.w(") % @as(u64, {d}))", .{@as(u64, @intCast(rv))});
                    }
                    return true;
                };
                try self.ws("ZyInt.modU64(");
                try emitAsU64(self, b.left, scope);
                try self.ws(", ");
                const close = try expr_mod.openDivisorCheck(self, b.right, node);
                try self.emitAsZyInt(b.right, scope);
                try self.ws(close);
                try self.ws(")");
                return true;
            }
        },
        .floordiv => {
            if (isU64Expr(self, b.left, scope) and mentionsU64(self, b.left, scope)) {
                if (constIntVal(self, b.right, scope)) |rv| if (rv > 0 and rv <= u64_max_i128) {
                    try self.ws("ZyInt.fromWord((");
                    try emitAsU64(self, b.left, scope);
                    try self.w(") / @as(u64, {d}))", .{@as(u64, @intCast(rv))});
                    return true;
                };
                try self.ws("ZyInt.floordivU64(");
                try emitAsU64(self, b.left, scope);
                try self.ws(", ");
                const close = try expr_mod.openDivisorCheck(self, b.right, node);
                try self.emitAsZyInt(b.right, scope);
                try self.ws(close);
                try self.ws(")");
                return true;
            }
        },
        .eq, .neq, .lt, .gt, .le, .ge => {
            if (isU64Expr(self, b.left, scope) and isU64Expr(self, b.right, scope) and
                (mentionsU64(self, b.left, scope) or mentionsU64(self, b.right, scope)))
            {
                const sym: []const u8 = switch (b.op) {
                    .eq => "==",
                    .neq => "!=",
                    .lt => "<",
                    .gt => ">",
                    .le => "<=",
                    .ge => ">=",
                    else => unreachable,
                };
                try self.ws("(");
                try emitAsU64(self, b.left, scope);
                try self.w(" {s} ", .{sym});
                try emitAsU64(self, b.right, scope);
                try self.ws(")");
                return true;
            }
        },
        else => {},
    }
    return false;
}
