// Lambda / closure codegen. Extracted from codegen/mod.zig as part of the
// Fase 0 reorganization. Free functions over `*Codegen`; `emitExpr` in mod.zig
// delegates to `lambda.emitLambda`. Calls to methods that remain on the struct
// go through `self.` (e.g. `self.emitExpr`, `self.retTypeName`).
const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");

const Node = ast.Node;
const Type = types.Type;
const codegen = @import("mod.zig");
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Scope = @import("scope.zig").Scope;
const desugar = @import("../desugar.zig");
const exceptions = @import("exceptions.zig");

/// A lambda keeps its defaults when the parameters from the first with a
/// default on all have one (`lambda x, y=1, z=2`): the index of that first.
fn lambdaDfltStart(params: []const ast.Param) ?usize {
    var nreq: usize = 0;
    while (nreq < params.len and params[nreq].default == null and !params[nreq].is_vararg and !params[nreq].is_kwarg) nreq += 1;
    if (nreq == params.len) return null;
    for (params[nreq..]) |p| if (p.default == null or p.is_vararg or p.is_kwarg) return null;
    return nreq;
}

/// Does the closure made from `node` (a lambda or a nested `def`) keep the
/// default of its parameter `i` (its field `__dflt<i>`)? A default is
/// evaluated when the closure is made, as Python evaluates it when the
/// `def` (or `lambda`) runs, and every call that leaves the parameter out
/// reads it there.
pub fn keepsDefault(node: *const Node, i: usize) bool {
    switch (node.kind) {
        .lambda_expr => {
            const ps = node.data.lambda_expr.params;
            const start = lambdaDfltStart(ps) orelse return false;
            return i >= start and i < ps.len;
        },
        .function_def => {
            const ps = node.data.function_def.params;
            return i < ps.len and ps[i].default != null and !ps[i].is_vararg and !ps[i].is_kwarg;
        },
        else => return false,
    }
}

/// Does closure `ct` keep any default?
pub fn keepsAnyDefault(ct: *const Type) bool {
    const ln = ct.lambda_node orelse return false;
    const n: *const Node = @ptrCast(@alignCast(ln));
    const np = switch (n.kind) {
        .lambda_expr => n.data.lambda_expr.params.len,
        .function_def => n.data.function_def.params.len,
        else => 0,
    };
    for (0..np) |i| if (keepsDefault(n, i)) return true;
    return false;
}

/// The type a closure keeps the default of `p` as.
pub fn dfltType(self: *Codegen, p: ast.Param) CodegenError!*Type {
    const dt = self.typeOf(p.default.?) orelse return self.store.mkDynamic();
    return if (dt.kind == .unknown) self.store.mkDynamic() else dt;
}

