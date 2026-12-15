//! Default arguments: the `if x is None: x = []` idiom turned into a
//! fresh default, and `None` defaults.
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
const callableValues = @import("functions_and_values.zig").callableValues;
const zigReservedNames = @import("functions_and_values.zig").zigReservedNames;
const NameSet = @import("functions_and_values.zig").NameSet;
const boundNames = @import("functions_and_values.zig").boundNames;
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

/// El idioma de Python para un argumento mutable por defecto:
///
///     def f(xs, memo=None):
///         if memo is None:
///             memo = {}
///
/// Existe porque Python evalúa el valor por defecto **una sola vez**, al
/// definir la función, y compartirlo entre llamadas es la trampa clásica. Zython
/// emite el valor por defecto en cada sitio de llamada, así que ahí no hay
/// trampa: `memo={}` ya significa "uno nuevo por llamada". La guarda se convierte
/// entonces en el valor por defecto y desaparece, que es lo que el programador
/// quería decir.
///
/// Sin esto, el parámetro es un opcional que el resto del compilador no puede
/// indexar ni recorrer, porque el estrechamiento por flujo (`is None` dentro de
/// un `if`) no existe.
pub fn mutableDefault(a: std.mem.Allocator, fd_node: *Node) !void {
    const fd = &fd_node.data.function_def;
    if (fd.body.len == 0) return;

    var keep = std.ArrayList(*Node).empty;
    var changed = false;
    // (Every guard renames what follows it: `context` and `rounding` both.)
    var renaming = std.ArrayList(struct { from: []const u8, to: []const u8 }).empty;
    for (fd.body) |st| {
        for (renaming.items) |r| renameVar(st, r.from, r.to);
        if (guardedDefault(fd.*, st)) |g| {
            // Subirla al sitio de la llamada no vale: quien llama puede pasar
            // `None` a propósito (`g(args)` reenviando el suyo), y entonces
            // la guarda tiene que actuar dentro.
            if (true) {
                // No se puede subir: la guarda pasa a dar valor a un nombre
                // nuevo, que ya nunca es None, y lo que sigue usa ese nombre.
                // `p` deja de reasignarse, así que `p is None` se decide por
                // especialización (static_none.zig).
                const fresh = try std.fmt.allocPrint(a, "{s}__zy_g", .{g.param});
                const f = &st.data.if_stmt;
                f.then_body[0].data.assign.target = fresh;
                const id = try a.create(Node);
                id.* = .{ .kind = .identifier, .line = st.line, .col = st.col, .file = st.file, .data = .{ .identifier = .{ .name = g.param } } };
                const asn = try a.create(Node);
                asn.* = .{ .kind = .assign, .line = st.line, .col = st.col, .file = st.file, .data = .{ .assign = .{ .target = fresh, .value = id } } };
                const eb = try a.alloc(*Node, 1);
                eb[0] = asn;
                f.else_body = eb;
                try keep.append(a, st);
                try renaming.append(a, .{ .from = g.param, .to = fresh });
                changed = true;
                continue;
            }
            // El parámetro pasa a tener ese valor por defecto, uno nuevo en
            // cada llamada (lo que hacía la guarda).
            for (fd.params, 0..) |p, i| {
                if (std.mem.eql(u8, p.name, g.param)) {
                    fd.params[i].default = g.value;
                    fd.params[i].fresh_default = true;
                    fd.params[i].none_default = true;
                    break;
                }
            }
            changed = true;
            continue; // la guarda se elimina
        }
        try keep.append(a, st);
    }
    if (changed) fd.body = try keep.toOwnedSlice(a);
}


pub const Guarded = struct { param: []const u8, value: *Node };


