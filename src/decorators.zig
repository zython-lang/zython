//! Decoradores de función y de clase, expandidos al compilar.
//!
//! `@d def f` es `f = d(f)`. En un compilador que especializa cada función
//! para los tipos con que se llama, la forma robusta de hacer eso no es
//! construir cierres genéricos en ejecución sino expandir el decorador, como
//! una macro, en el código que produciría:
//!
//!     def log(f):                         def __zy_orig_f(x):
//!         calls = 0                           return x * 2
//!         def w(*a, **k):          ──►    __zy_d1_calls = 0
//!             nonlocal calls              def f(x):
//!             calls += 1                      global __zy_d1_calls
//!             return f(*a, **k)               __zy_d1_calls += 1
//!         return w                            return __zy_orig_f(x)
//!
//!     @log
//!     def f(x): return x * 2
//!
//! El envoltorio toma la firma de la función que envuelve cuando recibe
//! `*args, **kwargs`, así que la llamada se especializa como cualquier otra.
//! El estado del decorador (variables que el envoltorio ve con `nonlocal`,
//! cachés) pasa a ser un global propio de cada función decorada, que es lo que
//! es en Python: uno por aplicación del decorador.
//!
//! Formas que cubre: el envoltorio (`def w(...): ...; return w`), el
//! decorador con argumentos (`@repeat(3)`: una fábrica que devuelve el
//! decorador), el de registro (`registry.append(f); return f`), varios
//! apilados, métodos, y los de la biblioteca estándar `functools.wraps`,
//! `functools.cache` / `lru_cache`, más los que no hacen nada al compilar
//! (`typing.override`, `final`...). Un decorador que no tenga ninguna de esas
//! formas es un error de compilación que lo dice, nunca un decorador que se
//! ignora.
const std = @import("std");
const ast = @import("ast.zig");
const clone = @import("ast/clone.zig");
const Node = ast.Node;

pub const Diag = struct { msg: []const u8, line: usize, col: usize, file: u16 };
pub var diag: ?Diag = null;

/// Decoradores que entiende el resto del compilador tal cual.
const kept = [_][]const u8{ "property", "staticmethod", "classmethod" };
/// Decoradores sin efecto en un programa compilado: se quitan.
const noops = [_][]const u8{ "override", "final", "overload", "no_type_check", "runtime_checkable", "abstractmethod", "total_ordering", "wraps", "update_wrapper", "unique", "verify" };
/// Memorización de la biblioteca estándar.
const caches = [_][]const u8{ "cache", "lru_cache" };

/// `return lambda *a: ...` at the end of a function (a decorator that
/// returns a lambda): the lambda as a function defined there,
/// `def __zy_lamN(*a): return ...` and `return __zy_lamN`, as a decorator's
/// wrapper is (its `__name__` stays `<lambda>`).
fn lambdaReturns(a: std.mem.Allocator, body: *[]*Node, n: *usize) !void {
    for (body.*) |st| if (st.kind == .function_def) try lambdaReturns(a, &st.data.function_def.body, n);
    if (body.len == 0) return;
    const last = body.*[body.len - 1];
    if (last.kind != .return_stmt) return;
    const v = last.data.return_stmt.value orelse return;
    if (v.kind != .lambda_expr) return;
    n.* += 1;
    const name = try std.fmt.allocPrint(a, "__zy_lam{d}", .{n.*});
    const ret = try a.create(Node);
    ret.* = .{ .kind = .return_stmt, .line = v.line, .col = v.col, .file = v.file, .data = .{ .return_stmt = .{ .value = v.data.lambda_expr.body } } };
    const fbody = try a.alloc(*Node, 1);
    fbody[0] = ret;
    const f = try a.create(Node);
    f.* = .{ .kind = .function_def, .line = v.line, .col = v.col, .file = v.file, .data = .{ .function_def = .{ .name = name, .params = v.data.lambda_expr.params, .body = fbody, .from_lambda = true } } };
    const id = try a.create(Node);
    id.* = .{ .kind = .identifier, .line = v.line, .col = v.col, .file = v.file, .data = .{ .identifier = .{ .name = name } } };
    last.data.return_stmt.value = id;
    const nb = try a.alloc(*Node, body.len + 1);
    @memcpy(nb[0 .. body.len - 1], body.*[0 .. body.len - 1]);
    nb[body.len - 1] = f;
    nb[body.len] = last;
    body.* = nb;
}

pub fn run(a: std.mem.Allocator, program: *Node) !void {
    var x = Expander{ .a = a, .funcs = std.StringHashMap(*Node).init(a) };
    {
        var lam_n: usize = 0;
        for (program.data.program.body) |st| if (st.kind == .function_def) try lambdaReturns(a, &st.data.function_def.body, &lam_n);
    }
    for (program.data.program.body) |st| {
        if (st.kind == .function_def) try x.funcs.put(st.data.function_def.name, st);
    }
    var out = std.ArrayList(*Node).empty;
    // What a class's decorators run, by class: placed where the module's
    // code ran the `class` statement (its marker, after its class
    // variables), not where the linked program declares the class.
    var pending = std.StringHashMap([]*Node).init(a);
    // And a decorated function's, by function: at its marker in its
    // module's code (`"\x00def:f"`); its definitions stay where they are.
    var pending_defs = std.StringHashMap([]*Node).init(a);
    for (program.data.program.body) |st| {
        switch (st.kind) {
            .function_def => if (st.data.function_def.decorators.len > 0) {
                const name = st.data.function_def.name;
                if (!hasMarker(program.data.program.body, "\x00def:", name)) {
                    try x.function(st, null, &out, &out);
                    continue;
                }
                var made = std.ArrayList(*Node).empty;
                try x.function(st, null, &made, &made);
                var runs = std.ArrayList(*Node).empty;
                for (made.items) |m| try (if (m.kind == .function_def) &out else &runs).append(a, m);
                try pending_defs.put(name, runs.items);
                continue;
            },
            .class_def => {
                var deco = std.ArrayList(*Node).empty;
                try x.class(st, &out, &deco);
                if (deco.items.len > 0) {
                    if (hasClassMarker(program.data.program.body, st.data.class_def.name))
                        try pending.put(st.data.class_def.name, deco.items)
                    else
                        try out.appendSlice(a, deco.items);
                }
                continue;
            },
            else => {},
        }
        try out.append(a, st);
        if (classMarkerName(st)) |cn| if (pending.fetchRemove(cn)) |kv| try out.appendSlice(a, kv.value);
    }
    // Each decorated function's statements where its marker is (the marker
    // goes away).
    if (pending_defs.count() > 0) {
        var placed = std.ArrayList(*Node).empty;
        for (out.items) |st| {
            if (markerName(st, "\x00def:")) |fname| {
                if (pending_defs.fetchRemove(fname)) |kv| try placed.appendSlice(a, kv.value);
                continue;
            }
            try placed.append(a, st);
        }
        // (One whose marker is gone: where its definition was.)
        var it = pending_defs.valueIterator();
        while (it.next()) |v| try placed.appendSlice(a, v.*);
        out = placed;
    }
    program.data.program.body = try out.toOwnedSlice(a);
    // Los que quedan dentro de funciones: `def` anidados decorados.
    for (program.data.program.body) |st| try x.nested(st);
    if (x.memos.items.len > 0) try cacheMethods(&x, program);
}

/// The class whose `class` statement ran at `st` (the linker's marker
/// `"\x00class:C"`), or null.
fn classMarkerName(st: *Node) ?[]const u8 {
    if (st.kind != .expr_stmt or st.data.expr_stmt.expr.kind != .string_literal) return null;
    const v = st.data.expr_stmt.expr.data.string_literal.value;
    const pre = "\x00class:";
    return if (std.mem.startsWith(u8, v, pre)) v[pre.len..] else null;
}
fn markerName(st: *Node, pre: []const u8) ?[]const u8 {
    if (st.kind != .expr_stmt or st.data.expr_stmt.expr.kind != .string_literal) return null;
    const v = st.data.expr_stmt.expr.data.string_literal.value;
    return if (std.mem.startsWith(u8, v, pre)) v[pre.len..] else null;
}
fn hasMarker(body: []*Node, pre: []const u8, name: []const u8) bool {
    for (body) |st| if (markerName(st, pre)) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}
fn hasClassMarker(body: []*Node, name: []const u8) bool {
    for (body) |st| if (classMarkerName(st)) |cn| if (std.mem.eql(u8, cn, name)) return true;
    return false;
}

/// `Color = Enum('Color', 'RED GREEN')` (the functional API, also with a
/// list of names, `(name, value)` pairs or a dict) as the class it makes,
/// and `globals().update(Color.__members__)` as one module name per member.
/// Before linking: the generated class names its base as written.
pub fn functionalEnums(a: std.mem.Allocator, program: *Node) !void {
    var out = std.ArrayList(*Node).empty;
    var members = std.StringHashMap([]const []const u8).init(a);
    var any = false;
    for (program.data.program.body) |st| {
        // A class enum: its members, for a later `globals().update`.
        if (st.kind == .class_def) {
            var names = std.ArrayList([]const u8).empty;
            for (st.data.class_def.class_attrs) |ca| {
                if (ca.kind != .assign or ca.data.assign.target_node != null) continue;
                const nm = ca.data.assign.target;
                if (nm.len == 0 or nm[0] == '_') continue;
                try names.append(a, nm);
            }
            try members.put(st.data.class_def.name, names.items);
        }
        if (st.kind == .expr_stmt) if (globalsUpdate(st.data.expr_stmt.expr)) |cls| if (members.get(cls)) |ms| {
            for (ms) |nm| {
                const mem = try mk(a, st, .member, .{ .member = .{ .target = try ident(a, st, cls), .name = nm } });
                try out.append(a, try assign(a, st, nm, mem));
            }
            any = true;
            continue;
        };
        if (st.kind == .assign and st.data.assign.target_node == null) if (try enumCallSource(a, st.data.assign.target, st.data.assign.value)) |src| {
            const nodes = parseSnippet(a, src.text) catch {
                try out.append(a, st);
                continue;
            };
            for (nodes) |n| {
                setPos(n, st);
                try out.append(a, n);
            }
            try members.put(st.data.assign.target, src.names);
            any = true;
            continue;
        };
        try out.append(a, st);
    }
    if (any) program.data.program.body = try out.toOwnedSlice(a);
}

