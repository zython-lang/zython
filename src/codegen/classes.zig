// Class-definition emission: the Zig struct for each class (fields, inherited
// attributes) and class methods lowered to free functions taking `self`.
// Extracted from codegen/mod.zig as part of the Fase 0 (0.2) reorganization.
// Free functions over `*Codegen`; the struct in mod.zig keeps thin delegating
// methods for the entry points it calls (`emitClassStruct`, `emitMethod`).
// Statement-body emission is delegated to `stmts.emitBlock`; analysis/format
// helpers that stay on the struct go through `self.` (e.g. `self.retTypeName`,
// `self.blockUsesName`).
const std = @import("std");
const static_none = @import("../static_none.zig");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const mono = @import("../mono.zig");
const mono_classes = @import("../mono/classes.zig");

const Node = ast.Node;
const Type = types.Type;
const codegen = @import("mod.zig");
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Scope = @import("scope.zig").Scope;
const stmts = @import("stmt.zig");
const exceptions = @import("exceptions.zig");

/// Emit a Zig struct for a class, including inherited fields. Methods are
/// emitted separately as free functions.
pub fn hasMsgField(self: *Codegen, class_name: []const u8) bool {
    const fm = self.m.class_fields.get(class_name) orelse return false;
    return fm.get("__zy_msg") != null;
}

/// ¿Declara esta clase layout de C? Se marca con el docstring `"clayout"`,
/// igual que un símbolo externo, y por la misma razón: el `.zy` tiene que
/// seguir siendo un programa Python válido.
///
/// Un `extern struct` de Zig tiene los offsets que espera una biblioteca de C;
/// el struct normal los ordena como el compilador quiera. Solo importa cuando
/// la estructura cruza la frontera.
pub fn isCLayout(self: *Codegen, class_name: []const u8) bool {
    const cnode = self.m.classes.get(class_name) orelse return false;
    if (cnode.data.class_def.bare_layout == 1) return true;
    // El docstring de la clase: la primera sentencia de su cuerpo, que el
    // parser deja como una asignación a nivel de clase o como un método. Se
    // busca en los atributos de clase, que es donde cae un literal suelto.
    for (cnode.data.class_def.class_attrs) |a| {
        if (a.kind != .expr_stmt) continue;
        const e = a.data.expr_stmt.expr;
        if (e.kind != .string_literal) continue;
        return std.mem.eql(u8, std.mem.trim(u8, e.data.string_literal.value, " \t"), "clayout");
    }
    return false;
}

/// The specialization of the comparison `dunder` of the class with another
/// object of the class (one also compared with an int, or with a value of
/// any type, has other ones): what the runtime's sorting and equality call.
fn sameClassSpec(self: *Codegen, class_name: []const u8, dunder: []const u8) ?[]const u8 {
    for (self.m.methods.items) |mi| {
        if (!std.mem.eql(u8, mi.class_name, class_name) or !std.mem.eql(u8, mi.method_name, dunder) or mi.params.len != 2) continue;
        const pt = mi.params[1].ty;
        if (pt.kind == .instance and std.mem.eql(u8, pt.class_name, class_name)) return mi.mangled_name;
    }
    return null;
}

/// A specialization of the class's own `dunder(self, other, ...)` (of any
/// operand type), null if none.
fn anyDunderSpec(self: *Codegen, class_name: []const u8, dunder: []const u8) ?[]const u8 {
    for (self.m.methods.items) |mi| {
        if (!std.mem.eql(u8, mi.class_name, class_name) or !std.mem.eql(u8, mi.method_name, dunder) or mi.params.len < 2) continue;
        if (std.mem.indexOf(u8, mi.mangled_name, "__super_") != null) continue;
        return mi.mangled_name;
    }
    return null;
}

/// `__zy_binop_p(self, other, op)` / `__zy_rbinop_p`: the class's arithmetic
/// dunders for an object held as a dynamic value (`a + 1` with `a` known
/// only at run time). Each specialization whose operand type fits is tried.
fn emitBinopBridge(self: *Codegen, class_name: []const u8) CodegenError!void {
    // (A base with subclasses too: its own objects take its methods, each
    // subclass's its own, by the object's class.)
    if (!self.m.constructed.contains(class_name) and !self.m.class_fields.contains(class_name)) return;
    const ops = [_]struct { op: u8, fwd: []const u8, rev: []const u8 }{
        .{ .op = '+', .fwd = "__add__", .rev = "__radd__" },     .{ .op = '-', .fwd = "__sub__", .rev = "__rsub__" },
        .{ .op = '*', .fwd = "__mul__", .rev = "__rmul__" },     .{ .op = '/', .fwd = "__truediv__", .rev = "__rtruediv__" },
        .{ .op = 'f', .fwd = "__floordiv__", .rev = "__rfloordiv__" }, .{ .op = 'm', .fwd = "__mod__", .rev = "__rmod__" },
        .{ .op = 'p', .fwd = "__pow__", .rev = "__rpow__" },     .{ .op = '&', .fwd = "__and__", .rev = "__rand__" },
        .{ .op = '|', .fwd = "__or__", .rev = "__ror__" },       .{ .op = '^', .fwd = "__xor__", .rev = "__rxor__" },
        .{ .op = '<', .fwd = "__lshift__", .rev = "__rlshift__" }, .{ .op = '>', .fwd = "__rshift__", .rev = "__rrshift__" },
        .{ .op = '@', .fwd = "__matmul__", .rev = "__rmatmul__" },
        .{ .op = 'c', .fwd = "__contains__", .rev = "" },
        .{ .op = 'e', .fwd = "__eq__", .rev = "" },
        .{ .op = 'n', .fwd = "__ne__", .rev = "" },
        .{ .op = 'l', .fwd = "__lt__", .rev = "" },
        .{ .op = 'L', .fwd = "__le__", .rev = "" },
        .{ .op = 'g', .fwd = "__gt__", .rev = "" },
        .{ .op = 'G', .fwd = "__ge__", .rev = "" },
    };
    for ([_]bool{ false, true }) |rev| {
        var any = false;
        for (ops) |o| {
            const dn = if (rev) o.rev else o.fwd;
            if (dn.len > 0 and self.m.isClassAttrMutated(class_name, dn)) {
                if (!any) {
                    try self.writeIndent();
                    try self.w("pub fn __zy_{s}binop_p(self: *@This(), other: ZyAny, op: u8) __zy_RErr!?ZyAny {{\n", .{if (rev) "r" else ""});
                    any = true;
                }
                try self.writeIndent();
                try self.w("    if (op == '{c}' and __zy_has_cls_ns_override(@This(), \"{s}\")) return try __zy_call_dunder_ns_try(@This(), self, \"{s}\", &.{{other}});\n", .{ o.op, dn, dn });
            }
            for (try self.m.methodSpecsInOrder(class_name, dn)) |mi| {
                if (mi.params.len < 2) continue;
                if (std.mem.indexOf(u8, mi.mangled_name, "__super_") != null) continue;
                // (Parameters after the operand, with defaults: `__add__(self,
                // other, context=None)`.)
                const tail: []const u8 = if (mi.params.len == 2) "" else blk: {
                    const m = self.m.classMethod(class_name, dn) orelse continue;
                    const ps = m.data.function_def.params;
                    if (ps.len != mi.params.len) continue;
                    const all_dflt = for (ps[2..]) |p| {
                        if (p.default == null or p.is_vararg or p.is_kwarg) break false;
                    } else true;
                    if (!all_dflt) continue;
                    // (A specialization whose parameter takes something else
                    // than its default, `context: Context` and `=None`: not
                    // the one a default fills.)
                    const takes_dflt = for (ps[2..], mi.params[2..]) |p, sp| {
                        if (p.default.?.kind == .none_literal and switch (sp.ty.kind) {
                            .optional, .none, .dynamic, .unknown => false,
                            else => true,
                        }) break false;
                    } else true;
                    if (!takes_dflt) continue;
                    break :blk try tailDefaultsFrom(self, class_name, dn, 2, mi.mangled_name);
                };
                // An operand of any type (`anytype`): the dynamic value as is.
                const any_param = mi.params[1].ty.kind == .unknown;
                if (!any_param and !@import("../codegen/mod/program.zig").evalParamOk(mi.params[1].ty)) continue;
                if (!any) {
                    try self.writeIndent();
                    try self.w("pub fn __zy_{s}binop_p(self: *@This(), other: ZyAny, op: u8) __zy_RErr!?ZyAny {{\n", .{if (rev) "r" else ""});
                    any = true;
                }
                try self.writeIndent();
                try self.w("    if (op == '{c}') if (__ze_arg({s}, other)) |__o| return ZyAny.from(try __zy_eu({s}(__ze_self(@TypeOf({s}), @constCast(&self)), __o{s})));\n", .{ o.op, if (any_param) "ZyAny" else try self.paramTypeName(mi.params[1].ty), mi.mangled_name, mi.mangled_name, tail });
            }
            // The operator a class attribute holding a function: bound to the
            // object (`__zy_descr_get`) and called with the other operand.
            if (dn.len > 0 and self.m.classMethod(class_name, dn) == null) attr: {
                const owner = for (self.m.mro(class_name)) |cn| {
                    if (self.m.class_vars.get(cn)) |cvm| if (cvm.contains(dn)) break cn;
                } else break :attr;
                if (!any) {
                    try self.writeIndent();
                    try self.w("pub fn __zy_{s}binop_p(self: *@This(), other: ZyAny, op: u8) __zy_RErr!?ZyAny {{\n", .{if (rev) "r" else ""});
                    any = true;
                }
                try self.writeIndent();
                try self.w("    if (op == '{c}') return try __zy_call_obj_try(__zy_descr_get(ZyAny.from({s}_{s}), ZyAny.from(self), ZyAny.from(@This())), __zy_arg_list(.{{other}}), ZyAny.fromNone());\n", .{ o.op, owner, dn });
            }
        }
        if (any) {
            try self.writeIndent();
            try self.ws("    return null;\n");
            try self.writeIndent();
            try self.ws("}\n");
        }
    }
}

