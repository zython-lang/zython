//! Methods of `bytes` and `bytearray`.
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

/// Los métodos de `bytes` y `bytearray` (runtime: `__zy_b_*`). Trabajan
/// sobre los bytes del receptor; lo que es binario vuelve con el tipo del
/// receptor (`bytes` o `bytearray`), como en Python.
pub fn emitBytesMethod(self: *Codegen, recv: *Node, is_ba: bool, mname: []const u8, args: []*Node, kwargs: []const ast.KwArg, scope: *Scope) CodegenError!bool {
    const eq = std.mem.eql;
    const T: []const u8 = if (is_ba) "ZyBytearray" else "ZyBytes";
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
        fn view(cg: *Codegen, n: *Node, sc: *Scope) CodegenError!void {
            try cg.ws("__zy_b_view(");
            // A str where bytes go (`b.replace("\r\n", "\n")`): Python's
            // TypeError (it is computed first).
            if (cg.typeOf(n)) |t| if (t.kind == .string) {
                const wrap = try exceptions.wrapFor(cg, "TypeError");
                try cg.ws(if (wrap) |wr| wr.prefix else "(");
                try cg.ws("__zy_type_error_like_try(");
                try cg.emitExpr(n, sc);
                try cg.ws(", \"a bytes-like object is required, not 'str'\")");
                try cg.ws(if (wrap) |wr| wr.suffix else " catch __zy_unhandled())");
                try cg.ws(")");
                return;
            };
            try cg.emitExpr(n, sc);
            try cg.ws(")");
        }
        fn optView(cg: *Codegen, n: ?*Node, sc: *Scope) CodegenError!void {
            if (isNone(n)) return cg.ws("@as(?[]const u8, null)");
            try cg.ws("__zy_b_optview(");
            try cg.emitExpr(n.?, sc);
            try cg.ws(")");
        }
        fn optInt(cg: *Codegen, n: ?*Node, sc: *Scope) CodegenError!void {
            if (isNone(n)) return cg.ws("@as(?i64, null)");
            try cg.ws("@as(?i64, ");
            try cg.emitAsI64(n.?, sc);
            try cg.ws(")");
        }
    };
    const a0 = S.arg(args, kwargs, 0, "");
    const a1 = S.arg(args, kwargs, 1, "");
    const a2 = S.arg(args, kwargs, 2, "");
    // Mutadores de bytearray: sobre el propio objeto.
    if (is_ba) {
        const muts = [_][]const u8{ "append", "extend", "insert", "pop", "remove", "clear", "reverse", "copy" };
        for (muts) |m| if (eq(u8, mname, m)) {
            const raises = eq(u8, m, "pop") or eq(u8, m, "remove");
            const wrap = if (raises) try exceptions.wrapFor(self, if (eq(u8, m, "pop")) "IndexError" else "ValueError") else null;
            if (wrap) |wr| try self.w("({s}", .{wr.prefix});
            try self.ws("@constCast(&");
            try self.emitExpr(recv, scope);
            try self.w(").{s}{s}(", .{ m, if (wrap != null) "Try" else "" });
            if (eq(u8, m, "insert")) {
                if (a0) |x| try self.emitAsI64(x, scope);
                try self.ws(", ");
                if (a1) |x| try self.emitExpr(x, scope);
            } else if (eq(u8, m, "pop")) {
                try S.optInt(self, a0, scope);
            } else if (a0) |x| try self.emitExpr(x, scope);
            try self.ws(")");
            if (wrap) |wr| try self.w("{s})", .{wr.suffix});
            return true;
        };
    }
    // El receptor, visto como bytes.
    const recvView = struct {
        fn f(cg: *Codegen, r: *Node, sc: *Scope) CodegenError!void {
            try S.view(cg, r, sc);
        }
    }.f;
    // Sin argumentos.
    const plain = [_][2][]const u8{
        .{ "upper", "__zy_b_upper" },         .{ "lower", "__zy_b_lower" },
        .{ "swapcase", "__zy_b_swapcase" },   .{ "capitalize", "__zy_b_capitalize" },
        .{ "title", "__zy_b_title" },
    };
    for (plain) |e| if (eq(u8, mname, e[0])) {
        try self.w("__zy_b_as({s}, {s}(", .{ T, e[1] });
        try recvView(self, recv, scope);
        try self.ws("))");
        return true;
    };
    const preds = [_][2][]const u8{
        .{ "isalpha", "__zy_b_isalpha" }, .{ "isalnum", "__zy_b_isalnum" }, .{ "isdigit", "__zy_b_isdigit" },
        .{ "isspace", "__zy_b_isspace" }, .{ "isascii", "__zy_b_isascii" }, .{ "islower", "__zy_b_islower" },
        .{ "isupper", "__zy_b_isupper" }, .{ "istitle", "__zy_b_istitle" },
    };
    for (preds) |e| if (eq(u8, mname, e[0])) {
        try self.w("{s}(", .{e[1]});
        try recvView(self, recv, scope);
        try self.ws(")");
        return true;
    };
    if (eq(u8, mname, "count") or eq(u8, mname, "find") or eq(u8, mname, "rfind") or eq(u8, mname, "index") or eq(u8, mname, "rindex")) {
        const raises = eq(u8, mname, "index") or eq(u8, mname, "rindex");
        const wrap = if (raises) try exceptions.wrapFor(self, "ValueError") else null;
        if (wrap) |wr| try self.w("({s}", .{wr.prefix});
        const fname = if (eq(u8, mname, "count")) "count_any" else mname;
        try self.w("__zy_b_{s}{s}{s}(", .{ fname, if (eq(u8, mname, "count")) "" else "_x", if (wrap != null) "_try" else "" });
        try recvView(self, recv, scope);
        try self.ws(", ");
        if (a0) |x| try self.emitExpr(x, scope) else try self.ws("\"\"");
        try self.ws(", ");
        try S.optInt(self, a1, scope);
        try self.ws(", ");
        try S.optInt(self, a2, scope);
        try self.ws(")");
        if (wrap) |wr| try self.w("{s})", .{wr.suffix});
        return true;
    }
    if (eq(u8, mname, "startswith") or eq(u8, mname, "endswith")) {
        try self.ws("__zy_b_affix(");
        try recvView(self, recv, scope);
        try self.ws(", ");
        if (a0) |x| try self.emitExpr(x, scope) else return false;
        try self.ws(", ");
        try S.optInt(self, a1, scope);
        try self.ws(", ");
        try S.optInt(self, a2, scope);
        try self.w(", {s})", .{if (eq(u8, mname, "endswith")) "true" else "false"});
        return true;
    }
    if (eq(u8, mname, "replace")) {
        const cnt = S.arg(args, kwargs, 2, "count");
        try self.w("__zy_b_as({s}, __zy_b_replace_x(", .{T});
        try recvView(self, recv, scope);
        try self.ws(", ");
        if (a0) |x| try S.view(self, x, scope) else return false;
        try self.ws(", ");
        if (a1) |x| try S.view(self, x, scope) else return false;
        try self.ws(", ");
        if (cnt) |c| try self.emitAsI64(c, scope) else try self.ws("-1");
        try self.ws("))");
        return true;
    }
    if (eq(u8, mname, "split") or eq(u8, mname, "rsplit")) {
        const sep = S.arg(args, kwargs, 0, "sep");
        const wrap = if (!S.isNone(sep)) try exceptions.wrapFor(self, "ValueError") else null;
        try self.w("__zy_b_list_as({s}, ", .{T});
        if (wrap) |wr| try self.w("({s}", .{wr.prefix});
        try self.w("__zy_b_{s}_x{s}(", .{ mname, if (wrap != null) "_try" else "" });
        try recvView(self, recv, scope);
        try self.ws(", ");
        try S.optView(self, sep, scope);
        try self.ws(", ");
        if (S.arg(args, kwargs, 1, "maxsplit")) |m| try self.emitAsI64(m, scope) else try self.ws("-1");
        try self.ws(")");
        if (wrap) |wr| try self.w("{s})", .{wr.suffix});
        try self.ws(")");
        return true;
    }
    if (eq(u8, mname, "splitlines")) {
        try self.w("__zy_b_list_as({s}, __zy_b_splitlines_x(", .{T});
        try recvView(self, recv, scope);
        try self.ws(", ");
        if (S.arg(args, kwargs, 0, "keepends")) |k| try self.emitTruthy(k, scope) else try self.ws("false");
        try self.ws("))");
        return true;
    }
    if (eq(u8, mname, "strip") or eq(u8, mname, "lstrip") or eq(u8, mname, "rstrip")) {
        try self.w("__zy_b_as({s}, __zy_b_strip_x(", .{T});
        try recvView(self, recv, scope);
        try self.ws(", ");
        try S.optView(self, a0, scope);
        try self.w(", {s}, {s}))", .{ if (eq(u8, mname, "rstrip")) "false" else "true", if (eq(u8, mname, "lstrip")) "false" else "true" });
        return true;
    }
    if (eq(u8, mname, "center") or eq(u8, mname, "ljust") or eq(u8, mname, "rjust")) {
        try self.w("__zy_b_as({s}, __zy_b_pad(", .{T});
        try recvView(self, recv, scope);
        try self.ws(", ");
        if (a0) |x| try self.emitAsI64(x, scope) else try self.ws("0");
        try self.ws(", ");
        if (a1) |x| try S.view(self, x, scope) else try self.ws("\" \"");
        try self.w(", '{c}'))", .{mname[0]});
        return true;
    }
    if (eq(u8, mname, "zfill")) {
        try self.w("__zy_b_as({s}, __zy_str_zfill(", .{T});
        try recvView(self, recv, scope);
        try self.ws(", ");
        if (a0) |x| try self.emitAsI64(x, scope) else try self.ws("0");
        try self.ws("))");
        return true;
    }
    if (eq(u8, mname, "partition") or eq(u8, mname, "rpartition")) {
        try self.w("__zy_b_trio_as({s}, __zy_b_partition(", .{T});
        try recvView(self, recv, scope);
        try self.ws(", ");
        if (a0) |x| try S.view(self, x, scope) else return false;
        try self.w(", {s}))", .{if (eq(u8, mname, "rpartition")) "true" else "false"});
        return true;
    }
    if (eq(u8, mname, "removeprefix") or eq(u8, mname, "removesuffix")) {
        try self.w("__zy_b_as({s}, __zy_str_{s}(", .{ T, mname });
        try recvView(self, recv, scope);
        try self.ws(", ");
        if (a0) |x| try S.view(self, x, scope) else return false;
        try self.ws("))");
        return true;
    }
    if (eq(u8, mname, "expandtabs")) {
        try self.w("__zy_b_as({s}, __zy_b_expandtabs(", .{T});
        try recvView(self, recv, scope);
        try self.ws(", ");
        if (S.arg(args, kwargs, 0, "tabsize")) |x| try self.emitAsI64(x, scope) else try self.ws("8");
        try self.ws("))");
        return true;
    }
    if (eq(u8, mname, "join")) {
        try self.w("__zy_b_as({s}, __zy_b_join(", .{T});
        try recvView(self, recv, scope);
        try self.ws(", ");
        if (a0) |x| try self.emitExpr(x, scope) else return false;
        try self.ws("))");
        return true;
    }
    if (eq(u8, mname, "decode")) {
        const wrap = try exceptions.wrapFor(self, "UnicodeDecodeError");
        // (Of a `bytearray`, a text of its own: what it decodes as a view of
        // the bytes would change with them.)
        if (is_ba) try self.ws("__zy_str_dupe(");
        if (wrap) |wr| try self.w("({s}", .{wr.prefix});
        try self.w("__zy_b_decode{s}(", .{if (wrap != null) "_try" else ""});
        try recvView(self, recv, scope);
        try self.ws(", ");
        // (Text of any static type: a dynamic value holds a str.)
        if (S.arg(args, kwargs, 0, "encoding")) |x| {
            try self.ws("__zy_conv_as([]const u8, ");
            try self.emitExpr(x, scope);
            try self.ws(")");
        } else try self.ws("\"utf-8\"");
        try self.ws(", ");
        if (S.arg(args, kwargs, 1, "errors")) |x| {
            try self.ws("__zy_conv_as([]const u8, ");
            try self.emitExpr(x, scope);
            try self.ws(")");
        } else try self.ws("\"strict\"");
        try self.ws(")");
        if (wrap) |wr| try self.w("{s})", .{wr.suffix});
        if (is_ba) try self.ws(")");
        return true;
    }
    // `b.translate(tabla, delete=b"")`: la tabla es None o 256 bytes.
    if (eq(u8, mname, "translate")) {
        try self.w("__zy_b_as({s}, __zy_b_translate(", .{T});
        try recvView(self, recv, scope);
        try self.ws(", ");
        const tbl = S.arg(args, kwargs, 0, "table") orelse return false;
        if (tbl.kind == .none_literal) try self.ws("null") else try S.view(self, tbl, scope);
        try self.ws(", ");
        if (S.arg(args, kwargs, 1, "delete")) |x| try S.view(self, x, scope) else try self.ws("\"\"");
        try self.ws("))");
        return true;
    }
    if (eq(u8, mname, "hex")) {
        try self.ws("__zy_b_hex(");
        try recvView(self, recv, scope);
        try self.ws(", ");
        if (S.arg(args, kwargs, 0, "sep")) |x| try self.emitExpr(x, scope) else try self.ws("\"\"");
        try self.ws(", ");
        if (S.arg(args, kwargs, 1, "bytes_per_sep")) |x| try self.emitAsI64(x, scope) else try self.ws("1");
        try self.ws(")");
        return true;
    }
    return false;
}
