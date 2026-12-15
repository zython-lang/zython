//! Loops and scopes: loop variables used after the loop, star unpacking
//! sources, `async for`, comprehension scopes, unpacking expansion.
//!
//! Part of `desugar.zig` (split from it; the index re-exports every name).

const std = @import("std");
const ast = @import("../ast.zig");
const lexer = @import("../lexer.zig");
const parser = @import("../parser.zig");
const decorators = @import("../decorators.zig");
const clone = @import("../ast/clone.zig");
const Node = ast.Node;
const static_none = @import("../static_none.zig");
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
const unittestMain = @import("modules_and_libs.zig").unittestMain;
const initSubclass = @import("classes.zig").initSubclass;
const hasReturn = @import("classes.zig").hasReturn;
const poolMethods = @import("modules_and_libs.zig").poolMethods;
const reGroupCount = @import("modules_and_libs.zig").reGroupCount;
const reCalls = @import("modules_and_libs.zig").reCalls;
const docOf = @import("classes.zig").docOf;
const classDoc = @import("classes.zig").classDoc;
const docStrings = @import("classes.zig").docStrings;
const delNames = @import("exceptions_and_with.zig").delNames;
const deletedRest = @import("exceptions_and_with.zig").deletedRest;
const raiseUnbound = @import("exceptions_and_with.zig").raiseUnbound;
const noneDefaultArgs = @import("default_args.zig").noneDefaultArgs;
const guardedDefault = @import("default_args.zig").guardedDefault;

/// `a, *b, c = <iterable>`: any iterable (a `range`, a generator, a set, a
/// string) is taken as `list(<iterable>)` first, which is what Python does
/// to fill the starred target. Lists and tuples are left as they are.
pub fn starUnpackSources(a: std.mem.Allocator, program: *Node) void {
    const V = struct {
        a: std.mem.Allocator,
        fn go(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, go);
            if (n.kind != .tuple_unpack or n.data.tuple_unpack.star_index == null) return;
            const val = n.data.tuple_unpack.value;
            if (val.kind == .list or val.kind == .tuple or val.kind == .list_comp) return;
            if (val.kind == .call and val.data.call.callee.kind == .identifier and
                (std.mem.eql(u8, val.data.call.callee.data.identifier.name, "list") or
                std.mem.eql(u8, val.data.call.callee.data.identifier.name, "tuple"))) return;
            // Only what is surely not a list or tuple already.
            const wrap = val.kind == .call or val.kind == .string_literal or val.kind == .set or val.kind == .set_comp;
            if (!wrap) return;
            const callee = v.a.create(Node) catch return;
            callee.* = .{ .kind = .identifier, .line = val.line, .col = val.col, .file = val.file, .data = .{ .identifier = .{ .name = "list" } } };
            const args = v.a.alloc(*Node, 1) catch return;
            args[0] = val;
            const call = v.a.create(Node) catch return;
            call.* = .{ .kind = .call, .line = val.line, .col = val.col, .file = val.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
            n.data.tuple_unpack.value = call;
        }
    };
    var v = V{ .a = a };
    for (program.data.program.body) |st| v.go(st);
}


/// En Python la variable de un `for` sigue existiendo después del bucle con
/// su último valor. Si se usa fuera del bucle, el bucle se reescribe
///     for i in xs: cuerpo   →   for __zy_it_i in xs: i = __zy_it_i; cuerpo
/// y `i` pasa a ser una variable normal que se asigna en cada vuelta. Se
/// aplica a cada cuerpo de función, de método y del módulo.
pub fn loopVarsAfter(a: std.mem.Allocator, scope: []*Node, n: *usize) !void {
    var loops = std.ArrayList(*Node).empty;
    for (scope) |st| collectFors(a, st, &loops) catch {};
    for (loops.items) |f| {
        const name = f.data.for_stmt.var_name;
        if (name.len == 0 or std.mem.startsWith(u8, name, "__")) continue;
        // El `else` del bucle corre después de la última vuelta: también es
        // "fuera" (`for i in ...: ... else: print(i)`).
        const in_else = if (f.data.for_stmt.orelse_body) |ob| blk: {
            break :blk scanAfter(ob, name) == .read;
        } else false;
        if (!in_else and !usedOutside(scope, f, name)) continue;
        const it = try std.fmt.allocPrint(a, "__zy_it_{s}_{d}", .{ name, n.* });
        n.* += 1;
        const src = try a.create(Node);
        src.* = .{ .kind = .identifier, .line = f.line, .col = f.col, .data = .{ .identifier = .{ .name = it } } };
        const asn = try a.create(Node);
        asn.* = .{ .kind = .assign, .line = f.line, .col = f.col, .data = .{ .assign = .{ .target = name, .value = src } } };
        const body = f.data.for_stmt.body;
        const nb = try a.alloc(*Node, body.len + 1);
        nb[0] = asn;
        @memcpy(nb[1..], body);
        f.data.for_stmt.var_name = it;
        f.data.for_stmt.body = nb;
    }
    // Las funciones y métodos anidados son otros ámbitos.
    for (scope) |st| switch (st.kind) {
        .function_def => try loopVarsAfter(a, st.data.function_def.body, n),
        .class_def => for (st.data.class_def.methods) |m| try loopVarsAfter(a, m.data.function_def.body, n),
        else => {},
    };
}


/// Los `for` de un ámbito (sin entrar en funciones ni clases).
pub fn collectFors(a: std.mem.Allocator, n: *Node, out: *std.ArrayList(*Node)) !void {
    if (n.kind == .function_def or n.kind == .class_def) return;
    if (n.kind == .for_stmt) try out.append(a, n);
    const Ctx = struct { a: std.mem.Allocator, out: *std.ArrayList(*Node) };
    const visit = struct {
        fn f(c: Ctx, x: *Node) void {
            collectFors(c.a, x, c.out) catch {};
        }
    }.f;
    ast.forEachChild(n, Ctx{ .a = a, .out = out }, visit);
}


/// ¿Se lee `name` después del bucle `loop` antes de volver a asignarse? Se
/// recorre el bloque del bucle desde la sentencia siguiente y, al acabarse,
/// el bloque que lo contiene, hacia fuera: una asignación a `name` en ese
/// camino (`p = otra_cosa()`) corta la búsqueda, y así un nombre reutilizado
/// con otro tipo no se ata a la variable del bucle. Si el bucle no está en un
/// bloque que se pueda seguir, la regla general (cualquier aparición).
pub fn usedOutside(scope: []*Node, loop: *Node, name: []const u8) bool {
    var path: [32]Level = undefined;
    var depth: usize = 0;
    if (findPath(scope, loop, &path, &depth)) {
        var d = depth;
        while (d > 0) {
            d -= 1;
            const lv = path[d];
            switch (scanAfter(lv.block[lv.index + 1 ..], name)) {
                .read => return true,
                .killed => return false,
                .none => {},
            }
            // A `try`'s body is followed by its handlers, `else` and
            // `finally`; a handler or the `else` by the `finally` (which may
            // or may not run: only a read counts).
            if (lv.try_stmt) |ts| {
                const t = ts.data.try_stmt;
                if (lv.try_body) {
                    for (t.handlers) |h| if (scanAfter(h.body, name) == .read) return true;
                    if (t.orelse_body) |ob| if (scanAfter(ob, name) == .read) return true;
                }
                if (t.finally_body) |fb| if (fb.ptr != lv.block.ptr and scanAfter(fb, name) == .read) return true;
            }
            // Dentro de otro bucle, lo de antes en su cuerpo también va después.
            if (lv.in_loop) switch (scanAfter(lv.block[0..lv.index], name)) {
                .read => return true,
                else => {},
            };
        }
        return false;
    }
    return usedAnywhere(scope, loop, name);
}


pub const Level = struct {
    block: []*Node,
    index: usize,
    in_loop: bool,
    /// The `try` whose body, handler, `else` or `finally` the block is
    /// (`try_body`: its body): what runs after it there.
    try_stmt: ?*Node = null,
    try_body: bool = false,
};


/// El camino de bloques hasta `target` (de fuera a dentro).
pub fn findPath(block: []*Node, target: *Node, path: *[32]Level, depth: *usize) bool {
    return findPathIn(block, target, path, depth, false, null, false);
}

pub fn findPathIn(block: []*Node, target: *Node, path: *[32]Level, depth: *usize, in_loop: bool, try_stmt: ?*Node, try_body: bool) bool {
    if (depth.* >= path.len) return false;
    for (block, 0..) |st, i| {
        path[depth.*] = .{ .block = block, .index = i, .in_loop = in_loop, .try_stmt = try_stmt, .try_body = try_body };
        depth.* += 1;
        if (st == target) return true;
        const found = switch (st.kind) {
            .if_stmt => findPathIn(st.data.if_stmt.then_body, target, path, depth, false, null, false) or
                (if (st.data.if_stmt.else_body) |eb| findPathIn(eb, target, path, depth, false, null, false) else false),
            .for_stmt => findPathIn(st.data.for_stmt.body, target, path, depth, true, null, false),
            .while_stmt => findPathIn(st.data.while_stmt.body, target, path, depth, true, null, false),
            .with_stmt => findPathIn(st.data.with_stmt.body, target, path, depth, false, null, false),
            .try_stmt => blk: {
                const t = st.data.try_stmt;
                if (findPathIn(t.body, target, path, depth, false, st, true)) break :blk true;
                for (t.handlers) |h| if (findPathIn(h.body, target, path, depth, false, st, false)) break :blk true;
                if (t.orelse_body) |ob| if (findPathIn(ob, target, path, depth, false, st, false)) break :blk true;
                if (t.finally_body) |fb| if (findPathIn(fb, target, path, depth, false, st, false)) break :blk true;
                break :blk false;
            },
            else => false,
        };
        if (found) return true;
        depth.* -= 1;
    }
    return false;
}


pub const Scan = enum { read, killed, none };


/// Recorre sentencias en orden: ¿se lee `name` antes de asignarlo?
pub fn scanAfter(stmts: []*Node, name: []const u8) Scan {
    for (stmts) |st| {
        // `name += v` reads it.
        if (st.kind == .aug_assign and st.data.aug_assign.target_node == null and
            std.mem.eql(u8, st.data.aug_assign.target, name)) return .read;
        if (st.kind == .assign and st.data.assign.target_node == null and
            std.mem.eql(u8, st.data.assign.target, name))
        {
            if (mentions(st.data.assign.value, name)) return .read;
            return .killed;
        }
        // Un bloque compuesto: su cabecera y, dentro, en orden. Que lo
        // reasigne dentro no mata el nombre fuera (el bloque puede no
        // ejecutarse), así que se sigue con lo que viene detrás.
        switch (st.kind) {
            .for_stmt => {
                const f = st.data.for_stmt;
                if (mentions(f.iter, name)) return .read;
                if (std.mem.eql(u8, f.var_name, name)) continue; // lo ata él
                if (scanAfter(f.body, name) == .read) return .read;
                continue;
            },
            .while_stmt => {
                if (mentions(st.data.while_stmt.cond, name)) return .read;
                if (scanAfter(st.data.while_stmt.body, name) == .read) return .read;
                continue;
            },
            // A `with` runs its body: its items, then the body in order
            // (`with critical(): x = t[k]; x += v` binds `x` before reading).
            .with_stmt => {
                const w = st.data.with_stmt;
                for (w.items) |it| {
                    if (mentions(it.expr, name)) return .read;
                    if (it.var_name) |al| if (std.mem.eql(u8, al, name)) return .killed;
                }
                switch (scanAfter(w.body, name)) {
                    .read => return .read,
                    .killed => return .killed,
                    .none => continue,
                }
            },
            // A `try` body may stop anywhere: only a read in it counts.
            .try_stmt => {
                const t = st.data.try_stmt;
                if (scanAfter(t.body, name) == .read) return .read;
                for (t.handlers) |h| if (scanAfter(h.body, name) == .read) return .read;
                if (t.orelse_body) |ob| if (scanAfter(ob, name) == .read) return .read;
                if (t.finally_body) |fb| if (scanAfter(fb, name) == .read) return .read;
                continue;
            },
            .if_stmt => {
                const i = st.data.if_stmt;
                if (mentions(i.cond, name)) return .read;
                const a = scanAfter(i.then_body, name);
                const b = if (i.else_body) |eb| scanAfter(eb, name) else .none;
                if (a == .read or b == .read) return .read;
                if (a == .killed and b == .killed) return .killed;
                continue;
            },
            else => {},
        }
        if (mentions(st, name)) return .read;
    }
    return .none;
}


