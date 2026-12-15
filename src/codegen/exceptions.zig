// Exception support (Fase 1): real `raise`/`try`/`except`/`else`/`finally` with
// runtime propagation via Zig error unions, plus `match`/`case`, `for/while
// else`, user-defined exception classes, and exception chaining.
//
// Model: a function that can (transitively) raise returns `__zy_RErr!T`. `raise`
// stores a descriptor in the thread-local `__zy_exc` and returns
// `error.ZyRaise`, which propagates through Zig's error unions. A `try` lowers
// to a labeled block that runs the body via an inner error-returning closure and
// `catch`es `error.ZyRaise`, dispatching to the first matching handler by type
// id (subclass-aware). Uncaught exceptions reach `mainImpl`/top level and abort
// with a Python-style traceback.
const std = @import("std");
const fns = @import("mod/functions.zig");
const static_none = @import("../static_none.zig");
const excbind = @import("../excbind.zig");
const excnames = @import("../excnames.zig");
const native_args = @import("call/native_args.zig");
pub const builtin_exc = excnames.builtin_exc;
pub const builtinParent = excnames.builtinParent;
const stdlib = @import("../stdlib/mod.zig");
const arrmod = @import("../stdlib/arrays.zig");
const expr = @import("expr.zig");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const mono = @import("../mono.zig");

const Node = ast.Node;
const codegen = @import("mod.zig");
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Scope = @import("scope.zig").Scope;
const stmts = @import("stmt.zig");

/// The set of built-in exception class names, with their runtime type-id macro
/// names. Used both to classify user classes (a class inheriting one of these
/// is an exception) and to lower `raise BuiltinError(...)` / `except Builtin`.

/// Recoge los nombres que el programa captura en algún `except`. Se recorre una
/// sola vez; después `programCatches` es una consulta.
pub fn collectCaught(self: *Codegen, set: *std.StringHashMap(void)) CodegenError!void {
    for (self.m.instances.items) |inst| try collectCaughtBody(self, inst.body, set);
    for (self.m.methods.items) |mi| try collectCaughtBody(self, mi.body, set);
    // `getattr(o, name, default)` and `hasattr(o, name)` catch the
    // AttributeError of the lookup (a `__getattr__` that raises it).
    const V = struct {
        hit: bool = false,
        fn go(v: *@This(), n: *Node) void {
            if (v.hit) return;
            if (n.kind == .call and n.data.call.callee.kind == .identifier) {
                const f = n.data.call.callee.data.identifier.name;
                if ((std.mem.eql(u8, f, "getattr") and n.data.call.args.len == 3) or std.mem.eql(u8, f, "hasattr")) {
                    v.hit = true;
                    return;
                }
            }
            ast.forEachChild(n, v, go);
        }
    };
    var v = V{};
    for (self.m.instances.items) |inst| for (inst.body) |st| V.go(&v, st);
    for (self.m.methods.items) |mi| for (mi.body) |st| V.go(&v, st);
    if (v.hit) try set.put("AttributeError", {});
}

/// The same for code outside functions (the module's): `getattr(o, n, d)`
/// and `hasattr` there catch the lookup's AttributeError too.
pub fn collectImplicitCatch(body: []*Node, set: *std.StringHashMap(void)) CodegenError!void {
    const V = struct {
        hit: bool = false,
        fn go(v: *@This(), n: *Node) void {
            if (v.hit) return;
            if (n.kind == .call and n.data.call.callee.kind == .identifier) {
                const f = n.data.call.callee.data.identifier.name;
                if ((std.mem.eql(u8, f, "getattr") and n.data.call.args.len == 3) or std.mem.eql(u8, f, "hasattr")) {
                    v.hit = true;
                    return;
                }
            }
            ast.forEachChild(n, v, go);
        }
    };
    var v = V{};
    for (body) |st| V.go(&v, st);
    if (v.hit) try set.put("AttributeError", {});
}

pub fn collectCaughtBody(self: *Codegen, body: []*Node, set: *std.StringHashMap(void)) CodegenError!void {
    for (body) |n| {
        switch (n.kind) {
            .try_stmt => {
                const t = n.data.try_stmt;
                for (t.handlers) |h| {
                    // `except:` a secas captura cualquier cosa.
                    if (h.types.len == 0) try set.put("BaseException", {});
                    for (h.types) |tn| {
                        try set.put(tn, {});
                        // (A name that is another's alias, the same class:
                        // `asyncio.TimeoutError` is `TimeoutError`.)
                        if (builtinMacro(tn)) |m| for (builtin_exc) |b| if (std.mem.eql(u8, b.macro, m)) try set.put(b.name, {});
                        // A name that is no exception class (`except
                        // self._error`, a parameter holding one): matched
                        // by its value when it runs, so anything may be it.
                        if (!isBuiltinExc(tn) and !self.m.classes.contains(tn)) try set.put("BaseException", {});
                    }
                    try collectCaughtBody(self, h.body, set);
                }
                try collectCaughtBody(self, t.body, set);
                if (t.orelse_body) |ob| try collectCaughtBody(self, ob, set);
                if (t.finally_body) |fb| try collectCaughtBody(self, fb, set);
            },
            .if_stmt => {
                try collectCaughtBody(self, n.data.if_stmt.then_body, set);
                if (n.data.if_stmt.else_body) |eb| try collectCaughtBody(self, eb, set);
            },
            .while_stmt => try collectCaughtBody(self, n.data.while_stmt.body, set),
            .for_stmt => try collectCaughtBody(self, n.data.for_stmt.body, set),
            .with_stmt => {
                // Un `with` es un manejador: su `__exit__` recibe cualquier
                // excepción del cuerpo (y puede suprimirla).
                try set.put("BaseException", {});
                try collectCaughtBody(self, n.data.with_stmt.body, set);
            },
            .function_def => try collectCaughtBody(self, n.data.function_def.body, set),
            .class_def => for (n.data.class_def.methods) |m| try collectCaughtBody(self, m.data.function_def.body, set),
            .match_stmt => for (n.data.match_stmt.cases) |c| try collectCaughtBody(self, c.body, set),
            else => {},
        }
    }
}

/// ¿Puede este programa capturar una excepción de tipo `name`? Un manejador de
/// una clase base captura a sus descendientes, así que se sube por la cadena.
///
/// La pregunta importa porque una excepción que nadie puede capturar no
/// necesita propagarse: basta con abortar donde se produce, y así el camino
/// rápido no paga nada por una función que "podría" lanzar.
/// Lo que puede lanzar el código de un `eval`/`exec` (cualquier cosa): la
/// primera excepción típica que algún `except` del programa recoge, o null.
pub fn evalExc(self: *Codegen) ?[]const u8 {
    const typical = [_][]const u8{ "SyntaxError", "NameError", "ZeroDivisionError", "TypeError", "ValueError", "AttributeError", "KeyError", "IndexError" };
    for (typical) |e| if (programCatches(self, e)) return e;
    return null;
}

pub fn programCatches(self: *Codegen, name: []const u8) bool {
    // Varias posibles (`"ValueError|KeyError"`): basta con que capture una.
    if (std.mem.indexOfScalar(u8, name, '|') != null) {
        var it = std.mem.splitScalar(u8, name, '|');
        while (it.next()) |one| if (programCatches(self, one)) return true;
        return false;
    }
    const set = self.caught_exc orelse return false;
    var cur: ?[]const u8 = name;
    var guard: u32 = 0;
    while (cur) |c| : (guard += 1) {
        if (guard > 32) break;
        if (set.contains(c)) return true;
        cur = builtinParent(c);
    }
    return false;
}

/// Returns the type-id macro name for a built-in exception, or null.
pub fn builtinMacro(name: []const u8) ?[]const u8 {
    for (builtin_exc) |b| {
        if (std.mem.eql(u8, b.name, name)) return b.macro;
    }
    return null;
}

pub fn isBuiltinExc(name: []const u8) bool {
    return builtinMacro(name) != null;
}

/// True if a class name is a built-in exception or a user class that (through
/// its base chain) derives from a built-in exception.
pub fn isExceptionClass(self: *Codegen, name: []const u8) bool {
    if (isBuiltinExc(name)) return true;
    var cur: ?[]const u8 = name;
    var guard: usize = 0;
    while (cur) |cn| : (guard += 1) {
        if (guard > 64) return false;
        if (isBuiltinExc(cn)) return true;
        const cnode = self.m.classes.get(cn) orelse return false;
        cur = cnode.data.class_def.base;
    }
    return false;
}

/// Whether the exception class `name` (of the program or built in) is, or
/// derives from, the built-in `base` (`gaierror(OSError)`, `ConnectionError`
/// are OSErrors).
pub fn excDerives(self: *Codegen, name: []const u8, base: []const u8) bool {
    var cur: ?[]const u8 = name;
    var guard: usize = 0;
    while (cur) |cn| : (guard += 1) {
        if (guard > 64) return false;
        if (std.mem.eql(u8, cn, base)) return true;
        if (isBuiltinExc(cn)) {
            cur = builtinParent(cn);
            continue;
        }
        const cnode = self.m.classes.get(cn) orelse return false;
        cur = cnode.data.class_def.base;
    }
    return false;
}

/// The attributes OSError gives a class derived from it, read from its
/// `args` (`__ZyExcVal`'s, `stdlib` `excval_attrs`).
pub const oserror_attrs = [_][]const u8{ "errno", "strerror", "filename", "filename2" };

/// Resolve the runtime type-id expression (a Zig expression string) for an
/// exception class name. Built-ins use their macro; user classes use the id
/// registered in `exc_ids`.
/// What an `except` names that is no exception class known here (an alias,
/// a parameter holding one, `self._error`, `mod.Error`): the expression
/// whose value is matched against the caught exception when it runs.
pub fn handlerValue(self: *Codegen, name: []const u8) CodegenError!*Node {
    var it = std.mem.splitScalar(u8, name, '.');
    var node = try self.arena.create(Node);
    node.* = .{ .kind = .identifier, .line = 0, .col = 0, .data = .{ .identifier = .{ .name = it.first() } } };
    while (it.next()) |part| {
        const m = try self.arena.create(Node);
        m.* = .{ .kind = .member, .line = 0, .col = 0, .data = .{ .member = .{ .target = node, .name = part } } };
        node = m;
    }
    return node;
}

pub fn excIdExpr(self: *Codegen, name: []const u8) ?[]const u8 {
    if (builtinMacro(name)) |m| return m;
    if (self.exc_ids) |ids| {
        if (ids.get(name)) |id| {
            return std.fmt.allocPrint(self.arena, "{d}", .{id}) catch null;
        }
    }
    return null;
}

// ===================== can-raise analysis =====================

/// Compute the set of user functions and methods that can raise (transitively),
/// storing mangled names into `funcs`/`methods`. A definition can raise if its
/// body contains `raise`/`assert`, or calls another can-raise definition. We
/// iterate to a fixpoint over the monomorphized instances/methods.
/// A function that calls itself, where the program names RecursionError
/// (or RuntimeError) in an `except`: it checks the depth on entry (and so
/// can raise). (Not for a mere `except Exception`, which would cost every
/// recursive function its check.)
pub fn recursionChecked(self: *Codegen, base_name: []const u8, mangled: []const u8, body: []*Node) bool {
    const set = self.caught_exc orelse return false;
    if (!set.contains("RecursionError") and !set.contains("RuntimeError")) return false;
    const V = struct {
        name: []const u8,
        mangled: []const u8,
        found: bool = false,
        fn go(v: *@This(), n: *Node) void {
            if (v.found) return;
            if (n.kind == .call and n.data.call.callee.kind == .identifier and
                (std.mem.eql(u8, n.data.call.callee.data.identifier.name, v.mangled) or std.mem.eql(u8, ast.displayName(n.data.call.callee.data.identifier.name), v.name)))
            {
                v.found = true;
                return;
            }
            ast.forEachChild(n, v, go);
        }
    };
    var v = V{ .name = ast.displayName(base_name), .mangled = mangled };
    for (body) |st| v.go(st);
    return v.found;
}
/// A method that calls a method of its own object (`self.eval(...)` inside
/// `eval` or `call`: recursion through the object), where the program
/// names RecursionError: it checks the depth Python allows
/// (`sys.getrecursionlimit()`), and the RecursionError is catchable.
pub fn methodRecursionChecked(self: *Codegen, body: []*Node) bool {
    const set = self.caught_exc orelse return false;
    if (!set.contains("RecursionError") and !set.contains("RuntimeError")) return false;
    const V = struct {
        found: bool = false,
        fn go(v: *@This(), n: *Node) void {
            if (v.found) return;
            switch (n.kind) {
                .function_def, .lambda_expr, .class_def => return,
                else => {},
            }
            if (n.kind == .call and n.data.call.callee.kind == .member) {
                const t = n.data.call.callee.data.member.target;
                if (t.kind == .identifier and std.mem.eql(u8, t.data.identifier.name, "self")) {
                    v.found = true;
                    return;
                }
            }
            ast.forEachChild(n, v, go);
        }
    };
    var v = V{};
    for (body) |st| v.go(st);
    return v.found;
}

/// `ZY_TRACE_RAISERS`: print, for each function found able to raise, the
/// first statement of its body that can (what makes it return an error
/// union and keep a traceback frame).
pub var trace_raisers = false;

fn traceRaiser(self: *Codegen, name: []const u8, body: []const *Node, funcs: *std.StringHashMap(void), methods: *std.StringHashMap(void)) void {
    if (!trace_raisers) return;
    const D = struct {
        cg: *Codegen,
        funcs: *std.StringHashMap(void),
        methods: *std.StringHashMap(void),
        hit: ?*Node = null,
        fn child(d: *@This(), c: *Node) void {
            if (d.hit != null) return;
            if (nodeCanRaise(d.cg, c, d.funcs, d.methods) catch true) d.hit = c;
        }
    };
    for (body) |st| if (nodeCanRaise(self, st, funcs, methods) catch true) {
        // (Down to the smallest node that can.)
        var n = st;
        while (true) {
            var d = D{ .cg = self, .funcs = funcs, .methods = methods };
            ast.forEachChild(n, &d, D.child);
            n = d.hit orelse break;
        }
        std.debug.print("zy: {s} can raise: line {d} ({s} at {d}:{d})\n", .{ name, st.line, @tagName(n.kind), n.line, n.col });
        if (n.kind == .call) {
            const ce = n.data.call.callee;
            const tn: []const u8 = if (self.typeOf(ce)) |t| @tagName(t.kind) else "-";
            std.debug.print("zy:   callee {s} {s}, type {s}, target {s}\n", .{ @tagName(ce.kind), if (ce.kind == .identifier) ce.data.identifier.name else "", tn, n.target orelse "-" });
        }
        return;
    };
    std.debug.print("zy: {s} can raise\n", .{name});
}

pub fn computeRaisers(
    self: *Codegen,
    funcs: *std.StringHashMap(void),
    methods: *std.StringHashMap(void),
) CodegenError!void {
    for (self.m.instances.items) |inst| {
        if (!fns.isGeneratorFn(self, inst) and recursionChecked(self, inst.base_name, inst.mangled_name, inst.body)) try funcs.put(inst.mangled_name, {});
    }
    for (self.m.methods.items) |mi| {
        if (methodRecursionChecked(self, mi.body)) try methods.put(mi.mangled_name, {});
    }
    var changed = true;
    var iters: usize = 0;
    while (changed and iters < 100) : (iters += 1) {
        changed = false;
        defer self.analysis_exc_live = false;
        for (self.m.instances.items) |inst| {
            // Un generador: su cuerpo corre al recorrerlo, no al crearlo.
            if (fns.isGeneratorFn(self, inst)) {
                const gens = self.raise_gens orelse continue;
                if (gens.contains(inst.ret.gen_id)) continue;
                self.analysis_exc_live = true;
                if (try bodyCanRaise(self, inst.body, funcs, methods)) {
                    try gens.put(inst.ret.gen_id, {});
                    changed = true;
                }
                continue;
            }
            if (funcs.contains(inst.mangled_name)) continue;
            self.analysis_exc_live = isExcLive(self, inst.mangled_name);
            const saved_cp = self.cur_params;
            self.cur_params = inst.params;
            defer self.cur_params = saved_cp;
            const saved_cb = self.cur_body;
            self.cur_body = inst.body;
            defer self.cur_body = saved_cb;
            if (try bodyCanRaise(self, inst.body, funcs, methods)) {
                traceRaiser(self, inst.mangled_name, inst.body, funcs, methods);
                try funcs.put(inst.mangled_name, {});
                changed = true;
            }
        }
        for (self.m.methods.items) |mi| {
            if (methods.contains(mi.mangled_name)) continue;
            self.analysis_exc_live = isExcLive(self, mi.mangled_name);
            const saved_sc = self.cur_self_class;
            self.cur_self_class = mi.class_name;
            defer self.cur_self_class = saved_sc;
            const saved_cb = self.cur_body;
            self.cur_body = mi.body;
            defer self.cur_body = saved_cb;
            const saved_mp = self.cur_params;
            self.cur_params = mi.params;
            defer self.cur_params = saved_mp;
            if (try bodyCanRaise(self, mi.body, funcs, methods)) {
                traceRaiser(self, mi.mangled_name, mi.body, funcs, methods);
                try methods.put(mi.mangled_name, {});
                changed = true;
            }
        }
    }
}

/// Un generador al que el programa le hace `throw(...)` lanza: lo que no
/// recoja su cuerpo sale de `throw`. Se marca antes del análisis.
pub fn markThrownGens(self: *Codegen, program: *Node) CodegenError!void {
    const gens = self.raise_gens orelse return;
    const V = struct {
        cg: *Codegen,
        gens: *std.AutoHashMap(usize, void),
        fn visit(v: *@This(), n: *Node) void {
            if (n.kind == .call and n.data.call.callee.kind == .member and
                std.mem.eql(u8, n.data.call.callee.data.member.name, "throw"))
            {
                if (v.cg.typeOf(n.data.call.callee.data.member.target)) |t| if (t.kind == .generator)
                    v.gens.put(t.gen_id, {}) catch {};
            }
            ast.forEachChild(n, v, visit);
        }
    };
    var v = V{ .cg = self, .gens = gens };
    for (program.data.program.body) |st| V.visit(&v, st);
    for (self.m.instances.items) |inst| for (inst.body) |st| V.visit(&v, st);
    for (self.m.methods.items) |mi| for (mi.body) |st| V.visit(&v, st);
}

/// ¿Es `t` un generador cuyo cuerpo puede lanzar?
pub fn genRaises(self: *Codegen, t: ?*types.Type) bool {
    const ty = t orelse return false;
    if (ty.kind != .generator) return false;
    const gens = self.raise_gens orelse return false;
    return gens.contains(ty.gen_id);
}

/// A `finally` emitted as a `defer`: nothing can leave it as an error (a
/// `defer` returns none and jumps nowhere). The analysis made it one only
/// when no `except` can catch what it raises, so that ends the program
/// with the Python traceback, as in a lambda's body (`raise_fatal`).
fn emitDeferredFinally(self: *Codegen, fin: []*Node, scope: *Scope) CodegenError!void {
    const saved_fatal = self.raise_fatal;
    const saved_try = self.cur_try_label;
    const saved_flag = self.cur_try_flag;
    const saved_id = self.cur_try_id;
    self.raise_fatal = true;
    self.cur_try_label = null;
    self.cur_try_flag = null;
    self.cur_try_id = null;
    defer {
        self.raise_fatal = saved_fatal;
        self.cur_try_label = saved_try;
        self.cur_try_flag = saved_flag;
        self.cur_try_id = saved_id;
    }
    try stmts.emitBlock(self, fin, scope);
}

pub fn bodyCanRaise(
    self: *Codegen,
    body: []*Node,
    funcs: *std.StringHashMap(void),
    methods: *std.StringHashMap(void),
) CodegenError!bool {
    for (body) |n| {
        if (try nodeCanRaise(self, n, funcs, methods)) return true;
    }
    return false;
}

fn rangeStepMayBeZero(it: *Node) bool {
    if (it.kind != .call) return false;
    const c = it.data.call;
    if (c.callee.kind != .identifier or !std.mem.eql(u8, c.callee.data.identifier.name, "range")) return false;
    if (c.args.len != 3) return false;
    // (A constant, `-1` too: by its value.)
    const v = @import("stmt/range_loops.zig").constIntArg(c.args[2]) orelse return true;
    return v == 0;
}

/// Whether `e` is a `math` array made by an operation that can raise the
/// library's ValueError (its operands' shapes), when someone catches it.
fn arrayValueRaises(self: *Codegen, e: *Node) bool {
    const t = self.typeOf(e) orelse return false;
    return @import("../stdlib/arrays.zig").ndOf(t) != null and programCatches(self, "ValueError");
}

