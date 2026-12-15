//! `except*`, `with` inside generators, `contextlib` managers, unbound
//! names after `del`, `raise` of a class.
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
const redefinitions = @import("classes.zig").redefinitions;
const lambdaDefs = @import("functions_and_values.zig").lambdaDefs;
const isCopyCapture = @import("functions_and_values.zig").isCopyCapture;
const lambdaValues = @import("functions_and_values.zig").lambdaValues;
const loopVarCells = @import("functions_and_values.zig").loopVarCells;
const bindsDeep = @import("functions_and_values.zig").bindsDeep;
const builtinValues = @import("functions_and_values.zig").builtinValues;
const descriptors = @import("classes.zig").descriptors;
const generatorMethods = @import("classes.zig").generatorMethods;
const newMethods = @import("classes.zig").newMethods;
const classGetitem = @import("classes.zig").classGetitem;
const starUnpackSources = @import("loops_and_scopes.zig").starUnpackSources;
const objectAttrCalls = @import("functions_and_values.zig").objectAttrCalls;
const posOnlyKwargs = @import("functions_and_values.zig").posOnlyKwargs;
const partialDefs = @import("functions_and_values.zig").partialDefs;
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
const mutableDefault = @import("default_args.zig").mutableDefault;
const Guarded = @import("default_args.zig").Guarded;
const renameVar = @import("default_args.zig").renameVar;
const hoistable = @import("default_args.zig").hoistable;
const callableValues = @import("functions_and_values.zig").callableValues;
const zigReservedNames = @import("functions_and_values.zig").zigReservedNames;
const NameSet = @import("functions_and_values.zig").NameSet;
const boundNames = @import("functions_and_values.zig").boundNames;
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
const noneDefaultArgs = @import("default_args.zig").noneDefaultArgs;
const guardedDefault = @import("default_args.zig").guardedDefault;

