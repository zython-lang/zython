// Empty-collection usage inference for the type checker. When a variable is
// assigned an empty literal (`x = []`, `x = {}`, `x = set()`), its element /
// key / value types are unknown at the literal and must be inferred from how the
// variable is used in the rest of the block (`x.append(v)`, `x[k] = v`,
// `x.add(v)`, `for k, v in x.items()`, ...). This file holds those scanners plus
// the None-payload resolver and the read-only `inferQuiet` lookup. Extracted
// from typechecker/mod.zig as part of the Fase 0 (0.5) reorganization. These are
// free functions over `*TypeChecker`; the struct in mod.zig keeps thin
// delegating methods for the entry points its siblings call.
const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");

const Node = ast.Node;
const Type = types.Type;
const tc = @import("mod.zig");
const TypeChecker = tc.TypeChecker;
const TypeError = tc.TypeError;
const Scope = tc.Scope;
const VarInfo = tc.VarInfo;

/// True when `t` is an empty collection literal type, i.e. a list/set/dict
/// whose element (or key/value) types are still unknown.
pub fn collectionHasUnknown(self: *TypeChecker, t: *Type) bool {
    _ = self;
    switch (t.kind) {
        .list, .set => return t.elem == null or t.elem.?.kind == .unknown,
        .dict => return (t.key == null or t.key.?.kind == .unknown) or
            (t.elem == null or t.elem.?.kind == .unknown),
        else => return false,
    }
}

/// A variable initialized to `None` becomes an optional `?T`. Find its
/// payload type `T` by scanning the rest of the current block for a later
/// assignment `name = <concrete non-None expr>`. Returns null if no such
/// assignment pins the payload (the variable stays a bare optional).
pub fn resolveNonePayload(self: *TypeChecker, name: []const u8, scope: *Scope) ?*Type {
    var found: ?*Type = null;
    for (self.pending_rest) |st| {
        scanNonePayload(self, st, name, scope, &found);
    }
    return found;
}

fn scanNonePayload(self: *TypeChecker, st: *Node, name: []const u8, scope: *Scope, out: *?*Type) void {
    if (out.* != null) return;
    switch (st.kind) {
        .assign => {
            const a = st.data.assign;
            // Plain `name = expr` (not an index/attribute target).
            if (a.target_node == null and std.mem.eql(u8, a.target, name)) {
                if (inferQuiet(self, a.value, scope)) |vt| {
                    if (!vt.isNoneLike() and vt.kind != .unknown) {
                        out.* = if (vt.kind == .optional) vt.elem else vt;
                    }
                }
            }
        },
        .if_stmt => {
            for (st.data.if_stmt.then_body) |s| scanNonePayload(self, s, name, scope, out);
            if (st.data.if_stmt.else_body) |eb| for (eb) |s| scanNonePayload(self, s, name, scope, out);
        },
        .while_stmt => for (st.data.while_stmt.body) |s| scanNonePayload(self, s, name, scope, out),
        .for_stmt => {
            var inner = scopeWithForVar(self, st, scope) catch return;
            for (st.data.for_stmt.body) |s| scanNonePayload(self, s, name, &inner, out);
        },
        else => {},
    }
}

/// Infer the concrete type of an empty collection assigned to `name` by
/// scanning the rest of the current block for operations that reveal its
/// element/key/value types. Returns null if usage doesn't pin the types.
pub fn resolveEmptyCollection(self: *TypeChecker, name: []const u8, ty: *Type, scope: *Scope) TypeError!?*Type {
    switch (ty.kind) {
        .list => {
            var elem: ?*Type = null;
            for (self.pending_rest) |st| {
                try scanListUsage(self, st, name, scope, &elem);
            }
            if (elem) |e| return try self.store.mkList(e);
            return null;
        },
        .set => {
            var elem: ?*Type = null;
            for (self.pending_rest) |st| {
                try scanSetUsage(self, st, name, scope, &elem);
            }
            if (elem) |e| return try self.store.mkSet(e);
            return null;
        },
        .dict => {
            var kt: ?*Type = null;
            var vt: ?*Type = null;
            for (self.pending_rest) |st| {
                try scanDictUsage(self, st, name, scope, &kt, &vt);
            }
            if (kt != null and vt != null) return try self.store.mkDict(kt.?, vt.?);
            return null;
        },
        else => return null,
    }
}

