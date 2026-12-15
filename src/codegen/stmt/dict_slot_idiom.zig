//! `d[k] = d.get(k, 0) + 1` and similar: one hash lookup instead of two.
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

/// At the end of a loop iteration, free heap memory held by boxed-int locals
/// that were first-declared directly inside the loop body. These never escape
/// the iteration, so freeing them prevents unbounded growth when arithmetic
/// overflows into big integers inside hot loops.
///
/// A name is only safe to free when it is genuinely iteration-local: it must
/// not exist in the enclosing scope (i.e. an accumulator declared before the
/// loop, like `r = 1` followed by `r = r * n`) and must not be read after the
/// loop. Freeing such a value would leave the surviving variable pointing at
/// reclaimed memory, causing a use-after-free on the next iteration or read.
/// `d[k] = <expr using d.get(k, D)>` / `d[k] = <expr using d[k]>` (the
/// latter is what `d[k] op= x` lowers to): look the key up once and update
/// the value in place, as `getOrPut` would. Python looks `k` up twice; with a
/// pure `k` and an expression that has no other effect on `d` and cannot
/// raise, inserting `D` before computing the value is unobservable.
pub fn emitDictSlotIdiom(self: *Codegen, tn: *Node, value: *Node, dict_ty: *Type, scope: *Scope) CodegenError!bool {
    const d = tn.data.index.target;
    const k = tn.data.index.index;
    if (d.kind != .identifier or !simpleKey(k)) return false;
    const dname = d.data.identifier.name;
    var found: ?*Node = null;
    if (!slotExprOk(self, value, dname, k, &found)) return false;
    const g = found orelse return false;
    // (`d[k]` that may raise where it is caught, its KeyError or what a
    // factory raises: the plain read, `exceptions.wrapForDictIndex`.)
    if (g.kind != .call) if (try @import("../exceptions.zig").wrapForDictIndex(self, d)) |_| return false;
    const gty = self.typeOf(g) orelse return false;
    if (gty.kind == .optional or gty.kind == .none) return false;

    const n = self.tmp_counter;
    self.tmp_counter += 1;
    const slot = try std.fmt.allocPrint(self.arena, "__zs{d}", .{n});
    const cur = try std.fmt.allocPrint(self.arena, "__zv{d}", .{n});
    try self.writeIndent();
    try self.w("{{ const {s} = @constCast(&", .{slot});
    try self.emitExpr(d, scope);
    if (g.kind == .call) {
        try self.ws(").slotOr(");
        try coll.emitElem(self, k, coll.isDynamicKey(dict_ty), scope);
        try self.ws(", ");
        try coll.emitElem(self, g.data.call.args[1], coll.isDynamicElem(dict_ty), scope);
        try self.ws(");");
    } else {
        try self.ws(").slot(");
        try coll.emitElem(self, k, coll.isDynamicKey(dict_ty), scope);
        try self.ws(");");
    }
    try self.w(" const {s} = {s}.*; ", .{ cur, slot });
    // Emit the value with the lookup replaced by the current value.
    const saved = g.*;
    g.* = .{ .kind = .identifier, .line = saved.line, .col = saved.col, .type_id = saved.type_id, .data = .{ .identifier = .{ .name = cur } } };
    defer g.* = saved;
    var inner = Scope.initChild(self.arena, scope);
    try inner.put(cur, gty);
    try self.w("{s}.* = ", .{slot});
    try coll.emitElem(self, value, coll.isDynamicElem(dict_ty), &inner);
    try self.ws("; }\n");
    return true;
}


pub fn simpleKey(k: *Node) bool {
    return switch (k.kind) {
        .identifier, .int_literal, .string_literal, .bool_literal => true,
        else => false,
    };
}


pub fn sameKey(a: *Node, b: *Node) bool {
    if (a.kind != b.kind) return false;
    return switch (a.kind) {
        .identifier => std.mem.eql(u8, a.data.identifier.name, b.data.identifier.name),
        .int_literal => a.data.int_literal.value == b.data.int_literal.value,
        .string_literal => std.mem.eql(u8, a.data.string_literal.value, b.data.string_literal.value),
        .bool_literal => a.data.bool_literal.value == b.data.bool_literal.value,
        else => false,
    };
}


/// The value is built only from names, literals and non-raising operators,
/// and mentions the dict exactly once, as `d.get(k, D)` or `d[k]` (recorded
/// in `found`).
pub fn slotExprOk(self: *Codegen, e: *Node, dname: []const u8, k: *Node, found: *?*Node) bool {
    switch (e.kind) {
        .identifier => return !std.mem.eql(u8, e.data.identifier.name, dname),
        .int_literal, .float_literal, .bool_literal, .string_literal => return true,
        .binary_op => {
            const b = e.data.binary_op;
            switch (b.op) {
                .add, .sub, .mul, .bit_and, .bit_or, .bit_xor => {},
                else => return false,
            }
            return slotExprOk(self, b.left, dname, k, found) and slotExprOk(self, b.right, dname, k, found);
        },
        .unary_op => return e.data.unary_op.op == .neg and slotExprOk(self, e.data.unary_op.operand, dname, k, found),
        .call => {
            const c = e.data.call;
            if (found.* != null) return false;
            if (c.callee.kind != .member or c.args.len != 2 or c.kwargs.len != 0 or c.star_args != null) return false;
            const m = c.callee.data.member;
            if (m.target.kind != .identifier or !std.mem.eql(u8, m.target.data.identifier.name, dname)) return false;
            if (!std.mem.eql(u8, m.name, "get") or !sameKey(c.args[0], k)) return false;
            if (!slotExprOk(self, c.args[1], dname, k, found)) return false;
            found.* = e;
            return true;
        },
        .index => {
            const ix = e.data.index;
            if (found.* != null) return false;
            if (ix.target.kind != .identifier or !std.mem.eql(u8, ix.target.data.identifier.name, dname)) return false;
            if (!sameKey(ix.index, k)) return false;
            found.* = e;
            return true;
        },
        else => return false,
    }
}
