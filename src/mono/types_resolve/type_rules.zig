//! Shared type rules: holes (`unknown`), field conflicts and widening,
//! turning values dynamic, prior types, read-only lookups (`quietType`).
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
const specializeNamedKey = @import("expr_calls.zig").specializeNamedKey;
const declAnnotated = @import("empty_literals.zig").declAnnotated;
const widenElemFromAppend = @import("empty_literals.zig").widenElemFromAppend;
const mergeRet = @import("stmt_control.zig").mergeRet;
const dynNarrowType = @import("narrowing.zig").dynNarrowType;
const OptSaved = @import("narrowing.zig").OptSaved;
const narrowOptIn = @import("narrowing.zig").narrowOptIn;
const restoreOpt = @import("narrowing.zig").restoreOpt;
const narrowNoneAfterIf = @import("narrowing.zig").narrowNoneAfterIf;
const monoNoneTest = @import("narrowing.zig").monoNoneTest;
const blockExits = @import("narrowing.zig").blockExits;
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

/// ¿Este tipo tiene algún hueco sin resolver, a cualquier profundidad? Un
/// `tuple(int, unknown)` no es `unknown`, pero tampoco sirve para declarar nada.
/// ¿Recibe un campo de tipo `cur` un valor de tipo `vt` que no cabe en él?
/// Los números se entienden entre sí, y lo aún sin decidir (`None`, un
/// vacío, un opcional) lo cierran otras reglas.
/// A field of type `T` that now receives a `?T`: the optional.
pub fn widensToOptional(cur: *Type, vt: *Type) ?*Type {
    if (cur.kind == .optional or cur.kind == .none or cur.kind == .dynamic) return null;
    if (vt.kind != .optional) return null;
    const e = vt.elem orelse return null;
    return if (e.eql(cur)) vt else null;
}


pub fn fieldConflict(cur: *Type, vt: *Type) bool {
    if (cur.kind == .dynamic or typeHasHole(cur) or typeHasHole(vt)) return false;
    if (vt.kind == .dynamic) return true;
    // `?T` against a value that does not fit in `T` (or the other way round).
    if (cur.kind == .optional and cur.elem != null and vt.kind != .optional and vt.kind != .none)
        return fieldConflict(cur.elem.?, vt);
    if (vt.kind == .optional and vt.elem != null and cur.kind != .optional and cur.kind != .none)
        return fieldConflict(cur, vt.elem.?);
    if (cur.kind == .optional and vt.kind == .optional and cur.elem != null and vt.elem != null)
        return fieldConflict(cur.elem.?, vt.elem.?);
    const soft = [_]types.TypeKind{ .unknown, .none, .void, .optional };
    for (soft) |k| if (cur.kind == k or vt.kind == k) return false;
    if (vt.kind == .dynamic) return true;
    if (cur.isNumeric() and vt.isNumeric()) return false;
    if (cur.kind != vt.kind) return true;
    // Dos clases distintas (sin herencia de por medio: eso es polimorfismo).
    if (cur.kind == .instance) return !cur.is_polymorphic and !vt.is_polymorphic and
        !std.mem.eql(u8, cur.class_name, vt.class_name) and !cur.is_class_ref;
    // Two different lambdas or nested functions: each is its own struct.
    if (cur.kind == .closure) return cur.lambda_node != vt.lambda_node;
    if (cur.kind == .closure_union) {
        if (vt.kind == .closure_union) return cur.union_id != vt.union_id;
        if (vt.kind == .closure) {
            for (cur.union_members) |m| if (m.closure_id == vt.closure_id) return false;
            return true;
        }
        return true;
    }
    return false;
}