/// While scanning a loop body for empty-collection usage, bind a local the
/// body assigns (`k = i % 1000`) in the scan's own child scope, so a later use
/// such as `d[k] = ...` can infer from it. Only fills names not yet known.
fn bindScanLocal(self: *TypeChecker, st: *Node, inner: *Scope) void {
    if (st.kind != .assign) return;
    const a = st.data.assign;
    if (a.target_node != null or a.target.len == 0) return;
    if (inner.lookup(a.target) != null) return;
    const t = inferQuiet(self, a.value, inner) orelse return;
    inner.vars.put(a.target, .{ .ty = t, .declared_line = st.line }) catch {};
}

/// Whether expression `n` is exactly the identifier `name`.
fn isNamed(n: *Node, name: []const u8) bool {
    return n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, name);
}

/// Recurse into nested statement bodies, applying `f`-style scanning. We walk
/// the common compound statements so usage in loops/branches is seen too.
fn scanDictUsage(self: *TypeChecker, st: *Node, name: []const u8, scope: *Scope, kt: *?*Type, vt: *?*Type) TypeError!void {
    switch (st.kind) {
        .assign => {
            const a = st.data.assign;
            // d[k] = v
            if (a.target_node) |tn| {
                if (tn.kind == .index and isNamed(tn.data.index.target, name)) {
                    if (kt.* == null) kt.* = inferQuiet(self, tn.data.index.index, scope);
                    // (`d[k] = d`: a dict that holds itself, of values of
                    // no fixed type.)
                    if (vt.* == null) vt.* = if (isNamed(a.value, name)) self.store.mkDynamic() catch null else inferQuiet(self, a.value, scope);
                }
            }
            // The value may reveal V via `d.get(k, default)`; scan it too.
            scanDictValueExpr(self, a.value, name, scope, kt, vt);
        },
        .expr_stmt => scanDictValueExpr(self, st.data.expr_stmt.expr, name, scope, kt, vt),
        .if_stmt => {
            for (st.data.if_stmt.then_body) |s| try scanDictUsage(self, s, name, scope, kt, vt);
            if (st.data.if_stmt.else_body) |eb| for (eb) |s| try scanDictUsage(self, s, name, scope, kt, vt);
        },
        .while_stmt => {
            var inner = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = scope };
            for (st.data.while_stmt.body) |s| {
                bindScanLocal(self, s, &inner);
                try scanDictUsage(self, s, name, &inner, kt, vt);
            }
        },
        .for_stmt => {
            // Descend with the loop variable bound so that uses like
            // `d[loopvar] = ...` can infer the key type from it.
            var inner = try scopeWithForVar(self, st, scope);
            for (st.data.for_stmt.body) |s| {
                bindScanLocal(self, s, &inner);
                try scanDictUsage(self, s, name, &inner, kt, vt);
            }
        },
        else => {},
    }
}

