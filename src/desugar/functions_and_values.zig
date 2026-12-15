//! Functions as values: lambdas, captured loop variables, builtins and
//! user functions passed as values, `functools.partial`, positional-only
//! arguments, `operator` getters, `object.__setattr__` and friends.
//!
//! Part of `desugar.zig` (split from it; the index re-exports every name).

const std = @import("std");
const pybuiltins = @import("../pybuiltins.zig");
const ast = @import("../ast.zig");
const lexer = @import("../lexer.zig");
const parser = @import("../parser.zig");
const decorators = @import("../decorators.zig");
const clone = @import("../ast/clone.zig");
const Node = ast.Node;
const Diag = struct { msg: []const u8, line: usize, col: usize, file: u16 };
const run = @import("../desugar.zig").run;
const redefinitions = @import("classes.zig").redefinitions;
const descriptors = @import("classes.zig").descriptors;
const generatorMethods = @import("classes.zig").generatorMethods;
const newMethods = @import("classes.zig").newMethods;
const classGetitem = @import("classes.zig").classGetitem;
const exceptStar = @import("exceptions_and_with.zig").exceptStar;
const withInGenerators = @import("exceptions_and_with.zig").withInGenerators;
const starUnpackSources = @import("loops_and_scopes.zig").starUnpackSources;
const unboundMethodCalls = @import("classes.zig").unboundMethodCalls;
const pruneUnusedModuleClasses = @import("classes.zig").pruneUnusedModuleClasses;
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
const cmYieldSlot = @import("exceptions_and_with.zig").cmYieldSlot;
const countYields = @import("exceptions_and_with.zig").countYields;
const contextlibWith = @import("exceptions_and_with.zig").contextlibWith;
const enumClasses = @import("classes.zig").enumClasses;
const unittestMain = @import("modules_and_libs.zig").unittestMain;
const asyncFors = @import("loops_and_scopes.zig").asyncFors;
const initSubclass = @import("classes.zig").initSubclass;
const hasReturn = @import("classes.zig").hasReturn;
const poolMethods = @import("modules_and_libs.zig").poolMethods;
const reGroupCount = @import("modules_and_libs.zig").reGroupCount;
const reCalls = @import("modules_and_libs.zig").reCalls;
const docOf = @import("classes.zig").docOf;
const classDoc = @import("classes.zig").classDoc;
const docStrings = @import("classes.zig").docStrings;
const compScopes = @import("loops_and_scopes.zig").compScopes;
const delNames = @import("exceptions_and_with.zig").delNames;
const deletedRest = @import("exceptions_and_with.zig").deletedRest;
const raiseUnbound = @import("exceptions_and_with.zig").raiseUnbound;
const noneDefaultArgs = @import("default_args.zig").noneDefaultArgs;
const guardedDefault = @import("default_args.zig").guardedDefault;

/// `f = lambda x, y=2: x * y` → `def f(x, y=2): return x * y`: en Python es
/// la misma función (solo cambia su `__name__`), y como `def` tiene todo lo
/// que tienen las funciones (valores por defecto, varias aridades, recursión).
/// Solo si el nombre se asigna una vez en su ámbito.
pub fn lambdaDefs(a: std.mem.Allocator, body: *[]*Node) !void {
    for (body.*) |st| {
        switch (st.kind) {
            .function_def => try lambdaDefs(a, &st.data.function_def.body),
            .class_def => for (st.data.class_def.methods) |m| {
                if (m.kind == .function_def) try lambdaDefs(a, &m.data.function_def.body);
            },
            else => {},
        }
    }
    for (body.*, 0..) |st, i| {
        if (st.kind != .assign) continue;
        const asg = st.data.assign;
        if (asg.target_node != null or asg.extra_targets.len != 0 or asg.target.len == 0) continue;
        if (asg.value.kind != .lambda_expr) continue;
        var n: u32 = 0;
        for (body.*) |x| n += InlineTemps.binds(x, asg.target);
        if (n != 1) continue;
        const lam = asg.value.data.lambda_expr;
        const ret = try a.create(Node);
        ret.* = .{ .kind = .return_stmt, .line = st.line, .col = st.col, .file = st.file, .data = .{ .return_stmt = .{ .value = lam.body } } };
        const fb = try a.alloc(*Node, 1);
        fb[0] = ret;
        const def = try a.create(Node);
        // (Still a lambda's: `d.__name__` is `<lambda>`, `from_lambda`.)
        def.* = .{ .kind = .function_def, .line = st.line, .col = st.col, .file = st.file, .data = .{ .function_def = .{ .name = asg.target, .params = lam.params, .body = fb, .from_lambda = true } } };
        body.*[i] = def;
    }
}


/// `f(*[1, 2], **{"c": 4})`: a literal list or tuple after `*` and a literal
/// dict of string keys after `**` are the arguments they hold
/// (`f(1, 2, c=4)`).
pub fn literalStarArgs(a: std.mem.Allocator, program: *Node) void {
    const V = struct {
        a: std.mem.Allocator,
        fn ident(name: []const u8) bool {
            if (name.len == 0 or !(std.ascii.isAlphabetic(name[0]) or name[0] == '_')) return false;
            for (name) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '_')) return false;
            return true;
        }
        fn go(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, go);
            if (n.kind != .call) return;
            const c = &n.data.call;
            if (c.star_args) |sa| if (sa.kind == .list or sa.kind == .tuple) {
                const els = if (sa.kind == .list) sa.data.list.elements else sa.data.tuple.elements;
                const plain = for (els) |e| {
                    if (e.kind == .star_expr) break false;
                } else true;
                if (plain) {
                    c.args = std.mem.concat(v.a, *Node, &.{ c.args, els }) catch return;
                    c.star_args = null;
                }
            };
            if (c.star_kwargs) |sk| if (sk.kind == .dict) {
                const es = sk.data.dict.entries;
                for (es) |e| {
                    if (e.key.kind != .string_literal or !ident(e.key.data.string_literal.value)) return;
                    for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, e.key.data.string_literal.value)) return;
                }
                const kws = v.a.alloc(ast.KwArg, c.kwargs.len + es.len) catch return;
                @memcpy(kws[0..c.kwargs.len], c.kwargs);
                for (es, 0..) |e, i| kws[c.kwargs.len + i] = .{ .name = e.key.data.string_literal.value, .value = e.value };
                // In the order written (`**{"k": 1}, z=2`: `k` first).
                std.sort.insertion(ast.KwArg, kws, {}, struct {
                    fn lt(_: void, x: ast.KwArg, y: ast.KwArg) bool {
                        return x.value.line < y.value.line or (x.value.line == y.value.line and x.value.col < y.value.col);
                    }
                }.lt);
                c.kwargs = kws;
                c.star_kwargs = null;
            };
        }
    };
    var v = V{ .a = a };
    for (program.data.program.body) |st| V.go(&v, st);
}

/// `(lambda x, y=2, *r: ...)(a, b)` called where it is written (and not
/// simple enough to inline): the lambda becomes a `def` just before the
/// statement, and the call calls it by name.
pub fn immediateLambdas(a: std.mem.Allocator, body: *[]*Node) !void {
    const Finder = struct {
        a: std.mem.Allocator,
        defs: std.ArrayList(*Node) = .empty,
        fn simple(c: ast.Call) bool {
            const l = c.callee.data.lambda_expr;
            if (c.kwargs.len > 0 or c.star_args != null or c.star_kwargs != null or l.params.len != c.args.len) return false;
            for (l.params) |p| if (p.default != null or p.is_vararg or p.is_kwarg) return false;
            for (c.args) |x| switch (x.kind) {
                .identifier, .int_literal, .float_literal, .string_literal, .bool_literal, .none_literal => {},
                else => return false,
            };
            return true;
        }
        fn visit(f: *@This(), n: *Node) void {
            switch (n.kind) {
                .lambda_expr, .list_comp, .set_comp, .dict_comp => return,
                else => {},
            }
            ast.forEachChild(n, f, visit);
            if (n.kind != .call or n.data.call.callee.kind != .lambda_expr or simple(n.data.call)) return;
            const lam = n.data.call.callee;
            const name = std.fmt.allocPrint(f.a, "__zy_ilam{d}_{d}", .{ lam.line, lam.col }) catch return;
            const ret = f.a.create(Node) catch return;
            ret.* = .{ .kind = .return_stmt, .line = lam.line, .col = lam.col, .file = lam.file, .data = .{ .return_stmt = .{ .value = lam.data.lambda_expr.body } } };
            const fb = f.a.alloc(*Node, 1) catch return;
            fb[0] = ret;
            const def = f.a.create(Node) catch return;
            def.* = .{ .kind = .function_def, .line = lam.line, .col = lam.col, .file = lam.file, .data = .{ .function_def = .{ .name = name, .params = lam.data.lambda_expr.params, .body = fb } } };
            f.defs.append(f.a, def) catch return;
            const id = f.a.create(Node) catch return;
            id.* = .{ .kind = .identifier, .line = lam.line, .col = lam.col, .file = lam.file, .data = .{ .identifier = .{ .name = name } } };
            n.data.call.callee = id;
        }
    };
    var out = std.ArrayList(*Node).empty;
    var changed = false;
    for (body.*) |st| {
        switch (st.kind) {
            .function_def => try immediateLambdas(a, &st.data.function_def.body),
            .class_def => for (st.data.class_def.methods) |m| {
                if (m.kind == .function_def) try immediateLambdas(a, &m.data.function_def.body);
            },
            .if_stmt => {
                try immediateLambdas(a, &st.data.if_stmt.then_body);
                if (st.data.if_stmt.else_body) |*eb| try immediateLambdas(a, eb);
            },
            .while_stmt => {
                try immediateLambdas(a, &st.data.while_stmt.body);
                if (st.data.while_stmt.orelse_body) |*eb| try immediateLambdas(a, eb);
            },
            .for_stmt => {
                try immediateLambdas(a, &st.data.for_stmt.body);
                if (st.data.for_stmt.orelse_body) |*eb| try immediateLambdas(a, eb);
            },
            .try_stmt => {
                try immediateLambdas(a, &st.data.try_stmt.body);
                for (st.data.try_stmt.handlers) |*h| try immediateLambdas(a, &h.body);
                if (st.data.try_stmt.orelse_body) |*eb| try immediateLambdas(a, eb);
                if (st.data.try_stmt.finally_body) |*eb| try immediateLambdas(a, eb);
            },
            .with_stmt => try immediateLambdas(a, &st.data.with_stmt.body),
            .match_stmt => for (st.data.match_stmt.cases) |*cs| try immediateLambdas(a, &cs.body),
            else => {},
        }
        var f = Finder{ .a = a };
        switch (st.kind) {
            .expr_stmt => f.visit(st.data.expr_stmt.expr),
            .assign => f.visit(st.data.assign.value),
            .aug_assign => f.visit(st.data.aug_assign.value),
            .return_stmt => if (st.data.return_stmt.value) |v| f.visit(v),
            .if_stmt => f.visit(st.data.if_stmt.cond),
            .for_stmt => f.visit(st.data.for_stmt.iter),
            .assert_stmt => f.visit(st.data.assert_stmt.cond),
            .tuple_unpack => f.visit(st.data.tuple_unpack.value),
            else => {},
        }
        if (f.defs.items.len > 0) changed = true;
        try out.appendSlice(a, f.defs.items);
        try out.append(a, st);
    }
    if (changed) body.* = try out.toOwnedSlice(a);
}

/// Las lambdas `lambda i=i: ...` convertidas en capturas: los nombres que se
/// capturan **por copia** (el valor al crearla), aunque la variable de fuera
/// viva en una celda (codegen/lambda.zig, stmt.markLateBound).
pub var copy_captures: std.AutoHashMapUnmanaged(*Node, []const []const u8) = .empty;


pub fn isCopyCapture(lam: *const Node, name: []const u8) bool {
    const names = copy_captures.get(@constCast(lam)) orelse return false;
    for (names) |x| if (std.mem.eql(u8, x, name)) return true;
    return false;
}


/// Las lambdas que se guardan como valores (en una lista, un dict, una tupla,
/// un atributo `self.cb = lambda ...`):
///
/// - `lambda i=i: ...` (el modismo para fijar el valor de una variable al
///   crear la lambda) es una lambda que captura `i`: las capturas se copian
///   al crearla, que es lo mismo.
/// - Sin capturas de variables locales, la lambda es una función más: se
///   saca al nivel del módulo con nombre propio y la colección guarda ese
///   valor función. Así `[lambda x: x + 1, lambda x: x * 2]` es una lista de
///   funciones a las que se puede llamar.
pub fn lambdaValues(a: std.mem.Allocator, program: *Node) !void {
    // The functions around a lambda, nearest first: a name any of them
    // binds is a capture.
    const Encl = struct { node: *Node, parent: ?*const @This() };
    const V = struct {
        const Self = @This();
        a: std.mem.Allocator,
        defs: std.ArrayList(*Node) = .empty,
        n: usize = 0,
        fn capDefaults(n: *Node) void {
            if (n.kind != .lambda_expr) return;
            const lam = &n.data.lambda_expr;
            var k = lam.params.len;
            while (k > 0) {
                const p = lam.params[k - 1];
                const d = p.default orelse break;
                if (d.kind != .identifier or !std.mem.eql(u8, d.data.identifier.name, p.name)) break;
                k -= 1;
            }
            if (k == lam.params.len) return;
            var names = std.ArrayListUnmanaged([]const u8).empty;
            for (lam.params[k..]) |p| names.append(std.heap.page_allocator, p.name) catch return;
            copy_captures.put(std.heap.page_allocator, n, names.items) catch return;
            lam.params = lam.params[0..k];
        }
        fn freeOk(v: *@This(), lam: *Node, encl: ?*const Encl) bool {
            const F = struct {
                params: []const ast.Param,
                encl: ?*const Encl,
                ok: bool = true,
                fn go(f: *@This(), x: *Node) void {
                    if (!f.ok) return;
                    if (x.kind == .lambda_expr) {
                        // Una lambda dentro: lo que nombra cuenta igual.
                        ast.forEachChild(x, f, go);
                        return;
                    }
                    if (x.kind == .identifier) {
                        const nm = x.data.identifier.name;
                        for (f.params) |p| if (std.mem.eql(u8, p.name, nm)) return;
                        if (std.mem.startsWith(u8, nm, "__zy_c") or std.mem.eql(u8, nm, "self")) {
                            f.ok = false;
                            return;
                        }
                        var e = f.encl;
                        while (e) |en| : (e = en.parent) {
                            const fd = en.node;
                            for (fd.data.function_def.params) |p| if (std.mem.eql(u8, p.name, nm)) {
                                f.ok = false;
                                return;
                            };
                            for (fd.data.function_def.body) |st| if (InlineTemps.binds(st, nm) > 0 or bindsDeep(st, nm)) {
                                f.ok = false;
                                return;
                            };
                        }
                    }
                    ast.forEachChild(x, f, go);
                }
            };
            _ = v;
            var f = F{ .params = lam.data.lambda_expr.params, .encl = encl };
            F.go(&f, lam.data.lambda_expr.body);
            return f.ok;
        }
        fn lift(v: *@This(), n: *Node, encl: ?*const Encl) !void {
            if (n.kind != .lambda_expr) return;
            capDefaults(n);
            if (!v.freeOk(n, encl)) return;
            for (n.data.lambda_expr.params) |p| if (p.is_vararg or p.is_kwarg) return;
            const lam = n.data.lambda_expr;
            v.n += 1;
            const name = try std.fmt.allocPrint(v.a, "zy___lambda{d}", .{v.n});
            const ret = try v.a.create(Node);
            ret.* = .{ .kind = .return_stmt, .line = n.line, .col = n.col, .file = n.file, .data = .{ .return_stmt = .{ .value = lam.body } } };
            const fb = try v.a.alloc(*Node, 1);
            fb[0] = ret;
            const def = try v.a.create(Node);
            def.* = .{ .kind = .function_def, .line = n.line, .col = n.col, .file = n.file, .data = .{ .function_def = .{ .name = name, .params = lam.params, .body = fb } } };
            try v.defs.append(v.a, def);
            n.kind = .identifier;
            n.data = .{ .identifier = .{ .name = name } };
        }
        fn visit(v: *@This(), n: *Node, encl: ?*const Encl) void {
            if (n.kind == .lambda_expr) capDefaults(n);
            const C = struct {
                v: *Self,
                encl: ?*const Encl,
                fn go(c: *@This(), x: *Node) void {
                    c.v.visit(x, c.encl);
                }
            };
            const own = Encl{ .node = n, .parent = encl };
            var c = C{ .v = v, .encl = if (n.kind == .function_def) &own else encl };
            ast.forEachChild(n, &c, C.go);
            switch (n.kind) {
                .list => for (n.data.list.elements) |e| v.lift(e, encl) catch {},
                .tuple => for (n.data.tuple.elements) |e| v.lift(e, encl) catch {},
                .set => for (n.data.set.elements) |e| v.lift(e, encl) catch {},
                .dict => for (n.data.dict.entries) |e| v.lift(e.value, encl) catch {},
                .assign => if (n.data.assign.target_node) |tn| if (tn.kind == .member) v.lift(n.data.assign.value, encl) catch {},
                else => {},
            }
        }
    };
    var v = V{ .a = a };
    for (program.data.program.body) |st| v.visit(st, null);
    if (v.defs.items.len > 0) program.data.program.body = try std.mem.concat(a, *Node, &.{ v.defs.items, program.data.program.body });
}


/// `for i in xs:` con una función (lambda o `def`) en el cuerpo que lee `i`:
/// en Python esa función ve la variable, no el valor de esa vuelta (todas
/// ven el último `i`). El bucle ata otro nombre y el cuerpo empieza con
/// `i = <ese>`; así `i` es una variable asignada como las demás y el
/// generador la pone en una celda compartida (stmt.markLateBound).
pub fn loopVarCells(a: std.mem.Allocator, program: *Node) !void {
    const V = struct {
        const Self = @This();
        a: std.mem.Allocator,
        n: usize = 0,
        in_fn: bool = false,
        defs: std.ArrayList(*Node) = .empty,
        cur_name: []const u8 = "",
        renames: std.ArrayList(struct { from: []const u8, to: []const u8 }) = .empty,
        fn closureReads(body: []*Node, name: []const u8) bool {
            const R = struct {
                name: []const u8,
                in_clos: bool = false,
                found: bool = false,
                fn go(r: *@This(), x: *Node) void {
                    if (r.found) return;
                    if (x.kind == .lambda_expr or x.kind == .function_def) {
                        if (x.kind == .lambda_expr and isCopyCapture(x, r.name)) return;
                        const saved = r.in_clos;
                        r.in_clos = true;
                        if (x.kind == .lambda_expr) go(r, x.data.lambda_expr.body) else for (x.data.function_def.body) |st| go(r, st);
                        r.in_clos = saved;
                        return;
                    }
                    if (r.in_clos and x.kind == .identifier and std.mem.eql(u8, x.data.identifier.name, r.name)) {
                        r.found = true;
                        return;
                    }
                    ast.forEachChild(x, r, go);
                }
            };
            var r = R{ .name = name };
            for (body) |st| R.go(&r, st);
            return r.found;
        }
        fn visit(v: *@This(), n: *Node) void {
            if (n.kind == .function_def) {
                const saved = v.in_fn;
                v.in_fn = true;
                ast.forEachChild(n, v, visit);
                v.in_fn = saved;
                return;
            }
            ast.forEachChild(n, v, visit);
            if (n.kind != .for_stmt or n.data.for_stmt.is_async) return;
            const f = &n.data.for_stmt;
            if (std.mem.startsWith(u8, f.var_name, "__")) return;
            if (!closureReads(f.body, f.var_name)) return;
            v.n += 1;
            const fresh = std.fmt.allocPrint(v.a, "__zy_lv{d}_{s}", .{ v.n, f.var_name }) catch return;
            const val = v.a.create(Node) catch return;
            val.* = .{ .kind = .identifier, .data = .{ .identifier = .{ .name = fresh } }, .line = n.line, .col = n.col, .file = n.file };
            const asg = v.a.create(Node) catch return;
            asg.* = .{ .kind = .assign, .data = .{ .assign = .{ .target = f.var_name, .value = val } }, .line = n.line, .col = n.col, .file = n.file };
            const nb = std.mem.concat(v.a, *Node, &.{ &.{asg}, f.body }) catch return;
            f.body = nb;
            f.var_name = fresh;
            // In module code the variable is a global: the lambdas become
            // module functions, which read it when called.
            if (!v.in_fn) {
                // A global of the module, with a name of its own (a bare
                // `j` would clash with the runtime's names).
                const gname = std.fmt.allocPrint(v.a, "zy_lv_{s}", .{f.body[0].data.assign.target}) catch return;
                v.renames.append(v.a, .{ .from = f.body[0].data.assign.target, .to = gname }) catch return;
                asg.data.assign.target = gname;
                v.cur_name = gname;
                for (f.body[1..]) |st| renameIn(st, v.renames.items[v.renames.items.len - 1].from, gname);
                for (f.body) |st| v.liftReaders(st, v.cur_name);
            }
        }
        fn liftReaders(v: *@This(), x: *Node, name: []const u8) void {
            if (x.kind == .function_def or x.kind == .class_def) return;
            ast.forEachChild(x, v, struct {
                fn go(vv: *Self, y: *Node) void {
                    vv.liftReaders(y, vv.cur_name);
                }
            }.go);
            _ = name;
            if (x.kind != .lambda_expr) return;
            const lam = x.data.lambda_expr;
            for (lam.params) |p| if (p.is_vararg or p.is_kwarg or p.default != null) return;
            if (!loopVarCellsReads(x, v.cur_name)) return;
            v.n += 1;
            const fname = std.fmt.allocPrint(v.a, "zy___lvlambda{d}", .{v.n}) catch return;
            const ret = v.a.create(Node) catch return;
            ret.* = .{ .kind = .return_stmt, .line = x.line, .col = x.col, .file = x.file, .data = .{ .return_stmt = .{ .value = lam.body } } };
            const fb = v.a.alloc(*Node, 1) catch return;
            fb[0] = ret;
            const def = v.a.create(Node) catch return;
            def.* = .{ .kind = .function_def, .line = x.line, .col = x.col, .file = x.file, .data = .{ .function_def = .{ .name = fname, .params = lam.params, .body = fb } } };
            v.defs.append(v.a, def) catch return;
            x.kind = .identifier;
            x.data = .{ .identifier = .{ .name = fname } };
        }
    };
    var v = V{ .a = a };
    for (program.data.program.body) |st| V.visit(&v, st);
    // The module code after the loop reads the same global.
    for (v.renames.items) |r| for (program.data.program.body) |st| renameIn(st, r.from, r.to);
    if (v.defs.items.len > 0) program.data.program.body = try std.mem.concat(a, *Node, &.{ v.defs.items, program.data.program.body });
}

/// Renames `from` to `to` in module code (reads, assignments, loop
/// variables), not inside functions or classes.
fn renameIn(n: *Node, from: []const u8, to: []const u8) void {
    const R = struct {
        from: []const u8,
        to: []const u8,
        fn go(r: *@This(), x: *Node) void {
            switch (x.kind) {
                .function_def, .class_def => return,
                .identifier => if (std.mem.eql(u8, x.data.identifier.name, r.from)) {
                    x.data.identifier.name = r.to;
                },
                .assign => if (x.data.assign.target_node == null and std.mem.eql(u8, x.data.assign.target, r.from)) {
                    x.data.assign.target = r.to;
                },
                .aug_assign => if (x.data.aug_assign.target_node == null and std.mem.eql(u8, x.data.aug_assign.target, r.from)) {
                    x.data.aug_assign.target = r.to;
                },
                .for_stmt => if (std.mem.eql(u8, x.data.for_stmt.var_name, r.from)) {
                    x.data.for_stmt.var_name = r.to;
                },
                else => {},
            }
            ast.forEachChild(x, r, go);
        }
    };
    var r = R{ .from = from, .to = to };
    R.go(&r, n);
}


