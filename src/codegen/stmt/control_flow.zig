//! `if`, `while`, `return`, `assert`, expression statements, the
//! `else` of loops and the GIL yield point on loop back-edges.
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
const emitStmt = @import("../stmt.zig").emitStmt;
const singleRaiseLine = @import("../stmt.zig").singleRaiseLine;
const emitStmtImpl = @import("../stmt.zig").emitStmtImpl;
const emitAssignStmt = @import("assign.zig").emitAssignStmt;
const emitAugAssignStmt = @import("aug_assign.zig").emitAugAssignStmt;
const emitForStmt = @import("for_loops.zig").emitForStmt;
const emitTupleUnpackStmt = @import("unpack_and_del.zig").emitTupleUnpackStmt;
const emitDelStmt = @import("unpack_and_del.zig").emitDelStmt;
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
const fieldTypeOf = @import("assign.zig").fieldTypeOf;
const repeatOfOne = @import("assign.zig").repeatOfOne;
const allSlotted = @import("assign.zig").allSlotted;

/// `.assert_stmt` in `emitStmtImpl`.
pub fn emitAssertStmt(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    // `assert cond[, msg]` raises AssertionError(msg) when cond is falsy.
    const s = node.data.assert_stmt;
    try self.writeIndent();
    try self.ws("if (!(");
    // Its truth (`assert m` with `m` a match or None).
    try self.emitTruthy(s.cond, scope);
    try self.ws(")) {\n");
    self.indent += 1;
    // Set the exception with the optional message, then propagate.
    try self.writeIndent();
    if (s.msg) |msg| {
        const mty = self.typeOf(msg);
        if (mty != null and mty.?.kind == .string) {
            try self.ws("__zy_exc = .{ .type_id = __ZY_ASSERTION_ERROR, .msg = ");
            try self.emitExpr(msg, scope);
            try self.ws(" };\n");
        } else {
            // Any other value: kept in `e.args` as itself.
            try self.ws("{ const __amv = ");
            try self.emitExpr(msg, scope);
            try self.w("; __zy_exc_reraise(__zy_exc_new(__ZY_ASSERTION_ERROR, __zy_str(__amv), .{{__amv}}), \"{s}\", {d}); }}\n", .{ self.src_file, node.line });
        }
    } else {
        try self.ws("__zy_exc = .{ .type_id = __ZY_ASSERTION_ERROR, .msg = \"\" };\n");
    }
    try exceptions.emitPropagate(self, "__ZY_ASSERTION_ERROR", null);
    self.indent -= 1;
    try self.writeIndent();
    try self.ws("}\n");
}


/// `.return_stmt` in `emitStmtImpl`.
pub fn emitReturnStmt(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    // Dentro de un generador (una sentencia emitida por la ruta
    // general, como un manejador de `try`): el generador termina.
    if (self.cur_gen_fields != null) {
        try self.writeIndent();
        try self.w("self.state = {d};\n", .{self.gen_done_state});
        try self.writeIndent();
        try self.ws("return null;\n");
        return;
    }
    if (node.data.return_stmt.value) |rv| try emitWalrusDecls(self, rv, scope);
    // A Python int a local owns, given back: it leaves the function as it
    // is, not freed on the way out (`int_moved_flags`).
    if (node.data.return_stmt.value) |rv| if (rv.kind == .identifier and (self.int_moved_flags.get(rv.data.identifier.name) orelse false)) {
        try self.writeIndent();
        try self.w("__mv_{s} = true;\n", .{try self.sanitizeIdent(rv.data.identifier.name)});
    };
    // Inside a `try` whose `finally` is no `defer`: the value first, then
    // the `finally` blocks, then the return (a `finally` that raises or
    // returns has the last word, as in Python).
    if (self.pending_finally.items.len > 0) {
        const fins = try self.arena.dupe([]*Node, self.pending_finally.items);
        const n = self.tmp_counter;
        self.tmp_counter += 1;
        try self.writeIndent();
        try self.ws("{\n");
        self.indent += 1;
        if (node.data.return_stmt.value) |v| {
            try self.writeIndent();
            try self.w("const __rv{d} = ", .{n});
            if (self.returnsSelfByValue(v)) try self.ws("self.*") else try self.emitCoerced(v, self.cur_ret_type, scope);
            try self.ws(";\n");
        }
        // (Each `finally` runs outside its own protection.)
        const saved = self.pending_finally;
        self.pending_finally = .empty;
        defer self.pending_finally = saved;
        var k = fins.len;
        while (k > 0) {
            k -= 1;
            var fs = Scope.initChild(self.arena, scope);
            try emitBlock(self, fins[k], &fs);
        }
        try self.writeIndent();
        if (node.data.return_stmt.value != null) {
            try self.w("return __rv{d};\n", .{n});
        } else if (self.cur_next_optional) {
            try self.ws("return null;\n");
        } else try emitBareReturn(self, scope);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        return;
    }
    try self.writeIndent();
    if (node.data.return_stmt.value) |v| {
        // In a __next__ method, `return None` signals StopIteration and
        // lowers to `return null` for the optional return type.
        if (self.cur_next_optional and v.kind == .none_literal) {
            try self.ws("return null;\n");
            return;
        }
        try self.ws("return ");
        // The receiver `self` is emitted as a pointer (`*Self`). When a
        // method returns `self` by value (return type is the class
        // instance, not a pointer), dereference it to match the type.
        if (self.returnsSelfByValue(v)) {
            try self.ws("self.*");
        } else if (self.cur_ret_type != null and Codegen.typeIsBoxedInt(self.cur_ret_type) and self.exprIsNativeI128(v)) {
            // The function returns a boxed Python int but the value is
            // (or is built from) a promoted i128 accumulator. Box it
            // back so the return type matches; large i128 values widen
            // into a big-int rather than truncating.
            try self.ws("__zy_zint(");
            try self.emitAsI128(v, scope);
            try self.ws(")");
        } else {
            // In the return type of the signature.
            try self.emitCoerced(v, self.cur_ret_type, scope);
        }
        try self.ws(";\n");
    } else {
        // A bare `return` inside __next__ also stops iteration.
        if (self.cur_next_optional) {
            try self.ws("return null;\n");
            return;
        }
        try emitBareReturn(self, scope);
    }
}