pub fn mentions(n: *Node, name: []const u8) bool {
    const Ctx = struct { name: []const u8, hit: *bool };
    const visit = struct {
        fn f(c: Ctx, x: *Node) void {
            if (c.hit.*) return;
            if (x.kind == .identifier and std.mem.eql(u8, x.data.identifier.name, c.name)) {
                c.hit.* = true;
                return;
            }
            ast.forEachChild(x, c, f);
        }
    }.f;
    var hit = false;
    visit(.{ .name = name, .hit = &hit }, n);
    return hit;
}


/// ¿Aparece `name` en el ámbito fuera del bucle `loop`?
pub fn usedAnywhere(scope: []*Node, loop: *Node, name: []const u8) bool {
    const Ctx = struct { loop: *Node, name: []const u8, hit: *bool };
    const visit = struct {
        fn f(c: Ctx, n: *Node) void {
            if (n == c.loop or c.hit.*) return;
            if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, c.name)) {
                c.hit.* = true;
                return;
            }
            // Otro `for` que ata el mismo nombre: dentro, el nombre es el suyo.
            if (n.kind == .for_stmt and std.mem.eql(u8, n.data.for_stmt.var_name, c.name)) {
                f(c, n.data.for_stmt.iter);
                return;
            }
            ast.forEachChild(n, c, f);
        }
    }.f;
    var hit = false;
    for (scope) |st| visit(.{ .loop = loop, .name = name, .hit = &hit }, st);
    return hit;
}


pub fn walkBody(a: std.mem.Allocator, body_ptr: *[]*Node, classes: *std.StringHashMap(void)) !void {
    body_ptr.* = try expandUnpacks(a, body_ptr.*);
    const body = body_ptr.*;
    for (body) |st| {
        try bareRaise(a, st, classes);
        powCalls(st);
        switch (st.kind) {
            .function_def => {
                try mutableDefault(a, st);
                try walkBody(a, &st.data.function_def.body, classes);
            },
            .class_def => {
                for (st.data.class_def.methods) |m| {
                    try mutableDefault(a, m);
                    try walkBody(a, &m.data.function_def.body, classes);
                }
            },
            .if_stmt => {
                try walkBody(a, &st.data.if_stmt.then_body, classes);
                if (st.data.if_stmt.else_body != null) try walkBody(a, &st.data.if_stmt.else_body.?, classes);
            },
            .while_stmt => {
                try walkBody(a, &st.data.while_stmt.body, classes);
                if (st.data.while_stmt.orelse_body != null) try walkBody(a, &st.data.while_stmt.orelse_body.?, classes);
            },
            .for_stmt => {
                try walkBody(a, &st.data.for_stmt.body, classes);
                if (st.data.for_stmt.orelse_body != null) try walkBody(a, &st.data.for_stmt.orelse_body.?, classes);
            },
            .with_stmt => try walkBody(a, &st.data.with_stmt.body, classes),
            .try_stmt => {
                const t = &st.data.try_stmt;
                try walkBody(a, &t.body, classes);
                for (t.handlers) |*h| try walkBody(a, &h.body, classes);
                if (t.orelse_body != null) try walkBody(a, &t.orelse_body.?, classes);
                if (t.finally_body != null) try walkBody(a, &t.finally_body.?, classes);
            },
            .match_stmt => for (st.data.match_stmt.cases) |*c| try walkBody(a, &c.body, classes),
            else => {},
        }
    }
}


/// `self.x, a[i] = v` → `__tu0, __tu1 = v` + `self.x = __tu0` + `a[i] = __tu1`.
///
/// Es exactamente el orden de Python: primero se evalúa el lado derecho entero
/// (así `a[i], a[j] = a[j], a[i]` intercambia), después se asigna a cada destino
/// de izquierda a derecha.
pub fn expandUnpacks(a: std.mem.Allocator, body: []*Node) ![]*Node {
    var any = false;
    for (body) |st| {
        if (st.kind == .tuple_unpack and st.data.tuple_unpack.target_nodes.len > 0) any = true;
    }
    if (!any) return body;
    var out = std.ArrayList(*Node).empty;
    for (body) |st| {
        try out.append(a, st);
        if (st.kind != .tuple_unpack) continue;
        const tu = &st.data.tuple_unpack;
        const nodes = tu.target_nodes;
        if (nodes.len == 0) continue;
        tu.target_nodes = &.{};
        for (nodes, 0..) |maybe, i| {
            const tn = maybe orelse continue;
            const src = try a.create(Node);
            src.* = .{ .kind = .identifier, .line = st.line, .col = st.col, .data = .{ .identifier = .{ .name = tu.targets[i] } } };
            // A nested target: another unpack of the temporary (itself
            // expanded if it nests further).
            if (tn.kind == .tuple or tn.kind == .list) {
                const els = if (tn.kind == .tuple) tn.data.tuple.elements else tn.data.list.elements;
                const names = try a.alloc([]const u8, els.len);
                const sub = try a.alloc(?*Node, els.len);
                var star: ?usize = null;
                for (els, 0..) |e0, k| {
                    var e = e0;
                    if (e.kind == .star_expr) {
                        star = k;
                        e = e.data.star_expr.value;
                    }
                    if (e.kind == .identifier) {
                        names[k] = e.data.identifier.name;
                        sub[k] = null;
                    } else {
                        names[k] = try std.fmt.allocPrint(a, "{s}_{d}", .{ tu.targets[i], k });
                        sub[k] = e;
                    }
                }
                const inner = try a.create(Node);
                inner.* = .{ .kind = .tuple_unpack, .line = st.line, .col = st.col, .file = st.file, .data = .{ .tuple_unpack = .{
                    .targets = names,
                    .value = src,
                    .star_index = star,
                    .target_nodes = sub,
                } } };
                const one = try a.alloc(*Node, 1);
                one[0] = inner;
                const expanded = try expandUnpacks(a, one);
                try out.appendSlice(a, expanded);
                continue;
            }
            const asn = try a.create(Node);
            // (A plain name, given a temporary for the order: `name = tmp`.)
            asn.* = if (tn.kind == .identifier)
                .{ .kind = .assign, .line = st.line, .col = st.col, .file = st.file, .data = .{ .assign = .{ .target = tn.data.identifier.name, .value = src } } }
            else
                .{ .kind = .assign, .line = st.line, .col = st.col, .data = .{ .assign = .{
                    .target = "",
                    .value = src,
                    .target_node = tn,
                } } };
            try out.append(a, asn);
        }
    }
    return out.toOwnedSlice(a);
}


/// `async for v in obj:` sobre un objeto con `__aiter__`/`__anext__`:
///
///     if True:
///         it = obj.__aiter__()
///         while True:
///             try:
///                 v = await it.__anext__()
///             except StopAsyncIteration:
///                 <else del bucle>
///                 break
///             <cuerpo>
///
/// Sobre un generador asíncrono (`async def` con `yield`) queda como un `for`.
pub fn asyncFors(a: std.mem.Allocator, program: *Node) !void {
    // `async with`: la clase con `__aenter__`/`__aexit__` recibe además
    // `__enter__`/`__exit__` con el mismo cuerpo (una corrutina llamada
    // desde el `with` corre en el acto, como con `await`).
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = &st.data.class_def;
        var extra = std.ArrayList(*Node).empty;
        // `__aiter__`/`__anext__` give `__iter__`/`__next__` too, for an
        // `async for` clause of a comprehension (read as a plain `for`).
        const pairs = [_][2][]const u8{ .{ "__aenter__", "__enter__" }, .{ "__aexit__", "__exit__" }, .{ "__aiter__", "__iter__" }, .{ "__anext__", "__next__" } };
        for (pairs) |pr| {
            var src: ?*Node = null;
            var has = false;
            for (cd.methods) |m| if (m.kind == .function_def) {
                if (std.mem.eql(u8, m.data.function_def.name, pr[0])) src = m;
                if (std.mem.eql(u8, m.data.function_def.name, pr[1])) has = true;
            };
            if (has) continue;
            const m = src orelse continue;
            const c = try clone.node(a, m);
            c.data.function_def.name = pr[1];
            // Its end is a StopIteration there.
            if (std.mem.eql(u8, pr[1], "__next__")) stopAsyncToStop(c);
            try extra.append(a, c);
        }
        if (extra.items.len > 0) cd.methods = try std.mem.concat(a, *Node, &.{ cd.methods, extra.items });
    }
    // The async generators by name: of the module, of its classes, and the
    // ones defined inside functions (`async def ticks(n)` in a coroutine).
    var agens = std.StringHashMap(void).init(a);
    const G = struct {
        fn go(set: *std.StringHashMap(void), n: *Node) void {
            if (n.kind == .function_def and n.data.function_def.is_async and n.data.function_def.is_generator) set.put(n.data.function_def.name, {}) catch {};
            if (n.kind == .class_def) for (n.data.class_def.methods) |m| go(set, m);
            ast.forEachChild(n, set, go);
        }
    };
    for (program.data.program.body) |st| G.go(&agens, st);
    // A def that only gives one back (`return __zy_gen0_ticks(n)`, the
    // wrapper `liftNestedGenerators` leaves for a nested one) makes one too.
    const W = struct {
        set: *std.StringHashMap(void),
        added: bool = false,
        fn go(w: *@This(), n: *Node) void {
            if (n.kind == .function_def and !w.set.contains(n.data.function_def.name)) {
                const b = n.data.function_def.body;
                if (b.len >= 1) {
                    const last = b[b.len - 1];
                    if (last.kind == .return_stmt) if (last.data.return_stmt.value) |rv| {
                        if (rv.kind == .call and rv.data.call.callee.kind == .identifier and w.set.contains(rv.data.call.callee.data.identifier.name)) {
                            w.set.put(n.data.function_def.name, {}) catch {};
                            w.added = true;
                        }
                    };
                }
            }
            if (n.kind == .class_def) for (n.data.class_def.methods) |m| go(w, m);
            ast.forEachChild(n, w, go);
        }
    };
    while (true) {
        var w = W{ .set = &agens };
        for (program.data.program.body) |st| w.go(st);
        if (!w.added) break;
    }
    const V = struct {
        a: std.mem.Allocator,
        agens: *std.StringHashMap(void),
        n: usize = 0,
        fn mk(v: *@This(), at: *Node, kind: ast.NodeKind, data: Node.Data) !*Node {
            const n = try v.a.create(Node);
            n.* = .{ .kind = kind, .data = data, .line = at.line, .col = at.col, .file = at.file };
            return n;
        }
        fn isAgenCall(v: *@This(), e: *Node) bool {
            if (e.kind != .call) return false;
            const cal = e.data.call.callee;
            const name = switch (cal.kind) {
                .identifier => cal.data.identifier.name,
                .member => cal.data.member.name,
                else => return false,
            };
            return v.agens.contains(name);
        }
        fn lower(v: *@This(), n: *Node) !void {
            const f = n.data.for_stmt;
            if (v.isAgenCall(f.iter)) return;
            const it_name = try std.fmt.allocPrint(v.a, "__zy_ait{d}", .{v.n});
            v.n += 1;
            const aiter = try v.mk(n, .call, .{ .call = .{ .callee = try v.mk(n, .member, .{ .member = .{ .target = f.iter, .name = "__aiter__" } }), .args = &.{} } });
            const init = try v.mk(n, .assign, .{ .assign = .{ .target = it_name, .value = aiter } });
            const anext = try v.mk(n, .call, .{ .call = .{ .callee = try v.mk(n, .member, .{ .member = .{ .target = try v.mk(n, .identifier, .{ .identifier = .{ .name = it_name } }), .name = "__anext__" } }), .args = &.{}, .direct = true } });
            const aw_args = try v.a.alloc(*Node, 1);
            aw_args[0] = anext;
            const aw = try v.mk(n, .call, .{ .call = .{ .callee = try v.mk(n, .identifier, .{ .identifier = .{ .name = "__zy_await" } }), .args = aw_args } });
            const get = try v.a.alloc(*Node, 1);
            get[0] = try v.mk(n, .assign, .{ .assign = .{ .target = f.var_name, .value = aw } });
            var stop = std.ArrayList(*Node).empty;
            if (f.orelse_body) |eb| for (eb) |st| try stop.append(v.a, st);
            try stop.append(v.a, try v.mk(n, .break_stmt, .{ .break_stmt = {} }));
            const types_ = try v.a.alloc([]const u8, 1);
            types_[0] = "StopAsyncIteration";
            const handlers = try v.a.alloc(ast.ExceptHandler, 1);
            const stop_body = try stop.toOwnedSlice(v.a);
            handlers[0] = .{ .body = stop_body, .types = types_ };
            const tr = try v.mk(n, .try_stmt, .{ .try_stmt = .{ .body = get, .handlers = handlers, .except_body = stop_body, .except_types = types_ } });
            var wbody = std.ArrayList(*Node).empty;
            try wbody.append(v.a, tr);
            for (f.body) |st| try wbody.append(v.a, st);
            const loop = try v.mk(n, .while_stmt, .{ .while_stmt = .{ .cond = try v.mk(n, .bool_literal, .{ .bool_literal = .{ .value = true } }), .body = try wbody.toOwnedSlice(v.a) } });
            const then = try v.a.alloc(*Node, 2);
            then[0] = init;
            then[1] = loop;
            n.kind = .if_stmt;
            n.data = .{ .if_stmt = .{ .cond = try v.mk(n, .bool_literal, .{ .bool_literal = .{ .value = true } }), .then_body = then, .else_body = null } };
        }
        fn visit(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, visit);
            if (n.kind == .for_stmt and n.data.for_stmt.is_async) v.lower(n) catch {};
        }
    };
    var v = V{ .a = a, .agens = &agens };
    for (program.data.program.body) |st| V.visit(&v, st);
}


