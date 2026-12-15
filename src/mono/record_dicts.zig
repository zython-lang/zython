//! Dicts used as records: a local bound only to dict displays whose keys are
//! all string literals (or to None), and used only as `d["k"]` (read or
//! stored) or `d is None` / `d is not None`. Nothing else holds the dict, so
//! what each key holds is what the program stores under it: `best["sol"]`
//! is the solver stored there, not a value of any type, though the dict
//! itself keeps items of several types (codegen converts the item read,
//! `expr.zig`).
//!
//! The types per key are kept across the passes of the fixed point, by
//! specialization, variable and key (`Monomorphizer.record_keys`).

const std = @import("std");
const ast = @import("../ast.zig");
const Node = ast.Node;
const Type = @import("../types.zig").Type;
const mono = @import("mod.zig");
const Monomorphizer = mono.Monomorphizer;
const MonoError = mono.MonoError;
const instances = @import("instances.zig");

/// Whether `name` is a record dict of the body being walked.
pub fn isRecord(self: *Monomorphizer, name: []const u8) MonoError!bool {
    // (A function's own locals only: the module's names are read anywhere.)
    if (self.cur_mangled.len == 0) return false;
    for (self.cur_params) |p| if (std.mem.eql(u8, p.name, name)) return false;
    const key = std.fmt.allocPrint(self.arena, "{x}:{s}", .{ @intFromPtr(self.cur_body.ptr), name }) catch return MonoError.OutOfMemory;
    if (self.record_locals.get(key)) |v| return v;
    var c = Check{ .name = name };
    for (self.cur_body) |st| c.visit(st);
    const ok = !c.bad and c.binds > 0;
    try self.record_locals.put(self.arena, key, ok);
    return ok;
}

/// The type of what key `k` of the record `name` holds, as the stores seen
/// so far give it (unknown: none seen yet).
pub fn keyType(self: *Monomorphizer, name: []const u8, k: []const u8) MonoError!*Type {
    return self.record_keys.get(try typeKey(self, name, k)) orelse self.store.mkUnknown();
}

/// A store of a value of type `t` under key `k` of the record `name`.
pub fn storeKey(self: *Monomorphizer, name: []const u8, k: []const u8, t: *Type) MonoError!void {
    if (t.kind == .unknown or t.kind == .void) return;
    const tk = try typeKey(self, name, k);
    const joined = if (self.record_keys.get(tk)) |prev|
        ((try instances.unifyAssign(self, prev, t)) orelse try self.store.mkDynamic())
    else
        t;
    try self.record_keys.put(self.arena, tk, joined);
}

fn typeKey(self: *Monomorphizer, name: []const u8, k: []const u8) MonoError![]const u8 {
    return std.fmt.allocPrint(self.arena, "{s}\x00{s}\x00{s}", .{ self.cur_mangled, name, k }) catch MonoError.OutOfMemory;
}

/// A display all of whose keys are string literals (no `**` in it).
pub fn literalKeyed(n: *Node) bool {
    if (n.kind != .dict) return false;
    for (n.data.dict.entries) |e| {
        if (e.key.kind != .string_literal) return false;
    }
    return true;
}

const Check = struct {
    name: []const u8,
    bad: bool = false,
    binds: u32 = 0,

    fn isName(c: *const Check, n: *Node) bool {
        return n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, c.name);
    }
    /// `d["k"]`.
    fn isItem(c: *const Check, n: *Node) bool {
        return n.kind == .index and c.isName(n.data.index.target) and n.data.index.index.kind == .string_literal;
    }
    fn named(c: *const Check, s: []const u8) bool {
        return std.mem.eql(u8, s, c.name);
    }

    fn visit(c: *Check, n: *Node) void {
        if (c.bad) return;
        switch (n.kind) {
            .identifier => if (c.isName(n)) {
                c.bad = true;
            },
            .assign => {
                const a = n.data.assign;
                for (a.extra_targets) |t| if (c.isName(t) or c.isItem(t)) {
                    c.bad = true;
                    return;
                };
                if (a.target_node) |tn| {
                    if (c.isItem(tn)) {
                        c.visit(a.value);
                        return;
                    }
                    c.visit(tn);
                    c.visit(a.value);
                    return;
                }
                if (c.named(a.target)) {
                    if (!(literalKeyed(a.value) or a.value.kind == .none_literal) or a.type_annot != null) {
                        c.bad = true;
                        return;
                    }
                    c.binds += 1;
                }
                c.visit(a.value);
            },
            .aug_assign => {
                const a = n.data.aug_assign;
                if (a.target_node) |tn| {
                    if (c.isItem(tn)) {
                        c.bad = true;
                        return;
                    }
                    c.visit(tn);
                } else if (c.named(a.target)) {
                    c.bad = true;
                    return;
                }
                c.visit(a.value);
            },
            .index => {
                if (c.isItem(n)) return;
                ast.forEachChild(n, c, visitCb);
            },
            .binary_op => {
                const b = n.data.binary_op;
                if ((b.op == .is or b.op == .is_not) and
                    ((c.isName(b.left) and b.right.kind == .none_literal) or (c.isName(b.right) and b.left.kind == .none_literal))) return;
                ast.forEachChild(n, c, visitCb);
            },
            .for_stmt => {
                if (c.named(n.data.for_stmt.var_name)) {
                    c.bad = true;
                    return;
                }
                ast.forEachChild(n, c, visitCb);
            },
            .tuple_unpack => {
                for (n.data.tuple_unpack.targets) |t| if (c.named(t)) {
                    c.bad = true;
                    return;
                };
                ast.forEachChild(n, c, visitCb);
            },
            .walrus_expr => {
                if (c.named(n.data.walrus_expr.name)) {
                    c.bad = true;
                    return;
                }
                ast.forEachChild(n, c, visitCb);
            },
            .global_stmt => for (n.data.global_stmt.names) |g| if (c.named(g)) {
                c.bad = true;
            },
            .nonlocal_stmt => for (n.data.nonlocal_stmt.names) |g| if (c.named(g)) {
                c.bad = true;
            },
            // A nested function or class that names it: it holds the dict
            // too.
            .function_def, .lambda_expr, .class_def => {
                var m = Mention{ .name = c.name };
                ast.forEachChild(n, &m, Mention.visit);
                if (m.found) c.bad = true;
            },
            else => ast.forEachChild(n, c, visitCb),
        }
    }
    fn visitCb(c: *Check, n: *Node) void {
        c.visit(n);
    }
};

/// Whether a subtree names `name` at all (as an identifier).
const Mention = struct {
    name: []const u8,
    found: bool = false,
    fn visit(m: *Mention, n: *Node) void {
        if (m.found) return;
        if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, m.name)) {
            m.found = true;
            return;
        }
        ast.forEachChild(n, m, visit);
    }
};