/// A list, set or dict field filled with elements of types that do not fit
/// in one (`self.args = args` with `list[int]` and `list[str]`): the same
/// container of dynamic elements. Null when nothing needs widening.
pub fn containerWiden(store: *types.TypeStore, cur: *Type, vt: *Type) !?*Type {
    if (cur.kind != vt.kind or cur.fixed_len != null or vt.fixed_len != null) return null;
    const clash = struct {
        fn f(a: ?*Type, b: ?*Type) bool {
            const x = a orelse return false;
            const y = b orelse return false;
            if (typeHasHole(x) or typeHasHole(y) or x.kind == .dynamic) return false;
            return fieldConflict(x, y) or fieldConflict(y, x);
        }
    }.f;
    switch (cur.kind) {
        .list, .set => {
            if (!clash(cur.elem, vt.elem)) return null;
            const dyn = try store.mkDynamic();
            return if (cur.kind == .list) try store.mkList(dyn) else try store.mkSet(dyn);
        },
        .dict => {
            const kc = clash(cur.key, vt.key);
            const vc = clash(cur.elem, vt.elem);
            if (!kc and !vc) return null;
            const dyn = try store.mkDynamic();
            return try store.mkDict(if (kc) dyn else cur.key.?, if (vc) dyn else cur.elem.?);
        },
        else => return null,
    }
}

pub fn typeHasHole(t: ?*Type) bool {
    const ty = t orelse return true;
    switch (ty.kind) {
        .unknown => return true,
        .list, .set => return typeHasHole(ty.elem),
        .dict => return typeHasHole(ty.key) or typeHasHole(ty.elem),
        .optional => return typeHasHole(ty.elem),
        // `iter(xs)` before `xs` has an element type.
        .generator => return ty.gen_id == types.TypeStore.iter_gen_id and typeHasHole(ty.elem),
        .tuple => {
            for (ty.tuple_elems) |e| {
                if (typeHasHole(e)) return true;
            }
            return false;
        },
        else => return false,
    }
}


/// Two types that meet (the two sides of an assignment, of `a or b`, of a
/// conditional expression): the holes of each are bound by the other.
pub fn meet(a: *Type, b: *Type) void {
    _ = bindHoles(a, b);
    _ = bindHoles(b, a);
}

/// Unify a type that still has holes (`unknown`: a type variable, such as the
/// item type of `[]`) with a known one by binding each hole **in place**:
/// every node, variable, field and container that holds the hole sees the
/// binding at once. True when something was bound.
pub fn bindHoles(hole: *Type, t: *Type) bool {
    if (hole == t) return false;
    switch (hole.kind) {
        .unknown => {
            if (t.kind == .unknown or occurs(hole, t)) return false;
            hole.becomes(t);
            return true;
        },
        .list, .set, .optional => {
            if (t.kind != hole.kind) return false;
            const he = hole.elem orelse return false;
            const te = t.elem orelse return false;
            return bindHoles(he, te);
        },
        .dict => {
            if (t.kind != .dict) return false;
            var any = false;
            if (hole.key) |hk| if (t.key) |tk| {
                any = bindHoles(hk, tk) or any;
            };
            if (hole.elem) |he| if (t.elem) |te| {
                any = bindHoles(he, te) or any;
            };
            return any;
        },
        .tuple => {
            if (t.kind != .tuple or t.tuple_elems.len != hole.tuple_elems.len) return false;
            var any = false;
            for (hole.tuple_elems, t.tuple_elems) |h, x| any = bindHoles(h, x) or any;
            return any;
        },
        else => return false,
    }
}

/// Does `t` contain the type variable `v`? (Binding `v` to it would loop.)
fn occurs(v: *const Type, t: *const Type) bool {
    if (v == t) return true;
    if (t.elem) |e| if (occurs(v, e)) return true;
    if (t.key) |k| if (occurs(v, k)) return true;
    if (t.kind == .tuple) for (t.tuple_elems) |e| if (occurs(v, e)) return true;
    return false;
}