/// `try` with `except*` handlers (PEP 654), as ordinary `try`/`except`:
///
///     try: BODY
///     except ExceptionGroup as g:
///         rest = list(g.exceptions)
///         m = [x for x in rest if isinstance(x, T1)]
///         rest = [x for x in rest if not isinstance(x, T1)]
///         if len(m) > 0:
///             e1 = ExceptionGroup(g.message, m)
///             H1
///         ...                           (one block per `except*`)
///         if len(rest) > 0: raise ExceptionGroup(g.message, rest)
///     except T1 as n:                   (a lone exception, not in a group)
///         e1 = ExceptionGroup("", [n])
///         H1
///     ...
///
/// Each handler runs at most once, with the part of the group it matches,
/// and what no handler matched is raised again, as in CPython.
pub fn exceptStar(a: std.mem.Allocator, program: *Node) !void {
    // The class, under the name the linker gave it.
    var eg: ?[]const u8 = null;
    for (program.data.program.body) |st| if (st.kind == .class_def) {
        const nm = st.data.class_def.name;
        if (std.mem.endsWith(u8, nm, "ExceptionGroup")) eg = nm;
    };
    const egn = eg orelse return;
    const V = struct {
        a: std.mem.Allocator,
        eg: []const u8,
        n: usize = 0,
        err: ?anyerror = null,
        fn go(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, go);
            if (n.kind != .try_stmt) return;
            // `except ExceptionGroup` names the class by its linked name.
            for (n.data.try_stmt.handlers) |*h| for (h.types) |*t| {
                if (std.mem.eql(u8, t.*, "ExceptionGroup")) t.* = v.eg;
            };
            var any = false;
            for (n.data.try_stmt.handlers) |h| if (h.star) {
                any = true;
            };
            if (!any) return;
            v.lower(n) catch |e| {
                if (v.err == null) v.err = e;
            };
        }
        fn typesTuple(v: *@This(), h: ast.ExceptHandler) ![]const u8 {
            var b = std.ArrayList(u8).empty;
            try b.append(v.a, '(');
            for (h.types) |t| try b.print(v.a, "{s}, ", .{t});
            try b.append(v.a, ')');
            return b.items;
        }
        fn lower(v: *@This(), n: *Node) !void {
            v.n += 1;
            const k = v.n;
            const t = n.data.try_stmt;
            var src = std.ArrayList(u8).empty;
            try src.print(v.a, "try:\n    __zy_slot0\nexcept {s} as __zy_eg{d}:\n    __zy_er{d} = list(__zy_eg{d}.exceptions)\n", .{ v.eg, k, k, k });
            for (t.handlers, 1..) |h, i| {
                if (!h.star) continue;
                const tt = try v.typesTuple(h);
                try src.print(v.a, "    __zy_em{d}_{d} = [__zy_x{d}_{d} for __zy_x{d}_{d} in __zy_er{d} if isinstance(__zy_x{d}_{d}, {s})]\n", .{ k, i, k, i, k, i, k, k, i, tt });
                try src.print(v.a, "    __zy_er{d} = [__zy_y{d}_{d} for __zy_y{d}_{d} in __zy_er{d} if not isinstance(__zy_y{d}_{d}, {s})]\n", .{ k, k, i, k, i, k, k, i, tt });
                try src.print(v.a, "    if len(__zy_em{d}_{d}) > 0:\n", .{ k, i });
                if (h.name) |nm| try src.print(v.a, "        {s} = {s}(__zy_eg{d}.message, __zy_em{d}_{d})\n", .{ nm, v.eg, k, k, i });
                try src.print(v.a, "        __zy_slot{d}\n", .{i});
            }
            try src.print(v.a, "    if len(__zy_er{d}) > 0:\n        raise {s}(__zy_eg{d}.message, __zy_er{d})\n", .{ k, v.eg, k, k });
            for (t.handlers, 1..) |h, i| {
                if (!h.star) continue;
                try src.print(v.a, "except {s} as __zy_en{d}_{d}:\n", .{ try v.typesTuple(h), k, i });
                if (h.name) |nm| try src.print(v.a, "    {s} = {s}(\"\", [__zy_en{d}_{d}])\n", .{ nm, v.eg, k, i });
                try src.print(v.a, "    __zy_slot{d}\n", .{i});
            }
            var lex = lexer.Lexer.init(v.a, src.items);
            const toks = try lex.tokenize();
            var p = parser.Parser.init(v.a, toks);
            const prog = try p.parseProgram();
            const gen = prog.data.program.body[0];
            // Put the original blocks in the slots.
            var slots = std.AutoHashMap(usize, []*Node).init(v.a);
            try slots.put(0, t.body);
            for (t.handlers, 1..) |h, i| if (h.star) try slots.put(i, h.body);
            try splice(v.a, gen, &slots);
            gen.data.try_stmt.orelse_body = t.orelse_body;
            gen.data.try_stmt.finally_body = t.finally_body;
            gen.line = n.line;
            gen.file = n.file;
            n.* = gen.*;
        }
        /// Replaces each `__zy_slotK` statement with block K.
        fn splice(al: std.mem.Allocator, n: *Node, slots: *std.AutoHashMap(usize, []*Node)) std.mem.Allocator.Error!void {
            switch (n.kind) {
                .try_stmt => {
                    const t = &n.data.try_stmt;
                    t.body = try spliceBlock(al, t.body, slots);
                    for (t.handlers) |*h| h.body = try spliceBlock(al, h.body, slots);
                    // Keep the legacy single-handler mirror in step.
                    if (t.handlers.len == 1) t.except_body = t.handlers[0].body;
                },
                .if_stmt => n.data.if_stmt.then_body = try spliceBlock(al, n.data.if_stmt.then_body, slots),
                else => {},
            }
        }
        fn spliceBlock(al: std.mem.Allocator, b: []*Node, slots: *std.AutoHashMap(usize, []*Node)) std.mem.Allocator.Error![]*Node {
            var out = std.ArrayList(*Node).empty;
            for (b) |st| {
                if (st.kind == .expr_stmt and st.data.expr_stmt.expr.kind == .identifier) {
                    const nm = st.data.expr_stmt.expr.data.identifier.name;
                    if (std.mem.startsWith(u8, nm, "__zy_slot")) {
                        const idx = std.fmt.parseInt(usize, nm["__zy_slot".len..], 10) catch 0;
                        if (slots.get(idx)) |blk| {
                            try out.appendSlice(al, blk);
                            continue;
                        }
                    }
                }
                try splice(al, st, slots);
                try out.append(al, st);
            }
            return out.items;
        }
    };
    var v = V{ .a = a, .eg = egn };
    for (program.data.program.body) |st| v.go(st);
    if (v.err) |e| return e;
}


