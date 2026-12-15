//! Arguments of a call: `*args`/`**kwargs` collectors, defaults (shared
//! mutable defaults), keyword matching, coercion to the parameter's type,
//! and choosing the function specialization for given argument types.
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
const emitStdlibCall = @import("stdlib_calls.zig").emitStdlibCall;
const emitCallWithTransientArgs = @import("stdlib_calls.zig").emitCallWithTransientArgs;
const emitCall = @import("../call.zig").emitCall;
const emitMethodCall = @import("method_calls.zig").emitMethodCall;
const emitNamedCall = @import("builtin_calls.zig").emitNamedCall;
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
const emitDynContainerCall = @import("dynamic_calls.zig").emitDynContainerCall;
const dynContainerName = @import("dynamic_calls.zig").dynContainerName;
const emitDynObjCall = @import("dynamic_calls.zig").emitDynObjCall;
const dynObjCandidates = @import("dynamic_calls.zig").dynObjCandidates;
const calleeIsFuncValue = @import("function_values.zig").calleeIsFuncValue;
const fnArityOk = @import("function_values.zig").fnArityOk;
const emitFuncValueCall = @import("function_values.zig").emitFuncValueCall;
const callbackTrampoline = @import("function_values.zig").callbackTrampoline;
const emitCallbackTrampolines = @import("function_values.zig").emitCallbackTrampolines;

/// True if a function definition declares a `*args` and/or `**kwargs` param.
pub fn hasVariadicParams(params: []const ast.Param) bool {
    for (params) |p| {
        if (p.is_vararg or p.is_kwarg) return true;
    }
    return false;
}


/// Emit the arguments for a call to a variadic function. Fixed leading params
/// receive the explicit positional/keyword args; the `*args` collector is built
/// as a `ZyList(E)` from the extra positional args (and any caller `*it`); the
/// `**kwargs` collector is built as a `ZyDict([]const u8, V)` from the keyword
/// args (and any caller `**dict`). The list/dict element types come from the
/// resolved instance parameter types.
pub fn emitVariadicArgs(self: *Codegen, c: anytype, fd: *Node, scope: *Scope, bind: ?u32) CodegenError!void {
    const params = fd.data.function_def.params;

    // Resolve the called instance to read its concrete parameter types.
    var inst_params: []const mono.ParamBinding = &.{};
    if (c.callee.kind == .identifier) {
        const mangled = c.callee.data.identifier.name;
        for (self.m.instances.items) |inst| {
            if (std.mem.eql(u8, inst.mangled_name, mangled)) {
                inst_params = inst.params;
                break;
            }
        }
    }
    return emitBoundArgs(self, c, params, inst_params, scope, bind);
}

/// Whether a call to a function of the program with `params` is bound only
/// when it runs (`beginBind`): its `*xs` / `**d` give arguments known then,
/// or it leaves out a parameter that has no default, gives more positional
/// arguments than it takes or a keyword it does not name (Python's TypeError,
/// raised when it runs).
pub fn needsBind(c: anytype, params: []const ast.Param) bool {
    if (c.star_args != null or c.star_kwargs != null) return true;
    var npos: usize = 0;
    var star = false;
    var dstar = false;
    for (params) |p| {
        if (p.is_vararg) star = true else if (p.is_kwarg) dstar = true else if (!p.kw_only and !star) npos += 1;
    }
    if (c.args.len > npos and !star) return true;
    for (c.kwargs) |kw| {
        const named = for (params) |p| {
            if (!p.is_vararg and !p.is_kwarg and !p.pos_only and std.mem.eql(u8, p.name, kw.name)) break true;
        } else false;
        if (!named and !dstar) return true;
    }
    var pi: usize = 0;
    for (params) |p| {
        if (p.is_vararg or p.is_kwarg) continue;
        defer pi += 1;
        if (p.default != null) continue;
        if (!p.kw_only and pi < c.args.len) continue;
        const given = for (c.kwargs) |kw| {
            if (!p.pos_only and std.mem.eql(u8, p.name, kw.name)) break true;
        } else false;
        if (!given) return true;
    }
    return false;
}

