//! `x is None` decided by types, and narrowing of optionals and dynamic
//! values inside branches (`if x is not None:`, `if isinstance(v, C):`).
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
const listForAsRange = @import("for_loops.zig").listForAsRange;
const emitGilTick = @import("control_flow.zig").emitGilTick;
const fieldTypeOf = @import("assign.zig").fieldTypeOf;
const repeatOfOne = @import("assign.zig").repeatOfOne;
const allSlotted = @import("assign.zig").allSlotted;

/// `a and b` / `a or b` that `a` decides by its type: as the monomorphizer
/// decided it (`Node.decided`).
pub fn shortCircuit(self: *Codegen, node: *Node, scope: *Scope) ?bool {
    _ = self;
    _ = scope;
    return node.decided;
}


/// `x is None` decidido por el tipo del parámetro `x`, o null.
pub fn decideNone(self: *Codegen, cond: *Node, scope: *Scope) ?bool {
    // What the monomorphizer decided: the branch it ruled out has no types.
    if (cond.decided) |v| return v;
    if (fieldNoneTest(self, cond)) |v| return v;
    if (hasattrTest(self, cond, scope)) |v| return v;
    if (isinstanceTest(self, cond)) |v| return v;
    return localNoneTest(self, cond, scope);
}


/// `isinstance(x, C)` with `x` of a fixed class of the program (or a plain
/// value: text, a number, a container) and `C` a class of the program:
/// decided by the class, so the branch for the other type is not emitted
/// (`self.tzinfo if isinstance(tz, _Keep) else tz`).
pub fn isinstanceTest(self: *Codegen, cond: *Node) ?bool {
    if (cond.kind == .unary_op and cond.data.unary_op.op == .not) {
        if (isinstanceTest(self, cond.data.unary_op.operand)) |v| return !v;
        return null;
    }
    if (cond.kind != .call) return null;
    const c = cond.data.call;
    if (c.callee.kind != .identifier or !std.mem.eql(u8, c.callee.data.identifier.name, "isinstance")) return null;
    if (c.args.len != 2 or c.args[1].kind != .identifier) return null;
    const cls = c.args[1].data.identifier.name;
    const t = self.typeOf(c.args[0]) orelse return null;
    // A built-in type: decided by the kind of value (`isinstance(tz, bool)`
    // with `tz` a time zone or None is false).
    const builtin_kind: ?types.TypeKind = if (std.mem.eql(u8, cls, "bool")) .bool else if (std.mem.eql(u8, cls, "str")) .string else if (std.mem.eql(u8, cls, "float")) .float else if (std.mem.eql(u8, cls, "bytes")) .bytes else if (std.mem.eql(u8, cls, "list")) .list else if (std.mem.eql(u8, cls, "dict")) .dict else if (std.mem.eql(u8, cls, "tuple")) .tuple else null;
    if (builtin_kind) |bk| if (!self.m.classes.contains(cls)) {
        const inner = if (t.kind == .optional) (t.elem orelse return null) else t;
        switch (inner.kind) {
            .dynamic, .unknown => return null,
            .instance => return if (inner.is_class_ref or self.m.classes.contains(inner.class_name)) (if (t.kind == .optional or !inner.is_class_ref) false else null) else null,
            .none => return false,
            else => {
                if (t.kind == .optional) return null;
                // By the built-in types a value of this type can have when
                // it runs (a list may be a tuple of any length): decided
                // when all or none of them are the class.
                if (static_none.builtinNames(inner)) |names| {
                    var some = false;
                    var all = true;
                    for (names) |n| {
                        if (std.mem.eql(u8, n, cls)) some = true else all = false;
                    }
                    if (all) return true;
                    if (!some) return false;
                    return null;
                }
                return inner.kind == bk;
            },
        }
    };
    // A class of `collections.abc`: the built-in types are registered as its
    // subclasses; a class of the program derives from it or has the methods
    // it looks for (static_none).
    if (static_none.abcName(cls)) |abc| {
        if (t.kind == .instance) {
            if (t.is_class_ref or t.is_polymorphic or !self.m.classes.contains(t.class_name)) return null;
            var sc = Scope.init(self.arena);
            return static_none.abcInstanceOfClass(abc, cls, t.class_name, NoneCtx{ .cg = self, .scope = &sc });
        }
        return static_none.abcInstanceOfBuiltin(abc, t);
    }
    if (!self.m.classes.contains(cls)) return null;
    switch (t.kind) {
        .instance => {
            if (t.is_class_ref or t.is_polymorphic or !self.m.classes.contains(t.class_name)) return null;
            for (self.m.mro(t.class_name)) |anc| if (std.mem.eql(u8, anc, cls)) return true;
            // A subclass of it could be held here only through a polymorphic
            // value, which is not this one.
            return false;
        },
        .string, .int, .float, .bool, .bytes, .list, .dict, .set, .tuple, .none => return false,
        else => return null,
    }
}