/// A `with` whose body suspends (`yield` inside a generator) as the `try`
/// that it is:
///
///     __zy_wmN = <manager>
///     v = __zy_wenter(__zy_wmN)        (`__enter__`, or the object itself)
///     try:
///         <body>
///     finally:
///         __zy_wexit(__zy_wmN)         (`__exit__(None, None, None)`, or close)
///
/// The generator state machine handles `try`/`finally` across `yield`s.
pub fn withInGenerators(a: std.mem.Allocator, program: *Node) !void {
    const V = struct {
        a: std.mem.Allocator,
        n: usize = 0,
        in_gen: bool = false,
        fn hasYield(body: []*Node) bool {
            const Y = struct {
                found: bool = false,
                fn go(y: *@This(), x: *Node) void {
                    if (y.found) return;
                    if (x.kind == .yield_expr) {
                        y.found = true;
                        return;
                    }
                    if (x.kind == .function_def or x.kind == .lambda_expr or x.kind == .class_def) return;
                    ast.forEachChild(x, y, go);
                }
            };
            var y = Y{};
            for (body) |st| Y.go(&y, st);
            return y.found;
        }
        fn block(v: *@This(), body: *[]*Node) std.mem.Allocator.Error!void {
            var out = std.ArrayList(*Node).empty;
            var changed = false;
            for (body.*) |st| {
                try v.inner(st);
                if (v.in_gen and st.kind == .with_stmt and hasYield(st.data.with_stmt.body)) {
                    try v.lower(st, &out);
                    changed = true;
                    continue;
                }
                try out.append(v.a, st);
            }
            if (changed) body.* = out.items;
        }
        fn ident(v: *@This(), at: *Node, name: []const u8) !*Node {
            const x = try v.a.create(Node);
            x.* = .{ .kind = .identifier, .line = at.line, .col = at.col, .file = at.file, .data = .{ .identifier = .{ .name = name } } };
            return x;
        }
        fn call1(v: *@This(), at: *Node, f: []const u8, arg: *Node) !*Node {
            const args = try v.a.alloc(*Node, 1);
            args[0] = arg;
            const x = try v.a.create(Node);
            x.* = .{ .kind = .call, .line = at.line, .col = at.col, .file = at.file, .data = .{ .call = .{ .callee = try v.ident(at, f), .args = args } } };
            return x;
        }
        fn lower(v: *@This(), st: *Node, out: *std.ArrayList(*Node)) !void {
            const w = st.data.with_stmt;
            // Several managers: nested, innermost last.
            var body = w.body;
            var k = w.items.len;
            var finals = std.ArrayList(*Node).empty;
            while (k > 0) {
                k -= 1;
                const item = w.items[k];
                v.n += 1;
                const mn = try std.fmt.allocPrint(v.a, "__zy_wm{d}", .{v.n});
                const pre = try v.a.alloc(*Node, 2);
                const m_asg = try v.a.create(Node);
                m_asg.* = .{ .kind = .assign, .line = st.line, .col = st.col, .file = st.file, .data = .{ .assign = .{ .target = mn, .value = item.expr } } };
                pre[0] = m_asg;
                if (item.var_name) |vn| {
                    const v_asg = try v.a.create(Node);
                    v_asg.* = .{ .kind = .assign, .line = st.line, .col = st.col, .file = st.file, .data = .{ .assign = .{ .target = vn, .value = try v.call1(st, "__zy_wenter", try v.ident(st, mn)) } } };
                    pre[1] = v_asg;
                } else {
                    // Without `as`, `__enter__` still runs.
                    const e_st = try v.a.create(Node);
                    e_st.* = .{ .kind = .expr_stmt, .line = st.line, .col = st.col, .file = st.file, .data = .{ .expr_stmt = .{ .expr = try v.call1(st, "__zy_wenter", try v.ident(st, mn)) } } };
                    pre[1] = e_st;
                }
                const exit_stmt = try v.a.create(Node);
                exit_stmt.* = .{ .kind = .expr_stmt, .line = st.line, .col = st.col, .file = st.file, .data = .{ .expr_stmt = .{ .expr = try v.call1(st, "__zy_wexit", try v.ident(st, mn)) } } };
                const fin = try v.a.alloc(*Node, 1);
                fin[0] = exit_stmt;
                const t = try v.a.create(Node);
                t.* = .{ .kind = .try_stmt, .line = st.line, .col = st.col, .file = st.file, .data = .{ .try_stmt = .{ .body = body, .finally_body = fin } } };
                if (k == 0) {
                    try out.appendSlice(v.a, pre);
                    try out.append(v.a, t);
                } else {
                    body = try std.mem.concat(v.a, *Node, &.{ pre, &.{t} });
                }
            }
            _ = &finals;
        }
        fn inner(v: *@This(), st: *Node) !void {
            switch (st.kind) {
                .function_def => {
                    const saved = v.in_gen;
                    v.in_gen = st.data.function_def.is_generator;
                    try v.block(&st.data.function_def.body);
                    v.in_gen = saved;
                },
                .class_def => for (st.data.class_def.methods) |m| try v.inner(m),
                .if_stmt => {
                    try v.block(&st.data.if_stmt.then_body);
                    if (st.data.if_stmt.else_body) |*eb| try v.block(eb);
                },
                .while_stmt => try v.block(&st.data.while_stmt.body),
                .for_stmt => try v.block(&st.data.for_stmt.body),
                .with_stmt => try v.block(&st.data.with_stmt.body),
                .try_stmt => {
                    try v.block(&st.data.try_stmt.body);
                    for (st.data.try_stmt.handlers) |*h| try v.block(&h.body);
                    if (st.data.try_stmt.orelse_body) |*ob| try v.block(ob);
                    if (st.data.try_stmt.finally_body) |*fb| try v.block(fb);
                },
                else => {},
            }
        }
    };
    var v = V{ .a = a };
    try v.block(&program.data.program.body);
}


