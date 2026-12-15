// Expression emission: `emitExpr` and its supporting helpers (literals, unary
// ops, binary ops, slicing, f-strings, and the numeric coercions
// `emitCoerced`/`emitAsF64`/`emitAsI64`/`emitAsI128`/`emitAsZyInt`). Extracted
// from codegen/mod.zig as part of the Fase 0 (0.2) reorganization. These are
// free functions over `*Codegen`; the struct in mod.zig keeps thin delegating
// methods (so existing `self.emitExpr(...)` call sites across the sibling
// files keep working). Calls to helpers that remain on the struct go through
// `self.` (e.g. `self.typeOf`, `self.emitStmt`), and list/dict/set literal +
// comprehension emission is delegated to `coll.*`, calls to `call.emitCall`,
// and lambdas to `lambda.emitLambda`.
const std = @import("std");
const stdlib = @import("../stdlib/mod.zig");
const arrmod = @import("../stdlib/arrays.zig");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const unicode_names = @import("../unicode_names.zig");

const Node = ast.Node;
const Type = types.Type;
const codegen = @import("mod.zig");
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Scope = @import("scope.zig").Scope;
const coll = @import("collections.zig");
const call = @import("call.zig");
const exceptions = @import("exceptions.zig");
const lambda = @import("lambda.zig");
const stmt_mod = @import("stmt.zig");
const zigBinOp = @import("helpers.zig").zigBinOp;
const binDunder = @import("helpers.zig").binDunder;
/// Set while emitting the typed branch of an operation on an operand of no
/// known type (see `emitBinary`).
var g_anyop_inner = false;
const binReflectedDunder = @import("helpers.zig").binReflectedDunder;
const cmpDunder = @import("helpers.zig").cmpDunder;

/// Extract a compile-time integer constant from a node, handling bare integer
/// literals and a unary negation of one (negative literals parse as
/// `unary_op(neg, int_literal)`). Returns null for any other expression.
pub fn constIntOf(node: *Node) ?i128 {
    if (node.kind == .int_literal) return node.data.int_literal.value;
    if (node.kind == .unary_op and node.data.unary_op.op == .neg and
        node.data.unary_op.operand.kind == .int_literal)
    {
        return -node.data.unary_op.operand.data.int_literal.value;
    }
    return null;
}

var g_member_unwrap = false;

/// The declared type of the field `obj.attr` (`obj` a name of an instance).
fn memberFieldType(self: *Codegen, node: *Node, scope: *Scope) ?*Type {
    const tn = node.data.member.target;
    const ot = scope.lookup(tn.data.identifier.name) orelse self.typeOf(tn) orelse return null;
    const owner = if (ot.kind == .optional and ot.elem != null) ot.elem.? else ot;
    if (owner.kind != .instance or owner.is_class_ref) return null;
    const fm = self.m.class_fields.get(owner.class_name) orelse return null;
    return fm.get(node.data.member.name);
}

/// A call of the program's that takes new Python ints only to read them
/// (`freshness.intArgTemp`: `self.gen(out, d, xs_next(r))`): each one is
/// made first, the call runs, and then it is freed (unless the call gave
/// that very int back). Only when what comes before it in the call (the
/// receiver, the arguments before) is read with no effect of its own, so
/// that the order of evaluation is Python's.
fn emitCallFreeingIntArgs(self: *Codegen, node: *Node, scope: *Scope) CodegenError!bool {
    const fr = @import("stmt/freshness.zig");
    const c = node.data.call;
    if (c.args.len == 0) return false;
    if (c.callee.kind == .member and !fr.pureSimple(c.callee.data.member.target)) return false;
    var temps = std.ArrayList(usize).empty;
    var pure_so_far = true;
    for (c.args, 0..) |a, i| {
        const t = fr.intArgTemp(self, c, i);
        if (pure_so_far and t) try temps.append(self.arena, i);
        // (A temporary is made before the call, in its place among the
        // arguments: what follows it may be one too.)
        if (!fr.pureSimple(a) and !(pure_so_far and t)) pure_so_far = false;
    }
    if (temps.items.len == 0) return false;
    const id = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("__zia{d}: {{ ", .{id});
    for (temps.items) |i| {
        const nm = try std.fmt.allocPrint(self.arena, "__zia{d}_{d}", .{ id, i });
        try self.w("const {s}: ZyInt = ", .{nm});
        try emitExpr(self, c.args[i], scope);
        try self.ws("; ");
        try self.chain_temps.put(self.arena, c.args[i], nm);
    }
    const prev = self.int_args_skip;
    self.int_args_skip = node;
    try self.w("const __zir{d} = ", .{id});
    try emitExpr(self, node, scope);
    self.int_args_skip = prev;
    try self.ws("; ");
    for (temps.items) |i| {
        _ = self.chain_temps.remove(c.args[i]);
        try self.w("__zy_int_drop_any(__zia{d}_{d}, __zir{d}); ", .{ id, i, id });
    }
    try self.w("break :__zia{d} __zir{d}; }}", .{ id, id });
    return true;
}

