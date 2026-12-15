//! Whether a value is freshly created here (a new container, instance or
//! string) and nothing else holds it: the basis for freeing it early.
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

pub fn pureRecv(e: *Node) bool {
    return switch (e.kind) {
        .identifier => true,
        .member => pureRecv(e.data.member.target),
        .index => pureRecv(e.data.index.target) and pureExpr(e.data.index.index),
        else => false,
    };
}


pub fn freshContainerPub(self: *Codegen, e: *Node, t: ?*Type) bool {
    return freshContainer(self, e, t);
}


pub fn freshInstancePub(self: *Codegen, e: *Node, t: ?*Type) bool {
    return freshInstance(self, e, t);
}


pub fn freshStringPub(self: *Codegen, e: *Node, t: ?*Type) bool {
    return freshString(self, e, t);
}


pub fn bornFreshStrPub(self: *Codegen, body: []*Node, name: []const u8) bool {
    return bornFreshStr(self, body, name);
}


pub fn strEscapesBlockPub(self: *Codegen, body: []*Node, name: []const u8) bool {
    return strEscapesBlock(self, body, name);
}


pub fn freshContainer(self: *Codegen, e: *Node, t: ?*Type) bool {
    const ty = t orelse return false;
    switch (ty.kind) {
        .list, .dict, .set, .bytearray, .bytes => {},
        else => return false,
    }
    return switch (e.kind) {
        // Literales y comprehensions: almacenamiento recién reservado.
        .list, .dict, .set, .list_comp, .dict_comp, .set_comp => true,
        // `xs[a:b]` copia (Python también), igual que `xs + ys`. A `bytes`
        // slice with step 1 is a view of the original's storage.
        .slice => ty.kind != .bytes,
        .binary_op => e.data.binary_op.op == .add or e.data.binary_op.op == .mul,
        .call => blk: {
            const c = e.data.call;
            // `list(...)`, `dict(...)`, `set(...)`, `sorted(...)` construyen uno
            // nuevo; `xs.copy()` también.
            if (c.callee.kind == .identifier) {
                const n = c.callee.data.identifier.name;
                if (std.mem.eql(u8, n, "list") or std.mem.eql(u8, n, "dict") or
                    std.mem.eql(u8, n, "set") or std.mem.eql(u8, n, "sorted") or
                    std.mem.eql(u8, n, "bytearray") or std.mem.eql(u8, n, "bytes")) break :blk true;
            }
            if (c.callee.kind == .member) {
                if (std.mem.eql(u8, c.callee.data.member.name, "copy")) break :blk true;
                // `s.split(...)` siempre arma una lista nueva (sus elementos son
                // vistas dentro de `s`; soltar la lista no las toca).
                if (std.mem.eql(u8, c.callee.data.member.name, "split")) {
                    const rt = self.typeOf(c.callee.data.member.target) orelse break :blk false;
                    if (rt.kind == .string) break :blk true;
                }
            }
            // Una llamada a una función del programa que **construye** el
            // contenedor y no se queda con él: quien la llama es el único
            // dueño, así que puede devolver el almacenamiento. Es el caso más
            // común con diferencia —una función que arma una lista y la
            // devuelve— y sin él un bucle que la llama por fotograma fuga todo
            // lo que construye.
            break :blk callReturnsFresh(self, c);
        },
        else => false,
    };
}


/// ¿La función a la que llama `c` devuelve un contenedor recién construido del
/// que no se queda ninguna referencia?
///
/// Se mira su cuerpo: cada `return` tiene que devolver un nombre asignado ahí
/// mismo desde un constructor de contenedor, y ese nombre no puede escaparse
/// por ningún otro sitio —ni a un campo, ni dentro de otro contenedor, ni a
/// otra llamada—. Ante la duda, false: una fuga es invisible, un
/// use-after-free no.
pub fn callReturnsFresh(self: *Codegen, c: ast.Call) bool {
    const fd = calleeDef(self, c) orelse return false;
    const body = fd.data.function_def.body;
    var returns: usize = 0;
    for (body) |st| {
        if (!returnsFreshIn(self, st, body, &returns)) return false;
    }
    return returns > 0;
}


/// La definición de la función (o del método) a la que apunta una llamada.
pub fn calleeDef(self: *Codegen, c: ast.Call) ?*Node {
    if (c.callee.kind == .identifier) {
        const nm = c.callee.data.identifier.name;
        if (self.m.instanceNamed(nm)) |inst| return self.m.funcs.get(inst.base_name);
        return self.m.funcs.get(nm);
    }
    if (c.callee.kind == .member) {
        const recv_ty = self.typeOf(c.callee.data.member.target) orelse return null;
        const inst_ty = if (recv_ty.kind == .optional) (recv_ty.elem orelse return null) else recv_ty;
        if (inst_ty.kind != .instance) return null;
        return self.m.classMethod(inst_ty.class_name, c.callee.data.member.name);
    }
    return null;
}


/// Recorre una sentencia buscando `return`s y comprobando que lo que devuelven
/// es un contenedor construido en esta misma función y sin otra referencia.
pub fn returnsFreshIn(self: *Codegen, st: *Node, body: []*Node, n: *usize) bool {
    switch (st.kind) {
        .return_stmt => {
            const v = st.data.return_stmt.value orelse return false;
            const vt = self.typeOf(v);
            // Devuelve directamente algo recién construido.
            if (freshContainer(self, v, vt)) {
                n.* += 1;
                return true;
            }
            if (v.kind != .identifier) return false;
            const name = v.data.identifier.name;
            // El nombre tiene que nacer aquí de un constructor...
            var born = false;
            for (body) |s2| {
                if (s2.kind != .assign or s2.data.assign.target_node != null) continue;
                if (!std.mem.eql(u8, s2.data.assign.target, name)) continue;
                if (!freshContainer(self, s2.data.assign.value, self.typeOf(s2.data.assign.value))) return false;
                born = true;
            }
            if (!born) return false;
            // ...y no puede salir por ningún otro camino que este `return`.
            if (contEscapesExceptReturn(self, body, name)) return false;
            n.* += 1;
            return true;
        },
        .if_stmt => {
            const f = st.data.if_stmt;
            for (f.then_body) |s2| if (!returnsFreshIn(self, s2, body, n)) return false;
            if (f.else_body) |eb| for (eb) |s2| if (!returnsFreshIn(self, s2, body, n)) return false;
            return true;
        },
        .while_stmt => {
            for (st.data.while_stmt.body) |s2| if (!returnsFreshIn(self, s2, body, n)) return false;
            return true;
        },
        .for_stmt => {
            for (st.data.for_stmt.body) |s2| if (!returnsFreshIn(self, s2, body, n)) return false;
            return true;
        },
        .with_stmt => {
            for (st.data.with_stmt.body) |s2| if (!returnsFreshIn(self, s2, body, n)) return false;
            return true;
        },
        // Un `match` puede devolver desde cualquiera de sus casos.
        .match_stmt => {
            for (st.data.match_stmt.cases) |cs| {
                for (cs.body) |s2| if (!returnsFreshIn(self, s2, body, n)) return false;
            }
            return true;
        },
        // Un `try` puede saltarse a media construcción: no se razona sobre él.
        .try_stmt => return false,
        else => return true,
    }
}