/// `raise StopAsyncIteration` inside `n` becomes `raise StopIteration`.
fn stopAsyncToStop(n: *Node) void {
    const S = struct {
        fn go(s: *@This(), x: *Node) void {
            if (x.kind == .raise_stmt) if (x.data.raise_stmt.value) |v| {
                const id = if (v.kind == .call) v.data.call.callee else v;
                if (id.kind == .identifier and std.mem.eql(u8, id.data.identifier.name, "StopAsyncIteration"))
                    id.data.identifier.name = "StopIteration";
            };
            ast.forEachChild(x, s, @This().go);
        }
    };
    var s = S{};
    S.go(&s, n);
}

/// La variable de una comprensión (`[f(i) for i in xs]`) es local a ella en
/// Python 3: se le da un nombre único, para que no se confunda con una `i` de
/// fuera (un campo de un generador, una variable del bucle exterior).
pub fn compScopes(a: std.mem.Allocator, program: *Node) !void {
    const V = struct {
        const Self = @This();
        a: std.mem.Allocator,
        n: usize = 0,
        fn rename(v: *@This(), node: *Node, from: []const u8, to: []const u8) void {
            switch (node.kind) {
                .identifier => if (std.mem.eql(u8, node.data.identifier.name, from)) {
                    node.data.identifier.name = to;
                },
                // Una lambda con un parámetro del mismo nombre lo tapa dentro.
                .lambda_expr => {
                    for (node.data.lambda_expr.params) |p| {
                        if (p.default) |d| v.rename(d, from, to);
                    }
                    for (node.data.lambda_expr.params) |p| if (std.mem.eql(u8, p.name, from)) return;
                    v.rename(node.data.lambda_expr.body, from, to);
                    return;
                },
                else => {},
            }
            const R = struct {
                v: *Self,
                from: []const u8,
                to: []const u8,
                fn f(r: *@This(), x: *Node) void {
                    r.v.rename(x, r.from, r.to);
                }
            };
            var r = R{ .v = v, .from = from, .to = to };
            if (node.kind != .identifier) ast.forEachChild(node, &r, R.f);
        }
        fn fix(v: *@This(), clauses: []ast.CompClause, parts: []const *Node) !void {
            for (clauses, 0..) |*cl, ci| {
                const old = cl.var_name;
                if (std.mem.startsWith(u8, old, "__")) continue;
                v.n += 1;
                const nw = try std.fmt.allocPrint(v.a, "__zy_c{d}_{s}", .{ v.n, old });
                cl.var_name = nw;
                // Lo que ve esta variable: las condiciones y los iterables de
                // las cláusulas siguientes, y el elemento.
                for (clauses[ci..], ci..) |*c2, k| {
                    if (k > ci) v.rename(c2.iter, old, nw);
                    if (c2.cond) |cd| v.rename(cd, old, nw);
                }
                for (parts) |p| v.rename(p, old, nw);
            }
        }
        fn visit(v: *@This(), node: *Node) void {
            ast.forEachChild(node, v, visit);
            switch (node.kind) {
                .list_comp, .set_comp => {
                    const c = if (node.kind == .list_comp) &node.data.list_comp else &node.data.set_comp;
                    v.fix(c.clauses, &.{c.element}) catch {};
                },
                .dict_comp => {
                    const c = &node.data.dict_comp;
                    v.fix(c.clauses, &.{ c.key, c.value }) catch {};
                },
                else => {},
            }
        }
    };
    var v = V{ .a = a };
    for (program.data.program.body) |st| V.visit(&v, st);
}

/// `if isinstance(v, C): ... v = f(v) ...`: una rama que reata `v` con un
/// valor calculado a partir de él no puede estrechar `v` (el typechecker
/// la deja dinámica entera), y entonces `f` recibe un valor dinámico
/// (`instream = StringIO(instream)` en `shlex`). Se parte en dos `if` con la
/// misma prueba, que es pura: el primero calcula el valor nuevo con `v` ya
/// estrechada; el segundo lo asigna y sigue con el resto de la rama, y lleva
/// el `else`.
pub fn isinstanceRebinds(a: std.mem.Allocator, program: *Node) !void {
    var n: usize = 0;
    try rebindBody(a, &program.data.program.body, &n);
}

fn rebindBody(a: std.mem.Allocator, body: *[]*Node, n: *usize) error{OutOfMemory}!void {
    var out = std.ArrayList(*Node).empty;
    var changed = false;
    for (body.*) |st| {
        try rebindChildren(a, st, n);
        if (st.kind == .if_stmt) if (try splitRebindIf(a, st, n)) |pair| {
            try out.append(a, pair[0]);
            try out.append(a, pair[1]);
            changed = true;
            continue;
        };
        try out.append(a, st);
    }
    if (changed) body.* = out.items;
}

fn rebindOpt(a: std.mem.Allocator, body: *?[]*Node, n: *usize) !void {
    if (body.*) |*b| try rebindBody(a, b, n);
}

fn rebindChildren(a: std.mem.Allocator, st: *Node, n: *usize) error{OutOfMemory}!void {
    switch (st.kind) {
        .function_def => try rebindBody(a, &st.data.function_def.body, n),
        .class_def => for (st.data.class_def.methods) |m| try rebindChildren(a, m, n),
        .if_stmt => {
            try rebindBody(a, &st.data.if_stmt.then_body, n);
            try rebindOpt(a, &st.data.if_stmt.else_body, n);
        },
        .while_stmt => {
            try rebindBody(a, &st.data.while_stmt.body, n);
            try rebindOpt(a, &st.data.while_stmt.orelse_body, n);
        },
        .for_stmt => {
            try rebindBody(a, &st.data.for_stmt.body, n);
            try rebindOpt(a, &st.data.for_stmt.orelse_body, n);
        },
        .try_stmt => {
            const t = &st.data.try_stmt;
            try rebindBody(a, &t.body, n);
            for (t.handlers) |*h| try rebindBody(a, &h.body, n);
            try rebindOpt(a, &t.orelse_body, n);
            try rebindOpt(a, &t.finally_body, n);
        },
        .with_stmt => try rebindBody(a, &st.data.with_stmt.body, n),
        .match_stmt => for (st.data.match_stmt.cases) |*c| try rebindBody(a, &c.body, n),
        else => {},
    }
}

fn splitRebindIf(a: std.mem.Allocator, st: *Node, n: *usize) !?[2]*Node {
    const s = st.data.if_stmt;
    const t = static_none.dynIsinstance(s.cond) orelse return null;
    var k: usize = 0;
    while (k < s.then_body.len) : (k += 1) {
        if (static_none.bodyAssigns(s.then_body[k .. k + 1], t.name)) break;
    }
    if (k == s.then_body.len) return null;
    const asg = s.then_body[k];
    // `indent *= " "` is the rebind `indent = indent * " "`.
    if (asg.kind == .aug_assign and asg.data.aug_assign.target_node == null and
        std.mem.eql(u8, asg.data.aug_assign.target, t.name))
    {
        const au = asg.data.aug_assign;
        const lhs = try a.create(Node);
        lhs.* = .{ .kind = .identifier, .line = asg.line, .col = asg.col, .file = asg.file, .data = .{ .identifier = .{ .name = au.target } } };
        const bin = try a.create(Node);
        bin.* = .{ .kind = .binary_op, .line = asg.line, .col = asg.col, .file = asg.file, .data = .{ .binary_op = .{ .op = au.op, .left = lhs, .right = au.value } } };
        asg.kind = .assign;
        asg.data = .{ .assign = .{ .target = au.target, .value = bin } };
    }
    if (asg.kind != .assign) return null;
    const ad = asg.data.assign;
    if (ad.target_node != null or ad.extra_targets.len != 0 or !std.mem.eql(u8, ad.target, t.name)) return null;
    if (!mentions(ad.value, t.name)) return null;
    n.* += 1;
    const tmp = try std.fmt.allocPrint(a, "__zy_nar{d}", .{n.*});
    const mk = struct {
        fn node(al: std.mem.Allocator, at: *Node, kind: ast.NodeKind, data: Node.Data) !*Node {
            const x = try al.create(Node);
            x.* = .{ .kind = kind, .line = at.line, .col = at.col, .file = at.file, .data = data };
            return x;
        }
        fn ident(al: std.mem.Allocator, at: *Node, name: []const u8) !*Node {
            return node(al, at, .identifier, .{ .identifier = .{ .name = name } });
        }
    };
    // Primero: lo de antes de la asignación y el valor nuevo, en el temporal.
    const first_body = try a.alloc(*Node, k + 1);
    @memcpy(first_body[0..k], s.then_body[0..k]);
    first_body[k] = try mk.node(a, asg, .assign, .{ .assign = .{ .target = tmp, .value = ad.value } });
    const first = try mk.node(a, st, .if_stmt, .{ .if_stmt = .{ .cond = s.cond, .then_body = first_body, .else_body = null } });
    // Después: la misma prueba (nodos nuevos), la asignación y el resto.
    const cargs = try a.alloc(*Node, 2);
    cargs[0] = try mk.ident(a, s.cond, t.name);
    cargs[1] = try mk.ident(a, s.cond, t.cls);
    const cond2 = try mk.node(a, s.cond, .call, .{ .call = .{ .callee = try mk.ident(a, s.cond, "isinstance"), .args = cargs } });
    const rest = s.then_body[k + 1 ..];
    const second_body = try a.alloc(*Node, rest.len + 1);
    second_body[0] = try mk.node(a, asg, .assign, .{ .assign = .{ .target = t.name, .value = try mk.ident(a, asg, tmp) } });
    @memcpy(second_body[1..], rest);
    const second = try mk.node(a, st, .if_stmt, .{ .if_stmt = .{ .cond = cond2, .then_body = second_body, .else_body = s.else_body } });
    return .{ first, second };
}

