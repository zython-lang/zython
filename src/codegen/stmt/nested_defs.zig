//! Nested `def` (closures), captured variables, `nonlocal` and late-bound
//! cells.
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

/// The names a nested `def` reads that its function binds only after it, at
/// its own level (`best = lru_cache(None)(best)` right after the def, a
/// sibling `def` further down): Python reads them when the function is
/// called. Each is declared here, before the def, as a cell the closure
/// shares (`addr_taken`), and the later binding assigns it.
fn declareLaterBound(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    const fd = node.data.function_def;
    const R = struct {
        names: *std.StringHashMap(void),
        fn visit(r: @This(), n: *Node) void {
            if (n.kind == .identifier) r.names.put(n.data.identifier.name, {}) catch {};
            ast.forEachChild(n, r, visit);
        }
    };
    var reads = std.StringHashMap(void).init(self.arena);
    for (fd.body) |st| R.visit(.{ .names = &reads }, st);
    for (fd.params) |p| _ = reads.remove(p.name);
    _ = reads.remove(fd.name);
    var it = reads.keyIterator();
    while (it.next()) |kp| {
        const name = kp.*;
        if (scope.lookup(name) != null) continue;
        // Bound later in the function: after the `def`, in its block or in
        // any block of the function (`else: def f(): ... name ...; name = x`
        // too), as Python makes any name the function binds one of its locals.
        const Later = struct {
            def: *Node,
            name: []const u8,
            passed: bool = false,
            found: ?*Node = null,
            fn go(l: *@This(), n: *Node) void {
                if (l.found != null) return;
                if (n == l.def) {
                    l.passed = true;
                    return;
                }
                if (l.passed) {
                    const binds = switch (n.kind) {
                        .assign => n.data.assign.target_node == null and std.mem.eql(u8, n.data.assign.target, l.name),
                        .function_def => std.mem.eql(u8, n.data.function_def.name, l.name),
                        else => false,
                    };
                    if (binds) {
                        l.found = n;
                        return;
                    }
                }
                // (Another function's or class's names are its own.)
                if (n.kind == .function_def or n.kind == .class_def or n.kind == .lambda_expr) return;
                ast.forEachChild(n, l, go);
            }
        };
        var lt = Later{ .def = node, .name = name };
        for (self.cur_body) |st| Later.go(&lt, st);
        const later: ?*Node = lt.found;
        const st = later orelse continue;
        const ty = self.m.declTypeOf(st, name) orelse self.typeOf(st) orelse continue;
        if (ty.kind == .unknown or ty.kind == .void) continue;
        // (A cell, as `markLateBound` makes them: its assignments write
        // through it.)
        try self.writeIndent();
        try self.w("const {s} = __zy_cell(@as({s}, {s}));\n", .{ try self.sanitizeIdent(name), try self.declTypeName(ty, null), if (ty.kind == .optional or ty.kind == .none) "null" else "undefined" });
        try scope.put(name, ty);
        try self.addr_taken.put(name, {});
    }
}