/// A call bound when it runs (`needsBind`), before the call itself: its
/// `*xs` (`__zbaN`, a slice) and `**d` (`__zbkN`) taken once, and Python's
/// binding of all its arguments to `params` (`__zbsN`, runtime
/// `__zy_bind_call`), whose TypeError is raised there as any exception is.
/// `(__zbN: { ...; break :__zbN <the call>; })`: `endBind` closes it. The
/// call's arguments then come from it (`emitBoundArgs`). Null when the
/// call needs none.
/// `qual` is the function's qualified name (`C.m`), `linked` the program's
/// name of it or of its class (`zy_json__dumps`), for its module. `recv`:
/// `params[0]` takes the object (or class) the method is called on, an
/// argument the call gives first, as Python counts it (`__zbsN` is then the
/// slots of the others).
pub fn beginBind(self: *Codegen, c: anytype, params: []const ast.Param, recv: bool, qual: []const u8, linked: []const u8, scope: *Scope) CodegenError!?u32 {
    const off: usize = if (recv and params.len > 0) 1 else 0;
    if (!needsBind(c, params[off..])) return null;
    const n: u32 = @intCast(self.tmp_counter);
    self.tmp_counter += 1;
    try self.w("(__zb{d}: {{ ", .{n});
    // With a `**d`: the arguments written before it, first (`f(d.pop("a"),
    // **d)` takes `d` after the pop), as Python evaluates them.
    if (c.star_kwargs != null) {
        var tmps = std.ArrayList(*Node).empty;
        for (c.args, 0..) |arg, i| {
            switch (arg.kind) {
                .identifier, .int_literal, .float_literal, .string_literal, .bool_literal, .none_literal => continue,
                else => {},
            }
            if (self.chain_temps.contains(arg)) continue;
            const tn = try std.fmt.allocPrint(self.arena, "__zbp{d}_{d}", .{ n, i });
            try self.w("const {s} = ", .{tn});
            try self.emitExpr(arg, scope);
            try self.w("; _ = &{s}; ", .{tn});
            try self.chain_temps.put(self.arena, arg, tn);
            try tmps.append(self.arena, arg);
        }
        if (tmps.items.len > 0) try self.bind_arg_temps.put(self.arena, n, tmps.items);
    }
    if (c.star_args) |sa| {
        try self.w("const __zba{d} = __zy_as_slice(", .{n});
        try self.emitExpr(sa, scope);
        try self.w("); _ = &__zba{d}; ", .{n});
    }
    if (c.star_kwargs) |sk| {
        try self.w("const __zbk{d} = ", .{n});
        try self.emitExpr(sk, scope);
        try self.w("; _ = &__zbk{d}; ", .{n});
    }
    // The signature, as `__zy_bind_rt` reads it.
    var npos: usize = 0;
    var pos_only: usize = 0;
    var star: ?usize = null;
    var dstar: ?usize = null;
    for (params, 0..) |p, i| {
        if (p.is_vararg) star = i else if (p.is_kwarg) dstar = i else if (!p.kw_only and star == null) npos += 1;
        if (p.pos_only) pos_only = i + 1;
    }
    const rw: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null) try exceptions.raiseWrap(self) else .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
    // (`zy_<module>__<name>`: a module's; anything else the program's.)
    const module: []const u8 = if (std.mem.startsWith(u8, linked, "zy_")) if (std.mem.indexOfPos(u8, linked, 4, "__")) |k| linked[3..k] else "__main__" else "__main__";
    try self.w("const __zbs{d} = {s}__zy_bind_call(&__ZyRtSig{{ .name = \"{s}\", .module = \"{s}\", .names = &.{{", .{ n, rw.prefix, qual, module });
    for (params, 0..) |p, i| try self.w("{s}\"{s}\"", .{ if (i > 0) ", " else "", p.name });
    try self.ws(" }, .defaults = &.{");
    for (params, 0..) |p, i| try self.w("{s}{}", .{ if (i > 0) ", " else "", p.default != null });
    try self.w(" }}, .pos_only = {d}, .npos = {d}", .{ pos_only, npos });
    if (star) |x| try self.w(", .star = {d}", .{x});
    if (dstar) |x| try self.w(", .dstar = {d}", .{x});
    try self.w(" }}, {d}, &.{{", .{c.args.len + off});
    for (c.kwargs, 0..) |kw, i| try self.w("{s}\"{s}\"", .{ if (i > 0) ", " else "", kw.name });
    try self.ws(" }, ");
    if (c.star_args != null) try self.w("__zba{d}", .{n}) else try self.ws("null");
    try self.ws(", ");
    if (c.star_kwargs != null) try self.w("__zbk{d}", .{n}) else try self.ws("null");
    try self.w("){s}[{d}..]; _ = &__zbs{d}; break :__zb{d} ", .{ rw.suffix, off, n, n });
    return n;
}

