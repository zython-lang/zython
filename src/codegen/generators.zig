// Generator state-machine codegen. Extracted from codegen/mod.zig as part of
// the Fase 0 reorganization. These are free functions taking `*Codegen`; the
// `Codegen` struct in mod.zig delegates to `emitGenerator` here. Intra-cluster
// calls are direct (e.g. `compileGenInto(self, ...)`); calls to methods that
// remain on the struct still go through `self.` (e.g. `self.emitExpr(...)`).
const std = @import("std");
const ast = @import("../ast.zig");
const exceptions = @import("exceptions.zig");
const types = @import("../types.zig");
const mono = @import("../mono.zig");
const codegen = @import("mod.zig");

const Node = ast.Node;
const Type = types.Type;
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Scope = @import("scope.zig").Scope;

// A single state's emitted code (the statements run when `self.state == id`).
pub const GenStateBuf = struct {
    id: u32,
    out: std.ArrayList(u8),
};

pub fn emitGenerator(self: *Codegen, inst: mono.Instance) CodegenError!void {
    // Dentro del cuerpo, las operaciones capturables (`next(it)` bajo un
    // `try`) usan su forma que lanza; y si el cuerpo puede lanzar, `send`
    // devuelve la excepción.
    const saved_live = self.cur_exc_live;
    const saved_can = self.cur_can_raise;
    self.cur_exc_live = true;
    self.cur_can_raise = @import("exceptions.zig").genRaises(self, inst.ret);
    defer {
        self.cur_exc_live = saved_live;
        self.cur_can_raise = saved_can;
    }
    const struct_name = try types.zigTypeName(self.arena, inst.ret); // __ZyGenN
    const elem = inst.ret.elem.?;
    const elem_tn = try types.zigTypeName(self.arena, elem);
    // Lo que llega con `.send(v)`: del tipo de lo que produce, salvo si sus
    // `yield` no llevan valor (entonces cualquier cosa: dinámico).
    const sent_tn = if (elem.kind == .void or elem.kind == .none or self.m.send_dyn) "ZyAny" else elem_tn;

    // Collect field names: every parameter plus every assigned local and
    // loop variable in the body. These persist across yields.
    var fields = std.StringHashMap(void).init(self.arena);
    var field_order = std.ArrayList([]const u8).empty;
    var field_types = std.StringHashMap(*Type).init(self.arena);
    for (inst.params) |p| {
        if (!fields.contains(p.name)) {
            try fields.put(p.name, {});
            try field_order.append(self.arena, p.name);
            try field_types.put(p.name, p.ty);
        }
    }
    // A local named like a member of the generated struct (`next`,
    // `state`...) would clash with it: it is renamed in this
    // specialization's own body (`ownBody`), as a Zig keyword is.
    renameMemberClashes(self, inst.body);
    versionParamRebinds(self, inst);
    self.yfrom_counter = 0; // collect phase: name __yfrom_N fields
    try collectGenFields(self, inst.body, &fields, &field_order, &field_types);
    try collectWalrusFields(self, inst.body, &fields, &field_order, &field_types);
    // A name the generator declares `global` is the module's variable, not
    // a field of its own.
    var globals = std.StringHashMap(void).init(self.arena);
    {
        const G = struct {
            fn go(names: *std.StringHashMap(void), n: *Node) void {
                if (n.kind == .global_stmt) for (n.data.global_stmt.names) |g| names.put(g, {}) catch {};
                if (n.kind == .function_def or n.kind == .class_def or n.kind == .lambda_expr) return;
                ast.forEachChild(n, names, go);
            }
        };
        for (inst.body) |st| G.go(&globals, st);
        if (globals.count() > 0) {
            var kept = std.ArrayList([]const u8).empty;
            for (field_order.items) |f| {
                if (globals.contains(f)) {
                    _ = fields.remove(f);
                    _ = field_types.remove(f);
                } else try kept.append(self.arena, f);
            }
            field_order = kept;
        }
    }

    // Build the states into separate buffers, then emit them flat. Using a
    // per-state buffer avoids any nesting/brace-balancing across splits.
    const saved_fields = self.cur_gen_fields;
    const saved_caps = self.cur_captures;
    const saved_counter = self.gen_state_counter;
    const saved_done = self.gen_done_state;
    const saved_states = self.gen_states;
    const saved_cur = self.gen_cur;
    const saved_brk = self.gen_break_state;
    const saved_cont_st = self.gen_continue_state;
    var states = std.ArrayList(GenStateBuf).empty;
    self.cur_gen_fields = &fields;
    const saved_globals = self.cur_gen_globals;
    self.cur_gen_globals = &globals;
    defer self.cur_gen_globals = saved_globals;
    const saved_types = self.cur_gen_types;
    self.cur_gen_types = &field_types;
    defer self.cur_gen_types = saved_types;
    self.cur_captures = &fields; // reads of field names rewrite to self.<name>
    // (Its fields are `self`'s, whatever function the generator is in.)
    const saved_recv = self.capture_recv;
    self.capture_recv = "self";
    defer self.capture_recv = saved_recv;
    self.gen_state_counter = 0;
    self.yfrom_counter = 0; // emit phase: match names from collect phase
    self.gen_states = &states;
    self.gen_break_state = null;
    self.gen_continue_state = null;
    // NOTE: self.out is redirected to state buffers by compileGenInto and
    // restored by it; we must NOT snapshot/restore it here, or the struct
    // emission below would be discarded.
    defer {
        self.cur_gen_fields = saved_fields;
        self.cur_captures = saved_caps;
        self.gen_state_counter = saved_counter;
        self.gen_done_state = saved_done;
        self.gen_states = saved_states;
        self.gen_cur = saved_cur;
        self.gen_break_state = saved_brk;
        self.gen_continue_state = saved_cont_st;
    }

    // `try` around a `yield`: states carry their exception regions.
    const saved_uses = g_uses_try;
    const saved_h = g_handler;
    const saved_c = g_closer;
    g_uses_try = hasTryYield(self, inst.body);
    g_handler = NONE;
    g_closer = NONE;
    defer {
        g_uses_try = saved_uses;
        g_handler = saved_h;
        g_closer = saved_c;
    }
    const uses_try = g_uses_try;
    const saved_dyn = g_elem_dyn;
    g_elem_dyn = elem.kind == .dynamic;
    defer g_elem_dyn = saved_dyn;
    const saved_yf = g_yfroms;
    g_yfroms = .empty;
    defer g_yfroms = saved_yf;
    const saved_none = g_elem_none;
    g_elem_none = elem.kind == .void or elem.kind == .none;
    defer g_elem_none = saved_none;
    const saved_opt = g_elem_opt;
    g_elem_opt = if (elem.kind == .optional) elem_tn else null;
    defer g_elem_opt = saved_opt;
    const saved_tn = g_elem_tn;
    g_elem_tn = if (elem.kind == .void or elem.kind == .none or elem.kind == .dynamic or elem.kind == .unknown) null else elem_tn;
    defer g_elem_tn = saved_tn;
    const saved_ret = g_ret_ty;
    g_ret_ty = inst.ret.ret;
    defer g_ret_ty = saved_ret;
    const entry = try newState(self);
    const done = try newState(self);
    self.gen_done_state = done;

    // Compile the body into the entry state; on fall-through go to `done`.
    try compileGenInto(self, entry, inst.body, done);
    // Terminal state: yield null forever.
    {
        var buf = stateBuf(self, done).*;
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{done}));
        try appendStmt(self, &buf, 4, "return null;\n");
        stateBuf(self, done).* = buf;
    }

    // Now emit the struct with all states flat into the real output (which
    // compileGenInto has already restored on self.out).
    // The state machine lives on the heap (`{N}_S`); the generator is a
    // handle to it, so every copy is the one object Python's generator is
    // (`iter(g) is g`, `next(g)` inside a function it was passed to).
    try self.w("const {s}_S = struct {{\n", .{struct_name});
    try self.ws("    state: u32 = 0,\n");
    // While its code runs (`gi_running`).
    try self.ws("    __running: bool = false,\n");
    const def_line: i64 = if (inst.body.len > 0) @intCast(inst.body[0].line) else 0;
    try self.w("    __lineno: i64 = {d},\n", .{def_line});
    // Holds the value passed via `.send(v)`; read at `x = yield` resume points.
    try self.w("    __sent: ?{s} = null,\n", .{sent_tn});
    // What it returns (`yield from`'s value, `StopIteration.value`), once
    // it has returned it (`__has_ret`).
    if (inst.ret.ret) |rt| try self.w("    __ret: {s} = undefined,\n    __has_ret: bool = false,\n", .{try genFieldTypeName(self, rt)});
    if (uses_try) {
        try self.w("    __handler: u32 = {d},\n", .{NONE});
        try self.w("    __closer: u32 = {d},\n", .{NONE});
        try self.ws("    __eval: __ZyExcVal = .{},\n");
    }
    for (field_order.items) |fname| {
        const fty = field_types.get(fname).?;
        // El campo que guarda la secuencia de un `for` sobre una lista almacena
        // su slice: el estado indexa con `[i]` y mide con `.len`, que un ZyList
        // no tiene.
        const ftn = if (std.mem.startsWith(u8, fname, "__seq_") and fty.kind == .list and field_types.contains(fname["__seq_".len..]))
            // (Of the loop variable's own type: what the loop gives it.)
            try std.fmt.allocPrint(self.arena, "[]const {s}", .{try genFieldTypeName(self, field_types.get(fname["__seq_".len..]).?)})
        else if (std.mem.startsWith(u8, fname, "__seq_") and fty.kind == .list)
            try std.fmt.allocPrint(self.arena, "[]const {s}", .{try types.zigTypeName(self.arena, fty.elem orelse try self.store.mkInt(64, true))})
        else if (std.mem.startsWith(u8, fname, "__seq_") and fty.kind == .dynamic)
            // A dynamic value gone through by a `for`: step by step.
            try self.arena.dupe(u8, "__ZyAnyIter")
        else if (std.mem.startsWith(u8, fname, "__seq_") and fty.kind == .generator and fty.gen_id != types.TypeStore.iter_gen_id)
            // A generator gone through by a `for`: an object on the heap
            // (generators that go through one another, or themselves, would
            // otherwise hold each other by value).
            try std.fmt.allocPrint(self.arena, "*{s}", .{try genFieldTypeName(self, fty)})
        else if (std.mem.startsWith(u8, fname, "__yfrom_")) blk: {
            const sub_tn = try genFieldTypeName(self, fty);
            // A generator of the program: on the heap, as the one of a
            // `for`; recursive ones (`yield from flat(v)` inside `flat`,
            // or generators that delegate to one another) would otherwise
            // hold themselves.
            if (std.mem.eql(u8, sub_tn, struct_name) or (fty.kind == .generator and fty.gen_id != types.TypeStore.iter_gen_id))
                break :blk try std.fmt.allocPrint(self.arena, "*{s}", .{sub_tn});
            // `yield from` delega en cualquier iterable, no solo en otro
            // generador: el campo guarda el iterador que le corresponda.
            break :blk try std.fmt.allocPrint(self.arena, "__ZyIterOf({s})", .{sub_tn});
        }
        else blk: {
            const tn = try genFieldTypeName(self, fty);
            // A variable holding a generator of this same function (`chunks
            // = it_list(...)` inside `it_list`): on the heap, or the struct
            // would hold itself (`__zy_conv_as` boxes what goes in).
            if (std.mem.eql(u8, tn, struct_name)) break :blk try std.fmt.allocPrint(self.arena, "*{s}", .{tn});
            break :blk tn;
        };
        try self.w("    {s}: {s} = undefined,\n", .{ try self.fieldIdent(fname), ftn });
    }
    // The core resumable driver. `next()` is `send(null)`; `send(v)` records
    // the sent value (consumed by a `x = yield` resume) and resumes the SM.
    // Si el cuerpo puede lanzar, `next`/`send` devuelven la excepción, y el
    // generador queda terminado (como en Python).
    const raises = @import("exceptions.zig").genRaises(self, inst.ret);
    const ret_tn = if (raises) try std.fmt.allocPrint(self.arena, "__zy_RErr!?{s}", .{elem_tn}) else try std.fmt.allocPrint(self.arena, "?{s}", .{elem_tn});
    try self.w("    pub fn next(self: *@This()) {s} {{\n", .{ret_tn});
    try self.ws("        return self.send(null);\n");
    try self.ws("    }\n");
    if (raises) {
        try self.w("    pub fn send(self: *@This(), __v: ?{s}) {s} {{\n", .{ sent_tn, ret_tn });
        // PEP 479: a StopIteration raised inside the body becomes a
        // RuntimeError (it would otherwise look like the end of iteration).
        try self.w("        return self.sendInner(__v) catch |e| {{ self.state = {d}; if (e == error.ZyRaise and __zy_exc.type_id == __ZY_STOP_ITERATION) return __zy_raise(__ZY_RUNTIME_ERROR, \"generator raised StopIteration\"); return e; }};\n", .{done});
        try self.ws("    }\n");
    }
    try self.w("    pub fn {s}(self: *@This(), __v: ?{s}) {s} {{\n", .{ if (raises) "sendInner" else "send", sent_tn, ret_tn });
    try self.ws("        self.__sent = __v;\n");
    // Push a traceback frame only when the generator body can fail/raise or
    // invoke functions that may fail — non-raising generators skip per-step TLS pushes.
    const needs_frame = raises or uses_try or @import("mod.zig").all_frames or (try self.frameFuncs()).contains(inst.mangled_name);
    if (needs_frame) {
        const gfile: ?[]const u8 = if (inst.body.len > 0) ast.fileOf(inst.body[0]) else null;
        if (gfile) |f| {
            try self.w("        const __zgf = __zy_push_f(\"{s}\", \"{f}\");\n", .{ ast.displayName(inst.base_name), std.zig.fmtString(f) });
        } else try self.w("        const __zgf = __zy_push(\"{s}\");\n", .{ast.displayName(inst.base_name)});
        try self.ws("        _ = __zgf;\n        defer __zy_pop();\n");
    }
    if (uses_try) {
        // An exception raised in a state inside a `try` resumes at the
        // state that handles it, with the exception saved.
        if (raises) {
            try self.ws("        while (true) {\n");
            try self.ws("            return self.__step() catch |e| {\n");
            try self.w("                if (e == error.ZyRaise and self.__handler != {d}) {{ self.__eval = __zy_exc_val(); self.state = self.__handler; continue; }}\n", .{NONE});
            try self.ws("                return e;\n");
            try self.ws("            };\n");
            try self.ws("        }\n");
        } else {
            try self.ws("        return self.__step();\n");
        }
        try self.ws("    }\n");
        try self.w("    fn __step(self: *@This()) {s} {{\n", .{ret_tn});
    }
    // (The body's compile-time work, as a function's: a call through a
    // value that may be any of the program's functions is a large switch.)
    try self.ws("        @setEvalBranchQuota(1000000);\n");
    const sm_at = self.out.items.len;
    try self.ws("        sm: switch (self.state) {\n");
    for (states.items) |st| {
        try self.w("            {d} => {{\n", .{st.id});
        // Lo que sigue a un salto del nivel del estado (`continue :sm`,
        // `return`) no se alcanza nunca (Zig no lo admite): se corta.
        var text = st.out.items;
        var pos: usize = 0;
        while (pos < text.len) {
            const eol = std.mem.indexOfScalarPos(u8, text, pos, '\n') orelse text.len;
            const line = text[pos..eol];
            const ind = "                ";
            if (std.mem.startsWith(u8, line, ind) and line.len > ind.len and line[ind.len] != ' ') {
                const body = line[ind.len..];
                if (std.mem.startsWith(u8, body, "continue :sm") or std.mem.startsWith(u8, body, "return")) {
                    text = text[0..@min(eol + 1, text.len)];
                    break;
                }
            }
            pos = eol + 1;
        }
        try self.ws(text);
        try self.ws("            },\n");
    }
    try self.ws("            else => return null,\n");
    try self.ws("        }\n");
    try self.ws("    }\n");
    // No state jumps to another (every one ends in `return`): Zig rejects
    // the unused label.
    if (std.mem.indexOf(u8, self.out.items[sm_at..], "continue :sm") == null)
        try self.out.replaceRange(self.arena, sm_at + 8, 4, "");
    // close(): mark the generator finished so subsequent next()/send() yield
    // null, matching Python's StopIteration-after-close behavior.
    try self.w("    pub fn close(self: *@This()) void {{\n", .{});
    // Waiting in a `yield from`: the sub-generator is closed first (its
    // `finally` blocks run), as Python's `close` does.
    if (g_yfroms.items.len > 0) {
        try self.ws("        switch (self.state) {\n");
        for (g_yfroms.items) |yf| try self.w("            {d} => if (comptime @hasDecl(__ZyObjOf(@TypeOf(self.{s})), \"close\")) self.{s}.close(),\n", .{ yf.ys, yf.field, yf.field });
        try self.ws("            else => {},\n        }\n");
    }
    if (uses_try) {
        // Closed while suspended inside a `try` with handlers: GeneratorExit
        // raised where it waits, as Python's `close` does (`except
        // GeneratorExit:` runs, then the `finally` blocks); what it raises
        // then ends it. (The exception being handled outside stays as it was.)
        try self.w("        if (self.state != {d} and self.state != 0 and self.__handler != {d}) {{\n", .{ done, NONE });
        try self.ws("            const __saved = __zy_exc;\n");
        try self.ws("            __zy_set_exc(__ZY_GENERATOR_EXIT, \"\", \"\", 0);\n");
        try self.ws("            self.__eval = __zy_exc_val();\n");
        try self.ws("            self.state = self.__handler;\n");
        try self.w("            _ = {s};\n", .{if (raises) "self.send(null) catch null" else "self.__step()"});
        try self.ws("            __zy_exc = __saved;\n");
        // Closed while suspended inside a `try ... finally`: the `finally`
        // blocks run, as Python's `GeneratorExit` makes them.
        try self.w("        }} else if (self.__closer != {d} and self.state != {d}) {{ self.state = self.__closer; _ = self.__step(){s}; }}\n", .{ NONE, done, if (raises) " catch null" else "" });
    }
    try self.w("        self.state = {d};\n", .{done});
    try self.ws("    }\n");
    // throw(): la excepción ya está puesta (`__zy_exc`); se lanza en el punto
    // donde el generador está suspendido. Si un `try` del cuerpo la recoge,
    // sigue desde su manejador y devuelve el siguiente valor; si no, el
    // generador termina y la excepción sale de `throw`.
    try self.w("    pub fn throw(self: *@This()) __zy_RErr!?{s} {{\n", .{elem_tn});
    // Waiting in a `yield from`: thrown into the sub-generator, as Python's
    // `throw` does. What it gives next is this one's; if it ends, this one
    // goes on after the `yield from`; what it raises is raised here, where
    // this one waits.
    if (g_yfroms.items.len > 0) {
        try self.ws("        switch (self.state) {\n");
        for (g_yfroms.items) |yf| {
            try self.w("            {d} => if (comptime @hasDecl(__ZyObjOf(@TypeOf(self.{s})), \"throw\")) {{\n", .{ yf.ys, yf.field });
            try self.w("                if (self.{s}.throw()) |__yfr| {{\n", .{yf.field});
            try self.w("                    if (__yfr) |__yfv| return {s};\n", .{yf.yv});
            try self.w("                    self.state = {d};\n", .{yf.after});
            try self.w("                    return {s};\n", .{if (raises) "self.send(null)" else "self.next()"});
            try self.ws("                } else |_| {}\n            },\n");
        }
        try self.ws("            else => {},\n        }\n");
    }
    if (uses_try) {
        try self.w("        if (self.state != {d} and self.state != 0 and self.__handler != {d}) {{\n", .{ done, NONE });
        try self.ws("            self.__eval = __zy_exc_val();\n");
        try self.ws("            self.state = self.__handler;\n");
        try self.w("            return {s};\n", .{if (raises) "self.send(null)" else "self.__step()"});
        try self.ws("        }\n");
    }
    try self.w("        self.state = {d};\n", .{done});
    try self.ws("        return error.ZyRaise;\n");
    try self.ws("    }\n");
    try self.ws("};\n");
    try self.w("const {s} = struct {{\n", .{struct_name});
    try self.w("    p: *{s}_S,\n", .{struct_name});
    try self.ws("    pub const __zy_gen_handle = true;\n");
    // (`type(g)` of one held as a value of any type: Python's generator, or
    // `zip`/`map`/`filter`/`enumerate`/`reversed` when backing those builtins.)
    const gtype = if (inst.ret.class_name.len > 0) inst.ret.class_name else "generator";
    try self.w("    pub const __zy_typename = \"<class '{s}'>\";\n", .{gtype});
    try self.w("    pub fn next(self: *const @This()) {s} {{\n        self.p.__running = true;\n        defer self.p.__running = false;\n        return self.p.next();\n    }}\n", .{ret_tn});
    try self.w("    pub fn send(self: *const @This(), __v: ?{s}) {s} {{\n        self.p.__running = true;\n        defer self.p.__running = false;\n        return self.p.send(__v);\n    }}\n", .{ sent_tn, ret_tn });
    // `gi_running` (0) / `gi_suspended` (1): started, not finished, not
    // running now.
    try self.w("    pub fn __zy_gi(self: *const @This(), k: u8) bool {{\n        return if (k == 0) self.p.__running else !self.p.__running and self.p.state != 0 and self.p.state != {d};\n    }}\n", .{done});
    try self.w("    pub fn __zy_gi_frame(self: *const @This()) ZyAny {{\n        if (self.p.state == {d}) return ZyAny.fromNone();\n        const fp = __zy_pool_create(__ZyFrameObj);\n        fp.* = .{{ .f_lineno = ZyInt.fromI64(self.p.__lineno), .f_lasti = ZyInt.fromI64(if (self.p.state == 0) -1 else @intCast(self.p.state)) }};\n        return .{{ .obj = __ZyObj.of(fp) }};\n    }}\n", .{done});
    try self.ws("    pub fn close(self: *const @This()) void {\n        self.p.close();\n    }\n");
    try self.w("    pub fn throw(self: *const @This()) __zy_RErr!?{s} {{\n        return self.p.throw();\n    }}\n", .{elem_tn});
    try self.ws("};\n\n");

    // Init function: constructs the generator with arguments bound to fields.
    const init_name = if (std.mem.eql(u8, inst.mangled_name, "main")) "mainImpl" else inst.mangled_name;
    try self.w("fn {s}(", .{init_name});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(", ");
        const tn = try self.paramTypeName(p.ty);
        try self.w("{s}: {s}", .{ try self.sanitizeIdent(p.name), tn });
    }
    try self.w(") {s} {{\n", .{struct_name});
    try self.w("    const __g = __zy_gen_alloc({s}_S);\n", .{struct_name});
    try self.w("    __g.* = {s}_S{{", .{struct_name});
    for (inst.params, 0..) |p, i| {
        if (i > 0) try self.ws(",");
        try self.w(" .{s} = {s}", .{ try self.fieldIdent(p.name), try self.sanitizeIdent(p.name) });
    }
    try self.ws(" };\n");
    try self.w("    return .{{ .p = __g }};\n", .{});
    try self.ws("}\n");
}

