//! Emisor SPIR-V propio (sección 8 del TODO): sin glslc ni el backend
//! SPIR-V de Zig (inutilizable: sin LocalSize, capacidades de más).
//!
//! Genera núcleos de cómputo "elemento a elemento" para arrays de f32:
//! `out[i] = expr(a[i], b[i], ..., escalares)`. Los arrays llegan como
//! direcciones de GPU (`bufferDeviceAddress`) en las constantes del
//! despacho, así un núcleo no necesita descriptores y la memoria del array
//! (importada con `VK_EXT_external_memory_host`) no se copia.
//!
//! Constantes del despacho (push constants), por este orden:
//!   u64 dirección de out, u64 dirección de cada array de entrada,
//!   u32 n, u32 base (primer índice de este tramo), f32 cada escalar.
const std = @import("std");

// ── Códigos de operación (SPIR-V 1.5) ─────────────────────────────────
const Op = struct {
    const ExtInstImport = 11;
    const ExtInst = 12;
    const MemoryModel = 14;
    const EntryPoint = 15;
    const ExecutionMode = 16;
    const Capability = 17;
    const TypeVoid = 19;
    const TypeBool = 20;
    const TypeInt = 21;
    const TypeFloat = 22;
    const TypeVector = 23;
    const TypeArray = 28;
    const TypeStruct = 30;
    const TypePointer = 32;
    const TypeFunction = 33;
    const Constant = 43;
    const Function = 54;
    const FunctionEnd = 56;
    const Variable = 59;
    const Load = 61;
    const Store = 62;
    const AccessChain = 65;
    const PtrAccessChain = 67;
    const Decorate = 71;
    const MemberDecorate = 72;
    const CompositeExtract = 81;
    const ConvertUToPtr = 120;
    const SNegate = 126;
    const FNegate = 127;
    const ISub = 130;
    const IMul = 132;
    const SLessThan = 177;
    const IAdd = 128;
    const FAdd = 129;
    const FSub = 131;
    const FMul = 133;
    const FDiv = 136;
    const ULessThan = 176;
    const UDiv = 134;
    const ControlBarrier = 224;
    const IEqual = 170;
    const FOrdLessThan = 184;
    const Select = 169;
    const SelectionMerge = 247;
    const Label = 248;
    const Branch = 249;
    const BranchConditional = 250;
    const Return = 253;
};

const Cap = struct {
    const Shader = 1;
    const Float64 = 10;
    const Int64 = 11;
    const PhysicalStorageBufferAddresses = 5347;
};

const StorageClass = struct {
    const Input = 1;
    const Workgroup = 4;
    const Function = 7;
    const PushConstant = 9;
    const PhysicalStorageBuffer = 5349;
};

const Decoration = struct {
    const Block = 2;
    const ArrayStride = 6;
    const BuiltIn = 11;
    const Offset = 35;
};

const BuiltIn = struct {
    const WorkgroupId = 26;
    const LocalInvocationId = 27;
    const GlobalInvocationId = 28;
};

/// GLSL.std.450: las funciones matemáticas que el hardware ya tiene.
pub const Glsl = struct {
    pub const FAbs = 4;
    pub const SAbs = 5;
    pub const SMin = 39;
    pub const SMax = 42;
    pub const Floor = 8;
    pub const Sin = 13;
    pub const Cos = 14;
    pub const Tan = 15;
    pub const Pow = 26;
    pub const Exp = 27;
    pub const Log = 28;
    pub const Sqrt = 31;
    pub const FMin = 37;
    pub const FMax = 40;
    pub const Fma = 50;
};

// ── Expresiones de un núcleo ──────────────────────────────────────────

pub const Bin = enum { add, sub, mul, div, min, max, pow };
pub const Un = enum { neg, abs, sqrt, exp, log, sin, cos, tan, floor };

pub const Expr = union(enum) {
    /// `arrays[k][i]`
    array: u32,
    /// El escalar `k` (constante del despacho).
    scalar: u32,
    lit: f64,
    bin: struct { op: Bin, a: *const Expr, b: *const Expr },
    un: struct { op: Un, a: *const Expr },
    /// `a < b ? c : d`
    lt_select: struct { a: *const Expr, b: *const Expr, c: *const Expr, d: *const Expr },
};

