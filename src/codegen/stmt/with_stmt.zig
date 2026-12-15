//! `with` statements: `__enter__`/`__exit__`, files and other managers.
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

/// Emit a `with` statement. Each context manager is stored in a local, its
/// __enter__ runs on entry (binding the `as` name), and its __exit__ is
/// scheduled with Zig `defer` so it is guaranteed to run on scope exit,
/// matching Python's context-manager protocol with zero runtime overhead.
/// The number of parameters `__exit__` declares beyond `self`. Python's
/// protocol uses three (exc_type, exc_value, traceback), but a class may
/// declare fewer/more; mirror the generated signature so the call's arity
/// matches.
pub fn exitExtraParamCount(self: *Codegen, class_name: []const u8) usize {
    for (self.m.methods.items) |mi| {
        if (std.mem.eql(u8, mi.class_name, class_name) and
            std.mem.eql(u8, mi.method_name, "__exit__"))
        {
            return if (mi.params.len > 0) mi.params.len - 1 else 0;
        }
    }
    return 3;
}


/// The specialization of `__exit__` a `with` calls: the one that takes the
/// exception (`?__ZyExcVal`, walkWithStmt), not one another call made with
/// other arguments (`self.__exit__(None, None, None)` in `close()`).
fn withExitSpec(self: *Codegen, class_name: []const u8) CodegenError![]const u8 {
    for (self.m.methods.items) |mi| {
        if (!std.mem.eql(u8, mi.class_name, class_name) or !std.mem.eql(u8, mi.method_name, "__exit__")) continue;
        if (mi.params.len < 2) return mi.mangled_name;
        const t = mi.params[1].ty;
        if (t.kind == .optional and t.elem != null and t.elem.?.kind == .instance and std.mem.eql(u8, t.elem.?.class_name, "__ZyExcVal")) return mi.mangled_name;
    }
    return std.fmt.allocPrint(self.arena, "{s}___exit__", .{class_name});
}

