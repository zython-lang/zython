//! Augmented assignment: `x += v` and the other in-place operators.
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

/// `.aug_assign` in `emitStmtImpl`.
pub fn emitAugAssignStmt(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const a = node.data.aug_assign;
    // `o.a op= v` when `C.a` may have a dynamically installed data descriptor
    // (`property`, `__set__`): read through `__zy_obj_class_getattr`, combine
    // with Python in-place semantics, and store through `__zy_obj_setattr_dyn`
    // (which invokes `__set__` if present, else writes the struct field/xattr).
    if (a.target_node) |tn| if (tn.kind == .member) if (self.typeOf(tn.data.member.target)) |rty0| {
        const rty = if (rty0.kind == .optional and rty0.elem != null) rty0.elem.? else rty0;
        const in_sa = self.cur_method_name != null and std.mem.eql(u8, self.cur_method_name.?, "__setattr__");
        if (rty.kind == .instance and !rty.is_class_ref and self.m.classes.contains(rty.class_name) and
            !in_sa and !self.classDefinesDunder(rty.class_name, "__setattr__") and
            self.m.isDataDescrMutated(rty.class_name, tn.data.member.name))
        {
            if (augOpChar(a.op)) |oc| {
                const name = tn.data.member.name;
                const n = self.tmp_counter;
                self.tmp_counter += 1;
                const raising = self.cur_can_raise or self.cur_try_label != null;
                try self.writeIndent();
                try self.w("{{ const __md{d} = ", .{n});
                try self.emitObjTarget(tn.data.member.target, name, node.line, scope);
                if (raising) {
                    const rw = try exceptions.raiseWrap(self);
                    try self.w("; const __mv{d} = {s}ZyAny.iarithTry(ZyAny.from({s}__zy_obj_class_getattr_try(__md{d}, \"{s}\"){s}), ZyAny.from(", .{ n, rw.prefix, rw.prefix, n, name, rw.suffix });
                    try self.emitExpr(a.value, scope);
                    try self.w("), '{c}'){s}; {s}__zy_obj_setattr_dyn_try(__md{d}, \"{s}\", __mv{d}){s}; }}\n", .{ oc, rw.suffix, rw.prefix, n, name, n, rw.suffix });
                } else {
                    try self.w("; const __mv{d} = ZyAny.iarith(ZyAny.from(__zy_obj_class_getattr(__md{d}, \"{s}\")), ZyAny.from(", .{ n, n, name });
                    try self.emitExpr(a.value, scope);
                    try self.w("), '{c}'); __zy_obj_setattr_dyn(__md{d}, \"{s}\", __mv{d}); }}\n", .{ oc, n, name, n });
                }
                return;
            }
        }
    };
    // `C.a op= v` when `C.a` is read/stored dynamically via the class
    // namespace (`__zy_class_getattr` / `__zy_class_setattr`).
    if (a.target_node) |tn| if (tn.kind == .member) if (self.typeOf(tn.data.member.target)) |tt| if (tt.kind == .instance and tt.is_class_ref and
        self.m.classes.contains(tt.class_name) and
        (self.classAttrAtRuntime(tn.data.member.target, tn.data.member.name) or
            self.m.isClassAttrMutated(tt.class_name, tn.data.member.name) or
            self.m.classMethod(tt.class_name, tn.data.member.name) != null or
            (!(if (self.m.class_vars.get(tt.class_name)) |cvm| cvm.contains(tn.data.member.name) else false) and
                self.classNsName(tt.class_name, tn.data.member.name))))
    {
        if (augOpChar(a.op)) |oc| {
            const name = tn.data.member.name;
            const n = self.tmp_counter;
            self.tmp_counter += 1;
            const raising = self.cur_can_raise or self.cur_try_label != null;
            try self.writeIndent();
            try self.w("{{ const __co{d} = __zy_class_obj(", .{n});
            try self.emitExpr(tn.data.member.target, scope);
            if (raising) {
                const rw = try exceptions.raiseWrap(self);
                try self.w("); const __cv{d} = {s}ZyAny.iarithTry(ZyAny.from({s}__zy_class_getattr_try(__co{d}, \"{s}\"){s}), ZyAny.from(", .{ n, rw.prefix, rw.prefix, n, name, rw.suffix });
                try self.emitExpr(a.value, scope);
                try self.w("), '{c}'){s}; _ = __zy_class_setattr(__co{d}, \"{s}\", __cv{d}); }}\n", .{ oc, rw.suffix, n, name, n });
            } else {
                try self.w("); const __cv{d} = ZyAny.iarith(ZyAny.from(__zy_class_getattr(__co{d}, \"{s}\")), ZyAny.from(", .{ n, n, name });
                try self.emitExpr(a.value, scope);
                try self.w("), '{c}'); _ = __zy_class_setattr(__co{d}, \"{s}\", __cv{d}); }}\n", .{ oc, n, name, n });
            }
            return;
        }
    };
    // `o.a op= v` with `a` an attribute of the object's own (`__ZyXattr`,
    // one its class does not declare: `cls._inst.hits += 1`): `o` taken
    // once, its `a` read, the in-place operator, and `a` set, as Python.
    if (a.target_node) |tn| if (tn.kind == .member and self.isXattr(tn.data.member.target, tn.data.member.name) and
        !self.classDefinesDunder(self.objClassName(tn.data.member.target), "__setattr__") and
        !self.classDefinesDunder(self.objClassName(tn.data.member.target), "__getattr__"))
    {
        const op: ?u8 = switch (a.op) {
            .add => '+',
            .sub => '-',
            .mul => '*',
            .div => '/',
            .floordiv => 'f',
            .mod => 'm',
            .pow => 'p',
            .bit_and => '&',
            .bit_or => '|',
            .bit_xor => '^',
            .bit_lshift => '<',
            .bit_rshift => '>',
            .matmul => '@',
            else => null,
        };
        if (op) |oc| {
            const name = tn.data.member.name;
            const n = self.tmp_counter;
            self.tmp_counter += 1;
            const raising = self.cur_can_raise or self.cur_try_label != null;
            try self.writeIndent();
            try self.w("{{ const __xo{d} = ", .{n});
            try self.emitObjTarget(tn.data.member.target, name, node.line, scope);
            try self.w("; __zy_xattr_set(__xo{d}, \"{s}\", ", .{ n, name });
            if (raising) {
                const rw = try exceptions.raiseWrap(self);
                try self.w("{s}ZyAny.iarithTry(ZyAny.from({s}__zy_xattr_get_try(__xo{d}, \"{s}\"){s}), ZyAny.from(", .{ rw.prefix, rw.prefix, n, name, rw.suffix });
                try self.emitExpr(a.value, scope);
                try self.w("), '{c}'){s}", .{ oc, rw.suffix });
            } else {
                try self.w("ZyAny.iarith(ZyAny.from(__zy_xattr_get(__xo{d}, \"{s}\")), ZyAny.from(", .{ n, name });
                try self.emitExpr(a.value, scope);
                try self.w("), '{c}')", .{oc});
            }
            try self.ws("); }\n");
            return;
        }
    };
    // `o.a op= v` with `o` of no fixed type (`type(self).count += 1`): `o`
    // taken once, its `a` read by name, the in-place operator, and `a` set by
    // name (`__setattr__`, a class's namespace), as Python.
    if (a.target_node) |tn| if (tn.kind == .member) if (self.typeOf(tn.data.member.target)) |ot| if (ot.kind == .dynamic) {
        if (augOpChar(a.op)) |oc| {
            const name = tn.data.member.name;
            const n = self.tmp_counter;
            self.tmp_counter += 1;
            const rw = (try exceptions.wrapForAny(self)) orelse exceptions.RaiseWrap{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
            try self.writeIndent();
            try self.w("{{ const __do{d}: ZyAny = ZyAny.from(", .{n});
            try self.emitExpr(tn.data.member.target, scope);
            try self.w("); _ = {s}__zy_setattr_try(__do{d}, \"{s}\", {s}ZyAny.iarithTry({s}__zy_getattr_try(__do{d}, \"{s}\"){s}, ZyAny.from(", .{ rw.prefix, n, name, rw.prefix, rw.prefix, n, name, rw.suffix });
            try self.emitExpr(a.value, scope);
            try self.w("), '{c}'){s}){s}; }}\n", .{ oc, rw.suffix, rw.suffix });
            return;
        }
    };
    // `y[k] op= v` on a container that may be None: on the container inside
    // (read and stored through the same one).
    if (a.target_node) |tn| if (tn.kind == .index or tn.kind == .slice) {
        const recv = if (tn.kind == .index) tn.data.index.target else tn.data.slice.target;
        if (try openOptionalWrite(self, recv, scope, node.line, "is not subscriptable")) |ow_| {
            var ow = ow_;
            const t2 = try self.arena.create(Node);
            t2.* = tn.*;
            if (tn.kind == .index) t2.data.index.target = ow.recv else t2.data.slice.target = ow.recv;
            var n2 = node.*;
            n2.data.aug_assign.target_node = t2;
            try emitAugAssignStmt(self, &n2, &ow.scope);
            try closeOptionalWrite(self, ow);
            return;
        }
    };
    // Builtin values the operator does not take (`n **= "x"`): Python's
    // TypeError when it runs.
    {
        const lt: ?*Type = if (a.target_node) |tn| self.typeOf(tn) else scope.lookup(a.target);
        const rt = self.typeOf(a.value);
        const mo = @import("../../mono/types_resolve/expr_operators.zig");
        if (lt != null and rt != null and mo.unsupportedInplace(a.op, lt.?, rt.?)) {
            const loose = mo.notIterable(a.op, lt.?, rt.?);
            const wrap = (try exceptions.wrapFor(self, "TypeError")) orelse exceptions.RaiseWrap{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
            try self.writeIndent();
            if (loose) {
                try self.w("_ = {s}__zy_sys___zy_type_error_try(\"'{s}' object is not iterable\"){s};\n", .{ wrap.prefix, mo.pyTypeName(rt.?), wrap.suffix });
                return;
            }
            try self.w("_ = {s}__zy_sys___zy_type_error_try(\"unsupported operand type(s) for {s}=: '{s}' and '{s}'\"){s};\n", .{ wrap.prefix, mo.binOpSymbol(a.op), mo.pyTypeName(lt.?), mo.pyTypeName(rt.?), wrap.suffix });
            return;
        }
    }
    // A reduction of a `@simd` loop (desugar `markSimd`): through
    // `__zy_radd`, whose sum the optimizer may regroup into SIMD lanes.
    // (The variable's type: the scope's, or the statement's when the scope
    // holds a name declared in several places as not yet known.)
    if (a.reassoc and a.target_node == null and !self.captureIsPtr(a.target)) if (reduceType(self, node, a.target, scope)) |vt| {
        const nm = try self.sanitizeIdent(a.target);
        try self.writeIndent();
        try self.w("{s} = {s}({s}, ", .{ nm, if (a.op == .mul) "__zy_rmul" else "__zy_radd", nm });
        if (a.op == .sub) try self.ws("-(");
        try self.emitCoerced(a.value, vt, scope);
        if (a.op == .sub) try self.ws(")");
        try self.ws(");\n");
        return;
    };
    // `s += x` on a text variable that grows in place (strbuild.zig).
    if (a.target_node == null and a.op == .add and @import("../strbuild.zig").grows(self, a.target)) {
        const nm = try self.sanitizeIdent(a.target);
        try self.writeIndent();
        try self.w("__zy_str_iadd(&{s}, &__zcap_{s}, ", .{ nm, a.target });
        try self.emitExpr(a.value, scope);
        try self.ws(");\n");
        return;
    }
    // `c += 1` con `c` nonlocal y de un tipo inmutable: es `c = c + 1`,
    // y la asignación ya sabe escribir a través del puntero capturado.
    // (Una lista no: su `+=` modifica en el sitio.)
    if (a.target_node == null and self.captureIsPtr(a.target)) {
        const vt = scope.lookup(a.target);
        const tk = if (vt) |t| t.kind else .unknown;
        // El nodo sintético lleva el tipo de la variable (`type_id` es
        // su posición en el almacén, más uno).
        var tid: usize = 0;
        if (vt) |t| for (self.store.types.items, 1..) |x, k| if (x == t) {
            tid = k;
            break;
        };
        if (tid != 0 and (tk == .int or tk == .float or tk == .bool or tk == .string or tk == .bytes or tk == .tuple)) {
            const id = try self.arena.create(Node);
            id.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .type_id = tid, .data = .{ .identifier = .{ .name = a.target } } };
            const val = try self.arena.create(Node);
            val.* = .{ .kind = .binary_op, .line = node.line, .col = node.col, .type_id = tid, .data = .{ .binary_op = .{ .op = a.op, .left = id, .right = a.value } } };
            var asg: Node = .{ .kind = .assign, .line = node.line, .col = node.col, .type_id = node.type_id, .data = .{ .assign = .{ .target = a.target, .value = val } } };
            return emitStmtImpl(self, &asg, scope);
        }
    }
    // `obj.x op= v` on an attribute that is not a field of the object's
    // struct (`obj` dynamic, or an attribute set by name): as in Python, the
    // attribute is read, combined and set again (`obj.x = obj.x op v`, and the
    // assignment sets it by name).
    // (Also on an object whose class has its own `__setattr__`: the store
    // goes through it, as `obj.x = ...` does.)
    if (a.target_node) |tn| if (tn.kind == .member and tn.data.member.target.kind == .identifier) if (self.typeOf(tn.data.member.target)) |rt| if (rt.kind == .dynamic or
        (rt.kind == .instance and !rt.is_class_ref and self.m.classes.contains(rt.class_name) and (self.m.fieldType(rt.class_name, tn.data.member.name) == null or
            (self.classDefinesDunder(rt.class_name, "__setattr__") and !(self.cur_method_name != null and std.mem.eql(u8, self.cur_method_name.?, "__setattr__"))))))
    {
        const val = try self.arena.create(Node);
        val.* = .{ .kind = .binary_op, .line = node.line, .col = node.col, .type_id = tn.type_id, .data = .{ .binary_op = .{ .op = a.op, .left = tn, .right = a.value, .inplace = true } } };
        var asg = Node{ .kind = .assign, .line = node.line, .col = node.col, .type_id = node.type_id, .data = .{ .assign = .{ .target = "", .value = val, .target_node = tn } } };
        return emitStmt(self, &asg, scope);
    };
    // `a op= v` sobre un ndarray (o una vista suya): en el sitio.
    if (self.uses_arrays) {
        var tgt: Node = undefined;
        if (a.target_node) |tn| {
            tgt = tn.*;
        } else {
            tgt = .{ .kind = .identifier, .line = node.line, .col = node.col, .type_id = node.type_id, .data = .{ .identifier = .{ .name = a.target } } };
        }
        // An array that may be None (`v = None`, then `v = va`, then
        // `v += va`, also with `va` one): in place on the array inside
        // (None: Python's error).
        const tgt_opt = a.target_node == null and (if (scope.lookup(a.target)) |vt| optNd(vt) != null else false);
        const val_opt = if (self.typeOf(a.value)) |vt| optNd(vt) != null else false;
        if (tgt_opt or val_opt) {
            const tgt_t: ?*Type = if (a.target_node == null) scope.lookup(a.target) else self.typeOf(&tgt);
            const tgt_ok = if (tgt_t) |t| (arrmod.ndOf(t) != null or optNd(t) != null) else false;
            if (tgt_ok) {
                var t_node = tgt;
                if (tgt_opt) t_node = (try unwrapNode(self, &tgt, optNd(scope.lookup(a.target).?).?)).*;
                const v_node = if (val_opt) try unwrapNode(self, a.value, optNd(self.typeOf(a.value).?).?) else a.value;
                try self.writeIndent();
                _ = try codegen.arrgen.emitInPlace(self, &t_node, a.op, v_node, scope);
                return;
            }
        }
        if (self.typeOf(&tgt)) |tt| if (arrmod.ndOf(tt) != null) {
            try self.writeIndent();
            _ = try codegen.arrgen.emitInPlace(self, &tgt, a.op, a.value, scope);
            // Se muta sin reatarse: sin esto Zig se queja de un `var`
            // que nunca cambia.
            if (a.target_node == null) {
                try self.writeIndent();
                try self.w("_ = &{s};\n", .{try self.sanitizeIdent(a.target)});
            }
            return;
        };
        // `a[i, j] op= v`: `a[i, j] = a[i, j] op v`.
        if (a.target_node) |tn| if (tn.kind == .index) if (self.typeOf(tn.data.index.target)) |at| if (arrmod.ndOf(at) != null) {
            const val = try self.arena.create(Node);
            val.* = .{ .kind = .binary_op, .line = node.line, .col = node.col, .type_id = tn.type_id, .data = .{ .binary_op = .{
                .op = a.op,
                .left = tn,
                .right = a.value,
            } } };
            var asg = Node{ .kind = .assign, .line = node.line, .type_id = node.type_id, .data = .{ .assign = .{
                .target = "",
                .value = val,
                .target_node = tn,
            } } };
            return emitStmt(self, &asg, scope);
        };
    }
    // `xs[i] op= v` / `m[i][j] op= v` on a list or dict, `xs[a:b] op= v`
    // on a list or bytearray: lower to the index- or slice-assignment path
    // (`.set`/`.put`) as `t[k] = t[k] op v`. Evaluating the side-effect-free
    // target and index twice is unobservable.
    if (a.target_node) |tn| if ((tn.kind == .index or tn.kind == .slice) and pureExpr(tn)) {
        const tt = self.typeOf(if (tn.kind == .index) tn.data.index.target else tn.data.slice.target);
        const tuple = tt != null and (tt.?.kind == .tuple or (tt.?.kind == .list and tt.?.var_tuple));
        if (tt != null and !tuple and (if (tn.kind == .index) tt.?.kind == .list or tt.?.kind == .dict else tt.?.kind == .list or tt.?.kind == .bytearray)) {
            const lhs_read = try self.arena.create(Node);
            lhs_read.* = tn.*;
            lhs_read.type_id = node.type_id;
            const val = try self.arena.create(Node);
            val.* = .{ .kind = .binary_op, .type_id = node.type_id, .data = .{ .binary_op = .{
                .op = a.op,
                .left = lhs_read,
                .right = a.value,
                .inplace = true,
            } } };
            var asg = Node{ .kind = .assign, .line = node.line, .type_id = node.type_id, .data = .{ .assign = .{
                .target = "",
                .value = val,
                .target_node = tn,
            } } };
            return emitStmt(self, &asg, scope);
        }
    };
    // Desugar `x op= v` into `x = x op v` by synthesizing a binary node.
    var lhs: Node = undefined;
    if (a.target_node) |tn| {
        lhs = tn.*;
    } else {
        lhs = .{ .kind = .identifier, .data = .{ .identifier = .{ .name = a.target } } };
    }
    lhs.type_id = node.type_id;
    // A name declared `float32` (`acc: f32`) is read as one: the operation
    // then widens it where the other operand is a Python float.
    if (a.target_node == null) if (scope.lookup(a.target)) |vt| if (vt.kind == .float and vt.float.bits == 32) {
        for (self.store.types.items, 0..) |t, i| if (t == vt) {
            lhs.type_id = i + 1;
            break;
        };
    };
    // (Of the type the monomorphizer gave the operation: the statement's.)
    var bin = Node{ .kind = .binary_op, .type_id = node.type_id, .data = .{ .binary_op = .{
        .op = a.op,
        .left = &lhs,
        .right = a.value,
        .inplace = true,
    } } };
    // The operator method the monomorphizer chose for it.
    bin.target = node.target;

    // Instance augmented assignment (`obj op= v`). Prefer the in-place
    // dunder (e.g. __iadd__) when defined; otherwise Python falls back
    // to `obj = obj op v`, which routes through the binary dunder
    // (__add__) via emitBinary. The in-place form mutates and rebinds.
    const tgt_ty = self.typeOf(&lhs);
    if (tgt_ty != null and tgt_ty.?.kind == .instance) {
        const idunder: ?[]const u8 = switch (a.op) {
            .add => "__iadd__",
            .sub => "__isub__",
            .mul => "__imul__",
            .div => "__itruediv__",
            .floordiv => "__ifloordiv__",
            .mod => "__imod__",
            .pow => "__ipow__",
            .bit_and => "__iand__",
            .bit_or => "__ior__",
            .bit_xor => "__ixor__",
            .bit_lshift => "__ilshift__",
            .bit_rshift => "__irshift__",
            .matmul => "__imatmul__",
            else => null,
        };
        try self.writeIndent();
        if (a.target_node) |tn| {
            self.store_target = tn.kind == .member;
            try self.emitExpr(tn, scope);
            self.store_target = false;
            try self.ws(" = ");
        } else {
            try self.w("{s} = ", .{try self.sanitizeIdent(a.target)});
        }
        if (idunder != null and self.m.classMethod(tgt_ty.?.class_name, idunder.?) != null) {
            // What the method raises goes on (or ends the program).
            const sraise = self.cur_can_raise or self.cur_try_label != null;
            const swr: @import("../exceptions.zig").RaiseWrap = if (sraise) try @import("../exceptions.zig").raiseWrap(self) else .{};
            try self.ws(swr.prefix);
            try self.ws(if (sraise) "__zy_eu(" else "__zy_noerr(");
            // (The specialization the monomorphizer chose for this
            // statement, `Node.target`, for the type of what it adds.)
            if (node.target) |mangled| try self.w("{s}(", .{mangled}) else try self.w("{s}_{s}(", .{ tgt_ty.?.class_name, idunder.? });
            try self.emitExpr(&lhs, scope);
            try self.ws(", ");
            try self.emitExpr(a.value, scope);
            try self.ws("))");
            try self.ws(swr.suffix);
        } else {
            // What the operator method gives (a dynamic value for an
            // operand of any type), as the target holds it.
            try self.ws("__zy_conv_as(@TypeOf(");
            try self.emitExpr(&lhs, scope);
            try self.ws("), ");
            try self.emitBinary(&bin, scope);
            try self.ws(")");
        }
        try self.ws(";\n");
        return;
    }

    // Promoted native-i128 accumulator: do register arithmetic with a
    // built-in overflow guard. i128 spans ~1.7e38, so realistic
    // integer reductions never trip it; if they ever do we fail loudly
    // instead of silently wrapping, preserving correctness. This is
    // the path that brings reduction loops (e.g. `total += i * i`)
    // down from big-int speed to native register speed.
    // Inside a native range loop whose guard bounds this accumulator's
    // total change (see `uncheckedAccs`), it lives in the i128 register
    // `<name>__r` and the update provably cannot overflow.
    if (a.target_node == null) if (self.unchecked_accs) |ua| if (ua.contains(a.target)) {
        try self.writeIndent();
        // `@intCast` narrows to an i64 register when the proven bound
        // allows it (see uncheckedAccs).
        try self.w("{s}__r {s}= @intCast(", .{ try self.sanitizeIdent(a.target), if (a.op == .add) "+" else "-" });
        try self.emitAsI128(a.value, scope);
        try self.ws(");\n");
        return;
    };
    if (a.target_node == null and self.isI128Acc(a.target)) {
        const opc: u8 = switch (a.op) {
            .add => '+',
            .sub => '-',
            .mul => '*',
            else => 0,
        };
        if (opc != 0) {
            const ovf = switch (a.op) {
                .add => "@addWithOverflow",
                .sub => "@subWithOverflow",
                .mul => "@mulWithOverflow",
                else => unreachable,
            };
            try self.writeIndent();
            try self.w("{{ const __ovf = {s}({s}, ", .{ ovf, try self.sanitizeIdent(a.target) });
            try self.emitAsI128(a.value, scope);
            try self.ws("); if (__ovf[1] != 0) @panic(\"OverflowError: integer exceeds i128 accumulator range\"); ");
            try self.w("{s} = __ovf[0]; }}\n", .{try self.sanitizeIdent(a.target)});
            return;
        }
    }
    if (a.target_node == null and self.isU64Var(a.target)) {
        const nm = try self.sanitizeIdent(a.target);
        try self.writeIndent();
        if (a.op == .bit_rshift) {
            try self.w("{s} = __zy_u64_shr({s}, ", .{ nm, nm });
            try @import("../fastu64.zig").emitAsU64(self, a.value, scope);
            try self.ws(");\n");
        } else {
            const sym: []const u8 = switch (a.op) {
                .bit_xor => "^=",
                .bit_and => "&=",
                .bit_or => "|=",
                else => unreachable,
            };
            try self.w("{s} {s} ", .{ nm, sym });
            try @import("../fastu64.zig").emitAsU64(self, a.value, scope);
            try self.ws(";\n");
        }
        return;
    }

    // Boxed integer accumulators (`x += v` / `x -= v` on a plain
    // boxed-int variable) are the hot accumulator pattern. Lowering
    // them to `x = ZyInt.add(x, v)` allocates a fresh big integer and
    // frees the old one every iteration; once `x` exceeds i63 that is
    // O(N) big-int clones for an N-iteration loop (the loop_sum
    // bottleneck, ~5x slower and a former RAM leak). Instead emit an
    // in-place mutator `ZyInt.iadd(&x, v)` that grows `x`'s own buffer
    // and collapses back to a small int when the result fits, doing
    // O(1) allocations total. Other ops (*=, //=, etc.) keep the safe
    // capture-compute-free form so no big-int value is leaked.
    // A variable declared dynamic (`pos = pos0` with `pos0` of any type)
    // is not a boxed int even when this statement's own type says int.
    const decl_dyn = a.target_node == null and (if (scope.lookup(a.target)) |vt| vt.kind == .dynamic else false);
    // Nor is one declared with a machine type (`k: i64 = j`): it keeps it.
    const decl_machine = a.target_node == null and (if (scope.lookup(a.target)) |vt| (vt.kind == .int and !vt.int.boxed) or (vt.kind == .float and vt.float.bits == 32) else false);
    // (Only on an int the variable owns, `freshness.ownsBigInt`: another
    // name may hold the same one, which must not change.)
    // (And only on a variable known to hold a Python int: one this scope
    // does not know is converted to what it was declared, below.)
    const decl_boxed = a.target_node == null and (if (scope.lookup(a.target)) |vt| Codegen.typeIsBoxedInt(vt) else false);
    const is_boxed_acc = decl_boxed and !decl_dyn and !decl_machine and Codegen.typeIsBoxedInt(self.typeOf(node)) and
        @import("freshness.zig").ownsBigInt(self, a.target);
    if (is_boxed_acc and (a.op == .add or a.op == .sub)) {
        const method = if (a.op == .add) "iadd" else "isub";
        try self.writeIndent();
        try self.w("ZyInt.{s}(&{s}, ", .{ method, try self.sanitizeIdent(a.target) });
        try self.emitAsZyInt(a.value, scope);
        try self.ws(");\n");
        return;
    }
    // `x ^= v`, `x &= v`, `x <<= v`... on an int the variable owns: the
    // value first (it may read `x`), then written into `x`'s own storage
    // (`ZyInt.into`), nothing reserved.
    const into_method: ?[]const u8 = switch (a.op) {
        .bit_and => "bit_and",
        .bit_or => "bit_or",
        .bit_xor => "bit_xor",
        .bit_lshift => "bit_lshift",
        .bit_rshift => "bit_rshift",
        else => null,
    };
    if (is_boxed_acc and into_method != null) if (scope.lookup(a.target)) |vt| if (vt.kind == .int and vt.int.boxed) {
        const nm = try self.sanitizeIdent(a.target);
        const n = self.tmp_counter;
        self.tmp_counter += 1;
        const is_sh = a.op == .bit_lshift or a.op == .bit_rshift;
        const sh_wrap: ?exceptions.RaiseWrap = if (is_sh) try exceptions.wrapFor(self, "ValueError|OverflowError") else null;
        try self.writeIndent();
        try self.w("{{ const __zv{d}: ZyInt = ", .{n});
        try self.emitAsZyInt(a.value, scope);
        try self.w("; {s} = ", .{nm});
        if (sh_wrap) |wr| try self.ws(wr.prefix);
        if (sh_wrap != null) {
            const tm = if (a.op == .bit_lshift) "bit_lshiftTry" else "bit_rshiftTry";
            try self.w("ZyInt.intoTry(\"{s}\", {s}, __zv{d})", .{ tm, nm, n });
        } else {
            try self.w("ZyInt.into(\"{s}\", {s}, __zv{d})", .{ into_method.?, nm, n });
        }
        if (sh_wrap) |wr| try self.ws(wr.suffix);
        try self.ws("; ");
        if (@import("../expr.zig").zyIntTemp(self, a.value)) try self.w("__zy_int_drop(__zv{d}, {s}); ", .{ n, nm });
        try self.ws("}\n");
        return;
    };
    if (is_boxed_acc) {
        // (Converted to the variable's own type: a name hoisted as a machine
        // integer, `x: i64`, that this node types as a Python int.)
        try self.writeIndent();
        try self.w("{{ const __old_{s} = {s}; {s} = __zy_conv_as(@TypeOf({s}), ", .{ try self.sanitizeIdent(a.target), try self.sanitizeIdent(a.target), try self.sanitizeIdent(a.target), try self.sanitizeIdent(a.target) });
        try self.emitBinary(&bin, scope);
        try self.w("); if (@TypeOf(__old_{s}) == ZyInt) __zy_free(__old_{s}); }}\n", .{ try self.sanitizeIdent(a.target), try self.sanitizeIdent(a.target) });
        return;
    }

    try self.writeIndent();
    if (a.target_node) |tn| {
        // (Written to: the field itself, not its checked read.)
        self.store_target = tn.kind == .member;
        try self.emitExpr(tn, scope);
        self.store_target = false;
        try self.ws(" = ");
    } else if (self.addr_taken.contains(a.target) and !self.isCaptured(a.target)) {
        // A cell of this function.
        try self.w("{s}.* = ", .{try self.sanitizeIdent(a.target)});
    } else if (self.captureIsPtr(a.target)) {
        // A `nonlocal`: the variable of the function outside.
        try self.w("{s}.{s}.* = ", .{ self.capture_recv, try self.sanitizeIdent(a.target) });
    } else {
        try self.w("{s} = ", .{try self.sanitizeIdent(a.target)});
    }
    // Into a variable declared dynamic: the result boxed.
    const box = decl_dyn and (if (self.typeOf(node)) |nt| nt.kind != .dynamic else false);
    // `self.buf += data` with `data` dynamic (or when the read of the member
    // widened to dynamic): the result is dynamic too, converted back to what
    // the field holds.
    const field_conv = !box and a.target_node != null and a.target_node.?.kind == .member and
        ((if (self.typeOf(a.value)) |vt| vt.kind == .dynamic else false) or
            (if (self.typeOf(&lhs)) |lt| lt.kind == .dynamic else false) or
            (if (self.typeOf(node)) |nt| nt.kind == .dynamic else false));
    if (box) try self.ws("ZyAny.from(");
    if (field_conv) {
        try self.ws("__zy_conv_as(@TypeOf(");
        self.store_target = true;
        try self.emitExpr(a.target_node.?, scope);
        self.store_target = false;
        try self.ws("), ");
    }
    // Into a variable of a machine type (`k: i64`): stored as that type.
    // (Any plain name: what its declaration says it is, `prod_other: f32`
    // hoisted, may be narrower than what this node computes.)
    const machine_conv = !box and !field_conv and a.target_node == null and !self.addr_taken.contains(a.target) and !self.captureIsPtr(a.target) and !self.isCaptured(a.target);
    if (machine_conv) try self.w("__zy_conv_as(@TypeOf({s}), ", .{try self.sanitizeIdent(a.target)});
    // (Into a machine integer, its exact value an i128 holds: computed as
    // one and converted there, with the range checked, never a Python int.)
    const vt0 = scope.lookup(a.target);
    const into_machine = machine_conv and vt0 != null and vt0.?.kind == .int and !vt0.?.int.boxed;
    if (into_machine and Codegen.typeIsBoxedInt(self.typeOf(&bin)) and expr_mod.wideBits(self, &bin, scope) != null)
        try expr_mod.emitWide(self, &bin, scope)
    else
        try self.emitBinary(&bin, scope);
    if (box or field_conv or machine_conv) try self.ws(")");
    try self.ws(";\n");
}

/// The array an `Optional[array]` holds, or null.
fn optNd(t: *Type) ?*Type {
    if (t.kind == .optional) if (t.elem) |e| if (arrmod.ndOf(e) != null) return e;
    return null;
}

/// `__zy_unwrap(x, msg)` typed as the array `payload` (mono's form of an
/// unwrap: codegen call.zig emits it).
fn unwrapNode(self: *Codegen, x: *Node, payload: *Type) CodegenError!*Node {
    var pid: usize = 0;
    for (self.store.types.items, 0..) |t, i| if (t == payload) {
        pid = i + 1;
        break;
    };
    if (pid == 0) return CodegenError.UnsupportedConstruct;
    const callee = try self.arena.create(Node);
    callee.* = .{ .kind = .identifier, .line = x.line, .col = x.col, .file = x.file, .data = .{ .identifier = .{ .name = "__zy_unwrap" } } };
    const inner = try self.arena.create(Node);
    inner.* = x.*;
    const lit = try self.arena.create(Node);
    lit.* = .{ .kind = .string_literal, .line = x.line, .col = x.col, .file = x.file, .data = .{ .string_literal = .{ .value = "unsupported operand type(s): 'NoneType' and 'ndarray'" } } };
    const args = try self.arena.alloc(*Node, 2);
    args[0] = inner;
    args[1] = lit;
    const out = try self.arena.create(Node);
    out.* = .{ .kind = .call, .line = x.line, .col = x.col, .file = x.file, .type_id = pid, .data = .{ .call = .{ .callee = callee, .args = args } } };
    return out;
}


/// The float type of a `@simd` reduction's variable, or null.
fn reduceType(self: *Codegen, node: *Node, name: []const u8, scope: *Scope) ?*Type {
    if (scope.lookup(name)) |t| if (t.kind == .float) return t;
    if (self.typeOf(node)) |t| if (t.kind == .float) return t;
    return null;
}

/// The operator character `ZyAny.iarith` takes for an in-place operator.
fn augOpChar(op: anytype) ?u8 {
    return switch (op) {
        .add => '+',
        .sub => '-',
        .mul => '*',
        .div => '/',
        .floordiv => 'f',
        .mod => 'm',
        .pow => 'p',
        .bit_and => '&',
        .bit_or => '|',
        .bit_xor => '^',
        .bit_lshift => '<',
        .bit_rshift => '>',
        .matmul => '@',
        else => null,
    };
}