/// Whether `st` binds the name anywhere (`ast.bindsName`).
pub fn bindsDeep(st: *Node, name: []const u8) bool {
    return ast.bindsName(&.{st}, name);
}


/// A function's annotations where the program can observe them (PEP 649):
/// each function of the module with annotations that is used as a value
/// gets, right after its `def`,
///
///     def __zy_annotate_f(format, /):      (its `__annotate__`: VALUE only)
///         d = {}
///         try: d["x"] = int                (each annotation, evaluated
///         except Exception: d["x"] = "int"  when asked; what cannot be,
///         ...                                 its text)
///         return d
///     __zy_annotate_bind(f, __zy_annotate_f)
///
/// which is `f.__annotate__ = __zy_annotate_f` only when code the program
/// runs reads functions' annotations (mono `annotationsObserved`: an
/// attribute read it walks, or the names `byName` reaches), else nothing;
/// and the runtime gives `f.__annotations__` from it (`__zy_fattr_get_opt`).
/// (A program that never names them anywhere gets none of this.)
pub fn annotateFunctions(a: std.mem.Allocator, program: *Node) !void {
    // Does the program name them at all? (Whether code it runs reads them is
    // mono's to say.)
    const Reads = struct {
        found: bool = false,
        fn visit(r: *@This(), n: *Node) void {
            if (r.found) return;
            const is = struct {
                fn f(s: []const u8) bool {
                    return std.mem.eql(u8, s, "__annotate__") or std.mem.eql(u8, s, "__annotations__");
                }
            }.f;
            switch (n.kind) {
                .member => if (is(n.data.member.name)) {
                    r.found = true;
                    return;
                },
                .string_literal => if (is(n.data.string_literal.value)) {
                    r.found = true;
                    return;
                },
                else => {},
            }
            ast.forEachChild(n, r, visit);
        }
    };
    var rd = Reads{};
    for (program.data.program.body) |st| Reads.visit(&rd, st);
    if (!rd.found) return;
    // The names used as values (not only called).
    const Vals = struct {
        a: std.mem.Allocator,
        names: std.StringHashMapUnmanaged(void) = .empty,
        // Attributes read as values (`C.m`, `obj.m` not called).
        members: std.StringHashMapUnmanaged(void) = .empty,
        fn visit(v: *@This(), n: *Node) void {
            switch (n.kind) {
                .identifier => v.names.put(v.a, n.data.identifier.name, {}) catch {},
                .member => v.members.put(v.a, n.data.member.name, {}) catch {},
                .call => {
                    const c = n.data.call;
                    if (c.callee.kind == .member) {
                        visit(v, c.callee.data.member.target);
                    } else if (c.callee.kind != .identifier) visit(v, c.callee);
                    for (c.args) |x| visit(v, x);
                    for (c.kwargs) |kw| visit(v, kw.value);
                    if (c.star_args) |x| visit(v, x);
                    if (c.star_kwargs) |x| visit(v, x);
                    return;
                },
                else => {},
            }
            ast.forEachChild(n, v, visit);
        }
    };
    var vals = Vals{ .a = a };
    for (program.data.program.body) |st| Vals.visit(&vals, st);
    var out = std.ArrayList(*Node).empty;
    for (program.data.program.body) |st| {
        // A method read as a value (`C.m`, or by its name in the class body:
        // `@show.register` takes the function itself): its `__annotate__`,
        // bound before the class statement, whose body may read it.
        if (st.kind == .class_def) for (st.data.class_def.methods) |m| if (m.kind == .function_def) {
            const fd = m.data.function_def;
            if (!vals.names.contains(fd.name) and !vals.members.contains(fd.name)) continue;
            var entries = std.ArrayList([2][]const u8).empty;
            for (fd.params) |prm| if (prm.type_annot) |an| try entries.append(a, .{ prm.name, an });
            if (fd.return_annot) |ra| try entries.append(a, .{ "return", ra });
            if (entries.items.len == 0) continue;
            const key = try std.fmt.allocPrint(a, "{s}__{s}", .{ st.data.class_def.name, fd.name });
            const target = try std.fmt.allocPrint(a, "{s}.{s}", .{ st.data.class_def.name, fd.name });
            const made = (try annotateDefs(a, key, target, entries.items, true)) orelse (try annotateDefs(a, key, target, entries.items, false)) orelse continue;
            try placeAt(a, made, m, &out);
        };
        try out.append(a, st);
        if (st.kind != .function_def) continue;
        const fd = st.data.function_def;
        if (!vals.names.contains(fd.name)) continue;
        var entries = std.ArrayList([2][]const u8).empty;
        for (fd.params) |prm| if (prm.type_annot) |an| try entries.append(a, .{ prm.name, an });
        if (fd.return_annot) |ra| try entries.append(a, .{ "return", ra });
        if (entries.items.len == 0) continue;
        const made = (try annotateDefs(a, fd.name, fd.name, entries.items, true)) orelse (try annotateDefs(a, fd.name, fd.name, entries.items, false)).?;
        try placeAt(a, made, st, &out);
    }
    program.data.program.body = out.items;
}

/// The statements `made`, at the place of `at`, added to `out`.
fn placeAt(a: std.mem.Allocator, made: []*Node, at: *Node, out: *std.ArrayList(*Node)) !void {
    {
        const st = at;
        for (made) |m| {
            const Pos = struct {
                at: *const Node,
                fn walk(pv: *@This(), x: *Node) void {
                    x.line = pv.at.line;
                    x.col = pv.at.col;
                    x.file = pv.at.file;
                    ast.forEachChild(x, pv, walk);
                }
            };
            var pos = Pos{ .at = st };
            Pos.walk(&pos, m);
            try out.append(a, m);
        }
    }
}

/// `C.__annotations__` read where `C` names a class of the program: the
/// dict of the class's own annotations in order, each evaluated (its text
/// when it does not evaluate), as CPython 3.14 gives it when it is read.
/// The read becomes a call of `__zy_annotate_cls_<C>()`, made here for each
/// class read so.
pub fn annotateClasses(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
    if (classes.count() == 0) return;
    const R = struct {
        a: std.mem.Allocator,
        classes: *std.StringHashMap(*Node),
        used: std.StringHashMapUnmanaged(void) = .empty,
        dyn_ann: bool = false,
        fn visit(r: *@This(), n: *Node) void {
            if (n.kind == .member and std.mem.eql(u8, n.data.member.name, "__annotations__") and n.data.member.target.kind == .identifier) {
                const cn = n.data.member.target.data.identifier.name;
                if (r.classes.contains(cn)) {
                    r.used.put(r.a, cn, {}) catch {};
                    const callee = r.a.create(Node) catch return;
                    callee.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = std.fmt.allocPrint(r.a, "__zy_annotate_cls_{s}", .{cn}) catch return } } };
                    n.* = .{ .kind = .call, .line = n.line, .col = n.col, .file = n.file, .data = .{ .call = .{ .callee = callee, .args = &.{} } } };
                    return;
                }
            }
            if ((n.kind == .member and (std.mem.eql(u8, n.data.member.name, "__annotations__") or std.mem.eql(u8, n.data.member.name, "__annotate__"))) or
                (n.kind == .string_literal and (std.mem.eql(u8, n.data.string_literal.value, "__annotations__") or std.mem.eql(u8, n.data.string_literal.value, "__annotate__"))))
            {
                r.dyn_ann = true;
            }
            ast.forEachChild(n, r, visit);
        }
    };
    var r = R{ .a = a, .classes = &classes };
    for (program.data.program.body) |st| R.visit(&r, st);
    // If annotations are inspected dynamically (e.g. `annotationlib.get_annotations(C)`
    // or `getattr(C, "__annotations__")`), generate `__zy_annotate_cls_<C>` for
    // every class that declares annotated attributes so `__zy_classown` can serve them.
    if (r.dyn_ann) {
        var cit = classes.iterator();
        while (cit.next()) |e| {
            const cd = e.value_ptr.*.data.class_def;
            for (cd.class_attrs) |ca| {
                if (ca.kind == .assign and ca.data.assign.target_node == null and ca.data.assign.type_annot != null) {
                    try r.used.put(a, e.key_ptr.*, {});
                    break;
                }
            }
        }
    }
    if (r.used.count() == 0) return;
    var extra = std.ArrayList(*Node).empty;
    var it = r.used.keyIterator();
    while (it.next()) |cn| {
        const cd = classes.get(cn.*).?.data.class_def;
        var src = std.ArrayList(u8).empty;
        try src.print(a, "def __zy_annotate_cls_{s}():\n    d = {{}}\n", .{cn.*});
        for (cd.class_attrs) |ca| {
            if (ca.kind != .assign or ca.data.assign.target_node != null) continue;
            const an = ca.data.assign.type_annot orelse continue;
            var lit = std.ArrayList(u8).empty;
            for (an) |ch| {
                if (ch == '\\' or ch == '"') try lit.append(a, '\\');
                try lit.append(a, ch);
            }
            try src.print(a, "    try:\n        d[\"{s}\"] = {s}\n    except Exception:\n        d[\"{s}\"] = \"{s}\"\n", .{ ca.data.assign.target, an, ca.data.assign.target, lit.items });
        }
        try src.appendSlice(a, "    return d\n");
        var lex = lexer.Lexer.init(a, src.items);
        const toks = lex.tokenize() catch continue;
        var p = parser.Parser.init(a, toks);
        const prog = p.parseProgram() catch continue;
        try extra.appendSlice(a, prog.data.program.body);
    }
    program.data.program.body = try std.mem.concat(a, *Node, &.{ program.data.program.body, extra.items });
}

/// The `__annotate__` of function `fname` and its binding, parsed; with
/// `eval` false (or when the annotations do not parse as expressions) the
/// texts. Null when they do not parse.
fn annotateDefs(a: std.mem.Allocator, fname: []const u8, target: []const u8, entries: []const [2][]const u8, eval: bool) !?[]*Node {
    var src = std.ArrayList(u8).empty;
    // (The texts as written, `Format.STRING`: an attribute of its own that
    // stdlib/annotationlib.py reads; `__annotate__(4)` itself raises
    // NotImplementedError, as CPython's compiled one.)
    var texts = std.ArrayList(u8).empty;
    for (entries) |e| {
        try texts.print(a, "\"{s}\": \"", .{e[0]});
        const tsrc = if (e[1].len >= 2 and ((e[1][0] == '"' and e[1][e[1].len - 1] == '"') or (e[1][0] == '\'' and e[1][e[1].len - 1] == '\'')))
            e[1][1 .. e[1].len - 1]
        else
            e[1];
        for (tsrc) |ch| {
            if (ch == '\\' or ch == '"') try texts.append(a, '\\');
            try texts.append(a, ch);
        }
        try texts.appendSlice(a, "\", ");
    }
    try src.print(a, "def __zy_annotate_{s}(format, /):\n    if format > 2:\n        raise NotImplementedError\n    d = {{}}\n", .{fname});
    for (entries) |e| {
        var lit = std.ArrayList(u8).empty;
        for (e[1]) |ch| {
            if (ch == '\\' or ch == '"') try lit.append(a, '\\');
            try lit.append(a, ch);
        }
        if (eval) {
            try src.print(a, "    try:\n        d[\"{s}\"] = {s}\n    except Exception:\n        d[\"{s}\"] = \"{s}\"\n", .{ e[0], e[1], e[0], lit.items });
        } else try src.print(a, "    d[\"{s}\"] = \"{s}\"\n", .{ e[0], lit.items });
    }
    try src.print(a, "    return d\n__zy_annotate_{s}.__zy_texts__ = {{{s}}}\n__zy_annotate_bind({s}, __zy_annotate_{s})\n", .{ fname, texts.items, target, fname });
    var lex = lexer.Lexer.init(a, src.items);
    const toks = lex.tokenize() catch return null;
    var p = parser.Parser.init(a, toks);
    const prog = p.parseProgram() catch return null;
    return prog.data.program.body;
}

/// `next(it, default)`: the helper mono calls in its place when `it` is an
/// object of a class of the program (its `__next__`, the default on
/// StopIteration), defined when the program has such a call.
/// `zip(g, ...)` / `enumerate(g)` with a generator among what they take
/// step it as they are stepped, as Python's iterators do (an endless one
/// has no end to reach first): the generators mono calls in their place
/// (`walkCallExpr`), defined when the program calls `zip` or `enumerate`.
pub fn lazyIterHelpers(a: std.mem.Allocator, program: *Node) !void {
    const F = struct {
        found: bool = false,
        fn visit(f: *@This(), n: *Node) void {
            if (f.found) return;
            if (n.kind == .call and n.data.call.callee.kind == .identifier and
                (std.mem.eql(u8, n.data.call.callee.data.identifier.name, "zip") or std.mem.eql(u8, n.data.call.callee.data.identifier.name, "enumerate")))
            {
                f.found = true;
                return;
            }
            ast.forEachChild(n, f, visit);
        }
    };
    var f = F{};
    for (program.data.program.body) |st| F.visit(&f, st);
    if (!f.found) return;
    const src =
        \\def __zy_zipgen2(a, b):
        \\    ib = iter(b)
        \\    for x in a:
        \\        try:
        \\            y = next(ib)
        \\        except StopIteration:
        \\            return
        \\        yield (x, y)
        \\def __zy_zipgen3(a, b, c):
        \\    ib = iter(b)
        \\    ic = iter(c)
        \\    for x in a:
        \\        try:
        \\            y = next(ib)
        \\            z = next(ic)
        \\        except StopIteration:
        \\            return
        \\        yield (x, y, z)
        \\def __zy_enumgen(a, start=0):
        \\    n = start
        \\    for x in a:
        \\        yield (n, x)
        \\        n += 1
        \\
    ;
    var lex = lexer.Lexer.init(a, src);
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const extra = try p.parseProgram();
    for (extra.data.program.body) |st| if (st.kind == .function_def) {
        const fnm = st.data.function_def.name;
        if (std.mem.startsWith(u8, fnm, "__zy_zipgen")) st.data.function_def.py_gen_type = "zip";
        if (std.mem.eql(u8, fnm, "__zy_enumgen")) st.data.function_def.py_gen_type = "enumerate";
    };
    program.data.program.body = try std.mem.concat(a, *Node, &.{ extra.data.program.body, program.data.program.body });
}

pub fn nextDefaultHelper(a: std.mem.Allocator, program: *Node) !void {
    for (program.data.program.body) |st| if (st.kind == .function_def and std.mem.eql(u8, st.data.function_def.name, "next")) return;
    const F = struct {
        found: bool = false,
        fn visit(f: *@This(), n: *Node) void {
            if (f.found) return;
            if (n.kind == .call and n.data.call.callee.kind == .identifier and n.data.call.args.len == 2 and
                std.mem.eql(u8, n.data.call.callee.data.identifier.name, "next"))
            {
                f.found = true;
                return;
            }
            ast.forEachChild(n, f, visit);
        }
    };
    var f = F{};
    for (program.data.program.body) |st| F.visit(&f, st);
    if (!f.found) return;
    const src = "def __zy_next_or(it, default):\n    try:\n        return it.__next__()\n    except StopIteration:\n        return default\n";
    var lex = lexer.Lexer.init(a, src);
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const extra = try p.parseProgram();
    program.data.program.body = try std.mem.concat(a, *Node, &.{ extra.data.program.body, program.data.program.body });
}

/// A builtin function used as a value — passed to a function or method
/// (`apply(abs, x)`, `partial(int, base=2)`), stored in a collection
/// (`[len, repr]`), assigned (`f = len`) or returned — becomes a module-level
/// wrapper `zy___bi_<name>` that calls it, so it is an ordinary function
/// value. The positions with their own handling (`key=`, `map`, `filter`,
/// `reduce`...) are left to `callableValues`. A name the program rebinds
/// (globally or in an enclosing function) is not the builtin and is left as
/// is. `int`, `str`, `float` and `bool` are also types (`isinstance(x, int)`,
/// `defaultdict(int)`), so they are only wrapped as arguments of the
/// program's own functions and of `functools.partial`.
pub fn builtinValues(a: std.mem.Allocator, program: *Node) !void {
    var user = std.StringHashMap(void).init(a);
    for (program.data.program.body) |st| switch (st.kind) {
        .function_def => try user.put(st.data.function_def.name, {}),
        .class_def => try user.put(st.data.class_def.name, {}),
        .assign => if (st.data.assign.target_node == null) try user.put(st.data.assign.target, {}),
        else => {},
    };
    const V = struct {
        const Self = @This();
        a: std.mem.Allocator,
        user: *std.StringHashMap(void),
        scopes: std.ArrayList(*Node) = .empty,
        used: std.ArrayList([]const u8) = .empty,
        st_used: std.ArrayList([]const u8) = .empty,
        fn inList(list: []const []const u8, name: []const u8) bool {
            for (list) |x| if (std.mem.eql(u8, x, name)) return true;
            return false;
        }
        fn shadowed(v: *Self, name: []const u8) bool {
            for (v.scopes.items) |s| switch (s.kind) {
                .function_def => {
                    for (s.data.function_def.params) |p| if (std.mem.eql(u8, p.name, name)) return true;
                    for (s.data.function_def.body) |st| if (bindsDeep(st, name)) return true;
                },
                .lambda_expr => for (s.data.lambda_expr.params) |p| if (std.mem.eql(u8, p.name, name)) return true,
                else => {},
            };
            return false;
        }
        /// `str.strip`, `list.append` taken as values: a lambda over the
        /// receiver (`lambda s, a=None: s.strip(a)`).
        fn unboundMethod(v: *Self, slot: **Node) void {
            const n = slot.*;
            if (n.kind == .member and (v.user.contains(n.data.member.target.data.identifier.name) or v.shadowed(n.data.member.target.data.identifier.name))) return;
            if (unboundLambda(v.a, n)) |lam| slot.* = lam;
        }
        /// A builtin function's name as a value (not shadowed).
        fn swapBuiltinFn(v: *Self, slot: **Node) void {
            const n = slot.*;
            if (n.kind != .identifier) return;
            const nm = n.data.identifier.name;
            if (!pybuiltins.isFunction(nm) or v.user.contains(nm) or v.shadowed(nm)) return;
            const fresh = v.a.create(Node) catch return;
            fresh.* = n.*;
            fresh.data = .{ .identifier = .{ .name = std.fmt.allocPrint(v.a, "zy___bi_{s}", .{nm}) catch return } };
            slot.* = fresh;
            if (!inList(v.used.items, nm)) v.used.append(v.a, nm) catch {};
        }
        fn swap(v: *Self, slot: **Node, allow_types: bool) void {
            const n = slot.*;
            // (`random.random if seed is None else r.random`: each branch is
            // the value.)
            if (n.kind == .if_expr) {
                v.swap(&n.data.if_expr.then_val, allow_types);
                v.swap(&n.data.if_expr.else_val, allow_types);
                return;
            }
            if (n.kind == .member and n.data.member.target.kind == .identifier) return v.unboundMethod(slot);
            if (n.kind != .identifier) return;
            if (std.mem.startsWith(u8, n.data.identifier.name, "__zy_str_") or std.mem.startsWith(u8, n.data.identifier.name, "__zy_bytes_")) {
                v.unboundMethod(slot);
                if (slot.* != n) return;
            }
            const nm = n.data.identifier.name;
            if (v.user.contains(nm)) return;
            // Una función del runtime como valor (`timer=time.perf_counter`):
            // un envoltorio con sus parámetros. (A type of `collections` is
            // its class object: mono `walkIdentifierExpr`.)
            if (@import("../mono/collections.zig").which(nm) != null) return;
            if (@import("../stdlib/mod.zig").findSymbol(nm)) |mem| if (mem.args != null) if (!mem.attr and mem.value == null and !v.shadowed(nm)) {
                const fresh = v.a.create(Node) catch return;
                fresh.* = n.*;
                fresh.data = .{ .identifier = .{ .name = std.fmt.allocPrint(v.a, "zy___st_{s}", .{nm}) catch return } };
                slot.* = fresh;
                if (!inList(v.st_used.items, nm)) v.st_used.append(v.a, nm) catch {};
                return;
            };
            // (A type, `int`, is its type object: it is called as one.)
            if (!pybuiltins.isFunction(nm)) return;
            if (v.shadowed(nm)) return;
            const fresh = v.a.create(Node) catch return;
            fresh.* = n.*;
            fresh.data = .{ .identifier = .{ .name = std.fmt.allocPrint(v.a, "zy___bi_{s}", .{nm}) catch return } };
            slot.* = fresh;
            if (!inList(v.used.items, nm)) v.used.append(v.a, nm) catch {};
        }
        fn visit(v: *Self, n: *Node) void {
            const scope = n.kind == .function_def or n.kind == .lambda_expr;
            if (scope) v.scopes.append(v.a, n) catch return;
            ast.forEachChild(n, v, visit);
            if (scope) _ = v.scopes.pop();
            // `int.__name__` (the linker spells it `__zy_int___name__`).
            if (n.kind == .identifier and std.mem.startsWith(u8, n.data.identifier.name, "__zy_") and
                std.mem.endsWith(u8, n.data.identifier.name, "___name__"))
            {
                const nm = n.data.identifier.name;
                if (nm.len > "__zy_".len + "___name__".len) {
                    const tn = nm["__zy_".len .. nm.len - "___name__".len];
                    n.kind = .string_literal;
                    n.data = .{ .string_literal = .{ .value = tn } };
                    return;
                }
            }
            // `int.__name__`: the type's name.
            if (n.kind == .member and std.mem.eql(u8, n.data.member.name, "__name__") and n.data.member.target.kind == .identifier) {
                const tn = n.data.member.target.data.identifier.name;
                if (!v.user.contains(tn) and !v.shadowed(tn) and pybuiltins.has(tn)) {
                    n.kind = .string_literal;
                    n.data = .{ .string_literal = .{ .value = tn } };
                    return;
                }
            }
            switch (n.kind) {
                .call => {
                    const c = &n.data.call;
                    const own = switch (c.callee.kind) {
                        .identifier => v.user.contains(c.callee.data.identifier.name) or
                            std.mem.eql(u8, c.callee.data.identifier.name, "zy_functools__partial"),
                        else => false,
                    };
                    // `C[int]` (`C.__class_getitem__(int)`) passes the type itself.
                    const cgi = c.callee.kind == .member and std.mem.eql(u8, c.callee.data.member.name, "__class_getitem__");
                    // A method of a class of the program (`C.check(int)`).
                    const cls_call = c.callee.kind == .member and c.callee.data.member.target.kind == .identifier and
                        v.user.contains(c.callee.data.member.target.data.identifier.name);
                    // Every argument is a value; the classes (`int`) are also
                    // types, wrapped only where a callable is expected.
                    const as_callable = own or cgi or cls_call;
                    if (own or c.callee.kind == .member) {
                        for (c.args) |*arg| v.swap(arg, as_callable);
                        for (c.kwargs) |*kw| v.swap(&kw.value, as_callable or (c.callee.kind == .member and !std.mem.eql(u8, kw.name, "key")));
                    } else {
                        // A builtin's arguments (`map(iter, xs)`): a builtin
                        // function is a value like any other; the types and
                        // the runtime's names keep their own meaning there
                        // (`isinstance(x, deque)`), except a runtime function
                        // mapped or used as a key (`map(os.fspath, xs)`).
                        for (c.args) |*arg| v.swapBuiltinFn(arg);
                        for (c.kwargs) |*kw| v.swapBuiltinFn(&kw.value);
                        if (c.callee.kind == .identifier and c.args.len >= 1 and c.args[0].kind == .identifier and
                            (std.mem.eql(u8, c.callee.data.identifier.name, "map") or std.mem.eql(u8, c.callee.data.identifier.name, "filter")) and
                            @import("../stdlib/mod.zig").findSymbol(c.args[0].data.identifier.name) != null)
                            v.swap(&c.args[0], false);
                        for (c.kwargs) |*kw| {
                            if (std.mem.eql(u8, kw.name, "key") and kw.value.kind == .identifier and
                                @import("../stdlib/mod.zig").findSymbol(kw.value.data.identifier.name) != null)
                                v.swap(&kw.value, false);
                        }
                    }
                },
                .list => for (n.data.list.elements) |*e| v.swap(e, false),
                .tuple => for (n.data.tuple.elements) |*e| v.swap(e, false),
                // `for t in (int, float): t(x)`: the types are callables.
                .for_stmt => {
                    const it = n.data.for_stmt.iter;
                    const elems: []*Node = switch (it.kind) {
                        .tuple => it.data.tuple.elements,
                        .list => it.data.list.elements,
                        else => &.{},
                    };
                    for (elems) |*e| v.swap(e, true);
                },
                .set => for (n.data.set.elements) |*e| v.swap(e, false),
                .dict => for (n.data.dict.entries) |*e| v.swap(&e.value, false),
                .assign => v.swap(&n.data.assign.value, false),
                .function_def => for (n.data.function_def.params) |*p| if (p.default) |*d| v.swap(d, false),
                .return_stmt => if (n.data.return_stmt.value) |*rv| v.swap(rv, false),
                else => {},
            }
        }
    };
    var v = V{ .a = a, .user = &user };
    for (program.data.program.body) |st| v.visit(st);
    if (v.used.items.len == 0 and v.st_used.items.len == 0) return;
    var src = std.ArrayList(u8).empty;
    // A runtime function as a value: a function with its parameters. Those
    // all required and positional are the wrapper's own (by their names);
    // any other signature (defaults, keyword-only, `*args`) is passed on as
    // it comes, `f(*args, **kwargs)`, and bound when it runs by the same
    // rule as a call (codegen/call/native_args.zig).
    for (v.st_used.items) |sym| {
        const mem = @import("../stdlib/mod.zig").findSymbol(sym).?;
        const n = mem.args.?.len;
        var plain = !mem.vararg and mem.kw_only == 0;
        for (mem.defaults) |d| if (d.len > 0) {
            plain = false;
        };
        if (!plain) {
            try src.print(a, "def zy___st_{s}(*args, **kwargs):\n    return {s}(*args, **kwargs)\n", .{ sym, sym });
            continue;
        }
        try src.print(a, "def zy___st_{s}(", .{sym});
        for (0..n) |i| {
            if (i < mem.arg_names.len) try src.print(a, "{s}{s}", .{ if (i > 0) ", " else "", mem.arg_names[i] }) else try src.print(a, "{s}a{d}", .{ if (i > 0) ", " else "", i });
            // `/` after the positional-only ones.
            if (i + 1 == mem.pos_only) try src.appendSlice(a, ", /");
        }
        try src.print(a, "):\n    return {s}(", .{sym});
        for (0..n) |i| {
            if (i < mem.arg_names.len) try src.print(a, "{s}{s}", .{ if (i > 0) ", " else "", mem.arg_names[i] }) else try src.print(a, "{s}a{d}", .{ if (i > 0) ", " else "", i });
        }
        try src.appendSlice(a, ")\n");
    }
    for (v.used.items) |nm| {
        if (std.mem.eql(u8, nm, "int")) {
            try src.appendSlice(a, "def zy___bi_int(x, base=None):\n    if base is None:\n        return int(x)\n    return int(x, base)\n");
        } else if (pybuiltins.find(nm).?.wrapper) |w| {
            try src.print(a, "def zy___bi_{s}({s}", .{ nm, w });
        } else {
            try src.print(a, "def zy___bi_{s}(x):\n    return {s}(x)\n", .{ nm, nm });
        }
    }
    var lex = lexer.Lexer.init(a, src.items);
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const extra = try p.parseProgram();
    program.data.program.body = try std.mem.concat(a, *Node, &.{ extra.data.program.body, program.data.program.body });
}


