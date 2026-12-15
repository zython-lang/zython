//! `isinstance`, `issubclass`, `type(x)`, `type(x).__name__` and the
//! names and reprs of builtin types.
//!
//! Part of `call.zig` (split from it; the index re-exports every name).

const std = @import("std");
const stdlib = @import("../../stdlib/mod.zig");
const expr_mod = @import("../expr.zig");
const owned_elems_mod = @import("../owned_elems.zig");
const stmt_mod = @import("../stmt.zig");
const ast = @import("../../ast.zig");
const types = @import("../../types.zig");
const static_none = @import("../../static_none.zig");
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

/// True if class `sub` is `target` or transitively derives from it, walking the
/// declared base classes (the MRO order is irrelevant for a membership test).
pub fn classIsSubclassOf(self: *Codegen, sub: []const u8, target: []const u8) bool {
    if (std.mem.eql(u8, sub, target)) return true;
    const cnode = self.m.classes.get(sub) orelse return false;
    const cd = cnode.data.class_def;
    if (cd.bases.len > 0) {
        for (cd.bases) |b| {
            if (classIsSubclassOf(self, b, target)) return true;
        }
    } else if (cd.base) |b| {
        if (classIsSubclassOf(self, b, target)) return true;
    }
    return false;
}


/// The builtin class name a non-instance type corresponds to, for matching
/// against `isinstance(x, int)` etc. Returns null for types with no Python
/// builtin class name we model here.
pub fn builtinTypeName(t: *Type) ?[]const u8 {
    return switch (t.kind) {
        .int => "int",
        .float => "float",
        .bool => "bool",
        .string => "str",
        .list => "list",
        .dict => "dict",
        .set => "set",
        .tuple => "tuple",
        .bytes => "bytes",
        .bytearray => "bytearray",
        .slice => "slice",
        .range => "range",
        .none => "NoneType",
        .dictview => t.class_name,
        // (What the monomorphizer says of a function value, a bound method.)
        .func, .closure, .closure_union, .bound => @import("../../mono/types_resolve/expr_operators.zig").pyTypeName(t),
        // (A generator function's or expression's, or a builtin iterator like
        // `zip`/`map`/`filter`/`enumerate`; `iter_gen_id` is the type of what it iterates.)
        .generator => if (t.gen_id == @import("../../types/store.zig").TypeStore.iter_gen_id) null else if (t.class_name.len > 0) t.class_name else "generator",
        else => null,
    };
}


/// The name of a value's type as `type(x)` shows it (`__name__`, its
/// `repr`): a machine float of 32 bits is the array library's `float32`.
/// (`isinstance` still takes it for a `float`: `math.floating` is `float`
/// here, and the library's `float32` is one of those.)
pub fn typeNameOf(t: *Type) ?[]const u8 {
    if (t.kind == .float and t.float.bits == 32) return "float32";
    return builtinTypeName(t);
}

/// Statically evaluate whether `obj` is an instance of the class named by
/// `cls_node` (or any class in a tuple). Emits a `true`/`false` Zig literal,
/// after still emitting `obj` for its side effects.
/// Is `n` (or an item of the tuple `n`) a built-in type subscripted
/// (`list[int]`, `dict[str, int]`): a parameterized generic, which
/// `isinstance` and `issubclass` do not take (Python's TypeError)?
pub fn isParamGeneric(n: *Node) bool {
    if (n.kind == .tuple) {
        for (n.data.tuple.elements) |e| if (isParamGeneric(e)) return true;
        return false;
    }
    if (n.kind != .index or n.data.index.target.kind != .identifier) return false;
    const t = n.data.index.target.data.identifier.name;
    for ([_][]const u8{ "list", "dict", "set", "frozenset", "tuple", "type" }) |g| if (std.mem.eql(u8, t, g)) return true;
    return false;
}

/// `isinstance(x, list[int])` (`who`: the function): Python's TypeError.
fn emitParamGenericError(self: *Codegen, who: []const u8) CodegenError!void {
    const wrap = try exceptions.wrapFor(self, "TypeError");
    if (wrap) |wr| {
        try self.w("{s}@as(__zy_RErr!bool, __zy_raise(__ZY_TYPE_ERROR, \"{s}() argument 2 cannot be a parameterized generic\")){s}", .{ wr.prefix, who, wr.suffix });
    } else try self.w("__zy_noerr(@as(__zy_RErr!bool, __zy_raise(__ZY_TYPE_ERROR, \"{s}() argument 2 cannot be a parameterized generic\")))", .{who});
}

/// Whether reading `e` does nothing else: names, literals, attributes and
/// items of those (what `isinstance(e, C)` may leave out when the answer is
/// known when compiling).
fn readOnly(e: *Node) bool {
    return switch (e.kind) {
        .member => readOnly(e.data.member.target),
        else => @import("../stmt/raise_reach.zig").pureExpr(e),
    };
}

pub fn emitIsInstance(self: *Codegen, obj: *Node, cls_written: *Node, scope: *Scope) CodegenError!void {
    // `isinstance(f(), C)`, `isinstance((t := x), C)`: the object is
    // evaluated (once) even when its class answers when compiling.
    if (!readOnly(obj) and !self.chain_temps.contains(obj) and !isParamGeneric(cls_written)) {
        const n = self.tmp_counter;
        self.tmp_counter += 1;
        const tn = try std.fmt.allocPrint(self.arena, "__isv{d}", .{n});
        try self.w("__isi{d}: {{ const {s} = ", .{ n, tn });
        try self.emitExpr(obj, scope);
        try self.w("; _ = &{s}; break :__isi{d} ", .{ tn, n });
        try self.chain_temps.put(self.arena, obj, tn);
        defer _ = self.chain_temps.remove(obj);
        try emitIsInstanceKnown(self, obj, cls_written, scope);
        try self.ws("; }");
        return;
    }
    return emitIsInstanceKnown(self, obj, cls_written, scope);
}