/// Como `contEscapesBlock`, pero sin contar el `return` del propio nombre: por
/// ahí es justo por donde queremos que salga.
pub fn contEscapesExceptReturn(self: *Codegen, body: []*Node, name: []const u8) bool {
    for (body) |st| {
        if (st.kind == .return_stmt) {
            const v = st.data.return_stmt.value orelse continue;
            if (v.kind == .identifier and std.mem.eql(u8, v.data.identifier.name, name)) continue;
        }
        if (contEscapesStmt(self, st, name, false)) return true;
    }
    return false;
}


/// ¿La expresión construye una instancia nueva de la que nadie más es dueña?
///
/// Solo el constructor: `Foo(...)`. Un `x = otro` comparte el objeto (semántica
/// de referencia de Python) y devolverlo al pool destruiría el del otro.
///
/// Que el **tipo** del resultado sea una clase conocida no basta, y creerlo
/// costaba caro: `c = sample_stops(stops, t)` devuelve un `Color`, pero el que
/// ya vive dentro de la lista de paradas. Liberarlo al final de la vuelta lo
/// devolvía al pool con su dueño aún apuntando a él, y la siguiente reserva
/// escribía encima. Lo que decide es a **quién se llama**, no qué se recibe.
pub fn freshInstance(self: *Codegen, e: *Node, t: ?*Type) bool {
    const ty = t orelse return false;
    // A value of no fixed type made by a call that only ever returns newly
    // built objects (`build(d)` returning `Add(...)` or `Num(...)`).
    if (ty.kind == .dynamic) {
        if (e.kind != .call) return false;
        if (e.data.call.callee.kind == .member) {
            const mn = @import("function_local_frees.zig").calleeMangled(self, e.data.call) orelse return false;
            for (self.m.methods.items) |mi| if (std.mem.eql(u8, mi.mangled_name, mn)) {
                if (mi.ret.kind != .dynamic or mi.is_property) return false;
                return callReturnsFreshInst(self, mi);
            };
            return false;
        }
        if (e.data.call.callee.kind != .identifier) return false;
        const dn = e.data.call.callee.data.identifier.name;
        for (self.m.instances.items) |inst| if (std.mem.eql(u8, inst.mangled_name, dn)) {
            if (inst.ret.kind != .dynamic) return false;
            return callReturnsFreshInst(self, inst);
        };
        return false;
    }
    if (ty.kind != .instance or ty.is_class_ref) return false;
    if (e.kind != .call) return false;
    const c = e.data.call;
    // `self.term()` / `obj.make()`: a method whose returns are all newly
    // built objects.
    if (c.callee.kind == .member) {
        const mn = @import("function_local_frees.zig").calleeMangled(self, c) orelse return false;
        for (self.m.methods.items) |mi| if (std.mem.eql(u8, mi.mangled_name, mn)) {
            if (mi.ret.kind == .generator or mi.is_property) return false;
            return callReturnsFreshInst(self, mi);
        };
        return false;
    }
    if (c.callee.kind != .identifier) return false;
    const nm = c.callee.data.identifier.name;
    if (self.m.classes.contains(nm)) return initKeepsSelf(self, nm) == false;
    // La llamada puede llevar ya el nombre especializado; se mira de qué
    // función salió.
    for (self.m.instances.items) |inst| {
        if (std.mem.eql(u8, inst.mangled_name, nm)) {
            if (self.m.classes.contains(inst.base_name)) return initKeepsSelf(self, inst.base_name) == false;
            // Una función del programa cuyos `return` son todos instancias
            // recién construidas (`def make(d): return Node(...)`): quien la
            // llama es el único dueño de lo que devuelve.
            return callReturnsFreshInst(self, inst);
        }
    }
    return false;
}


/// ¿Se guarda `__init__` su `self` en algún sitio? (Un constructor que se
/// registra en una lista global no devuelve un objeto de un solo dueño.)
pub fn initKeepsSelf(self: *Codegen, class_name: []const u8) bool {
    for (self.m.methods.items) |mi| {
        if (!std.mem.eql(u8, mi.class_name, class_name) or !std.mem.eql(u8, mi.method_name, "__init__")) continue;
        if (mi.params.len == 0) return true;
        // Escribir en sus campos (`self.x = v`) no es guardarse `self`.
        return instEscapesBlock(self, mi.body, mi.params[0].name);
    }
    // Sin `__init__` propio no hay nada que se lo guarde.
    return false;
}


/// What `callReturnsFreshInst` reads of a function or a method.
pub const FnView = struct { ret: *types.Type, body: []*Node, params: []mono.ParamBinding };

pub fn callReturnsFreshInst(self: *Codegen, inst0: anytype) bool {
    const inst = FnView{ .ret = inst0.ret, .body = inst0.body, .params = inst0.params };
    // (Of no fixed type: objects of several classes, each one newly built,
    // `return Add(a, b)` / `return Num(v)`.)
    if ((inst.ret.kind != .instance or inst.ret.is_class_ref) and inst.ret.kind != .dynamic) return false;
    if (self.fresh_str_depth >= 6) return false;
    self.fresh_str_depth += 1;
    defer self.fresh_str_depth -= 1;
    var n: usize = 0;
    const saved = fresh_ret_inst;
    fresh_ret_inst = &inst;
    defer fresh_ret_inst = saved;
    for (inst.body) |st| if (!returnsFreshInstIn(self, st, &n)) return false;
    return n > 0;
}

/// The function whose returns `returnsFreshInstIn` is judging (for `return
/// n` of one of its locals).
var fresh_ret_inst: ?*const FnView = null;

/// `return n` with `n` a local of `inst` (no parameter) that only ever holds
/// a newly built object (`n = TNode(v)` before filling its fields) and goes
/// nowhere else than out by its `return`s: the caller is its only owner.
fn freshLocalReturned(self: *Codegen, inst: *const FnView, name: []const u8) bool {
    for (inst.params) |p| if (std.mem.eql(u8, p.name, name)) return false;
    var assigned = false;
    if (!localAssignsFresh(self, inst.body, name, &assigned) or !assigned) return false;
    return !escapesBesidesReturn(self, inst.body, name);
}

pub fn localAssignsFreshPub(self: *Codegen, body: []*Node, name: []const u8, assigned: *bool) bool {
    return localAssignsFresh(self, body, name, assigned);
}

/// Every assignment to `name` in `body` (nested blocks too) is a newly built
/// object; `assigned` tells whether there is one.
fn localAssignsFresh(self: *Codegen, body: []*Node, name: []const u8, assigned: *bool) bool {
    for (body) |st| switch (st.kind) {
        .assign => {
            const a = st.data.assign;
            if (a.target_node == null and std.mem.eql(u8, a.target, name)) {
                if (!freshInstance(self, a.value, self.typeOf(a.value))) return false;
                assigned.* = true;
            }
            // (Unpacking into it, `n, m = ...`: not a fresh object.)
            if (a.target_node) |tn| if (tn.kind == .tuple) for (tn.data.tuple.elements) |e| if (isNamed(e, name)) return false;
        },
        .aug_assign => if (st.data.aug_assign.target_node == null and std.mem.eql(u8, st.data.aug_assign.target, name)) return false,
        .if_stmt => {
            if (!localAssignsFresh(self, st.data.if_stmt.then_body, name, assigned)) return false;
            if (st.data.if_stmt.else_body) |eb| if (!localAssignsFresh(self, eb, name, assigned)) return false;
        },
        .while_stmt => if (!localAssignsFresh(self, st.data.while_stmt.body, name, assigned)) return false,
        .for_stmt => {
            if (std.mem.eql(u8, st.data.for_stmt.var_name, name)) return false;
            if (!localAssignsFresh(self, st.data.for_stmt.body, name, assigned)) return false;
        },
        // (Bound any other way, by a `with`, an `except`, a nested `def`:
        // not known to be fresh.)
        .with_stmt, .try_stmt, .function_def, .class_def, .match_stmt => return false,
        else => {},
    };
    return true;
}