/// Whether storing into an item or a slice of a `math` array can raise: an
/// index out of place (IndexError), a value that does not fit (ValueError).
fn arrayStoreRaises(self: *Codegen, tn: *Node) bool {
    const target = switch (tn.kind) {
        .index => tn.data.index.target,
        .slice => tn.data.slice.target,
        else => return false,
    };
    const t = self.typeOf(target) orelse return false;
    if (@import("../stdlib/arrays.zig").ndOf(t) == null) return false;
    return programCatches(self, "ValueError") or programCatches(self, "IndexError");
}

/// Whether testing `cond` for truth runs a method that can raise: an
/// object's `__bool__`, or its `__len__` without one (codegen `emitTruthy`).
fn truthRaises(self: *Codegen, cond: *Node, methods: *std.StringHashMap(void)) bool {
    const t = self.typeOf(cond) orelse return false;
    // A `math` array of none or of more than one element: its ValueError
    // (`__zy_arr_truth_try`).
    if (@import("../stdlib/arrays.zig").ndOf(t) != null) return programCatches(self, "ValueError");
    if (t.kind != .instance or t.is_class_ref) return false;
    const dunder = if (self.m.classMethod(t.class_name, "__bool__") != null) "__bool__" else if (self.m.classMethod(t.class_name, "__len__") != null) "__len__" else return false;
    // What it returns is checked (expr.zig `emitTruthy`): a `__bool__` that
    // gives no bool, a negative length.
    if (std.mem.eql(u8, dunder, "__len__")) {
        if (programCatches(self, "ValueError|TypeError")) return true;
    } else if (programCatches(self, "TypeError")) for (self.m.methods.items) |mi| {
        if (std.mem.eql(u8, mi.method_name, "__bool__") and std.mem.eql(u8, mi.class_name, t.class_name) and mi.ret.kind != .bool) return true;
    };
    const pre = std.fmt.allocPrint(self.arena, "{s}_{s}", .{ t.class_name, dunder }) catch return false;
    var it = methods.keyIterator();
    while (it.next()) |k| if (std.mem.startsWith(u8, k.*, pre)) return true;
    return false;
}

/// `x in c` (`not in`) where `c`'s keys or items are objects whose class's
/// `__eq__` or `__hash__` may raise (`methods`: those that do; null: as the
/// analysis left them, `methodRaises`).
pub fn inBridgeRaises(self: *Codegen, n: *Node, methods: ?*std.StringHashMap(void)) CodegenError!bool {
    if (n.kind != .binary_op) return false;
    const b = n.data.binary_op;
    if (b.op != .in and b.op != .not_in) return false;
    const ct = self.typeOf(b.right) orelse return false;
    const et: ?*types.Type = switch (ct.kind) {
        .dict => ct.key,
        .set, .list => ct.elem,
        else => null,
    };
    const kt = et orelse return false;
    if (kt.kind != .instance or kt.is_class_ref) return false;
    for ([_][]const u8{ "__eq__", "__hash__" }) |d| {
        if (self.m.classMethod(kt.class_name, d) == null) continue;
        const nm = try std.fmt.allocPrint(self.arena, "{s}_{s}", .{ kt.class_name, d });
        if (if (methods) |ms| ms.contains(nm) else methodRaises(self, nm)) return true;
    }
    return false;
}

/// A call of a built-in that runs special methods of the objects it is
/// given (`sorted`, `min`, `str`, `print`, `xs.sort()`...) where one of
/// those, of the class of the objects or of the items given, may raise
/// (`methods`: those that do; null: `methodRaises`).
pub fn bridgeCallRaises(self: *Codegen, n: *Node, methods: ?*std.StringHashMap(void)) CodegenError!bool {
    if (n.kind != .call) return false;
    const c = n.data.call;
    const builtin = switch (c.callee.kind) {
        .identifier => blk: {
            const nm = c.callee.data.identifier.name;
            if (self.m.funcs.contains(nm) or self.m.classes.contains(nm)) return false;
            for ([_][]const u8{ "sorted", "min", "max", "str", "repr", "print", "sum", "list", "tuple", "set", "frozenset", "dict", "format", "ascii" }) |b| {
                if (std.mem.eql(u8, nm, b)) break :blk true;
            }
            break :blk false;
        },
        .member => blk: {
            const t = self.typeOf(c.callee.data.member.target) orelse break :blk false;
            if (t.kind != .list) break :blk false;
            for ([_][]const u8{ "sort", "index", "count", "remove" }) |b| {
                if (std.mem.eql(u8, c.callee.data.member.name, b)) break :blk true;
            }
            break :blk false;
        },
        else => false,
    };
    if (!builtin) return false;
    var tys = std.ArrayList(*types.Type).empty;
    if (c.callee.kind == .member) if (self.typeOf(c.callee.data.member.target)) |t| try tys.append(self.arena, t);
    for (c.args) |a| if (self.typeOf(a)) |t| try tys.append(self.arena, t);
    for (tys.items) |t0| {
        var t = t0;
        if (t.kind == .optional) t = t.elem orelse continue;
        const it: ?*types.Type = switch (t.kind) {
            .instance => t,
            .list, .set => t.elem,
            .dict => t.key,
            else => null,
        };
        const kt = it orelse continue;
        if (kt.kind != .instance or kt.is_class_ref or !self.m.classes.contains(kt.class_name)) continue;
        for ([_][]const u8{ "__lt__", "__gt__", "__le__", "__ge__", "__eq__", "__repr__", "__str__", "__format__", "__add__", "__radd__", "__iter__", "__next__", "__hash__" }) |d| {
            if (self.m.classMethod(kt.class_name, d) == null) continue;
            const nm = try std.fmt.allocPrint(self.arena, "{s}_{s}", .{ kt.class_name, d });
            if (if (methods) |ms| ms.contains(nm) else methodRaises(self, nm)) return true;
        }
    }
    return false;
}

/// Whether a key (or a set's item) of type `t` is an object whose class's
/// `__hash__` may raise (`methods`: those that do).
fn keyHashRaises(self: *Codegen, t: ?*types.Type, methods: *std.StringHashMap(void)) CodegenError!bool {
    const kt = t orelse return false;
    if (kt.kind != .instance or kt.is_class_ref) return false;
    if (self.m.classMethod(kt.class_name, "__hash__") == null) return false;
    return methods.contains(try std.fmt.allocPrint(self.arena, "{s}___hash__", .{kt.class_name}));
}

pub fn nodeCanRaise(
    self: *Codegen,
    n: *Node,
    funcs: *std.StringHashMap(void),
    methods: *std.StringHashMap(void),
) CodegenError!bool {
    switch (n.kind) {
        .raise_stmt, .assert_stmt => return true,
        .try_stmt => {
            const t = n.data.try_stmt;
            // A `try` re-raises if:
            //  - any handler / else / finally body can raise, or
            //  - the protected body can raise AND no handler is a catch-all
            //    (bare `except:` / `except Exception`/`except BaseException`),
            //    so an unmatched exception re-propagates.
            for (t.handlers) |h| {
                if (try bodyCanRaise(self, h.body, funcs, methods)) return true;
            }
            if (t.orelse_body) |ob| if (try bodyCanRaise(self, ob, funcs, methods)) return true;
            if (t.finally_body) |fb| if (try bodyCanRaise(self, fb, funcs, methods)) return true;

            var has_catch_all = false;
            for (t.handlers) |h| {
                if (h.types.len == 0) {
                    has_catch_all = true;
                    break;
                }
                for (h.types) |tn| {
                    if (std.mem.eql(u8, tn, "Exception") or std.mem.eql(u8, tn, "BaseException")) {
                        has_catch_all = true;
                        break;
                    }
                }
            }
            if (!has_catch_all and (try bodyCanRaise(self, t.body, funcs, methods))) return true;
            return false;
        },
        .call, .index, .member, .slice, .list, .tuple, .set, .dict, .fstring,
        .list_comp, .set_comp, .dict_comp, .if_expr, .walrus_expr, .star_expr,
        .chained_cmp, .yield_expr,
        => return exprCanRaise(self, n, funcs, methods),
        // (Unpacking a generator takes its items there: the ValueError of
        // a length that does not match, or what its body raises.)
        // So does one whose length is known only when it runs (a list, a
        // str, a dict...): a tuple of a fixed length that fits cannot.
        .tuple_unpack => return (if (self.typeOf(n.data.tuple_unpack.value)) |vt| switch (vt.kind) {
            .generator, .list, .string, .dict, .set, .range => true,
            // A tuple of another length, or None: the ValueError /
            // TypeError the unpacking raises (unpack_and_del.zig).
            .tuple => n.data.tuple_unpack.star_index == null and vt.elem == null and vt.tuple_elems.len != n.data.tuple_unpack.targets.len,
            .none, .void => true,
            // A value of no fixed type (or None too): any length, or no
            // items (`__zy_dyn_unpack`).
            .dynamic, .unknown, .optional => true,
            else => false,
        } else true) or
            try exprCanRaise(self, n.data.tuple_unpack.value, funcs, methods),
        .del_stmt => {
            // `del obj[k]` through a `__delitem__` that can raise.
            const tn = n.data.del_stmt.target;
            if (optionalSubscriptRaises(self, tn)) return true;
            if (tn.kind == .index) if (self.typeOf(tn.data.index.target)) |tt0| {
                const tt = writeTarget(tt0);
                if (tt.kind == .instance and !tt.is_class_ref) {
                    const pre = try std.fmt.allocPrint(self.arena, "{s}___delitem__", .{tt.class_name});
                    var it = methods.keyIterator();
                    while (it.next()) |k| if (std.mem.startsWith(u8, k.*, pre)) return true;
                }
            };
            // `del obj.p` through a property deleter that can raise.
            if (tn.kind == .member) if (self.typeOf(tn.data.member.target)) |tt| {
                if (tt.kind == .instance and !tt.is_class_ref) {
                    const dn = try std.fmt.allocPrint(self.arena, "{s}_{s}_deleter", .{ tt.class_name, tn.data.member.name });
                    if (methods.contains(dn)) return true;
                    // Through the class's own `__delattr__`.
                    if (self.classDefinesDunder(tt.class_name, "__delattr__")) {
                        const da = try std.fmt.allocPrint(self.arena, "{s}___delattr__", .{tt.class_name});
                        if (methods.contains(da)) return true;
                    }
                }
            };
            // `del obj.attr` on a class whose `attr` may have a dynamically
            // installed descriptor (`property.__delete__`) or `del C.attr`:
            if (tn.kind == .member) if (self.typeOf(tn.data.member.target)) |tt| {
                if (tt.kind == .instance and self.m.classes.contains(tt.class_name) and
                    (tt.is_class_ref or self.m.isDataDescrMutated(tt.class_name, tn.data.member.name))) return true;
            };
            // `del obj.attr` of an attribute already gone: AttributeError,
            // where the program catches it (`__zy_field_del`).
            if (tn.kind == .member and programCatches(self, "AttributeError")) return true;
            return exprCanRaise(self, tn, funcs, methods);
        },
        .assign => {
            const a = n.data.assign;
            // `y: u8 = x + 10`: a Python int stored in a machine integer that
            // it may not fit (OverflowError).
            if (a.type_annot != null and programCatches(self, "OverflowError")) if (self.typeOf(a.value)) |vt| {
                if (vt.kind == .int and vt.int.boxed) if (types.parseAnnotation(self.store, a.type_annot.?) catch null) |at| {
                    if (at.kind == .int and !at.int.boxed and !machineFits(self, a.value, at)) return true;
                };
            };
            // `z: u3 = 9`: a literal the machine integer cannot hold is the
            // same OverflowError, raised when the store runs.
            if (a.type_annot != null and programCatches(self, "OverflowError") and a.value.kind == .int_literal) {
                if (types.parseAnnotation(self.store, a.type_annot.?) catch null) |at| {
                    if (at.kind == .int and !at.int.boxed and !intLiteralFits(a.value, at)) return true;
                }
            }
            // `xs[a::k] = v`: tamaños distintos son un ValueError.
            if (a.target_node) |tn| if (tn.kind == .slice and tn.data.slice.step != null and self.analysis_exc_live and
                programCatches(self, "ValueError")) return true;
            // `obj.p = v` through a property setter that can raise (or a
            // dynamically installed data descriptor on `C.p`).
            if (a.target_node) |tn| if (tn.kind == .member) if (self.typeOf(tn.data.member.target)) |tt| {
                if (tt.kind == .instance and !tt.is_class_ref) {
                    if (self.m.classes.contains(tt.class_name) and self.m.isDataDescrMutated(tt.class_name, tn.data.member.name)) return true;
                    if (self.m.hasSetter(tt.class_name, tn.data.member.name)) if (tn.target) |sn| if (methods.contains(sn)) return true;
                    // An object of a hierarchy: the setter of any class of it
                    // that has one (`assign.polyPropertyStore`).
                    if (tt.is_polymorphic) for (self.m.polySubclasses(tt.class_name)) |sub| if (self.m.hasSetter(sub, tn.data.member.name)) {
                        for (self.m.methods.items) |mi| if (mi.is_setter and std.mem.eql(u8, mi.class_name, sub) and
                            std.mem.eql(u8, mi.method_name, tn.data.member.name) and methods.contains(mi.mangled_name)) return true;
                    };
                    // A property with no setter: AttributeError.
                    if (self.m.isProperty(tt.class_name, tn.data.member.name) and !self.m.hasSetter(tt.class_name, tn.data.member.name) and
                        programCatches(self, "AttributeError")) return true;
                    // Through the class's own `__setattr__`.
                    if (!a.raw_attr and self.classDefinesDunder(tt.class_name, "__setattr__")) {
                        const sa = try std.fmt.allocPrint(self.arena, "{s}___setattr__", .{tt.class_name});
                        if (methods.contains(sa)) return true;
                    }
                }
                // On a dynamic value: its class's `__setattr__`, when it runs;
                // a property's setter of that name (`__zy_setprop_try`).
                if (tt.kind == .dynamic and try dynSetattrRaises(self, methods)) return true;
                if (tt.kind == .dynamic) for (self.m.methods.items) |mi| {
                    if (mi.is_setter and mi.params.len == 2 and mi.params[1].ty.kind == .dynamic and
                        std.mem.eql(u8, mi.method_name, tn.data.member.name) and methods.contains(mi.mangled_name)) return true;
                };
            };
            if (a.target_node) |tn| if (optionalSubscriptRaises(self, tn)) return true;
            if (a.target_node) |tn| if (arrayStoreRaises(self, tn)) return true;
            // `d[k] = v` with `k` an object whose class's `__hash__` raises.
            if (a.target_node) |tn| if (tn.kind == .index) if (self.typeOf(tn.data.index.target)) |dt| {
                if (dt.kind == .dict and try keyHashRaises(self, dt.key, methods)) return true;
            };
            // `obj[k] = v` through a `__setitem__` that can raise.
            if (a.target_node) |tn| if (tn.kind == .index) if (self.typeOf(tn.data.index.target)) |tt0| {
                const tt = writeTarget(tt0);
                if (tt.kind == .instance and !tt.is_class_ref) {
                    const pre = try std.fmt.allocPrint(self.arena, "{s}___setitem__", .{tt.class_name});
                    var it = methods.keyIterator();
                    while (it.next()) |k| if (std.mem.startsWith(u8, k.*, pre)) return true;
                }
            };
            if (a.target_node) |tn| if (try exprCanRaise(self, tn, funcs, methods)) return true;
            for (a.extra_targets) |t| if (try exprCanRaise(self, t, funcs, methods)) return true;
            return exprCanRaise(self, a.value, funcs, methods);
        },
        .aug_assign => {
            const aa = n.data.aug_assign;
            if (aa.target_node) |tn| {
                if (optionalSubscriptRaises(self, tn)) return true;
                // (`a op= v` of `math` arrays: `v` that does not broadcast into
                // `a`, or an item or a slice out of place.)
                if (arrayStoreRaises(self, tn)) return true;
                if (tn.kind == .member) if (self.typeOf(tn.data.member.target)) |tt0| {
                    const tt = if (tt0.kind == .optional and tt0.elem != null) tt0.elem.? else tt0;
                    if (tt.kind == .instance and !tt.is_class_ref and self.m.classes.contains(tt.class_name) and
                        self.m.isDataDescrMutated(tt.class_name, tn.data.member.name)) return true;
                    if (tt.kind == .instance and tt.is_class_ref and self.m.classes.contains(tt.class_name) and
                        (self.classAttrAtRuntime(tn.data.member.target, tn.data.member.name) or
                            self.m.isClassAttrMutated(tt.class_name, tn.data.member.name)))
                    {
                        if (self.caught_exc) |set| if (set.count() > 0) return true;
                    }
                };
            }
            if (arrayValueRaises(self, aa.value)) return true;
            if (self.catches_zde and (aa.op == .div or aa.op == .floordiv or aa.op == .mod) and
                expr.divisorMayBeZero(aa.value)) return true;
            if (self.analysis_exc_live and (aa.op == .bit_lshift or aa.op == .bit_rshift) and
                programCatches(self, "ValueError|OverflowError") and shiftMayRaise(aa.value)) return true;
            return nodeCanRaise(self, aa.value, funcs, methods);
        },
        .expr_stmt => {
            // An import that runs a module's code (codegen/mod/program.zig
            // `emitModuleInits`): what that code raises comes out of it.
            if (@import("mod/program.zig").blockMarker(n, "\x00import:") orelse
                @import("mod/program.zig").blockMarker(n, "\x00import_active:")) |prefix|
            {
                const b = self.module_blocks.get(prefix) orelse return false;
                if (b.raises) |r| return r;
                b.raises = false; // (an import cycle: what the rest gives)
                const r = try bodyCanRaise(self, b.stmts.items, funcs, methods);
                // Only a yes is final: the analysis grows to its fixed point.
                b.raises = if (r) true else null;
                return r;
            }
            return nodeCanRaise(self, n.data.expr_stmt.expr, funcs, methods);
        },
        .return_stmt => {
            if (n.data.return_stmt.value) |v| return nodeCanRaise(self, v, funcs, methods);
            return false;
        },
        .if_stmt => {
            if (try nodeCanRaise(self, n.data.if_stmt.cond, funcs, methods)) return true;
            if (truthRaises(self, n.data.if_stmt.cond, methods)) return true;
            if (n.data.if_stmt.cond.decided != false) if (try bodyCanRaise(self, n.data.if_stmt.then_body, funcs, methods)) return true;
            if (n.data.if_stmt.else_body) |eb| if (n.data.if_stmt.cond.decided != true) return bodyCanRaise(self, eb, funcs, methods);
            return false;
        },
        .while_stmt => {
            if (try nodeCanRaise(self, n.data.while_stmt.cond, funcs, methods)) return true;
            if (truthRaises(self, n.data.while_stmt.cond, methods)) return true;
            if (try bodyCanRaise(self, n.data.while_stmt.body, funcs, methods)) return true;
            if (n.data.while_stmt.orelse_body) |ob| return bodyCanRaise(self, ob, funcs, methods);
            return false;
        },
        .for_stmt => {
            if (try nodeCanRaise(self, n.data.for_stmt.iter, funcs, methods)) return true;
            // Recorrer un generador cuyo cuerpo lanza.
            if (genRaises(self, self.typeOf(n.data.for_stmt.iter))) return true;
            // `range(a, b, s)` con un paso que puede ser cero: ValueError
            // (solo cuenta si el programa lo captura en algún sitio).
            if (rangeStepMayBeZero(n.data.for_stmt.iter) and programCatches(self, "ValueError")) return true;
            // Iterator protocol: `for x in obj` where `obj` is an instance with
            // `__iter__`/`__next__`. The generated loop re-propagates any
            // non-StopIteration exception raised by `__next__` (and by
            // `__iter__`), so this `for` raises if either dunder can raise.
            if (forIterProtocolRaises(self, n, methods)) return true;
            if (try bodyCanRaise(self, n.data.for_stmt.body, funcs, methods)) return true;
            if (n.data.for_stmt.orelse_body) |ob| return bodyCanRaise(self, ob, funcs, methods);
            return false;
        },
        .match_stmt => {
            if (try nodeCanRaise(self, n.data.match_stmt.subject, funcs, methods)) return true;
            for (n.data.match_stmt.cases) |c| {
                if (try bodyCanRaise(self, c.body, funcs, methods)) return true;
            }
            return false;
        },
        .with_stmt => {
            // El gestor se evalúa antes del cuerpo: `with open(p) as f` lanza
            // si `open` lanza.
            for (n.data.with_stmt.items) |it| if (try managerCanRaise(self, it.expr, funcs, methods)) return true;
            return bodyCanRaise(self, n.data.with_stmt.body, funcs, methods);
        },
        .binary_op => {
            if (try inBridgeRaises(self, n, methods)) return true;
            // `k in d` / `k in s`: an unhashable key raises TypeError, or an
            // object key whose `__hash__` raises.
            if (n.data.binary_op.op == .in or n.data.binary_op.op == .not_in) if (self.typeOf(n.data.binary_op.right)) |ct| {
                if (ct.kind == .dict or ct.kind == .set) {
                    if (self.analysis_exc_live and programCatches(self, "TypeError") and
                        @import("collections.zig").mayBeUnhashable(self, self.typeOf(n.data.binary_op.left))) return true;
                    if (try keyHashRaises(self, self.typeOf(n.data.binary_op.left), methods)) return true;
                }
            };
            // Arithmetic of `math` arrays: operands that do not broadcast
            // together (`__zy_arr_map_try`).
            if (arrayValueRaises(self, n)) return true;
            // An operator method that raises (`__add__`).
            if (targetCanRaise(self, n, &.{ n.data.binary_op.left, n.data.binary_op.right }, methods)) return true;
            // Python's whole protocol (`Node.dyn_proto`): any method of
            // either operand may run, and none taking it is a TypeError.
            if (n.dyn_proto) return true;
            // `a and b`, `a or b`: the truth of an object (its `__bool__`).
            if ((n.data.binary_op.op == .logic_and or n.data.binary_op.op == .logic_or) and
                (truthRaises(self, n.data.binary_op.left, methods) or truthRaises(self, n.data.binary_op.right, methods))) return true;
            // `<`... of two values of calls that give nothing: None with
            // None, a TypeError (codegen `emitBinary`).
            const bo = n.data.binary_op.op;
            if (bo == .lt or bo == .gt or bo == .le or bo == .ge) if (self.typeOf(n.data.binary_op.left)) |lt| if (self.typeOf(n.data.binary_op.right)) |rt| {
                if (lt.kind == .void and rt.kind == .void and programCatches(self, "TypeError")) return true;
                // Of a value of no fixed type: Python's rich comparison,
                // the TypeError when neither side orders (`ZyAny.richcmp`).
                if ((lt.kind == .dynamic or rt.kind == .dynamic) and programCatches(self, "TypeError")) return true;
            };
            // Operators of two dicts (`c1 + c2`, `c1 <= c2`): a Counter's,
            // or the TypeError.
            if (self.analysis_exc_live and programCatches(self, "TypeError")) switch (bo) {
                .add, .sub, .bit_and, .lt, .gt, .le, .ge => if (self.typeOf(n.data.binary_op.left)) |lt| if (self.typeOf(n.data.binary_op.right)) |rt| {
                    if (lt.kind == .dict and rt.kind == .dict) return true;
                },
                else => {},
            };
            // `fmt % args`: arguments that do not fit the format (unless it
            // is a plain f-string, `expr.pctAsFString`).
            if (bo == .mod and self.analysis_exc_live and programCatches(self, expr.pct_excs)) if (self.typeOf(n.data.binary_op.left)) |lt| if (lt.kind == .string) {
                if ((expr.pctAsFString(self, n.data.binary_op) catch null) == null) return true;
            };
            // Arithmetic on values of no fixed type: TypeError or
            // ZeroDivisionError, when someone catches them.
            if (n.kind == .binary_op) switch (n.data.binary_op.op) {
                .add, .sub, .mul, .div, .floordiv, .mod, .pow => if (programCatches(self, "TypeError") or programCatches(self, "ZeroDivisionError")) {
                    if (self.typeOf(n)) |t| if (t.kind == .dynamic) return true;
                    // Operands whose types do not combine in this
                    // specialization (a parameter's type is its own).
                    const lt = operandType(self, n.data.binary_op.left);
                    const rt = operandType(self, n.data.binary_op.right);
                    if (lt != null and rt != null) {
                        const l = lt.?;
                        const r = rt.?;
                        const plain = l.kind != .instance and r.kind != .instance and l.kind != .unknown and r.kind != .unknown;
                        if (plain and (l.kind == .dynamic or r.kind == .dynamic)) return true;
                        if (plain and !opCombines(n.data.binary_op.op, l, r)) return true;
                    }
                },
                else => {},
            };
            const b = n.data.binary_op;
            // A division by a possibly-zero divisor raises ZeroDivisionError,
            // which only needs propagating when something can catch it.
            if (self.catches_zde and (b.op == .div or b.op == .floordiv or b.op == .mod) and
                expr.divisorMayBeZero(b.right)) return true;
            // Bit shifts raise ValueError for negative counts (and OverflowError
            // for huge positive left shifts).
            if (self.analysis_exc_live and (b.op == .bit_lshift or b.op == .bit_rshift) and
                programCatches(self, "ValueError|OverflowError") and shiftMayRaise(b.right)) return true;
            // `**` con floats: ZeroDivisionError u OverflowError.
            if (self.catches_pow and b.op == .pow and expr.isFloatPow(self, b)) return true;
            return (try nodeCanRaise(self, b.left, funcs, methods)) or
                (try nodeCanRaise(self, b.right, funcs, methods));
        },
        .unary_op => {
            if (targetCanRaise(self, n, &.{n.data.unary_op.operand}, methods)) return true;
            // `+d` of a dict that is no Counter.
            if (n.data.unary_op.op != .not and n.data.unary_op.op != .bit_not and self.analysis_exc_live and programCatches(self, "TypeError")) if (self.typeOf(n.data.unary_op.operand)) |t| if (t.kind == .dict) return true;
            if (n.data.unary_op.op == .not and truthRaises(self, n.data.unary_op.operand, methods)) return true;
            return nodeCanRaise(self, n.data.unary_op.operand, funcs, methods);
        },
        else => return false,
    }
}