/// Allocate a fresh state with an empty buffer; returns its id.
/// No handler / no closer.
const NONE: u32 = std.math.maxInt(u32);
/// Whether the generator being emitted has a `try` around a `yield`; then
/// every state records which state handles an exception raised in it
/// (`__handler`) and which runs the `finally` blocks if the generator is
/// closed there (`__closer`).
var g_uses_try: bool = false;
var g_handler: u32 = NONE;
var g_closer: u32 = NONE;
/// The generator yields values of several types (its element is dynamic).
/// The `yield from`s of the generator being emitted: where it waits on
/// each (`ys`), where it goes on after it (`after`), the field holding the
/// sub-iterator, and how a value it gives becomes one of this generator's
/// (`__yfv`): what `throw()` and `close()` pass to the one it waits on.
const YFrom = struct { ys: u32, after: u32, field: []const u8, yv: []const u8 };
var g_yfroms: std.ArrayList(YFrom) = .empty;
var g_elem_dyn: bool = false;
/// Sus `yield` no llevan valor (el elemento es None).
var g_elem_none: bool = false;
/// El valor de un `yield` sin valor: None del tipo del elemento (un `null`
/// suelto sería el fin del generador).
fn bareYieldValue(self: *Codegen) CodegenError![]const u8 {
    if (g_elem_none) return "{}";
    if (g_elem_dyn) return "ZyAny.fromNone()";
    if (g_elem_opt) |tn| return try std.fmt.allocPrint(self.arena, "@as({s}, null)", .{tn});
    return "undefined";
}
var g_elem_opt: ?[]const u8 = null;
/// The element's type name: what a `yield v` gives, converted to it (a
/// tuple literal `("ERROR", v)` into `tuple[dynamic, ...]`).
var g_elem_tn: ?[]const u8 = null;
fn yieldedValue(self: *Codegen, val_s: []const u8) CodegenError![]const u8 {
    if (g_elem_dyn) return std.fmt.allocPrint(self.arena, "ZyAny.from({s})", .{val_s});
    // Items that are None (`yield f()` with `f` returning nothing): the
    // value is made, and the item is the bare yield's.
    if (g_elem_none) return std.fmt.allocPrint(self.arena, "__zy_none_item({s})", .{val_s});
    if (g_elem_tn) |tn| return std.fmt.allocPrint(self.arena, "__zy_conv_as({s}, {s})", .{ tn, val_s });
    return val_s;
}
/// What the generator being emitted returns (`return v`), if anything: kept
/// in its `__ret` field for a `r = yield from gen()` in the caller.
var g_ret_ty: ?*Type = null;

