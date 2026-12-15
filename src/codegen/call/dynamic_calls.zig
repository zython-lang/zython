//! Method calls on dynamic values (`ZyAny`): containers and objects whose
//! type is only known at run time.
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
const widen = @import("../widen.zig");
const coll = @import("../collections.zig");
const exceptions = @import("../exceptions.zig");
const asyncio_mod = @import("../asyncio.zig");
const reflect = @import("../reflect.zig");
const mono_instances = @import("../../mono/instances.zig");
const nogil_mod = @import("../nogil.zig");
const classes_mod = @import("../classes.zig");
const mono = @import("../../mono.zig");
const mono_classes = @import("../../mono/classes.zig");
const mono_types = @import("../../mono/types_resolve.zig");
const emitStringMethod = @import("string_methods.zig").emitStringMethod;
const native_args = @import("native_args.zig");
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
const calleeIsFuncValue = @import("function_values.zig").calleeIsFuncValue;
const fnArityOk = @import("function_values.zig").fnArityOk;
const emitFuncValueCall = @import("function_values.zig").emitFuncValueCall;
const callbackTrampoline = @import("function_values.zig").callbackTrampoline;
const emitCallbackTrampolines = @import("function_values.zig").emitCallbackTrampolines;

/// ¿Se llama a una función guardada en un valor (`h(x)`, `handlers[i](x)`,
/// `self.al_pulsar(x)`)?
/// `x.m(args)` con `x` dinámico y `m` que no es un método de `ZyAny`: una
/// rama por cada clase del programa con ese método especializado (el
/// monomorfizador lo hizo al ver la llamada) y por cada objeto del runtime
/// que lo tiene; se elige por la vtable del objeto. Si no es ninguno,
/// `AttributeError`. El resultado es dinámico. false: no aplica.
/// El método de un contenedor sobre un valor dinámico: el despacho lo hace el
/// propio `ZyAny`. `recv_zig`: el receptor ya como expresión Zig (si no,
/// se emite `recv`).
/// A method `bytes` has (not a dunder).
fn isBytesMethod(name: []const u8) bool {
    if (std.mem.startsWith(u8, name, "__")) return false;
    const ns = @import("../builtin_dir.zig").names("bytes") orelse return false;
    for (ns) |x| if (std.mem.eql(u8, x, name)) return true;
    return false;
}

