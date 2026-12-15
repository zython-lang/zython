//! Independent conservative verifier for compile-time ownership frees (§7).
//!
//! Zython combines compile-time ownership frees (`defer __zy_free_value(...)`,
//! loop-local frees, and owned-field overwrite frees) with its own conservative
//! GC (`runtime_gc.zig`), without reference counting. Because a false-positive
//! free causes use-after-free while a rejected free safely falls back to the GC,
//! this pass re-checks every scheduled free with an independent AST audit and
//! removes any candidate whose safety invariants cannot be independently proven.

const std = @import("std");
const ast = @import("../ast.zig");
const Node = ast.Node;
const Codegen = @import("mod.zig").Codegen;
const mem_graph = @import("mem_graph.zig");
const freshness = @import("stmt/freshness.zig");

pub var verified_locals: usize = 0;
pub var rejected_locals: usize = 0;
pub var verified_loop_locals: usize = 0;
pub var rejected_loop_locals: usize = 0;
pub var verified_fields: usize = 0;
pub var rejected_fields: usize = 0;

pub fn resetStats() void {
    verified_locals = 0;
    rejected_locals = 0;
    verified_loop_locals = 0;
    rejected_loop_locals = 0;
    verified_fields = 0;
    rejected_fields = 0;
}

pub fn report() void {
    if (!mem_graph.enabled) return;
    std.debug.print(
        "[mem] ownership_verify: {d} fn locals verified ({d} rejected), {d} loop locals verified ({d} rejected), {d} owned fields verified ({d} rejected)\n",
        .{ verified_locals, rejected_locals, verified_loop_locals, rejected_loop_locals, verified_fields, rejected_fields },
    );
}

/// True if `body` invokes dynamic scope reflection (`locals()`, `eval()`,
/// `exec()`, or 0-arg `vars()`) that can observe or retain arbitrary locals.
fn bodyHasDynamicScope(body: []*Node) bool {
    const Ctx = struct {
        hit: bool = false,
        fn visit(c: *@This(), n: *Node) void {
            if (c.hit) return;
            if (n.kind == .call and n.data.call.callee.kind == .identifier) {
                const nm = n.data.call.callee.data.identifier.name;
                if (std.mem.eql(u8, nm, "locals") or
                    std.mem.eql(u8, nm, "eval") or
                    std.mem.eql(u8, nm, "exec") or
                    (std.mem.eql(u8, nm, "vars") and n.data.call.args.len == 0 and n.data.call.kwargs.len == 0))
                {
                    c.hit = true;
                    return;
                }
            }
            ast.forEachChild(n, c, visit);
        }
    };
    var ctx = Ctx{};
    for (body) |st| Ctx.visit(&ctx, st);
    return ctx.hit;
}

/// True if `name` is declared `global` or `nonlocal` in `body` (current scope).
fn isGlobalOrNonlocal(body: []*Node, name: []const u8) bool {
    const Ctx = struct {
        target: []const u8,
        hit: bool = false,
        fn onDecl(c: *@This(), nm: []const u8, _: bool) void {
            if (std.mem.eql(u8, nm, c.target)) c.hit = true;
        }
    };
    var ctx = Ctx{ .target = name };
    for (body) |st| {
        ast.forEachOuterDecl(st, &ctx, Ctx.onDecl);
        if (ctx.hit) return true;
    }
    return false;
}

/// True if `name` appears as an identifier anywhere inside a nested `def`,
/// `lambda`, or `class` inside `body` (potential closure capture).
fn referencedInNestedScope(body: []*Node, name: []const u8) bool {
    const Inner = struct {
        target: []const u8,
        hit: bool = false,
        fn findIdent(c: *@This(), n: *Node) void {
            if (c.hit) return;
            if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, c.target)) {
                c.hit = true;
                return;
            }
            ast.forEachChild(n, c, findIdent);
        }
    };
    const Outer = struct {
        target: []const u8,
        hit: bool = false,
        fn visit(c: *@This(), n: *Node) void {
            if (c.hit) return;
            switch (n.kind) {
                .function_def, .lambda_expr, .class_def => {
                    var inner = Inner{ .target = c.target };
                    ast.forEachChild(n, &inner, Inner.findIdent);
                    if (inner.hit) {
                        c.hit = true;
                        return;
                    }
                },
                else => {},
            }
            ast.forEachChild(n, c, visit);
        }
    };
    var ctx = Outer{ .target = name };
    for (body) |st| {
        Outer.visit(&ctx, st);
        if (ctx.hit) return true;
    }
    return false;
}