pub fn emitExpr(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    if (self.chain_temps.get(node)) |t| return self.ws(t);
    if (node.kind == .call and self.int_args_skip != node and !@import("fastu64.zig").u64CallReady(self, node.data.call, scope)) {
        if (try emitCallFreeingIntArgs(self, node, scope)) return;
    }
    // (`x in c` whose keys' `__eq__`/`__hash__` may raise, or a built-in
    // running special methods that may (`sorted`, `str`), where that is
    // caught: the operation inside its bridge check.)
    if (self.bridge_skip != node and ((node.kind == .binary_op and try exceptions.inBridgeRaises(self, node, null)) or
        (node.kind == .call and try exceptions.bridgeCallRaises(self, node, null))))
    {
        if (try exceptions.wrapForAny(self)) |wr| {
            const n = self.tmp_counter;
            self.tmp_counter += 1;
            const prev = self.bridge_skip;
            self.bridge_skip = node;
            defer self.bridge_skip = prev;
            try self.w("{s}__zy_bridge_check_try(__zbi{d}: {{ __zy_bridge_enter(); break :__zbi{d} ", .{ wr.prefix, n, n });
            try emitExpr(self, node, scope);
            try self.w("; }}){s}", .{wr.suffix});
            return;
        }
    }
    if (self.int_clone_values.count() != 0 and self.int_clone_skip != node and self.int_clone_values.contains(node)) {
        const prev = self.int_clone_skip;
        self.int_clone_skip = node;
        defer self.int_clone_skip = prev;
        try self.ws("ZyInt.own(");
        try emitExpr(self, node, scope);
        return self.ws(")");
    }
    if (node.decided) |v| return emitDecided(self, node, v, scope);
    if (self.gen_wrap == node) {
        self.gen_wrap = null;
        const gt = self.typeOf(node).?;
        // Un generador cuyo cuerpo lanza: la excepción se propaga.
        if (exceptions.genRaises(self, gt)) {
            const wr = try exceptions.raiseWrap(self);
            try self.ws(wr.prefix);
            try self.ws("__zy_gen_list_try(");
            try emitExpr(self, node, scope);
            try self.ws(")");
            try self.ws(wr.suffix);
            return;
        }
        try self.w("__zy_list_copy({s}, ", .{try coll.elemTypeName(self, gt.elem.?)});
        try emitExpr(self, node, scope);
        try self.ws(")");
        return;
    }
    if (self.uses_arrays) {
        if (try codegen.arrgen.tryEmit(self, node, scope)) return;
    }
    switch (node.kind) {
        .int_literal => {
            if (self.nodeIsBoxedInt(node)) {
                try emitBoxedIntLiteral(self, node);
            } else {
                try self.ws(node.data.int_literal.text);
            }
        },
        .float_literal => {
            // Siempre f64: sin tipo, Zig pliega `0.1 + 0.2` con la precisión
            // de `comptime_float` (128 bits) y daba 0.3 en vez de
            // 0.30000000000000004. Un f64 conocido al compilar sigue
            // convirtiéndose solo donde hace falta un f32.
            const txt = node.data.float_literal.text;
            try self.w("@as(f64, {s})", .{txt});
        },
        .string_literal => {
            if (node.data.string_literal.is_bytes) {
                try self.ws("ZyBytes.fromSlice(");
                emitting_bytes_literal = true;
                defer emitting_bytes_literal = false;
                try self.emitStringLiteral(node.data.string_literal.value);
                try self.ws(")");
                return;
            }
            try self.emitStringLiteral(node.data.string_literal.value);
        },
        .bool_literal => {
            try self.ws(if (node.data.bool_literal.value) "true" else "false");
        },
        .identifier => {
            const nm = node.data.identifier.name;
            // The `Ellipsis` and `NotImplemented` names are singletons that map
            // to their pre-declared runtime values.
            if (std.mem.eql(u8, nm, "Ellipsis")) {
                try self.ws("__zy_Ellipsis");
                return;
            }
            if (std.mem.eql(u8, nm, "NotImplemented")) {
                try self.ws("__zy_NotImplemented");
                return;
            }
            // Una función usada como valor: su variante del enum `ZyFn`.
            if (self.m.fn_value_nodes.contains(node)) {
                try self.w("ZyFn.@\"{s}\"", .{nm});
                return;
            }
            // A built-in function or type as a value (`factory = list`).
            if (self.m.builtin_value_nodes.contains(node) and scope.lookup(nm) == null) {
                // (A type of `collections`, by its own name.)
                if (@import("../mono/collections.zig").which(nm)) |w| {
                    try self.w("__zy_builtin_type(\"{s}\")", .{w});
                    return;
                }
                try self.w("{s}(\"{s}\")", .{ if (@import("../pybuiltins.zig").isType(nm)) "__zy_builtin_type" else "__zy_builtin_fn", nm });
                return;
            }
            // A built-in exception class as a value (`cat = UserWarning`).
            if (scope.lookup(nm) == null) if (self.typeOf(node)) |t| if (t.kind == .instance and std.mem.eql(u8, t.class_name, "__ZyExcClass")) {
                if (exceptions.builtinMacro(nm)) |mac| {
                    try self.w("__ZyExcClass{{ .id = {s} }}", .{mac});
                    return;
                }
            };
            // Un atributo de módulo que se calcula al leerlo (`sys.argv`).
            if (std.mem.startsWith(u8, nm, "__zy_")) {
                if (stdlib.findSymbol(nm)) |m| if (m.attr) {
                    try self.w("{s}()", .{m.symbol});
                    return;
                };
            }
            // Inside a lambda body, captured variables live as struct fields.
            // Una celda de esta misma función se lee por `.*`.
            if (self.addr_taken.contains(nm) and !self.isCaptured(nm)) {
                // (As what the monomorphizer types it here, when the cell
                // holds a wider type: see the plain variable below.)
                if (!self.no_auto_unwrap) if (scope.lookup(nm)) |st| if (self.typeOf(node)) |nt| {
                    if (try readConversion(self, st, nt)) |tn| {
                        try self.w("__zy_conv_as({s}, {s}.*)", .{ tn, try self.sanitizeIdent(nm) });
                        return;
                    }
                };
                try self.w("{s}.*", .{try self.sanitizeIdent(nm)});
                return;
            }
            if (self.cur_captures) |caps| {
                if (caps.contains(nm)) {
                    // A variable of a generator (a field of its state) read
                    // as what the monomorphizer types it here, when the field
                    // is wider (it holds every binding of the name).
                    if (!self.no_auto_unwrap) if (self.cur_gen_types) |gt| if (gt.get(nm)) |ft| if (self.typeOf(node)) |nt| {
                        // (One that may be None, proven not None here, `if n:`:
                        // what it holds.)
                        // (A container whose items the node types otherwise,
                        // `{}` filled later: the container it holds, the same
                        // storage, `markers[mid] = o`.)
                        const same_container = ft.elem != null and ft.elem.?.kind == nt.kind and (nt.kind == .dict or nt.kind == .list or nt.kind == .set);
                        if (!self.captureIsPtr(nm) and ft.kind == .optional and ft.elem != null and nt.kind != .optional and nt.kind != .dynamic and nt.kind != .none and (ft.elem.?.eql(nt) or same_container)) {
                            try self.w("{s}.{s}.?", .{ self.capture_recv, try self.sanitizeIdent(nm) });
                            return;
                        }
                        if (!self.captureIsPtr(nm)) if (try readConversion(self, ft, nt)) |tn| {
                            try self.w("__zy_conv_as({s}, {s}.{s})", .{ tn, self.capture_recv, try self.sanitizeIdent(nm) });
                            return;
                        };
                    };
                    // A capture of a closure read as what the monomorphizer
                    // types it here, when the field (the variable's type
                    // where it was captured) is wider.
                    if (!self.no_auto_unwrap and self.cur_gen_types == null) if (scope.lookup(nm)) |ft| if (self.typeOf(node)) |nt| {
                        if (try readConversion(self, ft, nt)) |tn| {
                            try self.w("__zy_conv_as({s}, {s}.{s}{s})", .{ tn, self.capture_recv, try self.fieldIdent(nm), if (self.captureIsPtr(nm)) ".*" else "" });
                            return;
                        }
                    };
                    // Una captura por puntero (un `nonlocal`) se lee por `.*`.
                    // (A field, by its own name: the name rebound in the
                    // function around, `xs = tuple(xs)`, is no field.)
                    if (self.captureIsPtr(nm)) {
                        try self.w("{s}.{s}.*", .{ self.capture_recv, try self.fieldIdent(nm) });
                    } else {
                        try self.w("{s}.{s}", .{ self.capture_recv, try self.fieldIdent(nm) });
                    }
                    return;
                }
            }
            // The variable as the type the monomorphizer gives it at this
            // point when its declaration is wider (an optional a test proved
            // not None, a dynamic variable holding a known type here). Not a
            // container of other items: converting it would copy it, and the
            // copy would not be the same object. (A variable of the module
            // too: `_pat` after `if _pat is None: _pat = ...`.)
            if (self.isU64Var(nm)) {
                if (!self.no_auto_unwrap) if (scope.lookup(nm)) |st| if (self.typeOf(node)) |nt| {
                    if (try readConversion(self, st, nt)) |tn| {
                        try self.w("__zy_conv_as({s}, ZyInt.fromWord({s}))", .{ tn, try self.sanitizeIdent(nm) });
                        return;
                    }
                };
                try self.w("ZyInt.fromWord({s})", .{try self.sanitizeIdent(nm)});
                return;
            }
            if (!self.no_auto_unwrap) if (scope.lookup(nm) orelse (if (self.m.module_names.contains(nm)) self.m.moduleVarHint(nm) else null)) |st| if (self.typeOf(node)) |nt| {
                if (try readConversion(self, st, nt)) |tn| {
                    try self.w("__zy_conv_as({s}, {s})", .{ tn, try self.sanitizeIdent(nm) });
                    return;
                }
            };
            try self.ws(try self.sanitizeIdent(nm));
        },
        .binary_op => {
            try self.emitBinary(node, scope);
        },
        .unary_op => {
            const u = node.data.unary_op;
            // Instance unary operator overloading: __neg__ / __invert__.
            const uty = self.typeOf(u.operand);
            if (uty != null and uty.?.kind == .instance) {
                const udunder: ?[]const u8 = switch (u.op) {
                    .neg => "__neg__",
                    .bit_not => "__invert__",
                    .pos => "__pos__",
                    else => null,
                };
                if (udunder) |ud| {
                    if (self.m.classMethod(uty.?.class_name, ud) != null) {
                        // The specialization the monomorphizer chose.
                        if (node.target != null) {
                            const callee = try @import("classes.zig").methodCallee(self, u.operand, ud, try self.targetOf(node));
                            const wr: exceptions.RaiseWrap = if (callee.raises) try exceptions.raiseWrap(self) else .{};
                            try self.w("{s}{s}(", .{ wr.prefix, callee.name });
                            try self.emitReceiverPtr(u.operand, scope);
                            try self.w("){s}", .{wr.suffix});
                            return;
                        }
                        try emitDunder1(self, uty.?.class_name, ud, u.operand, scope);
                        return;
                    }
                }
            }
            // `+c` / `-c` of a dict: a Counter's counts, else the TypeError.
            if (uty != null and uty.?.kind == .dict and (u.op == .neg or u.op == .pos)) {
                const wrap = try exceptions.wrapFor(self, "TypeError");
                if (wrap) |wr| try self.w("({s}", .{wr.prefix});
                try self.ws(if (wrap != null) "__zy_dict_unary_try(" else "__zy_dict_unary(");
                try self.emitExpr(u.operand, scope);
                try self.w(", '{c}')", .{@as(u8, if (u.op == .neg) '-' else '+')});
                if (wrap) |wr| try self.w("{s})", .{wr.suffix});
                return;
            }
            // `-x` / `~x` of a machine integer, an exact `int`: in i128 when
            // that holds it, else as Python's int.
            if ((u.op == .neg or u.op == .bit_not) and uty != null and uty.?.kind == .int and !uty.?.int.boxed and self.nodeIsBoxedInt(node)) {
                if (wideBits(self, node, scope) != null) {
                    try self.ws("ZyInt.fromI128(");
                    try emitWide(self, node, scope);
                    try self.ws(")");
                } else {
                    try self.ws(if (u.op == .neg) "ZyInt.neg(__zy_zyint_of(" else "ZyInt.bit_not(__zy_zyint_of(");
                    try self.emitExpr(u.operand, scope);
                    try self.ws("))");
                }
                return;
            }
            switch (u.op) {
                .neg => {
                    if (uty != null and uty.?.kind == .dynamic) {
                        try self.ws("ZyAny.neg(");
                        try self.emitExpr(u.operand, scope);
                        try self.ws(")");
                    } else if (self.nodeIsBoxedInt(u.operand)) {
                        try self.ws("ZyInt.neg(");
                        try self.emitExpr(u.operand, scope);
                        try self.ws(")");
                    } else if (uty != null and uty.?.kind == .bool) {
                        // `-True` is the int `-1`.
                        try self.ws("ZyInt.fromI64(-@as(i64, @intFromBool(");
                        try self.emitExpr(u.operand, scope);
                        try self.ws(")))");
                    } else {
                        try self.ws("-");
                        try self.emitExpr(u.operand, scope);
                    }
                },
                .not => {
                    // Python `not x` applies truthiness then negates, so the
                    // operand may be any type (number, container, instance with
                    // `__bool__`/`__len__`, etc.), not just a bool.
                    try self.ws("!(");
                    try self.emitTruthy(u.operand, scope);
                    try self.ws(")");
                },
                .pos => {
                    // A number itself (`+True` is the int 1); a value of any
                    // type, by its kind (an object's `__pos__`).
                    if (uty != null and uty.?.kind == .dynamic) {
                        try self.ws("ZyAny.pos(");
                        try self.emitExpr(u.operand, scope);
                        try self.ws(")");
                    } else if (uty != null and uty.?.kind == .bool) {
                        try self.ws("ZyInt.fromI64(@as(i64, @intFromBool(");
                        try self.emitExpr(u.operand, scope);
                        try self.ws(")))");
                    } else {
                        try self.emitExpr(u.operand, scope);
                    }
                },
                .bit_not => {
                    if (uty != null and uty.?.kind == .dynamic) {
                        try self.ws("ZyAny.invert(");
                        try self.emitExpr(u.operand, scope);
                        try self.ws(")");
                    } else if (self.nodeIsBoxedInt(u.operand)) {
                        try self.ws("ZyInt.bit_not(");
                        try self.emitExpr(u.operand, scope);
                        try self.ws(")");
                    } else {
                        try self.ws("~");
                        try self.emitExpr(u.operand, scope);
                    }
                },
            }
        },
        .list => {
            try coll.emitList(self, node, scope);
        },
        .none_literal => {
            // `None` lowers to Zig's `null`; the variable/return type is an
            // optional `?T`, so `null` is the empty case.
            try self.ws("null");
        },
        .ellipsis_literal => {
            try self.ws("__zy_Ellipsis");
        },
        .index => {
            const idx = node.data.index;
            // `v[i]` of a SIMD vector.
            if (self.typeOf(idx.target)) |vt| if (vt.kind == .instance and vt.elem != null and std.mem.eql(u8, vt.class_name, "__ZyVec")) {
                const f32e = vt.elem.?.kind == .float and vt.elem.?.float.bits == 32;
                try self.ws(if (f32e) "(__zy_vec_get(" else "__zy_ll_py(__zy_vec_get(");
                try self.emitExpr(idx.target, scope);
                try self.ws(", ");
                try self.emitExpr(idx.index, scope);
                try self.ws("))");
                return;
            };
            // `p[i]` of a typed pointer (`zython.lowlevel`).
            if (self.typeOf(idx.target)) |pt| if (pt.kind == .instance and pt.elem != null and std.mem.eql(u8, pt.class_name, "__ZyPtr")) {
                const e = pt.elem.?;
                // (A float32 stays one: the monomorphizer types it so.)
                const conv: ?[]const u8 = if (e.kind == .int or (e.kind == .float and e.float.bits != 32)) "py" else null;
                if (conv != null) try self.ws("__zy_ll_py(");
                try self.ws("(");
                try self.emitExpr(idx.target, scope);
                try self.ws(").get(");
                try emitPtrIndex(self, idx.index, scope);
                try self.ws(")");
                if (conv != null) try self.ws(")");
                return;
            };
            // `xs[s]` con `s` un objeto `slice`: el corte que describe.
            if (self.typeOf(idx.index)) |it| if (it.kind == .slice) {
                const tt = self.typeOf(idx.target);
                const k = if (tt) |t| t.kind else .unknown;
                const n = self.tmp_counter;
                self.tmp_counter += 1;
                try self.w("__si{d}: {{ const __s{d} = ", .{ n, n });
                try self.emitExpr(idx.index, scope);
                try self.w("; break :__si{d} ", .{n});
                // A fixed tuple: sliced as a tuple of variable length.
                if (k == .tuple and tt.?.tuple_elems.len > 0) {
                    var same = true;
                    for (tt.?.tuple_elems) |e| if (!e.eql(tt.?.tuple_elems[0])) {
                        same = false;
                    };
                    const et = if (same) try types.zigTypeName(self.arena, tt.?.tuple_elems[0]) else "ZyAny";
                    try self.w("__zy_list_slice(__zy_tuple_from({s}, ", .{et});
                    try self.emitExpr(idx.target, scope);
                    try self.w("), __s{d}.start orelse std.math.maxInt(i64), __s{d}.stop orelse std.math.minInt(i64), __s{d}.step orelse 1); }}", .{ n, n, n });
                    return;
                }
                switch (k) {
                    .list => try self.ws("__zy_list_slice("),
                    .string => try self.ws("__zy_str_slice("),
                    .bytes => try self.ws("ZyBytes.fromSlice(__zy_slice("),
                    .bytearray => try self.ws("ZyBytearray.fromSlice(__zy_slice("),
                    .range => try self.ws("__zy_range_slice("),
                    // (A value of no fixed type: the slice of what it holds
                    // when it runs, as `x[a:b]` of one.)
                    .dynamic => try self.ws("__zy_any_slice("),
                    else => try self.ws("__zy_slice("),
                }
                try self.emitExpr(idx.target, scope);
                if (k == .bytes) try self.ws(".data");
                if (k == .bytearray) try self.ws(".items.items");
                try self.w(", __s{d}.start orelse std.math.maxInt(i64), __s{d}.stop orelse std.math.minInt(i64), __s{d}.step orelse 1)", .{ n, n, n });
                if (k == .bytes or k == .bytearray) try self.ws(")");
                try self.ws("; }");
                return;
            };
            // `t[i]` de un `time.struct_time`.
            if (self.typeOf(idx.target)) |st| if (st.kind == .instance and std.mem.eql(u8, st.class_name, "__ZyStructTime")) {
                try self.ws("__zy_st_item(");
                try self.emitExpr(idx.target, scope);
                try self.ws(", ");
                try self.emitAsI64(idx.index, scope);
                try self.ws(")");
                return;
            };
            // Indexar a través de un opcional (`self.lim[1]` con `self.lim`
            // de tipo `?(float, float)`): se desenvuelve —si es None, el
            // TypeError de Python— en un temporal con el tipo de dentro, y se
            // indexa ése.
            if (self.typeOf(idx.target)) |ot| if (ot.kind == .optional and ot.elem != null) {
                const payload = ot.elem.?;
                var tid: u32 = 0;
                for (self.store.types.items, 0..) |t, i| if (t == payload) {
                    tid = @intCast(i + 1);
                    break;
                };
                if (tid != 0) {
                    const n = self.tmp_counter;
                    self.tmp_counter += 1;
                    const tmp_name = try std.fmt.allocPrint(self.arena, "__zyopt{d}", .{n});
                    try self.w("(__zyoptb{d}: {{ const {s} = ", .{ n, tmp_name });
                    try emitUnwrapOrRaise(self, idx.target, scope, node.line, "is not subscriptable", false);
                    try self.w("; break :__zyoptb{d} ", .{n});
                    const id_node = try self.arena.create(Node);
                    id_node.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .type_id = tid, .data = .{ .identifier = .{ .name = tmp_name } } };
                    var inner = node.*;
                    inner.data.index.target = id_node;
                    var sc = Scope.initChild(self.arena, scope);
                    try sc.put(tmp_name, payload);
                    try emitExpr(self, &inner, &sc);
                    try self.ws("; })");
                    return;
                }
            };
            // Instance __getitem__: obj[key] -> Class___getitem__(&obj, key)
            var tgt_ty = self.typeOf(idx.target);
            // A variable declared as another kind of container than the node
            // says (a type left on the node by another specialization).
            if (idx.target.kind == .identifier) if (scope.lookup(idx.target.data.identifier.name)) |dt| {
                if ((dt.kind == .dict or dt.kind == .list) and tgt_ty != null and
                    (tgt_ty.?.kind == .dict or tgt_ty.?.kind == .list) and dt.kind != tgt_ty.?.kind) tgt_ty = dt;
                // (A variable of no known type here is declared as a value
                // of any type, `declTypeName`: indexed by the value.)
                if ((dt.kind == .dynamic or dt.kind == .unknown) and (tgt_ty == null or tgt_ty.?.kind == .unknown)) tgt_ty = try self.store.mkDynamic();
            };
            const gi_class: ?[]const u8 = if (tgt_ty != null and tgt_ty.?.kind == .instance) tgt_ty.?.class_name else null;
            if (gi_class != null and !(tgt_ty != null and tgt_ty.?.kind == .instance and tgt_ty.?.is_class_ref) and
                self.m.classes.contains(gi_class.?) and self.m.isClassAttrMutated(gi_class.?, "__getitem__"))
            {
                if (try exceptions.wrapForAny(self)) |wr| {
                    try self.ws(wr.prefix);
                    try self.ws("__zy_any_getitem_try(ZyAny.from(");
                    try self.emitExpr(idx.target, scope);
                    try self.ws("), ZyAny.from(");
                    try self.emitExpr(idx.index, scope);
                    try self.ws("))");
                    try self.ws(wr.suffix);
                    return;
                }
                try self.ws("ZyAny.from(");
                try self.emitExpr(idx.target, scope);
                try self.ws(").index(ZyAny.from(");
                try self.emitExpr(idx.index, scope);
                try self.ws("))");
                return;
            }
            if (gi_class != null and !(tgt_ty != null and tgt_ty.?.kind == .instance and tgt_ty.?.is_class_ref) and
                self.m.classMethod(gi_class.?, "__getitem__") != null)
            {
                const mm = try self.targetOf(node);
                const callee = try @import("classes.zig").methodCallee(self, idx.target, "__getitem__", mm);
                const wr: exceptions.RaiseWrap = if (callee.raises) try exceptions.raiseWrap(self) else .{};
                try self.w("{s}{s}(", .{ wr.prefix, callee.name });
                try self.emitReceiverPtr(idx.target, scope);
                try self.ws(", ");
                // The key as the specialization's parameter takes it (`key:
                // str`, reached with a key of no fixed type).
                const kt: ?*Type = if (callee.params.len > 1) callee.params[1].ty else null;
                try self.emitCoerced(idx.index, kt, scope);
                try self.w("){s}", .{wr.suffix});
                return;
            }
            const tk = if (tgt_ty) |t| t.kind else .unknown;
            // Un array de tamaño fijo se indexa como una secuencia de Zig.
            if (tk == .list and tgt_ty.?.fixed_len != null) {
                try self.emitExpr(idx.target, scope);
                try self.ws("[@intCast(");
                try self.emitAsI64(idx.index, scope);
                try self.ws(")]");
                return;
            }
            // Un valor dinámico resuelve el índice en ejecución: por posición si
            // es lista o string, por clave si es dict.
            // `for a, b in xs` with dynamic items: each one unpacked as Python
            // unpacks (by iterating it, the count checked).
            if (tk == .dynamic and idx.target.kind == .identifier and idx.index.kind == .int_literal) if (self.unpack_counts.get(idx.target.data.identifier.name)) |n| {
                const wr = (try exceptions.wrapForAny(self)) orelse exceptions.RaiseWrap{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
                try self.ws(wr.prefix);
                try self.ws("__zy_unpack_item_try(");
                try self.emitExpr(idx.target, scope);
                try self.w(", {d}, {d})", .{ idx.index.data.int_literal.value, n });
                try self.ws(wr.suffix);
                return;
            };
            if (tk == .dynamic) {
                // Capturable si el programa captura algo (IndexError,
                // KeyError, o lo que lance el `__getitem__` de un objeto).
                if (try exceptions.wrapForAny(self)) |wr| {
                    try self.ws(wr.prefix);
                    try self.ws("__zy_any_getitem_try(");
                    try self.emitExpr(idx.target, scope);
                    try self.ws(", ZyAny.from(");
                    try self.emitExpr(idx.index, scope);
                    try self.ws("))");
                    try self.ws(wr.suffix);
                    return;
                }
                try self.emitExpr(idx.target, scope);
                try self.ws(".index(ZyAny.from(");
                try self.emitExpr(idx.index, scope);
                try self.ws("))");
                return;
            }
            // A sequence indexed by a value of no fixed type, which may be a
            // `slice` object (`xs[i]`, mono types it any value): an item or
            // a part, when it runs.
            if (self.typeOf(idx.index)) |it| if (it.kind == .dynamic) switch (tk) {
                .list, .tuple, .string, .bytes, .bytearray => {
                    const wr = (try exceptions.wrapForAny(self)) orelse exceptions.RaiseWrap{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
                    try self.ws(wr.prefix);
                    try self.ws("__zy_any_getitem_try(ZyAny.from(");
                    try self.emitExpr(idx.target, scope);
                    try self.ws("), ");
                    try self.emitExpr(idx.index, scope);
                    try self.ws(")");
                    try self.ws(wr.suffix);
                    return;
                },
                else => {},
            };
            // Tuple indexing: Zig tuples require a comptime-known field index,
            // so a literal index becomes `tuple[N]` (negative wraps to len+N).
            if (tk == .tuple) {
                const n: i128 = @intCast(tgt_ty.?.tuple_elems.len);
                var fixed: ?usize = null;
                if (constIntOf(idx.index)) |v| {
                    const real = if (v < 0) v + n else v;
                    if (real >= 0 and real < n) fixed = @intCast(real);
                }
                if (fixed) |fi| {
                    try self.emitExpr(idx.target, scope);
                    try self.w("[{d}]", .{fi});
                    return;
                }
                // Un índice que se sabe al ejecutar: se elige el campo con un
                // `inline for` (IndexError si se sale); con tipos distintos,
                // el valor va dinámico.
                const rt0 = self.typeOf(node);
                const dyn = rt0 != null and rt0.?.kind == .dynamic;
                const wrap = try exceptions.wrapFor(self, "IndexError");
                if (wrap) |wr| try self.w("({s}", .{wr.prefix});
                try self.w("__zy_tuple_at{s}({s}, ", .{ if (wrap != null) "_try" else "", if (dyn) "true" else "false" });
                try self.emitExpr(idx.target, scope);
                try self.ws(", ");
                try self.emitAsI64(idx.index, scope);
                try self.ws(")");
                if (wrap) |wr| try self.w("{s})", .{wr.suffix});
                return;
            }
            // bytes / bytearray indexing -> a single byte (int).
            if (tk == .bytes or tk == .bytearray) {
                if (self.bce_proven_nodes.contains(node)) {
                    try self.ws("ZyInt.fromI64(");
                    if (tk == .bytearray) {
                        if (self.hoist_slices) |hm| if (idx.target.kind == .identifier) if (hm.get(idx.target.data.identifier.name)) |sv| {
                            try self.w("{s}[@intCast(", .{sv});
                            try self.emitAsI64(idx.index, scope);
                            try self.ws(")])");
                            return;
                        };
                        try self.ws("@constCast(&");
                        try self.emitExpr(idx.target, scope);
                        try self.ws(").items.items[@intCast(");
                        try self.emitAsI64(idx.index, scope);
                        try self.ws(")])");
                    } else {
                        try self.emitExpr(idx.target, scope);
                        try self.ws(".data[@intCast(");
                        try self.emitAsI64(idx.index, scope);
                        try self.ws(")])");
                    }
                    return;
                }
                const wrap = try exceptions.wrapFor(self, "IndexError");
                if (wrap == null and tk == .bytearray and idx.target.kind == .identifier) {
                    if (self.hoist_slices) |hm| if (hm.get(idx.target.data.identifier.name)) |sv| {
                        try self.w("ZyInt.fromI64(__zy_sl_get({s}, ", .{sv});
                        try self.emitAsI64(idx.index, scope);
                        try self.ws("))");
                        return;
                    };
                }
                if (wrap) |wr| try self.w("({s}", .{wr.prefix});
                try self.ws("@constCast(&");
                try self.emitExpr(idx.target, scope);
                try self.ws(if (wrap != null) ").getTry(" else ").get(");
                try self.emitAsI64(idx.index, scope);
                try self.ws(")");
                if (wrap) |wr| try self.w("{s})", .{wr.suffix});
                return;
            }
            // range object indexing -> int.
            if (tk == .range) {
                try self.emitExpr(idx.target, scope);
                try self.ws(".get(");
                try self.emitAsI64(idx.index, scope);
                try self.ws(")");
                return;
            }
            if (tk == .list) {
                // A native int list stores raw i64; as a value its element is a
                // Python int.
                if (self.nodeIsNativeIntList(idx.target)) {
                    try self.ws("ZyInt.fromI64(");
                    try emitNativeListRead(self, node, scope);
                    try self.ws(")");
                    return;
                }
                if (bceProven(self, idx.target, idx.index)) return emitBceElem(self, idx.target, idx.index, scope);
                if (self.bce_proven_nodes.contains(node)) {
                    if (self.hoist_slices) |hm| if (idx.target.kind == .identifier) if (hm.get(idx.target.data.identifier.name)) |sv| {
                        try self.w("{s}[@intCast(", .{sv});
                        try self.emitAsI64(idx.index, scope);
                        try self.ws(")]");
                        return;
                    };
                    try self.ws("@constCast(&");
                    try self.emitExpr(idx.target, scope);
                    try self.ws(").items.items[@intCast(");
                    try self.emitAsI64(idx.index, scope);
                    try self.ws(")]");
                    return;
                }
                // ZyList read: list.get(i) applies Python negative-index and
                // bounds semantics. `getTry` si un `except` puede recoger el
                // IndexError.
                const wrap = try exceptions.wrapFor(self, "IndexError");
                // El almacenamiento que el bucle sacó (stmt.hoistListSlices).
                if (wrap == null and idx.target.kind == .identifier) {
                    if (self.hoist_slices) |hm| if (hm.get(idx.target.data.identifier.name)) |sv| {
                        try self.w("__zy_sl_get({s}, ", .{sv});
                        try self.emitAsI64(idx.index, scope);
                        try self.ws(")");
                        return;
                    };
                }
                if (wrap) |wr| try self.w("({s}", .{wr.prefix});
                try self.ws("@constCast(&");
                try self.emitExpr(idx.target, scope);
                try self.ws(if (wrap != null) ").getTry(" else ").get(");
                try self.emitAsI64(idx.index, scope);
                try self.ws(")");
                if (wrap) |wr| try self.w("{s})", .{wr.suffix});
                return;
            }
            if (tk == .dict) {
                // ZyDict read: d[k] (KeyError con la clave si falta, o lo que
                // lance la fábrica de un defaultdict).
                const wrap = try exceptions.wrapForDictIndex(self, idx.target);
                // `{}[k]`: always the KeyError.
                if (idx.target.kind == .dict and idx.target.data.dict.entries.len == 0) {
                    try self.ws(if (wrap) |wr| wr.prefix else "");
                    try self.w("__zy_key_error_of{s}(", .{if (wrap != null) "_try" else ""});
                    try self.emitExpr(idx.index, scope);
                    try self.ws(")");
                    if (wrap) |wr| try self.ws(wr.suffix);
                    return;
                }
                // An item of no fixed type read as what the monomorphizer
                // knows it is (a dict used as a record, `best["sol"]`:
                // mono/record_dicts.zig): converted (checked) to it.
                const item_as: ?*Type = blk: {
                    const dt = self.typeOf(idx.target) orelse break :blk null;
                    const d2 = if (dt.kind == .optional and dt.elem != null) dt.elem.? else dt;
                    if (d2.kind != .dict or d2.elem == null or d2.elem.?.kind != .dynamic) break :blk null;
                    const nt = self.typeOf(node) orelse break :blk null;
                    if (nt.kind == .dynamic or nt.kind == .unknown or nt.kind == .void) break :blk null;
                    break :blk nt;
                };
                if (item_as) |t| try self.w("__zy_dyn_as({s}, ", .{try types.zigTypeName(self.arena, t)});
                defer if (item_as != null) self.ws(")") catch {};
                if (wrap) |wr| try self.w("({s}", .{wr.prefix});
                try self.ws("@constCast(&");
                try self.emitExpr(idx.target, scope);
                try self.ws(if (wrap != null) ").getTry(" else ").getOrKeyError(");
                // La clave, en el tipo de las claves del dict (un dict de
                // claves dinámicas leído con un entero).
                // The declared variable's own type first: another
                // specialization may have left a different one on the node.
                const decl_t: ?*Type = if (idx.target.kind == .identifier) scope.lookup(idx.target.data.identifier.name) else null;
                const kt = if (decl_t != null and decl_t.?.kind == .dict) decl_t.?.key else if (self.typeOf(idx.target)) |dt| dt.key else null;
                const hk = try coll.hashedOpen(self, self.typeOf(idx.index));
                if (kt != null and kt.?.kind == .dynamic) {
                    try self.emitCoerced(idx.index, kt, scope);
                } else {
                    // Pass the lookup key directly to `getOrKeyError`/`getTry`:
                    // `ZyDict.keyIn` -> `__zy_key_as` handles cross-type numeric
                    // keys (`{1: "a"}[1.0]`, `True`, `1+0j`), tuples, optionals,
                    // custom `__eq__`, and raises KeyError on mismatched types.
                    try self.emitExpr(idx.index, scope);
                }
                try coll.hashedClose(self, hk, "dict key");
                try self.ws(")");
                if (wrap) |wr| try self.w("{s})", .{wr.suffix});
                return;
            }
            // String indexing yields a 1-char string (Python has no char type),
            // so emit a 1-byte subslice `s[i..i+1]` with Python index semantics.
            if (tk == .string) {
                const wrap = try exceptions.wrapFor(self, "IndexError");
                if (wrap) |wr| try self.w("({s}", .{wr.prefix});
                try self.ws(if (wrap != null) "__zy_str_at_try(" else "__zy_str_at(");
                try self.emitExpr(idx.target, scope);
                try self.ws(", ");
                try self.emitAsI64(idx.index, scope);
                try self.ws(")");
                if (wrap) |wr| try self.w("{s})", .{wr.suffix});
                return;
            }
            // Negative or runtime index on raw slices uses runtime helper
            // for Python semantics.
            try self.emitExpr(idx.target, scope);
            try self.ws("[@intCast(__zy_index(");
            try self.emitExpr(idx.index, scope);
            try self.ws(", ");
            try self.emitExpr(idx.target, scope);
            try self.ws(".len))]");
        },
        .slice => {
            // Una tupla fija con límites constantes: las posiciones elegidas.
            if (self.typeOf(node.data.slice.target)) |tt| if (tt.kind == .tuple) {
                if (try @import("../tupleslice.zig").indices(self.arena, tt.tuple_elems.len, node.data.slice)) |ix| {
                    const n = self.tmp_counter;
                    self.tmp_counter += 1;
                    try self.w("__ts{d}: {{ const __t{d} = ", .{ n, n });
                    try self.emitExpr(node.data.slice.target, scope);
                    try self.w("; _ = &__t{d}; break :__ts{d} .{{", .{ n, n });
                    for (ix, 0..) |k, i| {
                        if (i > 0) try self.ws(", ");
                        try self.w("__t{d}[{d}]", .{ n, k });
                    }
                    try self.ws("}; }");
                    return;
                }
            };
            try emitSlice(self, node, scope);
        },
        .tuple => {
            // Tuples lower to anonymous Zig tuples.
            try self.ws(".{");
            for (node.data.tuple.elements, 0..) |e, i| {
                if (i > 0) try self.ws(", ");
                try self.emitExpr(e, scope);
            }
            try self.ws("}");
        },
        .dict => {
            try coll.emitDictLiteral(self, node, scope);
        },
        .set => {
            try coll.emitSetLiteral(self, node, scope);
        },
        .list_comp => {
            try coll.emitListComp(self, node, scope);
        },
        .set_comp => {
            try coll.emitSetComp(self, node, scope);
        },
        .dict_comp => {
            try coll.emitDictComp(self, node, scope);
        },
        .member => {
            // `s.start` / `s.stop` / `s.step` of a slice object: its machine
            // field as Python's int or None.
            if (self.typeOf(node.data.member.target)) |st| if (st.kind == .slice) {
                const sn = node.data.member.name;
                if (std.mem.eql(u8, sn, "start") or std.mem.eql(u8, sn, "stop") or std.mem.eql(u8, sn, "step")) {
                    try self.ws("__zy_slice_part((");
                    try self.emitExpr(node.data.member.target, scope);
                    try self.w(").{s})", .{sn});
                    return;
                }
            };
            // An attribute of a name of no known type here (a lambda's
            // parameter, `anytype`: `key=lambda a: len(a.path)` called with
            // objects or with values of any type): chosen when compiling by
            // what it is, a field or `getattr`.
            if (!self.store_target and node.data.member.target.kind == .identifier) if (scope.lookup(node.data.member.target.data.identifier.name)) |lt| if (lt.kind == .unknown) {
                try self.ws("__zy_member_of(");
                try self.emitExpr(node.data.member.target, scope);
                try self.w(", \"{s}\")", .{node.data.member.name});
                return;
            };
            // A special attribute a built-in value does not have (`xs.__name__`,
            // `d.__dataclass_params__`, in a branch that never runs for it):
            // Python's AttributeError when it runs.
            if (try emitBuiltinNoAttr(self, node, scope)) return;
            // `type(x).__name__`: the name of the type, a text (as mono has it).
            if (ast.isTypeNameAccess(node) and !std.mem.eql(u8, node.data.member.name, "__module__") and scope.lookup("type") == null) {
                try call.emitTypeName(self, node.data.member.target.data.call.args[0], scope);
                return;
            }
            // `type(x).__module__`: where the type lives (a text too, before
            // any other reading of an attribute of a dynamic value).
            if (ast.isTypeNameAccess(node) and scope.lookup("type") == null) {
                const x = node.data.member.target.data.call.args[0];
                const at = self.typeOf(x);
                if (at != null and at.?.kind == .instance and self.m.classes.contains(at.?.class_name)) {
                    const cn = self.m.classes.get(at.?.class_name).?;
                    try self.w("@as([]const u8, \"{s}\")", .{cn.data.class_def.py_module});
                } else {
                    // (Anything else: its type's, when it runs: `builtins`
                    // for a built-in value, `json.decoder` for a caught
                    // `JSONDecodeError`, `collections` for a deque.)
                    try self.ws("__zy_str(__zy_getattr(__zy_type_of_any(ZyAny.from(");
                    try self.emitExpr(x, scope);
                    try self.ws(")), \"__module__\"))");
                }
                return;
            }
            // A method taken as a value: bound to its receiver (not a field
            // that holds one).
            // (A bound method a class variable holds, `_counter =
            // itertools.count().__next__`: its own receiver, not the object
            // it is read through.)
            if (self.typeOf(node)) |bt| if (bt.kind == .bound and !memberIsField(self, node) and
                (if (self.typeOf(node.data.member.target)) |tt| bt.elem == null or tt.eql(bt.elem.?) or tt.kind == .dynamic or (tt.kind == .optional and tt.elem != null and tt.elem.?.eql(bt.elem.?)) else true))
            {
                try self.w("{s}{{ .__self__ = ", .{try types.zigTypeName(self.arena, bt)});
                try self.emitCoerced(node.data.member.target, bt.elem.?, scope);
                return self.ws(" }");
            };
            // A bound method's receiver and name; its other attributes
            // (`__func__`), those of it as a dynamic value (`__ZyBound`).
            if (self.typeOf(node.data.member.target)) |tt| if (tt.kind == .bound) {
                const an = node.data.member.name;
                if (std.mem.eql(u8, an, "__self__")) {
                    try self.ws("(");
                    try self.emitExpr(node.data.member.target, scope);
                    return self.ws(").__self__");
                }
                if (std.mem.eql(u8, an, "__name__")) return self.w("@as([]const u8, \"{s}\")", .{tt.class_name});
                try self.ws("__zy_getattr(ZyAny.from(");
                try self.emitExpr(node.data.member.target, scope);
                return self.w("), \"{s}\")", .{an});
            };
            // `C.m` (`cls.m`) read as a value, or a function of no receiver
            // through an object (`obj.sm`): the class's function through
            // `__get__`, as `getattr(C, "m")` gives it — unless mutated at
            // runtime (then `classAttrAtRuntime`/`objClassAttrAtRuntime` reads
            // the live namespace below).
            if (self.typeOf(node.data.member.target)) |tt| if (tt.kind == .instance and self.m.classes.contains(tt.class_name) and
                (tt.is_class_ref or self.m.isStaticMethod(tt.class_name, node.data.member.name)) and
                !self.m.isMethodMutated(tt.class_name, node.data.member.name, tt.is_class_ref, tt.is_polymorphic))
            {
                if (try emitClassFnValue(self, node, tt, scope)) return;
            };
            // A field proven not None here (`if obj.attr is not None:`) that
            // mono typed as its content: `obj.attr.?`.
            if (!g_member_unwrap and node.data.member.target.kind == .identifier and self.narrowed.count() != 0) if (self.typeOf(node)) |nt| {
                if (nt.kind != .optional and nt.kind != .none and nt.kind != .unknown and nt.kind != .dynamic) {
                    const key = try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ node.data.member.target.data.identifier.name, node.data.member.name });
                    if (self.narrowed.contains(key)) if (memberFieldType(self, node, scope)) |ft| if (ft.kind == .optional) {
                        g_member_unwrap = true;
                        defer g_member_unwrap = false;
                        try self.ws("(");
                        try self.emitExpr(node, scope);
                        try self.ws(").?");
                        return;
                    };
                }
            };
            // `xs[i].attr` with `xs` a list that never receives an element:
            // it is empty, so the index raises IndexError before the
            // attribute is read. Evaluate the index (it raises), and stand
            // in a value of the attribute's type that is never used.
            if (node.data.member.target.kind == .index) {
                const lt = self.typeOf(node.data.member.target.data.index.target);
                if (lt != null and lt.?.kind == .list and (lt.?.elem == null or lt.?.elem.?.kind == .unknown)) {
                    const at = self.typeOf(node);
                    // Without a type of its own (the class is never known), a
                    // `bool`: these reads sit in conditions.
                    const tn = if (at == null or at.?.kind == .unknown) "bool" else try self.declTypeName(at.?, null);
                    try self.ws("(blk: { _ = &(");
                    try self.emitExpr(node.data.member.target, scope);
                    try self.w("); break :blk __zy_zero_of({s}); }})", .{tn});
                    return;
                }
            }
            // A name holding a value of no fixed type here (another
            // specialization typed the shared node as an object): the
            // attribute by name.
            if (node.data.member.target.kind == .identifier) if (scope.lookup(node.data.member.target.data.identifier.name)) |st| {
                const dyn_here = st.kind == .dynamic or (st.kind == .optional and st.elem != null and st.elem.?.kind == .dynamic);
                const nt = self.typeOf(node.data.member.target);
                // (A caught exception keeps its own path.)
                const exc_obj = nt != null and nt.?.kind == .instance and @import("../mono/classes.zig").isExceptionClass(self.m, nt.?.class_name);
                if (dyn_here and !exc_obj and nt != null and (nt.?.kind == .instance or nt.?.kind == .optional)) {
                    const can_raise = self.cur_can_raise or self.cur_try_label != null;
                    const wrap: exceptions.RaiseWrap = if (can_raise) try exceptions.raiseWrap(self) else .{};
                    // (In the type the read has where it is used: the field's,
                    // `ctx.exception.needed`.)
                    const rt = self.typeOf(node);
                    const conv = rt != null and rt.?.kind != .dynamic and rt.?.kind != .unknown and rt.?.kind != .void;
                    if (conv) try self.w("__zy_conv_as({s}, ", .{try self.declTypeName(rt.?, null)});
                    try self.w("({s}__zy_getattr{s}(ZyAny.from(", .{ wrap.prefix, if (can_raise) "_try" else "" });
                    const saved_nau = self.no_auto_unwrap;
                    self.no_auto_unwrap = true;
                    try self.emitExpr(node.data.member.target, scope);
                    self.no_auto_unwrap = saved_nau;
                    try self.w("), \"{s}\"){s})", .{ node.data.member.name, wrap.suffix });
                    if (conv) try self.ws(")");
                    return;
                }
            };
            // `KeyError.__mro__` / `__bases__` of a built-in exception class.
            if (node.data.member.target.kind == .identifier and
                (std.mem.eql(u8, node.data.member.name, "__mro__") or std.mem.eql(u8, node.data.member.name, "__bases__")))
            mro: {
                const en = node.data.member.target.data.identifier.name;
                if (self.m.classes.contains(en) or scope.lookup(en) != null) break :mro;
                const excn = @import("../excnames.zig");
                if (!std.mem.eql(u8, en, "BaseException") and excn.builtinParent(en) == null) break :mro;
                try self.ws("__zy_builtin_class_tuple(&[_][]const u8{ ");
                if (std.mem.eql(u8, node.data.member.name, "__mro__")) {
                    var cur: ?[]const u8 = en;
                    while (cur) |c| : (cur = excn.builtinParent(c)) try self.w("\"{s}\", ", .{c});
                    try self.ws("\"object\"");
                } else {
                    try self.w("\"{s}\"", .{excn.builtinParent(en) orelse "object"});
                }
                try self.ws(" })");
                return;
            }
            // Built-in object attribute (`d.year`).
            const bo_ty = self.typeOf(node.data.member.target);
            // `obj.__class__` of an object of the runtime: `type(obj)`.
            if (bo_ty != null and bo_ty.?.kind == .instance and !bo_ty.?.is_class_ref and std.mem.startsWith(u8, bo_ty.?.class_name, "__Zy") and
                !std.mem.eql(u8, bo_ty.?.class_name, "__ZyExcVal") and !self.m.classes.contains(bo_ty.?.class_name) and
                std.mem.eql(u8, node.data.member.name, "__class__"))
            {
                const n = self.tmp_counter;
                self.tmp_counter += 1;
                try self.w("(__rtc{d}: {{ const __tq{d} = ", .{ n, n });
                try self.emitExpr(node.data.member.target, scope);
                try self.w("; break :__rtc{d} __zy_rt_type(__tq{d}); }})", .{ n, n });
                return;
            }
            // An attribute of a function value (a nested def, a lambda, a
            // function of the module): its own, or its specials as defined.
            if (try @import("fattrs.zig").emitRead(self, node, scope)) return;
            // `C.__name__` (también `cls.__name__` en un @classmethod) y
            // `obj.__class__.__name__`: el nombre de la clase.
            if (bo_ty != null and bo_ty.?.kind == .instance and self.m.classes.contains(bo_ty.?.class_name)) {
                const an = node.data.member.name;
                const is_ref = bo_ty.?.is_class_ref;
                // `C.__mro__` / `C.__bases__`: tuples of type objects.
                if (is_ref and (std.mem.eql(u8, an, "__mro__") or std.mem.eql(u8, an, "__bases__"))) {
                    // (The class objects themselves, with their tables:
                    // `C.__bases__[0].__doc__`, its methods.)
                    try self.ws("__zy_class_objs_tuple(.{ ");
                    if (std.mem.eql(u8, an, "__mro__")) {
                        // (A built-in class of the MRO, `Exception`: by its name.)
                        for (self.m.mro(bo_ty.?.class_name)) |cn| {
                            if (self.m.classes.contains(cn)) try self.w("{s}, ", .{cn}) else try self.w("\"{s}\", ", .{Codegen.displayName(cn)});
                        }
                        try self.ws("\"object\"");
                    } else {
                        const cd = self.m.classes.get(bo_ty.?.class_name).?.data.class_def;
                        var any = false;
                        for (cd.bases) |b| if (self.m.classes.contains(b)) {
                            try self.w("{s}, ", .{b});
                            any = true;
                        };
                        if (!any) try self.ws("\"object\"");
                    }
                    try self.ws(" })");
                    return;
                }
                const text: ?[]const u8 = if (is_ref and (std.mem.eql(u8, an, "__name__") or std.mem.eql(u8, an, "__qualname__")))
                    Codegen.displayName(bo_ty.?.class_name)
                else if (is_ref and std.mem.eql(u8, an, "__module__"))
                    (if (self.m.classes.get(bo_ty.?.class_name)) |cn| cn.data.class_def.py_module else "__main__")
                else if (!is_ref and std.mem.eql(u8, an, "__class__"))
                    // La clase como valor: su repr (como `type(obj)`).
                    try std.fmt.allocPrint(self.arena, "<class '{s}.{s}'>", .{ if (self.m.classes.get(bo_ty.?.class_name)) |cn| cn.data.class_def.py_module else "__main__", Codegen.displayName(bo_ty.?.class_name) })
                else
                    null;
                if (text) |t| {
                    // Las variables locales que nombra la expresión cuentan como
                    // usadas (`self.__class__.__name__`, `cls.__name__`).
                    var locals = std.ArrayList([]const u8).empty;
                    collectLocalIdents(node.data.member.target, scope, &locals, self.arena);
                    if (locals.items.len == 0) {
                        try self.w("@as([]const u8, \"{s}\")", .{t});
                    } else {
                        const n = self.tmp_counter;
                        self.tmp_counter += 1;
                        try self.w("__cn{d}: {{ ", .{n});
                        for (locals.items) |l| try self.w("_ = &{s}; ", .{try self.sanitizeIdent(l)});
                        try self.w("break :__cn{d} @as([]const u8, \"{s}\"); }}", .{ n, t });
                    }
                    return;
                }
            }
            // `d.default_factory` of a `defaultdict`.
            if (bo_ty != null and bo_ty.?.kind == .dict and std.mem.eql(u8, node.data.member.name, "default_factory")) {
                try self.ws("__zy_dd_factory(@constCast(&");
                try self.emitExpr(node.data.member.target, scope);
                try self.ws("))");
                return;
            }
            // `d.maxlen` de un `deque`.
            if (bo_ty != null and bo_ty.?.kind == .list and std.mem.eql(u8, node.data.member.name, "maxlen")) {
                try self.ws("@constCast(&");
                try self.emitExpr(node.data.member.target, scope);
                try self.ws(").maxlenOpt()");
                return;
            }
            // `x.campo` con `x` dinámico: por su tabla en ejecución. También
            // un nombre declarado dinámico que aquí tiene un tipo de valor
            // integrado (`size.__index__` con `size` un int en esta rama):
            // lo que guarda la variable es el valor dinámico.
            const held_dyn = node.data.member.target.kind == .identifier and bo_ty != null and bo_ty.?.kind != .instance and
                (if (scope.lookup(node.data.member.target.data.identifier.name)) |st| st.kind == .dynamic else false);
            if (bo_ty != null and (bo_ty.?.kind == .dynamic or held_dyn)) {
                // (A property's getter that raises: what it raises goes up.)
                const wrap = if ((self.cur_can_raise or self.cur_try_label != null) and exceptions.dynPropRaises(self, node.data.member.name))
                    try exceptions.raiseWrap(self)
                else
                    try exceptions.wrapFor(self, "AttributeError");
                if (wrap) |wr| try self.ws(wr.prefix);
                try self.w("__zy_getattr{s}(ZyAny.from(", .{if (wrap != null) "_try" else ""});
                try self.emitExpr(node.data.member.target, scope);
                try self.w("), \"{s}\")", .{node.data.member.name});
                if (wrap) |wr| try self.ws(wr.suffix);
                return;
            }
            // `C.__dict__`: the class's own namespace (its variables and
            // methods), as a dict.
            if (std.mem.eql(u8, node.data.member.name, "__dict__") and bo_ty != null and
                bo_ty.?.kind == .instance and bo_ty.?.is_class_ref)
            {
                if (self.m.classes.get(bo_ty.?.class_name)) |cnode| {
                    try emitClassDict(self, bo_ty.?.class_name, cnode);
                    return;
                }
            }
            // `obj.__dict__`: como `vars(obj)` (reflect.zig).
            if (std.mem.eql(u8, node.data.member.name, "__dict__") and bo_ty != null and
                bo_ty.?.kind == .instance and !bo_ty.?.is_class_ref)
            {
                return @import("reflect.zig").emitVars(self, node.data.member.target, scope);
            }
            // Un atributo propio del objeto (la clase no lo declara). Si la
            // clase define `__getattr__`, es él quien responde (abajo).
            // (Of an object that may be None too: `_default_root.call(...)`.)
            const ga_ty: ?*Type = if (bo_ty) |t| (if (t.kind == .optional and t.elem != null) t.elem.? else t) else null;
            const has_getattr = ga_ty != null and ga_ty.?.kind == .instance and !ga_ty.?.is_class_ref and
                ((self.classDefinesDunder(ga_ty.?.class_name, "__getattr__") and
                    !(self.cur_method_name != null and std.mem.eql(u8, self.cur_method_name.?, "__getattr__"))) or
                    (self.classDefinesDunder(ga_ty.?.class_name, "__getattribute__") and
                        !(self.cur_method_name != null and std.mem.eql(u8, self.cur_method_name.?, "__getattribute__"))));
            // `C.x` that the class keeps when the program runs (or no class
            // of its MRO declares): its namespace, along the MRO.
            if (!self.store_target and self.classAttrAtRuntime(node.data.member.target, node.data.member.name)) {
                const wrap = try exceptions.wrapFor(self, "AttributeError");
                const nt = self.typeOf(node);
                const conv = nt != null and nt.?.kind != .dynamic and nt.?.kind != .unknown;
                if (conv) try self.w("__zy_dyn_as({s}, ", .{try types.zigTypeName(self.arena, nt.?)});
                if (wrap) |wr| try self.ws(wr.prefix);
                try self.w("__zy_class_getattr{s}(__zy_class_obj(", .{if (wrap != null) "_try" else ""});
                try self.emitExpr(node.data.member.target, scope);
                try self.w("), \"{s}\")", .{node.data.member.name});
                if (wrap) |wr| try self.ws(wr.suffix);
                if (conv) try self.ws(")");
                return;
            }
            // `cls.x` in a classmethod specialized for a class that has no
            // `x` (an abstract base): Python's AttributeError there.
            if (node.data.member.target.kind == .identifier and
                std.mem.eql(u8, node.data.member.target.data.identifier.name, "cls") and (self.cur_is_classmethod or !clsIsParam(self)) and
                self.isXattr(node.data.member.target, node.data.member.name))
            {
                try self.w("(__zcls: {{ __zy_raise(__ZY_ATTRIBUTE_ERROR, \"type object has no attribute '{s}'\") catch {{}}; __zy_unhandled(); break :__zcls undefined; }})", .{node.data.member.name});
                return;
            }
            // `e.errno` of a class derived from OSError that does not set it:
            // OSError's, read from the object's `args`.
            if (bo_ty != null and bo_ty.?.kind == .instance and !bo_ty.?.is_class_ref and !bo_ty.?.is_polymorphic and
                self.m.classes.contains(bo_ty.?.class_name) and exceptions.excDerives(self, bo_ty.?.class_name, "OSError") and
                self.isXattr(node.data.member.target, node.data.member.name)) for (exceptions.oserror_attrs) |oa|
            {
                if (!std.mem.eql(u8, oa, node.data.member.name)) continue;
                try self.w("__zy_excval_{s}(__zy_uexc_val(", .{oa});
                try self.emitObjTarget(node.data.member.target, node.data.member.name, node.line, scope);
                try self.ws("))");
                return;
            };
            if (!has_getattr and self.isXattr(node.data.member.target, node.data.member.name)) {
                const wrap = try exceptions.wrapFor(self, "AttributeError");
                if (wrap) |wr| try self.ws(wr.prefix);
                // (Its class may have it when the program runs.)
                const via_cls = if (self.typeOf(node.data.member.target)) |t0| blk: {
                    const t = if (t0.kind == .optional and t0.elem != null) t0.elem.? else t0;
                    break :blk t.kind == .instance and (self.classNsName(t.class_name, node.data.member.name) or
                        self.m.isClassAttrMutated(t.class_name, "__getattr__") or
                        self.m.isClassAttrMutated(t.class_name, "__getattribute__"));
                } else false;
                try self.w("{s}{s}(", .{ if (via_cls) "__zy_obj_class_getattr" else "__zy_xattr_get", if (wrap != null) "_try" else "" });
                try self.emitObjTarget(node.data.member.target, node.data.member.name, node.line, scope);
                try self.w(", \"{s}\")", .{node.data.member.name});
                if (wrap) |wr| try self.ws(wr.suffix);
                return;
            }
            if (bo_ty != null and bo_ty.?.kind == .instance and std.mem.startsWith(u8, bo_ty.?.class_name, "__Zy")) {
                if (stdlib.findObjAttr(bo_ty.?.class_name, node.data.member.name)) |a| {
                    try self.w("{s}(", .{a.symbol});
                    try self.emitExpr(node.data.member.target, scope);
                    try self.ws(")");
                    return;
                }
                // A caught exception: an attribute of the raised object.
                if (std.mem.eql(u8, bo_ty.?.class_name, "__ZyExcVal")) {
                    const wrap = try exceptions.wrapFor(self, "AttributeError");
                    if (wrap) |wr| try self.ws(wr.prefix);
                    try self.w("__zy_excval_attr{s}(", .{if (wrap != null) "_try" else ""});
                    try self.emitExpr(node.data.member.target, scope);
                    try self.w(", \"{s}\")", .{node.data.member.name});
                    if (wrap) |wr| try self.ws(wr.suffix);
                    return;
                }
                // A method of the runtime object read as a value
                // (`os.register_at_fork(before=lock.acquire)`): bound to it,
                // called by name when it runs (`__zy_rt_callmethod`).
                if (!bo_ty.?.is_class_ref) for (@import("../stdlib/mod.zig").obj_types) |ot| {
                    if (!std.mem.eql(u8, ot.name, bo_ty.?.class_name)) continue;
                    for (ot.methods) |m| if (std.mem.eql(u8, m.name, node.data.member.name)) {
                        try self.ws("__zy_rt_bound(ZyAny.from(");
                        try self.emitExpr(node.data.member.target, scope);
                        try self.w("), \"{s}\")", .{node.data.member.name});
                        return;
                    };
                };
                // A field of the runtime object, or (one it has not, in a
                // branch for another platform: `st.st_file_attributes`)
                // Python's AttributeError when it runs.
                if (!bo_ty.?.is_class_ref) {
                    const n = self.tmp_counter;
                    self.tmp_counter += 1;
                    try self.w("(__nat{d}: {{ const __no{d} = ", .{ n, n });
                    try self.emitExpr(node.data.member.target, scope);
                    try self.w("; break :__nat{d} if (comptime @hasField(__ZyObjOf(@TypeOf(__no{d})), \"{s}\")) __no{d}.{s} else __zy_native_attr_missing(@TypeOf(__no{d}), \"{s}\"); }})", .{ n, n, node.data.member.name, n, try self.fieldIdent(node.data.member.name), n, node.data.member.name });
                    return;
                }
            }
            // Lo mismo a través de un opcional (`exc_type.__name__` en
            // `__exit__`): el objeto de dentro (si es None, un AttributeError).
            if (bo_ty != null and bo_ty.?.kind == .optional and bo_ty.?.elem != null and bo_ty.?.elem.?.kind == .instance and
                std.mem.startsWith(u8, bo_ty.?.elem.?.class_name, "__Zy"))
            {
                if (stdlib.findObjAttr(bo_ty.?.elem.?.class_name, node.data.member.name)) |a| {
                    try self.w("{s}((", .{a.symbol});
                    try self.emitExpr(node.data.member.target, scope);
                    try self.ws(").?)");
                    return;
                }
            }

            const mem = node.data.member;
            // `x.prop` on an object of a hierarchy where some class has it as
            // a property and another not: each class by its own (its field,
            // else by name: a property's getter, an attribute of its own).
            if (!self.store_target and bo_ty != null and bo_ty.?.kind == .instance and bo_ty.?.is_polymorphic and !bo_ty.?.is_class_ref) {
                const subs = self.m.polySubclasses(bo_ty.?.class_name);
                var props: usize = 0;
                for (subs) |sub| if (self.m.isProperty(sub, mem.name)) {
                    props += 1;
                };
                if (props > 0 and props < subs.len) {
                    const rt = self.typeOf(node);
                    const tn = if (rt) |t| (if (t.kind == .unknown) "ZyAny" else try self.declTypeName(t, null)) else "ZyAny";
                    try self.ws("(switch (");
                    try self.emitExpr(mem.target, scope);
                    try self.ws(") {");
                    for (subs) |sub| {
                        // (Its getter, made for it by mono; one that may raise:
                        // by name, below.)
                        var getter: ?[]const u8 = null;
                        if (self.m.isProperty(sub, mem.name)) for (self.m.methods.items) |mi| if (mi.is_property and std.mem.eql(u8, mi.class_name, sub) and std.mem.eql(u8, mi.method_name, mem.name)) {
                            if (!exceptions.methodRaises(self, mi.mangled_name)) getter = mi.mangled_name;
                            break;
                        };
                        if (getter) |g| {
                            try self.w(" .{s} => |__pv| __zy_conv_as({s}, {s}(__pv)),", .{ sub, tn, g });
                        } else if (!self.m.isProperty(sub, mem.name) and self.m.fieldType(sub, mem.name) != null) {
                            try self.w(" .{s} => |__pv| __zy_conv_as({s}, __pv.{s}),", .{ sub, tn, try self.fieldIdent(mem.name) });
                        } else try self.w(" .{s} => |__pv| __zy_conv_as({s}, __zy_getattr(ZyAny.from(__pv), \"{s}\")),", .{ sub, tn, mem.name });
                    }
                    try self.ws(" })");
                    return;
                }
            }
            // Un campo de una instancia polimórfica (una clase con subclases):
            // todas las variantes lo tienen, se lee de la que esté activa.
            if (bo_ty != null and bo_ty.?.kind == .instance and bo_ty.?.is_polymorphic and !bo_ty.?.is_class_ref and
                self.m.fieldType(bo_ty.?.class_name, mem.name) != null)
            {
                // (One a variant may lack, born unset or deleted: through its
                // check, the class attribute behind it, as below.)
                const unset = !self.store_target and polyTracked(self, bo_ty.?.class_name, mem.name);
                const fwrap: ?exceptions.RaiseWrap = if (unset) try exceptions.wrapFor(self, "AttributeError") else null;
                if (fwrap) |fw| try self.ws(fw.prefix);
                try self.ws("(switch (");
                try self.emitExpr(mem.target, scope);
                if (unset) {
                    try self.w(") {{ inline else => |__pv| __zy_fread_cls{s}(__pv, \"{s}\") }})", .{ if (fwrap != null) "_try" else "", mem.name });
                    if (fwrap) |fw| try self.ws(fw.suffix);
                } else try self.w(") {{ inline else => |__pv| __pv.{s} }})", .{try self.fieldIdent(mem.name)});
                return;
            }
            // A name each subclass has as a field or a class variable of its
            // own MRO (`ip.version`, `version = 4` in a mixin of each): the
            // active variant's, as the read's type.
            if (bo_ty != null and bo_ty.?.kind == .instance and bo_ty.?.is_polymorphic and !bo_ty.?.is_class_ref and
                self.m.fieldType(bo_ty.?.class_name, mem.name) == null and self.classVarIn(bo_ty.?.class_name, mem.name) == null)
            poly: {
                const subs = self.m.polySubclasses(bo_ty.?.class_name);
                var some = false;
                for (subs) |sb| if (self.m.fieldType(sb, mem.name) != null or self.classVarIn(sb, mem.name) != null) {
                    some = true;
                };
                if (!some) break :poly;
                const nt = self.typeOf(node);
                const tn = if (nt != null and nt.?.kind != .unknown) try types.zigTypeName(self.arena, nt.?) else "ZyAny";
                try self.ws("(switch (");
                try self.emitExpr(mem.target, scope);
                try self.ws(") {");
                for (subs) |sb| {
                    if (self.m.fieldType(sb, mem.name) != null) {
                        try self.w(" .{s} => |__pv| __zy_conv_as({s}, __pv.{s}),", .{ sb, tn, try self.fieldIdent(mem.name) });
                    } else if (self.classVarIn(sb, mem.name)) |owner| {
                        try self.w(" .{s} => __zy_conv_as({s}, {s}_{s}),", .{ sb, tn, owner, mem.name });
                    } else {
                        // (A class of the hierarchy without it: looked up when
                        // it runs, Python's AttributeError if none.)
                        try self.w(" .{s} => |__pv| __zy_conv_as({s}, __zy_getattr(__pv, \"{s}\")),", .{ sb, tn, mem.name });
                    }
                }
                try self.ws(" })");
                return;
            }
            // `e.args` de una excepción del usuario sin un campo `args` propio:
            // `(mensaje,)` si pasó uno a `super().__init__`, si no `()`.
            if (bo_ty != null and bo_ty.?.kind == .instance and !bo_ty.?.is_class_ref and
                std.mem.eql(u8, mem.name, "args") and exceptions.isExceptionClass(self, bo_ty.?.class_name) and
                self.m.fieldType(bo_ty.?.class_name, "args") == null)
            {
                try self.ws("__zy_uexc_args(");
                try self.emitExpr(mem.target, scope);
                try self.ws(")");
                return;
            }
            // `e.__cause__` (and `__context__`, `__suppress_context__`,
            // `__traceback__`) of an object of an exception class of the
            // program: the chain of the exception it was caught as.
            if (bo_ty != null and bo_ty.?.kind == .instance and !bo_ty.?.is_class_ref and exceptions.isExceptionClass(self, bo_ty.?.class_name) and
                self.m.fieldType(bo_ty.?.class_name, mem.name) == null) chain: {
                inline for (.{ "__cause__", "__context__", "__suppress_context__", "__traceback__" }) |nm| {
                    if (std.mem.eql(u8, mem.name, nm)) {
                        const rt = self.typeOf(node);
                        const conv = rt != null and rt.?.kind != .dynamic and rt.?.kind != .unknown;
                        if (conv) try self.w("__zy_conv_as({s}, ", .{try self.declTypeName(rt.?, null)});
                        try self.ws("__zy_uexc_chain(\"" ++ nm ++ "\", ");
                        try self.emitExpr(mem.target, scope);
                        try self.ws(")");
                        if (conv) try self.ws(")");
                        return;
                    }
                }
                break :chain;
            }
            // `type(x).__name__` / `__qualname__`: el nombre del tipo.
            if ((std.mem.eql(u8, mem.name, "__name__") or std.mem.eql(u8, mem.name, "__qualname__")) and
                mem.target.kind == .call and mem.target.data.call.callee.kind == .identifier and
                std.mem.eql(u8, mem.target.data.call.callee.data.identifier.name, "type") and
                mem.target.data.call.args.len == 1)
            {
                try call.emitTypeName(self, mem.target.data.call.args[0], scope);
                return;
            }
            // `func.__annotations__`: build a runtime dict mapping each
            // annotated parameter name (and "return") to its annotation text.
            // Functions are not first-class values here, so this is only
            // supported on a bare function-name target.
            if (std.mem.eql(u8, mem.name, "__annotations__") and mem.target.kind == .identifier) {
                if (self.m.funcs.get(mem.target.data.identifier.name)) |fn_node| {
                    try emitAnnotationsDict(self, fn_node.data.function_def);
                    return;
                }
            }
            // Instance @property getter: obj.prop -> Class_prop(@constCast(&obj))
            // (Skip static shortcut when `prop` may be mutated/deleted on the class.)
            const mtgt_ty = self.typeOf(mem.target);
            if (mtgt_ty != null and mtgt_ty.?.kind == .instance and
                !mtgt_ty.?.is_class_ref and
                self.m.isProperty(mtgt_ty.?.class_name, mem.name) and
                !self.m.isMethodMutated(mtgt_ty.?.class_name, mem.name, false, mtgt_ty.?.is_polymorphic))
            {
                // Un getter que puede lanzar se envuelve como cualquier llamada.
                // (On a value of a hierarchy, its dispatcher: `methodCallee`.)
                const mm = try std.fmt.allocPrint(self.arena, "{s}_{s}", .{ mtgt_ty.?.class_name, mem.name });
                const callee = try @import("classes.zig").methodCallee(self, mem.target, mem.name, mm);
                const wr: exceptions.RaiseWrap = if (callee.raises) try exceptions.raiseWrap(self) else .{};
                try self.w("{s}{s}(", .{ wr.prefix, callee.name });
                try self.emitReceiverPtr(mem.target, scope);
                try self.w("){s}", .{wr.suffix});
                return;
            }
            // The same through a value that may be None (`self.raw.closed`
            // with `raw` an `Optional[SocketIO]`, as mono reads it): None is
            // the AttributeError, else the object's getter.
            if (mtgt_ty != null and mtgt_ty.?.kind == .optional and mtgt_ty.?.elem != null) {
                const it = mtgt_ty.?.elem.?;
                if (it.kind == .instance and !it.is_class_ref and !it.is_polymorphic and self.m.isProperty(it.class_name, mem.name) and
                    !@import("classes.zig").isValueClass(self, it.class_name))
                {
                    const mm = try std.fmt.allocPrint(self.arena, "{s}_{s}", .{ it.class_name, mem.name });
                    const callee = try @import("classes.zig").methodCallee(self, mem.target, mem.name, mm);
                    const wr: exceptions.RaiseWrap = if (callee.raises) try exceptions.raiseWrap(self) else .{};
                    try self.w("{s}{s}(", .{ wr.prefix, callee.name });
                    try emitNotNoneRecv(self, mem, node.line, scope);
                    try self.w("){s}", .{wr.suffix});
                    return;
                }
            }
            // A class variable a base declares that the object's class may
            // hold in its namespace when the program runs: Python's lookup
            // then, along the MRO (the descriptor rule included).
            if (!self.store_target and self.objClassAttrAtRuntime(mem.target, mem.name)) {
                const wrap = try exceptions.wrapFor(self, "AttributeError");
                const nt = self.typeOf(node);
                const conv = nt != null and nt.?.kind != .dynamic and nt.?.kind != .unknown;
                if (conv) try self.w("__zy_dyn_as({s}, ", .{try types.zigTypeName(self.arena, nt.?)});
                if (wrap) |wr| try self.ws(wr.prefix);
                try self.w("__zy_obj_class_getattr{s}(", .{if (wrap != null) "_try" else ""});
                try self.emitObjTarget(mem.target, mem.name, node.line, scope);
                try self.w(", \"{s}\")", .{mem.name});
                if (wrap) |wr| try self.ws(wr.suffix);
                if (conv) try self.ws(")");
                return;
            }
            // A function the class holds, read through an object, or a class
            // variable decided when it runs (it may hold `staticmethod(f)`, a
            // function), read through the class or an object: by the
            // descriptor rule (`classFnAttr` / `classAttrWhenRuns`, mono typed
            // it dynamic).
            if (mtgt_ty != null and mtgt_ty.?.kind == .instance) {
                const enm = @import("../mono/types_resolve/expr_names_members.zig");
                const via_cls = mtgt_ty.?.is_class_ref;
                const descr = (!via_cls and enm.classFnAttr(self.m, mtgt_ty.?.class_name, mem.name) != null) or
                    enm.classAttrWhenRuns(self.m, mtgt_ty.?.class_name, mem.name) != null;
                if (descr) if (self.classVarOwner(mem.target, mem.name)) |owner| {
                    try self.w("__zy_descr_get(ZyAny.from({s}_{s}), ", .{ owner, mem.name });
                    if (via_cls) {
                        try self.ws("ZyAny.fromNone(), ZyAny.from(");
                        try self.emitExpr(mem.target, scope);
                        try self.ws("))");
                    } else {
                        try self.ws("ZyAny.from(");
                        try self.emitExpr(mem.target, scope);
                        try self.w("), ZyAny.from({s}))", .{try self.sanitizeIdent(mtgt_ty.?.class_name)});
                    }
                    return;
                };
            }
            // Class variable access. `Class.attr` (target is a class reference)
            // and `self.attr`/`obj.attr` where `attr` is a class variable not
            // shadowed by an instance field both read the shared module-level
            // var `Class_attr`.
            if (self.classVarOwner(mem.target, mem.name)) |owner| {
                // Through an object that may hold a value of its own for the
                // name (`setattr(o, name, v)`): that one first.
                if (mtgt_ty) |mt0| {
                    const mt = if (mt0.kind == .optional and mt0.elem != null) mt0.elem.? else mt0;
                    if (mt.kind == .instance and !mt.is_class_ref and self.objMayOwnClassVar(mt.class_name, mem.name)) {
                        try self.ws("__zy_xattr_or(");
                        try self.emitObjTarget(mem.target, mem.name, node.line, scope);
                        try self.w(", \"{s}\", {s}_{s})", .{ mem.name, owner, mem.name });
                        return;
                    }
                }
                // Por la instancia (`p.x`): el nombre cuenta como usado.
                // (`cls` of a classmethod is not a variable of the emitted code.)
                const via_obj = mem.target.kind == .identifier and mtgt_ty != null and !mtgt_ty.?.is_class_ref and
                    (if (scope.lookup(mem.target.data.identifier.name)) |st| !st.is_class_ref else false) and
                    !(self.cur_is_classmethod and std.mem.eql(u8, mem.target.data.identifier.name, "cls"));
                if (via_obj) {
                    try self.ws("(blk: {\n");
                    try self.writeIndent();
                    // (The name as it is read here: a capture of a closure is
                    // its field.)
                    try self.ws("    _ = &");
                    try self.emitExpr(mem.target, scope);
                    try self.ws(";\n");
                    try self.writeIndent();
                    try self.w("    break :blk {s}_{s};\n", .{ owner, mem.name });
                    try self.writeIndent();
                    try self.ws("})");
                    return;
                }
                try self.w("{s}_{s}", .{ owner, mem.name });
                return;
            }
            // Dynamic attribute fallback: `obj.name` where `name` is not a
            // statically known attribute of the instance and the class defines
            // `__getattr__`. Mirrors Python, where `__getattr__` runs only
            // when the normal lookup fails. Emits `Class___getattr__(&obj, "name")`.
            const in_getattr = self.cur_method_name != null and
                (std.mem.eql(u8, self.cur_method_name.?, "__getattr__") or std.mem.eql(u8, self.cur_method_name.?, "__getattribute__"));
            // `__getattribute__` answers first (here for names the class
            // does not declare), then `__getattr__`.
            // (Of an object that may be None: checked first, then the same.)
            const hook_opt = mtgt_ty != null and mtgt_ty.?.kind == .optional and mtgt_ty.?.elem != null and mtgt_ty.?.elem.?.kind == .instance;
            const hook_ty: ?*Type = if (hook_opt) mtgt_ty.?.elem else mtgt_ty;
            const hook: ?[]const u8 = if (hook_ty == null or hook_ty.?.kind != .instance) null else if (self.classDefinesDunder(hook_ty.?.class_name, "__getattribute__")) "__getattribute__" else if (self.classDefinesDunder(hook_ty.?.class_name, "__getattr__")) "__getattr__" else null;
            if (hook != null and
                !hook_ty.?.is_class_ref and !in_getattr and
                !self.isKnownAttr(hook_ty.?.class_name, mem.name) and
                !(hook_opt and !std.mem.eql(u8, hook.?, "__getattr__")))
            {
                const mtgt_ty_h = hook_ty;
                const mangled = try std.fmt.allocPrint(self.arena, "{s}_{s}", .{ mtgt_ty_h.?.class_name, hook.? });
                const wr: exceptions.RaiseWrap = if (exceptions.methodRaises(self, mangled)) try exceptions.raiseWrap(self) else .{};
                // `__getattribute__` that raises AttributeError, with a
                // `__getattr__` too: that one then, as Python's lookup does.
                if (std.mem.eql(u8, hook.?, "__getattribute__") and wr.prefix.len > 0 and
                    self.classDefinesDunder(mtgt_ty_h.?.class_name, "__getattr__"))
                {
                    const cls = mtgt_ty_h.?.class_name;
                    const ga = try std.fmt.allocPrint(self.arena, "{s}___getattr__", .{cls});
                    const gwr: exceptions.RaiseWrap = if (exceptions.methodRaises(self, ga)) wr else .{};
                    const rt_name = if (self.typeOf(node)) |nt| try types.zigTypeName(self.arena, nt) else "ZyAny";
                    const gn = self.tmp_counter;
                    self.tmp_counter += 1;
                    try self.w("(__gab{d}: {{ const __go{d} = ", .{ gn, gn });
                    try self.emitReceiverPtr(mem.target, scope);
                    try self.w("; const __gr{d} = __zy_eu({s}(__go{d}, \"{s}\"", .{ gn, mangled, gn, mem.name });
                    const hooks = [_][]const u8{ hook.?, "__getattr__" };
                    for (hooks, 0..) |h, hi| {
                        if (hi == 1) try self.w("; if (__gr{d}) |__gv{d}| break :__gab{d} __zy_conv_as({s}, __gv{d}) else |__ge{d}| {{ if (__zy_exc_isa(__zy_exc.type_id, __ZY_ATTRIBUTE_ERROR)) break :__gab{d} __zy_conv_as({s}, {s}{s}({s}(__go{d}, \"{s}\"", .{ gn, gn, gn, rt_name, gn, gn, gn, rt_name, gwr.prefix, if (gwr.prefix.len > 0) "__zy_eu" else "__zy_noerr", ga, gn, mem.name });
                        var one = [_]*Node{mem.target};
                        const c = ast.Call{ .callee = mem.target, .args = &one };
                        const saved_tc = self.tail_chosen;
                        self.tail_chosen = if (hi == 0) mangled else ga;
                        defer self.tail_chosen = saved_tc;
                        try @import("call/method_calls.zig").emitMethodTailArgs(self, cls, h, c, 1, scope);
                        try self.ws("))");
                    }
                    try self.w("{s}); break :__gab{d} {s}@as(__zy_RErr!{s}, __ge{d}){s}; }} }})", .{ gwr.suffix, gn, wr.prefix, rt_name, gn, wr.suffix });
                    return;
                }
                // A name of no fixed type here (the monomorphizer's): the
                // object's own value first (`object.__setattr__(o, "x", v)`
                // from outside, `__ZyXattr`); `__getattr__` only when that
                // lookup fails, as in Python.
                const own_first = hook != null and std.mem.eql(u8, hook.?, "__getattr__") and
                    (if (self.typeOf(node)) |nt| nt.kind == .dynamic else false);
                const xn = self.tmp_counter;
                if (own_first) {
                    self.tmp_counter += 1;
                    try self.w("__xa{d}: {{ const __xo{d} = ", .{ xn, xn });
                    if (hook_opt) try emitNotNoneRecv(self, mem, node.line, scope) else try self.emitReceiverPtr(mem.target, scope);
                    try self.w("; if (__ZyXattr.get(__xo{d}, \"{s}\")) |__xv| break :__xa{d} __xv; break :__xa{d} ZyAny.from(", .{ xn, mem.name, xn, xn });
                }
                try self.w("{s}{s}(", .{ wr.prefix, mangled });
                if (own_first) try self.w("__xo{d}", .{xn}) else if (hook_opt) try emitNotNoneRecv(self, mem, node.line, scope) else try self.emitReceiverPtr(mem.target, scope);
                try self.w(", \"{s}\"", .{mem.name});
                // Its other parameters, with their defaults (`def
                // __getattr__(self, name, getattr=getattr)`).
                {
                    var one = [_]*Node{mem.target};
                    const c = ast.Call{ .callee = mem.target, .args = &one };
                    const saved_tc = self.tail_chosen;
                    self.tail_chosen = mangled;
                    defer self.tail_chosen = saved_tc;
                    try @import("call/method_calls.zig").emitMethodTailArgs(self, mtgt_ty_h.?.class_name, hook.?, c, 1, scope);
                }
                try self.w("){s}", .{wr.suffix});
                if (own_first) try self.ws("); }");
                return;
            }
            // Whether the object may be None here: its type at this point
            // (a name the monomorphizer proved not None reads as its value).
            const tgt_opt_pre = if (mtgt_ty) |mt| mt.kind == .optional else false;
            // Estrechamiento por flujo: si ya está demostrado que no es None
            // —`if x is None: return`, o dentro de un `if x is not None:`— no
            // hay nada que comprobar.
            const proven = tgt_opt_pre and mem.target.kind == .identifier and
                self.isNarrowed(mem.target.data.identifier.name);
            if (tgt_opt_pre and !proven) {
                // Dentro de una región protegida hay que saltar al manejador,
                // no propagar con `try`: es la misma decisión que toma
                // cualquier otra llamada que puede lanzar.
                const can_raise = self.cur_can_raise or self.cur_try_label != null;
                const wrap: exceptions.RaiseWrap = if (can_raise) try exceptions.raiseWrap(self) else .{};
                // An optional value of no fixed type: its attribute by name.
                const opt_dyn = blk: {
                    const ot = mtgt_ty orelse break :blk false;
                    break :blk ot.kind == .optional and ot.elem != null and ot.elem.?.kind == .dynamic;
                };
                // (A field the object may lack: checked, as below.)
                const opt_store = self.store_target;
                self.store_target = false;
                const pt: ?*Type = if (mtgt_ty) |ot| ot.elem else null;
                const checked_opt = !opt_dyn and !opt_store and pt != null and pt.?.kind == .instance and !pt.?.is_class_ref and !pt.?.is_polymorphic and
                    !@import("classes.zig").isValueClass(self, pt.?.class_name) and @import("unset_fields.zig").tracked(self, pt.?.class_name, mem.name);
                const fwrap: ?exceptions.RaiseWrap = if (checked_opt) try exceptions.wrapFor(self, "AttributeError") else null;
                if (checked_opt) {
                    try self.ws("(");
                    if (fwrap) |fw| try self.ws(fw.prefix);
                    try self.w("__zy_fptr{s}(", .{if (fwrap != null) "_try" else ""});
                }
                if (opt_dyn) try self.ws("__zy_getattr(");
                try self.ws("(");
                try self.ws(wrap.prefix);
                try self.ws(if (can_raise) "__zy_notnone(" else "__zy_notnone_fatal(");
                try self.emitExpr(mem.target, scope);
                try self.w(", \"{s}\", \"{s}\", {d})", .{ mem.name, self.src_file, node.line });
                try self.ws(wrap.suffix);
                try self.ws(")");
                if (opt_dyn) {
                    try self.w(", \"{s}\")", .{mem.name});
                    return;
                }
                if (checked_opt) {
                    try self.w(", \"{s}\")", .{mem.name});
                    if (fwrap) |fw| try self.ws(fw.suffix);
                    try self.ws(").*");
                    return;
                }
                try self.w(".{s}", .{try self.fieldIdent(mem.name)});
                return;
            }
            // A field the object may lack (born unset, or deleted): read
            // through its check, Python's AttributeError when it is unset
            // (not when it is what a store writes).
            const store_target = self.store_target;
            self.store_target = false;
            const checked = !store_target and mtgt_ty != null and mtgt_ty.?.kind == .instance and !mtgt_ty.?.is_class_ref and
                !mtgt_ty.?.is_polymorphic and !@import("classes.zig").isValueClass(self, mtgt_ty.?.class_name) and
                @import("unset_fields.zig").tracked(self, mtgt_ty.?.class_name, mem.name);
            // (Unset, with a class attribute of that name behind it: that.)
            if (checked) if (self.classVarIn(mtgt_ty.?.class_name, mem.name)) |owner| {
                try self.ws("__zy_fread_or(");
                try self.emitExpr(mem.target, scope);
                try self.w(", \"{s}\", {s}_{s})", .{ mem.name, owner, mem.name });
                return;
            };
            // (Unset, on an object whose class has `__getattr__`: what that
            // gives, as Python asks it when the lookup fails.)
            if (checked and !in_getattr and self.classDefinesDunder(mtgt_ty.?.class_name, "__getattr__") and
                !self.classDefinesDunder(mtgt_ty.?.class_name, "__getattribute__"))
            {
                const cls = mtgt_ty.?.class_name;
                const mangled = try std.fmt.allocPrint(self.arena, "{s}___getattr__", .{cls});
                const wr: exceptions.RaiseWrap = if (exceptions.methodRaises(self, mangled)) try exceptions.raiseWrap(self) else .{};
                const gn = self.tmp_counter;
                self.tmp_counter += 1;
                const fid = try self.fieldIdent(mem.name);
                // (In parentheses: a block that starts a statement, `x.f.g =
                // v`, is no expression to Zig.)
                try self.w("(__ga{d}: {{ const __go{d} = ", .{ gn, gn });
                try self.emitReceiverPtr(mem.target, scope);
                try self.w("; if (!__zy_field_deleted(__go{d}, \"{s}\")) break :__ga{d} __go{d}.{s}; break :__ga{d} __zy_conv_as(@TypeOf(__go{d}.{s}), {s}{s}(__go{d}, \"{s}\"", .{ gn, mem.name, gn, gn, fid, gn, gn, fid, wr.prefix, mangled, gn, mem.name });
                {
                    var one = [_]*Node{mem.target};
                    const c = ast.Call{ .callee = mem.target, .args = &one };
                    const saved_tc = self.tail_chosen;
                    self.tail_chosen = mangled;
                    defer self.tail_chosen = saved_tc;
                    try @import("call/method_calls.zig").emitMethodTailArgs(self, cls, "__getattr__", c, 1, scope);
                }
                try self.w("){s}); }})", .{wr.suffix});
                return;
            }
            if (checked) {
                const wrap = try exceptions.wrapFor(self, "AttributeError");
                try self.ws("(");
                if (wrap) |wr| try self.ws(wr.prefix);
                try self.w("__zy_fptr{s}(", .{if (wrap != null) "_try" else ""});
                try self.emitExpr(mem.target, scope);
                try self.w(", \"{s}\")", .{mem.name});
                if (wrap) |wr| try self.ws(wr.suffix);
                try self.ws(").*");
                return;
            }
            // Una llamada que puede lanzar se emite con `try` delante, y en Zig
            // `try f().campo` agrupa como `try (f().campo)`: hay que cerrar la
            // llamada entre paréntesis antes de acceder al campo.
            const call_parens = mem.target.kind == .call and
                exceptions.callTargetRaises(self, mem.target);
            if (call_parens) try self.ws("(");
            // El `.?` lo pone esta rama (abajo), no el nombre estrechado.
            const saved_nau = self.no_auto_unwrap;
            if (mem.target.kind == .identifier) self.no_auto_unwrap = true;
            try self.emitExpr(mem.target, scope);
            self.no_auto_unwrap = saved_nau;
            if (call_parens) try self.ws(")");
            // An optional proven not None (a narrowed name read without its
            // conversion, see `no_auto_unwrap` above): its value.
            const tgt_opt = blk: {
                if (mtgt_ty) |mt| {
                    if (mt.kind == .optional) break :blk true;
                }
                if (mem.target.kind == .identifier) {
                    if (scope.lookup(mem.target.data.identifier.name)) |st| {
                        if (st.kind == .optional) break :blk true;
                    }
                    // (A variable of a generator: its field, which holds
                    // every binding of the name.)
                    if (self.cur_gen_types) |gt| if (gt.get(mem.target.data.identifier.name)) |ft| {
                        if (ft.kind == .optional and !self.captureIsPtr(mem.target.data.identifier.name)) break :blk true;
                    };
                }
                break :blk false;
            };
            // Demostrado que no es None: el desenvuelto sigue siendo necesario
            // en Zig, pero sin comprobación ni excepción.
            if (tgt_opt) try self.ws(".?");
            try self.w(".{s}", .{try self.fieldIdent(mem.name)});
        },
        .call => {
            try call.emitCall(self, node, scope);
        },
        .lambda_expr => {
            try lambda.emitLambda(self, node, scope);
        },
        .if_expr => {
            const ie = node.data.if_expr;
            // Decidido por el tipo de un parámetro (ver static_none.zig).
            if (stmt_mod.decideNone(self, ie.cond, scope)) |live| {
                const v = if (live) ie.then_val else ie.else_val;
                try self.emitCoerced(v, self.typeOf(node) orelse self.typeOf(v), scope);
                return;
            }
            // Las dos ramas se coaccionan al tipo del conjunto: una puede
            // devolver un entero nativo de C y la otra el de Python, y en Zig
            // un `if` como expresión exige que coincidan.
            // Si el conjunto no tiene tipo propio, vale el de cualquiera de las
            // ramas: lo que no puede quedarse es sin ninguno, porque entonces
            // dos literales salen sin tipo y Zig no los deja cruzar un `if`.
            const want = self.typeOf(node) orelse
                self.typeOf(ie.then_val) orelse self.typeOf(ie.else_val);
            // `frozenset(xs) if xs else frozenset()`: the empty one takes
            // the other branch's type (on its own it gets the default one).
            const then_empty = isEmptyCtor(ie.then_val);
            const else_empty = isEmptyCtor(ie.else_val);
            try self.ws("(if (");
            try self.emitTruthy(ie.cond, scope);
            try self.ws(") ");
            // (`a[1] if a is not None else d`: in the branch the test proves
            // it, the name is not None, as in an `if` statement.)
            const t_narrow = try pushNarrowNode(self, ie.cond, true);
            if (then_empty and !else_empty) {
                try self.ws("__zy_empty_as(@TypeOf(");
                try emitBranchAs(self, ie.else_val, want, scope);
                try self.ws("), ");
                try emitBranchAs(self, ie.then_val, want, scope);
                try self.ws(")");
            } else try emitBranchAs(self, ie.then_val, want, scope);
            popNarrow(self, t_narrow);
            try self.ws(" else ");
            const e_narrow = try pushNarrowNode(self, ie.cond, false);
            defer popNarrow(self, e_narrow);
            if (else_empty and !then_empty) {
                try self.ws("__zy_empty_as(@TypeOf(");
                try emitBranchAs(self, ie.then_val, want, scope);
                try self.ws("), ");
                try emitBranchAs(self, ie.else_val, want, scope);
                try self.ws(")");
            } else try emitBranchAs(self, ie.else_val, want, scope);
            try self.ws(")");
        },
        .fstring => {
            const fs = node.data.fstring;
            if (fs.parts.len == 0) {
                try self.ws("\"\"");
                return;
            }
            if (fs.parts.len == 1) {
                try emitFStringPart(self, fs.parts[0], scope);
                return;
            }
            // All the parts joined at once (one allocation, one copy); the
            // parts built just for this (a formatted value) are freed.
            try self.ws("__zy_concat_n(.{");
            for (fs.parts, 0..) |part, j| {
                if (j > 0) try self.ws(", ");
                try emitFStringPart(self, part, scope);
            }
            try self.ws("}, .{");
            for (fs.parts, 0..) |part, j| {
                if (j > 0) try self.ws(", ");
                try self.ws(if (fstringPartOwned(self, part)) "true" else "false");
            }
            try self.ws("})");
        },
        .walrus_expr => {
            // `name := expr` — emits as a Zig block that assigns and returns the value.
            // The variable must already be declared (via emitWalrusDecls before the if).
            const we = node.data.walrus_expr;
            // (The name as a read spells it: a generator's field or a
            // captured variable, `self.x`.)
            const captured = if (self.cur_captures) |caps| caps.contains(we.name) else false;
            const nm = if (captured)
                try std.fmt.allocPrint(self.arena, "{s}.{s}{s}", .{ self.capture_recv, try self.sanitizeIdent(we.name), if (self.captureIsPtr(we.name)) ".*" else "" })
            else
                try self.sanitizeIdent(we.name);
            try self.w("blk: {{ {s} = ", .{nm});
            try self.emitCoerced(we.value, scope.lookup(we.name), scope);
            try self.w("; break :blk {s}; }}", .{nm});
        },
        .chained_cmp => {
            // `a < b < c` -> `(a < b and b < c)` with b evaluated once.
            // We emit as a Zig labeled block with temporaries.
            const cc = node.data.chained_cmp;
            try self.ws("(blk: {");
            // Emit temps for all operands.
            for (cc.operands, 0..) |op, i| {
                try self.w(" const __cc{d} = ", .{i});
                // A variable declared optional that the comparison reads as
                // its value (it was just given one).
                const opt_var = op.kind == .identifier and (if (scope.lookup(op.data.identifier.name)) |dt| dt.kind == .optional else false) and
                    (if (self.typeOf(op)) |ot| ot.kind != .optional and ot.kind != .none else false);
                if (opt_var) try self.ws("__zy_unopt(");
                try self.emitExpr(op, scope);
                if (opt_var) try self.ws(")");
                // (A link mono made a raise may not read it.)
                try self.w("; _ = &__cc{d};", .{i});
            }
            try self.ws(" break :blk");
            for (cc.ops, 0..) |op, i| {
                if (i > 0) try self.ws(" and");
                // Emit __cc[i] op __cc[i+1]
                var fake_left = Node{ .kind = .identifier, .data = .{ .identifier = .{ .name = try std.fmt.allocPrint(self.arena, "__cc{d}", .{i}) } } };
                var fake_right = Node{ .kind = .identifier, .data = .{ .identifier = .{ .name = try std.fmt.allocPrint(self.arena, "__cc{d}", .{i + 1}) } } };
                fake_left.type_id = cc.operands[i].type_id;
                fake_right.type_id = cc.operands[i + 1].type_id;
                // The link as mono walked it (its dunder), on the temporaries.
                var bin = if (self.m.chain_links.get(node)) |ls| ls[i].* else Node{ .kind = .binary_op, .type_id = node.type_id, .data = .{ .binary_op = .{ .op = op, .left = &fake_left, .right = &fake_right } } };
                // A link mono made something else (`1 < N(3)`: the reflected
                // dunder, or the TypeError): as it is, its operands read as
                // the temporaries.
                if (bin.kind != .binary_op) {
                    try self.chain_temps.put(self.arena, cc.operands[i], fake_left.data.identifier.name);
                    try self.chain_temps.put(self.arena, cc.operands[i + 1], fake_right.data.identifier.name);
                    defer {
                        _ = self.chain_temps.remove(cc.operands[i]);
                        _ = self.chain_temps.remove(cc.operands[i + 1]);
                    }
                    try self.ws(" ");
                    try self.emitTruthy(self.m.chain_links.get(node).?[i], scope);
                    continue;
                }
                bin.data.binary_op.left = &fake_left;
                bin.data.binary_op.right = &fake_right;
                try self.ws(" ");
                try self.emitTruthy(&bin, scope);
            }
            try self.ws("; })");
        },
        else => return CodegenError.UnsupportedConstruct,
    }
}

