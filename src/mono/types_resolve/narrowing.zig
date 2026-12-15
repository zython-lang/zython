//! Narrowing inside branches: `isinstance` on dynamic values and
//! `is None` on optionals, and after an `if` that exits.
//!
//! Part of `types_resolve.zig` (split from it; the index re-exports every name).

const std = @import("std");
const excbind = @import("../../excbind.zig");
const stdlib = @import("../../stdlib/mod.zig");
const arrmod = @import("../../stdlib/arrays.zig");
const static_none = @import("../../static_none.zig");
const nummethods = @import("../../nummethods.zig");
const ast = @import("../../ast.zig");
const types = @import("../../types.zig");
const typechecker = @import("../../typechecker.zig");
const Node = ast.Node;
const Type = types.Type;
const mono = @import("../mod.zig");
const Monomorphizer = mono.Monomorphizer;
const MonoError = mono.MonoError;
const Scope = mono.Scope;
const VarInfo = mono.VarInfo;
const isSetterDecorated = mono.isSetterDecorated;
const classes = @import("../classes.zig");
const instances = @import("../instances.zig");
const dcmod = @import("../dataclasses.zig");
const collmod = @import("../collections.zig");
const anyScalar = @import("expr_operators.zig").anyScalar;
const constIntOf = @import("expr_operators.zig").constIntOf;
const numericDunder = @import("expr_operators.zig").numericDunder;
const comparisonDunder = @import("expr_operators.zig").comparisonDunder;
const reflectedDunder = @import("expr_operators.zig").reflectedDunder;
const classVarType = @import("expr_names_members.zig").classVarType;
const optPayload = @import("expr_names_members.zig").optPayload;
const unwrapOptNode = @import("expr_names_members.zig").unwrapOptNode;
const optArgMsg = @import("expr_names_members.zig").optArgMsg;
const binOpSymbol = @import("expr_operators.zig").binOpSymbol;
const pyTypeName = @import("expr_operators.zig").pyTypeName;
const classVarMap = @import("expr_names_members.zig").classVarMap;
const exposeToC = @import("expr_calls.zig").exposeToC;
const dynObjMethod = @import("expr_calls.zig").dynObjMethod;
const iterOver = @import("expr_containers.zig").iterOver;
const methodRetFor = @import("expr_calls.zig").methodRetFor;
const methodRet = @import("expr_calls.zig").methodRet;
const specializeTruthy = @import("expr_calls.zig").specializeTruthy;
const hasOptionalParams = @import("expr_calls.zig").hasOptionalParams;
const hasVariadicParams = @import("expr_calls.zig").hasVariadicParams;
const buildVariadicArgTypes = @import("expr_calls.zig").buildVariadicArgTypes;
const walkStmt = @import("../types_resolve.zig").walkStmt;
const walkAssignStmt = @import("stmt_assign.zig").walkAssignStmt;
const walkReturnStmt = @import("stmt_control.zig").walkReturnStmt;
const walkIfStmt = @import("stmt_control.zig").walkIfStmt;
const walkWhileStmt = @import("stmt_control.zig").walkWhileStmt;
const walkForStmt = @import("stmt_control.zig").walkForStmt;
const walkAugAssignStmt = @import("stmt_assign.zig").walkAugAssignStmt;
const walkDelStmt = @import("stmt_assign.zig").walkDelStmt;
const walkTupleUnpackStmt = @import("stmt_assign.zig").walkTupleUnpackStmt;
const walkNestedDefStmt = @import("stmt_control.zig").walkNestedDefStmt;
const walkTryStmt = @import("stmt_control.zig").walkTryStmt;
const walkMatchStmt = @import("stmt_control.zig").walkMatchStmt;
const walkWithStmt = @import("stmt_control.zig").walkWithStmt;
const methodArgTypes = @import("expr_calls.zig").methodArgTypes;
const ParamCtx = @import("expr_calls.zig").ParamCtx;
const ArrCtx = @import("expr_calls.zig").ArrCtx;
const walkExpr = @import("../types_resolve.zig").walkExpr;
const walkExprInner = @import("../types_resolve.zig").walkExprInner;
const walkIdentifierExpr = @import("expr_names_members.zig").walkIdentifierExpr;
const walkBinaryOpExpr = @import("expr_operators.zig").walkBinaryOpExpr;
const walkUnaryOpExpr = @import("expr_operators.zig").walkUnaryOpExpr;
const walkListExpr = @import("expr_containers.zig").walkListExpr;
const walkIndexExpr = @import("expr_containers.zig").walkIndexExpr;
const walkSliceExpr = @import("expr_containers.zig").walkSliceExpr;
const walkDictExpr = @import("expr_containers.zig").walkDictExpr;
const walkSetExpr = @import("expr_containers.zig").walkSetExpr;
const walkListCompExpr = @import("expr_containers.zig").walkListCompExpr;
const walkDictCompExpr = @import("expr_containers.zig").walkDictCompExpr;
const walkMemberExpr = @import("expr_names_members.zig").walkMemberExpr;
const walkLambdaExpr = @import("expr_names_members.zig").walkLambdaExpr;
const walkCallExpr = @import("expr_calls.zig").walkCallExpr;
const walkYieldExpr = @import("expr_names_members.zig").walkYieldExpr;
const walkIfExpr = @import("expr_operators.zig").walkIfExpr;
const stringMethodReturn = @import("expr_calls.zig").stringMethodReturn;
const iterElemMono = @import("expr_containers.zig").iterElemMono;
const iterObjElem = @import("expr_containers.zig").iterObjElem;
const resolveClosureCall = @import("expr_calls.zig").resolveClosureCall;
const isSuperCall = @import("expr_calls.zig").isSuperCall;
const walkDictIterFor = @import("stmt_control.zig").walkDictIterFor;
const objItemAugAssign = @import("stmt_assign.zig").objItemAugAssign;
const isUnresolvedNone = @import("empty_literals.zig").isUnresolvedNone;
const isEmptyCollLiteral = @import("empty_literals.zig").isEmptyCollLiteral;
const widensToOptional = @import("type_rules.zig").widensToOptional;
const fieldConflict = @import("type_rules.zig").fieldConflict;
const typeHasHole = @import("type_rules.zig").typeHasHole;
const specializeNamedKey = @import("expr_calls.zig").specializeNamedKey;
const declAnnotated = @import("empty_literals.zig").declAnnotated;
const widenElemFromAppend = @import("empty_literals.zig").widenElemFromAppend;
const quietType = @import("type_rules.zig").quietType;
const priorType = @import("type_rules.zig").priorType;
const unpackedType = @import("type_rules.zig").unpackedType;
const dynifyType = @import("type_rules.zig").dynifyType;
const dynifyNode = @import("type_rules.zig").dynifyNode;
const dynifyElements = @import("type_rules.zig").dynifyElements;
const mergeRet = @import("stmt_control.zig").mergeRet;
const isTopStmt = @import("type_rules.zig").isTopStmt;
const valueAdoptsAnnotation = @import("empty_literals.zig").valueAdoptsAnnotation;
const adoptsDeclType = @import("empty_literals.zig").adoptsDeclType;
const FnCollect = @import("function_values.zig").FnCollect;
const fnNameOf = @import("function_values.zig").fnNameOf;
const markFnValue = @import("function_values.zig").markFnValue;
const callTakesFnValues = @import("function_values.zig").callTakesFnValues;
const collectIn = @import("function_values.zig").collectIn;
const collectFnValues = @import("function_values.zig").collectFnValues;
const fnArityOk = @import("function_values.zig").fnArityOk;
const fnFlowOf = @import("function_values.zig").fnFlowOf;
const recordFnFlow = @import("function_values.zig").recordFnFlow;
const callFuncValue = @import("function_values.zig").callFuncValue;
const callbackParamType = @import("function_values.zig").callbackParamType;
const specializeCallbacks = @import("function_values.zig").specializeCallbacks;