/// Emit a nested `def` as a first-class capturing closure bound to its name:
///
///   const NAME = (struct {
///       <cap>: <CapTy>, ...
///       const Self = @This();
///       fn call(self: Self, <p>: <PTy>, ...) <RetTy> { <body> }
///   }){ .<cap> = <cap>, ... };
///
/// This mirrors lambda closure emission (codegen/lambda.zig) but supports a
/// multi-statement body. The closure is invoked elsewhere via `NAME.call(...)`.
pub fn emitNestedDef(self: *Codegen, node: *Node, scope: *Scope) CodegenError!void {
    // El cuerpo de una función anidada no es el del generador que la rodea.
    const saved_gen_fields = self.cur_gen_fields;
    const saved_gen_types = self.cur_gen_types;
    self.cur_gen_fields = null;
    self.cur_gen_types = null;
    defer {
        self.cur_gen_fields = saved_gen_fields;
        self.cur_gen_types = saved_gen_types;
    }
    const fd = node.data.function_def;
    const ty = self.typeOf(node) orelse return CodegenError.UnresolvedType;
    if (ty.kind != .closure) return CodegenError.UnresolvedType;

    try declareLaterBound(self, node, scope);
    // Collect captured free variables: identifiers used in the body that are
    // bound in the enclosing scope and are not the def's own parameters.
    var caps = std.StringHashMap(void).init(self.arena);
    // (The def's own name is in scope, recursion, but is not a capture.)
    var no_outer = std.StringHashMap(void).init(self.arena);
    var param_set = try localsOf(self, &no_outer, fd.params, fd.name, fd.body);
    for (fd.body) |st| try collectFreeVarsStmt(self, st, scope, &param_set, &caps);
    // What it declares `nonlocal` is a free variable of it, used or not (it
    // is in its `__closure__`; the cell around is made for it).
    {
        var nl = std.ArrayList([]const u8).empty;
        for (fd.body) |st| try collectNonlocalNames(self, st, &nl);
        // (Whatever its body assigns to it: an assignment shadows an outer
        // name in `param_set`, but not one declared `nonlocal`.)
        for (nl.items) |n| if (scope.lookup(n) != null) try caps.put(n, {});
    }

    // Record captures (names + types) on the closure type so the named struct
    // definition (codegen/closures.zig) can declare matching fields. Use a
    // stable ordering for the literal below.
    var cap_names = std.ArrayList([]const u8).empty;
    var cap_types = std.ArrayList(*Type).empty;
    var it = caps.iterator();
    while (it.next()) |e| {
        const cname = e.key_ptr.*;
        try cap_names.append(self.arena, cname);
        const cty = scope.lookup(cname) orelse try self.store.mkUnknown();
        // (A class: kept as its class object, mono `walkNestedDefStmt`.)
        try cap_types.append(self.arena, if (cty.kind == .instance and cty.is_class_ref) try self.store.mkDynamic() else cty);
    }
    ty.capture_names = try cap_names.toOwnedSlice(self.arena);
    ty.capture_types = try cap_types.toOwnedSlice(self.arena);
    // Lo que la función anidada declare `nonlocal` se captura por puntero: es
    // la diferencia entre leer la variable de fuera y **asignarla**.
    var byref = std.ArrayList([]const u8).empty;
    for (fd.body) |st| try collectNonlocalNames(self, st, &byref);
    // Una celda de la función de fuera (se reasigna después de crear esta
    // función, ver `markLateBound`): se comparte, no se copia.
    for (ty.capture_names) |cn| {
        // (Also a cell the enclosing closure already holds by pointer: a
        // function nested two levels deep sees the same cell.)
        const outer_cell = self.isCaptured(cn) and self.captureIsPtr(cn);
        if (!outer_cell and (!self.addr_taken.contains(cn) or self.isCaptured(cn))) continue;
        var seen = false;
        for (byref.items) |b| {
            if (std.mem.eql(u8, b, cn)) seen = true;
        }
        if (!seen) try byref.append(self.arena, cn);
    }
    ty.capture_by_ref = try byref.toOwnedSlice(self.arena);
    // Tomar su dirección exige que la variable de fuera sea mutable: se marca
    // su declaración para que se emita como `var`.
    for (ty.capture_by_ref) |cn| try self.addr_taken.put(cn, {});

    // The call-site resolution (mono's resolveClosureCall) may have recorded
    // concrete param/return types on a sibling closure type that shares this
    // def node (when the closure is returned and called elsewhere). If our
    // type's params/return are still unresolved, adopt the resolved sibling's
    // so the generated `call` method has concrete parameter and return types.
    const unresolved = ty.ret == null or ty.ret.?.kind == .unknown;
    if (unresolved) {
        for (self.store.types.items) |sib| {
            if (sib == ty) continue;
            if (sib.kind != .closure) continue;
            if (sib.lambda_node != ty.lambda_node) continue;
            if (sib.ret != null and sib.ret.?.kind != .unknown) {
                ty.params = sib.params;
                ty.ret = sib.ret;
                break;
            }
        }
    }

    // Register this fully-resolved closure type so the driver emits a matching
    // named `__ZyClosureN` struct. Dedupe by closure_id (a def may be visited
    // more than once during emission).
    var already = false;
    for (self.nested_closures.items) |nc| {
        if (nc.closure_id == ty.closure_id) {
            already = true;
            break;
        }
    }
    if (!already) try self.nested_closures.append(self.arena, ty);

    // Emit the struct literal that instantiates the named closure type with
    // its captured values. The named struct itself is emitted at module scope.
    const struct_name = try types.zigTypeName(self.arena, ty); // __ZyClosureN
    // The name holds what every `def` of it gives (two in two branches: a
    // dynamic value), declared before them when the branches need it.
    const declared: *Type = self.m.declTypeOf(node, fd.name) orelse ty;
    const conv = !declared.eql(ty);
    try self.writeIndent();
    if (scope.has(fd.name) and self.addr_taken.contains(fd.name)) {
        // (A cell declared before it, for a closure that calls it before
        // this `def` runs: written through.)
        try self.w("{s}.* = ", .{try self.sanitizeIdent(fd.name)});
    } else if (scope.has(fd.name)) {
        try self.w("{s} = ", .{try self.sanitizeIdent(fd.name)});
    } else if (conv) {
        try self.w("var {s}: {s} = ", .{ try self.sanitizeIdent(fd.name), try types.zigTypeName(self.arena, declared) });
    } else try self.w("const {s} = ", .{try self.sanitizeIdent(fd.name)});
    const target_tn = try types.zigTypeName(self.arena, if (scope.lookup(fd.name)) |st| st else declared);
    const conv_any = scope.has(fd.name) or conv;
    if (conv_any) try self.w("__zy_conv_as({s}, ", .{target_tn});
    try self.w("{s}{{ ", .{struct_name});
    for (ty.capture_names, 0..) |cname, i| {
        if (i > 0) try self.ws(", ");
        // The capture *field* name is always plain. The *value* is read from
        // the enclosing scope: normally a local of the same name, but when this
        // nested def is itself emitted inside another closure's `call` body and
        // the name is one of that outer closure's captures, it must be read via
        // `self.<name>` (the outer closure's struct field). This is what makes
        // multi-level capture work (e.g. `repeat > deco > wrapper` threading
        // `n` down two levels).
        // (The field by its plain name; the local by whatever it is called
        // here: in a generator's body, a field of its frame, `self.<name>`.)
        const field = try self.fieldIdent(cname);
        const local = try self.sanitizeIdent(cname);
        const byref_here = capturedByRef(ty, cname);
        if (self.cur_captures != null and self.cur_captures.?.contains(cname)) {
            // Si aquí fuera ya es un puntero (esta función anidada está dentro
            // de otra que lo captura por referencia), se pasa tal cual.
            if (byref_here and !self.captureIsPtr(cname)) {
                try self.w(".{s} = &{s}.{s}", .{ field, self.capture_recv, field });
            } else {
                try self.w(".{s} = {s}.{s}", .{ field, self.capture_recv, field });
            }
        } else if (byref_here) {
            // Ya es una celda (un puntero al montón): se pasa tal cual.
            try self.w(".{s} = {s}", .{ field, local });
        } else if (ty.capture_types[i].kind == .dynamic and (if (scope.lookup(cname)) |ot| ot.kind == .instance and ot.is_class_ref else false)) {
            // A class: its class object.
            try self.w(".{s} = __zy_conv_as(ZyAny, {s})", .{ field, local });
        } else {
            try self.w(".{s} = {s}", .{ field, local });
        }
    }
    // A new object each time the `def` runs: a new dict of attributes.
    const has_dict = @import("../fattrs.zig").closureHasDict(self, ty);
    if (has_dict) try self.w("{s}.__zy_attrs = __zy_fattrs_new()", .{if (ty.capture_names.len > 0) ", " else ""});
    // And its defaults, evaluated now (`lambda.keepsDefault`).
    var any_field = ty.capture_names.len > 0 or has_dict;
    for (fd.params, 0..) |prm, i| if (@import("../lambda.zig").keepsDefault(node, i)) {
        try self.w("{s}.__dflt{d} = ", .{ if (any_field) ", " else "", i });
        try self.emitCoerced(prm.default.?, try @import("../lambda.zig").dfltType(self, prm), scope);
        any_field = true;
    };
    try self.ws(" }");
    if (conv_any) try self.ws(")");
    try self.ws(";\n");
    // (A function never called is no error in Python.)
    if (!scope.has(fd.name)) {
        try self.writeIndent();
        try self.w("_ = &{s};\n", .{try self.sanitizeIdent(fd.name)});
    }

    // Register the closure's name in the enclosing scope so later references
    // (calls, returns) resolve to its type.
    if (!scope.has(fd.name)) try scope.put(fd.name, if (conv) declared else ty);
}