/// `for v in par(range(a, b, s), num_threads=..., schedule=..., chunk_size=...)`
/// (y `@par(...)` sobre el `for`, la sintaxis de Codon, que el parser lleva a
/// esta forma): las vueltas se reparten entre núcleos. Como en Codon, el
/// programador afirma que son independientes; las variables de fuera que el
/// cuerpo solo actualiza con `+=`, `-=`, `*=`, `|=`, `&=`, `^=` son
/// **reducciones**: cada tramo acumula en la suya y se combinan en orden de
/// tramo (así el resultado es el mismo que en serie).
///
/// El cuerpo pasa a una función de nivel superior que procesa un tramo
/// `[lo, hi)` y devuelve sus reducciones; el bucle, a una comprehension
/// sobre los tramos (`__zy_par_chunks`), que el generador corre en paralelo
/// cuando la función es de cálculo puro (codegen/nogil.zig) y en serie si no.
/// Lo que el cuerpo no permite repartir (un `break`, un `return`, un `yield`,
/// o asignar una variable de fuera que no es una reducción) deja el bucle en
/// serie, que es lo mismo sin el reparto.
pub fn parLoops(a: std.mem.Allocator, program: *Node) !void {
    try simdLoops(a, program);
    // `with critical():` in a parallel loop: one thread at a time, under a
    // lock of the program.
    {
        const Crit = struct {
            used: bool = false,
            fn visit(c: *@This(), x: *Node) void {
                if (x.kind == .with_stmt) for (x.data.with_stmt.items) |*it| {
                    const e = it.expr;
                    if (e.kind == .call and e.data.call.callee.kind == .identifier and e.data.call.args.len == 0 and
                        std.mem.eql(u8, e.data.call.callee.data.identifier.name, "critical"))
                    {
                        e.kind = .identifier;
                        e.data = .{ .identifier = .{ .name = "__zy_par_crit" } };
                        c.used = true;
                    }
                };
                ast.forEachChild(x, c, visit);
            }
        };
        var cr = Crit{};
        for (program.data.program.body) |st| Crit.visit(&cr, st);
        if (cr.used) {
            var lex = lexer.Lexer.init(a, "__zy_par_crit = __zy_threading_Lock()\n");
            const toks = try lex.tokenize();
            var p = parser.Parser.init(a, toks);
            const prog = p.parseProgram() catch return;
            program.data.program.body = try std.mem.concat(a, *Node, &.{ prog.data.program.body, program.data.program.body });
        }
    }
    var n: usize = 0;
    var defs = std.ArrayList(*Node).empty;
    var no_locals = std.StringHashMap(void).init(a);
    try parBody(a, program.data.program.body, &program.data.program.body, &no_locals, &defs, &n);
    for (program.data.program.body) |st| {
        if (st.kind == .function_def) try parFunc(a, st, &defs, &n);
        if (st.kind == .class_def) for (st.data.class_def.methods) |m| try parFunc(a, m, &defs, &n);
    }
    if (defs.items.len > 0)
        program.data.program.body = try std.mem.concat(a, *Node, &.{ defs.items, program.data.program.body });
}

/// `for v in simd(iterable)` (`@simd`): the loop over the iterable, marked,
/// and its reductions (`acc += e`) marked to be added through `__zy_radd`,
/// whose sum the optimizer may regroup, as C's `#pragma omp simd
/// reduction` lets a compiler do (only the grouping: NaN and infinities
/// stay IEEE's). Not when the program defines a `simd` of its own.
fn simdLoops(a: std.mem.Allocator, program: *Node) !void {
    for (program.data.program.body) |st| {
        if (st.kind == .function_def and std.mem.eql(u8, st.data.function_def.name, "simd")) return;
        if (st.kind == .assign and st.data.assign.target_node == null and std.mem.eql(u8, st.data.assign.target, "simd")) return;
    }
    const V = struct {
        fn visit(_: void, x: *Node) void {
            if (x.kind == .for_stmt) {
                const it = x.data.for_stmt.iter;
                if (it.kind == .call and it.data.call.callee.kind == .identifier and it.data.call.args.len == 1 and it.data.call.kwargs.len == 0 and
                    (std.mem.eql(u8, it.data.call.callee.data.identifier.name, "simd") or std.mem.eql(u8, it.data.call.callee.data.identifier.name, "__zy_zython_lowlevel_simd")))
                {
                    x.data.for_stmt.iter = it.data.call.args[0];
                    x.data.for_stmt.simd = true;
                }
            }
            ast.forEachChild(x, {}, visit);
        }
    };
    for (program.data.program.body) |st| V.visit({}, st);
    var n: usize = 0;
    for (program.data.program.body) |st| {
        if (st.kind == .function_def) try simdBody(a, st.data.function_def.body, &st.data.function_def.body, &n);
        if (st.kind == .class_def) for (st.data.class_def.methods) |m| try simdBody(a, m.data.function_def.body, &m.data.function_def.body, &n);
    }
}

fn simdBody(a: std.mem.Allocator, scope: []*Node, body: *[]*Node, n: *usize) error{OutOfMemory}!void {
    for (body.*) |st| {
        switch (st.kind) {
            .if_stmt => {
                try simdBody(a, scope, &st.data.if_stmt.then_body, n);
                if (st.data.if_stmt.else_body) |*eb| try simdBody(a, scope, eb, n);
            },
            .while_stmt => try simdBody(a, scope, &st.data.while_stmt.body, n),
            .with_stmt => try simdBody(a, scope, &st.data.with_stmt.body, n),
            .try_stmt => {
                try simdBody(a, scope, &st.data.try_stmt.body, n);
                for (st.data.try_stmt.handlers) |*h| try simdBody(a, scope, &h.body, n);
            },
            .for_stmt => if (st.data.for_stmt.simd) {
                try markSimd(a, st);
            } else try simdBody(a, scope, &st.data.for_stmt.body, n),
            else => {},
        }
    }
}

/// The reductions of a `@simd` loop marked: each `acc += e` / `acc -= e`,
/// `acc *= e` (`AugAssign.reassoc`) and `acc = min(acc, e)` / `max`
/// (`Assign.reduce`) on a name the body reads nowhere else, binds nowhere
/// else and reduces one way only. Codegen computes them through
/// `__zy_radd`/`__zy_rmul`/`__zy_rmin`/`__zy_rmax`, which the optimizer may
/// regroup (SIMD lanes); everything else in the loop is as written.
fn markSimd(a: std.mem.Allocator, st: *Node) error{OutOfMemory}!void {
    const f = st.data.for_stmt;
    const SScan = struct {
        /// The way each name reduces ('a' + or -, 'm' *, 'n' min, 'x' max).
        kind: std.StringHashMap(u8),
        bound: std.StringHashMap(void),
        reads: std.StringHashMap(void),
        fn note(sc: *@This(), nm: []const u8, k: u8) void {
            if (sc.kind.get(nm)) |prev| {
                if (prev != k) sc.bound.put(nm, {}) catch {};
            } else sc.kind.put(nm, k) catch {};
        }
        fn go(sc: *@This(), x: *Node) void {
            switch (x.kind) {
                .function_def, .class_def, .lambda_expr => return,
                .identifier => sc.reads.put(x.data.identifier.name, {}) catch {},
                .aug_assign => if (x.data.aug_assign.target_node == null) {
                    const nm = x.data.aug_assign.target;
                    switch (x.data.aug_assign.op) {
                        .add, .sub => sc.note(nm, 'a'),
                        .mul => sc.note(nm, 'm'),
                        else => sc.bound.put(nm, {}) catch {},
                    }
                },
                .assign => if (x.data.assign.target_node == null) {
                    const nm = x.data.assign.target;
                    // (`acc = min(acc, e)`: `e` read, `acc` only reduced.)
                    if (minMaxOf(x)) |mm| {
                        sc.note(nm, mm.kind);
                        go(sc, mm.other);
                        return;
                    }
                    sc.bound.put(nm, {}) catch {};
                },
                .for_stmt => sc.bound.put(x.data.for_stmt.var_name, {}) catch {},
                .tuple_unpack => for (x.data.tuple_unpack.targets) |t| sc.bound.put(t, {}) catch {},
                .walrus_expr => sc.bound.put(x.data.walrus_expr.name, {}) catch {},
                else => {},
            }
            ast.forEachChild(x, sc, go);
        }
    };
    var sc = SScan{ .kind = std.StringHashMap(u8).init(a), .bound = std.StringHashMap(void).init(a), .reads = std.StringHashMap(void).init(a) };
    for (f.body) |b| SScan.go(&sc, b);
    const Mark = struct {
        sc: *SScan,
        fn ok(m: *@This(), nm: []const u8, line: usize) bool {
            if (!m.sc.reads.contains(nm) and !m.sc.bound.contains(nm)) return true;
            if (@import("../mono/instances.zig").trace_dyn) @import("../mono/mod.zig").dbgPrint("zy: @simd loop (line {d}): {s} is no reduction (read {}, bound {})\n", .{ line, nm, m.sc.reads.contains(nm), m.sc.bound.contains(nm) });
            return false;
        }
        fn go(m: *@This(), x: *Node) void {
            switch (x.kind) {
                .function_def, .class_def, .lambda_expr => return,
                .aug_assign => if (x.data.aug_assign.target_node == null) switch (x.data.aug_assign.op) {
                    .add, .sub, .mul => if (m.ok(x.data.aug_assign.target, x.line)) {
                        x.data.aug_assign.reassoc = true;
                    },
                    else => {},
                },
                .assign => if (x.data.assign.target_node == null) if (minMaxOf(x)) |mm| {
                    if (m.ok(x.data.assign.target, x.line)) x.data.assign.reduce = mm.kind;
                },
                else => {},
            }
            ast.forEachChild(x, m, go);
        }
    };
    var mk = Mark{ .sc = &sc };
    for (f.body) |b| Mark.go(&mk, b);
}

/// `acc = min(acc, e)` / `min(e, acc)` (or `max`): which ('n', 'x') and `e`
/// (which does not read `acc`).
fn minMaxOf(x: *Node) ?struct { kind: u8, other: *Node } {
    const as = x.data.assign;
    if (as.type_annot != null or as.extra_targets.len != 0) return null;
    const v = as.value;
    if (v.kind != .call or v.data.call.callee.kind != .identifier) return null;
    const c = v.data.call;
    if (c.args.len != 2 or c.kwargs.len != 0 or c.star_args != null or c.star_kwargs != null) return null;
    const fname = c.callee.data.identifier.name;
    const k: u8 = if (std.mem.eql(u8, fname, "min")) 'n' else if (std.mem.eql(u8, fname, "max")) 'x' else return null;
    const isAcc = struct {
        fn f(n: *Node, nm: []const u8) bool {
            return n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, nm);
        }
    }.f;
    if (isAcc(c.args[0], as.target)) return .{ .kind = k, .other = c.args[1] };
    if (isAcc(c.args[1], as.target)) return .{ .kind = k, .other = c.args[0] };
    return null;
}