/// `functools.partial(F, A0, ..., K=V, ...)` as a function:
///
///     def p(*__zy_pr, __zy_pa0=A0, ..., K=V, ..., **__zy_pk):
///         return F(__zy_pa0, ..., *__zy_pr, K=K, ..., **__zy_pk)
///
/// The fixed values are defaults, so they are evaluated once, when the
/// partial is made, and a keyword given at the call replaces the fixed one,
/// as with `partial`. `p = partial(...)` (assigned once in its scope) becomes
/// that `def p`; a `partial(...)` anywhere else whose fixed values are
/// constants becomes a module-level `def`. `F` is a name or `name.attr`.
pub fn partialDefs(a: std.mem.Allocator, program: *Node) !void {
    const P = struct {
        const Self = @This();
        a: std.mem.Allocator,
        funcs: *std.StringHashMap(*Node),
        lifted: std.ArrayList(*Node) = .empty,
        n: usize = 0,
        fn isPartial(n: *Node) bool {
            if (n.kind != .call) return false;
            const c = n.data.call;
            if (c.callee.kind != .identifier or !std.mem.eql(u8, c.callee.data.identifier.name, "zy_functools__partial")) return false;
            if (c.args.len == 0 or c.star_args != null or c.star_kwargs != null) return false;
            const f = c.args[0];
            return f.kind == .identifier or (f.kind == .member and f.data.member.target.kind == .identifier);
        }
        fn constant(n: *Node) bool {
            return switch (n.kind) {
                .int_literal, .float_literal, .string_literal, .bool_literal, .none_literal => true,
                .unary_op => constant(n.data.unary_op.operand),
                .tuple => for (n.data.tuple.elements) |e| {
                    if (!constant(e)) break false;
                } else true,
                else => false,
            };
        }
        fn mk(s: *Self, at: *Node, kind: ast.NodeKind, data: Node.Data) !*Node {
            const x = try s.a.create(Node);
            x.* = .{ .kind = kind, .data = data, .line = at.line, .col = at.col, .file = at.file };
            return x;
        }
        fn ident(s: *Self, at: *Node, name: []const u8) !*Node {
            return s.mk(at, .identifier, .{ .identifier = .{ .name = name } });
        }
        /// The `def name(...)` equivalent to the partial call `call`.
        /// With `F` a module function without `*args`/`**kwargs`, the partial
        /// has F's remaining parameters:
        ///
        ///     def p(b, c=0, *, K=V): return F(A0, b, c, K=K)
        ///
        /// so it takes exactly the arguments `F` would, with their types.
        fn explicitDef(s: *Self, call: *Node, name: []const u8) !?*Node {
            const c = call.data.call;
            if (c.args[0].kind != .identifier) return null;
            const fnode = s.funcs.get(c.args[0].data.identifier.name) orelse return null;
            const fps = fnode.data.function_def.params;
            for (fps) |p| if (p.is_vararg or p.is_kwarg) return null;
            const fixed = c.args[1..];
            if (fixed.len > fps.len) return null;
            var params = std.ArrayList(ast.Param).empty;
            var args = std.ArrayList(*Node).empty;
            var kws = std.ArrayList(ast.KwArg).empty;
            // The fixed values go straight into the call: they are constants
            // or the temporaries that hold them (see `body`).
            for (fixed) |x| try args.append(s.a, try clone.node(s.a, x));
            // Remaining positional parameters, then the keyword-fixed ones.
            var rest_kw = std.ArrayList(ast.Param).empty;
            for (fps[fixed.len..]) |p| {
                var kfix: ?*Node = null;
                for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, p.name)) {
                    kfix = kw.value;
                };
                if (kfix) |v| {
                    try kws.append(s.a, .{ .name = p.name, .value = try clone.node(s.a, v) });
                    continue;
                }
                var np = p;
                if (p.default) |d| np.default = try clone.node(s.a, d);
                try params.append(s.a, np);
                if (p.kw_only) {
                    try kws.append(s.a, .{ .name = p.name, .value = try s.ident(call, p.name) });
                } else try args.append(s.a, try s.ident(call, p.name));
            }
            // Keywords naming no parameter of F: an error in Python too.
            for (c.kwargs) |kw| {
                var known = false;
                for (fps) |p| if (std.mem.eql(u8, p.name, kw.name)) {
                    known = true;
                };
                if (!known) return null;
            }
            _ = &rest_kw;
            const inner = try s.mk(call, .call, .{ .call = .{ .callee = try clone.node(s.a, c.args[0]), .args = args.items, .kwargs = kws.items } });
            const ret = try s.mk(call, .return_stmt, .{ .return_stmt = .{ .value = inner } });
            const fb = try s.a.alloc(*Node, 1);
            fb[0] = ret;
            return try s.mk(call, .function_def, .{ .function_def = .{ .name = name, .params = params.items, .body = fb } });
        }
        fn def(s: *Self, call: *Node, name: []const u8) !*Node {
            if (try s.explicitDef(call, name)) |d| return d;
            const c = call.data.call;
            const fixed = c.args[1..];
            var params = try s.a.alloc(ast.Param, fixed.len + c.kwargs.len + 2);
            params[0] = .{ .name = "__zy_pr", .is_vararg = true };
            var args = try s.a.alloc(*Node, fixed.len);
            for (fixed, 0..) |x, i| {
                const pn = try std.fmt.allocPrint(s.a, "__zy_pa{d}", .{i});
                params[1 + i] = .{ .name = pn, .default = x, .kw_only = true };
                args[i] = try s.ident(call, pn);
            }
            var kws = try s.a.alloc(ast.KwArg, c.kwargs.len);
            for (c.kwargs, 0..) |kw, i| {
                params[1 + fixed.len + i] = .{ .name = kw.name, .default = kw.value, .kw_only = true };
                kws[i] = .{ .name = kw.name, .value = try s.ident(call, kw.name) };
            }
            params[params.len - 1] = .{ .name = "__zy_pk", .is_kwarg = true };
            const inner = try s.mk(call, .call, .{ .call = .{
                .callee = try clone.node(s.a, c.args[0]),
                .args = args,
                .kwargs = kws,
                .star_args = try s.ident(call, "__zy_pr"),
                .star_kwargs = try s.ident(call, "__zy_pk"),
            } });
            const ret = try s.mk(call, .return_stmt, .{ .return_stmt = .{ .value = inner } });
            const fb = try s.a.alloc(*Node, 1);
            fb[0] = ret;
            return s.mk(call, .function_def, .{ .function_def = .{ .name = name, .params = params, .body = fb } });
        }
        /// A direct call `p(args, k=v)` of a partial `p` becomes the call
        /// itself, `F(fixed..., args, fixed_kw..., k=v)`, so its types are
        /// exactly those of `F` (a call-site keyword replaces a fixed one).
        const Inline = struct {
            s: *Self,
            name: []const u8,
            call: ast.Call, // the rewritten `partial(...)`: fixed values are names
            fn go(in: *@This(), n: *Node) void {
                ast.forEachChild(n, in, go);
                if (n.kind != .call) return;
                const c = n.data.call;
                if (c.callee.kind != .identifier or !std.mem.eql(u8, c.callee.data.identifier.name, in.name)) return;
                const fixed = in.call.args[1..];
                const args = std.mem.concat(in.s.a, *Node, &.{ fixed, c.args }) catch return;
                var kws = std.ArrayList(ast.KwArg).empty;
                for (in.call.kwargs) |kw| {
                    var over = false;
                    for (c.kwargs) |ck| if (std.mem.eql(u8, ck.name, kw.name)) {
                        over = true;
                    };
                    if (!over) kws.append(in.s.a, kw) catch return;
                }
                kws.appendSlice(in.s.a, c.kwargs) catch return;
                n.data.call.callee = clone.node(in.s.a, in.call.args[0]) catch return;
                n.data.call.args = args;
                n.data.call.kwargs = kws.items;
            }
        };
        /// `p = partial(...)` statements of a body, assigned once there.
        fn body(s: *Self, bp: *[]*Node) void {
            var i: usize = 0;
            while (i < bp.len) : (i +%= 1) {
                const st = bp.*[i];
                switch (st.kind) {
                    .function_def => s.body(&st.data.function_def.body),
                    .class_def => for (st.data.class_def.methods) |m| {
                        if (m.kind == .function_def) s.body(&m.data.function_def.body);
                    },
                    else => {},
                }
                if (st.kind != .assign) continue;
                const asg = st.data.assign;
                if (asg.target_node != null or asg.extra_targets.len != 0 or asg.target.len == 0) continue;
                if (!isPartial(asg.value)) continue;
                var cnt: u32 = 0;
                for (bp.*) |x| cnt += InlineTemps.binds(x, asg.target);
                if (cnt != 1) continue;
                // Fixed values that are not constants are evaluated once, here,
                // into temporaries (as `partial` evaluates them once).
                var pre = std.ArrayList(*Node).empty;
                const c = &asg.value.data.call;
                for (c.args[1..], 1..) |x, k| {
                    if (constant(x)) continue;
                    s.n += 1;
                    const tn = std.fmt.allocPrint(s.a, "__zy_pv{d}", .{s.n}) catch return;
                    const t = s.mk(st, .assign, .{ .assign = .{ .target = tn, .value = x } }) catch return;
                    pre.append(s.a, t) catch return;
                    c.args[k] = s.ident(st, tn) catch return;
                }
                for (c.kwargs) |*kw| {
                    if (constant(kw.value)) continue;
                    s.n += 1;
                    const tn = std.fmt.allocPrint(s.a, "__zy_pv{d}", .{s.n}) catch return;
                    const t = s.mk(st, .assign, .{ .assign = .{ .target = tn, .value = kw.value } }) catch return;
                    pre.append(s.a, t) catch return;
                    kw.value = s.ident(st, tn) catch return;
                }
                // Direct calls in the statements that follow.
                var in = Inline{ .s = s, .name = asg.target, .call = c.* };
                for (bp.*[i + 1 ..]) |rest| Inline.go(&in, rest);
                // The function itself, for every other use (`map(p, xs)`).
                var used = false;
                for (bp.*[i + 1 ..]) |rest| {
                    if (mentions(rest, asg.target)) used = true;
                }
                if (used) {
                    const d = s.def(asg.value, asg.target) catch continue;
                    d.line = st.line;
                    pre.append(s.a, d) catch return;
                }
                if (pre.items.len == 0) {
                    bp.* = std.mem.concat(s.a, *Node, &.{ bp.*[0..i], bp.*[i + 1 ..] }) catch return;
                    i -%= 1;
                    continue;
                }
                bp.* = std.mem.concat(s.a, *Node, &.{ bp.*[0..i], pre.items, bp.*[i + 1 ..] }) catch return;
                i += pre.items.len - 1;
            }
        }
        /// Any other `partial(...)` with constant fixed values.
        fn visit(s: *Self, n: *Node) void {
            // `partial(F, a)(b)`: the call itself, `F(a, b)`.
            if (n.kind == .call and isPartial(n.data.call.callee)) {
                var in = Inline{ .s = s, .name = "", .call = n.data.call.callee.data.call };
                const tmp = clone.node(s.a, n) catch return;
                tmp.data.call.callee = s.ident(n, "") catch return;
                Inline.go(&in, tmp);
                n.* = tmp.*;
            }
            ast.forEachChild(n, s, visit);
            if (!isPartial(n)) return;
            const c = n.data.call;
            for (c.args[1..]) |x| if (!constant(x)) return;
            for (c.kwargs) |kw| if (!constant(kw.value)) return;
            s.n += 1;
            const name = std.fmt.allocPrint(s.a, "zy___partial{d}", .{s.n}) catch return;
            const d = s.def(n, name) catch return;
            s.lifted.append(s.a, d) catch return;
            n.kind = .identifier;
            n.data = .{ .identifier = .{ .name = name } };
        }
    };
    var funcs = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .function_def) try funcs.put(st.data.function_def.name, st);
    var s = P{ .a = a, .funcs = &funcs };
    s.body(&program.data.program.body);
    for (program.data.program.body) |st| s.visit(st);
    if (s.lifted.items.len > 0) program.data.program.body = try std.mem.concat(a, *Node, &.{ s.lifted.items, program.data.program.body });
}


/// `f(a=1)` where `a` is positional-only (`def f(a, /)`) and `f` has no
/// `**kwargs` to take it: CPython raises `TypeError` when the call runs, so
/// the call becomes a call to a function that raises it.
/// The TypeError message of a call that cannot bind to `fd`'s parameters
/// (CPython's wording), or null when it binds (or depends on `*a`/`**k`).
fn callError(a: std.mem.Allocator, fd: ast.FunctionDef, c: ast.Call, shown: []const u8) !?[]const u8 {
    var has_kwarg = false;
    var has_vararg = false;
    for (fd.params) |p| {
        if (p.is_kwarg) has_kwarg = true;
        if (p.is_vararg) has_vararg = true;
    }
    // Keywords for positional-only parameters (a `**kw` takes them).
    if (!has_kwarg) {
        var bad = std.ArrayList(u8).empty;
        for (c.kwargs) |kw| for (fd.params) |p| {
            if (p.pos_only and std.mem.eql(u8, p.name, kw.name)) {
                if (bad.items.len > 0) try bad.appendSlice(a, ", ");
                try bad.appendSlice(a, kw.name);
            }
        };
        if (bad.items.len > 0) return try std.fmt.allocPrint(a, "{s}() got some positional-only arguments passed as keyword arguments: '{s}'", .{ shown, bad.items });
    }
    if (c.star_args != null or c.star_kwargs != null or fd.decorators.len > 0 or std.mem.startsWith(u8, fd.name, "__zy")) return null;
    var npos: usize = 0;
    var nreq: usize = 0;
    for (fd.params) |p| if (!p.is_vararg and !p.is_kwarg and !p.kw_only) {
        npos += 1;
        if (p.default == null) nreq += 1;
    };
    if (c.args.len > npos and !has_vararg) {
        const range = if (nreq == npos) try std.fmt.allocPrint(a, "{d}", .{npos}) else try std.fmt.allocPrint(a, "from {d} to {d}", .{ nreq, npos });
        return try std.fmt.allocPrint(a, "{s}() takes {s} positional argument{s} but {d} {s} given", .{ shown, range, if (npos == 1) "" else "s", c.args.len, if (c.args.len == 1) "was" else "were" });
    }
    for (c.kwargs) |kw| {
        var known = false;
        var pi: usize = 0;
        for (fd.params) |p| {
            if (p.is_vararg or p.is_kwarg) continue;
            if (std.mem.eql(u8, p.name, kw.name) and !p.pos_only) {
                known = true;
                if (!p.kw_only and pi < c.args.len) return try std.fmt.allocPrint(a, "{s}() got multiple values for argument '{s}'", .{ shown, kw.name });
            }
            if (!p.kw_only) pi += 1;
        }
        if (!known and !has_kwarg) return try std.fmt.allocPrint(a, "{s}() got an unexpected keyword argument '{s}'", .{ shown, kw.name });
    }
    // Required parameters that nothing gives.
    for ([_]bool{ false, true }) |kwo| {
        var missing = std.ArrayList([]const u8).empty;
        var pi: usize = 0;
        for (fd.params) |p| {
            if (p.is_vararg or p.is_kwarg) continue;
            if (p.kw_only != kwo) {
                if (!p.kw_only) pi += 1;
                continue;
            }
            const by_pos = !p.kw_only and pi < c.args.len;
            if (!p.kw_only) pi += 1;
            if (by_pos or p.default != null) continue;
            var by_kw = false;
            for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, p.name)) {
                by_kw = true;
            };
            if (!by_kw) try missing.append(a, p.name);
        }
        if (missing.items.len == 0) continue;
        var names = std.ArrayList(u8).empty;
        for (missing.items, 0..) |m, i| {
            if (i > 0) try names.appendSlice(a, if (i + 1 == missing.items.len) (if (missing.items.len > 2) ", and " else " and ") else ", ");
            try names.print(a, "'{s}'", .{m});
        }
        return try std.fmt.allocPrint(a, "{s}() missing {d} required {s} argument{s}: {s}", .{ shown, missing.items.len, if (kwo) "keyword-only" else "positional", if (missing.items.len == 1) "" else "s", names.items });
    }
    return null;
}

/// `None + 1` (literal operands, one of them None): the TypeError it raises,
/// through a function that raises it.
pub fn noneOperands(a: std.mem.Allocator, program: *Node) !void {
    const V = struct {
        a: std.mem.Allocator,
        src: std.ArrayList(u8) = .empty,
        n: usize = 0,
        fn tname(x: *Node) ?[]const u8 {
            return switch (x.kind) {
                .none_literal => "NoneType",
                .int_literal => "int",
                .float_literal => "float",
                .string_literal => "str",
                .bool_literal => "bool",
                else => null,
            };
        }
        fn go(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, go);
            if (n.kind != .binary_op) return;
            const b = n.data.binary_op;
            if (b.left.kind != .none_literal and b.right.kind != .none_literal) return;
            // (`"%d" % None`: a format and its value, not an operation.)
            if (b.op == .mod and b.left.kind == .string_literal) return;
            const sym: []const u8 = switch (b.op) {
                .add => "+", .sub => "-", .mul => "*", .div => "/", .floordiv => "//", .mod => "%", .pow => "** or pow()",
                .bit_and => "&", .bit_or => "|", .bit_xor => "^", .bit_lshift => "<<", .bit_rshift => ">>",
                .lt => "<", .gt => ">", .le => "<=", .ge => ">=",
                else => return,
            };
            const lt = tname(b.left) orelse return;
            const rt = tname(b.right) orelse return;
            const cmp = b.op == .lt or b.op == .gt or b.op == .le or b.op == .ge;
            v.n += 1;
            const fname = std.fmt.allocPrint(v.a, "__zy_noneop{d}", .{v.n}) catch return;
            if (cmp) {
                v.src.print(v.a, "def {s}():\n    raise TypeError(\"'{s}' not supported between instances of '{s}' and '{s}'\")\n", .{ fname, sym, lt, rt }) catch return;
            } else {
                v.src.print(v.a, "def {s}():\n    raise TypeError(\"unsupported operand type(s) for {s}: '{s}' and '{s}'\")\n", .{ fname, sym, lt, rt }) catch return;
            }
            const callee = v.a.create(Node) catch return;
            callee.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = fname } } };
            n.* = .{ .kind = .call, .line = n.line, .col = n.col, .file = n.file, .data = .{ .call = .{ .callee = callee, .args = &.{} } } };
        }
    };
    var v = V{ .a = a };
    for (program.data.program.body) |st| V.go(&v, st);
    if (v.n == 0) return;
    var lex = lexer.Lexer.init(a, v.src.items);
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const extra = try p.parseProgram();
    program.data.program.body = try std.mem.concat(a, *Node, &.{ extra.data.program.body, program.data.program.body });
}

