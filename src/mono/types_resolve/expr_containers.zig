//! Types of literals and containers: lists, dicts, sets, indexing,
//! slicing, comprehensions, and what iterating a value yields.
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
const walkMemberExpr = @import("expr_names_members.zig").walkMemberExpr;
const walkLambdaExpr = @import("expr_names_members.zig").walkLambdaExpr;
const walkCallExpr = @import("expr_calls.zig").walkCallExpr;
const walkYieldExpr = @import("expr_names_members.zig").walkYieldExpr;
const walkIfExpr = @import("expr_operators.zig").walkIfExpr;
const stringMethodReturn = @import("expr_calls.zig").stringMethodReturn;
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
const dynNarrowType = @import("narrowing.zig").dynNarrowType;
const isTopStmt = @import("type_rules.zig").isTopStmt;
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

/// `.list` in `walkExprInner`.
pub fn walkListExpr(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!*Type {
    const elems = node.data.list.elements;
    if (elems.len == 0) {
        // (A prior "any items" is not kept: it may come from a pass that did
        // not know what goes in yet (an array of `math`); the appends widen
        // it again when they hold items of several types.)
        if (priorType(self, node)) |pt| {
            if (pt.kind == .list and pt.elem != null and pt.elem.?.kind != .unknown and pt.elem.?.kind != .dynamic) return pt;
        }
        return self.store.mkList(try self.store.mkUnknown());
    }
    var elem = try walkExpr(self, elems[0], scope);
    for (elems[1..]) |e| {
        const et = try walkExpr(self, e, scope);
        // Heterogeneous elements unify to the dynamic value type
        // (ZyAny) rather than erroring, matching the type checker.
        elem = try instances.unifyElemClasses(self, elem, et);
    }
    // A list of classes (`[B]`): dynamic values, as with several classes.
    if (elem.is_class_ref) elem = try self.store.mkDynamic();
    // (Each item goes where the list's items go, `intoSlot`.)
    for (elems) |e| try instances.intoSlot(self, e, elem);
    return self.store.mkList(elem);
}


/// An object where Python wants an integer (a sequence's index): its
/// `__index__()` (`slot` becomes that call). Its type.
pub fn asIndex(self: *Monomorphizer, slot: **Node, t: *Type, scope: *Scope) MonoError!*Type {
    if (t.kind != .instance or t.is_class_ref or classes.classMethod(self, t.class_name, "__index__") == null) return t;
    const x = slot.*;
    const callee = try self.arena.create(Node);
    callee.* = .{ .kind = .member, .line = x.line, .col = x.col, .file = x.file, .data = .{ .member = .{ .target = x, .name = "__index__" } } };
    const call = try self.arena.create(Node);
    call.* = .{ .kind = .call, .line = x.line, .col = x.col, .file = x.file, .data = .{ .call = .{ .callee = callee, .args = &.{} } } };
    slot.* = call;
    return walkExpr(self, call, scope);
}

/// `.index` in `walkExprInner`.
pub fn walkIndexExpr(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!*Type {
    if (try dcmod.rewriteNtIndex(self, node, scope)) return walkExpr(self, node, scope);
    const idx = node.data.index;
    const tt_raw = try walkExpr(self, idx.target, scope);
    // `xs[s]` con un objeto `slice`: del tipo de `xs`.
    if (tt_raw.kind == .list or tt_raw.kind == .string or tt_raw.kind == .bytes) {
        const it0 = try walkExpr(self, idx.index, scope);
        if (it0.kind == .slice) return tt_raw;
    }
    if (tt_raw.kind == .instance and std.mem.eql(u8, tt_raw.class_name, "__ZyStructTime")) {
        _ = try walkExpr(self, idx.index, scope);
        return self.store.mkInt(64, true);
    }
    // Indexar a través de un opcional (`if self.lim is not None:
    // self.lim[1]`) indexa el valor de dentro; si es None, en Python
    // es un TypeError, y aquí la comprobación la hace el generador.
    // (An array of `math` through the explicit unwrap: its indexing is the
    // runtime's, which takes the array itself.)
    // (A container too: the unwrap is then explicit wherever the index is,
    // a comprehension's iterable included.)
    const tt = if (optPayload(tt_raw)) |pl| (if (arrmod.ndOf(pl) != null or pl.kind == .tuple or pl.kind == .list)
        try unwrapOptNode(self, &node.data.index.target, tt_raw, "'NoneType' object is not subscriptable", false)
    else if (tt_raw.elem) |e| e else tt_raw) else if (tt_raw.kind == .optional and tt_raw.elem != null) tt_raw.elem.? else tt_raw;
    var it = try walkExpr(self, idx.index, scope);
    // A sequence indexed by an object: by its `__index__`, as Python does.
    switch (tt.kind) {
        .list, .tuple, .string, .bytes, .bytearray, .range => it = try asIndex(self, &node.data.index.index, it, scope),
        else => {},
    }
    // A sequence indexed by what is no integer (`xs["a"]`): Python's
    // TypeError when it runs.
    if (self.unknown_dynamic) switch (tt.kind) {
        .list, .tuple, .string, .bytes, .bytearray, .range => switch (it.kind) {
            .string, .float, .none, .list, .dict, .set, .tuple, .bytes, .bytearray => {
                const ops = @import("expr_operators.zig");
                const msg = if (tt.kind == .string)
                    try std.fmt.allocPrint(self.arena, "string indices must be integers, not '{s}'", .{ops.pyTypeName(it)})
                else
                    try std.fmt.allocPrint(self.arena, "{s} indices must be integers or slices, not {s}", .{ if (tt.kind == .bytes) "byte" else if (tt.kind == .list and tt.fixed_len == null) "list" else ops.pyTypeName(tt), ops.pyTypeName(it) });
                return runtimeTypeError(self, node, scope, msg);
            },
            else => {},
        },
        else => {},
    };
    // An index of no fixed type may be a `slice` object (`xs[i]` with `i`
    // any value): an item or a part, decided when it runs
    // (`__zy_any_getitem`).
    if (it.kind == .dynamic) switch (tt.kind) {
        .list, .tuple, .string, .bytes, .bytearray => {
            try self.noteDynDunder("__index__");
            return self.store.mkDynamic();
        },
        else => {},
    };
    if (tt.kind == .list) return settledElem(self, tt.elem.?);
    // `p[i]` of a typed pointer (`zython.lowlevel`).
    if (tt.kind == .instance and tt.elem != null and (std.mem.eql(u8, tt.class_name, "__ZyPtr") or std.mem.eql(u8, tt.class_name, "__ZyVec"))) {
        _ = try walkExpr(self, idx.index, scope);
        // Read as a Python value: any machine integer is an `int`; a
        // float32 stays one (its arithmetic is in float32, as C's).
        const e = tt.elem.?;
        if (e.kind == .int) return self.store.mkInt(64, true);
        if (e.kind == .float) return if (e.float.bits == 32) e else self.store.mkFloat(64);
        return e;
    }
    if (tt.kind == .string) return self.store.mkString();
    // `best["sol"]` of a dict used as a record: what is stored under that key
    // (`record_dicts`), whatever else the dict holds.
    if (tt.kind == .dict and idx.target.kind == .identifier and idx.index.kind == .string_literal and
        try @import("../record_dicts.zig").isRecord(self, idx.target.data.identifier.name))
    {
        const t = try @import("../record_dicts.zig").keyType(self, idx.target.data.identifier.name, idx.index.data.string_literal.value);
        if (t.kind != .unknown) return t;
        if (self.unknown_dynamic) return tt.elem orelse try self.store.mkDynamic();
        return t;
    }
    if (tt.kind == .dict) {
        if (instances.takesAny(it) or (tt.key != null and instances.takesAny(tt.key.?))) {
            try self.noteDynDunder("__hash__");
            try self.noteDynDunder("__eq__");
        }
        // `d = {}` que solo se lee (`d["k"]`): la clave es del tipo
        // del índice, y el valor, sin nada que lo diga, dinámico.
        if ((tt.key == null or tt.key.?.kind == .unknown) and it.kind != .unknown) {
            const tr = @import("type_rules.zig");
            if (tt.key) |k| _ = tr.bindHoles(k, it);
            // (Only once the types are settled: a read before the first
            // store in the code, `if k in d: return d[k]` of a cache, leaves
            // it to the store.)
            if (self.unknown_dynamic) if (tt.elem) |e| if (e.kind == .unknown) {
                _ = tr.bindHoles(e, try self.store.mkDynamic());
            };
            return tt.elem orelse try self.store.mkUnknown();
        }
        // A key of another type than the dict's (`self.adj[u]` of a
        // defaultdict whose objects key by ints and by texts, which the read
        // inserts; of a plain dict, Python's KeyError when it runs): its keys
        // widen to both.
        // (A key of no fixed type is looked up as the dict's keys are.)
        if (tt.key) |k| if (k.kind != .unknown and it.kind != .unknown and it.kind != .slice and it.kind != .dynamic and !k.eql(it) and
            !(k.isNumeric() and it.isNumeric()) and !(k.kind == .dynamic))
        {
            try @import("empty_literals.zig").widenDictKey(self, tt, it);
        };
        return tt.elem orelse try self.store.mkUnknown();
    }
    if (tt.kind == .unknown) return self.store.mkUnknown();
    if (tt.kind == .dynamic) {
        if (it.kind != .slice) try @import("expr_calls.zig").dynDunder(self, "__getitem__", 1, node.line, node.col);
        return self.store.mkDynamic();
    }
    if (tt.kind == .tuple) {
        // An empty one has no item (its IndexError when it runs): once the
        // types are settled, of any type, as an item of a list of none.
        if (tt.tuple_elems.len == 0) return settledElem(self, try self.store.mkUnknown());
        if (constIntOf(idx.index)) |v| {
            const n: i128 = @intCast(tt.tuple_elems.len);
            const real = if (v < 0) v + n else v;
            if (real >= 0 and real < n) return tt.tuple_elems[@intCast(real)];
        }
        // Un índice que se sabe al ejecutar: el tipo común, o dinámico si los
        // elementos son de tipos distintos.
        for (tt.tuple_elems[1..]) |e| if (!e.eql(tt.tuple_elems[0])) return self.store.mkDynamic();
        return tt.tuple_elems[0];
    }
    if (tt.kind == .bytes or tt.kind == .bytearray or tt.kind == .range) {
        return self.store.mkInt(64, true);
    }
    if (arrmod.ndOf(tt)) |nd| {
        if (try arrmod.indexType(self.store, tt, it)) |t| return t;
        // More indices than the array has axes (`v[0, i]` of a vector): the
        // library's IndexError when it runs (before the types settle, of no
        // type yet: the array may widen).
        if (nd.ndim != arrmod.DYN and it.kind == .tuple) {
            var n_ix: usize = 0;
            var plain = true;
            for (it.tuple_elems) |e| switch (e.kind) {
                .none => {},
                .int, .bool, .slice, .dynamic, .list => n_ix += 1,
                else => if (arrmod.ndOf(e) != null) {
                    n_ix += 1;
                } else {
                    plain = false;
                },
            };
            if (plain and n_ix > nd.ndim) {
                if (!self.unknown_dynamic) return self.store.mkUnknown();
                return runtimeIndexError(self, node, scope, try std.fmt.allocPrint(self.arena, "too many indices for array: array is {d}-dimensional, but {d} were indexed", .{ nd.ndim, n_ix }));
            }
        }
        if (!self.unknown_dynamic) return self.store.mkUnknown();
        const ts = @import("../../types.zig").typeSuffix;
        const m = try std.fmt.allocPrint(self.arena, "unsupported index for an array ({s} indexed by {s})", .{ ts(self.arena, tt) catch "?", ts(self.arena, it) catch "?" });
        return self.fail(m, node.line, node.col, MonoError.InvalidOperation);
    }
    // Instance __getitem__ overload: specialize it (self + index) so
    // codegen emits Class___getitem__, and report its return type.
    if (tt.kind == .instance) {
        if (classes.classMethod(self, tt.class_name, "__getitem__")) |m| {
            node.target = try classes.specializeOnReceiver(self, tt.class_name, m, tt, &[_]*Type{it}, node.line, node.col);
            if (self.isClassAttrMutated(tt.class_name, "__getitem__")) return self.store.mkDynamic();
            return try @import("expr_calls.zig").methodCallRet(self, tt, "__getitem__", node.target.?) orelse self.store.mkUnknown();
        }
        if (self.classes.contains(tt.class_name) and self.isClassAttrMutated(tt.class_name, "__getitem__")) {
            return self.store.mkDynamic();
        }
    }
    // A field not resolved yet (`self.d = None`, filled by a method walked
    // later): unknown for now; a later pass sees its type.
    if ((tt.kind == .void or tt.kind == .none) and idx.target.kind == .member) return self.store.mkUnknown();
    return runtimeTypeError(self, node, scope, try std.fmt.allocPrint(self.arena, "'{s}' object is not subscriptable", .{@import("expr_operators.zig").pyTypeName(tt)}));
}

/// An operation Python rejects when it runs (`None[0]`): the node becomes
/// the TypeError it raises there (the code may never run, or a `try` may
/// expect it).
pub fn runtimeTypeError(self: *Monomorphizer, node: *Node, scope: *Scope, msg: []const u8) MonoError!*Type {
    return runtimeError(self, node, scope, "__zy_sys___zy_type_error", msg);
}
/// The same with Python's ValueError (a value the operation refuses).
pub fn runtimeValueError(self: *Monomorphizer, node: *Node, scope: *Scope, msg: []const u8) MonoError!*Type {
    return runtimeError(self, node, scope, "__zy_sys___zy_value_error", msg);
}
/// The same with Python's IndexError (an index the value does not have).
pub fn runtimeIndexError(self: *Monomorphizer, node: *Node, scope: *Scope, msg: []const u8) MonoError!*Type {
    return runtimeError(self, node, scope, "__zy_sys___zy_index_error", msg);
}

/// `for x in v`, `[... for x in v]`, `a, b = v`, `list(v)` with `v` of a type
/// that does not iterate (`notIterableTypeName`): `v` is computed, then
/// Python's TypeError (`msg`, where `{s}` is the type's name). Gives the type of the
/// node, now that call; null when `v` iterates (or the types have not
/// settled yet).
pub fn notIterableError(self: *Monomorphizer, v: *Node, vt: *Type, scope: *Scope, comptime msg: []const u8) MonoError!?*Type {
    const tn = @import("expr_calls.zig").notIterableTypeName(self, vt) orelse return null;
    // (Only once the types settled: until then the value may widen.)
    if (!self.unknown_dynamic) return null;
    const orig = try self.arena.create(Node);
    orig.* = v.*;
    const callee = try self.arena.create(Node);
    callee.* = .{ .kind = .identifier, .line = v.line, .col = v.col, .file = v.file, .data = .{ .identifier = .{ .name = "__zy_sys___zy_type_error_after" } } };
    const lit = try self.arena.create(Node);
    lit.* = .{ .kind = .string_literal, .line = v.line, .col = v.col, .file = v.file, .data = .{ .string_literal = .{ .value = if (comptime std.mem.indexOf(u8, msg, "{s}") != null) try std.fmt.allocPrint(self.arena, msg, .{tn}) else msg } } };
    const args = try self.arena.alloc(*Node, 2);
    args[0] = orig;
    args[1] = lit;
    v.kind = .call;
    v.data = .{ .call = .{ .callee = callee, .args = args } };
    return try walkExpr(self, v, scope);
}

/// A `time.struct_time` used as a sequence (sliced, iterated, unpacked,
/// given to `tuple()`...): the tuple of its fields
/// (`__zy_time___zy_st_tuple`), a dynamic value. Null for another type.
pub fn structTimeTuple(self: *Monomorphizer, slot: **Node, t: *Type, scope: *Scope) MonoError!?*Type {
    if (t.kind != .instance or t.is_class_ref or !std.mem.eql(u8, t.class_name, "__ZyStructTime")) return null;
    const v = slot.*;
    const callee = try self.arena.create(Node);
    callee.* = .{ .kind = .identifier, .line = v.line, .col = v.col, .file = v.file, .data = .{ .identifier = .{ .name = "__zy_time___zy_st_tuple" } } };
    const args = try self.arena.alloc(*Node, 1);
    args[0] = v;
    const call = try self.arena.create(Node);
    call.* = .{ .kind = .call, .line = v.line, .col = v.col, .file = v.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
    slot.* = call;
    return try walkExpr(self, call, scope);
}

/// `x.m(...)` that the type of `x` has not: Python's AttributeError when it
/// runs.
pub fn runtimeAttrError(self: *Monomorphizer, node: *Node, scope: *Scope, msg: []const u8) MonoError!*Type {
    return runtimeError(self, node, scope, "__zy_sys___zy_attr_error", msg);
}

fn runtimeError(self: *Monomorphizer, node: *Node, scope: *Scope, raiser: []const u8, msg: []const u8) MonoError!*Type {
    // Types widen from one pass to the next: only once they settled is the
    // operation known to fail (until then its value is of any type).
    if (!self.unknown_dynamic) return self.store.mkDynamic();
    const callee = try self.arena.create(Node);
    callee.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = raiser } } };
    const lit = try self.arena.create(Node);
    lit.* = .{ .kind = .string_literal, .line = node.line, .col = node.col, .file = node.file, .data = .{ .string_literal = .{ .value = msg } } };
    const args = try self.arena.alloc(*Node, 1);
    args[0] = lit;
    node.kind = .call;
    node.data = .{ .call = .{ .callee = callee, .args = args } };
    return walkExpr(self, node, scope);
}