/// Closes `beginBind`.
pub fn endBind(self: *Codegen, bind: ?u32) CodegenError!void {
    if (bind != null) try self.ws("; })");
    if (bind) |b| if (self.bind_arg_temps.fetchRemove(b)) |kv| for (kv.value) |arg| {
        _ = self.chain_temps.remove(arg);
    };
}

/// The parameter `i` no argument written in the call gives, in its type:
/// from the binding (`beginBind`), or its default.
fn emitBoundParam(self: *Codegen, bind: ?u32, i: usize, p: ast.Param, pty: ?*Type, scope: *Scope) CodegenError!void {
    const b = bind orelse {
        // (Bound when it is compiled: `needsBind` saw it has a default.)
        if (p.default == null) return CodegenError.UnsupportedConstruct;
        return emitParamDefault(self, p, pty, scope);
    };
    const tyn = if (pty != null and pty.?.kind != .unknown) try types.zigTypeName(self.arena, pty.?) else "ZyAny";
    if (p.default == null) {
        // (A parameter with no default: the binding gave it, or raised.)
        try self.w("__zy_conv_as({s}, __zbs{d}[{d}].?)", .{ tyn, b, i });
        return;
    }
    try self.w("(if (__zbs{d}[{d}]) |__zv| __zy_conv_as({s}, __zv) else ", .{ b, i, tyn });
    try emitParamDefault(self, p, pty, scope);
    try self.ws(")");
}

