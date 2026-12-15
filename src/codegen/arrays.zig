//! Arrays de math en el generador: traduce las expresiones con arrays a llamadas del
//! runtime (arr_runtime.zig).
//!
//! La pieza central es la **fusión**: un árbol de operaciones elemento a
//! elemento (`(x-1)**2 + (y-1)**2 < 1`) se emite como una sola función de
//! elementos que el runtime aplica en un único bucle. Las hojas del árbol (los
//! arrays y los escalares que no son literales) se evalúan una vez fuera del
//! bucle y se le pasan en una tupla. Una reducción de un árbol así
//! (`(...).sum()`) ni siquiera crea el array: suma sobre la marcha.

const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const arrmod = @import("../stdlib/arrays.zig");

const Node = ast.Node;
const Type = types.Type;
const codegen = @import("mod.zig");
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Scope = @import("scope.zig").Scope;
const exceptions = @import("exceptions.zig");
const Dtype = arrmod.Dtype;
const spirv = @import("spirv.zig");
const gpu_llvm = @import("gpu_llvm.zig");

/// Los núcleos CUDA del programa (el mismo árbol que el SPIR-V, en LLVM IR):
/// el CLI los junta en un módulo y los baja a PTX (`kernels.ptx`).
pub var cuda_kernels: std.ArrayListUnmanaged(gpu_llvm.Named) = .empty;

/// Registra el núcleo para CUDA si lo admite; su nombre en el módulo.
fn cudaName(a: std.mem.Allocator, k: spirv.Kernel) ?[]const u8 {
    if (!gpu_llvm.supported(k)) return null;
    const name = std.fmt.allocPrint(a, "zyk{d}", .{cuda_kernels.items.len}) catch return null;
    cuda_kernels.append(a, .{ .name = name, .k = k }) catch return null;
    return name;
}

pub const runtime_text = @embedFile("arr_runtime.zig") ++ "\n" ++ @embedFile("arr_kernels.zig");

/// ¿Usa el programa arrays? (algún tipo del programa es un array o el
/// generador de números aleatorios, o una llamada va por su ruta:
/// `math.float32(x)`, `Monomorphizer.array_path`).
pub fn programUsesArrays(self: *Codegen) bool {
    if (self.m.array_path) return true;
    for (self.store.types.items) |t| {
        if (t.kind != .instance) continue;
        if (arrmod.parseName(t.class_name) != null) return true;
        if (std.mem.eql(u8, t.class_name, arrmod.rng_class)) return true;
    }
    return false;
}

const dynDispatched = arrmod.dynDispatched;

fn ndOfNode(self: *Codegen, n: *Node) ?arrmod.Nd {
    const t = self.typeOf(n) orelse return null;
    return arrmod.ndOf(t);
}

fn isRng(self: *Codegen, n: *Node) bool {
    const t = self.typeOf(n) orelse return false;
    return t.kind == .instance and std.mem.eql(u8, t.class_name, arrmod.rng_class);
}

/// El dtype de un operando (array o escalar), o null.
fn dtypeOfNode(self: *Codegen, n: *Node) ?Dtype {
    const t = self.typeOf(n) orelse return null;
    if (arrmod.ndOf(t)) |nd| return nd.dtype;
    // (A number of no fixed type: a float, `emitLeaves`.)
    if (t.kind == .dynamic) return .f64;
    return arrmod.scalarDtype(t);
}

/// Un argumento posicional o por nombre.
fn arg(c: ast.Call, pos: usize, name: []const u8) ?*Node {
    if (pos < c.args.len) return c.args[pos];
    for (c.kwargs) |k| if (std.mem.eql(u8, k.name, name)) return k.value;
    return null;
}

fn kwArg(c: ast.Call, name: []const u8) ?*Node {
    for (c.kwargs) |k| if (std.mem.eql(u8, k.name, name)) return k.value;
    return null;
}

fn isNone(n: ?*Node) bool {
    const x = n orelse return true;
    return x.kind == .none_literal;
}

// ── Funciones de elementos ────────────────────────────────────────

/// Las funciones de math que se aplican elemento a elemento (se fusionan):
/// las listas de la tabla de miembros (stdlib/arrays.zig).
fn inList(list: []const arrmod.Fn, name: []const u8) bool {
    return arrmod.inList(list, name);
}

const unary_float = arrmod.unary_float;
const unary_same = arrmod.unary_same;
const unary_bool = arrmod.unary_bool;
const binary_fns = arrmod.binary_fns;

/// Whether a call has the arguments its function of elements takes:
/// `where(c)` alone is `nonzero`; the binary ones need their two.
fn elementwiseArity(nm: []const u8, c: ast.Call) bool {
    if (arrmod.is(nm, .where) and c.args.len != 3) return false;
    if (inList(&binary_fns, nm) and c.args.len < 2) return false;
    if (arrmod.is(nm, .clip) and c.args.len + c.kwargs.len < 3) return false;
    return true;
}

fn isElementwiseFn(name: []const u8) bool {
    return inList(&unary_float, name) or inList(&unary_same, name) or inList(&unary_bool, name) or
        inList(&binary_fns, name) or arrmod.is(name, .where) or arrmod.is(name, .clip) or
        arrmod.is(name, .invert) or arrmod.is(name, .bitwise_not);
}

/// ¿Se puede meter este nodo dentro de una función de elementos? Solo lo que
/// produce un ndarray: un escalar se calcula una vez fuera, como hoja.
fn isFusable(self: *Codegen, n: *Node) bool {
    if (ndOfNode(self, n) == null) return false;
    switch (n.kind) {
        .binary_op => return n.data.binary_op.op != .matmul,
        .unary_op => return true,
        .call => {
            const c = n.data.call;
            if (c.callee.kind == .identifier) {
                const nm = arrmod.symName(c.callee.data.identifier.name) orelse return false;
                if (!isElementwiseFn(nm)) return false;
                if (!elementwiseArity(nm, c)) return false;
                // `math.round(a, 2)`: los decimales tienen que ser un literal.
                if ((arrmod.is(nm, .round) or arrmod.is(nm, .around)) and c.args.len > 1 and c.args[1].kind != .int_literal) return false;
                return c.star_args == null;
            }
            if (c.callee.kind == .member) {
                const recv = c.callee.data.member.target;
                if (ndOfNode(self, recv) == null) return false;
                const mn = c.callee.data.member.name;
                if (std.mem.eql(u8, mn, "astype")) return true;
                if (std.mem.eql(u8, mn, "clip")) return true;
                if (std.mem.eql(u8, mn, "round") and (c.args.len == 0 or c.args[0].kind == .int_literal)) return true;
            }
            return false;
        },
        else => return false,
    }
}

/// Un valor de la función de elementos: su expresión, su dtype y si es
/// "débil" (un literal o un escalar de Python: no fuerza la promoción).
const Elem = struct {
    s: []const u8,
    d: Dtype,
    weak: bool = false,
    /// Un producto de floats: sus dos factores (ya en `d`), para que una suma
    /// o resta con él sea una FMA (`__zy_vfma`).
    prod: ?[2][]const u8 = null,
};

