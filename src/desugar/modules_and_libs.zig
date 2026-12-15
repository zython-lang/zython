//! Rewrites for libraries: the C-API, `subprocess` text mode, autograd
//! prelinking, `unittest.main()`, `multiprocessing.Pool` methods, `re`
//! calls (group counts).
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
const exceptStar = @import("exceptions_and_with.zig").exceptStar;
const withInGenerators = @import("exceptions_and_with.zig").withInGenerators;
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
const enumClasses = @import("classes.zig").enumClasses;
const asyncFors = @import("loops_and_scopes.zig").asyncFors;
const initSubclass = @import("classes.zig").initSubclass;
const hasReturn = @import("classes.zig").hasReturn;
const docOf = @import("classes.zig").docOf;
const classDoc = @import("classes.zig").classDoc;
const docStrings = @import("classes.zig").docStrings;
const compScopes = @import("loops_and_scopes.zig").compScopes;
const delNames = @import("exceptions_and_with.zig").delNames;
const deletedRest = @import("exceptions_and_with.zig").deletedRest;
const raiseUnbound = @import("exceptions_and_with.zig").raiseUnbound;
const noneDefaultArgs = @import("default_args.zig").noneDefaultArgs;
const guardedDefault = @import("default_args.zig").guardedDefault;

/// Un módulo de extensión de CPython (modules/mod.zig: `__zycext<N>__`):
///     ext.f(a, b, k=v)  ->  __zy___zycapi_call("<ruta>", "f", (a, b), {"k": v})
///     ext.X             ->  __zy___zycapi_get("<ruta>", "X")
/// (codegen/rt_capi.zig). Los dos dan un valor dinámico.
pub fn capiRewrite(a: std.mem.Allocator, n: *Node) void {
    const modules = @import("../modules/mod.zig");
    if (modules.cext_paths.items.len == 0) return;
    const Ctx = struct {
        a: std.mem.Allocator,
        fn split(name: []const u8) ?struct { path: []const u8, attr: []const u8 } {
            const pre = "__zycext";
            if (!std.mem.startsWith(u8, name, pre)) return null;
            const rest = name[pre.len..];
            const sep = std.mem.indexOf(u8, rest, "__") orelse return null;
            const idx = std.fmt.parseInt(usize, rest[0..sep], 10) catch return null;
            const paths = @import("../modules/mod.zig").cext_paths.items;
            if (idx >= paths.len) return null;
            return .{ .path = paths[idx], .attr = rest[sep + 2 ..] };
        }
        fn str(c: *@This(), at: *Node, s: []const u8) *Node {
            const x = c.a.create(Node) catch @panic("OOM");
            x.* = .{ .kind = .string_literal, .line = at.line, .col = at.col, .file = at.file, .data = .{ .string_literal = .{ .value = s } } };
            return x;
        }
        fn ident(c: *@This(), at: *Node, s: []const u8) *Node {
            const x = c.a.create(Node) catch @panic("OOM");
            x.* = .{ .kind = .identifier, .line = at.line, .col = at.col, .file = at.file, .data = .{ .identifier = .{ .name = s } } };
            return x;
        }
        fn visit(c: *@This(), m: *Node) void {
            if (m.kind == .call and m.data.call.callee.kind == .identifier) {
                if (split(m.data.call.callee.data.identifier.name)) |sp| {
                    const cl = m.data.call;
                    for (cl.args) |x| visit(c, x);
                    for (cl.kwargs) |kw| visit(c, kw.value);
                    const tup = c.a.create(Node) catch @panic("OOM");
                    tup.* = .{ .kind = .tuple, .line = m.line, .col = m.col, .file = m.file, .data = .{ .tuple = .{ .elements = cl.args } } };
                    const ents = c.a.alloc(ast.DictEntry, cl.kwargs.len) catch @panic("OOM");
                    for (cl.kwargs, 0..) |kw, i| ents[i] = .{ .key = c.str(m, kw.name), .value = kw.value };
                    const dct = c.a.create(Node) catch @panic("OOM");
                    dct.* = .{ .kind = .dict, .line = m.line, .col = m.col, .file = m.file, .data = .{ .dict = .{ .entries = ents } } };
                    const args = c.a.alloc(*Node, 4) catch @panic("OOM");
                    args[0] = c.str(m, sp.path);
                    args[1] = c.str(m, sp.attr);
                    args[2] = tup;
                    args[3] = dct;
                    m.data.call = .{ .callee = c.ident(m, "__zy___zycapi_call"), .args = args };
                    return;
                }
            }
            if (m.kind == .identifier) {
                if (split(m.data.identifier.name)) |sp| {
                    const args = c.a.alloc(*Node, 2) catch @panic("OOM");
                    args[0] = c.str(m, sp.path);
                    args[1] = c.str(m, sp.attr);
                    const callee = c.ident(m, "__zy___zycapi_get");
                    const nc = Node{ .kind = .call, .line = m.line, .col = m.col, .file = m.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
                    replaceKeepFormat(m, &nc);
                    return;
                }
            }
            ast.forEachChild(m, c, visit);
        }
    };
    var ctx = Ctx{ .a = a };
    Ctx.visit(&ctx, n);
}


/// `subprocess.run(..., text=True)`: el resultado es `str` en vez de `bytes`,
/// y eso se decide al compilar. Con `text=True`, `universal_newlines=True` o
/// `encoding=...`, la llamada pasa a la variante de texto (`<símbolo>_t`) y
/// esos argumentos se quitan (stdlib/mod.zig: `subprocess_members`).
pub fn subprocessText(a: std.mem.Allocator, n: *Node) void {
    const Ctx = struct {
        a: std.mem.Allocator,
        fn visit(c: *@This(), m: *Node) void {
            ast.forEachChild(m, c, visit);
            if (m.kind != .call) return;
            const cl = &m.data.call;
            if (cl.callee.kind != .identifier) return;
            const name = cl.callee.data.identifier.name;
            const known = [_][]const u8{ "__zy_subprocess_run", "__zy_subprocess_check_output", "__zy_subprocess_Popen" };
            for (known) |k| {
                if (!std.mem.eql(u8, name, k)) continue;
                var text = false;
                var keep = std.ArrayList(ast.KwArg).empty;
                for (cl.kwargs) |kw| {
                    if (std.mem.eql(u8, kw.name, "text") or std.mem.eql(u8, kw.name, "universal_newlines")) {
                        if (kw.value.kind == .bool_literal and kw.value.data.bool_literal.value) text = true;
                        continue;
                    }
                    if (std.mem.eql(u8, kw.name, "encoding")) {
                        if (kw.value.kind != .none_literal) text = true;
                        continue;
                    }
                    if (std.mem.eql(u8, kw.name, "errors") or std.mem.eql(u8, kw.name, "bufsize") or
                        std.mem.eql(u8, kw.name, "close_fds")) continue;
                    keep.append(c.a, kw) catch return;
                }
                cl.kwargs = keep.items;
                if (text) {
                    const nn = c.a.create(Node) catch return;
                    nn.* = cl.callee.*;
                    nn.data.identifier.name = std.fmt.allocPrint(c.a, "{s}_t", .{name}) catch return;
                    cl.callee = nn;
                }
                return;
            }
        }
    };
    var ctx = Ctx{ .a = a };
    Ctx.visit(&ctx, n);
}


/// `math.grad(f)` / `math.value_and_grad(f)` (autograd, stdlib/math/autograd.py),
/// antes de enlazar los módulos: la llamada pasa a ser la función
///     def __zy_grad_f(x, y):
///         __v = __zy_ad.leaf(x)
///         return __zy_ad.backward(f(__v, y), __v)
/// que llama a `f` con una `Var` en el primer argumento: `f` se especializa
/// para ella como para cualquier tipo, y cada operación queda en la cinta.
/// Se añade `import math.autograd as __zy_ad`. `f` tiene que ser una
/// función del programa (por su nombre).
pub fn gradPrelink(a: std.mem.Allocator, program: *Node) !void {
    const Found = struct { name: []const u8, value_too: bool };
    var found = std.ArrayList(Found).empty;
    var funcs = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| {
        if (st.kind == .function_def) try funcs.put(st.data.function_def.name, st);
    }
    const Ctx = struct {
        a: std.mem.Allocator,
        funcs: *std.StringHashMap(*Node),
        found: *std.ArrayList(Found),
        fn visit(c: *@This(), n: *Node) void {
            if (n.kind == .call) {
                const cl = n.data.call;
                if (cl.callee.kind == .member and cl.callee.data.member.target.kind == .identifier and
                    std.mem.eql(u8, cl.callee.data.member.target.data.identifier.name, "math") and
                    cl.args.len == 1 and cl.args[0].kind == .identifier)
                {
                    const m = cl.callee.data.member.name;
                    const vg = std.mem.eql(u8, m, "value_and_grad");
                    const fname = cl.args[0].data.identifier.name;
                    if ((vg or std.mem.eql(u8, m, "grad")) and c.funcs.contains(fname)) {
                        const new_name = std.fmt.allocPrint(c.a, "__zy_{s}_{s}", .{ if (vg) "vgrad" else "grad", fname }) catch return;
                        const ni = Node{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = new_name } } };
                        replaceKeepFormat(n, &ni);
                        for (c.found.items) |f| if (std.mem.eql(u8, f.name, fname) and f.value_too == vg) return;
                        c.found.append(c.a, .{ .name = fname, .value_too = vg }) catch {};
                        return;
                    }
                }
            }
            ast.forEachChild(n, c, visit);
        }
    };
    var ctx = Ctx{ .a = a, .funcs = &funcs, .found = &found };
    for (program.data.program.body) |st| Ctx.visit(&ctx, st);
    if (found.items.len == 0) return;

    // El código de las funciones nuevas, como texto de Python.
    var src = std.ArrayList(u8).empty;
    try src.appendSlice(a, "import math.autograd as __zy_ad\n");
    for (found.items) |f| {
        const fd = funcs.get(f.name).?.data.function_def;
        if (fd.params.len == 0) continue;
        var ps = std.ArrayList(u8).empty;
        var call_args = std.ArrayList(u8).empty;
        for (fd.params, 0..) |p, i| {
            if (i > 0) {
                try ps.appendSlice(a, ", ");
                try call_args.appendSlice(a, ", ");
            }
            try ps.appendSlice(a, p.name);
            try call_args.appendSlice(a, if (i == 0) "__v" else p.name);
        }
        const p0 = fd.params[0].name;
        if (f.value_too) {
            try src.print(a, "def __zy_vgrad_{s}({s}):\n    __v = __zy_ad.leaf({s})\n    __y = {s}({s})\n    return __zy_ad.value_of(__y), __zy_ad.grad_as({s}, __zy_ad.backward(__y, __v))\n", .{ f.name, ps.items, p0, f.name, call_args.items, p0 });
        } else {
            try src.print(a, "def __zy_grad_{s}({s}):\n    __v = __zy_ad.leaf({s})\n    return __zy_ad.grad_as({s}, __zy_ad.backward({s}({s}), __v))\n", .{ f.name, ps.items, p0, p0, f.name, call_args.items });
        }
    }
    var lex = lexer.Lexer.init(a, src.items);
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const extra = try p.parseProgram();
    // El `import` al principio; las funciones al final (después de `f`).
    const body = program.data.program.body;
    const eb = extra.data.program.body;
    const nb = try a.alloc(*Node, body.len + eb.len);
    nb[0] = eb[0];
    @memcpy(nb[1 .. 1 + body.len], body);
    @memcpy(nb[1 + body.len ..], eb[1..]);
    program.data.program.body = nb;
}