/// Build a child scope binding a `for` loop variable to its element type,
/// for use while scanning the loop body for empty-collection usage.
pub fn scopeWithForVar(self: *TypeChecker, for_node: *Node, parent: *Scope) TypeError!Scope {
    var inner = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = parent };
    const s = for_node.data.for_stmt;

    // `for ... in dict.items()/.keys()/.values()`: register the (possibly
    // tuple-unpacked) iteration variables with their key/value types so
    // scanners that descend into the loop body can infer correctly.
    if (s.iter.kind == .call and s.iter.data.call.callee.kind == .member) {
        const recv = s.iter.data.call.callee.data.member.target;
        const method = s.iter.data.call.callee.data.member.name;
        var recv_ty = inferQuiet(self, recv, parent) orelse try self.store.mkUnknown();
        // The receiver may be an empty-dict variable (`d = {}`) whose
        // concrete key/value types are only revealed by usage and are not
        // yet recorded in scope/prescan (prescan skips empty literals).
        // Resolve it on demand by scanning the whole block for its usage.
        if (recv_ty.kind != .dict and recv.kind == .identifier) {
            if (resolveDictByName(self, recv.data.identifier.name, parent)) |dt| recv_ty = dt;
        }
        if (recv_ty.kind == .dict) {
            const kt = recv_ty.key orelse try self.store.mkUnknown();
            const vt = recv_ty.elem orelse try self.store.mkUnknown();
            if (std.mem.eql(u8, method, "items")) {
                // Body prefix: name0 = __unpack_for[0]; name1 = __unpack_for[1].
                if (s.body.len >= 2 and s.body[0].kind == .assign and s.body[1].kind == .assign) {
                    try inner.vars.put(s.body[0].data.assign.target, .{ .ty = kt, .declared_line = for_node.line });
                    try inner.vars.put(s.body[1].data.assign.target, .{ .ty = vt, .declared_line = for_node.line });
                }
                try inner.vars.put(s.var_name, .{ .ty = kt, .declared_line = for_node.line });
                return inner;
            } else if (std.mem.eql(u8, method, "keys")) {
                try inner.vars.put(s.var_name, .{ .ty = kt, .declared_line = for_node.line });
                return inner;
            } else if (std.mem.eql(u8, method, "values")) {
                try inner.vars.put(s.var_name, .{ .ty = vt, .declared_line = for_node.line });
                return inner;
            }
        }
    }

    const it = inferQuiet(self, s.iter, parent) orelse try self.store.mkUnknown();
    const elem: *Type = if (it.kind == .list or it.kind == .set)
        (it.elem orelse try self.store.mkUnknown())
    else if (it.kind == .range)
        // Iterating a `range(...)` yields ints.
        try self.store.mkInt(64, true)
    else if (it.kind == .dictview)
        it.ret.?
    else
        try self.store.mkUnknown();
    try inner.vars.put(s.var_name, .{ .ty = elem, .declared_line = for_node.line });
    return inner;
}

/// Resolve the concrete type of an empty-dict variable `name` by scanning
/// the entire current block for operations that reveal its key/value types
/// (`name[k] = v`, `name.get(k, default)`). Returns null if `name` isn't a
/// dict-typed variable or its types can't be pinned. This complements the
/// prescan, which deliberately skips empty collection literals.
pub fn resolveDictByName(self: *TypeChecker, name: []const u8, scope: *Scope) ?*Type {
    if (self.resolving_dict) return null;
    self.resolving_dict = true;
    defer self.resolving_dict = false;
    var kt: ?*Type = null;
    var vt: ?*Type = null;
    for (self.cur_block) |st| {
        scanDictUsage(self, st, name, scope, &kt, &vt) catch return null;
    }
    if (kt != null and vt != null) {
        return self.store.mkDict(kt.?, vt.?) catch null;
    }
    return null;
}

/// Walk an expression looking for `name.get(k[, default])` and indexing
/// `name[k]`, pinning the dict's key type (from `k`) and value type (from
/// the default, when present). Best-effort and side-effecting on kt/vt.
fn scanDictValueExpr(self: *TypeChecker, e: *Node, name: []const u8, scope: *Scope, kt: *?*Type, vt: *?*Type) void {
    switch (e.kind) {
        .call => {
            const c = e.data.call;
            if (c.callee.kind == .member and isNamed(c.callee.data.member.target, name) and
                std.mem.eql(u8, c.callee.data.member.name, "get"))
            {
                if (c.args.len >= 1 and kt.* == null) kt.* = inferQuiet(self, c.args[0], scope);
                if (c.args.len >= 2 and vt.* == null) vt.* = inferQuiet(self, c.args[1], scope);
            }
            for (c.args) |arg| scanDictValueExpr(self, arg, name, scope, kt, vt);
        },
        .binary_op => {
            scanDictValueExpr(self, e.data.binary_op.left, name, scope, kt, vt);
            scanDictValueExpr(self, e.data.binary_op.right, name, scope, kt, vt);
        },
        .index => {
            if (isNamed(e.data.index.target, name) and kt.* == null) {
                kt.* = inferQuiet(self, e.data.index.index, scope);
            }
        },
        else => {},
    }
}