pub const Kernel = struct {
    n_arrays: u32,
    n_scalars: u32,
    body: *const Expr,
    local_size: u32 = 256,
    /// Núcleo en f64 (arrays, escalares y cálculo). GLSL.std.450 no tiene
    /// `sin`/`exp`/`log`/`pow` en f64: con ellos, `error.Unsupported`.
    f64: bool = false,
    /// Núcleo en enteros de 32 bits con signo (arrays `int32`): suma, resta
    /// y producto con vuelta (como en la CPU), `min`/`max`, `abs`, signo y
    /// selección. Lo demás, `error.Unsupported`.
    int32: bool = false,
    /// Reducción: cada grupo de trabajo escribe en `out[grupo]` la suma (o
    /// el mínimo, o el máximo) de sus elementos; la CPU combina los
    /// parciales. Sin bucles: el árbol de la memoria compartida va
    /// desenrollado.
    reduce: ?Red = null,
};

pub const Red = enum { sum, min, max };

// ── Constructor ───────────────────────────────────────────────────────

const Sec = std.ArrayListUnmanaged(u32);

const Builder = struct {
    a: std.mem.Allocator,
    next: u32 = 1,
    caps: Sec = .empty,
    imports: Sec = .empty,
    model: Sec = .empty,
    entry: Sec = .empty,
    modes: Sec = .empty,
    decos: Sec = .empty,
    types: Sec = .empty,
    code: Sec = .empty,

    fn id(b: *Builder) u32 {
        const r = b.next;
        b.next += 1;
        return r;
    }
    fn op(b: *Builder, sec: *Sec, code: u16, operands: []const u32) !void {
        try sec.append(b.a, (@as(u32, @intCast(operands.len + 1)) << 16) | code);
        try sec.appendSlice(b.a, operands);
    }
    /// Una cadena en palabras (terminada en cero, rellena a múltiplo de 4).
    fn strWords(b: *Builder, s: []const u8) ![]u32 {
        const n = s.len / 4 + 1;
        const w = try b.a.alloc(u32, n);
        @memset(w, 0);
        const bytes = std.mem.sliceAsBytes(w);
        @memcpy(bytes[0..s.len], s);
        return w;
    }
};

