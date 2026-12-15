//! Calls through a function value (`f = g; f(x)`, `a.type(x)`): the
//! `switch` over `ZyFn`; and C callbacks (trampolines).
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

pub fn calleeIsFuncValue(self: *Codegen, c: ast.Call, scope: *Scope) bool {
    if (self.m.fn_values.items.len == 0) return false;
    switch (c.callee.kind) {
        .identifier => {
            const n = c.callee.data.identifier.name;
            if (self.m.funcs.contains(n)) return false;
            if (scope.lookup(n)) |t| if (t.kind == .func) return true;
            // A generator's field: its type in this specialization (an
            // optional one, `func=None`, called where it is not None).
            if (self.cur_gen_types) |gt| if (gt.get(n)) |t| return t.kind == .func or
                (t.kind == .optional and t.elem != null and t.elem.?.kind == .func);
            if (scope.lookup(n)) |t| if (t.kind == .optional and t.elem != null and t.elem.?.kind == .func) return true;
            if (self.typeOf(c.callee)) |t| return t.kind == .func;
            if (self.m.module_scope) |ms| if (ms.lookup(n)) |vi| return vi.ty.kind == .func;
            return false;
        },
        .index, .call, .member => {
            // A field holding a function value, None until set (`self.h =
            // None`, then a function or lambda).
            if (c.callee.kind == .member) if (@import("../stmt/assign.zig").fieldTypeOf(self, c.callee)) |ft| {
                const mt = self.typeOf(c.callee.data.member.target);
                const is_method = mt != null and mt.?.kind == .instance and self.m.classMethod(mt.?.class_name, c.callee.data.member.name) != null;
                if (!is_method and (ft.kind == .func or (ft.kind == .optional and ft.elem != null and ft.elem.?.kind == .func))) return true;
            };
            const t = self.typeOf(c.callee) orelse return false;
            return t.kind == .func;
        },
        else => return false,
    }
}


pub fn fnArityOk(self: *Codegen, name: []const u8, nargs: usize) bool {
    const fd = (self.m.funcs.get(name) orelse return false).data.function_def;
    var required: usize = 0;
    var total: usize = 0;
    for (fd.params) |p| {
        if (p.is_vararg or p.is_kwarg) return nargs >= required;
        total += 1;
        if (p.default == null) required += 1;
    }
    return nargs >= required and nargs <= total;
}


