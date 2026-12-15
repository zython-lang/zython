//! Loop analysis for the optimisations: invariants, call-free bodies,
//! hoisted list slices, speculation safety (`LoopOpt`, `SpecCtx`, `OptCtx`).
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
const strParamEscapesPub = @import("function_local_frees.zig").strParamEscapesPub;
const paramEscapes = @import("function_local_frees.zig").paramEscapes;
const computeParamEscapes = @import("function_local_frees.zig").computeParamEscapes;
const calleeMangled = @import("function_local_frees.zig").calleeMangled;
const callRetainsArg = @import("function_local_frees.zig").callRetainsArg;
const emitFnLocalFree = @import("function_local_frees.zig").emitFnLocalFree;
const branchFreshNames = @import("function_local_frees.zig").branchFreshNames;
const branchAssignsFresh = @import("function_local_frees.zig").branchAssignsFresh;
const countAssigns = @import("function_local_frees.zig").countAssigns;
const ownedLocalOk = @import("function_local_frees.zig").ownedLocalOk;
const mentionsLocals = @import("function_local_frees.zig").mentionsLocals;
const classes_valueclass = @import("function_local_frees.zig").classes_valueclass;
const allAssignsFresh = @import("function_local_frees.zig").allAssignsFresh;
const collectFnLocalFrees = @import("function_local_frees.zig").collectFnLocalFrees;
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

/// Un límite o paso de `while` contado que se puede volver a evaluar sin
/// efectos: nombres, literales y aritmética entre ellos.
pub fn pureCountExpr(n: *const Node) bool {
    return switch (n.kind) {
        .identifier, .int_literal => true,
        .unary_op => pureCountExpr(n.data.unary_op.operand),
        .binary_op => pureCountExpr(n.data.binary_op.left) and pureCountExpr(n.data.binary_op.right),
        else => false,
    };
}


pub fn newNode(self: *Codegen, n: Node) CodegenError!*Node {
    const p = try self.arena.create(Node);
    p.* = n;
    return p;
}


/// Every identifier in `e` other than `v` is not rebound in `body` (and `e`
/// reads no list element, which the body could change).
pub fn invariantIn(e: *Node, body: []*Node, v: []const u8) bool {
    switch (e.kind) {
        .identifier => {
            const nm = e.data.identifier.name;
            return !std.mem.eql(u8, nm, v) and !Codegen.paramRebound(body, nm);
        },
        .binary_op => return invariantIn(e.data.binary_op.left, body, v) and invariantIn(e.data.binary_op.right, body, v),
        .unary_op => return invariantIn(e.data.unary_op.operand, body, v),
        .index => return false,
        else => return true,
    }
}


/// A `continue` belonging to this loop (not to a nested one).
pub fn loopLevelContinue(body: []*Node) bool {
    for (body) |st| switch (st.kind) {
        .continue_stmt => return true,
        .if_stmt => {
            if (loopLevelContinue(st.data.if_stmt.then_body)) return true;
            if (st.data.if_stmt.else_body) |eb| if (loopLevelContinue(eb)) return true;
        },
        // Conservatively: these may hold a `continue` of this loop.
        .try_stmt, .with_stmt, .match_stmt => return true,
        else => {},
    };
    return false;
}


