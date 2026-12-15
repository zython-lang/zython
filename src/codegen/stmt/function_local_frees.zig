//! Freeing a function's locals on return (`defer`), and which parameters
//! escape the function.
//!
//! Part of `stmt.zig` (split from it; the index re-exports every name).

const std = @import("std");
const desugar = @import("../../desugar.zig");
const ast = @import("../../ast.zig");
const types = @import("../../types.zig");
const stdlib = @import("../../stdlib/mod.zig");
const arrmod = @import("../../stdlib/arrays.zig");
const static_none = @import("../../static_none.zig");
const mono = @import("../../mono.zig");
const Node = ast.Node;
const Type = types.Type;
const codegen = @import("../mod.zig");
const Codegen = codegen.Codegen;
const CodegenError = codegen.CodegenError;
const Scope = @import("../scope.zig").Scope;
const exceptions = @import("../exceptions.zig");
const call_mod = @import("../call.zig");
const spmd = @import("../spmd.zig");
const par_obj = @import("../par_obj.zig");
const lambda = @import("../lambda.zig");
const coll = @import("../collections.zig");
const expr_mod = @import("../expr.zig");
const owned_elems_mod = @import("../owned_elems.zig");
const shortCircuit = @import("none_narrowing.zig").shortCircuit;
const decideNone = @import("none_narrowing.zig").decideNone;
const fieldNoneTest = @import("none_narrowing.zig").fieldNoneTest;
const NoneCtx = @import("none_narrowing.zig").NoneCtx;
const emitLoopElseWrapper = @import("control_flow.zig").emitLoopElseWrapper;
const emitStmt = @import("../stmt.zig").emitStmt;
const singleRaiseLine = @import("../stmt.zig").singleRaiseLine;
const emitStmtImpl = @import("../stmt.zig").emitStmtImpl;
const emitAssignStmt = @import("assign.zig").emitAssignStmt;
const emitAugAssignStmt = @import("aug_assign.zig").emitAugAssignStmt;
const emitAssertStmt = @import("control_flow.zig").emitAssertStmt;
const emitReturnStmt = @import("control_flow.zig").emitReturnStmt;
const emitIfStmt = @import("control_flow.zig").emitIfStmt;
const emitWhileStmt = @import("control_flow.zig").emitWhileStmt;
const emitForStmt = @import("for_loops.zig").emitForStmt;
const emitTupleUnpackStmt = @import("unpack_and_del.zig").emitTupleUnpackStmt;
const emitDelStmt = @import("unpack_and_del.zig").emitDelStmt;
const emitExprStmt = @import("control_flow.zig").emitExprStmt;
const exitExtraParamCount = @import("with_stmt.zig").exitExtraParamCount;
const emitWith = @import("with_stmt.zig").emitWith;
const emitElemsAsList = @import("assign.zig").emitElemsAsList;
const emitWalrusDecls = @import("blocks_and_hoisting.zig").emitWalrusDecls;
const collectGlobalNames = @import("blocks_and_hoisting.zig").collectGlobalNames;
const isForTarget = @import("blocks_and_hoisting.zig").isForTarget;
const readsBeforeRebind = @import("blocks_and_hoisting.zig").readsBeforeRebind;
const hoistBranchVars = @import("blocks_and_hoisting.zig").hoistBranchVars;
const HoistName = @import("blocks_and_hoisting.zig").HoistName;
const unpackedElemType = @import("blocks_and_hoisting.zig").unpackedElemType;
const collectBranchFirstAssigns = @import("blocks_and_hoisting.zig").collectBranchFirstAssigns;
const emitBlockWithGlobals = @import("blocks_and_hoisting.zig").emitBlockWithGlobals;
const emitBlock = @import("blocks_and_hoisting.zig").emitBlock;
const emitDictSlotIdiom = @import("dict_slot_idiom.zig").emitDictSlotIdiom;
const simpleKey = @import("dict_slot_idiom.zig").simpleKey;
const sameKey = @import("dict_slot_idiom.zig").sameKey;
const slotExprOk = @import("dict_slot_idiom.zig").slotExprOk;
const stmtCanReachRaise = @import("raise_reach.zig").stmtCanReachRaise;
const exprCanReachRaise = @import("raise_reach.zig").exprCanReachRaise;
const pureExpr = @import("raise_reach.zig").pureExpr;
const emitRangeFor = @import("range_loops.zig").emitRangeFor;
const emitNativeListReduction = @import("range_loops.zig").emitNativeListReduction;
const emitCountedWhile = @import("range_loops.zig").emitCountedWhile;
const pureCountExpr = @import("loop_analysis.zig").pureCountExpr;
const newNode = @import("loop_analysis.zig").newNode;
const invariantIn = @import("loop_analysis.zig").invariantIn;
const loopLevelContinue = @import("loop_analysis.zig").loopLevelContinue;
const collectIdentRefs = @import("loop_analysis.zig").collectIdentRefs;
const LoopOpt = @import("loop_analysis.zig").LoopOpt;
const math_pure = @import("loop_analysis.zig").math_pure;
const blockCallFreeMath = @import("loop_analysis.zig").blockCallFreeMath;
const hoistListSlices = @import("loop_analysis.zig").hoistListSlices;
const collectIndexedLists = @import("loop_analysis.zig").collectIndexedLists;
const blockCallFree = @import("loop_analysis.zig").blockCallFree;
const stmtCallFree = @import("loop_analysis.zig").stmtCallFree;
const exprCallFree = @import("loop_analysis.zig").exprCallFree;
const specSafe = @import("loop_analysis.zig").specSafe;
const SpecCtx = @import("loop_analysis.zig").SpecCtx;
const blockWritesSlot = @import("loop_analysis.zig").blockWritesSlot;
const collectLoopOpt = @import("loop_analysis.zig").collectLoopOpt;
const OptCtx = @import("loop_analysis.zig").OptCtx;
const emitAccGuard = @import("loop_accumulators.zig").emitAccGuard;
const emitAccLoads = @import("loop_accumulators.zig").emitAccLoads;
const emitAccStores = @import("loop_accumulators.zig").emitAccStores;
const acc_term_bits = @import("loop_accumulators.zig").acc_term_bits;
const acc_max_updates = @import("loop_accumulators.zig").acc_max_updates;
const uncheckedAccs = @import("loop_accumulators.zig").uncheckedAccs;
const uncheckedAccsT = @import("loop_accumulators.zig").uncheckedAccsT;
const collectAccUpdates = @import("loop_accumulators.zig").collectAccUpdates;
const accUsesOk = @import("loop_accumulators.zig").accUsesOk;
const callRetBits = @import("range_bounds.zig").callRetBits;
const rangeBody = @import("range_bounds.zig").rangeBody;
const boundedCallOk = @import("range_bounds.zig").boundedCallOk;
const rangeExpr = @import("range_bounds.zig").rangeExpr;
const rangeExpr0 = @import("range_bounds.zig").rangeExpr0;
const termBits = @import("range_bounds.zig").termBits;
const ivOnlyIndexes = @import("range_bounds.zig").ivOnlyIndexes;
const ivOnlyIndexesStmt = @import("range_bounds.zig").ivOnlyIndexesStmt;
const ivOnlyIndexesExpr = @import("range_bounds.zig").ivOnlyIndexesExpr;
const bceWritten = @import("range_bounds.zig").bceWritten;
const emitRangeNative = @import("range_native.zig").emitRangeNative;
const openSpecCommit = @import("range_native.zig").openSpecCommit;
const closeSpecCommit = @import("range_native.zig").closeSpecCommit;
const emitRangeExact = @import("range_native.zig").emitRangeExact;
const openMoveFlags = @import("memory_moves.zig").openMoveFlags;
const moveOnlyEscapes = @import("memory_moves.zig").moveOnlyEscapes;
const collectMoveStores = @import("memory_moves.zig").collectMoveStores;
const emitBlockLocalFrees = @import("memory_moves.zig").emitBlockLocalFrees;
const emitLoopLocalFrees = @import("memory_moves.zig").emitLoopLocalFrees;
const openOwnedElemStore = @import("memory_moves.zig").openOwnedElemStore;
const closeOwnedElemStore = @import("memory_moves.zig").closeOwnedElemStore;
const isOwnedFieldStore = @import("memory_moves.zig").isOwnedFieldStore;
const pureRecv = @import("freshness.zig").pureRecv;
const freshContainerPub = @import("freshness.zig").freshContainerPub;
const freshInstancePub = @import("freshness.zig").freshInstancePub;
const freshStringPub = @import("freshness.zig").freshStringPub;
const bornFreshStrPub = @import("freshness.zig").bornFreshStrPub;
const strEscapesBlockPub = @import("freshness.zig").strEscapesBlockPub;
const freshContainer = @import("freshness.zig").freshContainer;
const callReturnsFresh = @import("freshness.zig").callReturnsFresh;
const calleeDef = @import("freshness.zig").calleeDef;
const returnsFreshIn = @import("freshness.zig").returnsFreshIn;
const contEscapesExceptReturn = @import("freshness.zig").contEscapesExceptReturn;
const freshInstance = @import("freshness.zig").freshInstance;
const initKeepsSelf = @import("freshness.zig").initKeepsSelf;
const callReturnsFreshInst = @import("freshness.zig").callReturnsFreshInst;
const returnsFreshInstIn = @import("freshness.zig").returnsFreshInstIn;
const instEscapesBlock = @import("freshness.zig").instEscapesBlock;
const receiverRetainedStmt = @import("freshness.zig").receiverRetainedStmt;
const walkCalls = @import("freshness.zig").walkCalls;
const freshString = @import("freshness.zig").freshString;
const callReturnsFreshStr = @import("freshness.zig").callReturnsFreshStr;
const returnsFreshStrIn = @import("freshness.zig").returnsFreshStrIn;
const bornFreshStr = @import("freshness.zig").bornFreshStr;
const bornFreshStrIn = @import("freshness.zig").bornFreshStrIn;
const strEscapesExceptReturn = @import("freshness.zig").strEscapesExceptReturn;
const noAliasUses = @import("freshness.zig").noAliasUses;
const isContainerKind = @import("freshness.zig").isContainerKind;
const fieldContainerType = @import("freshness.zig").fieldContainerType;
const strConsumingBuiltin = @import("escapes.zig").strConsumingBuiltin;
const strEscapesBlock = @import("escapes.zig").strEscapesBlock;
const strEscapesStmt = @import("escapes.zig").strEscapesStmt;
const strEscapesExpr = @import("escapes.zig").strEscapesExpr;
const callRetainsStr = @import("escapes.zig").callRetainsStr;
const computeStrParamEscapes = @import("escapes.zig").computeStrParamEscapes;
const nonRetainingBuiltin = @import("escapes.zig").nonRetainingBuiltin;
const nonRetainingMethod = @import("escapes.zig").nonRetainingMethod;
const contEscapesBlock = @import("escapes.zig").contEscapesBlock;
const contEscapesBlockOpt = @import("escapes.zig").contEscapesBlockOpt;
const contEscapesStmt = @import("escapes.zig").contEscapesStmt;
const contEscapesExpr = @import("escapes.zig").contEscapesExpr;
const isNamed = @import("escapes.zig").isNamed;
const blockMayAlias = @import("escapes.zig").blockMayAlias;
const stmtMayAlias = @import("escapes.zig").stmtMayAlias;
const exprMayAlias = @import("escapes.zig").exprMayAlias;
const operandMayAlias = @import("escapes.zig").operandMayAlias;
const tryEmitDictIterFor = @import("for_loops.zig").tryEmitDictIterFor;
const emitNestedDef = @import("nested_defs.zig").emitNestedDef;
const collectFreeVarsStmt = @import("nested_defs.zig").collectFreeVarsStmt;
const capturedByRef = @import("nested_defs.zig").capturedByRef;
const markLateBound = @import("nested_defs.zig").markLateBound;
const assignedInLoop = @import("nested_defs.zig").assignedInLoop;
const countBinds = @import("nested_defs.zig").countBinds;
const collectNonlocalNames = @import("nested_defs.zig").collectNonlocalNames;
const markNonlocalTargets = @import("nested_defs.zig").markNonlocalTargets;
const noneTest = @import("none_narrowing.zig").noneTest;
const blockAlwaysExits = @import("none_narrowing.zig").blockAlwaysExits;
const listForAsRange = @import("for_loops.zig").listForAsRange;
const dynNarrowType = @import("none_narrowing.zig").dynNarrowType;
const narrowNonNone = @import("none_narrowing.zig").narrowNonNone;
const unnarrow = @import("none_narrowing.zig").unnarrow;
const emitGilTick = @import("control_flow.zig").emitGilTick;
const fieldTypeOf = @import("assign.zig").fieldTypeOf;
const repeatOfOne = @import("assign.zig").repeatOfOne;
const allSlotted = @import("assign.zig").allSlotted;