/// ¿Puede este nodo adoptar el tipo de su declaración? Solo los que no tienen
/// uno propio: un literal de colección vacío y `None`.
/// ¿Puede el **valor** adoptar el tipo de la anotación?
///
/// Un literal sí: `[]` o `1.5` se construyen directamente con el tipo pedido.
/// Un nombre o una llamada no: su tipo es el que ya tienen, y reescribirlo
/// sería mentir sobre lo que hay en esa variable —además de borrar la
/// conversión que hace falta al entrar (`self.x: f32 = x` con `x` de 64 bits).
/// Estrecha un opcional cuando la comprobación de `None` se lleva su caso.
///
/// Solo si la rama que trata el `None` **sale** (return, raise, continue,
/// break): únicamente entonces el resto del código tiene demostrado lo
/// contrario.
/// El tipo que tiene un valor dinámico dentro de `if isinstance(v, C):`.
pub fn dynNarrowType(self: *Monomorphizer, cls: []const u8) MonoError!?*Type {
    // (`isinstance(member, types.FunctionType)`: a function, not an object
    // of that class.)
    if (@import("../classes.zig").interpreterTypeStandIn(cls)) return null;
    if (self.classes.contains(cls)) {
        // Con subclases, lo guardado puede ser cualquiera de ellas: la unión
        // polimórfica, con despacho virtual.
        if (self.polySubclasses(cls).len > 1) return try instances.polyInstance(self, cls);
        return try self.store.mkInstance(cls);
    }
    if (std.mem.eql(u8, cls, "str")) return try self.store.mkString();
    if (std.mem.eql(u8, cls, "int")) return try self.store.mkInt(64, true);
    if (std.mem.eql(u8, cls, "float")) return try self.store.mkFloat(64);
    if (std.mem.eql(u8, cls, "bool")) return try self.store.mkBool();
    return null;
}


