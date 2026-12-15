//! Ownership moves and frees of values created in a block or loop body.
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
const emitRangeNative = @import("range_native.zig").emitRangeNative;
const openSpecCommit = @import("range_native.zig").openSpecCommit;
const closeSpecCommit = @import("range_native.zig").closeSpecCommit;
const emitRangeExact = @import("range_native.zig").emitRangeExact;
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

/// `emitLoopLocalFrees` para un bloque que no es un bucle. Si el bloque acaba
/// siempre en `return`, `break`, `continue` o `raise`, detrás no se puede
/// emitir nada (Zig lo rechaza por inalcanzable), así que no se hace nada: en
/// ese camino queda una fuga, nunca un acceso a memoria ya soltada.
/// Movimiento hacia una lista dueña de sus cadenas (owned_elems.zig).
///
///     decl = "".join(parts)
///     if self.last[i] != decl:
///         self.last[i] = decl       # la lista se queda con ella
///     # si no, nadie la quiere
///
/// `decl` escapa en una rama y no en la otra, así que ni la liberación de
/// bloque ni la de la lista la sueltan cuando no se guarda. Una local fresca
/// cuya **única** salida es guardarse en una lista dueña lleva un indicador:
/// se marca al guardarla, y al cerrar el bloque se suelta si no se movió.
/// Aquí se declaran los indicadores, antes de emitir el bloque.
pub fn openMoveFlags(self: *Codegen, body: []*Node, outer: *Scope) CodegenError!void {
    const owned = self.owned_elems orelse return;
    if (owned.count() == 0) return;
    // Mismo criterio que `emitBlockLocalFrees`: si no va a soltar nada al
    // cerrar el bloque, tampoco hay indicadores que preparar.
    if (body.len == 0 or blockAlwaysExits(body)) return;
    for (body, 0..) |st, i| {
        if (st.kind != .assign or st.data.assign.target_node != null) continue;
        const a = st.data.assign;
        if (a.target.len == 0 or outer.has(a.target)) continue;
        if (self.declaredEarlier(body[0..i], a.target)) continue;
        if (self.move_flags.contains(a.target)) continue;
        const vt = self.typeOf(a.value);
        if (!freshString(self, a.value, vt)) continue;
        if (!strEscapesBlock(self, body, a.target)) continue; // ya se suelta normal
        if (!moveOnlyEscapes(self, body, a.target)) continue;
        const flag = try std.fmt.allocPrint(self.arena, "__mv{d}", .{self.tmp_counter});
        self.tmp_counter += 1;
        try self.move_flags.put(self.arena, a.target, flag);
        try self.writeIndent();
        try self.w("var {s}: bool = false;\n", .{flag});
        try self.writeIndent();
        try self.w("_ = &{s};\n", .{flag});
    }
}


/// ¿Son guardados en listas dueñas todas las salidas de `name` en `body`? Se
/// neutralizan esos guardados y se vuelve a preguntar si escapa.
pub fn moveOnlyEscapes(self: *Codegen, body: []*Node, name: []const u8) bool {
    var stores = std.ArrayList(*Node).empty;
    collectMoveStores(self, body, name, &stores);
    if (stores.items.len == 0) return false;
    const saved = self.arena.alloc(Node, stores.items.len) catch return false;
    for (stores.items, 0..) |st, i| {
        saved[i] = st.*;
        st.* = .{ .kind = .pass_stmt, .line = st.line, .col = st.col, .data = .{ .pass_stmt = {} } };
    }
    defer for (stores.items, 0..) |st, i| {
        st.* = saved[i];
    };
    return !strEscapesBlock(self, body, name);
}


/// Los `x.f[i] = name` sobre una lista dueña, con índice y receptor puros (los
/// que `openOwnedElemStore` sabe emitir).
pub fn collectMoveStores(self: *Codegen, body: []*Node, name: []const u8, out: *std.ArrayList(*Node)) void {
    const owned = self.owned_elems orelse return;
    for (body) |st| switch (st.kind) {
        .assign => {
            const a = st.data.assign;
            const tn = a.target_node orelse continue;
            if (tn.kind != .index or !isNamed(a.value, name)) continue;
            const k = owned_elems_mod.fieldKey(self, tn.data.index.target) orelse continue;
            if (!owned.contains(k)) continue;
            if (!pureRecv(tn.data.index.target) or !pureExpr(tn.data.index.index)) continue;
            out.append(self.arena, st) catch {};
        },
        .if_stmt => {
            collectMoveStores(self, st.data.if_stmt.then_body, name, out);
            if (st.data.if_stmt.else_body) |eb| collectMoveStores(self, eb, name, out);
        },
        else => {},
    };
}


