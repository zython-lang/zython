//! Escape analysis: does a string or container leave the block (stored,
//! returned, aliased)?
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

/// Builtins que consumen un string sin retenerlo ni devolver un trozo suyo.
/// La lista es corta a propósito: `s[i]`, `s[a:b]`, `.strip()` o `.split()`
/// devuelven subslices del original, así que liberarlo dejaría punteros
/// colgando. Cualquier cosa fuera de aquí bloquea la liberación.
pub fn strConsumingBuiltin(name: []const u8) bool {
    const safe = [_][]const u8{ "len", "print", "int", "float", "ord", "hash", "bool" };
    for (safe) |s| if (std.mem.eql(u8, s, name)) return true;
    return false;
}


/// ¿Puede el string `name` seguir referenciado después de la iteración?
pub fn strEscapesBlock(self: *Codegen, body: []*Node, name: []const u8) bool {
    for (body) |st| if (strEscapesStmt(self, st, name)) return true;
    return false;
}


pub fn strEscapesStmt(self: *Codegen, st: *Node, name: []const u8) bool {
    switch (st.kind) {
        .assign => {
            const a = st.data.assign;
            if (a.target_node) |tn| {
                if (tn.kind == .index) {
                    // `d[k] = v` guarda la clave: si la clave es la cadena, o
                    // una vista de ella, se queda. `d[copia(s)] = v` no.
                    if (strEscapesExpr(self, tn.data.index.index, name)) return true;
                    if (strEscapesExpr(self, tn.data.index.target, name)) return true;
                } else if (strEscapesExpr(self, tn, name)) return true;
            }
            return strEscapesExpr(self, a.value, name);
        },
        .aug_assign => {
            const a = st.data.aug_assign;
            if (a.target_node) |tn| {
                if (tn.kind == .index) {
                    // `d[k] = v` guarda la clave: si la clave es la cadena, o
                    // una vista de ella, se queda. `d[copia(s)] = v` no.
                    if (strEscapesExpr(self, tn.data.index.index, name)) return true;
                    if (strEscapesExpr(self, tn.data.index.target, name)) return true;
                } else if (strEscapesExpr(self, tn, name)) return true;
            }
            return strEscapesExpr(self, a.value, name);
        },
        .expr_stmt => return strEscapesExpr(self, st.data.expr_stmt.expr, name),
        .return_stmt => {
            const v = st.data.return_stmt.value orelse return false;
            if (self.str_ret_ok) |rn| {
                if (std.mem.eql(u8, rn, name) and isNamed(v, name)) return false;
            }
            return strEscapesExpr(self, v, name);
        },
        .if_stmt => {
            const f = st.data.if_stmt;
            if (strEscapesExpr(self, f.cond, name)) return true;
            if (strEscapesBlock(self, f.then_body, name)) return true;
            if (f.else_body) |eb| if (strEscapesBlock(self, eb, name)) return true;
            return false;
        },
        .while_stmt => {
            const wl = st.data.while_stmt;
            return strEscapesExpr(self, wl.cond, name) or strEscapesBlock(self, wl.body, name);
        },
        .for_stmt => {
            const f = st.data.for_stmt;
            // Recorrer la cadena da un trozo por vuelta que apunta dentro de
            // ella, y ese trozo vive en la variable del bucle. La cadena solo se
            // queda si alguno de esos trozos se queda.
            if (isNamed(f.iter, name) and !std.mem.eql(u8, f.var_name, name)) {
                if (strEscapesBlock(self, f.body, f.var_name)) return true;
                return strEscapesBlock(self, f.body, name);
            }
            return strEscapesExpr(self, f.iter, name) or strEscapesBlock(self, f.body, name);
        },
        .pass_stmt, .break_stmt, .continue_stmt => return false,
        else => return self.stmtReadsName(st, name),
    }
}