fn parFunc(a: std.mem.Allocator, f: *Node, defs: *std.ArrayList(*Node), n: *usize) error{OutOfMemory}!void {
    const fd = &f.data.function_def;
    var locals = std.StringHashMap(void).init(a);
    for (fd.params) |p| try locals.put(p.name, {});
    const C = struct {
        l: *std.StringHashMap(void),
        fn go(c: *@This(), x: *Node) void {
            switch (x.kind) {
                .function_def, .class_def, .lambda_expr => return,
                .assign => if (x.data.assign.target_node == null) c.l.put(x.data.assign.target, {}) catch {},
                .aug_assign => if (x.data.aug_assign.target_node == null) c.l.put(x.data.aug_assign.target, {}) catch {},
                .for_stmt => c.l.put(x.data.for_stmt.var_name, {}) catch {},
                .tuple_unpack => for (x.data.tuple_unpack.targets) |t| c.l.put(t, {}) catch {},
                else => {},
            }
            ast.forEachChild(x, c, go);
        }
    };
    var c = C{ .l = &locals };
    for (fd.body) |st| C.go(&c, st);
    try parBody(a, fd.body, &fd.body, &locals, defs, n);
}

fn parBody(a: std.mem.Allocator, scope: []*Node, body: *[]*Node, locals: *std.StringHashMap(void), defs: *std.ArrayList(*Node), n: *usize) error{OutOfMemory}!void {
    var out = std.ArrayList(*Node).empty;
    var changed = false;
    for (body.*) |st| {
        switch (st.kind) {
            .if_stmt => {
                try parBody(a, scope, &st.data.if_stmt.then_body, locals, defs, n);
                if (st.data.if_stmt.else_body) |*eb| try parBody(a, scope, eb, locals, defs, n);
            },
            .while_stmt => try parBody(a, scope, &st.data.while_stmt.body, locals, defs, n),
            .with_stmt => try parBody(a, scope, &st.data.with_stmt.body, locals, defs, n),
            .try_stmt => {
                try parBody(a, scope, &st.data.try_stmt.body, locals, defs, n);
                for (st.data.try_stmt.handlers) |*h| try parBody(a, scope, &h.body, locals, defs, n);
            },
            .for_stmt => if (parIter(st)) |pc| {
                if (try lowerPar(a, scope, st, pc, locals, defs, n)) |repl| {
                    try out.appendSlice(a, repl);
                    changed = true;
                    continue;
                }
                // En serie: el iterable sin `par(...)`.
                st.data.for_stmt.iter = pc.args[0];
            } else try parBody(a, scope, &st.data.for_stmt.body, locals, defs, n),
            else => {},
        }
        try out.append(a, st);
    }
    if (changed) body.* = out.items;
}

fn parIter(st: *Node) ?ast.Call {
    const it = st.data.for_stmt.iter;
    if (it.kind != .call or it.data.call.callee.kind != .identifier) return null;
    if (!std.mem.eql(u8, it.data.call.callee.data.identifier.name, "par")) return null;
    if (it.data.call.args.len < 1) return null;
    return it.data.call;
}

const Red = struct { name: []const u8, op: []const u8 };

/// A `par` loop left in series: `ZY_TRACE_DYN=1` says why.
fn parSerial(st: *Node, why: []const u8, name: []const u8) ?[]*Node {
    if (@import("../mono/instances.zig").trace_dyn) @import("../mono/mod.zig").dbgPrint("zy: par loop in series (line {d}): {s} {s}\n", .{ st.line, why, name });
    return null;
}

fn lowerPar(a: std.mem.Allocator, scope: []*Node, st: *Node, pc: ast.Call, locals: *std.StringHashMap(void), defs: *std.ArrayList(*Node), n: *usize) error{OutOfMemory}!?[]*Node {
    // `gpu=True`: a loop of `out[i] = expr(a[i], ..., i)` over arrays is the
    // array statement `out[lo:hi] = expr(a[lo:hi], ..., arange(lo, hi))`,
    // which runs on the GPU when there is one. Anything else stays a
    // parallel loop on the CPU cores.
    for (pc.kwargs) |kw| if (std.mem.eql(u8, kw.name, "gpu") and kw.value.kind == .bool_literal and kw.value.data.bool_literal.value) {
        if (try gpuArrayStatements(a, st, pc)) |repl| return repl;
    };
    if (f0: {
        // `ordered=True`: the iterations in their order, so in series.
        for (pc.kwargs) |kw| if (std.mem.eql(u8, kw.name, "ordered") and kw.value.kind == .bool_literal and kw.value.data.bool_literal.value) break :f0 true;
        break :f0 false;
    }) return null;
    // `collapse=2`: the two nested `range` loops as one over every pair.
    for (pc.kwargs) |kw| if (std.mem.eql(u8, kw.name, "collapse") and kw.value.kind == .int_literal and kw.value.data.int_literal.value == 2) {
        const outer_v = st.data.for_stmt.var_name;
        const inner_v = if (st.data.for_stmt.body.len == 1 and st.data.for_stmt.body[0].kind == .for_stmt) st.data.for_stmt.body[0].data.for_stmt.var_name else "";
        try collapseTwo(a, st, pc, n.*);
        // Both are set first thing in each iteration: no longer shared.
        if (!std.mem.eql(u8, st.data.for_stmt.var_name, outer_v)) {
            _ = locals.remove(outer_v);
            _ = locals.remove(inner_v);
        }
    };
    const f = st.data.for_stmt;
    if (f.orelse_body != null or f.var_name.len == 0) return null;
    // El iterable: `range(...)`.
    const r = pc.args[0];
    if (r.kind != .call or r.data.call.callee.kind != .identifier or !std.mem.eql(u8, r.data.call.callee.data.identifier.name, "range")) return null;
    const ra = r.data.call.args;
    if (ra.len < 1 or ra.len > 3) return null;
    // Lo que no se puede repartir.
    const Bad = struct {
        bad: bool = false,
        depth: usize = 0,
        fn go(b: *@This(), x: *Node) void {
            if (b.bad) return;
            switch (x.kind) {
                .function_def, .class_def, .lambda_expr => return,
                .return_stmt, .yield_expr, .global_stmt, .nonlocal_stmt => {
                    b.bad = true;
                    return;
                },
                .break_stmt, .continue_stmt => if (b.depth == 0) {
                    // `continue` en el propio cuerpo sí vale (sigue igual dentro
                    // del `for` del tramo); `break` no.
                    if (x.kind == .break_stmt) b.bad = true;
                    return;
                },
                .for_stmt, .while_stmt => {
                    b.depth += 1;
                    ast.forEachChild(x, b, go);
                    b.depth -= 1;
                    return;
                },
                else => {},
            }
            ast.forEachChild(x, b, go);
        }
    };
    var bad = Bad{};
    for (f.body) |s| Bad.go(&bad, s);
    if (bad.bad) return parSerial(st, "a return, yield, global or break in its body", "");
    // Reducciones, nombres asignados y nombres leídos del cuerpo.
    const ParScan = struct {
        a: std.mem.Allocator,
        aug: std.StringHashMap([]const u8),
        assigned: std.StringHashMap(void),
        reads: std.StringHashMap(void),
        mixed: bool = false,
        fn go(s: *@This(), x: *Node) void {
            switch (x.kind) {
                .function_def, .class_def => return,
                .identifier => {
                    s.reads.put(x.data.identifier.name, {}) catch {};
                    return;
                },
                .aug_assign => if (x.data.aug_assign.target_node == null) {
                    const op: ?[]const u8 = switch (x.data.aug_assign.op) {
                        .add, .sub => "add",
                        .mul => "mul",
                        .bit_or => "or",
                        .bit_and => "and",
                        .bit_xor => "xor",
                        else => null,
                    };
                    const nm = x.data.aug_assign.target;
                    if (op) |o| {
                        if (s.aug.get(nm)) |prev| {
                            if (!std.mem.eql(u8, prev, o)) s.mixed = true;
                        } else s.aug.put(nm, o) catch {};
                    } else s.assigned.put(nm, {}) catch {};
                },
                .assign => if (x.data.assign.target_node == null) {
                    // `best = max(best, e)` / `min(...)`: a reduction too.
                    const nm = x.data.assign.target;
                    const v = x.data.assign.value;
                    if (v.kind == .call and v.data.call.callee.kind == .identifier and v.data.call.args.len == 2 and v.data.call.kwargs.len == 0) {
                        const cn = v.data.call.callee.data.identifier.name;
                        const mm = std.mem.eql(u8, cn, "max") or std.mem.eql(u8, cn, "min");
                        const a0 = v.data.call.args[0];
                        const a1 = v.data.call.args[1];
                        const self_ref = (a0.kind == .identifier and std.mem.eql(u8, a0.data.identifier.name, nm)) or
                            (a1.kind == .identifier and std.mem.eql(u8, a1.data.identifier.name, nm));
                        if (mm and self_ref) {
                            if (s.aug.get(nm)) |prev| {
                                if (!std.mem.eql(u8, prev, cn)) s.mixed = true;
                            } else s.aug.put(nm, cn) catch {};
                            // The other argument is still read.
                            ast.forEachChild(x, s, go);
                            return;
                        }
                    }
                    s.assigned.put(nm, {}) catch {};
                },
                .for_stmt => s.assigned.put(x.data.for_stmt.var_name, {}) catch {},
                .tuple_unpack => for (x.data.tuple_unpack.targets) |t| s.assigned.put(t, {}) catch {},
                else => {},
            }
            ast.forEachChild(x, s, go);
        }
    };
    var sc = ParScan{ .a = a, .aug = std.StringHashMap([]const u8).init(a), .assigned = std.StringHashMap(void).init(a), .reads = std.StringHashMap(void).init(a) };
    for (f.body) |s| ParScan.go(&sc, s);
    if (sc.mixed) return parSerial(st, "a name reduced with two different operators", "");
    // A name the body binds, never reads before binding it in an iteration
    // and that nothing reads after the loop is the iteration's own (a
    // temporary): neither shared nor a reduction.
    const Priv = struct {
        fn of(scope_: []*Node, loop: *Node, body: []*Node, name: []const u8) bool {
            return scanAfter(body, name) != .read and !usedOutside(scope_, loop, name);
        }
    };
    var reds = std.ArrayList(Red).empty;
    var it = sc.aug.iterator();
    while (it.next()) |e| {
        if (Priv.of(scope, st, f.body, e.key_ptr.*)) continue;
        // Una variable que el cuerpo también asigna de otra forma no es una
        // reducción.
        if (sc.assigned.contains(e.key_ptr.*)) return parSerial(st, "a reduction also assigned otherwise:", e.key_ptr.*);
        try reds.append(a, .{ .name = e.key_ptr.*, .op = e.value_ptr.* });
    }
    // Una variable de fuera asignada en el cuerpo (y que no es la del bucle):
    // compartida entre vueltas, no se reparte.
    var ait = sc.assigned.keyIterator();
    while (ait.next()) |k| {
        if (std.mem.eql(u8, k.*, f.var_name)) continue;
        if (locals.contains(k.*) and sc.reads.contains(k.*) and !Priv.of(scope, st, f.body, k.*)) {
            // Se lee: puede depender de la vuelta anterior.
            return parSerial(st, "a name of the function the body assigns and reads, shared between iterations:", k.*);
        }
    }
    // Los locales de fuera que el cuerpo lee (los globales y las funciones se
    // ven desde la función nueva).
    var params = std.ArrayList([]const u8).empty;
    var rit = sc.reads.keyIterator();
    while (rit.next()) |k| {
        if (!locals.contains(k.*)) continue;
        if (std.mem.eql(u8, k.*, f.var_name) or sc.aug.contains(k.*) or sc.assigned.contains(k.*)) continue;
        try params.append(a, k.*);
    }
    n.* += 1;
    const id = n.*;
    const fname = try std.fmt.allocPrint(a, "__zy_parfn_{d}", .{id});
    // La función del tramo, desde su texto; el cuerpo se pone después.
    var src = std.ArrayList(u8).empty;
    try src.print(a, "def {s}(__zy_lo, __zy_hi, __zy_st", .{fname});
    for (params.items) |p| try src.print(a, ", {s}", .{p});
    for (reds.items) |rd| try src.print(a, ", {s}", .{rd.name});
    try src.appendSlice(a, "):\n");
    // (max/min start from the value they have: it is their own identity.)
    for (reds.items) |rd| if (!std.mem.eql(u8, rd.op, "max") and !std.mem.eql(u8, rd.op, "min"))
        try src.print(a, "    {s} = __zy_par_zero({s}, \"{s}\")\n", .{ rd.name, rd.name, rd.op });
    try src.print(a, "    for {s} in range(__zy_lo, __zy_hi, __zy_st):\n        pass\n", .{f.var_name});
    if (reds.items.len == 0) {
        try src.appendSlice(a, "    return 0\n");
    } else if (reds.items.len == 1) {
        try src.print(a, "    return {s}\n", .{reds.items[0].name});
    } else {
        try src.appendSlice(a, "    return (");
        for (reds.items, 0..) |rd, i| try src.print(a, "{s}{s}", .{ if (i > 0) ", " else "", rd.name });
        try src.appendSlice(a, ")\n");
    }
    // La llamada: los tramos, en una comprehension, y las reducciones.
    try src.print(a, "__zy_parts_{d} = [{s}(__zy_c[0], __zy_c[1], __zy_c[2]", .{ id, fname });
    for (params.items) |p| try src.print(a, ", {s}", .{p});
    for (reds.items) |rd| try src.print(a, ", {s}", .{rd.name});
    try src.print(a, ") for __zy_c in __zy_par_chunks(__zy_PA, __zy_PB, __zy_PS, __zy_PN, __zy_PSCHED, __zy_PCH)]\n", .{});
    if (reds.items.len > 0) {
        try src.print(a, "for __zy_p{d} in __zy_parts_{d}:\n", .{ id, id });
        for (reds.items, 0..) |rd, i| {
            if (std.mem.eql(u8, rd.op, "max") or std.mem.eql(u8, rd.op, "min")) {
                if (reds.items.len == 1)
                    try src.print(a, "    {s} = {s}({s}, __zy_p{d})\n", .{ rd.name, rd.op, rd.name, id })
                else
                    try src.print(a, "    {s} = {s}({s}, __zy_p{d}[{d}])\n", .{ rd.name, rd.op, rd.name, id, i });
                continue;
            }
            const sym: []const u8 = if (std.mem.eql(u8, rd.op, "add")) "+" else if (std.mem.eql(u8, rd.op, "mul")) "*" else if (std.mem.eql(u8, rd.op, "or")) "|" else if (std.mem.eql(u8, rd.op, "and")) "&" else "^";
            if (reds.items.len == 1)
                try src.print(a, "    {s} = {s} {s} __zy_p{d}\n", .{ rd.name, rd.name, sym, id })
            else
                try src.print(a, "    {s} = {s} {s} __zy_p{d}[{d}]\n", .{ rd.name, rd.name, sym, id, i });
        }
    }
    var lex = lexer.Lexer.init(a, src.items);
    const toks = lex.tokenize() catch return null;
    var p = parser.Parser.init(a, toks);
    const prog = p.parseProgram() catch return null;
    const stmts = prog.data.program.body;
    if (stmts.len < 2) return null;
    const def = stmts[0];
    for (stmts) |s| setLines(s, st.line, st.file);
    // El cuerpo original en el `for` del tramo.
    for (def.data.function_def.body) |s| if (s.kind == .for_stmt) {
        s.data.for_stmt.body = f.body;
    };
    // Los valores de la llamada: el rango y las opciones.
    const zero = try mkIntLit(a, st, 0);
    const one = try mkIntLit(a, st, 1);
    const start = if (ra.len >= 2) ra[0] else zero;
    const stop = if (ra.len >= 2) ra[1] else ra[0];
    const step = if (ra.len == 3) ra[2] else one;
    var nt: *Node = zero;
    var chunk: *Node = zero;
    var sched: *Node = try mkStrLit(a, st, "static");
    for (pc.kwargs) |kw| {
        if (std.mem.eql(u8, kw.name, "num_threads")) nt = kw.value;
        if (std.mem.eql(u8, kw.name, "chunk_size")) chunk = kw.value;
        if (std.mem.eql(u8, kw.name, "schedule")) sched = kw.value;
    }
    const Sub = struct {
        vals: [6]*Node,
        fn go(s: *@This(), x: *Node) void {
            if (x.kind == .identifier) {
                const names = [_][]const u8{ "__zy_PA", "__zy_PB", "__zy_PS", "__zy_PN", "__zy_PSCHED", "__zy_PCH" };
                for (names, 0..) |nm, i| if (std.mem.eql(u8, x.data.identifier.name, nm)) {
                    x.* = s.vals[i].*;
                    return;
                };
                return;
            }
            ast.forEachChild(x, s, go);
        }
    };
    var sub = Sub{ .vals = .{ start, stop, step, nt, sched, chunk } };
    for (stmts[1..]) |s| Sub.go(&sub, s);
    try defs.append(a, def);
    return stmts[1..];
}