/// True when a bit-shift count may raise ValueError (negative) or OverflowError.
fn shiftMayRaise(right: *Node) bool {
    if (right.kind == .int_literal and right.data.int_literal.value >= 0 and right.data.int_literal.value <= 63) return false;
    return true;
}

/// ¿Puede esta **expresión** lanzar?
///
/// Un `raise` no vive solo en una llamada suelta: puede estar dentro de un
/// índice, de una f-string, de una comprehension o del valor de un
/// desempaquetado. Si esta pregunta se responde de menos, el `try` que lo rodea
/// se considera incapaz de lanzar y **se descarta el manejador entero**, que es
/// una divergencia silenciosa. Por eso lo que no se sabe leer se supone que
/// lanza: emitir la maquinaria de más solo cuesta un poco de código.
fn exprCanRaise(
    self: *Codegen,
    n: *Node,
    funcs: *std.StringHashMap(void),
    methods: *std.StringHashMap(void),
) CodegenError!bool {
    switch (n.kind) {
        .int_literal, .float_literal, .string_literal, .bool_literal,
        .none_literal, .ellipsis_literal, .identifier, .lambda_expr,
        => return false,
        .call => {
            if (try callCanRaise(self, n, funcs, methods)) return true;
            // (A built-in running special methods that may raise.)
            if (try bridgeCallRaises(self, n, methods)) return true;
            const c = n.data.call;
            // Calls on dynamically mutated methods/descriptors/super/__call__:
            // may raise AttributeError (deleted), TypeError, or any exception
            // from a patched callable.
            if (self.analysis_exc_live) {
                if (c.callee.kind == .member) {
                    if (self.typeOf(c.callee.data.member.target)) |rt0| {
                        const rt = if (rt0.kind == .optional and rt0.elem != null) rt0.elem.? else rt0;
                        if (rt.kind == .instance and self.m.classes.contains(rt.class_name) and
                            self.m.isMethodMutated(rt.class_name, c.callee.data.member.name, rt.is_class_ref, rt.is_polymorphic)) return true;
                    }
                    if (Codegen.isSuperCallNode(c.callee.data.member.target) and self.m.mutated_class_attrs.count() > 0) return true;
                }
                if (self.typeOf(c.callee)) |ct| {
                    if (ct.kind == .instance and !ct.is_class_ref and self.m.classes.contains(ct.class_name) and
                        self.m.isClassAttrMutated(ct.class_name, "__call__")) return true;
                }
            }
            // A call bound when it runs (codegen `beginBind`): the arguments
            // that do not fit are a TypeError.
            if (callBoundWhenRuns(self, n) and programCatches(self, "TypeError")) return true;
            // `len(x)` of a dynamic value, or of an object whose class has no
            // `__len__`: its object's `__len__` may raise anything, or there
            // is none (`ZyAny.lenTry`, the TypeError).
            if (c.callee.kind == .identifier and std.mem.eql(u8, c.callee.data.identifier.name, "len") and c.args.len == 1) if (self.typeOf(c.args[0])) |at| {
                const by_value = at.kind == .dynamic or (at.kind == .instance and !at.is_class_ref and self.m.classes.contains(at.class_name) and (self.m.classMethod(at.class_name, "__len__") == null or self.m.isClassAttrMutated(at.class_name, "__len__"))) or
                    // (A generator, a number, None...: no length, TypeError.)
                    switch (at.kind) {
                        .list, .dict, .set, .bytes, .bytearray, .range, .dictview, .tuple, .string, .dynamic, .instance, .unknown => false,
                        else => true,
                    };
                if (by_value) if (self.caught_exc) |set| if (set.count() > 0) return true;
            };
            // `super().__init_subclass__(**kw)` with keywords: `object`'s
            // takes none, a TypeError (call.zig).
            if (c.callee.kind == .member and std.mem.eql(u8, c.callee.data.member.name, "__init_subclass__") and
                (c.kwargs.len > 0 or c.star_kwargs != null) and programCatches(self, "TypeError")) return true;
            // `object.__new__(cls)` with `cls` held as a value: TypeError
            // when it is no class (call/builtin_calls.zig).
            if (c.callee.kind == .identifier and std.mem.eql(u8, c.callee.data.identifier.name, "__zy_rawnew") and c.args.len == 1 and
                programCatches(self, "TypeError")) if (self.typeOf(c.args[0])) |at| if (!(at.kind == .instance and at.is_class_ref)) return true;
            // The content of an optional (`__zy_unwrap`): None is Python's
            // TypeError or AttributeError, raised where it is caught.
            if (c.callee.kind == .identifier and (std.mem.eql(u8, c.callee.data.identifier.name, "__zy_unwrap") or std.mem.eql(u8, c.callee.data.identifier.name, "__zy_unwrap_attr"))) {
                if (programCatches(self, "TypeError") or programCatches(self, "AttributeError")) return true;
            }
            // A call through a function value (`a.type(text)`): it raises if
            // any function the program uses as a value can.
            const via_value = if (self.typeOf(c.callee)) |ct|
                ct.kind == .func and ct.ret == null
            else
                // A local holding a function (`pop = heapq.heappop`): its
                // node carries no type of its own. (Not a builtin function
                // or an intrinsic of the compiler, `wrap`, that nothing
                // rebinds.)
                c.callee.kind == .identifier and !self.m.funcs.contains(c.callee.data.identifier.name) and
                    !self.m.classes.contains(c.callee.data.identifier.name) and !isSpecializationName(self, c.callee.data.identifier.name) and
                    !isIntrinsicName(self, c.callee.data.identifier.name);
            if (via_value) {
                // `f(*xs)`: the wrong number of items is a TypeError.
                if (c.star_args != null and programCatches(self, "TypeError")) return true;
                for (self.m.fn_values.items) |fname| {
                    for (self.m.instances.items) |inst| {
                        if (std.mem.eql(u8, inst.base_name, fname) and funcs.contains(inst.mangled_name)) return true;
                    }
                }
            }
            // A call of a value of no fixed type (`a.type(text)` holding
            // `int`, a class, a function...): whatever it calls may raise
            // anything (`__zy_dyn_call_try`).
            if (self.typeOf(c.callee)) |ct| if (ct.kind == .dynamic or (ct.kind == .optional and ct.elem != null and ct.elem.?.kind == .dynamic)) {
                if (self.caught_exc) |set| if (set.count() > 0) return true;
            };
            if (self.analysis_exc_live) if (builtinCallExc(self, c)) |e| if (programCatches(self, e)) return true;
            // `setattr(o, ...)` with `o` dynamic: its class's `__setattr__`;
            // on an object or a dynamic value, a property's setter.
            if (c.callee.kind == .identifier and std.mem.eql(u8, c.callee.data.identifier.name, "setattr") and c.args.len == 3) if (self.typeOf(c.args[0])) |at| {
                if (at.kind == .dynamic and try dynSetattrRaises(self, methods)) return true;
            };
            // (`object.__setattr__` too: past `__setattr__`, not past them.)
            if (c.callee.kind == .identifier and c.args.len == 3 and (std.mem.eql(u8, c.callee.data.identifier.name, "setattr") or
                std.mem.eql(u8, c.callee.data.identifier.name, "__zy_rawsetattr"))) if (self.typeOf(c.args[0])) |at|
            {
                if (propSetterRaises(self, at, methods)) return true;
            };
            // `list(g)`, `next(g)`, `sum(g)`...: recorren un generador que lanza.
            for (c.args) |a| if (genRaises(self, self.typeOf(a))) return true;
            if (c.callee.kind == .member) if (genRaises(self, self.typeOf(c.callee.data.member.target))) return true;
            // `x.m(...)` with `x` of no fixed type: it raises if a method of
            // that name in any class of the program can.
            if (c.callee.kind == .member) if (self.typeOf(c.callee.data.member.target)) |rt| if (rt.kind == .dynamic or
                (rt.kind == .optional and rt.elem != null and rt.elem.?.kind == .dynamic))
            {
                for (self.m.methods.items) |mi| {
                    if (std.mem.eql(u8, mi.method_name, c.callee.data.member.name) and methods.contains(mi.mangled_name)) return true;
                }
            };
            if (try exprCanRaise(self, c.callee, funcs, methods)) return true;
            for (c.args) |a| if (try exprCanRaise(self, a, funcs, methods)) return true;
            for (c.kwargs) |kw| if (try exprCanRaise(self, kw.value, funcs, methods)) return true;
            if (c.star_args) |sa| if (try exprCanRaise(self, sa, funcs, methods)) return true;
            if (c.star_kwargs) |sk| if (try exprCanRaise(self, sk, funcs, methods)) return true;
            return false;
        },
        .binary_op, .unary_op => {
            if (try inBridgeRaises(self, n, methods)) return true;
            return nodeCanRaise(self, n, funcs, methods);
        },
        .index => {
            const ix = n.data.index;
            // `obj[k]` through a `__getitem__` that can raise.
            if (targetCanRaise(self, n, &.{ix.target}, methods)) return true;
            // `x[k]` con `x` dinámico: IndexError, KeyError o lo que lance.
            if (self.typeOf(ix.target)) |t| if (t.kind == .dynamic) if (self.caught_exc) |set| if (set.count() > 0) return true;
            // A subscript through an optional: TypeError on None.
            if (optionalSubscriptRaises(self, n)) return true;
            if (self.analysis_exc_live) if (indexExc(self, ix.target)) |e| if (programCatches(self, e)) return true;
            // `d[k]` / `d[k] = v` / `del d[k]`: an unhashable key raises TypeError,
            // or an object key whose `__hash__` raises.
            if (self.typeOf(ix.target)) |dt| if (dt.kind == .dict) {
                if (self.analysis_exc_live and programCatches(self, "TypeError") and
                    @import("collections.zig").mayBeUnhashable(self, self.typeOf(ix.index))) return true;
                if (try keyHashRaises(self, self.typeOf(ix.index), methods)) return true;
            };
            // What a defaultdict's factory raises for a missing key.
            if (self.analysis_exc_live and dictIndexFactoryRaises(self, ix.target, funcs)) return true;
            return (try exprCanRaise(self, ix.target, funcs, methods)) or
                (try exprCanRaise(self, ix.index, funcs, methods));
        },
        .slice => {
            // A list's: a deque's TypeError, a zero step's ValueError.
            if (self.analysis_exc_live) if (listSliceExc(self, n)) |e| if (programCatches(self, e)) return true;
            const s = n.data.slice;
            // (Of anything but these built-in sequences, it is not known
            // here what runs: it may raise.)
            const tk = if (self.typeOf(s.target)) |t| t.kind else .unknown;
            switch (tk) {
                .list, .tuple, .string, .bytes, .bytearray, .range, .dynamic => {},
                else => return true,
            }
            if (try exprCanRaise(self, s.target, funcs, methods)) return true;
            for ([_]?*Node{ s.lower, s.upper, s.step }) |b| if (b) |x| if (try exprCanRaise(self, x, funcs, methods)) return true;
            return false;
        },
        .member => {
            if (n.data.member.target.kind == .none_literal and programCatches(self, "AttributeError")) return true;
            // `obj.prop` through a @property getter that can raise (its own
            // or, on an object of a subclass, the override's).
            // (On a dynamic value: any class's property of that name.)
            if (self.typeOf(n.data.member.target)) |t| if ((t.kind == .instance and !t.is_class_ref) or t.kind == .dynamic) {
                for (self.m.class_order.items) |cn| {
                    if (t.kind == .instance and !std.mem.eql(u8, cn, t.class_name) and !self.m.isSubclassOf(cn, t.class_name)) continue;
                    if (!self.m.isProperty(cn, n.data.member.name)) continue;
                    if (methods.contains(try std.fmt.allocPrint(self.arena, "{s}_{s}", .{ cn, n.data.member.name }))) return true;
                }
            };
            // `x.campo` con `x` dinámico: AttributeError en ejecución.
            if (self.typeOf(n.data.member.target)) |t| if (t.kind == .dynamic and programCatches(self, "AttributeError")) return true;
            // A field the object may lack (unset_fields.zig `tracked`).
            if (self.typeOf(n.data.member.target)) |t| if (t.kind == .instance and !t.is_class_ref and programCatches(self, "AttributeError") and
                @import("unset_fields.zig").tracked(self, t.class_name, n.data.member.name)) return true;
            // Leer un atributo a través de un opcional es el `AttributeError`
            // de Python sobre `None`, y solo hace falta propagarlo si alguien
            // puede recogerlo.
            if (programCatches(self, "AttributeError")) {
                if (self.typeOf(n.data.member.target)) |t| {
                    if (t.kind == .optional) return true;
                }
                // A special attribute a built-in value lacks (`xs.__name__`).
                if (@import("expr.zig").builtinNoAttr(self, n) != null) return true;
                // Un atributo propio del objeto puede no estar (`__ZyXattr`).
                if (self.isXattr(n.data.member.target, n.data.member.name)) return true;
                // One a class keeps when the program runs (its namespace,
                // along the MRO): it may not be there yet.
                if (self.classAttrAtRuntime(n.data.member.target, n.data.member.name) or
                    self.objClassAttrAtRuntime(n.data.member.target, n.data.member.name)) return true;
                // An attribute of a function value may not be there either.
                if (self.typeOf(n.data.member.target)) |t| if (t.kind == .closure or t.kind == .func) return true;
                if (n.data.member.target.kind == .identifier and self.m.funcs.contains(n.data.member.target.data.identifier.name)) return true;
            }
            return exprCanRaise(self, n.data.member.target, funcs, methods);
        },
        .list => {
            for (n.data.list.elements) |e| if (try exprCanRaise(self, e, funcs, methods)) return true;
            return false;
        },
        .tuple => {
            for (n.data.tuple.elements) |e| if (try exprCanRaise(self, e, funcs, methods)) return true;
            return false;
        },
        .set => {
            // Items that may have no hash (collections.zig `hashedOpen`).
            if (self.analysis_exc_live and programCatches(self, "TypeError")) if (self.typeOf(n)) |st| if (@import("collections.zig").mayBeUnhashable(self, st.elem)) return true;
            if (self.typeOf(n)) |st| if (try keyHashRaises(self, st.elem, methods)) return true;
            for (n.data.set.elements) |e| if (try exprCanRaise(self, e, funcs, methods)) return true;
            return false;
        },
        .dict => {
            // Keys that may have no hash (collections.zig `hashedOpen`).
            if (self.analysis_exc_live and programCatches(self, "TypeError")) if (self.typeOf(n)) |dt| if (@import("collections.zig").mayBeUnhashable(self, dt.key)) return true;
            if (self.typeOf(n)) |dt| if (try keyHashRaises(self, dt.key, methods)) return true;
            for (n.data.dict.entries) |e| {
                // `{**x}` with `x` of no fixed type: a TypeError when it is no
                // mapping, or what its `keys()` / `x[k]` raise.
                if (e.key.kind == .star_expr and e.key.data.star_expr.double) if (self.typeOf(e.key.data.star_expr.value)) |st| {
                    if (st.kind == .dynamic and self.analysis_exc_live) return true;
                };
                if (try exprCanRaise(self, e.key, funcs, methods)) return true;
                if (try exprCanRaise(self, e.value, funcs, methods)) return true;
            }
            return false;
        },
        .fstring => {
            for (n.data.fstring.parts) |part| {
                // `{x:spec}`: a spec the value's type does not take.
                if (part.format_spec != null and self.analysis_exc_live and programCatches(self, expr.fmt_excs)) return true;
                if (try exprCanRaise(self, part, funcs, methods)) return true;
            }
            return false;
        },
        .if_expr => {
            const ie = n.data.if_expr;
            if (truthRaises(self, ie.cond, methods)) return true;
            return (try exprCanRaise(self, ie.cond, funcs, methods)) or
                (try exprCanRaise(self, ie.then_val, funcs, methods)) or
                (try exprCanRaise(self, ie.else_val, funcs, methods));
        },
        .walrus_expr => return exprCanRaise(self, n.data.walrus_expr.value, funcs, methods),
        .star_expr => return exprCanRaise(self, n.data.star_expr.value, funcs, methods),
        .chained_cmp => {
            for (n.data.chained_cmp.operands) |o| if (try exprCanRaise(self, o, funcs, methods)) return true;
            // (Each link as mono walked it: a dunder, a comparison that
            // raises when it runs.)
            if (self.m.chain_links.get(n)) |ls| for (ls) |l| if (try exprCanRaise(self, l, funcs, methods)) return true;
            return false;
        },
        .yield_expr => {
            if (n.data.yield_expr.value) |v| return exprCanRaise(self, v, funcs, methods);
            return false;
        },
        // Lo que no se sabe leer se supone que lanza.
        else => return true,
    }
}