pub fn strEscapesExpr(self: *Codegen, e: *Node, name: []const u8) bool {
    switch (e.kind) {
        .identifier => return std.mem.eql(u8, e.data.identifier.name, name),
        .int_literal, .float_literal, .bool_literal, .string_literal, .none_literal => return false,
        .binary_op => {
            // `a + s`, `s == t`, `s in xs`: producen un valor nuevo.
            const b = e.data.binary_op;
            const l = !isNamed(b.left, name) and strEscapesExpr(self, b.left, name);
            const r = !isNamed(b.right, name) and strEscapesExpr(self, b.right, name);
            return l or r;
        },
        .chained_cmp => {
            for (e.data.chained_cmp.operands) |o| {
                if (!isNamed(o, name) and strEscapesExpr(self, o, name)) return true;
            }
            return false;
        },
        .call => {
            const c = e.data.call;
            if (c.callee.kind == .identifier and strConsumingBuiltin(c.callee.data.identifier.name)) {
                for (c.args) |arg| {
                    if (isNamed(arg, name)) continue;
                    if (strEscapesExpr(self, arg, name)) return true;
                }
                return false;
            }
            // Una función o un método del programa: se mira su cuerpo con este
            // mismo análisis (ver `computeStrParamEscapes`) en vez de suponer
            // que se queda con todo.
            if (callRetainsStr(self, c, name)) |retains| {
                if (retains) return true;
                if (c.callee.kind == .member and !isNamed(c.callee.data.member.target, name)) {
                    if (strEscapesExpr(self, c.callee.data.member.target, name)) return true;
                }
                for (c.args) |arg| {
                    if (isNamed(arg, name)) continue;
                    if (strEscapesExpr(self, arg, name)) return true;
                }
                return false;
            }
            // `d.get(s)` / `d.get(s, def)`: buscar por la cadena no la guarda.
            // Solo vale en la posición de la clave: el valor por omisión puede
            // devolverse tal cual.
            if (c.callee.kind == .member and c.args.len >= 1 and c.kwargs.len == 0 and
                isNamed(c.args[0], name) and std.mem.eql(u8, c.callee.data.member.name, "get") and
                !isNamed(c.callee.data.member.target, name))
            {
                const rt = self.typeOf(c.callee.data.member.target);
                if (rt != null and rt.?.kind == .dict) {
                    if (strEscapesExpr(self, c.callee.data.member.target, name)) return true;
                    for (c.args[1..]) |arg| if (strEscapesExpr(self, arg, name)) return true;
                    return false;
                }
            }
            // `d[s].append(i)`: el nombre solo aparece en el receptor, dentro
            // de una búsqueda; el método recibe el valor encontrado, no la
            // cadena. Si la cadena es el receptor mismo (`s.strip()`), no:
            // eso es una vista.
            if (c.callee.kind == .member and !isNamed(c.callee.data.member.target, name)) {
                var in_args = false;
                for (c.args) |arg| {
                    if (self.exprReadsName(arg, name)) in_args = true;
                }
                for (c.kwargs) |kw| {
                    if (self.exprReadsName(kw.value, name)) in_args = true;
                }
                if (c.star_args) |sa| if (self.exprReadsName(sa, name)) {
                    in_args = true;
                };
                if (!in_args) return strEscapesExpr(self, c.callee.data.member.target, name);
                // `xs.append(_own(s))`: el método se queda con el **valor** del
                // argumento. Si es la cadena misma, escapa; si es un valor
                // calculado a partir de ella, escapa solo si ese valor puede
                // ser ella o una vista suya, que es lo que responde
                // `strEscapesExpr` sobre el argumento.
                if (c.star_args != null or c.star_kwargs != null) return true;
                for (c.args) |arg| {
                    if (isNamed(arg, name) or strEscapesExpr(self, arg, name)) return true;
                }
                for (c.kwargs) |kw| {
                    if (isNamed(kw.value, name) or strEscapesExpr(self, kw.value, name)) return true;
                }
                return strEscapesExpr(self, c.callee.data.member.target, name);
            }
            // Cualquier otra llamada (un constructor, una función que no se
            // sabe leer): se puede quedar con lo que recibe, pero lo que recibe
            // es el **valor** de cada argumento. `ElemState(el, id + "", ...)`
            // recibe una cadena nueva, no `id`. Solo cuenta como escape un
            // argumento que sea la cadena misma o pueda ser una vista suya.
            if (c.star_args != null or c.star_kwargs != null) return self.exprReadsName(e, name);
            if (self.exprReadsName(c.callee, name)) return true;
            for (c.args) |arg| {
                if (isNamed(arg, name) or strEscapesExpr(self, arg, name)) return true;
            }
            for (c.kwargs) |kw| {
                if (isNamed(kw.value, name) or strEscapesExpr(self, kw.value, name)) return true;
            }
            return false;
        },
        // `a if c else b`: el valor es una de las dos ramas, así que cada una
        // cuenta. La condición solo se pregunta, no se guarda.
        .if_expr => {
            const ie = e.data.if_expr;
            if (!isNamed(ie.cond, name) and strEscapesExpr(self, ie.cond, name)) return true;
            return strEscapesExpr(self, ie.then_val, name) or strEscapesExpr(self, ie.else_val, name);
        },
        // `not s`: un valor nuevo.
        .unary_op => {
            const o = e.data.unary_op.operand;
            return !isNamed(o, name) and strEscapesExpr(self, o, name);
        },
        // `d[s]`: la cadena es la clave de una búsqueda y no se guarda. Al
        // revés, `s[i]` es una **vista** dentro de la cadena y sí la retiene.
        .index => {
            const ix = e.data.index;
            if (isNamed(ix.index, name) and !isNamed(ix.target, name)) {
                const tt = self.typeOf(ix.target);
                if (tt != null and tt.?.kind == .dict) return strEscapesExpr(self, ix.target, name);
            }
            return self.exprReadsName(e, name);
        },
        else => return self.exprReadsName(e, name),
    }
}