/// A call of a class's constructor (by its name or its specialized one) whose
/// `__init__` does not keep `self`.
pub fn isCtorCall(self: *Codegen, e: *Node) bool {
    if (e.kind != .call or e.data.call.callee.kind != .identifier) return false;
    if (e.data.call.kwargs.len != 0 or e.data.call.star_args != null) return false;
    const nm = e.data.call.callee.data.identifier.name;
    if (self.m.classes.contains(nm)) return !initKeepsSelf(self, nm);
    for (self.m.instances.items) |inst| if (std.mem.eql(u8, inst.mangled_name, nm)) {
        if (self.m.classes.contains(inst.base_name)) return !initKeepsSelf(self, inst.base_name);
        return false;
    };
    return false;
}

/// Whether `name` escapes `body` by anything but a `return name`.
pub fn escapesBesidesReturn(self: *Codegen, body: []*Node, name: []const u8) bool {
    for (body) |st| switch (st.kind) {
        // `name = Bin(op, name, rhs)`: the old value goes into the new
        // object, which `name` then holds (the caller gets both).
        .assign => if (st.data.assign.target_node == null and std.mem.eql(u8, st.data.assign.target, name) and isCtorCall(self, st.data.assign.value)) {
            for (st.data.assign.value.data.call.args) |a| if (!isNamed(a, name) and contEscapesExpr(self, a, name, true)) return true;
        } else {
            if (contEscapesStmt(self, st, name, true)) return true;
            if (receiverRetainedStmt(self, st, name)) return true;
        },
        .return_stmt => if (st.data.return_stmt.value) |v| {
            if (!isNamed(v, name) and contEscapesExpr(self, v, name, true)) return true;
        },
        .if_stmt => {
            if (contEscapesExpr(self, st.data.if_stmt.cond, name, true)) return true;
            if (escapesBesidesReturn(self, st.data.if_stmt.then_body, name)) return true;
            if (st.data.if_stmt.else_body) |eb| if (escapesBesidesReturn(self, eb, name)) return true;
        },
        .while_stmt => {
            if (contEscapesExpr(self, st.data.while_stmt.cond, name, true)) return true;
            if (escapesBesidesReturn(self, st.data.while_stmt.body, name)) return true;
        },
        .for_stmt => {
            if (contEscapesExpr(self, st.data.for_stmt.iter, name, true)) return true;
            if (escapesBesidesReturn(self, st.data.for_stmt.body, name)) return true;
        },
        else => {
            if (contEscapesStmt(self, st, name, true)) return true;
            if (receiverRetainedStmt(self, st, name)) return true;
        },
    };
    return false;
}


pub fn returnsFreshInstIn(self: *Codegen, st: *Node, n: *usize) bool {
    switch (st.kind) {
        .return_stmt => {
            const v = st.data.return_stmt.value orelse return false;
            if (!freshInstance(self, v, self.typeOf(v))) {
                // `return n` of a local that only holds a newly built object.
                const ok = v.kind == .identifier and (if (fresh_ret_inst) |fi| freshLocalReturned(self, fi, v.data.identifier.name) else false);
                if (!ok) return false;
            }
            n.* += 1;
            return true;
        },
        .if_stmt => {
            for (st.data.if_stmt.then_body) |s| if (!returnsFreshInstIn(self, s, n)) return false;
            if (st.data.if_stmt.else_body) |eb| for (eb) |s| if (!returnsFreshInstIn(self, s, n)) return false;
            return true;
        },
        .while_stmt => {
            for (st.data.while_stmt.body) |s| if (!returnsFreshInstIn(self, s, n)) return false;
            return true;
        },
        .for_stmt => {
            for (st.data.for_stmt.body) |s| if (!returnsFreshInstIn(self, s, n)) return false;
            return true;
        },
        else => return true,
    }
}


/// ¿Se queda alguien con esta instancia?
///
/// Lo de siempre —que no salga por un campo, un contenedor, un `return` o un
/// argumento que la otra función guarde— y además una comprobación que los
/// contenedores no necesitan: un método puede guardarse su propio `self`, así
/// que llamar a uno cuyo `self` escapa cuenta como escape.
pub fn instEscapesBlock(self: *Codegen, body: []*Node, name: []const u8) bool {
    if (contEscapesBlockOpt(self, body, name, true)) return true;
    for (body) |st| if (receiverRetainedStmt(self, st, name)) return true;
    return false;
}


pub fn receiverRetainedStmt(self: *Codegen, st: *Node, name: []const u8) bool {
    var found = false;
    walkCalls(self, st, name, &found);
    return found;
}


/// Recorre las llamadas de una sentencia buscando `name.metodo(...)` y mira si
/// ese método se queda con su receptor. Sin saberlo, se supone que sí.
pub fn walkCalls(self: *Codegen, n: *Node, name: []const u8, found: *bool) void {
    if (found.*) return;
    switch (n.kind) {
        .call => {
            const c = n.data.call;
            if (c.callee.kind == .member and isNamed(c.callee.data.member.target, name)) {
                const mangled = calleeMangled(self, c);
                if (mangled == null) {
                    // A value of no fixed type (or of several classes): every
                    // method of that name of the program's classes must not
                    // keep its `self`.
                    const rt = self.typeOf(c.callee.data.member.target);
                    const dyn = rt != null and (rt.?.kind == .dynamic or (rt.?.kind == .instance and rt.?.is_polymorphic));
                    if (!dyn or !@import("../owned.zig").methodKeepsNoReceiver(self, c.callee.data.member.name)) {
                        found.* = true;
                        return;
                    }
                    for (c.args) |a| walkCalls(self, a, name, found);
                    for (c.kwargs) |kw| walkCalls(self, kw.value, name, found);
                    if (c.star_args) |sa| walkCalls(self, sa, name, found);
                    if (c.star_kwargs) |sk| walkCalls(self, sk, name, found);
                    return;
                }
                if (self.param_escapes == null or
                    self.param_escapes.?.get(mangled.?) == null or
                    paramEscapes(self, mangled.?, 0))
                {
                    found.* = true;
                    return;
                }
            }
            walkCalls(self, c.callee, name, found);
            for (c.args) |a| walkCalls(self, a, name, found);
            for (c.kwargs) |kw| walkCalls(self, kw.value, name, found);
            if (c.star_args) |sa| walkCalls(self, sa, name, found);
            if (c.star_kwargs) |sk| walkCalls(self, sk, name, found);
        },
        .member => walkCalls(self, n.data.member.target, name, found),
        .index => {
            walkCalls(self, n.data.index.target, name, found);
            walkCalls(self, n.data.index.index, name, found);
        },
        .binary_op => {
            walkCalls(self, n.data.binary_op.left, name, found);
            walkCalls(self, n.data.binary_op.right, name, found);
        },
        .unary_op => walkCalls(self, n.data.unary_op.operand, name, found),
        .if_expr => {
            walkCalls(self, n.data.if_expr.cond, name, found);
            walkCalls(self, n.data.if_expr.then_val, name, found);
            walkCalls(self, n.data.if_expr.else_val, name, found);
        },
        .list => for (n.data.list.elements) |e| walkCalls(self, e, name, found),
        .tuple => for (n.data.tuple.elements) |e| walkCalls(self, e, name, found),
        .set => for (n.data.set.elements) |e| walkCalls(self, e, name, found),
        .fstring => for (n.data.fstring.parts) |e| walkCalls(self, e, name, found),
        .assign => {
            const a = n.data.assign;
            if (a.target_node) |tn| walkCalls(self, tn, name, found);
            walkCalls(self, a.value, name, found);
        },
        .aug_assign => {
            const a = n.data.aug_assign;
            if (a.target_node) |tn| walkCalls(self, tn, name, found);
            walkCalls(self, a.value, name, found);
        },
        .expr_stmt => walkCalls(self, n.data.expr_stmt.expr, name, found),
        .return_stmt => if (n.data.return_stmt.value) |v| walkCalls(self, v, name, found),
        .if_stmt => {
            walkCalls(self, n.data.if_stmt.cond, name, found);
            for (n.data.if_stmt.then_body) |b| walkCalls(self, b, name, found);
            if (n.data.if_stmt.else_body) |eb| for (eb) |b| walkCalls(self, b, name, found);
        },
        .while_stmt => {
            walkCalls(self, n.data.while_stmt.cond, name, found);
            for (n.data.while_stmt.body) |b| walkCalls(self, b, name, found);
        },
        .for_stmt => {
            walkCalls(self, n.data.for_stmt.iter, name, found);
            for (n.data.for_stmt.body) |b| walkCalls(self, b, name, found);
        },
        .with_stmt => {
            for (n.data.with_stmt.items) |it| walkCalls(self, it.expr, name, found);
            for (n.data.with_stmt.body) |b| walkCalls(self, b, name, found);
        },
        .try_stmt => {
            for (n.data.try_stmt.body) |b| walkCalls(self, b, name, found);
            for (n.data.try_stmt.handlers) |h| for (h.body) |b| walkCalls(self, b, name, found);
            if (n.data.try_stmt.handlers.len == 0) if (n.data.try_stmt.except_body) |eb| for (eb) |b| walkCalls(self, b, name, found);
            if (n.data.try_stmt.orelse_body) |ob| for (ob) |b| walkCalls(self, b, name, found);
            if (n.data.try_stmt.finally_body) |fb| for (fb) |b| walkCalls(self, b, name, found);
        },
        else => {},
    }
}