pub fn emitLambda(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const lam = node.data.lambda_expr;
    const ty = self.typeOf(node) orelse return CodegenError.UnresolvedType;
    if (ty.kind != .closure) return CodegenError.UnresolvedType;

    // Collect captured free variables (in scope, not parameters, not the
    // lambda's own params).
    var caps = std.StringHashMap(void).init(self.arena);
    var param_set = std.StringHashMap(void).init(self.arena);
    for (lam.params) |p| try param_set.put(p.name, {});
    try collectFreeVars(self, lam.body, scope, &param_set, &caps);

    // Struct header with capture fields.
    // El struct se escribe aparte: si es el mismo para todas sus apariciones,
    // se declara una vez con el nombre de su tipo (`__ZyClosureN`), y así un
    // campo (el de un generador que guarda la lambda) puede nombrarlo.
    const saved_out = self.out;
    self.out = std.ArrayList(u8).empty;
    try self.ws("struct { ");
    var cap_names = std.ArrayList([]const u8).empty;
    // Las celdas de la función de fuera (ver stmt.markLateBound) se
    // capturan por puntero: la lambda ve el valor que tengan al llamarla.
    var ptr_caps = std.StringHashMap(void).init(self.arena);
    if (self.cur_ptr_captures) |pc| {
        var pit = pc.keyIterator();
        while (pit.next()) |k| try ptr_caps.put(k.*, {});
    }
    var dyn_caps = std.StringHashMap(void).init(self.arena);
    var gen_ptr_caps = std.StringHashMap(void).init(self.arena);
    var it = caps.iterator();
    while (it.next()) |e| {
        const cname = e.key_ptr.*;
        try cap_names.append(self.arena, cname);
        // A variable of no resolved type (a body emitted for any arguments)
        // is captured as a dynamic value.
        const cty0 = scope.lookup(cname) orelse (if (self.cur_gen_types) |gt| gt.get(cname) else null) orelse try self.store.mkUnknown();
        const cty = if (cty0.kind == .unknown) try self.store.mkDynamic() else cty0;
        if (cty0.kind == .unknown) try dyn_caps.put(cname, {});
        const tn = try types.zigTypeName(self.arena, cty);
        const outer_cell = if (self.cur_ptr_captures) |pc| pc.contains(cname) else false;
        // A variable of the generator the lambda is made in: its field, by
        // pointer (the state does not move): the lambda reads the value it
        // has when called, as Python's closures do.
        const gen_var = scope.lookup(cname) == null and (if (self.cur_gen_fields) |gf| gf.contains(cname) else false);
        if (gen_var and !desugar.isCopyCapture(node, cname)) {
            try ptr_caps.put(cname, {});
            try gen_ptr_caps.put(cname, {});
            try self.w("{s}: *{s}, ", .{ cname, tn });
        } else if (self.addr_taken.contains(cname) and !self.isCaptured(cname) and !desugar.isCopyCapture(node, cname)) {
            try ptr_caps.put(cname, {});
            try self.w("{s}: *{s}, ", .{ cname, tn });
        } else if (outer_cell and !desugar.isCopyCapture(node, cname)) {
            // A cell the enclosing closure holds by pointer: the same cell
            // (a lambda in a nested function sees the grandparent's later
            // assignments too).
            try ptr_caps.put(cname, {});
            try self.w("{s}: *{s}, ", .{ cname, tn });
        } else {
            _ = ptr_caps.remove(cname);
            try self.w("{s}: {s}, ", .{ cname, tn });
        }
    }
    // The parameters after the first ones without a default: their
    // defaults, evaluated when the lambda is made, kept in it.
    const has_dflt = lambdaDfltStart(lam.params) != null;
    const nreq = lambdaDfltStart(lam.params) orelse lam.params.len;
    if (has_dflt) for (lam.params[nreq..], nreq..) |p, i| {
        try self.w("__dflt{d}: {s}, ", .{ i, try types.zigTypeName(self.arena, try dfltType(self, p)) });
    };
    const has_dict = @import("fattrs.zig").closureHasDict(self, ty);
    if (has_dict) try self.ws("__zy_attrs: *__ZyFattrs, ");
    const saved_ptr_caps = self.cur_ptr_captures;
    self.cur_ptr_captures = &ptr_caps;
    defer self.cur_ptr_captures = saved_ptr_caps;
    // (A function: found in a class, it binds to the object.)
    try self.ws("const Self = @This(); pub const __zy_function = true; ");
    if (has_dict) try self.ws("pub fn __zy_fn_attrs(self: Self) ?*__ZyFattrs { return self.__zy_attrs; } ");
    if (cap_names.items.len == 0) {
        try self.ws("pub fn __zy_fn_closure(self: Self) ZyAny { _ = self; return ZyAny.fromNone(); } ");
    } else {
        try self.ws("pub fn __zy_fn_closure(self: Self) ZyAny { var t = ZyList(ZyAny).init(); t.is_tuple = true; ");
        for (cap_names.items) |cname| {
            if (ptr_caps.contains(cname)) {
                try self.w("t.append(__zy_cell_ref(self.{s})); ", .{cname});
            } else {
                try self.w("t.append(__zy_cell_val(self.{s})); ", .{cname});
            }
        }
        try self.ws("return .{ .tuple = __zy_box_handle(t) }; } ");
    }
    // Dead top-level uncalled lambda: emit unreachable call stub and skip body
    // (reusing the normal struct declaration and capture-init epilogue below).
    const is_pruned = self.m.pruned_closures.contains(ty.closure_id);
    if (is_pruned) {
        try self.ws("pub const __zy_dyncall = struct { fn f(_: *anyopaque, _: []const u8, _: ZyAny, _: ZyAny) __zy_RErr!ZyAny { unreachable; } }.f; ");
    } else {
        // Called through a value of no fixed type (a list of callables): its
        // arguments converted to the parameters' types.
        var plain = true;
        for (lam.params, 0..) |p, i| {
            if (p.is_vararg or p.is_kwarg) plain = false;
            _ = i;
        }
        if (plain) {
            // (What it raises goes to whoever called it by value: its
            // `call_try`.)
            const dyn_try = exceptions.lambdaHasTry(self, ty);
            const n = lam.params.len;
            const dspecs: []const @import("../mono.zig").ClosureSpec = if (has_dflt) try self.m.closureSpecsOf(ty.closure_id) else &.{};
            // The arguments by place or by keyword (`f(1, b=3)`, functools'
            // `user_function(*args, **kwds)`); with defaults its `call`
            // takes only the first ones, so a call that gives more runs the
            // first specialization, the defaults in the place of those it
            // leaves out.
            try self.w("pub const __zy_dyncall = struct {{ fn f(p: *anyopaque, _: []const u8, args: ZyAny, kw: ZyAny) __zy_RErr!ZyAny {{ const s: *Self = @ptrCast(@alignCast(p)); _ = &s; const xs = args.iterSlice(); if (__zy_dyn_nargs(xs, kw) > {d}) return __zy_raise(__ZY_TYPE_ERROR, \"<lambda>() takes {d} positional arguments\"); ", .{ n, n });
            for (lam.params, 0..) |prm, i| {
                if (has_dflt and i >= nreq) {
                    try self.w("const a{d} = __zy_dyn_arg(xs, kw, {d}, \"{s}\"); ", .{ i, i, prm.name });
                } else {
                    try self.w("const a{d} = __zy_dyn_arg(xs, kw, {d}, \"{s}\") orelse return __zy_raise(__ZY_TYPE_ERROR, \"<lambda>() missing required argument: '{s}'\"); ", .{ i, i, prm.name, prm.name });
                }
            }
            if (dspecs.len > 0) {
                try self.w("const r = {s}s.__zcs{d}{s}(", .{ if (dyn_try) "try " else "", dspecs[0].index, if (dyn_try) "_try" else "" });
            } else try self.w("const r = {s}s.{s}(", .{ if (dyn_try) "try " else "", if (dyn_try) "call_try" else "call" });
            for (lam.params, 0..) |_, i| {
                if (i > 0) try self.ws(", ");
                const pty: ?*Type = if (dspecs.len > 0) dspecs[0].params[i] else if (i < ty.params.len) ty.params[i] else null;
                const is_opt_dflt = has_dflt and i >= nreq;
                // A parameter of no known type (`anytype`): the value as is.
                if (pty == null or pty.?.kind == .unknown) {
                    if (is_opt_dflt) try self.w("(if (a{d}) |__ba| __ba else ZyAny.from(s.__dflt{d}))", .{ i, i }) else try self.w("a{d}", .{i});
                } else {
                    const tn = try types.zigTypeName(self.arena, pty.?);
                    if (std.mem.eql(u8, tn, "anytype")) {
                        if (is_opt_dflt) try self.w("(if (a{d}) |__ba| __ba else ZyAny.from(s.__dflt{d}))", .{ i, i }) else try self.w("a{d}", .{i});
                    } else if (is_opt_dflt) {
                        try self.w("(if (a{d}) |__ba| __zy_conv_as({s}, __ba) else __zy_conv_as({s}, s.__dflt{d}))", .{ i, tn, tn, i });
                    } else {
                        try self.w("__zy_conv_as({s}, a{d})", .{ tn, i });
                    }
                }
            }
            try self.ws("); if (comptime @TypeOf(r) == void) return ZyAny.fromNone(); return ZyAny.from(r); } }.f; ");
            // Zero-allocation positional fast path for plain positional lambdas.
            var fast_lam = true;
            for (lam.params) |prm| if (prm.kw_only) {
                fast_lam = false;
            };
            if (fast_lam) {
                const min_req = if (has_dflt) nreq else n;
                try self.w("pub const __zy_dyncall_fast = struct {{ fn f(p: *anyopaque, av: []const ZyAny) __zy_RErr!ZyAny {{ if (av.len < {d} or av.len > {d}) {{ @branchHint(.cold); return __zy_dyncall(p, \"__call__\", ZyAny.from(ZyList(ZyAny).fromSlice(av)), ZyAny.fromNone()); }} const s: *Self = @ptrCast(@alignCast(p)); _ = &s; _ = &av; ", .{ min_req, n });
                if (dspecs.len > 0) {
                    try self.w("const r = {s}s.__zcs{d}{s}(", .{ if (dyn_try) "try " else "", dspecs[0].index, if (dyn_try) "_try" else "" });
                } else try self.w("const r = {s}s.{s}(", .{ if (dyn_try) "try " else "", if (dyn_try) "call_try" else "call" });
                for (lam.params, 0..) |_, i| {
                    if (i > 0) try self.ws(", ");
                    const pty: ?*Type = if (dspecs.len > 0) dspecs[0].params[i] else if (i < ty.params.len) ty.params[i] else null;
                    const is_opt_dflt = has_dflt and i >= nreq;
                    if (pty == null or pty.?.kind == .unknown) {
                        if (is_opt_dflt) try self.w("(if (av.len > {d}) av[{d}] else ZyAny.from(s.__dflt{d}))", .{ i, i, i }) else try self.w("av[{d}]", .{i});
                    } else {
                        const tn = try types.zigTypeName(self.arena, pty.?);
                        if (std.mem.eql(u8, tn, "anytype")) {
                            if (is_opt_dflt) try self.w("(if (av.len > {d}) av[{d}] else ZyAny.from(s.__dflt{d}))", .{ i, i, i }) else try self.w("av[{d}]", .{i});
                        } else if (is_opt_dflt) {
                            try self.w("(if (av.len > {d}) __zy_conv_as({s}, av[{d}]) else __zy_conv_as({s}, s.__dflt{d}))", .{ i, tn, i, tn, i });
                        } else {
                            try self.w("__zy_conv_as({s}, av[{d}])", .{ tn, i });
                        }
                    }
                }
                try self.ws("); if (comptime @TypeOf(r) == void) return ZyAny.fromNone(); return ZyAny.from(r); } }.f; ");
            }
        } else if (starLambdaShape(lam.params)) |shape| {
            // `lambda a, *b, **k: ...` (any of them): called through a value
            // of no fixed type, its positional parameters by place or by
            // keyword (their defaults when absent), the rest of the
            // arguments as its tuple, the other keywords as its dict.
            const dyn_try = exceptions.lambdaHasTry(self, ty);
            const npos = shape.npos;
            const KT = "ZyDict([]const u8, ZyAny)";
            try self.ws("pub const __zy_dyncall = struct { fn f(p: *anyopaque, _: []const u8, args: ZyAny, kw: ZyAny) __zy_RErr!ZyAny { const s: *Self = @ptrCast(@alignCast(p)); _ = &s; _ = &kw; _ = &args; const xs = args.iterSlice(); _ = &xs; ");
            if (!shape.va) try self.w("if (xs.len > {d}) return __zy_raise(__ZY_TYPE_ERROR, \"<lambda>() takes {d} positional arguments\"); ", .{ npos, npos });
            for (lam.params[0..npos], 0..) |prm, k| {
                try self.w("const a{d} = __zy_dyn_arg(xs, kw, {d}, \"{s}\") orelse ", .{ k, k, prm.name });
                try self.w("return __zy_raise(__ZY_TYPE_ERROR, \"<lambda>() missing required argument: '{s}'\"); ", .{prm.name});
            }
            if (shape.va) try self.w("var l = ZyList(ZyAny).init(); if (xs.len > {d}) for (xs[{d}..]) |x| l.append(x); l.is_tuple = true; ", .{ npos, npos });
            // (The keywords that name no positional parameter; only allocate `kd` when `**kwargs` exists.)
            if (shape.kw) try self.w("var kd = {s}.init(); ", .{KT});
            try self.w("if (kw == .dict) for (kw.asDict().items.items) |e| if (e.used) {{ const kn = e.key.str; {s}", .{if (npos == 0 and !shape.kw) "_ = kn; " else ""});
            for (lam.params[0..npos]) |prm| try self.w("if (std.mem.eql(u8, kn, \"{s}\")) continue; ", .{prm.name});
            if (!shape.kw) {
                try self.ws("return __zy_raise(__ZY_TYPE_ERROR, \"<lambda>() got an unexpected keyword argument\"); }; ");
            } else try self.ws("kd.put(kn, e.value); }; ");
            try self.w("const r = {s}s.{s}(", .{ if (dyn_try) "try " else "", if (dyn_try) "call_try" else "call" });
            var first = true;
            for (0..npos) |k| {
                if (!first) try self.ws(", ");
                first = false;
                try self.w("a{d}", .{k});
            }
            if (shape.va) {
                if (!first) try self.ws(", ");
                first = false;
                try self.ws("l");
            }
            if (shape.kw) {
                if (!first) try self.ws(", ");
                try self.ws("kd");
            }
            try self.ws("); if (comptime @TypeOf(r) == void) return ZyAny.fromNone(); return ZyAny.from(r); } }.f; ");
        }
    }

    // Rewrite captured reads in the bodies.
    const saved = self.cur_captures;
    self.cur_captures = &caps;
    defer self.cur_captures = saved;
    const saved_recv = self.capture_recv;
    if (!is_pruned) {
        // El parámetro de un lambda se emite dentro de la función que lo contiene,
        // así que un nombre que ya exista fuera sombrearía: se le da otro y se deja
        // un alias mientras dure el cuerpo.
        const saved_alias = try self.snapshotAliases();
        defer self.restoreAliases(saved_alias);

        // Lo que lance el cuerpo no sale de `call` (no devuelve errores).
        const saved_fatal = self.raise_fatal;
        const saved_try_label = self.cur_try_label;
        const saved_can_raise = self.cur_can_raise;
        self.raise_fatal = true;
        self.cur_try_label = null;
        self.cur_can_raise = false;
        defer {
            self.raise_fatal = saved_fatal;
            self.cur_try_label = saved_try_label;
            self.cur_can_raise = saved_can_raise;
        }
        // call method.
        self.capture_recv = "__zl";
        defer self.capture_recv = saved_recv;
        const has_try = exceptions.lambdaHasTry(self, ty);
        const specs = try self.m.closureSpecsOf(ty.closure_id);
        if (specs.len == 0) {
            // Never called with known types: one method for whatever it gets.
            const ret0 = ty.ret orelse try self.store.mkUnknown();
            try emitLambdaMethod(self, lam, ty.params, ret0, lam.body, "call", false, cap_names.items.len, &dyn_caps, scope);
            if (has_try) try emitLambdaMethod(self, lam, ty.params, ret0, lam.body, "call_try", true, cap_names.items.len, &dyn_caps, scope);
        } else {
            // One method per specialization (`__s<k>`), and `call` choosing by
            // the arguments' types (the runtime's helpers call it too).
            for (specs) |cs| {
                const mname = try std.fmt.allocPrint(self.arena, "__zcs{d}", .{cs.index});
                try emitLambdaMethod(self, lam, cs.params, cs.ret, cs.body[0], mname, false, cap_names.items.len, &dyn_caps, scope);
                if (has_try) try emitLambdaMethod(self, lam, cs.params, cs.ret, cs.body[0], try std.fmt.allocPrint(self.arena, "{s}_try", .{mname}), true, cap_names.items.len, &dyn_caps, scope);
            }
            try emitDispatcherReq(self, lam.params.len, nreq, specs, "call", "");
            if (has_try) try emitDispatcherReq(self, lam.params.len, nreq, specs, "call_try", "_try");
        }
    }
    try self.ws("}");
    const text = self.out.items;
    self.out = saved_out;
    // Another text for the same type (a body emitted for a `try` too):
    // a declaration of its own, by a name of its own (one written inline
    // would declare `Self` inside a struct that has one).
    var name = try types.zigTypeName(self.arena, ty);
    var variant: usize = 0;
    while (self.lambda_decls.get(name)) |prev| {
        if (std.mem.eql(u8, prev, text)) break;
        variant += 1;
        name = try std.fmt.allocPrint(self.arena, "{s}__v{d}", .{ try types.zigTypeName(self.arena, ty), variant });
    } else {
        try self.lambda_decls.put(self.arena, name, text);
        try self.dflt_decls.print(self.arena, "const {s} = {s};\n", .{ name, text });
    }

    // Struct literal initializing the captures from the enclosing scope.
    // Captures are emitted as plain reads (cur_captures is restored above by
    // defer only at function end, so disable it explicitly here).
    self.cur_captures = null;
    self.cur_ptr_captures = saved_ptr_caps;
    try self.w("{s}{{ ", .{name});
    for (cap_names.items, 0..) |cname, i| {
        if (i > 0) try self.ws(", ");
        // Por copia (`lambda i=i:`) de una celda: su valor de ahora.
        const outer_cell = if (saved_ptr_caps) |pc| pc.contains(cname) else false;
        const deref = (self.addr_taken.contains(cname) or outer_cell) and desugar.isCopyCapture(node, cname);
        // Inside another closure, its captures are its fields.
        const outer_cap = if (saved) |oc| oc.contains(cname) else false;
        if (gen_ptr_caps.contains(cname)) {
            try self.w(".{s} = &{s}.{s}", .{ try self.fieldIdent(cname), saved_recv, try self.sanitizeIdent(cname) });
        } else if (outer_cap) {
            try self.w(".{s} = {s}.{s}{s}", .{ try self.fieldIdent(cname), saved_recv, try self.sanitizeIdent(cname), if (deref) ".*" else "" });
        } else if (dyn_caps.contains(cname)) {
            try self.w(".{s} = ZyAny.from({s})", .{ try self.fieldIdent(cname), try self.sanitizeIdent(cname) });
        } else try self.w(".{s} = {s}{s}", .{ try self.fieldIdent(cname), try self.sanitizeIdent(cname), if (deref) ".*" else "" });
    }
    // The defaults are computed where the lambda is made: with that scope's
    // captures (a generator's state, `self.<name>`) and their receiver.
    self.cur_captures = saved;
    self.capture_recv = saved_recv;
    if (has_dflt) for (lam.params[nreq..], nreq..) |p, i| {
        if (i > nreq or cap_names.items.len > 0) try self.ws(", ");
        try self.w(".__dflt{d} = ", .{i});
        try self.emitCoerced(p.default.?, try dfltType(self, p), scope);
    };
    if (has_dict) {
        if (cap_names.items.len > 0 or has_dflt) try self.ws(", ");
        try self.ws(".__zy_attrs = __zy_fattrs_new()");
    }
    try self.ws(" }");
}

