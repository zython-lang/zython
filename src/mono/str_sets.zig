//! The texts a string expression can be, when the program fixes them: the
//! one place that answers it, for the names of `getattr` (which attributes a
//! call can reach by name) and the code of `eval`/`exec` (which names it can
//! mention). A finite set or null (unknown: a text that
//! comes in when the program runs).
//!
//! What it knows: a literal; a module constant (a module name bound once, to
//! a literal); a loop variable over a tuple or list of literals (`for m in
//! ("__new_member__", "__new__")`, also a comprehension's); `C.__name__`
//! (and of `cls`, whose class and subclasses give the names); `a + b`;
//! `"%s" % x` / `"%s.%s" % (a, b)`; an f-string; `a if c else b`; a
//! parameter, what the calls that reach its function give it; an attribute
//! of an object (`self.name`), what the stores that reach it give it.
//!
//! Only code the program runs counts: the code the monomorphizer walked in
//! this pass (`Reached`), the module's and each specialization's own body,
//! with the types it gave them there. And only what all of it shows: a
//! parameter of a function also called where no call is seen (taken as a
//! value, called by name, a dunder the runtime calls) or an attribute also
//! stored where the object or the name is not known is unknown.

const std = @import("std");
const ast = @import("../ast.zig");
const Node = ast.Node;
const Type = @import("../types.zig").Type;
const mono = @import("mod.zig");
const Monomorphizer = mono.Monomorphizer;
const bindsDeep = @import("../desugar/functions_and_values.zig").bindsDeep;
const InlineTemps = @import("../desugar/inline_and_constants.zig").InlineTemps;

/// More texts than this: as good as unknown.
const max_set = 256;

pub const Set = []const []const u8;

/// A body the program runs, as the monomorphizer walked it in this pass:
/// the module's code (`module`), or a specialization's own body with the def
/// whose parameters it binds (`def`, a `function_def` or a `lambda_expr`;
/// null when it is not known: its names are not known either).
pub const Root = struct {
    body: []const *Node,
    def: ?*Node = null,
    module: bool = false,
    /// A nested def or a lambda: its free names are the enclosing function's.
    nested: bool = false,
};

/// The code the program runs, as the monomorphizer walked it in this pass:
/// the module's body and each specialization's own.
const Reached = struct {
    roots: std.ArrayList(Root) = .empty,

    fn of(a: std.mem.Allocator, m: *Monomorphizer, program: *Node) !Reached {
        var r = Reached{};
        try r.roots.append(a, .{ .body = program.data.program.body, .module = true });
        for (m.instances.items) |inst| try r.roots.append(a, .{ .body = inst.body, .def = m.funcs.get(inst.base_name) });
        for (m.closure_specs.values()) |cs| if (cs.body.len > 0) try r.roots.append(a, .{ .body = cs.body, .def = cs.def, .nested = true });
        for (m.methods.items) |*mi| try r.roots.append(a, .{ .body = mi.body, .def = methodDef(m, mi) });
        return r;
    }
};

/// The uses of a dict that only read it, as its parent `p` uses each
/// child (`ok`): its keys, values or items, an item read, `in`, iterated,
/// measured, compared. And those that change it (`changed`): an item stored
/// or deleted (`d[k] = v`, `d[k] += v`, `del d[k]`).
fn markDictRead(p: *Node, ok: *std.AutoHashMapUnmanaged(*Node, void), changed: *std.AutoHashMapUnmanaged(*Node, void), a: std.mem.Allocator) void {
    switch (p.kind) {
        .call => {
            const cl = p.data.call;
            if (cl.callee.kind == .member) {
                for ([_][]const u8{ "keys", "values", "items", "get", "copy" }) |m| if (std.mem.eql(u8, cl.callee.data.member.name, m)) {
                    ok.put(a, cl.callee.data.member.target, {}) catch {};
                };
            } else if (cl.callee.kind == .identifier and cl.args.len >= 1) {
                for ([_][]const u8{ "len", "iter", "list", "tuple", "sorted", "set", "frozenset", "any", "all", "enumerate", "min", "max", "bool", "reversed", "repr", "str" }) |f| if (std.mem.eql(u8, cl.callee.data.identifier.name, f)) {
                    ok.put(a, cl.args[0], {}) catch {};
                };
            }
        },
        .index => ok.put(a, p.data.index.target, {}) catch {},
        .binary_op => switch (p.data.binary_op.op) {
            .in, .not_in => ok.put(a, p.data.binary_op.right, {}) catch {},
            .eq, .neq => {
                ok.put(a, p.data.binary_op.left, {}) catch {};
                ok.put(a, p.data.binary_op.right, {}) catch {};
            },
            else => {},
        },
        .for_stmt => ok.put(a, p.data.for_stmt.iter, {}) catch {},
        .list_comp => for (p.data.list_comp.clauses) |cl| ok.put(a, cl.iter, {}) catch {},
        .set_comp => for (p.data.set_comp.clauses) |cl| ok.put(a, cl.iter, {}) catch {},
        .dict_comp => for (p.data.dict_comp.clauses) |cl| ok.put(a, cl.iter, {}) catch {},
        .assign => if (p.data.assign.target_node) |tn| if (tn.kind == .index) changed.put(a, tn.data.index.target, {}) catch {},
        .aug_assign => if (p.data.aug_assign.target_node) |tn| if (tn.kind == .index) changed.put(a, tn.data.index.target, {}) catch {},
        .del_stmt => if (p.data.del_stmt.target.kind == .index) changed.put(a, p.data.del_stmt.target.data.index.target, {}) catch {},
        else => {},
    }
}

/// The key of a local of the def `d` (`local_aliases`).
fn aliasKey(a: std.mem.Allocator, d: *Node, name: []const u8) ?[]const u8 {
    return std.fmt.allocPrint(a, "{x}:{s}", .{ @intFromPtr(d), name }) catch null;
}

/// A namespace (`X.__dict__`, `vars(X)`) read for one name
/// (`X.__dict__["k"]`, `"k" in X.__dict__`, `.get("k")`) or compared, as
/// its parent `p` uses `d`: no function of it taken.
fn markNamespaceRead(p: *Node, ok: *std.AutoHashMapUnmanaged(*Node, void), a: std.mem.Allocator) void {
    switch (p.kind) {
        .index => if (p.data.index.index.kind == .string_literal) ok.put(a, p.data.index.target, {}) catch {},
        .binary_op => switch (p.data.binary_op.op) {
            .in, .not_in => ok.put(a, p.data.binary_op.right, {}) catch {},
            .eq, .neq, .is, .is_not => {
                ok.put(a, p.data.binary_op.left, {}) catch {};
                ok.put(a, p.data.binary_op.right, {}) catch {};
            },
            else => {},
        },
        .member => if (std.mem.eql(u8, p.data.member.name, "get")) ok.put(a, p.data.member.target, {}) catch {},
        else => {},
    }
}

/// The def a method specialization was made from.
fn methodDef(m: *Monomorphizer, mi: *const mono.MethodInstance) ?*Node {
    if (m.respecs.get(.{ .kind = 'M', .name = mi.mangled_name })) |r| return r.method.m;
    if (m.respecs.get(.{ .kind = 'S', .name = mi.mangled_name })) |r| return r.super.m;
    return m.classMethod(mi.def_class, mi.method_name);
}

/// The def the specialization `name` (a call's `Node.target`) was made from.
fn defOfSpec(m: *Monomorphizer, name: []const u8) ?*Node {
    if (m.instanceNamed(name)) |inst| return m.funcs.get(inst.base_name);
    if (m.methodNamed(name)) |mi| return methodDef(m, mi);
    return null;
}

fn isDunder(name: []const u8) bool {
    return name.len > 4 and std.mem.startsWith(u8, name, "__") and std.mem.endsWith(u8, name, "__");
}

fn defParams(d: *Node) []ast.Param {
    return switch (d.kind) {
        .function_def => d.data.function_def.params,
        .lambda_expr => d.data.lambda_expr.params,
        else => &.{},
    };
}

/// What a store by a name not known writes: module names, the attributes
/// of objects of a class (and its subclasses), or any of them.
const WildScope = union(enum) { none, module, class: []const u8, any };