/// ¿La parte de una f-string produce un string propio y liberable? Un literal
/// es estático y una expresión ya de tipo string se emite tal cual (prestada);
/// el resto pasa por `__zy_str`/`__zy_format`, que reservan.
fn fstringPartOwned(self: *Codegen, part: *Node) bool {
    if (part.format_spec != null) return true;
    if (part.kind == .string_literal) return false;
    const t = self.typeOf(part) orelse return false;
    // `__zy_str` of a bool or None gives a static text, and of an optional
    // the one it holds (a str is borrowed): none is the f-string's to free.
    return switch (t.kind) {
        .string, .bool, .none, .optional, .void => false,
        else => true,
    };
}

pub fn emitFStringPart(self: *Codegen, part: *Node, scope: *Scope) CodegenError!void {
    // Un literal con formato es una expresión (`{__name__:>12}` llega aquí
    // ya convertido en el texto del nombre).
    if (part.format_spec) |spec| {
        try emitFormattedExpr(self, part, spec, scope);
    } else if (part.kind == .string_literal) {
        try self.emitStringLiteral(part.data.string_literal.value);
    } else {
        // `format(x, "")`, as Python's f-string calls it: an object's own
        // `__format__` (its spec when there is none), else `str(x)`.
        try self.ws("__zy_fstr(");
        try self.emitExpr(part, scope);
        try self.ws(")");
    }
}

/// Emit an f-string interpolation that carries a Python format spec (the
/// text after `:`). The full Python format mini-language is handled at
/// runtime by `__zy_format(value, spec)`, which parses fill/align/sign/#/0/
/// width/grouping/.precision/type and applies it to the value. We pass the
/// spec string as a literal and the value (numeric values are passed as f64
/// when a float-presentation type is requested so e.g. `{n:.2f}` works on
/// ints).
pub fn emitFormattedExpr(self: *Codegen, part: *Node, spec: []const u8, scope: *Scope) CodegenError!void {
    // (A spec the value's type does not take is Python's ValueError.)
    const wrap = try exceptions.wrapFor(self, fmt_excs);
    if (wrap) |wr| try self.w("({s}", .{wr.prefix});
    try self.ws(if (wrap != null) "__zy_format_try(" else "__zy_format(");
    try self.emitExpr(part, scope);
    try self.ws(", ");
    if (part.format_spec_node) |sn| try self.emitExpr(sn, scope) else try self.emitStringLiteral(spec);
    try self.ws(")");
    if (wrap) |wr| try self.w("{s})", .{wr.suffix});
}

/// What `format(x, spec)` and `f"{x:spec}"` may raise.
pub const fmt_excs = "ValueError|TypeError|OverflowError";

pub fn emitPlainStr(self: *Codegen, part: *Node, scope: *Scope) CodegenError!void {
    try self.ws("__zy_str(");
    try self.emitExpr(part, scope);
    try self.ws(")");
}

/// Emit an expression coerced to f64, so float format specs work on ints too.
pub fn emitFloatValue(self: *Codegen, part: *Node, scope: *Scope) CodegenError!void {
    try self.emitAsF64(part, scope);
}

/// Emit a string literal, escaping special characters for Zig and expanding
/// Python unicode escape sequences (`\xNN`, `\uNNNN`, `\UNNNNNNNN`, `\N{name}`)
/// into their UTF-8 representation.
/// Mientras se emite un literal `b"..."`: `\xNN` es un byte, no un carácter.
var emitting_bytes_literal = false;

pub fn emitStringLiteral(self: *Codegen, value: []const u8) CodegenError!void {
    try self.ws("\"");
    var i: usize = 0;
    while (i < value.len) {
        const c = value[i];
        if (c == '\\' and i + 1 < value.len) {
            const next = value[i + 1];
            switch (next) {
                'n' => {
                    try self.ws("\\n");
                    i += 2;
                    continue;
                },
                'r' => {
                    try self.ws("\\r");
                    i += 2;
                    continue;
                },
                't' => {
                    try self.ws("\\t");
                    i += 2;
                    continue;
                },
                '\\' => {
                    try self.ws("\\\\");
                    i += 2;
                    continue;
                },
                '"' => {
                    try self.ws("\\\"");
                    i += 2;
                    continue;
                },
                '\'' => {
                    try self.ws("'");
                    i += 2;
                    continue;
                },
                // Escapes de Python que Zig no tiene.
                'v', 'f', 'a', 'b' => {
                    try self.ws(switch (next) {
                        'v' => "\\x0B",
                        'f' => "\\x0C",
                        'a' => "\\x07",
                        else => "\\x08",
                    });
                    i += 2;
                    continue;
                },
                '0' => {
                    if (i + 2 < value.len and value[i + 2] >= '0' and value[i + 2] <= '7') {
                        // Octal: \NNN. Read up to 3 octal digits, capped at 0o377 (255).
                        var j: usize = i + 1;
                        var oct: u32 = 0;
                        var count: usize = 0;
                        while (count < 3 and j < value.len and value[j] >= '0' and value[j] <= '7') {
                            const d: u32 = @intCast(value[j] - '0');
                            oct = (oct << 3) | d;
                            j += 1;
                            count += 1;
                        }
                        const ch: u8 = @intCast(oct & 0xFF);
                        if (ch == '"' or ch == '\\') {
                            try self.ws("\\");
                            try self.ws(&[_]u8{ch});
                        } else if (ch >= 0x20 and ch < 0x7F) {
                            const arr = [1]u8{ch};
                            try self.ws(&arr);
                        } else if (ch >= 0x80 and !emitting_bytes_literal) {
                            // En un `str`, `\xNN` es el carácter U+00NN: en
                            // UTF-8, dos bytes. (En `bytes` es el byte.)
                            var buf: [16]u8 = undefined;
                            const s = std.fmt.bufPrint(buf[0..], "\\x{X:0>2}\\x{X:0>2}", .{ 0xC0 | (ch >> 6), 0x80 | (ch & 0x3F) }) catch unreachable;
                            try self.ws(s);
                        } else {
                            var buf: [8]u8 = undefined;
                            const s = std.fmt.bufPrint(buf[0..], "\\x{X:0>2}", .{ch}) catch unreachable;
                            try self.ws(s);
                        }
                        i = j;
                        continue;
                    }
                    // Plain \0 → null byte.
                    try self.ws("\\x00");
                    i += 2;
                    continue;
                },
                'x' => {
                    if (i + 3 < value.len) {
                        const hi = hexNibble(value[i + 2]) catch {
                            try self.ws(&[_]u8{c});
                            i += 1;
                            continue;
                        };
                        const lo = hexNibble(value[i + 3]) catch {
                            try self.ws(&[_]u8{c});
                            i += 1;
                            continue;
                        };
                        const ch: u8 = @as(u8, hi) << 4 | lo;
                        if (ch == '"' or ch == '\\') {
                            try self.ws("\\");
                            try self.ws(&[_]u8{ch});
                        } else if (ch >= 0x20 and ch < 0x7F) {
                            const arr = [1]u8{ch};
                            try self.ws(&arr);
                        } else if (ch >= 0x80 and !emitting_bytes_literal) {
                            // En un `str`, `\xNN` es el carácter U+00NN: en
                            // UTF-8, dos bytes. (En `bytes` es el byte.)
                            var buf: [16]u8 = undefined;
                            const s = std.fmt.bufPrint(buf[0..], "\\x{X:0>2}\\x{X:0>2}", .{ 0xC0 | (ch >> 6), 0x80 | (ch & 0x3F) }) catch unreachable;
                            try self.ws(s);
                        } else {
                            var buf: [8]u8 = undefined;
                            const s = std.fmt.bufPrint(buf[0..], "\\x{X:0>2}", .{ch}) catch unreachable;
                            try self.ws(s);
                        }
                        i += 4;
                        continue;
                    }
                    try self.ws(&[_]u8{c});
                    i += 1;
                    continue;
                },
                'u' => {
                    if (i + 5 < value.len) {
                        const cp = parseHexCp(value[i + 2 .. i + 6]) catch {
                            try self.ws(&[_]u8{c});
                            i += 1;
                            continue;
                        };
                        try emitUtf8(self, cp);
                        i += 6;
                        continue;
                    }
                    try self.ws(&[_]u8{c});
                    i += 1;
                    continue;
                },
                'N' => {
                    // `\N{BULLET}`: the character with that Unicode name.
                    if (!emitting_bytes_literal and i + 2 < value.len and value[i + 2] == '{') {
                        if (std.mem.indexOfScalarPos(u8, value, i + 3, '}')) |end| {
                            if (unicode_names.lookup(value[i + 3 .. end])) |cp| {
                                try emitUtf8(self, cp);
                                i = end + 1;
                                continue;
                            }
                        }
                    }
                    try self.ws("\\\\");
                    i += 1;
                    continue;
                },
                'U' => {
                    if (i + 9 < value.len) {
                        const cp = parseHexCp(value[i + 2 .. i + 10]) catch {
                            try self.ws(&[_]u8{c});
                            i += 1;
                            continue;
                        };
                        try emitUtf8(self, cp);
                        i += 10;
                        continue;
                    }
                    try self.ws(&[_]u8{c});
                    i += 1;
                    continue;
                },
                '1'...'7' => {
                    // Octal `\NNN` que no empieza por 0.
                    var j: usize = i + 1;
                    var oct: u32 = 0;
                    var count: usize = 0;
                    while (count < 3 and j < value.len and value[j] >= '0' and value[j] <= '7') {
                        oct = (oct << 3) | @as(u32, value[j] - '0');
                        j += 1;
                        count += 1;
                    }
                    if (oct >= 0x80 and !emitting_bytes_literal) {
                        try emitUtf8(self, @intCast(oct));
                    } else {
                        var buf: [8]u8 = undefined;
                        try self.ws(std.fmt.bufPrint(buf[0..], "\\x{X:0>2}", .{@as(u8, @intCast(oct & 0xFF))}) catch unreachable);
                    }
                    i = j;
                    continue;
                },
                else => {
                    // Escape desconocido: en Python queda la barra y el
                    // carácter (`"\d"` es `"\\d"`).
                    try self.ws("\\\\");
                    try self.ws(&[_]u8{next});
                    i += 2;
                    continue;
                },
            }
        }
        // No escape: emit the byte as-is (or Zig-escape it if needed).
        switch (c) {
            '\n' => try self.ws("\\n"),
            '\r' => try self.ws("\\r"),
            '\t' => try self.ws("\\t"),
            '\\' => try self.ws("\\\\"),
            '"' => try self.ws("\\\""),
            else => {
                const ch = [1]u8{c};
                try self.ws(&ch);
            },
        }
        i += 1;
    }
    try self.ws("\"");
}

fn hexNibble(c: u8) !u4 {
    if (c >= '0' and c <= '9') return @intCast(c - '0');
    if (c >= 'a' and c <= 'f') return @intCast(c - 'a' + 10);
    if (c >= 'A' and c <= 'F') return @intCast(c - 'A' + 10);
    return error.InvalidHex;
}

fn parseHexCp(s: []const u8) !u21 {
    var v: u32 = 0;
    for (s) |c| {
        v <<= 4;
        v |= switch (c) {
            '0'...'9' => c - '0',
            'a'...'f' => c - 'a' + 10,
            'A'...'F' => c - 'A' + 10,
            else => return error.InvalidHex,
        };
    }
    if (v > 0x10FFFF) return error.OutOfRange;
    return @intCast(v);
}

fn emitUtf8(self: *Codegen, cp: u21) CodegenError!void {
    var buf: [4]u8 = undefined;
    // A lone surrogate (`"\ud800"`) is a character of its own, kept as its 3
    // bytes (WTF-8, as the runtime holds text).
    const len = if (cp >= 0xD800 and cp <= 0xDFFF) std.unicode.wtf8Encode(@intCast(cp), &buf) catch unreachable else std.unicode.utf8Encode(@intCast(cp), &buf) catch {
        // Invalid codepoint: emit replacement character U+FFFD as raw bytes.
        try self.ws("\\xEF\\xBF\\xBD");
        return;
    };
    for (buf[0..len]) |b| {
        if (b == '"' or b == '\\') {
            try self.ws("\\");
            try self.ws(&[_]u8{b});
        } else if (b >= 0x20 and b < 0x7F) {
            try self.ws(&[_]u8{b});
        } else {
            var hex: [8]u8 = undefined;
            const s = std.fmt.bufPrint(hex[0..], "\\x{X:0>2}", .{b}) catch unreachable;
            try self.ws(s);
        }
    }
}

pub fn emitSlice(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const s = node.data.slice;
    // (A variable of no known type here is declared as a value of any type,
    // `declTypeName`: sliced by the value, as `.index` does.)
    const tty = blk: {
        const nt = self.typeOf(s.target);
        if (s.target.kind == .identifier and (nt == null or nt.?.kind == .unknown)) if (scope.lookup(s.target.data.identifier.name)) |dt| {
            if (dt.kind == .dynamic or dt.kind == .unknown) break :blk try self.store.mkDynamic();
        };
        break :blk nt;
    };
    const is_list = tty != null and tty.?.kind == .list;
    // A ZyList slice returns a fresh ZyList (`__zy_list_slice`); a string/slice
    // slice returns a subslice (`__zy_slice`). Bounds and step are coerced to i64.
    // Absent bounds are passed as maxInt(i64) so the runtime can apply the
    // correct Python default depending on the step's sign.
    const is_str = tty != null and tty.?.kind == .string;
    const is_bytes = tty != null and tty.?.kind == .bytes;
    const is_barr = tty != null and tty.?.kind == .bytearray;
    const is_dyn = tty != null and tty.?.kind == .dynamic;
    // A list's that may raise where the program catches it (a deque's
    // TypeError, a zero step's ValueError): its raising form.
    const wrap: ?exceptions.RaiseWrap = if (is_list) try exceptions.wrapFor(self, exceptions.listSliceExc(self, node)) else null;
    if (wrap) |wr| try self.ws(wr.prefix);
    if (is_dyn) {
        try self.ws("__zy_any_slice(");
    } else if (is_list) {
        try self.ws(if (wrap != null) "__zy_list_slice_try(" else "__zy_list_slice(");
    } else if (is_str) {
        // Por caracteres: en UTF-8 cortar por bytes parte los acentos.
        try self.ws("__zy_str_slice(");
    } else if (is_bytes) {
        try self.ws("ZyBytes.fromSlice(__zy_slice(");
    } else if (is_barr) {
        try self.ws("ZyBytearray.fromSlice(__zy_slice(");
    } else if (tty != null and tty.?.kind == .range) {
        // `range(10)[1:3]` is `range(1, 3)`.
        try self.ws("__zy_range_slice(");
    } else {
        try self.ws("__zy_slice(");
    }
    try self.emitExpr(s.target, scope);
    if (is_bytes) try self.ws(".data");
    if (is_barr) try self.ws(".items.items");
    try self.ws(", ");
    if (s.lower) |l| {
        try emitSliceBound(self, l, "std.math.maxInt(i64)", scope);
    } else {
        try self.ws("std.math.maxInt(i64)");
    }
    try self.ws(", ");
    if (s.upper) |u| {
        try emitSliceBound(self, u, "std.math.minInt(i64)", scope);
    } else {
        try self.ws("std.math.minInt(i64)");
    }
    try self.ws(", ");
    if (s.step) |st| {
        try self.emitAsI64(st, scope);
    } else {
        try self.ws("1");
    }
    try self.ws(if (is_bytes or is_barr) "))" else ")");
    if (wrap) |wr| try self.ws(wr.suffix);
}

/// A slice bound that may be None (`xs[a:b]` with `a` an optional or a
/// dynamic value): None is no bound, `absent` (what the slicers read as
/// their default); anything else, its integer.
pub fn emitSliceBound(self: *Codegen, b: *Node, absent: []const u8, scope: *Scope) CodegenError!void {
    const bt = self.typeOf(b);
    if (bt != null and (bt.?.kind == .optional or bt.?.kind == .none or bt.?.kind == .dynamic)) {
        try self.ws("__zy_slice_bound(");
        try self.emitExpr(b, scope);
        try self.w(", {s})", .{absent});
        return;
    }
    // (Saturated: `b[sys.maxsize:]`, `b[:2 ** 70]`.)
    try self.ws("__zy_slice_idx(");
    if (self.typeOf(b)) |t| if (t.kind == .int and t.int.boxed) {
        try self.emitExpr(b, scope);
        try self.ws(")");
        return;
    };
    try self.emitAsI64(b, scope);
    try self.ws(")");
}

/// Whether `node` is an integer operand that the *current* scope holds in a
/// native (unboxed) i64 form. The monomorphizer types every Python `int` as a
/// boxed ZyInt; the native-counter optimization for `for x in range(...)` is a
/// codegen-local decision recorded in the scope, so operand lowering has to
/// consult the scope rather than the node's recorded type.
pub fn identIsNativeInt(self: *Codegen, node: *Node, scope: *Scope) bool {
    _ = self;
    if (node.kind != .identifier) return false;
    const t = scope.lookup(node.data.identifier.name) orelse return false;
    return t.kind == .int and !t.int.boxed;
}