/// Collect identifier nodes named `v` reachable through the statement and
/// expression kinds this lowering understands (the caller verifies nothing
/// was missed).
pub fn collectIdentRefs(st: *Node, v: []const u8, out: *std.ArrayList(*Node), a: std.mem.Allocator) void {
    switch (st.kind) {
        .identifier => if (std.mem.eql(u8, st.data.identifier.name, v)) out.append(a, st) catch {},
        .assign => {
            if (st.data.assign.target_node) |tn| collectIdentRefs(tn, v, out, a);
            collectIdentRefs(st.data.assign.value, v, out, a);
        },
        .aug_assign => {
            if (st.data.aug_assign.target_node) |tn| collectIdentRefs(tn, v, out, a);
            collectIdentRefs(st.data.aug_assign.value, v, out, a);
        },
        .expr_stmt => collectIdentRefs(st.data.expr_stmt.expr, v, out, a),
        .return_stmt => if (st.data.return_stmt.value) |x| collectIdentRefs(x, v, out, a),
        .if_stmt => {
            collectIdentRefs(st.data.if_stmt.cond, v, out, a);
            for (st.data.if_stmt.then_body) |x| collectIdentRefs(x, v, out, a);
            if (st.data.if_stmt.else_body) |eb| for (eb) |x| collectIdentRefs(x, v, out, a);
        },
        .while_stmt => {
            collectIdentRefs(st.data.while_stmt.cond, v, out, a);
            for (st.data.while_stmt.body) |x| collectIdentRefs(x, v, out, a);
        },
        .for_stmt => {
            collectIdentRefs(st.data.for_stmt.iter, v, out, a);
            for (st.data.for_stmt.body) |x| collectIdentRefs(x, v, out, a);
        },
        .binary_op => {
            collectIdentRefs(st.data.binary_op.left, v, out, a);
            collectIdentRefs(st.data.binary_op.right, v, out, a);
        },
        .unary_op => collectIdentRefs(st.data.unary_op.operand, v, out, a),
        .index => {
            collectIdentRefs(st.data.index.target, v, out, a);
            collectIdentRefs(st.data.index.index, v, out, a);
        },
        .member => collectIdentRefs(st.data.member.target, v, out, a),
        .if_expr => {
            collectIdentRefs(st.data.if_expr.cond, v, out, a);
            collectIdentRefs(st.data.if_expr.then_val, v, out, a);
            collectIdentRefs(st.data.if_expr.else_val, v, out, a);
        },
        .chained_cmp => for (st.data.chained_cmp.operands) |o| collectIdentRefs(o, v, out, a),
        .call => {
            collectIdentRefs(st.data.call.callee, v, out, a);
            for (st.data.call.args) |x| collectIdentRefs(x, v, out, a);
        },
        .list => for (st.data.list.elements) |x| collectIdentRefs(x, v, out, a),
        .tuple => for (st.data.tuple.elements) |x| collectIdentRefs(x, v, out, a),
        else => {},
    }
}


/// Loop-invariant code motion and bounds-check elimination for the native
/// version of a `for iv in range(lo, hi[, step>0])` loop whose body (nested
/// loops included) makes no calls beyond pure builtins, so no list can change
/// length inside it.
///   * hoists: `x[e]` used as a container (`x[e][...]`), where neither `x` nor
///     `e` is rebound in the body and `x` gets no `x[...] = ...` writes, is
///     evaluated once before the loop.
///   * bce: lists `t` (locals or hoisted containers) indexed as `t[iv]`; the
///     guard checks 0 <= lo and hi <= len(t), so those accesses are in bounds.
pub const LoopOpt = struct {
    const Hoist = struct { name: []const u8, key: []const u8, nodes: std.ArrayList(*Node) };
    hoists: std.ArrayList(Hoist),
    bce: std.StringHashMap([]const u8),
    // The step is a runtime value the guard checked to be positive.
    step_pos: bool = false,
    pub fn init(a: std.mem.Allocator) LoopOpt {
        return .{ .hoists = .empty, .bce = std.StringHashMap([]const u8).init(a) };
    }
};


/// Funciones de `math` que no tocan ninguna lista (pueden lanzar, pero eso no
/// cambia el tamaño de nada).
pub const math_pure = [_][]const u8{
    "__zy_math_sin", "__zy_math_cos", "__zy_math_tan", "__zy_math_sqrt", "__zy_math_fabs", "__zy_math_exp",
    "__zy_math_log", "__zy_math_floor", "__zy_math_ceil", "__zy_math_atan", "__zy_math_atan2", "__zy_math_asin",
    "__zy_math_acos", "__zy_math_tanh", "__zy_math_sinh", "__zy_math_cosh",
};

pub var cf_allow_math = false;


/// Como `blockCallFree`, admitiendo esas funciones de `math`.
pub fn blockCallFreeMath(body: []*Node) bool {
    cf_allow_math = true;
    defer cf_allow_math = false;
    return blockCallFree(body);
}


