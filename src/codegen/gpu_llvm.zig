//! Núcleos de GPU en LLVM IR (texto), para CUDA: `zig cc` los baja a PTX al
//! compilar el programa (`zy build`), y el driver de NVIDIA los termina de
//! compilar al cargarlos. Así el usuario no necesita el kit de CUDA: basta el
//! driver (`libcuda`), que el programa carga en ejecución (rt_cuda.zig).
//!
//! Traduce el mismo árbol que el emisor SPIR-V (`spirv.Kernel`): elemento a
//! elemento (`out[i] = expr`), reducciones por grupo de 256 (árbol en memoria
//! compartida, desenrollado) y las variantes f32, f64 e int32. La misma
//! semántica, los mismos parámetros en el mismo orden:
//!
//!     out, entrada₀..ₖ, n, base, escalar₀..ⱼ
//!
//! `Target.host` da el mismo núcleo como una función por **bloque** para la
//! CPU (un bucle sobre los hilos del bloque; la reducción recorre el árbol
//! en el mismo orden): es el emulador con que se prueba aquí, sin GPU de
//! NVIDIA, lo que se ejecutaría en ella (tests/gpu_emu).
//!
//! Matemáticas en la GPU: las instrucciones aproximadas del hardware
//! (`sin.approx`, `ex2.approx`, `lg2.approx`), las mismas que usan los
//! drivers de Vulkan para GLSL, con reducción de rango propia para `sin` y
//! `cos`. `pow` sigue a la CPU: base negativa con exponente entero, y
//! `pow(x, 0) = 1`.
const std = @import("std");
const spirv = @import("spirv.zig");

pub const Target = enum { nvptx, host };

pub const Named = struct { name: []const u8, k: spirv.Kernel };