/// `.slice` in `walkExprInner`.
pub fn walkSliceExpr(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!*Type {
    var tt = try walkExpr(self, node.data.slice.target, scope);
    if (try structTimeTuple(self, &node.data.slice.target, tt, scope)) |t| tt = t;
    // `x[a:b]` con `x` opcional: su contenido (o el TypeError).
    if (optPayload(tt) != null) tt = try unwrapOptNode(self, &node.data.slice.target, tt, "'NoneType' object is not subscriptable", false);
    const s = node.data.slice;
    // `obj[a:b:c]` on an object with `__getitem__`: the call
    // `obj.__getitem__(slice(a, b, c))`, as in Python.
    if (tt.kind == .instance and !tt.is_class_ref and classes.classMethod(self, tt.class_name, "__getitem__") != null) {
        const mk = struct {
            fn none(m: *Monomorphizer, at: *Node) !*Node {
                const x = try m.arena.create(Node);
                x.* = .{ .kind = .none_literal, .line = at.line, .col = at.col, .file = at.file, .data = .{ .none_literal = {} } };
                return x;
            }
        };
        const sargs = try self.arena.alloc(*Node, 3);
        sargs[0] = s.lower orelse try mk.none(self, node);
        sargs[1] = s.upper orelse try mk.none(self, node);
        sargs[2] = s.step orelse try mk.none(self, node);
        const scallee = try self.arena.create(Node);
        scallee.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "slice" } } };
        const sl = try self.arena.create(Node);
        sl.* = .{ .kind = .call, .line = node.line, .col = node.col, .file = node.file, .data = .{ .call = .{ .callee = scallee, .args = sargs } } };
        const mem = try self.arena.create(Node);
        mem.* = .{ .kind = .member, .line = node.line, .col = node.col, .file = node.file, .data = .{ .member = .{ .target = s.target, .name = "__getitem__" } } };
        const margs = try self.arena.alloc(*Node, 1);
        margs[0] = sl;
        node.kind = .call;
        node.data = .{ .call = .{ .callee = mem, .args = margs } };
        const rt = try walkExpr(self, node, scope);
        node.type_id = self.tid(rt);
        return rt;
    }
    if (s.lower) |l| if ((try walkExpr(self, l, scope)).kind == .dynamic) try self.noteDynDunder("__index__");
    if (s.upper) |u| if ((try walkExpr(self, u, scope)).kind == .dynamic) try self.noteDynDunder("__index__");
    if (s.step) |st| if ((try walkExpr(self, st, scope)).kind == .dynamic) try self.noteDynDunder("__index__");
    // `x[a:b]` with `x` of no fixed type: an object of the program among
    // what it may be takes it as `x.__getitem__(slice(a, b))` (the runtime's
    // `__zy_any_slice`): each class's `__getitem__` for a value of any type.
    if (tt.kind == .dynamic) try @import("expr_calls.zig").dynDunder(self, "__getitem__", 1, node.line, node.col);
    // A value no slice takes (`n[1:3]` with `n` an int or a dict): Python's
    // TypeError when it runs.
    switch (tt.kind) {
        .int, .float, .bool, .none, .dict, .set, .func, .closure, .closure_union => {
            const pn = @import("expr_operators.zig").pyTypeName(tt);
            const msg = if (tt.kind == .dict)
                "unhashable type: 'slice'"
            else
                try std.fmt.allocPrint(self.arena, "'{s}' object is not subscriptable", .{pn});
            return runtimeTypeError(self, node, scope, msg);
        },
        else => {},
    }
    // Una tupla fija con límites constantes: otra tupla fija.
    if (tt.kind == .tuple) {
        if (try @import("../../tupleslice.zig").indices(self.arena, tt.tuple_elems.len, s)) |ix| {
            const tys = try self.arena.alloc(*Type, ix.len);
            for (ix, 0..) |k, i| tys[i] = tt.tuple_elems[k];
            return self.store.mkTuple(tys);
        }
    }
    return tt;
}