/// Los nombres de lista que un bucle sin llamadas puede leer del mismo
/// almacenamiento todo el rato: solo se indexan (no se les añade ni quita
/// nada, ninguna llamada puede hacerlo) y no se reasignan dentro. Se emite
/// `const __hsN = <lista>.items.items;` y `xs[i]` pasa a leer y escribir en
/// ese slice, comprobando el índice como siempre. Sin eso cada acceso vuelve
/// a cargar el puntero y la longitud de la lista, porque LLVM no puede saber
/// que la escritura del elemento no los cambió.
pub fn hoistListSlices(self: *Codegen, body: []*Node, scope: *Scope, id: u32) CodegenError!void {
    if (self.cur_try_label != null or !blockCallFreeMath(body)) return;
    var names = std.ArrayList(*Node).empty;
    for (body) |st| collectIndexedLists(self, st, &names);
    if (names.items.len == 0) return;
    const map = try self.arena.create(std.StringHashMap([]const u8));
    map.* = std.StringHashMap([]const u8).init(self.arena);
    if (self.hoist_slices) |old| {
        var it = old.iterator();
        while (it.next()) |e| try map.put(e.key_ptr.*, e.value_ptr.*);
    }
    var k: usize = 0;
    for (names.items) |t| {
        const nm = t.data.identifier.name;
        if (map.contains(nm)) continue;
        if (static_none.binds(body, nm)) continue;
        if (scope.lookup(nm) == null and self.module_scope == null) continue;
        const sv = try std.fmt.allocPrint(self.arena, "__hs{d}_{d}", .{ id, k });
        k += 1;
        try self.writeIndent();
        try self.w("const {s} = @constCast(&", .{sv});
        try self.emitExpr(t, scope);
        try self.ws(").items.items;\n");
        // Puede quedar sin usar (otra copia del bucle lee la lista de otra forma).
        try self.writeIndent();
        try self.w("_ = &{s};\n", .{sv});
        try map.put(nm, sv);
    }
    self.hoist_slices = map;
}


pub fn collectIndexedLists(self: *Codegen, n: *Node, out: *std.ArrayList(*Node)) void {
    if (n.kind == .index) {
        const ix = n.data.index;
        if (ix.target.kind == .identifier) {
            const t = self.typeOf(ix.target);
            if (t != null and ((t.?.kind == .list and t.?.elem != null and t.?.elem.?.kind != .unknown) or t.?.kind == .bytearray)) {
                var dup = false;
                for (out.items) |o| if (std.mem.eql(u8, o.data.identifier.name, ix.target.data.identifier.name)) {
                    dup = true;
                };
                if (!dup) out.append(self.arena, ix.target) catch {};
            }
        }
    }
    if (n.kind == .assign) if (n.data.assign.target_node) |tn| collectIndexedLists(self, tn, out);
    if (n.kind == .aug_assign) if (n.data.aug_assign.target_node) |tn| collectIndexedLists(self, tn, out);
    const Ctx = struct {
        self: *Codegen,
        out: *std.ArrayList(*Node),
        fn go(ctx: *@This(), x: *Node) void {
            collectIndexedLists(ctx.self, x, ctx.out);
        }
    };
    var ctx = Ctx{ .self = self, .out = out };
    ast.forEachChild(n, &ctx, Ctx.go);
}


pub fn blockCallFree(body: []*Node) bool {
    for (body) |st| if (!stmtCallFree(st)) return false;
    return true;
}


pub fn stmtCallFree(st: *Node) bool {
    switch (st.kind) {
        .assign => {
            const a = st.data.assign;
            if (a.extra_targets.len != 0) return false;
            if (a.target_node) |tn| {
                if (tn.kind == .slice) return false;
                if (!exprCallFree(tn)) return false;
            }
            return exprCallFree(a.value);
        },
        .aug_assign => {
            const a = st.data.aug_assign;
            if (a.target_node) |tn| if (!exprCallFree(tn)) return false;
            return exprCallFree(a.value);
        },
        .expr_stmt => return exprCallFree(st.data.expr_stmt.expr),
        .return_stmt => return if (st.data.return_stmt.value) |v| exprCallFree(v) else true,
        .if_stmt => {
            const f = st.data.if_stmt;
            if (!exprCallFree(f.cond) or !blockCallFree(f.then_body)) return false;
            if (f.else_body) |eb| if (!blockCallFree(eb)) return false;
            return true;
        },
        .while_stmt => {
            const wl = st.data.while_stmt;
            if (wl.orelse_body != null) return false;
            return exprCallFree(wl.cond) and blockCallFree(wl.body);
        },
        .for_stmt => {
            const f = st.data.for_stmt;
            if (f.orelse_body != null) return false;
            const it = f.iter;
            const iter_ok = if (it.kind == .call and it.data.call.callee.kind == .identifier and
                std.mem.eql(u8, it.data.call.callee.data.identifier.name, "range"))
            blk: {
                for (it.data.call.args) |a| if (!exprCallFree(a)) break :blk false;
                break :blk true;
            } else exprCallFree(it);
            return iter_ok and blockCallFree(f.body);
        },
        .pass_stmt, .break_stmt, .continue_stmt => return true,
        else => return false,
    }
}