const Gen = struct {
    a: std.mem.Allocator,
    out: std.ArrayListUnmanaged(u8) = .empty,
    tmp: u32 = 0,
    target: Target,
    k: spirv.Kernel,
    /// El tipo de los elementos en IR: `float`, `double` o `i32`.
    t: []const u8,
    uses: std.StringHashMapUnmanaged(void) = .empty,
    /// Funciones que van antes del núcleo (el envoltorio del emulador).
    pre: std.ArrayListUnmanaged(u8) = .empty,

    fn w(g: *Gen, comptime fmt: []const u8, args: anytype) !void {
        try g.out.print(g.a, fmt, args);
    }
    fn v(g: *Gen) ![]const u8 {
        g.tmp += 1;
        return std.fmt.allocPrint(g.a, "%t{d}", .{g.tmp});
    }
    fn need(g: *Gen, decl: []const u8) !void {
        try g.uses.put(g.a, decl, {});
    }
    fn isInt(g: *Gen) bool {
        return g.k.int32;
    }
    fn isF64(g: *Gen) bool {
        return g.k.f64;
    }

    /// Un literal en el formato de LLVM (floats en hexadecimal exacto).
    fn lit(g: *Gen, x: f64) ![]const u8 {
        if (g.isInt()) {
            const xi: i32 = @intFromFloat(x);
            return std.fmt.allocPrint(g.a, "{d}", .{xi});
        }
        const d: f64 = if (g.isF64()) x else @as(f64, @as(f32, @floatCast(x)));
        return std.fmt.allocPrint(g.a, "0x{X:0>16}", .{@as(u64, @bitCast(d))});
    }

    /// El nombre de un intrínseco de LLVM para este tipo (`llvm.sqrt.f32`).
    fn intr(g: *Gen, base: []const u8) ![]const u8 {
        return std.fmt.allocPrint(g.a, "llvm.{s}.{s}", .{ base, if (g.isInt()) "i32" else if (g.isF64()) "f64" else "f32" });
    }
    fn call1(g: *Gen, f: []const u8, x: []const u8) ![]const u8 {
        const r = try g.v();
        try g.w("  {s} = call {s} @{s}({s} {s})\n", .{ r, g.t, f, g.t, x });
        try g.need(try std.fmt.allocPrint(g.a, "declare {s} @{s}({s})", .{ g.t, f, g.t }));
        return r;
    }
    fn call2(g: *Gen, f: []const u8, x: []const u8, y: []const u8) ![]const u8 {
        const r = try g.v();
        try g.w("  {s} = call {s} @{s}({s} {s}, {s} {s})\n", .{ r, g.t, f, g.t, x, g.t, y });
        try g.need(try std.fmt.allocPrint(g.a, "declare {s} @{s}({s}, {s})", .{ g.t, f, g.t, g.t }));
        return r;
    }
    fn fop(g: *Gen, op: []const u8, x: []const u8, y: []const u8) ![]const u8 {
        const r = try g.v();
        try g.w("  {s} = {s} {s} {s}, {s}\n", .{ r, op, g.t, x, y });
        return r;
    }

    // ── Matemáticas f32 ──────────────────────────────────────────────────
    /// La aproximación del hardware (NVPTX) o la función de la biblioteca
    /// (emulador en la CPU).
    fn approx(g: *Gen, which: enum { sin, cos, ex2, lg2 }, x: []const u8) ![]const u8 {
        return switch (g.target) {
            .nvptx => g.call1(switch (which) {
                .sin => "llvm.nvvm.sin.approx.f",
                .cos => "llvm.nvvm.cos.approx.f",
                .ex2 => "llvm.nvvm.ex2.approx.f",
                .lg2 => "llvm.nvvm.lg2.approx.f",
            }, x),
            .host => g.call1(try g.intr(switch (which) {
                .sin => "sin",
                .cos => "cos",
                .ex2 => "exp2",
                .lg2 => "log2",
            }), x),
        };
    }
    /// `x` reducido a [-π, π]: x - k·2π con 2π en dos partes (Cody-Waite).
    fn reduce2pi(g: *Gen, x: []const u8) ![]const u8 {
        const q0 = try g.fop("fmul", x, try g.lit(0.15915494309189535));
        const q = try g.call1(try g.intr("rint"), q0);
        const hi: f32 = 6.28318548202514648;
        const lo: f32 = @floatCast(2.0 * std.math.pi - @as(f64, hi));
        const nq = try g.fop("fsub", try g.lit(-0.0), q);
        const r1 = try g.fma(nq, try g.lit(hi), x);
        return g.fma(nq, try g.lit(lo), r1);
    }
    fn fma(g: *Gen, x: []const u8, y: []const u8, z: []const u8) ![]const u8 {
        const f = try g.intr("fma");
        const r = try g.v();
        try g.w("  {s} = call {s} @{s}({s} {s}, {s} {s}, {s} {s})\n", .{ r, g.t, f, g.t, x, g.t, y, g.t, z });
        try g.need(try std.fmt.allocPrint(g.a, "declare {s} @{s}({s}, {s}, {s})", .{ g.t, f, g.t, g.t, g.t }));
        return r;
    }
    fn sel(g: *Gen, c: []const u8, x: []const u8, y: []const u8) ![]const u8 {
        const r = try g.v();
        try g.w("  {s} = select i1 {s}, {s} {s}, {s} {s}\n", .{ r, c, g.t, x, g.t, y });
        return r;
    }
    fn fcmp(g: *Gen, pred: []const u8, x: []const u8, y: []const u8) ![]const u8 {
        const r = try g.v();
        try g.w("  {s} = fcmp {s} {s} {s}, {s}\n", .{ r, pred, g.t, x, y });
        return r;
    }
    fn pow(g: *Gen, x: []const u8, y: []const u8) ![]const u8 {
        // |x|^y por ex2(y·lg2|x|); con signo si la base es negativa y el
        // exponente entero (impar: negativo), NaN si no es entero; x^0 = 1.
        const ax = try g.call1(try g.intr("fabs"), x);
        const l = try g.approx(.lg2, ax);
        const r = try g.approx(.ex2, try g.fop("fmul", y, l));
        const yr = try g.call1(try g.intr("rint"), y);
        const yint = try g.fcmp("oeq", yr, y);
        const hy = try g.fop("fmul", y, try g.lit(0.5));
        const hyr = try g.call1(try g.intr("rint"), hy);
        const odd0 = try g.fcmp("une", hyr, hy);
        const odd = try g.v();
        try g.w("  {s} = and i1 {s}, {s}\n", .{ odd, yint, odd0 });
        const neg = try g.fcmp("olt", x, try g.lit(0));
        const nr = try g.fop("fsub", try g.lit(-0.0), r);
        const signed = try g.sel(odd, nr, r);
        const nan: []const u8 = if (g.isF64()) "0x7FF8000000000000" else "0x7FF8000000000000";
        const negres = try g.sel(yint, signed, nan);
        const res = try g.sel(neg, negres, r);
        const y0 = try g.fcmp("oeq", y, try g.lit(0));
        return g.sel(y0, try g.lit(1), res);
    }

    /// Emite la expresión y devuelve el valor SSA.
    fn expr(g: *Gen, e: *const spirv.Expr, arrays: []const []const u8, scalars: []const []const u8, i: []const u8) anyerror![]const u8 {
        switch (e.*) {
            .array => |k| {
                const p = try g.v();
                try g.w("  {s} = getelementptr {s}, {s} {s}, i64 {s}\n", .{ p, g.t, ptrT(g.target), arrays[k], i });
                const r = try g.v();
                try g.w("  {s} = load {s}, {s} {s}\n", .{ r, g.t, ptrT(g.target), p });
                return r;
            },
            .scalar => |k| return scalars[k],
            .lit => |x| return g.lit(x),
            .bin => |b| {
                const x = try g.expr(b.a, arrays, scalars, i);
                const y = try g.expr(b.b, arrays, scalars, i);
                if (g.isInt()) return switch (b.op) {
                    .add => g.fop("add", x, y),
                    .sub => g.fop("sub", x, y),
                    .mul => g.fop("mul", x, y),
                    .min => g.call2("llvm.smin.i32", x, y),
                    .max => g.call2("llvm.smax.i32", x, y),
                    else => error.Unsupported,
                };
                return switch (b.op) {
                    .add => g.fop("fadd", x, y),
                    .sub => g.fop("fsub", x, y),
                    .mul => g.fop("fmul", x, y),
                    .div => g.fop("fdiv", x, y),
                    .min => g.call2(try g.intr("minnum"), x, y),
                    .max => g.call2(try g.intr("maxnum"), x, y),
                    .pow => if (g.isF64()) error.Unsupported else g.pow(x, y),
                };
            },
            .un => |u| {
                const x = try g.expr(u.a, arrays, scalars, i);
                if (g.isInt()) return switch (u.op) {
                    .neg => g.fop("sub", "0", x),
                    .abs => blk: {
                        const r = try g.v();
                        try g.w("  {s} = call i32 @llvm.abs.i32(i32 {s}, i1 false)\n", .{ r, x });
                        try g.need("declare i32 @llvm.abs.i32(i32, i1)");
                        break :blk r;
                    },
                    else => error.Unsupported,
                };
                switch (u.op) {
                    .neg => return g.fop("fsub", try g.lit(-0.0), x),
                    .abs => return g.call1(try g.intr("fabs"), x),
                    .sqrt => return g.call1(try g.intr("sqrt"), x),
                    .floor => return g.call1(try g.intr("floor"), x),
                    else => {},
                }
                if (g.isF64()) return error.Unsupported;
                return switch (u.op) {
                    .sin => g.approx(.sin, try g.reduce2pi(x)),
                    .cos => g.approx(.cos, try g.reduce2pi(x)),
                    .tan => blk: {
                        const r = try g.reduce2pi(x);
                        break :blk g.fop("fdiv", try g.approx(.sin, r), try g.approx(.cos, r));
                    },
                    .exp => g.approx(.ex2, try g.fop("fmul", x, try g.lit(1.4426950408889634))),
                    .log => g.fop("fmul", try g.approx(.lg2, x), try g.lit(0.6931471805599453)),
                    else => unreachable,
                };
            },
            .lt_select => |s| {
                const x = try g.expr(s.a, arrays, scalars, i);
                const y = try g.expr(s.b, arrays, scalars, i);
                const c = try g.v();
                if (g.isInt())
                    try g.w("  {s} = icmp slt i32 {s}, {s}\n", .{ c, x, y })
                else
                    try g.w("  {s} = fcmp olt {s} {s}, {s}\n", .{ c, g.t, x, y });
                const tv = try g.expr(s.c, arrays, scalars, i);
                const fv = try g.expr(s.d, arrays, scalars, i);
                return g.sel(c, tv, fv);
            },
        }
    }
};