/// `globals().update(C.__members__)`: `C`.
fn globalsUpdate(e: *Node) ?[]const u8 {
    if (e.kind != .call or e.data.call.args.len != 1 or e.data.call.callee.kind != .member) return null;
    const cal = e.data.call.callee.data.member;
    if (!std.mem.eql(u8, cal.name, "update") or cal.target.kind != .call) return null;
    const g = cal.target.data.call;
    if (g.callee.kind != .identifier or !std.mem.eql(u8, g.callee.data.identifier.name, "globals") or g.args.len != 0) return null;
    const arg = e.data.call.args[0];
    if (arg.kind != .member or !std.mem.eql(u8, arg.data.member.name, "__members__")) return null;
    if (arg.data.member.target.kind != .identifier) return null;
    return arg.data.member.target.data.identifier.name;
}

const EnumSrc = struct { text: []const u8, names: []const []const u8 };

/// The source of the class a functional `Enum(...)` call makes, or null.
fn enumCallSource(a: std.mem.Allocator, target: []const u8, v: *Node) !?EnumSrc {
    if (v.kind != .call or v.data.call.args.len < 2) return null;
    const c = v.data.call;
    const kinds = [_][]const u8{ "Enum", "IntEnum", "StrEnum", "Flag", "IntFlag" };
    var base: []const u8 = "";
    var kind: []const u8 = "";
    if (c.callee.kind == .identifier) {
        kind = c.callee.data.identifier.name;
        base = kind;
    } else if (c.callee.kind == .member and c.callee.data.member.target.kind == .identifier) {
        kind = c.callee.data.member.name;
        base = try std.fmt.allocPrint(a, "{s}.{s}", .{ c.callee.data.member.target.data.identifier.name, kind });
    } else return null;
    var known = false;
    for (kinds) |k| if (std.mem.eql(u8, k, kind)) {
        known = true;
    };
    if (!known or c.args[0].kind != .string_literal) return null;
    // (`start=`, `type=`, `boundary=` change what the class is: not here.)
    for (c.kwargs) |kw| if (!std.mem.eql(u8, kw.name, "module") and !std.mem.eql(u8, kw.name, "qualname")) return null;
    var names = std.ArrayList([]const u8).empty;
    var values = std.ArrayList([]const u8).empty;
    const spec = c.args[1];
    switch (spec.kind) {
        .string_literal => {
            var it = std.mem.tokenizeAny(u8, spec.data.string_literal.value, " ,\t\n");
            while (it.next()) |nm| try names.append(a, nm);
        },
        .list, .tuple => {
            const els = if (spec.kind == .list) spec.data.list.elements else spec.data.tuple.elements;
            for (els) |e| {
                if (e.kind == .string_literal) {
                    try names.append(a, e.data.string_literal.value);
                } else if (e.kind == .tuple and e.data.tuple.elements.len == 2 and e.data.tuple.elements[0].kind == .string_literal) {
                    try names.append(a, e.data.tuple.elements[0].data.string_literal.value);
                    try values.append(a, try literalSource(a, e.data.tuple.elements[1]) orelse return null);
                } else return null;
            }
        },
        .dict => for (spec.data.dict.entries) |en| {
            if (en.key.kind != .string_literal) return null;
            try names.append(a, en.key.data.string_literal.value);
            try values.append(a, try literalSource(a, en.value) orelse return null);
        },
        else => return null,
    }
    if (names.items.len == 0 or (values.items.len != 0 and values.items.len != names.items.len)) return null;
    var buf = std.ArrayList(u8).empty;
    try buf.print(a, "class {s}({s}):\n", .{ target, base });
    for (names.items, 0..) |nm, i| {
        if (values.items.len > 0) {
            try buf.print(a, "    {s} = {s}\n", .{ nm, values.items[i] });
        } else {
            // A name alone: the value the enumeration's
            // `_generate_next_value_` gives (`auto()`; desugar `enumClasses`).
            try buf.print(a, "    {s} = __zy_enum_auto()\n", .{nm});
        }
    }
    return .{ .text = buf.items, .names = names.items };
}

/// The source of an int or str literal (a member's value), or null.
fn literalSource(a: std.mem.Allocator, n: *Node) !?[]const u8 {
    return switch (n.kind) {
        .int_literal => n.data.int_literal.text,
        .string_literal => blk: {
            var b = std.ArrayList(u8).empty;
            try b.append(a, '"');
            for (n.data.string_literal.value) |ch| {
                if (ch == '"' or ch == '\\') try b.append(a, '\\');
                try b.append(a, ch);
            }
            try b.append(a, '"');
            break :blk b.items;
        },
        else => null,
    };
}

/// The module-level names of every `@global_enum` class of a module, right
/// after the class (the linker needs them before the decorators run).
pub fn globalEnumNames(a: std.mem.Allocator, program: *Node) !void {
    var out = std.ArrayList(*Node).empty;
    var any = false;
    for (program.data.program.body) |st| {
        try out.append(a, st);
        if (st.kind != .class_def) continue;
        var ge = false;
        for (st.data.class_def.decorators) |d| if (Expander.baseName(d)) |n| if (std.mem.eql(u8, n, "global_enum")) {
            ge = true;
        };
        if (!ge) continue;
        any = true;
        const cd = st.data.class_def;
        for (cd.class_attrs) |ca| {
            if (ca.kind != .assign or ca.data.assign.target_node != null) continue;
            const nm = ca.data.assign.target;
            if (nm.len == 0 or nm[0] == '_') continue;
            const mem = try mk(a, ca, .member, .{ .member = .{ .target = try ident(a, ca, cd.name), .name = nm } });
            try out.append(a, try assign(a, ca, nm, mem));
        }
    }
    if (any) program.data.program.body = try out.toOwnedSlice(a);
}

/// `f.cache_info()`, `f.cache_clear()`, `f.cache_parameters()` on a memoized
/// function: calls to functions over its cache and counters.
fn cacheMethods(x: *Expander, program: *Node) !void {
    const R = struct {
        x: *Expander,
        used: std.StringHashMap(void),
        fn visit(r: *@This(), n: *Node) void {
            ast.forEachChild(n, r, visit);
            if (n.kind != .member or n.data.member.target.kind != .identifier) return;
            const mn = n.data.member.name;
            const wrapped = std.mem.eql(u8, mn, "__wrapped__");
            if (!wrapped and !std.mem.eql(u8, mn, "cache_info") and !std.mem.eql(u8, mn, "cache_clear") and !std.mem.eql(u8, mn, "cache_parameters")) return;
            const tn = n.data.member.target.data.identifier.name;
            for (r.x.memos.items) |m| {
                if (m.cls != null or !std.mem.eql(u8, m.target, tn)) continue;
                // `f.__wrapped__`: the function it memoizes.
                if (wrapped) {
                    n.kind = .identifier;
                    n.data = .{ .identifier = .{ .name = m.inner } };
                    continue;
                }
                const fname = std.fmt.allocPrint(r.x.a, "__zy_{s}_{s}", .{ mn, m.target }) catch return;
                n.kind = .identifier;
                n.data = .{ .identifier = .{ .name = fname } };
                r.used.put(m.target, {}) catch {};
            }
        }
    };
    var r = R{ .x = x, .used = std.StringHashMap(void).init(x.a) };
    for (program.data.program.body) |st| r.visit(st);
    if (r.used.count() == 0) return;
    var src = std.ArrayList(u8).empty;
    for (x.memos.items) |m| {
        if (!r.used.contains(m.target)) continue;
        try src.print(x.a, "def __zy_cache_info_{s}():\n    return zy_functools___CacheInfo({s}, {s}, {s}, len({s}))\n", .{ m.target, m.hits, m.misses, m.maxsize, m.cache });
        try src.print(x.a, "def __zy_cache_clear_{s}():\n    global {s}, {s}, {s}\n    {s}.clear()\n    {s} = 0\n    {s} = 0\n", .{ m.target, m.cache, m.hits, m.misses, m.cache, m.hits, m.misses });
        try src.print(x.a, "def __zy_cache_parameters_{s}():\n    return {{\"maxsize\": {s}, \"typed\": {s}}}\n", .{ m.target, m.maxsize, if (m.typed) "True" else "False" });
    }
    const defs = try parseSnippet(x.a, src.items);
    program.data.program.body = try std.mem.concat(x.a, *Node, &.{ program.data.program.body, defs });
}

/// The statements of a piece of Python source the compiler writes.
fn parseSnippet(a: std.mem.Allocator, src: []const u8) ![]*Node {
    var lex = @import("lexer.zig").Lexer.init(a, src);
    const toks = try lex.tokenize();
    var p = @import("parser.zig").Parser.init(a, toks);
    const prog = try p.parseProgram();
    return prog.data.program.body;
}