/// Construye la función de elementos de un árbol fusionable.
const Fuser = struct {
    cg: *Codegen,
    /// The dtype a value of no fixed type takes in the tree (an array or a
    /// number when it runs, `emitLeaves`): the target's in `a op= v`.
    dyn_dtype: ?Dtype = null,
    leaves: std.ArrayList(*Node) = .empty,
    leaf_types: std.ArrayList(Dtype) = .empty,
    /// La función se puede evaluar sobre vectores: todo lo que usa tiene
    /// forma vectorial. Lo que no (libm escalar, divisiones enteras con
    /// casos especiales) la deja en escalares.
    vec: bool = true,
    /// El SPIR-V del árbol (ver `gpuPlan`), o null si no va a la GPU.
    gpu_words: ?[]u32 = null,
    /// El mismo árbol reducido en la GPU (`sum`/`mean`/`min`/`max`).
    gpu_red_words: ?[]u32 = null,
    /// True when the kernel uses GPU approximations (div, pow, trig, exp, log,
    /// sqrt) whose ULP rounding can differ from CPU; only dispatched under `ZY_GPU=1`.
    gpu_approx: bool = false,
    gpu_red_approx: bool = false,
    /// Sus núcleos en el módulo PTX de CUDA (ver `cuda_kernels`).
    cuda_name: ?[]const u8 = null,
    cuda_red_name: ?[]const u8 = null,

    /// Si el árbol `n` (ya construido con `build`) es float32 y todas sus
    /// operaciones las tiene el emisor SPIR-V, su núcleo de GPU.
    fn gpuPlan(f: *Fuser, n: *Node, ret: Dtype) void {
        f.gpuPlanOpt(n, ret, null);
    }

    fn gpuPlanOpt(f: *Fuser, n: *Node, ret: Dtype, red: ?spirv.Red) void {
        // f64 también: el runtime solo lo usa si la GPU lo hace rápido.
        // `int32`: elemento a elemento (sus sumas acumulan en i64: CPU).
        if (ret != .f32 and ret != .f64 and !(ret == .i32 and red == null)) return;
        if (red != null and ret == .i32) return;
        for (f.leaves.items, f.leaf_types.items) |l, d| {
            if (ndOfNode(f.cg, l) != null and d != ret) return;
        }
        var n_arr: u32 = 0;
        var n_sc: u32 = 0;
        for (f.leaves.items) |l| {
            if (ndOfNode(f.cg, l) != null) n_arr += 1 else n_sc += 1;
        }
        var approx = false;
        const e = f.gpuExpr(n, &approx) orelse return;
        const kern: spirv.Kernel = .{ .n_arrays = n_arr, .n_scalars = n_sc, .body = e, .f64 = ret == .f64, .int32 = ret == .i32, .reduce = red };
        const words = spirv.emitKernel(f.a(), kern) catch null;
        if (red != null) {
            f.gpu_red_words = words;
            f.gpu_red_approx = approx;
        } else {
            f.gpu_words = words;
            f.gpu_approx = approx;
        }
        if (words != null) {
            if (red != null) f.cuda_red_name = cudaName(f.a(), kern) else f.cuda_name = cudaName(f.a(), kern);
        }
    }

    fn gpuNode(f: *Fuser, e: spirv.Expr) ?*const spirv.Expr {
        const p = f.a().create(spirv.Expr) catch return null;
        p.* = e;
        return p;
    }

    /// El árbol en la forma del emisor, o null si algo no tiene traducción.
    fn gpuExpr(f: *Fuser, n: *Node, approx: *bool) ?*const spirv.Expr {
        switch (n.kind) {
            .int_literal => return f.gpuNode(.{ .lit = @floatFromInt(n.data.int_literal.value) }),
            .float_literal => return f.gpuNode(.{ .lit = @floatCast(n.data.float_literal.value) }),
            else => {},
        }
        if (!isFusable(f.cg, n)) {
            // Una hoja: su lugar entre los arrays o entre los escalares.
            var ia: u32 = 0;
            var is: u32 = 0;
            for (f.leaves.items) |l| {
                const same = l == n or (l.kind == .identifier and n.kind == .identifier and
                    std.mem.eql(u8, l.data.identifier.name, n.data.identifier.name));
                const is_arr = ndOfNode(f.cg, l) != null;
                if (same) return f.gpuNode(if (is_arr) .{ .array = ia } else .{ .scalar = is });
                if (is_arr) ia += 1 else is += 1;
            }
            return null;
        }
        switch (n.kind) {
            .binary_op => {
                const b = n.data.binary_op;
                const l = f.gpuExpr(b.left, approx) orelse return null;
                if (b.op == .pow and b.right.kind == .int_literal) {
                    const k = b.right.data.int_literal.value;
                    if (k == 2) return f.gpuNode(.{ .bin = .{ .op = .mul, .a = l, .b = l } });
                    if (k == 3) {
                        const sq = f.gpuNode(.{ .bin = .{ .op = .mul, .a = l, .b = l } }) orelse return null;
                        return f.gpuNode(.{ .bin = .{ .op = .mul, .a = sq, .b = l } });
                    }
                }
                const r = f.gpuExpr(b.right, approx) orelse return null;
                const op: spirv.Bin = switch (b.op) {
                    .add => .add,
                    .sub => .sub,
                    .mul => .mul,
                    .div => blk: {
                        approx.* = true;
                        break :blk .div;
                    },
                    .pow => blk: {
                        approx.* = true;
                        break :blk .pow;
                    },
                    else => return null,
                };
                return f.gpuNode(.{ .bin = .{ .op = op, .a = l, .b = r } });
            },
            .unary_op => {
                if (n.data.unary_op.op != .neg) return null;
                const x = f.gpuExpr(n.data.unary_op.operand, approx) orelse return null;
                return f.gpuNode(.{ .un = .{ .op = .neg, .a = x } });
            },
            .call => {
                const c = n.data.call;
                if (c.callee.kind != .identifier) return null;
                const nm = arrmod.symName(c.callee.data.identifier.name) orelse return null;
                if (c.args.len == 1) {
                    const x = f.gpuExpr(c.args[0], approx) orelse return null;
                    const exact_un: ?spirv.Un = if (arrmod.is(nm, .abs) or arrmod.is(nm, .absolute) or arrmod.is(nm, .fabs)) .abs else if (arrmod.is(nm, .floor)) .floor else if (arrmod.is(nm, .negative)) .neg else null;
                    if (exact_un) |u| return f.gpuNode(.{ .un = .{ .op = u, .a = x } });
                    const approx_un: ?spirv.Un = if (arrmod.is(nm, .sqrt)) .sqrt else if (arrmod.is(nm, .exp)) .exp else if (arrmod.is(nm, .log)) .log else if (arrmod.is(nm, .sin)) .sin else if (arrmod.is(nm, .cos)) .cos else if (arrmod.is(nm, .tan)) .tan else null;
                    if (approx_un) |u| {
                        approx.* = true;
                        return f.gpuNode(.{ .un = .{ .op = u, .a = x } });
                    }
                    if (arrmod.is(nm, .square)) return f.gpuNode(.{ .bin = .{ .op = .mul, .a = x, .b = x } });
                    if (arrmod.is(nm, .positive)) return x;
                    return null;
                }
                if (c.args.len == 2 and c.kwargs.len == 0) {
                    const x = f.gpuExpr(c.args[0], approx) orelse return null;
                    const y = f.gpuExpr(c.args[1], approx) orelse return null;
                    const exact_bn: ?spirv.Bin = if (arrmod.is(nm, .maximum) or arrmod.is(nm, .fmax)) .max else if (arrmod.is(nm, .minimum) or arrmod.is(nm, .fmin)) .min else if (arrmod.is(nm, .add)) .add else if (arrmod.is(nm, .subtract)) .sub else if (arrmod.is(nm, .multiply)) .mul else null;
                    if (exact_bn) |o| return f.gpuNode(.{ .bin = .{ .op = o, .a = x, .b = y } });
                    const approx_bn: ?spirv.Bin = if (arrmod.is(nm, .divide) or arrmod.is(nm, .true_divide)) .div else if (arrmod.is(nm, .power)) .pow else null;
                    if (approx_bn) |o| {
                        approx.* = true;
                        return f.gpuNode(.{ .bin = .{ .op = o, .a = x, .b = y } });
                    }
                }
                return null;
            },
            else => return null,
        }
    }

    fn a(f: *Fuser) std.mem.Allocator {
        return f.cg.arena;
    }

    /// Una operación sin forma vectorial.
    fn scalar(f: *Fuser, d: Dtype, comptime fmt: []const u8, args: anytype) CodegenError!Elem {
        f.vec = false;
        return f.mk(d, fmt, args);
    }

    /// Una constante: `__arr_c(__zy_L, f64, 1)`.
    fn lit(f: *Fuser, d: Dtype, text: []const u8) CodegenError!Elem {
        return f.mk(d, "__arr_c(__zy_L, {s}, {s})", .{ d.zig(), text });
    }

    /// El valor de una constante entera, si `e` es una.
    fn litInt(e: Elem) ?i64 {
        const pre = "__arr_c(__zy_L, i64, ";
        if (!std.mem.startsWith(u8, e.s, pre)) return null;
        return std.fmt.parseInt(i64, e.s[pre.len .. e.s.len - 1], 10) catch null;
    }

    fn leaf(f: *Fuser, n: *Node) CodegenError!Elem {
        const is_dyn = if (f.cg.typeOf(n)) |t| t.kind == .dynamic else false;
        const d = if (is_dyn) (f.dyn_dtype orelse .f64) else dtypeOfNode(f.cg, n) orelse return CodegenError.UnsupportedConstruct;
        // El mismo identificador usado dos veces es una sola hoja.
        if (n.kind == .identifier) {
            for (f.leaves.items, 0..) |l, i| {
                if (l.kind == .identifier and std.mem.eql(u8, l.data.identifier.name, n.data.identifier.name)) {
                    return .{ .s = try std.fmt.allocPrint(f.a(), "__zy_a{d}", .{i}), .d = f.leaf_types.items[i], .weak = ndOfNode(f.cg, n) == null };
                }
            }
        }
        try f.leaves.append(f.a(), n);
        try f.leaf_types.append(f.a(), d);
        return .{ .s = try std.fmt.allocPrint(f.a(), "__zy_a{d}", .{f.leaves.items.len - 1}), .d = d, .weak = ndOfNode(f.cg, n) == null };
    }

    fn cv(f: *Fuser, e: Elem, to: Dtype) CodegenError![]const u8 {
        if (e.d == to) return e.s;
        return std.fmt.allocPrint(f.a(), "__arr_cv({s}, {s})", .{ to.zig(), e.s });
    }

    fn mk(f: *Fuser, d: Dtype, comptime fmt: []const u8, args: anytype) CodegenError!Elem {
        return .{ .s = try std.fmt.allocPrint(f.a(), fmt, args), .d = d };
    }

    /// El dtype común de dos valores (un escalar de Python es "débil").
    fn prom(l: Elem, r: Elem) Dtype {
        return arrmod.combine(.{ .dtype = l.d, .ndim = 0, .weak = l.weak }, .{ .dtype = r.d, .ndim = 0, .weak = r.weak });
    }

    fn weak(e: Elem) Elem {
        var w = e;
        w.weak = true;
        return w;
    }

    fn build(f: *Fuser, n: *Node) CodegenError!Elem {
        switch (n.kind) {
            .int_literal => return weak(try f.lit(.i64, n.data.int_literal.text)),
            .float_literal => return weak(try f.lit(.f64, n.data.float_literal.text)),
            .bool_literal => return weak(try f.lit(.bool, if (n.data.bool_literal.value) "true" else "false")),
            else => {},
        }
        if (!isFusable(f.cg, n)) return f.leaf(n);
        switch (n.kind) {
            .binary_op => {
                const b = n.data.binary_op;
                const l = try f.build(b.left);
                const r = try f.build(b.right);
                return f.binop(b.op, l, r);
            },
            .unary_op => {
                const u = n.data.unary_op;
                const x = try f.build(u.operand);
                return switch (u.op) {
                    .neg => if (x.d.isFloat())
                        f.mk(x.d, "(-{s})", .{x.s})
                    else if (x.d == .bool)
                        f.mk(.i64, "(__arr_c(__zy_L, i64, 0) -% {s})", .{try f.cv(x, .i64)})
                    else
                        f.mk(x.d, "(__arr_c(__zy_L, {s}, 0) -% {s})", .{ x.d.zig(), x.s }),
                    .bit_not => if (x.d == .bool)
                        f.mk(.bool, "__arr_not({s})", .{x.s})
                    else if (x.d.isInt())
                        f.mk(x.d, "(~{s})", .{x.s})
                    else
                        CodegenError.UnsupportedConstruct,
                    .pos => if (x.d == .bool) f.mk(.i64, "{s}", .{try f.cv(x, .i64)}) else x,
                    .not => CodegenError.UnsupportedConstruct,
                };
            },
            .call => {
                const c = n.data.call;
                if (c.callee.kind == .member) {
                    const recv = c.callee.data.member.target;
                    const mn = c.callee.data.member.name;
                    const x = try f.build(recv);
                    if (std.mem.eql(u8, mn, "astype")) {
                        const nd = ndOfNode(f.cg, n).?;
                        return .{ .s = try f.cv(x, nd.dtype), .d = nd.dtype };
                    }
                    if (std.mem.eql(u8, mn, "clip")) {
                        const lo = arg(c, 0, "min") orelse arg(c, 0, "a_min");
                        const hi = arg(c, 1, "max") orelse arg(c, 1, "a_max");
                        return f.clip(x, lo, hi);
                    }
                    if (std.mem.eql(u8, mn, "round")) return f.round(x, if (c.args.len > 0) c.args[0] else null);
                    return CodegenError.UnsupportedConstruct;
                }
                const nm = arrmod.symName(c.callee.data.identifier.name).?;
                return f.call(nm, c);
            },
            else => return f.leaf(n),
        }
    }

    fn binop(f: *Fuser, op: ast.BinOp, l: Elem, r: Elem) CodegenError!Elem {
        var res = try f.binop2(op, l, r);
        res.weak = l.weak and r.weak;
        return res;
    }

    fn binop2(f: *Fuser, op: ast.BinOp, l: Elem, r: Elem) CodegenError!Elem {
        const d = prom(l, r);
        switch (op) {
            .eq, .neq, .lt, .gt, .le, .ge => {
                const zop: []const u8 = switch (op) {
                    .eq => "==",
                    .neq => "!=",
                    .lt => "<",
                    .gt => ">",
                    .le => "<=",
                    else => ">=",
                };
                if (d == .bool and op != .eq and op != .neq) {
                    return f.mk(.bool, "({s} {s} {s})", .{ try f.cv(l, .i64), zop, try f.cv(r, .i64) });
                }
                return f.mk(.bool, "({s} {s} {s})", .{ try f.cv(l, d), zop, try f.cv(r, d) });
            },
            .div => {
                const fd: Dtype = if (d.isFloat()) d else .f64;
                return f.mk(fd, "({s} / {s})", .{ try f.cv(l, fd), try f.cv(r, fd) });
            },
            .add, .sub, .mul => {
                if (d == .bool) {
                    if (op == .add) return f.mk(.bool, "__arr_or({s}, {s})", .{ l.s, r.s });
                    if (op == .mul) return f.mk(.bool, "__arr_and({s}, {s})", .{ l.s, r.s });
                    // bool - bool: como enteros.
                    return f.mk(.i64, "({s} -% {s})", .{ try f.cv(l, .i64), try f.cv(r, .i64) });
                }
                const zop: []const u8 = switch (op) {
                    .add => if (d.isFloat()) "+" else "+%",
                    .sub => if (d.isFloat()) "-" else "-%",
                    else => if (d.isFloat()) "*" else "*%",
                };
                if (d.isFloat() and op == .mul) {
                    const x = try f.cv(l, d);
                    const y = try f.cv(r, d);
                    var res = try f.mk(d, "({s} * {s})", .{ x, y });
                    res.prod = .{ x, y };
                    return res;
                }
                // `a*b ± c` / `c ± a*b`: una FMA por elemento.
                if (d.isFloat()) {
                    if (l.prod != null and l.d == d) {
                        const p = l.prod.?;
                        const c = try f.cv(r, d);
                        return if (op == .add)
                            f.mk(d, "__zy_vfma({s}, {s}, {s})", .{ p[0], p[1], c })
                        else
                            f.mk(d, "__zy_vfma({s}, {s}, -{s})", .{ p[0], p[1], c });
                    }
                    if (r.prod != null and r.d == d) {
                        const p = r.prod.?;
                        const c = try f.cv(l, d);
                        return if (op == .add)
                            f.mk(d, "__zy_vfma({s}, {s}, {s})", .{ p[0], p[1], c })
                        else
                            f.mk(d, "__zy_vfma(-{s}, {s}, {s})", .{ p[0], p[1], c });
                    }
                }
                return f.mk(d, "({s} {s} {s})", .{ try f.cv(l, d), zop, try f.cv(r, d) });
            },
            .floordiv => {
                const dd: Dtype = if (d == .bool) .i64 else d;
                if (dd.isFloat()) return f.mk(dd, "@floor({s} / {s})", .{ try f.cv(l, dd), try f.cv(r, dd) });
                return f.scalar(dd, "__arr_cv({s}, __arr_floordiv_i({s}, {s}))", .{ dd.zig(), try f.cv(l, .i64), try f.cv(r, .i64) });
            },
            .mod => {
                const dd: Dtype = if (d == .bool) .i64 else d;
                if (dd.isFloat()) return f.scalar(dd, "__arr_cv({s}, __arr_mod_f({s}, {s}))", .{ dd.zig(), try f.cv(l, .f64), try f.cv(r, .f64) });
                return f.scalar(dd, "__arr_cv({s}, __arr_mod_i({s}, {s}))", .{ dd.zig(), try f.cv(l, .i64), try f.cv(r, .i64) });
            },
            .pow => {
                const dd: Dtype = if (d == .bool) .i64 else d;
                // Un exponente literal pequeño: multiplicaciones.
                if (litInt(r)) |k| if (k >= 0 and k <= 4) {
                    const x = try f.cv(l, dd);
                    const mul: []const u8 = if (dd.isFloat()) "*" else "*%";
                    return switch (k) {
                        0 => f.lit(dd, "1"),
                        1 => f.mk(dd, "{s}", .{x}),
                        2 => f.mk(dd, "({s} {s} {s})", .{ x, mul, x }),
                        3 => f.mk(dd, "({s} {s} {s} {s} {s})", .{ x, mul, x, mul, x }),
                        else => f.mk(dd, "(({s} {s} {s}) {s} ({s} {s} {s}))", .{ x, mul, x, mul, x, mul, x }),
                    };
                };
                if (std.mem.eql(u8, r.s, "__arr_c(__zy_L, f64, 0.5)")) {
                    const sd: Dtype = if (l.d.isFloat()) l.d else .f64;
                    return f.mk(sd, "@sqrt({s})", .{try f.cv(l, sd)});
                }
                if (dd.isFloat()) return f.scalar(dd, "__arr_cv({s}, __arr_pow_f({s}, {s}))", .{ dd.zig(), try f.cv(l, .f64), try f.cv(r, .f64) });
                return f.scalar(dd, "__arr_cv({s}, __arr_pow_i({s}, {s}))", .{ dd.zig(), try f.cv(l, .i64), try f.cv(r, .i64) });
            },
            .bit_and, .bit_or, .bit_xor => {
                if (d.isFloat()) return CodegenError.UnsupportedConstruct;
                if (d == .bool) {
                    return switch (op) {
                        .bit_and => f.mk(.bool, "__arr_and({s}, {s})", .{ l.s, r.s }),
                        .bit_or => f.mk(.bool, "__arr_or({s}, {s})", .{ l.s, r.s }),
                        else => f.mk(.bool, "({s} != {s})", .{ l.s, r.s }),
                    };
                }
                const zop: []const u8 = switch (op) {
                    .bit_and => "&",
                    .bit_or => "|",
                    else => "^",
                };
                return f.mk(d, "({s} {s} {s})", .{ try f.cv(l, d), zop, try f.cv(r, d) });
            },
            .bit_lshift, .bit_rshift => {
                if (d.isFloat()) return CodegenError.UnsupportedConstruct;
                const zop: []const u8 = if (op == .bit_lshift) "<<" else ">>";
                const sd: Dtype = if (d == .bool) .i64 else d;
                return f.scalar(sd, "__arr_cv({s}, ({s} {s} @as(u6, @intCast(@min(@max({s}, 0), 63)))))", .{ sd.zig(), try f.cv(l, .i64), zop, try f.cv(r, .i64) });
            },
            else => return CodegenError.UnsupportedConstruct,
        }
    }

    fn clip(f: *Fuser, x: Elem, lo: ?*Node, hi: ?*Node) CodegenError!Elem {
        var cur = x;
        if (!isNone(lo)) {
            const l = try f.build(lo.?);
            const d = prom(cur, l);
            cur = try f.mk(d, "__arr_max({s}, {s})", .{ try f.cv(cur, d), try f.cv(l, d) });
        }
        if (!isNone(hi)) {
            const h = try f.build(hi.?);
            const d = prom(cur, h);
            cur = try f.mk(d, "__arr_min({s}, {s})", .{ try f.cv(cur, d), try f.cv(h, d) });
        }
        return cur;
    }

    fn round(f: *Fuser, x: Elem, decimals: ?*Node) CodegenError!Elem {
        if (!x.d.isFloat()) return x;
        const dec: i64 = if (decimals) |dn| (if (dn.kind == .int_literal) @intCast(dn.data.int_literal.value) else 0) else 0;
        if (dec == 0) return f.mk(x.d, "__arr_rint({s})", .{x.s});
        const scale = std.math.pow(f64, 10.0, @floatFromInt(dec));
        return f.mk(x.d, "(__arr_rint({s} * __arr_c(__zy_L, {s}, {d})) / __arr_c(__zy_L, {s}, {d}))", .{ x.s, x.d.zig(), scale, x.d.zig(), scale });
    }

    fn call(f: *Fuser, nm: []const u8, c: ast.Call) CodegenError!Elem {
        if (inList(&unary_float, nm)) {
            // Se calcula en f64; un array float32 vuelve a float32.
            const x0 = try f.build(c.args[0]);
            // (`exp`/`log` of float32: the library's own float32 ones,
            // arr_runtime `__arr_exp32`.)
            if (x0.d == .f32 and (arrmod.is(nm, .exp) or arrmod.is(nm, .log))) return f.mk(.f32, "__arr_{s}32({s})", .{ if (arrmod.is(nm, .exp)) "exp" else "log", x0.s });
            const r = try f.unaryFloat(nm, try f.cv(x0, .f64));
            if (x0.d == .f32) return f.mk(.f32, "__arr_cv(f32, {s})", .{r.s});
            return r;
        }
        if (inList(&unary_bool, nm)) {
            const e = try f.build(c.args[0]);
            if (arrmod.is(nm, .logical_not)) return f.mk(.bool, "__arr_not({s})", .{try f.cv(e, .bool)});
            if (!e.d.isFloat()) return f.lit(.bool, if (arrmod.is(nm, .isfinite)) "true" else "false");
            if (arrmod.is(nm, .isnan)) return f.mk(.bool, "({s} != {s})", .{ e.s, e.s });
            const z = e.d.zig();
            if (arrmod.is(nm, .isinf)) return f.mk(.bool, "(@abs({s}) == __arr_c(__zy_L, {s}, std.math.inf({s})))", .{ e.s, z, z });
            return f.mk(.bool, "(@abs({s}) < __arr_c(__zy_L, {s}, std.math.inf({s})))", .{ e.s, z, z });
        }
        return f.call2(nm, c);
    }

    fn unaryFloat(f: *Fuser, nm: []const u8, x: []const u8) CodegenError!Elem {
        const eq = std.mem.eql;
        {
            // Con forma vectorial (runtime propio o intrínseco de LLVM).
            const vec_fns = [_]struct { arrmod.Fn, []const u8 }{
                .{ .sin, "__arr_sin({s})" },         .{ .cos, "__arr_cos({s})" },
                .{ .tan, "__arr_tan({s})" },         .{ .exp, "__arr_exp({s})" },
                .{ .log, "__arr_log({s})" },         .{ .log2, "__arr_log2({s})" },
                .{ .log10, "__arr_log10({s})" },     .{ .sqrt, "@sqrt({s})" },
                .{ .exp2, "__arr_exp2({s})" },       .{ .radians, "({s} * __arr_c(__zy_L, f64, std.math.pi / 180.0))" },
                .{ .deg2rad, "({s} * __arr_c(__zy_L, f64, std.math.pi / 180.0))" }, .{ .degrees, "({s} * __arr_c(__zy_L, f64, 180.0 / std.math.pi))" },
                .{ .rad2deg, "({s} * __arr_c(__zy_L, f64, 180.0 / std.math.pi))" },
            };
            for (vec_fns) |vf| if (eq(u8, nm, @tagName(vf[0]))) return .{ .s = try replaceArg(f.a(), vf[1], x), .d = .f64 };
            // Solo escalares (libm).
            const std_fns = [_]struct { arrmod.Fn, []const u8 }{
                .{ .arcsin, "asin" }, .{ .arccos, "acos" },   .{ .arctan, "atan" },   .{ .sinh, "sinh" },
                .{ .cosh, "cosh" },   .{ .tanh, "tanh" },     .{ .arcsinh, "asinh" }, .{ .arccosh, "acosh" },
                .{ .arctanh, "atanh" }, .{ .log1p, "log1p" }, .{ .expm1, "expm1" },   .{ .cbrt, "cbrt" },
            };
            for (std_fns) |sf| if (eq(u8, nm, @tagName(sf[0]))) return f.scalar(.f64, "__zy_c_{s}({s})", .{ sf[1], x });
            return CodegenError.UnsupportedConstruct;
        }
    }

    fn call2(f: *Fuser, nm: []const u8, c: ast.Call) CodegenError!Elem {
        // `math.invert(a)`: `~a`.
        if (arrmod.is(nm, .invert) or arrmod.is(nm, .bitwise_not)) {
            const e = try f.build(c.args[0]);
            if (e.d == .bool) return f.mk(.bool, "__arr_not({s})", .{e.s});
            if (e.d.isInt()) return f.mk(e.d, "(~{s})", .{e.s});
            return CodegenError.UnsupportedConstruct;
        }
        if (inList(&unary_same, nm)) {
            const e = try f.build(c.args[0]);
            if (arrmod.is(nm, .abs) or arrmod.is(nm, .absolute)) return f.mk(if (e.d == .bool) .bool else e.d, "__arr_abs({s})", .{e.s});
            if (arrmod.is(nm, .fabs)) {
                const fd: Dtype = if (e.d.isFloat()) e.d else .f64;
                return f.mk(fd, "@abs({s})", .{try f.cv(e, fd)});
            }
            if (arrmod.is(nm, .negative)) return f.binop(.sub, weak(try f.lit(.i64, "0")), e);
            if (arrmod.is(nm, .positive)) return e;
            if (arrmod.is(nm, .square)) return f.binop(.mul, e, e);
            if (arrmod.is(nm, .sign)) return f.mk(if (e.d == .bool) .i64 else e.d, "__arr_sign({s})", .{if (e.d == .bool) try f.cv(e, .i64) else e.s});
            if (arrmod.is(nm, .round) or arrmod.is(nm, .around)) return f.round(e, if (c.args.len > 1) c.args[1] else kwArg(c, "decimals"));
            if (!e.d.isFloat()) return e;
            if (arrmod.is(nm, .floor)) return f.mk(e.d, "@floor({s})", .{e.s});
            if (arrmod.is(nm, .ceil)) return f.mk(e.d, "@ceil({s})", .{e.s});
            if (arrmod.is(nm, .trunc)) return f.mk(e.d, "@trunc({s})", .{e.s});
            return f.mk(e.d, "__arr_rint({s})", .{e.s});
        }
        if (arrmod.is(nm, .where)) {
            if (c.args.len != 3) return CodegenError.UnsupportedConstruct;
            const cond = try f.cv(try f.build(c.args[0]), .bool);
            const x = try f.build(c.args[1]);
            const y = try f.build(c.args[2]);
            const d = prom(x, y);
            return f.mk(d, "__arr_sel({s}, {s}, {s})", .{ cond, try f.cv(x, d), try f.cv(y, d) });
        }
        if (arrmod.is(nm, .clip)) {
            const x = try f.build(c.args[0]);
            return f.clip(x, arg(c, 1, "a_min"), arg(c, 2, "a_max"));
        }
        // Binarias.
        const l = try f.build(c.args[0]);
        const r = try f.build(c.args[1]);
        const d = prom(l, r);
        if (arrmod.is(nm, .isclose) or arrmod.is(nm, .allclose)) {
            // |a - b| <= atol + rtol·|b| (un NaN no es cercano a nada).
            const rtol = if (arg(c, 2, "rtol")) |n| try f.cv(try f.build(n), .f64) else "__arr_c(__zy_L, f64, 1e-05)";
            const atol = if (arg(c, 3, "atol")) |n| try f.cv(try f.build(n), .f64) else "__arr_c(__zy_L, f64, 1e-08)";
            const lf = try f.cv(l, .f64);
            const rf = try f.cv(r, .f64);
            // Iguales cuenta aparte: `inf` es cercano a `inf`.
            return f.mk(.bool, "__arr_or({s} == {s}, @abs({s} - {s}) <= {s} + {s} * @abs({s}))", .{ lf, rf, lf, rf, atol, rtol, rf });
        }
        if (arrmod.is(nm, .maximum) or arrmod.is(nm, .fmax)) return f.mk(d, "__arr_max({s}, {s})", .{ try f.cv(l, d), try f.cv(r, d) });
        if (arrmod.is(nm, .minimum) or arrmod.is(nm, .fmin)) return f.mk(d, "__arr_min({s}, {s})", .{ try f.cv(l, d), try f.cv(r, d) });
        if (arrmod.is(nm, .arctan2)) return f.scalar(.f64, "__zy_c_atan2({s}, {s})", .{ try f.cv(l, .f64), try f.cv(r, .f64) });
        if (arrmod.is(nm, .hypot)) return f.scalar(.f64, "__zy_c_hypot({s}, {s})", .{ try f.cv(l, .f64), try f.cv(r, .f64) });
        if (arrmod.is(nm, .copysign)) return f.scalar(.f64, "std.math.copysign({s}, {s})", .{ try f.cv(l, .f64), try f.cv(r, .f64) });
        if (arrmod.is(nm, .power)) return f.binop(.pow, l, r);
        if (arrmod.is(nm, .add)) return f.binop(.add, l, r);
        if (arrmod.is(nm, .subtract)) return f.binop(.sub, l, r);
        if (arrmod.is(nm, .multiply)) return f.binop(.mul, l, r);
        if (arrmod.is(nm, .divide) or arrmod.is(nm, .true_divide)) return f.binop(.div, l, r);
        if (arrmod.is(nm, .floor_divide)) return f.binop(.floordiv, l, r);
        if (arrmod.is(nm, .mod) or arrmod.is(nm, .remainder)) return f.binop(.mod, l, r);
        if (arrmod.is(nm, .greater)) return f.binop(.gt, l, r);
        if (arrmod.is(nm, .less)) return f.binop(.lt, l, r);
        if (arrmod.is(nm, .equal)) return f.binop(.eq, l, r);
        if (arrmod.is(nm, .not_equal)) return f.binop(.neq, l, r);
        if (arrmod.is(nm, .greater_equal)) return f.binop(.ge, l, r);
        if (arrmod.is(nm, .less_equal)) return f.binop(.le, l, r);
        if (arrmod.is(nm, .logical_and)) return f.mk(.bool, "__arr_and({s}, {s})", .{ try f.cv(l, .bool), try f.cv(r, .bool) });
        if (arrmod.is(nm, .logical_or)) return f.mk(.bool, "__arr_or({s}, {s})", .{ try f.cv(l, .bool), try f.cv(r, .bool) });
        if (arrmod.is(nm, .logical_xor)) return f.mk(.bool, "({s} != {s})", .{ try f.cv(l, .bool), try f.cv(r, .bool) });
        if (arrmod.ufuncBinOp(nm)) |op| return f.binop(op, l, r);
        return CodegenError.UnsupportedConstruct;
    }

    /// La función de elementos, genérica en los carriles `L`:
    /// `struct { pub const vec = true; pub fn F(comptime L: usize) type {
    ///     return struct { inline fn f(a0: __ArrV(__zy_L, f64), ...) __ArrV(__zy_L, R) {...} }; } }`
    fn lambda(f: *Fuser, body: Elem, ret: Dtype) CodegenError![]const u8 {
        var buf = std.ArrayList(u8).empty;
        try buf.appendSlice(f.a(), try std.fmt.allocPrint(f.a(), "struct {{ pub const vec = {}; ", .{f.vec}));
        // El mismo árbol en SPIR-V, si puede ir a la GPU (rt_gpu.zig).
        if (f.gpu_words) |words| {
            try buf.appendSlice(f.a(), "pub const gpu = [_]u32{ ");
            for (words) |wd| try buf.appendSlice(f.a(), try std.fmt.allocPrint(f.a(), "{d},", .{wd}));
            try buf.appendSlice(f.a(), " }; ");
        }
        if (f.gpu_red_words) |words| {
            try buf.appendSlice(f.a(), "pub const gpu_red = [_]u32{ ");
            for (words) |wd| try buf.appendSlice(f.a(), try std.fmt.allocPrint(f.a(), "{d},", .{wd}));
            try buf.appendSlice(f.a(), " }; ");
        }
        // El mismo árbol en el módulo PTX (rt_cuda.zig).
        if (f.cuda_name) |cn| try buf.appendSlice(f.a(), try std.fmt.allocPrint(f.a(), "pub const cuda: [*:0]const u8 = \"{s}\"; ", .{cn}));
        if (f.cuda_red_name) |cn| try buf.appendSlice(f.a(), try std.fmt.allocPrint(f.a(), "pub const cuda_red: [*:0]const u8 = \"{s}\"; ", .{cn}));
        if (f.gpu_approx) try buf.appendSlice(f.a(), "pub const gpu_approx = true; ");
        if (f.gpu_red_approx) try buf.appendSlice(f.a(), "pub const gpu_red_approx = true; ");
        try buf.appendSlice(f.a(), "pub fn F(comptime __zy_L: usize) type { return struct { inline fn f(");
        for (f.leaf_types.items, 0..) |d, i| {
            if (i > 0) try buf.appendSlice(f.a(), ", ");
            try buf.appendSlice(f.a(), try std.fmt.allocPrint(f.a(), "__zy_a{d}: __ArrV(__zy_L, {s})", .{ i, d.zig() }));
        }
        try buf.appendSlice(f.a(), try std.fmt.allocPrint(f.a(), ") __ArrV(__zy_L, {s}) {{ return {s}; }} }}; }} }}", .{ ret.zig(), try f.cv(body, ret) }));
        // One declaration per distinct kernel: the same expression elsewhere
        // names the same type (one runner for both, not one per use).
        const g = try f.cg.kernel_names.getOrPut(f.a(), buf.items);
        if (!g.found_existing) {
            const name = try std.fmt.allocPrint(f.a(), "__zy_kern{d}", .{f.cg.kernel_names.count()});
            g.value_ptr.* = name;
            try f.cg.dflt_decls.print(f.a(), "const {s} = {s};\n", .{ name, buf.items });
        }
        return g.value_ptr.*;
    }

    fn emitLeaves(f: *Fuser, scope: *Scope) CodegenError!void {
        try f.cg.ws(".{");
        for (f.leaves.items, f.leaf_types.items, 0..) |l, d, i| {
            if (i > 0) try f.cg.ws(", ");
            // A value of no fixed type: the array of it (of rank 0 for a
            // number), broadcast as any operand.
            const dyn = if (f.cg.typeOf(l)) |t| t.kind == .dynamic else false;
            if (dyn) try f.cg.w("__zy_arr_from_any({s}, ZyAny.from(", .{d.zig()});
            try f.cg.emitExpr(l, scope);
            if (dyn) try f.cg.ws("))");
        }
        try f.cg.ws("}");
    }
};