/// Como `callRetainsArg`, pero con el análisis de cadenas.
///
/// El de contenedores no sirve aquí: para él leer un elemento no retiene nada,
/// y en una cadena `s[i]`, `s.strip()` o recorrerla devuelven trozos que apuntan
/// **dentro** de ella. Un parámetro de texto solo cuenta como "no se lo queda"
/// cuando `computeStrParamEscapes` lo ha demostrado con estas reglas.
pub fn callRetainsStr(self: *Codegen, c: ast.Call, name: []const u8) ?bool {
    const mangled = calleeMangled(self, c) orelse return null;
    if (c.kwargs.len != 0 or c.star_args != null or c.star_kwargs != null) return null;
    const is_method = c.callee.kind == .member;
    const base: usize = if (is_method) 1 else 0;
    const flags = (self.str_param_escapes orelse return null).get(mangled) orelse return null;
    if (base + c.args.len > flags.len) return null;
    for (c.args, 0..) |arg, i| {
        if (!self.exprReadsName(arg, name)) continue;
        if (isNamed(arg, name)) {
            if (flags[base + i]) return true;
        } else if (strEscapesExpr(self, arg, name)) {
            // El nombre va dentro de otro argumento (`f(s, len(s))`). Si ese
            // argumento no lo retiene —ni se lo guarda ni es una vista suya—, lo
            // que llega a la función es otro valor y da igual qué haga con él.
            return true;
        }
    }
    return false;
}


/// Qué parámetros de texto se queda cada función, con las reglas de cadenas.
///
/// Se parte de "ninguno se escapa" y se sube hasta un punto fijo, igual que
/// `computeParamEscapes`. Un parámetro que no es una cadena se marca de entrada
/// como retenido: este análisis solo habla de texto. Las funciones externas
/// (`extern:`) salen bien solas: su cuerpo es el equivalente para Python, y lo
/// que recibe C es una copia con su cero, que se suelta al volver.
pub fn computeStrParamEscapes(self: *Codegen, map: *std.StringHashMap([]bool)) CodegenError!void {
    for (self.m.instances.items) |inst| {
        const flags = try self.arena.alloc(bool, inst.params.len);
        for (inst.params, 0..) |p, i| flags[i] = p.ty.kind != .string;
        try map.put(inst.mangled_name, flags);
    }
    for (self.m.methods.items) |mi| {
        const flags = try self.arena.alloc(bool, mi.params.len);
        for (mi.params, 0..) |p, i| flags[i] = p.ty.kind != .string or (i == 0 and !mi.is_static);
        try map.put(mi.mangled_name, flags);
    }
    self.str_param_escapes = map;

    var changed = true;
    var rounds: usize = 0;
    while (changed and rounds < 32) : (rounds += 1) {
        changed = false;
        for (self.m.instances.items) |inst| {
            const flags = map.get(inst.mangled_name).?;
            const is_gen = inst.ret.kind == .generator;
            const variadic = blk: {
                const fd = self.m.funcs.get(inst.base_name) orelse break :blk true;
                for (fd.data.function_def.params) |fp| {
                    if (fp.is_vararg or fp.is_kwarg) break :blk true;
                }
                break :blk false;
            };
            for (inst.params, 0..) |p, i| {
                if (flags[i]) continue;
                if (is_gen or variadic or Codegen.paramRebound(inst.body, p.name) or
                    strEscapesBlock(self, inst.body, p.name))
                {
                    flags[i] = true;
                    changed = true;
                }
            }
        }
        for (self.m.methods.items) |mi| {
            const flags = map.get(mi.mangled_name).?;
            const mvariadic = blk: {
                const md = self.m.classMethod(mi.def_class, mi.method_name) orelse break :blk true;
                for (md.data.function_def.params) |fp| {
                    if (fp.is_vararg or fp.is_kwarg) break :blk true;
                }
                break :blk false;
            };
            for (mi.params, 0..) |p, i| {
                if (flags[i]) continue;
                if (mi.ret.kind == .generator or mvariadic or Codegen.paramRebound(mi.body, p.name) or
                    strEscapesBlock(self, mi.body, p.name))
                {
                    flags[i] = true;
                    changed = true;
                }
            }
        }
    }
    if (changed) {
        var it = map.valueIterator();
        while (it.next()) |flags| @memset(flags.*, true);
    }
}


