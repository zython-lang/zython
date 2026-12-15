//! Emitting blocks, and declaring before a block the variables it binds
//! that are used after it (Python has no block scope; Zig does).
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

/// Emit `var name: type = undefined;` for any walrus operator in an expression,
/// so the variable is in scope when the walrus block assigns it.
pub fn emitWalrusDecls(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    switch (node.kind) {
        .walrus_expr => {
            const we = node.data.walrus_expr;
            if (!scope.has(we.name)) {
                const vty = self.m.declTypeOf(node, we.name) orelse self.typeOf(node) orelse try self.store.mkUnknown();
                try scope.put(we.name, vty);
                const tn = try self.declTypeName(vty, null);
                const nm = try self.sanitizeIdent(we.name);
                try self.writeIndent();
                // (`_ = &`: a branch the types settle may drop its only use.)
                try self.w("var {s}: {s} = undefined;\n", .{ nm, tn });
                try self.writeIndent();
                try self.w("_ = &{s};\n", .{nm});
            }
            try emitWalrusDecls(self, we.value, scope);
        },
        // A lambda, a def or a class is a scope of its own. (A walrus
        // inside a comprehension binds in the *enclosing* scope, PEP 572:
        // its declaration belongs before the statement, as any other.)
        .lambda_expr, .function_def, .class_def => {},
        else => {
            const C = struct {
                cg: *Codegen,
                scope: *Scope,
                err: ?CodegenError = null,
                fn go(c: *@This(), x: *Node) void {
                    if (c.err != null) return;
                    emitWalrusDecls(c.cg, x, c.scope) catch |e| {
                        c.err = e;
                    };
                }
            };
            var c = C{ .cg = self, .scope = scope };
            ast.forEachChild(node, &c, C.go);
            if (c.err) |e| return e;
        },
    }
}


/// Collect names declared `global` in a function body: anywhere in it (a
/// `try`'s `else`, a `with`, a `match` case), the whole function's; not in
/// the functions and classes it defines.
pub fn collectGlobalNames(self: *Codegen, body: []*Node, out: *std.StringHashMap(void)) CodegenError!void {
    _ = self;
    const G = struct {
        out: *std.StringHashMap(void),
        err: ?CodegenError = null,
        fn go(g: *@This(), n: *Node) void {
            if (g.err != null or n.kind == .function_def or n.kind == .class_def or n.kind == .lambda_expr) return;
            if (n.kind == .global_stmt) {
                for (n.data.global_stmt.names) |nm| g.out.put(nm, {}) catch |e| {
                    g.err = e;
                };
                return;
            }
            ast.forEachChild(n, g, go);
        }
    };
    var g = G{ .out = out };
    for (body) |b| g.go(b);
    if (g.err) |e| return e;
}


/// ¿Es `name` una variable que el propio `for` ata? (`for x in`, o uno de los
/// destinos de `for a, b in`, que el parser convierte en asignaciones desde
/// `__unpack_for...` al principio del cuerpo).
pub fn isForTarget(stmt: *Node, name: []const u8) bool {
    if (stmt.kind != .for_stmt) return false;
    const f = stmt.data.for_stmt;
    if (std.mem.eql(u8, f.var_name, name)) return true;
    if (!std.mem.startsWith(u8, f.var_name, "__unpack_for")) return false;
    for (f.body) |b| {
        if (b.kind != .assign or b.data.assign.target_node != null) break;
        const v = b.data.assign.value;
        if (v.kind != .index or v.data.index.target.kind != .identifier) break;
        if (!std.mem.startsWith(u8, v.data.index.target.data.identifier.name, "__unpack_for")) break;
        if (std.mem.eql(u8, b.data.assign.target, name)) return true;
    }
    return false;
}


