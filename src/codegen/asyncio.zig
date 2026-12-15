//! `asyncio`: la emisión de `await`, `asyncio.run` y `asyncio.gather`.
//!
//! Una corrutina es una función normal que corre dentro de una tarea (una
//! fibra, ver rt_async.zig). `await f(x)` es la llamada `f(x)`. Lo que lanza
//! tareas —`asyncio.run(f(x))` y `asyncio.gather(f(x), g(y))`— recibe las
//! llamadas **sin ejecutar**: se evalúan sus argumentos (como Python al crear
//! la corrutina) en un contexto, y la tarea hace la llamada desde él con
//! `go`, que deja el resultado en `out`.

const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const codegen = @import("mod.zig");
const Scope = @import("scope.zig").Scope;
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Node = ast.Node;

fn isCallTo(n: *Node, name: []const u8) bool {
    return n.kind == .call and n.data.call.callee.kind == .identifier and
        std.mem.eql(u8, n.data.call.callee.data.identifier.name, name);
}

/// `await x` (el parser lo escribe `__zy_await(x)`).
pub fn emitAwait(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const a = node.data.call.args[0];
    if (isCallTo(a, "__zy_asyncio_gather")) return emitGather(self, a, scope) catch |e| {
        self.noteErrNode(a);
        return e;
    };
    // Una corrutina o una tarea guardadas en una variable.
    if (aioKind(self, a)) |k| {
        try self.ws(if (std.mem.eql(u8, k, "__ZyCoro")) "(__zy_coro_await(" else "(__zy_task_await(");
        try self.emitExpr(a, scope);
        try self.w(") catch {{ {s} }})", .{try failStmt(self)});
        return;
    }
    // One of no fixed type kept in a variable, an attribute or an item (a
    // task in a list of tasks of several result types): by what it holds
    // when it runs. (A call under `await` runs the coroutine it calls, here:
    // its value is the result.)
    if (self.typeOf(a)) |t| if (t.kind == .dynamic and a.kind != .call) {
        try self.ws("(__zy_dyn_await_try(");
        try self.emitExpr(a, scope);
        try self.w(") catch {{ {s} }})", .{try failStmt(self)});
        return;
    };
    try self.emitExpr(a, scope);
}

/// `__ZyCoro` / `__ZyTask` si `n` es una corrutina o una tarea (valores).
fn aioKind(self: *Codegen, n: *Node) ?[]const u8 {
    const t = self.typeOf(n) orelse return null;
    if (t.kind != .instance or t.elem == null) return null;
    if (std.mem.eql(u8, t.class_name, "__ZyCoro") or std.mem.eql(u8, t.class_name, "__ZyTask")) return t.class_name;
    return null;
}

/// ¿La llamada a un `async def` sin `await` (da una corrutina)?
pub fn isCoroCall(self: *Codegen, node: *Node) bool {
    if (node.data.call.direct) return false;
    const k = aioKind(self, node) orelse return false;
    if (!std.mem.eql(u8, k, "__ZyCoro")) return false;
    const cal = node.data.call.callee;
    // A function of the runtime: only one that is a coroutine function (its
    // `coro` in the table); others may just pass a coroutine on.
    if (cal.kind == .identifier and std.mem.startsWith(u8, cal.data.identifier.name, "__zy_")) {
        const mem = @import("../stdlib/mod.zig").findSymbol(cal.data.identifier.name) orelse return false;
        return mem.coro;
    }
    return true;
}

/// `f(x)` de un `async def` sin `await`: la corrutina, con los argumentos ya
/// evaluados en su contexto (en el montón: puede sobrevivir a este bloque).
pub fn emitCoroValue(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    const tag = try std.fmt.allocPrint(self.arena, "c{d}", .{n});
    try self.w("__coro{d}: {{ ", .{n});
    const v = try emitJob(self, node, scope, tag, true);
    try self.w("break :__coro{d} __ZyCoro({s}){{ .job = __zy_aio_job({s}), .out = &{s}.out }}; }}", .{ n, try resultType(self, node), v, v });
}