/// Gives `n` and everything under it the position of `at` (generated code
/// reports errors at the decorated function).
fn setPos(n: *Node, at: *Node) void {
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
    p.visit(n);
}

/// The original of a decorated function `f` is `__zy_orig_f`, or
/// `__zy_orig<n>_f` when that name is taken (`Expander`): its Python name
/// (`__name__`) is still `f`.
pub fn pyFnName(name: []const u8) []const u8 {
    const pre = "__zy_orig";
    if (!std.mem.startsWith(u8, name, pre)) return name;
    var i = pre.len;
    while (i < name.len and std.ascii.isDigit(name[i])) i += 1;
    return if (i < name.len and name[i] == '_') name[i + 1 ..] else name;
}

const Expander = struct {
    a: std.mem.Allocator,
    funcs: std.StringHashMap(*Node),
    n: usize = 0,
    /// Memoized functions, for `f.cache_info()` / `f.cache_clear()`.
    memos: std.ArrayList(Memo) = .empty,
    /// What the body of a registering decorator of a method does
    /// (`fn._hook = ...`): statements of the class body, run right after
    /// that `def` (`class` puts them in its `class_attrs`).
    cls_body: std.ArrayList(*Node) = .empty,

    const Memo = struct { target: []const u8, inner: []const u8, cls: ?[]const u8, cache: []const u8, hits: []const u8, misses: []const u8, maxsize: []const u8, typed: bool };

    /// What `@lru_cache(...)` / `@cache` asks for: `maxsize` (null: no
    /// bound) and `typed`, when they are literals; null when they are not.
    const CacheArgs = struct { maxsize: ?i64, typed: bool };
    fn cacheArgs(d: *Node) ?CacheArgs {
        var r = CacheArgs{ .maxsize = 128, .typed = false };
        if (std.mem.eql(u8, baseName(d).?, "cache")) r.maxsize = null;
        if (d.kind != .call) return r;
        const c = d.data.call;
        if (c.args.len > 2) return null;
        var max_arg: ?*Node = if (c.args.len > 0) c.args[0] else null;
        var typed_arg: ?*Node = if (c.args.len > 1) c.args[1] else null;
        for (c.kwargs) |kw| {
            if (std.mem.eql(u8, kw.name, "maxsize")) {
                max_arg = kw.value;
            } else if (std.mem.eql(u8, kw.name, "typed")) {
                typed_arg = kw.value;
            } else return null;
        }
        if (max_arg) |av| switch (av.kind) {
            .none_literal => r.maxsize = null,
            .int_literal => r.maxsize = std.math.cast(i64, @max(av.data.int_literal.value, 0)) orelse return null,
            else => return null,
        };
        if (typed_arg) |tv| switch (tv.kind) {
            .bool_literal => r.typed = tv.data.bool_literal.value,
            else => return null,
        };
        return r;
    }


    fn fail(_: *Expander, at: *Node, msg: []const u8) anyerror {
        diag = .{ .msg = msg, .line = at.line, .col = at.col, .file = at.file };
        return error.UnsupportedDecorator;
    }

    /// El nombre de un decorador: `d`, `mod.d` (se queda con `d`), o el de la
    /// función llamada en `d(args)`. Los de los módulos estándar llegan ya
    /// renombrados por el enlazador (`functools.cache` → `functools__cache`):
    /// sin el prefijo.
    fn baseName(d: *Node) ?[]const u8 {
        return switch (d.kind) {
            .identifier => stripStd(d.data.identifier.name),
            .member => d.data.member.name,
            .call => baseName(d.data.call.callee),
            else => null,
        };
    }

    const std_prefixes = [_][]const u8{ "zy_functools__", "zy_typing__", "zy_abc__", "zy_dataclasses__", "zy_enum__" };
    fn stripStd(name: []const u8) []const u8 {
        // (enum's `property` is a descriptor class of its own, not the
        // builtin.)
        if (std.mem.eql(u8, name, "zy_enum__property")) return name;
        for (std_prefixes) |p| if (std.mem.startsWith(u8, name, p)) return name[p.len..];
        return name;
    }
    fn isStd(d: *Node) bool {
        const callee = if (d.kind == .call) d.data.call.callee else d;
        if (callee.kind == .member) return true;
        if (callee.kind != .identifier) return false;
        const name = callee.data.identifier.name;
        for (std_prefixes) |p| if (std.mem.startsWith(u8, name, p)) return true;
        return false;
    }

    fn isIn(name: []const u8, list: []const []const u8) bool {
        for (list) |x| if (std.mem.eql(u8, x, name)) return true;
        return false;
    }

    /// `@x.setter` / `@x.deleter` / `@x.getter` de una propiedad.
    fn isAccessor(d: *Node) bool {
        if (d.kind != .member) return false;
        const n = d.data.member.name;
        return std.mem.eql(u8, n, "setter") or std.mem.eql(u8, n, "deleter") or std.mem.eql(u8, n, "getter");
    }

    /// La función de usuario que es este decorador (o su fábrica), si lo es.
    fn userDeco(x: *Expander, d: *Node) ?*Node {
        if (isStd(d)) return null;
        const callee = if (d.kind == .call) d.data.call.callee else d;
        if (callee.kind != .identifier) return null;
        return x.funcs.get(callee.data.identifier.name);
    }

    fn fresh(x: *Expander, comptime fmt: []const u8, args: anytype) ![]const u8 {
        x.n += 1;
        return std.fmt.allocPrint(x.a, "__zy_d{d}_" ++ fmt, .{x.n} ++ args);
    }

    /// Una función decorada. `pre` recibe lo que va antes de ella (el estado
    /// de los decoradores, a nivel de módulo) y `out` las definiciones.
    /// `cls`: la clase si es un método.
    fn function(x: *Expander, f: *Node, cls: ?*Node, pre: *std.ArrayList(*Node), out: *std.ArrayList(*Node)) !void {
        const fd = &f.data.function_def;
        const decos = fd.decorators;
        var keep = std.ArrayList(*Node).empty;
        // De dentro hacia fuera: el más cercano al `def` se aplica primero.
        var user = std.ArrayList(*Node).empty;
        var wraps = std.ArrayList(*Node).empty;
        var i = decos.len;
        while (i > 0) {
            i -= 1;
            const d = decos[i];
            const name = baseName(d) orelse return x.fail(d, "this decorator expression is not supported");
            if (isAccessor(d) or isIn(name, &kept)) {
                try keep.insert(x.a, 0, d);
                continue;
            }
            if (isIn(name, &noops) and x.userDeco(d) == null) {
                // `@functools.wraps(g)` on a function of its own: what it
                // does, `update_wrapper(f, g)` right after the `def`.
                if (cls == null and std.mem.eql(u8, name, "wraps") and d.kind == .call and d.data.call.args.len >= 1) try wraps.append(x.a, d);
                continue;
            }
            try user.append(x.a, d);
        }
        fd.decorators = try keep.toOwnedSlice(x.a);
        if (user.items.len == 0) {
            try out.append(x.a, f);
            for (wraps.items) |d| {
                const c = d.data.call;
                const callee = try clone.node(x.a, c.callee);
                switch (callee.kind) {
                    .identifier => {
                        const nm = callee.data.identifier.name;
                        callee.data.identifier.name = try std.fmt.allocPrint(x.a, "{s}update_wrapper", .{nm[0 .. nm.len - "wraps".len]});
                    },
                    .member => callee.data.member.name = "update_wrapper",
                    else => continue,
                }
                const args = try x.a.alloc(*Node, c.args.len + 1);
                args[0] = try ident(x.a, d, fd.name);
                for (c.args, 0..) |arg, ai| args[ai + 1] = try clone.node(x.a, arg);
                const kws = try x.a.alloc(ast.KwArg, c.kwargs.len);
                for (c.kwargs, kws) |kw, *k| k.* = .{ .name = kw.name, .value = try clone.node(x.a, kw.value) };
                const call = try mk(x.a, d, .call, .{ .call = .{ .callee = callee, .args = args, .kwargs = kws } });
                try out.append(x.a, try mk(x.a, d, .expr_stmt, .{ .expr_stmt = .{ .expr = call } }));
            }
            return;
        }
        if (keep.items.len > 0) return x.fail(f, "a user decorator cannot be combined with @property, @staticmethod or @classmethod on the same function yet");
        const final_name = fd.name;
        // A decorator that returns its argument (`registry.append(f);
        // return f`) leaves the same function, the one object Python has:
        // the name it gets is that one's, never another function that calls
        // it (what `f.tag = 1` sets is on it). Only one that returns a
        // wrapper makes another; the last of those is the decorated name.
        var last_wrapper: ?usize = null;
        for (user.items, 0..) |d, k| if (!x.returnsItsArgument(d)) {
            last_wrapper = k;
        };
        // La original, con otro nombre si algún decorador la envuelve.
        var inner: []const u8 = final_name;
        if (last_wrapper != null) {
            inner = try std.fmt.allocPrint(x.a, "__zy_orig_{s}", .{final_name});
            // (Nor a method of the class that has it already: two `def _`
            // under `@show.register`, each its own function.)
            const taken = if (cls) |c| for (c.data.class_def.methods) |om| {
                if (om != f and om.kind == .function_def and std.mem.eql(u8, om.data.function_def.name, inner)) break true;
            } else false else false;
            if (x.funcs.contains(inner) or taken) {
                x.n += 1;
                inner = try std.fmt.allocPrint(x.a, "__zy_orig{d}_{s}", .{ x.n, final_name });
            }
        }
        fd.name = inner;
        try out.append(x.a, f);
        for (user.items, 0..) |d, k| {
            const target = if (x.returnsItsArgument(d)) inner else if (k == last_wrapper.?) final_name else try x.fresh("{s}", .{final_name});
            try x.apply(d, f, inner, target, cls, pre, out);
            inner = target;
        }
    }

    /// Whether the decorator `d` returns the function it gets (`return f`,
    /// or a factory's decorator that does), as `apply` expands it.
    fn returnsItsArgument(x: *Expander, d: *Node) bool {
        const name = baseName(d) orelse return false;
        if (isIn(name, &caches) and x.userDeco(d) == null and cacheArgs(d) != null) return false;
        const deco_def = x.userDeco(d) orelse return false;
        var dd = deco_def.data.function_def;
        if (d.kind == .call) {
            const ret = lastReturn(dd.body) orelse return false;
            const inner_deco = x.innerDef(dd.body, ret) orelse return false;
            dd = inner_deco.data.function_def;
        }
        if (dd.params.len != 1) return false;
        const ret = lastReturn(dd.body) orelse return false;
        return ret.kind == .identifier and std.mem.eql(u8, ret.data.identifier.name, dd.params[0].name);
    }

    /// Aplica el decorador `d` a la función `inner` (cuya definición original
    /// es `orig`) y define `target` con el resultado.
    fn apply(x: *Expander, d: *Node, orig: *Node, inner: []const u8, target: []const u8, cls: ?*Node, pre: *std.ArrayList(*Node), out: *std.ArrayList(*Node)) !void {
        const name = baseName(d).?;
        // (Arguments it cannot read here, `maxsize=N`: CPython's lru_cache
        // itself, called below as any other decorator.)
        if (isIn(name, &caches) and x.userDeco(d) == null and cacheArgs(d) != null) return x.memoize(d, orig, inner, target, cls, pre, out);
        // A function of the program that takes more than the function
        // (`def register(func, *args, **kwargs)`, `@atexit.register`): called
        // as any other decorator, below.
        const by_call = if (x.userDeco(d)) |ud| d.kind != .call and ud.data.function_def.params.len != 1 else false;
        const deco_def = (if (by_call) null else x.userDeco(d)) orelse {
            // Any other callable (`@Deco()`, an object with `__call__`): the
            // name is bound to what it returns, as Python does.
            {
                const id = try x.a.create(Node);
                id.* = .{ .kind = .identifier, .line = d.line, .col = d.col, .file = d.file, .data = .{ .identifier = .{ .name = inner } } };
                const args = try x.a.alloc(*Node, 1);
                args[0] = id;
                const call = try x.a.create(Node);
                call.* = .{ .kind = .call, .line = d.line, .col = d.col, .file = d.file, .data = .{ .call = .{ .callee = d, .args = args } } };
                const asn = try x.a.create(Node);
                asn.* = .{ .kind = .assign, .line = d.line, .col = d.col, .file = d.file, .data = .{ .assign = .{ .target = target, .value = call } } };
                // On a method (`@DynamicClassAttribute`, a class whose
                // instance wraps the function): a statement of the class
                // body, the name a class attribute (a descriptor, when the
                // class defines `__get__`).
                try (if (cls == null) out else &x.cls_body).append(x.a, asn);
                return;
            }
        };
        var rn = Renames.init(x.a);
        var dd = deco_def.data.function_def;
        // The decorator's `__qualname__` (the wrapper's is inside it).
        var deco_qual: []const u8 = ast.displayName(dd.name);
        // `@fabrica(args)`: los parámetros de la fábrica toman los argumentos y
        // su cuerpo tiene que devolver el decorador de verdad, definido dentro.
        if (d.kind == .call) {
            const c = d.data.call;
            try x.bindArgs(dd, c, &rn, pre, d);
            const ret = lastReturn(dd.body) orelse return x.fail(d, "a decorator factory must end with `return <decorator>`");
            const inner_deco = x.innerDef(dd.body, ret) orelse return x.fail(d, "a decorator factory must return a decorator defined inside it");
            try x.hoist(dd.body, inner_deco, &rn, pre);
            dd = inner_deco.data.function_def;
            deco_qual = try std.fmt.allocPrint(x.a, "{s}.<locals>.{s}", .{ deco_qual, ast.displayName(dd.name) });
        }
        if (dd.params.len != 1) return x.fail(d, "a decorator must take exactly one parameter (the function)");
        const fp = dd.params[0].name;
        try rn.map.put(fp, inner);
        const ret = lastReturn(dd.body) orelse return x.fail(d, "a decorator must end with `return <function>`");
        // Registro: `return f`. El cuerpo se ejecuta una vez, tras definirla.
        if (ret.kind == .identifier and std.mem.eql(u8, ret.data.identifier.name, fp)) {
            if (cls != null) {
                // In a class: its functions are methods, the rest runs in
                // the class body.
                var hoisted = std.ArrayList(*Node).empty;
                try x.hoist(dd.body, null, &rn, &hoisted);
                for (hoisted.items) |st| try (if (st.kind == .function_def) out else &x.cls_body).append(x.a, st);
            } else try x.hoist(dd.body, null, &rn, out);
            // (`target` is `inner`: the same function, `function`.)
            std.debug.assert(std.mem.eql(u8, inner, target));
            return;
        }
        const w = x.innerDef(dd.body, ret) orelse return x.fail(d, "a decorator must return its argument or a function defined inside it");
        // The wrapper becomes the decorated function: its own name, in the
        // decorator's body (`inner.calls = 0`) and in its own, is that one.
        if (!rn.map.contains(w.data.function_def.name)) try rn.map.put(w.data.function_def.name, target);
        // On a method, what the decorator's body does with the function or
        // the wrapper (`wrapper.__doc__ = getattr(f, '__doc__')`) runs in the
        // class body right after it, where those names are its functions;
        // its own state (`repr_running = set()`) goes before the class, a
        // global of the wrapper.
        if (cls != null) {
            var hoisted = std.ArrayList(*Node).empty;
            try x.hoist(dd.body, w, &rn, &hoisted);
            for (hoisted.items) |st| try (if (st.kind != .function_def and mentions(st, &.{ inner, target })) &x.cls_body else pre).append(x.a, st);
        } else try x.hoist(dd.body, w, &rn, pre);
        var after = std.ArrayList(*Node).empty;
        try out.append(x.a, try x.wrapper(w, orig, inner, target, cls, &rn, deco_qual, &after));
        // What `@functools.wraps(f)` does to it, right after its `def`.
        for (after.items) |st| try (if (cls == null) out else &x.cls_body).append(x.a, st);
    }

    /// Whether `n` reads or binds one of `names`.
    fn mentions(n: *Node, names: []const []const u8) bool {
        const V = struct {
            names: []const []const u8,
            found: bool = false,
            fn go(v: *@This(), m: *Node) void {
                if (v.found) return;
                if (m.kind == .identifier) for (v.names) |nm| if (std.mem.eql(u8, m.data.identifier.name, nm)) {
                    v.found = true;
                    return;
                };
                if (m.kind == .assign) for (v.names) |nm| if (std.mem.eql(u8, m.data.assign.target, nm)) {
                    v.found = true;
                    return;
                };
                ast.forEachChild(m, v, go);
            }
        };
        var v = V{ .names = names };
        V.go(&v, n);
        return v.found;
    }

    /// Los argumentos de `@fabrica(args)` como globales de esta aplicación.
    fn bindArgs(x: *Expander, dd: ast.FunctionDef, c: ast.Call, rn: *Renames, pre: *std.ArrayList(*Node), at: *Node) !void {
        if (c.star_args != null or c.star_kwargs != null) return x.fail(at, "`*args` / `**kwargs` in a decorator call are not supported");
        // By CPython's rule: the positional parameters (those before a
        // `*args` and not keyword-only) take the positional arguments in
        // order, `*args` the rest as a tuple and `**kwargs` the keywords
        // no parameter names, as a dict.
        var npos: usize = 0;
        for (dd.params) |p| {
            if (p.is_vararg or p.is_kwarg or p.kw_only) break;
            npos += 1;
        }
        for (dd.params, 0..) |p, i| {
            var val: ?*Node = if (i < npos and i < c.args.len) c.args[i] else null;
            if (p.is_vararg) {
                const rest = c.args[@min(npos, c.args.len)..];
                val = try mk(x.a, at, .tuple, .{ .tuple = .{ .elements = try x.a.dupe(*Node, rest) } });
            } else if (p.is_kwarg) {
                var entries = std.ArrayList(ast.DictEntry).empty;
                for (c.kwargs) |kw| {
                    const named = for (dd.params) |q| {
                        if (!q.is_vararg and !q.is_kwarg and std.mem.eql(u8, q.name, kw.name)) break true;
                    } else false;
                    if (named) continue;
                    const key = try mk(x.a, at, .string_literal, .{ .string_literal = .{ .value = kw.name } });
                    try entries.append(x.a, .{ .key = key, .value = kw.value });
                }
                val = try mk(x.a, at, .dict, .{ .dict = .{ .entries = try entries.toOwnedSlice(x.a) } });
            } else for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, p.name)) {
                val = kw.value;
            };
            if (val == null) if (p.default) |dv| {
                val = try clone.node(x.a, dv);
            };
            const v = val orelse return x.fail(at, "missing argument in decorator call");
            const g = try x.fresh("{s}", .{p.name});
            try rn.map.put(p.name, g);
            try pre.append(x.a, try assign(x.a, at, g, v));
        }
    }

    /// El `def` interior que devuelve `ret`.
    fn innerDef(_: *Expander, body: []*Node, ret: *Node) ?*Node {
        if (ret.kind != .identifier) return null;
        for (body) |st| {
            if (st.kind == .function_def and std.mem.eql(u8, st.data.function_def.name, ret.data.identifier.name)) return st;
        }
        return null;
    }

    /// Lo que hace el cuerpo del decorador además de definir `skip` y
    /// devolverlo: sus variables pasan a ser globales propios de esta
    /// aplicación.
    fn hoist(x: *Expander, body: []*Node, skip: ?*Node, rn: *Renames, out: *std.ArrayList(*Node)) !void {
        // Primero los nombres que ata, para que se renombren también en el
        // envoltorio.
        for (body) |st| {
            if (st == skip or st.kind == .return_stmt) continue;
            var names = std.ArrayList([]const u8).empty;
            try boundNames(x.a, st, &names);
            for (names.items) |nm| if (!rn.map.contains(nm)) try rn.map.put(nm, try x.fresh("{s}", .{nm}));
        }
        for (body) |st| {
            if (st == skip or st.kind == .return_stmt) continue;
            const c = try clone.node(x.a, st);
            rn.apply(c, &.{});
            try out.append(x.a, c);
        }
    }

    /// El envoltorio `w` hecho función `target`. `deco_qual`: the
    /// decorator's `__qualname__`; `after`: what runs right after its `def`
    /// (`@functools.wraps(f)`: `update_wrapper(target, f)`).
    fn wrapper(x: *Expander, w: *Node, orig: *Node, inner: []const u8, target: []const u8, cls: ?*Node, rn: *Renames, deco_qual: []const u8, after: *std.ArrayList(*Node)) !*Node {
        const c = try clone.node(x.a, w);
        var fd = &c.data.function_def;
        fd.name = target;
        // Its own `__name__` and `__qualname__`, as its `def` gives them.
        fd.py_name = ast.displayName(w.data.function_def.name);
        fd.py_qualname = try std.fmt.allocPrint(x.a, "{s}.<locals>.{s}", .{ deco_qual, fd.py_name.? });
        // `@functools.wraps(f)` y compañía, dentro del decorador.
        var keep = std.ArrayList(*Node).empty;
        for (fd.decorators) |d| {
            const nm = baseName(d) orelse continue;
            if (isIn(nm, &noops)) {
                if (std.mem.eql(u8, nm, "wraps") and d.kind == .call) try after.append(x.a, try updateWrapper(x, d, target, rn));
                continue;
            }
            try keep.append(x.a, d);
        }
        if (keep.items.len > 0) return x.fail(keep.items[0], "decorators on the wrapper inside a decorator are not supported (except functools.wraps)");
        fd.decorators = &.{};
        // Sus locales no se renombran (ni siquiera si se llaman como algo del
        // decorador), salvo los que declara `nonlocal`.
        var locals = std.ArrayList([]const u8).empty;
        for (fd.params) |p| try locals.append(x.a, p.name);
        var nonl = std.ArrayList([]const u8).empty;
        for (fd.body) |st| try collectNonlocal(x.a, st, &nonl);
        for (fd.body) |st| try boundNames(x.a, st, &locals);
        var shadow = std.ArrayList([]const u8).empty;
        for (locals.items) |l| {
            var is_nl = false;
            for (nonl.items) |n| if (std.mem.eql(u8, n, l)) {
                is_nl = true;
            };
            if (!is_nl) try shadow.append(x.a, l);
        }
        // `*args, **kwargs` only passed on (`return f(*args, **kwargs)`): the
        // wrapper takes the original's signature, which nothing can tell
        // apart (`takesOrigSignature`). Any other keeps its own, Python's
        // binding: `args` is what the call passed.
        const of = orig.data.function_def;
        if (takesOrigSignature(c, of)) {
            var star = starParams(fd.params);
            // `def w(*a)` around `def f(a, b)`: the wrapper's `a` is another
            // variable than the parameter `a` it now takes; it gets a name
            // of its own.
            inline for (.{ "args", "kwargs" }) |fld| {
                if (@field(star, fld)) |sn| {
                    for (of.params) |p| if (std.mem.eql(u8, p.name, sn)) {
                        const fresh_nm = try x.fresh("{s}", .{sn});
                        for (fd.body) |st| @import("desugar/default_args.zig").renameVar(st, sn, fresh_nm);
                        for (fd.params) |*fp| if (std.mem.eql(u8, fp.name, sn)) {
                            fp.name = fresh_nm;
                        };
                        @field(star, fld) = fresh_nm;
                        break;
                    };
                }
            }
            // `def w(self, *a)`: the wrapper's named parameters before the
            // star take the first positions of the original's signature (as
            // CPython binds the same call), `*a` / `**k` the rest.
            var lead: usize = 0;
            while (!fd.params[lead].is_vararg and !fd.params[lead].is_kwarg) lead += 1;
            const params = try x.a.alloc(ast.Param, of.params.len);
            for (of.params, 0..) |p, i| {
                if (i < lead) {
                    params[i] = fd.params[i];
                    continue;
                }
                params[i] = p;
                if (p.default) |dv| params[i].default = try clone.node(x.a, dv);
            }
            fd.params = params;
            // Quitar de `shadow` los nombres de la estrella: ya no existen.
            var ns = std.ArrayList([]const u8).empty;
            for (shadow.items) |s| {
                if (star.args) |sa| if (std.mem.eql(u8, s, sa)) continue;
                if (star.kwargs) |sk| if (std.mem.eql(u8, s, sk)) continue;
                try ns.append(x.a, s);
            }
            for (params) |p| try ns.append(x.a, p.name);
            shadow = ns;
            var fw = Forward{ .a = x.a, .params = params[lead..], .star_args = star.args, .star_kwargs = star.kwargs };
            for (fd.body) |st| fw.visit(st);
        }
        rn.apply(c, shadow.items);
        // `nonlocal x` del envoltorio: ahora `x` es un global.
        for (fd.body) |st| nonlocalToGlobal(st);
        // Un método: la original es otro método de la clase.
        if (cls) |k| {
            var mc = MethodCall{ .a = x.a, .inner = inner, .class_name = k.data.class_def.name };
            for (fd.body) |st| mc.visit(st);
        }
        fd.is_generator = w.data.function_def.is_generator;
        fd.is_async = w.data.function_def.is_async;
        fd.class_name = if (cls) |k| k.data.class_def.name else null;
        return c;
    }

    /// `@wraps(f, ...)` on the wrapper made `target`: the statement
    /// `update_wrapper(target, f, ...)` (functools: `wraps` is that, with the
    /// wrapper as its first argument), its names those of the decorator's
    /// application (`f` the function it wraps).
    fn updateWrapper(x: *Expander, d: *Node, target: []const u8, rn: *Renames) !*Node {
        const c = d.data.call;
        const callee = try clone.node(x.a, c.callee);
        switch (callee.kind) {
            .identifier => {
                const nm = callee.data.identifier.name;
                callee.data.identifier.name = try std.fmt.allocPrint(x.a, "{s}update_wrapper", .{nm[0 .. nm.len - "wraps".len]});
            },
            .member => callee.data.member.name = "update_wrapper",
            else => return x.fail(d, "this form of functools.wraps is not supported"),
        }
        const args = try x.a.alloc(*Node, c.args.len + 1);
        args[0] = try ident(x.a, d, target);
        for (c.args, 0..) |arg, i| {
            args[i + 1] = try clone.node(x.a, arg);
            rn.apply(args[i + 1], &.{});
        }
        const kws = try x.a.alloc(ast.KwArg, c.kwargs.len);
        for (c.kwargs, kws) |kw, *k| {
            k.* = .{ .name = kw.name, .value = try clone.node(x.a, kw.value) };
            rn.apply(k.value, &.{});
        }
        const call = try mk(x.a, d, .call, .{ .call = .{ .callee = callee, .args = args, .kwargs = kws } });
        return mk(x.a, d, .expr_stmt, .{ .expr_stmt = .{ .expr = call } });
    }

    /// `@functools.cache` / `@lru_cache(...)`: un diccionario por función,
    /// con los argumentos como clave, y los contadores de `cache_info()`.
    /// Con un `maxsize` finito, el menos usado sale cuando no cabe otro.
    fn memoize(x: *Expander, d: *Node, orig: *Node, inner: []const u8, target: []const u8, cls: ?*Node, pre: *std.ArrayList(*Node), out: *std.ArrayList(*Node)) !void {
        const of = orig.data.function_def;
        if (cls != null and of.params.len == 0) return x.fail(d, "@cache on a method needs its `self` parameter");
        // maxsize: `cache` none; `lru_cache` / `lru_cache()` 128; else the argument.
        const ca = cacheArgs(d).?;
        const maxsize: ?[]const u8 = if (ca.maxsize) |m| try std.fmt.allocPrint(x.a, "{d}", .{m}) else null;
        const cache = try x.fresh("cache_{s}", .{target});
        const hits = try x.fresh("hits_{s}", .{target});
        const misses = try x.fresh("misses_{s}", .{target});
        const kname = try x.fresh("key", .{});
        const res = try x.fresh("res", .{});
        // (The hit's value in a name of its own: one name for a value the
        // cache gives and one the call gives types the second as `Any`.)
        const hit = try x.fresh("hit", .{});
        // Parameters, the key and the call that forwards them.
        var params = std.ArrayList(u8).empty;
        var call = std.ArrayList(u8).empty;
        var key = std.ArrayList(u8).empty;
        // `typed=True`: the arguments' types too (CPython's `_make_key`).
        var tkey = std.ArrayList(u8).empty;
        var nkey: usize = 0;
        for (of.params, 0..) |p, i| {
            const sep = if (i > 0) ", " else "";
            if (p.is_vararg) {
                try params.print(x.a, "{s}*{s}", .{ sep, p.name });
            } else if (p.is_kwarg) {
                try params.print(x.a, "{s}**{s}", .{ sep, p.name });
            } else try params.print(x.a, "{s}{s}", .{ sep, p.name });
            if (cls != null and i == 0) {
                try key.print(x.a, "{s}", .{p.name});
                nkey += 1;
                continue;
            }
            const csep = if (call.items.len > 0) ", " else "";
            if (p.is_vararg) {
                try call.print(x.a, "{s}*{s}", .{ csep, p.name });
            } else if (p.is_kwarg) {
                try call.print(x.a, "{s}**{s}", .{ csep, p.name });
            } else if (p.kw_only) {
                try call.print(x.a, "{s}{s}={s}", .{ csep, p.name, p.name });
            } else try call.print(x.a, "{s}{s}", .{ csep, p.name });
            const ksep = if (key.items.len > 0) ", " else "";
            if (p.is_kwarg) {
                try key.print(x.a, "{s}tuple({s}.items())", .{ ksep, p.name });
            } else if (p.is_vararg) {
                try key.print(x.a, "{s}{s}", .{ ksep, p.name });
            } else try key.print(x.a, "{s}{s}", .{ ksep, p.name });
            nkey += 1;
            if (ca.typed) {
                if (p.is_kwarg) {
                    try tkey.print(x.a, ", tuple([type(v) for v in {s}.values()])", .{p.name});
                } else if (p.is_vararg) {
                    try tkey.print(x.a, ", tuple([type(v) for v in {s}])", .{p.name});
                } else try tkey.print(x.a, ", type({s})", .{p.name});
                nkey += 1;
            }
        }
        try key.appendSlice(x.a, tkey.items);
        // (A call with no arguments: the empty key.)
        const key_src = if (nkey == 0)
            "()"
        else if (nkey == 1 and !(of.params.len == 1 and (of.params[0].is_vararg or of.params[0].is_kwarg)))
            key.items
        else
            try std.fmt.allocPrint(x.a, "({s},)", .{key.items});
        const callee = if (cls != null) try std.fmt.allocPrint(x.a, "{s}.{s}", .{ of.params[0].name, inner }) else inner;
        var src = std.ArrayList(u8).empty;
        try src.print(x.a, "def {s}({s}):\n    global {s}, {s}, {s}\n    {s} = {s}\n", .{ target, params.items, cache, hits, misses, kname, key_src });
        try src.print(x.a, "    if {s} in {s}:\n        {s} += 1\n", .{ kname, cache, hits });
        if (maxsize != null) {
            // Most recently used: to the end.
            try src.print(x.a, "        {s} = {s}.pop({s})\n        {s}[{s}] = {s}\n        return {s}\n", .{ hit, cache, kname, cache, kname, hit, hit });
        } else try src.print(x.a, "        return {s}[{s}]\n", .{ cache, kname });
        try src.print(x.a, "    {s} += 1\n    {s} = {s}({s})\n", .{ misses, res, callee, call.items });
        if (maxsize) |m| {
            if (std.mem.eql(u8, m, "0")) {
                try src.print(x.a, "    return {s}\n", .{res});
            } else {
                try src.print(x.a, "    if {s} not in {s} and len({s}) >= {s}:\n        del {s}[next(iter({s}))]\n", .{ kname, cache, cache, m, cache, cache });
            }
        }
        try src.print(x.a, "    {s}[{s}] = {s}\n    return {s}\n", .{ cache, kname, res, res });
        const fdef = (try parseSnippet(x.a, src.items))[0];
        // The original parameters, with their defaults and annotations.
        const ps = try x.a.alloc(ast.Param, of.params.len);
        for (of.params, 0..) |p, i| {
            ps[i] = p;
            if (p.default) |dv| ps[i].default = try clone.node(x.a, dv);
        }
        fdef.data.function_def.params = ps;
        fdef.data.function_def.class_name = of.class_name;
        setPos(fdef, orig);
        // Keys and results of the types that go in: those of the function
        // (a function specialized for several argument types, all sharing
        // one cache, widens it to values of any type, as the dict would).
        const cache_decl = try assign(x.a, d, cache, try mk(x.a, d, .dict, .{ .dict = .{ .entries = &.{} } }));
        try pre.append(x.a, cache_decl);
        try pre.append(x.a, try assign(x.a, d, hits, try mk(x.a, d, .int_literal, .{ .int_literal = .{ .text = "0", .value = 0 } })));
        try pre.append(x.a, try assign(x.a, d, misses, try mk(x.a, d, .int_literal, .{ .int_literal = .{ .text = "0", .value = 0 } })));
        try out.append(x.a, fdef);
        try x.memos.append(x.a, .{ .target = target, .inner = inner, .cls = if (cls) |c| c.data.class_def.name else null, .cache = cache, .hits = hits, .misses = misses, .maxsize = maxsize orelse "None", .typed = ca.typed });
    }

    fn class(x: *Expander, c: *Node, out: *std.ArrayList(*Node), deco_out: *std.ArrayList(*Node)) !void {
        var cd = &c.data.class_def;
        // Los métodos decorados: el estado de sus decoradores va delante de
        // la clase.
        var methods = std.ArrayList(*Node).empty;
        // The class-body statements their decorators leave, each group after
        // the class-body statements written before its `def`.
        var attrs = std.ArrayList(*Node).empty;
        var next_attr: usize = 0;
        for (cd.methods) |m| {
            if (m.kind == .function_def and m.data.function_def.decorators.len > 0) {
                x.cls_body.clearRetainingCapacity();
                try x.function(m, c, out, &methods);
                // (They run when the `def` statement ends: its name is bound
                // for them, `member_names = property(__zy_orig_member_names)`,
                // whatever line their decorator is on.)
                for (x.cls_body.items) |s| if (s.file == m.file and s.line < m.line) {
                    s.line = m.line;
                };
                if (x.cls_body.items.len > 0) {
                    while (next_attr < cd.class_attrs.len and cd.class_attrs[next_attr].line < m.line) : (next_attr += 1)
                        try attrs.append(x.a, cd.class_attrs[next_attr]);
                    try attrs.appendSlice(x.a, x.cls_body.items);
                }
            } else try methods.append(x.a, m);
        }
        cd.methods = try methods.toOwnedSlice(x.a);
        if (attrs.items.len > 0) {
            try attrs.appendSlice(x.a, cd.class_attrs[next_attr..]);
            cd.class_attrs = try attrs.toOwnedSlice(x.a);
        }
        // Decoradores de clase: los conocidos se quedan; uno de usuario tiene
        // que ser de registro (`return cls`).
        var keep = std.ArrayList(*Node).empty;
        var user = std.ArrayList(*Node).empty;
        // `@object.__new__` sobre una clase: el nombre es una instancia (sin
        // `__init__`), la forma de crear un centinela con su propio `repr`.
        var singleton = false;
        for (cd.decorators) |d| {
            if (d.kind == .member and std.mem.eql(u8, d.data.member.name, "__new__") and d.data.member.target.kind == .identifier and
                std.mem.eql(u8, d.data.member.target.data.identifier.name, "object"))
            {
                singleton = true;
                continue;
            }
            const name = baseName(d) orelse return x.fail(d, "this decorator expression is not supported");
            if (std.mem.eql(u8, name, "total_ordering") and x.userDeco(d) == null) {
                try totalOrdering(x, c);
                continue;
            }
            if (isIn(name, &kept) or (isIn(name, &noops) and x.userDeco(d) == null)) {
                if (isIn(name, &kept)) try keep.append(x.a, d);
                continue;
            }
            try user.append(x.a, d);
        }
        cd.decorators = try keep.toOwnedSlice(x.a);
        if (singleton) {
            const inst_name = cd.name;
            cd.name = try std.fmt.allocPrint(x.a, "{s}__cls", .{inst_name});
            for (cd.methods) |m| m.data.function_def.class_name = cd.name;
            try out.append(x.a, c);
            const call = try mk(x.a, c, .call, .{ .call = .{ .callee = try ident(x.a, c, cd.name), .args = &.{} } });
            try out.append(x.a, try assign(x.a, c, inst_name, call));
            return;
        }
        try out.append(x.a, c);
        var i = user.items.len;
        while (i > 0) {
            i -= 1;
            const d = user.items[i];
            const deco_def = x.userDeco(d) orelse {
                const msg = try std.fmt.allocPrint(x.a, "unknown class decorator '{s}'", .{baseName(d).?});
                return x.fail(d, msg);
            };
            var rn = Renames.init(x.a);
            var dd = deco_def.data.function_def;
            var pre = std.ArrayList(*Node).empty;
            if (d.kind == .call) {
                try x.bindArgs(dd, d.data.call, &rn, &pre, d);
                const ret = lastReturn(dd.body) orelse return x.fail(d, "a decorator factory must end with `return <decorator>`");
                const inner_deco = x.innerDef(dd.body, ret) orelse return x.fail(d, "a decorator factory must return a decorator defined inside it");
                try x.hoist(dd.body, inner_deco, &rn, &pre);
                dd = inner_deco.data.function_def;
            }
            if (dd.params.len == 0) return x.fail(d, "a class decorator must take the class as its first parameter");
            // Los demás parámetros, con su valor por omisión.
            for (dd.params[1..]) |p| {
                const dv = p.default orelse return x.fail(d, "a class decorator's extra parameters need default values");
                const fresh_name = try x.fresh("{s}", .{p.name});
                try rn.map.put(p.name, fresh_name);
                try pre.append(x.a, try assign(x.a, d, fresh_name, try clone.node(x.a, dv)));
            }
            const ret = lastReturn(dd.body) orelse return x.fail(d, "a class decorator must end with `return <class>`");
            if (ret.kind != .identifier or !std.mem.eql(u8, ret.data.identifier.name, dd.params[0].name))
                return x.fail(d, "a class decorator must return the class it receives (replacing a class is not supported)");
            try rn.map.put(dd.params[0].name, cd.name);
            try deco_out.appendSlice(x.a, pre.items);
            try x.hoist(dd.body, null, &rn, deco_out);
        }
    }

    /// `def` decorados dentro de funciones.
    fn nested(x: *Expander, n: *Node) !void {
        if (n.kind == .function_def) {
            // `@deco` on a `def` inside a function: the plain rebinding
            // Python does, `inner = deco(inner)`, nearest decorator first.
            var out = std.ArrayList(*Node).empty;
            var changed = false;
            for (n.data.function_def.body) |st| {
                try out.append(x.a, st);
                if (st.kind == .function_def and st.data.function_def.decorators.len > 0) {
                    const fname = st.data.function_def.name;
                    // The undecorated function keeps its own name; the result
                    // of the decorators is the visible one.
                    var cur: []const u8 = try std.fmt.allocPrint(x.a, "__zy_undec_{s}", .{fname});
                    var any = false;
                    for (st.data.function_def.decorators) |d| {
                        const name = baseName(d) orelse "";
                        if (isIn(name, &noops) and x.userDeco(d) == null) continue;
                        any = true;
                    }
                    if (any) {
                        st.data.function_def.name = cur;
                        var left: usize = 0;
                        for (st.data.function_def.decorators) |d| {
                            const name = baseName(d) orelse "";
                            if (!(isIn(name, &noops) and x.userDeco(d) == null)) left += 1;
                        }
                        for (st.data.function_def.decorators) |d| {
                            const name = baseName(d) orelse "";
                            if (isIn(name, &noops) and x.userDeco(d) == null) continue;
                            left -= 1;
                            const target = if (left == 0) fname else try std.fmt.allocPrint(x.a, "{s}_{d}", .{ cur, left });
                            const args = try x.a.alloc(*Node, 1);
                            args[0] = try ident(x.a, d, cur);
                            const call = try mk(x.a, d, .call, .{ .call = .{ .callee = d, .args = args } });
                            try out.append(x.a, try assign(x.a, d, target, call));
                            cur = target;
                        }
                        changed = true;
                    }
                    st.data.function_def.decorators = &.{};
                }
            }
            if (changed) n.data.function_def.body = try out.toOwnedSlice(x.a);
        }
        const Ctx = struct {
            x: *Expander,
            err: ?anyerror = null,
            fn go(ctx: *@This(), c: *Node) void {
                if (ctx.err != null) return;
                ctx.x.nested(c) catch |e| {
                    ctx.err = e;
                };
            }
        };
        var ctx = Ctx{ .x = x };
        ast.forEachChild(n, &ctx, Ctx.go);
        if (ctx.err) |e| return e;
    }
};

