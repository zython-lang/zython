//! Empty literals (`[]`, `{}`, `None`) whose type comes from later use:
//! `append`, subscripts, later assignments, arguments of calls.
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
const widensToOptional = @import("type_rules.zig").widensToOptional;
const fieldConflict = @import("type_rules.zig").fieldConflict;
const typeHasHole = @import("type_rules.zig").typeHasHole;
const specializeNamedKey = @import("expr_calls.zig").specializeNamedKey;
const quietType = @import("type_rules.zig").quietType;
const priorType = @import("type_rules.zig").priorType;
const unpackedType = @import("type_rules.zig").unpackedType;
const dynifyType = @import("type_rules.zig").dynifyType;
const dynifyNode = @import("type_rules.zig").dynifyNode;
const dynifyElements = @import("type_rules.zig").dynifyElements;
const mergeRet = @import("stmt_control.zig").mergeRet;
const dynNarrowType = @import("narrowing.zig").dynNarrowType;
const isTopStmt = @import("type_rules.zig").isTopStmt;
const OptSaved = @import("narrowing.zig").OptSaved;
const narrowOptIn = @import("narrowing.zig").narrowOptIn;
const restoreOpt = @import("narrowing.zig").restoreOpt;
const narrowNoneAfterIf = @import("narrowing.zig").narrowNoneAfterIf;
const monoNoneTest = @import("narrowing.zig").monoNoneTest;
const blockExits = @import("narrowing.zig").blockExits;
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







/// `None` sin tipo de carga resuelto: `none` a secas o `?void`.
pub fn isUnresolvedNone(t: *Type) bool {
    if (t.kind == .none) return true;
    if (t.kind != .optional) return false;
    const e = t.elem orelse return true;
    return e.kind == .void or e.kind == .unknown or e.kind == .none;
}


pub fn isEmptyCollLiteral(arg: *Node) bool {
    return switch (arg.kind) {
        .list => arg.data.list.elements.len == 0,
        .dict => arg.data.dict.entries.len == 0,
        .set => arg.data.set.elements.len == 0,
        else => false,
    };
}








/// Corrige el tipo de elemento de una colección declarada vacía a partir del
/// primer `append`/`add`/`insert` que se le hace. Reata el nombre en el ámbito
/// donde vive y parchea el nodo de la declaración, que es de donde el generador
/// saca el tipo del contenedor.
/// `xs.append(v)` con `v` de un tipo que no encaja en el elemento ya fijado.
///
/// Python no tiene aquí ningún problema: la lista guarda las dos cosas. Zython
/// necesita un tipo, así que toma el que une a los dos —`("push", 3)` y
/// `("op", "+")` dan `tuple[str, dinámico]`— y corrige la declaración. Ensanchar
/// es lo único correcto: quedarse con el primero hacía que el segundo `append`
/// ni compilara, que es como se encontró (`perf_tests/55_maquina_pila.zy`).
/// ¿El nombre se declaró con una anotación explícita de tipo concreto?
///
/// Una anotación es una decisión del programador, no una inferencia: si dijo
/// `verts: list[f32] = []`, un `append` de un `f64` tiene que convertirse al
/// entrar, no ensanchar la lista a `f64`. Ensancharla rompía justo el caso para
/// el que existe la anotación —un buffer que cruza a C con un ancho fijo.
/// (A machine type: a Python type does not change what goes in, `annotKeeps`.)
pub fn declAnnotated(self: *Monomorphizer, name: []const u8) bool {
    const decl = self.decl_nodes.get(name) orelse return false;
    if (decl.kind != .assign) return false;
    const an = decl.data.assign.type_annot orelse return false;
    if (!types.annotationIsMachine(an)) return false;
    const ty = (types.parseAnnotation(self.store, an) catch return false) orelse return false;
    return !typeHasHole(ty) and ty.kind != .unknown;
}


/// `xs.append(v)` (or `add`, `appendleft`, `insert`) with `v` of another
/// type than the items: the container's item type widens in place, so every
/// name and field holding this container sees it (as a literal with both
/// would). A container whose declaration names its item type converts what
/// goes in instead.
pub fn widenElemFromAppend(self: *Monomorphizer, c: ast.Call, recv_ty: *Type, arg_types: []const *Type, scope: *Scope) MonoError!void {
    _ = scope;
    const m = c.callee.data.member;
    if (m.target.kind == .identifier and declAnnotated(self, m.target.data.identifier.name)) return;
    const idx: usize = if (std.mem.eql(u8, m.name, "append") or std.mem.eql(u8, m.name, "add") or std.mem.eql(u8, m.name, "appendleft"))
        0
    else if (std.mem.eql(u8, m.name, "insert"))
        1
    else
        return;
    if (arg_types.len <= idx) return;
    // `xs.append(xs)`: a list that holds itself has items of no fixed type
    // (its own type would be endless), each the very object (`xs[0] is xs`).
    if (c.args.len > idx and c.args[idx].kind == .identifier and m.target.kind == .identifier and
        std.mem.eql(u8, c.args[idx].data.identifier.name, m.target.data.identifier.name))
    {
        if (recv_ty.elem == null or recv_ty.elem.?.kind != .dynamic) recv_ty.elem = try self.store.mkDynamic();
        return;
    }
    const cur = recv_ty.elem orelse return;
    var elem = arg_types[idx];
    // `xs.append(None)` on a list of lists: its items are optional.
    if (elem.kind == .none and cur.kind != .optional and cur.kind != .dynamic and cur.kind != .unknown and cur.kind != .none and !typeHasHole(cur))
        elem = try self.store.mkOptional(cur);
    if (elem.kind == .void or elem.kind == .none or elem.kind == .unknown or typeHasHole(elem) or cur.eql(elem)) return;
    const unified = try instances.unifyElem(self, cur, elem);
    if (!unified.eql(cur)) recv_ty.elem = unified;
}

