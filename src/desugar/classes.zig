//! Class passes: redefinitions, `__class_getitem__`, descriptors,
//! `__new__`, generator methods, `__init_subclass__`, enum classes, type
//! comparisons, unbound method calls, pruning unused module classes,
//! docstrings.
//!
//! Part of `desugar.zig` (split from it; the index re-exports every name).

const std = @import("std");
const ast = @import("../ast.zig");
const lexer = @import("../lexer.zig");
const parser = @import("../parser.zig");
const decorators = @import("../decorators.zig");
const clone = @import("../ast/clone.zig");
const Node = ast.Node;
const Diag = struct { msg: []const u8, line: usize, col: usize, file: u16 };
const run = @import("../desugar.zig").run;
const lambdaDefs = @import("functions_and_values.zig").lambdaDefs;
const isCopyCapture = @import("functions_and_values.zig").isCopyCapture;
const lambdaValues = @import("functions_and_values.zig").lambdaValues;
const loopVarCells = @import("functions_and_values.zig").loopVarCells;
const bindsDeep = @import("functions_and_values.zig").bindsDeep;
const builtinValues = @import("functions_and_values.zig").builtinValues;
const exceptStar = @import("exceptions_and_with.zig").exceptStar;
const withInGenerators = @import("exceptions_and_with.zig").withInGenerators;
const starUnpackSources = @import("loops_and_scopes.zig").starUnpackSources;
const objectAttrCalls = @import("functions_and_values.zig").objectAttrCalls;
const posOnlyKwargs = @import("functions_and_values.zig").posOnlyKwargs;
const partialDefs = @import("functions_and_values.zig").partialDefs;
const replaceKeepFormat = @import("inline_and_constants.zig").replaceKeepFormat;
const InlineTemps = @import("inline_and_constants.zig").InlineTemps;
const constProp = @import("inline_and_constants.zig").constProp;
const ConstProp = @import("inline_and_constants.zig").ConstProp;
const MatchCtx = @import("match.zig").MatchCtx;
const MapCtx = @import("match.zig").MapCtx;
const capiRewrite = @import("modules_and_libs.zig").capiRewrite;
const subprocessText = @import("modules_and_libs.zig").subprocessText;
const gradPrelink = @import("modules_and_libs.zig").gradPrelink;
const loopVarsAfter = @import("loops_and_scopes.zig").loopVarsAfter;
const collectFors = @import("loops_and_scopes.zig").collectFors;
const usedOutside = @import("loops_and_scopes.zig").usedOutside;
const Level = @import("loops_and_scopes.zig").Level;
const findPath = @import("loops_and_scopes.zig").findPath;
const findPathIn = @import("loops_and_scopes.zig").findPathIn;
const Scan = @import("loops_and_scopes.zig").Scan;
const scanAfter = @import("loops_and_scopes.zig").scanAfter;
const mentions = @import("loops_and_scopes.zig").mentions;
const usedAnywhere = @import("loops_and_scopes.zig").usedAnywhere;
const walkBody = @import("loops_and_scopes.zig").walkBody;
const expandUnpacks = @import("loops_and_scopes.zig").expandUnpacks;
const powCalls = @import("inline_and_constants.zig").powCalls;
const bareRaise = @import("exceptions_and_with.zig").bareRaise;
const mutableDefault = @import("default_args.zig").mutableDefault;
const Guarded = @import("default_args.zig").Guarded;
const renameVar = @import("default_args.zig").renameVar;
const hoistable = @import("default_args.zig").hoistable;
const callableValues = @import("functions_and_values.zig").callableValues;
const zigReservedNames = @import("functions_and_values.zig").zigReservedNames;
const NameSet = @import("functions_and_values.zig").NameSet;
const boundNames = @import("functions_and_values.zig").boundNames;
const cmYieldSlot = @import("exceptions_and_with.zig").cmYieldSlot;
const countYields = @import("exceptions_and_with.zig").countYields;
const contextlibWith = @import("exceptions_and_with.zig").contextlibWith;
const unittestMain = @import("modules_and_libs.zig").unittestMain;
const asyncFors = @import("loops_and_scopes.zig").asyncFors;
const poolMethods = @import("modules_and_libs.zig").poolMethods;
const reGroupCount = @import("modules_and_libs.zig").reGroupCount;
const reCalls = @import("modules_and_libs.zig").reCalls;
const compScopes = @import("loops_and_scopes.zig").compScopes;
const delNames = @import("exceptions_and_with.zig").delNames;
const deletedRest = @import("exceptions_and_with.zig").deletedRest;
const raiseUnbound = @import("exceptions_and_with.zig").raiseUnbound;
const noneDefaultArgs = @import("default_args.zig").noneDefaultArgs;
const guardedDefault = @import("default_args.zig").guardedDefault;

/// `def f` más de una vez en el módulo: en Python cada llamada usa la
/// definición vigente en ese punto. Cada redefinición recibe un nombre propio
/// (`f__zy_r2`) y las sentencias que la siguen, hasta la próxima, la nombran a
/// ella.
pub fn redefinitions(a: std.mem.Allocator, program: *Node) !void {
    const body = program.data.program.body;
    var count = std.StringHashMap(u32).init(a);
    for (body) |st| if (st.kind == .function_def or st.kind == .class_def) {
        const nm = if (st.kind == .function_def) st.data.function_def.name else st.data.class_def.name;
        const e = try count.getOrPut(nm);
        if (!e.found_existing) e.value_ptr.* = 0;
        e.value_ptr.* += 1;
    };
    var cur = std.StringHashMap([]const u8).init(a); // nombre -> versión vigente
    var seen = std.StringHashMap(u32).init(a);
    const Ren = struct {
        map: *std.StringHashMap([]const u8),
        fn go(r: *@This(), n: *Node) void {
            if (n.kind == .identifier) {
                if (r.map.get(n.data.identifier.name)) |nm| n.data.identifier.name = nm;
            }
            if (n.kind == .class_def) {
                for (n.data.class_def.bases) |*b| {
                    if (r.map.get(b.*)) |nm| b.* = nm;
                }
            }
            ast.forEachChild(n, r, go);
        }
    };
    var ren = Ren{ .map = &cur };
    for (body) |st| {
        // Una redefinición toma su nombre nuevo antes de mirar las
        // referencias: dentro de ella (la recursión, `C.x` en sus métodos) el
        // nombre ya es el suyo.
        if (st.kind == .function_def or st.kind == .class_def) {
            const nm = if (st.kind == .function_def) st.data.function_def.name else st.data.class_def.name;
            if ((count.get(nm) orelse 1) >= 2) {
                const e = try seen.getOrPut(nm);
                if (!e.found_existing) e.value_ptr.* = 0;
                e.value_ptr.* += 1;
                if (e.value_ptr.* == 1) {
                    // La primera conserva el nombre.
                    _ = cur.remove(nm);
                } else {
                    const fresh = try std.fmt.allocPrint(a, "{s}__zy_r{d}", .{ nm, e.value_ptr.* });
                    if (st.kind == .function_def) {
                        st.data.function_def.name = fresh;
                    } else {
                        st.data.class_def.name = fresh;
                        for (st.data.class_def.methods) |m| {
                            if (m.kind == .function_def) m.data.function_def.class_name = fresh;
                        }
                    }
                    try cur.put(nm, fresh);
                }
            }
        }
        // Las referencias de esta sentencia, a la versión vigente.
        if (cur.count() > 0) Ren.go(&ren, st);
    }
}


/// `C[x]` on a class that defines `__class_getitem__`: the call
/// `C.__class_getitem__(x)`. The method is implicitly a class method.
pub fn classGetitem(a: std.mem.Allocator, program: *Node) !void {
    // `__class_getitem__ = classmethod(GenericAlias)` (CPython's own modules:
    // `queue.Queue`, `graphlib.TopologicalSorter`...) only makes `C[int]`
    // usable in annotations. Here `C[...]` is `C` itself and the attribute
    // goes away (`GenericAlias` objects have no use in a compiled program).
    var aliases = std.StringHashMap(void).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) {
        const cd = &st.data.class_def;
        var keep = std.ArrayList(*Node).empty;
        for (cd.class_attrs) |ca| {
            if (ca.kind == .assign and ca.data.assign.target_node == null and
                std.mem.eql(u8, ca.data.assign.target, "__class_getitem__") and
                ca.data.assign.value.kind == .call and ca.data.assign.value.data.call.args.len == 1 and
                ca.data.assign.value.data.call.args[0].kind == .identifier and
                std.mem.endsWith(u8, ca.data.assign.value.data.call.args[0].data.identifier.name, "GenericAlias"))
            {
                try aliases.put(cd.name, {});
                continue;
            }
            try keep.append(a, ca);
        }
        cd.class_attrs = keep.items;
        // (One built on `typing.Generic`/`Protocol` too.)
        if (cd.generic) try aliases.put(cd.name, {});
    };
    // Its subclasses are subscripted the same way (`Sub[int]`).
    {
        var grew_a = aliases.count() > 0;
        while (grew_a) {
            grew_a = false;
            for (program.data.program.body) |st| if (st.kind == .class_def and !aliases.contains(st.data.class_def.name)) {
                for (st.data.class_def.bases) |b| if (aliases.contains(b)) {
                    try aliases.put(st.data.class_def.name, {});
                    grew_a = true;
                    break;
                };
            };
        }
    }
    if (aliases.count() > 0) {
        // `C[int](...)` builds a `C`; `C[int]` as a value is the
        // `GenericAlias` (`__origin__`, `__args__`, called it builds the
        // origin), `__zy_generic_alias`.
        const W = struct {
            a: std.mem.Allocator,
            aliases: *std.StringHashMap(void),
            fn aliasOf(w: *@This(), n: *Node) ?*Node {
                if (n.kind != .index) return null;
                const t = n.data.index.target;
                if (t.kind != .identifier or !w.aliases.contains(t.data.identifier.name)) return null;
                return t;
            }
            fn go(w: *@This(), n: *Node) void {
                if (n.kind == .call) if (w.aliasOf(n.data.call.callee)) |t| {
                    n.data.call.callee = t;
                };
                ast.forEachChild(n, w, go);
                const t = w.aliasOf(n) orelse return;
                const callee = w.a.create(Node) catch return;
                callee.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = "__zy_sys___zy_generic_alias" } } };
                const args = w.a.alloc(*Node, 2) catch return;
                args[0] = t;
                args[1] = n.data.index.index;
                n.* = .{ .kind = .call, .line = n.line, .col = n.col, .file = n.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
            }
        };
        var w = W{ .a = a, .aliases = &aliases };
        for (program.data.program.body) |st| w.go(st);
    }
    var classes = std.StringHashMap(void).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) {
        for (st.data.class_def.methods) |m| {
            if (m.kind != .function_def or !std.mem.eql(u8, m.data.function_def.name, "__class_getitem__")) continue;
            try classes.put(st.data.class_def.name, {});
            const fd = &m.data.function_def;
            var has = false;
            for (fd.decorators) |d| if (d.kind == .identifier and std.mem.eql(u8, d.data.identifier.name, "classmethod")) {
                has = true;
            };
            if (!has) {
                const d = try a.create(Node);
                d.* = .{ .kind = .identifier, .line = m.line, .col = m.col, .file = m.file, .data = .{ .identifier = .{ .name = "classmethod" } } };
                fd.decorators = try std.mem.concat(a, *Node, &.{ fd.decorators, &.{d} });
            }
        }
    };
    if (classes.count() == 0) return;
    // Subclasses inherit it: `Sub[x]` is `Sub.__class_getitem__(x)`.
    var grew = true;
    while (grew) {
        grew = false;
        for (program.data.program.body) |st| if (st.kind == .class_def and !classes.contains(st.data.class_def.name)) {
            for (st.data.class_def.bases) |b| if (classes.contains(b)) {
                try classes.put(st.data.class_def.name, {});
                grew = true;
                break;
            };
        };
    }
    const V = struct {
        a: std.mem.Allocator,
        classes: *std.StringHashMap(void),
        fn go(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, go);
            if (n.kind != .index) return;
            const t = n.data.index.target;
            if (t.kind != .identifier or !v.classes.contains(t.data.identifier.name)) return;
            const mem = v.a.create(Node) catch return;
            mem.* = .{ .kind = .member, .line = n.line, .col = n.col, .file = n.file, .data = .{ .member = .{ .target = t, .name = "__class_getitem__" } } };
            const args = v.a.alloc(*Node, 1) catch return;
            args[0] = n.data.index.index;
            n.kind = .call;
            n.data = .{ .call = .{ .callee = mem, .args = args } };
        }
    };
    var v = V{ .a = a, .classes = &classes };
    for (program.data.program.body) |st| v.go(st);
}


/// `staticmethod(f)` / `classmethod(f)` called as functions (not as
/// decorators): the descriptor that holds `f`
/// (`__zy_sys___zy_descr_wrap(f, 1|2)`, rt_dynmeth.zig), which a class
/// variable gives through `__zy_descr_get` as Python's would. (Unless the
/// program defines the name itself.)
pub fn descrWrapCalls(a: std.mem.Allocator, program: *Node) !void {
    for (program.data.program.body) |st| {
        const nm: []const u8 = switch (st.kind) {
            .function_def => st.data.function_def.name,
            .class_def => st.data.class_def.name,
            .assign => st.data.assign.target,
            else => continue,
        };
        if (std.mem.eql(u8, nm, "staticmethod") or std.mem.eql(u8, nm, "classmethod")) return;
    }
    const V = struct {
        a: std.mem.Allocator,
        /// `ca` is `f = staticmethod(f)` of an undecorated def `f` of class
        /// `cls`: the def decorated (and the assignment goes).
        fn ownDefWrap(v: *@This(), cls: *Node, ca: *Node) bool {
            if (ca.kind != .assign or ca.data.assign.target_node != null or ca.data.assign.extra_targets.len != 0) return false;
            const val = ca.data.assign.value;
            if (val.kind != .call or val.data.call.callee.kind != .identifier or val.data.call.args.len != 1 or val.data.call.kwargs.len != 0) return false;
            const dn = val.data.call.callee.data.identifier.name;
            if (!std.mem.eql(u8, dn, "staticmethod") and !std.mem.eql(u8, dn, "classmethod")) return false;
            const arg = val.data.call.args[0];
            if (arg.kind != .identifier or !std.mem.eql(u8, arg.data.identifier.name, ca.data.assign.target)) return false;
            for (cls.data.class_def.methods) |m| {
                if (m.kind != .function_def or !std.mem.eql(u8, m.data.function_def.name, ca.data.assign.target)) continue;
                if (m.data.function_def.decorators.len > 0) return false;
                const d = v.a.create(Node) catch return false;
                d.* = .{ .kind = .identifier, .line = m.line, .col = m.col, .file = m.file, .data = .{ .identifier = .{ .name = dn } } };
                const ds = v.a.alloc(*Node, 1) catch return false;
                ds[0] = d;
                m.data.function_def.decorators = ds;
                return true;
            }
            return false;
        }
        fn go(v: *@This(), n: *Node) void {
            // In a class body, `f = staticmethod(f)` / `f = classmethod(f)`
            // of a def `f` of the class: that def, of that kind (no
            // receiver; the class as its first argument), as the decorator
            // gives it.
            if (n.kind == .class_def) {
                var keep = std.ArrayList(*Node).empty;
                for (n.data.class_def.class_attrs) |ca| {
                    if (v.ownDefWrap(n, ca)) continue;
                    keep.append(v.a, ca) catch return;
                }
                n.data.class_def.class_attrs = keep.items;
            }
            ast.forEachChild(n, v, go);
            if (n.kind != .call or n.data.call.callee.kind != .identifier or n.data.call.args.len != 1 or n.data.call.kwargs.len != 0) return;
            const cn = n.data.call.callee.data.identifier.name;
            const kind: i128 = if (std.mem.eql(u8, cn, "staticmethod")) 1 else if (std.mem.eql(u8, cn, "classmethod")) 2 else return;
            const k = v.a.create(Node) catch return;
            k.* = .{ .kind = .int_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .int_literal = .{ .text = if (kind == 1) "1" else "2", .value = kind } } };
            const args = v.a.alloc(*Node, 2) catch return;
            args[0] = n.data.call.args[0];
            args[1] = k;
            n.data.call.callee.data.identifier.name = "__zy_sys___zy_descr_wrap";
            n.data.call.args = args;
        }
    };
    var v = V{ .a = a };
    for (program.data.program.body) |st| v.go(st);
}

/// `property(fget, fset, fdel, doc)` called anywhere but as the value of a
/// class statement's name (`classPropertyCalls` lowers those): a property
/// made when the program runs (`__zy_sys___zy_property`, rt_rtclass.zig), a
/// data descriptor for a class made at run time (`type(name, bases, ns)`).
/// (Unless the program defines the name itself.)
pub fn propertyCalls(a: std.mem.Allocator, program: *Node) !void {
    for (program.data.program.body) |st| {
        const nm: []const u8 = switch (st.kind) {
            .function_def => st.data.function_def.name,
            .class_def => st.data.class_def.name,
            .assign => st.data.assign.target,
            else => continue,
        };
        if (std.mem.eql(u8, nm, "property")) return;
    }
    const V = struct {
        a: std.mem.Allocator,
        fn go(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, go);
            if (n.kind != .call or n.data.call.callee.kind != .identifier or !std.mem.eql(u8, n.data.call.callee.data.identifier.name, "property")) return;
            const c = n.data.call;
            if (c.star_args != null or c.star_kwargs != null or c.args.len > 4) return;
            const names = [_][]const u8{ "fget", "fset", "fdel", "doc" };
            const args = v.a.alloc(*Node, 4) catch return;
            for (&names, 0..) |pn, i| {
                var val: ?*Node = if (i < c.args.len) c.args[i] else null;
                for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, pn)) {
                    val = kw.value;
                };
                args[i] = val orelse blk: {
                    const none = v.a.create(Node) catch return;
                    none.* = .{ .kind = .none_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .none_literal = {} } };
                    break :blk none;
                };
            }
            for (c.kwargs) |kw| {
                var known = false;
                for (&names) |pn| if (std.mem.eql(u8, kw.name, pn)) {
                    known = true;
                };
                if (!known) return;
            }
            n.data.call.callee.data.identifier.name = "__zy_sys___zy_property";
            n.data.call.args = args;
            n.data.call.kwargs = &.{};
        }
    };
    var v = V{ .a = a };
    for (program.data.program.body) |st| v.go(st);
}

/// A method whose first parameter is `*args` (`def m(*a, **k)`, also a
/// decorator's wrapper made a method): the object it is called on is the
/// first item of `a`, as Python binds it. It takes the object in a
/// parameter of its own: `def m(__zy_self, *__zy_va_a, **k)`, `a` being
/// `(__zy_self,) + __zy_va_a` where the body reads it, and `f(*a)` (with `a`
/// never rebound) `f(__zy_self, *__zy_va_a)`.
pub fn methodSelfInVarargs(a: std.mem.Allocator, program: *Node) !void {
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        for (st.data.class_def.methods) |m| {
            if (m.kind != .function_def) continue;
            const fd = &m.data.function_def;
            if (fd.params.len == 0 or !fd.params[0].is_vararg) continue;
            var static = false;
            for (fd.decorators) |d| if (d.kind == .identifier and std.mem.eql(u8, d.data.identifier.name, "staticmethod")) {
                static = true;
            };
            if (static) continue;
            const va = fd.params[0].name;
            const rest = try std.fmt.allocPrint(a, "__zy_va_{s}", .{va});
            const ps = try a.alloc(ast.Param, fd.params.len + 1);
            ps[0] = .{ .name = "__zy_self", .pos_only = true };
            ps[1] = fd.params[0];
            ps[1].name = rest;
            @memcpy(ps[2..], fd.params[1..]);
            fd.params = ps;
            var rebound = false;
            for (fd.body) |b| if (@import("functions_and_values.zig").bindsDeep(b, va)) {
                rebound = true;
            };
            const R = struct {
                a: std.mem.Allocator,
                va: []const u8,
                rest: []const u8,
                rewrite: bool,
                reads: bool = false,
                fn go(r: *@This(), n: *Node) void {
                    if (n.kind == .call and r.rewrite) if (n.data.call.star_args) |sa| if (sa.kind == .identifier and std.mem.eql(u8, sa.data.identifier.name, r.va)) {
                        const self_id = mkNode(r.a, n, .identifier, .{ .identifier = .{ .name = "__zy_self" } }) catch return;
                        n.data.call.args = std.mem.concat(r.a, *Node, &.{ n.data.call.args, &.{self_id} }) catch return;
                        n.data.call.star_args = mkNode(r.a, n, .identifier, .{ .identifier = .{ .name = r.rest } }) catch return;
                    };
                    if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, r.va)) r.reads = true;
                    ast.forEachChild(n, r, go);
                }
            };
            var r = R{ .a = a, .va = va, .rest = rest, .rewrite = !rebound };
            for (fd.body) |b| r.go(b);
            if (!r.reads) continue;
            const src = try std.fmt.allocPrint(a, "{s} = (__zy_self,) + {s}\n", .{ va, rest });
            var lex = lexer.Lexer.init(a, src);
            const toks = try lex.tokenize();
            var pr = parser.Parser.init(a, toks);
            const pre = (try pr.parseProgram()).data.program.body;
            for (pre) |x| ast.setFile(x, m.file);
            fd.body = try std.mem.concat(a, *Node, &.{ pre, fd.body });
        }
    }
}

/// `a, b = value` in a class body binds class variables `a` and `b`, as any
/// binding there does: the value once into a variable of the class's own,
/// then one assignment per name (`a = __zy_unpackN[0]`), each a class
/// variable like any other (`__floordiv__, __rfloordiv__ =
/// _operator_fallbacks(...)` in fractions).
pub fn classBodyUnpacks(a: std.mem.Allocator, program: *Node) !void {
    const V = struct {
        a: std.mem.Allocator,
        n: usize = 0,
        fn go(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, go);
            if (n.kind != .class_def) return;
            v.rewrite(&n.data.class_def) catch return;
        }
        fn rewrite(v: *@This(), cd: *ast.ClassDef) !void {
            var any = false;
            for (cd.class_attrs) |ca| if (plainUnpack(ca)) {
                any = true;
            };
            if (!any) return;
            var out = std.ArrayList(*Node).empty;
            for (cd.class_attrs) |ca| {
                if (!plainUnpack(ca)) {
                    try out.append(v.a, ca);
                    continue;
                }
                const tu = ca.data.tuple_unpack;
                const tmp = try std.fmt.allocPrint(v.a, "__zy_unpack{d}", .{v.n});
                v.n += 1;
                try out.append(v.a, try mk(v.a, ca, .assign, .{ .assign = .{ .target = tmp, .value = tu.value } }));
                for (tu.targets, 0..) |t, i| {
                    const id = try mk(v.a, ca, .identifier, .{ .identifier = .{ .name = tmp } });
                    const k = try mk(v.a, ca, .int_literal, .{ .int_literal = .{ .text = try std.fmt.allocPrint(v.a, "{d}", .{i}), .value = @intCast(i) } });
                    const ix = try mk(v.a, ca, .index, .{ .index = .{ .target = id, .index = k } });
                    try out.append(v.a, try mk(v.a, ca, .assign, .{ .assign = .{ .target = t, .value = ix } }));
                }
            }
            cd.class_attrs = try out.toOwnedSlice(v.a);
        }
        fn plainUnpack(ca: *Node) bool {
            return ca.kind == .tuple_unpack and ca.data.tuple_unpack.star_index == null and ca.data.tuple_unpack.target_nodes.len == 0;
        }
        fn mk(al: std.mem.Allocator, at: *const Node, kind: ast.NodeKind, data: Node.Data) !*Node {
            const x = try al.create(Node);
            x.* = .{ .kind = kind, .line = at.line, .col = at.col, .file = at.file, .data = data };
            return x;
        }
    };
    var v = V{ .a = a };
    for (program.data.program.body) |st| v.go(st);
}

/// `__slots__ = A.__slots__`, or one built from it (`A.__slots__ +
/// ("x",)`): the slots it names, and the class attribute with each
/// `A.__slots__` replaced by A's own value, what the parser cannot see from
/// inside one class. (Classes in program order, as Python evaluates them.)
pub fn slotsFromOtherClass(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = &st.data.class_def;
        for (cd.class_attrs) |ca| {
            if (ca.kind != .assign or ca.data.assign.target_node != null or !std.mem.eql(u8, ca.data.assign.target, "__slots__")) continue;
            if (!refersOtherSlots(ca.data.assign.value)) continue;
            const names = try slotNamesOf(a, &classes, ca.data.assign.value) orelse continue;
            cd.slots = names;
            ca.data.assign.value = try substOtherSlots(a, &classes, ca.data.assign.value);
        }
        try classes.put(cd.name, st);
    }
}

/// `A.__slots__`: the `__slots__` of another class, read as a value.
fn otherSlotsRef(n: *Node) ?[]const u8 {
    if (n.kind != .member or n.data.member.target.kind != .identifier or !std.mem.eql(u8, n.data.member.name, "__slots__")) return null;
    return n.data.member.target.data.identifier.name;
}

fn refersOtherSlots(n: *Node) bool {
    if (otherSlotsRef(n) != null) return true;
    if (n.kind == .binary_op and n.data.binary_op.op == .add) return refersOtherSlots(n.data.binary_op.left) or refersOtherSlots(n.data.binary_op.right);
    return false;
}

/// The slot names a `__slots__` value gives: string literals (one, or in a
/// tuple, list or set), another class's `__slots__`, and their `+`. Null
/// when it is something else.
fn slotNamesOf(a: std.mem.Allocator, classes: *std.StringHashMap(*Node), n: *Node) !?[][]const u8 {
    if (otherSlotsRef(n)) |cn| {
        const other = classes.get(cn) orelse return null;
        return other.data.class_def.slots;
    }
    switch (n.kind) {
        .binary_op => {
            if (n.data.binary_op.op != .add) return null;
            const l = try slotNamesOf(a, classes, n.data.binary_op.left) orelse return null;
            const r = try slotNamesOf(a, classes, n.data.binary_op.right) orelse return null;
            return try std.mem.concat(a, []const u8, &.{ l, r });
        },
        .tuple, .list, .set, .string_literal => {
            const elems: []const *Node = switch (n.kind) {
                .tuple => n.data.tuple.elements,
                .list => n.data.list.elements,
                .set => n.data.set.elements,
                else => &[_]*Node{n},
            };
            var names = std.ArrayList([]const u8).empty;
            for (elems) |e| {
                if (e.kind != .string_literal) return null;
                try names.append(a, e.data.string_literal.value);
            }
            return try names.toOwnedSlice(a);
        },
        else => return null,
    }
}

/// `n` with each `A.__slots__` in it replaced by a copy of A's own value.
fn substOtherSlots(a: std.mem.Allocator, classes: *std.StringHashMap(*Node), n: *Node) !*Node {
    if (otherSlotsRef(n)) |cn| {
        const other = classes.get(cn) orelse return n;
        for (other.data.class_def.class_attrs) |oa| {
            if (oa.kind == .assign and oa.data.assign.target_node == null and std.mem.eql(u8, oa.data.assign.target, "__slots__")) {
                return try clone.node(a, oa.data.assign.value);
            }
        }
        return n;
    }
    if (n.kind == .binary_op and n.data.binary_op.op == .add) {
        n.data.binary_op.left = try substOtherSlots(a, classes, n.data.binary_op.left);
        n.data.binary_op.right = try substOtherSlots(a, classes, n.data.binary_op.right);
    }
    return n;
}

/// Descriptors: a class attribute `name = D(...)` where `D` defines
/// `__get__`, `__set__` or `__delete__`. Python looks the attribute up
/// through them; here the owner gets a property that does the same:
///
///     class C:
///         zy__d_name = D(...)
///         @property
///         def name(self): return C.zy__d_name.__get__(self, C)
///         @name.setter
///         def name(self, v): C.zy__d_name.__set__(self, v)
///         @name.deleter                         (when D defines `__delete__`)
///         def name(self): C.zy__d_name.__delete__(self)
///     C.zy__d_name.__set_name__(C, "name")     (when D defines it)
/// The reads of the name `from` in `n` (a statement of a class body, not
/// the functions or lambdas in it, which do not see the body's names) made
/// reads of `to`.
fn renameReads(n: *Node, from: []const u8, to: []const u8) void {
    const R = struct {
        from: []const u8,
        to: []const u8,
        fn go(r: *const @This(), m: *Node) void {
            switch (m.kind) {
                .identifier => if (std.mem.eql(u8, m.data.identifier.name, r.from)) {
                    m.data.identifier.name = r.to;
                },
                .function_def, .lambda_expr, .class_def => {},
                else => ast.forEachChild(m, r, go),
            }
        }
    };
    const r = R{ .from = from, .to = to };
    R.go(&r, n);
}

pub fn descriptors(a: std.mem.Allocator, program: *Node) !void {
    // The classes that are descriptors, and which hooks they have.
    const Hooks = struct { get: bool = false, set: bool = false, delete: bool = false, set_name: bool = false, get_objtype_default: bool = false };
    var dclasses = std.StringHashMap(Hooks).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) {
        var h = Hooks{};
        for (st.data.class_def.methods) |m| if (m.kind == .function_def) {
            const nm = m.data.function_def.name;
            if (std.mem.eql(u8, nm, "__get__")) {
                h.get = true;
                const ps = m.data.function_def.params;
                h.get_objtype_default = ps.len >= 3 and ps[2].default != null;
            }
            if (std.mem.eql(u8, nm, "__set__")) h.set = true;
            if (std.mem.eql(u8, nm, "__delete__")) h.delete = true;
            if (std.mem.eql(u8, nm, "__set_name__")) h.set_name = true;
        };
        if (h.get or h.set or h.delete or h.set_name) try dclasses.put(st.data.class_def.name, h);
    };
    if (dclasses.count() == 0) return;
    // The `__set_name__` calls an earlier run of the pass placed (`C.x.__set_name__(C, "x")`).
    var named = std.StringHashMap(void).init(a);
    {
        const N = struct {
            a: std.mem.Allocator,
            named: *std.StringHashMap(void),
            fn go(v: *@This(), n: *Node) void {
                if (n.kind == .call and n.data.call.callee.kind == .member and std.mem.eql(u8, n.data.call.callee.data.member.name, "__set_name__") and
                    n.data.call.args.len == 2 and n.data.call.args[0].kind == .identifier and n.data.call.args[1].kind == .string_literal)
                {
                    const k = std.fmt.allocPrint(v.a, "{s}\x00{s}", .{ n.data.call.args[0].data.identifier.name, n.data.call.args[1].data.string_literal.value }) catch return;
                    v.named.put(k, {}) catch {};
                }
                ast.forEachChild(n, v, go);
            }
        };
        var nv = N{ .a = a, .named = &named };
        for (program.data.program.body) |st| N.go(&nv, st);
    }
    // A module variable bound once, in the whole program, to a descriptor
    // (`_TemplatePattern = _TemplatePattern()`): a class attribute naming it
    // is that descriptor.
    var dvars = std.StringHashMap([]const u8).init(a);
    {
        var binds = std.StringHashMap(u32).init(a);
        const B = struct {
            b: *std.StringHashMap(u32),
            fn go(c: *@This(), n: *Node) void {
                if (n.kind == .assign and n.data.assign.target_node == null) {
                    const g = c.b.getOrPut(n.data.assign.target) catch return;
                    g.value_ptr.* = if (g.found_existing) g.value_ptr.* + 1 else 1;
                }
                if (n.kind == .global_stmt) for (n.data.global_stmt.names) |gn| {
                    const g = c.b.getOrPut(gn) catch return;
                    g.value_ptr.* = if (g.found_existing) g.value_ptr.* + 2 else 2;
                };
                ast.forEachChild(n, c, go);
            }
        };
        var bb = B{ .b = &binds };
        for (program.data.program.body) |st| B.go(&bb, st);
        for (program.data.program.body) |st| {
            if (st.kind != .assign or st.data.assign.target_node != null) continue;
            const v = st.data.assign.value;
            if (v.kind != .call or v.data.call.callee.kind != .identifier) continue;
            if (!dclasses.contains(v.data.call.callee.data.identifier.name)) continue;
            if ((binds.get(st.data.assign.target) orelse 0) != 1) continue;
            try dvars.put(st.data.assign.target, v.data.call.callee.data.identifier.name);
        }
    }
    // `C.name` read on the class: the descriptor's `__get__(None, ...)`.
    const ClassRead = struct { cls: []const u8, name: []const u8, hidden: []const u8, ot_default: bool };
    var class_reads = std.ArrayList(ClassRead).empty;
    var out = std.ArrayList(*Node).empty;
    var set_names = std.StringHashMap([]*Node).init(a);
    for (program.data.program.body) |st| {
        try out.append(a, st);
        if (st.kind != .class_def) continue;
        const cd = &st.data.class_def;
        var src = std.ArrayList(u8).empty;
        var after = std.ArrayList(u8).empty;
        var dnames = std.ArrayList([]const u8).empty;
        for (cd.class_attrs, 0..) |ca, ca_i| {
            if (ca.kind != .assign) continue;
            const v = ca.data.assign.value;
            const dcls: []const u8 = if (v.kind == .call and v.data.call.callee.kind == .identifier)
                v.data.call.callee.data.identifier.name
            else if (v.kind == .identifier) (dvars.get(v.data.identifier.name) orelse continue) else continue;
            const h = dclasses.get(dcls) orelse continue;
            const name = ca.data.assign.target;
            // (Already one: the pass runs again after the decorators.)
            if (std.mem.startsWith(u8, name, "zy__d_")) continue;
            // An object with only `__set_name__`, no descriptor: the
            // attribute stays as it is; its `__set_name__` runs (once).
            if (!h.get and !h.set and !h.delete) {
                const key = try std.fmt.allocPrint(a, "{s}\x00{s}", .{ cd.name, name });
                if (!named.contains(key)) try after.print(a, "{s}.{s}.__set_name__({s}, \"{s}\")\n", .{ cd.name, name, cd.name, name });
                continue;
            }
            const hidden = try std.fmt.allocPrint(a, "zy__d_{s}", .{name});
            ca.data.assign.target = hidden;
            try dnames.append(a, name);
            // The class body's later statements reading the name read the
            // descriptor itself, as its namespace holds it (`@show.register`
            // of a `singledispatchmethod`), until one binds the name again.
            for (cd.class_attrs[ca_i + 1 ..]) |later| {
                if (later.kind == .assign and later.data.assign.target_node == null and std.mem.eql(u8, later.data.assign.target, name)) {
                    renameReads(later.data.assign.value, name, hidden);
                    break;
                }
                renameReads(later, name, hidden);
            }
            if (h.get and !h.set and !h.delete) {
                // A non-data descriptor (`__get__` alone): what is set on the
                // object is the object's own and comes first, as its
                // `__dict__` does in Python (`setattr(obj, name, v)` of a
                // caching descriptor); else the descriptor's `__get__`.
                try class_reads.append(a, .{ .cls = cd.name, .name = name, .hidden = hidden, .ot_default = h.get_objtype_default });
                // (`obj.__dict__[name] = v` stores there too: a caching
                // descriptor's second read finds the value, not `__get__`.
                // The setter's object is no `self`: what it stores is no
                // field its class declares.)
                try src.print(a, "@property\ndef {s}(self):\n    return __zy_own_or(self, \"{s}\", {s}.{s}.__get__(self, type(self)))\n", .{ name, name, cd.name, hidden });
                try src.print(a, "@{s}.setter\ndef {s}(__zy_o, __zy_v):\n    __zy_dictsetattr(__zy_o, \"{s}\", __zy_v)\n", .{ name, name, name });
                try src.print(a, "@{s}.deleter\ndef {s}(self):\n    __zy_dictdelattr(self, \"{s}\")\n", .{ name, name, name });
            } else if (h.get) {
                try class_reads.append(a, .{ .cls = cd.name, .name = name, .hidden = hidden, .ot_default = h.get_objtype_default });
                // (The owner: the object's class.)
                try src.print(a, "@property\ndef {s}(self):\n    return {s}.{s}.__get__(self, type(self))\n", .{ name, cd.name, hidden });
            } else {
                // A set-only descriptor: reading gives the descriptor itself.
                try src.print(a, "@property\ndef {s}(self):\n    return {s}.{s}\n", .{ name, cd.name, hidden });
            }
            if (h.set) try src.print(a, "@{s}.setter\ndef {s}(self, __zy_v):\n    {s}.{s}.__set__(self, __zy_v)\n", .{ name, name, cd.name, hidden });
            if (h.delete) try src.print(a, "@{s}.deleter\ndef {s}(self):\n    {s}.{s}.__delete__(self)\n", .{ name, name, cd.name, hidden });
            // A data descriptor without the other hook: Python's
            // AttributeError naming it.
            if (h.delete and !h.set) try src.print(a, "@{s}.setter\ndef {s}(self, __zy_v):\n    raise AttributeError('__set__')\n", .{ name, name });
            if (h.set and !h.delete) try src.print(a, "@{s}.deleter\ndef {s}(self):\n    raise AttributeError('__delete__')\n", .{ name, name });
            if (h.set_name) try after.print(a, "{s}.{s}.__set_name__({s}, \"{s}\")\n", .{ cd.name, hidden, cd.name, name });
        }
        if (dnames.items.len > 0) {
            // The properties join the class's methods.
            var lex = lexer.Lexer.init(a, src.items);
            const toks = try lex.tokenize();
            var p = parser.Parser.init(a, toks);
            const extra = try p.parseProgram();
            var new_methods = std.ArrayList(*Node).empty;
            for (extra.data.program.body) |m| {
                if (m.kind == .function_def) {
                    m.data.function_def.class_name = cd.name;
                    try new_methods.append(a, m);
                } else cd.class_attrs = try std.mem.concat(a, *Node, &.{ cd.class_attrs, &.{m} });
            }
            cd.methods = try std.mem.concat(a, *Node, &.{ cd.methods, new_methods.items });
            // `self.name = v` in a method is the setter now, not a field.
            var keep = std.ArrayList([]const u8).empty;
            for (cd.fields) |f| {
                var is_d = false;
                for (dnames.items) |d| if (std.mem.eql(u8, d, f)) {
                    is_d = true;
                };
                if (!is_d) try keep.append(a, f);
            }
            cd.fields = keep.items;
        }
        if (after.items.len > 0) {
            var lex2 = lexer.Lexer.init(a, after.items);
            const toks2 = try lex2.tokenize();
            var p2 = parser.Parser.init(a, toks2);
            const ex2 = try p2.parseProgram();
            try set_names.put(cd.name, ex2.data.program.body);
        }
    }
    // `__set_name__` runs where the class statement does, once its class
    // variables are made.
    program.data.program.body = if (set_names.count() > 0) try atClassStatements(a, out.items, &set_names) else out.items;
    if (class_reads.items.len == 0) return;
    const R = struct {
        a: std.mem.Allocator,
        reads: []const ClassRead,
        fn mk(r: @This(), at: *Node, kind: ast.NodeKind, data: Node.Data) *Node {
            const x = r.a.create(Node) catch @panic("OOM");
            x.* = .{ .kind = kind, .line = at.line, .col = at.col, .file = at.file, .data = data };
            return x;
        }
        fn visit(r: @This(), n: *Node) void {
            ast.forEachChild(n, r, visit);
            if (n.kind != .member or n.data.member.target.kind != .identifier) return;
            const tname = n.data.member.target.data.identifier.name;
            for (r.reads) |cr| {
                if (!std.mem.eql(u8, cr.cls, tname) or !std.mem.eql(u8, cr.name, n.data.member.name)) continue;
                // `C.zy__d_name.__get__(None, C)`
                const holder = r.mk(n, .member, .{ .member = .{ .target = n.data.member.target, .name = cr.hidden } });
                const getm = r.mk(n, .member, .{ .member = .{ .target = holder, .name = "__get__" } });
                const args = r.a.alloc(*Node, 2) catch @panic("OOM");
                args[0] = r.mk(n, .none_literal, .{ .none_literal = {} });
                args[1] = r.mk(n, .identifier, .{ .identifier = .{ .name = tname } });
                n.* = .{ .kind = .call, .line = n.line, .col = n.col, .file = n.file, .data = .{ .call = .{ .callee = getm, .args = args } } };
                return;
            }
        }
    };
    for (program.data.program.body) |st| R.visit(.{ .a = a, .reads = class_reads.items }, st);
}


