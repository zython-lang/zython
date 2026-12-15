// Integer-unboxing analysis for local `list` and `set` variables.
//
// Python `int` lowers by default to Zython's arbitrary-precision `ZyInt`.
// Correct but slower than raw machine integers when a local container only
// ever holds integers that provably fit in signed 64-bit (`i64`).
//
// This module proves, per monomorphized function body, which `list` and `set`
// locals can store native `i64` elements (`ZyList(i64)` / `ZySet(i64)`) with
// zero observable behavior difference from Python.
//
// Soundness (conservative):
//   - Any function calling `locals()`, `globals()`, `eval()` or `exec()` is
//     skipped entirely.
//   - Parameters, globals, `nonlocal`s, closure-captured variables, rebound
//     variables, chained-assignment targets, variables first bound inside a
//     nested branch, and variables referenced inside nested functions, classes,
//     lambdas or comprehensions are excluded.
//   - Every mention of a candidate is walked exhaustively via `ast.forEachChild`
//     so no AST form can slip past as an unchecked escape.
//   - Every element stored into a native-int list or set (initial literal,
//     reassignment literal, `append`, `insert`, `xs[i] = v`, `add`, `remove`,
//     `discard`, `in`/`not in`) must be provably native-safe (`<= 63` bits).
const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");

const Node = ast.Node;
const Type = types.Type;
const TypeStore = types.TypeStore;

pub const NameSet = std.StringHashMap(void);

const Ctx = struct {
    arena: std.mem.Allocator,
    store: *TypeStore,
    native_vars: *std.StringHashMap(u32),
    candidates: *NameSet,
    allow_list_elem: bool,

    fn typeOf(self: *const Ctx, node: *Node) ?*Type {
        if (node.type_id == 0) return null;
        if (node.type_id - 1 >= self.store.types.items.len) return null;
        return self.store.types.items[node.type_id - 1];
    }
};

fn fitsI64(v: i128) bool {
    return v >= std.math.minInt(i64) and v <= std.math.maxInt(i64);
}

/// Bit-width bounds for native-safe integers:
/// - `len(x)` returns a container length, bounded below 2^48 on 64-bit hosts.
/// - an element read from a native `ZyList(i64)` can be any signed 64-bit int.
const len_bits: u32 = 47;
const list_elem_bits: u32 = 63;

/// Return an upper bound on log2(|e|) when `e` is provably an integer/bool
/// expression built only from native-safe leaves, or null otherwise.
/// Storing/testing against `i64` requires `bits <= 63` (rejecting minInt(i64)
/// and any expression that could overflow signed 64-bit).
fn nativeSafeBits(ctx: *const Ctx, e: *Node) ?u32 {
    switch (e.kind) {
        .int_literal => {
            const v = e.data.int_literal.value;
            if (!fitsI64(v)) return null;
            const mag: u128 = @intCast(if (v < 0) -v else v);
            return 128 - @as(u32, @clz(mag));
        },
        .bool_literal => return 1,
        .identifier => return ctx.native_vars.get(e.data.identifier.name),
        .unary_op => {
            if (e.data.unary_op.op != .neg) return null;
            return nativeSafeBits(ctx, e.data.unary_op.operand);
        },
        .binary_op => {
            const b = e.data.binary_op;
            const l = nativeSafeBits(ctx, b.left) orelse return null;
            const r = nativeSafeBits(ctx, b.right) orelse return null;
            return switch (b.op) {
                .add, .sub => @max(l, r) + 1,
                .mul => l + r,
                .floordiv, .bit_rshift => l,
                .mod => r,
                .bit_and, .bit_or, .bit_xor => @max(l, r),
                .bit_lshift => if (b.right.kind == .int_literal and b.right.data.int_literal.value >= 0 and b.right.data.int_literal.value < 64)
                    l + @as(u32, @intCast(b.right.data.int_literal.value))
                else
                    null,
                else => null,
            };
        },
        .if_expr => {
            const ie = e.data.if_expr;
            const t = nativeSafeBits(ctx, ie.then_val) orelse return null;
            const f = nativeSafeBits(ctx, ie.else_val) orelse return null;
            return @max(t, f);
        },
        .index => {
            if (!ctx.allow_list_elem) return null;
            const t = e.data.index.target;
            if (t.kind == .identifier and ctx.candidates.contains(t.data.identifier.name)) return list_elem_bits;
            return null;
        },
        .call => {
            const c = e.data.call;
            if (c.callee.kind == .identifier and std.mem.eql(u8, c.callee.data.identifier.name, "len") and
                c.args.len == 1 and c.kwargs.len == 0 and c.star_args == null and c.star_kwargs == null)
            {
                return len_bits;
            }
            return null;
        },
        else => return null,
    }
}

fn exprIsNativeSafe(ctx: *const Ctx, e: *Node) bool {
    const bits = nativeSafeBits(ctx, e) orelse return false;
    return bits <= 63;
}

