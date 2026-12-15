//! A `yield` inside an expression (`print((yield x))`, `10 + (yield 2)`,
//! `return (yield)`, `t = ((yield a), (yield b))`): taken out to the
//! statement before, `__zy_yvN = yield v`, and the expression reads
//! `__zy_yvN`; the generator state machine resumes at a statement. What the
//! expression evaluates before the `yield` (an operand to its left, the
//! arguments before it) is kept in a temporary first, so it still runs
//! before it, as Python evaluates left to right. A `yield` that runs only
//! on a condition (`a and (yield)`, `x if c else (yield)`) stays where it
//! is, and so do those of a `while` condition (evaluated each time round).

const std = @import("std");
const ast = @import("../ast.zig");
const Node = ast.Node;

pub fn liftYields(a: std.mem.Allocator, program: *Node) !void {
    var l = L{ .a = a };
    try l.visit(program);
}

const L = struct {
    a: std.mem.Allocator,
    n: usize = 0,

    /// Every function (methods and nested ones too): its blocks.
    fn visit(l: *L, n: *Node) anyerror!void {
        switch (n.kind) {
            .program => for (n.data.program.body) |st| try l.visit(st),
            .class_def => for (n.data.class_def.methods) |m| try l.visit(m),
            .function_def => {
                const fd = &n.data.function_def;
                fd.body = try l.block(fd.body);
            },
            else => {},
        }
    }

    fn block(l: *L, b: []*Node) anyerror![]*Node {
        var any = false;
        for (b) |st| if (nestedYieldIn(st) or hasBlocks(st)) {
            any = true;
        };
        if (!any) return b;
        var out = std.ArrayList(*Node).empty;
        for (b) |st| {
            var pre = std.ArrayList(*Node).empty;
            try l.stmt(st, &pre);
            try out.appendSlice(l.a, pre.items);
            try out.append(l.a, st);
        }
        return out.items;
    }

    fn hasBlocks(st: *Node) bool {
        return switch (st.kind) {
            .if_stmt, .while_stmt, .for_stmt, .with_stmt, .try_stmt, .function_def, .class_def, .match_stmt => true,
            else => false,
        };
    }

    fn stmt(l: *L, st: *Node, pre: *std.ArrayList(*Node)) anyerror!void {
        switch (st.kind) {
            .expr_stmt => {
                const e = st.data.expr_stmt.expr;
                if (e.kind == .yield_expr) {
                    if (e.data.yield_expr.value) |v| try l.lift(v, pre);
                } else try l.lift(e, pre);
            },
            .assign => {
                const v = st.data.assign.value;
                if (v.kind == .yield_expr) {
                    if (v.data.yield_expr.value) |x| try l.lift(x, pre);
                } else try l.lift(v, pre);
            },
            .tuple_unpack => {
                const v = st.data.tuple_unpack.value;
                if (v.kind == .yield_expr) {
                    if (v.data.yield_expr.value) |x| try l.lift(x, pre);
                } else try l.lift(v, pre);
            },
            .aug_assign => try l.lift(st.data.aug_assign.value, pre),
            .return_stmt => if (st.data.return_stmt.value) |v| try l.lift(v, pre),
            .raise_stmt => if (st.data.raise_stmt.value) |v| try l.lift(v, pre),
            .if_stmt => {
                try l.lift(st.data.if_stmt.cond, pre);
                st.data.if_stmt.then_body = try l.block(st.data.if_stmt.then_body);
                if (st.data.if_stmt.else_body) |eb| st.data.if_stmt.else_body = try l.block(eb);
            },
            .for_stmt => {
                try l.lift(st.data.for_stmt.iter, pre);
                st.data.for_stmt.body = try l.block(st.data.for_stmt.body);
                if (st.data.for_stmt.orelse_body) |ob| st.data.for_stmt.orelse_body = try l.block(ob);
            },
            .while_stmt => {
                st.data.while_stmt.body = try l.block(st.data.while_stmt.body);
                if (st.data.while_stmt.orelse_body) |ob| st.data.while_stmt.orelse_body = try l.block(ob);
            },
            .with_stmt => st.data.with_stmt.body = try l.block(st.data.with_stmt.body),
            .try_stmt => {
                const t = &st.data.try_stmt;
                t.body = try l.block(t.body);
                for (t.handlers) |*h| h.body = try l.block(h.body);
                if (t.handlers.len == 1) t.except_body = t.handlers[0].body;
                if (t.orelse_body) |ob| t.orelse_body = try l.block(ob);
                if (t.finally_body) |fb| t.finally_body = try l.block(fb);
            },
            .match_stmt => for (st.data.match_stmt.cases) |*cs| {
                cs.body = try l.block(cs.body);
            },
            .function_def, .class_def => try l.visit(st),
            else => {},
        }
    }

    /// `e` with the `yield`s it always runs taken out to `pre`.
    fn lift(l: *L, e: *Node, pre: *std.ArrayList(*Node)) anyerror!void {
        if (!yieldIn(e)) return;
        switch (e.kind) {
            .yield_expr => {
                if (e.data.yield_expr.value) |v| try l.lift(v, pre);
                try l.hoist(e, pre);
            },
            // (Only its condition always runs.)
            .if_expr => try l.lift(e.data.if_expr.cond, pre),
            .binary_op => {
                const b = e.data.binary_op;
                if (b.op == .logic_and or b.op == .logic_or) return l.lift(b.left, pre);
                try l.children(e, pre);
            },
            .lambda_expr, .function_def, .class_def, .list_comp, .set_comp, .dict_comp => {},
            else => try l.children(e, pre),
        }
    }

    /// The children of `e`, in the order they run: those before the last one
    /// that yields kept in temporaries (once their own `yield`s are out),
    /// then that one's `yield`s.
    fn children(l: *L, e: *Node, pre: *std.ArrayList(*Node)) anyerror!void {
        const C = struct {
            a: std.mem.Allocator,
            xs: std.ArrayList(*Node) = .empty,
            fn f(c: *@This(), x: *Node) void {
                c.xs.append(c.a, x) catch {};
            }
        };
        var c = C{ .a = l.a };
        ast.forEachChild(e, &c, C.f);
        var last: ?usize = null;
        for (c.xs.items, 0..) |x, i| if (yieldIn(x)) {
            last = i;
        };
        const k = last orelse return;
        // (A call's callee stays: a function or method named where it is
        // called, as written.)
        const callee: ?*Node = if (e.kind == .call) e.data.call.callee else null;
        for (c.xs.items[0..k]) |x| {
            try l.lift(x, pre);
            if (x == callee or trivial(x)) continue;
            try l.hoist(x, pre);
        }
        try l.lift(c.xs.items[k], pre);
    }

    /// `x` as `__zy_yvN = x` before the statement; `x` reads `__zy_yvN`.
    fn hoist(l: *L, x: *Node, pre: *std.ArrayList(*Node)) !void {
        const name = try std.fmt.allocPrint(l.a, "__zy_yv{d}", .{l.n});
        l.n += 1;
        const v = try l.a.create(Node);
        v.* = x.*;
        const as = try l.a.create(Node);
        as.* = .{ .kind = .assign, .line = x.line, .col = x.col, .file = x.file, .data = .{ .assign = .{ .target = name, .value = v } } };
        try pre.append(l.a, as);
        x.* = .{ .kind = .identifier, .line = x.line, .col = x.col, .file = x.file, .data = .{ .identifier = .{ .name = name } } };
    }

    fn trivial(x: *Node) bool {
        return switch (x.kind) {
            .identifier, .int_literal, .float_literal, .string_literal, .bool_literal, .none_literal => true,
            else => false,
        };
    }
};