/// A generator classmethod a class inherits (`Flag._iter_member_by_value_`
/// in `IntFlag`): the class gets a copy of its own, whose `cls` is that class
/// (`generatorMethods` lifts each copy with its class written in).
fn inheritedGeneratorClassmethods(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
    const G = struct {
        fn isGenClassmethod(m: *Node) bool {
            if (m.kind != .function_def) return false;
            const fd = m.data.function_def;
            if (!fd.is_generator or fd.is_async or fd.params.len == 0 or fd.params[0].is_vararg) return false;
            for (fd.decorators) |d| if (d.kind == .identifier and std.mem.eql(u8, d.data.identifier.name, "classmethod")) return true;
            return false;
        }
        /// The first definition of `name` in the MRO of `cn` (depth first).
        fn find(cs: *std.StringHashMap(*Node), cn: []const u8, name: []const u8, depth: usize) ?*Node {
            if (depth > 32) return null;
            const c = cs.get(cn) orelse return null;
            for (c.data.class_def.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, name)) return m;
            for (c.data.class_def.bases) |b| if (find(cs, b, name, depth + 1)) |m| return m;
            return null;
        }
        fn collect(cs: *std.StringHashMap(*Node), cn: []const u8, out: *std.StringHashMap(void), depth: usize) !void {
            if (depth > 32) return;
            const c = cs.get(cn) orelse return;
            for (c.data.class_def.methods) |m| if (isGenClassmethod(m)) try out.put(m.data.function_def.name, {});
            for (c.data.class_def.bases) |b| try collect(cs, b, out, depth + 1);
        }
    };
    // (Bases first in the program: a base's own copy is made before its
    // subclasses look.)
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = &st.data.class_def;
        var names = std.StringHashMap(void).init(a);
        for (cd.bases) |b| try G.collect(&classes, b, &names, 0);
        var it = names.keyIterator();
        while (it.next()) |nm| {
            const m = G.find(&classes, cd.name, nm.*, 0) orelse continue;
            if (!G.isGenClassmethod(m) or std.mem.eql(u8, m.data.function_def.class_name orelse "", cd.name)) continue;
            var own = false;
            for (cd.methods) |x| if (x == m) {
                own = true;
            };
            if (own) continue;
            const c = try clone.node(a, m);
            c.data.function_def.class_name = cd.name;
            cd.methods = try std.mem.concat(a, *Node, &.{ cd.methods, &.{c} });
        }
    }
}

/// A method that is a generator (`def items(self): ... yield ...`, also a
/// @property's getter): its body becomes a module-level generator function
/// that takes the same parameters, and the method returns that generator:
///
///     def zy__gen_C_items(self, n): <body>
///     class C:
///         def items(self, n): return zy__gen_C_items(self, n)
pub fn generatorMethods(a: std.mem.Allocator, program: *Node) !void {
    try inheritedGeneratorClassmethods(a, program);
    var lifted = std.ArrayList(*Node).empty;
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = &st.data.class_def;
        for (cd.methods) |m| {
            if (m.kind != .function_def) continue;
            const fd = &m.data.function_def;
            if (!fd.is_generator or fd.is_async) continue;
            // (A @property's getter is lifted the same: the property gives
            // the generator.)
            var is_classmethod = false;
            for (fd.decorators) |d| if (d.kind == .identifier and std.mem.eql(u8, d.data.identifier.name, "classmethod")) {
                is_classmethod = true;
            };
            // A classmethod's generator names its class where it says `cls`
            // (each class that inherits it has a copy of its own,
            // `inheritedGeneratorClassmethods`).
            if (is_classmethod) {
                if (fd.params.len == 0 or fd.params[0].is_vararg) continue;
            }
            // `super()` needs the method's class: leave those alone.
            const S = struct {
                found: bool = false,
                fn go(s: *@This(), n: *Node) void {
                    if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, "super")) s.found = true;
                    ast.forEachChild(n, s, go);
                }
            };
            var sup = S{};
            for (fd.body) |b| S.go(&sup, b);
            if (sup.found) continue;
            const gname = try std.fmt.allocPrint(a, "zy__gen_{s}_{s}", .{ cd.name, fd.name });
            const gen = try a.create(Node);
            gen.* = m.*;
            gen.data.function_def.name = gname;
            gen.data.function_def.decorators = &.{};
            gen.data.function_def.class_name = null;
            if (is_classmethod) {
                const R = struct {
                    from: []const u8,
                    to: []const u8,
                    fn go(r: *@This(), n: *Node) void {
                        if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, r.from)) n.data.identifier.name = r.to;
                        if (n.kind == .function_def or n.kind == .class_def) return;
                        ast.forEachChild(n, r, go);
                    }
                };
                var r = R{ .from = fd.params[0].name, .to = cd.name };
                const gbody = try a.alloc(*Node, fd.body.len);
                for (fd.body, 0..) |b, i| {
                    gbody[i] = try clone.node(a, b);
                    R.go(&r, gbody[i]);
                }
                gen.data.function_def.body = gbody;
                gen.data.function_def.params = fd.params[1..];
            }
            try lifted.append(a, gen);
            // The method: `return zy__gen_C_m(params...)`.
            var args = std.ArrayList(*Node).empty;
            var kws = std.ArrayList(ast.KwArg).empty;
            var star: ?*Node = null;
            var dstar: ?*Node = null;
            for (fd.params, 0..) |p, pi| {
                if (is_classmethod and pi == 0) continue;
                const id = try a.create(Node);
                id.* = .{ .kind = .identifier, .line = m.line, .col = m.col, .file = m.file, .data = .{ .identifier = .{ .name = p.name } } };
                if (p.is_vararg) {
                    star = id;
                } else if (p.is_kwarg) {
                    dstar = id;
                } else if (p.kw_only) {
                    try kws.append(a, .{ .name = p.name, .value = id });
                } else try args.append(a, id);
            }
            const callee = try a.create(Node);
            callee.* = .{ .kind = .identifier, .line = m.line, .col = m.col, .file = m.file, .data = .{ .identifier = .{ .name = gname } } };
            const call = try a.create(Node);
            call.* = .{ .kind = .call, .line = m.line, .col = m.col, .file = m.file, .data = .{ .call = .{ .callee = callee, .args = args.items, .kwargs = kws.items, .star_args = star, .star_kwargs = dstar } } };
            const ret = try a.create(Node);
            ret.* = .{ .kind = .return_stmt, .line = m.line, .col = m.col, .file = m.file, .data = .{ .return_stmt = .{ .value = call } } };
            const body = try a.alloc(*Node, 1);
            body[0] = ret;
            fd.body = body;
            fd.is_generator = false;
        }
    }
    if (lifted.items.len > 0) program.data.program.body = try std.mem.concat(a, *Node, &.{ lifted.items, program.data.program.body });
}


/// A class that defines `__new__`. As in Python, `C(args)` calls
/// `__new__(C, args)` and then, when that returned an instance of `C`, its
/// `__init__(args)`:
///
///     def __zy_make_C(args):
///         __zy_o = C.zy__new(args)          (a classmethod: `cls` is `C`)
///         if isinstance(__zy_o, C):
///             __zy_o.__init__(args)             (when C has an `__init__`)
///         return __zy_o
///
/// Inside `__new__`, `super().__new__(cls)` and `object.__new__(cls)` make
/// the bare instance (`__zy_rawnew(cls)`), without running `__init__`.
/// `cls` is the class called: `C`, a subclass, or one the program makes
/// when it runs (`type(name, (C,), {})`), which calls it with itself.
pub fn newMethods(a: std.mem.Allocator, program: *Node) !void {
    var makers = std.StringHashMap([]const u8).init(a);
    var maker_params = std.StringHashMap([]ast.Param).init(a);
    var src = std.ArrayList(u8).empty;
    var all_classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try all_classes.put(st.data.class_def.name, st);
    // A class that inherits its `__new__` (`class Sub(Base)` with `Base.__new__`):
    // the method is its too, with `cls` the subclass (an object of `Sub`
    // comes out), so it gets it as its own before the rewrite below.
    {
        var classes = std.StringHashMap(*Node).init(a);
        for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
        const Find = struct {
            fn own(c: *Node) ?*Node {
                for (c.data.class_def.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, "__new__")) return m;
                return null;
            }
            fn inherited(cs: *std.StringHashMap(*Node), c: *Node, depth: usize) ?*Node {
                if (depth > 64) return null;
                for (c.data.class_def.bases) |b| if (cs.get(b)) |bc| {
                    if (own(bc)) |m| return m;
                    if (inherited(cs, bc, depth + 1)) |m| return m;
                };
                return null;
            }
        };
        // (Bases first in the program: a base's own copy is made before its
        // subclasses look.)
        for (program.data.program.body) |st| {
            if (st.kind != .class_def or Find.own(st) != null) continue;
            const m = Find.inherited(&classes, st, 0) orelse continue;
            const c = try clone.node(a, m);
            c.data.function_def.class_name = st.data.class_def.name;
            st.data.class_def.methods = try std.mem.concat(a, *Node, &.{ st.data.class_def.methods, &.{c} });
        }
    }
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = &st.data.class_def;
        var new_m: ?*Node = null;
        var has_init = false;
        for (cd.methods) |m| if (m.kind == .function_def) {
            if (std.mem.eql(u8, m.data.function_def.name, "__new__")) new_m = m;
            if (std.mem.eql(u8, m.data.function_def.name, "__init__")) has_init = true;
        };
        // (Or one it inherits from a class of the program: `class
        // Special(Tracker)` runs Tracker's `__init__` after `__new__`.)
        if (!has_init) {
            const Inh = struct {
                fn init(cs: *std.StringHashMap(*Node), c: *Node, depth: usize) bool {
                    if (depth > 64) return false;
                    for (c.data.class_def.bases) |b| if (cs.get(b)) |bc| {
                        // (`class E(int, ...)`: the class standing for `int`
                        // (`_UserInt`), whose `__init__` is `object`'s in
                        // CPython: int, float, tuple and str set their value
                        // in `__new__`.)
                        if (c.data.class_def.builtin_base) |bb| if (immutableBase(bb) and standsFor(bc.data.class_def.name)) continue;
                        for (bc.data.class_def.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, "__init__")) return !inert(m.data.function_def);
                        if (init(cs, bc, depth + 1)) return true;
                    };
                    return false;
                }
                fn immutableBase(bb: []const u8) bool {
                    for ([_][]const u8{ "int", "float", "tuple", "str" }) |t| if (std.mem.eql(u8, bb, t)) return true;
                    return false;
                }
                fn standsFor(name: []const u8) bool {
                    for ([_][]const u8{ "_UserInt", "_UserFloat", "_UserTuple", "UserString" }) |t| if (std.mem.endsWith(u8, name, t)) return true;
                    return false;
                }
                /// `def __init__(self, *args, **kwds): pass` (Enum's): it
                /// takes anything and does nothing; running it changes
                /// nothing a program sees.
                fn inert(f: ast.FunctionDef) bool {
                    var star = false;
                    var dstar = false;
                    for (f.params[@min(1, f.params.len)..]) |p| {
                        if (p.is_vararg) star = true else if (p.is_kwarg) dstar = true else if (p.default == null) return false;
                    }
                    if (!star or !dstar) return false;
                    for (f.body) |b| switch (b.kind) {
                        .pass_stmt => {},
                        .expr_stmt => if (b.data.expr_stmt.expr.kind != .string_literal) return false,
                        else => return false,
                    };
                    return true;
                }
            };
            has_init = Inh.init(&all_classes, st, 0);
        }
        const nm = new_m orelse continue;
        const fd = &nm.data.function_def;
        if (fd.params.len == 0) continue;
        const cls_name = fd.params[0].name;
        // `cls` is the class itself.
        // Built on `UserString`/`UserList`/`UserDict` (`class T(str)`):
        // `super().__new__(cls, value)` also gives the instance its value.
        // (Through its bases: a subclass that inherits `__new__`, `class
        // ValueTerminal(Terminal)` with `class Terminal(str)`.)
        var value_base: ?[]const u8 = null;
        const data_conv: ?[]const u8 = blk: {
            var cur = cd;
            var depth: usize = 0;
            while (cur.bases.len > 0 and depth < 64) : (depth += 1) {
                const b0 = cur.bases[0];
                const conv: ?[]const u8 = if (std.mem.endsWith(u8, b0, "UserString")) "str" else if (std.mem.endsWith(u8, b0, "UserList")) "list" else if (std.mem.endsWith(u8, b0, "UserDict")) "dict" else if (std.mem.endsWith(u8, b0, "_UserInt")) "int" else if (std.mem.endsWith(u8, b0, "_UserTuple")) "tuple" else if (std.mem.endsWith(u8, b0, "_UserFloat")) "float" else if (std.mem.endsWith(u8, b0, "_UserSet")) "set" else null;
                if (conv) |cv| {
                    value_base = b0;
                    break :blk cv;
                }
                const next = all_classes.get(b0) orelse break;
                cur = &next.data.class_def;
            }
            break :blk null;
        };
        const data_maker = try std.fmt.allocPrint(a, "zy__rawdata_{s}", .{cd.name});
        if (data_conv != null) try src.print(a, "def {s}(c, v):\n    __zy_o = __zy_rawnew(c)\n    {s}.__init__(__zy_o, v)\n    return __zy_o\n", .{ data_maker, value_base.? });
        const Rw = struct {
            a: std.mem.Allocator,
            cls: []const u8,
            class: []const u8,
            data_maker: ?[]const u8,
            /// The builtin type the class is built on (`tuple`), if any.
            base_type: ?[]const u8,
            fn go(r: *@This(), n: *Node) void {
                // `tuple.__new__(cls, (a, b))` in `class T(tuple)` (the type
                // written out, `int.__new__` linked to `__zy_int___new__`):
                // what `super().__new__(cls, (a, b))` does.
                if (n.kind == .call and r.data_maker != null and r.base_type != null and n.data.call.args.len >= 2) {
                    const ce = n.data.call.callee;
                    const bt = r.base_type.?;
                    const written = ce.kind == .member and std.mem.eql(u8, ce.data.member.name, "__new__") and
                        ce.data.member.target.kind == .identifier and std.mem.eql(u8, ce.data.member.target.data.identifier.name, bt);
                    const linked = ce.kind == .identifier and std.mem.startsWith(u8, ce.data.identifier.name, "__zy_") and
                        std.mem.endsWith(u8, ce.data.identifier.name, "___new__") and
                        std.mem.eql(u8, ce.data.identifier.name["__zy_".len .. ce.data.identifier.name.len - "___new__".len], bt);
                    if (written or linked) {
                        const callee = r.a.create(Node) catch return;
                        callee.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = r.data_maker.? } } };
                        const args = r.a.alloc(*Node, 2) catch return;
                        args[0] = n.data.call.args[0];
                        args[1] = n.data.call.args[1];
                        go(r, args[0]);
                        go(r, args[1]);
                        n.data.call = .{ .callee = callee, .args = args };
                        return;
                    }
                }
                // `super().__new__(cls, ...)` / `object.__new__(cls)`.
                if (n.kind == .call and n.data.call.callee.kind == .member and
                    std.mem.eql(u8, n.data.call.callee.data.member.name, "__new__"))
                {
                    const t = n.data.call.callee.data.member.target;
                    const is_super = t.kind == .call and t.data.call.callee.kind == .identifier and
                        std.mem.eql(u8, t.data.call.callee.data.identifier.name, "super");
                    const is_object = t.kind == .identifier and std.mem.eql(u8, t.data.identifier.name, "object");
                    if (is_super and r.data_maker != null and n.data.call.args.len >= 2) {
                        const callee = r.a.create(Node) catch return;
                        callee.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = r.data_maker.? } } };
                        const args = r.a.alloc(*Node, 2) catch return;
                        args[0] = n.data.call.args[0];
                        args[1] = n.data.call.args[1];
                        go(r, args[0]);
                        go(r, args[1]);
                        n.data.call = .{ .callee = callee, .args = args };
                        return;
                    }
                    if (is_super or is_object) {
                        const callee = r.a.create(Node) catch return;
                        callee.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = "__zy_rawnew" } } };
                        const args = r.a.alloc(*Node, 1) catch return;
                        if (n.data.call.args.len > 0) {
                            args[0] = n.data.call.args[0];
                            go(r, args[0]);
                        } else {
                            const arg = r.a.create(Node) catch return;
                            arg.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = r.cls } } };
                            args[0] = arg;
                        }
                        n.data.call = .{ .callee = callee, .args = args };
                        return;
                    }
                }
                ast.forEachChild(n, r, go);
            }
        };
        var rw = Rw{ .a = a, .cls = cls_name, .class = cd.name, .data_maker = if (data_conv != null) data_maker else null, .base_type = data_conv };
        for (fd.body) |b| Rw.go(&rw, b);
        // The same bare instance made in its other methods (a classmethod
        // `_from_coprime_ints(cls, ...)` with `super(Fraction, cls).__new__(cls)`).
        for (cd.methods) |om| if (om != nm and om.kind == .function_def and om.data.function_def.params.len > 0) {
            var rw2 = rw;
            rw2.cls = om.data.function_def.params[0].name;
            for (om.data.function_def.body) |b| Rw.go(&rw2, b);
        };
        fd.name = "zy__new";
        const d = try a.create(Node);
        d.* = .{ .kind = .identifier, .line = nm.line, .col = nm.col, .file = nm.file, .data = .{ .identifier = .{ .name = "classmethod" } } };
        fd.decorators = try std.mem.concat(a, *Node, &.{ fd.decorators, &.{d} });
        // The maker takes what `__new__` takes after `cls`.
        var ps = std.ArrayList(u8).empty;
        var as = std.ArrayList(u8).empty;
        for (fd.params[1..]) |p| {
            if (ps.items.len > 0) {
                try ps.appendSlice(a, ", ");
                try as.appendSlice(a, ", ");
            }
            if (p.is_vararg) {
                try ps.print(a, "*{s}", .{p.name});
                try as.print(a, "*{s}", .{p.name});
            } else if (p.is_kwarg) {
                try ps.print(a, "**{s}", .{p.name});
                try as.print(a, "**{s}", .{p.name});
            } else {
                try ps.print(a, "{s}", .{p.name});
                // (A keyword-only one, by its name.)
                if (p.kw_only) try as.print(a, "{s}={s}", .{ p.name, p.name }) else try as.print(a, "{s}", .{p.name});
            }
        }
        const maker = try std.fmt.allocPrint(a, "zy__make_{s}", .{cd.name});
        try makers.put(cd.name, maker);
        _ = &ps;
        // Parameters are copied from `__new__` (defaults included) below.
        try src.print(a, "def {s}():\n    __zy_o = {s}.zy__new({s})\n", .{ maker, cd.name, as.items });
        if (has_init) try src.print(a, "    if isinstance(__zy_o, {s}):\n        __zy_o.__init__({s})\n", .{ cd.name, as.items });
        try src.appendSlice(a, "    return __zy_o\n");
        try maker_params.put(maker, fd.params[1..]);
    }
    if (makers.count() == 0) return;
    // `C(args)` → `__zy_make_C(args)`, outside the class's own `__new__`.
    const V = struct {
        makers: *std.StringHashMap([]const u8),
        fn go(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, go);
            if (n.kind != .call or n.data.call.callee.kind != .identifier) return;
            if (v.makers.get(n.data.call.callee.data.identifier.name)) |mk| n.data.call.callee.data.identifier.name = mk;
        }
    };
    var v = V{ .makers = &makers };
    for (program.data.program.body) |st| V.go(&v, st);
    var lex = lexer.Lexer.init(a, src.items);
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const extra = try p.parseProgram();
    for (extra.data.program.body) |d| if (d.kind == .function_def) {
        if (maker_params.get(d.data.function_def.name)) |src_ps| {
            const ps = try a.alloc(ast.Param, src_ps.len);
            for (src_ps, 0..) |sp, i| {
                ps[i] = sp;
                if (sp.default) |dv| ps[i].default = try clone.node(a, dv);
            }
            d.data.function_def.params = ps;
        }
    };
    program.data.program.body = try std.mem.concat(a, *Node, &.{ extra.data.program.body, program.data.program.body });
}


/// `Base.m(obj, args)`: el método `m` de `Base` llamado a través de la clase.
///
/// Dentro de un método, con `self` como primer argumento (el
/// `Base.__init__(self, x)` de toda la vida), es la implementación de `Base`
/// sobre este objeto: se reescribe como `super("Base").m(args)`, que resuelve
/// el monomorfizador empezando el MRO en `Base`. Con otro objeto, la llamada
/// normal `obj.m(args)`.
pub fn unboundMethodCalls(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
    if (classes.count() == 0) return;
    const Ctx = struct {
        a: std.mem.Allocator,
        classes: *std.StringHashMap(*Node),
        self_name: ?[]const u8 = null,

        /// ¿`m` es un método de instancia de `cls` (o de un ancestro)?
        fn instanceMethod(ctx: *@This(), cls: []const u8, m: []const u8) bool {
            return ctx.instanceMethodDepth(cls, m, 0) orelse false;
        }

        /// Searches every base (several with multiple inheritance); null
        /// when no class in that branch defines `m`.
        fn instanceMethodDepth(ctx: *@This(), cn: []const u8, m: []const u8, depth: usize) ?bool {
            if (depth > 64) return null;
            const cnode = ctx.classes.get(cn) orelse return null;
            for (cnode.data.class_def.methods) |fm| {
                if (fm.kind != .function_def) continue;
                const fd = fm.data.function_def;
                if (!std.mem.eql(u8, fd.name, m)) continue;
                for (fd.decorators) |d| if (d.kind == .identifier) {
                    const dn = d.data.identifier.name;
                    if (std.mem.eql(u8, dn, "staticmethod") or std.mem.eql(u8, dn, "classmethod")) return false;
                };
                return true;
            }
            const cd = cnode.data.class_def;
            if (cd.bases.len > 0) {
                for (cd.bases) |b| if (ctx.instanceMethodDepth(b, m, depth + 1)) |r| return r;
            } else if (cd.base) |b| return ctx.instanceMethodDepth(b, m, depth + 1);
            return null;
        }

        fn go(ctx: *@This(), n: *Node) void {
            ast.forEachChild(n, ctx, go);
            if (n.kind != .call) return;
            const c = &n.data.call;
            if (c.callee.kind != .member or c.args.len == 0) return;
            const mem = c.callee.data.member;
            if (mem.target.kind != .identifier) return;
            const cls = mem.target.data.identifier.name;
            if (!ctx.classes.contains(cls)) return;
            // `Base.__init__(self)` with no `__init__` in Base's classes: the
            // one of `object`, which does nothing.
            if (std.mem.eql(u8, mem.name, "__init__") and c.args.len == 1 and ctx.instanceMethodDepth(cls, mem.name, 0) == null) {
                if (ctx.self_name) |sn| if (c.args[0].kind == .identifier and std.mem.eql(u8, c.args[0].data.identifier.name, sn)) {
                    n.* = .{ .kind = .none_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .none_literal = {} } };
                    return;
                };
            }
            if (!ctx.instanceMethod(cls, mem.name)) return;
            const first = c.args[0];
            const rest = c.args[1..];
            const is_self = if (ctx.self_name) |sn| first.kind == .identifier and std.mem.eql(u8, first.data.identifier.name, sn) else false;
            if (is_self) {
                const lit = ctx.a.create(Node) catch return;
                lit.* = .{ .kind = .string_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .string_literal = .{ .value = cls } } };
                const sid = ctx.a.create(Node) catch return;
                sid.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = "super" } } };
                const sargs = ctx.a.alloc(*Node, 1) catch return;
                sargs[0] = lit;
                const scall = ctx.a.create(Node) catch return;
                scall.* = .{ .kind = .call, .line = n.line, .col = n.col, .file = n.file, .data = .{ .call = .{ .callee = sid, .args = sargs } } };
                c.callee.data.member.target = scall;
            } else {
                // Another object: `super("Base", obj).m(args)`, the method of
                // `Base` (or its bases) on `obj`.
                const lit = ctx.a.create(Node) catch return;
                lit.* = .{ .kind = .string_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .string_literal = .{ .value = cls } } };
                const sid = ctx.a.create(Node) catch return;
                sid.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = "super" } } };
                const sargs = ctx.a.alloc(*Node, 2) catch return;
                sargs[0] = lit;
                sargs[1] = first;
                const scall = ctx.a.create(Node) catch return;
                scall.* = .{ .kind = .call, .line = n.line, .col = n.col, .file = n.file, .data = .{ .call = .{ .callee = sid, .args = sargs } } };
                c.callee.data.member.target = scall;
            }
            c.args = rest;
        }
    };
    var ctx = Ctx{ .a = a, .classes = &classes };
    for (program.data.program.body) |st| {
        if (st.kind == .class_def) {
            for (st.data.class_def.methods) |m| {
                if (m.kind != .function_def) continue;
                const fd = m.data.function_def;
                ctx.self_name = if (fd.params.len > 0) fd.params[0].name else null;
                Ctx.go(&ctx, m);
            }
            ctx.self_name = null;
        } else Ctx.go(&ctx, st);
    }
}


/// Las funciones y clases de un módulo importado que el programa no alcanza
/// (ni como valor, ni como base, ni en una anotación, ni desde otra que sí
/// alcanza): no se compilan. Una clase que nunca se instancia no tiene tipos
/// para sus campos, y lo que un módulo trae de más no tiene por qué costar ni
/// fallar.
pub fn pruneUnusedModuleClasses(a: std.mem.Allocator, program: *Node) !void {
    var used = std.StringHashMap(void).init(a);
    const Ctx = struct {
        used: *std.StringHashMap(void),
        fn annot(ctx: *@This(), s: ?[]const u8) void {
            const t = s orelse return;
            // Una anotación es texto: cada identificador que contiene.
            var it = std.mem.tokenizeAny(u8, t, "[], |.'\"()");
            while (it.next()) |w| ctx.used.put(w, {}) catch {};
        }
        fn go(ctx: *@This(), n: *Node) void {
            switch (n.kind) {
                .identifier => {
                    const nm = n.data.identifier.name;
                    ctx.used.put(nm, {}) catch {};
                    // Las variantes de `re` que elige `reCalls` (más tarde).
                    if (std.mem.eql(u8, nm, "zy_re__findall")) ctx.used.put("zy_re___findall_tuples", {}) catch {};
                    if (std.mem.eql(u8, nm, "zy_re__split")) ctx.used.put("zy_re___split_groups", {}) catch {};
                    if (std.mem.eql(u8, nm, "zy_unittest__TestCase")) ctx.used.put("zy_unittest___RaisesContext", {}) catch {};
                },
                .class_def => for (n.data.class_def.bases) |b| {
                    ctx.used.put(b, {}) catch {};
                },
                .function_def => {
                    for (n.data.function_def.params) |p| ctx.annot(p.type_annot);
                    ctx.annot(n.data.function_def.return_annot);
                },
                .assign => ctx.annot(n.data.assign.type_annot),
                // `except MyErr:` names the class (a text, not a node).
                .try_stmt => {
                    for (n.data.try_stmt.handlers) |h| for (h.types) |tn| ctx.annot(tn);
                    for (n.data.try_stmt.except_types) |tn| ctx.annot(tn);
                },
                else => {},
            }
            ast.forEachChild(n, ctx, go);
        }
    };
    var ctx = Ctx{ .used = &used };
    const body = program.data.program.body;
    const prunable = struct {
        fn f(st: *Node) ?[]const u8 {
            if (st.file == 0) return null;
            return switch (st.kind) {
                .class_def => st.data.class_def.name,
                .function_def => st.data.function_def.name,
                else => null,
            };
        }
    }.f;
    var reached = std.AutoHashMap(*Node, void).init(a);
    for (body) |st| if (prunable(st) == null) {
        Ctx.go(&ctx, st);
        try reached.put(st, {});
    };
    var changed = true;
    while (changed) {
        changed = false;
        for (body) |st| {
            if (reached.contains(st)) continue;
            const name = prunable(st) orelse continue;
            if (!used.contains(name)) continue;
            try reached.put(st, {});
            Ctx.go(&ctx, st);
            changed = true;
        }
    }
    var out = std.ArrayList(*Node).empty;
    for (body) |st| if (reached.contains(st)) try out.append(a, st);
    program.data.program.body = try out.toOwnedSlice(a);
}


/// Enumerations (`class Color(Enum): RED = 1`, CPython's own enum.py). What
/// `EnumType.__prepare__`/`__new__` and `_proto_member.__set_name__` do when
/// an enumeration is made runs here, at compile time: the class gets the
/// state EnumType gives it (`_member_names_`, `_member_map_`,
/// `_value2member_map_`, `_member_type_`, `_value_repr_`, `_use_args_`, ...;
/// a Flag's `_boundary_`, `_flag_mask_`, ...), and each member is built as
/// `__set_name__` builds it, by a function the compiler writes for the class
/// (`RED = 1` -> `RED = __zy_enum_member__Color("RED", 1)`), so `Color.RED`
/// is still a plain class attribute. Everything else (`Color(1)`,
/// `Color["RED"]`, `for c in Color`, repr, `_missing_`, Flag operations) is
/// enum.py's own code: EnumType's methods act on the class (see
/// `metaclassMethods`), and `Enum.__new__` is every enumeration's `__new__`.
const enum_meta = "zy_enum__EnumType";

/// enum.py's class shown as `name` (`Enum`, `Flag`): its linked name, which
/// may carry a mark (enum.py binds `Enum = Flag = ... = None` first).
fn enumModuleClass(classes: *std.StringHashMap(*Node), name: []const u8) ?[]const u8 {
    var it = classes.valueIterator();
    while (it.next()) |c| {
        const cd = c.*.data.class_def;
        if (std.mem.eql(u8, cd.py_module, "enum") and std.mem.eql(u8, ast.displayName(cd.name), name) and
            std.mem.startsWith(u8, cd.name, "zy_enum__")) return cd.name;
    }
    return null;
}

/// What EnumType works out for an enumeration from its bases.
const EnumInfo = struct {
    /// `_member_type_`, as Python: `object`, `int`, `str`, `float`.
    member_type: []const u8,
    /// The class a built-in member type is built on (`class IntEnum(int,
    /// ...)`: its `int` base), whose `__init__` takes the value.
    data_base: ?[]const u8 = null,
    /// `_value_repr_`, as Python.
    value_repr: []const u8,
    first_enum: ?[]const u8,
    /// The enumeration whose `__new_member__` (a `__new__` of its own)
    /// builds the members, if any.
    new_owner: ?[]const u8 = null,
    use_args: bool,
    is_flag: bool,
    /// `_boundary_`, as Python (a Flag's).
    boundary: []const u8,
};

const EnumError = error{ OutOfMemory, UnsupportedEnum };

