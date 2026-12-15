//! Copia profunda de un subárbol del AST.
//!
//! Recorre por reflexión los campos de cada variante de `Node.Data`: todo lo
//! que sea un nodo (`*Node`, `?*Node`, `[]*Node`) o lo contenga (parámetros,
//! argumentos por nombre, manejadores, casos...) se copia; el texto
//! (`[]const u8`) y los valores simples se comparten. Así sirve para
//! cualquier clase de nodo, también para las que se añadan después.
const std = @import("std");
const nodes = @import("nodes.zig");
const Node = nodes.Node;

pub fn node(a: std.mem.Allocator, n: *const Node) error{OutOfMemory}!*Node {
    return nodeWith(a, n, Plain{});
}

pub fn value(a: std.mem.Allocator, comptime T: type, v: T) error{OutOfMemory}!T {
    return valueWith(a, T, v, Plain{});
}

/// A copy that starts with no types (the default).
const Plain = struct {
    pub const keep_types = false;
    pub fn copied(_: @This(), _: *const Node, _: *Node) void {}
};

/// Deep copy with a context: `ctx.keep_types` keeps each node's type (the
/// typechecker's), and `ctx.copied(orig, copy)` is told about every node,
/// so tables keyed by node can follow the copy.
pub fn nodeWith(a: std.mem.Allocator, n: *const Node, ctx: anytype) error{OutOfMemory}!*Node {
    const x = try a.create(Node);
    x.* = n.*;
    if (!@TypeOf(ctx).keep_types) x.type_id = 0;
    if (n.format_spec_node) |sn| x.format_spec_node = try nodeWith(a, sn, ctx);
    switch (n.data) {
        inline else => |payload, tag| {
            const copied = try valueWith(a, @TypeOf(payload), payload, ctx);
            x.data = @unionInit(Node.Data, @tagName(tag), copied);
        },
    }
    // A `try` with one handler keeps its body in `except_body` too (the same
    // nodes, `nodes.Try`): the copy's are the same copies, not others (what
    // one pass walks is what another reads).
    if (n.kind == .try_stmt) {
        const t = n.data.try_stmt;
        if (t.except_body) |eb| if (t.handlers.len > 0 and eb.ptr == t.handlers[0].body.ptr and eb.len == t.handlers[0].body.len) {
            x.data.try_stmt.except_body = x.data.try_stmt.handlers[0].body;
        };
    }
    ctx.copied(n, x);
    return x;
}

pub fn valueWith(a: std.mem.Allocator, comptime T: type, v: T, ctx: anytype) error{OutOfMemory}!T {
    if (T == *Node) return nodeWith(a, v, ctx);
    if (T == *const Node) return nodeWith(a, v, ctx);
    switch (@typeInfo(T)) {
        .optional => |o| {
            if (v) |inner| return try valueWith(a, o.child, inner, ctx);
            return null;
        },
        .pointer => |p| {
            if (p.size == .slice) {
                // Texto y listas de nombres: se comparten.
                if (!containsNode(p.child)) return v;
                const out = try a.alloc(p.child, v.len);
                for (v, 0..) |e, i| out[i] = try valueWith(a, p.child, e, ctx);
                return out;
            }
            if (p.size == .one and !p.is_const and containsNode(p.child)) {
                const x = try a.create(p.child);
                x.* = try valueWith(a, p.child, v.*, ctx);
                return x;
            }
            return v;
        },
        .@"struct" => |s| {
            if (!containsNode(T)) return v;
            var out = v;
            inline for (s.fields) |f| {
                @field(out, f.name) = try valueWith(a, f.type, @field(v, f.name), ctx);
            }
            return out;
        },
        .@"union" => {
            if (!containsNode(T)) return v;
            switch (v) {
                inline else => |payload, tag| {
                    return @unionInit(T, @tagName(tag), try valueWith(a, @TypeOf(payload), payload, ctx));
                },
            }
        },
        else => return v,
    }
}

/// ¿El tipo contiene (en algún nivel) un nodo?
fn containsNode(comptime T: type) bool {
    return comptime blk: {
        @setEvalBranchQuota(100000);
        break :blk contains(T, 0);
    };
}

fn contains(comptime T: type, comptime depth: usize) bool {
    if (depth > 6) return false;
    if (T == Node) return true;
    return switch (@typeInfo(T)) {
        .pointer => |p| contains(p.child, depth + 1),
        .optional => |o| contains(o.child, depth + 1),
        .array => |ar| contains(ar.child, depth + 1),
        .@"struct" => |s| blk: {
            for (s.fields) |f| if (contains(f.type, depth + 1)) break :blk true;
            break :blk false;
        },
        .@"union" => |u| blk: {
            for (u.fields) |f| if (contains(f.type, depth + 1)) break :blk true;
            break :blk false;
        },
        else => false,
    };
}
