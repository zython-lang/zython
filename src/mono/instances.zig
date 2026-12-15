// Function specialization for monomorphization: name mangling, the core
// `specialize` driver (with recursion-cycle breaking via a reserved slot),
// numeric widening, the assignment/return type unifiers, and the builtin /
// collection-method return-type tables. Extracted from mono/mod.zig as part of
// the Fase 0 (0.3) reorganization. These are free functions over
// `*Monomorphizer`; the struct in mod.zig keeps thin delegating methods for the
// entry points consumed by its siblings (specialize, mangle, widen,
// unifyAssign, unifyReturn, builtinReturnType, collectionMethodReturn).
const std = @import("std");
const stdlib = @import("../stdlib/mod.zig");
const ast = @import("../ast.zig");
const types = @import("../types.zig");

const Node = ast.Node;
const Type = types.Type;
const mono = @import("mod.zig");
const types_resolve = @import("types_resolve.zig");
const Monomorphizer = mono.Monomorphizer;
const MonoError = mono.MonoError;
const ParamBinding = mono.ParamBinding;
const Scope = mono.Scope;
const VarInfo = mono.VarInfo;
const classesMod = @import("classes.zig");

/// ¿Sale siempre este bloque (return/raise) antes de llegar a su final? Si
/// no, una función que devuelve un valor en otra parte devuelve `None` al
/// caer por el final (`if x: return 1`), como en Python.
pub fn blockAlwaysExits(body: []const *Node) bool {
    for (body) |s| if (stmtAlwaysExits(s)) return true;
    return false;
}

fn stmtAlwaysExits(s: *Node) bool {
    return switch (s.kind) {
        .return_stmt, .raise_stmt => true,
        .if_stmt => blk: {
            const i = s.data.if_stmt;
            const eb = i.else_body orelse break :blk false;
            break :blk blockAlwaysExits(i.then_body) and blockAlwaysExits(eb);
        },
        // `while True:` sin `break`: solo se sale con return/raise.
        .while_stmt => blk: {
            const w = s.data.while_stmt;
            const forever = (w.cond.kind == .bool_literal and w.cond.data.bool_literal.value) or
                (w.cond.kind == .int_literal and w.cond.data.int_literal.value != 0);
            break :blk forever and !hasBreak(w.body);
        },
        .with_stmt => blockAlwaysExits(s.data.with_stmt.body),
        .try_stmt => blk: {
            const t = s.data.try_stmt;
            if (t.finally_body) |fb| if (blockAlwaysExits(fb)) break :blk true;
            const main_exits = blockAlwaysExits(t.body) or (t.orelse_body != null and blockAlwaysExits(t.orelse_body.?));
            if (!main_exits) break :blk false;
            for (t.handlers) |h| if (!blockAlwaysExits(h.body)) break :blk false;
            break :blk true;
        },
        .match_stmt => blk: {
            var wild = false;
            for (s.data.match_stmt.cases) |c| {
                if (c.is_wildcard or (c.capture_name != null and c.guard == null)) wild = true;
                if (!blockAlwaysExits(c.body)) break :blk false;
            }
            break :blk wild;
        },
        // `sys.exit()` y compañía no vuelven.
        .expr_stmt => blk: {
            const e = s.data.expr_stmt.expr;
            if (e.kind != .call) break :blk false;
            const c = e.data.call.callee;
            const name = if (c.kind == .identifier) c.data.identifier.name else if (c.kind == .member) c.data.member.name else break :blk false;
            break :blk std.mem.eql(u8, name, "exit") or std.mem.eql(u8, name, "_exit") or std.mem.eql(u8, name, "quit") or std.mem.endsWith(u8, name, "sys__exit");
        },
        else => false,
    };
}

/// Un `break` de este bucle (no de uno anidado).
fn hasBreak(body: []const *Node) bool {
    for (body) |s| switch (s.kind) {
        .break_stmt => return true,
        .if_stmt => {
            if (hasBreak(s.data.if_stmt.then_body)) return true;
            if (s.data.if_stmt.else_body) |eb| if (hasBreak(eb)) return true;
        },
        .with_stmt => if (hasBreak(s.data.with_stmt.body)) return true,
        .try_stmt => {
            const t = s.data.try_stmt;
            if (hasBreak(t.body)) return true;
            for (t.handlers) |h| if (hasBreak(h.body)) return true;
            if (t.orelse_body) |b| if (hasBreak(b)) return true;
            if (t.finally_body) |b| if (hasBreak(b)) return true;
        },
        .match_stmt => for (s.data.match_stmt.cases) |c| if (hasBreak(c.body)) return true,
        else => {},
    };
    return false;
}

/// El retorno de una función que puede caer por el final: `T` pasa a
/// `T | None` (un dinámico ya puede ser None; codegen: `emitFallOffGuard`).
/// What a function gives back, as its callers hold it: a class it returns
/// is that class's object, a dynamic value (a class held at run time is
/// one; a Zig type cannot leave a function that runs).
pub fn retAsValue(self: *Monomorphizer, ret: *Type) MonoError!*Type {
    if (ret.kind == .instance and ret.is_class_ref) return self.store.mkDynamic();
    return ret;
}

pub fn fallOffRet(self: *Monomorphizer, ret: *Type, body: []const *Node, dead: bool) MonoError!*Type {
    if (dead) return ret;
    switch (ret.kind) {
        .void, .unknown, .none, .dynamic, .optional, .generator => return ret,
        else => {},
    }
    if (blockAlwaysExits(body)) return ret;
    return (try optionalOf(self, ret, try self.store.mkNone())) orelse ret;
}

/// `None` y un tipo concreto unifican en un opcional de ese tipo.
fn optionalOf(self: *Monomorphizer, a: *Type, b: *Type) MonoError!?*Type {
    const concrete = if (a.kind == .none) b else if (b.kind == .none) a else null;
    if (concrete) |t| {
        if (t.kind == .none or t.kind == .unknown) return null;
        if (t.kind == .optional) return t;
        return try self.store.mkOptional(t);
    }
    // `?T` y `T` también unifican en `?T`.
    if (a.kind == .optional and a.elem != null and a.elem.?.eql(b)) return a;
    if (b.kind == .optional and b.elem != null and b.elem.?.eql(a)) return b;
    return null;
}

/// Si `a` y `b` son la misma clase de colección y una de ellas no tiene tipo
/// de elemento (vino de un literal vacío), devuelve la concreta.
fn emptyOf(a: *Type, b: *Type) ?*Type {
    if (a.kind != b.kind) return null;
    switch (a.kind) {
        .list, .set => {},
        else => return null,
    }
    const ae = a.elem orelse return b;
    const be = b.elem orelse return a;
    if (ae.kind == .unknown and be.kind != .unknown) return b;
    if (be.kind == .unknown and ae.kind != .unknown) return a;
    return null;
}

/// After a call is specialized, each argument and its parameter are the same
/// type: a type variable on either side (`f([])`, whose body appends ints) is
/// bound by the other, so the caller's list is a `list[int]` too.
pub fn bindArgs(arg_types: []const *Type, params: []const ParamBinding) void {
    const tr = @import("types_resolve/type_rules.zig");
    for (arg_types, 0..) |at, i| {
        if (i >= params.len) break;
        _ = tr.bindHoles(at, params[i].ty);
        _ = tr.bindHoles(params[i].ty, at);
    }
}

/// `bindArgs` for the function specialization named `mangled`.
pub fn bindArgsOf(self: *Monomorphizer, mangled: []const u8, arg_types: []const *Type) void {
    const idx = self.seen.get(mangled) orelse return;
    bindArgs(arg_types, self.instances.items[idx].params);
}

pub fn mangle(self: *Monomorphizer, base: []const u8, arg_types: []const *Type) ![]const u8 {
    if (arg_types.len == 0) return self.intern(base);
    // (In the monomorphizer's buffer: `base` may be a key of the pool, never
    // the buffer itself.)
    const buf = &self.key_buf;
    buf.clearRetainingCapacity();
    try buf.appendSlice(self.arena, base);
    for (arg_types) |t| {
        try buf.append(self.arena, '_');
        try types.writeSuffix(buf, self.arena, t);
    }
    return self.intern(buf.items);
}

/// The TypeError of a builtin given a value of a type it never takes
/// (`len(5)`, `abs("x")`), as Python words it; null if it takes it.
pub fn badBuiltinArg(self: *Monomorphizer, name: []const u8, arg: *Type) !?[]const u8 {
    const eq = std.mem.eql;
    const k = arg.kind;
    const pn = @import("types_resolve/expr_operators.zig").pyTypeName(arg);
    const scalar = k == .int or k == .float or k == .bool or k == .none;
    if (scalar) {
        if (eq(u8, name, "len")) return try std.fmt.allocPrint(self.arena, "object of type '{s}' has no len()", .{pn});
        if (eq(u8, name, "reversed")) return try std.fmt.allocPrint(self.arena, "'{s}' object is not reversible", .{pn});
        if (eq(u8, name, "sorted") or eq(u8, name, "sum") or eq(u8, name, "any") or eq(u8, name, "all"))
            return try std.fmt.allocPrint(self.arena, "'{s}' object is not iterable", .{pn});
        if (eq(u8, name, "ord")) return try std.fmt.allocPrint(self.arena, "ord() expected string of length 1, but {s} found", .{pn});
    }
    // `float(x)` / `int(x)` of a container, None, a function or an object
    // with no conversion of its own.
    if (eq(u8, name, "float") or eq(u8, name, "int")) {
        const bad = switch (k) {
            .list, .dict, .set, .tuple, .none, .func, .closure, .closure_union => true,
            .instance => !arg.is_class_ref and (std.mem.eql(u8, arg.class_name, "__ZyObject") or (self.classes.contains(arg.class_name) and
                @import("classes.zig").classMethod(self, arg.class_name, "__float__") == null and
                @import("classes.zig").classMethod(self, arg.class_name, "__int__") == null and
                @import("classes.zig").classMethod(self, arg.class_name, "__index__") == null and
                @import("classes.zig").classMethod(self, arg.class_name, "__trunc__") == null)),
            else => false,
        };
        if (bad) return if (eq(u8, name, "float"))
            try std.fmt.allocPrint(self.arena, "float() argument must be a string or a real number, not '{s}'", .{pn})
        else
            try std.fmt.allocPrint(self.arena, "int() argument must be a string, a bytes-like object or a real number, not '{s}'", .{pn});
    }
    if (k == .string or k == .list or k == .dict or k == .set or k == .tuple or k == .none) {
        if (eq(u8, name, "abs")) return try std.fmt.allocPrint(self.arena, "bad operand type for abs(): '{s}'", .{pn});
        if (eq(u8, name, "round")) return try std.fmt.allocPrint(self.arena, "type {s} doesn't define __round__ method", .{pn});
        if (eq(u8, name, "chr") or eq(u8, name, "hex") or eq(u8, name, "bin") or eq(u8, name, "oct"))
            return try std.fmt.allocPrint(self.arena, "'{s}' object cannot be interpreted as an integer", .{pn});
    }
    return null;
}

/// Specialize a function for the given concrete argument types.
/// Returns the resulting (return) type.
pub fn specialize(self: *Monomorphizer, name: []const u8, arg_types_in: []const *Type, line: usize, col: usize) MonoError!*Type {
    return (try specializeNamed(self, name, arg_types_in, line, col)).ret;
}