fn isLowlevelAddrCall(callee: *Node) bool {
    if (callee.kind == .identifier) {
        const nm = callee.data.identifier.name;
        return std.mem.eql(u8, nm, "addr") or std.mem.eql(u8, nm, "byref");
    }
    if (callee.kind == .member) {
        const mn = callee.data.member.name;
        return std.mem.eql(u8, mn, "addr") or std.mem.eql(u8, mn, "byref");
    }
    return false;
}

/// True if `addr(name)` or `byref(name)` appears anywhere in `body`.
fn escapesViaAddr(body: []*Node, name: []const u8) bool {
    const Ctx = struct {
        target: []const u8,
        hit: bool = false,
        fn visit(c: *@This(), n: *Node) void {
            if (c.hit) return;
            if (n.kind == .call and isLowlevelAddrCall(n.data.call.callee)) {
                for (n.data.call.args) |a| {
                    if (a.kind == .identifier and std.mem.eql(u8, a.data.identifier.name, c.target)) {
                        c.hit = true;
                        return;
                    }
                }
            }
            ast.forEachChild(n, c, visit);
        }
    };
    var ctx = Ctx{ .target = name };
    for (body) |st| {
        Ctx.visit(&ctx, st);
        if (ctx.hit) return true;
    }
    return false;
}

/// True if `expr` directly returns or packages `name` as a returned value
/// (e.g., `return x`, `return (x, 1)`, `return x if c else y`).
fn exprDirectlyExposes(e: *Node, name: []const u8) bool {
    return switch (e.kind) {
        .identifier => std.mem.eql(u8, e.data.identifier.name, name),
        .tuple => blk: {
            for (e.data.tuple.elements) |el| if (exprDirectlyExposes(el, name)) break :blk true;
            break :blk false;
        },
        .list => blk: {
            for (e.data.list.elements) |el| if (exprDirectlyExposes(el, name)) break :blk true;
            break :blk false;
        },
        .set => blk: {
            for (e.data.set.elements) |el| if (exprDirectlyExposes(el, name)) break :blk true;
            break :blk false;
        },
        .dict => blk: {
            for (e.data.dict.entries) |en| {
                if (exprDirectlyExposes(en.key, name) or exprDirectlyExposes(en.value, name)) break :blk true;
            }
            break :blk false;
        },
        .if_expr => exprDirectlyExposes(e.data.if_expr.then_val, name) or exprDirectlyExposes(e.data.if_expr.else_val, name),
        .binary_op => (e.data.binary_op.op == .logic_and or e.data.binary_op.op == .logic_or) and
            (exprDirectlyExposes(e.data.binary_op.left, name) or exprDirectlyExposes(e.data.binary_op.right, name)),
        .star_expr => exprDirectlyExposes(e.data.star_expr.value, name),
        .walrus_expr => exprDirectlyExposes(e.data.walrus_expr.value, name),
        else => false,
    };
}

/// True if `return` (or `yield`) in the current function scope directly returns `name`.
fn isDirectlyReturnedOrYielded(body: []*Node, name: []const u8) bool {
    const Ctx = struct {
        target: []const u8,
        hit: bool = false,
        fn visit(c: *@This(), n: *Node) void {
            if (c.hit) return;
            switch (n.kind) {
                .function_def, .lambda_expr, .class_def => return,
                .return_stmt => {
                    if (n.data.return_stmt.value) |v| {
                        if (exprDirectlyExposes(v, c.target)) {
                            c.hit = true;
                            return;
                        }
                    }
                },
                .yield_expr => {
                    if (n.data.yield_expr.value) |v| {
                        if (exprDirectlyExposes(v, c.target)) {
                            c.hit = true;
                            return;
                        }
                    }
                },
                else => {},
            }
            ast.forEachChild(n, c, visit);
        }
    };
    var ctx = Ctx{ .target = name };
    for (body) |st| {
        Ctx.visit(&ctx, st);
        if (ctx.hit) return true;
    }
    return false;
}