fn replaceArg(a: std.mem.Allocator, tmpl: []const u8, x: []const u8) ![]const u8 {
    const at = std.mem.indexOf(u8, tmpl, "{s}").?;
    return std.mem.concat(a, u8, &.{ tmpl[0..at], x, tmpl[at + 3 ..] });
}

/// Emite un árbol fusionable como un array nuevo.
fn emitFused(self: *Codegen, n: *Node, scope: *Scope) CodegenError!void {
    const nd = ndOfNode(self, n).?;
    var f = Fuser{ .cg = self };
    const body = try f.build(n);
    f.gpuPlan(n, nd.dtype);
    const lam = try f.lambda(body, nd.dtype);
    // Within a `try` whose handler takes it: operands that do not
    // broadcast together raise the ValueError there.
    const wr = try exceptions.wrapFor(self, "ValueError");
    if (wr) |w| try self.w("({s}__zy_arr_map_try(", .{w.prefix}) else try self.ws("__zy_arr_map(");
    try self.w("{s}, {d}, ", .{ nd.dtype.zig(), nd.ndim });
    try f.emitLeaves(scope);
    try self.w(", {s})", .{lam});
    if (wr) |w| try self.w("{s})", .{w.suffix});
}

/// `__zy_arr_into(` or, where a handler takes the ValueError of a value
/// that does not fit, its form that raises it (`emitInto` closes it).
fn openInto(self: *Codegen) CodegenError!?exceptions.RaiseWrap {
    const wr = try exceptions.wrapFor(self, "ValueError");
    if (wr) |w| try self.w("({s}__zy_arr_into_try(", .{w.prefix}) else try self.ws("__zy_arr_into(");
    return wr;
}
fn closeInto(self: *Codegen, wr: ?exceptions.RaiseWrap) CodegenError!void {
    if (wr) |w| try self.w("{s})", .{w.suffix});
    try self.ws(";\n");
}