/// El módulo SPIR-V (palabras) de un núcleo elemento a elemento.
pub fn emitKernel(a: std.mem.Allocator, k: Kernel) ![]u32 {
    var b = Builder{ .a = a };
    // Capacidades y modelo de memoria.
    try b.op(&b.caps, Op.Capability, &.{Cap.Shader});
    try b.op(&b.caps, Op.Capability, &.{Cap.Int64});
    try b.op(&b.caps, Op.Capability, &.{Cap.PhysicalStorageBufferAddresses});
    if (k.f64) {
        try b.op(&b.caps, Op.Capability, &.{Cap.Float64});
        if (!f64Ok(k.body)) return error.Unsupported;
    }
    if (k.int32 and (k.reduce != null or !i32Ok(k.body))) return error.Unsupported;
    const fw: u32 = if (k.f64) 8 else 4; // bytes por elemento
    const glsl = b.id();
    {
        const w = try b.strWords("GLSL.std.450");
        const ops = try a.alloc(u32, 1 + w.len);
        ops[0] = glsl;
        @memcpy(ops[1..], w);
        try b.op(&b.imports, Op.ExtInstImport, ops);
    }
    try b.op(&b.model, Op.MemoryModel, &.{ 5348, 1 }); // PhysicalStorageBuffer64, GLSL450

    // Tipos.
    const t_void = b.id();
    try b.op(&b.types, Op.TypeVoid, &.{t_void});
    const t_fn = b.id();
    try b.op(&b.types, Op.TypeFunction, &.{ t_fn, t_void });
    const t_bool = b.id();
    try b.op(&b.types, Op.TypeBool, &.{t_bool});
    const t_u32 = b.id();
    try b.op(&b.types, Op.TypeInt, &.{ t_u32, 32, 0 });
    const t_u64 = b.id();
    try b.op(&b.types, Op.TypeInt, &.{ t_u64, 64, 0 });
    const t_f32 = b.id();
    // El tipo de los elementos (se llama `t_f32` por el caso común).
    if (k.int32)
        try b.op(&b.types, Op.TypeInt, &.{ t_f32, 32, 1 })
    else
        try b.op(&b.types, Op.TypeFloat, &.{ t_f32, if (k.f64) 64 else 32 });
    const t_v3u = b.id();
    try b.op(&b.types, Op.TypeVector, &.{ t_v3u, t_u32, 3 });
    const t_p_in_v3u = b.id();
    try b.op(&b.types, Op.TypePointer, &.{ t_p_in_v3u, StorageClass.Input, t_v3u });
    // Puntero a f32 en memoria de la GPU por dirección, con paso de 4 bytes
    // (para `OpPtrAccessChain`).
    const t_p_f32 = b.id();
    try b.op(&b.types, Op.TypePointer, &.{ t_p_f32, StorageClass.PhysicalStorageBuffer, t_f32 });
    try b.op(&b.decos, Op.Decorate, &.{ t_p_f32, Decoration.ArrayStride, fw });

    // Constantes del despacho: u64 × (1 + arrays), u32 n, u32 base, f32 × escalares.
    const n_ptrs = 1 + k.n_arrays;
    const n_members = n_ptrs + 2 + k.n_scalars;
    const members = try a.alloc(u32, 1 + n_members);
    const t_pc = b.id();
    members[0] = t_pc;
    var off: u32 = 0;
    var mi: u32 = 0;
    while (mi < n_members) : (mi += 1) {
        const mt: u32 = if (mi < n_ptrs) t_u64 else if (mi < n_ptrs + 2) t_u32 else t_f32;
        members[1 + mi] = mt;
        try b.op(&b.decos, Op.MemberDecorate, &.{ t_pc, mi, Decoration.Offset, off });
        off += if (mi < n_ptrs) 8 else if (mi < n_ptrs + 2) 4 else fw;
    }
    try b.op(&b.types, Op.TypeStruct, members);
    try b.op(&b.decos, Op.Decorate, &.{ t_pc, Decoration.Block });
    const t_p_pc = b.id();
    try b.op(&b.types, Op.TypePointer, &.{ t_p_pc, StorageClass.PushConstant, t_pc });
    const t_p_pc_u64 = b.id();
    try b.op(&b.types, Op.TypePointer, &.{ t_p_pc_u64, StorageClass.PushConstant, t_u64 });
    const t_p_pc_u32 = b.id();
    try b.op(&b.types, Op.TypePointer, &.{ t_p_pc_u32, StorageClass.PushConstant, t_u32 });
    const t_p_pc_f32 = b.id();
    try b.op(&b.types, Op.TypePointer, &.{ t_p_pc_f32, StorageClass.PushConstant, t_f32 });

    // Variables globales.
    const v_gid = b.id();
    try b.op(&b.types, Op.Variable, &.{ t_p_in_v3u, v_gid, StorageClass.Input });
    try b.op(&b.decos, Op.Decorate, &.{ v_gid, Decoration.BuiltIn, BuiltIn.GlobalInvocationId });
    const v_pc = b.id();
    try b.op(&b.types, Op.Variable, &.{ t_p_pc, v_pc, StorageClass.PushConstant });

    // Constantes u32 para los índices de los miembros.
    const cidx = try a.alloc(u32, n_members);
    for (cidx, 0..) |*c, i| {
        c.* = b.id();
        try b.op(&b.types, Op.Constant, &.{ t_u32, c.*, @intCast(i) });
    }

    // La función.
    const f_main = b.id();
    const l_entry = b.id();
    const l_body = b.id();
    const l_end = b.id();
    try b.op(&b.code, Op.Function, &.{ t_void, f_main, 0, t_fn });
    try b.op(&b.code, Op.Label, &.{l_entry});
    // i = base + gid.x; si i >= n, nada.
    const gid = b.id();
    try b.op(&b.code, Op.Load, &.{ t_v3u, gid, v_gid });
    const gx = b.id();
    try b.op(&b.code, Op.CompositeExtract, &.{ t_u32, gx, gid, 0 });
    const p_n = b.id();
    try b.op(&b.code, Op.AccessChain, &.{ t_p_pc_u32, p_n, v_pc, cidx[n_ptrs] });
    const n = b.id();
    try b.op(&b.code, Op.Load, &.{ t_u32, n, p_n });
    const p_base = b.id();
    try b.op(&b.code, Op.AccessChain, &.{ t_p_pc_u32, p_base, v_pc, cidx[n_ptrs + 1] });
    const base = b.id();
    try b.op(&b.code, Op.Load, &.{ t_u32, base, p_base });
    const i = b.id();
    try b.op(&b.code, Op.IAdd, &.{ t_u32, i, base, gx });
    // Reducción: la memoria compartida del grupo, con la casilla de este
    // hilo al neutro antes de mirar si el índice cae dentro.
    const RedCtx = struct { p_mine: u32 = 0, lid: u32 = 0, wid: u32 = 0, v_lid: u32 = 0, v_wid: u32 = 0, v_sh: u32 = 0, t_p_wg_f: u32 = 0, c_two: u32 = 0, c_sem: u32 = 0, c_zero: u32 = 0, c_local: u32 = 0 };
    var red_ctx = RedCtx{};
    if (k.reduce) |red| {
        const c_len = b.id();
        try b.op(&b.types, Op.Constant, &.{ t_u32, c_len, k.local_size });
        red_ctx.c_local = c_len;
        const t_arr = b.id();
        try b.op(&b.types, Op.TypeArray, &.{ t_arr, t_f32, c_len });
        const t_p_wg_arr = b.id();
        try b.op(&b.types, Op.TypePointer, &.{ t_p_wg_arr, StorageClass.Workgroup, t_arr });
        red_ctx.t_p_wg_f = b.id();
        try b.op(&b.types, Op.TypePointer, &.{ red_ctx.t_p_wg_f, StorageClass.Workgroup, t_f32 });
        red_ctx.v_sh = b.id();
        try b.op(&b.types, Op.Variable, &.{ t_p_wg_arr, red_ctx.v_sh, StorageClass.Workgroup });
        red_ctx.v_lid = b.id();
        try b.op(&b.types, Op.Variable, &.{ t_p_in_v3u, red_ctx.v_lid, StorageClass.Input });
        try b.op(&b.decos, Op.Decorate, &.{ red_ctx.v_lid, Decoration.BuiltIn, BuiltIn.LocalInvocationId });
        red_ctx.v_wid = b.id();
        try b.op(&b.types, Op.Variable, &.{ t_p_in_v3u, red_ctx.v_wid, StorageClass.Input });
        try b.op(&b.decos, Op.Decorate, &.{ red_ctx.v_wid, Decoration.BuiltIn, BuiltIn.WorkgroupId });
        red_ctx.c_two = b.id();
        try b.op(&b.types, Op.Constant, &.{ t_u32, red_ctx.c_two, 2 }); // ámbito Workgroup
        red_ctx.c_sem = b.id();
        try b.op(&b.types, Op.Constant, &.{ t_u32, red_ctx.c_sem, 0x108 }); // AcquireRelease | WorkgroupMemory
        red_ctx.c_zero = b.id();
        try b.op(&b.types, Op.Constant, &.{ t_u32, red_ctx.c_zero, 0 });
        const lv = b.id();
        try b.op(&b.code, Op.Load, &.{ t_v3u, lv, red_ctx.v_lid });
        red_ctx.lid = b.id();
        try b.op(&b.code, Op.CompositeExtract, &.{ t_u32, red_ctx.lid, lv, 0 });
        const wv = b.id();
        try b.op(&b.code, Op.Load, &.{ t_v3u, wv, red_ctx.v_wid });
        red_ctx.wid = b.id();
        try b.op(&b.code, Op.CompositeExtract, &.{ t_u32, red_ctx.wid, wv, 0 });
        red_ctx.p_mine = b.id();
        try b.op(&b.code, Op.AccessChain, &.{ red_ctx.t_p_wg_f, red_ctx.p_mine, red_ctx.v_sh, red_ctx.lid });
        const neutral: f64 = switch (red) {
            .sum => 0,
            .min => std.math.inf(f64),
            .max => -std.math.inf(f64),
        };
        const c_neu = b.id();
        if (k.f64) {
            const bits: u64 = @bitCast(neutral);
            try b.op(&b.types, Op.Constant, &.{ t_f32, c_neu, @truncate(bits), @truncate(bits >> 32) });
        } else {
            const nf: f32 = @floatCast(neutral);
            try b.op(&b.types, Op.Constant, &.{ t_f32, c_neu, @bitCast(nf) });
        }
        try b.op(&b.code, Op.Store, &.{ red_ctx.p_mine, c_neu });
    }
    const inb = b.id();
    try b.op(&b.code, Op.ULessThan, &.{ t_bool, inb, i, n });
    try b.op(&b.code, Op.SelectionMerge, &.{ l_end, 0 });
    try b.op(&b.code, Op.BranchConditional, &.{ inb, l_body, l_end });
    try b.op(&b.code, Op.Label, &.{l_body});

    // Puntero a la casilla `i` de un array (0 = out, 1.. = entradas).
    const Ctx = struct {
        b: *Builder,
        t_bool: u32,
        t_u64: u32,
        t_f32: u32,
        t_p_f32: u32,
        t_p_pc_u64: u32,
        t_p_pc_f32: u32,
        v_pc: u32,
        cidx: []u32,
        n_ptrs: u32,
        i: u32,
        glsl: u32,
        fw: u32,
        int: bool = false,
        fn elemPtr(c: @This(), k_arr: u32) !u32 {
            const bb = c.b;
            const pa = bb.id();
            try bb.op(&bb.code, Op.AccessChain, &.{ c.t_p_pc_u64, pa, c.v_pc, c.cidx[k_arr] });
            const addr = bb.id();
            try bb.op(&bb.code, Op.Load, &.{ c.t_u64, addr, pa });
            const p0 = bb.id();
            try bb.op(&bb.code, Op.ConvertUToPtr, &.{ c.t_p_f32, p0, addr });
            const pe = bb.id();
            try bb.op(&bb.code, Op.PtrAccessChain, &.{ c.t_p_f32, pe, p0, c.i });
            return pe;
        }
        fn expr(c: @This(), e: *const Expr) !u32 {
            const bb = c.b;
            switch (e.*) {
                .array => |k_in| {
                    const pe = try c.elemPtr(1 + k_in);
                    const v = bb.id();
                    // Memory operand Aligned (2) = 4: obligatorio en memoria por dirección.
                    try bb.op(&bb.code, Op.Load, &.{ c.t_f32, v, pe, 2, c.fw });
                    return v;
                },
                .scalar => |k_sc| {
                    const ps = bb.id();
                    try bb.op(&bb.code, Op.AccessChain, &.{ c.t_p_pc_f32, ps, c.v_pc, c.cidx[c.n_ptrs + 2 + k_sc] });
                    const v = bb.id();
                    try bb.op(&bb.code, Op.Load, &.{ c.t_f32, v, ps });
                    return v;
                },
                .lit => |x| {
                    const v = bb.id();
                    if (c.int) {
                        const xi: i32 = @intFromFloat(x);
                        try bb.op(&bb.types, Op.Constant, &.{ c.t_f32, v, @bitCast(xi) });
                    } else if (c.fw == 8) {
                        const bits: u64 = @bitCast(x);
                        try bb.op(&bb.types, Op.Constant, &.{ c.t_f32, v, @truncate(bits), @truncate(bits >> 32) });
                    } else {
                        const xf: f32 = @floatCast(x);
                        try bb.op(&bb.types, Op.Constant, &.{ c.t_f32, v, @bitCast(xf) });
                    }
                    return v;
                },
                .bin => |bn| {
                    const x = try c.expr(bn.a);
                    const y = try c.expr(bn.b);
                    const v = bb.id();
                    if (c.int) {
                        switch (bn.op) {
                            .add => try bb.op(&bb.code, Op.IAdd, &.{ c.t_f32, v, x, y }),
                            .sub => try bb.op(&bb.code, Op.ISub, &.{ c.t_f32, v, x, y }),
                            .mul => try bb.op(&bb.code, Op.IMul, &.{ c.t_f32, v, x, y }),
                            .min => try bb.op(&bb.code, Op.ExtInst, &.{ c.t_f32, v, c.glsl, Glsl.SMin, x, y }),
                            .max => try bb.op(&bb.code, Op.ExtInst, &.{ c.t_f32, v, c.glsl, Glsl.SMax, x, y }),
                            else => unreachable,
                        }
                        return v;
                    }
                    switch (bn.op) {
                        .add => try bb.op(&bb.code, Op.FAdd, &.{ c.t_f32, v, x, y }),
                        .sub => try bb.op(&bb.code, Op.FSub, &.{ c.t_f32, v, x, y }),
                        .mul => try bb.op(&bb.code, Op.FMul, &.{ c.t_f32, v, x, y }),
                        .div => try bb.op(&bb.code, Op.FDiv, &.{ c.t_f32, v, x, y }),
                        .min => try bb.op(&bb.code, Op.ExtInst, &.{ c.t_f32, v, c.glsl, Glsl.FMin, x, y }),
                        .max => try bb.op(&bb.code, Op.ExtInst, &.{ c.t_f32, v, c.glsl, Glsl.FMax, x, y }),
                        .pow => try bb.op(&bb.code, Op.ExtInst, &.{ c.t_f32, v, c.glsl, Glsl.Pow, x, y }),
                    }
                    return v;
                },
                .un => |u| {
                    const x = try c.expr(u.a);
                    const v = bb.id();
                    if (u.op == .neg) {
                        try bb.op(&bb.code, if (c.int) Op.SNegate else Op.FNegate, &.{ c.t_f32, v, x });
                        return v;
                    }
                    if (c.int) {
                        try bb.op(&bb.code, Op.ExtInst, &.{ c.t_f32, v, c.glsl, Glsl.SAbs, x });
                        return v;
                    }
                    const g: u32 = switch (u.op) {
                        .abs => Glsl.FAbs,
                        .sqrt => Glsl.Sqrt,
                        .exp => Glsl.Exp,
                        .log => Glsl.Log,
                        .sin => Glsl.Sin,
                        .cos => Glsl.Cos,
                        .tan => Glsl.Tan,
                        .floor => Glsl.Floor,
                        .neg => unreachable,
                    };
                    try bb.op(&bb.code, Op.ExtInst, &.{ c.t_f32, v, c.glsl, g, x });
                    return v;
                },
                .lt_select => |s| {
                    const x = try c.expr(s.a);
                    const y = try c.expr(s.b);
                    const cond = bb.id();
                    try bb.op(&bb.code, if (c.int) Op.SLessThan else Op.FOrdLessThan, &.{ c.t_bool, cond, x, y });
                    const tv = try c.expr(s.c);
                    const fv = try c.expr(s.d);
                    const v = bb.id();
                    try bb.op(&bb.code, Op.Select, &.{ c.t_f32, v, cond, tv, fv });
                    return v;
                },
            }
        }
    };
    const ctx = Ctx{
        .b = &b,
        .t_bool = t_bool,
        .t_u64 = t_u64,
        .t_f32 = t_f32,
        .t_p_f32 = t_p_f32,
        .t_p_pc_u64 = t_p_pc_u64,
        .t_p_pc_f32 = t_p_pc_f32,
        .v_pc = v_pc,
        .cidx = cidx,
        .n_ptrs = n_ptrs,
        .i = i,
        .glsl = glsl,
        .fw = fw,
        .int = k.int32,
    };
    var iface = std.ArrayListUnmanaged(u32).empty;
    try iface.appendSlice(a, &.{ v_gid, v_pc });
    if (k.reduce) |red| {
        // Ya se abrió `if (i < n)` con la memoria compartida inicializada al
        // neutro (ver arriba): dentro, la casilla del hilo es su valor.
        const val = try ctx.expr(k.body);
        try b.op(&b.code, Op.Store, &.{ red_ctx.p_mine, val });
        try b.op(&b.code, Op.Branch, &.{l_end});
        try b.op(&b.code, Op.Label, &.{l_end});
        // El árbol: `sh[lid] = op(sh[lid], sh[lid + s])` para s = 128..1.
        var step: u32 = k.local_size / 2;
        while (step >= 1) : (step /= 2) {
            try b.op(&b.code, Op.ControlBarrier, &.{ red_ctx.c_two, red_ctx.c_two, red_ctx.c_sem });
            const c_s = b.id();
            try b.op(&b.types, Op.Constant, &.{ t_u32, c_s, step });
            const cond = b.id();
            try b.op(&b.code, Op.ULessThan, &.{ t_bool, cond, red_ctx.lid, c_s });
            const l_do = b.id();
            const l_done = b.id();
            try b.op(&b.code, Op.SelectionMerge, &.{ l_done, 0 });
            try b.op(&b.code, Op.BranchConditional, &.{ cond, l_do, l_done });
            try b.op(&b.code, Op.Label, &.{l_do});
            const other_i = b.id();
            try b.op(&b.code, Op.IAdd, &.{ t_u32, other_i, red_ctx.lid, c_s });
            const p_other = b.id();
            try b.op(&b.code, Op.AccessChain, &.{ red_ctx.t_p_wg_f, p_other, red_ctx.v_sh, other_i });
            const x = b.id();
            try b.op(&b.code, Op.Load, &.{ t_f32, x, red_ctx.p_mine });
            const y = b.id();
            try b.op(&b.code, Op.Load, &.{ t_f32, y, p_other });
            const r = b.id();
            switch (red) {
                .sum => try b.op(&b.code, Op.FAdd, &.{ t_f32, r, x, y }),
                .min => try b.op(&b.code, Op.ExtInst, &.{ t_f32, r, glsl, Glsl.FMin, x, y }),
                .max => try b.op(&b.code, Op.ExtInst, &.{ t_f32, r, glsl, Glsl.FMax, x, y }),
            }
            try b.op(&b.code, Op.Store, &.{ red_ctx.p_mine, r });
            try b.op(&b.code, Op.Branch, &.{l_done});
            try b.op(&b.code, Op.Label, &.{l_done});
            if (step == 1) break;
        }
        // El hilo 0 escribe el parcial del grupo en `out[base/local + grupo]`.
        const is0 = b.id();
        try b.op(&b.code, Op.IEqual, &.{ t_bool, is0, red_ctx.lid, red_ctx.c_zero });
        const l_w = b.id();
        const l_wend = b.id();
        try b.op(&b.code, Op.SelectionMerge, &.{ l_wend, 0 });
        try b.op(&b.code, Op.BranchConditional, &.{ is0, l_w, l_wend });
        try b.op(&b.code, Op.Label, &.{l_w});
        const tot = b.id();
        try b.op(&b.code, Op.Load, &.{ t_f32, tot, red_ctx.p_mine });
        const bdiv = b.id();
        try b.op(&b.code, Op.UDiv, &.{ t_u32, bdiv, base, red_ctx.c_local });
        const slot = b.id();
        try b.op(&b.code, Op.IAdd, &.{ t_u32, slot, bdiv, red_ctx.wid });
        const ctx2 = Ctx{
            .b = &b,
            .t_bool = t_bool,
            .t_u64 = t_u64,
            .t_f32 = t_f32,
            .t_p_f32 = t_p_f32,
            .t_p_pc_u64 = t_p_pc_u64,
            .t_p_pc_f32 = t_p_pc_f32,
            .v_pc = v_pc,
            .cidx = cidx,
            .n_ptrs = n_ptrs,
            .i = slot,
            .glsl = glsl,
            .fw = fw,
        };
        const pout = try ctx2.elemPtr(0);
        try b.op(&b.code, Op.Store, &.{ pout, tot, 2, fw });
        try b.op(&b.code, Op.Branch, &.{l_wend});
        try b.op(&b.code, Op.Label, &.{l_wend});
        try b.op(&b.code, Op.Return, &.{});
        try b.op(&b.code, Op.FunctionEnd, &.{});
        try iface.appendSlice(a, &.{ red_ctx.v_lid, red_ctx.v_wid, red_ctx.v_sh });
    } else {
        const val = try ctx.expr(k.body);
        const pout = try ctx.elemPtr(0);
        try b.op(&b.code, Op.Store, &.{ pout, val, 2, fw });
        try b.op(&b.code, Op.Branch, &.{l_end});
        try b.op(&b.code, Op.Label, &.{l_end});
        try b.op(&b.code, Op.Return, &.{});
        try b.op(&b.code, Op.FunctionEnd, &.{});
    }

    // Punto de entrada y modo (aquí ya se conocen las variables de la interfaz).
    {
        const w = try b.strWords("main");
        const ops = try a.alloc(u32, 2 + w.len + iface.items.len);
        ops[0] = 5; // GLCompute
        ops[1] = f_main;
        @memcpy(ops[2 .. 2 + w.len], w);
        @memcpy(ops[2 + w.len ..], iface.items);
        try b.op(&b.entry, Op.EntryPoint, ops);
        try b.op(&b.modes, Op.ExecutionMode, &.{ f_main, 17, k.local_size, 1, 1 }); // LocalSize
    }

    // Cabecera y secciones en el orden que exige SPIR-V.
    var out: Sec = .empty;
    try out.appendSlice(a, &.{ 0x07230203, 0x00010500, 0x5A590001, b.next, 0 });
    for ([_]*Sec{ &b.caps, &b.imports, &b.model, &b.entry, &b.modes, &b.decos, &b.types, &b.code }) |s| {
        try out.appendSlice(a, s.items);
    }
    return out.items;
}