/// A function specialization: what it returns and the name it is registered
/// The argument types a call specializes with. Once the types are settled
/// (the last pass), an argument still of no type is a value of any type: a
/// dynamic value, not a specialization generic over it.
/// `skip`: the parameters of `def` before the arguments (`self`). A `*args`
/// or `**kw` of `def` that its body gives as a dynamic value (`dyn_params`)
/// is a new container at every call: made with items of any type
/// (`shareIntoDynamic`).
pub fn settleArgs(self: *Monomorphizer, def: *const Node, skip: usize, args: []const *Type) ![]const *Type {
    var out: ?[]*Type = null;
    // A class a parameter holds that only nested functions use (they hold
    // classes as values of any type): the body has nothing to specialize
    // for it, one version for every class (`_simple_enum(IntFlag)` and
    // `_simple_enum(IntEnum)` alike).
    if (def.kind == .function_def) for (def.data.function_def.params, 0..) |p, pi| {
        if (pi < skip or pi - skip >= args.len or p.is_vararg or p.is_kwarg) continue;
        const cur = if (out) |o| o[pi - skip] else args[pi - skip];
        if (cur.kind != .instance or !cur.is_class_ref) continue;
        if (try classParamUsed(self, def, p.name)) continue;
        if (out == null) out = try self.arena.dupe(*Type, args);
        out.?[pi - skip] = try self.store.mkDynamic();
    };
    if (self.unknown_dynamic) for (args, 0..) |a, i| if (a.kind == .unknown) {
        if (out == null) out = try self.arena.dupe(*Type, args);
        out.?[i] = try self.store.mkDynamic();
    };
    // A recursive call with a tuple of another length than the call it is
    // in (`path + (s,)` passed down): a tuple of any length there, or each
    // level would be a specialization of its own without end.
    if (skip == 0) for (self.fn_spec_stack.items) |fr| {
        if (fr.node != def or fr.args.len != args.len) continue;
        for (0..args.len) |i| {
            const cur = if (out) |o| o[i] else args[i];
            if (cur.kind == .list and cur.var_tuple) continue;
            const w = (try tupleOfAnyLength(self, fr.args[i], cur)) orelse continue;
            if (out == null) out = try self.arena.dupe(*Type, args);
            out.?[i] = w;
        }
    };
    if (self.dyn_params.count() != 0 and def.kind == .function_def) for (def.data.function_def.params, 0..) |p, pi| {
        if (!(p.is_vararg or p.is_kwarg) or pi < skip or pi - skip >= args.len) continue;
        if (!self.dyn_params.contains(try self.dynParamKey(def, p.name))) continue;
        var cur = if (out) |o| o[pi - skip] else args[pi - skip];
        // (`**kw` is a dict of str keys whatever the call gave it: one of
        // any value when the call's is decided when it runs.)
        if (p.is_kwarg and cur.kind != .dict) cur = try self.store.mkDict(try self.store.mkString(), try self.store.mkDynamic());
        const shared = (try @import("types_resolve/stmt_assign.zig").sharedType(self, cur)) orelse continue;
        if (out == null) out = try self.arena.dupe(*Type, args);
        out.?[pi - skip] = shared;
    };
    // A parameter of a machine type (`n: i64`, `p: Ptr[f32]`, `x: f32`): its
    // type, whatever the caller passes (a literal, an `int`), which the call
    // converts. One specialization, not one per caller's types.
    if (def.kind == .function_def) for (def.data.function_def.params, 0..) |p, pi| {
        if (pi < skip or pi - skip >= args.len) continue;
        const an = p.type_annot orelse continue;
        // (`Static[T]` is specialized by the value: not here.)
        if (p.is_vararg or p.is_kwarg or !types.annotationIsMachine(an) or std.mem.indexOf(u8, an, "Static") != null) continue;
        const cur = if (out) |o| o[pi - skip] else args[pi - skip];
        const annotated = (try self.annotParam(an, cur)) orelse continue;
        // (`eql` takes a Python `int` and an `i64` for the same type.)
        if (annotated.eql(cur) and !(annotated.kind == .int and cur.kind == .int and annotated.int.boxed != cur.int.boxed)) continue;
        if (out == null) out = try self.arena.dupe(*Type, args);
        out.?[pi - skip] = annotated;
    };
    return out orelse args;
}

/// Whether the body of `def` names its parameter `name` itself, not only in
/// the functions it defines (`settleArgs`). Once per parameter.
fn classParamUsed(self: *Monomorphizer, def: *const Node, name: []const u8) !bool {
    const key = try self.dynParamKey(def, name);
    if (self.class_param_used.get(key)) |u| return u;
    const V = struct {
        name: []const u8,
        found: bool = false,
        fn go(v: *@This(), n: *Node) void {
            if (v.found) return;
            switch (n.kind) {
                // (Its default values and decorators are evaluated here.)
                .function_def => {
                    for (n.data.function_def.params) |pa| if (pa.default) |d| go(v, d);
                    for (n.data.function_def.decorators) |d| go(v, d);
                    return;
                },
                .lambda_expr => {
                    for (n.data.lambda_expr.params) |pa| if (pa.default) |d| go(v, d);
                    return;
                },
                .class_def => {
                    for (n.data.class_def.decorators) |d| go(v, d);
                    for (n.data.class_def.bases) |b| if (std.mem.eql(u8, b, v.name)) {
                        v.found = true;
                    };
                    return;
                },
                .identifier => if (std.mem.eql(u8, n.data.identifier.name, v.name)) {
                    v.found = true;
                    return;
                },
                else => {},
            }
            ast.forEachChild(n, v, go);
        }
    };
    var v = V{ .name = name };
    for (def.data.function_def.body) |st| V.go(&v, st);
    try self.class_param_used.put(self.arena, key, v.found);
    return v.found;
}

/// under (what a call to it is rewritten to; never computed again elsewhere).
pub const Spec = struct { ret: *Type, name: []const u8 };

/// More argument-type signatures than this for one function: it is
/// megamorphic (`Monomorphizer.megamorphic`).
const megamorphic_limit: usize = 16;

/// The argument types `name` is specialized with: as given, or, once the
/// function has been asked for with more than `megamorphic_limit`
/// signatures (over every pass, so it never goes back), values of any type
/// for its plain parameters (not a `*args`/`**kwargs`, not a class or a
/// function passed as such): one version for every call.
pub fn megamorphicArgs(self: *Monomorphizer, name: []const u8, fd: ast.FunctionDef, args: []const *Type) MonoError![]const *Type {
    for (fd.params) |p| if (p.is_vararg or p.is_kwarg) return args;
    if (!self.megamorphic.contains(name)) {
        // Never count speculative, function-value probing, or unresolved pass-1
        // `.unknown` signatures toward the megamorphic threshold.
        if (self.speculative or self.trying_fn_value) return args;
        for (args) |a| if (a.kind == .unknown) return args;
        const sig = try mangle(self, name, args);
        const g = try self.sig_seen.getOrPut(self.arena, name);
        if (!g.found_existing) g.value_ptr.* = .empty;
        try g.value_ptr.put(self.arena, sig, {});
        if (g.value_ptr.count() <= megamorphic_limit) return args;
        try self.megamorphic.put(self.arena, name, {});
        // (Whoever called one of its earlier versions calls the new one:
        // walked again.)
        var kit = g.value_ptr.keyIterator();
        while (kit.next()) |k| if (self.dep_readers.get(.{ .kind = 'r', .name = k.* })) |rs| {
            for (rs.keys()) |r| try self.dirty.put(self.arena, r, {});
        };
    }
    const out = try self.arena.alloc(*Type, args.len);
    for (args, 0..) |t, i| out[i] = switch (t.kind) {
        .int, .float, .bool, .string, .bytes, .list, .dict, .set, .tuple, .optional, .none => try self.store.mkDynamic(),
        .instance => if (t.is_class_ref) t else try self.store.mkDynamic(),
        else => t,
    };
    return out;
}

/// ZY_TRACE_DYN (set by the CLI).
pub var trace_dyn: bool = false;