/// `a op= b` sobre un ndarray: en el sitio (`b = a; a += 1`
/// cambia también `b`).
pub fn emitInPlace(self: *Codegen, target: *Node, op: ast.BinOp, value: *Node, scope: *Scope) CodegenError!bool {
    const nd = ndOfNode(self, target) orelse return false;
    // (A value of no fixed type: of the target's dtype, `dyn_dtype`.)
    var f = Fuser{ .cg = self, .dyn_dtype = nd.dtype };
    const l = try f.leaf(target);
    const r = try f.build(value);
    const body = try f.binop(op, l, r);
    // En la GPU: `a op= expr` es `out = a op expr` con `out` = `a`.
    if (nd.dtype == .f32 or nd.dtype == .f64 or nd.dtype == .i32) {
        var approx = false;
        const bop: ?spirv.Bin = switch (op) {
            .add => .add,
            .sub => .sub,
            .mul => .mul,
            .div => blk: {
                approx = true;
                break :blk .div;
            },
            else => null,
        };
        if (bop) |o| if (f.gpuExpr(target, &approx)) |tg| if (f.gpuExpr(value, &approx)) |ve| {
            if (f.gpuNode(.{ .bin = .{ .op = o, .a = tg, .b = ve } })) |root| {
                var ok = true;
                var n_arr: u32 = 0;
                var n_sc: u32 = 0;
                for (f.leaves.items, f.leaf_types.items) |lf, d| {
                    if (ndOfNode(self, lf) != null) {
                        n_arr += 1;
                        if (d != nd.dtype) ok = false;
                    } else n_sc += 1;
                }
                if (ok) {
                    const kern: spirv.Kernel = .{ .n_arrays = n_arr, .n_scalars = n_sc, .body = root, .f64 = nd.dtype == .f64, .int32 = nd.dtype == .i32 };
                    f.gpu_words = spirv.emitKernel(f.a(), kern) catch null;
                    f.gpu_approx = approx;
                    if (f.gpu_words != null) f.cuda_name = cudaName(f.a(), kern);
                }
            }
        };
    }
    const lam = try f.lambda(body, nd.dtype);
    const wr = try openInto(self);
    try self.emitExpr(target, scope);
    try self.ws(", ");
    try f.emitLeaves(scope);
    try self.w(", {s})", .{lam});
    try closeInto(self, wr);
    return true;
}

const Red = arrmod.Red;
const redOf = arrmod.reductionOf;

/// A reduction with `keepdims=True`: the reduced axes stay, of length 1.
fn emitReduceKeep(self: *Codegen, red: Red, src: *Node, axis: ?*Node, keepdims: ?*Node, scope: *Scope) CodegenError!void {
    const keep = if (keepdims) |k| k.kind == .bool_literal and k.data.bool_literal.value else false;
    if (!keep) return emitReduce(self, red, src, axis, scope);
    const nd = ndOfNode(self, src) orelse return CodegenError.UnsupportedConstruct;
    if (nd.ndim == 1 or isNone(axis)) {
        try self.w("__zy_arr_keep_all({d}, ", .{nd.ndim});
        try emitReduce(self, red, src, axis, scope);
        try self.ws(", ");
        try self.emitExpr(src, scope);
        try self.ws(")");
        return;
    }
    try self.w("__zy_arr_keep_axis({d}, ", .{nd.ndim});
    try emitReduce(self, red, src, axis, scope);
    try self.ws(", ");
    try self.emitExpr(axis.?, scope);
    try self.ws(")");
}