/// Cambia el nombre `from` por `to` en una sentencia: lecturas y destinos.
pub fn renameVar(st: *Node, from: []const u8, to: []const u8) void {
    const R = struct {
        from: []const u8,
        to: []const u8,
        fn go(r: *@This(), n: *Node) void {
            switch (n.kind) {
                .identifier => if (std.mem.eql(u8, n.data.identifier.name, r.from)) {
                    n.data.identifier.name = r.to;
                },
                .assign => if (n.data.assign.target_node == null and std.mem.eql(u8, n.data.assign.target, r.from)) {
                    n.data.assign.target = r.to;
                },
                .aug_assign => if (n.data.aug_assign.target_node == null and std.mem.eql(u8, n.data.aug_assign.target, r.from)) {
                    n.data.aug_assign.target = r.to;
                },
                .for_stmt => if (std.mem.eql(u8, n.data.for_stmt.var_name, r.from)) {
                    n.data.for_stmt.var_name = r.to;
                },
                .tuple_unpack => for (n.data.tuple_unpack.targets) |*t| {
                    if (std.mem.eql(u8, t.*, r.from)) t.* = r.to;
                },
                .walrus_expr => if (std.mem.eql(u8, n.data.walrus_expr.name, r.from)) {
                    n.data.walrus_expr.name = r.to;
                },
                // `except E as e`, `with cm as x`: they bind it too.
                .try_stmt => {
                    for (n.data.try_stmt.handlers) |*h| if (h.name) |hn| if (std.mem.eql(u8, hn, r.from)) {
                        h.name = r.to;
                    };
                    if (n.data.try_stmt.except_name) |en| if (std.mem.eql(u8, en, r.from)) {
                        n.data.try_stmt.except_name = r.to;
                    };
                },
                .with_stmt => for (n.data.with_stmt.items) |*it| if (it.var_name) |vn| if (std.mem.eql(u8, vn, r.from)) {
                    it.var_name = r.to;
                },
                // A nested def that binds the variable (`nonlocal p`).
                .nonlocal_stmt => for (n.data.nonlocal_stmt.names) |*x| {
                    if (std.mem.eql(u8, x.*, r.from)) x.* = r.to;
                },
                else => {},
            }
            ast.forEachChild(n, r, go);
        }
    };
    var r = R{ .from = from, .to = to };
    R.go(&r, st);
}


/// ¿Puede `value` evaluarse fuera de la función? No debe nombrar ningún
/// parámetro ni ningún nombre que la función asigne (sus variables locales).
pub fn hoistable(a: std.mem.Allocator, fd: ast.FunctionDef, value: *Node) !bool {
    var locals = std.StringHashMap(void).init(a);
    for (fd.params) |p| try locals.put(p.name, {});
    const Loc = struct {
        set: *std.StringHashMap(void),
        fn go(l: *@This(), n: *Node) void {
            switch (n.kind) {
                .assign => if (n.data.assign.target_node == null) l.set.put(n.data.assign.target, {}) catch {},
                .aug_assign => if (n.data.aug_assign.target_node == null) l.set.put(n.data.aug_assign.target, {}) catch {},
                .for_stmt => l.set.put(n.data.for_stmt.var_name, {}) catch {},
                .function_def => {
                    l.set.put(n.data.function_def.name, {}) catch {};
                    return; // su cuerpo es otro ámbito
                },
                else => {},
            }
            ast.forEachChild(n, l, go);
        }
    };
    var loc = Loc{ .set = &locals };
    for (fd.body) |st| Loc.go(&loc, st);
    const Uses = struct {
        set: *std.StringHashMap(void),
        bad: bool = false,
        fn go(u: *@This(), n: *Node) void {
            if (n.kind == .identifier and u.set.contains(n.data.identifier.name)) u.bad = true;
            // Una lambda o comprensión tiene sus propias variables: se descarta
            // por prudencia.
            if (n.kind == .lambda_expr or n.kind == .list_comp or n.kind == .dict_comp or n.kind == .set_comp) u.bad = true;
            ast.forEachChild(n, u, go);
        }
    };
    var uses = Uses{ .set = &locals };
    Uses.go(&uses, value);
    return !uses.bad;
}


/// Una llamada que pasa `None` explícito a un parámetro cuyo valor por
/// defecto salió de la guarda `if p is None:` recibe ese valor por defecto,
/// igual que antes hacía la guarda.
pub fn noneDefaultArgs(a: std.mem.Allocator, program: *Node) !void {
    var funcs = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| {
        if (st.kind == .function_def) try funcs.put(st.data.function_def.name, st);
    }
    const V = struct {
        a: std.mem.Allocator,
        funcs: *std.StringHashMap(*Node),
        fn go(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, go);
            if (n.kind != .call) return;
            const c = &n.data.call;
            if (c.callee.kind != .identifier) return;
            const fnode = v.funcs.get(c.callee.data.identifier.name) orelse return;
            const params = fnode.data.function_def.params;
            for (c.args, 0..) |arg, i| {
                if (i >= params.len or params[i].is_vararg) break;
                if (arg.kind == .none_literal and params[i].none_default) {
                    c.args[i] = clone.node(v.a, params[i].default.?) catch return;
                }
            }
            for (c.kwargs) |*kw| {
                if (kw.value.kind != .none_literal) continue;
                for (params) |p| {
                    if (p.none_default and std.mem.eql(u8, p.name, kw.name)) {
                        kw.value = clone.node(v.a, p.default.?) catch return;
                    }
                }
            }
        }
    };
    var v = V{ .a = a, .funcs = &funcs };
    for (program.data.program.body) |st| V.go(&v, st);
}