pub fn emitBlockLocalFrees(self: *Codegen, body: []*Node, outer: *Scope) CodegenError!void {
    if (body.len == 0 or blockAlwaysExits(body)) return;
    try emitLoopLocalFrees(self, body, outer);
}


pub fn emitLoopLocalFrees(self: *Codegen, body: []*Node, outer: *Scope) CodegenError!void {
    // (A body that ends leaving it, `return` last: nothing runs after it.)
    if (body.len > 0 and blockAlwaysExits(body)) return;
    const Kill = struct { name: []const u8, boxed_int: bool, moved_flag: ?[]const u8 = null, str_list: bool = false };
    var kills = std.ArrayList(Kill).empty;
    var freed = std.StringHashMap(void).init(self.arena);
    for (body, 0..) |stmt, i| {
        if (stmt.kind != .assign or stmt.data.assign.target_node != null) continue;
        const a = stmt.data.assign;
        if (a.target.len == 0) continue;
        // `_ = ...` no declara nada (se descarta al emitirlo).
        if (std.mem.eql(u8, a.target, "_")) continue;
        if (freed.contains(a.target)) continue;
        // Skip accumulators that live in an enclosing scope: their value
        // must persist across iterations and after the loop.
        if (outer.has(a.target)) continue;
        // Only first declarations inside this body (not reassignments).
        if (self.declaredEarlier(body[0..i], a.target)) continue;
        if (!@import("../ownership_verify.zig").verifyLoopLocalFree(self, body, a.target)) continue;
        const vt = self.typeOf(a.value);
        // A local computed from native i128 accumulators is itself declared
        // as a native i128, so there is no boxed value to free. A value the
        // body copies elsewhere (`b = t`, `xs.append(t)`, `return t`) is
        // still referenced after the iteration and must not be freed.
        // (The variable's own type: `x = 0` then `x |= dynamic` is dynamic.)
        // (And only an int made here: `t = xs[0]` is the list's.)
        if (Codegen.typeIsBoxedInt(vt) and Codegen.typeIsBoxedInt(self.typeOf(stmt) orelse vt) and
            @import("freshness.zig").freshInt(a.value) and
            !self.exprIsNativeI128(a.value) and !blockMayAlias(self, body, a.target))
        {
            try freed.put(a.target, {});
            try kills.append(self.arena, .{ .name = a.target, .boxed_int = true });
        } else if (freshString(self, a.value, vt) and !strEscapesBlock(self, body, a.target)) {
            // Un string recién construido: concatenación, f-string de varias
            // partes o `str()`/`repr()` de un número. Todos salen de una
            // reserva del tamaño exacto (ver `__zy_str_dupe`).
            try freed.put(a.target, {});
            try kills.append(self.arena, .{ .name = a.target, .boxed_int = false });
        } else if (freshContainer(self, a.value, vt) and !contEscapesBlock(self, body, a.target)) {
            // Un contenedor recién construido en el cuerpo del bucle y que
            // nadie más referencia: se devuelve su almacenamiento al salir de
            // la iteración. Solo se libera el array de respaldo, nunca los
            // elementos, así que un elemento guardado en otro sitio sigue
            // siendo válido. Salvo una lista de cadenas dueña de ellas
            // (owned_elems.zig), que suelta también sus elementos.
            try freed.put(a.target, {});
            const owns = vt != null and vt.?.kind == .list and vt.?.elem != null and
                vt.?.elem.?.kind == .string and owned_elems_mod.localOwnsElems(self, body, a.target);
            try kills.append(self.arena, .{ .name = a.target, .boxed_int = false, .str_list = owns });
        } else if (freshInstance(self, a.value, vt) and !instEscapesBlock(self, body, a.target)) {
            // Un objeto creado y abandonado dentro de la vuelta. Sin esto, un
            // bucle de fotogramas que construye un puñado de objetos por
            // vuelta no devuelve nunca nada al pool.
            try freed.put(a.target, {});
            try kills.append(self.arena, .{ .name = a.target, .boxed_int = false });
        } else if (self.move_flags.get(a.target)) |flag| {
            // Solo sale si se movió a una lista dueña (ver `openMoveFlags`).
            try freed.put(a.target, {});
            try kills.append(self.arena, .{ .name = a.target, .boxed_int = false, .moved_flag = flag });
            _ = self.move_flags.remove(a.target);
        }
    }
    // Las que asignan todas las ramas de un `if`/`else` de este bloque (ver
    // `branchFreshNames`).
    for (body) |st| {
        if (st.kind != .if_stmt) continue;
        var names = std.ArrayList([]const u8).empty;
        branchFreshNames(self, body, st, &names);
        for (names.items) |nm| {
            if (freed.contains(nm) or outer.has(nm)) continue;
            if (strEscapesBlock(self, body, nm)) continue;
            if (!@import("../ownership_verify.zig").verifyLoopLocalFree(self, body, nm)) continue;
            try freed.put(nm, {});
            try kills.append(self.arena, .{ .name = nm, .boxed_int = false });
        }
    }
    // En orden inverso al de creación: las cabeceras salen de un pool que solo
    // sabe deshacer la última reserva, así que liberar al revés permite
    // devolverlas todas en vez de solo la del último contenedor.
    var k = kills.items.len;
    while (k > 0) {
        k -= 1;
        const kill = kills.items[k];
        try self.writeIndent();
        if (kill.moved_flag) |flag| {
            try self.w("if (!{s}) __zy_free_value({s});\n", .{ flag, try self.sanitizeIdent(kill.name) });
        } else if (kill.boxed_int) {
            try self.w("__zy_free({s});\n", .{try self.sanitizeIdent(kill.name)});
        } else if (kill.str_list) {
            try self.w("__zy_free_str_list({s});\n", .{try self.sanitizeIdent(kill.name)});
        } else {
            try self.w("__zy_free_value({s});\n", .{try self.sanitizeIdent(kill.name)});
        }
    }
}