fn isListInit(e: *Node) bool {
    return e.kind == .list;
}

fn isSetInit(e: *Node) bool {
    return e.kind == .set;
}

fn isReflectCall(c: ast.Call) bool {
    if (c.callee.kind != .identifier) return false;
    const f = c.callee.data.identifier.name;
    return std.mem.eql(u8, f, "locals") or std.mem.eql(u8, f, "globals") or
        std.mem.eql(u8, f, "eval") or std.mem.eql(u8, f, "exec");
}

fn forEachForTarget(names: []const u8, ctx: anytype, comptime f: fn (@TypeOf(ctx), []const u8) void) void {
    var it = std.mem.splitScalar(u8, names, ',');
    while (it.next()) |part| {
        const nm = std.mem.trim(u8, part, " \t()");
        if (nm.len > 0) f(ctx, nm);
    }
}

/// Exhaustive check: does `root` read, bind, or otherwise mention `name`
/// anywhere (or call `locals`/`globals`/`eval`/`exec`)?
fn nodeMentionsName(root: *Node, name: []const u8) bool {
    const V = struct {
        name: []const u8,
        found: bool = false,

        fn hit(v: *@This(), nm: []const u8) void {
            if (nm.len > 0 and std.mem.eql(u8, nm, v.name)) v.found = true;
        }

        fn visit(v: *@This(), n: *Node) void {
            if (v.found) return;
            switch (n.kind) {
                .identifier => v.hit(n.data.identifier.name),
                .assign => {
                    v.hit(n.data.assign.target);
                    for (n.data.assign.extra_targets) |et| {
                        if (et.kind == .identifier) v.hit(et.data.identifier.name);
                    }
                },
                .aug_assign => v.hit(n.data.aug_assign.target),
                .for_stmt => forEachForTarget(n.data.for_stmt.var_name, v, hit),
                .tuple_unpack => for (n.data.tuple_unpack.targets) |t| v.hit(t),
                .with_stmt => for (n.data.with_stmt.items) |it| {
                    if (it.var_name) |vn| v.hit(vn);
                },
                .try_stmt => {
                    const t = n.data.try_stmt;
                    for (t.handlers) |h| {
                        if (h.name) |vn| v.hit(vn);
                        for (h.types) |tn| v.hit(tn);
                    }
                    if (t.except_body) |eb| for (eb) |x| visit(v, x);
                },
                .walrus_expr => v.hit(n.data.walrus_expr.name),
                .global_stmt => for (n.data.global_stmt.names) |g| v.hit(g),
                .nonlocal_stmt => for (n.data.nonlocal_stmt.names) |g| v.hit(g),
                .function_def => v.hit(n.data.function_def.name),
                .class_def => v.hit(n.data.class_def.name),
                .match_stmt => {
                    ast.forEachBound(n, v, hit);
                },
                .call => if (isReflectCall(n.data.call)) {
                    v.found = true;
                    return;
                },
                else => {},
            }
            if (!v.found) ast.forEachChild(n, v, visit);
        }
    };
    var v = V{ .name = name };
    V.visit(&v, root);
    return v.found;
}

fn exprReadsName(e: *Node, name: []const u8) bool {
    return nodeMentionsName(e, name);
}

fn stmtMentionsName(s: *Node, name: []const u8) bool {
    return nodeMentionsName(s, name);
}