fn scanListUsage(self: *TypeChecker, st: *Node, name: []const u8, scope: *Scope, elem: *?*Type) TypeError!void {
    switch (st.kind) {
        .expr_stmt => {
            const e = st.data.expr_stmt.expr;
            // x.append(v) / x.insert(i, v)
            if (e.kind == .call and e.data.call.callee.kind == .member) {
                const m = e.data.call.callee.data.member;
                if (isNamed(m.target, name)) {
                    if (std.mem.eql(u8, m.name, "append") and e.data.call.args.len == 1) {
                        // (`x.append(x)`: a list that holds itself, of items
                        // of no fixed type; its own type would be endless.)
                        if (elem.* == null) elem.* = if (isNamed(e.data.call.args[0], name)) self.store.mkDynamic() catch null else inferQuiet(self, e.data.call.args[0], scope);
                    } else if (std.mem.eql(u8, m.name, "insert") and e.data.call.args.len == 2) {
                        if (elem.* == null) elem.* = inferQuiet(self, e.data.call.args[1], scope);
                    }
                }
            }
        },
        .if_stmt => {
            for (st.data.if_stmt.then_body) |s| try scanListUsage(self, s, name, scope, elem);
            if (st.data.if_stmt.else_body) |eb| for (eb) |s| try scanListUsage(self, s, name, scope, elem);
        },
        .while_stmt => {
            var inner = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = scope };
            for (st.data.while_stmt.body) |s| {
                bindScanLocal(self, s, &inner);
                try scanListUsage(self, s, name, &inner, elem);
            }
        },
        .for_stmt => {
            var inner = try scopeWithForVar(self, st, scope);
            for (st.data.for_stmt.body) |s| {
                bindScanLocal(self, s, &inner);
                try scanListUsage(self, s, name, &inner, elem);
            }
        },
        else => {},
    }
}

fn scanSetUsage(self: *TypeChecker, st: *Node, name: []const u8, scope: *Scope, elem: *?*Type) TypeError!void {
    switch (st.kind) {
        .expr_stmt => {
            const e = st.data.expr_stmt.expr;
            if (e.kind == .call and e.data.call.callee.kind == .member) {
                const m = e.data.call.callee.data.member;
                if (isNamed(m.target, name) and std.mem.eql(u8, m.name, "add") and e.data.call.args.len == 1) {
                    if (elem.* == null) elem.* = inferQuiet(self, e.data.call.args[0], scope);
                }
            }
        },
        .if_stmt => {
            for (st.data.if_stmt.then_body) |s| try scanSetUsage(self, s, name, scope, elem);
            if (st.data.if_stmt.else_body) |eb| for (eb) |s| try scanSetUsage(self, s, name, scope, elem);
        },
        .while_stmt => for (st.data.while_stmt.body) |s| try scanSetUsage(self, s, name, scope, elem),
        .for_stmt => {
            var inner = try scopeWithForVar(self, st, scope);
            for (st.data.for_stmt.body) |s| try scanSetUsage(self, s, name, &inner, elem);
        },
        else => {},
    }
}

/// Infer a node's type, swallowing errors (returns null on failure). Used by
/// usage-scanning where partial information is acceptable. Consults the
/// prescan scope as a fallback so variables declared later in the block
/// (already pre-typed) are visible.
pub fn inferQuiet(self: *TypeChecker, node: *Node, scope: *Scope) ?*Type {
    if (self.infer(node, scope)) |t| {
        if (t.kind != .unknown) return t;
    } else |_| {}
    // Fallback: retry against the prescan scope (later-declared variables).
    if (self.prescan) |ps| {
        const t = self.tryInfer(node, ps) orelse return null;
        if (t.kind == .unknown) return null;
        return t;
    }
    return null;
}