/// `__zy_getitem_p`, `__zy_setitem_p`, `__zy_delitem_p`, `__zy_len_p`: the
/// class's container dunders for an object held as a dynamic value
/// (`x[k]` with `x` known only at run time), through the specializations
/// for dynamic arguments (mono `dynDunder`).
fn emitItemBridge(self: *Codegen, class_name: []const u8) CodegenError!void {
    // (A base with subclasses too: its own objects use its specializations,
    // the ones whose `self` is of this class.)
    if (!self.m.constructed.contains(class_name) and !self.m.class_fields.contains(class_name)) return;
    const Br = struct { dn: []const u8, fname: []const u8, sig: []const u8, nargs: usize };
    const brs = [_]Br{
        .{ .dn = "__getitem__", .fname = "getitem", .sig = "k: ZyAny) __zy_RErr!ZyAny", .nargs = 1 },
        .{ .dn = "__setitem__", .fname = "setitem", .sig = "k: ZyAny, v: ZyAny) __zy_RErr!void", .nargs = 2 },
        .{ .dn = "__delitem__", .fname = "delitem", .sig = "k: ZyAny) __zy_RErr!void", .nargs = 1 },
        .{ .dn = "__len__", .fname = "len", .sig = ") __zy_RErr!i64", .nargs = 0 },
    };
    // `f(args)` with `f` an object of the class held as a dynamic value: the
    // specializations of `__call__` for dynamic arguments, by arity.
    var any_call = false;
    for (self.m.methods.items) |mi| {
        if (!std.mem.eql(u8, mi.class_name, class_name) or !std.mem.eql(u8, mi.method_name, "__call__") or mi.params.len == 0) continue;
        if (std.mem.indexOf(u8, mi.mangled_name, "__super_") != null) continue;
        if (!selfIs(mi, class_name)) continue;
        // (Its arguments of any type, `*args`/`**kw` collections of them:
        // what the table binds them to, `evalParamsOk`.)
        const mnode = self.m.classMethod(class_name, "__call__") orelse continue;
        const fps = mnode.data.function_def.params;
        if (fps.len != mi.params.len) continue;
        var all_dyn = true;
        for (mi.params[1..], fps[1..]) |p, fp| if (p.ty.kind != .dynamic and !fp.is_vararg and !fp.is_kwarg) {
            all_dyn = false;
        };
        if (!all_dyn or !@import("mod/program.zig").evalParamsOk(mi.params[1..], fps[1..])) continue;
        any_call = true;
    }
    // Bound as `obj.__call__(...)` is when it runs: by the same table of
    // methods (`__zy_meth_call`, its defaults included). Also emitted when
    // `__call__` can be installed/mutated dynamically on the class.
    if (any_call or self.m.isClassAttrMutated(class_name, "__call__")) {
        try self.writeIndent();
        try self.ws("pub fn __zy_call_p(self: *@This(), a: []const ZyAny, kw: ZyAny) __zy_RErr!ZyAny {\n");
        try self.writeIndent();
        try self.ws("    if (try __zy_meth_call_kw(ZyAny.from(self), \"__call__\", a, kw)) |r| return r;\n");
        try self.writeIndent();
        try self.w("    return __zy_raise(__ZY_TYPE_ERROR, \"'{s}' object is not callable\");\n", .{Codegen.displayName(class_name)});
        try self.writeIndent();
        try self.ws("}\n");
    }
    inline for (brs) |b| {
        const mut_b = self.m.isClassAttrMutated(class_name, b.dn);
        var found_mi: ?@TypeOf(self.m.methods.items[0]) = null;
        for (self.m.methods.items) |mi| {
            if (!std.mem.eql(u8, mi.class_name, class_name) or !std.mem.eql(u8, mi.method_name, b.dn) or mi.params.len != b.nargs + 1) continue;
            if (std.mem.indexOf(u8, mi.mangled_name, "__super_") != null) continue;
            if (!selfIs(mi, class_name)) continue;
            var all_dyn = true;
            for (mi.params[1..]) |p| if (p.ty.kind != .dynamic) {
                all_dyn = false;
            };
            if (!all_dyn) continue;
            found_mi = mi;
            break;
        }
        if (found_mi != null or mut_b) {
            const call_args: []const u8 = comptime switch (b.nargs) {
                0 => "",
                1 => ", k",
                else => ", k, v",
            };
            try self.writeIndent();
            try self.w("pub fn __zy_{s}_p(self: *@This(){s}{s} {{ ", .{ b.fname, if (b.nargs > 0) ", " else "", b.sig });
            if (mut_b) {
                if (comptime std.mem.eql(u8, b.fname, "getitem")) {
                    try self.w("if (__zy_has_cls_ns_override(@This(), \"__getitem__\")) {{ return (try __zy_call_dunder_ns_try(@This(), self, \"__getitem__\", &.{{k}})) orelse __zy_raise(__ZY_TYPE_ERROR, \"'{s}' object is not subscriptable\"); }} ", .{Codegen.displayName(class_name)});
                } else if (comptime std.mem.eql(u8, b.fname, "setitem")) {
                    try self.w("if (__zy_has_cls_ns_override(@This(), \"__setitem__\")) {{ _ = (try __zy_call_dunder_ns_try(@This(), self, \"__setitem__\", &.{{ k, v }})) orelse return __zy_raise(__ZY_TYPE_ERROR, \"'{s}' object does not support item assignment\"); return; }} ", .{Codegen.displayName(class_name)});
                } else if (comptime std.mem.eql(u8, b.fname, "delitem")) {
                    try self.w("if (__zy_has_cls_ns_override(@This(), \"__delitem__\")) {{ _ = (try __zy_call_dunder_ns_try(@This(), self, \"__delitem__\", &.{{k}})) orelse return __zy_raise(__ZY_TYPE_ERROR, \"'{s}' object does not support item deletion\"); return; }} ", .{Codegen.displayName(class_name)});
                } else if (comptime std.mem.eql(u8, b.fname, "len")) {
                    try self.w("if (__zy_has_cls_ns_override(@This(), \"__len__\")) {{ const __r = (try __zy_call_dunder_ns_try(@This(), self, \"__len__\", &.{{}})) orelse return __zy_raise(__ZY_TYPE_ERROR, \"object of type '{s}' has no len()\"); return (try __zy_len_result_try(__r)).toI64(); }} ", .{Codegen.displayName(class_name)});
                }
            }
            if (found_mi) |mi| {
                const body: []const u8 = comptime if (std.mem.eql(u8, b.fname, "getitem"))
                    "return ZyAny.from(try __zy_eu({s}(__ze_self(@TypeOf({s}), @constCast(&self)){s})));"
                else if (std.mem.eql(u8, b.fname, "len"))
                    "const __r = try __zy_eu({s}(__ze_self(@TypeOf({s}), @constCast(&self)){s})); return (try __zy_len_result_try(__r)).toI64();"
                else
                    "_ = try __zy_eu({s}(__ze_self(@TypeOf({s}), @constCast(&self)){s}));";
                try self.w(body, .{ mi.mangled_name, mi.mangled_name, call_args });
            } else {
                if (comptime std.mem.eql(u8, b.fname, "getitem")) {
                    try self.w("return __zy_raise(__ZY_TYPE_ERROR, \"'{s}' object is not subscriptable\");", .{Codegen.displayName(class_name)});
                } else if (comptime std.mem.eql(u8, b.fname, "setitem")) {
                    try self.w("return __zy_raise(__ZY_TYPE_ERROR, \"'{s}' object does not support item assignment\");", .{Codegen.displayName(class_name)});
                } else if (comptime std.mem.eql(u8, b.fname, "delitem")) {
                    try self.w("return __zy_raise(__ZY_TYPE_ERROR, \"'{s}' object does not support item deletion\");", .{Codegen.displayName(class_name)});
                } else {
                    try self.w("return __zy_raise(__ZY_TYPE_ERROR, \"object of type '{s}' has no len()\");", .{Codegen.displayName(class_name)});
                }
            }
            try self.ws(" }\n");
        }
    }
}

/// Whether the class has the specialization of method `mname` its bridges
/// call, `Class_mname` (a dunder of an abstract class the program never
/// builds may have none, or only others: the one for a receiver of any
/// type, `__zydyn`).
fn hasMethodInst(self: *Codegen, class_name: []const u8, mname: []const u8) bool {
    for (self.m.methods.items) |mi| if (std.mem.eql(u8, mi.class_name, class_name) and std.mem.eql(u8, mi.method_name, mname) and
        mi.mangled_name.len == class_name.len + 1 + mname.len and std.mem.startsWith(u8, mi.mangled_name, class_name) and
        mi.mangled_name[class_name.len] == '_' and std.mem.endsWith(u8, mi.mangled_name, mname)) return true;
    return false;
}

/// Whether a method specialization takes `self` of exactly this class.
fn selfIs(mi: anytype, class_name: []const u8) bool {
    if (mi.params.len == 0) return false;
    const t = mi.params[0].ty;
    return t.kind == .instance and std.mem.eql(u8, t.class_name, class_name);
}

/// Whether another class of the program derives from this one (a base,
/// which the bridges for dynamic access leave to its subclasses).
pub fn hasSubclass(self: *Codegen, class_name: []const u8) bool {
    return self.m.hasSubclasses(class_name);
}

/// `__zy_getprop(self, name)`: the class's properties by name, for an
/// object held as a dynamic value (`n.broadcast_address` on an object whose
/// class is known only at run time).
fn emitGetProp(self: *Codegen, class_name: []const u8) CodegenError!void {
    // Only for classes the program builds objects of (an abstract base's
    // properties may not even type). (A base with subclasses too, `Polygon`
    // of `Rect`: its own objects read the getters whose `self` is of it.)
    if (!self.m.constructed.contains(class_name)) return;
    var any = false;
    for (self.m.methods.items) |mi| {
        if (!mi.is_property or !std.mem.eql(u8, mi.class_name, class_name) or mi.params.len != 1 or !selfIs(mi, class_name)) continue;
        // Only the ones the program reads by name on a dynamic value (any,
        // when it reads attributes by a computed name).
        if (!self.m.dyn_getattr and !self.m.dyn_attr_names.contains(mi.method_name)) continue;
        if (std.mem.indexOf(u8, mi.mangled_name, "__super_") != null) continue;
        if (!any) {
            try self.writeIndent();
            try self.ws("pub fn __zy_getprop(self: *@This(), name: []const u8) ?ZyAny {\n");
            any = true;
        }
        try self.writeIndent();
        try self.w("    if (std.mem.eql(u8, name, \"{s}\")) return ZyAny.from(__zy_noerr({s}(__ze_self(@TypeOf({s}), @constCast(&self)))));\n", .{ mi.method_name, mi.mangled_name, mi.mangled_name });
    }
    if (!any) return;
    try self.writeIndent();
    try self.ws("    return null;\n");
    try self.writeIndent();
    try self.ws("}\n");
    // The same, a getter's exception the read's (`__zy_getattr_try`).
    var any_raises = false;
    for (self.m.methods.items) |mi| {
        if (!mi.is_property or !std.mem.eql(u8, mi.class_name, class_name) or mi.params.len != 1 or !selfIs(mi, class_name)) continue;
        if (!self.m.dyn_getattr and !self.m.dyn_attr_names.contains(mi.method_name)) continue;
        if (std.mem.indexOf(u8, mi.mangled_name, "__super_") != null) continue;
        if (!@import("exceptions.zig").methodRaises(self, mi.mangled_name)) continue;
        if (!any_raises) {
            try self.writeIndent();
            try self.ws("pub fn __zy_getprop_try(self: *@This(), name: []const u8) __zy_RErr!?ZyAny {\n");
            any_raises = true;
        }
        try self.writeIndent();
        try self.w("    if (std.mem.eql(u8, name, \"{s}\")) return ZyAny.from(try __zy_eu({s}(__ze_self(@TypeOf({s}), @constCast(&self)))));\n", .{ mi.method_name, mi.mangled_name, mi.mangled_name });
    }
    if (!any_raises) return;
    try self.writeIndent();
    try self.ws("    return null;\n");
    try self.writeIndent();
    try self.ws("}\n");
}

/// `__zy_setprop_try(self, name, v)` / `__zy_delprop_try(self, name)`: the
/// setter (of a value of any type) and the deleter of its properties by
/// name, for `setattr`/`delattr` by a name known when the program runs (a
/// descriptor's `__set__`/`__delete__`, desugar `descriptors`): true when
/// `name` is one; what they raise is the store's.
fn emitSetDelProp(self: *Codegen, class_name: []const u8) CodegenError!void {
    // (Zython Core's runtime has no dynamic values nor stores by name.)
    if (codegen.core_mode) return;
    for ([_]bool{ true, false }) |setter| {
        var any = false;
        var seen = std.StringHashMap(void).init(self.arena);
        for (self.m.methods.items) |mi| {
            if (!std.mem.eql(u8, mi.class_name, class_name) or !selfIs(mi, class_name)) continue;
            if (setter and !(mi.is_setter and mi.params.len == 2 and mi.params[1].ty.kind == .dynamic)) continue;
            if (!setter and !(mi.is_deleter and mi.params.len == 1)) continue;
            if (seen.contains(mi.method_name)) continue;
            try seen.put(mi.method_name, {});
            if (!any) {
                try self.writeIndent();
                try self.ws(if (setter) "pub fn __zy_setprop_try(self: *@This(), name: []const u8, v: ZyAny) __zy_RErr!bool {\n" else "pub fn __zy_delprop_try(self: *@This(), name: []const u8) __zy_RErr!bool {\n");
                any = true;
            }
            try self.writeIndent();
            try self.w("    if (std.mem.eql(u8, name, \"{s}\")) {{ _ = try __zy_eu({s}(__ze_self(@TypeOf({s}), @constCast(&self)){s})); return true; }}\n", .{ mi.method_name, mi.mangled_name, mi.mangled_name, if (setter) ", v" else "" });
        }
        // A property of its MRO with no setter (deleter): Python's
        // AttributeError.
        for (self.m.mro(class_name)) |cn| if (self.m.classes.get(cn)) |cnode| for (cnode.data.class_def.methods) |m| {
            if (m.kind != .function_def) continue;
            const pn = m.data.function_def.name;
            if (seen.contains(pn) or !self.m.isProperty(class_name, pn)) continue;
            if (if (setter) self.m.hasSetter(class_name, pn) else self.m.hasDeleter(class_name, pn)) continue;
            try seen.put(pn, {});
            if (!any) {
                try self.writeIndent();
                try self.ws(if (setter) "pub fn __zy_setprop_try(self: *@This(), name: []const u8, v: ZyAny) __zy_RErr!bool {\n" else "pub fn __zy_delprop_try(self: *@This(), name: []const u8) __zy_RErr!bool {\n");
                try self.writeIndent();
                try self.ws(if (setter) "    _ = &self; _ = &v;\n" else "    _ = &self;\n");
                any = true;
            }
            try self.writeIndent();
            try self.w("    if (std.mem.eql(u8, name, \"{s}\")) return __zy_raise(__ZY_ATTRIBUTE_ERROR, \"property '{s}' of '{s}' object has no {s}\");\n", .{ pn, pn, Codegen.displayName(class_name), if (setter) "setter" else "deleter" });
        };
        if (!any) continue;
        try self.writeIndent();
        try self.ws("    return false;\n");
        try self.writeIndent();
        try self.ws("}\n");
    }
}