/// Whether any `except` clause in the program can catch ZeroDivisionError:
/// a bare `except:`, or one naming ZeroDivisionError or an ancestor
/// (ArithmeticError, Exception, BaseException).

/// True if a `for ... in obj:` over an instance using the iterator protocol
/// (`__iter__`/`__next__`) can raise. Used so the enclosing function is marked
/// as raising when it must re-propagate exceptions from `__next__`/`__iter__`.
fn forIterProtocolRaises(
    self: *Codegen,
    n: *Node,
    methods: *std.StringHashMap(void),
) bool {
    const iter_ty = self.typeOf(n.data.for_stmt.iter) orelse return false;
    if (iter_ty.kind != .instance) return false;
    const obj_class = iter_ty.class_name;
    if (self.m.classMethod(obj_class, "__iter__") == null) return false;
    // Resolve the iterator class from __iter__'s specialized return type.
    var iter_class: []const u8 = obj_class;
    for (self.m.methods.items) |mi| {
        if (std.mem.eql(u8, mi.class_name, obj_class) and
            std.mem.eql(u8, mi.method_name, "__iter__"))
        {
            if (mi.ret.kind == .instance) iter_class = mi.ret.class_name;
            if (methods.contains(mi.mangled_name)) return true;
            break;
        }
    }
    for (self.m.methods.items) |mi| {
        if (std.mem.eql(u8, mi.class_name, iter_class) and
            std.mem.eql(u8, mi.method_name, "__next__") and
            methods.contains(mi.mangled_name)) return true;
    }
    return false;
}

/// True if a call expression targets a user function/method that can raise.
/// A lambda that also has `call_try` (what its body raises goes up to a
/// direct caller): the program catches something and the body can raise.
var lambda_check_depth: usize = 0;
pub fn lambdaHasTry(self: *Codegen, ty: *types.Type) bool {
    const funcs = self.raise_funcs orelse return false;
    const methods = self.raise_methods orelse return false;
    return lambdaHasTryWith(self, ty, funcs, methods);
}
fn lambdaHasTryWith(self: *Codegen, ty: *types.Type, funcs: *std.StringHashMap(void), methods: *std.StringHashMap(void)) bool {
    if (ty.kind == .closure_union) {
        for (ty.union_members) |m| if (lambdaHasTryWith(self, m, funcs, methods)) return true;
        return false;
    }
    if (ty.kind != .closure) return false;
    if (self.m.pruned_closures.contains(ty.closure_id)) return false;
    const ln = ty.lambda_node orelse return false;
    const node: *Node = @ptrCast(@alignCast(ln));
    const set = self.caught_exc orelse return false;
    if (set.count() == 0) return false;
    if (lambda_check_depth > 4) return false;
    lambda_check_depth += 1;
    defer lambda_check_depth -= 1;
    // What its body raises goes to whoever calls it, who may catch it (the
    // program catches something): the built-in operations' exceptions
    // count (`lambda: d["k"]`'s KeyError), whatever function it is in.
    const saved_live = self.analysis_exc_live;
    self.analysis_exc_live = true;
    defer self.analysis_exc_live = saved_live;
    // A nested `def` (closures.zig).
    // What its specializations run (their own copies of the body, with the
    // types: `ctx.scan(i)` of a captured object); the body as written when
    // none was made.
    const specs = self.m.closureSpecsOf(ty.closure_id) catch &.{};
    if (node.kind == .function_def) {
        const fd = node.data.function_def;
        // (A local `async def` runs to completion where it is awaited.)
        if (fd.is_generator) return false;
        if (ty.ret) |r| if (r.kind == .unknown) return false;
        if (specs.len > 0) {
            for (specs) |cs| if (bodyCanRaise(self, cs.body, funcs, methods) catch false) return true;
            return false;
        }
        return bodyCanRaise(self, fd.body, funcs, methods) catch false;
    }
    if (node.kind != .lambda_expr) return false;
    // (A return type not inferred is what the body gives, `@TypeOf`, in the
    // raising method too: lambda.zig `emitLambdaMethod`.)
    for (node.data.lambda_expr.params) |p| if (p.is_vararg or p.is_kwarg) return false;
    if (specs.len > 0) {
        for (specs) |cs| if (cs.body.len > 0) if (nodeCanRaise(self, cs.body[0], funcs, methods) catch false) return true;
        return false;
    }
    return nodeCanRaise(self, node.data.lambda_expr.body, funcs, methods) catch false;
}

/// A key function (`sorted`/`min`/`max` `key=`) that raises where its
/// exception can be caught: the helper's `_try` variant, wrapped.
pub fn keyLambdaTry(self: *Codegen, key: *Node) bool {
    if (!(self.cur_try_label != null or (self.cur_can_raise and !self.raise_fatal))) return false;
    // `key=len` (`__ZyKeyLen`): the TypeError of an item with no length.
    if (key.kind == .identifier and std.mem.eql(u8, key.data.identifier.name, "len")) return true;
    const t = self.typeOf(key) orelse return false;
    return (t.kind == .closure or t.kind == .closure_union) and lambdaHasTry(self, t);
}

/// Whether the method the monomorphizer chose for `n` (an operator's dunder,
/// `obj[k]`) can raise, on whichever of `recvs` it is called: for a value of
/// a class or of any of its subclasses, the version of one of its classes
/// (codegen `methodCallee`); else that specialization.
/// Whether the manager `e` of a `with` can raise: made (`open(p)`), or
/// entered or left (its class's `__enter__`/`__aenter__`, a resource that
/// cannot open; its `__exit__`/`__aexit__`; by name, one of no fixed
/// class).
pub fn managerCanRaise(self: *Codegen, e: *Node, funcs: *std.StringHashMap(void), methods: *std.StringHashMap(void)) CodegenError!bool {
    if (try nodeCanRaise(self, e, funcs, methods)) return true;
    const t = self.typeOf(e) orelse return false;
    if (t.kind == .dynamic) return true;
    if (t.kind != .instance or t.is_class_ref) return false;
    for ([_][]const u8{ "__enter__", "__exit__", "__aenter__", "__aexit__" }) |dn| {
        if (polyMethodCanRaise(self, t, dn, methods) orelse false) return true;
        // (Its specializations, as the monomorphizer named them.)
        for (self.m.methods.items) |mi| if (std.mem.eql(u8, mi.class_name, t.class_name) and std.mem.eql(u8, mi.method_name, dn) and methods.contains(mi.mangled_name)) return true;
        if (self.m.classMethod(t.class_name, dn)) |md| {
            const owner = md.data.function_def.class_name orelse t.class_name;
            if (methods.contains(try std.fmt.allocPrint(self.arena, "{s}_{s}", .{ owner, dn }))) return true;
        }
    }
    return false;
}

fn targetCanRaise(self: *Codegen, n: *Node, recvs: []const *Node, methods: *std.StringHashMap(void)) bool {
    const t = n.target orelse return false;
    const mi = self.m.methodNamed(t) orelse return methods.contains(t);
    for (recvs) |r| if (self.typeOf(r)) |rt| if (rt.kind == .instance and std.mem.eql(u8, rt.class_name, mi.class_name)) {
        if (polyMethodCanRaise(self, rt, mi.method_name, methods)) |b| return b;
    };
    return methods.contains(t);
}

/// Whether `method`, called on a value of a class or of any of its
/// subclasses (`t`), can raise: the version its dispatcher runs for one of
/// them (codegen `polyDispatchRaises`). Null: `t` is no such value.
fn polyMethodCanRaise(self: *Codegen, t: ?*types.Type, method: []const u8, methods: *std.StringHashMap(void)) ?bool {
    const pt = t orelse return null;
    if (pt.kind != .instance or !pt.is_polymorphic or pt.is_class_ref) return null;
    if (@import("classes.zig").polyLacks(self, pt.class_name, method)) return true;
    for (self.m.polySubclasses(pt.class_name)) |s| {
        const mn = std.fmt.allocPrint(self.arena, "{s}_{s}", .{ s, method }) catch return true;
        if (methods.contains(mn)) return true;
    }
    return false;
}

/// Whether the call `n` is bound when it runs (`*xs`, `**d`, or arguments
/// that do not fit the function or method it calls: codegen `needsBind`).
fn callBoundWhenRuns(self: *Codegen, n: *Node) bool {
    const c = n.data.call;
    if (c.star_args != null or c.star_kwargs != null) return true;
    const am = @import("call/arguments.zig");
    // A method, `__init__` or `__call__` (the specialization mono chose).
    if (n.target) |t| if (self.m.methodNamed(t)) |mi| {
        const m = self.m.classMethod(mi.class_name, mi.method_name) orelse return false;
        const ps = m.data.function_def.params;
        const skip: usize = if (mi.is_static or ps.len == 0) 0 else 1;
        return am.needsBind(c, ps[skip..]);
    };
    if (c.callee.kind == .identifier) if (self.m.instanceNamed(c.callee.data.identifier.name)) |inst| {
        const f = self.m.funcs.get(inst.base_name) orelse return false;
        return am.needsBind(c, f.data.function_def.params);
    };
    return false;
}

fn callCanRaise(
    self: *Codegen,
    n: *Node,
    funcs: *std.StringHashMap(void),
    methods: *std.StringHashMap(void),
) CodegenError!bool {
    const c = n.data.call;
    // A call the monomorphizer resolved to a method's specialization
    // (`Node.target`: a decorated method's original, `super()`'s): as that
    // method.
    if (n.target) |t| if (methods.contains(t)) return true;
    // `xs.sort(key=f)` with a key function that raises.
    if (c.callee.kind == .member and std.mem.eql(u8, c.callee.data.member.name, "sort")) {
        for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, "key")) {
            if (self.typeOf(kw.value)) |kt| if (kt.kind == .closure and lambdaHasTryWith(self, kt, funcs, methods)) return true;
        };
    }
    // `sorted`/`min`/`max` with a key function that raises.
    if (c.callee.kind == .identifier) {
        const cn = c.callee.data.identifier.name;
        if (std.mem.eql(u8, cn, "sorted") or std.mem.eql(u8, cn, "min") or std.mem.eql(u8, cn, "max")) {
            for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, "key")) {
                if (self.typeOf(kw.value)) |kt| if (kt.kind == .closure and lambdaHasTryWith(self, kt, funcs, methods)) return true;
            };
        }
        // `map(f, xs)` / `filter(f, xs)` with a function that raises.
        if ((std.mem.eql(u8, cn, "map") or std.mem.eql(u8, cn, "filter")) and c.args.len == 2) {
            if (self.typeOf(c.args[0])) |ft| if (ft.kind == .closure and lambdaHasTryWith(self, ft, funcs, methods)) return true;
        }
    }
    // A lambda called directly: its `call_try`.
    if (self.typeOf(c.callee)) |ct| if ((ct.kind == .closure or ct.kind == .closure_union) and lambdaHasTryWith(self, ct, funcs, methods)) return true;
    // A value called (`getattr(obj, name)()`, `table[k]()`) or a name of no
    // fixed type: whatever it calls may raise.
    if (c.callee.kind == .call or c.callee.kind == .index) return true;
    if (c.callee.kind == .identifier) if (self.typeOf(c.callee)) |ct| if (ct.kind == .dynamic) return true;
    // A bound method held as a value (`next = iter(xs).__next__; next()`):
    // what it calls may raise (StopIteration at the end of an iterator).
    if (c.callee.kind == .identifier) if (self.typeOf(c.callee)) |ct| if (ct.kind == .bound) return true;
    // `await t` of a task or a stored coroutine: whatever it raised comes out
    // here.
    if (c.callee.kind == .identifier and std.mem.eql(u8, c.callee.data.identifier.name, "__zy_await") and
        c.args.len == 1 and c.args[0].kind != .call) return true;
    if (c.callee.kind == .identifier) {
        // The monomorphizer rewrites the callee identifier to the mangled name,
        // so match on that directly. Also accept a base-name match as a fallback
        // (e.g. before mangling on some paths).
        const name = c.callee.data.identifier.name;
        // An object called (`f(x)` with a `__call__`): its type when the node
        // has it; a name that is no function, class or built-in may hold
        // any object that has one.
        const ct = self.typeOf(c.callee);
        const may_obj = if (ct) |t| (t.kind == .instance and !t.is_class_ref) else
            (!self.m.funcs.contains(name) and !self.m.classes.contains(name) and !isSpecializationName(self, name) and !isIntrinsicName(self, name));
        // A variable of no type known here holding what is called (a bound
        // method, `next = iter(xs).__next__`): it may raise (StopIteration).
        // (A parameter: its type in the specialization being analysed.)
        if (operandType(self, c.callee)) |pt| {
            if (pt.kind == .bound or pt.kind == .dynamic) return true;
        } else if (may_obj) return true;
        if (may_obj) for (self.m.methods.items) |mi| {
            if (std.mem.eql(u8, mi.method_name, "__call__") and methods.contains(mi.mangled_name) and
                (ct == null or std.mem.eql(u8, mi.class_name, ct.?.class_name))) return true;
        };
        if (builtinCallRaises(self, name)) return true;
        if (programCatches(self, "TypeError") and @import("call.zig").unexpectedKeyword(self, c) != null) return true;
        if (std.mem.eql(u8, name, "print") and programCatches(self, "TypeError") and printRaises(self, c)) return true;
        if (stdlib.findSymbol(name)) |mem| if (if (mem.args == null) anyCaught(self, mem.raises) else native_args.raises(self, native_args.Sig.ofMember(mem), c)) return true;
        if (funcs.contains(name)) return true;
        // (A method's specialization called by its name: a decorated
        // method's original, `super()`'s.)
        if (methods.contains(name)) return true;
        for (self.m.instances.items) |inst| {
            if (std.mem.eql(u8, inst.base_name, name) and funcs.contains(inst.mangled_name)) return true;
        }
        // `str(obj)` / `repr(obj)` / `len(obj)`...: the object's dunder.
        const dunder: ?[]const u8 = if (std.mem.eql(u8, name, "str") or std.mem.eql(u8, name, "print") or std.mem.eql(u8, name, "format"))
            "__str__"
        else if (std.mem.eql(u8, name, "repr"))
            "__repr__"
        else if (std.mem.eql(u8, name, "len"))
            "__len__"
        else if (std.mem.eql(u8, name, "hash"))
            "__hash__"
        else
            null;
        if (dunder) |dn0| for (c.args) |a| if (self.typeOf(a)) |at| if (at.kind == .instance and !at.is_class_ref) {
            // (`str(obj)` of a class with only `__repr__`: that one.)
            const dn = if (std.mem.eql(u8, dn0, "__str__") and self.m.classMethod(at.class_name, "__str__") == null) "__repr__" else dn0;
            for (self.m.methods.items) |mi| {
                if (std.mem.eql(u8, mi.class_name, at.class_name) and std.mem.eql(u8, mi.method_name, dn) and
                    methods.contains(mi.mangled_name)) return true;
            }
        };
        // Construir un objeto: lanza si alguna especialización de su
        // `__init__` puede lanzar (o si la clase es abstracta).
        if (self.m.classes.contains(name) and programCatches(self, "TypeError")) {
            if (@import("call/constructors.zig").abstractLeft(self, name) catch null) |_| return true;
        }
        if (self.m.classes.contains(name)) {
            for (self.m.methods.items) |mi| {
                if (std.mem.eql(u8, mi.class_name, name) and std.mem.eql(u8, mi.method_name, "__init__") and
                    methods.contains(mi.mangled_name)) return true;
            }
        }
    } else if (c.callee.kind == .member) {
        const mname = c.callee.data.member.name;
        // `super(...).m(...)`: the base's method the generator calls, the
        // specialization `<class>__super_<owner>_m` (call.zig): it raises
        // if one of this class's can (of any class's when the class is not
        // known here).
        const st = c.callee.data.member.target;
        if (st.kind == .call and st.data.call.callee.kind == .identifier and std.mem.eql(u8, st.data.call.callee.data.identifier.name, "super")) {
            for (self.m.methods.items) |mi| {
                if (!std.mem.eql(u8, mi.method_name, mname) or std.mem.indexOf(u8, mi.mangled_name, "__super_") == null) continue;
                if (self.cur_self_class) |cc| if (!std.mem.startsWith(u8, mi.mangled_name, cc)) continue;
                if (methods.contains(mi.mangled_name)) return true;
            }
        }
        const recv_ty = self.typeOf(c.callee.data.member.target);
        // `it.__next__()` of any iterator (a bound one called, `next =
        // iter(xs).__next__; next()`): StopIteration at its end.
        if (std.mem.eql(u8, mname, "__next__") and programCatches(self, "StopIteration")) return true;
        // A method of `bytes`/`bytearray` given a str (`b.replace("a", "b")`):
        // Python's TypeError (bytes_methods.zig `view`).
        if (recv_ty != null and (recv_ty.?.kind == .bytes or recv_ty.?.kind == .bytearray)) {
            for (c.args) |a| if (self.typeOf(a)) |at| if (at.kind == .string) return true;
        }
        // Un método de un valor dinámico que no es de contenedor (un objeto de
        // una extensión de C): puede lanzar cualquier cosa.
        if (recv_ty != null and recv_ty.?.kind == .dynamic) {
            const known = [_][]const u8{ "append", "add", "insert", "pop", "get", "clear", "keys", "values", "items", "remove", "extend", "update" };
            const is_known = for (known) |k| {
                if (std.mem.eql(u8, k, mname)) break true;
            } else false;
            if (!is_known) if (self.caught_exc) |set| if (set.count() > 0) return true;
            // (Of a container: `pop` of an empty list or a missing key,
            // `remove` of an item it does not hold.)
            if (std.mem.eql(u8, mname, "pop") and (programCatches(self, "IndexError") or programCatches(self, "KeyError"))) return true;
            if (std.mem.eql(u8, mname, "remove") and (programCatches(self, "ValueError") or programCatches(self, "KeyError"))) return true;
            if (std.mem.eql(u8, mname, "add") and programCatches(self, "AttributeError")) return true;
        }
        // A method the class lacks: AttributeError (codegen `__zy_missing_method`).
        {
            const own: ?[]const u8 = if (recv_ty != null and recv_ty.?.kind == .instance and !recv_ty.?.is_class_ref) recv_ty.?.class_name else null;
            if (own) |own_cn| if (self.m.classes.contains(own_cn) and self.m.classMethod(own_cn, mname) == null and
                self.m.classMethod(own_cn, "__getattr__") == null and
                !(if (self.m.class_fields.get(own_cn)) |fm| fm.contains(mname) else false) and
                !std.mem.startsWith(u8, mname, "__") and programCatches(self, "AttributeError")) return true;
        }
        // A method the class lacks, on a class with `__getattr__` (or
        // `__getattribute__`): the hook runs, and what it gives is called by
        // value (it may raise anything).
        if (recv_ty != null and recv_ty.?.kind == .instance and !recv_ty.?.is_class_ref) {
            const cn = recv_ty.?.class_name;
            if (self.m.classes.contains(cn) and self.m.classMethod(cn, mname) == null and
                (self.m.classMethod(cn, "__getattr__") != null or self.m.classMethod(cn, "__getattribute__") != null) and
                !(if (self.m.class_fields.get(cn)) |fm| fm.contains(mname) else false))
            {
                if (self.caught_exc) |set| if (set.count() > 0) return true;
            }
        }
        if (polyMethodCanRaise(self, recv_ty, mname, methods)) |r| if (r) return true;
        if (recv_ty != null and recv_ty.?.kind == .instance) {
            const cn = recv_ty.?.class_name;
            if (stdlib.findObjMethod(cn, mname)) |m| if (native_args.raises(self, native_args.Sig.ofMethod(m), c)) return true;

            for (self.m.methods.items) |mi| {
                if (std.mem.eql(u8, mi.class_name, cn) and
                    std.mem.eql(u8, mi.method_name, mname) and
                    methods.contains(mi.mangled_name)) return true;
            }
        }
    }
    return false;
}