/// ¿Escapa el parámetro `idx` de la función/método mangled `name`?
/// Sin información, sí: es la respuesta segura.
/// Como `paramEscapes`, con las reglas de cadenas (`computeStrParamEscapes`).
pub fn strParamEscapesPub(self: *Codegen, mangled: []const u8, idx: usize) bool {
    const map = self.str_param_escapes orelse return true;
    const flags = map.get(mangled) orelse return true;
    if (idx >= flags.len) return true;
    return flags[idx];
}


pub fn paramEscapes(self: *Codegen, mangled: []const u8, idx: usize) bool {
    const map = self.param_escapes orelse return true;
    const flags = map.get(mangled) orelse return true;
    if (idx >= flags.len) return true;
    return flags[idx];
}


pub fn computeParamEscapes(self: *Codegen, map: *std.StringHashMap([]bool)) CodegenError!void {
    // Se parte de "ningún parámetro escapa" y se sube hasta que nada cambie.
    for (self.m.instances.items) |inst| {
        const flags = try self.arena.alloc(bool, inst.params.len);
        @memset(flags, false);
        try map.put(inst.mangled_name, flags);
    }
    for (self.m.methods.items) |mi| {
        const flags = try self.arena.alloc(bool, mi.params.len);
        @memset(flags, false);
        try map.put(mi.mangled_name, flags);
    }

    var changed = true;
    var rounds: usize = 0;
    while (changed and rounds < 32) : (rounds += 1) {
        changed = false;
        for (self.m.instances.items) |inst| {
            const flags = map.get(inst.mangled_name).?;
            // Un generador guarda sus locales en el estado y sigue vivo entre
            // dos `next()`, así que lo que le entre sobrevive a la llamada.
            const is_gen = inst.ret.kind == .generator;
            // Con `*args` / `**kwargs`, el argumento i-ésimo de la llamada ya
            // no es el parámetro i-ésimo: varios caen dentro de la misma
            // lista, y lo que le pase a esa lista no dice nada de cada uno.
            const variadic = blk: {
                const fd = self.m.funcs.get(inst.base_name) orelse break :blk true;
                for (fd.data.function_def.params) |fp| {
                    if (fp.is_vararg or fp.is_kwarg) break :blk true;
                }
                break :blk false;
            };
            for (inst.params, 0..) |p, i| {
                if (flags[i]) continue;
                // Un objeto: leer sus campos no lo retiene (`node.left`).
                const pinst = p.ty.kind == .instance or (p.ty.kind == .optional and p.ty.elem != null and p.ty.elem.?.kind == .instance);
                const esc = if (pinst) instEscapesBlock(self, inst.body, p.name) else contEscapesBlock(self, inst.body, p.name);
                if (is_gen or variadic or esc) {
                    flags[i] = true;
                    changed = true;
                }
            }
        }
        for (self.m.methods.items) |mi| {
            const flags = map.get(mi.mangled_name).?;
            for (mi.params, 0..) |p, i| {
                if (flags[i]) continue;
                // `self` siempre se da por retenido: el objeto es del llamante
                // y no es un temporal que este análisis pueda liberar.
                if (i == 0 and !mi.is_static) {
                    flags[i] = true;
                    changed = true;
                    continue;
                }
                const mvariadic = blk: {
                    const md = self.m.classMethod(mi.def_class, mi.method_name) orelse break :blk true;
                    for (md.data.function_def.params) |fp| {
                        if (fp.is_vararg or fp.is_kwarg) break :blk true;
                    }
                    break :blk false;
                };
                if (mi.ret.kind == .generator or mvariadic or contEscapesBlock(self, mi.body, p.name)) {
                    flags[i] = true;
                    changed = true;
                }
            }
        }
    }
    // Si el punto fijo no cerró (programa patológico), lo seguro es no liberar
    // nada, así que se marca todo como escape.
    if (changed) {
        var it = map.valueIterator();
        while (it.next()) |flags| @memset(flags.*, true);
    }
}