/// Read-only type lookup for scanning: resolves identifiers/literals and
/// simple index/member expressions from `scope` without specializing or
/// mutating monomorphizer state. Returns null when the type is unknown.
pub fn quietType(self: *Monomorphizer, node: *Node, scope: *Scope) ?*Type {
    switch (node.kind) {
        .identifier => {
            if (scope.lookup(node.data.identifier.name)) |vi| {
                if (vi.ty.kind != .unknown) return vi.ty;
            }
            return null;
        },
        .int_literal => {
            const info = types.intTypeForValue(node.data.int_literal.value);
            return self.store.mkInt(info.bits, info.signed) catch null;
        },
        .float_literal => return self.store.mkFloat(64) catch null,
        .string_literal => return (if (node.data.string_literal.is_bytes) self.store.mkBytes() else self.store.mkString()) catch null,
        .bool_literal => return self.store.mkBool() catch null,
        .index => {
            const tgt = quietType(self, node.data.index.target, scope) orelse return null;
            if (tgt.kind == .list or tgt.kind == .set) return tgt.elem;
            if (tgt.kind == .dict) return tgt.elem;
            return null;
        },
        else => {
            // Fall back to the node's previously-computed type, if any.
            const t = priorType(self, node) orelse return null;
            if (t.kind == .unknown or t.kind == .none) return null;
            return t;
        },
    }
}


/// The type previously recorded on a node (by the type checker), if any.
/// Used to recover usage-inferred types for empty collection literals.
pub fn priorType(self: *Monomorphizer, node: *Node) ?*Type {
    const id = if (node.type_id != 0) node.type_id else self.prior_types.get(node) orelse 0;
    if (id == 0) return null;
    if (id - 1 >= self.store.types.items.len) return null;
    return self.store.types.items[id - 1];
}


/// El tipo que le toca al destino `i` de un desempaquetado.
///
/// De una tupla sale el elemento de esa posición; de una lista, un set o un
/// string, el tipo de sus elementos, que es el mismo para todos. Un destino
/// con `*` recoge una lista de lo que quede.
pub fn unpackedType(self: *Monomorphizer, rhs: ?*Type, tu: ast.TupleUnpack, i: usize) MonoError!?*Type {
    const t = rhs orelse return null;
    if (tu.star_index) |si| {
        if (si == i) {
            const elem = if (t.kind == .tuple)
                (if (t.tuple_elems.len > 0) t.tuple_elems[0] else return null)
            else if (t.kind == .string)
                try self.store.mkString()
            else if (t.kind == .range)
                try self.store.mkInt(64, true)
            else if (t.kind == .dictview)
                t.ret.?
            else if (t.kind == .dict)
                (t.key orelse return null)
            else
                (t.elem orelse return null);
            return try self.store.mkList(elem);
        }
        // Pasado el `*`, las posiciones de una tupla cuentan desde el final;
        // las de una secuencia de un solo tipo de elemento son ese tipo.
        if (i > si and t.kind == .tuple) {
            const from_end = tu.targets.len - i;
            if (from_end > t.tuple_elems.len) return null;
            return t.tuple_elems[t.tuple_elems.len - from_end];
        }
    }
    switch (t.kind) {
        .tuple => {
            if (i >= t.tuple_elems.len) return null;
            return t.tuple_elems[i];
        },
        // (A generator: what it yields, taken one by one.)
        .list, .set, .generator => return t.elem,
        // A range gives ints; a dict, its keys.
        .range => return try self.store.mkInt(64, true),
        .dictview => return t.ret,
        .dict => return t.key,
        .string => return try self.store.mkString(),
        .dynamic => return t,
        // A namedtuple: the field in that position.
        .instance => {
            const cn = self.classes.get(t.class_name) orelse return null;
            const cd = cn.data.class_def;
            if (!cd.is_namedtuple or i >= cd.dc_fields.len) return null;
            return @import("../classes.zig").fieldType(self, t.class_name, cd.dc_fields[i].name) orelse try self.store.mkDynamic();
        },
        else => return null,
    }
}