pub fn specializeNamed(self: *Monomorphizer, name: []const u8, arg_types_in: []const *Type, line: usize, col: usize) MonoError!Spec {
    try self.needsModuleOf(name);
    // (`ZY_TRACE_CALLER=text`: who asks for each function whose name holds it.)
    if (mono.trace_caller) |tc| if (std.mem.indexOf(u8, name, tc) != null) mono.dbgPrint("zy: {s} called from {s} (file {d} line {d})\n", .{ name, self.cur_mangled, self.cur_file, line });
    const fd_node = self.funcs.get(name) orelse {
        const m = try std.fmt.allocPrint(self.arena, "undefined function '{s}'", .{name});
        return self.fail(m, line, col, MonoError.UndefinedFunction);
    };
    const fd = fd_node.data.function_def;
    // ZY_TRACE_DYN=1: where a function gets an argument of no fixed type
    // (what makes later code dynamic), on stderr.
    if (trace_dyn) for (arg_types_in, 0..) |at, i| {
        if ((at.kind == .dynamic or (at.elem != null and at.elem.?.kind == .dynamic)) and i < fd.params.len) mono.dbgPrint("zy: dynamic argument '{s}' of {s}, called at file {d} line {d}\n", .{ fd.params[i].name, name, self.cur_file, line });
    };

    if (fd.params.len != arg_types_in.len) {
        const m = try std.fmt.allocPrint(self.arena, "function '{s}' expects {d} args, got {d}", .{ name, fd.params.len, arg_types_in.len });
        return self.fail(m, line, col, MonoError.ArgumentCountMismatch);
    }

    const arg_types0 = try settleArgs(self, fd_node, 0, arg_types_in);
    const arg_types = try megamorphicArgs(self, name, fd, arg_types0);
    const mangled = try mangle(self, name, arg_types);
    if (isExternDecl(fd)) try self.noteEffectEscape();
    try self.fn_spec_stack.append(self.arena, .{ .node = fd_node, .args = arg_types });
    defer _ = self.fn_spec_stack.pop();
    // Whoever calls it reads what it returns.
    try self.noteDep('r', mangled);
    const eff_key = try self.keyPrint("F:{s}", .{mangled});
    if (self.seen.get(mangled)) |idx| {
        try self.unspeculate('F', mangled);
        try self.replaySpecEffect(eff_key);
        return .{ .ret = self.instances.items[idx].ret, .name = mangled };
    }
    try self.enterSpecEffect(eff_key);
    var eff_ok = false;
    defer if (eff_ok) self.exitSpecEffect(eff_key) catch {} else {
        if (self.effect_stack.items.len > 0) _ = self.effect_stack.pop();
    };
    try self.noteSpeculative(mangled);
    // (One the program's own code reaches is walked as such.)
    const saved_speculative = self.speculative;
    if (self.real_specs.contains(mangled)) self.speculative = false;
    defer self.speculative = saved_speculative;
    try self.respecs.put(self.arena, .{ .kind = 'F', .name = mangled }, .{ .func = .{ .name = name, .args = try self.arena.dupe(*Type, arg_types) } });
    const saved_spec = self.cur_spec;
    self.cur_spec = .{ .kind = 'F', .name = mangled };
    defer self.cur_spec = saved_spec;

    // This specialization's own copy of the body (see `ownBody`).
    const body = try self.ownBody(mangled, fd.body);

    // Reserve slot to break recursion cycles before fully computing the return type.
    // Si una pasada anterior del punto fijo ya lo resolvió, las llamadas
    // recursivas del cuerpo lo ven desde el principio (ver `ret_hints`).
    const placeholder_ret = try self.store.mkUnknown();
    if (self.ret_hints.get(mangled)) |h| placeholder_ret.becomes(h);
    const slot_index = self.instances.items.len;
    try self.instances.append(self.arena, .{
        .base_name = name,
        .mangled_name = mangled,
        .params = &.{},
        .ret = placeholder_ret,
        .body = body,
    });
    try self.seen.put(mangled, slot_index);
    try self.addSpecName(name, mangled);
    // A specialization that fails (caught by whoever tried it) does not
    // exist: its reserved slot is left dead (not emitted, matched by no name)
    // and a later call can specialize it again.
    errdefer {
        _ = self.seen.remove(mangled);
        self.instances.items[slot_index].mangled_name = "__zy_dead";
        self.instances.items[slot_index].base_name = "__zy_dead";
    }

    // Build scope with concrete param types.
    var scope = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = null };
    var bindings = try self.arena.alloc(ParamBinding, fd.params.len);
    for (fd.params, 0..) |p, i| {
        var pt = arg_types[i];
        if (p.type_annot) |an| {
            if (isExternDecl(fd)) {
                // On an `extern:` / `js:` declaration, the parameter annotation
                // is the C/JS ABI signature (matching `return_annot` below), so
                // numeric arguments like `int` passed to `float` coerce to the
                // declared ABI type instead of emitting conflicting `@extern`s.
                if (try types.paramAnnotation(self.store, an, pt)) |annotated| {
                    if (annotated.kind == .func or self.annotHolds(annotated, pt)) pt = annotated;
                }
            } else if (try self.annotParamOf(p, pt, &scope)) |annotated| {
                // `Callable[...]` es un puntero de función de C solo en una
                // función `extern:`; en una de Python vale lo que se pase.
                if (annotated.kind == .dynamic and pt.kind == .func) {
                    const key = try std.fmt.allocPrint(self.arena, "{s}\x00{s}", .{ mangled, p.name });
                    if (self.fn_flow.get(key)) |l| if (l.items.len > 0) {
                        var all_known = true;
                        for (l.items) |k| {
                            if (k.len == 0) all_known = false else {
                                try self.boxed_fn_values.put(self.arena, k, {});
                                try self.noteBoxedFnSite(k);
                            }
                        }
                        self.fn_boxed = true;
                        if (!all_known) {
                            if (mono.show_passes and !self.all_fn_values_boxed) mono.dbgPrint("zy: all_fn_values_boxed from annotParam({s}.{s}) unknown flow\n", .{ mangled, p.name });
                            self.all_fn_values_boxed = true;
                        }
                    } else {
                        if (mono.show_passes and !self.all_fn_values_boxed) mono.dbgPrint("zy: all_fn_values_boxed from annotParam({s}.{s}) empty flow\n", .{ mangled, p.name });
                        self.fn_boxed = true;
                        self.all_fn_values_boxed = true;
                    } else {
                        if (mono.show_passes and !self.all_fn_values_boxed) mono.dbgPrint("zy: all_fn_values_boxed from annotParam({s}.{s}) no flow\n", .{ mangled, p.name });
                        self.fn_boxed = true;
                        self.all_fn_values_boxed = true;
                    }
                }
                if (annotated.kind != .func) pt = annotated;
            }
        }
        // (The variable may hold more than the argument: see paramVarType.)
        if (p.default) |d| if (pt.kind == .dynamic) {
            const fv_mod = @import("types_resolve/function_values.zig");
            const dt: ?*Type = if (d.type_id != 0) self.store.types.items[d.type_id - 1] else null;
            if ((dt != null and dt.?.kind == .func) or fv_mod.holdsFunction(self, d) or (try fv_mod.fnFlowOf(self, d)) != null) {
                try fv_mod.markFnBoxedNode(self, d);
            }
        };
        const held = self.paramVarType(body, p.name, pt);
        try scope.vars.put(p.name, .{ .ty = held orelse pt });
        // `**kw` is a new dict at every call: it is made of the type of
        // what the body puts in it too.
        bindings[i] = .{ .name = p.name, .ty = if (p.is_kwarg) try self.kwargsBinding(pt, held) else pt };
    }

    // Generators accumulate a yield element type instead of a return type.
    // Save/restore the surrounding generator context for nested defs.
    const saved_gen_elem = self.cur_gen_elem;
    if (fd.is_generator) {
        self.cur_gen_elem = try self.store.mkVoid();
    }

    // Walk the body, inferring concrete types and collecting nested specializations.
    const saved_params = self.cur_params;
    const saved_body = self.cur_body;
    const saved_mangled = self.cur_mangled;
    const saved_def = self.cur_def;
    self.cur_params = bindings;
    self.cur_body = body;
    self.cur_mangled = mangled;
    self.cur_def = fd_node;
    const saved_locals = self.enterLocals();
    defer self.exitLocals(saved_locals);
    defer {
        self.cur_params = saved_params;
        self.cur_body = saved_body;
        self.cur_mangled = saved_mangled;
        self.cur_def = saved_def;
    }
    var ret_ty: *Type = try self.store.mkVoid();
    var unknown_ret = false;
    // A generator's `return v`: the value `r = yield from gen()` receives.
    var gen_ret: ?*Type = null;
    var dead = false;
    // A `return` with no value: None where it runs.
    var saw_bare = false;
    for (body) |stmt| {
        // Tras un `if` decidido por el tipo que sale siempre, el resto es
        // código muerto en esta especialización (static_none.zig).
        if (self.takeDead()) {
            dead = true;
            break;
        }
        // Expose the trailing statements so collection/None inference can scan
        // forward (e.g. subscript widening, None payload resolution).
        const maybe_ret = try self.walkStmt(stmt, &scope);
        // In a generator, `return` only terminates iteration (returns no
        // value to the consumer), so it does not contribute to the type;
        // its value is kept apart for `yield from`.
        if (fd.is_generator) {
            if (maybe_ret) |rt| {
                if (rt.kind != .unknown and rt.kind != .void and rt.kind != .none) {
                    if (gen_ret) |g| {
                        if (!g.eql(rt)) gen_ret = if (g.isNumeric() and rt.isNumeric() and g.kind == rt.kind) widen(self, g, rt) else try self.store.mkDynamic();
                    } else gen_ret = rt;
                }
            }
        } else {
            if (maybe_ret) |rt| {
                if (rt.kind == .void) saw_bare = true;
                if (rt.kind == .unknown) {
                    // Unresolved (e.g. in-progress recursion); ignore for return inference.
                    unknown_ret = true;
                } else if (ret_ty.kind == .void) {
                    ret_ty = rt;
                } else if (!ret_ty.eql(rt)) {
                    // Un `return` entero y otro float: en Python cada llamada
                    // devuelve lo suyo, así que el retorno es dinámico. Los dos
                    // enteros de distinta anchura sí ensanchan.
                    if (ret_ty.kind == .dynamic or rt.kind == .dynamic) {
                        // Si una rama ya es dinámica, el retorno lo es.
                        ret_ty = try self.store.mkDynamic();
                    } else if (ret_ty.kind == .func and rt.kind == .func and ret_ty.ret == null and rt.ret == null) {
                        // One of several functions: a function value.
                        ret_ty = try self.store.mkFunc();
                    } else if ((ret_ty.kind == .int and rt.kind == .float) or
                        (ret_ty.kind == .float and rt.kind == .int))
                    {
                        ret_ty = try self.store.mkDynamic();
                    } else if (ret_ty.isNumeric() and rt.isNumeric()) {
                        ret_ty = widen(self, ret_ty, rt);
                    } else if (try ndMerge(self, ret_ty, rt)) |nt| {
                        // Arrays of two dtypes or ranks: the promoted one.
                        ret_ty = nt;
                    } else if (try optionalOf(self, ret_ty, rt)) |opt| {
                        // `return None` junto a `return <algo>`: el retorno es
                        // opcional, como en Python, en vez de un conflicto.
                        ret_ty = opt;
                    } else if (emptyOf(ret_ty, rt)) |concrete| {
                        // `return []` junto a `return [x]`: la colección vacía
                        // no tiene tipo de elemento propio, así que toma el del
                        // otro return en vez de ser un conflicto.
                        ret_ty = concrete;
                    } else {
                        // Tipos que no caben en uno (un objeto y un número):
                        // en Python cada llamada devuelve lo suyo, así que el
                        // retorno es dinámico, como una variable así.
                        ret_ty = try self.store.mkDynamic();
                    }
                }
            }
        }
    }

    if (fd.is_generator) {
        const elem = self.cur_gen_elem orelse try self.store.mkVoid();
        self.cur_gen_elem = saved_gen_elem;
        // The same generator type as an earlier pass of the fixed point gave
        // it: whatever recorded that type (a field) still names this one.
        const prev_id: usize = if (self.ret_hints.get(mangled)) |h| (if (h.kind == .generator) h.gen_id else 0) else 0;
        ret_ty = try self.store.mkGenerator(elem, prev_id);
        ret_ty.ret = gen_ret;
        if (fd.py_gen_type) |gt| ret_ty.class_name = gt;
    }
    if (self.takeDead()) dead = true;
    // A `return` whose value was not known yet (a call back into something
    // still being specialized) does return something: the annotated type,
    // or a dynamic value.
    if (unknown_ret and !fd.is_generator and ret_ty.kind == .void) if (fd.return_annot) |ra| {
        if (try types.parseAnnotation(self.store, ra)) |at| ret_ty = at;
    };
    // A specialization for an argument of any type (`anytype`): what it
    // returns from that argument is of any type too, a dynamic value.
    // Settled (the last pass), a value still of no type is of any type.
    // Before that, it returns what is not known yet (not None: whoever keeps
    // it would take it for a None, `x = f()` then `x.attr`).
    if (unknown_ret and !fd.is_generator and ret_ty.kind == .void) {
        ret_ty = if (self.unknown_dynamic) try self.store.mkDynamic() else try self.store.mkUnknown();
        for (bindings) |b| if (b.ty.kind == .unknown) {
            ret_ty = try self.store.mkDynamic();
            break;
        };
    }
    if (!fd.is_generator) ret_ty = try fallOffRet(self, ret_ty, body, dead);
    ret_ty = try retAsValue(self, ret_ty);
    if (!fd.is_generator and saw_bare and ret_ty.kind != .void and ret_ty.kind != .none and ret_ty.kind != .unknown)
        ret_ty = (try unifyAssign(self, ret_ty, try self.store.mkNone())) orelse try self.store.mkDynamic();
    // Una anotación de retorno de ancho fijo manda sobre lo que infiera el
    // cuerpo: `-> i32` es un entero nativo de Zig, que es lo que exige la ABI
    // de C. Las demás anotaciones se dejan estar, porque la inferencia suele
    // ser más precisa (un `-> list` frente a `list[str]`, por ejemplo).
    if (fd.return_annot) |ra| {
        if (try types.parseAnnotation(self.store, ra)) |annotated| {
            if (annotated.kind == .int and !annotated.int.boxed) ret_ty = annotated;
            if (annotated.kind == .float and annotated.float.bits == 32) ret_ty = annotated;
            // En una declaración de símbolo C la anotación es **la firma**: el
            // cuerpo Python es solo el equivalente que ejecuta Python.
            if (isExternDecl(fd)) ret_ty = annotated;
        }
    }

    // Recursive calls in the body were typed against `placeholder_ret` (the
    // reserved slot's unknown type) because the real return type was not yet
    // known. Mutate the placeholder in place so those call nodes now observe
    // the resolved return type (e.g. a boxed ZyInt for `return f(..) + f(..)`),
    // and keep using it as the instance's ret to preserve node type identity.
    placeholder_ret.becomes(ret_ty);
    if (ret_ty.kind != .unknown and ret_ty.kind != .void) try self.ret_hints.put(mangled, ret_ty);
    try retIntoDynamic(self, fd.is_generator, ret_ty, body);

    // Un parámetro que llega con una colección sin tipo de elemento (el valor
    // por defecto `{}` del idioma del argumento mutable) lo fija el cuerpo al
    // usarlo. Va después de resolver el placeholder del retorno, porque en una
    // función recursiva el valor que se guarda en la colección puede ser
    // justamente el retorno, que hasta esta línea era desconocido.
    for (bindings, 0..) |*b, bi| {
        // Un parámetro al que el cuerpo le asigna algo opcional pasa a serlo:
        // `def suma(n): ... n = n.sig` con `sig: ?Nodo` recorre la lista hasta
        // el final, y ahí `n` es None. El llamante puede seguir pasando un
        // objeto: Zig lo envuelve solo.
        if (scope.vars.get(b.name)) |vi0| {
            // Reassigned with a value of another type (`d = False` where `d`
            // was `int | None`): the parameter holds either, so it is dynamic.
            if (vi0.ty.kind == .dynamic and b.ty.kind != .dynamic and b.ty.kind != .unknown) {
                b.ty = vi0.ty;
                continue;
            }
            // A `None` parameter that the body sets to a value: optional.
            if (vi0.ty.kind == .optional and b.ty.kind == .none) {
                b.ty = vi0.ty;
                continue;
            }
            if (vi0.ty.kind == .optional and b.ty.kind != .optional) {
                if (vi0.ty.elem) |pay| {
                    if (pay.eql(b.ty)) {
                        b.ty = vi0.ty;
                        continue;
                    }
                }
            }
        }
        if (!collectionHasUnknown(self, b.ty)) continue;
        const vi = scope.vars.get(b.name) orelse continue;
        if (collectionHasUnknown(self, vi.ty)) continue;
        b.ty = vi.ty;
        if (bi < fd.params.len) {
            if (fd.params[bi].default) |d| d.type_id = self.tid(vi.ty);
        }
    }


    self.instances.items[slot_index].params = bindings;
    self.instances.items[slot_index].ret = placeholder_ret;
    eff_ok = true;
    return .{ .ret = placeholder_ret, .name = mangled };
}

/// True when `t` is a collection (list/set/dict) whose element (or key/value)
/// types are still unknown — i.e. it came from an empty constructor/literal
/// and needs usage-based resolution.
pub fn collectionHasUnknown(self: *Monomorphizer, t: *Type) bool {
    _ = self;
    switch (t.kind) {
        .list, .set => return t.elem == null or t.elem.?.kind == .unknown,
        .dict => return (t.key == null or t.key.?.kind == .unknown) or
            (t.elem == null or t.elem.?.kind == .unknown),
        else => return false,
    }
}

/// Merge two collection-element types during monomorphization. Mirrors
/// typechecker.unifyElem: identical/numeric types collapse to one concrete
/// type, `unknown` yields the other side, and genuinely heterogeneous element
/// types unify to the dynamic value type (`ZyAny`) instead of erroring.
/// Objects of the classes in `t` may end in a dynamic value
/// (`Monomorphizer.boxed_classes`): its own, an optional's, a hierarchy's,
/// a container's items.
pub fn noteBoxed(self: *Monomorphizer, t: *Type) MonoError!void {
    return noteBoxedImpl(self, t, true);
}