pub fn newState(self: *Codegen) CodegenError!u32 {
    const id = self.gen_state_counter;
    self.gen_state_counter += 1;
    try self.gen_states.?.append(self.arena, .{ .id = id, .out = std.ArrayList(u8).empty });
    if (g_uses_try) {
        const buf = stateBuf(self, id);
        try appendStmt(self, buf, 4, try std.fmt.allocPrint(self.arena, "self.__handler = {d};\n", .{g_handler}));
        try appendStmt(self, buf, 4, try std.fmt.allocPrint(self.arena, "self.__closer = {d};\n", .{g_closer}));
    }
    return id;
}

/// Whether a `try` in `body` (at any depth) has a `yield` inside.
fn hasTryYield(self: *Codegen, body: []*Node) bool {
    return hasTryYieldIn(self, body, false);
}

/// `in_loop`: inside a loop the state machine runs (one with a `yield`),
/// where a `try` that jumps out with `break`/`continue` is split too.
fn hasTryYieldIn(self: *Codegen, body: []*Node, in_loop: bool) bool {
    for (body) |n| switch (n.kind) {
        .try_stmt => {
            const t = n.data.try_stmt;
            if (in_loop and stmtJumps(n)) return true;
            if (blockHasYield(self, t.body)) return true;
            for (t.handlers) |h| if (blockHasYield(self, h.body)) return true;
            if (t.orelse_body) |ob| if (blockHasYield(self, ob)) return true;
            if (t.finally_body) |fb| if (blockHasYield(self, fb)) return true;
        },
        .for_stmt => if (hasTryYieldIn(self, n.data.for_stmt.body, blockHasYield(self, n.data.for_stmt.body))) return true,
        .while_stmt => if (hasTryYieldIn(self, n.data.while_stmt.body, blockHasYield(self, n.data.while_stmt.body))) return true,
        .if_stmt => {
            if (hasTryYieldIn(self, n.data.if_stmt.then_body, in_loop)) return true;
            if (n.data.if_stmt.else_body) |eb| if (hasTryYieldIn(self, eb, in_loop)) return true;
        },
        else => {},
    };
    return false;
}

pub fn stateBuf(self: *Codegen, id: u32) *std.ArrayList(u8) {
    for (self.gen_states.?.items) |*st| {
        if (st.id == id) return &st.out;
    }
    unreachable;
}

/// Field type name for a generator struct field. Boxed ints become ZyInt,
/// other types use their normal Zig type; defaults to ZyInt when unknown.
pub fn genFieldTypeName(self: *Codegen, ty: *Type) ![]const u8 {
    return switch (ty.kind) {
        .int => if (ty.int.boxed) "ZyInt" else types.zigTypeName(self.arena, ty),
        .float => "f64",
        .bool => "bool",
        .string => "[]const u8",
        .unknown => "ZyInt",
        // List fields hold immutable slices so passed array literals coerce.
        .list => try self.paramTypeName(ty),
        else => types.zigTypeName(self.arena, ty),
    };
}

/// Collect names that must become struct fields: assignment targets and
/// loop variables anywhere in the generator body (including nested blocks).
/// The members of a generator's struct besides its fields (see the struct
/// emitted by `emitGenerator`).
const gen_members = [_][]const u8{ "next", "send", "sendInner", "close", "throw", "state", "__step", "__sent", "__ret", "__handler", "__closer", "__eval" };

fn renameMemberClashes(self: *Codegen, body: []*Node) void {
    // The clashing names the body binds (a builtin `next(it)` it only
    // calls stays the builtin).
    var bound = std.StringHashMap(void).init(self.arena);
    const B = struct {
        set: *std.StringHashMap(void),
        fn add(b: *@This(), name: []const u8) void {
            for (gen_members) |m| if (std.mem.eql(u8, name, m)) b.set.put(name, {}) catch {};
        }
        fn visit(b: *@This(), n: *Node) void {
            switch (n.kind) {
                .assign => b.add(n.data.assign.target),
                .aug_assign => b.add(n.data.aug_assign.target),
                .for_stmt => {
                    var it = std.mem.splitScalar(u8, n.data.for_stmt.var_name, ',');
                    while (it.next()) |v| b.add(std.mem.trim(u8, v, " "));
                },
                .tuple_unpack => for (n.data.tuple_unpack.targets) |t| b.add(t),
                .walrus_expr => b.add(n.data.walrus_expr.name),
                else => {},
            }
            ast.forEachChild(n, b, visit);
        }
    };
    var b = B{ .set = &bound };
    for (body) |st| b.visit(st);
    if (bound.count() == 0) return;
    const R = struct {
        a: std.mem.Allocator,
        bound: *std.StringHashMap(void),
        fn newName(r: *@This(), name: []const u8) ?[]const u8 {
            if (!r.bound.contains(name)) return null;
            return std.fmt.allocPrint(r.a, "{s}__zyv", .{name}) catch null;
        }
        fn visit(r: *@This(), n: *Node) void {
            switch (n.kind) {
                .identifier => if (r.newName(n.data.identifier.name)) |nn| {
                    n.data.identifier.name = nn;
                },
                .assign => if (r.newName(n.data.assign.target)) |nn| {
                    n.data.assign.target = nn;
                },
                .aug_assign => if (r.newName(n.data.aug_assign.target)) |nn| {
                    n.data.aug_assign.target = nn;
                },
                .for_stmt => if (r.newName(n.data.for_stmt.var_name)) |nn| {
                    n.data.for_stmt.var_name = nn;
                },
                .tuple_unpack => for (n.data.tuple_unpack.targets) |*t| {
                    if (r.newName(t.*)) |nn| t.* = nn;
                },
                .walrus_expr => if (r.newName(n.data.walrus_expr.name)) |nn| {
                    n.data.walrus_expr.name = nn;
                },
                else => {},
            }
            ast.forEachChild(n, r, visit);
        }
    };
    var r = R{ .a = self.arena, .bound = &bound };
    for (body) |st| r.visit(st);
}

/// A parameter bound again, at the top of the body, to a value of another
/// type (`fs = set(fs)` in `as_completed`): from there on it is another
/// variable (`fs__zyr0`, a field of its own type), as a function's rebinding
/// declares another (`Codegen.freshName`); the parameter keeps its type.
fn versionParamRebinds(self: *Codegen, inst: mono.Instance) void {
    var k: usize = 0;
    for (inst.body, 0..) |st, i| {
        if (st.kind != .assign or st.data.assign.target_node != null) continue;
        const t = st.data.assign.target;
        const p = for (inst.params) |pp| {
            if (std.mem.eql(u8, pp.name, t)) break pp;
        } else continue;
        const vt = self.typeOf(st.data.assign.value) orelse continue;
        if (vt.kind == .unknown or vt.kind == .dynamic or vt.eql(p.ty)) continue;
        const nn = std.fmt.allocPrint(self.arena, "{s}__zyr{d}", .{ t, k }) catch return;
        k += 1;
        st.data.assign.target = nn;
        const R = struct {
            old: []const u8,
            new: []const u8,
            fn visit(r: *@This(), n: *Node) void {
                switch (n.kind) {
                    .identifier => if (std.mem.eql(u8, n.data.identifier.name, r.old)) {
                        n.data.identifier.name = r.new;
                    },
                    .assign => if (std.mem.eql(u8, n.data.assign.target, r.old)) {
                        n.data.assign.target = r.new;
                    },
                    .aug_assign => if (std.mem.eql(u8, n.data.aug_assign.target, r.old)) {
                        n.data.aug_assign.target = r.new;
                    },
                    .for_stmt => if (std.mem.eql(u8, n.data.for_stmt.var_name, r.old)) {
                        n.data.for_stmt.var_name = r.new;
                    },
                    .tuple_unpack => for (n.data.tuple_unpack.targets) |*tt| {
                        if (std.mem.eql(u8, tt.*, r.old)) tt.* = r.new;
                    },
                    .walrus_expr => if (std.mem.eql(u8, n.data.walrus_expr.name, r.old)) {
                        n.data.walrus_expr.name = r.new;
                    },
                    else => {},
                }
                ast.forEachChild(n, r, visit);
            }
        };
        var r = R{ .old = t, .new = nn };
        for (inst.body[i + 1 ..]) |rest| r.visit(rest);
    }
}