/// Builtins que leen un contenedor sin quedarse con él.
pub fn nonRetainingBuiltin(name: []const u8) bool {
    const safe = [_][]const u8{
        "len",   "sum", "min",    "max",  "any",  "all",
        "print", "str", "repr",   "list", "dict", "set", "ascii",
        "tuple", "in",  "sorted", "join",
        // `range(len(xs))`: range recibe números, no el contenedor.
        "range",
    };
    for (safe) |s| if (std.mem.eql(u8, s, name)) return true;
    return false;
}


/// Métodos que **leen** su argumento y no se quedan con él. `"-".join(xs)`
/// produce un string nuevo; `xs.extend(ys)` y `d.update(o)` copian los
/// elementos, y copiar un elemento no retiene el contenedor que lo traía.
/// Los que sí retienen —`append`, `insert`, `add`— no están aquí, que es lo
/// que hace que `otra.append(fila)` siga contando como escape.
/// A method of `bytes` whose result shares nothing with it (a number, a
/// bool, a new object): any other may be a view of its storage.
fn bytesMethodCopies(name: []const u8) bool {
    const safe = [_][]const u8{
        "count", "find", "rfind", "index", "rindex", "startswith", "endswith", "decode", "hex",
        "upper", "lower", "title", "swapcase", "capitalize", "isalnum", "isalpha", "isdigit",
        "isspace", "islower", "isupper", "istitle", "isascii",
    };
    for (safe) |s| if (std.mem.eql(u8, s, name)) return true;
    return false;
}

pub fn nonRetainingMethod(name: []const u8) bool {
    const safe = [_][]const u8{
        "join", "extend", "update", "count", "index", "difference",
        "union", "intersection", "symmetric_difference", "issubset",
        "issuperset", "isdisjoint", "difference_update", "intersection_update",
    };
    for (safe) |s| if (std.mem.eql(u8, s, name)) return true;
    return false;
}


/// ¿Puede el *handle* del contenedor `name` sobrevivir a la iteración?
///
/// No es lo mismo que `blockMayAlias`, que es la regla para enteros: leer un
/// elemento (`xs[i]`), escribirlo (`xs[i] = v`), recorrer el contenedor o
/// llamar a uno de sus métodos no hace que el contenedor salga de la iteración,
/// y liberar su almacenamiento no toca los elementos. Lo que sí lo saca es
/// guardarlo por nombre (`ys = xs`), pasarlo a una función que puede
/// retenerlo, meterlo dentro de otro contenedor o devolverlo.
pub fn contEscapesBlock(self: *Codegen, body: []*Node, name: []const u8) bool {
    return contEscapesBlockOpt(self, body, name, false);
}


/// Igual, pero pudiendo tratar la lectura de un campo (`p.a`) como algo que no
/// saca el objeto. Vale para una instancia —leer un campo no retiene el
/// objeto— y no para un contenedor, donde `xs.append` sí es una referencia.
pub fn contEscapesBlockOpt(self: *Codegen, body: []*Node, name: []const u8, member_ok: bool) bool {
    for (body) |st| if (contEscapesStmt(self, st, name, member_ok)) return true;
    return false;
}


