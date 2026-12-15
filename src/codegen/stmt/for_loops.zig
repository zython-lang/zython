//! `for` statements: lists, dicts (`for k in d`), iterators, generators,
//! files, objects with `__iter__`, and lists rewritten as ranges.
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
const dynNarrowType = @import("none_narrowing.zig").dynNarrowType;
const narrowNonNone = @import("none_narrowing.zig").narrowNonNone;
const unnarrow = @import("none_narrowing.zig").unnarrow;
const emitGilTick = @import("control_flow.zig").emitGilTick;
const fieldTypeOf = @import("assign.zig").fieldTypeOf;
const repeatOfOne = @import("assign.zig").repeatOfOne;
const allSlotted = @import("assign.zig").allSlotted;

/// `.for_stmt` in `emitStmtImpl`.
/// A bound of `static_range`: a number, or a `Static` parameter by name.
fn emitStaticInt(self: *Codegen, n: *Node, scope: *Scope) CodegenError!void {
    if (n.kind == .int_literal) return self.w("{d}", .{n.data.int_literal.value});
    try self.ws("@as(usize, @intCast(");
    try self.emitExpr(n, scope);
    try self.ws("))");
}

pub fn emitForStmt(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    // `for a, b in xs` (`a = __unpack_for[0]`...): how many names.
    if (std.mem.startsWith(u8, node.data.for_stmt.var_name, "__unpack_for")) {
        var n: usize = 0;
        for (node.data.for_stmt.body) |st| {
            if (st.kind != .assign) break;
            const v = st.data.assign.value;
            if (v.kind != .index or v.data.index.target.kind != .identifier or v.data.index.index.kind != .int_literal) break;
            if (!std.mem.eql(u8, v.data.index.target.data.identifier.name, node.data.for_stmt.var_name)) break;
            n = @max(n, @as(usize, @intCast(v.data.index.index.data.int_literal.value)) + 1);
        }
        try self.unpack_counts.put(self.arena, node.data.for_stmt.var_name, n);
    }
    // `j = ...` earlier and then `for j in it:`: a loop capture can't reuse
    // the name (Zig forbids shadowing), so the capture gets its own name and
    // the body reads it through an alias (`loopCaptureName`).
    const loop_vn = node.data.for_stmt.var_name;
    const saved_shadow = self.loop_capture_shadows;
    self.loop_capture_shadows = loop_vn.len > 0 and (scope.lookup(loop_vn) != null or (self.zig_globals != null and self.zig_globals.?.contains(loop_vn)));
    const prev_alias = self.name_alias.get(loop_vn);
    defer {
        self.loop_capture_shadows = saved_shadow;
        if (prev_alias) |pa| self.name_alias.put(loop_vn, pa) catch {} else _ = self.name_alias.remove(loop_vn);
    }
    if (self.typeOf(node.data.for_stmt.iter)) |it| if (it.kind == .instance and self.m.classes.contains(it.class_name) and
        self.m.classMethod(it.class_name, "__iter__") == null and self.m.classMethod(it.class_name, "__getitem__") == null)
    {
        try self.writeIndent();
        try self.w("if (true) {{ __zy_raise(__ZY_TYPE_ERROR, \"'{s}' object is not iterable\") catch {{}}; {s} }}\n", .{ ast.displayName(it.class_name), try @import("../asyncio.zig").failStmt(self) });
        return;
    };
    // A value that does not iterate (`for x in 5`, `for x in None`).
    if (self.typeOf(node.data.for_stmt.iter)) |it| if (switch (it.kind) {
        .none, .int, .float, .bool, .func, .closure, .closure_union, .bound => true,
        // `object()`: nothing to iterate.
        .instance => !it.is_class_ref and std.mem.eql(u8, it.class_name, "__ZyObject"),
        else => false,
    }) {
        // (The value is computed first.)
        try self.writeIndent();
        try self.ws(if (node.data.for_stmt.iter.kind == .identifier) "_ = &" else "_ = ");
        try self.emitExpr(node.data.for_stmt.iter, scope);
        try self.ws(";\n");
        try self.writeIndent();
        try self.w("if (true) {{ __zy_raise(__ZY_TYPE_ERROR, \"'{s}' object is not iterable\") catch {{}}; {s} }}\n", .{ @import("../../mono/types_resolve/expr_operators.zig").pyTypeName(it), try @import("../asyncio.zig").failStmt(self) });
        return;
    };
    // `for i in static_range(n)` (`zython.lowlevel`): unrolled when
    // compiling (`inline for`); `n` is a number or a `Static` parameter.
    if (node.data.for_stmt.iter.kind == .call and node.data.for_stmt.iter.data.call.callee.kind == .identifier and
        std.mem.eql(u8, node.data.for_stmt.iter.data.call.callee.data.identifier.name, "__zy_zython_lowlevel_static_range"))
    {
        const c = node.data.for_stmt.iter.data.call;
        const n = self.tmp_counter;
        self.tmp_counter += 1;
        try self.writeIndent();
        try self.ws("inline for (");
        if (c.args.len >= 2) try emitStaticInt(self, c.args[0], scope) else try self.ws("0");
        try self.ws("..");
        try emitStaticInt(self, c.args[if (c.args.len >= 2) 1 else 0], scope);
        try self.w(") |__zy_si{d}| {{\n", .{n});
        self.indent += 1;
        const vn = node.data.for_stmt.var_name;
        const fresh = try self.freshName(vn);
        try self.name_alias.put(vn, fresh);
        const vt = self.typeOf(node.data.for_stmt.iter) orelse try self.store.mkInt(64, true);
        const et = if (vt.kind == .list and vt.elem != null) vt.elem.? else try self.store.mkInt(64, true);
        try self.writeIndent();
        if (et.kind == .int and et.int.boxed)
            try self.w("const {s} = ZyInt.fromI64(@intCast(__zy_si{d})); _ = &{s};\n", .{ fresh, n, fresh })
        else
            try self.w("const {s}: {s} = @intCast(__zy_si{d}); _ = &{s};\n", .{ fresh, try types.zigTypeName(self.arena, et), n, fresh });
        var body_scope = Scope.initChild(self.arena, scope);
        try body_scope.put(vn, et);
        try self.emitBlock(node.data.for_stmt.body, &body_scope);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        return;
    }
    if (node.data.for_stmt.orelse_body) |ob| {
        try emitLoopElseWrapper(self, node, ob, scope);
        return;
    }
    // Vueltas independientes: SIMD + núcleos, con el bucle original
    // como vuelta atrás (spmd.zig).
    if (spmd.plan(self, node, scope)) |p| {
        try spmd.emit(self, node, p, scope);
        return;
    }
    // `for p in puntos: p.paso(dt)`: cada objeto en un núcleo
    // (par_obj.zig).
    if (try par_obj.tryEmit(self, node, scope)) return;
    // `for x in xs` sobre una lista de números: la misma forma
    // SPMD que `for i in range(len(xs))`.
    if (!self.spmd_done.contains(node)) if (try listForAsRange(self, node)) |syn| {
        spmd.alt_loop = node;
        const pl = spmd.plan(self, syn, scope);
        spmd.alt_loop = null;
        if (pl) |p| {
            p.fallback = node;
            try spmd.emit(self, syn, p, scope);
            return;
        }
    };
    const saved_broke_f = self.cur_loop_broke;
    self.cur_loop_broke = self.pending_loop_broke;
    self.pending_loop_broke = null;
    defer self.cur_loop_broke = saved_broke_f;
    const s = node.data.for_stmt;
    var inner = Scope.initChild(self.arena, scope);

    if (s.iter.kind == .call and s.iter.data.call.callee.kind == .identifier and
        std.mem.eql(u8, s.iter.data.call.callee.data.identifier.name, "range"))
    {
        return emitRangeFor(self, s, scope);
    }

    // `for d in split(raw, ";")`: el contenedor recién construido que
    // se recorre no tiene nombre, así que nadie lo soltaba. Se guarda
    // en una constante que se suelta al salir del bloque (cualquier
    // salida: `break`, `return`). Solo el almacenamiento, nunca los
    // elementos: un `d` que el cuerpo guarde en otro sitio sigue vivo.
    // `for p in xs[k:]` con un cuerpo que no nombra `xs`: nadie puede
    // cambiar la lista mientras se recorre, así que la copia que hace
    // Python no se nota; se recorre el mismo almacenamiento desde `k`
    // (`viewFrom`: solo una cabecera nueva, no 200 000 punteros).
    if (s.iter.kind == .slice and s.iter.data.slice.target.kind == .identifier and
        s.iter.data.slice.upper == null and s.iter.data.slice.step == null)
    {
        const sl = s.iter.data.slice;
        const tty = self.typeOf(sl.target);
        if (tty != null and tty.?.kind == .list and self.cur_body.len > 0 and
            noAliasUses(self.cur_body, sl.target.data.identifier.name) and
            !self.blockUsesName(s.body, sl.target.data.identifier.name) and
            (s.orelse_body == null or !self.blockUsesName(s.orelse_body.?, sl.target.data.identifier.name)))
        {
            const id = self.tmp_counter;
            self.tmp_counter += 1;
            const nm = try std.fmt.allocPrint(self.arena, "__itv{d}", .{id});
            // La vista de una lista de enteros nativos también lo es.
            if (self.isNativeIntList(sl.target.data.identifier.name)) try self.native_int_lists.?.put(nm, {});
            try self.writeIndent();
            try self.ws("{\n");
            self.indent += 1;
            try self.writeIndent();
            try self.w("const {s} = ", .{nm});
            try self.emitExpr(sl.target, scope);
            try self.ws(".viewFrom(");
            if (sl.lower) |lo| try self.emitAsI64(lo, scope) else try self.ws("0");
            try self.ws(");\n");
            const saved_iter = s.iter.*;
            s.iter.* = .{ .kind = .identifier, .line = saved_iter.line, .col = saved_iter.col, .type_id = sl.target.type_id, .data = .{ .identifier = .{ .name = nm } } };
            defer s.iter.* = saved_iter;
            // (The same loop again: its `break`s still set the flag of its
            // `else`, `emitLoopElseWrapper`.)
            self.pending_loop_broke = self.cur_loop_broke;
            try emitStmt(self, node, scope);
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("}\n");
            return;
        }
    }
    if (s.iter.kind != .identifier and freshContainer(self, s.iter, self.typeOf(s.iter))) {
        const id = self.tmp_counter;
        self.tmp_counter += 1;
        const nm = try std.fmt.allocPrint(self.arena, "__it{d}", .{id});
        // El corte de una lista de enteros nativos también lo es.
        if (s.iter.kind == .slice and self.nodeIsNativeIntList(s.iter.data.slice.target))
            try self.native_int_lists.?.put(nm, {});
        try self.writeIndent();
        try self.ws("{\n");
        self.indent += 1;
        try self.writeIndent();
        try self.w("const {s} = ", .{nm});
        try self.emitExpr(s.iter, scope);
        try self.ws(";\n");
        try self.writeIndent();
        try self.w("defer __zy_free_value({s});\n", .{nm});
        const saved_iter = s.iter.*;
        s.iter.* = .{ .kind = .identifier, .line = saved_iter.line, .col = saved_iter.col, .type_id = saved_iter.type_id, .data = .{ .identifier = .{ .name = nm } } };
        defer s.iter.* = saved_iter;
        self.pending_loop_broke = self.cur_loop_broke;
        try emitStmt(self, node, scope);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        return;
    }

    // `for k, v in d.items()` / `for k in d.keys()` / `for v in d.values()`.
    // The parser desugars tuple targets into `__unpack_for` indexing;
    // detect dict iteration here and emit a direct ZyDict walk.
    if (try tryEmitDictIterFor(self, s, scope, &inner)) return;

    const iter_ty = self.typeOf(s.iter);

    // `for línea in fh`: leer hasta que `readline` devuelva "" (fin de
    // fichero), con el salto de línea incluido, como en Python.
    const file_iter_bin = iter_ty != null and iter_ty.?.kind == .instance and
        std.mem.eql(u8, iter_ty.?.class_name, "__ZyFileB");
    if (iter_ty != null and iter_ty.?.kind == .instance and
        (std.mem.eql(u8, iter_ty.?.class_name, "__ZyFile") or file_iter_bin))
    {
        const fid = self.tmp_counter;
        self.tmp_counter += 1;
        try self.writeIndent();
        try self.ws("{\n");
        self.indent += 1;
        try self.writeIndent();
        try self.w("const __fh{d} = ", .{fid});
        try self.emitExpr(s.iter, scope);
        try self.ws(";\n");
        try self.writeIndent();
        try self.ws("while (true) {\n");
        self.indent += 1;
        try self.writeIndent();
        const declare = !scope.has(s.var_name);
        try self.w("{s}{s} = {s}(__fh{d});\n", .{ if (declare) "const " else "", try self.sanitizeIdent(s.var_name), if (file_iter_bin) "__zy_fileb_readline" else "__zy_file_readline", fid });
        try self.writeIndent();
        try self.w("if ({s}{s}.len == 0) break;\n", .{ try self.sanitizeIdent(s.var_name), if (file_iter_bin) ".data" else "" });
        try inner.put(s.var_name, if (file_iter_bin) try self.store.mkBytes() else try self.store.mkString());
        if (!self.blockUsesName(s.body, s.var_name)) {
            try self.writeIndent();
            try self.w("_ = {s};\n", .{try self.sanitizeIdent(s.var_name)});
        }
        try emitGilTick(self);
        try emitBlock(self, s.body, &inner);
        try emitLoopLocalFrees(self, s.body, scope);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        return;
    }

    // Una lista a la que nunca se añadió nada con tipo (`self.puntos =
    // []` en una clase cuyo método `agregar` no se llama) está vacía:
    // el bucle no se ejecuta, y su cuerpo no se puede tipar.
    if (iter_ty) |it| if (it.kind == .list and (it.elem == null or it.elem.?.kind == .unknown) and it.fixed_len == null and s.orelse_body == null) {
        // Nombrarla sin evaluarla (un `_ = x` de un parámetro que se usa
        // en otro sitio es un error de Zig).
        try self.writeIndent();
        try self.ws("_ = @TypeOf(");
        try self.emitExpr(s.iter, scope);
        try self.ws(");\n");
        return;
    };
    // `for fila in a` sobre un ndarray: sus filas (vistas) o, en un
    // vector, sus elementos.
    if (iter_ty != null and arrmod.ndOf(iter_ty.?) != null and s.orelse_body == null) {
        const nid = self.tmp_counter;
        self.tmp_counter += 1;
        try self.writeIndent();
        try self.ws("{\n");
        self.indent += 1;
        try self.writeIndent();
        try self.w("const __nd{d} = ", .{nid});
        try self.emitExpr(s.iter, scope);
        try self.ws(";\n");
        try self.writeIndent();
        try self.w("for (0..@as(usize, @intCast(__zy_arr_len(__nd{d}).toI64()))) |__ndi{d}| {{\n", .{ nid, nid });
        self.indent += 1;
        try self.writeIndent();
        const declare = !scope.has(s.var_name);
        try self.w("{s}{s} = __zy_arr_get(__nd{d}, .{{@as(i64, @intCast(__ndi{d}))}});\n", .{ if (declare) "const " else "", try self.sanitizeIdent(s.var_name), nid, nid });
        try inner.put(s.var_name, (try arrmod.iterType(self.store, iter_ty.?)).?);
        if (!self.blockUsesName(s.body, s.var_name)) {
            try self.writeIndent();
            try self.w("_ = {s};\n", .{try self.sanitizeIdent(s.var_name)});
        }
        try emitGilTick(self);
        try emitBlock(self, s.body, &inner);
        try emitLoopLocalFrees(self, s.body, scope);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        return;
    }

    // Consuming a generator: drive it with its `next()` method.
    // `for x in g(): body` -> `{ var __it = g(); while (__it.next()) |x| { body } }`.
    if (iter_ty != null and iter_ty.?.kind == .generator) {
        const it_name = try std.fmt.allocPrint(self.arena, "__it_{s}", .{s.var_name});
        try self.writeIndent();
        try self.ws("{\n");
        self.indent += 1;
        try self.writeIndent();
        try self.w("var {s} = ", .{it_name});
        try self.emitExpr(s.iter, scope);
        try self.ws(";\n");
        // A generator the loop alone holds (`for x in g():`) is gone when
        // the loop ends: one left early (`break`, `return`, an exception)
        // is closed then, its `finally` run, as CPython does when nothing
        // else holds it. (One that ran to its end: nothing to do.)
        if (s.iter.kind == .call and iter_ty.?.gen_id != types.TypeStore.iter_gen_id) {
            try self.writeIndent();
            try self.w("defer {s}.close();\n", .{it_name});
        }
        try self.writeIndent();
        if (exceptions.genRaises(self, iter_ty)) {
            // El cuerpo del generador lanza: la excepción sale de `next`.
            const wr = try exceptions.raiseWrap(self);
            try self.w("while ({s}{s}.next(){s}) |{s}| {{\n", .{ wr.prefix, it_name, wr.suffix, try loopCaptureName(self, s) });
            try emitLoopRebind(self, s);
        } else {
            try self.w("while ({s}.next()) |{s}| {{\n", .{ it_name, try loopCaptureName(self, s) });
            try emitLoopRebind(self, s);
        }
        self.indent += 1;
        try inner.put(s.var_name, iter_ty.?.elem.?);
        if (!self.blockUsesName(s.body, s.var_name)) {
            try self.writeIndent();
            try self.w("_ = {s};\n", .{try self.sanitizeIdent(s.var_name)});
        }
        try emitGilTick(self);
        try emitBlock(self, s.body, &inner);
        try emitLoopLocalFrees(self, s.body, scope);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        return;
    }

    // Iterator protocol: `for x in obj:` where `obj` is an instance
    // with `__iter__`. We call `Class___iter__(&obj)` to obtain the
    // iterator, then drive it with `IterClass___next__(&it)`, which
    // returns `?T` (null signals StopIteration; `return None` in the
    // user's `__next__` lowers to `return null`).
    if (iter_ty != null and iter_ty.?.kind == .instance and
        self.m.classMethod(iter_ty.?.class_name, "__iter__") != null)
    {
        const obj_class = iter_ty.?.class_name;
        // Resolve the iterator class from __iter__'s specialized return
        // type; default to the object's own class (the common `return self`).
        var iter_class: []const u8 = obj_class;
        var iter_raises = false;
        for (self.m.methods.items) |mi| {
            if (std.mem.eql(u8, mi.class_name, obj_class) and
                std.mem.eql(u8, mi.method_name, "__iter__"))
            {
                if (mi.ret.kind == .instance) iter_class = mi.ret.class_name;
                iter_raises = exceptions.methodRaises(self, mi.mangled_name);
                break;
            }
        }
        // Element type = __next__'s specialized return type. Also note
        // whether __next__ can raise: a Python iterator commonly stops
        // by `raise StopIteration` (rather than `return None`), in which
        // case the generated `__next__` returns `error!?T` and the loop
        // must catch StopIteration to terminate (and re-propagate any
        // other exception).
        var elem_ty: *Type = try self.store.mkUnknown();
        var next_raises = false;
        for (self.m.methods.items) |mi| {
            if (std.mem.eql(u8, mi.class_name, iter_class) and
                std.mem.eql(u8, mi.method_name, "__next__"))
            {
                elem_ty = mi.ret;
                next_raises = exceptions.methodRaises(self, mi.mangled_name);
                break;
            }
        }
        const it_name = try std.fmt.allocPrint(self.arena, "__it_{s}", .{s.var_name});
        try self.writeIndent();
        try self.ws("{\n");
        self.indent += 1;
        try self.writeIndent();
        // (What `__iter__` raises goes where any raise from here goes.)
        const irw: exceptions.RaiseWrap = if (iter_raises) try exceptions.raiseWrap(self) else .{};
        try self.w("const {s} = {s}{s}___iter__(", .{ it_name, irw.prefix, obj_class });
        try self.emitExpr(s.iter, scope);
        try self.w("){s};\n", .{irw.suffix});
        try inner.put(s.var_name, elem_ty);
        if (next_raises) {
            // `__next__` returns `error!?T`. Drive it through a helper
            // capture: catch StopIteration to break, re-raise others,
            // and break on a `null` payload (explicit `return None`).
            const step_name = try std.fmt.allocPrint(self.arena, "__step_{s}", .{s.var_name});
            try self.writeIndent();
            try self.ws("while (true) {\n");
            self.indent += 1;
            try self.writeIndent();
            const propagates = self.cur_try_label == null and !self.raise_fatal and self.cur_can_raise;
            try self.w("const {s} = {s}___next__({s}) catch {s}{{\n", .{ step_name, iter_class, it_name, if (propagates) "|__e| " else "" });
            self.indent += 1;
            try self.writeIndent();
            try self.ws("if (__zy_exc_isa(__zy_exc.type_id, __ZY_STOP_ITERATION)) break;\n");
            try self.writeIndent();
            // Any other exception goes where any raise goes from here: the
            // handler of the `try` around, up, or the end of the program.
            if (self.cur_try_label) |label| {
                try self.w("{s} = true; {s} = __zy_exc.type_id; break :{s};\n", .{ self.cur_try_flag.?, self.cur_try_id.?, label });
            } else if (!propagates) {
                try self.ws("__zy_unhandled();\n");
            } else try self.ws("return __e;\n");
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("};\n");
            try self.writeIndent();
            if (self.loop_capture_shadows) {
                // The name already lives outside the loop: it takes each
                // value (and keeps the last one, as in Python); the body
                // reads a fresh binding of the item's own type.
                const fresh = try std.fmt.allocPrint(self.arena, "{s}__lc{d}", .{ s.var_name, self.tmp_counter });
                self.tmp_counter += 1;
                const outer = try self.sanitizeIdent(s.var_name);
                try self.w("{s} {s} = {s} orelse break;\n", .{ if (Codegen.paramRebound(s.body, s.var_name)) "var" else "const", fresh, step_name });
                try self.writeIndent();
                try self.w("{s} = __zy_conv_as(@TypeOf({s}), {s});\n", .{ outer, outer, fresh });
                try self.writeIndent();
                try self.w("_ = &{s};\n", .{fresh});
                try self.name_alias.put(s.var_name, fresh);
            } else try self.w("{s} {s} = {s} orelse break;\n", .{ if (Codegen.paramRebound(s.body, s.var_name)) "var" else "const", try self.sanitizeIdent(s.var_name), step_name });
            if (!self.loop_capture_shadows and !self.blockUsesName(s.body, s.var_name)) {
                try self.writeIndent();
                try self.w("_ = {s};\n", .{try self.sanitizeIdent(s.var_name)});
            }
            try emitGilTick(self);
            try emitBlock(self, s.body, &inner);
            try emitLoopLocalFrees(self, s.body, scope);
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("}\n");
        } else {
            try self.writeIndent();
            try self.w("while ({s}___next__({s})) |{s}| {{\n", .{ iter_class, it_name, try loopCaptureName(self, s) });
            try emitLoopRebind(self, s);
            self.indent += 1;
            if (!self.blockUsesName(s.body, s.var_name)) {
                try self.writeIndent();
                try self.w("_ = {s};\n", .{try self.sanitizeIdent(s.var_name)});
            }
            try emitGilTick(self);
            try emitBlock(self, s.body, &inner);
            try emitLoopLocalFrees(self, s.body, scope);
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("}\n");
        }
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        return;
    }

    // String iteration: Python yields a 1-char string per code unit.
    // Iterate the bytes by index and bind `var_name` to a 1-byte slice
    // (`s[i..i+1]`), so the loop variable is a string, not a `u8`.
    if (iter_ty != null and iter_ty.?.kind == .string) {
        const src = try std.fmt.allocPrint(self.arena, "__sit_{s}", .{s.var_name});
        try self.writeIndent();
        try self.ws("{\n");
        self.indent += 1;
        try self.writeIndent();
        try self.w("const {s} = ", .{src});
        try self.emitExpr(s.iter, scope);
        try self.ws(";\n");
        // Avanza de carácter en carácter, no de byte en byte: en
        // Python `for c in "añejo"` da cinco vueltas, no seis.
        const vn = try self.sanitizeIdent(s.var_name);
        try self.writeIndent();
        try self.w("var __ci_{s}: usize = 0;\n", .{vn});
        try self.writeIndent();
        try self.w("var __cs_{s}: usize = 0;\n", .{vn});
        try self.writeIndent();
        try self.w("while (__ci_{s} < {s}.len) : (__ci_{s} += __cs_{s}) {{\n", .{ vn, src, vn, vn });
        self.indent += 1;
        try self.writeIndent();
        try self.w("const __cb_{s} = {s}[__ci_{s}];\n", .{ vn, src, vn });
        try self.writeIndent();
        try self.w("__cs_{s} = if (__cb_{s} < 0x80) 1 else __zy_utf8_size(__cb_{s});\n", .{ vn, vn, vn });
        try inner.put(s.var_name, try self.store.mkString());
        if (self.blockUsesName(s.body, s.var_name)) {
            // The name already holds a value of the function: bind a fresh one.
            var bn = vn;
            if (self.loop_capture_shadows) {
                bn = try std.fmt.allocPrint(self.arena, "{s}__lc{d}", .{ s.var_name, self.tmp_counter });
                self.tmp_counter += 1;
                try self.name_alias.put(s.var_name, bn);
            }
            try self.writeIndent();
            try self.w("{s} {s}: []const u8 = {s}[__ci_{s} .. __ci_{s} + __cs_{s}];\n", .{ if (Codegen.paramRebound(s.body, s.var_name)) "var" else "const", bn, src, vn, vn, vn });
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{bn});
        }
        try emitGilTick(self);
        try emitBlock(self, s.body, &inner);
        try emitLoopLocalFrees(self, s.body, scope);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        return;
    }

    // Range object iteration: drive its cursor with `next()`.
    if (iter_ty != null and iter_ty.?.kind == .range) {
        const it_name = try std.fmt.allocPrint(self.arena, "__rit_{s}", .{s.var_name});
        try self.writeIndent();
        try self.ws("{\n");
        self.indent += 1;
        try self.writeIndent();
        try self.w("var {s} = (", .{it_name});
        try self.emitExpr(s.iter, scope);
        try self.ws(").iter();\n");
        try self.writeIndent();
        try self.w("while ({s}.next()) |{s}| {{\n", .{ it_name, try loopCaptureName(self, s) });
        try emitLoopRebind(self, s);
        self.indent += 1;
        try inner.put(s.var_name, try self.store.mkInt(64, true));
        if (!self.blockUsesName(s.body, s.var_name)) {
            try self.writeIndent();
            try self.w("_ = {s};\n", .{try self.sanitizeIdent(s.var_name)});
        }
        try emitGilTick(self);
        try emitBlock(self, s.body, &inner);
        try emitLoopLocalFrees(self, s.body, scope);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        return;
    }
    // A tuple whose items all have one type (`for k in ("a", "b")`): a
    // runtime loop over an array of them (`continue`/`break` inside a
    // runtime `if` are not allowed in an inline-for).
    if (iter_ty != null and iter_ty.?.kind == .tuple and iter_ty.?.tuple_elems.len > 0) homog: {
        const t0 = iter_ty.?.tuple_elems[0];
        for (iter_ty.?.tuple_elems) |e| if (!e.eql(t0)) break :homog;
        if (t0.kind == .unknown or t0.kind == .dynamic) break :homog;
        const tn = try types.zigTypeName(self.arena, t0);
        try self.writeIndent();
        try self.w("for (@as([{d}]{s}, ", .{ iter_ty.?.tuple_elems.len, tn });
        try self.emitExpr(s.iter, scope);
        try self.w(")) |{s}| {{\n", .{try loopCaptureName(self, s)});
        try emitLoopRebind(self, s);
        self.indent += 1;
        try inner.put(s.var_name, t0);
        if (!self.blockUsesName(s.body, s.var_name)) {
            try self.writeIndent();
            try self.w("_ = {s};\n", .{try self.sanitizeIdent(s.var_name)});
        }
        try emitBlock(self, s.body, &inner);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        return;
    }
    // Tuple iteration: Zig allows iterating a tuple with an inline-for. The
    // name holds each item as the type of all of them (mono's).
    if (iter_ty != null and iter_ty.?.kind == .tuple) {
        const et = @import("../../mono/types_resolve/stmt_control.zig").tupleItemType(self.m, iter_ty.?) catch return CodegenError.OutOfMemory;
        const etn: ?[]const u8 = if (et.kind == .unknown) null else try self.declTypeName(et, null);
        try self.writeIndent();
        try self.ws("inline for (");
        try self.emitExpr(s.iter, scope);
        if (etn) |tn| {
            const n = self.tmp_counter;
            self.tmp_counter += 1;
            try self.w(") |__ti{d}| {{\n", .{n});
            self.indent += 1;
            try self.writeIndent();
            const is_mod_global = self.zig_globals != null and self.zig_globals.?.contains(s.var_name);
            const orig_nm = try self.sanitizeIdent(s.var_name);
            const bind_nm = if (self.loop_capture_shadows) blk: {
                const fresh = try std.fmt.allocPrint(self.arena, "{s}__lc{d}", .{ s.var_name, n });
                try self.name_alias.put(s.var_name, fresh);
                break :blk fresh;
            } else orig_nm;
            try self.w("{s} {s}: {s} = __zy_conv_as({s}, __ti{d});\n", .{ if (Codegen.paramRebound(s.body, s.var_name)) "var" else "const", bind_nm, tn, tn, n });
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{bind_nm});
            if (self.loop_capture_shadows and is_mod_global) {
                try self.writeIndent();
                try self.w("{s} = __zy_conv_as(@TypeOf({s}), {s});\n", .{ orig_nm, orig_nm, bind_nm });
            }
            try inner.put(s.var_name, et);
            try emitBlock(self, s.body, &inner);
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("}\n");
            return;
        }
        try self.w(") |{s}| {{\n", .{try loopCaptureName(self, s)});
        try emitLoopRebind(self, s);
        self.indent += 1;
        try inner.put(s.var_name, try self.store.mkUnknown());
        if (!self.blockUsesName(s.body, s.var_name)) {
            try self.writeIndent();
            try self.w("_ = {s};\n", .{try self.sanitizeIdent(s.var_name)});
        }
        try emitBlock(self, s.body, &inner);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        return;
    }
    // bytes / bytearray iteration: yield each byte as an int.
    if (iter_ty != null and (iter_ty.?.kind == .bytes or iter_ty.?.kind == .bytearray)) {
        const src = try std.fmt.allocPrint(self.arena, "__bit_{s}", .{s.var_name});
        const is_ba = iter_ty.?.kind == .bytearray;
        try self.writeIndent();
        try self.ws("{\n");
        self.indent += 1;
        try self.writeIndent();
        try self.w("const {s} = ", .{src});
        try self.emitExpr(s.iter, scope);
        if (is_ba) {
            try self.ws(".items.items;\n");
        } else {
            try self.ws(".data;\n");
        }
        try self.writeIndent();
        try self.w("for ({s}) |__bb_{s}| {{\n", .{ src, try self.sanitizeIdent(s.var_name) });
        self.indent += 1;
        // A variable the function already has (bound elsewhere too, so
        // declared before): the loop assigns it, in its type.
        if (scope.lookup(s.var_name)) |vt| {
            try self.writeIndent();
            try self.w("{s} = __zy_conv_as({s}, ZyInt.fromI64(__bb_{s}));\n", .{ try self.sanitizeIdent(s.var_name), try self.declTypeName(vt, null), try self.sanitizeIdent(s.var_name) });
        } else {
            try inner.put(s.var_name, try self.store.mkInt(64, true));
            if (self.blockUsesName(s.body, s.var_name)) {
                try self.writeIndent();
                try self.w("{s} {s} = ZyInt.fromI64(__bb_{s});\n", .{ if (Codegen.paramRebound(s.body, s.var_name)) "var" else "const", try self.sanitizeIdent(s.var_name), try self.sanitizeIdent(s.var_name) });
                try self.writeIndent();
                try self.w("_ = &{s};\n", .{try self.sanitizeIdent(s.var_name)});
            }
        }
        try emitBlock(self, s.body, &inner);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        return;
    }

    const it = iter_ty;
    // Iterating a dict directly yields its keys (Python). Walk the
    // backing entry array, skipping deleted slots, and bind the key.
    // A dict whose key type was never learned is never stored into: it
    // is empty, so the body never runs (the `else:` block does).
    if (it != null and it.?.kind == .dict and (if (it.?.key) |k| k.kind == .unknown else true)) {
        try self.writeIndent();
        try self.ws("_ = &(");
        try self.emitExpr(s.iter, scope);
        try self.ws(");\n");
        // Variables that already exist and that only the dropped body
        // writes (`k = 5; for k in d:` binds `k` through a temporary) are
        // now never written: take their address so Zig accepts the `var`.
        for (s.body) |st| {
            if (st.kind != .assign or st.data.assign.target_node != null) continue;
            const tn = st.data.assign.target;
            if (scope.lookup(tn) == null) continue;
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{try self.sanitizeIdent(tn)});
        }
        if (s.orelse_body) |ob| try emitBlock(self, ob, scope);
        return;
    }
    if (it != null and it.?.kind == .dict) {
        const kt = if (it.?.key) |k| (if (k.kind == .unknown) "ZyInt" else try types.zigTypeName(self.arena, k)) else "ZyInt";
        const ent = try std.fmt.allocPrint(self.arena, "__dent_{d}", .{self.tmp_counter});
        self.tmp_counter += 1;
        try self.writeIndent();
        try self.ws("{\n");
        self.indent += 1;
        try self.writeIndent();
        try self.ws("const __dkit = ");
        try self.emitExpr(s.iter, scope);
        try self.ws(";\n");
        try self.writeIndent();
        try self.w("var __dit_{d} = __dkit.iter();\n", .{self.tmp_counter});
        const dit_id = self.tmp_counter;
        self.tmp_counter += 1;
        try self.writeIndent();
        try self.w("while (__dit_{d}.next()) |{s}| {{\n", .{ dit_id, ent });
        self.indent += 1;
        try inner.put(s.var_name, it.?.key orelse try self.store.mkUnknown());
        // The name already holds a variable of the function (of another
        // type): the loop binds its own, and the function's gets each value.
        const outer_name = try self.sanitizeIdent(s.var_name);
        var bn = outer_name;
        if (self.loop_capture_shadows) {
            bn = try std.fmt.allocPrint(self.arena, "{s}__lc{d}", .{ s.var_name, self.tmp_counter });
            self.tmp_counter += 1;
        }
        try self.writeIndent();
        // `var` when the body rebinds the loop variable (Python allows it).
        try self.w("{s} {s}: {s} = {s}.key;\n", .{ if (Codegen.paramRebound(s.body, s.var_name)) "var" else "const", bn, kt, ent });
        if (self.loop_capture_shadows) {
            try self.writeIndent();
            try self.w("{s} = __zy_conv_as(@TypeOf({s}), {s});\n", .{ outer_name, outer_name, bn });
            try self.name_alias.put(s.var_name, bn);
        }
        if (!self.blockUsesName(s.body, s.var_name)) {
            try self.writeIndent();
            try self.w("_ = {s};\n", .{bn});
        } else {
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{bn});
        }
        try emitBlock(self, s.body, &inner);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        return;
    }

    // A native int list stores raw i64 elements; the loop variable is
    // still a Python int, so bind it boxed (`ZyInt.fromI64`) and every
    // use of it keeps exact semantics.
    const native_elems = self.nodeIsNativeIntList(s.iter);
    if (native_elems and s.orelse_body == null and !Codegen.paramRebound(s.body, s.var_name)) {
        if (try emitNativeListReduction(self, node, scope, &inner)) return;
    }
    // `for i, x in enumerate(xs)`: con el índice, sin la lista de pares.
    if (!native_elems and s.orelse_body == null and scope.lookup(s.var_name) == null and coll.enumerateApplies(self, s.iter)) {
        try self.writeIndent();
        try coll.openEnumerateFor(self, s.iter, try self.sanitizeIdent(s.var_name), scope);
        try self.ws("\n");
        self.indent += 1;
        try inner.put(s.var_name, it.?.elem.?);
        try emitGilTick(self);
        try emitBlock(self, s.body, &inner);
        try emitLoopLocalFrees(self, s.body, scope);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        return;
    }
    try self.writeIndent();
    if (it != null and it.?.kind == .dynamic) {
        // Un valor dinámico decide en ejecución qué recorre (un dict da sus
        // claves, como en Python); un iterador, paso a paso: puede no
        // acabar nunca (`__ZyAnyIter`).
        const ai = self.tmp_counter;
        self.tmp_counter += 1;
        try self.w("var __ai{d} = __zy_any_iter(", .{ai});
        try self.emitExpr(s.iter, scope);
        const rw: exceptions.RaiseWrap = if (self.cur_can_raise or self.cur_try_label != null) try exceptions.raiseWrap(self) else .{ .prefix = "(", .suffix = " catch __zy_unhandled())" };
        try self.w("); while ({s}__ai{d}.next(){s}", .{ rw.prefix, ai, rw.suffix });
    } else {
        try self.ws("for (");
        // A ZyList(T)/ZySet(E) iterable exposes its backing slice via
        // `.slice()`; const locals need @constCast for the method call.
        if (it != null and it.?.kind == .list and it.?.fixed_len != null) {
            // Un array de tamaño fijo se recorre directamente: ya es una
            // secuencia de Zig.
            try self.emitExpr(s.iter, scope);
        } else if (it != null and (it.?.kind == .list or it.?.kind == .set)) {
            try self.ws("@constCast(&");
            try self.emitExpr(s.iter, scope);
            try self.ws(").slice()");
        } else if (it != null and it.?.kind == .dictview) {
            // A view of a dict: what the dict holds now.
            try self.ws("(");
            try self.emitExpr(s.iter, scope);
            try self.ws(").slice()");
        } else {
            try self.emitExpr(s.iter, scope);
        }
    }
    // Si el nombre ya existe en el ámbito, Zig no deja capturarlo otra
    // vez (prohíbe el sombreado). En Python es la misma variable, así
    // que se captura con otro nombre y se le asigna: después del bucle
    // conserva el último elemento, como debe.
    const elem_ty: ?*Type = if (it != null and (it.?.kind == .list or it.?.kind == .set)) it.?.elem else if (it != null and it.?.kind == .dictview) it.?.ret else null;
    const outer_ty = scope.lookup(s.var_name);
    const rebind = outer_ty != null and elem_ty != null and outer_ty.?.eql(elem_ty.?);
    const cap_id = self.tmp_counter;
    self.tmp_counter += 1;
    if (native_elems) {
        try self.w(") |__ne_{s}| {{\n", .{try self.sanitizeIdent(s.var_name)});
        self.indent += 1;
        try self.writeIndent();
        if (rebind) {
            try self.w("{s} = ZyInt.fromI64(__ne_{s});\n", .{ try self.sanitizeIdent(s.var_name), try self.sanitizeIdent(s.var_name) });
        } else {
            try self.w("const {s} = ZyInt.fromI64(__ne_{s});\n", .{ try self.sanitizeIdent(s.var_name), try self.sanitizeIdent(s.var_name) });
        }
    } else if (rebind) {
        try self.w(") |__cap{d}| {{\n", .{cap_id});
        self.indent += 1;
        try self.writeIndent();
        try self.w("{s} = __cap{d};\n", .{ try self.sanitizeIdent(s.var_name), cap_id });
    } else {
        try self.w(") |{s}| {{\n", .{try loopCaptureName(self, s)});
        try emitLoopRebind(self, s);
        self.indent += 1;
    }
    if (it != null and (it.?.kind == .list or it.?.kind == .set) and it.?.elem != null) {
        try inner.put(s.var_name, it.?.elem.?);
    } else if (it != null and it.?.kind == .dynamic) {
        // (Each item of a dynamic value is one: `__ZyAnyIter` gives `ZyAny`.)
        try inner.put(s.var_name, try self.store.mkDynamic());
    } else {
        try inner.put(s.var_name, try self.store.mkUnknown());
    }
    // Discard the loop variable if unused inside the body.
    if (!self.blockUsesName(s.body, s.var_name)) {
        try self.writeIndent();
        try self.w("_ = {s};\n", .{try self.sanitizeIdent(s.var_name)});
    }
    try emitGilTick(self);
    try emitBlock(self, s.body, &inner);
    try emitLoopLocalFrees(self, s.body, scope);
    self.indent -= 1;
    try self.writeIndent();
    try self.ws("}\n");
}