/// Whether `node` is an int literal small enough to be used as a native i64.
/// Is `node` a fixed-width native integer (`x: i128`), or arithmetic on
/// one and literals (`x * 3`), as emitted here?
fn exprIsFixedInt(self: *Codegen, node: *Node, scope: *Scope) bool {
    const fixedT = struct {
        fn f(t: ?*Type) bool {
            const x = t orelse return false;
            return x.kind == .int and !x.int.boxed;
        }
    }.f;
    switch (node.kind) {
        .identifier => return fixedT(scope.lookup(node.data.identifier.name) orelse self.typeOf(node)),
        .binary_op => {
            const b = node.data.binary_op;
            // What the monomorphizer made a Python `int` with a machine integer
            // of up to 64 bits on a side is the exact Python result
            // (`emitBinary`'s `__zy_wide_int`); a wider one (`i128`) computes
            // natively, as its operands decide.
            if (b.op == .add or b.op == .sub or b.op == .mul or b.op == .bit_and or b.op == .bit_or or b.op == .bit_xor) if (self.typeOf(node)) |t| if (t.kind == .int and t.int.boxed) {
                const n64 = struct {
                    fn f(x: ?*Type) bool {
                        return x != null and x.?.kind == .int and !x.?.int.boxed and x.?.int.bits <= 64;
                    }
                }.f;
                const lt0 = self.typeOf(b.left);
                const rt0 = self.typeOf(b.right);
                if ((n64(lt0) or n64(rt0)) and lt0 != null and rt0 != null and lt0.?.kind == .int and rt0.?.kind == .int) return false;
            };
            switch (b.op) {
                .add, .sub, .mul, .floordiv, .mod, .bit_and, .bit_or, .bit_xor => {},
                // A shift is as wide as its left operand (`emitBinary`).
                .bit_lshift, .bit_rshift => return exprIsFixedInt(self, b.left, scope),
                else => return fixedT(self.typeOf(node)),
            }
            const l = exprIsFixedInt(self, b.left, scope);
            const r = exprIsFixedInt(self, b.right, scope);
            return (l and (r or isNativeIntLiteral(b.right))) or (r and isNativeIntLiteral(b.left));
        },
        else => return fixedT(self.typeOf(node)),
    }
}

/// The defaults of an operator method's parameters past `self` and the
/// other operand (`__pow__(self, o, mod=None)` called by `**`).
fn emitDunderDefaults(self: *Codegen, cls: []const u8, dname: []const u8, scope: *Scope) CodegenError!void {
    const m = self.m.classMethod(cls, dname) orelse return;
    const ps = m.data.function_def.params;
    if (ps.len <= 2) return;
    for (ps[2..]) |p| {
        if (p.default == null or p.is_vararg or p.is_kwarg) continue;
        try self.ws(", ");
        try @import("call/arguments.zig").emitParamDefault(self, p, null, scope);
    }
}

/// The signed width (in bits) of the exact value of an integer expression
/// computed from machine integers of up to 64 bits and literals an i64
/// holds by `+ - * & | ^`, negation and `~`, when an i128 holds it: each
/// operation's result is bounded by its operands' (a sum by one bit more
/// than the wider, a product by both widths, a bitwise operation by the
/// wider). Null for anything else, or a value an i128 may not hold (the
/// product of two unsigned 64-bit integers).
pub fn wideBits(self: *Codegen, node: *Node, scope: ?*Scope) ?u16 {
    // A literal: the signed width of its value (`1` is 2 bits, not 64).
    if (node.kind == .int_literal and isNativeIntLiteral(node)) {
        const v = node.data.int_literal.value;
        const mag: u128 = @intCast(if (v < 0) -(v + 1) else v);
        return @intCast(129 - @as(u32, @clz(mag)));
    }
    // (A counter the scope holds as a machine integer: `for x in range(n)`.)
    if (scope) |sc| if (identIsNativeI64(node, sc)) return 64;
    // `n.bit_length()` / `n.bit_count()` of any int, whatever type it is
    // given: a count of bits, below 2**48 (an int of that many bits would
    // take 32 TiB).
    if (node.kind == .call) {
        const c = node.data.call;
        if (c.args.len == 0 and c.kwargs.len == 0 and c.callee.kind == .member) {
            const mn = c.callee.data.member.name;
            if (std.mem.eql(u8, mn, "bit_length") or std.mem.eql(u8, mn, "bit_count")) if (self.typeOf(c.callee.data.member.target)) |rt| {
                if (rt.kind == .int or rt.kind == .bool) return 49;
            };
        }
    }
    // (`p[i]` of a `Ptr[u64]`: a machine integer read as a Python int.)
    if (ptrIntElem(self, node)) |et| {
        if (et.int.bits > 64) return null;
        return if (et.int.signed) et.int.bits else et.int.bits + 1;
    }
    const t = self.typeOf(node) orelse return if (isNativeIntLiteral(node)) 64 else null;
    if (t.kind != .int) return null;
    if (!t.int.boxed) {
        if (t.int.bits > 64) return null;
        return if (t.int.signed) t.int.bits else t.int.bits + 1;
    }
    if (isNativeIntLiteral(node)) return 64;
    const w: u16 = switch (node.kind) {
        .binary_op => blk: {
            const b = node.data.binary_op;
            // (`x op= v` of ints is the operation itself: only a container's
            // changes in place, and it is no int.)
            const l = wideBits(self, b.left, scope) orelse return null;
            const r = wideBits(self, b.right, scope) orelse return null;
            break :blk switch (b.op) {
                .add, .sub => @max(l, r) + 1,
                .mul => l + r,
                .bit_and, .bit_or, .bit_xor => @max(l, r),
                // By a count the literal gives (a negative one is Python's
                // ValueError, not computed here).
                .bit_lshift => if (b.right.kind == .int_literal and b.right.data.int_literal.value >= 0 and b.right.data.int_literal.value <= 127) l + @as(u16, @intCast(b.right.data.int_literal.value)) else return null,
                .bit_rshift => if (b.right.kind == .int_literal and b.right.data.int_literal.value >= 0 and b.right.data.int_literal.value <= 127) l else return null,
                else => return null,
            };
        },
        .unary_op => blk: {
            const u = node.data.unary_op;
            const x = wideBits(self, u.operand, scope) orelse return null;
            break :blk switch (u.op) {
                .neg => x + 1,
                .bit_not, .pos => x,
                else => return null,
            };
        },
        else => return null,
    };
    return if (w <= 128) w else null;
}

/// A `wideBits` expression as an i128: its machine integers widened, the
/// operations done in i128 (none overflows: the width bounds them).
pub fn emitWide(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    if (node.kind == .int_literal) return self.w("@as(i128, {s})", .{node.data.int_literal.text});
    if (Codegen.typeIsBoxedInt(self.typeOf(node))) switch (node.kind) {
        .binary_op => {
            const b = node.data.binary_op;
            try self.ws("(");
            try emitWide(self, b.left, scope);
            try self.w(" {s} ", .{zigBinOp(b.op)});
            // (A shift's count, a literal: of the count's type.)
            if (b.op == .bit_lshift or b.op == .bit_rshift)
                try self.w("@as(u7, {s})", .{b.right.data.int_literal.text})
            else
                try emitWide(self, b.right, scope);
            try self.ws(")");
            return;
        },
        .unary_op => {
            const u = node.data.unary_op;
            try self.ws(switch (u.op) {
                .neg => "(-",
                .bit_not => "(~",
                else => "(",
            });
            try emitWide(self, u.operand, scope);
            try self.ws(")");
            return;
        },
        else => {},
    };
    try self.ws("__zy_wide_int(");
    if (!try emitPtrIntRaw(self, node, scope)) try emitIntOperand(self, node, scope, true);
    try self.ws(")");
}

fn isNativeIntLiteral(node: *Node) bool {
    if (node.kind != .int_literal) return false;
    const v = node.data.int_literal.value;
    return v >= std.math.minInt(i64) and v <= std.math.maxInt(i64);
}

/// Whether `node` names a native i64 the scope holds: a `for ... in range()`
/// induction variable bound to its raw counter. (Promoted i128 accumulators
/// are also native but 128 bits wide, and are handled by the i128 paths.)
pub fn identIsNativeI64(node: *Node, scope: *Scope) bool {
    if (node.kind != .identifier) return false;
    const t = scope.lookup(node.data.identifier.name) orelse return false;
    return t.kind == .int and !t.int.boxed and t.int.bits == 64 and t.int.signed;
}

/// Whether `node` can be evaluated in plain i64 arithmetic: native i64 names,
/// i64-sized literals, and `+ - * // %` / negation over those. The range loop
/// lowering only binds a native counter after proving (see
/// `Codegen.nativeIvBitsOk`) that every such expression fits in 63 bits, so
/// plain Zig operators never overflow here.
pub fn nativeCapable(node: *Node, scope: *Scope) bool {
    switch (node.kind) {
        .identifier => return identIsNativeI64(node, scope),
        .int_literal => return isNativeIntLiteral(node),
        .binary_op => {
            const b = node.data.binary_op;
            switch (b.op) {
                .add, .sub, .mul, .floordiv, .mod, .bit_and, .bit_or, .bit_xor => return nativeCapable(b.left, scope) and nativeCapable(b.right, scope),
                else => return false,
            }
        },
        .unary_op => return node.data.unary_op.op == .neg and nativeCapable(node.data.unary_op.operand, scope),
        else => return false,
    }
}

fn hasNativeIdent(node: *Node, scope: *Scope) bool {
    switch (node.kind) {
        .identifier => return identIsNativeI64(node, scope),
        .binary_op => return hasNativeIdent(node.data.binary_op.left, scope) or hasNativeIdent(node.data.binary_op.right, scope),
        .unary_op => return hasNativeIdent(node.data.unary_op.operand, scope),
        else => return false,
    }
}

/// A native-capable expression that involves at least one native name (pure
/// literal arithmetic keeps its usual boxed lowering).
pub fn isNativeIntExpr(node: *Node, scope: *Scope) bool {
    return nativeCapable(node, scope) and hasNativeIdent(node, scope);
}

/// `xs[i]` on a native int list, emitted as its raw i64.
pub fn isNativeListRead(self: *Codegen, node: *Node) bool {
    return node.kind == .index and self.nodeIsNativeIntList(node.data.index.target);
}

pub fn emitNativeListRead(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const idx = node.data.index;
    if (bceProven(self, idx.target, idx.index)) return emitBceElem(self, idx.target, idx.index, scope);
    if (self.bce_proven_nodes.contains(node)) {
        if (idx.target.kind == .identifier) {
            if (self.hoist_slices) |hm| if (hm.get(idx.target.data.identifier.name)) |sv| {
                try self.w("{s}[@intCast(", .{sv});
                try self.emitAsI64(idx.index, scope);
                try self.ws(")]");
                return;
            };
        }
        try self.ws("(@constCast(&");
        try self.emitExpr(idx.target, scope);
        try self.ws(")).items.items[@intCast(");
        try self.emitAsI64(idx.index, scope);
        try self.ws(")]");
        return;
    }
    const wrap = try exceptions.wrapFor(self, "IndexError");
    if (wrap) |wr| try self.w("({s}", .{wr.prefix});
    try self.ws("@constCast(&");
    try self.emitExpr(idx.target, scope);
    try self.ws(if (wrap != null) ").getTry(" else ").get(");
    try self.emitAsI64(idx.index, scope);
    try self.ws(")");
    if (wrap) |wr| try self.w("{s})", .{wr.suffix});
}

/// An element of a list whose bounds the loop guard proved, read through the
/// slice hoisted out of the loop when there is one.
pub fn emitBceElem(self: *Codegen, target: *Node, index: *Node, scope: *Scope) CodegenError!void {
    // The element loop captures each list's element directly.
    if (self.bce_captures) |m| {
        if (target.kind == .identifier) {
            if (m.get(target.data.identifier.name)) |cap| {
                try self.ws(cap);
                return;
            }
        }
    }
    if (self.bce_slices) |m| {
        if (target.kind == .identifier) {
            if (m.get(target.data.identifier.name)) |sl| {
                try self.w("{s}[@intCast(", .{sl});
                try self.emitExpr(index, scope);
                try self.ws(")]");
                return;
            }
        }
    }
    try self.ws("@constCast(&");
    try self.emitExpr(target, scope);
    try self.ws(").items.items[@intCast(");
    try self.emitExpr(index, scope);
    try self.ws(")]");
}

/// `list[iv]` whose bounds the enclosing native range loop's guard proved
/// (0 <= iv < len(list) for every iteration), see stmt.emitRangeFor.
pub fn bceProven(self: *Codegen, target: *Node, index: *Node) bool {
    const m = self.bce_lists orelse return false;
    if (target.kind != .identifier or index.kind != .identifier) return false;
    const iv = m.get(target.data.identifier.name) orelse return false;
    return std.mem.eql(u8, iv, index.data.identifier.name);
}

/// `a and b` / `a or b`: evaluate `a` once, test its truthiness and yield the
/// operand Python yields, both coerced to the expression's type.
/// Los nombres que el lado izquierdo de un `and` deja probados como no
/// `None` (`x is not None and ...`), o los del lado izquierdo de un `or` que
/// prueba `x is None` (`x is None or x > 3`).
fn provenNotNone(n: *Node, for_and: bool, out: *std.ArrayList([]const u8), a: std.mem.Allocator) void {
    if (n.kind == .binary_op and n.data.binary_op.op == (if (for_and) ast.BinOp.logic_and else ast.BinOp.logic_or)) {
        provenNotNone(n.data.binary_op.left, for_and, out, a);
        provenNotNone(n.data.binary_op.right, for_and, out, a);
        return;
    }
    const t = @import("../static_none.zig").noneTest(n) orelse return;
    if (t.true_means_none != for_and) out.append(a, t.name) catch {};
}

/// El tipo de lo que guarda un nombre opcional ya estrechado, o null.
fn narrowedType(self: *Codegen, n: *Node) ?*Type {
    if (n.kind != .identifier) return null;
    if (!self.isNarrowed(n.data.identifier.name)) return null;
    const t = self.typeOf(n) orelse return null;
    if (t.kind != .optional) return null;
    return t.elem;
}

/// `x is not None and <derecho>`: mientras se emite el lado derecho, `x` ya
/// no es None. Devuelve los nombres que se estrecharon aquí.
fn pushNarrow(self: *Codegen, b: ast.BinaryOp) CodegenError![]const []const u8 {
    var proven = std.ArrayList([]const u8).empty;
    provenNotNone(b.left, b.op == .logic_and, &proven, self.arena);
    try provenMembersNotNone(self, b.left, b.op == .logic_and, &proven);
    var added = std.ArrayList([]const u8).empty;
    for (proven.items) |nm| {
        if (!self.isNarrowed(nm)) {
            try self.narrowed.put(nm, {});
            try added.append(self.arena, nm);
        }
    }
    return added.items;
}

/// The names `cond` proves not None where it is true (`for_true`) or false.
fn pushNarrowNode(self: *Codegen, cond: *Node, for_true: bool) CodegenError![]const []const u8 {
    var proven = std.ArrayList([]const u8).empty;
    provenNotNone(cond, for_true, &proven, self.arena);
    try provenMembersNotNone(self, cond, for_true, &proven);
    var added = std.ArrayList([]const u8).empty;
    for (proven.items) |nm| {
        if (!self.isNarrowed(nm)) {
            try self.narrowed.put(nm, {});
            try added.append(self.arena, nm);
        }
    }
    return added.items;
}

/// `obj.attr is not None` (and `and`/`or` chains of it, as `provenNotNone`):
/// the key `obj.attr` the narrowed fields go by.
fn provenMembersNotNone(self: *Codegen, n: *Node, for_and: bool, out: *std.ArrayList([]const u8)) CodegenError!void {
    if (n.kind == .binary_op and n.data.binary_op.op == (if (for_and) ast.BinOp.logic_and else ast.BinOp.logic_or)) {
        try provenMembersNotNone(self, n.data.binary_op.left, for_and, out);
        try provenMembersNotNone(self, n.data.binary_op.right, for_and, out);
        return;
    }
    var c = n;
    var neg = false;
    while (c.kind == .unary_op and c.data.unary_op.op == .not) {
        neg = !neg;
        c = c.data.unary_op.operand;
    }
    if (c.kind != .binary_op) return;
    const b = c.data.binary_op;
    const is_eq = b.op == .is or b.op == .eq;
    const is_ne = b.op == .is_not or b.op == .neq;
    if (!is_eq and !is_ne) return;
    const m = if (b.left.kind == .member and b.right.kind == .none_literal) b.left else if (b.right.kind == .member and b.left.kind == .none_literal) b.right else return;
    if (m.data.member.target.kind != .identifier) return;
    const true_means_none = is_eq != neg;
    if (true_means_none == for_and) return;
    try out.append(self.arena, try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ m.data.member.target.data.identifier.name, m.data.member.name }));
}

fn popNarrow(self: *Codegen, added: []const []const u8) void {
    for (added) |nm| _ = self.narrowed.remove(nm);
}

/// The Zig type a read of a variable declared `declared` converts to when the
/// monomorphizer types it `here` at that point, or null when nothing changes.
fn readConversion(self: *Codegen, declared: *Type, here: *Type) !?[]const u8 {
    // An int held natively (`fastint.zig`) is the same int: its readers
    // take it as it is declared.
    if (here.kind == .int and declared.kind == .int) return null;
    // An object stays the same object (a subclass, a polymorphic base).
    if (here.kind == .instance and declared.kind == .instance) return null;
    switch (here.kind) {
        .unknown, .void, .none => return null,
        .list, .set, .dict => {
            const same = declared.kind == .optional and declared.elem != null and declared.elem.?.eql(here);
            if (!same) return null;
        },
        else => {},
    }
    const tn = try self.paramTypeName(here);
    if (std.mem.indexOf(u8, tn, "anytype") != null) return null;
    if (std.mem.eql(u8, tn, try self.paramTypeName(declared))) return null;
    return tn;
}

/// The operands of a chain of string `+` (`a + b + c`), left to right.
fn collectConcat(self: *Codegen, n: *Node, out: *std.ArrayList(*Node)) CodegenError!void {
    if (n.kind == .binary_op and n.data.binary_op.op == .add and n.target == null) if (self.typeOf(n)) |t| if (t.kind == .string) {
        const b = n.data.binary_op;
        const lt = self.typeOf(b.left);
        const rt = self.typeOf(b.right);
        if ((lt != null and lt.?.kind == .string) or (rt != null and rt.?.kind == .string)) {
            try collectConcat(self, b.left, out);
            try collectConcat(self, b.right, out);
            return;
        }
    };
    try out.append(self.arena, n);
}

/// The user method a node runs, as the monomorphizer chose it
/// (`Node.target`), or null when it runs none.
fn targetMethod(self: *Codegen, node: *const Node) ?@import("../mono.zig").MethodInstance {
    const t = node.target orelse return null;
    if (self.m.methodNamed(t)) |mi| return mi.*;
    return null;
}

/// A condition whose value the types fix (`Node.decided`): that value. What
/// the monomorphizer ruled out has no types, so nothing of it is evaluated;
/// its local names are named in a `@TypeOf` (not run), so Zig still sees
/// them used.
pub fn emitDecided(self: *Codegen, node: *Node, v: bool, scope: *Scope) CodegenError!void {
    var ids = std.ArrayList(*Node).empty;
    collectScopeIdents(self, node, scope, &ids);
    if (ids.items.len == 0) {
        try self.ws(if (v) "true" else "false");
        return;
    }
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("(__sc{d}: {{ ", .{n});
    for (ids.items) |id| {
        // The name itself (it may be the decided condition: `if x:`).
        const d = id.decided;
        id.decided = null;
        defer id.decided = d;
        try self.ws("_ = @TypeOf(");
        try self.emitExpr(id, scope);
        try self.ws("); ");
    }
    try self.w("break :__sc{d} {s}; }})", .{ n, if (v) "true" else "false" });
}

fn emitLogical(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const b = node.data.binary_op;
    const rty = self.typeOf(node);
    // A left operand whose truth the types decide (`prefixes or ()` with
    // `prefixes` always None): the operand Python yields.
    const left_none = if (b.left.kind == .identifier) (if (scope.lookup(b.left.data.identifier.name) orelse self.typeOf(b.left)) |t| (t.kind == .none or
        (t.kind == .optional and (t.elem == null or t.elem.?.kind == .void or t.elem.?.kind == .none))) else false) else false;
    if (b.left.kind == .identifier) if (if (left_none) false else stmt_mod.decideNone(self, b.left, scope)) |l| {
        const yields_left = if (b.op == .logic_or) l else !l;
        try self.emitCoerced(if (yields_left) b.left else b.right, rty, scope);
        return;
    };
    const lt = self.typeOf(b.left);
    const rt = self.typeOf(b.right);
    const all_bool = rty != null and rty.?.kind == .bool and
        lt != null and lt.?.kind == .bool and rt != null and rt.?.kind == .bool;
    // `isinstance(v, C) and <right>` with `v` dynamic: on the right, `v` is
    // what it holds, with its type (as inside `if isinstance(v, C):`).
    if (all_bool and b.op == .logic_and) if (@import("../static_none.zig").dynIsinstance(b.left)) |dn| {
        if (scope.lookup(dn.name)) |vt| if (vt.kind == .dynamic) {
            if (try stmt_mod.dynNarrowType(self, dn.cls)) |nty| {
                const fresh = try self.freshName(dn.name);
                const n = self.tmp_counter;
                self.tmp_counter += 1;
                try self.ws("(");
                try self.emitExpr(b.left, scope);
                try self.w(" and __dn{d}: {{ const {s} = __zy_dyn_as({s}, {s}); _ = &{s}; break :__dn{d} ", .{ n, fresh, try types.zigTypeName(self.arena, nty), try self.sanitizeIdent(dn.name), fresh, n });
                const prev = self.name_alias.get(dn.name);
                try self.name_alias.put(dn.name, fresh);
                var inner = Scope.initChild(self.arena, scope);
                try inner.put(dn.name, nty);
                try self.emitExpr(b.right, &inner);
                if (prev) |p| try self.name_alias.put(dn.name, p) else _ = self.name_alias.remove(dn.name);
                try self.ws("; })");
                return;
            }
        };
    };
    if (all_bool) {
        try self.ws("(");
        try self.emitExpr(b.left, scope);
        try self.ws(if (b.op == .logic_and) " and " else " or ");
        const added = try pushNarrow(self, b);
        try self.emitExpr(b.right, scope);
        popNarrow(self, added);
        try self.ws(")");
        return;
    }
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    const dyn = rty != null and rty.?.kind == .dynamic;
    const as_float = rty != null and rty.?.kind == .float;
    try self.w("__lgc{d}: {{ const __lv{d} = ", .{ n, n });
    try self.emitExpr(b.left, scope);
    try self.w("; break :__lgc{d} if (", .{n});
    try emitTempTruth(self, lt, n);
    try self.ws(") ");
    // `x or 0` con `x` opcional y un resultado que no lo es: si `x` es
    // verdadero no es None, y se toma lo que guarda.
    const unwrap = lt != null and lt.?.kind == .optional and rty != null and rty.?.kind != .optional and rty.?.kind != .dynamic;
    const emitLeftTmp = struct {
        fn go(cg2: *Codegen, id: u32, d: bool, f: bool, ltp: ?*Type, uw: bool, res: ?*Type) CodegenError!void {
            const suf: []const u8 = if (uw) ".?" else "";
            const inner_float = if (uw) (ltp.?.elem != null and ltp.?.elem.?.kind == .float) else (ltp != null and ltp.?.kind == .float);
            if (d) {
                try cg2.w("ZyAny.from(__lv{d}{s})", .{ id, suf });
            } else if (f and !inner_float) {
                try cg2.w("__zy_toF64(__lv{d}{s})", .{ id, suf });
            } else if (res != null and res.?.kind != .unknown and res.?.kind != .void and !uw and (ltp == null or !ltp.?.eql(res.?))) {
                // (In the result's type: `prefixes or ()` with a fixed tuple
                // on the left and a tuple of any length as the result.)
                try cg2.w("__zy_conv_as({s}, __lv{d})", .{ try types.zigTypeName(cg2.arena, res.?), id });
            } else {
                try cg2.w("__lv{d}{s}", .{ id, suf });
            }
        }
    }.go;
    const added = try pushNarrow(self, b);
    if (b.op == .logic_and) {
        try emitRhsCoerced(self, b.right, rty, dyn, as_float, scope);
        popNarrow(self, added);
        try self.ws(" else ");
        try emitLeftTmp(self, n, dyn, as_float, lt, unwrap, rty);
    } else {
        try emitLeftTmp(self, n, dyn, as_float, lt, unwrap, rty);
        try self.ws(" else ");
        try emitRhsCoerced(self, b.right, rty, dyn, as_float, scope);
        popNarrow(self, added);
    }
    try self.ws("; }");
}

/// The truth of the left operand of `and`/`or`, held in `__lv{n}` (of type
/// `lt`): an object's `__bool__` (else its `__len__`) as `emitTruthy` runs
/// them, through an optional too (None is false); else `__zy_truthy`.
fn emitTempTruth(self: *Codegen, lt: ?*Type, n: u32) CodegenError!void {
    const t0 = lt orelse return self.w("__zy_truthy(__lv{d})", .{n});
    const opt = t0.kind == .optional and t0.elem != null;
    const t = if (opt) t0.elem.? else t0;
    const cn = t.class_name;
    const dunder: ?[]const u8 = if (t.kind != .instance or t.is_class_ref or !self.m.classes.contains(cn))
        null
    else if (self.m.classMethod(cn, "__bool__") != null) "__bool__" else if (self.m.classMethod(cn, "__len__") != null) "__len__" else null;
    const d = dunder orelse return self.w("__zy_truthy(__lv{d})", .{n});
    const recv = try std.fmt.allocPrint(self.arena, "{s}__lv{d}{s}{s}", .{ if (t.is_polymorphic) "@constCast(&" else "", n, if (opt) "o" else "", if (t.is_polymorphic) ")" else "" });
    if (opt) try self.w("if (__lv{d}) |__lv{d}o| ", .{ n, n });
    const wr = try truthWrap(self, cn, d);
    try self.w("{s}{s}({s}_{s}({s})){s}", .{ wr.prefix, if (std.mem.eql(u8, d, "__bool__")) "__zy_bool_ret_try" else "__zy_len_truth_try", cn, d, recv, wr.suffix });
    if (opt) try self.ws(" else false");
}

fn emitRhsCoerced(self: *Codegen, e: *Node, rty: ?*Type, dyn: bool, as_float: bool, scope: *Scope) CodegenError!void {
    if (dyn) {
        try self.ws("ZyAny.from(");
        try self.emitExpr(e, scope);
        try self.ws(")");
    } else if (as_float) {
        try self.emitAsF64(e, scope);
    } else {
        try self.emitCoerced(e, rty, scope);
    }
}

/// Whether a divisor can be zero at run time (anything but a nonzero literal).
pub fn divisorMayBeZero(node: *Node) bool {
    return switch (node.kind) {
        .int_literal => node.data.int_literal.value == 0,
        .float_literal => node.data.float_literal.value == 0.0,
        // (A negated one, `-2`: zero only if what it negates is.)
        .unary_op => if (node.data.unary_op.op == .neg or node.data.unary_op.op == .pos) divisorMayBeZero(node.data.unary_op.operand) else true,
        else => true,
    };
}

/// Open/close a zero check around a divisor of `/`, `//` or `%` (Python raises
/// ZeroDivisionError). When the program can catch it, the check raises a
/// Zython exception through the usual propagation (a `try` protected region
/// breaks to its handler; an error-returning function uses `try`); otherwise
/// it reports the uncaught exception and exits like Python.
pub fn openDivisorCheck(self: *Codegen, divisor: *Node, op: *Node) CodegenError![]const u8 {
    if (!divisorMayBeZero(divisor)) return "";
    // The operator's column rides in the line's high bits, for the
    // traceback's `^^` (runtime `__zy_zero_div_set`).
    const line: usize = if (op.line == divisor.line and op.col > 0 and op.col < 4096 and divisor.line < (1 << 20)) divisor.line | (@as(usize, op.col) << 20) else divisor.line;
    // In the copy of an inlined function: its frames, pushed only if it fails.
    // (The division's: its divisor may be the caller's own argument.)
    if (self.inline_chains.get(op) orelse self.inline_chains.get(divisor)) |ch| return openInlinedCheck(self, self.catches_zde, "__zy_nz", line, ch);
    return openRaisingCall(self, self.catches_zde, "__zy_nz", line);
}

fn openInlinedCheck(self: *Codegen, catches: bool, base: []const u8, line: usize, ch: @import("inline.zig").InlChain) CodegenError![]const u8 {
    var fr = std.ArrayList(u8).empty;
    try fr.appendSlice(self.arena, "&.{");
    for (ch.frames, 0..) |f, i| try fr.print(self.arena, "{s}.{{ \"{s}\", \"{f}\", {d} }}", .{ if (i > 0) ", " else " ", f.name, std.zig.fmtString(f.file), f.line });
    try fr.appendSlice(self.arena, " }");
    // (Where it fails: in the innermost function copied here, of its file.)
    const file = if (ch.frames.len > 0 and ch.frames[0].file.len > 0) try std.fmt.allocPrint(self.arena, "{f}", .{std.zig.fmtString(ch.frames[0].file)}) else self.src_file;
    if (catches) {
        if (self.cur_try_label) |label| {
            try self.w("({s}_inl_at(", .{base});
            return std.fmt.allocPrint(self.arena, ", \"{s}\", {d}, {s}, {d}) catch {{ {s} = true; {s} = __zy_exc.type_id; break :{s}; }})", .{ file, line, fr.items, ch.caller_line, self.cur_try_flag.?, self.cur_try_id.?, label });
        }
        if (self.cur_can_raise) {
            try self.w("(try {s}_inl_at(", .{base});
            return try std.fmt.allocPrint(self.arena, ", \"{s}\", {d}, {s}, {d}))", .{ file, line, fr.items, ch.caller_line });
        }
    }
    try self.w("{s}_inl_fatal_at(", .{base});
    return try std.fmt.allocPrint(self.arena, ", \"{s}\", {d}, {s}, {d})", .{ file, line, fr.items, ch.caller_line });
}

/// Abre la llamada a una operación del runtime que puede lanzar y devuelve lo
/// que la cierra. El runtime la da en dos formas: `<base>_at`, que devuelve el
/// error para que lo recoja un `try` del programa, y `<base>_fatal_at`, que
/// informa la excepción no capturada y sale como Python. La segunda es la
/// única que hace falta cuando nada en el programa puede capturarla.
fn openRaisingCall(self: *Codegen, catches: bool, base: []const u8, line: usize) CodegenError![]const u8 {
    if (catches) {
        if (self.cur_try_label) |label| {
            try self.w("({s}_at(", .{base});
            return std.fmt.allocPrint(self.arena, ", \"{s}\", {d}) catch {{ {s} = true; {s} = __zy_exc.type_id; break :{s}; }})", .{ self.src_file, line, self.cur_try_flag.?, self.cur_try_id.?, label });
        }
        if (self.cur_can_raise) {
            try self.w("(try {s}_at(", .{base});
            return try std.fmt.allocPrint(self.arena, ", \"{s}\", {d}))", .{ self.src_file, line });
        }
    }
    try self.w("{s}_fatal_at(", .{base});
    return try std.fmt.allocPrint(self.arena, ", \"{s}\", {d})", .{ self.src_file, line });
}

/// Un string recién construido que solo existe como operando: `lower(v)` en
/// `lower(v) == "none"`, `a + b` en `(a + b) in s`. Nadie más lo ve, así que
/// se puede soltar en cuanto se ha comparado. Sin esto quedaba en el montón
/// para siempre: solo se liberaban los valores con nombre.
fn transientStr(self: *Codegen, e: *Node) bool {
    if (e.kind == .identifier or e.kind == .string_literal) return false;
    const t = self.typeOf(e) orelse return false;
    if (t.kind != .string) return false;
    return stmt_mod.freshStringPub(self, e, t);
}

/// Una comparación (`==`, `in`, `<`...) con algún operando string temporal se
/// emite como un bloque que guarda los dos operandos (los dos, en orden, para
/// no cambiar el orden de evaluación), compara y suelta los temporales. El
/// bloque está en el sitio de la comparación, así que un `and`/`or` que no la
/// evalúa tampoco evalúa ni suelta nada.
fn emitTransientCompare(self: *Codegen, node: *Node, scope: *Scope) CodegenError!bool {
    const b = node.data.binary_op;
    switch (b.op) {
        .eq, .neq, .lt, .gt, .le, .ge, .in, .not_in => {},
        else => return false,
    }
    const lt = transientStr(self, b.left);
    const rt = transientStr(self, b.right);
    if (!lt and !rt) return false;
    const id = self.tmp_counter;
    self.tmp_counter += 1;
    const ln = try std.fmt.allocPrint(self.arena, "__tl{d}", .{id});
    const rn = try std.fmt.allocPrint(self.arena, "__tr{d}", .{id});
    try self.w("(__ts{d}: {{ const {s} = ", .{ id, ln });
    try self.emitExpr(b.left, scope);
    try self.w("; const {s} = ", .{rn});
    try self.emitExpr(b.right, scope);
    try self.ws("; ");
    // Los operandos pasan a ser esos nombres (con sus tipos) y la comparación
    // se emite como siempre; después se dejan como estaban.
    const saved_l = b.left.*;
    const saved_r = b.right.*;
    b.left.* = .{ .kind = .identifier, .line = saved_l.line, .col = saved_l.col, .type_id = saved_l.type_id, .data = .{ .identifier = .{ .name = ln } } };
    b.right.* = .{ .kind = .identifier, .line = saved_r.line, .col = saved_r.col, .type_id = saved_r.type_id, .data = .{ .identifier = .{ .name = rn } } };
    defer {
        b.left.* = saved_l;
        b.right.* = saved_r;
    }
    try self.w("const __tv{d} = ", .{id});
    try emitBinary(self, node, scope);
    try self.ws("; ");
    if (lt) try self.w("__zy_free_value({s}); ", .{ln}) else try self.w("_ = &{s}; ", .{ln});
    if (rt) try self.w("__zy_free_value({s}); ", .{rn}) else try self.w("_ = &{s}; ", .{rn});
    try self.w("break :__ts{d} __tv{d}; }})", .{ id, id });
    return true;
}

/// `**` con al menos un operando float: el de `float.__pow__`, que puede lanzar.
pub fn isFloatPow(self: *Codegen, b: ast.BinaryOp) bool {
    if (b.op != .pow) return false;
    const lt = self.typeOf(b.left);
    const rt = self.typeOf(b.right);
    return (lt != null and lt.?.kind == .float) or (rt != null and rt.?.kind == .float) or
        ast.isNegIntLiteral(b.right);
}

/// Specialize constant float exponents (`x ** 2`, `x ** 0.5`, `x ** -0.5`,
/// `x ** 1.5`, `x ** 3`) into hardware instructions (`x*x`, `@sqrt(x)`, etc.).
fn specializedPowBase(e: *Node) ?[]const u8 {
    return switch (e.kind) {
        .int_literal => switch (e.data.int_literal.value) {
            2 => "__zy_fsq",
            3 => "__zy_fcube",
            else => null,
        },
        .float_literal => blk: {
            const v = e.data.float_literal.value;
            if (v == 2.0) break :blk "__zy_fsq";
            if (v == 0.5) break :blk "__zy_fsqrt";
            if (v == -0.5) break :blk "__zy_frsqrt";
            if (v == 1.5) break :blk "__zy_fpow15";
            if (v == 3.0) break :blk "__zy_fcube";
            break :blk null;
        },
        .unary_op => blk: {
            if (e.data.unary_op.op == .neg and e.data.unary_op.operand.kind == .float_literal and
                e.data.unary_op.operand.data.float_literal.value == 0.5)
                break :blk "__zy_frsqrt";
            break :blk null;
        },
        else => null,
    };
}

/// Emit a native-capable expression as an i64 value.
pub fn emitNativeInt(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    // Una subexpresión que puede pasar de 63 bits (`(i * i * i) % m`): todo
    // en i128 y el resultado de vuelta a i64 (cabe: `exprBitsOk` lo exige).
    if (Codegen.maxSubBits(node) > 63 and Codegen.maxSubBits(node) <= 127) {
        try self.ws("@as(i64, @truncate(");
        try emitNativeIntW(self, node, scope, true);
        try self.ws("))");
        return;
    }
    return emitNativeIntW(self, node, scope, false);
}

fn emitNativeIntW(self: *Codegen, node: *Node, scope: *Scope, wide: bool) CodegenError!void {
    const T = if (wide) "i128" else "i64";
    switch (node.kind) {
        .identifier => if (wide) {
            try self.ws("@as(i128, ");
            try self.emitExpr(node, scope);
            try self.ws(")");
        } else try self.emitExpr(node, scope),
        .int_literal => try self.w("@as({s}, {d})", .{ T, node.data.int_literal.value }),
        .binary_op => {
            const b = node.data.binary_op;
            switch (b.op) {
                .add, .sub, .mul, .bit_and, .bit_or, .bit_xor => {
                    try self.ws("(");
                    try emitNativeIntW(self, b.left, scope, wide);
                    try self.w(" {s} ", .{zigBinOp(b.op)});
                    try emitNativeIntW(self, b.right, scope, wide);
                    try self.ws(")");
                },
                .floordiv, .mod => {
                    try self.ws(if (b.op == .floordiv) "__zy_nfloordiv(" else "__zy_nmod(");
                    try emitNativeIntW(self, b.left, scope, wide);
                    try self.ws(", ");
                    const close = try openDivisorCheck(self, b.right, node);
                    try emitNativeIntW(self, b.right, scope, wide);
                    try self.ws(close);
                    try self.ws(")");
                },
                else => unreachable,
            }
        },
        .unary_op => {
            try self.ws("(-");
            try emitNativeIntW(self, node.data.unary_op.operand, scope, wide);
            try self.ws(")");
        },
        else => unreachable,
    }
}

/// Emit an operand coerced to a ZyInt value (boxing native ints/literals).
/// Un nombre opcional ya estrechado (`if v is not None:`), usado como
/// número: su contenido, `v.?`. Devuelve el tipo del contenido, o null si no
/// aplica.
fn narrowedPayload(self: *Codegen, node: *Node, scope: *Scope) CodegenError!?*Type {
    if (node.kind != .identifier) return null;
    const nm = node.data.identifier.name;
    if (!self.isNarrowed(nm)) return null;
    // En un generador el ámbito de emisión está vacío: vale el tipo del campo
    // del generador (lo que guarda en todos sus estados), si no el del nodo.
    const gen_t: ?*Type = if (self.cur_gen_types) |gt| gt.get(nm) else null;
    const d = scope.lookup(nm) orelse gen_t orelse self.typeOf(node) orelse return null;
    if (d.kind != .optional) return null;
    const p = d.elem orelse return null;
    const saved = self.no_auto_unwrap;
    self.no_auto_unwrap = true;
    defer self.no_auto_unwrap = saved;
    try self.emitExpr(node, scope);
    try self.ws(".?");
    return p;
}