/// `d.setdefault(k, v)` / `d.update(k=v)` with `v` of another type than the
/// values: the dict's value type widens in place (see `widenElemFromAppend`).
pub fn widenDictValue(self: *Monomorphizer, target: ?*Node, recv_ty: *Type, val: *Type, scope: *Scope) MonoError!void {
    _ = target;
    _ = scope;
    if (recv_ty.fixed) return;
    const cur = recv_ty.elem orelse return;
    // (A value still partly unknown, `{}`, of the same kind is filled by its
    // uses; of another kind, `setdefault("reg", {})` in a dict of str, the
    // values already differ.)
    if (val.kind == .void or val.kind == .unknown or cur.eql(val)) return;
    if (cur.kind == .unknown) {
        @import("type_rules.zig").meet(cur, val);
        return;
    }
    if ((typeHasHole(val) or typeHasHole(cur)) and val.kind == cur.kind) return;
    const unified = try instances.unifyElem(self, cur, val);
    if (!unified.eql(cur)) recv_ty.elem = unified;
}

/// `d.setdefault(k, v)` with a key of another type than the ones the dict
/// held so far (a dict made empty, filled by objects of other types): its
/// keys widen, as its values do (`widenDictValue`).
pub fn widenDictKey(self: *Monomorphizer, recv_ty: *Type, key: *Type) MonoError!void {
    if (recv_ty.fixed) return;
    const cur = recv_ty.key orelse return;
    if (key.kind == .void or key.kind == .unknown or cur.eql(key)) return;
    if (cur.kind == .unknown) {
        @import("type_rules.zig").meet(cur, key);
        return;
    }
    if (typeHasHole(key) or typeHasHole(cur)) return;
    const unified = try instances.unifyElem(self, cur, key);
    if (!unified.eql(cur)) recv_ty.key = unified;
}

/// `d.update(other)` / `d |= other`: widen `d`'s key and value types from
/// another dict, a dynamic value, or an iterable of `(key, value)` pairs.
pub fn widenDictFromArg(self: *Monomorphizer, target: ?*Node, recv_ty: *Type, arg_ty: *Type, scope: *Scope) MonoError!void {
    if (recv_ty.fixed) return;
    if (arg_ty.kind == .dict) {
        if (arg_ty.key) |k| try widenDictKey(self, recv_ty, k);
        if (arg_ty.elem) |v| try widenDictValue(self, target, recv_ty, v, scope);
        return;
    }
    if (arg_ty.kind == .dynamic) {
        try widenDictKey(self, recv_ty, arg_ty);
        try widenDictValue(self, target, recv_ty, arg_ty, scope);
        return;
    }
    const pe = iterElemMono(self, arg_ty);
    if (pe.kind == .tuple and pe.tuple_elems.len == 2) {
        try widenDictKey(self, recv_ty, pe.tuple_elems[0]);
        try widenDictValue(self, target, recv_ty, pe.tuple_elems[1], scope);
    } else if (pe.kind == .string) {
        const st = try self.store.mkString();
        try widenDictKey(self, recv_ty, st);
        try widenDictValue(self, target, recv_ty, st, scope);
    } else if (pe.kind == .list and pe.elem != null) {
        try widenDictKey(self, recv_ty, pe.elem.?);
        try widenDictValue(self, target, recv_ty, pe.elem.?, scope);
    } else if (pe.kind == .dynamic) {
        try widenDictKey(self, recv_ty, pe);
        try widenDictValue(self, target, recv_ty, pe, scope);
    }
}

pub fn valueAdoptsAnnotation(v: *Node) bool {
    return switch (v.kind) {
        .list, .dict, .set, .tuple, .none_literal, .int_literal, .float_literal => true,
        else => false,
    };
}

pub fn adoptsDeclType(v: *Node) bool {
    return switch (v.kind) {
        .none_literal => true,
        .list => v.data.list.elements.len == 0,
        .set => v.data.set.elements.len == 0,
        .dict => v.data.dict.entries.len == 0,
        // `deque()`, `Counter()`, `defaultdict(list)`: el uso fija el tipo.
        .call => v.data.call.callee.kind == .identifier and collmod.which(v.data.call.callee.data.identifier.name) != null,
        else => false,
    };
}