/// ¿La expresión produce un string nuevo, con reserva propia y exacta?
///
/// `s = otro` o `s = xs[i]` comparten memoria ajena; `s[a:b]`, `.strip()` y
/// compañía devuelven subslices del original. Solo entran los productores
/// auditados. `str(x)` de un bool o de un string devuelve un literal o el
/// propio argumento, así que se limita a números.
pub fn freshString(self: *Codegen, e: *Node, t: ?*Type) bool {
    const ty = t orelse return false;
    if (ty.kind != .string) return false;
    return switch (e.kind) {
        // f-string de dos o más partes: anida `__zy_concat`, que reserva exacto.
        // Con una sola parte emite el valor tal cual, que puede ser prestado.
        .fstring => e.data.fstring.parts.len >= 2,
        .binary_op => e.data.binary_op.op == .add,
        // La cadena vacía no reserva nada, y soltarla no hace nada: el `free`
        // de Zig vuelve en el acto con una longitud cero. Contarla como propia
        // deja que `self.nombre = ""` o una función que devuelve `""` en un
        // camino sigan siendo "siempre algo propio". Solo la vacía: cualquier
        // otro literal vive en memoria estática y soltarlo rompería el programa.
        .string_literal => e.data.string_literal.value.len == 0,
        // `a if c else b`: es fresco si lo son las dos ramas.
        .if_expr => freshString(self, e.data.if_expr.then_val, t) and freshString(self, e.data.if_expr.else_val, t),
        .call => blk: {
            const c = e.data.call;
            if (c.callee.kind == .identifier and c.args.len == 1) {
                const n = c.callee.data.identifier.name;
                if (std.mem.eql(u8, n, "str") or std.mem.eql(u8, n, "repr")) {
                    const at = self.typeOf(c.args[0]) orelse break :blk false;
                    break :blk at.kind == .int or at.kind == .float;
                }
            }
            // (Not `b.decode()`: valid UTF-8 is decoded as a view of the
            // bytes themselves, `__zy_decode_x_try`.)
            // Métodos de `str` que siempre reservan una cadena nueva del tamaño
            // exacto (`__zy_str_map_case`, `__zy_str_join`). No `replace` ni
            // `zfill`: devuelven la original si no hay nada que cambiar, ni
            // `strip`/`split`, que devuelven vistas.
            if (c.callee.kind == .member) {
                const mn = c.callee.data.member.name;
                const rt = self.typeOf(c.callee.data.member.target) orelse break :blk false;
                if (rt.kind == .string) {
                    const always_new = [_][]const u8{ "lower", "upper", "title", "capitalize", "swapcase", "join" };
                    for (always_new) |m| if (std.mem.eql(u8, mn, m)) break :blk true;
                }
            }
            break :blk callReturnsFreshStr(self, c);
        },
        else => false,
    };
}


/// ¿La función a la que llama `c` devuelve siempre una cadena recién
/// reservada, de la que no se queda ninguna otra referencia?
///
/// La misma idea que `callReturnsFresh` para contenedores: cada `return` tiene
/// que devolver algo propio —una concatenación, un `str()` de un número, otra
/// llamada que cumpla lo mismo, la cadena vacía— o un nombre que solo se haya
/// asignado así y no se escape por otro sitio que ese `return`.
///
/// Un receptor polimórfico se descarta: la llamada puede acabar en otra
/// redefinición del método, con otro cuerpo.
pub fn callReturnsFreshStr(self: *Codegen, c: ast.Call) bool {
    if (c.callee.kind == .member) {
        const rt = self.typeOf(c.callee.data.member.target) orelse return false;
        const inst = if (rt.kind == .optional) (rt.elem orelse return false) else rt;
        if (inst.kind == .instance and inst.is_polymorphic) return false;
    }
    if (self.fresh_str_depth >= 6) return false;
    self.fresh_str_depth += 1;
    defer self.fresh_str_depth -= 1;
    const fd = calleeDef(self, c) orelse return false;
    // Una función externa que devuelve `str` copia el texto prestado de C/JS
    // (`emitExternFn`): la copia es del que llama.
    if (codegen.externSymbol(fd.data.function_def) != null) return true;
    const body = fd.data.function_def.body;
    var returns: usize = 0;
    for (body) |st| {
        if (!returnsFreshStrIn(self, st, body, &returns)) return false;
    }
    return returns > 0;
}


pub fn returnsFreshStrIn(self: *Codegen, st: *Node, body: []*Node, n: *usize) bool {
    switch (st.kind) {
        .return_stmt => {
            const v = st.data.return_stmt.value orelse return false;
            if (freshString(self, v, self.typeOf(v))) {
                n.* += 1;
                return true;
            }
            if (v.kind != .identifier) return false;
            const name = v.data.identifier.name;
            if (!bornFreshStr(self, body, name)) return false;
            if (strEscapesExceptReturn(self, body, name)) return false;
            n.* += 1;
            return true;
        },
        .if_stmt => {
            const f = st.data.if_stmt;
            for (f.then_body) |s2| if (!returnsFreshStrIn(self, s2, body, n)) return false;
            if (f.else_body) |eb| for (eb) |s2| if (!returnsFreshStrIn(self, s2, body, n)) return false;
            return true;
        },
        .while_stmt => {
            for (st.data.while_stmt.body) |s2| if (!returnsFreshStrIn(self, s2, body, n)) return false;
            return true;
        },
        .for_stmt => {
            for (st.data.for_stmt.body) |s2| if (!returnsFreshStrIn(self, s2, body, n)) return false;
            return true;
        },
        .with_stmt => {
            for (st.data.with_stmt.body) |s2| if (!returnsFreshStrIn(self, s2, body, n)) return false;
            return true;
        },
        .match_stmt => {
            for (st.data.match_stmt.cases) |cs| {
                for (cs.body) |s2| if (!returnsFreshStrIn(self, s2, body, n)) return false;
            }
            return true;
        },
        .try_stmt => return false,
        else => return true,
    }
}


