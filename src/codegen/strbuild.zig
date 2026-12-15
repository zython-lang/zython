//! `s += x` on a local text variable grows it in place.
//!
//! A Python `str` is immutable, and `s = s + x` copies `s` whole every time:
//! building a text in a loop is quadratic. The variable instead keeps the
//! capacity of the buffer it grew (`__zcap_<name>`, a hidden local): an
//! append that fits writes after the text and lengthens the variable's view.
//! Only that variable writes past its own length, so any other name that
//! shares the buffer still sees its own prefix unchanged, as Python requires.
//! Any other assignment to the variable resets its capacity: the new text is
//! not its buffer to write into.

const std = @import("std");
const ast = @import("../ast.zig");
const Node = ast.Node;
const codegen = @import("mod.zig");
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;

/// The text variables of a function body that grow in place: the target of a
/// `+=` of text, and bound otherwise only by plain assignments in this same
/// body (not a loop target, an unpacking, a `with`, a rebinding to another
/// type, nor a name a nested function shares).
pub fn collect(self: *Codegen, body: []*Node, out: *std.StringHashMap(void)) CodegenError!void {
    var cands = std.StringHashMap(void).init(self.arena);
    var bad = std.StringHashMap(void).init(self.arena);
    const W = struct {
        cg: *Codegen,
        cands: *std.StringHashMap(void),
        bad: *std.StringHashMap(void),
        fn visit(w: *@This(), n: *Node) void {
            switch (n.kind) {
                // Their own bodies are other functions.
                .function_def, .class_def, .lambda_expr => return,
                .aug_assign => {
                    const a = n.data.aug_assign;
                    if (a.target_node == null and a.op == .add) {
                        const t = w.cg.typeOf(n) orelse w.cg.typeOf(a.value);
                        if (t != null and t.?.kind == .string) w.cands.put(a.target, {}) catch {};
                    } else if (a.target_node == null) w.bad.put(a.target, {}) catch {};
                },
                .assign => {
                    const a = n.data.assign;
                    if (n.rebinds) w.bad.put(a.target, {}) catch {};
                    // A text variable only: declared and assigned as text.
                    if (a.target_node == null) if (w.cg.typeOf(n)) |t| if (t.kind != .string) w.bad.put(a.target, {}) catch {};
                    for (a.extra_targets) |t| if (t.kind == .identifier) w.bad.put(t.data.identifier.name, {}) catch {};
                },
                .for_stmt => markTargets(w.bad, n.data.for_stmt.var_name),
                .tuple_unpack => for (n.data.tuple_unpack.targets) |t| w.bad.put(t, {}) catch {},
                .with_stmt => for (n.data.with_stmt.items) |it| if (it.var_name) |v| w.bad.put(v, {}) catch {},
                .walrus_expr => w.bad.put(n.data.walrus_expr.name, {}) catch {},
                .global_stmt => for (n.data.global_stmt.names) |g| w.bad.put(g, {}) catch {},
                .nonlocal_stmt => for (n.data.nonlocal_stmt.names) |g| w.bad.put(g, {}) catch {},
                else => {},
            }
            ast.forEachChild(n, w, visit);
        }
        fn markTargets(b: *std.StringHashMap(void), names: []const u8) void {
            var it = std.mem.splitScalar(u8, names, ',');
            while (it.next()) |nm| b.put(std.mem.trim(u8, nm, " "), {}) catch {};
        }
    };
    var w = W{ .cg = self, .cands = &cands, .bad = &bad };
    for (body) |st| w.visit(st);
    var it = cands.keyIterator();
    while (it.next()) |k| {
        if (bad.contains(k.*) or self.addr_taken.contains(k.*) or self.captureIsPtr(k.*)) continue;
        try out.put(k.*, {});
    }
}

/// Declares the capacity of each growing variable (`collect`).
pub fn emitDecls(self: *Codegen, names: *std.StringHashMap(void)) CodegenError!void {
    var it = names.keyIterator();
    while (it.next()) |k| {
        try self.writeIndent();
        try self.w("var __zcap_{s}: usize = 0;\n", .{k.*});
        try self.writeIndent();
        try self.w("_ = &__zcap_{s};\n", .{k.*});
    }
}

/// Whether `name` grows in place in the function being emitted.
pub fn grows(self: *Codegen, name: []const u8) bool {
    const m = self.str_caps orelse return false;
    return m.contains(name);
}