/// `unittest.main()`: las pruebas son los métodos `test*` de las subclases de
/// `unittest.TestCase`, que se conocen al compilar. La llamada se sustituye
/// por el código que las ejecuta una a una, en el orden de CPython (clases y
/// métodos por orden alfabético) y con su informe (stdlib/unittest.py).
pub fn unittestMain(a: std.mem.Allocator, program: *Node) !void {
    const base_name = "zy_unittest__TestCase";
    var classes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, st);
    // ¿Hereda `cn` de TestCase?
    const Is = struct {
        fn testCase(cls: *std.StringHashMap(*Node), cn: []const u8, depth: usize) bool {
            if (depth > 32) return false;
            if (std.mem.eql(u8, cn, base_name)) return true;
            const node = cls.get(cn) orelse return false;
            for (node.data.class_def.bases) |b| if (testCase(cls, b, depth + 1)) return true;
            return false;
        }
        fn collectTests(cls: *std.StringHashMap(*Node), cn: []const u8, out: *NameSet, depth: usize) void {
            if (depth > 32 or std.mem.eql(u8, cn, base_name)) return;
            const node = cls.get(cn) orelse return;
            for (node.data.class_def.methods) |m| if (m.kind == .function_def and std.mem.startsWith(u8, m.data.function_def.name, "test")) {
                out.put(m.data.function_def.name, {}) catch {};
            };
            for (node.data.class_def.bases) |b| collectTests(cls, b, out, depth + 1);
        }
        fn lessThan(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, ast.displayName(x), ast.displayName(y));
        }
        fn lessStr(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    };
    // Every subclass of TestCase in the program is registered right after its
    // definition: its test methods, their docstrings, a factory, its class
    // fixtures and the skip reason of a `@skip`/`@skipIf`/`@skipUnless`
    // class decorator (stdlib/unittest.py `_register`).
    var any_case = false;
    var out = std.ArrayList(*Node).empty;
    for (program.data.program.body) |st| {
        try out.append(a, st);
        if (st.kind != .class_def) continue;
        const cn = st.data.class_def.name;
        if (std.mem.eql(u8, cn, base_name) or !Is.testCase(&classes, cn, 0)) continue;
        if (std.mem.startsWith(u8, cn, "zy_unittest__")) continue;
        any_case = true;
        var tests = NameSet.init(a);
        Is.collectTests(&classes, cn, &tests, 0);
        const keys = try a.dupe([]const u8, tests.keys());
        std.mem.sort([]const u8, keys, {}, Is.lessStr);
        // The class's skip decorator, removed (the runner reports the skip).
        var skip_node: ?*Node = null;
        var decs = std.ArrayList(*Node).empty;
        for (st.data.class_def.decorators) |d| {
            if (d.kind == .call and d.data.call.callee.kind == .identifier) {
                const dn = d.data.call.callee.data.identifier.name;
                const args = d.data.call.args;
                if (std.mem.eql(u8, dn, "zy_unittest__skip") and args.len >= 1) {
                    skip_node = args[0];
                    continue;
                }
                if ((std.mem.eql(u8, dn, "zy_unittest__skipIf") or std.mem.eql(u8, dn, "zy_unittest__skipUnless")) and args.len >= 2) {
                    const none = try a.create(Node);
                    none.* = .{ .kind = .none_literal, .line = d.line, .col = d.col, .file = d.file, .data = .{ .none_literal = {} } };
                    const ie = try a.create(Node);
                    const is_if = std.mem.eql(u8, dn, "zy_unittest__skipIf");
                    ie.* = .{ .kind = .if_expr, .line = d.line, .col = d.col, .file = d.file, .data = .{ .if_expr = .{ .cond = args[0], .then_val = if (is_if) args[1] else none, .else_val = if (is_if) none else args[1] } } };
                    skip_node = ie;
                    continue;
                }
            }
            try decs.append(a, d);
        }
        st.data.class_def.decorators = decs.items;
        const shown = ast.displayName(cn);
        const module: []const u8 = if (std.mem.startsWith(u8, cn, "zy_")) blk: {
            const k = std.mem.lastIndexOf(u8, cn, "__") orelse break :blk "__main__";
            break :blk if (k > 3) cn[3..k] else "__main__";
        } else "__main__";
        var src = std.ArrayList(u8).empty;
        try src.print(a, "zy_unittest___register(\"{s}\", \"{s}\", [", .{ shown, module });
        for (keys, 0..) |m, k| {
            if (k > 0) try src.appendSlice(a, ", ");
            try src.print(a, "{s}(\"{s}\")", .{ cn, m });
        }
        try src.appendSlice(a, "], [");
        for (keys, 0..) |m, k| {
            if (k > 0) try src.appendSlice(a, ", ");
            try src.print(a, "\"{s}\"", .{m});
        }
        try src.appendSlice(a, "], {");
        var nd: usize = 0;
        for (keys) |m| if (methodDoc(&classes, cn, m, 0)) |doc| {
            if (nd > 0) try src.appendSlice(a, ", ");
            nd += 1;
            try src.print(a, "\"{s}\": \"", .{m});
            for (doc) |ch| switch (ch) {
                '\\' => try src.appendSlice(a, "\\\\"),
                '"' => try src.appendSlice(a, "\\\""),
                '\n' => try src.appendSlice(a, "\\n"),
                '\r' => try src.appendSlice(a, "\\r"),
                '\t' => try src.appendSlice(a, "\\t"),
                else => try src.append(a, ch),
            };
            try src.appendSlice(a, "\"");
        };
        try src.appendSlice(a, "}, None, None, None)\n");
        var lex = lexer.Lexer.init(a, src.items);
        const toks = try lex.tokenize();
        var p = parser.Parser.init(a, toks);
        const extra = try p.parseProgram();
        const reg = extra.data.program.body[0];
        if (skip_node) |sn| {
            const cargs = reg.data.expr_stmt.expr.data.call.args;
            cargs[cargs.len - 1] = sn;
        }
        ast.setFile(reg, st.file);
        const P = struct {
            line: usize,
            fn visit(pp: *@This(), n: *Node) void {
                n.line = pp.line;
                ast.forEachChild(n, pp, visit);
            }
        };
        var pp = P{ .line = st.line };
        P.visit(&pp, reg);
        try out.append(a, reg);
    }
    if (any_case) program.data.program.body = out.items;
    try assertIsInstanceCalls(a, program);
}

