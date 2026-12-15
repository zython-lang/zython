//! Reflexión: `getattr`/`setattr`/`hasattr` con el nombre en una variable,
//! `vars(obj)` / `obj.__dict__`, `globals()` y `locals()`.
//!
//! Un objeto de Zython es un `struct` con los campos que el programa le da,
//! así que un atributo por nombre es una comparación con cada campo, que Zig
//! desenrolla al compilar (rt: `__zy_getattr_opt`, `__zy_setattr_ok`). Sobre
//! un valor dinámico, lo mismo a través de la vtable del objeto. Los
//! diccionarios son `dict[str, dinámico]`, una foto del momento (como
//! `locals()` en CPython).
//!
//! Límites: `setattr` sobre un atributo que la clase no tiene es un
//! `AttributeError` (los campos de una clase son fijos), y no hay `eval` ni
//! `exec` (el programa se compila antes de ejecutarse).

const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const codegen = @import("mod.zig");
const exceptions = @import("exceptions.zig");
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Node = ast.Node;
const Scope = @import("scope.zig").Scope;

/// Emite la llamada si es de reflexión. false: no lo es.
pub fn tryEmit(self: *Codegen, name: []const u8, c: ast.Call, scope: *Scope) CodegenError!bool {
    if (self.m.funcs.contains(name) or self.m.classes.contains(name) or scope.lookup(name) != null) return false;
    if (std.mem.eql(u8, name, "getattr") and (c.args.len == 2 or c.args.len == 3)) {
        if (c.args.len == 3) {
            // Con valor por omisión: el de un AttributeError.
            try self.ws("__zy_getattr_or(");
            try self.emitExpr(c.args[0], scope);
            try self.ws(", ");
            try self.emitExpr(c.args[1], scope);
            try self.ws(", ");
            try self.emitExpr(c.args[2], scope);
            try self.ws(")");
            return true;
        }
        try emitRaising(self, "__zy_getattr", c, scope);
        return true;
    }
    if ((std.mem.eql(u8, name, "setattr") or std.mem.eql(u8, name, "__zy_rawsetattr") or std.mem.eql(u8, name, "__zy_dictsetattr")) and c.args.len == 3) {
        const dict = std.mem.eql(u8, name, "__zy_dictsetattr");
        const raw = dict or std.mem.eql(u8, name, "__zy_rawsetattr");
        const wrap = try exceptions.wrapForSetattr(self, self.typeOf(c.args[0]), raw, !dict);
        if (wrap) |wr| try self.ws(wr.prefix);
        try self.w("{s}{s}(", .{ if (dict) "__zy_dictsetattr" else if (raw) "__zy_rawsetattr" else "__zy_setattr", if (wrap != null) "_try" else "" });
        for (c.args, 0..) |a, i| {
            if (i > 0) try self.ws(", ");
            try self.emitExpr(a, scope);
        }
        try self.ws(")");
        if (wrap) |wr| try self.ws(wr.suffix);
        return true;
    }
    // `__zy_own_or(o, "name", v)` (desugar `descriptors`, a non-data
    // descriptor's read): what the object holds under that name (its
    // `__dict__`), else `v`, evaluated only then.
    if (std.mem.eql(u8, name, "__zy_own_or") and c.args.len == 3) {
        const n = self.tmp_counter;
        self.tmp_counter += 1;
        try self.w("(__zy_ow{d}: {{ if (__ZyXattr.get(", .{n});
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        try self.emitExpr(c.args[1], scope);
        try self.w(")) |__zy_ov{d}| break :__zy_ow{d} __zy_dyn_as(@TypeOf(", .{ n, n });
        try self.emitExpr(c.args[2], scope);
        try self.w("), __zy_ov{d}); break :__zy_ow{d} ", .{ n, n });
        try self.emitExpr(c.args[2], scope);
        try self.ws("; })");
        return true;
    }
    // `__zy_own_keep(o, "name", v)`: `v`, kept as the object's own value
    // of that name (a `cached_property`'s first read).
    if (std.mem.eql(u8, name, "__zy_own_keep") and c.args.len == 3) {
        try self.ws("__zy_own_keep(");
        for (c.args, 0..) |x, i| {
            if (i > 0) try self.ws(", ");
            try self.emitExpr(x, scope);
        }
        try self.ws(")");
        return true;
    }
    // `__zy_dictdelattr(o, "name")`: `del o.__dict__[name]`, AttributeError
    // when it holds none.
    if (std.mem.eql(u8, name, "__zy_dictdelattr") and c.args.len == 2) {
        const wrap = (try exceptions.wrapFor(self, "AttributeError")) orelse exceptions.RaiseWrap{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
        try self.w("{s}__zy_xattr_del(", .{wrap.prefix});
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        try self.emitExpr(c.args[1], scope);
        try self.w("){s}", .{wrap.suffix});
        return true;
    }
    if (std.mem.eql(u8, name, "hasattr") and c.args.len == 2) {
        // Un método o una variable de la clase: está siempre.
        if (c.args[1].kind == .string_literal) if (self.typeOf(c.args[0])) |t| if (t.kind == .instance and self.m.classes.contains(t.class_name)) {
            const an = c.args[1].data.string_literal.value;
            // (What `type` gives every class: a class has them, its objects
            // do not.)
            const of_type = t.is_class_ref and for ([_][]const u8{ "__annotations__", "__mro__", "__bases__", "__base__", "__name__", "__qualname__", "__dict__", "__module__", "__doc__" }) |tn| {
                if (std.mem.eql(u8, tn, an)) break true;
            } else false;
            if ((of_type or self.m.classMethod(t.class_name, an) != null or classHasAttr(self, t.class_name, an)) and
                !self.m.isMethodMutated(t.class_name, an, t.is_class_ref, t.is_polymorphic))
            {
                try self.ws("(__zy_hasattr(");
                try self.emitExpr(c.args[0], scope);
                try self.ws(", \"\") or true)");
                return true;
            }
        };
        // An object of the runtime (a socket, a file): the methods and
        // attributes its table gives it, the same that a call or a read of
        // them finds.
        if (c.args[1].kind == .string_literal) if (self.typeOf(c.args[0])) |t| if (t.kind == .instance) {
            const sl = @import("../stdlib/mod.zig");
            const an = c.args[1].data.string_literal.value;
            if (sl.findObjMethod(t.class_name, an) != null or sl.findObjAttr(t.class_name, an) != null) {
                try self.ws("(__zy_hasattr(");
                try self.emitExpr(c.args[0], scope);
                try self.ws(", \"\") or true)");
                return true;
            }
        };
        try self.ws("__zy_hasattr(");
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        try self.emitExpr(c.args[1], scope);
        try self.ws(")");
        return true;
    }
    if (std.mem.eql(u8, name, "vars") and c.args.len == 1) {
        // A class of the program: its namespace (`C.__dict__`).
        if (self.typeOf(c.args[0])) |t| if (t.kind == .instance and t.is_class_ref) if (self.m.classes.get(t.class_name)) |cnode| {
            try @import("expr.zig").emitClassDict(self, t.class_name, cnode);
            return true;
        };
        try emitVars(self, c.args[0], scope);
        return true;
    }
    if ((std.mem.eql(u8, name, "eval") or std.mem.eql(u8, name, "exec")) and c.args.len >= 1 and c.args.len <= 3) {
        try emitEval(self, name, c, scope);
        return true;
    }
    // `asm[T](template, name=value, ..., out=, clobbers=)`: inline assembly
    // (volatile). Inputs are `[name] "r" (value)` or, with a tuple, the
    // constraint given; the output goes in `%[ret]`.
    if (std.mem.eql(u8, name, "__zy_ll_asm") and c.args.len >= 2 and c.args[0].kind == .string_literal) {
        if (c.args[1].kind != .string_literal) {
            try self.ws("@compileError(\"asm(): the template has to be a string literal\")");
            return true;
        }
        const tt = c.args[0].data.string_literal.value;
        const has_out = !std.mem.eql(u8, tt, "None");
        // (Early clobber: the result never shares a register with an input,
        // so a template of several instructions may write it first.)
        var out_c: []const u8 = "=&r";
        var clobbers: []const u8 = "";
        for (c.kwargs) |kw| {
            if (std.mem.eql(u8, kw.name, "out") and kw.value.kind == .string_literal) out_c = kw.value.data.string_literal.value;
            if (std.mem.eql(u8, kw.name, "clobbers") and kw.value.kind == .string_literal) clobbers = kw.value.data.string_literal.value;
        }
        var tn: []const u8 = "void";
        if (has_out) {
            const t = (try types.parseAnnotation(self.store, tt)) orelse return CodegenError.UnresolvedType;
            const nt = if (t.kind == .int and t.int.boxed) try self.store.mkNativeInt(64, true) else t;
            tn = try types.zigTypeName(self.arena, nt);
            try self.ws("__zy_ll_py(");
        }
        try self.ws("asm volatile (\"");
        // (The literal keeps its escapes as written; Zig reads them alike.)
        try self.ws(c.args[1].data.string_literal.value);
        try self.ws("\"\n        : ");
        if (has_out) try self.w("[ret] \"{s}\" (-> {s}),", .{ out_c, tn });
        try self.ws("\n        : ");
        for (c.kwargs) |kw| {
            if (std.mem.eql(u8, kw.name, "out") or std.mem.eql(u8, kw.name, "clobbers")) continue;
            var con: []const u8 = "r";
            var val = kw.value;
            if (kw.value.kind == .tuple and kw.value.data.tuple.elements.len == 2 and kw.value.data.tuple.elements[0].kind == .string_literal) {
                con = kw.value.data.tuple.elements[0].data.string_literal.value;
                val = kw.value.data.tuple.elements[1];
            }
            try self.w("[{s}] \"{s}\" (__zy_ll_asm_in(", .{ kw.name, con });
            try self.emitExpr(val, scope);
            try self.ws(")),");
        }
        try self.ws("\n        : .{ ");
        var it = std.mem.tokenizeAny(u8, clobbers, ", ");
        while (it.next()) |cl| try self.w(".{s} = true, ", .{cl});
        try self.ws("})");
        if (has_out) try self.ws(")");
        return true;
    }
    // `wrap(T, v)`: the low bits of v as T (C's truncating conversion).
    if (std.mem.eql(u8, name, "__zy_ll_wrap") and c.args.len == 2 and c.args[0].kind == .string_literal) {
        const t0 = (try types.parseAnnotation(self.store, c.args[0].data.string_literal.value)) orelse return CodegenError.UnresolvedType;
        const t = if (t0.kind == .int and t0.int.boxed) try self.store.mkNativeInt(64, true) else t0;
        const tn = try types.zigTypeName(self.arena, t);
        if (t.kind == .int and t.int.bits <= 128) return emitWrapped(self, tn, c.args[1], scope) catch |e| return e;
        try self.w("__zy_ll_to({s}, ", .{tn});
        try self.emitExpr(c.args[1], scope);
        try self.ws(")");
        return true;
    }
    // SIMD vectors (`zython.lowlevel.Vec`).
    if ((std.mem.eql(u8, name, "__zy_ll_vec") and c.args.len == 2 or
        std.mem.eql(u8, name, "__zy_ll_vecload") and (c.args.len == 2 or c.args.len == 3)) and c.args[0].kind == .string_literal)
    {
        const vt = (try types.parseAnnotation(self.store, try std.fmt.allocPrint(self.arena, "Vec[{s}]", .{c.args[0].data.string_literal.value}))) orelse return CodegenError.UnresolvedType;
        const fn_name = if (std.mem.eql(u8, name, "__zy_ll_vec"))
            "__zy_vec_new"
        else if (c.args.len == 3)
            "__zy_vec_load_at"
        else
            "__zy_vec_load";
        try self.w("{s}({s}, ", .{ fn_name, try types.zigTypeName(self.arena, vt) });
        try self.emitExpr(c.args[1], scope);
        if (c.args.len == 3) {
            try self.ws(", ");
            try self.emitExpr(c.args[2], scope);
        }
        try self.ws(")");
        return true;
    }
    if (std.mem.eql(u8, name, "__zy_zython_lowlevel_select") and c.args.len == 3) {
        try self.ws("__zy_vec_select(");
        for (c.args, 0..) |a, i| {
            if (i > 0) try self.ws(", ");
            try self.emitExpr(a, scope);
        }
        try self.ws(")");
        return true;
    }
    if (std.mem.eql(u8, name, "breakpoint") and c.args.len == 0) {
        try self.ws("__zy_breakpoint()");
        return true;
    }
    // `help(f)` of a function of the program: its signature and docstring,
    // as pydoc writes them.
    if (std.mem.eql(u8, name, "help") and c.args.len == 1 and c.args[0].kind == .identifier) {
        if (self.m.funcs.get(c.args[0].data.identifier.name)) |def| {
            const fd = def.data.function_def;
            var t = std.ArrayList(u8).empty;
            const dn = ast.displayName(fd.name);
            try t.print(self.arena, "Help on function {s} in module __main__:\n\n{s}(", .{ dn, dn });
            for (fd.params, 0..) |p, i| {
                if (i > 0) try t.appendSlice(self.arena, ", ");
                if (p.is_vararg) try t.append(self.arena, '*');
                if (p.is_kwarg) try t.appendSlice(self.arena, "**");
                try t.appendSlice(self.arena, p.name);
                if (p.default) |d| switch (d.kind) {
                    .int_literal => try t.print(self.arena, "={s}", .{d.data.int_literal.text}),
                    .float_literal => try t.print(self.arena, "={s}", .{d.data.float_literal.text}),
                    .none_literal => try t.appendSlice(self.arena, "=None"),
                    .bool_literal => try t.appendSlice(self.arena, if (d.data.bool_literal.value) "=True" else "=False"),
                    .string_literal => try t.print(self.arena, "='{s}'", .{d.data.string_literal.value}),
                    else => try t.appendSlice(self.arena, "=..."),
                };
            }
            try t.appendSlice(self.arena, ")\n");
            if (fd.body.len > 0 and fd.body[0].kind == .expr_stmt and fd.body[0].data.expr_stmt.expr.kind == .string_literal) {
                var it = std.mem.splitScalar(u8, std.mem.trim(u8, fd.body[0].data.expr_stmt.expr.data.string_literal.value, " \n"), '\n');
                while (it.next()) |ln| try t.print(self.arena, "    {s}\n", .{std.mem.trim(u8, ln, " ")});
            }
            try t.appendSlice(self.arena, "\n");
            try self.ws("__zy_write_stdout(");
            try self.emitStringLiteral(t.items);
            try self.ws(")");
            return true;
        }
    }
    // A GPU kernel launch (desugar `gpuKernels`).
    if (std.mem.eql(u8, name, "__zy_gpu_launch")) {
        try @import("gpu_launch.zig").emitLaunch(self, c, scope);
        return true;
    }
    // `bare.irq.address(handler)`: its entry (codegen `emitIrqStubs`).
    if (std.mem.eql(u8, name, "__zy_bare_irq_address") and c.args.len == 1 and c.args[0].kind == .identifier) {
        try self.w("ZyInt.fromWord(__zy_irq_addr_{s}())", .{ast.displayName(c.args[0].data.identifier.name)});
        return true;
    }
    // `addr(x)`: the address of the variable or field `x`.
    if (std.mem.eql(u8, name, "__zy_zython_lowlevel_addr") and c.args.len == 1) {
        const et = (if (c.args[0].kind == .identifier) scope.lookup(c.args[0].data.identifier.name) else null) orelse
            self.typeOf(c.args[0]) orelse return CodegenError.UnresolvedType;
        try self.w("ZyPtr({s}){{ .p = @ptrCast(@constCast(&", .{try types.zigTypeName(self.arena, et)});
        try self.emitExpr(c.args[0], scope);
        try self.ws(")) }");
        return true;
    }
    // `zython.lowlevel` (desugar `lowlevelCalls`): the type comes as text.
    if ((std.mem.eql(u8, name, "__zy_ll_new") or std.mem.eql(u8, name, "__zy_ll_at") or std.mem.eql(u8, name, "__zy_ll_stack") or std.mem.eql(u8, name, "__zy_ll_static") or std.mem.eql(u8, name, "__zy_ll_sizeof") or std.mem.eql(u8, name, "__zy_ll_offsetof")) and
        c.args.len >= 1 and c.args[0].kind == .string_literal)
    {
        const text = c.args[0].data.string_literal.value;
        if (std.mem.eql(u8, name, "__zy_ll_sizeof") or std.mem.eql(u8, name, "__zy_ll_offsetof")) {
            const t0 = (try types.parseAnnotation(self.store, text)) orelse return CodegenError.UnresolvedType;
            const t = if (t0.kind == .int and t0.int.boxed) try self.store.mkNativeInt(64, true) else t0;
            var tn = try types.zigTypeName(self.arena, t);
            // A class: its struct, not a reference to one.
            if (tn.len > 0 and tn[0] == '*') tn = tn[1..];
            if (std.mem.eql(u8, name, "__zy_ll_offsetof")) {
                if (c.args.len != 2 or c.args[1].kind != .string_literal) {
                    try self.ws("@compileError(\"offsetof(C, \\\"field\\\"): the field is a string literal\")");
                    return true;
                }
                try self.w("ZyInt.fromI64(@offsetOf({s}, \"{s}\"))", .{ tn, c.args[1].data.string_literal.value });
                return true;
            }
            try self.w("ZyInt.fromI64(@sizeOf({s}))", .{tn});
            return true;
        }
        const pt = (try types.parseAnnotation(self.store, try std.fmt.allocPrint(self.arena, "Ptr[{s}]", .{text}))) orelse return CodegenError.UnresolvedType;
        const tn = try types.zigTypeName(self.arena, pt);
        // `Ptr[T].static(N)`: N zeroed elements in the program's data,
        // valid for as long as it runs, aligned to 16 bytes (as much as any
        // scalar or SIMD lane needs; a fixed alignment, not wherever the
        // linker happens to put it).
        if (std.mem.eql(u8, name, "__zy_ll_static")) {
            if (c.args.len != 2 or c.args[1].kind != .int_literal) {
                try self.ws("@compileError(\"Ptr[T].static(N): N has to be a number\")");
                return true;
            }
            const k = self.tmp_counter;
            self.tmp_counter += 1;
            const et = try types.zigTypeName(self.arena, pt.elem.?);
            const en = if (et.len > 0 and et[0] == '*') et[1..] else et;
            try self.dflt_decls.print(self.arena, "var __zy_static{d}: [{d}]{s} align(16) = std.mem.zeroes([{d}]{s});\n", .{ k, c.args[1].data.int_literal.value, en, c.args[1].data.int_literal.value, en });
            try self.w("{s}{{ .p = &__zy_static{d} }}", .{ tn, k });
            return true;
        }
        if (std.mem.eql(u8, name, "__zy_ll_stack")) {
            const buf = self.ll_stack_buf orelse {
                try self.ws("@compileError(\"Ptr[T].stack(N) goes in an assignment `name = Ptr[T].stack(N)` with N a number\")");
                return true;
            };
            self.ll_stack_buf = null;
            try self.w("{s}{{ .p = &{s} }}", .{ tn, buf });
            return true;
        }
        if (std.mem.eql(u8, name, "__zy_ll_at")) {
            try self.w("{s}.at(", .{tn});
            if (c.args.len > 1) try self.emitExpr(c.args[1], scope) else try self.ws("0");
            try self.ws(")");
            return true;
        }
        try self.w("{s}.new(.{{", .{tn});
        for (c.args[1..], 0..) |a, i| {
            if (i > 0) try self.ws(", ");
            try self.emitExpr(a, scope);
        }
        try self.ws("})");
        return true;
    }
    if (std.mem.eql(u8, name, "__zy_compile") and (c.args.len == 2 or c.args.len == 3)) {
        const wrap = try exceptions.wrapFor(self, "SyntaxError");
        if (wrap) |wr| try self.ws(wr.prefix);
        try self.w("__zy_compile{s}(__zy_str(", .{if (wrap != null) "_try" else ""});
        try self.emitExpr(c.args[0], scope);
        try self.ws("), __zy_str(");
        try self.emitExpr(c.args[1], scope);
        try self.ws("), ");
        if (c.args.len == 3) {
            try self.ws("__zy_i64(");
            try self.emitExpr(c.args[2], scope);
            try self.ws(")");
        } else try self.ws("0");
        try self.ws(")");
        if (wrap) |wr| try self.ws(wr.suffix);
        return true;
    }
    if (std.mem.eql(u8, name, "globals") and c.args.len == 0) {
        // (One dict, alive: what the program stores in it stays.)
        try self.ws("__zy_globals_live(");
        try emitGlobals(self, c, scope, true);
        try self.ws(")");
        return true;
    }
    if (std.mem.eql(u8, name, "locals") and c.args.len == 0) {
        // A nivel de módulo, `locals()` es `globals()`.
        if (self.spmd_fn_body == null) {
            try self.ws("__zy_globals_live(");
            try emitGlobals(self, c, scope, true);
            try self.ws(")");
        } else try emitLocals(self, c, scope);
        return true;
    }
    return false;
}

/// `eval(código[, globales[, locales]])` / `exec(...)` (rt_eval.zig). Sin
/// diccionarios, los de `globals()` y `locals()` en este punto (una foto,
/// como `locals()` en una función de CPython).
fn emitEval(self: *Codegen, name: []const u8, c: ast.Call, scope: *Scope) CodegenError!void {
    const wrap = try exceptions.wrapFor(self, exceptions.evalExc(self));
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    const is_eval = std.mem.eql(u8, name, "eval");
    // Un bloque: los diccionarios se preparan antes de la llamada. Dentro de
    // `@as(...)`: como sentencia, un bloque con etiqueta suelto no vale.
    try self.w("@as({s}, __ev{d}: {{ const __g{d} = __ze_dict(", .{ if (is_eval) "ZyAny" else "void", n, n });
    if (c.args.len >= 2) try self.emitExpr(c.args[1], scope) else try emitGlobals(self, c, scope, false);
    try self.w("); const __l{d} = ", .{n});
    if (c.args.len >= 3) {
        try self.ws("__ze_dict(");
        try self.emitExpr(c.args[2], scope);
        try self.ws(")");
    } else if (c.args.len == 2 or self.spmd_fn_body == null) {
        try self.w("__g{d}", .{n});
    } else {
        try self.ws("__ze_dict(");
        try emitLocals(self, c, scope);
        try self.ws(")");
    }
    try self.w("; const __r{d} = ", .{n});
    if (wrap) |wr| try self.ws(wr.prefix);
    try self.w("__zy_{s}{s}(", .{ name, if (wrap != null) "_try" else "" });
    try self.emitExpr(c.args[0], scope);
    try self.w(", __g{d}, __l{d})", .{ n, n });
    if (wrap) |wr| try self.ws(wr.suffix);
    try self.ws("; ");
    // Sin diccionario, en el módulo: los nombres que `exec` dio quedan en él,
    // y las variables del módulo que cambió (`exec("y += 1")`) toman su valor.
    if (c.args.len < 2 and self.spmd_fn_body == null and !is_eval) {
        try self.w("__zy_xglobals_merge(__g{d}.*); ", .{n});
        if (self.top_body) |top| {
            var names = std.ArrayList([]const u8).empty;
            try assignedNamesIn(self.arena, top, c.callee.line, c.callee.file, &names);
            for (names.items) |nm| {
                const t = scope.lookup(nm) orelse continue;
                if (!boxable(t)) continue;
                switch (t.kind) {
                    .int, .float, .bool, .string, .dynamic => {},
                    else => continue,
                }
                const id = try identNode(self, nm, t);
                try self.w("if (__g{d}.get(\"{s}\")) |__xv| {{ ", .{ n, ast.displayName(nm) });
                try self.emitExpr(id, scope);
                try self.ws(" = __zy_conv_as(@TypeOf(");
                try self.emitExpr(id, scope);
                try self.ws("), __xv); } ");
            }
        }
    }
    // Los diccionarios del programa que se pasaron: lo que `exec` cambió.
    for (c.args[1..], 0..) |d, i| {
        try self.ws("__ze_back(");
        try self.emitExpr(d, scope);
        try self.w(", __{s}{d}); ", .{ if (i == 0) "g" else "l", n });
    }
    try self.w("break :__ev{d} __r{d}; }})", .{ n, n });
}

/// `sym_try(args)` con su envoltura si un `except` puede capturar el
/// `AttributeError`; si no, la forma que aborta con la traza.
fn emitRaising(self: *Codegen, sym: []const u8, c: ast.Call, scope: *Scope) CodegenError!void {
    const wrap = try exceptions.wrapFor(self, "AttributeError");
    if (wrap) |wr| try self.ws(wr.prefix);
    try self.w("{s}{s}(", .{ sym, if (wrap != null) "_try" else "" });
    for (c.args, 0..) |a, i| {
        if (i > 0) try self.ws(", ");
        try self.emitExpr(a, scope);
    }
    try self.ws(")");
    if (wrap) |wr| try self.ws(wr.suffix);
}

/// `vars(obj)` y `obj.__dict__`.
pub fn emitVars(self: *Codegen, obj: *Node, scope: *Scope) CodegenError!void {
    // (The object's own dict: a view of its attributes, mono typed it
    // dynamic.)
    try self.ws("__zy_objdict(");
    try self.emitExpr(obj, scope);
    try self.ws(")");
}

/// ¿Se puede meter en un valor dinámico una variable de este tipo?
fn boxable(t: *const types.Type) bool {
    return switch (t.kind) {
        .func, .closure, .generator, .unknown, .void, .none => false,
        .instance => !t.is_class_ref,
        else => true,
    };
}

/// Añade `.{ "nombre", valor }` al diccionario que se emite.
fn emitPair(self: *Codegen, py_name: []const u8, zig_expr_node: *Node, scope: *Scope) CodegenError!void {
    try self.w(".{{ \"{s}\", ", .{py_name});
    try self.emitExpr(zig_expr_node, scope);
    try self.ws(" }, ");
}

fn identNode(self: *Codegen, name: []const u8, t: *types.Type) CodegenError!*Node {
    const n = try self.arena.create(Node);
    n.* = .{ .kind = .identifier, .line = 0, .col = 0, .data = .{ .identifier = .{ .name = name } } };
    n.type_id = t.store_index;
    return n;
}

/// Los nombres que asigna un bloque, en orden de aparición (sin entrar en
/// funciones ni clases), hasta la línea `before` (0: todos).
var g_stop: ?*Node = null;

fn containsNode(n: *Node, target: *Node) bool {
    const C = struct {
        t: *Node,
        found: bool = false,
        fn go(c: *@This(), x: *Node) void {
            if (c.found) return;
            if (x == c.t) {
                c.found = true;
                return;
            }
            ast.forEachChild(x, c, @This().go);
        }
    };
    var c = C{ .t = target };
    C.go(&c, n);
    return c.found;
}

fn assignedNames(a: std.mem.Allocator, body: []const *Node, before: usize, out: *std.ArrayList([]const u8)) error{OutOfMemory}!void {
    return assignedNamesIn(a, body, before, null, out);
}

/// Only the statements of `file` (the module whose `globals()` it is: the
/// linked program holds every module's).
fn assignedNamesIn(a: std.mem.Allocator, body: []const *Node, before: usize, file: ?u16, out: *std.ArrayList([]const u8)) error{OutOfMemory}!void {
    for (body) |s| {
        if (file) |f| if (s.file != f) continue;
        // The statement `globals()` is part of (`tok_name = {... globals()
        // ...}`) has not bound its name yet.
        if (g_stop) |stop| if (containsNode(s, stop)) continue;
        if (before != 0 and s.line >= before) {
            if (file != null) continue;
            return;
        }
        switch (s.kind) {
            .assign => if (s.data.assign.target_node == null) try addName(a, out, s.data.assign.target),
            .aug_assign => if (s.data.aug_assign.target_node == null) try addName(a, out, s.data.aug_assign.target),
            .tuple_unpack => for (s.data.tuple_unpack.targets) |t| try addName(a, out, t),
            .function_def => try addName(a, out, s.data.function_def.name),
            .class_def => try addName(a, out, s.data.class_def.name),
            .for_stmt => {
                try addName(a, out, s.data.for_stmt.var_name);
                try assignedNamesIn(a, s.data.for_stmt.body, before, null, out);
            },
            .while_stmt => try assignedNamesIn(a, s.data.while_stmt.body, before, null, out),
            .if_stmt => {
                try assignedNamesIn(a, s.data.if_stmt.then_body, before, null, out);
                if (s.data.if_stmt.else_body) |eb| try assignedNamesIn(a, eb, before, null, out);
            },
            .with_stmt => try assignedNamesIn(a, s.data.with_stmt.body, before, null, out),
            .try_stmt => try assignedNamesIn(a, s.data.try_stmt.body, before, null, out),
            // `del k` takes the name out of the module's namespace.
            .del_stmt => {
                const t = s.data.del_stmt.target;
                const tgts: []const *Node = if (t.kind == .tuple) t.data.tuple.elements else &.{t};
                for (tgts) |x| if (x.kind == .identifier) {
                    for (out.items, 0..) |y, i| if (std.mem.eql(u8, y, x.data.identifier.name)) {
                        _ = out.orderedRemove(i);
                        break;
                    };
                };
            },
            else => {},
        }
    }
}

fn addName(a: std.mem.Allocator, out: *std.ArrayList([]const u8), n: []const u8) !void {
    if (n.len == 0 or std.mem.startsWith(u8, n, "__")) return;
    for (out.items) |x| if (std.mem.eql(u8, x, n)) return;
    try out.append(a, n);
}

/// `globals()`: las variables de módulo con valor. Desde una función, solo
/// las que viven como globales de Zig (las que usa alguna función).
fn emitGlobals(self: *Codegen, c: ast.Call, scope: *Scope, with_defs: bool) CodegenError!void {
    const top = self.top_body orelse {
        try self.ws("ZyDict([]const u8, ZyAny).init()");
        return;
    };
    var names = std.ArrayList([]const u8).empty;
    // En el propio módulo, lo asignado hasta esta línea; desde una función
    // (que corre después), todo.
    g_stop = c.callee;
    defer g_stop = null;
    try assignedNamesIn(self.arena, top, if (self.spmd_fn_body == null) c.callee.line else 0, c.callee.file, &names);
    try self.ws("__zy_namedict(.{ ");
    for (names.items) |nm| {
        // Las funciones y clases del módulo: un valor que se imprime como
        // `<function f ...>` / `<class 'C'>` (no se pueden llamar desde aquí).
        var def_kind: ?u8 = null;
        for (top) |ts| switch (ts.kind) {
            .function_def => if (std.mem.eql(u8, ts.data.function_def.name, nm)) {
                def_kind = 0;
            },
            .class_def => if (std.mem.eql(u8, ts.data.class_def.name, nm)) {
                def_kind = 1;
            },
            else => {},
        };
        if (def_kind) |k| {
            // `eval`/`exec` resuelven las funciones por su tabla: un nombre
            // en el diccionario las taparía.
            if (!with_defs) continue;
            try self.w(".{{ \"{s}\", __ZyNameRef{{ .name = \"{s}\", .kind = {d} }} }}, ", .{ ast.displayName(nm), ast.displayName(nm), k });
            continue;
        }
        const t: *types.Type = blk: {
            if (self.spmd_fn_body == null) {
                if (scope.lookup(nm)) |tt| break :blk tt;
            }
            if (self.module_scope) |ms| if (ms.lookup(nm)) |tt| break :blk tt;
            // (From a function emitted before the module's code: a global
            // of Zig, of the variable's own type.)
            if (self.zig_globals) |zg| if (zg.contains(nm)) if (self.m.moduleVarHint(nm)) |tt| break :blk tt;
            break :blk null;
        } orelse continue;
        if (!boxable(t)) continue;
        try emitPair(self, ast.displayName(nm), try identNode(self, nm, t), scope);
    }
    try self.ws("})");
}

/// `locals()`: los parámetros y las variables ya asignadas antes de esta
/// línea, en ese orden.
fn emitLocals(self: *Codegen, c: ast.Call, scope: *Scope) CodegenError!void {
    var names = std.ArrayList([]const u8).empty;
    for (self.cur_params) |p| try addName(self.arena, &names, p.name);
    try assignedNames(self.arena, self.cur_body, c.callee.line, &names);
    try self.ws("__zy_namedict(.{ ");
    for (names.items) |nm| {
        const t = scope.lookup(nm) orelse continue;
        if (!boxable(t)) continue;
        try emitPair(self, nm, try identNode(self, nm, t), scope);
    }
    try self.ws("})");
}

/// ¿Tiene la clase (o una base) una variable de clase con ese nombre?
fn classHasAttr(self: *Codegen, class_name: []const u8, attr: []const u8) bool {
    var cur: ?[]const u8 = class_name;
    while (cur) |cn| {
        const node = self.m.classes.get(cn) orelse return false;
        for (node.data.class_def.class_attrs) |a| {
            if (a.kind == .assign and a.data.assign.target_node == null and !a.data.assign.bare_annot and std.mem.eql(u8, a.data.assign.target, attr)) return true;
        }
        cur = node.data.class_def.base;
    }
    return false;
}


/// `wrap(T, e)` with T a machine integer: `e` computed modulo 2**bits. Taking
/// the low bits commutes with `+ - * << & | ^ ~` and negation, so an
/// operation of those is done in T itself, wrapping, on its operands' low
/// bits: the same result as the exact one then wrapped, with no Python int
/// in between (C's unsigned arithmetic, `1ULL << c`). Anything else (`//`,
/// `>>`, a call...) is computed exactly first.
fn emitWrapped(self: *Codegen, tn: []const u8, n: *Node, scope: *Scope) CodegenError!bool {
    const intish = struct {
        fn f(cg: *Codegen, x: *Node) bool {
            const t = cg.typeOf(x) orelse return x.kind == .int_literal;
            return t.kind == .int or t.kind == .bool;
        }
    }.f;
    switch (n.kind) {
        .binary_op => {
            const b = n.data.binary_op;
            if (intish(self, b.left) and intish(self, b.right)) {
                const op: ?[]const u8 = switch (b.op) {
                    .add => "+%",
                    .sub => "-%",
                    .mul => "*%",
                    .bit_and => "&",
                    .bit_or => "|",
                    .bit_xor => "^",
                    else => null,
                };
                if (op) |o| {
                    try self.ws("(");
                    _ = try emitWrapped(self, tn, b.left, scope);
                    try self.w(" {s} ", .{o});
                    _ = try emitWrapped(self, tn, b.right, scope);
                    try self.ws(")");
                    return true;
                }
                if (b.op == .bit_lshift) {
                    try self.w("__zy_shl_wrap({s}, ", .{tn});
                    _ = try emitWrapped(self, tn, b.left, scope);
                    try self.ws(", ");
                    try self.emitExpr(b.right, scope);
                    try self.ws(")");
                    return true;
                }
            }
        },
        .unary_op => {
            const u = n.data.unary_op;
            if (intish(self, u.operand)) switch (u.op) {
                .neg => {
                    try self.w("(@as({s}, 0) -% ", .{tn});
                    _ = try emitWrapped(self, tn, u.operand, scope);
                    try self.ws(")");
                    return true;
                },
                .bit_not => {
                    try self.ws("(~");
                    _ = try emitWrapped(self, tn, u.operand, scope);
                    try self.ws(")");
                    return true;
                },
                .pos => return emitWrapped(self, tn, u.operand, scope),
                else => {},
            };
        },
        // A literal: its low bits, a constant of T.
        .int_literal => {
            try self.w("@as({s}, @truncate({s}))", .{ tn, n.data.int_literal.text });
            return true;
        },
        else => {},
    }
    try self.w("__zy_ll_to({s}, ", .{tn});
    if (!try @import("expr.zig").emitPtrIntRaw(self, n, scope)) try self.emitExpr(n, scope);
    try self.ws(")");
    return true;
}