/// Reconoce `if <param> is None: <param> = <expr>` sobre un parámetro cuyo
/// valor por defecto es `None`, sin `else` y con una sola sentencia dentro.
pub fn guardedDefault(fd: ast.FunctionDef, st: *Node) ?Guarded {
    if (st.kind != .if_stmt) return null;
    const f = st.data.if_stmt;
    if (f.else_body != null) return null;
    if (f.then_body.len != 1) return null;
    if (f.cond.kind != .binary_op) return null;
    const c = f.cond.data.binary_op;
    if (c.op != .is) return null;
    if (c.left.kind != .identifier or c.right.kind != .none_literal) return null;
    const name = c.left.data.identifier.name;

    const asn = f.then_body[0];
    if (asn.kind != .assign) return null;
    if (asn.data.assign.target_node != null) return null;
    if (!std.mem.eql(u8, asn.data.assign.target, name)) return null;

    // Debe ser un parámetro cuyo valor por defecto es None.
    for (fd.params) |p| {
        if (!std.mem.eql(u8, p.name, name)) continue;
        const d = p.default orelse return null;
        if (d.kind != .none_literal) return null;
        return .{ .param = name, .value = asn.data.assign.value };
    }
    return null;
}

/// A default is evaluated once, when its `def` runs, and kept with the
/// function (CPython's `__defaults__`), not each time a call leaves it out:
/// `K = [0]; def f(k=K)`, then `K = [5]`, and `f()` is still `[0]`. A
/// function of the module (and a method of a class of the module) is made
/// once, so what it keeps is a variable of the module of its own,
/// `__zy_dv<n>`, bound where the `def` runs (after the `class` statement,
/// for a method); every call that leaves the parameter out (direct, through
/// a value, through the run-time binder) reads it, as its default is that
/// name. A method's default is evaluated in the class body: a name the body
/// binds before the method is the class's (`def m(self, v=y)`).
/// A default whose value cannot change between the `def` and a call stays
/// as it is: a constant, a name bound once, and an empty or constant
/// container (shared from its first use, `sharedDefault`).
/// `body`: a module's statements in the order its code runs them, as the
/// linker has them before it sets the definitions apart (so the binding
/// runs where the `def` does); `prefix`: the module's names' (`zy_m__`, a
/// variable of the module, `<prefix>_zy_dv<n>`; none for the program's,
/// `__zy_dv<n>`).
pub fn defaultsAtDef(a: std.mem.Allocator, body: []*Node, prefix: []const u8) ![]*Node {
    var binds = std.StringHashMap(usize).init(a);
    try countModuleBinds(&binds, body);
    var x = DefaultsAtDef{ .a = a, .binds = &binds, .prefix = prefix };
    return x.block(body, false);
}