fn gpuArrayStatements(a: std.mem.Allocator, st: *Node, pc: ast.Call) error{OutOfMemory}!?[]*Node {
    const f = st.data.for_stmt;
    if (f.orelse_body != null or f.var_name.len == 0 or f.body.len == 0) return null;
    const r = pc.args[0];
    if (r.kind != .call or r.data.call.callee.kind != .identifier or !std.mem.eql(u8, r.data.call.callee.data.identifier.name, "range")) return null;
    const ra = r.data.call.args;
    if (ra.len < 1 or ra.len > 2) return null;
    const lo = if (ra.len == 2) ra[0] else try mkIntLit(a, st, 0);
    const hi = if (ra.len == 2) ra[1] else ra[0];
    const iv = f.var_name;
    const Rw = struct {
        a: std.mem.Allocator,
        iv: []const u8,
        lo: *Node,
        hi: *Node,
        at: *Node,
        bad: bool = false,
        fn slice(rw: *@This(), target: *Node) error{OutOfMemory}!*Node {
            const x = try rw.a.create(Node);
            x.* = .{ .kind = .slice, .line = rw.at.line, .col = rw.at.col, .file = rw.at.file, .data = .{ .slice = .{ .target = target, .lower = rw.lo, .upper = rw.hi, .step = null } } };
            return x;
        }
        /// The expression with `X[i]` as `X[lo:hi]` and `i` as `arange(lo, hi)`.
        fn expr(rw: *@This(), n: *Node) error{OutOfMemory}!*Node {
            switch (n.kind) {
                .index => {
                    const ix = n.data.index;
                    if (ix.index.kind == .identifier and std.mem.eql(u8, ix.index.data.identifier.name, rw.iv)) {
                        if (refers(ix.target, rw.iv)) rw.bad = true;
                        return rw.slice(ix.target);
                    }
                    rw.bad = true;
                    return n;
                },
                .identifier => {
                    if (!std.mem.eql(u8, n.data.identifier.name, rw.iv)) return n;
                    const callee = try rw.a.create(Node);
                    callee.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = "__zy_math_arange" } } };
                    const args = try rw.a.alloc(*Node, 2);
                    args[0] = rw.lo;
                    args[1] = rw.hi;
                    const c = try rw.a.create(Node);
                    c.* = .{ .kind = .call, .line = n.line, .col = n.col, .file = n.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
                    return c;
                },
                .binary_op => {
                    const b = n.data.binary_op;
                    switch (b.op) {
                        .add, .sub, .mul, .div, .pow, .lt, .gt, .le, .ge => {},
                        else => {
                            rw.bad = true;
                            return n;
                        },
                    }
                    const x = try rw.a.create(Node);
                    x.* = n.*;
                    x.data.binary_op.left = try rw.expr(b.left);
                    x.data.binary_op.right = try rw.expr(b.right);
                    return x;
                },
                .unary_op => {
                    const x = try rw.a.create(Node);
                    x.* = n.*;
                    x.data.unary_op.operand = try rw.expr(n.data.unary_op.operand);
                    return x;
                },
                .call => {
                    // An element-wise function of `math` (`math.sin`, `math.exp`).
                    const cal = n.data.call.callee;
                    if (cal.kind != .identifier or !std.mem.startsWith(u8, cal.data.identifier.name, "__zy_math_") or n.data.call.kwargs.len != 0) {
                        rw.bad = true;
                        return n;
                    }
                    const args = try rw.a.alloc(*Node, n.data.call.args.len);
                    for (n.data.call.args, 0..) |x0, k| args[k] = try rw.expr(x0);
                    const x = try rw.a.create(Node);
                    x.* = n.*;
                    x.data.call.args = args;
                    return x;
                },
                .int_literal, .float_literal => return n,
                .member => return n,
                else => {
                    rw.bad = true;
                    return n;
                },
            }
        }
        fn refers(n: *Node, name: []const u8) bool {
            const R = struct {
                name: []const u8,
                hit: bool = false,
                fn go(rr: *@This(), x: *Node) void {
                    if (x.kind == .identifier and std.mem.eql(u8, x.data.identifier.name, rr.name)) rr.hit = true;
                    ast.forEachChild(x, rr, go);
                }
            };
            var rr = R{ .name = name };
            R.go(&rr, n);
            return rr.hit;
        }
    };
    var rw = Rw{ .a = a, .iv = iv, .lo = lo, .hi = hi, .at = st };
    var out = std.ArrayList(*Node).empty;
    for (f.body) |b| {
        if (b.kind != .assign or b.data.assign.target_node == null or b.data.assign.extra_targets.len != 0) return null;
        const tn = b.data.assign.target_node.?;
        if (tn.kind != .index or tn.data.index.index.kind != .identifier or !std.mem.eql(u8, tn.data.index.index.data.identifier.name, iv)) return null;
        if (Rw.refers(tn.data.index.target, iv)) return null;
        const val = try rw.expr(b.data.assign.value);
        if (rw.bad) return null;
        const asg = try a.create(Node);
        asg.* = b.*;
        asg.data.assign.target_node = try rw.slice(tn.data.index.target);
        asg.data.assign.value = val;
        try out.append(a, asg);
    }
    return try out.toOwnedSlice(a);
}