pub const StrSets = struct {
    a: std.mem.Allocator,
    m: *Monomorphizer,
    /// Module names bound once in the whole program, to a literal.
    consts: std.StringHashMap([]const u8),
    /// The loop variables around the expression being looked at (innermost
    /// last; null: a loop over what is not known). Those below `loop_floor`
    /// are an enclosing function's.
    loops: std.ArrayList(struct { name: []const u8, set: ?Set, iter: ?*Node }) = .empty,
    loop_floor: usize = 0,
    /// The def the expression being looked at is in (null: module code, or
    /// a body whose def is not known: `ctx_known`).
    ctx: ?*Node = null,
    ctx_known: bool = true,
    /// The def is a nested one or a lambda: its free names are not the
    /// module's.
    ctx_nested: bool = false,
    /// What each parameter gets (`<def>:<name>`): the arguments of the calls
    /// that reach its function, each with the function it is written in.
    param_args: std.AutoHashMap(ParamKey, std.ArrayList(Ref)),
    /// What each attribute gets (by its name): the values stored to it,
    /// with the class of the object and the function of the store.
    field_stores: std.StringHashMap(std.ArrayList(FieldRef)),
    /// Attributes (and module names) stored where the object or the value
    /// is not known (a value of any type, a class, a module, `setattr`).
    dyn_stored: std.StringHashMap(void),
    /// A store by a name not known (`setattr(o, name, v)`, a namespace
    /// written as a dict) to an object of any class: no attribute's value
    /// is known; to the module's names (`globals()`, `sys.modules[m].__dict__`):
    /// no module name's (`wild_names`); to objects of some classes:
    /// their attributes' (`wild_classes`).
    wild: bool = false,
    wild_names: bool = false,
    wild_classes: std.StringHashMap(void),
    /// Names a function or method is reached by besides a call seen here
    /// (a value, a call on a value of any type, a `getattr`): its parameters
    /// take what is not seen.
    escaped: std.StringHashMap(void),
    /// The names the code that runs uses (as a name or an attribute):
    /// `seen_used`, and `seen_value` when not as what a call calls.
    seen: std.StringHashMap(u8),
    /// The classes whose methods a call by name can reach (a `getattr` of a
    /// name not known on one of their objects).
    escaped_classes: std.StringHashMap(void),
    /// Any function or method can be called by name (`type(...)`, unknown `getattr`).
    all_escape: bool = false,
    /// Unknown `eval`/`exec` is used (may reach local nested defs too).
    eval_escape: bool = false,
    /// Nested local `def` nodes -> their enclosing def (null: module-level),
    /// and defs/module that call `eval`/`exec`/`locals`.
    nested_defs: std.AutoHashMap(*Node, void),
    nested_parent: std.AutoHashMap(*Node, ?*Node),
    local_eval_defs: std.AutoHashMap(*Node, void),
    module_eval: bool = false,
    /// Defs called with `*args` or `**kw`.
    splat_defs: std.AutoHashMap(*Node, void),
    /// Nested defs and lambdas walked as specializations of their own.
    covered: std.AutoHashMap(*Node, void),
    /// The parameters and attributes being worked out (a cycle: unknown).
    busy: std.StringHashMap(void),
    /// The bodies collected (`collect`).
    collected: std.AutoHashMap([*]const *Node, void),
    /// The keys of a dict an attribute holds (`keysOfAttr`) are known while
    /// the code only reads it: the uses that read a dict (`markDictRead`),
    /// those that may change it or pass it on (`dict_changed`), the
    /// attributes used otherwise (`attr_escaped`), a local bound to one
    /// (`attr_aliases`, by attribute; `local_aliases`, by def and name),
    /// the calls by name (`getattr_calls`) and the items of a namespace read
    /// (`ns_items`: `X.__dict__[k]`, `vars(o)[k]`), and whether the code makes
    /// classes when it runs or reads a class's namespace whole
    /// (`open_classes`).
    dict_read: std.AutoHashMapUnmanaged(*Node, void) = .empty,
    dict_changed: std.AutoHashMapUnmanaged(*Node, void) = .empty,
    attr_escaped: std.StringHashMap(void),
    attr_aliases: std.StringHashMap(std.ArrayList(Alias)),
    local_aliases: std.StringHashMap(*Node),
    getattr_calls: std.ArrayList(InLoops) = .empty,
    ns_items: std.ArrayList(InLoops) = .empty,
    open_classes: bool = false,

    const Ref = struct { node: *Node, ctx: ?*Node, nested: bool = false };
    /// An expression with the loops around it where it is written (what
    /// each loop goes over), to be looked at away from there.
    const InLoops = struct { ref: Ref, loops: []const LoopAt };
    const LoopAt = struct { name: []const u8, iter: ?*Node };
    /// `name = obj.attr` in the def `ctx` (null: not in a def known).
    const Alias = struct { name: []const u8, ctx: ?*Node };
    /// A parameter, by its def and its place.
    const ParamKey = struct { d: *Node, i: usize };
    const FieldRef = struct { cls: []const u8, node: *Node, ctx: ?*Node, nested: bool = false };

    /// What a call by name reached in an earlier round: `escaped` names and
    /// classes, and whether any function or method can be reached.
    pub const Escapes = struct {
        names: *const std.StringHashMap(void),
        classes: *const std.StringHashMap(void),
        all: bool,
        eval_all: bool = false,
    };

    pub fn init(a: std.mem.Allocator, m: *Monomorphizer, program: *Node) !StrSets {
        var s = StrSets{
            .a = a,
            .m = m,
            .consts = std.StringHashMap([]const u8).init(a),
            .param_args = std.AutoHashMap(ParamKey, std.ArrayList(Ref)).init(a),
            .seen = std.StringHashMap(u8).init(a),
            .field_stores = std.StringHashMap(std.ArrayList(FieldRef)).init(a),
            .dyn_stored = std.StringHashMap(void).init(a),
            .escaped = std.StringHashMap(void).init(a),
            .escaped_classes = std.StringHashMap(void).init(a),
            .wild_classes = std.StringHashMap(void).init(a),
            .nested_defs = std.AutoHashMap(*Node, void).init(a),
            .nested_parent = std.AutoHashMap(*Node, ?*Node).init(a),
            .local_eval_defs = std.AutoHashMap(*Node, void).init(a),
            .splat_defs = std.AutoHashMap(*Node, void).init(a),
            .covered = std.AutoHashMap(*Node, void).init(a),
            .busy = std.StringHashMap(void).init(a),
            .collected = std.AutoHashMap([*]const *Node, void).init(a),
            .attr_escaped = std.StringHashMap(void).init(a),
            .attr_aliases = std.StringHashMap(std.ArrayList(Alias)).init(a),
            .local_aliases = std.StringHashMap(*Node).init(a),
        };
        for (m.closure_specs.values()) |cs| if (cs.def) |d| {
            try s.covered.put(d, {});
            if (d.kind == .function_def) try s.nested_defs.put(d, {});
        };
        // Module names bound once, to a literal.
        var binds = std.StringHashMap(u32).init(a);
        const B = struct {
            b: *std.StringHashMap(u32),
            fn go(c: *@This(), n: *Node) void {
                switch (n.kind) {
                    .assign => if (n.data.assign.target_node == null) bump(c.b, n.data.assign.target),
                    .aug_assign => if (n.data.aug_assign.target_node == null) bump(c.b, n.data.aug_assign.target),
                    .tuple_unpack => for (n.data.tuple_unpack.targets) |t| bump(c.b, t),
                    .for_stmt => bump(c.b, n.data.for_stmt.var_name),
                    .global_stmt => for (n.data.global_stmt.names) |g| bump(c.b, g),
                    .walrus_expr => bump(c.b, n.data.walrus_expr.name),
                    else => {},
                }
                ast.forEachChild(n, c, go);
            }
            fn bump(b: *std.StringHashMap(u32), name: []const u8) void {
                const g = b.getOrPut(name) catch return;
                g.value_ptr.* = if (g.found_existing) g.value_ptr.* + 1 else 1;
            }
        };
        var bb = B{ .b = &binds };
        for (program.data.program.body) |st| B.go(&bb, st);
        for (program.data.program.body) |st| {
            if (st.kind != .assign or st.data.assign.target_node != null) continue;
            if (st.data.assign.value.kind != .string_literal) continue;
            if ((binds.get(st.data.assign.target) orelse 0) != 1) continue;
            try s.consts.put(st.data.assign.target, st.data.assign.value.data.string_literal.value);
        }
        return s;
    }

    /// The calls, stores and values of the code of `roots` not collected
    /// yet.
    pub fn collect(s: *StrSets, roots: []const Root, c: *Collect) !void {
        var fresh = std.ArrayList(Root).empty;
        for (roots) |r| if (!(try s.collected.getOrPut(r.body.ptr)).found_existing) try fresh.append(s.a, r);
        s.walk(fresh.items, c);
        // (A `setattr` with a constant's name: that constant as it was.)
        for (c.setattr_consts.items) |nm| if (s.dyn_stored.contains(nm)) s.markWild(.any);
    }

    /// What calls by name reach (from the round before): their parameters
    /// are not known.
    pub fn escape(s: *StrSets, esc: Escapes) !void {
        var it = esc.names.keyIterator();
        while (it.next()) |k| try s.escaped.put(k.*, {});
        var ct = esc.classes.keyIterator();
        while (ct.next()) |k| try s.escaped_classes.put(k.*, {});
        if (esc.all) s.all_escape = true;
        if (esc.eval_all) s.eval_escape = true;
    }

    /// Walks `roots` (`Reached`) with the context each expression is in, and
    /// `v.node(s, n)` on each node.
    pub fn walk(s: *StrSets, roots: []const Root, v: anytype) void {
        const Wk = Walker(@TypeOf(v.*));
        for (roots) |r| {
            s.ctx = r.def;
            s.ctx_known = r.module or r.def != null;
            s.ctx_nested = r.nested;
            s.loops.clearRetainingCapacity();
            s.loop_floor = 0;
            var w = Wk{ .s = s, .v = v, .in_module = r.module };
            // (What the visitor learns of a function's body as a whole
            // before its nodes, `Find.flowInspect`.)
            if (comptime @hasDecl(@TypeOf(v.*), "rootBody")) v.rootBody(r.body);
            for (r.body) |st| {
                Wk.go(&w, st);
                if (!r.module and st.ends_block) break;
            }
        }
    }

    fn Walker(comptime V: type) type {
        return struct {
            s: *StrSets,
            v: *V,
            /// In the module's code: a def there runs as specializations of
            /// its own.
            in_module: bool,

            fn go(w: *@This(), n: *Node) void {
                const s = w.s;
                w.v.node(s, n);
                switch (n.kind) {
                    .function_def, .lambda_expr => {
                        if (!w.in_module and n.kind == .function_def) {
                            s.nested_defs.put(n, {}) catch {};
                            s.nested_parent.put(n, s.ctx) catch {};
                        }
                        for (defParams(n)) |p| if (p.default) |d| go(w, d);
                        if (n.kind == .function_def) for (n.data.function_def.decorators) |d| go(w, d);
                        if (w.in_module or s.covered.contains(n)) return;
                        // A nested def no specialization walked: its body as
                        // it is, with its own names.
                        const saved = .{ s.ctx, s.ctx_known, s.ctx_nested, s.loop_floor };
                        s.ctx = n;
                        s.ctx_known = true;
                        s.ctx_nested = true;
                        s.loop_floor = s.loops.items.len;
                        defer {
                            s.ctx = saved[0];
                            s.ctx_known = saved[1];
                            s.ctx_nested = saved[2];
                            s.loop_floor = saved[3];
                        }
                        if (n.kind == .function_def) {
                            for (n.data.function_def.body) |b| {
                                go(w, b);
                                if (b.ends_block) break;
                            }
                        } else go(w, n.data.lambda_expr.body);
                        return;
                    },
                    .if_stmt => {
                        const is = n.data.if_stmt;
                        go(w, is.cond);
                        const live = is.cond.decided;
                        if (live != false) {
                            for (is.then_body) |b| {
                                go(w, b);
                                if (b.ends_block) break;
                            }
                        }
                        if (is.else_body) |eb| if (live != true) {
                            for (eb) |b| {
                                go(w, b);
                                if (b.ends_block) break;
                            }
                        };
                        return;
                    },
                    .if_expr => {
                        const ie = n.data.if_expr;
                        go(w, ie.cond);
                        const live = ie.cond.decided;
                        if (live != false) go(w, ie.then_val);
                        if (live != true) go(w, ie.else_val);
                        return;
                    },
                    .class_def => {
                        const cd = n.data.class_def;
                        for (cd.decorators) |d| go(w, d);
                        for (cd.class_attrs) |ca| go(w, ca);
                        // (Its methods run as specializations of their own.)
                        for (cd.methods) |md| {
                            for (md.data.function_def.params) |p| if (p.default) |d| go(w, d);
                            for (md.data.function_def.decorators) |d| go(w, d);
                        }
                        return;
                    },
                    .for_stmt => {
                        const f = n.data.for_stmt;
                        go(w, f.iter);
                        // (A loop whose variable the monomorphizer widened runs
                        // over a hidden one that the body's first statement
                        // assigns to it, stmt_control `walkForStmt`: the
                        // variable is still the loop's.)
                        var var_name = f.var_name;
                        var rest = f.body;
                        if (std.mem.startsWith(u8, var_name, "__zy_lv") and rest.len > 0 and rest[0].kind == .assign and
                            rest[0].data.assign.target_node == null and rest[0].data.assign.value.kind == .identifier and
                            std.mem.eql(u8, rest[0].data.assign.value.data.identifier.name, var_name))
                        {
                            var_name = rest[0].data.assign.target;
                            rest = rest[1..];
                        }
                        var rebound = false;
                        for (rest) |b| if (bindsDeep(b, var_name)) {
                            rebound = true;
                        };
                        s.enterLoop(var_name, if (rebound) null else f.iter);
                        for (f.body) |b| go(w, b);
                        s.leaveLoop();
                        if (f.orelse_body) |ob| for (ob) |b| go(w, b);
                        return;
                    },
                    .list_comp, .set_comp, .dict_comp => {
                        const clauses = switch (n.kind) {
                            .list_comp => n.data.list_comp.clauses,
                            .set_comp => n.data.set_comp.clauses,
                            else => n.data.dict_comp.clauses,
                        };
                        for (clauses) |cl| s.enterLoop(cl.var_name, cl.iter);
                        ast.forEachChild(n, w, go);
                        for (clauses) |_| s.leaveLoop();
                        return;
                    },
                    else => {},
                }
                ast.forEachChild(n, w, go);
            }
        };
    }

    /// What the walk of the program's code collects (`collect`).
    pub const Collect = struct {
        /// The callees of the calls met (a name there is called, not taken
        /// as a value).
        callees: std.AutoHashMapUnmanaged(*Node, void) = .empty,
        setattr_consts: std.ArrayList([]const u8) = .empty,
        /// Whether the code reads a class's namespace whole (`C.__dict__.items()`,
        /// `vars(C)`, `dir(o)`), whose functions it can then call: then
        /// any. (An object's own namespace holds its attributes, not its
        /// class's methods.)
        used_all: bool = false,
        /// Namespaces read for one name (`markNamespaceRead`).
        ns_read: std.AutoHashMapUnmanaged(*Node, void) = .empty,
        /// `obj.attr` bound to a local (`attr_aliases`), or stored to (what
        /// it held is not changed).
        aliased: std.AutoHashMapUnmanaged(*Node, void) = .empty,

        pub fn node(c: *Collect, s: *StrSets, n: *Node) void {
            markNamespaceRead(n, &c.ns_read, s.a);
            markDictRead(n, &s.dict_read, &s.dict_changed, s.a);
            switch (n.kind) {
                .call => c.call(s, n),
                .identifier => s.see(n.data.identifier.name, !c.callees.contains(n)),
                .index => if (s.namespaceOf(n.data.index.target) != .none)
                    s.ns_items.append(s.a, s.inLoops(n)) catch {},
                .member => {
                    s.see(n.data.member.name, !c.callees.contains(n));
                    if (std.mem.eql(u8, n.data.member.name, "__dict__") and !c.ns_read.contains(n) and !s.ofObject(n.data.member.target)) {
                        c.used_all = true;
                        s.open_classes = true;
                    }
                    // (Bound to a local, its uses are the local's: `keysOfAttr`.)
                    if ((!s.dict_read.contains(n) or s.dict_changed.contains(n)) and !c.aliased.contains(n)) s.attr_escaped.put(n.data.member.name, {}) catch {};
                },
                .assign => {
                    const as = n.data.assign;
                    s.markWild(s.namespaceOf(as.value));
                    if (as.target_node) |tn| c.store(s, tn, as.value);
                    for (as.extra_targets) |et| c.store(s, et, null);
                    if (as.target_node) |tn| if (tn.kind == .member) c.aliased.put(s.a, tn, {}) catch {};
                    // `name = obj.attr`.
                    if (as.target_node == null and as.extra_targets.len == 0 and as.value.kind == .member) {
                        c.aliased.put(s.a, as.value, {}) catch {};
                        const ctx: ?*Node = if (s.ctx_known and !s.ctx_nested) s.ctx else null;
                        const g = s.attr_aliases.getOrPut(as.value.data.member.name) catch return;
                        if (!g.found_existing) g.value_ptr.* = .empty;
                        g.value_ptr.append(s.a, .{ .name = as.target, .ctx = ctx }) catch {};
                        if (ctx) |d| s.local_aliases.put(aliasKey(s.a, d, as.target) orelse return, as.value) catch {};
                    }
                    // `names = ["a", "b"]` / `ns = {"k": v}`: a local a loop or
                    // `exec(code, ns)` may refer to (`loopSet`, `dictNoInstances`).
                    if (as.target_node == null and as.extra_targets.len == 0 and (as.value.kind == .tuple or as.value.kind == .list or as.value.kind == .dict)) {
                        if (s.ctx_known and !s.ctx_nested) if (s.ctx) |d|
                            s.local_aliases.put(aliasKey(s.a, d, as.target) orelse return, as.value) catch {};
                    }
                },
                .aug_assign => if (n.data.aug_assign.target_node) |tn| c.store(s, tn, null),
                .tuple_unpack => for (n.data.tuple_unpack.target_nodes) |tno| if (tno) |tn| c.store(s, tn, null),
                .return_stmt => if (n.data.return_stmt.value) |v| s.markWild(s.namespaceOf(v)),
                .class_def => {
                    // A class variable: what an object of the class reads
                    // while it has no attribute of its own of that name.
                    const cd = n.data.class_def;
                    for (cd.class_attrs) |ca| if (ca.kind == .assign and ca.data.assign.target_node == null and !ca.data.assign.bare_annot)
                        s.addField(cd.name, ca.data.assign.target, ca.data.assign.value);
                },
                else => {},
            }
        }

        /// `target = value` (value null: one not known).
        fn store(c: *Collect, s: *StrSets, tn: *Node, value: ?*Node) void {
            _ = c;
            switch (tn.kind) {
                .member => {
                    const name = tn.data.member.name;
                    const ot = s.typeOf(tn.data.member.target);
                    const t = if (ot) |o| (if (o.kind == .optional and o.elem != null) o.elem.? else o) else null;
                    if (value != null and t != null and t.?.kind == .instance and !t.?.is_class_ref) {
                        s.addField(t.?.class_name, name, value.?);
                    } else s.dyn_stored.put(name, {}) catch {};
                },
                // `X.__dict__[k] = v`, `globals()[k] = v`.
                .index => s.markWild(s.namespaceOf(tn.data.index.target)),
                else => {},
            }
        }

        fn call(c: *Collect, s: *StrSets, n: *Node) void {
            const cl = n.data.call;
            c.callees.put(s.a, cl.callee, {}) catch {};
            for (cl.args) |arg| s.markWild(s.namespaceOf(arg));
            if (cl.callee.kind == .member) {
                const mem = cl.callee.data.member;
                // A namespace written as a dict (`X.__dict__.update(...)`).
                for ([_][]const u8{ "update", "setdefault", "pop", "popitem", "clear", "__setitem__", "__delitem__" }) |mut| {
                    if (std.mem.eql(u8, mem.name, mut)) s.markWild(s.namespaceOf(mem.target));
                }
                // `object.__setattr__(o, name, v)`.
                if (std.mem.eql(u8, mem.name, "__setattr__")) {
                    // `object.__setattr__(o, name, v)`; `o.__setattr__(name, v)`.
                    if (cl.args.len >= 3) c.setattr(s, cl.args[0], cl.args[1]) else c.setattr(s, mem.target, if (cl.args.len >= 1) cl.args[0] else null);
                }
                // A method called on a value of any type: by its name when it
                // runs, with what this call gives it (not seen here).
                if (n.target == null) s.see(mem.name, true);
            }
            if (cl.callee.kind == .identifier) {
                const f = cl.callee.data.identifier.name;
                if (std.mem.eql(u8, f, "dir") or (std.mem.eql(u8, f, "vars") and cl.args.len > 0 and !c.ns_read.contains(n) and !s.ofObject(cl.args[0]))) {
                    c.used_all = true;
                    s.open_classes = true;
                }
                if (std.mem.eql(u8, f, "type") and cl.args.len == 3) s.open_classes = true;
                if ((std.mem.eql(u8, f, "getattr") or std.mem.eql(u8, f, "__zy_class_getattr")) and cl.args.len >= 2)
                    s.getattr_calls.append(s.a, s.inLoops(n)) catch {};
                if (std.mem.eql(u8, f, "eval") or std.mem.eql(u8, f, "exec") or std.mem.eql(u8, f, "locals")) {
                    if (s.ctx) |p| s.local_eval_defs.put(p, {}) catch {} else s.module_eval = true;
                }
                if (std.mem.eql(u8, f, "setattr")) c.setattr(s, if (cl.args.len >= 1) cl.args[0] else null, if (cl.args.len >= 2) cl.args[1] else null);
            }
            // The specialization it runs: a method's (`Node.target`), a
            // function's, or a nested `def`/lambda closure (`ct.lambda_node`).
            var skip: usize = 0;
            const d: *Node = blk: {
                if (n.target) |t| {
                    if (defOfSpec(s.m, t)) |fd| {
                        if (s.m.methodNamed(t)) |mi| skip = if (mi.is_static) 0 else 1;
                        break :blk fd;
                    }
                }
                if (cl.callee.kind == .identifier and s.m.instanceNamed(cl.callee.data.identifier.name) != null) {
                    if (defOfSpec(s.m, cl.callee.data.identifier.name)) |fd| break :blk fd;
                }
                if (s.typeOf(cl.callee)) |ct| if (ct.kind == .closure) if (ct.lambda_node) |lp| {
                    break :blk @ptrCast(@alignCast(lp));
                };
                return;
            };
            if (cl.star_args != null or cl.star_kwargs != null) {
                s.splat_defs.put(d, {}) catch {};
                return;
            }
            const ps = defParams(d);
            for (cl.args, 0..) |arg, i| {
                if (skip + i >= ps.len or ps[skip + i].is_vararg or ps[skip + i].is_kwarg) break;
                s.addArg(d, ps[skip + i].name, arg);
            }
            for (cl.kwargs) |kw| s.addArg(d, kw.name, kw.value);
        }

        /// `setattr(o, name, v)`: the attribute `name` holds what is not
        /// known; a name not known: any attribute of `o`.
        fn setattr(c: *Collect, s: *StrSets, obj: ?*Node, name: ?*Node) void {
            const scope: WildScope = if (obj) |o| s.objScope(o) else .any;
            const nn = name orelse {
                s.markWild(scope);
                return;
            };
            switch (nn.kind) {
                .string_literal => s.dyn_stored.put(nn.data.string_literal.value, {}) catch {},
                .identifier => if (s.consts.get(nn.data.identifier.name)) |v| {
                    s.dyn_stored.put(v, {}) catch {};
                    c.setattr_consts.append(s.a, nn.data.identifier.name) catch {};
                } else {
                    s.markWild(scope);
                },
                else => s.markWild(scope),
            }
        }
    };

    /// `n` as a dict of names, when it is one (`X.__dict__`, `globals()`,
    /// `vars(x)`): what a write to it stores.
    fn namespaceOf(s: *StrSets, n: *Node) WildScope {
        if (n.kind == .member and std.mem.eql(u8, n.data.member.name, "__dict__")) return s.objScope(n.data.member.target);
        if (n.kind == .call and n.data.call.callee.kind == .identifier) {
            const f = n.data.call.callee.data.identifier.name;
            if (std.mem.eql(u8, f, "globals")) return .module;
            if (std.mem.eql(u8, f, "vars")) return if (n.data.call.args.len == 0) .module else s.objScope(n.data.call.args[0]);
        }
        return .none;
    }

    /// Whose attributes those of the object `o` are.
    fn objScope(s: *StrSets, o: *Node) WildScope {
        // `sys.modules[name]` (`__zy_sys_modules`, the linker's): a module.
        if (o.kind == .index and o.data.index.target.kind == .identifier and
            std.mem.eql(u8, o.data.index.target.data.identifier.name, "__zy_sys_modules")) return .module;
        const t0 = s.typeOf(o) orelse return .any;
        const t = if (t0.kind == .optional and t0.elem != null) t0.elem.? else t0;
        if (t.kind == .instance and s.m.classes.contains(t.class_name)) return .{ .class = t.class_name };
        return .any;
    }

    fn markWild(s: *StrSets, w: WildScope) void {
        switch (w) {
            .none => {},
            .module => s.wild_names = true,
            .class => |c| s.wild_classes.put(c, {}) catch {
                s.wild = true;
            },
            .any => {
                s.wild = true;
                s.wild_names = true;
            },
        }
    }

    /// Whether `o` is an object of a class of the program (not a class).
    fn ofObject(s: *StrSets, o: *Node) bool {
        const t0 = s.typeOf(o) orelse return false;
        const t = if (t0.kind == .optional and t0.elem != null) t0.elem.? else t0;
        return t.kind == .instance and !t.is_class_ref and s.m.classes.contains(t.class_name);
    }

    /// Whether a store by a name not known reaches attributes of objects of
    /// the class `cls`.
    fn wildFor(s: *StrSets, cls: []const u8) bool {
        if (s.wild) return true;
        var it = s.wild_classes.keyIterator();
        while (it.next()) |k| if (s.m.isSubclassOf(cls, k.*) or s.m.isSubclassOf(k.*, cls)) return true;
        return false;
    }

    const seen_used: u8 = 1;
    const seen_value: u8 = 2;

    fn see(s: *StrSets, name: []const u8, value: bool) void {
        const g = s.seen.getOrPut(name) catch return;
        if (!g.found_existing) g.value_ptr.* = 0;
        g.value_ptr.* |= seen_used | (if (value) seen_value else 0);
    }

    fn paramKey(d: *Node, name: []const u8) ?ParamKey {
        for (defParams(d), 0..) |p, i| if (std.mem.eql(u8, p.name, name)) return .{ .d = d, .i = i };
        return null;
    }

    fn addArg(s: *StrSets, d: *Node, name: []const u8, arg: *Node) void {
        const key = paramKey(d, name) orelse return;
        const g = s.param_args.getOrPut(key) catch return;
        if (!g.found_existing) g.value_ptr.* = .empty;
        g.value_ptr.append(s.a, .{ .node = arg, .ctx = s.ctx, .nested = s.ctx_nested or !s.ctx_known }) catch {};
    }

    fn addField(s: *StrSets, cls: []const u8, name: []const u8, value: *Node) void {
        const g = s.field_stores.getOrPut(name) catch return;
        if (!g.found_existing) g.value_ptr.* = .empty;
        g.value_ptr.append(s.a, .{ .cls = cls, .node = value, .ctx = s.ctx, .nested = s.ctx_nested or !s.ctx_known }) catch {};
    }

    /// Whether the def `d` is called besides where a call is seen.
    fn escapes(s: *StrSets, d: *Node) bool {
        if (d.kind != .function_def) return true;
        const is_nested = s.nested_defs.contains(d) or s.nested_parent.contains(d);
        // A private nested local `def` is not in any module or class namespace,
        // so `type(...)`, `getattr`, or `eval`/`exec` in another function cannot
        // reach it unless it was taken as a value (`seen_value`) or its own
        // enclosing frame calls `eval`/`exec`/`locals`.
        if (is_nested) {
            if (s.nested_parent.get(d)) |parent_opt| {
                if (parent_opt) |p| {
                    if (s.local_eval_defs.contains(p)) return true;
                } else if (s.module_eval) return true;
            } else if (s.eval_escape) return true;
        } else if (s.all_escape) return true;
        const f = d.data.function_def;
        if (s.splat_defs.contains(d)) return true;
        // (A dunder the runtime calls. `__set_name__` of the program's
        // classes is called where the class statement runs, desugar
        // `descriptors`; the runtime's own calls are for classes made
        // when the program runs, `all_escape`.)
        if (isDunder(f.name) and !std.mem.eql(u8, f.name, "__set_name__")) return true;
        for (f.decorators) |dec| {
            const plain = dec.kind == .identifier and (std.mem.eql(u8, dec.data.identifier.name, "staticmethod") or
                std.mem.eql(u8, dec.data.identifier.name, "classmethod"));
            if (!plain) return true;
        }
        if (!is_nested and s.escaped.contains(f.name)) return true;
        if ((s.seen.get(f.name) orelse 0) & seen_value != 0) return true;
        if (f.class_name) |cn| {
            // (It overrides a base's method: a call on the base may run it.)
            for (s.m.mro(cn)) |base| {
                if (std.mem.eql(u8, base, cn)) continue;
                const bn = s.m.classes.get(base) orelse continue;
                for (bn.data.class_def.methods) |bm| if (std.mem.eql(u8, bm.data.function_def.name, f.name)) return true;
            }
            var it = s.escaped_classes.keyIterator();
            while (it.next()) |k| if (s.m.isSubclassOf(cn, k.*) or s.m.isSubclassOf(k.*, cn)) return true;
        }
        return false;
    }

    /// What the parameter `name` of the function `d` can be: what the calls
    /// that reach it give it (it bound nowhere else in its body), when they
    /// are all seen.
    fn paramSet(s: *StrSets, d: *Node, name: []const u8) ?Set {
        if (s.escapes(d)) return null;
        for (d.data.function_def.body) |b| if (bindsDeep(b, name)) return null;
        const pk = paramKey(d, name) orelse return null;
        const calls = s.param_args.get(pk) orelse return null;
        const key = std.fmt.allocPrint(s.a, "{x}:{s}", .{ @intFromPtr(d), name }) catch return null;
        var refs = std.ArrayList(Ref).empty;
        refs.appendSlice(s.a, calls.items) catch return null;
        // A call that leaves it out: its default.
        for (d.data.function_def.params) |p| if (std.mem.eql(u8, p.name, name)) if (p.default) |dv| switch (dv.kind) {
            .string_literal => refs.append(s.a, .{ .node = dv, .ctx = null }) catch return null,
            // (None names no attribute.)
            .none_literal => {},
            else => return null,
        };
        return s.union_of(key, refs.items);
    }

    /// What the attribute `attr` of an object of the class `cls` can be:
    /// what the stores to it on objects of its classes give it.
    fn fieldSet(s: *StrSets, cls: []const u8, attr: []const u8) ?Set {
        if (s.wildFor(cls) or s.dyn_stored.contains(attr)) return null;
        // (A method or property of that name, or the class's own attribute
        // hooks, give the value: not a store.)
        for (s.m.class_order.items) |c| if (s.m.isSubclassOf(c, cls) or s.m.isSubclassOf(cls, c)) {
            if (s.m.classMethod(c, attr) != null) return null;
            if (s.m.classMethod(c, "__getattr__") != null or s.m.classMethod(c, "__getattribute__") != null) return null;
        };
        const all = s.field_stores.get(attr) orelse return null;
        var refs = std.ArrayList(Ref).empty;
        for (all.items) |r| if (s.m.isSubclassOf(r.cls, cls) or s.m.isSubclassOf(cls, r.cls)) refs.append(s.a, .{ .node = r.node, .ctx = r.ctx, .nested = r.nested }) catch return null;
        if (refs.items.len == 0) return null;
        const key = std.fmt.allocPrint(s.a, "{s}.{s}", .{ cls, attr }) catch return null;
        return s.union_of(key, refs.items);
    }

    fn union_of(s: *StrSets, key: []const u8, refs: []const Ref) ?Set {
        if (s.busy.contains(key)) return null;
        s.busy.put(key, {}) catch return null;
        defer _ = s.busy.remove(key);
        var out = std.ArrayList([]const u8).empty;
        const saved = .{ s.ctx, s.ctx_known, s.ctx_nested, s.loop_floor };
        defer {
            s.ctx = saved[0];
            s.ctx_known = saved[1];
            s.ctx_nested = saved[2];
            s.loop_floor = saved[3];
        }
        for (refs) |r| {
            // (Away from where it is written: its loops are not known here.)
            s.ctx = r.ctx;
            s.ctx_known = true;
            s.ctx_nested = r.nested;
            s.loop_floor = s.loops.items.len;
            const rs = s.of(r.node) orelse return null;
            for (rs) |x| {
                var dup = false;
                for (out.items) |y| if (std.mem.eql(u8, x, y)) {
                    dup = true;
                };
                if (!dup) out.append(s.a, x) catch return null;
            }
            if (out.items.len > max_set) return null;
        }
        return out.items;
    }

    fn one(s: *StrSets, v: []const u8) ?Set {
        const r = s.a.alloc([]const u8, 1) catch return null;
        r[0] = v;
        return r;
    }

    /// Every concatenation of a text of `x` and one of `y`.
    fn cross(s: *StrSets, x: Set, y: Set) ?Set {
        if (x.len * y.len > max_set) return null;
        var out = std.ArrayList([]const u8).empty;
        for (x) |p| for (y) |q| out.append(s.a, std.mem.concat(s.a, u8, &.{ p, q }) catch return null) catch return null;
        return out.items;
    }

    fn typeOf(s: *StrSets, n: *Node) ?*Type {
        if (n.type_id == 0 or n.type_id - 1 >= s.m.store.types.items.len) return null;
        return s.m.store.types.items[n.type_id - 1];
    }

    /// Whether the name `nm` is the module's where the expression is.
    fn moduleName(s: *StrSets, nm: []const u8) bool {
        if (!s.ctx_known) return false;
        if (s.ctx) |d| {
            for (defParams(d)) |p| if (std.mem.eql(u8, p.name, nm)) return false;
            if (d.kind == .function_def) for (d.data.function_def.body) |b| if (bindsDeep(b, nm)) return false;
            // (A free name of a nested def: the enclosing function's.)
            if (s.ctx_nested) return false;
        }
        return true;
    }

    /// The texts `n` can be, or null.
    pub fn of(s: *StrSets, n: *Node) ?Set {
        switch (n.kind) {
            .string_literal => return s.one(n.data.string_literal.value),
            .identifier => {
                const nm = n.data.identifier.name;
                var i = s.loops.items.len;
                while (i > s.loop_floor) {
                    i -= 1;
                    if (std.mem.eql(u8, s.loops.items[i].name, nm)) return s.loops.items[i].set;
                }
                if (s.ctx_known) if (s.ctx) |d| for (defParams(d)) |p| if (std.mem.eql(u8, p.name, nm)) {
                    if (p.is_vararg or p.is_kwarg) return null;
                    return s.paramSet(d, nm);
                };
                if (!s.moduleName(nm)) return null;
                if (s.wild_names or s.dyn_stored.contains(nm)) return null;
                if (s.consts.get(nm)) |v| return s.one(v);
                return null;
            },
            .member => {
                const mem = n.data.member;
                if (!std.mem.eql(u8, mem.name, "__name__") and !std.mem.eql(u8, mem.name, "__qualname__")) {
                    // `self.name`: what the stores to it give it.
                    const ot = s.typeOf(mem.target) orelse return null;
                    const t = if (ot.kind == .optional and ot.elem != null) ot.elem.? else ot;
                    if (t.kind != .instance or t.is_class_ref) return null;
                    return s.fieldSet(t.class_name, mem.name);
                }
                // (A class's name the program sets.)
                if (s.wild or s.dyn_stored.contains(mem.name)) return null;
                // `C.__name__`; `cls.__name__`: the class and its subclasses.
                const cn: []const u8 = blk: {
                    if (mem.target.kind == .identifier and s.m.classes.contains(mem.target.data.identifier.name) and
                        s.moduleName(mem.target.data.identifier.name)) break :blk mem.target.data.identifier.name;
                    const t = s.typeOf(mem.target) orelse return null;
                    if (t.kind != .instance or !t.is_class_ref or !s.m.classes.contains(t.class_name)) return null;
                    break :blk t.class_name;
                };
                if (s.wildFor(cn)) return null;
                var out = std.ArrayList([]const u8).empty;
                for (s.m.class_order.items) |c| if (s.m.isSubclassOf(c, cn)) out.append(s.a, ast.displayName(c)) catch return null;
                if (out.items.len == 0 or out.items.len > max_set) return null;
                return out.items;
            },
            .binary_op => {
                const b = n.data.binary_op;
                if (b.op == .add) {
                    const x = s.of(b.left) orelse return null;
                    const y = s.of(b.right) orelse return null;
                    return s.cross(x, y);
                }
                if (b.op == .mod and b.left.kind == .string_literal) {
                    const args: []*Node = if (b.right.kind == .tuple) b.right.data.tuple.elements else @constCast(&[_]*Node{b.right});
                    return s.format(b.left.data.string_literal.value, args);
                }
                return null;
            },
            .if_expr => {
                const x = s.of(n.data.if_expr.then_val) orelse return null;
                const y = s.of(n.data.if_expr.else_val) orelse return null;
                if (x.len + y.len > max_set) return null;
                return std.mem.concat(s.a, []const u8, &.{ x, y }) catch null;
            },
            .fstring => {
                var acc: Set = s.one("") orelse return null;
                for (n.data.fstring.parts) |p| {
                    const ps = s.of(p) orelse return null;
                    acc = s.cross(acc, ps) orelse return null;
                }
                return acc;
            },
            else => return null,
        }
    }

    /// `fmt % args` with only `%s` (and `%%`) in `fmt`.
    fn format(s: *StrSets, fmt: []const u8, args: []*Node) ?Set {
        var acc: Set = s.one("") orelse return null;
        var lit = std.ArrayList(u8).empty;
        var ai: usize = 0;
        var i: usize = 0;
        while (i < fmt.len) : (i += 1) {
            if (fmt[i] != '%') {
                lit.append(s.a, fmt[i]) catch return null;
                continue;
            }
            if (i + 1 >= fmt.len) return null;
            i += 1;
            if (fmt[i] == '%') {
                lit.append(s.a, '%') catch return null;
                continue;
            }
            if (fmt[i] != 's' or ai >= args.len) return null;
            acc = s.cross(acc, s.one(lit.items) orelse return null) orelse return null;
            lit = .empty;
            acc = s.cross(acc, s.of(args[ai]) orelse return null) orelse return null;
            ai += 1;
        }
        if (ai != args.len) return null;
        return s.cross(acc, s.one(lit.items) orelse return null);
    }

    /// `n` where it is, with the loops of its def around it.
    fn inLoops(s: *StrSets, n: *Node) InLoops {
        const ls = s.a.alloc(LoopAt, s.loops.items.len - s.loop_floor) catch return .{ .ref = .{ .node = n, .ctx = null, .nested = true }, .loops = &.{} };
        for (s.loops.items[s.loop_floor..], ls) |l, *o| o.* = .{ .name = l.name, .iter = l.iter };
        return .{ .ref = .{ .node = n, .ctx = s.ctx, .nested = s.ctx_nested or !s.ctx_known }, .loops = ls };
    }

    /// The keys the dict `n` can have, or null: a dict literal's; an
    /// attribute's (`keysOfAttr`); a local bound to one.
    fn keysOf(s: *StrSets, n: *Node) ?Set {
        switch (n.kind) {
            .dict => {
                var out = std.ArrayList([]const u8).empty;
                for (n.data.dict.entries) |e| {
                    const ks = s.of(e.key) orelse return null;
                    out.appendSlice(s.a, ks) catch return null;
                }
                if (out.items.len > max_set) return null;
                return out.items;
            },
            .member => return s.keysOfAttr(s.typeOf(n.data.member.target), n.data.member.name),
            .identifier => {
                if (!s.ctx_known or s.ctx_nested) return null;
                const d = s.ctx orelse return null;
                const mem = s.local_aliases.get(aliasKey(s.a, d, n.data.identifier.name) orelse return null) orelse return null;
                return s.keysOf(mem);
            },
            else => return null,
        }
    }

    /// The keys the dict held by the attribute `attr` of an object of type
    /// `t` (any, when it is not a class's) can have: those of the values
    /// stored to it, while the code only reads it (directly, through a local
    /// bound to it once, or by name) and no store reaches it unseen.
    fn keysOfAttr(s: *StrSets, t0: ?*Type, attr: []const u8) ?Set {
        if (s.open_classes or s.wild or s.wild_names or s.dyn_stored.contains(attr) or s.attr_escaped.contains(attr)) return null;
        const t: ?*Type = if (t0) |x| (if (x.kind == .optional and x.elem != null) x.elem.? else x) else null;
        const cls: ?[]const u8 = if (t != null and t.?.kind == .instance and s.m.classes.contains(t.?.class_name)) t.?.class_name else null;
        const related = struct {
            fn f(m: *Monomorphizer, c: ?[]const u8, other: []const u8) bool {
                const cn = c orelse return true;
                return m.isSubclassOf(other, cn) or m.isSubclassOf(cn, other);
            }
        }.f;
        if (cls) |cn| {
            if (s.wildFor(cn)) return null;
        } else if (s.wild_classes.count() > 0) return null;
        // (A method or property of that name, or attribute hooks, give the
        // value: not a store.)
        for (s.m.class_order.items) |c| if (related(s.m, cls, c)) {
            if (s.m.classMethod(c, attr) != null) return null;
            if (s.m.classMethod(c, "__getattr__") != null or s.m.classMethod(c, "__getattribute__") != null) return null;
        };
        const key = std.fmt.allocPrint(s.a, "keys:{s}.{s}", .{ cls orelse "*", attr }) catch return null;
        // (Reached again while working it out, `getattr(self, k)` for `k` in
        // its keys: what the rest gives, the least fixed point; whether the
        // keys hold the attribute's own name is checked at the end.)
        if (s.busy.contains(key)) return &.{};
        s.busy.put(key, {}) catch return null;
        defer _ = s.busy.remove(key);
        // Each local bound to it: read only, and bound only there.
        if (s.attr_aliases.get(attr)) |als| for (als.items) |al| {
            const d = al.ctx orelse return null;
            if (!s.aliasReadOnly(d, al.name)) return null;
        };
        // Each call by name that may read it: read only.
        const saved = .{ s.ctx, s.ctx_known, s.ctx_nested, s.loop_floor };
        defer {
            s.ctx = saved[0];
            s.ctx_known = saved[1];
            s.ctx_nested = saved[2];
            s.loop_floor = saved[3];
        }
        for ([_][]const InLoops{ s.getattr_calls.items, s.ns_items.items }, 0..) |refs, ri| for (refs) |gl| {
            const g = gl.ref;
            s.ctx = g.ctx;
            s.ctx_known = true;
            s.ctx_nested = g.nested;
            s.loop_floor = s.loops.items.len;
            for (gl.loops) |l| s.enterLoop(l.name, l.iter);
            defer for (gl.loops) |_| s.leaveLoop();
            // (The object and the name: `getattr(o, k)`; `o.__dict__[k]`, `vars(o)[k]`.)
            const obj: *Node, const name: *Node = if (ri == 0) .{ g.node.data.call.args[0], g.node.data.call.args[1] } else blk: {
                const tg = g.node.data.index.target;
                // (`globals()[k]`, `vars()[k]`: the module's names, no attribute.)
                const o: *Node = if (tg.kind == .member) tg.data.member.target else if (tg.data.call.args.len > 0) tg.data.call.args[0] else continue;
                break :blk .{ o, g.node.data.index.index };
            };
            const names = s.of(name) orelse {
                const ot = s.typeOf(obj);
                const o = if (ot) |x| (if (x.kind == .optional and x.elem != null) x.elem.? else x) else null;
                const may = o == null or o.?.kind != .instance or !s.m.classes.contains(o.?.class_name) or related(s.m, cls, o.?.class_name);
                if (may and (!s.dict_read.contains(g.node) or s.dict_changed.contains(g.node))) return null;
                continue;
            };
            for (names) |nm| if (std.mem.eql(u8, nm, attr) and (!s.dict_read.contains(g.node) or s.dict_changed.contains(g.node))) return null;
        };
        var out = std.ArrayList([]const u8).empty;
        if (s.field_stores.get(attr)) |all| for (all.items) |r| {
            if (!related(s.m, cls, r.cls)) continue;
            s.ctx = r.ctx;
            s.ctx_known = true;
            s.ctx_nested = r.nested;
            s.loop_floor = s.loops.items.len;
            const ks = s.keysOf(r.node) orelse return null;
            for (ks) |x| {
                var dup = false;
                for (out.items) |y| if (std.mem.eql(u8, x, y)) {
                    dup = true;
                };
                if (!dup) out.append(s.a, x) catch return null;
            }
            if (out.items.len > max_set) return null;
        };
        // (A `getattr` over its keys may read the dict itself.)
        for (out.items) |x| if (std.mem.eql(u8, x, attr)) return null;
        return out.items;
    }

    /// Whether the local `name` of the def `d` is bound once (to the
    /// attribute) and only read as a dict (`markDictRead`).
    fn aliasReadOnly(s: *StrSets, d: *Node, name: []const u8) bool {
        if (d.kind != .function_def) return false;
        for (defParams(d)) |p| if (std.mem.eql(u8, p.name, name)) return false;
        const W = struct {
            s: *StrSets,
            name: []const u8,
            binds: u32 = 0,
            bad: bool = false,
            ok: std.AutoHashMapUnmanaged(*Node, void) = .empty,
            changed: std.AutoHashMapUnmanaged(*Node, void) = .empty,
            fn go(w: *@This(), n: *Node) void {
                if (w.bad) return;
                w.binds += InlineTemps.binds(n, w.name);
                markDictRead(n, &w.ok, &w.changed, w.s.a);
                if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, w.name) and
                    (!w.ok.contains(n) or w.changed.contains(n)))
                {
                    w.bad = true;
                    return;
                }
                ast.forEachChild(n, w, go);
            }
        };
        var w = W{ .s = s, .name = name };
        for (d.data.function_def.body) |st| W.go(&w, st);
        return !w.bad and w.binds == 1;
    }

    /// The loop variable of `for v in ...` (or a comprehension's), for the
    /// expressions inside it: the texts of a tuple or list of them, else
    /// not known (`iter` null: the body rebinds it).
    pub fn enterLoop(s: *StrSets, var_name: []const u8, iter: ?*Node) void {
        s.loops.append(s.a, .{ .name = var_name, .set = s.loopSet(iter), .iter = iter }) catch {};
    }

    fn loopSet(s: *StrSets, iter: ?*Node) ?Set {
        const it = iter orelse return null;
        // A dict's keys (`for k in d`, `for k in d.keys()`).
        if (it.kind == .call and it.data.call.callee.kind == .member and it.data.call.args.len == 0 and
            std.mem.eql(u8, it.data.call.callee.data.member.name, "keys")) return s.keysOf(it.data.call.callee.data.member.target);
        // A local bound once to a tuple or list, only read (`names = [...]`,
        // then `for n in names`): that tuple or list.
        if (it.kind == .identifier and s.ctx_known and !s.ctx_nested) if (s.ctx) |d| {
            if (s.local_aliases.get(aliasKey(s.a, d, it.data.identifier.name) orelse return null)) |v| if (v.kind == .tuple or v.kind == .list) {
                if (!s.aliasReadOnly(d, it.data.identifier.name)) return null;
                return s.loopSet(v);
            };
        };
        const els: []*Node = switch (it.kind) {
            .tuple => it.data.tuple.elements,
            .list => it.data.list.elements,
            else => return s.keysOf(it),
        };
        var out = std.ArrayList([]const u8).empty;
        for (els) |e| {
            const es = s.of(e) orelse return null;
            out.appendSlice(s.a, es) catch return null;
        }
        if (out.items.len == 0 or out.items.len > max_set) return null;
        return out.items;
    }

    /// Whether a dict expression (`{"a": f}` or a local bound once to one and
    /// never mutated before `exec(code, ns)`) provably holds no user-class
    /// instances whose methods `exec` could call.
    fn dictNoInstances(s: *StrSets, n: *Node) bool {
        switch (n.kind) {
            .dict => {
                for (n.data.dict.entries) |e| {
                    if (getattrReach(s.typeOf(e.value)) != .nothing) return false;
                }
                return true;
            },
            .identifier => {
                if (!s.ctx_known or s.ctx_nested) return false;
                const d = s.ctx orelse return false;
                if (d.kind != .function_def) return false;
                const nm = n.data.identifier.name;
                for (defParams(d)) |p| if (std.mem.eql(u8, p.name, nm)) return false;
                const val = s.local_aliases.get(aliasKey(s.a, d, nm) orelse return false) orelse return false;
                if (val.kind != .dict or !s.dictNoInstances(val)) return false;
                const W = struct {
                    name: []const u8,
                    binds: u32 = 0,
                    mutated: bool = false,
                    fn go(w: *@This(), x: *Node) void {
                        if (w.mutated) return;
                        w.binds += InlineTemps.binds(x, w.name);
                        switch (x.kind) {
                            .assign => if (x.data.assign.target_node) |tn| if (tn.kind == .index and tn.data.index.target.kind == .identifier and std.mem.eql(u8, tn.data.index.target.data.identifier.name, w.name)) {
                                w.mutated = true;
                                return;
                            },
                            .call => {
                                const cl = x.data.call;
                                if (cl.callee.kind == .member and cl.callee.data.member.target.kind == .identifier and std.mem.eql(u8, cl.callee.data.member.target.data.identifier.name, w.name)) {
                                    for ([_][]const u8{ "update", "setdefault" }) |m| if (std.mem.eql(u8, cl.callee.data.member.name, m)) {
                                        w.mutated = true;
                                        return;
                                    };
                                }
                            },
                            else => {},
                        }
                        ast.forEachChild(x, w, go);
                    }
                };
                var w = W{ .name = nm };
                for (d.data.function_def.body) |st| W.go(&w, st);
                return !w.mutated and w.binds == 1;
            },
            else => return false,
        }
    }

    pub fn leaveLoop(s: *StrSets) void {
        _ = s.loops.pop();
    }
};