/// Los argumentos de una llamada a algo con `*args`/`**kwargs`, repartidos
/// como Python: `params` y `inst_params` ya sin `self` en un método. `bind`:
/// the call's binding when it runs (`beginBind`).
pub fn emitBoundArgs(self: *Codegen, c: anytype, params: []const ast.Param, inst_params: []const mono.ParamBinding, scope: *Scope, bind: ?u32) CodegenError!void {

    // Number of fixed positional params before the first collector.
    var fixed: usize = 0;
    for (params) |p| {
        if (p.is_vararg or p.is_kwarg) break;
        fixed += 1;
    }

    var emitted: usize = 0;

    // 1. Fixed positional params: explicit positional args, then keyword args
    //    matched by name, then what the binding gives (`*xs`, `**d`) or
    //    defaults.
    var i: usize = 0;
    while (i < fixed) : (i += 1) {
        if (emitted > 0) try self.ws(", ");
        const fpty: ?*Type = if (i < inst_params.len) inst_params[i].ty else null;
        if (i < c.args.len) {
            try self.emitCoerced(c.args[i], fpty, scope);
        } else {
            var found = false;
            for (c.kwargs) |kw| {
                if (!params[i].pos_only and std.mem.eql(u8, kw.name, params[i].name)) {
                    try self.emitCoerced(kw.value, fpty, scope);
                    found = true;
                    break;
                }
            }
            if (!found) try emitBoundParam(self, bind, i, params[i], fpty, scope);
        }
        emitted += 1;
    }
    // The items of `*args` the fixed parameters took.
    const star_skip: usize = if (fixed > c.args.len) fixed - c.args.len else 0;

    // 2. El resto, en el orden de la firma (`a, *args, b, **kw`): el
    //    colector de `*args`, los solo-por-nombre y el de `**kwargs`.
    for (params, 0..) |p, pi| {
        if (pi < fixed) continue;
        if (emitted > 0) try self.ws(", ");
        emitted += 1;
        if (p.is_vararg) {
            // `*args`: una ZyList(E) con los posicionales de más.
            // A collector typed dynamic (another call gave it other
            // items): a list of dynamic values, boxed.
            const dyn_coll = pi < inst_params.len and inst_params[pi].ty.kind == .dynamic;
            const et = blk: {
                if (dyn_coll) break :blk "ZyAny";
                if (pi < inst_params.len) {
                    const pty = inst_params[pi].ty;
                    if (pty.kind == .list and pty.elem != null) {
                        break :blk try types.zigTypeName(self.arena, pty.elem.?);
                    }
                }
                break :blk "ZyInt";
            };
            const et_ty: ?*Type = if (!dyn_coll and pi < inst_params.len and inst_params[pi].ty.kind == .list) inst_params[pi].ty.elem else null;
            const n = self.tmp_counter;
            self.tmp_counter += 1;
            if (dyn_coll) try self.ws("ZyAny.from(");
            try self.w("__vablk{d}: {{ var __va{d} = ZyList({s}).init(); ", .{ n, n, et });
            var ai = fixed;
            while (ai < c.args.len) : (ai += 1) {
                try self.w("__va{d}.append(", .{n});
                try coll.emitElemTyped(self, c.args[ai], std.mem.eql(u8, et, "ZyAny"), et_ty, scope);
                try self.ws("); ");
            }
            // The items of `*xs` the fixed parameters did not take.
            if (c.star_args != null) if (bind) |b| {
                try self.w("for (__zba{d}[@min({d}, __zba{d}.len)..]) |__se{d}| __va{d}.append(__zy_conv_as({s}, __se{d})); ", .{ b, star_skip, b, n, n, et, n });
            };
            try self.w("__va{d}.is_tuple = true; break :__vablk{d} __va{d}; }}", .{ n, n, n });
            if (dyn_coll) try self.ws(")");
            continue;
        }
        if (p.is_kwarg) {
            // `**kwargs`: un ZyDict con los argumentos por nombre que no son
            // de ningún parámetro.
            // `**kw: Any`: a parameter of no fixed type, given the dict as a
            // dynamic value (its values dynamic too).
            const kw_dyn = pi < inst_params.len and inst_params[pi].ty.kind == .dynamic;
            const vt = blk: {
                if (kw_dyn) break :blk "ZyAny";
                if (pi < inst_params.len) {
                    const pty = inst_params[pi].ty;
                    if (pty.kind == .dict and pty.elem != null) {
                        break :blk try types.zigTypeName(self.arena, pty.elem.?);
                    }
                }
                break :blk "ZyInt";
            };
            // Its keys: strings, or values of any type when the function
            // holds it as a dict of any items (`settleArgs`).
            const kt = blk: {
                if (!kw_dyn and pi < inst_params.len) {
                    const pty = inst_params[pi].ty;
                    if (pty.kind == .dict and pty.key != null) break :blk try types.zigTypeName(self.arena, pty.key.?);
                }
                break :blk "[]const u8";
            };
            const key_any = std.mem.eql(u8, kt, "ZyAny");
            const n = self.tmp_counter;
            self.tmp_counter += 1;
            if (kw_dyn) try self.ws("ZyAny.from(");
            try self.w("__kwblk{d}: {{ var __kw{d} = ZyDict({s}, {s}).init(); ", .{ n, n, kt, vt });
            // In the order of the call: the names written before `**d`,
            // its entries, then the names after it.
            for (0..2) |pass| {
                for (c.kwargs) |kw| {
                    var named = false;
                    for (params) |q| {
                        // (A positional-only name stays in `**kw`.)
                        if (!q.is_vararg and !q.is_kwarg and !q.pos_only and std.mem.eql(u8, q.name, kw.name)) named = true;
                    }
                    if (named) continue;
                    const after = if (c.star_kwargs) |sk| (kw.value.line > sk.line or (kw.value.line == sk.line and kw.value.col > sk.col)) else false;
                    if (after != (pass == 1)) continue;
                    try self.w("__kw{d}.put({s}\"{s}\"{s}, ", .{ n, if (key_any) "ZyAny.from(" else "", kw.name, if (key_any) ")" else "" });
                    // (In the type of the dict's values.)
                    const want: ?*types.Type = if (pi < inst_params.len and inst_params[pi].ty.kind == .dict) inst_params[pi].ty.elem else null;
                    try coll.emitElemTyped(self, kw.value, std.mem.eql(u8, vt, "ZyAny"), want, scope);
                    try self.ws("); ");
                }
                if (pass == 0) if (c.star_kwargs != null) if (bind) |b| {
                    // A runtime dict's entries, but those a parameter takes
                    // by its name.
                    try self.w("__kw{d}.update(__zbk{d}); ", .{ n, b });
                    for (params) |q| if (!q.is_vararg and !q.is_kwarg and !q.pos_only) try self.w("_ = __kw{d}.pop({s}\"{s}\"{s}); ", .{ n, if (key_any) "ZyAny.from(" else "", q.name, if (key_any) ")" else "" });
                };
            }
            try self.w("_ = &__kw{d}; break :__kwblk{d} __kw{d}; }}", .{ n, n, n });
            if (kw_dyn) try self.ws(")");
            continue;
        }
        // Solo-por-nombre (detrás de `*args` o de un `*` suelto).
        const kpty: ?*Type = if (pi < inst_params.len) inst_params[pi].ty else null;
        var found = false;
        for (c.kwargs) |kw| {
            if (std.mem.eql(u8, kw.name, p.name)) {
                try self.emitCoerced(kw.value, kpty, scope);
                found = true;
                break;
            }
        }
        if (!found) try emitBoundParam(self, bind, pi, p, kpty, scope);
    }
}