/// Scan the function body for locals that cannot be unboxed (non-local,
/// captured/referenced in nested scopes or comprehensions, rebound, chained,
/// bound by `for`/`with`/`except`/`del`/unpack/walrus/`match`). Returns false
/// if the function calls `locals`/`globals`/`eval`/`exec`.
fn scanExcludedLocals(body: []*Node, excluded: *NameSet) bool {
    const S = struct {
        excluded: *NameSet,
        has_reflect: bool = false,

        fn mark(s: *@This(), nm: []const u8) void {
            if (nm.len > 0) s.excluded.put(nm, {}) catch {};
        }

        fn markAllIdents(n: *Node, ex: *NameSet) void {
            const M = struct {
                ex: *NameSet,
                fn walk(m: *@This(), x: *Node) void {
                    if (x.kind == .identifier) m.ex.put(x.data.identifier.name, {}) catch {};
                    if (x.kind == .try_stmt) if (x.data.try_stmt.except_body) |eb| for (eb) |st| walk(m, st);
                    ast.forEachChild(x, m, walk);
                }
            };
            var m = M{ .ex = ex };
            M.walk(&m, n);
        }

        fn visit(s: *@This(), n: *Node) void {
            if (s.has_reflect) return;
            switch (n.kind) {
                .call => if (isReflectCall(n.data.call)) {
                    s.has_reflect = true;
                    return;
                },
                .function_def => {
                    s.mark(n.data.function_def.name);
                    markAllIdents(n, s.excluded);
                    return;
                },
                .class_def => {
                    s.mark(n.data.class_def.name);
                    markAllIdents(n, s.excluded);
                    return;
                },
                .lambda_expr, .list_comp, .set_comp, .dict_comp => {
                    markAllIdents(n, s.excluded);
                    return;
                },
                .global_stmt => for (n.data.global_stmt.names) |g| s.mark(g),
                .nonlocal_stmt => for (n.data.nonlocal_stmt.names) |g| s.mark(g),
                .for_stmt => forEachForTarget(n.data.for_stmt.var_name, s, mark),
                .tuple_unpack => for (n.data.tuple_unpack.targets) |t| s.mark(t),
                .with_stmt => for (n.data.with_stmt.items) |it| {
                    if (it.var_name) |vn| s.mark(vn);
                },
                .del_stmt => if (n.data.del_stmt.target.kind == .identifier) s.mark(n.data.del_stmt.target.data.identifier.name),
                .try_stmt => {
                    for (n.data.try_stmt.handlers) |h| if (h.name) |vn| s.mark(vn);
                    if (n.data.try_stmt.except_body) |eb| for (eb) |st| visit(s, st);
                },
                .walrus_expr => s.mark(n.data.walrus_expr.name),
                .match_stmt => ast.forEachBound(n, s, mark),
                .assign => if (n.rebinds or n.data.assign.extra_targets.len != 0) {
                    s.mark(n.data.assign.target);
                    for (n.data.assign.extra_targets) |et| {
                        if (et.kind == .identifier) s.mark(et.data.identifier.name);
                    }
                },
                else => {},
            }
            ast.forEachChild(n, s, visit);
        }
    };
    var s = S{ .excluded = excluded };
    for (body) |st| S.visit(&s, st);
    return !s.has_reflect;
}

/// Record how many `for` statements bind each variable and which names are
/// written by any non-`for` binding in `body`. A `for` target is only treated
/// as a native-safe loop variable when it is bound by exactly one `for` and
/// never reassigned or excluded elsewhere in the function.
fn collectLoopVarWrites(
    body: []*Node,
    exclude: ?*const NameSet,
    for_counts: *std.StringHashMap(u32),
    non_for_writes: *NameSet,
) void {
    if (exclude) |ex| {
        var it = ex.keyIterator();
        while (it.next()) |k| non_for_writes.put(k.*, {}) catch {};
    }
    const W = struct {
        fc: *std.StringHashMap(u32),
        nfw: *NameSet,

        fn markNonFor(w: *@This(), nm: []const u8) void {
            if (nm.len > 0) w.nfw.put(nm, {}) catch {};
        }

        fn visit(w: *@This(), n: *Node) void {
            switch (n.kind) {
                .function_def => {
                    w.markNonFor(n.data.function_def.name);
                    for (n.data.function_def.params) |p| if (p.default) |d| visit(w, d);
                    for (n.data.function_def.decorators) |d| visit(w, d);
                    return;
                },
                .class_def => {
                    w.markNonFor(n.data.class_def.name);
                    for (n.data.class_def.decorators) |d| visit(w, d);
                    return;
                },
                .lambda_expr => {
                    for (n.data.lambda_expr.params) |p| if (p.default) |d| visit(w, d);
                    return;
                },
                .for_stmt => {
                    const raw = n.data.for_stmt.var_name;
                    if (std.mem.indexOfScalar(u8, raw, ',') != null) {
                        forEachForTarget(raw, w, markNonFor);
                    } else if (raw.len > 0) {
                        const prev = w.fc.get(raw) orelse 0;
                        w.fc.put(raw, prev + 1) catch {};
                    }
                },
                .assign => {
                    w.markNonFor(n.data.assign.target);
                    for (n.data.assign.extra_targets) |et| {
                        if (et.kind == .identifier) w.markNonFor(et.data.identifier.name);
                    }
                },
                .aug_assign => w.markNonFor(n.data.aug_assign.target),
                .tuple_unpack => for (n.data.tuple_unpack.targets) |t| w.markNonFor(t),
                .with_stmt => for (n.data.with_stmt.items) |it| {
                    if (it.var_name) |vn| w.markNonFor(vn);
                },
                .del_stmt => if (n.data.del_stmt.target.kind == .identifier) w.markNonFor(n.data.del_stmt.target.data.identifier.name),
                .walrus_expr => w.markNonFor(n.data.walrus_expr.name),
                .global_stmt => for (n.data.global_stmt.names) |g| w.markNonFor(g),
                .nonlocal_stmt => for (n.data.nonlocal_stmt.names) |g| w.markNonFor(g),
                .try_stmt => {
                    for (n.data.try_stmt.handlers) |h| if (h.name) |vn| w.markNonFor(vn);
                    if (n.data.try_stmt.except_body) |eb| for (eb) |st| visit(w, st);
                },
                .match_stmt => ast.forEachBound(n, w, markNonFor),
                else => {},
            }
            ast.forEachChild(n, w, visit);
        }
    };
    var w = W{ .fc = for_counts, .nfw = non_for_writes };
    for (body) |st| W.visit(&w, st);
}