/// Emission-time check: does this call target a user function/method that can
/// raise? Used to decide whether to wrap the call in `try`/`catch`.
/// Los integrados que pueden lanzar: qué excepciones concretas produce cada
/// uno. Un integrado solo se emite en su forma que lanza cuando el programa
/// tiene un `except` capaz de capturar alguna de ellas.
///
/// Los miembros de los módulos declaran lo mismo en su propia tabla
/// (`raises`, en `src/stdlib/mod.zig`), porque viven en otro registro; la
/// decisión y la forma de emitirlo son las mismas.
const builtin_raisers = [_]struct { name: []const u8, excs: []const []const u8 }{
    .{ .name = "open", .excs = &open_raises },
    // An unhashable value (a list, an object whose class has `__eq__` and
    // no `__hash__`).
    .{ .name = "hash", .excs = &[_][]const u8{"TypeError"} },
    // A code point out of range, or an int beyond a machine one.
    .{ .name = "chr", .excs = &[_][]const u8{ "ValueError", "OverflowError" } },
};
/// What `open()` raises (also the `raises` of its signature,
/// call/builtin_calls.zig): the system's errors, a mode, newline or
/// buffering it does not take, an unknown encoding, arguments that do not
/// bind.
pub const open_raises = [_][]const u8{ "FileNotFoundError", "PermissionError", "IsADirectoryError", "FileExistsError", "NotADirectoryError", "OSError", "ValueError", "LookupError", "TypeError" };

/// ¿Hay algún `except` capaz de capturar alguna de estas excepciones?
pub fn anyCaught(self: *Codegen, excs: []const []const u8) bool {
    for (excs) |e| if (programCatches(self, e)) return true;
    return false;
}

/// `print(...)` that may raise its TypeError when it runs: keywords from a
/// `**d` (bound then), or a `sep=`/`end=` of no fixed type.
fn printRaises(self: *Codegen, c: ast.Call) bool {
    if (c.star_kwargs != null) return true;
    for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, "sep") or std.mem.eql(u8, kw.name, "end")) {
        if (self.typeOf(kw.value)) |t| if (t.kind == .dynamic or (t.kind == .optional and t.elem != null and t.elem.?.kind == .dynamic)) return true;
    };
    return false;
}

pub fn builtinCallRaises(self: *Codegen, name: []const u8) bool {
    for (builtin_raisers) |b| {
        if (!std.mem.eql(u8, b.name, name)) continue;
        return anyCaught(self, b.excs);
    }
    return false;
}

/// Cómo se envuelve una llamada que puede lanzar, según dónde esté: dentro de
/// una región protegida se captura y se salta al manejador; fuera, se propaga
/// con el `try` de Zig. Es la misma decisión que toma el emisor de llamadas a
/// funciones del usuario, extraída para que los integrados la compartan.
pub const RaiseWrap = struct { prefix: []const u8 = "", suffix: []const u8 = "" };

pub fn raiseWrap(self: *Codegen) CodegenError!RaiseWrap {
    // En el cuerpo de una lambda (su `call` no devuelve errores): lo que se
    // lanza ahí termina el programa con la traza de Python.
    if (self.raise_fatal and self.cur_try_label == null) return .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
    // Entre paréntesis: el resultado puede seguir con `.campo`
    // (`(await r.readline()).decode()`), y `try x.data` sería `try (x.data)`.
    if (self.cur_try_label) |label| {
        return .{ .prefix = "(", .suffix = try std.fmt.allocPrint(
            self.arena,
            " catch {{ {s} = true; {s} = __zy_exc.type_id; break :{s}; }})",
            .{ self.cur_try_flag.?, self.cur_try_id.?, label },
        ) };
    }
    // A function that does not raise (by the analysis that also gave its
    // signature): an exception here ends the program, as an uncaught one
    // would; `__zy_noerr` takes the value whether or not the call can fail.
    if (!self.cur_can_raise) return .{ .prefix = "__zy_noerr(", .suffix = ")" };
    return .{ .prefix = "(try ", .suffix = ")" };
}

/// La excepción que puede lanzar una llamada a un integrado o a un método de
/// un contenedor (`int("x")`, `xs.remove(v)`, `d.pop(k)`), o null.
///
/// Estas operaciones existen en dos formas en el runtime: la normal, que
/// aborta con la traza de Python (sin coste en el camino normal), y `...Try`,
/// que lanza una excepción de Zython capturable. La segunda solo se emite
/// cuando algún `except` del programa puede recogerla (`wrapFor`), y esta
/// función es la única fuente de verdad para las dos preguntas: si el `try`
/// que la rodea puede lanzar y cómo se emite.
pub fn builtinCallExc(self: *Codegen, c: ast.Call) ?[]const u8 {
    if (c.callee.kind == .identifier) {
        const name = c.callee.data.identifier.name;
        // Reflexión (reflect.zig): un atributo que no está.
        if ((std.mem.eql(u8, name, "getattr") and c.args.len == 2) or std.mem.eql(u8, name, "setattr") or std.mem.eql(u8, name, "__zy_rawsetattr") or std.mem.eql(u8, name, "__zy_dictsetattr") or std.mem.eql(u8, name, "delattr") or std.mem.eql(u8, name, "__zy_dictdelattr"))
            return "AttributeError";
        if (std.mem.eql(u8, name, "eval") or std.mem.eql(u8, name, "exec")) return evalExc(self);
        // `input()` at the end of the input.
        if (std.mem.eql(u8, name, "input") and !self.m.classes.contains("input")) return "EOFError";
        if (std.mem.eql(u8, name, "__zy_compile")) return "SyntaxError";
        // `math.random.seed(s)` of a seed out of [0, 2**32).
        if (arrmod.symName(name)) |sn| if (std.mem.eql(u8, sn, "random_seed") and c.args.len + c.kwargs.len > 0) return "ValueError";
        if (std.mem.eql(u8, name, "next") and c.args.len == 1) return "StopIteration";
        if (std.mem.eql(u8, name, "divmod")) return "ZeroDivisionError";
        // `isinstance(x, list[int])`: a parameterized generic.
        if ((std.mem.eql(u8, name, "isinstance") or std.mem.eql(u8, name, "issubclass")) and c.args.len == 2 and
            @import("call/type_queries.zig").isParamGeneric(c.args[1])) return "TypeError";
        if (std.mem.eql(u8, name, "format")) return expr.fmt_excs;
        // `OrderedDict(items)`: items that are no pairs.
        if (c.args.len >= 1) if (@import("../mono/collections.zig").which(name)) |w| if (std.mem.eql(u8, w, "OrderedDict")) return "ValueError|TypeError";
        // `str(b, encoding, errors)`: bytes that do not decode, an unknown
        // codec, a value that is no bytes.
        if (std.mem.eql(u8, name, "str") and (c.args.len >= 2 or c.kwargs.len > 0)) return "TypeError|UnicodeDecodeError|LookupError";
        // `type(name, bases, ns)` (rt_rtclass.zig `__zy_type_new`).
        if (std.mem.eql(u8, name, "type") and c.args.len == 3) return "TypeError";
        // `str(*xs)` applied when it runs (`__zy_builtin_star`).
        if (c.star_args != null and @import("../pybuiltins.zig").takesSpread(name))
            return if (std.mem.eql(u8, name, "int") or std.mem.eql(u8, name, "float")) "ValueError" else "TypeError";
        // `min(xs)` / `max(xs)` of an empty one (no `default=`).
        if ((std.mem.eql(u8, name, "min") or std.mem.eql(u8, name, "max")) and c.args.len == 1 and c.kwargs.len == 0 and c.star_args == null) return "ValueError";
        // `sorted` of values of no fixed type: they may not order.
        if (std.mem.eql(u8, name, "sorted") and c.args.len == 1 and c.kwargs.len == 0) {
            const at = self.typeOf(c.args[0]) orelse return null;
            // (A value of no fixed type: its items, of any type, too.)
            if (at.kind == .dynamic) return "TypeError";
            if ((at.kind == .list or at.kind == .set) and at.elem != null and switch (at.elem.?.kind) {
                .dynamic, .none, .void, .optional, .dict => true,
                else => false,
            }) return "TypeError";
            return null;
        }
        if (std.mem.eql(u8, name, "zip")) for (c.kwargs) |kw| {
            if (std.mem.eql(u8, kw.name, "strict")) return "ValueError";
        };
        // `set(xs)` / `frozenset(xs)` of items that may have no hash.
        if ((std.mem.eql(u8, name, "set") or std.mem.eql(u8, name, "frozenset")) and c.args.len == 1) {
            const at = self.typeOf(c.args[0]) orelse return null;
            if ((at.kind == .list or at.kind == .set) and @import("collections.zig").mayBeUnhashable(self, at.elem)) return "TypeError";
            return null;
        }
        const conv = std.mem.eql(u8, name, "int") or std.mem.eql(u8, name, "float");
        if (!conv or c.args.len == 0) return null;
        if (std.mem.eql(u8, name, "int") and c.args.len >= 2) return "ValueError";
        const at = self.typeOf(c.args[0]) orelse return null;
        return switch (at.kind) {
            .string, .dynamic, .bytes => "ValueError",
            else => null,
        };
    }
    if (c.callee.kind != .member) return null;
    const rt = self.typeOf(c.callee.data.member.target) orelse return null;
    // Un método sobre un valor dinámico puede no existir (call.zig
    // `emitDynObjCall`).
    if (rt.kind == .dynamic) return "AttributeError";
    const m = c.callee.data.member.name;
    // `choice`/`integers` of the generator of `math.random`, with arguments
    // they refuse (arrays.zig `emitRng`).
    if (rt.kind == .instance and std.mem.eql(u8, rt.class_name, arrmod.rng_class) and
        (std.mem.eql(u8, m, "choice") or std.mem.eql(u8, m, "integers"))) return "ValueError";
    // `xs.sort(key=f)` whose key function gives the list items meanwhile.
    if (rt.kind == .list and std.mem.eql(u8, m, "sort")) for (c.kwargs) |kw| {
        if (std.mem.eql(u8, kw.name, "key")) return "ValueError";
    };
    const own = methodExc(rt.kind, m, c.args.len);
    // `d.get(k)` / `d.pop(k)` / `d.setdefault(k)` / `d.__setitem__(k, v)` and
    // `s.add(k)` / `s.remove(k)` / `s.discard(k)` / `s.contains(k)` with a key
    // that may have no hash (collections.zig `emitLookupKey` / `hashedOpen`).
    if (c.args.len >= 1 and ((rt.kind == .dict and (std.mem.eql(u8, m, "get") or std.mem.eql(u8, m, "pop") or std.mem.eql(u8, m, "setdefault") or std.mem.eql(u8, m, "__setitem__"))) or
        (rt.kind == .set and (std.mem.eql(u8, m, "add") or std.mem.eql(u8, m, "remove") or std.mem.eql(u8, m, "discard") or std.mem.eql(u8, m, "contains")))) and
        @import("collections.zig").mayBeUnhashable(self, self.typeOf(c.args[0])))
        return if (own) |o| std.fmt.allocPrint(self.arena, "{s}|TypeError", .{o}) catch "TypeError" else "TypeError";
    return own;
}

/// La excepción de `recv.m(...)` sobre un contenedor integrado.
pub fn methodExc(kind: types.TypeKind, m: []const u8, nargs: usize) ?[]const u8 {
    return switch (kind) {
        .list => if (std.mem.eql(u8, m, "sort") and nargs == 0) "TypeError" else if (std.mem.eql(u8, m, "remove") or std.mem.eql(u8, m, "index"))
            "ValueError"
        else if (std.mem.eql(u8, m, "insert"))
            "IndexError|OverflowError"
        else if (std.mem.eql(u8, m, "pop") and nargs >= 1)
            "IndexError|OverflowError"
        else if (std.mem.eql(u8, m, "pop") or std.mem.eql(u8, m, "popleft"))
            "IndexError"
        else
            null,
        .dict => if ((std.mem.eql(u8, m, "pop") and nargs == 1) or std.mem.eql(u8, m, "popitem"))
            "KeyError"
        else if (std.mem.eql(u8, m, "update") and nargs >= 1)
            "ValueError|TypeError"
        else
            null,
        .set => if (std.mem.eql(u8, m, "remove") or std.mem.eql(u8, m, "pop")) "KeyError" else null,
        .tuple => if (std.mem.eql(u8, m, "index")) "ValueError" else null,
        .range => if (std.mem.eql(u8, m, "index")) "ValueError" else null,
        .slice => if (std.mem.eql(u8, m, "indices")) "ValueError" else null,
        .string => strExc(m, nargs),
        .bytes, .bytearray => bytesExc(m, nargs),
        .int => if (std.mem.eql(u8, m, "to_bytes")) "OverflowError|ValueError" else null,
        // `g.send(v)` con el generador ya terminado.
        .generator => if (std.mem.eql(u8, m, "send")) "StopIteration" else if (std.mem.eql(u8, m, "throw")) "Exception" else null,
        else => null,
    };
}

fn strExc(m: []const u8, nargs: usize) ?[]const u8 {
    const eq = std.mem.eql;
    if (eq(u8, m, "index") or eq(u8, m, "rindex")) return "ValueError";
    if ((eq(u8, m, "split") or eq(u8, m, "rsplit")) and nargs >= 1) return "ValueError";
    if (eq(u8, m, "format") or eq(u8, m, "format_map")) return "ValueError|IndexError|KeyError";
    if (eq(u8, m, "encode")) return "UnicodeEncodeError|LookupError";
    return null;
}
fn bytesExc(m: []const u8, nargs: usize) ?[]const u8 {
    const eq = std.mem.eql;
    if (eq(u8, m, "index") or eq(u8, m, "rindex") or eq(u8, m, "remove")) return "ValueError";
    if ((eq(u8, m, "split") or eq(u8, m, "rsplit")) and nargs >= 1) return "ValueError";
    if (eq(u8, m, "pop")) return "IndexError";
    if (eq(u8, m, "decode")) return "UnicodeDecodeError|LookupError";
    return null;
}

/// A subscript of a container that may be None (`y[k]`, `y[k] = v`,
/// `del y[k]`): Python's TypeError on None, where the program catches it
/// (expr.zig `emitUnwrapOrRaise`).
fn optionalSubscriptRaises(self: *Codegen, tn: *Node) bool {
    const recv = switch (tn.kind) {
        .index => tn.data.index.target,
        .slice => tn.data.slice.target,
        else => return false,
    };
    const t = self.typeOf(recv) orelse return false;
    return t.kind == .optional and programCatches(self, "TypeError");
}

/// The container such a write reaches: the one inside an optional.
fn writeTarget(t: *types.Type) *types.Type {
    return if (t.kind == .optional and t.elem != null) t.elem.? else t;
}

/// La excepción que puede lanzar `target[...]` (leer, asignar o `del`).
/// Whether `d[k]` on a dict of the program may raise, beyond its KeyError,
/// what a `defaultdict`'s factory raises for a missing key (the dict's type
/// does not say which factory it has: any of the program's, mono
/// `dd_factory_*`): a value's call, anything; a function or a lambda, if it
/// can raise. `funcs`: the analysis's set, else the final one.
pub fn dictFactoryRaises(self: *Codegen, funcs: ?*std.StringHashMap(void)) bool {
    if (self.m.dd_factory_value) return true;
    const fs = funcs orelse self.raise_funcs;
    var it = self.m.dd_factory_fns.keyIterator();
    while (it.next()) |f| if (if (fs) |s| s.contains(f.*) else false) return true;
    for (self.m.dd_factory_lambdas.items) |l| if (!factoryBodyCannotRaise(l.data.lambda_expr.body)) return true;
    return false;
}

/// A lambda factory's body that cannot raise: a literal, a container of
/// such, a name, a built-in type called with nothing (`list()`); anything
/// else may (pycollections emits it where what it raises comes out).
fn factoryBodyCannotRaise(n: *Node) bool {
    return switch (n.kind) {
        .int_literal, .float_literal, .string_literal, .bool_literal, .none_literal, .identifier => true,
        .list => for (n.data.list.elements) |x| {
            if (!factoryBodyCannotRaise(x)) break false;
        } else true,
        .tuple => for (n.data.tuple.elements) |x| {
            if (!factoryBodyCannotRaise(x)) break false;
        } else true,
        .dict => for (n.data.dict.entries) |en| {
            if (!factoryBodyCannotRaise(en.value) or !factoryBodyCannotRaise(en.key)) break false;
        } else true,
        .call => n.data.call.args.len == 0 and n.data.call.kwargs.len == 0 and n.data.call.callee.kind == .identifier and
            @import("../pybuiltins.zig").isType(n.data.call.callee.data.identifier.name),
        else => false,
    };
}

/// Whether `target[k]` is a read of a dict whose factory may raise
/// something the program catches (`dictFactoryRaises`).
fn dictIndexFactoryRaises(self: *Codegen, target: *Node, funcs: ?*std.StringHashMap(void)) bool {
    const t0 = self.typeOf(target) orelse return false;
    const t = if (t0.kind == .optional and t0.elem != null) t0.elem.? else t0;
    if (t.kind != .dict) return false;
    const set = self.caught_exc orelse return false;
    if (set.count() == 0) return false;
    return dictFactoryRaises(self, funcs);
}

/// The wrap of `d[k]` on a dict: for its KeyError, or for what its factory
/// may raise (`dictFactoryRaises`); null when nothing can catch either.
pub fn wrapForDictIndex(self: *Codegen, target: *Node) CodegenError!?RaiseWrap {
    if (try wrapFor(self, "KeyError")) |w| return w;
    if (!self.cur_exc_live) return null;
    if (self.cur_try_label == null and !self.cur_can_raise) return null;
    if (!dictIndexFactoryRaises(self, target, null)) return null;
    return try raiseWrap(self);
}

/// What `xs[a:b:k]` of a list (`n` its slice) may raise: Python's TypeError
/// when the list may be a deque (the program makes one; it takes no slice)
/// and ValueError when the step may be zero (runtime `__zy_list_slice_try`).
pub fn listSliceExc(self: *Codegen, n: *Node) ?[]const u8 {
    const s = n.data.slice;
    const t0 = self.typeOf(s.target) orelse return null;
    if (t0.kind != .list or t0.fixed_len != null) return null;
    const step_zero = if (s.step) |k| blk: {
        const lit = if (k.kind == .unary_op and k.data.unary_op.op == .neg) k.data.unary_op.operand else k;
        break :blk !(lit.kind == .int_literal and lit.data.int_literal.value != 0);
    } else false;
    if (self.m.uses_deque and step_zero) return "TypeError|ValueError";
    if (self.m.uses_deque) return "TypeError";
    if (step_zero) return "ValueError";
    return null;
}

pub fn indexExc(self: *Codegen, target: *Node) ?[]const u8 {
    const t0 = self.typeOf(target) orelse return null;
    // An optional container (a field that starts as None): its contents.
    const t = if (t0.kind == .optional and t0.elem != null) t0.elem.? else t0;
    return switch (t.kind) {
        .list => if (t.fixed_len != null) null else "IndexError",
        .string, .bytes, .bytearray => "IndexError",
        .dict => "KeyError",
        // Un ndarray indexado con enteros (una máscara no lanza IndexError).
        .instance => if (arrmod.ndOf(t) != null) "IndexError" else null,
        else => null,
    };
}

/// La envoltura con que se emite la forma capturable de una operación que
/// puede lanzar `exc`, o null si nada en el programa puede capturarla.
/// Como `wrapFor`, para una operación que puede lanzar cualquier excepción
/// (un método de una extensión de C): capturable si el programa captura
/// alguna.
pub fn wrapForAny(self: *Codegen) CodegenError!?RaiseWrap {
    // Como las llamadas a la stdlib que lanzan (`anyCaught`): capturable en
    // cuanto el programa captura algo.
    const set = self.caught_exc orelse return null;
    if (set.count() == 0) return null;
    return try raiseWrap(self);
}

