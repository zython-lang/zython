//! Builtins that walk an iterable: `list`, `set`, `sum`, `sorted`, `min`,
//! `max`, `map`, `filter`, `zip`, `enumerate`, `any`, `all`... and the
//! callables passed to them (`key=`).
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

/// Un iterable como argumento de un integrado que lo recorre (`sum`, `min`,
/// `any`...): `bytes` y `bytearray` se recorren como enteros.
pub fn emitIterArg(self: *Codegen, n: *Node, scope: *Scope) CodegenError!void {
    const t = self.typeOf(n);
    if (try emitIterObjAsList(self, n, scope)) return;
    if (t != null and (t.?.kind == .bytes or t.?.kind == .bytearray)) {
        try self.ws("__zy_b_ints(");
        try self.emitExpr(n, scope);
        try self.ws(")");
        return;
    }
    // Un generador cuyo cuerpo lanza: se agota aquí, propagando la excepción.
    if (exceptions.genRaises(self, t)) {
        const wr = try exceptions.raiseWrap(self);
        try self.ws(wr.prefix);
        try self.ws("__zy_gen_list_try(");
        try self.emitExpr(n, scope);
        try self.ws(")");
        try self.ws(wr.suffix);
        return;
    }
    // Una tupla fija (un struct de Zig) de elementos del mismo tipo: su lista.
    if (t != null and t.?.kind == .tuple and t.?.tuple_elems.len > 0) {
        const e0 = t.?.tuple_elems[0];
        var same = true;
        for (t.?.tuple_elems[1..]) |e| if (!e.eql(e0)) {
            same = false;
        };
        if (same) {
            try self.w("__zy_list_copy({s}, ", .{try types.zigTypeName(self.arena, e0)});
            try self.emitExpr(n, scope);
            try self.ws(")");
            return;
        }
    }
    // Recorrer un dict da sus claves.
    if (t != null and t.?.kind == .dict) {
        try self.ws("(");
        try self.emitExpr(n, scope);
        try self.ws(").keysList()");
        return;
    }
    try self.emitExpr(n, scope);
}


/// Un objeto con `__iter__`/`__next__` recorrido entero: una lista con lo
/// que da (lo que consumen `list()`, `sum()`, una comprensión...). false si
/// `n` no es un objeto iterador.
pub fn emitIterObjAsList(self: *Codegen, n: *Node, scope: *Scope) CodegenError!bool {
    const p = (try iterObjParts(self, n)) orelse return false;
    const k = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("__itl{d}: {{ var __ol{d} = ZyList({s}).init(); const __oi{d} = {s}___iter__(", .{ k, k, p.et, k, p.obj_class });
    try self.emitExpr(n, scope);
    try self.ws(")");
    if (p.iter_raises) try self.w(" catch {{ {s} }}", .{p.fail});
    try self.ws("; ");
    if (p.raises) {
        try self.w("while (true) {{ const __os{d} = {s}___next__(__oi{d}) catch {{ if (__zy_exc_isa(__zy_exc.type_id, __ZY_STOP_ITERATION)) break; {s} }}; ", .{ k, p.iter_class, k, p.fail });
        try self.w("__ol{d}.append(__os{d} orelse break); }} ", .{ k, k });
    } else {
        try self.w("while ({s}___next__(__oi{d})) |__ox{d}| __ol{d}.append(__ox{d}); ", .{ p.iter_class, k, k, k, k });
    }
    try self.w("break :__itl{d} __ol{d}; }}", .{ k, k });
    return true;
}