fn emitIsInstanceKnown(self: *Codegen, obj: *Node, cls_written: *Node, scope: *Scope) CodegenError!void {
    if (isParamGeneric(cls_written)) return emitParamGenericError(self, "isinstance");
    const obj_ty = self.typeOf(obj);
    const cls_node = try classNamed(self, cls_written);
    // The classes as a value (`isinstance(res, bytes_types)`, a variable
    // holding a tuple of types): decided when it runs.
    if (!clsIsWritten(self, cls_node, scope)) {
        try self.ws("__zy_isinstance_rt(ZyAny.from(");
        try self.emitExpr(obj, scope);
        try self.ws("), ZyAny.from(");
        try self.emitExpr(cls_node, scope);
        try self.ws("))");
        return;
    }
    // Un valor dinámico: lo que guarda se sabe en ejecución, por su etiqueta.
    // (One that may be None, `d.get(k)` of a dict of any values: None as
    // the dynamic None.)
    const opt_dyn = obj_ty != null and obj_ty.?.kind == .optional and obj_ty.?.elem != null and obj_ty.?.elem.?.kind == .dynamic;
    if (obj_ty != null and (obj_ty.?.kind == .dynamic or opt_dyn)) {
        try self.ws("__zy_dyn_isinstance(");
        if (opt_dyn) try self.ws("__zy_conv_as(ZyAny, ");
        try self.emitExpr(obj, scope);
        if (opt_dyn) try self.ws(")");
        try self.ws(", &.{");
        const names: []const *Node = if (cls_node.kind == .tuple) cls_node.data.tuple.elements else &.{cls_node};
        for (names, 0..) |nm, i| {
            if (i > 0) try self.ws(", ");
            const raw = if (nm.kind == .identifier) nm.data.identifier.name else "?";
            const s = if (std.mem.eql(u8, raw, "__zy_math_floating"))
                "floating"
            else if (std.mem.eql(u8, raw, "__zy_math_float32") or std.mem.eql(u8, raw, "__zy_math_single"))
                "float32"
            else if (std.mem.eql(u8, raw, "__zy_math_float64") or std.mem.eql(u8, raw, "__zy_math_double"))
                "float64"
            else
                Codegen.displayName(raw);
            try self.w("\"{s}\"", .{s});
        }
        try self.ws("})");
        return;
    }
    // Una excepción capturada (`except Exception as e`): su clase se sabe en
    // ejecución, por su identificador.
    // (One that may be None, `e.__cause__`: None answers as None does.)
    const exc_opt = obj_ty != null and obj_ty.?.kind == .optional and obj_ty.?.elem != null and
        obj_ty.?.elem.?.kind == .instance and std.mem.eql(u8, obj_ty.?.elem.?.class_name, "__ZyExcVal");
    if (exc_opt or (obj_ty != null and obj_ty.?.kind == .instance and std.mem.eql(u8, obj_ty.?.class_name, "__ZyExcVal"))) {
        const names: []const *Node = if (cls_node.kind == .tuple) cls_node.data.tuple.elements else &.{cls_node};
        const n = self.tmp_counter;
        self.tmp_counter += 1;
        try self.w("__isexc{d}: {{ const __ev = ", .{n});
        try self.emitExpr(obj, scope);
        if (exc_opt) try self.w(" orelse break :__isexc{d} {s}", .{ n, if (isInstanceResult(self, try self.store.mkNone(), cls_node)) "true" else "false" });
        try self.w("; break :__isexc{d} false", .{n});
        for (names) |nm| {
            const id = if (nm.kind == .identifier) exceptions.excIdExpr(self, nm.data.identifier.name) else null;
            if (id) |i| try self.w(" or __zy_exc_isa(__ev.type_id, {s})", .{i});
        }
        try self.ws("; }");
        return;
    }
    // `isinstance(x, deque)`, `isinstance(c, Counter)`...: por la marca del
    // objeto (el resto de nombres, como `dict` o `list`, sigue abajo).
    if (obj_ty != null and (obj_ty.?.kind == .list or obj_ty.?.kind == .dict or obj_ty.?.kind == .dynamic)) {
        const names: []const *Node = if (cls_node.kind == .tuple) cls_node.data.tuple.elements else &.{cls_node};
        var coll_names = std.ArrayList([]const u8).empty;
        var others = false;
        for (names) |nm| {
            if (nm.kind == .identifier and std.mem.startsWith(u8, nm.data.identifier.name, "__zy_collections_")) {
                try coll_names.append(self.arena, nm.data.identifier.name["__zy_collections_".len..]);
            } else others = true;
        }
        if (coll_names.items.len > 0) {
            const n = self.tmp_counter;
            self.tmp_counter += 1;
            try self.w("__isc{d}: {{ const __cv = ", .{n});
            // (A dynamic value: as what it holds is, `ZyAny.kind`.)
            if (obj_ty.?.kind == .dynamic) try self.ws("ZyAny.kind(");
            try self.emitExpr(obj, scope);
            if (obj_ty.?.kind == .dynamic) try self.ws(")");
            try self.w("; _ = &__cv; break :__isc{d} false", .{n});
            for (coll_names.items) |cn| {
                // A dynamic value: by what it holds.
                if (obj_ty.?.kind == .dynamic) {
                    if (std.mem.eql(u8, cn, "deque")) try self.ws(" or (__cv == .list and __cv.asList().is_deque)");
                    if (std.mem.eql(u8, cn, "Counter")) try self.ws(" or (__cv == .dict and __cv.asDict().hidx.mode == __ZyDictMode.counter)");
                    if (std.mem.eql(u8, cn, "OrderedDict")) try self.ws(" or (__cv == .dict and __cv.asDict().hidx.mode == __ZyDictMode.ordered)");
                    if (std.mem.eql(u8, cn, "defaultdict")) try self.ws(" or (__cv == .dict and __cv.asDict().hidx.mode != 0 and __cv.asDict().hidx.mode < __ZyDictMode.counter)");
                } else if (obj_ty.?.kind == .list) {
                    if (std.mem.eql(u8, cn, "deque")) try self.ws(" or __cv.is_deque");
                } else {
                    if (std.mem.eql(u8, cn, "Counter")) try self.ws(" or __cv.hidx.mode == __ZyDictMode.counter");
                    if (std.mem.eql(u8, cn, "OrderedDict")) try self.ws(" or __cv.hidx.mode == __ZyDictMode.ordered");
                    if (std.mem.eql(u8, cn, "defaultdict")) try self.ws(" or (__cv.hidx.mode != 0 and __cv.hidx.mode < __ZyDictMode.counter)");
                }
            }
            if (others) {
                // Los demás nombres de la tupla, como siempre.
                const rest = try self.arena.alloc(*Node, names.len - coll_names.items.len);
                var k: usize = 0;
                for (names) |nm| {
                    if (nm.kind == .identifier and std.mem.startsWith(u8, nm.data.identifier.name, "__zy_collections_")) continue;
                    rest[k] = nm;
                    k += 1;
                }
                try self.ws(" or ");
                const tup = try self.arena.create(Node);
                tup.* = cls_node.*;
                tup.kind = .tuple;
                tup.data = .{ .tuple = .{ .elements = rest } };
                try emitIsInstance(self, obj, if (rest.len == 1) rest[0] else tup, scope);
            }
            try self.ws("; }");
            return;
        }
    }
    // Una lista puede ser una tupla de longitud variable, y un conjunto un
    // frozenset: `tuple`/`list` y `set`/`frozenset` se deciden al ejecutar.
    if (obj_ty != null and ((obj_ty.?.kind == .list and obj_ty.?.fixed_len == null) or obj_ty.?.kind == .set)) {
        const is_list = obj_ty.?.kind == .list;
        const names: []const *Node = if (cls_node.kind == .tuple) cls_node.data.tuple.elements else &.{cls_node};
        var want_a = false; // tuple / frozenset
        var want_b = false; // list / set
        for (names) |nm| {
            if (nm.kind != .identifier) continue;
            const s = nm.data.identifier.name;
            if (std.mem.eql(u8, s, if (is_list) "tuple" else "frozenset")) want_a = true;
            if (std.mem.eql(u8, s, if (is_list) "list" else "set")) want_b = true;
        }
        if (want_a or want_b) {
            const flag = if (is_list) "__zy_is_vtuple(" else "((";
            const close = if (is_list) ")" else ").frozen)";
            try self.ws("(");
            if (want_a and want_b) {
                try self.ws("true");
            } else {
                if (want_b) try self.ws("!");
                try self.ws(flag);
                try self.emitExpr(obj, scope);
                try self.ws(close);
            }
            try self.ws(")");
            return;
        }
    }
    // Un opcional: lo que diga su contenido cuando no es None (y `NoneType`
    // cuando lo es); se decide al ejecutar.
    if (obj_ty != null and obj_ty.?.kind == .optional and obj_ty.?.elem != null) {
        const names: []const *Node = if (cls_node.kind == .tuple) cls_node.data.tuple.elements else &.{cls_node};
        var some = false;
        var none = false;
        for (names) |nm| {
            if (nm.kind == .identifier and std.mem.eql(u8, nm.data.identifier.name, "NoneType")) none = true;
            // `type(None)`.
            if (nm.kind == .call and nm.data.call.callee.kind == .identifier and
                std.mem.eql(u8, nm.data.call.callee.data.identifier.name, "type") and
                nm.data.call.args.len == 1 and nm.data.call.args[0].kind == .none_literal) none = true;
        }
        // (Of a list, which may be a tuple of any length, or a set, which may
        // be a frozenset: its flag, when it is not None.)
        const el = obj_ty.?.elem.?;
        if ((el.kind == .list and el.fixed_len == null) or el.kind == .set) {
            const is_list = el.kind == .list;
            var want_a = false;
            var want_b = false;
            for (names) |nm| {
                if (nm.kind != .identifier) continue;
                const s = nm.data.identifier.name;
                if (std.mem.eql(u8, s, if (is_list) "tuple" else "frozenset")) want_a = true;
                if (std.mem.eql(u8, s, if (is_list) "list" else "set")) want_b = true;
            }
            if (want_a != want_b) {
                const n = self.tmp_counter;
                self.tmp_counter += 1;
                try self.ws("(if (");
                try self.emitExpr(obj, scope);
                try self.w(") |__isv{d}| ({s}{s}__isv{d}{s}) else {s})", .{
                    n,                                         if (want_b) "!" else "",
                    if (is_list) "__zy_is_vtuple(" else "((", n,
                    if (is_list) ")" else ").frozen)",         if (none) "true" else "false",
                });
                return;
            }
        }
        some = isInstanceResult(self, obj_ty.?.elem, cls_node);
        if (some != none) {
            try self.ws("((");
            try self.emitExpr(obj, scope);
            try self.w(") {s} null)", .{if (some) "!=" else "=="});
            return;
        }
    }
    // An object of a hierarchy (`__ZyPoly_<base>`, or one that may be None):
    // by the class of the one it holds, when the classes of the hierarchy
    // answer differently.
    if (@import("../classes.zig").polyOf(obj_ty)) |pt| {
        const subs = self.m.polySubclasses(pt.class_name);
        var yes = std.ArrayList([]const u8).empty;
        for (subs) |sc| if (isInstanceResult(self, try self.store.mkInstance(sc), cls_node)) try yes.append(self.arena, sc);
        if (yes.items.len != 0 and yes.items.len != subs.len) {
            const opt = obj_ty.?.kind == .optional;
            const n = self.tmp_counter;
            self.tmp_counter += 1;
            if (opt) {
                try self.ws("(if (");
                try self.emitExpr(obj, scope);
                try self.w(") |__isp{d}| switch (__isp{d}) {{ ", .{ n, n });
            } else {
                try self.ws("(switch (");
                try self.emitExpr(obj, scope);
                try self.ws(") { ");
            }
            for (yes.items, 0..) |sc, i| try self.w("{s}.@\"{s}\"", .{ if (i > 0) ", " else "", sc });
            try self.ws(" => true, else => false }");
            if (opt) try self.w(" else {s}", .{if (isInstanceResult(self, try self.store.mkNone(), cls_node)) "true" else "false"});
            try self.ws(")");
            return;
        }
    }
    const result = isInstanceResult(self, obj_ty, cls_node);
    // `obj` se nombra en `@TypeOf` (cuenta como uso, sin el error de "descarte
    // inútil" si el parámetro se usa después); el resultado es estático.
    // A lambda or a built-in function (`isinstance(len, ...)`) has no
    // value of its own to name.
    const plain_fn = obj.kind == .lambda_expr or (obj_ty != null and obj_ty.?.kind == .func and
        (std.mem.startsWith(u8, obj_ty.?.class_name, "zy___bi_") or std.mem.startsWith(u8, obj_ty.?.class_name, "zy___st_")));
    if (plain_fn) return self.ws(if (result) "true" else "false");
    // A built-in function named as a value (`isinstance(len, ...)`).
    if (obj.kind == .identifier and scope.lookup(obj.data.identifier.name) == null and
        !self.m.funcs.contains(obj.data.identifier.name) and !self.m.classes.contains(obj.data.identifier.name) and
        (obj_ty == null or obj_ty.?.kind == .unknown or obj_ty.?.kind == .func))
    {
        const cn: []const u8 = if (cls_node.kind == .member) cls_node.data.member.name else if (cls_node.kind == .identifier) cls_node.data.identifier.name else "";
        const tn = if (std.mem.lastIndexOf(u8, cn, "__")) |k| cn[k + 2 ..] else cn;
        const yes = std.mem.eql(u8, tn, "BuiltinFunctionType") or std.mem.eql(u8, tn, "BuiltinMethodType") or std.mem.eql(u8, tn, "object") or std.mem.eql(u8, tn, "Callable") or std.mem.eql(u8, tn, "Hashable");
        return self.ws(if (yes) "true" else "false");
    }
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("__isinst{d}: {{ _ = @TypeOf(", .{n});
    try self.emitExpr(obj, scope);
    try self.w("); break :__isinst{d} {s}; }}", .{ n, if (result) "true" else "false" });
}