/// `.dict` in `walkExprInner`.
pub fn walkDictExpr(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!*Type {
    const entries = node.data.dict.entries;
    if (entries.len == 0) {
        // Empty dict literal: reuse the key/value types the type
        // checker already inferred from later usage, if any.
        if (priorType(self, node)) |pt| {
            // (Not one of values of any type: the type checker does not know
            // every type mono does, the arrays of `math`; the stores widen
            // it again when it holds several.)
            if (pt.kind == .dict and pt.key != null and pt.elem != null and
                pt.key.?.kind != .unknown and pt.elem.?.kind != .unknown and
                pt.key.?.kind != .dynamic and pt.elem.?.kind != .dynamic)
                return pt;
        }
        return self.store.mkDict(try self.store.mkUnknown(), try self.store.mkUnknown());
    }
    var kt: ?*Type = null;
    var vt: ?*Type = null;
    for (entries) |e| {
        var ek: *Type = undefined;
        var ev: *Type = undefined;
        if (e.key.kind == .star_expr and e.key.data.star_expr.double) {
            // `**mapping` spreads a dict: its key/value types join in.
            const dt = try walkExpr(self, e.key.data.star_expr.value, scope);
            // (A value of no fixed type: keys and values of any type; an
            // object of the program is spread through its `keys()` and
            // `__getitem__`, run when it runs.)
            if (dt.kind == .dynamic) {
                const dd = @import("expr_calls.zig").dynDunder;
                try dd(self, "keys", 0, node.line, node.col);
                try dd(self, "__getitem__", 1, node.line, node.col);
                // (The runtime calls `keys` by name: the table has it.)
                try self.bound_names.put(self.arena, "keys", {});
            }
            ek = if (dt.kind == .dict and dt.key != null) dt.key.? else if (dt.kind == .dynamic) dt else try self.store.mkUnknown();
            ev = if (dt.kind == .dict and dt.elem != null) dt.elem.? else if (dt.kind == .dynamic) dt else try self.store.mkUnknown();
        } else {
            ek = try walkExpr(self, e.key, scope);
            ev = try walkExpr(self, e.value, scope);
        }
        kt = if (kt) |prev| try instances.unifyElemClasses(self, prev, ek) else ek;
        vt = if (vt) |prev| try instances.unifyElemClasses(self, prev, ev) else ev;
    }
    // Classes as keys (`{E: 1}`): dynamic values.
    if (kt.?.is_class_ref) kt = try self.store.mkDynamic();
    // Classes as values (`{E: InvalidOperation}`): class objects.
    if (vt.?.is_class_ref) vt = try self.store.mkDynamic();
    if (vt.?.kind == .dynamic) {
        const fv_mod = @import("function_values.zig");
        for (entries) |e| {
            const et: ?*Type = if (e.value.type_id != 0) self.store.types.items[e.value.type_id - 1] else null;
            if ((et != null and et.?.kind == .func) or fv_mod.holdsFunction(self, e.value)) try fv_mod.markFnBoxedNode(self, e.value);
            try dynifyNode(self, e.value);
        }
    }
    if (instances.takesAny(kt.?)) {
        try self.noteDynDunder("__hash__");
        try self.noteDynDunder("__eq__");
    }
    if (kt.?.kind == .dynamic) {
        const fv_mod = @import("function_values.zig");
        for (entries) |e| {
            const et: ?*Type = if (e.key.type_id != 0) self.store.types.items[e.key.type_id - 1] else null;
            if ((et != null and et.?.kind == .func) or fv_mod.holdsFunction(self, e.key)) try fv_mod.markFnBoxedNode(self, e.key);
            try dynifyNode(self, e.key);
        }
    }
    return self.store.mkDict(kt.?, vt.?);
}


/// `.set` in `walkExprInner`.
pub fn walkSetExpr(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!*Type {
    const elems = node.data.set.elements;
    if (elems.len == 0) {
        if (priorType(self, node)) |pt| {
            if (pt.kind == .set and pt.elem != null and pt.elem.?.kind != .unknown and pt.elem.?.kind != .dynamic) return pt;
        }
        return self.store.mkSet(try self.store.mkUnknown());
    }
    var et = try walkExpr(self, elems[0], scope);
    for (elems[1..]) |e| {
        const x = try walkExpr(self, e, scope);
        et = try instances.unifyElemClasses(self, et, x);
    }
    if (et.is_class_ref) et = try self.store.mkDynamic();
    if (instances.takesAny(et)) {
        try self.noteDynDunder("__hash__");
        try self.noteDynDunder("__eq__");
    }
    if (et.kind == .dynamic) {
        const fv_mod = @import("function_values.zig");
        for (elems) |e| {
            const xt: ?*Type = if (e.type_id != 0) self.store.types.items[e.type_id - 1] else null;
            if ((xt != null and xt.?.kind == .func) or fv_mod.holdsFunction(self, e)) try fv_mod.markFnBoxedNode(self, e);
        }
    }
    return self.store.mkSet(et);
}


/// `.list_comp, .set_comp` in `walkExprInner`.
pub fn walkListCompExpr(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!*Type {
    const comp = if (node.kind == .list_comp) node.data.list_comp else node.data.set_comp;
    var inner = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = scope, .comp = true };
    for (comp.clauses) |*cl| {
        var it0 = try walkExpr(self, cl.iter, &inner);
        if (try notIterableError(self, cl.iter, it0, &inner, "'{s}' object is not iterable")) |t| it0 = t;
        const it = try iterOver(self, &cl.iter, it0, &inner);
        const elem = iterElemMono(self, it);
        try inner.vars.put(cl.var_name, .{ .ty = elem });
        if (cl.cond) |cnd| try specializeTruthy(self, try walkExpr(self, cnd, &inner), cnd.line, cnd.col);
    }
    const et = try walkExpr(self, comp.element, &inner);
    return if (node.kind == .list_comp) self.store.mkList(et) else self.store.mkSet(et);
}


/// `.dict_comp` in `walkExprInner`.
pub fn walkDictCompExpr(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!*Type {
    const comp = node.data.dict_comp;
    var inner = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = scope, .comp = true };
    for (comp.clauses) |*cl| {
        var it0 = try walkExpr(self, cl.iter, &inner);
        if (try notIterableError(self, cl.iter, it0, &inner, "'{s}' object is not iterable")) |t| it0 = t;
        const it = try iterOver(self, &cl.iter, it0, &inner);
        const elem = iterElemMono(self, it);
        try inner.vars.put(cl.var_name, .{ .ty = elem });
        if (cl.cond) |cnd| try specializeTruthy(self, try walkExpr(self, cnd, &inner), cnd.line, cnd.col);
    }
    const kt = try walkExpr(self, comp.key, &inner);
    const vt = try walkExpr(self, comp.value, &inner);
    return self.store.mkDict(kt, vt);
}


/// `x for x in obj` over an object whose `__iter__` is a generator (or
/// returns a list, `iter(...)`): the iterable is `obj.__iter__()`.
pub fn iterOver(self: *Monomorphizer, slot: **Node, it_in: *Type, scope: *Scope) MonoError!*Type {
    var it = it_in;
    // `for c in a.choices` inside a comprehension, with `choices` optional:
    // as in a `for` statement, None is the TypeError.
    if (optPayload(it)) |_| it = try unwrapOptNode(self, slot, it, "'NoneType' object is not iterable", false);
    if (it.kind != .instance or it.is_class_ref) return it;
    // An object with `__getitem__` and no `__iter__`: Python goes through
    // it by index until IndexError (`iter(obj)`, the sequence iterator).
    if (classes.classMethod(self, it.class_name, "__iter__") == null and self.classes.contains(it.class_name) and
        classes.classMethod(self, it.class_name, "__getitem__") != null and self.classes.contains("_ZySeqIter"))
    {
        const old = slot.*;
        const callee = try self.arena.create(Node);
        callee.* = .{ .kind = .identifier, .line = old.line, .col = old.col, .file = old.file, .data = .{ .identifier = .{ .name = "_ZySeqIter" } } };
        const args = try self.arena.alloc(*Node, 1);
        args[0] = old;
        const call = try self.arena.create(Node);
        call.* = .{ .kind = .call, .line = old.line, .col = old.col, .file = old.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
        slot.* = call;
        return iterOver(self, slot, try walkExpr(self, call, scope), scope);
    }
    const m = classes.classMethod(self, it.class_name, "__iter__") orelse return it;
    try classes.specializeMethod(self, it.class_name, m, it, &.{}, slot.*.line, slot.*.col);
    const rt = methodRetFor(self, it.class_name, "__iter__", &.{}) orelse return it;
    if (rt.kind == .instance or rt.kind == .unknown) return it;
    const old = slot.*;
    const mem = try self.arena.create(Node);
    mem.* = .{ .kind = .member, .line = old.line, .col = old.col, .file = old.file, .data = .{ .member = .{ .target = old, .name = "__iter__" } } };
    const call = try self.arena.create(Node);
    call.* = .{ .kind = .call, .line = old.line, .col = old.col, .file = old.file, .data = .{ .call = .{ .callee = mem, .args = &.{} } } };
    slot.* = call;
    const t = try walkExpr(self, call, scope);
    call.type_id = self.tid(t);
    return t;
}


/// Resolve a closure call: bind the lambda parameters to the call's argument
/// types, infer the body type (with access to the enclosing scope for
/// captured variables), and record the concrete param/return types on the
/// closure type so codegen can emit a correctly typed `call` method.
/// Element type produced by iterating a value of type `t`. Falls back to
/// unknown for non-iterables.
/// An item of a container whose item type nothing ever bound, once the types
/// are settled (the last pass): a value of any type.
fn settledElem(self: *Monomorphizer, e: *Type) *Type {
    if (e.kind == .unknown and self.unknown_dynamic) return self.store.mkDynamic() catch e;
    return e;
}

pub fn iterElemMono(self: *Monomorphizer, t: *Type) *Type {
    if ((t.kind == .list or t.kind == .set or t.kind == .generator) and t.elem != null) return settledElem(self, t.elem.?);
    // Un `range` produce enteros, tenga o no anotado su elemento.
    if (t.kind == .range) return t.elem orelse (self.store.mkInt(64, true) catch t);
    // A view of a dict: its keys, its values or its (key, value) pairs.
    if (t.kind == .dictview) return t.ret.?;
    if (t.kind == .string) return self.store.mkString() catch t;
    if (t.kind == .dict) return t.key orelse (self.store.mkUnknown() catch t);
    if (t.kind == .bytes or t.kind == .bytearray) return self.store.mkInt(64, true) catch t;
    // A tuple: the type of all its items (`tupleItemType`).
    if (t.kind == .tuple and t.tuple_elems.len > 0) return @import("stmt_control.zig").tupleItemType(self, t) catch t;
    // An empty one has no items: once the types are settled, of any type
    // (what goes over it compiles and never runs), as a list's of none.
    if (t.kind == .tuple) return settledElem(self, self.store.mkUnknown() catch t);
    if (t.kind == .dynamic) return t;
    // A file: its lines (text, or bytes in binary mode).
    if (t.kind == .instance and std.mem.eql(u8, t.class_name, "__ZyFile")) return self.store.mkString() catch t;
    if (t.kind == .instance and std.mem.eql(u8, t.class_name, "__ZyFileB")) return self.store.mkBytes() catch t;
    // Un objeto con `__iter__`/`__next__`: lo que da `__next__`.
    if (t.kind == .instance and !t.is_class_ref) {
        if (iterObjElem(self, t) catch null) |et| return et;
    }
    // Un ndarray: sus elementos o sus filas.
    if (arrmod.iterType(self.store, t) catch null) |et| return et;
    return self.store.mkUnknown() catch t;
}


/// El elemento de un objeto iterador: especializa su `__iter__` y el
/// `__next__` de lo que este devuelve.
pub fn iterObjElem(self: *Monomorphizer, t: *Type) MonoError!?*Type {
    const m_iter = classes.classMethod(self, t.class_name, "__iter__") orelse return null;
    try classes.specializeMethod(self, t.class_name, m_iter, t, &.{}, 0, 0);
    var it_ty: *Type = t;
    if (methodRet(self, t.class_name, "__iter__")) |r| {
        if (r.kind == .instance) it_ty = r;
    }
    const m_next = classes.classMethod(self, it_ty.class_name, "__next__") orelse return null;
    try classes.specializeMethod(self, it_ty.class_name, m_next, it_ty, &.{}, 0, 0);
    var r = methodRet(self, it_ty.class_name, "__next__") orelse return null;
    // `return None` explícito termina la iteración; si no, un None que salga
    // de `__next__` es un elemento (`shlex.__next__` devuelve un `?str`).
    if (r.kind == .optional and r.elem != null and static_none.returnsNoneLiteral(m_next.data.function_def.body)) r = r.elem.?;
    return r;
}