/// What going through an object with `__iter__`/`__next__` takes: its
/// class and its iterator's, the item type, whether either method raises
/// and what a raise does there. Null if `n` is no such object.
pub const IterObjParts = struct {
    obj_class: []const u8,
    iter_class: []const u8,
    et: []const u8,
    raises: bool,
    iter_raises: bool,
    fail: []const u8,
};
pub fn iterObjParts(self: *Codegen, n: *Node) CodegenError!?IterObjParts {
    const t = self.typeOf(n) orelse return null;
    if (t.kind != .instance or t.is_class_ref) return null;
    const obj_class = t.class_name;
    if (self.m.classMethod(obj_class, "__iter__") == null) return null;
    var iter_class: []const u8 = obj_class;
    var iter_raises = false;
    for (self.m.methods.items) |mi| {
        if (std.mem.eql(u8, mi.class_name, obj_class) and std.mem.eql(u8, mi.method_name, "__iter__")) {
            if (mi.ret.kind == .instance) iter_class = mi.ret.class_name;
            iter_raises = exceptions.methodRaises(self, mi.mangled_name);
            break;
        }
    }
    var elem: ?*Type = null;
    var raises = false;
    var stops_on_none = false;
    for (self.m.methods.items) |mi| {
        if (std.mem.eql(u8, mi.class_name, iter_class) and std.mem.eql(u8, mi.method_name, "__next__")) {
            elem = mi.ret;
            raises = exceptions.methodRaises(self, mi.mangled_name);
            stops_on_none = @import("../../static_none.zig").returnsNoneLiteral(mi.body);
            break;
        }
    }
    var et_ty = elem orelse return null;
    if (et_ty.kind == .optional and et_ty.elem != null and stops_on_none) et_ty = et_ty.elem.?;
    const et = try types.zigTypeName(self.arena, et_ty);
    // What `__iter__` or `__next__` raises (other than StopIteration) goes
    // where any raise here goes: the handler of the `try` around, up, or
    // the end of the program.
    const wrap = if (raises or iter_raises) try exceptions.wrapForAny(self) else null;
    const fail: []const u8 = if (wrap != null)
        (if (self.cur_try_label) |lbl| try std.fmt.allocPrint(self.arena, "{s} = true; {s} = __zy_exc.type_id; break :{s};", .{ self.cur_try_flag.?, self.cur_try_id.?, lbl }) else "return error.ZyRaise;")
    else
        "__zy_unhandled();";
    return .{ .obj_class = obj_class, .iter_class = iter_class, .et = et, .raises = raises, .iter_raises = iter_raises, .fail = fail };
}


/// Emit `list(x)`, `sorted(x)`, or `reversed(x)` as a fresh mutable list copied
/// from the argument (matching Python, which returns a new list). `sorted`
/// honors the `key=` and `reverse=` keyword arguments; `reversed` works over
/// any iterable (list, set, range, string).
pub fn emitListBuiltin(self: *Codegen, name: []const u8, c: anytype, node: *Node, scope: *Scope) CodegenError!void {
    const args = c.args;
    var lty = self.typeOf(node);
    // Prefer the argument's element type: it is the source of truth for the
    // copy element type and avoids a stale/defaulted node type.
    if (args.len == 1) {
        if (self.typeOf(args[0])) |at| {
            if ((at.kind == .list or at.kind == .set) and at.elem != null) {
                lty = at;
            }
        }
    }
    var et = try coll.listElemTypeName(self, lty);
    // For ranges/strings the element type name comes from the iterable helper.
    if (args.len == 1) {
        if (self.typeOf(args[0])) |at| {
            if (at.kind == .range or at.kind == .string) et = try iterElemTypeName(self, args[0]);
        }
    }
    // When the element type is unresolved (e.g. `list(map(...))` whose result
    // element type is unknown statically), derive it from the argument value
    // at compile time via the runtime `__zy_ElemOf(@TypeOf(arg))` helper.
    if (args.len == 1 and std.mem.eql(u8, et, "anytype")) {
        const saved = self.out;
        self.out = std.ArrayList(u8).empty;
        try self.emitExpr(args[0], scope);
        const captured = self.out.items;
        self.out = saved;
        et = try std.fmt.allocPrint(self.arena, "__zy_ElemOf(@TypeOf({s}))", .{captured});
    }
    if (args.len == 0) {
        // list() -> a new empty list.
        try self.w("ZyList({s}).init()", .{et});
        return;
    }
    if (std.mem.eql(u8, name, "sorted")) {
        const key = kwarg(c, "key");
        const rev = kwarg(c, "reverse");
        if (key) |kf| {
            // A key that raises under a `try`: the exception goes there.
            const kt = exceptions.keyLambdaTry(self, kf);
            const kw: exceptions.RaiseWrap = if (kt) try exceptions.raiseWrap(self) else .{};
            try self.w("{s}__zy_sorted_key{s}({s}, ", .{ kw.prefix, if (kt) "_try" else "", et });
            try emitIterArg(self, args[0], scope);
            try self.ws(", ");
            try emitCallableArg(self, kf, scope);
            try self.ws(", ");
            if (rev) |rv| try self.emitTruthy(rv, scope) else try self.ws("false");
            try self.w("){s}", .{kw.suffix});
            return;
        }
        // Values of no fixed type that may not order (`[1, "a"]`): the
        // catchable TypeError, when an `except` can take it.
        const cwrap = try exceptions.wrapFor(self, exceptions.builtinCallExc(self, c));
        if (cwrap) |wr| try self.ws(wr.prefix);
        try self.w("__zy_sorted_rev{s}({s}, ", .{ if (cwrap != null) "_try" else "", et });
        try emitIterArg(self, args[0], scope);
        try self.ws(", ");
        if (rev) |rv| try self.emitTruthy(rv, scope) else try self.ws("false");
        try self.ws(")");
        if (cwrap) |wr| try self.ws(wr.suffix);
        return;
    }
    if (std.mem.eql(u8, name, "reversed")) {
        try self.w("__zy_reversed({s}, __zy_as_slice(", .{et});
        try emitIterArg(self, args[0], scope);
        try self.ws("))");
        return;
    }
    // list(x): copy into a fresh mutable slice. A list of dynamic values
    // (the variable is widened later, `l[0:2] = ["a"]`): its items boxed.
    const nt = self.typeOf(node);
    // A dynamic value (a generator held in one): what its `__next__`
    // raises goes to the handler.
    if (self.typeOf(args[0])) |at| if (at.kind == .dynamic) if (try exceptions.wrapForAny(self)) |wr| {
        try self.ws(wr.prefix);
        try self.w("__zy_dyn_list_try({s}, ", .{et});
        try self.emitExpr(args[0], scope);
        try self.ws(")");
        try self.ws(wr.suffix);
        return;
    };
    const box = nt != null and nt.?.kind == .list and nt.?.elem != null and nt.?.elem.?.kind == .dynamic and !std.mem.eql(u8, et, "ZyAny");
    if (box) try self.ws("__zy_list_box(");
    try self.w("__zy_list_copy({s}, ", .{et});
    try emitIterArg(self, args[0], scope);
    try self.ws(")");
    if (box) try self.ws(")");
}


