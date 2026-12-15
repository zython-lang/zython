//! The native (i64) clone of a `range` loop, with the exact fallback when
//! it overflows, and the speculative-commit scaffolding.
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

pub fn emitRangeNative(self: *Codegen, s: anytype, native_scope: *Scope, id: u32, literal: bool, step_lit: ?i128, accs: *std.StringHashMap(bool), opt: ?*LoopOpt) CodegenError!void {
    const ra = s.iter.data.call.args;
    // (Bounds already machine integers: this loop's only, not the nested ones'.)
    const machine = self.range_machine;
    self.range_machine = false;
    // Copia especulativa pedida por `emitRangeFor`: el cuerpo marca los fallos
    // en `__spec<id>` y lo que sobrevive al bucle solo se guarda si no hubo.
    const spec_id = self.spec_pending;
    self.spec_pending = null;
    const saved_spec = self.spec_flag;
    defer self.spec_flag = saved_spec;
    if (spec_id) |sid| self.spec_flag = try std.fmt.allocPrint(self.arena, "__spec{d}", .{sid});
    // Hoisted containers: their occurrences read the precomputed value.
    var restore = std.ArrayList(struct { n: *Node, saved: Node }).empty;
    defer for (restore.items) |r| {
        r.n.* = r.saved;
    };
    const saved_bce = self.bce_lists;
    defer self.bce_lists = saved_bce;
    if (opt) |o| {
        for (o.hoists.items) |h| {
            try native_scope.put(h.name, self.typeOf(h.nodes.items[0]) orelse try self.store.mkUnknown());
            for (h.nodes.items) |n| {
                try restore.append(self.arena, .{ .n = n, .saved = n.* });
                n.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .type_id = n.type_id, .data = .{ .identifier = .{ .name = h.name } } };
            }
        }
        if (o.bce.count() != 0) {
            const merged = try self.arena.create(std.StringHashMap([]const u8));
            merged.* = std.StringHashMap([]const u8).init(self.arena);
            if (saved_bce) |sb| {
                var it = sb.iterator();
                while (it.next()) |e| try merged.put(e.key_ptr.*, e.value_ptr.*);
            }
            var it = o.bce.iterator();
            while (it.next()) |e| try merged.put(e.key_ptr.*, e.value_ptr.*);
            self.bce_lists = merged;
        }
    }
    // When the counter is nothing but an index into the bounds-proven lists,
    // the loop iterates their elements instead (no index arithmetic, and LLVM
    // can vectorize), so the counter itself never changes.
    const element_loop = blk: {
        const o = opt orelse break :blk false;
        if (o.bce.count() == 0 or step_lit == null or step_lit.? != 1) break :blk false;
        break :blk ivOnlyIndexes(self, s.body, s.var_name, &o.bce);
    };

    // Accumulators unchecked in this copy: this loop's plus any enclosing
    // native loop's (whose guard already covers them).
    const saved_ua = self.unchecked_accs;
    defer self.unchecked_accs = saved_ua;
    if (accs.count() != 0) {
        const merged = try self.arena.create(std.StringHashMap(void));
        merged.* = std.StringHashMap(void).init(self.arena);
        if (saved_ua) |ua| {
            var it = ua.keyIterator();
            while (it.next()) |k| try merged.put(k.*, {});
        }
        var it = accs.keyIterator();
        while (it.next()) |k| try merged.put(k.*, {});
        self.unchecked_accs = merged;
    }
    try self.writeIndent();
    if (literal) {
        const cia = @import("range_loops.zig").constIntArg;
        const lo: i128 = if (ra.len >= 2) cia(ra[0]).? else 0;
        const hi: i128 = if (ra.len >= 2) cia(ra[1]).? else if (ra.len == 1) cia(ra[0]).? else 0;
        try self.w("{s} __c{d}: i64 = {d}; const __e{d}: i64 = {d}; const __s{d}: i64 = {d};\n", .{ if (element_loop) "const" else "var", id, lo, id, hi, id, step_lit.? });
    } else if (machine) {
        try self.w("{s} __c{d}: i64 = __rlo{d}; const __e{d}: i64 = __rhi{d}; const __s{d}: i64 = __rst{d};\n", .{ if (element_loop) "const" else "var", id, id, id, id, id, id });
    } else {
        try self.w("{s} __c{d}: i64 = __rlo{d}.small(); const __e{d}: i64 = __rhi{d}.small(); const __s{d}: i64 = __rst{d}.small();\n", .{ if (element_loop) "const" else "var", id, id, id, id, id, id });
    }
    // With a literal step the counter increments by the literal, so the step
    // local is otherwise unused.
    if (step_lit != null) {
        try self.writeIndent();
        try self.w("_ = &__s{d};\n", .{id});
    }
    // Backing slices of the bounds-proven lists: the body cannot resize them
    // (no calls), so the slice is loop-invariant.
    const saved_slices = self.bce_slices;
    defer self.bce_slices = saved_slices;
    if (opt) |o| if (o.bce.count() != 0) {
        const slices = try self.arena.create(std.StringHashMap([]const u8));
        slices.* = std.StringHashMap([]const u8).init(self.arena);
        if (saved_slices) |ss| {
            var sit = ss.iterator();
            while (sit.next()) |e| try slices.put(e.key_ptr.*, e.value_ptr.*);
        }
        var bit = o.bce.keyIterator();
        while (bit.next()) |k| {
            const sv = try std.fmt.allocPrint(self.arena, "__sl{d}_{d}", .{ id, slices.count() });
            try self.writeIndent();
            try self.w("const {s} = @constCast(&{s}).items.items;\n", .{ sv, k.* });
            try slices.put(k.*, sv);
        }
        self.bce_slices = slices;
    };
    try emitAccLoads(self, accs);

    if (element_loop) {
        const o = opt.?;
        var written = std.StringHashMap(void).init(self.arena);
        bceWritten(self, s.body, s.var_name, &written);
        const caps = try self.arena.create(std.StringHashMap([]const u8));
        caps.* = std.StringHashMap([]const u8).init(self.arena);
        const saved_caps = self.bce_captures;
        defer self.bce_captures = saved_caps;
        try self.writeIndent();
        try self.ws("for (");
        var names = std.ArrayList([]const u8).empty;
        var bit2 = o.bce.keyIterator();
        while (bit2.next()) |k| try names.append(self.arena, k.*);
        for (names.items, 0..) |nm, i| {
            if (i > 0) try self.ws(", ");
            const sl = self.bce_slices.?.get(nm).?;
            try self.w("{s}[@intCast(__c{d})..@intCast(__e{d})]", .{ sl, id, id });
        }
        try self.ws(") |");
        for (names.items, 0..) |nm, i| {
            if (i > 0) try self.ws(", ");
            const cap = try std.fmt.allocPrint(self.arena, "__el{d}_{d}", .{ id, i });
            if (written.contains(nm)) {
                try self.w("*{s}", .{cap});
                try caps.put(nm, try std.fmt.allocPrint(self.arena, "{s}.*", .{cap}));
            } else {
                try self.ws(cap);
                try caps.put(nm, cap);
            }
        }
        try self.ws("| {\n");
        self.bce_captures = caps;
        self.indent += 1;
        var inner_el = Scope.initChild(self.arena, native_scope);
        try emitBlock(self, s.body, &inner_el);
        try emitLoopLocalFrees(self, s.body, native_scope.parent.?);
        self.indent -= 1;
        try self.writeIndent();
        try self.ws("}\n");
        self.bce_captures = saved_caps;
        try openSpecCommit(self, spec_id);
        if (self.cur_writeback) |wb| {
            try self.writeIndent();
            try self.w("{s} = ZyInt.fromI64(__e{d});\n", .{ wb, id });
        }
        try emitAccStores(self, accs);
        try closeSpecCommit(self, spec_id);
        return;
    }

    try self.writeIndent();
    if (step_lit) |sv| {
        // A literal step lets LLVM compute the trip count (and vectorize).
        try self.w("while (__c{d} {s} __e{d}) : (__c{d} += {d}) {{\n", .{ id, if (sv > 0) "<" else ">", id, id, sv });
    } else if (opt != null and opt.?.step_pos) {
        try self.w("while (__c{d} < __e{d}) : (__c{d} += __s{d}) {{\n", .{ id, id, id, id });
    } else {
        try self.w("while ((__s{d} > 0 and __c{d} < __e{d}) or (__s{d} < 0 and __c{d} > __e{d})) : (__c{d} += __s{d}) {{\n", .{ id, id, id, id, id, id, id, id });
    }
    self.indent += 1;
    // Si el nombre ya está declarado en la función (`for i in ...` y luego
    // `i = 0` en otro sitio), el contador nativo no puede taparlo: Zig lo
    // prohíbe. Se emite con otro nombre y el cuerpo lo lee por alias; el
    // valor que quede fuera lo pone el `writeback` si alguien lo lee después.
    const saved_alias = try self.snapshotAliases();
    defer self.restoreAliases(saved_alias);
    if (readsBeforeRebind(self, s.body, s.var_name)) {
        const bind = if (native_scope.parent.?.has(s.var_name)) blk: {
            const fresh = try self.freshName(s.var_name);
            try self.name_alias.put(s.var_name, fresh);
            break :blk fresh;
        } else try self.sanitizeIdent(s.var_name);
        try self.writeIndent();
        try self.w("const {s} = __c{d};\n", .{ bind, id });
        try self.writeIndent();
        try self.w("_ = &{s};\n", .{bind});
    }
    var inner = Scope.initChild(self.arena, native_scope);
    try emitBlock(self, s.body, &inner);
    try emitLoopLocalFrees(self, s.body, native_scope.parent.?);
    self.indent -= 1;
    try self.writeIndent();
    try self.ws("}\n");
    try openSpecCommit(self, spec_id);
    if (self.cur_writeback) |wb| {
        try self.writeIndent();
        try self.w("{s} = ZyInt.fromI64(__c{d});\n", .{ wb, id });
    }
    try emitAccStores(self, accs);
    try closeSpecCommit(self, spec_id);
}


