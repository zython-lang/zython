//! `obj.method(args)` on user classes (the specialization that matches the
//! arguments), `super()`, and the trailing arguments of a method call.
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
const emitNamedCall = @import("builtin_calls.zig").emitNamedCall;
const hasVariadicParams = @import("arguments.zig").hasVariadicParams;
const emitVariadicArgs = @import("arguments.zig").emitVariadicArgs;
const emitBoundArgs = @import("arguments.zig").emitBoundArgs;
const argsmod = @import("arguments.zig");
const sharedDefault = @import("arguments.zig").sharedDefault;
const emitParamDefault = @import("arguments.zig").emitParamDefault;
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

/// Split out of the function above: true when it handled the call.
pub fn emitMethodCall(self: *Codegen, node: *Node, scope: *Scope, wrap: exceptions.RaiseWrap) CodegenError!bool {
    const c = node.data.call;
    const raise_suffix = wrap.suffix;
    const recv = c.callee.data.member.target;
    // `f.__wrapped__(x)`: an attribute of a function value, called by value.
    if (@import("../fattrs.zig").isFunctionTarget(self, recv, scope)) {
        try @import("../call.zig").emitDynCallStar(self, c, scope);
        return true;
    }
    // A name that holds a dynamic value here (another specialization typed
    // the shared node as an object): dispatched by the value.
    const recv_ty = blk: {
        const nt = self.typeOf(recv);
        if (recv.kind == .identifier) if (scope.lookup(recv.data.identifier.name)) |st| {
            // (A container read from it too: the Zig variable holds a ZyAny.)
            if (st.kind == .dynamic and nt != null and switch (nt.?.kind) {
                .instance, .optional, .unknown, .list, .dict, .set, .tuple, .bytes, .bytearray => true,
                else => false,
            }) break :blk st;
        };
        // Of no type (its variable holds a ZyAny): dynamic.
        if (nt != null and nt.?.kind == .unknown) if (recv.kind == .identifier) if (scope.lookup(recv.data.identifier.name)) |st| if (st.kind == .unknown) break :blk try self.store.mkDynamic();
        // An object of a hierarchy or None, called on (None is Python's
        // AttributeError): the object, by its dispatcher.
        if (nt != null and nt.?.kind == .optional) if (nt.?.elem) |e| if (e.kind == .instance and e.is_polymorphic and !e.is_class_ref) break :blk e;
        // A name proven not None where it is read (`x.m() if x is not None
        // else d`: `narrowNonNone`), emitted with its `.?`: the object.
        if (nt != null and nt.?.kind == .optional and recv.kind == .identifier and self.isNarrowed(recv.data.identifier.name)) if (nt.?.elem) |e| if (e.kind == .instance) break :blk e;
        break :blk nt;
    };
    // `C.m(obj, args)` with `C` a class held by a name: C's method on `obj`
    // (mono's `specializeSuperMethod`, as for `Base.m(obj, args)`).
    if (recv_ty) |rt| if (rt.kind == .instance and rt.is_class_ref and !rt.is_polymorphic and self.m.classes.contains(rt.class_name) and
        !self.m.isClassAttrMutated(rt.class_name, c.callee.data.member.name) and
        c.args.len >= 1 and c.star_args == null and c.star_kwargs == null) if (unboundObjType(self, c.args[0], scope)) |ot| if (ot.kind == .instance and !ot.is_class_ref and
        !ot.is_polymorphic and self.m.classes.contains(ot.class_name)) if (mono_classes.classMethodFrom(self.m, ot.class_name, rt.class_name, c.callee.data.member.name)) |found| {
        const fd = found.node.data.function_def;
        const mname = c.callee.data.member.name;
        var rest = c;
        rest.args = c.args[1..];
        if (!mono_classes.isStaticDef(fd) and !mono_classes.hasDecorator(fd.decorators, "classmethod") and !argsmod.needsBind(rest, fd.params[@min(1, fd.params.len)..])) {
            var plain = true;
            for (fd.params) |p| if (p.is_vararg or p.is_kwarg) {
                plain = false;
            };
            if (plain) {
                const spec_name = try std.fmt.allocPrint(self.arena, "{s}__super_{s}_{s}", .{ ot.class_name, found.owner, mname });
                const spec = self.m.methodNamed(spec_name);
                const sraise = self.cur_can_raise or self.cur_try_label != null;
                const swr: exceptions.RaiseWrap = if (sraise) try exceptions.raiseWrap(self) else .{};
                const unwrap_next = std.mem.eql(u8, mname, "__next__");
                const nwrap: ?exceptions.RaiseWrap = if (unwrap_next) try exceptions.wrapFor(self, "StopIteration") else null;
                if (unwrap_next) {
                    if (nwrap) |nw| try self.ws(nw.prefix);
                    try self.ws(if (nwrap != null) "__zy_unwrap_next_try(" else "__zy_unwrap_next(");
                }
                try self.ws(if (sraise) swr.prefix else "");
                try self.ws(if (sraise) "__zy_eu(" else "__zy_noerr(");
                try self.w("{s}(", .{spec_name});
                try self.emitReceiverPtr(c.args[0], scope);
                for (rest.args, 0..) |arg, ai| {
                    try self.ws(", ");
                    const pt: ?*Type = if (spec) |sp| (if (ai + 1 < sp.params.len) sp.params[ai + 1].ty else null) else null;
                    try self.emitCoerced(arg, pt, scope);
                }
                const saved_tc = self.tail_chosen;
                if (spec) |sp| self.tail_chosen = sp.mangled_name;
                defer self.tail_chosen = saved_tc;
                try emitMethodTailArgs(self, found.owner, mname, rest, 1, scope);
                try self.ws("))");
                if (sraise) try self.ws(swr.suffix);
                if (unwrap_next) {
                    try self.ws(")");
                    if (nwrap) |nw| try self.ws(nw.suffix);
                }
                return true;
            }
        }
    };
    // The same with `obj` of no fixed type (`key=C.m` over values of any
    // type): C's function run on it when it runs (`__zy_class_fn_call_try`).
    if (recv_ty) |rt| if (rt.kind == .instance and rt.is_class_ref and !rt.is_polymorphic and self.m.classes.contains(rt.class_name) and
        c.args.len >= 1 and c.star_args == null and c.star_kwargs == null and c.kwargs.len == 0) if (unboundObjType(self, c.args[0], scope)) |ot| if (ot.kind == .dynamic) {
        const mname = c.callee.data.member.name;
        if (self.m.classMethod(rt.class_name, mname)) |m| {
            const fd = m.data.function_def;
            if (!mono_classes.isStaticDef(fd) and !mono_classes.hasDecorator(fd.decorators, "classmethod")) {
                const rw = try exceptions.raiseWrap(self);
                const rtn = self.typeOf(node);
                const conv = rtn != null and rtn.?.kind != .dynamic and rtn.?.kind != .unknown and rtn.?.kind != .void;
                if (conv) try self.w("__zy_conv_as({s}, ", .{try self.declTypeName(rtn.?, null)});
                try self.w("{s}__zy_class_fn_call_try({s}, ZyAny.from(", .{ rw.prefix, try self.sanitizeIdent(rt.class_name) });
                try self.emitExpr(c.args[0], scope);
                try self.w("), \"{s}\", .{{", .{mname});
                for (c.args[1..], 0..) |arg, i| {
                    if (i > 0) try self.ws(", ");
                    try self.ws("ZyAny.from(");
                    try self.emitExpr(arg, scope);
                    try self.ws(")");
                }
                try self.w("}}, __zy_kwdict(.{{}})){s}", .{rw.suffix});
                if (conv) try self.ws(")");
                return true;
            }
        }
    };
    // The same with `obj` of the class or any of its subclasses (a value
    // of the hierarchy): C's method on the class it is, by its tag.
    if (recv_ty) |rt| if (rt.kind == .instance and rt.is_class_ref and !rt.is_polymorphic and self.m.classes.contains(rt.class_name) and
        !self.m.isClassAttrMutated(rt.class_name, c.callee.data.member.name) and
        c.args.len >= 1 and c.star_args == null and c.star_kwargs == null) if (unboundObjType(self, c.args[0], scope)) |ot| if (ot.kind == .instance and !ot.is_class_ref and
        ot.is_polymorphic) poly: {
        const mname = c.callee.data.member.name;
        var rest = c;
        rest.args = c.args[1..];
        const subs = self.m.polySubclasses(ot.class_name);
        // (Every class it may be: the plain call, without binding.)
        for (subs) |sc| {
            const found = mono_classes.classMethodFrom(self.m, sc, rt.class_name, mname) orelse break :poly;
            const fd = found.node.data.function_def;
            if (mono_classes.isStaticDef(fd) or mono_classes.hasDecorator(fd.decorators, "classmethod") or argsmod.needsBind(rest, fd.params[@min(1, fd.params.len)..])) break :poly;
            for (fd.params) |p| if (p.is_vararg or p.is_kwarg) break :poly;
        }
        const rt_node = self.typeOf(node);
        const rtn: ?[]const u8 = if (rt_node) |t| (if (t.kind != .unknown and t.kind != .void) try self.declTypeName(t, null) else null) else null;
        try self.ws("(switch (");
        try self.emitExpr(c.args[0], scope);
        try self.ws(") { ");
        for (subs) |sc| {
            const found = mono_classes.classMethodFrom(self.m, sc, rt.class_name, mname).?;
            const spec_name = try std.fmt.allocPrint(self.arena, "{s}__super_{s}_{s}", .{ sc, found.owner, mname });
            const spec = self.m.methodNamed(spec_name);
            const sraise = self.cur_can_raise or self.cur_try_label != null;
            const swr: exceptions.RaiseWrap = if (sraise) try exceptions.raiseWrap(self) else .{};
            const unwrap_next = std.mem.eql(u8, mname, "__next__");
            const nwrap: ?exceptions.RaiseWrap = if (unwrap_next) try exceptions.wrapFor(self, "StopIteration") else null;
            try self.w(".{s} => |__up| ", .{sc});
            if (rtn) |t| try self.w("__zy_conv_as({s}, ", .{t});
            if (unwrap_next) {
                if (nwrap) |nw| try self.ws(nw.prefix);
                try self.ws(if (nwrap != null) "__zy_unwrap_next_try(" else "__zy_unwrap_next(");
            }
            try self.ws(if (sraise) swr.prefix else "");
            try self.ws(if (sraise) "__zy_eu(" else "__zy_noerr(");
            try self.w("{s}(__up", .{spec_name});
            for (rest.args, 0..) |arg, ai| {
                try self.ws(", ");
                const pt: ?*Type = if (spec) |sp| (if (ai + 1 < sp.params.len) sp.params[ai + 1].ty else null) else null;
                try self.emitCoerced(arg, pt, scope);
            }
            const saved_tc = self.tail_chosen;
            if (spec) |sp| self.tail_chosen = sp.mangled_name;
            try emitMethodTailArgs(self, found.owner, mname, rest, 1, scope);
            self.tail_chosen = saved_tc;
            try self.ws("))");
            if (sraise) try self.ws(swr.suffix);
            if (unwrap_next) {
                try self.ws(")");
                if (nwrap) |nw| try self.ws(nw.suffix);
            }
            if (rtn != null) try self.ws(")");
            try self.ws(", ");
        }
        try self.ws("})");
        return true;
    };
    // A method the class does not have but its `__getattr__` gives
    // (tkinter's `root.call(...)`, handed to the interpreter object; the
    // object may be None too): what it returns, called.
    if (recv_ty) |rt0| {
        const mname = c.callee.data.member.name;
        const rt = if (rt0.kind == .optional and rt0.elem != null) rt0.elem.? else rt0;
        if (rt.kind == .instance and !rt.is_class_ref and !rt.is_polymorphic and self.m.classes.contains(rt.class_name) and
            self.m.classMethod(rt.class_name, mname) == null and self.m.classMethod(rt.class_name, "__getattr__") != null and
            !(if (self.m.class_fields.get(rt.class_name)) |fm| fm.contains(mname) else false) and
            !std.mem.startsWith(u8, mname, "__") and
            !(self.cur_method_name != null and std.mem.eql(u8, self.cur_method_name.?, "__getattr__")))
        {
            try @import("../call.zig").emitDynCallStar(self, c, scope);
            return true;
        }
    }
    // `xs[-1].append(m)` with `xs` a list that never receives an item in this
    // program: it is empty, so the index raises IndexError first.
    if (recv.kind == .index) {
        const lt = self.typeOf(recv.data.index.target);
        if (lt != null and lt.?.kind == .list and (lt.?.elem == null or lt.?.elem.?.kind == .unknown)) {
            const n = self.tmp_counter;
            self.tmp_counter += 1;
            try self.w("(__ei{d}: {{ _ = &(", .{n});
            try self.emitExpr(recv, scope);
            try self.w("); break :__ei{d} {{}}; }})", .{n});
            return true;
        }
    }
    // `x.m(...)` with `x` an optional dynamic value here: the attribute of
    // the value, called.
    if (recv.kind == .identifier and c.kwargs.len == 0 and c.star_args == null and c.star_kwargs == null) if (scope.lookup(recv.data.identifier.name)) |st| {
        if (st.kind == .optional and st.elem != null and st.elem.?.kind == .dynamic) {
            const tryv = self.cur_try_label != null or self.cur_can_raise;
            const wr: exceptions.RaiseWrap = if (tryv) try exceptions.raiseWrap(self) else .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
            if (tryv) try self.w("{s}__zy_dyn_call_try({s}__zy_getattr_try(ZyAny.from(", .{ wr.prefix, wr.prefix }) else try self.ws("__zy_dyn_call(__zy_getattr(ZyAny.from(");
            const saved_nau = self.no_auto_unwrap;
            self.no_auto_unwrap = true;
            try self.emitExpr(recv, scope);
            self.no_auto_unwrap = saved_nau;
            try self.w("), \"{s}\"){s}, .{{", .{ c.callee.data.member.name, if (tryv) wr.suffix else "" });
            for (c.args, 0..) |a, i| {
                if (i > 0) try self.ws(", ");
                try self.emitExpr(a, scope);
            }
            try self.w("}}){s}", .{if (tryv) wr.suffix else ""});
            return true;
        }
    };
    // `obj.m(*s)` with `s` a string where `m` takes fixed parameters: a
    // branch the types rule out here (`if isinstance(x, tuple): m(*x)`).
    if (c.star_args) |sa| if ((if (sa.kind == .identifier) scope.lookup(sa.data.identifier.name) else null) orelse self.typeOf(sa)) |st| if (st.kind == .string and recv_ty != null and recv_ty.?.kind == .instance and
        self.m.classMethod(recv_ty.?.class_name, c.callee.data.member.name) != null)
    {
        try self.ws("__zy_dead_branch()");
        return true;
    };
    // `obj.m(*xs)` with `xs` of no fixed type and `m` with fixed parameters:
    // the items taken apart when it runs, each in its parameter's type.
    if (c.star_args) |sa| if ((if (sa.kind == .identifier) scope.lookup(sa.data.identifier.name) else null) orelse self.typeOf(sa)) |st| if (st.kind == .dynamic and c.args.len == 0 and c.kwargs.len == 0 and c.star_kwargs == null and
        recv_ty != null and recv_ty.?.kind == .instance and !recv_ty.?.is_class_ref and !recv_ty.?.is_polymorphic) dynstar: {
        const cn = recv_ty.?.class_name;
        const mname = c.callee.data.member.name;
        const mnode = self.m.classMethod(cn, mname) orelse break :dynstar;
        for (mnode.data.function_def.params) |p| if (p.is_vararg or p.is_kwarg or p.default != null) break :dynstar;
        const np = mnode.data.function_def.params.len;
        if (np == 0) break :dynstar;
        var chosen: ?mono.MethodInstance = null;
        for (self.m.methods.items) |mi| {
            if (!std.mem.eql(u8, mi.class_name, cn) or !std.mem.eql(u8, mi.method_name, mname) or mi.params.len != np) continue;
            if (std.mem.indexOf(u8, mi.mangled_name, "__super_") != null) continue;
            // (The receiver is an object of the class: not the version for
            // a receiver of any type, `__zydyn`.)
            if (mi.params[0].ty.kind == .dynamic) continue;
            if (chosen == null) chosen = mi;
            var all_dyn = true;
            for (mi.params[1..]) |p| if (p.ty.kind != .dynamic) {
                all_dyn = false;
            };
            if (all_dyn) chosen = mi;
        }
        const mi = chosen orelse break :dynstar;
        const n = self.tmp_counter;
        self.tmp_counter += 1;
        const can_r = self.cur_can_raise or self.cur_try_label != null;
        const rw: exceptions.RaiseWrap = if (can_r) try exceptions.raiseWrap(self) else .{ .prefix = "__zy_noerr(", .suffix = ")" };
        try self.w("(__ds{d}: {{ const __sv{d} = (", .{ n, n });
        try self.emitExpr(sa, scope);
        try self.w(").iterSlice(); if (__sv{d}.len != {d}) {{ __zy_raise(__ZY_TYPE_ERROR, \"{s}() takes {d} positional arguments\") catch {{}}; __zy_unhandled(); }} break :__ds{d} ", .{ n, np - 1, mname, np - 1, n });
        try self.ws(rw.prefix);
        try self.ws("__zy_eu(");
        try self.w("{s}(", .{mi.mangled_name});
        try self.emitReceiverPtr(recv, scope);
        for (mi.params[1..], 0..) |p, i| {
            const ptn = try types.zigTypeName(self.arena, p.ty);
            if (std.mem.indexOf(u8, ptn, "anytype") != null) {
                try self.w(", __sv{d}[{d}]", .{ n, i });
            } else try self.w(", __zy_conv_as({s}, __sv{d}[{d}])", .{ ptn, n, i });
        }
        try self.ws("))");
        try self.ws(rw.suffix);
        try self.ws("; })");
        return true;
    };
    // `obj.f()` with `f` a field holding a value of no fixed type (a
    // callable kept in an attribute that took several kinds): called
    // through the value.
    if (recv_ty) |rt0| {
        const rt = if (rt0.kind == .optional and rt0.elem != null) rt0.elem.? else rt0;
        if (rt.kind == .instance and !rt.is_class_ref and self.m.classes.contains(rt.class_name)) {
            const mname0 = c.callee.data.member.name;
            // `obj.prop(args)`: what the property gives, called (mono typed
            // it dynamic).
            if (self.m.isProperty(rt.class_name, mname0)) {
                if (c.kwargs.len > 0 or c.star_args != null or c.star_kwargs != null) {
                    try @import("../call.zig").emitDynCallStar(self, c, scope);
                    return true;
                }
                const tryv = self.cur_try_label != null or self.cur_can_raise;
                const wr: exceptions.RaiseWrap = if (tryv) try exceptions.raiseWrap(self) else .{};
                try self.w("{s}__zy_dyn_call{s}(ZyAny.from(", .{ wr.prefix, if (tryv) "_try" else "" });
                try self.emitExpr(c.callee, scope);
                try self.ws("), .{");
                for (c.args, 0..) |a, i| {
                    if (i > 0) try self.ws(", ");
                    try self.emitExpr(a, scope);
                }
                try self.w("}}){s}", .{wr.suffix});
                return true;
            }
            // `self.f(*args)`: the values of the sequence.
            if (self.m.classMethod(rt.class_name, mname0) == null and c.kwargs.len == 0 and c.star_args != null and c.star_kwargs == null and c.args.len == 0) if (self.m.class_fields.get(rt.class_name)) |fm| if (fm.get(mname0)) |ft| if (ft.kind == .dynamic) {
                const tryv = self.cur_try_label != null or self.cur_can_raise;
                const wr: exceptions.RaiseWrap = if (tryv) try exceptions.raiseWrap(self) else .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
                try self.w("{s}__zy_dyn_call_seq_try(", .{wr.prefix});
                try self.emitExpr(c.callee, scope);
                try self.ws(", ");
                try self.emitExpr(c.star_args.?, scope);
                try self.w("){s}", .{wr.suffix});
                return true;
            };
            // `self.f(a, *xs, k=v, **d)`: joined when it runs.
            if (self.m.classMethod(rt.class_name, mname0) == null and (c.kwargs.len > 0 or c.star_args != null or c.star_kwargs != null)) if (self.m.class_fields.get(rt.class_name)) |fm| if (fm.get(mname0)) |ft| if (ft.kind == .dynamic) {
                try @import("../call.zig").emitDynCallStar(self, c, scope);
                return true;
            };
            if (self.m.classMethod(rt.class_name, mname0) == null and c.kwargs.len == 0 and c.star_args == null) if (self.m.class_fields.get(rt.class_name)) |fm| if (fm.get(mname0)) |ft| if (ft.kind == .dynamic) {
                const wr: exceptions.RaiseWrap = if (self.cur_try_label != null or self.cur_can_raise) try exceptions.raiseWrap(self) else .{};
                const tryv = self.cur_try_label != null or self.cur_can_raise;
                try self.w("{s}__zy_dyn_call{s}(", .{ wr.prefix, if (tryv) "_try" else "" });
                try self.emitExpr(c.callee, scope);
                try self.ws(", .{");
                for (c.args, 0..) |a, i| {
                    if (i > 0) try self.ws(", ");
                    try self.emitExpr(a, scope);
                }
                try self.w("}}){s}", .{wr.suffix});
                return true;
            };
        }
    }
    if (recv_ty != null and recv_ty.?.kind == .instance) {
        const class_name = recv_ty.?.class_name;
        const mname = c.callee.data.member.name;
        // `C.__zy_meta_call(args)` of a class whose metaclass has no
        // `__call__`: the class called (mono's rule).
        if (std.mem.eql(u8, mname, "__zy_meta_call") and recv_ty.?.is_class_ref and self.m.classes.contains(class_name) and
            self.m.classMethod(class_name, "__zy_meta_call") == null)
        {
            try @import("constructors.zig").emitConstructorCall(self, node, class_name, scope);
            return true;
        }
        // `self.__class__(args)`: a new object of the object's own class.
        if (std.mem.eql(u8, mname, "__class__") and !recv_ty.?.is_class_ref and self.m.classes.contains(class_name)) {
            // (The construction handles what `__init__` raises itself.)
            try @import("constructors.zig").emitConstructorCall(self, node, class_name, scope);
            return true;
        }
        // A method the class does not have, on a class with `__getattr__`
        // (or `__getattribute__`): what the hook gives for the name (the
        // callee, `Class___getattr__(&obj, "m")`), called by value.
        if (!recv_ty.?.is_class_ref and self.m.classes.contains(class_name) and self.m.classMethod(class_name, mname) == null and
            (self.m.classMethod(class_name, "__getattr__") != null or self.m.classMethod(class_name, "__getattribute__") != null) and
            !(if (self.m.class_fields.get(class_name)) |fm| fm.contains(mname) else false) and
            !self.isKnownAttr(class_name, mname) and c.kwargs.len == 0 and c.star_args == null)
        {
            const tryv = self.cur_try_label != null or self.cur_can_raise;
            const wr: exceptions.RaiseWrap = if (tryv) try exceptions.raiseWrap(self) else .{};
            try self.w("{s}__zy_dyn_call{s}(ZyAny.from(", .{ wr.prefix, if (tryv) "_try" else "" });
            try self.emitExpr(c.callee, scope);
            try self.ws("), .{");
            for (c.args, 0..) |a, i| {
                if (i > 0) try self.ws(", ");
                try self.emitExpr(a, scope);
            }
            try self.w("}}){s}", .{wr.suffix});
            return true;
        }
        // Dynamically mutated class/instance method dispatch: when `(class_name,
        // mname)` can be patched, deleted, or shadowed at runtime, emit a
        // 1-instruction guarded fast path (direct compiled call when unmutated)
        // backed by the unified single-source-of-truth runtime lookup (`vt.ns`
        // + tombstones + MRO + `__ZyXattr`). Unmutated classes bypass this
        // block completely (zero overhead).
        if (self.m.classes.contains(class_name) and
            self.m.isMethodMutated(class_name, mname, recv_ty.?.is_class_ref, recv_ty.?.is_polymorphic))
        {
            const dyn_raises = self.cur_can_raise or self.cur_try_label != null;
            const dwr: exceptions.RaiseWrap = if (dyn_raises) try exceptions.raiseWrap(self) else .{};
            const try_sfx: []const u8 = if (dyn_raises) "_try" else "";
            const recv_is_cls = recv_ty.?.is_class_ref or (recv.kind == .identifier and std.mem.eql(u8, recv.data.identifier.name, "cls") and self.cur_is_classmethod);
            if (recv_is_cls) {
                try self.w("{s}__zy_cls_call_method_dyn{s}({s}, \"{s}\", .{{", .{ dwr.prefix, try_sfx, try self.sanitizeIdent(class_name), mname });
                for (c.args, 0..) |a, i| {
                    if (i > 0) try self.ws(", ");
                    try self.emitExpr(a, scope);
                }
                try self.ws("}, ");
                if (c.star_args) |sa| try self.emitExpr(sa, scope) else try self.ws("null");
                try self.ws(", __zy_kwdict(.{");
                for (c.kwargs, 0..) |kw, i| {
                    if (i > 0) try self.ws(", ");
                    try self.w(".{{ @as([]const u8, \"{s}\"), ZyAny.from(", .{kw.name});
                    try self.emitExpr(kw.value, scope);
                    try self.ws(") }");
                }
                try self.ws("}), ");
                if (c.star_kwargs) |sk| try self.emitExpr(sk, scope) else try self.ws("null");
                try self.w("){s}", .{dwr.suffix});
                return true;
            }
            const has_static = self.m.classMethod(class_name, mname) != null;
            const is_st = has_static and self.m.isStaticMethod(class_name, mname);
            const is_cl = has_static and self.m.isClassMethod(class_name, mname);
            const imnode_m = self.m.classMethod(class_name, mname);
            const imps_m: []const ast.Param = if (imnode_m) |mn| mn.data.function_def.params else &.{};
            var ivar_m = false;
            for (imps_m) |p| if (p.is_vararg or p.is_kwarg) {
                ivar_m = true;
            };
            const can_fast = has_static and !is_st and !is_cl and !recv_ty.?.is_polymorphic and
                !ivar_m and c.kwargs.len == 0 and c.star_args == null and c.star_kwargs == null and
                node.target != null and !(imps_m.len > 0 and argsmod.needsBind(c, imps_m[1..])) and
                !std.mem.eql(u8, mname, "__next__");
            if (can_fast) {
                const chosen_fast = try self.targetOf(node);
                const static_raises = exceptions.methodRaises(self, chosen_fast);
                const swr: exceptions.RaiseWrap = if (static_raises) (if (dyn_raises) try exceptions.raiseWrap(self) else .{ .prefix = "(", .suffix = " catch __zy_unhandled())" }) else .{};
                const mparams_f: ?[]const mono.ParamBinding = blk_mp: {
                    if (self.m.methodNamed(chosen_fast)) |mi| break :blk_mp mi.params;
                    break :blk_mp null;
                };
                const id_n = self.tmp_counter;
                self.tmp_counter += 1;
                try self.w("(__zdm{d}: {{ const __zdr{d} = ", .{ id_n, id_n });
                try self.emitReceiverPtr(recv, scope);
                try self.w("; if (__zy_has_dyn_override({s}, __zdr{d}, \"{s}\")) break :__zdm{d} {s}__zy_obj_call_method_dyn{s}(__zdr{d}, \"{s}\", .{{", .{ try self.sanitizeIdent(class_name), id_n, mname, id_n, dwr.prefix, try_sfx, id_n, mname });
                for (c.args, 0..) |a, i| {
                    if (i > 0) try self.ws(", ");
                    try self.emitExpr(a, scope);
                }
                try self.w("}}, null, __zy_kwdict(.{{}}), null){s}; break :__zdm{d} __zy_ret_any({s}{s}(__zdr{d}", .{ dwr.suffix, id_n, swr.prefix, chosen_fast, id_n });
                for (c.args, 0..) |arg, i| {
                    try self.ws(", ");
                    const pty: ?*Type = if (mparams_f) |ps| (if (i + 1 < ps.len) ps[i + 1].ty else null) else null;
                    try self.emitCoerced(arg, pty, scope);
                }
                const saved_tc = self.tail_chosen;
                self.tail_chosen = chosen_fast;
                defer self.tail_chosen = saved_tc;
                try emitMethodTailArgs(self, class_name, mname, c, 1, scope);
                try self.w("){s}); }})", .{swr.suffix});
                return true;
            }
            // General dynamic path (newly added methods, polymorphic receivers,
            // `*args`/`**kwargs`, mutated staticmethod/classmethod):
            try self.w("{s}__zy_obj_call_method_dyn{s}(", .{ dwr.prefix, try_sfx });
            try self.emitExpr(recv, scope);
            try self.w(", \"{s}\", .{{", .{mname});
            for (c.args, 0..) |a, i| {
                if (i > 0) try self.ws(", ");
                try self.emitExpr(a, scope);
            }
            try self.ws("}, ");
            if (c.star_args) |sa| try self.emitExpr(sa, scope) else try self.ws("null");
            try self.ws(", __zy_kwdict(.{");
            for (c.kwargs, 0..) |kw, i| {
                if (i > 0) try self.ws(", ");
                try self.w(".{{ @as([]const u8, \"{s}\"), ZyAny.from(", .{kw.name});
                try self.emitExpr(kw.value, scope);
                try self.ws(") }");
            }
            try self.ws("}), ");
            if (c.star_kwargs) |sk| try self.emitExpr(sk, scope) else try self.ws("null");
            try self.w("){s}", .{dwr.suffix});
            return true;
        }
        // A method the class does not have (nor a field holding something
        // callable): Python's AttributeError, when the call runs.
        if (!recv_ty.?.is_class_ref and !recv_ty.?.is_polymorphic and self.m.classes.contains(class_name) and
            self.m.classMethod(class_name, mname) == null and self.m.classMethod(class_name, "__getattr__") == null and
            self.m.classMethod(class_name, "__getattribute__") == null and
            !(if (self.m.class_fields.get(class_name)) |fm| fm.contains(mname) else false) and
            !std.mem.startsWith(u8, mname, "__"))
        {
            const rw = try exceptions.raiseWrap(self);
            const can = self.cur_can_raise or self.cur_try_label != null;
            // `cls.m()` in a classmethod (`cls` is no value here).
            if (self.cur_is_classmethod or (recv.kind == .identifier and std.mem.eql(u8, recv.data.identifier.name, "cls"))) {
                const msg = try std.fmt.allocPrint(self.arena, "'{s}' object has no attribute '{s}'", .{ ast.displayName(class_name), mname });
                if (can) {
                    try self.w("{s}__zy_missing_method_try(\"{s}\"){s}", .{ rw.prefix, msg, rw.suffix });
                } else try self.w("__zy_missing_method(\"{s}\")", .{msg});
                return true;
            }
            // (Unless something stored a callable there from outside the
            // class: `o.conv = int`; then it is called.)
            try self.w("{s}__zy_xattr_call{s}(", .{ if (can) rw.prefix else "", if (can) "_try" else "" });
            try self.emitExpr(recv, scope);
            try self.w(", \"{s}\", .{{", .{mname});
            for (c.args, 0..) |a, i| {
                if (i > 0) try self.ws(", ");
                try self.emitExpr(a, scope);
            }
            try self.w("}}){s}", .{if (can) rw.suffix else ""});
            return true;
        }
        const is_static = self.m.isStaticMethod(class_name, mname);
        const is_class = self.m.isClassMethod(class_name, mname);
        // @staticmethod: no receiver. @classmethod: the class is implicit
        // (emitMethod omits the cls param). Both can be called on the class
        // ref (`Class.m(...)`) or on an instance (`obj.m(...)`).
        if (is_static or is_class) {
            // When dispatched through an *instance* expression (not the
            // bare class name), Python still evaluates the receiver (it may
            // have side effects) and then discards it. Mirror that so the
            // receiver counts as used and is not dropped by Zig.
            // `cls.m(...)` dentro de un classmethod: `cls` es la clase (no
            // existe como valor en el código generado).
            const recv_is_classname = (recv.kind == .identifier and
                std.mem.eql(u8, recv.data.identifier.name, class_name)) or
                (recv.kind == .identifier and recv_ty != null and recv_ty.?.is_class_ref) or
                // `cls` of a classmethod, inside a comprehension too.
                (recv.kind == .identifier and std.mem.eql(u8, recv.data.identifier.name, "cls") and self.cur_is_classmethod);
            // `*args` / `**kwargs` on either side, or arguments that do not
            // fit: bound when it runs (`beginBind`).
            const soff: usize = if (is_class) 1 else 0;
            const smnode = self.m.classMethod(class_name, mname);
            const smps: []const ast.Param = if (smnode) |mn| mn.data.function_def.params else &.{};
            var svariadic = false;
            for (smps) |p| if (p.is_vararg or p.is_kwarg) {
                svariadic = true;
            };
            const sshared = smnode != null and smps.len >= soff and (svariadic or argsmod.needsBind(c, smps[soff..]));
            const sbind = if (sshared) try argsmod.beginBind(self, c, smps, soff == 1, try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ ast.displayName(class_name), mname }), class_name, scope) else null;
            var lbl: usize = 0;
            if (!recv_is_classname) {
                lbl = self.tmp_counter;
                self.tmp_counter += 1;
                // `_ = &x` for a name: `_ = x` of a parameter used elsewhere
                // is a "pointless discard" for Zig.
                try self.w("__scm{d}: {{ _ = {s}", .{ lbl, if (recv.kind == .identifier) "&" else "" });
                try self.emitExpr(recv, scope);
                try self.w("; break :__scm{d} ", .{lbl});
            }
            try self.ws(wrap.prefix);
            // The specialization the monomorphizer chose for this call.
            const chosen_s = try self.targetOf(node);
            try self.w("{s}(", .{chosen_s});
            // Each argument in the type of its parameter (a dynamic one boxed).
            const sparams: ?[]const mono.ParamBinding = blk: {
                if (self.m.methodNamed(chosen_s)) |mi| break :blk mi.params;
                break :blk null;
            };
            // `*args`/`**kwargs`: the arguments are distributed as in a function.
            if (sshared) {
                const sp = sparams orelse &[_]mono.ParamBinding{};
                try emitBoundArgs(self, c, smps[soff..], if (sp.len >= soff) sp[soff..] else sp, scope, sbind);
                try self.ws(")");
                try self.ws(raise_suffix);
                if (!recv_is_classname) try self.ws("; }");
                try argsmod.endBind(self, sbind);
                return true;
            }
            for (c.args, 0..) |arg, i| {
                if (i > 0) try self.ws(", ");
                const pty: ?*Type = if (sparams) |ps| (if (i + soff < ps.len) ps[i + soff].ty else null) else null;
                try self.emitCoerced(arg, pty, scope);
            }
            // (In the types of the specialization the call takes.)
            const saved_tc = self.tail_chosen;
            self.tail_chosen = chosen_s;
            defer self.tail_chosen = saved_tc;
            if (c.args.len == 0) {
                // No positionals emitted yet: the tail helper prefixes each
                // argument with ", ", so open with a placeholder-free path
                // (keyword arguments, or only defaults).
                try emitMethodTailArgsFirst(self, class_name, mname, c, if (is_class) 1 else 0, scope);
            } else {
                try emitMethodTailArgs(self, class_name, mname, c, if (is_class) 1 else 0, scope);
            }
            try self.ws(")");
            try self.ws(raise_suffix);
            if (!recv_is_classname) try self.ws("; }");
            return true;
        }
        // Polymorphic receiver: dispatch through the generated virtual
        // dispatcher `__ZyPoly_<Base>__<method>` which switches on the
        // active tagged-union variant. Record the (base, method) pair so the
        // dispatcher gets emitted.
        const unwrap_next = std.mem.eql(u8, mname, "__next__") and self.m.classes.contains(class_name);
        if (recv_ty.?.is_polymorphic) {
            const callee = try classes_mod.methodCallee(self, recv, mname, node.target orelse "");
            const nwrap: ?exceptions.RaiseWrap = if (unwrap_next) try exceptions.wrapFor(self, "StopIteration") else null;
            if (unwrap_next) {
                if (nwrap) |nw| try self.ws(nw.prefix);
                try self.ws(if (nwrap != null) "__zy_unwrap_next_try(" else "__zy_unwrap_next(");
            }
            try self.ws(wrap.prefix);
            try self.w("{s}(", .{callee.name});
            try self.emitReceiverPtr(recv, scope);
            // (As the methods it runs take them.)
            for (c.args, 1..) |arg, i| {
                try self.ws(", ");
                try self.emitCoerced(arg, if (callee.params.len > i) callee.params[i].ty else null, scope);
            }
            // (The rest as the dispatcher takes them.)
            const saved_tp = self.tail_params;
            self.tail_params = if (callee.params.len > 0) callee.params else null;
            defer self.tail_params = saved_tp;
            try emitMethodTailArgs(self, class_name, mname, c, 1, scope);
            try self.ws(")");
            try self.ws(raise_suffix);
            if (unwrap_next) {
                try self.ws(")");
                if (nwrap) |nw| try self.ws(nw.suffix);
            }
            return true;
        }
        const chosen_m = try self.targetOf(node);
        // `a.__sub__(b)` (an operator written out) whose specialization left
        // the other operand without a type: the operation by value.
        if (c.args.len == 1 and c.kwargs.len == 0) {
            const dyn_ops = [_]struct { n: []const u8, c: u8 }{
                .{ .n = "__add__", .c = '+' }, .{ .n = "__sub__", .c = '-' }, .{ .n = "__mul__", .c = '*' },
                .{ .n = "__truediv__", .c = '/' }, .{ .n = "__floordiv__", .c = 'f' }, .{ .n = "__mod__", .c = 'm' },
                .{ .n = "__and__", .c = '&' }, .{ .n = "__or__", .c = '|' }, .{ .n = "__xor__", .c = '^' },
            };
            for (dyn_ops) |d| if (std.mem.eql(u8, mname, d.n)) {
                const untyped = for (self.m.methods.items) |mi| {
                    if (std.mem.eql(u8, mi.mangled_name, chosen_m)) break mi.params.len == 2 and
                        (mi.params[1].ty.kind == .void or mi.params[1].ty.kind == .none or mi.params[1].ty.kind == .unknown);
                } else false;
                if (untyped and c.args[0].kind != .none_literal) {
                    const rw: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null) try exceptions.raiseWrap(self) else .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
                    try self.w("{s}ZyAny.arithTry(__zy_num_any(", .{rw.prefix});
                    try self.emitExpr(recv, scope);
                    try self.ws("), __zy_num_any(");
                    try self.emitExpr(c.args[0], scope);
                    try self.w("), '{c}'){s}", .{ d.c, rw.suffix });
                    return true;
                }
            };
        }
        // `*args` / `**kwargs` on either side, or arguments that do not fit:
        // bound when it runs (`beginBind`).
        const imnode = self.m.classMethod(class_name, mname);
        const imps: []const ast.Param = if (imnode) |mn| mn.data.function_def.params else &.{};
        var ivariadic = false;
        for (imps) |p| if (p.is_vararg or p.is_kwarg) {
            ivariadic = true;
        };
        const ishared = imps.len > 0 and (ivariadic or argsmod.needsBind(c, imps[1..]));
        const ibind = if (ishared) try argsmod.beginBind(self, c, imps, true, try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ ast.displayName(class_name), mname }), class_name, scope) else null;
        const nwrap: ?exceptions.RaiseWrap = if (unwrap_next) try exceptions.wrapFor(self, "StopIteration") else null;
        if (unwrap_next) {
            if (nwrap) |nw| try self.ws(nw.prefix);
            try self.ws(if (nwrap != null) "__zy_unwrap_next_try(" else "__zy_unwrap_next(");
        }
        try self.ws(wrap.prefix);
        const rsuf = raise_suffix;
        try self.w("{s}(", .{chosen_m});
        // Pass receiver by pointer. `self` is already a pointer; other
        // receivers get their address via @constCast so const locals work.
        try self.emitReceiverPtr(recv, scope);
        // Un método con `*args`/`**kwargs`: los argumentos se reparten como
        // en una función.
        // `obj.m(*seq)`, `obj.m(**d)`, a method with `*args` / `**kwargs`:
        // the arguments go to the parameters as in a function call.
        if (ishared) {
            const mi_params: []const mono.ParamBinding = blk: {
                if (self.m.methodNamed(chosen_m)) |mi| break :blk mi.params;
                break :blk &.{};
            };
            try self.ws(", ");
            try emitBoundArgs(self, c, imps[1..], if (mi_params.len > 0) mi_params[1..] else mi_params, scope, ibind);
            try self.ws(")");
            try self.ws(rsuf);
            if (unwrap_next) {
                try self.ws(")");
                if (nwrap) |nw| try self.ws(nw.suffix);
            }
            try argsmod.endBind(self, ibind);
            return true;
        }
        // Los parámetros de la especialización elegida mandan sobre cómo se
        // emite cada argumento: uno de ancho fijo (`i32`, `f32`) o el entero
        // de Python necesitan conversión al entrar, igual que en una
        // función suelta. El primero es `self`, así que se salta.
        const mparams: ?[]const mono.ParamBinding = blk: {
            if (self.m.methodNamed(chosen_m)) |mi| break :blk mi.params;
            if (self.m.instanceNamed(chosen_m)) |inst| break :blk inst.params;
            break :blk null;
        };
        for (c.args, 0..) |arg, ai| {
            try self.ws(", ");
            const pty: ?*Type = if (mparams) |ps| (if (ai + 1 < ps.len) ps[ai + 1].ty else null) else null;
            try self.emitCoerced(arg, pty, scope);
        }
        self.tail_chosen = chosen_m;
        defer self.tail_chosen = null;
        try emitMethodTailArgs(self, class_name, mname, c, 1, scope);
        try self.ws(")");
        try self.ws(rsuf);
        if (unwrap_next) {
            try self.ws(")");
            if (nwrap) |nw| try self.ws(nw.suffix);
        }
        return true;
    }
    // Método sobre un valor dinámico: qué contenedor es se sabe en
    // ejecución, así que el despacho lo hace el propio valor y aquí solo se
    // empaquetan los argumentos.
    if (recv_ty != null and recv_ty.?.kind == .dynamic) {
        const mname = c.callee.data.member.name;
        // Un método que `ZyAny` no tiene (no es de un contenedor): el
        // valor es un objeto, y se despacha por su vtable.
        if (try emitDynObjCall(self, node, recv, mname, c, scope)) return true;
        try emitDynContainerCall(self, null, recv, mname, c, scope);
        return true;
    }
    // Builtin collection methods on lists / dicts / sets.
    if (recv_ty != null and try emitCollectionMethod(self, recv, recv_ty.?, c.callee.data.member.name, c.args, c.kwargs, scope)) {
        return true;
    }
    // Métodos de los números: una función del runtime con el número.
    // `n.to_bytes(length=1, byteorder="big", *, signed=False)`.
    if (recv_ty != null and recv_ty.?.kind == .int and std.mem.eql(u8, c.callee.data.member.name, "to_bytes")) {
        const tb_wrap = try exceptions.wrapFor(self, "OverflowError");
        if (tb_wrap) |wr| try self.w("({s}", .{wr.prefix});
        try self.w("__zy_int_to_bytes{s}(", .{if (tb_wrap != null) "_try" else ""});
        try self.emitAsZyInt(recv, scope);
        try self.ws(", ");
        const len_n = if (c.args.len > 0) c.args[0] else kwargOf(c.kwargs, "length");
        if (len_n) |x| try self.emitAsI64(x, scope) else try self.ws("1");
        try self.ws(", ");
        const ord_n = if (c.args.len > 1) c.args[1] else kwargOf(c.kwargs, "byteorder");
        if (ord_n) |x| try self.emitExpr(x, scope) else try self.ws("\"big\"");
        try self.ws(", ");
        if (kwargOf(c.kwargs, "signed")) |x| try self.emitTruthy(x, scope) else try self.ws("false");
        try self.ws(")");
        if (tb_wrap) |wr| try self.w("{s})", .{wr.suffix});
        return true;
    }
    // `s.indices(n)` of a slice object.
    if (recv_ty != null and recv_ty.?.kind == .slice and std.mem.eql(u8, c.callee.data.member.name, "indices") and c.args.len == 1) {
        const swrap = try exceptions.wrapFor(self, "ValueError");
        if (swrap) |wr| try self.ws(wr.prefix);
        try self.w("__zy_slice_indices{s}(", .{if (swrap != null) "_try" else ""});
        try self.emitExpr(recv, scope);
        try self.ws(", ");
        try self.emitAsI64(c.args[0], scope);
        try self.ws(")");
        if (swrap) |wr| try self.ws(wr.suffix);
        return true;
    }
    // (A bool is an int: int's methods on it, on its int value.)
    if (recv_ty != null and (recv_ty.?.kind == .int or recv_ty.?.kind == .bool or recv_ty.?.kind == .float) and c.args.len == 0) {
        if (@import("../../nummethods.zig").find(if (recv_ty.?.kind == .float) .float else .int, c.callee.data.member.name)) |nm| {
            try self.w("{s}(", .{nm.symbol});
            // (A machine integer's bits are counted on it as it is.)
            const bits_op = std.mem.eql(u8, nm.name, "bit_length") or std.mem.eql(u8, nm.name, "bit_count");
            const machine = recv_ty.?.kind == .int and !recv_ty.?.int.boxed and recv_ty.?.int.bits <= 64 and bits_op;
            // (So is the exact value of arithmetic on machine integers an
            // i128 holds, `expr.wideBits`: `(u & -u).bit_length()`.)
            if (bits_op and recv_ty.?.kind == .int and recv_ty.?.int.boxed and (recv.kind == .binary_op or recv.kind == .unary_op) and expr_mod.wideBits(self, recv, scope) != null)
                try expr_mod.emitWide(self, recv, scope)
            else if (recv_ty.?.kind != .float and !machine) try self.emitAsZyInt(recv, scope) else try self.emitExpr(recv, scope);
            try self.ws(")");
            return true;
        }
    }
    // `tmpl.format(*xs, **d)`: the expanded arguments are joined at run time.
    if (std.mem.eql(u8, c.callee.data.member.name, "format") and (c.star_args != null or c.star_kwargs != null) and recv_ty != null and
        (recv_ty.?.kind == .string or recv_ty.?.kind == .dynamic or
            (recv_ty.?.kind == .optional and recv_ty.?.elem != null and recv_ty.?.elem.?.kind == .string)))
    {
        const fwrap = try exceptions.wrapFor(self, "ValueError|IndexError|KeyError|TypeError");
        if (fwrap) |wr| try self.w("({s}", .{wr.prefix});
        defer if (fwrap) |wr| self.w("{s})", .{wr.suffix}) catch {};
        try self.w("__zy_str_format_star{s}(__zy_conv_as([]const u8, ", .{if (fwrap != null) "_try" else ""});
        try self.emitExpr(recv, scope);
        try self.ws("), .{");
        for (c.args, 0..) |a, i| {
            if (i > 0) try self.ws(", ");
            try self.emitExpr(a, scope);
        }
        try self.ws("}, ");
        if (c.star_args) |sa| try self.emitExpr(sa, scope) else try self.ws("null");
        try self.ws(", .{");
        for (c.kwargs, 0..) |k, i| {
            if (i > 0) try self.ws(", ");
            try self.ws(".{ ");
            try self.emitStringLiteral(k.name);
            try self.ws(", ");
            try self.emitExpr(k.value, scope);
            try self.ws(" }");
        }
        try self.ws("}, ");
        if (c.star_kwargs) |sk| try self.emitExpr(sk, scope) else try self.ws("null");
        try self.ws(")");
        return true;
    }
    // Builtin string methods (Fase 0): dispatch to runtime helpers.
    if (recv_ty != null and recv_ty.?.kind == .string and
        try emitStringMethod(self, recv, c.callee.data.member.name, c.args, c.kwargs, scope))
    {
        return true;
    }
    // Generator protocol methods (Fase 0): g.send(v) / g.close() /
    // g.throw(...). They map onto the generated state-machine's `send`
    // and `close` methods.
    if (recv_ty != null and recv_ty.?.kind == .generator) {
        const gmn = c.callee.data.member.name;
        if (std.mem.eql(u8, gmn, "send")) {
            // El valor que produce, o StopIteration si ya terminó (y lo
            // que lance su cuerpo).
            const wr = try exceptions.raiseWrap(self);
            try self.w("{s}__zy_gen_send(@constCast(&", .{wr.prefix});
            try self.emitExpr(recv, scope);
            try self.ws("), ");
            const ge = recv_ty.?.elem;
            const sent_ty = if (self.m.send_dyn or (ge != null and (ge.?.kind == .void or ge.?.kind == .none))) try self.store.mkDynamic() else ge;
            if (c.args.len >= 1 and c.args[0].kind != .none_literal) try self.emitCoerced(c.args[0], sent_ty, scope) else try self.ws("null");
            try self.w("){s}", .{wr.suffix});
            return true;
        }
        if (std.mem.eql(u8, gmn, "throw") and c.args.len >= 1) {
            // throw(E) / throw(E(...)): la excepción se pone como en un
            // `raise` y el generador la recibe donde está suspendido.
            const wr = try exceptions.raiseWrap(self);
            const k = self.tmp_counter;
            self.tmp_counter += 1;
            try self.w("{s}__gth{d}: {{\n", .{ wr.prefix, k });
            try exceptions.emitRaiseSet(self, c.args[0], scope, node.line);
            try self.writeIndent();
            // (Ended instead of giving a value: StopIteration.)
            try self.w("break :__gth{d} __zy_gen_thrown(@constCast(&", .{k});
            try self.emitExpr(recv, scope);
            try self.w(")); }}{s}", .{wr.suffix});
            return true;
        }
        if (std.mem.eql(u8, gmn, "__next__") and c.args.len == 0) {
            // The next item, or StopIteration (or what its body raises).
            const nwrap = if (exceptions.genRaises(self, recv_ty)) try exceptions.raiseWrap(self) else try exceptions.wrapFor(self, "StopIteration");
            if (nwrap) |wr| try self.ws(wr.prefix);
            try self.w("__zy_next{s}(@constCast(&", .{if (nwrap != null) "_try" else ""});
            try self.emitExpr(recv, scope);
            try self.ws("))");
            if (nwrap) |wr| try self.ws(wr.suffix);
            return true;
        }
        if (std.mem.eql(u8, gmn, "__zy_gi_running") or std.mem.eql(u8, gmn, "__zy_gi_suspended")) {
            try self.ws("__zy_gen_flag(");
            try self.emitExpr(recv, scope);
            try self.w(", {d})", .{@as(u8, if (gmn[8] == 'r') 0 else 1)});
            return true;
        }
        if (std.mem.eql(u8, gmn, "__zy_gi_frame")) {
            try self.ws("__zy_gen_frame(");
            try self.emitExpr(recv, scope);
            try self.ws(")");
            return true;
        }
        if (std.mem.eql(u8, gmn, "close") or std.mem.eql(u8, gmn, "throw")) {
            // close() terminates the generator.
            try self.ws("(@constCast(&");
            try self.emitExpr(recv, scope);
            try self.ws(")).close()");
            return true;
        }
    }
    return false;
}


