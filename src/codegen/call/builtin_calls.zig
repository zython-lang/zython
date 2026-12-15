//! Calls by name: closures in variables, class constructors and every
//! builtin function (`print`, `len`, `str`, `int`, `isinstance`, `open`,
//! `range`, `dict`, ...), each in its own `if` block.
//!
//! Part of `call.zig` (split from it; the index re-exports every name).

const std = @import("std");
const native_args = @import("native_args.zig");
const pybuiltins = @import("../../pybuiltins.zig");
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

/// A call to a closure (`f(args)` with `f` a name, `name_opt`, or a value
/// that holds one: a field, a function the class holds): its positional
/// arguments, `*xs` and keywords bound to its parameters, to the
/// specialization the call runs or its `call`.
pub fn emitClosureValueCall(self: *Codegen, node: *Node, vt: *Type, name_opt: ?[]const u8, scope: *Scope) CodegenError!void {
    const c = node.data.call;
    // The parameters' types of the specialization this call runs (mono
    // `closure_call_params`; the closure's type holds the last call's).
    const vparams_t: []*Type = self.m.closure_call_params.get(node) orelse vt.params;
    // If the closure being invoked is itself a captured free
    // variable (e.g. `fn(x)` inside a wrapper that captured `fn`),
    // it lives as a struct field and must be reached via `self.`.
    // (`__zy_unopt_ptr`: a closure held in an optional that was just
    // checked, `func` after `if func is None: ... else:`.)
    // A lambda that raises, under a `try` (or in a function that
    // raises): its `call_try`, so the exception goes there.
    const use_try = (self.cur_try_label != null or (self.cur_can_raise and !self.raise_fatal)) and exceptions.lambdaHasTry(self, vt);
    const try_wrap: exceptions.RaiseWrap = if (use_try) try exceptions.raiseWrap(self) else .{};
    // A variadic lambda or nested def (`lambda a, *args: ...`) given
    // keywords, `*xs` or `**d`, with `**kwargs`, or arguments that do not
    // fit: shared out as in any variadic call, bound when it runs
    // (`beginBind`).
    const vparams: ?[]ast.Param = blk: {
        if (vt.lambda_node) |ln| {
            const lam_node: *Node = @ptrCast(@alignCast(ln));
            if (lam_node.kind == .lambda_expr) break :blk lam_node.data.lambda_expr.params;
            if (lam_node.kind == .function_def) break :blk lam_node.data.function_def.params;
        }
        break :blk null;
    };
    const vshared = if (vparams) |lps| hasVariadicParams(lps) and (blk: {
        if (c.kwargs.len > 0 or c.star_kwargs != null or c.star_args != null) break :blk true;
        for (lps) |p| if (p.is_kwarg) break :blk true;
        break :blk @import("arguments.zig").needsBind(c, lps);
    }) else false;
    const vbind = if (vshared) try @import("arguments.zig").beginBind(self, c, vparams.?, false, "<lambda>", "", scope) else null;
    defer @import("arguments.zig").endBind(self, vbind) catch {};
    if (use_try) try self.ws(try_wrap.prefix);
    const cm = if (use_try) "call_try" else "call";
    const plain_call = c.star_args == null and c.kwargs.len == 0 and !(blk: {
        if (vt.lambda_node) |ln| {
            const lam_node: *Node = @ptrCast(@alignCast(ln));
            if (lam_node.kind == .lambda_expr) break :blk hasVariadicParams(lam_node.data.lambda_expr.params);
            if (lam_node.kind == .function_def) break :blk hasVariadicParams(lam_node.data.function_def.params);
        }
        break :blk false;
    });
    // The closure by name (`recv`), for the defaults it keeps: a variable
    // is named as itself; anything else is named in a block (`__zcb`).
    var recv: ?[]const u8 = null;
    var block: ?usize = null;
    if (name_opt) |name| {
        recv = if (self.cur_captures != null and self.cur_captures.?.contains(name))
            try std.fmt.allocPrint(self.arena, "__zy_unopt_ptr(&{s}.{s})", .{ self.capture_recv, try self.sanitizeIdent(name) })
        else
            try std.fmt.allocPrint(self.arena, "__zy_unopt_ptr(&{s})", .{try self.sanitizeIdent(name)});
        try self.ws(recv.?);
    } else {
        const vshared_dflt = vshared and !plain_call and @import("../lambda.zig").keepsAnyDefault(vt);
        if (if (plain_call) try @import("../lambda.zig").callReadsDefaults(self, vt, c.args) else vshared_dflt) {
            block = self.tmp_counter;
            self.tmp_counter += 1;
            recv = try std.fmt.allocPrint(self.arena, "__zcr{d}", .{block.?});
            try self.w("__zcb{d}: {{ const {s} = ", .{ block.?, recv.? });
        }
        try self.ws("__zy_unopt_ptr(&(");
        try self.emitExpr(c.callee, scope);
        try self.ws("))");
        if (block) |k| try self.w("; break :__zcb{d} {s}", .{ k, recv.? });
    }
    defer if (use_try) self.ws(try_wrap.suffix) catch {};
    // Plain arguments: the specialization this call runs.
    if (plain_call) {
        try @import("../lambda.zig").emitClosureCallTail(self, vt, c.args, use_try, scope, recv);
        if (block != null) try self.ws("; }");
        return;
    }
    try self.w(".{s}(", .{cm});
    // A variadic lambda (`lambda a, *args: ...`) collects its extra
    // positional arguments into a ZyList passed as one argument.
    const lam_params: ?[]ast.Param = blk: {
        if (vt.lambda_node) |ln| {
            const lam_node: *Node = @ptrCast(@alignCast(ln));
            if (lam_node.kind == .lambda_expr) break :blk lam_node.data.lambda_expr.params;
            if (lam_node.kind == .function_def) break :blk lam_node.data.function_def.params;
        }
        break :blk null;
    };
    if (lam_params != null and hasVariadicParams(lam_params.?)) {
        const lps = lam_params.?;
        // (`vshared`: shared out as in any variadic call.)
        if (vshared) {
            const binds = try self.arena.alloc(mono.ParamBinding, lps.len);
            for (lps, 0..) |p, bi| binds[bi] = .{ .name = p.name, .ty = if (bi < vparams_t.len) vparams_t[bi] else try self.store.mkUnknown() };
            const saved_dr = self.dflt_recv;
            defer self.dflt_recv = saved_dr;
            if (recv) |r| self.dflt_recv = .{ .node = @ptrCast(@alignCast(vt.lambda_node.?)), .recv = r };
            try @import("arguments.zig").emitBoundArgs(self, c, lps, binds, scope, vbind);
            try self.ws(")");
            if (block != null) try self.ws("; }");
            return;
        }
        var fixed: usize = 0;
        for (lps) |p| {
            if (p.is_vararg or p.is_kwarg) break;
            fixed += 1;
        }
        var emitted: usize = 0;
        var i: usize = 0;
        while (i < fixed) : (i += 1) {
            if (emitted > 0) try self.ws(", ");
            if (i < c.args.len) {
                try self.emitExpr(c.args[i], scope);
            } else if (lps[i].default) |d| {
                // The default the closure keeps, evaluated when it was made.
                const lnode: *Node = @ptrCast(@alignCast(vt.lambda_node.?));
                if (recv != null and @import("../lambda.zig").keepsDefault(lnode, i))
                    try self.w("{s}.__dflt{d}", .{ recv.?, i })
                else
                    try self.emitExpr(d, scope);
            } else return CodegenError.UnsupportedConstruct; // (`needsBind`: bound when it runs.)
            emitted += 1;
        }
        for (lps, 0..) |p, pi| {
            if (!p.is_vararg) continue;
            if (emitted > 0) try self.ws(", ");
            const et = if (pi < vparams_t.len and vparams_t[pi].kind == .list and vparams_t[pi].elem != null)
                try types.zigTypeName(self.arena, vparams_t[pi].elem.?)
            else
                "ZyInt";
            const n = self.tmp_counter;
            self.tmp_counter += 1;
            try self.w("__lvablk{d}: {{ var __lva{d} = ZyList({s}).init(); ", .{ n, n, et });
            var ai = fixed;
            while (ai < c.args.len) : (ai += 1) {
                try self.w("__lva{d}.append(", .{n});
                try self.emitExpr(c.args[ai], scope);
                try self.ws("); ");
            }
            try self.w("_ = &__lva{d}; break :__lvablk{d} __lva{d}; }}", .{ n, n, n });
            emitted += 1;
        }
        try self.ws(")");
        return;
    }
    for (c.args, 0..) |arg, i| {
        if (i > 0) try self.ws(", ");
        // A parameter of any type: the argument boxed.
        const box = i < vparams_t.len and vparams_t[i].kind == .dynamic and
            (if (self.typeOf(arg)) |at| at.kind != .dynamic and at.kind != .unknown else false);
        // An optional variable (checked before the call) where the
        // parameter is not one: its value.
        const unopt = !box and i < vparams_t.len and vparams_t[i].kind != .optional and vparams_t[i].kind != .dynamic and
            vparams_t[i].kind != .unknown and vparams_t[i].kind != .none and arg.kind == .identifier and
            (if (scope.lookup(arg.data.identifier.name)) |st| st.kind == .optional else false);
        if (box) try self.ws("ZyAny.from(");
        if (unopt) try self.ws("__zy_unopt(");
        try self.emitExpr(arg, scope);
        if (unopt) try self.ws(")");
        if (box) try self.ws(")");
    }
    // `f(*args)`: una tupla fija se reparte en sus posiciones; una
    // lista, en los parámetros que le quedan a la lambda.
    var supplied = c.args.len;
    if (c.star_args) |sa| {
        const st = self.typeOf(sa);
        const is_tup = st != null and st.?.kind == .tuple;
        const k: usize = if (is_tup) st.?.tuple_elems.len else if (lam_params) |lps| (if (lps.len > c.args.len) lps.len - c.args.len else 0) else return CodegenError.UnsupportedConstruct;
        for (0..k) |i| {
            if (supplied > 0) try self.ws(", ");
            try self.ws("(");
            try self.emitExpr(sa, scope);
            if (is_tup) try self.w(")[{d}]", .{i}) else try self.w(").get({d})", .{i});
            supplied += 1;
        }
    }
    // Fill omitted trailing parameters from their lambda defaults.
    // The closure's `call` method declares every parameter, so a
    // call that supplies fewer positionals must pass the defaults
    // explicitly (Python: `f(5)` for `lambda x, y=10: ...`).
    if (lam_params) |lps| {
        var i = supplied;
        while (i < lps.len) : (i += 1) {
            const p = lps[i];
            if (p.is_vararg or p.is_kwarg) continue;
            // Given by keyword (`write(s, lineEnd=b"")`).
            var by_kw: ?*Node = null;
            for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, p.name)) {
                by_kw = kw.value;
            };
            if (by_kw) |kv| {
                if (i > 0) try self.ws(", ");
                try self.emitExpr(kv, scope);
            } else if (p.default) |d| {
                if (i > 0) try self.ws(", ");
                try self.emitExpr(d, scope);
            }
        }
    }
    try self.ws(")");
    return;
}