/// `self.assertIsInstance(x, C[, msg])`: `self._assert_isinstance(
/// isinstance(x, C), x, "<class 'C'>"[, msg])` (the test made at the call,
/// with the class's repr written out).
fn assertIsInstanceCalls(a: std.mem.Allocator, program: *Node) !void {
    const V = struct {
        a: std.mem.Allocator,
        fn clsRepr(v: *@This(), n: *Node, buf: *std.ArrayList(u8)) !bool {
            if (n.kind == .tuple) {
                try buf.append(v.a, '(');
                for (n.data.tuple.elements, 0..) |e, i| {
                    if (i > 0) try buf.appendSlice(v.a, ", ");
                    if (!try v.clsRepr(e, buf)) return false;
                }
                if (n.data.tuple.elements.len == 1) try buf.append(v.a, ',');
                try buf.append(v.a, ')');
                return true;
            }
            if (n.kind != .identifier) return false;
            const nm = n.data.identifier.name;
            if (std.mem.startsWith(u8, nm, "zy_")) {
                const k = std.mem.lastIndexOf(u8, nm, "__") orelse return false;
                try buf.print(v.a, "<class '{s}.{s}'>", .{ nm[3..k], nm[k + 2 ..] });
            } else if (nm.len > 0 and std.ascii.isUpper(nm[0]) and !std.mem.endsWith(u8, nm, "Error") and !std.mem.endsWith(u8, nm, "Exception") and !std.mem.endsWith(u8, nm, "Warning")) {
                try buf.print(v.a, "<class '__main__.{s}'>", .{nm});
            } else {
                try buf.print(v.a, "<class '{s}'>", .{nm});
            }
            return true;
        }
        fn visit(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, visit);
            if (n.kind != .call or n.data.call.callee.kind != .member) return;
            const mem = &n.data.call.callee.data.member;
            const neg = std.mem.eql(u8, mem.name, "assertNotIsInstance");
            if (!neg and !std.mem.eql(u8, mem.name, "assertIsInstance")) return;
            const args = n.data.call.args;
            if (args.len < 2 or args.len > 3) return;
            var buf = std.ArrayList(u8).empty;
            if (!(v.clsRepr(args[1], &buf) catch false)) return;
            const isn = v.a.create(Node) catch return;
            const isn_callee = v.a.create(Node) catch return;
            isn_callee.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = "isinstance" } } };
            const iargs = v.a.alloc(*Node, 2) catch return;
            iargs[0] = args[0];
            iargs[1] = args[1];
            isn.* = .{ .kind = .call, .line = n.line, .col = n.col, .file = n.file, .data = .{ .call = .{ .callee = isn_callee, .args = iargs } } };
            const rs = v.a.create(Node) catch return;
            rs.* = .{ .kind = .string_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .string_literal = .{ .value = buf.items } } };
            const nargs = v.a.alloc(*Node, args.len + 1) catch return;
            nargs[0] = isn;
            nargs[1] = args[0];
            nargs[2] = rs;
            if (args.len == 3) nargs[3] = args[2];
            n.data.call.args = nargs;
            mem.name = if (neg) "_assert_not_isinstance" else "_assert_isinstance";
        }
    };
    var v = V{ .a = a };
    for (program.data.program.body) |st| v.visit(st);
}