/// The Zig element type name produced by iterating the value of `arg`.
/// Lists/sets/generators use their element type; ranges and bytes yield ZyInt;
/// a string yields 1-char strings; un dict, sus claves.
pub fn iterElemTypeName(self: *Codegen, arg: *Node) ![]const u8 {
    const at = self.typeOf(arg) orelse return "ZyInt";
    // Un generador es iterable como cualquier otra cosa: sin esto,
    // `enumerate(gen)` y `zip(gen, ...)` se quedaban con el tipo por defecto y
    // lo que se hiciera con el elemento no compilaba.
    if ((at.kind == .list or at.kind == .set or at.kind == .generator) and at.elem != null and
        at.elem.?.kind != .unknown)
    {
        return types.zigTypeName(self.arena, at.elem.?);
    }
    if (at.kind == .dict) {
        if (at.key) |k| return types.zigTypeName(self.arena, k);
    }
    // A view of a dict: its keys, its values or its (key, value) pairs.
    if (at.kind == .dictview) return types.zigTypeName(self.arena, at.ret.?);
    if (at.kind == .range or at.kind == .bytes or at.kind == .bytearray) return "ZyInt";
    if (at.kind == .string) return "[]const u8";
    // A value of any type gives items of any type.
    if (at.kind == .dynamic) return "ZyAny";
    // A tuple: the type of all its items, as mono gives it.
    if (at.kind == .tuple and at.tuple_elems.len > 0)
        return types.zigTypeName(self.arena, @import("../../mono/types_resolve/stmt_control.zig").tupleItemType(self.m, at) catch return CodegenError.OutOfMemory);
    // Un ndarray: sus elementos (como valores de Python) o sus filas.
    if (arrmod.iterType(self.store, at) catch null) |et| return types.zigTypeName(self.arena, et);
    // Any other iterable (a file: its lines), as the monomorphizer types
    // its items.
    {
        const et = @import("../../mono/types_resolve/expr_containers.zig").iterElemMono(self.m, at);
        if (et != at and et.kind != .unknown) return types.zigTypeName(self.arena, et);
    }
    return "ZyInt";
}