/// El nombre mangled al que llama esta expresión de llamada, si se sabe.
pub fn calleeMangled(self: *Codegen, c: ast.Call) ?[]const u8 {
    if (c.callee.kind == .identifier) {
        // Tiene que ser el nombre mangled exacto: con varias
        // especializaciones del mismo nombre base, cada una decide distinto y
        // quedarse con la primera sería adivinar.
        const nm = c.callee.data.identifier.name;
        if (self.param_escapes) |m| if (m.contains(nm)) return nm;
        return null;
    }
    if (c.callee.kind == .member) {
        const mname = c.callee.data.member.name;
        const recv_ty = self.typeOf(c.callee.data.member.target) orelse return null;
        if (recv_ty.kind != .instance) return null;
        // Un receptor polimórfico puede acabar en cualquier implementación.
        if (recv_ty.is_polymorphic) return null;
        for (self.m.methods.items) |mi| {
            if (std.mem.eql(u8, mi.class_name, recv_ty.class_name) and
                std.mem.eql(u8, mi.method_name, mname)) return mi.mangled_name;
        }
        return null;
    }
    return null;
}


/// ¿Se queda el argumento en el que aparece `name` dentro de la función a la
/// que se lo pasan? Devuelve null cuando no se puede decidir.
pub fn callRetainsArg(self: *Codegen, c: ast.Call, name: []const u8) ?bool {
    const mangled = calleeMangled(self, c) orelse return null;
    // Con kwargs o desempaquetado, la posición del argumento deja de ser obvia.
    if (c.kwargs.len != 0 or c.star_args != null or c.star_kwargs != null) return null;
    const is_method = c.callee.kind == .member;
    const base: usize = if (is_method) 1 else 0;
    const flags = (self.param_escapes orelse return null).get(mangled) orelse return null;
    if (base + c.args.len > flags.len) return null;
    for (c.args, 0..) |arg, i| {
        if (!self.exprReadsName(arg, name)) continue;
        // Solo se sabe de la posición cuando el argumento **es** el nombre; si
        // va dentro de una expresión que solo lo lee (`len(xs)`, `xs[0]`), no
        // se lo pasa a nadie; en cualquier otra, que lo juzgue el análisis de
        // siempre.
        if (!isNamed(arg, name)) {
            if (contEscapesExpr(self, arg, name, false)) return null;
            continue;
        }
        if (paramEscapes(self, mangled, base + i)) return true;
    }
    return false;
}