/// Whether every value the Python-int expression `v` can have fits the
/// machine integer type `t`, by its range: `p[i]` of a `Ptr` to a type
/// within `t`'s, or arithmetic on machine integers whose exact width
/// (`expr.wideBits`) a signed `t` holds.
pub fn machineFits(self: *Codegen, v: *Node, t: *const types.Type) bool {
    const expr_mod = @import("expr.zig");
    // A constant (`-1`): by its value.
    if (@import("stmt/range_loops.zig").constIntArg(v)) |val| {
        const bits: u32 = t.int.bits;
        if (bits >= 127) return true;
        if (t.int.signed) {
            const lim = @as(i128, 1) << @intCast(bits - 1);
            return val >= -lim and val < lim;
        }
        return val >= 0 and val < (@as(i128, 1) << @intCast(bits));
    }
    if (expr_mod.ptrIntElem(self, v)) |et| {
        if (et.int.signed) return t.int.signed and et.int.bits <= t.int.bits;
        return if (t.int.signed) et.int.bits < t.int.bits else et.int.bits <= t.int.bits;
    }
    if (v.kind == .binary_op or v.kind == .unary_op) if (expr_mod.wideBits(self, v, null)) |w| return t.int.signed and w <= t.int.bits;
    return false;
}

/// Whether the integer literal `n` fits the machine integer type `t` (an
/// out-of-range one is an OverflowError when the store runs).
pub fn intLiteralFits(n: *Node, t: *const types.Type) bool {
    const lit = n.data.int_literal;
    if (lit.big) return false;
    const bits: u32 = t.int.bits;
    if (t.int.signed) {
        if (bits > 127) return true;
        const lim = @as(i128, 1) << @intCast(bits - 1);
        return lit.value >= -lim and lit.value < lim;
    }
    if (lit.value < 0) return false;
    return bits > 126 or lit.value < (@as(i128, 1) << @intCast(bits));
}

pub fn wrapFor(self: *Codegen, exc: ?[]const u8) CodegenError!?RaiseWrap {
    const e = exc orelse return null;
    if (!self.cur_exc_live) return null;
    if (self.cur_try_label == null and !self.cur_can_raise) return null;
    if (!programCatches(self, e)) return null;
    return try raiseWrap(self);
}

/// Las funciones y métodos en los que una excepción de una operación
/// integrada (`int("x")`, `xs[i]`, `d[k]`...) puede acabar en un `except`.
///
/// Esas operaciones tienen una forma capturable que cuesta un poco (la función
/// pasa a devolver una unión de error), así que solo se usa donde hace falta:
/// en las funciones que contienen un `try` con manejadores y en todo lo que
/// éstas llaman, transitivamente, porque la excepción sube por las llamadas.
/// El resto del programa —el bucle numérico que nunca está bajo un `try`— no
/// cambia aunque otra parte del programa capture `Exception`.
pub fn computeExcLive(self: *Codegen, live: *std.StringHashMap(void)) CodegenError!void {
    var work = std.ArrayList([]const u8).empty;
    for (self.m.instances.items) |inst| {
        if (bodyHasHandlers(inst.body)) {
            try live.put(inst.mangled_name, {});
            try work.append(self.arena, inst.mangled_name);
        }
    }
    for (self.m.methods.items) |mi| {
        // `__next__`: el `for` que lo llama captura su StopIteration.
        // `__getattr__`: `getattr(o, n, d)` and `hasattr` catch its
        // AttributeError (`collectImplicitCatch`).
        const attr_hook = (std.mem.eql(u8, mi.method_name, "__getattr__") or std.mem.eql(u8, mi.method_name, "__getattribute__")) and
            (if (self.caught_exc) |ce| ce.contains("AttributeError") else false);
        if (bodyHasHandlers(mi.body) or std.mem.eql(u8, mi.method_name, "__next__") or attr_hook) {
            try live.put(mi.mangled_name, {});
            try work.append(self.arena, mi.mangled_name);
        }
    }
    // The functions and methods a name in a call can be: by the function's
    // names, the method's and its class's (looked up once, not in every
    // body for every name).
    var callees = std.StringHashMap(std.ArrayList([]const u8)).init(self.arena);
    const add = struct {
        fn f(a: std.mem.Allocator, m: *std.StringHashMap(std.ArrayList([]const u8)), key: []const u8, v: []const u8) !void {
            const g = try m.getOrPut(key);
            if (!g.found_existing) g.value_ptr.* = .empty;
            try g.value_ptr.append(a, v);
        }
    }.f;
    for (self.m.instances.items) |inst| {
        try add(self.arena, &callees, inst.mangled_name, inst.mangled_name);
        if (!std.mem.eql(u8, inst.base_name, inst.mangled_name)) try add(self.arena, &callees, inst.base_name, inst.mangled_name);
    }
    for (self.m.methods.items) |mi| {
        try add(self.arena, &callees, mi.method_name, mi.mangled_name);
        if (!std.mem.eql(u8, mi.class_name, mi.method_name)) try add(self.arena, &callees, mi.class_name, mi.mangled_name);
    }
    if (self.top_body) |tb| {
        self.top_exc_live = bodyHasHandlers(tb);
        if (self.top_exc_live) try markCallees(self, tb, live, &work, &callees);
    }
    while (work.pop()) |name| {
        const body = bodyOf(self, name) orelse continue;
        try markCallees(self, body, live, &work, &callees);
    }
}

pub fn isExcLive(self: *Codegen, mangled: []const u8) bool {
    const set = self.exc_live orelse return false;
    return set.contains(mangled);
}

fn bodyOf(self: *Codegen, mangled: []const u8) ?[]*Node {
    if (self.m.instanceNamed(mangled)) |inst| return inst.body;
    if (self.m.methodNamed(mangled)) |mi| return mi.body;
    return null;
}

pub fn bodyHasHandlers(body: []*Node) bool {
    const S = struct {
        fn visit(found: *bool, n: *Node) void {
            if (found.*) return;
            if ((n.kind == .try_stmt and n.data.try_stmt.handlers.len > 0) or n.kind == .with_stmt) {
                found.* = true;
                return;
            }
            ast.forEachChild(n, found, visit);
        }
    };
    var found = false;
    for (body) |st| S.visit(&found, st);
    return found;
}

fn markCallees(self: *Codegen, body: []*Node, live: *std.StringHashMap(void), work: *std.ArrayList([]const u8), callees: *const std.StringHashMap(std.ArrayList([]const u8))) CodegenError!void {
    const Ctx = struct {
        cg: *Codegen,
        params: []const mono.ParamBinding = &.{},
        names: std.ArrayList([]const u8) = .empty,
        err: bool = false,
        fn_value_call: bool = false,
        fn visit(c: *@This(), n: *Node) void {
            if (n.kind == .call) {
                const callee = n.data.call.callee;
                const name: ?[]const u8 = switch (callee.kind) {
                    .identifier => callee.data.identifier.name,
                    .member => callee.data.member.name,
                    else => null,
                };
                if (name) |nm| c.names.append(c.cg.arena, nm) catch {
                    c.err = true;
                };
                // A call through a function value reaches every function
                // the program uses as a value.
                // (So does a call of a value of no fixed type: a tuple of
                // functions iterated, `for f in (g, h): f()`.)
                const direct = callee.kind == .identifier and c.cg.m.funcs.contains(callee.data.identifier.name);
                if (c.cg.typeOf(callee)) |ct| if ((ct.kind == .func and (ct.ret == null or !direct)) or ct.kind == .dynamic) {
                    c.fn_value_call = true;
                };
                // A call through a value the monomorphizer resolved
                // (`compiler = compile; compiler(...)`): what it can run.
                for (n.fn_targets) |t| c.names.append(c.cg.arena, t.spec) catch {
                    c.err = true;
                };
                // A parameter holding a function (`def run(f, x): f(x)`).
                if (callee.kind == .identifier) for (c.params) |p| {
                    if (std.mem.eql(u8, p.name, callee.data.identifier.name) and p.ty.kind == .func) c.fn_value_call = true;
                };
            }
            ast.forEachChild(n, c, visit);
        }
    };
    var ctx = Ctx{ .cg = self };
    for (self.m.instances.items) |inst| if (inst.body.ptr == body.ptr and inst.body.len == body.len) {
        ctx.params = inst.params;
        break;
    };
    for (body) |st| Ctx.visit(&ctx, st);
    if (ctx.err) return CodegenError.OutOfMemory;
    if (ctx.fn_value_call) for (self.m.fn_values.items) |fv| try ctx.names.append(self.arena, fv);
    // The functions of that name, and a method by its name (without the
    // receiver's class, all those so named) and a constructor by its class's.
    for (ctx.names.items) |nm| {
        const cs = callees.get(nm) orelse continue;
        for (cs.items) |mangled| {
            if (live.contains(mangled)) continue;
            try live.put(mangled, {});
            try work.append(self.arena, mangled);
        }
    }
}

/// Whether calling an object of this class (its `__call__`) can raise.
pub fn callDunderRaises(self: *Codegen, class_name: []const u8) bool {
    for (self.m.methods.items) |mi| {
        if (std.mem.eql(u8, mi.class_name, class_name) and std.mem.eql(u8, mi.method_name, "__call__") and
            methodRaises(self, mi.mangled_name)) return true;
    }
    return false;
}

/// Whether the call `node` runs something that can raise: the specialization
/// the monomorphizer chose for it.
pub fn callTargetRaises(self: *Codegen, node: *const Node) bool {
    const c = node.data.call;
    // A user method, `__call__` or `__init__`; on a value of a hierarchy,
    // its dispatcher (`methodCallee`), which runs the method each class
    // has (or raises AttributeError).
    if (node.target) |t| {
        if (c.callee.kind == .member) if (self.typeOf(c.callee.data.member.target)) |rt| if (rt.kind == .instance and rt.is_polymorphic and !rt.is_class_ref)
            return methodRaises(self, t) or @import("classes.zig").polyDispatchRaises(self, rt.class_name, c.callee.data.member.name);
        return methodRaises(self, t);
    }
    // The monomorphizer rewrote a function's callee to its specialization.
    if (c.callee.kind == .identifier) return funcRaises(self, c.callee.data.identifier.name);
    return false;
}

/// True if the function instance with this mangled name can raise.
pub fn funcRaises(self: *Codegen, mangled: []const u8) bool {
    const set = self.raise_funcs orelse return false;
    if (!set.contains(mangled)) return false;
    // Una función `extern:`/`js:` se emite como la llamada a su símbolo, no
    // con su cuerpo Python de respaldo: no lanza.
    for (self.m.instances.items) |inst| {
        if (!std.mem.eql(u8, inst.mangled_name, mangled)) continue;
        if (self.m.funcs.get(inst.base_name)) |fnode| {
            if (fnode.kind == .function_def and codegen.externSymbol(fnode.data.function_def) != null) return false;
        }
        break;
    }
    return true;
}

/// True if the method instance with this mangled name can raise.
/// Whether reading `name` from a dynamic value may run a @property getter
/// that raises (some class's property of that name).
pub fn dynPropRaises(self: *Codegen, name: []const u8) bool {
    for (self.m.class_order.items) |cn| {
        if (!self.m.isProperty(cn, name)) continue;
        if (methodRaises(self, std.fmt.allocPrint(self.arena, "{s}_{s}", .{ cn, name }) catch continue)) return true;
    }
    return false;
}
pub fn methodRaises(self: *Codegen, mangled: []const u8) bool {
    const set = self.raise_methods orelse return false;
    return set.contains(mangled);
}

/// Whether `setattr(o, ...)` or `o.name = v` with `o` dynamic can raise from
/// the `__setattr__` of a class of the program, which the store calls when
/// it runs (`__zy_setattr_try`): one of `methods` (the methods that raise).
pub fn dynSetattrRaises(self: *Codegen, methods: *const std.StringHashMap(void)) CodegenError!bool {
    for (self.m.class_order.items) |cn| if (self.classDefinesDunder(cn, "__setattr__")) {
        if (methods.contains(try std.fmt.allocPrint(self.arena, "{s}___setattr__", .{cn}))) return true;
    };
    return false;
}

/// How a store by name on an object is emitted (`_try` and its wrapper):
/// on a dynamic value whose class's `__setattr__` can raise, wherever the
/// program catches something; else for its AttributeError.
/// (`props`: through the class's properties and descriptors; all but the
/// store into the object's own dict, `__zy_dictsetattr`.)
pub fn wrapForSetattr(self: *Codegen, target: ?*types.Type, raw: bool, props: bool) CodegenError!?RaiseWrap {
    if (!raw) if (target) |t| if (t.kind == .dynamic or (t.kind == .optional and t.elem != null and t.elem.?.kind == .dynamic)) if (self.raise_methods) |rm| {
        if (try dynSetattrRaises(self, rm)) if (try wrapForAny(self)) |w| return w;
    };
    if (props) if (target) |t| if (self.raise_methods) |rm| if (propSetterRaises(self, t, rm)) if (try wrapForAny(self)) |w| return w;
    return wrapFor(self, "AttributeError");
}

/// Whether `setattr(o, name, v)` on `o` (an object, a dynamic value) may go
/// through a property's setter by name that can raise (a descriptor's
/// `__set__` that validates, classes.zig `__zy_setprop_try`).
pub fn propSetterRaises(self: *Codegen, t: *const types.Type, methods: *const std.StringHashMap(void)) bool {
    if (t.kind != .dynamic and t.kind != .instance) return false;
    for (self.m.methods.items) |mi| {
        if (!mi.is_setter or mi.params.len != 2 or mi.params[1].ty.kind != .dynamic) continue;
        if (t.kind == .instance and !std.mem.eql(u8, mi.class_name, t.class_name)) continue;
        if (methods.contains(mi.mangled_name)) return true;
    }
    return false;
}

// ===================== registry emission =====================

/// Emit `__zy_user_exc_name` and `__zy_user_exc_parent` for user-defined
/// exception classes, and assign each a stable runtime id (>= 1000). Must run
/// before the prelude references them (they are referenced lazily, so emitting
/// after the prelude is fine as long as it is at module scope). Populates
/// `self.exc_ids`.
pub fn emitUserExcRegistry(self: *Codegen, ids: *std.StringHashMap(u32)) CodegenError!void {
    var next_id: u32 = 1000;
    // Assign ids in class declaration order for determinism.
    for (self.m.class_order.items) |cn| {
        if (isBuiltinExc(cn)) continue;
        if (isExceptionClass(self, cn)) {
            try ids.put(cn, next_id);
            next_id += 1;
        }
    }

    // __zy_exc_any: the exception being handled as a dynamic value (the
    // object itself for a class of the program); __zy_exc_any_of, that of
    // one of `__zy_handling` (`sys.exception()`).
    try self.ws("fn __zy_exc_any() ZyAny {\n    return __zy_exc_any_of(&__zy_exc);\n}\n\n");
    try self.ws("fn __zy_exc_any_of(x: *ZyExc) ZyAny {\n");
    var itx = ids.iterator();
    while (itx.next()) |e| {
        try self.w("    if (x.obj != null and x.obj_id == {d}) return ZyAny.from(__zy_uexc_link(@as(*{s}, @ptrCast(@alignCast(x.obj.?))), __zy_exc_val_of(x)));\n", .{ e.value_ptr.*, e.key_ptr.* });
    }
    try self.ws("    return ZyAny.from(__zy_exc_val_of(x));\n}\n\n");
    // __zy_excval_obj: the object behind a caught exception value, when it
    // is an instance of a class of the program.
    try self.ws("fn __zy_excval_obj(e: __ZyExcVal) ?ZyAny {\n");
    try self.ws("    _ = &e;\n");
    var ito = ids.iterator();
    while (ito.next()) |e| {
        try self.w("    if (e.obj != null and e.obj_id == {d}) return ZyAny.from(__zy_uexc_link(@as(*{s}, @ptrCast(@alignCast(e.obj.?))), e));\n", .{ e.value_ptr.*, e.key_ptr.* });
    }
    try self.ws("    return null;\n}\n\n");
    // __zy_user_exc_name: as the runtime's are (`json.JSONDecodeError`),
    // with the module of a class of one (`email.errors.HeaderParseError`,
    // the last line of its traceback); a class of the program's own
    // `__main__` without it.
    try self.ws("fn __zy_user_exc_name(id: u32) []const u8 {\n");
    try self.ws("    return switch (id) {\n");
    var it = ids.iterator();
    while (it.next()) |e| {
        const pm = self.m.classes.get(e.key_ptr.*).?.data.class_def.py_module;
        const own = pm.len == 0 or std.mem.eql(u8, pm, "__main__") or std.mem.eql(u8, pm, "builtins");
        try self.w("        {d} => \"{s}{s}{s}\",\n", .{ e.value_ptr.*, if (own) "" else pm, if (own) "" else ".", Codegen.displayName(e.key_ptr.*) });
    }
    try self.ws("        else => \"Exception\",\n");
    try self.ws("    };\n}\n\n");

    // __zy_user_exc_parent: resolve the parent id from the class's first base.
    try self.ws("fn __zy_user_exc_parent(id: u32) u32 {\n");
    try self.ws("    return switch (id) {\n");
    var it2 = ids.iterator();
    while (it2.next()) |e| {
        const cn = e.key_ptr.*;
        const cnode = self.m.classes.get(cn).?;
        const base = cnode.data.class_def.base;
        const parent_expr = if (base) |b| (excIdExpr(self, b) orelse "__ZY_EXCEPTION") else "__ZY_EXCEPTION";
        try self.w("        {d} => {s},\n", .{ e.value_ptr.*, parent_expr });
    }
    try self.ws("        else => __ZY_EXCEPTION,\n");
    try self.ws("    };\n}\n\n");
    // The other bases of a class with several (`class Z(Base,
    // ZeroDivisionError)`): `except` on any of them catches it.
    try self.ws("fn __zy_user_exc_extra(id: u32) []const u32 {\n    return switch (id) {\n");
    var it3 = ids.iterator();
    while (it3.next()) |e| {
        const cnode = self.m.classes.get(e.key_ptr.*).?;
        const bases = cnode.data.class_def.bases;
        if (bases.len < 2) continue;
        try self.w("        {d} => &[_]u32{{", .{e.value_ptr.*});
        for (bases[1..], 0..) |b, i| {
            if (i > 0) try self.ws(", ");
            try self.ws(excIdExpr(self, b) orelse "__ZY_EXCEPTION");
        }
        try self.ws("},\n");
    }
    try self.ws("        else => &[_]u32{},\n    };\n}\n\n");
}

// ===================== statement emission =====================