/// ¿Todas las asignaciones a `name` en este cuerpo —a cualquier profundidad—
/// son cadenas propias? `out = ""` y luego `out = out + c` lo cumplen.
pub fn bornFreshStr(self: *Codegen, body: []*Node, name: []const u8) bool {
    var seen = false;
    return bornFreshStrIn(self, body, name, &seen) and seen;
}


pub fn bornFreshStrIn(self: *Codegen, body: []*Node, name: []const u8, seen: *bool) bool {
    for (body) |st| {
        switch (st.kind) {
            .assign => {
                const a = st.data.assign;
                if (a.target_node == null and std.mem.eql(u8, a.target, name)) {
                    if (!freshString(self, a.value, self.typeOf(a.value))) return false;
                    seen.* = true;
                }
            },
            // `s += t` es `s = s + t`: una concatenación nueva.
            .aug_assign => {
                const a = st.data.aug_assign;
                if (a.target_node == null and std.mem.eql(u8, a.target, name)) {
                    if (a.op != .add) return false;
                    seen.* = true;
                }
            },
            .tuple_unpack => for (st.data.tuple_unpack.targets) |t| {
                if (std.mem.eql(u8, t, name)) return false;
            },
            .for_stmt => {
                if (std.mem.eql(u8, st.data.for_stmt.var_name, name)) return false;
                if (!bornFreshStrIn(self, st.data.for_stmt.body, name, seen)) return false;
            },
            .while_stmt => if (!bornFreshStrIn(self, st.data.while_stmt.body, name, seen)) return false,
            .if_stmt => {
                if (!bornFreshStrIn(self, st.data.if_stmt.then_body, name, seen)) return false;
                if (st.data.if_stmt.else_body) |eb| if (!bornFreshStrIn(self, eb, name, seen)) return false;
            },
            .with_stmt => if (!bornFreshStrIn(self, st.data.with_stmt.body, name, seen)) return false,
            .try_stmt => return false,
            else => {},
        }
    }
    return true;
}


/// Como `strEscapesBlock`, pero sin contar el `return` del propio nombre, esté
/// donde esté: `utf8_str` devuelve su `out` desde dentro de un `while`, y solo
/// perdonar los del nivel de arriba lo daba por escapado.
pub fn strEscapesExceptReturn(self: *Codegen, body: []*Node, name: []const u8) bool {
    const saved = self.str_ret_ok;
    self.str_ret_ok = name;
    defer self.str_ret_ok = saved;
    for (body) |st| {
        if (strEscapesStmt(self, st, name)) return true;
    }
    return false;
}


/// ¿Hace falta un identificador nuevo para reatar este nombre? Solo cuando el
/// tipo viejo y el nuevo no pueden compartir declaración en Zig. Los escalares
/// ya se resuelven promoviendo la variable a `ZyAny`, así que aquí solo entran
/// los casos en los que hay un contenedor por medio.
/// ¿Se usa `name` en `body` solo de formas que no crean otra referencia a
/// la lista (recorrerla, indexarla, cortarla, `len`, reasignar el nombre)?
/// Entonces solo se puede cambiar por su nombre.
pub fn noAliasUses(body: []const *Node, name: []const u8) bool {
    const C = struct {
        name: []const u8,
        total: usize = 0,
        safe: usize = 0,
        fn isName(c: *@This(), n: *Node) bool {
            return n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, c.name);
        }
        fn visit(c: *@This(), n: *Node) void {
            if (c.isName(n)) c.total += 1;
            switch (n.kind) {
                .slice => if (c.isName(n.data.slice.target)) {
                    c.safe += 1;
                },
                .index => if (c.isName(n.data.index.target)) {
                    c.safe += 1;
                },
                .for_stmt => if (c.isName(n.data.for_stmt.iter)) {
                    c.safe += 1;
                },
                .call => {
                    const cl = n.data.call;
                    if (cl.callee.kind == .identifier and std.mem.eql(u8, cl.callee.data.identifier.name, "len") and
                        cl.args.len == 1 and c.isName(cl.args[0])) c.safe += 1;
                },
                else => {},
            }
            ast.forEachChild(n, c, visit);
        }
    };
    var c = C{ .name = name };
    for (body) |st| C.visit(&c, st);
    return c.total == c.safe;
}




pub fn isContainerKind(k: types.TypeKind) bool {
    return switch (k) {
        .list, .dict, .set => true,
        else => false,
    };
}


/// Nombre Zig del tipo del campo al que se asigna, cuando el valor es un
/// literal de colección vacío y el campo es un contenedor. Null en cualquier
/// otro caso (y entonces se emite el valor tal cual).
pub fn fieldContainerType(self: *Codegen, tn: *Node, value: *Node) !?[]const u8 {
    if (tn.kind != .member) return null;
    const empty = switch (value.kind) {
        .list => value.data.list.elements.len == 0,
        .dict => value.data.dict.entries.len == 0,
        .set => value.data.set.elements.len == 0,
        else => false,
    };
    if (!empty) return null;
    const owner_raw = self.typeOf(tn.data.member.target) orelse return null;
    const owner = if (owner_raw.kind == .optional and owner_raw.elem != null) owner_raw.elem.? else owner_raw;
    if (owner.kind != .instance) return null;
    const fm = self.m.class_fields.get(owner.class_name) orelse return null;
    const ft = fm.get(tn.data.member.name) orelse return null;
    return switch (ft.kind) {
        .list, .set, .dict => try types.zigTypeName(self.arena, ft),
        else => null,
    };
}


/// A Python int made here, that nothing else holds: a literal, an
/// arithmetic result (`a + b`, `-a`, `a if c else b` of those). (A literal
/// beyond 63 bits is the program's one constant, `ZyInt.fromDecimal`: every
/// evaluation of it holds the same.)
pub fn freshInt(e: *Node) bool {
    return switch (e.kind) {
        // (A big literal is immortal, `ZyInt.isImmortal`: freeing it does
        // nothing and growing it in place copies it first.)
        .int_literal => true,
        .unary_op => e.data.unary_op.op == .neg or e.data.unary_op.op == .bit_not,
        .binary_op => switch (e.data.binary_op.op) {
            .add, .sub, .mul, .floordiv, .mod, .pow, .bit_and, .bit_or, .bit_xor, .bit_lshift, .bit_rshift => true,
            else => false,
        },
        .if_expr => freshInt(e.data.if_expr.then_val) and freshInt(e.data.if_expr.else_val),
        else => false,
    };
}