/// What the program's calls by name can reach: the names a `getattr` names
/// (`names`), and whether one of them names an attribute only known when it
/// runs (the objects it reaches, by its first argument, in
/// `unknown_nodes`). For `eval`/`exec`, the texts of their code when all are
/// known (`eval_texts`), or `eval_unknown`. `rt`: the program makes classes
/// when it runs (`type(name, bases, ns)`).
pub const ByName = struct {
    names: std.StringHashMap(void),
    /// The texts each `getattr(o, name)` whose name the program fixes can
    /// name, by the call's `Node.uid` (`AttrNames.calls`).
    getattrs: AttrNames,
    /// The same for `setattr(o, name, v)`, `delattr(o, name)` and
    /// `hasattr(o, name)`.
    setattrs: AttrNames,
    delattrs: AttrNames,
    hasattrs: AttrNames,
    unknown_nodes: std.ArrayList(*Node) = .empty,
    /// The objects of `getattr`s of a name not known whose value is only
    /// looked into (`Find.inspected`): their attributes are read by name,
    /// none of their methods is called by name.
    inspect_nodes: std.ArrayList(*Node) = .empty,
    /// The texts the names of `getattr`s start with when the rest is not
    /// known (`getattr(self, '_handle_' + kind)`): those reach the methods
    /// whose names start so, not every one.
    prefixes: std.ArrayList([]const u8) = .empty,
    eval_used: bool = false,
    /// True when `eval`/`exec` can see module globals (1-arg, `None`,
    /// `globals()`/`vars()`, or known code containing `import`).
    eval_global: bool = false,
    eval_unknown: bool = false,
    eval_texts: std.ArrayList([]const u8) = .empty,
    rt: bool = false,
    /// The `bases` of each `type(name, bases, ns)`: what a class made when
    /// the program runs inherits (its methods, reached by name).
    rt_bases: std.ArrayList(*Node) = .empty,
    /// What the `unknown_nodes` reach: objects of any class (`unknown_all`),
    /// else of these classes (`unknown_classes`).
    unknown_all: bool = false,
    unknown_classes: usize = 0,
};