/// Whether the call's `**kw` (a dict) may hold the parameter `name`.
fn starKwMayHold(self: *Codegen, c: anytype, name: []const u8, scope: *Scope) bool {
    const sk = c.star_kwargs orelse return false;
    if (sk.kind == .dict) return false;
    const t = (if (sk.kind == .identifier) scope.lookup(sk.data.identifier.name) else null) orelse self.typeOf(sk) orelse return false;
    return t.kind == .dict and kwMayHold(self, sk, name);
}

/// A parameter no argument named: its entry of the call's `**kw` (`by_kw`)
/// or its default.
fn emitKwOrDefault(self: *Codegen, c: anytype, p: ast.Param, pty: ?*Type, tyn: []const u8, by_kw: bool, scope: *Scope) CodegenError!void {
    if (by_kw) {
        try self.w("__zy_kwonly_or({s}, ", .{tyn});
        try self.emitExpr(c.star_kwargs.?, scope);
        try self.w(", \"{s}\", ", .{p.name});
        if (p.default != null) try emitParamDefault(self, p, pty, scope) else try self.w("@as({s}, undefined)", .{tyn});
        try self.ws(")");
        return;
    }
    try emitParamDefault(self, p, pty, scope);
}

/// Can the `**kwargs` passed on hold `name` (what mono recorded)?
pub fn kwMayHold(self: *Codegen, sk: *Node, name: []const u8) bool {
    if (sk.kind != .identifier) return true;
    for (self.cur_params) |b| if (std.mem.eql(u8, b.name, sk.data.identifier.name)) {
        const k = self.m.kw_keys.get(@intFromPtr(b.name.ptr)) orelse return true;
        return k.any or k.has(name);
    };
    return true;
}

