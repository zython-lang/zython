//! Un módulo WebAssembly en binario, armado a mano: lo usa el backend propio
//! del playground (`gen.zig`), que traduce el AST tipado de Zython a wasm
//! sin pasar por Zig. Solo lo que ese backend necesita: tipos de función,
//! importaciones de funciones y de la memoria, funciones con locales,
//! exportaciones y el código de cada cuerpo.
const std = @import("std");

pub const ValType = enum(u8) {
    i32 = 0x7f,
    i64 = 0x7e,
    f32 = 0x7d,
    f64 = 0x7c,
};

/// Los códigos de operación que emite el backend.
pub const Op = enum(u8) {
    @"unreachable" = 0x00,
    nop = 0x01,
    block = 0x02,
    loop = 0x03,
    @"if" = 0x04,
    @"else" = 0x05,
    end = 0x0b,
    br = 0x0c,
    br_if = 0x0d,
    @"return" = 0x0f,
    call = 0x10,
    drop = 0x1a,
    select = 0x1b,
    local_get = 0x20,
    local_set = 0x21,
    local_tee = 0x22,
    global_get = 0x23,
    global_set = 0x24,
    i32_load = 0x28,
    i64_load = 0x29,
    f64_load = 0x2b,
    i32_load8_u = 0x2d,
    i32_store = 0x36,
    i64_store = 0x37,
    f64_store = 0x39,
    i32_store8 = 0x3a,
    i32_const = 0x41,
    i64_const = 0x42,
    f64_const = 0x44,
    i32_eqz = 0x45,
    i32_eq = 0x46,
    i32_ne = 0x47,
    i32_lt_s = 0x48,
    i32_gt_s = 0x4a,
    i32_le_s = 0x4c,
    i32_ge_s = 0x4e,
    i64_eqz = 0x50,
    i64_eq = 0x51,
    i64_ne = 0x52,
    i64_lt_s = 0x53,
    i64_lt_u = 0x54,
    i64_gt_s = 0x55,
    i64_le_s = 0x57,
    i64_ge_s = 0x59,
    f64_eq = 0x61,
    f64_ne = 0x62,
    f64_lt = 0x63,
    f64_gt = 0x64,
    f64_le = 0x65,
    f64_ge = 0x66,
    i32_add = 0x6a,
    i32_sub = 0x6b,
    i32_mul = 0x6c,
    i32_and = 0x71,
    i32_or = 0x72,
    i32_xor = 0x73,
    i64_clz = 0x79,
    i64_add = 0x7c,
    i64_sub = 0x7d,
    i64_mul = 0x7e,
    i64_div_s = 0x7f,
    i64_div_u = 0x80,
    i64_rem_s = 0x81,
    i64_rem_u = 0x82,
    i64_and = 0x83,
    i64_or = 0x84,
    i64_xor = 0x85,
    i64_shl = 0x86,
    i64_shr_s = 0x87,
    i64_shr_u = 0x88,
    f64_abs = 0x99,
    f64_neg = 0x9a,
    f64_ceil = 0x9b,
    f64_floor = 0x9c,
    f64_trunc = 0x9d,
    f64_nearest = 0x9e,
    f64_sqrt = 0x9f,
    f64_add = 0xa0,
    f64_sub = 0xa1,
    f64_mul = 0xa2,
    f64_div = 0xa3,
    f64_min = 0xa4,
    f64_max = 0xa5,
    i32_wrap_i64 = 0xa7,
    i64_trunc_f64_s = 0xb0,
    i64_extend_i32_s = 0xac,
    i64_extend_i32_u = 0xad,
    f64_convert_i64_s = 0xb9,
    i64_reinterpret_f64 = 0xbd,
    f64_reinterpret_i64 = 0xbf,
};

/// El tipo de bloque vacío (`block`/`loop`/`if` sin resultado).
pub const block_void: u8 = 0x40;

pub fn uleb(out: *std.ArrayList(u8), a: std.mem.Allocator, v0: u64) !void {
    var v = v0;
    while (true) {
        const b: u8 = @intCast(v & 0x7f);
        v >>= 7;
        if (v == 0) {
            try out.append(a, b);
            return;
        }
        try out.append(a, b | 0x80);
    }
}

pub fn sleb(out: *std.ArrayList(u8), a: std.mem.Allocator, v0: i64) !void {
    var v = v0;
    while (true) {
        const b: u8 = @intCast(v & 0x7f);
        v >>= 7;
        const done = (v == 0 and b & 0x40 == 0) or (v == -1 and b & 0x40 != 0);
        if (done) {
            try out.append(a, b);
            return;
        }
        try out.append(a, b | 0x80);
    }
}