/// Whether the Python-int variable `name` of the function being emitted
/// owns the integer it holds, so that `x += v` may grow it in place and its
/// old value may be freed: no parameter, nothing outside the function sees
/// it (not captured, not global), every binding of it makes a new int (a
/// literal, an arithmetic result, `x op= v`), and every read of it only
/// reads the value (an operand, a comparison, a test, `print`, `str`, the
/// value it returns): nothing keeps another reference to it (another name,
/// a container, a call of the program's, a field, a closure). A Python int
/// is immutable: an alias must never see it change.
pub fn ownsBigInt(self: *Codegen, name: []const u8) bool {
    return ownsBigIntCopying(self, name, null);
}

/// `ownsBigInt`, where a value bound to it that is not newly made may also
/// be made the local's own by copying it (`ZyInt.own`): those values go to
/// `copies` (only a Python int, never the target of several names).
pub fn ownsBigIntCopying(self: *Codegen, name: []const u8, copies: ?*std.ArrayList(*Node)) bool {
    // A parameter: only one bound again as a Python int, which the function
    // starts with a copy of its own (`var x = x__arg.own()`, functions.zig).
    for (self.cur_params) |p| if (std.mem.eql(u8, p.name, name)) {
        if (!Codegen.typeIsBoxedInt(p.ty)) return false;
        if (self.m.paramVarType(self.cur_body, name, p.ty) != null) return false;
    };
    if (self.isCaptured(name) or self.captureIsPtr(name) or self.addr_taken.contains(name)) return false;
    const body = self.cur_body;
    if (body.len == 0) return false;
    const u = intUses(self, body, name, copies, false);
    return u.ok and u.binds > 0;
}

/// Whether the local `name` of the function whose body is `body` (the one
/// `cur_body` is) is a Python int that owns what it holds, copying what it
/// is bound to when that is not new (`function_local_frees`: first bound in
/// the body's first level and bound again later; `ownsBigIntCopying`).
pub fn intLocalCopying(self: *Codegen, body: []*Node, name: []const u8) bool {
    const flf = @import("function_local_frees.zig");
    for (body, 0..) |st, i| {
        if (st.kind != .assign or st.data.assign.target_node != null) continue;
        if (!std.mem.eql(u8, st.data.assign.target, name)) continue;
        if (self.declaredEarlier(body[0..i], name)) return false;
        if (!self.assignedLater(body[i + 1 ..], name)) return false;
        const vt = self.typeOf(st.data.assign.value);
        // (The variable's type: a literal's may be narrower.)
        if (!Codegen.typeIsBoxedInt(self.typeOf(st) orelse vt)) return false;
        if (flf.ownedLocalOk(self, body, name, vt)) return false;
        var copies = std.ArrayList(*Node).empty;
        return ownsBigIntCopying(self, name, &copies);
    }
    return false;
}

/// How the Python-int variable `name` is used in `body` (`ownsBigInt`):
/// whether every use only reads its value, and how many times it is bound.
/// `borrow`: a parameter the function only borrows (`paramReadsInt`): giving
/// it back (`return name`) or binding it again is not a read.
fn intUses(self: *Codegen, body: []const *Node, name: []const u8, copies: ?*std.ArrayList(*Node), borrow: bool) struct { ok: bool, binds: usize } {
    const O = struct {
        cg: *Codegen,
        name: []const u8,
        body: []const *Node,
        copies: ?*std.ArrayList(*Node),
        borrow: bool,
        ok: bool = true,
        binds: usize = 0,
        fn isName(o: *@This(), n: *Node) bool {
            return n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, o.name);
        }
        const fresh = freshInt;
        /// `e` read only for its value.
        fn operand(o: *@This(), e: *Node) void {
            if (o.isName(e)) return;
            o.node(e);
        }
        fn node(o: *@This(), n: *Node) void {
            if (!o.ok) return;
            switch (n.kind) {
                .identifier => if (o.isName(n)) {
                    o.ok = false;
                },
                .binary_op => {
                    const b = n.data.binary_op;
                    // (`x or y` gives one of them, not a new value.)
                    if (b.op == .logic_and or b.op == .logic_or) {
                        o.node(b.left);
                        o.node(b.right);
                    } else {
                        o.operand(b.left);
                        o.operand(b.right);
                    }
                },
                .unary_op => o.operand(n.data.unary_op.operand),
                .chained_cmp => for (n.data.chained_cmp.operands) |x| o.operand(x),
                .fstring => ast.forEachChild(n, o, operand),
                .call => {
                    const c = n.data.call;
                    const reads = [_][]const u8{ "print", "str", "repr", "format", "float", "bool", "hex", "oct", "bin" };
                    var only_reads = false;
                    if (c.callee.kind == .identifier) for (reads) |r| if (std.mem.eql(u8, c.callee.data.identifier.name, r)) {
                        only_reads = true;
                    };
                    o.node(c.callee);
                    for (c.args, 0..) |x, ai| if (only_reads or (o.isName(x) and argOnlyRead(o.cg, c, ai))) o.operand(x) else o.node(x);
                    for (c.kwargs) |kw| o.node(kw.value);
                    if (c.star_args) |x| o.node(x);
                    if (c.star_kwargs) |x| o.node(x);
                },
                .if_stmt => {
                    const s = n.data.if_stmt;
                    o.operand(s.cond);
                    for (s.then_body) |x| o.node(x);
                    if (s.else_body) |eb| for (eb) |x| o.node(x);
                },
                .while_stmt => {
                    const s = n.data.while_stmt;
                    o.operand(s.cond);
                    for (s.body) |x| o.node(x);
                    if (s.orelse_body) |ob| for (ob) |x| o.node(x);
                },
                .if_expr => {
                    o.operand(n.data.if_expr.cond);
                    o.node(n.data.if_expr.then_val);
                    o.node(n.data.if_expr.else_val);
                },
                .assign => {
                    const a = n.data.assign;
                    if (a.target_node) |t| o.node(t);
                    for (a.extra_targets) |t| if (o.isName(t)) {
                        o.ok = false;
                    } else o.node(t);
                    if (a.target_node == null and std.mem.eql(u8, a.target, o.name)) {
                        o.binds += 1;
                        if (o.borrow) o.ok = false;
                        if (a.extra_targets.len != 0) {
                            o.ok = false;
                        } else if (!freshIntIn(o.cg, a.value)) {
                            const vt = o.cg.typeOf(a.value);
                            if (o.copies != null and vt != null and Codegen.typeIsBoxedInt(vt.?)) {
                                o.copies.?.append(o.cg.arena, a.value) catch {
                                    o.ok = false;
                                };
                            } else o.ok = false;
                        }
                        // (Its own value in the arithmetic that rebinds it.)
                        if (a.value.kind == .binary_op or a.value.kind == .unary_op) ast.forEachChild(a.value, o, operand) else o.node(a.value);
                        return;
                    }
                    // A borrowed parameter bound to a local that copies what
                    // it is bound to (`r = seed`, `intLocalCopying`): a read.
                    if (o.borrow and o.isName(a.value) and a.target_node == null and a.extra_targets.len == 0 and
                        intLocalCopying(o.cg, @constCast(o.body), a.target)) return;
                    o.node(a.value);
                },
                .aug_assign => {
                    const a = n.data.aug_assign;
                    if (a.target_node) |t| o.node(t);
                    if (a.target_node == null and std.mem.eql(u8, a.target, o.name)) {
                        o.binds += 1;
                        if (o.borrow) o.ok = false;
                    }
                    o.operand(a.value);
                },
                .return_stmt => if (n.data.return_stmt.value) |v| {
                    if (o.borrow and o.isName(v)) o.ok = false else o.operand(v);
                },
                .expr_stmt => o.node(n.data.expr_stmt.expr),
                // A nested function or class: a closure that names it keeps
                // it.
                .function_def, .lambda_expr, .class_def => {
                    if (ast.bindsName(&.{n}, o.name) or mentions(n, o.name)) o.ok = false;
                },
                else => {
                    // Any other binding of it (a loop's, an unpacking's...).
                    if (n.kind != .program and bindsHere(n, o.name)) o.ok = false;
                    ast.forEachChild(n, o, node);
                },
            }
        }
        const bindsHere = bindsNameHere;
        fn mentions(n: *Node, nm: []const u8) bool {
            const M = struct {
                nm: []const u8,
                hit: bool = false,
                fn go(m: *@This(), x: *Node) void {
                    if (m.hit) return;
                    if (x.kind == .identifier and std.mem.eql(u8, x.data.identifier.name, m.nm)) m.hit = true;
                    ast.forEachChild(x, m, go);
                }
            };
            var m = M{ .nm = nm };
            M.go(&m, n);
            return m.hit;
        }
    };
    var o = O{ .cg = self, .name = name, .body = body, .copies = copies, .borrow = borrow };
    for (body) |st| o.node(@constCast(st));
    return .{ .ok = o.ok, .binds = o.binds };
}