fn collectNativeLoopVarsPass(
    ctx: *Ctx,
    body: []*Node,
    for_counts: *const std.StringHashMap(u32),
    non_for_writes: *const NameSet,
    allow_list_iter: bool,
    changed: *bool,
) void {
    for (body) |s| {
        switch (s.kind) {
            .for_stmt => {
                const f = s.data.for_stmt;
                const vn = f.var_name;
                if (vn.len > 0 and (for_counts.get(vn) orelse 0) == 1 and !non_for_writes.contains(vn)) {
                    var bits: ?u32 = null;
                    if (f.iter.kind == .call and f.iter.data.call.callee.kind == .identifier and
                        std.mem.eql(u8, f.iter.data.call.callee.data.identifier.name, "range") and
                        f.iter.data.call.kwargs.len == 0 and f.iter.data.call.star_args == null and f.iter.data.call.star_kwargs == null)
                    {
                        const rargs = f.iter.data.call.args;
                        if (rargs.len == 1) {
                            // `range(stop)` starts at 0 with step 1: cannot reach 2^63 in a finite run.
                            // Use the proven bit width of `stop` when known (so `i * i` stays native
                            // for small bounds), otherwise 63 bits (allowing `append(i)` while keeping
                            // `append(i * i)` boxed).
                            bits = if (nativeSafeBits(ctx, rargs[0])) |b| (if (b <= 63) b else 63) else 63;
                        } else if (rargs.len == 2 or rargs.len == 3) {
                            // `range(start, stop[, step])`: only native-safe when every bound is
                            // provably <= 63 bits (e.g. rejects `range(10**30, 10**30 + 3)` or
                            // unbounded parameters).
                            const b0 = nativeSafeBits(ctx, rargs[0]);
                            const b1 = nativeSafeBits(ctx, rargs[1]);
                            const b2_ok = if (rargs.len == 3) blk: {
                                const b2 = nativeSafeBits(ctx, rargs[2]) orelse break :blk false;
                                break :blk b2 <= 63;
                            } else true;
                            if (b0 != null and b1 != null and b0.? <= 63 and b1.? <= 63 and b2_ok) {
                                bits = @max(b0.?, b1.?);
                            }
                        }
                    } else if (allow_list_iter and f.iter.kind == .identifier and ctx.candidates.contains(f.iter.data.identifier.name)) {
                        bits = list_elem_bits;
                    }
                    if (bits) |b| {
                        const prev = ctx.native_vars.get(vn);
                        if (prev == null or prev.? != b) {
                            ctx.native_vars.put(vn, b) catch {};
                            changed.* = true;
                        }
                    }
                }
                collectNativeLoopVarsPass(ctx, f.body, for_counts, non_for_writes, allow_list_iter, changed);
                if (f.orelse_body) |ob| collectNativeLoopVarsPass(ctx, ob, for_counts, non_for_writes, allow_list_iter, changed);
            },
            .while_stmt => {
                collectNativeLoopVarsPass(ctx, s.data.while_stmt.body, for_counts, non_for_writes, allow_list_iter, changed);
                if (s.data.while_stmt.orelse_body) |ob| collectNativeLoopVarsPass(ctx, ob, for_counts, non_for_writes, allow_list_iter, changed);
            },
            .if_stmt => {
                collectNativeLoopVarsPass(ctx, s.data.if_stmt.then_body, for_counts, non_for_writes, allow_list_iter, changed);
                if (s.data.if_stmt.else_body) |eb| collectNativeLoopVarsPass(ctx, eb, for_counts, non_for_writes, allow_list_iter, changed);
            },
            .with_stmt => collectNativeLoopVarsPass(ctx, s.data.with_stmt.body, for_counts, non_for_writes, allow_list_iter, changed),
            .try_stmt => {
                const t = s.data.try_stmt;
                collectNativeLoopVarsPass(ctx, t.body, for_counts, non_for_writes, allow_list_iter, changed);
                for (t.handlers) |h| collectNativeLoopVarsPass(ctx, h.body, for_counts, non_for_writes, allow_list_iter, changed);
                if (t.except_body) |eb| collectNativeLoopVarsPass(ctx, eb, for_counts, non_for_writes, allow_list_iter, changed);
                if (t.orelse_body) |ob| collectNativeLoopVarsPass(ctx, ob, for_counts, non_for_writes, allow_list_iter, changed);
                if (t.finally_body) |fb| collectNativeLoopVarsPass(ctx, fb, for_counts, non_for_writes, allow_list_iter, changed);
            },
            .match_stmt => for (s.data.match_stmt.cases) |cs| collectNativeLoopVarsPass(ctx, cs.body, for_counts, non_for_writes, allow_list_iter, changed),
            else => {},
        }
    }
}