/// Emit a `raise` statement. Three forms:
///   raise                -> re-raise the current exception
///   raise Exc(msg)       -> set and propagate
///   raise Exc(msg) from C -> set with cause and propagate
pub fn emitRaise(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const r = node.data.raise_stmt;

    if (r.value == null) {
        // Bare re-raise: the exception being handled (`__zy_reraise_handled`;
        // in a generator's `except`, the one it saved).
        try self.writeIndent();
        if (self.gen_handler_depth > 0)
            try self.w("__zy_exc_reraise(self.__eval, \"{s}\", {d});\n", .{ self.src_file, node.line })
        else
            try self.ws("__zy_reraise_handled();\n");
        try emitPropagate(self, "__zy_exc.type_id", null);
        return;
    }

    const v = r.value.?;
    const id_expr = raiseTargetId(self, v) orelse "__ZY_EXCEPTION";

    // `raise E(...)` / `raise e` de una clase del usuario: la instancia se
    // guarda en el estado de la excepción para que `except E as e` pueda dar
    // el objeto y no solo su mensaje.
    if (try userExcInstance(self, v, scope)) |built| {
        const eid = built.id orelse id_expr;
        try self.writeIndent();
        try self.ws("{\n");
        self.indent += 1;
        try self.writeIndent();
        try self.w("const __eobj = {s};\n", .{built.ctor});
        if (r.cause) |cause| {
            const cc = try causeExprs(self, cause, scope);
            try self.writeIndent();
            try self.w("__zy_set_exc_from({s}, {s}, {s}, {s}, \"{s}\", {d});\n", .{ eid, built.msg, cc.id, cc.msg, self.src_file, node.line });
            try emitCauseVal(self, cause);
            try self.writeIndent();
            try self.w("__zy_exc.obj = @ptrCast(__eobj);\n", .{});
            try self.writeIndent();
            try self.w("__zy_exc.obj_id = {s};\n", .{eid});
        } else {
            try self.writeIndent();
            try self.w("__zy_set_exc_obj({s}, @ptrCast(__eobj), {s}, \"{s}\", {d});\n", .{ eid, built.msg, self.src_file, node.line });
        }
        // `e.args` as `super().__init__(a, b)` left them.
        try self.writeIndent();
        try self.ws("__zy_exc_obj_args(__eobj);\n");
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        try emitPropagate(self, eid, null);
        return;
    }

    // `raise e` de una excepción capturada (`except ValueError as e`, or one
    // a call gives, `raise _error(tok) from None`): la misma clase y los
    // mismos argumentos (and the cause `from` gives).
    if (self.typeOf(v)) |vt| if (vt.kind == .instance and std.mem.eql(u8, vt.class_name, "__ZyExcVal")) {
        try self.writeIndent();
        try self.ws("__zy_exc_reraise(");
        try self.emitExpr(v, scope);
        try self.w(", \"{s}\", {d});\n", .{ self.src_file, node.line });
        if (r.cause) |cause| try emitRaisedCause(self, cause, scope);
        try emitPropagate(self, "__zy_exc.type_id", null);
        return;
    };

    // `raise e` of an exception kept where None was first (`last = None` ...
    // `last = e`): that exception, or, None, Python's TypeError.
    if (self.typeOf(v)) |vt| if (vt.kind == .optional) if (vt.elem) |ve| if (ve.kind == .instance and std.mem.eql(u8, ve.class_name, "__ZyExcVal")) {
        try self.writeIndent();
        try self.ws("if (");
        try self.emitExpr(v, scope);
        try self.w(") |__rxv| __zy_exc_reraise(__rxv, \"{s}\", {d}) else __zy_set_exc(__ZY_TYPE_ERROR, \"exceptions must derive from BaseException\", \"{s}\", {d});\n", .{ self.src_file, node.line, self.src_file, node.line });
        if (r.cause) |cause| try emitRaisedCause(self, cause, scope);
        try emitPropagate(self, "__zy_exc.type_id", null);
        return;
    };

    // `raise v` with `v` a dynamic value (`raise error(msg)` with `error` a
    // class from a dict): what it is decides when it runs. (A value that is
    // no exception, `raise 5`, is the TypeError there.)
    if (self.typeOf(v)) |vt| if (switch (vt.kind) {
        .dynamic, .int, .float, .bool, .string, .bytes, .list, .tuple, .dict, .set => true,
        else => false,
    }) {
        try self.writeIndent();
        try self.ws("__zy_raise_dyn(ZyAny.from(");
        try self.emitExpr(v, scope);
        try self.w("), \"{s}\", {d});\n", .{ self.src_file, node.line });
        if (r.cause) |cause| try emitRaisedCause(self, cause, scope);
        try emitPropagate(self, "__zy_exc.type_id", null);
        return;
    };

    const msg_expr = try raiseMessageExpr(self, v, scope);

    // Set the global exception first, then propagate.
    try self.writeIndent();
    if (r.cause) |cause| {
        const cc = try causeExprs(self, cause, scope);
        try self.w("__zy_set_exc_from({s}, {s}, {s}, {s}, \"{s}\", {d});\n", .{ id_expr, msg_expr, cc.id, cc.msg, self.src_file, node.line });
        try emitCauseVal(self, cause);
    } else {
        try self.w("__zy_set_exc({s}, {s}, \"{s}\", {d});\n", .{ id_expr, msg_expr, self.src_file, node.line });
    }
    try emitRaiseArgs(self, v, id_expr, scope);
    try emitPropagate(self, id_expr, null);
}

/// Pone la excepción `v` (una clase o una instancia) como la de un `raise`,
/// sin saltar: lo usa `gen.throw(v)`, que la entrega al generador.
pub fn emitRaiseSet(self: *Codegen, v: *Node, scope: *Scope, line: usize) CodegenError!void {
    const id_expr = raiseTargetId(self, v) orelse "__ZY_EXCEPTION";
    if (try userExcInstance(self, v, scope)) |built| {
        const eid = built.id orelse id_expr;
        try self.writeIndent();
        try self.w("{{ const __eobj = {s}; __zy_set_exc_obj({s}, @ptrCast(__eobj), {s}, \"{s}\", {d}); __zy_exc_obj_args(__eobj); }}\n", .{ built.ctor, eid, built.msg, self.src_file, line });
        return;
    }
    if (self.typeOf(v)) |vt| if (vt.kind == .instance and std.mem.eql(u8, vt.class_name, "__ZyExcVal")) {
        try self.writeIndent();
        try self.ws("__zy_exc_reraise(");
        try self.emitExpr(v, scope);
        try self.w(", \"{s}\", {d});\n", .{ self.src_file, line });
        return;
    };
    const msg_expr = try raiseMessageExpr(self, v, scope);
    try self.writeIndent();
    try self.w("__zy_set_exc({s}, {s}, \"{s}\", {d});\n", .{ id_expr, msg_expr, self.src_file, line });
    try emitRaiseArgs(self, v, id_expr, scope);
}

/// El id y el mensaje de la causa de `raise X from c`. Una excepción
/// capturada (`except E as e: raise X from e`) los tiene en ejecución.
/// `raise v from cause` once `v` is the exception being raised: its cause
/// (`from None`: none, and no context shown), as `__zy_set_exc_from` sets it.
fn emitRaisedCause(self: *Codegen, cause: *Node, scope: *Scope) CodegenError!void {
    const cc = try causeExprs(self, cause, scope);
    try self.writeIndent();
    try self.w("__zy_exc_set_cause({s}, {s});\n", .{ cc.id, cc.msg });
    try emitCauseVal(self, cause);
}
/// `raise X from e` with `e` a variable holding an exception (a value, an
/// object of a class of the program, a dynamic value): the cause is that
/// object (its class, its arguments, its own chain; the exception being
/// handled itself when it is that one).
fn emitCauseVal(self: *Codegen, cause: *Node) CodegenError!void {
    if (cause.kind != .identifier) return;
    const t = self.typeOf(cause) orelse return;
    const ct = if (t.kind == .optional) (t.elem orelse return) else t;
    if (ct.kind != .instance and ct.kind != .dynamic) return;
    try self.writeIndent();
    try self.w("__zy_exc_cause_of({s});\n", .{try self.sanitizeIdent(cause.data.identifier.name)});
}
fn causeExprs(self: *Codegen, cause: *Node, scope: *Scope) CodegenError!struct { id: []const u8, msg: []const u8 } {
    if (cause.kind == .identifier) if (self.typeOf(cause)) |ct| if (ct.kind == .instance and std.mem.eql(u8, ct.class_name, "__ZyExcVal")) {
        const nm = try self.sanitizeIdent(cause.data.identifier.name);
        return .{
            .id = try std.fmt.allocPrint(self.arena, "{s}.type_id", .{nm}),
            .msg = try std.fmt.allocPrint(self.arena, "{s}.msg", .{nm}),
        };
    };
    if (cause.kind == .none_literal) return .{ .id = "0", .msg = "\"\"" };
    return .{ .id = raiseTargetId(self, cause) orelse "__ZY_EXCEPTION", .msg = try raiseMessageExpr(self, cause, scope) };
}

/// `raise E(a, b)` de una excepción del lenguaje: guarda `(a, b)` para
/// `e.args`, `str(e)` y `repr(e)`. Con un único texto basta el mensaje (la
/// tupla sale de él), salvo en `KeyError`, que muestra la clave con comillas.
/// Los argumentos se evalúan otra vez, así que solo se hace con expresiones
/// sin efectos.
fn emitRaiseArgs(self: *Codegen, v: *Node, id_expr: []const u8, scope: *Scope) CodegenError!void {
    if (v.kind != .call) return;
    const args = v.data.call.args;
    if (args.len == 0) return;
    for (args) |a| if (!pureArg(a)) return;
    if (args.len == 1 and !std.mem.eql(u8, id_expr, "__ZY_KEY_ERROR")) {
        if (self.typeOf(args[0])) |t| if (t.kind == .string) return;
    }
    try self.writeIndent();
    try self.ws("__zy_exc_set_args(.{ ");
    for (args, 0..) |a, i| {
        if (i > 0) try self.ws(", ");
        try self.emitExpr(a, scope);
    }
    try self.ws(" });\n");
    // Con varios argumentos, el mensaje (el que muestra el traceback) es
    // la tupla.
    if (args.len > 1) {
        try self.writeIndent();
        try self.ws("__zy_exc.msg = __zy_exc_val().__zy_str_m();\n");
    }
}

fn pureArg(n: *Node) bool {
    return switch (n.kind) {
        .int_literal, .float_literal, .string_literal, .bool_literal, .none_literal, .identifier => true,
        .unary_op => pureArg(n.data.unary_op.operand),
        .binary_op => pureArg(n.data.binary_op.left) and pureArg(n.data.binary_op.right),
        .member => pureArg(n.data.member.target),
        .list => blk: {
            for (n.data.list.elements) |e| if (!pureArg(e)) break :blk false;
            break :blk true;
        },
        .tuple => blk: {
            for (n.data.tuple.elements) |e| if (!pureArg(e)) break :blk false;
            break :blk true;
        },
        else => false,
    };
}

/// Emit the control transfer for a raised/propagating exception: if inside a
/// `try` protected region, set its flag/id and break to the body label;
/// otherwise return `error.ZyRaise` from the current function.
pub fn emitPropagate(self: *Codegen, id_expr: []const u8, _: ?u8) CodegenError!void {
    if (self.cur_try_label) |label| {
        try self.writeIndent();
        try self.w("{s} = true;\n", .{self.cur_try_flag.?});
        try self.writeIndent();
        try self.w("{s} = {s};\n", .{ self.cur_try_id.?, "__zy_exc.type_id" });
        _ = id_expr;
        try self.writeIndent();
        try self.w("break :{s};\n", .{label});
    } else if (!self.cur_can_raise) {
        // Nowhere to send it (a closure's `call`, a function that returns a
        // plain value): it ends the program with its traceback.
        try self.writeIndent();
        try self.ws("__zy_unhandled();\n");
    } else {
        try self.writeIndent();
        try self.ws("return error.ZyRaise;\n");
    }
}

/// Resolve the exception type id for the value of a `raise` (a constructor call
/// `Exc(...)` or a bare class name `Exc`).
fn raiseTargetId(self: *Codegen, v: *Node) ?[]const u8 {
    if (v.kind == .call and v.data.call.callee.kind == .identifier) {
        return excIdExpr(self, v.data.call.callee.data.identifier.name);
    }
    if (v.kind == .identifier) {
        return excIdExpr(self, v.data.identifier.name);
    }
    return null;
}

/// Cuando el manejador nombra una sola clase del usuario **sin subclases**, el
/// objeto guardado en `__zy_exc.obj` es necesariamente de esa clase exacta, y
/// `except E as e` puede recuperarlo como instancia.
///
/// La condición de "sin subclases" no es una comodidad: un struct de Zig no
/// garantiza el orden de sus campos, así que ver un puntero a la subclase como
/// puntero a la base sería leer basura. Con subclases en juego se conserva el
/// enlace al mensaje, que degrada con un error de compilación —ruidoso— y no en
/// silencio.

/// Para `raise E(args)` con `E` una clase del usuario: la expresión que
/// construye la instancia y la que saca su mensaje. El mensaje sale del campo
/// `__zy_msg` cuando la clase lo tiene (lo puso `super().__init__`), y si no,
/// del primer argumento, como Python.
fn userExcInstance(self: *Codegen, v: *Node, scope: *Scope) CodegenError!?struct { ctor: []const u8, msg: []const u8, id: ?[]const u8 } {
    var cname: []const u8 = undefined;
    var id_override: ?[]const u8 = null;
    if (v.kind == .call and v.data.call.callee.kind == .identifier) {
        cname = v.data.call.callee.data.identifier.name;
    } else if (v.kind == .identifier) {
        // `raise e`, con `e` una variable que ya guarda la instancia: la clase
        // sale del tipo de la variable, no del nombre.
        const vt = scope.lookup(v.data.identifier.name) orelse return null;
        if (vt.kind != .instance) return null;
        cname = vt.class_name;
        id_override = excIdExpr(self, cname) orelse return null;
    } else if (v.kind == .call) {
        // `raise self.err(...)`: a call that returns the exception object.
        const vt = self.typeOf(v) orelse return null;
        if (vt.kind != .instance or vt.is_class_ref) return null;
        cname = vt.class_name;
        id_override = excIdExpr(self, cname) orelse return null;
    } else return null;
    if (!self.m.classes.contains(cname)) return null;
    const is_ctor = v.kind == .call and v.data.call.callee.kind == .identifier;

    const saved = self.out;
    self.out = std.ArrayList(u8).empty;
    try self.emitExpr(v, scope);
    const ctor_src = self.out.items;
    self.out = saved;

    const has_msg = blk: {
        const fm = self.m.class_fields.get(cname) orelse break :blk false;
        break :blk fm.get("__zy_msg") != null;
    };
    const msg_src = if (has_msg)
        "__eobj.__zy_msg"
    else if (is_ctor and v.data.call.args.len >= 1) blk: {
        const saved2 = self.out;
        self.out = std.ArrayList(u8).empty;
        const aty = self.typeOf(v.data.call.args[0]);
        if (aty != null and aty.?.kind == .string) {
            try self.emitExpr(v.data.call.args[0], scope);
        } else {
            try self.ws("__zy_str(");
            try self.emitExpr(v.data.call.args[0], scope);
            try self.ws(")");
        }
        const m = self.out.items;
        self.out = saved2;
        break :blk m;
    } else "\"\"";

    return .{ .ctor = ctor_src, .msg = try std.fmt.allocPrint(self.arena, "__zy_uexc_msg(__eobj, {s})", .{msg_src}), .id = id_override };
}

/// Build the Zig expression for the exception message string. `Exc("msg")`
/// uses the first string argument; otherwise an empty string.
pub fn raiseMessageExpr(self: *Codegen, v: *Node, scope: *Scope) CodegenError![]const u8 {
    // Si la clase guarda su mensaje (porque su `__init__` llama a
    // `super().__init__(...)`), hay que construir el objeto y leerlo de ahí: el
    // mensaje puede no ser el primer argumento, sino algo calculado.
    if (v.kind == .call and v.data.call.callee.kind == .identifier) {
        const cname = v.data.call.callee.data.identifier.name;
        if (self.m.class_fields.get(cname)) |fm| {
            if (fm.get("__zy_msg") != null) {
                const saved = self.out;
                self.out = std.ArrayList(u8).empty;
                try self.ws("blk_msg: { const __eo = ");
                try self.emitExpr(v, scope);
                try self.ws("; break :blk_msg __eo.__zy_msg; }");
                const src = self.out.items;
                self.out = saved;
                return src;
            }
        }
    }
    if (v.kind == .call and v.data.call.args.len >= 1) {
        const arg = v.data.call.args[0];
        const aty = self.typeOf(arg);
        // Save current output, emit the arg into a temp buffer.
        const saved = self.out;
        self.out = std.ArrayList(u8).empty;
        if (aty != null and aty.?.kind == .string) {
            try self.emitExpr(arg, scope);
        } else {
            // Coerce non-string message to its str() form at runtime.
            try self.ws("__zy_str(");
            try self.emitExpr(arg, scope);
            try self.ws(")");
        }
        const expr_src = self.out.items;
        self.out = saved;
        return expr_src;
    }
    return "\"\"";
}

/// ¿El cuerpo contiene un `return`/`break`/`continue`? Un `defer` de Zig no los
/// admite, así que un `finally` así se sigue emitiendo al final (con la
/// limitación conocida de que un `return` dentro del `try` se lo salta).
fn blockHasControlFlow(body: []const *Node) bool {
    for (body) |st| {
        switch (st.kind) {
            // A `raise` (or a `try` that re-raises what its handlers do not
            // take) leaves with an error, which a `defer` cannot either.
            .return_stmt, .break_stmt, .continue_stmt, .raise_stmt => return true,
            .if_stmt => {
                if (blockHasControlFlow(st.data.if_stmt.then_body)) return true;
                if (st.data.if_stmt.else_body) |eb| if (blockHasControlFlow(eb)) return true;
            },
            .while_stmt => if (blockHasControlFlow(st.data.while_stmt.body)) return true,
            .for_stmt => if (blockHasControlFlow(st.data.for_stmt.body)) return true,
            .with_stmt => if (blockHasControlFlow(st.data.with_stmt.body)) return true,
            .try_stmt => {
                const t2 = st.data.try_stmt;
                if (t2.handlers.len > 0) return true;
                if (blockHasControlFlow(t2.body)) return true;
                if (t2.orelse_body) |ob| if (blockHasControlFlow(ob)) return true;
                if (t2.finally_body) |fb| if (blockHasControlFlow(fb)) return true;
            },
            else => {},
        }
    }
    return false;
}

/// A `finally` run while an exception goes through it: that exception is
/// the one being handled there (`sys.exc_info()`, the `__context__` of one
/// raised in it, what a bare `raise` re-raises), as in Python.
fn emitFinallyRaising(self: *Codegen, fin: []*Node, scope: *Scope) CodegenError!void {
    try self.writeIndent();
    try self.ws("{\n");
    self.indent += 1;
    try self.writeIndent();
    try self.ws("__zy_exc_enter(); defer __zy_exc_leave();\n");
    try stmts.emitBlock(self, fin, scope);
    self.indent -= 1;
    try self.writeIndent();
    try self.ws("}\n");
}

/// Emit a full `try / except* / else / finally`. The protected body and the
/// `else` run inside an inner error-returning block; `error.ZyRaise` is caught
/// and dispatched to the first matching handler. `finally` always runs.
pub fn emitTry(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    try emitTryInner(self, node, scope);
}