/// `obj.f is None` / `obj.f is not None` with a field that is None in the
/// whole program (no assignment ever gives it a value): decided, so the
/// branch that would use the value is not emitted (it would not compile).
pub fn fieldNoneTest(self: *Codegen, cond: *Node) ?bool {
    if (cond.kind == .unary_op and cond.data.unary_op.op == .not) {
        if (fieldNoneTest(self, cond.data.unary_op.operand)) |v| return !v;
        return null;
    }
    // `if obj.f:` with a field that is always None: false.
    if (cond.kind == .member) {
        if (alwaysNoneField(self, cond)) return false;
        return null;
    }
    if (cond.kind != .binary_op) return null;
    const b = cond.data.binary_op;
    // `obj.f is not None and ...`: decided when the field test decides it.
    if (b.op == .logic_and or b.op == .logic_or) {
        const l = fieldNoneTest(self, b.left) orelse return null;
        if (b.op == .logic_and and !l) return false;
        if (b.op == .logic_or and l) return true;
        return null;
    }
    if (b.op != .is and b.op != .is_not) return null;
    const mem = if (b.right.kind == .none_literal) b.left else if (b.left.kind == .none_literal) b.right else return null;
    if (mem.kind != .member) return null;
    if (!alwaysNoneField(self, mem)) return null;
    return b.op == .is;
}

/// A field no assignment in the program ever gives a value.
fn alwaysNoneField(self: *Codegen, mem: *Node) bool {
    const ot = self.typeOf(mem.data.member.target) orelse return false;
    const owner = if (ot.kind == .optional and ot.elem != null) ot.elem.? else ot;
    if (owner.kind != .instance or owner.is_class_ref) return false;
    const fm = self.m.class_fields.get(owner.class_name) orelse return false;
    const ft = fm.get(mem.data.member.name) orelse return false;
    return ft.kind == .none or (ft.kind == .optional and (ft.elem == null or
        ft.elem.?.kind == .none or ft.elem.?.kind == .void or ft.elem.?.kind == .unknown));
}


/// El tipo de un parámetro de la función que se emite (para static_none).
pub const NoneCtx = struct {
    cg: *Codegen,
    scope: *Scope,
    pub fn ty(ctx: NoneCtx, name: []const u8) ?*const types.Type {
        if (static_none.isMatchSubject(name)) return ctx.scope.lookup(name);
        // Tiene que ser la variable de la función, no una de un ámbito
        // interior (un lambda) con el mismo nombre.
        var s: ?*Scope = ctx.scope;
        while (s) |sc| {
            if (sc.vars.contains(name)) {
                if (sc.parent != null) return null;
                break;
            }
            s = sc.parent;
        }
        for (ctx.cg.cur_params) |p| if (std.mem.eql(u8, p.name, name)) return p.ty;
        return null;
    }
    /// Lo mismo que el monomorfizador (mono/types_resolve.zig ParamCtx).
    pub fn subclassOf(ctx: NoneCtx, sub: []const u8, sup: []const u8) ?bool {
        if (!ctx.cg.m.classes.contains(sup)) return null;
        return ctx.cg.m.isSubclassOf(sub, sup);
    }
    /// Lo mismo que el monomorfizador (ParamCtx).
    pub fn hasSubclasses(ctx: NoneCtx, cls: []const u8) ?bool {
        return ctx.cg.m.hasSubclasses(cls);
    }
    /// ¿La clase `cls` del programa (o una de su MRO) define `name`?
    pub fn hasMethod(ctx: NoneCtx, cls: []const u8, name: []const u8) ?bool {
        if (!ctx.cg.m.classes.contains(cls)) return null;
        return ctx.cg.m.classMethod(cls, name) != null;
    }
    /// ¿Las instancias de la clase `cls` del programa tienen hash?
    pub fn hashable(ctx: NoneCtx, cls: []const u8) ?bool {
        if (!ctx.cg.m.classes.contains(cls)) return null;
        return @import("../../mono/classes.zig").classHashable(ctx.cg.m, cls);
    }
};