fn recomputeNativeLoopVars(
    ctx: *Ctx,
    body: []*Node,
    for_counts: *const std.StringHashMap(u32),
    non_for_writes: *const NameSet,
    allow_list_iter: bool,
) void {
    ctx.native_vars.clearRetainingCapacity();
    var changed = true;
    while (changed) {
        changed = false;
        collectNativeLoopVarsPass(ctx, body, for_counts, non_for_writes, allow_list_iter, &changed);
    }
}

/// Every mention of the list in `e` is an element read `name[i]` (boxed back
/// to a Python int at the read, see codegen expr `.index`), `len(name)`, or a
/// supported method call. Passing the list itself anywhere keeps it boxed.
fn exprListUseOk(ctx: *const Ctx, e: *Node, name: []const u8) bool {
    if (!exprReadsName(e, name)) return true;
    switch (e.kind) {
        .index => {
            if (e.data.index.target.kind == .identifier and
                std.mem.eql(u8, e.data.index.target.data.identifier.name, name))
            {
                return exprListUseOk(ctx, e.data.index.index, name);
            }
            return exprListUseOk(ctx, e.data.index.target, name) and exprListUseOk(ctx, e.data.index.index, name);
        },
        .call => {
            const c = e.data.call;
            if (c.kwargs.len != 0 or c.star_args != null or c.star_kwargs != null) return false;
            if (c.callee.kind == .identifier and std.mem.eql(u8, c.callee.data.identifier.name, "len") and
                c.args.len == 1 and c.args[0].kind == .identifier and
                std.mem.eql(u8, c.args[0].data.identifier.name, name))
            {
                return true;
            }
            if (c.callee.kind == .member and c.callee.data.member.target.kind == .identifier and
                std.mem.eql(u8, c.callee.data.member.target.data.identifier.name, name))
            {
                const m = c.callee.data.member.name;
                if (std.mem.eql(u8, m, "append") and c.args.len == 1) return exprIsNativeSafe(ctx, c.args[0]) and exprListUseOk(ctx, c.args[0], name);
                if (std.mem.eql(u8, m, "insert") and c.args.len == 2)
                    return exprIsNativeSafe(ctx, c.args[0]) and exprIsNativeSafe(ctx, c.args[1]) and
                        exprListUseOk(ctx, c.args[0], name) and exprListUseOk(ctx, c.args[1], name);
                if ((std.mem.eql(u8, m, "clear") or std.mem.eql(u8, m, "reverse") or
                    std.mem.eql(u8, m, "sort") or std.mem.eql(u8, m, "pop")) and c.args.len == 0) return true;
                return false;
            }
            if (exprReadsName(c.callee, name)) return false;
            for (c.args) |a| if (!exprListUseOk(ctx, a, name)) return false;
            return true;
        },
        .binary_op => {
            const b = e.data.binary_op;
            // `v in xs` passes the list itself.
            if (b.op == .in or b.op == .not_in) return !exprReadsName(b.right, name) and exprListUseOk(ctx, b.left, name);
            return exprListUseOk(ctx, b.left, name) and exprListUseOk(ctx, b.right, name);
        },
        .unary_op => return exprListUseOk(ctx, e.data.unary_op.operand, name),
        .if_expr => {
            const ie = e.data.if_expr;
            return exprListUseOk(ctx, ie.cond, name) and exprListUseOk(ctx, ie.then_val, name) and exprListUseOk(ctx, ie.else_val, name);
        },
        .tuple => {
            for (e.data.tuple.elements) |x| if (!exprListUseOk(ctx, x, name)) return false;
            return true;
        },
        .list => {
            for (e.data.list.elements) |x| if (!exprListUseOk(ctx, x, name)) return false;
            return true;
        },
        else => return false,
    }
}