/// A variable of the generator (a field of its state): one per name, of the
/// type of all its bindings (one dynamic value if they differ).
fn addGenField(
    self: *Codegen,
    fields: *std.StringHashMap(void),
    order: *std.ArrayList([]const u8),
    types_map: *std.StringHashMap(*Type),
    name: []const u8,
    t: ?*Type,
) CodegenError!void {
    const ty = t orelse try self.store.mkUnknown();
    if (fields.contains(name)) {
        const prev = types_map.get(name) orelse return types_map.put(name, ty);
        if (prev.kind == .unknown) return types_map.put(name, ty);
        if (ty.kind != .unknown and !prev.eql(ty)) try types_map.put(name, try self.store.mkDynamic());
        return;
    }
    try fields.put(name, {});
    try order.append(self.arena, name);
    try types_map.put(name, ty);
}

fn collectGenFields(
    self: *Codegen,
    body: []*Node,
    fields: *std.StringHashMap(void),
    order: *std.ArrayList([]const u8),
    types_map: *std.StringHashMap(*Type),
) CodegenError!void {
    for (body) |node| {
        switch (node.kind) {
            .assign => {
                const a = node.data.assign;
                if (a.value.kind == .yield_expr and a.value.data.yield_expr.is_from) {
                    if (a.value.data.yield_expr.value) |sub| {
                        const fname = try std.fmt.allocPrint(self.arena, "__yfrom_{d}", .{self.yfrom_counter});
                        self.yfrom_counter += 1;
                        if (!fields.contains(fname)) {
                            try fields.put(fname, {});
                            try order.append(self.arena, fname);
                            try types_map.put(fname, self.typeOf(sub) orelse try self.store.mkUnknown());
                        }
                    }
                }
                if (a.target.len > 0) {
                    // The variable's type over the whole generator, as the
                    // monomorphizer declares it (not its first value's).
                    try addGenField(self, fields, order, types_map, a.target, self.m.declTypeOf(node, a.target) orelse self.typeOf(a.value));
                }
            },
            .aug_assign => {
                const a = node.data.aug_assign;
                if (a.target.len > 0 and !fields.contains(a.target)) {
                    try fields.put(a.target, {});
                    try order.append(self.arena, a.target);
                    try types_map.put(a.target, self.typeOf(a.value) orelse try self.store.mkUnknown());
                }
            },
            .for_stmt => {
                const s = node.data.for_stmt;
                if (!fields.contains(s.var_name)) {
                    try fields.put(s.var_name, {});
                    try order.append(self.arena, s.var_name);
                    try types_map.put(s.var_name, try loopVarType(self, s));
                }
                // A hidden native counter field for range-based loops.
                const ctr = try std.fmt.allocPrint(self.arena, "__i_{s}", .{s.var_name});
                if (!fields.contains(ctr)) {
                    try fields.put(ctr, {});
                    try order.append(self.arena, ctr);
                    try types_map.put(ctr, try self.store.mkNativeInt(64, true));
                }
                const stop = try std.fmt.allocPrint(self.arena, "__stop_{s}", .{s.var_name});
                if (!fields.contains(stop)) {
                    try fields.put(stop, {});
                    try order.append(self.arena, stop);
                    try types_map.put(stop, try self.store.mkNativeInt(64, true));
                }
                const step = try std.fmt.allocPrint(self.arena, "__step_{s}", .{s.var_name});
                if (!fields.contains(step)) {
                    try fields.put(step, {});
                    try order.append(self.arena, step);
                    try types_map.put(step, try self.store.mkNativeInt(64, true));
                }
                // Non-range iterables (list/generator) must persist the
                // iterated sequence across suspensions, held in a field.
                const it_ty = self.typeOf(s.iter);
                const is_range_loop = s.iter.kind == .call and s.iter.data.call.callee.kind == .identifier and
                    std.mem.eql(u8, s.iter.data.call.callee.data.identifier.name, "range");
                if (!is_range_loop and it_ty != null) {
                    const seq = try std.fmt.allocPrint(self.arena, "__seq_{s}", .{s.var_name});
                    if (!fields.contains(seq)) {
                        try fields.put(seq, {});
                        try order.append(self.arena, seq);
                        // El tipo anotado en el nodo del iterable puede tener el
                        // elemento sin cerrar (un parámetro, típicamente),
                        // mientras que el de la variable del bucle sí lo tiene:
                        // son el mismo elemento, así que se reconstruye desde
                        // ahí. Sin esto, `def f(xs): for x in xs: yield ...`
                        // —la forma canónica de un generador— no compilaba.
                        var seq_ty = it_ty.?;
                        // Salvo un generador, que se consume con `next()`, el
                        // campo guarda un **slice** del elemento: es lo que
                        // devuelve `__zy_as_slice` para lista, rango, conjunto
                        // o string.
                        // (A dynamic value: gone through by `__ZyAnyIter`.)
                        // (An iterator object of the program, stepped through
                        // its `__next__`: as a dynamic value.)
                        if (iterObjLazy(self, seq_ty)) seq_ty = try self.store.mkDynamic();
                        if (seq_ty.kind != .generator and seq_ty.kind != .dynamic) {
                            const ev = types_map.get(s.var_name) orelse try loopVarType(self, s);
                            seq_ty = try self.store.mkList(ev);
                        }
                        try types_map.put(seq, seq_ty);
                    }
                }
                try collectGenFields(self, s.body, fields, order, types_map);
            },
            .while_stmt => try collectGenFields(self, node.data.while_stmt.body, fields, order, types_map),
            // `a, b = ...`: cada destino es un campo (vive entre `yield`s).
            .tuple_unpack => {
                const tu = node.data.tuple_unpack;
                const vt = self.typeOf(tu.value);
                for (tu.targets, 0..) |tgt, i| {
                    if (std.mem.eql(u8, tgt, "_")) continue;
                    var et: ?*Type = self.m.declTypeOf(node, tgt);
                    if (et == null) if (vt) |t| {
                        // (A tuple's item, a sequence's items; out of a
                        // value of any type, values of any type.)
                        if (t.kind == .tuple and i < t.tuple_elems.len) {
                            et = t.tuple_elems[i];
                        } else if (t.kind == .dynamic) {
                            et = try self.store.mkDynamic();
                        } else if (t.elem) |e| et = e;
                    };
                    try addGenField(self, fields, order, types_map, tgt, et);
                }
            },
            .try_stmt => {
                const t = node.data.try_stmt;
                try collectGenFields(self, t.body, fields, order, types_map);
                for (t.handlers) |h| {
                    if (h.name) |hn| if (!fields.contains(hn)) {
                        try fields.put(hn, {});
                        try order.append(self.arena, hn);
                        try types_map.put(hn, try self.store.mkInstance("__ZyExcVal"));
                    };
                    try collectGenFields(self, h.body, fields, order, types_map);
                }
                if (t.orelse_body) |ob| try collectGenFields(self, ob, fields, order, types_map);
                if (t.finally_body) |fb| try collectGenFields(self, fb, fields, order, types_map);
            },
            .with_stmt => try collectGenFields(self, node.data.with_stmt.body, fields, order, types_map),
            // `def f(...)`: `f` is a variable of the generator too (its
            // closure, used after a `yield`).
            .function_def => {
                const name = node.data.function_def.name;
                try addGenField(self, fields, order, types_map, name, self.m.declTypeOf(node, name) orelse self.typeOf(node));
            },
            .if_stmt => {
                // A condition the types decide: only the branch that runs,
                // as `emitGenIfSplit` compiles it (the other one's `yield
                // from` has no sub-generator, and its fields no number).
                var dscope = Scope.init(self.arena);
                if (@import("stmt.zig").decideNone(self, node.data.if_stmt.cond, &dscope)) |live| {
                    if (live) {
                        try collectGenFields(self, node.data.if_stmt.then_body, fields, order, types_map);
                    } else if (node.data.if_stmt.else_body) |eb| try collectGenFields(self, eb, fields, order, types_map);
                    continue;
                }
                try collectGenFields(self, node.data.if_stmt.then_body, fields, order, types_map);
                if (node.data.if_stmt.else_body) |eb| {
                    try collectGenFields(self, eb, fields, order, types_map);
                }
            },
            // `yield from sub` — register a field to hold the sub-iterator.
            .expr_stmt => {
                const e = node.data.expr_stmt.expr;
                if (e.kind == .yield_expr and e.data.yield_expr.is_from) {
                    if (e.data.yield_expr.value) |sub| {
                        const sub_ty = self.typeOf(sub) orelse try self.store.mkUnknown();
                        const fname = try std.fmt.allocPrint(self.arena, "__yfrom_{d}", .{self.yfrom_counter});
                        self.yfrom_counter += 1;
                        if (!fields.contains(fname)) {
                            try fields.put(fname, {});
                            try order.append(self.arena, fname);
                            try types_map.put(fname, sub_ty);
                        }
                    }
                }
            },
            else => {},
        }
    }
}

/// `(x := v)` anywhere in the generator's expressions (a chained unpack
/// `a, b = t = v` is one too): `x` is a variable of the generator, alive
/// across its `yield`s like any other.
fn collectWalrusFields(
    self: *Codegen,
    body: []*Node,
    fields: *std.StringHashMap(void),
    order: *std.ArrayList([]const u8),
    types_map: *std.StringHashMap(*Type),
) CodegenError!void {
    const W = struct {
        cg: *Codegen,
        fields: *std.StringHashMap(void),
        order: *std.ArrayList([]const u8),
        types_map: *std.StringHashMap(*Type),
        err: ?CodegenError = null,
        fn visit(w: *@This(), n: *Node) void {
            switch (n.kind) {
                // Their own variables.
                .function_def, .class_def, .lambda_expr => return,
                .walrus_expr => w.add(n) catch |e| {
                    w.err = e;
                },
                else => {},
            }
            ast.forEachChild(n, w, visit);
        }
        fn add(w: *@This(), n: *Node) CodegenError!void {
            const name = n.data.walrus_expr.name;
            if (w.fields.contains(name)) return;
            try w.fields.put(name, {});
            try w.order.append(w.cg.arena, name);
            try w.types_map.put(name, w.cg.m.declTypeOf(n, name) orelse w.cg.typeOf(n.data.walrus_expr.value) orelse try w.cg.store.mkUnknown());
        }
    };
    var w = W{ .cg = self, .fields = fields, .order = order, .types_map = types_map };
    for (body) |st| w.visit(st);
    if (w.err) |e| return e;
}

pub fn loopVarType(self: *Codegen, s: ast.For) !*Type {
    const it = self.typeOf(s.iter);
    if (it) |t| {
        switch (t.kind) {
            .list, .generator, .set => if (t.elem) |e| return e,
            // Un texto da textos de un carácter; un dict, sus claves.
            .string => return self.store.mkString(),
            .dict => if (t.key) |k| return k,
            .tuple => if (t.tuple_elems.len > 0) return t.tuple_elems[0],
            // A text file gives its lines.
            .instance => {
                if (std.mem.eql(u8, t.class_name, "__ZyFile")) return self.store.mkString();
                // An object of the program: what its iterator's `__next__`
                // gives (mono typed the loop the same way).
                if (self.m.classes.contains(t.class_name)) {
                    var iter_cls = t.class_name;
                    for (self.m.methods.items) |mi| if (std.mem.eql(u8, mi.class_name, t.class_name) and std.mem.eql(u8, mi.method_name, "__iter__")) {
                        if (mi.ret.kind == .instance) iter_cls = mi.ret.class_name;
                        break;
                    };
                    for (self.m.methods.items) |mi| if (std.mem.eql(u8, mi.class_name, iter_cls) and std.mem.eql(u8, mi.method_name, "__next__")) return mi.ret;
                }
            },
            // Over a dynamic value: dynamic items.
            .dynamic => return self.store.mkDynamic(),
            else => {},
        }
    }
    // range(...), bytes: boxed ints.
    return self.store.mkInt(64, true);
}