/// El camino hasta el único `yield` de un generador de `@contextmanager`, si
/// está en el nivel de la función o dentro de cuerpos de `try` (lo que se
/// puede expandir en el `with`). Devuelve la lista que lo contiene y su
/// posición.
pub fn cmYieldSlot(body: []*Node) ?struct { list: []*Node, idx: usize } {
    for (body, 0..) |st, i| {
        const is_yield = (st.kind == .expr_stmt and st.data.expr_stmt.expr.kind == .yield_expr and !st.data.expr_stmt.expr.data.yield_expr.is_from);
        if (is_yield) return .{ .list = body, .idx = i };
        if (st.kind == .try_stmt) {
            if (cmYieldSlot(st.data.try_stmt.body)) |r| return r;
        }
    }
    return null;
}


pub fn countYields(body: []*Node) usize {
    const C = struct {
        n: usize = 0,
        bad: bool = false,
        fn go(c: *@This(), x: *Node) void {
            switch (x.kind) {
                .function_def, .lambda_expr, .class_def => return,
                .yield_expr => c.n += 1,
                .return_stmt => if (x.data.return_stmt.value != null) {
                    c.bad = true;
                },
                else => {},
            }
            ast.forEachChild(x, c, go);
        }
    };
    var c = C{};
    for (body) |st| C.go(&c, st);
    return if (c.bad) 99 else c.n;
}


