//! Static bounds of range loops: how many bits a value needs, which
//! indexes are provably in bounds (bounds-check elimination).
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

/// Bits of an accumulator term evaluated by `emitAsI128`, or a large value
/// when it has leaves of unknown magnitude.
/// El generador, para que `termBits` pueda acotar una llamada (lo fija
/// `uncheckedAccs`; el compilador es de un hilo).
pub var tb_cg: ?*Codegen = null;


/// Análisis de rango entre funciones: la cota (en bits) de lo que devuelve
/// una función de enteros con clon nativo (fastint.zig) dadas las cotas de
/// sus argumentos, recorriendo su cuerpo (asignaciones, `if`, `return`).
/// Con bucles o recursión no hay cota (1000).
pub fn callRetBits(cg: *Codegen, e: *Node, scope: *Scope, extra: ?*std.StringHashMap(u32), depth: u32) u32 {
    if (depth > 4) return 1000;
    const c = e.data.call;
    if (!cg.fastCallable(c)) return 1000;
    const nm = c.callee.data.identifier.name;
    const inst = (cg.m.instanceNamed(nm) orelse return 1000).*;
    var env = std.StringHashMap(u32).init(cg.arena);
    for (inst.params, c.args) |p, a| {
        const b = termBits(a, scope, extra);
        if (b > 63) return 1000;
        env.put(p.name, b) catch return 1000;
    }
    var ret: u32 = 0;
    if (!rangeBody(cg, inst.body, &env, &ret, depth)) return 1000;
    return ret;
}


pub fn rangeBody(cg: *Codegen, body: []*Node, env: *std.StringHashMap(u32), ret: *u32, depth: u32) bool {
    for (body) |st| switch (st.kind) {
        .assign => {
            const a = st.data.assign;
            if (a.target_node != null or a.extra_targets.len != 0) return false;
            const b = rangeExpr(cg, a.value, env, depth);
            const prev = env.get(a.target) orelse 0;
            env.put(a.target, @max(prev, b)) catch return false;
        },
        .aug_assign => {
            const a = st.data.aug_assign;
            if (a.target_node != null) return false;
            const cur = env.get(a.target) orelse return false;
            const v = rangeExpr(cg, a.value, env, depth);
            env.put(a.target, switch (a.op) {
                .add, .sub => @max(cur, v) + 1,
                .mul => cur + v,
                else => 1000,
            }) catch return false;
        },
        .return_stmt => {
            const v = st.data.return_stmt.value orelse return false;
            ret.* = @max(ret.*, rangeExpr(cg, v, env, depth));
        },
        .if_stmt => {
            const f = st.data.if_stmt;
            _ = rangeExpr(cg, f.cond, env, depth);
            var e2 = env.clone() catch return false;
            if (!rangeBody(cg, f.then_body, env, ret, depth)) return false;
            if (f.else_body) |eb| if (!rangeBody(cg, eb, &e2, ret, depth)) return false;
            // Tras el `if`, la cota mayor de las dos ramas.
            var it = e2.iterator();
            while (it.next()) |kv| {
                const cur = env.get(kv.key_ptr.*) orelse 0;
                env.put(kv.key_ptr.*, @max(cur, kv.value_ptr.*)) catch return false;
            }
        },
        .pass_stmt => {},
        .expr_stmt => if (st.data.expr_stmt.expr.kind != .string_literal) return false,
        else => return false,
    };
    return true;
}


/// La mayor cota de un valor intermedio en el último `callRetBits`.
pub var range_max: u32 = 0;


/// ¿Se puede llamar al clon acotado (`__zb`, sin comprobaciones)? Todos
/// los argumentos nativos y ningún valor de la función pasa de 62 bits.
pub fn boundedCallOk(cg: *Codegen, e: *Node, scope: *Scope) bool {
    const c = e.data.call;
    if (!cg.fastCallable(c)) return false;
    const nm = c.callee.data.identifier.name;
    const inst = (cg.m.instanceNamed(nm) orelse return false).*;
    if (!@import("../fastint.zig").boundedCandidate(inst)) return false;
    for (c.args) |a| if (!expr_mod.isNativeIntExpr(a, scope)) return false;
    range_max = 0;
    const r = callRetBits(cg, e, scope, null, 0);
    return r <= 62 and range_max <= 62;
}