/// `__zy_classown(name)`: what the class holds itself under a name, not
/// what it inherits: its class variables and its functions (as
/// `__ZyMethodValue`s, rt_dynmeth.zig, that `__get__` binds). With
/// `__zy_mro_vts`, the tables of the classes after it in its MRO, it is one
/// level of Python's lookup by name (rt_rtclass.zig `__zy_vt_lookup`:
/// `getattr`, a dynamic value's attribute, a class made at run time that
/// inherits it). With `__zy_classset`, the store into one of its variables
/// by its name (`setattr(C, name, v)`).
fn emitClassAttr(self: *Codegen, class_name: []const u8) CodegenError!void {
    // (Zython Core's runtime, rt_core.zig, has no dynamic values nor their
    // tables: no lookup by name to serve.)
    if (codegen.core_mode) return;
    const cnode = self.m.classes.get(class_name) orelse return;
    try self.writeIndent();
    try self.ws("pub const __zy_mro_vts = [_]*const __ZyObjVT{ ");
    const mro = self.m.mro(class_name);
    if (mro.len > 1) for (mro[1..]) |cn| if (self.m.classes.contains(cn)) try self.w("__zy_obj_vt({s}), ", .{cn});
    try self.ws("};\n");
    var seen = std.StringHashMap(void).init(self.arena);
    var vars = std.ArrayList([]const u8).empty;
    try self.writeIndent();
    try self.ws("pub fn __zy_classown(name: []const u8) ?ZyAny {\n");
    try self.writeIndent();
    try self.ws("    _ = &name;\n");
    if (self.m.class_vars.get(class_name)) |cvm| for (cnode.data.class_def.class_attrs) |a| {
        if (a.kind != .assign or a.data.assign.target_node != null or a.data.assign.bare_annot) continue;
        const name = a.data.assign.target;
        if (!cvm.contains(name) or seen.contains(name)) continue;
        try seen.put(name, {});
        try vars.append(self.arena, name);
        try self.writeIndent();
        try self.w("    if (comptime __zy_field_boxable(@TypeOf({s}_{s}))) {{ if (std.mem.eql(u8, name, \"{s}\")) return ZyAny.from({s}_{s}); }}\n", .{ class_name, name, name, class_name, name });
    };
    for (cnode.data.class_def.methods) |m| {
        const fd = m.data.function_def;
        if (std.mem.startsWith(u8, fd.name, "__zy")) continue;
        if (seen.contains(fd.name)) continue;
        try seen.put(fd.name, {});
        // A property with a version for a receiver of any type (an object
        // of a class made at run time that inherits it, mono
        // `dynReceiverMethods`): a property object over those versions.
        if (mono_classes.hasDecorator(fd.decorators, "property")) {
            var getter: ?[]const u8 = null;
            var setter: ?[]const u8 = null;
            for (self.m.methods.items) |mi| {
                if (!std.mem.eql(u8, mi.class_name, class_name) or !std.mem.eql(u8, mi.method_name, fd.name)) continue;
                if (mi.params.len == 0 or mi.params[0].ty.kind != .dynamic) continue;
                if (mi.is_property and mi.params.len == 1) getter = mi.mangled_name;
                if (mi.is_setter and mi.params.len == 2) setter = mi.mangled_name;
            }
            if (getter) |g| {
                try self.writeIndent();
                try self.w("    if (std.mem.eql(u8, name, \"{s}\")) return __zy_native_property(\"{s}\", struct {{ fn g(o: ZyAny) __zy_RErr!ZyAny {{ const r = {s}(o); return ZyAny.from(if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r); }} }}.g, ", .{ fd.name, fd.name, g });
                if (setter) |st| {
                    try self.w("struct {{ fn s(o: ZyAny, v: ZyAny) __zy_RErr!void {{ const r = {s}(o, v); if (comptime @typeInfo(@TypeOf(r)) == .error_union) _ = try r; }} }}.s", .{st});
                } else try self.ws("null");
                try self.ws(");\n");
            }
            continue;
        }
        // (A property is not a function of the class here.)
        var plain = true;
        for (fd.decorators) |d| {
            const dn = if (d.kind == .identifier) d.data.identifier.name else "";
            if (!std.mem.eql(u8, dn, "staticmethod") and !std.mem.eql(u8, dn, "classmethod")) plain = false;
        }
        if (!plain) continue;
        try self.writeIndent();
        // (`__new__` is `zy__new` after desugar `newMethods`.)
        try self.w("    if (std.mem.eql(u8, name, \"{s}\")) return ", .{if (std.mem.eql(u8, fd.name, "zy__new")) "__new__" else fd.name});
        try emitMethodValue(self, class_name, fd);
        try self.ws(";\n");
    }
    // PEP 649 / `annotationlib.get_annotations(C)`: class annotations dict via
    // `__zy_annotate_cls_<C>()` when desugar & mono specialized it.
    {
        const ann_name = try std.fmt.allocPrint(self.arena, "__zy_annotate_cls_{s}", .{class_name});
        for (self.m.instances.items) |inst| {
            if (std.mem.eql(u8, inst.base_name, ann_name) and inst.params.len == 0) {
                try self.writeIndent();
                try self.w("    if (std.mem.eql(u8, name, \"__annotations__\")) return ZyAny.from(__zy_noerr({s}()));\n", .{inst.mangled_name});
                break;
            }
        }
    }
    try self.writeIndent();
    try self.ws("    return null;\n");
    try self.writeIndent();
    try self.ws("}\n");
    // A store by a name known only when the program runs reaches it
    // (mono `class_setattr_vars`): into the variable of that name.
    if (!self.m.class_setattr_vars.contains(class_name) or vars.items.len == 0) return;
    try self.writeIndent();
    try self.ws("pub fn __zy_classset(name: []const u8, v: ZyAny) bool {\n");
    for (vars.items) |name| {
        try self.writeIndent();
        try self.w("    if (comptime __zy_field_boxable(@TypeOf({s}_{s}))) {{ if (std.mem.eql(u8, name, \"{s}\")) {{ {s}_{s} = __zy_dyn_as(@TypeOf({s}_{s}), v); return true; }} }}\n", .{ class_name, name, name, class_name, name, class_name, name });
    }
    try self.writeIndent();
    try self.ws("    return false;\n");
    try self.writeIndent();
    try self.ws("}\n");
}

/// The function `fd` of class `owner` as a value (rt_dynmeth.zig
/// `__ZyMethodValue`): by its qualified name and kind, with its module and
/// docstring (`f.__module__`, `f.__doc__`).
pub fn emitMethodValue(self: *Codegen, owner: []const u8, fd: ast.FunctionDef) CodegenError!void {
    // (`__new__`, a classmethod after desugar `newMethods`, is as Python's:
    // a function that takes the class first, not bound to it.)
    const kind: []const u8 = if (std.mem.eql(u8, fd.name, "zy__new")) "method" else if (mono_classes.hasDecorator(fd.decorators, "classmethod")) "class" else if (mono_classes.isStaticDef(fd)) "static" else "method";
    const module = if (self.m.classes.get(owner)) |cn| cn.data.class_def.py_module else "__main__";
    // (A decorator's wrapper made the method: the names its own def gives.)
    if (fd.py_qualname != null) try self.ws("__zy_method_value_named(");
    try self.w("__zy_method_value_of(\"{s}\", \"{s}.{s}\", .{s}, \"{s}\", ", .{ owner, ast.displayName(owner), fd.name, kind, module });
    if (@import("../desugar/classes.zig").docOf(fd.body)) |d| try self.w("\"{f}\")", .{std.zig.fmtString(d)}) else try self.ws("null)");
    if (fd.py_qualname) |q| try self.w(", \"{s}\", \"{s}\")", .{ fd.py_name.?, q });
}

/// El despacho por nombre de una clase cuyas instancias recibe una
/// extensión de C: `__zy_dyncall(obj, "write", (args), kwargs)` llama a la
/// especialización del método con argumentos dinámicos (la que hizo el
/// monomorfizador en `exposeToC`). Es el `call` de su tabla de objeto.
fn emitDynCall(self: *Codegen, class_name: []const u8) CodegenError!void {
    try self.writeIndent();
    try self.ws("pub fn __zy_dyncall(p: *anyopaque, name: []const u8, args: ZyAny, kw: ZyAny) __zy_RErr!ZyAny {\n");
    try self.writeIndent();
    try self.ws("    _ = kw;\n");
    try self.writeIndent();
    try self.ws("    const __a = args.seq().slice();\n");
    try self.writeIndent();
    try self.ws("    _ = &__a;\n");
    try self.writeIndent();
    try self.ws("    const __s: *@This() = @ptrCast(@alignCast(p));\n");
    try self.writeIndent();
    try self.ws("    _ = &__s;\n");
    var seen = std.StringHashMap(void).init(self.arena);
    for (self.m.methods.items) |mi| {
        if (!std.mem.eql(u8, mi.class_name, class_name) or mi.is_static or mi.is_class or mi.is_property or mi.is_setter or mi.is_deleter) continue;
        if (mi.params.len == 0 or seen.contains(mi.method_name) or std.mem.eql(u8, mi.method_name, "__init__")) continue;
        // (Called on an object of this class: not the version for a receiver
        // of any type, `__zydyn`.)
        if (mi.params[0].ty.kind == .dynamic) continue;
        var all_dyn = true;
        for (mi.params[1..]) |pb| if (pb.ty.kind != .dynamic) {
            all_dyn = false;
        };
        if (!all_dyn) continue;
        try seen.put(mi.method_name, {});
        const by_ptr = !isValueClass(self, class_name);
        try self.writeIndent();
        try self.w("    if (std.mem.eql(u8, name, \"{s}\")) {{ if (__a.len != {d}) return __zy_raise(__ZY_TYPE_ERROR, \"{s}() takes {d} positional arguments\"); const __r = {s}{s}({s}", .{ mi.method_name, mi.params.len - 1, mi.method_name, mi.params.len, if (exceptions.methodRaises(self, mi.mangled_name)) "try " else "", mi.mangled_name, if (by_ptr) "__s" else "__s.*" });
        for (0..mi.params.len - 1) |k| try self.w(", __a[{d}]", .{k});
        try self.ws("); return if (@TypeOf(__r) == void) ZyAny.fromNone() else ZyAny.from(__r); }\n");
    }
    try self.writeIndent();
    try self.w("    return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), \"'{s}' object has no attribute '{{s}}'\", .{{name}}) catch \"AttributeError\");\n", .{Codegen.displayName(class_name)});
    try self.writeIndent();
    try self.ws("}\n");
}

/// ¿Se emite la clase como `struct` por valor? (ver valueclass.zig)
pub fn isValueClass(self: *Codegen, class_name: []const u8) bool {
    const vc = self.value_classes orelse return false;
    return vc.contains(class_name);
}