pub fn emitDynContainerCall(self: *Codegen, recv_zig: ?[]const u8, recv: *Node, mname: []const u8, c: ast.Call, scope: *Scope) CodegenError!void {
    // Un método que no es de `ZyAny`: por nombre en ejecución (un objeto de
    // una extensión de C lo tiene; si no, AttributeError).
    const zyany_methods = [_][]const u8{ "append", "add", "insert", "pop", "get", "clear", "keys", "values", "items", "remove", "extend", "update" };
    // (`pop` with a default is not one of them: by name, below; nor a call
    // with keywords, `d.update(a=1)`, which `ZyAny`'s methods do not take.)
    const known = !(std.mem.eql(u8, mname, "pop") and c.args.len >= 2) and
        c.kwargs.len == 0 and c.star_args == null and c.star_kwargs == null and for (zyany_methods) |m| {
        if (std.mem.eql(u8, m, mname)) break true;
    } else false;
    if (!known) {
        // A method of `bytes` on a value that holds bytes: the same code as
        // on a `bytes` value (the static method), else by name.
        const star0 = c.star_args != null or c.star_kwargs != null;
        if (recv_zig == null and !star0 and isBytesMethod(mname)) {
            const n = self.tmp_counter;
            self.tmp_counter += 1;
            const rname = try std.fmt.allocPrint(self.arena, "__dr{d}", .{n});
            const bname = try std.fmt.allocPrint(self.arena, "__db{d}", .{n});
            try self.w("(__dbk{d}: {{ const {s}: ZyAny = ZyAny.from(", .{ n, rname });
            try self.emitExpr(recv, scope);
            try self.w("); if (__zy_any_bytes({s})) |{s}| {{ _ = &{s}; break :__dbk{d} ZyAny.from(", .{ rname, bname, bname, n });
            const bt = try self.store.mkBytes();
            var tid: u32 = 0;
            for (self.store.types.items, 0..) |t, i| if (t == bt) {
                tid = @intCast(i + 1);
                break;
            };
            const id_node = try self.arena.create(Node);
            id_node.* = .{ .kind = .identifier, .line = recv.line, .col = recv.col, .file = recv.file, .type_id = tid, .data = .{ .identifier = .{ .name = bname } } };
            var sc = Scope.initChild(self.arena, scope);
            try sc.put(bname, bt);
            if (!try emitBytesMethod(self, id_node, false, mname, c.args, c.kwargs, &sc)) {
                try self.w("__zy_dyn_callmethod_try({s}, \"{s}\", .{{}}, __zy_kwdict(.{{}}))", .{ bname, mname });
            }
            try self.w("); }} break :__dbk{d} ", .{n});
            try emitDynContainerCall(self, rname, recv, mname, c, scope);
            try self.ws("; })");
            return;
        }
        const wrap = try exceptions.wrapForAny(self);
        if (wrap) |wr| try self.ws(wr.prefix);
        // `*xs`/`**d`, or `str.format` (which takes keywords): the call is
        // put together at run time.
        const star = c.star_args != null or c.star_kwargs != null or std.mem.eql(u8, mname, "format");
        try self.w("__zy_dyn_callmethod{s}{s}(", .{ if (star) "_star" else "", if (wrap != null) "_try" else "" });
        if (recv_zig) |z| try self.ws(z) else try self.emitExpr(recv, scope);
        try self.w(", \"{s}\", .{{", .{mname});
        for (c.args, 0..) |arg, i| {
            if (i > 0) try self.ws(", ");
            try widen.emitAsAny(self, arg, scope);
        }
        try self.ws("}, ");
        if (star) {
            if (c.star_args) |sa| try self.emitExpr(sa, scope) else try self.ws("null");
            try self.ws(", ");
        }
        try self.ws("__zy_kwdict(.{");
        for (c.kwargs, 0..) |kw, i| {
            if (i > 0) try self.ws(", ");
            try self.w(".{{ @as([]const u8, \"{s}\"), ", .{kw.name});
            try widen.emitAsAny(self, kw.value, scope);
            try self.ws(" }");
        }
        try self.ws("})");
        if (star) {
            try self.ws(", ");
            if (c.star_kwargs) |sk| try self.emitExpr(sk, scope) else try self.ws("null");
        }
        try self.ws(")");
        if (wrap) |wr| try self.ws(wr.suffix);
        return;
    }
    // `d.pop(k)` y `xs.pop(i)` toman argumento; `xs.pop()` no.
    const eff = dynContainerName(mname, c.args.len);
    // `keys`/`values`/`items` dan listas tipadas: como valor dinámico.
    const wrap = std.mem.eql(u8, mname, "keys") or std.mem.eql(u8, mname, "values") or std.mem.eql(u8, mname, "items");
    if (wrap) try self.ws("ZyAny.from(");
    defer if (wrap) self.ws(")") catch {};
    // (A form that raises: to the handler, or out.)
    const raises = std.mem.endsWith(u8, eff, "Try");
    const rw: exceptions.RaiseWrap = if (!raises) .{ .prefix = "", .suffix = "" } else if (self.cur_can_raise or self.cur_try_label != null) try exceptions.raiseWrap(self) else .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
    try self.ws(rw.prefix);
    defer self.ws(rw.suffix) catch {};
    // (As a dynamic value: what this node emits may be the typed container
    // another specialization gave it, `ZyAny.from` a view of the same one.)
    if (recv_zig) |z| try self.ws(z) else {
        try self.ws("ZyAny.from(");
        try self.emitExpr(recv, scope);
        try self.ws(")");
    }
    try self.w(".{s}{s}(", .{ eff, if (wrap) "View" else "" });
    for (c.args, 0..) |arg, i| {
        if (i > 0) try self.ws(", ");
        try widen.emitAsAny(self, arg, scope);
    }
    try self.ws(")");
    // `d.get(k, por_defecto)`: el segundo argumento es el valor si falta.
    if (std.mem.eql(u8, mname, "get") and c.args.len >= 2) {
        try self.ws(" orelse ZyAny.from(");
        try self.emitExpr(c.args[1], scope);
        try self.ws(")");
    }
}


