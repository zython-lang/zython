//! The attributes of function objects (`f.calls = 0`, `wrapper.__wrapped__
//! = f`, `del f.x`, `f.__name__`): through the runtime's API (`__zy_fattrs`,
//! `__zy_fattr_get_try`, `__zy_fattr_set`, `__zy_fattr_del_try`, see
//! runtime/17_attributes_errors_panic.zig). A function of the module keeps
//! them in one dict per function; a nested def or lambda that the
//! monomorphizer saw get any (`fattr_closures`) is made with its own dict
//! (closures.zig, nested_defs.zig); any other has only its specials.
const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const codegen = @import("mod.zig");
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Scope = @import("scope.zig").Scope;
const Node = ast.Node;
const Type = types.Type;
const exceptions = @import("exceptions.zig");
const en = @import("../mono/types_resolve/expr_names_members.zig");

/// Whether a nested def or lambda of this closure type has a dict.
pub fn closureHasDict(self: *Codegen, t: *const Type) bool {
    return t.kind == .closure and self.m.fattr_closures.contains(t.closure_id);
}

/// A function value whose attributes go through the runtime: a closure, a
/// function of the module (named, or a `ZyFn` value). The type that says
/// so (null for a def of the module named directly, `moduleFunction`).
fn isFunctionValue(self: *Codegen, target: *Node, scope: *Scope) ?FnTarget {
    if (moduleFunction(self, target, scope)) |f| return .{ .module_fn = f };
    const t = (if (target.kind == .identifier) scope.lookup(target.data.identifier.name) else null) orelse self.typeOf(target) orelse return null;
    if (t.kind == .closure and t.lambda_node != null) return .{ .value = t };
    if (t.kind == .closure_union) return .{ .value = t };
    if (t.kind == .func) return .{ .value = t };
    return null;
}
const FnTarget = union(enum) { module_fn: *Node, value: *Type };

/// Whether `target` is a function value (for a call of its attribute).
pub fn isFunctionTarget(self: *Codegen, target: *Node, scope: *Scope) bool {
    return isFunctionValue(self, target, scope) != null;
}

/// The function of the module a name stands for (`f.x` with `f` a def of
/// the module, not a variable or a value of the emitted code).
fn moduleFunction(self: *Codegen, target: *Node, scope: *Scope) ?*Node {
    if (target.kind != .identifier) return null;
    if (self.m.fn_value_nodes.contains(target)) return null;
    if (scope.lookup(target.data.identifier.name) != null) return null;
    return self.m.funcs.get(target.data.identifier.name);
}

/// Emits `const __fv{n} = <target>;` where the target is a value (not a
/// def named directly), so it is evaluated once.
fn bindValue(self: *Codegen, target: *Node, n: usize, scope: *Scope) CodegenError!void {
    try self.w("const __fv{d} = ", .{n});
    try self.emitExpr(target, scope);
    try self.w("; _ = &__fv{d}; ", .{n});
}

/// The dict (`?*__ZyFattrs`: null for a closure made without one) of the
/// function `target` (`__fv{n}` when it is a value).
fn emitDictOrNull(self: *Codegen, ft: FnTarget, n: usize) CodegenError!void {
    switch (ft) {
        .value => |t| if (t.kind == .closure) {
            if (!closureHasDict(self, t)) return self.ws("null");
            // (As its struct has it: a lambda made late, `f.readline` as a
            // value, has none.)
            return self.w("(if (comptime @hasField(@TypeOf(__fv{d}), \"__zy_attrs\")) __fv{d}.__zy_attrs else null)", .{ n, n });
        } else if (t.kind == .closure_union) {
            return self.w("__fv{d}.__zy_fn_attrs()", .{n});
        },
        else => {},
    }
    return emitDictOnly(self, ft, n);
}

/// Its specials (`__ZyFnSpecials`): as defined, or from a `ZyFn` value's
/// variant.
fn emitSpecials(self: *Codegen, ft: FnTarget, n: usize) CodegenError!void {
    const t = switch (ft) {
        .module_fn => |fnode| return emitStaticSpecials(self, fnode, &.{}),
        .value => |t| t,
    };
    if (t.kind == .closure) return emitStaticSpecials(self, @ptrCast(@alignCast(t.lambda_node.?)), t.capture_names);
    try self.w("__fv{d}.__zy_fn_specials()", .{n});
}