/// Emite la liberación diferida de un local de función recién declarado, si le
/// toca. Va en las tres ramas que declaran una variable (la general y las dos
/// de contenedor de enteros nativos), porque las dos últimas salen antes.
pub fn emitFnLocalFreeAt(self: *Codegen, node: *Node, name: []const u8, declared: bool) CodegenError!void {
    if (!declared and self.block_free_nodes.contains(node)) {
        try self.writeIndent();
        try self.w("defer __zy_free_value({s});\n", .{try self.sanitizeIdent(name)});
        return;
    }
    if (!declared and self.block_depth <= 1 and self.cur_can_raise and self.err_free_names.contains(name)) {
        try self.writeIndent();
        try self.w("errdefer __zy_free_value({s});\n", .{try self.sanitizeIdent(name)});
        return;
    }
    return emitFnLocalFree(self, name, declared);
}

/// Locals of a block of the function's first level (a `try`'s body, a
/// `with`'s, an `if`'s branches) bound once, in that block's own first
/// level, to a newly made object, string or container, named nowhere else
/// in the function, and kept by nothing in the block: Python would keep it
/// until the function ends, but nothing reads it after the block, so it is
/// freed when the block is left (a `defer` there).
fn collectBlockLocalFrees(self: *Codegen, body: []*Node) CodegenError!void {
    self.block_free_nodes.clearRetainingCapacity();
    if (@import("freshness.zig").hasYield(body)) return;
    // (An `if`'s branches free theirs already, at their end:
    // `memory_moves.emitBlockLocalFrees`.)
    for (body) |st| switch (st.kind) {
        .try_stmt => try blockLocalFrees(self, body, st.data.try_stmt.body),
        .with_stmt => try blockLocalFrees(self, body, st.data.with_stmt.body),
        else => {},
    };
}