/// `x is None` / `x is not None` / `x == None` / `x != None` sobre un nombre.
/// Devuelve el nombre y si la condición **verdadera** significa "es None".
pub fn noneTest(cond: *Node) ?struct { name: []const u8, true_means_none: bool } {
    if (cond.kind == .unary_op and cond.data.unary_op.op == .not) {
        if (cond.data.unary_op.operand.kind == .binary_op and cond.data.unary_op.operand.data.binary_op.op == .logic_and) return null;
        if (noneTest(cond.data.unary_op.operand)) |inner| {
            return .{ .name = inner.name, .true_means_none = !inner.true_means_none };
        }
        return null;
    }
    if (cond.kind != .binary_op) return null;
    const b = cond.data.binary_op;
    // `x is not None and ...` (either side): `x` is not None where the
    // whole is true (nothing follows for the other branch).
    if (b.op == .logic_and) {
        if (noneTest(b.left)) |t| if (!t.true_means_none and !isAndChain(b.left)) return t;
        if (noneTest(b.right)) |t| if (!t.true_means_none and !isAndChain(b.right)) return t;
        if (b.left.kind == .binary_op and b.left.data.binary_op.op == .logic_and) return noneTest(b.left);
        return null;
    }
    const is_eq = b.op == .is or b.op == .eq;
    const is_ne = b.op == .is_not or b.op == .neq;
    if (!is_eq and !is_ne) return null;
    var name: []const u8 = undefined;
    if (b.left.kind == .identifier and b.right.kind == .none_literal) {
        name = b.left.data.identifier.name;
    } else if (b.right.kind == .identifier and b.left.kind == .none_literal) {
        name = b.right.data.identifier.name;
    } else return null;
    return .{ .name = name, .true_means_none = is_eq };
}


/// ¿Sale este bloque sin caer al final? (`return`, `raise`, `continue`,
/// `break`). Solo entonces el resto del bloque de fuera puede dar por
/// demostrado lo contrario de la condición.
pub fn blockAlwaysExits(body: []const *Node) bool {
    if (body.len == 0) return false;
    const last = body[body.len - 1];
    return switch (last.kind) {
        .return_stmt, .raise_stmt, .continue_stmt, .break_stmt => true,
        .if_stmt => blk: {
            const i = last.data.if_stmt;
            const eb = i.else_body orelse break :blk false;
            break :blk blockAlwaysExits(i.then_body) and blockAlwaysExits(eb);
        },
        else => false,
    };
}


/// El tipo de un valor dinámico dentro de `if isinstance(v, C):` (el mismo
/// que le da el monomorfizador).
pub fn dynNarrowType(self: *Codegen, cls: []const u8) CodegenError!?*Type {
    if (self.m.classes.contains(cls)) {
        if (self.m.polySubclasses(cls).len > 1) {
            // Que se emita la unión aunque no haya ninguna llamada virtual.
            try self.m.recordPolyDispatch(cls, "__init__");
            return try self.store.mkPolyInstance(cls);
        }
        return try self.store.mkInstance(cls);
    }
    if (std.mem.eql(u8, cls, "str")) return try self.store.mkString();
    if (std.mem.eql(u8, cls, "int")) return try self.store.mkInt(64, true);
    if (std.mem.eql(u8, cls, "float")) return try self.store.mkFloat(64);
    if (std.mem.eql(u8, cls, "bool")) return try self.store.mkBool();
    return null;
}


pub fn narrowNonNone(self: *Codegen, name: []const u8) CodegenError!bool {
    const had = self.narrowed.contains(name);
    if (!had) try self.narrowed.put(name, {});
    return had;
}


pub fn unnarrow(self: *Codegen, name: []const u8, had: bool) void {
    if (!had) _ = self.narrowed.remove(name);
}

/// `hasattr(x, "name")` (or its `not`) with the type of `x` known in this
/// specialization: decided, so the branch for the other case, which would
/// not compile for that type, is not emitted.
pub fn hasattrTest(self: *Codegen, cond: *Node, scope: *Scope) ?bool {
    if (cond.kind == .unary_op and cond.data.unary_op.op == .not) {
        if (hasattrTest(self, cond.data.unary_op.operand, scope)) |v| return !v;
        return null;
    }
    if (cond.kind != .call or cond.data.call.callee.kind != .identifier) return null;
    const c = cond.data.call;
    if (!std.mem.eql(u8, c.callee.data.identifier.name, "hasattr") or c.args.len != 2 or c.args[1].kind != .string_literal) return null;
    if (scope.lookup("hasattr") != null) return null;
    const attr = c.args[1].data.string_literal.value;
    const t = (if (c.args[0].kind == .identifier) scope.lookup(c.args[0].data.identifier.name) else null) orelse self.typeOf(c.args[0]) orelse return null;
    return typeHasAttr(self, t, attr);
}