pub fn contEscapesStmt(self: *Codegen, st: *Node, name: []const u8, member_ok: bool) bool {
    switch (st.kind) {
        .assign => {
            const a = st.data.assign;
            // `xs[i] = v` / `xs.campo = v`: el destino no saca el contenedor.
            if (a.target_node) |tn| {
                if (!(tn.kind == .index and isNamed(tn.data.index.target, name))) {
                    if (contEscapesExpr(self, tn, name, member_ok)) return true;
                }
            }
            return contEscapesExpr(self, a.value, name, member_ok);
        },
        .aug_assign => {
            const a = st.data.aug_assign;
            if (a.target_node) |tn| {
                if (!(tn.kind == .index and isNamed(tn.data.index.target, name))) {
                    if (contEscapesExpr(self, tn, name, member_ok)) return true;
                }
            }
            return contEscapesExpr(self, a.value, name, member_ok);
        },
        .expr_stmt => return contEscapesExpr(self, st.data.expr_stmt.expr, name, member_ok),
        .return_stmt => return if (st.data.return_stmt.value) |v| contEscapesExpr(self, v, name, member_ok) else false,
        .if_stmt => {
            const f = st.data.if_stmt;
            if (contEscapesExpr(self, f.cond, name, member_ok)) return true;
            if (contEscapesBlockOpt(self, f.then_body, name, member_ok)) return true;
            if (f.else_body) |eb| if (contEscapesBlockOpt(self, eb, name, member_ok)) return true;
            return false;
        },
        .while_stmt => {
            const wl = st.data.while_stmt;
            return contEscapesExpr(self, wl.cond, name, member_ok) or contEscapesBlockOpt(self, wl.body, name, member_ok);
        },
        .for_stmt => {
            const f = st.data.for_stmt;
            // `for y in xs`: recorrer no retiene el contenedor.
            const iter_esc = !isNamed(f.iter, name) and contEscapesExpr(self, f.iter, name, member_ok);
            return iter_esc or contEscapesBlockOpt(self, f.body, name, member_ok);
        },
        .pass_stmt, .break_stmt, .continue_stmt => return false,
        else => return self.stmtReadsName(st, name),
    }
}


