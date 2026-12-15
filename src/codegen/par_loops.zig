//! Bucles `par(...)` (la forma de Python del `@par` de Codon): los tramos en
//! paralelo.
//!
//! El desugar (`parLoops`) deja el bucle como
//! `[__zy_parfn_N(c[0], c[1], c[2], ...) for c in __zy_par_chunks(...)]`:
//! una llamada por tramo a una función que procesa ese tramo y devuelve sus
//! reducciones. Si esa función es de cálculo puro (codegen/nogil.zig) y no
//! lanza, los tramos se reparten entre núcleos sin el GIL
//! (`__zy_par_chunks_run`); si no, la comprehension corre en serie, con el
//! mismo resultado.

const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const codegen = @import("mod.zig");
const nogil_mod = @import("nogil.zig");
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Node = ast.Node;
const Scope = @import("scope.zig").Scope;

pub fn tryEmit(cg: *Codegen, node: *Node, et: []const u8, scope: *Scope) CodegenError!bool {
    const comp = node.data.list_comp;
    if (comp.clauses.len != 1 or comp.clauses[0].cond != null) return false;
    const it = comp.clauses[0].iter;
    if (it.kind != .call or it.data.call.callee.kind != .identifier) return false;
    if (!std.mem.eql(u8, it.data.call.callee.data.identifier.name, "__zy_par_chunks")) return false;
    const el = comp.element;
    if (el.kind != .call or el.data.call.callee.kind != .identifier) return false;
    const fname = el.data.call.callee.data.identifier.name;
    if (el.data.call.args.len < 3) return false;
    // La especialización de la función del tramo.
    var inst: ?@import("../mono.zig").Instance = null;
    for (cg.m.instances.items) |i| {
        if (std.mem.eql(u8, i.mangled_name, fname) or std.mem.eql(u8, i.base_name, fname)) {
            if (inst != null) {
                if (@import("../mono/instances.zig").trace_dyn) std.debug.print("zy: par loop in series: {s} has several specializations\n", .{fname});
                return false;
            }
            inst = i;
        }
    }
    const fi = inst orelse return false;
    // A tranche that may raise (a division, an index): the first exception
    // stops the others and is raised here, after they end.
    const raises = if (cg.raise_funcs) |rf| rf.contains(fi.mangled_name) else false;
    if (!nogil_mod.targetIsNogil(cg, fi.mangled_name)) {
        // `ZY_TRACE_DYN=1`: why a parallel loop runs in series.
        if (@import("../mono/instances.zig").trace_dyn) std.debug.print("zy: par loop in series: {s} needs the GIL\n", .{fi.mangled_name});
        return false;
    }
    const it_ty = cg.typeOf(it) orelse return false;
    const ch_ty = it_ty.elem orelse return false;
    const ch = try types.zigTypeName(cg.arena, ch_ty);
    const extra = el.data.call.args[3..];
    const n = cg.tmp_counter;
    cg.tmp_counter += 1;
    const rw: @import("exceptions.zig").RaiseWrap = if (!raises) .{ .prefix = "", .suffix = "" } else if (cg.cur_can_raise or cg.cur_try_label != null)
        try @import("exceptions.zig").raiseWrap(cg)
    else
        .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
    try cg.w("__par{d}: {{ const __pch{d} = ", .{ n, n });
    try cg.emitExpr(it, scope);
    try cg.w("; const __pcs{d} = @constCast(&__pch{d}).slice(); var __pout{d} = ZyList({s}).init(); __pout{d}.items.resize(__zy_coll_alloc(), __pcs{d}.len) catch @panic(\"MemoryError\"); ", .{ n, n, n, et, n, n });
    try cg.w("const __PC{d} = struct {{ ", .{n});
    for (extra, 0..) |_, k| {
        const pty = if (k + 3 < fi.params.len) fi.params[k + 3].ty else return false;
        try cg.w("a{d}: {s}, ", .{ k, try cg.paramTypeName(pty) });
    }
    try cg.w("fn f(ch: {s}, c: *const @This()) {s}{s} {{ ", .{ ch, if (raises) "__zy_RErr!" else "", et });
    if (extra.len == 0) try cg.ws("_ = c; ");
    try cg.w("return {s}(ch[0], ch[1], ch[2]", .{fi.mangled_name});
    for (extra, 0..) |_, k| try cg.w(", c.a{d}", .{k});
    try cg.ws("); } }; ");
    try cg.w("const __pc{d}: __PC{d} = .{{ ", .{ n, n });
    for (extra, 0..) |e, k| {
        try cg.w(".a{d} = ", .{k});
        try cg.emitExpr(e, scope);
        try cg.ws(", ");
    }
    try cg.ws("}; ");
    if (raises) {
        try cg.w("{s}__zy_par_chunks_run_try({s}, {s}, __pcs{d}, __pout{d}.items.items, __PC{d}, &__pc{d}, __PC{d}.f){s}; break :__par{d} __pout{d}; }}", .{ rw.prefix, ch, et, n, n, n, n, n, rw.suffix, n, n });
    } else try cg.w("__zy_par_chunks_run({s}, {s}, __pcs{d}, __pout{d}.items.items, __PC{d}, &__pc{d}, __PC{d}.f); break :__par{d} __pout{d}; }}", .{ ch, et, n, n, n, n, n, n, n });
    return true;
}
