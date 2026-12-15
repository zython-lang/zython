//! Difference-constraint bounds-check elimination (BCE), `zy check --bce`,
//! and `@checkfree` verification (inspired by goose §5).
//!
//! Tracks linear inequalities `lhs <= rhs + c` over integer variables, zero,
//! and container lengths (`len(xs)`). Facts come from `range(...)` loops,
//! `assert` guards, `if` comparisons, sized constructors (`[v] * n`,
//! `bytearray(n)`), and prior checked accesses. Any index `xs[idx]` proven to
//! satisfy `0 <= idx < len(xs)` skips negative-index adjustment and bounds
//! checks in codegen while preserving exact `IndexError` semantics elsewhere.

const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const mono = @import("../mono.zig");
const cg = @import("mod.zig");

const Node = ast.Node;
const Type = types.Type;
const Codegen = cg.Codegen;

pub const ReportEntry = struct {
    node: *Node,
    file: []const u8,
    line: usize,
    col: usize,
    fn_name: []const u8,
    target: []const u8,
    proven: bool,
    check_free: bool,
};

const Term = union(enum) {
    zero,
    var_id: u32,
    len_id: u32,

    fn eql(a: Term, b: Term) bool {
        return switch (a) {
            .zero => b == .zero,
            .var_id => |x| b == .var_id and b.var_id == x,
            .len_id => |x| b == .len_id and b.len_id == x,
        };
    }

    fn key(t: Term) u64 {
        return switch (t) {
            .zero => 0,
            .var_id => |x| (@as(u64, 1) << 32) | x,
            .len_id => |x| (@as(u64, 2) << 32) | x,
        };
    }
};

/// `lhs <= rhs + c`, i.e. `lhs - rhs <= c`.
const Fact = struct {
    lhs: Term,
    rhs: Term,
    c: i64,
};

const max_facts: usize = 200;

const NameTable = struct {
    a: std.mem.Allocator,
    map: std.StringHashMapUnmanaged(u32) = .empty,
    next_id: u32 = 1,

    fn intern(self: *NameTable, name: []const u8) u32 {
        if (self.map.get(name)) |id| return id;
        const id = self.next_id;
        self.next_id += 1;
        self.map.put(self.a, name, id) catch {};
        return id;
    }

    fn get(self: *const NameTable, name: []const u8) ?u32 {
        return self.map.get(name);
    }
};

const FactDb = struct {
    a: std.mem.Allocator,
    names: *NameTable,
    facts: std.ArrayListUnmanaged(Fact) = .empty,

    fn intern(self: *FactDb, name: []const u8) u32 {
        return self.names.intern(name);
    }

    fn clone(self: *const FactDb) FactDb {
        var f = std.ArrayListUnmanaged(Fact).empty;
        f.appendSlice(self.a, self.facts.items) catch {};
        return .{ .a = self.a, .names = self.names, .facts = f };
    }

    fn add(self: *FactDb, lhs: Term, rhs: Term, c: i64) void {
        if (lhs.eql(rhs)) return;
        for (self.facts.items) |*f| {
            if (f.lhs.eql(lhs) and f.rhs.eql(rhs)) {
                if (c < f.c) f.c = c;
                return;
            }
        }
        if (self.facts.items.len >= max_facts) return;
        self.facts.append(self.a, .{ .lhs = lhs, .rhs = rhs, .c = c }) catch {};
    }

    fn killTerm(self: *FactDb, t: Term) void {
        var i: usize = 0;
        while (i < self.facts.items.len) {
            const f = self.facts.items[i];
            if (f.lhs.eql(t) or f.rhs.eql(t)) {
                _ = self.facts.swapRemove(i);
            } else {
                i += 1;
            }
        }
    }

    fn killVar(self: *FactDb, name: []const u8) void {
        const id = self.names.get(name) orelse return;
        self.killTerm(.{ .var_id = id });
    }

    fn killLen(self: *FactDb, name: []const u8) void {
        const id = self.names.get(name) orelse return;
        self.killTerm(.{ .len_id = id });
    }

    fn killAllLens(self: *FactDb) void {
        var i: usize = 0;
        while (i < self.facts.items.len) {
            const f = self.facts.items[i];
            if (f.lhs == .len_id or f.rhs == .len_id) {
                _ = self.facts.swapRemove(i);
            } else {
                i += 1;
            }
        }
    }

    /// Upper bound `d` such that `src - dst <= d` (Bellman-Ford over the
    /// difference graph: edge `rhs -> lhs` with weight `c` represents
    /// `lhs <= rhs + c`, so shortest path from `dst` to `src` bounds `src - dst`).
    fn upperDiff(self: *const FactDb, src: Term, dst: Term) ?i64 {
        if (src.eql(dst)) return 0;
        var dist = std.AutoHashMapUnmanaged(u64, i64).empty;
        dist.put(self.a, dst.key(), 0) catch return null;
        var iter: usize = 0;
        const limit = @min(self.facts.items.len + 1, 16);
        while (iter < limit) : (iter += 1) {
            var changed = false;
            for (self.facts.items) |f| {
                const du = dist.get(f.rhs.key()) orelse continue;
                const cand = std.math.add(i64, du, f.c) catch continue;
                const g = dist.getOrPut(self.a, f.lhs.key()) catch return null;
                if (!g.found_existing or cand < g.value_ptr.*) {
                    g.value_ptr.* = cand;
                    changed = true;
                }
            }
            if (!changed) break;
        }
        return dist.get(src.key());
    }
};