/// The free variables of a function's body, as Python decides them: every
/// name its statements read (and the defs, classes, lambdas and
/// comprehensions nested in them read without binding) that is none of
/// `locals` and that the enclosing scope has. `localsOf` gives a body's
/// locals, decided for the whole body.
pub fn collectFreeVarsStmt(
    self: *Codegen,
    node: *Node,
    scope: *Scope,
    locals: *std.StringHashMap(void),
    out: *std.StringHashMap(void),
) CodegenError!void {
    switch (node.kind) {
        .identifier, .lambda_expr => try lambda.collectFreeVars(self, node, scope, locals, out),
        .function_def => {
            const fd = node.data.function_def;
            // (Its decorators and defaults run here.)
            for (fd.decorators) |d| try collectFreeVarsStmt(self, d, scope, locals, out);
            for (fd.params) |p| if (p.default) |d| try collectFreeVarsStmt(self, d, scope, locals, out);
            var inner = try localsOf(self, locals, fd.params, fd.name, fd.body);
            for (fd.body) |st| try collectFreeVarsStmt(self, st, scope, &inner, out);
        },
        .class_def => {
            const cd = node.data.class_def;
            for (cd.decorators) |d| try collectFreeVarsStmt(self, d, scope, locals, out);
            // The class body reads in a scope of its own; its methods do not
            // see its names.
            var body_locals = try localsOf(self, locals, &.{}, "", cd.class_attrs);
            for (cd.class_attrs) |st| try collectFreeVarsStmt(self, st, scope, &body_locals, out);
            for (cd.methods) |m| try collectFreeVarsStmt(self, m, scope, locals, out);
        },
        .list_comp, .set_comp, .dict_comp => {
            // Its loop variables are its own.
            const clauses = switch (node.kind) {
                .list_comp => node.data.list_comp.clauses,
                .set_comp => node.data.set_comp.clauses,
                else => node.data.dict_comp.clauses,
            };
            var inner = try copyNames(self, locals);
            for (clauses) |cl| try putTargetNames(&inner, cl.var_name);
            try eachChildFree(self, node, scope, &inner, out);
        },
        else => try eachChildFree(self, node, scope, locals, out),
    }
}