/// Walk a lambda body collecting identifiers that are captured: present in
/// the enclosing scope and not shadowed by the lambda's parameters.
/// Does `nm`, where `scope` is, name a variable of the module that lives as
/// a global of Zig (`program.zig`, `global_names`)? A function made by the
/// module's code (a lambda, a `def` in a loop of it) reads it when it runs,
/// as a function of the module does: it is not a capture.
fn isModuleGlobal(self: *Codegen, scope: *Scope, nm: []const u8) bool {
    const ms = self.module_scope orelse return false;
    var s: ?*Scope = scope;
    while (s) |sc| : (s = sc.parent) {
        if (sc.vars.contains(nm)) return sc == ms;
    }
    return false;
}

pub fn collectFreeVars(self: *Codegen, node: *Node, scope: *Scope, params: *std.StringHashMap(void), out: *std.StringHashMap(void)) CodegenError!void {
    switch (node.kind) {
        .identifier => {
            const nm = node.data.identifier.name;
            if (params.contains(nm)) return;
            if (scope.lookup(nm) != null and !isModuleGlobal(self, scope, nm)) try out.put(nm, {});
            // A variable of the generator the lambda is made in (a field of
            // its state, `self.<name>`, not in the scope).
            if (scope.lookup(nm) == null) if (self.cur_gen_fields) |gf| if (gf.contains(nm)) try out.put(nm, {});
        },
        .binary_op => {
            try collectFreeVars(self, node.data.binary_op.left, scope, params, out);
            try collectFreeVars(self, node.data.binary_op.right, scope, params, out);
        },
        .unary_op => try collectFreeVars(self, node.data.unary_op.operand, scope, params, out),
        .call => {
            try collectFreeVars(self, node.data.call.callee, scope, params, out);
            for (node.data.call.args) |a| try collectFreeVars(self, a, scope, params, out);
            for (node.data.call.kwargs) |kw| try collectFreeVars(self, kw.value, scope, params, out);
            if (node.data.call.star_args) |x| try collectFreeVars(self, x, scope, params, out);
            if (node.data.call.star_kwargs) |x| try collectFreeVars(self, x, scope, params, out);
        },
        .index => {
            try collectFreeVars(self, node.data.index.target, scope, params, out);
            try collectFreeVars(self, node.data.index.index, scope, params, out);
        },
        .member => try collectFreeVars(self, node.data.member.target, scope, params, out),
        .list => for (node.data.list.elements) |e| try collectFreeVars(self, e, scope, params, out),
        .tuple => for (node.data.tuple.elements) |e| try collectFreeVars(self, e, scope, params, out),
        .lambda_expr => {
            // Nested lambda: its own params shadow; merge param sets.
            var inner = std.StringHashMap(void).init(self.arena);
            var pit = params.iterator();
            while (pit.next()) |e| try inner.put(e.key_ptr.*, {});
            for (node.data.lambda_expr.params) |p| try inner.put(p.name, {});
            try collectFreeVars(self, node.data.lambda_expr.body, scope, &inner, out);
        },
        // Everything else (keyword arguments, dicts, f-strings,
        // comprehensions, conditional expressions...): its children.
        else => {
            const Ctx = struct { cg: *Codegen, scope: *Scope, params: *std.StringHashMap(void), out: *std.StringHashMap(void) };
            const visit = struct {
                fn f(c: Ctx, x: *Node) void {
                    collectFreeVars(c.cg, x, c.scope, c.params, c.out) catch {};
                }
            }.f;
            ast.forEachChild(node, Ctx{ .cg = self, .scope = scope, .params = params, .out = out }, visit);
        },
    }
}