/// Un contenedor que va a vivir dentro de un valor dinámico se construye
/// **dinámico desde el principio**.
///
/// La alternativa —guardarlo con su tipo concreto y convertirlo al empaquetarlo—
/// no sirve: si dentro de un `ZyAny` hubiera un `ZyList(ZyInt)`, un
/// `xs.append("hola")` posterior no tendría dónde guardar el string, y convertir
/// significa copiar, que rompe el aliasing de Python (`d["tags"].append(x)`
/// tiene que mutar la lista de dentro, no una copia).
///
/// Como todo lo que vive dentro de un `ZyAny` es a su vez dinámico, la
/// conversión del **tipo** es recursiva y el conjunto de formas posibles queda
/// cerrado: lista, dict y conjunto de `ZyAny`.
pub fn dynifyType(self: *Monomorphizer, t: *Type) MonoError!*Type {
    return switch (t.kind) {
        .list => try self.store.mkList(try self.store.mkDynamic()),
        .set => try self.store.mkSet(try self.store.mkDynamic()),
        .dict => try self.store.mkDict(try self.store.mkDynamic(), try self.store.mkDynamic()),
        .tuple => t,
        else => t,
    };
}


pub fn dynifyNode(self: *Monomorphizer, node: *Node) MonoError!void {
    if (node.type_id == 0 or node.type_id - 1 >= self.store.types.items.len) return;
    const t = self.store.types.items[node.type_id - 1];
    // A nested def, lambda, or closure union that becomes a value of any type:
    // what holds it may set its attributes (`setattr(wrapper, attr, value)` in
    // `functools.update_wrapper`), so it is made with its dict.
    try self.markClosureFattr(t);
    // A tuple written out: the containers in it.
    if (node.kind == .tuple) for (node.data.tuple.elements) |e| try dynifyNode(self, e);
    if (t.kind != .list and t.kind != .set and t.kind != .dict) return;
    // A container a name or a field holds (also through `name := value` or
    // `a if c else b`): that storage holds items of any type, as the dynamic
    // value may store (`shareIntoDynamic`).
    switch (node.kind) {
        .identifier, .member, .walrus_expr, .if_expr => return @import("stmt_assign.zig").shareIntoDynamic(self, node, null),
        // A container written out is made here: made with items of any type.
        .list, .set, .dict, .list_comp, .set_comp, .dict_comp => {},
        // So is an empty one made by its type (`dict()`, a dataclass
        // field's `default_factory=dict`).
        .call => {
            const cal = node.data.call.callee;
            if (node.data.call.args.len != 0 or node.data.call.kwargs.len != 0 or cal.kind != .identifier) return;
            const nm = cal.data.identifier.name;
            if (!std.mem.eql(u8, nm, "dict") and !std.mem.eql(u8, nm, "list") and !std.mem.eql(u8, nm, "set")) return;
        },
        // Any other (`t[1]`, `f()`) is a container made elsewhere, of the
        // type it has: what makes it is what widens it (codegen/widen.zig).
        else => return,
    }
    const d = try dynifyType(self, t);
    node.type_id = self.tid(d);
    // Y hacia dentro: los elementos de ese contenedor también son dinámicos.
    switch (node.kind) {
        .list => for (node.data.list.elements) |e| try dynifyNode(self, e),
        .set => for (node.data.set.elements) |e| try dynifyNode(self, e),
        .dict => for (node.data.dict.entries) |e| {
            try dynifyNode(self, e.key);
            try dynifyNode(self, e.value);
        },
        else => {},
    }
}


pub fn dynifyElements(self: *Monomorphizer, elems: []*Node) MonoError!void {
    for (elems) |e| try dynifyNode(self, e);
}


/// ¿Es `node` una sentencia del nivel superior del cuerpo que se recorre
/// (no dentro de un `if` ni de un bucle)?
pub fn isTopStmt(self: *Monomorphizer, node: *Node) bool {
    for (self.cur_body) |st| if (st == node) return true;
    for (self.program_top) |st| if (st == node) return true;
    return false;
}