/// ¿Se lee `name` en `rest` fuera de un `for` que lo vuelve a atar?
pub fn readsBeforeRebind(self: *Codegen, rest: []*Node, name: []const u8) bool {
    for (rest) |st| {
        if (isForTarget(st, name)) {
            // El iterable se evalúa antes de atar: ahí sí se lee el anterior.
            if (self.exprReadsName(st.data.for_stmt.iter, name)) return true;
            continue;
        }
        var one = [_]*Node{st};
        if (self.blockUsesName(one[0..], name)) return true;
    }
    return false;
}


/// Python has no block scoping: a variable first assigned inside an
/// if/while/for/try body is visible in the enclosing block. Zig does have
/// block scoping, so such variables must be hoisted: declared once at the
/// top of this block and merely reassigned inside the branch. We do this for
/// any name first-assigned within a nested branch and read/reassigned later
/// in this block. Returns the set of hoisted names (already put in `scope`).
/// The statements of `body` that run in this specialization: up to the one
/// after which the monomorphizer found the block ends (`Node.ends_block`).
pub fn liveStmts(body: []*Node) []*Node {
    for (body, 0..) |st, i| if (st.ends_block) return body[0 .. i + 1];
    return body;
}

pub fn hoistBranchVars(self: *Codegen, body_all: []*Node, scope: *Scope, global_names: ?*std.StringHashMap(void)) CodegenError!void {
    const body = liveStmts(body_all);
    const saved_hs = self.hoist_scope;
    self.hoist_scope = scope;
    defer self.hoist_scope = saved_hs;
    var seen = std.StringHashMap(void).init(self.arena);
    // The type each name is declared with: the monomorphizer gives every
    // assignment of a variable the variable's own type (`var_hints`), the
    // same in every branch.
    var widened = std.StringHashMap(*Type).init(self.arena);
    // A name annotated in one of them (`r: i64 = 12`): that annotation is
    // the variable's type, whatever the others bind (`for r in range(...)`),
    // as the monomorphizer stores it (`noteVarType`, `fixed`).
    var annots = std.StringHashMap([]const u8).init(self.arena);
    {
        var all = std.ArrayList(HoistName).empty;
        for (body) |stmt| {
            switch (stmt.kind) {
                .if_stmt, .while_stmt, .for_stmt, .try_stmt, .with_stmt => {},
                else => continue,
            }
            try collectBranchFirstAssigns(self, stmt, &all);
        }
        for (all.items) |hn| if (hn.ty) |t| {
            if (hn.annot != null and t.kind != .unknown and !annots.contains(hn.name)) {
                try widened.put(hn.name, t);
                try annots.put(hn.name, hn.annot.?);
            } else if (t.kind != .unknown and !widened.contains(hn.name)) try widened.put(hn.name, t);
        };
    }
    for (body, 0..) |stmt, i| {
        switch (stmt.kind) {
            // `with` también: Python no crea ámbito con él, pero el Zig
            // generado envuelve el bloque, así que una variable asignada
            // dentro y usada después hay que sacarla fuera igual.
            .if_stmt, .while_stmt, .for_stmt, .try_stmt, .with_stmt => {},
            else => continue,
        }
        var names = std.ArrayList(HoistName).empty;
        try collectBranchFirstAssigns(self, stmt, &names);
        // El mismo nombre puede aparecer en varias ramas con tipos distintos
        // —`r` entero en una y float en otra, que en Python es perfectamente
        // normal—. La declaración que se saca fuera tiene que valer para las
        // dos, así que se unifican en vez de quedarse con la primera.
        for (names.items) |hn| {
            const name = hn.name;
            if (seen.contains(name)) continue;
            if (scope.has(name)) continue;
            if (global_names) |g| if (g.contains(name)) continue;
            if (self.declaredEarlier(body[0..i], name)) continue;
            // Only hoist if the variable is actually used outside its
            // declaring branch (later in this block, or after the branch).
            const used_after = self.blockUsesNameAfter(body[i + 1 ..], name);
            const assigned_after = self.assignedLater(body[i + 1 ..], name);
            // Dentro del mismo `try`, lo que asigna el cuerpo lo leen el
            // `else`, el `finally` y los handlers: en Python es el mismo
            // ámbito, y el Zig generado mete el cuerpo en un bloque propio.
            const used_in_siblings = blk: {
                // El `else` de un bucle corre después de la última vuelta.
                if (stmt.kind == .for_stmt) if (stmt.data.for_stmt.orelse_body) |ob| {
                    if (self.blockUsesName(ob, name)) break :blk true;
                };
                if (stmt.kind == .while_stmt) if (stmt.data.while_stmt.orelse_body) |ob| {
                    if (self.blockUsesName(ob, name)) break :blk true;
                };
                if (stmt.kind != .try_stmt) break :blk false;
                const t = stmt.data.try_stmt;
                if (t.orelse_body) |ob| {
                    if (self.blockUsesName(ob, name)) break :blk true;
                }
                if (t.finally_body) |fb| {
                    if (self.blockUsesName(fb, name)) break :blk true;
                }
                if (t.except_body) |eb| {
                    if (self.blockUsesName(eb, name)) break :blk true;
                }
                for (t.handlers) |h| {
                    if (self.blockUsesName(h.body, name)) break :blk true;
                }
                break :blk false;
            };
            // Una celda (stmt.markLateBound) es una sola para todo el cuerpo:
            // se crea antes del bloque, no en cada vuelta de un bucle.
            const is_cell = self.addr_taken.contains(name);
            if (!used_after and !assigned_after and !used_in_siblings and !is_cell) continue;
            // Una variable del propio bucle (`for k, v in ...`) solo sale fuera
            // si algo la lee después; otro bucle que la vuelve a atar no
            // cuenta, porque declara la suya.
            if (isForTarget(stmt, name) and !used_in_siblings and !readsBeforeRebind(self, body[i + 1 ..], name)) continue;

            // (A type never resolved is stored as a dynamic value: that is
            // what the declaration says, and what assignments convert to.)
            // In the module's code, a name of the module is one variable
            // over all its bindings (the branch's and the module's after it:
            // `for f in (lambda: 1,): ...` then `f = obj`): the type the
            // monomorphizer reads it with, `moduleVarHint`.
            const mod_ty: ?*Type = if (self.in_module_code and hn.annot == null and self.m.module_names.contains(name)) self.m.moduleVarHint(name) else null;
            const vty0 = mod_ty orelse widened.get(name) orelse hn.ty orelse try self.store.mkUnknown();
            const vty = if (vty0.kind == .unknown and hn.annot == null) try self.store.mkDynamic() else vty0;
            const tn = try self.declTypeName(vty, annots.get(name) orelse hn.annot);
            // (A Python name that is a Zig keyword, or `_`: escaped.)
            const nm = try self.sanitizeIdent(name);
            try self.writeIndent();
            // Optionals start as `null` (None); other types use `undefined`
            // since every path that reads them assigns first.
            if (is_cell) {
                try self.w("const {s} = __zy_cell(@as({s}, {s}));\n", .{ nm, tn, if (vty.kind == .optional or vty.kind == .none) "null" else "undefined" });
            } else if (vty.kind == .instance and vty.is_class_ref and !vty.is_polymorphic and self.m.classes.contains(vty.class_name)) {
                // One class (`cls = JSONEncoder` in the branch an `if cls is
                // None` always takes here): that class, a Zig type, which a
                // `var` cannot hold.
                try self.w("const {s} = {s};\n", .{ nm, try self.sanitizeIdent(vty.class_name) });
                try self.const_class_vars.put(self.arena, name, {});
                try scope.put(name, vty);
                try seen.put(name, {});
                continue;
            } else if (vty.kind == .optional or vty.kind == .none) {
                try self.w("var {s}: {s} = null;\n", .{ nm, tn });
            } else {
                try self.w("var {s}: {s} = undefined;\n", .{ nm, tn });
            }
            // The assignments may all be in code the types rule out (an
            // `except` that cannot happen).
            if (!is_cell) {
                try self.writeIndent();
                try self.w("_ = &{s};\n", .{nm});
            }
            try scope.put(name, vty);
            try seen.put(name, {});
        }
    }
}