const Enums = struct {
    a: std.mem.Allocator,
    classes: *std.StringHashMap(*Node),
    infos: std.StringHashMap(EnumInfo),
    /// enum.py's `Enum`, `Flag` and `ReprEnum`.
    root: []const u8,
    flag: ?[]const u8,
    repr_enum: ?[]const u8,
    /// The classes under `@_simple_enum(...)` (their `use_args=`, if given).
    simple: std.StringHashMap(?bool),
    /// The classes under `@global_enum` (its `update_str`).
    global: std.StringHashMap(bool),

    fn init(a: std.mem.Allocator, classes: *std.StringHashMap(*Node)) ?Enums {
        const root = enumModuleClass(classes, "Enum") orelse return null;
        return .{
            .a = a,
            .classes = classes,
            .infos = std.StringHashMap(EnumInfo).init(a),
            .root = root,
            .flag = enumModuleClass(classes, "Flag"),
            .repr_enum = enumModuleClass(classes, "ReprEnum"),
            .simple = std.StringHashMap(?bool).init(a),
            .global = std.StringHashMap(bool).init(a),
        };
    }

    fn isEnum(e: *Enums, name: []const u8, depth: usize) bool {
        if (depth > 32) return false;
        if (std.mem.eql(u8, name, e.root)) return true;
        const c = e.classes.get(name) orelse return false;
        for (c.data.class_def.bases) |b| if (e.isEnum(b, depth + 1)) return true;
        return false;
    }

    fn isSubclass(e: *Enums, name: []const u8, of: []const u8, depth: usize) bool {
        if (depth > 32) return false;
        if (std.mem.eql(u8, name, of)) return true;
        const c = e.classes.get(name) orelse return false;
        for (c.data.class_def.bases) |b| if (e.isSubclass(b, of, depth + 1)) return true;
        return false;
    }

    /// `int`, `str`... for the class a built-in base becomes (`class
    /// IntEnum(int, ...)` is built on collections' `_UserInt`, see the parser).
    fn builtinOf(name: []const u8) ?[]const u8 {
        const pairs = [_][2][]const u8{ .{ "___UserInt", "int" }, .{ "__UserString", "str" }, .{ "___UserTuple", "tuple" }, .{ "___UserFloat", "float" }, .{ "__UserList", "list" }, .{ "__UserDict", "dict" }, .{ "___UserSet", "set" } };
        if (!std.mem.startsWith(u8, name, "zy__ext_collections__")) return null;
        for (pairs) |p| if (std.mem.endsWith(u8, name, p[0])) return p[1];
        return null;
    }

    /// The classes of `name`'s MRO, depth first (enough for the questions
    /// EnumType asks of them).
    fn mro(e: *Enums, name: []const u8, out: *std.ArrayList([]const u8), depth: usize) EnumError!void {
        if (depth > 32) return;
        for (out.items) |x| if (std.mem.eql(u8, x, name)) return;
        try out.append(e.a, name);
        const c = e.classes.get(name) orelse return;
        for (c.data.class_def.bases) |b| try e.mro(b, out, depth + 1);
    }

    fn ownMethod(e: *Enums, cls: []const u8, name: []const u8) ?*Node {
        const c = e.classes.get(cls) orelse return null;
        for (c.data.class_def.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, name)) return m;
        return null;
    }

    /// `_find_data_type_`: the type of a mixin with a `__new__` of its own.
    fn dataType(e: *Enums, bases: []const []const u8) EnumError!?struct { []const u8, ?[]const u8 } {
        var found: ?struct { []const u8, ?[]const u8 } = null;
        for (bases) |chain| {
            var ms = std.ArrayList([]const u8).empty;
            try e.mro(chain, &ms, 0);
            var candidate: ?[]const u8 = null;
            for (ms.items) |base| {
                if (std.mem.eql(u8, base, "object")) continue;
                if (e.isEnum(base, 0)) {
                    const bi = (try e.info(base)) orelse continue;
                    if (!std.mem.eql(u8, bi.member_type, "object")) {
                        found = .{ bi.member_type, bi.data_base };
                        break;
                    }
                } else if (builtinOf(base)) |t| {
                    found = .{ t, base };
                    break;
                } else if (e.ownMethod(base, "__new__") != null) {
                    found = .{ candidate orelse base, null };
                    break;
                } else candidate = candidate orelse base;
            }
        }
        return found;
    }

    /// `_find_data_repr_`.
    fn dataRepr(e: *Enums, bases: []const []const u8) EnumError![]const u8 {
        for (bases) |chain| {
            var ms = std.ArrayList([]const u8).empty;
            try e.mro(chain, &ms, 0);
            for (ms.items) |base| {
                if (std.mem.eql(u8, base, "object")) continue;
                if (e.isEnum(base, 0)) {
                    const bi = (try e.info(base)) orelse continue;
                    return bi.value_repr;
                }
                if (builtinOf(base)) |t| return try std.fmt.allocPrint(e.a, "{s}.__repr__", .{t});
                if (e.ownMethod(base, "__repr__") != null) return try std.fmt.allocPrint(e.a, "{s}.__repr__", .{base});
            }
        }
        return "None";
    }

    fn info(e: *Enums, name: []const u8) EnumError!?EnumInfo {
        if (e.infos.get(name)) |i| return i;
        if (!e.isEnum(name, 0)) return null;
        const c = e.classes.get(name).?;
        const cd = c.data.class_def;
        var r = EnumInfo{ .member_type = "object", .value_repr = "None", .first_enum = null, .use_args = false, .is_flag = false, .boundary = "None" };
        // `_get_mixins_`: no bases, `Enum` itself.
        if (cd.bases.len > 0) {
            const last = cd.bases[cd.bases.len - 1];
            if (!e.isEnum(last, 0)) return fail(c, "new enumerations should be created as `EnumName([mixin_type, ...] [data_type,] enum_type)`");
            r.first_enum = last;
            if (try e.dataType(cd.bases)) |dt| {
                r.member_type = dt[0];
                r.data_base = dt[1];
            }
            r.value_repr = try e.dataRepr(cd.bases);
        }
        // `_find_new_`: a `__new__` of its own (now `__new_member__`, see
        // `enumNewMethods`), else the first `__new_member__` of the member
        // type or the first enumeration; `object.__new__` and `Enum.__new__`
        // take no arguments.
        if (e.simple.get(name)) |use_args| {
            // `_simple_enum`: a `__new__` of its own, else the member type's;
            // `use_args=`, else the enumeration's.
            if (e.ownMethod(name, "__new_member__") != null) r.new_owner = name;
            const fi = (try e.info(r.first_enum.?)).?;
            r.use_args = use_args orelse fi.use_args;
        } else if (r.first_enum) |fe| {
            if (e.ownMethod(name, "__new_member__") != null) {
                r.new_owner = name;
            } else {
                var ms = std.ArrayList([]const u8).empty;
                try e.mro(fe, &ms, 0);
                for (ms.items) |b| if (e.ownMethod(b, "__new_member__") != null) {
                    r.new_owner = b;
                    break;
                };
            }
            r.use_args = r.new_owner != null or !std.mem.eql(u8, r.member_type, "object");
        }
        r.is_flag = if (e.flag) |f| e.isSubclass(name, f, 0) else false;
        // `boundary=` in the class statement, or the first enumeration's.
        var own_boundary: ?[]const u8 = null;
        for (cd.class_kwargs) |kw| if (std.mem.eql(u8, kw.name, "boundary")) {
            if (kw.value.kind != .identifier) return fail(c, "an enumeration's boundary= must name a FlagBoundary member");
            own_boundary = kw.value.data.identifier.name;
        };
        r.boundary = own_boundary orelse if (r.first_enum) |fe| (if (try e.info(fe)) |fi| fi.boundary else "None") else "None";
        try e.infos.put(name, r);
        return r;
    }
};

fn enumFail(at: *Node, msg: []const u8) error{UnsupportedEnum} {
    @import("../desugar.zig").diag = .{ .msg = msg, .line = at.line, .col = at.col, .file = at.file };
    return error.UnsupportedEnum;
}
const fail = enumFail;

/// A `__new__` in an enumeration's body builds its members (EnumType keeps it
/// as `__new_member__`; the class's `__new__` is `Enum.__new__`, the lookup
/// by value): it becomes a static `__new_member__(cls, ...)`, before
/// `newMethods` would take it for the constructor. (Not `Enum`'s own.)
pub fn enumNewMethods(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
    var e = Enums.init(a, &classes) orelse return;
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = &st.data.class_def;
        if (std.mem.eql(u8, cd.name, e.root)) continue;
        var simple = false;
        for (cd.decorators) |d| if (d.kind == .call and d.data.call.callee.kind == .identifier and
            std.mem.endsWith(u8, d.data.call.callee.data.identifier.name, "_simple_enum"))
        {
            simple = true;
        };
        if (!simple and !e.isEnum(cd.name, 0)) continue;
        for (cd.methods) |m| {
            if (m.kind != .function_def or !std.mem.eql(u8, m.data.function_def.name, "__new__")) continue;
            m.data.function_def.name = "__new_member__";
            const d = try mkNode(a, m, .identifier, .{ .identifier = .{ .name = "staticmethod" } });
            m.data.function_def.decorators = try std.mem.concat(a, *Node, &.{ m.data.function_def.decorators, &.{d} });
        }
    }
}

fn isDunderName(n: []const u8) bool {
    return n.len > 4 and std.mem.startsWith(u8, n, "__") and std.mem.endsWith(u8, n, "__") and n[2] != '_' and n[n.len - 3] != '_';
}

fn isSunderName(n: []const u8) bool {
    return n.len > 2 and n[0] == '_' and n[n.len - 1] == '_' and n[1] != '_' and n[n.len - 2] != '_';
}

/// `_Color__x`: a name private to the class.
fn isPrivateName(cls: []const u8, n: []const u8) bool {
    const shown = ast.displayName(cls);
    var plain = shown;
    while (plain.len > 0 and plain[0] == '_') plain = plain[1..];
    if (n.len < plain.len + 3 or n[0] != '_' or !std.mem.startsWith(u8, n[1..], plain)) return false;
    const rest = n[1 + plain.len ..];
    return std.mem.startsWith(u8, rest, "__") and !std.mem.endsWith(u8, rest, "__");
}

/// The callee's name without a module's prefix (`zy_enum__auto` -> `auto`).
fn calleeIs(v: *Node, name: []const u8) bool {
    if (v.kind != .call or v.data.call.callee.kind != .identifier) return false;
    const cn = v.data.call.callee.data.identifier.name;
    if (std.mem.eql(u8, cn, name)) return true;
    // (`__zy_enum_auto()`: what the functional API's names get, see
    // decorators.zig `enumCallSource`.)
    if (std.mem.eql(u8, name, "auto") and std.mem.eql(u8, cn, "__zy_enum_auto")) return true;
    return std.mem.startsWith(u8, cn, "zy_enum__") and std.mem.eql(u8, cn["zy_enum__".len..], name);
}

/// `_is_descriptor` of a class body value, as far as the compiler can tell:
/// a function, or an object of a class with `__get__`/`__set__`/`__delete__`.
fn isDescriptorValue(e: *Enums, v: *Node) bool {
    if (v.kind == .lambda_expr) return true;
    if (v.kind != .call or v.data.call.callee.kind != .identifier) return false;
    const cn = v.data.call.callee.data.identifier.name;
    for ([_][]const u8{ "property", "staticmethod", "classmethod" }) |d| if (std.mem.eql(u8, cn, d)) return true;
    if (std.mem.endsWith(u8, cn, "property")) return true;
    for ([_][]const u8{ "__get__", "__set__", "__delete__" }) |dn| {
        var ms = std.ArrayList([]const u8).empty;
        e.mro(cn, &ms, 0) catch return false;
        for (ms.items) |b| if (e.ownMethod(b, dn) != null) return true;
    }
    return false;
}

/// A class attribute statement (`name = value`) from Python source.
fn classBodyAttrs(a: std.mem.Allocator, at: *Node, src: []const u8) ![]*Node {
    var txt = std.ArrayList(u8).empty;
    try txt.appendSlice(a, "class __ZyE:\n");
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |l| if (l.len > 0) try txt.print(a, "    {s}\n", .{l});
    const body = try parseEnumSnippet(a, txt.items);
    const attrs = body[0].data.class_def.class_attrs;
    for (attrs) |n| setPosDeep(n, at);
    return attrs;
}

fn parseEnumSnippet(a: std.mem.Allocator, src: []const u8) ![]*Node {
    var lex = lexer.Lexer.init(a, src);
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const prog = try p.parseProgram();
    return prog.data.program.body;
}

fn setPosDeep(n: *Node, at: *Node) void {
    const P = struct {
        at: *Node,
        fn visit(p: *@This(), m: *Node) void {
            m.line = p.at.line;
            m.col = p.at.col;
            m.file = p.at.file;
            ast.forEachChild(m, p, visit);
        }
    };
    var p = P{ .at = at };
    P.visit(&p, n);
}

pub fn enumClasses(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
    var e = Enums.init(a, &classes) orelse return;
    // `@_simple_enum(etype, boundary=, use_args=)` makes the class an
    // enumeration of `etype` (`convert_class`, run here); `@global_enum`
    // gives it module-named reprs (see `lowerEnum`).
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = &st.data.class_def;
        var keep = std.ArrayList(*Node).empty;
        for (cd.decorators) |d| {
            const callee = if (d.kind == .call) d.data.call.callee else d;
            const dn = if (callee.kind == .identifier) callee.data.identifier.name else {
                try keep.append(a, d);
                continue;
            };
            if (std.mem.eql(u8, dn, "zy_enum___simple_enum")) {
                const etype: []const u8 = if (d.kind == .call and d.data.call.args.len > 0 and d.data.call.args[0].kind == .identifier) d.data.call.args[0].data.identifier.name else e.root;
                if (!e.isEnum(etype, 0)) return fail(d, "_simple_enum() needs an enumeration class");
                var use_args: ?bool = null;
                var kws = std.ArrayList(ast.KwArg).empty;
                try kws.appendSlice(a, cd.class_kwargs);
                if (d.kind == .call) for (d.data.call.kwargs) |kw| {
                    if (std.mem.eql(u8, kw.name, "boundary")) {
                        try kws.append(a, kw);
                    } else if (std.mem.eql(u8, kw.name, "use_args")) {
                        if (kw.value.kind != .bool_literal) return fail(d, "_simple_enum()'s use_args must be True or False");
                        use_args = kw.value.data.bool_literal.value;
                    }
                };
                cd.class_kwargs = kws.items;
                const nb = try a.alloc([]const u8, 1);
                nb[0] = etype;
                cd.bases = nb;
                cd.base = etype;
                try e.simple.put(cd.name, use_args);
                continue;
            }
            if (std.mem.eql(u8, dn, "zy_enum__global_enum")) {
                var update_str = false;
                if (d.kind == .call) {
                    if (d.data.call.args.len > 0 and d.data.call.args[0].kind == .bool_literal) update_str = d.data.call.args[0].data.bool_literal.value;
                    for (d.data.call.kwargs) |kw| if (std.mem.eql(u8, kw.name, "update_str") and kw.value.kind == .bool_literal) {
                        update_str = kw.value.data.bool_literal.value;
                    };
                }
                try e.global.put(cd.name, update_str);
                continue;
            }
            try keep.append(a, d);
        }
        cd.decorators = keep.items;
    }
    var out = std.ArrayList(*Node).empty;
    // (The members of each enumeration, `Color.RED = v` below.)
    var members = std.StringHashMap(void).init(a);
    for (program.data.program.body) |st| {
        if (st.kind != .class_def or !e.isEnum(st.data.class_def.name, 0)) {
            try out.append(a, st);
            continue;
        }
        for (st.data.class_def.class_attrs) |ca| if (ca.kind == .assign and ca.data.assign.target_node == null and
            !std.mem.startsWith(u8, ca.data.assign.target, "_"))
        {
            try members.put(try std.fmt.allocPrint(a, "{s}\x00{s}", .{ st.data.class_def.name, ca.data.assign.target }), {});
        };
        try lowerEnum(&e, st, &out);
    }
    program.data.program.body = try out.toOwnedSlice(a);
    if (members.count() > 0) try enumMemberStores(a, program, &members);
}

/// `Color.RED = v` with `RED` a member of the enumeration `Color`: Python's
/// AttributeError (`EnumType.__setattr__`), "cannot reassign member 'RED'";
/// `del Color.RED` too (`EnumType.__delattr__`).
fn enumMemberStores(a: std.mem.Allocator, program: *Node, members: *std.StringHashMap(void)) !void {
    const V = struct {
        a: std.mem.Allocator,
        members: *std.StringHashMap(void),
        fn visit(v: *@This(), n: *Node) void {
            if (n.kind == .assign) if (n.data.assign.target_node) |tn| if (tn.kind == .member and tn.data.member.target.kind == .identifier) {
                const key = std.fmt.allocPrint(v.a, "{s}\x00{s}", .{ tn.data.member.target.data.identifier.name, tn.data.member.name }) catch return;
                if (v.members.contains(key)) {
                    const src = std.fmt.allocPrint(v.a, "raise AttributeError(\"cannot reassign member '{s}'\")\n", .{tn.data.member.name}) catch return;
                    const body = parseEnumSnippet(v.a, src) catch return;
                    const r = body[0];
                    setPosDeep(r, n);
                    n.* = r.*;
                    return;
                }
            };
            // `del Color.RED`: "'Color' cannot delete member 'RED'."
            // (`EnumType.__delattr__`).
            if (n.kind == .del_stmt) {
                const tn = n.data.del_stmt.target;
                if (tn.kind == .member and tn.data.member.target.kind == .identifier) {
                    const cname = tn.data.member.target.data.identifier.name;
                    const key = std.fmt.allocPrint(v.a, "{s}\x00{s}", .{ cname, tn.data.member.name }) catch return;
                    if (v.members.contains(key)) {
                        const src = std.fmt.allocPrint(v.a, "raise AttributeError(\"'{s}' cannot delete member '{s}'.\")\n", .{ ast.displayName(cname), tn.data.member.name }) catch return;
                        const body = parseEnumSnippet(v.a, src) catch return;
                        const r = body[0];
                        setPosDeep(r, n);
                        n.* = r.*;
                        return;
                    }
                }
            }
            ast.forEachChild(n, v, visit);
        }
    };
    var v = V{ .a = a, .members = members };
    V.visit(&v, program);
}

/// `_new_member_(enum_class, *args)` when it is the `__new__` of an
/// enumeration (`owner`'s, kept as `__new_member__`): a copy of it with its
/// `cls` the class `c`, `__zy_enum_new__<c>`, placed in `out`; there
/// `str.__new__(cls, v)` (the member type's) is an object of `c` holding
/// `v` (`__zy_enum_data__<c>`). True when it takes the arguments spread
/// (`__new__(cls, value, label)`), false when as the tuple (`*values`).
fn enumNewMemberFn(e: *Enums, st: *Node, owner: []const u8, c: []const u8, out: *std.ArrayList(*Node)) !bool {
    const a = e.a;
    const m = e.ownMethod(owner, "__new_member__").?;
    const f = try clone.node(a, m);
    const fd = &f.data.function_def;
    if (fd.params.len == 0) return fail(m, "an enumeration's __new__ takes the class first");
    const cls = fd.params[0].name;
    for (fd.body) |b| @import("default_args.zig").renameVar(b, cls, c);
    var ps = try a.dupe(ast.Param, fd.params[1..]);
    const spread = !(ps.len == 1 and ps[0].is_vararg);
    if (!spread) ps[0].is_vararg = false;
    fd.params = ps;
    fd.name = try std.fmt.allocPrint(a, "__zy_enum_new__{s}", .{c});
    fd.class_name = null;
    fd.decorators = &.{};
    const inf = (try e.info(c)).?;
    // `int.__new__(cls, v)` / `super().__new__(cls, v)`: the member
    // type's, an object of the class with the value of its built-in base.
    const R = struct {
        a: std.mem.Allocator,
        maker: ?[]const u8,
        used: bool = false,
        fn go(r: *@This(), n: *Node) void {
            ast.forEachChild(n, r, go);
            if (n.kind != .call or n.data.call.args.len != 2) return;
            const ce = n.data.call.callee;
            const linked = ce.kind == .identifier and std.mem.startsWith(u8, ce.data.identifier.name, "__zy_") and
                std.mem.endsWith(u8, ce.data.identifier.name, "___new__");
            const written = ce.kind == .member and std.mem.eql(u8, ce.data.member.name, "__new__") and
                (ce.data.member.target.kind == .identifier or ce.data.member.target.kind == .call);
            if (!linked and !written) return;
            if (written and ce.data.member.target.kind == .identifier and std.mem.eql(u8, ce.data.member.target.data.identifier.name, "object")) return;
            const mk = r.maker orelse return;
            r.used = true;
            const callee = mkNode(r.a, n, .identifier, .{ .identifier = .{ .name = mk } }) catch return;
            const args = r.a.alloc(*Node, 1) catch return;
            args[0] = n.data.call.args[1];
            n.data.call = .{ .callee = callee, .args = args };
        }
    };
    var r = R{ .a = a, .maker = if (inf.data_base != null) try std.fmt.allocPrint(a, "__zy_enum_data__{s}", .{c}) else null };
    for (fd.body) |b| R.go(&r, b);
    setPosDeep(f, st);
    try out.append(a, f);
    if (r.used) {
        const src = try std.fmt.allocPrint(a, "def __zy_enum_data__{s}(v):\n    m = object.__new__({s})\n    {s}.__init__(m, v)\n    return m\n", .{ c, c, inf.data_base.? });
        for (try parseEnumSnippet(a, src)) |n| {
            setPosDeep(n, st);
            try out.append(a, n);
        }
    }
    return spread;
}

/// The methods `EnumType.__new__` (and `_simple_enum`, `global_enum`) set on
/// the class: with a mixed-in data type (`ReprEnum`), its `__str__` and
/// `__format__`; `__repr__`, `__str__`, `__format__` and `__reduce_ex__` the
/// enumeration's where the class would get the data type's or object's; a
/// Flag's operators where a mixin has its own; `@global_enum`'s reprs.
fn enumMethods(e: *Enums, st: *Node, inf: EnumInfo) !void {
    const a = e.a;
    const cd = &st.data.class_def;
    const c = cd.name;
    var src = std.ArrayList(u8).empty;
    var set = std.StringHashMap(void).init(a);
    const own = struct {
        fn has(cd2: *ast.ClassDef, s2: *std.StringHashMap(void), n: []const u8) bool {
            if (s2.contains(n)) return true;
            for (cd2.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, n)) return true;
            for (cd2.class_attrs) |ca| if (ca.kind == .assign and ca.data.assign.target_node == null and std.mem.eql(u8, ca.data.assign.target, n)) return true;
            return false;
        }
    }.has;
    const sigs = [_][3][]const u8{
        .{ "__repr__", "self", "self" },               .{ "__str__", "self", "self" },
        .{ "__format__", "self, format_spec", "self, format_spec" }, .{ "__reduce_ex__", "self, proto", "self, proto" },
        .{ "__or__", "self, other", "self, other" },   .{ "__and__", "self, other", "self, other" },
        .{ "__xor__", "self, other", "self, other" },  .{ "__ror__", "self, other", "self, other" },
        .{ "__rand__", "self, other", "self, other" }, .{ "__rxor__", "self, other", "self, other" },
        .{ "__invert__", "self", "self" },
    };
    const sigOf = struct {
        fn f(n: []const u8) [3][]const u8 {
            for (sigs) |sg| if (std.mem.eql(u8, sg[0], n)) return sg;
            unreachable;
        }
    }.f;
    const simple = e.simple.contains(c);
    // `ReprEnum` among the bases: the data type's `__str__`/`__format__`.
    if (!simple) if (e.repr_enum) |re| for (cd.bases) |b| if (std.mem.eql(u8, b, re)) {
        const db = inf.data_base orelse return fail(st, "ReprEnum subclasses must be mixed with a data type (i.e. int, str, float, etc.)");
        if (!own(cd, &set, "__format__")) {
            try src.print(a, "def __format__(self, format_spec):\n    return {s}.__format__(self, format_spec)\n", .{db});
            try set.put("__format__", {});
        }
        if (!own(cd, &set, "__str__")) {
            // (A data type with no `__str__`, as `int`: its `__repr__`.)
            const m = if (e.ownMethod(db, "__str__") != null) "__str__" else "__repr__";
            try src.print(a, "def __str__(self):\n    return {s}.{s}(self)\n", .{ db, m });
            try set.put("__str__", {});
        }
    };
    // Where the class finds a method: the data type's or object's means the
    // enumeration's.
    if (inf.first_enum) |fe| for ([_][]const u8{ "__repr__", "__str__", "__format__", "__reduce_ex__" }) |nm| {
        if (own(cd, &set, nm)) continue;
        var ms = std.ArrayList([]const u8).empty;
        try e.mro(c, &ms, 0);
        var found: ?[]const u8 = null;
        for (ms.items[1..]) |b| if (e.ownMethod(b, nm) != null) {
            found = b;
            break;
        };
        const data_or_object = if (found) |fo| (inf.data_base != null and std.mem.eql(u8, fo, inf.data_base.?)) else true;
        if (!data_or_object) continue;
        var fms = std.ArrayList([]const u8).empty;
        try e.mro(fe, &fms, 0);
        const from = for (fms.items) |b| {
            if (e.ownMethod(b, nm) != null) break b;
        } else continue;
        const sg = sigOf(nm);
        try src.print(a, "def {s}({s}):\n    return {s}.{s}({s})\n", .{ nm, sg[1], from, nm, sg[2] });
        try set.put(nm, {});
    };
    // A Flag's operators, over a mixin's (`int.__or__`).
    if (inf.is_flag) if (e.flag) |fl| if (!std.mem.eql(u8, c, fl)) for ([_][]const u8{ "__or__", "__and__", "__xor__", "__ror__", "__rand__", "__rxor__", "__invert__" }) |nm| {
        if (own(cd, &set, nm)) continue;
        const sg = sigOf(nm);
        try src.print(a, "def {s}({s}):\n    return {s}.{s}({s})\n", .{ nm, sg[1], fl, nm, sg[2] });
        try set.put(nm, {});
    };
    // `@global_enum`: `__repr__` (and `__str__`) name the module.
    if (e.global.get(c)) |update_str| {
        var keep = std.ArrayList(*Node).empty;
        const repl_str = update_str or (if (e.repr_enum) |re| !e.isSubclass(c, re, 0) else true);
        for (cd.methods) |m| {
            if (m.kind == .function_def and (std.mem.eql(u8, m.data.function_def.name, "__repr__") or
                (repl_str and std.mem.eql(u8, m.data.function_def.name, "__str__")))) continue;
            try keep.append(a, m);
        }
        cd.methods = keep.items;
        try src.print(a, "def __repr__(self):\n    return zy_enum__{s}(self)\n", .{if (inf.is_flag) "global_flag_repr" else "global_enum_repr"});
        if (repl_str) try src.appendSlice(a, "def __str__(self):\n    return zy_enum__global_str(self)\n");
    }
    if (src.items.len == 0) return;
    var txt = std.ArrayList(u8).empty;
    try txt.appendSlice(a, "class __ZyE:\n");
    var it = std.mem.splitScalar(u8, src.items, '\n');
    while (it.next()) |l| if (l.len > 0) try txt.print(a, "    {s}\n", .{l});
    const body = try parseEnumSnippet(a, txt.items);
    var ms = std.ArrayList(*Node).empty;
    for (cd.methods) |m| {
        // (Replaced: a `@global_enum` method above.)
        var replaced = false;
        for (body[0].data.class_def.methods) |nm| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, nm.data.function_def.name)) {
            replaced = true;
        };
        if (!replaced) try ms.append(a, m);
    }
    for (body[0].data.class_def.methods) |m| {
        setPosDeep(m, st);
        m.data.function_def.class_name = c;
        try ms.append(a, m);
    }
    cd.methods = ms.items;
}

