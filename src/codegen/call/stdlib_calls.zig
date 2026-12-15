//! Calls to members of the native modules (`math.sqrt`, `os.getcwd`...),
//! and calls whose arguments are temporaries freed after the call.
//!
//! Part of `call.zig` (split from it; the index re-exports every name).

const std = @import("std");
const stdlib = @import("../../stdlib/mod.zig");
const expr_mod = @import("../expr.zig");
const owned_elems_mod = @import("../owned_elems.zig");
const stmt_mod = @import("../stmt.zig");
const ast = @import("../../ast.zig");
const types = @import("../../types.zig");
const arrmod = @import("../../stdlib/arrays.zig");
const Node = ast.Node;
const Type = types.Type;
const codegen = @import("../mod.zig");
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Scope = @import("../scope.zig").Scope;
const coll = @import("../collections.zig");
const exceptions = @import("../exceptions.zig");
const asyncio_mod = @import("../asyncio.zig");
const reflect = @import("../reflect.zig");
const mono_instances = @import("../../mono/instances.zig");
const nogil_mod = @import("../nogil.zig");
const classes_mod = @import("../classes.zig");
const mono = @import("../../mono.zig");
const mono_classes = @import("../../mono/classes.zig");
const emitStringMethod = @import("string_methods.zig").emitStringMethod;
const kwargOf = @import("string_methods.zig").kwargOf;
const emitCollectionsMethod = @import("collection_methods.zig").emitCollectionsMethod;
const emitCollectionMethod = @import("collection_methods.zig").emitCollectionMethod;
const emitBytesMethod = @import("bytes_methods.zig").emitBytesMethod;
const emitIterArg = @import("iterable_builtins.zig").emitIterArg;
const emitIterObjAsList = @import("iterable_builtins.zig").emitIterObjAsList;
const emitListBuiltin = @import("iterable_builtins.zig").emitListBuiltin;
const iterElemTypeName = @import("iterable_builtins.zig").iterElemTypeName;
const emitFunctionalBuiltin = @import("iterable_builtins.zig").emitFunctionalBuiltin;
const emitCallableArg = @import("iterable_builtins.zig").emitCallableArg;
const kwarg = @import("iterable_builtins.zig").kwarg;
const emitSetBuiltin = @import("iterable_builtins.zig").emitSetBuiltin;
const emitCall = @import("../call.zig").emitCall;
const emitMethodCall = @import("method_calls.zig").emitMethodCall;
const emitNamedCall = @import("builtin_calls.zig").emitNamedCall;
const hasVariadicParams = @import("arguments.zig").hasVariadicParams;
const emitVariadicArgs = @import("arguments.zig").emitVariadicArgs;
const sharedDefault = @import("arguments.zig").sharedDefault;
const emitParamDefault = @import("arguments.zig").emitParamDefault;
const emitMethodTailArgsFirst = @import("method_calls.zig").emitMethodTailArgsFirst;
const emitMethodTailArgs = @import("method_calls.zig").emitMethodTailArgs;
const emitPrint = @import("print.zig").emitPrint;
const classIsSubclassOf = @import("type_queries.zig").classIsSubclassOf;
const builtinTypeName = @import("type_queries.zig").builtinTypeName;
const emitIsInstance = @import("type_queries.zig").emitIsInstance;
const isInstanceResult = @import("type_queries.zig").isInstanceResult;
const emitIsSubclass = @import("type_queries.zig").emitIsSubclass;
const isSubclassResult = @import("type_queries.zig").isSubclassResult;
const emitTypeOf = @import("type_queries.zig").emitTypeOf;
const emitTypeName = @import("type_queries.zig").emitTypeName;
const emitTypeConst = @import("type_queries.zig").emitTypeConst;
const builtinTypeRepr = @import("type_queries.zig").builtinTypeRepr;
const isNoneLike = @import("arguments.zig").isNoneLike;
const emitDynContainerCall = @import("dynamic_calls.zig").emitDynContainerCall;
const dynContainerName = @import("dynamic_calls.zig").dynContainerName;
const emitDynObjCall = @import("dynamic_calls.zig").emitDynObjCall;
const dynObjCandidates = @import("dynamic_calls.zig").dynObjCandidates;
const calleeIsFuncValue = @import("function_values.zig").calleeIsFuncValue;
const fnArityOk = @import("function_values.zig").fnArityOk;
const emitFuncValueCall = @import("function_values.zig").emitFuncValueCall;
const callbackTrampoline = @import("function_values.zig").callbackTrampoline;
const emitCallbackTrampolines = @import("function_values.zig").emitCallbackTrampolines;
const native_args = @import("native_args.zig");

/// A built-in module function (`math.gcd(a, b, c)`, already rewritten by
/// the module linker to its flat runtime symbol): bound by CPython's rule
/// (native_args.zig), each argument in the type of its parameter.
pub fn emitStdlibCall(self: *Codegen, c: ast.Call, mem: stdlib.Member, _: []const stdlib.ArgKind, scope: *Scope) CodegenError!void {
    if (try emitCopyHook(self, c, mem, scope)) return;
    return native_args.emitCall(self, native_args.Sig.ofMember(mem), .none, c, scope);
}

