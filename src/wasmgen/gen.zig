//! El backend propio del playground: del AST ya tipado y monomorfizado de
//! Zython a un módulo WebAssembly, sin pasar por Zig (que no corre en el
//! navegador). Cubre el núcleo del lenguaje —enteros, floats, bools, textos,
//! listas, funciones, bucles, comprensiones, f-strings, `print`— con el
//! runtime de `src/play/rt.zig`; lo demás da un error claro («instala
//! Zython»), nunca un resultado distinto del de Python.
//!
//! Valores: `int` es i64 (con desbordamiento comprobado: OverflowError),
//! `float` f64, `bool` i32; textos y listas son direcciones (i32) en la
//! memoria del runtime. Las listas guardan cada elemento con su tamaño: un
//! byte por `bool`, así una criba de 10⁸ cabe en el navegador.
const std = @import("std");
const wasm = @import("wasm.zig");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const mono = @import("../mono.zig");

const Node = ast.Node;
const Type = types.Type;
const V = wasm.ValType;
const Op = wasm.Op;

pub const Error = error{ Unsupported, OutOfMemory };

const Kind = enum { int, float, bool, str, list, none };

const Var = struct { idx: u32, vt: V, ty: *Type, global: bool = false };

/// Las funciones del runtime que importa el módulo.
const Rt = struct {
    out: u32 = 0,
    out_str: u32 = 0,
    out_sep: u32 = 0,
    out_nl: u32 = 0,
    out_i128: u32 = 0,
    str_lit: u32 = 0,
    str_concat: u32 = 0,
    str_eq: u32 = 0,
    str_cmp: u32 = 0,
    str_len: u32 = 0,
    str_repeat: u32 = 0,
    to_str: u32 = 0,
    overflow: u32 = 0,
    zerodiv: u32 = 0,
    ipow: u32 = 0,
    fpow: u32 = 0,
    fmod: u32 = 0,
    float_to_int: u32 = 0,
    parse_int: u32 = 0,
    parse_float: u32 = 0,
    fsin: u32 = 0,
    fcos: u32 = 0,
    fexp: u32 = 0,
    flog: u32 = 0,
    list_new: u32 = 0,
    list_len: u32 = 0,
    list_get: u32 = 0,
    list_set: u32 = 0,
    list_at: u32 = 0,
    list_push: u32 = 0,
    list_pop: u32 = 0,
    list_repeat: u32 = 0,
    list_concat: u32 = 0,
    list_slice: u32 = 0,
    list_slice_set: u32 = 0,
    list_slice_fill: u32 = 0,
    list_index_of: u32 = 0,
    list_reverse: u32 = 0,
    list_sort: u32 = 0,
    str_join: u32 = 0,
    str_upper: u32 = 0,
    str_lower: u32 = 0,
    str_at: u32 = 0,
    assert_fail: u32 = 0,
    range_len: u32 = 0,
};

const Sig = struct { name: []const u8, p: []const V, r: []const V };
const rt_sigs = [_]Sig{
    .{ .name = "out", .p = &.{ .i64, .i32 }, .r = &.{} },
    .{ .name = "out_str", .p = &.{.i32}, .r = &.{} },
    .{ .name = "out_sep", .p = &.{}, .r = &.{} },
    .{ .name = "out_nl", .p = &.{}, .r = &.{} },
    .{ .name = "out_i128", .p = &.{ .i64, .i64 }, .r = &.{} },
    .{ .name = "str_lit", .p = &.{ .i32, .i32 }, .r = &.{.i32} },
    .{ .name = "str_concat", .p = &.{ .i32, .i32 }, .r = &.{.i32} },
    .{ .name = "str_eq", .p = &.{ .i32, .i32 }, .r = &.{.i32} },
    .{ .name = "str_cmp", .p = &.{ .i32, .i32 }, .r = &.{.i32} },
    .{ .name = "str_len", .p = &.{.i32}, .r = &.{.i64} },
    .{ .name = "str_repeat", .p = &.{ .i32, .i64 }, .r = &.{.i32} },
    .{ .name = "to_str", .p = &.{ .i64, .i32, .i32 }, .r = &.{.i32} },
    .{ .name = "overflow", .p = &.{}, .r = &.{} },
    .{ .name = "zerodiv", .p = &.{}, .r = &.{} },
    .{ .name = "ipow", .p = &.{ .i64, .i64 }, .r = &.{.i64} },
    .{ .name = "fpow", .p = &.{ .f64, .f64 }, .r = &.{.f64} },
    .{ .name = "fmod", .p = &.{ .f64, .f64 }, .r = &.{.f64} },
    .{ .name = "float_to_int", .p = &.{.f64}, .r = &.{.i64} },
    .{ .name = "parse_int", .p = &.{.i32}, .r = &.{.i64} },
    .{ .name = "parse_float", .p = &.{.i32}, .r = &.{.f64} },
    .{ .name = "fsin", .p = &.{.f64}, .r = &.{.f64} },
    .{ .name = "fcos", .p = &.{.f64}, .r = &.{.f64} },
    .{ .name = "fexp", .p = &.{.f64}, .r = &.{.f64} },
    .{ .name = "flog", .p = &.{.f64}, .r = &.{.f64} },
    .{ .name = "list_new", .p = &.{ .i32, .i32 }, .r = &.{.i32} },
    .{ .name = "list_len", .p = &.{.i32}, .r = &.{.i64} },
    .{ .name = "list_get", .p = &.{ .i32, .i64 }, .r = &.{.i64} },
    .{ .name = "list_set", .p = &.{ .i32, .i64, .i64 }, .r = &.{} },
    .{ .name = "list_at", .p = &.{ .i32, .i32 }, .r = &.{.i64} },
    .{ .name = "list_push", .p = &.{ .i32, .i64 }, .r = &.{} },
    .{ .name = "list_pop", .p = &.{.i32}, .r = &.{.i64} },
    .{ .name = "list_repeat", .p = &.{ .i32, .i64 }, .r = &.{.i32} },
    .{ .name = "list_concat", .p = &.{ .i32, .i32 }, .r = &.{.i32} },
    .{ .name = "list_slice", .p = &.{ .i32, .i64, .i64, .i64 }, .r = &.{.i32} },
    .{ .name = "list_slice_set", .p = &.{ .i32, .i64, .i64, .i64, .i32 }, .r = &.{} },
    .{ .name = "list_slice_fill", .p = &.{ .i32, .i64, .i64, .i64, .i64, .i64 }, .r = &.{} },
    .{ .name = "list_index_of", .p = &.{ .i32, .i64, .i32 }, .r = &.{.i64} },
    .{ .name = "list_reverse", .p = &.{.i32}, .r = &.{} },
    .{ .name = "list_sort", .p = &.{ .i32, .i32, .i32 }, .r = &.{} },
    .{ .name = "str_join", .p = &.{ .i32, .i32 }, .r = &.{.i32} },
    .{ .name = "str_upper", .p = &.{.i32}, .r = &.{.i32} },
    .{ .name = "str_lower", .p = &.{.i32}, .r = &.{.i32} },
    .{ .name = "str_at", .p = &.{ .i32, .i64 }, .r = &.{.i32} },
    .{ .name = "assert_fail", .p = &.{.i32}, .r = &.{} },
    .{ .name = "range_len", .p = &.{ .i64, .i64, .i64 }, .r = &.{.i64} },
};

/// El límite omitido de una rebanada (`xs[::k]`), como en el runtime.
const NOBOUND: i64 = std.math.minInt(i64);