pub fn posOnlyKwargs(a: std.mem.Allocator, program: *Node) !void {
    var funcs = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .function_def) try funcs.put(st.data.function_def.name, st);
    // A name bound again anywhere (`f = mk()`, a parameter `f`, another
    // `def f`) may not be that function where it is called.
    const Rebound = struct {
        funcs: *std.StringHashMap(*Node),
        fn drop(r: *@This(), name: []const u8) void {
            _ = r.funcs.remove(name);
        }
        fn visit(r: *@This(), n: *Node) void {
            switch (n.kind) {
                .assign => r.drop(n.data.assign.target),
                .tuple_unpack => for (n.data.tuple_unpack.targets) |t| r.drop(t),
                .for_stmt => r.drop(n.data.for_stmt.var_name),
                .function_def => {
                    for (n.data.function_def.params) |p| r.drop(p.name);
                    if (r.funcs.get(n.data.function_def.name)) |f| if (f != n) r.drop(n.data.function_def.name);
                },
                .lambda_expr => for (n.data.lambda_expr.params) |p| r.drop(p.name),
                else => {},
            }
            ast.forEachChild(n, r, visit);
        }
    };
    var rb = Rebound{ .funcs = &funcs };
    for (program.data.program.body) |st| Rebound.visit(&rb, st);
    const V = struct {
        a: std.mem.Allocator,
        funcs: *std.StringHashMap(*Node),
        src: std.ArrayList(u8) = .empty,
        n: usize = 0,
        fn go(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, go);
            if (n.kind != .call or n.data.call.callee.kind != .identifier) return;
            const c = n.data.call;
            const fnode = v.funcs.get(c.callee.data.identifier.name) orelse return;
            const fd = fnode.data.function_def;
            const shown = ast.displayName(if (std.mem.lastIndexOf(u8, fd.name, "__")) |i| fd.name[i + 2 ..] else fd.name);
            const msg = (if (callError(v.a, fd, c, shown) catch return) |m| m else return);
            v.n += 1;
            const fname = std.fmt.allocPrint(v.a, "__zy_posonly{d}", .{v.n}) catch return;
            v.src.print(v.a, "def {s}():\n    raise TypeError(\"{s}\")\n", .{ fname, msg }) catch return;
            n.data.call.callee = c.callee;
            n.data.call.callee.data.identifier.name = fname;
            n.data.call.args = &.{};
            n.data.call.kwargs = &.{};
        }
    };
    var v = V{ .a = a, .funcs = &funcs };
    for (program.data.program.body) |st| V.go(&v, st);
    if (v.n == 0) return;
    var lex = lexer.Lexer.init(a, v.src.items);
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const extra = try p.parseProgram();
    program.data.program.body = try std.mem.concat(a, *Node, &.{ extra.data.program.body, program.data.program.body });
}


/// The default attribute access, from inside a custom one:
/// `object.__setattr__(o, n, v)` and `super().__setattr__(n, v)` store the
/// attribute (`setattr`, which stores directly), `object.__getattribute__(o,
/// n)` and `super().__getattribute__(n)` read it, `object.__delattr__` and
/// `super().__delattr__` delete it.
pub fn objectAttrCalls(a: std.mem.Allocator, program: *Node) void {
    const V = struct {
        a: std.mem.Allocator,
        self_name: ?[]const u8 = null,
        program: *Node,
        cur_class: ?*Node = null,
        /// The nearest base of the current class (single chain) that
        /// defines `method` itself, or null.
        fn baseDefining(v: *@This(), method: []const u8) ?[]const u8 {
            var cur = (v.cur_class orelse return null).data.class_def.base;
            var guard: usize = 0;
            while (cur) |bn| : (guard += 1) {
                if (guard > 64) return null;
                const cd = v.findClass(bn) orelse return null;
                for (cd.data.class_def.methods) |m| {
                    if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, method)) return bn;
                }
                cur = cd.data.class_def.base;
            }
            return null;
        }
        fn findClass(v: *@This(), name: []const u8) ?*Node {
            for (v.program.data.program.body) |st| {
                if (st.kind == .class_def and std.mem.eql(u8, st.data.class_def.name, name)) return st;
            }
            return null;
        }
        fn plain(m: []const u8) ?[]const u8 {
            // (The raw store, which skips the class's own `__setattr__`.)
            if (std.mem.eql(u8, m, "__setattr__")) return "__zy_rawsetattr";
            if (std.mem.eql(u8, m, "__getattribute__") or std.mem.eql(u8, m, "__getattr__")) return "getattr";
            if (std.mem.eql(u8, m, "__delattr__")) return "delattr";
            return null;
        }
        fn go(v: *@This(), n: *Node) void {
            if (n.kind == .class_def) {
                const saved_cls = v.cur_class;
                v.cur_class = n;
                defer v.cur_class = saved_cls;
                for (n.data.class_def.methods) |m| {
                    if (m.kind != .function_def) continue;
                    const saved = v.self_name;
                    const ps = m.data.function_def.params;
                    v.self_name = if (ps.len > 0) ps[0].name else null;
                    for (m.data.function_def.body) |st| v.go(st);
                    v.self_name = saved;
                }
                return;
            }
            // `object.__setattr__(self, "x", v)` (or `super().__setattr__("x",
            // v)`) as a statement in a method: the plain store `self.x = v`
            // that skips the class's own `__setattr__`, so `x` is a field.
            if (n.kind == .expr_stmt) if (v.rawStore(n)) |as| {
                n.* = .{ .kind = .assign, .line = n.line, .col = n.col, .file = n.file, .data = .{ .assign = as } };
                v.go(as.value);
                return;
            };
            // `obj.__dict__[k] = v`: the object's own attribute (past its
            // class's `__setattr__` and descriptors).
            if (n.kind == .assign) if (n.data.assign.target_node) |tn| if (tn.kind == .index and n.data.assign.extra_targets.len == 0) {
                const it = tn.data.index.target;
                if (v.isObjDict(it)) {
                    const args = v.a.alloc(*Node, 3) catch return;
                    args[0] = it.data.member.target;
                    args[1] = tn.data.index.index;
                    args[2] = n.data.assign.value;
                    const c = v.a.create(Node) catch return;
                    c.* = .{ .kind = .call, .line = n.line, .col = n.col, .file = n.file, .data = .{ .call = .{ .callee = mkIdent(v.a, n, "__zy_dictsetattr") catch return, .args = args } } };
                    n.* = .{ .kind = .expr_stmt, .line = n.line, .col = n.col, .file = n.file, .data = .{ .expr_stmt = .{ .expr = c } } };
                    v.go(c);
                    return;
                }
            };
            // `vars(o) is o.__dict__`: the same dict in Python.
            if (n.kind == .binary_op and (n.data.binary_op.op == .is or n.data.binary_op.op == .is_not)) {
                const b = n.data.binary_op;
                if (sameObjDict(b.left, b.right) or sameObjDict(b.right, b.left)) {
                    n.* = .{ .kind = .bool_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .bool_literal = .{ .value = b.op == .is } } };
                    return;
                }
            }
            ast.forEachChild(n, v, go);
            if (n.kind != .call or n.data.call.callee.kind != .member) return;
            const mem = n.data.call.callee.data.member;
            // `object.__new__(C)` anywhere (a factory function, not only a
            // `__new__`): the bare instance.
            if (mem.target.kind == .identifier and std.mem.eql(u8, mem.target.data.identifier.name, "object")) {
                if (std.mem.eql(u8, mem.name, "__new__") and n.data.call.args.len == 1 and n.data.call.args[0].kind == .identifier) {
                    n.data.call.callee = mkIdent(v.a, n, "__zy_rawnew") catch return;
                    return;
                }
                // `object.__hash__(o)`: its identity's hash, as `hash(o)` of
                // an object whose class defines none (an int).
                if (std.mem.eql(u8, mem.name, "__hash__") and n.data.call.args.len == 1) {
                    n.data.call.callee = mkIdent(v.a, n, "__zy_objhash") catch return;
                    return;
                }
            }
            const fname = plain(mem.name) orelse return;
            const t = mem.target;
            if (t.kind == .identifier and std.mem.eql(u8, t.data.identifier.name, "object")) {
                n.data.call.callee = mkIdent(v.a, n, fname) catch return;
                return;
            }
            const is_super_call = t.kind == .call and t.data.call.callee.kind == .identifier and
                std.mem.eql(u8, t.data.call.callee.data.identifier.name, "super");
            // `super(C, obj).__setattr__(n, v)`: on `obj`.
            if (is_super_call and t.data.call.args.len == 2) {
                const args = v.a.alloc(*Node, n.data.call.args.len + 1) catch return;
                args[0] = t.data.call.args[1];
                @memcpy(args[1..], n.data.call.args);
                n.data.call.callee = mkIdent(v.a, n, fname) catch return;
                n.data.call.args = args;
                return;
            }
            const is_super = is_super_call and t.data.call.args.len == 0;
            // A base that defines the hook itself: its method, through the
            // explicit `super("Base")` form.
            if (is_super and v.self_name != null) if (v.baseDefining(mem.name)) |bn| {
                const sargs = v.a.alloc(*Node, 1) catch return;
                const lit = v.a.create(Node) catch return;
                lit.* = .{ .kind = .string_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .string_literal = .{ .value = bn } } };
                sargs[0] = lit;
                t.data.call.args = sargs;
                return;
            };
            if (is_super) if (v.self_name) |sn| {
                const args = v.a.alloc(*Node, n.data.call.args.len + 1) catch return;
                args[0] = mkIdent(v.a, n, sn) catch return;
                @memcpy(args[1..], n.data.call.args);
                n.data.call.callee = mkIdent(v.a, n, fname) catch return;
                n.data.call.args = args;
            };
        }
        /// `o.__dict__` of an object (not of a class of the program).
        fn isObjDict(v: *@This(), n: *Node) bool {
            if (n.kind != .member or !std.mem.eql(u8, n.data.member.name, "__dict__")) return false;
            const t = n.data.member.target;
            if (t.kind == .identifier and v.findClass(t.data.identifier.name) != null) return false;
            return t.kind == .identifier or t.kind == .member;
        }
        /// `vars(x)` and `x.__dict__` of the same name `x`.
        fn sameObjDict(l: *Node, b: *Node) bool {
            if (l.kind != .call or l.data.call.callee.kind != .identifier or
                !std.mem.eql(u8, l.data.call.callee.data.identifier.name, "vars") or l.data.call.args.len != 1) return false;
            const x = l.data.call.args[0];
            if (x.kind != .identifier) return false;
            if (b.kind != .member or !std.mem.eql(u8, b.data.member.name, "__dict__")) return false;
            const y = b.data.member.target;
            return y.kind == .identifier and std.mem.eql(u8, y.data.identifier.name, x.data.identifier.name);
        }
        fn rawStore(v: *@This(), st: *Node) ?ast.Assign {
            const sn = v.self_name orelse return null;
            const c = st.data.expr_stmt.expr;
            if (c.kind != .call or c.data.call.callee.kind != .member) return null;
            if (c.data.call.kwargs.len != 0 or c.data.call.star_args != null) return null;
            const mem = c.data.call.callee.data.member;
            if (!std.mem.eql(u8, mem.name, "__setattr__")) return null;
            const t = mem.target;
            const args = c.data.call.args;
            var rest: []*Node = undefined;
            if (t.kind == .identifier and std.mem.eql(u8, t.data.identifier.name, "object")) {
                if (args.len != 3 or args[0].kind != .identifier or !std.mem.eql(u8, args[0].data.identifier.name, sn)) return null;
                rest = args[1..];
            } else if (t.kind == .call and t.data.call.callee.kind == .identifier and
                std.mem.eql(u8, t.data.call.callee.data.identifier.name, "super") and t.data.call.args.len == 0)
            {
                if (args.len != 2 or v.baseDefining("__setattr__") != null) return null;
                rest = args;
            } else return null;
            if (rest[0].kind != .string_literal) return null;
            const name = rest[0].data.string_literal.value;
            const tgt = v.a.create(Node) catch return null;
            tgt.* = .{ .kind = .member, .line = st.line, .col = st.col, .file = st.file, .data = .{ .member = .{ .target = mkIdent(v.a, st, sn) catch return null, .name = name } } };
            return .{ .target = name, .value = rest[1], .target_node = tgt, .raw_attr = true };
        }
        fn mkIdent(al: std.mem.Allocator, at: *Node, name: []const u8) !*Node {
            const x = try al.create(Node);
            x.* = .{ .kind = .identifier, .line = at.line, .col = at.col, .file = at.file, .data = .{ .identifier = .{ .name = name } } };
            return x;
        }
    };
    var v = V{ .a = a, .program = program };
    for (program.data.program.body) |st| v.go(st);
}


/// `getattr(x, "m")(args)` is the call `x.m(args)`, and `getattr(C, "x")` of
/// a class of the program is `C.x` (before the passes that resolve them).
pub fn getattrLiterals(alloc: std.mem.Allocator, prog: *Node) void {
    const V = struct {
        al: std.mem.Allocator,
        program: *Node,
        /// The functions around the node (their names shadow the builtins).
        fns: std.ArrayList(*Node) = .empty,
        /// Whether `name` is a builtin here (no function around, nor the
        /// module, binds it).
        fn builtinHere(v: *@This(), name: []const u8) bool {
            const sn = @import("../static_none.zig");
            for (v.fns.items) |f| {
                for (f.data.function_def.params) |p| if (std.mem.eql(u8, p.name, name)) return false;
                if (sn.binds(f.data.function_def.body, name)) return false;
            }
            for (v.program.data.program.body) |st| switch (st.kind) {
                .function_def => if (std.mem.eql(u8, st.data.function_def.name, name)) return false,
                .class_def => if (std.mem.eql(u8, st.data.class_def.name, name)) return false,
                .assign => if (st.data.assign.target_node == null and std.mem.eql(u8, st.data.assign.target, name)) return false,
                else => {},
            };
            return true;
        }
        fn isClass(p: *Node, name: []const u8) bool {
            for (p.data.program.body) |st| {
                if (st.kind == .class_def and std.mem.eql(u8, st.data.class_def.name, name)) return true;
            }
            return false;
        }
        /// The text of `list[int]`, `dict[str, list[int]]` (a built-in
        /// generic type subscripted by type names), or null.
        /// `list[int]` (checked by `genericText`), and the generics among its
        /// arguments (`dict[str, list[int]]`): `__zy_generic_alias(list, int)`.
        fn toAlias(al: std.mem.Allocator, n: *Node) void {
            const ix = n.data.index.index;
            const parts: []*Node = if (ix.kind == .tuple) ix.data.tuple.elements else @as([*]*Node, @ptrCast(&n.data.index.index))[0..1];
            for (parts) |p| if (p.kind == .index) toAlias(al, p);
            const callee = al.create(Node) catch return;
            callee.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = "__zy_sys___zy_generic_alias" } } };
            const args = al.alloc(*Node, 2) catch return;
            args[0] = n.data.index.target;
            args[1] = n.data.index.index;
            n.* = .{ .kind = .call, .line = n.line, .col = n.col, .file = n.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
        }

        fn genericText(al: std.mem.Allocator, n: *Node) ?[]const u8 {
            const t = n.data.index.target;
            if (t.kind != .identifier) return null;
            const gens = [_][]const u8{ "list", "dict", "set", "frozenset", "tuple", "type" };
            var ok = false;
            for (gens) |g| if (std.mem.eql(u8, g, t.data.identifier.name)) {
                ok = true;
            };
            if (!ok) return null;
            var buf = std.ArrayList(u8).empty;
            buf.appendSlice(al, t.data.identifier.name) catch return null;
            buf.append(al, '[') catch return null;
            const ix = n.data.index.index;
            const parts: []*Node = if (ix.kind == .tuple) ix.data.tuple.elements else @as([*]*Node, @ptrCast(&n.data.index.index))[0..1];
            for (parts, 0..) |p, i| {
                if (i > 0) buf.appendSlice(al, ", ") catch return null;
                switch (p.kind) {
                    .identifier => buf.appendSlice(al, p.data.identifier.name) catch return null,
                    .none_literal => buf.appendSlice(al, "None") catch return null,
                    // (`tuple[int, ...]`.)
                    .ellipsis_literal => buf.appendSlice(al, "...") catch return null,
                    .index => buf.appendSlice(al, genericText(al, p) orelse return null) catch return null,
                    // (One already made into its GenericAlias: the walk
                    // reaches the inner `list[int]` first.)
                    .call => {
                        const ce = p.data.call.callee;
                        if (ce.kind != .identifier or !std.mem.eql(u8, ce.data.identifier.name, "__zy_sys___zy_generic_alias")) return null;
                        buf.appendSlice(al, "_") catch return null;
                    },
                    else => return null,
                }
            }
            buf.append(al, ']') catch return null;
            return buf.items;
        }
        fn go(v: *@This(), n: *Node) void {
            // `cast(list[int], x)`, `isinstance`...: a type, left as it is.
            if (n.kind == .call and n.data.call.callee.kind == .identifier and
                !std.mem.eql(u8, n.data.call.callee.data.identifier.name, "print"))
            {
                const cn = n.data.call.callee.data.identifier.name;
                if (std.mem.eql(u8, cn, "cast") or std.mem.eql(u8, cn, "isinstance") or std.mem.eql(u8, cn, "issubclass") or
                    std.mem.eql(u8, cn, "TypeVar") or std.mem.eql(u8, cn, "NewType"))
                {
                    v.go(n.data.call.callee);
                    // (The type is the first argument of `cast`, the second
                    // of `isinstance`/`issubclass`; the rest are values.)
                    const ti: usize = if (std.mem.eql(u8, cn, "isinstance") or std.mem.eql(u8, cn, "issubclass")) 1 else 0;
                    for (n.data.call.args, 0..) |x, i| if (i != ti) v.go(x);
                    return;
                }
            }
            if (n.kind == .function_def) v.fns.append(v.al, n) catch return;
            ast.forEachChild(n, v, go);
            if (n.kind == .function_def) _ = v.fns.pop();
            const al = v.al;
            const program = v.program;
            // `getattr(x, "m")(args)`: the call `x.m(args)`.
            if (n.kind == .call and n.data.call.callee.kind == .call) {
                const g = n.data.call.callee.data.call;
                if (g.callee.kind == .identifier and std.mem.eql(u8, g.callee.data.identifier.name, "getattr") and
                    g.args.len == 2 and g.kwargs.len == 0 and g.args[1].kind == .string_literal)
                {
                    const m = al.create(Node) catch return;
                    m.* = .{ .kind = .member, .line = n.line, .col = n.col, .file = n.file, .data = .{ .member = .{ .target = g.args[0], .name = g.args[1].data.string_literal.value } } };
                    n.data.call.callee = m;
                    // `getattr(str, "upper")(s)`: the method of the
                    // argument, `s.upper()`.
                    const t = g.args[0];
                    if (t.kind == .identifier and n.data.call.args.len > 0 and n.data.call.star_args == null and v.builtinHere(t.data.identifier.name)) {
                        for ([_][]const u8{ "str", "bytes", "list", "dict", "set", "tuple", "int", "float" }) |bt| {
                            if (std.mem.eql(u8, t.data.identifier.name, bt)) {
                                m.data.member.target = n.data.call.args[0];
                                n.data.call.args = n.data.call.args[1..];
                                break;
                            }
                        }
                    }
                }
            }
            // `list[int]` as a value: its GenericAlias (`__origin__`,
            // `__args__`, `repr`), as for a generic class of the program.
            if (n.kind == .index and n.data.index.target.kind == .identifier and v.builtinHere(n.data.index.target.data.identifier.name)) if (genericText(al, n) != null) {
                toAlias(al, n);
                return;
            };
            // `getattr(C, "x")` of a class of the program: `C.x`.
            if (n.kind == .call and n.data.call.callee.kind == .identifier and
                std.mem.eql(u8, n.data.call.callee.data.identifier.name, "getattr") and
                n.data.call.args.len == 2 and n.data.call.kwargs.len == 0 and n.data.call.args[1].kind == .string_literal and
                n.data.call.args[0].kind == .identifier and isClass(program, n.data.call.args[0].data.identifier.name))
            {
                const tgt = n.data.call.args[0];
                const name = n.data.call.args[1].data.string_literal.value;
                n.* = .{ .kind = .member, .line = n.line, .col = n.col, .file = n.file, .data = .{ .member = .{ .target = tgt, .name = name } } };
                return;
            }
        }
    };
    var v = V{ .al = alloc, .program = prog };
    for (prog.data.program.body) |st| v.go(st);
}

/// Una función del runtime o un método pasados como valor, donde se espera
/// algo invocable (`key=str.lower`, `max(d, key=d.get)`, `map(str.upper, xs)`,
/// `sorted(xs, key=ord)`): se escriben como la lambda que son
/// (`lambda o: o.lower()`, `lambda o: d.get(o)`, `lambda o: ord(o)`).
/// `str.translate(s, table)` (the linker spells the callee
/// `__zy_str_translate`), `bytes.decode(b)`, `int.bit_length(n)`: the
/// method called on its first argument, `s.translate(table)`, as Python
/// binds it (a value of no fixed type is then dispatched by its type when
/// it runs). The type's own functions (`str.maketrans`) stay.
pub fn typeMethodCalls(a: std.mem.Allocator, program: *Node) !void {
    _ = a;
    const V = struct {
        fn go(_: void, n: *Node) void {
            ast.forEachChild(n, {}, go);
            if (n.kind != .call or n.data.call.callee.kind != .identifier) return;
            const c = n.data.call;
            if (c.args.len == 0 or c.star_args != null) return;
            const id = c.callee.data.identifier.name;
            const pre = [_][]const u8{ "__zy_str_", "__zy_bytes_", "__zy_int_", "__zy_float_" };
            const m = for (pre) |p| {
                if (std.mem.startsWith(u8, id, p)) break id[p.len..];
            } else return;
            if (std.mem.eql(u8, m, "maketrans") or std.mem.eql(u8, m, "from_bytes") or std.mem.eql(u8, m, "fromhex") or std.mem.eql(u8, m, "fromkeys")) return;
            // (A function of the runtime's table, not a method.)
            if (@import("../stdlib/mod.zig").findSymbol(id) != null) return;
            const callee = c.callee;
            callee.* = .{ .kind = .member, .line = callee.line, .col = callee.col, .file = callee.file, .data = .{ .member = .{ .target = c.args[0], .name = m } } };
            n.data.call.args = c.args[1..];
        }
    };
    for (program.data.program.body) |st| V.go({}, st);
}