/// One method of a lambda's struct: `name(__zl, params) ret { return body; }`
/// for the parameter types `ptypes`.
fn emitLambdaMethod(
    self: *Codegen,
    lam: ast.Lambda,
    ptypes: []*Type,
    ret: *Type,
    body: *Node,
    name: []const u8,
    raises: bool,
    ncaps: usize,
    dyn_caps: *std.StringHashMap(void),
    scope: *Scope,
) CodegenError!void {
    // Inside the body, what it raises goes up (`call_try`) or stops there.
    const s_fatal = self.raise_fatal;
    const s_can = self.cur_can_raise;
    const s_live = self.cur_exc_live;
    if (raises) {
        self.raise_fatal = false;
        self.cur_can_raise = true;
        self.cur_exc_live = true;
    }
    defer {
        self.raise_fatal = s_fatal;
        self.cur_can_raise = s_can;
        self.cur_exc_live = s_live;
    }
    const saved_alias = try self.snapshotAliases();
    defer self.restoreAliases(saved_alias);
    // Its captures are its fields, named as in Python: a name the enclosing
    // code renamed (a parameter of an outer lambda, `mw__v2`) is not theirs.
    if (self.cur_captures) |cc| {
        var ci = cc.keyIterator();
        while (ci.next()) |k| _ = self.name_alias.remove(k.*);
    }
    try self.w("fn {s}(__zl: Self", .{name});
    for (lam.params, 0..) |p, i| {
        const pty = if (i < ptypes.len) ptypes[i] else try self.store.mkUnknown();
        const tn = try types.zigTypeName(self.arena, pty);
        const pn = if (scope.has(p.name)) blk: {
            const fresh = try self.freshName(p.name);
            try self.name_alias.put(p.name, fresh);
            break :blk fresh;
        } else try self.sanitizeIdent(p.name);
        try self.w(", {s}: {s}", .{ pn, tn });
    }
    // Body scope: enclosing scope plus parameters.
    var body_scope = Scope.initChild(self.arena, scope);
    var dit = dyn_caps.keyIterator();
    while (dit.next()) |k| try body_scope.put(k.*, try self.store.mkDynamic());
    for (lam.params, 0..) |p, i| {
        const pty = if (i < ptypes.len) ptypes[i] else try self.store.mkUnknown();
        try body_scope.put(p.name, pty);
    }
    // Return type: the inferred one; when unknown (parameters of no type),
    // what the body gives (`@TypeOf(...)`).
    if (ret.kind == .void or ret.kind == .unknown) {
        try self.ws(") ");
        if (raises) try self.ws("__zy_RErr!");
        try self.ws("@TypeOf(");
        // (The value's type: the expression as it gives it, without the
        // `try` of the body, which a signature cannot hold.)
        {
            const r_fatal = self.raise_fatal;
            const r_can = self.cur_can_raise;
            self.raise_fatal = s_fatal;
            self.cur_can_raise = s_can;
            defer {
                self.raise_fatal = r_fatal;
                self.cur_can_raise = r_can;
            }
            try self.emitExpr(body, &body_scope);
        }
        try self.ws(") { ");
    } else {
        const ret_tn = try types.zigTypeName(self.arena, ret);
        try self.w(") {s}{s} {{ ", .{ if (raises) "__zy_RErr!" else "", ret_tn });
    }
    // (A body that became the TypeError it raises may not read its captures.)
    try self.ws(if (ncaps == 0) "_ = __zl; " else "_ = &__zl; ");
    // Parameters the body does not read (an unused `*args`).
    for (lam.params) |p| {
        if (!self.exprReadsName(body, p.name)) try self.w("_ = {s}; ", .{try self.sanitizeIdent(p.name)});
    }
    try self.ws("return ");
    // (What the body gives, in the return type the lambda declares, as a
    // function's `return` does: a dynamic call where a bool goes.)
    if (ret.kind == .void or ret.kind == .unknown) {
        try self.emitExpr(body, &body_scope);
    } else try self.emitCoerced(body, ret, &body_scope);
    try self.ws("; } ");
}