pub fn emitAsZyInt(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    if (node.kind == .identifier and self.isNarrowed(node.data.identifier.name)) {
        if (scope.lookup(node.data.identifier.name) orelse self.typeOf(node)) |d| if (d.kind == .optional and d.elem != null and Codegen.typeIsBoxedInt(d.elem)) {
            _ = try narrowedPayload(self, node, scope);
            return;
        };
    }
    if (isNativeIntExpr(node, scope)) {
        // `@intCast` porque un entero nativo puede ser de otro ancho o sin
        // signo: `u64` viene de una función de C y en Python es el mismo
        // entero, así que se ensancha al entrar en la caja.
        try self.ws("ZyInt.fromI64(@intCast(");
        try emitNativeInt(self, node, scope);
        try self.ws("))");
        return;
    }
    if (identIsNativeInt(self, node, scope)) {
        try self.ws("__zy_zint(");
        try self.emitExpr(node, scope);
        try self.ws(")");
        return;
    }
    if (self.nodeIsBoxedInt(node)) {
        try self.emitExpr(node, scope);
    } else {
        try self.ws("__zy_zint(");
        try self.emitExpr(node, scope);
        try self.ws(")");
    }
}

/// Emit a binary operation. Several Python operators have no direct Zig
/// equivalent and are emitted as calls into the generated runtime (`__zy`).
/// Emit an integer operand, rendering an int literal as a plain Zig integer
/// when the operation has been lowered to native i64 arithmetic.
fn emitIdentityOperand(self: *Codegen, node: *Node, scope: *Scope, native: bool) CodegenError!void {
    if (native and node.kind == .int_literal) {
        try self.ws(node.data.int_literal.text);
        return;
    }
    // `x is None` pregunta por el opcional mismo: un nombre estrechado no se
    // desenvuelve (en un bucle que lo reasigna, puede volver a ser None).
    const saved = self.no_auto_unwrap;
    if (node.kind == .identifier) self.no_auto_unwrap = true;
    defer self.no_auto_unwrap = saved;
    try self.emitExpr(node, scope);
}

fn emitIntOperand(self: *Codegen, node: *Node, scope: *Scope, native: bool) CodegenError!void {
    if (native and node.kind == .int_literal) {
        try self.ws(node.data.int_literal.text);
        return;
    }
    if (try narrowedPayload(self, node, scope) != null) return;
    // (Python-int arithmetic whose exact value an i128 holds: computed as
    // one, never made a Python int.)
    if (native and (node.kind == .binary_op or node.kind == .unary_op) and Codegen.typeIsBoxedInt(self.typeOf(node)) and wideBits(self, node, scope) != null)
        return emitWide(self, node, scope);
    // (An operation the caller computes natively, `exprIsFixedInt`, that
    // this node's type makes a Python int when emitted: its exact value as
    // a machine integer again.)
    if (native and (node.kind == .binary_op or node.kind == .unary_op) and Codegen.typeIsBoxedInt(self.typeOf(node))) {
        try self.ws("__zy_wide_int(");
        try self.emitExpr(node, scope);
        try self.ws(")");
        return;
    }
    try self.emitExpr(node, scope);
}

/// `"hola %d, %s" % (n, s)` como la f-string `f"hola {n}, {s}"`, si el formato
/// es un literal con solo `%s`, `%d`/`%i` (de enteros) y `%%`, y el número de
/// argumentos cuadra. Si no, null (y se usa el formateador general).
/// What `fmt % args` may raise (its arguments do not fit the format).
pub const pct_excs = "TypeError|ValueError|KeyError|OverflowError";

pub fn pctAsFString(self: *Codegen, b: ast.BinaryOp) CodegenError!?*Node {
    if (b.left.kind != .string_literal) return null;
    // One value that is no literal tuple: a tuple or a value of any type
    // may hold several arguments.
    if (b.right.kind != .tuple) if (self.typeOf(b.right)) |rt| if (rt.kind == .tuple or rt.kind == .dynamic or rt.kind == .list or rt.kind == .dict) return null;
    const fmt = b.left.data.string_literal.value;
    const args: []*Node = if (b.right.kind == .tuple) b.right.data.tuple.elements else @as([*]*Node, @ptrCast(@constCast(&b.right)))[0..1];
    var parts = std.ArrayList(*Node).empty;
    var lit = std.ArrayList(u8).empty;
    var ai: usize = 0;
    var i: usize = 0;
    while (i < fmt.len) : (i += 1) {
        if (fmt[i] != '%') {
            try lit.append(self.arena, fmt[i]);
            continue;
        }
        if (i + 1 >= fmt.len) return null;
        const conv = fmt[i + 1];
        i += 1;
        if (conv == '%') {
            try lit.append(self.arena, '%');
            continue;
        }
        if (conv != 's' and conv != 'd' and conv != 'i') return null;
        if (ai >= args.len) return null;
        const arg = args[ai];
        ai += 1;
        if (conv != 's') {
            // `%d` de un float trunca y de un bool da 1/0: solo enteros.
            const t = self.typeOf(arg) orelse return null;
            if (t.kind != .int) return null;
        }
        try parts.append(self.arena, try strLitNode(self, lit.items, b.left));
        lit = .empty;
        try parts.append(self.arena, arg);
    }
    if (ai != args.len) return null;
    try parts.append(self.arena, try strLitNode(self, lit.items, b.left));
    const n = try self.arena.create(Node);
    n.* = .{ .kind = .fstring, .line = b.left.line, .col = b.left.col, .data = .{ .fstring = .{ .parts = try parts.toOwnedSlice(self.arena) } } };
    return n;
}

fn strLitNode(self: *Codegen, text: []const u8, like: *Node) CodegenError!*Node {
    const n = try self.arena.create(Node);
    n.* = .{ .kind = .string_literal, .line = like.line, .col = like.col, .type_id = like.type_id, .data = .{ .string_literal = .{ .value = try self.arena.dupe(u8, text) } } };
    return n;
}