pub fn callableValues(a: std.mem.Allocator, program: *Node) !void {
    var user = std.StringHashMap(void).init(a);
    for (program.data.program.body) |st| {
        if (st.kind == .function_def) try user.put(st.data.function_def.name, {});
        if (st.kind == .class_def) try user.put(st.data.class_def.name, {});
    }
    const V = struct {
        const Self = @This();
        a: std.mem.Allocator,
        user: *std.StringHashMap(void),
        /// The builtins this pass rewrites calls of that the functions being
        /// walked bind themselves (a parameter `filter`): not the builtins.
        shadow: std.ArrayList([]const u8) = .empty,
        /// The functions defined inside the functions being walked (`def
        /// decode(s)` in `diff_bytes`): a value of one is taken where it is.
        local_defs: std.ArrayList([]const u8) = .empty,
        const specials = [_][]const u8{ "map", "filter", "sorted", "min", "max", "getattr", "dict", "setattr", "hasattr", "list", "sum" };
        fn shadowed(v: *Self, name: []const u8) bool {
            for (v.shadow.items) |s2| if (std.mem.eql(u8, s2, name)) return true;
            return false;
        }
        fn mk(v: *Self, at: *Node, kind: ast.NodeKind, data: Node.Data) !*Node {
            const n = try v.a.create(Node);
            n.* = .{ .kind = kind, .data = data, .line = at.line, .col = at.col, .file = at.file };
            return n;
        }
        /// `__zy_str_lower` (lo que deja el enlazador de `str.lower`).
        fn typeMethod(name: []const u8) ?[]const u8 {
            const pre = [_][]const u8{ "__zy_str_", "__zy_bytes_", "__zy_int_", "__zy_float_" };
            for (pre) |p| if (std.mem.startsWith(u8, name, p)) {
                const m = name[p.len..];
                // Los miembros de verdad del módulo (`str.maketrans`) no.
                if (std.mem.eql(u8, m, "maketrans") or std.mem.eql(u8, m, "from_bytes") or std.mem.eql(u8, m, "fromhex") or std.mem.eql(u8, m, "fromkeys")) return null;
                return m;
            };
            return null;
        }
        /// La lambda de `arity` parámetros equivalente a `f`, o null.
        fn wrap(v: *Self, f: *Node, arity: usize) !?*Node {
            if (arity == 0 or arity > 3) return null;
            const pnames = [_][]const u8{ "__zy_ca", "__zy_cb", "__zy_cc" };
            const ps = try v.a.alloc(ast.Param, arity);
            for (ps, 0..) |*p, i| p.* = .{ .name = pnames[i] };
            var args = try v.a.alloc(*Node, arity);
            for (args, 0..) |*x, i| x.* = try v.mk(f, .identifier, .{ .identifier = .{ .name = pnames[i] } });
            var body: *Node = undefined;
            switch (f.kind) {
                .identifier => {
                    const n = f.data.identifier.name;
                    // A function defined in the function around: its value,
                    // taken here (a lambda made elsewhere cannot name it).
                    for (v.local_defs.items) |ld| if (std.mem.eql(u8, ld, n)) return v.wrapValue(f, ps, args);
                    if (typeMethod(n)) |m| {
                        // `str.lower` → `lambda o: o.lower()`.
                        const callee = try v.mk(f, .member, .{ .member = .{ .target = args[0], .name = m } });
                        body = try v.mk(f, .call, .{ .call = .{ .callee = callee, .args = args[1..] } });
                    } else {
                        // Any other callable (a builtin, a function, a
                        // variable holding one): called through the lambda.
                        body = try v.mk(f, .call, .{ .call = .{ .callee = try v.mk(f, .identifier, .{ .identifier = .{ .name = n } }), .args = args } });
                    }
                },
                .member => if (f.data.member.target.kind == .identifier) {
                    // `d.get` → `lambda o: d.get(o)` (read at the call, as
                    // the bound method would be).
                    const callee = try clone.node(v.a, f);
                    body = try v.mk(f, .call, .{ .call = .{ .callee = callee, .args = args } });
                } else return v.wrapValue(f, ps, args),
                .lambda_expr, .none_literal => return null,
                // Any other expression (`itemgetter(1)`, `obj.attr.m`): its
                // value, taken once, called through the lambda.
                else => return v.wrapValue(f, ps, args),
            }
            return try v.mk(f, .lambda_expr, .{ .lambda_expr = .{ .params = ps, .body = body } });
        }
        /// `lambda a, __zy_cf=<f>: __zy_cf(a)`: `f` evaluated once, where it is.
        fn wrapValue(v: *Self, f: *Node, ps: []ast.Param, args: []*Node) !?*Node {
            const all = try v.a.alloc(ast.Param, ps.len + 1);
            @memcpy(all[0..ps.len], ps);
            all[ps.len] = .{ .name = "__zy_cf", .default = f };
            const callee = try v.mk(f, .identifier, .{ .identifier = .{ .name = "__zy_cf" } });
            const body = try v.mk(f, .call, .{ .call = .{ .callee = callee, .args = args } });
            return try v.mk(f, .lambda_expr, .{ .lambda_expr = .{ .params = all, .body = body } });
        }
        /// `dict.fromkeys(xs, v)` → `{k: v for k in xs}` (`v` es None si no
        /// se da).
        fn fromkeys(v: *Self, n: *Node) !void {
            const c = n.data.call;
            if (c.callee.kind != .member or c.args.len < 1 or c.args.len > 2) return;
            const m = c.callee.data.member;
            if (m.target.kind != .identifier or !std.mem.eql(u8, m.name, "fromkeys")) return;
            const tname = m.target.data.identifier.name;
            // `OrderedDict.fromkeys(xs, v)`: the same dict, in an OrderedDict.
            const ordered = std.mem.eql(u8, tname, "__zy_collections_OrderedDict");
            if (!ordered and !std.mem.eql(u8, tname, "dict")) return;
            if (!ordered and v.user.contains("dict")) return;
            const value0 = if (c.args.len == 2) c.args[1] else try v.mk(n, .none_literal, .{ .none_literal = {} });
            // One value for every key (`dict.fromkeys('ab', [])` shares the
            // list): anything but a constant or a name is computed once,
            // after the keys' iterable, by a lambda that takes both.
            const once = switch (value0.kind) {
                .none_literal, .int_literal, .float_literal, .string_literal, .bool_literal, .identifier => false,
                else => true,
            };
            const value = if (once) try v.mk(n, .identifier, .{ .identifier = .{ .name = "__zy_fv" } }) else value0;
            const clauses = try v.a.alloc(ast.CompClause, 1);
            clauses[0] = .{ .var_name = "__zy_fk", .iter = if (once) try v.mk(n, .identifier, .{ .identifier = .{ .name = "__zy_fi" } }) else c.args[0] };
            const comp = ast.DictComprehension{ .key = try v.mk(n, .identifier, .{ .identifier = .{ .name = "__zy_fk" } }), .value = value, .clauses = clauses };
            if (once) {
                var body = try v.mk(n, .dict_comp, .{ .dict_comp = comp });
                if (ordered) {
                    const oargs = try v.a.alloc(*Node, 1);
                    oargs[0] = body;
                    body = try v.mk(n, .call, .{ .call = .{ .callee = m.target, .args = oargs } });
                }
                const params = try v.a.alloc(ast.Param, 2);
                params[0] = .{ .name = "__zy_fi" };
                params[1] = .{ .name = "__zy_fv" };
                const lam = try v.mk(n, .lambda_expr, .{ .lambda_expr = .{ .params = params, .body = body } });
                const largs = try v.a.alloc(*Node, 2);
                largs[0] = c.args[0];
                largs[1] = value0;
                n.kind = .call;
                n.data = .{ .call = .{ .callee = lam, .args = largs } };
                return;
            }
            if (ordered) {
                const args = try v.a.alloc(*Node, 1);
                args[0] = try v.mk(n, .dict_comp, .{ .dict_comp = comp });
                n.data = .{ .call = .{ .callee = m.target, .args = args } };
                return;
            }
            n.kind = .dict_comp;
            n.data = .{ .dict_comp = comp };
        }
        var map_n: usize = 0;
        fn mapMany(v: *Self, n: *Node) !void {
            const c = n.data.call;
            map_n += 1;
            const tv = try std.fmt.allocPrint(v.a, "__zy_mz{d}", .{map_n});
            const its = c.args[1..];
            const fargs = try v.a.alloc(*Node, its.len);
            for (fargs, 0..) |*x, i| {
                const txt = try std.fmt.allocPrint(v.a, "{d}", .{i});
                const idx = try v.mk(n, .int_literal, .{ .int_literal = .{ .text = txt, .value = @intCast(i) } });
                x.* = try v.mk(n, .index, .{ .index = .{ .target = try v.mk(n, .identifier, .{ .identifier = .{ .name = tv } }), .index = idx } });
            }
            const elem = try v.mk(n, .call, .{ .call = .{ .callee = c.args[0], .args = fargs } });
            const zip = try v.mk(n, .call, .{ .call = .{ .callee = try v.mk(n, .identifier, .{ .identifier = .{ .name = "zip" } }), .args = its } });
            const clauses = try v.a.alloc(ast.CompClause, 1);
            clauses[0] = .{ .var_name = tv, .iter = zip };
            n.kind = .list_comp;
            n.data = .{ .list_comp = .{ .element = elem, .clauses = clauses } };
        }
        fn fix(v: *Self, slot: **Node, arity: usize) void {
            if (v.wrap(slot.*, arity) catch null) |l| slot.* = l;
        }
        /// `fix` where None is also accepted (`key=None`, `filter(None,
        /// xs)`): a variable stays None when it holds None
        /// (`None if k is None else lambda a: k(a)`).
        fn fixOrNone(v: *Self, slot: **Node, arity: usize) void {
            const f = slot.*;
            const l = (v.wrap(f, arity) catch null) orelse return;
            // A name that is not a variable (a function, a builtin, the
            // runtime's) is never None.
            const known = f.kind == .identifier and (v.user.contains(f.data.identifier.name) or pybuiltins.has(f.data.identifier.name) or
                std.mem.startsWith(u8, f.data.identifier.name, "__zy_"));
            if (f.kind != .identifier or known) {
                slot.* = l;
                return;
            }
            const none1 = v.mk(f, .none_literal, .{ .none_literal = {} }) catch return;
            const none2 = v.mk(f, .none_literal, .{ .none_literal = {} }) catch return;
            const ref = v.mk(f, .identifier, .{ .identifier = .{ .name = f.data.identifier.name } }) catch return;
            const cond = v.mk(f, .binary_op, .{ .binary_op = .{ .op = .is, .left = ref, .right = none1 } }) catch return;
            slot.* = v.mk(f, .if_expr, .{ .if_expr = .{ .cond = cond, .then_val = none2, .else_val = l } }) catch return;
        }
        /// `sys.version_info` (la tupla) y `.major`/`.minor`/`.micro`.
        fn versionInfo(v: *Self, n: *Node) !void {
            const vi = [_]i64{ 3, 14, 7 };
            if (n.kind == .member and n.data.member.target.kind == .identifier and
                std.mem.eql(u8, n.data.member.target.data.identifier.name, "__zy_sys_version_info"))
            {
                const fields = [_][]const u8{ "major", "minor", "micro" };
                for (fields, 0..) |f, i| if (std.mem.eql(u8, n.data.member.name, f)) {
                    const txt = try std.fmt.allocPrint(v.a, "{d}", .{vi[i]});
                    n.kind = .int_literal;
                    n.data = .{ .int_literal = .{ .text = txt, .value = vi[i] } };
                    return;
                };
                if (std.mem.eql(u8, n.data.member.name, "releaselevel")) {
                    n.kind = .string_literal;
                    n.data = .{ .string_literal = .{ .value = "final" } };
                }
                return;
            }
            if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, "__zy_sys_version_info")) {
                const els = try v.a.alloc(*Node, 5);
                for (0..3) |i| {
                    const txt = try std.fmt.allocPrint(v.a, "{d}", .{vi[i]});
                    els[i] = try v.mk(n, .int_literal, .{ .int_literal = .{ .text = txt, .value = vi[i] } });
                }
                els[3] = try v.mk(n, .string_literal, .{ .string_literal = .{ .value = "final" } });
                els[4] = try v.mk(n, .int_literal, .{ .int_literal = .{ .text = "0", .value = 0 } });
                n.kind = .tuple;
                n.data = .{ .tuple = .{ .elements = els } };
            }
        }
        fn visit(v: *Self, n: *Node) void {
            // `sys.version_info.major` antes de entrar (si no, el nombre ya
            // sería la tupla).
            v.versionInfo(n) catch {};
            const depth = v.shadow.items.len;
            defer v.shadow.shrinkRetainingCapacity(depth);
            const ldepth = v.local_defs.items.len;
            defer v.local_defs.shrinkRetainingCapacity(ldepth);
            if (n.kind == .function_def) for (n.data.function_def.body) |st| if (st.kind == .function_def) {
                v.local_defs.append(v.a, st.data.function_def.name) catch {};
            };
            if (n.kind == .function_def or n.kind == .lambda_expr) {
                const ps = if (n.kind == .function_def) n.data.function_def.params else n.data.lambda_expr.params;
                for (specials) |sp| {
                    var bound = false;
                    for (ps) |p| if (std.mem.eql(u8, p.name, sp)) {
                        bound = true;
                    };
                    if (n.kind == .function_def) for (n.data.function_def.body) |st| if (bindsDeep(st, sp)) {
                        bound = true;
                    };
                    if (bound) v.shadow.append(v.a, sp) catch {};
                }
            }
            ast.forEachChild(n, v, visit);
            v.versionInfo(n) catch {};
            if (n.kind != .call) return;
            // `getattr(obj, "m")(args)`: `obj.m(args)`.
            if (n.data.call.callee.kind == .call) {
                const g = n.data.call.callee.data.call;
                if (g.callee.kind == .identifier and std.mem.eql(u8, g.callee.data.identifier.name, "getattr") and
                    !v.user.contains("getattr") and !v.shadowed("getattr") and g.args.len == 2 and g.args[1].kind == .string_literal)
                {
                    const mem = v.mk(n, .member, .{ .member = .{ .target = g.args[0], .name = g.args[1].data.string_literal.value } }) catch return;
                    n.data.call.callee = mem;
                }
            }
            v.fromkeys(n) catch {};
            if (n.kind != .call) return;
            const c = &n.data.call;
            var name: []const u8 = "";
            if (c.callee.kind == .identifier) name = c.callee.data.identifier.name;
            if (v.shadowed(name)) name = "";
            const is_sort_m = c.callee.kind == .member and std.mem.eql(u8, c.callee.data.member.name, "sort");
            const key_users = [_][]const u8{ "sorted", "min", "max", "zy_itertools__groupby" };
            var uses_key = is_sort_m;
            for (key_users) |k| if (std.mem.eql(u8, name, k)) {
                uses_key = true;
            };
            if (uses_key) for (c.kwargs) |*kw| if (std.mem.eql(u8, kw.name, "key")) v.fixOrNone(&kw.value, 1);
            if (std.mem.eql(u8, name, "map") and c.args.len >= 2) {
                v.fix(&c.args[0], c.args.len - 1);
            }
            // `map(f, a, b, ...)`: `[f(t[0], t[1], ...) for t in zip(a, b, ...)]`.
            if (std.mem.eql(u8, name, "map") and !v.user.contains("map") and c.args.len >= 3 and c.kwargs.len == 0 and c.star_args == null) {
                v.mapMany(n) catch {};
                return;
            }
            if (std.mem.eql(u8, name, "filter") and c.args.len >= 1 and c.args[0].kind != .none_literal) {
                v.fixOrNone(&c.args[0], 1);
            }
            if (std.mem.eql(u8, name, "zy_functools__reduce") and c.args.len >= 1) v.fix(&c.args[0], 2);
            const pred1 = [_][]const u8{ "zy_itertools__takewhile", "zy_itertools__dropwhile", "zy_itertools__filterfalse" };
            for (pred1) |p| if (std.mem.eql(u8, name, p) and c.args.len >= 1) v.fix(&c.args[0], 1);
            if (std.mem.eql(u8, name, "zy_itertools__accumulate") and c.args.len >= 2) v.fix(&c.args[1], 2);
            // `starmap(f, [(a, b), ...])`: tantos argumentos como la tupla.
            if (std.mem.eql(u8, name, "zy_itertools__starmap") and c.args.len >= 2) {
                var ar: usize = 2;
                const it = c.args[1];
                const els: []*Node = switch (it.kind) {
                    .list => it.data.list.elements,
                    .tuple => it.data.tuple.elements,
                    else => &.{},
                };
                if (els.len > 0 and els[0].kind == .tuple) ar = els[0].data.tuple.elements.len;
                v.fix(&c.args[0], ar);
            }
        }
    };
    var v = V{ .a = a, .user = &user };
    for (program.data.program.body) |st| V.visit(&v, st);
}


/// Un nombre de Python que en el Zig generado choca con una declaración del
/// propio programa generado (`std`): se renombra en todo el programa,
/// parámetros y argumentos por nombre incluidos.
pub fn zigReservedNames(program: *Node) void {
    const R = struct {
        fn fix(name: []const u8) ?[]const u8 {
            if (std.mem.eql(u8, name, "std")) return "std__zy";
            return null;
        }
        fn go(_: void, n: *Node) void {
            switch (n.kind) {
                .identifier => if (fix(n.data.identifier.name)) |nw| {
                    n.data.identifier.name = nw;
                },
                .assign => if (n.data.assign.target_node == null) if (fix(n.data.assign.target)) |nw| {
                    n.data.assign.target = nw;
                },
                .aug_assign => if (n.data.aug_assign.target_node == null) if (fix(n.data.aug_assign.target)) |nw| {
                    n.data.aug_assign.target = nw;
                },
                .for_stmt => if (fix(n.data.for_stmt.var_name)) |nw| {
                    n.data.for_stmt.var_name = nw;
                },
                .tuple_unpack => for (n.data.tuple_unpack.targets) |*t| if (fix(t.*)) |nw| {
                    t.* = nw;
                },
                .function_def => for (n.data.function_def.params) |*p| if (fix(p.name)) |nw| {
                    p.name = nw;
                },
                .lambda_expr => for (n.data.lambda_expr.params) |*p| if (fix(p.name)) |nw| {
                    p.name = nw;
                },
                .call => for (n.data.call.kwargs) |*kw| if (fix(kw.name)) |nw| {
                    kw.name = nw;
                },
                else => {},
            }
            ast.forEachChild(n, {}, go);
        }
    };
    for (program.data.program.body) |st| R.go({}, st);
}


/// Un conjunto de nombres que recuerda el orden de inserción.
pub const NameSet = struct {
    m: std.StringArrayHashMapUnmanaged(void) = .empty,
    a: std.mem.Allocator,
    pub fn init(a: std.mem.Allocator) NameSet {
        return .{ .a = a };
    }
    pub fn put(self: *NameSet, k: []const u8, v: void) !void {
        _ = v;
        try self.m.put(self.a, k, {});
    }
    pub fn keys(self: *NameSet) [][]const u8 {
        return self.m.keys();
    }
};


/// The names a body binds (`ast.forEachBound`), not inside nested
/// functions.
pub fn boundNames(a: std.mem.Allocator, body: []*Node, out: *NameSet) !void {
    _ = a;
    const B = struct {
        fn put(o: *NameSet, v: []const u8) void {
            o.put(v, {}) catch {};
        }
    };
    for (body) |st| ast.forEachBound(st, out, B.put);
}

/// A method of a builtin value used as a function, at module level:
///
///     iskeyword = frozenset(kwlist).__contains__
///
/// becomes the value kept under a name of its own and a function that does
/// what the bound method does:
///
///     zy__bm0 = frozenset(kwlist)
///     def iskeyword(x): return x in zy__bm0
///
/// Only `__contains__` and `__getitem__` on the result of a builtin
/// constructor (`frozenset`, `set`, `dict`, `list`, `tuple`, `str`): there
/// the method is known without types.
pub fn boundBuiltinMethods(a: std.mem.Allocator, program: *Node) !void {
    const ctors = [_][]const u8{ "frozenset", "set", "dict", "list", "tuple", "str" };
    var out = std.ArrayList(*Node).empty;
    var changed = false;
    var n: usize = 0;
    for (program.data.program.body) |st| {
        try out.append(a, st);
        if (st.kind != .assign or st.data.assign.target_node != null or st.data.assign.extra_targets.len != 0) continue;
        const v = st.data.assign.value;
        if (v.kind != .member) continue;
        const mname = v.data.member.name;
        const op: []const u8 = if (std.mem.eql(u8, mname, "__contains__")) "in" else if (std.mem.eql(u8, mname, "__getitem__")) "[]" else continue;
        const tgt = v.data.member.target;
        if (tgt.kind != .call or tgt.data.call.callee.kind != .identifier) continue;
        var is_ctor = false;
        for (ctors) |c| if (std.mem.eql(u8, tgt.data.call.callee.data.identifier.name, c)) {
            is_ctor = true;
        };
        if (!is_ctor) continue;
        const stash = try std.fmt.allocPrint(a, "zy__bm{d}", .{n});
        n += 1;
        const name = st.data.assign.target;
        st.data.assign.target = stash;
        st.data.assign.value = tgt;
        const src = if (std.mem.eql(u8, op, "in"))
            try std.fmt.allocPrint(a, "def {s}(x):\n    return x in {s}\n", .{ name, stash })
        else
            try std.fmt.allocPrint(a, "def {s}(k):\n    return {s}[k]\n", .{ name, stash });
        var lex = lexer.Lexer.init(a, src);
        const toks = try lex.tokenize();
        var p = parser.Parser.init(a, toks);
        const extra = try p.parseProgram();
        for (extra.data.program.body) |d| {
            d.line = st.line;
            d.file = st.file;
            try out.append(a, d);
        }
        changed = true;
    }
    if (changed) program.data.program.body = out.items;
}



/// `open(p, "w").write(s)` as a statement: CPython closes (and so flushes)
/// the file as soon as the statement ends, when its last reference goes;
/// here the statement becomes `with open(p, "w") as tmp: tmp.write(s)`.
pub fn openTempStatements(a: std.mem.Allocator, program: *Node) void {
    const V = struct {
        a: std.mem.Allocator,
        n: usize = 0,
        fn visit(v: *@This(), n: *Node) void {
            if (n.kind == .expr_stmt) {
                const e = n.data.expr_stmt.expr;
                if (e.kind != .call or e.data.call.callee.kind != .member) return;
                const recv = e.data.call.callee.data.member.target;
                if (recv.kind != .call or recv.data.call.callee.kind != .identifier) return;
                if (!std.mem.eql(u8, recv.data.call.callee.data.identifier.name, "open")) return;
                v.n += 1;
                const nm = std.fmt.allocPrint(v.a, "__zy_tf{d}", .{v.n}) catch return;
                const items = v.a.alloc(ast.WithItem, 1) catch return;
                items[0] = .{ .expr = recv, .var_name = nm };
                const id = v.a.create(Node) catch return;
                id.* = .{ .kind = .identifier, .line = recv.line, .col = recv.col, .file = recv.file, .data = .{ .identifier = .{ .name = nm } } };
                e.data.call.callee.data.member.target = id;
                const st = v.a.create(Node) catch return;
                st.* = n.*;
                const body = v.a.alloc(*Node, 1) catch return;
                body[0] = st;
                n.* = .{ .kind = .with_stmt, .line = n.line, .col = n.col, .file = n.file, .data = .{ .with_stmt = .{ .items = items, .body = body } } };
                return;
            }
            ast.forEachChild(n, v, visit);
        }
    };
    var v = V{ .a = a };
    for (program.data.program.body) |st| v.visit(st);
}