/// Independent check for disqualifiers that forbid early/defer freeing of `name`.
fn isUnsafeLocal(self: *Codegen, body: []*Node, name: []const u8) bool {
    if (self.isCaptured(name) or self.captureIsPtr(name) or self.addr_taken.contains(name) or self.ll_addr.contains(name)) return true;
    if (isGlobalOrNonlocal(body, name)) return true;
    if (referencedInNestedScope(body, name)) return true;
    if (escapesViaAddr(body, name)) return true;
    return false;
}

/// Independently verify all function-level, block-level, branch-level, and
/// error-path frees scheduled by `collectFnLocalFrees`. Any candidate that
/// fails verification is removed so it falls back safely to the GC.
pub fn verifyFnLocalFrees(self: *Codegen, body: []*Node, fn_frees: *std.StringHashMap(bool)) void {
    if (bodyHasDynamicScope(body)) {
        rejected_locals += fn_frees.count() + self.err_free_names.count() + self.block_free_nodes.count() + self.int_moved_flags.count();
        fn_frees.clearRetainingCapacity();
        self.owned_locals.clearRetainingCapacity();
        self.fn_branch_frees.clearRetainingCapacity();
        self.block_free_nodes.clearRetainingCapacity();
        self.err_free_names.clearRetainingCapacity();
        self.int_moved_flags.clearRetainingCapacity();
        return;
    }

    const has_yield = freshness.hasYield(body);
    if (has_yield) {
        rejected_locals += self.fn_branch_frees.count() + self.block_free_nodes.count() + self.err_free_names.count() + self.int_moved_flags.count();
        self.fn_branch_frees.clearRetainingCapacity();
        self.block_free_nodes.clearRetainingCapacity();
        self.err_free_names.clearRetainingCapacity();
        self.int_moved_flags.clearRetainingCapacity();
    }

    // 1. Verify `fn_frees` (defer-freed locals).
    {
        var doomed = std.ArrayList([]const u8).empty;
        var it = fn_frees.keyIterator();
        while (it.next()) |kp| {
            const nm = kp.*;
            if (isUnsafeLocal(self, body, nm) or isDirectlyReturnedOrYielded(body, nm)) {
                doomed.append(self.arena, nm) catch {};
            } else {
                verified_locals += 1;
            }
        }
        for (doomed.items) |nm| {
            _ = fn_frees.remove(nm);
            _ = self.owned_locals.remove(nm);
            _ = self.int_moved_flags.remove(nm);
            rejected_locals += 1;
            if (mem_graph.enabled) std.debug.print("[mem]   verify rejected fn local: {s}\n", .{nm});
        }
    }

    // 2. Verify `owned_locals` (overwrite-freed locals).
    {
        var doomed = std.ArrayList([]const u8).empty;
        var it = self.owned_locals.keyIterator();
        while (it.next()) |kp| {
            const nm = kp.*;
            if (isUnsafeLocal(self, body, nm)) {
                doomed.append(self.arena, nm) catch {};
            }
        }
        for (doomed.items) |nm| {
            _ = self.owned_locals.remove(nm);
            _ = fn_frees.remove(nm);
            _ = self.int_moved_flags.remove(nm);
            rejected_locals += 1;
            if (mem_graph.enabled) std.debug.print("[mem]   verify rejected owned local: {s}\n", .{nm});
        }
    }

    // 3. Verify `err_free_names` (errdefer locals).
    {
        var doomed = std.ArrayList([]const u8).empty;
        var it = self.err_free_names.keyIterator();
        while (it.next()) |kp| {
            const nm = kp.*;
            if (isUnsafeLocal(self, body, nm)) {
                doomed.append(self.arena, nm) catch {};
            } else {
                verified_locals += 1;
            }
        }
        for (doomed.items) |nm| {
            _ = self.err_free_names.remove(nm);
            rejected_locals += 1;
            if (mem_graph.enabled) std.debug.print("[mem]   verify rejected errdefer local: {s}\n", .{nm});
        }
    }

    // 4. Verify `int_moved_flags`.
    {
        var doomed = std.ArrayList([]const u8).empty;
        var it = self.int_moved_flags.keyIterator();
        while (it.next()) |kp| {
            const nm = kp.*;
            if (isUnsafeLocal(self, body, nm)) {
                doomed.append(self.arena, nm) catch {};
            } else {
                verified_locals += 1;
            }
        }
        for (doomed.items) |nm| {
            _ = self.int_moved_flags.remove(nm);
            _ = self.owned_locals.remove(nm);
            rejected_locals += 1;
        }
    }

    // 5. Verify `block_free_nodes`.
    {
        var doomed = std.ArrayList(*Node).empty;
        var it = self.block_free_nodes.keyIterator();
        while (it.next()) |np| {
            const st = np.*;
            if (st.kind != .assign or isUnsafeLocal(self, body, st.data.assign.target) or isDirectlyReturnedOrYielded(body, st.data.assign.target)) {
                doomed.append(self.arena, st) catch {};
            } else {
                verified_locals += 1;
            }
        }
        for (doomed.items) |st| {
            _ = self.block_free_nodes.remove(st);
            rejected_locals += 1;
        }
    }

    // 6. Verify `fn_branch_frees`.
    {
        var it = self.fn_branch_frees.iterator();
        while (it.next()) |entry| {
            var kept = std.ArrayList([]const u8).empty;
            for (entry.value_ptr.*) |nm| {
                if (isUnsafeLocal(self, body, nm) or isDirectlyReturnedOrYielded(body, nm)) {
                    rejected_locals += 1;
                } else {
                    verified_locals += 1;
                    kept.append(self.arena, nm) catch {};
                }
            }
            entry.value_ptr.* = kept.items;
        }
    }
}