/// Like `noteBoxed`, but skips blindly marking all `fn_values` boxed when `.func`
/// appears: used where callers already record the exact boxed function node/variable.
pub fn noteBoxedClasses(self: *Monomorphizer, t: *Type) MonoError!void {
    return noteBoxedImpl(self, t, false);
}

fn noteBoxedImpl(self: *Monomorphizer, t: *Type, box_all_fns: bool) MonoError!void {
    switch (t.kind) {
        .instance => if (!t.is_class_ref) {
            if (t.is_polymorphic) {
                for (self.polySubclasses(t.class_name)) |sc| try self.boxed_classes.put(self.arena, sc, {});
            } else try self.boxed_classes.put(self.arena, t.class_name, {});
        } else if (self.classes.contains(t.class_name) and !@import("../desugar/classes.zig").aliased_classes.contains(t.class_name)) {
            // A class held as a value of any type (`registry[name] = cls`):
            // it, or any class derived from it, may be called to build an
            // object, so each has its constructor by value. (Not one a
            // module's alias takes, `alias = C`: held by the alias, which
            // may hold others, it is a value where the alias is read as one
            // or called with no class fixed, `walkIdentifierExpr`.)
            var it = self.classes.keyIterator();
            while (it.next()) |cn| if (!self.inactive_classes.contains(cn.*) and self.isSubclassOf(cn.*, t.class_name)) {
                if (trace_dyn and !self.class_values.contains(cn.*)) mono.dbgPrint("zy: class value {s} (held as a value of any type, {s}) in {s}\n", .{ cn.*, t.class_name, self.cur_mangled });
                try self.class_values.put(self.arena, cn.*, {});
                try self.noteClassValSite(cn.*);
            };
        },
        .optional, .list, .set => if (t.elem) |e| try noteBoxedImpl(self, e, box_all_fns),
        .dict => {
            if (t.key) |k| try noteBoxedImpl(self, k, box_all_fns);
            if (t.elem) |e| try noteBoxedImpl(self, e, box_all_fns);
        },
        .tuple => for (t.tuple_elems) |e| try noteBoxedImpl(self, e, box_all_fns),
        .closure_union => for (t.union_members) |m| try noteBoxedImpl(self, m, box_all_fns),
        .func => if (box_all_fns) {
            if (mono.show_passes and !self.all_fn_values_boxed) mono.dbgPrint("zy: all_fn_values_boxed from noteBoxed(.func) in {s}\n", .{self.cur_mangled});
            self.fn_boxed = true;
            self.all_fn_values_boxed = true;
        },
        else => {},
    }
}

pub fn unifyElem(self: *Monomorphizer, a: *Type, b: *Type) MonoError!*Type {
    const r = try unifyElemInner(self, a, b);
    if (r.kind == .dynamic) {
        try noteBoxed(self, a);
        try noteBoxed(self, b);
    }
    return r;
}

/// Like `unifyElem`, without blindly marking all `fn_values` boxed when `.func`
/// widens to `.dynamic`: callers record the exact `.func` AST nodes instead.
pub fn unifyElemClasses(self: *Monomorphizer, a: *Type, b: *Type) MonoError!*Type {
    const r = try unifyElemInner(self, a, b);
    if (r.kind == .dynamic) {
        try noteBoxedClasses(self, a);
        try noteBoxedClasses(self, b);
    }
    return r;
}

fn unifyElemInner(self: *Monomorphizer, a: *Type, b: *Type) MonoError!*Type {
    if (a.kind == .dynamic or b.kind == .dynamic) return self.store.mkDynamic();
    if (a.kind == .unknown) return b;
    if (b.kind == .unknown) return a;
    if (a.eql(b)) return a;
    if (a.kind == .func and b.kind == .func and a.ret == null and b.ret == null) return self.store.mkFunc();
    // Arrays of `math` of two dtypes or ranks: the promoted one (ndMerge).
    if (try ndMerge(self, a, b)) |t| return t;
    // `T` y `None` unifican en `?T`, que es lo que Python tiene ahí: una
    // función que devuelve el objeto o `None`, una lista con huecos. Sin esto
    // caían al valor dinámico, que no sabe guardar un objeto.
    if (a.kind == .none and b.kind != .none) return self.store.mkOptional(b);
    if (b.kind == .none and a.kind != .none) return self.store.mkOptional(a);
    if (a.kind == .optional and b.kind != .optional and a.elem != null and a.elem.?.eql(b)) return a;
    if (b.kind == .optional and a.kind != .optional and b.elem != null and b.elem.?.eql(a)) return b;
    // Un entero y un float (o un bool y un número) en la misma colección: en
    // Python cada elemento guarda lo suyo (`[1, 2.5]` imprime `[1, 2.5]`), así
    // que el elemento es dinámico. Del mismo tipo con distinto ancho, sí se
    // ensancha (no cambia nada observable).
    if (a.isNumeric() and b.isNumeric()) {
        if (a.kind != b.kind) return self.store.mkDynamic();
        return widen(self, a, b);
    }
    // Dos colecciones de la misma clase unifican por dentro: `["b"]` y `[]`
    // dan `list[str]`, no un valor dinámico. Sin esto, un dict literal con una
    // lista vacía entre sus valores dejaba el valor como `ZyAny`, que ni
    // siquiera se puede recorrer.
    if (a.kind == b.kind) {
        switch (a.kind) {
            .list, .set => if (a.var_tuple == b.var_tuple) {
                const ae = a.elem orelse return b;
                const be = b.elem orelse return a;
                const e = try unifyElem(self, ae, be);
                return if (a.kind == .set) self.store.mkSet(e) else if (a.var_tuple) self.store.mkVarTuple(e) else self.store.mkList(e);
            },
            .dict => {
                const ak = a.key orelse return b;
                const bk = b.key orelse return a;
                const ae = a.elem orelse return b;
                const be = b.elem orelse return a;
                return self.store.mkDict(try unifyElem(self, ak, bk), try unifyElem(self, ae, be));
            },
            // Dos tuplas de la misma longitud unifican **posición a
            // posición**: `("push", 3)` y `("op", "+")` dan
            // `tuple[str, dinámico]`, que es lo que Python tiene ahí. Sin
            // esto, la lista se quedaba con el tipo de la primera y la
            // segunda no compilaba.
            .tuple => {
                if (a.tuple_elems.len == b.tuple_elems.len) {
                    const elems = try self.arena.alloc(*Type, a.tuple_elems.len);
                    for (a.tuple_elems, b.tuple_elems, 0..) |ae, be, i| {
                        elems[i] = try unifyElem(self, ae, be);
                    }
                    return self.store.mkTuple(elems);
                }
            },
            else => {},
        }
    }
    // Tuples of other lengths, or one of fixed items and one of any length:
    // a tuple of any length.
    if (try tupleOfAnyLength(self, a, b)) |t| return t;
    // Related class instances unify to a polymorphic instance of their nearest
    // common base, lowered to a tagged union with virtual dispatch: each
    // method called on it routes to the concrete `Sub_method` functions
    // (`dispatchPoly`).
    // (Classes of the program: a runtime object of one generic type with
    // two element types, two tasks with results of two types, is a value
    // of no fixed type.)
    if (a.kind == .instance and b.kind == .instance and
        !a.is_class_ref and !b.is_class_ref and self.classes.contains(a.class_name) and self.classes.contains(b.class_name))
    {
        if (commonBase(self, a.class_name, b.class_name)) |base| return polyInstance(self, base);
    }
    if (try unifyClosures(self, a, b)) |u| return u;
    return self.store.mkDynamic();
}

/// Unify two closures or closure_unions into a closed-set tagged union
/// (`__ZyClosU<id>`) when every member is a plain positional closure (no
/// `*args`/`**kwargs`/`kw_only`, not async/generator) and the union stays
/// bounded (<= 16 variants). Returns null to fall back to `dynamic`.
pub fn unifyClosures(self: *Monomorphizer, a: *Type, b: *Type) MonoError!?*Type {
    if ((a.kind != .closure and a.kind != .closure_union) or
        (b.kind != .closure and b.kind != .closure_union)) return null;
    const isPlain = struct {
        fn ok(c: *Type) bool {
            if (c.kind != .closure or c.closure_id == 0) return false;
            const ln = c.lambda_node orelse return false;
            const node: *Node = @ptrCast(@alignCast(ln));
            return switch (node.kind) {
                .lambda_expr => true,
                .function_def => !node.data.function_def.is_async and !node.data.function_def.is_generator,
                else => false,
            };
        }
    }.ok;
    var seen_ids: [16]usize = undefined;
    var n_seen: usize = 0;
    const inputs = [_]*Type{ a, b };
    for (inputs) |t| {
        const sub: []const *Type = if (t.kind == .closure_union) t.union_members else &.{t};
        for (sub) |c| {
            if (!isPlain(c)) return null;
            var dup = false;
            for (seen_ids[0..n_seen]) |sid| if (sid == c.closure_id) {
                dup = true;
                break;
            };
            if (!dup) {
                if (n_seen >= seen_ids.len) return null;
                seen_ids[n_seen] = c.closure_id;
                n_seen += 1;
            }
        }
    }
    return try self.store.mkClosureUnion(&inputs);
}

/// Two tuples of which at least one is not of the other's fixed length (of
/// other lengths, or one of any length, `Type.var_tuple`): the tuple of any
/// length of the items of both. Null when they are not two such tuples.
pub fn tupleOfAnyLength(self: *Monomorphizer, a: *Type, b: *Type) MonoError!?*Type {
    const isTup = struct {
        fn f(t: *Type) bool {
            return t.kind == .tuple or (t.kind == .list and t.var_tuple);
        }
    }.f;
    if (!isTup(a) or !isTup(b)) return null;
    if (a.kind == .tuple and b.kind == .tuple and a.tuple_elems.len == b.tuple_elems.len) return null;
    var elem: ?*Type = null;
    for ([_]*Type{ a, b }) |t| {
        const items: []const *Type = if (t.kind == .tuple) t.tuple_elems else if (t.elem) |e| &.{e} else &.{};
        for (items) |e| elem = if (elem) |cur| try unifyElem(self, cur, e) else e;
    }
    return try self.store.mkVarTuple(elem orelse try self.store.mkUnknown());
}

/// Nearest common ancestor of two classes (or null). Walks `a`'s MRO and
/// returns the first class that also appears in `b`'s MRO.
pub fn commonBase(self: *Monomorphizer, a_name: []const u8, b_name: []const u8) ?[]const u8 {
    const a_order = self.mro(a_name);
    for (a_order) |anc| {
        if (self.isSubclassOf(b_name, anc)) return anc;
    }
    return null;
}

/// A value that may be an object of `base` or of any of its subclasses:
/// the tagged union `__ZyPoly_<base>` (its base recorded, so codegen emits
/// it). The union itself prints through `__str__`/`__repr__`
/// (`__zy_str_m`/`__zy_repr_m`), so those two are dispatched from it; every
/// other method only when a call dispatches it (`dispatchPoly`).
pub fn polyInstance(self: *Monomorphizer, base: []const u8) MonoError!*Type {
    try dispatchPoly(self, base, "__str__");
    try dispatchPoly(self, base, "__repr__");
    // (And `__lt__`, by which the runtime sorts them: `__zy_lt_m`.)
    try dispatchPoly(self, base, "__lt__");
    try self.poly_bases.put(base, {});
    return self.store.mkPolyInstance(base);
}