/// Una reducción sin eje: si el argumento es un árbol fusionable, sin crear
/// el array.
fn emitReduce(self: *Codegen, red: Red, src: *Node, axis: ?*Node, scope: *Scope) CodegenError!void {
    const nd = ndOfNode(self, src) orelse return CodegenError.UnsupportedConstruct;
    if (!isNone(axis)) {
        if (nd.ndim == 1) {
            // Sobre un vector, el eje 0 es todo el array.
        } else {
            try self.w("__zy_arr_red_axis(.{s}, ", .{@tagName(red)});
            try self.emitExpr(src, scope);
            try self.ws(", ");
            try self.emitExpr(axis.?, scope);
            try self.ws(")");
            return;
        }
    }
    if (isFusable(self, src)) {
        var f = Fuser{ .cg = self };
        const body = try f.build(src);
        const gred: ?spirv.Red = switch (red) {
            .sum, .mean => .sum,
            .min => .min,
            .max => .max,
            else => null,
        };
        if (gred) |g| f.gpuPlanOpt(src, nd.dtype, g);
        const lam = try f.lambda(body, nd.dtype);
        try self.w("__zy_arr_reduce(.{s}, {s}, {d}, ", .{ @tagName(red), nd.dtype.zig(), nd.ndim });
        try f.emitLeaves(scope);
        try self.w(", {s})", .{lam});
        return;
    }
    try self.w("__zy_arr_red(.{s}, ", .{@tagName(red)});
    try self.emitExpr(src, scope);
    try self.ws(")");
}

fn emitOrNull(self: *Codegen, n: ?*Node, scope: *Scope) CodegenError!void {
    if (isNone(n)) return self.ws("null");
    try self.emitExpr(n.?, scope);
}

fn emitOr(self: *Codegen, n: ?*Node, default: []const u8, scope: *Scope) CodegenError!void {
    if (n) |x| return self.emitExpr(x, scope);
    try self.ws(default);
}

/// El tipo de elemento y las dimensiones del resultado de un nodo.
fn resNd(self: *Codegen, n: *Node) CodegenError!arrmod.Nd {
    return ndOfNode(self, n) orelse CodegenError.UnsupportedConstruct;
}

// ── Punto de entrada ──────────────────────────────────────────────

/// Emite `node` si es una operación con arrays. Devuelve false si no lo es.
pub fn tryEmit(self: *Codegen, node: *Node, scope: *Scope) CodegenError!bool {
    for (self.arr_wrap) |w| if (w == node and ndOfNode(self, node) != null) {
        const saved = self.arr_wrap;
        self.arr_wrap = &.{};
        defer self.arr_wrap = saved;
        try self.ws("__zy_arr_items(");
        try self.emitExpr(node, scope);
        try self.ws(")");
        return true;
    };
    switch (node.kind) {
        .binary_op => {
            const b = node.data.binary_op;
            if (ndOfNode(self, node) == null) {
                // `a @ b` entre vectores da un escalar.
                if (b.op == .matmul and ndOfNode(self, b.left) != null and ndOfNode(self, b.right) != null) {
                    try emitCall2(self, "__zy_arr_matmul", b.left, b.right, scope);
                    return true;
                }
                return false;
            }
            if (b.op == .matmul) {
                try emitCall2(self, "__zy_arr_matmul", b.left, b.right, scope);
                return true;
            }
            try emitFused(self, node, scope);
            return true;
        },
        .unary_op => {
            if (ndOfNode(self, node) == null) return false;
            try emitFused(self, node, scope);
            return true;
        },
        .call => return emitCall(self, node, scope),
        .index => {
            const ix = node.data.index;
            if (ndOfNode(self, ix.target) == null) return false;
            try emitIndex(self, ix.target, ix.index, scope);
            return true;
        },
        .slice => {
            const s = node.data.slice;
            if (ndOfNode(self, s.target) == null) return false;
            try self.ws("__zy_arr_get(");
            try self.emitExpr(s.target, scope);
            try self.ws(", .{__arr_sl(");
            try emitOrNull(self, s.lower, scope);
            try self.ws(", ");
            try emitOrNull(self, s.upper, scope);
            try self.ws(", ");
            try emitOrNull(self, s.step, scope);
            try self.ws(")})");
            return true;
        },
        .member => {
            const m = node.data.member;
            const nd = ndOfNode(self, m.target) orelse return false;
            const eq = std.mem.eql;
            if (eq(u8, m.name, "T")) {
                try emitCall1(self, "__zy_arr_transpose", m.target, scope);
            } else if (eq(u8, m.name, "shape")) {
                try emitCall1(self, "__zy_arr_shape_tuple", m.target, scope);
            } else if (eq(u8, m.name, "ctypes")) {
                try emitCall1(self, "__zy_arr_ctypes", m.target, scope);
            } else if (eq(u8, m.name, "size")) {
                try self.ws("ZyInt.fromI64(@intCast(");
                try self.emitExpr(m.target, scope);
                try self.ws(".size()))");
            } else if (eq(u8, m.name, "itemsize")) {
                try self.w("ZyInt.fromI64({d})", .{nd.dtype.bits() / 8});
            } else if (eq(u8, m.name, "nbytes")) {
                try self.ws("ZyInt.fromI64(@intCast(");
                try self.emitExpr(m.target, scope);
                try self.w(".size() * {d}))", .{nd.dtype.bits() / 8});
            } else if (eq(u8, m.name, "ndim")) {
                // Rango dinámico: el que lleva el array.
                if (nd.ndim == arrmod.DYN) {
                    try self.ws("ZyInt.fromI64((");
                    try self.emitExpr(m.target, scope);
                    try self.ws(").rank)");
                    return true;
                }
                try self.w("ZyInt.fromI64({d})", .{nd.ndim});
            } else if (eq(u8, m.name, "dtype")) {
                try self.w("\"{s}\"", .{nd.dtype.pyName()});
            } else return false;
            return true;
        },
        else => return false,
    }
}

fn emitCall1(self: *Codegen, f: []const u8, a: *Node, scope: *Scope) CodegenError!void {
    try self.w("{s}(", .{f});
    try self.emitExpr(a, scope);
    try self.ws(")");
}

fn emitCall2(self: *Codegen, f: []const u8, a: *Node, b: *Node, scope: *Scope) CodegenError!void {
    try self.w("{s}(", .{f});
    try self.emitExpr(a, scope);
    try self.ws(", ");
    try self.emitExpr(b, scope);
    try self.ws(")");
}

/// Los componentes de un índice: `.{i, __arr_sl(...), ...}`.
fn emitIndexTuple(self: *Codegen, index: *Node, scope: *Scope) CodegenError!void {
    // A tuple held in a variable: its parts.
    if (index.kind != .tuple) if (self.typeOf(index)) |t| if (t.kind == .tuple) {
        try self.ws("__arr_ix(");
        try self.emitExpr(index, scope);
        try self.ws(")");
        return;
    };
    try self.ws(".{");
    if (index.kind == .tuple) {
        for (index.data.tuple.elements, 0..) |e, i| {
            if (i > 0) try self.ws(", ");
            try emitIndexComp(self, e, scope);
        }
    } else try emitIndexComp(self, index, scope);
    try self.ws("}");
}

fn emitIndexComp(self: *Codegen, e: *Node, scope: *Scope) CodegenError!void {
    // A list of integers among the parts of an index: as a vector.
    if (isIntList(self, e)) {
        try self.ws("__zy_arr_array(i64, 1, ");
        try self.emitExpr(e, scope);
        try self.ws(")");
        return;
    }
    // A boolean mask among the parts of an index: where it is true.
    if (ndOfNode(self, e)) |ix| if (ix.dtype == .bool) {
        try self.ws("__zy_arr_nonzero(");
        try self.emitExpr(e, scope);
        try self.ws(")[0]");
        return;
    };
    if (e.kind == .call and e.data.call.callee.kind == .identifier and
        std.mem.eql(u8, e.data.call.callee.data.identifier.name, "slice"))
    {
        const a = e.data.call.args;
        try self.ws("__arr_sl(");
        try emitOrNull(self, if (a.len > 0) a[0] else null, scope);
        try self.ws(", ");
        try emitOrNull(self, if (a.len > 1) a[1] else null, scope);
        try self.ws(", ");
        try emitOrNull(self, if (a.len > 2) a[2] else null, scope);
        try self.ws(")");
        return;
    }
    try self.emitExpr(e, scope);
}

fn sameTypes(self: *Codegen, xs: []*Node) bool {
    if (xs.len == 0) return true;
    const t0 = self.typeOf(xs[0]) orelse return false;
    for (xs[1..]) |x| {
        const t = self.typeOf(x) orelse return false;
        if (!t.eql(t0)) return false;
    }
    return true;
}

/// An index with an array of integers among its parts (advanced indexing).
fn hasIntArrayPart(self: *Codegen, index: *Node) bool {
    if (index.kind == .tuple) {
        // (A boolean mask among several parts counts too: its positions; a
        // list of integers, the vector it holds.)
        for (index.data.tuple.elements) |e| if (ndOfNode(self, e) != null or isIntList(self, e)) return true;
        return false;
    }
    // A tuple value (`m[math.ix_(r, c)]`).
    if (self.typeOf(index)) |t| if (t.kind == .tuple) {
        for (t.tuple_elems) |e| if (arrmod.ndOf(e)) |ix| if (ix.dtype != .bool) return true;
        return false;
    };
    if (ndOfNode(self, index)) |ix| return ix.dtype != .bool;
    return false;
}

fn isIntList(self: *Codegen, index: *Node) bool {
    const t = self.typeOf(index) orelse return false;
    return t.kind == .list and t.elem != null and t.elem.?.kind == .int;
}