/// The docstring of test method `m` of class `cn` (or of a base), if any.
fn methodDoc(classes: *std.StringHashMap(*Node), cn: []const u8, m: []const u8, depth: usize) ?[]const u8 {
    if (depth > 32) return null;
    const node = classes.get(cn) orelse return null;
    for (node.data.class_def.methods) |fd| if (fd.kind == .function_def and std.mem.eql(u8, fd.data.function_def.name, m)) {
        const body = fd.data.function_def.body;
        if (body.len > 0 and body[0].kind == .expr_stmt and body[0].data.expr_stmt.expr.kind == .string_literal)
            return body[0].data.expr_stmt.expr.data.string_literal.value;
        return null;
    };
    for (node.data.class_def.bases) |b| if (methodDoc(classes, b, m, depth + 1)) |d| return d;
    return null;
}


/// Los métodos de `multiprocessing.Pool` que se reducen a `map`:
///
/// - `pool.imap(f, xs)` / `imap_unordered`: `pool.map(f, xs)` (los
///   resultados, en orden; se recorren igual);
/// - `pool.starmap(f, xs)`: `pool.map` de una función que desempaqueta;
/// - `pool.apply(f, args)`: `f(*args)` (espera al resultado, como `apply`).
pub fn poolMethods(a: std.mem.Allocator, program: *Node) !void {
    // Los nombres atados a un `Pool(...)` (asignación o `with ... as`).
    var pools = std.StringHashMap(void).init(a);
    const isPoolCall = struct {
        fn f(e: *Node) bool {
            return e.kind == .call and e.data.call.callee.kind == .identifier and
                std.mem.eql(u8, e.data.call.callee.data.identifier.name, "__zy_multiprocessing_Pool");
        }
    }.f;
    const PoolScan = struct {
        pools: *std.StringHashMap(void),
        fn go(sc: *@This(), n: *Node) void {
            if (n.kind == .assign and n.data.assign.target_node == null and isPoolCall(n.data.assign.value)) sc.pools.put(n.data.assign.target, {}) catch {};
            if (n.kind == .with_stmt) for (n.data.with_stmt.items) |it| if (it.var_name) |vn| if (isPoolCall(it.expr)) sc.pools.put(vn, {}) catch {};
            ast.forEachChild(n, sc, go);
        }
    };
    var sc = PoolScan{ .pools = &pools };
    for (program.data.program.body) |st| PoolScan.go(&sc, st);
    if (pools.count() == 0) return;
    const V = struct {
        a: std.mem.Allocator,
        pools: *std.StringHashMap(void),
        defs: std.ArrayList(*Node) = .empty,
        n: usize = 0,
        fn mk(v: *@This(), at: *Node, kind: ast.NodeKind, data: Node.Data) !*Node {
            const x = try v.a.create(Node);
            x.* = .{ .kind = kind, .data = data, .line = at.line, .col = at.col, .file = at.file };
            return x;
        }
        fn rewrite(v: *@This(), n: *Node) !void {
            if (n.kind != .call) return;
            const c = &n.data.call;
            if (c.callee.kind != .member or c.callee.data.member.target.kind != .identifier) return;
            if (!v.pools.contains(c.callee.data.member.target.data.identifier.name)) return;
            const m = c.callee.data.member.name;
            if ((std.mem.eql(u8, m, "imap") or std.mem.eql(u8, m, "imap_unordered")) and c.args.len >= 2) {
                c.callee.data.member.name = "map";
                c.args = c.args[0..2];
                return;
            }
            if (std.mem.eql(u8, m, "starmap") and c.args.len >= 2 and c.args[0].kind == .identifier) {
                // `def __zy_starN(a): return f(*a)`, y `map` con ella.
                v.n += 1;
                const name = try std.fmt.allocPrint(v.a, "zy___star{d}", .{v.n});
                const params = try v.a.alloc(ast.Param, 1);
                params[0] = .{ .name = "__zy_sa" };
                const inner = try v.mk(n, .call, .{ .call = .{ .callee = try v.mk(n, .identifier, .{ .identifier = .{ .name = c.args[0].data.identifier.name } }), .args = &.{}, .star_args = try v.mk(n, .identifier, .{ .identifier = .{ .name = "__zy_sa" } }) } });
                const body = try v.a.alloc(*Node, 1);
                body[0] = try v.mk(n, .return_stmt, .{ .return_stmt = .{ .value = inner } });
                try v.defs.append(v.a, try v.mk(n, .function_def, .{ .function_def = .{ .name = name, .params = params, .body = body } }));
                c.callee.data.member.name = "map";
                const args = try v.a.alloc(*Node, 2);
                args[0] = try v.mk(n, .identifier, .{ .identifier = .{ .name = name } });
                args[1] = c.args[1];
                c.args = args;
                return;
            }
            if (std.mem.eql(u8, m, "apply") and c.args.len >= 1) {
                const f = c.args[0];
                c.callee = f;
                c.star_args = if (c.args.len >= 2) c.args[1] else null;
                c.args = &.{};
            }
        }
        fn visit(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, visit);
            v.rewrite(n) catch {};
        }
    };
    var v = V{ .a = a, .pools = &pools };
    for (program.data.program.body) |st| V.visit(&v, st);
    if (v.defs.items.len > 0) program.data.program.body = try std.mem.concat(a, *Node, &.{ v.defs.items, program.data.program.body });
}