/// `with` sobre los gestores de contexto de `contextlib`:
///
/// - Una función `@contextmanager` con un solo `yield` (en el nivel de la
///   función o dentro de `try`): su código se pone en el lugar del `with`,
///   con el cuerpo del `with` donde estaba el `yield`. Es exactamente lo que
///   hace CPython: lo de antes del `yield` al entrar, lo de después al salir,
///   y una excepción del bloque llega al `try` que rodea el `yield`.
/// - `suppress(E, ...)`: `try: cuerpo except (E, ...): pass`.
/// - `nullcontext(v) as x`: `x = v` y el cuerpo.
/// - `closing(t) as x`: `x = t` y el cuerpo, con `x.close()` en un `finally`.
pub fn contextlibWith(a: std.mem.Allocator, program: *Node) !void {
    var cms = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| {
        if (st.kind != .function_def) continue;
        const fd = &st.data.function_def;
        var kept = std.ArrayList(*Node).empty;
        var is_cm = false;
        for (fd.decorators) |d| {
            const nm = if (d.kind == .identifier) d.data.identifier.name else if (d.kind == .member) d.data.member.name else "";
            if (std.mem.eql(u8, nm, "zy_contextlib__contextmanager") or std.mem.eql(u8, nm, "contextmanager")) {
                is_cm = true;
            } else try kept.append(a, d);
        }
        if (!is_cm) continue;
        if (countYields(fd.body) != 1 or cmYieldSlot(fd.body) == null) continue;
        for (fd.params) |p| if (p.is_vararg or p.is_kwarg) {
            is_cm = false;
        };
        if (!is_cm) continue;
        // (The decorator stays: a call that is not a `with`'s manager gets
        // the manager object, `contextlib._GeneratorContextManager`.)
        try cms.put(fd.name, st);
    }
    const V = struct {
        a: std.mem.Allocator,
        cms: *std.StringHashMap(*Node),
        n: usize = 0,
        fn mk(v: *@This(), at: *Node, kind: ast.NodeKind, data: Node.Data) !*Node {
            const n = try v.a.create(Node);
            n.* = .{ .kind = kind, .data = data, .line = at.line, .col = at.col, .file = at.file };
            return n;
        }
        fn asIf(v: *@This(), n: *Node, stmts: []*Node) !void {
            n.kind = .if_stmt;
            n.data = .{ .if_stmt = .{ .cond = try v.mk(n, .bool_literal, .{ .bool_literal = .{ .value = true } }), .then_body = stmts, .else_body = null } };
        }
        fn calleeName(e: *Node) []const u8 {
            if (e.kind != .call) return "";
            const cal = e.data.call.callee;
            return if (cal.kind == .identifier) cal.data.identifier.name else "";
        }
        fn lower(v: *@This(), n: *Node) !void {
            const w = n.data.with_stmt;
            // Varios gestores: `with a, b:` es `with a: with b:`.
            if (w.items.len > 1) {
                var handled = false;
                for (w.items) |it| {
                    const nm = calleeName(it.expr);
                    if (v.cms.contains(nm) or isLib(nm)) handled = true;
                }
                if (!handled) return;
                const inner = try v.a.create(Node);
                inner.* = n.*;
                inner.data.with_stmt.items = w.items[1..];
                const one = try v.a.alloc(ast.WithItem, 1);
                one[0] = w.items[0];
                const ib = try v.a.alloc(*Node, 1);
                ib[0] = inner;
                n.data.with_stmt = .{ .items = one, .body = ib };
                try v.lower(inner);
                return v.lower(n);
            }
            const item = w.items[0];
            const name = calleeName(item.expr);
            const c = if (item.expr.kind == .call) item.expr.data.call else return;
            // `with self.assertRaises(E) [as cm]:` (unittest): el cuerpo en un
            // `try`; si no lanza E, `self.fail("E not raised")`.
            if (c.callee.kind == .member and (std.mem.eql(u8, c.callee.data.member.name, "assertRaises") or
                std.mem.eql(u8, c.callee.data.member.name, "assertRaisesRegex")) and c.args.len >= 1)
            {
                const tys = blk: {
                    const e = c.args[0];
                    if (e.kind == .identifier) {
                        const one = try v.a.alloc([]const u8, 1);
                        one[0] = e.data.identifier.name;
                        break :blk one;
                    }
                    if (e.kind == .tuple) {
                        const many = try v.a.alloc([]const u8, e.data.tuple.elements.len);
                        for (e.data.tuple.elements, 0..) |x, i| {
                            if (x.kind != .identifier) return;
                            many[i] = x.data.identifier.name;
                        }
                        break :blk many;
                    }
                    return;
                };
                var shown = std.ArrayList(u8).empty;
                for (tys, 0..) |t, i| {
                    if (i > 0) try shown.appendSlice(v.a, ", ");
                    try shown.appendSlice(v.a, ast.displayName(t));
                }
                const msg = try std.fmt.allocPrint(v.a, "{s} not raised", .{shown.items});
                const fail_args = try v.a.alloc(*Node, 1);
                fail_args[0] = try v.mk(n, .string_literal, .{ .string_literal = .{ .value = msg } });
                const fail_call = try v.mk(n, .call, .{ .call = .{ .callee = try v.mk(n, .member, .{ .member = .{ .target = c.callee.data.member.target, .name = "fail" } }), .args = fail_args } });
                const body = try std.mem.concat(v.a, *Node, &.{ w.body, &.{try v.mk(n, .expr_stmt, .{ .expr_stmt = .{ .expr = fail_call } })} });
                var hbody = std.ArrayList(*Node).empty;
                var exc_name: ?[]const u8 = null;
                if (item.var_name) |vn| {
                    v.n += 1;
                    exc_name = try std.fmt.allocPrint(v.a, "__zy_ar{d}", .{v.n});
                    const args = try v.a.alloc(*Node, 1);
                    args[0] = try v.mk(n, .identifier, .{ .identifier = .{ .name = exc_name.? } });
                    const ctor = try v.mk(n, .call, .{ .call = .{ .callee = try v.mk(n, .identifier, .{ .identifier = .{ .name = "zy_unittest___RaisesContext" } }), .args = args } });
                    try hbody.append(v.a, try v.mk(n, .assign, .{ .assign = .{ .target = vn, .value = ctor } }));
                } else try hbody.append(v.a, try v.mk(n, .pass_stmt, .{ .pass_stmt = {} }));
                const hs = try v.a.alloc(ast.ExceptHandler, 1);
                const hb = try hbody.toOwnedSlice(v.a);
                hs[0] = .{ .body = hb, .types = tys, .name = exc_name };
                n.kind = .try_stmt;
                n.data = .{ .try_stmt = .{ .body = body, .handlers = hs, .except_body = hb, .except_types = tys, .except_name = exc_name } };
                return;
            }
            if (std.mem.eql(u8, name, "zy_contextlib__suppress")) {
                const tys = try v.a.alloc([]const u8, c.args.len);
                for (c.args, 0..) |arg, i| {
                    if (arg.kind != .identifier) return;
                    tys[i] = arg.data.identifier.name;
                }
                const pass = try v.a.alloc(*Node, 1);
                pass[0] = try v.mk(n, .pass_stmt, .{ .pass_stmt = {} });
                const hs = try v.a.alloc(ast.ExceptHandler, 1);
                hs[0] = .{ .body = pass, .types = tys };
                n.kind = .try_stmt;
                n.data = .{ .try_stmt = .{ .body = w.body, .handlers = hs, .except_body = pass, .except_types = tys } };
                return;
            }
            if (std.mem.eql(u8, name, "zy_contextlib__nullcontext")) {
                var out = std.ArrayList(*Node).empty;
                if (item.var_name) |vn| {
                    const val = if (c.args.len > 0) c.args[0] else try v.mk(n, .none_literal, .{ .none_literal = {} });
                    try out.append(v.a, try v.mk(n, .assign, .{ .assign = .{ .target = vn, .value = val } }));
                } else if (c.args.len > 0) {
                    try out.append(v.a, try v.mk(n, .expr_stmt, .{ .expr_stmt = .{ .expr = c.args[0] } }));
                }
                try out.appendSlice(v.a, w.body);
                return v.asIf(n, try out.toOwnedSlice(v.a));
            }
            if (std.mem.eql(u8, name, "zy_contextlib__closing") and c.args.len == 1) {
                v.n += 1;
                const tmp = item.var_name orelse try std.fmt.allocPrint(v.a, "__zy_cl{d}", .{v.n});
                const asg = try v.mk(n, .assign, .{ .assign = .{ .target = tmp, .value = c.args[0] } });
                const close_call = try v.mk(n, .call, .{ .call = .{ .callee = try v.mk(n, .member, .{ .member = .{ .target = try v.mk(n, .identifier, .{ .identifier = .{ .name = tmp } }), .name = "close" } }), .args = &.{} } });
                const fin = try v.a.alloc(*Node, 1);
                fin[0] = try v.mk(n, .expr_stmt, .{ .expr_stmt = .{ .expr = close_call } });
                const tr = try v.mk(n, .try_stmt, .{ .try_stmt = .{ .body = w.body, .finally_body = fin } });
                const stmts = try v.a.alloc(*Node, 2);
                stmts[0] = asg;
                stmts[1] = tr;
                return v.asIf(n, stmts);
            }
            const fnode = v.cms.get(name) orelse return;
            const fd = fnode.data.function_def;
            if (c.star_args != null or c.star_kwargs != null) return;
            v.n += 1;
            const pre = try std.fmt.allocPrint(v.a, "__zy_cm{d}_", .{v.n});
            // Los argumentos, en variables propias de esta expansión.
            var out = std.ArrayList(*Node).empty;
            for (fd.params, 0..) |p, i| {
                var val: ?*Node = if (i < c.args.len) c.args[i] else null;
                for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, p.name)) {
                    val = kw.value;
                };
                if (val == null) if (p.default) |d| {
                    val = try clone.node(v.a, d);
                };
                const value = val orelse return;
                const target = try std.fmt.allocPrint(v.a, "{s}{s}", .{ pre, p.name });
                try out.append(v.a, try v.mk(n, .assign, .{ .assign = .{ .target = target, .value = value } }));
            }
            // El cuerpo del generador, con sus nombres renombrados.
            var names = NameSet.init(v.a);
            for (fd.params) |p| try names.put(p.name, {});
            try boundNames(v.a, fd.body, &names);
            const body = try v.a.alloc(*Node, fd.body.len);
            for (fd.body, 0..) |st, i| {
                body[i] = try clone.node(v.a, st);
                for (names.keys()) |nm| renameVar(body[i], nm, try std.fmt.allocPrint(v.a, "{s}{s}", .{ pre, nm }));
            }
            // Docstring fuera.
            var start: usize = 0;
            if (body.len > 0 and body[0].kind == .expr_stmt and body[0].data.expr_stmt.expr.kind == .string_literal) start = 1;
            const slot = cmYieldSlot(body[start..]) orelse return;
            const y = slot.list[slot.idx].data.expr_stmt.expr.data.yield_expr;
            var mid = std.ArrayList(*Node).empty;
            if (item.var_name) |vn| {
                const val = y.value orelse try v.mk(n, .none_literal, .{ .none_literal = {} });
                try mid.append(v.a, try v.mk(n, .assign, .{ .assign = .{ .target = vn, .value = val } }));
            } else if (y.value) |val| {
                try mid.append(v.a, try v.mk(n, .expr_stmt, .{ .expr_stmt = .{ .expr = val } }));
            }
            try mid.appendSlice(v.a, w.body);
            // El `yield` se sustituye por el cuerpo del `with` (en su lista).
            const joined = try std.mem.concat(v.a, *Node, &.{ slot.list[0..slot.idx], mid.items, slot.list[slot.idx + 1 ..] });
            if (!replaceList(body[start..], slot.list, joined)) {
                // El `yield` estaba en el nivel de la función.
                try out.appendSlice(v.a, body[start..][0..slot.idx]);
                try out.appendSlice(v.a, mid.items);
                try out.appendSlice(v.a, body[start..][slot.idx + 1 ..]);
            } else try out.appendSlice(v.a, body[start..]);
            return v.asIf(n, try out.toOwnedSlice(v.a));
        }
        fn isLib(nm: []const u8) bool {
            return std.mem.eql(u8, nm, "zy_contextlib__suppress") or std.mem.eql(u8, nm, "zy_contextlib__nullcontext") or std.mem.eql(u8, nm, "zy_contextlib__closing");
        }
        /// Sustituye, dentro de los `try` de `body`, la lista `old` por `new`.
        fn replaceList(body: []*Node, old: []*Node, new: []*Node) bool {
            for (body) |st| {
                if (st.kind != .try_stmt) continue;
                const t = &st.data.try_stmt;
                if (t.body.ptr == old.ptr and t.body.len == old.len) {
                    t.body = new;
                    return true;
                }
                if (replaceList(t.body, old, new)) return true;
            }
            return false;
        }
        /// `self.assertRaises(E, f, a, b)`: `with self.assertRaises(E): f(a, b)`.
        fn assertRaisesCall(v: *@This(), n: *Node) !void {
            if (n.kind != .expr_stmt or n.data.expr_stmt.expr.kind != .call) return;
            const c = n.data.expr_stmt.expr.data.call;
            if (c.callee.kind != .member or !std.mem.eql(u8, c.callee.data.member.name, "assertRaises") or c.args.len < 2) return;
            const call = try v.mk(n, .call, .{ .call = .{ .callee = c.args[1], .args = c.args[2..], .kwargs = c.kwargs } });
            const body = try v.a.alloc(*Node, 1);
            body[0] = try v.mk(n, .expr_stmt, .{ .expr_stmt = .{ .expr = call } });
            const ctx_args = try v.a.alloc(*Node, 1);
            ctx_args[0] = c.args[0];
            const ctx = try v.mk(n, .call, .{ .call = .{ .callee = c.callee, .args = ctx_args } });
            const items = try v.a.alloc(ast.WithItem, 1);
            items[0] = .{ .expr = ctx };
            n.kind = .with_stmt;
            n.data = .{ .with_stmt = .{ .items = items, .body = body } };
            try v.lower(n);
        }
        fn visit(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, visit);
            v.assertRaisesCall(n) catch {};
            if (n.kind == .with_stmt) v.lower(n) catch {};
        }
    };
    var v = V{ .a = a, .cms = &cms };
    for (program.data.program.body) |st| V.visit(&v, st);
}


