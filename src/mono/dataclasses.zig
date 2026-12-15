//! Los named tuples (`namedtuple`, `class P(NamedTuple)`): lo que hace una
//! tupla con ellos, con el tipo del valor ya conocido (`p[0]`, `x, y = p`,
//! `len(p)`, `p._asdict()`...), y asignar uno de sus campos, que es el
//! `AttributeError` de CPython. (`dataclasses` es el módulo original de
//! CPython: desugar/dataclasses.zig.)
const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const clone = @import("../ast/clone.zig");
const mono = @import("mod.zig");
const tr = @import("types_resolve.zig");

const Node = ast.Node;
const Type = types.Type;
const Monomorphizer = mono.Monomorphizer;
const MonoError = mono.MonoError;
const Scope = mono.Scope;

/// La clase dataclass de un tipo (una instancia suya), o null.
fn dcClass(self: *Monomorphizer, t: *Type) ?*Node {
    const ty = if (t.kind == .optional) (t.elem orelse return null) else t;
    if (ty.kind != .instance) return null;
    const cn = self.classes.get(ty.class_name) orelse return null;
    if (!cn.data.class_def.is_dataclass) return null;
    return cn;
}

fn mk(self: *Monomorphizer, at: *const Node, kind: ast.NodeKind, data: Node.Data) MonoError!*Node {
    const n = try self.arena.create(Node);
    n.* = .{ .kind = kind, .data = data, .line = at.line, .col = at.col, .file = at.file };
    return n;
}

fn ident(self: *Monomorphizer, at: *const Node, name: []const u8) MonoError!*Node {
    return mk(self, at, .identifier, .{ .identifier = .{ .name = name } });
}

fn str(self: *Monomorphizer, at: *const Node, s: []const u8) MonoError!*Node {
    return mk(self, at, .string_literal, .{ .string_literal = .{ .value = s } });
}

/// `obj.name`, con una copia propia de `obj`.
fn field(self: *Monomorphizer, obj: *const Node, name: []const u8) MonoError!*Node {
    return mk(self, obj, .member, .{ .member = .{ .target = try clone.node(self.arena, obj), .name = name } });
}

fn call1(self: *Monomorphizer, at: *const Node, callee: []const u8, arg: *Node) MonoError!*Node {
    const args = try self.arena.alloc(*Node, 1);
    args[0] = arg;
    return mk(self, at, .call, .{ .call = .{ .callee = try ident(self, at, callee), .args = args } });
}