/// One enumeration: its class state and members (`enumClasses`), and the
/// statements that go before and after its `class`.
fn lowerEnum(e: *Enums, st: *Node, out: *std.ArrayList(*Node)) !void {
    const a = e.a;
    const cd = &st.data.class_def;
    const c = cd.name;
    const inf = (try e.info(c)).?;
    // `_check_for_existing_members_`: an enumeration with members is final.
    for (cd.bases) |b| {
        var ms = std.ArrayList([]const u8).empty;
        try e.mro(b, &ms, 0);
        for (ms.items) |base| if (e.isEnum(base, 0) and !std.mem.eql(u8, base, c)) {
            const bn = e.classes.get(base) orelse continue;
            for (bn.data.class_def.class_attrs) |ba| if (ba.kind == .assign and ba.data.assign.value.kind == .call and
                ba.data.assign.value.data.call.callee.kind == .identifier and
                std.mem.startsWith(u8, ba.data.assign.value.data.call.callee.data.identifier.name, "__zy_enum_member__"))
            {
                return fail(st, try std.fmt.allocPrint(a, "<enum '{s}'> cannot extend <enum '{s}'>", .{ ast.displayName(c), ast.displayName(base) }));
            };
        };
    }
    // `_ignore_`: names that are neither members nor attributes.
    var ignore = std.ArrayList([]const u8).empty;
    for (cd.class_attrs) |ca| {
        if (ca.kind != .assign or ca.data.assign.target_node != null or !std.mem.eql(u8, ca.data.assign.target, "_ignore_")) continue;
        const v = ca.data.assign.value;
        switch (v.kind) {
            .string_literal => {
                var it = std.mem.tokenizeAny(u8, v.data.string_literal.value, " ,");
                while (it.next()) |nm| try ignore.append(a, nm);
            },
            .list, .tuple => for (if (v.kind == .list) v.data.list.elements else v.data.tuple.elements) |el| {
                if (el.kind != .string_literal) return fail(ca, "an enumeration's _ignore_ must be written out: a string or a list of strings");
                try ignore.append(a, el.data.string_literal.value);
            },
            else => return fail(ca, "an enumeration's _ignore_ must be written out: a string or a list of strings"),
        }
    }
    try ignore.append(a, "_ignore_");
    // A `_generate_next_value_` of its own is a staticmethod.
    for (cd.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, "_generate_next_value_")) {
        var static = false;
        for (m.data.function_def.decorators) |d| if (d.kind == .identifier and std.mem.eql(u8, d.data.identifier.name, "staticmethod")) {
            static = true;
        };
        if (!static) {
            const d = try mkNode(a, m, .identifier, .{ .identifier = .{ .name = "staticmethod" } });
            m.data.function_def.decorators = try std.mem.concat(a, *Node, &.{ m.data.function_def.decorators, &.{d} });
        }
    };
    // The class body as `EnumDict.__setitem__` sorts it.
    var attrs = std.ArrayList(*Node).empty;
    var members = std.ArrayList([]const u8).empty;
    var order: ?*Node = null;
    for (cd.class_attrs) |ca| {
        if (ca.kind != .assign or ca.data.assign.target_node != null or ca.data.assign.bare_annot) {
            try attrs.append(a, ca);
            continue;
        }
        const asn = &ca.data.assign;
        var key = asn.target;
        var ignored = false;
        for (ignore.items) |ig| if (std.mem.eql(u8, ig, key)) {
            ignored = true;
        };
        if (ignored) continue;
        if (std.mem.eql(u8, key, "__order__")) key = "_order_";
        if (std.mem.eql(u8, key, "_order_")) {
            order = asn.value;
            continue;
        }
        if (isPrivateName(c, key) or isDunderName(key)) {
            try attrs.append(a, ca);
            continue;
        }
        if (isSunderName(key)) {
            const allowed = [_][]const u8{ "_generate_next_value_", "_numeric_repr_", "_missing_", "_iter_member_", "_iter_member_by_value_", "_iter_member_by_def_", "_add_alias_", "_add_value_alias_" };
            var ok = std.mem.startsWith(u8, key, "_repr_");
            for (allowed) |al| if (std.mem.eql(u8, al, key)) {
                ok = true;
            };
            if (!ok) return fail(ca, try std.fmt.allocPrint(a, "_sunder_ names, such as '{s}', are reserved for future Enum use", .{key}));
            try attrs.append(a, ca);
            continue;
        }
        if (calleeIs(asn.value, "nonmember") and asn.value.data.call.args.len == 1) {
            asn.value = asn.value.data.call.args[0];
            try attrs.append(a, ca);
            continue;
        }
        if (isDescriptorValue(e, asn.value)) {
            try attrs.append(a, ca);
            continue;
        }
        for (members.items) |m| if (std.mem.eql(u8, m, key)) {
            return fail(ca, try std.fmt.allocPrint(a, "'{s}' already defined as a member", .{key}));
        };
        for (cd.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, key)) {
            return fail(ca, try std.fmt.allocPrint(a, "'{s}' already defined as a method", .{key}));
        };
        if (std.mem.eql(u8, key, "mro")) return fail(ca, "invalid enum member name(s) 'mro'");
        if (calleeIs(asn.value, "member") and asn.value.data.call.args.len == 1) asn.value = asn.value.data.call.args[0];
        // `_add_member_`: a member named as a descriptor of a base (a
        // property such as `name`/`value`, a method) is reached through a
        // redirecting enum property; that is not built here.
        {
            var ms = std.ArrayList([]const u8).empty;
            for (cd.bases) |b| try e.mro(b, &ms, 0);
            for (ms.items) |b| if (e.ownMethod(b, key) != null)
                return fail(ca, try std.fmt.allocPrint(a, "an enum member named '{s}', like a method or property of its bases, is not supported", .{key}));
        }
        // `auto()`: the value `_generate_next_value_` gives (`auto(v)`: v).
        if (calleeIs(asn.value, "auto")) {
            if (asn.value.data.call.args.len == 1) {
                asn.value = asn.value.data.call.args[0];
            } else {
                const nm = try mkNode(a, ca, .string_literal, .{ .string_literal = .{ .value = key } });
                const args = try a.alloc(*Node, 1);
                args[0] = nm;
                const callee = try mkNode(a, ca, .identifier, .{ .identifier = .{ .name = try std.fmt.allocPrint(a, "__zy_enum_auto__{s}", .{c}) } });
                asn.value = try mkNode(a, ca, .call, .{ .call = .{ .callee = callee, .args = args } });
            }
        }
        // In the class body a member's name is still its value (`ADMIN = READ
        // | WRITE`, the values `EnumDict` holds): what its member was given.
        {
            const Raw = struct {
                a: std.mem.Allocator,
                c: []const u8,
                names: []const []const u8,
                fn go(r: *@This(), n: *Node) void {
                    switch (n.kind) {
                        .lambda_expr, .function_def, .class_def => return,
                        .identifier => {
                            for (r.names) |m| if (std.mem.eql(u8, m, n.data.identifier.name)) {
                                const d = mkNode(r.a, n, .identifier, .{ .identifier = .{ .name = std.fmt.allocPrint(r.a, "__zy_enum_raw__{s}", .{r.c}) catch return } }) catch return;
                                const k = mkNode(r.a, n, .string_literal, .{ .string_literal = .{ .value = m } }) catch return;
                                n.* = .{ .kind = .index, .line = n.line, .col = n.col, .file = n.file, .data = .{ .index = .{ .target = d, .index = k } } };
                                return;
                            };
                            return;
                        },
                        else => {},
                    }
                    ast.forEachChild(n, r, go);
                }
            };
            var raw = Raw{ .a = a, .c = c, .names = members.items };
            Raw.go(&raw, asn.value);
        }
        const nm = try mkNode(a, ca, .string_literal, .{ .string_literal = .{ .value = key } });
        const args = try a.alloc(*Node, 2);
        args[0] = nm;
        args[1] = asn.value;
        const callee = try mkNode(a, ca, .identifier, .{ .identifier = .{ .name = try std.fmt.allocPrint(a, "__zy_enum_member__{s}", .{c}) } });
        asn.value = try mkNode(a, ca, .call, .{ .call = .{ .callee = callee, .args = args } });
        try members.append(a, key);
        try attrs.append(a, ca);
    }
    // The state EnumType gives the class, before its members.
    var state = std.ArrayList(u8).empty;
    try state.print(a,
        \\_member_names_ = []
        \\_member_map_ = {{}}
        \\_value2member_map_ = {{}}
        \\_hashable_values_ = []
        \\_unhashable_values_ = []
        \\_unhashable_values_map_ = {{}}
        \\_member_type_ = {s}
        \\_value_repr_ = {s}
        \\_use_args_ = {s}
        \\
    , .{ inf.member_type, inf.value_repr, if (inf.use_args) "True" else "False" });
    if (inf.is_flag) try state.print(a,
        \\_boundary_ = {s}
        \\_flag_mask_ = 0
        \\_singles_mask_ = 0
        \\_all_bits_ = 0
        \\_inverted_ = None
        \\
    , .{inf.boundary});
    cd.class_attrs = try std.mem.concat(a, *Node, &.{ try classBodyAttrs(a, st, state.items), attrs.items });
    try enumMethods(e, st, inf);

    // Before the class: the values given so far (`EnumDict._last_values`).
    var pre = std.ArrayList(u8).empty;
    try pre.print(a, "__zy_enum_lv__{s} = []\n__zy_enum_raw__{s} = {{}}\n", .{ c, c });
    for (try parseEnumSnippet(a, pre.items)) |n| {
        setPosDeep(n, st);
        try out.append(a, n);
    }
    try out.append(a, st);

    // After it: what builds a member (`_proto_member.__set_name__`).
    var src = std.ArrayList(u8).empty;
    try src.print(a,
        \\def __zy_enum_auto__{s}(name):
        \\    return {s}._generate_next_value_(name, 1, len(__zy_enum_lv__{s}), __zy_enum_lv__{s}[:])
        \\def __zy_enum_member__{s}(member_name, value):
        \\    __zy_enum_lv__{s}.append(value)
        \\    __zy_enum_raw__{s}[member_name] = value
        \\    if isinstance(value, tuple):
        \\        args = value
        \\    else:
        \\        args = (value,)
        \\
    , .{ c, c, c, c, c, c, c });
    if (std.mem.eql(u8, inf.member_type, "tuple")) try src.appendSlice(a, "    args = (args,)\n");
    if (inf.new_owner) |no| {
        // `_new_member_(enum_class, *args)`: the `__new__` of `no`, with its
        // `cls` this class.
        const spread = try enumNewMemberFn(e, st, no, c, out);
        try src.print(a, "    enum_member = __zy_enum_new__{s}({s}args)\n", .{ c, if (spread) "*" else "" });
        try src.appendSlice(a, "    if not hasattr(enum_member, '_value_'):\n");
        if (std.mem.eql(u8, inf.member_type, "object")) {
            try src.appendSlice(a, "        enum_member._value_ = value\n");
        } else try src.print(a, "        enum_member._value_ = {s}(*args)\n", .{inf.member_type});
        try src.appendSlice(a, "    member_value = enum_member._value_\n");
    } else if (inf.data_base) |db| {
        // `int.__new__(cls, *args)`: an object of the class, with the value
        // its built-in base keeps.
        try src.print(a, "    enum_member = object.__new__({s})\n    {s}.__init__(enum_member, *args)\n", .{ c, db });
        try src.print(a, "    enum_member._value_ = {s}(*args)\n    member_value = enum_member._value_\n", .{inf.member_type});
    } else if (std.mem.eql(u8, inf.member_type, "object")) {
        try src.print(a, "    enum_member = object.__new__({s})\n    enum_member._value_ = value\n    member_value = value\n", .{c});
    } else return fail(st, try std.fmt.allocPrint(a, "an enumeration of members of type {s} is not supported", .{inf.member_type}));
    try src.print(a,
        \\    enum_member._name_ = member_name
        \\    enum_member.__objclass__ = {s}
        \\
    , .{c});
    // `enum_member.__init__(*args)`: an `__init__` of the program's (not
    // object's, nor the built-in base's).
    {
        var ms = std.ArrayList([]const u8).empty;
        try e.mro(c, &ms, 0);
        for (ms.items) |b| {
            if (Enums.builtinOf(b) != null) break;
            if (e.ownMethod(b, "__init__") != null) {
                try src.appendSlice(a, "    enum_member.__init__(*args)\n");
                break;
            }
        }
    }
    try src.print(a, "    enum_member._sort_order_ = len({s}._member_names_)\n", .{c});
    if (inf.is_flag) try src.print(a,
        \\    if isinstance(member_value, int):
        \\        {s}._flag_mask_ |= member_value
        \\        if zy_enum___is_single_bit(member_value):
        \\            {s}._singles_mask_ |= member_value
        \\    {s}._all_bits_ = 2 ** (({s}._flag_mask_).bit_length()) - 1
        \\
    , .{ c, c, c, c });
    try src.print(a,
        \\    canonical = enum_member
        \\    try:
        \\        try:
        \\            canonical = {s}._value2member_map_[member_value]
        \\        except TypeError:
        \\            found = False
        \\            for name, canonical_member in {s}._member_map_.items():
        \\                if canonical_member._value_ == member_value:
        \\                    canonical = canonical_member
        \\                    found = True
        \\                    break
        \\            if not found:
        \\                raise KeyError
        \\    except KeyError:
        \\
    , .{ c, c });
    if (inf.is_flag) {
        try src.print(a, "        if isinstance(member_value, int) and zy_enum___is_single_bit(member_value):\n            {s}._member_names_.append(member_name)\n", .{c});
    } else try src.print(a, "        {s}._member_names_.append(member_name)\n", .{c});
    try src.print(a,
        \\    {s}._member_map_[member_name] = canonical
        \\    try:
        \\        {s}._value2member_map_.setdefault(member_value, canonical)
        \\        if member_value not in {s}._hashable_values_:
        \\            {s}._hashable_values_.append(member_value)
        \\    except TypeError:
        \\        {s}._unhashable_values_.append(member_value)
        \\        {s}._unhashable_values_map_.setdefault(member_name, []).append(member_value)
        \\    return canonical
        \\
    , .{ c, c, c, c, c, c });
    // The end of `EnumType.__new__`. A Flag iterates its members in
    // definition order when their values are not ascending.
    // (`enum_class._iter_member_ = enum_class._iter_member_by_def_`: the
    // class's `_iter_member_` asks which, once its members are made.)
    if (inf.is_flag and members.items.len > 0) {
        var has_own = false;
        for (cd.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, "_iter_member_")) {
            has_own = true;
        };
        for (cd.class_attrs) |ca| if (ca.kind == .assign and ca.data.assign.target_node == null and std.mem.eql(u8, ca.data.assign.target, "_iter_member_")) {
            has_own = true;
        };
        if (!has_own) {
            try src.print(a,
                \\__zy_enum_values__{s} = [m._value_ for m in {s}]
                \\__zy_enum_by_def__{s} = __zy_enum_values__{s} != sorted(__zy_enum_values__{s})
                \\
            , .{ c, c, c, c, c });
            const mtxt = try std.fmt.allocPrint(a,
                \\class __ZyE:
                \\    @classmethod
                \\    def _iter_member_(cls, value):
                \\        if __zy_enum_by_def__{s}:
                \\            return cls._iter_member_by_def_(value)
                \\        return cls._iter_member_by_value_(value)
                \\
            , .{c});
            const body = try parseEnumSnippet(a, mtxt);
            for (body[0].data.class_def.methods) |m| {
                setPosDeep(m, st);
                m.data.function_def.class_name = c;
            }
            cd.methods = try std.mem.concat(a, *Node, &.{ cd.methods, body[0].data.class_def.methods });
        }
    }
    // `_order_`: the members, in order (a Flag's single-bit ones), aliases
    // left out.
    if (order) |o| {
        const names = blk: {
            var ns = std.ArrayList(u8).empty;
            switch (o.kind) {
                .string_literal => {
                    var it = std.mem.tokenizeAny(u8, o.data.string_literal.value, " ,");
                    while (it.next()) |nm| try ns.print(a, "'{s}', ", .{nm});
                },
                .list, .tuple => for (if (o.kind == .list) o.data.list.elements else o.data.tuple.elements) |el| {
                    if (el.kind != .string_literal) return fail(o, "an enumeration's _order_ must be written out");
                    try ns.print(a, "'{s}', ", .{el.data.string_literal.value});
                },
                else => return fail(o, "an enumeration's _order_ must be written out"),
            }
            break :blk ns.items;
        };
        try src.print(a, "__zy_enum_order__{s} = [{s}]\n", .{ c, names });
        if (inf.is_flag) try src.print(a, "__zy_enum_order__{s} = [o for o in __zy_enum_order__{s} if o not in {s}._member_map_ or zy_enum___is_single_bit({s}[o]._value_)]\n", .{ c, c, c, c });
        try src.print(a,
            \\__zy_enum_order__{s} = [o for o in __zy_enum_order__{s} if o not in {s}._member_map_ or (o in {s}._member_map_ and o in {s}._member_names_)]
            \\if __zy_enum_order__{s} != {s}._member_names_:
            \\    raise TypeError('member order does not match _order_:\n  %r\n  %r' % ({s}._member_names_, __zy_enum_order__{s}))
            \\
        , .{ c, c, c, c, c, c, c, c, c });
    }
    for (try parseEnumSnippet(a, src.items)) |n| {
        setPosDeep(n, st);
        try out.append(a, n);
    }
}


/// `__init_subclass__` is a classmethod (Python makes it one), and a `class`
/// statement, once the class is made, runs `super(C,
/// C).__init_subclass__(**kw)` with the statement's keywords, as
/// `type.__new__` does: the hook of the nearest class after `C` in its MRO
/// (calling, with `super()`, the next one's). A class no class of the
/// program gives a hook to has `object`'s, which does nothing.
/// What `type.__new__` runs once it has made a class, where its class
/// statement runs (`__set_name__` of its descriptors, then the nearest
/// `__init_subclass__`): `effects`, by class name, placed after the class's
/// marker (`"\x00class:C"`, the linker's: in the code of its module, a block
/// of it or a function included), else right after the class; after what a
/// pass before placed there, which `type.__new__` runs first.
fn atClassStatements(a: std.mem.Allocator, body: []*Node, effects: *const std.StringHashMap([]*Node)) ![]*Node {
    const S = struct {
        fn markerOf(st: *Node) ?[]const u8 {
            if (st.kind != .expr_stmt or st.data.expr_stmt.expr.kind != .string_literal) return null;
            const lit = st.data.expr_stmt.expr.data.string_literal.value;
            return if (std.mem.startsWith(u8, lit, "\x00class:")) lit["\x00class:".len..] else null;
        }
        /// `C.d.__set_name__(C, "n")` / `super(C, C).__init_subclass__()`.
        fn isEffectOf(st: *Node, cn: []const u8) bool {
            if (st.kind != .expr_stmt or st.data.expr_stmt.expr.kind != .call) return false;
            const c = st.data.expr_stmt.expr.data.call;
            if (c.callee.kind != .member) return false;
            const m = c.callee.data.member.name;
            if (!std.mem.eql(u8, m, "__set_name__") and !std.mem.eql(u8, m, "__init_subclass__")) return false;
            const t = c.callee.data.member.target;
            const first = if (t.kind == .call and t.data.call.callee.kind == .identifier and std.mem.eql(u8, t.data.call.callee.data.identifier.name, "super"))
                t.data.call.args
            else
                c.args;
            return first.len > 0 and first[0].kind == .identifier and std.mem.eql(u8, first[0].data.identifier.name, cn);
        }
    };
    const W = struct {
        a: std.mem.Allocator,
        effects: *const std.StringHashMap([]*Node),
        marked: std.StringHashMap(void),
        fn mark(w: *@This(), b: []*Node) anyerror!void {
            for (b) |st| {
                if (S.markerOf(st)) |cn| try w.marked.put(cn, {});
                try w.blocks(st, mark);
            }
        }
        /// The bodies of a block (`if`, `try`, a loop...) and of a function
        /// (a class of its own lifted out, desugar `liftLocalClasses`).
        fn blocks(w: *@This(), st: *Node, comptime f: fn (*@This(), []*Node) anyerror!void) !void {
            switch (st.kind) {
                .function_def => try f(w, st.data.function_def.body),
                .if_stmt => {
                    try f(w, st.data.if_stmt.then_body);
                    if (st.data.if_stmt.else_body) |eb| try f(w, eb);
                },
                .while_stmt => {
                    try f(w, st.data.while_stmt.body);
                    if (st.data.while_stmt.orelse_body) |ob| try f(w, ob);
                },
                .for_stmt => {
                    try f(w, st.data.for_stmt.body);
                    if (st.data.for_stmt.orelse_body) |ob| try f(w, ob);
                },
                .with_stmt => try f(w, st.data.with_stmt.body),
                .try_stmt => {
                    const t = st.data.try_stmt;
                    try f(w, t.body);
                    for (t.handlers) |h| try f(w, h.body);
                    if (t.except_body) |eb| try f(w, eb);
                    if (t.orelse_body) |ob| try f(w, ob);
                    if (t.finally_body) |fb| try f(w, fb);
                },
                .match_stmt => for (st.data.match_stmt.cases) |cs| try f(w, cs.body),
                else => {},
            }
        }
        fn place(w: *@This(), bp: *[]*Node) anyerror!void {
            var out = std.ArrayList(*Node).empty;
            var pending_cn: ?[]const u8 = null;
            var pending: []*Node = &.{};
            for (bp.*) |st| {
                if (pending_cn) |pc| if (!S.isEffectOf(st, pc)) {
                    try out.appendSlice(w.a, pending);
                    pending_cn = null;
                };
                try out.append(w.a, st);
                const cn: ?[]const u8 = if (S.markerOf(st)) |m| m else if (st.kind == .class_def and !w.marked.contains(st.data.class_def.name)) st.data.class_def.name else null;
                if (cn) |c| if (w.effects.get(c)) |e| {
                    pending_cn = c;
                    pending = e;
                };
                try w.placeIn(st);
            }
            if (pending_cn != null) try out.appendSlice(w.a, pending);
            if (out.items.len != bp.len) bp.* = out.items;
        }
        fn placeIn(w: *@This(), st: *Node) anyerror!void {
            switch (st.kind) {
                .function_def => try w.place(&st.data.function_def.body),
                .if_stmt => {
                    try w.place(&st.data.if_stmt.then_body);
                    if (st.data.if_stmt.else_body != null) try w.place(&st.data.if_stmt.else_body.?);
                },
                .while_stmt => {
                    try w.place(&st.data.while_stmt.body);
                    if (st.data.while_stmt.orelse_body != null) try w.place(&st.data.while_stmt.orelse_body.?);
                },
                .for_stmt => {
                    try w.place(&st.data.for_stmt.body);
                    if (st.data.for_stmt.orelse_body != null) try w.place(&st.data.for_stmt.orelse_body.?);
                },
                .with_stmt => try w.place(&st.data.with_stmt.body),
                .try_stmt => {
                    const t = &st.data.try_stmt;
                    try w.place(&t.body);
                    for (t.handlers) |*h| try w.place(&h.body);
                    if (t.except_body != null) try w.place(&t.except_body.?);
                    if (t.orelse_body != null) try w.place(&t.orelse_body.?);
                    if (t.finally_body != null) try w.place(&t.finally_body.?);
                },
                .match_stmt => for (st.data.match_stmt.cases) |*cs| try w.place(&cs.body),
                else => {},
            }
        }
    };
    var w = W{ .a = a, .effects = effects, .marked = std.StringHashMap(void).init(a) };
    try w.mark(body);
    var b = body;
    try w.place(&b);
    return b;
}

/// `__init_subclass__`: a classmethod without saying so; the nearest one
/// of a class's bases runs with the keywords of its class statement, where
/// that statement runs (`super(C, C).__init_subclass__(**kw)`, as
/// `type.__new__` does). With none in its bases it is `object`'s, which
/// takes no keywords: a class statement that gives some, with no metaclass
/// to take them, is Python's TypeError when it runs.
pub fn initSubclass(a: std.mem.Allocator, program: *Node) !void {
    var hooked = std.StringHashMap(void).init(a);
    var parents = std.StringHashMap([]const []const u8).init(a);
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
    var hooks = std.StringHashMap([]*Node).init(a);
    // The classes whose metaclass's `__new__` runs (`metaclasses`).
    var meta_new = std.StringHashMap(void).init(a);
    for (program.data.program.body) |st| if (st.kind == .function_def) {
        const fname = st.data.function_def.name;
        if (std.mem.startsWith(u8, fname, meta_new_prefix)) try meta_new.put(fname[meta_new_prefix.len..], {});
    };
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = &st.data.class_def;
        try parents.put(cd.name, cd.bases);
        // Whether an ancestor has one: the nearest runs (`super`).
        var queue = std.ArrayList([]const u8).empty;
        try queue.appendSlice(a, cd.bases);
        var inherits = false;
        var qi: usize = 0;
        while (qi < queue.items.len) : (qi += 1) {
            if (hooked.contains(queue.items[qi])) {
                inherits = true;
                break;
            }
            if (parents.get(queue.items[qi])) |bs| try queue.appendSlice(a, bs);
        }
        for (cd.methods) |m| {
            if (m.kind != .function_def or !std.mem.eql(u8, m.data.function_def.name, "__init_subclass__")) continue;
            try hooked.put(cd.name, {});
            const fd = &m.data.function_def;
            var is_cm = false;
            for (fd.decorators) |d| if (d.kind == .identifier and std.mem.eql(u8, d.data.identifier.name, "classmethod")) {
                is_cm = true;
            };
            if (!is_cm) {
                const dec = try a.create(Node);
                dec.* = .{ .kind = .identifier, .line = m.line, .col = m.col, .file = m.file, .data = .{ .identifier = .{ .name = "classmethod" } } };
                fd.decorators = try std.mem.concat(a, *Node, &.{ fd.decorators, &.{dec} });
            }
        }
        var kws = std.ArrayList(ast.KwArg).empty;
        for (cd.class_kwargs) |kw| if (!std.mem.eql(u8, kw.name, "metaclass")) try kws.append(a, kw);
        // With a metaclass whose `__new__` is the program's, what it gives
        // `type.__new__` is what the hook gets (`metaclasses`); with
        // `type.__new__` itself, the keywords of the statement. (EnumType's
        // own keywords, `boundary`, are not the hook's.)
        if (meta_new.contains(cd.name)) continue;
        if (metaOf(&classes, cd.name, 0)) |mname| {
            const mcls = classes.get(mname) orelse classes.get(try std.fmt.allocPrint(a, "zy_{s}", .{mname}));
            if (mcls) |mc| if (std.mem.eql(u8, mc.data.class_def.name, enum_meta) and !inherits) continue;
        }
        if (!inherits and kws.items.len == 0) continue;
        const mk = struct {
            fn id(al: std.mem.Allocator, at: *Node, name: []const u8) !*Node {
                const n = try al.create(Node);
                n.* = .{ .kind = .identifier, .line = at.line, .col = at.col, .file = at.file, .data = .{ .identifier = .{ .name = name } } };
                return n;
            }
        };
        const sargs = try a.alloc(*Node, 2);
        sargs[0] = try mk.id(a, st, cd.name);
        sargs[1] = try mk.id(a, st, cd.name);
        const sup = try a.create(Node);
        sup.* = .{ .kind = .call, .line = st.line, .col = st.col, .file = st.file, .data = .{ .call = .{ .callee = try mk.id(a, st, "super"), .args = sargs } } };
        const mem = try a.create(Node);
        mem.* = .{ .kind = .member, .line = st.line, .col = st.col, .file = st.file, .data = .{ .member = .{ .target = sup, .name = "__init_subclass__" } } };
        const call = try a.create(Node);
        call.* = .{ .kind = .call, .line = st.line, .col = st.col, .file = st.file, .data = .{ .call = .{ .callee = mem, .args = &.{}, .kwargs = kws.items } } };
        const es = try a.alloc(*Node, 1);
        es[0] = try a.create(Node);
        es[0].* = .{ .kind = .expr_stmt, .line = st.line, .col = st.col, .file = st.file, .data = .{ .expr_stmt = .{ .expr = call } } };
        try hooks.put(cd.name, es);
    }
    if (hooks.count() > 0) program.data.program.body = try atClassStatements(a, program.data.program.body, &hooks);
}


pub fn hasReturn(body: []*Node) bool {
    const R = struct {
        found: bool = false,
        fn go(r: *@This(), n: *Node) void {
            if (n.kind == .return_stmt) r.found = true;
            if (n.kind == .function_def or n.kind == .lambda_expr) return;
            ast.forEachChild(n, r, go);
        }
    };
    var r = R{};
    for (body) |st| R.go(&r, st);
    return r.found;
}


/// El docstring de un cuerpo (su primera sentencia, si es un texto), o null.
pub fn docOf(body: []*Node) ?[]const u8 {
    if (body.len == 0) return null;
    const st = body[0];
    if (st.kind != .expr_stmt or st.data.expr_stmt.expr.kind != .string_literal) return null;
    return st.data.expr_stmt.expr.data.string_literal.value;
}


/// El docstring de una clase: un texto suelto en su cuerpo (el parser lo deja
/// con los atributos de clase) antes de cualquier método o atributo.
pub fn classDoc(cd: ast.ClassDef) ?[]const u8 {
    if (cd.class_attrs.len == 0) return null;
    const st = cd.class_attrs[0];
    if (st.kind != .expr_stmt or st.data.expr_stmt.expr.kind != .string_literal) return null;
    for (cd.methods) |m| if (m.line < st.line) return null;
    return st.data.expr_stmt.expr.data.string_literal.value;
}


/// `C.__doc__` of a class whose docstring nothing assigns, and `C.p.__doc__`
/// of a property: the docstring (or None), when compiling. (A function's, `f.__doc__`, `C.m.__doc__`: its
/// specials and its dict when it runs, codegen/fattrs.zig.)
pub fn docStrings(a: std.mem.Allocator, program: *Node) !void {
    var docs = std.StringHashMap(?[]const u8).init(a);
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) {
        try docs.put(st.data.class_def.name, classDoc(st.data.class_def));
        try classes.put(st.data.class_def.name, st);
    };
    if (docs.count() == 0) return;
    // A class whose `__doc__` the program assigns (`C.__doc__ = ...`): read
    // when it runs, not its docstring.
    var assigned = std.StringHashMap(void).init(a);
    const A = struct {
        out: *std.StringHashMap(void),
        fn go(v: @This(), n: *Node) void {
            if (n.kind == .assign) if (n.data.assign.target_node) |tn| if (tn.kind == .member and std.mem.eql(u8, tn.data.member.name, "__doc__") and
                tn.data.member.target.kind == .identifier) v.out.put(tn.data.member.target.data.identifier.name, {}) catch {};
            ast.forEachChild(n, v, go);
        }
    };
    for (program.data.program.body) |st| A.go(.{ .out = &assigned }, st);
    const V = struct {
        docs: *std.StringHashMap(?[]const u8),
        assigned: *std.StringHashMap(void),
        classes: *std.StringHashMap(*Node),
        fn set(n: *Node, doc: ?[]const u8) void {
            if (doc) |d| {
                n.kind = .string_literal;
                n.data = .{ .string_literal = .{ .value = d } };
            } else {
                n.kind = .none_literal;
                n.data = .{ .none_literal = {} };
            }
        }
        fn visit(v: *@This(), n: *Node) void {
            if (n.kind == .member and std.mem.eql(u8, n.data.member.name, "__doc__")) {
                const t = n.data.member.target;
                // `C.p.__doc__` of a property: its getter's docstring (a
                // property's is read-only).
                if (t.kind == .member and t.data.member.target.kind == .identifier) if (v.classes.get(t.data.member.target.data.identifier.name)) |cn| {
                    for (cn.data.class_def.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, t.data.member.name)) {
                        for (m.data.function_def.decorators) |d| if (d.kind == .identifier and std.mem.eql(u8, d.data.identifier.name, "property"))
                            return set(n, docOf(m.data.function_def.body));
                    };
                };
                if (t.kind == .identifier and !v.assigned.contains(t.data.identifier.name)) if (v.docs.get(t.data.identifier.name)) |doc| return set(n, doc);
            }
            ast.forEachChild(n, v, visit);
        }
    };
    var v = V{ .docs = &docs, .assigned = &assigned, .classes = &classes };
    for (program.data.program.body) |st| V.visit(&v, st);
}

/// `class C(metaclass=M)` con `M` una clase del programa (`class M(type)`):
/// Python corre `M.__new__(M, "C", bases, ns)` y `M.__init__(C, ...)` al
/// definir `C` (y cada subclase, que hereda la metaclase). Es donde viven los
/// registros de clases. Las clases no son objetos en tiempo de ejecución, así
/// que cada llamada se especializa para su clase: el cuerpo del método, con
/// la metaclase, el nombre, las bases y la clase ya sustituidos, como una
/// función que se llama justo después de la definición.
/// `super().__new__(...)`/`type.__new__(...)` es la clase misma; el
/// espacio de nombres llega vacío.
/// The function a metaclass's `__new__` becomes for a class `C`:
/// `__zy_meta__new___C`.
const meta_new_prefix = "__zy_meta__new___";

pub fn metaclasses(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
    var any = false;
    for (program.data.program.body) |st| if (st.kind == .class_def and st.data.class_def.metaclass != null) {
        any = true;
    };
    if (!any) return;
    var out = std.ArrayList(*Node).empty;
    // The calls of the metaclass's methods, where the class statement runs
    // (`atClassStatements`): in a block or a function too.
    var effects = std.StringHashMap([]*Node).init(a);
    for (program.data.program.body) |st| {
        try out.append(a, st);
        if (st.kind != .class_def) continue;
        const cd = st.data.class_def;
        const mname = metaOf(&classes, cd.name, 0) orelse continue;
        // El enlazador da a las clases del programa su prefijo (`zy_`), pero
        // el argumento `metaclass=` no es un nombre del AST y llega sin él.
        const mcls = classes.get(mname) orelse classes.get(try std.fmt.allocPrint(a, "zy_{s}", .{mname})) orelse continue;
        // La metaclase misma (y otras metaclases) no pasan por ella.
        if (isMetaclass(&classes, cd.name, 0)) continue;
        // Lo que hace `EnumType.__new__` lo hace `enumClasses` al compilar.
        if (std.mem.eql(u8, mcls.data.class_def.name, enum_meta)) continue;
        // The keywords of the class statement go to the metaclass's
        // `__new__` and `__init__` (`M(name, bases, ns, **kw)`).
        var kws = std.ArrayList(ast.KwArg).empty;
        for (cd.class_kwargs) |kw| if (!std.mem.eql(u8, kw.name, "metaclass")) try kws.append(a, kw);
        var calls = std.ArrayList(*Node).empty;
        for ([_][]const u8{ "__new__", "__init__" }) |which| {
            const m = methodOf(mcls, which) orelse continue;
            const f = try clone.node(a, m);
            const fd = &f.data.function_def;
            const params = fd.params;
            if (params.len < 1) continue;
            var sub = MetaSub{
                .a = a,
                .cls = cd.name,
                .self_name = params[0].name,
                .self_to = if (std.mem.eql(u8, which, "__new__")) mcls.data.class_def.name else cd.name,
                .at = st,
                .type_new = try std.fmt.allocPrint(a, "__zy_meta_type_new_{s}", .{cd.name}),
            };
            for (fd.body) |b| sub.visit(b);
            // `type.__new__(m, name, bases, ns, **kw)`: the class, its
            // ancestors' `__init_subclass__` given those keywords.
            if (sub.type_new_used) try out.append(a, try typeNewDef(a, st, cd.name, sub.type_new));
            fd.name = try std.fmt.allocPrint(a, "__zy_meta{s}_{s}", .{ which, cd.name });
            // (Its other parameters: what `M(name, bases, ns, **kw)` binds,
            // `*args` and `**kw` among them.)
            fd.params = params[1..];
            fd.class_name = null;
            fd.decorators = &.{};
            try out.append(a, f);
            const callee = try mkNode(a, st, .identifier, .{ .identifier = .{ .name = fd.name } });
            // The class's name, its bases and its namespace (an empty dict:
            // the class itself is made when the program is compiled).
            const margs = try a.alloc(*Node, 3);
            margs[0] = try mkNode(a, st, .string_literal, .{ .string_literal = .{ .value = ast.displayName(cd.name) } });
            const els = try a.alloc(*Node, cd.bases.len);
            for (cd.bases, 0..) |b, i| els[i] = try mkNode(a, st, .identifier, .{ .identifier = .{ .name = b } });
            margs[1] = try mkNode(a, st, .tuple, .{ .tuple = .{ .elements = els } });
            margs[2] = try classNamespace(a, st);
            const call = try mkNode(a, st, .call, .{ .call = .{ .callee = callee, .args = margs, .kwargs = kws.items } });
            try calls.append(a, try mkNode(a, st, .expr_stmt, .{ .expr_stmt = .{ .expr = call } }));
        }
        if (calls.items.len > 0) try effects.put(cd.name, calls.items);
    }
    program.data.program.body = if (effects.count() > 0) try atClassStatements(a, out.items, &effects) else out.items;
}

/// The namespace a metaclass is given for the class `st` (`M(name, bases,
/// ns)`): its `__module__`, `__qualname__` and the class variables its body
/// binds, as the class holds them (the class itself is made when the
/// program is compiled).
fn classNamespace(a: std.mem.Allocator, st: *Node) !*Node {
    const cd = st.data.class_def;
    var es = std.ArrayList(ast.DictEntry).empty;
    const str = struct {
        fn f(al: std.mem.Allocator, at: *Node, v: []const u8) !*Node {
            return mkNode(al, at, .string_literal, .{ .string_literal = .{ .value = v } });
        }
    }.f;
    try es.append(a, .{ .key = try str(a, st, "__module__"), .value = try str(a, st, if (cd.py_module.len > 0) cd.py_module else "__main__") });
    try es.append(a, .{ .key = try str(a, st, "__qualname__"), .value = try str(a, st, ast.displayName(cd.name)) });
    var seen = std.StringHashMap(void).init(a);
    for (cd.class_attrs) |ca| {
        if (ca.kind != .assign or ca.data.assign.target_node != null or ca.data.assign.bare_annot) continue;
        const t = ca.data.assign.target;
        if (std.mem.startsWith(u8, t, "__zy") or seen.contains(t)) continue;
        try seen.put(t, {});
        const cls = try mkNode(a, st, .identifier, .{ .identifier = .{ .name = cd.name } });
        try es.append(a, .{ .key = try str(a, st, t), .value = try mkNode(a, st, .member, .{ .member = .{ .target = cls, .name = t } }) });
    }
    return mkNode(a, st, .dict, .{ .dict = .{ .entries = es.items } });
}

/// `def <name>(ns, **kw): <C.k = v for ns's items>;
/// super(C, C).__init_subclass__(**kw); return C`: what `type.__new__` does
/// for the class `C` of a metaclass's `__new__` (the class itself is made
/// when the program is compiled; the namespace holds what `__new__` added).
fn typeNewDef(a: std.mem.Allocator, at: *Node, cls: []const u8, name: []const u8) !*Node {
    const kw_name = "__zy_kw";
    const ns_name = "__zy_ns";
    const src = try std.fmt.allocPrint(a, "for __zy_k in {s}:\n    if __zy_k != '__module__' and __zy_k != '__qualname__':\n        setattr({s}, __zy_k, {s}[__zy_k])\n", .{ ns_name, cls, ns_name });
    var lex = lexer.Lexer.init(a, src);
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const loop = (try p.parseProgram()).data.program.body[0];
    ast.setFile(loop, at.file);
    setLines(loop, at.line);
    const sargs = try a.alloc(*Node, 2);
    sargs[0] = try mkNode(a, at, .identifier, .{ .identifier = .{ .name = cls } });
    sargs[1] = try mkNode(a, at, .identifier, .{ .identifier = .{ .name = cls } });
    const sup = try mkNode(a, at, .call, .{ .call = .{ .callee = try mkNode(a, at, .identifier, .{ .identifier = .{ .name = "super" } }), .args = sargs } });
    const mem = try mkNode(a, at, .member, .{ .member = .{ .target = sup, .name = "__init_subclass__" } });
    const kw = try mkNode(a, at, .identifier, .{ .identifier = .{ .name = kw_name } });
    const call = try mkNode(a, at, .call, .{ .call = .{ .callee = mem, .args = &.{}, .star_kwargs = kw } });
    const body = try a.alloc(*Node, 3);
    body[0] = loop;
    body[1] = try mkNode(a, at, .expr_stmt, .{ .expr_stmt = .{ .expr = call } });
    body[2] = try mkNode(a, at, .return_stmt, .{ .return_stmt = .{ .value = try mkNode(a, at, .identifier, .{ .identifier = .{ .name = cls } }) } });
    const params = try a.alloc(ast.Param, 2);
    params[0] = .{ .name = ns_name };
    params[1] = .{ .name = kw_name, .is_kwarg = true };
    return mkNode(a, at, .function_def, .{ .function_def = .{ .name = name, .params = params, .body = body } });
}

/// `n` and all below it at line `line` (code made from text in place of a
/// statement).
fn setLines(n: *Node, line: usize) void {
    n.line = line;
    ast.forEachChild(n, line, struct {
        fn visit(l: usize, c: *Node) void {
            setLines(c, l);
        }
    }.visit);
}

fn mkNode(a: std.mem.Allocator, at: *Node, kind: ast.NodeKind, data: Node.Data) !*Node {
    const x = try a.create(Node);
    x.* = .{ .kind = kind, .line = at.line, .col = at.col, .file = at.file, .data = data };
    return x;
}

fn methodOf(cls: *Node, name: []const u8) ?*Node {
    for (cls.data.class_def.methods) |m| if (std.mem.eql(u8, m.data.function_def.name, name)) return m;
    return null;
}

/// La metaclase de una clase: la suya o la de su primera base que la tenga.
fn metaOf(classes: *std.StringHashMap(*Node), name: []const u8, depth: usize) ?[]const u8 {
    if (depth > 32) return null;
    const c = classes.get(name) orelse return null;
    if (c.data.class_def.metaclass) |m| return m;
    for (c.data.class_def.bases) |b| if (metaOf(classes, b, depth + 1)) |m| return m;
    return null;
}

/// ¿Hereda de `type`?
fn isMetaclass(classes: *std.StringHashMap(*Node), name: []const u8, depth: usize) bool {
    if (depth > 32) return false;
    if (std.mem.eql(u8, name, "type")) return true;
    const c = classes.get(name) orelse return false;
    for (c.data.class_def.bases) |b| if (isMetaclass(classes, b, depth + 1)) return true;
    return false;
}

const MetaSub = struct {
    a: std.mem.Allocator,
    cls: []const u8,
    self_name: []const u8,
    self_to: []const u8,
    at: *Node,
    /// The function that stands for `type.__new__` for this class
    /// (`typeNewDef`), and whether the body calls it.
    type_new: []const u8,
    type_new_used: bool = false,

    fn visit(s: *MetaSub, n: *Node) void {
        switch (n.kind) {
            .function_def, .class_def, .lambda_expr => return,
            // `return cls`: la clase no es un valor en ejecución y nadie usa
            // lo que devuelve la llamada; basta con salir.
            .return_stmt => if (n.data.return_stmt.value) |v| if (v.kind == .identifier) {
                n.data.return_stmt.value = null;
                return;
            },
            .identifier => {
                const nm = n.data.identifier.name;
                if (std.mem.eql(u8, nm, s.self_name)) n.data.identifier.name = s.self_to;
                return;
            },
            .call => {
                const c = n.data.call;
                if (c.callee.kind == .member) {
                    const mem = c.callee.data.member;
                    const via_super = mem.target.kind == .call and mem.target.data.call.callee.kind == .identifier and
                        std.mem.eql(u8, mem.target.data.call.callee.data.identifier.name, "super");
                    const via_type = mem.target.kind == .identifier and std.mem.eql(u8, mem.target.data.identifier.name, "type");
                    if (via_super or via_type) {
                        if (std.mem.eql(u8, mem.name, "__new__")) {
                            // (Its keywords, evaluated where they are.)
                            for (c.kwargs) |kw| s.visit(kw.value);
                            if (c.star_kwargs) |sk| s.visit(sk);
                            n.data.call.callee = mkNode(s.a, n, .identifier, .{ .identifier = .{ .name = s.type_new } }) catch return;
                            // The namespace (`type.__new__(m, name, bases, ns)`): what
                            // `__new__` put in it is the class's too.
                            const ns_arg = s.a.alloc(*Node, 1) catch return;
                            if (c.args.len >= 4) {
                                s.visit(c.args[3]);
                                ns_arg[0] = c.args[3];
                            } else ns_arg[0] = mkNode(s.a, n, .dict, .{ .dict = .{ .entries = &.{} } }) catch return;
                            n.data.call.args = ns_arg;
                            n.data.call.star_args = null;
                            s.type_new_used = true;
                            return;
                        }
                        if (std.mem.eql(u8, mem.name, "__init__")) {
                            n.kind = .none_literal;
                            n.data = .{ .none_literal = {} };
                            return;
                        }
                    }
                }
            },
            else => {},
        }
        ast.forEachChild(n, s, visitChild);
    }
    fn visitChild(s: *MetaSub, n: *Node) void {
        s.visit(n);
    }
};