fn ptrT(t: Target) []const u8 {
    return switch (t) {
        .nvptx => "ptr addrspace(1)",
        .host => "ptr",
    };
}

/// El nombre del tipo de elemento de un núcleo en IR.
fn elemT(k: spirv.Kernel) []const u8 {
    return if (k.int32) "i32" else if (k.f64) "double" else "float";
}

fn redOp(g: *Gen, red: spirv.Red, x: []const u8, y: []const u8) ![]const u8 {
    return switch (red) {
        .sum => g.fop("fadd", x, y),
        .min => g.call2(try g.intr("minnum"), x, y),
        .max => g.call2(try g.intr("maxnum"), x, y),
    };
}

fn neutral(g: *Gen, red: spirv.Red) ![]const u8 {
    return switch (red) {
        .sum => g.lit(0),
        .min => g.lit(std.math.inf(f64)),
        .max => g.lit(-std.math.inf(f64)),
    };
}

fn emitOne(g: *Gen, name: []const u8) !void {
    const k = g.k;
    if (k.int32 and k.reduce != null) return error.Unsupported;
    const pt = ptrT(g.target);
    // Firma: out, entradas, n, base, escalares (y en el emulador, el bloque).
    try g.w("define {s}void @{s}{s}({s} %out", .{ if (g.target == .nvptx) "" else "", name, if (g.target == .host) "_block" else "", pt });
    const arrays = try g.a.alloc([]const u8, k.n_arrays);
    for (arrays, 0..) |*x, j| {
        x.* = try std.fmt.allocPrint(g.a, "%a{d}", .{j});
        try g.w(", {s} %a{d}", .{ pt, j });
    }
    try g.w(", i32 %n, i32 %base", .{});
    const scalars = try g.a.alloc([]const u8, k.n_scalars);
    for (scalars, 0..) |*x, j| {
        x.* = try std.fmt.allocPrint(g.a, "%s{d}", .{j});
        try g.w(", {s} %s{d}", .{ g.t, j });
    }
    if (g.target == .host) try g.w(", i32 %bid, i32 %bdim", .{});
    try g.w(") {{\nentry:\n", .{});

    const local = k.local_size;
    if (g.target == .nvptx) {
        try g.need("declare i32 @llvm.nvvm.read.ptx.sreg.tid.x()");
        try g.need("declare i32 @llvm.nvvm.read.ptx.sreg.ctaid.x()");
        try g.need("declare i32 @llvm.nvvm.read.ptx.sreg.ntid.x()");
        try g.w("  %tid = call i32 @llvm.nvvm.read.ptx.sreg.tid.x()\n  %bid = call i32 @llvm.nvvm.read.ptx.sreg.ctaid.x()\n  %bdim = call i32 @llvm.nvvm.read.ptx.sreg.ntid.x()\n", .{});
        try g.w("  %g0 = mul i32 %bid, %bdim\n  %g1 = add i32 %g0, %tid\n  %i32 = add i32 %base, %g1\n  %i = zext i32 %i32 to i64\n", .{});
        if (k.reduce) |red| {
            // La casilla del hilo al neutro; dentro del rango, su valor.
            try g.w("  %shp = getelementptr [{d} x {s}], ptr addrspace(3) @{s}.sh, i32 0, i32 %tid\n", .{ local, g.t, name });
            try g.w("  store {s} {s}, ptr addrspace(3) %shp\n", .{ g.t, try neutral(g, red) });
            try g.w("  %inb = icmp ult i32 %i32, %n\n  br i1 %inb, label %body, label %tree\nbody:\n", .{});
            const val = try g.expr(k.body, arrays, scalars, "%i");
            try g.w("  store {s} {s}, ptr addrspace(3) %shp\n  br label %tree\ntree:\n", .{ g.t, val });
            try g.need("declare void @llvm.nvvm.barrier0()");
            var step: u32 = local / 2;
            var lbl: u32 = 0;
            while (step >= 1) : (step /= 2) {
                lbl += 1;
                try g.w("  call void @llvm.nvvm.barrier0()\n  %c{d} = icmp ult i32 %tid, {d}\n  br i1 %c{d}, label %do{d}, label %done{d}\ndo{d}:\n", .{ lbl, step, lbl, lbl, lbl, lbl });
                const oi = try g.v();
                try g.w("  {s} = add i32 %tid, {d}\n", .{ oi, step });
                const op = try g.v();
                try g.w("  {s} = getelementptr [{d} x {s}], ptr addrspace(3) @{s}.sh, i32 0, i32 {s}\n", .{ op, local, g.t, name, oi });
                const x = try g.v();
                try g.w("  {s} = load {s}, ptr addrspace(3) %shp\n", .{ x, g.t });
                const y = try g.v();
                try g.w("  {s} = load {s}, ptr addrspace(3) {s}\n", .{ y, g.t, op });
                const r = try redOp(g, red, x, y);
                try g.w("  store {s} {s}, ptr addrspace(3) %shp\n  br label %done{d}\ndone{d}:\n", .{ g.t, r, lbl, lbl });
                if (step == 1) break;
            }
            // El hilo 0: out[base / local + bloque].
            try g.w("  %z = icmp eq i32 %tid, 0\n  br i1 %z, label %wr, label %end\nwr:\n", .{});
            const tot = try g.v();
            try g.w("  {s} = load {s}, ptr addrspace(3) %shp\n  %bd = udiv i32 %base, {d}\n  %slot32 = add i32 %bd, %bid\n  %slot = zext i32 %slot32 to i64\n", .{ tot, g.t, local });
            try g.w("  %po = getelementptr {s}, {s} %out, i64 %slot\n  store {s} {s}, {s} %po\n  br label %end\nend:\n  ret void\n}}\n", .{ g.t, pt, g.t, tot, pt });
            try g.w("@{s}.sh = internal addrspace(3) global [{d} x {s}] undef, align 8\n", .{ name, local, g.t });
        } else {
            try g.w("  %inb = icmp ult i32 %i32, %n\n  br i1 %inb, label %body, label %end\nbody:\n", .{});
            const val = try g.expr(k.body, arrays, scalars, "%i");
            try g.w("  %po = getelementptr {s}, {s} %out, i64 %i\n  store {s} {s}, {s} %po\n  br label %end\nend:\n  ret void\n}}\n", .{ g.t, pt, g.t, val, pt });
        }
        return;
    }

    // ── Emulador: un bloque en la CPU ────────────────────────────────────
    // Antes, el envoltorio con la forma de `cuLaunchKernel`: `params` es un
    // array de punteros a cada argumento (lo que recibe el driver), así el
    // driver simulado de las pruebas llama a `<núcleo>_emu` sin conocer su
    // firma.
    {
        var wr: std.ArrayListUnmanaged(u8) = .empty;
        try wr.print(g.a, "define void @{s}_emu(ptr %params, i32 %bid, i32 %bdim) {{\nentry:\n", .{name});
        const np = 1 + k.n_arrays + 2 + k.n_scalars;
        var args: std.ArrayListUnmanaged(u8) = .empty;
        for (0..np) |j| {
            const ty: []const u8 = if (j < 1 + k.n_arrays) "ptr" else if (j < 3 + k.n_arrays) "i32" else g.t;
            try wr.print(g.a, "  %pp{d} = getelementptr ptr, ptr %params, i64 {d}\n  %pq{d} = load ptr, ptr %pp{d}\n  %pv{d} = load {s}, ptr %pq{d}\n", .{ j, j, j, j, j, ty, j });
            try args.print(g.a, "{s}{s} %pv{d}", .{ if (j > 0) ", " else "", ty, j });
        }
        try wr.print(g.a, "  call void @{s}_block({s}, i32 %bid, i32 %bdim)\n  ret void\n}}\n", .{ name, args.items });
        try g.pre.appendSlice(g.a, wr.items);
    }
    try g.w("  %g0 = mul i32 %bid, %bdim\n  %gb = add i32 %base, %g0\n", .{});
    if (k.reduce) |red| {
        // Fase 1: cada "hilo" deja su valor (o el neutro) en la memoria del
        // bloque; fase 2: el mismo árbol que la GPU, paso a paso.
        try g.w("  %sh = alloca [{d} x {s}], align 8\n  %tp = alloca i32\n  store i32 0, ptr %tp\n  br label %h1\nh1:\n", .{ local, g.t });
        try g.w("  %tid = load i32, ptr %tp\n  %more = icmp ult i32 %tid, %bdim\n  br i1 %more, label %b1, label %tree\nb1:\n", .{});
        try g.w("  %shp = getelementptr [{d} x {s}], ptr %sh, i32 0, i32 %tid\n  store {s} {s}, ptr %shp\n", .{ local, g.t, g.t, try neutral(g, red) });
        try g.w("  %i32 = add i32 %gb, %tid\n  %i = zext i32 %i32 to i64\n  %inb = icmp ult i32 %i32, %n\n  br i1 %inb, label %v1, label %n1\nv1:\n", .{});
        const val = try g.expr(k.body, arrays, scalars, "%i");
        try g.w("  store {s} {s}, ptr %shp\n  br label %n1\nn1:\n  %tn = add i32 %tid, 1\n  store i32 %tn, ptr %tp\n  br label %h1\ntree:\n", .{ g.t, val });
        var step: u32 = local / 2;
        var lbl: u32 = 0;
        while (step >= 1) : (step /= 2) {
            lbl += 1;
            try g.w("  store i32 0, ptr %tp\n  br label %th{d}\nth{d}:\n  %tt{d} = load i32, ptr %tp\n  %tc{d} = icmp ult i32 %tt{d}, {d}\n  br i1 %tc{d}, label %tb{d}, label %te{d}\ntb{d}:\n", .{ lbl, lbl, lbl, lbl, lbl, step, lbl, lbl, lbl, lbl });
            const oi = try g.v();
            try g.w("  {s} = add i32 %tt{d}, {d}\n", .{ oi, lbl, step });
            const pm = try g.v();
            try g.w("  {s} = getelementptr [{d} x {s}], ptr %sh, i32 0, i32 %tt{d}\n", .{ pm, local, g.t, lbl });
            const po = try g.v();
            try g.w("  {s} = getelementptr [{d} x {s}], ptr %sh, i32 0, i32 {s}\n", .{ po, local, g.t, oi });
            const x = try g.v();
            try g.w("  {s} = load {s}, ptr {s}\n", .{ x, g.t, pm });
            const y = try g.v();
            try g.w("  {s} = load {s}, ptr {s}\n", .{ y, g.t, po });
            const r = try redOp(g, red, x, y);
            try g.w("  store {s} {s}, ptr {s}\n  %tn{d} = add i32 %tt{d}, 1\n  store i32 %tn{d}, ptr %tp\n  br label %th{d}\nte{d}:\n", .{ g.t, r, pm, lbl, lbl, lbl, lbl, lbl });
            if (step == 1) break;
        }
        const tot = try g.v();
        try g.w("  %sh0 = getelementptr [{d} x {s}], ptr %sh, i32 0, i32 0\n  {s} = load {s}, ptr %sh0\n  %bd = udiv i32 %base, {d}\n  %slot32 = add i32 %bd, %bid\n  %slot = zext i32 %slot32 to i64\n", .{ local, g.t, tot, g.t, local });
        try g.w("  %po = getelementptr {s}, ptr %out, i64 %slot\n  store {s} {s}, ptr %po\n  ret void\n}}\n", .{ g.t, g.t, tot });
    } else {
        try g.w("  %tp = alloca i32\n  store i32 0, ptr %tp\n  br label %h\nh:\n  %tid = load i32, ptr %tp\n  %more = icmp ult i32 %tid, %bdim\n  br i1 %more, label %b, label %end\nb:\n", .{});
        try g.w("  %i32 = add i32 %gb, %tid\n  %i = zext i32 %i32 to i64\n  %inb = icmp ult i32 %i32, %n\n  br i1 %inb, label %v, label %nx\nv:\n", .{});
        const val = try g.expr(k.body, arrays, scalars, "%i");
        try g.w("  %po = getelementptr {s}, ptr %out, i64 %i\n  store {s} {s}, ptr %po\n  br label %nx\nnx:\n  %tn = add i32 %tid, 1\n  store i32 %tn, ptr %tp\n  br label %h\nend:\n  ret void\n}}\n", .{ g.t, g.t, val });
    }
}

