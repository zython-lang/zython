//! The fields an object of a class has from the moment it is built: those
//! its `__init__` stores before anything can look at the object. Every
//! other field is born unset (as `del` leaves one, `__zy_unset`), so reading
//! it by name before something stores it is Python's AttributeError (the
//! default of `getattr`, False for `hasattr`), never what the memory held.
//! The fields stored first pay nothing.

const std = @import("std");
const ast = @import("../ast.zig");
const Node = ast.Node;
const codegen = @import("mod.zig");
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;

/// The fields of `class` that its `__init__` (the one its objects run)
/// stores before anything can see the object: statements that store
/// `self.x = <value that does not read the object>`, or touch no `self` at
/// all, and the `__init__` of a base (`super().__init__(...)`,
/// `Base.__init__(self, ...)`) or a method of the object (`self.reset()`)
/// that does only that. The first statement that can read the object ends
/// them.
pub fn definitelyAssigned(self: *Codegen, class: []const u8) CodegenError!std.StringHashMap(void) {
    var w = Walk{ .cg = self, .class = class, .assigned = std.StringHashMap(void).init(self.arena) };
    if (self.m.classMethod(class, "__init__")) |init| _ = try w.run(init, &.{});
    return w.assigned;
}

const Walk = struct {
    cg: *Codegen,
    class: []const u8,
    assigned: std.StringHashMap(void),
    depth: usize = 0,

    /// The body of `f` (its first parameter the object), called with
    /// `args`: whether it ends without having anything read the object.
    fn run(w: *Walk, f: *const Node, args: []const *Node) CodegenError!bool {
        if (f.kind != .function_def or w.depth > 8) return false;
        const fd = f.data.function_def;
        if (fd.params.len == 0 or fd.decorators.len != 0 or fd.is_generator or fd.is_async) return false;
        for (args) |a| if (w.reads(a, null)) return false;
        w.depth += 1;
        defer w.depth -= 1;
        const sn = fd.params[0].name;
        for (fd.body) |st| if (!try w.stmt(st, sn, f)) return false;
        return true;
    }

    fn stmt(w: *Walk, st: *Node, sn: []const u8, f: *const Node) CodegenError!bool {
        switch (st.kind) {
            .pass_stmt => return true,
            .assign => {
                const a = st.data.assign;
                if (a.extra_targets.len != 0) return !w.reads(st, sn);
                if (w.reads(a.value, sn)) return false;
                if (a.target_node) |tn| {
                    if (tn.kind == .member and tn.data.member.target.kind == .identifier and
                        std.mem.eql(u8, tn.data.member.target.data.identifier.name, sn))
                    {
                        try w.assigned.put(tn.data.member.name, {});
                        return true;
                    }
                    return !w.reads(tn, sn);
                }
                return !std.mem.eql(u8, a.target, sn);
            },
            .expr_stmt => {
                const e = st.data.expr_stmt.expr;
                if (e.kind == .string_literal) return true;
                if (e.kind == .call) if (try w.callee(e.data.call, sn, f)) |r| return r;
                return !w.reads(e, sn);
            },
            else => return !w.reads(st, sn),
        }
    }

    /// `super().__init__(...)`, `Base.__init__(self, ...)`, `self.m(...)`:
    /// the body it runs, walked the same (null: not one of those).
    fn callee(w: *Walk, c: ast.Call, sn: []const u8, f: *const Node) CodegenError!?bool {
        if (c.callee.kind != .member or c.kwargs.len != 0 or c.star_args != null or c.star_kwargs != null) return null;
        const m = c.callee.data.member;
        const t = m.target;
        // `super().__init__(args)`: the next `__init__` of the object's MRO
        // after the class that defines `f`.
        if (std.mem.eql(u8, m.name, "__init__") and t.kind == .call and t.data.call.callee.kind == .identifier and
            std.mem.eql(u8, t.data.call.callee.data.identifier.name, "super"))
        {
            const owner = f.data.function_def.class_name orelse return false;
            const order = w.cg.m.mro(w.class);
            var past = false;
            for (order) |cn| {
                if (past) {
                    const cnode = w.cg.m.classes.get(cn) orelse continue;
                    for (cnode.data.class_def.methods) |mm| if (mm.kind == .function_def and std.mem.eql(u8, mm.data.function_def.name, "__init__"))
                        return try w.run(mm, c.args);
                }
                if (std.mem.eql(u8, cn, owner)) past = true;
            }
            // (`object.__init__`: nothing.)
            for (c.args) |a| if (w.reads(a, sn)) return false;
            return past;
        }
        // `Base.__init__(self, args)`.
        if (std.mem.eql(u8, m.name, "__init__") and t.kind == .identifier and w.cg.m.classes.contains(t.data.identifier.name) and
            c.args.len >= 1 and c.args[0].kind == .identifier and std.mem.eql(u8, c.args[0].data.identifier.name, sn))
        {
            const init = w.cg.m.classMethod(t.data.identifier.name, "__init__") orelse return !w.readsAny(c.args[1..], sn);
            if (w.readsAny(c.args[1..], sn)) return false;
            return try w.run(init, c.args[1..]);
        }
        // `self.m(args)`: the method the object's class has.
        if (t.kind == .identifier and std.mem.eql(u8, t.data.identifier.name, sn)) {
            const meth = w.cg.m.classMethod(w.class, m.name) orelse return false;
            if (w.readsAny(c.args, sn)) return false;
            return try w.run(meth, c.args);
        }
        return null;
    }

    fn readsAny(w: *Walk, ns: []const *Node, sn: []const u8) bool {
        for (ns) |n| if (w.reads(n, sn)) return true;
        return false;
    }

    /// Whether `n` can see the object `sn` (null: an argument, checked for
    /// any name of the object in the caller, already done by the caller):
    /// any use of it but reading a field already stored.
    fn reads(w: *Walk, n: *Node, sn: ?[]const u8) bool {
        const name = sn orelse return false;
        const V = struct {
            w: *Walk,
            sn: []const u8,
            found: bool = false,
            fn go(v: *@This(), x: *Node) void {
                if (v.found) return;
                if (x.kind == .member and x.data.member.target.kind == .identifier and
                    std.mem.eql(u8, x.data.member.target.data.identifier.name, v.sn) and v.w.assigned.contains(x.data.member.name)) return;
                if (x.kind == .identifier and std.mem.eql(u8, x.data.identifier.name, v.sn)) {
                    v.found = true;
                    return;
                }
                // (A nested function or lambda may hold the object.)
                ast.forEachChild(x, v, go);
            }
        };
        var v = V{ .w = w, .sn = name };
        V.go(&v, n);
        return v.found;
    }
};