/// `zip(*[iter(xs)] * n)` (n items at a time from one iterator) with `xs` a
/// name: `zip(xs[0::n], xs[1::n], ...)`, which gives the same groups (an
/// incomplete last group is dropped either way).
pub fn zipGroups(a: std.mem.Allocator, program: *Node) void {
    const V = struct {
        a: std.mem.Allocator,
        fn visit(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, visit);
            if (n.kind != .call or n.data.call.callee.kind != .identifier) return;
            // `zip(a, *rest)`: the iterables in one list, `zip(*[a, *rest])`
            // (the form that takes them as a sequence).
            if (std.mem.eql(u8, n.data.call.callee.data.identifier.name, "zip") and n.data.call.args.len > 0 and
                n.data.call.star_args != null and n.data.call.kwargs.len == 0 and n.data.call.star_kwargs == null)
            {
                const c0 = n.data.call;
                const elems = v.a.alloc(*Node, c0.args.len + 1) catch return;
                for (c0.args, 0..) |x, i| elems[i] = x;
                const st = v.a.create(Node) catch return;
                st.* = .{ .kind = .star_expr, .line = n.line, .col = n.col, .file = n.file, .data = .{ .star_expr = .{ .value = c0.star_args.? } } };
                elems[c0.args.len] = st;
                const lst = v.a.create(Node) catch return;
                lst.* = .{ .kind = .list, .line = n.line, .col = n.col, .file = n.file, .data = .{ .list = .{ .elements = elems } } };
                n.data.call.args = &.{};
                n.data.call.star_args = lst;
                return;
            }
            const c = n.data.call;
            if (!std.mem.eql(u8, c.callee.data.identifier.name, "zip") or c.args.len != 0 or c.kwargs.len != 0) return;
            const sa = c.star_args orelse return;
            if (sa.kind != .binary_op or sa.data.binary_op.op != .mul) return;
            const b = sa.data.binary_op;
            const lst = if (b.left.kind == .list) b.left else if (b.right.kind == .list) b.right else return;
            const cnt = if (b.left.kind == .int_literal) b.left else if (b.right.kind == .int_literal) b.right else return;
            if (lst.data.list.elements.len != 1) return;
            const it = lst.data.list.elements[0];
            if (it.kind != .call or it.data.call.callee.kind != .identifier or it.data.call.args.len != 1) return;
            if (!std.mem.eql(u8, it.data.call.callee.data.identifier.name, "iter")) return;
            const src = it.data.call.args[0];
            // Evaluated once per group position: only expressions without
            // effects.
            if (src.kind != .identifier and src.kind != .list and src.kind != .tuple and src.kind != .member) return;
            const k = cnt.data.int_literal.value;
            if (k < 1 or k > 16) return;
            const kk: usize = @intCast(k);
            const args = v.a.alloc(*Node, kk) catch return;
            for (0..kk) |i| {
                const lo = v.a.create(Node) catch return;
                const txt = std.fmt.allocPrint(v.a, "{d}", .{i}) catch return;
                lo.* = .{ .kind = .int_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .int_literal = .{ .text = txt, .value = @intCast(i) } } };
                const st = v.a.create(Node) catch return;
                st.* = cnt.*;
                const sl = v.a.create(Node) catch return;
                sl.* = .{ .kind = .slice, .line = n.line, .col = n.col, .file = n.file, .data = .{ .slice = .{ .target = src, .lower = lo, .upper = null, .step = st } } };
                args[i] = sl;
            }
            n.data.call.args = args;
            n.data.call.star_args = null;
        }
    };
    var v = V{ .a = a };
    for (program.data.program.body) |st| v.visit(st);
}

/// `T = ("a", "b")` and later `T += ("c",)`: the tuple changes length, so
/// it starts as a tuple of variable length (`tuple(["a", "b"])`).
pub fn growingTuples(a: std.mem.Allocator, program: *Node) void {
    const V = struct {
        a: std.mem.Allocator,
        grow: std.StringHashMap(void),
        fn collect(v: *@This(), n: *Node) void {
            if (n.kind == .aug_assign and n.data.aug_assign.op == .add and n.data.aug_assign.target_node == null and
                n.data.aug_assign.value.kind == .tuple) v.grow.put(n.data.aug_assign.target, {}) catch {};
            ast.forEachChild(n, v, collect);
        }
        fn rewrite(v: *@This(), n: *Node) void {
            const slot: ?**Node = if (n.kind == .assign and n.data.assign.target_node == null and v.grow.contains(n.data.assign.target))
                &n.data.assign.value
            else if (n.kind == .aug_assign and n.data.aug_assign.target_node == null and v.grow.contains(n.data.aug_assign.target))
                &n.data.aug_assign.value
            else
                null;
            if (slot) |sl| if (sl.*.kind == .tuple) {
                const tup = sl.*;
                const lst = v.a.create(Node) catch return;
                lst.* = .{ .kind = .list, .line = tup.line, .col = tup.col, .file = tup.file, .data = .{ .list = .{ .elements = tup.data.tuple.elements } } };
                const callee = v.a.create(Node) catch return;
                callee.* = .{ .kind = .identifier, .line = tup.line, .col = tup.col, .file = tup.file, .data = .{ .identifier = .{ .name = "tuple" } } };
                const args = v.a.alloc(*Node, 1) catch return;
                args[0] = lst;
                const call = v.a.create(Node) catch return;
                call.* = .{ .kind = .call, .line = tup.line, .col = tup.col, .file = tup.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
                sl.* = call;
            };
            ast.forEachChild(n, v, rewrite);
        }
    };
    var v = V{ .a = a, .grow = std.StringHashMap(void).init(a) };
    for (program.data.program.body) |st| v.collect(st);
    if (v.grow.count() == 0) return;
    for (program.data.program.body) |st| v.rewrite(st);
}

/// `iter(f, sentinel)`: call `f` until it returns `sentinel`. Rewritten to
/// a generator the program gets once (`__zy_iter_call`).
pub fn iterSentinel(a: std.mem.Allocator, program: *Node) !void {
    const V = struct {
        hits: usize = 0,
        fn visit(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, visit);
            if (n.kind != .call or n.data.call.callee.kind != .identifier) return;
            if (!std.mem.eql(u8, n.data.call.callee.data.identifier.name, "iter") or n.data.call.args.len != 2) return;
            n.data.call.callee.data.identifier.name = "__zy_iter_call";
            v.hits += 1;
        }
    };
    var v = V{};
    for (program.data.program.body) |st| v.visit(st);
    if (v.hits == 0) return;
    const src = "def __zy_iter_call(f, sentinel):\n    while True:\n        v = f()\n        if v == sentinel:\n            return\n        yield v\n";
    var lex = lexer.Lexer.init(a, src);
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const extra = try p.parseProgram();
    program.data.program.body = try std.mem.concat(a, *Node, &.{ extra.data.program.body, program.data.program.body });
}

/// `__str__ = object.__str__` in a class body: the method `object` gives
/// every class already (an override of a base's undone), so the line goes.
pub fn objectMethodAttrs(a: std.mem.Allocator, program: *Node) !void {
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        var keep = std.ArrayList(*Node).empty;
        var changed = false;
        for (st.data.class_def.class_attrs) |ca| {
            if (ca.kind == .assign and ca.data.assign.target_node == null) {
                const v = ca.data.assign.value;
                if (v.kind == .member and v.data.member.target.kind == .identifier and
                    std.mem.eql(u8, v.data.member.target.data.identifier.name, "object") and
                    std.mem.startsWith(u8, v.data.member.name, "__"))
                {
                    changed = true;
                    continue;
                }
            }
            try keep.append(a, ca);
        }
        if (changed) st.data.class_def.class_attrs = keep.items;
    }
}

/// `exit()` y `quit()` del intérprete: son `sys.exit` (lanzan
/// `SystemExit`). Tras el enlazado, un nombre del programa lleva su prefijo,
/// así que un `exit` suelto es el integrado.
pub fn exitBuiltins(program: *Node) void {
    const V = struct {
        fn visit(_: void, n: *Node) void {
            if (n.kind == .call and n.data.call.callee.kind == .identifier) {
                const id = &n.data.call.callee.data.identifier;
                if (std.mem.eql(u8, id.name, "exit") or std.mem.eql(u8, id.name, "quit")) id.name = "__zy_sys_exit";
                // `compile(src, nombre, modo)`: el código es el texto mismo,
                // que `eval`/`exec` ya saben ejecutar.
                // (`dont_inherit`, `optimize` change nothing in that text:
                // the syntax is checked all the same; of `flags`, input that
                // ends too soon is `_IncompleteInputError`, codeop's
                // `PyCF_ALLOW_INCOMPLETE_INPUT`.)
                if (std.mem.eql(u8, id.name, "compile") and n.data.call.args.len >= 2) {
                    id.name = "__zy_compile";
                    var flags: ?*Node = if (n.data.call.args.len >= 4) n.data.call.args[3] else null;
                    for (n.data.call.kwargs) |kw| if (std.mem.eql(u8, kw.name, "flags")) {
                        flags = kw.value;
                    };
                    // (In the place of the mode, which changes nothing.)
                    if (flags != null and n.data.call.args.len >= 3) {
                        n.data.call.args[2] = flags.?;
                        n.data.call.args = n.data.call.args[0..3];
                    } else n.data.call.args = n.data.call.args[0..2];
                    n.data.call.kwargs = &.{};
                } else if (std.mem.eql(u8, id.name, "compile") and n.data.call.args.len >= 1) {
                    n.* = n.data.call.args[0].*;
                }
            }
            ast.forEachChild(n, {}, visit);
        }
    };
    for (program.data.program.body) |st| V.visit({}, st);
}

/// `itertools.chain.from_iterable`: the module's own function. (A
/// function's `__name__`, `__doc__`... are its specials and its dict when it
/// runs, codegen/fattrs.zig.)
pub fn functionDunders(a: std.mem.Allocator, program: *Node) !void {
    _ = a;
    const V = struct {
        fn visit(v: @This(), n: *Node) void {
            ast.forEachChild(n, v, visit);
            if (n.kind != .member or n.data.member.target.kind != .identifier) return;
            const fname = n.data.member.target.data.identifier.name;
            // `chain.from_iterable` (a function attribute in CPython; here the
            // module's own function).
            if (std.mem.endsWith(u8, fname, "itertools__chain") and std.mem.eql(u8, n.data.member.name, "from_iterable")) {
                n.kind = .identifier;
                n.data = .{ .identifier = .{ .name = "zy_itertools__from_iterable" } };
            }
        }
    };
    for (program.data.program.body) |st| V.visit(.{}, st);
}

/// `"{0.real} {p[k]}".format(a, p=b)`: a template whose fields read an
/// attribute or an item becomes an f-string over the arguments.
pub fn formatFields(a: std.mem.Allocator, program: *Node) !void {
    const V = struct {
        a: std.mem.Allocator,
        fn mkNode(v: @This(), at: *Node, kind: ast.NodeKind, data: Node.Data) !*Node {
            const x = try v.a.create(Node);
            x.* = .{ .kind = kind, .line = at.line, .col = at.col, .file = at.file, .data = data };
            return x;
        }
        fn lit(v: @This(), at: *Node, s: []const u8) !*Node {
            return v.mkNode(at, .string_literal, .{ .string_literal = .{ .value = s } });
        }
        fn rewrite(v: @This(), n: *Node) !void {
            const c = n.data.call;
            const tmpl = c.callee.data.member.target.data.string_literal.value;
            // Only templates with an attribute or index field.
            var has = false;
            {
                var i: usize = 0;
                while (i < tmpl.len) : (i += 1) {
                    if (tmpl[i] == '{' and i + 1 < tmpl.len and tmpl[i + 1] == '{') {
                        i += 1;
                        continue;
                    }
                    if (tmpl[i] == '{') {
                        const end = std.mem.indexOfScalarPos(u8, tmpl, i, '}') orelse return;
                        const f = tmpl[i + 1 .. end];
                        const stop = std.mem.indexOfAny(u8, f, "!:") orelse f.len;
                        if (std.mem.indexOfAny(u8, f[0..stop], ".[") != null) has = true;
                        if (std.mem.indexOfScalar(u8, f, '{') != null) return;
                        i = end;
                    }
                }
            }
            if (!has or c.star_args != null or c.star_kwargs != null) return;
            var parts = std.ArrayList(*Node).empty;
            var buf = std.ArrayList(u8).empty;
            var auto: usize = 0;
            var i: usize = 0;
            while (i < tmpl.len) {
                const ch = tmpl[i];
                if ((ch == '{' or ch == '}') and i + 1 < tmpl.len and tmpl[i + 1] == ch) {
                    try buf.append(v.a, ch);
                    i += 2;
                    continue;
                }
                if (ch != '{') {
                    try buf.append(v.a, ch);
                    i += 1;
                    continue;
                }
                const end = std.mem.indexOfScalarPos(u8, tmpl, i, '}') orelse return;
                const field = tmpl[i + 1 .. end];
                i = end + 1;
                try parts.append(v.a, try v.lit(n, try v.a.dupe(u8, buf.items)));
                buf.clearRetainingCapacity();
                var spec: ?[]const u8 = null;
                var conv: u8 = 0;
                var body = field;
                if (std.mem.indexOfScalar(u8, body, ':')) |k| {
                    spec = body[k + 1 ..];
                    body = body[0..k];
                }
                if (std.mem.indexOfScalar(u8, body, '!')) |k| {
                    if (k + 1 < body.len) conv = body[k + 1];
                    body = body[0..k];
                }
                const first_end = std.mem.indexOfAny(u8, body, ".[") orelse body.len;
                const head = body[0..first_end];
                var e: *Node = undefined;
                if (head.len == 0 or std.ascii.isDigit(head[0])) {
                    const idx = if (head.len == 0) blk: {
                        auto += 1;
                        break :blk auto - 1;
                    } else std.fmt.parseInt(usize, head, 10) catch return;
                    if (idx >= c.args.len) return;
                    e = try clone.node(v.a, c.args[idx]);
                } else {
                    var found: ?*Node = null;
                    for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, head)) {
                        found = kw.value;
                    };
                    e = try clone.node(v.a, found orelse return);
                }
                var rest = body[first_end..];
                while (rest.len > 0) {
                    if (rest[0] == '.') {
                        const ne = std.mem.indexOfAny(u8, rest[1..], ".[") orelse rest.len - 1;
                        e = try v.mkNode(n, .member, .{ .member = .{ .target = e, .name = rest[1 .. 1 + ne] } });
                        rest = rest[1 + ne ..];
                    } else if (rest[0] == '[') {
                        const close = std.mem.indexOfScalar(u8, rest, ']') orelse return;
                        const key = rest[1..close];
                        const kn = if (key.len > 0 and std.ascii.isDigit(key[0]))
                            try v.mkNode(n, .int_literal, .{ .int_literal = .{ .text = key, .value = std.fmt.parseInt(i128, key, 10) catch return } })
                        else
                            try v.lit(n, key);
                        e = try v.mkNode(n, .index, .{ .index = .{ .target = e, .index = kn } });
                        rest = rest[close + 1 ..];
                    } else return;
                }
                if (conv == 'r' or conv == 's' or conv == 'a') {
                    const fname: []const u8 = if (conv == 'r') "repr" else if (conv == 's') "str" else "ascii";
                    const args = try v.a.alloc(*Node, 1);
                    args[0] = e;
                    e = try v.mkNode(n, .call, .{ .call = .{ .callee = try v.mkNode(n, .identifier, .{ .identifier = .{ .name = fname } }), .args = args } });
                }
                e.format_spec = spec;
                try parts.append(v.a, e);
            }
            try parts.append(v.a, try v.lit(n, try v.a.dupe(u8, buf.items)));
            n.kind = .fstring;
            n.data = .{ .fstring = .{ .parts = parts.items } };
        }
        fn visit(v: @This(), n: *Node) void {
            ast.forEachChild(n, v, visit);
            if (n.kind == .call and n.data.call.callee.kind == .member and
                std.mem.eql(u8, n.data.call.callee.data.member.name, "format") and
                n.data.call.callee.data.member.target.kind == .string_literal) v.rewrite(n) catch {};
        }
    };
    for (program.data.program.body) |st| V.visit(.{ .a = a }, st);
}

/// `str.strip` (the linker spells it `__zy_str_strip`), `list.append`...
/// taken as a value: `lambda s, a=None: s.strip(a)`. null if `n` is not one.
fn unboundLambda(al: std.mem.Allocator, n: *Node) ?*Node {
    var tn: []const u8 = undefined;
    var mn: []const u8 = undefined;
    if (n.kind == .identifier) {
        const id = n.data.identifier.name;
        if (std.mem.startsWith(u8, id, "__zy_str_")) {
            tn = "str";
            mn = id["__zy_str_".len..];
        } else if (std.mem.startsWith(u8, id, "__zy_bytes_")) {
            tn = "bytes";
            mn = id["__zy_bytes_".len..];
        } else if (std.mem.startsWith(u8, id, "__zy_int_")) {
            tn = "int";
            mn = id["__zy_int_".len..];
        } else if (std.mem.startsWith(u8, id, "__zy_float_")) {
            tn = "float";
            mn = id["__zy_float_".len..];
        } else return null;
        if (@import("../stdlib/mod.zig").findSymbol(id) != null) return null;
    } else if (n.kind == .member and n.data.member.target.kind == .identifier) {
        tn = n.data.member.target.data.identifier.name;
        mn = n.data.member.name;
    } else return null;
    const inL = struct {
        fn f(list: []const []const u8, x: []const u8) bool {
            for (list) |e| if (std.mem.eql(u8, e, x)) return true;
            return false;
        }
    }.f;
    if (!inL(&[_][]const u8{ "str", "list", "dict", "set", "bytes", "tuple", "frozenset", "int", "float" }, tn)) return null;
    const zero = [_][]const u8{ "bit_length", "bit_count", "conjugate", "is_integer", "as_integer_ratio", "hex", "upper", "lower", "title", "capitalize", "casefold", "swapcase", "isdigit", "isalpha", "isspace", "isupper", "islower", "isalnum", "isidentifier", "isnumeric", "isdecimal", "splitlines", "copy", "clear", "keys", "values", "items", "reverse", "sort", "pop" };
    const opt = [_][]const u8{ "strip", "lstrip", "rstrip", "split", "rsplit" };
    const one = [_][]const u8{ "startswith", "endswith", "find", "rfind", "index", "count", "join", "append", "extend", "add", "remove", "discard", "get", "__contains__", "update", "zfill", "center", "ljust", "rjust", "partition", "rpartition", "encode", "decode", "union", "intersection", "difference" };
    const arity: usize = if (inL(&zero, mn)) 0 else if (inL(&opt, mn) or inL(&one, mn)) 1 else if (std.mem.eql(u8, mn, "replace")) 2 else return null;
    const params = al.alloc(ast.Param, arity + 1) catch return null;
    const args = al.alloc(*Node, arity) catch return null;
    params[0] = .{ .name = "__zy_um_self" };
    for (0..arity) |i| {
        const pn = std.fmt.allocPrint(al, "__zy_um{d}", .{i}) catch return null;
        params[i + 1] = .{ .name = pn };
        if (inL(&opt, mn)) {
            const d = al.create(Node) catch return null;
            d.* = .{ .kind = .none_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .none_literal = {} } };
            params[i + 1].default = d;
        }
        const id = al.create(Node) catch return null;
        id.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = pn } } };
        args[i] = id;
    }
    const recv = al.create(Node) catch return null;
    recv.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = "__zy_um_self" } } };
    const callee = al.create(Node) catch return null;
    callee.* = .{ .kind = .member, .line = n.line, .col = n.col, .file = n.file, .data = .{ .member = .{ .target = recv, .name = mn } } };
    const call = al.create(Node) catch return null;
    call.* = .{ .kind = .call, .line = n.line, .col = n.col, .file = n.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
    const lam = al.create(Node) catch return null;
    lam.* = .{ .kind = .lambda_expr, .line = n.line, .col = n.col, .file = n.file, .data = .{ .lambda_expr = .{ .params = params, .body = call } } };
    return lam;
}

/// `f = str.strip` (an assignment of an unbound method of a built-in type):
/// a lambda, early, so the later lambda passes see it.
pub fn unboundTypeMethodValues(program: *Node, a: std.mem.Allocator) void {
    const V = struct {
        fn visit(al: std.mem.Allocator, n: *Node) void {
            ast.forEachChild(n, al, visit);
            if (n.kind == .assign) if (unboundLambda(al, n.data.assign.value)) |lam| {
                n.data.assign.value = lam;
            };
        }
    };
    for (program.data.program.body) |st| V.visit(a, st);
}

/// `map(obj.method, xs)` with a method of an object or a class (`self`,
/// `cls`): the comprehension that calls it, `[obj.method(v) for v in xs]`
/// (a bound method of a class parameter is not a value to capture).
pub fn mapBoundMethods(a: std.mem.Allocator, program: *Node) !void {
    const V = struct {
        a: std.mem.Allocator,
        n: usize = 0,
        fn visit(v: *@This(), node: *Node) void {
            ast.forEachChild(node, v, visit);
            if (node.kind != .call or node.data.call.callee.kind != .identifier) return;
            const c = node.data.call;
            if (!std.mem.eql(u8, c.callee.data.identifier.name, "map") or c.args.len != 2 or c.kwargs.len != 0) return;
            const f = c.args[0];
            if (f.kind != .member or f.data.member.target.kind != .identifier) return;
            const tn = f.data.member.target.data.identifier.name;
            if (!std.mem.eql(u8, tn, "self") and !std.mem.eql(u8, tn, "cls")) return;
            v.n += 1;
            const vn = std.fmt.allocPrint(v.a, "__zy_mv{d}", .{v.n}) catch return;
            const id = v.a.create(Node) catch return;
            id.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = vn } } };
            const args = v.a.alloc(*Node, 1) catch return;
            args[0] = id;
            const call = v.a.create(Node) catch return;
            call.* = .{ .kind = .call, .line = node.line, .col = node.col, .file = node.file, .data = .{ .call = .{ .callee = f, .args = args } } };
            const clauses = v.a.alloc(ast.CompClause, 1) catch return;
            clauses[0] = .{ .var_name = vn, .iter = c.args[1] };
            node.kind = .list_comp;
            node.data = .{ .list_comp = .{ .element = call, .clauses = clauses } };
        }
    };
    var v = V{ .a = a };
    for (program.data.program.body) |st| v.visit(st);
}

/// `type` (or another Zig primitive type name) bound as a local variable of
/// a function (`for ext, type in ...`, `type = words[0]`): Zig does not allow
/// a name that shadows a primitive, and binding it makes it local in the
/// whole function, so every use there is renamed (`type__zy`).
pub fn localPrimitiveNames(a: std.mem.Allocator, program: *Node) !void {
    const prims = [_][]const u8{ "type", "bool", "void", "anyerror", "noreturn", "isize", "usize", "f16", "f32", "f64", "f80", "f128", "u8", "i8", "u16", "i16", "u32", "i32", "u64", "i64", "u128", "i128", "c_int", "c_char", "c_long" };
    const B = struct {
        name: []const u8,
        hit: bool = false,
        fn go(b: *@This(), x: *Node) void {
            if (b.hit or x.kind == .function_def or x.kind == .lambda_expr or x.kind == .class_def) return;
            switch (x.kind) {
                .assign => if (x.data.assign.target_node == null and std.mem.eql(u8, x.data.assign.target, b.name)) {
                    b.hit = true;
                },
                .tuple_unpack => for (x.data.tuple_unpack.targets) |t| if (std.mem.eql(u8, t, b.name)) {
                    b.hit = true;
                },
                .for_stmt => if (std.mem.eql(u8, x.data.for_stmt.var_name, b.name)) {
                    b.hit = true;
                },
                else => {},
            }
            ast.forEachChild(x, b, go);
        }
    };
    const R = struct {
        name: []const u8,
        new: []const u8,
        fn go(r: *const @This(), n: *Node) void {
            switch (n.kind) {
                .identifier => if (std.mem.eql(u8, n.data.identifier.name, r.name)) {
                    n.data.identifier.name = r.new;
                },
                .assign => if (n.data.assign.target_node == null and std.mem.eql(u8, n.data.assign.target, r.name)) {
                    n.data.assign.target = r.new;
                },
                .aug_assign => if (n.data.aug_assign.target_node == null and std.mem.eql(u8, n.data.aug_assign.target, r.name)) {
                    n.data.aug_assign.target = r.new;
                },
                .for_stmt => if (std.mem.eql(u8, n.data.for_stmt.var_name, r.name)) {
                    n.data.for_stmt.var_name = r.new;
                },
                .tuple_unpack => for (n.data.tuple_unpack.targets) |*t| if (std.mem.eql(u8, t.*, r.name)) {
                    t.* = r.new;
                },
                else => {},
            }
            ast.forEachChild(n, r, go);
        }
    };
    const V = struct {
        a: std.mem.Allocator,
        fn visit(v: *@This(), n: *Node) void {
            if (n.kind == .function_def) {
                const fd = n.data.function_def;
                for (prims) |p| {
                    var is_param = false;
                    for (fd.params) |prm| if (std.mem.eql(u8, prm.name, p)) {
                        is_param = true;
                    };
                    if (is_param) continue;
                    var b = B{ .name = p };
                    for (fd.body) |s| B.go(&b, s);
                    if (!b.hit) continue;
                    const r = R{ .name = p, .new = std.fmt.allocPrint(v.a, "{s}__zy", .{p}) catch return };
                    for (fd.body) |s| R.go(&r, s);
                }
            }
            ast.forEachChild(n, v, visit);
        }
    };
    var v = V{ .a = a };
    for (program.data.program.body) |st| V.visit(&v, st);
}

