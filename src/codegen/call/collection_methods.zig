//! Methods of `list`, `dict`, `set`, `tuple` and of the `collections`
//! types (`deque`, `Counter`, `defaultdict`, `OrderedDict`).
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
const emitDynContainerCall = @import("dynamic_calls.zig").emitDynContainerCall;
const dynContainerName = @import("dynamic_calls.zig").dynContainerName;
const emitDynObjCall = @import("dynamic_calls.zig").emitDynObjCall;
const dynObjCandidates = @import("dynamic_calls.zig").dynObjCandidates;
const calleeIsFuncValue = @import("function_values.zig").calleeIsFuncValue;
const fnArityOk = @import("function_values.zig").fnArityOk;
const emitFuncValueCall = @import("function_values.zig").emitFuncValueCall;
const callbackTrampoline = @import("function_values.zig").callbackTrampoline;
const emitCallbackTrampolines = @import("function_values.zig").emitCallbackTrampolines;

/// Los métodos que añaden `collections.deque`, `Counter` y `OrderedDict` a
/// la lista y al dict, con sus argumentos opcionales.
pub fn emitCollectionsMethod(self: *Codegen, recv: *Node, recv_ty: *Type, mname: []const u8, args: []*Node, kwargs: []const ast.KwArg, scope: *Scope) CodegenError!bool {
    const eq = std.mem.eql;
    // `t.count(v)` / `t.index(v)` de una tupla fija.
    if (recv_ty.kind == .tuple and args.len == 1 and (eq(u8, mname, "count") or eq(u8, mname, "index"))) {
        const is_index = eq(u8, mname, "index");
        const wrap = if (is_index) try exceptions.wrapFor(self, "ValueError") else null;
        if (wrap) |wr| try self.ws(wr.prefix);
        try self.w("__zy_tuple_{s}{s}(", .{ mname, if (wrap != null) "_try" else "" });
        try self.emitExpr(recv, scope);
        try self.ws(", ");
        try self.emitExpr(args[0], scope);
        try self.ws(")");
        if (wrap) |wr| try self.ws(wr.suffix);
        return true;
    }
    // `r.count(v)` / `r.index(v)` of a range.
    if (recv_ty.kind == .range and args.len == 1 and (eq(u8, mname, "count") or eq(u8, mname, "index"))) {
        const is_index = eq(u8, mname, "index");
        const wrap = if (is_index) try exceptions.wrapFor(self, "ValueError") else null;
        if (wrap) |wr| try self.ws(wr.prefix);
        try self.emitExpr(recv, scope);
        try self.w(".{s}{s}(", .{ mname, if (wrap != null) "_try" else "" });
        try self.emitExpr(args[0], scope);
        try self.ws(")");
        if (wrap) |wr| try self.ws(wr.suffix);
        return true;
    }
    const kwv = struct {
        fn f(kws: []const ast.KwArg, name: []const u8) ?*Node {
            for (kws) |kw| if (std.mem.eql(u8, kw.name, name)) return kw.value;
            return null;
        }
    }.f;
    if (recv_ty.kind == .list) {
        if (eq(u8, mname, "rotate")) {
            try self.ws("@constCast(&");
            try self.emitExpr(recv, scope);
            try self.ws(").rotate(");
            if (args.len >= 1) try self.emitAsI64(args[0], scope) else try self.ws("1");
            try self.ws(")");
            return true;
        }
        if (eq(u8, mname, "popleft")) {
            const wrap = try exceptions.wrapFor(self, "IndexError");
            if (wrap) |wr| try self.w("({s}", .{wr.prefix});
            try self.ws("@constCast(&");
            try self.emitExpr(recv, scope);
            try self.ws(if (wrap != null) ").popleftTry()" else ").popleft()");
            if (wrap) |wr| try self.w("{s})", .{wr.suffix});
            return true;
        }
        return false;
    }
    if (recv_ty.kind != .dict) return false;
    if (eq(u8, mname, "most_common")) {
        try self.ws("@constCast(&");
        try self.emitExpr(recv, scope);
        try self.ws(").most_common(");
        const n = if (args.len >= 1) args[0] else kwv(kwargs, "n");
        if (n) |x| {
            if (x.kind == .none_literal) try self.ws("null") else {
                try self.ws("@as(?i64, ");
                try self.emitAsI64(x, scope);
                try self.ws(")");
            }
        } else try self.ws("null");
        try self.ws(")");
        return true;
    }
    if (eq(u8, mname, "move_to_end")) {
        try self.ws("@constCast(&");
        try self.emitExpr(recv, scope);
        try self.ws(").move_to_end(");
        if (args.len >= 1) try coll.emitLookupKey(self, recv_ty, args[0], coll.isDynamicKey(recv_ty), scope);
        try self.ws(", ");
        const last = if (args.len >= 2) args[1] else kwv(kwargs, "last");
        if (last) |l| try self.emitTruthy(l, scope) else try self.ws("true");
        try self.ws(")");
        return true;
    }
    if (eq(u8, mname, "popitem") and (args.len >= 1 or kwargs.len >= 1)) {
        const last = if (args.len >= 1) args[0] else kwv(kwargs, "last").?;
        try self.ws("@constCast(&");
        try self.emitExpr(recv, scope);
        try self.ws(").popitemLast(");
        try self.emitTruthy(last, scope);
        try self.ws(")");
        return true;
    }
    if (eq(u8, mname, "subtract")) {
        try self.ws("@constCast(&");
        try self.emitExpr(recv, scope);
        try self.ws(").subtract(");
        if (args.len >= 1) {
            if (self.typeOf(args[0])) |at| {
                if (at.kind == .dict) try self.emitExpr(args[0], scope) else try emitIterArg(self, args[0], scope);
            } else try self.emitExpr(args[0], scope);
        }
        try self.ws(")");
        return true;
    }
    if (eq(u8, mname, "update") and args.len >= 1) {
        // Un iterable que no es un dict (`Counter.update("abc")`).
        if (self.typeOf(args[0])) |at| if (at.kind != .dict) {
            // (Items that are no pairs: the ValueError / TypeError.)
            const uwrap = try exceptions.wrapFor(self, exceptions.methodExc(.dict, mname, args.len));
            if (uwrap) |wr| try self.w("({s}", .{wr.prefix});
            try self.ws("@constCast(&");
            try self.emitExpr(recv, scope);
            try self.ws(if (uwrap != null) ").updateTry(" else ").update(");
            try emitIterArg(self, args[0], scope);
            try self.ws(")");
            if (uwrap) |wr| try self.w("{s})", .{wr.suffix});
            return true;
        };
    }
    if (eq(u8, mname, "elements") or eq(u8, mname, "total")) {
        try self.ws("@constCast(&");
        try self.emitExpr(recv, scope);
        try self.w(").{s}()", .{mname});
        return true;
    }
    return false;
}