pub const Gen = struct {
    a: std.mem.Allocator,
    m: *mono.Monomorphizer,
    store: *types.TypeStore,
    mod: wasm.Module,
    rt: Rt = .{},
    /// Ayudantes propios del módulo: aritmética entera con comprobaciones.
    h_add: u32 = 0,
    h_sub: u32 = 0,
    h_mul: u32 = 0,
    h_fdiv: u32 = 0,
    h_mod: u32 = 0,
    fns: std.StringHashMapUnmanaged(u32) = .empty,
    globals: std.StringHashMapUnmanaged(Var) = .empty,
    // Por función.
    cur: *wasm.Func = undefined,
    nparams: u32 = 0,
    vars: std.StringHashMapUnmanaged(Var) = .empty,
    /// `for i, x in enumerate(xs)`: la tupla del bucle es un local por
    /// componente (no hay tuplas en memoria).
    tuples: std.StringHashMapUnmanaged([]Var) = .empty,
    depth: u32 = 0,
    loops: std.ArrayList(struct { brk: u32, cont: u32 }) = .empty,
    cur_ret: ?*Type = null,
    at_top: bool = true,
    // El error.
    err_node: ?*Node = null,
    err_msg: []const u8 = "",

    pub fn init(a: std.mem.Allocator, m: *mono.Monomorphizer, store: *types.TypeStore) Gen {
        return .{ .a = a, .m = m, .store = store, .mod = wasm.Module.init(a) };
    }

    fn fail(g: *Gen, n: *Node, comptime fmt: []const u8, args: anytype) Error {
        if (g.err_node == null) {
            g.err_node = n;
            g.err_msg = std.fmt.allocPrint(g.a, fmt, args) catch "unsupported";
        }
        return error.Unsupported;
    }

    fn tInt(g: *Gen) Error!*Type {
        return g.store.mkInt(64, true) catch error.OutOfMemory;
    }
    fn tBool(g: *Gen) Error!*Type {
        return g.store.mkBool() catch error.OutOfMemory;
    }
    fn tFloat(g: *Gen) Error!*Type {
        return g.store.mkFloat(64) catch error.OutOfMemory;
    }

    fn typeOf(g: *Gen, n: *Node) ?*Type {
        if (n.type_id == 0 or n.type_id - 1 >= g.store.types.items.len) return null;
        return g.store.types.items[n.type_id - 1];
    }

    fn kindOfType(t: *const Type) ?Kind {
        return switch (t.kind) {
            .int => .int,
            .float => .float,
            .bool => .bool,
            .string => .str,
            .list => if (t.fixed_len == null) .list else null,
            .none, .void => .none,
            else => null,
        };
    }
    fn kindOf(g: *Gen, n: *Node) Error!Kind {
        const t = g.typeOf(n) orelse return g.fail(n, "this expression has no known type", .{});
        return kindOfType(t) orelse g.fail(n, "values of type '{s}' are not supported in the browser playground yet", .{@tagName(t.kind)});
    }
    fn vtOf(k: Kind) V {
        return switch (k) {
            .int => .i64,
            .float => .f64,
            else => .i32,
        };
    }
    /// El código de tipo con que el runtime imprime un valor.
    fn printKind(g: *Gen, t: *const Type, at: *Node) Error!i32 {
        return switch (kindOfType(t) orelse return g.fail(at, "cannot print a value of type '{s}' in the browser playground", .{@tagName(t.kind)})) {
            .int => 0,
            .float => 1,
            .bool => 2,
            .str => 3,
            .none => 4,
            .list => 5 + try g.printKind(t.elem orelse return g.fail(at, "list of unknown type", .{}), at),
        };
    }
    fn esize(g: *Gen, t: *const Type, at: *Node) Error!i32 {
        return switch (kindOfType(t) orelse return g.fail(at, "lists of '{s}' are not supported in the browser playground yet", .{@tagName(t.kind)})) {
            .bool => 1,
            .int, .float => 8,
            else => 4,
        };
    }

    // ── Emisión de bytes ──────────────────────────────────────────────────
    fn op(g: *Gen, o: Op) Error!void {
        try g.cur.code.append(g.a, @intFromEnum(o));
    }
    fn byte(g: *Gen, b: u8) Error!void {
        try g.cur.code.append(g.a, b);
    }
    fn uimm(g: *Gen, v: u64) Error!void {
        try wasm.uleb(&g.cur.code, g.a, v);
    }
    fn i64c(g: *Gen, v: i64) Error!void {
        try g.op(.i64_const);
        try wasm.sleb(&g.cur.code, g.a, v);
    }
    fn i32c(g: *Gen, v: i32) Error!void {
        try g.op(.i32_const);
        try wasm.sleb(&g.cur.code, g.a, v);
    }
    fn f64c(g: *Gen, v: f64) Error!void {
        try g.op(.f64_const);
        var b: [8]u8 = undefined;
        std.mem.writeInt(u64, &b, @bitCast(v), .little);
        try g.cur.code.appendSlice(g.a, &b);
    }
    fn call(g: *Gen, f: u32) Error!void {
        try g.op(.call);
        try g.uimm(f);
    }
    fn get(g: *Gen, v: Var) Error!void {
        try g.op(if (v.global) .global_get else .local_get);
        try g.uimm(v.idx);
    }
    fn set(g: *Gen, v: Var) Error!void {
        try g.op(if (v.global) .global_set else .local_set);
        try g.uimm(v.idx);
    }
    fn tee(g: *Gen, v: Var) Error!void {
        if (v.global) {
            try g.set(v);
            try g.get(v);
        } else {
            try g.op(.local_tee);
            try g.uimm(v.idx);
        }
    }
    fn newLocal(g: *Gen, vt: V, ty: *Type) Error!Var {
        try g.cur.locals.append(g.a, vt);
        return .{ .idx = g.nparams + @as(u32, @intCast(g.cur.locals.items.len - 1)), .vt = vt, .ty = ty };
    }
    fn blockOpen(g: *Gen, o: Op) Error!u32 {
        try g.op(o);
        try g.byte(wasm.block_void);
        g.depth += 1;
        return g.depth;
    }
    fn ifOpen(g: *Gen, result: ?V) Error!void {
        try g.op(.@"if");
        try g.byte(if (result) |r| @intFromEnum(r) else wasm.block_void);
        g.depth += 1;
    }
    fn close(g: *Gen) Error!void {
        try g.op(.end);
        g.depth -= 1;
    }
    fn br(g: *Gen, to: u32) Error!void {
        try g.op(.br);
        try g.uimm(g.depth - to);
    }
    fn brIf(g: *Gen, to: u32) Error!void {
        try g.op(.br_if);
        try g.uimm(g.depth - to);
    }

    // ── Valores en celdas de lista (i64) ──────────────────────────────────
    /// De la pila (valor de tipo `k`) a los bits de una celda.
    fn toBits(g: *Gen, k: Kind) Error!void {
        switch (k) {
            .int => {},
            .float => try g.op(.i64_reinterpret_f64),
            else => try g.op(.i64_extend_i32_u),
        }
    }
    fn fromBits(g: *Gen, k: Kind) Error!void {
        switch (k) {
            .int => {},
            .float => try g.op(.f64_reinterpret_i64),
            else => try g.op(.i32_wrap_i64),
        }
    }

    // ── El módulo entero ──────────────────────────────────────────────────
    pub fn emitProgram(g: *Gen, prog: *Node) Error![]u8 {
        // `data_base` lo pone quien llama (play/main.zig: un área reservada
        // de la memoria compartida).
        inline for (std.meta.fields(Rt), 0..) |f, i| {
            const s = rt_sigs[i];
            std.debug.assert(std.mem.eql(u8, f.name, s.name));
            @field(g.rt, f.name) = try g.mod.importFunc("env", "zy_" ++ f.name, .{ .params = s.p, .results = s.r });
        }
        try g.emitHelpers();
        // Una función wasm por especialización (primero todas, para poder
        // llamarse entre ellas en cualquier orden).
        for (g.m.instances.items) |inst| {
            if (inst.ret.kind == .generator) continue;
            var ps: std.ArrayList(V) = .empty;
            for (inst.params) |p| {
                const k = kindOfType(p.ty) orelse continue;
                try ps.append(g.a, vtOf(k));
            }
            const rk = kindOfType(inst.ret);
            const res: []const V = if (rk == null or rk.? == .none) &.{} else &.{vtOf(rk.?)};
            const idx = try g.mod.addFunc(.{ .params = ps.items, .results = res });
            try g.fns.put(g.a, inst.mangled_name, idx);
        }
        // Las variables del nivel de módulo son globales.
        try g.collectGlobals(prog.data.program.body);
        // El programa: `run`.
        const main_idx = try g.mod.addFunc(.{ .params = &.{}, .results = &.{} });
        g.mod.func(main_idx).export_name = "run";
        for (g.m.instances.items) |inst| {
            if (inst.ret.kind == .generator) continue;
            try g.emitInstance(inst);
        }
        g.cur = g.mod.func(main_idx);
        g.nparams = 0;
        g.vars = .empty;
        g.tuples = .empty;
        g.depth = 0;
        g.at_top = true;
        g.cur_ret = null;
        try g.emitBody(prog.data.program.body);
        return g.mod.encode();
    }

    fn emitInstance(g: *Gen, inst: mono.Instance) Error!void {
        g.cur = g.mod.func(g.fns.get(inst.mangled_name).?);
        g.vars = .empty;
        g.tuples = .empty;
        g.depth = 0;
        g.at_top = false;
        g.cur_ret = inst.ret;
        var n: u32 = 0;
        for (inst.params) |p| {
            const k = kindOfType(p.ty) orelse continue;
            try g.vars.put(g.a, p.name, .{ .idx = n, .vt = vtOf(k), .ty = p.ty });
            n += 1;
        }
        g.nparams = n;
        try g.emitBody(inst.body);
        // Una función con resultado que termina sin `return`: inalcanzable
        // (el tipado ya exige que devuelva en todos los caminos).
        const rk = kindOfType(inst.ret);
        if (rk != null and rk.? != .none) try g.op(.@"unreachable");
    }

    fn collectGlobals(g: *Gen, body: []*Node) Error!void {
        for (body) |s| switch (s.kind) {
            .assign => {
                const as = s.data.assign;
                if (as.target_node == null) try g.declGlobal(as.target, g.typeOf(as.value) orelse continue);
            },
            .aug_assign => {},
            .for_stmt => {
                try g.collectGlobals(s.data.for_stmt.body);
                if (s.data.for_stmt.orelse_body) |b| try g.collectGlobals(b);
            },
            .while_stmt => {
                try g.collectGlobals(s.data.while_stmt.body);
                if (s.data.while_stmt.orelse_body) |b| try g.collectGlobals(b);
            },
            .if_stmt => {
                try g.collectGlobals(s.data.if_stmt.then_body);
                if (s.data.if_stmt.else_body) |b| try g.collectGlobals(b);
            },
            else => {},
        };
    }
    fn declGlobal(g: *Gen, name: []const u8, t: *Type) Error!void {
        if (g.globals.contains(name)) return;
        const k = kindOfType(t) orelse return;
        const idx = try g.mod.addGlobal(vtOf(k));
        try g.globals.put(g.a, name, .{ .idx = idx, .vt = vtOf(k), .ty = t, .global = true });
    }

    fn emitHelpers(g: *Gen) Error!void {
        const bin: wasm.FuncType = .{ .params = &.{ .i64, .i64 }, .results = &.{.i64} };
        const dummy = try g.tInt();
        // add: r = a + b; ((a ^ r) & (b ^ r)) < 0 → desbordamiento.
        g.h_add = try g.mod.addFunc(bin);
        g.cur = g.mod.func(g.h_add);
        g.nparams = 2;
        {
            const r = try g.newLocal(.i64, dummy);
            try g.lget(0);
            try g.lget(1);
            try g.op(.i64_add);
            try g.op(.local_tee);
            try g.uimm(r.idx);
            try g.lget(0);
            try g.op(.i64_xor);
            try g.lget(r.idx);
            try g.lget(1);
            try g.op(.i64_xor);
            try g.op(.i64_and);
            try g.i64c(0);
            try g.op(.i64_lt_s);
            try g.op(.@"if");
            try g.byte(wasm.block_void);
            try g.call(g.rt.overflow);
            try g.op(.end);
            try g.lget(r.idx);
        }
        // sub: r = a - b; ((a ^ b) & (a ^ r)) < 0.
        g.h_sub = try g.mod.addFunc(bin);
        g.cur = g.mod.func(g.h_sub);
        {
            const r = try g.newLocal(.i64, dummy);
            try g.lget(0);
            try g.lget(1);
            try g.op(.i64_sub);
            try g.op(.local_set);
            try g.uimm(r.idx);
            try g.lget(0);
            try g.lget(1);
            try g.op(.i64_xor);
            try g.lget(0);
            try g.lget(r.idx);
            try g.op(.i64_xor);
            try g.op(.i64_and);
            try g.i64c(0);
            try g.op(.i64_lt_s);
            try g.op(.@"if");
            try g.byte(wasm.block_void);
            try g.call(g.rt.overflow);
            try g.op(.end);
            try g.lget(r.idx);
        }
        // mul: si los dos caben en 32 bits, no hay desbordamiento posible;
        // si no, se comprueba dividiendo.
        g.h_mul = try g.mod.addFunc(bin);
        g.cur = g.mod.func(g.h_mul);
        {
            const r = try g.newLocal(.i64, dummy);
            try g.lget(0);
            try g.i64c(0x80000000);
            try g.op(.i64_add);
            try g.lget(1);
            try g.i64c(0x80000000);
            try g.op(.i64_add);
            try g.op(.i64_or);
            try g.i64c(32);
            try g.op(.i64_shr_u);
            try g.op(.i64_eqz);
            try g.op(.@"if");
            try g.byte(wasm.block_void);
            try g.lget(0);
            try g.lget(1);
            try g.op(.i64_mul);
            try g.op(.@"return");
            try g.op(.end);
            try g.lget(0);
            try g.lget(1);
            try g.op(.i64_mul);
            try g.op(.local_set);
            try g.uimm(r.idx);
            // a == -1 && b == MIN, o r / a != b (a != 0).
            try g.lget(0);
            try g.i64c(-1);
            try g.op(.i64_eq);
            try g.lget(1);
            try g.i64c(std.math.minInt(i64));
            try g.op(.i64_eq);
            try g.op(.i32_and);
            try g.op(.@"if");
            try g.byte(wasm.block_void);
            try g.call(g.rt.overflow);
            try g.op(.end);
            try g.lget(0);
            try g.op(.i64_eqz);
            try g.op(.i32_eqz);
            try g.op(.@"if");
            try g.byte(wasm.block_void);
            try g.lget(r.idx);
            try g.lget(0);
            try g.op(.i64_div_s);
            try g.lget(1);
            try g.op(.i64_ne);
            try g.op(.@"if");
            try g.byte(wasm.block_void);
            try g.call(g.rt.overflow);
            try g.op(.end);
            try g.op(.end);
            try g.lget(r.idx);
        }
        // floordiv: redondeo hacia abajo, como Python.
        g.h_fdiv = try g.mod.addFunc(bin);
        g.cur = g.mod.func(g.h_fdiv);
        {
            const q = try g.newLocal(.i64, dummy);
            try g.lget(1);
            try g.op(.i64_eqz);
            try g.op(.@"if");
            try g.byte(wasm.block_void);
            try g.call(g.rt.zerodiv);
            try g.op(.end);
            try g.lget(0);
            try g.i64c(std.math.minInt(i64));
            try g.op(.i64_eq);
            try g.lget(1);
            try g.i64c(-1);
            try g.op(.i64_eq);
            try g.op(.i32_and);
            try g.op(.@"if");
            try g.byte(wasm.block_void);
            try g.call(g.rt.overflow);
            try g.op(.end);
            try g.lget(0);
            try g.lget(1);
            try g.op(.i64_div_s);
            try g.op(.local_set);
            try g.uimm(q.idx);
            // Resto distinto de cero y signos distintos: uno menos.
            try g.lget(0);
            try g.lget(1);
            try g.op(.i64_rem_s);
            try g.i64c(0);
            try g.op(.i64_ne);
            try g.lget(0);
            try g.lget(1);
            try g.op(.i64_xor);
            try g.i64c(0);
            try g.op(.i64_lt_s);
            try g.op(.i32_and);
            try g.op(.@"if");
            try g.byte(wasm.block_void);
            try g.lget(q.idx);
            try g.i64c(1);
            try g.op(.i64_sub);
            try g.op(.local_set);
            try g.uimm(q.idx);
            try g.op(.end);
            try g.lget(q.idx);
        }
        // mod: el signo del divisor, como Python.
        g.h_mod = try g.mod.addFunc(bin);
        g.cur = g.mod.func(g.h_mod);
        {
            const r = try g.newLocal(.i64, dummy);
            try g.lget(1);
            try g.op(.i64_eqz);
            try g.op(.@"if");
            try g.byte(wasm.block_void);
            try g.call(g.rt.zerodiv);
            try g.op(.end);
            try g.lget(0);
            try g.lget(1);
            try g.op(.i64_rem_s);
            try g.op(.local_tee);
            try g.uimm(r.idx);
            try g.i64c(0);
            try g.op(.i64_ne);
            try g.lget(r.idx);
            try g.lget(1);
            try g.op(.i64_xor);
            try g.i64c(0);
            try g.op(.i64_lt_s);
            try g.op(.i32_and);
            try g.op(.@"if");
            try g.byte(wasm.block_void);
            try g.lget(r.idx);
            try g.lget(1);
            try g.op(.i64_add);
            try g.op(.local_set);
            try g.uimm(r.idx);
            try g.op(.end);
            try g.lget(r.idx);
        }
    }
    fn lget(g: *Gen, i: u32) Error!void {
        try g.op(.local_get);
        try g.uimm(i);
    }

    // ── Variables ─────────────────────────────────────────────────────────
    fn lookup(g: *Gen, name: []const u8) ?Var {
        if (g.vars.get(name)) |v| return v;
        return g.globals.get(name);
    }
    /// La variable `name` para asignarle un valor de tipo `t`: la que ya hay
    /// (local, o global en el nivel de módulo) o un local nuevo.
    fn target(g: *Gen, name: []const u8, t: *Type, at: *Node) Error!Var {
        if (g.at_top) {
            if (g.globals.get(name)) |v| return v;
        }
        if (g.vars.get(name)) |v| return v;
        const k = kindOfType(t) orelse return g.fail(at, "values of type '{s}' are not supported in the browser playground yet", .{@tagName(t.kind)});
        if (g.at_top) {
            try g.declGlobal(name, t);
            return g.globals.get(name).?;
        }
        const v = try g.newLocal(vtOf(k), t);
        try g.vars.put(g.a, name, v);
        return v;
    }

    // ── Sentencias ────────────────────────────────────────────────────────
    fn emitBody(g: *Gen, body: []*Node) Error!void {
        for (body) |s| try g.emitStmt(s);
    }

    fn emitStmt(g: *Gen, s: *Node) Error!void {
        switch (s.kind) {
            .function_def, .pass_stmt, .import_stmt => {},
            .expr_stmt => {
                const e = s.data.expr_stmt.expr;
                if (e.kind == .string_literal) return; // docstring
                // Toda expresión deja un valor (None es un i32 0).
                _ = try g.emitExprAny(e);
                try g.op(.drop);
            },
            .assign => try g.emitAssign(s),
            .aug_assign => try g.emitAugAssign(s),
            .if_stmt => {
                const f = s.data.if_stmt;
                try g.emitCond(f.cond);
                try g.ifOpen(null);
                try g.emitBody(f.then_body);
                if (f.else_body) |eb| {
                    try g.op(.@"else");
                    try g.emitBody(eb);
                }
                try g.close();
            },
            .while_stmt => {
                const w = s.data.while_stmt;
                if (w.orelse_body != null) return g.fail(s, "'while ... else' is not supported in the browser playground yet", .{});
                const brk = try g.blockOpen(.block);
                const head = try g.blockOpen(.loop);
                try g.emitCond(w.cond);
                try g.op(.i32_eqz);
                try g.brIf(brk);
                const cont = try g.blockOpen(.block);
                try g.loops.append(g.a, .{ .brk = brk, .cont = cont });
                try g.emitBody(w.body);
                _ = g.loops.pop();
                try g.close();
                try g.br(head);
                try g.close();
                try g.close();
            },
            .for_stmt => try g.emitFor(s),
            .break_stmt => {
                const l = g.loops.getLastOrNull() orelse return g.fail(s, "'break' outside a loop", .{});
                try g.br(l.brk);
            },
            .continue_stmt => {
                const l = g.loops.getLastOrNull() orelse return g.fail(s, "'continue' outside a loop", .{});
                try g.br(l.cont);
            },
            .return_stmt => {
                if (s.data.return_stmt.value) |v| {
                    const want = g.cur_ret orelse return g.fail(s, "'return' outside a function", .{});
                    const wk = kindOfType(want) orelse return g.fail(s, "functions returning '{s}' are not supported in the browser playground yet", .{@tagName(want.kind)});
                    if (wk == .none) {
                        _ = try g.emitExprAny(v);
                        try g.op(.drop);
                    } else try g.emitExprAs(v, wk);
                }
                try g.op(.@"return");
            },
            .assert_stmt => {
                const a = s.data.assert_stmt;
                try g.emitCond(a.cond);
                try g.op(.i32_eqz);
                try g.ifOpen(null);
                if (a.msg) |m| {
                    try g.emitExprAs(m, .str);
                } else try g.i32c(0);
                try g.call(g.rt.assert_fail);
                try g.close();
            },
            else => return g.fail(s, "'{s}' statements are not supported in the browser playground yet", .{@tagName(s.kind)}),
        }
    }

    fn emitAssign(g: *Gen, s: *Node) Error!void {
        const as = s.data.assign;
        if (as.extra_targets.len != 0) return g.fail(s, "chained assignment is not supported in the browser playground yet", .{});
        if (as.target_node) |tn| {
            switch (tn.kind) {
                .index => {
                    const ix = tn.data.index;
                    const lt = g.typeOf(ix.target) orelse return g.fail(tn, "unknown target", .{});
                    if (lt.kind != .list) return g.fail(tn, "item assignment on '{s}' is not supported in the browser playground yet", .{@tagName(lt.kind)});
                    const ek = kindOfType(lt.elem.?) orelse return g.fail(tn, "unsupported list element", .{});
                    try g.emitExprAs(ix.target, .list);
                    try g.emitExprAs(ix.index, .int);
                    try g.emitExprAs(as.value, ek);
                    try g.toBits(ek);
                    try g.call(g.rt.list_set);
                },
                .slice => {
                    const sl = tn.data.slice;
                    const lt = g.typeOf(sl.target) orelse return g.fail(tn, "unknown target", .{});
                    if (lt.kind != .list) return g.fail(tn, "slice assignment on '{s}' is not supported in the browser playground yet", .{@tagName(lt.kind)});
                    try g.emitExprAs(sl.target, .list);
                    try g.emitBound(sl.lower);
                    try g.emitBound(sl.upper);
                    if (sl.step) |st| try g.emitExprAs(st, .int) else try g.i64c(1);
                    // `xs[a::k] = [v] * n`: se rellena en el sitio.
                    if (repeatOfOne(as.value)) |rp| {
                        const ek = kindOfType(lt.elem.?) orelse return g.fail(tn, "unsupported list element", .{});
                        try g.emitExprAs(rp.elem, ek);
                        try g.toBits(ek);
                        try g.emitExprAs(rp.count, .int);
                        try g.call(g.rt.list_slice_fill);
                    } else {
                        try g.emitExprAs(as.value, .list);
                        try g.call(g.rt.list_slice_set);
                    }
                },
                .identifier => {
                    const t = g.typeOf(as.value) orelse return g.fail(s, "unknown type", .{});
                    const v = try g.target(tn.data.identifier.name, t, s);
                    try g.emitExprAs(as.value, kindOfType(v.ty).?);
                    try g.set(v);
                },
                else => return g.fail(s, "assignment to '{s}' is not supported in the browser playground yet", .{@tagName(tn.kind)}),
            }
            return;
        }
        const t = g.typeOf(as.value) orelse return g.fail(s, "unknown type", .{});
        const v = try g.target(as.target, t, s);
        try g.emitExprAs(as.value, kindOfType(v.ty).?);
        try g.set(v);
    }

    const Repeat = struct { elem: *Node, count: *Node };
    /// `[v] * n` (o `n * [v]`).
    fn repeatOfOne(n: *Node) ?Repeat {
        if (n.kind != .binary_op or n.data.binary_op.op != .mul) return null;
        const b = n.data.binary_op;
        if (b.left.kind == .list and b.left.data.list.elements.len == 1) return .{ .elem = b.left.data.list.elements[0], .count = b.right };
        if (b.right.kind == .list and b.right.data.list.elements.len == 1) return .{ .elem = b.right.data.list.elements[0], .count = b.left };
        return null;
    }

    fn emitBound(g: *Gen, b: ?*Node) Error!void {
        if (b) |x| {
            if (x.kind == .none_literal) return g.i64c(NOBOUND);
            try g.emitExprAs(x, .int);
        } else try g.i64c(NOBOUND);
    }

    fn emitAugAssign(g: *Gen, s: *Node) Error!void {
        const as = s.data.aug_assign;
        if (as.target_node) |tn| {
            if (tn.kind != .index) return g.fail(s, "augmented assignment to '{s}' is not supported in the browser playground yet", .{@tagName(tn.kind)});
            // xs[i] op= v: xs e i una vez.
            const ix = tn.data.index;
            const lt = g.typeOf(ix.target) orelse return g.fail(tn, "unknown target", .{});
            if (lt.kind != .list) return g.fail(tn, "item assignment on '{s}' is not supported in the browser playground yet", .{@tagName(lt.kind)});
            const ek = kindOfType(lt.elem.?) orelse return g.fail(tn, "unsupported list element", .{});
            const hl = try g.newLocal(.i32, lt);
            const il = try g.newLocal(.i64, try g.tInt());
            try g.emitExprAs(ix.target, .list);
            try g.set(hl);
            try g.emitExprAs(ix.index, .int);
            try g.set(il);
            try g.get(hl);
            try g.get(il);
            try g.get(hl);
            try g.get(il);
            try g.call(g.rt.list_get);
            try g.fromBits(ek);
            const vk = try g.kindOf(as.value);
            const rk = try g.arith(as.op, ek, vk, as.value, s);
            try g.coerce(rk, ek, s);
            try g.toBits(ek);
            try g.call(g.rt.list_set);
            return;
        }
        const v = g.lookup(as.target) orelse return g.fail(s, "name '{s}' is not defined", .{as.target});
        const vk = kindOfType(v.ty).?;
        try g.get(v);
        const rk = try g.arith(as.op, vk, try g.kindOf(as.value), as.value, s);
        try g.coerce(rk, vk, s);
        try g.set(v);
    }

    // ── for ───────────────────────────────────────────────────────────────
    fn emitFor(g: *Gen, s: *Node) Error!void {
        const f = s.data.for_stmt;
        if (f.orelse_body != null) return g.fail(s, "'for ... else' is not supported in the browser playground yet", .{});
        const Body = struct {
            g: *Gen,
            body: []*Node,
            fn run(c: @This(), cont: u32, brk: u32) Error!void {
                try c.g.loops.append(c.g.a, .{ .brk = brk, .cont = cont });
                try c.g.emitBody(c.body);
                _ = c.g.loops.pop();
            }
        };
        try g.emitLoop(f.var_name, f.iter, s, Body{ .g = g, .body = f.body });
    }

    /// Un bucle sobre `iter` con la variable `name`; `body.run(cont, brk)`
    /// emite el cuerpo (dentro del bloque de `continue`).
    fn emitLoop(g: *Gen, name: []const u8, iter: *Node, at: *Node, body: anytype) Error!void {
        // range(...)
        if (callName(iter)) |cn| {
            const c = iter.data.call;
            if (std.mem.eql(u8, cn, "range") and c.kwargs.len == 0 and c.args.len >= 1 and c.args.len <= 3) {
                const it = try g.tInt();
                const v = try g.target(name, it, at);
                const stop = try g.newLocal(.i64, it);
                const step_lit: ?i64 = if (c.args.len == 3) intLit(c.args[2]) else 1;
                const step = try g.newLocal(.i64, it);
                if (c.args.len == 1) {
                    try g.i64c(0);
                    try g.set(v);
                    try g.emitExprAs(c.args[0], .int);
                    try g.set(stop);
                } else {
                    try g.emitExprAs(c.args[0], .int);
                    try g.set(v);
                    try g.emitExprAs(c.args[1], .int);
                    try g.set(stop);
                }
                if (c.args.len == 3) {
                    try g.emitExprAs(c.args[2], .int);
                    try g.set(step);
                    if (step_lit == null or step_lit.? == 0) {
                        // Paso cero: ValueError, como Python.
                        try g.get(step);
                        try g.op(.i64_eqz);
                        try g.ifOpen(null);
                        try g.i64c(0);
                        try g.i64c(0);
                        try g.i64c(0);
                        try g.call(g.rt.range_len);
                        try g.op(.drop);
                        try g.close();
                    }
                } else {
                    try g.i64c(1);
                    try g.set(step);
                }
                // El contador propio (el `name` del usuario se puede reasignar
                // dentro sin cambiar el recorrido).
                const ctr = try g.newLocal(.i64, it);
                try g.get(v);
                try g.set(ctr);
                const brk = try g.blockOpen(.block);
                const head = try g.blockOpen(.loop);
                // Condición de fin según el signo del paso.
                try g.get(ctr);
                try g.get(stop);
                if (step_lit) |sl| {
                    try g.op(if (sl > 0) .i64_ge_s else .i64_le_s);
                } else {
                    try g.op(.i64_ge_s);
                    try g.get(ctr);
                    try g.get(stop);
                    try g.op(.i64_le_s);
                    try g.get(step);
                    try g.i64c(0);
                    try g.op(.i64_gt_s);
                    try g.op(.select);
                }
                try g.brIf(brk);
                try g.get(ctr);
                try g.set(v);
                const cont = try g.blockOpen(.block);
                try body.run(cont, brk);
                try g.close();
                try g.get(ctr);
                try g.get(step);
                try g.op(.i64_add);
                try g.set(ctr);
                try g.br(head);
                try g.close();
                try g.close();
                return;
            }
            if (std.mem.eql(u8, cn, "enumerate") and c.args.len >= 1 and c.args.len <= 2 and c.kwargs.len == 0) {
                const lt = g.typeOf(c.args[0]) orelse return g.fail(iter, "unknown iterable", .{});
                if (lt.kind != .list) return g.fail(iter, "enumerate() over '{s}' is not supported in the browser playground yet", .{@tagName(lt.kind)});
                const ek = kindOfType(lt.elem.?) orelse return g.fail(iter, "unsupported element", .{});
                const it = try g.tInt();
                const iv = try g.newLocal(.i64, it);
                const xv = try g.newLocal(vtOf(ek), lt.elem.?);
                try g.tuples.put(g.a, name, try g.a.dupe(Var, &.{ iv, xv }));
                return g.emitListLoop(c.args[0], if (c.args.len == 2) c.args[1] else null, xv, iv, body);
            }
            if (std.mem.eql(u8, cn, "zip") and c.args.len == 2 and c.kwargs.len == 0) {
                const at0 = g.typeOf(c.args[0]) orelse return g.fail(iter, "unknown iterable", .{});
                const at1 = g.typeOf(c.args[1]) orelse return g.fail(iter, "unknown iterable", .{});
                if (at0.kind != .list or at1.kind != .list) return g.fail(iter, "zip() over non-lists is not supported in the browser playground yet", .{});
                const k0 = kindOfType(at0.elem.?) orelse return g.fail(iter, "unsupported element", .{});
                const k1 = kindOfType(at1.elem.?) orelse return g.fail(iter, "unsupported element", .{});
                const x0 = try g.newLocal(vtOf(k0), at0.elem.?);
                const x1 = try g.newLocal(vtOf(k1), at1.elem.?);
                try g.tuples.put(g.a, name, try g.a.dupe(Var, &.{ x0, x1 }));
                const it = try g.tInt();
                const h0 = try g.newLocal(.i32, at0);
                const h1 = try g.newLocal(.i32, at1);
                const n = try g.newLocal(.i64, it);
                const i = try g.newLocal(.i64, it);
                try g.emitExprAs(c.args[0], .list);
                try g.set(h0);
                try g.emitExprAs(c.args[1], .list);
                try g.set(h1);
                try g.i64c(0);
                try g.set(i);
                const brk = try g.blockOpen(.block);
                const head = try g.blockOpen(.loop);
                // El más corto manda.
                try g.get(h0);
                try g.call(g.rt.list_len);
                try g.get(h1);
                try g.call(g.rt.list_len);
                try g.set(n);
                try g.get(n);
                try g.op(.i64_lt_s);
                try g.ifOpen(null);
                try g.get(h0);
                try g.call(g.rt.list_len);
                try g.set(n);
                try g.close();
                try g.get(i);
                try g.get(n);
                try g.op(.i64_ge_s);
                try g.brIf(brk);
                try g.get(h0);
                try g.get(i);
                try g.op(.i32_wrap_i64);
                try g.call(g.rt.list_at);
                try g.fromBits(k0);
                try g.set(x0);
                try g.get(h1);
                try g.get(i);
                try g.op(.i32_wrap_i64);
                try g.call(g.rt.list_at);
                try g.fromBits(k1);
                try g.set(x1);
                const cont = try g.blockOpen(.block);
                try body.run(cont, brk);
                try g.close();
                try g.get(i);
                try g.i64c(1);
                try g.op(.i64_add);
                try g.set(i);
                try g.br(head);
                try g.close();
                try g.close();
                return;
            }
        }
        const t = g.typeOf(iter) orelse return g.fail(iter, "unknown iterable", .{});
        switch (t.kind) {
            .list => {
                const ek = kindOfType(t.elem.?) orelse return g.fail(iter, "lists of '{s}' are not supported in the browser playground yet", .{@tagName(t.elem.?.kind)});
                _ = ek;
                const xv = try g.target(name, t.elem.?, at);
                return g.emitListLoop(iter, null, xv, null, body);
            },
            .string => {
                // Carácter a carácter.
                const it = try g.tInt();
                const xv = try g.target(name, t, at);
                const h = try g.newLocal(.i32, t);
                const n = try g.newLocal(.i64, it);
                const i = try g.newLocal(.i64, it);
                try g.emitExprAs(iter, .str);
                try g.set(h);
                try g.get(h);
                try g.call(g.rt.str_len);
                try g.set(n);
                try g.i64c(0);
                try g.set(i);
                const brk = try g.blockOpen(.block);
                const head = try g.blockOpen(.loop);
                try g.get(i);
                try g.get(n);
                try g.op(.i64_ge_s);
                try g.brIf(brk);
                try g.get(h);
                try g.get(i);
                try g.call(g.rt.str_at);
                try g.set(xv);
                const cont = try g.blockOpen(.block);
                try body.run(cont, brk);
                try g.close();
                try g.get(i);
                try g.i64c(1);
                try g.op(.i64_add);
                try g.set(i);
                try g.br(head);
                try g.close();
                try g.close();
            },
            else => return g.fail(iter, "iterating over '{s}' is not supported in the browser playground yet", .{@tagName(t.kind)}),
        }
    }

    /// Recorre una lista (su longitud se relee en cada vuelta, como Python):
    /// el elemento en `xv` y, si se pide, el índice en `iv` (desde `start`).
    fn emitListLoop(g: *Gen, list_node: *Node, start: ?*Node, xv: Var, iv: ?Var, body: anytype) Error!void {
        const lt = g.typeOf(list_node).?;
        const ek = kindOfType(lt.elem.?).?;
        const it = try g.tInt();
        const h = try g.newLocal(.i32, lt);
        const i = try g.newLocal(.i64, it);
        try g.emitExprAs(list_node, .list);
        try g.set(h);
        try g.i64c(0);
        try g.set(i);
        const brk = try g.blockOpen(.block);
        const head = try g.blockOpen(.loop);
        try g.get(i);
        try g.get(h);
        try g.call(g.rt.list_len);
        try g.op(.i64_ge_s);
        try g.brIf(brk);
        try g.get(h);
        try g.get(i);
        try g.op(.i32_wrap_i64);
        try g.call(g.rt.list_at);
        try g.fromBits(ek);
        try g.set(xv);
        if (iv) |ivv| {
            try g.get(i);
            if (start) |st| {
                try g.emitExprAs(st, .int);
                try g.op(.i64_add);
            }
            try g.set(ivv);
        }
        const cont = try g.blockOpen(.block);
        try body.run(cont, brk);
        try g.close();
        try g.get(i);
        try g.i64c(1);
        try g.op(.i64_add);
        try g.set(i);
        try g.br(head);
        try g.close();
        try g.close();
    }

    // ── Expresiones ───────────────────────────────────────────────────────
    fn emitCond(g: *Gen, n: *Node) Error!void {
        const k = try g.emitExprAny(n);
        try g.truthy(k, n);
    }
    /// De un valor de tipo `k` en la pila a un i32 verdadero/falso.
    fn truthy(g: *Gen, k: Kind, at: *Node) Error!void {
        switch (k) {
            .bool => {},
            .int => {
                try g.i64c(0);
                try g.op(.i64_ne);
            },
            .float => {
                try g.f64c(0);
                try g.op(.f64_ne);
            },
            .str => try g.call(g.rt.str_len),
            .list => {
                try g.call(g.rt.list_len);
                try g.i64c(0);
                try g.op(.i64_ne);
            },
            .none => {
                _ = at;
                try g.op(.drop);
                try g.i32c(0);
            },
        }
        if (k == .str) {
            try g.i64c(0);
            try g.op(.i64_ne);
        }
    }

    /// Emite `n` convertido al tipo `want`.
    fn emitExprAs(g: *Gen, n: *Node, want: Kind) Error!void {
        const k = try g.emitExprAny(n);
        try g.coerce(k, want, n);
    }
    fn coerce(g: *Gen, have: Kind, want: Kind, at: *Node) Error!void {
        if (have == want) return;
        switch (want) {
            .float => switch (have) {
                .int => try g.op(.f64_convert_i64_s),
                .bool => {
                    try g.op(.i64_extend_i32_u);
                    try g.op(.f64_convert_i64_s);
                },
                else => return g.fail(at, "cannot use '{s}' as a float here", .{@tagName(have)}),
            },
            .int => switch (have) {
                .bool => try g.op(.i64_extend_i32_u),
                else => return g.fail(at, "cannot use '{s}' as an int here", .{@tagName(have)}),
            },
            .bool => try g.truthy(have, at),
            .none => {
                if (vtOf(have) != .i32 or have != .none) {
                    try g.op(.drop);
                    try g.i32c(0);
                }
            },
            else => {
                // Textos y listas: None es la dirección 0.
                if (have == .none) return;
                return g.fail(at, "cannot use '{s}' as '{s}' here", .{ @tagName(have), @tagName(want) });
            },
        }
    }

    /// Emite `n` y devuelve de qué tipo quedó el valor en la pila.
    fn emitExprAny(g: *Gen, n: *Node) Error!Kind {
        switch (n.kind) {
            .int_literal => {
                const v = n.data.int_literal.value;
                if (v > std.math.maxInt(i64) or v < std.math.minInt(i64)) return g.fail(n, "integer literals beyond 64 bits are not supported in the browser playground", .{});
                try g.i64c(@intCast(v));
                return .int;
            },
            .float_literal => {
                try g.f64c(n.data.float_literal.value);
                return .float;
            },
            .bool_literal => {
                try g.i32c(@intFromBool(n.data.bool_literal.value));
                return .bool;
            },
            .none_literal => {
                try g.i32c(0);
                return .none;
            },
            .string_literal => {
                if (n.data.string_literal.is_bytes) return g.fail(n, "bytes are not supported in the browser playground yet", .{});
                try g.strLit(n.data.string_literal.value);
                return .str;
            },
            .identifier => {
                const name = n.data.identifier.name;
                if (g.lookup(name)) |v| {
                    try g.get(v);
                    return kindOfType(v.ty).?;
                }
                return g.fail(n, "name '{s}' is not available in the browser playground", .{name});
            },
            .binary_op => return g.emitBinary(n),
            .unary_op => {
                const u = n.data.unary_op;
                switch (u.op) {
                    .not => {
                        try g.emitCond(u.operand);
                        try g.op(.i32_eqz);
                        return .bool;
                    },
                    .neg => {
                        const k = try g.kindOf(u.operand);
                        if (k == .float) {
                            try g.emitExprAs(u.operand, .float);
                            try g.op(.f64_neg);
                            return .float;
                        }
                        try g.i64c(0);
                        try g.emitExprAs(u.operand, .int);
                        try g.call(g.h_sub);
                        return .int;
                    },
                    .bit_not => {
                        try g.emitExprAs(u.operand, .int);
                        try g.i64c(-1);
                        try g.op(.i64_xor);
                        return .int;
                    },
                    .pos => {
                        const k = try g.kindOf(u.operand);
                        try g.emitExprAs(u.operand, if (k == .float) .float else .int);
                        return if (k == .float) .float else .int;
                    },
                }
            },
            .chained_cmp => {
                // a < b < c: cada operando una vez, con corto circuito.
                const c = n.data.chained_cmp;
                const res = try g.newLocal(.i32, try g.tBool());
                try g.i32c(0);
                try g.set(res);
                const out = try g.blockOpen(.block);
                var prev_k = try g.emitExprAny(c.operands[0]);
                var prev = try g.newLocal(vtOf(prev_k), g.typeOf(c.operands[0]).?);
                try g.set(prev);
                for (c.ops, 0..) |o, i| {
                    const rn = c.operands[i + 1];
                    const rk = try g.emitExprAny(rn);
                    const cur = try g.newLocal(vtOf(rk), g.typeOf(rn).?);
                    try g.set(cur);
                    try g.get(prev);
                    try g.get(cur);
                    try g.compare(o, prev_k, rk, n);
                    try g.op(.i32_eqz);
                    try g.brIf(out);
                    prev = cur;
                    prev_k = rk;
                }
                try g.i32c(1);
                try g.set(res);
                try g.close();
                try g.get(res);
                return .bool;
            },
            .if_expr => {
                const e = n.data.if_expr;
                const k = try g.kindOf(n);
                try g.emitCond(e.cond);
                try g.ifOpen(vtOf(k));
                try g.emitExprAs(e.then_val, k);
                try g.op(.@"else");
                try g.emitExprAs(e.else_val, k);
                try g.close();
                return k;
            },
            .call => return g.emitCall(n),
            .index => {
                const ix = n.data.index;
                // La tupla de un `for i, x in enumerate(...)`.
                if (ix.target.kind == .identifier) if (g.tuples.get(ix.target.data.identifier.name)) |parts| {
                    const k = intLit(ix.index) orelse return g.fail(n, "tuple index must be a constant", .{});
                    if (k < 0 or k >= parts.len) return g.fail(n, "tuple index out of range", .{});
                    const v = parts[@intCast(k)];
                    try g.get(v);
                    return kindOfType(v.ty).?;
                };
                const t = g.typeOf(ix.target) orelse return g.fail(n, "unknown value", .{});
                switch (t.kind) {
                    .list => {
                        const ek = kindOfType(t.elem.?) orelse return g.fail(n, "unsupported element", .{});
                        try g.emitExprAs(ix.target, .list);
                        try g.emitExprAs(ix.index, .int);
                        try g.call(g.rt.list_get);
                        try g.fromBits(ek);
                        return ek;
                    },
                    .string => {
                        try g.emitExprAs(ix.target, .str);
                        try g.emitExprAs(ix.index, .int);
                        try g.call(g.rt.str_at);
                        return .str;
                    },
                    else => return g.fail(n, "indexing '{s}' is not supported in the browser playground yet", .{@tagName(t.kind)}),
                }
            },
            .slice => {
                const sl = n.data.slice;
                const t = g.typeOf(sl.target) orelse return g.fail(n, "unknown value", .{});
                if (t.kind != .list) return g.fail(n, "slicing '{s}' is not supported in the browser playground yet", .{@tagName(t.kind)});
                try g.emitExprAs(sl.target, .list);
                try g.emitBound(sl.lower);
                try g.emitBound(sl.upper);
                if (sl.step) |st| try g.emitExprAs(st, .int) else try g.i64c(1);
                try g.call(g.rt.list_slice);
                return .list;
            },
            .list => {
                const t = g.typeOf(n) orelse return g.fail(n, "unknown list", .{});
                const els = n.data.list.elements;
                const ek = if (t.elem) |e| kindOfType(e) orelse return g.fail(n, "lists of '{s}' are not supported in the browser playground yet", .{@tagName(e.kind)}) else Kind.int;
                const es: i32 = if (t.elem) |e| try g.esize(e, n) else 8;
                const h = try g.newLocal(.i32, t);
                try g.i32c(es);
                try g.i32c(0);
                try g.call(g.rt.list_new);
                try g.set(h);
                for (els) |e| {
                    try g.get(h);
                    try g.emitExprAs(e, ek);
                    try g.toBits(ek);
                    try g.call(g.rt.list_push);
                }
                try g.get(h);
                return .list;
            },
            .list_comp => {
                const t = g.typeOf(n) orelse return g.fail(n, "unknown comprehension", .{});
                if (t.kind != .list) return g.fail(n, "this comprehension is not supported in the browser playground yet (only list comprehensions)", .{});
                const ek = kindOfType(t.elem.?) orelse return g.fail(n, "lists of '{s}' are not supported in the browser playground yet", .{@tagName(t.elem.?.kind)});
                const h = try g.newLocal(.i32, t);
                try g.i32c(try g.esize(t.elem.?, n));
                try g.i32c(0);
                try g.call(g.rt.list_new);
                try g.set(h);
                const Sink = struct {
                    g: *Gen,
                    h: Var,
                    ek: Kind,
                    el: *Node,
                    fn run(c: @This()) Error!void {
                        try c.g.get(c.h);
                        try c.g.emitExprAs(c.el, c.ek);
                        try c.g.toBits(c.ek);
                        try c.g.call(c.g.rt.list_push);
                    }
                };
                try g.emitClauses(n.data.list_comp.clauses, 0, n, Sink{ .g = g, .h = h, .ek = ek, .el = n.data.list_comp.element });
                try g.get(h);
                return .list;
            },
            .fstring => {
                // Cada parte a texto y concatenar.
                const parts = n.data.fstring.parts;
                if (parts.len == 0) {
                    try g.strLit("");
                    return .str;
                }
                for (parts, 0..) |p, i| {
                    try g.emitToStr(p);
                    if (i > 0) try g.call(g.rt.str_concat);
                }
                return .str;
            },
            .member => return g.fail(n, "attribute access is not supported in the browser playground yet", .{}),
            else => return g.fail(n, "'{s}' expressions are not supported in the browser playground yet", .{@tagName(n.kind)}),
        }
    }

    fn strLit(g: *Gen, s: []const u8) Error!void {
        const at = try g.mod.addData(s);
        try g.i32c(@intCast(at));
        try g.i32c(@intCast(s.len));
        try g.call(g.rt.str_lit);
    }

    /// `str(x)` (o un campo de f-string, con su formato).
    fn emitToStr(g: *Gen, p: *Node) Error!void {
        if (p.kind == .string_literal and p.format_spec == null) {
            try g.strLit(p.data.string_literal.value);
            return;
        }
        const t = g.typeOf(p) orelse return g.fail(p, "unknown value", .{});
        const k = try g.emitExprAny(p);
        if (k == .str and p.format_spec == null) return;
        try g.toBits(k);
        try g.i32c(try g.printKind(t, p));
        if (p.format_spec) |sp| try g.strLit(sp) else try g.i32c(0);
        try g.call(g.rt.to_str);
    }

    // ── Operadores ────────────────────────────────────────────────────────
    fn emitBinary(g: *Gen, n: *Node) Error!Kind {
        const b = n.data.binary_op;
        switch (b.op) {
            .logic_and, .logic_or => {
                const k = try g.kindOf(n);
                const lk = try g.kindOf(b.left);
                const rk = try g.kindOf(b.right);
                if (k == .bool or lk != rk) {
                    // Como condición: el resultado es un bool.
                    try g.emitCond(b.left);
                    try g.ifOpen(.i32);
                    if (b.op == .logic_and) {
                        try g.emitCond(b.right);
                        try g.op(.@"else");
                        try g.i32c(0);
                    } else {
                        try g.i32c(1);
                        try g.op(.@"else");
                        try g.emitCond(b.right);
                    }
                    try g.close();
                    return .bool;
                }
                // `a or b` con valores del mismo tipo: devuelve uno de ellos.
                const tmp = try g.newLocal(vtOf(lk), g.typeOf(b.left).?);
                _ = try g.emitExprAny(b.left);
                try g.tee(tmp);
                try g.truthy(lk, n);
                try g.ifOpen(vtOf(lk));
                if (b.op == .logic_and) {
                    try g.emitExprAs(b.right, lk);
                    try g.op(.@"else");
                    try g.get(tmp);
                } else {
                    try g.get(tmp);
                    try g.op(.@"else");
                    try g.emitExprAs(b.right, lk);
                }
                try g.close();
                return lk;
            },
            .eq, .neq, .lt, .gt, .le, .ge => {
                const lk = try g.kindOf(b.left);
                const rk = try g.kindOf(b.right);
                const ck = cmpKind(lk, rk);
                try g.emitExprAs(b.left, ck);
                try g.emitExprAs(b.right, ck);
                try g.compare(b.op, ck, ck, n);
                return .bool;
            },
            .is, .is_not => {
                // `x is None` con textos y listas (None es 0).
                const lk = try g.kindOf(b.left);
                const rk = try g.kindOf(b.right);
                if (vtOf(lk) != .i32 or vtOf(rk) != .i32) return g.fail(n, "'is' is only supported with None in the browser playground", .{});
                _ = try g.emitExprAny(b.left);
                _ = try g.emitExprAny(b.right);
                try g.op(if (b.op == .is) .i32_eq else .i32_ne);
                return .bool;
            },
            .in, .not_in => {
                const t = g.typeOf(b.right) orelse return g.fail(n, "unknown container", .{});
                if (t.kind != .list) return g.fail(n, "'in' over '{s}' is not supported in the browser playground yet", .{@tagName(t.kind)});
                const ek = kindOfType(t.elem.?) orelse return g.fail(n, "unsupported element", .{});
                try g.emitExprAs(b.right, .list);
                try g.emitExprAs(b.left, ek);
                try g.toBits(ek);
                try g.i32c(try g.printKind(t.elem.?, n));
                try g.call(g.rt.list_index_of);
                try g.i64c(0);
                try g.op(if (b.op == .in) .i64_ge_s else .i64_lt_s);
                return .bool;
            },
            else => {},
        }
        const lk = try g.kindOf(b.left);
        const rk = try g.kindOf(b.right);
        // Textos y listas.
        if (lk == .str or rk == .str or lk == .list or rk == .list) {
            switch (b.op) {
                .add => {
                    if (lk != rk) return g.fail(n, "cannot add '{s}' and '{s}'", .{ @tagName(lk), @tagName(rk) });
                    try g.emitExprAs(b.left, lk);
                    try g.emitExprAs(b.right, rk);
                    try g.call(if (lk == .str) g.rt.str_concat else g.rt.list_concat);
                    return lk;
                },
                .mul => {
                    const seq_left = lk == .str or lk == .list;
                    const sk = if (seq_left) lk else rk;
                    try g.emitExprAs(if (seq_left) b.left else b.right, sk);
                    try g.emitExprAs(if (seq_left) b.right else b.left, .int);
                    try g.call(if (sk == .str) g.rt.str_repeat else g.rt.list_repeat);
                    return sk;
                },
                .mod => return g.fail(n, "'%' formatting is not supported in the browser playground yet; use an f-string", .{}),
                else => return g.fail(n, "operator '{s}' on '{s}' is not supported", .{ ast.binOpStr(b.op), @tagName(lk) }),
            }
        }
        _ = try g.emitExprAny(b.left);
        return g.arith(b.op, lk, rk, b.right, n);
    }

    fn cmpKind(a: Kind, b: Kind) Kind {
        if (a == .float or b == .float) return .float;
        if (a == .int or b == .int) return .int;
        return a;
    }

    /// Con `a` (de tipo `ak`) ya en la pila: emite `b` y la operación.
    fn arith(g: *Gen, o: ast.BinOp, ak0: Kind, bk: Kind, b: *Node, at: *Node) Error!Kind {
        var ak = ak0;
        if (ak == .bool) {
            try g.op(.i64_extend_i32_u);
            ak = .int;
        }
        const float = ak == .float or bk == .float or o == .div;
        if (float) {
            if (ak == .int) try g.op(.f64_convert_i64_s);
            try g.emitExprAs(b, .float);
            switch (o) {
                .add => try g.op(.f64_add),
                .sub => try g.op(.f64_sub),
                .mul => try g.op(.f64_mul),
                .div => {
                    try g.divCheck();
                    try g.op(.f64_div);
                },
                .floordiv => {
                    try g.divCheck();
                    try g.op(.f64_div);
                    try g.op(.f64_floor);
                },
                .mod => try g.call(g.rt.fmod),
                .pow => try g.call(g.rt.fpow),
                else => return g.fail(at, "operator '{s}' on floats is not supported", .{ast.binOpStr(o)}),
            }
            return .float;
        }
        if (bk != .int and bk != .bool) return g.fail(at, "unsupported operand types for '{s}'", .{ast.binOpStr(o)});
        // Divisor constante potencia de dos: desplazamiento y máscara (con el
        // redondeo hacia abajo de Python, que es el del desplazamiento
        // aritmético).
        if ((o == .floordiv or o == .mod) and intLit(b) != null) {
            const c = intLit(b).?;
            if (c > 0 and std.math.isPowerOfTwo(c)) {
                if (o == .floordiv) {
                    try g.i64c(@intCast(std.math.log2_int(u64, @intCast(c))));
                    try g.op(.i64_shr_s);
                } else {
                    try g.i64c(c - 1);
                    try g.op(.i64_and);
                }
                return .int;
            }
        }
        try g.emitExprAs(b, .int);
        switch (o) {
            .add => try g.call(g.h_add),
            .sub => try g.call(g.h_sub),
            .mul => try g.call(g.h_mul),
            .floordiv => try g.call(g.h_fdiv),
            .mod => try g.call(g.h_mod),
            .pow => {
                // `2 ** -1` es float en Python.
                if (intLit(b)) |e| if (e < 0) return g.fail(at, "negative integer exponents are not supported in the browser playground yet", .{});
                try g.call(g.rt.ipow);
            },
            .bit_and => try g.op(.i64_and),
            .bit_or => try g.op(.i64_or),
            .bit_xor => try g.op(.i64_xor),
            .bit_lshift => try g.op(.i64_shl),
            .bit_rshift => try g.op(.i64_shr_s),
            else => return g.fail(at, "operator '{s}' is not supported here", .{ast.binOpStr(o)}),
        }
        return .int;
    }
    /// Con el divisor f64 en la pila: ZeroDivisionError si es cero.
    fn divCheck(g: *Gen) Error!void {
        const tmp = try g.newLocal(.f64, try g.tFloat());
        try g.op(.local_tee);
        try g.uimm(tmp.idx);
        try g.f64c(0);
        try g.op(.f64_eq);
        try g.ifOpen(null);
        try g.call(g.rt.zerodiv);
        try g.close();
        try g.get(tmp);
    }

    /// Con los dos operandos (ya del tipo `k`) en la pila.
    fn compare(g: *Gen, o: ast.BinOp, ak: Kind, bk: Kind, at: *Node) Error!void {
        var k = ak;
        if (ak != bk) {
            // Operandos ya emitidos con tipos distintos (comparación
            // encadenada): solo int/float/bool se pueden mezclar.
            return g.fail(at, "comparing '{s}' with '{s}' is not supported in the browser playground yet", .{ @tagName(ak), @tagName(bk) });
        }
        if (k == .bool) {
            // i32: se comparan como enteros.
            try g.op(switch (o) {
                .eq => .i32_eq,
                .neq => .i32_ne,
                .lt => .i32_lt_s,
                .gt => .i32_gt_s,
                .le => .i32_le_s,
                .ge => .i32_ge_s,
                else => unreachable,
            });
            return;
        }
        if (k == .str) {
            if (o == .eq or o == .neq) {
                try g.call(g.rt.str_eq);
                if (o == .neq) try g.op(.i32_eqz);
                return;
            }
            try g.call(g.rt.str_cmp);
            try g.i32c(0);
            try g.op(switch (o) {
                .lt => .i32_lt_s,
                .gt => .i32_gt_s,
                .le => .i32_le_s,
                else => .i32_ge_s,
            });
            return;
        }
        if (k == .none or k == .list) {
            if (o != .eq and o != .neq) return g.fail(at, "ordering '{s}' values is not supported in the browser playground yet", .{@tagName(k)});
            if (k == .list) return g.fail(at, "comparing lists is not supported in the browser playground yet", .{});
            try g.op(if (o == .eq) .i32_eq else .i32_ne);
            return;
        }
        k = ak;
        try g.op(if (k == .float) switch (o) {
            .eq => .f64_eq,
            .neq => .f64_ne,
            .lt => .f64_lt,
            .gt => .f64_gt,
            .le => .f64_le,
            .ge => .f64_ge,
            else => unreachable,
        } else switch (o) {
            .eq => .i64_eq,
            .neq => .i64_ne,
            .lt => .i64_lt_s,
            .gt => .i64_gt_s,
            .le => .i64_le_s,
            .ge => .i64_ge_s,
            else => unreachable,
        });
    }

    // ── Comprensiones (y generadores dentro de sum/max/...) ───────────────
    /// Los bucles de las cláusulas desde la `i`; en el más interno (tras los
    /// filtros), `sink.run()`.
    fn emitClauses(g: *Gen, clauses: []ast.CompClause, i: usize, at: *Node, sink: anytype) Error!void {
        if (i == clauses.len) return sink.run();
        const cl = clauses[i];
        // Las variables de una comprensión son suyas: se tapa la de fuera y
        // se restaura al salir.
        const saved = g.vars.get(cl.var_name);
        const saved_top = g.at_top;
        g.at_top = false;
        _ = g.vars.remove(cl.var_name);
        defer {
            if (saved) |sv| g.vars.put(g.a, cl.var_name, sv) catch {} else _ = g.vars.remove(cl.var_name);
            g.at_top = saved_top;
        }
        const SinkT = @TypeOf(sink);
        const Inner = struct {
            g: *Gen,
            clauses: []ast.CompClause,
            i: usize,
            at: *Node,
            sink: SinkT,
            fn run(c: @This(), cont: u32, brk: u32) Error!void {
                _ = brk;
                if (c.clauses[c.i].cond) |cond| {
                    try c.g.emitCond(cond);
                    try c.g.op(.i32_eqz);
                    try c.g.brIf(cont);
                }
                try c.g.emitClauses(c.clauses, c.i + 1, c.at, c.sink);
            }
        };
        try g.emitLoop(cl.var_name, cl.iter, at, Inner{ .g = g, .clauses = clauses, .i = i, .at = at, .sink = sink });
    }

    // ── Llamadas ──────────────────────────────────────────────────────────
    fn emitCall(g: *Gen, n: *Node) Error!Kind {
        const c = n.data.call;
        if (c.star_args != null or c.star_kwargs != null) return g.fail(n, "*args in calls are not supported in the browser playground yet", .{});
        if (c.callee.kind == .member) return g.emitMethod(n);
        const name = callName(n) orelse return g.fail(n, "calling this kind of value is not supported in the browser playground yet", .{});
        // Una función del programa.
        if (g.fns.contains(name)) {
            const inst = g.instByName(name) orelse return g.fail(n, "unknown function '{s}'", .{name});
            if (c.kwargs.len != 0) return g.fail(n, "keyword arguments to your own functions are not supported in the browser playground yet", .{});
            if (c.args.len != inst.params.len) return g.fail(n, "calls with default arguments are not supported in the browser playground yet", .{});
            for (c.args, inst.params) |a, p| try g.emitExprAs(a, kindOfType(p.ty) orelse return g.fail(a, "unsupported argument type", .{}));
            try g.call(g.fns.get(name).?);
            const rk = kindOfType(inst.ret) orelse return g.fail(n, "unsupported return type", .{});
            if (rk == .none) {
                try g.i32c(0);
            }
            return rk;
        }
        return g.emitBuiltin(name, n);
    }

    fn instByName(g: *Gen, mangled: []const u8) ?mono.Instance {
        if (g.m.instanceNamed(mangled)) |inst| return inst.*;
        return null;
    }
    fn emitBuiltin(g: *Gen, name: []const u8, n: *Node) Error!Kind {
        const c = n.data.call;
        const eq = std.mem.eql;
        if (eq(u8, name, "print")) {
            var sep: ?*Node = null;
            var end: ?*Node = null;
            for (c.kwargs) |kw| {
                if (eq(u8, kw.name, "sep")) sep = kw.value else if (eq(u8, kw.name, "end")) end = kw.value else return g.fail(n, "print({s}=...) is not supported in the browser playground yet", .{kw.name});
            }
            for (c.args, 0..) |a, i| {
                if (i > 0) {
                    if (sep) |s| {
                        try g.emitExprAs(s, .str);
                        try g.call(g.rt.out_str);
                    } else try g.call(g.rt.out_sep);
                }
                // `print(sum(...))` con enteros: la suma en 128 bits.
                if (try g.emitWideSum(a)) continue;
                const t = g.typeOf(a) orelse return g.fail(a, "unknown value", .{});
                const k = try g.emitExprAny(a);
                if (k == .str) {
                    try g.call(g.rt.out_str);
                    continue;
                }
                try g.toBits(k);
                try g.i32c(try g.printKind(t, a));
                try g.call(g.rt.out);
            }
            if (end) |e| {
                try g.emitExprAs(e, .str);
                try g.call(g.rt.out_str);
            } else try g.call(g.rt.out_nl);
            try g.i32c(0);
            return .none;
        }
        if (eq(u8, name, "len") and c.args.len == 1) {
            const a = c.args[0];
            if (callName(a)) |an| if (eq(u8, an, "range") and a.data.call.args.len >= 1) {
                try g.rangeArgs(a);
                try g.call(g.rt.range_len);
                return .int;
            };
            const k = try g.emitExprAny(a);
            switch (k) {
                .str => try g.call(g.rt.str_len),
                .list => try g.call(g.rt.list_len),
                else => return g.fail(n, "len() of '{s}' is not supported", .{@tagName(k)}),
            }
            return .int;
        }
        if ((eq(u8, name, "int") or eq(u8, name, "float") or eq(u8, name, "str") or eq(u8, name, "bool")) and c.args.len == 1) {
            const a = c.args[0];
            const k = try g.kindOf(a);
            if (eq(u8, name, "str")) {
                try g.emitToStr(a);
                return .str;
            }
            if (eq(u8, name, "bool")) {
                try g.emitCond(a);
                return .bool;
            }
            if (eq(u8, name, "int")) {
                switch (k) {
                    .int => try g.emitExprAs(a, .int),
                    .bool => try g.emitExprAs(a, .int),
                    .float => {
                        try g.emitExprAs(a, .float);
                        try g.call(g.rt.float_to_int);
                    },
                    .str => {
                        try g.emitExprAs(a, .str);
                        try g.call(g.rt.parse_int);
                    },
                    else => return g.fail(n, "int() of '{s}' is not supported", .{@tagName(k)}),
                }
                return .int;
            }
            switch (k) {
                .int, .bool, .float => try g.emitExprAs(a, .float),
                .str => {
                    try g.emitExprAs(a, .str);
                    try g.call(g.rt.parse_float);
                },
                else => return g.fail(n, "float() of '{s}' is not supported", .{@tagName(k)}),
            }
            return .float;
        }
        if (eq(u8, name, "abs") and c.args.len == 1) {
            const k = try g.kindOf(c.args[0]);
            if (k == .float) {
                try g.emitExprAs(c.args[0], .float);
                try g.op(.f64_abs);
                return .float;
            }
            const tmp = try g.newLocal(.i64, try g.tInt());
            try g.emitExprAs(c.args[0], .int);
            try g.set(tmp);
            try g.i64c(0);
            try g.get(tmp);
            try g.call(g.h_sub);
            try g.get(tmp);
            try g.get(tmp);
            try g.i64c(0);
            try g.op(.i64_lt_s);
            try g.op(.select);
            return .int;
        }
        if ((eq(u8, name, "min") or eq(u8, name, "max")) and c.args.len >= 2 and c.kwargs.len == 0) {
            // min(a, b, ...): el primero de los extremos.
            const k = try g.kindOf(n);
            const best = try g.newLocal(vtOf(k), g.typeOf(n).?);
            try g.emitExprAs(c.args[0], k);
            try g.set(best);
            for (c.args[1..]) |a| {
                const x = try g.newLocal(vtOf(k), g.typeOf(n).?);
                try g.emitExprAs(a, k);
                try g.set(x);
                try g.get(x);
                try g.get(best);
                try g.compare(if (eq(u8, name, "max")) .gt else .lt, k, k, n);
                try g.ifOpen(null);
                try g.get(x);
                try g.set(best);
                try g.close();
            }
            try g.get(best);
            return k;
        }
        if ((eq(u8, name, "sum") or eq(u8, name, "min") or eq(u8, name, "max") or eq(u8, name, "any") or eq(u8, name, "all")) and c.args.len == 1) {
            return g.emitReduce(name, n);
        }
        if (eq(u8, name, "sorted") and c.args.len == 1) {
            const t = g.typeOf(c.args[0]) orelse return g.fail(n, "unknown iterable", .{});
            if (t.kind != .list) return g.fail(n, "sorted() of '{s}' is not supported in the browser playground yet", .{@tagName(t.kind)});
            var rev = false;
            for (c.kwargs) |kw| {
                if (eq(u8, kw.name, "reverse") and kw.value.kind == .bool_literal) rev = kw.value.data.bool_literal.value else return g.fail(n, "sorted({s}=...) is not supported in the browser playground yet", .{kw.name});
            }
            try g.emitExprAs(c.args[0], .list);
            try g.i64c(NOBOUND);
            try g.i64c(NOBOUND);
            try g.i64c(1);
            try g.call(g.rt.list_slice);
            const h = try g.newLocal(.i32, t);
            try g.tee(h);
            try g.i32c(try g.printKind(t.elem.?, n));
            try g.i32c(@intFromBool(rev));
            try g.call(g.rt.list_sort);
            try g.get(h);
            return .list;
        }
        if (eq(u8, name, "list") and c.args.len == 1) {
            const t = g.typeOf(c.args[0]) orelse return g.fail(n, "unknown iterable", .{});
            if (t.kind == .list) {
                try g.emitExprAs(c.args[0], .list);
                try g.i64c(NOBOUND);
                try g.i64c(NOBOUND);
                try g.i64c(1);
                try g.call(g.rt.list_slice);
                return .list;
            }
            // list(range(...)) y demás iterables: como una comprensión.
            const lt = g.typeOf(n) orelse return g.fail(n, "unknown list", .{});
            const ek = kindOfType(lt.elem.?) orelse return g.fail(n, "unsupported element", .{});
            const h = try g.newLocal(.i32, lt);
            try g.i32c(try g.esize(lt.elem.?, n));
            try g.i32c(0);
            try g.call(g.rt.list_new);
            try g.set(h);
            const tmpname = try std.fmt.allocPrint(g.a, "__list{d}", .{n.col * 100000 + n.line});
            const xv = try g.target(tmpname, lt.elem.?, n);
            const Sink = struct {
                g: *Gen,
                h: Var,
                xv: Var,
                ek: Kind,
                fn run(s: @This(), cont: u32, brk: u32) Error!void {
                    _ = cont;
                    _ = brk;
                    try s.g.get(s.h);
                    try s.g.get(s.xv);
                    try s.g.toBits(s.ek);
                    try s.g.call(s.g.rt.list_push);
                }
            };
            try g.emitLoop(tmpname, c.args[0], n, Sink{ .g = g, .h = h, .xv = xv, .ek = ek });
            try g.get(h);
            return .list;
        }
        if (c.callee.kind == .identifier) {
            const mn = c.callee.data.identifier.name;
            // math.sqrt & co. llegan como llamadas por nombre tras desazucarar.
            const f: ?u32 = if (eq(u8, mn, "sqrt")) null else if (eq(u8, mn, "sin")) g.rt.fsin else if (eq(u8, mn, "cos")) g.rt.fcos else if (eq(u8, mn, "exp")) g.rt.fexp else if (eq(u8, mn, "log")) g.rt.flog else null;
            if (eq(u8, mn, "sqrt") and c.args.len == 1) {
                try g.emitExprAs(c.args[0], .float);
                try g.op(.f64_sqrt);
                return .float;
            }
            if (f) |fi| if (c.args.len == 1) {
                try g.emitExprAs(c.args[0], .float);
                try g.call(fi);
                return .float;
            };
        }
        return g.fail(n, "'{s}()' is not available in the browser playground yet", .{name});
    }

    fn rangeArgs(g: *Gen, r: *Node) Error!void {
        const a = r.data.call.args;
        if (a.len == 1) {
            try g.i64c(0);
            try g.emitExprAs(a[0], .int);
            try g.i64c(1);
        } else {
            try g.emitExprAs(a[0], .int);
            try g.emitExprAs(a[1], .int);
            if (a.len == 3) try g.emitExprAs(a[2], .int) else try g.i64c(1);
        }
    }

    /// `sum/min/max/any/all(iterable)` sin materializar el iterable: un
    /// bucle que acumula. `max(xs, key=f)` también.
    fn emitReduce(g: *Gen, name: []const u8, n: *Node) Error!Kind {
        const c = n.data.call;
        const eq = std.mem.eql;
        const arg = c.args[0];
        var key: ?*Node = null;
        var default: ?*Node = null;
        for (c.kwargs) |kw| {
            if (eq(u8, kw.name, "key")) key = kw.value else if (eq(u8, kw.name, "default")) default = kw.value else return g.fail(n, "{s}({s}=...) is not supported in the browser playground yet", .{ name, kw.name });
        }
        const rk = try g.kindOf(n);
        // El valor de cada vuelta: la expresión de la comprensión o la
        // variable del bucle.
        const is_comp = arg.kind == .list_comp;
        const elem_t: *Type = blk: {
            if (is_comp) break :blk g.typeOf(arg.data.list_comp.element) orelse return g.fail(arg, "unknown element", .{});
            if (callName(arg)) |an| if (eq(u8, an, "range")) break :blk try g.tInt();
            const t = g.typeOf(arg) orelse return g.fail(arg, "unknown iterable", .{});
            if (t.kind == .list) break :blk t.elem.?;
            return g.fail(arg, "{s}() over '{s}' is not supported in the browser playground yet", .{ name, @tagName(t.kind) });
        };
        const ek = kindOfType(elem_t) orelse return g.fail(arg, "unsupported element", .{});
        const is_sum = eq(u8, name, "sum");
        const is_any = eq(u8, name, "any");
        const is_all = eq(u8, name, "all");
        const acc_k: Kind = if (is_any or is_all) .bool else rk;
        const acc = try g.newLocal(vtOf(acc_k), g.typeOf(n).?);
        const have = try g.newLocal(.i32, try g.tBool());
        var key_best: ?Var = null;
        var key_k: Kind = .int;
        var key_inst: ?mono.Instance = null;
        if (key) |kf0| {
            // `desugar` wraps `key=f` in `lambda __zy_ca: f(__zy_ca)`: unwrap
            // single-argument forwarding lambdas back to `f`.
            var kf = kf0;
            if (kf.kind == .lambda_expr) {
                const le = kf.data.lambda_expr;
                if (le.params.len == 1 and le.body.kind == .call) {
                    const bc = le.body.data.call;
                    if (bc.callee.kind == .identifier and bc.args.len == 1 and bc.kwargs.len == 0 and
                        bc.args[0].kind == .identifier and eq(u8, bc.args[0].data.identifier.name, le.params[0].name))
                    {
                        kf = bc.callee;
                    }
                }
            }
            if (kf.kind != .identifier) return g.fail(kf, "key= must be one of your functions in the browser playground", .{});
            const kname = kf.target orelse kf.data.identifier.name;
            if (g.fns.contains(kname)) {
                key_inst = g.instByName(kname);
            } else {
                for (g.m.instances.items) |inst| {
                    if (std.mem.eql(u8, inst.base_name, kf.data.identifier.name) and inst.params.len == 1 and
                        kindOfType(inst.params[0].ty) == ek and g.fns.contains(inst.mangled_name))
                    {
                        key_inst = inst;
                        break;
                    }
                }
            }
            if (key_inst == null) return g.fail(kf, "key= must be one of your functions in the browser playground", .{});
            key_k = kindOfType(key_inst.?.ret) orelse return g.fail(kf, "unsupported key type", .{});
            key_best = try g.newLocal(vtOf(key_k), key_inst.?.ret);
        }
        // Inicial.
        if (is_sum) {
            if (acc_k == .float) try g.f64c(0) else try g.i64c(0);
            try g.set(acc);
        } else if (is_any) {
            try g.i32c(0);
            try g.set(acc);
        } else if (is_all) {
            try g.i32c(1);
            try g.set(acc);
        }
        try g.i32c(0);
        try g.set(have);
        const done = try g.blockOpen(.block);
        const Sink = struct {
            g: *Gen,
            name: []const u8,
            acc: Var,
            acc_k: Kind,
            have: Var,
            ek: Kind,
            el: ?*Node,
            xv: ?Var,
            key_best: ?Var,
            key_k: Kind,
            key_fn: u32,
            done: u32,
            at: *Node,
            fn value(s: @This()) Error!void {
                if (s.el) |e| try s.g.emitExprAs(e, s.ek) else try s.g.get(s.xv.?);
            }
            fn run(s: @This()) Error!void {
                const gg = s.g;
                const eqs = std.mem.eql;
                if (eqs(u8, s.name, "sum")) {
                    try gg.get(s.acc);
                    try s.value();
                    try gg.coerce(s.ek, s.acc_k, s.at);
                    if (s.acc_k == .float) try gg.op(.f64_add) else try gg.call(gg.h_add);
                    try gg.set(s.acc);
                    return;
                }
                if (eqs(u8, s.name, "any") or eqs(u8, s.name, "all")) {
                    try s.value();
                    try gg.truthy(s.ek, s.at);
                    if (eqs(u8, s.name, "all")) try gg.op(.i32_eqz);
                    try gg.ifOpen(null);
                    try gg.i32c(@intFromBool(eqs(u8, s.name, "any")));
                    try gg.set(s.acc);
                    try gg.br(s.done);
                    try gg.close();
                    return;
                }
                // min / max (con key opcional): el primero de los extremos.
                const is_max = eqs(u8, s.name, "max");
                const x = try gg.newLocal(vtOf(s.ek), s.acc.ty);
                try s.value();
                try gg.set(x);
                if (s.key_best) |kb| {
                    const kv = try gg.newLocal(vtOf(s.key_k), kb.ty);
                    try gg.get(x);
                    try gg.call(s.key_fn);
                    try gg.set(kv);
                    try gg.get(s.have);
                    try gg.op(.i32_eqz);
                    try gg.get(kv);
                    try gg.get(kb);
                    try gg.compare(if (is_max) .gt else .lt, s.key_k, s.key_k, s.at);
                    try gg.op(.i32_or);
                    try gg.ifOpen(null);
                    try gg.get(kv);
                    try gg.set(kb);
                    try gg.get(x);
                    try gg.coerce(s.ek, s.acc_k, s.at);
                    try gg.set(s.acc);
                    try gg.i32c(1);
                    try gg.set(s.have);
                    try gg.close();
                    return;
                }
                try gg.get(s.have);
                try gg.op(.i32_eqz);
                try gg.get(x);
                try gg.get(s.acc);
                try gg.compare(if (is_max) .gt else .lt, s.ek, s.acc_k, s.at);
                try gg.op(.i32_or);
                try gg.ifOpen(null);
                try gg.get(x);
                try gg.set(s.acc);
                try gg.i32c(1);
                try gg.set(s.have);
                try gg.close();
            }
        };
        if (is_comp) {
            const lc = arg.data.list_comp;
            try g.emitClauses(lc.clauses, 0, arg, Sink{ .g = g, .name = name, .acc = acc, .acc_k = acc_k, .have = have, .ek = ek, .el = lc.element, .xv = null, .key_best = key_best, .key_k = key_k, .key_fn = if (key_inst) |ki| g.fns.get(ki.mangled_name).? else 0, .done = done, .at = n });
        } else {
            const tmpname = try std.fmt.allocPrint(g.a, "__red{d}_{d}", .{ n.line, n.col });
            const saved_top = g.at_top;
            g.at_top = false;
            defer g.at_top = saved_top;
            const xv = try g.target(tmpname, elem_t, n);
            const Adapter = struct {
                s: Sink,
                fn run(a: @This(), cont: u32, brk: u32) Error!void {
                    _ = cont;
                    _ = brk;
                    try a.s.run();
                }
            };
            try g.emitLoop(tmpname, arg, n, Adapter{ .s = Sink{ .g = g, .name = name, .acc = acc, .acc_k = acc_k, .have = have, .ek = ek, .el = null, .xv = xv, .key_best = key_best, .key_k = key_k, .key_fn = if (key_inst) |ki| g.fns.get(ki.mangled_name).? else 0, .done = done, .at = n } });
        }
        try g.close();
        // min/max de nada: ValueError (o el `default=`).
        if (!is_sum and !is_any and !is_all) {
            try g.get(have);
            try g.op(.i32_eqz);
            try g.ifOpen(null);
            if (default) |d| {
                try g.emitExprAs(d, acc_k);
                try g.set(acc);
            } else {
                try g.strLit(if (eq(u8, name, "max")) "max() iterable argument is empty" else "min() iterable argument is empty");
                try g.call(g.rt.assert_fail);
            }
            try g.close();
        }
        try g.get(acc);
        return acc_k;
    }

    /// `print(sum(<ints>))`: acumula en 128 bits y lo imprime el runtime
    /// (la suma de mil millones de cuadrados pasa de 64 bits).
    fn emitWideSum(g: *Gen, a: *Node) Error!bool {
        const cn = callName(a) orelse return false;
        if (!std.mem.eql(u8, cn, "sum") or a.data.call.args.len != 1 or a.data.call.kwargs.len != 0) return false;
        const arg = a.data.call.args[0];
        const rt = g.typeOf(a) orelse return false;
        if (rt.kind != .int) return false;
        const it = try g.tInt();
        const hi = try g.newLocal(.i64, it);
        const lo = try g.newLocal(.i64, it);
        const x = try g.newLocal(.i64, it);
        try g.i64c(0);
        try g.set(hi);
        try g.i64c(0);
        try g.set(lo);
        const Sink = struct {
            g: *Gen,
            hi: Var,
            lo: Var,
            x: Var,
            el: ?*Node,
            xv: ?Var,
            at: *Node,
            fn run(s: @This()) Error!void {
                const gg = s.g;
                if (s.el) |e| try gg.emitExprAs(e, .int) else {
                    try gg.get(s.xv.?);
                    try gg.coerce(kindOfType(s.xv.?.ty).?, .int, s.at);
                }
                try gg.set(s.x);
                // lo' = lo + x; hi' = hi + (x >> 63) + (lo' <u lo)
                try gg.get(s.hi);
                try gg.get(s.x);
                try gg.i64c(63);
                try gg.op(.i64_shr_s);
                try gg.op(.i64_add);
                try gg.get(s.lo);
                try gg.get(s.x);
                try gg.op(.i64_add);
                // (pila: hi+sx, lo')
                const nl = try gg.newLocal(.i64, s.x.ty);
                try gg.op(.local_tee);
                try gg.uimm(nl.idx);
                try gg.get(s.lo);
                try gg.op(.i64_lt_u);
                try gg.op(.i64_extend_i32_u);
                try gg.op(.i64_add);
                try gg.set(s.hi);
                try gg.get(nl);
                try gg.set(s.lo);
            }
        };
        if (arg.kind == .list_comp) {
            const lc = arg.data.list_comp;
            const ek = kindOfType(g.typeOf(lc.element) orelse return false) orelse return false;
            if (ek != .int and ek != .bool) return false;
            try g.emitClauses(lc.clauses, 0, arg, Sink{ .g = g, .hi = hi, .lo = lo, .x = x, .el = lc.element, .xv = null, .at = a });
        } else {
            const t = g.typeOf(arg) orelse return false;
            const is_range = if (callName(arg)) |an| std.mem.eql(u8, an, "range") else false;
            if (!is_range and !(t.kind == .list and t.elem != null and (t.elem.?.kind == .int or t.elem.?.kind == .bool))) return false;
            const tmpname = try std.fmt.allocPrint(g.a, "__wsum{d}_{d}", .{ a.line, a.col });
            const saved_top = g.at_top;
            g.at_top = false;
            defer g.at_top = saved_top;
            const xv = try g.target(tmpname, if (is_range) it else t.elem.?, a);
            const Adapter = struct {
                s: Sink,
                fn run(ad: @This(), cont: u32, brk: u32) Error!void {
                    _ = cont;
                    _ = brk;
                    try ad.s.run();
                }
            };
            try g.emitLoop(tmpname, arg, a, Adapter{ .s = Sink{ .g = g, .hi = hi, .lo = lo, .x = x, .el = null, .xv = xv, .at = a } });
        }
        try g.get(hi);
        try g.get(lo);
        try g.call(g.rt.out_i128);
        return true;
    }

    // ── Métodos ───────────────────────────────────────────────────────────
    fn emitMethod(g: *Gen, n: *Node) Error!Kind {
        const c = n.data.call;
        const mem = c.callee.data.member;
        const recv = mem.target;
        const eq = std.mem.eql;
        // `math.sqrt(x)` y compañía.
        if (recv.kind == .identifier and eq(u8, recv.data.identifier.name, "math") and c.args.len == 1) {
            if (eq(u8, mem.name, "sqrt")) {
                try g.emitExprAs(c.args[0], .float);
                try g.op(.f64_sqrt);
                return .float;
            }
            if (eq(u8, mem.name, "floor") or eq(u8, mem.name, "ceil")) {
                try g.emitExprAs(c.args[0], .float);
                try g.op(if (eq(u8, mem.name, "floor")) .f64_floor else .f64_ceil);
                try g.call(g.rt.float_to_int);
                return .int;
            }
            const f: ?u32 = if (eq(u8, mem.name, "sin")) g.rt.fsin else if (eq(u8, mem.name, "cos")) g.rt.fcos else if (eq(u8, mem.name, "exp")) g.rt.fexp else if (eq(u8, mem.name, "log")) g.rt.flog else null;
            if (f) |fi| {
                try g.emitExprAs(c.args[0], .float);
                try g.call(fi);
                return .float;
            }
        }
        const t = g.typeOf(recv) orelse return g.fail(n, "unknown receiver", .{});
        switch (t.kind) {
            .list => {
                const ek = kindOfType(t.elem.?) orelse return g.fail(n, "unsupported element", .{});
                if (eq(u8, mem.name, "append") and c.args.len == 1) {
                    try g.emitExprAs(recv, .list);
                    try g.emitExprAs(c.args[0], ek);
                    try g.toBits(ek);
                    try g.call(g.rt.list_push);
                    try g.i32c(0);
                    return .none;
                }
                if (eq(u8, mem.name, "pop") and c.args.len == 0) {
                    try g.emitExprAs(recv, .list);
                    try g.call(g.rt.list_pop);
                    try g.fromBits(ek);
                    return ek;
                }
                if (eq(u8, mem.name, "reverse") and c.args.len == 0) {
                    try g.emitExprAs(recv, .list);
                    try g.call(g.rt.list_reverse);
                    try g.i32c(0);
                    return .none;
                }
                if (eq(u8, mem.name, "sort") and c.args.len == 0) {
                    var rev = false;
                    for (c.kwargs) |kw| {
                        if (eq(u8, kw.name, "reverse") and kw.value.kind == .bool_literal) rev = kw.value.data.bool_literal.value else return g.fail(n, "sort({s}=...) is not supported in the browser playground yet", .{kw.name});
                    }
                    try g.emitExprAs(recv, .list);
                    try g.i32c(try g.printKind(t.elem.?, n));
                    try g.i32c(@intFromBool(rev));
                    try g.call(g.rt.list_sort);
                    try g.i32c(0);
                    return .none;
                }
                if (eq(u8, mem.name, "index") and c.args.len == 1) {
                    try g.emitExprAs(recv, .list);
                    try g.emitExprAs(c.args[0], ek);
                    try g.toBits(ek);
                    try g.i32c(try g.printKind(t.elem.?, n));
                    try g.call(g.rt.list_index_of);
                    const r = try g.newLocal(.i64, try g.tInt());
                    try g.tee(r);
                    try g.i64c(0);
                    try g.op(.i64_lt_s);
                    try g.ifOpen(null);
                    try g.strLit("list.index(x): x not in list");
                    try g.call(g.rt.assert_fail);
                    try g.close();
                    try g.get(r);
                    return .int;
                }
            },
            .string => {
                if ((eq(u8, mem.name, "upper") or eq(u8, mem.name, "lower")) and c.args.len == 0) {
                    try g.emitExprAs(recv, .str);
                    try g.call(if (eq(u8, mem.name, "upper")) g.rt.str_upper else g.rt.str_lower);
                    return .str;
                }
                if (eq(u8, mem.name, "join") and c.args.len == 1) {
                    const at = g.typeOf(c.args[0]) orelse return g.fail(n, "unknown iterable", .{});
                    if (at.kind != .list or at.elem.?.kind != .string) return g.fail(n, "join() needs a list of strings in the browser playground", .{});
                    try g.emitExprAs(recv, .str);
                    try g.emitExprAs(c.args[0], .list);
                    try g.call(g.rt.str_join);
                    return .str;
                }
            },
            else => {},
        }
        return g.fail(n, "the method '{s}' is not available in the browser playground yet", .{mem.name});
    }
};

fn callName(n: *Node) ?[]const u8 {
    if (n.kind != .call) return null;
    const c = n.data.call;
    if (c.callee.kind != .identifier) return null;
    return c.callee.data.identifier.name;
}

fn intLit(n: *Node) ?i64 {
    if (n.kind == .int_literal) {
        const v = n.data.int_literal.value;
        if (v > std.math.maxInt(i64) or v < std.math.minInt(i64)) return null;
        return @intCast(v);
    }
    if (n.kind == .unary_op and n.data.unary_op.op == .neg) {
        const x = intLit(n.data.unary_op.operand) orelse return null;
        return -x;
    }
    return null;
}