const DefaultsAtDef = struct {
    a: std.mem.Allocator,
    binds: *std.StringHashMap(usize),
    prefix: []const u8,
    var counter: usize = 0;

    /// The statements of module code (the module's, or a block of it: an
    /// `if`, a `try`, a loop), each `def` and `class` with what it binds
    /// where it runs. A `def` in a loop is a function made each time the
    /// loop runs it (desugar `moduleBlockDefs`), keeping the defaults it is
    /// made with (a closure's, `lambda.keepsDefault`): those stay.
    fn block(x: *DefaultsAtDef, body: []*Node, in_loop: bool) error{OutOfMemory}![]*Node {
        var out = std.ArrayList(*Node).empty;
        for (body) |st| {
            switch (st.kind) {
                .function_def => if (!in_loop) try x.hoistParams(st, null, &out),
                .if_stmt => {
                    const f = &st.data.if_stmt;
                    f.then_body = try x.block(f.then_body, in_loop);
                    if (f.else_body) |eb| f.else_body = try x.block(eb, in_loop);
                },
                .while_stmt => st.data.while_stmt.body = try x.block(st.data.while_stmt.body, true),
                .for_stmt => st.data.for_stmt.body = try x.block(st.data.for_stmt.body, true),
                .with_stmt => st.data.with_stmt.body = try x.block(st.data.with_stmt.body, in_loop),
                .try_stmt => {
                    const t = &st.data.try_stmt;
                    t.body = try x.block(t.body, in_loop);
                    for (t.handlers, 0..) |*h, i| {
                        const old = h.body;
                        h.body = try x.block(h.body, in_loop);
                        // (The single handler's legacy copy: the same body.)
                        if (i == 0 and t.except_body != null and t.except_body.?.ptr == old.ptr) t.except_body = h.body;
                    }
                    if (t.handlers.len == 0) if (t.except_body) |eb| {
                        t.except_body = try x.block(eb, in_loop);
                    };
                    if (t.orelse_body) |ob| t.orelse_body = try x.block(ob, in_loop);
                    if (t.finally_body) |fb| t.finally_body = try x.block(fb, in_loop);
                },
                else => {},
            }
            try out.append(x.a, st);
            if (st.kind == .class_def) for (st.data.class_def.methods) |m| {
                if (m.kind != .function_def) continue;
                try x.hoistParams(m, st, &out);
            };
        }
        return out.toOwnedSlice(x.a);
    }

    /// The defaults of `fd` that may change: each into a variable of the
    /// module bound in `out` (`cls`: the class whose body the method is in).
    fn hoistParams(x: *DefaultsAtDef, fd_node: *Node, cls: ?*Node, out: *std.ArrayList(*Node)) !void {
        for (fd_node.data.function_def.params) |*p| {
            if (p.fresh_default) continue;
            const d0 = p.default orelse continue;
            var class_names = false;
            const d = if (cls) |c| try x.classScoped(d0, c, fd_node.line, &class_names) else d0;
            if (!class_names and x.stable(d)) continue;
            const name = try std.fmt.allocPrint(x.a, "{s}{s}_zy_dv{d}", .{ x.prefix, if (x.prefix.len == 0) "_" else "", counter });
            counter += 1;
            const asn = try x.a.create(Node);
            asn.* = .{ .kind = .assign, .line = d0.line, .col = d0.col, .file = d0.file, .data = .{ .assign = .{ .target = name, .value = d } } };
            try out.append(x.a, asn);
            const id = try x.a.create(Node);
            id.* = .{ .kind = .identifier, .line = d0.line, .col = d0.col, .file = d0.file, .data = .{ .identifier = .{ .name = name } } };
            p.default = id;
        }
    }

    /// Does the expression give the same value whenever it is evaluated?
    fn stable(x: *DefaultsAtDef, d: *const Node) bool {
        return switch (d.kind) {
            .int_literal, .float_literal, .string_literal, .bool_literal, .none_literal, .ellipsis_literal => true,
            .unary_op => d.data.unary_op.operand.kind == .int_literal or d.data.unary_op.operand.kind == .float_literal,
            // A builtin, or a name the module binds once: the same object.
            .identifier => (x.binds.get(d.data.identifier.name) orelse 0) <= 1,
            .tuple => for (d.data.tuple.elements) |e| {
                if (!x.stable(e)) break false;
            } else true,
            // A container (`n=[0]`, `cache={}`, `set()`): a new object, so the
            // one made when the `def` runs is kept like any other (every call
            // that leaves it out, through a value or the run-time binder too,
            // shares it, as in Python).
            else => false,
        };
    }

    fn constant(e: *const Node) bool {
        return switch (e.kind) {
            .int_literal, .float_literal, .string_literal, .bool_literal, .none_literal, .ellipsis_literal => true,
            .unary_op => e.data.unary_op.operand.kind == .int_literal or e.data.unary_op.operand.kind == .float_literal,
            .tuple => for (e.data.tuple.elements) |t| {
                if (!constant(t)) break false;
            } else true,
            else => false,
        };
    }

    /// `d` as the class body evaluates it: a name it binds before line
    /// `at` is the class's (`C.name`). (Not inside a lambda or a
    /// comprehension, which have scopes of their own.)
    fn classScoped(x: *DefaultsAtDef, d: *Node, cls: *Node, at: usize, used: *bool) !*Node {
        const cd = cls.data.class_def;
        const R = struct {
            a: std.mem.Allocator,
            cd: ast.ClassDef,
            at: usize,
            used: *bool,
            fn bound(r: *@This(), name: []const u8) bool {
                for (r.cd.class_attrs) |ca| if (ca.kind == .assign and ca.data.assign.target_node == null and ca.line < r.at and
                    std.mem.eql(u8, ca.data.assign.target, name)) return true;
                for (r.cd.methods) |m| if (m.kind == .function_def and m.line < r.at and std.mem.eql(u8, m.data.function_def.name, name)) return true;
                return false;
            }
            fn visit(r: *@This(), n: *Node) void {
                switch (n.kind) {
                    .lambda_expr, .list_comp, .set_comp, .dict_comp => return,
                    else => {},
                }
                ast.forEachChild(n, r, visit);
                if (n.kind != .identifier or !r.bound(n.data.identifier.name)) return;
                const tgt = r.a.create(Node) catch return;
                tgt.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = r.cd.name } } };
                const name = n.data.identifier.name;
                n.* = .{ .kind = .member, .line = n.line, .col = n.col, .file = n.file, .data = .{ .member = .{ .target = tgt, .name = name } } };
                r.used.* = true;
            }
        };
        const c = try clone.node(x.a, d);
        var r = R{ .a = x.a, .cd = cd, .at = at, .used = used };
        // (The expression itself may be just the name.)
        const holder = try x.a.create(Node);
        holder.* = .{ .kind = .expr_stmt, .line = d.line, .col = d.col, .file = d.file, .data = .{ .expr_stmt = .{ .expr = c } } };
        R.visit(&r, holder);
        return holder.data.expr_stmt.expr;
    }
};