pub fn emitWith(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const s = node.data.with_stmt;
    // Los nombres del `as` que se usan después del bloque: declarados fuera.
    for (s.items) |item| if (item.var_name) |nm| {
        const cty = self.typeOf(item.expr) orelse continue;
        if (cty.kind == .instance and self.m.classMethod(cty.class_name, "__enter__") != null) {
            // `with cm() as w:` and `w` read after the block: declared before
            // it, with the type `__enter__` gives.
            if (node.addr_decl and scope.lookup(nm) == null) {
                var ret_ty: ?*Type = null;
                for (self.m.methods.items) |mi| {
                    if (std.mem.eql(u8, mi.class_name, cty.class_name) and std.mem.eql(u8, mi.method_name, "__enter__")) ret_ty = mi.ret;
                }
                if (ret_ty) |rt| if (rt.kind != .void and rt.kind != .unknown) {
                    try self.writeIndent();
                    try self.w("var {s}: {s} = undefined;\n", .{ try self.sanitizeIdent(nm), try types.zigTypeName(self.arena, rt) });
                    try self.writeIndent();
                    try self.w("_ = &{s};\n", .{try self.sanitizeIdent(nm)});
                    try scope.put(nm, rt);
                };
            }
            continue;
        }
        if (scope.lookup(nm)) |old_ty| {
            // El nombre ya es otra variable de otro tipo (`f = open(a)` y luego
            // `with open(b, "rb") as f`): en Python se reata; aquí, un nombre
            // nuevo desde ese punto, como con una asignación.
            if (!old_ty.eql(cty) and self.block_depth <= 1) {
                const fresh = try self.freshName(nm);
                try self.writeIndent();
                try self.w("var {s}: {s} = undefined;\n", .{ fresh, try types.zigTypeName(self.arena, cty) });
                try self.writeIndent();
                try self.w("_ = &{s};\n", .{fresh});
                try self.name_alias.put(nm, fresh);
                try scope.put(nm, cty);
            }
        } else if (node.addr_decl) {
            try self.writeIndent();
            try self.w("var {s}: {s} = undefined;\n", .{ try self.sanitizeIdent(nm), try types.zigTypeName(self.arena, cty) });
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{try self.sanitizeIdent(nm)});
            try scope.put(nm, cty);
        }
    };
    try self.writeIndent();
    try self.ws("{\n");
    self.indent += 1;
    var inner = Scope.initChild(self.arena, scope);
    // Los alias de nombre que este `with` pone y que acaban con el bloque.
    var with_aliases = std.ArrayList(struct { name: []const u8, prev: ?[]const u8 }).empty;

    for (s.items, 0..) |item, i| {
        const cty = self.typeOf(item.expr);
        // Único: un `with` anidado (o los gestores de uno con varios) no
        // puede tapar el de fuera.
        const ctx_name = try std.fmt.allocPrint(self.arena, "__ctx{d}", .{self.tmp_counter});
        self.tmp_counter += 1;
        const class_name: ?[]const u8 = if (cty != null and cty.?.kind == .instance) cty.?.class_name else null;
        // A manager of no fixed class: its methods by name when it runs.
        // (Also one that may be None: `?ZyAny`, its value or None's
        // TypeError.)
        const opt_dyn = cty != null and cty.?.kind == .optional and (cty.?.elem == null or cty.?.elem.?.kind == .dynamic or cty.?.elem.?.kind == .unknown);
        const dyn = opt_dyn or (cty != null and cty.?.kind == .dynamic);
        const has_enter = dyn or (class_name != null and self.m.classMethod(class_name.?, "__enter__") != null);
        const has_exit = dyn or (class_name != null and self.m.classMethod(class_name.?, "__exit__") != null);
        // El gestor va a un local. `var` solo cuando __enter__/__exit__ lo
        // reciben por puntero; un fichero se pasa por valor.
        // Un objeto del runtime que se cierra al salir del `with`.
        const exit_sym: ?[]const u8 = if (class_name) |cn|
            (if (stdlib.findObjType(cn)) |ot| ot.exit_symbol else null)
        else
            null;
        try self.writeIndent();
        // El gestor es una instancia, es decir un puntero: el local no se muta.
        try self.w("const {s} = ", .{ctx_name});
        // (An object of a class of the program as its type here: the value
        // may come as a dynamic one from a call dispatched by name.)
        const as_obj = class_name != null and !dyn and self.m.classes.contains(class_name.?);
        if (opt_dyn) try self.ws("ZyAny.from(");
        if (as_obj) try self.w("__zy_conv_as({s}, ", .{try types.zigTypeName(self.arena, cty.?)});
        try self.emitExpr(item.expr, &inner);
        if (opt_dyn or as_obj) try self.ws(")");
        try self.ws(";\n");

        // Bind the `as` name to __enter__()'s result (or the manager itself).
        if (item.var_name) |nm| {
            try self.writeIndent();
            if (has_enter) {
                // An `__enter__` that can raise.
                var enter_raises = dyn;
                if (!dyn) for (self.m.methods.items) |mi| {
                    if (std.mem.eql(u8, mi.class_name, class_name.?) and std.mem.eql(u8, mi.method_name, "__enter__") and
                        exceptions.methodRaises(self, mi.mangled_name)) enter_raises = true;
                };
                const ew: exceptions.RaiseWrap = if (enter_raises) try exceptions.raiseWrap(self) else .{};
                const enter_fn = if (dyn) "__zy_dyn_cm_enter_try" else try std.fmt.allocPrint(self.arena, "{s}___enter__", .{class_name.?});
                // Compute `__enter__` return type first so that if an outer
                // variable exists with a wider type (e.g. a module global
                // declared as `ZyAny`), the body binds a typed local alias
                // while also updating the outer variable.
                var ret_ty: ?*Type = if (dyn) cty else null;
                if (!dyn) for (self.m.methods.items) |mi| {
                    if (std.mem.eql(u8, mi.class_name, class_name.?) and
                        std.mem.eql(u8, mi.method_name, "__enter__")) ret_ty = mi.ret;
                };
                const bound_ty = ret_ty orelse (cty orelse try self.store.mkUnknown());
                if (scope.lookup(nm)) |outer_ty| {
                    const v = try self.sanitizeIdent(nm);
                    if (!dyn and bound_ty.kind != .unknown and !outer_ty.eql(bound_ty)) {
                        try with_aliases.append(self.arena, .{ .name = nm, .prev = self.name_alias.get(nm) });
                        const fresh = try self.freshName(nm);
                        try self.name_alias.put(nm, fresh);
                        try self.w("const {s} = {s}{s}({s}){s};\n", .{ fresh, ew.prefix, enter_fn, ctx_name, ew.suffix });
                        try self.writeIndent();
                        try self.w("{s} = __zy_conv_as(@TypeOf({s}), {s});\n", .{ v, v, fresh });
                        try self.writeIndent();
                        try self.w("_ = &{s};\n", .{fresh});
                    } else {
                        try self.w("{s} = __zy_conv_as(@TypeOf({s}), {s}{s}({s}){s});\n", .{ v, v, ew.prefix, enter_fn, ctx_name, ew.suffix });
                        try self.writeIndent();
                        try self.w("_ = &{s};\n", .{v});
                    }
                } else {
                    try self.w("const {s} = {s}{s}({s}){s};\n", .{ nm, ew.prefix, enter_fn, ctx_name, ew.suffix });
                    try self.writeIndent();
                    try self.w("_ = &{s};\n", .{nm});
                }
                try inner.put(nm, bound_ty);
            } else {
                // Si el nombre ya existe, Zig no deja declararlo otra vez: en
                // Python es la misma variable, y sigue viva tras el bloque.
                const bound = cty orelse try self.store.mkUnknown();
                const outer = scope.lookup(nm);
                var tgt = self.name_alias.get(nm) orelse try self.sanitizeIdent(nm);
                if (outer != null and outer.?.eql(bound)) {
                    try self.w("{s} = {s};\n", .{ tgt, ctx_name });
                } else {
                    // Otro tipo que el del nombre de fuera, dentro de un bloque:
                    // un nombre propio del bloque (Zig no deja tapar el otro).
                    if (outer != null) {
                        try with_aliases.append(self.arena, .{ .name = nm, .prev = self.name_alias.get(nm) });
                        tgt = try self.freshName(nm);
                        try self.name_alias.put(nm, tgt);
                    }
                    try self.w("const {s} = {s};\n", .{ tgt, ctx_name });
                    // A name the body may never read (its reads can be
                    // calls that raise before using it).
                    try self.writeIndent();
                    try self.w("_ = &{s};\n", .{tgt});
                }
                try inner.put(nm, bound);
            }
        } else if (has_enter) {
            // An `__enter__` that can raise: its exception goes on.
            var enter_raises = dyn;
            if (!dyn) for (self.m.methods.items) |mi| {
                if (std.mem.eql(u8, mi.class_name, class_name.?) and std.mem.eql(u8, mi.method_name, "__enter__") and
                    exceptions.methodRaises(self, mi.mangled_name)) enter_raises = true;
            };
            const ew: exceptions.RaiseWrap = if (enter_raises) try exceptions.raiseWrap(self) else .{};
            try self.writeIndent();
            if (dyn) {
                try self.w("_ = {s}__zy_dyn_cm_enter_try({s}){s};\n", .{ ew.prefix, ctx_name, ew.suffix });
            } else try self.w("_ = {s}{s}___enter__({s}){s};\n", .{ ew.prefix, class_name.?, ctx_name, ew.suffix });
        }

        // Guarantee __exit__ runs when the block scope ends. Python calls
        // __exit__(exc_type, exc_value, traceback); on a normal (non-exception)
        // exit all three are None, lowered here to `null`. The generated
        // __exit__ takes these extra params as `anytype`, so pass the count its
        // signature declares (minus `self`).
        if (has_exit) {
            // El protocolo completo: el resto del `with` (los demás gestores
            // y el cuerpo) corre como un `try`; si lanza, `__exit__` recibe la
            // excepción y, si devuelve algo verdadero, la suprime. Si sale
            // normalmente (o con return/break), `__exit__(None, None, None)`.
            const extra = if (dyn) 0 else exitExtraParamCount(self, class_name.?);
            const n = self.tmp_counter;
            self.tmp_counter += 1;
            const exit_args = struct {
                fn f(cg: *Codegen, ex: usize, val: []const u8) CodegenError!void {
                    var k: usize = 0;
                    while (k < ex) : (k += 1) {
                        // (`exc_type`: the exception standing for its class.)
                        if (k == 0 and !std.mem.eql(u8, val, "null")) {
                            try cg.w(", __zy_exc_as_class({s})", .{val});
                        } else if (k < 2) {
                            try cg.w(", @as(?__ZyExcVal, {s})", .{val});
                        } else try cg.ws(", null");
                    }
                }
            }.f;
            try self.writeIndent();
            try self.w("var __wdone{d} = false;\n", .{n});
            try self.writeIndent();
            try self.w("_ = &__wdone{d};\n", .{n});
            try self.writeIndent();
            // Un `__exit__` que puede lanzar: en la salida normal (el `defer`,
            // que no puede propagar) su excepción termina el programa con la
            // traza; en la salida con excepción se propaga como cualquier otra.
            const exit_fn = if (dyn) "__zy_dyn_cm_exit_try" else try withExitSpec(self, class_name.?);
            const exit_raises = dyn or exceptions.methodRaises(self, exit_fn);
            try self.w("defer if (!__wdone{d}) {{ _ = {s}({s}", .{ n, exit_fn, ctx_name });
            if (dyn) try self.ws(", null") else try exit_args(self, extra, "null");
            try self.ws(if (exit_raises) ") catch __zy_unhandled(); };\n" else "); };\n");
            // Sin nada que pueda lanzar en el cuerpo, no hay excepción que
            // entregar: basta con el `__exit__(None, ...)` del `defer`.
            const saved_live = self.analysis_exc_live;
            self.analysis_exc_live = self.cur_exc_live;
            var body_raises = try exceptions.bodyCanRaise(self, s.body, self.raise_funcs.?, self.raise_methods.?);
            const rest0 = s.items[i + 1 ..];
            // Los gestores que quedan (`with A() as a, B() as b`) se crean
            // dentro de este: si alguno puede lanzar, también cuenta.
            for (rest0) |it| {
                if (try exceptions.managerCanRaise(self, it.expr, self.raise_funcs.?, self.raise_methods.?)) body_raises = true;
            }
            self.analysis_exc_live = saved_live;
            if (!body_raises) {
                if (rest0.len > 0) {
                    const sub = try self.arena.create(Node);
                    sub.* = node.*;
                    sub.data = .{ .with_stmt = .{ .items = rest0, .body = s.body } };
                    sub.addr_decl = false;
                    try emitWith(self, sub, &inner);
                } else try emitBlock(self, s.body, &inner);
                if (exit_raises and !endsJumping(s.body)) try emitNormalExit(self, n, exit_fn, ctx_name, dyn, extra);
                for (with_aliases.items) |wa| {
                    if (wa.prev) |pv| try self.name_alias.put(wa.name, pv) else _ = self.name_alias.remove(wa.name);
                }
                self.indent -= 1;
                try self.writeIndent();
                try self.ws("}\n");
                return;
            }
            try self.writeIndent();
            try self.w("var __wr{d} = false;\n", .{n});
            try self.writeIndent();
            try self.w("_ = &__wr{d};\n", .{n});
            try self.writeIndent();
            try self.w("var __wid{d}: u32 = 0;\n", .{n});
            try self.writeIndent();
            try self.w("_ = &__wid{d};\n", .{n});
            const saved_flag = self.cur_try_flag;
            const saved_id = self.cur_try_id;
            const saved_label = self.cur_try_label;
            const flag = try std.fmt.allocPrint(self.arena, "__wr{d}", .{n});
            const idn = try std.fmt.allocPrint(self.arena, "__wid{d}", .{n});
            const label = try std.fmt.allocPrint(self.arena, "__wb{d}", .{n});
            self.cur_try_flag = flag;
            self.cur_try_id = idn;
            self.cur_try_label = label;
            try self.writeIndent();
            const label_at = self.out.items.len;
            try self.w("{s}: {{\n", .{label});
            self.indent += 1;
            const rest = s.items[i + 1 ..];
            if (rest.len > 0) {
                const sub = try self.arena.create(Node);
                sub.* = node.*;
                sub.data = .{ .with_stmt = .{ .items = rest, .body = s.body } };
                sub.addr_decl = false;
                try emitWith(self, sub, &inner);
            } else {
                try emitBlock(self, s.body, &inner);
            }
            // A body where nothing can raise never jumps out: no label (Zig
            // rejects an unused one).
            {
                const body_txt = self.out.items[label_at + label.len + 2 ..];
                const ref = try std.fmt.allocPrint(self.arena, ":{s}", .{label});
                var used = false;
                var from: usize = 0;
                while (std.mem.indexOfPos(u8, body_txt, from, ref)) |at| {
                    const end = at + ref.len;
                    if (end >= body_txt.len or !std.ascii.isDigit(body_txt[end])) {
                        used = true;
                        break;
                    }
                    from = end;
                }
                if (!used) self.out.replaceRangeAssumeCapacity(label_at, label.len + 2, "");
            }
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("}\n");
            self.cur_try_flag = saved_flag;
            self.cur_try_id = saved_id;
            self.cur_try_label = saved_label;
            // La excepción: a `__exit__`; si no la suprime, sigue su camino.
            var ret_ty: ?*Type = if (dyn) cty else null;
            if (!dyn) for (self.m.methods.items) |mi| {
                if (std.mem.eql(u8, mi.class_name, class_name.?) and std.mem.eql(u8, mi.method_name, "__exit__")) ret_ty = mi.ret;
            };
            try self.writeIndent();
            try self.w("if (__wr{d}) {{\n", .{n});
            self.indent += 1;
            try self.writeIndent();
            try self.w("__wdone{d} = true;\n", .{n});
            try self.writeIndent();
            try self.w("const __wsaved{d} = __zy_exc;\n", .{n});
            try self.writeIndent();
            try self.w("const __wev{d} = __zy_exc_val();\n", .{n});
            try self.writeIndent();
            const ewrap: exceptions.RaiseWrap = if (exit_raises) try exceptions.raiseWrap(self) else .{};
            // (While `__exit__` runs, the exception is the one being handled:
            // one it raises gets it as its `__context__`.)
            try self.w("const __wres{d} = __wx{d}: {{ __zy_exc_enter(); defer __zy_exc_leave(); break :__wx{d} {s}{s}({s}", .{ n, n, n, ewrap.prefix, exit_fn, ctx_name });
            if (dyn) try self.w(", __wev{d}", .{n}) else try exit_args(self, extra, try std.fmt.allocPrint(self.arena, "__wev{d}", .{n}));
            try self.w("){s}; }};\n", .{ewrap.suffix});
            try self.writeIndent();
            const rk = if (ret_ty) |rt| rt.kind else .void;
            if (rk == .bool) {
                try self.w("const __wsup{d} = __wres{d};\n", .{ n, n });
            } else if (rk == .void or rk == .none or rk == .unknown) {
                try self.w("_ = __wres{d};\n", .{n});
                try self.writeIndent();
                try self.w("const __wsup{d} = false;\n", .{n});
            } else {
                try self.w("const __wsup{d} = __zy_truthy(__wres{d});\n", .{ n, n });
            }
            try self.writeIndent();
            try self.w("if (!__wsup{d}) {{\n", .{n});
            self.indent += 1;
            try self.writeIndent();
            try self.w("__zy_exc = __wsaved{d};\n", .{n});
            try exceptions.emitPropagate(self, "__zy_exc.type_id", null);
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("}\n");
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("}\n");
            if (exit_raises and !endsJumping(s.body)) try emitNormalExit(self, n, exit_fn, ctx_name, dyn, extra);
            // El resto ya se emitió dentro de la región protegida.
            for (with_aliases.items) |wa| {
                if (wa.prev) |pv| try self.name_alias.put(wa.name, pv) else _ = self.name_alias.remove(wa.name);
            }
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("}\n");
            return;
        } else if (exit_sym) |sym| {
            // Un candado se **toma** al entrar en el `with`, no solo se suelta
            // al salir.
            if (class_name) |cn| {
                if (stdlib.findObjType(cn)) |ot| {
                    if (ot.enter_symbol) |ent| {
                        try self.writeIndent();
                        try self.w("_ = {s}({s});\n", .{ ent, ctx_name });
                    }
                }
            }
            // `with open(...) as fh` / `with socket.socket() as s`: no tienen
            // `__enter__`/`__exit__` de usuario, pero el `with` los cierra al
            // salir del bloque, que es lo que hacen en Python.
            try self.writeIndent();
            try self.w("defer {s}({s});\n", .{ sym, ctx_name });
        } else {
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{ctx_name});
        }
    }

    try emitBlock(self, s.body, &inner);
    for (with_aliases.items) |wa| {
        if (wa.prev) |pv| try self.name_alias.put(wa.name, pv) else _ = self.name_alias.remove(wa.name);
    }
    self.indent -= 1;
    try self.writeIndent();
    try self.ws("}\n");
}