/// `@par(collapse=2)` over `for i in range(a, b): for j in range(c, d): body`:
/// one loop over `k` in `range((b - a) * (d - c))` with `i = a + k // (d - c)`
/// and `j = c + k % (d - c)` first in the body.
fn collapseTwo(a: std.mem.Allocator, st: *Node, pc: ast.Call, id: usize) !void {
    const f = &st.data.for_stmt;
    if (f.body.len != 1 or f.body[0].kind != .for_stmt) return;
    const inner = f.body[0].data.for_stmt;
    if (inner.orelse_body != null) return;
    const bounds = struct {
        fn of(al: std.mem.Allocator, it: *Node) ?[2]*Node {
            if (it.kind != .call or it.data.call.callee.kind != .identifier or !std.mem.eql(u8, it.data.call.callee.data.identifier.name, "range")) return null;
            const ar = it.data.call.args;
            if (ar.len == 1) return .{ mkIntLit(al, it, 0) catch return null, ar[0] };
            if (ar.len == 2) return .{ ar[0], ar[1] };
            return null;
        }
    };
    const b1 = bounds.of(a, pc.args[0]) orelse return;
    const b2 = bounds.of(a, inner.iter) orelse return;
    const bin = struct {
        fn mk(al: std.mem.Allocator, at: *Node, op: ast.BinOp, l: *Node, r: *Node) !*Node {
            const x = try al.create(Node);
            x.* = .{ .kind = .binary_op, .line = at.line, .col = at.col, .file = at.file, .data = .{ .binary_op = .{ .op = op, .left = l, .right = r } } };
            return x;
        }
        fn id_(al: std.mem.Allocator, at: *Node, nm: []const u8) !*Node {
            const x = try al.create(Node);
            x.* = .{ .kind = .identifier, .line = at.line, .col = at.col, .file = at.file, .data = .{ .identifier = .{ .name = nm } } };
            return x;
        }
        fn asg(al: std.mem.Allocator, at: *Node, nm: []const u8, v: *Node) !*Node {
            const x = try al.create(Node);
            x.* = .{ .kind = .assign, .line = at.line, .col = at.col, .file = at.file, .data = .{ .assign = .{ .target = nm, .value = v } } };
            return x;
        }
    };
    const len1 = try bin.mk(a, st, .sub, b1[1], b1[0]);
    const len2 = try bin.mk(a, st, .sub, b2[1], b2[0]);
    const k = try std.fmt.allocPrint(a, "__zy_pk{d}", .{id});
    const total = try bin.mk(a, st, .mul, len1, len2);
    const rc = try a.create(Node);
    const rargs = try a.alloc(*Node, 1);
    rargs[0] = total;
    rc.* = .{ .kind = .call, .line = st.line, .col = st.col, .file = st.file, .data = .{ .call = .{ .callee = try bin.id_(a, st, "range"), .args = rargs } } };
    pc.args[0] = rc;
    const iv = try bin.mk(a, st, .add, b1[0], try bin.mk(a, st, .floordiv, try bin.id_(a, st, k), len2));
    const jv = try bin.mk(a, st, .add, b2[0], try bin.mk(a, st, .mod, try bin.id_(a, st, k), len2));
    var body = std.ArrayList(*Node).empty;
    try body.append(a, try bin.asg(a, st, f.var_name, iv));
    try body.append(a, try bin.asg(a, st, inner.var_name, jv));
    try body.appendSlice(a, inner.body);
    f.body = body.items;
    f.var_name = k;
}

fn mkIntLit(a: std.mem.Allocator, at: *Node, v: i128) !*Node {
    const x = try a.create(Node);
    x.* = .{ .kind = .int_literal, .line = at.line, .col = at.col, .file = at.file, .data = .{ .int_literal = .{ .text = if (v == 0) "0" else "1", .value = v } } };
    return x;
}

fn mkStrLit(a: std.mem.Allocator, at: *Node, v: []const u8) !*Node {
    const x = try a.create(Node);
    x.* = .{ .kind = .string_literal, .line = at.line, .col = at.col, .file = at.file, .data = .{ .string_literal = .{ .value = v } } };
    return x;
}

/// Los nodos sacados de un texto llevan las líneas de ese texto: se les
/// pone la del bucle (los errores y las trazas apuntan a él). Se hace antes
/// de poner dentro el cuerpo original, que conserva las suyas.
fn setLines(x: *Node, line: usize, file: u16) void {
    x.line = line;
    x.file = file;
    ast.forEachChild(x, SetL{ .line = line, .file = file }, SetL.go);
}
const SetL = struct {
    line: usize,
    file: u16,
    fn go(s: SetL, x: *Node) void {
        setLines(x, s.line, s.file);
    }
};

/// `if True:` en el nivel del módulo (lo que deja el enlazador cuando un
/// `try: import ...` cae en su `except ImportError:`, y lo que escriben a
/// mano algunos módulos): su cuerpo es código del módulo, con sus `def` y
/// sus `class` de primer nivel. `if False:` con `else`, igual con el `else`.
pub fn flattenConstIfs(a: std.mem.Allocator, program: *Node) !void {
    var out = std.ArrayList(*Node).empty;
    var changed = false;
    try flattenInto(a, program.data.program.body, &out, &changed);
    if (changed) program.data.program.body = out.items;
}

fn flattenInto(a: std.mem.Allocator, body: []*Node, out: *std.ArrayList(*Node), changed: *bool) !void {
    for (body) |st| {
        if (st.kind == .if_stmt and st.data.if_stmt.cond.kind == .bool_literal) {
            changed.* = true;
            if (st.data.if_stmt.cond.data.bool_literal.value) {
                try flattenInto(a, st.data.if_stmt.then_body, out, changed);
            } else if (st.data.if_stmt.else_body) |eb| {
                try flattenInto(a, eb, out, changed);
            }
            continue;
        }
        try out.append(a, st);
    }
}

/// `(*xs, "C")`, `[*xs, y]`, `{*a, *b}`: un desempaquetado dentro de una
/// tupla, lista o conjunto literal. Se arma con los tramos: lo literal en su
/// literal y cada `*x` como `tuple(x)`/`list(x)`/`set(x)`, unidos con `+`
/// (`|` en los conjuntos), en orden.
pub fn starDisplays(a: std.mem.Allocator, program: *Node) !void {
    const V = struct {
        a: std.mem.Allocator,
        fn visit(v: *@This(), n: *Node) void {
            if (n.kind == .match_stmt) {
                // Los patrones de `case` llevan sus propios `*resto`.
                for (n.data.match_stmt.cases) |c| for (c.body) |st| v.visit(st);
                v.visit(n.data.match_stmt.subject);
                return;
            }
            // Los destinos de un desempaquetado (`(a, *b), c = v`) no son
            // literales.
            if (n.kind == .tuple_unpack) {
                v.visit(n.data.tuple_unpack.value);
                return;
            }
            if (n.kind == .assign) {
                v.visit(n.data.assign.value);
                if (n.data.assign.target_node) |t| if (t.kind != .tuple and t.kind != .list) v.visit(t);
                return;
            }
            ast.forEachChild(n, v, visit);
            const els: []*Node = switch (n.kind) {
                .list => n.data.list.elements,
                .tuple => n.data.tuple.elements,
                .set => n.data.set.elements,
                else => return,
            };
            var has = false;
            for (els) |e| if (e.kind == .star_expr and !e.data.star_expr.double) {
                has = true;
            };
            if (!has) return;
            v.lower(n, els) catch {};
        }
        fn lower(v: *@This(), n: *Node, els: []*Node) !void {
            // Una tupla se arma como lista y se convierte al final: los
            // tramos de una tupla tienen largos distintos.
            const is_tuple = n.kind == .tuple;
            if (is_tuple) n.kind = .list;
            const conv: []const u8 = if (n.kind == .list) "list" else "set";
            var acc: ?*Node = null;
            var seg = std.ArrayList(*Node).empty;
            for (els) |e| {
                if (e.kind == .star_expr and !e.data.star_expr.double) {
                    try v.flushSeg(n, &seg, &acc);
                    const callee = try v.a.create(Node);
                    callee.* = .{ .kind = .identifier, .line = e.line, .col = e.col, .file = e.file, .data = .{ .identifier = .{ .name = conv } } };
                    const args = try v.a.alloc(*Node, 1);
                    args[0] = e.data.star_expr.value;
                    const call = try v.a.create(Node);
                    call.* = .{ .kind = .call, .line = e.line, .col = e.col, .file = e.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
                    acc = try v.join(n, acc, call);
                } else try seg.append(v.a, e);
            }
            try v.flushSeg(n, &seg, &acc);
            if (acc) |r| {
                if (is_tuple) {
                    const callee = try v.a.create(Node);
                    callee.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = "tuple" } } };
                    const args = try v.a.alloc(*Node, 1);
                    const inner = try v.a.create(Node);
                    inner.* = r.*;
                    args[0] = inner;
                    n.* = .{ .kind = .call, .line = n.line, .col = n.col, .file = n.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
                } else n.* = r.*;
            }
        }
        fn flushSeg(w: *@This(), node: *Node, r: *std.ArrayList(*Node), acc_p: *?*Node) !void {
            if (r.items.len == 0) return;
            const lit = try w.a.create(Node);
            lit.* = node.*;
            lit.data = switch (node.kind) {
                .list => .{ .list = .{ .elements = try r.toOwnedSlice(w.a) } },
                .tuple => .{ .tuple = .{ .elements = try r.toOwnedSlice(w.a) } },
                else => .{ .set = .{ .elements = try r.toOwnedSlice(w.a) } },
            };
            acc_p.* = try w.join(node, acc_p.*, lit);
        }
        fn join(v: *@This(), n: *Node, left: ?*Node, right: *Node) !*Node {
            const l = left orelse return right;
            const b = try v.a.create(Node);
            b.* = .{ .kind = .binary_op, .line = n.line, .col = n.col, .file = n.file, .data = .{ .binary_op = .{ .op = if (n.kind == .set) .bit_or else .add, .left = l, .right = right } } };
            return b;
        }
    };
    var v = V{ .a = a };
    for (program.data.program.body) |st| v.visit(st);
}

/// `def record(m, sub_info=sub_info):` inside a function: the default only
/// captures the outer variable (the idiom from before closures). The inner
/// function already sees it, so the parameter goes away and a call through
/// a function value passes just the real arguments.
pub fn captureDefaults(program: *Node) void {
    const V = struct {
        fn trim(fd: *ast.FunctionDef) void {
            var n = fd.params.len;
            while (n > 0) {
                const p = fd.params[n - 1];
                if (p.is_vararg or p.is_kwarg or p.kw_only) break;
                const d = p.default orelse break;
                if (d.kind != .identifier or !std.mem.eql(u8, d.data.identifier.name, p.name)) break;
                n -= 1;
            }
            fd.params = fd.params[0..n];
        }
        // Inside a loop the default freezes each turn's value (late binding
        // would differ), so those stay.
        fn nested(in_loop: bool, x: *Node) void {
            if (x.kind == .function_def and !in_loop) trim(&x.data.function_def);
            const loop = in_loop or x.kind == .for_stmt or x.kind == .while_stmt;
            ast.forEachChild(x, loop, nested);
        }
        fn body(stmts: []*Node) void {
            for (stmts) |s| nested(false, s);
        }
    };
    for (program.data.program.body) |st| switch (st.kind) {
        .function_def => V.body(st.data.function_def.body),
        .class_def => for (st.data.class_def.methods) |m| V.body(m.data.function_def.body),
        else => {},
    };
}

/// `result = [...]` followed right away by `result = ",".join(result)`: the
/// first value only feeds the second, so it gets a name of its own and the
/// variable keeps one type (`__zy_rb1 = [...]; result = ",".join(__zy_rb1)`).
pub fn chainedRebinds(a: std.mem.Allocator, program: *Node) !void {
    var n: usize = 0;
    try rebindChain(a, program.data.program.body, &n);
}