/// The classes of `isinstance(x, cls)` by their names: a variable that is a
/// class (`cls` in a classmethod), the class it stands for.
fn classNamed(self: *Codegen, n: *Node) CodegenError!*Node {
    switch (n.kind) {
        // (Also `self.__class__`, `type(self)`: the class they are.)
        .identifier, .member, .call => {
            const t = self.typeOf(n) orelse return n;
            if (t.kind != .instance or !t.is_class_ref or t.is_polymorphic or !self.m.classes.contains(t.class_name)) return n;
            if (n.kind == .identifier and std.mem.eql(u8, t.class_name, n.data.identifier.name)) return n;
            const c = try self.arena.create(Node);
            c.* = n.*;
            c.kind = .identifier;
            c.data = .{ .identifier = .{ .name = t.class_name } };
            return c;
        },
        .tuple => {
            const els = try self.arena.alloc(*Node, n.data.tuple.elements.len);
            var changed = false;
            for (n.data.tuple.elements, 0..) |e, i| {
                els[i] = try classNamed(self, e);
                if (els[i] != e) changed = true;
            }
            if (!changed) return n;
            const c = try self.arena.create(Node);
            c.* = n.*;
            c.data = .{ .tuple = .{ .elements = els } };
            return c;
        },
        else => return n,
    }
}