/// ¿Es el valor por defecto un objeto mutable (`[]`, `{}`, `set()`, una
/// comprensión)? Python lo crea una vez y lo comparte entre llamadas.
pub fn sharedDefault(p: ast.Param) bool {
    if (p.fresh_default) return false;
    const d = p.default orelse return false;
    return switch (d.kind) {
        .list, .dict, .set, .list_comp, .dict_comp, .set_comp => true,
        .call => blk: {
            const c = d.data.call;
            if (c.callee.kind != .identifier) break :blk false;
            const n = c.callee.data.identifier.name;
            break :blk std.mem.eql(u8, n, "list") or std.mem.eql(u8, n, "dict") or
                std.mem.eql(u8, n, "set") or std.mem.eql(u8, n, "bytearray");
        },
        else => false,
    };
}


/// El valor por defecto de un parámetro en una llamada. Uno mutable es el
/// mismo objeto en todas las llamadas (`def fib(n, memo={})`): una variable
/// global que se inicializa la primera vez que hace falta.
pub fn emitParamDefault(self: *Codegen, p: ast.Param, ty: ?*Type, scope: *Scope) CodegenError!void {
    const d = p.default.?;
    // A closure's default: the one it keeps, evaluated when it was made.
    if (self.dflt_recv) |dr| {
        const ps: []const ast.Param = switch (dr.node.kind) {
            .lambda_expr => dr.node.data.lambda_expr.params,
            .function_def => dr.node.data.function_def.params,
            else => &.{},
        };
        for (ps, 0..) |q, i| if (q.default == d and @import("../lambda.zig").keepsDefault(dr.node, i)) {
            if (ty) |t| return self.w("__zy_conv_as({s}, {s}.__dflt{d})", .{ try types.zigTypeName(self.arena, t), dr.recv, i });
            return self.w("{s}.__dflt{d}", .{ dr.recv, i });
        };
    }
    const t = ty orelse return self.emitCoerced(d, null, scope);
    if (!sharedDefault(p) or t.kind == .unknown or t.kind == .dynamic) return self.emitCoerced(d, ty, scope);
    const tn = try types.zigTypeName(self.arena, t);
    if (std.mem.indexOf(u8, tn, "anytype") != null) return self.emitCoerced(d, ty, scope);
    const did = try self.dflt_ids.getOrPut(self.arena, d);
    if (!did.found_existing) did.value_ptr.* = self.dflt_ids.count() - 1;
    const gname = try std.fmt.allocPrint(self.arena, "__zy_dflt_{d}_{x}", .{ did.value_ptr.*, std.hash.Wyhash.hash(0, tn) });
    if (!self.dflt_seen.contains(gname)) {
        try self.dflt_seen.put(self.arena, gname, {});
        try self.dflt_decls.print(self.arena, "var {s}: ?{s} = null;\n", .{ gname, tn });
    }
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("(__df{d}: {{ if ({s} == null) {s} = ", .{ n, gname, gname });
    try self.emitCoerced(d, ty, scope);
    try self.w("; break :__df{d} {s}.?; }})", .{ n, gname });
}


/// `None` sin tipo propio: el literal, o un opcional de nada (`?void`).
pub fn isNoneLike(t: *const Type) bool {
    if (t.kind == .none) return true;
    if (t.kind == .optional) {
        const e = t.elem orelse return true;
        return e.kind == .none or e.kind == .void or e.kind == .unknown;
    }
    return false;
}


// ── Llamadas a través de un valor función ─────────────────────────