pub fn exprCallFree(e: *Node) bool {
    switch (e.kind) {
        .identifier, .int_literal, .float_literal, .bool_literal, .string_literal, .none_literal => return true,
        .binary_op => return exprCallFree(e.data.binary_op.left) and exprCallFree(e.data.binary_op.right),
        .unary_op => return exprCallFree(e.data.unary_op.operand),
        .index => return exprCallFree(e.data.index.target) and exprCallFree(e.data.index.index),
        .member => return exprCallFree(e.data.member.target),
        .if_expr => {
            const ie = e.data.if_expr;
            return exprCallFree(ie.cond) and exprCallFree(ie.then_val) and exprCallFree(ie.else_val);
        },
        .chained_cmp => {
            for (e.data.chained_cmp.operands) |o| if (!exprCallFree(o)) return false;
            return true;
        },
        .call => {
            const c = e.data.call;
            if (c.callee.kind != .identifier or c.kwargs.len != 0 or c.star_args != null or c.star_kwargs != null) return false;
            const pure = [_][]const u8{ "len", "float", "int", "abs", "min", "max" };
            var ok = false;
            for (pure) |p| {
                if (std.mem.eql(u8, c.callee.data.identifier.name, p)) ok = true;
            }
            if (cf_allow_math) for (math_pure) |p| {
                if (std.mem.eql(u8, c.callee.data.identifier.name, p)) ok = true;
            };
            if (!ok) return false;
            for (c.args) |a| if (!exprCallFree(a)) return false;
            return true;
        },
        else => return false,
    }
}


/// ¿Se puede correr este cuerpo **especulativamente**? El bucle rápido no
/// comprueba las operaciones que lanzan (hoy, `**` con floats): marca el fallo
/// y, si lo hubo, el bucle entero se repite con la versión exacta, que lanza
/// en la iteración que toca. Para que repetirlo sea invisible, el cuerpo solo
/// puede escribir variables propias de la iteración y los acumuladores que el
/// bucle nativo lleva en registros (se guardan solo si no hubo fallo), y ninguna
/// otra cosa en él puede lanzar: si lanzara, lo haría antes que un fallo
/// especulado de una iteración anterior. Sin llamadas (`blockCallFree`), sin
/// `return` y sin índices que no estén probados en rango.
pub fn specSafe(self: *Codegen, body: []*Node, iv: []const u8, outer: *Scope, accs: *std.StringHashMap(bool), bce: ?*std.StringHashMap([]const u8)) bool {
    var ctx = SpecCtx{ .self = self, .iv = iv, .outer = outer, .accs = accs, .bce = bce };
    return ctx.block(body) and ctx.has_pow;
}