/// True if a statement (recursively) contains a `yield`.
pub fn stmtHasYield(self: *Codegen, node: *Node) bool {
    return switch (node.kind) {
        .expr_stmt => exprHasYield(self, node.data.expr_stmt.expr),
        .assign => exprHasYield(self, node.data.assign.value),
        .aug_assign => exprHasYield(self, node.data.aug_assign.value),
        .return_stmt => if (node.data.return_stmt.value) |v| exprHasYield(self, v) else false,
        .for_stmt => blockHasYield(self, node.data.for_stmt.body),
        .while_stmt => blockHasYield(self, node.data.while_stmt.body),
        .if_stmt => blockHasYield(self, node.data.if_stmt.then_body) or
            (if (node.data.if_stmt.else_body) |eb| blockHasYield(self, eb) else false),
        .try_stmt => blk: {
            const t = node.data.try_stmt;
            // A `break`/`continue` of the state machine's loop inside it: it
            // is a jump between states, not a Zig `break`.
            if ((self.gen_break_state != null or self.gen_continue_state != null) and stmtJumps(node)) break :blk true;
            if (blockHasYield(self, t.body)) break :blk true;
            for (t.handlers) |h| if (blockHasYield(self, h.body)) break :blk true;
            if (t.orelse_body) |ob| if (blockHasYield(self, ob)) break :blk true;
            if (t.finally_body) |fb| if (blockHasYield(self, fb)) break :blk true;
            break :blk false;
        },
        else => false,
    };
}

/// A `break` or `continue` that leaves `node` for an enclosing loop (not one
/// inside a loop of its own).
fn stmtJumps(node: *Node) bool {
    const J = struct {
        found: bool = false,
        fn go(j: *@This(), n: *Node) void {
            if (j.found) return;
            switch (n.kind) {
                .break_stmt, .continue_stmt => {
                    j.found = true;
                    return;
                },
                .for_stmt, .while_stmt, .function_def, .class_def, .lambda_expr => return,
                else => {},
            }
            ast.forEachChild(n, j, @This().go);
        }
    };
    var j = J{};
    ast.forEachChild(node, &j, J.go);
    return j.found;
}

pub fn blockHasYield(self: *Codegen, body: []*Node) bool {
    for (body) |n| {
        if (stmtHasYield(self, n)) return true;
    }
    return false;
}

pub fn exprHasYield(self: *Codegen, node: *Node) bool {
    return switch (node.kind) {
        .yield_expr => true,
        .if_expr => exprHasYield(self, node.data.if_expr.then_val) or
            exprHasYield(self, node.data.if_expr.else_val) or
            exprHasYield(self, node.data.if_expr.cond),
        .binary_op => exprHasYield(self, node.data.binary_op.left) or exprHasYield(self, node.data.binary_op.right),
        .unary_op => exprHasYield(self, node.data.unary_op.operand),
        .call => blk: {
            for (node.data.call.args) |a| {
                if (exprHasYield(self, a)) break :blk true;
            }
            break :blk false;
        },
        else => false,
    };
}

/// Emit one state of the generator state machine. Emits the linear run of
/// statements in `body` starting at state `state_id`; when a `yield` or a
/// yielding control-flow construct is reached, splits into fresh states.
/// When the body completes without suspending, control flows to `exit`.
/// Compile `body` into state `into`, redirecting output to that state's
/// buffer. On fall-through, transitions to `exit`. Splits at yields and at
/// yielding control flow by allocating fresh states and recursing. After a
/// split, the remainder of the current block continues in a new state, so
/// this function returns once a split is emitted.
pub fn compileGenInto(self: *Codegen, into: u32, body: []*Node, exit: u32) CodegenError!void {
    // Redirect emission to the target state's buffer at base indent (4).
    const saved_out = self.out;
    const saved_indent = self.indent;
    self.out = stateBuf(self, into).*;
    self.indent = 4;
    // Persist buffer growth back into the state after each top-level op by
    // writing through a helper that re-reads/writes self.out.

    var i: usize = 0;
    var split = false;
    var terminated = false;
    while (i < body.len) : (i += 1) {
        const node = body[i];
        if (!stmtHasYield(self, node)) {
            try emitGenSimpleStmt(self, node);
            // A `return` inside a generator emits `return null` and ends the
            // block; nothing after it (including fall-through) is reachable.
            if (node.kind == .return_stmt) {
                terminated = true;
                break;
            }
            continue;
        }
        const cont = body[i + 1 ..];
        // Save current buffer back before recursing (recursion edits other
        // states and may reallocate self.out for sibling states).
        stateBuf(self, into).* = self.out;
        try emitGenSplit(self, into, node, cont, exit);
        self.out = saved_out;
        self.indent = saved_indent;
        split = true;
        break;
    }
    if (!split and !terminated) {
        // Fell off the end: jump to exit.
        try wIntoCur(self, "self.state = ", .{});
        try wIntoCur(self, "{d};\n", .{exit});
        try wIntoCur(self, "continue :sm {d};\n", .{exit});
        stateBuf(self, into).* = self.out;
        self.out = saved_out;
        self.indent = saved_indent;
    } else if (terminated) {
        stateBuf(self, into).* = self.out;
        self.out = saved_out;
        self.indent = saved_indent;
    }
}

/// Write into the currently-redirected state buffer (self.out) at indent.
pub fn wIntoCur(self: *Codegen, comptime fmt: []const u8, args: anytype) CodegenError!void {
    // Statements use the standard indent helpers, which target self.out.
    // We control indentation manually to keep nested blocks readable.
    try self.writeIndent();
    try self.w(fmt, args);
}

/// Handle a suspending statement at the head of a block, plus its
/// continuation `cont`. The current state buffer (`cur`) is the one being
/// written; transitions to fresh states are emitted, and continuation code
/// is compiled into new states.
pub fn emitGenSplit(self: *Codegen, cur: u32, node: *Node, cont: []*Node, exit: u32) CodegenError!void {
    switch (node.kind) {
        .expr_stmt => {
            const e = node.data.expr_stmt.expr;
            if (e.kind == .yield_expr) {
                // `yield from sub` — delegate to a sub-iterable.
                if (e.data.yield_expr.is_from) {
                    try emitGenYieldFrom(self, cur, e, cont, exit);
                    return;
                }
                const resume_state = try newState(self);
                // Emit the yield/return into `cur`.
                var buf = stateBuf(self, cur).*;
                try appendIndent(self, &buf, 4);
                try buf.appendSlice(self.arena, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{resume_state}));
                try appendIndent(self, &buf, 4);
                try buf.appendSlice(self.arena, "return ");
                const val_s = if (e.data.yield_expr.value) |v|
                    try yieldedValue(self, try renderExpr(self, v))
                else
                    try bareYieldValue(self);
                try buf.appendSlice(self.arena, val_s);
                try buf.appendSlice(self.arena, ";\n");
                stateBuf(self, cur).* = buf;
                // Continuation runs in the resume state.
                try compileGenInto(self, resume_state, cont, exit);
                return;
            }
            // A yield embedded elsewhere: treat the statement as simple then
            // continue (covers `f(yield)`-style rare cases conservatively).
            try compileGenInto(self, cur, cont, exit);
        },
        .break_stmt => {
            if (self.gen_break_state) |bs| {
                var buf = stateBuf(self, cur).*;
                try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{bs}));
                try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{bs}));
                stateBuf(self, cur).* = buf;
            }
            // cont is unreachable after break; don't compile it.
        },
        .continue_stmt => {
            if (self.gen_continue_state) |cs| {
                var buf = stateBuf(self, cur).*;
                try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{cs}));
                try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{cs}));
                stateBuf(self, cur).* = buf;
            }
            // cont is unreachable after continue; don't compile it.
        },
        .for_stmt => try emitGenForSplit(self, cur, node, cont, exit),
        .while_stmt => try emitGenWhileSplit(self, cur, node, cont, exit),
        .if_stmt => try emitGenIfSplit(self, cur, node, cont, exit),
        .try_stmt => try emitGenTrySplit(self, cur, node, cont, exit),
        // `x = yield v` — yield the value, then on resume assign the sent value
        // (always undefined/None since .send() is not yet implemented).
        .assign => {
            const a = node.data.assign;
            if (a.value.kind == .yield_expr and !a.value.data.yield_expr.is_from) {
                const resume_state = try newState(self);
                var buf = stateBuf(self, cur).*;
                try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{resume_state}));
                try appendStmt(self, &buf, 4, "return ");
                const val_s = if (a.value.data.yield_expr.value) |v|
                    try yieldedValue(self, try renderExpr(self, v))
                else
                    try bareYieldValue(self);
                try buf.appendSlice(self.arena, val_s);
                try buf.appendSlice(self.arena, ";\n");
                stateBuf(self, cur).* = buf;
                // Resume state: bind the sent value (from `.send(v)`) to the
                // target. With plain `next()` the sent value is null, mirroring
                // Python where `x = yield` yields None into `x`.
                const resume_buf = stateBuf(self, resume_state);
                if (a.target.len > 0) {
                    // (What may be None, `next()`'s: as it comes.)
                    // (A dynamic value holds None as one: `next()` gives it.)
                    const opt = if (self.typeOf(a.value)) |yt| yt.kind == .optional or yt.kind == .dynamic else false;
                    const none_v = if (g_elem_none) "ZyAny.fromNone()" else "undefined";
                    if (opt)
                        try appendStmt(self, resume_buf, 4, try std.fmt.allocPrint(self.arena, "self.{s} = __zy_conv_as(@TypeOf(self.{s}), self.__sent);\n", .{ try self.fieldIdent(a.target), try self.fieldIdent(a.target) }))
                    else
                        try appendStmt(self, resume_buf, 4, try std.fmt.allocPrint(self.arena, "self.{s} = self.__sent orelse {s};\n", .{ try self.fieldIdent(a.target), none_v }));
                }
                try compileGenInto(self, resume_state, cont, exit);
                return;
            }
            if (a.value.kind == .yield_expr and a.target.len > 0) {
                try emitGenYieldFromInto(self, cur, a.value, cont, exit, a.target);
                return;
            }
            try compileGenInto(self, cur, cont, exit);
        },
        else => try compileGenInto(self, cur, cont, exit),
    }
}

/// Lower `yield from sub` inside a generator state machine.
/// Allocates a field `__yfrom_N` to hold the sub-iterator across suspensions.
/// States: cur -> header (call .next(); if Some yield it back to header, else go to after)
/// -> after -> compile cont.
pub fn emitGenYieldFrom(self: *Codegen, cur: u32, yield_node: *Node, cont: []*Node, exit: u32) CodegenError!void {
    return emitGenYieldFromInto(self, cur, yield_node, cont, exit, null);
}