/// `X = (...)` and later, at the top of the module, `X = {... for ... in X}`:
/// the second binding reads the first and may have another type. The first
/// binding takes its own name up to (and including) the statement that
/// rebinds it; functions are left alone, they read the final one. A name some
/// function declares `global` is not touched.
pub fn moduleRebinds(a: std.mem.Allocator, program: *Node) !void {
    const body = program.data.program.body;
    var globals = std.StringHashMap(void).init(a);
    const G = struct {
        fn go(g: *std.StringHashMap(void), n: *Node) void {
            if (n.kind == .global_stmt) for (n.data.global_stmt.names) |nm| g.put(nm, {}) catch {};
            ast.forEachChild(n, g, go);
        }
    };
    for (body) |st| G.go(&globals, st);
    const Reads = struct {
        name: []const u8,
        hit: bool = false,
        fn go(r: *@This(), n: *Node) void {
            if (r.hit or n.kind == .function_def or n.kind == .class_def or n.kind == .lambda_expr) return;
            if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, r.name)) {
                r.hit = true;
                return;
            }
            ast.forEachChild(n, r, go);
        }
    };
    const Ren = struct {
        name: []const u8,
        new: []const u8,
        fn go(r: *const @This(), n: *Node) void {
            if (n.kind == .function_def or n.kind == .class_def or n.kind == .lambda_expr) return;
            if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, r.name)) n.data.identifier.name = r.new;
            ast.forEachChild(n, r, go);
        }
    };
    var funcs = std.StringHashMap(void).init(a);
    for (body) |st| if (st.kind == .function_def) try funcs.put(st.data.function_def.name, {});
    var classes = std.StringHashMap(void).init(a);
    for (body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, {});
    const Calls = struct {
        name: []const u8,
        funcs: *std.StringHashMap(void),
        unsafe: bool = false,
        fn go(c: *@This(), n: *Node) void {
            if (c.unsafe or n.kind == .function_def or n.kind == .class_def or n.kind == .lambda_expr) return;
            if (n.kind == .call) {
                const callee = n.data.call.callee;
                if (callee.kind == .identifier and c.funcs.contains(callee.data.identifier.name)) c.unsafe = true;
                if (callee.kind == .member) {
                    const t = callee.data.member.target;
                    if (!(t.kind == .identifier and std.mem.eql(u8, t.data.identifier.name, c.name))) c.unsafe = true;
                }
            }
            ast.forEachChild(n, c, go);
        }
    };
    var counter: usize = 0;
    var j: usize = 0;
    while (j < body.len) : (j += 1) {
        const s2 = body[j];
        if (s2.kind != .assign or s2.data.assign.target_node != null) continue;
        const name = s2.data.assign.target;
        if (globals.contains(name)) continue;
        var rd = Reads{ .name = name };
        Reads.go(&rd, s2.data.assign.value);
        if (!rd.hit) continue;
        // The previous top-level binding.
        var i: usize = j;
        var found = false;
        while (i > 0) {
            i -= 1;
            const s1 = body[i];
            if (s1.kind == .assign and s1.data.assign.target_node == null and std.mem.eql(u8, s1.data.assign.target, name)) {
                found = true;
                break;
            }
        }
        if (!found) continue;
        // A call in between could run a function that reads the global and
        // must see the first binding: then nothing is renamed.
        var safe = Calls{ .name = name, .funcs = &funcs };
        var k0 = i + 1;
        while (k0 < j) : (k0 += 1) Calls.go(&safe, body[k0]);
        Calls.go(&safe, s2.data.assign.value);
        if (safe.unsafe) continue;
        // The first binding a class (`X = X__zy_l1`, the linker's for a
        // `class X` the module binds again, as in `X = X()`): the reads up
        // to the rebinding name the class itself, and no variable holds it
        // (a class is no value a module variable can keep as its type).
        const first = body[i].data.assign.value;
        if (first.kind == .identifier and classes.contains(first.data.identifier.name)) {
            const r = Ren{ .name = name, .new = first.data.identifier.name };
            var k = i + 1;
            while (k < j) : (k += 1) Ren.go(&r, body[k]);
            Ren.go(&r, s2.data.assign.value);
            body[i].* = .{ .kind = .pass_stmt, .line = body[i].line, .col = body[i].col, .file = body[i].file, .data = .{ .pass_stmt = {} } };
            continue;
        }
        counter += 1;
        const new = try std.fmt.allocPrint(a, "{s}__zy_pre{d}", .{ name, counter });
        body[i].data.assign.target = new;
        const r = Ren{ .name = name, .new = new };
        var k = i + 1;
        while (k < j) : (k += 1) Ren.go(&r, body[k]);
        Ren.go(&r, s2.data.assign.value);
    }
}

/// `Cls.__module__ = "name"` at module level (tomllib does it): the class's
/// `__module__` reads that text from then on; the assignment itself goes.
pub fn classModuleAssign(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(void).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, {});
    var over = std.StringHashMap([]const u8).init(a);
    var keep = std.ArrayList(*Node).empty;
    for (program.data.program.body) |st| {
        if (st.kind == .assign) if (st.data.assign.target_node) |tn| if (tn.kind == .member and std.mem.eql(u8, tn.data.member.name, "__module__") and
            tn.data.member.target.kind == .identifier and classes.contains(tn.data.member.target.data.identifier.name) and
            st.data.assign.value.kind == .string_literal)
        {
            try over.put(tn.data.member.target.data.identifier.name, st.data.assign.value.data.string_literal.value);
            continue;
        };
        try keep.append(a, st);
    }
    if (over.count() == 0) return;
    program.data.program.body = keep.items;
    const V = struct {
        o: *std.StringHashMap([]const u8),
        fn visit(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, visit);
            if (n.kind == .member and std.mem.eql(u8, n.data.member.name, "__module__") and n.data.member.target.kind == .identifier) {
                if (v.o.get(n.data.member.target.data.identifier.name)) |val| {
                    n.* = .{ .kind = .string_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .string_literal = .{ .value = val } } };
                }
            }
        }
    };
    var v = V{ .o = &over };
    for (program.data.program.body) |st| V.visit(&v, st);
}

/// `x.__class__` read is `type(x)` (also for a number or a string, which
/// have no fields: `other.__class__ is self.__class__` with `other` an int).
/// (An assignment to it is left alone.)
pub fn classOfName(a: std.mem.Allocator, program: *Node) !void {
    const V = struct {
        a: std.mem.Allocator,
        store: ?*Node = null,
        /// Inside a function that binds `type` itself (a parameter, a
        /// local): `type` there is not the builtin.
        shadowed: usize = 0,
        fn visit(v: *@This(), n: *Node) void {
            if (n.kind == .assign) if (n.data.assign.target_node) |tn| if (tn.kind == .member and std.mem.eql(u8, tn.data.member.name, "__class__")) {
                v.store = tn;
            };
            const binds_type = n.kind == .function_def and blk: {
                for (n.data.function_def.params) |p| if (std.mem.eql(u8, p.name, "type")) break :blk true;
                break :blk @import("../static_none.zig").binds(n.data.function_def.body, "type");
            };
            if (binds_type) v.shadowed += 1;
            ast.forEachChild(n, v, visit);
            if (binds_type) v.shadowed -= 1;
            const inner = n;
            if (v.shadowed > 0 or inner == v.store or inner.kind != .member or !std.mem.eql(u8, inner.data.member.name, "__class__")) return;
            const callee = v.a.create(Node) catch return;
            callee.* = .{ .kind = .identifier, .line = inner.line, .col = inner.col, .file = inner.file, .data = .{ .identifier = .{ .name = "type" } } };
            const args = v.a.alloc(*Node, 1) catch return;
            args[0] = inner.data.member.target;
            inner.* = .{ .kind = .call, .line = inner.line, .col = inner.col, .file = inner.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
        }
    };
    var v = V{ .a = a };
    for (program.data.program.body) |st| V.visit(&v, st);
}

/// Attributes on functions (`f.calls = 0`, `wrapper.hits += 1`, read as
/// `f.calls`): each `(function, attribute)` that the program assigns becomes
/// a module global `__zy_fa_<f>_<attr>`, declared `global` in the functions
/// that assign it. (Per definition, which is what a decorator applied once
/// per function gives.)
/// A decorator that only sets attributes on the function and returns it
/// (`def deco(f): f.tag = name; return f`, maybe made by `tag(name)`): the
/// assignments after the `def`, with the factory's arguments in place.
pub fn attrDecorators(a: std.mem.Allocator, program: *Node) !void {
    // Every function definition, at any depth, by name.
    var funcs = std.StringHashMap(*Node).init(a);
    const Collect = struct {
        f: *std.StringHashMap(*Node),
        fn visit(c: *@This(), n: *Node) void {
            if (n.kind == .function_def) c.f.put(n.data.function_def.name, n) catch {};
            if (n.kind == .class_def) return;
            ast.forEachChild(n, c, visit);
        }
    };
    var col = Collect{ .f = &funcs };
    for (program.data.program.body) |st| Collect.visit(&col, st);
    const V = struct {
        a: std.mem.Allocator,
        funcs: *std.StringHashMap(*Node),
        fn isSetter(fnode: *Node) bool {
            const fd = fnode.data.function_def;
            if (fd.params.len != 1 or fd.decorators.len != 0 or fd.body.len < 2) return false;
            const p = fd.params[0].name;
            for (fd.body[0 .. fd.body.len - 1]) |st| {
                if (st.kind != .assign) return false;
                const t = st.data.assign.target_node orelse return false;
                if (t.kind != .member or t.data.member.target.kind != .identifier or !std.mem.eql(u8, t.data.member.target.data.identifier.name, p)) return false;
            }
            const last = fd.body[fd.body.len - 1];
            if (last.kind != .return_stmt) return false;
            const rv = last.data.return_stmt.value orelse return false;
            return rv.kind == .identifier and std.mem.eql(u8, rv.data.identifier.name, p);
        }
        /// The setter a decorator expression names, with the factory's
        /// parameters bound to the call's arguments.
        fn resolve(v: *@This(), d: *Node, binds: *std.StringHashMap(*Node)) ?*Node {
            if (d.kind == .identifier) {
                const f = v.funcs.get(d.data.identifier.name) orelse return null;
                return if (isSetter(f)) f else null;
            }
            if (d.kind != .call or d.data.call.callee.kind != .identifier or d.data.call.kwargs.len != 0) return null;
            const fac = v.funcs.get(d.data.call.callee.data.identifier.name) orelse return null;
            const fd = fac.data.function_def;
            if (fd.body.len != 2 or fd.body[0].kind != .function_def or fd.body[1].kind != .return_stmt) return null;
            const rv = fd.body[1].data.return_stmt.value orelse return null;
            if (rv.kind != .identifier or !std.mem.eql(u8, rv.data.identifier.name, fd.body[0].data.function_def.name)) return null;
            if (!isSetter(fd.body[0])) return null;
            if (d.data.call.args.len > fd.params.len) return null;
            for (fd.params, 0..) |p, i| {
                if (p.is_vararg or p.is_kwarg) return null;
                const val = if (i < d.data.call.args.len) d.data.call.args[i] else (p.default orelse return null);
                binds.put(p.name, val) catch return null;
            }
            return fd.body[0];
        }
        fn subst(v: *@This(), e: *Node, binds: *std.StringHashMap(*Node)) *Node {
            const c = clone.node(v.a, e) catch return e;
            const S = struct {
                b: *std.StringHashMap(*Node),
                a: std.mem.Allocator,
                fn walk(s: @This(), n: *Node) void {
                    if (n.kind == .identifier) if (s.b.get(n.data.identifier.name)) |val| {
                        const line = n.line;
                        const colm = n.col;
                        n.* = (clone.node(s.a, val) catch return).*;
                        n.line = line;
                        n.col = colm;
                        return;
                    };
                    ast.forEachChild(n, s, walk);
                }
            };
            S.walk(.{ .b = binds, .a = v.a }, c);
            return c;
        }
        /// The statements of a body, with the attribute decorators unrolled.
        fn body(v: *@This(), stmts: []*Node) []*Node {
            var out = std.ArrayList(*Node).empty;
            var changed = false;
            for (stmts) |st| {
                out.append(v.a, st) catch return stmts;
                if (st.kind != .function_def) continue;
                const fd = &st.data.function_def;
                if (fd.class_name != null or fd.decorators.len == 0) continue;
                // Only the innermost decorators (applied first) can be
                // unrolled in place.
                var keep = fd.decorators.len;
                var extra = std.ArrayList(*Node).empty;
                while (keep > 0) {
                    var binds = std.StringHashMap(*Node).init(v.a);
                    const setter = v.resolve(fd.decorators[keep - 1], &binds) orelse break;
                    const sd = setter.data.function_def;
                    const p = sd.params[0].name;
                    binds.put(p, v.ident(st, fd.name)) catch break;
                    for (sd.body[0 .. sd.body.len - 1]) |as| {
                        const nt = v.a.create(Node) catch break;
                        nt.* = .{ .kind = .member, .line = st.line, .col = st.col, .file = st.file, .data = .{ .member = .{ .target = v.ident(st, fd.name), .name = as.data.assign.target_node.?.data.member.name } } };
                        const na = v.a.create(Node) catch break;
                        na.* = .{ .kind = .assign, .line = st.line, .col = st.col, .file = st.file, .data = .{ .assign = .{ .target = "", .target_node = nt, .value = v.subst(as.data.assign.value, &binds) } } };
                        extra.append(v.a, na) catch break;
                    }
                    keep -= 1;
                }
                if (extra.items.len == 0) continue;
                // Decorators listed outermost first: the applied one is last.
                fd.decorators = fd.decorators[0..keep];
                out.appendSlice(v.a, extra.items) catch return stmts;
                changed = true;
            }
            return if (changed) out.items else stmts;
        }
        fn ident(v: *@This(), at: *Node, name: []const u8) *Node {
            const n = v.a.create(Node) catch @panic("OOM");
            n.* = .{ .kind = .identifier, .line = at.line, .col = at.col, .file = at.file, .data = .{ .identifier = .{ .name = name } } };
            return n;
        }
        fn visit(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, visit);
            if (n.kind == .function_def) n.data.function_def.body = v.body(n.data.function_def.body);
        }
    };
    var v = V{ .a = a, .funcs = &funcs };
    for (program.data.program.body) |st| V.visit(&v, st);
    program.data.program.body = v.body(program.data.program.body);
}

/// A class defined inside a function (`def t(): class D: ...`) whose body
/// reads none of the function's own names: moved to module level as
/// `D__zy_r9NN` (displayed as `D`), and the function's references to `D`
/// renamed. It is the same class each call, which is what a program that
/// only uses it inside the function can tell; what its class statement runs
/// once the class is made (`__init_subclass__`) runs each call, at its marker.
pub fn liftLocalClasses(a: std.mem.Allocator, program: *Node) !void {
    var counter: usize = 900;
    var out = std.ArrayList(*Node).empty;
    for (program.data.program.body) |st| {
        if (st.kind == .function_def) try liftIn(a, st, &out, &counter);
        // (A method's own: `csv.Sniffer.sniff` makes `class dialect`.)
        if (st.kind == .class_def) for (st.data.class_def.methods) |m| {
            if (m.kind == .function_def) try liftIn(a, m, &out, &counter);
        };
        try out.append(a, st);
    }
    program.data.program.body = out.items;
}

fn liftIn(a: std.mem.Allocator, f: *Node, out: *std.ArrayList(*Node), counter: *usize) !void {
    const fd = &f.data.function_def;
    // (The classes this function lifts follow what `out` holds already.)
    const out_start = out.items.len;
    // The function's own names (parameters and what it assigns).
    var locals = std.StringHashMap(void).init(a);
    for (fd.params) |p| try locals.put(p.name, {});
    const Bound = struct {
        fn walk(l: *std.StringHashMap(void), n: *Node) void {
            switch (n.kind) {
                .assign => if (n.data.assign.target_node == null) l.put(n.data.assign.target, {}) catch {},
                .for_stmt => l.put(n.data.for_stmt.var_name, {}) catch {},
                .function_def, .class_def => return,
                else => {},
            }
            ast.forEachChild(n, l, walk);
        }
    };
    for (fd.body) |st| Bound.walk(&locals, st);
    var renames = std.StringHashMap([]const u8).init(a);
    var keep = std.ArrayList(*Node).empty;
    var made_here = false;
    for (fd.body) |st| {
        if (st.kind == .function_def) try liftIn(a, st, out, counter);
        if (st.kind != .class_def) {
            try keep.append(a, st);
            continue;
        }
        // Reads of the function's names from the class body: not lifted.
        const Reads = struct {
            l: *std.StringHashMap(void),
            hit: bool = false,
            fn walk(r: *@This(), n: *Node) void {
                if (r.hit) return;
                if (n.kind == .identifier and r.l.contains(n.data.identifier.name)) {
                    r.hit = true;
                    return;
                }
                ast.forEachChild(n, r, walk);
            }
        };
        var rd = Reads{ .l = &locals };
        for (st.data.class_def.methods) |m| {
            // (A method's own parameters shadow the function's.)
            var own = std.StringHashMap(void).init(a);
            var lit = locals.keyIterator();
            while (lit.next()) |k| try own.put(k.*, {});
            if (m.kind == .function_def) for (m.data.function_def.params) |p| {
                _ = own.remove(p.name);
            };
            var r2 = Reads{ .l = &own };
            Reads.walk(&r2, m);
            if (r2.hit) rd.hit = true;
        }
        for (st.data.class_def.class_attrs) |ca| Reads.walk(&rd, ca);
        if (rd.hit) {
            // It reads them: made where its statement runs, each call.
            try keep.appendSlice(a, try localClassAtRunTime(a, st, fd.name));
            made_here = true;
            continue;
        }
        const old = st.data.class_def.name;
        const new = try std.fmt.allocPrint(a, "{s}__zy_r{d}", .{ old, counter.* });
        counter.* += 1;
        try renames.put(old, new);
        st.data.class_def.name = new;
        try out.append(a, st);
        // Where the class statement runs, each call: what it runs once the
        // class is made goes there (the linker's marker).
        try keep.append(a, try @import("../modules/mod.zig").Linker.classMarker(a, st));
    }
    if (renames.count() == 0) {
        if (made_here) fd.body = keep.items;
        return;
    }
    fd.body = keep.items;
    const Rn = struct {
        r: *std.StringHashMap([]const u8),
        fn walk(v: *@This(), n: *Node) void {
            if (n.kind == .identifier) if (v.r.get(n.data.identifier.name)) |nm| {
                n.data.identifier.name = nm;
            };
            if (n.kind == .class_def) {
                const cd = &n.data.class_def;
                if (cd.base) |b| if (v.r.get(b)) |nm| {
                    cd.base = nm;
                };
                for (cd.bases) |*b| if (v.r.get(b.*)) |nm| {
                    b.* = nm;
                };
            }
            ast.forEachChild(n, v, walk);
        }
    };
    var rn = Rn{ .r = &renames };
    for (fd.body) |st| Rn.walk(&rn, st);
    // The lifted classes' own references to themselves (and to each other).
    for (out.items[out_start..]) |c| if (c.kind == .class_def) Rn.walk(&rn, c);
}

/// A class statement in a function whose body reads the function's names
/// (`def cmp_to_key(mycmp): class K: def __lt__(s, o): mycmp(...)`): the
/// class is made where the statement runs, as Python makes it, each call:
///
///     def __zy_K_m(self, ...): ...        (its methods: nested functions,
///     __zy_K_x = <value>                   closures of the function; its
///     K = type("K", (bases), {"m": __zy_K_m, "x": __zy_K_x, ...})
///                                          variables, in their order)
///
/// A decorator of a method is applied to its function in the namespace; a
/// name of the class body read by a decorator or a later class variable is
/// its hidden one. The metaclass (`metaclass=M`) makes it in place of `type`,
/// and the class's other keywords go to it; its decorators apply after.
fn localClassAtRunTime(a: std.mem.Allocator, st: *Node, fname: []const u8) ![]*Node {
    const cd = st.data.class_def;
    const cname = cd.name;
    // The class body's names, by their hidden ones, as they are bound.
    var hidden = std.StringHashMap([]const u8).init(a);
    const Rn = struct {
        h: *std.StringHashMap([]const u8),
        fn walk(v: *@This(), n: *Node) void {
            switch (n.kind) {
                // (Their own scopes.)
                .lambda_expr, .function_def, .class_def, .list_comp, .set_comp, .dict_comp => return,
                else => {},
            }
            if (n.kind == .identifier) if (v.h.get(n.data.identifier.name)) |nm| {
                n.data.identifier.name = nm;
            };
            ast.forEachChild(n, v, walk);
        }
    };
    // Methods and class variables in the order the body binds them.
    var items = std.ArrayList(*Node).empty;
    try items.appendSlice(a, cd.methods);
    try items.appendSlice(a, cd.class_attrs);
    std.mem.sort(*Node, items.items, {}, struct {
        fn lt(_: void, x: *Node, y: *Node) bool {
            return x.line < y.line or (x.line == y.line and x.col < y.col);
        }
    }.lt);
    var out = std.ArrayList(*Node).empty;
    var ns = std.ArrayList(u8).empty;
    var names = std.ArrayList([]const u8).empty;
    for (items.items) |it| {
        var rn = Rn{ .h = &hidden };
        switch (it.kind) {
            .function_def => {
                const fdm = &it.data.function_def;
                const name = fdm.name;
                const hid = try std.fmt.allocPrint(a, "__zy_{s}_{s}", .{ cname, name });
                fdm.name = hid;
                fdm.class_name = null;
                // `@d` on the method: `d(f)` in the namespace (innermost first).
                var val = try lcIdent(a, it, hid);
                var di = fdm.decorators.len;
                while (di > 0) {
                    di -= 1;
                    const d = fdm.decorators[di];
                    Rn.walk(&rn, d);
                    const args = try a.alloc(*Node, 1);
                    args[0] = val;
                    const call = try a.create(Node);
                    call.* = .{ .kind = .call, .line = d.line, .col = d.col, .file = d.file, .data = .{ .call = .{ .callee = d, .args = args } } };
                    val = call;
                }
                fdm.decorators = &.{};
                try out.append(a, it);
                if (val.kind == .call) {
                    const vh = try std.fmt.allocPrint(a, "__zy_{s}_{s}__v", .{ cname, name });
                    try out.append(a, try lcAssign(a, it, vh, val));
                    try hidden.put(name, vh);
                } else try hidden.put(name, hid);
                try names.append(a, name);
            },
            .assign => {
                const asn = &it.data.assign;
                if (asn.target_node != null) continue;
                if (asn.bare_annot) continue;
                Rn.walk(&rn, asn.value);
                const name = asn.target;
                const hid = try std.fmt.allocPrint(a, "__zy_{s}_{s}", .{ cname, name });
                asn.target = hid;
                try out.append(a, it);
                try hidden.put(name, hid);
                try names.append(a, name);
            },
            else => {},
        }
    }
    // The namespace: each name once, bound to what it holds last.
    var seen = std.StringHashMap(void).init(a);
    var ri = names.items.len;
    var order = std.ArrayList([]const u8).empty;
    while (ri > 0) {
        ri -= 1;
        if (seen.contains(names.items[ri])) continue;
        try seen.put(names.items[ri], {});
        try order.insert(a, 0, names.items[ri]);
    }
    try ns.print(a, "{{\"__module__\": \"{s}\", \"__qualname__\": \"{s}.<locals>.{s}\"", .{ cd.py_module, ast.displayName(fname), cname });
    for (order.items) |nm| try ns.print(a, ", \"{s}\": {s}", .{ nm, hidden.get(nm).? });
    try ns.appendSlice(a, "}");
    var bases = std.ArrayList(u8).empty;
    for (cd.bases) |b| try bases.print(a, "{s}, ", .{b});
    const maker = cd.metaclass orelse "type";
    const src = try std.fmt.allocPrint(a, "{s} = {s}(\"{s}\", ({s}), {s})\n", .{ cname, maker, cname, bases.items, ns.items });
    var lex = lexer.Lexer.init(a, src);
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const prog = try p.parseProgram();
    const made = prog.data.program.body[0];
    // (Where the class statement is.)
    const Pos = struct {
        at: *const Node,
        fn walk(v: *@This(), n: *Node) void {
            n.line = v.at.line;
            n.col = v.at.col;
            n.file = v.at.file;
            ast.forEachChild(n, v, walk);
        }
    };
    var pos = Pos{ .at = st };
    Pos.walk(&pos, made);
    if (made.data.assign.value.kind == .call) made.data.assign.value.data.call.kwargs = cd.class_kwargs;
    try out.append(a, made);
    // The class's decorators: `K = d(K)`, innermost first.
    var ci = cd.decorators.len;
    while (ci > 0) {
        ci -= 1;
        const d = cd.decorators[ci];
        const args = try a.alloc(*Node, 1);
        args[0] = try lcIdent(a, st, cname);
        const call = try a.create(Node);
        call.* = .{ .kind = .call, .line = d.line, .col = d.col, .file = d.file, .data = .{ .call = .{ .callee = d, .args = args } } };
        try out.append(a, try lcAssign(a, st, cname, call));
    }
    return out.items;
}