/// The names the calls of one of `setattr`/`delattr`/`hasattr` take: those
/// the program fixes (`names`), and the objects of the calls whose name is
/// only known when it runs (`unknown`, the call's first argument as the
/// specialization it is in typed it).
pub const AttrNames = struct {
    names: std.StringHashMap(void),
    unknown: std.ArrayList(*Node) = .empty,
    /// The texts each call whose name the program fixes can name, by the
    /// call's `Node.uid` (one call's, not every call's: `names`).
    calls: std.AutoHashMap(u32, Set),

    fn init(a: std.mem.Allocator) AttrNames {
        return .{ .names = std.StringHashMap(void).init(a), .calls = std.AutoHashMap(u32, Set).init(a) };
    }

    /// A copy in `a`.
    fn dupe(x: *const AttrNames, a: std.mem.Allocator) !AttrNames {
        var out = AttrNames.init(a);
        var it = x.names.keyIterator();
        while (it.next()) |k| try out.names.put(try a.dupe(u8, k.*), {});
        try out.unknown.appendSlice(a, x.unknown.items);
        var cit = x.calls.iterator();
        while (cit.next()) |e| {
            const set = try a.alloc([]const u8, e.value_ptr.len);
            for (e.value_ptr.*, set) |t, *d| d.* = try a.dupe(u8, t);
            try out.calls.put(e.key_ptr.*, set);
        }
        return out;
    }
};