/// Lo que se hace si una tarea terminó con una excepción (ya en `__zy_exc`):
/// saltar al manejador, subirla o, sin nadie que la capture, la traza.
pub fn failStmt(self: *Codegen) CodegenError![]const u8 {
    if (self.cur_try_label) |label|
        return std.fmt.allocPrint(self.arena, "{{ {s} = true; {s} = __zy_exc.type_id; break :{s}; }}", .{ self.cur_try_flag.?, self.cur_try_id.?, label });
    if (self.cur_can_raise) return "return error.ZyRaise;";
    return "__zy_unhandled();";
}

/// El tipo Zig del resultado de una corrutina.
fn resultType(self: *Codegen, call_node: *Node) CodegenError![]const u8 {
    var t = self.typeOf(call_node) orelse return "void";
    // Una corrutina: lo que da.
    if (aioKind(self, call_node) != null) t = t.elem.?;
    if (t.kind == .none or t.kind == .void) return "void";
    return types.zigTypeName(self.arena, t);
}

/// El contexto de una corrutina por lanzar: `const <S> = struct {...}; var
/// <v> = <S>{...};`. Devuelve el nombre de la variable.
fn emitJob(self: *Codegen, call_node: *Node, scope: *Scope, tag: []const u8, heap: bool) CodegenError![]const u8 {
    const c = call_node.data.call;
    const rname = try resultType(self, call_node);

    // Lo que se captura: el receptor de un método y los argumentos.
    var caps = std.ArrayList(*Node).empty;
    const recv: ?*Node = if (c.callee.kind == .member) c.callee.data.member.target else null;
    if (recv) |r| try caps.append(self.arena, r);
    for (c.args) |a| try caps.append(self.arena, a);
    for (c.kwargs) |kw| try caps.append(self.arena, kw.value);

    // Una corrutina anidada (un closure, valor local): también se captura,
    // la struct del contexto no ve los locales de fuera.
    const clo_name: ?[]const u8 = if (c.callee.kind == .identifier) blk: {
        const nm = c.callee.data.identifier.name;
        const vt = scope.lookup(nm) orelse break :blk null;
        if (vt.kind != .closure) break :blk null;
        if (self.cur_captures != null and self.cur_captures.?.contains(nm)) break :blk null;
        break :blk nm;
    } else null;
    if (clo_name) |nm| try self.w("const __AioF_{s} = @TypeOf({s}); ", .{ tag, try self.sanitizeIdent(nm) });

    // La struct: un campo por captura y el resultado.
    try self.w("const __AioS_{s} = struct {{ ", .{tag});
    if (clo_name != null) try self.w("fc: __AioF_{s}, ", .{tag});
    for (caps.items, 0..) |cap, k| {
        const t = self.typeOf(cap);
        const tn: []const u8 = if (t) |tt| try types.zigTypeName(self.arena, tt) else "ZyAny";
        try self.w("a{d}: {s}, ", .{ k, tn });
    }
    try self.w("out: {s} = undefined, ", .{rname});
    try self.ws("fn go(__p: *anyopaque) __zy_RErr!void { const __ctx: *@This() = @ptrCast(@alignCast(__p)); _ = &__ctx; __ctx.out = ");

    // La llamada, con cada captura cambiada por su campo del contexto.
    var inner = Scope.initChild(self.arena, scope);
    const saved_alias = try self.name_alias.clone();
    const saved_label = self.cur_try_label;
    const saved_raise = self.cur_can_raise;
    self.cur_try_label = null;
    self.cur_can_raise = true;
    if (clo_name) |nm| try self.name_alias.put(nm, "__ctx.fc");
    var repl = try self.arena.alloc(*Node, caps.items.len);
    for (caps.items, 0..) |cap, k| {
        const nm = try std.fmt.allocPrint(self.arena, "__aio_{s}_{d}", .{ tag, k });
        const id = try self.arena.create(Node);
        id.* = .{ .kind = .identifier, .line = cap.line, .col = cap.col, .data = .{ .identifier = .{ .name = nm } } };
        id.type_id = cap.type_id;
        repl[k] = id;
        try self.name_alias.put(nm, try std.fmt.allocPrint(self.arena, "__ctx.a{d}", .{k}));
        if (self.typeOf(cap)) |t| try inner.put(nm, t);
    }
    var nc = c;
    var at: usize = 0;
    if (recv != null) {
        const callee = try self.arena.create(Node);
        callee.* = c.callee.*;
        callee.data.member.target = repl[0];
        nc.callee = callee;
        at = 1;
    }
    const nargs = try self.arena.alloc(*Node, c.args.len);
    for (nargs, 0..) |*a, i| a.* = repl[at + i];
    nc.args = nargs;
    at += c.args.len;
    const nkw = try self.arena.alloc(ast.KwArg, c.kwargs.len);
    for (nkw, 0..) |*kw, i| kw.* = .{ .name = c.kwargs[i].name, .value = repl[at + i] };
    nc.kwargs = nkw;
    nc.direct = true; // la tarea la ejecuta: aquí no es un valor corrutina
    const ncall = try self.arena.create(Node);
    ncall.* = call_node.*;
    ncall.data = .{ .call = nc };
    try self.emitExpr(ncall, &inner);
    self.cur_try_label = saved_label;
    self.cur_can_raise = saved_raise;
    self.name_alias.deinit();
    self.name_alias = saved_alias;
    try self.ws("; } }; ");

    // El contexto, con los argumentos evaluados ahora.
    const v = try std.fmt.allocPrint(self.arena, "__aioc_{s}", .{tag});
    // En el montón (una corrutina como valor) o en la pila (gather/run, que
    // esperan a la tarea en este mismo bloque).
    if (heap) try self.w("const {s} = __zy_aio_new(__AioS_{s}{{ ", .{ v, tag }) else try self.w("var {s} = __AioS_{s}{{ ", .{ v, tag });
    if (clo_name) |nm| try self.w(".fc = {s}, ", .{try self.sanitizeIdent(nm)});
    for (caps.items, 0..) |cap, k| {
        try self.w(".a{d} = ", .{k});
        const t = self.typeOf(cap);
        if (t != null and t.?.kind == .int) try self.emitAsZyInt(cap, scope) else try self.emitExpr(cap, scope);
        try self.ws(", ");
    }
    try self.ws(if (heap) "}); " else "}; ");
    return v;
}