/// `del x` y luego leer `x`: en Python es un `NameError` (en una función,
/// `UnboundLocalError`). Tras un `del` de un nombre, la primera sentencia del
/// bloque que lo lee antes de volver a atarlo se convierte en ese `raise`.
pub fn delNames(a: std.mem.Allocator, body: []*Node, in_func: bool) !void {
    for (body, 0..) |st, i| {
        switch (st.kind) {
            .function_def => try delNames(a, st.data.function_def.body, true),
            .class_def => for (st.data.class_def.methods) |m| try delNames(a, m.data.function_def.body, true),
            .if_stmt => {
                try delNames(a, st.data.if_stmt.then_body, in_func);
                if (st.data.if_stmt.else_body) |eb| try delNames(a, eb, in_func);
            },
            .while_stmt => try delNames(a, st.data.while_stmt.body, in_func),
            .for_stmt => try delNames(a, st.data.for_stmt.body, in_func),
            .try_stmt => {
                try delNames(a, st.data.try_stmt.body, in_func);
                for (st.data.try_stmt.handlers) |h| try delNames(a, h.body, in_func);
                if (st.data.try_stmt.orelse_body) |ob| try delNames(a, ob, in_func);
                if (st.data.try_stmt.finally_body) |fb| try delNames(a, fb, in_func);
            },
            .with_stmt => try delNames(a, st.data.with_stmt.body, in_func),
            .del_stmt => {
                const t = st.data.del_stmt.target;
                if (t.kind == .identifier) _ = try deletedRest(a, body[i + 1 ..], t.data.identifier.name, in_func);
            },
            else => {},
        }
    }
}