/// Handle `for ... in dict.items()/.keys()/.values()`. Returns true if it
/// emitted the loop. The parser desugars `for k, v in it` into a single
/// `__unpack_for` variable whose body begins with `k = __unpack_for[0]` and
/// `v = __unpack_for[1]`; we recover the real names and walk the ZyDict.
pub fn tryEmitDictIterFor(self: *Codegen, s: anytype, scope: *Scope, inner: *Scope) CodegenError!bool {
    const it = s.iter;
    if (it.kind != .call or it.data.call.callee.kind != .member) return false;
    const recv = it.data.call.callee.data.member.target;
    const method = it.data.call.callee.data.member.name;
    const recv_ty = self.typeOf(recv) orelse return false;
    if (recv_ty.kind != .dict) return false;

    const is_items = std.mem.eql(u8, method, "items");
    const is_keys = std.mem.eql(u8, method, "keys");
    const is_values = std.mem.eql(u8, method, "values");
    if (!is_items and !is_keys and !is_values) return false;
    // (One name for the pair: the loop of any iterable, mono's too.)
    if (is_items and !@import("../../mono/types_resolve/stmt_control.zig").itemsUnpacked(s)) return false;

    const kt0 = if (recv_ty.key) |k| try types.zigTypeName(self.arena, k) else "ZyInt";
    const vt0 = if (recv_ty.elem) |v| try types.zigTypeName(self.arena, v) else "ZyInt";
    // Of no known type: the entry's own (an `anytype` is not a variable's).
    const kt = kt0;
    const vt = vt0;

    // (Each loop its own names: loops nest.)
    const nloop = self.tmp_counter;
    self.tmp_counter += 1;
    const ent = try std.fmt.allocPrint(self.arena, "__ent_{d}", .{nloop});
    try self.writeIndent();
    try self.ws("{\n");
    self.indent += 1;
    try self.writeIndent();
    try self.w("const __dict_tmp{d} = ", .{nloop});
    try self.emitExpr(recv, scope);
    try self.ws(";\n");
    try self.writeIndent();
    try self.w("var __dit{d} = __dict_tmp{d}.iter();\n", .{ nloop, nloop });
    try self.writeIndent();
    try self.w("while (__dit{d}.next()) |{s}| {{\n", .{ nloop, ent });
    self.indent += 1;

    if (is_items) {
        // Recover the two real names from the desugared body prefix.
        // Body[0]: name0 = __unpack_for[0]; Body[1]: name1 = __unpack_for[1].
        const key_name: []const u8 = s.body[0].data.assign.target;
        const val_name: []const u8 = s.body[1].data.assign.target;
        const body_start: usize = 2;
        // Una variable del bucle que se lee después ya está declarada fuera
        // (hoistBranchVars): se asigna en vez de declararla otra vez.
        const key_out = scope.has(key_name);
        const val_out = scope.has(val_name);
        // Each name with the type the monomorphizer declares it with (the
        // assignments that bind them, `body[0]` and `body[1]`): the entry's
        // key and value convert to it.
        const kdecl: ?*Type = self.m.declTypeOf(s.body[0], key_name);
        const vdecl: ?*Type = self.m.declTypeOf(s.body[1], val_name);
        if (!key_out) try inner.put(key_name, kdecl orelse recv_ty.key orelse try self.store.mkUnknown());
        if (!val_out) try inner.put(val_name, vdecl orelse recv_ty.elem orelse try self.store.mkUnknown());
        try self.writeIndent();
        const rest = s.body[body_start..];
        const ktn = if (kdecl) |d| try self.declTypeName(d, null) else if (std.mem.eql(u8, kt, "anytype")) try std.fmt.allocPrint(self.arena, "@TypeOf({s}.key)", .{ent}) else kt;
        const vtn = if (vdecl) |d| try self.declTypeName(d, null) else if (std.mem.eql(u8, vt, "anytype")) try std.fmt.allocPrint(self.arena, "@TypeOf({s}.value)", .{ent}) else vt;
        if (key_out) try self.w("{s} = __zy_conv_as(@TypeOf({s}), {s}.key);\n", .{ key_name, key_name, ent }) else try self.w("{s} {s}: {s} = __zy_conv_as({s}, {s}.key);\n", .{ if (Codegen.paramRebound(rest, key_name)) "var" else "const", key_name, ktn, ktn, ent });
        try self.writeIndent();
        if (val_out) try self.w("{s} = __zy_conv_as(@TypeOf({s}), {s}.value);\n", .{ val_name, val_name, ent }) else try self.w("{s} {s}: {s} = __zy_conv_as({s}, {s}.value);\n", .{ if (Codegen.paramRebound(rest, val_name)) "var" else "const", val_name, vtn, vtn, ent });
        try self.writeIndent();
        try self.w("_ = &{s}; _ = &{s};\n", .{ key_name, val_name });
        try emitBlock(self, s.body[body_start..], inner);
    } else {
        const field = if (is_keys) "key" else "value";
        const vty = if (is_keys) recv_ty.key else recv_ty.elem;
        const tyn = if (is_keys) kt else vt;
        // A name already declared outside (an earlier loop over it): the
        // loop's own variable under another name, which the body reads
        // through an alias (Zig forbids the shadowing).
        const shadows = scope.lookup(s.var_name) != null;
        const prev_alias = self.name_alias.get(s.var_name);
        defer if (shadows) {
            if (prev_alias) |pa| self.name_alias.put(s.var_name, pa) catch {} else _ = self.name_alias.remove(s.var_name);
        };
        try inner.put(s.var_name, vty orelse try self.store.mkUnknown());
        if (shadows) try self.name_alias.put(s.var_name, try self.freshName(s.var_name));
        try self.writeIndent();
        try self.w("{s} {s}: {s} = {s}.{s};\n", .{ if (Codegen.paramRebound(s.body, s.var_name)) "var" else "const", try self.sanitizeIdent(s.var_name), tyn, ent, field });
        try self.writeIndent();
        try self.w("_ = &{s};\n", .{try self.sanitizeIdent(s.var_name)});
        try emitBlock(self, s.body, inner);
    }

    self.indent -= 1;
    try self.writeIndent();
    try self.ws("}\n");
    self.indent -= 1;
    try self.writeIndent();
    try self.ws("}\n");
    return true;
}