fn eachChildFree(self: *Codegen, node: *Node, scope: *Scope, locals: *std.StringHashMap(void), out: *std.StringHashMap(void)) CodegenError!void {
    const Ctx = struct { cg: *Codegen, scope: *Scope, locals: *std.StringHashMap(void), out: *std.StringHashMap(void), err: ?CodegenError = null };
    const visit = struct {
        fn f(c: *Ctx, x: *Node) void {
            if (c.err != null) return;
            collectFreeVarsStmt(c.cg, x, c.scope, c.locals, c.out) catch |e| {
                c.err = e;
            };
        }
    }.f;
    var ctx = Ctx{ .cg = self, .scope = scope, .locals = locals, .out = out };
    ast.forEachChild(node, &ctx, visit);
    if (ctx.err) |e| return e;
}

fn copyNames(self: *Codegen, from: *std.StringHashMap(void)) CodegenError!std.StringHashMap(void) {
    var m = std.StringHashMap(void).init(self.arena);
    var it = from.keyIterator();
    while (it.next()) |k| try m.put(k.*, {});
    return m;
}

/// A loop target as the parser keeps it (`x`, or `a, b` for an unpacking):
/// each name.
fn putTargetNames(m: *std.StringHashMap(void), target: []const u8) CodegenError!void {
    var it = std.mem.tokenizeAny(u8, target, ", ()[]*");
    while (it.next()) |n| try m.put(n, {});
}

/// The locals of a body: those of the scopes around it (`outer`: not free
/// here either), its parameters and name, and every name it binds
/// (`ast.forEachBound`) — except what it declares `nonlocal`; what it
/// declares `global` is no capture either.
pub fn localsOf(self: *Codegen, outer: *std.StringHashMap(void), params: []const ast.Param, name: []const u8, body: []const *Node) CodegenError!std.StringHashMap(void) {
    var m = try copyNames(self, outer);
    for (params) |p| try m.put(p.name, {});
    if (name.len > 0) try m.put(name, {});
    const B = struct {
        m: *std.StringHashMap(void),
        nonlocal: std.StringHashMap(void),
        fn bound(b: *@This(), n: []const u8) void {
            b.m.put(n, {}) catch {};
        }
        fn decl(b: *@This(), n: []const u8, global: bool) void {
            if (global) b.m.put(n, {}) catch {} else b.nonlocal.put(n, {}) catch {};
        }
    };
    var b = B{ .m = &m, .nonlocal = std.StringHashMap(void).init(self.arena) };
    for (body) |st| ast.forEachBound(st, &b, B.bound);
    for (body) |st| ast.forEachOuterDecl(st, &b, B.decl);
    var it = b.nonlocal.keyIterator();
    while (it.next()) |k| _ = m.remove(k.*);
    return m;
}

