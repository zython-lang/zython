//! `C(...)`: building an instance and running `__init__`.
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
const calleeIsFuncValue = @import("function_values.zig").calleeIsFuncValue;
const fnArityOk = @import("function_values.zig").fnArityOk;
const emitFuncValueCall = @import("function_values.zig").emitFuncValueCall;
const callbackTrampoline = @import("function_values.zig").callbackTrampoline;
const emitCallbackTrampolines = @import("function_values.zig").emitCallbackTrampolines;

/// Emit a class constructor call as an inline block that zero-inits the
/// struct, runs __init__, and yields the instance.
/// The abstract methods a class still lacks (`@abstractmethod` in a base,
/// not overridden), comma-separated as CPython lists them; null if none.
pub fn abstractLeft(self: *Codegen, class_name: []const u8) !?[]const u8 {
    var names = std.ArrayList(u8).empty;
    var count: usize = 0;
    var seen = std.StringHashMap(void).init(self.arena);
    for (self.m.mro(class_name)) |cn| {
        const cnode = self.m.classes.get(cn) orelse continue;
        for (cnode.data.class_def.methods) |m| {
            const fd = m.data.function_def;
            if (!fd.is_abstract or seen.contains(fd.name)) continue;
            try seen.put(fd.name, {});
            const resolved = self.m.classMethod(class_name, fd.name) orelse continue;
            if (!resolved.data.function_def.is_abstract) continue;
            if (count > 0) try names.appendSlice(self.arena, ", ");
            try names.appendSlice(self.arena, try std.fmt.allocPrint(self.arena, "'{s}'", .{fd.name}));
            count += 1;
        }
    }
    if (count == 0) return null;
    return try std.fmt.allocPrint(self.arena, "Can't instantiate abstract class {s} without an implementation for abstract method{s} {s}", .{ ast.displayName(class_name), if (count > 1) "s" else "", names.items });
}