/// `call` (or `call_try`) of a closure with several specializations: the one
/// whose parameter types are the arguments' (`__s<k>`), or the first with the
/// arguments converted to its parameters.
pub fn emitDispatcher(self: *Codegen, nparams: usize, specs: []const @import("../mono.zig").ClosureSpec, name: []const u8, sfx: []const u8) CodegenError!void {
    return emitDispatcherReq(self, nparams, nparams, specs, name, sfx);
}

/// The dispatcher taking the first `nreq` arguments; the parameters after
/// them get their default, evaluated when the lambda was made (its
/// `__dflt<i>` fields).
pub fn emitDispatcherReq(self: *Codegen, nparams: usize, nreq: usize, specs: []const @import("../mono.zig").ClosureSpec, name: []const u8, sfx: []const u8) CodegenError!void {
    const first = specs[0];
    // `__M<k>(A...)`: whether the argument types are those of spec k.
    for (specs) |cs| {
        try self.w("fn __M{d}{s}(", .{ cs.index, sfx });
        for (0..nreq) |i| try self.w("{s}comptime A{d}: type", .{ if (i > 0) ", " else "", i });
        try self.ws(") bool { ");
        if (nreq == 0) try self.ws("return true; } ") else {
            try self.ws("return ");
            for (0..nreq) |i| {
                if (i > 0) try self.ws(" and ");
                const tn = try types.zigTypeName(self.arena, cs.params[i]);
                // (Any type: always, the parameter still named.)
                if (std.mem.eql(u8, tn, "anytype")) try self.w("A{d} == A{d}", .{ i, i }) else try self.w("A{d} == {s}", .{ i, tn });
            }
            try self.ws("; } ");
        }
    }
    // `__R(A...)`: what the chosen method returns.
    try self.w("fn __R{s}(", .{sfx});
    for (0..nreq) |i| try self.w("{s}comptime A{d}: type", .{ if (i > 0) ", " else "", i });
    try self.ws(") type { ");
    for (specs) |cs| {
        try self.w("if (__M{d}{s}(", .{ cs.index, sfx });
        for (0..nreq) |i| try self.w("{s}A{d}", .{ if (i > 0) ", " else "", i });
        try self.w(")) return @TypeOf(@as(Self, undefined).__zcs{d}{s}(", .{ cs.index, sfx });
        for (0..nparams) |i| try argAs(self, cs, i, i > 0);
        try self.ws(")); ");
    }
    try self.w("return @TypeOf(@as(Self, undefined).__zcs{d}{s}(", .{ first.index, sfx });
    for (0..nparams) |i| try argAs(self, first, i, i > 0);
    try self.ws(")); } ");
    // The dispatcher.
    try self.w("pub fn {s}(__zl: Self", .{name});
    for (0..nreq) |i| try self.w(", a{d}: anytype", .{i});
    try self.w(") __R{s}(", .{sfx});
    for (0..nreq) |i| try self.w("{s}@TypeOf(a{d})", .{ if (i > 0) ", " else "", i });
    try self.ws(") { ");
    for (specs) |cs| {
        try self.w("if (comptime __M{d}{s}(", .{ cs.index, sfx });
        for (0..nreq) |i| try self.w("{s}@TypeOf(a{d})", .{ if (i > 0) ", " else "", i });
        try self.w(")) return __zl.__zcs{d}{s}(", .{ cs.index, sfx });
        for (0..nparams) |i| try dispArg(self, cs, i, nreq, false);
        try self.ws("); ");
    }
    try self.w("return __zl.__zcs{d}{s}(", .{ first.index, sfx });
    for (0..nparams) |i| try dispArg(self, first, i, nreq, true);
    try self.ws("); } ");
}