/// Emit the functional Phase 0 builtins (enumerate / zip / map / filter / any /
/// all / iter / next, plus the key/default/reverse forms of min/max/sorted and
/// the start form of sum). Returns true when handled, false to fall through.
pub fn emitFunctionalBuiltin(self: *Codegen, name: []const u8, c: anytype, node: *Node, scope: *Scope) CodegenError!bool {
    const args = c.args;
    if (std.mem.eql(u8, name, "enumerate")) {
        // Over a generator, stepped with it (mono, the iterable of a `for`):
        // a generator of the pairs.
        if (self.typeOf(node)) |nt| if (nt.kind == .generator) {
            try self.ws("__zy_enumerate_lazy(");
            // (An object: the generator its `__iter__` gives.)
            // (`obj.__iter__()`, mono's: the call itself, its generator.)
            const a0 = args[0];
            const via_iter = a0.kind == .call and a0.data.call.callee.kind == .member and std.mem.eql(u8, a0.data.call.callee.data.member.name, "__iter__") and a0.data.call.args.len == 0;
            const tgt = if (via_iter) a0.data.call.callee.data.member.target else a0;
            const at = self.typeOf(tgt);
            if (at != null and at.?.kind == .instance and !at.?.is_class_ref) {
                try self.w("{s}___iter__(", .{at.?.class_name});
                try self.emitExpr(tgt, scope);
                try self.ws(")");
            } else try self.emitExpr(a0, scope);
            try self.ws(", ");
            if (args.len >= 2) {
                try self.emitAsI64(args[1], scope);
            } else if (kwarg(c, "start")) |k| {
                try self.emitAsI64(k, scope);
            } else try self.ws("0");
            try self.ws(")");
            return true;
        };
        // (A name that holds a dynamic value here: its items are too.)
        // The items' type is the value's own (known at compile time).
        try self.ws("__zy_enumerate(@TypeOf(__zy_as_slice(");
        try emitIterArg(self, args[0], scope);
        try self.ws(")[0]), ");
        try emitIterArg(self, args[0], scope);
        try self.ws(", ");
        // start defaults to 0; may be positional or keyword `start=`.
        if (args.len >= 2) {
            try self.emitAsI64(args[1], scope);
        } else if (kwarg(c, "start")) |k| {
            try self.emitAsI64(k, scope);
        } else try self.ws("0");
        try self.ws(")");
        return true;
    }
    if (std.mem.eql(u8, name, "zip")) {
        // `strict=True`: ValueError si los largos difieren.
        const strict = blk: {
            const sv = kwarg(c, "strict") orelse break :blk false;
            break :blk sv.kind == .bool_literal and sv.data.bool_literal.value;
        };
        if (strict and (args.len == 2 or args.len == 3)) {
            const wrap = (try exceptions.wrapFor(self, "ValueError")) orelse exceptions.RaiseWrap{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
            try self.ws(wrap.prefix);
            try self.w("__zy_zip{d}_strict_try(", .{args.len});
            for (args) |a| try self.w("{s}, ", .{try iterElemTypeName(self, a)});
            for (args, 0..) |a, i| {
                if (i > 0) try self.ws(", ");
                try emitIterArg(self, a, scope);
            }
            try self.ws(")");
            try self.ws(wrap.suffix);
            return true;
        }
        // `zip(*filas)`.
        if (args.len == 0 and c.star_args != null) {
            const ty = self.typeOf(node) orelse return false;
            const col = ty.elem orelse return false;
            try self.w("__zy_zip_star({s}, ", .{try types.zigTypeName(self.arena, col.elem orelse return false)});
            try emitIterArg(self, c.star_args.?, scope);
            try self.ws(")");
            return true;
        }
        // Una entrada, o cuatro o más.
        if (args.len == 1 or args.len >= 4) {
            try self.ws("__zy_zipn(struct { ");
            for (args, 0..) |a, i| {
                if (i > 0) try self.ws(", ");
                try self.ws(try iterElemTypeName(self, a));
            }
            try self.ws(" }, .{ ");
            for (args, 0..) |a, i| {
                if (i > 0) try self.ws(", ");
                try emitIterArg(self, a, scope);
            }
            try self.ws(" })");
            return true;
        }
        if (args.len == 2) {
            const a = try iterElemTypeName(self, args[0]);
            const b = try iterElemTypeName(self, args[1]);
            try self.w("__zy_zip2({s}, {s}, ", .{ a, b });
            try emitIterArg(self, args[0], scope);
            try self.ws(", ");
            try emitIterArg(self, args[1], scope);
            try self.ws(")");
            return true;
        }
        if (args.len == 3) {
            const a = try iterElemTypeName(self, args[0]);
            const b = try iterElemTypeName(self, args[1]);
            const cc = try iterElemTypeName(self, args[2]);
            try self.w("__zy_zip3({s}, {s}, {s}, ", .{ a, b, cc });
            try emitIterArg(self, args[0], scope);
            try self.ws(", ");
            try emitIterArg(self, args[1], scope);
            try self.ws(", ");
            try emitIterArg(self, args[2], scope);
            try self.ws(")");
            return true;
        }
        return false;
    }
    if ((std.mem.eql(u8, name, "map") or std.mem.eql(u8, name, "filter")) and args.len == 2) {
        // (Result element type is inferred by the runtime from f and the
        // input.) A function that raises under a `try`: the exception goes
        // there (`call_try`), as a key's does.
        const kt = exceptions.keyLambdaTry(self, args[0]) and !(args[0].kind == .identifier and std.mem.eql(u8, args[0].data.identifier.name, "len"));
        const kw: exceptions.RaiseWrap = if (kt) try exceptions.raiseWrap(self) else .{};
        try self.w("{s}__zy_{s}{s}(", .{ kw.prefix, name, if (kt) "_try" else "" });
        try emitCallableArg(self, args[0], scope);
        try self.ws(", ");
        try emitIterArg(self, args[1], scope);
        try self.w("){s}", .{kw.suffix});
        return true;
    }
    if ((std.mem.eql(u8, name, "any") or std.mem.eql(u8, name, "all")) and args.len == 1) {
        if (try coll.emitCompReduce(self, args[0], if (name[1] == 'n') .any else .all, scope)) return true;
    }
    if (std.mem.eql(u8, name, "any") and args.len == 1) {
        try self.ws("__zy_any(");
        try emitIterArg(self, args[0], scope);
        try self.ws(")");
        return true;
    }
    if (std.mem.eql(u8, name, "all") and args.len == 1) {
        try self.ws("__zy_all(");
        try emitIterArg(self, args[0], scope);
        try self.ws(")");
        return true;
    }
    if (std.mem.eql(u8, name, "iter") and args.len == 1) {
        // A value of any type: its own iterator (mono: dynamic).
        if (if (self.typeOf(args[0])) |t| t.kind == .dynamic else false) {
            const rw = try exceptions.raiseWrap(self);
            try self.w("{s}__zy_iter_any_try(", .{rw.prefix});
            try self.emitExpr(args[0], scope);
            try self.w("){s}", .{rw.suffix});
            return true;
        }
        // A generator: itself, the one object.
        if (self.typeOf(args[0])) |t| if (t.kind == .generator and t.gen_id != types.TypeStore.iter_gen_id) {
            try self.emitExpr(args[0], scope);
            return true;
        };
        const et = try iterElemTypeName(self, args[0]);
        try self.w("__zy_iter({s}, ", .{et});
        try emitIterArg(self, args[0], scope);
        try self.ws(")");
        return true;
    }
    if (std.mem.eql(u8, name, "next")) {
        if (args.len >= 2) {
            try self.ws("__zy_next_default(@constCast(&");
            try self.emitExpr(args[0], scope);
            try self.ws("), ");
            // El valor por defecto, ya del tipo del resultado.
            const rt = self.typeOf(node);
            if (rt) |t| {
                if (t.kind == .optional or t.kind == .dynamic) {
                    try self.w("@as({s}, ", .{try types.zigTypeName(self.arena, t)});
                    try self.emitCoerced(args[1], t, scope);
                    try self.ws(")");
                } else if (t.kind != .unknown) {
                    try self.w("@as({s}, ", .{try types.zigTypeName(self.arena, t)});
                    try self.emitCoerced(args[1], t, scope);
                    try self.ws(")");
                } else try self.emitExpr(args[1], scope);
            } else try self.emitExpr(args[1], scope);
            try self.ws(")");
        } else {
            // StopIteration al agotarse (o la excepción del generador), en su
            // forma capturable si algo la puede recoger.
            const wrap = if (exceptions.genRaises(self, self.typeOf(args[0]))) try exceptions.raiseWrap(self) else try exceptions.wrapFor(self, "StopIteration");
            if (wrap) |wr| {
                try self.ws(wr.prefix);
                try self.ws("__zy_next_try(@constCast(&");
                try self.emitExpr(args[0], scope);
                try self.ws("))");
                try self.ws(wr.suffix);
            } else {
                try self.ws("__zy_next(@constCast(&");
                try self.emitExpr(args[0], scope);
                try self.ws("))");
            }
        }
        return true;
    }
    return false;
}


/// Emit a callable argument (used for `key=`, and the function argument of
/// `map`/`filter`). Lambdas/closures already expose `.call(x)` and are emitted
/// directly. Bare builtin identifiers (`len`, `abs`) are wrapped in a small
/// adapter struct exposing `.call(x)` so the runtime helpers can invoke them
/// uniformly.
pub fn emitCallableArg(self: *Codegen, arg: *Node, scope: *Scope) CodegenError!void {
    if (arg.kind == .identifier) {
        const nm = arg.data.identifier.name;
        if (std.mem.eql(u8, nm, "len")) {
            try self.ws("__ZyKeyLen{}");
            return;
        }
        if (std.mem.eql(u8, nm, "abs")) {
            try self.ws("__ZyKeyAbs{}");
            return;
        }
    }
    // None is the identity (`key=None`); a value that may be None, the
    // identity when it is.
    if (self.typeOf(arg)) |at| switch (at.kind) {
        .none => return self.ws("__ZyKeyNone{}"),
        .optional => {
            try self.ws("__zy_key_opt(");
            try self.emitExpr(arg, scope);
            return self.ws(")");
        },
        else => {},
    };
    // Una función con nombre: el monomorfizador ya dejó aquí el nombre de su
    // especialización, y se envuelve para que tenga `.call` como un lambda.
    if (arg.kind == .identifier) {
        const nm = arg.data.identifier.name;
        for (self.m.instances.items) |inst| {
            if (std.mem.eql(u8, inst.mangled_name, nm)) {
                try self.w("__ZyFnKey({s}){{}}", .{nm});
                return;
            }
        }
        // The name of a specialization not emitted for this caller (the node
        // is shared): every one-parameter specialization of that function,
        // picked by the element's type.
        if (scope.lookup(nm) == null) {
            var base: ?[]const u8 = null;
            for (self.m.instances.items) |inst| {
                if (nm.len > inst.base_name.len and std.mem.startsWith(u8, nm, inst.base_name) and nm[inst.base_name.len] == '_' and inst.params.len == 1) {
                    if (base == null or inst.base_name.len > base.?.len) base = inst.base_name;
                }
            }
            if (base) |b| {
                try self.ws("__ZyFnKeyMulti(.{");
                var first = true;
                for (self.m.instances.items) |inst| if (std.mem.eql(u8, inst.base_name, b) and inst.params.len == 1) {
                    if (!first) try self.ws(", ");
                    first = false;
                    try self.ws(inst.mangled_name);
                };
                try self.ws("}){}");
                return;
            }
        }
    }
    try self.emitExpr(arg, scope);
}


/// Find a keyword argument named `name` in a call, or null.
pub fn kwarg(c: anytype, name: []const u8) ?*Node {
    for (c.kwargs) |kw| {
        if (std.mem.eql(u8, kw.name, name)) return kw.value;
    }
    return null;
}


/// Emit `set(x)` / `frozenset(x)` as a fresh ZySet built from the argument
/// (deduplicating), or an empty set when called with no arguments.
pub fn emitSetBuiltin(self: *Codegen, args: []*Node, node: *Node, scope: *Scope, frozen: bool) CodegenError!void {
    var sty = self.typeOf(node);
    if (args.len == 1) {
        if (self.typeOf(args[0])) |at| {
            if ((at.kind == .list or at.kind == .set) and at.elem != null) sty = at;
        }
    }
    const et = try coll.listElemTypeName(self, sty);
    if (args.len == 0) {
        if (frozen) try self.w("__zy_frozenset_from({s}, .{{}})", .{et}) else try self.w("__zy_set_empty({s})", .{et});
        return;
    }
    // Items that may have no hash: checked (Python's TypeError).
    const items_wrap: ?@import("../exceptions.zig").RaiseWrap = if (coll.mayBeUnhashable(self, if (sty) |st| st.elem else null))
        (try @import("../exceptions.zig").wrapFor(self, "TypeError")) orelse .{ .prefix = "(", .suffix = " catch __zy_unhandled())" }
    else
        null;
    if (items_wrap) |iw| try self.w("{s}__zy_key_hashed_items_try(", .{iw.prefix});
    try self.w("__zy_{s}_from({s}, ", .{ if (frozen) "frozenset" else "set", et });
    try emitIterArg(self, args[0], scope);
    try self.ws(")");
    if (items_wrap) |iw| try self.w(", \"set element\"){s}", .{iw.suffix});
}