/// `return` with no value: None, in the function's return type (a function
/// that returns something elsewhere returns None here).
fn emitBareReturn(self: *Codegen, scope: *Scope) CodegenError!void {
    const rt = self.cur_ret_type orelse return self.ws("return;\n");
    if (rt.kind == .void) return self.ws("return;\n");
    var none = Node{ .kind = .none_literal, .line = 0, .col = 0, .data = .{ .none_literal = {} } };
    none.type_id = self.m.tid(try self.store.mkNone());
    try self.ws("return ");
    try self.emitCoerced(&none, rt, scope);
    try self.ws(";\n");
}


fn tupleHasDynItem(self: *Codegen, v: *Node) bool {
    for (v.data.tuple.elements) |e| {
        if (e.kind == .identifier) if (self.typeOf(e)) |t| if (t.kind == .dynamic) return true;
    }
    return false;
}

/// `.if_stmt` in `emitStmtImpl`.
pub fn emitIfStmt(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const s = node.data.if_stmt;
    // `if y is None:` que el tipo del parámetro ya decide: solo la
    // rama viva (la otra no se tipó en esta especialización).
    if (decideNone(self, s.cond, scope)) |live| {
        // El parámetro puede quedarse sin ningún otro uso (estaba en
        // la rama que no se emite): `_ = &p` vale se use o no.
        if (static_none.noneTest(s.cond)) |t| {
            // (A capture of a closure is a field of it: nothing to mark.)
            if (!self.isCaptured(t.name)) {
                try self.writeIndent();
                try self.w("_ = &{s};\n", .{try self.sanitizeIdent(t.name)});
            }
        } else {
            // Las variables que solo nombra la condición (que no se
            // emite): en un `@TypeOf`, que no la ejecuta.
            var ids = std.ArrayList(*Node).empty;
            expr_mod.collectScopeIdents(self, s.cond, scope, &ids);
            for (ids.items) |id| {
                try self.writeIndent();
                try self.ws("_ = @TypeOf(");
                try self.emitExpr(id, scope);
                try self.ws(");\n");
            }
        }
        // Una variable ya declarada que solo se reasignaba en la rama
        // que no se emite quedaría como `var` que nunca cambia.
        const dead: ?[]*Node = if (live) s.else_body else s.then_body;
        if (dead) |db| for (db) |ds| {
            if (ds.kind == .assign and ds.data.assign.target_node == null and scope.has(ds.data.assign.target) and !self.isCaptured(ds.data.assign.target)) {
                try self.writeIndent();
                try self.w("_ = &{s};\n", .{try self.sanitizeIdent(ds.data.assign.target)});
            }
        };
        const body: ?[]*Node = if (live) s.then_body else s.else_body;
        if (body) |b| {
            try self.writeIndent();
            try self.ws("{\n");
            self.indent += 1;
            var inner = Scope.initChild(self.arena, scope);
            try openMoveFlags(self, b, scope);
            self.last_block_dead = false;
            try emitBlock(self, b, &inner);
            const ended_dead = self.last_block_dead;
            self.last_block_dead = false;
            try emitBlockLocalFrees(self, b, scope);
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("}\n");
            _ = ended_dead;
            if (node.ends_block) self.dead_after = true;
        }
        return;
    }
    // Walrus operator in condition: emit `var name = undefined;` before the if.
    try emitWalrusDecls(self, s.cond, scope);
    try self.writeIndent();
    try self.ws("if (");
    try self.emitTruthy(s.cond, scope);
    try self.ws(") {\n");
    self.indent += 1;
    // `if x is not None:` demuestra dentro de la rama que no lo es;
    // `if x is None:` lo demuestra en el `else`.
    const nt = noneTest(s.cond);
    var had_then = false;
    if (nt) |t| {
        if (!t.true_means_none) had_then = try narrowNonNone(self, t.name);
    }
    // The same for a field: `if obj.attr is not None:` (mono narrows it too).
    const mt = try memberNoneKey(self, s.cond);
    var mhad_then = true;
    if (mt) |t| if (!t.true_means_none) {
        mhad_then = try narrowNonNone(self, t.key);
    };
    var then_scope = Scope.initChild(self.arena, scope);
    // `if isinstance(v, C):` con `v` dinámico: dentro, `v` es lo que
    // guarda, ya con su tipo (ver mono `dynNarrowType`).
    var nar_prev: ?[]const u8 = null;
    var nar_name: ?[]const u8 = null;
    // (Not a cell, `addr_taken`: a closure shares it, and its reads go
    // through it, converted to what the monomorphizer types them.)
    const cell = (if (static_none.dynIsinstance(s.cond)) |n| self.addr_taken.contains(n.name) and !self.isCaptured(n.name) else false);
    if (!cell) if (static_none.dynIsinstance(s.cond)) |n| if (!static_none.bodyAssigns(s.then_body, n.name)) if (scope.lookup(n.name)) |vt| if (vt.kind == .dynamic) {
        if (try dynNarrowType(self, n.cls)) |nty| {
            const fresh = try self.freshName(n.name);
            try self.writeIndent();
            try self.w("const {s} = __zy_dyn_as({s}, {s});\n", .{ fresh, try types.zigTypeName(self.arena, nty), try self.sanitizeIdent(n.name) });
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{fresh});
            nar_prev = self.name_alias.get(n.name);
            nar_name = n.name;
            try self.name_alias.put(n.name, fresh);
            try then_scope.put(n.name, nty);
        }
    };
    try openMoveFlags(self, s.then_body, scope);
    try emitBlock(self, s.then_body, &then_scope);
    if (nar_name) |nm| {
        if (nar_prev) |p| try self.name_alias.put(nm, p) else _ = self.name_alias.remove(nm);
    }
    // Lo que nace dentro de la rama y no sale de ella muere al cerrar
    // la llave: la misma liberación que al final de una vuelta de
    // bucle, aplicada a cualquier bloque. Es lo que suelta el HTML que
    // una app regenera dentro de un `if hay_cambios:`.
    try emitBlockLocalFrees(self, s.then_body, scope);
    if (nt) |t| {
        if (!t.true_means_none) unnarrow(self, t.name, had_then);
    }
    if (mt) |t| unnarrow(self, t.key, mhad_then);
    self.indent -= 1;
    try self.writeIndent();
    if (s.else_body) |eb| {
        try self.ws("} else {\n");
        self.indent += 1;
        var had_else = false;
        if (nt) |t| {
            if (t.true_means_none) had_else = try narrowNonNone(self, t.name);
        }
        var mhad_else = true;
        if (mt) |t| if (t.true_means_none) {
            mhad_else = try narrowNonNone(self, t.key);
        };
        var else_scope = Scope.initChild(self.arena, scope);
        try openMoveFlags(self, eb, scope);
        try emitBlock(self, eb, &else_scope);
        try emitBlockLocalFrees(self, eb, scope);
        if (nt) |t| {
            if (t.true_means_none) unnarrow(self, t.name, had_else);
        }
        if (mt) |t| unnarrow(self, t.key, mhad_else);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
    } else {
        try self.ws("}\n");
    }
    // Si la rama que dice "es None" no cae al final (`return`, `raise`,
    // `continue`, `break`), lo que siga ya sabe que no es None. Es el
    // idioma de la guarda temprana, el más común con opcionales.
    if (nt) |t| {
        const guard_body = if (t.true_means_none) s.then_body else (s.else_body orelse &[_]*Node{});
        if (blockAlwaysExits(guard_body)) try self.narrowed.put(t.name, {});
    }
    // Las cadenas que asignan todas las ramas se sueltan al salir de la
    // función: el `defer` va justo después del `if`, cuando ya tienen
    // valor por cualquier camino.
    if (self.block_depth <= 1) {
        if (self.fn_branch_frees.get(node)) |names| {
            for (names) |nm| {
                try self.writeIndent();
                try self.w("defer __zy_free_value({s});\n", .{try self.sanitizeIdent(nm)});
            }
        }
    }
}