pub fn emitClassStruct(self: *Codegen, class_name: []const u8) CodegenError!void {
    if (if (self.m.classes.get(class_name)) |cn| cn.data.class_def.bare_layout == 3 else false) {
        try self.w("const {s} = extern union {{\n", .{class_name});
    } else if (if (self.m.classes.get(class_name)) |cn| cn.data.class_def.bare_layout == 2 else false) {
        try self.w("const {s} = packed struct {{\n", .{class_name});
    } else if (isCLayout(self, class_name)) {
        try self.w("const {s} = extern struct {{\n", .{class_name});
    } else {
        try self.w("const {s} = struct {{\n", .{class_name});
    }
    self.indent = 1;
    self.cur_struct_class = class_name;
    defer self.cur_struct_class = null;
    const value = isValueClass(self, class_name);
    if (value) {
        // El runtime lo mira para no intentar liberar un valor.
        try self.writeIndent();
        try self.ws("pub const __zy_value_class = true;\n");
    }
    // El nombre de la clase y los de sus ancestros: un objeto guardado en un
    // valor dinámico responde con ellos a `isinstance` y se imprime con
    // ellos (`<__main__.P object>`).
    try self.writeIndent();
    try self.w("pub const __zy_pyname = \"{s}\";\n", .{Codegen.displayName(class_name)});
    if (@import("../desugar/classes.zig").c_type_names.get(class_name)) |tp| {
        try self.writeIndent();
        try self.w("pub const __zy_tp_name = \"{s}\";\n", .{tp});
    }
    // An exception class: its id, for raising an object of it held as a
    // dynamic value (`__zy_raise_dyn`).
    if (self.exc_ids) |ids| if (ids.get(class_name)) |id| {
        try self.writeIndent();
        try self.w("pub const __zy_exc_id: u32 = {d};\n", .{id});
    };
    if (self.m.classes.get(class_name)) |cn| if (!std.mem.eql(u8, cn.data.class_def.py_module, "__main__")) {
        try self.writeIndent();
        try self.w("pub const __zy_module = \"{s}\";\n", .{cn.data.class_def.py_module});
    };
    // What its namespace holds besides its body (`obj.__doc__`,
    // `obj.__firstlineno__`, `obj.__static_attributes__`; `emitClassDict`).
    if (self.m.classes.get(class_name)) |cn| {
        const cd = cn.data.class_def;
        var doc: ?[]const u8 = null;
        for (cd.class_attrs) |ca| if (ca.kind == .expr_stmt and ca.data.expr_stmt.expr.kind == .string_literal) {
            doc = ca.data.expr_stmt.expr.data.string_literal.value;
        };
        try self.writeIndent();
        if (doc) |d| try self.w("pub const __zy_class_doc: ?[]const u8 = \"{f}\";\n", .{std.zig.fmtString(d)}) else try self.ws("pub const __zy_class_doc: ?[]const u8 = null;\n");
        try self.writeIndent();
        try self.w("pub const __zy_firstlineno: i64 = {d};\n", .{cn.line});
        const fs = try self.arena.dupe([]const u8, cd.fields);
        std.mem.sort([]const u8, fs, {}, struct {
            fn lt(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.order(u8, x, y) == .lt;
            }
        }.lt);
        try self.writeIndent();
        try self.ws("pub const __zy_static_attrs = [_][]const u8{ ");
        for (fs) |f| try self.w("\"{s}\", ", .{f});
        try self.ws("};\n");
    }
    try self.writeIndent();
    try self.ws("pub const __zy_mro = [_][]const u8{ ");
    try emitMroNames(self, class_name);
    // (The built-in type it is built on: a named tuple's `tuple`.)
    if (@import("../mono/classes.zig").builtinBaseOf(self.m, class_name)) |bt| try self.w("\"{s}\", ", .{bt});
    try self.ws("\"object\" };\n");
    // Its `__mro__` (C3, as `C.__mro__` gives it where the class is known):
    // `type(x).__mro__` when it runs.
    try self.writeIndent();
    try self.ws("pub const __zy_py_mro = [_][]const u8{ ");
    for (self.m.mro(class_name)) |cn| try self.w("\"{s}\", ", .{Codegen.displayName(cn)});
    try self.ws("\"object\" };\n");
    // The program's own names of those classes (unique, unlike the Python
    // ones): the method a call by name runs (rt_dynmeth `__zy_meth_call_of`).
    try self.writeIndent();
    try self.ws("pub const __zy_mro_keys = [_][]const u8{ ");
    for (self.m.mro(class_name)) |cn| if (self.m.classes.contains(cn)) try self.w("\"{s}\", ", .{cn});
    try self.ws("};\n");
    // The class's own class (a class is an instance of its metaclass):
    // `isinstance(C, M)` on a class held as a dynamic value.
    if (metaclassOf(self, class_name, 0)) |meta| {
        try self.writeIndent();
        try self.ws("pub const __zy_meta_mro = [_][]const u8{ ");
        try emitMroNames(self, meta);
        try self.ws("\"object\" };\n");
    }
    // The names of its methods and properties (its own and inherited), for
    // `hasattr` on a value of no fixed type.
    try self.writeIndent();
    try self.ws("pub const __zy_method_names = [_][]const u8{ ");
    {
        var seen_m = std.StringHashMap(void).init(self.arena);
        for (self.m.mro(class_name)) |anc| if (self.m.classes.get(anc)) |cn| for (cn.data.class_def.methods) |mm| {
            const mn = mm.data.function_def.name;
            if (seen_m.contains(mn)) continue;
            try seen_m.put(mn, {});
            try self.w("\"{s}\", ", .{mn});
        };
    }
    try self.ws("};\n");
    // Its class variables, along its MRO (`dir()` of it or of an object of
    // it held as a dynamic value).
    try self.writeIndent();
    try self.ws("pub const __zy_classvar_names = [_][]const u8{ ");
    {
        var seen_v = std.StringHashMap(void).init(self.arena);
        for (self.m.mro(class_name)) |anc| if (self.m.classes.get(anc)) |cn| for (cn.data.class_def.class_attrs) |ca| {
            if (ca.kind != .assign or ca.data.assign.target_node != null or ca.data.assign.bare_annot) continue;
            const vn = ca.data.assign.target;
            if (std.mem.startsWith(u8, vn, "__zy") or std.mem.startsWith(u8, vn, "zy__")) continue;
            if (seen_v.contains(vn)) continue;
            try seen_v.put(vn, {});
            try self.w("\"{s}\", ", .{vn});
        };
    }
    try self.ws("};\n");
    // The reflected and comparison dunders the class defines itself (not
    // inherited): an object of it goes first in `a op b` against an object
    // of a base (runtime `ZyAny.rightFirst`, Python's rule).
    if (self.m.classes.get(class_name)) |cn| {
        const refl = [_][]const u8{ "__radd__", "__rsub__", "__rmul__", "__rtruediv__", "__rfloordiv__", "__rmod__", "__rpow__", "__rmatmul__", "__rand__", "__ror__", "__rxor__", "__rlshift__", "__rrshift__", "__lt__", "__le__", "__gt__", "__ge__", "__eq__", "__ne__" };
        var any_own = false;
        for (cn.data.class_def.methods) |mm| if (mm.kind == .function_def) for (refl) |r| if (std.mem.eql(u8, mm.data.function_def.name, r)) {
            if (!any_own) {
                try self.writeIndent();
                try self.ws("pub const __zy_own_dunders = [_][]const u8{ ");
                any_own = true;
            }
            try self.w("\"{s}\", ", .{r});
        };
        if (any_own) try self.ws("};\n");
    }
    // The names its `__slots__` (and its bases') declare: those fields are
    // not in its `__dict__`.
    {
        var any_slots = false;
        for (self.m.mro(class_name)) |anc| if (self.m.classes.get(anc)) |cn| if (cn.data.class_def.slots) |sl| {
            if (sl.len == 0) continue;
            if (!any_slots) {
                try self.writeIndent();
                try self.ws("pub const __zy_slots = [_][]const u8{ ");
                any_slots = true;
            }
            for (sl) |nm| try self.w("\"{s}\", ", .{nm});
        };
        if (any_slots) try self.ws("};\n");
        // Every class of its MRO with `__slots__` (none naming `__dict__`):
        // its objects have no `__dict__`.
        var all_slotted = true;
        for (self.m.mro(class_name)) |anc| if (self.m.classes.get(anc)) |cn| {
            const sl = cn.data.class_def.slots orelse {
                all_slotted = false;
                break;
            };
            for (sl) |nm| if (std.mem.eql(u8, nm, "__dict__")) {
                all_slotted = false;
            };
        };
        if (all_slotted) {
            try self.writeIndent();
            try self.ws("pub const __zy_no_dict = true;\n");
        }
    }
    // The bridges the runtime calls the class's dunders by (sorting, printing,
    // hashing, `==`): on the object itself, by its pointer, never a copy (its
    // identity, `id`, the attributes set by name and the fields it lacks are
    // those of its address). Only a class by value (valueclass.zig) is
    // passed as its value.
    const s_ty = if (value) "@This()" else "*@This()";
    const s_arg = "self";
    const o_arg = "other";
    // Collect fields from this class and its bases, in order, deduplicated.
    var seen = std.StringHashMap(void).init(self.arena);
    try emitClassFields(self, class_name, &seen);
    // An exception class: the exception it was last caught as (its chain:
    // `e.__cause__`, `e.__context__`, its traceback; `__zy_uexc_chain`).
    if (!value and hasMsgField(self, class_name)) {
        try self.writeIndent();
        try self.ws("__zy_excv: ?*const __ZyExcVal = null,\n");
    }
    if (!value) try emitUnsetTracking(self, class_name, &seen);
    // An object without fields is still a distinct object (`E() is E()` is
    // False): a struct of no size would make a pointer to it have no
    // address in Zig, so it gets one byte.
    if (!value and seen.count() == 0 and (if (self.m.classes.get(class_name)) |cn| cn.data.class_def.bare_layout == 0 else true)) {
        try self.writeIndent();
        try self.ws("__zy_addr: u8 = 0,\n");
    }
    // Bridges so the generic runtime (sorting, min/max, container equality and
    // ordering) can use the class's comparison dunders.
    if (self.m.classMethod(class_name, "__lt__") != null) if (sameClassSpec(self, class_name, "__lt__")) |ln| {
        try self.writeIndent();
        try self.w("fn __zy_lt_m(self: {s}, other: {s}) bool {{ return __zy_eq_result(__zy_bridged({s}({s}, {s})){s}); }}\n", .{ s_ty, s_ty, ln, s_arg, o_arg, try bridgeCatch(self, class_name, "__lt__") });
    } else if (anyDunderSpec(self, class_name, "__lt__")) |ln| {
        // (One that takes the other as a value of another type, Decimal's
        // `__lt__(self, other, context=None)`: the object as its parameter
        // takes it, the rest with their defaults.)
        try self.writeIndent();
        try self.w("fn __zy_lt_m(self: {s}, other: {s}) bool {{ return __zy_eq_result(__zy_bridged({s}({s}, __zy_conv_as(@typeInfo(@TypeOf({s})).@\"fn\".params[1].type.?, {s}){s})){s}); }}\n", .{ s_ty, s_ty, ln, s_arg, ln, o_arg, try tailDefaultsFrom(self, class_name, "__lt__", 2, ln), try bridgeCatch(self, class_name, "__lt__") });
    };
    const mut_repr = !codegen.core_mode and self.m.isClassAttrMutated(class_name, "__repr__");
    if (mut_repr or (self.m.classMethod(class_name, "__repr__") != null and hasMethodInst(self, class_name, "__repr__"))) {
        try self.writeIndent();
        try self.w("fn __zy_repr_m(self: {s}) []const u8 {{ ", .{s_ty});
        if (mut_repr) {
            try self.ws("if (__zy_has_cls_ns_override(@This(), \"__repr__\")) { if (__zy_call_dunder_ns_try(@This(), self, \"__repr__\", &.{}) catch __zy_unhandled()) |__r| return __zy_dunder_text(\"__repr__\", __r); return std.fmt.allocPrint(__zy_str_alloc(), \"<{s}.{s} object at 0x{x}>\", .{ if (@hasDecl(@This(), \"__zy_module\")) @This().__zy_module else \"__main__\", @This().__zy_pyname, @intFromPtr(self) }) catch \"<object>\"; } ");
        }
        if (self.m.classMethod(class_name, "__repr__") != null and hasMethodInst(self, class_name, "__repr__")) {
            try self.w("return __zy_bridged_as([]const u8, {s}___repr__({s}{s})){s}; }}\n", .{ class_name, s_arg, try tailDefaults(self, class_name, "__repr__"), try bridgeCatch(self, class_name, "__repr__") });
        } else {
            try self.ws("return std.fmt.allocPrint(__zy_str_alloc(), \"<{s}.{s} object at 0x{x}>\", .{ if (@hasDecl(@This(), \"__zy_module\")) @This().__zy_module else \"__main__\", @This().__zy_pyname, @intFromPtr(self) }) catch \"<object>\"; }\n");
        }
    } else if (hasMsgField(self, class_name) and self.m.classMethod(class_name, "__repr__") == null) {
        // A user exception: `BaseException.__repr__`, from its arguments.
        try self.writeIndent();
        try self.w("fn __zy_repr_m(self: {s}) []const u8 {{ return __zy_uexc_repr(self); }}\n", .{s_ty});
    }
    // `__del__`: what the collector calls when an object of the class is
    // found unreachable (runtime_gc.zig `finalizers`); what it raises is
    // ignored, as Python reports and ignores it.
    if (!value and self.m.classMethod(class_name, "__del__") != null and hasMethodInst(self, class_name, "__del__")) {
        try self.writeIndent();
        try self.w("pub fn __zy_finalize(self: *@This()) void {{ _ = __zy_eu({s}___del__(self{s})) catch {{}}; }}\n", .{ class_name, try tailDefaults(self, class_name, "__del__") });
    }
    const mut_str = !codegen.core_mode and self.m.isClassAttrMutated(class_name, "__str__");
    if (mut_str or (self.m.classMethod(class_name, "__str__") != null and hasMethodInst(self, class_name, "__str__"))) {
        try self.writeIndent();
        try self.w("fn __zy_str_m(self: {s}) []const u8 {{ ", .{s_ty});
        if (mut_str) {
            try self.ws("if (__zy_has_cls_ns_override(@This(), \"__str__\")) { if (__zy_call_dunder_ns_try(@This(), self, \"__str__\", &.{}) catch __zy_unhandled()) |__r| return __zy_dunder_text(\"__str__\", __r); if (comptime @hasDecl(@This(), \"__zy_repr_m\")) return self.__zy_repr_m(); return std.fmt.allocPrint(__zy_str_alloc(), \"<{s}.{s} object at 0x{x}>\", .{ if (@hasDecl(@This(), \"__zy_module\")) @This().__zy_module else \"__main__\", @This().__zy_pyname, @intFromPtr(self) }) catch \"<object>\"; } ");
        }
        if (self.m.classMethod(class_name, "__str__") != null and hasMethodInst(self, class_name, "__str__")) {
            try self.w("return __zy_bridged_as([]const u8, {s}___str__({s}{s})){s}; }}\n", .{ class_name, s_arg, try tailDefaults(self, class_name, "__str__"), try bridgeCatch(self, class_name, "__str__") });
        } else {
            try self.ws("if (comptime @hasDecl(@This(), \"__zy_repr_m\")) return self.__zy_repr_m(); return std.fmt.allocPrint(__zy_str_alloc(), \"<{s}.{s} object at 0x{x}>\", .{ if (@hasDecl(@This(), \"__zy_module\")) @This().__zy_module else \"__main__\", @This().__zy_pyname, @intFromPtr(self) }) catch \"<object>\"; }\n");
        }
    } else if (hasMsgField(self, class_name)) {
        // Una excepción del usuario que pasó su mensaje a `super().__init__`
        // se imprime como ese mensaje: es el `Exception.__str__` de Python.
        try self.writeIndent();
        try self.w("fn __zy_str_m(self: {s}) []const u8 {{ return self.__zy_msg; }}\n", .{s_ty});
    }
    if (self.m.classMethod(class_name, "__eq__") != null) {
        // (No specialization comparing two objects of the class: no bridge.)
        if (sameClassSpec(self, class_name, "__eq__")) |en| {
            try self.writeIndent();
            // `__eq__` may give a non-bool (`NotImplemented` makes it dynamic).
            try self.w("fn __zy_eq_m(self: {s}, other: {s}) bool {{ return __zy_eq_result(__zy_bridged({s}({s}, {s})){s}); }}\n", .{ s_ty, s_ty, en, s_arg, o_arg, try bridgeCatch(self, class_name, "__eq__") });
        }
    }
    try emitBinopBridge(self, class_name);
    try emitItemBridge(self, class_name);
    // An enum's members, for a lookup by value (`d[404]` in a dict keyed
    // by `IntEnum` members).
    {
        const mf = try std.fmt.allocPrint(self.arena, "{s}__zy_members", .{class_name});
        if (self.m.instanceNamed(mf) != null) {
            try self.writeIndent();
            try self.w("pub const __zy_members_fn = {s};\n", .{mf});
        }
    }
    // A named tuple held as a dynamic value is still a tuple: its fields,
    // in order, when iterated or unpacked.
    if (self.m.classes.get(class_name)) |cn| if (cn.data.class_def.is_namedtuple) {
        try self.writeIndent();
        try self.ws("pub fn __zy_iter_p(self: *@This()) []const ZyAny { var xs = ZyList(ZyAny).init(); inline for (std.meta.fields(@This())) |f| { if (comptime !std.mem.startsWith(u8, f.name, \"__zy\")) xs.append(ZyAny.from(@field(self.*, f.name))); } return xs.slice(); }\n");
    };
    // An object of a class with `__iter__`, iterated as a dynamic value
    // (`map(f, obj)`, `x in obj`): what its `__iter__` gives.
    if (!(if (self.m.classes.get(class_name)) |cn| cn.data.class_def.is_namedtuple else false)) for (self.m.methods.items) |mi| {
        if (!std.mem.eql(u8, mi.class_name, class_name) or mi.params.len != 1) continue;
        if (!std.mem.eql(u8, mi.method_name, "__iter__")) continue;
        if (std.mem.indexOf(u8, mi.mangled_name, "__super_") != null) continue;
        try self.writeIndent();
        // An iterator (`__iter__` gives itself): its `__next__` until
        // StopIteration (as a dynamic value it would iterate itself again).
        var next_name: ?[]const u8 = null;
        for (self.m.methods.items) |nx| if (std.mem.eql(u8, nx.class_name, class_name) and nx.params.len == 1 and
            std.mem.eql(u8, nx.method_name, "__next__") and std.mem.indexOf(u8, nx.mangled_name, "__super_") == null)
        {
            next_name = nx.mangled_name;
        };
        if (next_name) |nn| {
            try self.w("pub fn __zy_iter_p(self: *@This()) []const ZyAny {{ const it = __zy_bridged({s}(__ze_self(@TypeOf({s}), @constCast(&self)))); if (comptime @TypeOf(it) == *@This()) {{ var xs = ZyList(ZyAny).init(); while (__zy_iter_next_opt({s}(__ze_self(@TypeOf({s}), it)))) |v| xs.append(ZyAny.from(v)); return xs.slice(); }} return ZyAny.from(it).iterSlice(); }}\n", .{ mi.mangled_name, mi.mangled_name, nn, nn });
            // (The same where what `__next__` raises can be caught.)
            try self.writeIndent();
            try self.w("pub fn __zy_iter_p_try(self: *@This()) __zy_RErr![]const ZyAny {{ const it = try __zy_eu({s}(__ze_self(@TypeOf({s}), @constCast(&self)))); if (comptime @TypeOf(it) == *@This()) {{ var xs = ZyList(ZyAny).init(); while (try __zy_iter_next_opt_try({s}(__ze_self(@TypeOf({s}), it)))) |v| xs.append(ZyAny.from(v)); return xs.slice(); }} return ZyAny.from(it).iterSlice(); }}\n", .{ mi.mangled_name, mi.mangled_name, nn, nn });
        } else try self.w("pub fn __zy_iter_p(self: *@This()) []const ZyAny {{ return ZyAny.from(__zy_bridged({s}(__ze_self(@TypeOf({s}), @constCast(&self))))).iterSlice(); }}\n", .{ mi.mangled_name, mi.mangled_name });
        break;
    };
    // `int(obj)` with the object held as a dynamic value: its `__int__`.
    // (`__int__` first, as `int()` takes it; its other parameters with their
    // defaults: Fraction's `__int__(a, _index=operator.index)`.)
    for ([_][]const u8{ "__int__", "__index__" }) |want| {
        const found = for (self.m.methods.items) |mi| {
            if (!std.mem.eql(u8, mi.class_name, class_name) or mi.params.len < 1) continue;
            if (!std.mem.eql(u8, mi.method_name, want)) continue;
            if (std.mem.indexOf(u8, mi.mangled_name, "__super_") != null) continue;
            try self.writeIndent();
            try self.w("pub fn __zy_int_p(self: *@This()) ZyInt {{ return __zy_int(__zy_bridged({s}(__ze_self(@TypeOf({s}), @constCast(&self)){s}))); }}\n", .{ mi.mangled_name, mi.mangled_name, try tailDefaultsFrom(self, class_name, want, 1, mi.mangled_name) });
            break true;
        } else false;
        if (found) break;
    }
    // A float wanted of the object (`math.sqrt(m)` of a `class M(float)`):
    // its `__float__` (`__zy_conv_as`).
    for (self.m.methods.items) |mi| {
        if (!std.mem.eql(u8, mi.class_name, class_name) or mi.params.len != 1) continue;
        if (!std.mem.eql(u8, mi.method_name, "__float__")) continue;
        if (std.mem.indexOf(u8, mi.mangled_name, "__super_") != null) continue;
        try self.writeIndent();
        try self.w("pub fn __zy_float_p(self: *@This()) f64 {{ return __zy_bridged_as(f64, {s}(__ze_self(@TypeOf({s}), @constCast(&self)))); }}\n", .{ mi.mangled_name, mi.mangled_name });
        break;
    }
    // `if obj:` / `not obj` with the object held as a dynamic value: its
    // `__bool__` (or `__len__`), respecting dynamic class overrides.
    const mut_bool = !codegen.core_mode and (self.m.isClassAttrMutated(class_name, "__bool__") or self.m.isClassAttrMutated(class_name, "__len__"));
    if (mut_bool) {
        var static_bool: ?[]const u8 = null;
        var static_len: ?[]const u8 = null;
        for (self.m.methods.items) |mi| {
            if (!std.mem.eql(u8, mi.class_name, class_name) or mi.params.len != 1) continue;
            if (std.mem.indexOf(u8, mi.mangled_name, "__super_") != null) continue;
            if (std.mem.eql(u8, mi.method_name, "__bool__")) static_bool = mi.mangled_name;
            if (std.mem.eql(u8, mi.method_name, "__len__")) static_len = mi.mangled_name;
        }
        try self.writeIndent();
        try self.ws("pub fn __zy_bool_p(self: *@This()) __zy_RErr!bool { ");
        try self.ws("if (__zy_has_cls_ns_override(@This(), \"__bool__\")) { if (try __zy_call_dunder_ns_try(@This(), self, \"__bool__\", &.{})) |__r| return __zy_bool_ret_try(__r); } else ");
        if (static_bool) |sb| {
            try self.w("return __zy_bool_ret_try({s}(__ze_self(@TypeOf({s}), @constCast(&self)))); ", .{ sb, sb });
        } else try self.ws("{} ");
        try self.ws("if (__zy_has_cls_ns_override(@This(), \"__len__\")) { if (try __zy_call_dunder_ns_try(@This(), self, \"__len__\", &.{})) |__r| return __zy_len_truth_try(__r); } else ");
        if (static_len) |sl| {
            try self.w("return __zy_len_truth_try({s}(__ze_self(@TypeOf({s}), @constCast(&self)))); ", .{ sl, sl });
        } else try self.ws("{} ");
        try self.ws("return true; }\n");
    } else {
        for (self.m.methods.items) |mi| {
            if (!std.mem.eql(u8, mi.class_name, class_name) or mi.params.len != 1) continue;
            if (!std.mem.eql(u8, mi.method_name, "__bool__")) continue;
            if (std.mem.indexOf(u8, mi.mangled_name, "__super_") != null) continue;
            try self.writeIndent();
            try self.w("pub fn __zy_bool_p(self: *@This()) __zy_RErr!bool {{ return __zy_bool_ret_try({s}(__ze_self(@TypeOf({s}), @constCast(&self)))); }}\n", .{ mi.mangled_name, mi.mangled_name });
            break;
        }
        // Without `__bool__`: its `__len__`, not zero (as Python falls back).
        if (self.m.classMethod(class_name, "__bool__") == null) for (self.m.methods.items) |mi| {
            if (!std.mem.eql(u8, mi.class_name, class_name) or mi.params.len != 1) continue;
            if (!std.mem.eql(u8, mi.method_name, "__len__")) continue;
            if (std.mem.indexOf(u8, mi.mangled_name, "__super_") != null) continue;
            try self.writeIndent();
            try self.w("pub fn __zy_bool_p(self: *@This()) __zy_RErr!bool {{ return __zy_len_truth_try({s}(__ze_self(@TypeOf({s}), @constCast(&self)))); }}\n", .{ mi.mangled_name, mi.mangled_name });
            break;
        };
    }
    if (self.m.classMethod(class_name, "__hash__") != null and hasMethodInst(self, class_name, "__hash__")) {
        // Un objeto como clave de un dict o elemento de un set: su hash.
        try self.writeIndent();
        try self.w("fn __zy_hash_m(self: {s}) ZyInt {{ return __zy_hash_ret(__zy_bridged({s}___hash__({s}))){s}; }}\n", .{ s_ty, class_name, s_arg, try bridgeCatch(self, class_name, "__hash__") });
        // (Its exception Python's, where a key is hashed first:
        // `__zy_key_prehashed_try`.)
        try self.writeIndent();
        try self.w("fn __zy_hash_m_try(self: {s}) __zy_RErr!ZyInt {{ return __zy_hash_dunder_try(try __zy_eu({s}___hash__({s}))); }}\n", .{ s_ty, class_name, s_arg });
    } else if (unhashable(self, class_name)) {
        try self.writeIndent();
        try self.ws("pub const __zy_unhashable = true;\n");
    }
    // `sum(objetos)`: el `__add__` entre dos objetos de la clase, si se
    // especializó así y devuelve otro de la clase.
    for (self.m.methods.items) |mi| {
        if (!std.mem.eql(u8, mi.class_name, class_name) or !std.mem.eql(u8, mi.method_name, "__add__")) continue;
        if (mi.params.len != 2) continue;
        const pt = mi.params[1].ty;
        if (pt.kind != .instance or !std.mem.eql(u8, pt.class_name, class_name)) continue;
        if (mi.ret.kind != .instance or !std.mem.eql(u8, mi.ret.class_name, class_name)) continue;
        try self.writeIndent();
        // (A heap class's `__add__` gives the object it returns.)
        try self.w("fn __zy_add_m(self: {s}, other: {s}) {s} {{ return __zy_bridged({s}({s}, {s})){s}; }}\n", .{ s_ty, s_ty, s_ty, mi.mangled_name, s_arg, o_arg, try bridgeCatch(self, class_name, "__add__") });
        break;
    }
    if (self.m.classMethod(class_name, "__format__") != null and hasMethodInst(self, class_name, "__format__")) {
        try self.writeIndent();
        // (Its other parameters, with their defaults: `Decimal.__format__(self,
        // specifier, context=None, _localeconv=None)`.)
        // (The spec as its parameter takes it: a str, or a value of any type.)
        try self.w("fn __zy_format_m(self: {s}, spec: []const u8) []const u8 {{ return __zy_bridged_as([]const u8, {s}___format__({s}, __zy_conv_as(@typeInfo(@TypeOf({s}___format__)).@\"fn\".params[1].type.?, spec){s})){s}; }}\n", .{ s_ty, class_name, s_arg, class_name, try tailDefaultsFrom(self, class_name, "__format__", 2, null), try bridgeCatch(self, class_name, "__format__") });
    }
    if (self.m.cext_classes.contains(class_name)) try emitDynCall(self, class_name);
    try emitGetProp(self, class_name);
    try emitSetDelProp(self, class_name);
    try emitClassAttr(self, class_name);
    if (!value) try emitFreeFields(self, class_name);
    self.indent = 0;
    try self.ws("};\n\n");
}