/// `x = property(get_x, set_x, del_x)` en el cuerpo de una clase: es lo mismo
/// que los métodos con `@property`, `@x.setter` y `@x.deleter`, que es lo
/// que entiende el resto del compilador. Las funciones son métodos de la
/// clase (por nombre).
pub fn propertyValues(a: std.mem.Allocator, program: *Node) !void {
    // `defproperty(C, "name", doc=...)` (xml.dom.minicompat): a read-only
    // property of `C` read by its `_get_name` method.
    for (program.data.program.body) |st| {
        if (st.kind != .expr_stmt) continue;
        const e = st.data.expr_stmt.expr;
        if (e.kind != .call or e.data.call.callee.kind != .identifier or !std.mem.endsWith(u8, e.data.call.callee.data.identifier.name, "defproperty")) continue;
        const args = e.data.call.args;
        if (args.len < 2 or args[0].kind != .identifier or args[1].kind != .string_literal) continue;
        const cname = args[0].data.identifier.name;
        const pname = args[1].data.string_literal.value;
        for (program.data.program.body) |cst| {
            if (cst.kind != .class_def or !std.mem.eql(u8, cst.data.class_def.name, cname)) continue;
            const src = try std.fmt.allocPrint(a, "class __zy_prop_holder:\n    @property\n    def {s}(self):\n        return self._get_{s}()\n", .{ pname, pname });
            var lex = lexer.Lexer.init(a, src);
            const toks = try lex.tokenize();
            var p = parser.Parser.init(a, toks);
            const prog = try p.parseProgram();
            const m = prog.data.program.body[0].data.class_def.methods[0];
            m.data.function_def.class_name = cname;
            ast.setFile(m, st.file);
            m.line = st.line;
            cst.data.class_def.methods = try std.mem.concat(a, *Node, &.{ cst.data.class_def.methods, &.{m} });
            st.kind = .pass_stmt;
            st.data = .{ .pass_stmt = {} };
            break;
        }
    }
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = &st.data.class_def;
        var keep = std.ArrayList(*Node).empty;
        var extra = std.ArrayList(*Node).empty;
        for (cd.class_attrs) |ca| {
            if (ca.kind != .assign) {
                try keep.append(a, ca);
                continue;
            }
            const v = ca.data.assign.value;
            if (v.kind != .call or v.data.call.callee.kind != .identifier or
                !std.mem.eql(u8, v.data.call.callee.data.identifier.name, "property"))
            {
                try keep.append(a, ca);
                continue;
            }
            const c = v.data.call;
            var roles = [3]?[]const u8{ null, null, null };
            for (c.args, 0..) |arg, i| if (i < 3 and arg.kind == .identifier) {
                roles[i] = arg.data.identifier.name;
            };
            // `doc="..."`: the property's `__doc__`, as its getter's docstring.
            var doc: ?[]const u8 = null;
            for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, "doc") and kw.value.kind == .string_literal) {
                doc = kw.value.data.string_literal.value;
            };
            if (c.args.len >= 4 and c.args[3].kind == .string_literal) doc = c.args[3].data.string_literal.value;
            for (c.kwargs) |kw| if (kw.value.kind == .identifier) {
                if (std.mem.eql(u8, kw.name, "fget")) roles[0] = kw.value.data.identifier.name;
                if (std.mem.eql(u8, kw.name, "fset")) roles[1] = kw.value.data.identifier.name;
                if (std.mem.eql(u8, kw.name, "fdel")) roles[2] = kw.value.data.identifier.name;
            };
            // A method named in the class body may have been rewritten to its
            // unbound form (`C__zy_um_getx`): the method's own name.
            for (&roles) |*r| if (r.*) |nm| if (std.mem.indexOf(u8, nm, "__zy_um_")) |k| {
                r.* = nm[k + "__zy_um_".len ..];
            };
            // `nodeName = name = property(...)`: each name is the property.
            var names = std.ArrayList([]const u8).empty;
            try names.append(a, ca.data.assign.target);
            for (ca.data.assign.extra_targets) |et| if (et.kind == .identifier) try names.append(a, et.data.identifier.name);
            var src = std.ArrayList(u8).empty;
            try src.appendSlice(a, "class __zy_prop_holder:\n");
            for (names.items) |name| {
                if (roles[0]) |g| {
                    try src.print(a, "    @property\n    def {s}(self):\n", .{name});
                    if (doc) |dtext| {
                        try src.appendSlice(a, "        \"");
                        for (dtext) |ch| switch (ch) {
                            '\\' => try src.appendSlice(a, "\\\\"),
                            '"' => try src.appendSlice(a, "\\\""),
                            '\n' => try src.appendSlice(a, "\\n"),
                            else => try src.append(a, ch),
                        };
                        try src.appendSlice(a, "\"\n");
                    }
                    try src.print(a, "        return self.{s}()\n", .{g});
                }
                if (roles[1]) |s_| try src.print(a, "    @{s}.setter\n    def {s}(self, value):\n        self.{s}(value)\n", .{ name, name, s_ });
                if (roles[2]) |d| try src.print(a, "    @{s}.deleter\n    def {s}(self):\n        self.{s}()\n", .{ name, name, d });
            }
            if (roles[0] == null) {
                try keep.append(a, ca);
                continue;
            }
            var lex = lexer.Lexer.init(a, src.items);
            const toks = try lex.tokenize();
            var p = parser.Parser.init(a, toks);
            const prog = try p.parseProgram();
            for (prog.data.program.body) |h| if (h.kind == .class_def) for (h.data.class_def.methods) |m| {
                m.data.function_def.class_name = cd.name;
                m.line = ca.line;
                try extra.append(a, m);
            };
        }
        if (extra.items.len == 0) continue;
        cd.class_attrs = keep.items;
        cd.methods = try std.mem.concat(a, *Node, &.{ cd.methods, extra.items });
    }
}

/// `for cls in (A, B, C): body` over the program's own classes: the body
/// once per class, with `cls` replaced by it (each class is a different type,
/// so `cls()`, `raise cls(...)` and `cls.__name__` resolve statically). Only
/// when the body neither leaves the loop early nor rebinds `cls`, and has no
/// nested function that could capture it.
pub fn classTupleLoops(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(void).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, {});
    if (classes.count() == 0) return;
    const V = struct {
        a: std.mem.Allocator,
        classes: *std.StringHashMap(void),
        fn blocks(x: *Node) bool {
            const B = struct {
                bad: bool = false,
                depth: usize = 0,
                fn walk(b: *@This(), n: *Node) void {
                    if (b.bad) return;
                    switch (n.kind) {
                        .function_def, .lambda_expr, .class_def, .yield_expr, .return_stmt => {
                            b.bad = true;
                            return;
                        },
                        .break_stmt, .continue_stmt => if (b.depth == 0) {
                            b.bad = true;
                            return;
                        },
                        .for_stmt, .while_stmt => {
                            b.depth += 1;
                            ast.forEachChild(n, b, walk);
                            b.depth -= 1;
                            return;
                        },
                        else => {},
                    }
                    ast.forEachChild(n, b, walk);
                }
            };
            var b = B{};
            B.walk(&b, x);
            return b.bad;
        }
        fn rename(r: *const [2][]const u8, n: *Node) void {
            if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, r[0])) n.data.identifier.name = r[1];
            ast.forEachChild(n, r, rename);
        }
        fn go(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, go);
            if (n.kind != .for_stmt) return;
            const f = n.data.for_stmt;
            if (f.is_async or f.orelse_body != null or f.iter.kind != .tuple) return;
            const elems = f.iter.data.tuple.elements;
            if (elems.len == 0) return;
            for (elems) |e| if (e.kind != .identifier or !v.classes.contains(e.data.identifier.name)) return;
            for (f.body) |st| {
                if (blocks(st) or bindsDeep(st, f.var_name)) return;
            }
            var out = std.ArrayList(*Node).empty;
            for (elems) |e| {
                const body = v.a.alloc(*Node, f.body.len) catch return;
                const r = [2][]const u8{ f.var_name, e.data.identifier.name };
                for (f.body, 0..) |st, i| {
                    body[i] = clone.node(v.a, st) catch return;
                    rename(&r, body[i]);
                }
                const cond = v.a.create(Node) catch return;
                cond.* = .{ .kind = .bool_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .bool_literal = .{ .value = true } } };
                const blk = v.a.create(Node) catch return;
                blk.* = .{ .kind = .if_stmt, .line = n.line, .col = n.col, .file = n.file, .data = .{ .if_stmt = .{ .cond = cond, .then_body = body, .else_body = null } } };
                out.append(v.a, blk) catch return;
            }
            const cond = v.a.create(Node) catch return;
            cond.* = .{ .kind = .bool_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .bool_literal = .{ .value = true } } };
            n.* = .{ .kind = .if_stmt, .line = n.line, .col = n.col, .file = n.file, .data = .{ .if_stmt = .{ .cond = cond, .then_body = out.items, .else_body = null } } };
        }
    };
    var v = V{ .a = a, .classes = &classes };
    for (program.data.program.body) |st| V.go(&v, st);
}

/// `C.__abstractmethods__`: the names of the abstract methods `C` leaves
/// without an implementation, known at compile time
/// (`frozenset({"area", "name"})`).
pub fn abstractMethodsAttr(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
    if (classes.count() == 0) return;
    const V = struct {
        a: std.mem.Allocator,
        classes: *std.StringHashMap(*Node),
        fn resolved(v: *@This(), cls: []const u8, name: []const u8, depth: usize) ?*Node {
            if (depth > 64) return null;
            const cn = v.classes.get(cls) orelse return null;
            for (cn.data.class_def.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, name)) return m;
            for (cn.data.class_def.bases) |b| if (v.resolved(b, name, depth + 1)) |m| return m;
            return null;
        }
        fn collect(v: *@This(), top: []const u8, cls: []const u8, out: *std.ArrayList([]const u8), depth: usize) void {
            if (depth > 64) return;
            const cn = v.classes.get(cls) orelse return;
            for (cn.data.class_def.methods) |m| {
                if (m.kind != .function_def or !m.data.function_def.is_abstract) continue;
                const nm = m.data.function_def.name;
                var dup = false;
                for (out.items) |o| if (std.mem.eql(u8, o, nm)) {
                    dup = true;
                };
                if (dup) continue;
                const r = v.resolved(top, nm, 0) orelse continue;
                if (r.data.function_def.is_abstract) out.append(v.a, nm) catch {};
            }
            for (cn.data.class_def.bases) |b| v.collect(top, b, out, depth + 1);
        }
        fn go(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, go);
            if (n.kind != .member or !std.mem.eql(u8, n.data.member.name, "__abstractmethods__")) return;
            const t = n.data.member.target;
            if (t.kind != .identifier or !v.classes.contains(t.data.identifier.name)) return;
            var names = std.ArrayList([]const u8).empty;
            v.collect(t.data.identifier.name, t.data.identifier.name, &names, 0);
            var src = std.ArrayList(u8).empty;
            src.appendSlice(v.a, "frozenset(") catch return;
            if (names.items.len > 0) {
                src.appendSlice(v.a, "{") catch return;
                for (names.items, 0..) |nm, i| src.print(v.a, "{s}\"{s}\"", .{ if (i > 0) ", " else "", nm }) catch return;
                src.appendSlice(v.a, "}") catch return;
            }
            src.appendSlice(v.a, ")\n") catch return;
            var lex = lexer.Lexer.init(v.a, src.items);
            const toks = lex.tokenize() catch return;
            var p = parser.Parser.init(v.a, toks);
            const prog = p.parseProgram() catch return;
            if (prog.data.program.body.len != 1) return;
            var e = prog.data.program.body[0];
            if (e.kind == .expr_stmt) e = e.data.expr_stmt.expr;
            setLine(e, n.line);
            n.* = e.*;
        }
    };
    var v = V{ .a = a, .classes = &classes };
    for (program.data.program.body) |st| V.go(&v, st);
}

/// `Base.register(Clase)` de `abc` (una subclase virtual): desde ahí,
/// `isinstance(x, Base)` y `issubclass(C, Base)` también dicen que sí para
/// `Clase`. Las clases no son valores en ejecución, así que el registro se
/// resuelve al compilar: cada `isinstance(x, Base)` pasa a
/// `isinstance(x, (Base, Clase, ...))`. La llamada desaparece (`@Base.register`
/// sobre una clase, también).
/// `isinstance(x, P)` / `issubclass(C, P)` with `P` a protocol
/// (`class P(Protocol)`, `@runtime_checkable`): whether `x` has each of
/// P's members (its methods and class variables, and its protocol bases'),
/// as typing's `_ProtocolMeta.__instancecheck__` asks:
/// `hasattr(x, "m1") and hasattr(x, "m2")` (`x` taken once). In a tuple of
/// classes, `isinstance(x, (int,)) or <that>`.
pub fn protocolChecks(a: std.mem.Allocator, program: *Node) !void {
    var protos = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def and st.data.class_def.protocol) try protos.put(st.data.class_def.name, st);
    if (protos.count() == 0) return;
    // Each protocol's members, its bases' (protocols) too.
    var members = std.StringHashMap([]const []const u8).init(a);
    const skip = [_][]const u8{ "__init__", "__new__", "__slots__", "__module__", "__doc__", "__annotations__", "__dict__", "__weakref__", "__subclasshook__", "__class_getitem__", "__init_subclass__", "__abstractmethods__", "__parameters__", "__orig_bases__", "__qualname__", "__type_params__", "_is_protocol", "_is_runtime_protocol", "__match_args__" };
    var pit = protos.iterator();
    while (pit.next()) |e| {
        var names: std.StringArrayHashMapUnmanaged(void) = .empty;
        var stack = std.ArrayList(*Node).empty;
        try stack.append(a, e.value_ptr.*);
        var guard: usize = 0;
        while (stack.pop()) |cn| : (guard += 1) {
            if (guard > 64) break;
            const cd = cn.data.class_def;
            for (cd.methods) |m| try names.put(a, m.data.function_def.name, {});
            for (cd.class_attrs) |ca| if (ca.kind == .assign and ca.data.assign.target_node == null) try names.put(a, ca.data.assign.target, {});
            for (cd.bases) |b| if (protos.get(b)) |bn| try stack.append(a, bn);
        }
        var out = std.ArrayList([]const u8).empty;
        for (names.keys()) |n| {
            const sk = for (skip) |s| {
                if (std.mem.eql(u8, s, n)) break true;
            } else false;
            if (!sk and !std.mem.startsWith(u8, n, "__zy")) try out.append(a, n);
        }
        try members.put(e.key_ptr.*, out.items);
    }
    const V = struct {
        a: std.mem.Allocator,
        members: *std.StringHashMap([]const []const u8),
        n: usize = 0,
        fn mk(v: *@This(), at: *Node, kind: ast.NodeKind, data: Node.Data) ?*Node {
            const x = v.a.create(Node) catch return null;
            x.* = .{ .kind = kind, .line = at.line, .col = at.col, .file = at.file, .data = data };
            return x;
        }
        fn visit(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, visit);
            if (n.kind != .call or n.data.call.callee.kind != .identifier or n.data.call.args.len != 2) return;
            const fname = n.data.call.callee.data.identifier.name;
            if (!std.mem.eql(u8, fname, "isinstance") and !std.mem.eql(u8, fname, "issubclass")) return;
            const cls = n.data.call.args[1];
            const elems: []*Node = if (cls.kind == .tuple) cls.data.tuple.elements else @constCast(&[_]*Node{cls});
            var rest = std.ArrayList(*Node).empty;
            var ps = std.ArrayList([]const []const u8).empty;
            for (elems) |x| {
                if (x.kind == .identifier) if (v.members.get(x.data.identifier.name)) |ms| {
                    ps.append(v.a, ms) catch return;
                    continue;
                };
                rest.append(v.a, x) catch return;
            }
            if (ps.items.len == 0) return;
            // The object, once: a name as it is, else `(__zy_proN := x)`.
            const obj0 = n.data.call.args[0];
            var first: ?*Node = null;
            var oname: []const u8 = undefined;
            if (obj0.kind == .identifier) oname = obj0.data.identifier.name else {
                oname = std.fmt.allocPrint(v.a, "__zy_pro{d}", .{v.n}) catch return;
                v.n += 1;
                first = v.mk(n, .walrus_expr, .{ .walrus_expr = .{ .name = oname, .value = obj0 } }) orelse return;
            }
            var result: ?*Node = null;
            if (rest.items.len > 0) {
                const t = v.mk(cls, .tuple, .{ .tuple = .{ .elements = rest.items } }) orelse return;
                const args = v.a.alloc(*Node, 2) catch return;
                args[0] = first orelse (v.mk(n, .identifier, .{ .identifier = .{ .name = oname } }) orelse return);
                first = null;
                args[1] = t;
                result = v.mk(n, .call, .{ .call = .{ .callee = n.data.call.callee, .args = args } }) orelse return;
            }
            for (ps.items) |ms| {
                var conj: ?*Node = null;
                for (ms) |m| {
                    const args = v.a.alloc(*Node, 2) catch return;
                    args[0] = first orelse (v.mk(n, .identifier, .{ .identifier = .{ .name = oname } }) orelse return);
                    first = null;
                    args[1] = v.mk(n, .string_literal, .{ .string_literal = .{ .value = m } }) orelse return;
                    const callee = v.mk(n, .identifier, .{ .identifier = .{ .name = "hasattr" } }) orelse return;
                    const h = v.mk(n, .call, .{ .call = .{ .callee = callee, .args = args } }) orelse return;
                    conj = if (conj) |c| v.mk(n, .binary_op, .{ .binary_op = .{ .op = .logic_and, .left = c, .right = h } }) orelse return else h;
                }
                const one = conj orelse (v.mk(n, .bool_literal, .{ .bool_literal = .{ .value = true } }) orelse return);
                result = if (result) |r| v.mk(n, .binary_op, .{ .binary_op = .{ .op = .logic_or, .left = r, .right = one } }) orelse return else one;
            }
            n.* = result.?.*;
        }
    };
    var v = V{ .a = a, .members = &members };
    for (program.data.program.body) |st| v.visit(st);
}

pub fn abcRegister(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
    var reg = std.StringHashMap(std.ArrayList(*Node)).init(a);
    const isReg = struct {
        fn f(cls: *std.StringHashMap(*Node), e: *Node) ?[]const u8 {
            if (e.kind != .call or e.data.call.args.len != 1) return null;
            const ce = e.data.call.callee;
            if (ce.kind != .member or !std.mem.eql(u8, ce.data.member.name, "register")) return null;
            if (ce.data.member.target.kind != .identifier) return null;
            const base = ce.data.member.target.data.identifier.name;
            const c = cls.get(base) orelse return null;
            for (c.data.class_def.methods) |m| if (std.mem.eql(u8, m.data.function_def.name, "register")) return null;
            return base;
        }
    }.f;
    // Las llamadas sueltas y los decoradores.
    for (program.data.program.body) |st| {
        if (st.kind == .expr_stmt) if (isReg(&classes, st.data.expr_stmt.expr)) |base| {
            const gop = try reg.getOrPut(base);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            try gop.value_ptr.append(a, st.data.expr_stmt.expr.data.call.args[0]);
            st.kind = .pass_stmt;
            st.data = .{ .pass_stmt = {} };
        };
        if (st.kind == .class_def) {
            var keep = std.ArrayList(*Node).empty;
            for (st.data.class_def.decorators) |d| {
                if (d.kind == .member and std.mem.eql(u8, d.data.member.name, "register") and d.data.member.target.kind == .identifier and
                    classes.contains(d.data.member.target.data.identifier.name))
                {
                    const gop = try reg.getOrPut(d.data.member.target.data.identifier.name);
                    if (!gop.found_existing) gop.value_ptr.* = .empty;
                    const id = try a.create(Node);
                    id.* = .{ .kind = .identifier, .line = d.line, .col = d.col, .file = d.file, .data = .{ .identifier = .{ .name = st.data.class_def.name } } };
                    try gop.value_ptr.append(a, id);
                    continue;
                }
                try keep.append(a, d);
            }
            st.data.class_def.decorators = keep.items;
        }
    }
    if (reg.count() == 0) return;
    // A class registered under `Integral` is also one of its bases'
    // (`Real`, `Complex`, `Number`): each registration goes up the tree.
    {
        var closed = std.StringHashMap(std.ArrayList(*Node)).init(a);
        var rit = reg.iterator();
        while (rit.next()) |e| {
            var stack = std.ArrayList([]const u8).empty;
            try stack.append(a, e.key_ptr.*);
            var guard: usize = 0;
            while (stack.pop()) |cn| : (guard += 1) {
                if (guard > 256) break;
                const gop = try closed.getOrPut(cn);
                if (!gop.found_existing) gop.value_ptr.* = .empty;
                try gop.value_ptr.appendSlice(a, e.value_ptr.items);
                if (classes.get(cn)) |c| for (c.data.class_def.bases) |b| try stack.append(a, b);
            }
        }
        reg = closed;
    }
    const V = struct {
        a: std.mem.Allocator,
        reg: *std.StringHashMap(std.ArrayList(*Node)),
        fn visit(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, visit);
            if (n.kind != .call or n.data.call.callee.kind != .identifier or n.data.call.args.len != 2) return;
            const fname = n.data.call.callee.data.identifier.name;
            if (!std.mem.eql(u8, fname, "isinstance") and !std.mem.eql(u8, fname, "issubclass")) return;
            const cls = n.data.call.args[1];
            const names: []*Node = if (cls.kind == .tuple) cls.data.tuple.elements else @constCast(&[_]*Node{cls});
            var out = std.ArrayList(*Node).empty;
            var grew = false;
            for (names) |x| {
                out.append(v.a, x) catch return;
                if (x.kind == .identifier) if (v.reg.get(x.data.identifier.name)) |extra| {
                    out.appendSlice(v.a, extra.items) catch return;
                    grew = true;
                };
            }
            if (!grew) return;
            const t = v.a.create(Node) catch return;
            t.* = .{ .kind = .tuple, .line = cls.line, .col = cls.col, .file = cls.file, .data = .{ .tuple = .{ .elements = out.items } } };
            n.data.call.args[1] = t;
        }
    };
    var v = V{ .a = a, .reg = &reg };
    for (program.data.program.body) |st| v.visit(st);
}

/// The modules that stand for a C module of CPython (`__zy_c_module__ =
/// True` at their level: `_operator`, `_struct`...), by the prefix of their
/// linked names (`zy__operator__`): their functions are built-in functions
/// (not bound as methods, `builtin_function_or_method`). Set by
/// `methodAliases` for the program being compiled.
pub var c_module_prefixes: []const []const u8 = &.{};
/// The classes of such a module by their flat names, with the name CPython
/// gives a type of a C module (`tp_name`, its module's name and its own:
/// `decimal.Decimal`), which its messages show.
pub var c_type_names: std.StringHashMapUnmanaged([]const u8) = .empty;

/// Whether the linked function `name` is a function of such a module.
pub fn isCModuleFn(name: []const u8) bool {
    for (c_module_prefixes) |p| if (std.mem.startsWith(u8, name, p) and std.mem.indexOfPos(u8, name, p.len, "__") == null) return true;
    return false;
}

/// Whether the linked function `name` is a built-in function (a wrapper
/// of a built-in taken as a value, `__bi_len`, or a function of a module
/// standing for a C module): `builtin_function_or_method`, which a class
/// holding it does not bind to its objects. Mono, codegen and the runtime
/// (`ZyFn.__zy_fn_builtin`) all decide by this.
pub fn isBuiltinFn(name: []const u8) bool {
    return isBuiltinWrapper(name) or isCModuleFn(name);
}
/// The wrapper of a built-in taken as a value (`zy___bi_len`): it stands for
/// a C function, so it keeps no traceback frame of its own (an error in it
/// names the line of its caller, as CPython's do).
pub fn isBuiltinWrapper(name: []const u8) bool {
    return std.mem.startsWith(u8, name, "zy___bi_") or std.mem.startsWith(u8, name, "zy___st_");
}

/// `__copy__ = copy`, `__repr__ = __str__` en el cuerpo de una clase: otro
/// nombre para un método de la misma clase. Se define como un método más
/// (una copia con el otro nombre). Also a function of the module there
/// (`f = h`): a method, bound as Python binds a function; `staticmethod(h)`
/// or a built-in function (of a C module: `concat_path = operator.add`) is
/// a static method.
pub fn methodAliases(a: std.mem.Allocator, program: *Node) !void {
    const marker = "__zy_c_module__";
    var prefixes = std.ArrayList([]const u8).empty;
    var funcs = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| {
        if (st.kind == .function_def) try funcs.put(st.data.function_def.name, st);
        if (st.kind == .assign and st.data.assign.target_node == null and std.mem.endsWith(u8, st.data.assign.target, marker) and
            st.data.assign.target.len > marker.len and std.mem.startsWith(u8, st.data.assign.target, "zy_"))
            try prefixes.append(a, st.data.assign.target[0 .. st.data.assign.target.len - marker.len]);
    }
    c_module_prefixes = prefixes.items;
    c_type_names = .empty;
    for (program.data.program.body) |st| if (st.kind == .class_def) {
        const cd = st.data.class_def;
        for (c_module_prefixes) |p| if (std.mem.startsWith(u8, cd.name, p) and std.mem.indexOfPos(u8, cd.name, p.len, "__") == null) {
            try c_type_names.put(a, cd.name, try std.fmt.allocPrint(a, "{s}.{s}", .{ cd.py_module, cd.name[p.len..] }));
            break;
        };
    };
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = &st.data.class_def;
        var keep = std.ArrayList(*Node).empty;
        var extra = std.ArrayList(*Node).empty;
        for (cd.class_attrs) |ca| {
            if (ca.kind == .assign and ca.data.assign.target_node == null and ca.data.assign.extra_targets.len == 0) {
                var v = ca.data.assign.value;
                // `staticmethod(h)`.
                var static = false;
                if (v.kind == .call and v.data.call.callee.kind == .identifier and std.mem.eql(u8, v.data.call.callee.data.identifier.name, "staticmethod") and
                    v.data.call.args.len == 1 and v.data.call.kwargs.len == 0 and v.data.call.args[0].kind == .identifier)
                {
                    static = true;
                    v = v.data.call.args[0];
                }
                if (v.kind == .identifier) {
                    const src = v.data.identifier.name;
                    var found: ?*Node = null;
                    // (A method whose `def` comes later is not bound yet:
                    // the name is the module's then.)
                    if (!static) for (cd.methods) |m| if (std.mem.eql(u8, m.data.function_def.name, src) and (m.file != ca.file or m.line <= ca.line)) {
                        found = m;
                    };
                    if (found) |m| {
                        const c = try clone.node(a, m);
                        c.data.function_def.name = ca.data.assign.target;
                        try extra.append(a, c);
                        continue;
                    }
                    if (funcs.get(src)) |f| if (f.data.function_def.decorators.len == 0) {
                        const c = try clone.node(a, f);
                        c.data.function_def.name = ca.data.assign.target;
                        c.data.function_def.class_name = cd.name;
                        if (static or isBuiltinFn(src)) {
                            const d = try a.create(Node);
                            d.* = .{ .kind = .identifier, .line = ca.line, .col = ca.col, .file = ca.file, .data = .{ .identifier = .{ .name = "staticmethod" } } };
                            c.data.function_def.decorators = try std.mem.concat(a, *Node, &.{ c.data.function_def.decorators, &.{d} });
                        }
                        try extra.append(a, c);
                        continue;
                    };
                }
            }
            try keep.append(a, ca);
        }
        if (extra.items.len == 0) continue;
        cd.class_attrs = keep.items;
        cd.methods = try std.mem.concat(a, *Node, &.{ cd.methods, extra.items });
    }
}

/// `error = RuntimeError`, `Timer = time.perf_counter`, `Alias = Clase`: un
/// nombre de módulo que se ata una sola vez a una clase (del programa o una
/// excepción del lenguaje) o a una función del runtime es otro nombre para
/// lo mismo. Se sustituye en todas partes (también en `except error:`), que
/// es lo que el resto del compilador sabe usar.
pub fn aliasNames(a: std.mem.Allocator, program: *Node) !void {
    const excnames = @import("../excnames.zig");
    const stdlib = @import("../stdlib/mod.zig");
    var classes = std.StringHashMap(void).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, {});
    // Cuántas veces se ata cada nombre en todo el programa.
    var binds = std.StringHashMap(u32).init(a);
    const C = struct {
        b: *std.StringHashMap(u32),
        fn go(c: *@This(), n: *Node) void {
            const nm: ?[]const u8 = switch (n.kind) {
                .assign => if (n.data.assign.target_node == null) n.data.assign.target else null,
                .aug_assign => if (n.data.aug_assign.target_node == null) n.data.aug_assign.target else null,
                .for_stmt => n.data.for_stmt.var_name,
                .function_def => n.data.function_def.name,
                .class_def => n.data.class_def.name,
                else => null,
            };
            if (nm) |x| {
                const g = c.b.getOrPut(x) catch return;
                g.value_ptr.* = if (g.found_existing) g.value_ptr.* + 1 else 1;
            }
            if (n.kind == .tuple_unpack) for (n.data.tuple_unpack.targets) |t| {
                const g = c.b.getOrPut(t) catch return;
                g.value_ptr.* = if (g.found_existing) g.value_ptr.* + 1 else 1;
            };
            ast.forEachChild(n, c, go);
        }
    };
    var c = C{ .b = &binds };
    for (program.data.program.body) |st| C.go(&c, st);
    var alias = std.StringHashMap([]const u8).init(a);
    for (program.data.program.body) |st| {
        if (st.kind != .assign or st.data.assign.target_node != null or st.data.assign.extra_targets.len != 0) continue;
        const v = st.data.assign.value;
        if (v.kind != .identifier) continue;
        const target = st.data.assign.target;
        if ((binds.get(target) orelse 0) != 1) continue;
        // (Another such name, bound before: what it stands for, `_Sel =
        // selectors.PollSelector` with `PollSelector = PollSelector__zy_d3`.)
        const src = alias.get(v.data.identifier.name) orelse v.data.identifier.name;
        var ok = classes.contains(src) or stdlib.findSymbol(src) != null or isBuiltinTypeName(src);
        if (!ok) for (excnames.builtin_exc) |be| if (std.mem.eql(u8, be.name, src)) {
            ok = true;
        };
        if (!ok) continue;
        try alias.put(target, src);
        st.kind = .pass_stmt;
        st.data = .{ .pass_stmt = {} };
    }
    // `T = TypeVar("T")`: an annotation that uses `T` (`v: T`, `list[T]`)
    // says nothing about the value; each call infers its own type.
    var typevars = std.StringHashMap(void).init(a);
    for (program.data.program.body) |st| {
        if (st.kind != .assign or st.data.assign.target_node != null) continue;
        const v = st.data.assign.value;
        // `Key = Tuple[str, ...]`, `Pos = int | None`: a type alias.
        if (v.kind == .index and v.data.index.target.kind == .identifier) {
            const generics = [_][]const u8{ "Tuple", "List", "Dict", "Set", "FrozenSet", "Optional", "Union", "Callable", "Iterable", "Iterator", "Sequence", "Mapping", "MutableMapping", "Type", "Literal", "Annotated", "tuple", "list", "dict", "set", "frozenset", "type" };
            const tn = v.data.index.target.data.identifier.name;
            for (generics) |g| if (std.mem.eql(u8, tn, g) or (std.mem.endsWith(u8, tn, g) and tn.len > g.len and tn[tn.len - g.len - 1] == '_')) {
                try typevars.put(st.data.assign.target, {});
                // `typing`'s names exist only for annotations: the alias
                // statement itself does nothing at run time.
                if (std.ascii.isUpper(g[0]) and std.mem.eql(u8, tn, g)) {
                    st.kind = .pass_stmt;
                    st.data = .{ .pass_stmt = {} };
                }
            };
            continue;
        }
        if (v.kind != .call) continue;
        const callee = v.data.call.callee;
        const cname: []const u8 = switch (callee.kind) {
            .identifier => callee.data.identifier.name,
            .member => callee.data.member.name,
            else => continue,
        };
        // `type IntList = list[int]` (PEP 695, the parser's call): it only
        // names a type, and types are inferred.
        for ([_][]const u8{ "TypeVar", "ParamSpec", "TypeVarTuple", "__zy_TypeAliasType" }) |k| if (std.mem.endsWith(u8, cname, k)) {
            try typevars.put(st.data.assign.target, {});
        };
    }
    // Annotations are never evaluated (PEP 649): a simple name that names
    // nothing in the program (`pos: Pos` with `Pos` imported only under
    // `if TYPE_CHECKING:`) says nothing about the value.
    const D = struct {
        a: std.mem.Allocator,
        cls: *std.StringHashMap(void),
        b: *std.StringHashMap(u32),
        al: *std.StringHashMap([]const u8),
        tv: *std.StringHashMap(void),
        fn fix(d: *@This(), t: *?[]const u8) void {
            const text = t.* orelse return;
            if (d.tv.count() != 0) {
                var i: usize = 0;
                while (i < text.len) {
                    if (std.ascii.isAlphabetic(text[i]) or text[i] == '_') {
                        var j = i;
                        while (j < text.len and (std.ascii.isAlphanumeric(text[j]) or text[j] == '_')) j += 1;
                        if (d.tv.contains(text[i..j])) {
                            t.* = null;
                            return;
                        }
                        i = j;
                    } else i += 1;
                }
            }
            if (d.al.count() != 0) t.* = replaceAnnotNames(d.a, text, d.al) catch text;
            const tx = std.mem.trim(u8, t.*.?, " ");
            if (tx.len == 0 or !isPlainName(tx)) return;
            if (d.cls.contains(tx) or d.b.contains(tx) or isBuiltinTypeName(tx) or isKnownAnnotName(tx)) return;
            if (stdlib.findSymbol(tx) != null or std.mem.startsWith(u8, tx, "__Zy")) return;
            t.* = null;
        }
        fn go(d: *@This(), n: *Node) void {
            switch (n.kind) {
                .function_def => {
                    for (n.data.function_def.params) |*p| d.fix(&p.type_annot);
                    d.fix(&n.data.function_def.return_annot);
                },
                .assign => d.fix(&n.data.assign.type_annot),
                else => {},
            }
            ast.forEachChild(n, d, go);
        }
    };
    var dv = D{ .a = a, .cls = &classes, .b = &binds, .al = &alias, .tv = &typevars };
    for (program.data.program.body) |st| D.go(&dv, st);
    if (alias.count() == 0) return;
    const V = struct {
        al: *std.StringHashMap([]const u8),
        fn go(v: *@This(), n: *Node) void {
            if (n.kind == .identifier) {
                if (v.al.get(n.data.identifier.name)) |r| n.data.identifier.name = r;
                return;
            }
            if (n.kind == .try_stmt) for (n.data.try_stmt.handlers) |*h| for (h.types) |*t| {
                if (v.al.get(t.*)) |r| t.* = r;
            };
            if (n.kind == .class_def) {
                for (n.data.class_def.bases) |*b| if (v.al.get(b.*)) |r| {
                    b.* = r;
                };
                if (n.data.class_def.base) |b| if (v.al.get(b)) |r| {
                    n.data.class_def.base = r;
                };
            }
            ast.forEachChild(n, v, go);
            // `error is RuntimeError` tras sustituir: la misma clase.
            if (n.kind == .binary_op and (n.data.binary_op.op == .is or n.data.binary_op.op == .is_not)) {
                const l = n.data.binary_op.left;
                const r = n.data.binary_op.right;
                if (l.kind == .identifier and r.kind == .identifier) {
                    var known = false;
                    var it = v.al.valueIterator();
                    while (it.next()) |x| if (std.mem.eql(u8, x.*, l.data.identifier.name)) {
                        known = true;
                    };
                    if (known) {
                        const same = std.mem.eql(u8, l.data.identifier.name, r.data.identifier.name);
                        const is_op = n.data.binary_op.op == .is;
                        n.* = .{ .kind = .bool_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .bool_literal = .{ .value = same == is_op } } };
                    }
                }
            }
        }
    };
    var v = V{ .al = &alias };
    for (program.data.program.body) |st| V.go(&v, st);
}