const Linear = struct { term: Term, off: i64 };

fn parseLinear(db: *FactDb, n: *Node) ?Linear {
    switch (n.kind) {
        .int_literal => {
            const v = n.data.int_literal.value;
            if (v < std.math.minInt(i64) or v > std.math.maxInt(i64)) return null;
            return .{ .term = .zero, .off = @intCast(v) };
        },
        .identifier => return .{ .term = .{ .var_id = db.intern(n.data.identifier.name) }, .off = 0 },
        .call => {
            const c = n.data.call;
            if (c.callee.kind == .identifier and std.mem.eql(u8, c.callee.data.identifier.name, "len") and
                c.args.len == 1 and c.kwargs.len == 0 and c.args[0].kind == .identifier)
            {
                return .{ .term = .{ .len_id = db.intern(c.args[0].data.identifier.name) }, .off = 0 };
            }
            return null;
        },
        .binary_op => {
            const b = n.data.binary_op;
            if (b.op != .add and b.op != .sub) return null;
            if (b.right.kind == .int_literal) {
                const rv = b.right.data.int_literal.value;
                if (rv < std.math.minInt(i64) or rv > std.math.maxInt(i64)) return null;
                const l = parseLinear(db, b.left) orelse return null;
                const delta: i64 = @intCast(rv);
                const off = if (b.op == .add) (std.math.add(i64, l.off, delta) catch return null) else (std.math.sub(i64, l.off, delta) catch return null);
                return .{ .term = l.term, .off = off };
            }
            if (b.op == .add and b.left.kind == .int_literal) {
                const lv = b.left.data.int_literal.value;
                if (lv < std.math.minInt(i64) or lv > std.math.maxInt(i64)) return null;
                const r = parseLinear(db, b.right) orelse return null;
                const off = std.math.add(i64, r.off, @intCast(lv)) catch return null;
                return .{ .term = r.term, .off = off };
            }
            return null;
        },
        else => return null,
    }
}

fn addCmpFact(db: *FactDb, op: ast.BinOp, lhs_node: *Node, rhs_node: *Node) void {
    const l = parseLinear(db, lhs_node) orelse return;
    const r = parseLinear(db, rhs_node) orelse return;
    // l.term + l.off <op> r.term + r.off
    const diff_lr = std.math.sub(i64, r.off, l.off) catch return; // l.term - r.term <= diff_lr
    const diff_rl = std.math.sub(i64, l.off, r.off) catch return; // r.term - l.term <= diff_rl
    switch (op) {
        .le => db.add(l.term, r.term, diff_lr),
        .lt => if (std.math.sub(i64, diff_lr, 1)) |d| db.add(l.term, r.term, d) else |_| {},
        .ge => db.add(r.term, l.term, diff_rl),
        .gt => if (std.math.sub(i64, diff_rl, 1)) |d| db.add(r.term, l.term, d) else |_| {},
        .eq => {
            db.add(l.term, r.term, diff_lr);
            db.add(r.term, l.term, diff_rl);
        },
        else => {},
    }
}