fn rebindChain(a: std.mem.Allocator, body: []*Node, n: *usize) error{OutOfMemory}!void {
    var i: usize = 0;
    while (i < body.len) : (i += 1) {
        const st = body[i];
        switch (st.kind) {
            .function_def => try rebindChain(a, st.data.function_def.body, n),
            .class_def => for (st.data.class_def.methods) |m| try rebindChain(a, m.data.function_def.body, n),
            .if_stmt => {
                try rebindChain(a, st.data.if_stmt.then_body, n);
                if (st.data.if_stmt.else_body) |eb| try rebindChain(a, eb, n);
            },
            .while_stmt => try rebindChain(a, st.data.while_stmt.body, n),
            .for_stmt => try rebindChain(a, st.data.for_stmt.body, n),
            .try_stmt => {
                try rebindChain(a, st.data.try_stmt.body, n);
                for (st.data.try_stmt.handlers) |h| try rebindChain(a, h.body, n);
            },
            .with_stmt => try rebindChain(a, st.data.with_stmt.body, n),
            else => {},
        }
        if (i + 1 >= body.len) continue;
        const nx = body[i + 1];
        if (st.kind != .assign or nx.kind != .assign) continue;
        const s1 = st.data.assign;
        const s2 = nx.data.assign;
        if (s1.target_node != null or s2.target_node != null or s1.target.len == 0) continue;
        if (s1.type_annot != null or s2.type_annot != null or s1.extra_targets.len != 0 or s2.extra_targets.len != 0) continue;
        if (!std.mem.eql(u8, s1.target, s2.target)) continue;
        if (!mentions(s2.value, s1.target)) continue;
        // Only a value that changes kind is worth it: a comprehension, list,
        // dict or set literal turned into something else by a call.
        const k1 = s1.value.kind;
        if (!(k1 == .list_comp or k1 == .list or k1 == .dict or k1 == .set or k1 == .set_comp or k1 == .dict_comp)) continue;
        if (s2.value.kind != .call) continue;
        n.* += 1;
        const tmp = try std.fmt.allocPrint(a, "__zy_rb{d}", .{n.*});
        renameReads(s2.value, s1.target, tmp);
        st.data.assign.target = tmp;
    }
}

fn renameReads(e: *Node, from: []const u8, to: []const u8) void {
    const V = struct {
        from: []const u8,
        to: []const u8,
        fn visit(v: @This(), x: *Node) void {
            if (x.kind == .identifier and std.mem.eql(u8, x.data.identifier.name, v.from)) {
                x.data.identifier.name = v.to;
                return;
            }
            // A lambda or comprehension with its own variable of that name
            // keeps it.
            if (x.kind == .lambda_expr) for (x.data.lambda_expr.params) |p| if (std.mem.eql(u8, p.name, v.from)) return;
            ast.forEachChild(x, v, visit);
        }
    };
    V.visit(.{ .from = from, .to = to }, e);
}

/// `with E as r:` where `r` is also bound otherwise in the same scope (a loop
/// variable that held floats, another `with`): the value goes into a name of
/// its own and `r = <that>` opens the body, so the rebinding is an ordinary
/// assignment (a new value of another type, as Python allows).
pub fn withAsRebinds(a: std.mem.Allocator, program: *Node) !void {
    const W = struct {
        const Self = @This();
        a: std.mem.Allocator,
        n: usize = 0,
        fn countBinds(n: *Node, name: []const u8, withs: *usize, others: *usize) void {
            switch (n.kind) {
                .function_def, .class_def, .lambda_expr => return,
                .assign => if (n.data.assign.target_node == null and std.mem.eql(u8, n.data.assign.target, name)) {
                    others.* += 1;
                },
                .aug_assign => if (n.data.aug_assign.target_node == null and std.mem.eql(u8, n.data.aug_assign.target, name)) {
                    others.* += 1;
                },
                .for_stmt => if (std.mem.eql(u8, n.data.for_stmt.var_name, name)) {
                    others.* += 1;
                },
                .tuple_unpack => for (n.data.tuple_unpack.targets) |t| if (std.mem.eql(u8, t, name)) {
                    others.* += 1;
                },
                .with_stmt => for (n.data.with_stmt.items) |it| if (it.var_name) |vn| if (std.mem.eql(u8, vn, name)) {
                    withs.* += 1;
                },
                else => {},
            }
            const C = struct { name: []const u8, w: *usize, o: *usize };
            const visit = struct {
                fn f(c: C, x: *Node) void {
                    countBinds(x, c.name, c.w, c.o);
                }
            }.f;
            ast.forEachChild(n, C{ .name = name, .w = withs, .o = others }, visit);
        }
        fn scope(w: *@This(), body: []*Node) !void {
            for (body) |st| try w.rewrite(st, body);
        }
        fn rewrite(w: *@This(), n: *Node, body: []*Node) anyerror!void {
            switch (n.kind) {
                .function_def => return w.scope(n.data.function_def.body),
                .class_def => {
                    for (n.data.class_def.methods) |m| try w.rewrite(m, &.{});
                    return;
                },
                .lambda_expr => return,
                .with_stmt => {
                    const ws = &n.data.with_stmt;
                    for (ws.items) |*it| {
                        const vn = it.var_name orelse continue;
                        var withs: usize = 0;
                        var others: usize = 0;
                        for (body) |st| countBinds(st, vn, &withs, &others);
                        if (others == 0) continue;
                        w.n += 1;
                        const tmp = try std.fmt.allocPrint(w.a, "__zy_was{d}", .{w.n});
                        it.var_name = tmp;
                        const id = try w.a.create(Node);
                        id.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = tmp } } };
                        const asn = try w.a.create(Node);
                        asn.* = .{ .kind = .assign, .line = n.line, .col = n.col, .file = n.file, .data = .{ .assign = .{ .target = vn, .value = id } } };
                        const nb = try w.a.alloc(*Node, ws.body.len + 1);
                        nb[0] = asn;
                        @memcpy(nb[1..], ws.body);
                        ws.body = nb;
                    }
                },
                else => {},
            }
            const C = struct { w: *Self, body: []*Node, err: ?anyerror = null };
            var c = C{ .w = w, .body = body };
            const visit = struct {
                fn f(cc: *C, x: *Node) void {
                    cc.w.rewrite(x, cc.body) catch |e| {
                        cc.err = e;
                    };
                }
            }.f;
            ast.forEachChild(n, &c, visit);
            if (c.err) |e| return e;
        }
    };
    var w = W{ .a = a };
    try w.scope(program.data.program.body);
}

/// `def f(x): x = asarray(x); ...`: a parameter bound again at the top of
/// the function's body (not in a branch or a loop) is from there on another
/// variable (`x__zyv1`), of the type of what it is given: the parameter
/// keeps the caller's type and the code after reads the new value, as in
/// Python (the flow is straight: nothing after can see the old binding).
/// Not when something else may see the name: a nested function or class
/// that names it, `global`/`nonlocal`/`del` of it, `locals()`, `vars()`,
/// `eval`, `exec`.
pub fn paramRebinds(a: std.mem.Allocator, program: *Node) !void {
    var n: usize = 0;
    try paramRebindsIn(a, program.data.program.body, &n);
}

fn paramRebindsIn(a: std.mem.Allocator, body: []*Node, n: *usize) error{OutOfMemory}!void {
    for (body) |st| switch (st.kind) {
        .function_def => {
            try paramRebindsIn(a, st.data.function_def.body, n);
            try paramRebindsOf(a, st, n);
        },
        .class_def => for (st.data.class_def.methods) |m| {
            try paramRebindsIn(a, m.data.function_def.body, n);
            try paramRebindsOf(a, m, n);
        },
        .if_stmt => {
            try paramRebindsIn(a, st.data.if_stmt.then_body, n);
            if (st.data.if_stmt.else_body) |eb| try paramRebindsIn(a, eb, n);
        },
        .while_stmt => try paramRebindsIn(a, st.data.while_stmt.body, n),
        .for_stmt => try paramRebindsIn(a, st.data.for_stmt.body, n),
        .try_stmt => {
            try paramRebindsIn(a, st.data.try_stmt.body, n);
            for (st.data.try_stmt.handlers) |h| try paramRebindsIn(a, h.body, n);
        },
        .with_stmt => try paramRebindsIn(a, st.data.with_stmt.body, n),
        else => {},
    };
}

/// Whether anything in `body` could see `name` other than by reading and
/// binding it in order (`paramRebinds`).
fn nameEscapes(body: []const *Node, name: []const u8) bool {
    const V = struct {
        name: []const u8,
        hit: bool = false,
        fn visit(v: *@This(), x: *Node) void {
            if (v.hit) return;
            switch (x.kind) {
                .function_def, .class_def, .lambda_expr => {
                    if (mentions(x, v.name)) v.hit = true;
                    return;
                },
                .global_stmt => for (x.data.global_stmt.names) |g| if (std.mem.eql(u8, g, v.name)) {
                    v.hit = true;
                },
                .nonlocal_stmt => for (x.data.nonlocal_stmt.names) |g| if (std.mem.eql(u8, g, v.name)) {
                    v.hit = true;
                },
                .del_stmt => if (mentions(x, v.name)) {
                    v.hit = true;
                },
                .call => if (x.data.call.callee.kind == .identifier) {
                    const f = x.data.call.callee.data.identifier.name;
                    if (std.mem.eql(u8, f, "locals") or std.mem.eql(u8, f, "vars") or std.mem.eql(u8, f, "eval") or std.mem.eql(u8, f, "exec")) v.hit = true;
                },
                else => {},
            }
            ast.forEachChild(x, v, visit);
        }
    };
    var v = V{ .name = name };
    for (body) |st| V.visit(&v, st);
    return v.hit;
}

fn paramRebindsOf(a: std.mem.Allocator, def: *Node, n: *usize) error{OutOfMemory}!void {
    const fd = def.data.function_def;
    var renamed = std.StringHashMap(void).init(a);
    for (fd.body, 0..) |st, i| {
        if (st.kind != .assign) continue;
        const as = st.data.assign;
        if (as.target_node != null or as.target.len == 0 or as.type_annot != null or as.extra_targets.len != 0) continue;
        const is_param = for (fd.params) |p| {
            if (!p.is_vararg and !p.is_kwarg and std.mem.eql(u8, p.name, as.target)) break true;
        } else false;
        if (!is_param or renamed.contains(as.target)) continue;
        // (`x = f(x)`: the parameter's value made into another.)
        if (!mentions(as.value, as.target)) continue;
        if (nameEscapes(fd.body, as.target)) continue;
        try renamed.put(as.target, {});
        n.* += 1;
        const nn = try std.fmt.allocPrint(a, "{s}__zyv{d}", .{ as.target, n.* });
        const R = struct {
            old: []const u8,
            new: []const u8,
            fn visit(r: *@This(), x: *Node) void {
                switch (x.kind) {
                    .identifier => if (std.mem.eql(u8, x.data.identifier.name, r.old)) {
                        x.data.identifier.name = r.new;
                    },
                    .assign => if (std.mem.eql(u8, x.data.assign.target, r.old)) {
                        x.data.assign.target = r.new;
                    },
                    .aug_assign => if (std.mem.eql(u8, x.data.aug_assign.target, r.old)) {
                        x.data.aug_assign.target = r.new;
                    },
                    .for_stmt => if (std.mem.eql(u8, x.data.for_stmt.var_name, r.old)) {
                        x.data.for_stmt.var_name = r.new;
                    },
                    .tuple_unpack => for (x.data.tuple_unpack.targets) |*tt| {
                        if (std.mem.eql(u8, tt.*, r.old)) tt.* = r.new;
                    },
                    .walrus_expr => if (std.mem.eql(u8, x.data.walrus_expr.name, r.old)) {
                        x.data.walrus_expr.name = r.new;
                    },
                    else => {},
                }
                ast.forEachChild(x, r, visit);
            }
        };
        var r = R{ .old = as.target, .new = nn };
        // The value reads the parameter; the target and everything after
        // are the new variable.
        st.data.assign.target = nn;
        for (fd.body[i + 1 ..]) |rest| R.visit(&r, rest);
    }
}