/// Compute the boolean result for `isinstance(obj, cls_node)` given the object's
/// static type. Handles a single class name, a builtin type name, and a tuple
/// of class names.
pub fn isInstanceResult(self: *Codegen, obj_ty: ?*Type, cls_node: *Node) bool {
    // A tuple of classes: true if any matches.
    if (cls_node.kind == .tuple) {
        for (cls_node.data.tuple.elements) |el| {
            if (isInstanceResult(self, obj_ty, el)) return true;
        }
        return false;
    }
    // `type(None)` / `NoneType`: None itself.
    const none_cls = (cls_node.kind == .call and cls_node.data.call.callee.kind == .identifier and
        std.mem.eql(u8, cls_node.data.call.callee.data.identifier.name, "type") and
        cls_node.data.call.args.len == 1 and cls_node.data.call.args[0].kind == .none_literal) or
        (cls_node.kind == .identifier and std.mem.eql(u8, cls_node.data.identifier.name, "NoneType"));
    if (none_cls) return if (obj_ty) |t| (t.kind == .none or t.kind == .void) else false;
    if (cls_node.kind != .identifier) return false;
    const cls_name = cls_node.data.identifier.name;
    // Todo valor es un `object`.
    if (std.mem.eql(u8, cls_name, "object")) return true;
    const ty = obj_ty orelse return false;
    // The abstract classes of `collections.abc`: the built-in types are
    // registered as their virtual subclasses (static_none's table); a class
    // of the program, by deriving from it or having the methods it looks for.
    if (static_none.abcName(cls_name)) |an| {
        if (ty.kind == .instance and !ty.is_class_ref and self.m.classes.contains(ty.class_name)) {
            var sc = Scope.init(self.arena);
            if (static_none.abcInstanceOfClass(an, cls_name, ty.class_name, @import("../stmt/none_narrowing.zig").NoneCtx{ .cg = self, .scope = &sc })) |v| return v;
        } else {
            if (static_none.abcInstanceOfBuiltin(an, ty)) |v| return v;
            // A list that may be a tuple, a set that may be a frozenset: as
            // its type says.
            const names = static_none.builtinNames(ty) orelse return false;
            return static_none.abcHasBuiltin(an, names[0]) orelse false;
        }
    }
    // An exception class held as a value is a class too.
    if (ty.kind == .instance and !ty.is_class_ref and std.mem.eql(u8, ty.class_name, "__ZyExcClass") and std.mem.eql(u8, cls_name, "type")) return true;
    // A class is an instance of `type`, and of its metaclass and that
    // metaclass's bases; not of itself.
    if (ty.kind == .instance and ty.is_class_ref) {
        if (std.mem.eql(u8, cls_name, "type")) return true;
        const meta = classes_mod.metaclassOf(self, ty.class_name, 0) orelse return false;
        return classIsSubclassOf(self, meta, cls_name);
    }
    if (ty.kind == .instance) {
        if (classIsSubclassOf(self, ty.class_name, cls_name)) return true;
        // A runtime class named by its constructor (`threading.Thread`,
        // `socket.socket`): the object type it makes.
        if (nativeClassType(cls_name)) |ot| if (std.mem.eql(u8, ty.class_name, ot)) return true;
        // `class L(list)`: an instance of `list`.
        // (A named tuple: a `tuple`.)
        if (!std.mem.eql(u8, cls_name, "object") and @import("../../mono/classes.zig").builtinBased(self.m, ty.class_name, cls_name)) return true;
        // An `IntEnum`/`IntFlag` member is an `int`; a `StrEnum` one, a `str`.
        if (std.mem.eql(u8, cls_name, "int") or std.mem.eql(u8, cls_name, "str")) {
            const want: []const []const u8 = if (std.mem.eql(u8, cls_name, "int")) &.{ "IntEnum", "IntFlag" } else &.{"StrEnum"};
            var it = self.m.classes.keyIterator();
            while (it.next()) |k| {
                for (want) |w| if (std.mem.eql(u8, Codegen.displayName(k.*), w) or std.mem.endsWith(u8, k.*, w)) {
                    if (std.mem.endsWith(u8, k.*, w) and classIsSubclassOf(self, ty.class_name, k.*)) return true;
                };
            }
        }
        return false;
    }
    // `math` floating scalar types: `math.float32` is a `math.floating` (and
    // `math.float32`), NOT a Python `float` (64-bit); `float`/`math.float64`
    // are both `float` and `math.floating`.
    if (ty.kind == .float) {
        if (std.mem.eql(u8, cls_name, "__zy_math_floating") or std.mem.eql(u8, cls_name, "floating")) return true;
        if (std.mem.eql(u8, cls_name, "__zy_math_float32") or std.mem.eql(u8, cls_name, "__zy_math_single") or std.mem.eql(u8, cls_name, "float32")) return ty.float.bits == 32;
        if (std.mem.eql(u8, cls_name, "__zy_math_float64") or std.mem.eql(u8, cls_name, "__zy_math_double") or std.mem.eql(u8, cls_name, "float64")) return ty.float.bits != 32;
        if (std.mem.eql(u8, cls_name, "float")) return ty.float.bits != 32;
        return false;
    }
    if (std.mem.eql(u8, cls_name, "__zy_math_floating") or std.mem.eql(u8, cls_name, "__zy_math_float32") or
        std.mem.eql(u8, cls_name, "__zy_math_float64") or std.mem.eql(u8, cls_name, "__zy_math_single") or
        std.mem.eql(u8, cls_name, "__zy_math_double")) return false;
    // Non-instance value: match against its builtin class name. `bool` is also
    // an `int` in Python, mirror that subtype relationship.
    if (builtinTypeName(ty)) |bn| {
        if (std.mem.eql(u8, bn, cls_name)) return true;
        if (ty.kind == .bool and std.mem.eql(u8, cls_name, "int")) return true;
    }
    return false;
}