fn addCondFacts(db: *FactDb, cond: *Node) void {
    switch (cond.kind) {
        .binary_op => {
            const b = cond.data.binary_op;
            if (b.op == .logic_and) {
                addCondFacts(db, b.left);
                addCondFacts(db, b.right);
            } else {
                addCmpFact(db, b.op, b.left, b.right);
            }
        },
        .chained_cmp => {
            const cc = cond.data.chained_cmp;
            for (cc.ops, 0..) |op, i| {
                if (i + 1 < cc.operands.len) addCmpFact(db, op, cc.operands[i], cc.operands[i + 1]);
            }
        },
        else => {},
    }
}

const Analyzer = struct {
    cg: *Codegen,
    fn_name: []const u8,
    check_free: bool,

    fn isCheckableContainer(self: *Analyzer, target: *Node) bool {
        if (target.kind != .identifier) return false;
        const t = self.cg.typeOf(target) orelse return false;
        return t.kind == .list or t.kind == .bytearray or t.kind == .bytes;
    }

    fn checkIndex(self: *Analyzer, db: *FactDb, node: *Node) void {
        const ix = node.data.index;
        if (!self.isCheckableContainer(ix.target)) return;
        // Skip slice / non-integer indices.
        if (ix.index.kind == .slice) return;
        const idx_ty = self.cg.typeOf(ix.index);
        if (idx_ty) |it| {
            if (it.kind != .int and it.kind != .bool) return;
        }
        const tname = ix.target.data.identifier.name;
        const len_term = Term{ .len_id = db.intern(tname) };
        var proven = false;
        if (parseLinear(db, ix.index)) |lin| {
            // Need: 0 <= lin.term + lin.off  <==>  zero - lin.term <= lin.off
            // and:  lin.term + lin.off <= len(t) - 1  <==>  lin.term - len(t) <= -1 - lin.off
            const lo_ok = if (db.upperDiff(.zero, lin.term)) |d| d <= lin.off else false;
            const hi_bound = std.math.sub(i64, -1, lin.off) catch null;
            const hi_ok = if (hi_bound) |hb| (if (db.upperDiff(lin.term, len_term)) |d| d <= hb else false) else false;
            if (lo_ok and hi_ok) {
                proven = true;
                self.cg.bce_proven_nodes.put(self.cg.arena, node, {}) catch {};
            } else if (ix.index.kind == .identifier) {
                // Once this checked access executes, subsequent statements know `0 <= idx < len(t)`.
                const vterm = Term{ .var_id = db.intern(ix.index.data.identifier.name) };
                db.add(.zero, vterm, 0);
                db.add(vterm, len_term, -1);
            }
        }
        const file = if (node.file < ast.files.items.len) ast.files.items[node.file] else "";
        self.cg.bce_report.append(self.cg.arena, .{
            .node = node,
            .file = file,
            .line = node.line,
            .col = node.col,
            .fn_name = self.fn_name,
            .target = tname,
            .proven = proven,
            .check_free = self.check_free,
        }) catch {};
    }

    fn walkExpr(self: *Analyzer, db: *FactDb, e: *Node) void {
        switch (e.kind) {
            .index => {
                self.walkExpr(db, e.data.index.target);
                self.walkExpr(db, e.data.index.index);
                self.checkIndex(db, e);
            },
            .binary_op => {
                self.walkExpr(db, e.data.binary_op.left);
                self.walkExpr(db, e.data.binary_op.right);
            },
            .unary_op => self.walkExpr(db, e.data.unary_op.operand),
            .chained_cmp => for (e.data.chained_cmp.operands) |o| self.walkExpr(db, o),
            .if_expr => {
                self.walkExpr(db, e.data.if_expr.cond);
                var td = db.clone();
                addCondFacts(&td, e.data.if_expr.cond);
                self.walkExpr(&td, e.data.if_expr.then_val);
                var ed = db.clone();
                self.walkExpr(&ed, e.data.if_expr.else_val);
            },
            .member => self.walkExpr(db, e.data.member.target),
            .call => {
                const c = e.data.call;
                self.walkExpr(db, c.callee);
                for (c.args) |a| self.walkExpr(db, a);
                for (c.kwargs) |kw| self.walkExpr(db, kw.value);
                if (c.callee.kind == .member and c.callee.data.member.target.kind == .identifier) {
                    const mn = c.callee.data.member.name;
                    const rn = c.callee.data.member.target.data.identifier.name;
                    if (std.mem.eql(u8, mn, "append") or std.mem.eql(u8, mn, "pop") or
                        std.mem.eql(u8, mn, "extend") or std.mem.eql(u8, mn, "clear") or
                        std.mem.eql(u8, mn, "insert") or std.mem.eql(u8, mn, "remove"))
                    {
                        db.killLen(rn);
                    }
                } else if (c.callee.kind == .identifier) {
                    const cn = c.callee.data.identifier.name;
                    // Pure built-ins do not mutate container lengths.
                    if (!std.mem.eql(u8, cn, "len") and !std.mem.eql(u8, cn, "range") and
                        !std.mem.eql(u8, cn, "abs") and !std.mem.eql(u8, cn, "min") and
                        !std.mem.eql(u8, cn, "max") and !std.mem.eql(u8, cn, "int") and
                        !std.mem.eql(u8, cn, "float") and !std.mem.eql(u8, cn, "ord") and
                        !std.mem.eql(u8, cn, "chr") and !std.mem.eql(u8, cn, "print"))
                    {
                        for (c.args) |a| {
                            if (a.kind == .identifier) db.killLen(a.data.identifier.name);
                        }
                    }
                } else {
                    db.killAllLens();
                }
            },
            .list => for (e.data.list.elements) |el| self.walkExpr(db, el),
            .tuple => for (e.data.tuple.elements) |el| self.walkExpr(db, el),
            .dict => for (e.data.dict.entries) |en| {
                self.walkExpr(db, en.key);
                self.walkExpr(db, en.value);
            },
            else => {},
        }
    }

    fn killMutationsInBlock(db: *FactDb, body: []*Node) void {
        for (body) |st| switch (st.kind) {
            .assign => {
                if (st.data.assign.target_node == null and st.data.assign.target.len > 0) {
                    db.killVar(st.data.assign.target);
                    db.killLen(st.data.assign.target);
                }
            },
            .aug_assign => {
                if (st.data.aug_assign.target_node == null and st.data.aug_assign.target.len > 0) {
                    db.killVar(st.data.aug_assign.target);
                }
            },
            .for_stmt => {
                if (st.data.for_stmt.var_name.len > 0) db.killVar(st.data.for_stmt.var_name);
                killMutationsInBlock(db, st.data.for_stmt.body);
            },
            .if_stmt => {
                killMutationsInBlock(db, st.data.if_stmt.then_body);
                if (st.data.if_stmt.else_body) |eb| killMutationsInBlock(db, eb);
            },
            .while_stmt => killMutationsInBlock(db, st.data.while_stmt.body),
            .expr_stmt => killCallsInExpr(db, st.data.expr_stmt.expr),
            else => {},
        };
    }

    fn killCallsInExpr(db: *FactDb, e: *Node) void {
        if (e.kind == .call) {
            const c = e.data.call;
            if (c.callee.kind == .member and c.callee.data.member.target.kind == .identifier) {
                const mn = c.callee.data.member.name;
                if (std.mem.eql(u8, mn, "append") or std.mem.eql(u8, mn, "pop") or
                    std.mem.eql(u8, mn, "extend") or std.mem.eql(u8, mn, "clear") or
                    std.mem.eql(u8, mn, "insert") or std.mem.eql(u8, mn, "remove"))
                {
                    db.killLen(c.callee.data.member.target.data.identifier.name);
                }
            } else if (c.callee.kind == .identifier) {
                const cn = c.callee.data.identifier.name;
                if (!std.mem.eql(u8, cn, "len") and !std.mem.eql(u8, cn, "range") and
                    !std.mem.eql(u8, cn, "abs") and !std.mem.eql(u8, cn, "min") and
                    !std.mem.eql(u8, cn, "max") and !std.mem.eql(u8, cn, "int") and
                    !std.mem.eql(u8, cn, "float") and !std.mem.eql(u8, cn, "ord") and
                    !std.mem.eql(u8, cn, "chr") and !std.mem.eql(u8, cn, "print"))
                {
                    for (c.args) |a| if (a.kind == .identifier) db.killLen(a.data.identifier.name);
                }
            } else db.killAllLens();
        }
        const K = struct {
            db: *FactDb,
            fn go(k: *@This(), ch: *Node) void {
                killCallsInExpr(k.db, ch);
            }
        };
        var k = K{ .db = db };
        ast.forEachChild(e, &k, K.go);
    }

    fn walkBlock(self: *Analyzer, db: *FactDb, body: []*Node) void {
        for (body) |st| self.walkStmt(db, st);
    }

    fn walkStmt(self: *Analyzer, db: *FactDb, st: *Node) void {
        switch (st.kind) {
            .assert_stmt => {
                self.walkExpr(db, st.data.assert_stmt.cond);
                addCondFacts(db, st.data.assert_stmt.cond);
            },
            .assign => {
                const a = st.data.assign;
                self.walkExpr(db, a.value);
                if (a.target_node) |tn| {
                    self.walkExpr(db, tn);
                } else if (a.target.len > 0) {
                    // Check for sized constructors: `xs = [v] * n` or `xs = bytearray(n)`.
                    const lin_val = parseLinear(db, a.value);
                    var sized_len: ?Linear = null;
                    var sized_exact = false;
                    if (a.value.kind == .binary_op and a.value.data.binary_op.op == .mul) {
                        const l = a.value.data.binary_op.left;
                        const r = a.value.data.binary_op.right;
                        if (l.kind == .list and l.data.list.elements.len == 1) {
                            sized_len = parseLinear(db, r);
                        } else if (r.kind == .list and r.data.list.elements.len == 1) {
                            sized_len = parseLinear(db, l);
                        }
                    } else if (a.value.kind == .call and a.value.data.call.callee.kind == .identifier and
                        std.mem.eql(u8, a.value.data.call.callee.data.identifier.name, "bytearray") and
                        a.value.data.call.args.len == 1)
                    {
                        sized_len = parseLinear(db, a.value.data.call.args[0]);
                        sized_exact = true;
                    } else if (a.value.kind == .list) {
                        sized_len = .{ .term = .zero, .off = @intCast(a.value.data.list.elements.len) };
                        sized_exact = true;
                    }
                    db.killVar(a.target);
                    db.killLen(a.target);
                    if (lin_val) |lv| {
                        const vt = Term{ .var_id = db.intern(a.target) };
                        if (!lv.term.eql(vt)) {
                            db.add(vt, lv.term, lv.off);
                            if (std.math.negate(lv.off)) |neg| db.add(lv.term, vt, neg) else |_| {}
                        }
                    }
                    if (sized_len) |sl| {
                        const lt = Term{ .len_id = db.intern(a.target) };
                        // `sl <= len(target)` always holds (even for `[v] * n` with n < 0).
                        if (std.math.negate(sl.off)) |neg| db.add(sl.term, lt, neg) else |_| {}
                        if (sized_exact) db.add(lt, sl.term, sl.off);
                        db.add(.zero, lt, 0);
                    }
                }
            },
            .aug_assign => {
                const a = st.data.aug_assign;
                self.walkExpr(db, a.value);
                if (a.target_node) |tn| {
                    self.walkExpr(db, tn);
                } else if (a.target.len > 0) {
                    db.killVar(a.target);
                }
            },
            .expr_stmt => self.walkExpr(db, st.data.expr_stmt.expr),
            .return_stmt => if (st.data.return_stmt.value) |v| self.walkExpr(db, v),
            .if_stmt => {
                const f = st.data.if_stmt;
                self.walkExpr(db, f.cond);
                var then_db = db.clone();
                addCondFacts(&then_db, f.cond);
                self.walkBlock(&then_db, f.then_body);
                if (f.else_body) |eb| {
                    var else_db = db.clone();
                    self.walkBlock(&else_db, eb);
                }
                killMutationsInBlock(db, f.then_body);
                if (f.else_body) |eb| killMutationsInBlock(db, eb);
            },
            .for_stmt => {
                const fs = st.data.for_stmt;
                self.walkExpr(db, fs.iter);
                killMutationsInBlock(db, fs.body);
                var loop_db = db.clone();
                if (fs.var_name.len > 0) {
                    loop_db.killVar(fs.var_name);
                    if (fs.iter.kind == .call and fs.iter.data.call.callee.kind == .identifier and
                        std.mem.eql(u8, fs.iter.data.call.callee.data.identifier.name, "range") and
                        fs.iter.data.call.kwargs.len == 0 and fs.iter.data.call.star_args == null)
                    {
                        const ra = fs.iter.data.call.args;
                        const vt = Term{ .var_id = loop_db.intern(fs.var_name) };
                        if (ra.len == 1) {
                            loop_db.add(.zero, vt, 0);
                            if (parseLinear(&loop_db, ra[0])) |hi| {
                                if (std.math.sub(i64, hi.off, 1)) |d| loop_db.add(vt, hi.term, d) else |_| {}
                            }
                        } else if (ra.len == 2 or (ra.len == 3 and ra[2].kind == .int_literal and ra[2].data.int_literal.value > 0)) {
                            if (parseLinear(&loop_db, ra[0])) |lo| {
                                // lo.term + lo.off <= vt  <==>  lo.term - vt <= -lo.off
                                if (std.math.negate(lo.off)) |neg| loop_db.add(lo.term, vt, neg) else |_| {}
                            }
                            if (parseLinear(&loop_db, ra[1])) |hi| {
                                if (std.math.sub(i64, hi.off, 1)) |d| loop_db.add(vt, hi.term, d) else |_| {}
                            }
                        }
                    }
                }
                self.walkBlock(&loop_db, fs.body);
            },
            .while_stmt => {
                const ws = st.data.while_stmt;
                killMutationsInBlock(db, ws.body);
                self.walkExpr(db, ws.cond);
                var loop_db = db.clone();
                addCondFacts(&loop_db, ws.cond);
                self.walkBlock(&loop_db, ws.body);
            },
            else => {},
        }
    }
};