fn blockLocalFrees(self: *Codegen, fbody: []*Node, block: []*Node) CodegenError!void {
    for (block, 0..) |st, i| {
        if (st.kind != .assign or st.data.assign.target_node != null or st.data.assign.extra_targets.len != 0) continue;
        const a = st.data.assign;
        if (a.target.len == 0) continue;
        if (countAssigns(fbody, a.target) != 1) continue;
        if (namesIn(fbody, a.target) != namesIn(block[i..], a.target)) continue;
        if (self.isCaptured(a.target) or self.addr_taken.contains(a.target)) continue;
        const vt = self.typeOf(a.value);
        const rest = block[i + 1 ..];
        const ok = if (freshString(self, a.value, vt))
            !strEscapesBlock(self, rest, a.target)
        else if (freshContainer(self, a.value, vt))
            !contEscapesBlock(self, rest, a.target)
        else if (freshInstance(self, a.value, vt))
            !instEscapesBlock(self, rest, a.target)
        else
            false;
        if (@import("../mem_graph.zig").enabled) std.debug.print("[mem]   block local {s}: {} (new instance {}, kept {})\n", .{ a.target, ok, freshInstance(self, a.value, vt), instEscapesBlock(self, rest, a.target) });
        if (ok) try self.block_free_nodes.put(self.arena, st, {});
    }
}

/// How many times `name` is named (read, bound, deleted...) in `body`,
/// nested functions included.
fn namesIn(body: []*Node, name: []const u8) usize {
    const C = struct {
        nm: []const u8,
        n: usize = 0,
        fn go(c: *@This(), x: *Node) void {
            switch (x.kind) {
                .identifier => if (std.mem.eql(u8, x.data.identifier.name, c.nm)) {
                    c.n += 1;
                },
                .assign => if (x.data.assign.target_node == null and std.mem.eql(u8, x.data.assign.target, c.nm)) {
                    c.n += 1;
                },
                .aug_assign => if (x.data.aug_assign.target_node == null and std.mem.eql(u8, x.data.aug_assign.target, c.nm)) {
                    c.n += 1;
                },
                else => if (@import("freshness.zig").bindsNameHere(x, c.nm)) {
                    c.n += 1;
                },
            }
            ast.forEachChild(x, c, go);
        }
    };
    var c = C{ .nm = name };
    for (body) |st| C.go(&c, st);
    return c.n;
}

pub fn emitFnLocalFree(self: *Codegen, name: []const u8, declared: bool) CodegenError!void {
    if (declared or self.block_depth > 1) return;
    if (self.int_moved_flags.getPtr(name)) |emitted| {
        emitted.* = true;
        const nm = try self.sanitizeIdent(name);
        try self.writeIndent();
        try self.w("var __mv_{s} = false;\n", .{nm});
        try self.writeIndent();
        try self.w("_ = &__mv_{s};\n", .{nm});
        try self.writeIndent();
        try self.w("defer if (!__mv_{s}) __zy_free_value({s});\n", .{ nm, nm });
        return;
    }
    const ff = self.fn_free_names orelse return;
    const owns_elems = ff.get(name) orelse return;
    try self.writeIndent();
    try self.w("defer {s}({s});\n", .{ if (owns_elems) "__zy_free_str_list" else "__zy_free_value", try self.sanitizeIdent(name) });
}