/// The object type a native constructor makes (`__zy_threading_Thread` makes
/// `__ZyThread`): the runtime class it stands for in `isinstance`.
fn nativeClassType(name: []const u8) ?[]const u8 {
    const mem = @import("../../stdlib/mod.zig").findSymbol(name) orelse return null;
    if (mem.ret != .obj) return null;
    return mem.obj_type;
}

/// Statically evaluate `issubclass(A, B)` from class-name identifiers (B may be
/// a tuple of classes). Emits a `true`/`false` Zig literal.
fn isExcClassVal(self: *Codegen, n: *Node) bool {
    const t0 = self.typeOf(n) orelse return false;
    const t = if (t0.kind == .optional and t0.elem != null) t0.elem.? else t0;
    // (Or an exception value standing for its class: `exc_type` of an
    // `__exit__`, `issubclass(et, ValueError)`.)
    return t.kind == .instance and (std.mem.eql(u8, t.class_name, "__ZyExcClass") or std.mem.eql(u8, t.class_name, "__ZyExcVal"));
}

/// The id of an exception class operand: a class value's `.id`, or the id of
/// an exception class named directly. null if it is neither.
fn excClassId(self: *Codegen, n: *Node, scope: *Scope) CodegenError!bool {
    if (n.kind == .identifier and scope.lookup(n.data.identifier.name) == null) {
        if (@import("../exceptions.zig").excIdExpr(self, n.data.identifier.name)) |id| {
            try self.ws(id);
            return true;
        }
    }
    // A value: its class's id as the value holds it when it runs (an
    // exception class, a class of the program, a dynamic value of either).
    if (isExcClassVal(self, n) or isClassValue(self, n)) {
        try self.ws("__zy_exc_class_id(");
        try self.emitExpr(n, scope);
        try self.ws(")");
        return true;
    }
    return false;
}