/// Cuántos grupos que capturan tiene un patrón de `re` (un literal).
pub fn reGroupCount(p: []const u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    var in_class = false;
    while (i < p.len) : (i += 1) {
        const ch = p[i];
        if (ch == '\\') {
            i += 1;
            continue;
        }
        if (in_class) {
            if (ch == ']') in_class = false;
            continue;
        }
        if (ch == '[') {
            in_class = true;
            if (i + 1 < p.len and p[i + 1] == ']') i += 1;
            continue;
        }
        if (ch != '(') continue;
        if (i + 1 < p.len and p[i + 1] == '?') {
            if (i + 3 < p.len and p[i + 2] == 'P' and p[i + 3] == '<') n += 1;
            continue;
        }
        n += 1;
    }
    return n;
}


/// `re` (stdlib/re.py) devuelve tipos distintos según el patrón: lo que se
/// sabe al compilar se elige aquí.
///
/// - `m.group(1, 2)`: la tupla `(m.group(1), m.group(2))`.
/// - `re.findall(p, s)` con dos o más grupos en `p`: una lista de tuplas.
/// - `re.split(p, s)` con grupos: los grupos que no participan son None.
pub fn reCalls(a: std.mem.Allocator, program: *Node) !void {
    var uses = false;
    var pats = std.StringHashMap([]const u8).init(a);
    const ReScan = struct {
        uses: *bool,
        pats: *std.StringHashMap([]const u8),
        fn go(sc: *@This(), n: *Node) void {
            if (n.kind == .identifier and std.mem.startsWith(u8, n.data.identifier.name, "zy_re__")) sc.uses.* = true;
            // `p = re.compile("...")`: el patrón de `p`.
            if (n.kind == .assign and n.data.assign.target_node == null) {
                const v = n.data.assign.value;
                if (v.kind == .call and v.data.call.callee.kind == .identifier and
                    std.mem.eql(u8, v.data.call.callee.data.identifier.name, "zy_re__compile") and
                    v.data.call.args.len >= 1 and v.data.call.args[0].kind == .string_literal)
                {
                    sc.pats.put(n.data.assign.target, v.data.call.args[0].data.string_literal.value) catch {};
                }
            }
            ast.forEachChild(n, sc, go);
        }
    };
    var sc = ReScan{ .uses = &uses, .pats = &pats };
    for (program.data.program.body) |st| ReScan.go(&sc, st);
    if (!uses) return;
    const V = struct {
        a: std.mem.Allocator,
        pats: *std.StringHashMap([]const u8),
        fn mk(v: *@This(), at: *Node, kind: ast.NodeKind, data: Node.Data) !*Node {
            const n = try v.a.create(Node);
            n.* = .{ .kind = kind, .data = data, .line = at.line, .col = at.col, .file = at.file };
            return n;
        }
        fn pure(n: *Node) bool {
            return n.kind == .identifier or (n.kind == .member and pure(n.data.member.target));
        }
        fn visit(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, visit);
            if (n.kind != .call) return;
            const c = &n.data.call;
            if (c.callee.kind == .member and std.mem.eql(u8, c.callee.data.member.name, "group") and
                c.args.len >= 2 and c.kwargs.len == 0 and pure(c.callee.data.member.target))
            {
                const els = v.a.alloc(*Node, c.args.len) catch return;
                for (c.args, 0..) |arg, i| {
                    const one = v.a.alloc(*Node, 1) catch return;
                    one[0] = arg;
                    els[i] = v.mk(n, .call, .{ .call = .{ .callee = c.callee, .args = one } }) catch return;
                }
                n.kind = .tuple;
                n.data = .{ .tuple = .{ .elements = els } };
                return;
            }
            // El patrón: el primer argumento de `re.findall`, o el de la
            // variable de `p.findall(...)`.
            var pat: ?[]const u8 = null;
            var name: []const u8 = "";
            var is_mod = false;
            if (c.callee.kind == .identifier) {
                name = c.callee.data.identifier.name;
                if (!std.mem.startsWith(u8, name, "zy_re__")) return;
                name = name["zy_re__".len..];
                is_mod = true;
                if (c.args.len >= 1 and c.args[0].kind == .string_literal) pat = c.args[0].data.string_literal.value;
            } else if (c.callee.kind == .member and c.callee.data.member.target.kind == .identifier) {
                name = c.callee.data.member.name;
                pat = v.pats.get(c.callee.data.member.target.data.identifier.name);
            }
            const p = pat orelse return;
            const groups = reGroupCount(p);
            const new_name: ?[]const u8 = if (std.mem.eql(u8, name, "findall") and groups >= 2)
                "_findall_tuples"
            else if (std.mem.eql(u8, name, "split") and groups >= 1)
                "_split_groups"
            else
                null;
            const nn = new_name orelse return;
            if (is_mod) {
                c.callee.data.identifier.name = std.fmt.allocPrint(v.a, "zy_re__{s}", .{nn}) catch return;
            } else {
                c.callee.data.member.name = nn;
            }
        }
    };
    var v = V{ .a = a, .pats = &pats };
    for (program.data.program.body) |st| V.visit(&v, st);
}