fn isCheckFreeFn(cg_self: *Codegen, base_name: []const u8) bool {
    const fd = cg_self.m.funcs.get(base_name) orelse return false;
    return fd.kind == .function_def and fd.data.function_def.check_free;
}

/// Analyze every specialized function and method in the program, populating
/// `cg.bce_proven_nodes` and `cg.bce_report`.
pub fn analyzeProgram(self: *Codegen, program: *Node) void {
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    const ta = scratch.allocator();
    for (self.m.instances.items) |inst| {
        _ = scratch.reset(.retain_capacity);
        var names = NameTable{ .a = ta };
        const cf = isCheckFreeFn(self, inst.base_name);
        var db = FactDb{ .a = ta, .names = &names };
        var an = Analyzer{ .cg = self, .fn_name = ast.displayName(inst.base_name), .check_free = cf };
        an.walkBlock(&db, inst.body);
    }
    for (self.m.methods.items) |mi| {
        _ = scratch.reset(.retain_capacity);
        var names = NameTable{ .a = ta };
        const cf = if (self.m.classMethod(mi.def_class, mi.method_name)) |md| md.data.function_def.check_free else false;
        var db = FactDb{ .a = ta, .names = &names };
        var an = Analyzer{ .cg = self, .fn_name = mi.method_name, .check_free = cf };
        an.walkBlock(&db, mi.body);
    }
    _ = scratch.reset(.retain_capacity);
    var mod_names = NameTable{ .a = ta };
    var mod_db = FactDb{ .a = ta, .names = &mod_names };
    var mod_an = Analyzer{ .cg = self, .fn_name = "<module>", .check_free = false };
    mod_an.walkBlock(&mod_db, program.data.program.body);
}