/// A value that may hold a class (`cat` a parameter given `UserWarning` or
/// a subclass of it): dynamic, or a class of the program held as itself.
fn isClassValue(self: *Codegen, n: *Node) bool {
    const t = self.typeOf(n) orelse return false;
    return t.kind == .dynamic or (t.kind == .instance and t.is_class_ref);
}

pub fn emitIsSubclass(self: *Codegen, a_node: *Node, b_node: *Node, scope: *Scope) CodegenError!void {
    if (isParamGeneric(b_node)) return emitParamGenericError(self, "issubclass");
    // `issubclass(cat, Warning)` with `cat` an exception class held in a
    // variable: the runtime hierarchy of exception ids.
    const b_any = isExcClassVal(self, b_node) or (b_node.kind == .tuple and for (b_node.data.tuple.elements) |e| {
        if (isExcClassVal(self, e)) break true;
    } else false);
    if (isExcClassVal(self, a_node) or b_any) {
        const bs: []const *Node = if (b_node.kind == .tuple) b_node.data.tuple.elements else &.{b_node};
        try self.ws("(false");
        for (bs) |bn| {
            try self.ws(" or __zy_exc_isa(");
            if (!try excClassId(self, a_node, scope)) try self.ws("0");
            try self.ws(", ");
            if (!try excClassId(self, bn, scope)) try self.ws("0xffffffff");
            try self.ws(")");
        }
        try self.ws(")");
        return;
    }
    // A class held as a value on either side: decided when it runs.
    if (heldClass(self, a_node) or !clsIsWritten(self, b_node, scope)) {
        try self.ws("__zy_issubclass_rt(ZyAny.from(");
        try self.emitExpr(a_node, scope);
        try self.ws("), ZyAny.from(");
        try self.emitExpr(b_node, scope);
        try self.ws("))");
        return;
    }
    const result = isSubclassResult(self, a_node, b_node);
    try self.ws(if (result) "true" else "false");
}


pub fn isSubclassResult(self: *Codegen, a_node: *Node, b_node: *Node) bool {
    const a_name = writtenClassName(self, a_node) orelse return false;
    if (b_node.kind == .tuple) {
        for (b_node.data.tuple.elements) |el| {
            if (isSubclassResult(self, a_node, el)) return true;
        }
        return false;
    }
    const b_name = writtenClassName(self, b_node) orelse return false;
    return classIsSubclassOf(self, a_name, b_name);
}

/// The class a name stands for: the class it holds when it is bound to one
/// (`arraytype` a parameter given `array.array`), else the name itself.
fn writtenClassName(self: *Codegen, n: *Node) ?[]const u8 {
    if (n.kind != .identifier) return null;
    if (self.typeOf(n)) |t| if (t.kind == .instance and t.is_class_ref) return t.class_name;
    return n.data.identifier.name;
}


/// Emit `type(obj)` as the runtime type's name string (e.g. "MyClass", "int").
/// For a class instance this is the (static) class name; for builtin values it
/// is the corresponding Python type name. The result is a `[]const u8` so it
/// prints and compares like Python's `type(x).__name__`-style usage.
pub fn emitTypeOf(self: *Codegen, obj: *Node, scope: *Scope) CodegenError!void {
    // An object of the runtime: the type object as it names its type.
    if (self.typeOf(obj)) |t| if (isRuntimeObj(self, t)) {
        const n = self.tmp_counter;
        self.tmp_counter += 1;
        try self.w("(__rtt{d}: {{ const __tq{d} = ", .{ n, n });
        try self.emitExpr(obj, scope);
        try self.w("; break :__rtt{d} __zy_rt_type(__tq{d}); }})", .{ n, n });
        return;
    };
    // A caught exception (`except SyntaxError as e: type(e)`): its class,
    // the same object as the name of a builtin one (`type(e) is
    // SyntaxError`), `__zy_exc_type_of`.
    if (self.typeOf(obj)) |t| if (t.kind == .instance and !t.is_class_ref and std.mem.eql(u8, t.class_name, "__ZyExcVal")) {
        try self.ws("__zy_exc_type_of(");
        try self.emitExpr(obj, scope);
        try self.ws(")");
        return;
    };
    // A class of the program held as itself (`type(B)`): its metaclass,
    // `type` when no class of its line names one.
    if (self.typeOf(obj)) |t| if (t.kind == .instance and t.is_class_ref and plainMeta(self, t.class_name, 0)) {
        try self.ws("__zy_type_named(\"type\")");
        return;
    };
    // An object of a class of the program (or of no fixed type): the type
    // object of its type, which it carries (a subclass's, if it is one), not
    // one of its name (two classes may share one).
    if (self.typeOf(obj)) |t| if (t.kind == .dynamic or (t.kind == .instance and !t.is_class_ref and self.m.classes.contains(t.class_name))) {
        try self.ws("__zy_type_of_any(ZyAny.from(");
        try self.emitExpr(obj, scope);
        try self.ws("))");
        return;
    };
    // A machine float of 32 bits: the array library's `float32`.
    if (self.typeOf(obj)) |t| if (t.kind == .float and t.float.bits == 32) {
        try self.ws("__zy_type_named_in(");
        try emitTypeName(self, obj, scope);
        try self.ws(", \"math\")");
        return;
    };
    try self.ws("__zy_type_named(");
    try emitTypeName(self, obj, scope);
    try self.ws(")");
}