/// `@functools.cached_property`, y `@functools.cache`/`@lru_cache(...)` sobre
/// un método (con o sin `@property` encima): el resultado se guarda por
/// objeto (y por argumentos) en un dict de la clase, con el objeto en la
/// clave (un `cached_property`, en el `__dict__` del objeto). El método original queda con otro nombre.
pub fn cachedMethods(a: std.mem.Allocator, program: *Node) !void {
    const endsName = struct {
        fn f(d: *Node) ?[]const u8 {
            const callee = if (d.kind == .call) d.data.call.callee else d;
            const nm = switch (callee.kind) {
                .identifier => callee.data.identifier.name,
                .member => callee.data.member.name,
                else => return null,
            };
            if (std.mem.endsWith(u8, nm, "cached_property")) return "cached_property";
            if (std.mem.endsWith(u8, nm, "lru_cache")) return "cache";
            if (std.mem.eql(u8, nm, "cache") or std.mem.endsWith(u8, nm, "__cache")) return "cache";
            if (std.mem.eql(u8, nm, "property")) return "property";
            return null;
        }
    }.f;
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = &st.data.class_def;
        var methods = std.ArrayList(*Node).empty;
        var src = std.ArrayList(u8).empty;
        var changed = false;
        for (cd.methods) |m| {
            const fd = &m.data.function_def;
            var is_cp = false;
            var has_cache = false;
            var has_prop = false;
            var other = false;
            for (fd.decorators) |d| {
                const k = endsName(d) orelse {
                    other = true;
                    continue;
                };
                if (std.mem.eql(u8, k, "cached_property")) is_cp = true;
                if (std.mem.eql(u8, k, "cache")) has_cache = true;
                if (std.mem.eql(u8, k, "property")) has_prop = true;
            }
            if (other or !(is_cp or has_cache) or fd.params.len == 0) {
                try methods.append(a, m);
                continue;
            }
            const prop = is_cp or has_prop;
            const name = fd.name;
            const impl = try std.fmt.allocPrint(a, "__zy_cp_{s}", .{name});
            fd.name = impl;
            fd.decorators = &.{};
            try methods.append(a, m);
            changed = true;
            const self_name = fd.params[0].name;
            // `cached_property`: the value is the object's own, in its
            // `__dict__` (as CPython's: `del obj.name` drops it, `obj.name
            // = v` replaces it), computed the first time it is read.
            if (is_cp and fd.params.len == 1) {
                try src.print(a, "    @property\n    def {s}({s}):\n        return __zy_own_or({s}, \"{s}\", __zy_own_keep({s}, \"{s}\", {s}.{s}()))\n", .{ name, self_name, self_name, name, self_name, name, self_name, impl });
                try src.print(a, "    @{s}.setter\n    def {s}(__zy_o, __zy_v):\n        __zy_dictsetattr(__zy_o, \"{s}\", __zy_v)\n", .{ name, name, name });
                try src.print(a, "    @{s}.deleter\n    def {s}(__zy_o):\n        __zy_dictdelattr(__zy_o, \"{s}\")\n", .{ name, name, name });
                continue;
            }
            try src.print(a, "    __zy_cpc_{s} = {{}}\n", .{name});
            if (prop) try src.appendSlice(a, "    @property\n");
            try src.print(a, "    def {s}({s}", .{ name, self_name });
            for (fd.params[1..]) |p| try src.print(a, ", {s}", .{p.name});
            // (The object itself in the key, as CPython's: it lives as long
            // as its entry, so no other object takes its address and finds
            // its results.)
            try src.print(a, "):\n        __zy_k = ({s}", .{self_name});
            for (fd.params[1..]) |p| try src.print(a, ", {s}", .{p.name});
            try src.print(a, ",)\n        if __zy_k in {s}.__zy_cpc_{s}:\n            return {s}.__zy_cpc_{s}[__zy_k]\n", .{ cd.name, name, cd.name, name });
            try src.print(a, "        __zy_v = {s}.{s}(", .{ self_name, impl });
            for (fd.params[1..], 0..) |p, i| try src.print(a, "{s}{s}", .{ if (i > 0) ", " else "", p.name });
            try src.print(a, ")\n        {s}.__zy_cpc_{s}[__zy_k] = __zy_v\n        return __zy_v\n", .{ cd.name, name });
        }
        if (!changed) continue;
        var full = std.ArrayList(u8).empty;
        try full.print(a, "class {s}:\n", .{cd.name});
        try full.appendSlice(a, src.items);
        var lex = lexer.Lexer.init(a, full.items);
        const toks = try lex.tokenize();
        var p = parser.Parser.init(a, toks);
        const prog = try p.parseProgram();
        for (prog.data.program.body) |h| if (h.kind == .class_def) {
            for (h.data.class_def.methods) |m| {
                m.data.function_def.class_name = cd.name;
                setLine(m, st.line);
                try methods.append(a, m);
            }
            for (h.data.class_def.class_attrs) |ca| {
                setLine(ca, st.line);
                cd.class_attrs = try std.mem.concat(a, *Node, &.{ cd.class_attrs, &.{ca} });
            }
        };
        cd.methods = methods.items;
    }
}

fn setLine(n: *Node, line: usize) void {
    n.line = line;
    ast.forEachChild(n, line, struct {
        fn f(l: usize, x: *Node) void {
            setLine(x, l);
        }
    }.f);
}

/// `super().__format__(spec)` in a class whose bases never define it: the
/// method is `object.__format__`, which gives `str(self)` for an empty spec
/// and a TypeError for any other.
///
///     __zy_object_format(str(self), spec, "C")
pub fn objectSuper(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
    const R = struct {
        a: std.mem.Allocator,
        cls: []const u8,
        self_name: []const u8,
        used: bool = false,
        fn go(r: *@This(), n: *Node) void {
            ast.forEachChild(n, r, go);
            if (n.kind != .call or n.data.call.callee.kind != .member) return;
            const mem = n.data.call.callee.data.member;
            if (!std.mem.eql(u8, mem.name, "__format__") or n.data.call.args.len != 1) return;
            const t = mem.target;
            if (t.kind != .call or t.data.call.callee.kind != .identifier or
                !std.mem.eql(u8, t.data.call.callee.data.identifier.name, "super")) return;
            const id = struct {
                fn mk(al: std.mem.Allocator, at: *Node, name: []const u8) !*Node {
                    const x = try al.create(Node);
                    x.* = .{ .kind = .identifier, .line = at.line, .col = at.col, .file = at.file, .data = .{ .identifier = .{ .name = name } } };
                    return x;
                }
            };
            const str_args = r.a.alloc(*Node, 1) catch return;
            str_args[0] = id.mk(r.a, n, r.self_name) catch return;
            const str_call = r.a.create(Node) catch return;
            str_call.* = .{ .kind = .call, .line = n.line, .col = n.col, .file = n.file, .data = .{ .call = .{ .callee = id.mk(r.a, n, "str") catch return, .args = str_args } } };
            const lit = r.a.create(Node) catch return;
            lit.* = .{ .kind = .string_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .string_literal = .{ .value = r.cls } } };
            const args = r.a.alloc(*Node, 3) catch return;
            args[0] = str_call;
            args[1] = n.data.call.args[0];
            args[2] = lit;
            n.data.call = .{ .callee = id.mk(r.a, n, "__zy_object_format") catch return, .args = args };
            r.used = true;
        }
    };
    var used = false;
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = st.data.class_def;
        // Only when no base of the program's own defines `__format__`, and
        // every base is one of the program's classes or `object`.
        var ok = true;
        var stack = std.ArrayList([]const u8).empty;
        for (cd.bases) |b| try stack.append(a, b);
        while (stack.pop()) |bn| {
            if (std.mem.eql(u8, bn, "object")) continue;
            const bc = classes.get(bn) orelse {
                ok = false;
                break;
            };
            for (bc.data.class_def.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, "__format__")) {
                ok = false;
            };
            for (bc.data.class_def.bases) |b| try stack.append(a, b);
        }
        if (!ok) continue;
        for (cd.methods) |m| {
            if (m.kind != .function_def or m.data.function_def.params.len == 0) continue;
            var r = R{ .a = a, .cls = cd.name, .self_name = m.data.function_def.params[0].name };
            for (m.data.function_def.body) |b| r.go(b);
            if (r.used) used = true;
        }
    }
    if (!used) return;
    const src =
        \\def __zy_object_format(s, spec, cname):
        \\    if spec:
        \\        raise TypeError("unsupported format string passed to " + cname + ".__format__")
        \\    return s
        \\
    ;
    var lex = lexer.Lexer.init(a, src);
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const extra = try p.parseProgram();
    program.data.program.body = try std.mem.concat(a, *Node, &.{ extra.data.program.body, program.data.program.body });
}

/// Python's iterator over an object with `__getitem__` and no `__iter__`
/// (the sequence protocol: `obj[0]`, `obj[1]`... until IndexError), what
/// `iter(obj)` gives. Added when a class of the program may need it.
pub fn seqIterHelper(a: std.mem.Allocator, program: *Node) !void {
    var needed = false;
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        var getitem = false;
        var iter = false;
        for (st.data.class_def.methods) |m| if (m.kind == .function_def) {
            if (std.mem.eql(u8, m.data.function_def.name, "__getitem__")) getitem = true;
            if (std.mem.eql(u8, m.data.function_def.name, "__iter__")) iter = true;
        };
        if (getitem and !iter) needed = true;
    }
    if (!needed) return;
    const src =
        \\class _ZySeqIter:
        \\    def __init__(self, seq):
        \\        self.seq = seq
        \\        self.i = 0
        \\    def __iter__(self):
        \\        return self
        \\    def __next__(self):
        \\        try:
        \\            v = self.seq[self.i]
        \\        except IndexError:
        \\            raise StopIteration
        \\        self.i += 1
        \\        return v
        \\
    ;
    var lex = lexer.Lexer.init(a, src);
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const extra = try p.parseProgram();
    program.data.program.body = try std.mem.concat(a, *Node, &.{ extra.data.program.body, program.data.program.body });
}

/// `C.__doc__ = v` at module level: the class's `__doc__` is a variable of
/// the class (Python's class always has one), holding its docstring (or
/// None) until the assignment runs. (Any other name the class does not
/// declare goes into its namespace when the store runs: mono
/// `class_ns_names`.)
pub fn classAttrAssigns(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
    if (classes.count() == 0) return;
    for (program.data.program.body) |st| {
        if (st.kind != .assign) continue;
        const tn = st.data.assign.target_node orelse continue;
        if (tn.kind != .member or tn.data.member.target.kind != .identifier) continue;
        if (!std.mem.eql(u8, tn.data.member.name, "__doc__")) continue;
        const cnode = classes.get(tn.data.member.target.data.identifier.name) orelse continue;
        const cd = &cnode.data.class_def;
        var known = false;
        for (cd.class_attrs) |ca| if (ca.kind == .assign and ca.data.assign.target_node == null and !ca.data.assign.bare_annot and std.mem.eql(u8, ca.data.assign.target, "__doc__")) {
            known = true;
        };
        if (known) continue;
        const init = try a.create(Node);
        init.* = if (classDoc(cd.*)) |d|
            .{ .kind = .string_literal, .line = st.line, .col = st.col, .file = st.file, .data = .{ .string_literal = .{ .value = d } } }
        else
            .{ .kind = .none_literal, .line = st.line, .col = st.col, .file = st.file, .data = .{ .none_literal = {} } };
        const decl = try a.create(Node);
        decl.* = .{ .kind = .assign, .line = st.line, .col = st.col, .file = st.file, .data = .{ .assign = .{ .target = "__doc__", .value = init } } };
        cd.class_attrs = try std.mem.concat(a, *Node, &.{ cd.class_attrs, &.{decl} });
    }
}

/// `IPv4Network._constants = _IPv4Constants` (a class held by a class, set
/// at module level) read as `self._constants._private_networks`: each read
/// `x.attr.member` becomes `x.__zy_ca_attr_member()`, a method each class
/// that holds one defines (`return _IPv4Constants._private_networks`), so
/// inheritance picks the class of the object, as Python does.
pub fn classValuedAttrs(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
    if (classes.count() == 0) return;
    const Held = struct { cls: []const u8, attr: []const u8, target: []const u8 };
    var held = std.ArrayList(Held).empty;
    var attrs = std.StringHashMap(void).init(a);
    var body = std.ArrayList(*Node).empty;
    for (program.data.program.body) |st| {
        if (st.kind == .assign) if (st.data.assign.target_node) |tn| {
            const v = st.data.assign.value;
            if (tn.kind == .member and tn.data.member.target.kind == .identifier and
                classes.contains(tn.data.member.target.data.identifier.name) and
                v.kind == .identifier and classes.contains(v.data.identifier.name))
            {
                try held.append(a, .{ .cls = tn.data.member.target.data.identifier.name, .attr = tn.data.member.name, .target = v.data.identifier.name });
                try attrs.put(tn.data.member.name, {});
                continue;
            }
        };
        try body.append(a, st);
    }
    if (held.items.len == 0) return;
    // The reads, rewritten; the members each attribute is read for.
    const R = struct {
        a: std.mem.Allocator,
        attrs: *std.StringHashMap(void),
        uses: std.StringHashMap(std.StringHashMap(void)),
        fn visit(r: *@This(), n: *Node) void {
            ast.forEachChild(n, r, visit);
            if (n.kind != .member) return;
            const inner = n.data.member.target;
            if (inner.kind != .member or !r.attrs.contains(inner.data.member.name)) return;
            const attr = inner.data.member.name;
            const member = n.data.member.name;
            const gop = r.uses.getOrPut(attr) catch return;
            if (!gop.found_existing) gop.value_ptr.* = std.StringHashMap(void).init(r.a);
            gop.value_ptr.put(member, {}) catch return;
            const mname = std.fmt.allocPrint(r.a, "__zy_ca_{s}_{s}", .{ attr, member }) catch return;
            const callee = r.a.create(Node) catch return;
            callee.* = .{ .kind = .member, .line = n.line, .col = n.col, .file = n.file, .data = .{ .member = .{ .target = inner.data.member.target, .name = mname } } };
            n.kind = .call;
            n.data = .{ .call = .{ .callee = callee, .args = &.{} } };
        }
    };
    var r = R{ .a = a, .attrs = &attrs, .uses = std.StringHashMap(std.StringHashMap(void)).init(a) };
    for (body.items) |st| r.visit(st);
    for (held.items) |h| {
        const members = r.uses.get(h.attr) orelse continue;
        const cnode = classes.get(h.cls).?;
        var src = std.ArrayList(u8).empty;
        var it = members.keyIterator();
        while (it.next()) |m| {
            // A member the held class does not have: Python's AttributeError
            // when it is read.
            if (classHasAttr(&classes, h.target, m.*, 0)) {
                try src.print(a, "def __zy_ca_{s}_{s}(self):\n    return {s}.{s}\n", .{ h.attr, m.*, h.target, m.* });
            } else try src.print(a, "def __zy_ca_{s}_{s}(self):\n    raise AttributeError(\"type object '{s}' has no attribute '{s}'\")\n", .{ h.attr, m.*, h.target, m.* });
        }
        var lex = lexer.Lexer.init(a, src.items);
        const toks = try lex.tokenize();
        var p = parser.Parser.init(a, toks);
        const prog = try p.parseProgram();
        for (prog.data.program.body) |f| {
            f.data.function_def.class_name = h.cls;
            const P = struct {
                at: *Node,
                fn go(pp: *@This(), m: *Node) void {
                    m.line = pp.at.line;
                    m.col = pp.at.col;
                    m.file = pp.at.file;
                    ast.forEachChild(m, pp, go);
                }
            };
            var pp = P{ .at = cnode };
            pp.go(f);
        }
        cnode.data.class_def.methods = try std.mem.concat(a, *Node, &.{ cnode.data.class_def.methods, prog.data.program.body });
    }
    program.data.program.body = try body.toOwnedSlice(a);
}

/// Does the class `name` (or a base) define `attr` in its body?
fn classHasAttr(classes: *std.StringHashMap(*Node), name: []const u8, attr: []const u8, depth: usize) bool {
    if (depth > 64) return false;
    // (The held class not of the program: read it. A base not of the
    // program, `object`: nothing more.)
    const c = classes.get(name) orelse return depth == 0;
    const cd = c.data.class_def;
    for (cd.class_attrs) |ca| if (ca.kind == .assign and ca.data.assign.target_node == null and std.mem.eql(u8, ca.data.assign.target, attr)) return true;
    for (cd.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, attr)) return true;
    for (cd.bases) |b| if (classHasAttr(classes, b, attr, depth + 1)) return true;
    return false;
}

/// `o.__class__ = D`: `o` becomes a `D` with the attributes it had.
pub fn classReassigns(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
    if (classes.count() == 0) return;
    const R = struct {
        a: std.mem.Allocator,
        classes: *std.StringHashMap(*Node),
        n: usize = 0,
        fn fields(r: *@This(), name: []const u8, out: *std.StringArrayHashMapUnmanaged(void)) void {
            const c = r.classes.get(name) orelse return;
            for (c.data.class_def.fields) |f| out.put(r.a, f, {}) catch {};
            for (c.data.class_def.bases) |b| r.fields(b, out);
        }
        fn visit(r: *@This(), n: *Node) void {
            ast.forEachChild(n, r, visit);
            r.rewrite(n) catch {};
        }
        fn rewrite(r: *@This(), n: *Node) !void {
            if (n.kind != .assign) return;
            const tn = n.data.assign.target_node orelse return;
            if (tn.kind != .member or !std.mem.eql(u8, tn.data.member.name, "__class__") or tn.data.member.target.kind != .identifier) return;
            const v = n.data.assign.value;
            if (v.kind != .identifier or !r.classes.contains(v.data.identifier.name)) return;
            const o = tn.data.member.target.data.identifier.name;
            const d = v.data.identifier.name;
            var fs: std.StringArrayHashMapUnmanaged(void) = .empty;
            r.fields(d, &fs);
            var src = std.ArrayList(u8).empty;
            const t = try std.fmt.allocPrint(r.a, "__zy_rc{d}", .{r.n});
            r.n += 1;
            try src.print(r.a, "if True:\n    {s} = object.__new__({s})\n", .{ t, d });
            for (fs.keys()) |f| try src.print(r.a, "    if hasattr({s}, \"{s}\"):\n        {s}.{s} = {s}.{s}\n", .{ o, f, t, f, o, f });
            try src.print(r.a, "    {s} = {s}\n", .{ o, t });
            var lex = lexer.Lexer.init(r.a, src.items);
            const toks = try lex.tokenize();
            var p = parser.Parser.init(r.a, toks);
            const prog = try p.parseProgram();
            const blk = prog.data.program.body[0];
            const P = struct {
                at: *Node,
                fn go(pp: *@This(), m: *Node) void {
                    m.line = pp.at.line;
                    m.col = pp.at.col;
                    m.file = pp.at.file;
                    ast.forEachChild(m, pp, go);
                }
            };
            var pp = P{ .at = n };
            pp.go(blk);
            n.* = blk.*;
        }
    };
    var r = R{ .a = a, .classes = &classes };
    for (program.data.program.body) |st| R.visit(&r, st);
    // At module level the block is module code (the name takes a new version).
    if (r.n > 0) try @import("loops_and_scopes.zig").flattenConstIfs(a, program);
}

/// `C.m = f` / `setattr(C, "m", lambda self: ...)` at module level, with `f`
/// a function of the module taking the instance first: a method of `C`.
pub fn classMethodAssigns(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(*Node).init(a);
    var funcs = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| switch (st.kind) {
        .class_def => try classes.put(st.data.class_def.name, st),
        .function_def => try funcs.put(st.data.function_def.name, st),
        else => {},
    };
    if (classes.count() == 0) return;
    var body = std.ArrayList(*Node).empty;
    for (program.data.program.body) |st| {
        var cls: ?*Node = null;
        var mname: []const u8 = "";
        var value: ?*Node = null;
        if (st.kind == .assign and st.data.assign.target_node != null and st.data.assign.target_node.?.kind == .member) {
            const m = st.data.assign.target_node.?.data.member;
            if (m.target.kind == .identifier) cls = classes.get(m.target.data.identifier.name);
            mname = m.name;
            value = st.data.assign.value;
        } else if (st.kind == .expr_stmt and st.data.expr_stmt.expr.kind == .call) {
            const c = st.data.expr_stmt.expr.data.call;
            if (c.callee.kind == .identifier and std.mem.eql(u8, c.callee.data.identifier.name, "setattr") and c.args.len == 3 and
                c.args[0].kind == .identifier and c.args[1].kind == .string_literal)
            {
                cls = classes.get(c.args[0].data.identifier.name);
                mname = c.args[1].data.string_literal.value;
                value = c.args[2];
            }
        }
        const cn = cls orelse {
            try body.append(a, st);
            continue;
        };
        const v = value.?;
        var method: ?*Node = null;
        if (v.kind == .identifier) {
            if (funcs.get(v.data.identifier.name)) |f| if (f.data.function_def.params.len > 0 and f.data.function_def.decorators.len == 0) {
                method = try clone.node(a, f);
            };
        } else if (v.kind == .lambda_expr and v.data.lambda_expr.params.len > 0) {
            const ret = try a.create(Node);
            ret.* = .{ .kind = .return_stmt, .data = .{ .return_stmt = .{ .value = v.data.lambda_expr.body } }, .line = v.line, .col = v.col, .file = v.file };
            const fb = try a.alloc(*Node, 1);
            fb[0] = ret;
            method = try a.create(Node);
            method.?.* = .{ .kind = .function_def, .data = .{ .function_def = .{ .name = mname, .params = v.data.lambda_expr.params, .body = fb } }, .line = v.line, .col = v.col, .file = v.file };
        }
        const m = method orelse {
            try body.append(a, st);
            continue;
        };
        m.data.function_def.name = mname;
        m.data.function_def.class_name = cn.data.class_def.name;
        // The instance parameter is `self` for the method machinery.
        const p0 = m.data.function_def.params[0].name;
        if (!std.mem.eql(u8, p0, "self")) {
            const ps = try a.dupe(ast.Param, m.data.function_def.params);
            ps[0].name = "self";
            m.data.function_def.params = ps;
            const Rn = struct {
                from: []const u8,
                fn walk(r: @This(), n: *Node) void {
                    if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, r.from)) n.data.identifier.name = "self";
                    if (n.kind == .function_def or n.kind == .lambda_expr) return;
                    ast.forEachChild(n, r, walk);
                }
            };
            for (m.data.function_def.body) |b| Rn.walk(.{ .from = p0 }, b);
        }
        const cd = &cn.data.class_def;
        var ms = std.ArrayList(*Node).empty;
        for (cd.methods) |old| if (!(old.kind == .function_def and std.mem.eql(u8, old.data.function_def.name, mname))) try ms.append(a, old);
        try ms.append(a, m);
        cd.methods = try ms.toOwnedSlice(a);
    }
    program.data.program.body = try body.toOwnedSlice(a);
}

/// `C.__subclasses__()`: the list of the classes of the program built on `C`.
/// `C.__dict__` / `vars(C)`: a dict with the names of the class namespace
/// (methods map to None).
pub fn classIntrospection(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
    if (classes.count() == 0) return;
    const R = struct {
        a: std.mem.Allocator,
        classes: *std.StringHashMap(*Node),
        program: *Node,
        fn classOf(r: *@This(), e: *Node) ?*Node {
            if (e.kind != .identifier) return null;
            return r.classes.get(e.data.identifier.name);
        }
        fn parseExpr(r: *@This(), text: []const u8, at: *Node) !void {
            const src = try std.fmt.allocPrint(r.a, "__zy_x = {s}\n", .{text});
            var lex = lexer.Lexer.init(r.a, src);
            const toks = try lex.tokenize();
            var p = parser.Parser.init(r.a, toks);
            const prog = try p.parseProgram();
            const v = prog.data.program.body[0].data.assign.value;
            const P = struct {
                at: *Node,
                fn go(pp: *@This(), m: *Node) void {
                    m.line = pp.at.line;
                    m.col = pp.at.col;
                    m.file = pp.at.file;
                    ast.forEachChild(m, pp, go);
                }
            };
            var pp = P{ .at = at };
            pp.go(v);
            const line = at.line;
            const col = at.col;
            const file = at.file;
            at.* = v.*;
            at.line = line;
            at.col = col;
            at.file = file;
        }
        fn visit(r: *@This(), n: *Node) void {
            ast.forEachChild(n, r, visit);
            r.rewrite(n) catch {};
        }
        fn rewrite(r: *@This(), n: *Node) !void {
            // (`C.__dict__` and `vars(C)`: the generator's, `emitClassDict`.)
            if (n.kind != .call or n.data.call.kwargs.len != 0) return;
            const c = n.data.call;
            if (c.callee.kind == .member and std.mem.eql(u8, c.callee.data.member.name, "__subclasses__") and c.args.len == 0) {
                const base = r.classOf(c.callee.data.member.target) orelse return;
                var out = std.ArrayList(u8).empty;
                try out.append(r.a, '[');
                var first = true;
                for (r.program.data.program.body) |st| if (st.kind == .class_def) {
                    for (st.data.class_def.bases) |b| if (std.mem.eql(u8, b, base.data.class_def.name)) {
                        if (!first) try out.appendSlice(r.a, ", ");
                        first = false;
                        try out.appendSlice(r.a, st.data.class_def.name);
                        break;
                    };
                };
                try out.append(r.a, ']');
                if (first) return;
                try r.parseExpr(out.items, n);
            }
        }
    };
    var r = R{ .a = a, .classes = &classes, .program = program };
    for (program.data.program.body) |st| R.visit(&r, st);
}

/// `x = property(getx, setx, delx, doc)` in a class body: the methods of a
/// `@property` named `x` that call those functions (a lambda becomes a method).
pub fn classPropertyCalls(a: std.mem.Allocator, program: *Node) !void {
    // `p = property(...)` at module level, then `v = p` in a class body.
    var props = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| {
        if (st.kind == .assign and st.data.assign.target_node == null and st.data.assign.value.kind == .call and
            st.data.assign.value.data.call.callee.kind == .identifier and
            std.mem.eql(u8, st.data.assign.value.data.call.callee.data.identifier.name, "property"))
            try props.put(st.data.assign.target, st);
    }
    if (props.count() > 0) {
        var refs = std.StringHashMap(usize).init(a);
        const Cnt = struct {
            fn walk(r: *std.StringHashMap(usize), n: *Node) void {
                if (n.kind == .identifier) if (r.getPtr(n.data.identifier.name)) |c| {
                    c.* += 1;
                };
                ast.forEachChild(n, r, walk);
            }
        };
        var it = props.keyIterator();
        while (it.next()) |k| try refs.put(k.*, 0);
        for (program.data.program.body) |st| Cnt.walk(&refs, st);
        var moved = std.StringHashMap(usize).init(a);
        for (program.data.program.body) |st| if (st.kind == .class_def) for (st.data.class_def.class_attrs) |ca| {
            if (ca.kind != .assign or ca.data.assign.target_node != null or ca.data.assign.value.kind != .identifier) continue;
            const src = props.get(ca.data.assign.value.data.identifier.name) orelse continue;
            ca.data.assign.value = try clone.node(a, src.data.assign.value);
            const e = try moved.getOrPut(src.data.assign.target);
            e.value_ptr.* = if (e.found_existing) e.value_ptr.* + 1 else 1;
        };
        // Only used there: the module-level statement goes.
        var body = std.ArrayList(*Node).empty;
        for (program.data.program.body) |st| {
            if (st.kind == .assign and st.data.assign.target_node == null and props.contains(st.data.assign.target)) {
                const name = st.data.assign.target;
                if ((moved.get(name) orelse 0) > 0 and moved.get(name).? == refs.get(name).?) continue;
            }
            try body.append(a, st);
        }
        program.data.program.body = try body.toOwnedSlice(a);
    }
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = &st.data.class_def;
        var keep = std.ArrayList(*Node).empty;
        var extra = std.ArrayList(*Node).empty;
        for (cd.class_attrs) |ca| {
            const ok = ca.kind == .assign and ca.data.assign.target_node == null and ca.data.assign.value.kind == .call and
                ca.data.assign.value.data.call.callee.kind == .identifier and
                std.mem.eql(u8, ca.data.assign.value.data.call.callee.data.identifier.name, "property");
            if (!ok) {
                try keep.append(a, ca);
                continue;
            }
            const pname = ca.data.assign.target;
            const c = ca.data.assign.value.data.call;
            // fget, fset, fdel: the name of a method of the class.
            var fns = [3]?[]const u8{ null, null, null };
            var bad = false;
            for (0..3) |i| {
                var arg: ?*Node = if (i < c.args.len) c.args[i] else null;
                const kwn = [_][]const u8{ "fget", "fset", "fdel" };
                for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, kwn[i])) {
                    arg = kw.value;
                };
                const x = arg orelse continue;
                if (x.kind == .none_literal) continue;
                if (x.kind == .identifier) {
                    fns[i] = x.data.identifier.name;
                } else if (x.kind == .lambda_expr) {
                    const nm = try std.fmt.allocPrint(a, "__zy_prop{d}_{s}", .{ i, pname });
                    const ret = try a.create(Node);
                    ret.* = .{ .kind = if (i == 0) .return_stmt else .expr_stmt, .data = undefined, .line = x.line, .col = x.col, .file = x.file };
                    if (i == 0) ret.data = .{ .return_stmt = .{ .value = x.data.lambda_expr.body } } else ret.data = .{ .expr_stmt = .{ .expr = x.data.lambda_expr.body } };
                    const body = try a.alloc(*Node, 1);
                    body[0] = ret;
                    const f = try a.create(Node);
                    f.* = .{ .kind = .function_def, .data = .{ .function_def = .{ .name = nm, .params = x.data.lambda_expr.params, .body = body, .class_name = cd.name } }, .line = x.line, .col = x.col, .file = x.file };
                    try extra.append(a, f);
                    fns[i] = nm;
                } else bad = true;
            }
            if (bad or fns[0] == null) {
                try keep.append(a, ca);
                continue;
            }
            var src = std.ArrayList(u8).empty;
            try src.print(a, "@property\ndef {s}(self):\n    return self.{s}()\n", .{ pname, fns[0].? });
            if (fns[1]) |f| try src.print(a, "@{s}.setter\ndef {s}(self, value):\n    self.{s}(value)\n", .{ pname, pname, f });
            if (fns[2]) |f| try src.print(a, "@{s}.deleter\ndef {s}(self):\n    self.{s}()\n", .{ pname, pname, f });
            var lex = lexer.Lexer.init(a, src.items);
            const toks = try lex.tokenize();
            var p = parser.Parser.init(a, toks);
            const prog = try p.parseProgram();
            for (prog.data.program.body) |f| {
                f.data.function_def.class_name = cd.name;
                const P = struct {
                    at: *Node,
                    fn go(pp: *@This(), m: *Node) void {
                        m.line = pp.at.line;
                        m.col = pp.at.col;
                        m.file = pp.at.file;
                        ast.forEachChild(m, pp, go);
                    }
                };
                var pp = P{ .at = ca };
                pp.go(f);
                try extra.append(a, f);
            }
        }
        if (extra.items.len == 0) continue;
        cd.class_attrs = try keep.toOwnedSlice(a);
        cd.methods = try std.mem.concat(a, *Node, &.{ cd.methods, extra.items });
    }
}

/// `__reduce__ = _IPAddressBase.__reduce__` in a class body: the same
/// function under this class, so a copy of that method.
pub fn classMethodAliases(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = &st.data.class_def;
        var kept = std.ArrayList(*Node).empty;
        var added = std.ArrayList(*Node).empty;
        for (cd.class_attrs) |ca| {
            const v = if (ca.kind == .assign and ca.data.assign.target_node == null) ca.data.assign.value else null;
            const src_m: ?*Node = blk: {
                const vv = v orelse break :blk null;
                if (vv.kind != .member or vv.data.member.target.kind != .identifier) break :blk null;
                const oc = classes.get(vv.data.member.target.data.identifier.name) orelse break :blk null;
                for (oc.data.class_def.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, vv.data.member.name)) break :blk m;
                break :blk null;
            };
            if (src_m) |m| {
                const copy = try clone.node(a, m);
                copy.data.function_def.name = ca.data.assign.target;
                copy.data.function_def.class_name = cd.name;
                try added.append(a, copy);
            } else try kept.append(a, ca);
        }
        if (added.items.len == 0) continue;
        cd.class_attrs = try kept.toOwnedSlice(a);
        cd.methods = try std.mem.concat(a, *Node, &.{ cd.methods, added.items });
    }
}

/// `self.hosts = self.__iter__` / `self.hosts = lambda: iter((addr,))` in a
/// method: the instance's own `hosts` replaces the method. Each object keeps
/// which one it has (`self.__zy_ov_hosts`, 0 for the method itself, and the
/// values a lambda captured), and `hosts` becomes a method that calls the
/// replacement the object chose:
///
///     def hosts(self):
///         if self.__zy_ov_hosts == 1:
///             yield from self.__iter__()
///         elif self.__zy_ov_hosts == 2:
///             yield from iter((self.__zy_ovc_hosts_2_addr,))
///         else:
///             yield from super().hosts()
pub fn instanceMethodOverrides(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        try overridesIn(a, &classes, st);
    }
}

fn findMethodIn(classes: *std.StringHashMap(*Node), cls: []const u8, name: []const u8) ?*Node {
    return findMethodDepth(classes, cls, name, 0);
}

/// Depth-first over the bases in order (Python's MRO for the usual
/// hierarchies).
fn findMethodDepth(classes: *std.StringHashMap(*Node), cls: []const u8, name: []const u8, depth: usize) ?*Node {
    if (depth > 32) return null;
    const c = classes.get(cls) orelse return null;
    for (c.data.class_def.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, name)) return m;
    for (c.data.class_def.bases) |b| if (findMethodDepth(classes, b, name, depth + 1)) |m| return m;
    return null;
}

