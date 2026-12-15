//! Tuple unpacking (`a, *b, c = ...`) and `del`.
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
const openOptionalWrite = @import("assign.zig").openOptionalWrite;
const closeOptionalWrite = @import("assign.zig").closeOptionalWrite;

/// `.tuple_unpack` in `emitStmtImpl`.
pub fn emitTupleUnpackStmt(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const tu = node.data.tuple_unpack;
    // `a, b = t = v` reaches here as `a, b = (t := v)`: declare `t` first.
    try emitWalrusDecls(self, tu.value, scope);
    // A tuple of another length (the empty one too): Python's ValueError
    // when it runs (the value is computed first).
    // (What the monomorphizer says the value is here, or the variable's.)
    const unpack_ty: ?*Type = blk: {
        const nt = self.typeOf(tu.value);
        if (nt != null and nt.?.kind == .tuple) break :blk nt;
        break :blk if (tu.value.kind == .identifier) (scope.lookup(tu.value.data.identifier.name) orelse nt) else nt;
    };
    // A value that is None (a function that returns nothing, or always
    // raises: `self._buffer_encode(...)` of a base that only raises
    // NotImplementedError): the call, then Python's TypeError.
    const none_val = if (unpack_ty) |vt| vt.kind == .void or vt.kind == .none else false;
    if (none_val or (tu.star_index == null and unpack_ty != null and unpack_ty.?.kind == .tuple and (unpack_ty.?.tuple_elems.len > 0 or unpack_ty.?.elem == null) and unpack_ty.?.tuple_elems.len != tu.targets.len)) {
        const vt = unpack_ty.?;
        const few = !none_val and vt.tuple_elems.len < tu.targets.len;
        try self.writeIndent();
        try self.ws(if (tu.value.kind == .identifier) "_ = &" else "_ = ");
        try self.emitExpr(tu.value, scope);
        try self.ws(";\n");
        try self.writeIndent();
        const msg = if (none_val)
            "cannot unpack non-iterable NoneType object"
        else if (few)
            try std.fmt.allocPrint(self.arena, "not enough values to unpack (expected {d}, got {d})", .{ tu.targets.len, vt.tuple_elems.len })
        else
            try std.fmt.allocPrint(self.arena, "too many values to unpack (expected {d}, got {d})", .{ tu.targets.len, vt.tuple_elems.len });
        try self.w("if (true) {{ __zy_raise({s}, \"{s}\") catch {{}}; {s} }}\n", .{ if (none_val) "__ZY_TYPE_ERROR" else "__ZY_VALUE_ERROR", msg, try @import("../asyncio.zig").failStmt(self) });
        // (The names exist for what follows, which never runs.)
        for (tu.targets) |tgt| {
            if (scope.has(tgt)) continue;
            const dyn = try self.store.mkDynamic();
            const tt = self.m.declTypeOf(node, tgt) orelse dyn;
            const t = if (tt.kind == .unknown) dyn else tt;
            try self.writeIndent();
            const nm = try self.sanitizeIdent(tgt);
            try self.w("var {s}: {s} = undefined;\n", .{ nm, try self.declTypeName(t, null) });
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{nm});
            try scope.put(tgt, t);
        }
        return;
    }
    // If RHS is a tuple literal, unpack directly without indexing: all
    // positions (including a starred one) are known at compile time.
    if (tu.value.kind == .tuple) {
        const elems = tu.value.data.tuple.elements;
        const star = tu.star_index;
        const tail = if (star) |si| tu.targets.len - si - 1 else 0;
        // Python evaluates the whole right-hand side before binding any
        // target, so `a, b = b, a` swaps. Snapshot each element into a
        // temporary first whenever a target is already bound.
        var needs_snapshot = false;
        for (tu.targets) |tgt| {
            if (scope.has(tgt) or self.captureIsPtr(tgt)) needs_snapshot = true;
        }
        var snap: []const []const u8 = &.{};
        if (needs_snapshot) {
            const names = try self.arena.alloc([]const u8, elems.len);
            for (elems, 0..) |el, ei| {
                const b = self.tmp_counter;
                self.tmp_counter += 1;
                names[ei] = try std.fmt.allocPrint(self.arena, "__tv{d}", .{b});
                try self.writeIndent();
                try self.w("const {s} = ", .{names[ei]});
                try self.emitExpr(el, scope);
                try self.ws(";\n");
            }
            snap = names;
        }
        for (tu.targets, 0..) |tgt, idx| {
            const declared = scope.has(tgt) or self.captureIsPtr(tgt);
            // (Without a star, each name has its item's type.)
            const ity: ?*Type = if (star == null and idx < elems.len) self.typeOf(elems[idx]) else null;
            // The variable's own type, when it holds more than this first
            // value (`quote = None` here, a str later): declared with it.
            const own_ty0: ?*Type = if (declared or star != null) null else if (self.m.declTypeOf(node, tgt)) |dt|
                (if (dt.kind != .unknown and (ity == null or !dt.eql(ity.?))) dt else null)
            else
                null;
            // (`None` alone: Zig gives `null` no type of its own.)
            const own_ty: ?*Type = own_ty0 orelse if (!declared and star == null and ity != null and ity.?.kind == .none) ity else null;
            if (!declared) try scope.put(tgt, own_ty orelse ity orelse try self.store.mkUnknown());
            try self.writeIndent();
            var own_tn: ?[]const u8 = null;
            if (declared) {
                try self.w("{s} = ", .{try unpackLhs(self, tgt)});
            } else if (own_ty) |ot| {
                own_tn = try self.declTypeName(ot, null);
                try self.w("var {s}: {s} = __zy_conv_as({s}, ", .{ try self.sanitizeIdent(tgt), own_tn.?, own_tn.? });
            } else {
                // `var`, not `const`: an unpacked name may be rebound
                // later (e.g. the classic `a, b = b, a` swap). A class is
                // a name for it (`Pickler, U = _Pickler, _U`).
                const cls = ity != null and ity.?.kind == .instance and ity.?.is_class_ref;
                // (A text, so `a, b = '', ''` and then `a += x` is a slice, not
                // the literal's array.)
                if (!cls and ity != null and ity.?.kind == .string) {
                    try self.w("var {s}: []const u8 = ", .{try self.sanitizeIdent(tgt)});
                } else try self.w("{s} {s} = ", .{ if (cls) "const" else "var", try self.sanitizeIdent(tgt) });
            }
            if (star != null and idx == star.?) {
                // Starred target: collect the middle elements into a list.
                const lo = idx;
                const hi = if (elems.len >= tail) elems.len - tail else lo;
                const sub: []const []const u8 = if (snap.len >= @max(lo, hi)) snap[lo..@max(lo, hi)] else &.{};
                try emitElemsAsList(self, elems[lo..@max(lo, hi)], sub, scope);
            } else {
                const eidx = if (star != null and idx > star.?)
                    elems.len - (tu.targets.len - idx)
                else
                    idx;
                if (eidx < elems.len) {
                    // A declared dynamic variable receives the value boxed.
                    const box = declared and (if (scope.lookup(tgt)) |dt| dt.kind == .dynamic else false) and
                        (if (self.typeOf(elems[eidx])) |et| et.kind != .dynamic else false);
                    // A declared scalar: the value converted to it (another
                    // specialization may give a dynamic one; the identity, at
                    // compile time, when the types already match).
                    const conv = !box and declared and (if (scope.lookup(tgt)) |dt| (dt.kind == .int or dt.kind == .float or dt.kind == .bool or dt.kind == .string or dt.kind == .list or dt.kind == .dict or dt.kind == .set or dt.kind == .optional or dt.kind == .instance) else false);
                    if (box) try self.ws("ZyAny.from(");
                    if (conv) try self.w("__zy_conv_as(@TypeOf({s}), ", .{try unpackLhs(self, tgt)});
                    if (snap.len > eidx) {
                        try self.ws(snap[eidx]);
                    } else {
                        try self.emitExpr(elems[eidx], scope);
                    }
                    if (box or conv) try self.ws(")");
                } else {
                    try self.ws("undefined");
                }
            }
            if (own_tn != null) try self.ws(")");
            try self.ws(";\n");
            if (!declared) {
                try self.writeIndent();
                try self.w("_ = &{s};\n", .{try self.sanitizeIdent(tgt)});
            }
        }
        return;
    }
    // Evaluate RHS into a uniquely named temp, then take each target
    // out of it. A ZyList is accessed through its methods; anything
    // else (a Zig slice or tuple) is indexed directly.
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    const tmp = try std.fmt.allocPrint(self.arena, "__tu_rhs{d}", .{n});
    const rhs_ty = self.typeOf(tu.value);
    // A string: unpacked as the list of its characters.
    const is_str = rhs_ty != null and rhs_ty.?.kind == .string;
    // A generator: the list of the items it gives (`__zy_gen_unpack`).
    const is_gen = rhs_ty != null and rhs_ty.?.kind == .generator;
    // A dict, set or range: the list of what it iterates (`__zy_list_copy`).
    const iter_elem: ?*Type = if (rhs_ty) |rt| switch (rt.kind) {
        .dict => rt.key,
        .set => rt.elem,
        .range => try self.store.mkInt(64, true),
        // A view of a dict: what it gives (its keys, values or pairs).
        .dictview => rt.ret,
        else => null,
    } else null;
    const is_list = is_str or is_gen or iter_elem != null or (rhs_ty != null and rhs_ty.?.kind == .list);
    // A Zig tuple (an anonymous struct) cannot be sliced at runtime, so
    // a starred target over one is materialized field by field.
    const tuple_len: ?usize = if (rhs_ty != null and rhs_ty.?.kind == .tuple)
        rhs_ty.?.tuple_elems.len
    else
        null;
    // A dynamic value: its items, checked against the number of targets.
    // (Also one the monomorphizer left untyped: whatever it holds, by its
    // items, as it runs.)
    // (One that may be None too, `entry = cache.get(k, None)`: None is
    // Python's TypeError there.)
    const opt_dyn = rhs_ty != null and rhs_ty.?.kind == .optional and rhs_ty.?.elem != null and rhs_ty.?.elem.?.kind == .dynamic;
    if (rhs_ty == null or rhs_ty.?.kind == .dynamic or rhs_ty.?.kind == .unknown or opt_dyn) {
        const wr: @import("../exceptions.zig").RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null)
            try @import("../exceptions.zig").raiseWrap(self)
        else
            .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
        // A new tuple nobody else holds (`a, b = f()` with every `return`
        // of `f` a tuple it builds): once its items are taken, its storage
        // is given back.
        const drop_src = @import("freshness.zig").freshDynTuple(self, tu.value);
        try self.writeIndent();
        if (drop_src) {
            try self.w("const {s}_src = ZyAny.from(", .{tmp});
            try self.emitExpr(tu.value, scope);
            try self.ws(");\n");
            try self.writeIndent();
            try self.w("const {s} = {s}__zy_dyn_unpack({s}_src", .{ tmp, wr.prefix, tmp });
        } else {
            try self.w("const {s} = {s}__zy_dyn_unpack(ZyAny.from(", .{ tmp, wr.prefix });
            try self.emitExpr(tu.value, scope);
            try self.ws(")");
        }
        try self.w(", {d}, {}){s};\n", .{ tu.targets.len - @intFromBool(tu.star_index != null), tu.star_index != null, wr.suffix });
        defer if (drop_src) {
            self.writeIndent() catch {};
            self.w("__zy_any_tuple_drop({s}_src);\n", .{tmp}) catch {};
        };
        const dyn = try self.store.mkDynamic();
        for (tu.targets, 0..) |tgt, idx| {
            const discard = std.mem.eql(u8, tgt, "_");
            const declared = discard or scope.has(tgt) or self.captureIsPtr(tgt);
            if (!declared) try scope.put(tgt, dyn);
            try self.writeIndent();
            if (discard) {
                try self.ws("_ = ");
            } else if (declared) {
                try self.w("{s} = ", .{try unpackLhs(self, tgt)});
            } else {
                try self.w("var {s}: ZyAny = ", .{try self.sanitizeIdent(tgt)});
            }
            const tail = tu.targets.len - idx - 1;
            // A name already declared with its own type (`i` an int): the
            // dynamic item converted to it.
            // A name already declared (`i` an int, a generator's field):
            // the dynamic item converted to what it holds.
            const conv_ty: ?[]const u8 = if (declared and !discard) try self.sanitizeIdent(tgt) else null;
            if (conv_ty) |nm| try self.w("__zy_conv_as(@TypeOf({s}), ", .{nm});
            if (tu.star_index != null and idx == tu.star_index.?) {
                try self.w("__zy_dyn_list_of({s}[{d} .. {s}.len - {d}])", .{ tmp, idx, tmp, tail });
            } else if (tu.star_index != null and idx > tu.star_index.?) {
                try self.w("{s}[{s}.len - {d}]", .{ tmp, tmp, tail + 1 });
            } else {
                try self.w("{s}[{d}]", .{ tmp, idx });
            }
            if (conv_ty != null) try self.ws(")");
            try self.ws(";\n");
            if (!declared) {
                try self.writeIndent();
                try self.w("_ = &{s};\n", .{try self.sanitizeIdent(tgt)});
            }
        }
        return;
    }
    try self.writeIndent();
    try self.w("const {s} = ", .{tmp});
    if (is_list and !is_gen) {
        // Its items, checked against the targets (Python's ValueError).
        const wr = try @import("../exceptions.zig").raiseWrap(self);
        try self.w("{s}__zy_unpack_seq(", .{wr.prefix});
        if (is_str or iter_elem != null) {
            try self.w("__zy_list_copy({s}, ", .{if (is_str) "[]const u8" else try types.zigTypeName(self.arena, iter_elem.?)});
            try @import("../call/iterable_builtins.zig").emitIterArg(self, tu.value, scope);
            try self.ws(")");
        } else try self.emitExpr(tu.value, scope);
        try self.w(", {d}, {}, {}){s}", .{ tu.targets.len - @intFromBool(tu.star_index != null), tu.star_index != null, !is_str and iter_elem == null, wr.suffix });
    } else if (is_gen) {
        const wr = try @import("../exceptions.zig").raiseWrap(self);
        try self.w("{s}__zy_gen_unpack(", .{wr.prefix});
        try self.emitExpr(tu.value, scope);
        try self.w(", {d}, {}){s}", .{ tu.targets.len - @intFromBool(tu.star_index != null), tu.star_index != null, wr.suffix });
    } else if (tuple_len != null) {
        // (In the tuple's own type: a value that comes out of no fixed
        // type here, `_exithandlers.pop()`, is converted to it.)
        try self.w("__zy_conv_as({s}, ", .{try types.zigTypeName(self.arena, rhs_ty.?)});
        try self.emitExpr(tu.value, scope);
        try self.ws(")");
    } else try self.emitExpr(tu.value, scope);
    try self.ws(";\n");
    try self.writeIndent();
    try self.w("_ = &{s};\n", .{tmp});
    // Un namedtuple: cada destino es un campo del objeto.
    const nt_cd: ?ast.ClassDef = blk: {
        if (rhs_ty == null or rhs_ty.?.kind != .instance or tu.star_index != null) break :blk null;
        const cn = self.m.classes.get(rhs_ty.?.class_name) orelse break :blk null;
        if (!cn.data.class_def.is_namedtuple or cn.data.class_def.dc_fields.len != tu.targets.len) break :blk null;
        break :blk cn.data.class_def;
    };
    if (nt_cd) |cd| {
        const fmap = self.m.class_fields.get(cd.name);
        for (tu.targets, 0..) |tgt, idx| {
            const fname = cd.dc_fields[idx].name;
            const discard = std.mem.eql(u8, tgt, "_");
            const declared = discard or scope.has(tgt) or self.captureIsPtr(tgt);
            // What the monomorphizer declares the name with (the field
            // converts to it), as for any unpacking.
            const decl_t: ?*Type = if (declared) null else self.m.declTypeOf(node, tgt);
            if (!declared) {
                const fty = if (fmap) |fm| fm.get(fname) else null;
                try scope.put(tgt, decl_t orelse fty orelse try self.store.mkUnknown());
            }
            try self.writeIndent();
            const field = try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ tmp, try self.sanitizeIdent(fname) });
            if (discard) {
                try self.w("_ = {s};\n", .{field});
            } else if (declared) {
                const nm = try unpackLhs(self, tgt);
                try self.w("{s} = __zy_conv_as(@TypeOf({s}), {s});\n", .{ nm, nm, field });
            } else if (decl_t) |dt| {
                const tn = try self.declTypeName(dt, null);
                try self.w("var {s}: {s} = __zy_conv_as({s}, {s});\n", .{ try self.sanitizeIdent(tgt), tn, tn, field });
            } else {
                try self.w("var {s} = {s};\n", .{ try self.sanitizeIdent(tgt), field });
            }
            if (!declared) {
                try self.writeIndent();
                try self.w("_ = &{s};\n", .{try self.sanitizeIdent(tgt)});
            }
        }
        return;
    }
    for (tu.targets, 0..) |tgt, idx| {
        // `a, _ = f()`: `_` es "descartar"; en Zig no es un nombre.
        const discard = std.mem.eql(u8, tgt, "_");
        const declared = discard or scope.has(tgt) or self.captureIsPtr(tgt);
        // What the monomorphizer declares this binding with (its type over
        // the whole specialization): the item converts to it.
        const decl_t: ?*Type = if (declared) null else self.m.declTypeOf(node, tgt);
        if (decl_t) |dt| {
            try scope.put(tgt, dt);
        } else if (!declared) {
            if (tu.star_index != null and idx == tu.star_index.? and rhs_ty != null and rhs_ty.?.kind == .list) {
                try scope.put(tgt, rhs_ty.?);
            } else if (tu.star_index != null and idx == tu.star_index.? and is_gen and rhs_ty.?.elem != null) {
                try scope.put(tgt, try self.store.mkList(rhs_ty.?.elem.?));
            } else if (iter_elem) |ie| {
                try scope.put(tgt, if (tu.star_index != null and idx == tu.star_index.?) try self.store.mkList(ie) else ie);
            } else if (tu.star_index == null and rhs_ty != null and rhs_ty.?.kind == .tuple and idx < rhs_ty.?.tuple_elems.len) {
                // A fixed tuple: each target its item's type.
                try scope.put(tgt, rhs_ty.?.tuple_elems[idx]);
            } else if (rhs_ty != null and rhs_ty.?.elem != null and
                (tu.star_index == null or idx != tu.star_index.?))
            {
                try scope.put(tgt, rhs_ty.?.elem.?);
            } else {
                try scope.put(tgt, try self.store.mkUnknown());
            }
        }
        try self.writeIndent();
        if (discard) {
            try self.ws("_ = (");
        } else if (declared) {
            const nm = try unpackLhs(self, tgt);
            try self.w("{s} = __zy_conv_as(@TypeOf({s}), ", .{ nm, nm });
        } else if (decl_t) |dt| {
            const tn = try self.declTypeName(dt, null);
            try self.w("var {s}: {s} = __zy_conv_as({s}, ", .{ try self.sanitizeIdent(tgt), tn, tn });
        } else {
            try self.w("var {s} = (", .{try self.sanitizeIdent(tgt)});
        }
        if (tu.star_index != null and idx == tu.star_index.?) {
            const tail = tu.targets.len - idx - 1;
            if (is_list) {
                try self.w("__zy_star_rest({s}, {d}, {s}.len() - {d})", .{ tmp, idx, tmp, tail });
            } else if (tuple_len) |tl| {
                const hi = if (tl >= tail) tl - tail else idx;
                const et = if (rhs_ty.?.tuple_elems.len > idx)
                    try types.zigTypeName(self.arena, rhs_ty.?.tuple_elems[idx])
                else
                    "ZyInt";
                const b = self.tmp_counter;
                self.tmp_counter += 1;
                try self.w("__stblk{d}: {{ var __st{d} = ZyList({s}).init(); ", .{ b, b, et });
                var k: usize = idx;
                while (k < hi) : (k += 1) {
                    try self.w("__st{d}.append({s}[{d}]); ", .{ b, tmp, k });
                }
                try self.w("_ = &__st{d}; break :__stblk{d} __st{d}; }}", .{ b, b, b });
            } else {
                try self.w("{s}[{d}..{s}.len - {d}]", .{ tmp, idx, tmp, tail });
            }
        } else if (tu.star_index != null and idx > tu.star_index.?) {
            const from_end = tu.targets.len - idx;
            if (is_list) {
                try self.w("{s}.get(-{d})", .{ tmp, from_end });
            } else if (tuple_len) |tl| {
                try self.w("{s}[{d}]", .{ tmp, tl - from_end });
            } else {
                try self.w("{s}[{s}.len - {d}]", .{ tmp, tmp, from_end });
            }
        } else {
            if (is_list) {
                try self.w("{s}.get({d})", .{ tmp, idx });
            } else {
                try self.w("{s}[{d}]", .{ tmp, idx });
            }
        }
        try self.ws(");\n");
        if (!declared) {
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{try self.sanitizeIdent(tgt)});
        }
    }
}