/// Emit a call to a closed-set closure tagged union (`__ZyClosU<id>`):
/// plain positional calls dispatch via `callTuple`/`callTupleTry` (inline
/// switch, zero heap allocations, concrete return type); kwargs/`*args`
/// delegate cleanly to `__zy_dyn_call_star_try`.
fn closureUnionHasVariadic(ut: *const Type) bool {
    for (ut.union_members) |m| {
        const ln = m.lambda_node orelse continue;
        const node: *Node = @ptrCast(@alignCast(ln));
        const ps: []const ast.Param = switch (node.kind) {
            .lambda_expr => node.data.lambda_expr.params,
            .function_def => node.data.function_def.params,
            else => continue,
        };
        for (ps) |p| if (p.is_vararg or p.is_kwarg or p.kw_only) return true;
    }
    return false;
}

pub fn emitClosureUnionCall(self: *Codegen, node: *Node, vt: *Type, name_opt: ?[]const u8, scope: *Scope) CodegenError!void {
    const c = node.data.call;
    const ret_ty = self.typeOf(node);
    const ret_tn: []const u8 = if (ret_ty) |rt| (if (rt.kind == .void or rt.kind == .none) "void" else if (rt.kind == .unknown) "ZyAny" else try types.zigTypeName(self.arena, rt)) else "ZyAny";
    if (c.kwargs.len > 0 or c.star_args != null or c.star_kwargs != null or closureUnionHasVariadic(vt)) {
        const wr: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null)
            try exceptions.raiseWrap(self)
        else
            .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
        const conv = !std.mem.eql(u8, ret_tn, "ZyAny") and !std.mem.eql(u8, ret_tn, "void");
        if (conv) try self.w("__zy_conv_as({s}, ", .{ret_tn});
        try self.w("{s}__zy_dyn_call_star_try(ZyAny.from(", .{wr.prefix});
        try self.emitExpr(c.callee, scope);
        try self.ws("), .{");
        for (c.args, 0..) |a, i| {
            if (i > 0) try self.ws(", ");
            try self.emitExpr(a, scope);
        }
        try self.ws("}, ");
        if (c.star_args) |sa| try self.emitExpr(sa, scope) else try self.ws("null");
        try self.ws(", __zy_kwdict(.{");
        for (c.kwargs, 0..) |kw, i| {
            if (i > 0) try self.ws(", ");
            try self.w(".{{ \"{s}\", ", .{kw.name});
            try self.emitExpr(kw.value, scope);
            try self.ws(" }");
        }
        try self.ws("}), ");
        if (c.star_kwargs) |sk| try self.emitExpr(sk, scope) else try self.ws("null");
        try self.w("){s}", .{wr.suffix});
        if (conv) try self.ws(")");
        return;
    }
    const use_try = (self.cur_try_label != null or (self.cur_can_raise and !self.raise_fatal)) and exceptions.lambdaHasTry(self, vt);
    const try_wrap: exceptions.RaiseWrap = if (use_try) try exceptions.raiseWrap(self) else .{};
    if (use_try) try self.ws(try_wrap.prefix);
    if (name_opt) |name| {
        if (self.cur_captures != null and self.cur_captures.?.contains(name)) {
            try self.w("__zy_unopt_ptr(&{s}.{s})", .{ self.capture_recv, try self.sanitizeIdent(name) });
        } else {
            try self.w("__zy_unopt_ptr(&{s})", .{try self.sanitizeIdent(name)});
        }
    } else {
        try self.ws("__zy_unopt_ptr(&(");
        try self.emitExpr(c.callee, scope);
        try self.ws("))");
    }
    try self.w(".{s}({s}, .{{", .{ if (use_try) "callTupleTry" else "callTuple", ret_tn });
    for (c.args, 0..) |arg, i| {
        if (i > 0) try self.ws(", ");
        try self.emitExpr(arg, scope);
    }
    try self.ws("})");
    if (use_try) try self.ws(try_wrap.suffix);
}