fn emitIndex(self: *Codegen, target: *Node, index: *Node, scope: *Scope) CodegenError!void {
    // A part of no fixed type: the array's own `__getitem__` decides when it
    // runs (an element, a view, the items indices or a mask take), a value
    // of any type (arrays `indexType`).
    if (self.typeOf(index)) |it| if (arrmod.indexHasDynamic(it)) {
        const wr = (try exceptions.wrapForAny(self)) orelse exceptions.RaiseWrap{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
        try self.ws(wr.prefix);
        try self.ws("__zy_any_getitem_try(ZyAny.from(");
        try self.emitExpr(target, scope);
        try self.ws("), ZyAny.from(");
        try self.emitExpr(index, scope);
        try self.ws("))");
        try self.ws(wr.suffix);
        return;
    };
    // A list of integers: the vector of indices it holds.
    if (isIntList(self, index)) {
        try self.ws("__zy_arr_take(");
        try self.emitExpr(target, scope);
        try self.ws(", __zy_arr_array(i64, 1, ");
        try self.emitExpr(index, scope);
        try self.ws("))");
        return;
    }
    if (hasIntArrayPart(self, index)) {
        // A vector of indices over the first axis: the rows it names.
        // (A tuple value, `m[math.ix_(r, c)]`, is no vector: its parts.)
        if (index.kind != .tuple and (if (ndOfNode(self, index)) |ix| ix.ndim == 1 else false)) {
            try emitCall2(self, "__zy_arr_take", target, index, scope);
            return;
        }
        try self.ws("__zy_arr_fancy_get(");
        try self.emitExpr(target, scope);
        try self.ws(", ");
        if (index.kind != .tuple and self.typeOf(index) != null and self.typeOf(index).?.kind == .tuple) {
            try self.emitExpr(index, scope);
        } else try emitIndexTuple(self, index, scope);
        try self.ws(")");
        return;
    }
    if (ndOfNode(self, index)) |ix| {
        // Indices in an array of more axes: the result has its shape.
        if (ix.dtype != .bool and ix.ndim != 1 and ix.ndim != arrmod.DYN) {
            try self.ws("__zy_arr_fancy_get(");
            try self.emitExpr(target, scope);
            try self.ws(", .{");
            try self.emitExpr(index, scope);
            try self.ws("})");
            return;
        }
        try emitCall2(self, if (ix.dtype == .bool) "__zy_arr_mask_get" else "__zy_arr_take", target, index, scope);
        return;
    }
    // Dentro de un `try` que puede recoger el IndexError, la forma que lanza.
    if (try exceptions.wrapFor(self, "IndexError")) |wr| {
        try self.w("({s}__zy_arr_get_try(", .{wr.prefix});
        try self.emitExpr(target, scope);
        try self.ws(", ");
        try emitIndexTuple(self, index, scope);
        try self.w("){s})", .{wr.suffix});
        return;
    }
    try self.ws("__zy_arr_get(");
    try self.emitExpr(target, scope);
    try self.ws(", ");
    try emitIndexTuple(self, index, scope);
    try self.ws(")");
}

/// El destino de una asignación: `a[idx]` o `a[i:j]`. Devuelve false si no
/// es un ndarray.
pub fn emitSetTarget(self: *Codegen, tn: *Node, value: *Node, scope: *Scope) CodegenError!bool {
    switch (tn.kind) {
        .index => return emitSetIndex(self, tn.data.index.target, tn.data.index.index, value, scope),
        .slice => {
            const s = tn.data.slice;
            if (ndOfNode(self, s.target) == null) return false;
            const wr = try openInto(self);
            try self.ws("__zy_arr_get(");
            try self.emitExpr(s.target, scope);
            try self.ws(", .{__arr_sl(");
            try emitOrNull(self, s.lower, scope);
            try self.ws(", ");
            try emitOrNull(self, s.upper, scope);
            try self.ws(", ");
            try emitOrNull(self, s.step, scope);
            try self.ws(")}), .{");
            try self.emitExpr(value, scope);
            try self.ws("}, __ArrId)");
            try closeInto(self, wr);
            return true;
        },
        else => return false,
    }
}

/// `a[idx] = v` (una sentencia). Devuelve false si `a` no es un ndarray.
pub fn emitSetIndex(self: *Codegen, target: *Node, index: *Node, value: *Node, scope: *Scope) CodegenError!bool {
    if (ndOfNode(self, target) == null) return false;
    if (isIntList(self, index)) {
        try self.ws("__zy_arr_fancy_set(");
        try self.emitExpr(target, scope);
        try self.ws(", .{__zy_arr_array(i64, 1, ");
        try self.emitExpr(index, scope);
        try self.ws(")}, ");
        try self.emitExpr(value, scope);
        try self.ws(");\n");
        return true;
    }
    if (hasIntArrayPart(self, index)) {
        try self.ws("__zy_arr_fancy_set(");
        try self.emitExpr(target, scope);
        try self.ws(", ");
        try emitIndexTuple(self, index, scope);
        try self.ws(", ");
        try self.emitExpr(value, scope);
        try self.ws(");\n");
        return true;
    }
    if (ndOfNode(self, index)) |ix| {
        if (ix.dtype != .bool) return CodegenError.UnsupportedConstruct;
        try self.ws("__zy_arr_mask_set(");
        try self.emitExpr(target, scope);
        try self.ws(", ");
        try self.emitExpr(index, scope);
        try self.ws(", ");
        try self.emitExpr(value, scope);
        try self.ws(");\n");
        return true;
    }
    // Within a `try` whose handler takes it: the IndexError of an index
    // out of its axis, the ValueError of a value that does not fit.
    const wr = (try exceptions.wrapFor(self, "IndexError")) orelse (try exceptions.wrapFor(self, "ValueError"));
    if (wr) |w| try self.w("({s}__zy_arr_set_try(", .{w.prefix}) else try self.ws("__zy_arr_set(");
    try self.emitExpr(target, scope);
    try self.ws(", ");
    try emitIndexTuple(self, index, scope);
    try self.ws(", ");
    try self.emitExpr(value, scope);
    try self.ws(")");
    if (wr) |w| try self.w("{s})", .{w.suffix});
    try self.ws(";\n");
    return true;
}

/// `len(a)`.
pub fn emitLen(self: *Codegen, a: *Node, scope: *Scope) CodegenError!bool {
    if (ndOfNode(self, a) == null) return false;
    try self.ws("__zy_arr_len(");
    try self.emitExpr(a, scope);
    try self.ws(")");
    return true;
}

fn dtypeArg(self: *Codegen, n: *Node) Dtype {
    return (ndOfNode(self, n) orelse return .f64).dtype;
}

fn emitCall(self: *Codegen, node: *Node, scope: *Scope) CodegenError!bool {
    const c = node.data.call;
    const eq = std.mem.eql;
    if (c.callee.kind == .member) {
        const recv = c.callee.data.member.target;
        if (isRng(self, recv)) {
            try emitRng(self, node, recv, c.callee.data.member.name, scope);
            return true;
        }
        if (ndOfNode(self, recv) == null) return false;
        try emitMethod(self, node, recv, c.callee.data.member.name, scope);
        return true;
    }
    if (c.callee.kind != .identifier) return false;
    const nm = arrmod.symName(c.callee.data.identifier.name) orelse return false;
    // `math.sqrt(2.0)` y demás funciones escalares siguen su camino de
    // siempre: esto es solo para arrays (ver `useArrayPath`).
    {
        const ats = try self.arena.alloc(*const types.Type, c.args.len);
        for (c.args, 0..) |a, i| ats[i] = self.typeOf(a) orelse return false;
        if (!arrmod.useArrayPath(c.callee.data.identifier.name, ats, self.m.programHasArrays())) return false;
        // An array held as a dynamic value: by what it holds when it runs.
        // (What the call gives as the type it was given: `math.any(v)` is a
        // bool whatever `v` holds.)
        // (Or any function of an array held as a dynamic value, as the
        // monomorphizer types it: `expr_calls.zig`, its dynamic result.)
        const dyn_first = ats.len >= 1 and ats[0].kind == .dynamic and (self.typeOf(node) orelse ats[0]).kind == .dynamic;
        if (ats.len >= 1 and ((dynDispatched(nm) and arrmod.anyDynamicNoArray(ats)) or dyn_first)) {
            const rt = self.typeOf(node) orelse ats[0];
            if (rt.kind != .dynamic) try self.w("__zy_dyn_as({s}, ", .{try types.zigTypeName(self.arena, rt)});
            try self.w("__zy_math_dyn(\"{s}\", .{{", .{nm});
            for (c.args, 0..) |a, i| {
                if (i > 0) try self.ws(", ");
                try self.ws("ZyAny.from(");
                try self.emitExpr(a, scope);
                try self.ws(")");
            }
            try self.ws("}, __zy_kwdict(.{");
            for (c.kwargs, 0..) |k, i| {
                if (i > 0) try self.ws(", ");
                try self.w(".{{ \"{s}\", ", .{k.name});
                try self.emitExpr(k.value, scope);
                try self.ws(" }");
            }
            try self.ws("}))");
            if (rt.kind != .dynamic) try self.ws(")");
            return true;
        }
    }
    if (std.mem.startsWith(u8, nm, "random_")) {
        const rn = nm["random_".len..];
        if (arrmod.isR(rn, .default_rng)) {
            try self.ws("__zy_math_random_default_rng(");
            try emitOrNull(self, arg(c, 0, "seed"), scope);
            try self.ws(")");
            return true;
        }
        if (arrmod.isR(rn, .seed)) {
            // (No seed, or None: from the system's entropy.)
            const wrap = try exceptions.wrapFor(self, "ValueError");
            try self.ws(if (wrap) |wr| wr.prefix else "");
            try self.ws(if (wrap != null) "__zy_math_random_seed_try(" else "__zy_math_random_seed(");
            try emitOrNull(self, arg(c, 0, "seed"), scope);
            try self.ws(")");
            try self.ws(if (wrap) |wr| wr.suffix else "");
            return true;
        }
        try emitRng(self, node, null, rn, scope);
        return true;
    }
    if (std.mem.startsWith(u8, nm, "linalg_")) {
        const ln = nm["linalg_".len..];
        if (arrmod.isL(ln, .norm)) {
            if (kwArg(c, "axis")) |ax| {
                try emitCall2(self, "__zy_arr_norm_axis", c.args[0], ax, scope);
                return true;
            }
            try emitCall1(self, "__zy_arr_norm", c.args[0], scope);
        } else if (arrmod.isL(ln, .det)) {
            try emitCall1(self, "__zy_arr_det", c.args[0], scope);
        } else if (arrmod.isL(ln, .inv)) {
            try emitCall1(self, "__zy_arr_inv", c.args[0], scope);
        } else if (arrmod.isL(ln, .solve)) {
            try emitCall2(self, "__zy_arr_solve", c.args[0], c.args[1], scope);
        } else return CodegenError.UnsupportedConstruct;
        return true;
    }
    // Elemento a elemento.
    if (isFusable(self, node)) {
        try emitFused(self, node, scope);
        return true;
    }
    // La misma función sobre escalares (`math.sqrt(2.0)`): la función de
    // elementos aplicada una vez.
    if (isElementwiseFn(nm) and elementwiseArity(nm, c) and ndOfNode(self, node) == null and dtypeOfNode(self, node) != null) {
        const rd = dtypeOfNode(self, node).?;
        var f = Fuser{ .cg = self };
        const body = try f.call(nm, c);
        const lam = try f.lambda(body, rd);
        try self.w("__arr_py(@call(.always_inline, ({s}).F(1).f, __arr_prep(", .{lam});
        try f.emitLeaves(scope);
        try self.ws(")))");
        return true;
    }
    if (arrmod.is(nm, .allclose)) {
        // all(isclose(a, b)), sin crear el array de booleanos.
        var nd_max: u8 = 0;
        for (c.args[0..2]) |x| if (ndOfNode(self, x)) |xn| {
            nd_max = @max(nd_max, xn.ndim);
        };
        var f = Fuser{ .cg = self };
        const body = try f.call("isclose", c);
        const lam = try f.lambda(body, .bool);
        try self.w("__zy_arr_reduce(.all, bool, {d}, ", .{nd_max});
        try f.emitLeaves(scope);
        try self.w(", {s})", .{lam});
        return true;
    }
    // Funciones del runtime con uno o dos argumentos tal cual.
    const direct1 = [_]arrmod.Fn{ .unique, .median, .diff, .trace, .flip, .argwhere };
    for (direct1) |d1| if (eq(u8, nm, @tagName(d1))) {
        try emitCall1(self, try std.fmt.allocPrint(self.arena, "__zy_arr_{s}", .{nm}), c.args[0], scope);
        return true;
    };
    const direct2 = [_]arrmod.Fn{ .array_equal, .outer, .percentile, .quantile, .tile, .repeat, .meshgrid };
    for (direct2) |d2| if (eq(u8, nm, @tagName(d2))) {
        try emitCall2(self, try std.fmt.allocPrint(self.arena, "__zy_arr_{s}", .{nm}), c.args[0], c.args[1], scope);
        return true;
    };
    // `math.flatnonzero(a)`: the indices of what is not zero, of `a` as one
    // axis.
    if (arrmod.is(nm, .flatnonzero)) {
        const is_nd = if (self.typeOf(c.args[0])) |t| arrmod.ndOf(t) != null else false;
        try self.ws("__zy_arr_nonzero(__zy_arr_ravel(");
        if (!is_nd) try self.ws("__zy_arr_from_any(f64, ZyAny.from(");
        try self.emitExpr(c.args[0], scope);
        if (!is_nd) try self.ws("))");
        try self.ws("))[0]");
        return true;
    }
    if (arrmod.is(nm, .nonzero) or (arrmod.is(nm, .where) and c.args.len == 1)) {
        try emitCall1(self, "__zy_arr_nonzero", c.args[0], scope);
        return true;
    }
    // Reducciones.
    if (redOf(nm)) |red| {
        try emitReduceKeep(self, red, c.args[0], kwArg(c, "axis") orelse (if (c.args.len > 1) c.args[1] else null), kwArg(c, "keepdims"), scope);
        return true;
    }
    if (arrmod.is(nm, .std) or arrmod.is(nm, .@"var")) {
        try self.w("__zy_arr_{s}(", .{nm});
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        try emitOr(self, kwArg(c, "ddof"), "0", scope);
        try self.ws(")");
        return true;
    }
    // Construcción.
    if (arrmod.is(nm, .zeros) or arrmod.is(nm, .ones) or arrmod.is(nm, .empty)) {
        const nd = try resNd(self, node);
        try self.w("__zy_arr_{s}({s}, {d}, ", .{ nm, nd.dtype.zig(), nd.ndim });
        try self.emitExpr(arg(c, 0, "shape").?, scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .full)) {
        // A fill of no fixed type: the array of the dtype it gives.
        if (self.typeOf(node)) |rt| if (rt.kind == .dynamic) {
            const n = arrmod.shapeDims(self.typeOf(arg(c, 0, "shape").?) orelse return false) orelse return false;
            try self.w("__zy_arr_full_any({d}, ", .{n});
            try self.emitExpr(arg(c, 0, "shape").?, scope);
            try self.ws(", ZyAny.from(");
            try self.emitExpr(arg(c, 1, "fill_value").?, scope);
            try self.ws("))");
            return true;
        };
        const nd = try resNd(self, node);
        try self.w("__zy_arr_full({s}, {d}, ", .{ nd.dtype.zig(), nd.ndim });
        try self.emitExpr(arg(c, 0, "shape").?, scope);
        try self.ws(", ");
        try self.emitExpr(arg(c, 1, "fill_value").?, scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .zeros_like) or arrmod.is(nm, .ones_like) or arrmod.is(nm, .empty_like) or arrmod.is(nm, .full_like)) {
        // Of a number: a number (of the call's type).
        if (self.typeOf(node)) |rt| if (arrmod.ndOf(rt) == null) {
            try self.w("__zy_conv_as({s}, ", .{try types.zigTypeName(self.arena, rt)});
            if (arrmod.is(nm, .full_like)) try self.emitExpr(arg(c, 1, "fill_value").?, scope) else try self.ws(if (arrmod.is(nm, .ones_like)) "1" else "0");
            try self.ws(")");
            return true;
        };
        const nd = try resNd(self, node);
        try self.w("__zy_arr_full_like({s}, ", .{nd.dtype.zig()});
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        if (arrmod.is(nm, .full_like)) {
            try self.emitExpr(arg(c, 1, "fill_value").?, scope);
        } else try self.ws(if (arrmod.is(nm, .ones_like)) "1" else "0");
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .array) or arrmod.is(nm, .asarray)) {
        const nd = try resNd(self, node);
        try self.w("__zy_arr_array({s}, {d}, ", .{ nd.dtype.zig(), nd.ndim });
        try self.emitExpr(c.args[0], scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .ascontiguousarray)) {
        const nd = try resNd(self, node);
        try self.w("__zy_arr_ascontiguousarray({s}, {d}, ", .{ nd.dtype.zig(), nd.ndim });
        try self.emitExpr(c.args[0], scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .bincount) and kwArg(c, "weights") != null) {
        try self.ws("__zy_arr_bincount_w(");
        try self.emitExpr(arg(c, 0, "x").?, scope);
        try self.ws(", ");
        try self.emitExpr(kwArg(c, "weights").?, scope);
        try self.ws(", ");
        try emitOr(self, kwArg(c, "minlength"), "0", scope);
        try self.ws(")");
        return true;
    }
    if (std.mem.eql(u8, nm, "polynomial_legendre_leggauss")) {
        try emitCall1(self, "__zy_arr_leggauss", arg(c, 0, "deg").?, scope);
        return true;
    }
    if (arrmod.is(nm, .copyto)) {
        try self.ws("__zy_arr_copyto(");
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        try self.emitExpr(arg(c, 1, "src").?, scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .searchsorted)) {
        try self.ws("__zy_arr_searchsorted(");
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        try self.emitExpr(arg(c, 1, "v").?, scope);
        try self.ws(", ");
        // (`side='left'` unless it says `'right'`.)
        if (arg(c, 2, "side")) |sd| {
            try self.ws("!std.mem.eql(u8, __zy_conv_as([]const u8, ");
            try self.emitExpr(sd, scope);
            try self.ws("), \"right\")");
        } else try self.ws("true");
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .isin)) {
        try self.ws("__zy_arr_isin(");
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        try self.emitExpr(arg(c, 1, "test_elements").?, scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .moveaxis)) {
        try self.ws("__zy_arr_moveaxis(");
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        try self.emitExpr(arg(c, 1, "source").?, scope);
        try self.ws(", ");
        try self.emitExpr(arg(c, 2, "destination").?, scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .pad)) {
        try self.ws("__zy_arr_pad(");
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        try self.emitExpr(arg(c, 1, "pad_width").?, scope);
        try self.ws(", ");
        try emitOr(self, kwArg(c, "constant_values"), "0", scope);
        try self.ws(", ");
        if (arg(c, 2, "mode")) |m| try self.emitExpr(m, scope) else try self.ws("\"constant\"");
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .column_stack)) {
        try self.ws("__zy_arr_column_stack(");
        try self.emitExpr(c.args[0], scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .einsum)) {
        const rt = self.typeOf(node) orelse return CodegenError.UnsupportedConstruct;
        const spec = c.args[0].data.string_literal.value;
        const d: arrmod.Dtype = if (arrmod.ndOf(rt)) |x| x.dtype else arrmod.scalarDtype(rt) orelse .f64;
        try self.w("__zy_arr_einsum({s}, \"{s}\", .{{", .{ d.zig(), spec });
        for (c.args[1..], 0..) |o, i| {
            if (i > 0) try self.ws(", ");
            try self.emitExpr(o, scope);
        }
        try self.ws("})");
        return true;
    }
    if (arrmod.is(nm, .take_along_axis)) {
        try self.ws("__zy_arr_take_along_axis(");
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        try self.emitExpr(arg(c, 1, "indices").?, scope);
        try self.ws(", ");
        try self.emitExpr(arg(c, 2, "axis").?, scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .put_along_axis)) {
        try self.ws("__zy_arr_put_along_axis(");
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        try self.emitExpr(arg(c, 1, "indices").?, scope);
        try self.ws(", ");
        try self.emitExpr(arg(c, 2, "values").?, scope);
        try self.ws(", ");
        try self.emitExpr(arg(c, 3, "axis").?, scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .nan_to_num)) {
        try self.ws("__zy_arr_nan_to_num(");
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        try emitOr(self, kwArg(c, "nan"), "0.0", scope);
        try self.ws(", ");
        try emitOrNull(self, kwArg(c, "posinf"), scope);
        try self.ws(", ");
        try emitOrNull(self, kwArg(c, "neginf"), scope);
        try self.ws(")");
        return true;
    }
    inline for (.{ "nanmax", "nanmin", "nansum", "nanmean" }) |f| {
        if (arrmod.is(nm, @field(arrmod.Fn, f))) {
            try emitCall1(self, "__zy_arr_" ++ f, c.args[0], scope);
            return true;
        }
    }
    if (arrmod.is(nm, .average)) {
        const ax = arg(c, 1, "axis");
        if (ax == null or isNone(ax)) return CodegenError.UnsupportedConstruct;
        const nd = try resNd(self, node);
        try self.w("__zy_arr_average({s}, ", .{nd.dtype.zig()});
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        try self.emitExpr(ax.?, scope);
        try self.ws(", ");
        try emitOrNull(self, arg(c, 2, "weights"), scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .tensordot)) {
        const nd = try resNd(self, node);
        const axes = arg(c, 2, "axes") orelse return CodegenError.UnsupportedConstruct;
        if (axes.kind != .tuple or axes.data.tuple.elements.len != 2) return CodegenError.UnsupportedConstruct;
        try self.w("{s}({s}, ", .{ if (nd.ndim == arrmod.DYN) "__zy_arr_tensordot_dyn" else "__zy_arr_tensordot", nd.dtype.zig() });
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        try self.emitExpr(c.args[1], scope);
        try self.ws(", ");
        try self.emitExpr(axes.data.tuple.elements[0], scope);
        try self.ws(", ");
        try self.emitExpr(axes.data.tuple.elements[1], scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .triu_indices)) {
        try self.ws("__zy_arr_triu_indices(");
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        try emitOr(self, arg(c, 1, "k"), "0", scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .ix_)) {
        try emitCall2(self, "__zy_arr_ix2", c.args[0], c.args[1], scope);
        return true;
    }
    if (arrmod.is(nm, .broadcast_to)) {
        const nd = try resNd(self, node);
        try self.w("__zy_arr_broadcast_to({d}, ", .{nd.ndim});
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        try self.emitExpr(arg(c, 1, "shape").?, scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .bincount)) {
        try self.ws("__zy_arr_bincount(");
        try self.emitExpr(arg(c, 0, "x").?, scope);
        try self.ws(", ");
        try emitOr(self, arg(c, 1, "minlength"), "0", scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.dtypeCall(nm)) |d| {
        if (ndOfNode(self, c.args[0])) |_| {
            const nd = try resNd(self, node);
            try self.w("__arr_nd_conv(ZyNd({s}, {d}), ", .{ d.zig(), nd.ndim });
        } else try self.w("__zy_arr_scalar_of({s}, ", .{d.zig()});
        try self.emitExpr(c.args[0], scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .load)) {
        try emitCall1(self, "__zy_arr_load", c.args[0], scope);
        return true;
    }
    if (arrmod.is(nm, .save)) {
        try emitCall2(self, "__zy_arr_save", c.args[0], arg(c, 1, "arr").?, scope);
        return true;
    }
    if (arrmod.is(nm, .fill_diagonal)) {
        try emitCall2(self, "__zy_arr_fill_diagonal", c.args[0], arg(c, 1, "val").?, scope);
        return true;
    }
    if (arrmod.is(nm, .copy)) {
        try emitCall1(self, "__zy_arr_copy", c.args[0], scope);
        return true;
    }
    if (arrmod.is(nm, .arange)) {
        const nd = try resNd(self, node);
        try self.w("__zy_arr_arange({s}, ", .{nd.dtype.zig()});
        const start = arg(c, 0, "start");
        const stop = arg(c, 1, "stop");
        if (stop == null) {
            try self.ws("0, ");
            try self.emitExpr(start.?, scope);
        } else {
            try self.emitExpr(start.?, scope);
            try self.ws(", ");
            try self.emitExpr(stop.?, scope);
        }
        try self.ws(", ");
        try emitOr(self, arg(c, 2, "step"), "1", scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .linspace)) {
        try self.ws("__zy_arr_linspace(");
        try self.emitExpr(arg(c, 0, "start").?, scope);
        try self.ws(", ");
        try self.emitExpr(arg(c, 1, "stop").?, scope);
        try self.ws(", ");
        try emitOr(self, arg(c, 2, "num"), "50", scope);
        try self.ws(", ");
        if (arg(c, 3, "endpoint")) |e| try self.emitTruthy(e, scope) else try self.ws("true");
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .eye) or arrmod.is(nm, .identity)) {
        const nd = try resNd(self, node);
        try self.w("__zy_arr_eye({s}, ", .{nd.dtype.zig()});
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        if (arrmod.is(nm, .eye)) {
            try emitOrNull(self, arg(c, 1, "M"), scope);
            try self.ws(", ");
            try emitOr(self, arg(c, 2, "k"), "0", scope);
        } else try self.ws("null, 0");
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .dot) or arrmod.is(nm, .matmul)) {
        try emitCall2(self, "__zy_arr_matmul", c.args[0], c.args[1], scope);
        return true;
    }
    if (arrmod.is(nm, .cumsum) or arrmod.is(nm, .cumprod)) {
        const ax = arg(c, 1, "axis");
        const multi = if (ndOfNode(self, c.args[0])) |x| x.ndim != 1 else false;
        try self.w("__zy_arr_cum{s}({s}, ", .{ if (!isNone(ax) and multi) "_axis" else "", if (arrmod.is(nm, .cumprod)) "true" else "false" });
        try self.emitExpr(c.args[0], scope);
        if (!isNone(ax) and multi) {
            try self.ws(", ");
            try self.emitExpr(ax.?, scope);
        }
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .argsort)) {
        // (`argsort(a, axis=-1, kind=None)`: every kind sorts stably here.)
        try self.ws("__zy_arr_argsort(");
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        try emitOr(self, arg(c, 1, "axis"), "-1", scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .sort) or arrmod.is(nm, .ravel) or arrmod.is(nm, .transpose)) {
        try self.w("__zy_arr_{s}(", .{nm});
        try self.emitExpr(c.args[0], scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .reshape)) {
        const nd = try resNd(self, node);
        try self.w("__zy_arr_reshape({d}, ", .{nd.ndim});
        try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        try self.emitExpr(arg(c, 1, "shape").?, scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .concatenate)) {
        // Parts of no fixed type: when it runs (`__zy_arr_concat_any`).
        if (self.typeOf(node)) |rt| if (rt.kind == .dynamic and c.args[0].kind == .tuple) {
            try self.ws("__zy_arr_concat_any(.{");
            for (c.args[0].data.tuple.elements, 0..) |e, i| {
                if (i > 0) try self.ws(", ");
                try self.ws("ZyAny.from(");
                try self.emitExpr(e, scope);
                try self.ws(")");
            }
            try self.ws("}, ");
            try emitOr(self, arg(c, 1, "axis"), "0", scope);
            try self.ws(")");
            return true;
        };
        try self.ws("__zy_arr_concatenate(");
        if (c.args[0].kind == .tuple and !sameTypes(self, c.args[0].data.tuple.elements)) {
            // Parts of different types (a list and an array): each one as
            // an array of the result's type.
            const nd = try resNd(self, node);
            try self.ws(".{");
            for (c.args[0].data.tuple.elements, 0..) |e, i| {
                if (i > 0) try self.ws(", ");
                try self.w("__zy_arr_array({s}, {d}, ", .{ nd.dtype.zig(), nd.ndim });
                try self.emitExpr(e, scope);
                try self.ws(")");
            }
            try self.ws("}");
        } else try self.emitExpr(c.args[0], scope);
        try self.ws(", ");
        try emitOr(self, arg(c, 1, "axis"), "0", scope);
        try self.ws(")");
        return true;
    }
    if (arrmod.is(nm, .stack) or arrmod.is(nm, .vstack)) {
        const nd = try resNd(self, node);
        // Items of any type: the array they make (`math.asarray` of them).
        if (self.typeOf(c.args[0])) |t| {
            const e = if (t.kind == .list) t.elem.? else t.tuple_elems[0];
            if (e.kind == .dynamic) {
                try self.ws("__zy_arr_from_any(f64, ZyAny.from(");
                try self.emitExpr(c.args[0], scope);
                try self.ws("))");
                return true;
            }
        }
        const src_nd = blk: {
            const t = self.typeOf(c.args[0]) orelse return CodegenError.UnsupportedConstruct;
            const e = if (t.kind == .list) t.elem.? else t.tuple_elems[0];
            break :blk arrmod.ndOf(e).?;
        };
        // Of a rank known when the program runs: one more dimension or the
        // concatenation (`vstack` of 2-d items), as the rank then says.
        if (src_nd.ndim == arrmod.DYN) {
            try self.ws("__zy_arr_stack_dyn(");
            try self.emitExpr(c.args[0], scope);
            try self.w(", {})", .{arrmod.is(nm, .vstack)});
        } else if (src_nd.ndim == nd.ndim) {
            try self.ws("__zy_arr_concatenate(");
            try self.emitExpr(c.args[0], scope);
            try self.ws(", 0)");
        } else {
            try emitCall1(self, "__zy_arr_stack", c.args[0], scope);
        }
        return true;
    }
    if (arrmod.is(nm, .hstack)) {
        const nd = try resNd(self, node);
        try self.ws("__zy_arr_concatenate(");
        try self.emitExpr(c.args[0], scope);
        try self.w(", {d})", .{if (nd.ndim == 1) @as(u8, 0) else 1});
        return true;
    }
    try self.w("@compileError(\"math.{s}() is not supported yet in Zython\")", .{nm});
    return true;
}

