//! Methods of `str` (`s.upper()`, `s.split(...)`, `s.format(...)`...).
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

/// Emit a builtin string method call `s.method(args)` as a call into a
/// generated runtime helper (`__zy_str_*`). Returns true if `mname` is a
/// known string method, false otherwise (caller falls through).
///
/// Cada método recibe sus argumentos como en Python: posicionales y, donde
/// Python los acepta, por nombre (`split(maxsplit=1)`,
/// `splitlines(keepends=True)`). Los opcionales que no se dan (o que son
/// `None`) llegan como `null`.
pub fn emitStringMethod(self: *Codegen, recv: *Node, mname: []const u8, args: []*Node, kwargs: []const ast.KwArg, scope: *Scope) CodegenError!bool {
    const eq = std.mem.eql;
    const S = struct {
        fn arg(a: []*Node, kw: []const ast.KwArg, pos: usize, name: []const u8) ?*Node {
            if (pos < a.len) return a[pos];
            for (kw) |k| if (std.mem.eql(u8, k.name, name)) return k.value;
            return null;
        }
        fn isNone(n: ?*Node) bool {
            const x = n orelse return true;
            return x.kind == .none_literal;
        }
    };
    const optInt = struct {
        fn f(cg: *Codegen, n: ?*Node, sc: *Scope) CodegenError!void {
            if (S.isNone(n)) return cg.ws("@as(?i64, null)");
            try cg.ws("@as(?i64, ");
            try cg.emitAsI64(n.?, sc);
            try cg.ws(")");
        }
    }.f;
    const optStr = struct {
        fn f(cg: *Codegen, n: ?*Node, sc: *Scope) CodegenError!void {
            if (S.isNone(n)) return cg.ws("@as(?[]const u8, null)");
            // A value that can only be None (a parameter defaulting to None
            // that nobody passed): no argument.
            if (cg.typeOf(n.?)) |t| if (t.kind == .none or (t.kind == .optional and t.elem != null and t.elem.?.kind == .void)) {
                try cg.ws("@as(?[]const u8, null)");
                return;
            };
            try cg.ws("__zy_conv_as(?[]const u8, ");
            try cg.emitExpr(n.?, sc);
            try cg.ws(")");
        }
    }.f;
    const a0 = S.arg(args, kwargs, 0, "");
    const a1 = S.arg(args, kwargs, 1, "");
    const a2 = S.arg(args, kwargs, 2, "");

    // Sin argumentos: transformaciones y predicados.
    const Entry = struct { name: []const u8, fnname: []const u8 };
    const table = [_]Entry{
        .{ .name = "upper", .fnname = "__zy_str_upper" },
        .{ .name = "lower", .fnname = "__zy_str_lower" },
        .{ .name = "title", .fnname = "__zy_str_title" },
        .{ .name = "capitalize", .fnname = "__zy_str_capitalize" },
        .{ .name = "swapcase", .fnname = "__zy_str_swapcase" },
        .{ .name = "casefold", .fnname = "__zy_str_casefold" },
        .{ .name = "isdigit", .fnname = "__zy_str_isdigit_u" },
        .{ .name = "isalpha", .fnname = "__zy_str_isalpha_u" },
        .{ .name = "isalnum", .fnname = "__zy_str_isalnum_u" },
        .{ .name = "isspace", .fnname = "__zy_str_isspace_u" },
        .{ .name = "islower", .fnname = "__zy_str_islower_u" },
        .{ .name = "isupper", .fnname = "__zy_str_isupper_u" },
        .{ .name = "isdecimal", .fnname = "__zy_str_isdecimal" },
        .{ .name = "isnumeric", .fnname = "__zy_str_isnumeric" },
        .{ .name = "isascii", .fnname = "__zy_str_isascii" },
        .{ .name = "istitle", .fnname = "__zy_str_istitle" },
        .{ .name = "isprintable", .fnname = "__zy_str_isprintable" },
        .{ .name = "isidentifier", .fnname = "__zy_str_isidentifier" },
    };
    for (table) |e| {
        if (eq(u8, mname, e.name)) {
            try self.w("{s}(", .{e.fnname});
            try self.emitExpr(recv, scope);
            try self.ws(")");
            return true;
        }
    }

    // strip / lstrip / rstrip([chars]).
    if (eq(u8, mname, "strip") or eq(u8, mname, "lstrip") or eq(u8, mname, "rstrip")) {
        try self.ws("__zy_str_strip_x(");
        try self.emitExpr(recv, scope);
        try self.ws(", ");
        try optStr(self, a0, scope);
        try self.w(", {s}, {s})", .{
            if (eq(u8, mname, "rstrip")) "false" else "true",
            if (eq(u8, mname, "lstrip")) "false" else "true",
        });
        return true;
    }

    // startswith / endswith(prefix | tuple, [start, [end]]).
    if (eq(u8, mname, "startswith") or eq(u8, mname, "endswith")) {
        try self.w("__zy_str_{s}_x(", .{mname});
        try self.emitExpr(recv, scope);
        try self.ws(", ");
        if (a0) |p| try emitStrArg(self, p, scope, try std.fmt.allocPrint(self.arena, "{s} first arg must be str or a tuple of str, not NoneType", .{mname})) else try self.ws("\"\"");
        try self.ws(", ");
        try optInt(self, a1, scope);
        try self.ws(", ");
        try optInt(self, a2, scope);
        try self.ws(")");
        return true;
    }

    // count / find / rfind / index / rindex(sub, [start, [end]]).
    if (eq(u8, mname, "count") or eq(u8, mname, "find") or eq(u8, mname, "rfind") or
        eq(u8, mname, "index") or eq(u8, mname, "rindex"))
    {
        const raises = eq(u8, mname, "index") or eq(u8, mname, "rindex");
        const wrap = if (raises) try exceptions.wrapFor(self, "ValueError") else null;
        if (wrap) |wr| try self.w("({s}", .{wr.prefix});
        try self.w("__zy_str_{s}_x{s}(", .{ mname, if (wrap != null) "_try" else "" });
        try self.emitExpr(recv, scope);
        try self.ws(", ");
        if (a0) |p| try emitStrArg(self, p, scope, try std.fmt.allocPrint(self.arena, "{s}() argument 1 must be str, not None", .{mname})) else try self.ws("\"\"");
        try self.ws(", ");
        try optInt(self, a1, scope);
        try self.ws(", ");
        try optInt(self, a2, scope);
        try self.ws(")");
        if (wrap) |wr| try self.w("{s})", .{wr.suffix});
        return true;
    }

    // partition / rpartition(sep) -> (antes, sep, despues).
    if (eq(u8, mname, "partition") or eq(u8, mname, "rpartition")) {
        try self.w("__zy_str_{s}(", .{mname});
        try self.emitExpr(recv, scope);
        try self.ws(", ");
        if (a0) |p| try emitStrArg(self, p, scope, "must be str, not NoneType") else try self.ws("\"\"");
        try self.ws(")");
        return true;
    }

    // replace(old, new, [count]).
    if (eq(u8, mname, "replace")) {
        const cnt = S.arg(args, kwargs, 2, "count");
        try self.ws("__zy_str_replace_x(");
        try self.emitExpr(recv, scope);
        try self.ws(", ");
        if (a0) |p| try emitStrArg(self, p, scope, "replace() argument 1 must be str, not None") else try self.ws("\"\"");
        try self.ws(", ");
        if (a1) |p| try emitStrArg(self, p, scope, "replace() argument 2 must be str, not None") else try self.ws("\"\"");
        try self.ws(", ");
        if (cnt) |cn| try self.emitAsI64(cn, scope) else try self.ws("-1");
        try self.ws(")");
        return true;
    }

    // split / rsplit(sep=None, maxsplit=-1).
    if (eq(u8, mname, "split") or eq(u8, mname, "rsplit")) {
        const sep = S.arg(args, kwargs, 0, "sep");
        const mx = S.arg(args, kwargs, 1, "maxsplit");
        // Un separador vacío es un ValueError: forma capturable si hace falta.
        const wrap = if (!S.isNone(sep)) try exceptions.wrapFor(self, "ValueError") else null;
        if (wrap) |wr| try self.w("({s}", .{wr.prefix});
        try self.w("__zy_str_{s}_x{s}(", .{ mname, if (wrap != null) "_try" else "" });
        try self.emitExpr(recv, scope);
        try self.ws(", ");
        try optStr(self, sep, scope);
        try self.ws(", ");
        if (mx) |m| try self.emitAsI64(m, scope) else try self.ws("-1");
        try self.ws(")");
        if (wrap) |wr| try self.w("{s})", .{wr.suffix});
        return true;
    }
    if (eq(u8, mname, "splitlines")) {
        const ke = S.arg(args, kwargs, 0, "keepends");
        try self.ws("__zy_str_splitlines_x(");
        try self.emitExpr(recv, scope);
        try self.ws(", ");
        if (ke) |k| try self.emitTruthy(k, scope) else try self.ws("false");
        try self.ws(")");
        return true;
    }

    // sep.join(iterable) -> str.
    if (eq(u8, mname, "join")) {
        try self.ws("__zy_str_join(");
        try self.emitExpr(recv, scope);
        try self.ws(", ");
        // (A generator whose body raises: gone through here, its exception
        // catchable, `emitIterArg`.)
        if (a0) |p| {
            const gen_raises = if (self.typeOf(p)) |t| t.kind == .generator and @import("../exceptions.zig").genRaises(self, t) else false;
            if (gen_raises) try @import("iterable_builtins.zig").emitIterArg(self, p, scope) else try self.emitExpr(p, scope);
        } else try self.ws("__zy_list_empty([]const u8)");
        try self.ws(")");
        return true;
    }

    // Padding: zfill(width), ljust/rjust/center(width[, fillchar]).
    if (eq(u8, mname, "zfill")) {
        try self.ws("__zy_str_zfill(");
        try self.emitExpr(recv, scope);
        try self.ws(", ");
        if (a0) |p| try self.emitAsI64(p, scope) else try self.ws("0");
        try self.ws(")");
        return true;
    }
    if (eq(u8, mname, "ljust") or eq(u8, mname, "rjust") or eq(u8, mname, "center")) {
        try self.w("__zy_str_{s}(", .{mname});
        try self.emitExpr(recv, scope);
        try self.ws(", ");
        if (a0) |p| try self.emitAsI64(p, scope) else try self.ws("0");
        try self.ws(", ");
        if (a1) |p| try self.emitExpr(p, scope) else try self.ws("\" \"");
        try self.ws(")");
        return true;
    }

    if (eq(u8, mname, "removeprefix") or eq(u8, mname, "removesuffix")) {
        try self.w("__zy_str_{s}(", .{mname});
        try self.emitExpr(recv, scope);
        try self.ws(", ");
        if (a0) |p| try emitStrArg(self, p, scope, try std.fmt.allocPrint(self.arena, "{s}() argument must be str, not None", .{mname})) else try self.ws("\"\"");
        try self.ws(")");
        return true;
    }
    if (eq(u8, mname, "expandtabs")) {
        const ts = S.arg(args, kwargs, 0, "tabsize");
        try self.ws("__zy_str_expandtabs(");
        try self.emitExpr(recv, scope);
        try self.ws(", ");
        if (ts) |t| try self.emitAsI64(t, scope) else try self.ws("8");
        try self.ws(")");
        return true;
    }
    // `s.maketrans(...)`: el método estático `str.maketrans` llamado desde
    // un texto; el receptor no cuenta.
    if (eq(u8, mname, "maketrans")) {
        try self.ws("__zy_str_maketrans(");
        if (a0) |p| try self.emitExpr(p, scope) else return false;
        try self.ws(", ");
        if (args.len > 1) try self.emitExpr(args[1], scope) else try self.ws("\"\"");
        try self.ws(", ");
        if (args.len > 2) try self.emitExpr(args[2], scope) else try self.ws("\"\"");
        try self.ws(")");
        return true;
    }
    if (eq(u8, mname, "translate")) {
        try self.ws("__zy_str_translate(");
        try self.emitExpr(recv, scope);
        try self.ws(", ");
        if (a0) |p| try self.emitExpr(p, scope) else return false;
        try self.ws(")");
        return true;
    }

    // format(*args, **kwargs) / format_map(mapping): la plantilla se aplica
    // al ejecutar, con los argumentos ya evaluados en su orden.
    if (eq(u8, mname, "format")) {
        const fwrap = try exceptions.wrapFor(self, "ValueError|IndexError|KeyError");
        if (fwrap) |wr| try self.w("({s}", .{wr.prefix});
        defer if (fwrap) |wr| self.w("{s})", .{wr.suffix}) catch {};
        try self.w("__zy_str_format{s}(", .{if (fwrap != null) "_try" else ""});
        try self.emitExpr(recv, scope);
        try self.ws(", .{");
        for (args, 0..) |a, i| {
            if (i > 0) try self.ws(", ");
            try self.emitExpr(a, scope);
        }
        try self.ws("}, .{");
        for (kwargs, 0..) |k, i| {
            if (i > 0) try self.ws(", ");
            try self.ws(".{ ");
            try self.emitStringLiteral(k.name);
            try self.ws(", ");
            try self.emitExpr(k.value, scope);
            try self.ws(" }");
        }
        try self.ws("})");
        return true;
    }
    if (eq(u8, mname, "format_map")) {
        const fwrap = try exceptions.wrapFor(self, "ValueError|IndexError|KeyError");
        if (fwrap) |wr| try self.w("({s}", .{wr.prefix});
        defer if (fwrap) |wr| self.w("{s})", .{wr.suffix}) catch {};
        try self.w("__zy_str_format{s}(", .{if (fwrap != null) "_try" else ""});
        try self.emitExpr(recv, scope);
        try self.ws(", .{}, ");
        if (a0) |p| try self.emitExpr(p, scope) else return false;
        try self.ws(")");
        return true;
    }

    // encode() -> bytes: el texto ya es UTF-8.
    if (eq(u8, mname, "encode")) {
        // With `errors` (or by keyword): the full form, raising a catchable
        // UnicodeEncodeError.
        var enc_n: ?*Node = if (args.len >= 1) args[0] else null;
        var err_n: ?*Node = if (args.len >= 2) args[1] else null;
        for (kwargs) |kw| {
            if (eq(u8, kw.name, "encoding")) enc_n = kw.value;
            if (eq(u8, kw.name, "errors")) err_n = kw.value;
        }
        // (Also a plain `encode()` where the program catches the error:
        // `try: s.encode() except UnicodeEncodeError:` finds surrogates.)
        const caught = exceptions.programCatches(self, "UnicodeEncodeError") or exceptions.programCatches(self, "UnicodeError");
        if (err_n != null or (kwargs.len > 0 and enc_n != null) or caught) {
            const ewrap = try exceptions.wrapFor(self, "UnicodeEncodeError|LookupError");
            if (ewrap) |wr| try self.w("({s}", .{wr.prefix});
            defer if (ewrap) |wr| self.w("{s})", .{wr.suffix}) catch {};
            try self.w("__zy_str_encode_full{s}(", .{if (ewrap != null) "_try" else ""});
            try self.emitExpr(recv, scope);
            try self.ws(", ");
            if (enc_n) |e| {
                try self.ws("__zy_str(");
                try self.emitExpr(e, scope);
                try self.ws(")");
            } else try self.ws("\"utf-8\"");
            try self.ws(", ");
            if (err_n) |e| {
                try self.ws("__zy_str(");
                try self.emitExpr(e, scope);
                try self.ws(")");
            } else try self.ws("\"strict\"");
            try self.ws(")");
            return true;
        }
        // `encoding` as the first positional argument (utf-8 when absent).
        if (args.len >= 1) {
            try self.ws("__zy_str_encode_enc(");
            try self.emitExpr(recv, scope);
            // (A dynamic encoding, `encoding or "utf-8"`: its text.)
            try self.ws(", __zy_str(");
            try self.emitExpr(args[0], scope);
            try self.ws("))");
            return true;
        }
        try self.ws("__zy_str_encode_b(");
        try self.emitExpr(recv, scope);
        try self.ws(")");
        return true;
    }

    return false;
}