// ── Utilidades ──────────────────────────────────────────────────────

fn mk(a: std.mem.Allocator, at: *const Node, kind: ast.NodeKind, data: Node.Data) !*Node {
    const n = try a.create(Node);
    n.* = .{ .kind = kind, .line = at.line, .col = at.col, .file = at.file, .data = data };
    return n;
}
fn ident(a: std.mem.Allocator, at: *const Node, name: []const u8) !*Node {
    return mk(a, at, .identifier, .{ .identifier = .{ .name = name } });
}
fn member(a: std.mem.Allocator, at: *const Node, target: *Node, name: []const u8) !*Node {
    return mk(a, at, .member, .{ .member = .{ .target = target, .name = name } });
}
fn assign(a: std.mem.Allocator, at: *const Node, name: []const u8, value: *Node) !*Node {
    return mk(a, at, .assign, .{ .assign = .{ .target = name, .value = value } });
}

fn lastReturn(body: []*Node) ?*Node {
    if (body.len == 0) return null;
    const l = body[body.len - 1];
    if (l.kind != .return_stmt) return null;
    return l.data.return_stmt.value;
}

/// ¿El envoltorio usa `args` / `kwargs` para algo más que pasarlos a una
/// llamada?
/// Whether a decorator's wrapper `w`, `def w(lead..., *a, **k)`, may take
/// the signature of the function it wraps (`of`), which nothing can tell
/// apart: it only passes `*a` / `**k` on (not `readsStar`), and its other
/// parameters are named positional ones before the star, which the
/// original's first positional ones take (no keyword-only ones, no
/// defaults, no name of a later parameter of the original).
fn takesOrigSignature(w: *Node, of: ast.FunctionDef) bool {
    const fd = w.data.function_def;
    const star = starParams(fd.params);
    if (star.args == null and star.kwargs == null) return false;
    var lead: usize = 0;
    for (fd.params) |p| {
        if (p.is_vararg or p.is_kwarg) break;
        if (p.kw_only or p.default != null) return false;
        lead += 1;
    }
    if (fd.params.len != lead + @as(usize, @intFromBool(star.args != null)) + @intFromBool(star.kwargs != null)) return false;
    if (lead > of.params.len) return false;
    for (of.params[0..lead]) |p| if (p.is_vararg or p.is_kwarg or p.kw_only) return false;
    for (fd.params[0..lead]) |lp| for (of.params[lead..]) |p| if (std.mem.eql(u8, lp.name, p.name)) return false;
    return !readsStar(w);
}