/// `type(x)` as the text of its repr (`<class 'int'>`).
pub fn emitTypeRepr(self: *Codegen, obj: *Node, scope: *Scope) CodegenError!void {
    const ty = self.typeOf(obj);
    // Python's repr for a type object: `<class 'int'>` for builtins and
    // `<class '__main__.MyClass'>` for user-defined classes. Encoding the
    // type as this repr string keeps `print(type(x))` faithful while still
    // letting `type(a) == type(b)` compare correctly (same type -> same str).
    // An object of the runtime: as it names its own type.
    if (ty != null and isRuntimeObj(self, ty.?)) return emitRuntimeTypename(self, obj, scope, false);
    var repr: []const u8 = "<class 'object'>";
    if (ty) |t| {
        if (t.kind == .instance and t.is_class_ref and plainMeta(self, t.class_name, 0)) {
            repr = "<class 'type'>";
        } else if (t.kind == .instance) {
            repr = try std.fmt.allocPrint(self.arena, "<class '{s}.{s}'>", .{ if (self.m.classes.get(t.class_name)) |cn| cn.data.class_def.py_module else "__main__", Codegen.displayName(t.class_name) });
        } else if (typeNameOf(t)) |bn| {
            repr = try std.fmt.allocPrint(self.arena, "<class '{s}'>", .{bn});
        } else if (t.kind == .none) {
            repr = "<class 'NoneType'>";
        }
    }
    // Un valor dinámico no tiene un tipo estático: el suyo se sabe en
    // ejecución, mirando qué guarda.
    if (ty != null and ty.?.kind == .dynamic) {
        try self.ws("__zy_dyn_typename(");
        try self.emitExpr(obj, scope);
        try self.ws(")");
        return;
    }
    try emitTypeConst(self, obj, scope, repr);
}


/// An object of the runtime (`__Zy*`, not a class of the program nor a
/// caught exception): the runtime names its type.
fn isRuntimeObj(self: *Codegen, t: *const types.Type) bool {
    return t.kind == .instance and !t.is_class_ref and std.mem.startsWith(u8, t.class_name, "__Zy") and
        !std.mem.eql(u8, t.class_name, "__ZyExcVal") and !self.m.classes.contains(t.class_name);
}

/// `type(x)` (`<class '_asyncio.Task'>`) or, with `name_only`, its
/// `__name__` (`Task`), from the runtime object's own declarations.
fn emitRuntimeTypename(self: *Codegen, obj: *Node, scope: *Scope, name_only: bool) CodegenError!void {
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("(__rtn{d}: {{ const __tq{d} = ", .{ n, n });
    try self.emitExpr(obj, scope);
    if (name_only) {
        try self.w("; break :__rtn{d} __zy_type_repr_name(__zy_rt_typename_v(__tq{d})); }})", .{ n, n });
    } else try self.w("; break :__rtn{d} __zy_rt_typename_v(__tq{d}); }})", .{ n, n });
}

/// `type(x).__name__`: solo el nombre (`int`, `Punto`), sin el `<class '...'>`.
pub fn emitTypeName(self: *Codegen, obj: *Node, scope: *Scope) CodegenError!void {
    const ty = self.typeOf(obj);
    // `type(B).__name__` of a class with no metaclass: `type`.
    if (ty != null and ty.?.kind == .instance and ty.?.is_class_ref and plainMeta(self, ty.?.class_name, 0)) {
        try self.ws("\"type\"");
        return;
    }
    if (ty != null and ty.?.kind == .dynamic) {
        try self.ws("__zy_type_repr_name(__zy_dyn_typename(");
        try self.emitExpr(obj, scope);
        try self.ws("))");
        return;
    }
    if (ty != null and ty.?.kind == .instance and std.mem.eql(u8, ty.?.class_name, "__ZyExcVal")) {
        try self.ws("__zy_exc_short_name((");
        try self.emitExpr(obj, scope);
        try self.ws(").type_id)");
        return;
    }
    // Un opcional: `NoneType` o el nombre de lo que guarda.
    if (ty != null and ty.?.kind == .optional and ty.?.elem != null) {
        const inner = ty.?.elem.?;
        const n = self.tmp_counter;
        self.tmp_counter += 1;
        try self.ws("(if (");
        try self.emitExpr(obj, scope);
        try self.w(") |__tv{d}| ", .{n});
        if (inner.kind == .instance and std.mem.eql(u8, inner.class_name, "__ZyExcVal")) {
            try self.w("__zy_exc_short_name(__tv{d}.type_id)", .{n});
        } else if (isRuntimeObj(self, inner)) {
            try self.w("__zy_type_repr_name(__zy_rt_typename_v(__tv{d}))", .{n});
        } else if (inner.kind == .dynamic or inner.kind == .unknown) {
            // (A value of no fixed type: its type when it runs.)
            try self.w("__zy_type_repr_name(__zy_dyn_typename(__tv{d}))", .{n});
        } else if (inner.kind == .instance) {
            try self.w("blk: {{ _ = __tv{d}; break :blk \"{s}\"; }}", .{ n, Codegen.displayName(inner.class_name) });
        } else {
            try self.w("blk: {{ _ = __tv{d}; break :blk \"{s}\"; }}", .{ n, typeNameOf(inner) orelse "object" });
        }
        try self.ws(" else \"NoneType\")");
        return;
    }
    // Una lista puede ser una tupla de longitud variable (`*args`): se mira
    // al ejecutar.
    if (ty != null and ty.?.kind == .list and ty.?.fixed_len == null) {
        try self.ws("__zy_list_type_name(");
        try self.emitExpr(obj, scope);
        try self.ws(")");
        return;
    }
    // Un dict puede ser un Counter, un defaultdict o un OrderedDict.
    if (ty != null and ty.?.kind == .dict) {
        try self.ws("__zy_dict_type_name(");
        try self.emitExpr(obj, scope);
        try self.ws(")");
        return;
    }
    // Un conjunto puede ser un frozenset.
    if (ty != null and ty.?.kind == .set) {
        try self.ws("(if ((");
        try self.emitExpr(obj, scope);
        try self.ws(").frozen) \"frozenset\" else \"set\")");
        return;
    }
    // An object of a class with subclasses may be any of them (a
    // polymorphic value): its own class, read from the value.
    if (ty != null and ty.?.kind == .instance and !ty.?.is_class_ref and self.m.classes.contains(ty.?.class_name) and
        (ty.?.is_polymorphic or @import("../classes.zig").hasSubclass(self, ty.?.class_name)))
    {
        try self.ws("__zy_obj_pyname(");
        try self.emitExpr(obj, scope);
        try self.ws(")");
        return;
    }
    if (ty != null and isRuntimeObj(self, ty.?)) return emitRuntimeTypename(self, obj, scope, true);
    var name: []const u8 = "object";
    if (ty) |t| {
        if (t.kind == .instance) {
            name = Codegen.displayName(t.class_name);
        } else if (typeNameOf(t)) |bn| {
            name = bn;
        } else if (t.kind == .none) {
            name = "NoneType";
        }
    }
    try emitTypeConst(self, obj, scope, name);
}