/// The call `site` building an object of `class_name`.
pub fn emitConstructorCall(self: *Codegen, site: *const Node, class_name: []const u8, scope: *Scope) CodegenError!void {
    const args = site.data.call.args;
    const kwargs = site.data.call.kwargs;
    const star = site.data.call.star_args;
    const star_kw = site.data.call.star_kwargs;
    // An abstract class: TypeError when it is called.
    if (try abstractLeft(self, class_name)) |msg| {
        if (self.cur_can_raise or self.cur_try_label != null) {
            const rw = try exceptions.raiseWrap(self);
            try self.w("{s}__zy_type_error_try(\"{s}\"){s}", .{ rw.prefix, msg, rw.suffix });
        } else try self.w("__zy_type_error(\"{s}\")", .{msg});
        return;
    }
    const init_node = self.m.classMethod(class_name, "__init__");
    // La instancia vive en el montón y su valor es el puntero: así `b = a`
    // comparte el objeto, como en Python.
    // La etiqueta del bloque tiene que ser única: un constructor puede
    // aparecer **dentro** de los argumentos de otro (`FxRule(..., FxProps(),
    // ...)`), y dos `blk:` anidados con el mismo nombre no compilan.
    const cblk = self.tmp_counter;
    self.tmp_counter += 1;
    // Una clase por valor (ver valueclass.zig) se construye en una variable
    // local y el bloque devuelve el valor: no hay objeto en el montón.
    const value = classes_mod.isValueClass(self, class_name);
    if (value) {
        try self.w("__cn{d}: {{ var __obj{d}: {s} = __zy_zero_of({s}); _ = &__obj{d}; ", .{ cblk, cblk, class_name, class_name, cblk });
    } else {
        // (Never undefined: a field read before anything stores it is one
        // the object is born without, `__zy_born`.)
        try self.w("__cn{d}: {{ const __obj{d} = __zy_pool_create({s}); __obj{d}.* = __zy_zero_of({s}); if (comptime @hasDecl({s}, \"__zy_born\")) __obj{d}.__zy_unset = {s}.__zy_born; ", .{ cblk, cblk, class_name, cblk, class_name, class_name, cblk, class_name });
    }
    // En Python, `BaseException.__new__` guarda los argumentos del constructor,
    // y `str(e)` es el primero de ellos. Eso vale se llame o no a
    // `super().__init__`: por eso el mensaje se fija aquí, al construir, y el
    // `super().__init__(otro)` que haya luego en el `__init__` lo reemplaza.
    // El primer argumento se evalúa **una sola vez**: lo lee el mensaje y lo
    // lee `__init__`, y si tuviera efectos evaluarlo dos veces los duplicaría.
    var msg_tmp = false;
    if (classes_mod.hasMsgField(self, class_name) and init_node == null and star != null) {
        // `E(*xs)` with no `__init__` of its own: `args` are all the
        // positional ones, joined when it runs, and the message their text.
        try self.w("__obj{d}.__zy_args = __zy_args_build(.{{ ", .{cblk});
        for (args, 0..) |arg, ai| {
            if (ai > 0) try self.ws(", ");
            try self.emitExpr(arg, scope);
        }
        try self.ws(" }, ");
        try self.emitExpr(star.?, scope);
        try self.w("); __obj{d}.__zy_msg = __zy_args_text(__obj{d}.__zy_args); ", .{ cblk, cblk });
        if (exceptions.excDerives(self, class_name, "OSError")) try self.w("__obj{d}.__zy_msg = __zy_oserr_text(__obj{d}.__zy_args, __obj{d}.__zy_msg); ", .{ cblk, cblk, cblk });
    } else if (classes_mod.hasMsgField(self, class_name)) {
        if (args.len >= 1) {
            msg_tmp = true;
            try self.ws("const __a0 = ");
            try self.emitExpr(args[0], scope);
            try self.ws("; ");
            const aty = self.typeOf(args[0]);
            if (aty != null and aty.?.kind == .string) {
                try self.w("__obj{d}.__zy_msg = __a0; ", .{cblk});
            } else {
                try self.w("__obj{d}.__zy_msg = __zy_str(__a0); ", .{cblk});
            }
        } else {
            try self.w("__obj{d}.__zy_msg = \"\"; ", .{cblk});
        }
        // Without an `__init__` of its own the exception keeps exactly the
        // constructor's arguments (`BaseException.__new__`): `e.args`, and
        // with more than one, the message is their tuple.
        if (init_node == null and args.len >= 1) {
            for (args[1..], 1..) |arg, ai| {
                try self.w("const __a{d} = ", .{ai});
                try self.emitExpr(arg, scope);
                try self.ws("; ");
            }
            try self.w("__obj{d}.__zy_args = __zy_args_tuple(.{{ ", .{cblk});
            for (0..args.len) |ai| {
                if (ai > 0) try self.ws(", ");
                try self.w("__a{d}", .{ai});
            }
            try self.ws(" }); ");
            if (args.len > 1) try self.w("__obj{d}.__zy_msg = __zy_args_msg(__obj{d}.__zy_args, __obj{d}.__zy_msg); ", .{ cblk, cblk, cblk });
            if (args.len > 1 and exceptions.excDerives(self, class_name, "OSError")) try self.w("__obj{d}.__zy_msg = __zy_oserr_text(__obj{d}.__zy_args, __obj{d}.__zy_msg); ", .{ cblk, cblk, cblk });
        } else {
            try self.w("__obj{d}.__zy_args = ZyAny.fromNone(); ", .{cblk});
        }
    }
    if (init_node) |m| {
        // Los tipos de los parámetros de `__init__`, para coaccionar lo que
        // llegue (un ancho fijo no es el entero de Python).
        // The specialization of `__init__` the monomorphizer chose for this
        // call (`Color(255, 0, 0, 255)` and `Color(1.5, ...)` are two).
        const init_mangled = try self.targetOf(site);
        const init_mi: ?mono.MethodInstance = blk: {
            if (self.m.methodNamed(init_mangled)) |mi| break :blk mi.*;
            break :blk null;
        };
        const init_params: ?[]const mono.ParamBinding = if (init_mi) |mi| mi.params else null;
        // Un `__init__` que puede lanzar: la llamada se envuelve como cualquier
        // otra que lanza (`try`, o el salto al manejador del `try` que rodea).
        const init_wrap: exceptions.RaiseWrap = if (exceptions.methodRaises(self, init_mangled)) try exceptions.raiseWrap(self) else .{};
        // `*args` / `**kwargs` on either side, or arguments that do not fit
        // (bound when it runs): shared out as in any call (`beginBind`).
        const iparams = m.data.function_def.params;
        var variadic = false;
        for (iparams) |p| if (p.is_vararg or p.is_kwarg) {
            variadic = true;
        };
        // An exception's first argument was already evaluated (`__a0`).
        var vargs = args;
        if (msg_tmp) {
            const copy = try self.arena.dupe(*Node, args);
            const a0 = try self.arena.create(Node);
            a0.* = args[0].*;
            a0.kind = .identifier;
            a0.data = .{ .identifier = .{ .name = "__a0" } };
            copy[0] = a0;
            vargs = copy;
        }
        const cc = ast.Call{ .callee = m, .args = vargs, .kwargs = @constCast(kwargs), .star_args = star, .star_kwargs = star_kw };
        const argsmod = @import("arguments.zig");
        if (iparams.len > 0 and (variadic or argsmod.needsBind(cc, iparams[1..]))) {
            const bind = try argsmod.beginBind(self, cc, iparams, true, try std.fmt.allocPrint(self.arena, "{s}.__init__", .{ast.displayName(class_name)}), class_name, scope);
            try self.w("{s}{s}({s}__obj{d}, ", .{ init_wrap.prefix, init_mangled, if (value) "&" else "", cblk });
            try argsmod.emitBoundArgs(self, cc, iparams[1..], if (init_params) |ps| (if (ps.len > 0) ps[1..] else ps) else &.{}, scope, bind);
            try self.w("){s}", .{init_wrap.suffix});
            try argsmod.endBind(self, bind);
            try self.ws("; ");
            try self.w("break :__cn{d} __obj{d}; }}", .{ cblk, cblk });
            return;
        }
        try self.w("{s}{s}({s}__obj{d}", .{ init_wrap.prefix, init_mangled, if (value) "&" else "", cblk });
        for (args, 0..) |arg, ai| {
            try self.ws(", ");
            if (ai == 0 and msg_tmp) {
                // (In the type its parameter has: `msg: str` given a value
                // of no fixed type.)
                try self.w("__zy_native_arg(@TypeOf({s}), 1, __a0)", .{init_mangled});
                continue;
            }
            // +1: params[0] es `self`.
            const pty: ?*Type = if (init_params) |ps| (if (ai + 1 < ps.len) ps[ai + 1].ty else null) else null;
            // Los tipos de la frontera con C (anchos fijos, `f32`, arrays de
            // tamaño fijo, `ptr`) no son los de Python: se coacciona.
            // Un parámetro dinámico u opcional recibe el valor envuelto.
            const c_ty = pty != null and ((pty.?.kind == .int and !pty.?.int.boxed) or
                (pty.?.kind == .list and pty.?.fixed_len != null) or
                (pty.?.kind == .float and pty.?.float.bits == 32) or
                pty.?.kind == .dynamic or pty.?.kind == .optional or
                (pty.?.kind == .instance and std.mem.eql(u8, pty.?.class_name, "__ZyCPtr")));
            // A value of any type into a typed parameter (`Num(x)` with
            // `value: float`): converted to it.
            const dyn_arg = pty != null and if (self.typeOf(arg)) |at| at.kind == .dynamic else false;
            if (c_ty or dyn_arg) {
                try self.emitCoerced(arg, pty, scope);
            } else {
                try self.emitExpr(arg, scope);
            }
        }
        // Fill trailing parameters not supplied by the call from their
        // defaults (e.g. @dataclass fields with default values). The first
        // parameter is `self`, so the i-th call argument maps to params[i+1].
        const params = m.data.function_def.params;
        // The monomorphized __init__ (init_mi) gives each default its exact
        // parameter type (e.g. box an int default into ZyInt).
        var pi: usize = args.len + 1; // +1 to skip the implicit `self`
        while (pi < params.len) : (pi += 1) {
            const p = params[pi];
            if (p.is_vararg or p.is_kwarg) continue;
            const ptype: ?*Type = if (init_mi) |mi|
                (if (pi < mi.params.len) mi.params[pi].ty else null)
            else
                null;
            // A parameter named in the call (`C(y=5, x=2)`) takes its value
            // from that keyword argument, whatever the order; the rest fall
            // back to their defaults.
            var supplied = false;
            for (kwargs) |kw| {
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
        try self.w("){s}; ", .{init_wrap.suffix});
    }
    try self.w("break :__cn{d} __obj{d}; }}", .{ cblk, cblk });
}