fn emitMethod(self: *Codegen, node: *Node, recv: *Node, name: []const u8, scope: *Scope) CodegenError!void {
    const c = node.data.call;
    const eq = std.mem.eql;
    if (isFusable(self, node)) return emitFused(self, node, scope);
    if (redOf(name)) |red| return emitReduceKeep(self, red, recv, arg(c, 0, "axis"), kwArg(c, "keepdims"), scope);
    if (eq(u8, name, "std") or eq(u8, name, "var")) {
        try self.w("__zy_arr_{s}(", .{name});
        try self.emitExpr(recv, scope);
        try self.ws(", ");
        try emitOr(self, kwArg(c, "ddof"), "0", scope);
        try self.ws(")");
        return;
    }
    if (eq(u8, name, "reshape")) {
        const nd = try resNd(self, node);
        try self.w("__zy_arr_reshape({d}, ", .{nd.ndim});
        try self.emitExpr(recv, scope);
        try self.ws(", ");
        if (c.args.len == 1) {
            try self.emitExpr(c.args[0], scope);
        } else {
            try self.ws(".{");
            for (c.args, 0..) |a, i| {
                if (i > 0) try self.ws(", ");
                try self.emitExpr(a, scope);
            }
            try self.ws("}");
        }
        try self.ws(")");
        return;
    }
    if (eq(u8, name, "argsort")) {
        try self.ws("__zy_arr_argsort(");
        try self.emitExpr(recv, scope);
        try self.ws(", ");
        try emitOr(self, arg(c, 0, "axis"), "-1", scope);
        try self.ws(")");
        return;
    }
    if (eq(u8, name, "copy") or eq(u8, name, "flatten") or eq(u8, name, "ravel") or eq(u8, name, "transpose") or
        eq(u8, name, "tolist") or eq(u8, name, "tobytes"))
    {
        try self.w("__zy_arr_{s}(", .{name});
        try self.emitExpr(recv, scope);
        try self.ws(")");
        return;
    }
    if (eq(u8, name, "view")) {
        const nd = try resNd(self, node);
        try self.w("__zy_arr_view({s}, ", .{nd.dtype.zig()});
        try self.emitExpr(recv, scope);
        try self.ws(")");
        return;
    }
    if (eq(u8, name, "sort")) {
        try emitCall1(self, "__zy_arr_sort_inplace", recv, scope);
        return;
    }
    if (eq(u8, name, "fill")) {
        try emitCall2(self, "__zy_arr_fill", recv, c.args[0], scope);
        return;
    }
    if (eq(u8, name, "item")) {
        try self.ws("__arr_py(");
        try self.emitExpr(recv, scope);
        try self.ws(".contiguous().data[0])");
        return;
    }
    if (eq(u8, name, "dot")) {
        try emitCall2(self, "__zy_arr_matmul", recv, c.args[0], scope);
        return;
    }
    if (eq(u8, name, "cumsum") or eq(u8, name, "cumprod")) {
        const ax = arg(c, 0, "axis");
        const multi = if (ndOfNode(self, recv)) |x| x.ndim != 1 else false;
        try self.w("__zy_arr_cum{s}({s}, ", .{ if (!isNone(ax) and multi) "_axis" else "", if (eq(u8, name, "cumprod")) "true" else "false" });
        try self.emitExpr(recv, scope);
        if (!isNone(ax) and multi) {
            try self.ws(", ");
            try self.emitExpr(ax.?, scope);
        }
        try self.ws(")");
        return;
    }
    try self.w("@compileError(\"array.{s}() is not supported yet in Zython\")", .{name});
}