/// Whether statement `n` itself (not its children) binds `name`.
pub fn bindsNameHere(n: *Node, nm: []const u8) bool {
    return switch (n.kind) {
        .for_stmt => std.mem.eql(u8, n.data.for_stmt.var_name, nm),
        .tuple_unpack => for (n.data.tuple_unpack.targets) |t| {
            if (std.mem.eql(u8, t, nm)) break true;
        } else false,
        .with_stmt => for (n.data.with_stmt.items) |it| {
            if (it.var_name) |v| if (std.mem.eql(u8, v, nm)) break true;
        } else false,
        .try_stmt => for (n.data.try_stmt.handlers) |h| {
            if (h.name) |v| if (std.mem.eql(u8, v, nm)) break true;
        } else false,
        .walrus_expr => std.mem.eql(u8, n.data.walrus_expr.name, nm),
        .del_stmt, .import_stmt, .match_stmt => ast.bindsName(&.{n}, nm),
        .global_stmt => for (n.data.global_stmt.names) |x| {
            if (std.mem.eql(u8, x, nm)) break true;
        } else false,
        .nonlocal_stmt => for (n.data.nonlocal_stmt.names) |x| {
            if (std.mem.eql(u8, x, nm)) break true;
        } else false,
        // (A comprehension's own variable of that name: another.)
        .list_comp, .set_comp => for (if (n.kind == .list_comp) n.data.list_comp.clauses else n.data.set_comp.clauses) |cl| {
            if (std.mem.eql(u8, cl.var_name, nm)) break true;
        } else false,
        .dict_comp => for (n.data.dict_comp.clauses) |cl| {
            if (std.mem.eql(u8, cl.var_name, nm)) break true;
        } else false,
        else => false,
    };
}

/// Whether `name` leaves the function as it is (`return name`, `yield name`)
/// anywhere in `body` (nested functions apart): its last value is then not
/// freed on the way out.
pub fn leavesAsIs(body: []const *Node, name: []const u8) bool {
    const R = struct {
        nm: []const u8,
        hit: bool = false,
        fn isNm(r: *@This(), v: ?*Node) bool {
            const x = v orelse return false;
            return x.kind == .identifier and std.mem.eql(u8, x.data.identifier.name, r.nm);
        }
        fn go(r: *@This(), x: *Node) void {
            if (r.hit) return;
            switch (x.kind) {
                .function_def, .lambda_expr, .class_def => return,
                .return_stmt => if (r.isNm(x.data.return_stmt.value)) {
                    r.hit = true;
                },
                // (A generator: its frame outlives any `defer`.)
                .yield_expr => r.hit = true,
                else => {},
            }
            ast.forEachChild(x, r, go);
        }
    };
    var r = R{ .nm = name };
    for (body) |st| R.go(&r, @constCast(st));
    return r.hit;
}

/// A function or method of the program a call runs, as far as the ints it
/// takes and gives are concerned: its parameters (an argument `i` goes to
/// `params[base + i]`), its body and what it returns.
const IntCallee = struct {
    mangled: []const u8,
    params: []const mono.ParamBinding,
    base: usize,
    body: []*Node,
    ret: *Type,
};

/// The function of the program the call `c` runs, or the one method a call
/// on an object of one class (not polymorphic) runs; plain positional
/// arguments only.
pub fn intCallee(self: *Codegen, c: ast.Call) ?IntCallee {
    if (c.star_args != null or c.star_kwargs != null or c.kwargs.len != 0) return null;
    if (c.callee.kind == .identifier) {
        const inst = self.m.instanceNamed(c.callee.data.identifier.name) orelse return null;
        if (inst.params.len != c.args.len) return null;
        return .{ .mangled = inst.mangled_name, .params = inst.params, .base = 0, .body = inst.body, .ret = inst.ret };
    }
    if (c.callee.kind != .member) return null;
    const rt = self.typeOf(c.callee.data.member.target) orelse return null;
    if (rt.kind != .instance or rt.is_polymorphic) return null;
    // The methods by class and name (made again when there are more).
    const ms = self.m.methods.items;
    if (self.int_method_idx_len != ms.len) {
        self.int_method_idx.clearRetainingCapacity();
        for (ms, 0..) |mi, k| {
            const key = std.fmt.allocPrint(self.arena, "{s}\x00{s}", .{ mi.class_name, mi.method_name }) catch return null;
            const g = self.int_method_idx.getOrPut(self.arena, key) catch return null;
            const usable = !(mi.is_static or mi.is_class or mi.is_property or mi.is_setter or mi.is_deleter);
            // (Several versions of it: which one runs is not known here.)
            g.value_ptr.* = if (g.found_existing or !usable) -1 else @intCast(k);
        }
        self.int_method_idx_len = ms.len;
    }
    const key = std.fmt.allocPrint(self.arena, "{s}\x00{s}", .{ rt.class_name, c.callee.data.member.name }) catch return null;
    const k = self.int_method_idx.get(key) orelse return null;
    if (k < 0) return null;
    const mi = ms[@intCast(k)];
    if (mi.params.len != c.args.len + 1) return null;
    return .{ .mangled = mi.mangled_name, .params = mi.params, .base = 1, .body = mi.body, .ret = mi.ret };
}

/// Whether argument `i` of the call `c` is a new Python int the call only
/// reads (`argOnlyRead`): the caller frees it after the call.
pub fn intArgTemp(self: *Codegen, c: ast.Call, i: usize) bool {
    const a = c.args[i];
    if (a.kind == .identifier or a.kind == .int_literal) return false;
    if (!Codegen.typeIsBoxedInt(self.typeOf(a))) return false;
    return freshIntIn(self, a) and argOnlyRead(self, c, i);
}

/// An expression whose value is read with no effect of its own: a name, a
/// literal, a field of one, arithmetic on them (computed before or after
/// another argument, the same).
pub fn pureSimple(e: *Node) bool {
    return switch (e.kind) {
        .identifier, .int_literal, .float_literal, .string_literal, .bool_literal, .none_literal => true,
        .member => pureSimple(e.data.member.target),
        .unary_op => pureSimple(e.data.unary_op.operand),
        .binary_op => e.data.binary_op.op != .logic_and and e.data.binary_op.op != .logic_or and
            pureSimple(e.data.binary_op.left) and pureSimple(e.data.binary_op.right),
        else => false,
    };
}