/// `method` called on a value of `base`'s hierarchy (`__ZyPoly_<base>`):
/// its dispatcher calls `Sub_method` of each class of the hierarchy that has
/// one (own or inherited), so each is specialized here, bound to that
/// class's objects. Only what something dispatches: a method of the
/// hierarchy nobody calls on such a value is not specialized for it. The
/// pair is kept (`poly_dispatch`) for the passes that type the value from
/// what an earlier one learned.
pub fn dispatchPoly(self: *Monomorphizer, base: []const u8, method: []const u8) MonoError!void {
    // The constructor is only ever invoked at real construction sites (with
    // concrete argument types); specializing it here with `unknown` args
    // would poison the resolved field types.
    if (std.mem.eql(u8, method, "__init__")) return;
    const key = try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ base, method });
    if (self.hier_done.get(key)) |made| {
        // Whoever holds the value reads what they return.
        for (made) |mn| try self.noteDep('r', self.method_hint_keys.get(mn) orelse mn);
        return;
    }
    try self.poly_dispatch.put(self.arena, key, .{ .base = base, .method = method });
    var made = std.ArrayList([]const u8).empty;
    for (self.class_order.items) |cn| {
        if (!self.isSubclassOf(cn, base)) continue;
        // (A class whose class statement has not run has no objects: a
        // module's code only an import nothing reached runs. If it runs
        // later, the full pass that follows dispatches again.)
        if (self.inactive_classes.contains(cn)) continue;
        const m = classesMod.classMethod(self, cn, method) orelse continue;
        // Bind unknown arg types; bodies that need concrete arg types
        // were already specialized at their real call sites.
        var args = std.ArrayList(*Type).empty;
        const f = m.data.function_def;
        const implicit_self: usize = if (classesMod.isStaticDef(f)) 0 else 1;
        var i: usize = implicit_self;
        while (i < f.params.len) : (i += 1) {
            try args.append(self.arena, try self.store.mkUnknown());
        }
        const saved_diag = self.diag;
        // (A classmethod's receiver is the class.)
        const recv = if (classesMod.hasDecorator(f.decorators, "classmethod")) try self.store.mkClassRef(cn) else try self.store.mkInstance(cn);
        const mn = classesMod.specializeMethodNamed(self, cn, m, recv, args.items, 0, 0) catch {
            self.diag = saved_diag;
            continue;
        };
        try made.append(self.arena, mn);
    }
    try self.hier_done.put(self.arena, key, made.items);
}

/// `+ - * /` of a float32 with a float32, an int or a float literal: a
/// float32, computed in float32 (as C and math arrays do; a float64 value
/// on either side makes it float64). The monomorphizer types it and codegen
/// emits it by this one rule.
pub fn f32Arith(op: ast.BinOp, left: *Node, right: *Node, lt: *Type, rt: *Type) bool {
    if (op != .add and op != .sub and op != .mul and op != .div) return false;
    const l32 = lt.kind == .float and lt.float.bits == 32;
    const r32 = rt.kind == .float and rt.float.bits == 32;
    if (!l32 and !r32) return false;
    const lok = l32 or (lt.kind == .int and !lt.is_class_ref) or (lt.kind == .float and ast.isFloatLiteral(left));
    const rok = r32 or (rt.kind == .int and !rt.is_class_ref) or (rt.kind == .float and ast.isFloatLiteral(right));
    return lok and rok;
}

pub fn widen(self: *Monomorphizer, a: *Type, b: *Type) *Type {
    if (a.kind == .float or b.kind == .float) {
        const bits = @max(
            if (a.kind == .float) a.float.bits else 32,
            if (b.kind == .float) b.float.bits else 32,
        );
        return self.store.mkFloat(bits) catch a;
    }
    const signed = a.int.signed or b.int.signed;
    const bits = @max(a.int.bits, b.int.bits);
    return self.store.mkInt(bits, signed) catch a;
}

pub fn ndMerge(self: *Monomorphizer, a: *Type, b: *Type) MonoError!?*Type {
    const arrmod = @import("../stdlib/arrays.zig");
    const x = arrmod.ndOf(a) orelse return null;
    const y = arrmod.ndOf(b) orelse return null;
    if (x.dtype == y.dtype and x.ndim == y.ndim) return null;
    const d = arrmod.Dtype.promote(x.dtype, y.dtype);
    const n: u8 = if (x.ndim == y.ndim) x.ndim else arrmod.DYN;
    return try arrmod.ndType(self.store, .{ .dtype = d, .ndim = n });
}

/// Unify the declared type of a variable with a newly assigned value type.
/// Mirrors typechecker.unifyAssign: identical types pass through, numerics
/// promote, and None/optional combine into ?T. Returns null if incompatible.
pub fn unifyAssign(self: *Monomorphizer, existing: *Type, value: *Type) MonoError!?*Type {
    const r = try unifyAssignInner(self, existing, value);
    // (No type that takes both: its callers hold either as a dynamic value.)
    if (r == null or r.?.kind == .dynamic) {
        try noteBoxedClasses(self, existing);
        try noteBoxedClasses(self, value);
    }
    return r;
}

fn unifyAssignInner(self: *Monomorphizer, existing: *Type, value: *Type) MonoError!?*Type {
    // Type variables on either side (`xs = []` again, with `xs` already a
    // `list[str]`) are bound by the other: both are the same variable.
    const tr = @import("types_resolve/type_rules.zig");
    _ = tr.bindHoles(value, existing);
    _ = tr.bindHoles(existing, value);
    if (existing.eql(value)) return existing;
    // Two different functions in one variable: a function value that may be
    // either (an unnamed `func`).
    if (existing.kind == .func and value.kind == .func and existing.ret == null and value.ret == null) return try self.store.mkFunc();
    // Asignar un valor dinámico a una variable la vuelve dinámica: en Python el
    // nombre guarda lo que le den, y lo que viene de un contenedor heterogéneo
    // (o de `json.loads`) no tiene otro tipo que ése.
    if (value.kind == .dynamic or existing.kind == .dynamic) {
        if (trace_dyn) mono.dbgPrint("zy: unify {s} with {s} -> dynamic\n", .{ @tagName(existing.kind), @tagName(value.kind) });
        return self.store.mkDynamic();
    }

    if (existing.kind == .none and value.kind == .none) return existing;
    // A class or None (`Enum = None`, then `class Enum`): a class is no
    // object to point to, so the variable holds either as a value.
    const isClassRef = struct {
        fn f(t: *Type) bool {
            const p = if (t.kind == .optional) (t.elem orelse return false) else t;
            return p.kind == .instance and p.is_class_ref;
        }
    }.f;
    if ((isClassRef(existing) or isClassRef(value)) and
        (existing.kind == .none or value.kind == .none or existing.kind == .optional or value.kind == .optional))
        return self.store.mkDynamic();
    // Arrays of `math` of two dtypes or ranks (`self.mu_eq` float32 on one
    // path, float64 on another): the promoted dtype, of any rank when the
    // ranks differ; the value converted when stored (__arr_nd_conv).
    if (try ndMerge(self, existing, value)) |t| return t;
    if (existing.kind == .optional or value.kind == .optional or
        existing.kind == .none or value.kind == .none)
    {
        const ea: ?*Type = if (existing.kind == .optional) existing.elem else if (existing.kind == .none) null else existing;
        const va: ?*Type = if (value.kind == .optional) value.elem else if (value.kind == .none) null else value;
        const payload = ea orelse va;
        if (payload) |p| {
            if (ea != null and va != null and !ea.?.eql(va.?)) {
                if (try ndMerge(self, ea.?, va.?)) |t| return try self.store.mkOptional(t);
                if (try unifyClosures(self, ea.?, va.?)) |u| return try self.store.mkOptional(u);
                if (ea.?.isNumeric() and va.?.isNumeric()) {
                    const num = if (ea.?.kind == .float or va.?.kind == .float)
                        try self.store.mkFloat(64)
                    else
                        ea.?;
                    return try self.store.mkOptional(num);
                }
                return null;
            }
            return try self.store.mkOptional(p);
        }
        return try self.store.mkNone();
    }

    // Un entero y un float **no** unifican ensanchando: en Python el nombre
    // guarda lo que le dieron, así que `r = 6` imprime `6` y `r = 0.5` imprime
    // `0.5`. Ensanchar a float haría que el primero imprimiera `6.0`, que es una
    // divergencia silenciosa. El valor dinámico guarda cada uno como es.
    //
    // Solo cuando los dos son enteros se ensancha por anchura, que ahí no hay
    // nada observable que cambie.
    if (existing.kind == .int and value.kind == .float) return self.store.mkDynamic();
    if (existing.kind == .float and value.kind == .int) return self.store.mkDynamic();
    // A tuple of fixed items and a tuple of any length (`header = ()`, then
    // `pos, header = rule(...)` with a `tuple[str, ...]`): the tuple of any
    // length, when the items fit.
    // (A tuple of any length marked as one: `tupleOfAnyLength` below.)
    if ((existing.kind == .tuple and value.kind == .list and !value.var_tuple and value.fixed_len == null and value.elem != null) or
        (value.kind == .tuple and existing.kind == .list and !existing.var_tuple and existing.fixed_len == null and existing.elem != null))
    {
        const fixed = if (existing.kind == .tuple) existing else value;
        const any_len = if (existing.kind == .tuple) value else existing;
        for (fixed.tuple_elems) |e| if (!e.eql(any_len.elem.?)) return self.store.mkDynamic();
        return any_len;
    }
    // Tuples of other lengths (`key = args; key += mark`): a tuple of any
    // length, of the items of both.
    if (try tupleOfAnyLength(self, existing, value)) |t| return t;
    if (existing.isNumeric() and value.isNumeric()) {
        return if (existing.kind == .float or value.kind == .float)
            try self.store.mkFloat(64)
        else
            existing;
    }
    // Two lists, sets or dicts: one of the items of both (`parts` that gets
    // `bytes` and then anything).
    if (existing.kind == value.kind and existing.fixed_len == null and value.fixed_len == null and existing.var_tuple == value.var_tuple) switch (existing.kind) {
        .list => {
            const e = try unifyElem(self, existing.elem orelse return null, value.elem orelse return null);
            return if (existing.var_tuple) try self.store.mkVarTuple(e) else try self.store.mkList(e);
        },
        .set => return try self.store.mkSet(try unifyElem(self, existing.elem orelse return null, value.elem orelse return null)),
        .dict => return try self.store.mkDict(
            try unifyElem(self, existing.key orelse return null, value.key orelse return null),
            try unifyElem(self, existing.elem orelse return null, value.elem orelse return null),
        ),
        else => {},
    };
    if (try unifyClosures(self, existing, value)) |u| return u;
    return null;
}

/// Combine the accumulated return type of a function/method body with a new
/// `return <expr>` type. Handles void seeding, numeric promotion, and
/// None/optional widening (so `return None` + `return v` yields `?T`, which
/// is what the iterator protocol's `__next__` relies on).
pub fn unifyReturn(self: *Monomorphizer, acc: *Type, rt: *Type) MonoError!*Type {
    // (A `return v` of what is not known yet: the function returns a value,
    // not nothing; not known yet either, until another return or pass
    // knows it.)
    if (rt.kind == .unknown) return if (acc.kind == .void) rt else acc;
    // (What a return not known yet left: the one known now.)
    if (acc.kind == .void or acc.kind == .unknown) return rt;
    if (acc.eql(rt)) return acc;
    if (try unifyAssign(self, acc, rt)) |u| return u;
    if (acc.isNumeric() and rt.isNumeric()) return widen(self, acc, rt);
    // Tipos que no se unen (`return "a"` y `return 1`): en Python la función
    // devuelve cualquiera de los dos, así que el resultado es dinámico.
    if (acc.kind != .unknown and acc.kind != .none and rt.kind != .none) return try self.store.mkDynamic();
    return acc;
}

