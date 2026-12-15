// Named closure struct emission for nested `def`s (Fase 2). A nested function
// is lowered to a capturing struct `__ZyClosureN` with the captured free
// variables as fields and a `call` method holding the (multi-statement) body.
//
// Two emission sites must agree on `closure_id`:
//   1. `emitNestedDef` (codegen/stmt.zig) computes the captures, records them
//      on the closure Type, and emits the struct *literal* at the point of
//      definition: `__ZyClosureN{ .cap = cap, ... }`.
//   2. `emitClosureStructs` (here) emits the named struct *type definitions* at
//      module scope so functions can name `__ZyClosureN` as a return type.
//
// Because (1) runs first (during instance body emission) and records captures
// on the Type, (2) can rely on those captures being populated.
const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");

const Node = ast.Node;
const Type = types.Type;
const codegen = @import("mod.zig");
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Scope = @import("scope.zig").Scope;
const stmts = @import("stmt.zig");

/// Emit named struct definitions for every function-def closure type that was
/// materialized during instance emission. Must run AFTER instances are emitted
/// (so capture metadata is populated) but the output is prepended before them;
/// the driver buffers accordingly.
pub fn emitClosureStructs(self: *Codegen) CodegenError!void {
    // Emit one named struct per nested-def closure type recorded during
    // instance emission (each already carries resolved param/return/capture
    // metadata and a unique closure_id).
    //
    // Emitting one closure's body (via `emitOneClosureStruct` -> `emitBlock`)
    // can itself discover further nested defs and append them to
    // `nested_closures` (e.g. a decorator factory `repeat > deco > wrapper`
    // nests three levels deep). Use an index-based loop that re-reads the list
    // length each iteration so these newly-registered closures are also
    // emitted. Track which closure_ids have already been emitted to avoid
    // duplicate struct definitions.
    var i: usize = 0;
    while (i < self.nested_closures.items.len) : (i += 1) {
        const t = self.nested_closures.items[i];
        const ln = t.lambda_node orelse continue;
        const node: *Node = @ptrCast(@alignCast(ln));
        if (node.kind != .function_def) continue; // lambdas stay inline
        if (self.emitted_closure_ids.contains(t.closure_id)) continue;
        try self.emitted_closure_ids.put(self.arena, t.closure_id, {});
        try emitOneClosureStruct(self, t, node);
    }
}