fn readsStar(w: *Node) bool {
    const s = starParams(w.data.function_def.params);
    const Ctx = struct {
        s: Star,
        uses: usize = 0,
        fwd: usize = 0,
        fn is(n: ?*Node, name: ?[]const u8) bool {
            const x = n orelse return false;
            const nm = name orelse return false;
            return x.kind == .identifier and std.mem.eql(u8, x.data.identifier.name, nm);
        }
        fn go(c: *@This(), n: *Node) void {
            if (n.kind == .identifier and (is(n, c.s.args) or is(n, c.s.kwargs))) c.uses += 1;
            if (n.kind == .call) {
                if (is(n.data.call.star_args, c.s.args)) c.fwd += 1;
                if (is(n.data.call.star_kwargs, c.s.kwargs)) c.fwd += 1;
            }
            ast.forEachChild(n, c, go);
        }
    };
    var c = Ctx{ .s = s };
    for (w.data.function_def.body) |st| Ctx.go(&c, st);
    return c.uses > c.fwd;
}

const Star = struct { args: ?[]const u8 = null, kwargs: ?[]const u8 = null };
fn starParams(params: []ast.Param) Star {
    var s = Star{};
    for (params) |p| {
        if (p.is_vararg) s.args = p.name;
        if (p.is_kwarg) s.kwargs = p.name;
    }
    return s;
}