pub const SpecCtx = struct {
    self: *Codegen,
    iv: []const u8,
    outer: *Scope,
    accs: *std.StringHashMap(bool),
    bce: ?*std.StringHashMap([]const u8),
    has_pow: bool = false,

    pub fn block(c: *SpecCtx, body: []*Node) bool {
        for (body) |st| if (!c.stmt(st)) return false;
        return true;
    }

    /// Escribir `name` no se ve fuera de la iteración.
    pub fn localName(c: *SpecCtx, name: []const u8) bool {
        return !c.outer.has(name) and !std.mem.eql(u8, name, c.iv);
    }

    pub fn stmt(c: *SpecCtx, st: *Node) bool {
        switch (st.kind) {
            .assign => {
                const a = st.data.assign;
                if (a.target_node != null or a.extra_targets.len != 0) return false;
                return c.localName(a.target) and c.expr(a.value);
            },
            .aug_assign => {
                const a = st.data.aug_assign;
                if (a.target_node != null) return false;
                if (!c.accs.contains(a.target) and !c.localName(a.target)) return false;
                return c.expr(a.value);
            },
            .expr_stmt => return c.expr(st.data.expr_stmt.expr),
            .if_stmt => {
                const f = st.data.if_stmt;
                if (!c.expr(f.cond) or !c.block(f.then_body)) return false;
                if (f.else_body) |eb| if (!c.block(eb)) return false;
                return true;
            },
            .pass_stmt, .break_stmt, .continue_stmt => return true,
            else => return false,
        }
    }

    pub fn expr(c: *SpecCtx, e: *Node) bool {
        switch (e.kind) {
            .identifier, .int_literal, .float_literal, .bool_literal, .none_literal => return true,
            .binary_op => {
                const b = e.data.binary_op;
                switch (b.op) {
                    .div, .floordiv, .mod => if (expr_mod.divisorMayBeZero(b.right)) return false,
                    .pow => if (expr_mod.isFloatPow(c.self, b)) {
                        c.has_pow = true;
                    } else return false,
                    // Desplazar por un negativo lanza ValueError.
                    .bit_lshift, .bit_rshift => return false,
                    else => {},
                }
                return c.expr(b.left) and c.expr(b.right);
            },
            .unary_op => return c.expr(e.data.unary_op.operand),
            .chained_cmp => {
                for (e.data.chained_cmp.operands) |o| if (!c.expr(o)) return false;
                return true;
            },
            .if_expr => {
                const ie = e.data.if_expr;
                return c.expr(ie.cond) and c.expr(ie.then_val) and c.expr(ie.else_val);
            },
            // Solo `lista[iv]` sobre una lista con el rango probado por la
            // guarda del bucle: cualquier otro índice puede lanzar IndexError.
            .index => {
                const ix = e.data.index;
                const b = c.bce orelse return false;
                return ix.target.kind == .identifier and b.contains(ix.target.data.identifier.name) and
                    ix.index.kind == .identifier and std.mem.eql(u8, ix.index.data.identifier.name, c.iv);
            },
            .call => {
                const cl = e.data.call;
                if (cl.callee.kind != .identifier) return false;
                // `int(x)` y `float(x)` pueden lanzar (`int(nan)`); estos no.
                const safe = [_][]const u8{ "len", "abs", "min", "max" };
                var ok = false;
                for (safe) |p| {
                    if (std.mem.eql(u8, cl.callee.data.identifier.name, p)) ok = true;
                }
                if (!ok) return false;
                // `min(xs)` de una lista vacía es ValueError; con dos o más
                // argumentos sueltos no puede fallar.
                const nm = cl.callee.data.identifier.name;
                if ((std.mem.eql(u8, nm, "min") or std.mem.eql(u8, nm, "max")) and cl.args.len < 2) return false;
                if (cl.kwargs.len != 0 or cl.star_args != null) return false;
                for (cl.args) |a| if (!c.expr(a)) return false;
                return true;
            },
            else => return false,
        }
    }
};


/// Whether the body writes `x[...] = ...` / `x[...] op= ...` directly.
pub fn blockWritesSlot(body: []*Node, x: []const u8) bool {
    for (body) |st| {
        switch (st.kind) {
            .assign, .aug_assign => {
                const tn = if (st.kind == .assign) st.data.assign.target_node else st.data.aug_assign.target_node;
                if (tn) |t| if (t.kind == .index and t.data.index.target.kind == .identifier and
                    std.mem.eql(u8, t.data.index.target.data.identifier.name, x)) return true;
            },
            .if_stmt => {
                if (blockWritesSlot(st.data.if_stmt.then_body, x)) return true;
                if (st.data.if_stmt.else_body) |eb| if (blockWritesSlot(eb, x)) return true;
            },
            .while_stmt => if (blockWritesSlot(st.data.while_stmt.body, x)) return true,
            .for_stmt => if (blockWritesSlot(st.data.for_stmt.body, x)) return true,
            else => {},
        }
    }
    return false;
}


pub fn collectLoopOpt(self: *Codegen, body: []*Node, iv: []const u8, scope: *Scope, opt: *LoopOpt) CodegenError!void {
    var ctx = OptCtx{ .self = self, .body = body, .iv = iv, .scope = scope, .opt = opt };
    for (body) |st| try ctx.stmt(st);
}