/// Independently verify whether a loop-local variable can be freed at the end
/// of each iteration. Returns false to fall back safely to the GC.
pub fn verifyLoopLocalFree(self: *Codegen, body: []*Node, name: []const u8) bool {
    if (bodyHasDynamicScope(body) or freshness.hasYield(body) or isUnsafeLocal(self, body, name) or isDirectlyReturnedOrYielded(body, name)) {
        rejected_loop_locals += 1;
        if (mem_graph.enabled) std.debug.print("[mem]   verify rejected loop local: {s}\n", .{name});
        return false;
    }
    verified_loop_locals += 1;
    return true;
}

/// Independently verify every `Class.field` selected by `owned.compute`.
/// Removes any field belonging to a `@valueclass` or whose address is taken
/// via `addr(obj.field)` / `byref(obj.field)` or targeted by reflective
/// `setattr`/`delattr`.
pub fn verifyOwnedFields(self: *Codegen, program: *Node, owned_fields: *std.StringHashMap(void)) void {
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    const ta = scratch.allocator();
    var unsafe_fields = std.StringHashMap(void).init(ta);
    const Ctx = struct {
        bad: *std.StringHashMap(void),
        fn visit(c: *@This(), n: *Node) void {
            if (n.kind == .call) {
                const call = n.data.call;
                // `addr(obj.field)` / `byref(obj.field)`
                if (isLowlevelAddrCall(call.callee)) {
                    for (call.args) |a| {
                        if (a.kind == .member) c.bad.put(a.data.member.name, {}) catch {};
                    }
                }
                // `setattr(obj, "field", val)` / `delattr(obj, "field")`
                if (call.callee.kind == .identifier) {
                    const nm = call.callee.data.identifier.name;
                    if ((std.mem.eql(u8, nm, "setattr") or std.mem.eql(u8, nm, "delattr")) and call.args.len >= 2) {
                        if (call.args[1].kind == .string_literal) {
                            c.bad.put(call.args[1].data.string_literal.value, {}) catch {};
                        }
                    }
                }
            }
            ast.forEachChild(n, c, visit);
        }
    };
    var ctx = Ctx{ .bad = &unsafe_fields };
    Ctx.visit(&ctx, program);

    var doomed = std.ArrayList([]const u8).empty;
    var it = owned_fields.keyIterator();
    while (it.next()) |kp| {
        const k = kp.*;
        const dot = std.mem.lastIndexOfScalar(u8, k, '.') orelse continue;
        const cls = k[0..dot];
        const fld = k[dot + 1 ..];
        const is_vc = if (self.value_classes) |vc| vc.contains(cls) else false;
        if (is_vc or unsafe_fields.contains(fld)) {
            doomed.append(ta, k) catch {};
        } else {
            verified_fields += 1;
        }
    }
    for (doomed.items) |k| {
        _ = owned_fields.remove(k);
        rejected_fields += 1;
        if (mem_graph.enabled) std.debug.print("[mem]   verify rejected owned field: {s}\n", .{k});
    }
}