fn emitTryInner(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const t = node.data.try_stmt;
    const fin = t.finally_body;

    // If the protected body cannot raise, there is no exception to catch:
    // emit the body, then else (always runs), then finally, with no machinery.
    // La misma pregunta que el análisis, en el mismo contexto: si esta función
    // está en la zona donde las operaciones integradas lanzan de verdad.
    const saved_live = self.analysis_exc_live;
    self.analysis_exc_live = self.cur_exc_live;
    const body_raises = try bodyCanRaise(self, t.body, self.raise_funcs.?, self.raise_methods.?);
    self.analysis_exc_live = saved_live;

    if (!body_raises) {
        try self.writeIndent();
        try self.ws("{\n");
        self.indent += 1;
        // `finally` como `defer`: así se ejecuta también cuando el cuerpo hace
        // `return`, que es lo que Python promete y lo que antes se saltaba.
        // (A `finally` that can raise cannot be a `defer`: what it raises
        // has to go up.)
        const fin_raises = if (fin) |fb| try bodyCanRaise(self, fb, self.raise_funcs.?, self.raise_methods.?) else false;
        const deferred_fast = fin != null and !blockHasControlFlow(fin.?) and !fin_raises;
        if (deferred_fast) {
            try self.writeIndent();
            try self.ws("defer {\n");
            self.indent += 1;
            var ds = Scope.initChild(self.arena, scope);
            try emitDeferredFinally(self, fin.?, &ds);
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("}\n");
        }
        // (A `return` in the body runs a `finally` that is no `defer` first.)
        const pushed_fast = fin != null and !deferred_fast;
        if (pushed_fast) try self.pending_finally.append(self.arena, fin.?);
        var bs = Scope.initChild(self.arena, scope);
        try stmts.emitBlock(self, t.body, &bs);
        if (t.orelse_body) |ob| {
            var es = Scope.initChild(self.arena, scope);
            try stmts.emitBlock(self, ob, &es);
        }
        if (pushed_fast) _ = self.pending_finally.pop();
        if (fin) |fb| {
            if (!deferred_fast) {
                var fs = Scope.initChild(self.arena, scope);
                try stmts.emitBlock(self, fb, &fs);
            }
        }
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        return;
    }

    const n = self.tmp_counter;
    self.tmp_counter += 1;

    try self.writeIndent();
    try self.ws("{\n");
    self.indent += 1;

    // `finally` como `defer`: cubre la salida normal, el `return` dentro del
    // `try` o de un handler, y la repropagación. Sin esto, un `return` en el
    // cuerpo se saltaba el `finally`.
    const fin_raises2 = if (fin) |fb| try bodyCanRaise(self, fb, self.raise_funcs.?, self.raise_methods.?) else false;
    const deferred = fin != null and !blockHasControlFlow(fin.?) and !fin_raises2;
    if (deferred) {
        try self.writeIndent();
        try self.ws("defer {\n");
        self.indent += 1;
        var ds = Scope.initChild(self.arena, scope);
        try emitDeferredFinally(self, fin.?, &ds);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
    }

    // The protected region is wrapped in a labeled block returning an error
    // union value, so a raise inside it (or a propagated `try` on a call)
    // surfaces as `error.ZyRaise` we can catch. We model it as a nested block
    // assigned through a `catch`.
    //
    //   const __try_caught_N: ?u32 = blk: {
    //       <body>           // may `return error.ZyRaise` -> caught below via
    //       break :blk null; // no exception
    //   } catch |_| __zy_exc.type_id;  // exception id stored globally
    //
    // But `return` inside body must exit the *function*, not the block. To keep
    // `return`/`break`/`continue` working, we instead use a Zig `errdefer`-free
    // approach: emit the body guarded so raises set a flag. We use a helper
    // boolean and a labeled block around just the raising calls is not feasible
    // generically; instead we lower the body directly and rely on `try` having
    // been converted to a labeled-break by wrapping the body in a function-like
    // capture. Simplest robust form: run body in a separate `did_raise` capture.
    const caught = try std.fmt.allocPrint(self.arena, "__exc_id_{d}", .{n});
    const flag = try std.fmt.allocPrint(self.arena, "__raised_{d}", .{n});

    try self.writeIndent();
    try self.w("var {s}: bool = false;\n", .{flag});
    try self.writeIndent();
    try self.w("_ = &{s};\n", .{flag});
    try self.writeIndent();
    try self.w("var {s}: u32 = 0;\n", .{caught});
    // The id local is mutated on the raise/propagate path and read by handler
    // dispatch; mark it used so a handler-less try/finally does not warn.
    try self.writeIndent();
    try self.w("_ = &{s};\n", .{caught});

    // Protected body: lower inside a labeled block. A `raise`/propagating call
    // inside is emitted as `{ set; break :body; }` via cur try-context.
    const saved_try_flag = self.cur_try_flag;
    const saved_try_id = self.cur_try_id;
    const saved_try_label = self.cur_try_label;
    const body_label = try std.fmt.allocPrint(self.arena, "__tryb_{d}", .{n});
    self.cur_try_flag = flag;
    self.cur_try_id = caught;
    self.cur_try_label = body_label;

    // (A `return` in the body, the `else` or a handler runs a `finally`
    // that is no `defer` first.)
    const pushed = fin != null and !deferred;
    if (pushed) try self.pending_finally.append(self.arena, fin.?);
    var popped = false;
    try self.writeIndent();
    try self.w("{s}: {{\n", .{body_label});
    const body_start = self.out.items.len;
    self.indent += 1;
    var bscope = Scope.initChild(self.arena, scope);
    try stmts.emitBlock(self, t.body, &bscope);
    self.indent -= 1;
    // Nothing in the body can leave it early (the call that could raise was
    // emitted another way): Zig still wants the label used.
    {
        const brk = try std.fmt.allocPrint(self.arena, "break :{s}", .{body_label});
        if (std.mem.indexOf(u8, self.out.items[body_start..], brk) == null) {
            const ins = try std.fmt.allocPrint(self.arena, "if (false) break :{s};\n", .{body_label});
            try self.out.insertSlice(self.arena, body_start, ins);
        }
    }
    try self.writeIndent();
    try self.ws("}\n");

    // restore try-context so handler bodies are not themselves treated as the
    // protected region.
    self.cur_try_flag = saved_try_flag;
    self.cur_try_id = saved_try_id;
    self.cur_try_label = saved_try_label;

    // else: runs only when no exception was raised.
    if (t.orelse_body) |ob| {
        try self.writeIndent();
        try self.w("if (!{s}) {{\n", .{flag});
        self.indent += 1;
        var es = Scope.initChild(self.arena, scope);
        try stmts.emitBlock(self, ob, &es);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
    }

    // Handler dispatch. For each handler, test the stored id against its types.
    if (t.handlers.len > 0) {
        try self.writeIndent();
        try self.w("if ({s}) {{\n", .{flag});
        self.indent += 1;

        // Wrap handler chain in a `handled` flag so an unmatched exception can
        // re-propagate after finally.
        const handled = try std.fmt.allocPrint(self.arena, "__handled_{d}", .{n});
        try self.writeIndent();
        try self.w("var {s}: bool = false;\n", .{handled});

        // A `finally` that is no `defer`: what a handler raises (`raise`,
        // a call that raises) runs it before going on, as Python does; the
        // handlers go in a block of their own that the raise leaves.
        const h_label: ?[]const u8 = if (pushed) try std.fmt.allocPrint(self.arena, "__tryh_{d}", .{n}) else null;
        const h_flag = try std.fmt.allocPrint(self.arena, "__hraised_{d}", .{n});
        const h_caught = try std.fmt.allocPrint(self.arena, "__hexc_id_{d}", .{n});
        if (h_label) |hl| {
            try self.writeIndent();
            try self.w("var {s}: bool = false;\n", .{h_flag});
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{h_flag});
            try self.writeIndent();
            try self.w("var {s}: u32 = 0;\n", .{h_caught});
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{h_caught});
            try self.writeIndent();
            try self.w("{s}: {{\n", .{hl});
            self.indent += 1;
            self.cur_try_flag = h_flag;
            self.cur_try_id = h_caught;
            self.cur_try_label = hl;
        }

        for (t.handlers, 0..) |h, hi| {
            try self.writeIndent();
            if (hi > 0) try self.ws("else ");
            if (h.types.len == 0) {
                // bare `except:` matches anything
                try self.w("if (!{s}) {{\n", .{handled});
            } else {
                try self.ws("if (");
                try self.w("!{s} and (", .{handled});
                for (h.types, 0..) |tn, ti| {
                    if (ti > 0) try self.ws(" or ");
                    // A name that is no class known here (an alias, a
                    // parameter holding one): the caught exception against
                    // its value when it runs, never anything it raises.
                    const ide = excIdExpr(self, tn) orelse {
                        const typed: ?*Node = if (h.type_nodes.len == h.types.len) excbind.handlerValueNode(h.type_nodes[ti], scope) else null;
                        // A name bound nowhere (`except termios.error` after
                        // a failed `import termios`): evaluating it fails, so
                        // the handler never takes the exception.
                        if (typed == null) {
                            const base = if (std.mem.indexOfScalar(u8, tn, '.')) |d| tn[0..d] else tn;
                            if (scope.lookup(base) == null and !self.m.module_names.contains(base) and
                                !self.m.funcs.contains(base) and !self.m.classes.contains(base) and
                                !(if (self.zig_globals) |g| g.contains(base) else false) and
                                // (Nor one a closure captures: `exc` of the
                                // decorator around it.)
                                !(if (self.cur_captures) |c| c.contains(base) else false))
                            {
                                try self.ws("false");
                                continue;
                            }
                        }
                        try self.w("__zy_exc_matches_value({s}, ", .{caught});
                        try self.emitExpr(typed orelse try handlerValue(self, tn), scope);
                        try self.ws(")");
                        continue;
                    };
                    try self.w("__zy_exc_isa({s}, {s})", .{ caught, ide });
                }
                try self.ws(")) {\n");
            }
            self.indent += 1;
            try self.writeIndent();
            try self.w("{s} = true;\n", .{handled});
            // While the handler runs, an exception raised gets this one as its
            // `__context__` (Python's implicit chaining).
            try self.writeIndent();
            try self.ws("__zy_exc_enter(); defer __zy_exc_leave();\n");

            var hscope = Scope.initChild(self.arena, scope);
            // Bind `except ... as name`: expose name as the message string.
            const saved_cap = self.cur_handler_capture;
            // Si el nombre ya existe fuera (`o, e = ...` y luego `except X as
            // e`), dentro del manejador es otro identificador de Zig.
            var saved_alias: ?std.StringHashMap([]const u8) = null;
            if (h.name) |nm| {
                // (A Zig keyword, `error`, is spelled `@"error"`.)
                var decl: []const u8 = try self.sanitizeIdent(nm);
                if (scope.lookup(nm) != null or self.m.funcs.contains(nm) or self.m.classes.contains(nm)) {
                    saved_alias = try self.snapshotAliases();
                    decl = try self.freshName(nm);
                    try self.name_alias.put(nm, decl);
                }
                if (excbind.exactHandlerClass(h.types, &self.m.classes, self.arena)) |cls| {
                    // La instancia lanzada: `e` es el objeto, no su mensaje,
                    // así que `e.campo` y guardarlo en una lista funcionan.
                    try self.writeIndent();
                    try self.w("const {s}: *{s} = __zy_uexc_link(@as(*{s}, @ptrCast(@alignCast(__zy_exc.obj.?))), __zy_exc_val());\n", .{ decl, cls, cls });
                    try hscope.put(nm, try self.store.mkInstance(cls));
                } else if (excbind.userHandlerHierarchy(h.types, &self.m.classes, self.arena)) {
                    // An object of the class or of a subclass: itself.
                    try self.writeIndent();
                    try self.w("const {s} = __zy_exc_any();\n", .{decl});
                    try hscope.put(nm, try self.store.mkDynamic());
                } else {
                    try self.writeIndent();
                    try self.w("const {s} = __zy_exc_val();\n", .{decl});
                    try hscope.put(nm, try self.store.mkInstance("__ZyExcVal"));
                }
                self.cur_handler_capture = nm;
                try self.writeIndent();
                try self.w("_ = &{s};\n", .{decl});
            }
            try stmts.emitBlock(self, h.body, &hscope);
            if (saved_alias) |sa| self.restoreAliases(sa);
            self.cur_handler_capture = saved_cap;
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("}\n");
        }
        if (pushed and !popped) {
            _ = self.pending_finally.pop();
            popped = true;
        }
        if (h_label) |hl| {
            try self.writeIndent();
            try self.w("if (false) break :{s};\n", .{hl});
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("}\n");
            self.cur_try_flag = saved_try_flag;
            self.cur_try_id = saved_try_id;
            self.cur_try_label = saved_try_label;
            // Raised in a handler: the `finally`, then on.
            try self.writeIndent();
            try self.w("if ({s}) {{\n", .{h_flag});
            self.indent += 1;
            var hfs = Scope.initChild(self.arena, scope);
            try emitFinallyRaising(self, fin.?, &hfs);
            try emitRepropagate(self, h_caught);
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("}\n");
        }

        // Unmatched: re-propagate after running finally.
        try self.writeIndent();
        try self.w("if (!{s}) {{\n", .{handled});
        self.indent += 1;
        if (fin) |fb| {
            if (!deferred) {
                var fs = Scope.initChild(self.arena, scope);
                try emitFinallyRaising(self, fb, &fs);
            }
        }
        try emitRepropagate(self, caught);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");

        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
    } else if (fin != null) {
        if (pushed and !popped) {
            _ = self.pending_finally.pop();
            popped = true;
        }
        // try/finally with no handler: if raised, run finally then re-propagate.
        try self.writeIndent();
        try self.w("if ({s}) {{\n", .{flag});
        self.indent += 1;
        if (!deferred) {
            var fs2 = Scope.initChild(self.arena, scope);
            try emitFinallyRaising(self, fin.?, &fs2);
        }
        try emitRepropagate(self, caught);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
    }

    if (pushed and !popped) _ = self.pending_finally.pop();
    // finally on the normal (non-re-propagating) path.
    if (fin) |fb| {
        if (!deferred) {
            var fs = Scope.initChild(self.arena, scope);
            try stmts.emitBlock(self, fb, &fs);
        }
    }

    self.indent -= 1;
    try self.writeIndent();
    try self.ws("}\n");
}

/// Una excepción que un `try` no trata sigue su camino: al `try` que lo
/// rodea en la misma función (su etiqueta), o fuera de la función.
fn emitRepropagate(self: *Codegen, caught: []const u8) CodegenError!void {
    try self.writeIndent();
    if (self.cur_try_label) |outer| {
        try self.w("{s} = true; {s} = {s}; break :{s};\n", .{ self.cur_try_flag.?, self.cur_try_id.?, caught, outer });
    } else if (!self.cur_can_raise) {
        // Nothing outside catches what `except Exception` lets through
        // (`KeyboardInterrupt`, `SystemExit`): it ends the program, with its
        // traceback, as in CPython.
        try self.ws("__zy_unhandled();\n");
    } else {
        try self.ws("return error.ZyRaise;\n");
    }
}

/// Emit a `match`/`case`. Lowers to an if/else-if chain comparing the subject
/// against each case pattern. Supports literal patterns, capture patterns
/// (`case name:` binds), the wildcard `case _:`, and an optional `if` guard.
pub fn emitMatch(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const m = node.data.match_stmt;
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    const subj = try std.fmt.allocPrint(self.arena, "__match_{d}", .{n});

    try self.writeIndent();
    try self.ws("{\n");
    self.indent += 1;

    const sty = self.typeOf(m.subject) orelse try self.store.mkUnknown();
    try self.writeIndent();
    const tn = try self.declTypeName(sty, null);
    try self.w("const {s}: {s} = ", .{ subj, tn });
    // A boxed-int subject backed by a promoted native i128 accumulator must be
    // boxed to match the declared ZyInt type (mirrors return handling).
    if (sty.kind == .int and sty.int.boxed and self.exprIsNativeI128(m.subject)) {
        try self.ws("__zy_zint(");
        try self.emitAsI128(m.subject, scope);
        try self.ws(")");
    } else {
        try self.emitExpr(m.subject, scope);
    }
    try self.ws(";\n");
    // The subject is read by every literal-pattern test and by capture binds.
    // If no case actually references it (e.g. a lone `case _:`), discard it.
    var subj_used = false;
    for (m.cases) |c| {
        if (!c.is_wildcard) subj_used = true;
        if (c.capture_name != null and !std.mem.eql(u8, c.capture_name.?, "_")) subj_used = true;
    }
    if (!subj_used) {
        try self.writeIndent();
        try self.w("_ = {s};\n", .{subj});
    }

    // A `matched` flag makes every case self-contained, so a case with a
    // capture binding can declare it before evaluating its own guard.
    const matched = try std.fmt.allocPrint(self.arena, "__matched_{d}", .{n});
    try self.writeIndent();
    try self.w("var {s}: bool = false;\n", .{matched});
    try self.writeIndent();
    try self.w("_ = &{s};\n", .{matched});

    for (m.cases) |c| {
        try self.writeIndent();
        try self.w("if (!{s}) {{\n", .{matched});
        self.indent += 1;
        var cs = Scope.initChild(self.arena, scope);

        const has_capture = c.capture_name != null and !std.mem.eql(u8, c.capture_name.?, "_");
        // Bind the capture name (to the subject) so the guard and body can use it.
        if (has_capture) {
            const cap = c.capture_name.?;
            try self.writeIndent();
            try self.w("const {s} = {s};\n", .{ cap, subj });
            try cs.put(cap, sty);
            const used_in_guard = if (c.guard) |g| self.exprUsesName(g, cap) else false;
            if (!used_in_guard and !self.blockUsesName(c.body, cap)) {
                try self.writeIndent();
                try self.w("_ = {s};\n", .{cap});
            }
        }

        // Structural test: wildcard/bare-capture always match; literals compare.
        try self.writeIndent();
        try self.ws("if (");
        if (c.is_wildcard or has_capture) {
            try self.ws("true");
        } else {
            try emitPatternTest(self, subj, sty, c.pattern, &cs);
        }
        if (c.guard) |g| {
            try self.ws(" and (");
            try self.emitExpr(g, &cs);
            try self.ws(")");
        }
        try self.ws(") {\n");
        self.indent += 1;
        try self.writeIndent();
        try self.w("{s} = true;\n", .{matched});
        try stmts.emitBlock(self, c.body, &cs);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");

        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
    }

    // Exhaustiveness: a `match` with a catch-all case whose every arm ends in a
    // terminating statement (return/raise/break/continue) never falls through.
    // Emit `unreachable` so a value-returning function compiles (Zig cannot
    // otherwise prove the if-chain is exhaustive).
    var has_catch_all = false;
    var all_terminate = true;
    for (m.cases) |c| {
        const catch_all = c.guard == null and (c.is_wildcard or
            (c.capture_name != null and !std.mem.eql(u8, c.capture_name.?, "_")) or
            (c.is_wildcard));
        if (catch_all) has_catch_all = true;
        if (!blockTerminates(c.body)) all_terminate = false;
    }
    if (has_catch_all and all_terminate) {
        try self.writeIndent();
        try self.ws("unreachable;\n");
    }

    self.indent -= 1;
    try self.writeIndent();
    try self.ws("}\n");
}

/// True if a block's control flow always leaves it (its last statement is a
/// return/raise/break/continue, or an if/else where both sides terminate).
fn blockTerminates(body: []*Node) bool {
    if (body.len == 0) return false;
    const last = body[body.len - 1];
    return switch (last.kind) {
        .return_stmt, .raise_stmt, .break_stmt, .continue_stmt => true,
        .if_stmt => blk: {
            const i = last.data.if_stmt;
            if (i.else_body) |eb| {
                break :blk blockTerminates(i.then_body) and blockTerminates(eb);
            }
            break :blk false;
        },
        else => false,
    };
}

/// Emit a boolean test comparing `subj` against a literal/value pattern.
fn emitPatternTest(self: *Codegen, subj: []const u8, sty: *types.Type, pattern: *Node, scope: *Scope) CodegenError!void {
    switch (pattern.kind) {
        .int_literal, .float_literal, .bool_literal => {
            if (sty.kind == .int and sty.int.boxed) {
                try self.w("{s}.eq(", .{subj});
                try self.emitExpr(pattern, scope);
                try self.ws(")");
            } else {
                try self.w("{s} == ", .{subj});
                try self.emitExpr(pattern, scope);
            }
        },
        .string_literal => {
            try self.w("std.mem.eql(u8, {s}, ", .{subj});
            try self.emitExpr(pattern, scope);
            try self.ws(")");
        },
        .none_literal => {
            try self.w("{s} == null", .{subj});
        },
        else => {
            // Fallback: structural equality via runtime helper.
            if (sty.kind == .int and sty.int.boxed) {
                try self.w("{s}.eq(", .{subj});
                try self.emitExpr(pattern, scope);
                try self.ws(")");
            } else {
                try self.w("{s} == ", .{subj});
                try self.emitExpr(pattern, scope);
            }
        },
    }
}

/// Is `name` a specialized function (`zy_f_int`), the mangled name the
/// monomorphizer gave a direct call?
/// Whether `name` called is the compiler's own (an intrinsic `__zy_*`, what
/// `zython.lowlevel`'s `wrap` and `Ptr` become) or a builtin function, and
/// no variable: not a parameter of the specialization being analysed, nor
/// bound by its body or by the module.
fn isIntrinsicName(self: *Codegen, name: []const u8) bool {
    if (!std.mem.startsWith(u8, name, "__zy_") and !@import("../desugar/classes.zig").isBuiltinFn(name) and !@import("../pybuiltins.zig").has(name)) return false;
    for (self.cur_params) |p| if (std.mem.eql(u8, p.name, name)) return false;
    if (ast.bindsName(self.cur_body, name)) return false;
    if (self.m.module_scope) |ms| if (ms.lookup(name) != null) return false;
    return true;
}

fn isSpecializationName(self: *Codegen, name: []const u8) bool {
    if (self.m.instanceNamed(name) != null) return true;
    if (self.m.methodNamed(name) != null) return true;
    return stdlib.findSymbol(name) != null;
}

/// The type of an operand: a parameter's from the specialization being
/// analysed (the node may carry another one's), otherwise the node's.
fn operandType(self: *Codegen, n: *Node) ?*types.Type {
    if (n.kind == .identifier) for (self.cur_params) |p| if (std.mem.eql(u8, p.name, n.data.identifier.name)) return p.ty;
    return self.typeOf(n);
}

/// Do values of these types combine with this operator without TypeError?
fn opCombines(op: ast.BinOp, l: *types.Type, r: *types.Type) bool {
    if (l.isNumeric() and r.isNumeric()) return true;
    const seq = struct {
        fn f(t: *types.Type) bool {
            return t.kind == .string or t.kind == .list or t.kind == .tuple or t.kind == .bytes or t.kind == .bytearray;
        }
    }.f;
    return switch (op) {
        .add => seq(l) and l.kind == r.kind or (l.kind == .bytes or l.kind == .bytearray) and (r.kind == .bytes or r.kind == .bytearray),
        .mul => (seq(l) and (r.kind == .int or r.kind == .bool)) or (seq(r) and (l.kind == .int or l.kind == .bool)),
        .mod => l.kind == .string or l.kind == .bytes,
        .sub => (l.kind == .set and r.kind == .set) or (l.kind == .dict and r.kind == .dict),
        else => false,
    };
}