fn emitOneClosureStruct(self: *Codegen, clos: *Type, node: *Node) CodegenError!void {
    // (Written apart from the function that defines it: that one's frame
    // line, `cur_line_var`, is not in scope; its own lines go by `__zy_at`.)
    const saved_line_var = self.cur_line_var;
    self.cur_line_var = null;
    defer self.cur_line_var = saved_line_var;
    // El cuerpo de una función anidada no es el del generador que la rodea.
    const saved_gen_fields = self.cur_gen_fields;
    const saved_gen_types = self.cur_gen_types;
    self.cur_gen_fields = null;
    self.cur_gen_types = null;
    defer {
        self.cur_gen_fields = saved_gen_fields;
        self.cur_gen_types = saved_gen_types;
    }
    const fd = node.data.function_def;
    const struct_name = try types.zigTypeName(self.arena, clos); // __ZyClosureN

    try self.w("const {s} = struct {{\n", .{struct_name});
    self.indent = 1;

    // Capture fields.
    for (clos.capture_names, 0..) |cname, i| {
        const cty = clos.capture_types[i];
        const tn = try types.zigTypeName(self.arena, cty);
        try self.writeIndent();
        // Un `nonlocal` se captura por puntero: asignarlo tiene que verse desde
        // la función de fuera.
        if (stmts.capturedByRef(clos, cname)) {
            try self.w("{s}: *{s},\n", .{ try self.fieldIdent(cname), tn });
        } else {
            try self.w("{s}: {s},\n", .{ try self.fieldIdent(cname), tn });
        }
    }
    // Its defaults, evaluated when the `def` runs, kept in it (as a
    // lambda's: `lambda.keepsDefault`).
    for (fd.params, 0..) |prm, i| if (@import("lambda.zig").keepsDefault(node, i)) {
        try self.writeIndent();
        try self.w("__dflt{d}: {s},\n", .{ i, try types.zigTypeName(self.arena, try @import("lambda.zig").dfltType(self, prm)) });
    };
    // Its attributes (`f.x = v`), when it gets any: one dict per object.
    if (@import("fattrs.zig").closureHasDict(self, clos)) {
        try self.writeIndent();
        try self.ws("__zy_attrs: *__ZyFattrs,\n");
    }
    try self.writeIndent();
    try self.ws("const Self = @This();\n");
    // Printed as Python prints a function (`<function outer.<locals>.f at
    // 0x...>`; the `__qualname__` the program set, if it set one).
    {
        const qual = self.m.fn_qualnames.get(@import("../mono/mod.zig").Monomorphizer.nodeKey(node)) orelse ast.displayName(fd.name);
        const has_dict = @import("fattrs.zig").closureHasDict(self, clos);
        try self.writeIndent();
        try self.ws("pub fn __zy_str_m(self: Self) []const u8 { ");
        if (has_dict) try self.w("if (__zy_fn_repr_set(self.__zy_attrs, {d})) |r| return r; ", .{0x800 + clos.closure_id}) else try self.ws("_ = self; ");
        try self.w("return \"<function {s} at 0x7f5a{x:0>8}>\"; }}\n", .{ qual, 0x1000 + (0x800 + clos.closure_id) * 0x60 });
        try self.writeIndent();
        try self.ws("pub fn __zy_repr_m(self: Self) []const u8 { return self.__zy_str_m(); }\n");
        // Its attributes (its dict, if it has one) and specials, by name
        // (runtime `__zy_is_fn`).
        try self.writeIndent();
        if (has_dict) try self.ws("pub fn __zy_fn_attrs(self: Self) ?*__ZyFattrs { return self.__zy_attrs; }\n") else try self.ws("pub fn __zy_fn_attrs(self: Self) ?*__ZyFattrs { _ = self; return null; }\n");
        const name = ast.displayName(@import("../mono/types_resolve/expr_names_members.zig").closureName(node));
        const module = self.m.fn_modules.get(@import("../mono/mod.zig").Monomorphizer.nodeKey(node)) orelse "__main__";
        try self.writeIndent();
        try self.ws("pub fn __zy_fn_specials(self: Self) __ZyFnSpecials { _ = self; return .{ .name = ");
        try self.emitStringLiteral(name);
        try self.ws(", .qualname = ");
        try self.emitStringLiteral(qual);
        try self.ws(", .doc = ");
        if (@import("../mono/types_resolve/expr_names_members.zig").closureDoc(node)) |d| try self.emitStringLiteral(d) else try self.ws("null");
        try self.ws(", .module = ");
        try self.emitStringLiteral(module);
        try self.ws(", .code = ");
        if (node.kind == .function_def) try @import("fattrs.zig").emitCodeInfoFreevars(self, node, clos.capture_names) else try self.ws("null");
        try self.ws(" }; }\n");
        try self.writeIndent();
        if (clos.capture_names.len == 0) {
            try self.ws("pub fn __zy_fn_closure(self: Self) ZyAny { _ = self; return ZyAny.fromNone(); }\n");
        } else {
            try self.ws("pub fn __zy_fn_closure(self: Self) ZyAny { var t = ZyList(ZyAny).init(); t.is_tuple = true; ");
            for (clos.capture_names) |cname| {
                const fid = try self.fieldIdent(cname);
                if (stmts.capturedByRef(clos, cname)) {
                    try self.w("t.append(__zy_cell_ref(self.{s})); ", .{fid});
                } else {
                    try self.w("t.append(__zy_cell_val(self.{s})); ", .{fid});
                }
            }
            try self.ws("return .{ .tuple = __zy_box_handle(t) }; }\n");
        }
    }

    // Dead top-level uncalled closure: keep struct metadata/captures for
    // construction and introspection, emit an unreachable call stub, and skip
    // emitting its body.
    if (self.m.pruned_closures.contains(clos.closure_id)) {
        try self.writeIndent();
        try self.ws("pub const __zy_function = true;\n");
        try self.writeIndent();
        try self.ws("pub const __zy_dyncall = struct { fn f(_: *anyopaque, _: []const u8, _: ZyAny, _: ZyAny) __zy_RErr!ZyAny { unreachable; } }.f;\n");
        self.indent = 0;
        try self.ws("};\n\n");
        return;
    }

    // Called through a value of no fixed type (a list of callbacks holding
    // closures and objects): its arguments bound to its parameters by
    // CPython's rule (runtime/33's `__zy_bind_rt`: keywords, defaults,
    // *args, **kw, CPython's TypeError), each converted to the parameter's.
    const ret_ty = clos.ret orelse try self.store.mkVoid();
    // (What it raises goes to whoever called it by value: its `call_try`.)
    const has_try = @import("exceptions.zig").lambdaHasTry(self, clos);
    const dyn_cm = if (has_try) "call_try" else "call";
    {
        const program = @import("mod/program.zig");
        // (A function: found in a class, it binds to the object.)
        try self.writeIndent();
        try self.ws("pub const __zy_function = true;\n");
        try self.writeIndent();
        try self.w("pub const __zy_sig = {s};\n", .{try program.rtSigLiteral(self, ast.displayName(fd.name), fd.params, node)});
        try self.writeIndent();
        try self.ws("pub const __zy_dyncall = struct { fn f(p: *anyopaque, _: []const u8, args: ZyAny, kw: ZyAny) __zy_RErr!ZyAny { const s: *Self = @ptrCast(@alignCast(p)); var __sb: [16]?ZyAny = undefined; const b = switch (__zy_bind_rt_buf(&__zy_sig, args.iterSlice(), kw, &__sb)) { .ok => |x| x, .err => |m| return __zy_raise(__ZY_TYPE_ERROR, m) }; _ = &b; ");
        const void_ret = ret_ty.kind == .void or ret_ty.kind == .none;
        try self.w("{s}{s}(", .{ if (void_ret) "_ = try __zy_eu(s." else "return ZyAny.from(try __zy_eu(s.", dyn_cm });
        for (fd.params, 0..) |prm, i| {
            const pty = if (i < clos.params.len) clos.params[i] else try self.store.mkUnknown();
            const tn = if (pty.kind == .unknown) "ZyAny" else try types.zigTypeName(self.arena, pty);
            if (i > 0) try self.ws(", ");
            if (@import("lambda.zig").keepsDefault(node, i)) {
                try self.w("if (b[{d}]) |__ba| __zy_conv_as({s}, __ba) else __zy_conv_as({s}, s.__dflt{d})", .{ i, tn, tn, i });
            } else if (prm.default) |df| {
                if (program.literalAny(self, df)) |v| {
                    try self.w("__zy_conv_as({s}, b[{d}] orelse {s})", .{ tn, i, v });
                } else try self.w("__zy_conv_as({s}, b[{d}].?)", .{ tn, i });
            } else try self.w("__zy_conv_as({s}, b[{d}].?)", .{ tn, i });
        }
        try self.ws(if (void_ret) ")); return ZyAny.fromNone(); } }.f;\n" else "))); } }.f;\n");
        // Zero-allocation stack-slice positional fast path for plain positional closures.
        var fast_ok = true;
        var min_req: usize = 0;
        for (fd.params, 0..) |prm, i| {
            if (prm.is_vararg or prm.is_kwarg or prm.kw_only) {
                fast_ok = false;
                break;
            }
            if (prm.default == null) {
                min_req = i + 1;
            } else {
                const has_dv = @import("lambda.zig").keepsDefault(node, i) or program.literalAny(self, prm.default.?) != null;
                if (!has_dv) {
                    fast_ok = false;
                    break;
                }
            }
        }
        if (fast_ok) {
            try self.writeIndent();
            try self.w("pub const __zy_dyncall_fast = struct {{ fn f(p: *anyopaque, av: []const ZyAny) __zy_RErr!ZyAny {{ if (av.len < {d} or av.len > {d}) {{ @branchHint(.cold); return __zy_dyncall(p, \"__call__\", ZyAny.from(ZyList(ZyAny).fromSlice(av)), ZyAny.fromNone()); }} const s: *Self = @ptrCast(@alignCast(p)); _ = &s; _ = &av; ", .{ min_req, fd.params.len });
            try self.w("{s}{s}(", .{ if (void_ret) "_ = try __zy_eu(s." else "return ZyAny.from(try __zy_eu(s.", dyn_cm });
            for (fd.params, 0..) |prm, i| {
                const pty = if (i < clos.params.len) clos.params[i] else try self.store.mkUnknown();
                const tn = if (pty.kind == .unknown) "ZyAny" else try types.zigTypeName(self.arena, pty);
                if (i > 0) try self.ws(", ");
                if (i < min_req) {
                    try self.w("__zy_conv_as({s}, av[{d}])", .{ tn, i });
                } else if (@import("lambda.zig").keepsDefault(node, i)) {
                    try self.w("if (av.len > {d}) __zy_conv_as({s}, av[{d}]) else __zy_conv_as({s}, s.__dflt{d})", .{ i, tn, i, tn, i });
                } else {
                    const dv = program.literalAny(self, prm.default.?).?;
                    try self.w("__zy_conv_as({s}, if (av.len > {d}) av[{d}] else {s})", .{ tn, i, i, dv });
                }
            }
            try self.ws(if (void_ret) ")); return ZyAny.fromNone(); } }.f;\n" else "))); } }.f;\n");
        }
    }

    // One method per specialization (`__s<k>`) and `call` choosing by the
    // arguments' types; never called with known types: `call` itself.
    const specs = try self.m.closureSpecsOf(clos.closure_id);
    if (specs.len == 0) {
        try emitDefMethod(self, clos, fd, clos.params, ret_ty, fd.body, "call", false);
        if (has_try) try emitDefMethod(self, clos, fd, clos.params, ret_ty, fd.body, "call_try", true);
    } else {
        for (specs) |cs| {
            const mname = try std.fmt.allocPrint(self.arena, "__zcs{d}", .{cs.index});
            try emitDefMethod(self, clos, fd, cs.params, cs.ret, cs.body, mname, false);
            if (has_try) try emitDefMethod(self, clos, fd, cs.params, cs.ret, cs.body, try std.fmt.allocPrint(self.arena, "{s}_try", .{mname}), true);
        }
        try self.writeIndent();
        try @import("lambda.zig").emitDispatcher(self, fd.params.len, specs, "call", "");
        try self.ws("\n");
        if (has_try) {
            try self.writeIndent();
            try @import("lambda.zig").emitDispatcher(self, fd.params.len, specs, "call_try", "_try");
            try self.ws("\n");
        }
    }
    self.indent = 0;
    try self.ws("};\n\n");
}