pub fn contEscapesExpr(self: *Codegen, e: *Node, name: []const u8, member_ok: bool) bool {
    switch (e.kind) {
        .identifier => return std.mem.eql(u8, e.data.identifier.name, name),
        .int_literal, .float_literal, .bool_literal, .string_literal, .none_literal => return false,
        // `xs[i]` / `xs[a:b]`: lee elementos, no retiene el contenedor.
        .index => {
            const ix = e.data.index;
            const tgt_esc = !isNamed(ix.target, name) and contEscapesExpr(self, ix.target, name, member_ok);
            return tgt_esc or contEscapesExpr(self, ix.index, name, member_ok);
        },
        // `xs[a:b]` copia los elementos a una lista nueva: el contenedor no se
        // queda en ella (los elementos sí, pero son de otro dueño).
        .slice => {
            const s = e.data.slice;
            // A slice of `bytes` is a view of its storage (no copy): it
            // keeps the container.
            if (isNamed(s.target, name)) if (self.typeOf(s.target)) |tt| if (tt.kind == .bytes) return true;
            if (!isNamed(s.target, name) and contEscapesExpr(self, s.target, name, member_ok)) return true;
            if (s.lower) |x| if (contEscapesExpr(self, x, name, member_ok)) return true;
            if (s.upper) |x| if (contEscapesExpr(self, x, name, member_ok)) return true;
            if (s.step) |x| if (contEscapesExpr(self, x, name, member_ok)) return true;
            return false;
        },
        .binary_op => {
            // `xs + ys`, `xs * 2`, `v in xs`: producen un valor nuevo.
            const b = e.data.binary_op;
            const l = !isNamed(b.left, name) and contEscapesExpr(self, b.left, name, member_ok);
            const r = !isNamed(b.right, name) and contEscapesExpr(self, b.right, name, member_ok);
            return l or r;
        },
        .call => {
            const c = e.data.call;
            // Con un objeto (`member_ok`), pasar uno de sus campos
            // (`f(node.left)`) entrega el valor del campo, no el objeto: si no
            // aparece de otra forma en la llamada, el objeto no escapa por ella.
            if (member_ok) {
                // (`name.f.m(...)`: the receiver is the value of the field,
                // as `f(name.f)` passes it; `name.m(...)` passes the object.)
                const field_recv = c.callee.kind == .member and c.callee.data.member.target.kind == .member and
                    isNamed(c.callee.data.member.target.data.member.target, name);
                var other = if (field_recv) false else self.exprReadsName(c.callee, name);
                for (c.args) |arg| {
                    if (other) break;
                    if (arg.kind == .member and isNamed(arg.data.member.target, name)) continue;
                    other = self.exprReadsName(arg, name);
                }
                for (c.kwargs) |kw| {
                    if (other) break;
                    if (kw.value.kind == .member and isNamed(kw.value.data.member.target, name)) continue;
                    other = self.exprReadsName(kw.value, name);
                }
                if (!other and c.star_args == null and c.star_kwargs == null) return false;
            }
            // Un builtin que solo lee (`len(xs)`, `print(xs)`): el contenedor no
            // se queda en ningún sitio, ni siquiera pasado como argumento.
            if (c.callee.kind == .identifier and nonRetainingBuiltin(c.callee.data.identifier.name)) {
                for (c.args) |arg| {
                    if (isNamed(arg, name)) continue;
                    if (contEscapesExpr(self, arg, name, member_ok)) return true;
                }
                for (c.kwargs) |kw| if (contEscapesExpr(self, kw.value, name, member_ok)) return true;
                return false;
            }
            // Un método o una función del programa: la monomorfización deja un
            // cuerpo concreto por llamada, así que se puede mirar si ese cuerpo
            // se queda con el argumento en vez de suponerlo.
            if (callRetainsArg(self, c, name)) |retains| {
                if (retains) return true;
                // No lo retiene, pero el resto de la llamada sí puede: el
                // receptor, o el nombre metido dentro de otra expresión.
                if (c.callee.kind == .member and !isNamed(c.callee.data.member.target, name)) {
                    if (contEscapesExpr(self, c.callee.data.member.target, name, member_ok)) return true;
                }
                for (c.args) |arg| {
                    if (isNamed(arg, name)) continue;
                    if (contEscapesExpr(self, arg, name, member_ok)) return true;
                }
                return false;
            }
            // `xs.append(v)`, `xs.sort()`: el *receptor* no se va a ningún lado,
            // pero un argumento sí. `otra.append(xs)` guarda `xs` en otra
            // colección y tiene que contar como escape.
            if (c.callee.kind == .member) {
                // A method of `bytes` that may give a view of it (`split`,
                // `strip`, `partition`...): what it gives keeps the storage.
                if (isNamed(c.callee.data.member.target, name)) if (self.typeOf(c.callee.data.member.target)) |tt| {
                    if (tt.kind == .bytes and !bytesMethodCopies(c.callee.data.member.name)) return true;
                };
                if (!isNamed(c.callee.data.member.target, name)) {
                    if (contEscapesExpr(self, c.callee.data.member.target, name, member_ok)) return true;
                }
                const reads_only = nonRetainingMethod(c.callee.data.member.name);
                for (c.args) |arg| {
                    if (reads_only and isNamed(arg, name)) continue;
                    if (contEscapesExpr(self, arg, name, member_ok)) return true;
                }
                for (c.kwargs) |kw| if (contEscapesExpr(self, kw.value, name, member_ok)) return true;
                return false;
            }
            // Cualquier otra llamada: conservador.
            return self.exprReadsName(e, name);
        },
        // Leer un campo (`p.a`) no retiene el objeto: lo que se copia es el
        // valor del campo, no el objeto. Para un contenedor no vale, porque
        // `xs.append` sí es una referencia a él, así que va bajo bandera.
        .member => {
            if (!member_ok) return self.exprReadsName(e, name);
            if (isNamed(e.data.member.target, name)) return false;
            return contEscapesExpr(self, e.data.member.target, name, member_ok);
        },
        // `-x`, `not x`, `~x`: a value of its own, as `a + b` (the operand
        // is looked into the same way).
        .unary_op => {
            const o = e.data.unary_op.operand;
            return !isNamed(o, name) and contEscapesExpr(self, o, name, member_ok);
        },
        // `(0, x.m())`, `[x.a, f(x)]`: a new sequence holds its elements;
        // the name itself as one of them is kept, what is made from it is
        // looked into the same way.
        .tuple, .list, .set => {
            const els = switch (e.kind) {
                .tuple => e.data.tuple.elements,
                .list => e.data.list.elements,
                else => e.data.set.elements,
            };
            for (els) |el| if (contEscapesExpr(self, el, name, member_ok)) return true;
            return false;
        },
        // `f(xs) if len(xs) > 0 else y`: cada parte por su cuenta. Un `xs`
        // suelto en una rama es el valor de la expresión y sí escapa (el
        // identificador devuelve true).
        .if_expr => {
            const ie = e.data.if_expr;
            return contEscapesExpr(self, ie.cond, name, member_ok) or
                contEscapesExpr(self, ie.then_val, name, member_ok) or
                contEscapesExpr(self, ie.else_val, name, member_ok);
        },
        else => return self.exprReadsName(e, name),
    }
}