/// `yield from sub`, and with `target` the `target = yield from sub` form:
/// once the sub-iterator ends, the target gets what it returned (None for
/// anything that is not a generator returning a value).
fn emitGenYieldFromInto(self: *Codegen, cur: u32, yield_node: *Node, cont: []*Node, exit: u32, target: ?[]const u8) CodegenError!void {
    const sub = yield_node.data.yield_expr.value orelse return;
    // The field name was pre-registered by collectGenFields using yfrom_counter.
    // We use the same counter value here (it was already incremented during collect).
    // Since collectGenFields runs before emitGenerator builds states, we track
    // a separate emit-time counter reset to 0 at generator start.
    const field_name = try std.fmt.allocPrint(self.arena, "__yfrom_{d}", .{self.yfrom_counter});
    self.yfrom_counter += 1;
    const header = try newState(self);
    const yield_state = try newState(self);
    const after = try newState(self);

    // cur: init sub-iterator, jump to header.
    {
        var buf = stateBuf(self, cur).*;
        const sub_s = try renderExpr(self, sub);
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.{s} = __zy_yfrom_init(@TypeOf(self.{s}), {s});\n", .{ try self.fieldIdent(field_name), try self.fieldIdent(field_name), sub_s }));
        // (Its first step is `next(sub)`: what was sent to this generator
        // before was taken where it was resumed.)
        try appendStmt(self, &buf, 4, "self.__sent = null;\n");
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{header}));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{header}));
        stateBuf(self, cur).* = buf;
    }
    // header: call .next() on the sub-iterator; if Some yield it, else go to after.
    {
        var buf = stateBuf(self, header).*;
        // The sub-iterator may raise: passed on if this generator can, else
        // it ends the program (`__zy_eu`/`__zy_noerr` fit either kind).
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "if ({s}(__zy_yfrom_next(&self.{s}, self.__sent))) |__yfv| {{\n", .{ if (self.cur_can_raise) "try __zy_eu" else "__zy_noerr", try self.fieldIdent(field_name) }));
        try appendStmt(self, &buf, 5, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{yield_state}));
        // (In this generator's item type: what the sub-iterator gives may be
        // of another one, a dynamic value into a typed item.)
        const yv = if (g_elem_dyn) "ZyAny.from(__yfv)" else if (g_elem_tn) |tn| try std.fmt.allocPrint(self.arena, "__zy_conv_as({s}, __yfv)", .{tn}) else "__yfv";
        try appendStmt(self, &buf, 5, try std.fmt.allocPrint(self.arena, "return {s};\n", .{yv}));
        try g_yfroms.append(self.arena, .{ .ys = yield_state, .after = after, .field = try self.fieldIdent(field_name), .yv = yv });
        try appendStmt(self, &buf, 4, "} else {\n");
        try appendStmt(self, &buf, 5, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{after}));
        try appendStmt(self, &buf, 5, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{after}));
        try appendStmt(self, &buf, 4, "}\n");
        stateBuf(self, header).* = buf;
    }
    // yield_state: resume back to header (caller called .next() again).
    {
        var buf = stateBuf(self, yield_state).*;
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{header}));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{header}));
        stateBuf(self, yield_state).* = buf;
    }
    // after: bind the returned value, then compile continuation.
    if (target) |t| {
        const sub_ty = self.typeOf(sub);
        const has_ret = sub_ty != null and sub_ty.?.kind == .generator and sub_ty.?.ret != null;
        const fty: ?*Type = if (self.cur_gen_types) |ft| ft.get(t) else null;
        const val = if (has_ret)
            try std.fmt.allocPrint(self.arena, "self.{s}.p.__ret", .{try self.fieldIdent(field_name)})
        else if (fty != null and fty.?.kind == .dynamic) "ZyAny.fromNone()" else "undefined";
        try appendStmt(self, stateBuf(self, after), 4, try std.fmt.allocPrint(self.arena, "self.{s} = {s};\n", .{ try self.fieldIdent(t), val }));
    }
    try compileGenInto(self, after, cont, exit);
}

pub fn appendIndent(self: *Codegen, buf: *std.ArrayList(u8), n: usize) CodegenError!void {
    var k: usize = 0;
    while (k < n) : (k += 1) try buf.appendSlice(self.arena, "    ");
}

/// Append raw text at a given indent to a state buffer.
pub fn appendStmt(self: *Codegen, buf: *std.ArrayList(u8), indent: usize, text: []const u8) CodegenError!void {
    try appendIndent(self, buf, indent);
    try buf.appendSlice(self.arena, text);
}

/// Render an expression to a string (used when composing into buffers).
/// Uses a fresh empty scope: generator field reads resolve via cur_captures,
/// and calls/identifiers only need a valid (possibly empty) scope object.
/// Like `renderExpr`, for a condition: the truth of the value (`if xs:`).
pub fn renderTruthy(self: *Codegen, node: *Node) CodegenError![]const u8 {
    const tmp = self.out;
    self.out = std.ArrayList(u8).empty;
    const saved_indent = self.indent;
    self.indent = 0;
    var scope = Scope.init(self.arena);
    try self.emitTruthy(node, &scope);
    const s = try self.arena.dupe(u8, self.out.items);
    self.out = tmp;
    self.indent = saved_indent;
    return s;
}

pub fn renderExpr(self: *Codegen, node: *Node) CodegenError![]const u8 {
    const tmp = self.out;
    self.out = std.ArrayList(u8).empty;
    const saved_indent = self.indent;
    self.indent = 0;
    var scope = Scope.init(self.arena);
    try self.emitExpr(node, &scope);
    const s = try self.arena.dupe(u8, self.out.items);
    self.out = tmp;
    self.indent = saved_indent;
    return s;
}

/// `for x in range(...)` with a yield in its body.
pub fn emitGenForSplit(self: *Codegen, cur: u32, node: *Node, cont: []*Node, exit: u32) CodegenError!void {
    const s = node.data.for_stmt;
    const is_range = s.iter.kind == .call and s.iter.data.call.callee.kind == .identifier and
        std.mem.eql(u8, s.iter.data.call.callee.data.identifier.name, "range");
    const it_ty = self.typeOf(s.iter);
    if (!is_range) {
        // A list nothing typed was ever put in (`first([])`) is empty: the
        // loop never runs and its body has no types (as `for_loops.zig`).
        if (it_ty) |t| if (t.kind == .list and (t.elem == null or t.elem.?.kind == .unknown) and t.fixed_len == null and s.orelse_body == null)
            return compileGenInto(self, cur, cont, exit);
        if (it_ty) |t| {
            // (A dynamic value too: an iterator in it may never end.)
            if (t.kind == .generator or t.kind == .dynamic or iterObjLazy(self, t)) return emitGenForGen(self, cur, node, cont, exit);
        }
        // Cualquier otro iterable se recorre como una secuencia: `__zy_as_slice`
        // ya sabe de listas, rangos, conjuntos y strings. Antes, lo que no
        // fuera lista ni generador **se saltaba el bucle en silencio**, así que
        // un generador sobre un `range` pasado como argumento devolvía nada.
        return emitGenForList(self, cur, node, cont, exit);
    }
    const ra = s.iter.data.call.args;
    const header = try newState(self);
    const body_state = try newState(self);
    const latch = try newState(self);
    const after = try newState(self);

    // Save/restore break/continue targets.
    const saved_brk = self.gen_break_state;
    const saved_cont = self.gen_continue_state;
    self.gen_break_state = after;
    self.gen_continue_state = latch;
    defer {
        self.gen_break_state = saved_brk;
        self.gen_continue_state = saved_cont;
    }

    // Current state: init counter/stop, jump to header.
    {
        var buf = stateBuf(self, cur).*;
        const start_s = if (ra.len >= 2) try renderAsI64(self, ra[0]) else try self.arena.dupe(u8, "0");
        const stop_s = if (ra.len >= 2) try renderAsI64(self, ra[1]) else try renderAsI64(self, ra[0]);
        const step_s = if (ra.len >= 3) try renderAsI64(self, ra[2]) else try self.arena.dupe(u8, "1");
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.__i_{s} = {s};\n", .{ s.var_name, start_s }));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.__stop_{s} = {s};\n", .{ s.var_name, stop_s }));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.__step_{s} = {s};\n", .{ s.var_name, step_s }));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{header}));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{header}));
        stateBuf(self, cur).* = buf;
    }
    // Header: test counter, bind loop var, branch.
    {
        var buf = stateBuf(self, header).*;
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "if (if (self.__step_{s} > 0) self.__i_{s} >= self.__stop_{s} else self.__i_{s} <= self.__stop_{s}) {{\n", .{ s.var_name, s.var_name, s.var_name, s.var_name, s.var_name }));
        try appendStmt(self, &buf, 5, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{after}));
        try appendStmt(self, &buf, 5, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{after}));
        try appendStmt(self, &buf, 4, "}\n");
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.{s} = ZyInt.fromI64(self.__i_{s});\n", .{ try self.fieldIdent(s.var_name), s.var_name }));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{body_state}));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{body_state}));
        stateBuf(self, header).* = buf;
    }
    // Body compiles into body_state; on completion goes to latch.
    try compileGenInto(self, body_state, s.body, latch);
    // Latch: increment and loop back to header.
    {
        var buf = stateBuf(self, latch).*;
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.__i_{s} += self.__step_{s};\n", .{ s.var_name, s.var_name }));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{header}));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{header}));
        stateBuf(self, latch).* = buf;
    }
    // Continuation after the loop.
    // (After the loop, `break`/`continue` are the enclosing loop's.)
    self.gen_break_state = saved_brk;
    self.gen_continue_state = saved_cont;
    try compileGenInto(self, after, cont, exit);
}

pub fn emitGenForList(self: *Codegen, cur: u32, node: *Node, cont: []*Node, exit: u32) CodegenError!void {
    const s = node.data.for_stmt;
    const header = try newState(self);
    const body_state = try newState(self);
    const latch = try newState(self);
    const after = try newState(self);

    const saved_brk = self.gen_break_state;
    const saved_cont = self.gen_continue_state;
    self.gen_break_state = after;
    self.gen_continue_state = latch;
    defer {
        self.gen_break_state = saved_brk;
        self.gen_continue_state = saved_cont;
    }

    // Current state: capture the slice, init index/len, jump to header.
    {
        var buf = stateBuf(self, cur).*;
        const seq_raw = try renderExpr(self, s.iter);
        // (Where what the iterator raises can be caught: `__zy_as_slice_try`.)
        const seq_s = if (self.cur_can_raise)
            try std.fmt.allocPrint(self.arena, "(try __zy_as_slice_try({s}))", .{seq_raw})
        else
            try std.fmt.allocPrint(self.arena, "__zy_as_slice({s})", .{seq_raw});
        // (In the field's own slice type: the items of what is gone through
        // may be typed otherwise in this specialization, `__zy_slice_conv`.)
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.__seq_{s} = __zy_slice_conv(@TypeOf(self.__seq_{s}), {s});\n", .{ s.var_name, s.var_name, seq_s }));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.__i_{s} = 0;\n", .{s.var_name}));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.__stop_{s} = @intCast(self.__seq_{s}.len);\n", .{ s.var_name, s.var_name }));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{header}));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{header}));
        stateBuf(self, cur).* = buf;
    }
    {
        var buf = stateBuf(self, header).*;
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "if (self.__i_{s} >= self.__stop_{s}) {{\n", .{ s.var_name, s.var_name }));
        try appendStmt(self, &buf, 5, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{after}));
        try appendStmt(self, &buf, 5, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{after}));
        try appendStmt(self, &buf, 4, "}\n");
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.{s} = self.__seq_{s}[@intCast(self.__i_{s})];\n", .{ try self.fieldIdent(s.var_name), s.var_name, s.var_name }));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{body_state}));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{body_state}));
        stateBuf(self, header).* = buf;
    }
    try compileGenInto(self, body_state, s.body, latch);
    {
        var buf = stateBuf(self, latch).*;
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.__i_{s} += 1;\n", .{s.var_name}));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{header}));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{header}));
        stateBuf(self, latch).* = buf;
    }
    // (After the loop, `break`/`continue` are the enclosing loop's.)
    self.gen_break_state = saved_brk;
    self.gen_continue_state = saved_cont;
    try compileGenInto(self, after, cont, exit);
}