/// How many times module code binds each name (assignments, `for`, `def`,
/// `class`, imports, `except ... as`, `with ... as`), and any name a
/// function declares `global` (bound from there: many).
fn countModuleBinds(binds: *std.StringHashMap(usize), body: []const *Node) !void {
    const C = struct {
        binds: *std.StringHashMap(usize),
        fn add(c: *@This(), name: []const u8, n: usize) void {
            const g = c.binds.getOrPut(name) catch return;
            if (!g.found_existing) g.value_ptr.* = 0;
            g.value_ptr.* += n;
        }
        /// `global x` inside a function (at any depth).
        fn globals(c: *@This(), n: *Node) void {
            if (n.kind == .global_stmt) for (n.data.global_stmt.names) |g| c.add(g, 2);
            ast.forEachChild(n, c, globals);
        }
        fn go(c: *@This(), n: *Node) void {
            switch (n.kind) {
                .function_def => {
                    c.add(n.data.function_def.name, 1);
                    for (n.data.function_def.body) |s| c.globals(s);
                    return;
                },
                .class_def => {
                    c.add(n.data.class_def.name, 1);
                    for (n.data.class_def.methods) |m| c.globals(m);
                    return;
                },
                .lambda_expr => return,
                .assign => if (n.data.assign.target_node == null) c.add(n.data.assign.target, 1),
                .aug_assign => if (n.data.aug_assign.target_node == null) c.add(n.data.aug_assign.target, 2),
                .tuple_unpack => for (n.data.tuple_unpack.targets) |t| c.add(t, 1),
                .for_stmt => c.add(n.data.for_stmt.var_name, 2),
                .walrus_expr => c.add(n.data.walrus_expr.name, 1),
                .import_stmt => {
                    const im = n.data.import_stmt;
                    if (im.names.len == 0) c.add(im.alias orelse im.module, 1);
                    for (im.names) |nm| c.add(nm.alias orelse nm.name, 1);
                },
                .with_stmt => for (n.data.with_stmt.items) |it| if (it.var_name) |nm| c.add(nm, 1),
                .try_stmt => for (n.data.try_stmt.handlers) |h| if (h.name) |nm| c.add(nm, 1),
                .del_stmt => if (n.data.del_stmt.target.kind == .identifier) c.add(n.data.del_stmt.target.data.identifier.name, 2),
                else => {},
            }
            ast.forEachChild(n, c, go);
        }
    };
    var c = C{ .binds = binds };
    for (body) |st| C.go(&c, @constCast(st));
}