fn emitStaticSpecials(self: *Codegen, fnode: *Node, freevars: []const []const u8) CodegenError!void {
    const name = if (fnode.kind == .function_def) ast.displayName(en.closureName(fnode)) else "<lambda>";
    const place = @import("../mono/mod.zig").Monomorphizer.nodeKey(fnode);
    const qual = self.m.fn_qualnames.get(place) orelse name;
    const module = self.m.fn_modules.get(place) orelse "__main__";
    try self.ws(".{ .name = ");
    try self.emitStringLiteral(name);
    try self.ws(", .qualname = ");
    try self.emitStringLiteral(qual);
    try self.ws(", .doc = ");
    if (en.closureDoc(fnode)) |d| try self.emitStringLiteral(d) else try self.ws("null");
    try self.ws(", .module = ");
    try self.emitStringLiteral(module);
    try self.ws(", .code = ");
    if (fnode.kind == .function_def) try emitCodeInfoFreevars(self, fnode, freevars) else try self.ws("null");
    try self.ws(" }");
}

/// The wrap of a call that raises AttributeError: up the raise path, or the
/// end of the program where nothing can catch it.
fn attrWrap(self: *Codegen) CodegenError!exceptions.RaiseWrap {
    if (self.cur_can_raise or self.cur_try_label != null) return exceptions.raiseWrap(self);
    return .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
}

/// `f.name` of a function value; false when `node` is no such read.
pub fn emitRead(self: *Codegen, node: *Node, scope: *Scope) CodegenError!bool {
    const mem = node.data.member;
    const ft = isFunctionValue(self, mem.target, scope) orelse return false;
    const nt = self.typeOf(node) orelse return false;
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    if (std.mem.eql(u8, mem.name, "__closure__")) {
        try self.w("(__zfr{d}: {{ ", .{n});
        if (ft == .value) try bindValue(self, mem.target, n, scope);
        if (ft == .value and (ft.value.kind == .closure or ft.value.kind == .closure_union)) {
            try self.w("break :__zfr{d} __zy_conv_as({s}, if (comptime @hasDecl(@TypeOf(__fv{d}), \"__zy_fn_closure\")) __fv{d}.__zy_fn_closure() else ZyAny.fromNone()); }})", .{ n, try self.declTypeName(nt, null), n, n });
        } else {
            try self.w("break :__zfr{d} __zy_conv_as({s}, ZyAny.fromNone()); }})", .{ n, try self.declTypeName(nt, null) });
        }
        return true;
    }
    const wrap = try attrWrap(self);
    try self.w("(__zfr{d}: {{ ", .{n});
    if (ft == .value) try bindValue(self, mem.target, n, scope);
    try self.w("break :__zfr{d} __zy_conv_as({s}, {s}__zy_fattr_get_try(", .{ n, try self.declTypeName(nt, null), wrap.prefix });
    try emitDictOrNull(self, ft, n);
    try self.w(", \"{s}\", ", .{mem.name});
    try emitSpecials(self, ft, n);
    try self.w("){s}); }})", .{wrap.suffix});
    return true;
}

/// `f.name = v` on a function value; false when the target is no such one.
pub fn emitWrite(self: *Codegen, tn: *Node, value: *Node, scope: *Scope) CodegenError!bool {
    if (tn.kind != .member) return false;
    const ft = isFunctionValue(self, tn.data.member.target, scope) orelse return false;
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    try self.writeIndent();
    try self.ws("{ ");
    if (ft == .value) try bindValue(self, tn.data.member.target, n, scope);
    try self.ws("__zy_fattr_set(");
    try emitDictOnly(self, ft, n);
    try self.w(", \"{s}\", ", .{tn.data.member.name});
    try self.emitExpr(value, scope);
    try self.ws("); }\n");
    return true;
}

/// `del f.name` on a function value.
pub fn emitDel(self: *Codegen, tn: *Node, scope: *Scope) CodegenError!bool {
    if (tn.kind != .member) return false;
    const ft = isFunctionValue(self, tn.data.member.target, scope) orelse return false;
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    const wrap = try attrWrap(self);
    try self.writeIndent();
    try self.ws("{ ");
    if (ft == .value) try bindValue(self, tn.data.member.target, n, scope);
    try self.w("_ = {s}__zy_fattr_del_try(", .{wrap.prefix});
    try emitDictOnly(self, ft, n);
    try self.w(", \"{s}\"){s}; }}\n", .{ tn.data.member.name, wrap.suffix });
    return true;
}

/// The dict (`*__ZyFattrs`) of a function that has one.
fn emitDictOnly(self: *Codegen, ft: FnTarget, n: usize) CodegenError!void {
    const t = switch (ft) {
        .module_fn => |fnode| return self.w("__zy_fattrs_global(\"{s}\")", .{fnode.data.function_def.name}),
        .value => |t| t,
    };
    if (t.kind == .closure) {
        if (!closureHasDict(self, t)) return CodegenError.UnsupportedConstruct;
        return self.w("__fv{d}.__zy_attrs", .{n});
    }
    if (t.kind == .closure_union) {
        return self.w("__fv{d}.__zy_fn_attrs().?", .{n});
    }
    try self.w("__zy_fattrs_global(@tagName(__fv{d}))", .{n});
}

