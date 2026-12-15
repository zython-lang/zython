//! Generator expressions. The parser reads `(e for x in xs if c)` as a
//! comprehension marked `is_gen`; where a call that takes the whole of it at
//! once receives it (`sum(...)`, `sorted(...)`, `"".join(...)`) it stays a
//! list built in place, which gives the same result. Anywhere else (kept in
//! a variable, returned, passed to `next`, `zip` or a function of the
//! program, iterated by `for`) it is a generator, as in Python: it runs as it
//! is read, can be read once, and an endless source is no problem. It
//! becomes a call of a generator function defined just before the statement
//! (`def __zy_genexpN(__zy_it): for x in __zy_it: if c: yield e`), its first
//! iterable evaluated where the expression is, as Python evaluates it.
//! `map(f, xs)` and `filter(f, xs)` are iterators too: where nothing takes
//! all of them at once they are the generator expressions `(f(x) for x in
//! xs)` and `(x for x in xs if f(x))`.

const std = @import("std");
const ast = @import("../ast.zig");
const Node = ast.Node;

pub fn lazyGenexps(a: std.mem.Allocator, program: *Node) !void {
    var g = G{ .a = a };
    g.shadow(program.data.program.body, &.{});
    program.data.program.body = try g.block(program.data.program.body, true);
}

/// The calls that take all of an iterable at once, and give with a list
/// what they give with a generator: functions, and methods by name.
const consumers = [_][]const u8{ "sum", "min", "max", "sorted", "list", "set", "tuple", "frozenset", "any", "all", "dict", "bytes", "bytearray", "deque", "Counter", "OrderedDict" };
/// Built-ins that give an iterator over what they are given: kept, passed
/// on or read with `next`, a generator over them (iterated by a `for` or a
/// comprehension right there, as they are).
const iter_fns = [_][]const u8{ "enumerate", "zip", "reversed" };
const consumer_methods = [_][]const u8{ "join", "extend", "update", "from_bytes", "fromkeys", "union", "intersection", "difference", "symmetric_difference", "issubset", "issuperset", "isdisjoint", "writelines", "intersection_update", "difference_update", "symmetric_difference_update" };