fn stmtListUseOk(ctx: *Ctx, s: *Node, name: []const u8) bool {
    switch (s.kind) {
        .assign => {
            const a = s.data.assign;
            if (a.target.len > 0 and std.mem.eql(u8, a.target, name)) {
                if (a.extra_targets.len != 0 or !isListInit(a.value)) return false;
                for (a.value.data.list.elements) |el| {
                    if (!exprIsNativeSafe(ctx, el) or !exprListUseOk(ctx, el, name)) return false;
                }
                return true;
            }
            if (a.target_node) |tn| {
                if (tn.kind == .index and tn.data.index.target.kind == .identifier and
                    std.mem.eql(u8, tn.data.index.target.data.identifier.name, name))
                {
                    return exprIsNativeSafe(ctx, a.value) and
                        exprListUseOk(ctx, a.value, name) and
                        exprListUseOk(ctx, tn.data.index.index, name);
                }
                if (exprReadsName(tn, name)) return false;
            }
            return exprListUseOk(ctx, a.value, name);
        },
        .aug_assign => {
            const a = s.data.aug_assign;
            if (a.target.len > 0 and std.mem.eql(u8, a.target, name)) return false;
            if (a.target_node) |tn| if (exprReadsName(tn, name)) return false;
            return exprListUseOk(ctx, a.value, name);
        },
        .expr_stmt => return exprListUseOk(ctx, s.data.expr_stmt.expr, name),
        .return_stmt => {
            if (s.data.return_stmt.value) |v| return exprListUseOk(ctx, v, name);
            return true;
        },
        .for_stmt => {
            const f = s.data.for_stmt;
            const iter_is_name = f.iter.kind == .identifier and std.mem.eql(u8, f.iter.data.identifier.name, name);
            if (!iter_is_name and exprReadsName(f.iter, name)) return false;
            for (f.body) |b| if (!stmtListUseOk(ctx, b, name)) return false;
            if (f.orelse_body) |ob| for (ob) |b| if (!stmtListUseOk(ctx, b, name)) return false;
            return true;
        },
        .while_stmt => {
            const w = s.data.while_stmt;
            if (!exprListUseOk(ctx, w.cond, name)) return false;
            for (w.body) |b| if (!stmtListUseOk(ctx, b, name)) return false;
            if (w.orelse_body) |ob| for (ob) |b| if (!stmtListUseOk(ctx, b, name)) return false;
            return true;
        },
        .if_stmt => {
            const i = s.data.if_stmt;
            if (!exprListUseOk(ctx, i.cond, name)) return false;
            for (i.then_body) |b| if (!stmtListUseOk(ctx, b, name)) return false;
            if (i.else_body) |eb| for (eb) |b| if (!stmtListUseOk(ctx, b, name)) return false;
            return true;
        },
        .with_stmt => {
            const w = s.data.with_stmt;
            for (w.items) |it| if (exprReadsName(it.expr, name)) return false;
            for (w.body) |b| if (!stmtListUseOk(ctx, b, name)) return false;
            return true;
        },
        .try_stmt => {
            const t = s.data.try_stmt;
            for (t.body) |b| if (!stmtListUseOk(ctx, b, name)) return false;
            for (t.handlers) |h| for (h.body) |b| if (!stmtListUseOk(ctx, b, name)) return false;
            if (t.except_body) |eb| for (eb) |b| if (!stmtListUseOk(ctx, b, name)) return false;
            if (t.orelse_body) |ob| for (ob) |b| if (!stmtListUseOk(ctx, b, name)) return false;
            if (t.finally_body) |fb| for (fb) |b| if (!stmtListUseOk(ctx, b, name)) return false;
            return true;
        },
        else => return !stmtMentionsName(s, name),
    }
}

/// Populate `out` with names of `list` locals in `body` that can store native i64.
pub fn collectNativeIntLists(
    arena: std.mem.Allocator,
    store: *TypeStore,
    body: []*Node,
    exclude: ?*const NameSet,
    out: *NameSet,
) void {
    var excluded = NameSet.init(arena);
    if (exclude) |ex| {
        var it = ex.keyIterator();
        while (it.next()) |k| excluded.put(k.*, {}) catch {};
    }
    if (!scanExcludedLocals(body, &excluded)) return;

    var native_vars = std.StringHashMap(u32).init(arena);
    var candidates = NameSet.init(arena);
    var ctx = Ctx{
        .arena = arena,
        .store = store,
        .native_vars = &native_vars,
        .candidates = &candidates,
        .allow_list_elem = true,
    };

    var first_seen = NameSet.init(arena);
    for (body, 0..) |s, idx| {
        if (s.kind != .assign) continue;
        const a = s.data.assign;
        if (a.target.len == 0 or a.target_node != null or a.extra_targets.len != 0) continue;
        if (first_seen.contains(a.target)) continue;
        first_seen.put(a.target, {}) catch {};
        if (excluded.contains(a.target)) continue;
        var mentioned_earlier = false;
        for (body[0..idx]) |prev| {
            if (stmtMentionsName(prev, a.target)) {
                mentioned_earlier = true;
                break;
            }
        }
        if (mentioned_earlier) continue;
        if (!isListInit(a.value)) continue;
        const lt = ctx.typeOf(a.value) orelse continue;
        if (lt.kind != .list) continue;
        const et = lt.elem orelse continue;
        if (et.kind != .int or !et.int.boxed) continue;
        candidates.put(a.target, {}) catch {};
    }
    if (candidates.count() == 0) return;

    var for_counts = std.StringHashMap(u32).init(arena);
    var non_for_writes = NameSet.init(arena);
    collectLoopVarWrites(body, exclude, &for_counts, &non_for_writes);

    var changed = true;
    while (changed) {
        changed = false;
        recomputeNativeLoopVars(&ctx, body, &for_counts, &non_for_writes, true);
        var doomed = std.ArrayList([]const u8).empty;
        var it = candidates.keyIterator();
        while (it.next()) |k| {
            const name = k.*;
            var ok = true;
            for (body) |s| {
                if (!stmtListUseOk(&ctx, s, name)) {
                    ok = false;
                    break;
                }
            }
            if (!ok) doomed.append(arena, name) catch {};
        }
        for (doomed.items) |name| {
            if (candidates.remove(name)) changed = true;
        }
    }

    var it = candidates.keyIterator();
    while (it.next()) |k| out.put(k.*, {}) catch {};
}