/// `.del_stmt` in `emitStmtImpl`.
pub fn emitDelStmt(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    // `del d[k]` removes the entry from a dict (KeyError if absent).
    // `del x` on a plain identifier just suppresses the value.
    const tgt = node.data.del_stmt.target;
    // Deleting from a container that may be None: from the container inside.
    if (tgt.kind == .index or tgt.kind == .slice) {
        const recv = if (tgt.kind == .index) tgt.data.index.target else tgt.data.slice.target;
        if (try openOptionalWrite(self, recv, scope, node.line, "does not support item deletion")) |ow_| {
            var ow = ow_;
            const t2 = try self.arena.create(Node);
            t2.* = tgt.*;
            if (tgt.kind == .index) t2.data.index.target = ow.recv else t2.data.slice.target = ow.recv;
            var n2 = node.*;
            n2.data.del_stmt.target = t2;
            try emitDelStmt(self, &n2, &ow.scope);
            try closeOptionalWrite(self, ow);
            return;
        }
    }
    // `del xs[a:b:c]`: quita esas casillas.
    if (tgt.kind == .slice) {
        const sl = tgt.data.slice;
        const st_ty = self.typeOf(sl.target);
        // A bytearray too: its bytes are a list of the same shape; a
        // dynamic value, by what it holds.
        if (st_ty == null or (st_ty.?.kind != .list and st_ty.?.kind != .bytearray and st_ty.?.kind != .dynamic)) return CodegenError.UnsupportedConstruct;
        try self.writeIndent();
        if (st_ty.?.kind == .dynamic) {
            try self.ws("__zy_any_delslice(");
            try self.emitExpr(sl.target, scope);
        } else {
            try self.ws("__zy_list_delslice(@constCast(&");
            try self.emitExpr(sl.target, scope);
            try self.ws(")");
        }
        try self.ws(", ");
        if (sl.lower) |l| try @import("../expr.zig").emitSliceBound(self, l, "std.math.maxInt(i64)", scope) else try self.ws("std.math.maxInt(i64)");
        try self.ws(", ");
        if (sl.upper) |u| try @import("../expr.zig").emitSliceBound(self, u, "std.math.minInt(i64)", scope) else try self.ws("std.math.minInt(i64)");
        try self.ws(", ");
        if (sl.step) |s| try self.emitAsI64(s, scope) else try self.ws("1");
        try self.ws(");\n");
        return;
    }
    if (tgt.kind == .index) {
        const recv = tgt.data.index.target;
        const recv_ty = self.typeOf(recv);
        // Instance __delitem__: `del obj[k]` -> Class___delitem__(&obj, k).
        if (recv_ty != null and recv_ty.?.kind == .instance and
            self.m.classMethod(recv_ty.?.class_name, "__delitem__") != null)
        {
            // It may raise (`KeyError`): `__zy_eu` makes the result an error
            // union either way, and it goes to the handler or up.
            const wr: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null)
                try exceptions.raiseWrap(self)
            else
                .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
            // The method on its receiver as every dunder (`methodCallee`: the
            // specialization the monomorphizer chose, or the dispatcher of a
            // value of a class or its subclasses), the key as its parameter
            // takes it.
            const callee = try @import("../classes.zig").methodCallee(self, recv, "__delitem__", try self.targetOf(tgt));
            try self.writeIndent();
            try self.w("_ = {s}__zy_eu({s}(", .{ wr.prefix, callee.name });
            try self.emitReceiverPtr(recv, scope);
            try self.ws(", ");
            try self.emitCoerced(tgt.data.index.index, if (callee.params.len > 1) callee.params[1].ty else null, scope);
            try self.w(")){s};\n", .{wr.suffix});
            return;
        }
        if (recv_ty != null and recv_ty.?.kind == .dict) {
            const wrap = try exceptions.wrapFor(self, "KeyError");
            try self.writeIndent();
            if (wrap) |wr| try self.ws(wr.prefix);
            try self.ws("__zy_deopt_ptr(@constCast(&");
            try self.emitExpr(recv, scope);
            try self.ws(if (wrap != null) ")).deleteTry(" else ")).delete(");
            const hk = try coll.hashedOpen(self, self.typeOf(tgt.data.index.index));
            try self.emitExpr(tgt.data.index.index, scope);
            try coll.hashedClose(self, hk, "dict key");
            try self.ws(")");
            if (wrap) |wr| try self.ws(wr.suffix);
            try self.ws(";\n");
            return;
        }
        // `del xs[slice(a, b, c)]`: those items, as `del xs[a:b:c]`.
        if (recv_ty != null and recv_ty.?.kind == .list) if (self.typeOf(tgt.data.index.index)) |it| if (it.kind == .slice) {
            const n = self.tmp_counter;
            self.tmp_counter += 1;
            try self.writeIndent();
            try self.w("{{ const __ds{d} = ", .{n});
            try self.emitExpr(tgt.data.index.index, scope);
            try self.ws("; __zy_list_delslice(@constCast(&");
            try self.emitExpr(recv, scope);
            try self.w("), __ds{d}.start orelse std.math.maxInt(i64), __ds{d}.stop orelse std.math.minInt(i64), __ds{d}.step orelse 1); }}\n", .{ n, n, n });
            return;
        };
        // `del xs[i]`: quita el elemento (IndexError si no existe).
        if (recv_ty != null and recv_ty.?.kind == .list) {
            const wrap = try exceptions.wrapFor(self, "IndexError|OverflowError");
            try self.writeIndent();
            try self.ws("_ = ");
            if (wrap) |wr| try self.ws(wr.prefix);
            try self.ws("@constCast(&");
            try self.emitExpr(recv, scope);
            try self.ws(if (wrap != null) ").delAtTry(" else ").delAt(");
            // (A Python int that is no C index is the OverflowError there.)
            if (wrap != null) try self.emitExpr(tgt.data.index.index, scope) else try self.emitAsI64(tgt.data.index.index, scope);
            try self.ws(")");
            if (wrap) |wr| try self.ws(wr.suffix);
            try self.ws(";\n");
            return;
        }
        // `del ba[i]` on a bytearray: that byte goes.
        if (recv_ty != null and recv_ty.?.kind == .bytearray) if (self.typeOf(tgt.data.index.index)) |it| if (it.kind == .int or it.kind == .bool) {
            const wrap = try exceptions.wrapFor(self, "IndexError");
            try self.writeIndent();
            if (wrap) |wr| try self.ws(wr.prefix);
            try self.ws("@constCast(&");
            try self.emitExpr(recv, scope);
            try self.ws(if (wrap != null) ").delTry(" else ").del(");
            try self.emitAsI64(tgt.data.index.index, scope);
            try self.ws(")");
            if (wrap) |wr| try self.ws(wr.suffix);
            try self.ws(";\n");
            return;
        };
        // A dynamic value: list or dict, decided at run time.
        if (recv_ty != null and recv_ty.?.kind == .dynamic) {
            try self.writeIndent();
            try self.emitExpr(recv, scope);
            try self.ws(".delIndex(ZyAny.from(");
            try self.emitExpr(tgt.data.index.index, scope);
            try self.ws("));\n");
            return;
        }
        // An object of a class of the program with no `__delitem__` (an
        // abstract mixin): Python's TypeError when it runs.
        if (recv_ty != null and recv_ty.?.kind == .instance and !recv_ty.?.is_class_ref and self.m.classes.contains(recv_ty.?.class_name) and
            self.m.classMethod(recv_ty.?.class_name, "__delitem__") == null)
        {
            const wrap = (try exceptions.wrapFor(self, "TypeError")) orelse exceptions.RaiseWrap{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
            try self.writeIndent();
            try self.w("_ = {s}__zy_sys___zy_type_error_try(\"'{s}' object doesn't support item deletion\"){s};\n", .{ wrap.prefix, ast.displayName(recv_ty.?.class_name), wrap.suffix });
            return;
        }
        // A receiver of a type not settled here: decided on the emitted type.
        if (recv_ty == null or recv_ty.?.kind == .unknown or recv_ty.?.kind == .optional or recv_ty.?.kind == .instance) {
            try self.writeIndent();
            try self.ws("__zy_del_item(&(");
            try self.emitExpr(recv, scope);
            try self.ws("), ");
            try self.emitExpr(tgt.data.index.index, scope);
            try self.ws(");\n");
            return;
        }
        // A value whose type has no items to delete (a str, a tuple):
        // Python's TypeError when it runs.
        const wrap = (try exceptions.wrapFor(self, "TypeError")) orelse exceptions.RaiseWrap{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
        try self.writeIndent();
        try self.w("_ = {s}__zy_sys___zy_type_error_try(\"'{s}' object doesn't support item deletion\"){s};\n", .{ wrap.prefix, @import("../../mono/types_resolve/expr_operators.zig").pyTypeName(recv_ty.?), wrap.suffix });
        return;
    }
    // `del obj.prop` where `prop` is a @property with a `@prop.deleter`:
    // dispatch to the generated `Class_prop_deleter(&obj)`.
    if (tgt.kind == .member) {
        // `del f.x` on a function value: from its dict.
        if (try @import("../fattrs.zig").emitDel(self, tgt, scope)) return;
        const recv = tgt.data.member.target;
        const recv_ty = self.typeOf(recv);
        // `del C.attr` on a class of the program: tombstone/delete in `C`'s
        // namespace (raises AttributeError if `C` itself does not own `attr`).
        if (recv_ty != null and recv_ty.?.kind == .instance and recv_ty.?.is_class_ref and
            self.m.classes.contains(recv_ty.?.class_name))
        {
            const wrap: exceptions.RaiseWrap = if (exceptions.programCatches(self, "AttributeError") or self.cur_can_raise or self.cur_try_label != null)
                try exceptions.raiseWrap(self)
            else
                .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
            try self.writeIndent();
            try self.w("_ = {s}__zy_class_delattr_try(__zy_class_obj(", .{wrap.prefix});
            try self.emitExpr(recv, scope);
            try self.w("), \"{s}\"){s};\n", .{ tgt.data.member.name, wrap.suffix });
            return;
        }
        // `del obj.attr` when class `C`'s `attr` may have been mutated (e.g.
        // dynamically installed/deleted `property` or descriptor): check data
        // descriptor `__delete__` first, else delete from instance.
        if (recv_ty != null and recv_ty.?.kind == .instance and !recv_ty.?.is_class_ref and
            self.m.classes.contains(recv_ty.?.class_name) and
            !(self.cur_method_name != null and std.mem.eql(u8, self.cur_method_name.?, "__delattr__")) and
            !self.classDefinesDunder(recv_ty.?.class_name, "__delattr__") and
            self.m.isDataDescrMutated(recv_ty.?.class_name, tgt.data.member.name))
        {
            const raises = self.cur_can_raise or self.cur_try_label != null;
            const wr: exceptions.RaiseWrap = if (raises) try exceptions.raiseWrap(self) else .{};
            try self.writeIndent();
            try self.w("{s}__zy_obj_delattr_dyn{s}(", .{ wr.prefix, if (raises) "_try" else "" });
            try self.emitObjTarget(recv, tgt.data.member.name, node.line, scope);
            try self.w(", \"{s}\"){s};\n", .{ tgt.data.member.name, wr.suffix });
            return;
        }
        // A class with its own `__delattr__` (a frozen dataclass's) gets
        // every `del obj.x`, as in Python: it decides.
        if (recv_ty != null and recv_ty.?.kind == .instance and !recv_ty.?.is_class_ref and
            !(self.cur_method_name != null and std.mem.eql(u8, self.cur_method_name.?, "__delattr__")) and
            self.classDefinesDunder(recv_ty.?.class_name, "__delattr__"))
        {
            const mangled = try std.fmt.allocPrint(self.arena, "{s}___delattr__", .{recv_ty.?.class_name});
            const wrap: exceptions.RaiseWrap = if (exceptions.methodRaises(self, mangled)) (if (self.cur_can_raise or self.cur_try_label != null) try exceptions.raiseWrap(self) else .{ .prefix = "(", .suffix = " catch __zy_unhandled())" }) else .{};
            try self.writeIndent();
            try self.w("_ = {s}{s}(", .{ wrap.prefix, mangled });
            try self.emitReceiverPtr(recv, scope);
            try self.w(", \"{s}\"){s};\n", .{ tgt.data.member.name, wrap.suffix });
            return;
        }
        if (recv_ty != null and recv_ty.?.kind == .instance and
            self.m.hasDeleter(recv_ty.?.class_name, tgt.data.member.name))
        {
            // A deleter that can raise: the raise path, as any call.
            const dname = try std.fmt.allocPrint(self.arena, "{s}_{s}_deleter", .{ recv_ty.?.class_name, tgt.data.member.name });
            const wrap: exceptions.RaiseWrap = if (exceptions.methodRaises(self, dname)) try exceptions.raiseWrap(self) else .{};
            try self.writeIndent();
            try self.w("{s}{s}(", .{ wrap.prefix, dname });
            try self.emitReceiverPtr(recv, scope);
            try self.w("){s};\n", .{wrap.suffix});
            return;
        }
        // A property with no deleter: AttributeError, as in Python.
        if (recv_ty != null and recv_ty.?.kind == .instance and !recv_ty.?.is_class_ref and
            self.m.isProperty(recv_ty.?.class_name, tgt.data.member.name))
        {
            const msg = try std.fmt.allocPrint(self.arena, "property '{s}' of '{s}' object has no deleter", .{ tgt.data.member.name, ast.displayName(recv_ty.?.class_name) });
            const wrap = try exceptions.wrapFor(self, "AttributeError");
            try self.writeIndent();
            if (wrap) |wr| {
                try self.w("{s}@as(__zy_RErr!void, __zy_raise(__ZY_ATTRIBUTE_ERROR, \"{s}\")){s};\n", .{ wr.prefix, msg, wr.suffix });
            } else try self.w("{{ __zy_raise(__ZY_ATTRIBUTE_ERROR, \"{s}\") catch {{}}; __zy_unhandled(); }}\n", .{msg});
            return;
        }
        // `del obj.nuevo`: un atributo propio del objeto.
        // (An AttributeError goes up where the program catches one, as the
        // analysis of what raises says; elsewhere it ends the program.)
        const del_wrap: exceptions.RaiseWrap = if (exceptions.programCatches(self, "AttributeError")) try exceptions.raiseWrap(self) else .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
        if (self.isXattr(recv, tgt.data.member.name)) {
            const wrap = del_wrap;
            try self.writeIndent();
            try self.w("_ = {s}__zy_xattr_del(", .{wrap.prefix});
            try self.emitObjTarget(recv, tgt.data.member.name, node.line, scope);
            try self.w(", \"{s}\"){s};\n", .{ tgt.data.member.name, wrap.suffix });
        } else if (recv_ty != null and recv_ty.?.kind == .instance and !recv_ty.?.is_class_ref and
            self.m.fieldType(recv_ty.?.class_name, tgt.data.member.name) != null)
        {
            // A declared field: recorded as gone (`hasattr`, `vars`).
            const wrap = del_wrap;
            try self.writeIndent();
            try self.w("_ = {s}__zy_field_del(", .{wrap.prefix});
            try self.emitExpr(recv, scope);
            try self.w(", \"{s}\"){s};\n", .{ tgt.data.member.name, wrap.suffix });
        } else if (recv_ty != null and recv_ty.?.kind == .instance and !recv_ty.?.is_class_ref and self.m.classes.contains(recv_ty.?.class_name) and
            !self.m.isProperty(recv_ty.?.class_name, tgt.data.member.name) and
            (self.classVarOwner(recv, tgt.data.member.name) != null or self.m.classMethod(recv_ty.?.class_name, tgt.data.member.name) != null))
        {
            // An attribute of its class (a variable, a method): the object's
            // own value of that name if it holds one (`setattr`), else
            // Python's AttributeError; the class's is not the object's.
            const wrap = del_wrap;
            try self.writeIndent();
            try self.w("_ = {s}__zy_xattr_del(", .{wrap.prefix});
            try self.emitObjTarget(recv, tgt.data.member.name, node.line, scope);
            try self.w(", \"{s}\"){s};\n", .{ tgt.data.member.name, wrap.suffix });
        }
        return;
    }
    if (tgt.kind == .identifier) {
        // `del g` de un generador sin terminar: CPython lo cierra al
        // recogerlo, y sus `finally` corren en ese momento.
        if (self.typeOf(tgt)) |gt| if (gt.kind == .generator) {
            try self.writeIndent();
            try self.ws("{ const __dg = @constCast(&");
            try self.emitExpr(tgt, scope);
            try self.ws("); if (comptime @hasDecl(@TypeOf(__dg.*), \"close\")) __dg.close(); }\n");
            return;
        };
        // `del re` de un módulo importado (o de un nombre que no es una
        // variable del programa, como una función: `del _helper`): no hay
        // nada que soltar.
        if (scope.lookup(tgt.data.identifier.name) == null and (self.typeOf(tgt) == null or self.m.funcs.contains(tgt.data.identifier.name))) return;
        try self.writeIndent();
        // `&`: válido aunque la variable ya se haya usado (un `_ = x`
        // sobre una usada es un error de Zig).
        try self.w("_ = &{s}; // del\n", .{try self.sanitizeIdent(tgt.data.identifier.name)});
    }
}

/// The names `del obj.name` deletes anywhere in the program.
pub fn collectDeletedAttrs(program: *Node, out: *std.StringHashMap(void)) void {
    const V = struct {
        fn go(o: *std.StringHashMap(void), n: *Node) void {
            if (n.kind == .del_stmt and n.data.del_stmt.target.kind == .member)
                o.put(n.data.del_stmt.target.data.member.name, {}) catch {};
            // `delattr(o, "name")`, or `"*"` for a name known only when it runs.
            if (n.kind == .call and n.data.call.callee.kind == .identifier and
                std.mem.eql(u8, n.data.call.callee.data.identifier.name, "delattr") and n.data.call.args.len == 2)
            {
                const a1 = n.data.call.args[1];
                o.put(if (a1.kind == .string_literal) a1.data.string_literal.value else "*", {}) catch {};
            }
            ast.forEachChild(n, o, go);
        }
    };
    for (program.data.program.body) |st| V.go(out, st);
}

/// The fields of the classes `object.__new__(C)` builds: such an object has
/// none of them until something stores it, as if `del` removed them.
pub fn collectRawNewFields(self: *Codegen, program: *Node, out: *std.StringHashMap(void)) void {
    const V = struct {
        cg: *Codegen,
        out: *std.StringHashMap(void),
        fn go(v: *const @This(), n: *Node) void {
            if (n.kind == .call and n.data.call.callee.kind == .identifier and
                std.mem.eql(u8, n.data.call.callee.data.identifier.name, "__zy_rawnew"))
            {
                if (v.cg.typeOf(n)) |t| {
                    if (t.kind == .instance and !t.is_class_ref) v.fields(t.class_name);
                    // A class held as a value: any class built from one.
                    if (t.kind == .dynamic) for (v.cg.m.instances.items) |inst| if (std.mem.startsWith(u8, inst.base_name, "__zy_ctor_"))
                        v.fields(inst.base_name["__zy_ctor_".len..]);
                }
            }
            ast.forEachChild(n, v, go);
        }
        fn fields(v: *const @This(), cn: []const u8) void {
            const fm = v.cg.m.class_fields.get(cn) orelse return;
            var fit = fm.keyIterator();
            while (fit.next()) |f| v.out.put(f.*, {}) catch {};
        }
    };
    const v = V{ .cg = self, .out = out };
    for (self.m.instances.items) |inst| for (inst.body) |st| V.go(&v, st);
    for (self.m.methods.items) |mi| for (mi.body) |st| V.go(&v, st);
    for (program.data.program.body) |st| V.go(&v, st);
}

/// Whether some `del obj.name` in the program deletes `name`.
pub fn attrDeleted(self: *Codegen, name: []const u8) bool {
    const set = self.deleted_attrs orelse return false;
    return set.contains(name) or set.contains("*");
}

/// The place an unpacking stores `name`: the variable, or, for a
/// `nonlocal` of the closure being emitted, the outer variable through its
/// captured pointer (as a plain assignment stores it).
fn unpackLhs(self: *Codegen, name: []const u8) CodegenError![]const u8 {
    if (self.captureIsPtr(name)) return std.fmt.allocPrint(self.arena, "{s}.{s}.*", .{ self.capture_recv, try self.sanitizeIdent(name) });
    if (self.addr_taken.contains(name) and !self.isCaptured(name)) return std.fmt.allocPrint(self.arena, "{s}.*", .{try self.sanitizeIdent(name)});
    return self.sanitizeIdent(name);
}
