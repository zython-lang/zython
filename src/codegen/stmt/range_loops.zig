//! `for i in range(...)`, counted `while` loops and reductions over
//! native-int lists.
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

/// `for v in range(...)`.
///
/// Python evaluates the range() arguments once, as arbitrary-precision ints.
/// Two versions of the loop may be emitted:
///
///   * native: when the counter never needs to be a boxed ZyInt (see
///     `loopVarEscapesBlock`) and every native expression over it fits in an
///     i64 given |counter| < 2^31 (see `nativeIvBitsOk`), the counter is a raw
///     i64 and arithmetic on it is plain Zig arithmetic. Guarded at runtime by
///     every range() argument satisfying |v| < 2^31 (static for literals).
///   * exact: a ZyInt counter, correct for any bounds.
///
/// When both exist, the guard picks one at loop entry.
pub fn emitRangeFor(self: *Codegen, s: anytype, scope: *Scope) CodegenError!void {
    const ra = s.iter.data.call.args;
    const id = self.tmp_counter;
    self.tmp_counter += 1;
    const writeback = if (self.range_writeback) |wb| try self.sanitizeIdent(wb) else null;
    self.range_writeback = null;
    const saved_wb = self.cur_writeback;
    self.cur_writeback = writeback;
    defer self.cur_writeback = saved_wb;

    const rebound = Codegen.paramRebound(s.body, s.var_name);
    const dead_iv = writeback == null and !readsBeforeRebind(self, s.body, s.var_name);
    var native_scope = Scope.initChild(self.arena, scope);
    if (!dead_iv) try native_scope.put(s.var_name, try self.store.mkNativeInt(64, true));
    const want_native = !self.no_native_iv and (dead_iv or (!rebound and
        !self.loopVarEscapesBlock(s.body, s.var_name) and
        self.nativeIvBitsOk(s.body, &native_scope, s.var_name)));

    // Static guard: every argument is an int literal within the native bound.
    var all_lit = true;
    for (ra) |a| {
        const v = constIntArg(a) orelse {
            all_lit = false;
            continue;
        };
        const lim: i128 = @as(i128, 1) << Codegen.native_iv_bits;
        if (v <= -lim or v >= lim) all_lit = false;
    }
    const step_lit: ?i128 = if (ra.len == 3) constIntArg(ra[2]) else 1;
    if (step_lit) |sv| if (sv == 0) {
        try self.writeIndent();
        if (try exceptions.wrapFor(self, "ValueError")) |wr| {
            try self.w("{s}__zy_range_step(@as(i64, 0)){s};\n", .{ wr.prefix, wr.suffix });
        } else try self.ws("@panic(\"ValueError: range() arg 3 must not be zero\");\n");
        return;
    };

    try self.writeIndent();
    try self.ws("{\n");
    self.indent += 1;

    // Las listas que el cuerpo (sin llamadas) solo indexa: su almacenamiento
    // se lee una vez, no en cada acceso.
    const saved_hoist = self.hoist_slices;
    defer self.hoist_slices = saved_hoist;
    try hoistListSlices(self, s.body, scope, id);

    // i128 accumulators the native version may update unchecked, each
    // guarded by |acc| < 2^126 at loop entry.
    var accs = std.StringHashMap(bool).init(self.arena);
    // Con límites literales se sabe cuántas vueltas da: el acumulador cabe
    // en un registro de 64 bits con términos más anchos.
    var trip_bits: u32 = 32;
    if (all_lit and step_lit != null and step_lit.? > 0) {
        const lo: i128 = if (ra.len >= 2) constIntArg(ra[0]).? else 0;
        const hi: i128 = if (ra.len >= 2) constIntArg(ra[1]).? else constIntArg(ra[0]).?;
        const trips: u128 = if (hi > lo) @intCast(@divFloor(hi - lo + step_lit.? - 1, step_lit.?)) else 0;
        trip_bits = 128 - @as(u32, @clz(trips));
    }
    if (want_native) try uncheckedAccsT(self, s.body, &native_scope, null, &accs, trip_bits);

    // Loop-invariant `x[e]` containers to evaluate once, and lists whose
    // `list[iv]` accesses the guard proves in bounds (see LoopOpt).
    var opt = LoopOpt.init(self.arena);
    // A runtime step qualifies too: the guard then also checks step > 0.
    if (want_native and (step_lit == null or step_lit.? > 0) and self.cur_try_label == null and
        blockCallFreeMath(s.body)) try collectLoopOpt(self, s.body, s.var_name, scope, &opt);
    const has_opt = opt.hoists.items.len != 0 or opt.bce.count() != 0;
    opt.step_pos = has_opt and step_lit == null;

    // Copia nativa especulativa: sin comprobar lo que lanza, con repetición
    // exacta si algo falló (ver `specSafe`). Necesita la rama con los límites
    // evaluados una vez, que es la que tiene el bucle exacto para repetir.
    // Dentro de otro bucle especulativo ya se hereda su marca.
    const spec = want_native and self.spec_flag == null and self.cur_try_label == null and
        blockCallFree(s.body) and
        specSafe(self, s.body, s.var_name, scope, &accs, if (opt.bce.count() != 0) &opt.bce else null);

    // Bounds that are machine integers (`i64` names, `len()`, literals): the
    // counter is one too, as in C: one loop, the body emitted once.
    var machine = want_native and !all_lit and accs.count() == 0 and !has_opt;
    if (machine) for (ra) |a| {
        if (constIntArg(a)) |v| {
            if (v < std.math.minInt(i64) or v > std.math.maxInt(i64)) machine = false;
            continue;
        }
        const t = (if (a.kind == .identifier) scope.lookup(a.data.identifier.name) else null) orelse self.typeOf(a);
        // (Arithmetic on machine integers whose exact value an i64 holds,
        // `i + 1`: as machine as they are.)
        if (machineBound(self, a, scope)) continue;
        if (t == null or t.?.kind != .int or t.?.int.boxed) machine = false;
    };
    if (machine) {
        for ([_]u8{ 'l', 'h', 's' }) |which| {
            try self.writeIndent();
            const nm = switch (which) {
                'l' => "lo",
                'h' => "hi",
                else => "st",
            };
            try self.w("const __r{s}{d}: i64 = ", .{ nm, id });
            const arg: ?*Node = switch (which) {
                'l' => if (ra.len >= 2) ra[0] else null,
                'h' => if (ra.len >= 2) ra[1] else ra[0],
                else => if (ra.len == 3) ra[2] else null,
            };
            if (arg) |x| {
                if (machineBound(self, x, scope)) {
                    try self.ws("@as(i64, @intCast(");
                    try @import("../expr.zig").emitWide(self, x, scope);
                    try self.ws("))");
                } else try @import("../expr.zig").emitAsI64(self, x, scope);
            } else try self.ws(if (which == 's') "1" else "0");
            try self.ws(";\n");
        }
        if (step_lit == null) {
            try self.writeIndent();
            if (try exceptions.wrapFor(self, "ValueError")) |wr| {
                try self.w("{s}__zy_range_step(__rst{d}){s};\n", .{ wr.prefix, id, wr.suffix });
            } else try self.w("if (__rst{d} == 0) @panic(\"ValueError: range() arg 3 must not be zero\");\n", .{id});
        }
        const saved_rm = self.range_machine;
        self.range_machine = true;
        defer self.range_machine = saved_rm;
        try emitRangeNative(self, s, &native_scope, id, false, step_lit, &accs, null);
    } else if (want_native and all_lit and accs.count() == 0 and !has_opt and !spec) {
        try emitRangeNative(self, s, &native_scope, id, true, step_lit, &accs, null);
    } else if (want_native and all_lit and !has_opt and !spec) {
        try self.writeIndent();
        try self.ws("if (");
        try emitAccGuard(self, &accs);
        try self.ws(") {\n");
        self.indent += 1;
        try emitRangeNative(self, s, &native_scope, id, true, step_lit, &accs, null);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("} else {\n");
        self.indent += 1;
        var none = std.StringHashMap(bool).init(self.arena);
        try emitRangeNative(self, s, &native_scope, id, true, step_lit, &none, null);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
    } else {
        // Evaluate the bounds once as exact ints.
        try self.writeIndent();
        try self.w("const __rlo{d}: ZyInt = ", .{id});
        if (ra.len >= 2) try self.emitAsZyInt(ra[0], scope) else try self.ws("ZyInt.fromI64(0)");
        try self.ws(";\n");
        try self.writeIndent();
        try self.w("const __rhi{d}: ZyInt = ", .{id});
        if (ra.len >= 1) try self.emitAsZyInt(if (ra.len >= 2) ra[1] else ra[0], scope) else try self.ws("ZyInt.fromI64(0)");
        try self.ws(";\n");
        try self.writeIndent();
        try self.w("const __rst{d}: ZyInt = ", .{id});
        if (ra.len == 3) try self.emitAsZyInt(ra[2], scope) else try self.ws("ZyInt.fromI64(1)");
        try self.ws(";\n");

        if (step_lit == null) {
            try self.writeIndent();
            if (try exceptions.wrapFor(self, "ValueError")) |wr| {
                try self.w("{s}__zy_range_step(__rst{d}){s};\n", .{ wr.prefix, id, wr.suffix });
            } else try self.w("if (ZyInt.cmp(__rst{d}, ZyInt.fromI64(0)) == .eq) @panic(\"ValueError: range() arg 3 must not be zero\");\n", .{id});
        }
        if (want_native) {
            // Hoisted containers are evaluated once, and only when the loop
            // runs at least once (as Python would on its first iteration).
            for (opt.hoists.items) |h| {
                try self.writeIndent();
                try self.w("const {s} = if (ZyInt.cmp(__rlo{d}, __rhi{d}) == .lt) ", .{ h.name, id, id });
                try self.emitExpr(h.nodes.items[0], scope);
                try self.ws(" else @TypeOf(");
                try self.emitExpr(h.nodes.items[0], scope);
                try self.w(").init();\n", .{});

            }
            try self.writeIndent();
            try self.w("if (__rlo{d}.fitsBits({d}) and __rhi{d}.fitsBits({d}) and __rst{d}.fitsBits({d})", .{ id, Codegen.native_iv_bits, id, Codegen.native_iv_bits, id, Codegen.native_iv_bits });
            if (accs.count() != 0) {
                try self.ws(" and ");
                try emitAccGuard(self, &accs);
            }
            if (opt.bce.count() != 0) {
                // 0 <= lo and hi <= len(list): every `list[iv]` is in bounds.
                try self.w(" and __rlo{d}.small() >= 0", .{id});
                if (opt.step_pos) try self.w(" and __rst{d}.small() > 0", .{id});
                var it = opt.bce.keyIterator();
                while (it.next()) |k| try self.w(" and __rhi{d}.small() <= @constCast(&{s}).len()", .{ id, k.* });
            }
            try self.ws(") {\n");
            self.indent += 1;
            if (spec) {
                // La copia nativa va en su propio bloque: sus locales tienen
                // los mismos nombres que los del bucle exacto de la repetición.
                try self.writeIndent();
                try self.w("var __spec{d}: i64 = 0;\n", .{id});
                try self.writeIndent();
                try self.ws("{\n");
                self.indent += 1;
                self.spec_pending = id;
            }
            try emitRangeNative(self, s, &native_scope, id, false, step_lit, &accs, &opt);
            if (spec) {
                self.indent -= 1;
                try self.writeIndent();
                try self.ws("}\n");
                // Algo marcó fallo: los acumuladores no se guardaron, así que
                // el bucle exacto parte del mismo estado y lanza donde toca.
                try self.writeIndent();
                try self.w("if (__spec{d} >= __ZY_SPEC_BAD) {{\n", .{id});
                self.indent += 1;
                try emitRangeExact(self, s, scope, id, step_lit, rebound);
                self.indent -= 1;
                try self.writeIndent();
                try self.ws("}\n");
            }
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("} else {\n");
            self.indent += 1;
            try emitRangeExact(self, s, scope, id, step_lit, rebound);
            self.indent -= 1;
            try self.writeIndent();
            try self.ws("}\n");
        } else {
            try emitRangeExact(self, s, scope, id, step_lit, rebound);
        }
    }

    self.indent -= 1;
    try self.writeIndent();
    try self.ws("}\n");
}