// ---------------------------------------------------------------------------
// Set unboxing. A `set` local whose element type is a boxed int may store
// native `i64` elements (`ZySet(i64)`) when every use is native-safe:
// init/re-init from a set literal of native-safe ints, `s.add(e)` /
// `s.discard(e)` / `s.remove(e)` / `s.contains(e)` / `e in s` / `e not in s`
// with native-safe `e`, `len(s)`, `s.clear()`, and `s.len()`.
fn exprSetUseOk(ctx: *const Ctx, e: *Node, name: []const u8) bool {
    if (!exprReadsName(e, name)) return true;
    switch (e.kind) {
        .call => {
            const c = e.data.call;
            if (c.kwargs.len != 0 or c.star_args != null or c.star_kwargs != null) return false;
            if (c.callee.kind == .identifier and std.mem.eql(u8, c.callee.data.identifier.name, "len") and
                c.args.len == 1 and c.args[0].kind == .identifier and
                std.mem.eql(u8, c.args[0].data.identifier.name, name))
            {
                return true;
            }
            if (c.callee.kind == .member and c.callee.data.member.target.kind == .identifier and
                std.mem.eql(u8, c.callee.data.member.target.data.identifier.name, name))
            {
                const m = c.callee.data.member.name;
                if ((std.mem.eql(u8, m, "add") or std.mem.eql(u8, m, "contains") or
                    std.mem.eql(u8, m, "discard") or std.mem.eql(u8, m, "remove")) and c.args.len == 1)
                {
                    return exprIsNativeSafe(ctx, c.args[0]) and exprSetUseOk(ctx, c.args[0], name);
                }
                if ((std.mem.eql(u8, m, "len") or std.mem.eql(u8, m, "clear")) and c.args.len == 0) return true;
                return false;
            }
            if (exprReadsName(c.callee, name)) return false;
            for (c.args) |a| if (!exprSetUseOk(ctx, a, name)) return false;
            return true;
        },
        .binary_op => {
            const b = e.data.binary_op;
            switch (b.op) {
                .in, .not_in => {
                    // `x in s` / `x not in s`: codegen emits `s.contains(emitAsI64(x))`
                    // when `s` is a native-int set. That is exact iff `x` is provably
                    // a native-safe integer/bool fitting in i64.
                    if (b.right.kind == .identifier and std.mem.eql(u8, b.right.data.identifier.name, name)) {
                        return !exprReadsName(b.left, name) and exprIsNativeSafe(ctx, b.left);
                    }
                    return !exprReadsName(b.right, name) and exprSetUseOk(ctx, b.left, name);
                },
                else => return exprSetUseOk(ctx, b.left, name) and exprSetUseOk(ctx, b.right, name),
            }
        },
        .unary_op => return exprSetUseOk(ctx, e.data.unary_op.operand, name),
        .if_expr => {
            const ie = e.data.if_expr;
            return exprSetUseOk(ctx, ie.cond, name) and
                exprSetUseOk(ctx, ie.then_val, name) and
                exprSetUseOk(ctx, ie.else_val, name);
        },
        else => return false,
    }
}

