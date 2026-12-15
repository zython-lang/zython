//! binary-trees: el mismo algoritmo que ../binary_trees.py, con tipos. Cada
//! nodo es una reserva propia (malloc de la libc) y se libera al terminar
//! con él, como el conteo de referencias de Python.
const std = @import("std");
const out = @import("comun.zig").out;

const Node = struct { left: ?*Node, right: ?*Node };
const a = std.heap.c_allocator;

fn make(depth: u32) *Node {
    const n = a.create(Node) catch @panic("sin memoria");
    n.* = if (depth == 0) .{ .left = null, .right = null } else .{ .left = make(depth - 1), .right = make(depth - 1) };
    return n;
}

fn check(node: *const Node) i64 {
    const l = node.left orelse return 1;
    return 1 + check(l) + check(node.right.?);
}

fn free(node: *Node) void {
    if (node.left) |l| {
        free(l);
        free(node.right.?);
    }
    a.destroy(node);
}

pub fn main() void {
    const max_depth = 18;
    const stretch = make(max_depth + 1);
    out("stretch tree of depth {d}\t check: {d}\n", .{ max_depth + 1, check(stretch) });
    free(stretch);
    const long_lived = make(max_depth);
    var d: u32 = 4;
    while (d <= max_depth) : (d += 2) {
        const iters = @as(u64, 1) << @intCast(max_depth - d + 4);
        var c: i64 = 0;
        for (0..iters) |_| {
            const t = make(d);
            c += check(t);
            free(t);
        }
        out("{d}\t trees of depth {d}\t check: {d}\n", .{ iters, d, c });
    }
    out("long lived tree of depth {d}\t check: {d}\n", .{ max_depth, check(long_lived) });
}