/// Un nombre que hay que declarar fuera del bloque que lo ata, con el tipo con
/// que se declara.
pub const HoistName = struct {
    name: []const u8,
    ty: ?*types.Type = null,
    annot: ?[]const u8 = null,
};


/// El tipo que le toca al destino `i` de un desempaquetado. Es la misma regla
/// que aplica el monomorfizador al tipar los destinos; aquí hace falta para
/// poder declarar la variable antes de atarla.
pub fn unpackedElemType(self: *Codegen, vty: ?*types.Type, tu: ast.TupleUnpack, i: usize) ?*types.Type {
    const t = vty orelse return null;
    if (tu.star_index) |si| {
        if (si == i) return null;
        if (i > si) return null;
    }
    switch (t.kind) {
        .tuple => {
            if (i >= t.tuple_elems.len) return null;
            return t.tuple_elems[i];
        },
        .list, .set => return t.elem,
        .string => return self.store.mkString() catch null,
        // A dynamic value unpacks into dynamic items.
        .dynamic => return t,
        else => return null,
    }
}


/// Collect `name = expr` first-assignment nodes that appear inside the
/// branches of a compound statement (recursing through nested compound
/// statements but not into nested function/class definitions).
pub fn collectBranchFirstAssigns(self: *Codegen, stmt: *Node, out: *std.ArrayList(HoistName)) CodegenError!void {
    switch (stmt.kind) {
        .assign => {
            if (stmt.data.assign.target_node == null and stmt.data.assign.target.len != 0) {
                // The type the monomorphizer declares this binding with; none
                // when it never walked the assignment (a branch this
                // specialization rules out), whose nodes carry no type of it.
                try out.append(self.arena, .{
                    .name = stmt.data.assign.target,
                    .ty = self.m.declTypeOf(stmt, stmt.data.assign.target),
                    .annot = stmt.data.assign.type_annot,
                });
            }
        },
        // A `def` binds its name for the rest of the function too.
        .function_def => try out.append(self.arena, .{
            .name = stmt.data.function_def.name,
            .ty = self.m.declTypeOf(stmt, stmt.data.function_def.name) orelse self.typeOf(stmt),
        }),
        // `a, b = f()` ata nombres igual que una asignación: en Python valen
        // para el resto de la función, no solo dentro del bloque.
        .tuple_unpack => {
            const tu = stmt.data.tuple_unpack;
            const vty = self.typeOf(tu.value);
            for (tu.targets, 0..) |t, i| {
                try out.append(self.arena, .{ .name = t, .ty = self.m.declTypeOf(stmt, t) orelse unpackedElemType(self, vty, tu, i) });
            }
        },
        .if_stmt => {
            // A branch the types rule out in this specialization is not
            // emitted, and its nodes may carry another specialization's types.
            const live: ?bool = if (self.hoist_scope) |hs| @import("none_narrowing.zig").decideNone(self, stmt.data.if_stmt.cond, hs) else null;
            if (live != false) for (liveStmts(stmt.data.if_stmt.then_body)) |s| try collectBranchFirstAssigns(self, s, out);
            if (live != true) if (stmt.data.if_stmt.else_body) |eb| for (liveStmts(eb)) |s| try collectBranchFirstAssigns(self, s, out);
        },
        .while_stmt => for (liveStmts(stmt.data.while_stmt.body)) |s| try collectBranchFirstAssigns(self, s, out),
        .for_stmt => for (liveStmts(stmt.data.for_stmt.body)) |s| try collectBranchFirstAssigns(self, s, out),
        .try_stmt => {
            const t = stmt.data.try_stmt;
            for (liveStmts(t.body)) |s| try collectBranchFirstAssigns(self, s, out);
            // (The handlers; `except_body` mirrors the first one's, and may
            // be an older copy of it.)
            for (t.handlers) |h| for (liveStmts(h.body)) |s| try collectBranchFirstAssigns(self, s, out);
            if (t.handlers.len == 0) if (t.except_body) |eb| for (liveStmts(eb)) |s| try collectBranchFirstAssigns(self, s, out);
            if (t.orelse_body) |ob| for (liveStmts(ob)) |s| try collectBranchFirstAssigns(self, s, out);
            if (t.finally_body) |fb| for (liveStmts(fb)) |s| try collectBranchFirstAssigns(self, s, out);
        },
        .with_stmt => for (liveStmts(stmt.data.with_stmt.body)) |s| try collectBranchFirstAssigns(self, s, out),
        else => {},
    }
}