/// Marca un nombre como demostrado no-`None`, devolviendo si ya lo estaba (para
/// poder deshacerlo al salir de la rama).
/// `for x in xs` (lista de enteros o floats) como `for __zy_ix in
/// range(len(xs)): x = xs[__zy_ix]`, con sus tipos, para que el análisis
/// SPMD lo vea igual que un bucle por índice. Solo se usa si el plan sale;
/// si no, se emite el bucle original.
pub fn listForAsRange(self: *Codegen, node: *Node) CodegenError!?*Node {
    const f = node.data.for_stmt;
    if (f.iter.kind != .identifier or f.var_name.len == 0) return null;
    const lt = self.typeOf(f.iter) orelse return null;
    if (lt.kind != .list or lt.fixed_len != null) return null;
    const et = lt.elem orelse return null;
    if (et.kind != .int and et.kind != .float) return null;
    const a = self.arena;
    const it_ty = try self.store.mkInt(64, true);
    const mk = struct {
        fn mkNode(ar: std.mem.Allocator, like: *Node, kind: ast.NodeKind, data: ast.Node.Data, t: ?*Type) !*Node {
            const n = try ar.create(Node);
            n.* = .{ .kind = kind, .line = like.line, .col = like.col, .file = like.file, .data = data };
            if (t) |tt| n.type_id = tt.store_index;
            return n;
        }
    };
    const ix_name = try std.fmt.allocPrint(a, "__zy_ix{d}", .{self.tmp_counter});
    self.tmp_counter += 1;
    const len_callee = try mk.mkNode(a, node, .identifier, .{ .identifier = .{ .name = "len" } }, null);
    const len_args = try a.alloc(*Node, 1);
    len_args[0] = f.iter;
    const len_call = try mk.mkNode(a, node, .call, .{ .call = .{ .callee = len_callee, .args = len_args } }, it_ty);
    const rng_callee = try mk.mkNode(a, node, .identifier, .{ .identifier = .{ .name = "range" } }, null);
    const rng_args = try a.alloc(*Node, 1);
    rng_args[0] = len_call;
    const rng = try mk.mkNode(a, node, .call, .{ .call = .{ .callee = rng_callee, .args = rng_args } }, try self.store.mkRange());
    const ix = try mk.mkNode(a, node, .identifier, .{ .identifier = .{ .name = ix_name } }, it_ty);
    const idx = try mk.mkNode(a, node, .index, .{ .index = .{ .target = f.iter, .index = ix } }, et);
    const asn = try mk.mkNode(a, node, .assign, .{ .assign = .{ .target = f.var_name, .value = idx } }, null);
    const body = try a.alloc(*Node, f.body.len + 1);
    body[0] = asn;
    @memcpy(body[1..], f.body);
    return try mk.mkNode(a, node, .for_stmt, .{ .for_stmt = .{ .var_name = ix_name, .iter = rng, .body = body } }, null);
}