/// `asyncio.run(f(x))`: el valor que devuelve `f`.
pub fn emitRun(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const c = node.data.call;
    if (c.args.len != 1 or c.args[0].kind != .call) {
        if (c.args.len == 1) return self.emitExpr(c.args[0], scope);
        return error.UnsupportedConstruct;
    }
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    const tag = try std.fmt.allocPrint(self.arena, "r{d}", .{n});
    // Dentro de `@as(...)`: como sentencia (`asyncio.run(main())`) un bloque
    // con etiqueta suelto no es válido en Zig.
    try self.w("@as({s}, __aior{d}: {{ ", .{ try resultType(self, c.args[0]), n });
    const v = try emitJob(self, c.args[0], scope, tag, false);
    try self.w("if (__zy_aio_run(__zy_aio_job(&{s}))) {s} break :__aior{d} {s}.out; }})", .{ v, try failStmt(self), n, v });
}

/// `await asyncio.wait_for(f(x), plazo)`: lo que da `f`, o `TimeoutError`
/// si no termina a tiempo (rt_async.zig `__zy_aio_wait_for`).
pub fn emitWaitFor(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const c = node.data.call;
    var timeout: ?*Node = if (c.args.len >= 2) c.args[1] else null;
    for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, "timeout")) {
        timeout = kw.value;
    };
    if (c.args.len < 1 or c.args[0].kind != .call) return error.UnsupportedConstruct;
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    const tag = try std.fmt.allocPrint(self.arena, "w{d}", .{n});
    try self.w("@as({s}, __aiow{d}: {{ ", .{ try resultType(self, c.args[0]), n });
    const v = try emitJob(self, c.args[0], scope, tag, false);
    try self.w("if (__zy_aio_wait_for(__zy_aio_job(&{s}), __zy_aio_timeout(", .{v});
    if (timeout) |t| try self.emitExpr(t, scope) else try self.ws("null");
    try self.w("))) {s} break :__aiow{d} {s}.out; }})", .{ try failStmt(self), n, v });
}