pub fn emitBinary(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const b = node.data.binary_op;
    // `x op= v` on a list, dict, set or bytearray: the object changes in
    // place and is the value (`__zy_inplace`).
    if (b.inplace) if (self.typeOf(b.left)) |lt| if (@import("../mono/types_resolve/expr_operators.zig").inplaceOp(lt, self.typeOf(b.right), b.op)) |c| {
        try self.w("__zy_inplace('{c}', @constCast(&", .{c});
        try self.emitExpr(b.left, scope);
        try self.ws("), ");
        if (lt.kind == .list) try coll.emitElem(self, b.right, coll.isDynamicElem(lt), scope) else try self.emitExpr(b.right, scope);
        try self.ws(")");
        return;
    };
    // `<`... between two values of calls that give nothing (an abstract
    // property's `...`): None with None, Python's TypeError when it runs,
    // after both are evaluated.
    if (b.op == .lt or b.op == .gt or b.op == .le or b.op == .ge) if (self.typeOf(b.left)) |lt| if (self.typeOf(b.right)) |rt| if (lt.kind == .void and rt.kind == .void) {
        const n = self.tmp_counter;
        self.tmp_counter += 1;
        const wrap = (try exceptions.wrapFor(self, "TypeError")) orelse exceptions.RaiseWrap{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
        const mo = @import("../mono/types_resolve/expr_operators.zig");
        try self.w("(__zvc{d}: {{ ", .{n});
        try self.emitExpr(b.left, scope);
        try self.ws("; ");
        try self.emitExpr(b.right, scope);
        try self.w("; break :__zvc{d} __zy_conv_as(bool, {s}__zy_sys___zy_type_error_try(\"'{s}' not supported between instances of 'NoneType' and 'NoneType'\"){s}); }})", .{ n, wrap.prefix, mo.binOpSymbol(b.op), wrap.suffix });
        return;
    };
    // `@` between values that do not define it: Python's TypeError.
    if (b.op == .matmul) if (self.typeOf(b.left)) |lt| if (self.typeOf(b.right)) |rt| {
        const objish = struct {
            fn f(t: *Type) bool {
                return t.kind == .instance or t.kind == .dynamic or t.kind == .unknown;
            }
        }.f;
        if (!objish(lt) and !objish(rt) and !self.uses_arrays) {
            const wrap = (try exceptions.wrapFor(self, "TypeError")) orelse exceptions.RaiseWrap{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
            const mo = @import("../mono/types_resolve/expr_operators.zig");
            // (Typed as the left operand: it never gives a value.)
            try self.w("{s}__zy_type_error_like_try(", .{wrap.prefix});
            try self.emitExpr(b.left, scope);
            try self.w(", \"unsupported operand type(s) for @: '{s}' and '{s}'\"){s}", .{ mo.pyTypeName(lt), mo.pyTypeName(rt), wrap.suffix });
            return;
        }
    };
    // `t == 0` with `t` a number or None (`gettimeout()`) and the other side
    // another kind of number: None is unequal, else the numbers compare as
    // Python compares them. Each side is evaluated once, left first.
    if (b.op == .eq or b.op == .neq) if (self.typeOf(b.left)) |lt| if (self.typeOf(b.right)) |rt| {
        const num = struct {
            fn f(t: *Type) bool {
                return t.kind == .int or t.kind == .float or t.kind == .bool;
            }
        }.f;
        const lopt = lt.kind == .optional and lt.elem != null and num(lt.elem.?) and num(rt) and !lt.elem.?.eql(rt);
        const ropt = rt.kind == .optional and rt.elem != null and num(rt.elem.?) and num(lt) and !rt.elem.?.eql(lt);
        if (lopt or ropt) {
            const n = self.tmp_counter;
            self.tmp_counter += 1;
            var sc = Scope.initChild(self.arena, scope);
            const ln = try std.fmt.allocPrint(self.arena, "__oql{d}", .{n});
            const rn = try std.fmt.allocPrint(self.arena, "__oqr{d}", .{n});
            const pn = try std.fmt.allocPrint(self.arena, "__oqp{d}", .{n});
            const lp = if (lopt) lt.elem.? else lt;
            const rp = if (ropt) rt.elem.? else rt;
            try sc.put(ln, lt);
            try sc.put(rn, rt);
            try sc.put(pn, if (lopt) lp else rp);
            const mk = struct {
                fn f(cg: *Codegen, at: *Node, name: []const u8, t: *Type) !*Node {
                    const id = try cg.arena.create(Node);
                    id.* = .{ .kind = .identifier, .line = at.line, .col = at.col, .file = at.file, .type_id = cg.m.tid(t), .data = .{ .identifier = .{ .name = name } } };
                    return id;
                }
            }.f;
            const cmp = try self.arena.create(Node);
            cmp.* = node.*;
            cmp.data = .{ .binary_op = .{ .op = b.op, .left = if (lopt) try mk(self, b.left, pn, lp) else try mk(self, b.left, ln, lt), .right = if (ropt) try mk(self, b.right, pn, rp) else try mk(self, b.right, rn, rt) } };
            try self.w("(__oq{d}: {{ const {s} = ", .{ n, ln });
            try self.emitExpr(b.left, scope);
            try self.w("; const {s} = ", .{rn});
            try self.emitExpr(b.right, scope);
            try self.w("; _ = &{s}; _ = &{s}; break :__oq{d} if ({s}) |{s}| ", .{ ln, rn, n, if (lopt) ln else rn, pn });
            try self.emitExpr(cmp, &sc);
            try self.w(" else {s}; }})", .{if (b.op == .neq) "true" else "false"});
            return;
        }
    };
    // A machine integer mixed with a Python `int` (`x + 1`, x a `u8`): the
    // exact Python result, of any size (Python's arithmetic on the int
    // each operand is); storing it back in a `u8` checks the range.
    // (A shift by a literal too, when its exact value an i128 holds.)
    if (b.op == .add or b.op == .sub or b.op == .mul or b.op == .bit_and or b.op == .bit_or or b.op == .bit_xor or
        ((b.op == .bit_lshift or b.op == .bit_rshift) and wideBits(self, node, scope) != null)) if (self.typeOf(node)) |nt| if (nt.kind == .int and nt.int.boxed) {
        const lt0 = self.typeOf(b.left);
        const rt0 = self.typeOf(b.right);
        const native = struct {
            fn f(t: ?*types.Type) bool {
                return t != null and t.?.kind == .int and !t.?.int.boxed and t.?.int.bits <= 64;
            }
        }.f;
        const intish = struct {
            fn f(t: ?*types.Type) bool {
                return t != null and t.?.kind == .int;
            }
        }.f;
        // (Its exact value fits in an i128, `wideBits`: computed as one,
        // and made a Python int once. Arithmetic on range counters whose
        // bits the loop proved, `isNativeIntExpr`: in an i64, below.)
        if (wideBits(self, node, scope) != null and !isNativeIntExpr(node, scope)) {
            try self.ws("ZyInt.fromI128(");
            try emitWide(self, node, scope);
            try self.ws(")");
            return;
        }
        if ((native(lt0) or native(rt0)) and intish(lt0) and intish(rt0)) {
            const f: []const u8 = switch (b.op) {
                .add => "add",
                .sub => "sub",
                .mul => "mul",
                .bit_and => "bit_and",
                .bit_or => "bit_or",
                else => "bit_xor",
            };
            try self.w("ZyInt.{s}(__zy_zyint_of(", .{f});
            try emitIntOperand(self, b.left, scope, true);
            try self.ws("), __zy_zyint_of(");
            try emitIntOperand(self, b.right, scope, true);
            try self.ws("))");
            return;
        }
    };
    // A machine integer (`u8`, `i32`, `Int[N]`, up to 128 bits) wraps around
    // on overflow, as in C and Codon (`255 + 1` is 0 in a `u8`).
    if (b.op == .add or b.op == .sub or b.op == .mul) if (self.typeOf(node)) |nt| if (nt.kind == .int and !nt.int.boxed and nt.int.bits <= 128) {
        const lt0 = self.typeOf(b.left);
        const rt0 = self.typeOf(b.right);
        if (lt0 != null and rt0 != null and lt0.?.kind == .int and rt0.?.kind == .int) {
            try self.w("__zy_wrap({s}, '{c}', ", .{ try types.zigTypeName(self.arena, nt), @as(u8, switch (b.op) {
                .add => '+',
                .sub => '-',
                else => '*',
            }) });
            try emitIntOperand(self, b.left, scope, true);
            try self.ws(", ");
            try emitIntOperand(self, b.right, scope, true);
            try self.ws(")");
            return;
        }
    };
    // SIMD vectors: lane by lane, scalars to every lane.
    {
        const ltv = self.typeOf(b.left);
        const rtv = self.typeOf(b.right);
        const isv = struct {
            fn f(t: ?*types.Type) bool {
                return t != null and t.?.kind == .instance and t.?.elem != null and std.mem.eql(u8, t.?.class_name, "__ZyVec");
            }
        }.f;
        if (isv(ltv) or isv(rtv)) {
            const vt = if (isv(ltv)) ltv.? else rtv.?;
            const vn = try types.zigTypeName(self.arena, vt);
            const fn_op: ?[]const u8 = switch (b.op) {
                .div => "__zy_vec_div",
                .floordiv => "__zy_vec_floordiv",
                .mod => "__zy_vec_mod",
                else => null,
            };
            if (fn_op) |f| {
                try self.w("{s}(__zy_vec_splat({s}, ", .{ f, vn });
                try self.emitExpr(b.left, scope);
                try self.ws("), ");
                try self.emitExpr(b.right, scope);
                try self.ws(")");
                return;
            }
            const zop: ?[]const u8 = switch (b.op) {
                .add => "+",
                .sub => "-",
                .mul => "*",
                .lt => "<",
                .gt => ">",
                .le => "<=",
                .ge => ">=",
                .eq => "==",
                .neq => "!=",
                .bit_and => "&",
                .bit_or => "|",
                .bit_xor => "^",
                else => null,
            };
            if (zop) |o| {
                try self.w("(__zy_vec_splat({s}, ", .{vn});
                try self.emitExpr(b.left, scope);
                try self.w(") {s} __zy_vec_splat({s}, ", .{ o, vn });
                try self.emitExpr(b.right, scope);
                try self.ws("))");
                return;
            }
        }
    }
    // Typed pointers (`zython.lowlevel`): moving, distance, identity.
    if (self.typeOf(b.left)) |lt| if (lt.kind == .instance and lt.elem != null and std.mem.eql(u8, lt.class_name, "__ZyPtr")) {
        const rt = self.typeOf(b.right);
        const rptr = rt != null and rt.?.kind == .instance and std.mem.eql(u8, rt.?.class_name, "__ZyPtr");
        const op: ?[]const u8 = switch (b.op) {
            .add => "add",
            .sub => if (rptr) "diff" else "sub",
            .eq, .is => "eq",
            .neq, .is_not => "eq",
            else => null,
        };
        if (op) |o| {
            if (b.op == .neq or b.op == .is_not) try self.ws("!");
            if (rptr and b.op == .sub) try self.ws("ZyInt.fromI64(");
            try self.ws("(");
            try self.emitExpr(b.left, scope);
            try self.w(").{s}(", .{o});
            // `p + k` / `p - k`: the offset as a machine integer, as an
            // index is (`emitPtrIndex`), not a Python int made and taken
            // apart (`W + j * 176` in a loop).
            if (!rptr and (b.op == .add or b.op == .sub)) try emitPtrIndex(self, b.right, scope) else try self.emitExpr(b.right, scope);
            try self.ws(")");
            if (rptr and b.op == .sub) try self.ws(")");
            return;
        }
    };
    if (try emitTransientCompare(self, node, scope)) return;
    // `exc_type is ValueError` (en `__exit__`): la clase exacta de la excepción.
    if (b.op == .is or b.op == .is_not or b.op == .eq or b.op == .neq) {
        const pairs = [_][2]*Node{ .{ b.left, b.right }, .{ b.right, b.left } };
        for (pairs) |pr| {
            const vty = self.typeOf(pr[0]) orelse continue;
            const inner = if (vty.kind == .optional) (vty.elem orelse continue) else vty;
            if (inner.kind != .instance or !std.mem.eql(u8, inner.class_name, "__ZyExcVal")) continue;
            if (pr[1].kind != .identifier) continue;
            const id = exceptions.excIdExpr(self, pr[1].data.identifier.name) orelse continue;
            if (b.op == .is_not or b.op == .neq) try self.ws("!");
            try self.ws("__zy_exc_is(");
            try self.emitExpr(pr[0], scope);
            try self.w(", {s})", .{id});
            return;
        }
    }
    // `Counter`: `c1 + c2`, `c1 - c2`, `c1 & c2` (el `|` lo resuelve `merge`).
    if (b.op == .add or b.op == .sub or b.op == .bit_and) {
        const lt = self.typeOf(b.left);
        const rt = self.typeOf(b.right);
        if (lt != null and lt.?.kind == .dict and rt != null and rt.?.kind == .dict) {
            // (Of dicts that are no Counters, the TypeError.)
            const wrap = try exceptions.wrapFor(self, "TypeError");
            // (In parentheses: the result is a value its caller may take the
            // address of, `(c1 - c2).most_common(1)`.)
            if (wrap) |wr| try self.w("({s}", .{wr.prefix}) else try self.ws("(");
            // (Counters of different key or count types, `Counter[str | None]
            // - Counter[str]`: both as the result's type, which takes either.)
            const same = lt.?.eql(rt.?);
            const conv: ?[]const u8 = if (same) null else if (self.typeOf(node)) |nt| (if (nt.kind == .dict) try self.paramTypeName(nt) else null) else null;
            try self.ws("@constCast(&");
            if (conv) |cn| try self.w("__zy_conv_as({s}, ", .{cn});
            try self.emitExpr(b.left, scope);
            if (conv != null) try self.ws(")");
            try self.ws(").ctrBinTry(");
            if (conv) |cn| try self.w("__zy_conv_as({s}, ", .{cn});
            try self.emitExpr(b.right, scope);
            if (conv != null) try self.ws(")");
            try self.w(", '{s}')", .{switch (b.op) {
                .add => "+",
                .sub => "-",
                else => "&",
            }});
            if (wrap) |wr| try self.w("{s})", .{wr.suffix}) else try self.ws(" catch __zy_unhandled())");
            return;
        }
    }
    // `"%s: %d" % (a, b)`: formato al estilo de Python, no resto. Va lo primero
    // porque las rutas aritméticas de abajo envuelven el operando derecho en la
    // comprobación de división por cero, y aquí es una tupla.
    if (b.op == .mod) {
        if (self.typeOf(b.left)) |lt0| {
            // `b"GET %d" % n`: el mismo formato sobre los bytes.
            if (lt0.kind == .bytes) {
                try self.ws("ZyBytes.fromSlice(__zy_pct(");
                try self.emitExpr(b.left, scope);
                try self.ws(".data, .{");
                if (b.right.kind == .tuple) {
                    for (b.right.data.tuple.elements, 0..) |el, i| {
                        if (i > 0) try self.ws(", ");
                        // `%s` of bytes inserts the bytes themselves.
                        const et = self.typeOf(el);
                        if (et != null and (et.?.kind == .bytes or et.?.kind == .bytearray)) {
                            try self.ws("__zy_bytes_of(");
                            try self.emitExpr(el, scope);
                            try self.ws(")");
                        } else try self.emitExpr(el, scope);
                    }
                } else try self.emitExpr(b.right, scope);
                try self.ws("}))");
                return;
            }
            if (lt0.kind == .string) {
                // Formato literal con solo `%s`, `%d`/`%i` de enteros y `%%`:
                // es exactamente una f-string, y se emite como tal (≈50 ns
                // frente a ≈300 de interpretar el formato en cada llamada).
                if (try pctAsFString(self, b)) |fs| {
                    try self.emitExpr(fs, scope);
                    return;
                }
                // (Its arguments checked as CPython does: their number,
                // their types, the mapping's keys.)
                const wrap = try exceptions.wrapFor(self, pct_excs);
                if (wrap) |wr| try self.w("({s}", .{wr.prefix});
                const sfx: []const u8 = if (wrap != null) "_try" else "";
                if (b.right.kind == .tuple) {
                    // A literal tuple: its items are the arguments.
                    try self.w("__zy_pct{s}(", .{sfx});
                    try self.emitExpr(b.left, scope);
                    try self.ws(", .{");
                    for (b.right.data.tuple.elements, 0..) |el, i| {
                        if (i > 0) try self.ws(", ");
                        try self.emitExpr(el, scope);
                    }
                    try self.ws("})");
                } else {
                    // One value: a tuple's items, else itself (a dict also
                    // the mapping), seen when it runs for a dynamic value.
                    try self.w("__zy_pct_val{s}(", .{sfx});
                    try self.emitExpr(b.left, scope);
                    try self.ws(", ");
                    try self.emitExpr(b.right, scope);
                    try self.ws(")");
                }
                if (wrap) |wr| try self.w("{s})", .{wr.suffix});
                return;
            }
        }
    }
    // Integer arithmetic over native i64 operands (range counters and
    // literals) is computed in plain Zig integer arithmetic. As a value it is
    // a Python int, so box the result; contexts that want the raw i64 (index,
    // float, comparison, native list) go through `emitNativeInt` directly.
    if (isNativeIntExpr(node, scope)) {
        try self.ws("ZyInt.fromI64(");
        try emitNativeInt(self, node, scope);
        try self.ws(")");
        return;
    }
    // `and` / `or` yield one of their operands (Python), short-circuiting.
    if (b.op == .logic_and or b.op == .logic_or) return emitLogical(self, node, scope);
    switch (b.op) {
        .eq, .neq, .lt, .gt, .le, .ge => if (nativeCapable(b.left, scope) and nativeCapable(b.right, scope) and
            (hasNativeIdent(b.left, scope) or hasNativeIdent(b.right, scope)))
        {
            try self.ws("(");
            try emitNativeInt(self, b.left, scope);
            try self.w(" {s} ", .{zigBinOp(b.op)});
            try emitNativeInt(self, b.right, scope);
            try self.ws(")");
            return;
        },
        else => {},
    }
    // Un nombre opcional ya probado como no None (`x is not None and x > 3`)
    // cuenta con el tipo de lo que guarda.
    const lt = narrowedType(self, b.left) orelse self.typeOf(b.left);
    const rt = narrowedType(self, b.right) orelse self.typeOf(b.right);
    // An operand of no known type (a lambda parameter, `anytype`): when it
    // arrives as a dynamic value (a call through a value), the operation by
    // value; otherwise as the types say.
    if (!g_anyop_inner and ((lt == null or lt.?.kind == .unknown) or (rt == null or rt.?.kind == .unknown))) anyop: {
        const op: u8 = switch (b.op) {
            .add => '+', .sub => '-', .mul => '*', .div => '/', .floordiv => 'f', .mod => 'm', .matmul => '@',
            .eq => '=', .neq => '!',
            else => break :anyop,
        };
        if (op != '=' and op != '!') {
            // Operands that are not plain numbers (a big int, a string)
            // also go by value: `v * 2` with `v: anytype` holding a `ZyInt`.
            // A result the specialization typed (`v + 1` is an int): the
            // value as that type, so both branches agree.
            const nt = self.typeOf(node);
            const as_ty: ?[]const u8 = if (nt != null and (nt.?.kind == .int or nt.?.kind == .float or nt.?.kind == .string))
                try types.zigTypeName(self.arena, nt.?)
            else
                null;
            try self.ws("(if (comptime __zy_anyop_dyn(@TypeOf(");
            try self.emitExpr(b.left, scope);
            try self.ws("), @TypeOf(");
            try self.emitExpr(b.right, scope);
            try self.ws(")))");
            if (as_ty) |t| try self.w(" __zy_dyn_as({s},", .{t});
            try self.w(" ZyAny.{s}(ZyAny.from(", .{if (b.inplace) "iarith" else "arith"});
            try self.emitExpr(b.left, scope);
            try self.ws("), ZyAny.from(");
            try self.emitExpr(b.right, scope);
            try self.w("), '{c}'){s} else ", .{ op, if (as_ty != null) ")" else "" });
            g_anyop_inner = true;
            defer g_anyop_inner = false;
            try self.emitExpr(node, scope);
            try self.ws(")");
            return;
        }
        try self.ws("(if (comptime @TypeOf(");
        try self.emitExpr(b.left, scope);
        try self.ws(") == ZyAny or @TypeOf(");
        try self.emitExpr(b.right, scope);
        if (op == '=' or op == '!') {
            try self.w(") == ZyAny) {s}ZyAny.eql(ZyAny.from(", .{if (op == '!') "!" else ""});
            try self.emitExpr(b.left, scope);
            try self.ws("), ZyAny.from(");
            try self.emitExpr(b.right, scope);
            try self.w(")) else {s}__zy_deep_eq(", .{if (op == '!') "!" else ""});
            try self.emitExpr(b.left, scope);
            try self.ws(", ");
            try self.emitExpr(b.right, scope);
            try self.ws("))");
            return;
        } else {
            try self.w(") == ZyAny) ZyAny.{s}(ZyAny.from(", .{if (b.inplace) "iarith" else "arith"});
            try self.emitExpr(b.left, scope);
            try self.ws("), ZyAny.from(");
            try self.emitExpr(b.right, scope);
            try self.w("), '{c}') else ", .{op});
        }
        g_anyop_inner = true;
        defer g_anyop_inner = false;
        try self.emitExpr(node, scope);
        try self.ws(")");
        return;
    }
    // Aritmética sobre valores dinámicos. `ZyAny` ya sabía compararse,
    // imprimirse y hashearse, pero no sumarse, así que una lista heterogénea
    // servía para guardar y no para operar. Las reglas son las de Python y
    // viven en el runtime (`ZyAny.arith`), no repartidas aquí.
    // Also operands that do not combine (`"a" - "b"`, typed dynamic by the
    // monomorphizer): the runtime raises Python's TypeError.
    const mismatched = if (self.typeOf(node)) |nt| nt.kind == .dynamic and lt != null and rt != null and
        !(lt.?.isNumeric() and rt.?.isNumeric()) and lt.?.kind != .instance and rt.?.kind != .instance else false;
    // An object and an operand this specialization left without a type
    // (a property read before its field had one): decided when it runs.
    const untyped_other = lt != null and lt.?.kind == .instance and rt != null and (rt.?.kind == .void or rt.?.kind == .unknown);
    // (An object whose operator method the monomorphizer chose, whatever
    // the other operand is: that method, below.)
    const own_dunder = node.target != null and lt != null and lt.?.kind == .instance and !lt.?.is_class_ref;
    // An object whose operator is a class attribute holding a function
    // (mono types the operation dynamic, with no method chosen): bound and
    // called when it runs, through its class's bridge (`__zy_binop_p`).
    const obj_dyn = node.target == null and (if (self.typeOf(node)) |nt| nt.kind == .dynamic else false) and
        ((lt != null and lt.?.kind == .instance and !lt.?.is_class_ref and self.m.classes.contains(lt.?.class_name)) or
            (rt != null and rt.?.kind == .instance and !rt.?.is_class_ref and self.m.classes.contains(rt.?.class_name)));
    if (!own_dunder and ((lt != null and lt.?.kind == .dynamic) or (rt != null and rt.?.kind == .dynamic) or mismatched or untyped_other or obj_dyn)) {
        const dynop: ?u8 = switch (b.op) {
            .add => '+',
            .sub => '-',
            .mul => '*',
            .div => '/',
            .floordiv => 'f',
            .mod => 'm',
            .pow => 'p',
            .bit_and => '&',
            .bit_or => '|',
            .bit_xor => '^',
            .bit_lshift => '<',
            .bit_rshift => '>',
            .matmul => '@',
            else => null,
        };
        if (dynop) |op| {
            // (`x op= v`: the in-place operator.)
            const ar: []const u8 = if (b.inplace) "iarith" else "arith";
            // Where an exception can be caught (a `try`, or a function that
            // passes it on), its TypeError is a Python exception.
            if (self.cur_can_raise or self.cur_try_label != null) {
                // (Its operands made by such operations: freed after it, as
                // below; the TypeError still a Python exception.)
                if (!b.inplace and dynOpChar(b.op) != null and dynArithTemps(self, b)) {
                    try self.ws("(");
                    try emitDynArithTmp(self, node, scope, true);
                    try self.ws(").v");
                    return;
                }
                const rw = try exceptions.raiseWrap(self);
                try self.w("{s}ZyAny.{s}Try(ZyAny.from(", .{ rw.prefix, ar });
                try self.emitExpr(b.left, scope);
                try self.ws("), ZyAny.from(");
                try self.emitExpr(b.right, scope);
                try self.w("), '{c}'){s}", .{ op, rw.suffix });
                return;
            }
            // (An operand that is itself such an operation on two ints:
            // a big int nobody else holds, freed after this one.)
            // (Only an operation `emitDynArithTmp` makes: not `/`.)
            if (!b.inplace and dynOpChar(b.op) != null and dynArithTemps(self, b)) {
                try self.ws("(");
                try emitDynArithTmp(self, node, scope, false);
                try self.ws(").v");
                return;
            }
            try self.w("ZyAny.{s}(ZyAny.from(", .{ar});
            try self.emitExpr(b.left, scope);
            try self.ws("), ZyAny.from(");
            try self.emitExpr(b.right, scope);
            try self.w("), '{c}')", .{op});
            return;
        }
    }
    // Python treats bool as a subtype of int; in an arithmetic/bitwise context a
    // bool operand behaves like 0/1. Treat bool as an int kind here so the
    // arithmetic routes through the boxed ZyInt path (which knows how to coerce
    // bool via __zy_zint), giving e.g. `True + True == 2`.
    const arith_op = switch (b.op) {
        .add, .sub, .mul, .floordiv, .mod, .pow, .bit_and, .bit_or, .bit_xor, .bit_lshift, .bit_rshift, .div => true,
        else => false,
    };
    const l_intish = lt != null and (lt.?.kind == .int or (arith_op and lt.?.kind == .bool));
    const r_intish = rt != null and (rt.?.kind == .int or (arith_op and rt.?.kind == .bool));
    const both_int = l_intish and r_intish;
    // An operand the scope holds natively (a `for x in range(...)` induction
    // variable bound to the raw i64 counter) is not boxed, whatever the
    // monomorphizer recorded; an int literal next to such an operand is native
    // too, so the pair lowers to plain Zig integer arithmetic.
    const l_native_ident = identIsNativeInt(self, b.left, scope);
    const r_native_ident = identIsNativeInt(self, b.right, scope);
    // A fixed-width integer (`x: i128`) and a literal: native too.
    const l_fixed = exprIsFixedInt(self, b.left, scope);
    const r_fixed = exprIsFixedInt(self, b.right, scope);
    const l_native = l_native_ident or (l_fixed and (r_fixed or isNativeIntLiteral(b.right))) or ((r_native_ident or r_fixed) and isNativeIntLiteral(b.left));
    const r_native = r_native_ident or (r_fixed and (l_fixed or isNativeIntLiteral(b.left))) or ((l_native_ident or l_fixed) and isNativeIntLiteral(b.right));
    const any_boxed = (!l_native and Codegen.typeIsBoxedInt(lt)) or
        (!r_native and Codegen.typeIsBoxedInt(rt)) or
        (arith_op and ((lt != null and lt.?.kind == .bool) or (rt != null and rt.?.kind == .bool)));
    // Boxed integer arithmetic routes through ZyInt for arbitrary precision.
    const boxed_int = both_int and any_boxed;

    // Instance operator overloading: when the left operand is an instance with
    // the operator's dunder (e.g. __add__), emit a call to it. Otherwise try
    // the reflected dunder (e.g. __radd__) on a right-hand instance. `self` is
    // passed by pointer; the other operand is an ordinary value.
    if (binDunder(b.op)) |dname| {
        // The dunder the monomorphizer chose (`Node.target`): the left
        // operand's, or the right one's reflected method.
        const dm = targetMethod(self, node);
        if (dm != null and std.mem.eql(u8, dm.?.method_name, dname)) {
            // The specialization the monomorphizer chose (`Var * Var` and
            // `Var * float` are two functions).
            const mm = try self.targetOf(node);
            // The specialization left its other operand without a type: the
            // operation by value, when it runs.
            const untyped_param = if (self.m.methodNamed(mm)) |mi| (mi.params.len == 2 and (mi.params[1].ty.kind == .void or mi.params[1].ty.kind == .unknown)) else false;
            const dynop2: ?u8 = switch (b.op) {
                .add => '+', .sub => '-', .mul => '*', .div => '/', .floordiv => 'f', .mod => 'm', .pow => 'p',
                .bit_and => '&', .bit_or => '|', .bit_xor => '^', .bit_lshift => '<', .bit_rshift => '>', .matmul => '@',
                else => null,
            };
            if (untyped_param) if (dynop2) |op| {
                const rw: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null) try exceptions.raiseWrap(self) else .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
                try self.w("{s}ZyAny.arithTry(__zy_num_any(", .{rw.prefix});
                try self.emitExpr(b.left, scope);
                try self.ws("), __zy_num_any(");
                try self.emitExpr(b.right, scope);
                try self.w("), '{c}'){s}", .{ op, rw.suffix });
                return;
            };
            // Un método especial que puede lanzar (`__add__` que construye un
            // objeto que valida): se envuelve como cualquier llamada que lanza.
            const callee = try @import("classes.zig").methodCallee(self, b.left, dname, mm);
            const wr: exceptions.RaiseWrap = if (callee.raises) try exceptions.raiseWrap(self) else .{};
            try self.w("{s}{s}(", .{ wr.prefix, callee.name });
            try self.emitReceiverPtr(b.left, scope);
            try self.ws(", ");
            try emitDunderArg(self, callee, 1, b.right, r_native, scope);
            try emitDunderDefaults(self, lt.?.class_name, dname, scope);
            try self.w("){s}", .{wr.suffix});
            return;
        }
        if (dm != null and rt != null and rt.?.kind == .instance) {
            const rname = binReflectedDunder(b.op).?;
            if (std.mem.eql(u8, dm.?.method_name, rname)) {
                const mm = try self.targetOf(node);
                const untyped_r = if (self.m.methodNamed(mm)) |mi| (mi.params.len == 2 and (mi.params[1].ty.kind == .void or mi.params[1].ty.kind == .unknown or mi.params[1].ty.kind == .none)) else false;
                const dynop3: ?u8 = switch (b.op) {
                    .add => '+', .sub => '-', .mul => '*', .div => '/', .floordiv => 'f', .mod => 'm', .pow => 'p',
                    .bit_and => '&', .bit_or => '|', .bit_xor => '^', .bit_lshift => '<', .bit_rshift => '>', .matmul => '@',
                    else => null,
                };
                if (untyped_r) if (dynop3) |op| {
                    const rw: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null) try exceptions.raiseWrap(self) else .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
                    try self.w("{s}ZyAny.arithTry(__zy_num_any(", .{rw.prefix});
                    try self.emitExpr(b.left, scope);
                    try self.ws("), __zy_num_any(");
                    try self.emitExpr(b.right, scope);
                    try self.w("), '{c}'){s}", .{ op, rw.suffix });
                    return;
                };
                const callee = try @import("classes.zig").methodCallee(self, b.right, rname, mm);
                const wr: exceptions.RaiseWrap = if (callee.raises) try exceptions.raiseWrap(self) else .{};
                try self.w("{s}{s}(", .{ wr.prefix, callee.name });
                try self.emitReceiverPtr(b.right, scope);
                try self.ws(", ");
                try emitDunderArg(self, callee, 1, b.left, l_native, scope);
                try emitDunderDefaults(self, rt.?.class_name, rname, scope);
                try self.w("){s}", .{wr.suffix});
                return;
            }
        }
    }

    // `x == True` with `x` a float: the bool as 0.0 / 1.0.
    if (both_int and !l_fixed and !r_fixed and node.target == null) {
        if (try @import("fastu64.zig").emitBinaryU64(self, node, scope)) return;
    }
    const cmp_op = switch (b.op) {
        .eq, .neq, .lt, .gt, .le, .ge => true,
        else => false,
    };
    if (cmp_op and lt != null and rt != null and
        ((lt.?.kind == .bool and rt.?.kind == .float) or (lt.?.kind == .float and rt.?.kind == .bool)))
    {
        const sym: []const u8 = switch (b.op) {
            .eq => "==", .neq => "!=", .lt => "<", .gt => ">", .le => "<=", else => ">=",
        };
        try self.ws("(");
        for ([_]*Node{ b.left, b.right }, 0..) |opnd, k| {
            if (k == 1) try self.w(" {s} ", .{sym});
            if (self.typeOf(opnd).?.kind == .bool) {
                try self.ws("@as(f64, @floatFromInt(@intFromBool(");
                try self.emitExpr(opnd, scope);
                try self.ws(")))");
            } else try self.emitAsF64(opnd, scope);
        }
        try self.ws(")");
        return;
    }
    // `+ - * /` in float32 (float32s, ints, float literals: mono's
    // `f32Arith`): computed in float32, with no trip through float64.
    if (lt != null and rt != null and @import("../mono/instances.zig").f32Arith(b.op, b.left, b.right, lt.?, rt.?)) {
        if (b.op != .div) if (try emitFma32(self, b, scope)) return;
        try self.ws("(");
        try emitAsF32(self, b.left, scope);
        try self.w(" {s} ", .{zigBinOp(b.op)});
        const close = if (b.op == .div) try openDivisorCheck(self, b.right, node) else "";
        try emitAsF32(self, b.right, scope);
        try self.ws(close);
        try self.ws(")");
        return;
    }
    switch (b.op) {
        .pow => {
            const nt = self.typeOf(node);
            if (nt != null and nt.?.kind == .instance and std.mem.eql(u8, nt.?.class_name, "zy_cmath__complex")) {
                try self.ws("__zy_cpow_neg(");
                try self.emitAsF64(b.left, scope);
                try self.ws(", ");
                try self.emitAsF64(b.right, scope);
                try self.ws(")");
            } else if (nt != null and nt.?.kind == .dynamic and isFloatPow(self, b)) {
                const close = try openRaisingCall(self, self.catches_pow, "__zy_fpow_dyn", node.line);
                try self.emitAsF64(b.left, scope);
                try self.ws(", ");
                try self.emitAsF64(b.right, scope);
                try self.ws(close);
            } else if (isFloatPow(self, b)) {
                // El `pow` de la libm, el mismo que usa Python (`std.math.pow`
                // es otra implementación y da otro último bit), con sus
                // excepciones. Exponentes constantes comunes (`2`, `0.5`,
                // `-0.5`, `1.5`, `3`) usan instrucciones directas (`x*x`,
                // `@sqrt(x)`, etc.) vectorizables.
                const spec_base = specializedPowBase(b.right);
                const base = spec_base orelse "__zy_fpow";
                const close = if (self.spec_flag) |flag| blk: {
                    try self.w("{s}_spec(", .{base});
                    break :blk try std.fmt.allocPrint(self.arena, ", &{s})", .{flag});
                } else try openRaisingCall(self, self.catches_pow, base, node.line);
                try self.emitAsF64(b.left, scope);
                if (spec_base == null) {
                    try self.ws(", ");
                    try self.emitAsF64(b.right, scope);
                }
                try self.ws(close);
            } else if (boxed_int) {
                try self.ws("ZyInt.powi(");
                try self.emitAsZyInt(b.left, scope);
                try self.ws(", ");
                try self.emitAsZyInt(b.right, scope);
                try self.ws(")");
            } else {
                try self.ws("__zy_ipow(");
                try emitIntOperand(self, b.left, scope, l_native);
                try self.ws(", ");
                try emitIntOperand(self, b.right, scope, r_native);
                try self.ws(")");
            }
        },
        .div => {
            // Python true division always yields f64; of two ints, from
            // the ints themselves (past a float's range too).
            if (boxed_int) {
                try self.ws("ZyInt.truediv(");
                try self.emitAsZyInt(b.left, scope);
                try self.ws(", ");
                const close = try openDivisorCheck(self, b.right, node);
                try self.emitAsZyInt(b.right, scope);
                try self.ws(close);
                try self.ws(")");
            } else {
                try self.ws("__zy_div(");
                try self.emitAsF64(b.left, scope);
                try self.ws(", ");
                const close = try openDivisorCheck(self, b.right, node);
                try self.emitAsF64(b.right, scope);
                try self.ws(close);
                try self.ws(")");
            }
        },
        .floordiv => {
            const is_float = (lt != null and lt.?.kind == .float) or (rt != null and rt.?.kind == .float);
            if (boxed_int) {
                try self.ws("ZyInt.floordiv(");
                try self.emitAsZyInt(b.left, scope);
                try self.ws(", ");
                const close = try openDivisorCheck(self, b.right, node);
                try self.emitAsZyInt(b.right, scope);
                try self.ws(close);
                try self.ws(")");
            } else if (is_float) {
                // Con un float, el resultado es float: `7.5 // 2` es 3.0.
                try self.ws("__zy_ffloordiv(");
                try self.emitAsF64(b.left, scope);
                try self.ws(", ");
                const close = try openDivisorCheck(self, b.right, node);
                try self.emitAsF64(b.right, scope);
                try self.ws(close);
                try self.ws(")");
            } else {
                try self.ws("@divFloor(");
                try emitIntOperand(self, b.left, scope, l_native);
                try self.ws(", ");
                const close = try openDivisorCheck(self, b.right, node);
                try emitIntOperand(self, b.right, scope, r_native);
                try self.ws(close);
                try self.ws(")");
            }
        },
        .mod => {
            const is_float = (lt != null and lt.?.kind == .float) or (rt != null and rt.?.kind == .float);
            if (boxed_int) {
                try self.ws("ZyInt.mod(");
                try self.emitAsZyInt(b.left, scope);
                try self.ws(", ");
                const close = try openDivisorCheck(self, b.right, node);
                try self.emitAsZyInt(b.right, scope);
                try self.ws(close);
                try self.ws(")");
            } else if (is_float) {
                // El resto de Python: con el signo del divisor.
                try self.ws("__zy_fmod_py(");
                try self.emitAsF64(b.left, scope);
                try self.ws(", ");
                const close = try openDivisorCheck(self, b.right, node);
                try self.emitAsF64(b.right, scope);
                try self.ws(close);
                try self.ws(")");
            } else {
                try self.ws("@mod(");
                try emitIntOperand(self, b.left, scope, l_native);
                try self.ws(", ");
                const close = try openDivisorCheck(self, b.right, node);
                try emitIntOperand(self, b.right, scope, r_native);
                try self.ws(close);
                try self.ws(")");
            }
        },
        .add, .sub, .mul => {
            // Set difference: `set - set` -> fresh ZySet.
            if (b.op == .sub and lt != null and lt.?.kind == .set and rt != null and rt.?.kind == .set) {
                try self.ws("@constCast(&");
                try emitIntOperand(self, b.left, scope, l_native);
                try self.ws(").difference(@constCast(&");
                try emitIntOperand(self, b.right, scope, r_native);
                try self.ws("))");
                return;
            }
            // A tuple of any length out of two tuples (one of any length, or of
            // fixed items): a fresh one with the items of both.
            if (b.op == .add) if (self.typeOf(node)) |nt| if (nt.kind == .list and nt.var_tuple) {
                try self.w("__zy_tuple_concat({s}, ", .{try types.zigTypeName(self.arena, nt.elem orelse try self.store.mkDynamic())});
                try self.emitExpr(b.left, scope);
                try self.ws(", ");
                try self.emitExpr(b.right, scope);
                try self.ws(")");
                return;
            };
            // List concatenation: `list + list` -> fresh ZyList.
            if (b.op == .add and lt != null and lt.?.kind == .list and rt != null and rt.?.kind == .list) {
                // Items of two types: the left list as the result's
                // (`rows[:2] + [[1, 1, 1]]`), the right one converts into it.
                if (self.typeOf(node)) |nt| if (nt.kind == .list and !nt.eql(lt.?)) {
                    try self.ws("__zy_list_concat(");
                    try self.emitCoerced(b.left, nt, scope);
                    try self.ws(", ");
                    try emitIntOperand(self, b.right, scope, r_native);
                    try self.ws(")");
                    return;
                };
                try self.ws("__zy_list_concat(");
                try emitIntOperand(self, b.left, scope, l_native);
                try self.ws(", ");
                try emitIntOperand(self, b.right, scope, r_native);
                try self.ws(")");
                return;
            }
            // `(a, b) * 3`: the items again and again.
            if (b.op == .mul and ((lt != null and lt.?.kind == .tuple and b.right.kind == .int_literal) or
                (rt != null and rt.?.kind == .tuple and b.left.kind == .int_literal)))
            {
                const left_is_t = lt != null and lt.?.kind == .tuple and b.right.kind == .int_literal;
                const tn = if (left_is_t) b.left else b.right;
                const tt = if (left_is_t) lt.? else rt.?;
                const lit = if (left_is_t) b.right else b.left;
                const k: usize = if (lit.data.int_literal.value > 0) @intCast(@min(lit.data.int_literal.value, 4096)) else 0;
                const n = self.tmp_counter;
                self.tmp_counter += 1;
                try self.w("__tm{d}: {{ const __t = ", .{n});
                try self.emitExpr(tn, scope);
                try self.w("; _ = &__t; break :__tm{d} .{{ ", .{n});
                for (0..k) |_| for (0..tt.tuple_elems.len) |e| try self.w("__t[{d}], ", .{e});
                try self.ws("}; }");
                return;
            }
            // `(a, b) + (c,)`: una tupla nueva con los elementos de las dos.
            if (b.op == .add and lt != null and lt.?.kind == .tuple and rt != null and rt.?.kind == .tuple) {
                const n = self.tmp_counter;
                self.tmp_counter += 1;
                const rty = self.typeOf(node);
                try self.w("__tc{d}: {{ const __l = ", .{n});
                try self.emitExpr(b.left, scope);
                try self.ws("; const __r = ");
                try self.emitExpr(b.right, scope);
                try self.ws("; _ = &__l; _ = &__r; break :");
                try self.w("__tc{d} ", .{n});
                if (rty) |t| try self.w("@as({s}, ", .{try types.zigTypeName(self.arena, t)});
                try self.ws(".{ ");
                for (0..lt.?.tuple_elems.len) |k| try self.w("__l[{d}], ", .{k});
                for (0..rt.?.tuple_elems.len) |k| try self.w("__r[{d}], ", .{k});
                try self.ws("}");
                if (rty != null) try self.ws(")");
                try self.ws("; }");
                return;
            }
            // List repetition: `list * n` or `n * list` -> fresh ZyList.
            if (b.op == .mul and ((lt != null and lt.?.kind == .list) or (rt != null and rt.?.kind == .list))) {
                const list_left = lt != null and lt.?.kind == .list;
                // `[0.0] * 16`: la lista de una vuelta es un temporal, y sin
                // soltarla cada llamada dejaba su cabecera y su almacenamiento.
                const seed = if (list_left) b.left else b.right;
                const seed_fresh = seed.kind == .list or seed.kind == .list_comp;
                try self.ws(if (seed_fresh) "__zy_list_repeat_free(" else "__zy_list_repeat(");
                if (list_left) {
                    try emitIntOperand(self, b.left, scope, l_native);
                    try self.ws(", ");
                    try emitIntOperand(self, b.right, scope, r_native);
                } else {
                    try emitIntOperand(self, b.right, scope, r_native);
                    try self.ws(", ");
                    try emitIntOperand(self, b.left, scope, l_native);
                }
                try self.ws(")");
                return;
            }
            // String repetition: `str * n` or `n * str` -> fresh string.
            if (b.op == .mul and ((lt != null and lt.?.kind == .string) or (rt != null and rt.?.kind == .string))) {
                const str_left = lt != null and lt.?.kind == .string;
                try self.ws("__zy_str_repeat(");
                if (str_left) {
                    try emitIntOperand(self, b.left, scope, l_native);
                    try self.ws(", ");
                    try self.emitAsI64(b.right, scope);
                } else {
                    try emitIntOperand(self, b.right, scope, r_native);
                    try self.ws(", ");
                    try self.emitAsI64(b.left, scope);
                }
                try self.ws(")");
                return;
            }
            // `bytes * n` / `n * bytes`: los bytes repetidos.
            if (b.op == .mul and ((lt != null and lt.?.kind == .bytes) or (rt != null and rt.?.kind == .bytes))) {
                const bl = lt != null and lt.?.kind == .bytes;
                try self.ws("ZyBytes{ .data = __zy_str_repeat(");
                try self.emitExpr(if (bl) b.left else b.right, scope);
                try self.ws(".data, ");
                try self.emitAsI64(if (bl) b.right else b.left, scope);
                try self.ws(") }");
                return;
            }
            // `bytearray * n` / `n * bytearray`: a new bytearray.
            if (b.op == .mul and ((lt != null and lt.?.kind == .bytearray) or (rt != null and rt.?.kind == .bytearray))) {
                const bl = lt != null and lt.?.kind == .bytearray;
                try self.ws("ZyBytearray.fromSlice(__zy_str_repeat(");
                try self.emitExpr(if (bl) b.left else b.right, scope);
                try self.ws(".items.items, ");
                try self.emitAsI64(if (bl) b.right else b.left, scope);
                try self.ws("))");
                return;
            }
            if (b.op == .add and lt != null and lt.?.kind == .bytes) {
                try self.ws("__zy_bytes_concat(");
                try self.emitExpr(b.left, scope);
                try self.ws(", ");
                if (rt != null and rt.?.kind == .bytearray) {
                    try self.ws("ZyBytes.fromSlice(__zy_bytes_of(");
                    try self.emitExpr(b.right, scope);
                    try self.ws("))");
                } else try self.emitExpr(b.right, scope);
                try self.ws(")");
                return;
            }
            // `bytearray + bytes`/`bytearray + bytearray`: un bytearray nuevo.
            if (b.op == .add and lt != null and lt.?.kind == .bytearray and rt != null and (rt.?.kind == .bytes or rt.?.kind == .bytearray)) {
                try self.ws("ZyBytearray.fromSlice(__zy_bytes_concat(ZyBytes.fromSlice(__zy_bytes_of(");
                try self.emitExpr(b.left, scope);
                try self.ws(")), ZyBytes.fromSlice(__zy_bytes_of(");
                try self.emitExpr(b.right, scope);
                try self.ws("))).data)");
                return;
            }
            if (b.op == .add and ((lt != null and lt.?.kind == .string) or (rt != null and rt.?.kind == .string))) {
                // Un operando recién construido (un `str(i)`, otra
                // concatenación) solo vive para esta expresión: la llamada se
                // queda con él y lo libera.
                // `a + b + c`: every operand of the chain joined at once (one
                // allocation, one copy, no intermediate strings).
                var parts = std.ArrayList(*Node).empty;
                try collectConcat(self, b.left, &parts);
                try collectConcat(self, b.right, &parts);
                try self.ws("__zy_concat_n(.{");
                for (parts.items, 0..) |p, j| {
                    if (j > 0) try self.ws(", ");
                    try self.emitExpr(p, scope);
                }
                try self.ws("}, .{");
                for (parts.items, 0..) |p, j| {
                    if (j > 0) try self.ws(", ");
                    try self.ws(if (stmt_mod.freshString(self, p, self.typeOf(p))) "true" else "false");
                }
                try self.ws("})");
            } else if (boxed_int) {
                const method = switch (b.op) {
                    .add => "add",
                    .sub => "sub",
                    .mul => "mul",
                    else => unreachable,
                };
                try emitZyIntOp(self, method, b.left, b.right, scope, null);
            } else if (Codegen.binMixedFloat(lt, rt)) {
                if (try emitFma(self, b, lt, rt, scope)) return;
                // Mixed int/float (or any float) arithmetic promotes both
                // operands to f64, matching Python's numeric tower.
                try self.ws("(");
                try self.emitAsF64(b.left, scope);
                try self.w(" {s} ", .{zigBinOp(b.op)});
                try self.emitAsF64(b.right, scope);
                try self.ws(")");
            } else {
                // A `float32` with a Python float: in float64, as Python
                // computes it (Zig does not mix float widths).
                const fmix = lt != null and rt != null and lt.?.kind == .float and rt.?.kind == .float and
                    (lt.?.float.bits < 64 or rt.?.float.bits < 64 or (if (self.typeOf(node)) |nt| nt.kind == .float and nt.float.bits == 64 else false));
                try self.ws("(");
                if (fmix) try self.ws("@as(f64, ");
                try emitIntOperand(self, b.left, scope, l_native);
                if (fmix) try self.ws(")");
                try self.w(" {s} ", .{zigBinOp(b.op)});
                if (fmix) try self.ws("@as(f64, ");
                try emitIntOperand(self, b.right, scope, r_native);
                if (fmix) try self.ws(")");
                try self.ws(")");
            }
        },
        .is, .is_not => {
            // Two classes (`cls is Decimal` in a classmethod): known here.
            if (self.typeOf(b.left)) |lt0| if (self.typeOf(b.right)) |rt0| {
                if (lt0.kind == .instance and lt0.is_class_ref and rt0.kind == .instance and rt0.is_class_ref) {
                    const same = std.mem.eql(u8, lt0.class_name, rt0.class_name);
                    try self.ws(if (same == (b.op == .is)) "true" else "false");
                    return;
                }
            };
            // Identity: containers and strings compare their storage.
            if (b.op == .is_not) try self.ws("!");
            try self.ws("__zy_identity(");
            // Sin desenvolver un opcional estrechado: aquí se pregunta
            // justamente si es None.
            try emitIdentityOperand(self, b.left, scope, l_native);
            try self.ws(", ");
            try emitIdentityOperand(self, b.right, scope, r_native);
            try self.ws(")");
        },
        .in, .not_in => {
            // `x in c` with `x` of a type the container cannot hold (`None in
            // {'a'}`, `1 in {'a': 1}`): False, after evaluating both sides. An
            // optional `x` (`m.group(1) in d`): its value, if there is one.
            if (rt) |ct| if (ct.kind == .dict or ct.kind == .set or ct.kind == .list) if (lt) |xt| {
                const want = if (ct.kind == .dict) ct.key else ct.elem;
                if (want) |w_ty| if (w_ty.kind != .dynamic and w_ty.kind != .unknown and w_ty.kind != .optional) {
                    const lit_none = xt.kind == .none or (xt.kind == .optional and xt.elem != null and xt.elem.?.kind == .void);
                    const foreign = (lit_none or (xt.kind != .optional and xt.kind != .dynamic and xt.kind != .unknown and xt.kind != w_ty.kind and
                        !((xt.isNumeric() or xt.kind == .bool) and (w_ty.isNumeric() or w_ty.kind == .bool)) and xt.kind != .instance and w_ty.kind != .instance and w_ty.kind != .tuple)) and
                        !(ct.kind != .list and coll.mayBeUnhashable(self, xt));
                    if (foreign) {
                        const n = self.tmp_counter;
                        self.tmp_counter += 1;
                        try self.w("(__fin{d}: {{ const __fa{d} = ", .{ n, n });
                        try self.emitExpr(b.left, scope);
                        try self.w("; _ = &__fa{d}; const __fb{d} = ", .{ n, n });
                        try self.emitExpr(b.right, scope);
                        try self.w("; _ = &__fb{d}; break :__fin{d} {s}; }})", .{ n, n, if (b.op == .in) "false" else "true" });
                        return;
                    }
                    if (xt.kind == .optional and xt.elem != null and xt.elem.?.eql(w_ty)) {
                        const n = self.tmp_counter;
                        self.tmp_counter += 1;
                        try self.w("(__oin{d}: {{ const __ov{d} = ", .{ n, n });
                        try self.emitExpr(b.left, scope);
                        try self.w("; break :__oin{d} if (__ov{d}) |__ox{d}| ", .{ n, n, n });
                        if (b.op == .not_in) try self.ws("!");
                        if (ct.kind == .list) {
                            try self.ws("__zy_in(");
                            try self.emitExpr(b.right, scope);
                            try self.w(", __ox{d})", .{n});
                        } else {
                            try self.ws("@constCast(&");
                            try self.emitExpr(b.right, scope);
                            try self.w(").contains(__ox{d})", .{n});
                        }
                        try self.w(" else {s}; }})", .{if (b.op == .in) "false" else "true"});
                        return;
                    }
                };
            };
            if (b.op == .not_in) try self.ws("(!");
            // Instance __contains__ overload: `x in obj` -> Class___contains__(&obj, x).
            // (Only where `obj` is that object here: in a specialization that
            // holds it as a dynamic value, the membership test of the value.)
            const right_obj = if (self.typeOf(b.right)) |rto| blk: {
                const rtp = if (rto.kind == .optional and rto.elem != null) rto.elem.? else rto;
                break :blk rtp.kind == .instance and !rtp.is_class_ref;
            } else false;
            if (node.target != null and right_obj) {
                // As a bool; what it raises goes on where it can (the
                // specialization emitted may or may not raise).
                const craise = self.cur_can_raise or self.cur_try_label != null;
                const cwr: exceptions.RaiseWrap = if (craise) try exceptions.raiseWrap(self) else .{};
                // The specialization the monomorphizer chose.
                const cmn = try self.targetOf(node);
                const ccallee = try @import("classes.zig").methodCallee(self, b.right, "__contains__", cmn);
                try self.w("__zy_eq_result({s}{s}{s}(", .{ cwr.prefix, if (craise) "__zy_eu(" else "__zy_noerr(", ccallee.name });
                try self.emitReceiverPtr(b.right, scope);
                try self.ws(", ");
                // In the parameter's type (a dynamic value converted).
                var cpt: ?*types.Type = null;
                if (ccallee.params.len == 2) cpt = ccallee.params[1].ty;
                const lt0 = self.typeOf(b.left);
                if (cpt != null and lt0 != null and ((lt0.?.kind == .dynamic) != (cpt.?.kind == .dynamic))) {
                    try self.w("__zy_conv_as({s}, ", .{try self.paramTypeName(cpt.?)});
                    try emitIntOperand(self, b.left, scope, l_native);
                    try self.ws(")");
                } else try emitIntOperand(self, b.left, scope, l_native);
                // `X(...)`, then `__zy_eu(`/`__zy_noerr(`, the wrap, `__zy_eq_result(`.
                try self.w(")){s})", .{cwr.suffix});
                if (b.op == .not_in) try self.ws(")");
                return;
            }
            // `k in d` / `k in s`: dicts and sets test membership via
            // `.contains(k)`; everything else uses the generic `__zy_in`.
            if (rt != null and rt.?.kind == .dict and (if (lt) |l| l.kind == .dynamic or (l.kind == .tuple and !l.eql(rt.?.key orelse l)) else false) and
                (if (rt.?.key) |k| k.kind != .dynamic and k.kind != .unknown else false))
            {
                // A dynamic needle (or a tuple of other item types) into
                // typed keys: false on a kind mismatch (`__zy_key_as`).
                try self.ws("__zy_dict_has_dyn(&");
                try emitIntOperand(self, b.right, scope, r_native);
                try self.ws(", ");
                try self.emitExpr(b.left, scope);
                try self.ws(")");
            } else if (rt != null and rt.?.kind == .set and (if (lt) |l| l.kind == .dynamic or (l.kind == .tuple and !l.eql(rt.?.elem orelse l)) else false) and
                (if (rt.?.elem) |k| k.kind != .dynamic and k.kind != .unknown else false) and !self.nodeIsNativeIntSet(b.right))
            {
                // (A tuple of other item types, `(self, other)` with `other`
                // dynamic: item by item, `__zy_key_as`.)
                try self.ws("__zy_set_has_dyn(&");
                try self.emitExpr(b.right, scope);
                try self.ws(", ");
                try self.emitExpr(b.left, scope);
                try self.ws(")");
            } else if (rt != null and (rt.?.kind == .dict or rt.?.kind == .set)) {
                // (Its variable may be optional where the code checked it
                // is not None, a generator's state: what it holds.)
                try self.ws("@constCast(&__zy_deopt(");
                try emitIntOperand(self, b.right, scope, r_native);
                try self.ws(")).contains(");
                if (rt.?.kind == .set and self.nodeIsNativeIntSet(b.right)) {
                    try self.emitAsI64(b.left, scope);
                } else if (rt.?.kind == .dict and (if (rt.?.key) |k| k.kind == .unknown else true)) {
                    try @import("collections.zig").emitLookupKey(self, rt.?, b.left, false, scope);
                } else if ((if (if (rt.?.kind == .dict) rt.?.key else rt.?.elem) |k| k.kind == .dynamic else false) and
                    (if (lt) |l| l.kind != .dynamic else false))
                {
                    // A dynamic-keyed container: check hashability, then box the key.
                    const hk = try coll.hashedOpen(self, self.typeOf(b.left));
                    try self.ws("ZyAny.from(");
                    try self.emitExpr(b.left, scope);
                    try self.ws(")");
                    try coll.hashedClose(self, hk, if (rt.?.kind == .set) "set element" else "dict key");
                } else {
                    const hk = try coll.hashedOpen(self, self.typeOf(b.left));
                    try emitIntOperand(self, b.left, scope, l_native);
                    try coll.hashedClose(self, hk, if (rt.?.kind == .set) "set element" else "dict key");
                }
                try self.ws(")");
            } else if (rt != null and rt.?.kind == .generator) {
                // A generator: its items until one is equal (never all of
                // them first: `5 in count()`).
                const rw = try exceptions.raiseWrap(self);
                const k = self.tmp_counter;
                self.tmp_counter += 1;
                try self.w("{s}__inl{d}: {{ const __nd{d} = ", .{ rw.prefix, k, k });
                try emitIntOperand(self, b.left, scope, l_native);
                try self.w("; break :__inl{d} __zy_in_iter_try(", .{k});
                try self.emitExpr(b.right, scope);
                try self.w(", __nd{d}); }}{s}", .{ k, rw.suffix });
            } else if (rt != null and rt.?.kind == .instance and !rt.?.is_class_ref and self.m.classMethod(rt.?.class_name, "__iter__") != null and
                (try @import("call/iterable_builtins.zig").iterObjParts(self, b.right)) != null)
            {
                // An object without `__contains__`: what its `__iter__`
                // gives, the same way (`_ZySeqIter` over `__getitem__`).
                const p = (try @import("call/iterable_builtins.zig").iterObjParts(self, b.right)).?;
                const k = self.tmp_counter;
                self.tmp_counter += 1;
                try self.w("__inl{d}: {{ const __nd{d} = ", .{ k, k });
                try emitIntOperand(self, b.left, scope, l_native);
                try self.w("; const __oi{d} = {s}___iter__(", .{ k, p.obj_class });
                try self.emitExpr(b.right, scope);
                try self.ws(")");
                if (p.iter_raises) try self.w(" catch {{ {s} }}", .{p.fail});
                try self.ws("; ");
                if (p.raises) {
                    try self.w("while (true) {{ const __os{d} = {s}___next__(__oi{d}) catch {{ if (__zy_exc_isa(__zy_exc.type_id, __ZY_STOP_ITERATION)) break; {s} }}; ", .{ k, p.iter_class, k, p.fail });
                    try self.w("if (__zy_memEql(__os{d} orelse break, __nd{d})) break :__inl{d} true; }} ", .{ k, k, k });
                } else {
                    try self.w("while ({s}___next__(__oi{d})) |__ox{d}| {{ if (__zy_memEql(__ox{d}, __nd{d})) break :__inl{d} true; }} ", .{ p.iter_class, k, k, k, k, k });
                }
                try self.w("break :__inl{d} false; }}", .{k});
            } else if (rt != null and (rt.?.kind == .generator or (rt.?.kind == .instance and !rt.?.is_class_ref and self.m.classMethod(rt.?.class_name, "__iter__") != null))) {
                // A generator, or an object without `__contains__`: what
                // it (its `__iter__`) gives.
                try self.ws("__zy_in(__zy_as_slice(");
                try @import("call/iterable_builtins.zig").emitIterArg(self, b.right, scope);
                try self.ws("), ");
                try emitIntOperand(self, b.left, scope, l_native);
                try self.ws(")");
            } else {
                try self.ws("__zy_in(");
                try emitIntOperand(self, b.right, scope, r_native);
                try self.ws(", ");
                try emitIntOperand(self, b.left, scope, l_native);
                try self.ws(")");
            }
            if (b.op == .not_in) try self.ws(")");
        },
        .eq, .neq, .lt, .gt, .le, .ge => {
            // An object without `__eq__` against a number or a text
            // (`Color.RED == 1` on a plain Enum): never equal.
            if ((b.op == .eq or b.op == .neq) and lt != null and rt != null) {
                const inst_side = if (lt.?.kind == .instance and !lt.?.is_class_ref) lt.? else if (rt.?.kind == .instance and !rt.?.is_class_ref) rt.? else null;
                const other = if (inst_side == lt) rt.? else lt.?;
                if (inst_side) |it| if (other.isNumeric() or other.kind == .string or other.kind == .none) {
                    if (self.m.classes.contains(it.class_name) and self.m.classMethod(it.class_name, "__eq__") == null) {
                        const n = self.tmp_counter;
                        self.tmp_counter += 1;
                        try self.w("(__neq{d}: {{ const __na{d} = ", .{ n, n });
                        try self.emitExpr(b.left, scope);
                        try self.w("; _ = &__na{d}; const __nb{d} = ", .{ n, n });
                        try self.emitExpr(b.right, scope);
                        try self.w("; _ = &__nb{d}; break :__neq{d} {s}; }})", .{ n, n, if (b.op == .eq) "false" else "true" });
                        return;
                    }
                };
            }
            // Sets: `<=`/`<` are subset tests, `>=`/`>` superset tests.
            if (lt != null and rt != null and lt.?.kind == .set and rt.?.kind == .set and b.op != .eq and b.op != .neq) {
                const swap = b.op == .ge or b.op == .gt;
                const strict = b.op == .lt or b.op == .gt;
                try self.ws("@constCast(&");
                try self.emitExpr(if (swap) b.right else b.left, scope);
                try self.w(").{s}(", .{if (strict) "ltSet" else "issubset"});
                try self.emitExpr(if (swap) b.left else b.right, scope);
                try self.ws(")");
                return;
            }
            // Dynamic (ZyAny) comparison: box both sides and compare with the
            // dynamic value's Python-semantic operators (1 == 1.0, ordering by
            // numeric value or string bytes). Also two objects whose
            // comparison runs Python's whole protocol (`Node.dyn_proto`).
            if (node.dyn_proto) {
                // The value the method that takes it gives (`ZyAny.cmpValueTry`).
                const opc: u8 = switch (b.op) {
                    .lt => 'l', .gt => 'g', .le => 'L', .ge => 'G', .eq => 'e', else => 'n',
                };
                const wr: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null) try exceptions.raiseWrap(self) else .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
                try self.w("{s}ZyAny.cmpValueTry(ZyAny.from(", .{wr.prefix});
                try emitIntOperand(self, b.left, scope, l_native);
                try self.ws("), ZyAny.from(");
                try emitIntOperand(self, b.right, scope, r_native);
                try self.w("), '{c}'){s}", .{ opc, wr.suffix });
                return;
            }
            // (Or an optional one, `d.get(k) == v` on a dict of such values:
            // its None is the dynamic None.)
            const dyn_opt = struct {
                fn f(t: ?*Type) bool {
                    const x = t orelse return false;
                    return x.kind == .dynamic or (x.kind == .optional and x.elem != null and x.elem.?.kind == .dynamic);
                }
            }.f;
            if (dyn_opt(lt) or dyn_opt(rt)) {
                if (b.op == .eq or b.op == .neq) {
                    if (b.op == .neq) try self.ws("!");
                    try self.ws("ZyAny.eql(ZyAny.from(");
                    try emitIntOperand(self, b.left, scope, l_native);
                    try self.ws("), ZyAny.from(");
                    try emitIntOperand(self, b.right, scope, r_native);
                    try self.ws("))");
                } else {
                    // Python's rich comparison (an object's `__lt__`... or
                    // the other's reflected one), the TypeError if neither.
                    const opc: u8 = switch (b.op) {
                        .lt => 'l',
                        .gt => 'g',
                        .le => 'L',
                        .ge => 'G',
                        else => unreachable,
                    };
                    const wr: exceptions.RaiseWrap = (try exceptions.wrapFor(self, "TypeError")) orelse .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
                    try self.w("{s}ZyAny.richcmp(ZyAny.from(", .{wr.prefix});
                    try emitIntOperand(self, b.left, scope, l_native);
                    try self.ws("), ZyAny.from(");
                    try emitIntOperand(self, b.right, scope, r_native);
                    try self.w("), '{c}'){s}", .{ opc, wr.suffix });
                }
                return;
            }
            // Instance comparison: dispatch to the comparison dunder
            // (__eq__/__ne__/__lt__/__le__/__gt__/__ge__) when defined. `self`
            // is passed by pointer; the other operand is an ordinary value.
            if (cmpDunder(b.op)) |dname| if (targetMethod(self, node)) |dm| {
                // The comparison method the monomorphizer chose: the left
                // operand's, or (only the right is an object with one) the
                // right one's reflected method. `!=` without `__ne__` is
                // `not __eq__` (Python's default `__ne__`).
                const negate = b.op == .neq and std.mem.eql(u8, dm.method_name, "__eq__");
                const forward = lt != null and lt.?.kind == .instance and std.mem.eql(u8, dm.class_name, lt.?.class_name) and
                    (std.mem.eql(u8, dm.method_name, dname) or negate);
                if (forward) {
                    try emitCmpDunder(self, node, negate, b.left, b.right, r_native, scope);
                    return;
                }
                // Reflected (`x < obj` is `obj.__gt__(x)`).
                try emitCmpDunder(self, node, negate, b.right, b.left, l_native, scope);
                return;
            };
            // Un lado que solo puede ser None (`self.eof` que nunca recibe
            // otra cosa): `==` pregunta si el otro también lo es.
            if ((b.op == .eq or b.op == .neq) and lt != null and rt != null and
                (call.isNoneLike(lt.?) or call.isNoneLike(rt.?)) and
                b.left.kind != .none_literal and b.right.kind != .none_literal)
            {
                try self.w("({s}__zy_is_none(", .{if (b.op == .neq) "!" else ""});
                try self.emitExpr(b.left, scope);
                try self.ws(") and __zy_is_none(");
                try self.emitExpr(b.right, scope);
                try self.ws("))");
                return;
            }
            // Tipos que nunca son iguales (`"a" == 0`, `[1] == 1`): `==` es
            // False y `!=` True, como en Python; los dos lados se evalúan.
            if ((b.op == .eq or b.op == .neq) and (neverEqual(lt, rt) or plainObjectVsValue(self, lt, rt))) {
                // Leer un nombre o un literal no tiene efectos: no se emite
                // (Zig no admite descartar una constante sin más).
                try self.ws("(blk_neq: { ");
                for ([_]*Node{ b.left, b.right }) |side| {
                    if (side.kind == .int_literal or side.kind == .float_literal or
                        side.kind == .string_literal or side.kind == .bool_literal or side.kind == .none_literal) continue;
                    // Un nombre: se marca como usado (`_ = &x`).
                    try self.ws(if (side.kind == .identifier) "_ = &" else "_ = ");
                    try self.emitExpr(side, scope);
                    try self.ws("; ");
                }
                try self.w("break :blk_neq {s}; }})", .{if (b.op == .eq) "false" else "true"});
                return;
            }
            // Dos objetos de clases del programa sin `__eq__`: el `==` por
            // defecto de Python es la identidad (`a is b`).
            // (Two exception classes too: a class is equal only to itself.)
            const exc_cls = struct {
                fn is(t: *Type) bool {
                    return t.kind == .instance and !t.is_class_ref and std.mem.eql(u8, t.class_name, "__ZyExcClass");
                }
            }.is;
            if ((b.op == .eq or b.op == .neq) and lt != null and rt != null and
                lt.?.kind == .instance and rt.?.kind == .instance and
                ((self.m.classes.contains(lt.?.class_name) and self.m.classes.contains(rt.?.class_name)) or (exc_cls(lt.?) and exc_cls(rt.?))))
            {
                if (b.op == .neq) try self.ws("!");
                try self.ws("__zy_identity(");
                try self.emitExpr(b.left, scope);
                try self.ws(", ");
                try self.emitExpr(b.right, scope);
                try self.ws(")");
                return;
            }
            // Structural equality for containers and tuples, and comparisons
            // that mix ints with floats or bools (Python's numeric tower).
            if (b.op == .eq or b.op == .neq) {
                const container = struct {
                    fn is(t0: ?*Type) bool {
                        // (Through an optional: a field that may be None.)
                        const t = if (t0) |x| (if (x.kind == .optional) x.elem else x) else null;
                        const k = if (t) |x| x.kind else .unknown;
                        return k == .list or k == .dict or k == .set or k == .tuple or k == .bytes or k == .bytearray or k == .slice or k == .dictview;
                    }
                }.is;
                if (container(lt) or container(rt)) {
                    if (b.op == .neq) try self.ws("!");
                    try self.ws("__zy_deep_eq(");
                    try self.emitExpr(b.left, scope);
                    try self.ws(", ");
                    try self.emitExpr(b.right, scope);
                    try self.ws(")");
                    return;
                }
            }
            // `c1 <= c2` of two dicts: a Counter's multiset inclusion, else
            // the TypeError.
            if ((b.op == .lt or b.op == .gt or b.op == .le or b.op == .ge) and lt != null and rt != null and lt.?.kind == .dict and rt.?.kind == .dict) {
                const wrap = try exceptions.wrapFor(self, "TypeError");
                if (wrap) |wr| try self.w("({s}", .{wr.prefix});
                try self.ws("@constCast(&");
                try self.emitExpr(b.left, scope);
                try self.ws(").ctrCmpTry(");
                try self.emitExpr(b.right, scope);
                try self.w(", \"{s}\")", .{zigBinOp(b.op)});
                if (wrap) |wr| try self.w("{s})", .{wr.suffix}) else try self.ws(" catch __zy_unhandled()");
                return;
            }
            // Ordering of sequences and tuples is lexicographic.
            if (b.op == .lt or b.op == .gt or b.op == .le or b.op == .ge) {
                const seq = struct {
                    fn is(t: ?*Type) bool {
                        const k = if (t) |x| x.kind else .unknown;
                        return k == .list or k == .tuple or k == .bytes;
                    }
                }.is;
                // Ordenar strings es comparar byte a byte, como Python. El
                // runtime ya sabía hacerlo (lo usa `sorted`); lo que faltaba
                // era que el operador lo usara: `a < b` entre strings ni
                // compilaba.
                const is_str = struct {
                    fn is(t: ?*Type) bool {
                        return t != null and t.?.kind == .string;
                    }
                }.is;
                if (is_str(lt) and is_str(rt)) {
                    const cmpstr = switch (b.op) {
                        .lt => "== .lt",
                        .gt => "== .gt",
                        .le => "!= .gt",
                        .ge => "!= .lt",
                        else => unreachable,
                    };
                    try self.ws("(std.mem.order(u8, ");
                    try self.emitExpr(b.left, scope);
                    try self.ws(", ");
                    try self.emitExpr(b.right, scope);
                    try self.w(") {s})", .{cmpstr});
                    return;
                }
                if (seq(lt) or seq(rt)) {
                    const cmpop3 = switch (b.op) {
                        .lt => "== .lt",
                        .gt => "== .gt",
                        .le => "!= .gt",
                        .ge => "!= .lt",
                        else => unreachable,
                    };
                    try self.ws("(__zy_deep_cmp(");
                    try self.emitExpr(b.left, scope);
                    try self.ws(", ");
                    try self.emitExpr(b.right, scope);
                    try self.w(") {s})", .{cmpop3});
                    return;
                }
            }
            if (Codegen.binMixedFloat(lt, rt)) {
                // Exactly, not through the int rounded to a float.
                try self.ws("__zy_num_cmp(");
                try emitNumOperand(self, b.left, scope);
                try self.ws(", ");
                try emitNumOperand(self, b.right, scope);
                try self.w(", \"{s}\")", .{zigBinOp(b.op)});
                return;
            }
            const bool_int_mix = ((lt != null and lt.?.kind == .bool) and (rt != null and rt.?.kind == .int)) or
                ((lt != null and lt.?.kind == .int) and (rt != null and rt.?.kind == .bool));
            if (bool_int_mix) {
                const cmpop2 = switch (b.op) {
                    .eq => "== .eq",
                    .neq => "!= .eq",
                    .lt => "== .lt",
                    .gt => "== .gt",
                    .le => "!= .gt",
                    .ge => "!= .lt",
                    else => unreachable,
                };
                try self.ws("(ZyInt.cmp(__zy_zint(");
                try self.emitExpr(b.left, scope);
                try self.ws("), __zy_zint(");
                try self.emitExpr(b.right, scope);
                try self.w(")) {s})", .{cmpop2});
                return;
            }
            // String equality.
            const strish = struct {
                fn f(t: ?*Type) bool {
                    const x = t orelse return false;
                    if (x.kind == .string) return true;
                    return x.kind == .optional and x.elem != null and x.elem.?.kind == .string;
                }
            }.f;
            if ((b.op == .eq or b.op == .neq) and (strish(lt) or strish(rt))) {
                if (b.op == .neq) try self.ws("!");
                // A side declared `?str` (a parameter that defaulted to None).
                const opt_side = (b.left.kind == .identifier and if (scope.lookup(b.left.data.identifier.name)) |st| st.kind == .optional else false) or
                    (b.right.kind == .identifier and if (scope.lookup(b.right.data.identifier.name)) |st| st.kind == .optional else false) or
                    (lt != null and lt.?.kind == .optional) or (rt != null and rt.?.kind == .optional);
                try self.ws(if (opt_side) "__zy_opt_str_eq(" else "std.mem.eql(u8, ");
                try emitIntOperand(self, b.left, scope, l_native);
                try self.ws(", ");
                try emitIntOperand(self, b.right, scope, r_native);
                try self.ws(")");
            } else if (boxed_int and wideBits(self, b.left, scope) != null and wideBits(self, b.right, scope) != null) {
                // Both exact values an i128 holds (`p[i] >= 5`, `(m & s) ==
                // s` of machine integers): compared as i128.
                try self.ws("(");
                try emitWide(self, b.left, scope);
                try self.w(" {s} ", .{zigBinOp(b.op)});
                try emitWide(self, b.right, scope);
                try self.ws(")");
            } else if (boxed_int) {
                // ZyInt comparison via cmp().
                const cmpop = switch (b.op) {
                    .eq => "== .eq",
                    .neq => "!= .eq",
                    .lt => "== .lt",
                    .gt => "== .gt",
                    .le => "!= .gt",
                    .ge => "!= .lt",
                    else => unreachable,
                };
                try self.ws("(ZyInt.cmp(");
                try self.emitAsZyInt(b.left, scope);
                try self.ws(", ");
                try self.emitAsZyInt(b.right, scope);
                try self.w(") {s})", .{cmpop});
            } else {
                try self.ws("(");
                try emitIntOperand(self, b.left, scope, l_native);
                try self.w(" {s} ", .{zigBinOp(b.op)});
                try emitIntOperand(self, b.right, scope, r_native);
                try self.ws(")");
            }
        },
        else => {
            // Set algebra operators: `|` union, `&` intersection, `^`
            // symmetric difference. Both operands are sets; when `|` or `^`
            // widens the element type (e.g. `{1} | {1.5}` -> `ZySet(ZyAny)`),
            // convert the left operand to the result set type first.
            if ((b.op == .bit_or or b.op == .bit_and or b.op == .bit_xor) and
                lt != null and lt.?.kind == .set and rt != null and rt.?.kind == .set)
            {
                const setm = switch (b.op) {
                    .bit_or => "@\"union\"",
                    .bit_and => "intersection",
                    .bit_xor => "symmetric_difference",
                    else => unreachable,
                };
                const res_ty = self.typeOf(node);
                const widen_lhs = (b.op == .bit_or or b.op == .bit_xor) and res_ty != null and res_ty.?.kind == .set and !res_ty.?.eql(lt.?);
                try self.ws("@constCast(&");
                if (widen_lhs) try self.w("__zy_conv_as({s}, ", .{try types.zigTypeName(self.arena, res_ty.?)});
                try emitIntOperand(self, b.left, scope, l_native);
                if (widen_lhs) try self.ws(")");
                try self.w(").{s}(@constCast(&", .{setm});
                try emitIntOperand(self, b.right, scope, r_native);
                try self.ws("))");
                return;
            }
            // Dict merge `a | b` (PEP 584): fresh dict, b overlaying a.
            // When the merged dict has wider key/value types than `a`, convert
            // `a` to the result dict type first so `b` overlays cleanly.
            if (b.op == .bit_or and lt != null and lt.?.kind == .dict and rt != null and rt.?.kind == .dict) {
                const res_ty = self.typeOf(node);
                const widen_lhs = res_ty != null and res_ty.?.kind == .dict and !res_ty.?.eql(lt.?);
                try self.ws("@constCast(&");
                if (widen_lhs) try self.w("__zy_conv_as({s}, ", .{try types.zigTypeName(self.arena, res_ty.?)});
                try emitIntOperand(self, b.left, scope, l_native);
                if (widen_lhs) try self.ws(")");
                try self.ws(").merge(@constCast(&");
                try emitIntOperand(self, b.right, scope, r_native);
                try self.ws("))");
                return;
            }
            // Bitwise operators on ZyInt need method dispatch.
            const is_bitwise = switch (b.op) {
                .bit_and, .bit_or, .bit_xor, .bit_lshift, .bit_rshift => true,
                else => false,
            };
            // A shift is as wide as its left operand: a machine integer
            // shifts natively (any integer count), a Python `int` exactly.
            const is_shift = b.op == .bit_lshift or b.op == .bit_rshift;
            const native_shift = is_shift and both_int and exprIsFixedInt(self, b.left, scope);
            const sh_wrap: ?exceptions.RaiseWrap = if (is_shift) try exceptions.wrapFor(self, "ValueError|OverflowError") else null;
            if (is_bitwise and (boxed_int or (is_shift and both_int)) and !native_shift) {
                const method = switch (b.op) {
                    .bit_and => "bit_and",
                    .bit_or => "bit_or",
                    .bit_xor => "bit_xor",
                    .bit_lshift => "bit_lshift",
                    .bit_rshift => "bit_rshift",
                    else => unreachable,
                };
                try emitZyIntOp(self, method, b.left, b.right, scope, sh_wrap);
            } else if (b.op == .bit_lshift or b.op == .bit_rshift) {
                // Machine integers: `__zy_shl`/`__zy_shr` take the count
                // as Zig's shift wants it.
                if (sh_wrap) |wr| try self.ws(wr.prefix);
                try self.ws(if (sh_wrap != null)
                    (if (b.op == .bit_lshift) "__zy_shl_try(" else "__zy_shr_try(")
                else
                    (if (b.op == .bit_lshift) "__zy_shl(" else "__zy_shr("));
                try emitIntOperand(self, b.left, scope, l_native);
                try self.ws(", ");
                try emitIntOperand(self, b.right, scope, r_native);
                try self.ws(")");
                if (sh_wrap) |wr| try self.ws(wr.suffix);
            } else {
                if (try emitFma(self, b, lt, rt, scope)) return;
                // A `float32` (a machine float) with a Python float: in
                // float64, as Python computes it (Zig does not mix widths).
                const fmix = lt != null and rt != null and lt.?.kind == .float and rt.?.kind == .float and
                    (lt.?.float.bits < 64 or rt.?.float.bits < 64 or (if (self.typeOf(node)) |nt| nt.kind == .float and nt.float.bits == 64 else false));
                try self.ws("(");
                if (fmix) try self.ws("@as(f64, ");
                try emitIntOperand(self, b.left, scope, l_native);
                if (fmix) try self.ws(")");
                try self.w(" {s} ", .{zigBinOp(b.op)});
                if (fmix) try self.ws("@as(f64, ");
                try emitIntOperand(self, b.right, scope, r_native);
                if (fmix) try self.ws(")");
                try self.ws(")");
            }
        },
    }
}