/// El módulo LLVM IR con todos los núcleos del programa.
pub fn emitModule(a: std.mem.Allocator, kernels: []const Named, target: Target) ![]u8 {
    return emitModuleAll(a, kernels, &.{}, target);
}

/// The array kernels and the hand-written ones (`@gpu.kernel`,
/// gpu_kernel_llvm.zig) that CUDA can run, in one module.
pub fn emitModuleAll(a: std.mem.Allocator, kernels: []const Named, custom: []const @import("gpu_kernel.zig").Kernel, target: Target) ![]u8 {
    const kl = @import("gpu_kernel_llvm.zig");
    var body: std.ArrayListUnmanaged(u8) = .empty;
    var decls: std.StringHashMapUnmanaged(void) = .empty;
    var entries = std.ArrayListUnmanaged([]const u8).empty;
    for (kernels) |nk| try entries.append(a, nk.name);
    if (custom.len > 0 and target == .host) try body.appendSlice(a, kl.host_globals);
    for (custom) |*ck| {
        if (!kl.supported(ck)) continue;
        try body.appendSlice(a, try kl.emitKernel(a, ck, if (target == .nvptx) .nvptx else .host, &decls));
        try entries.append(a, ck.name);
    }
    for (kernels) |nk| {
        var g = Gen{ .a = a, .target = target, .k = nk.k, .t = elemT(nk.k) };
        try emitOne(&g, nk.name);
        try body.appendSlice(a, g.pre.items);
        try body.appendSlice(a, g.out.items);
        try body.append(a, '\n');
        var it = g.uses.keyIterator();
        while (it.next()) |d| try decls.put(a, d.*, {});
    }
    var out: std.ArrayListUnmanaged(u8) = .empty;
    try out.appendSlice(a, body.items);
    var it = decls.keyIterator();
    while (it.next()) |d| try out.print(a, "{s}\n", .{d.*});
    if (target == .nvptx) {
        // Cada núcleo es un punto de entrada (`.entry` en el PTX).
        try out.appendSlice(a, "!nvvm.annotations = !{");
        for (entries.items, 0..) |_, i| try out.print(a, "{s}!{d}", .{ if (i > 0) ", " else "", i });
        try out.appendSlice(a, "}\n");
        for (entries.items, 0..) |nm, i| try out.print(a, "!{d} = !{{ptr @{s}, !\"kernel\", i32 1}}\n", .{ i, nm });
    }
    return out.items;
}

/// ¿Puede este núcleo ir a CUDA? (Lo mismo que SPIR-V más `pow` en f32;
/// `int32` sin reducción; f64 sin funciones trascendentes.)
pub fn supported(k: spirv.Kernel) bool {
    if (k.int32 and k.reduce != null) return false;
    return exprOk(k.body, k);
}
fn exprOk(e: *const spirv.Expr, k: spirv.Kernel) bool {
    return switch (e.*) {
        .array, .scalar => true,
        .lit => |x| !k.int32 or (@floor(x) == x and @abs(x) < 2147483648.0),
        .bin => |b| (if (k.int32) switch (b.op) {
            .add, .sub, .mul, .min, .max => true,
            else => false,
        } else !(k.f64 and b.op == .pow)) and exprOk(b.a, k) and exprOk(b.b, k),
        .un => |u| (if (k.int32) (u.op == .neg or u.op == .abs) else if (k.f64) switch (u.op) {
            .neg, .abs, .sqrt, .floor => true,
            else => false,
        } else true) and exprOk(u.a, k),
        .lt_select => |s| exprOk(s.a, k) and exprOk(s.b, k) and exprOk(s.c, k) and exprOk(s.d, k),
    };
}