/// `await asyncio.start_server(manejador, host, puerto)`: el manejador (ya
/// especializado con `(reader, writer)` por el monomorfizador) va al runtime
/// como puntero a función.
pub fn emitStartServer(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const c = node.data.call;
    if (c.args.len < 1 or c.args[0].kind != .identifier) return error.UnsupportedConstruct;
    var host: ?*Node = if (c.args.len >= 2) c.args[1] else null;
    var port: ?*Node = if (c.args.len >= 3) c.args[2] else null;
    for (c.kwargs) |kw| {
        if (std.mem.eql(u8, kw.name, "host")) host = kw.value;
        if (std.mem.eql(u8, kw.name, "port")) port = kw.value;
    }
    const h = c.args[0].data.identifier.name;
    try self.w("(__zy_asyncio_start_server_try(struct {{ fn h(r: __ZyAioReader, w: __ZyAioWriter) __zy_RErr!void {{ const __r = {s}(r, w); if (comptime @typeInfo(@TypeOf(__r)) == .error_union) _ = try __r; }} }}.h, ", .{h});
    if (host) |x| try self.emitExpr(x, scope) else try self.ws("\"127.0.0.1\"");
    try self.ws(", ");
    if (port) |x| {
        try self.ws("__zy_opt_i64(");
        try self.emitExpr(x, scope);
        try self.ws(") orelse 0");
    } else try self.ws("0");
    try self.w(") catch {{ {s} }})", .{try failStmt(self)});
}

/// `gather` over tasks (`create_task`'s), coroutine calls made tasks, or a
/// list of either (`*xs`); `return_exceptions=` puts each exception in its
/// place instead of raising the first.
fn emitGatherTasks(self: *Codegen, node: *Node, ret_exc: ?*Node, scope: *Scope) CodegenError!void {
    const c = node.data.call;
    const lt = self.typeOf(node);
    const en: []const u8 = if (lt) |t| (if (t.elem) |e| try types.zigTypeName(self.arena, e) else "ZyAny") else "ZyAny";
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("__aiog{d}: {{ var __l{d} = ZyList({s}).init(); const __re{d} = ", .{ n, n, en, n });
    if (ret_exc) |r| try self.emitTruthy(r, scope) else try self.ws("false");
    try self.w("; _ = &__re{d}; ", .{n});
    if (c.star_args) |sa| {
        try self.ws("if (__zy_aio_gather_list(");
        try self.emitExpr(sa, scope);
        try self.w(", &__l{d}, __re{d})) {s} break :__aiog{d} __l{d}; }}", .{ n, n, try failStmt(self), n, n });
        return;
    }
    for (c.args, 0..) |a, i| {
        try self.w("const __gt{d}_{d} = ", .{ n, i });
        if (aioKind(self, a) != null) {
            if (std.mem.eql(u8, aioKind(self, a).?, "__ZyCoro")) {
                try self.ws("__zy_asyncio_create_task(");
                try self.emitExpr(a, scope);
                try self.ws(")");
            } else try self.emitExpr(a, scope);
        } else if (a.kind == .call) {
            try self.ws("__zy_asyncio_create_task(");
            try emitCoroValue(self, a, scope);
            try self.ws(")");
        } else return error.UnsupportedConstruct;
        try self.ws("; ");
    }
    try self.ws("if (__zy_aio_await_all(&.{ ");
    for (c.args, 0..) |_, i| try self.w("__gt{d}_{d}.t, ", .{ n, i });
    try self.w("}})) {s} ", .{try failStmt(self)});
    for (c.args, 0..) |_, i| {
        try self.w("if (__zy_task_end(__gt{d}_{d})) |__e| {{ if (__re{d}) __l{d}.append(__zy_conv_as({s}, __zy_exc_as_value(__e))) else {{ __zy_exc = __e; {s} }} }} else __l{d}.append(__zy_conv_as({s}, __gt{d}_{d}.out.*)); ", .{ n, i, n, n, en, try failStmt(self), n, en, n, i });
    }
    try self.w("break :__aiog{d} __l{d}; }}", .{ n, n });
}

