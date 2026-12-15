//! `collections` en el generador: `deque(...)`, `Counter(...)`,
//! `defaultdict(...)` y `OrderedDict(...)` se construyen como la lista o el
//! dict del runtime con su modo (ver `__ZyDictMode` y `ZyList.is_deque`).
const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const codegen = @import("mod.zig");
const call = @import("call.zig");
const collmod = @import("../mono/collections.zig");

const Node = ast.Node;
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Scope = @import("scope.zig").Scope;

fn kwarg(c: ast.Call, name: []const u8) ?*Node {
    for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, name)) return kw.value;
    return null;
}

/// El número de modo de un `defaultdict` según su fábrica.
fn factoryMode(f: *Node) ?u8 {
    if (f.kind != .identifier) return null;
    const n = f.data.identifier.name;
    const table = [_]struct { []const u8, u8 }{
        .{ "int", 1 },  .{ "float", 2 }, .{ "str", 3 }, .{ "bool", 4 }, .{ "list", 5 },
        .{ "dict", 6 }, .{ "set", 7 },   .{ "tuple", 8 }, .{ "bytes", 9 },
        .{ "__zy_collections_Counter", 11 },
    };
    for (table) |t| if (std.mem.eql(u8, t[0], n)) return t[1];
    return null;
}

/// Emite la llamada si es de `collections`; false si no lo es.
pub fn emitCtor(self: *Codegen, node: *Node, scope: *Scope) CodegenError!bool {
    return emitCtorAs(self, node, null, scope);
}

/// ¿Es una llamada que crea un objeto de `collections`?
pub fn isCtor(node: *Node) bool {
    if (node.kind != .call) return false;
    const c = node.data.call;
    return c.callee.kind == .identifier and collmod.which(c.callee.data.identifier.name) != null;
}