/// Like emitBlock but skips re-declaring variables already in global_scope
/// (they were emitted as module-level Zig vars).
pub fn emitBlockWithGlobals(self: *Codegen, body: []*Node, scope: *Scope, global_names: *std.StringHashMap(void)) CodegenError!void {
    self.block_depth += 1;
    defer self.block_depth -= 1;
    try markNonlocalTargets(self, body);
    try hoistBranchVars(self, body, scope, global_names);
    // First pass: classify first-declaration assignments.
    for (body, 0..) |stmt, i| {
        // `with open(p) as f:` y luego `f.closed`: el nombre sigue vivo tras el
        // bloque en Python, así que se declara antes de él (`addr_decl` en un
        // `with` significa eso).
        if (stmt.kind == .with_stmt) {
            stmt.addr_decl = false;
            for (stmt.data.with_stmt.items) |it| if (it.var_name) |nm| {
                if (self.blockUsesNameAfter(body[i + 1 ..], nm)) stmt.addr_decl = true;
            };
        }
        if (stmt.kind == .assign and stmt.data.assign.target_node == null) {
            const a = stmt.data.assign;
            // Skip global vars - they're already declared at module level.
            if (global_names.contains(a.target)) {
                stmt.mut_decl = false; // assignment, not declaration
                stmt.unused_decl = false;
                continue;
            }
            const first_decl = !scope.has(a.target) and !self.declaredEarlier(body[0..i], a.target);
            const retype_decl = !first_decl and stmt.rebinds;
            if (first_decl or retype_decl) {
                // La vida de esta declaración acaba donde el nombre se reata a
                // otro tipo: lo que venga después es ya otra variable.
                const ext = self.bindingExtent(body[i + 1 ..], a.target);
                const rest = body[i + 1 .. i + 1 + ext];
                const reassigned = self.assignedLater(rest, a.target);
                // El valor que reata el nombre todavía puede leer esta
                // declaración (`g = [g]`), y entonces sí está usada.
                const cut_reads = ext < body[i + 1 ..].len and
                    self.exprReadsName(body[i + 1 + ext].data.assign.value, a.target);
                const used = self.blockUsesNameAfter(rest, a.target) or cut_reads;
                const mutated = self.collectionMutatedLater(rest, a.target);
                stmt.mut_decl = reassigned or mutated or self.addr_taken.contains(a.target) or self.ll_addr.contains(a.target);
                stmt.unused_decl = !used and !reassigned and !mutated;
                stmt.addr_decl = mutated and !reassigned;
            }
        }
    }
    for (body) |stmt| {
        try emitStmt(self, stmt, scope);
        // Tras un `if` decidido por el tipo cuya rama viva sale siempre, el
        // resto del bloque es código muerto (y en Zig, inalcanzable).
        if (self.dead_after) {
            self.dead_after = false;
            self.last_block_dead = true;
            break;
        }
        // After `raise`, `return`, `break` or `continue`, the rest of the
        // block never runs (a `@contextmanager`'s code after its `yield`
        // when the `with` block raises): not emitted, which Zig would reject.
        switch (stmt.kind) {
            .raise_stmt, .return_stmt, .break_stmt, .continue_stmt => break,
            else => {},
        }
    }
}