/// Whether `body` yields (a generator: its frame outlives any `defer`).
pub fn hasYield(body: []const *Node) bool {
    const Y = struct {
        hit: bool = false,
        fn go(y: *@This(), x: *Node) void {
            if (y.hit) return;
            switch (x.kind) {
                .function_def, .lambda_expr, .class_def => return,
                .yield_expr => {
                    y.hit = true;
                    return;
                },
                else => {},
            }
            ast.forEachChild(x, y, go);
        }
    };
    var y = Y{};
    for (body) |st| Y.go(&y, @constCast(st));
    return y.hit;
}

/// A call of a function or method of the program giving a value of no fixed
/// type whose every `return` builds a tuple (`return (0, v)`): a new tuple
/// nobody else holds.
pub fn freshDynTuple(self: *Codegen, e: *Node) bool {
    if (e.kind != .call) return false;
    const f = intCallee(self, e.data.call) orelse return false;
    if (f.ret.kind != .dynamic or hasYield(f.body)) return false;
    const R = struct {
        n: usize = 0,
        ok: bool = true,
        fn go(r: *@This(), x: *Node) void {
            if (!r.ok) return;
            switch (x.kind) {
                .function_def, .lambda_expr, .class_def => return,
                .return_stmt => {
                    const v = x.data.return_stmt.value orelse {
                        r.ok = false;
                        return;
                    };
                    if (v.kind != .tuple) r.ok = false;
                    r.n += 1;
                },
                else => {},
            }
            ast.forEachChild(x, r, go);
        }
    };
    var r = R{};
    for (f.body) |st| R.go(&r, st);
    return r.ok and r.n > 0;
}

/// Whether argument `i` of the call `c` is only read by what the call runs
/// (`intCallee`): a Python-int parameter it starts with its own copy of
/// (bound again in it, `var x = x__arg.own()`), or one it only reads
/// (`paramReadsInt`). No nested function that could hold it as a cell.
pub fn argOnlyRead(self: *Codegen, c: ast.Call, i: usize) bool {
    const f = intCallee(self, c) orelse return false;
    const p = f.params[f.base + i];
    if (!Codegen.typeIsBoxedInt(p.ty)) return false;
    for (f.body) |st| if (hasNested(st)) return false;
    const fns = @import("../mod/functions.zig");
    if (fns.paramRebound(f.body, p.name)) return self.m.paramVarType(f.body, p.name, p.ty) == null;
    return paramReadsInt(self, f, p.name);
}

/// Whether the function `f` only reads its Python-int parameter `name` (not
/// bound again): an operand, a test, an argument it passes on to another
/// that only reads it; never given back, kept, or bound to another name.
/// (Asked again while answering, a recursive call: no.)
fn paramReadsInt(self: *Codegen, f: IntCallee, name: []const u8) bool {
    const key = std.fmt.allocPrint(self.arena, "{s}\x00{s}", .{ f.mangled, name }) catch return false;
    if (self.int_reads_cache.get(key)) |v| return v;
    self.int_reads_cache.put(self.arena, key, false) catch return false;
    const saved_body = self.cur_body;
    const saved_params = self.cur_params;
    self.cur_body = f.body;
    self.cur_params = f.params;
    defer {
        self.cur_body = saved_body;
        self.cur_params = saved_params;
    }
    const u = intUses(self, f.body, name, null, true);
    const ok = u.ok and u.binds == 0;
    self.int_reads_cache.put(self.arena, key, ok) catch {};
    return ok;
}

fn hasNested(n: *Node) bool {
    if (n.kind == .function_def or n.kind == .lambda_expr or n.kind == .class_def) return true;
    var f = false;
    const C = struct {
        f: *bool,
        fn go(c: @This(), x: *Node) void {
            if (hasNested(x)) c.f.* = true;
        }
    };
    ast.forEachChild(n, C{ .f = &f }, C.go);
    return f;
}

/// `freshInt`, and a call of a function or method of the program whose
/// returns are all ints nobody else holds (`r = xs_next(r)`: `xs_next`
/// works on its own copy, `.own()`, and returns it).
pub fn freshIntIn(self: *Codegen, e: *Node) bool {
    if (freshInt(e)) return true;
    if (e.kind != .call) return false;
    const f = intCallee(self, e.data.call) orelse return false;
    if (!Codegen.typeIsBoxedInt(f.ret)) return false;
    return intCallFresh(self, f);
}

/// Whether every `return` of `f` gives an int its caller alone holds: a
/// new one (`freshIntIn`), or a variable of it that alone holds its int
/// (`ownsBigInt` over its body). Asked again while answering (a recursive
/// call), the answer is taken to be yes: every value a chain of calls gives
/// back comes from a `return` that is not such a call. If the answer is no
/// after all, every answer given meanwhile (which may have counted on it)
/// is forgotten.
fn intCallFresh(self: *Codegen, f: IntCallee) bool {
    if (self.int_fresh_cache.get(f.mangled)) |v| return v;
    const pa = self.arena;
    const mark = self.int_fresh_added.items.len;
    self.int_fresh_cache.put(pa, f.mangled, true) catch return false;
    self.int_fresh_added.append(pa, f.mangled) catch return false;
    const saved_body = self.cur_body;
    const saved_params = self.cur_params;
    self.cur_body = f.body;
    self.cur_params = f.params;
    defer {
        self.cur_body = saved_body;
        self.cur_params = saved_params;
    }
    var nret: usize = 0;
    const R = struct {
        fn all(cg: *Codegen, body: []*Node, count: *usize) bool {
            for (body) |st| switch (st.kind) {
                .return_stmt => {
                    const v = st.data.return_stmt.value orelse return false;
                    count.* += 1;
                    if (freshIntIn(cg, v)) continue;
                    if (v.kind == .identifier and ownsBigInt(cg, v.data.identifier.name)) continue;
                    return false;
                },
                .if_stmt => {
                    if (!all(cg, st.data.if_stmt.then_body, count)) return false;
                    if (st.data.if_stmt.else_body) |eb| if (!all(cg, eb, count)) return false;
                },
                .while_stmt => if (!all(cg, st.data.while_stmt.body, count)) return false,
                .for_stmt => if (!all(cg, st.data.for_stmt.body, count)) return false,
                // (A `try`, a `with`, a `match`: not looked into.)
                .try_stmt, .with_stmt, .match_stmt => if (containsReturn(st)) return false,
                else => {},
            };
            return true;
        }
        fn containsReturn(n: *Node) bool {
            if (n.kind == .return_stmt) return true;
            if (n.kind == .function_def or n.kind == .lambda_expr or n.kind == .class_def) return false;
            var hit = false;
            const C = struct {
                f: *bool,
                fn go(c: @This(), x: *Node) void {
                    if (containsReturn(x)) c.f.* = true;
                }
            };
            ast.forEachChild(n, C{ .f = &hit }, C.go);
            return hit;
        }
    };
    const ok = R.all(self, f.body, &nret) and nret > 0;
    if (!ok) {
        for (self.int_fresh_added.items[mark..]) |k| _ = self.int_fresh_cache.remove(k);
        self.int_fresh_added.shrinkRetainingCapacity(mark);
        self.int_fresh_cache.put(pa, f.mangled, false) catch {};
    } else if (mark == 0) self.int_fresh_added.clearRetainingCapacity();
    return ok;
}