/// `switch` sobre el valor: una rama por función del enum `ZyFn`, cada una
/// con la especialización para los tipos de esta llamada. Los argumentos se
/// evalúan una sola vez, antes.
pub fn emitFuncValueCall(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const c = node.data.call;
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    const rt = self.typeOf(node);
    const dynamic = rt != null and rt.?.kind == .dynamic;
    // `obj.f(x)` with `obj` of no fixed type: its attribute is a dynamic
    // value, called as one.
    if (c.callee.kind == .member) if (self.typeOf(c.callee.data.member.target)) |rtt| if (rtt.kind == .dynamic and c.kwargs.len == 0 and c.star_args == null and c.star_kwargs == null) {
        const wr: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null)
            try exceptions.raiseWrap(self)
        else
            .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
        if (!dynamic) if (rt) |t| try self.w("__zy_conv_as({s}, ", .{try types.zigTypeName(self.arena, t)});
        try self.w("{s}__zy_dyn_call_try(", .{wr.prefix});
        try self.emitExpr(c.callee, scope);
        try self.ws(", .{");
        for (c.args, 0..) |a, i| {
            if (i > 0) try self.ws(", ");
            try self.emitExpr(a, scope);
        }
        try self.w("}}){s}", .{wr.suffix});
        if (!dynamic and rt != null) try self.ws(")");
        return;
    };
    // With keywords or `**d`: bound when it runs by the function's
    // `__zy_dyncall` (CPython's rule, `__zy_bind_rt`), as a closure called
    // so (mono specialized each candidate for values of any type).
    // (Also `f(*xs)` with `xs` of no fixed sequence type: mono
    // `starBoundAtRun`.)
    const star_at_run = if (c.star_args) |sa| (if (self.typeOf(sa)) |st| st.kind != .tuple and !(st.kind == .list and st.elem != null) else true) else false;
    if (c.kwargs.len > 0 or c.star_kwargs != null or star_at_run) {
        const wr: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null)
            try exceptions.raiseWrap(self)
        else
            .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
        if (!dynamic) if (rt) |t| try self.w("__zy_conv_as({s}, ", .{try types.zigTypeName(self.arena, t)});
        try self.w("{s}__zy_dyn_call_star_try(ZyAny.from(__zy_unopt_fn(", .{wr.prefix});
        try self.emitExpr(c.callee, scope);
        try self.ws(")), .{");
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
        if (!dynamic and rt != null) try self.ws(")");
        return;
    }
    try self.w("(__zyfv{d}: {{ const __zyf{d} = __zy_unopt_fn(", .{ n, n });
    try self.emitExpr(c.callee, scope);
    try self.ws("); ");
    // `f(*t)` with `t` a fixed tuple: its items are more arguments.
    const star_elems: []const *Type = if (c.star_args) |sa| (if (self.typeOf(sa)) |st| (if (st.kind == .tuple) st.tuple_elems else &.{}) else &.{}) else &.{};
    const nargs = c.args.len + star_elems.len;
    var synth = try self.arena.alloc(*Node, nargs);
    for (c.args, 0..) |a, i| {
        const nm = try std.fmt.allocPrint(self.arena, "__zyfa{d}_{d}", .{ n, i });
        try self.w("const {s} = ", .{nm});
        try self.emitExpr(a, scope);
        try self.w("; _ = &{s}; ", .{nm});
        const id = try self.arena.create(Node);
        id.* = .{ .kind = .identifier, .line = a.line, .col = a.col, .type_id = a.type_id, .data = .{ .identifier = .{ .name = nm } } };
        synth[i] = id;
    }
    if (star_elems.len > 0) {
        const sa = c.star_args.?;
        try self.w("const __zyfs{d} = ", .{n});
        try self.emitExpr(sa, scope);
        try self.ws("; ");
        for (star_elems, 0..) |et, k| {
            const i = c.args.len + k;
            const nm = try std.fmt.allocPrint(self.arena, "__zyfa{d}_{d}", .{ n, i });
            try self.w("const {s} = __zyfs{d}[{d}]; _ = &{s}; ", .{ nm, n, k, nm });
            const id = try self.arena.create(Node);
            id.* = .{ .kind = .identifier, .line = sa.line, .col = sa.col, .type_id = self.m.tid(@constCast(et)), .data = .{ .identifier = .{ .name = nm } } };
            synth[i] = id;
        }
    }
    // `f(*xs)` with a list: each function takes from it as many items as it
    // has parameters left (TypeError if the list has another length).
    const star_list: ?*Type = if (c.star_args) |sa| (if (self.typeOf(sa)) |st| (if (st.kind == .list and st.elem != null) st.elem.? else null) else null) else null;
    if (star_list != null) {
        try self.w("const __zyfl{d} = ", .{n});
        try self.emitExpr(c.star_args.?, scope);
        try self.w("; _ = &__zyfl{d}; ", .{n});
    }
    try self.w("break :__zyfv{d} switch (__zyf{d}) {{ ", .{ n, n });
    var omitted: usize = 0;
    for (self.m.fn_values.items) |fname| {
        var has_any_target = false;
        for (node.fn_targets) |t| if (std.mem.eql(u8, t.func, fname)) {
            has_any_target = true;
            break;
        };
        if (!has_any_target) {
            omitted += 1;
            continue;
        }
        try self.w(".@\"{s}\" => ", .{fname});
        if (star_list) |elt| {
            const fd = self.m.funcs.get(fname).?.data.function_def;
            // With `*args`/`**kw` (a built-in's wrapper, `call(max, 3, 9,
            // 2)`): the direct call `f(a, *xs)` to the specialization the
            // monomorphizer made for it.
            if (@import("arguments.zig").hasVariadicParams(fd.params)) {
                const vs: ?[]const u8 = for (node.fn_targets) |t| {
                    if (std.mem.eql(u8, t.func, fname)) break t.spec;
                } else null;
                const rw = try exceptions.raiseWrap(self);
                const can = self.cur_can_raise or self.cur_try_label != null;
                if (vs == null) {
                    try self.w("{s}__zy_type_error{s}(\"{s}() cannot be called with these arguments\"){s}, ", .{ if (can) rw.prefix else "", if (can) "_try" else "", ast.displayName(fname), if (can) rw.suffix else "" });
                    continue;
                }
                const lst = try self.arena.create(Node);
                lst.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .type_id = c.star_args.?.type_id, .data = .{ .identifier = .{ .name = try std.fmt.allocPrint(self.arena, "__zyfl{d}", .{n}) } } };
                const callee = try self.arena.create(Node);
                callee.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .data = .{ .identifier = .{ .name = vs.? } } };
                const call_node = try self.arena.create(Node);
                call_node.* = .{ .kind = .call, .line = node.line, .col = node.col, .type_id = if (dynamic) 0 else node.type_id, .data = .{ .call = .{ .callee = callee, .args = synth[0..c.args.len], .star_args = lst } } };
                if (dynamic) try self.ws("ZyAny.from(");
                try self.w("{s}__zy_eu(", .{rw.prefix});
                try emitCall(self, call_node, scope);
                try self.w("){s}", .{rw.suffix});
                if (dynamic) try self.ws(")");
                try self.ws(", ");
                continue;
            }
            // Positional parameters (keyword-only ones are not filled from
            // the list) and how many of them need a value.
            var k: usize = 0;
            var req: usize = 0;
            for (fd.params) |p| {
                if (p.is_vararg or p.is_kwarg) break;
                if (p.kw_only) continue;
                k += 1;
                if (p.default == null) req = k;
            }
            if (k < c.args.len) {
                try self.w("@panic(\"TypeError: {s}() cannot be called with these arguments\"), ", .{ast.displayName(fname)});
                continue;
            }
            const need_max = k - c.args.len;
            const need_min = if (req > c.args.len) req - c.args.len else 0;
            const m2 = self.tmp_counter;
            self.tmp_counter += 1;
            try self.w("__zyfb{d}: {{ ", .{m2});
            const rw = try exceptions.raiseWrap(self);
            const can = self.cur_can_raise or self.cur_try_label != null;
            // One call per length the list may have (the parameters left out
            // take their defaults).
            var need = need_max + 1;
            while (need > need_min) {
                need -= 1;
                const args_all = try self.arena.alloc(*Node, c.args.len + need);
                @memcpy(args_all[0..c.args.len], synth[0..c.args.len]);
                try self.w("if (__zyfl{d}.len() == {d}) {{ ", .{ n, need });
                for (0..need) |j| {
                    const nm = try std.fmt.allocPrint(self.arena, "__zyfe{d}_{d}_{d}", .{ m2, need, j });
                    try self.w("const {s} = __zyfl{d}.get({d}); _ = &{s}; ", .{ nm, n, j, nm });
                    const id = try self.arena.create(Node);
                    id.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .type_id = self.m.tid(elt), .data = .{ .identifier = .{ .name = nm } } };
                    args_all[c.args.len + j] = id;
                }
                // The parameters past the list take their defaults: the
                // specialization is the one for those types.
                var spec_args: []*Node = args_all;
                if (c.args.len + need < k) {
                    spec_args = try self.arena.alloc(*Node, k);
                    @memcpy(spec_args[0..args_all.len], args_all);
                    var pi: usize = 0;
                    var pos: usize = 0;
                    while (pi < fd.params.len) : (pi += 1) {
                        const p = fd.params[pi];
                        if (p.is_vararg or p.is_kwarg) break;
                        if (p.kw_only) continue;
                        if (pos >= args_all.len) spec_args[pos] = p.default orelse args_all[0];
                        pos += 1;
                    }
                }
                // The specialization the monomorphizer made for this many
                // arguments (`Node.fn_targets`); none: it cannot take them.
                const sn: []const u8 = for (node.fn_targets) |t| {
                    if (std.mem.eql(u8, t.func, fname) and t.nargs == args_all.len) break t.spec;
                } else {
                    try self.w("break :__zyfb{d} {s}__zy_type_error{s}(\"{s}() cannot be called with these arguments\"){s}; }} ", .{ m2, if (can) rw.prefix else "", if (can) "_try" else "", ast.displayName(fname), if (can) rw.suffix else "" });
                    continue;
                };
                const callee = try self.arena.create(Node);
                callee.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .data = .{ .identifier = .{ .name = sn } } };
                const call_node = try self.arena.create(Node);
                call_node.* = .{ .kind = .call, .line = node.line, .col = node.col, .type_id = if (dynamic) 0 else node.type_id, .data = .{ .call = .{ .callee = callee, .args = args_all } } };
                try self.w("break :__zyfb{d} ", .{m2});
                if (dynamic) try self.ws("ZyAny.from(");
                try emitCall(self, call_node, scope);
                if (dynamic) try self.ws(")");
                try self.ws("; } ");
            }
            // Too few (as many as it requires) or too many (as many as it takes).
            try self.w("{s}__zy_argc_error{s}(\"{s}\", if (__zyfl{d}.len() < {d}) {d} else {d}, __zyfl{d}.len()){s}; ", .{ if (can) rw.prefix else "", if (can) "_try" else "", ast.displayName(fname), n, need_min, need_min, need_max, n, if (can) rw.suffix else "" });
            try self.ws("}, ");
            continue;
        }
        // The specialization the monomorphizer made for these arguments
        // (`Node.fn_targets`); a function it could not make one for cannot
        // take them.
        const spec: ?[]const u8 = for (node.fn_targets) |t| {
            if (std.mem.eql(u8, t.func, fname)) break t.spec;
        } else null;
        if (spec == null) {
            try self.w("@panic(\"TypeError: {s}() cannot be called with these arguments\"), ", .{ast.displayName(fname)});
            continue;
        }
        const callee = try self.arena.create(Node);
        callee.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .data = .{ .identifier = .{ .name = spec.? } } };
        const call_node = try self.arena.create(Node);
        call_node.* = .{ .kind = .call, .line = node.line, .col = node.col, .type_id = if (dynamic) 0 else node.type_id, .data = .{ .call = .{ .callee = callee, .args = synth } } };
        if (dynamic) try self.ws("ZyAny.from(");
        // A specialization whose Zig signature raises although the analysis
        // did not wrap the call: unwrapped here (a no-op otherwise).
        const brw = try @import("../exceptions.zig").raiseWrap(self);
        try self.w("{s}__zy_eu(", .{brw.prefix});
        try emitCall(self, call_node, scope);
        try self.w("){s}", .{brw.suffix});
        if (dynamic) try self.ws(")");
        try self.ws(", ");
    }
    if (omitted > 0) {
        if (star_list != null) {
            const rw = try exceptions.raiseWrap(self);
            const can = self.cur_can_raise or self.cur_try_label != null;
            try self.w("else => {s}__zy_bad_fncall{s}(__zyf{d}){s}, ", .{ if (can) rw.prefix else "", if (can) "_try" else "", n, if (can) rw.suffix else "" });
        } else {
            try self.w("else => __zy_bad_fncall(__zyf{d}), ", .{n});
        }
    }
    try self.ws("}; })");
}