/// Emit a sequence of statements. Decides const/var per first declaration and
/// appends `_ = name;` discards for variables declared but never read afterwards.
pub fn emitBlock(self: *Codegen, body: []*Node, scope: *Scope) CodegenError!void {
    self.block_depth += 1;
    defer self.block_depth -= 1;
    // What an `if x is None: return` of this block proved holds to its end
    // only: the code after the block is also reached by paths that never
    // went through it.
    var narrowed_before = std.StringHashMap(void).init(self.arena);
    {
        var nit = self.narrowed.keyIterator();
        while (nit.next()) |k| try narrowed_before.put(k.*, {});
    }
    defer {
        var gone = std.ArrayList([]const u8).empty;
        var nit = self.narrowed.keyIterator();
        while (nit.next()) |k| if (!narrowed_before.contains(k.*)) gone.append(self.arena, k.*) catch {};
        for (gone.items) |k| _ = self.narrowed.remove(k);
    }
    // A name rebound with another type in this block goes back to what it
    // was when the block ends.
    defer while (self.block_aliases.items.len > 0 and self.block_aliases.items[self.block_aliases.items.len - 1].depth == self.block_depth) {
        const ba = self.block_aliases.pop().?;
        if (ba.prev) |pv| self.name_alias.put(ba.name, pv) catch {} else _ = self.name_alias.remove(ba.name);
    };
    // Antes de decidir `const` o `var`: si alguna función anidada de este
    // bloque declara un nombre `nonlocal`, se le toma la dirección y tiene que
    // ser mutable.
    try markNonlocalTargets(self, body);
    try hoistBranchVars(self, body, scope, null);
    // First pass: classify first-declaration assignments.
    for (body, 0..) |stmt, i| {
        if (stmt.kind == .with_stmt) {
            stmt.addr_decl = false;
            for (stmt.data.with_stmt.items) |it| if (it.var_name) |nm| {
                if (self.blockUsesNameAfter(body[i + 1 ..], nm)) stmt.addr_decl = true;
            };
        }
        if (stmt.kind == .assign and stmt.data.assign.target_node == null) {
            const a = stmt.data.assign;
            const first_decl = !scope.has(a.target) and !self.declaredEarlier(body[0..i], a.target);
            const retype_decl = !first_decl and stmt.rebinds;
            if (first_decl or retype_decl) {
                // La vida de esta declaración acaba donde el nombre se reata a
                // otro tipo: lo que venga después es ya otra variable.
                const ext = self.bindingExtent(body[i + 1 ..], a.target);
                const rest = body[i + 1 .. i + 1 + ext];
                const reassigned = self.assignedLater(rest, a.target);
                // El valor que reata el nombre todavía puede leer esta
                // declaración (`g = [g]`), y entonces sí está usada.
                const cut_reads = ext < body[i + 1 ..].len and
                    self.exprReadsName(body[i + 1 + ext].data.assign.value, a.target);
                const used = self.blockUsesNameAfter(rest, a.target) or cut_reads;
                const mutated = self.collectionMutatedLater(rest, a.target);
                stmt.mut_decl = reassigned or mutated or self.addr_taken.contains(a.target) or self.ll_addr.contains(a.target);
                stmt.unused_decl = !used and !reassigned and !mutated;
                // Mutated in place (sort/append/d[k]=v) but never rebound:
                // Zig flags the `var` as "never mutated", so take its
                // address to silence the lint.
                stmt.addr_decl = mutated and !reassigned;
            }
        }
    }
    for (body) |stmt| {
        try emitStmt(self, stmt, scope);
        // Tras un `if` decidido por el tipo cuya rama viva sale siempre, el
        // resto del bloque es código muerto (y en Zig, inalcanzable).
        if (self.dead_after) {
            self.dead_after = false;
            self.last_block_dead = true;
            break;
        }
        // After `raise`, `return`, `break` or `continue`, the rest of the
        // block never runs (a `@contextmanager`'s code after its `yield`
        // when the `with` block raises): not emitted, which Zig would reject.
        switch (stmt.kind) {
            .raise_stmt, .return_stmt, .break_stmt, .continue_stmt => break,
            else => {},
        }
    }
}