/// What a `getattr` of a name not known on an object of type `t` reaches:
/// the methods of a class of the program (and of its subclasses), of any
/// (a value of any type, or not typed), or none of them (a function, a
/// number, a text, a container...: `getattr(wrapped, attr)` of
/// functools.update_wrapper reads a function's attributes).
pub const GetattrReach = union(enum) { nothing, class: []const u8, all };

pub fn getattrReach(t0: ?*Type) GetattrReach {
    const t = t0 orelse return .all;
    const inner = if (t.kind == .optional and t.elem != null) t.elem.? else t;
    return switch (inner.kind) {
        .instance => .{ .class = inner.class_name },
        .func, .closure, .closure_union, .bound, .int, .float, .bool, .string, .list, .dict, .set, .tuple, .bytes, .bytearray, .range, .slice, .none, .generator => .nothing,
        else => .all,
    };
}

/// `ByName` of the code the program runs (`Reached`). What a call by name
/// reaches can reach further calls by name, and a parameter of a function
/// reached by name is no longer known: until nothing new turns up.
pub fn byName(a: std.mem.Allocator, m: *Monomorphizer, program: *Node) !ByName {
    // (The work of one pass in an arena of its own: only what it finds is
    // kept, in `a`.)
    var work = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer work.deinit();
    const wa = work.allocator();
    var esc_names = std.StringHashMap(void).init(wa);
    var esc_classes = std.StringHashMap(void).init(wa);
    var esc_all = false;
    var esc_eval = false;
    var s = try StrSets.init(wa, m, program);
    var c = StrSets.Collect{};
    const reach = try Reached.of(wa, m, program);
    const roots = reach.roots.items;
    try s.collect(roots, &c);
    while (true) {
        try s.escape(.{ .names = &esc_names, .classes = &esc_classes, .all = esc_all, .eval_all = esc_eval });
        s.busy.clearRetainingCapacity();
        var r = ByName{ .names = std.StringHashMap(void).init(wa), .getattrs = AttrNames.init(wa), .setattrs = AttrNames.init(wa), .delattrs = AttrNames.init(wa), .hasattrs = AttrNames.init(wa) };
        var w = Find{ .r = &r, .a = wa };
        s.walk(roots, &w);
        // What this round reached by name, for the parameters of the next.
        var grew = false;
        var nit = r.names.keyIterator();
        while (nit.next()) |k| if (!esc_names.contains(k.*)) {
            try esc_names.put(k.*, {});
            grew = true;
        };
        const all = r.rt or r.eval_unknown;
        var unknown_all = false;
        var unknown_classes = std.StringHashMap(void).init(wa);
        for (r.unknown_nodes.items) |o| switch (getattrReach(s.typeOf(o))) {
            .nothing => {},
            .class => |cn| {
                try unknown_classes.put(cn, {});
                if (!esc_classes.contains(cn)) {
                    try esc_classes.put(cn, {});
                    grew = true;
                }
            },
            .all => {
                unknown_all = true;
                if (!esc_all) {
                    esc_all = true;
                    grew = true;
                }
            },
        };
        if (all and !esc_all) {
            esc_all = true;
            grew = true;
        }
        if (r.eval_unknown and !esc_eval) {
            esc_eval = true;
            grew = true;
        }
        if (grew) continue;
        // Kept in `a`.
        var out = ByName{
            .names = std.StringHashMap(void).init(a),
            .getattrs = try r.getattrs.dupe(a),
            .setattrs = try r.setattrs.dupe(a),
            .delattrs = try r.delattrs.dupe(a),
            .hasattrs = try r.hasattrs.dupe(a),
            .eval_used = r.eval_used,
            .eval_global = r.eval_global,
            .eval_unknown = r.eval_unknown,
            .rt = r.rt,
            .unknown_all = unknown_all,
            .unknown_classes = unknown_classes.count(),
        };
        var oit = r.names.keyIterator();
        while (oit.next()) |k| try out.names.put(try a.dupe(u8, k.*), {});
        try out.unknown_nodes.appendSlice(a, r.unknown_nodes.items);
        try out.inspect_nodes.appendSlice(a, r.inspect_nodes.items);
        for (r.prefixes.items) |x| try out.prefixes.append(a, try a.dupe(u8, x));
        try out.rt_bases.appendSlice(a, r.rt_bases.items);
        for (r.eval_texts.items) |x| try out.eval_texts.append(a, try a.dupe(u8, x));
        return out;
    }
}