pub const OptCtx = struct {
    self: *Codegen,
    body: []*Node,
    iv: []const u8,
    scope: *Scope,
    opt: *LoopOpt,

    pub fn stmt(c: *OptCtx, st: *Node) CodegenError!void {
        switch (st.kind) {
            .assign => {
                if (st.data.assign.target_node) |tn| try c.expr(tn);
                try c.expr(st.data.assign.value);
            },
            .aug_assign => {
                if (st.data.aug_assign.target_node) |tn| try c.expr(tn);
                try c.expr(st.data.aug_assign.value);
            },
            .expr_stmt => try c.expr(st.data.expr_stmt.expr),
            .return_stmt => if (st.data.return_stmt.value) |v| try c.expr(v),
            .if_stmt => {
                try c.expr(st.data.if_stmt.cond);
                for (st.data.if_stmt.then_body) |x| try c.stmt(x);
                if (st.data.if_stmt.else_body) |eb| for (eb) |x| try c.stmt(x);
            },
            .while_stmt => {
                try c.expr(st.data.while_stmt.cond);
                for (st.data.while_stmt.body) |x| try c.stmt(x);
            },
            .for_stmt => {
                try c.expr(st.data.for_stmt.iter);
                for (st.data.for_stmt.body) |x| try c.stmt(x);
            },
            else => {},
        }
    }

    pub fn isList(c: *OptCtx, n: *Node) bool {
        const t = c.self.typeOf(n) orelse return false;
        return t.kind == .list;
    }

    pub fn invariantName(c: *OptCtx, name: []const u8) bool {
        return !std.mem.eql(u8, name, c.iv) and !Codegen.paramRebound(c.body, name);
    }

    /// `x[e]` with invariant list `x` and invariant simple `e`: its hoist.
    pub fn hoistFor(c: *OptCtx, m: *Node) CodegenError!?[]const u8 {
        const ix = m.data.index;
        if (ix.target.kind != .identifier or !c.isList(ix.target) or !c.isList(m)) return null;
        const x = ix.target.data.identifier.name;
        if (!c.invariantName(x) or blockWritesSlot(c.body, x)) return null;
        // Only locals: a global or captured list could be rebound elsewhere.
        if (c.scope.lookup(x) == null) return null;
        const key = switch (ix.index.kind) {
            .identifier => blk: {
                const e = ix.index.data.identifier.name;
                if (!c.invariantName(e) or c.scope.lookup(e) == null) return null;
                break :blk try std.fmt.allocPrint(c.self.arena, "{s}[{s}]", .{ x, e });
            },
            .int_literal => try std.fmt.allocPrint(c.self.arena, "{s}[{d}]", .{ x, ix.index.data.int_literal.value }),
            else => return null,
        };
        for (c.opt.hoists.items) |*h| {
            if (std.mem.eql(u8, h.key, key)) {
                try h.nodes.append(c.self.arena, m);
                return h.name;
            }
        }
        const name = try std.fmt.allocPrint(c.self.arena, "__h{d}", .{c.self.tmp_counter});
        c.self.tmp_counter += 1;
        var nodes = std.ArrayList(*Node).empty;
        try nodes.append(c.self.arena, m);
        try c.opt.hoists.append(c.self.arena, .{ .name = name, .key = key, .nodes = nodes });
        return name;
    }

    pub fn expr(c: *OptCtx, e: *Node) CodegenError!void {
        switch (e.kind) {
            .index => {
                const ix = e.data.index;
                // Container of a further index: maybe hoistable.
                var container: ?[]const u8 = null;
                if (ix.target.kind == .index) {
                    container = try c.hoistFor(ix.target);
                    if (container == null) try c.expr(ix.target);
                } else if (ix.target.kind == .identifier and c.isList(ix.target) and
                    c.invariantName(ix.target.data.identifier.name) and c.scope.lookup(ix.target.data.identifier.name) != null)
                {
                    container = ix.target.data.identifier.name;
                } else try c.expr(ix.target);
                if (container) |cn| if (ix.index.kind == .identifier and std.mem.eql(u8, ix.index.data.identifier.name, c.iv) and c.isList(ix.target)) {
                    try c.opt.bce.put(cn, c.iv);
                };
                try c.expr(ix.index);
            },
            .binary_op => {
                try c.expr(e.data.binary_op.left);
                try c.expr(e.data.binary_op.right);
            },
            .unary_op => try c.expr(e.data.unary_op.operand),
            .if_expr => {
                try c.expr(e.data.if_expr.cond);
                try c.expr(e.data.if_expr.then_val);
                try c.expr(e.data.if_expr.else_val);
            },
            .chained_cmp => for (e.data.chained_cmp.operands) |o| try c.expr(o),
            .call => for (e.data.call.args) |a| try c.expr(a),
            .member => try c.expr(e.data.member.target),
            else => {},
        }
    }
};