pub fn collectionMethodReturn(self: *Monomorphizer, recv: *Type, mname: []const u8, args: []const *Type) MonoError!?*Type {
    switch (recv.kind) {
        .tuple, .range => {
            if (std.mem.eql(u8, mname, "count") or std.mem.eql(u8, mname, "index"))
                return try self.store.mkInt(64, true);
            return null;
        },
        .list => {
            if (std.mem.eql(u8, mname, "sort") or std.mem.eql(u8, mname, "reverse"))
                return try self.store.mkVoid();
            if (std.mem.eql(u8, mname, "append") or std.mem.eql(u8, mname, "insert"))
                return try self.store.mkVoid();
            if (std.mem.eql(u8, mname, "extend") or std.mem.eql(u8, mname, "remove") or
                std.mem.eql(u8, mname, "clear"))
                return try self.store.mkVoid();
            if (std.mem.eql(u8, mname, "index") or std.mem.eql(u8, mname, "count"))
                return try self.store.mkInt(64, true);
            // `pop()`/`pop(i)` return an element; `copy()` returns a new list of
            // the same element type (Python list semantics).
            if (std.mem.eql(u8, mname, "pop"))
                return recv.elem orelse try self.store.mkUnknown();
            if (std.mem.eql(u8, mname, "copy"))
                return try self.store.mkList(recv.elem orelse try self.store.mkUnknown());
            // `collections.deque`.
            if (std.mem.eql(u8, mname, "appendleft") or std.mem.eql(u8, mname, "extendleft") or
                std.mem.eql(u8, mname, "rotate"))
                return try self.store.mkVoid();
            if (std.mem.eql(u8, mname, "popleft"))
                return recv.elem orelse try self.store.mkUnknown();
            return null;
        },
        .dict => {
            // (Values of no type yet: once the types are settled, of any
            // type, as the dict of them holds them.)
            const vt0 = recv.elem orelse try self.store.mkUnknown();
            const vt = if (vt0.kind == .unknown and self.unknown_dynamic) try self.store.mkDynamic() else vt0;
            // get(k) -> ?V (None on miss). get(k, default) -> V unified with the
            // default's type (never optional, mirroring Python: the default is
            // returned on a miss, so the result is non-None unless `default`
            // itself is None). When V is unknown (e.g. empty dict literal),
            // fall back to the default's type so expressions like
            // `d.get(k, 0) + 1` type-check.
            if (std.mem.eql(u8, mname, "get")) {
                if (args.len >= 2) {
                    const dt = args[1];
                    if (vt.kind == .unknown) return dt;
                    if (dt.kind == .none) return try self.store.mkOptional(vt);
                    // A default of another kind (`d.get(k, "none")` on ints):
                    // either one, dynamic.
                    // (An int and a float are either too: each prints as
                    // it is, `inf` and `3`.)
                    if (dt.kind != .unknown and vt.kind != .dynamic and !dt.eql(vt) and !(dt.isNumeric() and vt.isNumeric() and (dt.kind == .float) == (vt.kind == .float)))
                        return try self.store.mkDynamic();
                    return vt;
                }
                return try self.store.mkOptional(vt);
            }
            // setdefault(k, default) -> V (or the default's type when V unknown).
            if (std.mem.eql(u8, mname, "setdefault")) {
                if (args.len >= 2 and vt.kind == .unknown) return args[1];
                return vt;
            }
            if (std.mem.eql(u8, mname, "pop")) {
                if (args.len >= 2 and vt.kind == .unknown) return args[1];
                // `d.pop(k, default)`: the value or the default (`None`
                // gives an optional, another type a dynamic value).
                if (args.len >= 2) return unifyElem(self, vt, args[1]);
                return vt;
            }
            if (std.mem.eql(u8, mname, "contains"))
                return try self.store.mkBool();
            if (std.mem.eql(u8, mname, "update") or std.mem.eql(u8, mname, "clear"))
                return try self.store.mkVoid();
            // `collections.Counter` y `OrderedDict`.
            if (std.mem.eql(u8, mname, "subtract") or std.mem.eql(u8, mname, "move_to_end"))
                return try self.store.mkVoid();
            if (std.mem.eql(u8, mname, "most_common")) {
                var pair = [_]*Type{ recv.key orelse try self.store.mkUnknown(), vt };
                return try self.store.mkList(try self.store.mkTuple(try self.arena.dupe(*Type, pair[0..])));
            }
            if (std.mem.eql(u8, mname, "elements"))
                return try self.store.mkList(recv.key orelse try self.store.mkUnknown());
            if (std.mem.eql(u8, mname, "total"))
                return vt;
            // copy() -> a fresh dict of the same key/value types.
            if (std.mem.eql(u8, mname, "copy"))
                return try self.store.mkDict(
                    recv.key orelse try self.store.mkUnknown(),
                    recv.elem orelse try self.store.mkUnknown(),
                );
            // popitem() / OrderedDict's popitem(last=False): a (key, value) pair.
            if (std.mem.eql(u8, mname, "popitem")) {
                var pair = [_]*Type{ recv.key orelse try self.store.mkUnknown(), vt };
                return try self.store.mkTuple(try self.arena.dupe(*Type, pair[0..]));
            }
            // The views: live, of what the dict holds (`ZyDictView`).
            for ([_][]const u8{ "keys", "values", "items" }) |vn| if (std.mem.eql(u8, mname, vn))
                return try self.store.mkDictView(try std.fmt.allocPrint(self.arena, "dict_{s}", .{vn}), recv.key orelse try self.store.mkUnknown(), recv.elem orelse try self.store.mkUnknown());
            return null;
        },
        .set => {
            const elem = recv.elem orelse try self.store.mkUnknown();
            if (std.mem.eql(u8, mname, "add") or std.mem.eql(u8, mname, "remove") or
                std.mem.eql(u8, mname, "discard") or std.mem.eql(u8, mname, "clear"))
                return try self.store.mkVoid();
            if (std.mem.eql(u8, mname, "contains") or std.mem.eql(u8, mname, "issubset") or
                std.mem.eql(u8, mname, "issuperset") or std.mem.eql(u8, mname, "isdisjoint"))
                return try self.store.mkBool();
            // pop() -> an element.
            if (std.mem.eql(u8, mname, "pop")) return elem;
            // Methods that return a fresh set; union / symmetric_difference
            // widen to the unified element type across all operands.
            if (std.mem.eql(u8, mname, "union") or std.mem.eql(u8, mname, "symmetric_difference")) {
                var ue = elem;
                for (args) |a| {
                    const ae = @import("types_resolve/expr_containers.zig").iterElemMono(self, a);
                    if (ae.kind != .unknown and ae.kind != .void) ue = try unifyElem(self, ue, ae);
                }
                return try self.store.mkSet(ue);
            }
            if (std.mem.eql(u8, mname, "copy") or std.mem.eql(u8, mname, "intersection") or
                std.mem.eql(u8, mname, "difference"))
                return try self.store.mkSet(elem);
            return null;
        },
        .bytes, .bytearray => return bytesMethodType(self, recv, mname),
        else => return null,
    }
}

/// Type of a built-in module member (`math.sqrt(x)`, `math.pi`).
pub fn stdlibType(self: *Monomorphizer, mem: stdlib.Member, args: []const *Type) MonoError!*Type {
    return try stdlib.retType(self.store, mem.ret, mem.obj_type, args);
}

/// Type of a method call on a built-in object (`h.hexdigest()`).
pub fn stdlibObjMethodType(self: *Monomorphizer, m: stdlib.ObjMethod, args: []const *Type) MonoError!*Type {
    return try stdlib.retType(self.store, m.ret, m.obj_type, args);
}

/// Type of an attribute of a built-in object (`d.year`).
pub fn stdlibObjAttrType(self: *Monomorphizer, a: stdlib.ObjAttr) MonoError!*Type {
    return stdlib.retType(self.store, a.ret, a.obj_type, &.{});
}

/// El tipo de un método de `bytes` / `bytearray` (codegen/call.zig,
/// `emitBytesMethod`): lo binario vuelve con el tipo del receptor.
pub fn bytesMethodType(self: *Monomorphizer, recv: *Type, mname: []const u8) MonoError!?*Type {
    const eq = std.mem.eql;
    const same = [_][]const u8{ "upper", "lower", "swapcase", "capitalize", "title", "replace", "strip", "lstrip", "rstrip", "center", "ljust", "rjust", "zfill", "removeprefix", "removesuffix", "expandtabs", "join", "copy", "translate" };
    for (same) |m| if (eq(u8, mname, m)) return recv;
    const bools = [_][]const u8{ "isalpha", "isalnum", "isdigit", "isspace", "isascii", "islower", "isupper", "istitle", "startswith", "endswith" };
    for (bools) |m| if (eq(u8, mname, m)) return try self.store.mkBool();
    const ints = [_][]const u8{ "count", "find", "rfind", "index", "rindex", "pop" };
    for (ints) |m| if (eq(u8, mname, m)) return try self.store.mkInt(64, true);
    if (eq(u8, mname, "split") or eq(u8, mname, "rsplit") or eq(u8, mname, "splitlines")) return try self.store.mkList(recv);
    if (eq(u8, mname, "partition") or eq(u8, mname, "rpartition")) {
        const trio = try self.store.arena.alloc(*Type, 3);
        trio[0] = recv;
        trio[1] = recv;
        trio[2] = recv;
        return try self.store.mkTuple(trio);
    }
    if (eq(u8, mname, "decode") or eq(u8, mname, "hex")) return try self.store.mkString();
    const voids = [_][]const u8{ "append", "extend", "insert", "remove", "clear", "reverse" };
    for (voids) |m| if (eq(u8, mname, m)) return try self.store.mkVoid();
    return null;
}

/// Los métodos de `str` que también tiene `bytes`, y qué dan.
pub const BytesRet = enum { bytes, boolean, int };
pub fn bytesMethodKind(m: []const u8) ?BytesRet {
    const as_bytes = [_][]const u8{ "upper", "lower", "strip", "lstrip", "rstrip", "replace", "title", "capitalize", "swapcase", "zfill", "ljust", "rjust", "center" };
    for (as_bytes) |x| if (std.mem.eql(u8, m, x)) return .bytes;
    const as_bool = [_][]const u8{ "startswith", "endswith", "isdigit", "isalpha", "isalnum", "isspace", "islower", "isupper" };
    for (as_bool) |x| if (std.mem.eql(u8, m, x)) return .boolean;
    const as_int = [_][]const u8{ "find", "rfind", "index", "rindex", "count" };
    for (as_int) |x| if (std.mem.eql(u8, m, x)) return .int;
    return null;
}