/// An object of the program whose class has `__next__` (its own iterator):
/// a `for` over it inside a generator steps it lazily, one `__next__` at a
/// time (it may never end, or depend on what happens between steps).
fn iterObjLazy(self: *Codegen, t: *Type) bool {
    if (t.kind != .instance or t.is_class_ref or !self.m.classes.contains(t.class_name)) return false;
    return self.m.classMethod(t.class_name, "__next__") != null;
}

pub fn emitGenForGen(self: *Codegen, cur: u32, node: *Node, cont: []*Node, exit: u32) CodegenError!void {
    const s = node.data.for_stmt;
    const header = try newState(self);
    const body_state = try newState(self);
    const after = try newState(self);

    const saved_brk = self.gen_break_state;
    const saved_cont = self.gen_continue_state;
    self.gen_break_state = after;
    self.gen_continue_state = header;
    defer {
        self.gen_break_state = saved_brk;
        self.gen_continue_state = saved_cont;
    }

    {
        var buf = stateBuf(self, cur).*;
        const seq_s = try renderExpr(self, s.iter);
        // (A generator of the program is held on the heap: see its field.)
        const on_heap = if (self.typeOf(s.iter)) |it| it.kind == .generator and it.gen_id != types.TypeStore.iter_gen_id else false;
        const dynamic = if (self.typeOf(s.iter)) |it| it.kind == .dynamic or iterObjLazy(self, it) else false;
        if (dynamic)
            try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.__seq_{s} = __zy_any_iter(ZyAny.from({s}));\n", .{ s.var_name, seq_s }))
        else if (on_heap)
            try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.__seq_{s} = __zy_yfrom_init(@TypeOf(self.__seq_{s}), {s});\n", .{ s.var_name, s.var_name, seq_s }))
        else
            try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.__seq_{s} = {s};\n", .{ s.var_name, seq_s }));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{header}));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{header}));
        stateBuf(self, cur).* = buf;
    }
    {
        var buf = stateBuf(self, header).*;
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "if ({s}(self.__seq_{s}.next())) |__gv| {{\n", .{ if (self.cur_can_raise) "try __zy_eu" else "__zy_noerr", s.var_name }));
        try appendStmt(self, &buf, 5, try std.fmt.allocPrint(self.arena, "self.{s} = __zy_conv_as(@TypeOf(self.{s}), __gv);\n", .{ try self.fieldIdent(s.var_name), try self.fieldIdent(s.var_name) }));
        try appendStmt(self, &buf, 5, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{body_state}));
        try appendStmt(self, &buf, 5, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{body_state}));
        try appendStmt(self, &buf, 4, "} else {\n");
        try appendStmt(self, &buf, 5, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{after}));
        try appendStmt(self, &buf, 5, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{after}));
        try appendStmt(self, &buf, 4, "}\n");
        stateBuf(self, header).* = buf;
    }
    try compileGenInto(self, body_state, s.body, header);
    // (After the loop, `break`/`continue` are the enclosing loop's.)
    self.gen_break_state = saved_brk;
    self.gen_continue_state = saved_cont;
    try compileGenInto(self, after, cont, exit);
}

pub fn emitGenWhileSplit(self: *Codegen, cur: u32, node: *Node, cont: []*Node, exit: u32) CodegenError!void {
    const s = node.data.while_stmt;
    const header = try newState(self);
    const body_state = try newState(self);
    const after = try newState(self);

    const saved_brk = self.gen_break_state;
    const saved_cont = self.gen_continue_state;
    self.gen_break_state = after;
    self.gen_continue_state = header;
    defer {
        self.gen_break_state = saved_brk;
        self.gen_continue_state = saved_cont;
    }

    {
        var buf = stateBuf(self, cur).*;
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{header}));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{header}));
        stateBuf(self, cur).* = buf;
    }
    {
        var buf = stateBuf(self, header).*;
        const cond_s = try renderTruthy(self, s.cond);
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "if ({s}) {{\n", .{cond_s}));
        try appendStmt(self, &buf, 5, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{body_state}));
        try appendStmt(self, &buf, 5, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{body_state}));
        try appendStmt(self, &buf, 4, "}\n");
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{after}));
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{after}));
        stateBuf(self, header).* = buf;
    }
    try compileGenInto(self, body_state, s.body, header);
    // (After the loop, `break`/`continue` are the enclosing loop's.)
    self.gen_break_state = saved_brk;
    self.gen_continue_state = saved_cont;
    try compileGenInto(self, after, cont, exit);
}

/// `if <cond>:` with a yield in either branch.
pub fn emitGenIfSplit(self: *Codegen, cur: u32, node: *Node, cont: []*Node, exit: u32) CodegenError!void {
    const s = node.data.if_stmt;
    // `if p is None:` que el tipo del parámetro ya decide: solo la rama viva.
    {
        var dscope = Scope.init(self.arena);
        if (@import("stmt.zig").decideNone(self, s.cond, &dscope)) |live| {
            const body: []*Node = if (live) s.then_body else (s.else_body orelse &.{});
            const all = try std.mem.concat(self.arena, *Node, &.{ body, cont });
            return compileGenInto(self, cur, all, exit);
        }
    }
    const then_state = try newState(self);
    const else_state = try newState(self);
    const after = try newState(self);

    {
        var buf = stateBuf(self, cur).*;
        const cond_s = try renderTruthy(self, s.cond);
        try appendStmt(self, &buf, 4, try std.fmt.allocPrint(self.arena, "if ({s}) {{\n", .{cond_s}));
        try appendStmt(self, &buf, 5, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{then_state}));
        try appendStmt(self, &buf, 5, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{then_state}));
        try appendStmt(self, &buf, 4, "} else {\n");
        try appendStmt(self, &buf, 5, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{else_state}));
        try appendStmt(self, &buf, 5, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{else_state}));
        try appendStmt(self, &buf, 4, "}\n");
        stateBuf(self, cur).* = buf;
    }
    try compileGenInto(self, then_state, s.then_body, after);
    if (s.else_body) |eb| {
        try compileGenInto(self, else_state, eb, after);
    } else {
        try compileGenInto(self, else_state, &.{}, after);
    }
    try compileGenInto(self, after, cont, exit);
}

/// Render `expr` coerced to i64 into a string.
fn renderAsI64(self: *Codegen, node: *Node) CodegenError![]const u8 {
    const tmp = self.out;
    self.out = std.ArrayList(u8).empty;
    const saved_indent = self.indent;
    self.indent = 0;
    var scope = Scope.init(self.arena);
    try self.emitAsI64(node, &scope);
    const s = try self.arena.dupe(u8, self.out.items);
    self.out = tmp;
    self.indent = saved_indent;
    return s;
}

/// Emit a non-suspending statement into the redirected state buffer.
/// Una sentencia sin `yield` que no tiene tratamiento propio aquí: se emite
/// con la ruta general, con cada variable del generador como su campo
/// (`self.<nombre>`), tanto al leer como al asignar.
fn emitGenDelegated(self: *Codegen, node: *Node, keep_local: ?[]const u8) CodegenError!void {
    var scope = Scope.init(self.arena);
    // Its `global`s: the module's variables, assigned, not declared.
    if (self.cur_gen_globals) |gs| {
        var git = gs.keyIterator();
        while (git.next()) |g| try scope.put(g.*, self.m.moduleVarHint(g.*) orelse try self.store.mkUnknown());
    }
    const fields = self.cur_gen_fields orelse return @import("stmt.zig").emitStmt(self, node, &scope);
    const saved_alias = try self.snapshotAliases();
    defer self.restoreAliases(saved_alias);
    var it = fields.keyIterator();
    while (it.next()) |k| {
        if (keep_local) |kl| if (std.mem.eql(u8, kl, k.*)) continue;
        try self.name_alias.put(k.*, try std.fmt.allocPrint(self.arena, "self.{s}", .{try self.fieldIdent(k.*)}));
        const t = if (self.cur_gen_types) |tm| tm.get(k.*) else null;
        try scope.put(k.*, t orelse try self.store.mkUnknown());
    }
    const saved_caps = self.cur_captures;
    self.cur_captures = null;
    defer self.cur_captures = saved_caps;
    try @import("stmt.zig").emitStmt(self, node, &scope);
}