/// An operand of float32 arithmetic: a float32 as it is, an int or a float
/// literal as a float32.
fn emitAsF32(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    if (self.typeOf(node)) |t| if (t.kind == .float and t.float.bits == 32) {
        // (A float32 expression is one, whatever width its own emit has.)
        try self.ws("@as(f32, ");
        try self.emitExpr(node, scope);
        try self.ws(")");
        return;
    };
    try self.ws("@as(f32, @floatCast(");
    try self.emitAsF64(node, scope);
    try self.ws("))");
}

/// `a*b + c` (and `c + a*b`, `a*b - c`, `c - a*b`) in float32: one FMA, as
/// C compilers contract it (`emitFma` for float64).
fn emitFma32(self: *Codegen, b: ast.BinaryOp, scope: *Scope) CodegenError!bool {
    if (b.op != .add and b.op != .sub) return false;
    const isMul32 = struct {
        fn f(cg: *Codegen, n: *Node) bool {
            if (n.kind != .binary_op or n.data.binary_op.op != .mul) return false;
            const t = cg.typeOf(n) orelse return false;
            return t.kind == .float and t.float.bits == 32;
        }
    }.f;
    const left_mul = isMul32(self, b.left);
    if (!left_mul and !isMul32(self, b.right)) return false;
    const m = if (left_mul) b.left.data.binary_op else b.right.data.binary_op;
    const other = if (left_mul) b.right else b.left;
    // `c - a*b` is `(-a)*b + c`; `a*b - c` is `a*b + (-c)`.
    try self.ws("__zy_fma32(");
    if (!left_mul and b.op == .sub) try self.ws("-");
    try emitAsF32(self, m.left, scope);
    try self.ws(", ");
    try emitAsF32(self, m.right, scope);
    try self.ws(", ");
    if (left_mul and b.op == .sub) try self.ws("-");
    try emitAsF32(self, other, scope);
    try self.ws(")");
    return true;
}

/// `a*b + c`, `c + a*b`, `a*b - c` y `c - a*b` en float: una sola
/// instrucción FMA (`__zy_fma`), que Zig nunca forma por su cuenta (LLVM
/// solo contrae con `contract`, que Zig no pone). Medido en nbody: 448 →
/// 370 ms. Solo cambia el último bit, que no se persigue (TODO).
fn emitFma(self: *Codegen, b: ast.BinaryOp, lt: ?*Type, rt: ?*Type, scope: *Scope) CodegenError!bool {
    if (b.op != .add and b.op != .sub) return false;
    const isF64 = struct {
        fn f(t: ?*Type) bool {
            return t != null and t.?.kind == .float and t.?.float.bits == 64;
        }
    }.f;
    if (!isF64(lt) and !isF64(rt)) return false;
    const isMul = struct {
        fn f(cg: *Codegen, n: *Node) bool {
            if (n.kind != .binary_op or n.data.binary_op.op != .mul) return false;
            const t = cg.typeOf(n) orelse return false;
            return t.kind == .float and t.float.bits == 64;
        }
    }.f;
    const left_mul = isMul(self, b.left);
    const right_mul = isMul(self, b.right);
    if (!left_mul and !right_mul) return false;
    const m = if (left_mul) b.left.data.binary_op else b.right.data.binary_op;
    const other = if (left_mul) b.right else b.left;
    // c - a*b = fma(-a, b, c); a*b - c = fma(a, b, -c).
    const neg_prod = !left_mul and b.op == .sub;
    const neg_other = left_mul and b.op == .sub;
    try self.ws("__zy_fma(");
    if (neg_prod) try self.ws("-(");
    try self.emitAsF64(m.left, scope);
    if (neg_prod) try self.ws(")");
    try self.ws(", ");
    try self.emitAsF64(m.right, scope);
    try self.ws(", ");
    if (neg_other) try self.ws("-(");
    try self.emitAsF64(other, scope);
    if (neg_other) try self.ws(")");
    try self.ws(")");
    return true;
}

/// Emit `node`'s value coerced to a target variable type. Handles the
/// promotions allowed by the type checker's `unifyAssign`:
///   - assigning a boxed int where an f64 (or ?f64) is expected -> toF64
///   - assigning any value to a `dynamic` (ZyAny) variable -> ZyAny.from(...)
/// For optionals, assigning a concrete `T` to a `?T` is left to Zig's
/// implicit wrapping; only the payload's numeric coercion needs handling.

/// Los nombres de variables locales (del ámbito) que aparecen en `n`.
fn collectLocalIdents(n: *Node, scope: *Scope, out: *std.ArrayList([]const u8), a: std.mem.Allocator) void {
    if (n.kind == .identifier) {
        const nm = n.data.identifier.name;
        if (scope.lookup(nm)) |t| {
            // `cls` en un @classmethod no es un parámetro de Zig.
            if (t.kind == .instance and t.is_class_ref) return;
            for (out.items) |o| if (std.mem.eql(u8, o, nm)) return;
            out.append(a, nm) catch {};
        }
        return;
    }
    const C = struct {
        scope: *Scope,
        out: *std.ArrayList([]const u8),
        a: std.mem.Allocator,
        fn f(c: *@This(), x: *Node) void {
            collectLocalIdents(x, c.scope, c.out, c.a);
        }
    };
    var c = C{ .scope = scope, .out = out, .a = a };
    ast.forEachChild(n, &c, C.f);
}

/// `[]`, `{}`, `list()`, `dict()` o `set()` del tipo `kind`.
fn isEmptyContainer(node: *Node, kind: anytype) bool {
    switch (node.kind) {
        .list => return kind == .list and node.data.list.elements.len == 0,
        .dict => return kind == .dict and node.data.dict.entries.len == 0,
        .call => {
            const c = node.data.call;
            // (`dict(*args, **kwargs)` is not empty.)
            if (c.args.len != 0 or c.kwargs.len != 0 or c.star_args != null or c.star_kwargs != null or c.callee.kind != .identifier) return false;
            const n = c.callee.data.identifier.name;
            return (kind == .list and std.mem.eql(u8, n, "list")) or
                (kind == .dict and std.mem.eql(u8, n, "dict")) or
                (kind == .set and std.mem.eql(u8, n, "set"));
        },
        else => return false,
    }
}

/// `node` stored into a slot of type `target` (a variable, a parameter, a
/// field, an item, a return value): every store goes through here. A literal
/// whose Zig form depends on the type it builds is written in that type;
/// anything else is converted by `__zy_conv_as`, which decides by the actual
/// Zig types at compile time (the identity, at no cost, when they agree).
pub fn emitCoerced(self: *Codegen, node: *Node, target: ?*Type, scope: *Scope) CodegenError!void {
    const t = target orelse return self.emitExpr(node, scope);
    if (try emitLiteralAs(self, node, t, scope)) return;
    // A class where a class goes (`comptime func: type`), known here
    // (`type(self)`, `self.__class__` of an object of one class): the
    // class itself, not the text that names it.
    if (t.kind == .instance and t.is_class_ref and !t.is_polymorphic and self.m.classes.contains(t.class_name)) if (self.typeOf(node)) |nt| {
        if (nt.kind == .instance and nt.is_class_ref and std.mem.eql(u8, nt.class_name, t.class_name) and classOfObject(node)) {
            return self.ws(try self.sanitizeIdent(t.class_name));
        }
    };
    // Generic here (`anytype`): nothing to name, nothing to convert to.
    const tn = try self.paramTypeName(t);
    if (std.mem.eql(u8, tn, "anytype") or t.kind == .void or t.kind == .unknown) return self.emitExpr(node, scope);
    // A fixed-width integer under a `try` that catches OverflowError: the
    // error is raised there instead of stopping the program.
    const payload = if (t.kind == .optional) (t.elem orelse t) else t;
    if (payload.kind == .int and !payload.int.boxed) if (self.typeOf(node)) |src| if (!src.eql(payload) or (node.kind == .int_literal and !exceptions.intLiteralFits(node, payload))) {
        if (try exceptions.wrapFor(self, "OverflowError")) |wr| {
            try self.w("{s}__zy_to_fixed_try({s}, ", .{ wr.prefix, try types.zigTypeName(self.arena, payload) });
            if (!try emitMachineSource(self, node, scope)) try self.emitExpr(node, scope);
            try self.w("){s}", .{wr.suffix});
            return;
        }
    };
    try @import("widen.zig").note(self, node, t);
    // Arithmetic over native range counters (proven to fit: see
    // `nativeCapable`) into an `i64`: computed as one, with no Python int
    // made and taken apart in between (`idx: i64 = a * 176 + i`).
    if (t.kind == .int and !t.int.boxed and t.int.bits == 64 and t.int.signed and isNativeIntExpr(node, scope)) {
        try self.ws("__zy_i64(");
        try emitNativeInt(self, node, scope);
        return self.ws(")");
    }
    try self.w("__zy_conv_as({s}, ", .{tn});
    const machine_int = payload.kind == .int and !payload.int.boxed;
    if (!machine_int or !try emitMachineSource(self, node, scope)) try self.emitExpr(node, scope);
    try self.ws(")");
}

/// The member read `node` is a special attribute (`xs.__name__`) its
/// built-in value does not have (not in CPython's `dir()` of the type): the
/// type's name, for its AttributeError.
pub fn builtinNoAttr(self: *Codegen, node: *Node) ?[]const u8 {
    const name = node.data.member.name;
    if (!(name.len > 4 and std.mem.startsWith(u8, name, "__") and std.mem.endsWith(u8, name, "__"))) return null;
    if (std.mem.startsWith(u8, name, "__zy")) return null;
    const tt0 = self.typeOf(node.data.member.target) orelse return null;
    // (Through an optional: what it holds; None lacks it too.)
    const tt = if (tt0.kind == .optional) (tt0.elem orelse return null) else tt0;
    const py: []const u8 = switch (tt.kind) {
        .list => "list",
        .dict => "dict",
        .set => "set",
        .string => "str",
        .int => "int",
        .float => "float",
        .bytes => "bytes",
        .bytearray => "bytearray",
        .tuple => "tuple",
        .bool => "bool",
        .range => "range",
        else => return null,
    };
    // (A collection of `collections`, a class of its own: not these.)
    if (tt.class_name.len != 0) return null;
    const names = @import("builtin_dir.zig").names(py) orelse return null;
    for (names) |x| if (std.mem.eql(u8, x, name)) return null;
    return py;
}

/// `x.__name__` (any special attribute not in CPython's `dir()` of the
/// type) of a built-in value: the AttributeError it raises when it runs.
fn emitBuiltinNoAttr(self: *Codegen, node: *Node, scope: *Scope) CodegenError!bool {
    const name = node.data.member.name;
    const py = builtinNoAttr(self, node) orelse return false;
    const nt = self.typeOf(node);
    const tn: []const u8 = if (nt != null and nt.?.kind != .unknown and nt.?.kind != .void) try types.zigTypeName(self.arena, nt.?) else "ZyAny";
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("(__zna{d}: {{ const __znt{d} = ", .{ n, n });
    try self.emitExpr(node.data.member.target, scope);
    try self.w("; _ = &__znt{d}; ", .{n});
    const opt = if (self.typeOf(node.data.member.target)) |t0| t0.kind == .optional else false;
    if (opt) {
        try self.w("const __znm{d}: []const u8 = if (__znt{d} == null) \"'NoneType' object has no attribute '{s}'\" else \"'{s}' object has no attribute '{s}'\"; ", .{ n, n, name, py, name });
    } else try self.w("const __znm{d}: []const u8 = \"'{s}' object has no attribute '{s}'\"; ", .{ n, py, name });
    if (try exceptions.wrapFor(self, "AttributeError")) |wr| {
        try self.w("break :__zna{d} {s}@as(__zy_RErr!{s}, __zy_raise(__ZY_ATTRIBUTE_ERROR, __znm{d})){s}; }})", .{ n, wr.prefix, tn, n, wr.suffix });
    } else {
        try self.w("__zy_raise(__ZY_ATTRIBUTE_ERROR, __znm{d}) catch {{}}; __zy_unhandled(); break :__zna{d} @as({s}, undefined); }})", .{ n, n, tn });
    }
    return true;
}

/// An int literal as a Python int: a small one inline; one beyond 63 bits
/// (which would be a big integer) the program's one constant of it, made
/// from its decimal text the first time (`ZyInt.fromDecimal`).
fn emitBoxedIntLiteral(self: *Codegen, node: *Node) CodegenError!void {
    const il = node.data.int_literal;
    if (il.big or il.value >= (1 << 62) or il.value < -(1 << 62)) {
        try self.w("ZyInt.fromDecimal(\"{s}\")", .{il.text});
    } else {
        try self.w("ZyInt.fromI64({s})", .{il.text});
    }
}

/// The machine integer type `p[i]` reads, `p` a typed pointer to integers
/// (the value is a Python int of that type's range).
pub fn ptrIntElem(self: *Codegen, node: *Node) ?*Type {
    if (node.kind != .index) return null;
    const pt = self.typeOf(node.data.index.target) orelse return null;
    if (!(pt.kind == .instance and pt.elem != null and std.mem.eql(u8, pt.class_name, "__ZyPtr"))) return null;
    const e = pt.elem.?;
    return if (e.kind == .int and !e.int.boxed) e else null;
}

/// A Python-int value going into a machine integer as a machine value, when
/// it has one: `p[i]` of a typed pointer, or arithmetic whose exact value an
/// i128 holds (`wideBits`), never made a Python int (the conversion checks
/// the range as a Python int's would). False: emit it as it is.
fn emitMachineSource(self: *Codegen, node: *Node, scope: *Scope) CodegenError!bool {
    if (try emitPtrIntRaw(self, node, scope)) return true;
    if ((node.kind == .binary_op or node.kind == .unary_op) and Codegen.typeIsBoxedInt(self.typeOf(node)) and wideBits(self, node, scope) != null) {
        try emitWide(self, node, scope);
        return true;
    }
    return false;
}

/// `p[i]` of a typed pointer to integers as the machine integer it stores,
/// not made a Python int: where it goes into a machine integer (whose
/// conversion checks the range as a Python int's would) or is taken modulo
/// one (`wrap`).
pub fn emitPtrIntRaw(self: *Codegen, node: *Node, scope: *Scope) CodegenError!bool {
    if (ptrIntElem(self, node) == null) return false;
    const idx = node.data.index;
    try self.ws("(");
    try self.emitExpr(idx.target, scope);
    try self.ws(").get(");
    try emitPtrIndex(self, idx.index, scope);
    try self.ws(")");
    return true;
}

/// `type(x)` or `x.__class__` of a name or an attribute of one: the class of
/// an object, read without effects.
fn classOfObject(n: *Node) bool {
    const obj = if (n.kind == .member and std.mem.eql(u8, n.data.member.name, "__class__"))
        n.data.member.target
    else if (n.kind == .call and n.data.call.callee.kind == .identifier and std.mem.eql(u8, n.data.call.callee.data.identifier.name, "type") and n.data.call.args.len == 1)
        n.data.call.args[0]
    else
        return false;
    return obj.kind == .identifier or (obj.kind == .member and obj.data.member.target.kind == .identifier);
}

/// A literal written directly in the type `t` it builds (its Zig form depends
/// on that type): an empty container, a tuple, a fixed-size array, an int too
/// large for an `i64`, `defaultdict(list)`. False for anything else.
fn emitLiteralAs(self: *Codegen, node: *Node, t: *Type, scope: *Scope) CodegenError!bool {
    // `x = defaultdict(list)` / `deque()`: con el tipo del destino.
    if ((t.kind == .dict or t.kind == .list) and @import("pycollections.zig").isCtor(node)) {
        if (try @import("pycollections.zig").emitCtorAs(self, node, t, scope)) return true;
    }
    // Un contenedor vacío escrito (`[]`, `{}`, `list()`, `dict()`, `set()`)
    // donde se espera uno con tipo: es el vacío de ese tipo.
    if ((t.kind == .list or t.kind == .set or t.kind == .dict) and t.fixed_len == null and isEmptyContainer(node, t.kind)) {
        try self.w("{s}.init()", .{try types.zigTypeName(self.arena, t)});
        return true;
    }
    // Una lista a la que nunca se añadió nada con tipo está vacía: donde se
    // espera una lista de `T`, es una lista vacía de `T`. Solo para lecturas
    // sin efectos (un nombre, un campo).
    if ((t.kind == .list or t.kind == .set) and t.elem != null and t.elem.?.kind != .unknown and t.fixed_len == null and
        (node.kind == .identifier or node.kind == .member))
    {
        if (self.typeOf(node)) |vt| if (vt.kind == t.kind and (vt.elem == null or vt.elem.?.kind == .unknown) and
            !std.mem.eql(u8, try types.zigTypeName(self.arena, vt), try types.zigTypeName(self.arena, t)))
        {
            if (node.kind == .identifier) {
                // El nombre (un parámetro, quizá) cuenta como usado.
                const n = self.tmp_counter;
                self.tmp_counter += 1;
                try self.w("__ec{d}: {{ _ = &{s}; break :__ec{d} {s}.init(); }}", .{ n, try self.sanitizeIdent(node.data.identifier.name), n, try types.zigTypeName(self.arena, t) });
                return true;
            }
            try self.w("{s}.init()", .{try types.zigTypeName(self.arena, t)});
            return true;
        };
    }
    const payload = if (t.kind == .optional) (t.elem orelse t) else t;
    // Una tupla literal, posición a posición (cada elemento en el tipo de la
    // suya: `("push", 3)` en una `tuple[str, dinámico]`).
    if (payload.kind == .tuple and node.kind == .tuple and node.data.tuple.elements.len == payload.tuple_elems.len) {
        try self.ws(".{");
        for (node.data.tuple.elements, payload.tuple_elems, 0..) |el, et, i| {
            if (i > 0) try self.ws(", ");
            try emitCoerced(self, el, et, scope);
        }
        try self.ws("}");
        return true;
    }
    // Una lista literal donde va un array de tamaño fijo: el array de Zig,
    // que es un valor y no baja al montón.
    if (payload.kind == .list and payload.fixed_len != null and node.kind == .list) {
        try self.w("[_]{s}{{", .{try types.zigTypeName(self.arena, payload.elem orelse try self.store.mkInt(64, true))});
        for (node.data.list.elements, 0..) |e, i| {
            if (i > 0) try self.ws(", ");
            try emitCoerced(self, e, payload.elem, scope);
        }
        try self.ws("}");
        return true;
    }
    // Un literal entero donde va el entero de Python: fuera del rango de un
    // `i64` se construye desde su texto decimal.
    if (payload.kind == .int and payload.int.boxed and node.kind == .int_literal and !self.nodeIsBoxedInt(node)) {
        try emitBoxedIntLiteral(self, node);
        return true;
    }
    return false;
}

/// Emit a number as the value it is (a native int, a `ZyInt`, a bool or a
/// float), for the exact comparisons of `__zy_num_cmp`.
pub fn emitNumOperand(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    if (isNativeIntExpr(node, scope)) return emitNativeInt(self, node, scope);
    if (isNativeListRead(self, node)) return emitNativeListRead(self, node, scope);
    if (try narrowedPayload(self, node, scope) == null) try self.emitExpr(node, scope);
}

/// Emit an operand coerced to f64 (for true division / float ops).
pub fn emitAsF64(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    // A value of no fixed type (a node typed so, or a name whose variable
    // is): converted when it runs.
    const dyn_node = if (self.typeOf(node)) |t| t.kind == .dynamic else (node.kind == .identifier and
        (if (scope.lookup(node.data.identifier.name)) |st| st.kind == .dynamic else false));
    if (dyn_node) {
        try self.ws("__zy_conv_as(f64, ");
        try self.emitExpr(node, scope);
        try self.ws(")");
        return;
    }
    // A `float32` (a machine float): widened (Zig mixes no float widths).
    if (self.typeOf(node)) |t| if (t.kind == .float and t.float.bits < 64) {
        try self.ws("@as(f64, ");
        try self.emitExpr(node, scope);
        try self.ws(")");
        return;
    };
    if (isNativeIntExpr(node, scope)) {
        try self.ws("@as(f64, @floatFromInt(");
        try emitNativeInt(self, node, scope);
        try self.ws("))");
        return;
    }
    if (isNativeListRead(self, node)) {
        try self.ws("@as(f64, @floatFromInt(");
        try emitNativeListRead(self, node, scope);
        try self.ws("))");
        return;
    }
    if (self.nodeIsBoxedInt(node)) {
        try self.ws("ZyInt.toF64(");
        if (try narrowedPayload(self, node, scope) == null) try self.emitExpr(node, scope);
        try self.ws(")");
    } else if (if (self.typeOf(node)) |t| t.kind == .bool else false) {
        // `True + 7.5`: a bool is the int 1 or 0.
        try self.ws("__zy_toF64(");
        if (try narrowedPayload(self, node, scope) == null) try self.emitExpr(node, scope);
        try self.ws(")");
    } else {
        if (try narrowedPayload(self, node, scope) == null) try self.emitExpr(node, scope);
    }
}

/// ¿Esta expresión se emite ya como un entero nativo de Zig?
///
/// No es lo que el monomorfizador anota —para él `a + b` entre dos enteros es
/// el entero de Python— sino lo que de verdad va a salir escrito: si los dos
/// operandos están declarados con ancho fijo, la suma es aritmética de Zig y
/// no tiene ningún `ZyInt` del que sacar un `i64`.
fn emitsNativeInt(self: *Codegen, node: *Node, scope: *Scope) bool {
    // Un literal suelto se emite como el entero de Python (`ZyInt.fromI64`), no
    // como un número de Zig: solo cuenta como nativo si acompaña a un nombre
    // que sí lo es, y entonces Zig lo pliega en tiempo de compilación.
    if (!hasFixedWidthIdent(self, node, scope)) return false;
    return nativeIntShape(self, node, scope);
}

fn hasFixedWidthIdent(self: *Codegen, node: *Node, scope: *Scope) bool {
    switch (node.kind) {
        .identifier => {
            const t = scope.lookup(node.data.identifier.name) orelse return false;
            return t.kind == .int and !t.int.boxed;
        },
        .binary_op => return hasFixedWidthIdent(self, node.data.binary_op.left, scope) or
            hasFixedWidthIdent(self, node.data.binary_op.right, scope),
        .unary_op => return hasFixedWidthIdent(self, node.data.unary_op.operand, scope),
        else => return false,
    }
}

fn nativeIntShape(self: *Codegen, node: *Node, scope: *Scope) bool {
    switch (node.kind) {
        .int_literal => return true,
        .identifier => {
            const t = scope.lookup(node.data.identifier.name) orelse return false;
            return t.kind == .int and !t.int.boxed;
        },
        .binary_op => {
            const b = node.data.binary_op;
            if (self.typeOf(node)) |t| if (t.kind == .int and t.int.boxed and b.op != .floordiv and b.op != .mod) return false;
            return switch (b.op) {
                .add, .sub, .mul, .floordiv, .mod, .bit_and, .bit_or, .bit_xor => nativeIntShape(self, b.left, scope) and
                    nativeIntShape(self, b.right, scope),
                // A shift is as wide as its left operand (`emitBinary`).
                .bit_lshift, .bit_rshift => exprIsFixedInt(self, b.left, scope),
                else => false,
            };
        },
        .unary_op => {
            const u = node.data.unary_op;
            return (u.op == .neg or u.op == .bit_not or u.op == .pos) and nativeIntShape(self, u.operand, scope);
        },
        else => {
            const t = self.typeOf(node) orelse return false;
            return t.kind == .int and !t.int.boxed;
        },
    }
}

/// Emit an operand coerced to a native i64 (for range bounds / indices).
/// `p[i]` of a `Ptr[T]` of integers: its element type.
fn ptrIntRead(self: *Codegen, node: *Node) ?*types.Type {
    if (node.kind != .index) return null;
    const pt = self.typeOf(node.data.index.target) orelse return null;
    if (pt.kind != .instance or pt.elem == null or !std.mem.eql(u8, pt.class_name, "__ZyPtr")) return null;
    return if (pt.elem.?.kind == .int) pt.elem.? else null;
}

/// Integer arithmetic over names, literals and `Ptr` reads, computed in
/// i128 where an index takes it: the exact value, no Python `int` made.
pub fn wideIntExpr(self: *Codegen, node: *Node, scope: *Scope) bool {
    switch (node.kind) {
        .int_literal => return isNativeIntLiteral(node),
        .identifier => {
            const t = scope.lookup(node.data.identifier.name) orelse self.typeOf(node) orelse return false;
            return t.kind == .int;
        },
        .index => return ptrIntRead(self, node) != null,
        .binary_op => {
            const b = node.data.binary_op;
            return switch (b.op) {
                .add, .sub, .mul => wideIntExpr(self, b.left, scope) and wideIntExpr(self, b.right, scope),
                else => false,
            };
        },
        .unary_op => return node.data.unary_op.op == .neg and wideIntExpr(self, node.data.unary_op.operand, scope),
        else => return false,
    }
}

/// The operator character of `ZyAny.arith` for an arithmetic `op`.
fn dynOpChar(op: ast.BinOp) ?u8 {
    return switch (op) {
        .add => '+',
        .sub => '-',
        .mul => '*',
        .floordiv => 'f',
        .mod => 'm',
        .bit_and => '&',
        .bit_or => '|',
        .bit_xor => '^',
        .bit_lshift => '<',
        .bit_rshift => '>',
        else => null,
    };
}

/// An arithmetic operation of values of no fixed type (`h ^ c` with `h`
/// and `c` dynamic), emitted through `ZyAny.arith`.
fn dynArithNode(self: *Codegen, e: *Node) bool {
    if (e.kind != .binary_op or e.data.binary_op.inplace) return false;
    if (dynOpChar(e.data.binary_op.op) == null) return false;
    const t = self.typeOf(e) orelse return false;
    if (t.kind != .dynamic) return false;
    const lt = self.typeOf(e.data.binary_op.left);
    const rt = self.typeOf(e.data.binary_op.right);
    return (lt != null and lt.?.kind == .dynamic) or (rt != null and rt.?.kind == .dynamic);
}

/// Whether an operand of the dynamic operation `b` is freed after it: one
/// made by such an operation (`dynArithNode`).
fn dynArithTemps(self: *Codegen, b: anytype) bool {
    return dynArithNode(self, b.left) or dynArithNode(self, b.right);
}

/// `node` (`dynArithNode`) as `struct { v: ZyAny, f: bool }`: its value and
/// whether it is a fresh int (both operands ints when it ran: `ZyInt`'s
/// operations always make a new box). An operand that is itself such an
/// operation is freed after this one when it was a fresh int and is not the
/// result (TODO §7.2: `h = ((h ^ c) * P) & M` on dynamic values).
/// `raising`: where its TypeError is a Python exception (`ZyAny.arithTry`).
fn emitDynArithTmp(self: *Codegen, node: *Node, scope: *Scope, raising: bool) CodegenError!void {
    const b = node.data.binary_op;
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    const lt = dynArithNode(self, b.left);
    const rt = dynArithNode(self, b.right);
    try self.w("__zda{d}: {{ const __zl{d} = ", .{ n, n });
    if (lt) try emitDynArithTmp(self, b.left, scope, raising) else {
        try self.ws("ZyAny.from(");
        try self.emitExpr(b.left, scope);
        try self.ws(")");
    }
    try self.w("; const __zr{d} = ", .{n});
    if (rt) try emitDynArithTmp(self, b.right, scope, raising) else {
        try self.ws("ZyAny.from(");
        try self.emitExpr(b.right, scope);
        try self.ws(")");
    }
    const lv = if (lt) try std.fmt.allocPrint(self.arena, "__zl{d}.v", .{n}) else try std.fmt.allocPrint(self.arena, "__zl{d}", .{n});
    const rv = if (rt) try std.fmt.allocPrint(self.arena, "__zr{d}.v", .{n}) else try std.fmt.allocPrint(self.arena, "__zr{d}", .{n});
    if (raising) {
        const rw = try exceptions.raiseWrap(self);
        try self.w("; const __zv{d} = {s}ZyAny.arithTry({s}, {s}, '{c}'){s}; ", .{ n, rw.prefix, lv, rv, dynOpChar(b.op).?, rw.suffix });
    } else try self.w("; const __zv{d} = ZyAny.arith({s}, {s}, '{c}'); ", .{ n, lv, rv, dynOpChar(b.op).? });
    if (lt) try self.w("if (__zl{d}.f) __zy_any_int_drop(__zl{d}.v, __zv{d}); ", .{ n, n, n });
    if (rt) try self.w("if (__zr{d}.f) __zy_any_int_drop(__zr{d}.v, __zv{d}); ", .{ n, n, n });
    try self.w("break :__zda{d} __ZyDynTmp{{ .v = __zv{d}, .f = {s} == .int and {s} == .int }}; }}", .{ n, n, lv, rv });
}

/// Whether `e` is an arithmetic operation of Python ints emitted through
/// `ZyInt.<op>` (`emitZyIntOp`): its value, when big, is a box of its own
/// that no name, field or container holds.
pub fn zyIntTemp(self: *Codegen, e: *Node) bool {
    if (e.kind != .binary_op or !self.nodeIsBoxedInt(e)) return false;
    return switch (e.data.binary_op.op) {
        .add, .sub, .mul, .bit_and, .bit_or, .bit_xor, .bit_lshift, .bit_rshift => true,
        else => false,
    };
}

/// `ZyInt.<method>(a, b)` on Python ints; an operand that is itself such an
/// operation (`(x << 13) & M`) is a big int nobody else holds: freed right
/// after (TODO §7.2: no garbage left to a collector).
fn emitZyIntOp(self: *Codegen, method: []const u8, left: *Node, right: *Node, scope: *Scope, try_wrap: ?exceptions.RaiseWrap) CodegenError!void {
    const tl = zyIntTemp(self, left);
    const tr = zyIntTemp(self, right);
    const call_m = if (try_wrap != null)
        (if (std.mem.eql(u8, method, "bit_lshift")) "bit_lshiftTry" else "bit_rshiftTry")
    else
        method;
    if (!tl and !tr) {
        if (try_wrap) |wr| try self.ws(wr.prefix);
        try self.w("ZyInt.{s}(", .{call_m});
        try self.emitAsZyInt(left, scope);
        try self.ws(", ");
        try self.emitAsZyInt(right, scope);
        try self.ws(")");
        if (try_wrap) |wr| try self.ws(wr.suffix);
        return;
    }
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("__zit{d}: {{ const __za{d}: ZyInt = ", .{ n, n });
    try self.emitAsZyInt(left, scope);
    try self.w("; const __zb{d}: ZyInt = ", .{n});
    try self.emitAsZyInt(right, scope);
    // (A new left operand: its storage takes the result, `ZyInt.into`.)
    const reuse = tl and for ([_][]const u8{ "add", "sub", "mul", "bit_and", "bit_or", "bit_xor", "bit_lshift", "bit_rshift" }) |m| {
        if (std.mem.eql(u8, m, method)) break true;
    } else false;
    try self.w("; const __zr{d} = ", .{n});
    if (try_wrap) |wr| try self.ws(wr.prefix);
    if (reuse) {
        try self.w("ZyInt.{s}(\"{s}\", __za{d}, __zb{d})", .{ if (try_wrap != null) "intoTry" else "into", call_m, n, n });
    } else try self.w("ZyInt.{s}(__za{d}, __zb{d})", .{ call_m, n, n });
    if (try_wrap) |wr| try self.ws(wr.suffix);
    try self.ws("; ");
    if (tl and !reuse) try self.w("__zy_int_drop(__za{d}, __zr{d}); ", .{ n, n });
    if (tr) try self.w("__zy_int_drop(__zb{d}, __zr{d}); ", .{ n, n });
    try self.w("break :__zit{d} __zr{d}; }}", .{ n, n });
}