/// The names a statement binds (`ast.forEachBound`; not inside nested
/// functions, only their names).
fn boundNames(a: std.mem.Allocator, n: *Node, out: *std.ArrayList([]const u8)) !void {
    const Ctx = struct {
        a: std.mem.Allocator,
        out: *std.ArrayList([]const u8),
        fn put(ctx: *@This(), name: []const u8) void {
            ctx.out.append(ctx.a, name) catch {};
        }
    };
    var ctx = Ctx{ .a = a, .out = out };
    ast.forEachBound(n, &ctx, Ctx.put);
}

fn collectNonlocal(a: std.mem.Allocator, n: *Node, out: *std.ArrayList([]const u8)) !void {
    const Ctx = struct {
        a: std.mem.Allocator,
        out: *std.ArrayList([]const u8),
        fn put(ctx: *@This(), name: []const u8, global: bool) void {
            if (!global) ctx.out.append(ctx.a, name) catch {};
        }
    };
    var ctx = Ctx{ .a = a, .out = out };
    ast.forEachOuterDecl(n, &ctx, Ctx.put);
}

fn nonlocalToGlobal(n: *Node) void {
    if (n.kind == .nonlocal_stmt) {
        const names = n.data.nonlocal_stmt.names;
        n.kind = .global_stmt;
        n.data = .{ .global_stmt = .{ .names = names } };
        return;
    }
    if (n.kind == .function_def or n.kind == .class_def) return;
    const Ctx = struct {
        fn go(_: void, c: *Node) void {
            nonlocalToGlobal(c);
        }
    };
    ast.forEachChild(n, {}, Ctx.go);
}