/// One method of a nested function's struct: its body for the parameter
/// types `ptypes`, returning `ret` (`raises`: what it raises goes up).
fn emitDefMethod(self: *Codegen, clos: *Type, fd: ast.FunctionDef, ptypes: []*Type, ret_ty0: *Type, body: []*Node, name: []const u8, raises: bool) CodegenError!void {
    const ret_ty = if (ret_ty0.kind == .unknown) try self.store.mkVoid() else ret_ty0;
    const ret_tn = try self.retTypeName(ret_ty);
    try self.writeIndent();
    // The struct as `__zc`, not `self`: a Python name of the body may be
    // `self` (a nested def that rebinds it).
    try self.w("fn {s}(__zc: Self", .{name});
    // A parameter the body assigns again is received as `<name>__arg` and
    // copied into a variable of its name (Zig parameters are constant).
    for (fd.params, 0..) |p, i| {
        const pty = if (i < ptypes.len) ptypes[i] else try self.store.mkUnknown();
        const tn = try types.zigTypeName(self.arena, pty);
        if (Codegen.paramRebound(body, p.name)) {
            try self.w(", {s}__arg: {s}", .{ p.name, tn });
        } else try self.w(", {s}: {s}", .{ try self.sanitizeIdent(p.name), tn });
    }
    try self.w(") {s}{s} {{\n", .{ if (raises) "__zy_RErr!" else "", ret_tn });

    // Body. Rewrite capture reads to `self.<cap>` and bind params in scope.
    var caps = std.StringHashMap(void).init(self.arena);
    for (clos.capture_names) |cn| try caps.put(cn, {});
    var ptr_caps = std.StringHashMap(void).init(self.arena);
    for (clos.capture_by_ref) |cn| try ptr_caps.put(cn, {});

    // `call` returns a plain value: what its body raises is handled there
    // (the enclosing function's error union is not its own); `call_try`
    // lets it go up to a direct caller under a `try`.
    const saved_can_raise = self.cur_can_raise;
    const saved_fatal = self.raise_fatal;
    const saved_try_label = self.cur_try_label;
    const saved_live = self.cur_exc_live;
    self.cur_can_raise = raises;
    self.raise_fatal = !raises;
    self.cur_try_label = null;
    // (A body with handlers of its own: what the built-in operations under
    // its `try` raise is caught there, whatever the function around.)
    if (raises or @import("exceptions.zig").bodyHasHandlers(body)) self.cur_exc_live = true;
    defer {
        self.cur_can_raise = saved_can_raise;
        self.raise_fatal = saved_fatal;
        self.cur_try_label = saved_try_label;
        self.cur_exc_live = saved_live;
    }
    const saved_recv = self.capture_recv;
    self.capture_recv = "__zc";
    defer self.capture_recv = saved_recv;
    const saved_captures = self.cur_captures;
    const saved_ret = self.cur_ret_type;
    const saved_ptr_caps = self.cur_ptr_captures;
    self.cur_captures = &caps;
    self.cur_ptr_captures = &ptr_caps;
    self.cur_ret_type = ret_ty;
    // Its own cells, as a function's (`emitInstance`) or a method's: those of
    // the function emitted before it (a sibling's `nonlocal x`) say nothing
    // of this one's `x`.
    const saved_cells = self.addr_taken;
    self.addr_taken = std.StringHashMap(void).init(self.arena);
    defer {
        self.cur_captures = saved_captures;
        self.cur_ptr_captures = saved_ptr_caps;
        self.cur_ret_type = saved_ret;
        self.addr_taken = saved_cells;
    }

    self.indent = 2;
    var body_scope = Scope.init(self.arena);
    // Captures are visible as self.<name>; register their types so the body's
    // expressions type-resolve.
    for (clos.capture_names, 0..) |cn, i| try body_scope.put(cn, clos.capture_types[i]);
    for (fd.params, 0..) |p, i| {
        const pty = if (i < ptypes.len) ptypes[i] else try self.store.mkUnknown();
        const vt = if (Codegen.paramRebound(body, p.name)) self.m.paramVarType(body, p.name, pty) orelse pty else pty;
        try body_scope.put(p.name, vt);
    }
    // Its own name, in its body, is the function itself (a recursive call).
    const binds_self = !caps.contains(fd.name) and !body_scope.has(fd.name) and !Codegen.paramRebound(body, fd.name) and self.blockUsesName(body, fd.name);
    // (Its captures may go unread: a name only declared `nonlocal`.)
    try self.writeIndent();
    try self.ws("_ = &__zc;\n");
    for (fd.params, 0..) |p, i| if (Codegen.paramRebound(body, p.name)) {
        const pty = if (i < ptypes.len) ptypes[i] else try self.store.mkUnknown();
        // Bound again with another type: the variable's (mono's
        // paramVarType), the argument converted to it.
        if (self.m.paramVarType(body, p.name, pty)) |vt| {
            const vtn = try self.declTypeName(vt, null);
            if (try @import("mod/functions.zig").paramCell(self, body, p.name, vtn, p.name)) continue;
            try self.writeIndent();
            try self.w("var {s}: {s} = __zy_conv_as({s}, {s}__arg);\n", .{ try self.sanitizeIdent(p.name), vtn, vtn, p.name });
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{try self.sanitizeIdent(p.name)});
            continue;
        }
        const tn = try types.zigTypeName(self.arena, pty);
        if (try @import("mod/functions.zig").paramCell(self, body, p.name, tn, p.name)) continue;
        try self.writeIndent();
        if (std.mem.eql(u8, tn, "anytype")) {
            try self.w("var {s} = {s}__arg;\n", .{ try self.sanitizeIdent(p.name), p.name });
        } else try self.w("var {s}: {s} = {s}__arg;\n", .{ try self.sanitizeIdent(p.name), tn, p.name });
        try self.writeIndent();
        try self.w("_ = &{s};\n", .{try self.sanitizeIdent(p.name)});
    };
    // (Every parameter, as a function's: one read only on a side the types
    // decide is not emitted, `b` of `0 if b is None else b` with `b` None.)
    for (fd.params) |p| {
        if (Codegen.paramRebound(body, p.name)) continue;
        try self.writeIndent();
        try self.w("_ = &{s};\n", .{try self.sanitizeIdent(p.name)});
    }
    // Its own name, in its body, is the function itself (a recursive call):
    // this very struct, whose captures are the ones it was made with.
    if (binds_self) {
        try self.writeIndent();
        try self.w("const {s} = __zc;\n", .{try self.sanitizeIdent(fd.name)});
        // (Read maybe only through `locals()`/`eval`, which count as reading
        // every name.)
        try self.writeIndent();
        try self.w("_ = &{s};\n", .{try self.sanitizeIdent(fd.name)});
        try body_scope.put(fd.name, clos);
    }
    if (!raises) try stmts.markLateBound(self, body);
    // (A function's body, wherever it is written: its names are its own.)
    const saved_in_module = self.in_module_code;
    self.in_module_code = false;
    defer self.in_module_code = saved_in_module;
    try stmts.emitBlock(self, body, &body_scope);
    try self.emitFallOffGuard(body, ret_ty);

    self.indent = 1;
    try self.writeIndent();
    try self.ws("}\n");
}