pub fn rangeExpr(cg: *Codegen, e: *Node, env: *std.StringHashMap(u32), depth: u32) u32 {
    const b = rangeExpr0(cg, e, env, depth);
    range_max = @max(range_max, b);
    return b;
}


pub fn rangeExpr0(cg: *Codegen, e: *Node, env: *std.StringHashMap(u32), depth: u32) u32 {
    switch (e.kind) {
        .identifier => return env.get(e.data.identifier.name) orelse 1000,
        .int_literal => {
            const v = e.data.int_literal.value;
            const mag: u128 = @intCast(if (v < 0) -v else v);
            return 128 - @as(u32, @clz(mag));
        },
        .bool_literal => return 1,
        .binary_op => {
            const b = e.data.binary_op;
            switch (b.op) {
                .eq, .neq, .lt, .gt, .le, .ge, .logic_and, .logic_or => {
                    _ = rangeExpr(cg, b.left, env, depth);
                    _ = rangeExpr(cg, b.right, env, depth);
                    return 1;
                },
                else => {},
            }
            const l = rangeExpr(cg, b.left, env, depth);
            const r = rangeExpr(cg, b.right, env, depth);
            return switch (b.op) {
                .add, .sub => @max(l, r) + 1,
                .mul => l + r,
                .floordiv => l,
                .mod => r,
                else => 1000,
            };
        },
        .unary_op => return if (e.data.unary_op.op == .neg) rangeExpr(cg, e.data.unary_op.operand, env, depth) else 1000,
        .if_expr => return @max(rangeExpr(cg, e.data.if_expr.then_val, env, depth), rangeExpr(cg, e.data.if_expr.else_val, env, depth)),
        .call => {
            // Otra función de enteros: sus argumentos con las cotas de aquí.
            const c = e.data.call;
            if (!cg.fastCallable(c)) return 1000;
            var ex = std.StringHashMap(u32).init(cg.arena);
            var tmp_scope = Scope.init(cg.arena);
            for (c.args, 0..) |a, k| {
                const b = rangeExpr(cg, a, env, depth);
                const key = std.fmt.allocPrint(cg.arena, "__rb{d}", .{k}) catch return 1000;
                ex.put(key, b) catch return 1000;
            }
            // Llamada sintética con identificadores acotados por `ex`.
            const args = cg.arena.alloc(*Node, c.args.len) catch return 1000;
            for (c.args, 0..) |a, k| {
                const n = cg.arena.create(Node) catch return 1000;
                n.* = a.*;
                n.* = .{ .kind = .identifier, .line = a.line, .col = a.col, .type_id = a.type_id, .data = .{ .identifier = .{ .name = std.fmt.allocPrint(cg.arena, "__rb{d}", .{k}) catch return 1000 } } };
                args[k] = n;
            }
            const call = cg.arena.create(Node) catch return 1000;
            call.* = e.*;
            call.data.call.args = args;
            return callRetBits(cg, call, &tmp_scope, &ex, depth + 1);
        },
        else => return 1000,
    }
}


pub fn termBits(e: *Node, scope: *Scope, extra: ?*std.StringHashMap(u32)) u32 {
    switch (e.kind) {
        .call => return if (tb_cg) |cg| callRetBits(cg, e, scope, extra, 0) else 1000,
        .identifier => {
            if (expr_mod.identIsNativeI64(e, scope)) return Codegen.native_iv_bits;
            if (extra) |ex| if (ex.get(e.data.identifier.name)) |b| return b;
            return 1000;
        },
        .int_literal => {
            const v = e.data.int_literal.value;
            const mag: u128 = @intCast(if (v < 0) -v else v);
            return 128 - @as(u32, @clz(mag));
        },
        .binary_op => {
            const b = e.data.binary_op;
            const l = termBits(b.left, scope, extra);
            const r = termBits(b.right, scope, extra);
            // `//` and `%` only by a nonzero literal: an unchecked i128
            // division by a zero counter would be undefined behavior rather
            // than ZeroDivisionError.
            if ((b.op == .floordiv or b.op == .mod) and expr_mod.divisorMayBeZero(b.right)) return 1000;
            return switch (b.op) {
                .add, .sub => @max(l, r) + 1,
                .mul => l + r,
                .floordiv => l,
                .mod => r,
                else => 1000,
            };
        },
        .unary_op => return if (e.data.unary_op.op == .neg) termBits(e.data.unary_op.operand, scope, extra) else 1000,
        else => return 1000,
    }
}