/// Un método del generador (`rng.random(n)`) o una función de
/// `math.random` (con el generador global).
fn emitRng(self: *Codegen, node: *Node, recv: ?*Node, name: []const u8, scope: *Scope) CodegenError!void {
    const c = node.data.call;
    const nd = ndOfNode(self, node);
    const Emit = struct {
        fn rng(cg: *Codegen, r: ?*Node, sc: *Scope) CodegenError!void {
            if (r) |x| try cg.emitExpr(x, sc) else try cg.ws("__arr_grng()");
        }
    };
    if (arrmod.isR(name, .random) or arrmod.isR(name, .random_sample) or arrmod.isR(name, .rand) or
        arrmod.isR(name, .standard_normal) or arrmod.isR(name, .randn))
    {
        const normal = arrmod.isR(name, .standard_normal) or arrmod.isR(name, .randn);
        if (nd) |d| {
            try self.w("__zy_arr_rand_{s}({d}, ", .{ if (normal) "normal" else "random", d.ndim });
            try Emit.rng(self, recv, scope);
            if (normal) try self.ws(", 0, 1");
            try self.ws(", ");
            if (arrmod.isR(name, .rand) or arrmod.isR(name, .randn)) {
                try self.ws(".{");
                for (c.args, 0..) |a, i| {
                    if (i > 0) try self.ws(", ");
                    try self.emitExpr(a, scope);
                }
                try self.ws("}");
            } else try self.emitExpr(arg(c, 0, "size").?, scope);
            try self.ws(")");
        } else {
            try self.w("__zy_arr_rand_{s}1(", .{if (normal) "normal" else "random"});
            try Emit.rng(self, recv, scope);
            if (normal) try self.ws(", 0, 1");
            try self.ws(")");
        }
        return;
    }
    if (arrmod.isR(name, .normal) or arrmod.isR(name, .uniform)) {
        const is_n = arrmod.isR(name, .normal);
        const p0 = arg(c, 0, if (is_n) "loc" else "low");
        const p1 = arg(c, 1, if (is_n) "scale" else "high");
        if (nd) |d| {
            try self.w("__zy_arr_rand_{s}({d}, ", .{ name, d.ndim });
        } else try self.w("__zy_arr_rand_{s}1(", .{name});
        try Emit.rng(self, recv, scope);
        try self.ws(", ");
        try emitOr(self, p0, if (is_n) "0" else "0", scope);
        try self.ws(", ");
        try emitOr(self, p1, "1", scope);
        if (nd != null) {
            try self.ws(", ");
            try self.emitExpr(arg(c, 2, "size").?, scope);
        }
        try self.ws(")");
        return;
    }
    if (arrmod.isR(name, .exponential)) {
        if (nd) |d| {
            try self.w("__zy_arr_rand_exponential({d}, ", .{d.ndim});
        } else try self.ws("__zy_arr_rand_exponential1(");
        try Emit.rng(self, recv, scope);
        try self.ws(", ");
        try emitOr(self, arg(c, 0, "scale"), "1", scope);
        if (nd != null) {
            try self.ws(", ");
            try self.emitExpr(arg(c, 1, "size").?, scope);
        }
        try self.ws(")");
        return;
    }
    if (arrmod.isR(name, .integers) or arrmod.isR(name, .randint)) {
        // (Its ValueError, within a `try` that may catch it, as it raises.)
        const wr = try exceptions.wrapFor(self, "ValueError");
        if (wr) |x| try self.w("({s}", .{x.prefix});
        const tr: []const u8 = if (wr != null) "_try" else "";
        if (nd) |d| {
            try self.w("__zy_arr_rand_integers{s}({s}, {d}, ", .{ tr, d.dtype.zig(), d.ndim });
        } else try self.w("__zy_arr_rand_integers1{s}(", .{tr});
        try Emit.rng(self, recv, scope);
        try self.ws(", ");
        try self.emitExpr(arg(c, 0, "low").?, scope);
        try self.ws(", ");
        try emitOrNull(self, arg(c, 1, "high"), scope);
        if (nd != null) {
            try self.ws(", ");
            try self.emitExpr(arg(c, 2, "size").?, scope);
        }
        // (`integers(low, high, size, dtype, endpoint)`; `randint` has none.)
        try self.ws(", ");
        const endpoint = if (arrmod.isR(name, .integers)) arg(c, 4, "endpoint") else null;
        if (endpoint) |e| try self.emitTruthy(e, scope) else try self.ws("false");
        try self.ws(")");
        if (wr) |x| try self.w("{s})", .{x.suffix});
        return;
    }
    if (arrmod.isR(name, .choice)) {
        const wr = try exceptions.wrapFor(self, "ValueError");
        if (wr) |x| try self.w("({s}", .{x.prefix});
        const tr: []const u8 = if (wr != null) "_try" else "";
        if (nd) |d| {
            try self.w("__zy_arr_rand_choice_n{s}({d}, ", .{ tr, d.ndim });
        } else try self.w("__zy_arr_rand_choice{s}(", .{tr});
        try Emit.rng(self, recv, scope);
        try self.ws(", ");
        // (A list of numbers: as the array of them, `choice(avail, 3)`.)
        const src_list: ?arrmod.Nd = if (self.typeOf(c.args[0])) |t0| (if (t0.kind == .list) arrmod.nestedListNd(t0) else null) else null;
        if (src_list) |sl| try self.w("__zy_arr_array({s}, {d}, ", .{ sl.dtype.zig(), sl.ndim });
        try self.emitExpr(c.args[0], scope);
        if (src_list != null) try self.ws(")");
        if (nd != null) {
            // (`choice(a, size, replace, p, axis, shuffle)`.)
            try self.ws(", ");
            try self.emitExpr(arg(c, 1, "size").?, scope);
            try self.ws(", ");
            if (arg(c, 2, "replace")) |e| try self.emitTruthy(e, scope) else try self.ws("true");
            try self.ws(", ");
            try emitOrNull(self, arg(c, 3, "p"), scope);
            try self.ws(", ");
            if (arg(c, 5, "shuffle")) |e| try self.emitTruthy(e, scope) else try self.ws("true");
        } else {
            // (One without `size`: as one with replacement.)
            try self.ws(", ");
            try emitOrNull(self, arg(c, 3, "p"), scope);
        }
        try self.ws(")");
        if (wr) |x| try self.w("{s})", .{x.suffix});
        return;
    }
    if (arrmod.isR(name, .shuffle) or arrmod.isR(name, .permutation)) {
        try self.w("__zy_arr_rand_{s}(", .{name});
        try Emit.rng(self, recv, scope);
        try self.ws(", ");
        try self.emitExpr(c.args[0], scope);
        try self.ws(")");
        return;
    }
    try self.w("@compileError(\"math.random.{s}() is not supported yet in Zython\")", .{name});
}