/// `for x in xs:` over a native int list whose body is a reduction into
/// boxed-int locals (`total += x`): the same register promotion as native range
/// loops. Elements are i64 (< 2^63), so with len(xs) < 2^32 (runtime guard) the
/// `uncheckedAccs` bound holds. Emits a guarded register version plus the exact
/// loop; returns false (emitting nothing) when no accumulator qualifies.
pub fn emitNativeListReduction(self: *Codegen, node: *Node, scope: *Scope, inner: *Scope) CodegenError!bool {
    if (self.no_native_iv) return false;
    const s = node.data.for_stmt;
    var extra = std.StringHashMap(u32).init(self.arena);
    try extra.put(s.var_name, 63);
    var accs = std.StringHashMap(bool).init(self.arena);
    try uncheckedAccs(self, s.body, scope, &extra, &accs);
    if (accs.count() == 0) return false;

    const id = self.tmp_counter;
    self.tmp_counter += 1;
    const list_name = s.iter.data.identifier.name;
    try self.writeIndent();
    try self.w("if (@constCast(&{s}).slice().len < (1 << 32) and ", .{list_name});
    try emitAccGuard(self, &accs);
    try self.ws(") {\n");
    self.indent += 1;
    try emitAccLoads(self, &accs);
    const raw = try std.fmt.allocPrint(self.arena, "__ne{d}", .{id});
    try self.writeIndent();
    try self.w("for (@constCast(&{s}).slice()) |{s}| {{\n", .{ list_name, raw });
    self.indent += 1;
    // When the body only updates promoted accumulators, those read the raw
    // element and the boxed binding would be dead (and its possible big-int
    // promotion call would block vectorization).
    var only_updates = true;
    for (s.body) |st| {
        if (st.kind != .aug_assign or st.data.aug_assign.target_node != null or !accs.contains(st.data.aug_assign.target)) only_updates = false;
    }
    if (!only_updates and self.blockUsesName(s.body, s.var_name)) {
        try self.writeIndent();
        try self.w("{s} {s} = ZyInt.fromI64({s});\n", .{ if (Codegen.paramRebound(s.body, s.var_name)) "var" else "const", try self.sanitizeIdent(s.var_name), raw });
        try self.writeIndent();
        try self.w("_ = &{s};\n", .{try self.sanitizeIdent(s.var_name)});
    } else if (!self.blockUsesName(s.body, s.var_name)) {
        try self.writeIndent();
        try self.w("_ = {s};\n", .{raw});
    }
    const saved_ua = self.unchecked_accs;
    const saved_alias = self.raw_i64_alias;
    const merged = try self.arena.create(std.StringHashMap(void));
    merged.* = std.StringHashMap(void).init(self.arena);
    if (saved_ua) |ua| {
        var it = ua.keyIterator();
        while (it.next()) |k| try merged.put(k.*, {});
    }
    var ait = accs.keyIterator();
    while (ait.next()) |k| try merged.put(k.*, {});
    self.unchecked_accs = merged;
    const alias = try self.arena.create(std.StringHashMap([]const u8));
    alias.* = std.StringHashMap([]const u8).init(self.arena);
    if (saved_alias) |sa| {
        var it = sa.iterator();
        while (it.next()) |e| try alias.put(e.key_ptr.*, e.value_ptr.*);
    }
    try alias.put(s.var_name, raw);
    self.raw_i64_alias = alias;
    var body_scope = Scope.initChild(self.arena, scope);
    try body_scope.put(s.var_name, inner.lookup(s.var_name) orelse try self.store.mkInt(64, true));
    try emitGilTick(self);
    try emitBlock(self, s.body, &body_scope);
    try emitLoopLocalFrees(self, s.body, scope);
    self.unchecked_accs = saved_ua;
    self.raw_i64_alias = saved_alias;
    self.indent -= 1;
    try self.writeIndent();
    try self.ws("}\n");
    try emitAccStores(self, &accs);
    self.indent -= 1;
    try self.writeIndent();
    try self.ws("} else {\n");
    self.indent += 1;
    // Exact version: emitted by the caller's generic path through a nested
    // statement emission with promotion disabled.
    const saved_nn = self.no_native_iv;
    self.no_native_iv = true;
    defer self.no_native_iv = saved_nn;
    try emitStmt(self, node, scope);
    self.indent -= 1;
    try self.writeIndent();
    try self.ws("}\n");
    return true;
}


