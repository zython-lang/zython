//! Which objects of the program can be part of a reference cycle (TODO
//! §7.2, step (a)).
//!
//! Memory without a collector: what the compiler proves dies is freed by
//! ownership, what is shared is counted, and a count alone cannot free a
//! cycle. A cycle needs a type that can reach itself through what its
//! objects hold, so the type graph tells, when compiling, which classes can
//! close one: those in a strongly connected part of the graph (or with an
//! edge to themselves). A value of no fixed type (`ZyAny`) can hold any
//! object, itself included, so a field or an item of that type is an edge to
//! every class, and a container of such values can hold itself.
//!
//! A program none of whose types can close a cycle needs nothing at run time
//! besides counting; the classes listed as cyclic are the only ones whose
//! release has to look at their own small subgraph (trial deletion).
//!
//! `ZY_MEM_REPORT=1` prints the result when compiling.
const std = @import("std");
const codegen = @import("mod.zig");
const types = @import("../types.zig");

const Codegen = codegen.Codegen;
const Type = types.Type;

pub const Graph = struct {
    /// The classes that can be in a cycle.
    cyclic: std.StringHashMapUnmanaged(void) = .empty,
    /// Some field or item holds a value of no fixed type: any object, the
    /// containers themselves included, can be in a cycle through it.
    dynamic_holders: std.StringHashMapUnmanaged(void) = .empty,
    /// The fields left out as the only owners of their values.
    owned_edges: std.StringHashMapUnmanaged(void) = .empty,
    classes: usize = 0,
};

/// The classes a value of type `t` can hold, directly or inside its items;
/// `any` when it can hold a value of no fixed type.
fn reach(self: *Codegen, t: *const Type, out: *std.StringHashMapUnmanaged(void), any: *bool, depth: usize) void {
    if (depth > 32) {
        any.* = true;
        return;
    }
    switch (t.kind) {
        .dynamic, .unknown => any.* = true,
        .instance => {
            if (t.is_class_ref) return;
            if (t.is_polymorphic) {
                // An object of the hierarchy: any class of it.
                for (self.m.class_order.items) |cn| if (std.mem.eql(u8, cn, t.class_name) or self.m.isSubclassOf(cn, t.class_name)) {
                    out.put(self.arena, cn, {}) catch {};
                };
                return;
            }
            out.put(self.arena, t.class_name, {}) catch {};
        },
        // (A function value, a generator: what it captures is not known
        // here.)
        .closure, .generator => any.* = true,
        else => {},
    }
    if (t.elem) |e| reach(self, e, out, any, depth + 1);
    if (t.key) |k| reach(self, k, out, any, depth + 1);
    for (t.tuple_elems) |e| reach(self, e, out, any, depth + 1);
}

pub fn build(self: *Codegen) !Graph {
    var g = Graph{};
    // The edges: class -> the classes its fields can hold.
    var edges = std.StringHashMapUnmanaged(std.StringHashMapUnmanaged(void)).empty;
    var it = self.m.class_fields.iterator();
    while (it.next()) |e| {
        g.classes += 1;
        var out = std.StringHashMapUnmanaged(void).empty;
        var any = false;
        var fit = e.value_ptr.*.iterator();
        while (fit.next()) |f| {
            // A field that is the only owner of its value (every value
            // stored in it is newly made and no read of it escapes,
            // owned.zig): no object is reached through it from two places,
            // so no cycle goes through it.
            if (self.owned_fields) |of| {
                const k = try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ e.key_ptr.*, f.key_ptr.* });
                if (of.contains(k)) {
                    try g.owned_edges.put(self.arena, k, {});
                    continue;
                }
            }
            reach(self, f.value_ptr.*, &out, &any, 0);
        }
        if (any) {
            try g.dynamic_holders.put(self.arena, e.key_ptr.*, {});
            // An edge to every class.
            var all = self.m.class_fields.keyIterator();
            while (all.next()) |k| try out.put(self.arena, k.*, {});
        }
        try edges.put(self.arena, e.key_ptr.*, out);
    }
    // A class is cyclic when it can reach itself.
    var cit = edges.keyIterator();
    while (cit.next()) |start| {
        var seen = std.StringHashMapUnmanaged(void).empty;
        var stack = std.ArrayList([]const u8).empty;
        if (edges.get(start.*)) |out0| {
            var oi = out0.keyIterator();
            while (oi.next()) |k| try stack.append(self.arena, k.*);
        }
        while (stack.pop()) |cn| {
            if (std.mem.eql(u8, cn, start.*)) {
                try g.cyclic.put(self.arena, start.*, {});
                break;
            }
            if (seen.contains(cn)) continue;
            try seen.put(self.arena, cn, {});
            if (edges.get(cn)) |nx| {
                var ni = nx.keyIterator();
                while (ni.next()) |k| try stack.append(self.arena, k.*);
            }
        }
    }
    return g;
}

/// Set by the command line from `ZY_MEM_REPORT`.
pub var enabled = false;

/// `ZY_MEM_REPORT=1`: the classes that can be in a cycle.
pub fn report(self: *Codegen) void {
    if (!enabled) return;
    const g = build(self) catch return;
    std.debug.print("[mem] {d} classes, {d} can be in a cycle, {d} hold values of no fixed type, {d} owning fields\n", .{ g.classes, g.cyclic.count(), g.dynamic_holders.count(), g.owned_edges.count() });
    var it = g.cyclic.keyIterator();
    while (it.next()) |k| std.debug.print("[mem]   cyclic: {s}{s}\n", .{ codegen.Codegen.displayName(k.*), if (g.dynamic_holders.contains(k.*)) " (no fixed type)" else "" });
}