/// An argument the dispatcher passes on: `a<i>` (converted when `conv`), or
/// the default the lambda keeps for a parameter past the given ones.
fn dispArg(self: *Codegen, cs: @import("../mono.zig").ClosureSpec, i: usize, nreq: usize, conv: bool) CodegenError!void {
    if (i > 0) try self.ws(", ");
    const tn = try types.zigTypeName(self.arena, cs.params[i]);
    const generic = std.mem.eql(u8, tn, "anytype");
    if (i >= nreq) {
        if (generic) try self.w("__zl.__dflt{d}", .{i}) else try self.w("__zy_conv_as({s}, __zl.__dflt{d})", .{ tn, i });
        return;
    }
    if (conv and !generic) try self.w("__zy_conv_as({s}, a{d})", .{ tn, i }) else try self.w("a{d}", .{i});
}

/// `@as(<param type>, undefined)` (or `A<i>` for a parameter of any type),
/// for the return type of a specialization.
fn argAs(self: *Codegen, cs: @import("../mono.zig").ClosureSpec, i: usize, comma: bool) CodegenError!void {
    if (comma) try self.ws(", ");
    const tn = try types.zigTypeName(self.arena, cs.params[i]);
    if (std.mem.eql(u8, tn, "anytype")) try self.w("@as(A{d}, undefined)", .{i}) else try self.w("@as({s}, undefined)", .{tn});
}