/// ¿La expresión construye un contenedor nuevo del que nadie más es dueño?
///
/// Es la mitad "propiedad demostrada" de la liberación local de bucle: solo un
/// valor recién asignado puede liberarse. `xs = otra_lista` comparte el
/// almacenamiento (semántica de referencia de Python) y liberarlo destruiría la
/// otra; `xs = xs2[i]` sobre una lista de listas devuelve un elemento ajeno.
/// Ante la duda, false: una fuga es invisible, un use-after-free no.
/// ¿Este `obj.campo = ...` pisa un campo propietario cuyo valor viejo se
/// puede soltar?
///
/// Dentro del `__init__` de su clase no: ahí el campo todavía es memoria sin
/// estrenar —el objeto sale del pool con `undefined`— y liberarla sería leer
/// basura. Y el receptor tiene que poder evaluarse dos veces sin efectos, porque
/// se nombra al soltar y otra vez al guardar: `self.x`, `a.b.c`, `xs[i].c`; no
/// `crea_objeto().c`.
/// `x.f[i] = v` sobre una lista dueña de sus cadenas: guarda el elemento que
/// se va a pisar en `__oldN` (antes del nuevo, que puede leerlo) y devuelve N
/// para que `closeOwnedElemStore` lo suelte después de guardar. Solo con un
/// índice puro, que se puede evaluar dos veces.
pub fn openOwnedElemStore(self: *Codegen, tn: *Node, scope: *Scope) CodegenError!?u32 {
    const owned = self.owned_elems orelse return null;
    const k = owned_elems_mod.fieldKey(self, tn.data.index.target) orelse return null;
    if (!owned.contains(k)) return null;
    if (!pureRecv(tn.data.index.target) or !pureExpr(tn.data.index.index)) return null;
    const id = self.tmp_counter;
    self.tmp_counter += 1;
    try self.writeIndent();
    try self.w("const __old{d} = @constCast(&", .{id});
    try self.emitExpr(tn.data.index.target, scope);
    try self.ws(").get(");
    try self.emitAsI64(tn.data.index.index, scope);
    try self.ws(");\n");
    return id;
}


pub fn closeOwnedElemStore(self: *Codegen, id: ?u32, value: *Node) CodegenError!void {
    const n = id orelse return;
    try self.writeIndent();
    try self.w("__zy_free_str_owned(__old{d});\n", .{n});
    // Una local movida a la lista: ya no la suelta su bloque.
    if (value.kind == .identifier) {
        if (self.move_flags.get(value.data.identifier.name)) |flag| {
            try self.writeIndent();
            try self.w("{s} = true;\n", .{flag});
        }
    }
}


pub fn isOwnedFieldStore(self: *Codegen, tn: *Node) bool {
    const owned = self.owned_fields orelse return false;
    if (!pureRecv(tn.data.member.target)) return false;
    const ot = self.typeOf(tn.data.member.target) orelse return false;
    const inst = if (ot.kind == .optional) (ot.elem orelse return false) else ot;
    if (inst.kind != .instance or inst.is_class_ref) return false;
    if (self.cur_method_name) |mn| {
        if (std.mem.eql(u8, mn, "__init__")) {
            if (self.cur_self_class) |sc| {
                if (std.mem.eql(u8, sc, inst.class_name)) return false;
            }
        }
    }
    const k = std.fmt.allocPrint(self.arena, "{s}.{s}", .{ inst.class_name, tn.data.member.name }) catch return false;
    return owned.contains(k);
}
