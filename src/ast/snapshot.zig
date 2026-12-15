//! The tree as it is at one moment, to be put back as it was later: every
//! node reachable from the root keeps its contents (its type, its children,
//! its lists), and `restore` writes them back into the same nodes and the
//! same lists. The nodes and their lists stay the same objects at the same
//! addresses, so whatever refers to them by address (tables keyed by a node
//! or by a body, `Monomorphizer.varHintKey`) is the same after a restore as
//! the first time. Nodes made after the snapshot are left out again, since
//! the lists that held them are put back. Like `clone.zig`, it goes over the
//! fields by reflection, so it covers every kind of node, also those added
//! later.
const std = @import("std");
const nodes = @import("nodes.zig");
const Node = nodes.Node;

pub const Snapshot = struct {
    /// Each node and what it held.
    saved: std.ArrayListUnmanaged(Saved) = .empty,
    /// Each list in them (but strings, never changed in place): its memory
    /// and a copy of what it held.
    lists: std.ArrayListUnmanaged(List) = .empty,

    const Saved = struct { at: *Node, was: Node };
    const List = struct { at: [*]u8, was: []const u8 };

    pub fn take(a: std.mem.Allocator, root: *Node) error{OutOfMemory}!Snapshot {
        var s = Snapshot{};
        var seen = std.AutoHashMapUnmanaged(*Node, void).empty;
        defer seen.deinit(a);
        var todo = std.ArrayListUnmanaged(*Node).empty;
        defer todo.deinit(a);
        try todo.append(a, root);
        var w = Walk{ .a = a, .todo = &todo, .s = &s };
        while (todo.pop()) |n| {
            if ((try seen.getOrPut(a, n)).found_existing) continue;
            try s.saved.append(a, .{ .at = n, .was = n.* });
            try w.value(Node, n.*);
        }
        return s;
    }

    /// Every node and list back as it was when the snapshot was taken.
    pub fn restore(s: *const Snapshot) void {
        for (s.saved.items) |e| e.at.* = e.was;
        for (s.lists.items) |l| @memcpy(l.at[0..l.was.len], l.was);
    }
};

/// While a snapshot is taken: the children found go to `todo`, each list
/// found to the snapshot's `lists`.
const Walk = struct {
    a: std.mem.Allocator,
    todo: *std.ArrayListUnmanaged(*Node),
    s: *Snapshot,

    fn value(w: *Walk, comptime T: type, v: T) error{OutOfMemory}!void {
        if (T == *Node) return w.todo.append(w.a, v);
        if (comptime !hasList(T)) return;
        switch (@typeInfo(T)) {
            .optional => |o| if (v) |inner| try w.value(o.child, inner),
            .pointer => |p| {
                if (p.size != .slice or p.child == u8) return;
                const bytes = std.mem.sliceAsBytes(v);
                try w.s.lists.append(w.a, .{ .at = @constCast(bytes.ptr), .was = try w.a.dupe(u8, bytes) });
                for (v) |e| try w.value(p.child, e);
            },
            .@"struct" => |st| inline for (st.fields) |f| try w.value(f.type, @field(v, f.name)),
            .@"union" => switch (v) {
                inline else => |payload| try w.value(@TypeOf(payload), payload),
            },
            else => {},
        }
    }
};

/// Whether a value of type `T` holds a list other than a string, or a node.
fn hasList(comptime T: type) bool {
    return comptime blk: {
        @setEvalBranchQuota(100000);
        break :blk listIn(T, 0);
    };
}
fn listIn(comptime T: type, comptime depth: usize) bool {
    if (T == *Node or T == Node) return true;
    if (depth > 6) return false;
    return switch (@typeInfo(T)) {
        .optional => |o| listIn(o.child, depth + 1),
        .pointer => |p| p.size == .slice and p.child != u8,
        .@"struct" => |st| for (st.fields) |f| {
            if (listIn(f.type, depth + 1)) break true;
        } else false,
        .@"union" => |u| for (u.fields) |f| {
            if (listIn(f.type, depth + 1)) break true;
        } else false,
        else => false,
    };
}