/// Does a call of closure `ct` with `nargs` arguments leave out parameters
/// whose defaults it keeps (`keepsDefault`)? Then the call needs the
/// closure by name, to read them.
pub fn callReadsDefaults(self: *Codegen, ct: *Type, args: []*Node) CodegenError!bool {
    const ln = ct.lambda_node orelse return false;
    const n: *Node = @ptrCast(@alignCast(ln));
    const spec = try specFor(self, ct, args);
    const np = if (spec) |cs| cs.params.len else ct.params.len;
    for (args.len..np) |i| if (keepsDefault(n, i)) return true;
    return false;
}

/// The specialization of closure `ct` a call with these arguments runs: the
/// one whose parameters are the arguments' types (as the monomorphizer chose
/// it), or null.
pub fn specFor(self: *Codegen, ct: *Type, args: []*Node) !?@import("../mono.zig").ClosureSpec {
    const specs = try self.m.closureSpecsOf(ct.closure_id);
    for (specs) |cs| {
        if (args.len > cs.params.len) continue;
        var ok = true;
        for (args, 0..) |a, i| {
            const at = self.typeOf(a) orelse {
                ok = false;
                break;
            };
            if (!at.eql(cs.params[i])) {
                ok = false;
                break;
            }
        }
        if (ok) return cs;
    }
    return null;
}