/// Los locales de una **función** que se liberan al salir de ella (FASE E,
/// nivel 0).
///
/// El nivel 1 libera lo que se crea en una vuelta del bucle, pero no lo que se
/// crea en el cuerpo de una función; y una función que reserva y devuelve un
/// escalar, llamada en un bucle, fugaba una vez por llamada: 2.000.000 de
/// vueltas eran 549 MB contra los 11,5 MB de Python.
///
/// La liberación se emite como `defer` justo después de la declaración, y eso
/// da dos cosas gratis: cubre **todas** las salidas de la función (cualquier
/// `return`, y la propagación de una excepción), y corre en orden inverso al de
/// creación, que es lo que el pool necesita para poder deshacer las cabeceras.
///
/// Solo se miran las sentencias del primer nivel del cuerpo: ahí salir del
/// bloque es salir de la función. Una declaración dentro de un `if` la sigue
/// cubriendo el nivel 1 si está en un bucle, y si no, no se libera: una fuga es
/// invisible, un use-after-free no.
/// Variables que cada rama de un `if`/`else` asigna con una cadena fresca:
///
///     if self.tab == 0:
///         body_ = "<div>" + str(x) + "</div>"
///     else:
///         body_ = "<p>" + txt + "</p>"
///     return head + body_ + tail
///
/// Como se asignan "dos veces", ni la liberación de función ni la de bloque
/// las soltaban. Cuenta si **todas** las ramas la asignan (un `elif` es un
/// `if` dentro del `else`) y no hay ninguna otra asignación en `body`; quien
/// llama comprueba que no escape.
pub fn branchFreshNames(self: *Codegen, body: []*Node, st: *Node, out: *std.ArrayList([]const u8)) void {
    if (st.kind != .if_stmt) return;
    const eb = st.data.if_stmt.else_body orelse return;
    for (st.data.if_stmt.then_body) |t| {
        if (t.kind != .assign or t.data.assign.target_node != null) continue;
        const name = t.data.assign.target;
        if (name.len == 0) continue;
        var in_branches: usize = 0;
        if (!branchAssignsFresh(self, st.data.if_stmt.then_body, name, &in_branches)) continue;
        if (!branchAssignsFresh(self, eb, name, &in_branches)) continue;
        if (countAssigns(body, name) != in_branches) continue;
        var dup = false;
        for (out.items) |o| if (std.mem.eql(u8, o, name)) {
            dup = true;
        };
        if (!dup) out.append(self.arena, name) catch {};
    }
}


/// La rama asigna `name` con una cadena fresca: directamente en su primer
/// nivel, o en todas las ramas de un `if`/`else` de su primer nivel.
pub fn branchAssignsFresh(self: *Codegen, body: []*Node, name: []const u8, count: *usize) bool {
    var found = false;
    for (body) |t| {
        if (t.kind == .assign and t.data.assign.target_node == null and std.mem.eql(u8, t.data.assign.target, name)) {
            if (!freshString(self, t.data.assign.value, self.typeOf(t.data.assign.value))) return false;
            count.* += 1;
            found = true;
        } else if (!found and t.kind == .if_stmt) {
            if (t.data.if_stmt.else_body) |eb| {
                var c: usize = 0;
                if (branchAssignsFresh(self, t.data.if_stmt.then_body, name, &c) and branchAssignsFresh(self, eb, name, &c)) {
                    count.* += c;
                    found = true;
                }
            }
        }
    }
    return found;
}


/// Asignaciones directas a `name` en `body`, a cualquier profundidad.
pub fn countAssigns(body: []*Node, name: []const u8) usize {
    var n: usize = 0;
    for (body) |t| switch (t.kind) {
        .assign => {
            if (t.data.assign.target_node == null and std.mem.eql(u8, t.data.assign.target, name)) n += 1;
            // `a = b = v`: los demás destinos también atan el nombre.
            for (t.data.assign.extra_targets) |x| if (isNamed(x, name)) {
                n += 1000;
            };
        },
        .aug_assign => if (t.data.aug_assign.target_node == null and std.mem.eql(u8, t.data.aug_assign.target, name)) {
            n += 1000;
        },
        .tuple_unpack => for (t.data.tuple_unpack.targets) |x| if (std.mem.eql(u8, x, name)) {
            n += 1000;
        },
        .if_stmt => {
            n += countAssigns(t.data.if_stmt.then_body, name);
            if (t.data.if_stmt.else_body) |eb| n += countAssigns(eb, name);
        },
        .while_stmt => n += countAssigns(t.data.while_stmt.body, name),
        .for_stmt => {
            if (std.mem.eql(u8, t.data.for_stmt.var_name, name)) n += 1000;
            n += countAssigns(t.data.for_stmt.body, name);
        },
        .try_stmt => {
            n += countAssigns(t.data.try_stmt.body, name);
            for (t.data.try_stmt.handlers) |h| {
                if (h.name) |hn| if (std.mem.eql(u8, hn, name)) {
                    n += 1000;
                };
                n += countAssigns(h.body, name);
            }
            if (t.data.try_stmt.orelse_body) |b| n += countAssigns(b, name);
            if (t.data.try_stmt.finally_body) |b| n += countAssigns(b, name);
            if (t.data.try_stmt.handlers.len == 0) {
                if (t.data.try_stmt.except_body) |b| n += countAssigns(b, name);
            }
        },
        .with_stmt => {
            for (t.data.with_stmt.items) |it| if (it.var_name) |vn| if (std.mem.eql(u8, vn, name)) {
                n += 1000;
            };
            n += countAssigns(t.data.with_stmt.body, name);
        },
        // Cualquier otra forma de atar el nombre (walrus, match...) no se
        // cuenta: se da por no demostrado.
        .match_stmt => n += 1000,
        else => {},
    };
    return n;
}