/// `while v OP e: body; v += s` (or `-=`), with `e` and `s` pure and
/// invariant, `v` changed only by that final update and no `continue` at this
/// loop level: the same iteration as `for v' in range(v, e', ±s)`, with `v`
/// written back from the counter afterwards (its value on `break`, or the
/// first value failing the condition). Emitted through emitRangeFor, so it
/// gets the native counter and loop optimizations. `<`/`<=` need a positive
/// step and `>`/`>=` a negative one; a runtime step with the wrong sign runs
/// the plain while loop. Returns false when the loop does not match.
pub fn emitCountedWhile(self: *Codegen, node: *Node, scope: *Scope) CodegenError!bool {
    const w = node.data.while_stmt;
    // Dentro de un `try`, una excepción a medio bucle deja el contador con
    // su valor de ese momento y el manejador lo puede leer: la forma `for`
    // solo lo escribe al terminar. Ahí se queda el `while` tal cual.
    if (self.cur_try_label != null) return false;
    if (w.cond.kind != .binary_op) return false;
    const cb = w.cond.data.binary_op;
    const up = switch (cb.op) {
        .lt, .le => true,
        .gt, .ge => false,
        else => return false,
    };
    if (cb.left.kind != .identifier) return false;
    const v = cb.left.data.identifier.name;
    // Captured (`nonlocal`) or address-taken counters live in cells/pointers
    // and can be observed or mutated across calls inside the loop body.
    if (self.isCaptured(v) or self.captureIsPtr(v) or self.addr_taken.contains(v) or self.ll_addr.contains(v)) return false;
    const vt = scope.lookup(v) orelse return false;
    if (!(vt.kind == .int and vt.int.boxed)) return false;
    if (w.body.len == 0) return false;
    const last = w.body[w.body.len - 1];
    if (last.kind != .aug_assign) return false;
    const la = last.data.aug_assign;
    if (la.target_node != null or !std.mem.eql(u8, la.target, v)) return false;
    if (la.op != .add and la.op != .sub) return false;
    const rest = w.body[0 .. w.body.len - 1];
    if (!Codegen.typeIsBoxedInt(self.typeOf(cb.right)) or !Codegen.typeIsBoxedInt(self.typeOf(la.value))) return false;
    if (!pureExpr(cb.right) or !pureExpr(la.value)) return false;
    if (!invariantIn(cb.right, w.body, v) or !invariantIn(la.value, w.body, v)) return false;
    if (Codegen.paramRebound(rest, v) or loopLevelContinue(rest)) return false;

    // A literal step must have the direction the comparison needs.
    var lit_step = false;
    if (la.value.kind == .int_literal) {
        const sv = la.value.data.int_literal.value;
        if (sv == 0) return false;
        if (((sv > 0) == (la.op == .add)) != up) return false;
        lit_step = true;
    }

    // Rename `v` in the body to the loop counter.
    const n = self.tmp_counter;
    self.tmp_counter += 1;
    const iv = try std.fmt.allocPrint(self.arena, "__wv{d}", .{n});
    var swapped = std.ArrayList(*Node).empty;
    for (rest) |st| collectIdentRefs(st, v, &swapped, self.arena);
    for (swapped.items) |idn| idn.data.identifier.name = iv;
    defer for (swapped.items) |idn| {
        idn.data.identifier.name = v;
    };
    // Every read must have been renamed (no unhandled node kinds).
    for (rest) |st| if (self.stmtReadsName(st, v)) return false;

    // range(v, hi, step)
    const int_ty = cb.left.type_id;
    const lo = try newNode(self, .{ .kind = .identifier, .type_id = int_ty, .data = .{ .identifier = .{ .name = v } } });
    const one = try newNode(self, .{ .kind = .int_literal, .type_id = int_ty, .data = .{ .int_literal = .{ .text = "1", .value = 1 } } });
    const hi = switch (cb.op) {
        .le => try newNode(self, .{ .kind = .binary_op, .type_id = int_ty, .data = .{ .binary_op = .{ .op = .add, .left = cb.right, .right = one } } }),
        .ge => try newNode(self, .{ .kind = .binary_op, .type_id = int_ty, .data = .{ .binary_op = .{ .op = .sub, .left = cb.right, .right = one } } }),
        else => cb.right,
    };
    const step = if (la.op == .add)
        la.value
    else if (la.value.kind == .int_literal)
        try newNode(self, .{ .kind = .int_literal, .type_id = int_ty, .data = .{ .int_literal = .{
            .text = try std.fmt.allocPrint(self.arena, "{d}", .{-la.value.data.int_literal.value}),
            .value = -la.value.data.int_literal.value,
        } } })
    else
        try newNode(self, .{ .kind = .unary_op, .type_id = la.value.type_id, .data = .{ .unary_op = .{ .op = .neg, .operand = la.value } } });
    const args = try self.arena.alloc(*Node, 3);
    args[0] = lo;
    args[1] = hi;
    args[2] = step;
    const callee = try newNode(self, .{ .kind = .identifier, .data = .{ .identifier = .{ .name = "range" } } });
    const call_n = try newNode(self, .{ .kind = .call, .data = .{ .call = .{ .callee = callee, .args = args } } });
    var for_n = Node{ .kind = .for_stmt, .line = node.line, .col = node.col, .data = .{ .for_stmt = .{ .var_name = iv, .iter = call_n, .body = rest } } };

    if (!lit_step) {
        // Runtime step: take the range form only when its sign matches.
        try self.writeIndent();
        try self.ws("if (ZyInt.cmp(");
        try self.emitAsZyInt(step, scope);
        try self.w(", ZyInt.fromI64(0)) == {s}) {{\n", .{if (up) ".gt" else ".lt"});
        self.indent += 1;
    }
    // Vueltas independientes (SPMD): la región no toca el contador (el cuerpo
    // usa `iv`), así que al salir se le da su valor final, el primero que
    // no cumple la condición. Los límites se vuelven a leer: solo si no
    // tienen efectos.
    if (lit_step and pureCountExpr(hi) and pureCountExpr(step)) {
        const heap_for = try self.arena.create(Node);
        heap_for.* = for_n;
        spmd.alt_loop = node; // el `while` original: el mismo bucle
        const pl = spmd.plan(self, heap_for, scope);
        spmd.alt_loop = null;
        if (pl) |p| {
            p.fallback_writeback = v;
            try spmd.emit(self, heap_for, p, scope);
            // Si corrió la región (la vuelta atrás ya lo escribió, y
            // entonces esto lo recalcula desde el valor final: da lo mismo,
            // porque el valor final no cumple la condición).
            try self.writeIndent();
            try self.w("{s} = __zy_range_final({s}, ", .{ try self.sanitizeIdent(v), try self.sanitizeIdent(v) });
            try self.emitAsZyInt(hi, scope);
            try self.ws(", ");
            try self.emitAsZyInt(step, scope);
            try self.ws(");\n");
            return true;
        }
    }
    self.range_writeback = v;
    try emitStmt(self, &for_n, scope);
    self.range_writeback = null;
    if (!lit_step) {
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("} else {\n");
        self.indent += 1;
        // The plain lowering uses the body's original names.
        for (swapped.items) |idn| idn.data.identifier.name = v;
        const saved = self.no_counted_while;
        self.no_counted_while = true;
        try emitStmt(self, node, scope);
        self.no_counted_while = saved;
        for (swapped.items) |idn| idn.data.identifier.name = iv;
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
    }
    return true;
}

/// A `range` argument computed exactly from machine integers whose value an
/// i64 holds (`expr.wideBits`): a Python-int expression with a machine value.
fn machineBound(self: *Codegen, a: *Node, scope: *Scope) bool {
    if (a.kind != .binary_op and a.kind != .unary_op) return false;
    if (!Codegen.typeIsBoxedInt(self.typeOf(a))) return false;
    const w = @import("../expr.zig").wideBits(self, a, scope) orelse return false;
    return w <= 64;
}

/// The value of a `range` argument written as a constant: an int literal,
/// or one negated (`-1`, which is how a negative constant is written).
pub fn constIntArg(n: *Node) ?i128 {
    if (n.kind == .int_literal) return if (n.data.int_literal.big) null else n.data.int_literal.value;
    if (n.kind == .unary_op and n.data.unary_op.op == .neg) if (constIntArg(n.data.unary_op.operand)) |v| return -v;
    return null;
}