/// Renombrado de nombres del decorador a sus globales (y del parámetro
/// función a la envuelta).
const Renames = struct {
    map: std.StringHashMap([]const u8),

    fn init(a: std.mem.Allocator) Renames {
        return .{ .map = std.StringHashMap([]const u8).init(a) };
    }

    /// `shadow`: nombres locales que no se tocan.
    fn apply(r: *Renames, n: *Node, shadow: []const []const u8) void {
        const Ctx = struct {
            r: *Renames,
            shadow: []const []const u8,
            fn get(ctx: *@This(), name: []const u8) ?[]const u8 {
                for (ctx.shadow) |s| if (std.mem.eql(u8, s, name)) return null;
                return ctx.r.map.get(name);
            }
            fn go(ctx: *@This(), c: *Node) void {
                switch (c.kind) {
                    .identifier => if (ctx.get(c.data.identifier.name)) |nm| {
                        c.data.identifier.name = nm;
                    },
                    .assign => if (c.data.assign.target_node == null) {
                        if (ctx.get(c.data.assign.target)) |nm| c.data.assign.target = nm;
                    },
                    .aug_assign => if (c.data.aug_assign.target_node == null) {
                        if (ctx.get(c.data.aug_assign.target)) |nm| c.data.aug_assign.target = nm;
                    },
                    // The other bindings, so reads and writes agree.
                    .for_stmt => if (ctx.get(c.data.for_stmt.var_name)) |nm| {
                        c.data.for_stmt.var_name = nm;
                    },
                    .tuple_unpack => for (c.data.tuple_unpack.targets) |*t| {
                        if (ctx.get(t.*)) |nm| t.* = nm;
                    },
                    .walrus_expr => if (ctx.get(c.data.walrus_expr.name)) |nm| {
                        c.data.walrus_expr.name = nm;
                    },
                    .list_comp, .set_comp => for (if (c.kind == .list_comp) c.data.list_comp.clauses else c.data.set_comp.clauses) |*cl| {
                        if (ctx.get(cl.var_name)) |nm| cl.var_name = nm;
                    },
                    .dict_comp => for (c.data.dict_comp.clauses) |*cl| {
                        if (ctx.get(cl.var_name)) |nm| cl.var_name = nm;
                    },
                    .with_stmt => for (c.data.with_stmt.items) |*it| {
                        if (it.var_name) |vn| if (ctx.get(vn)) |nm| {
                            it.var_name = nm;
                        };
                    },
                    .function_def => if (ctx.get(c.data.function_def.name)) |nm| {
                        c.data.function_def.name = nm;
                    },
                    .class_def => if (ctx.get(c.data.class_def.name)) |nm| {
                        c.data.class_def.name = nm;
                    },
                    .try_stmt => for (c.data.try_stmt.handlers) |*h| {
                        if (h.name) |hn| if (ctx.get(hn)) |nm| {
                            h.name = nm;
                        };
                        // A handler's class read from a name renamed here
                        // (`except exc` with `exc` the decorator's parameter).
                        // (A list of its own: a clone shares the original's.)
                        var copied = false;
                        for (h.types, 0..) |t, ti| {
                            const base = t[0 .. std.mem.indexOfScalar(u8, t, '.') orelse t.len];
                            const nm = ctx.get(base) orelse continue;
                            if (!copied) {
                                h.types = ctx.r.map.allocator.dupe([]const u8, h.types) catch return;
                                copied = true;
                            }
                            h.types[ti] = std.mem.concat(ctx.r.map.allocator, u8, &.{ nm, t[base.len..] }) catch t;
                        }
                    },
                    // What an import binds (`ast.forEachBound`): the alias,
                    // the name imported, or a plain import's top package
                    // (`import a.b` binds `a`: `import a as <new>`).
                    .import_stmt => {
                        const im = &c.data.import_stmt;
                        if (im.is_from) {
                            for (im.names) |*inm| if (ctx.get(inm.alias orelse inm.name)) |nm| {
                                inm.alias = nm;
                            };
                        } else if (ctx.get(im.alias orelse im.module[0 .. std.mem.indexOfScalar(u8, im.module, '.') orelse im.module.len])) |nm| {
                            if (im.alias == null) im.module = im.module[0 .. std.mem.indexOfScalar(u8, im.module, '.') orelse im.module.len];
                            im.alias = nm;
                        }
                    },
                    .nonlocal_stmt, .global_stmt => {
                        const names = if (c.kind == .nonlocal_stmt) c.data.nonlocal_stmt.names else c.data.global_stmt.names;
                        for (names) |*nm| if (ctx.r.map.get(nm.*)) |m| {
                            nm.* = m;
                        };
                    },
                    else => {},
                }
                ast.forEachChild(c, ctx, go);
            }
        };
        var ctx = Ctx{ .r = r, .shadow = shadow };
        Ctx.go(&ctx, n);
    }
};