/// True when every mention of `iv` in `body` is an index into one of the
/// bounds-proven lists, so the loop can iterate those lists' elements instead
/// of an index (`for (a, b) |*x, y|`), which is what Zig code would do.
pub fn ivOnlyIndexes(self: *Codegen, body: []*Node, iv: []const u8, bce: *std.StringHashMap([]const u8)) bool {
    for (body) |st| if (!ivOnlyIndexesStmt(self, st, iv, bce)) return false;
    return true;
}


pub fn ivOnlyIndexesStmt(self: *Codegen, st: *Node, iv: []const u8, bce: *std.StringHashMap([]const u8)) bool {
    switch (st.kind) {
        .assign => {
            const a = st.data.assign;
            if (a.target_node) |tn| if (!ivOnlyIndexesExpr(self, tn, iv, bce)) return false;
            return ivOnlyIndexesExpr(self, a.value, iv, bce);
        },
        .aug_assign => {
            const a = st.data.aug_assign;
            if (a.target_node) |tn| if (!ivOnlyIndexesExpr(self, tn, iv, bce)) return false;
            return ivOnlyIndexesExpr(self, a.value, iv, bce);
        },
        .expr_stmt => return ivOnlyIndexesExpr(self, st.data.expr_stmt.expr, iv, bce),
        .if_stmt => {
            const f = st.data.if_stmt;
            if (!ivOnlyIndexesExpr(self, f.cond, iv, bce)) return false;
            if (!ivOnlyIndexes(self, f.then_body, iv, bce)) return false;
            if (f.else_body) |eb| if (!ivOnlyIndexes(self, eb, iv, bce)) return false;
            return true;
        },
        .pass_stmt, .break_stmt, .continue_stmt => return true,
        // Nested loops and anything else: only if they never mention it.
        else => return !self.stmtReadsName(st, iv),
    }
}


pub fn ivOnlyIndexesExpr(self: *Codegen, e: *Node, iv: []const u8, bce: *std.StringHashMap([]const u8)) bool {
    if (!self.exprReadsName(e, iv)) return true;
    switch (e.kind) {
        .index => {
            const ix = e.data.index;
            if (ix.index.kind == .identifier and std.mem.eql(u8, ix.index.data.identifier.name, iv) and
                ix.target.kind == .identifier and bce.contains(ix.target.data.identifier.name)) return true;
            return ivOnlyIndexesExpr(self, ix.target, iv, bce) and ivOnlyIndexesExpr(self, ix.index, iv, bce);
        },
        .binary_op => return ivOnlyIndexesExpr(self, e.data.binary_op.left, iv, bce) and ivOnlyIndexesExpr(self, e.data.binary_op.right, iv, bce),
        .unary_op => return ivOnlyIndexesExpr(self, e.data.unary_op.operand, iv, bce),
        .if_expr => {
            const ie = e.data.if_expr;
            return ivOnlyIndexesExpr(self, ie.cond, iv, bce) and ivOnlyIndexesExpr(self, ie.then_val, iv, bce) and ivOnlyIndexesExpr(self, ie.else_val, iv, bce);
        },
        .chained_cmp => {
            for (e.data.chained_cmp.operands) |o| if (!ivOnlyIndexesExpr(self, o, iv, bce)) return false;
            return true;
        },
        .call => {
            for (e.data.call.args) |a| if (!ivOnlyIndexesExpr(self, a, iv, bce)) return false;
            return true;
        },
        else => return false,
    }
}


/// Lists the body writes through `list[iv] = ...` (their capture is a pointer).
pub fn bceWritten(self: *Codegen, body: []*Node, iv: []const u8, out: *std.StringHashMap(void)) void {
    for (body) |st| {
        switch (st.kind) {
            .assign, .aug_assign => {
                const tn = if (st.kind == .assign) st.data.assign.target_node else st.data.aug_assign.target_node;
                if (tn) |t| {
                    if (t.kind == .index and t.data.index.target.kind == .identifier and
                        t.data.index.index.kind == .identifier and
                        std.mem.eql(u8, t.data.index.index.data.identifier.name, iv))
                    {
                        out.put(t.data.index.target.data.identifier.name, {}) catch {};
                    }
                }
            },
            .if_stmt => {
                bceWritten(self, st.data.if_stmt.then_body, iv, out);
                if (st.data.if_stmt.else_body) |eb| bceWritten(self, eb, iv, out);
            },
            else => {},
        }
    }
}