/// `obj.attr is None` / `is not None` (or its `not`): the key
/// `"obj.attr"` the narrowing set keeps for the field.
fn memberNoneKey(self: *Codegen, cond: *Node) CodegenError!?struct { key: []const u8, true_means_none: bool } {
    if (cond.kind == .unary_op and cond.data.unary_op.op == .not) {
        const inner = (try memberNoneKey(self, cond.data.unary_op.operand)) orelse return null;
        return .{ .key = inner.key, .true_means_none = !inner.true_means_none };
    }
    if (cond.kind != .binary_op) return null;
    const b = cond.data.binary_op;
    if (b.op != .is and b.op != .is_not) return null;
    const mem = if (b.right.kind == .none_literal) b.left else if (b.left.kind == .none_literal) b.right else return null;
    if (mem.kind != .member or mem.data.member.target.kind != .identifier) return null;
    const key = try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ mem.data.member.target.data.identifier.name, mem.data.member.name });
    return .{ .key = key, .true_means_none = b.op == .is };
}

/// `.while_stmt` in `emitStmtImpl`.
pub fn emitWhileStmt(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    // `while ... else`: the else body runs iff the loop exits normally
    // (no `break`). Wrap with a `broke` flag and re-emit without the
    // else so the normal single-path lowering below is reused.
    if (node.data.while_stmt.orelse_body) |ob| {
        try emitLoopElseWrapper(self, node, ob, scope);
        return;
    }
    if (!self.no_counted_while) {
        if (try emitCountedWhile(self, node, scope)) return;
    }
    // Adopt any pending loop-else flag for this loop's body; nested
    // loops will clear it for their own bodies.
    const saved_broke_w = self.cur_loop_broke;
    self.cur_loop_broke = self.pending_loop_broke;
    self.pending_loop_broke = null;
    defer self.cur_loop_broke = saved_broke_w;
    const s = node.data.while_stmt;
    // Walrus in the condition: declare the target before the loop so
    // the condition (re-evaluated each iteration) can assign it.
    try emitWalrusDecls(self, s.cond, scope);
    try self.writeIndent();
    try self.ws("while (");
    // `while 1:` is an endless loop: written as such, Zig knows that a
    // function ending in it does not fall off its end.
    const always = (s.cond.kind == .int_literal and s.cond.data.int_literal.value != 0) or
        (s.cond.kind == .bool_literal and s.cond.data.bool_literal.value);
    if (always) try self.ws("true") else try self.emitTruthy(s.cond, scope);
    // A condition that can raise is tested again after each turn: the line
    // the traceback names is the `while`'s again (the body set its own).
    if (!always and self.cur_has_frame and @import("raise_reach.zig").condCanRaise(s.cond)) {
        try self.ws(") : (");
        try self.writeAtExpr(node.line);
        try self.ws(") {\n");
    } else
        try self.ws(") {\n");
    self.indent += 1;
    // `while n is not None:` demuestra dentro del cuerpo que no lo es.
    // Una reasignación dentro (`n = n.sig`) lo deshace, que es lo que
    // hace `emitStmt` al asignar.
    var had_w = false;
    var narrowed_w: ?[]const u8 = null;
    if (noneTest(s.cond)) |t| {
        if (!t.true_means_none) {
            had_w = try narrowNonNone(self, t.name);
            narrowed_w = t.name;
        }
    }
    var inner = Scope.initChild(self.arena, scope);
    try emitGilTick(self);
    try emitBlock(self, s.body, &inner);
    if (narrowed_w) |nm| unnarrow(self, nm, had_w);
    try emitLoopLocalFrees(self, s.body, scope);
    self.indent -= 1;
    try self.writeIndent();
    try self.ws("}\n");
}