// ---------------------------------------------------------------------------
// Escape de parámetros entre funciones (FASE E, nivel 0).
//
// El análisis de escape de un bucle sabe decidir si un contenedor creado en la
// iteración sigue vivo después de ella, pero se rendía en cuanto el nombre
// entraba en una llamada: pasarlo a una función cualquiera había que darlo por
// retenido. Eso deja sin liberar el caso más común de todos:
//
//     for i in range(n):
//         fila = [i, i * 2]
//         total += suma(fila)
//
// La monomorfización hace la pregunta contestable: cada llamada tiene **un**
// cuerpo concreto, con tipos concretos, así que se puede mirar qué hace ese
// cuerpo con cada parámetro. La respuesta es la misma pregunta que ya se hacía
// dentro del bucle —¿queda el nombre guardado en algún sitio que sobreviva al
// bloque?— aplicada al cuerpo de la función.
//
// Se resuelve por punto fijo empezando por "no escapa" y subiendo: una función
// recursiva depende de sí misma, y el menor punto fijo es la respuesta correcta
// para una pregunta de la forma "¿puede escapar?". Lo que no se sabe resolver
// —una llamada a algo que no está en la tabla, un closure— se da por escape.


/// ¿Se captura este nombre por puntero en ese closure?
pub fn capturedByRef(clos: *types.Type, name: []const u8) bool {
    for (clos.capture_by_ref) |n| {
        if (std.mem.eql(u8, n, name)) return true;
    }
    return false;
}


/// Python lee una variable capturada al **llamar** a la función que la
/// captura, no al crearla: `x = 1; f = lambda: x; x = 2; f()` da 2. Una
/// variable de esta función que una lambda o una función anidada lee y que
/// se vuelve a asignar vive en una celda (`addr_taken`) que comparten.
///
/// Solo las que se declaran en el nivel de la función y se atan con
/// asignaciones simples (las demás formas de atar no pasan por la celda).
pub fn markLateBound(self: *Codegen, body: []*Node) CodegenError!void {
    var names = std.StringHashMap(void).init(self.arena);
    try lateBoundNames(self, body, &names);
    var it = names.keyIterator();
    while (it.next()) |k| try self.addr_taken.put(k.*, {});
}

/// The names of `markLateBound`: read by a nested function or lambda of
/// `body` and bound again in it.
/// Whether `body` declares `name` `nonlocal` or `global` (then it is not
/// one of its locals).
fn declaresOuter(body: []*Node, name: []const u8) bool {
    const D = struct {
        name: []const u8,
        hit: bool = false,
        fn go(d: *@This(), n: *Node) void {
            if (d.hit) return;
            if (n.kind == .nonlocal_stmt or n.kind == .global_stmt) {
                const names = if (n.kind == .nonlocal_stmt) n.data.nonlocal_stmt.names else n.data.global_stmt.names;
                for (names) |x| if (std.mem.eql(u8, x, d.name)) {
                    d.hit = true;
                };
                return;
            }
            if (n.kind == .function_def or n.kind == .class_def or n.kind == .lambda_expr) return;
            ast.forEachChild(n, d, go);
        }
    };
    var d = D{ .name = name };
    for (body) |st| D.go(&d, st);
    return d.hit;
}