/// Una local que se reasigna es dueña de su valor si toda asignación le da uno
/// recién fabricado del mismo tipo (cadena, contenedor u objeto), no hay otra
/// forma de atarla (`+=`, `for`, `with`...) y no escapa en toda la función.
pub fn ownedLocalOk(self: *Codegen, body: []*Node, name: []const u8, vt: ?*Type) bool {
    const t = vt orelse return false;
    // `locals()` se queda con todas las variables (reflect.zig).
    for (body) |st| if (mentionsLocals(st)) return false;
    if (countAssigns(body, name) >= 1000) return false;
    if (!allAssignsFresh(self, body, name, t)) return false;
    return switch (t.kind) {
        .string => !strEscapesBlock(self, body, name),
        .list, .dict, .set => !contEscapesBlock(self, body, name),
        .instance => !classes_valueclass(self, t) and !instEscapesBlock(self, body, name),
        else => false,
    };
}


/// ¿Llama `n` (o algo dentro) a `locals()`?
pub fn mentionsLocals(n: *Node) bool {
    if (n.kind == .call and n.data.call.callee.kind == .identifier) {
        const nm = n.data.call.callee.data.identifier.name;
        if (std.mem.eql(u8, nm, "locals") or std.mem.eql(u8, nm, "eval") or std.mem.eql(u8, nm, "exec")) return true;
    }
    const Ctx = struct { hit: *bool };
    const visit = struct {
        fn f(c: Ctx, x: *Node) void {
            if (!c.hit.*) c.hit.* = mentionsLocals(x);
        }
    }.f;
    var hit = false;
    ast.forEachChild(n, Ctx{ .hit = &hit }, visit);
    return hit;
}


pub fn classes_valueclass(self: *Codegen, t: *Type) bool {
    const vc = self.value_classes orelse return false;
    return vc.contains(t.class_name);
}


pub fn allAssignsFresh(self: *Codegen, body: []*Node, name: []const u8, t: *Type) bool {
    for (body) |st| switch (st.kind) {
        .assign => {
            const a = st.data.assign;
            if (a.target_node != null or !std.mem.eql(u8, a.target, name)) continue;
            const at = self.typeOf(a.value) orelse return false;
            if (!at.eql(t)) return false;
            const ok = freshString(self, a.value, at) or freshContainer(self, a.value, at) or freshInstance(self, a.value, at);
            if (!ok) return false;
        },
        .if_stmt => {
            if (!allAssignsFresh(self, st.data.if_stmt.then_body, name, t)) return false;
            if (st.data.if_stmt.else_body) |eb| if (!allAssignsFresh(self, eb, name, t)) return false;
        },
        .while_stmt => if (!allAssignsFresh(self, st.data.while_stmt.body, name, t)) return false,
        .for_stmt => if (!allAssignsFresh(self, st.data.for_stmt.body, name, t)) return false,
        .with_stmt => if (!allAssignsFresh(self, st.data.with_stmt.body, name, t)) return false,
        .try_stmt => {
            const tr = st.data.try_stmt;
            if (!allAssignsFresh(self, tr.body, name, t)) return false;
            for (tr.handlers) |h| if (!allAssignsFresh(self, h.body, name, t)) return false;
            if (tr.orelse_body) |b| if (!allAssignsFresh(self, b, name, t)) return false;
            if (tr.finally_body) |b| if (!allAssignsFresh(self, b, name, t)) return false;
            if (tr.handlers.len == 0) if (tr.except_body) |b| if (!allAssignsFresh(self, b, name, t)) return false;
        },
        else => {},
    };
    return true;
}