/// `.expr_stmt` in `emitStmtImpl`.
pub fn emitExprStmt(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    if (self.main_call_stmt == node) return self.emitMainInvoke(node.line);
    const e = node.data.expr_stmt.expr;
    try emitWalrusDecls(self, e, scope);
    // delattr(obj, name): a field (recorded as gone) or an attribute of
    // the object's own (`__ZyXattr`); AttributeError when it is not there.
    if (e.kind == .call and e.data.call.callee.kind == .identifier and
        std.mem.eql(u8, e.data.call.callee.data.identifier.name, "delattr") and
        e.data.call.args.len >= 2 and
        !self.m.classes.contains("delattr") and scope.lookup("delattr") == null)
    {
        const wrap = try exceptions.raiseWrap(self);
        try self.writeIndent();
        try self.w("_ = {s}__zy_delattr(", .{wrap.prefix});
        try self.emitExpr(e.data.call.args[0], scope);
        try self.ws(", ");
        try self.emitExpr(e.data.call.args[1], scope);
        try self.w("){s};\n", .{wrap.suffix});
        return;
    }
    // A bare name (`LC_MESSAGES` probing that it is bound): nothing to run.
    if (e.kind == .identifier and (scope.has(e.data.identifier.name) or self.m.module_names.contains(e.data.identifier.name))) return;
    try self.writeIndent();
    // The value discarded, a call's too: Zig discards a void value (and an
    // error union of one, a labeled block, `noreturn`), so the type the
    // monomorphizer gave the call need not be right about it (a bound method
    // held in a field, `self._parse()` with `_parse = gen.__next__`, gives
    // the generator's value).
    try self.ws("_ = ");
    try self.emitExpr(e, scope);
    try self.ws(";\n");
}


