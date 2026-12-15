// Statement emission and control flow: `emitStmt` and the block/loop scaffolding
// (`emitBlock`, `emitBlockWithGlobals`, `emitWith`, `emitWalrusDecls`,
// `hoistBranchVars`, `collectBranchFirstAssigns`, `collectGlobalNames`,
// `emitLoopLocalFrees`, `tryEmitDictIterFor`). Extracted from codegen/mod.zig as
// part of the Fase 0 (0.2) reorganization. These are free functions over
// `*Codegen`; the struct in mod.zig keeps thin delegating methods for the entry
// points it calls (`emitBlock`, `emitBlockWithGlobals`, `collectGlobalNames`).
// Functions moved together call each other as free functions (`emitBlock(self,
// ...)`); analysis/emit helpers that stay on the struct go through `self.`
// (e.g. `self.emitExpr`, `self.declaredEarlier`, `self.blockUsesName`), and
// those were promoted to `pub` in mod.zig for cross-file access.
pub const std = @import("std");
pub const desugar = @import("../desugar.zig");
pub const ast = @import("../ast.zig");
pub const types = @import("../types.zig");
pub const stdlib = @import("../stdlib/mod.zig");
pub const arrmod = @import("../stdlib/arrays.zig");
pub const static_none = @import("../static_none.zig");

pub const mono = @import("../mono.zig");

pub const Node = ast.Node;
pub const Type = types.Type;
pub const codegen = @import("mod.zig");
pub const Codegen = codegen.Codegen;
pub const CodegenError = codegen.CodegenError;
pub const Scope = @import("scope.zig").Scope;
pub const exceptions = @import("exceptions.zig");
pub const call_mod = @import("call.zig");
pub const spmd = @import("spmd.zig");
pub const par_obj = @import("par_obj.zig");
pub const lambda = @import("lambda.zig");
pub const coll = @import("collections.zig");
pub const expr_mod = @import("expr.zig");
pub const owned_elems_mod = @import("owned_elems.zig");