fn overridesIn(a: std.mem.Allocator, classes: *std.StringHashMap(*Node), cnode: *Node) !void {
    const cd = &cnode.data.class_def;
    const Ov = struct { stmt: *Node, value: *Node, method: *Node };
    var found = std.ArrayList(Ov).empty;
    const F = struct {
        a: std.mem.Allocator,
        classes: *std.StringHashMap(*Node),
        cls: []const u8,
        method: *Node,
        out: *std.ArrayList(Ov),
        fn visit(f: *@This(), n: *Node) void {
            if (n.kind == .function_def or n.kind == .lambda_expr or n.kind == .class_def) return;
            ast.forEachChild(n, f, visit);
            if (n.kind != .assign) return;
            const tn = n.data.assign.target_node orelse return;
            if (tn.kind != .member or tn.data.member.target.kind != .identifier or
                !std.mem.eql(u8, tn.data.member.target.data.identifier.name, "self")) return;
            if (findMethodIn(f.classes, f.cls, tn.data.member.name) == null) return;
            const v = n.data.assign.value;
            const bound = v.kind == .member and v.data.member.target.kind == .identifier and
                std.mem.eql(u8, v.data.member.target.data.identifier.name, "self") and
                findMethodIn(f.classes, f.cls, v.data.member.name) != null;
            if (!bound and v.kind != .lambda_expr) return;
            f.out.append(f.a, .{ .stmt = n, .value = v, .method = f.method }) catch {};
        }
    };
    for (cd.methods) |m| {
        if (m.kind != .function_def) continue;
        var f = F{ .a = a, .classes = classes, .cls = cd.name, .method = m, .out = &found };
        for (m.data.function_def.body) |b| f.visit(b);
    }
    if (found.items.len == 0) return;
    // `__init__` declares the flags; without one, nothing to do.
    var init_m: ?*Node = null;
    for (cd.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, "__init__")) {
        init_m = m;
    };
    const init_node = init_m orelse return;
    var names = std.StringHashMap(std.ArrayList(Ov)).init(a);
    for (found.items) |o| {
        const nm = o.stmt.data.assign.target_node.?.data.member.name;
        const gop = try names.getOrPut(nm);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        try gop.value_ptr.append(a, o);
    }
    var it = names.iterator();
    var init_prefix = std.ArrayList(*Node).empty;
    var new_methods = std.ArrayList(*Node).empty;
    while (it.next()) |e| {
        const mname = e.key_ptr.*;
        const ovs = e.value_ptr.items;
        const orig = findMethodIn(classes, cd.name, mname).?;
        const ofd = orig.data.function_def;
        const own = std.mem.eql(u8, ofd.class_name orelse "", cd.name) or blk: {
            for (cd.methods) |m| if (m == orig) break :blk true;
            break :blk false;
        };
        const flag = try std.fmt.allocPrint(a, "__zy_ov_{s}", .{mname});
        // The method's own parameters (after `self`), forwarded.
        var plist = std.ArrayList(u8).empty;
        var alist = std.ArrayList(u8).empty;
        for (ofd.params[1..]) |p| {
            try plist.print(a, ", {s}", .{p.name});
            try alist.print(a, "{s}{s}", .{ if (alist.items.len > 0) ", " else "", p.name });
        }
        const gen = ofd.is_generator;
        const kw = if (gen) "yield from" else "return";
        var src = std.ArrayList(u8).empty;
        try src.print(a, "def {s}(self{s}):\n", .{ mname, plist.items });
        for (ovs, 0..) |_, k| {
            try src.print(a, "    {s} self.{s} == {d}:\n        {s} __zy_ovexpr_{d}\n", .{ if (k == 0) "if" else "elif", flag, k + 1, kw, k + 1 });
        }
        const fallback = try std.fmt.allocPrint(a, "self.__zy_orig_{s}({s})", .{ mname, alist.items });
        try src.print(a, "    else:\n        {s} {s}\n", .{ kw, fallback });
        if (gen) try src.appendSlice(a, "    return\n");
        try src.print(a, "def __zy_init_flags(self):\n    self.{s} = 0\n", .{flag});
        var lex = lexer.Lexer.init(a, src.items);
        const toks = try lex.tokenize();
        var ps = parser.Parser.init(a, toks);
        const prog = try ps.parseProgram();
        const disp = prog.data.program.body[0];
        const flag_init = prog.data.program.body[1].data.function_def.body[0];
        try init_prefix.append(a, flag_init);
        // Each replacement: its expression, and the flag set where it was assigned.
        for (ovs, 0..) |o, k| {
            const v = o.value;
            var expr: *Node = undefined;
            var sets = std.ArrayList(*Node).empty;
            if (v.kind == .member) {
                const call_src = try std.fmt.allocPrint(a, "self.{s}({s})\n", .{ v.data.member.name, alist.items });
                var lx = lexer.Lexer.init(a, call_src);
                var pp = parser.Parser.init(a, try lx.tokenize());
                expr = (try pp.parseProgram()).data.program.body[0].data.expr_stmt.expr;
            } else {
                // A lambda: its parameters are the method's, and the names it
                // takes from the method around it are kept on the object.
                const lam = v.data.lambda_expr;
                const body = try clone.node(a, lam.body);
                var locals = std.StringHashMap(void).init(a);
                const L = struct {
                    locals: *std.StringHashMap(void),
                    fn go(l: *@This(), n: *Node) void {
                        if (n.kind == .assign and n.data.assign.target_node == null) l.locals.put(n.data.assign.target, {}) catch {};
                        if (n.kind == .tuple_unpack) for (n.data.tuple_unpack.targets) |t| l.locals.put(t, {}) catch {};
                        if (n.kind == .for_stmt) l.locals.put(n.data.for_stmt.var_name, {}) catch {};
                        if (n.kind == .function_def or n.kind == .lambda_expr) return;
                        ast.forEachChild(n, l, go);
                    }
                };
                var l = L{ .locals = &locals };
                for (o.method.data.function_def.body) |b| l.go(b);
                for (o.method.data.function_def.params) |p| if (!std.mem.eql(u8, p.name, "self")) try locals.put(p.name, {});
                for (lam.params) |p| _ = locals.remove(p.name);
                const Rn = struct {
                    a: std.mem.Allocator,
                    locals: *std.StringHashMap(void),
                    prefix: []const u8,
                    seen: *std.StringHashMap(void),
                    lam_params: []ast.Param,
                    m_params: []ast.Param,
                    fn go(r: *@This(), n: *Node) void {
                        ast.forEachChild(n, r, go);
                        if (n.kind != .identifier) return;
                        const nm = n.data.identifier.name;
                        for (r.lam_params, 0..) |p, i| if (std.mem.eql(u8, p.name, nm)) {
                            if (i + 1 < r.m_params.len) n.data.identifier.name = r.m_params[i + 1].name;
                            return;
                        };
                        if (!r.locals.contains(nm)) return;
                        r.seen.put(nm, {}) catch {};
                        const field = std.fmt.allocPrint(r.a, "{s}{s}", .{ r.prefix, nm }) catch return;
                        const selfn = r.a.create(Node) catch return;
                        selfn.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = "self" } } };
                        n.kind = .member;
                        n.data = .{ .member = .{ .target = selfn, .name = field } };
                    }
                };
                var seen = std.StringHashMap(void).init(a);
                const prefix = try std.fmt.allocPrint(a, "__zy_ovc_{s}_{d}_", .{ mname, k + 1 });
                var rn = Rn{ .a = a, .locals = &locals, .prefix = prefix, .seen = &seen, .lam_params = lam.params, .m_params = ofd.params };
                rn.go(body);
                expr = body;
                var sit = seen.keyIterator();
                while (sit.next()) |cap| {
                    const s2 = try std.fmt.allocPrint(a, "self.{s}{s} = {s}\n", .{ prefix, cap.*, cap.* });
                    var lx = lexer.Lexer.init(a, s2);
                    var pp = parser.Parser.init(a, try lx.tokenize());
                    try sets.append(a, (try pp.parseProgram()).data.program.body[0]);
                }
            }
            // The placeholder in the dispatcher.
            const Ph = struct {
                name: []const u8,
                expr: *Node,
                fn go(p: *@This(), n: *Node) void {
                    if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, p.name)) {
                        n.* = p.expr.*;
                        return;
                    }
                    ast.forEachChild(n, p, go);
                }
            };
            var ph = Ph{ .name = try std.fmt.allocPrint(a, "__zy_ovexpr_{d}", .{k + 1}), .expr = expr };
            ph.go(disp);
            // `self.hosts = ...` becomes the captures and the flag.
            const fs = try std.fmt.allocPrint(a, "self.{s} = {d}\n", .{ flag, k + 1 });
            var lx = lexer.Lexer.init(a, fs);
            var pp = parser.Parser.init(a, try lx.tokenize());
            const set_flag = (try pp.parseProgram()).data.program.body[0];
            try sets.append(a, set_flag);
            // Replace the statement: an `if True:` block holding the new ones.
            const tl = try a.create(Node);
            tl.* = .{ .kind = .bool_literal, .line = o.stmt.line, .col = o.stmt.col, .file = o.stmt.file, .data = .{ .bool_literal = .{ .value = true } } };
            const blk_stmts = try sets.toOwnedSlice(a);
            o.stmt.* = .{ .kind = .if_stmt, .line = o.stmt.line, .col = o.stmt.col, .file = o.stmt.file, .data = .{ .if_stmt = .{ .cond = tl, .then_body = blk_stmts, .else_body = null } } };
        }
        disp.data.function_def.class_name = cd.name;
        // The dispatcher takes the method's parameters as declared.
        const dps = try a.alloc(ast.Param, ofd.params.len);
        for (ofd.params, 0..) |p, i| {
            dps[i] = p;
            if (p.default) |dv| dps[i].default = try clone.node(a, dv);
        }
        disp.data.function_def.params = dps;
        if (own) {
            // The class's own method stays, under another name.
            orig.data.function_def.name = try std.fmt.allocPrint(a, "__zy_orig_{s}", .{mname});
        } else {
            // The inherited one, copied here under that name (no `super()`,
            // which a generator method cannot use).
            const copy = try clone.node(a, orig);
            copy.data.function_def.name = try std.fmt.allocPrint(a, "__zy_orig_{s}", .{mname});
            copy.data.function_def.class_name = cd.name;
            try new_methods.append(a, copy);
        }
        try new_methods.append(a, disp);
    }
    // Positions: the whole class, for messages.
    const P = struct {
        at: *Node,
        fn go(pp: *@This(), m: *Node) void {
            if (m.line == 0) {
                m.line = pp.at.line;
                m.col = pp.at.col;
                m.file = pp.at.file;
            }
            ast.forEachChild(m, pp, go);
        }
    };
    var pos = P{ .at = cnode };
    for (new_methods.items) |m| pos.go(m);
    for (init_prefix.items) |m| pos.go(m);
    const ifd = &init_node.data.function_def;
    ifd.body = try std.mem.concat(a, *Node, &.{ init_prefix.items, ifd.body });
    cd.methods = try std.mem.concat(a, *Node, &.{ cd.methods, new_methods.items });
}

/// A builtin type that a module-level name can alias (`Pos = int`).
fn isBuiltinTypeName(n: []const u8) bool {
    const names = [_][]const u8{ "int", "str", "float", "bool", "bytes", "bytearray", "list", "dict", "set", "frozenset", "tuple", "object", "complex" };
    for (names) |x| if (std.mem.eql(u8, x, n)) return true;
    return false;
}

/// Names an annotation may use that are not classes of the program.
fn isKnownAnnotName(n: []const u8) bool {
    const names = [_][]const u8{
        "None",     "Any",        "List",      "Dict",     "Set",      "Tuple",     "Optional", "Union",
        "Callable", "Iterable",   "Iterator",  "Sequence", "Mapping",  "Generator", "Type",     "Self",
        "ptr",      "string",     "range",     "slice",    "array",    "ndarray",   "Int",      "UInt",
        "f32",      "f64",        "TypeVar",   "Literal",  "Final",    "ClassVar",  "NoReturn", "Never",
    };
    for (names) |x| if (std.mem.eql(u8, x, n)) return true;
    // `i32`, `u8`, `i128`: machine integers.
    if (n.len >= 2 and (n[0] == 'i' or n[0] == 'u')) {
        for (n[1..]) |ch| if (!std.ascii.isDigit(ch)) return false;
        return true;
    }
    return false;
}

fn isPlainName(t: []const u8) bool {
    if (t.len == 0 or !(std.ascii.isAlphabetic(t[0]) or t[0] == '_')) return false;
    for (t) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '_')) return false;
    return true;
}

/// The annotation text with each aliased name (a whole word) replaced.
fn replaceAnnotNames(a: std.mem.Allocator, text: []const u8, al: *std.StringHashMap([]const u8)) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    var i: usize = 0;
    while (i < text.len) {
        const ch = text[i];
        if (std.ascii.isAlphabetic(ch) or ch == '_') {
            var j = i;
            while (j < text.len and (std.ascii.isAlphanumeric(text[j]) or text[j] == '_' or text[j] == '.')) j += 1;
            const word = text[i..j];
            try out.appendSlice(a, al.get(word) orelse word);
            i = j;
            continue;
        }
        try out.append(a, ch);
        i += 1;
    }
    return out.toOwnedSlice(a);
}

/// `def __exit__(self, *excinfo)`: `with` always passes the three values, so
/// the method takes them by name and `excinfo` is their tuple.
pub fn exitVarargs(a: std.mem.Allocator, program: *Node) !void {
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        for (st.data.class_def.methods) |m| {
            if (m.kind != .function_def) continue;
            const fd = &m.data.function_def;
            if (!std.mem.eql(u8, fd.name, "__exit__") and !std.mem.eql(u8, fd.name, "__aexit__")) continue;
            if (fd.params.len != 2 or !fd.params[1].is_vararg) continue;
            const vname = fd.params[1].name;
            const ps = try a.alloc(ast.Param, 4);
            ps[0] = fd.params[0];
            const names = [_][]const u8{ "__zy_et", "__zy_ev", "__zy_tb" };
            const els = try a.alloc(*Node, 3);
            for (names, 0..) |nm, i| {
                ps[i + 1] = .{ .name = nm };
                const id = try a.create(Node);
                id.* = .{ .kind = .identifier, .line = m.line, .col = m.col, .file = m.file, .data = .{ .identifier = .{ .name = nm } } };
                els[i] = id;
            }
            fd.params = ps;
            const tup = try a.create(Node);
            tup.* = .{ .kind = .tuple, .line = m.line, .col = m.col, .file = m.file, .data = .{ .tuple = .{ .elements = els } } };
            const asn = try a.create(Node);
            asn.* = .{ .kind = .assign, .line = m.line, .col = m.col, .file = m.file, .data = .{ .assign = .{ .target = vname, .value = tup } } };
            const nb = try a.alloc(*Node, fd.body.len + 1);
            nb[0] = asn;
            @memcpy(nb[1..], fd.body);
            fd.body = nb;
        }
    }
}

/// `C.mro()` on a class of the program (that does not define `mro`):
/// `list(C.__mro__)`.
pub fn mroCalls(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
    if (classes.count() == 0) return;
    const V = struct {
        a: std.mem.Allocator,
        cls: *std.StringHashMap(*Node),
        fn go(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, go);
            // `type(obj).__mro__` / `__bases__`: `obj.__class__.__mro__`.
            if (n.kind == .member and (std.mem.eql(u8, n.data.member.name, "__mro__") or std.mem.eql(u8, n.data.member.name, "__bases__"))) {
                const t = n.data.member.target;
                if (t.kind == .call and t.data.call.callee.kind == .identifier and std.mem.eql(u8, t.data.call.callee.data.identifier.name, "type") and
                    t.data.call.args.len == 1 and t.data.call.kwargs.len == 0 and t.data.call.args[0].kind == .identifier)
                {
                    const cl = v.a.create(Node) catch return;
                    cl.* = .{ .kind = .member, .line = t.line, .col = t.col, .file = t.file, .data = .{ .member = .{ .target = t.data.call.args[0], .name = "__class__" } } };
                    n.data.member.target = cl;
                }
                return;
            }
            if (n.kind != .call) return;
            const c = n.data.call;
            if (c.args.len != 0 or c.kwargs.len != 0 or c.callee.kind != .member) return;
            const m = c.callee.data.member;
            if (!std.mem.eql(u8, m.name, "mro") or m.target.kind != .identifier) return;
            const cn = v.cls.get(m.target.data.identifier.name) orelse return;
            for (cn.data.class_def.methods) |fm| if (fm.kind == .function_def and std.mem.eql(u8, fm.data.function_def.name, "mro")) return;
            c.callee.data.member.name = "__mro__";
            const args = v.a.alloc(*Node, 1) catch return;
            args[0] = c.callee;
            const id = v.a.create(Node) catch return;
            id.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = "list" } } };
            n.data.call = .{ .callee = id, .args = args };
        }
    };
    var v = V{ .a = a, .cls = &classes };
    for (program.data.program.body) |st| V.go(&v, st);
}

/// A method hidden by an instance attribute of the same name
/// (`self._readline = f.readline` ... `del self._readline`, as `fileinput`
/// does): the attribute lives in a field `__zy_sh_<name>` that starts as
/// None, `self.m(...)` calls it when it is set and the method otherwise,
/// and `del self.m` empties it again.
pub fn shadowedMethods(a: std.mem.Allocator, program: *Node) !void {
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = &st.data.class_def;
        var init: ?*Node = null;
        for (cd.methods) |m| if (std.mem.eql(u8, m.data.function_def.name, "__init__")) {
            init = m;
        };
        const init_fn = init orelse continue;
        if (init_fn.data.function_def.params.len == 0) continue;
        // An assignment to a property (or to a slot) is not a shadow: only
        // plain methods, in classes without `__slots__`.
        if (cd.slots != null) continue;
        var names = std.StringHashMap(void).init(a);
        for (cd.methods) |m| if (m.data.function_def.decorators.len == 0) try names.put(m.data.function_def.name, {});
        for (cd.methods) |m| if (m.data.function_def.decorators.len > 0) {
            _ = names.remove(m.data.function_def.name);
        };
        const FindT = struct {
            names: *std.StringHashMap(void),
            self_name: []const u8,
            found: std.StringHashMap(void),
            fn isSelfMember(f: *@This(), n: *Node) ?[]const u8 {
                if (n.kind != .member) return null;
                const t = n.data.member.target;
                if (t.kind != .identifier or !std.mem.eql(u8, t.data.identifier.name, f.self_name)) return null;
                if (!f.names.contains(n.data.member.name)) return null;
                return n.data.member.name;
            }
            fn visit(f: *@This(), n: *Node) void {
                if (n.kind == .function_def or n.kind == .class_def or n.kind == .lambda_expr) return;
                if (n.kind == .assign) if (n.data.assign.target_node) |tn| if (f.isSelfMember(tn)) |nm| {
                    // `self.m = id`: an override that only skips work (the
                    // method's result is not used), so the method stays.
                    const v = n.data.assign.value;
                    if (v.kind == .identifier and std.mem.eql(u8, v.data.identifier.name, "id")) {
                        n.* = .{ .kind = .pass_stmt, .line = n.line, .col = n.col, .file = n.file, .data = .{ .pass_stmt = {} } };
                        return;
                    }
                    f.found.put(nm, {}) catch {};
                };
                ast.forEachChild(n, f, visit);
            }
        };
        var find = FindT{ .names = &names, .self_name = "", .found = std.StringHashMap(void).init(a) };
        for (cd.methods) |m| {
            const fd = m.data.function_def;
            if (fd.params.len == 0) continue;
            find.self_name = fd.params[0].name;
            for (fd.body) |s| find.visit(s);
        }
        if (find.found.count() == 0) continue;
        const Rw = struct {
            a: std.mem.Allocator,
            found: *std.StringHashMap(void),
            self_name: []const u8,
            fn selfShadow(r: *@This(), n: *Node) ?[]const u8 {
                if (n.kind != .member) return null;
                const t = n.data.member.target;
                if (t.kind != .identifier or !std.mem.eql(u8, t.data.identifier.name, r.self_name)) return null;
                if (!r.found.contains(n.data.member.name)) return null;
                return n.data.member.name;
            }
            fn field(r: *@This(), like: *Node, nm: []const u8) !*Node {
                const m = try clone.node(r.a, like);
                m.data.member.name = try std.fmt.allocPrint(r.a, "__zy_sh_{s}", .{nm});
                return m;
            }
            fn visit(r: *@This(), n: *Node) void {
                r.go(n) catch {};
            }
            fn go(r: *@This(), n: *Node) !void {
                if (n.kind == .function_def or n.kind == .class_def or n.kind == .lambda_expr) return;
                switch (n.kind) {
                    .assign => if (n.data.assign.target_node) |tn| if (r.selfShadow(tn)) |nm| {
                        n.data.assign.target_node = try r.field(tn, nm);
                    },
                    .del_stmt => if (r.selfShadow(n.data.del_stmt.target)) |nm| {
                        const none = try r.a.create(Node);
                        none.* = .{ .kind = .none_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .none_literal = {} } };
                        const tgt = try r.field(n.data.del_stmt.target, nm);
                        n.kind = .assign;
                        n.data = .{ .assign = .{ .target = "", .value = none, .target_node = tgt } };
                        return;
                    },
                    .call => if (r.selfShadow(n.data.call.callee)) |nm| {
                        for (n.data.call.args) |x| try r.go(x);
                        const method_call = try clone.node(r.a, n);
                        const attr_call = try clone.node(r.a, n);
                        attr_call.data.call.callee = try r.field(n.data.call.callee, nm);
                        const none = try r.a.create(Node);
                        none.* = .{ .kind = .none_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .none_literal = {} } };
                        const cond = try r.a.create(Node);
                        cond.* = .{ .kind = .binary_op, .line = n.line, .col = n.col, .file = n.file, .data = .{ .binary_op = .{ .op = .is, .left = try r.field(n.data.call.callee, nm), .right = none } } };
                        n.kind = .if_expr;
                        n.data = .{ .if_expr = .{ .cond = cond, .then_val = method_call, .else_val = attr_call } };
                        return;
                    },
                    else => {},
                }
                ast.forEachChild(n, r, visit);
            }
        };
        for (cd.methods) |m| {
            const fd = &m.data.function_def;
            if (fd.params.len == 0) continue;
            var r = Rw{ .a = a, .found = &find.found, .self_name = fd.params[0].name };
            for (fd.body) |s| try r.go(s);
        }
        // `self.__zy_sh_<name> = None` first thing in `__init__`.
        const ifd = &init_fn.data.function_def;
        var pre = std.ArrayList(*Node).empty;
        var it = find.found.keyIterator();
        while (it.next()) |k| {
            const sn = try a.create(Node);
            sn.* = .{ .kind = .identifier, .line = init_fn.line, .col = init_fn.col, .file = init_fn.file, .data = .{ .identifier = .{ .name = ifd.params[0].name } } };
            const mem = try a.create(Node);
            mem.* = .{ .kind = .member, .line = init_fn.line, .col = init_fn.col, .file = init_fn.file, .data = .{ .member = .{ .target = sn, .name = try std.fmt.allocPrint(a, "__zy_sh_{s}", .{k.*}) } } };
            const none = try a.create(Node);
            none.* = .{ .kind = .none_literal, .line = init_fn.line, .col = init_fn.col, .file = init_fn.file, .data = .{ .none_literal = {} } };
            const asg = try a.create(Node);
            asg.* = .{ .kind = .assign, .line = init_fn.line, .col = init_fn.col, .file = init_fn.file, .data = .{ .assign = .{ .target = "", .value = none, .target_node = mem } } };
            try pre.append(a, asg);
        }
        ifd.body = try std.mem.concat(a, *Node, &.{ pre.items, ifd.body });
    }
}

/// `ValueError.__init__(self, msg)` in a method of a class derived from a
/// built-in exception: the same as `super().__init__(msg)`.
pub fn builtinExcInitCalls(a: std.mem.Allocator, program: *Node) !void {
    const excnames = @import("../excnames.zig");
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = st.data.class_def;
        for (cd.methods) |m| {
            const fd = m.data.function_def;
            if (fd.params.len == 0) continue;
            const Rw = struct {
                a: std.mem.Allocator,
                self_name: []const u8,
                bases: []const []const u8,
                fn visit(r: *@This(), n: *Node) void {
                    r.go(n) catch {};
                }
                fn go(r: *@This(), n: *Node) !void {
                    if (n.kind == .function_def or n.kind == .class_def or n.kind == .lambda_expr) return;
                    ast.forEachChild(n, r, visit);
                    if (n.kind != .call) return;
                    const c = &n.data.call;
                    if (c.callee.kind != .member or !std.mem.eql(u8, c.callee.data.member.name, "__init__")) return;
                    const t = c.callee.data.member.target;
                    if (t.kind != .identifier) return;
                    const bn = t.data.identifier.name;
                    if (excnames.macroOf(bn) == null) return;
                    var is_base = false;
                    for (r.bases) |b| if (std.mem.eql(u8, b, bn)) {
                        is_base = true;
                    };
                    if (!is_base) return;
                    if (c.args.len == 0 or c.args[0].kind != .identifier or !std.mem.eql(u8, c.args[0].data.identifier.name, r.self_name)) return;
                    const sup = try r.a.create(Node);
                    sup.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = "super" } } };
                    const sc = try r.a.create(Node);
                    sc.* = .{ .kind = .call, .line = n.line, .col = n.col, .file = n.file, .data = .{ .call = .{ .callee = sup, .args = &.{} } } };
                    c.callee.data.member.target = sc;
                    c.args = c.args[1..];
                }
            };
            var r = Rw{ .a = a, .self_name = fd.params[0].name, .bases = cd.bases };
            for (fd.body) |s| try r.go(s);
        }
    }
}

/// `class Q(dict)` with an `__init__` of its own that need not call
/// `super().__init__()`: the container exists anyway, as in Python, so
/// `self.data` starts empty before that `__init__` runs.
pub fn builtinBaseData(a: std.mem.Allocator, program: *Node) !void {
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = st.data.class_def;
        const bb = cd.builtin_base orelse continue;
        // A tuple's value is set by `__new__`; `__init__` cannot change it.
        if (std.mem.eql(u8, bb, "tuple")) continue;
        // So is a str's or an int's: with a `__new__` of its own, what it
        // gives; else `str.__new__(cls, *args)` with the call's arguments,
        // the value of the first (`__init__`'s first parameter).
        const immutable = std.mem.eql(u8, bb, "str") or std.mem.eql(u8, bb, "int");
        const own_new = for (cd.methods) |m| {
            if (std.mem.eql(u8, m.data.function_def.name, "__new__")) break true;
        } else false;
        if (immutable and own_new) continue;
        for (cd.methods) |m| {
            const fd = &m.data.function_def;
            if (!std.mem.eql(u8, fd.name, "__init__") or fd.params.len == 0) continue;
            const first: ?[]const u8 = if (fd.params.len > 1 and !fd.params[1].is_vararg and !fd.params[1].is_kwarg and !fd.params[1].kw_only) fd.params[1].name else null;
            const src = if (std.mem.eql(u8, bb, "dict")) "{}" else if (std.mem.eql(u8, bb, "list")) "[]" else if (std.mem.eql(u8, bb, "set")) "set()" else if (immutable and first != null)
                try std.fmt.allocPrint(a, "{s}({s})", .{ bb, first.? })
            else if (std.mem.eql(u8, bb, "int")) "0" else "\"\"";
            const text = try std.fmt.allocPrint(a, "{s}.data: {s} = {s}\n", .{ fd.params[0].name, bb, src });
            var lex = lexer.Lexer.init(a, text);
            const toks = try lex.tokenize();
            var p = parser.Parser.init(a, toks);
            const prog = try p.parseProgram();
            for (prog.data.program.body) |s| setLine(s, m.line);
            fd.body = try std.mem.concat(a, *Node, &.{ prog.data.program.body, fd.body });
        }
    }
}

/// A class used as a value (`Parser(_class=HTTPMessage)`, `registry =
/// {"sq": Sq}`) can be called later through a value of no fixed type. Each
/// such class gets a factory with the parameters of its `__init__` taken from
/// a positional tuple and a keyword dict,
///
///     def __zy_ctor_C(__zy_a, __zy_kw):
///         p = __zy_a[0] if len(__zy_a) > 0 else (__zy_kw["p"] if "p" in __zy_kw else <default>)
///         return C(p)
///
/// which the runtime calls by the class's name (`__zy_class_call`).
/// The aliases of classes a module's code binds (`alias = C`, above), each
/// with the classes bound to it: where the walk reads one as a value, they
/// are values (the monomorphizer's `walkIdentifierExpr`), and where it reads
/// the module's object, which holds them.
pub var class_aliases: std.StringHashMapUnmanaged(std.ArrayListUnmanaged([]const u8)) = .empty;
/// The classes `class_aliases` names.
pub var aliased_classes: std.StringHashMapUnmanaged(void) = .empty;

pub fn classValueFactories(a: std.mem.Allocator, program: *Node) !void {
    class_aliases = .empty;
    aliased_classes = .empty;
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
    if (classes.count() == 0) return;
    // A class of the program is used as a value wherever its name is read,
    // in any expression (`C = A if c else B`, `[A, B]`, `f(A)`, `x or A`),
    // except where it is named without its value: called by its name (it
    // builds its object as written), `A.x`, `A[int]`, the classes
    // `isinstance`/`except` test, `del`, and `super`/`type`/`print`/`repr`/
    // `str` of it. Bases and annotations are names, not expressions.
    const Collect = struct {
        classes: *std.StringHashMap(*Node),
        used: std.StringHashMap(void),
        specs: std.AutoHashMap(*Node, void),
        a: std.mem.Allocator,
        // Inside a `def`, `lambda` or `class` (not the module's code).
        depth: u32 = 0,
        fn value(c: *@This(), n: *Node) void {
            if (n.kind == .identifier) {
                if (c.classes.contains(n.data.identifier.name)) {
                    c.used.put(n.data.identifier.name, {}) catch {};
                    // (The monomorphizer makes its constructor where code it
                    // walks reads it so: `Monomorphizer.class_values`.)
                    n.class_value = true;
                }
                return;
            }
            if (c.specs.contains(n)) return c.classSpec(n);
            visit(c, n);
        }
        /// `n`'s parts, a name of a class among them read without its value.
        fn named(c: *@This(), n: *Node) void {
            if (n.kind != .identifier) value(c, n);
        }
        fn visit(c: *@This(), n: *Node) void {
            switch (n.kind) {
                .call => {
                    const cl = n.data.call;
                    const fname: []const u8 = if (cl.callee.kind == .identifier) cl.callee.data.identifier.name else "";
                    // The class of an object (`type(x)`, `x.__class__`):
                    // which one, only the types tell (the monomorphizer).
                    if (std.mem.eql(u8, fname, "type") and cl.args.len == 1 and cl.kwargs.len == 0) n.class_value = true;
                    // The class of an object called (`type(self)(v)`): a
                    // class value too, built through its constructor.
                    named(c, cl.callee);
                    if ((std.mem.eql(u8, fname, "isinstance") or std.mem.eql(u8, fname, "issubclass")) and cl.args.len == 2) {
                        value(c, cl.args[0]);
                        c.classSpec(cl.args[1]);
                        for (cl.kwargs) |kw| value(c, kw.value);
                        return;
                    }
                    const by_name = std.mem.eql(u8, fname, "super") or std.mem.eql(u8, fname, "type") or std.mem.eql(u8, fname, "print") or
                        std.mem.eql(u8, fname, "repr") or std.mem.eql(u8, fname, "str");
                    for (cl.args) |x| if (by_name) named(c, x) else value(c, x);
                    for (cl.kwargs) |kw| if (by_name) named(c, kw.value) else value(c, kw.value);
                    if (cl.star_args) |x| value(c, x);
                    if (cl.star_kwargs) |x| value(c, x);
                },
                .member => {
                    if (std.mem.eql(u8, n.data.member.name, "__class__")) n.class_value = true;
                    named(c, n.data.member.target);
                },
                .index => {
                    named(c, n.data.index.target);
                    value(c, n.data.index.index);
                },
                .del_stmt => named(c, n.data.del_stmt.target),
                // `alias = C` in a module's code (`attrgetter = _operator.
                // attrgetter` of a star import, a class rebound): the alias
                // names the class; the class is a value where the alias is
                // read as one (`class_aliases`), code the walk may never
                // reach (the class's own `__init__`).
                .assign => {
                    const as = n.data.assign;
                    const tname: ?[]const u8 = if (as.target_node) |tn| (if (tn.kind == .identifier) tn.data.identifier.name else null) else as.target;
                    if (c.depth == 0 and tname != null and as.extra_targets.len == 0 and as.value.kind == .identifier and
                        c.classes.contains(as.value.data.identifier.name) and !c.classes.contains(tname.?))
                    {
                        aliased_classes.put(c.a, as.value.data.identifier.name, {}) catch {};
                        const g = class_aliases.getOrPut(c.a, tname.?) catch return;
                        if (!g.found_existing) g.value_ptr.* = .empty;
                        g.value_ptr.append(c.a, as.value.data.identifier.name) catch {};
                        return;
                    }
                    ast.forEachChild(n, c, value);
                },
                .function_def, .class_def, .lambda_expr => {
                    c.depth += 1;
                    defer c.depth -= 1;
                    ast.forEachChild(n, c, value);
                },
                .try_stmt => {
                    for (n.data.try_stmt.handlers) |h| for (h.type_nodes) |tn| if (tn) |x| c.specs.put(x, {}) catch {};
                    ast.forEachChild(n, c, value);
                },
                else => ast.forEachChild(n, c, value),
            }
        }
        /// The classes `isinstance(x, (A, B))` or `except (A, B)` tests:
        /// names of classes, not values.
        fn classSpec(c: *@This(), n: *Node) void {
            switch (n.kind) {
                .identifier => {},
                .tuple => for (n.data.tuple.elements) |e| c.classSpec(e),
                else => visit(c, n),
            }
        }
    };
    var col = Collect{ .classes = &classes, .used = std.StringHashMap(void).init(a), .specs = std.AutoHashMap(*Node, void).init(a), .a = a };
    for (program.data.program.body) |st| Collect.visit(&col, st);
    // The reads of an alias as a value (not called by it): marked, as a
    // class's name read so is.
    if (class_aliases.count() > 0) {
        const Mark = struct {
            fn go(_: void, n: *Node) void {
                switch (n.kind) {
                    .identifier => if (class_aliases.contains(n.data.identifier.name)) {
                        n.class_value = true;
                    },
                    .call => {
                        const cl = n.data.call;
                        if (cl.callee.kind != .identifier) go({}, cl.callee);
                        for (cl.args) |x| go({}, x);
                        for (cl.kwargs) |kw| go({}, kw.value);
                        if (cl.star_args) |x| go({}, x);
                        if (cl.star_kwargs) |x| go({}, x);
                    },
                    else => ast.forEachChild(n, {}, go),
                }
            }
        };
        for (program.data.program.body) |st| Mark.go({}, st);
    }
    if (col.used.count() == 0) return;
    var defs = std.ArrayList(*Node).empty;
    var it = col.used.keyIterator();
    while (it.next()) |kp| try defs.appendSlice(a, try classFactory(a, &classes, kp.*));
    program.data.program.body = try std.mem.concat(a, *Node, &.{ program.data.program.body, defs.items });
}