// ── Callbacks de C ────────────────────────────────────────────────


/// El trampolín con convención de C de la función `fname` para el callback
/// `cb` (`Callable[[A, B], R]`): se registra para emitirlo al final y se
/// devuelve su nombre.
pub fn callbackTrampoline(self: *Codegen, fname: []const u8, cb: *Type) ![]const u8 {
    // La especialización con los tipos que da C (ver specializeCallbacks).
    var spec: []const u8 = fname;
    for (self.m.instances.items) |inst| {
        if (!std.mem.eql(u8, inst.base_name, fname)) continue;
        if (inst.params.len != cb.params.len) continue;
        var ok = true;
        for (inst.params, 0..) |p, i| {
            if (!p.ty.eql(cb.params[i])) ok = false;
        }
        if (ok) {
            spec = inst.mangled_name;
            break;
        }
    }
    const name = try std.fmt.allocPrint(self.arena, "__zy_cb_{s}", .{spec});
    for (self.c_callbacks.items) |cbk| if (std.mem.eql(u8, cbk.name, name)) return name;
    try self.c_callbacks.append(self.arena, .{ .name = name, .spec = spec, .ty = cb });
    return name;
}


/// Emite los trampolines registrados: reciben los argumentos de C, llaman a
/// la especialización y le devuelven el resultado convertido a su tipo. Una
/// excepción no puede cruzar C: si escapa, termina el programa con su traza.
pub fn emitCallbackTrampolines(self: *Codegen) CodegenError!void {
    for (self.c_callbacks.items) |cbk| {
        try self.w("fn {s}(", .{cbk.name});
        for (cbk.ty.params, 0..) |p, i| {
            if (i > 0) try self.ws(", ");
            try self.w("a{d}: {s}", .{ i, try codegen.cAbiTypeName(self, p) });
        }
        const rt = cbk.ty.ret.?;
        const rtn = try codegen.cAbiTypeName(self, rt);
        try self.w(") callconv(.c) {s} {{\n    return __zy_cb_ret({s}, {s}(", .{ rtn, rtn, cbk.spec });
        for (cbk.ty.params, 0..) |_, i| {
            if (i > 0) try self.ws(", ");
            try self.w("a{d}", .{i});
        }
        try self.ws("));\n}\n\n");
    }
}