pub fn emitStmt(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    // La línea de Python de lo que sigue: si Zig rechaza el código generado,
    // el error se traduce a esta línea (cli `reportZigError`).
    if (node.line > 0) {
        try self.writeIndent();
        if (node.file != 0) try self.w("// py {d} {d}\n", .{ node.line, node.file }) else try self.w("// py {d}\n", .{node.line});
        if (@import("mod.zig").debug_hooks and node.kind != .function_def and node.kind != .class_def) {
            try self.writeIndent();
            try self.w("__zy_dbg_line({d}, .{{", .{node.line});
            // The function's parameters and in-scope local variables (not inside
            // a closure or a generator, where they live elsewhere).
            if (self.cur_captures == null and self.cur_gen_types == null) {
                var emitted: usize = 0;
                var seen = std.StringHashMap(void).init(self.arena);
                for (self.cur_params) |p| {
                    if (self.addr_taken.contains(p.name)) continue;
                    if (emitted > 0) try self.ws(", ");
                    const nm = self.name_alias.get(p.name) orelse p.name;
                    try self.w(".{{ \"{s}\", {s} }}", .{ p.name, try self.sanitizeIdent(nm) });
                    try seen.put(p.name, {});
                    emitted += 1;
                }
                var locals = std.ArrayList([]const u8).empty;
                var sc: ?*Scope = scope;
                while (sc) |s| : (sc = s.parent) {
                    var vit = s.vars.iterator();
                    while (vit.next()) |e| {
                        const vn = e.key_ptr.*;
                        const vt = e.value_ptr.*;
                        if (seen.contains(vn)) continue;
                        if (vn.len == 0 or std.mem.startsWith(u8, vn, "__zy") or std.mem.startsWith(u8, vn, "zy_")) continue;
                        if (self.zig_globals != null and self.zig_globals.?.contains(vn)) continue;
                        if (self.addr_taken.contains(vn)) continue;
                        if (vt.kind == .void or vt.kind == .func or vt.kind == .closure or vt.kind == .bound or vt.kind == .unknown or vt.is_class_ref) continue;
                        try seen.put(vn, {});
                        try locals.append(self.arena, vn);
                    }
                }
                std.mem.sort([]const u8, locals.items, {}, struct {
                    fn lt(_: void, a: []const u8, b: []const u8) bool {
                        return std.mem.lessThan(u8, a, b);
                    }
                }.lt);
                for (locals.items) |vn| {
                    if (emitted > 0) try self.ws(", ");
                    const nm = self.name_alias.get(vn) orelse vn;
                    try self.w(".{{ \"{s}\", {s} }}", .{ vn, try self.sanitizeIdent(nm) });
                    emitted += 1;
                }
            }
            try self.ws("});\n");
        }
    }
    // Un bucle cuyo cuerpo solo puede lanzar desde una línea: esa línea de
    // la traza se fija una vez, antes del bucle, y no en cada vuelta (las
    // llamadas de dentro tienen su propio marco y no la tocan).
    if (self.cur_has_frame and self.at_hoisted == null and !@import("mod.zig").debug_hooks and
        (node.kind == .for_stmt or node.kind == .while_stmt))
    {
        const body = if (node.kind == .for_stmt) node.data.for_stmt.body else node.data.while_stmt.body;
        var line: usize = 0;
        // (A `while` whose condition can raise names its own line each turn,
        // a `for` whose iterable can its own before the first: the body's
        // is not fixed once.)
        const rr = @import("stmt/raise_reach.zig");
        const cond_raises = switch (node.kind) {
            .while_stmt => rr.condCanRaise(node.data.while_stmt.cond),
            else => rr.exprCanReachRaise(node.data.for_stmt.iter),
        };
        if (!cond_raises and singleRaiseLine(body, &line) and line > 0) {
            try self.writeAt(line);
            self.at_hoisted = line;
            defer self.at_hoisted = null;
            return emitStmtImpl(self, node, scope) catch |e| {
                self.noteErrNode(node);
                return e;
            };
        }
    }
    return emitStmtImpl(self, node, scope) catch |e| {
        self.noteErrNode(node);
        return e;
    };
}

/// ¿Todas las sentencias del bloque (y de sus bloques anidados) que pueden
/// lanzar están en una misma línea? En `line` queda cuál (0: ninguna).
pub fn singleRaiseLine(body: []*Node, line: *usize) bool {
    for (body) |st| {
        if (stmtCanReachRaise(st)) {
            if (line.* != 0 and line.* != st.line) return false;
            line.* = st.line;
        }
        const ok = switch (st.kind) {
            .function_def, .class_def => true, // otro marco
            .if_stmt => singleRaiseLine(st.data.if_stmt.then_body, line) and
                (if (st.data.if_stmt.else_body) |eb| singleRaiseLine(eb, line) else true),
            .for_stmt => singleRaiseLine(st.data.for_stmt.body, line),
            .while_stmt => singleRaiseLine(st.data.while_stmt.body, line),
            .with_stmt => singleRaiseLine(st.data.with_stmt.body, line),
            // Un `try` cambia el estado de la excepción: no se toca.
            .try_stmt, .match_stmt => false,
            else => true,
        };
        if (!ok) return false;
    }
    return true;
}