/// The metaclass of a class: its own or that of the first base that has
/// one; null for `type`.
pub fn metaclassOf(self: *Codegen, class_name: []const u8, depth: usize) ?[]const u8 {
    if (depth > 32) return null;
    const cd = (self.m.classes.get(class_name) orelse return null).data.class_def;
    if (cd.metaclass) |m| if (!std.mem.eql(u8, m, "type")) return m;
    for (cd.bases) |b| if (metaclassOf(self, b, depth + 1)) |m| return m;
    return null;
}

fn emitMroNames(self: *Codegen, class_name: []const u8) CodegenError!void {
    try self.w("\"{s}\", ", .{Codegen.displayName(class_name)});
    const cnode = self.m.classes.get(class_name) orelse {
        // A built-in exception base (`class T(NetError, TimeoutError)`): its
        // ancestors too, so `isinstance(e, OSError)` holds at run time.
        if (@import("../excnames.zig").builtinParent(class_name)) |p| {
            if (!std.mem.eql(u8, p, "BaseException")) try emitMroNames(self, p);
        }
        return;
    };
    const cd = cnode.data.class_def;
    if (cd.bases.len > 0) {
        for (cd.bases) |b| try emitMroNames(self, b);
    } else if (cd.base) |b| try emitMroNames(self, b);
    // `class T(tuple)` is built on `_UserTuple` but is a `tuple`.
    if (cd.builtin_base) |bb| try self.w("\"{s}\", ", .{bb});
}

/// Los campos de los que el objeto es dueño único (owned.zig) se liberan con
/// él: soltar la raíz de un árbol construido por el programa suelta el árbol
/// entero, sin esperar al recolector. `__zy_free_value` lo llama.
fn emitFreeFields(self: *Codegen, class_name: []const u8) CodegenError!void {
    const owned = self.owned_fields orelse return;
    const fm = self.m.class_fields.get(class_name) orelse return;
    var names = std.ArrayList([]const u8).empty;
    var it = fm.iterator();
    while (it.next()) |e| {
        const k = try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ class_name, e.key_ptr.* });
        if (owned.contains(k)) try names.append(self.arena, e.key_ptr.*);
    }
    if (names.items.len == 0) return;
    try self.writeIndent();
    try self.ws("pub fn __zy_free_fields(self: *@This()) void {\n");
    for (names.items) |n| {
        try self.writeIndent();
        try self.w("    __zy_free_value(self.{s});\n", .{try self.fieldIdent(n)});
    }
    try self.writeIndent();
    try self.ws("}\n");
}

pub fn emitClassFields(self: *Codegen, class_name: []const u8, seen: *std.StringHashMap(void)) CodegenError!void {
    return emitClassFieldsOf(self, class_name, seen, self.m.class_fields.get(class_name));
}

/// The fields of `class_name` and its bases, bases first; a field the
/// concrete class's map (`leaf`) has, in the type it gives it there (an
/// inherited `__init__` run for the subclass may widen it: `self.x = 0.0`
/// where the base's objects hold ints).
fn emitClassFieldsOf(self: *Codegen, class_name: []const u8, seen: *std.StringHashMap(void), leaf: ?*mono.FieldMap) CodegenError!void {
    // Emit base fields first (inherited attributes).
    if (self.m.classes.get(class_name)) |cnode| {
        if (cnode.data.class_def.base) |base| {
            try emitClassFieldsOf(self, base, seen, leaf);
        }
    }
    // Emit fields whose types were resolved during monomorphization. The
    // resolved field map is the source of truth (it includes attributes set
    // by inherited constructors), keyed for this concrete class.
    if (self.m.class_fields.get(class_name)) |fm| {
        // (Of each field, the concrete class's type when it has one.)
        const pick = struct {
            fn f(own: *mono.FieldMap, lf: ?*mono.FieldMap, name: []const u8) *mono.FieldMap {
                if (lf) |l| if (l.get(name) != null) return l;
                return own;
            }
        }.f;
        // Prefer declaration order from the class node when available, then
        // append any remaining resolved fields (e.g. set by inherited __init__).
        if (self.m.classes.get(class_name)) |cnode| {
            for (cnode.data.class_def.fields) |fname| {
                try emitOneField(self, seen, pick(fm, leaf, fname), fname);
            }
        }
        var it = fm.iterator();
        while (it.next()) |entry| {
            try emitOneField(self, seen, pick(fm, leaf, entry.key_ptr.*), entry.key_ptr.*);
        }
    }
}