/// Lo que sigue a `del name` en su bloque (ver `delNames`). true si el
/// nombre vuelve a estar atado (o ya se convirtió una lectura en `raise`).
pub fn deletedRest(a: std.mem.Allocator, rest: []*Node, name: []const u8, in_func: bool) !bool {
    for (rest) |st| {
        switch (st.kind) {
            .assign => {
                const as = st.data.assign;
                if (as.target_node == null and std.mem.eql(u8, as.target, name) and !mentions(as.value, name)) return true;
            },
            .if_stmt => {
                const f = st.data.if_stmt;
                if (!mentions(f.cond, name)) {
                    _ = try deletedRest(a, f.then_body, name, in_func);
                    if (f.else_body) |eb| _ = try deletedRest(a, eb, name, in_func);
                    // Una rama puede haberlo atado de nuevo: no se sigue.
                    return true;
                }
            },
            // Dentro de un `try`: la lectura lanza allí, y sus manejadores la ven.
            .try_stmt => {
                _ = try deletedRest(a, st.data.try_stmt.body, name, in_func);
                return true;
            },
            .while_stmt, .for_stmt, .with_stmt, .function_def, .class_def => return true,
            else => {},
        }
        if (mentions(st, name)) {
            try raiseUnbound(a, st, name, in_func);
            return true;
        }
    }
    return false;
}