pub fn emitStmtImpl(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    // Record the line for the traceback before anything that can raise.
    if (self.cur_has_frame and stmtCanReachRaise(node) and self.at_hoisted != node.line) try self.writeAt(node.line);
    // (What a `:=` in the statement's own expressions binds: declared
    // before it, every kind of statement alike.)
    switch (node.kind) {
        .assign, .aug_assign, .expr_stmt, .return_stmt, .raise_stmt, .assert_stmt, .del_stmt, .tuple_unpack => try emitWalrusDecls(self, node, scope),
        else => {},
    }
    switch (node.kind) {
        .assign => return emitAssignStmt(self, node, scope),
        .aug_assign => return emitAugAssignStmt(self, node, scope),
        .break_stmt => {
            // When the enclosing loop has an `else` clause, record that the
            // loop was exited via `break` so the `else` body is skipped.
            if (self.cur_loop_broke) |bf| {
                try self.writeIndent();
                try self.w("{s} = true;\n", .{bf});
            }
            try self.writeIndent();
            try self.ws("break;\n");
        },
        .continue_stmt => {
            try self.writeIndent();
            try self.ws("continue;\n");
        },
        .pass_stmt => {
            // no-op
        },
        .assert_stmt => return emitAssertStmt(self, node, scope),
        .return_stmt => return emitReturnStmt(self, node, scope),
        .if_stmt => return emitIfStmt(self, node, scope),
        .while_stmt => return emitWhileStmt(self, node, scope),
        .for_stmt => return emitForStmt(self, node, scope),
        .import_stmt => {
            try self.writeIndent();
            try self.w("// import {s}\n", .{node.data.import_stmt.module});
        },
        .global_stmt, .nonlocal_stmt => {
            // Semantic effect only; no Zig code needed (variables are already
            // in scope via the enclosing function's local declarations).
        },
        .tuple_unpack => return emitTupleUnpackStmt(self, node, scope),
        .del_stmt => return emitDelStmt(self, node, scope),
        .expr_stmt => {
            // `"\x00class:C"` (modules/mod.zig `classMarker`): where `class C`
            // ran.
            const e = node.data.expr_stmt.expr;
            if (e.kind == .string_literal and std.mem.startsWith(u8, e.data.string_literal.value, "\x00class:"))
                return @import("classes.zig").emitClassVarsAt(self, e.data.string_literal.value["\x00class:".len..], scope);
            // `"\x00def:f"` (modules/mod.zig `defMarker`): where module code
            // ran a decorated `def f`, for decorators.zig; no code of its own.
            if (e.kind == .string_literal and std.mem.startsWith(u8, e.data.string_literal.value, "\x00def:")) return;
            if (try emitImportRun(self, node)) return;
            return emitExprStmt(self, node, scope);
        },
        .function_def => {
            // Nested `def`: emit a capturing closure value bound to its name,
            // so it can be called locally, returned, or passed as a value.
            // Top-level defs are emitted via instances and never reach here
            // (they are skipped in mod.zig before emitBlock), so any
            // function_def seen here is genuinely nested.
            try emitNestedDef(self, node, scope);
        },
        // The struct and methods are emitted apart (emitClassStruct /
        // emitMethod); the class variables that read other names run at the
        // `"\x00class:C"` marker that follows (see `.expr_stmt`).
        .class_def => {},
        .try_stmt => {
            try exceptions.emitTry(self, node, scope);
        },
        .raise_stmt => {
            try exceptions.emitRaise(self, node, scope);
        },
        .match_stmt => {
            try exceptions.emitMatch(self, node, scope);
        },
        .with_stmt => {
            try emitWith(self, node, scope);
        },
        else => {},
    }
}