/// The fields an object of the class may lack (born unset, unset_fields.zig;
/// removed by `del` or never stored after `object.__new__`): `__zy_tracked`
/// names them, the bits of `__zy_unset` say which it lacks now and
/// `__zy_born` which it lacks when it is built (runtime `__zy_field_deleted`).
fn emitUnsetTracking(self: *Codegen, class_name: []const u8, fields: *std.StringHashMap(void)) CodegenError!void {
    if (self.m.classes.get(class_name)) |cn| if (cn.data.class_def.bare_layout != 0) return;
    const born: ?std.StringHashMap(void) = if (self.born_unset) |bu| bu.get(class_name) else null;
    var names = std.ArrayList([]const u8).empty;
    var it = fields.keyIterator();
    while (it.next()) |k| {
        if (std.mem.startsWith(u8, k.*, "__zy")) continue;
        const is_born = if (born) |b| b.contains(k.*) else false;
        if (is_born or @import("stmt/unpack_and_del.zig").attrDeleted(self, k.*)) try names.append(self.arena, k.*);
    }
    if (names.items.len == 0) return;
    // (In a fixed order: a map's own order depends on its history.)
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);
    const n = names.items.len;
    // (The field with the others, the declarations after them.)
    try self.writeIndent();
    try self.w("__zy_unset: std.StaticBitSet({d}) = std.StaticBitSet({d}).initEmpty(),\n", .{ n, n });
    try self.writeIndent();
    try self.ws("pub const __zy_tracked = [_][]const u8{ ");
    for (names.items) |nm| try self.w("\"{s}\", ", .{nm});
    try self.ws("};\n");
    try self.writeIndent();
    try self.w("pub const __zy_born = __zb: {{ var s = std.StaticBitSet({d}).initEmpty(); _ = &s; ", .{n});
    for (names.items, 0..) |nm, i| if (born) |b| if (b.contains(nm)) try self.w("s.set({d}); ", .{i});
    try self.ws("break :__zb s; };\n");
}

pub fn emitOneField(self: *Codegen, seen: *std.StringHashMap(void), fm: *mono.FieldMap, fname: []const u8) CodegenError!void {
    if (seen.contains(fname)) return;
    if (fm.get(fname)) |ft| {
        try seen.put(fname, {});
        try self.writeIndent();
        const tn = try fieldTypeName(self, ft);
        if (fieldAlign(self, fname)) |al| {
            try self.w("{s}: {s} align({d}),\n", .{ try self.fieldIdent(fname), tn, al });
        } else try self.w("{s}: {s},\n", .{ try self.fieldIdent(fname), tn });
    }
}

/// `x: Aligned[T, N]` (`bare.layout`) in the class being emitted: N.
fn fieldAlign(self: *Codegen, fname: []const u8) ?u32 {
    const cn = self.m.classes.get(self.cur_struct_class orelse return null) orelse return null;
    for (cn.data.class_def.dc_fields) |df| {
        if (!std.mem.eql(u8, df.name, fname)) continue;
        const t = df.annot orelse continue;
        const lb = std.mem.indexOfScalar(u8, t, '[') orelse continue;
        const head = t[0..lb];
        if (!(std.mem.eql(u8, head, "Aligned") or std.mem.endsWith(u8, head, ".Aligned") or std.mem.endsWith(u8, head, "_layout_Aligned"))) continue;
        const comma = std.mem.lastIndexOfScalar(u8, t, ',') orelse continue;
        return std.fmt.parseInt(u32, std.mem.trim(u8, t[comma + 1 .. t.len - 1], " "), 0) catch null;
    }
    return null;
}

pub fn fieldTypeName(self: *Codegen, ft: *Type) ![]const u8 {
    return switch (ft.kind) {
        .int => if (ft.int.boxed) "ZyInt" else types.zigTypeName(self.arena, ft),
        // Por ancho: un campo `f32` anotado existe para que la estructura
        // encaje con la que espera C, y devolver siempre "f64" la descuadraba.
        .float => types.zigTypeName(self.arena, ft),
        .bool => "bool",
        .string => "[]const u8",
        // Sin tipo resuelto: entero de Python, que es el valor por defecto del
        // resto del compilador.
        .unknown, .void => "ZyInt",
        // Todo lo demás por el nombre de tipo general: así un campo opcional,
        // un dict, un set, una tupla o una instancia (que es un puntero al
        // objeto) se declaran como lo que son. Antes caían todos a `ZyInt`.
        else => types.zigTypeName(self.arena, ft),
    };
}

/// Emit class variables (class-level assignments) as module-level Zig vars
/// named `Class_attr`. These are shared by all instances of the class, matching
/// Python's class-variable semantics. The initializer is coerced to the
/// resolved variable type so literals box correctly (e.g. ZyInt).
pub fn emitClassVars(self: *Codegen, class_name: []const u8) CodegenError!void {
    const cnode = self.m.classes.get(class_name) orelse return;
    const cvm = self.m.class_vars.get(class_name) orelse return;
    var scope = Scope.init(self.arena);
    // (A name assigned twice in the class body is one variable.)
    var seen = std.StringHashMap(void).init(self.arena);
    for (cnode.data.class_def.class_attrs) |a| {
        if (a.kind != .assign) continue; // el docstring de la clase
        const asn = a.data.assign;
        const vt = cvm.get(asn.target) orelse continue;
        if (seen.contains(asn.target)) continue;
        try seen.put(asn.target, {});
        const tn = try fieldTypeName(self, vt);
        // Un dict o un set reserva memoria al crearse: no puede ser el valor
        // inicial de un global de Zig. Se crea al arrancar el programa.
        if (classVarAtStartup(self, vt, asn.value) or mentionsName(asn.value)) {
            try self.w("var {s}_{s}: {s} = undefined;\n", .{ class_name, asn.target, tn });
            continue;
        }
        try self.w("var {s}_{s}: {s} = ", .{ class_name, asn.target, tn });
        try self.emitCoerced(asn.value, vt, &scope);
        try self.ws(";\n");
    }
}

/// Does the initial value read a name (`whitespace = '[%s]' % _ws`)? Then
/// it is computed where the class statement runs, after the module code
/// before it, as in Python.
fn mentionsName(n: *Node) bool {
    if (n.kind == .identifier or n.kind == .call) return true;
    if (n.kind == .binary_op and (n.data.binary_op.op == .pow or n.data.binary_op.op == .mul)) return true;
    const V = struct {
        fn f(hit: *bool, x: *Node) void {
            if (hit.*) return;
            // A name, a call, or `**` (`2**128 - 1` needs memory for its
            // digits), or `"=" * 70` (a new string): computed at run time.
            if (x.kind == .identifier or x.kind == .call or (x.kind == .binary_op and (x.data.binary_op.op == .pow or x.data.binary_op.op == .mul))) {
                hit.* = true;
                return;
            }
            ast.forEachChild(x, hit, f);
        }
    };
    var hit = false;
    ast.forEachChild(n, &hit, V.f);
    return hit;
}

/// Is the class variable (of type `vt`, first given `value`) made when the
/// program starts: its value allocates (a dict, a set, a list, an object: the
/// members of an enumeration), also when the variable holds any value (a
/// value of any type is boxed on the heap).
fn classVarAtStartup(self: *Codegen, vt: *const types.Type, value: *Node) bool {
    const allocates = struct {
        fn f(t: *const types.Type) bool {
            return t.kind == .dict or t.kind == .set or t.kind == .list or t.kind == .dynamic or
                (t.kind == .instance and !t.is_class_ref);
        }
    }.f;
    if (allocates(vt)) return true;
    switch (value.kind) {
        .dict, .list, .set, .list_comp, .set_comp, .dict_comp => return true,
        else => {},
    }
    const t = self.typeOf(value) orelse return false;
    return allocates(t);
}

/// Los valores de las variables de clase que se crean al arrancar (ver
/// `emitClassVars`), al principio del cuerpo principal.
pub fn emitClassVarsStartup(self: *Codegen) CodegenError!void {
    var scope = Scope.init(self.arena);
    for (self.m.class_order.items) |class_name| {
        const cnode = self.m.classes.get(class_name) orelse continue;
        const cvm = self.m.class_vars.get(class_name) orelse continue;
        for (cnode.data.class_def.class_attrs) |a| {
            if (a.kind != .assign) continue;
            const asn = a.data.assign;
            const vt = cvm.get(asn.target) orelse continue;
            if (!classVarAtStartup(self, vt, asn.value) or mentionsName(asn.value)) continue;
            // Una anotación sola (`items: list[int]`) no crea la variable.
            if (asn.bare_annot) continue;
            try self.writeIndent();
            try self.w("{s}_{s} = ", .{ class_name, asn.target });
            try self.emitCoerced(asn.value, vt, &scope);
            try self.ws(";\n");
        }
    }
}

/// The class variables whose value reads other names, computed where the
/// `class` statement runs (`emitClassVars`, `mentionsName`).
pub fn emitClassVarsAt(self: *Codegen, class_name: []const u8, outer: *Scope) CodegenError!void {
    const cnode = self.m.classes.get(class_name) orelse return;
    const cvm = self.m.class_vars.get(class_name) orelse return;
    // In the class body, an earlier class variable is read by its bare name
    // (`nowhitespace = '[^' + whitespace[1:]`).
    var scope = Scope.initChild(self.arena, outer);
    var aliased = std.ArrayList([]const u8).empty;
    defer for (aliased.items) |nm| {
        _ = self.name_alias.remove(nm);
    };
    for (cnode.data.class_def.class_attrs) |a| {
        if (@import("../mono/mod.zig").Monomorphizer.isClassBodyStmt(a)) {
            try @import("stmt.zig").emitStmt(self, a, &scope);
            continue;
        }
        if (a.kind != .assign) continue;
        const asn = a.data.assign;
        const vt = cvm.get(asn.target) orelse continue;
        if (mentionsName(asn.value) and !asn.bare_annot) {
            try self.writeIndent();
            try self.w("{s}_{s} = ", .{ class_name, asn.target });
            try self.emitCoerced(asn.value, vt, &scope);
            try self.ws(";\n");
        }
        if (!self.name_alias.contains(asn.target)) {
            try self.name_alias.put(asn.target, try std.fmt.allocPrint(self.arena, "{s}_{s}", .{ class_name, asn.target }));
            try aliased.append(self.arena, asn.target);
        }
        try scope.put(asn.target, vt);
    }
}

/// Box a concrete subclass instance expression into the polymorphic tagged
/// union `__ZyPoly_<base>{ .<Sub> = <expr> }`. The active variant is the
/// element's static class. Records the base so the union gets emitted.
pub fn emitPolyBox(self: *Codegen, base: []const u8, e: *Node, scope: *Scope) CodegenError!void {
    try self.m.recordPolyDispatch(base, "__init__"); // ensures the union is emitted
    const ety = self.typeOf(e);
    const sub: []const u8 = if (ety != null and ety.?.kind == .instance and !ety.?.is_polymorphic)
        ety.?.class_name
    else
        base;
    try self.w("__ZyPoly_{s}{{ .{s} = ", .{ base, sub });
    try self.emitExpr(e, scope);
    try self.ws(" }");
}

/// Emit the polymorphic tagged unions and their virtual method dispatchers for
/// every base recorded during body emission. A union variant exists for each
/// concrete subclass; each dispatcher switches on the active variant and calls
/// the concrete `Sub_method`, taking the receiver by pointer.
pub fn emitPolyUnions(self: *Codegen) CodegenError!void {
    // `print(obj)` sobre un valor polimórfico debe llamar al `__str__` de la
    // subclase concreta. Se registra como un despacho virtual más, para que lo
    // resuelva el mismo mecanismo que cualquier otro método, y la unión expone
    // `__zy_str_m`/`__zy_repr_m`, que es lo que el runtime busca al imprimir.
    {
        var bases = std.ArrayList([]const u8).empty;
        var it0 = self.m.poly_bases.keyIterator();
        while (it0.next()) |b| try bases.append(self.arena, b.*);
        for (bases.items) |base| {
            for ([_][]const u8{ "__str__", "__repr__" }) |dunder| {
                for (self.m.polySubclasses(base)) |sub| {
                    if (self.m.classMethod(sub, dunder) != null and polyTarget(self, base, sub, dunder) != null) {
                        try self.m.recordPolyDispatch(base, dunder);
                        break;
                    }
                }
            }
        }
    }
    var base_it = self.m.poly_bases.keyIterator();
    while (base_it.next()) |base_ptr| {
        const base = base_ptr.*;
        const subs = self.m.polySubclasses(base);
        // Union type: one payload field per concrete subclass.
        try self.w("const __ZyPoly_{s} = union(enum) {{\n", .{base});
        try self.ws("    const __zy_poly = true;\n");
        for (subs) |s| {
            try self.w("    {s}: *{s},\n", .{ s, s });
        }
        for ([_][]const u8{ "__str__", "__repr__" }) |dunder| {
            var any = false;
            for (subs) |sub| {
                if (self.m.classMethod(sub, dunder) != null and polyTarget(self, base, sub, dunder) != null) any = true;
            }
            if (!any) continue;
            const suffix = if (std.mem.eql(u8, dunder, "__str__")) "str" else "repr";
            // (What each class's gives, a text, as the bridge of one class
            // takes it: the dispatcher's may be a dynamic value.)
            try self.w("    fn __zy_{s}_m(self: @This()) []const u8 {{ return __zy_bridged_as([]const u8, __ZyPoly_{s}__{s}(@constCast(&self))); }}\n", .{ suffix, base, dunder });
        }
        // `sorted()` of its values: the `__lt__` of each one's class
        // (mono `polyInstance` dispatched it).
        if (self.m.poly_methods.contains(try std.fmt.allocPrint(self.arena, "{s}.__lt__", .{base})) or polyHas(self, base, "__lt__")) {
            const ps = polyDispatchParams(self, base, "__lt__");
            if (ps.len == 2) {
                try self.m.recordPolyDispatch(base, "__lt__");
                const tn = try types.zigTypeName(self.arena, ps[1].ty);
                try self.w("    fn __zy_lt_m(self: @This(), other: @This()) bool {{ return __zy_eq_result(__zy_bridged(__ZyPoly_{s}____lt__(@constCast(&self), __zy_conv_as({s}, other)))); }}\n", .{ base, tn });
            }
        }
        try self.ws("};\n\n");

        // Dispatchers: one per method recorded for this base. Resolve each
        // subclass's concrete method via the MRO and route the call to it.
        var m_it = self.m.poly_methods.keyIterator();
        while (m_it.next()) |key_ptr| {
            const key = key_ptr.*;
            const dot = std.mem.indexOfScalar(u8, key, '.') orelse continue;
            if (!std.mem.eql(u8, key[0..dot], base)) continue;
            const method = key[dot + 1 ..];
            if (std.mem.eql(u8, method, "__init__")) continue; // sentinel only
            try emitPolyDispatcher(self, base, method, subs);
        }
    }
}