pub fn dynContainerName(mname: []const u8, nargs: usize) []const u8 {
    // (`pop`, `remove`, `add`, which may raise: their forms that do, caught where the call is.)
    if (std.mem.eql(u8, mname, "pop")) return if (nargs >= 1) "popAtTry" else "popTry";
    if (std.mem.eql(u8, mname, "remove")) return "removeTry";
    if (std.mem.eql(u8, mname, "add")) return "addTry";
    return mname;
}


/// `x.m(args)` with `x` dynamic: a call of the dispatch function of this
/// method and call shape (`emitDynObjChain`), emitted once and shared by
/// every call that needs the same one: a chain per call costs calls ×
/// classes.
pub fn emitDynObjCall(self: *Codegen, node: *Node, recv: *Node, mname: []const u8, c: ast.Call, scope: *Scope) CodegenError!bool {
    // Sin ninguna rama de objeto posible, el camino de siempre.
    if (!try dynObjCandidates(self, mname, c)) return false;
    // The arguments as the function's parameters (`__da<i>`, `__dk<i>`),
    // with their types.
    var sc = Scope.initChild(self.arena, scope);
    const args2 = try self.arena.alloc(*Node, c.args.len);
    for (c.args, 0..) |arg, i| {
        const nm = try std.fmt.allocPrint(self.arena, "__da{d}", .{i});
        const id = try self.arena.create(Node);
        id.* = .{ .kind = .identifier, .line = arg.line, .col = arg.col, .file = arg.file, .type_id = arg.type_id, .data = .{ .identifier = .{ .name = nm } } };
        args2[i] = id;
        try sc.put(nm, self.typeOf(arg) orelse try self.store.mkDynamic());
    }
    const kwargs2 = try self.arena.alloc(ast.KwArg, c.kwargs.len);
    for (c.kwargs, 0..) |kw, i| {
        const nm = try std.fmt.allocPrint(self.arena, "__dk{d}", .{i});
        const id = try self.arena.create(Node);
        id.* = .{ .kind = .identifier, .line = kw.value.line, .col = kw.value.col, .file = kw.value.file, .type_id = kw.value.type_id, .data = .{ .identifier = .{ .name = nm } } };
        kwargs2[i] = .{ .name = kw.name, .value = id };
        try sc.put(nm, self.typeOf(kw.value) orelse try self.store.mkDynamic());
    }
    var c2 = c;
    c2.args = args2;
    c2.kwargs = kwargs2;
    // `*xs` and `**d`: parameters too (`__dsa`, `__dsk`), bound in each
    // branch by Python's rule (`beginBind`).
    const stars = [2]?*Node{ c.star_args, c.star_kwargs };
    const star_names = [2][]const u8{ "__dsa", "__dsk" };
    var star_ids: [2]?*Node = .{ null, null };
    for (stars, 0..) |st, i| if (st) |sx| {
        const id = try self.arena.create(Node);
        id.* = .{ .kind = .identifier, .line = sx.line, .col = sx.col, .file = sx.file, .type_id = sx.type_id, .data = .{ .identifier = .{ .name = star_names[i] } } };
        star_ids[i] = id;
        try sc.put(star_names[i], self.typeOf(sx) orelse try self.store.mkDynamic());
    };
    c2.star_args = star_ids[0];
    c2.star_kwargs = star_ids[1];
    // The chain, as the body of a function that raises (what a method
    // raises goes out of it; the call decides where).
    const saved_out = self.out;
    const saved_counter = self.tmp_counter;
    const saved_can_raise = self.cur_can_raise;
    const saved_try = self.cur_try_label;
    const saved_flag = self.cur_try_flag;
    const saved_id = self.cur_try_id;
    const saved_fatal = self.raise_fatal;
    self.out = std.ArrayList(u8).empty;
    self.tmp_counter = 0;
    self.cur_can_raise = true;
    self.cur_try_label = null;
    self.cur_try_flag = null;
    self.cur_try_id = null;
    self.raise_fatal = false;
    try emitDynObjChain(self, node, recv, mname, c2, &sc);
    const body = self.out.items;
    const used = self.tmp_counter;
    self.out = saved_out;
    self.tmp_counter = @max(saved_counter, used);
    self.cur_can_raise = saved_can_raise;
    self.cur_try_label = saved_try;
    self.cur_try_flag = saved_flag;
    self.cur_try_id = saved_id;
    self.raise_fatal = saved_fatal;
    const key = try std.fmt.allocPrint(self.arena, "{d}:{d}:{}:{}:{s}", .{ c.args.len, c.kwargs.len, c.star_args != null, c.star_kwargs != null, body });
    const fname = self.dm_fns.get(key) orelse blk: {
        const nm = try std.fmt.allocPrint(self.arena, "__zy_dm{d}_{s}", .{ self.dm_fns.count(), mname });
        try self.dm_fns.put(self.arena, key, nm);
        var d = &self.dflt_decls;
        try d.print(self.arena, "fn {s}(__dself: ZyAny", .{nm});
        for (0..c.args.len) |i| try d.print(self.arena, ", __da{d}: anytype", .{i});
        for (0..c.kwargs.len) |i| try d.print(self.arena, ", __dk{d}: anytype", .{i});
        for (stars, 0..) |st, i| if (st != null) try d.print(self.arena, ", {s}: anytype", .{star_names[i]});
        try d.appendSlice(self.arena, ") __zy_RErr!ZyAny {\n    @setEvalBranchQuota(1000000);\n");
        for (0..c.args.len) |i| try d.print(self.arena, "    _ = &__da{d};\n", .{i});
        for (0..c.kwargs.len) |i| try d.print(self.arena, "    _ = &__dk{d};\n", .{i});
        for (stars, 0..) |st, i| if (st != null) try d.print(self.arena, "    _ = &{s};\n", .{star_names[i]});
        try d.appendSlice(self.arena, "    return ");
        try d.appendSlice(self.arena, body);
        try d.appendSlice(self.arena, ";\n}\n");
        break :blk nm;
    };
    // The call: the receiver, then the arguments, as Python evaluates them.
    // Una llamada como sentencia (`void`) descarta el resultado.
    const rt = self.typeOf(node);
    const as_void = rt != null and (rt.?.kind == .void or rt.?.kind == .none);
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    const wrap = try exceptions.raiseWrap(self);
    if (as_void) try self.w("(__dmv{d}: {{ _ = ", .{n});
    try self.w("{s}{s}(ZyAny.from(", .{ wrap.prefix, fname });
    try self.emitExpr(recv, scope);
    try self.ws(")");
    // (A function as a value: as a value of any type, `ZyFn`, as it is
    // called when it runs.)
    const dyn_t = try self.store.mkDynamic();
    for (c.args) |arg| {
        try self.ws(", ");
        if (try emitFnValueArg(self, arg, dyn_t, scope)) continue;
        try self.emitExpr(arg, scope);
    }
    for (c.kwargs) |kw| {
        try self.ws(", ");
        if (try emitFnValueArg(self, kw.value, dyn_t, scope)) continue;
        try self.emitExpr(kw.value, scope);
    }
    for (stars) |st| if (st) |sx| {
        try self.ws(", ");
        try self.emitExpr(sx, scope);
    };
    try self.w("){s}", .{wrap.suffix});
    if (as_void) try self.w("; break :__dmv{d}; }})", .{n});
    return true;
}