/// Whether the block ends where nothing after it runs (`return`, `raise`,
/// `break`, `continue` last): code after it would be unreachable.
fn endsJumping(body: []*Node) bool {
    if (body.len == 0) return false;
    const last = body[body.len - 1];
    return switch (last.kind) {
        .return_stmt, .raise_stmt, .break_stmt, .continue_stmt => true,
        else => false,
    };
}

/// Leaving the block normally: `__exit__(None, None, None)` here, where
/// what it raises goes on as any exception does (a TaskGroup's errors, a
/// transaction that fails to commit); the `defer` is for leaving by
/// `return` or `break`.
fn emitNormalExit(self: *Codegen, n: usize, exit_fn: []const u8, ctx_name: []const u8, dyn: bool, extra: usize) CodegenError!void {
    const ew = try exceptions.raiseWrap(self);
    try self.writeIndent();
    try self.w("if (!__wdone{d}) {{ __wdone{d} = true; _ = {s}{s}({s}", .{ n, n, ew.prefix, exit_fn, ctx_name });
    if (dyn) try self.ws(", null") else {
        var k: usize = 0;
        while (k < extra) : (k += 1) try self.ws(if (k < 2) ", @as(?__ZyExcVal, null)" else ", null");
    }
    try self.w("){s}; }}\n", .{ew.suffix});
}