/// Whether `e` has a `yield` of its own scope (not in a function, lambda,
/// class or comprehension of its own).
fn yieldIn(e: *Node) bool {
    const Y = struct {
        hit: bool = false,
        fn go(y: *@This(), x: *Node) void {
            if (y.hit) return;
            switch (x.kind) {
                .yield_expr => {
                    y.hit = true;
                    return;
                },
                .lambda_expr, .function_def, .class_def, .list_comp, .set_comp, .dict_comp => return,
                else => {},
            }
            ast.forEachChild(x, y, go);
        }
    };
    var y = Y{};
    Y.go(&y, e);
    return y.hit;
}

/// Whether the statement has a `yield` inside an expression (not one the
/// state machine takes as it is: `yield v`, `x = yield v`).
fn nestedYieldIn(st: *Node) bool {
    return switch (st.kind) {
        .expr_stmt => blk: {
            const e = st.data.expr_stmt.expr;
            if (e.kind == .yield_expr) break :blk if (e.data.yield_expr.value) |v| yieldIn(v) else false;
            break :blk yieldIn(e);
        },
        .assign => blk: {
            const v = st.data.assign.value;
            if (v.kind == .yield_expr) break :blk if (v.data.yield_expr.value) |x| yieldIn(x) else false;
            break :blk yieldIn(v);
        },
        .tuple_unpack => blk: {
            const v = st.data.tuple_unpack.value;
            if (v.kind == .yield_expr) break :blk if (v.data.yield_expr.value) |x| yieldIn(x) else false;
            break :blk yieldIn(v);
        },
        .aug_assign => yieldIn(st.data.aug_assign.value),
        .return_stmt => if (st.data.return_stmt.value) |v| yieldIn(v) else false,
        .raise_stmt => if (st.data.raise_stmt.value) |v| yieldIn(v) else false,
        .if_stmt => yieldIn(st.data.if_stmt.cond),
        .for_stmt => yieldIn(st.data.for_stmt.iter),
        else => false,
    };
}