/// The dispatch of `x.m(args)` on the object `__dself`: a branch for each
/// class of the program with the method specialized for these arguments
/// (the monomorphizer made it when it saw the call), and for each object
/// of the runtime that has it, chosen by the object's vtable. None of
/// them: `AttributeError`. The result is dynamic.
fn emitDynObjChain(self: *Codegen, node: *Node, recv: *Node, mname: []const u8, c: ast.Call, scope: *Scope) CodegenError!void {
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    // Cada rama: `open` + la llamada + `close`.
    const open = try std.fmt.allocPrint(self.arena, "break :__dm{d} ZyAny.from(", .{n});
    const close: []const u8 = ");";
    try self.w("__dm{d}: {{ const __o{d} = __dself; if (__o{d} == .obj) {{ const __vt{d} = __o{d}.obj.vt; _ = &__vt{d}; ", .{ n, n, n, n, n, n });
    // A name some objects hide their method by with an attribute of their
    // own (`file.write = write`, `methShadowed`): that attribute first.
    if (self.m.methNameShadowed(mname) and c.kwargs.len == 0 and c.star_args == null and c.star_kwargs == null) {
        try self.w("if (__ZyXattr.get(__o{d}, \"{s}\")) |__sv{d}| break :__dm{d} try __zy_dyn_call_try(__sv{d}, .{{ ", .{ n, mname, n, n, n });
        for (c.args, 0..) |a, i| {
            if (i > 0) try self.ws(", ");
            try self.emitExpr(a, scope);
        }
        try self.ws(" }); ");
    }
    // Clases del programa: the specialization the monomorphizer made in each
    // class for this call (`Node.fn_targets`).
    for (node.fn_targets) |t| {
        const mi = (self.m.methodNamed(t.spec) orelse continue).*;
        if (mi.is_static or mi.is_property) continue;
        const mnode = self.m.classMethod(mi.class_name, mname);
        // A classmethod (`case.tearDownClass()`, `type(x).make(v)`): called
        // without the object, on an object of the class or on the class
        // object itself.
        if (mi.is_class) {
            const cm_raises = exceptions.methodRaises(self, mi.mangled_name);
            const cm_prop = cm_raises and (self.cur_can_raise or self.cur_try_label != null);
            const crw: exceptions.RaiseWrap = if (cm_prop) try exceptions.raiseWrap(self) else .{};
            try self.w("if (__vt{d} == __zy_obj_vt({s}) or (__vt{d} == __zy_obj_vt(__ZyClassObj) and @as(*__ZyClassObj, @ptrCast(@alignCast(__o{d}.obj.ptr))).vt == __zy_obj_vt({s}))) {{ {s}", .{ n, mi.class_name, n, n, mi.class_name, open });
            // The arguments as the method takes them (`*values`, a default
            // of its own), bound as for any call of it.
            const cmps = mnode.?.data.function_def.params;
            const argsmod = @import("arguments.zig");
            const bind = try argsmod.beginBind(self, c, cmps, true, try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ codegen.Codegen.displayName(mi.class_name), mname }), mi.class_name, scope);
            try self.w("{s}{s}(", .{ crw.prefix, mi.mangled_name });
            const cips: []const mono.ParamBinding = if (mi.params.len == cmps.len and mi.params.len > 0) mi.params[1..] else mi.params;
            try argsmod.emitBoundArgs(self, c, cmps[1..], cips, scope, bind);
            try self.w("){s}", .{if (cm_prop) crw.suffix else if (cm_raises) " catch __zy_unhandled()" else ""});
            try argsmod.endBind(self, bind);
            try self.w("{s} }} ", .{close});
            continue;
        }
        const mangled = t.spec;
        const st = try self.paramTypeName(mi.params[0].ty);
        const by_ptr = st.len > 0 and st[0] == '*';
        const sname = if (by_ptr) st[1..] else st;
        // `__s{n}`: these blocks nest (`a._rescale(a.adjusted() + 1)`).
        // A method that raises: its exception goes to the caller's handler
        // (or up), as from a typed call.
        const m_raises = exceptions.methodRaises(self, mangled);
        const can_prop = m_raises and (self.cur_can_raise or self.cur_try_label != null);
        const rw: exceptions.RaiseWrap = if (can_prop) try exceptions.raiseWrap(self) else .{};
        try self.w("if (__vt{d} == __zy_obj_vt({s})) {{ const __s{d}: *{s} = @ptrCast(@alignCast(__o{d}.obj.ptr)); {s}", .{ n, sname, n, sname, n, open });
        const mps = mnode.?.data.function_def.params;
        const argsmod = @import("arguments.zig");
        var variadic = false;
        for (mps) |p| if (p.is_vararg or p.is_kwarg) {
            variadic = true;
        };
        if (variadic or argsmod.needsBind(c, mps[1..])) {
            // `*args`/`**kwargs`, or arguments that only fit when it runs:
            // bound by Python's rule (`beginBind`).
            const mi_params: []const mono.ParamBinding = if (self.m.methodNamed(mangled)) |cand| cand.params else &.{};
            const bind = try argsmod.beginBind(self, c, mps, true, try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ codegen.Codegen.displayName(mi.class_name), mname }), mi.class_name, scope);
            // (The receiver as the method takes it: a value class's
            // `__init__` takes it by pointer too.)
            try self.w("{s}{s}(__ze_self(@TypeOf({s}), __s{d}), ", .{ rw.prefix, mangled, mangled, n });
            try argsmod.emitBoundArgs(self, c, mps[1..], if (mi_params.len > 0) mi_params[1..] else mi_params, scope, bind);
            try self.w("){s}", .{if (can_prop) rw.suffix else if (m_raises) " catch __zy_unhandled()" else ""});
            try argsmod.endBind(self, bind);
        } else {
            try self.w("{s}{s}(__ze_self(@TypeOf({s}), __s{d})", .{ rw.prefix, mangled, mangled, n });
            // Each argument in the type of this specialization's parameter.
            for (c.args, 0..) |arg, ai| {
                try self.ws(", ");
                try self.w("__zy_native_arg(@TypeOf({s}), {d}, ", .{ mangled, ai + 1 });
                try self.emitExpr(arg, scope);
                try self.ws(")");
            }
            // Los parámetros que la llamada no da, con su valor por omisión
            // (en los tipos de esta especialización).
            const saved_tc = self.tail_chosen;
            self.tail_chosen = mangled;
            defer self.tail_chosen = saved_tc;
            try emitMethodTailArgs(self, mi.class_name, mname, c, 1, scope);
            try self.w("){s}", .{if (can_prop) rw.suffix else if (m_raises) " catch __zy_unhandled()" else ""});
        }
        try self.w("{s} }} ", .{close});
    }
    // Objetos del runtime que el programa usa (su tipo está en el almacén).
    while (self.store_classes_upto < self.store.types.items.len) : (self.store_classes_upto += 1) {
        const t = self.store.types.items[self.store_classes_upto];
        if (t.kind == .instance) try self.store_classes.put(self.arena, t.class_name, {});
    }
    for (stdlib.obj_types) |ot| {
        if (isStarCall(c)) break;
        if (!self.store_classes.contains(ot.name)) continue;
        // A typed pointer is one Zig type per element type: it goes by
        // name below (`__zy_rt_callmethod` knows every `ZyPtr(T)`).
        if (std.mem.eql(u8, ot.name, "__ZyPtr")) continue;
        // A task is one Zig type per result type (`*__ZyTask(T)`): a branch
        // for each the program makes.
        var tnames = std.ArrayList([]const u8).empty;
        if (std.mem.eql(u8, ot.name, "__ZyTask")) {
            var seen = std.StringHashMap(void).init(self.arena);
            for (self.store.types.items) |t| if (t.kind == .instance and t.elem != null and std.mem.eql(u8, t.class_name, "__ZyTask")) {
                const tn = try types.zigTypeName(self.arena, t);
                if ((try seen.getOrPut(tn)).found_existing) continue;
                try tnames.append(self.arena, tn);
            };
        } else try tnames.append(self.arena, ot.name);
        for (tnames.items) |tname| for (ot.methods) |om| {
            if (!std.mem.eql(u8, om.name, mname)) continue;
            const sig = native_args.Sig.ofMethod(om);
            // Por una variable, como en una llamada normal: los métodos que
            // cambian el objeto (`h.update`) lo cambian a través de ella.
            // (The object as the dynamic value holds it: a value it keeps,
            // or the object itself when the type is a pointer, a thread.)
            try self.w("if (__vt{d} == __zy_obj_vt({s})) {{ var __v{d}: {s} = __zy_rt_unbox({s}, __o{d}.obj.ptr); _ = &__v{d}; defer __zy_rt_rebox({s}, __o{d}.obj.ptr, __v{d}); ", .{ n, tname, n, tname, tname, n, n, tname, n, n });
            // Arguments this method cannot take (`bytes` into a text file):
            // a TypeError when it runs, not a program that does not build.
            const fits_mark = self.out.items.len;
            try self.w("if (comptime !__zy_native_fits(@TypeOf({s}), ", .{om.symbol});
            if (try native_args.emitArgTypes(self, sig, c, scope)) {
                try self.w(")) @panic(\"TypeError: {s}() argument of another type\"); ", .{mname});
            } else self.out.shrinkRetainingCapacity(fits_mark);
            try self.ws(open);
            try native_args.emitCall(self, sig, .{ .text = try std.fmt.allocPrint(self.arena, "__v{d}", .{n}) }, c, scope);
            try self.w("{s} }} ", .{close});
            break;
        };
    }
    // Any other object (one of a C extension, of the program without this
    // specialization, `bytes`...): the method by its name, which ends in
    // `AttributeError` itself.
    try self.w("{s}(try ", .{open});
    try emitByNameCall(self, try std.fmt.allocPrint(self.arena, "__o{d}", .{n}), mname, c, scope);
    try self.w("){s} }} ", .{close});
    // No es un objeto: el método de `ZyAny` si lo tiene (un contenedor; se
    // decide al compilar el Zig y la otra rama no se analiza).
    const eff = dynContainerName(mname, c.args.len);
    const recv_z = try std.fmt.allocPrint(self.arena, "__o{d}", .{n});
    // (Only with the arguments it takes: `m.get()` is not `d.get(k)`.)
    try self.w("if (comptime @hasDecl(ZyAny, \"{s}\") and @typeInfo(@TypeOf(@field(ZyAny, \"{s}\"))).@\"fn\".params.len == {d}) {s}", .{ eff, eff, c.args.len + 1, open });
    try emitDynContainerCall(self, recv_z, recv, mname, c, scope);
    // Otherwise the methods of a text, list or dict held in it (`p.split(sep)`
    // with `p` a dynamic text), by name at run time.
    // Raised like the `AttributeError` above: to the handler, or out.
    try self.w(") else {s}ZyAny.from((", .{open});
    try emitByNameCall(self, recv_z, mname, c, scope);
    try self.w(" catch {{ {s} }})){s} }}", .{ try asyncio_mod.failStmt(self), close });
}