// ── Re-exported from the parts in `stmt/` ──
// assign.zig
pub const emitAssignStmt = @import("stmt/assign.zig").emitAssignStmt;
pub const emitElemsAsList = @import("stmt/assign.zig").emitElemsAsList;
pub const repeatOfOne = @import("stmt/assign.zig").repeatOfOne;
pub const allSlotted = @import("stmt/assign.zig").allSlotted;
pub const fieldTypeOf = @import("stmt/assign.zig").fieldTypeOf;
// aug_assign.zig
pub const emitAugAssignStmt = @import("stmt/aug_assign.zig").emitAugAssignStmt;
// unpack_and_del.zig
pub const emitTupleUnpackStmt = @import("stmt/unpack_and_del.zig").emitTupleUnpackStmt;
pub const emitDelStmt = @import("stmt/unpack_and_del.zig").emitDelStmt;
// control_flow.zig
pub const emitAssertStmt = @import("stmt/control_flow.zig").emitAssertStmt;
pub const emitReturnStmt = @import("stmt/control_flow.zig").emitReturnStmt;
pub const emitIfStmt = @import("stmt/control_flow.zig").emitIfStmt;
pub const emitWhileStmt = @import("stmt/control_flow.zig").emitWhileStmt;
pub const emitExprStmt = @import("stmt/control_flow.zig").emitExprStmt;
pub const emitLoopElseWrapper = @import("stmt/control_flow.zig").emitLoopElseWrapper;
pub const emitGilTick = @import("stmt/control_flow.zig").emitGilTick;
// for_loops.zig
pub const emitForStmt = @import("stmt/for_loops.zig").emitForStmt;
pub const tryEmitDictIterFor = @import("stmt/for_loops.zig").tryEmitDictIterFor;
pub const listForAsRange = @import("stmt/for_loops.zig").listForAsRange;
// range_loops.zig
pub const emitRangeFor = @import("stmt/range_loops.zig").emitRangeFor;
pub const emitNativeListReduction = @import("stmt/range_loops.zig").emitNativeListReduction;
pub const emitCountedWhile = @import("stmt/range_loops.zig").emitCountedWhile;
// range_native.zig
pub const emitRangeNative = @import("stmt/range_native.zig").emitRangeNative;
pub const openSpecCommit = @import("stmt/range_native.zig").openSpecCommit;
pub const closeSpecCommit = @import("stmt/range_native.zig").closeSpecCommit;
pub const emitRangeExact = @import("stmt/range_native.zig").emitRangeExact;
// range_bounds.zig
pub const callRetBits = @import("stmt/range_bounds.zig").callRetBits;
pub const rangeBody = @import("stmt/range_bounds.zig").rangeBody;
pub const boundedCallOk = @import("stmt/range_bounds.zig").boundedCallOk;
pub const rangeExpr = @import("stmt/range_bounds.zig").rangeExpr;
pub const rangeExpr0 = @import("stmt/range_bounds.zig").rangeExpr0;
pub const termBits = @import("stmt/range_bounds.zig").termBits;
pub const ivOnlyIndexes = @import("stmt/range_bounds.zig").ivOnlyIndexes;
pub const ivOnlyIndexesStmt = @import("stmt/range_bounds.zig").ivOnlyIndexesStmt;
pub const ivOnlyIndexesExpr = @import("stmt/range_bounds.zig").ivOnlyIndexesExpr;
pub const bceWritten = @import("stmt/range_bounds.zig").bceWritten;
// loop_analysis.zig
pub const pureCountExpr = @import("stmt/loop_analysis.zig").pureCountExpr;
pub const newNode = @import("stmt/loop_analysis.zig").newNode;
pub const invariantIn = @import("stmt/loop_analysis.zig").invariantIn;
pub const loopLevelContinue = @import("stmt/loop_analysis.zig").loopLevelContinue;
pub const collectIdentRefs = @import("stmt/loop_analysis.zig").collectIdentRefs;
pub const LoopOpt = @import("stmt/loop_analysis.zig").LoopOpt;
pub const math_pure = @import("stmt/loop_analysis.zig").math_pure;
pub const blockCallFreeMath = @import("stmt/loop_analysis.zig").blockCallFreeMath;
pub const hoistListSlices = @import("stmt/loop_analysis.zig").hoistListSlices;
pub const collectIndexedLists = @import("stmt/loop_analysis.zig").collectIndexedLists;
pub const blockCallFree = @import("stmt/loop_analysis.zig").blockCallFree;
pub const stmtCallFree = @import("stmt/loop_analysis.zig").stmtCallFree;
pub const exprCallFree = @import("stmt/loop_analysis.zig").exprCallFree;
pub const specSafe = @import("stmt/loop_analysis.zig").specSafe;
pub const SpecCtx = @import("stmt/loop_analysis.zig").SpecCtx;
pub const blockWritesSlot = @import("stmt/loop_analysis.zig").blockWritesSlot;
pub const collectLoopOpt = @import("stmt/loop_analysis.zig").collectLoopOpt;
pub const OptCtx = @import("stmt/loop_analysis.zig").OptCtx;
// loop_accumulators.zig
pub const emitAccGuard = @import("stmt/loop_accumulators.zig").emitAccGuard;
pub const emitAccLoads = @import("stmt/loop_accumulators.zig").emitAccLoads;
pub const emitAccStores = @import("stmt/loop_accumulators.zig").emitAccStores;
pub const acc_term_bits = @import("stmt/loop_accumulators.zig").acc_term_bits;
pub const acc_max_updates = @import("stmt/loop_accumulators.zig").acc_max_updates;
pub const uncheckedAccs = @import("stmt/loop_accumulators.zig").uncheckedAccs;
pub const uncheckedAccsT = @import("stmt/loop_accumulators.zig").uncheckedAccsT;
pub const collectAccUpdates = @import("stmt/loop_accumulators.zig").collectAccUpdates;
pub const accUsesOk = @import("stmt/loop_accumulators.zig").accUsesOk;
// with_stmt.zig
pub const exitExtraParamCount = @import("stmt/with_stmt.zig").exitExtraParamCount;
pub const emitWith = @import("stmt/with_stmt.zig").emitWith;
// blocks_and_hoisting.zig
pub const emitWalrusDecls = @import("stmt/blocks_and_hoisting.zig").emitWalrusDecls;
pub const collectGlobalNames = @import("stmt/blocks_and_hoisting.zig").collectGlobalNames;
pub const isForTarget = @import("stmt/blocks_and_hoisting.zig").isForTarget;
pub const readsBeforeRebind = @import("stmt/blocks_and_hoisting.zig").readsBeforeRebind;
pub const hoistBranchVars = @import("stmt/blocks_and_hoisting.zig").hoistBranchVars;
pub const HoistName = @import("stmt/blocks_and_hoisting.zig").HoistName;
pub const unpackedElemType = @import("stmt/blocks_and_hoisting.zig").unpackedElemType;
pub const collectBranchFirstAssigns = @import("stmt/blocks_and_hoisting.zig").collectBranchFirstAssigns;
pub const emitBlockWithGlobals = @import("stmt/blocks_and_hoisting.zig").emitBlockWithGlobals;
pub const emitBlock = @import("stmt/blocks_and_hoisting.zig").emitBlock;
// dict_slot_idiom.zig
pub const emitDictSlotIdiom = @import("stmt/dict_slot_idiom.zig").emitDictSlotIdiom;
pub const simpleKey = @import("stmt/dict_slot_idiom.zig").simpleKey;
pub const sameKey = @import("stmt/dict_slot_idiom.zig").sameKey;
pub const slotExprOk = @import("stmt/dict_slot_idiom.zig").slotExprOk;
// raise_reach.zig
pub const stmtCanReachRaise = @import("stmt/raise_reach.zig").stmtCanReachRaise;
pub const exprCanReachRaise = @import("stmt/raise_reach.zig").exprCanReachRaise;
pub const pureExpr = @import("stmt/raise_reach.zig").pureExpr;
// none_narrowing.zig
pub const shortCircuit = @import("stmt/none_narrowing.zig").shortCircuit;
pub const decideNone = @import("stmt/none_narrowing.zig").decideNone;
pub const fieldNoneTest = @import("stmt/none_narrowing.zig").fieldNoneTest;
pub const NoneCtx = @import("stmt/none_narrowing.zig").NoneCtx;
pub const noneTest = @import("stmt/none_narrowing.zig").noneTest;
pub const blockAlwaysExits = @import("stmt/none_narrowing.zig").blockAlwaysExits;
pub const dynNarrowType = @import("stmt/none_narrowing.zig").dynNarrowType;
pub const narrowNonNone = @import("stmt/none_narrowing.zig").narrowNonNone;
pub const unnarrow = @import("stmt/none_narrowing.zig").unnarrow;
// memory_moves.zig
pub const openMoveFlags = @import("stmt/memory_moves.zig").openMoveFlags;
pub const moveOnlyEscapes = @import("stmt/memory_moves.zig").moveOnlyEscapes;
pub const collectMoveStores = @import("stmt/memory_moves.zig").collectMoveStores;
pub const emitBlockLocalFrees = @import("stmt/memory_moves.zig").emitBlockLocalFrees;
pub const emitLoopLocalFrees = @import("stmt/memory_moves.zig").emitLoopLocalFrees;
pub const openOwnedElemStore = @import("stmt/memory_moves.zig").openOwnedElemStore;
pub const closeOwnedElemStore = @import("stmt/memory_moves.zig").closeOwnedElemStore;
pub const isOwnedFieldStore = @import("stmt/memory_moves.zig").isOwnedFieldStore;
// freshness.zig
pub const pureRecv = @import("stmt/freshness.zig").pureRecv;
pub const freshContainerPub = @import("stmt/freshness.zig").freshContainerPub;
pub const freshInstancePub = @import("stmt/freshness.zig").freshInstancePub;
pub const localAssignsFreshPub = @import("stmt/freshness.zig").localAssignsFreshPub;
pub const freshStringPub = @import("stmt/freshness.zig").freshStringPub;
pub const bornFreshStrPub = @import("stmt/freshness.zig").bornFreshStrPub;
pub const strEscapesBlockPub = @import("stmt/freshness.zig").strEscapesBlockPub;
pub const freshContainer = @import("stmt/freshness.zig").freshContainer;
pub const callReturnsFresh = @import("stmt/freshness.zig").callReturnsFresh;
pub const calleeDef = @import("stmt/freshness.zig").calleeDef;
pub const returnsFreshIn = @import("stmt/freshness.zig").returnsFreshIn;
pub const contEscapesExceptReturn = @import("stmt/freshness.zig").contEscapesExceptReturn;
pub const freshInstance = @import("stmt/freshness.zig").freshInstance;
pub const initKeepsSelf = @import("stmt/freshness.zig").initKeepsSelf;
pub const isCtorCall = @import("stmt/freshness.zig").isCtorCall;
pub const callReturnsFreshInst = @import("stmt/freshness.zig").callReturnsFreshInst;
pub const returnsFreshInstIn = @import("stmt/freshness.zig").returnsFreshInstIn;
pub const instEscapesBlock = @import("stmt/freshness.zig").instEscapesBlock;
pub const receiverRetainedStmt = @import("stmt/freshness.zig").receiverRetainedStmt;
pub const walkCalls = @import("stmt/freshness.zig").walkCalls;
pub const freshString = @import("stmt/freshness.zig").freshString;
pub const callReturnsFreshStr = @import("stmt/freshness.zig").callReturnsFreshStr;
pub const returnsFreshStrIn = @import("stmt/freshness.zig").returnsFreshStrIn;
pub const bornFreshStr = @import("stmt/freshness.zig").bornFreshStr;
pub const bornFreshStrIn = @import("stmt/freshness.zig").bornFreshStrIn;
pub const strEscapesExceptReturn = @import("stmt/freshness.zig").strEscapesExceptReturn;
pub const noAliasUses = @import("stmt/freshness.zig").noAliasUses;
pub const isContainerKind = @import("stmt/freshness.zig").isContainerKind;
pub const fieldContainerType = @import("stmt/freshness.zig").fieldContainerType;
// escapes.zig
pub const strConsumingBuiltin = @import("stmt/escapes.zig").strConsumingBuiltin;
pub const strEscapesBlock = @import("stmt/escapes.zig").strEscapesBlock;
pub const strEscapesStmt = @import("stmt/escapes.zig").strEscapesStmt;
pub const strEscapesExpr = @import("stmt/escapes.zig").strEscapesExpr;
pub const callRetainsStr = @import("stmt/escapes.zig").callRetainsStr;
pub const computeStrParamEscapes = @import("stmt/escapes.zig").computeStrParamEscapes;
pub const nonRetainingBuiltin = @import("stmt/escapes.zig").nonRetainingBuiltin;
pub const nonRetainingMethod = @import("stmt/escapes.zig").nonRetainingMethod;
pub const contEscapesBlock = @import("stmt/escapes.zig").contEscapesBlock;
pub const contEscapesBlockOpt = @import("stmt/escapes.zig").contEscapesBlockOpt;
pub const contEscapesStmt = @import("stmt/escapes.zig").contEscapesStmt;
pub const contEscapesExpr = @import("stmt/escapes.zig").contEscapesExpr;
pub const isNamed = @import("stmt/escapes.zig").isNamed;
pub const blockMayAlias = @import("stmt/escapes.zig").blockMayAlias;
pub const stmtMayAlias = @import("stmt/escapes.zig").stmtMayAlias;
pub const exprMayAlias = @import("stmt/escapes.zig").exprMayAlias;
pub const operandMayAlias = @import("stmt/escapes.zig").operandMayAlias;
// function_local_frees.zig
pub const strParamEscapesPub = @import("stmt/function_local_frees.zig").strParamEscapesPub;
pub const paramEscapes = @import("stmt/function_local_frees.zig").paramEscapes;
pub const computeParamEscapes = @import("stmt/function_local_frees.zig").computeParamEscapes;
pub const calleeMangled = @import("stmt/function_local_frees.zig").calleeMangled;
pub const callRetainsArg = @import("stmt/function_local_frees.zig").callRetainsArg;
pub const emitFnLocalFree = @import("stmt/function_local_frees.zig").emitFnLocalFree;
pub const branchFreshNames = @import("stmt/function_local_frees.zig").branchFreshNames;
pub const branchAssignsFresh = @import("stmt/function_local_frees.zig").branchAssignsFresh;
pub const countAssigns = @import("stmt/function_local_frees.zig").countAssigns;
pub const ownedLocalOk = @import("stmt/function_local_frees.zig").ownedLocalOk;
pub const mentionsLocals = @import("stmt/function_local_frees.zig").mentionsLocals;
pub const classes_valueclass = @import("stmt/function_local_frees.zig").classes_valueclass;
pub const allAssignsFresh = @import("stmt/function_local_frees.zig").allAssignsFresh;
pub const collectFnLocalFrees = @import("stmt/function_local_frees.zig").collectFnLocalFrees;
// nested_defs.zig
pub const emitNestedDef = @import("stmt/nested_defs.zig").emitNestedDef;
pub const collectFreeVarsStmt = @import("stmt/nested_defs.zig").collectFreeVarsStmt;
pub const capturedByRef = @import("stmt/nested_defs.zig").capturedByRef;
pub const markLateBound = @import("stmt/nested_defs.zig").markLateBound;
pub const assignedInLoop = @import("stmt/nested_defs.zig").assignedInLoop;
pub const countBinds = @import("stmt/nested_defs.zig").countBinds;
pub const collectNonlocalNames = @import("stmt/nested_defs.zig").collectNonlocalNames;
pub const markNonlocalTargets = @import("stmt/nested_defs.zig").markNonlocalTargets;

/// `"\x00import:<prefix>"` (modules/mod.zig `marker`): an import runs the
/// module's code, the first time (mod/program.zig `emitModuleInits`).
/// False for any other statement.
pub fn emitImportRun(self: *Codegen, node: *Node) CodegenError!bool {
    const prefix = @import("mod/program.zig").blockMarker(node, "\x00import:") orelse
        @import("mod/program.zig").blockMarker(node, "\x00import_active:") orelse return false;
    if (!self.module_blocks.contains(prefix)) return true;
    const wrap = try exceptions.raiseWrap(self);
    try self.writeIndent();
    try self.w("if (!{s}__zy_inited) {s}{s}__zy_init(){s};\n", .{ prefix, wrap.prefix, prefix, wrap.suffix });
    return true;
}