pub fn collectFnLocalFrees(self: *Codegen, body: []*Node, out: *std.StringHashMap(bool)) CodegenError!void {
    // Las variables de rama (`branchFreshNames`) de los `if` del primer nivel.
    // Se recalcula por especialización: el cuerpo es el mismo, los tipos no.
    self.fn_branch_frees.clearRetainingCapacity();
    // `locals()` se queda con todas las variables: ninguna se libera.
    for (body) |st| if (mentionsLocals(st)) return;
    for (body) |st| {
        if (st.kind != .if_stmt) continue;
        var names = std.ArrayList([]const u8).empty;
        branchFreshNames(self, body, st, &names);
        var keep = std.ArrayList([]const u8).empty;
        for (names.items) |nm| {
            if (strEscapesBlock(self, body, nm)) continue;
            try keep.append(self.arena, nm);
        }
        if (keep.items.len > 0) try self.fn_branch_frees.put(self.arena, st, keep.items);
    }
    self.owned_locals.clearRetainingCapacity();
    self.int_clone_values.clearRetainingCapacity();
    self.int_moved_flags.clearRetainingCapacity();
    try collectBlockLocalFrees(self, body);
    for (body, 0..) |stmt, i| {
        if (stmt.kind != .assign or stmt.data.assign.target_node != null) continue;
        const a = stmt.data.assign;
        if (a.target.len == 0) continue;
        if (self.isU64Var(a.target)) continue;
        if (out.contains(a.target)) continue;
        if (self.declaredEarlier(body[0..i], a.target)) continue;
        const vt = self.typeOf(a.value);
        // Reasignado más adelante: la liberación diferida soltaría solo el
        // último valor. Si **todas** las asignaciones fabrican uno nuevo y el
        // nombre no escapa, cada reasignación suelta el anterior (ver la
        // asignación en `emitStmt`) y el `defer` suelta el último.
        if (self.assignedLater(body[i + 1 ..], a.target)) {
            if (ownedLocalOk(self, body, a.target, vt)) {
                try out.put(a.target, false);
                try self.owned_locals.put(self.arena, a.target, {});
            } else if (Codegen.typeIsBoxedInt(self.typeOf(stmt) orelse vt)) {
                // A Python int the variable alone holds (`freshness.ownsBigInt`:
                // every value bound to it newly made, or copied when it is
                // not, read only for its value): each rebinding frees the one
                // before, and leaving the function the last one, unless a
                // `return` gives it back.
                const fr = @import("freshness.zig");
                var copies = std.ArrayList(*Node).empty;
                const owns = fr.ownsBigIntCopying(self, a.target, &copies);
                if (@import("../mem_graph.zig").enabled and !owns) std.debug.print("[mem]   int local {s} not owning\n", .{a.target});
                if (owns) {
                    try self.owned_locals.put(self.arena, a.target, {});
                    for (copies.items) |cv| try self.int_clone_values.put(self.arena, cv, {});
                    if (!fr.leavesAsIs(body, a.target)) {
                        try out.put(a.target, false);
                    } else if (!fr.hasYield(body)) try self.int_moved_flags.put(self.arena, a.target, false);
                }
            }
            continue;
        }
        if (Codegen.typeIsBoxedInt(self.typeOf(stmt) orelse vt) and @import("freshness.zig").freshIntIn(self, a.value)) {
            // A Python int bound once to a new one and only read: freed on
            // the way out, unless a `return` gives it back (a flag says).
            const fr = @import("freshness.zig");
            var copies = std.ArrayList(*Node).empty;
            if (fr.ownsBigIntCopying(self, a.target, &copies) and copies.items.len == 0) {
                if (!fr.leavesAsIs(body, a.target)) {
                    try out.put(a.target, false);
                } else if (!fr.hasYield(body)) try self.int_moved_flags.put(self.arena, a.target, false);
            }
        } else if (freshString(self, a.value, vt) and !strEscapesBlock(self, body, a.target)) {
            try out.put(a.target, false);
        } else if (freshContainer(self, a.value, vt) and !contEscapesBlock(self, body, a.target)) {
            // `true`: una lista de cadenas dueña de ellas (owned_elems.zig),
            // que al soltarse suelta también sus elementos.
            const owns = vt != null and vt.?.kind == .list and vt.?.elem != null and
                vt.?.elem.?.kind == .string and owned_elems_mod.localOwnsElems(self, body, a.target);
            try out.put(a.target, owns);
        } else if (freshInstance(self, a.value, vt) and !instEscapesBlock(self, body, a.target)) {
            try out.put(a.target, false);
        } else if (@import("../mem_graph.zig").enabled and vt != null and (vt.?.kind == .instance or vt.?.kind == .dynamic)) {
            std.debug.print("[mem]   local {s} not freed: fresh={} escapes={}\n", .{ a.target, freshInstance(self, a.value, vt), instEscapesBlock(self, body, a.target) });
        }
    }
    // Objects given away only by `return` (or into the object the name is
    // bound to next, `x = Bin(op, x, y)`), not freed otherwise: freed if an
    // exception leaves the function (`errdefer`, `err_free_names`).
    if (@import("freshness.zig").hasYield(body)) {
        @import("../ownership_verify.zig").verifyFnLocalFrees(self, body, out);
        return;
    }
    for (body, 0..) |stmt, i| {
        if (stmt.kind != .assign or stmt.data.assign.target_node != null) continue;
        const a = stmt.data.assign;
        if (a.target.len == 0 or out.contains(a.target) or self.owned_locals.contains(a.target)) continue;
        if (self.declaredEarlier(body[0..i], a.target)) continue;
        const vt = self.typeOf(a.value) orelse continue;
        if (vt.kind != .instance and vt.kind != .dynamic) continue;
        if (self.isCaptured(a.target) or self.addr_taken.contains(a.target) or self.ll_addr.contains(a.target)) continue;
        const fr = @import("freshness.zig");
        var assigned = false;
        if (fr.localAssignsFreshPub(self, body, a.target, &assigned) and assigned and !fr.escapesBesidesReturn(self, body, a.target))
            try self.err_free_names.put(self.arena, a.target, {});
    }
    @import("../ownership_verify.zig").verifyFnLocalFrees(self, body, out);
}