pub fn builtinReturnType(self: *Monomorphizer, name: []const u8, args: []const *Type) MonoError!?*Type {
    // `await x` (el parser lo escribe `__zy_await(x)`): lo que da `x`.
    if (std.mem.eql(u8, name, "__zy_await")) {
        if (args.len != 1) return try self.store.mkUnknown();
        // Una corrutina o una tarea: lo que dan.
        if (args[0].kind == .instance and args[0].elem != null) return args[0].elem.?;
        return args[0];
    }
    // `asyncio.create_task(corrutina)`: una tarea que da lo mismo.
    if (std.mem.eql(u8, name, "__zy_asyncio_create_task")) {
        if (args.len == 1 and args[0].kind == .instance and args[0].elem != null)
            return try self.store.mkAioValue("__ZyTask", args[0].elem.?);
        return try self.store.mkUnknown();
    }
    // `asyncio.gather(a(), b())`: la lista de sus resultados.
    if (std.mem.eql(u8, name, "__zy_asyncio_gather")) return try self.store.mkList(try stdlib.gatherElem(self.store, args));
    // `copy.copy(o)` / `copy.deepcopy(o)` with `o` of a class that has
    // `__copy__` / `__deepcopy__(memo)`: that method makes the copy, as the
    // copy module does (codegen calls it).
    if ((std.mem.eql(u8, name, "__zy_copy_copy") or std.mem.eql(u8, name, "__zy_copy_deepcopy_memo")) and args.len >= 1 and
        args[0].kind == .instance and !args[0].is_class_ref)
    {
        const deep = std.mem.eql(u8, name, "__zy_copy_deepcopy_memo");
        const classes = @import("classes.zig");
        if (classes.classMethod(self, args[0].class_name, if (deep) "__deepcopy__" else "__copy__")) |m| {
            const dyn = try self.store.mkDynamic();
            const memo = [_]*Type{try self.store.mkDict(dyn, dyn)};
            _ = try classes.specializeOnReceiver(self, args[0].class_name, m, args[0], if (deep) memo[0..] else &.{}, 0, 0);
        }
    }
    if (stdlib.findSymbol(name)) |mem| return try stdlibType(self, mem, args);
    // Reflexión (codegen/reflect.zig): lo que da un atributo por nombre se
    // sabe en ejecución; los diccionarios de atributos y de variables son
    // `dict[str, dinámico]`.
    if (std.mem.eql(u8, name, "getattr") or std.mem.eql(u8, name, "eval")) return try self.store.mkDynamic();
    if (std.mem.eql(u8, name, "exec")) return try self.store.mkVoid();
    // `compile(src, filename, mode)`: the source, checked.
    if (std.mem.eql(u8, name, "__zy_compile")) return try self.store.mkString();
    if (std.mem.eql(u8, name, "hasattr")) return try self.store.mkBool();
    if (std.mem.eql(u8, name, "setattr") or std.mem.eql(u8, name, "__zy_rawsetattr") or std.mem.eql(u8, name, "__zy_dictsetattr") or std.mem.eql(u8, name, "delattr") or std.mem.eql(u8, name, "__zy_dictdelattr")) return try self.store.mkVoid();
    // `__zy_own_or(o, "name", v)` (desugar `descriptors`): the object's own
    // value of that name, as `v`'s type, else `v`.
    if ((std.mem.eql(u8, name, "__zy_own_or") or std.mem.eql(u8, name, "__zy_own_keep")) and args.len == 3) return args[2];
    // `vars(obj)`: the object's own dict, a view of its attributes (codegen
    // `__zy_objdict`), held as a dynamic value.
    if (std.mem.eql(u8, name, "vars") and args.len == 1 and !(args[0].kind == .instance and args[0].is_class_ref))
        return try self.store.mkDynamic();
    if (std.mem.eql(u8, name, "vars") or std.mem.eql(u8, name, "globals") or std.mem.eql(u8, name, "locals"))
        return try self.store.mkDict(try self.store.mkString(), try self.store.mkDynamic());
    if (std.mem.eql(u8, name, "len")) return try self.store.mkInt(64, false);
    // `with` inside a generator (desugar `withInGenerators`): entering gives
    // what `__enter__` returns (or the manager); leaving gives nothing.
    if (std.mem.eql(u8, name, "__zy_wexit")) {
        if (args.len == 1 and args[0].kind == .instance and !args[0].is_class_ref) {
            if (classesMod.classMethod(self, args[0].class_name, "__exit__")) |m| {
                // As the plain `with` does: the exception (or None) in the
                // first two, None in the third.
                const np = m.data.function_def.params.len;
                const extra = if (np > 0) np - 1 else 0;
                const ats = try self.arena.alloc(*Type, extra);
                const exc_opt = try self.store.mkOptional(try self.store.mkInstance("__ZyExcVal"));
                for (ats, 0..) |*t, k| t.* = if (k < 2) exc_opt else try self.store.mkNone();
                try classesMod.specializeMethod(self, args[0].class_name, m, args[0], ats, 0, 0);
            }
        }
        return try self.store.mkVoid();
    }
    if (std.mem.eql(u8, name, "__zy_wenter") and args.len == 1) {
        if (args[0].kind == .instance and !args[0].is_class_ref) {
            if (classesMod.classMethod(self, args[0].class_name, "__enter__")) |m| {
                try classesMod.specializeMethod(self, args[0].class_name, m, args[0], &.{}, 0, 0);
                for (self.methods.items) |mi| {
                    if (std.mem.eql(u8, mi.class_name, args[0].class_name) and std.mem.eql(u8, mi.method_name, "__enter__")) return mi.ret;
                }
            }
        }
        return args[0];
    }
    // `object.__hash__(o)` (desugar): an int.
    if (std.mem.eql(u8, name, "__zy_objhash") and args.len == 1) return try self.store.mkInt(64, true);
    // `object.__new__(C)` inside a `__new__`: a bare instance of `C`.
    // (The program has objects of it: its dunders the runtime calls are
    // made, as for one its constructor builds.)
    if (std.mem.eql(u8, name, "__zy_rawnew") and args.len == 1 and args[0].kind == .instance) {
        if (self.classes.contains(args[0].class_name)) {
            try self.constructed.put(self.arena, args[0].class_name, {});
            try self.noteConstructedSite(args[0].class_name);
        }
        return try self.store.mkInstance(args[0].class_name);
    }
    // `object.__new__(cls)` with `cls` a class held as a value: an object
    // of a class known when it runs (TypeError when it is no class).
    if (std.mem.eql(u8, name, "__zy_rawnew") and args.len == 1)
        return try self.store.mkDynamic();
    // `ValueError("x")` as a value (stored, appended, raised later).
    if (@import("../excnames.zig").macroOf(name) != null and !self.classes.contains(name))
        return try self.store.mkInstance("__ZyExcVal");
    if (std.mem.eql(u8, name, "slice")) return try self.store.mkSlice();
    if (std.mem.eql(u8, name, "print")) return try self.store.mkVoid();
    if (std.mem.eql(u8, name, "open")) return try self.store.mkInstance("__ZyFile");
    if (std.mem.eql(u8, name, "int")) return try self.store.mkInt(64, true);
    if (std.mem.eql(u8, name, "float")) {
        // Of a value that may be an object: its `__float__` (or `__index__`).
        if (args.len == 1 and args[0].kind == .dynamic) {
            const ec = @import("types_resolve/expr_calls.zig");
            try ec.dynDunder(self, "__float__", 0, 0, 0);
            try ec.dynDunder(self, "__index__", 0, 0, 0);
        }
        return try self.store.mkFloat(64);
    }
    if (std.mem.eql(u8, name, "bool")) return try self.store.mkBool();
    // isinstance(obj, Cls) / issubclass(A, B): statically-resolved predicate.
    if (std.mem.eql(u8, name, "isinstance") or std.mem.eql(u8, name, "issubclass")) return try self.store.mkBool();
    if (std.mem.eql(u8, name, "str") or std.mem.eql(u8, name, "repr") or std.mem.eql(u8, name, "ascii")) return try self.store.mkString();
    // `type(x)`: a type object (one per type, compared by identity).
    if (std.mem.eql(u8, name, "type")) return try self.store.mkDynamic();
    if (std.mem.eql(u8, name, "abs")) {
        if (args.len == 1 and (args[0].isNumeric() or @import("../stdlib/arrays.zig").ndOf(args[0]) != null)) return args[0];
        if (args.len == 1 and args[0].kind == .dynamic) return args[0];
        return try self.store.mkInt(64, true);
    }
    // `divmod(a, b)`: two floats if either is a float, else two ints (as the
    // runtime's `__zy_divmod` gives them).
    if (std.mem.eql(u8, name, "divmod") and args.len == 2) {
        const fl = args[0].kind == .float or args[1].kind == .float;
        // (A value of any type: decided when it runs.)
        const dyn = args[0].kind == .dynamic or args[1].kind == .dynamic;
        const e = if (dyn) try self.store.mkDynamic() else if (fl) try self.store.mkFloat(64) else try self.store.mkInt(64, true);
        const els = try self.arena.alloc(*Type, 2);
        els[0] = e;
        els[1] = e;
        return try self.store.mkTuple(els);
    }
    // ord(s) -> int; chr(i) / bin / hex / oct -> str; id(x) -> int.
    if (std.mem.eql(u8, name, "ord") or std.mem.eql(u8, name, "id") or std.mem.eql(u8, name, "hash")) return try self.store.mkInt(64, true);
    if (std.mem.eql(u8, name, "chr") or std.mem.eql(u8, name, "bin") or
        std.mem.eql(u8, name, "hex") or std.mem.eql(u8, name, "oct")) return try self.store.mkString();
    if (std.mem.eql(u8, name, "bool")) return try self.store.mkBool();
    if (std.mem.eql(u8, name, "format")) return try self.store.mkString();
    if (std.mem.eql(u8, name, "callable") or std.mem.eql(u8, name, "hasattr")) return try self.store.mkBool();
    if (std.mem.eql(u8, name, "sum")) {
        // Of bools, with no start: an int (`0 + True + ...`).
        if (args.len == 1) {
            const e = types_resolve.iterElemMono(self, args[0]);
            if (e.kind == .bool) return try self.store.mkInt(64, true);
        }
        // De objetos: su `__add__` entre dos de ellos (el runtime lo usa).
        if (args.len >= 1) {
            const et = types_resolve.iterElemMono(self, args[0]);
            if (et.kind == .instance and !et.is_class_ref) if (classesMod.classMethod(self, et.class_name, "__add__")) |m| {
                const one = [_]*Type{et};
                try classesMod.specializeMethod(self, et.class_name, m, et, &one, 0, 0);
            };
        }
        // sum(it, start) -> start's type; sum(it) -> the element type.
        // `sum(listas, [])`: la lista vacía toma el tipo de las de dentro.
        if (args.len >= 2 and args[1].kind == .list and (args[1].elem == null or args[1].elem.?.kind == .unknown) and
            args[0].kind == .list and args[0].elem != null and args[0].elem.?.kind == .list) return args[0].elem.?;
        // Items of no fixed type: the sum is known only when it runs.
        if (args.len >= 1 and (args[0].kind == .dynamic or (args[0].elem != null and args[0].elem.?.kind == .dynamic)) and
            (args.len < 2 or args[1].kind != .instance)) return try self.store.mkDynamic();
        if (args.len >= 2) return args[1];
        if (args.len >= 1 and (args[0].kind == .list or args[0].kind == .set or args[0].kind == .range) and args[0].elem != null) return args[0].elem.?;
        // Cualquier otro iterable (bytes, un objeto iterador, un generador).
        if (args.len >= 1 and (args[0].kind == .instance or args[0].kind == .generator or args[0].kind == .bytes or args[0].kind == .bytearray or args[0].kind == .dictview)) return types_resolve.iterElemMono(self, args[0]);
        return try self.store.mkInt(64, true);
    }
    if (std.mem.eql(u8, name, "min") or std.mem.eql(u8, name, "max")) {
        // Of a value that may be None (`seats = None` before, a list now):
        // the items of what it holds (None itself is a TypeError when it runs).
        if (args.len == 1 and args[0].kind == .optional and args[0].elem != null) {
            var inner = [_]*Type{args[0].elem.?};
            return builtinReturnType(self, name, inner[0..]);
        }
        // min/max(iterable[, key=, default=]) -> the element type.
        if (args.len == 1 and (args[0].kind == .list or args[0].kind == .set or args[0].kind == .range) and args[0].elem != null) return args[0].elem.?;
        // De un dict, la clave; de una tupla de un solo tipo, ese tipo.
        if (args.len == 1 and args[0].kind == .dict and args[0].key != null) return args[0].key.?;
        if (args.len == 1 and args[0].kind == .tuple and args[0].tuple_elems.len > 0) return args[0].tuple_elems[0];
        if (args.len == 1 and (args[0].kind == .instance or args[0].kind == .generator or args[0].kind == .bytes or args[0].kind == .bytearray or args[0].kind == .string or args[0].kind == .dictview)) return types_resolve.iterElemMono(self, args[0]);
        // Of a value of no fixed type (`min(m)`, m a tuple made when it runs;
        // genericpath's commonprefix), or among values of any type: an item
        // of any type.
        for (args) |a| if (a.kind == .dynamic) return try self.store.mkDynamic();
        // min/max(a, b, ...) over scalars -> the (widened) common type.
        // (Numbers of two kinds: whichever wins, as it is, `max(2, 1.5)` the
        // int 2; a value of any type.)
        if (args.len >= 1 and args[0].isNumeric()) {
            for (args[1..]) |a| if (a.isNumeric() and a.kind != args[0].kind) return try self.store.mkDynamic();
            return args[0];
        }
        // Among objects, texts, lists, tuples...: whichever wins, as it is
        // (`max([1], [2, 3])` a list; a `key=` function given with them is no
        // candidate).
        var cands: usize = 0;
        for (args) |a| if (a.kind != .closure and a.kind != .closure_union and a.kind != .func) {
            cands += 1;
        };
        if (cands >= 2 and !(args[0].kind == .instance and args[0].is_class_ref)) {
            var t: ?*Type = null;
            for (args) |a| if (a.kind != .closure and a.kind != .closure_union and a.kind != .func) {
                t = if (t) |u| try unifyElem(self, u, a) else a;
            };
            return t.?;
        }
        if (args.len >= 1 and args[0].elem != null) return args[0].elem.?;
        return try self.store.mkInt(64, true);
    }
    if (std.mem.eql(u8, name, "range")) return try self.store.mkRange();
    if (std.mem.eql(u8, name, "object") and args.len == 0) return try self.store.mkInstance("__ZyObject");
    if (std.mem.eql(u8, name, "bytes")) return try self.store.mkBytes();
    if (std.mem.eql(u8, name, "bytearray")) return try self.store.mkBytearray();
    // tuple(): vacía; tuple(t) de una tupla: la misma; de cualquier otro
    // iterable, una tupla de longitud variable (una lista marcada, ver
    // `__zy_tuple_from`).
    if (std.mem.eql(u8, name, "tuple")) {
        if (args.len == 0) return try self.store.mkTuple(&.{});
        if (args[0].kind == .tuple) return args[0];
        return try self.store.mkVarTuple(types_resolve.iterElemMono(self, args[0]));
    }
    // list(x)/sorted(x)/reversed(x): a fresh list with the argument's element
    // type (works for list or set arguments).
    if (std.mem.eql(u8, name, "list") or std.mem.eql(u8, name, "sorted") or std.mem.eql(u8, name, "reversed")) {
        // Vale cualquier iterable, no solo una lista o un conjunto: sin esto
        // `list(range(n))` —de lo más común que hay— daba una lista de tipo
        // sin resolver, y lo que se hiciera con ella después no compilaba.
        // `list(xs)` of a list: a copy, of the same items (still to be
        // decided, `list(f)` with `f = []`, while they are).
        if (args.len == 1 and std.mem.eql(u8, name, "list") and args[0].kind == .list and !args[0].var_tuple and args[0].fixed_len == null and args[0].elem != null)
            return try self.store.mkList(args[0].elem.?);
        if (args.len == 1) return try self.store.mkList(types_resolve.iterElemMono(self, args[0]));
        // `sorted(xs, key=f)`: the keyword arguments come after the iterable.
        if (std.mem.eql(u8, name, "sorted") and args.len >= 1) return try self.store.mkList(types_resolve.iterElemMono(self, args[0]));
        return try self.store.mkList(try self.store.mkUnknown());
    }
    if (std.mem.eql(u8, name, "round")) {
        // A value of no fixed type: int or float when it runs, or what an
        // object's `__round__` gives.
        if (args.len >= 1 and args[0].kind == .dynamic) return try self.store.mkDynamic();
        // round(x, ndigits) -> float (int si `x` es entero o `ndigits` es
        // None); round(x) -> int.
        if (args.len >= 2 and (args[0].kind == .int or args[0].kind == .bool or args[1].kind == .none)) return try self.store.mkInt(64, true);
        if (args.len >= 2) return try self.store.mkFloat(64);
        return try self.store.mkInt(64, true);
    }
    if (std.mem.eql(u8, name, "pow")) {
        // pow(b, e, m) -> int; pow(b, e) follows `**`.
        if (args.len >= 3) return try self.store.mkInt(64, true);
        if (args.len >= 2 and (args[0].kind == .float or args[1].kind == .float))
            return try self.store.mkFloat(64);
        return try self.store.mkInt(64, true);
    }
    // set(x)/frozenset(x): a fresh set with the argument's element type.
    if (std.mem.eql(u8, name, "set") or std.mem.eql(u8, name, "frozenset")) {
        if (args.len == 1) return try self.store.mkSet(types_resolve.iterElemMono(self, args[0]));
        return try self.store.mkSet(try self.store.mkUnknown());
    }
    // enumerate(it[, start]) -> list[(int, E)].
    if (std.mem.eql(u8, name, "enumerate")) {
        const elem = if (args.len >= 1) iterableElemMono(self, args[0]) else try self.store.mkUnknown();
        var tup = try self.arena.alloc(*Type, 2);
        tup[0] = try self.store.mkInt(64, true);
        tup[1] = elem;
        return try self.store.mkList(try self.store.mkTuple(tup));
    }
    // zip(a, b[, c]) -> list[(A, B[, C])].
    if (std.mem.eql(u8, name, "zip")) {
        if (args.len >= 1) {
            var tup = try self.arena.alloc(*Type, args.len);
            for (args, 0..) |a, i| tup[i] = iterableElemMono(self, a);
            return try self.store.mkList(try self.store.mkTuple(tup));
        }
        return try self.store.mkList(try self.store.mkUnknown());
    }
    // map(f, it) -> list[R] (R = f's return type when known).
    if (std.mem.eql(u8, name, "map")) {
        if (args.len >= 1 and args[0].kind == .closure and args[0].ret != null)
            return try self.store.mkList(args[0].ret.?);
        return try self.store.mkList(try self.store.mkUnknown());
    }
    // filter(f, it) -> list[E], same element type as the iterable.
    if (std.mem.eql(u8, name, "filter")) {
        if (args.len >= 2) return try self.store.mkList(iterableElemMono(self, args[1]));
        return try self.store.mkList(try self.store.mkUnknown());
    }
    // any(it) / all(it) -> bool.
    if (std.mem.eql(u8, name, "any") or std.mem.eql(u8, name, "all")) return try self.store.mkBool();
    // iter(it): a generator over the iterable's element type.
    if (std.mem.eql(u8, name, "iter")) {
        // A value of any type: its iterator, of any type (an object's
        // `__iter__` gives one stepped as it goes).
        if (args.len == 1 and args[0].kind == .dynamic) return try self.store.mkDynamic();
        // A generator is its own iterator (`iter(g) is g`).
        if (args.len == 1 and args[0].kind == .generator and args[0].gen_id != types.TypeStore.iter_gen_id) return args[0];
        if (args.len >= 1) return try self.store.mkGenerator(iterableElemMono(self, args[0]), types.TypeStore.iter_gen_id);
        return try self.store.mkUnknown();
    }
    // next(it[, default]) -> the iterator's element type (or default's type).
    if (std.mem.eql(u8, name, "next")) {
        // Of an iterator of no fixed type: an item of any type.
        if (args.len >= 1 and args[0].kind == .dynamic) return try self.store.mkDynamic();
        // (A file: its next line, a text or bytes.)
        const is_file = args.len >= 1 and args[0].kind == .instance and !args[0].is_class_ref and
            (std.mem.eql(u8, args[0].class_name, "__ZyFile") or std.mem.eql(u8, args[0].class_name, "__ZyFileB"));
        const elem: ?*Type = if (args.len >= 1 and args[0].kind == .generator) args[0].elem else if (is_file) (if (std.mem.eql(u8, args[0].class_name, "__ZyFile")) try self.store.mkString() else try self.store.mkBytes()) else null;
        if (args.len >= 2) {
            // `next(it, d)`: el elemento o `d`. Del mismo tipo, ese tipo; con
            // `None`, un opcional; si no, un valor dinámico.
            const e = elem orelse return args[1];
            const d = args[1];
            if (e.eql(d) or (e.kind == .string and d.kind == .string)) return e;
            if (d.kind == .none or (d.kind == .optional and d.elem != null and d.elem.?.kind == .void)) return try self.store.mkOptional(e);
            if (e.isNumeric() and d.isNumeric()) return e;
            return try self.store.mkDynamic();
        }
        if (elem) |e| return e;
        return try self.store.mkUnknown();
    }
    // dict()/dict([(k, v), ...]): key/value types from the pair elements when
    // the argument is a list/set of 2-tuples; otherwise an unknown-typed dict.
    if (std.mem.eql(u8, name, "dict")) {
        // `dict(d)`: una copia, del mismo tipo.
        if (args.len == 1 and args[0].kind == .dict) return args[0];
        // `dict(v)` with `v` dynamic: dynamic keys and values.
        if (args.len == 1 and args[0].kind == .dynamic) return try self.store.mkDict(try self.store.mkDynamic(), try self.store.mkDynamic());
        // (What going through it gives: a dict's view gives its items.)
        const pairs: ?*Type = if (args.len != 1) null else if (args[0].kind == .list or args[0].kind == .set or args[0].kind == .generator) args[0].elem else if (args[0].kind == .dictview) args[0].ret else null;
        if (pairs != null and pairs.?.kind == .tuple and pairs.?.tuple_elems.len == 2) {
            const te = pairs.?.tuple_elems;
            return try self.store.mkDict(te[0], te[1]);
        }
        // Pairs as two-item lists (`dict(kv.split("=") for kv in ...)`).
        if (args.len == 1 and (args[0].kind == .list or args[0].kind == .set or args[0].kind == .generator) and
            args[0].elem != null and args[0].elem.?.kind == .list and args[0].elem.?.elem != null)
        {
            const e = args[0].elem.?.elem.?;
            return try self.store.mkDict(e, e);
        }
        return try self.store.mkDict(try self.store.mkUnknown(), try self.store.mkUnknown());
    }
    // input(prompt='') -> str.
    if (std.mem.eql(u8, name, "input")) return try self.store.mkString();
    // dir(obj) -> list[str].
    if (std.mem.eql(u8, name, "dir")) return try self.store.mkList(try self.store.mkString());
    // delattr(obj, name): modeled as a no-op evaluating to the receiver value
    // (non-void so it is emitted as `_ = <receiver>;`).
    if (std.mem.eql(u8, name, "delattr")) {
        if (args.len >= 1) return args[0];
        return try self.store.mkUnknown();
    }
    return null;
}