fn stmtSetUseOk(ctx: *Ctx, s: *Node, name: []const u8) bool {
    switch (s.kind) {
        .assign => {
            const a = s.data.assign;
            if (a.target.len > 0 and std.mem.eql(u8, a.target, name)) {
                if (a.extra_targets.len != 0 or !isSetInit(a.value)) return false;
                for (a.value.data.set.elements) |el| {
                    if (!exprIsNativeSafe(ctx, el) or !exprSetUseOk(ctx, el, name)) return false;
                }
                return true;
            }
            if (a.target_node) |tn| {
                if (exprReadsName(tn, name)) return false;
            }
            return exprSetUseOk(ctx, a.value, name);
        },
        .aug_assign => {
            const a = s.data.aug_assign;
            if (a.target.len > 0 and std.mem.eql(u8, a.target, name)) return false;
            if (a.target_node) |tn| if (exprReadsName(tn, name)) return false;
            return exprSetUseOk(ctx, a.value, name);
        },
        .expr_stmt => return exprSetUseOk(ctx, s.data.expr_stmt.expr, name),
        .return_stmt => {
            if (s.data.return_stmt.value) |v| return exprSetUseOk(ctx, v, name);
            return true;
        },
        .for_stmt => {
            const f = s.data.for_stmt;
            if (exprReadsName(f.iter, name)) return false;
            for (f.body) |b| if (!stmtSetUseOk(ctx, b, name)) return false;
            if (f.orelse_body) |ob| for (ob) |b| if (!stmtSetUseOk(ctx, b, name)) return false;
            return true;
        },
        .while_stmt => {
            const w = s.data.while_stmt;
            if (!exprSetUseOk(ctx, w.cond, name)) return false;
            for (w.body) |b| if (!stmtSetUseOk(ctx, b, name)) return false;
            if (w.orelse_body) |ob| for (ob) |b| if (!stmtSetUseOk(ctx, b, name)) return false;
            return true;
        },
        .if_stmt => {
            const i = s.data.if_stmt;
            if (!exprSetUseOk(ctx, i.cond, name)) return false;
            for (i.then_body) |b| if (!stmtSetUseOk(ctx, b, name)) return false;
            if (i.else_body) |eb| for (eb) |b| if (!stmtSetUseOk(ctx, b, name)) return false;
            return true;
        },
        .with_stmt => {
            const w = s.data.with_stmt;
            for (w.items) |it| if (exprReadsName(it.expr, name)) return false;
            for (w.body) |b| if (!stmtSetUseOk(ctx, b, name)) return false;
            return true;
        },
        .try_stmt => {
            const t = s.data.try_stmt;
            for (t.body) |b| if (!stmtSetUseOk(ctx, b, name)) return false;
            for (t.handlers) |h| for (h.body) |b| if (!stmtSetUseOk(ctx, b, name)) return false;
            if (t.except_body) |eb| for (eb) |b| if (!stmtSetUseOk(ctx, b, name)) return false;
            if (t.orelse_body) |ob| for (ob) |b| if (!stmtSetUseOk(ctx, b, name)) return false;
            if (t.finally_body) |fb| for (fb) |b| if (!stmtSetUseOk(ctx, b, name)) return false;
            return true;
        },
        else => return !stmtMentionsName(s, name),
    }
}

/// Populate `out` with names of `set` locals in `body` that can store native i64.
pub fn collectNativeIntSets(
    arena: std.mem.Allocator,
    store: *TypeStore,
    body: []*Node,
    exclude: ?*const NameSet,
    out: *NameSet,
) void {
    var excluded = NameSet.init(arena);
    if (exclude) |ex| {
        var it = ex.keyIterator();
        while (it.next()) |k| excluded.put(k.*, {}) catch {};
    }
    if (!scanExcludedLocals(body, &excluded)) return;

    var native_vars = std.StringHashMap(u32).init(arena);
    var candidates = NameSet.init(arena);
    var ctx = Ctx{
        .arena = arena,
        .store = store,
        .native_vars = &native_vars,
        .candidates = &candidates,
        .allow_list_elem = false,
    };

    var first_seen = NameSet.init(arena);
    for (body, 0..) |s, idx| {
        if (s.kind != .assign) continue;
        const a = s.data.assign;
        if (a.target.len == 0 or a.target_node != null or a.extra_targets.len != 0) continue;
        if (first_seen.contains(a.target)) continue;
        first_seen.put(a.target, {}) catch {};
        if (excluded.contains(a.target)) continue;
        var mentioned_earlier = false;
        for (body[0..idx]) |prev| {
            if (stmtMentionsName(prev, a.target)) {
                mentioned_earlier = true;
                break;
            }
        }
        if (mentioned_earlier) continue;
        if (!isSetInit(a.value)) continue;
        const st = ctx.typeOf(a.value) orelse continue;
        if (st.kind != .set) continue;
        const et = st.elem orelse continue;
        if (et.kind != .int or !et.int.boxed) continue;
        candidates.put(a.target, {}) catch {};
    }
    if (candidates.count() == 0) return;

    var for_counts = std.StringHashMap(u32).init(arena);
    var non_for_writes = NameSet.init(arena);
    collectLoopVarWrites(body, exclude, &for_counts, &non_for_writes);

    var changed = true;
    while (changed) {
        changed = false;
        recomputeNativeLoopVars(&ctx, body, &for_counts, &non_for_writes, false);
        var doomed = std.ArrayList([]const u8).empty;
        var it = candidates.keyIterator();
        while (it.next()) |k| {
            const name = k.*;
            var ok = true;
            for (body) |s| {
                if (!stmtSetUseOk(&ctx, s, name)) {
                    ok = false;
                    break;
                }
            }
            if (!ok) doomed.append(arena, name) catch {};
        }
        for (doomed.items) |name| {
            if (candidates.remove(name)) changed = true;
        }
    }

    var it = candidates.keyIterator();
    while (it.next()) |k| out.put(k.*, {}) catch {};
}