fn lcIdent(a: std.mem.Allocator, at: *const Node, name: []const u8) !*Node {
    const n = try a.create(Node);
    n.* = .{ .kind = .identifier, .line = at.line, .col = at.col, .file = at.file, .data = .{ .identifier = .{ .name = name } } };
    return n;
}

fn lcAssign(a: std.mem.Allocator, at: *const Node, target: []const u8, value: *Node) !*Node {
    const n = try a.create(Node);
    n.* = .{ .kind = .assign, .line = at.line, .col = at.col, .file = at.file, .data = .{ .assign = .{ .target = target, .value = value } } };
    return n;
}

/// `__add__, __radd__ = _fallbacks(operator.add)` in a class body, with
/// `_fallbacks` defined in that body returning functions it defines: each
/// becomes a method of its own, the factory's parameters replaced by the
/// arguments (`fractions` builds its operators this way).
pub fn classBodyFactories(a: std.mem.Allocator, program: *Node) !void {
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = &st.data.class_def;
        var methods = std.ArrayList(*Node).empty;
        try methods.appendSlice(a, cd.methods);
        var attrs = std.ArrayList(*Node).empty;
        var used = std.StringHashMap(void).init(a);
        var changed = false;
        for (cd.class_attrs) |ca| {
            var targets: []const []const u8 = &.{};
            var value: ?*Node = null;
            if (ca.kind == .tuple_unpack and ca.data.tuple_unpack.target_nodes.len == 0) {
                targets = ca.data.tuple_unpack.targets;
                value = ca.data.tuple_unpack.value;
            } else if (ca.kind == .assign and ca.data.assign.target_node == null) {
                const one = try a.alloc([]const u8, 1);
                one[0] = ca.data.assign.target;
                targets = one;
                value = ca.data.assign.value;
            }
            const v = value orelse {
                try attrs.append(a, ca);
                continue;
            };
            if (v.kind != .call or v.data.call.callee.kind != .identifier or v.data.call.kwargs.len > 0 or v.data.call.star_args != null) {
                try attrs.append(a, ca);
                continue;
            }
            const fname = v.data.call.callee.data.identifier.name;
            var factory: ?*Node = null;
            for (cd.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, fname)) {
                factory = m;
            };
            const f = factory orelse {
                try attrs.append(a, ca);
                continue;
            };
            const ffd = f.data.function_def;
            // What it returns: the names of functions it defines.
            var ret: ?*Node = null;
            for (ffd.body) |b| if (b.kind == .return_stmt) {
                ret = b.data.return_stmt.value;
            };
            const r = ret orelse {
                try attrs.append(a, ca);
                continue;
            };
            const rnames: []*Node = if (r.kind == .tuple) r.data.tuple.elements else blk: {
                const one = try a.alloc(*Node, 1);
                one[0] = r;
                break :blk one;
            };
            // (The parameters not given take their defaults.)
            const given = v.data.call.args.len;
            const bindable = given <= ffd.params.len and for (ffd.params[given..]) |p| {
                if (p.default == null or p.is_vararg or p.is_kwarg) break false;
            } else true;
            if (rnames.len != targets.len or !bindable) {
                try attrs.append(a, ca);
                continue;
            }
            var ok = true;
            var made = std.ArrayList(*Node).empty;
            for (rnames, targets) |rn, tg| {
                if (rn.kind != .identifier) {
                    ok = false;
                    break;
                }
                var inner: ?*Node = null;
                for (ffd.body) |b| if (b.kind == .function_def and std.mem.eql(u8, b.data.function_def.name, rn.data.identifier.name)) {
                    inner = b;
                };
                const inn = inner orelse {
                    ok = false;
                    break;
                };
                const m = try clone.node(a, inn);
                m.data.function_def.name = tg;
                m.data.function_def.class_name = cd.name;
                // The factory's parameters: the arguments.
                const Sub = struct {
                    a2: std.mem.Allocator,
                    params: []ast.Param,
                    args: []*Node,
                    fn walk(sv: *@This(), n: *Node) void {
                        if (n.kind == .identifier) {
                            for (sv.params, 0..) |p, i| if (std.mem.eql(u8, p.name, n.data.identifier.name)) {
                                const c = clone.node(sv.a2, sv.args[i]) catch return;
                                n.* = c.*;
                                return;
                            };
                        }
                        ast.forEachChild(n, sv, walk);
                    }
                };
                // An argument that is a name of the class body (`_add`, a
                // method or a class variable): in a method it is read
                // through the class (`F._add`), the same object.
                const args = try a.alloc(*Node, ffd.params.len);
                for (args, 0..) |*o, ai| {
                    const arg = if (ai < given) v.data.call.args[ai] else ffd.params[ai].default.?;
                    o.* = arg;
                    if (arg.kind != .identifier) continue;
                    const an = arg.data.identifier.name;
                    var own = false;
                    for (cd.methods) |mm| if (mm.kind == .function_def and std.mem.eql(u8, mm.data.function_def.name, an)) {
                        own = true;
                    };
                    for (cd.class_attrs) |x| if (x.kind == .assign and x.data.assign.target_node == null and std.mem.eql(u8, x.data.assign.target, an)) {
                        own = true;
                    };
                    if (!own) continue;
                    const cls_id = try a.create(Node);
                    cls_id.* = .{ .kind = .identifier, .line = arg.line, .col = arg.col, .file = arg.file, .data = .{ .identifier = .{ .name = cd.name } } };
                    const mem = try a.create(Node);
                    mem.* = .{ .kind = .member, .line = arg.line, .col = arg.col, .file = arg.file, .data = .{ .member = .{ .target = cls_id, .name = an } } };
                    o.* = mem;
                }
                var sub = Sub{ .a2 = a, .params = ffd.params, .args = args };
                for (m.data.function_def.body) |b| Sub.walk(&sub, b);
                // The receiver is `self` in a method (the generator names it so).
                if (m.data.function_def.params.len > 0 and !std.mem.eql(u8, m.data.function_def.params[0].name, "self")) {
                    const old_self = m.data.function_def.params[0].name;
                    m.data.function_def.params[0].name = "self";
                    const RnSelf = struct {
                        from: []const u8,
                        fn walk(rv: *@This(), n: *Node) void {
                            if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, rv.from)) n.data.identifier.name = "self";
                            if (n.kind == .function_def or n.kind == .lambda_expr) return;
                            ast.forEachChild(n, rv, walk);
                        }
                    };
                    var rs = RnSelf{ .from = old_self };
                    for (m.data.function_def.body) |b| RnSelf.walk(&rs, b);
                }
                try made.append(a, m);
            }
            if (!ok) {
                try attrs.append(a, ca);
                continue;
            }
            try methods.appendSlice(a, made.items);
            try used.put(fname, {});
            changed = true;
        }
        if (!changed) continue;
        // The factories themselves are no methods.
        var keep = std.ArrayList(*Node).empty;
        for (methods.items) |m| {
            if (m.kind == .function_def and used.contains(m.data.function_def.name)) continue;
            try keep.append(a, m);
        }
        cd.methods = keep.items;
        cd.class_attrs = attrs.items;
    }
}

/// `[lambda: i for i in xs]`: in Python each lambda sees the comprehension's
/// variable, not the value of its turn (all see the last `i`). Such a
/// comprehension becomes a nested function with the same loops, called in
/// its place, where `loopVarCells` gives the loop variable a shared cell.
pub fn comprehensionClosures(a: std.mem.Allocator, program: *Node) !void {
    const V = struct {
        const Self = @This();
        a: std.mem.Allocator,
        n: usize = 0,
        defs: std.ArrayList(*Node) = .empty,

        fn mk(v: *@This(), at: *Node, kind: ast.NodeKind, data: Node.Data) !*Node {
            const x = try v.a.create(Node);
            x.* = .{ .kind = kind, .line = at.line, .col = at.col, .file = at.file, .data = data };
            return x;
        }
        fn ident(v: *@This(), at: *Node, name: []const u8) !*Node {
            return v.mk(at, .identifier, .{ .identifier = .{ .name = name } });
        }
        fn readsVars(clauses: []const ast.CompClause, parts: []const *Node) bool {
            for (clauses) |c| {
                if (std.mem.indexOfScalar(u8, c.var_name, ',') != null) return false;
            }
            for (clauses) |c| for (parts) |p| {
                if (loopVarCellsReads(p, c.var_name)) return true;
            };
            return false;
        }
        /// The comprehension `x` as a call to a new function (in `defs`),
        /// or null when it does not need one.
        fn lift(v: *@This(), x: *Node) !?*Node {
            var clauses: []ast.CompClause = undefined;
            var parts: [2]*Node = undefined;
            var np: usize = 1;
            switch (x.kind) {
                .list_comp, .set_comp => {
                    const c = if (x.kind == .list_comp) x.data.list_comp else x.data.set_comp;
                    clauses = c.clauses;
                    parts[0] = c.element;
                },
                .dict_comp => {
                    clauses = x.data.dict_comp.clauses;
                    parts[0] = x.data.dict_comp.key;
                    parts[1] = x.data.dict_comp.value;
                    np = 2;
                },
                else => return null,
            }
            if (!readsVars(clauses, parts[0..np])) return null;
            v.n += 1;
            const fname = try std.fmt.allocPrint(v.a, "__zy_compfn{d}", .{v.n});
            const res = try std.fmt.allocPrint(v.a, "__zy_compres{d}", .{v.n});
            // __r = [] / set() / {}
            const init: *Node = switch (x.kind) {
                .list_comp => try v.mk(x, .list, .{ .list = .{ .elements = &.{} } }),
                .dict_comp => try v.mk(x, .dict, .{ .dict = .{ .entries = &.{} } }),
                else => try v.mk(x, .call, .{ .call = .{ .callee = try v.ident(x, "set"), .args = &.{} } }),
            };
            const asg = try v.mk(x, .assign, .{ .assign = .{ .target = res, .value = init } });
            // The innermost statement: append / add / store.
            var inner: *Node = undefined;
            if (x.kind == .dict_comp) {
                const ix = try v.mk(x, .index, .{ .index = .{ .target = try v.ident(x, res), .index = parts[0] } });
                inner = try v.mk(x, .assign, .{ .assign = .{ .target = "", .value = parts[1], .target_node = ix } });
            } else {
                const m = try v.mk(x, .member, .{ .member = .{ .target = try v.ident(x, res), .name = if (x.kind == .list_comp) "append" else "add" } });
                const args = try v.a.alloc(*Node, 1);
                args[0] = parts[0];
                const call = try v.mk(x, .call, .{ .call = .{ .callee = m, .args = args } });
                inner = try v.mk(x, .expr_stmt, .{ .expr_stmt = .{ .expr = call } });
            }
            // The loops, innermost first.
            var i = clauses.len;
            while (i > 0) {
                i -= 1;
                const c = clauses[i];
                if (c.cond) |cond| {
                    const b = try v.a.alloc(*Node, 1);
                    b[0] = inner;
                    inner = try v.mk(x, .if_stmt, .{ .if_stmt = .{ .cond = cond, .then_body = b, .else_body = null } });
                }
                const b = try v.a.alloc(*Node, 1);
                b[0] = inner;
                inner = try v.mk(x, .for_stmt, .{ .for_stmt = .{ .var_name = c.var_name, .iter = c.iter, .body = b } });
            }
            const ret = try v.mk(x, .return_stmt, .{ .return_stmt = .{ .value = try v.ident(x, res) } });
            const fbody = try v.a.alloc(*Node, 3);
            fbody[0] = asg;
            fbody[1] = inner;
            fbody[2] = ret;
            const def = try v.mk(x, .function_def, .{ .function_def = .{ .name = fname, .params = &.{}, .body = fbody } });
            try v.defs.append(v.a, def);
            return try v.mk(x, .call, .{ .call = .{ .callee = try v.ident(x, fname), .args = &.{} } });
        }
        /// Rewrites the comprehensions inside `n` (not inside nested
        /// functions: their bodies are statement lists of their own).
        fn exprs(v: *@This(), n: *Node) void {
            const W = struct {
                v: *Self,
                fn go(w: *@This(), y: *Node) void {
                    if (y.kind == .function_def or y.kind == .class_def) return;
                    // Outer first: an inner comprehension that reads the
                    // outer one's variable is then inside its function.
                    if (w.v.lift(y) catch null) |call| {
                        y.* = call.*;
                        const def = w.v.defs.items[w.v.defs.items.len - 1];
                        w.v.body(&def.data.function_def.body) catch {};
                        return;
                    }
                    ast.forEachChild(y, w, go);
                }
            };
            var w = W{ .v = v };
            W.go(&w, n);
        }
        fn body(v: *@This(), stmts: *[]*Node) error{OutOfMemory}!void {
            var out = std.ArrayList(*Node).empty;
            var changed = false;
            for (stmts.*) |st| {
                try v.nested(st);
                const before = v.defs.items.len;
                v.exprs(st);
                if (v.defs.items.len > before) {
                    try out.appendSlice(v.a, v.defs.items[before..]);
                    v.defs.shrinkRetainingCapacity(before);
                    changed = true;
                }
                try out.append(v.a, st);
            }
            if (changed) stmts.* = try out.toOwnedSlice(v.a);
        }
        fn nested(v: *@This(), st: *Node) error{OutOfMemory}!void {
            switch (st.kind) {
                .function_def => try v.body(&st.data.function_def.body),
                .class_def => for (st.data.class_def.methods) |m| try v.body(&m.data.function_def.body),
                .for_stmt => try v.body(&st.data.for_stmt.body),
                .while_stmt => try v.body(&st.data.while_stmt.body),
                .if_stmt => {
                    try v.body(&st.data.if_stmt.then_body);
                    if (st.data.if_stmt.else_body) |*eb| try v.body(eb);
                },
                .try_stmt => try v.body(&st.data.try_stmt.body),
                .with_stmt => try v.body(&st.data.with_stmt.body),
                else => {},
            }
        }
    };
    var v = V{ .a = a };
    try v.body(&program.data.program.body);
}

/// Whether a function inside `n` reads `name` (see `loopVarCells`).
fn loopVarCellsReads(n: *Node, name: []const u8) bool {
    const R = struct {
        name: []const u8,
        in_clos: bool = false,
        found: bool = false,
        fn go(r: *@This(), x: *Node) void {
            if (r.found) return;
            if (x.kind == .lambda_expr or x.kind == .function_def) {
                if (x.kind == .lambda_expr and isCopyCapture(x, r.name)) return;
                const saved = r.in_clos;
                r.in_clos = true;
                if (x.kind == .lambda_expr) go(r, x.data.lambda_expr.body) else for (x.data.function_def.body) |st| go(r, st);
                r.in_clos = saved;
                return;
            }
            if (r.in_clos and x.kind == .identifier and std.mem.eql(u8, x.data.identifier.name, r.name)) {
                r.found = true;
                return;
            }
            ast.forEachChild(x, r, go);
        }
    };
    var r = R{ .name = name };
    R.go(&r, n);
    return r.found;
}

/// `super`, `classmethod`, `staticmethod`, `property` named as values (not
/// called, not decorators, not types for `isinstance`): a type object, which
/// in Zython is its repr (`<class 'super'>`), the same as `type(x)` gives.
/// (`object`, as `int` or `str`, is the type object itself.)
pub fn builtinTypeValues(a: std.mem.Allocator, program: *Node) void {
    var user = std.StringHashMap(void).init(a);
    for (program.data.program.body) |st| switch (st.kind) {
        .function_def => user.put(st.data.function_def.name, {}) catch {},
        .class_def => user.put(st.data.class_def.name, {}) catch {},
        .assign => if (st.data.assign.target_node == null) user.put(st.data.assign.target, {}) catch {},
        else => {},
    };
    const names = [_][]const u8{ "super", "classmethod", "staticmethod", "property" };
    const V = struct {
        a: std.mem.Allocator,
        user: *std.StringHashMap(void),
        /// The names the function being walked binds (a parameter `object`).
        local: ?*Node = null,
        fn isName(v: *@This(), n: *Node) ?[]const u8 {
            if (n.kind != .identifier) return null;
            const nm = n.data.identifier.name;
            if (v.user.contains(nm)) return null;
            if (v.local) |f| {
                for (f.data.function_def.params) |p| if (std.mem.eql(u8, p.name, nm)) return null;
                for (f.data.function_def.body) |st| if (bindsDeep(st, nm) or InlineTemps.binds(st, nm) > 0) return null;
            }
            for (names) |x| if (std.mem.eql(u8, x, nm)) return x;
            return null;
        }
        fn swap(v: *@This(), slot: **Node) void {
            const nm = v.isName(slot.*) orelse return;
            const s = v.a.create(Node) catch return;
            s.* = slot.*.*;
            s.kind = .string_literal;
            s.data = .{ .string_literal = .{ .value = std.fmt.allocPrint(v.a, "<class '{s}'>", .{nm}) catch return } };
            slot.* = s;
        }
        fn go(v: *@This(), n: *Node) void {
            switch (n.kind) {
                .function_def, .lambda_expr => return, // their own scopes may bind the names
                .call => {
                    const c = &n.data.call;
                    // `isinstance(x, object)`: a type where a type goes.
                    const typed = c.callee.kind == .identifier and (std.mem.eql(u8, c.callee.data.identifier.name, "isinstance") or std.mem.eql(u8, c.callee.data.identifier.name, "issubclass"));
                    for (c.args, 0..) |*arg, i| if (!(typed and i == 1)) v.swap(arg);
                    for (c.kwargs) |*kw| v.swap(&kw.value);
                },
                .assign => v.swap(&n.data.assign.value),
                .return_stmt => if (n.data.return_stmt.value) |*rv| v.swap(rv),
                .list => for (n.data.list.elements) |*e| v.swap(e),
                .tuple => for (n.data.tuple.elements) |*e| v.swap(e),
                .binary_op => {
                    if (n.data.binary_op.op == .is or n.data.binary_op.op == .is_not or n.data.binary_op.op == .eq or n.data.binary_op.op == .neq) {
                        v.swap(&n.data.binary_op.left);
                        v.swap(&n.data.binary_op.right);
                    }
                },
                else => {},
            }
            ast.forEachChild(n, v, go);
        }
    };
    var v = V{ .a = a, .user = &user };
    for (program.data.program.body) |st| {
        // Function bodies too: the names are builtins unless a function
        // binds them (rare enough to leave them as they are there).
        if (st.kind == .function_def) {
            v.local = st;
            for (st.data.function_def.body) |b| V.go(&v, b);
            v.local = null;
        } else V.go(&v, st);
    }
}

/// `str.lower` (`__zy_str_lower`, and the methods of bytes, int and float)
/// as a value where no call takes it as its function and `callableValues`
/// made no lambda of it (`pipeline | str.strip`): `lambda o, *a:
/// o.lower(*a)`.
pub fn typeMethodValues(a: std.mem.Allocator, program: *Node) !void {
    const V = struct {
        a: std.mem.Allocator,
        callees: std.AutoHashMapUnmanaged(*Node, void) = .empty,
        fn typeMethod(name: []const u8) ?[]const u8 {
            const pre = [_][]const u8{ "__zy_str_", "__zy_bytes_", "__zy_int_", "__zy_float_" };
            for (pre) |p| if (std.mem.startsWith(u8, name, p)) {
                const m = name[p.len..];
                if (std.mem.eql(u8, m, "maketrans") or std.mem.eql(u8, m, "from_bytes") or std.mem.eql(u8, m, "fromhex") or std.mem.eql(u8, m, "fromkeys")) return null;
                return m;
            };
            return null;
        }
        fn mk(v: *@This(), at: *Node, kind: ast.NodeKind, data: Node.Data) !*Node {
            const n = try v.a.create(Node);
            n.* = .{ .kind = kind, .data = data, .line = at.line, .col = at.col, .file = at.file };
            return n;
        }
        fn visit(v: *@This(), n: *Node) void {
            if (n.kind == .call and n.data.call.callee.kind == .identifier) v.callees.put(v.a, n.data.call.callee, {}) catch {};
            if (n.kind == .identifier and !v.callees.contains(n)) if (typeMethod(n.data.identifier.name)) |m| {
                const ps = v.a.alloc(ast.Param, 2) catch return;
                ps[0] = .{ .name = "__zy_tmo" };
                ps[1] = .{ .name = "__zy_tma", .is_vararg = true };
                const recv = v.mk(n, .identifier, .{ .identifier = .{ .name = "__zy_tmo" } }) catch return;
                const callee = v.mk(n, .member, .{ .member = .{ .target = recv, .name = m } }) catch return;
                const star = v.mk(n, .identifier, .{ .identifier = .{ .name = "__zy_tma" } }) catch return;
                const body = v.mk(n, .call, .{ .call = .{ .callee = callee, .args = &.{}, .star_args = star } }) catch return;
                n.* = .{ .kind = .lambda_expr, .line = n.line, .col = n.col, .file = n.file, .data = .{ .lambda_expr = .{ .params = ps, .body = body } } };
                return;
            };
            ast.forEachChild(n, v, visit);
        }
    };
    var v = V{ .a = a };
    V.visit(&v, program);
}