/// Element type produced by iterating a value of type `t` (list/set/range
/// element, or a string's 1-char string); falls back to unknown.
fn iterableElemMono(self: *Monomorphizer, t: *Type) *Type {
    // El tipo de elemento de un generador se cierra al recorrer su cuerpo, que
    // puede ocurrir después de anotar esta llamada. La especialización sí lo
    // tiene, así que se pregunta ahí antes de rendirse; si no, `enumerate(gen)`
    // o `zip(gen, ...)` se quedaban sin tipo de elemento.
    if (t.kind == .generator and (t.elem == null or t.elem.?.kind == .unknown)) {
        for (self.instances.items) |inst| {
            if (inst.ret.kind == .generator and inst.ret.gen_id == t.gen_id) {
                if (inst.ret.elem) |e| {
                    if (e.kind != .unknown) return e;
                }
            }
        }
    }
    return types_resolve.iterElemMono(self, t);
}

/// ¿Declara esta función un símbolo C? (docstring `"extern: nombre"`).
/// También `"js: nombre"` (una función del anfitrión JavaScript): su tipo es el
/// anotado en cualquier destino, que es el que tendrá en el navegador.
pub fn isExternDecl(fd: ast.FunctionDef) bool {
    for (fd.body) |st| {
        if (st.kind != .expr_stmt) break;
        const e = st.data.expr_stmt.expr;
        if (e.kind != .string_literal) break;
        const text = e.data.string_literal.value;
        if (std.mem.startsWith(u8, text, "extern:") or std.mem.startsWith(u8, text, "js:")) return true;
    }
    return false;
}

/// What a body returns (a generator yields) goes where its return type (its
/// items' type) says: a container of items of fixed types going where items
/// of any type go is one of items of any type where it is held
/// (`types.wider`, `shareIntoDynamic`). Of every body the monomorphizer
/// types: a function's, a method's, a nested function's.
pub fn retIntoDynamic(self: *Monomorphizer, is_generator: bool, ret_ty: *Type, body: []const *Node) MonoError!void {
    const slot = if (is_generator) (ret_ty.elem orelse return) else ret_ty;
    if (!takesAny(slot)) return;
    try dynifyReturns(self, body, is_generator, slot);
}

/// The value `val` goes into a slot of type `slot`: a container of items of
/// fixed types where items of any type go is one of items of any type
/// (`types.wider`, `shareIntoDynamic`).
pub fn intoSlot(self: *Monomorphizer, val: *Node, slot: *Type) MonoError!void {
    const vt: ?*Type = if (val.type_id != 0 and val.type_id - 1 < self.store.types.items.len) self.store.types.items[val.type_id - 1] else null;
    if (slot.kind == .dynamic) {
        if (vt) |t| try noteBoxedClasses(self, t);
        if ((vt != null and vt.?.kind == .func) or @import("types_resolve/function_values.zig").holdsFunction(self, val)) {
            try @import("types_resolve/function_values.zig").markFnBoxedNode(self, val);
        }
        if (vt != null and types.holdsTyped(vt.?)) try self.seedWiden(val);
        return @import("types_resolve/type_rules.zig").dynifyNode(self, val);
    }
    if (vt != null and types.wider(slot, vt.?)) {
        try self.seedWiden(val);
        try @import("types_resolve/stmt_assign.zig").shareIntoDynamic(self, val, null);
    }
}

/// Whether a slot of type `t` takes items of any type somewhere.
pub fn takesAny(t: *Type) bool {
    return switch (t.kind) {
        .dynamic => true,
        .optional, .list, .set => t.elem != null and takesAny(t.elem.?),
        .dict => (t.key != null and takesAny(t.key.?)) or (t.elem != null and takesAny(t.elem.?)),
        .tuple => for (t.tuple_elems) |e| {
            if (takesAny(e)) break true;
        } else false,
        else => false,
    };
}

/// The values the `return`s of a body give (`yields`: its `yield`s; not
/// those of a nested function), going into `slot` (`retIntoDynamic`).
fn dynifyReturns(self: *Monomorphizer, body: []const *Node, yields: bool, slot: *Type) MonoError!void {
    const V = struct {
        m: *Monomorphizer,
        yields: bool,
        slot: *Type,
        err: ?MonoError = null,
        fn go(v: *@This(), n: *Node) void {
            if (v.err != null) return;
            const out: ?*Node = switch (n.kind) {
                .function_def, .class_def, .lambda_expr => return,
                .return_stmt => if (!v.yields) n.data.return_stmt.value else null,
                .yield_expr => if (v.yields and !n.data.yield_expr.is_from) n.data.yield_expr.value else null,
                else => null,
            };
            switch (n.kind) {
                .return_stmt, .yield_expr => if (out) |val| {
                    v.into(val) catch |e| {
                        v.err = e;
                    };
                    return;
                },
                else => {},
            }
            ast.forEachChild(n, v, go);
        }
        fn into(v: *@This(), val: *Node) MonoError!void {
            return intoSlot(v.m, val, v.slot);
        }
    };
    var v = V{ .m = self, .yields = yields, .slot = slot };
    for (body) |st| V.go(&v, st);
    if (v.err) |e| return e;
}
