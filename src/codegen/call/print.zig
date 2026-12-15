//! `print(...)` with `sep`, `end`, `file`, `flush`.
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

/// `print(...)` with `flush=`: the print, then, when the flag is true, the
/// standard output's buffer written out (`__zy_stdout_flush`).
pub fn emitPrint(self: *Codegen, c: anytype, scope: *Scope) CodegenError!void {
    const fl = kwarg(c, "flush") orelse return emitPrintCall(self, c, scope);
    if (fl.kind == .bool_literal and !fl.data.bool_literal.value) return emitPrintCall(self, c, scope);
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("(__pf{d}: {{ _ = ", .{n});
    try emitPrintCall(self, c, scope);
    try self.ws("; if (ZyAny.from(");
    try self.emitExpr(fl, scope);
    try self.w(").truthy()) __zy_stdout_flush(); break :__pf{d} {{}}; }})", .{n});
}

/// Emit a Python-like print() that handles ints, floats, bools, and strings.
/// Supports the `sep=` and `end=` keyword arguments (`flush=`: `emitPrint`).
/// `file=` is accepted but only stdout is supported (any other target is
/// ignored, since arbitrary file objects are out of scope).
fn emitPrintCall(self: *Codegen, c: anytype, scope: *Scope) CodegenError!void {
    const args = c.args;
    const sep = kwarg(c, "sep");
    const end = kwarg(c, "end");
    // `print(..., **d)`: the keywords bound when it runs.
    if (c.star_kwargs) |dk| {
        const wr: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null)
            try exceptions.raiseWrap(self)
        else
            .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
        try self.w("{s}__zy_print_kw_try(.{{", .{wr.prefix});
        for (args, 0..) |arg, i| {
            if (i > 0) try self.ws(", ");
            if (arg.kind == .none_literal) try self.ws("@as(?i64, null)") else try self.emitExpr(arg, scope);
        }
        try self.ws("}, ");
        if (c.star_args) |sa| try self.emitExpr(sa, scope) else try self.ws("null");
        try self.ws(", __zy_kwdict(.{");
        for (c.kwargs, 0..) |kw, i| {
            if (i > 0) try self.ws(", ");
            try self.w(".{{ \"{s}\", ", .{kw.name});
            if (kw.value.kind == .none_literal) try self.ws("@as(?i64, null)") else try self.emitExpr(kw.value, scope);
            try self.ws(" }");
        }
        try self.ws("}), ");
        try self.emitExpr(dk, scope);
        try self.w("){s}", .{wr.suffix});
        return;
    }
    // `print(*items)`: the unpacked items after the explicit ones.
    if (c.star_args) |sa| if (kwarg(c, "file") == null) {
        try self.ws("__zy_print_star(");
        try emitPrintText(self, sep, "sep", "\" \"", scope);
        try self.ws(", ");
        try emitPrintText(self, end, "end", "\"\\n\"", scope);
        try self.ws(", .{");
        for (args, 0..) |arg, i| {
            if (i > 0) try self.ws(", ");
            if (arg.kind == .none_literal) try self.ws("@as(?i64, null)") else try self.emitExpr(arg, scope);
        }
        try self.ws("}, ");
        try self.emitExpr(sa, scope);
        try self.ws(")");
        return;
    };
    // print(..., file=f): sys.stderr, sys.stdout o un archivo abierto.
    if (kwarg(c, "file")) |f| {
        // An object of the program with `write` (a `StringIO`); a value of
        // no fixed type or one that may be None (`file=None` by default):
        // decided when it runs.
        if (self.typeOf(f)) |ft| if ((ft.kind == .instance and !ft.is_class_ref and self.m.classes.contains(ft.class_name)) or
            ft.kind == .dynamic or ft.kind == .optional or ft.kind == .none)
        {
            const any_f = ft.kind != .instance;
            const wr: @import("../exceptions.zig").RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null)
                try @import("../exceptions.zig").raiseWrap(self)
            else
                .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
            if (any_f) {
                try self.w("{s}__zy_print_items_any(", .{wr.prefix});
                try self.emitExpr(f, scope);
                try self.ws(", ");
            } else {
                try self.w("{s}__zy_print_items_obj(ZyAny.from(", .{wr.prefix});
                try self.emitExpr(f, scope);
                try self.ws("), ");
            }
            try emitPrintText(self, sep, "sep", "\" \"", scope);
            try self.ws(", ");
            try emitPrintText(self, end, "end", "\"\\n\"", scope);
            try self.ws(", .{");
            for (args, 0..) |arg, i| {
                if (i > 0) try self.ws(", ");
                if (arg.kind == .none_literal) try self.ws("@as(?i64, null)") else try self.emitExpr(arg, scope);
            }
            try self.w("}}){s}", .{wr.suffix});
            return;
        };
        try self.ws("__zy_print_items_to(");
        try self.emitExpr(f, scope);
        try self.ws(", ");
        try emitPrintText(self, sep, "sep", "\" \"", scope);
        try self.ws(", ");
        try emitPrintText(self, end, "end", "\"\\n\"", scope);
        try self.ws(", .{");
        for (args, 0..) |arg, i| {
            if (i > 0) try self.ws(", ");
            if (arg.kind == .none_literal) try self.ws("@as(?i64, null)") else try self.emitExpr(arg, scope);
        }
        try self.ws("})");
        return;
    }
    // Fast path: no sep/end overrides -> use the existing helpers.
    if (sep == null and end == null) {
        if (args.len == 0) {
            try self.ws("__zy_println(\"\")");
            return;
        }
        try self.ws("__zy_print_items(.{");
        for (args, 0..) |arg, i| {
            if (i > 0) try self.ws(", ");
            // A bare `None` literal has no inferable optional payload type, so
            // wrap it as `@as(?i64, null)` to drive the runtime's "None" path.
            if (arg.kind == .none_literal) {
                try self.ws("@as(?i64, null)");
            } else {
                try self.emitExpr(arg, scope);
            }
        }
        try self.ws("})");
        return;
    }
    // sep=/end= form: route through __zy_print_items_se(sep, end, .{items}).
    try self.ws("__zy_print_items_se(");
    try emitPrintText(self, sep, "sep", "\" \"", scope);
    try self.ws(", ");
    try emitPrintText(self, end, "end", "\"\\n\"", scope);
    try self.ws(", .{");
    for (args, 0..) |arg, i| {
        if (i > 0) try self.ws(", ");
        if (arg.kind == .none_literal) {
            try self.ws("@as(?i64, null)");
        } else {
            try self.emitExpr(arg, scope);
        }
    }
    try self.ws("})");
}

/// `sep=` or `end=` of `print`: the text, or (`dflt`, a Zig literal) when it
/// is not given. One that may be None or has no fixed type is checked when
/// it runs: None is `dflt`, and what is not a str Python's TypeError.
fn emitPrintText(self: *Codegen, node: ?*Node, comptime what: []const u8, dflt: []const u8, scope: *Scope) CodegenError!void {
    const n = node orelse return self.ws(dflt);
    const k = if (self.typeOf(n)) |t| t.kind else .unknown;
    if (k != .dynamic and k != .optional and k != .none) return self.emitExpr(n, scope);
    const wr: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null)
        try exceptions.raiseWrap(self)
    else
        .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
    try self.w("{s}__zy_print_text_try(", .{wr.prefix});
    try self.emitExpr(n, scope);
    try self.w(", \"" ++ what ++ "\", {s}){s}", .{ dflt, wr.suffix });
}