/// `f(*args, **kwargs)` en el envoltorio: la llamada con los parámetros de
/// la función envuelta, uno a uno.
const Forward = struct {
    a: std.mem.Allocator,
    params: []ast.Param,
    star_args: ?[]const u8,
    star_kwargs: ?[]const u8,

    fn isName(n: ?*Node, name: ?[]const u8) bool {
        const x = n orelse return false;
        const nm = name orelse return false;
        return x.kind == .identifier and std.mem.eql(u8, x.data.identifier.name, nm);
    }

    fn visit(f: *Forward, n: *Node) void {
        if (n.kind == .call) {
            const c = &n.data.call;
            const fwd_a = isName(c.star_args, f.star_args);
            const fwd_k = isName(c.star_kwargs, f.star_kwargs);
            if (fwd_a or fwd_k) {
                var args = std.ArrayList(*Node).empty;
                args.appendSlice(f.a, c.args) catch return;
                var kws = std.ArrayList(ast.KwArg).empty;
                kws.appendSlice(f.a, c.kwargs) catch return;
                c.star_args = if (fwd_a) null else c.star_args;
                c.star_kwargs = if (fwd_k) null else c.star_kwargs;
                // (A parameter the call names itself, `f(*a, attempt=i, **k)`:
                // that value, not the wrapper's; the ones after it go by name,
                // their places shifted.)
                var by_name = false;
                for (f.params) |p| {
                    const id = ident(f.a, n, p.name) catch return;
                    var named = false;
                    for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, p.name)) {
                        named = true;
                    };
                    if (p.is_vararg) {
                        if (fwd_a) c.star_args = id;
                    } else if (p.is_kwarg) {
                        if (fwd_k) c.star_kwargs = id;
                    } else if (named) {
                        by_name = true;
                    } else if (p.kw_only) {
                        if (fwd_k) kws.append(f.a, .{ .name = p.name, .value = id }) catch return;
                    } else if (fwd_a) {
                        if (by_name) kws.append(f.a, .{ .name = p.name, .value = id }) catch return else args.append(f.a, id) catch return;
                    }
                }
                c.args = args.items;
                c.kwargs = kws.items;
            }
        }
        ast.forEachChild(n, f, visit);
    }
};

/// En un método decorado, la original es el otro método: `inner(self, x)`
/// → `Clase.inner(self, x)`, y `inner` como valor (`f.__name__`) la función
/// de la clase.
const MethodCall = struct {
    a: std.mem.Allocator,
    inner: []const u8,
    class_name: []const u8,
    fn visit(m: *MethodCall, n: *Node) void {
        if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, m.inner)) {
            const cls = ident(m.a, n, m.class_name) catch return;
            n.* = .{ .kind = .member, .line = n.line, .col = n.col, .file = n.file, .data = .{ .member = .{ .target = cls, .name = m.inner } } };
            return;
        }
        ast.forEachChild(n, m, visit);
    }
};

/// `@functools.total_ordering`: the comparisons the class does not define,
/// from the one it does (`__lt__`, `__le__`, `__gt__` or `__ge__`) and
/// `__eq__`, as CPython derives them.
fn totalOrdering(x: *Expander, c: *Node) !void {
    var cd = &c.data.class_def;
    const has = struct {
        fn f(ms: []*Node, n: []const u8) bool {
            for (ms) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, n)) return true;
            return false;
        }
    }.f;
    const roots = [_][]const u8{ "__lt__", "__le__", "__gt__", "__ge__" };
    var root: ?[]const u8 = null;
    for (roots) |r| if (has(cd.methods, r)) {
        root = r;
        break;
    };
    const rt = root orelse return;
    // Each derived method, written in terms of the root and `__eq__`.
    const Def = struct { name: []const u8, body: []const u8 };
    const defs: []const Def = if (std.mem.eql(u8, rt, "__lt__")) &.{
        .{ .name = "__gt__", .body = "not self.__lt__(other) and not self.__eq__(other)" },
        .{ .name = "__le__", .body = "self.__lt__(other) or self.__eq__(other)" },
        .{ .name = "__ge__", .body = "not self.__lt__(other)" },
    } else if (std.mem.eql(u8, rt, "__le__")) &.{
        .{ .name = "__ge__", .body = "not self.__le__(other) or self.__eq__(other)" },
        .{ .name = "__lt__", .body = "self.__le__(other) and not self.__eq__(other)" },
        .{ .name = "__gt__", .body = "not self.__le__(other)" },
    } else if (std.mem.eql(u8, rt, "__gt__")) &.{
        .{ .name = "__lt__", .body = "not self.__gt__(other) and not self.__eq__(other)" },
        .{ .name = "__ge__", .body = "self.__gt__(other) or self.__eq__(other)" },
        .{ .name = "__le__", .body = "not self.__gt__(other)" },
    } else &.{
        .{ .name = "__le__", .body = "not self.__ge__(other) or self.__eq__(other)" },
        .{ .name = "__gt__", .body = "self.__ge__(other) and not self.__eq__(other)" },
        .{ .name = "__lt__", .body = "not self.__ge__(other)" },
    };
    var src = std.ArrayList(u8).empty;
    try src.appendSlice(x.a, "class __ZyTO:\n");
    var any = false;
    for (defs) |d| {
        if (has(cd.methods, d.name)) continue;
        try src.print(x.a, "    def {s}(self, other):\n        return {s}\n", .{ d.name, d.body });
        any = true;
    }
    if (!any) return;
    const prog = try parseSnippet(x.a, src.items);
    const extra = prog[0].data.class_def.methods;
    for (extra) |m| {
        m.data.function_def.class_name = cd.name;
        setPos(m, c);
    }
    cd.methods = try std.mem.concat(x.a, *Node, &.{ cd.methods, extra });
}