/// Like `emitMethodTailArgs`, but for a call that has emitted no argument yet,
/// so the first value must not be preceded by a comma.
pub fn emitMethodTailArgsFirst(
    self: *Codegen,
    class_name: []const u8,
    mname: []const u8,
    c: anytype,
    self_offset: usize,
    scope: *Scope,
) CodegenError!void {
    const m = self.m.classMethod(class_name, mname) orelse return;
    const params = m.data.function_def.params;
    const mangled = self.tail_chosen orelse try std.fmt.allocPrint(self.arena, "{s}_{s}", .{ class_name, mname });
    const mi: ?mono.MethodInstance = blk: {
        if (self.m.methodNamed(mangled)) |cand| break :blk cand.*;
        break :blk null;
    };
    var emitted = false;
    var pi: usize = self_offset;
    while (pi < params.len) : (pi += 1) {
        const p = params[pi];
        if (p.is_vararg or p.is_kwarg) continue;
        const ptype: ?*Type = if (mi) |inst| (if (pi < inst.params.len) inst.params[pi].ty else null) else null;
        var kwv: ?*Node = null;
        for (c.kwargs) |kw| {
            if (std.mem.eql(u8, kw.name, p.name)) {
                kwv = kw.value;
                break;
            }
        }
        if (kwv) |v| {
            if (emitted) try self.ws(", ");
            try self.emitCoerced(v, ptype, scope);
            emitted = true;
        } else if (p.default != null) {
            if (emitted) try self.ws(", ");
            try emitParamDefault(self, p, ptype, scope);
            emitted = true;
        }
    }
}