pub fn isNamed(e: *Node, name: []const u8) bool {
    return e.kind == .identifier and std.mem.eql(u8, e.data.identifier.name, name);
}


/// Whether `body` may store a reference to the value of `name` somewhere that
/// outlives the current iteration. Reads that only feed an operator (`t + 1`,
/// `t < n`) create new values and are safe; a bare `name` anywhere else (an
/// assignment value, argument, element, return) may alias it.
pub fn blockMayAlias(self: *Codegen, body: []*Node, name: []const u8) bool {
    for (body) |st| if (stmtMayAlias(self, st, name)) return true;
    return false;
}


pub fn stmtMayAlias(self: *Codegen, st: *Node, name: []const u8) bool {
    switch (st.kind) {
        .assign => {
            const a = st.data.assign;
            if (a.target_node) |tn| if (exprMayAlias(self, tn, name)) return true;
            return exprMayAlias(self, a.value, name);
        },
        .aug_assign => {
            const a = st.data.aug_assign;
            if (a.target_node) |tn| if (exprMayAlias(self, tn, name)) return true;
            return exprMayAlias(self, a.value, name);
        },
        .expr_stmt => return exprMayAlias(self, st.data.expr_stmt.expr, name),
        .return_stmt => return if (st.data.return_stmt.value) |v| exprMayAlias(self, v, name) else false,
        .if_stmt => {
            const f = st.data.if_stmt;
            if (exprMayAlias(self, f.cond, name)) return true;
            if (blockMayAlias(self, f.then_body, name)) return true;
            if (f.else_body) |eb| if (blockMayAlias(self, eb, name)) return true;
            return false;
        },
        .while_stmt => {
            const wl = st.data.while_stmt;
            return exprMayAlias(self, wl.cond, name) or blockMayAlias(self, wl.body, name);
        },
        .for_stmt => {
            const f = st.data.for_stmt;
            return exprMayAlias(self, f.iter, name) or blockMayAlias(self, f.body, name);
        },
        .pass_stmt, .break_stmt, .continue_stmt => return false,
        else => return self.stmtReadsName(st, name),
    }
}


pub fn exprMayAlias(self: *Codegen, e: *Node, name: []const u8) bool {
    switch (e.kind) {
        .identifier => return std.mem.eql(u8, e.data.identifier.name, name),
        .int_literal, .float_literal, .bool_literal, .string_literal, .none_literal => return false,
        .binary_op => {
            const b = e.data.binary_op;
            return operandMayAlias(self, b.left, name) or operandMayAlias(self, b.right, name);
        },
        .unary_op => return operandMayAlias(self, e.data.unary_op.operand, name),
        .chained_cmp => {
            for (e.data.chained_cmp.operands) |o| if (operandMayAlias(self, o, name)) return true;
            return false;
        },
        else => return self.exprReadsName(e, name),
    }
}


/// An operator operand: a bare read is consumed, anything else is walked.
pub fn operandMayAlias(self: *Codegen, e: *Node, name: []const u8) bool {
    if (e.kind == .identifier) return false;
    return exprMayAlias(self, e, name);
}