/// Emit closed-set tagged unions (`__ZyClosU<id> = union(enum) { ... }`) for
/// heterogeneous closures unified by the monomorphizer. Must run AFTER both
/// `emitClosureStructs` and `dflt_decls` (lambdas) have been emitted so we
/// know every concrete `__ZyClosure<id>` struct present in the module.
pub fn emitClosureUnions(self: *Codegen) CodegenError!void {
    var unions = std.ArrayList(*Type).empty;
    var seen = std.AutoHashMapUnmanaged(usize, void).empty;
    for (self.store.types.items) |t| {
        if (t.kind != .closure_union or t.union_id == 0) continue;
        if (seen.contains(t.union_id)) continue;
        try seen.put(self.arena, t.union_id, {});
        try unions.append(self.arena, t);
    }
    if (unions.items.len == 0) return;
    std.mem.sort(*Type, unions.items, {}, struct {
        fn lt(_: void, a: *Type, b: *Type) bool {
            return a.union_id < b.union_id;
        }
    }.lt);
    const exc = @import("exceptions.zig");
    for (unions.items) |ut| {
        var members = std.ArrayList(*Type).empty;
        for (ut.union_members) |m| {
            const cname = try types.zigTypeName(self.arena, m);
            if (self.emitted_closure_ids.contains(m.closure_id) or self.lambda_decls.contains(cname)) {
                try members.append(self.arena, m);
            }
        }
        try self.w("const __ZyClosU{d} = union(enum) {{\n", .{ut.union_id});
        try self.ws("    pub const __zy_closure_union = true;\n");
        try self.ws("    pub const __zy_function = true;\n");
        try self.ws("    const Self = @This();\n");
        if (members.items.len == 0) {
            try self.ws("    _empty: void,\n");
            try self.ws("    pub inline fn callTuple(self: Self, comptime R: type, args: anytype) R { _ = self; _ = args; return @as(R, undefined); }\n");
            try self.ws("    pub inline fn callTupleTry(self: Self, comptime R: type, args: anytype) __zy_RErr!R { _ = self; _ = args; return @as(R, undefined); }\n");
            try self.ws("};\n\n");
            continue;
        }
        for (members.items) |m| {
            try self.w("    c{d}: __ZyClosure{d},\n", .{ m.closure_id, m.closure_id });
        }
        var has_live_member = false;
        for (members.items) |m| {
            if (m.lambda_node != null and !self.m.pruned_closures.contains(m.closure_id)) {
                has_live_member = true;
                break;
            }
        }
        // callTuple / callTupleTry: zero-allocation inline switch dispatch over all variants.
        for ([_]bool{ false, true }) |raises| {
            const fn_name = if (raises) "callTupleTry" else "callTuple";
            const ret_pfx = if (raises) "__zy_RErr!" else "";
            try self.w("    pub inline fn {s}(self: Self, comptime R: type, args: anytype) {s}R {{\n", .{ fn_name, ret_pfx });
            if (has_live_member) {
                try self.ws("        const __na = @typeInfo(@TypeOf(args)).@\"struct\".fields.len;\n");
            } else {
                try self.ws("        _ = args;\n");
            }
            try self.ws("        return switch (self) {\n");
            for (members.items) |m| {
                const ln = m.lambda_node orelse continue;
                const node: *Node = @ptrCast(@alignCast(ln));
                const ps: []const ast.Param = switch (node.kind) {
                    .lambda_expr => node.data.lambda_expr.params,
                    .function_def => node.data.function_def.params,
                    else => &.{},
                };
                var min_req: usize = 0;
                for (ps, 0..) |p, pi| if (p.default == null) {
                    min_req = pi + 1;
                };
                const specs = try self.m.closureSpecsOf(m.closure_id);
                const use_try = raises and exc.lambdaHasTry(self, m);
                if (self.m.pruned_closures.contains(m.closure_id)) {
                    try self.w("            .c{d} => unreachable,\n", .{m.closure_id});
                    continue;
                }
                const has_var = for (ps) |p| {
                    if (p.is_vararg or p.is_kwarg or p.kw_only) break true;
                } else false;
                if (has_var) {
                    try self.w("            .c{d} => |__v| blk: {{\n", .{m.closure_id});
                    try self.ws("                var __av: [__na]ZyAny = undefined;\n");
                    try self.ws("                inline for (0..__na) |__i| __av[__i] = ZyAny.from(args[__i]);\n");
                    try self.ws("                var __cp = __v;\n");
                    if (raises) {
                        try self.ws("                const __r = try @TypeOf(__v).__zy_dyncall(@ptrCast(&__cp), \"__call__\", ZyAny.from(ZyList(ZyAny).fromSlice(&__av)), ZyAny.fromNone());\n");
                    } else {
                        try self.ws("                const __r = @TypeOf(__v).__zy_dyncall(@ptrCast(&__cp), \"__call__\", ZyAny.from(ZyList(ZyAny).fromSlice(&__av)), ZyAny.fromNone()) catch __zy_unhandled();\n");
                    }
                    try self.ws("                if (comptime R == void) break :blk {} else break :blk __zy_conv_as(R, __r);\n");
                    try self.ws("            },\n");
                    continue;
                }
                try self.w("            .c{d} => |__v| blk: {{\n", .{m.closure_id});
                try self.ws("                _ = &__v;\n");
                try self.w("                if (comptime __na < {d} or __na > {d}) {{\n", .{ min_req, ps.len });
                if (raises) {
                    try self.ws("                    return __zy_raise(__ZY_TYPE_ERROR, \"wrong number of arguments\");\n");
                } else {
                    try self.ws("                    __zy_raise(__ZY_TYPE_ERROR, \"wrong number of arguments\") catch {}; __zy_unhandled();\n");
                }
                try self.ws("                } else {\n");
                // Lambdas with defaults and multiple specializations expose `.call` with `min_req`
                // params and `.__zcs<k>` with all `ps.len` params.
                const lam_dflt_specs = node.kind == .lambda_expr and specs.len > 0 and min_req < ps.len;
                if (lam_dflt_specs) {
                    try self.w("                    const __r = if (comptime __na == {d}) {s}__v.{s}(", .{ min_req, if (use_try) "try " else "", if (use_try) "call_try" else "call" });
                    for (0..min_req) |pi| {
                        if (pi > 0) try self.ws(", ");
                        try self.w("args[{d}]", .{pi});
                    }
                    try self.w(") else {s}__v.__zcs{d}{s}(", .{ if (use_try) "try " else "", specs[0].index, if (use_try) "_try" else "" });
                    for (0..ps.len) |pi| {
                        if (pi > 0) try self.ws(", ");
                        const pty = if (pi < specs[0].params.len) specs[0].params[pi] else try self.store.mkUnknown();
                        const tn = if (pty.kind == .unknown) "anytype" else try types.zigTypeName(self.arena, pty);
                        const conv = !std.mem.eql(u8, tn, "anytype");
                        if (conv) try self.w("__zy_conv_as({s}, ", .{tn});
                        if (pi < min_req) {
                            try self.w("args[{d}]", .{pi});
                        } else {
                            try self.w("(if (comptime __na > {d}) args[{d}] else __v.__dflt{d})", .{ pi, pi, pi });
                        }
                        if (conv) try self.ws(")");
                    }
                    try self.ws(");\n");
                } else {
                    try self.w("                    const __r = {s}__v.{s}(", .{ if (use_try) "try " else "", if (use_try) "call_try" else "call" });
                    for (0..ps.len) |pi| {
                        if (pi > 0) try self.ws(", ");
                        const pty: ?*Type = if (specs.len == 0 and pi < m.params.len) m.params[pi] else null;
                        const tn: []const u8 = if (pty != null and pty.?.kind != .unknown) try types.zigTypeName(self.arena, pty.?) else "anytype";
                        const conv = !std.mem.eql(u8, tn, "anytype");
                        if (conv) try self.w("__zy_conv_as({s}, ", .{tn});
                        if (pi < min_req) {
                            try self.w("args[{d}]", .{pi});
                        } else {
                            try self.w("(if (comptime __na > {d}) args[{d}] else __v.__dflt{d})", .{ pi, pi, pi });
                        }
                        if (conv) try self.ws(")");
                    }
                    try self.ws(");\n");
                }
                try self.ws("                    if (comptime R == void) break :blk {} else break :blk __zy_conv_as(R, __r);\n");
                try self.ws("                }\n            },\n");
            }
            try self.ws("        };\n    }\n");
        }
        // Helpers for printing, introspection, and dynamic-call fallback if boxed to ZyAny.
        try self.ws("    pub fn __zy_str_m(self: Self) []const u8 {\n        return switch (self) {\n            inline else => |v| if (comptime @hasDecl(@TypeOf(v), \"__zy_str_m\")) v.__zy_str_m() else \"<function>\",\n        };\n    }\n");
        try self.ws("    pub fn __zy_repr_m(self: Self) []const u8 { return self.__zy_str_m(); }\n");
        try self.ws("    pub fn __zy_fn_attrs(self: Self) ?*__ZyFattrs {\n        return switch (self) {\n            inline else => |v| if (comptime @hasDecl(@TypeOf(v), \"__zy_fn_attrs\")) v.__zy_fn_attrs() else null,\n        };\n    }\n");
        try self.ws("    pub fn __zy_fn_specials(self: Self) __ZyFnSpecials {\n        return switch (self) {\n            inline else => |v| if (comptime @hasDecl(@TypeOf(v), \"__zy_fn_specials\")) v.__zy_fn_specials() else .{ .name = \"<lambda>\", .qualname = \"<lambda>\", .doc = null, .module = \"__main__\", .code = null },\n        };\n    }\n");
        try self.ws("    pub fn __zy_fn_closure(self: Self) ZyAny {\n        return switch (self) {\n            inline else => |v| if (comptime @hasDecl(@TypeOf(v), \"__zy_fn_closure\")) v.__zy_fn_closure() else ZyAny.fromNone(),\n        };\n    }\n");
        try self.ws("    pub const __zy_dyncall = struct { fn f(p: *anyopaque, nm: []const u8, args: ZyAny, kw: ZyAny) __zy_RErr!ZyAny { const u: *Self = @ptrCast(@alignCast(p)); return switch (u.*) { inline else => |*v| @TypeOf(v.*).__zy_dyncall(@ptrCast(@constCast(v)), nm, args, kw) }; } }.f;\n");
        try self.ws("    pub const __zy_dyncall_fast = struct { fn f(p: *anyopaque, av: []const ZyAny) __zy_RErr!ZyAny { const u: *Self = @ptrCast(@alignCast(p)); return switch (u.*) { inline else => |*v| if (comptime @hasDecl(@TypeOf(v.*), \"__zy_dyncall_fast\")) @TypeOf(v.*).__zy_dyncall_fast(@ptrCast(@constCast(v)), av) else @TypeOf(v.*).__zy_dyncall(@ptrCast(@constCast(v)), \"__call__\", ZyAny.from(ZyList(ZyAny).fromSlice(av)), ZyAny.fromNone()) }; } }.f;\n");
        try self.ws("};\n\n");
    }
}