/// Whether a value of type `t` has the attribute `attr`, when its type
/// decides it.
fn typeHasAttr(self: *Codegen, t: *Type, attr: []const u8) ?bool {
    switch (t.kind) {
        .none => return inNames("NoneType", attr),
        // None or the payload: decided when both say the same.
        .optional => {
            const p = t.elem orelse return null;
            const a = typeHasAttr(self, p, attr) orelse return null;
            const b = inNames("NoneType", attr) orelse return null;
            return if (a == b) a else null;
        },
        .int, .float, .bool, .string, .list, .dict, .set, .tuple, .bytes => {
            const tn: []const u8 = switch (t.kind) {
                .int => "int",
                .float => "float",
                .bool => "bool",
                .string => "str",
                .list => "list",
                .dict => "dict",
                .set => "set",
                .tuple => "tuple",
                else => "bytes",
            };
            return inNames(tn, attr);
        },
        .instance => {
            if (t.is_class_ref) return null;
            const cn = t.class_name;
            // An object of the runtime (a file, a socket): what its type's
            // table lists; a dunder it does not list is none of its
            // protocol (`hasattr(f, "__fspath__")` of a file is False). Any
            // other name may be an attribute of its own: decided when it
            // runs.
            if (!self.m.classes.contains(cn)) {
                const ot = stdlib.findObjType(cn) orelse return null;
                if (stdlib.findObjMethod(cn, attr) != null or stdlib.findObjAttr(cn, attr) != null) return true;
                if ((std.mem.eql(u8, attr, "__enter__") or std.mem.eql(u8, attr, "__exit__")) and (ot.exit_symbol != null or ot.enter_symbol != null)) return true;
                const dunder = attr.len > 4 and std.mem.startsWith(u8, attr, "__") and std.mem.endsWith(u8, attr, "__");
                const common = std.mem.eql(u8, attr, "__class__") or std.mem.eql(u8, attr, "__eq__") or std.mem.eql(u8, attr, "__hash__") or
                    std.mem.eql(u8, attr, "__repr__") or std.mem.eql(u8, attr, "__str__") or std.mem.eql(u8, attr, "__doc__");
                if (common) return true;
                return if (dunder) false else null;
            }
            if (self.classDefinesDunder(cn, "__getattr__") or self.classDefinesDunder(cn, "__getattribute__")) return null;
            if (self.m.classMethod(cn, attr) != null) return true;
            if (classVarDeep(self, cn, attr, 0)) return true;
            if (self.m.class_fields.get(cn)) |fm| if (fm.contains(attr)) {
                if (@import("../unset_fields.zig").tracked(self, cn, attr)) return null;
                return true;
            };
            // Object attributes every instance has.
            if (std.mem.eql(u8, attr, "__class__") or std.mem.eql(u8, attr, "__dict__") or std.mem.eql(u8, attr, "__init__") or
                std.mem.eql(u8, attr, "__eq__") or std.mem.eql(u8, attr, "__hash__") or std.mem.eql(u8, attr, "__repr__") or
                std.mem.eql(u8, attr, "__str__") or std.mem.eql(u8, attr, "__doc__") or std.mem.eql(u8, attr, "__module__")) return true;
            // An attribute the class does not declare may still be set on the
            // object from outside: only known at run time.
            return null;
        },
        else => return null,
    }
}

fn inNames(tn: []const u8, attr: []const u8) ?bool {
    const ns = @import("../builtin_dir.zig").names(tn) orelse return null;
    for (ns) |n| if (std.mem.eql(u8, n, attr)) return true;
    return false;
}

fn classVarDeep(self: *Codegen, cn: []const u8, name: []const u8, depth: usize) bool {
    if (depth > 32) return false;
    if (self.m.class_vars.get(cn)) |cvm| if (cvm.contains(name)) return true;
    const cnode = self.m.classes.get(cn) orelse return false;
    for (cnode.data.class_def.bases) |b| if (classVarDeep(self, b, name, depth + 1)) return true;
    return false;
}

/// `x is None` / `x is not None` with a variable that can only hold None in
/// this specialization (`off = self.utcoffset()` of a datetime with no
/// zone): decided, so the branch that uses the value is not emitted.
fn localNoneTest(self: *Codegen, cond: *Node, scope: *Scope) ?bool {
    _ = self;
    if (cond.kind == .unary_op and cond.data.unary_op.op == .not) {
        if (localNoneTest(undefined, cond.data.unary_op.operand, scope)) |v| return !v;
        return null;
    }
    if (cond.kind != .binary_op) return null;
    const b = cond.data.binary_op;
    if (b.op != .is and b.op != .is_not) return null;
    const v = if (b.right.kind == .none_literal) b.left else if (b.left.kind == .none_literal) b.right else return null;
    if (v.kind != .identifier) return null;
    const t = scope.lookup(v.data.identifier.name) orelse return null;
    const always_none = t.kind == .none or (t.kind == .optional and t.elem != null and (t.elem.?.kind == .none or t.elem.?.kind == .void));
    if (!always_none) return null;
    return b.op == .is;
}

fn isAndChain(n: *const Node) bool {
    return n.kind == .binary_op and n.data.binary_op.op == .logic_and;
}