pub fn emitCollectionMethod(self: *Codegen, recv: *Node, recv_ty_in: *Type, mname: []const u8, args: []*Node, kwargs: []const ast.KwArg, scope: *Scope) CodegenError!bool {
    // El tipo de la variable manda sobre el que quedó anotado en este nodo: un
    // `append` posterior puede haber ensanchado el elemento, y entonces los
    // `append` anteriores tienen que coaccionar al tipo nuevo. Sin esto, el
    // primero metía un `ZyInt` en una lista que ya era de `ZyAny`.
    var recv_ty = recv_ty_in;
    if (recv.kind == .identifier) {
        if (scope.lookup(recv.data.identifier.name)) |st| {
            if (st.kind == recv_ty_in.kind) recv_ty = st;
        } else {
            // Un global del módulo leído en una función: el tipo con que se
            // declara, el de su asignación de nivel de módulo (que el
            // monomorfizador retipa si un `append` posterior lo ensancha).
            const nm = recv.data.identifier.name;
            for (self.m.program_top) |st| {
                if (st.kind != .assign or st.data.assign.target_node != null) continue;
                if (!std.mem.eql(u8, st.data.assign.target, nm)) continue;
                if (self.typeOf(st.data.assign.value)) |gt| {
                    if (gt.kind == recv_ty_in.kind) recv_ty = gt;
                }
                break;
            }
        }
    }
    if (try emitCollectionsMethod(self, recv, recv_ty, mname, args, kwargs, scope)) return true;
    switch (recv_ty.kind) {
        .list => {
            // `xs.__setitem__(i, v)` / `xs.__delitem__(i)` called by name:
            // `xs[i] = v` / `del xs[i]` (None).
            if (std.mem.eql(u8, mname, "__setitem__") and args.len == 2 and recv_ty.elem != null) {
                try self.ws("@constCast(&");
                try self.emitExpr(recv, scope);
                try self.ws(").set(__zy_i64(");
                try self.emitExpr(args[0], scope);
                try self.ws("), ");
                try self.emitCoerced(args[1], recv_ty.elem.?, scope);
                try self.ws(")");
                return true;
            }
            if (std.mem.eql(u8, mname, "__delitem__") and args.len == 1) {
                const n = self.tmp_counter;
                self.tmp_counter += 1;
                try self.w("__dl{d}: {{ _ = @constCast(&", .{n});
                try self.emitExpr(recv, scope);
                try self.ws(").delAt(__zy_i64(");
                try self.emitExpr(args[0], scope);
                try self.w(")); break :__dl{d} {{}}; }}", .{n});
                return true;
            }
            // All list methods dispatch on the ZyList(T) receiver. Wrap the
            // receiver in @constCast so const locals can call mutating methods.
            const known = std.mem.eql(u8, mname, "append") or
                std.mem.eql(u8, mname, "extend") or
                std.mem.eql(u8, mname, "insert") or
                std.mem.eql(u8, mname, "remove") or
                std.mem.eql(u8, mname, "clear") or
                std.mem.eql(u8, mname, "copy") or
                std.mem.eql(u8, mname, "index") or
                std.mem.eql(u8, mname, "count") or
                std.mem.eql(u8, mname, "sort") or
                std.mem.eql(u8, mname, "reverse") or
                std.mem.eql(u8, mname, "pop");
            if (!known) return false;

            // `x.f.clear()` sobre una lista dueña de sus cadenas
            // (owned_elems.zig): las suelta antes de vaciarla.
            if (std.mem.eql(u8, mname, "clear") and args.len == 0) {
                if (self.owned_elems) |oe| {
                    if (owned_elems_mod.fieldKey(self, recv)) |k| {
                        if (oe.contains(k)) {
                            try self.ws("__zy_clear_str_list(@constCast(&");
                            try self.emitExpr(recv, scope);
                            try self.ws("))");
                            return true;
                        }
                    }
                }
            }

            // `xs.sort(key=f, reverse=True)`: los argumentos van por nombre, y
            // la ruta genérica de abajo solo emite los posicionales, así que
            // antes se ordenaba ignorando ambos en silencio.
            if (std.mem.eql(u8, mname, "sort")) {
                const keyf = kwargOf(kwargs, "key");
                const rev = kwargOf(kwargs, "reverse");
                if (keyf != null or rev != null) {
                    // A key that raises under a `try`: the exception goes there.
                    const kt = if (keyf) |kf| exceptions.keyLambdaTry(self, kf) else false;
                    // (A key function that gives the list items while it is
                    // sorted: Python's ValueError, where the program catches it.)
                    const vw: ?exceptions.RaiseWrap = if (keyf != null and !kt) try exceptions.wrapFor(self, "ValueError") else null;
                    const kw: exceptions.RaiseWrap = if (kt) try exceptions.raiseWrap(self) else vw orelse .{};
                    try self.ws(kw.prefix);
                    defer self.ws(kw.suffix) catch {};
                    try self.ws("@constCast(&");
                    try self.emitExpr(recv, scope);
                    if (keyf) |kf| {
                        try self.ws(if (kt) ").sortKeyTry(" else if (vw != null) ").sortKeyChecked(" else ").sortKey(");
                        try emitCallableArg(self, kf, scope);
                        try self.ws(", ");
                    } else {
                        try self.ws(").sortRev(");
                    }
                    if (rev) |rv| try self.emitTruthy(rv, scope) else try self.ws("false");
                    try self.ws(")");
                    return true;
                }
            }

            // `pop()` with no args maps to ZyList.pop(); `pop(i)` to popAt(i).
            const zig_method = if (std.mem.eql(u8, mname, "pop") and args.len >= 1)
                "popAt"
            else if (std.mem.eql(u8, mname, "index") and args.len >= 2)
                "indexIn"
            else
                mname;
            // `remove`/`index`/`pop` lanzan: forma capturable si hace falta.
            const native = self.nodeIsNativeIntList(recv);
            // `xs.pop()` on a native-int list returns raw `i64`; box it back to
            // `ZyInt` so callers always observe the exact Python `int` type.
            const box_pop = native and std.mem.eql(u8, mname, "pop");
            if (box_pop) try self.ws("ZyInt.fromI64(");
            defer if (box_pop) self.ws(")") catch {};
            const lwrap = try exceptions.wrapFor(self, exceptions.methodExc(.list, mname, args.len));
            if (lwrap) |wr| try self.w("({s}", .{wr.prefix});
            defer if (lwrap) |wr| self.w("{s})", .{wr.suffix}) catch {};

            try self.ws("@constCast(&");
            try self.emitExpr(recv, scope);
            try self.w(").{s}{s}(", .{ zig_method, if (lwrap != null) "Try" else "" });
            // `insert(i, v)` and `popAt(i)` take an i64 index; coerce ZyInt
            // index arguments to i64 for the runtime signature.
            // When the receiver is an unboxed native-int list, element
            // arguments (append/insert value) are emitted as native i64 to
            // match the `ZyList(i64)` storage; otherwise as ZyInt values.
            // When the list stores dynamic (ZyAny) elements, value arguments
            // (append/insert/remove/count/index) are boxed into ZyAny.
            const dyn = coll.isDynamicElem(recv_ty);
            if (std.mem.eql(u8, mname, "insert")) {
                if (args.len >= 1) try self.emitAsI64(args[0], scope);
                if (args.len >= 2) {
                    try self.ws(", ");
                    if (native) try self.emitAsI64(args[1], scope) else try coll.emitElem(self, args[1], dyn, scope);
                }
            } else if (std.mem.eql(u8, mname, "pop") and args.len >= 1) {
                // (Caught: a Python int that is no C index is the
                // OverflowError of `popAtTry`.)
                if (lwrap != null) try self.emitExpr(args[0], scope) else try self.emitAsI64(args[0], scope);
            } else if (native and std.mem.eql(u8, mname, "append") and args.len == 1) {
                try self.emitAsI64(args[0], scope);
            } else if (std.mem.eql(u8, mname, "append") or std.mem.eql(u8, mname, "insert")) {
                // El elemento que entra se coacciona al tipo de la lista.
                for (args, 0..) |arg, i| {
                    if (i > 0) try self.ws(", ");
                    const want: ?*Type = if (std.mem.eql(u8, mname, "insert") and i == 0) null else recv_ty.elem;
                    if (want == null) {
                        try coll.emitElemTyped(self, arg, dyn, want, scope);
                        continue;
                    }
                    // In the element type as emitted (the inferred one may
                    // differ for a field seen from a subclass copy).
                    try self.ws("__zy_conv_as(__zy_ListElemT(@TypeOf(");
                    try self.emitExpr(recv, scope);
                    try self.ws(")), ");
                    try coll.emitElemTyped(self, arg, dyn, want, scope);
                    try self.ws(")");
                }
            } else if (!native and args.len >= 1 and (std.mem.eql(u8, mname, "remove") or
                std.mem.eql(u8, mname, "index") or std.mem.eql(u8, mname, "count")))
            {
                // The value in the element type as emitted (the inferred one
                // may differ for a field seen from a subclass copy).
                for (args, 0..) |arg, i| {
                    if (i > 0) try self.ws(", ");
                    // (`index(v, start, stop)`: the bounds as integers.)
                    if (i > 0 and std.mem.eql(u8, mname, "index")) {
                        try self.emitExpr(arg, scope);
                        continue;
                    }
                    if (i > 0) {
                        try coll.emitElem(self, arg, dyn, scope);
                        continue;
                    }
                    try self.ws("__zy_conv_as(__zy_ListElemT(@TypeOf(");
                    try self.emitExpr(recv, scope);
                    try self.ws(")), ");
                    try coll.emitElem(self, arg, dyn, scope);
                    try self.ws(")");
                }
                if (std.mem.eql(u8, mname, "index") and args.len == 2) try self.ws(", null");
            } else {
                for (args, 0..) |arg, i| {
                    if (i > 0) try self.ws(", ");
                    try coll.emitElem(self, arg, dyn, scope);
                }
                if (std.mem.eql(u8, mname, "index") and args.len == 2) try self.ws(", null");
            }
            try self.ws(")");
            return true;
        },
        .dict => {
            // Box key/value arguments into ZyAny when the dict stores dynamic
            // keys/values.
            const dyn_k = coll.isDynamicKey(recv_ty);
            const dyn_v = coll.isDynamicElem(recv_ty);
            if (std.mem.eql(u8, mname, "get")) {
                // `d.get(m.group(1))`: an optional key, None never matches.
                if (args.len == 1 and !dyn_k) if (self.typeOf(args[0])) |kt| if (kt.kind == .optional and recv_ty.key != null and kt.elem != null and kt.elem.?.eql(recv_ty.key.?)) {
                    const n = self.tmp_counter;
                    self.tmp_counter += 1;
                    try self.w("(__ogk{d}: {{ const __ok{d} = ", .{ n, n });
                    try self.emitExpr(args[0], scope);
                    try self.w("; break :__ogk{d} if (__ok{d}) |__okv{d}| ", .{ n, n, n });
                    try self.emitExpr(recv, scope);
                    try self.w(".get(__okv{d}) else null; }})", .{n});
                    return true;
                };
                // `d.get(k, other)` with a default of another type: dynamic.
                if (args.len >= 2 and !dyn_v) if (self.typeOf(args[1])) |dt| if (recv_ty.elem) |vt| if (dt.kind != .unknown and dt.kind != .none and
                    vt.kind != .unknown and vt.kind != .dynamic and !dt.eql(vt) and !(dt.isNumeric() and vt.isNumeric() and (dt.kind == .float) == (vt.kind == .float)) and
                    // (An optional of the values' type, or values that may be
                    // None holding the default's: `orelse` takes it.)
                    !(dt.kind == .optional and (dt.elem == null or dt.elem.?.eql(vt))) and !(vt.kind == .optional and (vt.elem == null or vt.elem.?.eql(dt))))
                {
                    const n = self.tmp_counter;
                    self.tmp_counter += 1;
                    try self.w("(__dg{d}: {{ if (", .{n});
                    try self.emitExpr(recv, scope);
                    try self.ws(".get(");
                    try coll.emitLookupKey(self, recv_ty, args[0], dyn_k, scope);
                    try self.w(")) |__dgv{d}| break :__dg{d} ZyAny.from(__dgv{d}); break :__dg{d} ZyAny.from(", .{ n, n, n, n });
                    try self.emitExpr(args[1], scope);
                    try self.ws("); })");
                    return true;
                };
                // d.get(k) -> ?V ; d.get(k, default) -> V (default on miss).
                // `d.get(k, None)`: the value or None, as `d.get(k)`.
                if (args.len >= 2 and args[1].kind == .none_literal and !dyn_v) {
                    try self.emitExpr(recv, scope);
                    try self.ws(".get(");
                    try coll.emitLookupKey(self, recv_ty, args[0], dyn_k, scope);
                    try self.ws(")");
                    return true;
                }
                if (args.len >= 2) {
                    try self.ws("(");
                    try self.emitExpr(recv, scope);
                    try self.ws(".get(");
                    try coll.emitLookupKey(self, recv_ty, args[0], dyn_k, scope);
                    try self.ws(") orelse ");
                    // The default as a value of the dict (a dict nothing
                    // fills holds values of any type).
                    const dflt_none = if (self.typeOf(args[1])) |dt| dt.kind == .none or dt.kind == .optional else false;
                    const v_opt = recv_ty.elem != null and recv_ty.elem.?.kind == .optional;
                    if (dyn_v) {
                        try coll.emitElem(self, args[1], dyn_v, scope);
                    } else if (dflt_none and !v_opt) {
                        // A default that may be None (`fb=None`, `fb: str |
                        // None`): the value or it, the optional `get` gives.
                        try self.ws("__zy_conv_as(@TypeOf(");
                        try self.emitExpr(recv, scope);
                        try self.ws(".get(");
                        try coll.emitLookupKey(self, recv_ty, args[0], dyn_k, scope);
                        try self.ws(")), ");
                        try self.emitExpr(args[1], scope);
                        try self.ws(")");
                    } else {
                        try self.ws("__zy_conv_as(__zy_DictValT(@TypeOf(");
                        try self.emitExpr(recv, scope);
                        try self.ws(")), ");
                        try self.emitExpr(args[1], scope);
                        try self.ws(")");
                    }
                    try self.ws(")");
                } else {
                    // Values that are optionals themselves: a missing key and
                    // a stored None are the same None (`??T` is `?T`).
                    const opt_v = recv_ty.elem != null and recv_ty.elem.?.kind == .optional;
                    if (opt_v) try self.ws("(");
                    try self.emitExpr(recv, scope);
                    try self.ws(".get(");
                    if (args.len >= 1) try coll.emitLookupKey(self, recv_ty, args[0], dyn_k, scope);
                    try self.ws(")");
                    if (opt_v) try self.ws(" orelse null)");
                }
                return true;
            }
            if (std.mem.eql(u8, mname, "keys") or std.mem.eql(u8, mname, "values") or std.mem.eql(u8, mname, "items")) {
                // A live view of the dict (`ZyDictView`). Going through it in
                // a `for` does not come here: `tryEmitDictIterFor` walks the
                // dict itself.
                try self.ws("(");
                try self.emitExpr(recv, scope);
                try self.w(").view(.{s})", .{mname});
                return true;
            }
            if (std.mem.eql(u8, mname, "pop")) {
                // `d.pop(k, default)` devuelve `default` si falta la clave;
                // `d.pop(k)` lanza KeyError.
                if (args.len >= 2 and !dyn_v) if (self.typeOf(args[1])) |dt| if (recv_ty.elem) |vt| if (dt.kind != .unknown and dt.kind != .none and
                    vt.kind != .unknown and vt.kind != .dynamic and !dt.eql(vt) and !(dt.isNumeric() and vt.isNumeric() and (dt.kind == .float) == (vt.kind == .float)) and
                    // (An optional of the values' type, or values that may be
                    // None holding the default's: `orelse` takes it.)
                    !(dt.kind == .optional and (dt.elem == null or dt.elem.?.eql(vt))) and !(vt.kind == .optional and (vt.elem == null or vt.elem.?.eql(dt))))
                {
                    // A default of another type: the result is dynamic.
                    const n = self.tmp_counter;
                    self.tmp_counter += 1;
                    try self.w("(__dp{d}: {{ if (@constCast(&", .{n});
                    try self.emitExpr(recv, scope);
                    try self.ws(").pop(");
                    try coll.emitLookupKey(self, recv_ty, args[0], dyn_k, scope);
                    try self.w(")) |__dpv{d}| break :__dp{d} ZyAny.from(__dpv{d}); break :__dp{d} ZyAny.from(", .{ n, n, n, n });
                    try self.emitExpr(args[1], scope);
                    try self.ws("); })");
                    return true;
                };
                if (args.len >= 2) {
                    try self.ws("(@constCast(&");
                    try self.emitExpr(recv, scope);
                    try self.ws(").pop(");
                    try coll.emitLookupKey(self, recv_ty, args[0], dyn_k, scope);
                    try self.ws(") orelse ");
                    try coll.emitElem(self, args[1], dyn_v, scope);
                    try self.ws(")");
                    return true;
                }
                const dwrap = try exceptions.wrapFor(self, "KeyError");
                if (dwrap) |wr| try self.w("({s}", .{wr.prefix});
                try self.ws("@constCast(&");
                try self.emitExpr(recv, scope);
                try self.ws(if (dwrap != null) ").popKeyTry(" else ").popKey(");
                if (args.len >= 1) try coll.emitLookupKey(self, recv_ty, args[0], dyn_k, scope);
                try self.ws(")");
                if (dwrap) |wr| try self.w("{s})", .{wr.suffix});
                return true;
            }
            if (std.mem.eql(u8, mname, "popitem")) {
                const dwrap = try exceptions.wrapFor(self, "KeyError");
                if (dwrap) |wr| try self.w("({s}", .{wr.prefix});
                try self.ws("@constCast(&");
                try self.emitExpr(recv, scope);
                try self.ws(if (dwrap != null) ").popitemTry()" else ").popitem()");
                if (dwrap) |wr| try self.w("{s})", .{wr.suffix});
                return true;
            }
            // `d.__setitem__(k, v)` (`dict.__setitem__(self, k, v)` in a
            // class derived from dict): `d[k] = v`.
            if (std.mem.eql(u8, mname, "__setitem__") and args.len == 2) {
                try self.ws("@constCast(&");
                try self.emitExpr(recv, scope);
                try self.ws(").put(");
                const hk = try coll.hashedOpen(self, self.typeOf(args[0]));
                try coll.emitElem(self, args[0], dyn_k, scope);
                try coll.hashedClose(self, hk, "dict key");
                try self.ws(", ");
                try coll.emitElem(self, args[1], dyn_v, scope);
                try self.ws(")");
                return true;
            }
            if (std.mem.eql(u8, mname, "setdefault")) {
                try self.ws("@constCast(&");
                try self.emitExpr(recv, scope);
                try self.ws(").setdefault(");
                if (args.len >= 1) {
                    const hk = try coll.hashedOpen(self, self.typeOf(args[0]));
                    try coll.emitElem(self, args[0], dyn_k, scope);
                    try coll.hashedClose(self, hk, "dict key");
                }
                try self.ws(", ");
                if (args.len >= 2) try coll.emitElem(self, args[1], dyn_v, scope) else try self.ws("null");
                try self.ws(")");
                return true;
            }
            if (std.mem.eql(u8, mname, "update")) {
                // `d.update(b=2)`: each keyword is a key (after the mapping).
                if (kwargs.len > 0) {
                    const n = self.tmp_counter;
                    self.tmp_counter += 1;
                    try self.w("__du{d}: {{ const __d = @constCast(&", .{n});
                    try self.emitExpr(recv, scope);
                    try self.ws("); ");
                    if (args.len >= 1) {
                        try self.ws("__d.update(");
                        try self.emitExpr(args[0], scope);
                        try self.ws("); ");
                    }
                    for (kwargs) |kw| {
                        try self.ws("__d.put(");
                        if (dyn_k) try self.w("ZyAny.from(@as([]const u8, \"{s}\"))", .{kw.name}) else try self.w("\"{s}\"", .{kw.name});
                        try self.ws(", ");
                        try coll.emitElemTyped(self, kw.value, dyn_v, recv_ty.elem, scope);
                        try self.ws("); ");
                    }
                    try self.w("break :__du{d}; }}", .{n});
                    return true;
                }
                // (Items that are no pairs: the ValueError / TypeError.)
                const uwrap = try exceptions.wrapFor(self, exceptions.methodExc(.dict, mname, args.len));
                if (uwrap) |wr| try self.w("({s}", .{wr.prefix});
                try self.ws("@constCast(&");
                try self.emitExpr(recv, scope);
                try self.ws(if (uwrap != null) ").updateTry(" else ").update(");
                if (args.len >= 1) try self.emitExpr(args[0], scope);
                try self.ws(")");
                if (uwrap) |wr| try self.w("{s})", .{wr.suffix});
                return true;
            }
            if (std.mem.eql(u8, mname, "clear")) {
                try self.ws("@constCast(&");
                try self.emitExpr(recv, scope);
                try self.ws(").clear()");
                return true;
            }
            if (std.mem.eql(u8, mname, "copy")) {
                try self.emitExpr(recv, scope);
                try self.ws(".copy()");
                return true;
            }
            if (std.mem.eql(u8, mname, "contains")) {
                try self.emitExpr(recv, scope);
                try self.ws(".contains(");
                if (args.len >= 1) try coll.emitElem(self, args[0], dyn_k, scope);
                try self.ws(")");
                return true;
            }
            return false;
        },
        .set => {
            // When the receiver is an unboxed native-int set, element arguments
            // (`add`/`contains`/...) are emitted as native i64 to match the
            // `ZySet(i64)` storage; otherwise as ZyInt values.
            const native = self.nodeIsNativeIntSet(recv);
            const dyn = coll.isDynamicElem(recv_ty);
            // Mutating element methods that take a single value argument.
            if (std.mem.eql(u8, mname, "add") or std.mem.eql(u8, mname, "contains") or
                std.mem.eql(u8, mname, "remove") or std.mem.eql(u8, mname, "discard"))
            {
                const swrap = try exceptions.wrapFor(self, exceptions.methodExc(.set, mname, args.len));
                if (swrap) |wr| try self.w("({s}", .{wr.prefix});
                try self.ws("@constCast(&");
                try self.emitExpr(recv, scope);
                try self.w(").{s}{s}(", .{ mname, if (swrap != null) "Try" else "" });
                if (args.len >= 1) {
                    if (native)
                        try self.emitAsI64(args[0], scope)
                    else if (!std.mem.eql(u8, mname, "add"))
                        try coll.emitLookupKey(self, recv_ty, args[0], dyn, scope)
                    else {
                        const hk = try coll.hashedOpen(self, self.typeOf(args[0]));
                        try coll.emitElem(self, args[0], dyn, scope);
                        try coll.hashedClose(self, hk, "set element");
                    }
                }
                try self.ws(")");
                if (swrap) |wr| try self.w("{s})", .{wr.suffix});
                return true;
            }
            // No-argument mutators / accessors.
            if (std.mem.eql(u8, mname, "pop") or std.mem.eql(u8, mname, "clear")) {
                const swrap = try exceptions.wrapFor(self, exceptions.methodExc(.set, mname, args.len));
                if (swrap) |wr| try self.w("({s}", .{wr.prefix});
                try self.ws("@constCast(&");
                try self.emitExpr(recv, scope);
                try self.w(").{s}{s}()", .{ mname, if (swrap != null) "Try" else "" });
                if (swrap) |wr| try self.w("{s})", .{wr.suffix});
                return true;
            }
            if (std.mem.eql(u8, mname, "copy")) {
                try self.emitExpr(recv, scope);
                try self.ws(".copy()");
                return true;
            }
            // Set algebra: take another set/iterable, return a fresh set.
            if (std.mem.eql(u8, mname, "union") or std.mem.eql(u8, mname, "intersection") or
                std.mem.eql(u8, mname, "difference") or std.mem.eql(u8, mname, "symmetric_difference"))
            {
                const widen_recv = (std.mem.eql(u8, mname, "union") or std.mem.eql(u8, mname, "symmetric_difference")) and
                    args.len > 0 and blk: {
                    const re = recv_ty.elem orelse break :blk false;
                    if (re.kind == .dynamic or re.kind == .unknown) break :blk false;
                    for (args) |a| {
                        const at = self.typeOf(a) orelse continue;
                        if (at.kind == .tuple) {
                            for (at.tuple_elems) |te| if (!te.eql(re)) break :blk true;
                            continue;
                        }
                        if (at.kind == .string) {
                            if (re.kind != .string) break :blk true;
                            continue;
                        }
                        const ae = if (at.kind == .set or at.kind == .list or at.kind == .generator) at.elem else if (at.kind == .dict) at.key else if (at.kind == .dynamic) at else null;
                        if (ae) |x| if (!x.eql(re)) break :blk true;
                    }
                    break :blk false;
                };
                if (widen_recv) try self.ws("__zy_conv_as(ZySet(ZyAny), ");
                try self.emitExpr(recv, scope);
                if (widen_recv) try self.ws(")");
                // `s.union()` with no other: a copy; with several, one
                // after another (`symmetric_difference` takes one).
                if (args.len == 0) {
                    try self.ws(".copy()");
                    return true;
                }
                for (args) |arg| {
                    // `union` is a Zig keyword; the runtime method is @"union".
                    if (std.mem.eql(u8, mname, "union")) {
                        try self.ws(".@\"union\"(");
                    } else {
                        try self.w(".{s}(", .{mname});
                    }
                    try self.ws("@constCast(&");
                    try self.emitExpr(arg, scope);
                    try self.ws("))");
                }
                return true;
            }
            // Predicates: take another set, return bool.
            if (std.mem.eql(u8, mname, "issubset") or std.mem.eql(u8, mname, "issuperset") or
                std.mem.eql(u8, mname, "isdisjoint"))
            {
                try self.emitExpr(recv, scope);
                try self.w(".{s}(", .{mname});
                if (args.len >= 1) {
                    try self.ws("@constCast(&");
                    try self.emitExpr(args[0], scope);
                    try self.ws(")");
                }
                try self.ws(")");
                return true;
            }
            return false;
        },
        .bytes, .bytearray => return emitBytesMethod(self, recv, recv_ty.kind == .bytearray, mname, args, kwargs, scope),
        else => return false,
    }
}