pub const FuncType = struct {
    params: []const ValType,
    results: []const ValType,
    fn eql(x: FuncType, y: FuncType) bool {
        return std.mem.eql(ValType, x.params, y.params) and std.mem.eql(ValType, x.results, y.results);
    }
};

pub const Import = struct { module: []const u8, name: []const u8, type_idx: u32 };

pub const Func = struct {
    type_idx: u32,
    /// Los locales además de los parámetros.
    locals: std.ArrayList(ValType) = .empty,
    code: std.ArrayList(u8) = .empty,
    export_name: ?[]const u8 = null,
};

pub const Module = struct {
    a: std.mem.Allocator,
    types: std.ArrayList(FuncType) = .empty,
    imports: std.ArrayList(Import) = .empty,
    funcs: std.ArrayList(Func) = .empty,
    /// Datos constantes (textos literales) en la memoria importada, desde
    /// `data_base`.
    data: std.ArrayList(u8) = .empty,
    data_base: u32 = 0,
    /// Importa la memoria `env.memory` (la del runtime del playground).
    import_memory: bool = true,
    /// Globales mutables, a cero (las variables del nivel de módulo).
    globals: std.ArrayList(ValType) = .empty,

    pub fn init(a: std.mem.Allocator) Module {
        return .{ .a = a };
    }

    pub fn typeIdx(m: *Module, t: FuncType) !u32 {
        for (m.types.items, 0..) |x, i| if (x.eql(t)) return @intCast(i);
        try m.types.append(m.a, .{ .params = try m.a.dupe(ValType, t.params), .results = try m.a.dupe(ValType, t.results) });
        return @intCast(m.types.items.len - 1);
    }

    /// Una función importada; su índice (las importadas van primero).
    /// Todas se importan antes de añadir ninguna función propia.
    pub fn importFunc(m: *Module, module: []const u8, name: []const u8, t: FuncType) !u32 {
        std.debug.assert(m.funcs.items.len == 0);
        try m.imports.append(m.a, .{ .module = module, .name = name, .type_idx = try m.typeIdx(t) });
        return @intCast(m.imports.items.len - 1);
    }

    /// Una función propia (vacía); su índice global.
    pub fn addFunc(m: *Module, t: FuncType) !u32 {
        try m.funcs.append(m.a, .{ .type_idx = try m.typeIdx(t) });
        return @intCast(m.imports.items.len + m.funcs.items.len - 1);
    }

    pub fn addGlobal(m: *Module, t: ValType) !u32 {
        try m.globals.append(m.a, t);
        return @intCast(m.globals.items.len - 1);
    }

    pub fn func(m: *Module, idx: u32) *Func {
        return &m.funcs.items[idx - m.imports.items.len];
    }

    /// Un texto constante en la memoria: su dirección.
    pub fn addData(m: *Module, bytes: []const u8) !u32 {
        // Alineado a 8 para que el runtime pueda leerlo como quiera.
        while (m.data.items.len % 8 != 0) try m.data.append(m.a, 0);
        const at: u32 = m.data_base + @as(u32, @intCast(m.data.items.len));
        try m.data.appendSlice(m.a, bytes);
        return at;
    }

    fn section(out: *std.ArrayList(u8), a: std.mem.Allocator, id: u8, body: []const u8) !void {
        try out.append(a, id);
        try uleb(out, a, body.len);
        try out.appendSlice(a, body);
    }
    fn putName(out: *std.ArrayList(u8), a: std.mem.Allocator, s: []const u8) !void {
        try uleb(out, a, s.len);
        try out.appendSlice(a, s);
    }

    pub fn encode(m: *Module) ![]u8 {
        const a = m.a;
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(a, &.{ 0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00 });
        var s: std.ArrayList(u8) = .empty;

        // Tipos.
        try uleb(&s, a, m.types.items.len);
        for (m.types.items) |t| {
            try s.append(a, 0x60);
            try uleb(&s, a, t.params.len);
            for (t.params) |p| try s.append(a, @intFromEnum(p));
            try uleb(&s, a, t.results.len);
            for (t.results) |r| try s.append(a, @intFromEnum(r));
        }
        try section(&out, a, 1, s.items);

        // Importaciones (funciones y la memoria).
        s.clearRetainingCapacity();
        try uleb(&s, a, m.imports.items.len + @intFromBool(m.import_memory));
        for (m.imports.items) |im| {
            try putName(&s, a, im.module);
            try putName(&s, a, im.name);
            try s.append(a, 0x00);
            try uleb(&s, a, im.type_idx);
        }
        if (m.import_memory) {
            try putName(&s, a, "env");
            try putName(&s, a, "memory");
            try s.append(a, 0x02);
            try s.append(a, 0x00);
            try uleb(&s, a, 1);
        }
        try section(&out, a, 2, s.items);

        // Funciones.
        s.clearRetainingCapacity();
        try uleb(&s, a, m.funcs.items.len);
        for (m.funcs.items) |f| try uleb(&s, a, f.type_idx);
        try section(&out, a, 3, s.items);

        // Globales.
        if (m.globals.items.len > 0) {
            s.clearRetainingCapacity();
            try uleb(&s, a, m.globals.items.len);
            for (m.globals.items) |g| {
                try s.append(a, @intFromEnum(g));
                try s.append(a, 0x01);
                switch (g) {
                    .i32 => {
                        try s.append(a, @intFromEnum(Op.i32_const));
                        try s.append(a, 0);
                    },
                    .i64 => {
                        try s.append(a, @intFromEnum(Op.i64_const));
                        try s.append(a, 0);
                    },
                    .f64 => {
                        try s.append(a, @intFromEnum(Op.f64_const));
                        try s.appendSlice(a, &[_]u8{0} ** 8);
                    },
                    .f32 => {
                        try s.append(a, 0x43);
                        try s.appendSlice(a, &[_]u8{0} ** 4);
                    },
                }
                try s.append(a, @intFromEnum(Op.end));
            }
            try section(&out, a, 6, s.items);
        }

        // Exportaciones.
        s.clearRetainingCapacity();
        var nexp: usize = 0;
        for (m.funcs.items) |f| if (f.export_name != null) {
            nexp += 1;
        };
        try uleb(&s, a, nexp);
        for (m.funcs.items, 0..) |f, i| if (f.export_name) |en| {
            try putName(&s, a, en);
            try s.append(a, 0x00);
            try uleb(&s, a, m.imports.items.len + i);
        };
        try section(&out, a, 7, s.items);

        // Código.
        s.clearRetainingCapacity();
        try uleb(&s, a, m.funcs.items.len);
        var body: std.ArrayList(u8) = .empty;
        for (m.funcs.items) |f| {
            body.clearRetainingCapacity();
            // Locales agrupados por tipo consecutivo.
            var groups: std.ArrayList(struct { n: u32, t: ValType }) = .empty;
            for (f.locals.items) |l| {
                if (groups.items.len > 0 and groups.items[groups.items.len - 1].t == l) {
                    groups.items[groups.items.len - 1].n += 1;
                } else try groups.append(a, .{ .n = 1, .t = l });
            }
            try uleb(&body, a, groups.items.len);
            for (groups.items) |g| {
                try uleb(&body, a, g.n);
                try body.append(a, @intFromEnum(g.t));
            }
            try body.appendSlice(a, f.code.items);
            try body.append(a, @intFromEnum(Op.end));
            try uleb(&s, a, body.items.len);
            try s.appendSlice(a, body.items);
        }
        try section(&out, a, 10, s.items);

        // Datos (activos, en la memoria 0).
        if (m.data.items.len > 0) {
            s.clearRetainingCapacity();
            try uleb(&s, a, 1);
            try s.append(a, 0x00);
            try s.append(a, @intFromEnum(Op.i32_const));
            try sleb(&s, a, m.data_base);
            try s.append(a, @intFromEnum(Op.end));
            try uleb(&s, a, m.data.items.len);
            try s.appendSlice(a, m.data.items);
            try section(&out, a, 11, s.items);
        }
        return out.toOwnedSlice(a);
    }
};

test "módulo mínimo" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var m = Module.init(arena.allocator());
    m.import_memory = false;
    const f = try m.addFunc(.{ .params = &.{ .i64, .i64 }, .results = &.{.i64} });
    const fx = m.func(f);
    fx.export_name = "suma";
    try fx.code.appendSlice(m.a, &.{ @intFromEnum(Op.local_get), 0, @intFromEnum(Op.local_get), 1, @intFromEnum(Op.i64_add) });
    const bin = try m.encode();
    try std.testing.expectEqualSlices(u8, &.{ 0x00, 0x61, 0x73, 0x6d }, bin[0..4]);
}