/// El texto de un tipo conocido al compilar. El argumento solo se evalúa si
/// puede tener efectos (una llamada): descartar un nombre que se usa en otro
/// sitio es un error en Zig.
pub fn emitTypeConst(self: *Codegen, obj: *Node, scope: *Scope, text: []const u8) CodegenError!void {
    const pure = switch (obj.kind) {
        .identifier, .int_literal, .float_literal, .string_literal, .bool_literal, .none_literal, .member => true,
        else => false,
    };
    // Una variable local: se nombra igual (si no, podría quedar sin usar y
    // Zig no lo admite).
    const local = obj.kind == .identifier and scope.has(obj.data.identifier.name);
    if (pure and !local) {
        try self.w("@as([]const u8, \"{s}\")", .{text});
        return;
    }
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    if (local) {
        try self.w("__typeof{d}: {{ _ = &", .{n});
        try self.emitExpr(obj, scope);
        try self.w("; break :__typeof{d} @as([]const u8, \"{s}\"); }}", .{ n, text });
        return;
    }
    try self.w("__typeof{d}: {{ _ = ", .{n});
    try self.emitExpr(obj, scope);
    try self.w("; break :__typeof{d} @as([]const u8, \"{s}\"); }}", .{ n, text });
}


/// Whether the classes of an `isinstance` are written as names (a class, a
/// builtin type, an exception, a tuple of them), not a value computed or
/// held in a variable.
fn clsIsWritten(self: *Codegen, n: *Node, scope: *Scope) bool {
    return switch (n.kind) {
        .tuple => blk: {
            for (n.data.tuple.elements) |e| if (!clsIsWritten(self, e, scope)) break :blk false;
            break :blk true;
        },
        .identifier => blk: {
            const nm = n.data.identifier.name;
            if (scope.lookup(nm)) |t| break :blk t.kind == .instance and t.is_class_ref;
            if (self.m.module_names.contains(nm) and !self.m.classes.contains(nm)) break :blk false;
            break :blk true;
        },
        // `type(None)`, `pkg.Class`, `C[int]`: written; a value that holds
        // a class (`classes[i]`, `get_class()`) is known when it runs.
        else => (n.kind == .call or n.kind == .member or n.kind == .index) and !heldClass(self, n),
    };
}

/// A class expression whose value is a class object held at run time (a
/// dynamic value): `isinstance`/`issubclass` decide on it when they run.
fn heldClass(self: *Codegen, n: *Node) bool {
    const t = self.typeOf(n) orelse return false;
    return t.kind == .dynamic;
}

/// `type(x) == str`: el nombre de un tipo integrado escrito a pelo. Python lo
/// compara con un objeto-tipo; aquí `type()` da su repr, así que basta con
/// traducir el nombre a ese mismo texto. Devuelve null si no es uno.
pub fn builtinTypeRepr(arena: std.mem.Allocator, name: []const u8) ?[]const u8 {
    const names = [_][]const u8{
        "int",       "float",  "str",   "bool",      "list",  "dict",
        "set",       "tuple",  "bytes", "bytearray", "range", "complex",
        "frozenset", "object",
    };
    for (names) |n| {
        if (std.mem.eql(u8, n, name)) {
            return std.fmt.allocPrint(arena, "<class '{s}'>", .{n}) catch null;
        }
    }
    return null;
}

/// Whether the class and every class of the program among its bases name no
/// metaclass (and none is a builtin's or an enum's): its type is `type`.
fn plainMeta(self: *Codegen, class_name: []const u8, depth: u32) bool {
    if (depth > 32) return false;
    const cn = self.m.classes.get(class_name) orelse return false;
    const cd = cn.data.class_def;
    if (cd.metaclass != null) return false;
    for (cd.bases) |b| {
        if (std.mem.eql(u8, b, "object")) continue;
        if (!plainMeta(self, b, depth + 1)) return false;
    }
    return true;
}