/// The index of `p[i]` on a `Ptr`: `emitAsI64`, its i128 arithmetic
/// checked only in a safe build (runtime `__zy_ptr_ix`).
pub fn emitPtrIndex(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    self.ptr_index = true;
    try emitAsI64(self, node, scope);
}

pub fn emitAsI64(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    // (Consumed here: an integer nested in this one is no Ptr index.)
    const ptr_ix = self.ptr_index;
    self.ptr_index = false;
    // `p[i]` of a `Ptr` of integers: the machine value, not a Python `int`.
    if (ptrIntRead(self, node) != null) {
        try self.ws("@as(i64, @intCast((");
        try self.emitExpr(node.data.index.target, scope);
        try self.ws(").get(");
        try emitPtrIndex(self, node.data.index.index, scope);
        try self.ws(")))");
        return;
    }
    // `len(xs)` on concrete containers is already an exact machine integer:
    // skip boxing into ZyInt and immediately unboxing with `__zy_i64`.
    if (node.kind == .call and node.data.call.callee.kind == .identifier and
        std.mem.eql(u8, node.data.call.callee.data.identifier.name, "len") and
        node.data.call.args.len == 1 and node.data.call.kwargs.len == 0 and
        scope.lookup("len") == null and !self.m.funcs.contains("len") and !self.m.classes.contains("len"))
    {
        if (self.typeOf(node.data.call.args[0])) |at| {
            if (at.kind == .list or at.kind == .dict or at.kind == .set or
                at.kind == .bytes or at.kind == .bytearray or at.kind == .range)
            {
                try self.ws("@as(i64, @intCast((@constCast(&");
                try self.emitExpr(node.data.call.args[0], scope);
                try self.ws(")).len()))");
                return;
            }
        }
    }
    // `2 * i + 1` where an index goes: in i128, then the i64 it must fit.
    if (node.kind == .binary_op and self.nodeIsBoxedInt(node) and wideIntExpr(self, node, scope)) {
        try self.ws(if (ptr_ix) "__zy_ptr_ix(" else "__zy_i64_of_i128(");
        try self.emitAsI128(node, scope);
        try self.ws(")");
        return;
    }
    // A name the scope holds natively is already a plain integer, whatever the
    // monomorphizer recorded for it.
    if (isNativeIntExpr(node, scope)) {
        try self.ws("__zy_i64(");
        try emitNativeInt(self, node, scope);
        return self.ws(")");
    }
    if (isNativeListRead(self, node)) return emitNativeListRead(self, node, scope);
    if (identIsNativeInt(self, node, scope)) {
        // `__zy_i64`: the identity on a native int, and right as well if the
        // name turns out boxed in this specialization.
        try self.ws("__zy_i64(");
        try self.emitExpr(node, scope);
        try self.ws(")");
        return;
    }
    // Una operación entre enteros de ancho fijo ya sale nativa de Zig: pedirle
    // `.toI64()` sería pedírselo a un `i32`. El monomorfizador tipa `a + b`
    // como el entero de Python porque eso es lo que es, pero lo que se emite
    // depende de cómo estén declarados los operandos.
    if (emitsNativeInt(self, node, scope)) {
        try self.ws("__zy_i64(");
        try self.emitExpr(node, scope);
        try self.ws(")");
        return;
    }
    if (self.nodeIsBoxedInt(node)) {
        // `__zy_i64`: also a dynamic value, should another specialization
        // have left `int` on this node.
        try self.ws("__zy_i64(");
        try self.emitExpr(node, scope);
        try self.ws(")");
    } else {
        // Un valor dinámico sabe en ejecución qué guarda: donde hace falta un
        // entero nativo (un índice, un corte) se le pide.
        const t = self.typeOf(node);
        if (t != null and t.?.kind == .dynamic) {
            try self.ws("(");
            try self.emitExpr(node, scope);
            try self.ws(").asI64()");
            return;
        }
        // Whatever this specialization made of it (native, boxed, dynamic).
        try self.ws("__zy_i64(");
        try self.emitExpr(node, scope);
        try self.ws(")");
    }
}

/// Emit an expression evaluated entirely in native i128, used for promoted
/// accumulator arithmetic. Integer sub-expressions are widened to i128 at the
/// leaves and combined with native operators, so intermediate products (e.g.
/// `i * i`) cannot overflow i64 before reaching the accumulator. Boxed ZyInt
/// leaves are narrowed via `__zy_as_i128`; native ints are widened with
/// `@as(i128, ...)`. Non-integer/opaque sub-expressions fall back to a
/// runtime conversion.
pub fn emitAsI128(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    // Una función de enteros con clon nativo y argumentos nativos: el clon
    // directo, sin encajar el resultado (`__zy_fastcall_i128`).
    if (node.kind == .call and self.fastCallable(node.data.call)) {
        const c = node.data.call;
        var all_native = true;
        for (c.args) |a| {
            if (!isNativeIntExpr(a, scope)) all_native = false;
        }
        if (all_native and stmt_mod.boundedCallOk(self, node, scope)) {
            const nm = c.callee.data.identifier.name;
            try self.w("@as(i128, {s}__zb(", .{nm});
            for (c.args, 0..) |a, i| {
                if (i > 0) try self.ws(", ");
                try emitNativeInt(self, a, scope);
            }
            try self.ws("))");
            return;
        }
        if (all_native) {
            const nm = c.callee.data.identifier.name;
            try self.w("__zy_fastcall_i128({s}__zf, {s}__zs, .{{", .{ nm, nm });
            for (c.args, 0..) |a, i| {
                if (i > 0) try self.ws(", ");
                try emitNativeInt(self, a, scope);
            }
            try self.ws("})");
            return;
        }
    }
    switch (node.kind) {
        .int_literal => {
            // Plain integer literal: emit as a typed i128 constant.
            try self.w("@as(i128, {s})", .{node.data.int_literal.text});
        },
        .binary_op => {
            const b = node.data.binary_op;
            switch (b.op) {
                .add, .sub, .mul => {
                    try self.ws("(");
                    try self.emitAsI128(b.left, scope);
                    try self.w(" {s} ", .{zigBinOp(b.op)});
                    try self.emitAsI128(b.right, scope);
                    try self.ws(")");
                },
                .floordiv => {
                    try self.ws("@divFloor(");
                    try self.emitAsI128(b.left, scope);
                    try self.ws(", ");
                    try self.emitAsI128(b.right, scope);
                    try self.ws(")");
                },
                .mod => {
                    try self.ws("@mod(");
                    try self.emitAsI128(b.left, scope);
                    try self.ws(", ");
                    try self.emitAsI128(b.right, scope);
                    try self.ws(")");
                },
                else => {
                    // Unexpected op in an i128 context: convert at runtime.
                    try self.ws("__zy_as_i128(");
                    try self.emitExpr(node, scope);
                    try self.ws(")");
                },
            }
        },
        .unary_op => {
            const u = node.data.unary_op;
            if (u.op == .neg) {
                try self.ws("-(");
                try self.emitAsI128(u.operand, scope);
                try self.ws(")");
                return;
            }
            try self.ws("__zy_as_i128(");
            try self.emitExpr(node, scope);
            try self.ws(")");
        },
        .if_expr => {
            const ie = node.data.if_expr;
            try self.ws("(if (");
            try self.emitExpr(ie.cond, scope);
            try self.ws(") ");
            try self.emitAsI128(ie.then_val, scope);
            try self.ws(" else ");
            try self.emitAsI128(ie.else_val, scope);
            try self.ws(")");
        },
        .index => if (ptrIntRead(self, node) != null) {
            try self.ws("@as(i128, (");
            try self.emitExpr(node.data.index.target, scope);
            try self.ws(").get(");
            try emitPtrIndex(self, node.data.index.index, scope);
            try self.ws("))");
        } else {
            try self.ws("__zy_as_i128(");
            try self.emitExpr(node, scope);
            try self.ws(")");
        },
        else => {
            // A loop variable bound from a native list element also has its
            // raw i64 in scope; widen that directly.
            if (node.kind == .identifier) if (self.raw_i64_alias) |ra| if (ra.get(node.data.identifier.name)) |raw| {
                try self.w("@as(i128, {s})", .{raw});
                return;
            };
            // Identifier / call / index / etc. A boxed ZyInt or any integer
            // is converted to i128 by the runtime helper; a native i128
            // accumulator read passes through unchanged.
            try self.ws("__zy_as_i128(");
            try self.emitExpr(node, scope);
            try self.ws(")");
        },
    }
}

/// Emit a function's `__annotations__` as a runtime `ZyDict([]const u8, []const u8)`
/// Emit a condition expression lowered to a Zig `bool`, applying Python
/// truthiness rules. Used for `if`/`while` conditions where the operand may be
/// a non-bool value (a number, container, optional, or class instance defining
/// `__bool__`/`__len__`). A plain `bool` (or `unknown`) is emitted as-is.
/// `C.m` read as a value, or `obj.sm` (mono types them dynamic): the
/// function `m` the class holds (`__ZyMethodValue`, rt_dynmeth.zig, by the qualified name of
/// the class that defines it) through `__zy_descr_get`, which leaves a
/// function or a @staticmethod as itself and binds a @classmethod to `C`.
fn emitClassFnValue(self: *Codegen, node: *Node, tt: *types.Type, scope: *Scope) CodegenError!bool {
    const cls = tt.class_name;
    const nt = self.typeOf(node) orelse return false;
    if (nt.kind != .dynamic) return false;
    const mname = node.data.member.name;
    const m = self.m.classMethod(cls, mname) orelse return false;
    var owner = cls;
    find: for (self.m.mro(cls)) |cn| {
        const cnode = self.m.classes.get(cn) orelse continue;
        for (cnode.data.class_def.methods) |om| if (om == m) {
            owner = cn;
            break :find;
        };
    }
    try self.ws("__zy_descr_get(");
    try @import("classes.zig").emitMethodValue(self, owner, m.data.function_def);
    try self.ws(", ");
    // Through the class: no object; through an object: it, and its class.
    if (tt.is_class_ref) {
        try self.ws("ZyAny.fromNone(), ZyAny.from(");
        try self.emitExpr(node.data.member.target, scope);
        try self.ws("))");
    } else {
        try self.ws("ZyAny.from(");
        try self.emitExpr(node.data.member.target, scope);
        try self.w("), ZyAny.from({s}))", .{try self.sanitizeIdent(cls)});
    }
    return true;
}

/// The wrap of a call of the class's `__bool__` / `__len__` for a truth
/// value: what it raises goes up where it can (`raiseWrap`), else ends the
/// program; a method that cannot raise, as it is.
fn truthWrap(self: *Codegen, class_name: []const u8, dunder: []const u8) CodegenError!exceptions.RaiseWrap {
    _ = class_name;
    _ = dunder;
    if (self.cur_can_raise or self.cur_try_label != null) {
        const w = try exceptions.raiseWrap(self);
        return .{ .prefix = try std.fmt.allocPrint(self.arena, "{s}__zy_eu(", .{w.prefix}), .suffix = try std.fmt.allocPrint(self.arena, "){s}", .{w.suffix}) };
    }
    return .{ .prefix = "__zy_noerr(", .suffix = ")" };
}

/// The object of `o.name` that may be None: None is Python's
/// AttributeError there (`__zy_notnone_fatal`), else the object.
fn emitNotNoneRecv(self: *Codegen, mem: ast.Member, line: usize, scope: *Scope) CodegenError!void {
    const can_raise = self.cur_can_raise or self.cur_try_label != null;
    const wrap: exceptions.RaiseWrap = if (can_raise) try exceptions.raiseWrap(self) else .{};
    try self.ws("(");
    try self.ws(wrap.prefix);
    try self.ws(if (can_raise) "__zy_notnone(" else "__zy_notnone_fatal(");
    try self.emitExpr(mem.target, scope);
    try self.w(", \"{s}\", \"{s}\", {d})", .{ mem.name, self.src_file, line });
    try self.ws(wrap.suffix);
    try self.ws(")");
}

pub fn emitTruthy(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    if (node.decided) |v| return emitDecided(self, node, v, scope);
    const ty = self.typeOf(node);
    const k = if (ty) |t| t.kind else .unknown;
    // Arithmetic on machine integers whose exact value an i128 holds
    // (`fm & (1 << r)`): nonzero, as an i128.
    if ((node.kind == .binary_op or node.kind == .unary_op) and Codegen.typeIsBoxedInt(ty) and wideBits(self, node, scope) != null) {
        try self.ws("(");
        try emitWide(self, node, scope);
        try self.ws(" != 0)");
        return;
    }
    // A `math` array: the truth of its one element (of none or of more,
    // the library's ValueError, which a handler can take).
    if (ty) |t| if (@import("../stdlib/arrays.zig").ndOf(t) != null) {
        const wr: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null) try exceptions.raiseWrap(self) else .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
        try self.w("{s}__zy_arr_truth_try(", .{wr.prefix});
        try self.emitExpr(node, scope);
        try self.w("){s}", .{wr.suffix});
        return;
    };
    // A typed pointer is true when it is not NULL.
    if (ty) |t| if (t.kind == .instance and t.elem != null and std.mem.eql(u8, t.class_name, "__ZyPtr")) {
        try self.ws("(");
        try self.emitExpr(node, scope);
        try self.ws(").truthy()");
        return;
    };
    // `a and b` / `a or b` as a condition: only their truth matters, so the
    // truth of each operand (the value, of whatever type, is never built).
    if (node.kind == .binary_op and
        (node.data.binary_op.op == .logic_and or node.data.binary_op.op == .logic_or))
    {
        const b = node.data.binary_op;
        try self.ws("(");
        try emitTruthy(self, b.left, scope);
        try self.ws(if (b.op == .logic_and) " and " else " or ");
        // `isinstance(v, C) and <right>` with `v` dynamic: on the right, `v`
        // is what it holds, with its type (as in `emitLogical`).
        if (b.op == .logic_and) if (@import("../static_none.zig").dynIsinstance(b.left)) |dn| {
            if (scope.lookup(dn.name)) |vt| if (vt.kind == .dynamic) {
                if (try stmt_mod.dynNarrowType(self, dn.cls)) |nty| {
                    const fresh = try self.freshName(dn.name);
                    const n = self.tmp_counter;
                    self.tmp_counter += 1;
                    try self.w("__dn{d}: {{ const {s} = __zy_dyn_as({s}, {s}); _ = &{s}; break :__dn{d} ", .{ n, fresh, try types.zigTypeName(self.arena, nty), try self.sanitizeIdent(dn.name), fresh, n });
                    const prev = self.name_alias.get(dn.name);
                    try self.name_alias.put(dn.name, fresh);
                    var inner = Scope.initChild(self.arena, scope);
                    try inner.put(dn.name, nty);
                    try emitTruthy(self, b.right, &inner);
                    if (prev) |p| try self.name_alias.put(dn.name, p) else _ = self.name_alias.remove(dn.name);
                    try self.ws("; })");
                    return;
                }
            };
        };
        const added = try pushNarrow(self, b);
        try emitTruthy(self, b.right, scope);
        popNarrow(self, added);
        try self.ws(")");
        return;
    }
    // A function, a closure or a bound method is always true.
    const fn_like = k == .closure or k == .closure_union or k == .func or k == .bound or (k == .unknown and node.kind == .identifier and
        (if (scope.lookup(node.data.identifier.name)) |st| st.kind == .closure or st.kind == .closure_union or st.kind == .func or st.kind == .bound else false));
    if (fn_like) {
        try self.ws("(blk_truthy: { _ = &");
        try self.emitExpr(node, scope);
        try self.ws("; break :blk_truthy true; })");
        return;
    }
    switch (k) {
        .bool => try self.emitExpr(node, scope),
        // A type not known here (a module's name read before the module
        // binds it): the truth of what the value turns out to be.
        .unknown => {
            try self.ws("__zy_truthy(");
            try self.emitExpr(node, scope);
            try self.ws(")");
        },
        .instance => {
            const cn = ty.?.class_name;
            if (self.m.classes.contains(cn) and (self.m.isClassAttrMutated(cn, "__bool__") or self.m.isClassAttrMutated(cn, "__len__"))) {
                try self.ws("__zy_truthy(ZyAny.from(");
                try self.emitExpr(node, scope);
                try self.ws("))");
            } else if (self.m.classMethod(cn, "__bool__") != null) {
                // (What it returns, as a truth value: a dynamic one too; what
                // it raises goes on, `truthWrap`.)
                // (No bool is Python's TypeError, `__zy_bool_ret_try`.)
                const wr = try truthWrap(self, cn, "__bool__");
                try self.w("{s}__zy_bool_ret_try({s}___bool__(", .{ wr.prefix, cn });
                try self.emitReceiverPtr(node, scope);
                try self.w(")){s}", .{wr.suffix});
            } else if (self.m.classMethod(cn, "__len__") != null) {
                // `__len__` truthiness: non-zero length is truthy (a
                // negative one Python's ValueError, `__zy_len_truth_try`).
                const wr = try truthWrap(self, cn, "__len__");
                try self.w("{s}__zy_len_truth_try({s}___len__(", .{ wr.prefix, cn });
                try self.emitReceiverPtr(node, scope);
                try self.w(")){s}", .{wr.suffix});
            } else {
                // No __bool__/__len__: an instance is always truthy in Python.
                // (A variable is discarded by address: it may be used later.)
                try self.ws(if (node.kind == .identifier) "(blk_truthy: { _ = &" else "(blk_truthy: { _ = ");
                try self.emitExpr(node, scope);
                try self.ws("; break :blk_truthy true; })");
            }
        },
        .int => {
            // (A Python int of any size: `__zy_truthy`, which asks a big one
            // without making it a machine integer; a native one stays a
            // plain `!= 0`.)
            if (self.nodeIsBoxedInt(node)) {
                try self.ws("__zy_truthy(");
                try self.emitExpr(node, scope);
                try self.ws(")");
            } else {
                try self.ws("(");
                try self.emitAsI64(node, scope);
                try self.ws(" != 0)");
            }
        },
        .float => {
            try self.ws("(");
            try self.emitExpr(node, scope);
            try self.ws(" != 0.0)");
        },
        .none => try self.ws("false"),
        .optional => {
            // Un opcional es falso si es None **o** si lo que guarda es falso
            // (`Optional[str]` con "", `Optional[int]` con 0). Un objeto sin
            // `__bool__`/`__len__` es siempre verdadero: basta con `!= null`.
            const inner = ty.?.elem;
            if (inner != null and inner.?.kind == .instance) {
                const cn = inner.?.class_name;
                const n = self.tmp_counter;
                self.tmp_counter += 1;
                if (self.m.classMethod(cn, "__bool__") != null) {
                    const wr = try truthWrap(self, cn, "__bool__");
                    try self.ws("(if (");
                    try self.emitExpr(node, scope);
                    try self.w(") |__ob{d}| __zy_truthy({s}{s}___bool__(__ob{d}){s}) else false)", .{ n, wr.prefix, cn, n, wr.suffix });
                } else if (self.m.classMethod(cn, "__len__") != null) {
                    const wr = try truthWrap(self, cn, "__len__");
                    try self.ws("(if (");
                    try self.emitExpr(node, scope);
                    try self.w(") |__ob{d}| __zy_int({s}{s}___len__(__ob{d}){s}).toI64() != 0 else false)", .{ n, wr.prefix, cn, n, wr.suffix });
                } else {
                    try self.ws("(");
                    try self.emitExpr(node, scope);
                    try self.ws(" != null)");
                }
                return;
            }
            try self.ws("__zy_truthy(");
            try self.emitExpr(node, scope);
            try self.ws(")");
        },
        .string => {
            try self.ws("(");
            try self.emitExpr(node, scope);
            try self.ws(".len != 0)");
        },
        .list, .dict, .set, .bytes, .bytearray, .range, .dictview => {
            try self.ws("(@constCast(&");
            try self.emitExpr(node, scope);
            try self.ws(").len() != 0)");
        },
        .tuple => {
            try self.ws("(");
            try self.emitExpr(node, scope);
            try self.ws(".len != 0)");
        },
        .dynamic => {
            // (What its `__bool__` raises, as the exception it is.)
            const wr: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null) try exceptions.raiseWrap(self) else .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
            try self.w("{s}ZyAny.truthyTry(ZyAny.from(", .{wr.prefix});
            try self.emitExpr(node, scope);
            try self.w(")){s}", .{wr.suffix});
        },
        // A call to a function that returns nothing: it runs, and its None
        // is false.
        .void => {
            try self.ws("(blk_truthy: { _ = ");
            try self.emitExpr(node, scope);
            try self.ws("; break :blk_truthy false; })");
        },
        else => try self.emitExpr(node, scope),
    }
}

/// literal. Keys are annotated parameter names plus "return"; values are the
/// annotation source text (Python exposes the evaluated types, but a static
/// compiler keeps them as their textual form). Unannotated params are omitted,
/// matching Python, which only records explicitly annotated names.
fn emitAnnotationsDict(self: *Codegen, fd: ast.FunctionDef) CodegenError!void {
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("__anblk{d}: {{ var __an{d} = ZyDict([]const u8, []const u8).init(); ", .{ n, n });
    for (fd.params) |p| {
        if (p.type_annot) |an| {
            try self.w("__an{d}.put(\"{s}\", \"{s}\"); ", .{ n, p.name, an });
        }
    }
    if (fd.return_annot) |ra| {
        try self.w("__an{d}.put(\"return\", \"{s}\"); ", .{ n, ra });
    }
    try self.w("_ = &__an{d}; break :__anblk{d} __an{d}; }}", .{ n, n, n });
}

/// ¿Dos valores de estos tipos no pueden ser iguales nunca? Un texto y un
/// número, una lista y un dict... Los números se comparan entre sí (`1 ==
/// 1.0`), y lo dinámico, lo opcional o lo desconocido se decide al ejecutar.
/// An object with no `__eq__` of its own (`object()`, a class of the
/// program without it) against a builtin value: Python's `==` is identity,
/// so they are never equal.
fn plainObjectVsValue(self: *Codegen, lt: ?*Type, rt: ?*Type) bool {
    const a = lt orelse return false;
    const b = rt orelse return false;
    const plain = struct {
        fn f(cg: *Codegen, t: *Type) bool {
            if (t.kind != .instance or t.is_class_ref or t.is_polymorphic) return false;
            if (std.mem.eql(u8, t.class_name, "__ZyObject")) return true;
            return cg.m.classes.contains(t.class_name) and cg.m.classMethod(t.class_name, "__eq__") == null;
        }
    }.f;
    const builtin = struct {
        fn f(t: *Type) bool {
            return switch (t.kind) {
                .int, .float, .bool, .string, .bytes, .bytearray, .list, .tuple, .dict, .set, .none => true,
                else => false,
            };
        }
    }.f;
    return (plain(self, a) and builtin(b)) or (plain(self, b) and builtin(a));
}

fn neverEqual(lt: ?*Type, rt: ?*Type) bool {
    const a = lt orelse return false;
    const b = rt orelse return false;
    const Group = enum { number, text, bytes, list, tuple, dict, set, none, other };
    const group = struct {
        fn f(t: *Type) Group {
            return switch (t.kind) {
                .int, .float, .bool => .number,
                .string => .text,
                .bytes, .bytearray => .bytes,
                .list => .list,
                .tuple => .tuple,
                .dict => .dict,
                .set => .set,
                .none => .none,
                else => .other,
            };
        }
    }.f;
    const ga = group(a);
    const gb = group(b);
    if (ga == .other or gb == .other) return false;
    // Una lista puede ser una tupla de longitud variable (`*args`).
    if ((ga == .list and gb == .tuple) or (ga == .tuple and gb == .list)) return false;
    return ga != gb;
}

/// An argument of a call of a dunder (`methodCallee`) as its parameter `i`
/// takes it (one the body rebinds is of any type: `self, other =
/// _convert_for_comparison(...)`; a dispatcher's, of the methods it runs).
fn emitDunderArg(self: *Codegen, callee: @import("classes.zig").MethodCallee, i: usize, arg: *Node, native: bool, scope: *Scope) CodegenError!void {
    const want: ?*Type = if (callee.params.len > i) callee.params[i].ty else null;
    const have = self.typeOf(arg);
    if (want != null and have != null and !want.?.eql(have.?)) return self.emitCoerced(arg, want, scope);
    return emitIntOperand(self, arg, scope, native);
}

/// `a OP b` through the comparison method the monomorphizer chose for `node`
/// (`__eq__` with another object and with an `int` are two functions),
/// wrapped when it can raise; `negate` for a `!=` derived from `__eq__`.
fn emitCmpDunder(self: *Codegen, node: *Node, negate: bool, recv: *Node, other: *Node, other_native: bool, scope: *Scope) CodegenError!void {
    const mm = try self.targetOf(node);
    const callee = try @import("classes.zig").methodCallee(self, recv, if (self.m.methodNamed(mm)) |mi| mi.method_name else "", mm);
    const wr: exceptions.RaiseWrap = if (callee.raises) try exceptions.raiseWrap(self) else .{};
    // What the method gives, when the comparison is typed as that (mono:
    // `a == b` is what `__eq__` returns, any object).
    const raw = !negate and (if (self.typeOf(node)) |t| t.kind != .bool else false);
    if (negate) try self.ws("!");
    // As a bool (`NotImplemented` from a dynamic `__eq__` is not equal);
    // `__zy_eu`: the specialization emitted may not raise.
    try self.ws(if (raw) "(" else "__zy_eq_result(");
    if (wr.prefix.len > 0) try self.w("{s}__zy_eu({s}(", .{ wr.prefix, callee.name }) else try self.w("{s}(", .{callee.name});
    try self.emitReceiverPtr(recv, scope);
    try self.ws(", ");
    // The operand as the specialization's parameter takes it (one the body
    // rebinds is of any type: `self, other = _convert_for_comparison(...)`).
    try emitDunderArg(self, callee, 1, other, other_native, scope);
    // Its other parameters, with their defaults (`__eq__(self, other,
    // context=None)`).
    if (self.m.methodNamed(mm)) |mi| try emitDunderDefaults(self, mi.class_name, mi.method_name, scope);
    if (wr.prefix.len > 0) try self.w(")){s})", .{wr.suffix}) else try self.ws("))");
}

/// `Clase_dunder(x)`: un método especial sin más argumentos (`-x`, `len(x)`,
/// `str(x)`...), envuelto si puede lanzar.
pub fn emitDunder1(self: *Codegen, cls: []const u8, dname: []const u8, recv: *Node, scope: *Scope) CodegenError!void {
    const mm = try std.fmt.allocPrint(self.arena, "{s}_{s}", .{ cls, dname });
    // On a value of a hierarchy: its dispatcher, by pointer (`methodCallee`).
    if (self.typeOf(recv)) |t| if (t.kind == .instance and t.is_polymorphic and !t.is_class_ref) {
        const callee = try @import("classes.zig").methodCallee(self, recv, dname, mm);
        const pwr: exceptions.RaiseWrap = if (callee.raises) try exceptions.raiseWrap(self) else .{};
        try self.w("{s}{s}(", .{ pwr.prefix, callee.name });
        try self.emitReceiverPtr(recv, scope);
        const NoArgs = struct { args: []const *Node = &.{}, kwargs: []const ast.KwArg = &.{} };
        try @import("call/method_calls.zig").emitMethodTailArgs(self, cls, dname, NoArgs{}, 1, scope);
        try self.w("){s}", .{pwr.suffix});
        return;
    };
    const wr: exceptions.RaiseWrap = if (exceptions.methodRaises(self, mm)) try exceptions.raiseWrap(self) else .{};
    try self.w("{s}{s}(", .{ wr.prefix, mm });
    try self.emitExpr(recv, scope);
    // Its other parameters, with their defaults (`__str__(self, eng=False)`).
    const NoArgs = struct { args: []const *Node = &.{}, kwargs: []const ast.KwArg = &.{} };
    try @import("call/method_calls.zig").emitMethodTailArgs(self, cls, dname, NoArgs{}, 1, scope);
    try self.w("){s}", .{wr.suffix});
}

/// Los identificadores de `n` que son variables del ámbito (sin entrar en
/// lambdas), una vez cada uno.
pub fn collectScopeIdents(self: *Codegen, n: *Node, scope: *Scope, out: *std.ArrayList(*Node)) void {
    if (n.kind == .lambda_expr) return;
    if (n.kind == .identifier) {
        const nm = n.data.identifier.name;
        if (scope.lookup(nm) == null) return;
        for (out.items) |o| if (std.mem.eql(u8, o.data.identifier.name, nm)) return;
        out.append(self.arena, n) catch {};
        return;
    }
    const C = struct {
        cg: *Codegen,
        scope: *Scope,
        out: *std.ArrayList(*Node),
        fn go(c: *@This(), x: *Node) void {
            collectScopeIdents(c.cg, x, c.scope, c.out);
        }
    };
    var c = C{ .cg = self, .scope = scope, .out = out };
    ast.forEachChild(n, &c, C.go);
}

/// A branch of `a if c else b` as the type of the whole: like `emitCoerced`,
/// and a `list[T]` branch where the whole is `list[T | None]` is widened.
fn emitBranchAs(self: *Codegen, branch: *Node, want: ?*Type, scope: *Scope) CodegenError!void {
    if (want) |w| if (self.typeOf(branch)) |bt| {
        if (w.kind == .list and bt.kind == .list and w.elem != null and bt.elem != null and !w.elem.?.eql(bt.elem.?) and
            w.elem.?.kind == .optional and w.elem.?.elem != null and w.elem.?.elem.?.eql(bt.elem.?))
        {
            try self.w("__zy_list_widen({s}, ", .{try types.zigTypeName(self.arena, w.elem.?)});
            try self.emitExpr(branch, scope);
            try self.ws(")");
            return;
        }
        // `self.tzinfo if keep else tzinfo` with `tzinfo` a `?bool` (the
        // `True` default and None): an optional of another payload, by value.
        if (w.kind == .optional and bt.kind == .optional and !w.eql(bt) and w.elem != null and bt.elem != null and
            w.elem.?.kind == .instance and (bt.elem.?.kind == .bool or bt.elem.?.kind == .int or bt.elem.?.kind == .none))
        {
            try self.w("__zy_conv_as({s}, ", .{try types.zigTypeName(self.arena, w)});
            try self.emitExpr(branch, scope);
            try self.ws(")");
            return;
        }
    };
    return self.emitCoerced(branch, want, scope);
}

/// Whether the function being emitted receives `cls` as a value (a
/// classmethod's `cls` is not one: it is the class, resolved at compile time).
fn clsIsParam(self: *Codegen) bool {
    for (self.cur_params) |p| if (std.mem.eql(u8, p.name, "cls")) return !p.ty.is_class_ref and p.ty.kind != .unknown;
    return false;
}

/// An empty container: `[]`, `{}`, or `set()`/`frozenset()`/`list()`/`dict()`.
fn isEmptyCtor(n: *Node) bool {
    return switch (n.kind) {
        .list => n.data.list.elements.len == 0,
        .dict => n.data.dict.entries.len == 0,
        .set => n.data.set.elements.len == 0,
        .call => blk: {
            const c = n.data.call;
            if (c.args.len != 0 or c.callee.kind != .identifier) break :blk false;
            const nm = c.callee.data.identifier.name;
            break :blk std.mem.eql(u8, nm, "set") or std.mem.eql(u8, nm, "frozenset") or std.mem.eql(u8, nm, "list") or std.mem.eql(u8, nm, "dict");
        },
        else => false,
    };
}

/// `C.__dict__`: `__module__`, the class variables and the methods, in
/// declaration order (methods print as functions).
/// `C.__dict__` / `vars(C)` of a class of the program: its namespace as
/// Python fills it, in order: `__module__`, `__firstlineno__`, its docstring,
/// its variables and functions in the order of its body, the instance
/// attributes its methods assign (`__static_attributes__`), and what the
/// program gave it when it ran (`__zy_class_setattr`).
pub fn emitClassDict(self: *Codegen, class_name: []const u8, cnode: *Node) CodegenError!void {
    const cd = cnode.data.class_def;
    const with_ns = self.m.class_ns_names.count() > 0 or self.m.class_setattr_any.count() > 0;
    if (with_ns) try self.ws("__zy_class_dict_ns(");
    try self.w("__zy_namedict(.{{ .{{ \"__module__\", if (@hasDecl({s}, \"__zy_module\")) {s}.__zy_module else \"__main__\" }}, .{{ \"__firstlineno__\", {d} }}, ", .{ class_name, class_name, cnode.line });
    var doc: ?[]const u8 = null;
    for (cd.class_attrs) |ca| if (ca.kind == .expr_stmt and ca.data.expr_stmt.expr.kind == .string_literal) {
        doc = ca.data.expr_stmt.expr.data.string_literal.value;
    };
    if (doc) |d| try self.w(".{{ \"__doc__\", \"{f}\" }}, ", .{std.zig.fmtString(d)});
    // The body in source order: class variables and methods.
    const cvm = self.m.class_vars.get(class_name);
    // Descriptors (desugar/classes.zig): stored as `zy__d_<name>` with a
    // synthetic `@property` method `<name>`; expose the descriptor itself
    // under `<name>` in `C.__dict__`, as Python does.
    var descr_names = std.StringHashMap(void).init(self.arena);
    for (cd.class_attrs) |ca| if (ca.kind == .assign and ca.data.assign.target_node == null) {
        const raw = ca.data.assign.target;
        if (std.mem.startsWith(u8, raw, "zy__d_") and cvm != null and cvm.?.contains(raw)) {
            try descr_names.put(raw["zy__d_".len..], {});
        }
    };
    var items = std.ArrayList(*Node).empty;
    for (cd.class_attrs) |ca| if (ca.kind == .assign and ca.data.assign.target_node == null) try items.append(self.arena, ca);
    for (cd.methods) |m| if (m.kind == .function_def and !std.mem.startsWith(u8, m.data.function_def.name, "__zy") and !descr_names.contains(m.data.function_def.name)) try items.append(self.arena, m);
    std.mem.sort(*Node, items.items, {}, struct {
        fn lt(_: void, x: *Node, y: *Node) bool {
            return x.line < y.line or (x.line == y.line and x.col < y.col);
        }
    }.lt);
    var seen = std.StringHashMap(void).init(self.arena);
    for (items.items) |it| {
        const raw = if (it.kind == .assign) it.data.assign.target else it.data.function_def.name;
        const nm = if (it.kind == .assign and std.mem.startsWith(u8, raw, "zy__d_")) raw["zy__d_".len..] else raw;
        if (seen.contains(nm)) continue;
        try seen.put(nm, {});
        if (it.kind == .assign) {
            if (cvm == null or !cvm.?.contains(raw)) continue;
            try self.w(".{{ \"{s}\", {s}_{s} }}, ", .{ nm, class_name, raw });
        } else {
            // (The function itself: its `__doc__`, `__name__`, its dict; a
            // `@staticmethod` or `@classmethod` in its descriptor object, as
            // the class's namespace holds it.)
            const fdec = it.data.function_def.decorators;
            const mono_cls = @import("../mono/classes.zig");
            const wrap_kind: ?u8 = if (mono_cls.hasDecorator(fdec, "staticmethod")) 1 else if (mono_cls.hasDecorator(fdec, "classmethod")) 2 else null;
            try self.w(".{{ \"{s}\", ", .{nm});
            if (wrap_kind != null) try self.ws("__zy_sys___zy_descr_wrap(");
            try @import("classes.zig").emitMethodValue(self, class_name, it.data.function_def);
            if (wrap_kind) |k| try self.w(", {d})", .{k});
            try self.ws(" }, ");
        }
    }
    // Instance attributes assigned through `self`, sorted.
    const fs = try self.arena.dupe([]const u8, cd.fields);
    std.mem.sort([]const u8, fs, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.order(u8, x, y) == .lt;
        }
    }.lt);
    try self.ws(".{ \"__static_attributes__\", __zy_str_tuple(&.{ ");
    for (fs) |f| try self.w("\"{s}\", ", .{f});
    try self.ws("}) }, ");
    if (cd.bases.len == 0) try self.ws(".{ \"__dict__\", ZyAny.fromNone() }, .{ \"__weakref__\", ZyAny.fromNone() }, ");
    if (doc == null) try self.ws(".{ \"__doc__\", ZyAny.fromNone() }, ");
    try self.ws("})");
    if (with_ns) try self.w(", {s})", .{class_name});
}

/// Whether `obj.name` reads a field of an object of the program.
fn memberIsField(self: *Codegen, node: *Node) bool {
    const tt = self.typeOf(node.data.member.target) orelse return false;
    const owner = if (tt.kind == .optional and tt.elem != null) tt.elem.? else tt;
    if (owner.kind != .instance or owner.is_class_ref) return false;
    const fm = self.m.class_fields.get(owner.class_name) orelse return false;
    return fm.contains(node.data.member.name);
}

/// The value inside the optional `recv` —by pointer when `by_ptr`, for a
/// write: the same object, never a copy— or Python's TypeError
/// (`'NoneType' object <what>`) when it is None. One rule for every
/// subscript through an optional (here, and `openOptionalWrite` in
/// stmt/assign.zig).
pub fn emitUnwrapOrRaise(self: *Codegen, recv: *Node, scope: *Scope, line: usize, what: []const u8, by_ptr: bool) CodegenError!void {
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    const wrap = (try exceptions.wrapFor(self, "TypeError")) orelse exceptions.RaiseWrap{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
    try self.ws("if (");
    const saved_nau = self.no_auto_unwrap;
    self.no_auto_unwrap = true;
    try self.emitExpr(recv, scope);
    self.no_auto_unwrap = saved_nau;
    if (by_ptr)
        try self.w(") |*__zyp{d}| @constCast(__zyp{d})", .{ n, n })
    else
        try self.w(") |__zyp{d}| __zyp{d}", .{ n, n });
    try self.w(" else {{ _ = {s}@as(__zy_RErr!void, __zy_raise_at(__ZY_TYPE_ERROR, \"'NoneType' object {s}\", \"{s}\", {d})){s}; unreachable; }}", .{ wrap.prefix, what, self.src_file, line, wrap.suffix });
}

/// Whether field `name` of an object of class `base` or a subclass of it
/// (a polymorphic value) may be unset in some variant.
fn polyTracked(self: *Codegen, base: []const u8, name: []const u8) bool {
    const uf = @import("unset_fields.zig");
    for (self.m.polySubclasses(base)) |c| if (uf.tracked(self, c, name)) return true;
    return false;
}