/// `.<method>(args)` of a call to closure `ct`: its specialization's method
/// with each argument as that parameter's type, or `call` choosing by type.
pub fn emitClosureCallTail(self: *Codegen, ct: *Type, args: []*Node, use_try: bool, scope: *Scope, recv: ?[]const u8) CodegenError!void {
    const spec = try specFor(self, ct, args);
    if (spec) |cs| {
        try self.w(".__zcs{d}{s}(", .{ cs.index, if (use_try) "_try" else "" });
    } else try self.w(".{s}(", .{if (use_try) "call_try" else "call"});
    const ps: []*Type = if (spec) |cs| cs.params else ct.params;
    for (args, 0..) |a, i| {
        if (i > 0) try self.ws(", ");
        const pt: ?*Type = if (i < ps.len) ps[i] else null;
        // An optional variable checked before the call, into a parameter
        // that is not one: its value.
        const unopt = pt != null and pt.?.kind != .optional and pt.?.kind != .dynamic and pt.?.kind != .unknown and pt.?.kind != .none and
            a.kind == .identifier and (if (scope.lookup(a.data.identifier.name)) |st| st.kind == .optional else false);
        if (unopt) {
            try self.ws("__zy_unopt(");
            try self.emitExpr(a, scope);
            try self.ws(")");
        } else try self.emitCoerced(a, pt, scope);
    }
    // The parameters the call leaves out: their defaults (`def write(s,
    // output=output, lineEnd=b'\n')` called `write(line)`).
    if (ps.len > args.len) if (ct.lambda_node) |ln| {
        const n: *Node = @ptrCast(@alignCast(ln));
        const lps: []const ast.Param = if (n.kind == .lambda_expr) n.data.lambda_expr.params else if (n.kind == .function_def) n.data.function_def.params else &.{};
        for (args.len..ps.len) |i| {
            if (i >= lps.len or lps[i].is_vararg or lps[i].is_kwarg) break;
            const d = lps[i].default orelse return CodegenError.UnsupportedConstruct;
            if (i > 0) try self.ws(", ");
            // The default the closure keeps, evaluated when it was made.
            if (recv) |r| if (keepsDefault(n, i)) {
                try self.w("__zy_conv_as({s}, {s}.__dflt{d})", .{ try types.zigTypeName(self.arena, ps[i]), r, i });
                continue;
            };
            try self.emitCoerced(d, ps[i], scope);
        }
    };
    try self.ws(")");
}

/// The parameters of a lambda that has `*args` or `**kw` after its plain
/// ones (`lambda a, b=1, *c, **d`), none keyword-only: how many plain ones,
/// and which of the two it has; null for any other shape.
fn starLambdaShape(params: []const ast.Param) ?struct { npos: usize, va: bool, kw: bool } {
    var npos: usize = 0;
    while (npos < params.len and !params[npos].is_vararg and !params[npos].is_kwarg) : (npos += 1) {
        // (A default is kept only without `*args`/`**kw`: `lambdaDfltStart`.)
        if (params[npos].kw_only or params[npos].default != null) return null;
    }
    var i = npos;
    var va = false;
    var kw = false;
    if (i < params.len and params[i].is_vararg) {
        va = true;
        i += 1;
    }
    if (i < params.len and params[i].is_kwarg) {
        kw = true;
        i += 1;
    }
    if (i != params.len or (!va and !kw)) return null;
    return .{ .npos = npos, .va = va, .kw = kw };
}