/// A call with `*xs` or `**d`.
fn isStarCall(c: ast.Call) bool {
    return c.star_args != null or c.star_kwargs != null;
}

/// `x.m(args)` by the method's name when it runs, as an error union:
/// `__zy_dyn_callmethod_try`, or its `_star` form with `*xs`/`**d`.
fn emitByNameCall(self: *Codegen, recv_z: []const u8, mname: []const u8, c: ast.Call, scope: *Scope) CodegenError!void {
    const star = isStarCall(c);
    try self.w("__zy_dyn_callmethod{s}_try({s}, \"{s}\", .{{", .{ if (star) "_star" else "", recv_z, mname });
    for (c.args, 0..) |arg, i| {
        if (i > 0) try self.ws(", ");
        try widen.emitAsAny(self, arg, scope);
    }
    try self.ws("}, ");
    if (star) {
        if (c.star_args) |sa| try self.emitExpr(sa, scope) else try self.ws("null");
        try self.ws(", ");
    }
    try self.ws("__zy_kwdict(.{");
    for (c.kwargs, 0..) |kw, i| {
        if (i > 0) try self.ws(", ");
        try self.w(".{{ @as([]const u8, \"{s}\"), ", .{kw.name});
        try widen.emitAsAny(self, kw.value, scope);
        try self.ws(" }");
    }
    try self.ws("})");
    if (star) {
        try self.ws(", ");
        if (c.star_kwargs) |sk| try self.emitExpr(sk, scope) else try self.ws("null");
    }
    try self.ws(")");
}