/// The calls by name of the program's code (`byName`).
const Find = struct {
    r: *ByName,
    a: std.mem.Allocator,
    /// The `getattr`s whose value is only looked into (the object of another
    /// `getattr` or a `hasattr`, an operand of text formatting, what `repr`
    /// or `len` take): what they reach is read, never called by name.
    inspected: std.AutoHashMapUnmanaged(*Node, void) = .empty,

    /// `n`, a `getattr`'s value, is only looked into where it is.
    fn inspect(w: *Find, n: *Node) void {
        if (n.kind == .call and n.data.call.callee.kind == .identifier and std.mem.eql(u8, n.data.call.callee.data.identifier.name, "getattr"))
            w.inspected.put(w.a, n, {}) catch {};
    }

    /// `n` is only tested for its truth (a condition, `not x`, the operands
    /// of `and`/`or` there).
    fn inspectCond(w: *Find, n: *Node) void {
        if (n.kind == .binary_op and (n.data.binary_op.op == .logic_and or n.data.binary_op.op == .logic_or)) {
            w.inspectCond(n.data.binary_op.left);
            w.inspectCond(n.data.binary_op.right);
        } else if (n.kind == .unary_op and n.data.unary_op.op == .not) {
            w.inspectCond(n.data.unary_op.operand);
        } else w.inspect(n);
    }

    /// The text a name computed by the program starts with (`'_handle_' +
    /// kind`, `f"do_{cmd}"`, `'visit_%s' % t`), when it starts with one.
    fn namePrefix(n: *Node) ?[]const u8 {
        const pre: ?[]const u8 = switch (n.kind) {
            .binary_op => if (n.data.binary_op.op == .add)
                (if (n.data.binary_op.left.kind == .string_literal) n.data.binary_op.left.data.string_literal.value else namePrefix(n.data.binary_op.left))
            else if (n.data.binary_op.op == .mod and n.data.binary_op.left.kind == .string_literal) blk: {
                const t = n.data.binary_op.left.data.string_literal.value;
                break :blk t[0 .. std.mem.indexOfScalar(u8, t, '%') orelse t.len];
            } else null,
            .fstring => if (n.data.fstring.parts.len > 0 and n.data.fstring.parts[0].kind == .string_literal) n.data.fstring.parts[0].data.string_literal.value else null,
            else => null,
        };
        // (A text of one letter, `_`, says little: as good as none.)
        const p = pre orelse return null;
        return if (p.len >= 2) p else null;
    }

    /// A function's variables set to what a `getattr` gives (`value =
    /// getattr(wrapped, attr)`) that it only looks into or stores by name
    /// (`setattr(wrapper, attr, value)`, functools' `update_wrapper`):
    /// those `getattr`s are looked into too.
    fn flowInspect(w: *Find, body: []const *Node) void {
        // (Its assignments at any depth of its blocks, not those of a
        // function inside it: that one's own.)
        const Sets = struct {
            w: *Find,
            body: []const *Node,
            fn go(c: *@This(), st: *Node) void {
                if (st.kind == .function_def or st.kind == .class_def or st.kind == .lambda_expr) return;
                if (st.kind == .assign and st.data.assign.target_node == null) {
                    const v = st.data.assign.value;
                    if (v.kind == .call and v.data.call.callee.kind == .identifier and std.mem.eql(u8, v.data.call.callee.data.identifier.name, "getattr")) {
                        var u = Uses{ .name = st.data.assign.target, .parent = st };
                        for (c.body) |b| u.visit(b);
                        if (u.ok) c.w.inspected.put(c.w.a, v, {}) catch {};
                    }
                }
                ast.forEachChild(st, c, go);
            }
        };
        var c = Sets{ .w = w, .body = body };
        for (body) |st| c.go(st);
    }

    /// Every read of `name` in a function is one that only looks into its
    /// value (`flowInspect`).
    const Uses = struct {
        name: []const u8,
        parent: *Node,
        ok: bool = true,
        fn visit(u: *Uses, n: *Node) void {
            if (!u.ok) return;
            if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, u.name) and !lookedInto(u.parent, n)) {
                u.ok = false;
                return;
            }
            // (Whatever else binds it, every read of it is what is checked:
            // none calls what it holds. A name of the module or of an outer
            // function, `global`/`nonlocal`, is read elsewhere too.)
            if (n.kind == .global_stmt or n.kind == .nonlocal_stmt) {
                const names = if (n.kind == .global_stmt) n.data.global_stmt.names else n.data.nonlocal_stmt.names;
                for (names) |nm| if (std.mem.eql(u8, nm, u.name)) {
                    u.ok = false;
                    return;
                };
            }
            const saved = u.parent;
            u.parent = n;
            ast.forEachChild(n, u, visit);
            u.parent = saved;
        }
        fn lookedInto(p: *Node, n: *Node) bool {
            return switch (p.kind) {
                .member => p.data.member.target == n,
                .index => p.data.index.target == n,
                .for_stmt => p.data.for_stmt.iter == n,
                .if_stmt => p.data.if_stmt.cond == n,
                .while_stmt => p.data.while_stmt.cond == n,
                .if_expr => p.data.if_expr.cond == n,
                .unary_op => p.data.unary_op.op == .not,
                .binary_op => switch (p.data.binary_op.op) {
                    .eq, .neq, .lt, .gt, .le, .ge, .is, .is_not, .in, .not_in => true,
                    else => false,
                },
                .call => blk: {
                    const c = p.data.call;
                    if (c.callee.kind != .identifier) break :blk false;
                    const f = c.callee.data.identifier.name;
                    if (std.mem.eql(u8, f, "setattr")) break :blk c.args.len == 3 and c.args[2] == n;
                    if (std.mem.eql(u8, f, "getattr") or std.mem.eql(u8, f, "hasattr")) break :blk c.args.len > 0 and c.args[0] == n;
                    for ([_][]const u8{ "repr", "str", "format", "print", "len", "isinstance", "callable", "type", "id", "hash", "bool" }) |b|
                        if (std.mem.eql(u8, f, b)) break :blk true;
                    break :blk false;
                },
                else => false,
            };
        }
    };

    pub fn rootBody(w: *Find, b: []const *Node) void {
        w.flowInspect(b);
    }

    pub fn node(w: *Find, s: *StrSets, n: *Node) void {
        if (n.kind == .function_def) w.flowInspect(n.data.function_def.body);
        // (Text formatting looks into its operands: `"%r" % (k, getattr(o, k))`.
        // The nodes are walked after their parent.)
        if (n.kind == .binary_op and n.data.binary_op.op == .mod) {
            const r = n.data.binary_op.right;
            if (r.kind == .tuple) {
                for (r.data.tuple.elements) |e| w.inspect(e);
            } else w.inspect(r);
        }
        // (So do conditions and comparisons: `if getattr(o, k, None):`,
        // `getattr(o, k) is None`.)
        switch (n.kind) {
            .if_stmt => w.inspectCond(n.data.if_stmt.cond),
            .while_stmt => w.inspectCond(n.data.while_stmt.cond),
            .if_expr => w.inspectCond(n.data.if_expr.cond),
            .unary_op => if (n.data.unary_op.op == .not) w.inspectCond(n.data.unary_op.operand),
            // (What its attribute or item is, or what it iterates: read
            // from it, `getattr(o, k).values()`, `getattr(o, k)[i]`.)
            .member => w.inspect(n.data.member.target),
            .index => w.inspect(n.data.index.target),
            .for_stmt => w.inspect(n.data.for_stmt.iter),
            .binary_op => switch (n.data.binary_op.op) {
                .eq, .neq, .lt, .gt, .le, .ge, .is, .is_not, .in, .not_in => {
                    w.inspect(n.data.binary_op.left);
                    w.inspect(n.data.binary_op.right);
                },
                else => {},
            },
            else => {},
        }
        if (n.kind != .call) return;
        const c = n.data.call;
        if (c.callee.kind != .identifier) return;
        const fname = c.callee.data.identifier.name;
        // The built-ins that only look into what they take (its object, or
        // the value to show or test): never call it by name.
        if ((std.mem.eql(u8, fname, "getattr") or std.mem.eql(u8, fname, "hasattr")) and c.args.len >= 2) {
            w.inspect(c.args[0]);
        } else for ([_][]const u8{ "repr", "str", "format", "print", "len", "isinstance", "callable", "type", "id", "hash", "bool" }) |b| {
            if (!std.mem.eql(u8, fname, b)) continue;
            for (c.args) |a| w.inspect(a);
            break;
        }
        if (std.mem.eql(u8, fname, "getattr") and c.args.len >= 2) {
            if (s.of(c.args[1])) |set| {
                for (set) |x| if (!w.r.names.contains(x)) w.r.names.put(x, {}) catch {};
                if (n.uid != 0) w.r.getattrs.calls.put(n.uid, set) catch {};
            } else if (w.inspected.contains(n)) {
                // (What it reaches is only looked into: no method of it is
                // called by name.)
                w.r.inspect_nodes.append(w.a, c.args[0]) catch {};
            } else if (namePrefix(c.args[1])) |pre| {
                // (Its attributes are read by name; of its methods, those
                // whose names start so may be called.)
                w.r.inspect_nodes.append(w.a, c.args[0]) catch {};
                w.r.prefixes.append(w.a, pre) catch {};
            } else {
                w.r.unknown_nodes.append(w.a, c.args[0]) catch {};
                if (@import("instances.zig").trace_dyn) @import("mod.zig").dbgPrint("zy: getattr of a name not known at {s}:{d} (object: {s})\n", .{ if (n.file < ast.files.items.len) ast.files.items[n.file] else "?", n.line, if (s.typeOf(c.args[0])) |t| @tagName(t.kind) else "untyped" });
            }
            return;
        }
        if (c.args.len >= 2) for ([_]struct { []const u8, *AttrNames }{ .{ "setattr", &w.r.setattrs }, .{ "delattr", &w.r.delattrs }, .{ "hasattr", &w.r.hasattrs } }) |e| {
            if (!std.mem.eql(u8, fname, e[0])) continue;
            if (s.of(c.args[1])) |set| {
                for (set) |x| e[1].names.put(x, {}) catch {};
                if (n.uid != 0) e[1].calls.put(n.uid, set) catch {};
            } else e[1].unknown.append(w.a, c.args[0]) catch {};
            return;
        };
        // An object given to a C extension (`ext.f(obj)`, desugar
        // `capiRewrite`): the extension may call any of its methods by name
        // (`_csv.writer(f)` calls `f.write`).
        if (std.mem.eql(u8, fname, "__zy___zycapi_call") and c.args.len == 4) {
            if (c.args[2].kind == .tuple) for (c.args[2].data.tuple.elements) |e| w.r.unknown_nodes.append(w.a, e) catch {};
            if (c.args[3].kind == .dict) for (c.args[3].data.dict.entries) |e| w.r.unknown_nodes.append(w.a, e.value) catch {};
            return;
        }
        if (std.mem.eql(u8, fname, "type") and c.args.len == 3) {
            if (@import("instances.zig").trace_dyn) @import("mod.zig").dbgPrint("zy: a class made when the program runs at {s}:{d}\n", .{ if (n.file < ast.files.items.len) ast.files.items[n.file] else "?", n.line });
            w.r.rt = true;
            w.r.rt_bases.append(w.a, c.args[1]) catch {};
        }
        if (std.mem.eql(u8, fname, "eval") or std.mem.eql(u8, fname, "exec")) {
            w.r.eval_used = true;
            const explicit_ns = c.args.len >= 2 and c.args[1].kind != .none_literal and s.namespaceOf(c.args[1]) == .none;
            if (c.args.len >= 1) if (s.of(c.args[0])) |set| {
                for (set) |x| {
                    w.r.eval_texts.append(w.a, x) catch {};
                    if (!explicit_ns or std.mem.indexOf(u8, x, "import") != null) w.r.eval_global = true;
                }
                return;
            };
            if (!explicit_ns) {
                w.r.eval_global = true;
                w.r.eval_unknown = true;
            } else if (!s.dictNoInstances(c.args[1])) {
                w.r.unknown_nodes.append(w.a, c.args[1]) catch {};
            }
        }
    }
};