/// Como `emitCtor`, con el tipo del destino (`self.d = defaultdict(list)`:
/// el campo ya sabe de qué es la lista; la llamada, por sí sola, no).
pub fn emitCtorAs(self: *Codegen, node: *Node, want: ?*types.Type, scope: *Scope) CodegenError!bool {
    const c = node.data.call;
    if (c.callee.kind != .identifier) return false;
    const w = collmod.which(c.callee.data.identifier.name) orelse return false;
    const ty = want orelse self.typeOf(node) orelse return CodegenError.UnresolvedType;
    // Lo que el uso nunca fijó (un `defaultdict(int)` que no se llena) queda
    // como entero, igual que un `dict()` vacío.
    const tn = try std.mem.replaceOwned(u8, self.arena, try types.zigTypeName(self.arena, ty), "anytype", "ZyInt");
    const n = self.tmp_counter;
    self.tmp_counter += 1;

    if (std.mem.eql(u8, w, "deque")) {
        const et = try std.mem.replaceOwned(u8, self.arena, try types.zigTypeName(self.arena, ty.elem orelse return CodegenError.UnresolvedType), "anytype", "ZyInt");
        try self.w("__dq{d}: {{ var __l{d} = ", .{ n, n });
        const src = if (c.args.len >= 1) c.args[0] else kwarg(c, "iterable");
        if (src != null and src.?.kind != .none_literal) {
            try self.w("__zy_list_copy({s}, ", .{et});
            try call.emitIterArg(self, src.?, scope);
            try self.ws(")");
        } else {
            try self.w("{s}.init()", .{tn});
        }
        try self.w("; __l{d}.is_deque = true; ", .{n});
        const ml = if (c.args.len >= 2) c.args[1] else kwarg(c, "maxlen");
        if (ml) |m| if (m.kind != .none_literal) {
            // (A value that may be None when it runs: no bound then.)
            const mt = self.typeOf(m);
            if (mt != null and (mt.?.kind == .dynamic or mt.?.kind == .optional or mt.?.kind == .none)) {
                try self.w("__l{d}.maxlen1 = __zy_dq_maxlen1(", .{n});
                try self.emitExpr(m, scope);
                try self.w("); __l{d}.dqTrimLeft(); ", .{n});
            } else {
                try self.w("__l{d}.maxlen1 = @intCast(", .{n});
                try self.emitAsI64(m, scope);
                try self.w(" + 1); __l{d}.dqTrimLeft(); ", .{n});
            }
        };
        try self.w("break :__dq{d} __l{d}; }}", .{ n, n });
        return true;
    }

    try self.w("__cd{d}: {{ var __d{d} = {s}.init(); ", .{ n, n, tn });
    if (std.mem.eql(u8, w, "Counter")) {
        try self.w("__d{d}.hidx.mode = __ZyDictMode.counter; ", .{n});
        if (c.args.len >= 1) {
            try self.w("__d{d}.update(", .{n});
            if (self.typeOf(c.args[0])) |at| {
                if (at.kind == .dict) try self.emitExpr(c.args[0], scope) else try call.emitIterArg(self, c.args[0], scope);
            } else try self.emitExpr(c.args[0], scope);
            try self.ws("); ");
        }
        for (c.kwargs) |kw| {
            try self.w("__d{d}.ctrAdd(\"{s}\", ", .{ n, kw.name });
            try self.emitCoerced(kw.value, ty.elem, scope);
            try self.ws(", true); ");
        }
    } else if (std.mem.eql(u8, w, "defaultdict")) {
        if (c.args.len >= 1 and c.args[0].kind != .none_literal) {
            const f = c.args[0];
            // (A lambda, or a function of the program: mono `factoryType`
            // made it the name of its specialization.)
            const fn_like = f.kind == .lambda_expr or (f.kind == .identifier and self.m.instanceNamed(f.data.identifier.name) != null);
            if (factoryMode(f)) |m| {
                try self.w("__d{d}.hidx.mode = {d}; ", .{ n, m });
            } else if (!fn_like) {
                // Any other value (a class, a `partial`, a parameter):
                // called when a key is missing.
                try self.w("__d{d} = __zy_dict_with_value_factory(__d{d}, ZyAny.from(", .{ n, n });
                try self.emitExpr(f, scope);
                try self.ws(")); ");
            } else {
                // Una lambda sin argumentos o una función del programa: a
                // function of no arguments that gives the value or raises
                // (runtime `missing`: `d[k]` raises what it raises).
                const vt = try types.zigTypeName(self.arena, ty.elem orelse return CodegenError.UnresolvedType);
                try self.w("__d{d}.hidx.mode = __ZyDictMode.dd_func; __d{d}.hidx.dflt = @ptrCast(&struct {{ fn f() __zy_RErr!{s} {{ return ", .{ n, n, vt });
                if (f.kind == .lambda_expr) {
                    // (A function of its own: what its body raises comes
                    // out of it, `exceptions.dictFactoryRaises`.)
                    const saved = .{ self.cur_can_raise, self.cur_try_label, self.cur_exc_live };
                    self.cur_can_raise = true;
                    self.cur_try_label = null;
                    self.cur_exc_live = true;
                    defer {
                        self.cur_can_raise = saved[0];
                        self.cur_try_label = saved[1];
                        self.cur_exc_live = saved[2];
                    }
                    try self.emitCoerced(f.data.lambda_expr.body, ty.elem, scope);
                } else {
                    try self.w("__zy_conv_as({s}, try __zy_eu(", .{vt});
                    try self.emitExpr(f, scope);
                    try self.ws("()))");
                }
                try self.ws("; } }.f); ");
            }
        }
        if (c.args.len >= 2) {
            try self.w("__d{d}.update(", .{n});
            try self.emitExpr(c.args[1], scope);
            try self.ws("); ");
        }
        for (c.kwargs) |kw| {
            try self.w("__d{d}.put(\"{s}\", ", .{ n, kw.name });
            try self.emitCoerced(kw.value, ty.elem, scope);
            try self.ws("); ");
        }
    } else {
        // OrderedDict.
        try self.w("__d{d}.hidx.mode = __ZyDictMode.ordered; ", .{n});
        if (c.args.len >= 1) {
            // (Items that are no pairs: the ValueError / TypeError.)
            const uwrap = try @import("exceptions.zig").wrapFor(self, "ValueError|TypeError");
            if (uwrap) |wr| try self.ws(wr.prefix);
            try self.w("__d{d}.update{s}(", .{ n, if (uwrap != null) "Try" else "" });
            if (self.typeOf(c.args[0])) |at| {
                if (at.kind == .dict) try self.emitExpr(c.args[0], scope) else try call.emitIterArg(self, c.args[0], scope);
            } else try self.emitExpr(c.args[0], scope);
            try self.ws(")");
            if (uwrap) |wr| try self.ws(wr.suffix);
            try self.ws("; ");
        }
        for (c.kwargs) |kw| {
            try self.w("__d{d}.put(\"{s}\", ", .{ n, kw.name });
            try self.emitCoerced(kw.value, ty.elem, scope);
            try self.ws("); ");
        }
    }
    try self.w("break :__cd{d} __d{d}; }}", .{ n, n });
    return true;
}