/// The name a `for` loop captures its variable under: the variable itself,
/// or `__cap_<name>` when the body rebinds it (Python allows `x = ...` on the
/// loop variable; a Zig capture is constant). See `emitLoopRebind`.
pub fn loopCaptureName(self: *Codegen, s: anytype) ![]const u8 {
    if (Codegen.paramRebound(s.body, s.var_name)) return std.fmt.allocPrint(self.arena, "__cap_{s}", .{s.var_name});
    if (self.loop_capture_shadows) {
        const n = self.tmp_counter;
        self.tmp_counter += 1;
        const fresh = try std.fmt.allocPrint(self.arena, "{s}__lc{d}", .{ s.var_name, n });
        try self.name_alias.put(s.var_name, fresh);
        return fresh;
    }
    return self.sanitizeIdent(s.var_name);
}

/// At the top of the loop body: the mutable copy of a captured variable the
/// body rebinds.
pub fn emitLoopRebind(self: *Codegen, s: anytype) !void {
    if (!Codegen.paramRebound(s.body, s.var_name)) return;
    self.indent += 1;
    try self.writeIndent();
    if (self.loop_capture_shadows) {
        // The name already lives outside the loop: it is that variable (and
        // keeps the last value after the loop, as in Python).
        try self.w("{s} = __zy_conv_as(@TypeOf({s}), __cap_{s});\n", .{ try self.sanitizeIdent(s.var_name), try self.sanitizeIdent(s.var_name), s.var_name });
    } else try self.w("var {s} = __cap_{s}; _ = &{s};\n", .{ try self.sanitizeIdent(s.var_name), s.var_name, try self.sanitizeIdent(s.var_name) });
    self.indent -= 1;
}