/// Before anything is emitted: a nested def or lambda that may be held as a
/// value of any type (put in a list of callbacks, a dynamic variable or
/// parameter, a container of mixed values...) is made with a dict too, so
/// every box of it reads and writes the same attributes (`getattr` /
/// `setattr` by name on the boxed value). Kept as itself, it needs none:
/// called, its attribute read, or held where its own closure type is (a
/// variable, a parameter, a return of that type).
pub fn markBoxedClosures(self: *Codegen) CodegenError!void {
    const V = struct {
        cg: *Codegen,
        parent: ?*Node = null,
        /// The type the enclosing function returns.
        ret: ?*Type = null,
        err: bool = false,
        fn sameClosure(a: ?*Type, b: *const Type) bool {
            const x = a orelse return false;
            return x.kind == .closure and x.closure_id == b.closure_id;
        }
        /// Whether the closure value `n` (type `t`) stays as itself where
        /// its parent uses it.
        fn keptAsItself(v: *@This(), n: *Node, t: *const Type) bool {
            const p = v.parent orelse return true;
            switch (p.kind) {
                .call => {
                    const c = p.data.call;
                    if (c.callee == n) return true;
                    // An argument: the parameter of the function called.
                    for (c.args, 0..) |a, i| if (a == n) {
                        if (c.callee.kind == .identifier) if (v.cg.m.instanceNamed(c.callee.data.identifier.name)) |inst| {
                            return i < inst.params.len and sameClosure(inst.params[i].ty, t);
                        };
                        if (p.target) |tg| if (v.cg.m.methodNamed(tg)) |mi| {
                            return i + 1 < mi.params.len and sameClosure(mi.params[i + 1].ty, t);
                        };
                        return false;
                    };
                    return false;
                },
                .member => return p.data.member.target == n,
                .assign => {
                    if (p.data.assign.value != n) return true;
                    if (p.data.assign.target_node != null) return sameClosure(v.cg.typeOf(p.data.assign.target_node.?), t);
                    return sameClosure(v.cg.m.declTypeOf(p, p.data.assign.target) orelse v.cg.typeOf(p), t);
                },
                .return_stmt => return sameClosure(v.ret, t),
                .expr_stmt => return true,
                // `f is g`, `f == g`: no box.
                .binary_op => return p.data.binary_op.op == .is or p.data.binary_op.op == .is_not,
                else => return false,
            }
        }
        fn visit(v: *@This(), n: *Node) void {
            if (v.cg.typeOf(n)) |t| if (t.kind == .closure and t.lambda_node != null and (n.kind == .identifier or n.kind == .lambda_expr or n.kind == .call or n.kind == .member or n.kind == .index)) {
                if (!v.keptAsItself(n, t)) v.cg.m.fattr_closures.put(v.cg.m.arena, t.closure_id, {}) catch {
                    v.err = true;
                };
            } else if (t.kind == .closure_union and (n.kind == .identifier or n.kind == .call or n.kind == .member or n.kind == .index)) {
                for (t.union_members) |m| v.cg.m.fattr_closures.put(v.cg.m.arena, m.closure_id, {}) catch {
                    v.err = true;
                };
            };
            // A nested `def` whose name holds more than it (another `def` of
            // it in each branch: a dynamic value, functools'
            // `_lru_cache_wrapper`) is boxed where it is defined.
            if (n.kind == .function_def) if (v.cg.typeOf(n)) |t| if (t.kind == .closure) {
                if (v.cg.m.declTypeOf(n, n.data.function_def.name)) |d| if (!sameClosure(d, t)) {
                    v.cg.m.fattr_closures.put(v.cg.m.arena, t.closure_id, {}) catch {
                        v.err = true;
                    };
                };
            };
            const saved = v.parent;
            v.parent = n;
            ast.forEachChild(n, v, visit);
            v.parent = saved;
        }
        fn body(v: *@This(), b: []*Node, ret: ?*Type) void {
            const saved = v.ret;
            v.ret = ret;
            for (b) |st| {
                v.parent = null;
                visit(v, st);
            }
            v.ret = saved;
        }
    };
    var v = V{ .cg = self };
    for (self.m.instances.items) |inst| v.body(inst.body, inst.ret);
    for (self.m.methods.items) |mi| v.body(mi.body, mi.ret);
    for (self.m.closure_specs.values()) |cs| v.body(cs.body, cs.ret);
    if (self.top_body) |tb| v.body(tb, null);
    if (v.err) return CodegenError.OutOfMemory;
}