pub fn lateBoundNames(self: *Codegen, body: []*Node, out: *std.StringHashMap(void)) CodegenError!void {
    const Clos = struct {
        const Self = @This();
        a: std.mem.Allocator,
        reads: std.StringHashMap(void),
        has_yield: bool = false,
        fn closureReads(c: *@This(), n: *Node, bound: *std.StringHashMap(void)) void {
            if (n.kind == .identifier) {
                if (!bound.contains(n.data.identifier.name)) c.reads.put(n.data.identifier.name, {}) catch {};
                return;
            }
            const R = struct {
                c: *Self,
                bound: *std.StringHashMap(void),
                fn go(r: *@This(), x: *Node) void {
                    r.c.closureReads(x, r.bound);
                }
            };
            var r = R{ .c = c, .bound = bound };
            ast.forEachChild(n, &r, R.go);
        }
        fn find(c: *@This(), n: *Node) void {
            if (n.kind == .yield_expr) c.has_yield = true;
            if (n.kind == .lambda_expr or n.kind == .function_def) {
                var bound = std.StringHashMap(void).init(c.a);
                if (n.kind == .lambda_expr) {
                    for (n.data.lambda_expr.params) |p| bound.put(p.name, {}) catch {};
                    if (desugar.copy_captures.get(n)) |cc| for (cc) |x| bound.put(x, {}) catch {};
                    c.closureReads(n.data.lambda_expr.body, &bound);
                } else {
                    for (n.data.function_def.params) |p| bound.put(p.name, {}) catch {};
                    // (Every name the def binds anywhere is its own local, as
                    // Python decides: `name, w, v = items[k]`, a loop's
                    // variable, a nested block's assignment; not what it
                    // declares `nonlocal`/`global`.)
                    var locals = @import("../../desugar/functions_and_values.zig").NameSet.init(c.a);
                    @import("../../desugar/functions_and_values.zig").boundNames(c.a, n.data.function_def.body, &locals) catch {};
                    for (locals.keys()) |k| if (!declaresOuter(n.data.function_def.body, k)) bound.put(k, {}) catch {};
                    for (n.data.function_def.body) |st| c.closureReads(st, &bound);
                }
                return;
            }
            ast.forEachChild(n, c, find);
        }
    };
    var cl = Clos{ .a = self.arena, .reads = std.StringHashMap(void).init(self.arena) };
    for (body) |st| cl.find(st);
    if (cl.has_yield or cl.reads.count() == 0) return;
    var it = cl.reads.keyIterator();
    while (it.next()) |kp| {
        const name = kp.*;
        var n_assign: usize = 0;
        var other = false;
        for (body) |st| countBinds(st, name, &n_assign, &other);
        // Dentro de un bucle, una sola asignación ya se repite.
        if (n_assign == 1) for (body) |st| if (assignedInLoop(st, name, false)) {
            n_assign = 2;
        };
        if (other or n_assign < 2) continue;
        try out.put(name, {});
    }
}


/// ¿Se asigna `name` dentro de un bucle (fuera de funciones anidadas)?
pub fn assignedInLoop(n: *Node, name: []const u8, in_loop: bool) bool {
    switch (n.kind) {
        .function_def, .lambda_expr, .class_def => return false,
        .assign => if (in_loop and n.data.assign.target_node == null and std.mem.eql(u8, n.data.assign.target, name)) return true,
        else => {},
    }
    const C = struct {
        name: []const u8,
        in_loop: bool,
        found: bool = false,
        fn go(c: *@This(), x: *Node) void {
            if (!c.found and assignedInLoop(x, c.name, c.in_loop)) c.found = true;
        }
    };
    var c = C{ .name = name, .in_loop = in_loop or n.kind == .for_stmt or n.kind == .while_stmt };
    ast.forEachChild(n, &c, C.go);
    return c.found;
}


/// Cuenta las asignaciones simples (`x = ...`, `x += ...`) a `name` y marca
/// `other` si se ata de otra forma (un `for`, un desempaquetado, un `with`,
/// un `except ... as`, `:=`, `del`, `global`/`nonlocal`).
pub fn countBinds(n: *Node, name: []const u8, count: *usize, other: *bool) void {
    switch (n.kind) {
        .function_def, .lambda_expr, .class_def => return,
        .assign => {
            const a = n.data.assign;
            if (a.target_node == null and std.mem.eql(u8, a.target, name)) count.* += 1;
            for (a.extra_targets) |t| if (t.kind == .identifier and std.mem.eql(u8, t.data.identifier.name, name)) {
                other.* = true;
            };
        },
        .aug_assign => if (n.data.aug_assign.target_node == null and std.mem.eql(u8, n.data.aug_assign.target, name)) {
            count.* += 1;
        },
        .for_stmt => if (std.mem.eql(u8, n.data.for_stmt.var_name, name)) {
            other.* = true;
        },
        .tuple_unpack => for (n.data.tuple_unpack.targets) |t| if (std.mem.eql(u8, t, name)) {
            other.* = true;
        },
        .walrus_expr => if (std.mem.eql(u8, n.data.walrus_expr.name, name)) {
            other.* = true;
        },
        .with_stmt => for (n.data.with_stmt.items) |item| if (item.var_name) |vn| if (std.mem.eql(u8, vn, name)) {
            other.* = true;
        },
        .try_stmt => for (n.data.try_stmt.handlers) |h| if (h.name) |hn| if (std.mem.eql(u8, hn, name)) {
            other.* = true;
        },
        .global_stmt => for (n.data.global_stmt.names) |g| if (std.mem.eql(u8, g, name)) {
            other.* = true;
        },
        .nonlocal_stmt => for (n.data.nonlocal_stmt.names) |g| if (std.mem.eql(u8, g, name)) {
            other.* = true;
        },
        .del_stmt => other.* = true,
        else => {},
    }
    const C = struct {
        name: []const u8,
        count: *usize,
        other: *bool,
        fn go(c: *@This(), x: *Node) void {
            countBinds(x, c.name, c.count, c.other);
        }
    };
    var c = C{ .name = name, .count = count, .other = other };
    ast.forEachChild(n, &c, C.go);
}