/// Emit the arguments a method call leaves after its explicit positionals:
/// each remaining parameter is taken from a matching keyword argument (in any
/// order) or from its default. `self_offset` is 1 for methods that receive an
/// implicit receiver parameter and 0 for @staticmethod/@classmethod.
pub fn emitMethodTailArgs(
    self: *Codegen,
    class_name: []const u8,
    mname: []const u8,
    c: anytype,
    self_offset: usize,
    scope: *Scope,
) CodegenError!void {
    const m = self.m.classMethod(class_name, mname) orelse return;
    const params = m.data.function_def.params;
    const mangled: ?[]const u8 = self.tail_chosen orelse (std.fmt.allocPrint(self.arena, "{s}_{s}", .{ class_name, mname }) catch null);
    const mi: ?mono.MethodInstance = blk: {
        if (mangled) |mg| {
            if (self.m.methodNamed(mg)) |cand| break :blk cand.*;
        }
        break :blk null;
    };
    var pi: usize = c.args.len + self_offset;
    while (pi < params.len) : (pi += 1) {
        const p = params[pi];
        if (p.is_vararg or p.is_kwarg) continue;
        const ptype: ?*Type = if (self.tail_params) |tp|
            (if (pi < tp.len) tp[pi].ty else null)
        else if (mi) |inst|
            (if (pi < inst.params.len) inst.params[pi].ty else null)
        else
            null;
        var supplied = false;
        for (c.kwargs) |kw| {
            if (std.mem.eql(u8, kw.name, p.name)) {
                try self.ws(", ");
                try self.emitCoerced(kw.value, ptype, scope);
                supplied = true;
                break;
            }
        }
        if (supplied) continue;
        if (p.default != null) {
            try self.ws(", ");
            try emitParamDefault(self, p, ptype, scope);
        }
    }
}

/// The object of `C.m(obj, args)`: a name's type where the call is (a
/// comprehension's variable may hold any class of a hierarchy though its
/// node names the base), else its node's.
fn unboundObjType(self: *Codegen, n: *Node, scope: *Scope) ?*Type {
    if (n.kind == .identifier) if (scope.lookup(n.data.identifier.name)) |t| if (t.kind == .instance) return t;
    return self.typeOf(n);
}