pub fn raiseUnbound(a: std.mem.Allocator, st: *Node, name_in: []const u8, in_func: bool) !void {
    // El nombre de Python (el enlazador pone `zy_` a los del módulo).
    const name = if (std.mem.startsWith(u8, name_in, "zy_")) name_in[3..] else name_in;
    const msg = if (in_func)
        try std.fmt.allocPrint(a, "cannot access local variable '{s}' where it is not associated with a value", .{name})
    else
        try std.fmt.allocPrint(a, "name '{s}' is not defined", .{name});
    const lit = try a.create(Node);
    lit.* = .{ .kind = .string_literal, .line = st.line, .col = st.col, .file = st.file, .data = .{ .string_literal = .{ .value = msg } } };
    const callee = try a.create(Node);
    callee.* = .{ .kind = .identifier, .line = st.line, .col = st.col, .file = st.file, .data = .{ .identifier = .{ .name = if (in_func) "UnboundLocalError" else "NameError" } } };
    const args = try a.alloc(*Node, 1);
    args[0] = lit;
    const call = try a.create(Node);
    call.* = .{ .kind = .call, .line = st.line, .col = st.col, .file = st.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
    st.kind = .raise_stmt;
    st.data = .{ .raise_stmt = .{ .value = call } };
}


/// `raise E` con `E` una clase es, en Python, exactamente `raise E()`: el
/// intérprete instancia la clase antes de lanzarla. Escribirlo así en el AST
/// hace que exista una sola forma de lanzar —siempre con instancia— y por eso
/// `except E as e` puede confiar en que el objeto lanzado está ahí.
pub fn bareRaise(a: std.mem.Allocator, st: *Node, classes: *std.StringHashMap(void)) !void {
    if (st.kind != .raise_stmt) return;
    const v = st.data.raise_stmt.value orelse return;
    if (v.kind != .identifier) return;
    if (!classes.contains(v.data.identifier.name)) return;

    const callee = try a.create(Node);
    callee.* = v.*;
    const call = try a.create(Node);
    call.* = .{ .kind = .call, .line = v.line, .col = v.col, .data = .{ .call = .{ .callee = callee, .args = &.{} } } };
    st.data.raise_stmt.value = call;
}