/// Los nombres que un cuerpo declara `nonlocal`, incluidos los de sus bloques.
pub fn collectNonlocalNames(self: *Codegen, st: *Node, out: *std.ArrayList([]const u8)) CodegenError!void {
    const C = struct {
        a: std.mem.Allocator,
        out: *std.ArrayList([]const u8),
        fn put(c: *@This(), n: []const u8, global: bool) void {
            if (global) return;
            for (c.out.items) |o| if (std.mem.eql(u8, o, n)) return;
            c.out.append(c.a, n) catch {};
        }
    };
    var c = C{ .a = self.arena, .out = out };
    ast.forEachOuterDecl(st, &c, C.put);
}


/// Marca como mutables los nombres que una función anidada de este bloque
/// declara `nonlocal`: se captura su dirección, y Zig no deja tomar la de un
/// `const`.
pub fn markNonlocalTargets(self: *Codegen, body: []*Node) CodegenError!void {
    // `addr(x)` (`zython.lowlevel`): `x` has to be a variable.
    const A = struct {
        cg: *Codegen,
        fn visit(v: @This(), n: *Node) void {
            if (n.kind == .call and n.data.call.callee.kind == .identifier and
                std.mem.eql(u8, n.data.call.callee.data.identifier.name, "__zy_zython_lowlevel_addr") and
                n.data.call.args.len == 1 and n.data.call.args[0].kind == .identifier)
                v.cg.ll_addr.put(n.data.call.args[0].data.identifier.name, {}) catch {};
            ast.forEachChild(n, v, visit);
        }
    };
    for (body) |st| A.visit(.{ .cg = self }, st);
    // The functions defined anywhere in the block, also under an `if`, a
    // loop or a `try` (`if maxsize == 0: def wrapper(): ...`): the name they
    // declare `nonlocal` is this function's whatever branch defines them,
    // and its declaration (hoisted before the branches) is its cell.
    const D = struct {
        cg: *Codegen,
        err: ?CodegenError = null,
        fn visit(v: *@This(), n: *Node) void {
            switch (n.kind) {
                .function_def => {
                    var names = std.ArrayList([]const u8).empty;
                    for (n.data.function_def.body) |b| collectNonlocalNames(v.cg, b, &names) catch |e| {
                        v.err = e;
                        return;
                    };
                    for (names.items) |nm| v.cg.addr_taken.put(nm, {}) catch |e| {
                        v.err = e;
                        return;
                    };
                },
                // (A class body is a scope of its own.)
                .class_def, .lambda_expr => {},
                else => ast.forEachChild(n, v, visit),
            }
        }
    };
    var d = D{ .cg = self };
    for (body) |st| D.visit(&d, st);
    if (d.err) |e| return e;
}

// ---------------------------------------------------------------------------
// Estrechamiento por flujo de los opcionales.
//
// Después de `if x is None: return` (o `raise`, o `continue`, o `break`), el
// resto del bloque sabe que `x` no es `None`; y dentro de `if x is not None:`
// también. Sin esto, cada lectura a través de un opcional paga una comprobación
// que ya está demostrada, y —lo que importa más— el programa no puede expresar
// el idioma más común de Python con valores opcionales sin coste.
//
// El análisis es deliberadamente simple y conservador: solo reconoce la
// comparación directa contra `None` de un **nombre**, y cualquier reasignación
// de ese nombre lo saca del conjunto. Lo que no reconoce, no lo estrecha: una
// comprobación de más es una lentitud, una de menos es un fallo.