/// `await asyncio.gather(f(x), g(y))`: la lista de los resultados, en el
/// orden de los argumentos.
pub fn emitGather(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const c = node.data.call;
    var ret_exc: ?*Node = null;
    for (c.kwargs) |kw| {
        if (!std.mem.eql(u8, kw.name, "return_exceptions")) return error.UnsupportedConstruct;
        ret_exc = kw.value;
    }
    const lt = self.typeOf(node);
    const elem = if (lt) |t| t.elem else null;
    const dyn = elem != null and elem.?.kind == .dynamic;
    // Tasks among the arguments, or `return_exceptions=`: every argument as
    // a task (a coroutine call becomes one), waited for together.
    var tasks_path = ret_exc != null;
    for (c.args) |a| if (a.kind != .call or aioKind(self, a) != null) {
        tasks_path = true;
    };
    if (c.star_args) |sa| if (self.typeOf(sa)) |st| if (st.elem) |e| if (e.kind == .instance and std.mem.eql(u8, e.class_name, "__ZyTask")) {
        tasks_path = true;
    };
    if (tasks_path) return emitGatherTasks(self, node, ret_exc, scope);
    // `gather(*corrutinas)`: una lista de corrutinas ya creadas.
    if (c.star_args) |sa| {
        if (c.args.len > 0 or elem == null or dyn) return error.UnsupportedConstruct;
        const n = self.tmp_counter;
        self.tmp_counter += 1;
        try self.w("__aiog{d}: {{ var __l{d} = ZyList({s}).init(); if (__zy_aio_gather_coros(", .{ n, n, try types.zigTypeName(self.arena, elem.?) });
        try self.emitExpr(sa, scope);
        try self.w(", &__l{d})) {s} break :__aiog{d} __l{d}; }}", .{ n, try failStmt(self), n, n });
        return;
    }
    const en: []const u8 = if (elem) |e| try types.zigTypeName(self.arena, e) else "ZyAny";
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    try self.w("__aiog{d}: {{ ", .{n});
    var vars = std.ArrayList([]const u8).empty;
    for (c.args, 0..) |a, i| {
        if (a.kind != .call) return error.UnsupportedConstruct;
        const tag = try std.fmt.allocPrint(self.arena, "g{d}_{d}", .{ n, i });
        try vars.append(self.arena, try emitJob(self, a, scope, tag, false));
    }
    try self.ws("if (__zy_aio_gather(&.{ ");
    for (vars.items) |v| try self.w("__zy_aio_job(&{s}), ", .{v});
    try self.w("}})) {s} ", .{try failStmt(self)});
    try self.w("var __l{d} = ZyList({s}).init(); ", .{ n, en });
    for (vars.items) |v| {
        if (dyn) try self.w("__l{d}.append(ZyAny.from({s}.out)); ", .{ n, v }) else try self.w("__l{d}.append({s}.out); ", .{ n, v });
    }
    try self.w("break :__aiog{d} __l{d}; }}", .{ n, n });
}