/// Split out of the function above: true when it handled the call.
pub fn emitNamedCall(self: *Codegen, node: *Node, scope: *Scope) CodegenError!bool {
    const c = node.data.call;
    const name = c.callee.data.identifier.name;
    // Closure call: a lambda stored in a variable is invoked via its
    // generated `call` method on the capturing struct. (En un generador el
    // ámbito de emisión está vacío: vale el tipo del nodo.)
    const callee_ty0: ?*Type = scope.lookup(name) orelse (if (self.cur_gen_types) |gt| gt.get(name) else null);
    // A name bound by unpacking (`append, extend = xs.append, xs.extend`):
    // the node's own type says it holds a closure.
    const callee_ty: ?*Type = if (self.typeOf(c.callee)) |nt| (if ((nt.kind == .closure or nt.kind == .closure_union) and (callee_ty0 == null or (callee_ty0.?.kind != .closure and callee_ty0.?.kind != .closure_union and callee_ty0.?.kind != .func))) nt else callee_ty0) else callee_ty0;
    if (callee_ty) |vt| {
        // A function that may be None (`key=None`, then a function).
        if (vt.kind == .optional and vt.elem != null and vt.elem.?.kind == .closure and c.kwargs.len == 0 and c.star_args == null and c.star_kwargs == null) {
            const lps: []ast.Param = if (vt.elem.?.lambda_node) |ln| switch (@as(*Node, @ptrCast(@alignCast(ln))).kind) {
                .lambda_expr => @as(*Node, @ptrCast(@alignCast(ln))).data.lambda_expr.params,
                .function_def => @as(*Node, @ptrCast(@alignCast(ln))).data.function_def.params,
                else => &.{},
            } else &.{};
            if (!hasVariadicParams(lps)) {
                try @import("../call.zig").emitOptionalClosureCall(self, c.callee, vt.elem.?, c.args, scope);
                return true;
            }
        }
        if (vt.kind == .closure_union) {
            try emitClosureUnionCall(self, node, vt, name, scope);
            return true;
        }
        if (vt.kind == .closure) if (try @import("../call.zig").emitClosureStarCall(self, node, vt, name, scope)) return true;
        if (vt.kind == .closure) {
            try emitClosureValueCall(self, node, vt, name, scope);
            return true;
        }
        // `cls(...)` inside a @classmethod constructs an instance of the
        // class the cls parameter refers to.
        if (vt.kind == .instance and vt.is_class_ref) {
            try @import("constructors.zig").emitConstructorCall(self, node, vt.class_name, scope);
            return true;
        }
        // Callable instance: `v(args)` -> Class___call__(&v, args).
        if (vt.kind == .instance and !vt.is_class_ref and
            self.m.classMethod(vt.class_name, "__call__") != null)
        {
            const exc = @import("../exceptions.zig");
            const rw: exc.RaiseWrap = if (exc.callDunderRaises(self, vt.class_name)) try exc.raiseWrap(self) else .{};
            const raises = rw.prefix.len > 0 or rw.suffix.len > 0;
            const cm = try self.targetOf(node);
            const callmod = @import("../call.zig");
            const cbind = try callmod.beginCallDunderBind(self, c, vt.class_name, scope);
            try self.w("{s}{s}{s}(", .{ rw.prefix, if (raises) "__zy_eu(" else "", cm });
            try self.emitReceiverPtr(c.callee, scope);
            try callmod.emitCallDunderArgs(self, c, vt.class_name, cm, scope, cbind);
            try self.w("){s}{s}", .{ if (raises) ")" else "", rw.suffix });
            try @import("arguments.zig").endBind(self, cbind);
            return true;
        }
    }
    // Class constructor: build the struct then run __init__.
    if (self.m.classes.contains(name)) {
        try @import("constructors.zig").emitConstructorCall(self, node, name, scope);
        return true;
    }
    // `str(*xs)` with a sequence whose length is known when it runs: the
    // built-in applied to it (a fixed tuple was spread by the
    // monomorphizer).
    if (c.star_args) |sa| if (c.star_kwargs == null and c.kwargs.len == 0 and scope.lookup(name) == null and
        @import("../../pybuiltins.zig").takesSpread(name))
    {
        const rw = try @import("../exceptions.zig").raiseWrap(self);
        try self.w("{s}__zy_builtin_star(\"{s}\", &[_]ZyAny{{", .{ rw.prefix, name });
        for (c.args, 0..) |x, i| {
            if (i > 0) try self.ws(", ");
            try self.ws("ZyAny.from(");
            try self.emitExpr(x, scope);
            try self.ws(")");
        }
        try self.ws("}, ZyAny.from(");
        try self.emitExpr(sa, scope);
        try self.w(")){s}", .{rw.suffix});
        return true;
    };
    if (std.mem.eql(u8, name, "print")) {
        try emitPrint(self, c, scope);
        return true;
    }
    // input(prompt=''): read one line from stdin (prompt optional).
    if (std.mem.eql(u8, name, "input") and
        !self.m.classes.contains("input") and scope.lookup("input") == null)
    {
        // (EOFError at the end of the input: to the handler that takes it,
        // else the program's end with its traceback.)
        const wrap = (try exceptions.wrapFor(self, "EOFError")) orelse exceptions.RaiseWrap{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
        try self.w("{s}__zy_input_try(", .{wrap.prefix});
        if (c.args.len >= 1) try self.emitExpr(c.args[0], scope) else try self.ws("\"\"");
        try self.w("){s}", .{wrap.suffix});
        return true;
    }
    // range(...) used as a value: build a lazy ZyRange object. (When used
    // directly as a `for` iterable it is special-cased in stmt.zig and never
    // reaches here.)
    if (std.mem.eql(u8, name, "range") and
        !self.m.classes.contains("range") and scope.lookup("range") == null)
    {
        // `range(*t)`: how many arguments it gets is known only when it
        // runs (`__zy_range_star`, CPython's TypeError for 0 or more than 3).
        if (c.star_args) |sa| {
            const rw = try @import("../exceptions.zig").wrapFor(self, "TypeError");
            if (rw) |wr| try self.w("({s}", .{wr.prefix});
            try self.w("__zy_range_star{s}(.{{", .{if (rw != null) "_try" else ""});
            for (c.args, 0..) |arg, i| {
                if (i > 0) try self.ws(", ");
                try self.emitAsI64(arg, scope);
            }
            try self.ws("}, ");
            try self.emitExpr(sa, scope);
            try self.ws(")");
            if (rw) |wr| try self.w("{s})", .{wr.suffix});
            return true;
        }
        try self.w("__zy_range{d}(", .{c.args.len});
        for (c.args, 0..) |arg, i| {
            if (i > 0) try self.ws(", ");
            try self.emitAsI64(arg, scope);
        }
        try self.ws(")");
        return true;
    }
    // bytes(...) / bytearray(...) constructors.
    if (std.mem.eql(u8, name, "bytes") or std.mem.eql(u8, name, "bytearray")) {
        if (!self.m.classes.contains(name) and scope.lookup(name) == null) {
            if (c.args.len == 0) {
                try self.w("__zy_{s}_empty()", .{name});
            } else if (c.args.len >= 2 or c.kwargs.len > 0) {
                // `bytes(s, encoding[, errors])`: the text encoded.
                var enc: ?*Node = if (c.args.len >= 2) c.args[1] else null;
                var errs: ?*Node = if (c.args.len >= 3) c.args[2] else null;
                for (c.kwargs) |kw| {
                    if (std.mem.eql(u8, kw.name, "encoding")) enc = kw.value;
                    if (std.mem.eql(u8, kw.name, "errors")) errs = kw.value;
                }
                const ewrap = try @import("../exceptions.zig").wrapFor(self, "UnicodeEncodeError|LookupError");
                if (std.mem.eql(u8, name, "bytearray")) try self.ws("__zy_bytearray(");
                if (ewrap) |wr| try self.w("({s}", .{wr.prefix});
                try self.w("__zy_str_encode_full{s}(__zy_str(", .{if (ewrap != null) "_try" else ""});
                try self.emitExpr(c.args[0], scope);
                try self.ws("), ");
                if (enc) |e| {
                    try self.ws("__zy_str(");
                    try self.emitExpr(e, scope);
                    try self.ws(")");
                } else try self.ws("\"utf-8\"");
                try self.ws(", ");
                if (errs) |e| {
                    try self.ws("__zy_str(");
                    try self.emitExpr(e, scope);
                    try self.ws(")");
                } else try self.ws("\"strict\"");
                try self.ws(")");
                if (ewrap) |wr| try self.w("{s})", .{wr.suffix});
                if (std.mem.eql(u8, name, "bytearray")) try self.ws(")");
            } else {
                try self.w("__zy_{s}(", .{name});
                try self.emitExpr(c.args[0], scope);
                try self.ws(")");
            }
            return true;
        }
    }
    // slice(...) constructor -> a ZySlice object.
    if (std.mem.eql(u8, name, "slice") and
        !self.m.classes.contains("slice") and scope.lookup("slice") == null)
    {
        try self.w("__zy_slice_obj{d}(", .{@max(c.args.len, 1)});
        if (c.args.len == 0) {
            try self.ws("null");
        } else {
            for (c.args, 0..) |arg, i| {
                if (i > 0) try self.ws(", ");
                try self.emitExpr(arg, scope);
            }
        }
        try self.ws(")");
        return true;
    }
    // tuple(literal): build an anonymous Zig tuple from a list/tuple literal.
    if (std.mem.eql(u8, name, "tuple") and
        !self.m.classes.contains("tuple") and scope.lookup("tuple") == null)
    {
        if (c.args.len == 1 and c.args[0].kind == .tuple) {
            const elems = c.args[0].data.tuple.elements;
            try self.ws(".{");
            for (elems, 0..) |el, i| {
                if (i > 0) try self.ws(", ");
                try self.emitExpr(el, scope);
            }
            try self.ws("}");
            return true;
        }
        if (c.args.len == 0) {
            try self.ws(".{}");
            return true;
        }
        // tuple(t) de una tupla: la misma.
        if (self.typeOf(c.args[0])) |at| if (at.kind == .tuple) {
            try self.emitExpr(c.args[0], scope);
            return true;
        };
        // De cualquier otro iterable: una tupla de longitud variable.
        const tty = self.typeOf(node);
        const et0 = if (tty != null and tty.?.kind == .list and tty.?.elem != null) try types.zigTypeName(self.arena, tty.?.elem.?) else "ZyInt";
        // An unresolved element type (the body of a never-called generic
        // closure) still has to parse.
        const et = if (std.mem.eql(u8, et0, "anytype")) "ZyAny" else et0;
        try self.w("__zy_tuple_from({s}, ", .{et});
        try emitIterArg(self, c.args[0], scope);
        try self.ws(")");
        return true;
    }
    // dict(): empty dict. dict([(k, v), ...]): build a ZyDict from a list/
    // tuple literal of 2-element pair literals. The key/value Zig types come
    // from the node's resolved dict type when available, else are inferred
    // from the first pair literal.
    // `object.__new__(C)`: an instance of `C` whose `__init__` has not run.
    // `with` inside a generator: enter and leave the manager.
    if ((std.mem.eql(u8, name, "__zy_wenter") or std.mem.eql(u8, name, "__zy_wexit")) and c.args.len == 1) {
        const enter = std.mem.eql(u8, name, "__zy_wenter");
        const mt = self.typeOf(c.args[0]);
        const cn: ?[]const u8 = if (mt != null and mt.?.kind == .instance) mt.?.class_name else null;
        if (cn != null and self.m.classMethod(cn.?, if (enter) "__enter__" else "__exit__") != null) {
            if (enter) {
                try self.w("{s}___enter__(", .{cn.?});
                try self.emitExpr(c.args[0], scope);
                try self.ws(")");
            } else {
                const mangled = try std.fmt.allocPrint(self.arena, "{s}___exit__", .{cn.?});
                const xwrap: exceptions.RaiseWrap = if (exceptions.methodRaises(self, mangled)) try exceptions.raiseWrap(self) else .{};
                // (Leaving gives nothing: what `__exit__` returns, a bool
                // that would hold the exception back, is discarded.)
                const xn = self.tmp_counter;
                self.tmp_counter += 1;
                try self.w("(__wx{d}: {{ _ = ", .{xn});
                try self.w("{s}{s}(", .{ xwrap.prefix, mangled });
                try self.emitExpr(c.args[0], scope);
                var k: usize = 0;
                const extra = blk: {
                    if (self.m.methodNamed(mangled)) |mi| break :blk if (mi.params.len > 0) mi.params.len - 1 else 0;
                    break :blk 3;
                };
                // (No exception: None, in the type its specialization gives
                // each parameter.)
                while (k < extra) : (k += 1) try self.ws(", null");
                try self.w("){s}; break :__wx{d} {{}}; }})", .{ xwrap.suffix, xn });
            }
            return true;
        }
        const ot = if (cn) |n| stdlib.findObjType(n) else null;
        if (enter) {
            if (ot) |o| if (o.enter_symbol) |ent| {
                try self.w("__we{d}: {{ const __m = ", .{self.tmp_counter});
                try self.emitExpr(c.args[0], scope);
                try self.w("; _ = {s}(__m); break :__we{d} __m; }}", .{ ent, self.tmp_counter });
                self.tmp_counter += 1;
                return true;
            };
            try self.emitExpr(c.args[0], scope);
            return true;
        }
        if (ot) |o| if (o.exit_symbol) |sym| {
            try self.w("{s}(", .{sym});
            try self.emitExpr(c.args[0], scope);
            try self.ws(")");
            return true;
        };
        try self.ws("__zy_drop(");
        try self.emitExpr(c.args[0], scope);
        try self.ws(")");
        return true;
    }
    // (The class as the monomorphizer typed the argument: a name, or
    // `self.__class__`.)
    // `object.__hash__(o)` (desugar): the runtime's identity hash.
    if (std.mem.eql(u8, name, "__zy_objhash") and c.args.len == 1) {
        try self.ws("__zy_objhash(ZyAny.from(");
        try self.emitExpr(c.args[0], scope);
        try self.ws("))");
        return true;
    }
    const rawnew_cls: ?[]const u8 = if (std.mem.eql(u8, name, "__zy_rawnew") and c.args.len == 1) (if (self.typeOf(c.args[0])) |at| (if (at.kind == .instance and at.is_class_ref) at.class_name else null) else if (c.args[0].kind == .identifier) c.args[0].data.identifier.name else null) else null;
    if (rawnew_cls) |cn| {
        try self.ws(try rawNewExpr(self, cn));
        return true;
    }
    // `object.__new__(cls)` with `cls` a class held as a value: by the
    // class's entry in the constructors' table (rt_dynmeth.zig), or
    // Python's TypeError when it is no class.
    if (std.mem.eql(u8, name, "__zy_rawnew") and c.args.len == 1) if (self.typeOf(c.args[0])) |at| if (!(at.kind == .instance and at.is_class_ref)) {
        const wrap = (try exceptions.wrapFor(self, "TypeError")) orelse exceptions.RaiseWrap{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
        try self.w("{s}__zy_class_rawnew(ZyAny.from(", .{wrap.prefix});
        try self.emitExpr(c.args[0], scope);
        try self.w(")){s}", .{wrap.suffix});
        return true;
    };
    // `cat("x")` with `cat` an exception class held in a variable.
    if (scope.lookup(name)) |vt0| if ((if (vt0.kind == .optional) vt0.elem else vt0)) |vt| if (vt.kind == .instance and std.mem.eql(u8, vt.class_name, "__ZyExcClass")) {
        // `cls(*xs)`: the arguments from the sequence.
        if (c.args.len == 0 and c.kwargs.len == 0) if (c.star_args) |sa| {
            try self.w("__zy_exc_new_seq({s}{s}.id, ", .{ try self.sanitizeIdent(name), if (vt0.kind == .optional) ".?" else "" });
            try self.emitExpr(sa, scope);
            try self.ws(")");
            return true;
        };
        const msg = try exceptions.raiseMessageExpr(self, node, scope);
        try self.w("__zy_exc_new({s}{s}.id, {s}, .{{ ", .{ try self.sanitizeIdent(name), if (vt0.kind == .optional) ".?" else "", msg });
        for (c.args, 0..) |x, i| {
            if (i > 0) try self.ws(", ");
            try self.emitExpr(x, scope);
        }
        try self.ws(" })");
        return true;
    };
    // `ValueError("x")` as a value: the exception object.
    if (@import("../../excnames.zig").macroOf(name)) |macro| if (!self.m.classes.contains(name) and scope.lookup(name) == null) {
        const msg = try exceptions.raiseMessageExpr(self, node, scope);
        try self.w("__zy_exc_new({s}, {s}, .{{ ", .{ macro, msg });
        for (c.args, 0..) |x, i| {
            if (i > 0) try self.ws(", ");
            try self.emitExpr(x, scope);
        }
        try self.ws(" })");
        return true;
    };
    if (std.mem.eql(u8, name, "dict") and
        !self.m.classes.contains("dict") and scope.lookup("dict") == null)
    {
        const dty = self.typeOf(node);
        var kt: []const u8 = "ZyInt";
        var vt: []const u8 = "ZyInt";
        if (dty != null and dty.?.kind == .dict) {
            if (dty.?.key) |k| {
                const n = try types.zigTypeName(self.arena, k);
                if (!std.mem.eql(u8, n, "anytype")) kt = n;
            }
            if (dty.?.elem) |v| {
                const n = try types.zigTypeName(self.arena, v);
                if (!std.mem.eql(u8, n, "anytype")) vt = n;
            }
        }
        // `dict(*args, **kwargs)` (a function passing on what it is given,
        // `TypedDict`'s): built when it runs, from the positional argument
        // (a dict or pairs) and the keywords.
        if (c.star_args != null or c.star_kwargs != null) if (c.args.len == 0 and c.kwargs.len == 0) {
            const known = dty != null and dty.?.kind == .dict;
            try self.w("(__zy_dict_star(ZyDict({s}, {s}), ", .{ if (known) kt else "ZyAny", if (known) vt else "ZyAny" });
            if (c.star_args) |sa| try self.emitExpr(sa, scope) else try self.ws("null");
            try self.ws(", ");
            if (c.star_kwargs) |sk| try self.emitExpr(sk, scope) else try self.ws("null");
            try self.ws(") catch __zy_unhandled())");
            return true;
        };
        if (c.args.len == 0) {
            try self.w("blk: {{ var __d = ZyDict({s}, {s}).init(); _ = &__d; break :blk __d; }}", .{ kt, vt });
            return true;
        }
        // `dict(v)` with `v` dynamic: a dict, or pairs, known at run time.
        if (c.args.len == 1) if (self.typeOf(c.args[0])) |at| if (at.kind == .dynamic) {
            try self.ws("__zy_dyn_dict(");
            try self.emitExpr(c.args[0], scope);
            try self.ws(")");
            return true;
        };
        // `dict(d)`: una copia.
        if (c.args.len == 1) if (self.typeOf(c.args[0])) |at| if (at.kind == .dict) {
            try self.ws("(");
            try self.emitExpr(c.args[0], scope);
            try self.ws(").plainCopy()");
            return true;
        };
        // `dict(pares)` con los pares en una variable, un `zip`, un
        // generador...: se recorren y se meten uno a uno.
        if (c.args.len == 1 and c.args[0].kind != .list and c.args[0].kind != .tuple) if (self.typeOf(c.args[0])) |at| {
            // (What going through it gives: a dict's view gives its items.)
            const iel: ?*Type = if (at.kind == .list or at.kind == .set or at.kind == .generator) at.elem else if (at.kind == .dictview) at.ret else null;
            if (iel != null and iel.?.kind == .tuple) {
                const n = self.tmp_counter;
                self.tmp_counter += 1;
                try self.w("__dblk{d}: {{ var __dd{d} = ZyDict({s}, {s}).init(); for (__zy_list_copy({s}, ", .{ n, n, kt, vt, try coll.elemTypeName(self, iel.?) });
                try self.emitExpr(c.args[0], scope);
                try self.w(").items.items) |__dp{d}| __dd{d}.put(__dp{d}[0], __dp{d}[1]); _ = &__dd{d}; break :__dblk{d} __dd{d}; }}", .{ n, n, n, n, n, n, n });
                return true;
            }
            // Pairs given as two-item lists (`dict(kv.split("=") for ...)`).
            if (iel != null and iel.?.kind == .list) {
                const n = self.tmp_counter;
                self.tmp_counter += 1;
                try self.w("__dblk{d}: {{ var __dd{d} = ZyDict({s}, {s}).init(); for (__zy_list_copy({s}, ", .{ n, n, kt, vt, try coll.elemTypeName(self, iel.?) });
                try self.emitExpr(c.args[0], scope);
                try self.w(").items.items) |__dp{d}| {{ if (__dp{d}.len() != 2) @panic(\"ValueError: dictionary update sequence element has wrong length\"); __dd{d}.put(__zy_conv_as({s}, @constCast(&__dp{d}).get(0)), __zy_conv_as({s}, @constCast(&__dp{d}).get(1))); }} _ = &__dd{d}; break :__dblk{d} __dd{d}; }}", .{ n, n, n, kt, n, vt, n, n, n, n });
                return true;
            }
        };
        if (c.args.len == 1 and (c.args[0].kind == .list or c.args[0].kind == .tuple)) {
            const pairs = if (c.args[0].kind == .list)
                c.args[0].data.list.elements
            else
                c.args[0].data.tuple.elements;
            const n = self.tmp_counter;
            self.tmp_counter += 1;
            try self.w("__dblk{d}: {{ var __dd{d} = ZyDict({s}, {s}).init(); ", .{ n, n, kt, vt });
            for (pairs) |pair| {
                // Each pair must be a 2-element tuple/list literal.
                const pe = switch (pair.kind) {
                    .tuple => pair.data.tuple.elements,
                    .list => pair.data.list.elements,
                    else => return CodegenError.UnsupportedConstruct,
                };
                if (pe.len != 2) return CodegenError.UnsupportedConstruct;
                try self.w("__dd{d}.put(", .{n});
                try self.emitExpr(pe[0], scope);
                try self.ws(", ");
                try self.emitExpr(pe[1], scope);
                try self.ws("); ");
            }
            try self.w("_ = &__dd{d}; break :__dblk{d} __dd{d}; }}", .{ n, n, n });
            return true;
        }
        // Any other iterable (pairs of no fixed type, `dict(self.items())`
        // of a mapping held as such): built when it runs.
        if (c.args.len == 1 and c.kwargs.len == 0) {
            try self.w("__zy_conv_as(ZyDict({s}, {s}), __zy_dyn_dict(ZyAny.from(", .{ kt, vt });
            try self.emitExpr(c.args[0], scope);
            try self.ws(")))");
            return true;
        }
    }
    // isinstance(obj, Cls): statically resolved from the object's known
    // type and the class hierarchy. Also supports a tuple of classes
    // `isinstance(obj, (A, B))` and a few builtin type names (int/float/
    // str/bool/list/dict/set/tuple). Mirrors Python's bool result.
    if (std.mem.eql(u8, name, "isinstance") and c.args.len == 2 and
        !self.m.classes.contains("isinstance") and scope.lookup("isinstance") == null)
    {
        try self.emitIsInstance(c.args[0], c.args[1], scope);
        return true;
    }
    // issubclass(A, B): statically resolved from the class hierarchy. Both
    // arguments are class-name identifiers (B may be a tuple of classes).
    if (std.mem.eql(u8, name, "issubclass") and c.args.len == 2 and
        !self.m.classes.contains("issubclass") and scope.lookup("issubclass") == null)
    {
        try self.emitIsSubclass(c.args[0], c.args[1], scope);
        return true;
    }
    // Reflexión: getattr/setattr/hasattr/vars/globals/locals.
    if (try reflect.tryEmit(self, name, c, scope)) return true;
    // type(obj): the runtime type. For a class instance this is its class,
    // rendered as the class name string (so `print(type(x))` and string use
    // work); comparisons `type(a) == type(b)` are handled in emitBinary.
    if (std.mem.eql(u8, name, "type") and c.args.len == 1 and
        !self.m.classes.contains("type") and scope.lookup("type") == null)
    {
        try self.emitTypeOf(c.args[0], scope);
        return true;
    }
    // `C.__init_subclass__`, `None.__new__`: the class's (or None's)
    // attribute its type gives, read when it runs (mono
    // `walkMemberExpr`).
    if (std.mem.eql(u8, name, "__zy_class_getattr") and c.args.len == 2) {
        try self.ws("__zy_getattr(");
        if (c.args[0].kind == .none_literal) try self.ws("ZyAny.fromNone()") else {
            try self.ws("__zy_conv_as(ZyAny, ");
            try self.emitExpr(c.args[0], scope);
            try self.ws(")");
        }
        try self.ws(", ");
        try self.emitExpr(c.args[1], scope);
        try self.ws(")");
        return true;
    }
    // `type(name, bases, ns, **kw)`: a class made when the program runs
    // (rt_rtclass.zig `__zy_type_new`; what it is given is copied, as
    // Python's `type.__new__` does), with the `__name__` of the module that
    // calls it.
    if (std.mem.eql(u8, name, "type") and c.args.len == 3 and
        !self.m.classes.contains("type") and scope.lookup("type") == null)
    {
        const rw = try @import("../exceptions.zig").raiseWrap(self);
        try self.w("{s}__zy_type_new(", .{rw.prefix});
        for (c.args) |x| {
            try self.ws("ZyAny.from(");
            try self.emitExpr(x, scope);
            try self.ws("), ");
        }
        try self.ws("__zy_kwdict(.{");
        for (c.kwargs, 0..) |kw, i| {
            if (i > 0) try self.ws(", ");
            try self.w(".{{ @as([]const u8, \"{s}\"), ZyAny.from(", .{kw.name});
            try self.emitExpr(kw.value, scope);
            try self.ws(") }");
        }
        const module = if (node.file < ast.modules.items.len) ast.modules.items[node.file] else "__main__";
        try self.w("}}), \"{s}\"){s}", .{ module, rw.suffix });
        return true;
    }
    if (std.mem.eql(u8, name, "len")) {
        if (c.args.len == 1) {
            if (try codegen.arrgen.emitLen(self, c.args[0], scope)) return true;
            const arg_ty = self.typeOf(c.args[0]);
            if (arg_ty != null and arg_ty.?.kind == .instance and
                self.m.classMethod(arg_ty.?.class_name, "__len__") != null and
                !self.m.isClassAttrMutated(arg_ty.?.class_name, "__len__"))
            {
                // (What `__len__` returns must be an integer, not negative:
                // Python's TypeError / ValueError, raised where caught.)
                const lw = (try exceptions.wrapFor(self, "TypeError")) orelse (try exceptions.wrapFor(self, "ValueError"));
                try self.w("{s}__zy_len_result{s}(", .{ if (lw) |w| w.prefix else "", if (lw != null) "_try" else "" });
                try expr_mod.emitDunder1(self, arg_ty.?.class_name, "__len__", c.args[0], scope);
                try self.w("){s}", .{if (lw) |w| w.suffix else ""});
                return true;
            }
            // ZyList/ZyDict/ZySet expose a `len()` method; strings and
            // raw slices expose a `.len` field. Pick the right form.
            const lk = if (arg_ty) |t| t.kind else .unknown;
            // Un valor dinámico sabe su propio `len` en ejecución (an
            // object's `__len__`: what it raises, where it is caught). An
            // object whose class has no `__len__` (`len(self)` in a mixin):
            // its object's, or Python's TypeError, the same way.
            if (lk == .dynamic or (lk == .instance and !arg_ty.?.is_class_ref and self.m.classes.contains(arg_ty.?.class_name))) {
                const dw: ?exceptions.RaiseWrap = if (self.cur_try_label != null or self.cur_can_raise) try exceptions.wrapForAny(self) else null;
                try self.w("{s}__zy_len_{s}(", .{ if (dw) |w| w.prefix else "", if (dw != null) "try" else "any" });
                try self.emitExpr(c.args[0], scope);
                try self.w("){s}", .{if (dw) |w| w.suffix else ""});
                return true;
            }
            if (lk == .list and arg_ty.?.fixed_len != null) {
                // La longitud de un array fijo la sabe el propio tipo.
                try self.w("ZyInt.fromI64({d})", .{arg_ty.?.fixed_len.?});
                return true;
            }
            if (lk == .list or lk == .dict or lk == .set or
                lk == .bytes or lk == .bytearray or lk == .range or lk == .dictview)
            {
                try self.ws("ZyInt.fromI64(@intCast(@constCast(&");
                try self.emitExpr(c.args[0], scope);
                try self.ws(").len()))");
            } else if (lk == .tuple) {
                // Zig tuple: a comptime field count via `.len`.
                try self.ws("ZyInt.fromI64(@intCast(");
                try self.emitExpr(c.args[0], scope);
                try self.ws(".len))");
            } else if (lk == .string) {
                // Caracteres, no bytes: `len("añejo")` es 5 en Python, y el
                // texto aquí se guarda en UTF-8.
                try self.ws("ZyInt.fromI64(@intCast(__zy_str_len(");
                try self.emitExpr(c.args[0], scope);
                try self.ws(")))");
            } else {
                // Anything else (a slice, a value of the runtime, a
                // generator): its length as the runtime takes any value's,
                // Python's TypeError where it has none, catchable where it is
                // (`__zy_len_try`).
                const dw: ?exceptions.RaiseWrap = if (self.cur_try_label != null or self.cur_can_raise) try exceptions.wrapForAny(self) else null;
                try self.w("{s}__zy_len_{s}(", .{ if (dw) |w| w.prefix else "", if (dw != null) "try" else "any" });
                try self.emitExpr(c.args[0], scope);
                try self.w("){s}", .{if (dw) |w| w.suffix else ""});
            }
        }
        return true;
    }
    if (std.mem.eql(u8, name, "str") or std.mem.eql(u8, name, "repr") or std.mem.eql(u8, name, "ascii")) {
        // ascii(x): repr(x) con lo que no es ASCII escapado.
        const is_ascii = std.mem.eql(u8, name, "ascii");
        if (is_ascii) try self.ws("__zy_ascii(");
        defer if (is_ascii) self.ws(")") catch {};
        if (c.args.len == 1) {
            const arg_ty = self.typeOf(c.args[0]);
            const dunder = if (std.mem.eql(u8, name, "str")) "__str__" else "__repr__";
            // (The class itself, `repr(C)`: its type's, `<class '...'>`.)
            if (arg_ty != null and arg_ty.?.kind == .instance and !arg_ty.?.is_class_ref and
                self.m.classMethod(arg_ty.?.class_name, dunder) != null and
                !self.m.isClassAttrMutated(arg_ty.?.class_name, dunder))
            {
                // (Its result as text: a method that gives a value of any
                // type, the text it holds, else Python's TypeError.)
                try self.w("__zy_dunder_text(\"{s}\", ", .{dunder});
                try expr_mod.emitDunder1(self, arg_ty.?.class_name, dunder, c.args[0], scope);
                try self.ws(")");
                return true;
            }
        }
        // `str(b, encoding[, errors])`: the bytes decoded.
        if (std.mem.eql(u8, name, "str") and (c.args.len >= 2 or c.kwargs.len > 0)) {
            const exc = @import("../exceptions.zig");
            const rw = try exc.raiseWrap(self);
            try self.w("{s}__zy_str_decode(", .{rw.prefix});
            try self.emitExpr(c.args[0], scope);
            var enc: ?*Node = if (c.args.len >= 2) c.args[1] else null;
            var errs: ?*Node = if (c.args.len >= 3) c.args[2] else null;
            for (c.kwargs) |kw| {
                if (std.mem.eql(u8, kw.name, "encoding")) enc = kw.value;
                if (std.mem.eql(u8, kw.name, "errors")) errs = kw.value;
            }
            try self.ws(", ");
            if (enc) |e| {
                try self.ws("__zy_str(");
                try self.emitExpr(e, scope);
                try self.ws(")");
            } else try self.ws("\"utf-8\"");
            try self.ws(", ");
            if (errs) |e| {
                try self.ws("__zy_str(");
                try self.emitExpr(e, scope);
                try self.ws(")");
            } else try self.ws("\"strict\"");
            try self.w("){s}", .{rw.suffix});
            return true;
        }
        // Fallback: str() converts; repr() quotes strings and reprs items.
        if (!std.mem.eql(u8, name, "str")) {
            try self.ws("__zy_repr(");
        } else {
            try self.ws("__zy_str(");
        }
        if (c.args.len >= 1) try self.emitExpr(c.args[0], scope);
        try self.ws(")");
        return true;
    }
    if (std.mem.eql(u8, name, "object") and c.args.len == 0) {
        try self.ws("__zy_object_new()");
        return true;
    }
    if (std.mem.eql(u8, name, "hash")) {
        if (c.args.len == 1) {
            const arg_ty = self.typeOf(c.args[0]);
            if (arg_ty != null and arg_ty.?.kind == .instance and
                self.m.classMethod(arg_ty.?.class_name, "__hash__") != null)
            {
                // What it returns, as hash() gives it (`2**70` is 512, -1
                // is -2); no integer is the TypeError.
                const hw = try exceptions.wrapFor(self, "TypeError");
                if (hw) |wr| try self.ws(wr.prefix);
                try self.ws(if (hw != null) "__zy_hash_dunder_try(" else "__zy_hash_dunder(");
                try expr_mod.emitDunder1(self, arg_ty.?.class_name, "__hash__", c.args[0], scope);
                try self.ws(")");
                if (hw) |wr| try self.ws(wr.suffix);
                return true;
            }
        }
        // (An unhashable value is the TypeError.)
        if (try exceptions.wrapFor(self, "TypeError")) |wr| {
            try self.w("{s}__zy_hash_try(", .{wr.prefix});
            if (c.args.len >= 1) try self.emitExpr(c.args[0], scope);
            try self.w("){s}", .{wr.suffix});
            return true;
        }
        try self.ws("__zy_hash(");
        if (c.args.len >= 1) try self.emitExpr(c.args[0], scope);
        try self.ws(")");
        return true;
    }
    if (std.mem.eql(u8, name, "abs")) {
        try self.ws("__zy_abs(");
        if (c.args.len == 1) try self.emitExpr(c.args[0], scope);
        try self.ws(")");
        return true;
    }
    // ord(s) -> code point of a one-char string; chr(i) -> one-char string.
    if (std.mem.eql(u8, name, "ord")) {
        try self.ws("__zy_ord(");
        if (c.args.len >= 1) try self.emitExpr(c.args[0], scope);
        try self.ws(")");
        return true;
    }
    if (std.mem.eql(u8, name, "chr")) {
        // (Out of range: ValueError; beyond a machine integer: OverflowError.)
        const wr = try exceptions.wrapFor(self, "ValueError|OverflowError");
        try self.w("{s}__zy_chr_of{s}(", .{ if (wr) |w| w.prefix else "", if (wr != null) "_try" else "" });
        if (c.args.len >= 1) try self.emitAsZyInt(c.args[0], scope);
        try self.w("){s}", .{if (wr) |w| w.suffix else ""});
        return true;
    }
    // bin/hex/oct(i) -> the prefixed base-2/16/8 string of an integer.
    if (std.mem.eql(u8, name, "bin")) {
        try self.ws("__zy_bin(");
        if (c.args.len >= 1) try self.emitAsZyInt(c.args[0], scope);
        try self.ws(")");
        return true;
    }
    if (std.mem.eql(u8, name, "hex")) {
        try self.ws("__zy_hex(");
        if (c.args.len >= 1) try self.emitAsZyInt(c.args[0], scope);
        try self.ws(")");
        return true;
    }
    if (std.mem.eql(u8, name, "oct")) {
        try self.ws("__zy_oct(");
        if (c.args.len >= 1) try self.emitAsZyInt(c.args[0], scope);
        try self.ws(")");
        return true;
    }
    // id(x) -> a stable integer identity. For heap objects this is the
    // address; for value types a hash of the value (best-effort).
    if (std.mem.eql(u8, name, "id")) {
        try self.ws("__zy_id(");
        if (c.args.len >= 1) try self.emitExpr(c.args[0], scope);
        try self.ws(")");
        return true;
    }
    if (std.mem.eql(u8, name, "bool")) {
        // La misma verdad que un `if`: respeta `__bool__` / `__len__`.
        if (c.args.len >= 1) try self.emitTruthy(c.args[0], scope) else try self.ws("false");
        return true;
    }
    // getattr(obj, "name") with a string-literal name resolves statically
    // to a field access. getattr(obj, "name", default) is not statically
    // resolvable for missing attributes (Zython instances are structs), so
    // only the two-arg form on a known field is supported.
    if (std.mem.eql(u8, name, "getattr") and c.args.len >= 2 and c.args[1].kind == .string_literal) {
        const attr = c.args[1].data.string_literal.value;
        try self.emitExpr(c.args[0], scope);
        try self.w(".{s}", .{try self.fieldIdent(attr)});
        return true;
    }
    // setattr(obj, "name", value) -> obj.name = value (statement context).
    if ((std.mem.eql(u8, name, "setattr") or std.mem.eql(u8, name, "__zy_rawsetattr") or std.mem.eql(u8, name, "__zy_dictsetattr")) and c.args.len >= 3 and c.args[1].kind == .string_literal) {
        const attr = c.args[1].data.string_literal.value;
        try self.emitExpr(c.args[0], scope);
        try self.w(".{s} = ", .{try self.fieldIdent(attr)});
        try self.emitExpr(c.args[2], scope);
        return true;
    }
    // hasattr(obj, "name"): resolved at compile time against the instance's
    // class fields/methods, since Zython instances have a fixed layout.
    if (std.mem.eql(u8, name, "hasattr") and c.args.len >= 2 and c.args[1].kind == .string_literal) {
        const attr = c.args[1].data.string_literal.value;
        const ot = self.typeOf(c.args[0]);
        var has = false;
        if (ot != null and ot.?.kind == .instance) {
            if (self.m.classMethod(ot.?.class_name, attr) != null) {
                has = true;
            } else if (self.m.class_fields.get(ot.?.class_name)) |fm| {
                has = fm.contains(attr);
            }
            // An object of the runtime (a file, a socket): its methods and
            // attributes.
            if (!has and std.mem.startsWith(u8, ot.?.class_name, "__Zy")) {
                const sl = @import("../../stdlib/mod.zig");
                has = sl.findObjMethod(ot.?.class_name, attr) != null or sl.findObjAttr(ot.?.class_name, attr) != null;
            }
        } else if (ot != null) {
            // A built-in value: what `dir()` of its type lists.
            const tn: []const u8 = switch (ot.?.kind) {
                .string => "str",
                .list => "list",
                .dict => "dict",
                .set => "set",
                .int => "int",
                .float => "float",
                .bytes => "bytes",
                .tuple => "tuple",
                .generator => if (ot.?.class_name.len > 0) ot.?.class_name else "generator",
                else => "",
            };
            if (@import("../builtin_dir.zig").names(tn)) |ns| for (ns) |nm| if (std.mem.eql(u8, nm, attr)) {
                has = true;
            };
        }
        // A field some `del` may have removed, or born unset (`unset_fields.tracked`): asked when it runs.
        if (has and ot != null and ot.?.kind == .instance and self.m.fieldType(ot.?.class_name, attr) != null and
            @import("../unset_fields.zig").tracked(self, ot.?.class_name, attr))
        {
            try self.ws("__zy_hasattr(");
            try self.emitExpr(c.args[0], scope);
            try self.w(", \"{s}\")", .{attr});
            return true;
        }
        // An object of the program: what its class does not declare it may
        // still have (`__dict__`, an attribute set by name): asked when it
        // runs.
        if (!has and ot != null and ot.?.kind == .instance and !ot.?.is_class_ref and !std.mem.startsWith(u8, ot.?.class_name, "__Zy")) {
            try self.ws("__zy_hasattr(");
            try self.emitExpr(c.args[0], scope);
            try self.w(", \"{s}\")", .{attr});
            return true;
        }
        try self.ws(if (has) "true" else "false");
        return true;
    }
    // delattr(obj, "name"): Zython instances are fixed-layout Zig structs,
    // so attributes cannot be physically removed (alcance limitado). We
    // evaluate the receiver for its side effects and treat the deletion as
    // a no-op, yielding void in statement context.
    if (std.mem.eql(u8, name, "delattr") and c.args.len >= 2 and self.typeOf(c.args[0]) != null and
        self.typeOf(c.args[0]).?.kind == .instance and !self.typeOf(c.args[0]).?.is_class_ref)
    {
        const wrap = try exceptions.raiseWrap(self);
        try self.w("{s}__zy_delattr(", .{wrap.prefix});
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        try self.emitExpr(c.args[1], scope);
        try self.w("){s}", .{wrap.suffix});
        return true;
    }
    if (std.mem.eql(u8, name, "delattr") and c.args.len >= 2) {
        // Zython instances are fixed-layout structs, so an attribute cannot
        // be physically removed (alcance limitado). Model delattr as a no-op
        // that evaluates to the receiver value. Inferred as non-void (the
        // receiver's type), so the statement emitter wraps it as
        // `_ = <receiver>;`, which is a valid Zig statement.
        try self.emitExpr(c.args[0], scope);
        return true;
    }
    // dir(obj): a sorted list of the names of its attributes (no
    // module/builtin scope). Returns a ZyList([]const u8).
    if (std.mem.eql(u8, name, "dir") and c.args.len >= 1 and
        !self.m.classes.contains("dir") and scope.lookup("dir") == null)
    {
        const ot = self.typeOf(c.args[0]);
        // A value of no fixed type (`dir(obj.__class__)`), or an object or
        // a class (`object()`, one of the program): when it runs, what Python lists (the
        // object's attributes, its class's along the MRO, `object`'s),
        // never a name of the generated code.
        if (ot == null or ot.?.kind == .dynamic or ot.?.kind == .unknown or ot.?.kind == .instance)
        {
            try self.ws("__zy_dir_any(ZyAny.from(");
            try self.emitExpr(c.args[0], scope);
            try self.ws("))");
            return true;
        }
        var names = std.ArrayList([]const u8).empty;
        var seen = std.StringHashMap(void).init(self.arena);
        const add = struct {
            fn f(l: *std.ArrayList([]const u8), sn: *std.StringHashMap(void), a: std.mem.Allocator, nm: []const u8) !void {
                if (sn.contains(nm)) return;
                try sn.put(nm, {});
                try l.append(a, nm);
            }
        }.f;
        if (ot != null) {
            // Un valor integrado: sus métodos, como `dir(x)` en Python.
            const tn: []const u8 = switch (ot.?.kind) {
                .string => "str",
                .list => "list",
                .dict => "dict",
                .set => "set",
                .int => "int",
                .float => "float",
                .bytes => "bytes",
                .tuple => "tuple",
                .generator => if (ot.?.class_name.len > 0) ot.?.class_name else "generator",
                else => "",
            };
            if (@import("../builtin_dir.zig").names(tn)) |ns| for (ns) |nm| try add(&names, &seen, self.arena, nm);
        }
        std.mem.sort([]const u8, names.items, {}, struct {
            fn lt(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.lt);
        const n = self.tmp_counter;
        self.tmp_counter += 1;
        try self.w("__dirblk{d}: {{ var __dl{d} = ZyList([]const u8).init(); ", .{ n, n });
        // Evaluate the argument for side effects, discarding the value.
        // (A name by address: `_ = param` is a "pointless discard" for Zig.)
        try self.ws(if (c.args[0].kind == .identifier) "_ = &" else "_ = ");
        try self.emitExpr(c.args[0], scope);
        try self.ws("; ");
        for (names.items) |nm| {
            try self.w("__dl{d}.append(\"{s}\"); ", .{ n, nm });
        }
        try self.w("_ = &__dl{d}; break :__dirblk{d} __dl{d}; }}", .{ n, n, n });
        return true;
    }
    // callable(x): compile-time predicate. Functions, closures, class refs,
    // and instances defining __call__ are callable.
    if (std.mem.eql(u8, name, "callable") and c.args.len >= 1) {
        const ot = self.typeOf(c.args[0]);
        // A value of any type, or an instance whose `__call__` can be mutated,
        // or a mutated class/instance member: decided when it runs.
        const mut_callable = (ot != null and ot.?.kind == .instance and !ot.?.is_class_ref and self.m.classes.contains(ot.?.class_name) and self.m.isClassAttrMutated(ot.?.class_name, "__call__")) or
            (c.args[0].kind == .member and blk_mc: {
                const mt = self.typeOf(c.args[0].data.member.target) orelse break :blk_mc false;
                break :blk_mc mt.kind == .instance and self.m.classes.contains(mt.class_name) and self.m.isMethodMutated(mt.class_name, c.args[0].data.member.name, mt.is_class_ref, mt.is_polymorphic);
            });
        if ((ot != null and ot.?.kind == .dynamic) or mut_callable) {
            try self.ws("__zy_callable_rt(ZyAny.from(");
            try self.emitExpr(c.args[0], scope);
            try self.ws("))");
            return true;
        }
        var ok = false;
        if (ot != null) {
            ok = ot.?.kind == .closure or ot.?.kind == .closure_union or ot.?.kind == .func or ot.?.kind == .bound or
                (ot.?.kind == .instance and (ot.?.is_class_ref or
                    self.m.classMethod(ot.?.class_name, "__call__") != null));
        }
        // A bare function/class identifier, a known builtin name, or a
        // member access naming a method is also callable.
        if (c.args[0].kind == .identifier) {
            const an = c.args[0].data.identifier.name;
            if (self.m.classes.contains(an) or self.m.funcs.contains(an)) ok = true;
            // A function of a native module (`socket.socket`, `os.getcwd`).
            if (@import("../../stdlib/mod.zig").findSymbol(an)) |m| {
                if (!m.attr and m.value == null) ok = true;
            }
            // A builtin function or class.
            if (pybuiltins.find(an)) |b| if (b.kind != .value) {
                ok = true;
            };
        }
        if (c.args[0].kind == .member) {
            const mt = self.typeOf(c.args[0].data.member.target);
            if (mt != null and mt.?.kind == .instance and
                self.m.classMethod(mt.?.class_name, c.args[0].data.member.name) != null) ok = true;
        }
        try self.ws(if (ok) "true" else "false");
        return true;
    }
    if (std.mem.eql(u8, name, "divmod")) {
        // (A zero divisor is the ZeroDivisionError.)
        const wrap = try exceptions.wrapFor(self, "ZeroDivisionError");
        if (wrap) |wr| try self.w("({s}", .{wr.prefix});
        try self.ws(if (wrap != null) "__zy_divmod_try(" else "__zy_divmod(");
        if (c.args.len >= 1) try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        if (c.args.len >= 2) try self.emitExpr(c.args[1], scope);
        try self.ws(")");
        if (wrap) |wr| try self.w("{s})", .{wr.suffix});
        return true;
    }
    if (std.mem.eql(u8, name, "round")) {
        // round(x) -> int (banker's rounding); round(x, ndigits) -> float.
        try self.ws("__zy_round(");
        if (c.args.len >= 1) try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        if (c.args.len >= 2) {
            try self.emitExpr(c.args[1], scope);
        } else {
            try self.ws("null");
        }
        try self.ws(")");
        return true;
    }
    if (std.mem.eql(u8, name, "pow")) {
        // pow(b, e) mirrors `**`; pow(b, e, m) is modular exponentiation.
        if (c.args.len >= 3) {
            try self.ws("__zy_pow3(");
            try self.emitExpr(c.args[0], scope);
            try self.ws(", ");
            try self.emitExpr(c.args[1], scope);
            try self.ws(", ");
            try self.emitExpr(c.args[2], scope);
            try self.ws(")");
        } else {
            try self.ws("__zy_pow2(");
            if (c.args.len >= 1) try self.emitExpr(c.args[0], scope);
            try self.ws(", ");
            if (c.args.len >= 2) try self.emitExpr(c.args[1], scope);
            try self.ws(")");
        }
        return true;
    }
    if (std.mem.eql(u8, name, "int")) {
        // Analizar texto puede fallar con ValueError; la forma que lanza
        // solo se usa si algún `except` del programa puede recogerla.
        const cwrap = try exceptions.wrapFor(self, exceptions.builtinCallExc(self, c));
        try self.ws(if (cwrap != null) "(" else "");
        if (cwrap) |wr| try self.ws(wr.prefix);
        const suf = if (cwrap != null) "_try" else "";
        if (c.args.len >= 2) {
            // int(str, base): parse the string in the given radix.
            try self.w("__zy_int_base{s}(", .{suf});
            try self.emitExpr(c.args[0], scope);
            try self.ws(", ");
            try self.emitAsI64(c.args[1], scope);
            try self.ws(")");
        } else {
            try self.w("__zy_int{s}(", .{suf});
            if (c.args.len >= 1) try self.emitExpr(c.args[0], scope);
            try self.ws(")");
        }
        if (cwrap) |wr| try self.w("{s})", .{wr.suffix});
        return true;
    }
    if (std.mem.eql(u8, name, "open")) {
        // `open(file, mode, buffering, encoding, errors, newline, closefd,
        // opener)`, bound by CPython's rule (native_args.zig). Binary
        // (`"rb"`): the same file, wrapped to read `bytes`.
        // A mode known only when it runs: the file that mode makes, as a
        // value of any type.
        const binary = stdlib.binaryOpenMode(c);
        const by_mode = stdlib.openModeUnknown(c);
        if (binary) try self.ws("__ZyFileB{ .f = ");
        if (by_mode) try self.ws("__zy_file_by_mode(");
        try native_args.emitCall(self, open_sig, .none, c, scope);
        if (binary) try self.ws(" }");
        if (by_mode) try self.ws(")");
        return true;
    }
    if (std.mem.eql(u8, name, "float")) {
        // A native integer (range counter arithmetic, native list
        // element) converts directly.
        if (c.args.len == 1) {
            const a0 = c.args[0];
            if (expr_mod.isNativeIntExpr(a0, scope) or expr_mod.identIsNativeI64(a0, scope) or expr_mod.isNativeListRead(self, a0)) {
                try self.emitAsF64(a0, scope);
                return true;
            }
        }
        const cwrap = try exceptions.wrapFor(self, exceptions.builtinCallExc(self, c));
        if (cwrap) |wr| try self.w("({s}", .{wr.prefix});
        try self.ws(if (cwrap != null) "__zy_float_try(" else "__zy_float(");
        if (c.args.len >= 1) try self.emitExpr(c.args[0], scope);
        try self.ws(")");
        if (cwrap) |wr| try self.w("{s})", .{wr.suffix});
        return true;
    }
    if (std.mem.eql(u8, name, "min") or std.mem.eql(u8, name, "max")) {
        const key = kwarg(c, "key");
        const default = kwarg(c, "default");
        // One positional argument is the iterable (`max(xs)`); a number or
        // None there is the TypeError CPython raises when it runs.
        if (c.args.len == 1) if (self.typeOf(c.args[0])) |at| switch (at.kind) {
            .int, .float, .bool, .none => {
                const rw = try exceptions.raiseWrap(self);
                const can = self.cur_can_raise or self.cur_try_label != null;
                try self.w("{s}__zy_type_error{s}(\"'{s}' object is not iterable\"){s}", .{ if (can) rw.prefix else "", if (can) "_try" else "", @import("../../mono/types_resolve/expr_operators.zig").pyTypeName(at), if (can) rw.suffix else "" });
                return true;
            },
            else => {},
        };
        const single_iter = c.args.len == 1;
        if (single_iter) {
            const kt = if (key) |kf| exceptions.keyLambdaTry(self, kf) else false;
            if (try coll.emitCompReduceOpts(self, c.args[0], if (std.mem.eql(u8, name, "max")) .max else .min, .{
                .default = default,
                .key = key,
                .key_raises = kt,
                .result_ty = self.typeOf(node),
            }, scope)) return true;
        }
        if (single_iter and key != null) {
            // A key that raises under a `try`: the exception goes there.
            const kt = exceptions.keyLambdaTry(self, key.?);
            const kw: exceptions.RaiseWrap = if (kt) try exceptions.raiseWrap(self) else .{};
            try self.ws(kw.prefix);
            defer self.ws(kw.suffix) catch {};
            const sfx: []const u8 = if (kt) "_try" else "";
            if (default) |d| {
                try self.w("__zy_{s}_key{s}(", .{ name, sfx });
                try emitIterArg(self, c.args[0], scope);
                try self.ws(", ");
                try emitCallableArg(self, key.?, scope);
                try self.ws(", ");
                // The default as the result's type (the item or the default).
                try self.emitCoerced(d, self.typeOf(node), scope);
                try self.ws(")");
            } else {
                try self.w("__zy_{s}_key_nd{s}(", .{ name, sfx });
                try emitIterArg(self, c.args[0], scope);
                try self.ws(", ");
                try emitCallableArg(self, key.?, scope);
                try self.ws(")");
            }
            return true;
        }
        if (single_iter and default != null) {
            // min/max(iterable, default=d): natural order with empty fallback.
            try self.w("__zy_{s}_iter_def(", .{name});
            try emitIterArg(self, c.args[0], scope);
            try self.ws(", ");
            try self.emitCoerced(default.?, self.typeOf(node), scope);
            try self.ws(")");
            return true;
        }
        if (single_iter) {
            // (Empty: the ValueError, catchable where an `except` takes it.)
            const wr = try exceptions.wrapFor(self, "ValueError");
            try self.w("{s}__zy_{s}_iter{s}(", .{ if (wr) |w| w.prefix else "", name, if (wr != null) "_try" else "" });
            try emitIterArg(self, c.args[0], scope);
            try self.w("){s}", .{if (wr) |w| w.suffix else ""});
            return true;
        }
        // Scalar varargs form: min(a, b, ...) / max(a, b, ...), de dos en
        // dos: `min(min(a, b), c)`.
        if (c.args.len >= 2) {
            // (Texts, lists, tuples: each as the result's type — `max("ab",
            // "b")`, two literals of different lengths —; numbers as they
            // are, mixed by `__ZyMixT`.)
            const rt = self.typeOf(node);
            const as: ?*Type = if (rt) |t| (if (t.isNumeric() or t.kind == .dynamic or t.kind == .unknown) null else t) else null;
            for (0..c.args.len - 1) |_| try self.w("__zy_{s}(", .{name});
            try self.emitCoerced(c.args[0], as, scope);
            for (c.args[1..]) |arg| {
                try self.ws(", ");
                try self.emitCoerced(arg, as, scope);
                try self.ws(")");
            }
            return true;
        }
        try self.w("__zy_{s}(", .{name});
        for (c.args, 0..) |arg, i| {
            if (i > 0) try self.ws(", ");
            try self.emitExpr(arg, scope);
        }
        try self.ws(")");
        return true;
    }
    if (std.mem.eql(u8, name, "sum")) {
        const start_arg: ?*Node = if (c.args.len >= 2) c.args[1] else kwarg(c, "start");
        // Stream generator expressions for both sum(gen) and sum(gen, start).
        if (c.args.len >= 1) {
            if (try coll.emitCompReduceOpts(self, c.args[0], .sum, .{
                .start = start_arg,
                .result_ty = self.typeOf(node),
            }, scope)) return true;
        }
        // sum(it, start): reduce starting from `start` (default 0).
        if (start_arg) |st| {
            try self.ws("__zy_sum_start(");
            try emitIterArg(self, c.args[0], scope);
            try self.ws(", ");
            try self.emitCoerced(st, self.typeOf(node), scope);
            try self.ws(")");
            return true;
        }
        try self.ws("__zy_sum(");
        if (c.args.len >= 1) try emitIterArg(self, c.args[0], scope);
        try self.ws(")");
        return true;
    }
    if (std.mem.eql(u8, name, "format")) {
        // format(value, spec=''): identical to f"{value:spec}" spec handling.
        const wrap = try exceptions.wrapFor(self, expr_mod.fmt_excs);
        if (wrap) |wr| try self.w("({s}", .{wr.prefix});
        try self.ws(if (wrap != null) "__zy_format_try(" else "__zy_format(");
        if (c.args.len >= 1) try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        if (c.args.len >= 2) {
            // (The spec as a text: a dynamic one holds it.)
            try self.ws("__zy_conv_as([]const u8, ");
            try self.emitExpr(c.args[1], scope);
            try self.ws(")");
        } else {
            try self.ws("\"\"");
        }
        try self.ws(")");
        if (wrap) |wr| try self.w("{s})", .{wr.suffix});
        return true;
    }
    if (std.mem.eql(u8, name, "format_map")) {
        // format_map(mapping): applies the mapping to {} placeholders inside
        // the string. We accept a single dict argument whose values are the
        // substituted values; the format spec for each placeholder is preserved.
        // For Fase 0: treat as format(s, "") which substitutes nothing — a no-op.
        // (Full implementation requires parsing the format string's placeholders
        // and looking up keys in the mapping; deferred to a later phase.)
        if (c.args.len >= 1) {
            try self.emitExpr(c.args[0], scope);
        } else {
            try self.ws("\"\"");
        }
        return true;
    }
    return false;
}

/// A text argument of a built-in: converted to text (`__zy_conv_as`).
fn emitTextArg(self: *Codegen, v: *Node, scope: *Scope) CodegenError!void {
    try self.ws("__zy_conv_as([]const u8, ");
    try self.emitExpr(v, scope);
    try self.ws(")");
}

/// `open()`'s parameters, as CPython's.
const open_sig = native_args.Sig{
    .name = "open",
    .symbol = "__zy_open_full",
    .args = &([_]stdlib.ArgKind{.value} ** 8),
    .names = &.{ "file", "mode", "buffering", "encoding", "errors", "newline", "closefd", "opener" },
    .defaults = &.{ "", "\"r\"", "-1", "null", "null", "null", "true", "null" },
    .raises = &exceptions.open_raises,
};

/// A new object of class `cn` that no `__init__` built (`object.__new__`):
/// none of its fields is set until something stores it, as if deleted
/// (`collectRawNewFields`); a fresh object has none deleted yet.
pub fn rawNewExpr(self: *Codegen, cn: []const u8) CodegenError![]const u8 {
    const k = self.tmp_counter;
    self.tmp_counter += 1;
    var out = std.ArrayList(u8).empty;
    try out.print(self.arena, "__rn{d}: {{ const __o = __zy_pool_create({s}); __o.* = __zy_zero_of({s}); ", .{ k, cn, cn });
    if (self.m.class_fields.get(cn)) |fm| {
        var fit = fm.keyIterator();
        while (fit.next()) |f| try out.print(self.arena, "__zy_field_del(__o, \"{s}\") catch unreachable; ", .{f.*});
    }
    try out.print(self.arena, "break :__rn{d} __o; }}", .{k});
    return out.items;
}
