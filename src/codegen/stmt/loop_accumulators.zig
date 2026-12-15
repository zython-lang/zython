//! Integer accumulators in loops (`total += x`) kept unboxed, with the
//! overflow guard that falls back to exact integers.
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
const __vars_range_bounds = @import("range_bounds.zig");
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

pub fn emitAccGuard(self: *Codegen, accs: *std.StringHashMap(bool)) CodegenError!void {
    var it = accs.iterator();
    var first = true;
    while (it.next()) |e| {
        if (!first) try self.ws(" and ");
        first = false;
        if (e.value_ptr.*) {
            try self.w("{s}.fitsBits(62)", .{e.key_ptr.*});
        } else {
            try self.w("{s}.fitsBitsWide(126)", .{e.key_ptr.*});
        }
    }
}


/// Declare the register of each promoted accumulator (i64 when narrow).
pub fn emitAccLoads(self: *Codegen, accs: *std.StringHashMap(bool)) CodegenError!void {
    var it = accs.iterator();
    while (it.next()) |e| {
        try self.writeIndent();
        if (e.value_ptr.*) {
            try self.w("var {s}__r: i64 = {s}.small();\n", .{ e.key_ptr.*, e.key_ptr.* });
        } else {
            try self.w("var {s}__r: i128 = __zy_as_i128({s});\n", .{ e.key_ptr.*, e.key_ptr.* });
        }
    }
}


/// Write each accumulator register back to its Python variable.
pub fn emitAccStores(self: *Codegen, accs: *std.StringHashMap(bool)) CodegenError!void {
    var it = accs.iterator();
    while (it.next()) |e| {
        try self.writeIndent();
        try self.w("{s} = ZyInt.{s}({s}__r);\n", .{ e.key_ptr.*, if (e.value_ptr.*) "fromI64" else "fromI128", e.key_ptr.* });
    }
}


/// Max bits of the i128 terms an unchecked accumulator may add per update.
pub const acc_term_bits: u32 = 88;

/// Max unchecked updates of one accumulator per iteration.
pub const acc_max_updates: u32 = 8;


/// Collect boxed-int locals the native version of this loop can hold in an
/// i128 register and update without overflow checks.
///
/// The native version runs at most 2^32 iterations (|bounds| < 2^31). A local
/// qualifies when the body touches it only through `x += t` / `x -= t`
/// statements (directly or under `if`, never in a nested loop), at most 8 of
/// them, each term built from native counters and literals with |t| < 2^88.
/// The total change is then below 2^32 * 8 * 2^88 = 2^123, so loading it with
/// |x| < 2^126 (checked by the loop guard) keeps the register below 2^127.
/// It is loaded before the loop and written back after it; since the body
/// never otherwise reads it, nothing can observe the register copy. Not used
/// inside a `try` region, whose handler could run without the write-back.
pub fn uncheckedAccs(self: *Codegen, body: []*Node, scope: *Scope, extra: ?*std.StringHashMap(u32), out: *std.StringHashMap(bool)) CodegenError!void {
    return uncheckedAccsT(self, body, scope, extra, out, 32);
}


/// `trip_bits`: cota (en bits) del número de vueltas del bucle.
pub fn uncheckedAccsT(self: *Codegen, body: []*Node, scope: *Scope, extra: ?*std.StringHashMap(u32), out: *std.StringHashMap(bool), trip_bits: u32) CodegenError!void {
    if (self.cur_try_label != null) return;
    __vars_range_bounds.tb_cg = self;
    defer __vars_range_bounds.tb_cg = null;
    var cands = std.StringHashMap(void).init(self.arena);
    collectAccUpdates(body, &cands);
    var it = cands.keyIterator();
    while (it.next()) |k| {
        const t = scope.lookup(k.*) orelse continue;
        if (!(t.kind == .int and t.int.boxed)) continue;
        var count: u32 = 0;
        var maxbits: u32 = 0;
        if (accUsesOk(self, body, k.*, &count, &maxbits, scope, extra) and count > 0 and count <= acc_max_updates) {
            // Narrow (i64) register when 2^(bits + 32 + 3) <= 2^62, guarded by
            // |acc| < 2^62: sums stay far below 2^63.
            // (Con un número de vueltas conocido, la misma cuenta con él.)
            try out.put(k.*, maxbits + trip_bits + 3 <= 62);
        }
    }
}


pub fn collectAccUpdates(body: []*Node, out: *std.StringHashMap(void)) void {
    for (body) |st| switch (st.kind) {
        .aug_assign => {
            const a = st.data.aug_assign;
            if (a.target_node == null and (a.op == .add or a.op == .sub)) out.put(a.target, {}) catch {};
        },
        .if_stmt => {
            collectAccUpdates(st.data.if_stmt.then_body, out);
            if (st.data.if_stmt.else_body) |eb| collectAccUpdates(eb, out);
        },
        else => {},
    };
}


/// Every mention of `name` in `body` is a qualifying update (see
/// `uncheckedAccs`); counts them in `count`.
pub fn accUsesOk(self: *Codegen, body: []*Node, name: []const u8, count: *u32, maxbits: *u32, scope: *Scope, extra: ?*std.StringHashMap(u32)) bool {
    for (body) |st| {
        switch (st.kind) {
            .aug_assign => {
                const a = st.data.aug_assign;
                if (a.target_node == null and std.mem.eql(u8, a.target, name)) {
                    if (a.op != .add and a.op != .sub) return false;
                    const tb = termBits(a.value, scope, extra);
                    if (tb > acc_term_bits) return false;
                    maxbits.* = @max(maxbits.*, tb);
                    count.* += 1;
                    continue;
                }
                if (self.stmtReadsName(st, name)) return false;
            },
            .if_stmt => {
                const f = st.data.if_stmt;
                if (self.exprReadsName(f.cond, name)) return false;
                if (!accUsesOk(self, f.then_body, name, count, maxbits, scope, extra)) return false;
                if (f.else_body) |eb| if (!accUsesOk(self, eb, name, count, maxbits, scope, extra)) return false;
            },
            else => {
                if (self.stmtReadsName(st, name)) return false;
                var one = [_]*Node{st};
                if (Codegen.paramRebound(&one, name)) return false;
            },
        }
    }
    return true;
}