/// Assignment targets become `self.<name>`; reads rewrite via cur_captures.
pub fn emitGenSimpleStmt(self: *Codegen, node: *Node) CodegenError!void {
    // Generator field reads resolve via cur_captures; a fresh empty scope is
    // sufficient for any call/identifier lookups during emission.
    var scope = Scope.init(self.arena);
    switch (node.kind) {
        .assign => {
            const a = node.data.assign;
            // `xs[i] = v`, `obj.x = v`: la emisión normal (las lecturas del
            // estado del generador ya van por `self.`).
            if (a.target_node != null) return emitGenDelegated(self, node, null);
            // (A `global` of the generator: the module's variable.)
            if (self.cur_gen_fields) |gf| if (!gf.contains(a.target)) return emitGenDelegated(self, node, null);
            try self.writeIndent();
            try self.w("self.{s} = ", .{try self.fieldIdent(a.target)});
            // Con el tipo del campo (un campo dinámico recibe el valor
            // envuelto: `total = 0` y luego `total += x` con `x` dinámico).
            const fty: ?*Type = if (self.cur_gen_types) |ft| ft.get(a.target) else null;
            // A generator goes in as the field holds it (one of this same
            // function is held on the heap: `*__ZyGenN`).
            // (Always in the field's own Zig type: the value's type here
            // may be another specialization's, `total = initial` with
            // `initial` of no fixed type into an int field. The identity
            // when they agree.)
            try self.w("__zy_conv_as(@TypeOf(self.{s}), ", .{try self.fieldIdent(a.target)});
            try self.emitCoerced(a.value, fty, &scope);
            try self.ws(");\n");
        },
        .aug_assign => {
            const a = node.data.aug_assign;
            if (a.target_node != null) return emitGenDelegated(self, node, null);
            if (self.cur_gen_fields) |gf| if (!gf.contains(a.target)) return emitGenDelegated(self, node, null);
            // An object's `+=` (`d += timedelta(days=1)`): its `__iadd__` or
            // `__add__`, as the statement anywhere else does.
            if (self.cur_gen_types) |ft| if (ft.get(a.target)) |t| {
                const o = if (t.kind == .optional and t.elem != null) t.elem.? else t;
                if (o.kind == .instance and !o.is_class_ref) return emitGenDelegated(self, node, null);
            };
            try self.writeIndent();
            try self.w("self.{s} = ", .{try self.fieldIdent(a.target)});
            var lhs = Node{ .kind = .identifier, .data = .{ .identifier = .{ .name = a.target } } };
            lhs.type_id = node.type_id;
            var bin = Node{ .kind = .binary_op, .data = .{ .binary_op = .{
                .op = a.op,
                .left = &lhs,
                .right = a.value,
                .inplace = true,
            } } };
            const fty: ?*Type = if (self.cur_gen_types) |ft| ft.get(a.target) else null;
            const wrap_dyn = fty != null and fty.?.kind == .dynamic;
            try self.w("__zy_conv_as(@TypeOf(self.{s}), ", .{try self.fieldIdent(a.target)});
            if (wrap_dyn) try self.ws("ZyAny.from(");
            try self.emitBinary(&bin, &scope);
            if (wrap_dyn) try self.ws(")");
            try self.ws(");\n");
        },
        .expr_stmt => {
            const e = node.data.expr_stmt.expr;
            if (try @import("stmt.zig").emitImportRun(self, node)) return;
            try self.writeIndent();
            if (e.kind == .call and self.callIsVoid(e)) {
                try self.emitExpr(e, &scope);
                try self.ws(";\n");
            } else {
                try self.ws("_ = ");
                try self.emitExpr(e, &scope);
                try self.ws(";\n");
            }
        },
        .return_stmt => {
            if (g_ret_ty) |rt| if (node.data.return_stmt.value) |v| {
                try self.writeIndent();
                try self.ws("self.__ret = ");
                try self.emitCoerced(v, rt, &scope);
                try self.ws(";\n");
                try self.writeIndent();
                try self.ws("self.__has_ret = true;\n");
            };
            try self.writeIndent();
            try self.w("self.state = {d};\n", .{self.gen_done_state});
            try self.writeIndent();
            try self.ws("return null;\n");
        },
        .pass_stmt, .import_stmt => {},
        .break_stmt => {
            if (self.gen_break_state) |bs| {
                try self.writeIndent();
                try self.w("self.state = {d};\n", .{bs});
                try self.writeIndent();
                try self.w("continue :sm {d};\n", .{bs});
            } else {
                // Dentro de un bucle emitido como bucle de Zig (sin `yield`).
                try self.writeIndent();
                try self.ws("break;\n");
            }
        },
        .continue_stmt => {
            if (self.gen_continue_state) |cs| {
                try self.writeIndent();
                try self.w("self.state = {d};\n", .{cs});
                try self.writeIndent();
                try self.w("continue :sm {d};\n", .{cs});
            } else {
                try self.writeIndent();
                try self.ws("continue;\n");
            }
        },
        .if_stmt => {
            const s = node.data.if_stmt;
            // `if p is None:` que el tipo del parámetro ya decide.
            if (@import("stmt.zig").decideNone(self, s.cond, &scope)) |live| {
                const body: []*Node = if (live) s.then_body else (s.else_body orelse &.{});
                for (body) |st| try emitGenSimpleStmt(self, st);
                return;
            }
            try self.writeIndent();
            try self.ws("if (");
            try self.emitTruthy(s.cond, &scope);
            try self.ws(") {\n");
            self.indent += 1;
            for (s.then_body) |st| try emitGenSimpleStmt(self, st);
            self.indent -= 1;
            try self.writeIndent();
            if (s.else_body) |eb| {
                try self.ws("} else {\n");
                self.indent += 1;
                for (eb) |st| try emitGenSimpleStmt(self, st);
                self.indent -= 1;
                try self.writeIndent();
                try self.ws("}\n");
            } else {
                try self.ws("}\n");
            }
        },
        .while_stmt => {
            const s = node.data.while_stmt;
            try self.writeIndent();
            try self.ws("while (");
            try self.emitTruthy(s.cond, &scope);
            try self.ws(") {\n");
            self.indent += 1;
            // `break`/`continue` dentro son los de este bucle de Zig.
            const sb = self.gen_break_state;
            const sc = self.gen_continue_state;
            self.gen_break_state = null;
            self.gen_continue_state = null;
            defer {
                self.gen_break_state = sb;
                self.gen_continue_state = sc;
            }
            for (s.body) |st| try emitGenSimpleStmt(self, st);
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("}\n");
        },
        .for_stmt => {
            const s = node.data.for_stmt;
            if (s.iter.kind == .call and s.iter.data.call.callee.kind == .identifier and
                std.mem.eql(u8, s.iter.data.call.callee.data.identifier.name, "range"))
            {
                const ra = s.iter.data.call.args;
                try self.writeIndent();
                try self.w("self.__i_{s} = ", .{s.var_name});
                if (ra.len >= 2) try self.emitAsI64(ra[0], &scope) else try self.ws("0");
                try self.ws(";\n");
                try self.writeIndent();
                try self.w("self.__stop_{s} = ", .{s.var_name});
                if (ra.len >= 2) try self.emitAsI64(ra[1], &scope) else try self.emitAsI64(ra[0], &scope);
                try self.ws(";\n");
                try self.writeIndent();
                try self.w("while (self.__i_{s} < self.__stop_{s}) : (self.__i_{s} += 1) {{\n", .{ s.var_name, s.var_name, s.var_name });
                self.indent += 1;
                try self.writeIndent();
                try self.w("self.{s} = ZyInt.fromI64(self.__i_{s});\n", .{ try self.fieldIdent(s.var_name), s.var_name });
                const sb = self.gen_break_state;
                const sc = self.gen_continue_state;
                self.gen_break_state = null;
                self.gen_continue_state = null;
                defer {
                    self.gen_break_state = sb;
                    self.gen_continue_state = sc;
                }
                for (s.body) |st| try emitGenSimpleStmt(self, st);
                self.indent -= 1;
                try self.writeIndent();
                try self.ws("}\n");
                return;
            }
            // Cualquier otro `for` sin `yield` dentro: la ruta general, con la
            // variable del bucle como local suya.
            return emitGenDelegated(self, node, s.var_name);
        },
        else => return emitGenDelegated(self, node, null),
    }
}

/// `try` / `except` / `else` / `finally` with a `yield` inside, in the state
/// machine. Each state records the state that handles an exception raised in
/// it (`__handler`) and the one that runs the pending `finally` blocks if the
/// generator is closed there (`__closer`); `send` resumes at the handler with
/// the exception saved in `__eval`.
///
///     cur ──► body ──► else ──► finally(normal) ──► after
///              │ raise     │ raise
///              ▼           ▼
///          dispatch ─► handler i ──► finally(normal)
///              │ no match / raise in a handler
///              ▼
///          finally(raise) ──► re-raise
fn emitGenTrySplit(self: *Codegen, cur: u32, node: *Node, cont: []*Node, exit: u32) CodegenError!void {
    const t = node.data.try_stmt;
    const outer_h = g_handler;
    const outer_c = g_closer;
    defer {
        g_handler = outer_h;
        g_closer = outer_c;
    }
    const raises = self.cur_can_raise;
    // States of the enclosing region.
    const after = try newState(self);
    const reraise = try newState(self);
    const has_fin = t.finally_body != null;
    const fin_norm = if (has_fin) try newState(self) else after;
    const fin_exc = if (has_fin) try newState(self) else reraise;
    const dispatch = try newState(self);
    // Closing inside the `try`: the `finally` runs with no handler around it.
    var fin_close: u32 = outer_c;
    if (has_fin) {
        g_handler = NONE;
        g_closer = NONE;
        fin_close = try newState(self);
        try compileGenInto(self, fin_close, t.finally_body.?, self.gen_done_state);
        g_handler = outer_h;
        g_closer = outer_c;
    }
    // Re-raise the saved exception (only reachable when the body can raise).
    {
        const buf = stateBuf(self, reraise);
        if (raises) {
            try appendStmt(self, buf, 4, try std.fmt.allocPrint(self.arena, "__zy_exc_reraise(self.__eval, \"{s}\", {d});\n", .{ self.src_file, node.line }));
            try appendStmt(self, buf, 4, "return error.ZyRaise;\n");
        } else {
            try appendStmt(self, buf, 4, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{self.gen_done_state}));
            try appendStmt(self, buf, 4, "return null;\n");
        }
    }
    // The handler bodies and `else` run with the `finally` (if any) as their
    // handler; they are compiled first so their state ids exist.
    const inner_h = if (has_fin) fin_exc else outer_h;
    g_handler = inner_h;
    g_closer = fin_close;
    var hstates = std.ArrayList(u32).empty;
    for (t.handlers) |h| {
        const hs = try newState(self);
        try hstates.append(self.arena, hs);
        self.gen_handler_depth += 1;
        defer self.gen_handler_depth -= 1;
        try compileGenInto(self, hs, h.body, fin_norm);
    }
    const else_state: u32 = if (t.orelse_body) |ob| blk: {
        const es = try newState(self);
        try compileGenInto(self, es, ob, fin_norm);
        break :blk es;
    } else fin_norm;
    // The body: a raise goes to the dispatch (or straight to `finally`).
    g_handler = if (t.handlers.len > 0) dispatch else inner_h;
    g_closer = fin_close;
    const body_state = try newState(self);
    try compileGenInto(self, body_state, t.body, else_state);
    g_handler = outer_h;
    g_closer = outer_c;
    // Dispatch: the first handler whose types match.
    {
        const buf = stateBuf(self, dispatch);
        for (t.handlers, 0..) |h, i| {
            var cond = std.ArrayList(u8).empty;
            if (h.types.len == 0) {
                try cond.appendSlice(self.arena, "true");
            } else for (h.types, 0..) |tn, ti| {
                if (cond.items.len > 0) try cond.appendSlice(self.arena, " or ");
                // A name that is no class known here: matched by its value
                // when it runs, as any `except` (exceptions.zig).
                const id = exceptions.excIdExpr(self, tn) orelse {
                    // (The expression as the monomorphizer typed it, when the
                    // handler has it: `except self._error`.)
                    const typed: ?*Node = if (h.type_nodes.len == h.types.len) h.type_nodes[ti] else null;
                    try cond.print(self.arena, "__zy_exc_matches_value(self.__eval.type_id, {s})", .{try renderExpr(self, typed orelse try exceptions.handlerValue(self, tn))});
                    continue;
                };
                try cond.print(self.arena, "__zy_exc_isa(self.__eval.type_id, {s})", .{id});
            }
            if (cond.items.len == 0) continue;
            try appendStmt(self, buf, 4, try std.fmt.allocPrint(self.arena, "if ({s}) {{\n", .{cond.items}));
            if (h.name) |hn| try appendStmt(self, buf, 5, try std.fmt.allocPrint(self.arena, "self.{s} = self.__eval;\n", .{try self.fieldIdent(hn)}));
            try appendStmt(self, buf, 5, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{hstates.items[i]}));
            try appendStmt(self, buf, 5, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{hstates.items[i]}));
            try appendStmt(self, buf, 4, "}\n");
        }
        try appendStmt(self, buf, 4, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{fin_exc}));
        try appendStmt(self, buf, 4, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{fin_exc}));
    }
    // `finally` on the way out, normal and after an exception.
    if (has_fin) {
        try compileGenInto(self, fin_norm, t.finally_body.?, after);
        try compileGenInto(self, fin_exc, t.finally_body.?, reraise);
    }
    // Enter the body from the current state.
    {
        const buf = stateBuf(self, cur);
        try appendStmt(self, buf, 4, try std.fmt.allocPrint(self.arena, "self.state = {d};\n", .{body_state}));
        try appendStmt(self, buf, 4, try std.fmt.allocPrint(self.arena, "continue :sm {d};\n", .{body_state}));
    }
    // What follows the `try`.
    try compileGenInto(self, after, cont, exit);
}