/// For each class whose objects live on the heap: the fields of its object
/// (its own and its bases') that are born unset; their names go in
/// `deleted` (a store brings such a field back).
pub fn collect(self: *Codegen, out: *std.StringHashMap(std.StringHashMap(void)), deleted: *std.StringHashMap(void)) CodegenError!void {
    const classes_mod = @import("classes.zig");
    for (self.m.class_order.items) |cn| {
        const cnode = self.m.classes.get(cn) orelse continue;
        if (cnode.data.class_def.bare_layout != 0 or classes_mod.isValueClass(self, cn)) continue;
        var assigned = try definitelyAssigned(self, cn);
        var born = std.StringHashMap(void).init(self.arena);
        // The fields of its object: its own and its bases' (classes.zig
        // `emitClassFields`).
        var cur: ?[]const u8 = cn;
        var guard: usize = 0;
        while (cur) |c| : (guard += 1) {
            if (guard > 64) break;
            if (self.m.class_fields.get(c)) |fm| {
                var it = fm.keyIterator();
                while (it.next()) |k| if (!std.mem.startsWith(u8, k.*, "__zy") and !assigned.contains(k.*)) try born.put(k.*, {});
            }
            cur = if (self.m.classes.get(c)) |n| n.data.class_def.base else null;
        }
        if (born.count() == 0) continue;
        var it = born.keyIterator();
        while (it.next()) |k| try deleted.put(k.*, {});
        try out.put(cn, born);
    }
}

/// Whether an object of `class` may lack its field `name` (born unset, or
/// removed by `del` / never stored after `object.__new__`): reading it is
/// checked (runtime `__zy_fptr`), Python's AttributeError when it is unset.
pub fn tracked(self: *Codegen, class: []const u8, name: []const u8) bool {
    if (self.born_unset) |bu| if (bu.get(class)) |b| if (b.contains(name)) return true;
    if (!@import("stmt/unpack_and_del.zig").attrDeleted(self, name)) return false;
    // (A field of its object: its own or a base's.)
    var cur: ?[]const u8 = class;
    var guard: usize = 0;
    while (cur) |c| : (guard += 1) {
        if (guard > 64) break;
        if (self.m.class_fields.get(c)) |fm| if (fm.contains(name)) return true;
        cur = if (self.m.classes.get(c)) |n| n.data.class_def.base else null;
    }
    return false;
}