/// The factory `__zy_ctor_<cn>` of a class used as a value (above): its
/// `def` nodes, to add to the program. Also called by the monomorphizer for a
/// class whose objects' class is taken as a value (`partial(type(self), n)`),
/// which only the types tell.
pub fn classFactory(a: std.mem.Allocator, classes: *const std.StringHashMap(*Node), cn: []const u8) ![]*Node {
    if (!classes.contains(cn)) return &.{};
    var defs = std.ArrayList(*Node).empty;
    // The `__init__` that runs: the class's own or the first base's.
    var init: ?*Node = null;
    var init_cls: []const u8 = cn;
    var cur: ?[]const u8 = cn;
    var guard: usize = 0;
    while (cur) |c| : (guard += 1) {
        if (guard > 32) break;
        const cls = classes.get(c) orelse break;
        for (cls.data.class_def.methods) |m| if (std.mem.eql(u8, m.data.function_def.name, "__init__")) {
            init = m;
            init_cls = c;
        };
        if (init != null) break;
        cur = cls.data.class_def.base;
    }
    // A class with `__new__` (`zy__new` after `newMethods`, its own or the
    // copy of a base's): built by its maker (`zy__make_C`), which runs
    // `__new__` and then `__init__`, with `__new__`'s parameters.
    var callee: []const u8 = cn;
    if (classes.get(cn)) |cls| for (cls.data.class_def.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, "zy__new")) {
        init = m;
        init_cls = cn;
        callee = try std.fmt.allocPrint(a, "zy__make_{s}", .{cn});
    };
    var src = std.ArrayList(u8).empty;
    try src.print(a, "def __zy_ctor_{s}(__zy_a, __zy_kw):\n", .{cn});
    var defaults = std.ArrayList(*Node).empty;
    var star = false;
    const ps: []const ast.Param = if (init) |m| (if (m.data.function_def.params.len > 0) m.data.function_def.params[1..] else &.{}) else &.{};
    for (ps) |p| if (p.is_vararg or p.is_kwarg) {
        star = true;
    };
    // No `__init__` of the program's (a built-in base's, an exception's
    // `*args`): the arguments as they come.
    if (init == null) star = true;
    if (star) {
        try src.print(a, "    return {s}(*__zy_a, **__zy_kw)\n", .{callee});
    } else {
        // The arguments as Python binds them to `__init__`: too many
        // positionals, a keyword it does not take or that a positional
        // already gave, a required one missing are its TypeError, in its
        // words (`P.__init__() got an unexpected keyword argument 'z'`).
        try factoryArgChecks(a, &src, ast.displayName(init_cls), ps);
        var call_args = std.ArrayList(u8).empty;
        for (ps, 0..) |p, i| {
            var fallback: []const u8 = undefined;
            if (p.default) |d| {
                fallback = try std.fmt.allocPrint(a, "__zy_dflt_{d}", .{defaults.items.len});
                try defaults.append(a, d);
            } else fallback = try std.fmt.allocPrint(a, "__zy_kw[\"{s}\"]", .{p.name});
            const kwpart = try std.fmt.allocPrint(a, "(__zy_kw[\"{s}\"] if \"{s}\" in __zy_kw else {s})", .{ p.name, p.name, fallback });
            if (p.kw_only) {
                try src.print(a, "    __zy_p{d} = {s}\n", .{ i, kwpart });
                try call_args.print(a, "{s}{s}=__zy_p{d}", .{ if (call_args.items.len > 0) ", " else "", p.name, i });
            } else {
                try src.print(a, "    __zy_p{d} = __zy_a[{d}] if len(__zy_a) > {d} else {s}\n", .{ i, i, i, kwpart });
                try call_args.print(a, "{s}__zy_p{d}", .{ if (call_args.items.len > 0) ", " else "", i });
            }
        }
        try src.print(a, "    return {s}({s})\n", .{ callee, call_args.items });
    }
    var lex = lexer.Lexer.init(a, src.items);
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const prog = try p.parseProgram();
    for (prog.data.program.body) |fd| {
        if (classes.get(cn)) |cnode| setLine(fd, cnode.line);
        // The defaults, as written in `__init__`.
        const R = struct {
            defaults: []const *Node,
            a: std.mem.Allocator,
            fn go(r: *const @This(), n: *Node) void {
                if (n.kind == .identifier and std.mem.startsWith(u8, n.data.identifier.name, "__zy_dflt_")) {
                    const k = std.fmt.parseInt(usize, n.data.identifier.name["__zy_dflt_".len..], 10) catch return;
                    if (k < r.defaults.len) {
                        const c = clone.node(r.a, r.defaults[k]) catch return;
                        n.* = c.*;
                        return;
                    }
                }
                ast.forEachChild(n, r, go);
            }
        };
        const r = R{ .defaults = defaults.items, .a = a };
        R.go(&r, fd);
        try defs.append(a, fd);
    }
    return defs.items;
}

/// The checks of `__zy_ctor_<cn>` (Python source, into `src`) that bind its
/// arguments `__zy_a`/`__zy_kw` to `__init__`'s parameters `ps` (no `self`,
/// no `*args`/`**kw`) as Python does: its TypeErrors, in CPython's words
/// (`cls` names the class whose `__init__` it is).
fn factoryArgChecks(a: std.mem.Allocator, src: *std.ArrayList(u8), cls: []const u8, ps: []const ast.Param) !void {
    var pos = std.ArrayList(u8).empty; // "x", "y", (a list's items)
    var req = std.ArrayList(u8).empty; // required positionals
    var kwo = std.ArrayList(u8).empty; // keyword-only
    var kwo_req = std.ArrayList(u8).empty;
    var all = std.ArrayList(u8).empty;
    var npos: usize = 0;
    var nreq: usize = 0;
    for (ps) |p| {
        try all.print(a, "\"{s}\", ", .{p.name});
        if (p.kw_only) {
            try kwo.print(a, "\"{s}\", ", .{p.name});
            if (p.default == null) try kwo_req.print(a, "\"{s}\", ", .{p.name});
            continue;
        }
        npos += 1;
        try pos.print(a, "\"{s}\", ", .{p.name});
        if (p.default == null) {
            nreq += 1;
            try req.print(a, "\"{s}\", ", .{p.name});
        }
    }
    const q = try std.fmt.allocPrint(a, "{s}.__init__()", .{cls});
    // Too many positionals (`self` counts, as CPython counts it).
    const takes = if (nreq == npos)
        try std.fmt.allocPrint(a, "{d} positional argument{s}", .{ npos + 1, if (npos + 1 == 1) "" else "s" })
    else
        try std.fmt.allocPrint(a, "from {d} to {d} positional arguments", .{ nreq + 1, npos + 1 });
    try src.print(a, "    if len(__zy_a) > {d}:\n", .{npos});
    if (kwo.items.len > 0)
        try src.print(a, "        __zy_ko = len([__zy_k for __zy_k in __zy_kw if __zy_k in [{s}]])\n", .{kwo.items})
    else
        try src.print(a, "        __zy_ko = 0\n", .{});
    try src.print(a, "        raise TypeError(\"{s} takes {s} but \" + str(len(__zy_a) + 1) + (\" positional arguments (and \" + str(__zy_ko) + (\" keyword-only argument\" if __zy_ko == 1 else \" keyword-only arguments\") + \") were given\" if __zy_ko else \" were given\"))\n", .{ q, takes });
    // A keyword it does not take, or one a positional already gave.
    try src.print(a, "    for __zy_k in __zy_kw:\n", .{});
    if (all.items.len > 0) try src.print(a, "        if __zy_k not in [{s}]:\n", .{all.items}) else try src.print(a, "        if True:\n", .{});
    try src.print(a, "            raise TypeError(\"{s} got an unexpected keyword argument '\" + str(__zy_k) + \"'\")\n", .{q});
    if (pos.items.len > 0) {
        try src.print(a, "        if __zy_k in [{s}][:len(__zy_a)]:\n", .{pos.items});
        try src.print(a, "            raise TypeError(\"{s} got multiple values for argument '\" + str(__zy_k) + \"'\")\n", .{q});
    }
    // Required ones missing, positional then keyword-only (`'x', 'y', and 'z'`).
    const groups = [_]struct { names: []const u8, what: []const u8, from_pos: bool }{
        .{ .names = req.items, .what = "positional", .from_pos = true },
        .{ .names = kwo_req.items, .what = "keyword-only", .from_pos = false },
    };
    for (groups) |g| {
        if (g.names.len == 0) continue;
        if (g.from_pos)
            try src.print(a, "    __zy_miss = [__zy_n for __zy_i, __zy_n in enumerate([{s}]) if __zy_i >= len(__zy_a) and __zy_n not in __zy_kw and __zy_n in [{s}]]\n", .{ pos.items, g.names })
        else
            try src.print(a, "    __zy_miss = [__zy_n for __zy_n in [{s}] if __zy_n not in __zy_kw]\n", .{g.names});
        try src.print(a, "    if __zy_miss:\n", .{});
        try src.print(a, "        __zy_q = [\"'\" + __zy_n + \"'\" for __zy_n in __zy_miss]\n", .{});
        try src.print(a, "        raise TypeError(\"{s} missing \" + str(len(__zy_q)) + (\" required {s} argument: \" if len(__zy_q) == 1 else \" required {s} arguments: \") + (__zy_q[0] if len(__zy_q) == 1 else (\", \".join(__zy_q[:-1]) + (\" and \" if len(__zy_q) == 2 else \", and \") + __zy_q[-1])))\n", .{ q, g.what, g.what });
    }
}

/// The methods of a program metaclass (`class Meta(type)`) on the classes
/// that use it: each one (but `__new__`/`__init__`, which `metaclasses`
/// runs at definition) becomes a classmethod of the class (`C.tag()`,
/// `C.__subclasscheck__(int)`); `issubclass(x, C)` / `isinstance(x, C)` call
/// its `__subclasscheck__` / `__instancecheck__`; `type(C)` is the
/// metaclass; and `C(args)` goes through `Meta.__call__`, whose
/// `super().__call__(...)` builds the object.
/// What Python does with a class through its metaclass's dunders (`len(C)`,
/// `C[k]`, `x in C`, `for x in C`, `list(C)`, `reversed(C)`, `repr(C)`) and
/// properties (`C.members`) calls them, wherever the expression is a class
/// of that metaclass: its name, `cls` in a classmethod or `__new__`, and
/// `type(self)` / `self.__class__` in a method.
pub fn metaclassMethods(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
    // `class S(type(B))` (parser: base `__zy_typeof_B`): the metaclass of B.
    for (program.data.program.body) |st| if (st.kind == .class_def) {
        const cd = &st.data.class_def;
        for (cd.bases) |*b| if (std.mem.startsWith(u8, b.*, "__zy_typeof_")) {
            const of = b.*["__zy_typeof_".len..];
            const resolved = blk: {
                const ofc = classes.get(of) orelse classes.get(try std.fmt.allocPrint(a, "zy_{s}", .{of})) orelse break :blk "type";
                const m = metaOf(&classes, ofc.data.class_def.name, 0) orelse break :blk "type";
                break :blk if (classes.get(m) != null) m else if (classes.get(try std.fmt.allocPrint(a, "zy_{s}", .{m}))) |mc| mc.data.class_def.name else m;
            };
            b.* = resolved;
        };
        if (cd.base) |b| if (std.mem.startsWith(u8, b, "__zy_typeof_")) {
            cd.base = if (cd.bases.len > 0) cd.bases[0] else "type";
        };
    };
    // Class → its metaclass node.
    var meta_of = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = &st.data.class_def;
        if (isMetaclass(&classes, cd.name, 0)) continue;
        const mname = metaOf(&classes, cd.name, 0) orelse continue;
        const mcls = classes.get(mname) orelse classes.get(try std.fmt.allocPrint(a, "zy_{s}", .{mname})) orelse continue;
        try meta_of.put(cd.name, mcls);
        var methods = std.ArrayList(*Node).empty;
        try methods.appendSlice(a, cd.methods);
        // The metaclass and its bases (other metaclasses).
        var mchain = std.ArrayList(*Node).empty;
        var cur: ?*Node = mcls;
        var guard: usize = 0;
        while (cur) |mc| : (guard += 1) {
            if (guard > 16) break;
            try mchain.append(a, mc);
            cur = if (mc.data.class_def.base) |b| (classes.get(b) orelse null) else null;
        }
        for (mchain.items) |mc| for (mc.data.class_def.methods) |m| {
            if (m.kind != .function_def) continue;
            const nm = m.data.function_def.name;
            if (std.mem.eql(u8, nm, "__new__") or std.mem.eql(u8, nm, "__init__") or std.mem.eql(u8, nm, "__prepare__")) continue;
            const target = try metaMethodName(a, m) orelse continue;
            var exists = false;
            for (methods.items) |x| if (x.kind == .function_def and std.mem.eql(u8, x.data.function_def.name, target)) {
                exists = true;
            };
            if (exists) continue;
            const f = try clone.node(a, m);
            f.data.function_def.name = target;
            f.data.function_def.class_name = cd.name;
            const dec = try mkNode(a, f, .identifier, .{ .identifier = .{ .name = "classmethod" } });
            const decs = try a.alloc(*Node, 1);
            decs[0] = dec;
            f.data.function_def.decorators = decs;
            // `super().__call__(args)` in `__call__`: the object itself.
            if (std.mem.eql(u8, nm, "__call__")) {
                const Sc = struct {
                    a2: std.mem.Allocator,
                    cls: []const u8,
                    fn walk(sv: *@This(), n: *Node) void {
                        if (n.kind == .call and n.data.call.callee.kind == .member and std.mem.eql(u8, n.data.call.callee.data.member.name, "__call__")) {
                            const t = n.data.call.callee.data.member.target;
                            if (t.kind == .call and t.data.call.callee.kind == .identifier and std.mem.eql(u8, t.data.call.callee.data.identifier.name, "super")) {
                                n.data.call.callee = mkNode(sv.a2, n, .identifier, .{ .identifier = .{ .name = sv.cls } }) catch return;
                                n.data.call.direct = true; // (marks: not through __zy_meta_call)
                            }
                        }
                        ast.forEachChild(n, sv, walk);
                    }
                };
                var sc = Sc{ .a2 = a, .cls = cd.name };
                for (f.data.function_def.body) |b| Sc.walk(&sc, b);
            }
            try methods.append(a, f);
        };
        cd.methods = methods.items;
    }
    if (meta_of.count() == 0) return;
    var stores = std.AutoHashMap(*Node, void).init(a);
    var rw = MetaUses{ .a = a, .classes = &classes, .meta_of = &meta_of, .stores = &stores };
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) {
            MetaUses.walk(&rw, st);
            continue;
        }
        const mc = meta_of.get(st.data.class_def.name);
        for (st.data.class_def.class_attrs) |ca| {
            rw.cls_name = null;
            rw.self_name = null;
            rw.meta = null;
            MetaUses.walk(&rw, ca);
        }
        for (st.data.class_def.methods) |m| {
            rw.cls_name = null;
            rw.self_name = null;
            rw.meta = mc;
            if (mc != null and m.kind == .function_def and m.data.function_def.params.len > 0) {
                const fd = m.data.function_def;
                var is_cls = std.mem.eql(u8, fd.name, "__new__") or std.mem.eql(u8, fd.name, "__init_subclass__");
                var is_static = false;
                for (fd.decorators) |d| if (d.kind == .identifier) {
                    if (std.mem.eql(u8, d.data.identifier.name, "classmethod")) is_cls = true;
                    if (std.mem.eql(u8, d.data.identifier.name, "staticmethod")) is_static = true;
                };
                if (is_cls) {
                    rw.cls_name = fd.params[0].name;
                } else if (!is_static) rw.self_name = fd.params[0].name;
            }
            MetaUses.walk(&rw, m);
        }
    }
    rw.meta = null;
    // The `direct` marks were only for this pass.
    const Clr = struct {
        fn walk(_: void, n: *Node) void {
            if (n.kind == .call) n.data.call.direct = false;
            ast.forEachChild(n, {}, walk);
        }
    };
    for (program.data.program.body) |st| if (st.kind == .class_def) for (st.data.class_def.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, "__zy_meta_call")) Clr.walk({}, m);
}

/// A method that binds its first parameter again (`cls = B` in a
/// classmethod, `self = other`): that parameter names the class (the object)
/// the method is called on, fixed for each specialization, so the method
/// reads and binds a variable of its own that starts as it
/// (`cls__zy_v = cls`).
pub fn reboundClassParams(a: std.mem.Allocator, program: *Node) !void {
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        for (st.data.class_def.methods) |m| {
            if (m.kind != .function_def) continue;
            const fd = &m.data.function_def;
            if (fd.params.len == 0 or fd.params[0].is_vararg) continue;
            var static = false;
            for (fd.decorators) |d| if (d.kind == .identifier and std.mem.eql(u8, d.data.identifier.name, "staticmethod")) {
                static = true;
            };
            if (static) continue;
            const p = fd.params[0].name;
            var rebinds = false;
            for (fd.body) |b| if (bindsDeep(b, p)) {
                rebinds = true;
            };
            if (!rebinds) continue;
            const v = try std.fmt.allocPrint(a, "{s}__zy_v", .{p});
            for (fd.body) |b| @import("default_args.zig").renameVar(b, p, v);
            const src = try mkNode(a, m, .identifier, .{ .identifier = .{ .name = p } });
            const init = try mkNode(a, m, .assign, .{ .assign = .{ .target = v, .value = src } });
            fd.body = try std.mem.concat(a, *Node, &.{ &.{init}, fd.body });
        }
    }
}

/// The name a metaclass method takes on the classes that use it (null: it
/// takes none). A dunder gets a name of its own (`__iter__` ->
/// `__zy_meta_iter`): Python looks it up on the metaclass for the class
/// itself (`for x in C`), never for the class's instances, which may have
/// their own. A property's getter too: `C.members` calls it.
fn metaMethodName(a: std.mem.Allocator, m: *Node) !?[]const u8 {
    const fd = m.data.function_def;
    const nm = fd.name;
    for (fd.decorators) |d| if (d.kind == .member and
        (std.mem.eql(u8, d.data.member.name, "setter") or std.mem.eql(u8, d.data.member.name, "deleter"))) return null;
    if (nm.len > 4 and std.mem.startsWith(u8, nm, "__") and std.mem.endsWith(u8, nm, "__")) {
        // (Only a metaclass has these: `issubclass` / `isinstance` call them.)
        if (std.mem.eql(u8, nm, "__instancecheck__") or std.mem.eql(u8, nm, "__subclasscheck__")) return nm;
        return try std.fmt.allocPrint(a, "__zy_meta_{s}", .{nm[2 .. nm.len - 2]});
    }
    if (isPropertyFn(m)) return try std.fmt.allocPrint(a, "__zy_meta_prop_{s}", .{nm});
    return nm;
}

/// A getter: `@property` (the builtin, `builtins.property`, or a module's
/// own `property` class, such as enum's).
fn isPropertyFn(m: *Node) bool {
    for (m.data.function_def.decorators) |d| switch (d.kind) {
        .identifier => if (std.mem.endsWith(u8, d.data.identifier.name, "property")) return true,
        .member => if (std.mem.eql(u8, d.data.member.name, "property")) return true,
        else => {},
    };
    return false;
}

/// The uses of a class through its metaclass (see `metaclassMethods`).
const MetaUses = struct {
    a: std.mem.Allocator,
    classes: *std.StringHashMap(*Node),
    meta_of: *std.StringHashMap(*Node),
    /// The targets of stores (`C[k] = v`, `C.x = v`): not reads.
    stores: *std.AutoHashMap(*Node, void),
    /// In a method of a class with a metaclass: the parameter that is the
    /// class (`cls`), or the instance (`self`, whose `type(self)` and
    /// `self.__class__` are the class), and the metaclass.
    cls_name: ?[]const u8 = null,
    self_name: ?[]const u8 = null,
    meta: ?*Node = null,

    /// The method of the metaclass (or its bases) with this name.
    fn metaMethod(u: *MetaUses, mc: *Node, name: []const u8) ?*Node {
        var cur: ?*Node = mc;
        var guard: usize = 0;
        while (cur) |c| : (guard += 1) {
            if (guard > 16) return null;
            for (c.data.class_def.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, name)) return m;
            cur = if (c.data.class_def.base) |b| u.classes.get(b) else null;
        }
        return null;
    }

    fn isName(n: *Node, name: ?[]const u8) bool {
        const nm = name orelse return false;
        return n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, nm);
    }

    /// The metaclass of the class `n` is, when it is a class that has one.
    fn metaOfExpr(u: *MetaUses, n: *Node) ?*Node {
        switch (n.kind) {
            .identifier => {
                if (isName(n, u.cls_name)) return u.meta;
                return u.meta_of.get(n.data.identifier.name);
            },
            .call => {
                const c = n.data.call;
                if (c.callee.kind == .identifier and std.mem.eql(u8, c.callee.data.identifier.name, "type") and
                    c.args.len == 1 and c.kwargs.len == 0 and isName(c.args[0], u.self_name)) return u.meta;
            },
            .member => if (std.mem.eql(u8, n.data.member.name, "__class__") and isName(n.data.member.target, u.self_name)) return u.meta,
            else => {},
        }
        return null;
    }

    /// `recv.<the metaclass's dunder>(args)`, if the class `recv` is has a
    /// metaclass with that dunder.
    fn dunderCall(u: *MetaUses, recv: *Node, dunder: []const u8, args: []*Node) ?*Node {
        const mc = u.metaOfExpr(recv) orelse return null;
        if (u.metaMethod(mc, dunder) == null) return null;
        const name = std.fmt.allocPrint(u.a, "__zy_meta_{s}", .{dunder[2 .. dunder.len - 2]}) catch return null;
        const callee = mkNode(u.a, recv, .member, .{ .member = .{ .target = u.receiver(recv), .name = name } }) catch return null;
        return mkNode(u.a, recv, .call, .{ .call = .{ .callee = callee, .args = args } }) catch null;
    }

    /// The class a method of the metaclass is called on: `type(self)` is
    /// `self.__class__` (the class, where `type(x)` is any value's type).
    fn receiver(u: *MetaUses, recv: *Node) *Node {
        if (recv.kind != .call) return recv;
        const x = recv.data.call.args[0];
        return mkNode(u.a, recv, .member, .{ .member = .{ .target = x, .name = "__class__" } }) catch recv;
    }

    /// `for x in C` and every other place that iterates `C`.
    fn iterate(u: *MetaUses, slot: **Node) void {
        if (u.dunderCall(slot.*, "__iter__", &.{})) |c| slot.* = c;
    }

    /// `str(C)` / `print(C)`: the metaclass's `__str__`, or else its
    /// `__repr__` (what `type.__str__` calls).
    fn toStr(u: *MetaUses, slot: **Node) void {
        if (u.dunderCall(slot.*, "__str__", &.{})) |c| {
            slot.* = c;
        } else if (u.dunderCall(slot.*, "__repr__", &.{})) |c| slot.* = c;
    }

    fn markStores(u: *MetaUses, n: *Node) void {
        switch (n.kind) {
            .assign => {
                if (n.data.assign.target_node) |t| u.stores.put(t, {}) catch {};
                for (n.data.assign.extra_targets) |t| u.stores.put(t, {}) catch {};
            },
            .aug_assign => if (n.data.aug_assign.target_node) |t| u.stores.put(t, {}) catch {},
            .del_stmt => u.stores.put(n.data.del_stmt.target, {}) catch {},
            .tuple_unpack => for (n.data.tuple_unpack.target_nodes) |t| if (t) |tn| u.stores.put(tn, {}) catch {},
            else => {},
        }
    }

    fn walk(u: *MetaUses, n: *Node) void {
        u.markStores(n);
        ast.forEachChild(n, u, walk);
        switch (n.kind) {
            .for_stmt => u.iterate(&n.data.for_stmt.iter),
            .tuple_unpack => u.iterate(&n.data.tuple_unpack.value),
            .list_comp => for (n.data.list_comp.clauses) |*cl| u.iterate(&cl.iter),
            .set_comp => for (n.data.set_comp.clauses) |*cl| u.iterate(&cl.iter),
            .dict_comp => for (n.data.dict_comp.clauses) |*cl| u.iterate(&cl.iter),
            .binary_op => {
                const b = n.data.binary_op;
                if (b.op != .in and b.op != .not_in) return;
                const args = u.a.alloc(*Node, 1) catch return;
                args[0] = b.left;
                const c = u.dunderCall(b.right, "__contains__", args) orelse return;
                if (b.op == .in) {
                    n.* = c.*;
                } else {
                    n.* = .{ .kind = .unary_op, .line = n.line, .col = n.col, .file = n.file, .data = .{ .unary_op = .{ .op = .not, .operand = c } } };
                }
            },
            .index => {
                if (u.stores.contains(n)) return;
                const args = u.a.alloc(*Node, 1) catch return;
                args[0] = n.data.index.index;
                const c = u.dunderCall(n.data.index.target, "__getitem__", args) orelse return;
                n.* = c.*;
            },
            // `C.members`: a property of the metaclass.
            .member => {
                if (u.stores.contains(n)) return;
                const mem = n.data.member;
                const mc = u.metaOfExpr(mem.target) orelse return;
                // `C.__class__`: the metaclass (as `type(C)`).
                if (std.mem.eql(u8, mem.name, "__class__")) {
                    n.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = mc.data.class_def.name } } };
                    return;
                }
                const m = u.metaMethod(mc, mem.name) orelse return;
                if (!isPropertyFn(m)) return;
                const name = (metaMethodName(u.a, m) catch return) orelse return;
                const callee = mkNode(u.a, n, .member, .{ .member = .{ .target = u.receiver(mem.target), .name = name } }) catch return;
                n.* = .{ .kind = .call, .line = n.line, .col = n.col, .file = n.file, .data = .{ .call = .{ .callee = callee, .args = &.{} } } };
            },
            .call => u.call(n),
            else => {},
        }
    }

    fn call(u: *MetaUses, n: *Node) void {
        const c = &n.data.call;
        if (c.callee.kind == .identifier) {
            const fname = c.callee.data.identifier.name;
            // issubclass(A, C) / isinstance(x, C).
            if ((std.mem.eql(u8, fname, "issubclass") or std.mem.eql(u8, fname, "isinstance")) and c.args.len == 2) {
                const mc = u.metaOfExpr(c.args[1]) orelse return;
                const dn: []const u8 = if (std.mem.eql(u8, fname, "issubclass")) "__subclasscheck__" else "__instancecheck__";
                if (u.metaMethod(mc, dn) == null) return;
                const mem = mkNode(u.a, n, .member, .{ .member = .{ .target = c.args[1], .name = dn } }) catch return;
                const args = u.a.alloc(*Node, 1) catch return;
                args[0] = c.args[0];
                c.callee = mem;
                c.args = args;
                return;
            }
            if (c.args.len == 1 and c.kwargs.len == 0) {
                // type(C): the metaclass.
                if (std.mem.eql(u8, fname, "type")) {
                    if (u.metaOfExpr(c.args[0])) |mc| {
                        n.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = mc.data.class_def.name } } };
                    }
                    return;
                }
                const one = [_][2][]const u8{
                    .{ "len", "__len__" },   .{ "iter", "__iter__" }, .{ "reversed", "__reversed__" },
                    .{ "repr", "__repr__" }, .{ "bool", "__bool__" },
                };
                for (one) |p| if (std.mem.eql(u8, fname, p[0])) {
                    if (u.dunderCall(c.args[0], p[1], &.{})) |r| n.* = r.*;
                    return;
                };
                if (std.mem.eql(u8, fname, "str")) {
                    var slot = c.args[0];
                    u.toStr(&slot);
                    if (slot != c.args[0]) n.* = slot.*;
                    return;
                }
            }
            if (std.mem.eql(u8, fname, "print")) {
                for (c.args) |*arg| u.toStr(arg);
                return;
            }
            // `(x for x in C)`, made a call of its generator function (genexps.zig):
            // its first iterable, its argument.
            if (std.mem.startsWith(u8, fname, "__zy_genexp") and c.args.len >= 1) {
                u.iterate(&c.args[0]);
                return;
            }
            const iters = [_][]const u8{ "list", "tuple", "set", "frozenset", "sorted", "enumerate", "zip", "min", "max", "sum", "any", "all", "map", "filter" };
            for (iters) |it| if (std.mem.eql(u8, fname, it)) {
                // (`map(f, C)`: the first is the function.)
                const from: usize = if (std.mem.eql(u8, it, "map") or std.mem.eql(u8, it, "filter")) 1 else 0;
                if (c.args.len > from) for (c.args[from..]) |*arg| u.iterate(arg);
                return;
            };
        }
        // C(args) through Meta.__call__.
        if (c.direct) return;
        const mc = u.metaOfExpr(c.callee) orelse return;
        if (u.metaMethod(mc, "__call__") == null) return;
        c.callee = mkNode(u.a, n, .member, .{ .member = .{ .target = u.receiver(c.callee), .name = "__zy_meta_call" } }) catch return;
    }
};

/// `make = classmethod(f)` / `twice = staticmethod(f)` in a class body,
/// with `f` a function of the module: a method of the class (a copy of `f`
/// with that decorator).
pub fn classBodyWrappedMethods(a: std.mem.Allocator, program: *Node) !void {
    var funcs = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .function_def) try funcs.put(st.data.function_def.name, st);
    if (funcs.count() == 0) return;
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = &st.data.class_def;
        var keep = std.ArrayList(*Node).empty;
        var ms = std.ArrayList(*Node).empty;
        try ms.appendSlice(a, cd.methods);
        var changed = false;
        for (cd.class_attrs) |at| {
            if (at.kind == .assign and at.data.assign.target_node == null and at.data.assign.value.kind == .call) {
                const c = at.data.assign.value.data.call;
                if (c.callee.kind == .identifier and c.args.len == 1 and c.args[0].kind == .identifier and c.kwargs.len == 0) {
                    const dn = c.callee.data.identifier.name;
                    if (std.mem.eql(u8, dn, "classmethod") or std.mem.eql(u8, dn, "staticmethod")) if (funcs.get(c.args[0].data.identifier.name)) |f| if (f.data.function_def.decorators.len == 0) {
                        const m = try clone.node(a, f);
                        m.data.function_def.name = at.data.assign.target;
                        m.data.function_def.class_name = cd.name;
                        const deco = try a.create(Node);
                        deco.* = .{ .kind = .identifier, .line = at.line, .col = at.col, .file = at.file, .data = .{ .identifier = .{ .name = dn } } };
                        const ds = try a.alloc(*Node, 1);
                        ds[0] = deco;
                        m.data.function_def.decorators = ds;
                        try ms.append(a, m);
                        changed = true;
                        continue;
                    };
                }
            }
            try keep.append(a, at);
        }
        if (changed) {
            cd.class_attrs = try keep.toOwnedSlice(a);
            cd.methods = try ms.toOwnedSlice(a);
        }
    }
}

/// `class Movie(TypedDict)`: what CPython's `_TypedDictMeta` makes of it,
/// a class whose objects are plain dicts. Calling it gives a dict
/// (`Movie(title="Up")` is `dict(title="Up")`, by its metaclass's
/// `__call__`); its annotations are its bases' and its own (`__annotations__`);
/// it has `__required_keys__`, `__optional_keys__` and `__total__`; an
/// annotation naming it (`m: Movie`, `def f(m: Movie) -> Movie`) is a
/// dict's.
///
///     class __zy_TypedDictMeta(type):
///         def __call__(cls, *args, **kwargs):
///             return dict(*args, **kwargs)
///     class Movie(Base, metaclass=__zy_TypedDictMeta):
///         <Base's annotations>  title: str
///         __required_keys__ = frozenset({...}) ...
pub fn typedDicts(a: std.mem.Allocator, program: *Node) !void {
    const Key = struct { name: []const u8, annot: []const u8, required: bool };
    var tds = std.StringHashMap([]const Key).init(a);
    var out = std.ArrayList(*Node).empty;
    var any = false;
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) {
            try out.append(a, st);
            continue;
        }
        const cd = st.data.class_def;
        var is_td = false;
        var td_bases = std.ArrayList([]const u8).empty;
        for (cd.bases) |bn| {
            if (std.mem.eql(u8, bn, "TypedDict") or std.mem.endsWith(u8, bn, ".TypedDict") or std.mem.endsWith(u8, bn, "__TypedDict")) {
                is_td = true;
            } else if (tds.contains(bn)) {
                is_td = true;
                try td_bases.append(a, bn);
            }
        }
        if (!is_td) {
            try out.append(a, st);
            continue;
        }
        var total = true;
        for (cd.class_kwargs) |kw| if (std.mem.eql(u8, kw.name, "total") and kw.value.kind == .bool_literal) {
            total = kw.value.data.bool_literal.value;
        };
        var keys = std.ArrayList(Key).empty;
        const put = struct {
            fn f(al: std.mem.Allocator, ks: *std.ArrayList(Key), k: Key) !void {
                for (ks.items) |*e| if (std.mem.eql(u8, e.name, k.name)) {
                    e.* = k;
                    return;
                };
                try ks.append(al, k);
            }
        }.f;
        for (td_bases.items) |b| for (tds.get(b).?) |k| try put(a, &keys, k);
        for (cd.class_attrs) |ca| {
            if (ca.kind != .assign) continue;
            const an0 = ca.data.assign.type_annot orelse continue;
            // `Required[T]` / `NotRequired[T]`: the key's kind; `T` its type.
            var an = an0;
            var required = total;
            inline for (.{ .{ "Required[", true }, .{ "NotRequired[", false } }) |w| {
                if (std.mem.startsWith(u8, an, w[0]) and std.mem.endsWith(u8, an, "]")) {
                    an = an[w[0].len .. an.len - 1];
                    required = w[1];
                }
            }
            try put(a, &keys, .{ .name = ca.data.assign.target, .annot = an, .required = required });
        }
        try tds.put(cd.name, keys.items);
        var src = std.ArrayList(u8).empty;
        if (!any) try src.appendSlice(a, "class __zy_TypedDictMeta(type):\n    def __call__(cls, *args, **kwargs):\n        return dict(*args, **kwargs)\n");
        any = true;
        try src.print(a, "class {s}(", .{cd.name});
        for (td_bases.items) |b| try src.print(a, "{s}, ", .{b});
        try src.appendSlice(a, "metaclass=__zy_TypedDictMeta):\n");
        var req = std.ArrayList(u8).empty;
        var opt = std.ArrayList(u8).empty;
        for (keys.items) |k| {
            try src.print(a, "    {s}: {s}\n", .{ k.name, k.annot });
            try (if (k.required) &req else &opt).print(a, "\"{s}\", ", .{k.name});
        }
        try src.print(a, "    __required_keys__ = frozenset({{{s}}})\n", .{if (req.items.len > 0) req.items else "*()"});
        try src.print(a, "    __optional_keys__ = frozenset({{{s}}})\n", .{if (opt.items.len > 0) opt.items else "*()"});
        try src.print(a, "    __total__ = {s}\n", .{if (total) "True" else "False"});
        var lex = lexer.Lexer.init(a, src.items);
        const toks = try lex.tokenize();
        var p = parser.Parser.init(a, toks);
        const prog = try p.parseProgram();
        for (prog.data.program.body) |n| {
            setLine(n, st.line);
            n.file = st.file;
            if (n.kind == .class_def and std.mem.eql(u8, n.data.class_def.name, cd.name)) n.data.class_def.py_module = cd.py_module;
            try out.append(a, n);
        }
    }
    if (!any) return;
    program.data.program.body = out.items;
    // The annotations that name one: a dict's.
    const R = struct {
        a: std.mem.Allocator,
        tds: *std.StringHashMap([]const Key),
        fn fix(r: *@This(), t: ?[]const u8) ?[]const u8 {
            const s = t orelse return null;
            var b = std.ArrayList(u8).empty;
            var i: usize = 0;
            var changed = false;
            while (i < s.len) {
                if (std.ascii.isAlphabetic(s[i]) or s[i] == '_') {
                    var j = i;
                    while (j < s.len and (std.ascii.isAlphanumeric(s[j]) or s[j] == '_' or s[j] == '.')) j += 1;
                    const word = s[i..j];
                    if (r.tds.contains(word)) {
                        b.appendSlice(r.a, "dict") catch return s;
                        changed = true;
                    } else b.appendSlice(r.a, word) catch return s;
                    i = j;
                } else {
                    b.append(r.a, s[i]) catch return s;
                    i += 1;
                }
            }
            return if (changed) b.items else s;
        }
        fn go(r: *@This(), n: *Node) void {
            switch (n.kind) {
                .assign => n.data.assign.type_annot = r.fix(n.data.assign.type_annot),
                .function_def => {
                    for (n.data.function_def.params) |*pa| pa.type_annot = r.fix(pa.type_annot);
                    n.data.function_def.return_annot = r.fix(n.data.function_def.return_annot);
                },
                else => {},
            }
            ast.forEachChild(n, r, go);
        }
    };
    var r = R{ .a = a, .tds = &tds };
    for (program.data.program.body) |st| R.go(&r, st);
    // (Class bodies' annotated attributes are walked as children too; a
    // class's methods are under it.)
    for (program.data.program.body) |st| if (st.kind == .class_def) {
        for (st.data.class_def.methods) |m| R.go(&r, m);
        for (st.data.class_def.class_attrs) |ca| R.go(&r, ca);
    };
}