/// The function a call of a method runs on `recv` (a method call, an
/// operator's dunder, `obj[k]`, `x in obj`), whose specialization the
/// monomorphizer chose (`mm`): for a value of a class or of any of its
/// subclasses (`__ZyPoly_<base>`), the dispatcher that runs the one of the
/// object's class; else that specialization. The receiver goes by pointer
/// (`emitReceiverPtr`); its other arguments go as `params` (`self` first)
/// take them. `raises`: whether it can raise.
pub const MethodCallee = struct { name: []const u8, raises: bool, params: []const mono.ParamBinding };
/// The hierarchy's object type of `t`: a polymorphic object, or one that
/// may be None.
pub fn polyOf(t0: ?*Type) ?*Type {
    const t1 = t0 orelse return null;
    const t = if (t1.kind == .optional) (t1.elem orelse return null) else t1;
    return if (t.kind == .instance and t.is_polymorphic and !t.is_class_ref) t else null;
}

pub fn methodCallee(self: *Codegen, recv: *Node, method: []const u8, mm: []const u8) CodegenError!MethodCallee {
    if (polyOf(self.typeOf(recv))) |t| {
        try self.m.recordPolyDispatch(t.class_name, method);
        return .{ .name = try std.fmt.allocPrint(self.arena, "__ZyPoly_{s}__{s}", .{ t.class_name, method }), .raises = polyDispatchRaises(self, t.class_name, method), .params = polyDispatchParams(self, t.class_name, method) };
    }
    return .{ .name = mm, .raises = exceptions.methodRaises(self, mm), .params = if (self.m.methodNamed(mm)) |mi| mi.params else &.{} };
}

/// What the dispatcher of `method` over `base`'s hierarchy runs for an
/// object of the class `sub`: the specialization the monomorphizer made of
/// it for the dispatchers (`instances.dispatchPoly`, recorded in
/// `hier_done`), whose parameters are the dispatcher's; another call's
/// specialization under the plain name `Sub_method` may take other types.
fn polyTarget(self: *Codegen, base: []const u8, sub: []const u8, method: []const u8) ?*const mono.MethodInstance {
    const key = std.fmt.allocPrint(self.arena, "{s}.{s}", .{ base, method }) catch return null;
    if (self.m.hier_done.get(key)) |made| for (made) |mn| if (self.m.methodNamed(mn)) |mi| {
        if (std.mem.eql(u8, mi.class_name, sub)) return mi;
    };
    const mangled = std.fmt.allocPrint(self.arena, "{s}_{s}", .{ sub, method }) catch return null;
    return self.m.methodNamed(mangled);
}

/// Whether the dispatcher of `method` over `base`'s hierarchy can raise: the
/// method of one of its classes can.
pub fn polyDispatchRaises(self: *Codegen, base: []const u8, method: []const u8) bool {
    for (self.m.polySubclasses(base)) |s| if (polyTarget(self, base, s, method)) |mi| if (exceptions.methodRaises(self, mi.mangled_name)) return true;
    return polyLacks(self, base, method);
}

/// Whether a class of `base`'s hierarchy has no `method` along its MRO
/// (`shapes[2].is_convex()` with only `Polygon` defining it): for an object
/// of that class the dispatcher raises AttributeError, as Python does.
/// Whether a class of `base`'s hierarchy has `method` (own or inherited).
fn polyHas(self: *Codegen, base: []const u8, method: []const u8) bool {
    for (self.m.polySubclasses(base)) |s| if (self.m.classMethod(s, method) != null) return true;
    return false;
}

pub fn polyLacks(self: *Codegen, base: []const u8, method: []const u8) bool {
    if (std.mem.eql(u8, method, "__str__") or std.mem.eql(u8, method, "__repr__")) return false;
    for (self.m.polySubclasses(base)) |s| if (self.m.classMethod(s, method) == null) return true;
    return false;
}

/// The parameters of the dispatcher of `method` over `base`'s hierarchy:
/// those of the methods it runs (one signature for a virtual call).
fn polyDispatchParams(self: *Codegen, base: []const u8, method: []const u8) []const mono.ParamBinding {
    for (self.m.polySubclasses(base)) |s| if (polyTarget(self, base, s, method)) |mi| if (mi.params.len > 0) return mi.params;
    return &.{};
}

fn emitPolyDispatcher(self: *Codegen, base: []const u8, method: []const u8, subs: [][]const u8) CodegenError!void {
    // Determine the return type from any subclass's resolved method instance.
    var ret_name: []const u8 = "void";
    const can_raise = polyDispatchRaises(self, base, method);
    var first_ret: ?[]const u8 = null;
    var mixed = false;
    for (subs) |s| if (polyTarget(self, base, s, method)) |mi| {
        ret_name = try self.retTypeName(mi.ret);
        if (first_ret) |fr| {
            if (!std.mem.eql(u8, fr, ret_name)) mixed = true;
        } else first_ret = ret_name;
    };
    // Overrides that return different types: a dynamic value.
    if (mixed) ret_name = "ZyAny";
    // The iterator protocol's `__next__` returns an optional (`?T`): keep
    // the outer optional on its polymorphic dispatcher too so every override
    // matches, while callers unwrap `?T` to `T` or StopIteration.
    const is_next = std.mem.eql(u8, method, "__next__");
    if (is_next) ret_name = try std.fmt.allocPrint(self.arena, "?{s}", .{ret_name});
    const params = polyDispatchParams(self, base, method);

    try self.w("fn __ZyPoly_{s}__{s}(self: *__ZyPoly_{s}", .{ base, method, base });
    // Extra params (beyond self).
    for (params, 0..) |p, i| {
        if (i == 0) continue;
        const tn = try types.zigTypeName(self.arena, p.ty);
        try self.w(", {s}: {s}", .{ try self.sanitizeIdent(p.name), tn });
    }
    if (can_raise) {
        try self.w(") __zy_RErr!{s} {{\n", .{ret_name});
    } else {
        try self.w(") {s} {{\n", .{ret_name});
    }
    try self.ws("    return switch (self.*) {\n");
    for (subs) |s| {
        // Each subclass had its (own or inherited) method specialized under its
        // own name when something dispatched it (mono `dispatchPoly`), so
        // call `Sub_method`.
        // La variante ya guarda el puntero al objeto: capturarla por
        // referencia daría un puntero al puntero.
        // A class whose MRO has no `__str__`/`__repr__` (only another
        // subclass does): the object's own, as `str()`/`repr()` give it.
        if ((std.mem.eql(u8, method, "__str__") or std.mem.eql(u8, method, "__repr__")) and self.m.classMethod(s, method) == null) {
            try self.w("        .{s} => |__v| __zy_conv_as({s}, __zy_{s}(__v)),\n", .{ s, ret_name, if (method[2] == 's') "str" else "repr" });
            continue;
        }
        // A class with no such method: AttributeError (`polyLacks`).
        if (self.m.classMethod(s, method) == null) {
            try self.w("        .{s} => |__v| {{ _ = __v; return __zy_raise(__ZY_ATTRIBUTE_ERROR, \"'{s}' object has no attribute '{s}'\"); }},\n", .{ s, ast.displayName(s), method });
            continue;
        }
        // An unconstructed/dead subclass whose method was never specialized
        // cannot be the active variant of this polymorphic union at runtime.
        const mi = polyTarget(self, base, s, method) orelse {
            try self.w("        .{s} => unreachable,\n", .{s});
            continue;
        };
        try self.w("        .{s} => |__v| ", .{s});
        if (mixed and is_next) try self.ws("if (") else if (mixed) try self.w("__zy_conv_as({s}, ", .{ret_name});
        // Not every override raises: `__zy_eu` makes each an error union.
        if (can_raise) try self.ws("try __zy_eu(");
        const target = mi.mangled_name;
        try self.w("{s}(__v", .{target});
        // (Each override's own parameter types: `name` text in one, of any
        // type in another.)
        for (params, 0..) |p, i| {
            if (i == 0) continue;
            try self.w(", __zy_native_arg(@TypeOf({s}), {d}, {s})", .{ target, i, try self.sanitizeIdent(p.name) });
        }
        // (An override with more parameters, all with defaults, than the
        // dispatcher's: `datetime.isoformat(sep, timespec)` under
        // `date.isoformat()`: their defaults.)
        if (mi.params.len > params.len)
            try self.ws(try tailDefaultsFrom(self, s, method, params.len, mi.mangled_name));
        try self.ws(")");
        if (can_raise) try self.ws(")");
        if (mixed and is_next) {
            try self.ws(") |__nx| ZyAny.from(__nx) else null,\n");
        } else try self.ws(if (mixed) "),\n" else ",\n");
    }
    try self.ws("    };\n}\n\n");
}

/// The defaults of a method's parameters after `self` (`, false, null` for
/// `__str__(self, eng=False, context=None)`), as code.
fn tailDefaults(self: *Codegen, class_name: []const u8, mname: []const u8) CodegenError![]const u8 {
    return tailDefaultsFrom(self, class_name, mname, 1, null);
}

/// The same from parameter `from` on, for the specialization `chosen`.
fn tailDefaultsFrom(self: *Codegen, class_name: []const u8, mname: []const u8, from: usize, chosen: ?[]const u8) CodegenError![]const u8 {
    const start = self.out.items.len;
    const NoArgs = struct { args: []const *Node = &.{}, kwargs: []const ast.KwArg = &.{} };
    var sc = Scope.init(self.arena);
    const saved = self.tail_chosen;
    self.tail_chosen = chosen;
    defer self.tail_chosen = saved;
    try @import("call/method_calls.zig").emitMethodTailArgs(self, class_name, mname, NoArgs{}, from, &sc);
    const text = try self.arena.dupe(u8, self.out.items[start..]);
    self.out.shrinkRetainingCapacity(start);
    return text;
}