const G = struct {
    a: std.mem.Allocator,
    n: usize = 0,
    /// The generator functions the statement being visited needs before it.
    pending: std.ArrayList(*Node) = .empty,
    /// `map` / `filter` bound by the code being visited (a parameter, a
    /// variable, a function of `__main__`): not the built-in ones.
    no_map: bool = false,
    no_filter: bool = false,
    /// The same for `enumerate`, `zip` and `reversed` (`iter_fns`).
    no_iter: [iter_fns.len]bool = @splat(false),
    /// The names the functions around the code being visited bind (null at
    /// module level), and the functions the outermost statement needs
    /// before it: a generator expression that reads none of those names
    /// gets its function there, a module function (no closure to make).
    locals: ?*std.StringHashMapUnmanaged(void) = null,
    top_pending: ?*std.ArrayList(*Node) = null,

    /// Notes the names `body` (and `params`) bind in its scope.
    fn shadow(g: *G, body: []*Node, params: []const ast.Param) void {
        const S = struct {
            g: *G,
            fn f(sg: *@This(), name: []const u8) void {
                if (std.mem.eql(u8, name, "map")) sg.g.no_map = true;
                if (std.mem.eql(u8, name, "filter")) sg.g.no_filter = true;
                for (iter_fns, 0..) |k, i| if (std.mem.eql(u8, name, k)) {
                    sg.g.no_iter[i] = true;
                };
            }
        };
        var sg = S{ .g = g };
        for (params) |p| S.f(&sg, p.name);
        for (body) |st| ast.forEachBound(st, &sg, S.f);
    }

    /// `body` with each statement's generator functions before it. At module
    /// level (`top`) the ones of a nested block go before its outermost
    /// statement (a module function, whose free names are globals).
    fn block(g: *G, body: []*Node, top: bool) anyerror![]*Node {
        var out = std.ArrayList(*Node).empty;
        var changed = false;
        for (body) |st| {
            const saved = g.pending;
            g.pending = .empty;
            const saved_top = g.top_pending;
            const outermost = top and g.locals == null;
            if (outermost) {
                const tp = try g.a.create(std.ArrayList(*Node));
                tp.* = .empty;
                g.top_pending = tp;
            }
            try g.stmt(st, top);
            if (outermost) {
                if (g.top_pending.?.items.len > 0) changed = true;
                try out.appendSlice(g.a, g.top_pending.?.items);
            }
            g.top_pending = saved_top;
            if (g.pending.items.len > 0) changed = true;
            try out.appendSlice(g.a, g.pending.items);
            try out.append(g.a, st);
            g.pending = saved;
        }
        return if (changed) out.items else body;
    }

    /// A block nested in a statement: at module level its functions go with
    /// the outermost statement's (`pending`).
    fn inner(g: *G, body: []*Node, top: bool) anyerror![]*Node {
        if (!top) return g.block(body, false);
        for (body) |st| try g.stmt(st, true);
        return body;
    }

    fn stmt(g: *G, st: *Node, top: bool) anyerror!void {
        switch (st.kind) {
            .function_def => {
                const fd = &st.data.function_def;
                for (fd.params) |p| if (p.default) |d| try g.expr(d, false);
                for (fd.decorators) |d| try g.expr(d, false);
                const saved = .{ g.no_map, g.no_filter, g.locals, g.no_iter };
                defer {
                    g.no_map = saved[0];
                    g.no_filter = saved[1];
                    g.locals = saved[2];
                    g.no_iter = saved[3];
                }
                g.shadow(fd.body, fd.params);
                // (Its names, with those of the functions around it.)
                const names = try g.a.create(std.StringHashMapUnmanaged(void));
                names.* = .empty;
                if (saved[2]) |outer| {
                    var it = outer.keyIterator();
                    while (it.next()) |k| try names.put(g.a, k.*, {});
                }
                try bindsOf(g.a, fd, names);
                g.locals = names;
                fd.body = try g.block(fd.body, false);
            },
            // (Its body's own expressions stay lists: a class body is no
            // place for a function of its own.)
            .class_def => for (st.data.class_def.methods) |m| if (m.kind == .function_def) try g.stmt(m, false),
            .if_stmt => {
                const s = &st.data.if_stmt;
                try g.expr(s.cond, false);
                s.then_body = try g.inner(s.then_body, top);
                if (s.else_body) |eb| s.else_body = try g.inner(eb, top);
            },
            .while_stmt => {
                const s = &st.data.while_stmt;
                try g.expr(s.cond, false);
                s.body = try g.inner(s.body, top);
                if (s.orelse_body) |eb| s.orelse_body = try g.inner(eb, top);
            },
            .for_stmt => {
                const s = &st.data.for_stmt;
                try g.iterExpr(s.iter);
                s.body = try g.inner(s.body, top);
                if (s.orelse_body) |eb| s.orelse_body = try g.inner(eb, top);
            },
            .try_stmt => {
                const t = &st.data.try_stmt;
                t.body = try g.inner(t.body, top);
                for (t.handlers) |*h| {
                    const was = h.body;
                    h.body = try g.inner(h.body, top);
                    // (The single handler's legacy copy.)
                    if (t.except_body) |eb| if (eb.ptr == was.ptr) {
                        t.except_body = h.body;
                    };
                }
                if (t.orelse_body) |b| t.orelse_body = try g.inner(b, top);
                if (t.finally_body) |b| t.finally_body = try g.inner(b, top);
            },
            .with_stmt => {
                const w = &st.data.with_stmt;
                for (w.items) |it| try g.expr(it.expr, false);
                w.body = try g.inner(w.body, top);
            },
            .match_stmt => {
                const m = &st.data.match_stmt;
                try g.expr(m.subject, false);
                // (A guard sees the names its pattern binds: it stays as it is.)
                for (m.cases) |*cs| cs.body = try g.inner(cs.body, top);
            },
            else => try g.expr(st, false),
        }
    }

    /// The generator expressions in `n`; `whole`: what takes `n` reads all
    /// of it at once.
    fn expr(g: *G, n: *Node, whole: bool) anyerror!void {
        switch (n.kind) {
            // (Its body is an expression: no statement to put a function
            // before.)
            .lambda_expr => {
                for (n.data.lambda_expr.params) |p| if (p.default) |d| try g.expr(d, false);
                // (A `yield` in it: a generator function, `genLambda`.)
                if (yieldsIn(n.data.lambda_expr.body)) try g.genLambda(n);
                return;
            },
            .list_comp, .set_comp, .dict_comp => {
                const clauses = switch (n.kind) {
                    .dict_comp => n.data.dict_comp.clauses,
                    .set_comp => n.data.set_comp.clauses,
                    else => n.data.list_comp.clauses,
                };
                // The first iterable runs where the comprehension is; the
                // rest sees its names (they stay as they are).
                if (clauses.len > 0) try g.iterExpr(clauses[0].iter);
                if (n.kind == .list_comp and n.data.list_comp.is_gen and !whole) try g.lazy(n);
                return;
            },
            // (`[*xs]`, `(*xs, y)`: all of `xs` at once.)
            .star_expr => return g.expr(n.data.star_expr.value, true),
            .call => {
                if (!whole) if (try g.mapFilter(n)) return g.expr(n, whole);
                if (!whole and g.iterFn(n)) {
                    try g.wrapIter(n);
                    return g.expr(n, whole);
                }
                const c = n.data.call;
                try g.expr(c.callee, false);
                const takes_all = switch (c.callee.kind) {
                    .identifier => blk: {
                        const cn = c.callee.data.identifier.name;
                        for (consumers) |k| if (std.mem.eql(u8, cn, k)) break :blk true;
                        // A function of the runtime (`collections.Counter`,
                        // `heapq.nlargest` as the linker names them): it takes
                        // the items as a list. (`itertools` takes iterators
                        // and gives them: those stay generators.)
                        break :blk std.mem.startsWith(u8, cn, "__zy_") and !std.mem.startsWith(u8, cn, "__zy_itertools_");
                    },
                    .member => blk: {
                        for (consumer_methods) |k| if (std.mem.eql(u8, c.callee.data.member.name, k)) break :blk true;
                        break :blk false;
                    },
                    else => false,
                };
                for (c.args) |x| try g.expr(x, takes_all);
                for (c.kwargs) |kw| try g.expr(kw.value, false);
                // (`f(*xs)` takes all of `xs` before the call.)
                if (c.star_args) |x| try g.expr(x, true);
                if (c.star_kwargs) |x| try g.expr(x, true);
                return;
            },
            else => {},
        }
        const V = struct {
            g: *G,
            err: ?anyerror = null,
            fn go(v: *@This(), c: *Node) void {
                v.g.expr(c, false) catch |e| {
                    v.err = e;
                };
            }
        };
        var v = V{ .g = g };
        ast.forEachChild(n, &v, V.go);
        if (v.err) |e| return e;
    }

    /// `n` iterated right where it is (a `for`, a comprehension's first
    /// iterable): an `enumerate`/`zip`/`reversed` there stays as it is.
    fn iterExpr(g: *G, n: *Node) anyerror!void {
        if (g.iterFn(n)) {
            const c = n.data.call;
            for (c.args) |x| try g.expr(x, false);
            for (c.kwargs) |kw| try g.expr(kw.value, false);
            if (c.star_args) |x| try g.expr(x, true);
            return;
        }
        return g.expr(n, false);
    }

    fn iterFn(g: *G, n: *Node) bool {
        if (n.kind != .call or n.data.call.callee.kind != .identifier) return false;
        for (iter_fns, 0..) |k, i| if (std.mem.eql(u8, n.data.call.callee.data.identifier.name, k)) return !g.no_iter[i];
        return false;
    }

    /// `zip(a, b)` → `(t for t in zip(a, b))`, in place: an iterator, read
    /// once.
    fn wrapIter(g: *G, n: *Node) !void {
        const orig_name = n.data.call.callee.data.identifier.name;
        const call = try g.a.create(Node);
        call.* = n.*;
        const v = try std.fmt.allocPrint(g.a, "__zy_iterv{d}", .{g.n});
        g.n += 1;
        const clauses = try g.a.alloc(ast.CompClause, 1);
        clauses[0] = .{ .var_name = v, .iter = call };
        n.kind = .list_comp;
        n.data = .{ .list_comp = .{ .element = try g.mk(n, .identifier, .{ .identifier = .{ .name = v } }), .clauses = clauses, .is_gen = true, .iter_kind = orig_name } };
    }

    /// `map(f, xs)` → `(f(x) for x in xs)`, `filter(f, xs)` → `(x for x in
    /// xs if f(x))` (`filter(None, xs)`: `if x`), in place; false when `n` is
    /// no such call. (`f` read for each item: a name, an attribute or a
    /// lambda, which reading again does not change.)
    fn mapFilter(g: *G, n: *Node) !bool {
        const c = n.data.call;
        if (c.callee.kind != .identifier or c.args.len != 2 or c.kwargs.len != 0 or c.star_args != null or c.star_kwargs != null) return false;
        const name = c.callee.data.identifier.name;
        const is_map = std.mem.eql(u8, name, "map") and !g.no_map;
        const is_filter = std.mem.eql(u8, name, "filter") and !g.no_filter;
        if (!is_map and !is_filter) return false;
        const f = c.args[0];
        switch (f.kind) {
            .identifier, .member, .lambda_expr => {},
            .none_literal => if (!is_filter) return false,
            else => return false,
        }
        const v = try std.fmt.allocPrint(g.a, "__zy_mapv{d}", .{g.n});
        g.n += 1;
        const item = try g.mk(n, .identifier, .{ .identifier = .{ .name = v } });
        var applied: *Node = item;
        if (f.kind != .none_literal) {
            const args = try g.a.alloc(*Node, 1);
            args[0] = try g.mk(n, .identifier, .{ .identifier = .{ .name = v } });
            applied = try g.mk(n, .call, .{ .call = .{ .callee = f, .args = args } });
        }
        const clauses = try g.a.alloc(ast.CompClause, 1);
        clauses[0] = .{ .var_name = v, .iter = c.args[1], .cond = if (is_filter) applied else null };
        n.kind = .list_comp;
        n.data = .{ .list_comp = .{ .element = if (is_map) applied else item, .clauses = clauses, .is_gen = true, .iter_kind = if (is_map) "map" else "filter" } };
        return true;
    }

    /// `n` (a generator expression) as a call of a generator function made
    /// for it, put before the statement.
    fn lazy(g: *G, n: *Node) !void {
        const comp = n.data.list_comp;
        const name = try std.fmt.allocPrint(g.a, "__zy_genexp{d}", .{g.n});
        g.n += 1;
        const it_name = "__zy_it";
        // `zip(a, b)` / `enumerate(a)` / `reversed(a)` first: their arguments
        // go in, and the call runs inside, where a `for` steps it (passed as
        // it is, it would be all of its items: an endless generator's
        // never end).
        const first = comp.clauses[0].iter;
        // (`reversed` stays an argument: mono gives an object's own
        // `__reversed__` there, `walkCallExpr`.)
        const inner_call = g.iterFn(first) and !std.mem.eql(u8, first.data.call.callee.data.identifier.name, "reversed") and
            first.data.call.kwargs.len == 0 and first.data.call.star_args == null and
            first.data.call.star_kwargs == null and first.data.call.args.len > 0;
        // yield e
        const y = try g.mk(n, .yield_expr, .{ .yield_expr = .{ .value = comp.element } });
        var inner_body = try g.one(try g.mk(n, .expr_stmt, .{ .expr_stmt = .{ .expr = y } }));
        // for x in it: if c: ...   (innermost clause first)
        var i = comp.clauses.len;
        while (i > 0) {
            i -= 1;
            const cl = comp.clauses[i];
            if (cl.cond) |cond| inner_body = try g.one(try g.mk(cond, .if_stmt, .{ .if_stmt = .{ .cond = cond, .then_body = inner_body, .else_body = null } }));
            const iter = if (i == 0) (if (inner_call) blk: {
                const fc = first.data.call;
                const cargs = try g.a.alloc(*Node, fc.args.len);
                for (cargs, 0..) |*x, k| x.* = try g.mk(n, .identifier, .{ .identifier = .{ .name = try std.fmt.allocPrint(g.a, "__zy_it{d}", .{k}) } });
                break :blk try g.mk(first, .call, .{ .call = .{ .callee = fc.callee, .args = cargs } });
            } else try g.mk(n, .identifier, .{ .identifier = .{ .name = it_name } })) else cl.iter;
            inner_body = try g.one(try g.mk(cl.iter, .for_stmt, .{ .for_stmt = .{ .var_name = cl.var_name, .iter = iter, .body = inner_body } }));
        }
        const params = if (inner_call) blk: {
            const ps = try g.a.alloc(ast.Param, first.data.call.args.len);
            for (ps, 0..) |*p, k| p.* = .{ .name = try std.fmt.allocPrint(g.a, "__zy_it{d}", .{k}) };
            break :blk ps;
        } else blk: {
            const ps = try g.a.alloc(ast.Param, 1);
            ps[0] = .{ .name = it_name };
            break :blk ps;
        };
        const def = try g.mk(n, .function_def, .{ .function_def = .{
            .name = name,
            .params = params,
            .body = inner_body,
            .is_generator = true,
            .py_name = "<genexpr>",
            .py_qualname = "<genexpr>",
            .py_gen_type = comp.iter_kind,
        } });
        // (Generator expressions inside it, where its names are bound.)
        const saved_locals = g.locals;
        const own = try g.a.create(std.StringHashMapUnmanaged(void));
        own.* = .empty;
        if (saved_locals) |outer| {
            var it = outer.keyIterator();
            while (it.next()) |k| try own.put(g.a, k.*, {});
        }
        try bindsOf(g.a, &def.data.function_def, own);
        g.locals = own;
        def.data.function_def.body = try g.block(def.data.function_def.body, false);
        g.locals = saved_locals;
        // Reading no name of the functions around it: a module function,
        // before the outermost statement.
        const hoist = if (g.locals) |ls| (g.top_pending != null and !readsAny(def, ls)) else false;
        try (if (hoist) g.top_pending.? else &g.pending).append(g.a, def);
        const args = if (inner_call) first.data.call.args else blk: {
            const xs = try g.a.alloc(*Node, 1);
            xs[0] = comp.clauses[0].iter;
            break :blk xs;
        };
        const callee = try g.mk(n, .identifier, .{ .identifier = .{ .name = name } });
        n.kind = .call;
        n.data = .{ .call = .{ .callee = callee, .args = args } };
    }

    /// A lambda with a `yield` in its body (`lambda: (yield 1)`): a generator
    /// function, as Python makes it, `def <lambda>(params): return body`, put
    /// before the statement; the lambda is that function.
    fn genLambda(g: *G, n: *Node) !void {
        const lam = n.data.lambda_expr;
        const name = try std.fmt.allocPrint(g.a, "__zy_lamgen{d}", .{g.n});
        g.n += 1;
        const ret = try g.mk(n, .return_stmt, .{ .return_stmt = .{ .value = lam.body } });
        const def = try g.mk(n, .function_def, .{ .function_def = .{
            .name = name,
            .params = lam.params,
            .body = try g.one(ret),
            .is_generator = true,
            .py_name = "<lambda>",
            .py_qualname = "<lambda>",
        } });
        const saved_locals = g.locals;
        const own = try g.a.create(std.StringHashMapUnmanaged(void));
        own.* = .empty;
        if (saved_locals) |outer| {
            var it = outer.keyIterator();
            while (it.next()) |k| try own.put(g.a, k.*, {});
        }
        try bindsOf(g.a, &def.data.function_def, own);
        g.locals = own;
        def.data.function_def.body = try g.block(def.data.function_def.body, false);
        g.locals = saved_locals;
        try g.pending.append(g.a, def);
        n.kind = .identifier;
        n.data = .{ .identifier = .{ .name = name } };
    }

    /// Whether `e` (a lambda's body) yields: a `yield` in it, not in a
    /// function or lambda of its own.
    fn yieldsIn(e: *Node) bool {
        const Y = struct {
            hit: bool = false,
            fn go(y: *@This(), x: *Node) void {
                if (y.hit) return;
                switch (x.kind) {
                    .yield_expr => {
                        y.hit = true;
                        return;
                    },
                    .lambda_expr, .function_def, .class_def => return,
                    else => {},
                }
                ast.forEachChild(x, y, go);
            }
        };
        var y = Y{};
        Y.go(&y, e);
        return y.hit;
    }

    /// The names `fd` binds in its own scope (its parameters too).
    fn bindsOf(a: std.mem.Allocator, fd: *ast.FunctionDef, out: *std.StringHashMapUnmanaged(void)) !void {
        const S = struct {
            a: std.mem.Allocator,
            out: *std.StringHashMapUnmanaged(void),
            fn f(s: *@This(), name: []const u8) void {
                s.out.put(s.a, name, {}) catch {};
            }
        };
        var sb = S{ .a = a, .out = out };
        for (fd.params) |p| S.f(&sb, p.name);
        for (fd.body) |st| ast.forEachBound(st, &sb, S.f);
    }

    /// Whether the body of the generator function `def` reads a name of
    /// `names` that it does not bind itself (a name of a function around it).
    fn readsAny(def: *Node, names: *std.StringHashMapUnmanaged(void)) bool {
        const R = struct {
            names: *std.StringHashMapUnmanaged(void),
            own: std.StringHashMapUnmanaged(void) = .empty,
            hit: bool = false,
            fn go(r: *@This(), n: *Node) void {
                if (r.hit) return;
                if (n.kind == .identifier) {
                    const nm = n.data.identifier.name;
                    if (r.names.contains(nm) and !r.own.contains(nm)) r.hit = true;
                }
                ast.forEachChild(n, r, go);
            }
        };
        var r = R{ .names = names };
        const fd = def.data.function_def;
        const B = struct {
            r: *R,
            fn f(b: *@This(), name: []const u8) void {
                b.r.own.put(std.heap.page_allocator, name, {}) catch {};
            }
        };
        var b = B{ .r = &r };
        for (fd.params) |p| B.f(&b, p.name);
        for (fd.body) |st| ast.forEachBound(st, &b, B.f);
        for (fd.body) |st| R.go(&r, st);
        return r.hit;
    }

    fn one(g: *G, x: *Node) ![]*Node {
        const s = try g.a.alloc(*Node, 1);
        s[0] = x;
        return s;
    }

    fn mk(g: *G, at: *Node, kind: ast.NodeKind, data: Node.Data) !*Node {
        const x = try g.a.create(Node);
        x.* = .{ .kind = kind, .line = at.line, .col = at.col, .file = at.file, .data = data };
        return x;
    }
};