/// `&__ZyCodeInfo{...}` of the function `fnode` (`f.__code__`): its
/// parameters in CPython's order (positional, keyword-only, `*args`,
/// `**kw`), then the names its body binds, in the order they first appear;
/// how many of each kind; its file and first line.
pub fn emitCodeInfo(self: *Codegen, fnode: *Node) CodegenError!void {
    return emitCodeInfoFreevars(self, fnode, &.{});
}

pub fn emitCodeInfoFreevars(self: *Codegen, fnode: *Node, freevars: []const []const u8) CodegenError!void {
    const fd = fnode.data.function_def;
    var names = std.ArrayList([]const u8).empty;
    var seen = std.StringHashMap(void).init(self.arena);
    var argc: i64 = 0;
    var posonly: i64 = 0;
    var kwonly: i64 = 0;
    var flags: i64 = 0;
    if (fd.is_generator and !fd.is_async) flags |= 32; // CO_GENERATOR
    if (fd.is_async and !fd.is_generator) flags |= 128; // CO_COROUTINE
    if (fd.is_async and fd.is_generator) flags |= 512; // CO_ASYNC_GENERATOR
    for (fd.params) |p| {
        if (p.is_vararg) flags |= 4; // CO_VARARGS
        if (p.is_kwarg) flags |= 8; // CO_VARKEYWORDS
        if (p.is_vararg or p.is_kwarg or p.kw_only) continue;
        try names.append(self.arena, p.name);
        try seen.put(p.name, {});
        argc += 1;
        if (p.pos_only) posonly += 1;
    }
    for (fd.params) |p| if (p.kw_only and !p.is_vararg and !p.is_kwarg) {
        try names.append(self.arena, p.name);
        try seen.put(p.name, {});
        kwonly += 1;
    };
    for (fd.params) |p| if (p.is_vararg) {
        try names.append(self.arena, p.name);
        try seen.put(p.name, {});
    };
    for (fd.params) |p| if (p.is_kwarg) {
        try names.append(self.arena, p.name);
        try seen.put(p.name, {});
    };
    const Locals = struct {
        list: *std.ArrayList([]const u8),
        seen: *std.StringHashMap(void),
        a: std.mem.Allocator,
        fn bound(c: *@This(), nm: []const u8) void {
            if (nm.len == 0 or std.mem.startsWith(u8, nm, "__zy") or c.seen.contains(nm)) return;
            c.seen.put(nm, {}) catch return;
            c.list.append(c.a, nm) catch return;
        }
    };
    var lc = Locals{ .list = &names, .seen = &seen, .a = self.arena };
    for (fd.body) |st| ast.forEachBound(st, &lc, Locals.bound);
    const program = @import("mod/program.zig");
    var pos_dflts = std.ArrayList([]const u8).empty;
    var kw_dflts = std.ArrayList(struct { name: []const u8, val: []const u8 }).empty;
    for (fd.params) |p| {
        if (p.is_vararg or p.is_kwarg) continue;
        const df = p.default orelse continue;
        const lv = program.literalAny(self, df) orelse "ZyAny.fromNone()";
        if (p.kw_only) {
            try kw_dflts.append(self.arena, .{ .name = p.name, .val = lv });
        } else {
            try pos_dflts.append(self.arena, lv);
        }
    }
    try self.ws("&__ZyCodeInfo{ .varnames = &.{ ");
    for (names.items, 0..) |nm, i| {
        if (i > 0) try self.ws(", ");
        try self.emitStringLiteral(ast.displayName(nm));
    }
    try self.ws(" }, .freevars = &.{ ");
    for (freevars, 0..) |fv, i| {
        if (i > 0) try self.ws(", ");
        try self.emitStringLiteral(ast.displayName(fv));
    }
    try self.w(" }}, .argcount = {d}, .posonly = {d}, .kwonly = {d}, .flags = {d}, .filename = ", .{ argc, posonly, kwonly, flags });
    try self.emitStringLiteral(ast.fileOf(fnode) orelse self.src_file);
    try self.w(", .firstlineno = {d}", .{fnode.line});
    if (pos_dflts.items.len > 0) {
        try self.ws(", .defaults_fn = struct { fn f() ZyAny { var t = ZyList(ZyAny).init(); t.is_tuple = true; ");
        for (pos_dflts.items) |lv| try self.w("t.append({s}); ", .{lv});
        try self.ws("return .{ .tuple = __zy_box_handle(t) }; } }.f");
    }
    if (kw_dflts.items.len > 0) {
        try self.ws(", .kwdefaults_fn = struct { fn f() ZyAny { var d = ZyDict([]const u8, ZyAny).init(); ");
        for (kw_dflts.items) |kv| {
            try self.ws("d.put(");
            try self.emitStringLiteral(ast.displayName(kv.name));
            try self.w(", {s}); ", .{kv.val});
        }
        try self.ws("return ZyAny.from(d); } }.f");
    }
    try self.ws(" }");
}