/// Lo que la copia especulativa guarda al terminar solo se guarda si nada
/// marcó fallo; si no, el bucle exacto lo rehace desde el mismo estado.
pub fn openSpecCommit(self: *Codegen, spec_id: ?u32) CodegenError!void {
    const sid = spec_id orelse return;
    try self.writeIndent();
    try self.w("if (__spec{d} < __ZY_SPEC_BAD) {{\n", .{sid});
    self.indent += 1;
}


pub fn closeSpecCommit(self: *Codegen, spec_id: ?u32) CodegenError!void {
    if (spec_id == null) return;
    self.indent -= 1;
    try self.writeIndent();
    try self.ws("}\n");
}


pub fn emitRangeExact(self: *Codegen, s: anytype, scope: *Scope, id: u32, step_lit: ?i128, rebound: bool) CodegenError!void {
    const saved = self.no_native_iv;
    self.no_native_iv = true;
    defer self.no_native_iv = saved;
    try self.writeIndent();
    try self.w("var __c{d}: ZyInt = __rlo{d};\n", .{ id, id });
    const lt = try std.fmt.allocPrint(self.arena, "ZyInt.cmp(__c{d}, __rhi{d}) == .lt", .{ id, id });
    const gt = try std.fmt.allocPrint(self.arena, "ZyInt.cmp(__c{d}, __rhi{d}) == .gt", .{ id, id });
    try self.writeIndent();
    // A fresh value per step (not an in-place `iadd`): the body may keep a
    // reference to the counter's current value.
    if (step_lit) |sv| {
        try self.w("while ({s}) : (__c{d} = ZyInt.add(__c{d}, __rst{d})) {{\n", .{ if (sv > 0) lt else gt, id, id, id });
    } else {
        try self.w("while ((ZyInt.cmp(__rst{d}, ZyInt.fromI64(0)) == .gt and {s}) or (ZyInt.cmp(__rst{d}, ZyInt.fromI64(0)) == .lt and {s})) : (__c{d} = ZyInt.add(__c{d}, __rst{d})) {{\n", .{ id, lt, id, gt, id, id, id });
    }
    self.indent += 1;
    var inner = Scope.initChild(self.arena, scope);
    try inner.put(s.var_name, try self.store.mkInt(64, true));
    var loop_alias: ?[]const u8 = null;
    if (self.blockUsesName(s.body, s.var_name) or rebound) {
        // El nombre puede existir ya en la función: en Python un `for c in ...`
        // no abre un ámbito, reata la misma variable, y al salir del bucle se
        // queda con el último valor. Zig, en cambio, prohíbe que una
        // declaración tape a otra, así que aquí se asigna en vez de declarar.
        const outer = scope.lookup(s.var_name);
        if (outer != null and outer.?.kind == .int and outer.?.int.boxed) {
            try self.writeIndent();
            try self.w("{s} = __c{d};\n", .{ try self.sanitizeIdent(s.var_name), id });
        } else if (outer != null) {
            // The name already holds another kind of value (a native int, a
            // dynamic value): the loop counter gets its own name in the body.
            const fresh = try std.fmt.allocPrint(self.arena, "{s}__l{d}", .{ try self.sanitizeIdent(s.var_name), id });
            try self.writeIndent();
            try self.w("const {s}: ZyInt = __c{d};\n", .{ fresh, id });
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{fresh});
            loop_alias = fresh;
        } else {
            try self.writeIndent();
            try self.w("{s} {s}: ZyInt = __c{d};\n", .{ if (rebound) "var" else "const", try self.sanitizeIdent(s.var_name), id });
            try self.writeIndent();
            try self.w("_ = &{s};\n", .{try self.sanitizeIdent(s.var_name)});
        }
    }
    const saved_alias = self.name_alias.get(s.var_name);
    if (loop_alias) |la| try self.name_alias.put(s.var_name, la);
    try emitGilTick(self);
    try emitBlock(self, s.body, &inner);
    if (loop_alias != null) {
        if (saved_alias) |sa| try self.name_alias.put(s.var_name, sa) else _ = self.name_alias.remove(s.var_name);
    }
    try emitLoopLocalFrees(self, s.body, scope);
    self.indent -= 1;
    try self.writeIndent();
    try self.ws("}\n");
    if (self.cur_writeback) |wb| {
        try self.writeIndent();
        try self.w("{s} = __c{d};\n", .{ wb, id });
    }
}