/// Emit a class method as a free function `fn Class_method(self: *Class, ...) ret`.
pub fn emitMethod(self: *Codegen, mi: mono.MethodInstance) CodegenError!void {
    self.cur_params = mi.params;
    self.cur_body = mi.body;
    // The receiver is `self` in Zig whatever Python calls it (`this`, the
    // module object's `__zy_modself`); another parameter called `self`
    // (`_convert_for_comparison(self, other)` forwarded by a module object)
    // takes another name. Both through the aliases, for this method.
    const saved_alias = try self.snapshotAliases();
    defer self.restoreAliases(saved_alias);
    // Its own cells and narrowings, as a function's (`emitInstance`): what
    // the method emitted before captured by reference says nothing of this
    // one.
    const saved_cells = self.addr_taken;
    const saved_narrowed = self.narrowed;
    self.addr_taken = std.StringHashMap(void).init(self.arena);
    self.narrowed = std.StringHashMap(void).init(self.arena);
    defer {
        self.addr_taken = saved_cells;
        self.narrowed = saved_narrowed;
    }
    if (!mi.is_static and !mi.is_class) for (mi.params, 0..) |p, i| {
        if (i == 0) {
            if (!std.mem.eql(u8, p.name, "self")) try self.name_alias.put(p.name, "self");
        } else if (std.mem.eql(u8, p.name, "self")) try self.name_alias.put(p.name, "__zy_self_param");
    };
    try self.w("fn {s}(", .{mi.mangled_name});
    // A classmethod for a class made at run time (mono
    // `dynReceiverMethods`): its `cls` is a value, a parameter of its own.
    const cls_dyn = mi.is_class and !mi.is_static and mi.params.len > 0 and mi.params[0].ty.kind == .dynamic;
    var emitted: usize = 0;
    for (mi.params, 0..) |p, i| {
        // classmethod: the first param (cls) is implicit; omit it from the
        // generated signature without leaving a dangling comma.
        if (i == 0 and !mi.is_static and mi.is_class and !cls_dyn) continue;
        if (emitted > 0) try self.ws(", ");
        if (i == 0 and cls_dyn) {
            try self.w("{s}: ZyAny", .{try self.sanitizeIdent(p.name)});
        } else if (i == 0 and !mi.is_static) {
            // self is passed by pointer so mutations persist. Una clase por
            // valor no se modifica fuera de `__init__`, así que el resto de
            // sus métodos la reciben por valor.
            // (`self` bound again in the body, `self, other = f(self, other)`:
            // it arrives as `self__arg`, copied to a variable.)
            const sfx: []const u8 = if (codegen.Codegen.paramRebound(mi.body, p.name)) "__arg" else "";
            // A receiver of any type (an object of a class made at run time
            // that inherits the method: mono `dynReceiverMethods`).
            if (p.ty.kind == .dynamic) {
                try self.w("self{s}: ZyAny", .{sfx});
            } else if (isValueClass(self, mi.class_name) and !std.mem.eql(u8, mi.method_name, "__init__")) {
                try self.w("self{s}: {s}", .{ sfx, mi.class_name });
            } else {
                try self.w("self{s}: *{s}", .{ sfx, mi.class_name });
            }
        } else if (p.ty.kind == .instance and p.ty.is_class_ref) {
            // A class passed as a value: the struct type itself, as in
            // functions (codegen/mod/functions.zig).
            try self.w("comptime {s}: type", .{try self.sanitizeIdent(p.name)});
        } else {
            const tn = try types.zigTypeName(self.arena, p.ty);
            // Un parámetro que el cuerpo reasigna llega como `<nombre>__arg` y
            // se copia a una variable (los parámetros de Zig no se reasignan).
            if (codegen.Codegen.paramRebound(mi.body, p.name) or fnmod.noneDefaultOf(mparamsOf(self, mi), p.name, p.ty, mi.body, self) != null) {
                try self.w("{s}__arg: {s}", .{ self.name_alias.get(p.name) orelse p.name, tn });
            } else {
                try self.w("{s}: {s}", .{ try self.sanitizeIdent(p.name), tn });
            }
        }
        emitted += 1;
    }
    // The iterator protocol's __next__ returns an optional: `null` signals
    // StopIteration. Other methods keep their plain return type.
    const is_next = std.mem.eql(u8, mi.method_name, "__next__");
    const ret_name = if (is_next)
        try std.fmt.allocPrint(self.arena, "?{s}", .{try self.retTypeName(mi.ret)})
    else
        try self.retTypeName(mi.ret);
    const can_raise = exceptions.methodRaises(self, mi.mangled_name);
    const saved_can_raise = self.cur_can_raise;
    self.cur_can_raise = can_raise;
    if (can_raise) {
        try self.w(") __zy_RErr!{s} {{\n", .{ret_name});
    } else {
        try self.w(") {s} {{\n", .{ret_name});
    }
    self.indent = 1;
    if (self.m.classes.get(mi.class_name)) |cnode| if (@import("mod.zig").safeFile(cnode.file)) {
        try self.writeIndent();
        try self.ws("@setRuntimeSafety(true);\n");
    };
    const saved_self = self.cur_self_class;
    const saved_method = self.cur_method_class;
    const saved_method_name = self.cur_method_name;
    const saved_ret = self.cur_ret_type;
    const saved_next = self.cur_next_optional;
    const saved_dyn_recv = self.cur_dyn_recv;
    self.cur_dyn_recv = !mi.is_static and !mi.is_class and mi.params.len > 0 and mi.params[0].ty.kind == .dynamic;
    self.cur_self_class = mi.class_name;
    self.cur_method_class = mi.def_class;
    self.cur_method_name = mi.method_name;
    self.cur_ret_type = mi.ret;
    self.cur_next_optional = is_next;
    const saved_live = self.cur_exc_live;
    self.cur_exc_live = exceptions.isExcLive(self, mi.mangled_name);
    defer {
        self.cur_dyn_recv = saved_dyn_recv;
        self.cur_self_class = saved_self;
        self.cur_method_class = saved_method;
        self.cur_method_name = saved_method_name;
        self.cur_ret_type = saved_ret;
        self.cur_next_optional = saved_next;
        self.cur_can_raise = saved_can_raise;
        self.cur_exc_live = saved_live;
    }
    // Con `ZY_ALL_FRAMES` los métodos también llevan marco de traza, para que
    // el perfilador de memoria sepa cuál pidió cada reserva en vez de
    // apuntársela a la función con marco más cercana.
    // And a method an exception can come out of (it raises, divides,
    // indexes or calls), so the traceback shows it, as `in name`.
    const saved_frame = self.cur_has_frame;
    self.cur_has_frame = @import("mod.zig").all_frames or self.cur_can_raise or self.bodyDivides(mi.body) or bodyMayFail(mi.body);
    defer self.cur_has_frame = saved_frame;
    // A method of a class of an imported module: its frame and exceptions
    // carry the module's file, as a function's do.
    const mod_file: ?[]const u8 = if (mi.body.len > 0) ast.fileOf(mi.body[0]) else null;
    const saved_src = self.src_file;
    if (mod_file) |mf| self.src_file = mf;
    defer self.src_file = saved_src;
    // Zig's compile-time branch budget, as a function's (`functions.zig`):
    // a long method uses up the default thousand.
    try self.writeIndent();
    try self.ws("@setEvalBranchQuota(1000000);\n");
    // (`__new__` is `zy__new` after desugar `newMethods`.)
    const frame_name = if (std.mem.eql(u8, mi.method_name, "zy__new")) "__new__" else mi.method_name;
    const saved_line_var = self.cur_line_var;
    self.cur_line_var = null;
    defer self.cur_line_var = saved_line_var;
    if (self.cur_has_frame) {
        try self.emitFramePush(frame_name, mod_file);
        try self.writeIndent();
        try self.ws("defer __zy_pop();\n");
        if (self.cur_can_raise and @import("exceptions.zig").methodRecursionChecked(self, mi.body)) {
            try self.writeIndent();
            try self.ws("if (@as(i64, @intCast(__zy_depth)) > __zy_rec_limit) return __zy_raise(__ZY_RECURSION_ERROR, \"maximum recursion depth exceeded\");\n");
        }
    }
    for (mi.params, 0..) |p, i| {
        if (i == 0 and cls_dyn) continue;
        if (i == 0 and !mi.is_static) {
            if (!mi.is_class and codegen.Codegen.paramRebound(mi.body, p.name)) {
                try self.writeIndent();
                try self.ws("var self = self__arg;\n");
                try self.writeIndent();
                try self.ws("_ = &self;\n");
            }
            // The `cls` of a @classmethod is not in its signature: read as a
            // value (`getattr(cls, n)`, `f(cls)`), it is the class it runs
            // for, as the class's own name gives it.
            if (mi.is_class and self.blockUsesName(mi.body, p.name)) {
                const cn = if (p.ty.kind == .instance and p.ty.is_class_ref) p.ty.class_name else mi.class_name;
                try self.writeIndent();
                try self.w("const {s} = {s};\n", .{ try self.sanitizeIdent(p.name), try self.sanitizeIdent(cn) });
                try self.writeIndent();
                try self.w("_ = &{s};\n", .{try self.sanitizeIdent(p.name)});
            }
            continue;
        }
        if (!codegen.Codegen.paramRebound(mi.body, p.name) and fnmod.noneDefaultOf(mparamsOf(self, mi), p.name, p.ty, mi.body, self) == null) continue;
        const arg_base = self.name_alias.get(p.name) orelse p.name;
        // Bound again with another type: the variable's (mono's
        // paramVarType), the argument converted to it.
        if (codegen.Codegen.paramRebound(mi.body, p.name)) if (self.m.paramVarType(mi.body, p.name, p.ty)) |vt| {
            const vtn = try self.declTypeName(vt, null);
            if (try fnmod.paramCell(self, mi.body, p.name, vtn, arg_base)) continue;
            try self.writeIndent();
            try self.w("var {s}: {s} = __zy_conv_as({s}, {s}__arg);\n", .{ try self.sanitizeIdent(p.name), vtn, vtn, arg_base });
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{try self.sanitizeIdent(p.name)});
            continue;
        };
        const ptn = try types.zigTypeName(self.arena, p.ty);
        if (try fnmod.paramCell(self, mi.body, p.name, ptn, arg_base)) continue;
        try self.writeIndent();
        // A Python int the method binds again starts as a copy of its own
        // (as a function's: `functions.zig`): `x += v` grows it in place and
        // binding it again frees the old value, never the caller's.
        const own = if (codegen.Codegen.typeIsBoxedInt(p.ty) and codegen.Codegen.paramRebound(mi.body, p.name)) ".own()" else "";
        // An unresolved type (`anytype`) cannot be written: the argument's own.
        if (std.mem.eql(u8, ptn, "anytype")) {
            try self.w("var {s} = {s}__arg{s};\n", .{ try self.sanitizeIdent(p.name), arg_base, own });
        } else try self.w("var {s}: {s} = {s}__arg{s};\n", .{ try self.sanitizeIdent(p.name), ptn, arg_base, own });
        try self.writeIndent();
        try self.w("_ = &{s};\n", .{try self.sanitizeIdent(p.name)});
        try fnmod.ownedIntParamFree(self, mi.body, p.name, own.len != 0);
    }

    var scope = Scope.init(self.arena);
    for (mi.params) |p| {
        const vt = if (codegen.Codegen.paramRebound(mi.body, p.name)) self.m.paramVarType(mi.body, p.name, p.ty) orelse p.ty else p.ty;
        try scope.put(p.name, vt);
    }
    const saved_is_cm = self.cur_is_classmethod;
    self.cur_is_classmethod = mi.is_class and !mi.is_static and !cls_dyn;
    defer self.cur_is_classmethod = saved_is_cm;
    try self.putDeclaredGlobals(mi.body, &scope);
    try fnmod.emitNoneDefaults(self, mparamsOf(self, mi), mi.params, mi.body, &scope);
    // Discard parameters (including `self`) that the body never reads, so the
    // generated Zig does not error on unused parameters. The implicit `cls`
    // of a @classmethod is not part of the signature, so it is never discarded.
    for (mi.params, 0..) |p, i| {
        if (i == 0 and !mi.is_static and mi.is_class and !cls_dyn) continue;
        if (!self.blockUsesName(mi.body, p.name)) {
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{try self.sanitizeIdent(p.name)});
        } else if (!codegen.Codegen.paramRebound(mi.body, p.name) and fnmod.noneDefaultOf(mparamsOf(self, mi), p.name, p.ty, mi.body, self) == null) {
            // It may only be used in branches the type rules out (`None` in
            // this specialization, a decided `isinstance`: static_none.zig).
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{try self.sanitizeIdent(p.name)});
        }
    }
    var u64v = std.StringHashMap(void).init(self.arena);
    if (!codegen.debug_hooks) try @import("fastu64.zig").collectU64Locals(self, mi.body, &scope, &u64v);
    const saved_u64v = self.u64_vars;
    self.u64_vars = &u64v;
    defer self.u64_vars = saved_u64v;

    var fn_frees = std.StringHashMap(bool).init(self.arena);
    // (This method's own: one emitted meanwhile never touches them.)
    const saved_mv = self.int_moved_flags;
    self.int_moved_flags = .empty;
    defer self.int_moved_flags = saved_mv;
    const saved_bf = self.block_free_nodes;
    self.block_free_nodes = .empty;
    defer self.block_free_nodes = saved_bf;
    const saved_ef = self.err_free_names;
    self.err_free_names = .empty;
    defer self.err_free_names = saved_ef;
    try stmts.collectFnLocalFrees(self, mi.body, &fn_frees);
    const saved_fn_frees = self.fn_free_names;
    self.fn_free_names = &fn_frees;
    defer self.fn_free_names = saved_fn_frees;

    var str_caps = std.StringHashMap(void).init(self.arena);
    try @import("strbuild.zig").collect(self, mi.body, &str_caps);
    try @import("strbuild.zig").emitDecls(self, &str_caps);
    const saved_str_caps = self.str_caps;
    self.str_caps = &str_caps;
    defer self.str_caps = saved_str_caps;

    try stmts.markLateBound(self, mi.body);
    try stmts.emitBlock(self, mi.body, &scope);
    try self.emitFallOffGuard(mi.body, mi.ret);
    self.indent = 0;
    try self.ws("}\n");
}

/// Los puentes del runtime (imprimir, comparar, hashear) no pueden propagar
/// una excepción: si el método especial puede lanzar, la excepción termina el
/// programa con su traza, como haría sin un `except` que la recoja.
/// Whether `hash(obj)` is the TypeError: along the MRO, the first class
/// that says sets it. One that defines `__hash__` makes it hashable; one
/// that defines `__eq__` without it, or sets `__hash__ = None`, does not.
pub fn unhashable(self: *Codegen, class_name: []const u8) bool {
    for (self.m.mro(class_name)) |cn| {
        const node = self.m.classes.get(cn) orelse continue;
        const cd = node.data.class_def;
        for (cd.class_attrs) |ca| {
            if (ca.kind == .assign and ca.data.assign.target_node == null and std.mem.eql(u8, ca.data.assign.target, "__hash__"))
                return ca.data.assign.value.kind == .none_literal;
        }
        var eq = false;
        for (cd.methods) |m| {
            if (m.kind != .function_def) continue;
            if (std.mem.eql(u8, m.data.function_def.name, "__hash__")) return false;
            if (std.mem.eql(u8, m.data.function_def.name, "__eq__")) eq = true;
        }
        if (eq) return true;
    }
    return false;
}

fn bridgeCatch(self: *Codegen, class_name: []const u8, dunder: []const u8) ![]const u8 {
    const mangled = try std.fmt.allocPrint(self.arena, "{s}_{s}", .{ class_name, dunder });
    // `__zy_noerr` around the call already ends an exception there (the
    // emitted specialization may or may not raise).
    _ = mangled;
    return "";
}

const fnmod = @import("mod/functions.zig");
fn mparamsOf(self: *Codegen, mi: anytype) []const ast.Param {
    const m = self.m.classMethod(mi.def_class, mi.method_name) orelse return &.{};
    return m.data.function_def.params;
}


/// Whether a body calls something or indexes (where an exception may come
/// from). `calls`: any call counts (a method); else only calls of methods
/// (the program's functions are tracked by `frameFuncs`).
pub fn bodyMayFail(body: []*Node) bool {
    return bodyMayFailWith(body, true);
}
pub fn bodyMayFailWith(body: []*Node, calls: bool) bool {
    const F = struct {
        hit: bool = false,
        calls: bool,
        fn go(f: *@This(), n: *Node) void {
            if (f.hit) return;
            switch (n.kind) {
                .function_def, .class_def, .lambda_expr => return,
                .index, .raise_stmt, .assert_stmt => {
                    f.hit = true;
                    return;
                },
                .call => if (f.calls or n.data.call.callee.kind == .member) {
                    f.hit = true;
                    return;
                },
                else => {},
            }
            ast.forEachChild(n, f, go);
        }
    };
    var f = F{ .calls = calls };
    for (body) |st| F.go(&f, st);
    return f.hit;
}