/// Emit a `for`/`while` loop that has an `else:` clause. The else body runs iff
/// the loop completes without executing a `break`. We declare a `broke` flag,
/// re-emit the loop without its else (so the existing single-path lowering is
/// reused) with `cur_loop_broke` pointing at the flag (so `break` sets it), and
/// then run the else body guarded by `if (!broke)`.
pub fn emitLoopElseWrapper(self: *Codegen, node: *Node, orelse_body: []*Node, scope: *Scope) CodegenError!void {
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    const flag = try std.fmt.allocPrint(self.arena, "__broke_{d}", .{n});

    try self.writeIndent();
    try self.ws("{\n");
    self.indent += 1;
    try self.writeIndent();
    try self.w("var {s}: bool = false;\n", .{flag});
    try self.writeIndent();
    try self.w("_ = &{s};\n", .{flag});

    // Re-emit the loop with the else stripped. Hand the flag to the next loop
    // lowering via `pending_loop_broke`; that loop adopts it for its body so its
    // `break`s set the flag, while nested loops clear it for their own bodies.
    var stripped = node.*;
    switch (stripped.data) {
        .while_stmt => |*w| w.orelse_body = null,
        .for_stmt => |*f| f.orelse_body = null,
        else => {},
    }
    self.pending_loop_broke = flag;
    try emitStmt(self, &stripped, scope);

    // else body: runs only when the loop was not broken out of.
    try self.writeIndent();
    try self.w("if (!{s}) {{\n", .{flag});
    self.indent += 1;
    var es = Scope.initChild(self.arena, scope);
    try emitBlock(self, orelse_body, &es);
    self.indent -= 1;
    try self.writeIndent();
    try self.ws("}\n");

    self.indent -= 1;
    try self.writeIndent();
    try self.ws("}\n");
}


/// El punto de cesión del GIL en cada vuelta de un bucle: un `defer` al
/// principio del cuerpo, que corre al terminar la vuelta por donde termine
/// (también por `continue` o `break`).
///
/// Sin él, un hilo metido en un bucle de CPU no soltaría nunca el GIL y los
/// demás no avanzarían: es lo mismo que hace Python con su intervalo de
/// cambio. Solo se emite en un programa que importe `threading`; en los demás
/// no aparece ni la llamada.
pub fn emitGilTick(self: *Codegen) CodegenError!void {
    if (!self.uses_threading and !self.uses_mp_threads) return;
    try self.writeIndent();
    try self.ws("defer __zy_gil_tick_maybe();\n");
}