/// `p.x = v` (o `p.x += v`) con `p` un named tuple: sus campos no se
/// asignan, es el `AttributeError` de CPython.
pub fn rewriteFrozenAssign(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!void {
    const tgt: *Node = switch (node.kind) {
        .assign => if (node.data.assign.init_field) return else node.data.assign.target_node orelse return,
        .aug_assign => node.data.aug_assign.target_node orelse return,
        else => return,
    };
    if (tgt.kind != .member) return;
    const t = tr.walkExpr(self, try clone.node(self.arena, tgt.data.member.target), scope) catch return;
    // (The class itself takes it: `Point.__doc__ = "..."`.)
    if (t.kind == .instance and t.is_class_ref) return;
    const cn = dcClass(self, t) orelse return;
    if (!cn.data.class_def.is_namedtuple) return;
    var is_field = false;
    for (cn.data.class_def.dc_fields) |f| if (std.mem.eql(u8, f.name, tgt.data.member.name)) {
        is_field = true;
    };
    if (!is_field) return;
    const exc = try call1(self, node, "AttributeError", try str(self, node, "can't set attribute"));
    node.* = (try mk(self, node, .raise_stmt, .{ .raise_stmt = .{ .value = exc } })).*;
}

// ── namedtuple ──

/// ¿Se puede leer varias veces sin cambiar nada? (`p`, `self.p`, `ps[1]`).
fn pureRef(n: *Node) bool {
    return switch (n.kind) {
        .identifier => true,
        .member => pureRef(n.data.member.target),
        .index => pureRef(n.data.index.target) and (n.data.index.index.kind == .int_literal or n.data.index.index.kind == .identifier or n.data.index.index.kind == .string_literal),
        else => false,
    };
}

fn ntClass(self: *Monomorphizer, t: *Type) ?*Node {
    const cn = dcClass(self, t) orelse return null;
    if (!cn.data.class_def.is_namedtuple) return null;
    return cn;
}

fn intLit(n: *Node) ?i64 {
    if (n.kind == .int_literal) return @intCast(n.data.int_literal.value);
    if (n.kind == .unary_op and n.data.unary_op.op == .neg and n.data.unary_op.operand.kind == .int_literal)
        return -@as(i64, @intCast(n.data.unary_op.operand.data.int_literal.value));
    return null;
}

/// La tupla `(p.x, p.y, ...)` de un namedtuple.
fn ntTuple(self: *Monomorphizer, obj: *Node, cd: ast.ClassDef) MonoError!*Node {
    var els = std.ArrayList(*Node).empty;
    for (cd.dc_fields) |f| try els.append(self.arena, try field(self, obj, f.name));
    return mk(self, obj, .tuple, .{ .tuple = .{ .elements = try els.toOwnedSlice(self.arena) } });
}

/// Remember `node` as it was before a rewrite decided by the type of
/// `probe`.
fn remember(self: *Monomorphizer, node: *Node, probe: *const Node) MonoError!void {
    const e = try self.nt_undo.getOrPut(self.arena, node);
    if (!e.found_existing) e.value_ptr.* = .{ .orig = node.*, .probe = try clone.node(self.arena, probe) };
}

/// A node rewritten for a namedtuple, reached again in a specialization where
/// that value is not one: back to what it was.
pub fn ntUndo(self: *Monomorphizer, node: *Node, scope: *Scope) void {
    const u = self.nt_undo.get(node) orelse return;
    const probe = clone.node(self.arena, u.probe) catch return;
    const t = tr.walkExpr(self, probe, scope) catch return;
    if (ntClass(self, t) == null) node.* = u.orig;
}

/// `p[0]`, `p[-1]` con un literal: el campo.
pub fn rewriteNtIndex(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!bool {
    const ix = node.data.index;
    const i = intLit(ix.index) orelse return false;
    // The target's type: of a copy when it only names things; else of the
    // target itself (a copy of a call, `f().x[0]`, is no call mono made, and
    // typing it has the effects of an unknown value: dynamic fields).
    const t = (if (pureRef(ix.target))
        tr.walkExpr(self, try clone.node(self.arena, ix.target), scope)
    else
        tr.walkExpr(self, ix.target, scope)) catch return false;
    const cn = ntClass(self, t) orelse return false;
    const fs = cn.data.class_def.dc_fields;
    const n: i64 = @intCast(fs.len);
    const k = if (i < 0) i + n else i;
    if (k < 0 or k >= n) return false;
    try remember(self, node, ix.target);
    node.* = (try field(self, ix.target, fs[@intCast(k)].name)).*;
    return true;
}

/// `x, y = p`: el desempaquetado de sus campos.
pub fn rewriteNtUnpack(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!void {
    if (node.kind != .tuple_unpack) return;
    const v = node.data.tuple_unpack.value;
    if (v.kind == .tuple) return;
    // Una expresión con efectos (`mid(a, b)`): la evalúa una vez el
    // generador, que lee cada campo del temporal (nothing to rewrite: the
    // statement's own walk types it).
    if (!pureRef(v)) return;
    // (Of a copy: see rewriteNtIndex.)
    const t = tr.walkExpr(self, try clone.node(self.arena, v), scope) catch return;
    const cn = ntClass(self, t) orelse return;
    try remember(self, node, v);
    node.data.tuple_unpack.value = try ntTuple(self, v, cn.data.class_def);
}

/// `len(p)`, `tuple(p)`, `list(p)`, `p._asdict()`, `p._replace(...)`,
/// `P._make(xs)`. true si el nodo cambió.
pub fn rewriteNtCall(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!bool {
    const c = node.data.call;
    const A = self.arena;
    if (c.callee.kind == .identifier and c.args.len == 1) {
        const name = c.callee.data.identifier.name;
        const is_len = std.mem.eql(u8, name, "len");
        const is_tuple = std.mem.eql(u8, name, "tuple");
        const is_list = std.mem.eql(u8, name, "list");
        if (!is_len and !is_tuple and !is_list) return false;
        const arg = c.args[0];
        if (!pureRef(arg)) return false;
        const t = tr.walkExpr(self, try clone.node(A, arg), scope) catch return false;
        const cn = ntClass(self, t) orelse return false;
        const cd = cn.data.class_def;
        try remember(self, node, arg);
        if (is_len) {
            const txt = try std.fmt.allocPrint(A, "{d}", .{cd.dc_fields.len});
            node.* = (try mk(self, node, .int_literal, .{ .int_literal = .{ .text = txt, .value = @intCast(cd.dc_fields.len) } })).*;
            return true;
        }
        const tup = try ntTuple(self, arg, cd);
        if (is_tuple) {
            node.* = tup.*;
        } else {
            node.* = (try mk(self, node, .list, .{ .list = .{ .elements = tup.data.tuple.elements } })).*;
        }
        return true;
    }
    if (c.callee.kind != .member) return false;
    const m = c.callee.data.member;
    // `P._make(xs)`: `P(*xs)`.
    if (std.mem.eql(u8, m.name, "_make") and m.target.kind == .identifier and c.args.len == 1) {
        const cn = self.classes.get(m.target.data.identifier.name) orelse return false;
        if (!cn.data.class_def.is_namedtuple) return false;
        const src = c.args[0];
        const nf = cn.data.class_def.dc_fields.len;
        var args: []*Node = undefined;
        if (src.kind == .list or src.kind == .tuple) {
            args = if (src.kind == .list) src.data.list.elements else src.data.tuple.elements;
        } else if (pureRef(src)) {
            args = try A.alloc(*Node, nf);
            for (args, 0..) |*x, i| {
                const txt = try std.fmt.allocPrint(A, "{d}", .{i});
                const lit = try mk(self, node, .int_literal, .{ .int_literal = .{ .text = txt, .value = @intCast(i) } });
                x.* = try mk(self, node, .index, .{ .index = .{ .target = try clone.node(A, src), .index = lit } });
            }
        } else return false;
        node.* = (try mk(self, node, .call, .{ .call = .{ .callee = try ident(self, node, cn.data.class_def.name), .args = args } })).*;
        return true;
    }
    if (!std.mem.eql(u8, m.name, "_asdict") and !std.mem.eql(u8, m.name, "_replace")) return false;
    if (!pureRef(m.target)) return false;
    const t = tr.walkExpr(self, try clone.node(A, m.target), scope) catch return false;
    const cn = ntClass(self, t) orelse return false;
    const cd = cn.data.class_def;
    try remember(self, node, m.target);
    if (std.mem.eql(u8, m.name, "_asdict")) {
        var ents = std.ArrayList(ast.DictEntry).empty;
        for (cd.dc_fields) |f| try ents.append(A, .{ .key = try str(self, node, f.name), .value = try field(self, m.target, f.name) });
        node.* = (try mk(self, node, .dict, .{ .dict = .{ .entries = try ents.toOwnedSlice(A) } })).*;
        return true;
    }
    var kws = std.ArrayList(ast.KwArg).empty;
    for (cd.dc_fields) |f| {
        var v: ?*Node = null;
        for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, f.name)) {
            v = kw.value;
        };
        try kws.append(A, .{ .name = f.name, .value = v orelse try field(self, m.target, f.name) });
    }
    // (The receiver's own class, a subclass that keeps the fields as they
    // are made: `_replace` gives one of it, as CPython's `self._make`.)
    var made = cd.name;
    if (t.kind == .instance and !t.is_class_ref and !std.mem.eql(u8, t.class_name, cd.name) and self.classes.contains(t.class_name)) {
        const cls = @import("classes.zig");
        const own_new = cls.classMethod(self, t.class_name, "__new__");
        const own_init = cls.classMethod(self, t.class_name, "__init__");
        const base_init = cls.classMethod(self, cd.name, "__init__");
        if (own_new == null and (own_init == null or own_init == base_init)) made = t.class_name;
    }
    node.* = (try mk(self, node, .call, .{ .call = .{ .callee = try ident(self, node, made), .args = &.{}, .kwargs = try kws.toOwnedSlice(A) } })).*;
    return true;
}