/// ¿Tiene el núcleo `int32` traducción para todo el árbol?
fn i32Ok(e: *const Expr) bool {
    return switch (e.*) {
        .array, .scalar => true,
        .lit => |x| @floor(x) == x and @abs(x) < 2147483648.0,
        .bin => |b| switch (b.op) {
            .add, .sub, .mul, .min, .max => i32Ok(b.a) and i32Ok(b.b),
            else => false,
        },
        .un => |u| (u.op == .neg or u.op == .abs) and i32Ok(u.a),
        .lt_select => |s| i32Ok(s.a) and i32Ok(s.b) and i32Ok(s.c) and i32Ok(s.d),
    };
}

/// ¿Tiene GLSL.std.450 en f64 todo lo que usa el árbol?
fn f64Ok(e: *const Expr) bool {
    return switch (e.*) {
        .array, .scalar, .lit => true,
        .bin => |b| b.op != .pow and f64Ok(b.a) and f64Ok(b.b),
        .un => |u| switch (u.op) {
            .neg, .abs, .sqrt, .floor => f64Ok(u.a),
            else => false,
        },
        .lt_select => |s| f64Ok(s.a) and f64Ok(s.b) and f64Ok(s.c) and f64Ok(s.d),
    };
}

/// El núcleo con el que se mide la GPU al arrancar (rt_gpu.zig): 64
/// multiplicaciones y sumas encadenadas por elemento, sin bucles.
pub fn benchKernel(a: std.mem.Allocator, f64_: bool) ![]u32 {
    var cur = try a.create(Expr);
    cur.* = .{ .array = 0 };
    const mul = try a.create(Expr);
    mul.* = .{ .lit = 1.0000001 };
    const add = try a.create(Expr);
    add.* = .{ .lit = 0.5 };
    for (0..64) |_| {
        const m = try a.create(Expr);
        m.* = .{ .bin = .{ .op = .mul, .a = cur, .b = mul } };
        const s = try a.create(Expr);
        s.* = .{ .bin = .{ .op = .add, .a = m, .b = add } };
        cur = s;
    }
    return emitKernel(a, .{ .n_arrays = 1, .n_scalars = 0, .body = cur, .f64 = f64_ });
}

test "reducción válida" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const x = Expr{ .array = 0 };
    const body = Expr{ .un = .{ .op = .sin, .a = &x } };
    const w = try emitKernel(arena.allocator(), .{ .n_arrays = 1, .n_scalars = 0, .body = &body, .reduce = .sum });
    try std.testing.expect(w.len > 20);
}

test "saxpy válido" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const x = Expr{ .array = 0 };
    const y = Expr{ .array = 1 };
    const s = Expr{ .scalar = 0 };
    const ax = Expr{ .bin = .{ .op = .mul, .a = &s, .b = &x } };
    const body = Expr{ .bin = .{ .op = .add, .a = &ax, .b = &y } };
    const w = try emitKernel(arena.allocator(), .{ .n_arrays = 2, .n_scalars = 1, .body = &body });
    try std.testing.expect(w.len > 20);
}