/// `copy.copy(o)` / `copy.deepcopy(o[, memo])` with `o` of a class that has
/// `__copy__` / `__deepcopy__`: that method (mono specialized it, with a
/// memo dict of any values), as the copy module calls it.
fn emitCopyHook(self: *Codegen, c: ast.Call, mem: stdlib.Member, scope: *Scope) CodegenError!bool {
    const deep = std.mem.eql(u8, mem.symbol, "__zy_copy_deepcopy_memo");
    if (!deep and !std.mem.eql(u8, mem.symbol, "__zy_copy_copy")) return false;
    if (c.args.len < 1 or c.kwargs.len != 0) return false;
    const t = self.typeOf(c.args[0]) orelse return false;
    if (t.kind != .instance or t.is_class_ref) return false;
    const hook = if (deep) "__deepcopy__" else "__copy__";
    for (self.m.methods.items) |mi| {
        if (!std.mem.eql(u8, mi.class_name, t.class_name) or !std.mem.eql(u8, mi.method_name, hook)) continue;
        const rw: exceptions.RaiseWrap = if (exceptions.methodRaises(self, mi.mangled_name)) try exceptions.raiseWrap(self) else .{};
        try self.ws("__zy_conv_as(@TypeOf(");
        try self.emitExpr(c.args[0], scope);
        try self.w("), {s}{s}(", .{ rw.prefix, mi.mangled_name });
        try self.emitExpr(c.args[0], scope);
        if (deep) {
            try self.ws(", ");
            if (c.args.len >= 2) try self.emitExpr(c.args[1], scope) else try self.ws("ZyDict(ZyAny, ZyAny).init()");
        }
        try self.w("){s})", .{rw.suffix});
        return true;
    }
    return false;
}


/// `render_texture(ren, tex, FRect(0, 0, w, h))`: el objeto (o la lista, o la
/// cadena) recién construido que solo existe como argumento. Si la función no
/// se queda ese parámetro (`paramEscapes`/`strParamEscapes`), muere al volver
/// de la llamada, como en Python un temporal sin más referencias. Hasta ahora
/// no lo soltaba nadie. Pasárselo a C cuenta como no retenerlo, igual que con
/// ctypes: un temporal pasado a C no sobrevive a la llamada.
pub fn emitCallWithTransientArgs(self: *Codegen, node: *Node, scope: *Scope) CodegenError!bool {
    const c = node.data.call;
    if (c.callee.kind != .identifier) return false;
    if (c.kwargs.len != 0 or c.star_args != null or c.star_kwargs != null) return false;
    const mangled = c.callee.data.identifier.name;
    const pe = self.param_escapes orelse return false;
    if (!pe.contains(mangled)) return false;
    var any = false;
    const drop = try self.arena.alloc(bool, c.args.len);
    for (c.args, 0..) |arg, i| {
        drop[i] = false;
        if (arg.kind == .identifier or arg.kind == .string_literal) continue;
        const t = self.typeOf(arg) orelse continue;
        const fresh = stmt_mod.freshInstancePub(self, arg, t) or stmt_mod.freshContainerPub(self, arg, t) or
            stmt_mod.freshStringPub(self, arg, t);
        if (!fresh) continue;
        // Una clase por valor no tiene nada que soltar.
        if (t.kind == .instance and classes_mod.isValueClass(self, t.class_name)) continue;
        const escapes = if (t.kind == .string)
            stmt_mod.strParamEscapesPub(self, mangled, i)
        else
            stmt_mod.paramEscapes(self, mangled, i);
        if (escapes) continue;
        drop[i] = true;
        any = true;
    }
    if (!any) return false;
    const id = self.tmp_counter;
    self.tmp_counter += 1;
    // Todos los argumentos se evalúan en orden a constantes: el orden de
    // evaluación no cambia, y la llamada se emite como siempre sobre ellas.
    try self.w("(__tc{d}: {{ ", .{id});
    const saved = try self.arena.alloc(Node, c.args.len);
    const names = try self.arena.alloc([]const u8, c.args.len);
    for (c.args, 0..) |arg, i| {
        names[i] = try std.fmt.allocPrint(self.arena, "__ta{d}_{d}", .{ id, i });
        try self.w("const {s} = ", .{names[i]});
        try self.emitExpr(arg, scope);
        try self.ws("; ");
    }
    for (c.args, 0..) |arg, i| {
        saved[i] = arg.*;
        arg.* = .{ .kind = .identifier, .line = saved[i].line, .col = saved[i].col, .type_id = saved[i].type_id, .data = .{ .identifier = .{ .name = names[i] } } };
    }
    defer for (c.args, 0..) |arg, i| {
        arg.* = saved[i];
    };
    try self.w("const __tr{d} = ", .{id});
    try emitCall(self, node, scope);
    try self.ws("; ");
    for (c.args, 0..) |_, i| {
        if (drop[i]) try self.w("__zy_free_value({s}); ", .{names[i]}) else try self.w("_ = &{s}; ", .{names[i]});
    }
    try self.w("break :__tc{d} __tr{d}; }})", .{ id, id });
    return true;
}