pub const OptSaved = ?struct { owner: *Scope, name: []const u8, vi: VarInfo };


/// Estrecha `name` a su contenido en la rama donde no puede ser `None`
/// (`in_else`: la rama `else` de un `is None`). Devuelve lo que restaurar.
pub fn narrowOptIn(scope: *Scope, t: anytype, in_else: bool) MonoError!OptSaved {
    const nt = t orelse return null;
    if (nt.true_means_none != in_else) return null;
    const owner = scope.owner(nt.name) orelse return null;
    const vi = owner.vars.get(nt.name) orelse return null;
    if (vi.ty.kind != .optional) return null;
    const payload = vi.ty.elem orelse return null;
    var nvi = vi;
    nvi.ty = payload;
    try owner.vars.put(nt.name, nvi);
    return .{ .owner = owner, .name = nt.name, .vi = vi };
}


pub fn restoreOpt(_: *Scope, sv: OptSaved) MonoError!void {
    const s = sv orelse return;
    // Si la rama reasignó el nombre a otra cosa, manda lo reasignado.
    const cur = s.owner.vars.get(s.name) orelse return;
    if (s.vi.ty.elem) |p| if (cur.ty == p) try s.owner.vars.put(s.name, s.vi);
}


pub fn narrowNoneAfterIf(self: *Monomorphizer, s: ast.If, scope: *Scope) MonoError!void {
    const t = monoNoneTest(s.cond) orelse return;
    const exits_then = blockExits(s.then_body);
    const exits_else = if (s.else_body) |eb| blockExits(eb) else false;
    // Sobrevive la rama contraria a la que se fue.
    const survives_non_none = if (t.true_means_none) exits_then else exits_else;
    if (!survives_non_none) return;
    const owner = scope.owner(t.name) orelse return;
    // (A variable of the module is not this function's to narrow: other
    // code reads it too.)
    if (self.module_scope) |ms| if (owner == ms) return;
    const cur = (owner.vars.get(t.name) orelse return).ty;
    if (cur.kind != .optional) return;
    const payload = cur.elem orelse return;
    // (Until the end of the block this `if` is in: `undoNarrows`.)
    try self.narrow_log.append(self.arena, .{ .owner = owner, .name = t.name, .vi = owner.vars.get(t.name).? });
    try owner.vars.put(t.name, .{ .ty = payload });
}


pub fn monoNoneTest(cond: *Node) ?struct { name: []const u8, true_means_none: bool } {
    if (cond.kind == .unary_op and cond.data.unary_op.op == .not) {
        if (cond.data.unary_op.operand.kind == .binary_op and cond.data.unary_op.operand.data.binary_op.op == .logic_and) return null;
        if (monoNoneTest(cond.data.unary_op.operand)) |inner| {
            return .{ .name = inner.name, .true_means_none = !inner.true_means_none };
        }
        return null;
    }
    // `if x:`: where it is true `x` is not None (where false it may be None
    // or falsy: nothing follows for that branch, as for `x is not None`).
    if (cond.kind == .identifier) return .{ .name = cond.data.identifier.name, .true_means_none = false };
    if (cond.kind != .binary_op) return null;
    const b = cond.data.binary_op;
    // `x is not None and ...` (either side): `x` is not None where the
    // whole is true (nothing follows for the other branch).
    if (b.op == .logic_and) {
        if (monoNoneTest(b.left)) |t| if (!t.true_means_none and !isAndChain(b.left)) return t;
        if (monoNoneTest(b.right)) |t| if (!t.true_means_none and !isAndChain(b.right)) return t;
        if (b.left.kind == .binary_op and b.left.data.binary_op.op == .logic_and) return monoNoneTest(b.left);
        return null;
    }
    const is_eq = b.op == .is or b.op == .eq;
    const is_ne = b.op == .is_not or b.op == .neq;
    if (!is_eq and !is_ne) return null;
    var name: []const u8 = undefined;
    if (b.left.kind == .identifier and b.right.kind == .none_literal) {
        name = b.left.data.identifier.name;
    } else if (b.right.kind == .identifier and b.left.kind == .none_literal) {
        name = b.right.data.identifier.name;
    } else return null;
    return .{ .name = name, .true_means_none = is_eq };
}


pub fn blockExits(body: []const *Node) bool {
    if (body.len == 0) return false;
    const last = body[body.len - 1];
    return switch (last.kind) {
        .return_stmt, .raise_stmt, .continue_stmt, .break_stmt => true,
        .if_stmt => blk: {
            const i = last.data.if_stmt;
            const eb = i.else_body orelse break :blk false;
            break :blk blockExits(i.then_body) and blockExits(eb);
        },
        else => false,
    };
}

fn isAndChain(n: *const Node) bool {
    return n.kind == .binary_op and n.data.binary_op.op == .logic_and;
}