/// ¿Hay alguna clase del programa o algún objeto del runtime con el método
/// `m` que tome los argumentos de la llamada `c`?
pub fn dynObjCandidates(self: *Codegen, mname: []const u8, c: ast.Call) CodegenError!bool {
    for (self.m.methods.items) |mi| {
        if (std.mem.eql(u8, mi.method_name, mname) and mono_types.methodCallFits(self.m.classMethod(mi.class_name, mname), c.args.len, c.kwargs, isStarCall(c))) return true;
    }
    // (An object of the runtime takes a `*xs` call by name.)
    if (isStarCall(c)) return false;
    for (stdlib.obj_types) |ot| for (ot.methods) |om| {
        if (std.mem.eql(u8, om.name, mname) and try native_args.fits(self.arena, native_args.Sig.ofMethod(om), c)) return true;
    };
    return false;
}

/// A function given as an argument to a method called by name: as a value
/// of any type (its `ZyFn`), called when it runs. False for anything else.
fn emitFnValueArg(self: *Codegen, arg: *Node, dyn_t: *Type, scope: *Scope) CodegenError!bool {
    if (self.typeOf(arg)) |at| if (at.kind == .func or at.kind == .closure or at.kind == .closure_union) {
        try self.emitCoerced(arg, dyn_t, scope);
        return true;
    };
    if (arg.kind == .identifier and scope.lookup(arg.data.identifier.name) == null) {
        const nm = arg.data.identifier.name;
        for (self.m.fn_values.items) |fv| if (std.mem.eql(u8, fv, try self.sanitizeIdent(nm))) {
            try self.w("__zy_conv_as(ZyAny, ZyFn.@\"{s}\")", .{fv});
            return true;
        };
    }
    return false;
}
