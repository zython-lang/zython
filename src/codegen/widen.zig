//! The one place where the generator finds a container of fixed item types
//! going where a value of any type goes (a dynamic variable, field, item,
//! argument or return value), or where a container of items of any type
//! goes. Code that sees it as a dynamic value may store items of any type in
//! it, which its typed storage cannot take; converting it to the other
//! container would copy it, and the copy is not the same object. So where it
//! comes from (a name, a field, a container written out) is noted here, by
//! its node (`Node.uid`), and the monomorphizer gives that one items of any
//! type in another round (`Monomorphizer.widen_seeds`, cli `compileSource`).
//! Types only widen from round to round, so the rounds end.
const std = @import("std");
const ast = @import("../ast.zig");
const Node = ast.Node;
const types = @import("../types.zig");
const Type = types.Type;
const codegen = @import("mod.zig");
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Monomorphizer = @import("../mono.zig").Monomorphizer;
const Scope = @import("scope.zig").Scope;

/// `ZY_TRACE_WIDEN`: each place noted, with the types of the value and of
/// where it goes (set by the CLI).
pub var trace = false;

/// `node` stored into a slot of type `target`.
pub fn note(self: *Codegen, node: *Node, target: *Type) CodegenError!void {
    const src = self.typeOf(node) orelse return;
    if (!types.wider(target, src)) return;
    if (trace) show(self, node, src, target);
    try put(self, node);
}

/// `node` stored where any value goes (`ZyAny.from`).
pub fn noteAny(self: *Codegen, node: *Node) CodegenError!void {
    const src = self.typeOf(node) orelse return;
    if (!types.holdsTyped(src)) return;
    if (trace) show(self, node, src, null);
    try put(self, node);
}

fn show(self: *Codegen, node: *Node, src: *Type, target: ?*Type) void {
    const file = if (node.file < ast.files.items.len) ast.files.items[node.file] else "?";
    const s = types.typeSuffix(self.arena, src) catch "?";
    const t = if (target) |tt| types.typeSuffix(self.arena, tt) catch "?" else "any";
    std.debug.print("zy: widen {s}:{d}:{d} {s} {s} -> {s} in (", .{ file, node.line, node.col, @tagName(node.kind), s, t });
    // (The specialization it is in, by its parameters.)
    for (self.cur_params) |p| std.debug.print("{s}: {s}, ", .{ p.name, types.typeSuffix(self.arena, p.ty) catch "?" });
    std.debug.print(")\n", .{});
}

/// `node` as a dynamic value, stored where any value goes (an item of a
/// container of any type, an argument of a call decided when it runs, an
/// attribute or item of a dynamic value).
pub fn emitAsAny(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    try noteAny(self, node);
    try self.ws("ZyAny.from(");
    try self.emitExpr(node, scope);
    try self.ws(")");
}

fn put(self: *Codegen, node: *Node) CodegenError!void {
    // A copy (`d.copy()`) has the items of its receiver: the receiver
    // widens, so the copy is made with items of any type.
    if (node.kind == .call and node.data.call.args.len == 0 and node.data.call.callee.kind == .member and
        std.mem.eql(u8, node.data.call.callee.data.member.name, "copy"))
        return put(self, node.data.call.callee.data.member.target);
    // What the monomorphizer can widen: a name, a field, a container
    // written out (one it made itself has no key: nothing). The value is
    // where it is in the source, to show (`ZY_TIMES`).
    switch (node.kind) {
        .identifier, .member, .list, .set, .dict, .tuple, .walrus_expr, .if_expr => {},
        else => return,
    }
    if (node.uid == 0) return;
    try self.widen.put(self.arena, Monomorphizer.nodeKey(node), (@as(u64, node.file) << 48) | (@as(u64, @intCast(node.line & 0xffffff)) << 20) | @as(u64, @intCast(node.col & 0xfffff)));
}