/// Emit a method call on a builtin collection (list / dict / set). Returns
/// true if it handled the call, false if `mname` is not a known method for
/// that collection (caller falls through to other dispatch).
/// El valor de un argumento por nombre, o null.
pub fn kwargOf(kwargs: []const ast.KwArg, name: []const u8) ?*Node {
    for (kwargs) |kw| {
        if (std.mem.eql(u8, kw.name, name)) return kw.value;
    }
    return null;
}

/// A text argument of a `str` method; a dynamic value (a field that holds
/// a text in this program but was widened elsewhere) is converted.
/// A str argument of a str method: a dynamic value as its str, None (or an
/// optional that is None) CPython's TypeError, `none_msg`.
fn emitStrArg(self: *Codegen, p: *Node, scope: *Scope, none_msg: []const u8) CodegenError!void {
    const t = self.typeOf(p);
    const dyn = t != null and t.?.kind == .dynamic;
    const maybe_none = t != null and (t.?.kind == .none or t.?.kind == .optional);
    if (maybe_none) {
        try self.ws("__zy_str_arg(");
        try self.emitExpr(p, scope);
        try self.w(", \"{s}\")", .{none_msg});
        return;
    }
    if (dyn) try self.ws("__zy_dyn_as([]const u8, ");
    try self.emitExpr(p, scope);
    if (dyn) try self.ws(")");
}
