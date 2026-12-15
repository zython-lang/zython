//! Types of operators: binary and unary operators (with the numeric and
//! comparison dunders, reflected ones), `x if c else y`.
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
const classVarType = @import("expr_names_members.zig").classVarType;
const optPayload = @import("expr_names_members.zig").optPayload;
const unwrapOptNode = @import("expr_names_members.zig").unwrapOptNode;
const optArgMsg = @import("expr_names_members.zig").optArgMsg;
const classVarMap = @import("expr_names_members.zig").classVarMap;
const exposeToC = @import("expr_calls.zig").exposeToC;
const dynObjMethod = @import("expr_calls.zig").dynObjMethod;
const iterOver = @import("expr_containers.zig").iterOver;
const methodRetFor = @import("expr_calls.zig").methodRetFor;
const methodRet = @import("expr_calls.zig").methodRet;
const methodRetNamed = @import("expr_calls.zig").methodRetNamed;
const methodCallRet = @import("expr_calls.zig").methodCallRet;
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

/// Does Python run a method of a typed operand of `lt OP rt` first, whatever
/// the other operand is? `x in obj` runs `obj.__contains__`; `obj OP x` runs
/// `obj`'s dunder for `OP`.
fn typedOperandDunder(self: *Monomorphizer, op: ast.BinOp, lt: *Type, rt: *Type) bool {
    if (op == .in or op == .not_in)
        return rt.kind == .instance and !rt.is_class_ref and classes.classMethod(self, rt.class_name, "__contains__") != null;
    if (lt.kind != .instance or lt.is_class_ref) return false;
    if (numericDunder(op)) |d| return classes.classMethod(self, lt.class_name, d) != null;
    if (comparisonDunder(op)) |d| return classes.classMethod(self, lt.class_name, d) != null or
        (op == .neq and classes.classMethod(self, lt.class_name, "__eq__") != null);
    return false;
}

/// `.binary_op` in `walkExprInner`.
pub fn walkBinaryOpExpr(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!*Type {
    const t = try binaryOpType(self, node, scope);
    // `a or b` that comes out as a dynamic value: a container either gives
    // is one of items of any type where it is held (as `walkIfExpr`). (An
    // operator of a class is rewritten into its method's call.)
    if (node.kind != .binary_op) return t;
    const b = node.data.binary_op;
    // (Not in a condition: there only its truth is taken, never the value.)
    // (Either operand is the value: each goes where it does, `intoSlot`.)
    if ((b.op == .logic_or or b.op == .logic_and) and !self.truth_only.contains(node)) {
        try instances.intoSlot(self, b.left, t);
        try instances.intoSlot(self, b.right, t);
    }
    return t;
}
fn binaryOpType(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!*Type {
    const b = node.data.binary_op;
    // What this walk decides, not what an earlier walk of the same body left:
    // an operand that became dynamic returns before the protocol is decided.
    node.dyn_proto = false;
    var lt = try walkExpr(self, b.left, scope);
    if (static_none.shortCircuit(node, self.cur_body, ParamCtx{ .m = self, .scope = scope }, ParamCtx.ty)) |sv| {
        if (self.truth_only.contains(node) or lt.kind == .bool) {
            node.decided = sv;
            return self.store.mkBool();
        }
        // Short-circuiting on a non-bool value used as an expression (e.g.
        // `None and y`): yields `b.left` itself (`None`), not `False`.
        node.decided = null;
        return lt;
    }
    node.decided = null;
    // `a and b` / `a or b` mira la verdad de `a` (su `__bool__`).
    if (b.op == .logic_and or b.op == .logic_or) try specializeTruthy(self, lt, node.line, node.col);
    // `isinstance(v, C) and <right>` with `v` dynamic: on the right it
    // is a `C` (codegen unwraps the value the same way).
    var nar_owner: ?*Scope = null;
    var nar_saved: VarInfo = undefined;
    const nar = if (b.op == .logic_and) static_none.dynIsinstance(b.left) else null;
    if (nar) |n| if (scope.owner(n.name)) |ow| {
        const vi = ow.vars.get(n.name).?;
        if (vi.ty.kind == .dynamic) if (try dynNarrowType(self, n.cls)) |nt| {
            nar_owner = ow;
            nar_saved = vi;
            var nvi = vi;
            nvi.ty = nt;
            try ow.vars.put(n.name, nvi);
        };
    };
    var rt = try walkExpr(self, b.right, scope);
    // `"%s %s" % nt` with a named tuple (a tuple): its items, as a tuple
    // (`tuple(nt)`), not the object (whose `__repr__` may use `%` on it).
    if (b.op == .mod and lt.kind == .string and rt.kind == .instance and !rt.is_class_ref and namedTupleLine(self, rt.class_name)) {
        const f = try self.arena.create(Node);
        f.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "tuple" } } };
        const args = try self.arena.alloc(*Node, 1);
        args[0] = b.right;
        const call = try self.arena.create(Node);
        call.* = .{ .kind = .call, .line = node.line, .col = node.col, .file = node.file, .data = .{ .call = .{ .callee = f, .args = args } } };
        node.data.binary_op.right = call;
        rt = try walkExpr(self, call, scope);
    }
    if (nar_owner) |ow| try ow.vars.put(nar.?.name, nar_saved);
    // SIMD vectors: lane by lane, a scalar on either side goes to every lane;
    // comparing gives a mask (a vector of bools).
    {
        const lv = lt.kind == .instance and lt.elem != null and std.mem.eql(u8, lt.class_name, "__ZyVec");
        const rv = rt.kind == .instance and rt.elem != null and std.mem.eql(u8, rt.class_name, "__ZyVec");
        if (lv or rv) {
            const v = if (lv) lt else rt;
            switch (b.op) {
                .lt, .gt, .le, .ge, .eq, .neq => {
                    const m = try self.store.mkAioValue("__ZyVec", try self.store.mkBool());
                    m.fixed_len = v.fixed_len;
                    return m;
                },
                else => return v,
            }
        }
    }
    // A dict's keys or items (a set-like view) with `-`, `&`, `|`, `^`: the
    // sets of both sides, as Python's view gives (`rowdict.keys() -
    // fieldnames`, csv's DictWriter).
    if (b.op == .sub or b.op == .bit_and or b.op == .bit_or or b.op == .bit_xor) {
        if ((try isDictView(self, b.left, scope)) or (try isDictView(self, b.right, scope))) {
            node.data.binary_op.left = try setOf(self, b.left);
            node.data.binary_op.right = try setOf(self, b.right);
            return walkExpr(self, node, scope);
        }
    }
    // `k <= s`, `s < k`...: inclusion, as sets, against a set or another
    // such view (against a list Python has no order: its TypeError).
    if (b.op == .lt or b.op == .le or b.op == .gt or b.op == .ge) {
        const lv = try isDictView(self, b.left, scope);
        const rv = try isDictView(self, b.right, scope);
        if (lv or rv) {
            const lt0 = try walkExpr(self, b.left, scope);
            const rt0 = try walkExpr(self, b.right, scope);
            if ((lv or lt0.kind == .set) and (rv or rt0.kind == .set)) {
                node.data.binary_op.left = try setOf(self, b.left);
                node.data.binary_op.right = try setOf(self, b.right);
                return walkExpr(self, node, scope);
            }
        }
    }
    // Two builtin values the operator does not take (`2 ** "x"`, `"a" - 1`,
    // `x @ y` with no object): Python's TypeError when it runs.
    if (unsupportedOperands(b.op, lt, rt)) {
        const cmp = b.op == .lt or b.op == .gt or b.op == .le or b.op == .ge;
        // (`+` of a str, a list or a tuple and another type: CPython's own
        // words for a sequence's concatenation.)
        const concat = b.op == .add and (lt.kind == .string or lt.kind == .list or lt.kind == .tuple);
        const msg = if (cmp)
            try std.fmt.allocPrint(self.arena, "'{s}' not supported between instances of '{s}' and '{s}'", .{ binOpSymbol(b.op), pyTypeName(lt), pyTypeName(rt) })
        else if (concat)
            try std.fmt.allocPrint(self.arena, "can only concatenate {s} (not \"{s}\") to {s}", .{ pyTypeName(lt), pyTypeName(rt), pyTypeName(lt) })
        else
            try std.fmt.allocPrint(self.arena, "unsupported operand type(s) for {s}: '{s}' and '{s}'", .{ binOpSymbol(b.op), pyTypeName(lt), pyTypeName(rt) });
        return @import("expr_containers.zig").runtimeTypeError(self, node, scope, msg);
    }
    // Typed pointers (`zython.lowlevel`): `p + k`, `p - k` move; `p - q` is a
    // distance; comparing gives a bool.
    if (lt.kind == .instance and lt.elem != null and std.mem.eql(u8, lt.class_name, "__ZyPtr")) {
        switch (b.op) {
            .add => return lt,
            .sub => return if (rt.kind == .instance) self.store.mkInt(64, true) else lt,
            .eq, .neq, .is, .is_not => return self.store.mkBool(),
            else => {},
        }
    }
    // Un opcional usado como valor (`m.group(1) + "x"`, `n < 3`): su
    // contenido, o el TypeError de Python si es None.
    switch (b.op) {
        .add, .sub, .mul, .div, .floordiv, .mod, .pow, .bit_and, .bit_or, .bit_xor, .bit_lshift, .bit_rshift, .matmul, .lt, .gt, .le, .ge => {
            const lo = optPayload(lt) != null;
            // (`"%s" % x`: None is one more value to format.)
            const fmt_none = b.op == .mod and (lt.kind == .string or lt.kind == .bytes);
            const ro = optPayload(rt) != null and !fmt_none;
            if (lo or ro) {
                const sym = binOpSymbol(b.op);
                const ln = if (lo) "NoneType" else pyTypeName(lt);
                const rn = if (ro) "NoneType" else pyTypeName(rt);
                const msg = switch (b.op) {
                    .lt, .gt, .le, .ge => try std.fmt.allocPrint(self.arena, "'{s}' not supported between instances of '{s}' and '{s}'", .{ sym, ln, rn }),
                    else => try std.fmt.allocPrint(self.arena, "unsupported operand type(s) for {s}: '{s}' and '{s}'", .{ sym, ln, rn }),
                };
                if (lo) lt = try unwrapOptNode(self, &node.data.binary_op.left, lt, msg, false);
                if (ro) rt = try unwrapOptNode(self, &node.data.binary_op.right, rt, msg, false);
            }
        },
        .in, .not_in => if (optPayload(rt) != null) {
            rt = try unwrapOptNode(self, &node.data.binary_op.right, rt, "argument of type 'NoneType' is not iterable", false);
        },
        else => {},
    }
    // bool is a subtype of int for arithmetic/bitwise operators.
    switch (b.op) {
        .add, .sub, .mul, .div, .floordiv, .mod, .pow, .bit_and, .bit_or, .bit_xor, .bit_lshift, .bit_rshift => {
            if (lt.kind == .bool) lt = try self.store.mkInt(64, true);
            if (rt.kind == .bool) rt = try self.store.mkInt(64, true);
            // `c1 + c2`, `-`, `&`, `|` entre `Counter` / `d1 | d2` dict merge (PEP 584).
            if (lt.kind == .dict and rt.kind == .dict and (b.op == .add or b.op == .sub or b.op == .bit_and or b.op == .bit_or)) {
                if (b.op == .bit_or or b.op == .add) {
                    const uk = if (lt.key != null and rt.key != null) try instances.unifyElem(self, lt.key.?, rt.key.?) else (lt.key orelse rt.key orelse try self.store.mkUnknown());
                    const uv = if (lt.elem != null and rt.elem != null) try instances.unifyElem(self, lt.elem.?, rt.elem.?) else (lt.elem orelse rt.elem orelse try self.store.mkUnknown());
                    if ((lt.key == null or uk.eql(lt.key.?)) and (lt.elem == null or uv.eql(lt.elem.?))) return lt;
                    return self.store.mkDict(uk, uv);
                }
                return lt;
            }
        },
        else => {},
    }
    // A dynamic (ZyAny) operand makes value-producing operators dynamic
    // and comparisons/membership/identity bool; the concrete operation
    // is resolved at runtime by ZyAny's operator helpers. Unless Python
    // calls a method of the typed operand first, whatever the other one
    // is: `x in obj` is `obj.__contains__(x)`, `obj OP x` is `obj`'s dunder.
    if ((lt.kind == .dynamic or rt.kind == .dynamic) and !typedOperandDunder(self, b.op, lt, rt)) {
        // A dynamic operand may be an object of the program: its operator
        // (or the reflected one, on the right) for an operand of any type,
        // which the class's bridge calls (codegen/classes.zig
        // `emitBinopBridge`), as Python would.
        const fwd: ?[]const u8 = numericDunder(b.op) orelse comparisonDunder(b.op);
        const rev: ?[]const u8 = reflectedDunder(b.op) orelse comparisonDunder(reflectedComparison(b.op));
        const dyn_calls = @import("expr_calls.zig");
        // (The operation is decided when it runs, on both operands as values
        // of any type: `xs += ["a"]` with `xs` dynamic.)
        switch (b.op) {
            .is, .is_not, .in, .not_in, .logic_and, .logic_or => {},
            else => {
                const any_t = try self.store.mkDynamic();
                try instances.intoSlot(self, b.left, any_t);
                try instances.intoSlot(self, b.right, any_t);
            },
        }
        if (lt.kind == .dynamic) if (fwd) |d| try dyn_calls.dynDunder(self, d, 1, node.line, node.col);
        if (rt.kind == .dynamic) if (rev) |d| try dyn_calls.dynDunder(self, d, 1, node.line, node.col);
        switch (b.op) {
            // A comparison: Python's whole protocol when it runs, of any
            // value when something in the program compares to other than a
            // bool (an array's comparison is an array of truth values).
            .eq, .neq, .lt, .gt, .le, .ge => {
                if (try dynCmpGivesValue(self, b.op, node.line, node.col)) {
                    node.dyn_proto = true;
                    return self.store.mkDynamic();
                }
                return self.store.mkBool();
            },
            .is, .is_not, .in, .not_in => return self.store.mkBool(),
            // `and`/`or` yield an operand, so a dynamic one keeps the
            // result dynamic.
            .logic_and, .logic_or => return self.store.mkDynamic(),
            // `"%c " % x`: a text's format, whatever `x` is (as codegen
            // emits it).
            .mod => return if (lt.kind == .string) self.store.mkString() else self.store.mkDynamic(),
            else => return self.store.mkDynamic(),
        }
    }
    // Numeric/bitwise dunder overloads on instances. When the left
    // operand is an instance defining the operator's dunder (e.g.
    // __add__), specialize it and use its return type. Otherwise try
    // the reflected dunder (e.g. __radd__) on the right instance.
    if (numericDunder(b.op)) |dname| {
        // An operand of any type: it may be an object of any class with
        // the operator (`__add__`, or the reflected one), run when the
        // operation does.
        if (lt.kind == .dynamic or rt.kind == .dynamic) {
            const dd = @import("expr_calls.zig").dynDunder;
            try dd(self, dname, 1, node.line, node.col);
            if (reflectedDunder(b.op)) |rn| try dd(self, rn, 1, node.line, node.col);
        }
        node.dyn_proto = false;
        const rname = reflectedDunder(b.op).?;
        const fwd: ?*Node = if (lt.kind == .instance and !lt.is_class_ref) classes.classMethod(self, lt.class_name, dname) else null;
        const rev: ?*Node = if (rt.kind == .instance and !rt.is_class_ref) classes.classMethod(self, rt.class_name, rname) else null;
        // Python's whole protocol when it runs (`needsProto`): each method
        // for the other operand's type (the operator bridge holds them) and
        // the dynamic operation.
        const fwd_mut = lt.kind == .instance and !lt.is_class_ref and self.classes.contains(lt.class_name) and self.isClassAttrMutated(lt.class_name, dname);
        const rev_mut = rt.kind == .instance and !rt.is_class_ref and self.classes.contains(rt.class_name) and self.isClassAttrMutated(rt.class_name, rname);
        if (fwd_mut or rev_mut or needsProto(self, fwd, null, rev, null, lt, rt, rname)) {
            if (fwd) |m| _ = try classes.specializeOnReceiver(self, lt.class_name, m, lt, &[_]*Type{rt}, node.line, node.col);
            if (rev) |m| _ = try classes.specializeOnReceiver(self, rt.class_name, m, rt, &[_]*Type{lt}, node.line, node.col);
            node.target = null;
            node.dyn_proto = true;
            return self.store.mkDynamic();
        }
        if (fwd) |m| {
            node.target = try classes.specializeOnReceiver(self, lt.class_name, m, lt, &[_]*Type{rt}, node.line, node.col);
            return try methodCallRet(self, lt, dname, node.target.?) orelse self.store.mkUnknown();
        }
        if (rev) |m| {
            node.target = try classes.specializeOnReceiver(self, rt.class_name, m, rt, &[_]*Type{lt}, node.line, node.col);
            return try methodCallRet(self, rt, rname, node.target.?) orelse self.store.mkUnknown();
        }
        // The operator a class attribute holding a function (`__floordiv__,
        // __rfloordiv__ = _operator_fallbacks(...)`): bound to the object
        // and called when it runs (codegen: the dynamic operation, through
        // the class's bridge `__zy_binop_p`).
        const l_attr = lt.kind == .instance and !lt.is_class_ref and self.classes.contains(lt.class_name) and classVarType(self, lt.class_name, dname) != null;
        const r_attr = rt.kind == .instance and !rt.is_class_ref and self.classes.contains(rt.class_name) and classVarType(self, rt.class_name, reflectedDunder(b.op).?) != null;
        if (l_attr or r_attr) return self.store.mkDynamic();
    }
    // Un array de math (stdlib/arrays.zig).
    if (try arrmod.binaryType(self.store, b.op, lt, rt)) |t| return t;
    switch (b.op) {
        // `@` of what neither takes: Python's TypeError when it runs (a
        // branch the program may never take, `sd @ r` with `sd` of a class
        // without it on another path).
        .matmul => {
            if (lt.kind == .unknown or rt.kind == .unknown) return self.store.mkUnknown();
            return @import("expr_containers.zig").runtimeTypeError(self, node, scope, try std.fmt.allocPrint(self.arena, "unsupported operand type(s) for @: '{s}' and '{s}'", .{ pyTypeName(lt), pyTypeName(rt) }));
        },
        .add => {
            if (lt.kind == .string and rt.kind == .string) return self.store.mkString();
            if (lt.kind == .bytes and rt.kind == .bytes) return lt;
            // `bytes + bytearray` da bytes; `bytearray + bytes`, bytearray.
            if ((lt.kind == .bytes or lt.kind == .bytearray) and (rt.kind == .bytes or rt.kind == .bytearray)) return lt;
            if (lt.kind == .tuple and rt.kind == .tuple) {
                const els = try self.store.arena.alloc(*Type, lt.tuple_elems.len + rt.tuple_elems.len);
                @memcpy(els[0..lt.tuple_elems.len], lt.tuple_elems);
                @memcpy(els[lt.tuple_elems.len..], rt.tuple_elems);
                return self.store.mkTuple(els);
            }
            // A tuple of any length and another tuple: a tuple of any length.
            if (try instances.tupleOfAnyLength(self, lt, rt)) |t| return t;
            // A tuple and a list: Python's TypeError when it runs.
            if (lt.kind == .list and rt.kind == .list and lt.var_tuple != rt.var_tuple) return self.store.mkDynamic();
            if (lt.kind == .list and rt.kind == .list) {
                // Items of two types (`rows[:2] + [[1, 1, 1]]` with rows of
                // Fractions): a list of what holds either.
                const res = blk: {
                    if (lt.elem) |le| if (rt.elem) |re| if (lt.fixed_len == null and rt.fixed_len == null and
                        !le.eql(re) and !typeHasHole(le) and !typeHasHole(re))
                        break :blk try self.store.mkList(try instances.unifyElem(self, le, re));
                    break :blk lt;
                };
                // (Each side's items go into the new list.)
                try instances.intoSlot(self, b.left, res);
                try instances.intoSlot(self, b.right, res);
                return res;
            }
            // `args + ("z",)` with `args` a `*args` (a list that prints as a
            // tuple): the literal joins as a list of the same elements.
            if (lt.kind == .list and rt.kind == .tuple and b.right.kind == .tuple and lt.elem != null) {
                var same = true;
                for (rt.tuple_elems) |e| if (!e.eql(lt.elem.?)) {
                    same = false;
                };
                if (same) {
                    const tn = b.right;
                    const els = tn.data.tuple.elements;
                    tn.kind = .list;
                    tn.data = .{ .list = .{ .elements = els } };
                    tn.type_id = self.tid(lt);
                    return lt;
                }
            }
            if (lt.kind == .unknown) return rt;
            if (rt.kind == .unknown) return lt;
            // Python's TypeError when it runs (`1 + ()`), from the dynamic
            // operation.
            if (!lt.isNumeric() or !rt.isNumeric()) return self.store.mkDynamic();
            if (instances.f32Arith(b.op, b.left, b.right, lt, rt)) return self.store.mkFloat(32);
            return instances.widen(self, lt, rt);
        },
        .mul => {
            // `(1, 2) * 3`: the tuple repeated (a literal count).
            if ((lt.kind == .tuple and b.right.kind == .int_literal) or (rt.kind == .tuple and b.left.kind == .int_literal)) {
                const tt = if (lt.kind == .tuple) lt else rt;
                const lit = if (lt.kind == .tuple) b.right else b.left;
                const k: usize = if (lit.data.int_literal.value > 0) @intCast(@min(lit.data.int_literal.value, 4096)) else 0;
                const els = try self.store.arena.alloc(*Type, tt.tuple_elems.len * k);
                for (0..k) |r| @memcpy(els[r * tt.tuple_elems.len .. (r + 1) * tt.tuple_elems.len], tt.tuple_elems);
                return self.store.mkTuple(els);
            }
            // List repetition: `list * n` / `n * list`.
            if (lt.kind == .list and rt.kind == .int) return lt;
            if (lt.kind == .int and rt.kind == .list) return rt;
            // String repetition: `str * n` / `n * str`.
            if (lt.kind == .string and rt.kind == .int) return self.store.mkString();
            if (lt.kind == .int and rt.kind == .string) return self.store.mkString();
            // `bytes * n` / `n * bytes` (and a bytearray: a new one).
            if ((lt.kind == .bytes or lt.kind == .bytearray) and (rt.kind == .int or rt.kind == .bool)) return lt;
            if ((lt.kind == .int or lt.kind == .bool) and (rt.kind == .bytes or rt.kind == .bytearray)) return rt;
            if (lt.kind == .unknown) return rt;
            if (rt.kind == .unknown) return lt;
            // Types that do not combine (often in a branch that an
            // `isinstance` rules out for this specialization): Python's
            // TypeError comes at run time, from the dynamic operation.
            if (!lt.isNumeric() or !rt.isNumeric()) return self.store.mkDynamic();
            if (instances.f32Arith(b.op, b.left, b.right, lt, rt)) return self.store.mkFloat(32);
            return instances.widen(self, lt, rt);
        },
        .sub, .floordiv => {
            // Set difference: `set - set` -> fresh set.
            if (b.op == .sub and lt.kind == .set and rt.kind == .set) return lt;
            if (lt.kind == .unknown) return rt;
            if (rt.kind == .unknown) return lt;
            // Types that do not combine (often in a branch that an
            // `isinstance` rules out for this specialization): Python's
            // TypeError comes at run time, from the dynamic operation.
            if (!lt.isNumeric() or !rt.isNumeric()) return self.store.mkDynamic();
            if (instances.f32Arith(b.op, b.left, b.right, lt, rt)) return self.store.mkFloat(32);
            return instances.widen(self, lt, rt);
        },
        .mod => {
            // `"%s" % valor`: formato, no resto.
            if (lt.kind == .string) return self.store.mkString();
            if (lt.kind == .bytes) return lt; // `b"GET %d" % n`
            if (lt.kind == .unknown) return rt;
            if (rt.kind == .unknown) return lt;
            // Types that do not combine (often in a branch that an
            // `isinstance` rules out for this specialization): Python's
            // TypeError comes at run time, from the dynamic operation.
            if (!lt.isNumeric() or !rt.isNumeric()) return self.store.mkDynamic();
            return instances.widen(self, lt, rt);
        },
        .div => {
            // (An operand not known yet: neither is the quotient, an array's
            // perhaps.)
            if (lt.kind == .unknown or rt.kind == .unknown) return self.store.mkUnknown();
            // Python true division -> float (of float32s, a float32).
            if (instances.f32Arith(b.op, b.left, b.right, lt, rt)) return self.store.mkFloat(32);
            return self.store.mkFloat(64);
        },
        .pow => {
            if (lt.kind == .unknown) return rt;
            if (rt.kind == .unknown) return lt;
            if (lt.kind == .float or rt.kind == .float) {
                if (!powIntValuedExp(b.right) and self.classes.contains("zy_cmath__complex")) {
                    if (powNegLiteral(b.left)) {
                        try ensureComplexClass(self, node.line, node.col);
                        return self.store.mkInstance("zy_cmath__complex");
                    }
                    if (!powNonNegExpr(b.left, scope)) {
                        try ensureComplexClass(self, node.line, node.col);
                        return self.store.mkDynamic();
                    }
                }
                return self.store.mkFloat(64);
            }
            // `2 ** -1` es 0.5: un exponente entero negativo da float.
            if (ast.isNegIntLiteral(b.right)) return self.store.mkFloat(64);
            return instances.widen(self, lt, rt);
        },
        .eq, .neq, .lt, .gt, .le, .ge => {
            // Catch silent signed/unsigned mismatch bugs on low-level unsigned
            // machine integers (`u8`..`u64` and values read from `Ptr[uN][i]`)
            // in freestanding/Core builds, while preserving full Python parity
            // in hosted programs (`wide[1] < -1` -> `False`).
            if (mono.core_profile and lt.kind == .int and rt.kind == .int) {
                const lu = exprUnsignedBits(self, b.left, scope);
                const ru = exprUnsignedBits(self, b.right, scope);
                const lconst = constIntOf(b.left);
                const rconst = constIntOf(b.right);
                if (lu > 0 and rconst != null and rconst.? < 0) {
                    const max_mask: u128 = if (lu >= 128) std.math.maxInt(u128) else ((@as(u128, 1) << @intCast(lu)) - 1);
                    self.diag = .{
                        .msg = try std.fmt.allocPrint(self.arena, "unsigned u{d} (range 0..0x{X}) is never negative and cannot be compared with {d}; use 0x{X} or signed i{d}", .{ lu, max_mask, rconst.?, max_mask, lu }),
                        .line = node.line,
                        .col = node.col,
                        .file = node.file,
                    };
                    return MonoError.InvalidOperation;
                }
                if (ru > 0 and lconst != null and lconst.? < 0) {
                    const max_mask: u128 = if (ru >= 128) std.math.maxInt(u128) else ((@as(u128, 1) << @intCast(ru)) - 1);
                    self.diag = .{
                        .msg = try std.fmt.allocPrint(self.arena, "unsigned u{d} (range 0..0x{X}) is never negative and cannot be compared with {d}; use 0x{X} or signed i{d}", .{ ru, max_mask, lconst.?, max_mask, ru }),
                        .line = node.line,
                        .col = node.col,
                        .file = node.file,
                    };
                    return MonoError.InvalidOperation;
                }
            }
            // Instance comparison overloads: specialize the comparison
            // dunder (__eq__/__ne__/__lt__/__le__/__gt__/__ge__) so
            // codegen can emit it. Falls back to __eq__ for `!=`, and
            // to the reflected dunder when only the right is an instance.
            // The one the comparison runs: the left operand's, else the
            // right's reflected one.
            if (comparisonDunder(b.op)) |dname| {
                node.target = null;
                node.dyn_proto = false;
                var fwd_spec: ?[]const u8 = null;
                var rev_spec: ?[]const u8 = null;
                if (lt.kind == .instance) {
                    if (classes.classMethod(self, lt.class_name, dname)) |m| {
                        node.target = try classes.specializeOnReceiver(self, lt.class_name, m, lt, &[_]*Type{rt}, node.line, node.col);
                    } else if (b.op == .neq) {
                        if (classes.classMethod(self, lt.class_name, "__eq__")) |m| {
                            node.target = try classes.specializeOnReceiver(self, lt.class_name, m, lt, &[_]*Type{rt}, node.line, node.col);
                        }
                    }
                    fwd_spec = node.target;
                }
                if (rt.kind == .instance) {
                    const reflected: []const u8 = switch (b.op) {
                        .eq => "__eq__",
                        .neq => "__ne__",
                        .lt => "__gt__",
                        .gt => "__lt__",
                        .le => "__ge__",
                        .ge => "__le__",
                        else => unreachable,
                    };
                    var rtarget: ?[]const u8 = null;
                    if (classes.classMethod(self, rt.class_name, reflected)) |m| {
                        rtarget = try classes.specializeOnReceiver(self, rt.class_name, m, rt, &[_]*Type{lt}, node.line, node.col);
                    } else if (b.op == .neq) {
                        if (classes.classMethod(self, rt.class_name, "__eq__")) |m| {
                            rtarget = try classes.specializeOnReceiver(self, rt.class_name, m, rt, &[_]*Type{lt}, node.line, node.col);
                        }
                    }
                    rev_spec = rtarget;
                    if (node.target == null) node.target = rtarget;
                }
                // Python's whole protocol when it runs (`needsProto`): the
                // dynamic comparison (both methods are specialized above).
                const fwd_m: ?*Node = if (lt.kind == .instance and !lt.is_class_ref) (classes.classMethod(self, lt.class_name, dname) orelse (if (b.op == .neq) classes.classMethod(self, lt.class_name, "__eq__") else null)) else null;
                const mirror: []const u8 = switch (b.op) {
                    .eq => "__eq__", .neq => "__ne__", .lt => "__gt__", .gt => "__lt__", .le => "__ge__", else => "__le__",
                };
                const rev_m: ?*Node = if (rt.kind == .instance and !rt.is_class_ref) classes.classMethod(self, rt.class_name, mirror) else null;
                if (node.target != null and needsProto(self, fwd_m, fwd_spec, rev_m, rev_spec, lt, rt, mirror)) {
                    node.target = null;
                    node.dyn_proto = true;
                    // (What the method that takes it gives: any value.)
                    return self.store.mkDynamic();
                }
                // What the method gives is the comparison's value (`__eq__`
                // may return any object, not only a bool); `!=` through
                // `__eq__` is its negation, a bool.
                if (node.target) |tgt| if (self.methodNamed(tgt)) |mi| if (!(b.op == .neq and std.mem.eql(u8, mi.method_name, "__eq__"))) switch (mi.ret.kind) {
                    .bool, .unknown, .notimplemented, .void, .none => {},
                    else => return mi.ret,
                };
            }
            // `<`... between an object without the ordering dunder and
            // anything: Python's TypeError when it runs.
            if (node.target == null and b.op != .eq and b.op != .neq) {
                const plain = struct {
                    fn f(m: *Monomorphizer, t: *Type) bool {
                        return t.kind == .instance and !t.is_class_ref and
                            (m.classes.contains(t.class_name) or std.mem.eql(u8, t.class_name, "__ZyObject"));
                    }
                }.f;
                if (plain(self, lt) or plain(self, rt)) {
                    return @import("expr_containers.zig").runtimeTypeError(self, node, scope, try std.fmt.allocPrint(self.arena, "'{s}' not supported between instances of '{s}' and '{s}'", .{ binOpSymbol(b.op), pyTypeName(lt), pyTypeName(rt) }));
                }
            }
            if (node.target == null) {
                const has_dyn_elem = instances.takesAny(lt) or instances.takesAny(rt);
                if (has_dyn_elem) {
                    try self.noteDynDunder("__eq__");
                    try self.noteDynDunder("__ne__");
                    if (b.op != .eq and b.op != .neq) {
                        try self.noteDynDunder("__lt__");
                        try self.noteDynDunder("__le__");
                        try self.noteDynDunder("__gt__");
                        try self.noteDynDunder("__ge__");
                    }
                }
            }
            return self.store.mkBool();
        },
        .in, .not_in => {
            // Instance __contains__ overload: `x in obj` where `obj`
            // (the right operand) is a class instance defining
            // __contains__. Specialize it (self + x) so codegen emits
            // Class___contains__.
            if (rt.kind == .dynamic) try @import("expr_calls.zig").dynDunder(self, "__contains__", 1, node.line, node.col);
            if (instances.takesAny(lt) or instances.takesAny(rt)) {
                try self.noteDynDunder("__eq__");
                try self.noteDynDunder("__ne__");
                if (rt.kind == .dict or rt.kind == .set) try self.noteDynDunder("__hash__");
            }
            // A right operand that neither contains nor iterates (a number,
            // None, a function, an object without `__contains__`/`__iter__`):
            // Python's TypeError when it runs.
            if (self.unknown_dynamic and !(rt.kind == .instance and classes.classMethod(self, rt.class_name, "__contains__") != null)) {
                if (@import("expr_calls.zig").notIterableTypeName(self, rt)) |tn|
                    return @import("expr_containers.zig").runtimeTypeError(self, node, scope, try std.fmt.allocPrint(self.arena, "argument of type '{s}' is not a container or iterable", .{tn}));
            }
            // (A pass before, with the right operand typed otherwise, may have
            // chosen a method: only an object of that class keeps it.)
            node.target = null;
            if (rt.kind == .instance) {
                if (classes.classMethod(self, rt.class_name, "__contains__")) |m| {
                    node.target = try classes.specializeOnReceiver(self, rt.class_name, m, rt, &[_]*Type{lt}, node.line, node.col);
                } else {
                    // No `__contains__`: what its `__iter__` gives.
                    _ = try iterOver(self, &node.data.binary_op.right, rt, scope);
                }
            }
            return self.store.mkBool();
        },
        .is, .is_not => return self.store.mkBool(),
        .logic_and, .logic_or => {
            // Either operand is the result: they meet.
            @import("type_rules.zig").meet(if (lt.kind == .optional and lt.elem != null) lt.elem.? else lt, rt);
            // Each operand is tested for truth: an object's `__bool__` /
            // `__len__` (`a == b and m.search(s)`).
            try specializeTruthy(self, lt, node.line, node.col);
            try specializeTruthy(self, rt, node.line, node.col);
            // Python yields one of the operands, so the result is their
            // common type (see typechecker inferBinary).
            if (lt.kind == .unknown) return rt;
            if (rt.kind == .unknown) return lt;
            if (lt.eql(rt)) return lt;
            // `x or 0` con `x` opcional (typechecker inferBinary).
            if (lt.kind == .optional and lt.elem != null) {
                const inner = lt.elem.?;
                if (inner.eql(rt) or (inner.isNumeric() and rt.isNumeric() and inner.kind == rt.kind)) {
                    const common = rt;
                    return if (b.op == .logic_or) common else try self.store.mkOptional(common);
                }
                // Escalares distintos (`Optional[float]` y un int): uno de los
                // dos tal cual, dinámico (como entre escalares sin opcional).
                if (anyScalar(inner.kind) and anyScalar(rt.kind)) return self.store.mkDynamic();
            }
            // `and`/`or` dan uno de los operandos tal cual: `0.0 or 1` es el
            // entero 1. Solo dos enteros (o dos floats) comparten tipo.
            if (lt.isNumeric() and rt.isNumeric() and lt.kind == rt.kind) {
                if (lt.kind == .float) return self.store.mkFloat(64);
                return self.store.mkInt(64, true);
            }
            if (anyScalar(lt.kind) and anyScalar(rt.kind)) return self.store.mkDynamic();
            // A scalar and a container (`a == b or sorted(s)`): either one,
            // a dynamic value.
            const isNum = struct {
                fn f(k: types.TypeKind) bool {
                    return k == .int or k == .float or k == .bool;
                }
            }.f;
            const isColl = struct {
                fn f(k: types.TypeKind) bool {
                    return k == .list or k == .dict or k == .set or k == .tuple or k == .string;
                }
            }.f;
            if ((isNum(lt.kind) and isColl(rt.kind)) or (isColl(lt.kind) and isNum(rt.kind))) return self.store.mkDynamic();
            // Otherwise one of what the left operand can give here (`or`: a
            // true value of it, so never None; `and`: a false one, so None
            // stays) or the right operand: the union of both.
            const left: ?*Type = switch (b.op) {
                .logic_or => if (lt.kind == .none) null else if (lt.kind == .optional) lt.elem else lt,
                else => lt,
            };
            const l = left orelse return rt;
            return instances.unifyElem(self, l, rt);
        },
        .bit_and, .bit_or, .bit_xor, .bit_lshift, .bit_rshift => {
            // Set algebra via operators (|, &, ^) and dict merge (|):
            // union and symmetric difference widen to the unified element type
            // when operands hold different element types (e.g. `{1} | {1.5}`).
            if ((b.op == .bit_or or b.op == .bit_and or b.op == .bit_xor) and
                lt.kind == .set and rt.kind == .set)
            {
                if (b.op == .bit_or or b.op == .bit_xor) {
                    const ue = if (lt.elem != null and rt.elem != null) try instances.unifyElem(self, lt.elem.?, rt.elem.?) else (lt.elem orelse rt.elem orelse try self.store.mkUnknown());
                    if (lt.elem == null or ue.eql(lt.elem.?)) return lt;
                    return self.store.mkSet(ue);
                }
                return lt;
            }
            if (b.op == .bit_or and lt.kind == .dict and rt.kind == .dict) {
                const uk = if (lt.key != null and rt.key != null) try instances.unifyElem(self, lt.key.?, rt.key.?) else (lt.key orelse rt.key orelse try self.store.mkUnknown());
                const uv = if (lt.elem != null and rt.elem != null) try instances.unifyElem(self, lt.elem.?, rt.elem.?) else (lt.elem orelse rt.elem orelse try self.store.mkUnknown());
                if ((lt.key == null or uk.eql(lt.key.?)) and (lt.elem == null or uv.eql(lt.elem.?))) return lt;
                return self.store.mkDict(uk, uv);
            }
            // Two integers: as `+` (machine integers compute the exact
            // Python `int`); a shift is its left operand's.
            if (b.op != .bit_lshift and b.op != .bit_rshift and lt.kind == .int and rt.kind == .int) return instances.widen(self, lt, rt);
            return lt;
        },
    }
}


/// `.unary_op` in `walkExprInner`.
pub fn walkUnaryOpExpr(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!*Type {
    const u = node.data.unary_op;
    const ot = try walkExpr(self, u.operand, scope);
    if (try arrmod.unaryType(self.store, u.op, ot)) |t| return t;
    // Unary operator overloading on instances: __neg__ / __invert__.
    if (ot.kind == .instance) {
        const ud: ?[]const u8 = switch (u.op) {
            .neg => "__neg__",
            .bit_not => "__invert__",
            .pos => "__pos__",
            else => null,
        };
        if (ud) |dname| {
            if (classes.classMethod(self, ot.class_name, dname)) |m| {
                node.target = try classes.specializeOnReceiver(self, ot.class_name, m, ot, &[_]*Type{}, node.line, node.col);
                const r = try methodCallRet(self, ot, dname, node.target.?) orelse return self.store.mkUnknown();
                // (One that returns nothing gives None.)
                return if (r.kind == .void) self.store.mkNone() else r;
            }
        }
    }
    switch (u.op) {
        .neg, .pos => {
            const sym: []const u8 = if (u.op == .neg) "-" else "+";
            // An optional used as a value: what it holds, or Python's
            // TypeError if it is None.
            const nt = if (optPayload(ot) != null) try unwrapOptNode(self, &node.data.unary_op.operand, ot, try std.fmt.allocPrint(self.arena, "bad operand type for unary {s}: 'NoneType'", .{sym}), false) else ot;
            const is_vec = nt.kind == .instance and nt.elem != null and std.mem.eql(u8, nt.class_name, "__ZyVec");
            // `-True` is `-1`: a bool is an int.
            if (nt.kind == .bool) return self.store.mkInt(64, true);
            // `-x` of a machine integer: Python's exact `int` (`-u` of an
            // unsigned one, `-x` of the least signed one), as `+` gives.
            if (u.op == .neg and nt.kind == .int and !nt.int.boxed) return self.store.mkInt(64, true);
            // A value of any type: an object among them runs its `__neg__`
            // / `__pos__`.
            if (nt.kind == .dynamic) try @import("expr_calls.zig").dynDunder(self, if (u.op == .neg) "__neg__" else "__pos__", 0, node.line, node.col);
            // A dict: a Counter's counts when it runs (codegen `__zy_dict_unary`).
            if (nt.kind == .dict) return nt;
            // Any other value: Python's TypeError when it runs.
            if (!is_vec and !nt.isNumeric() and nt.kind != .unknown and nt.kind != .dynamic) {
                return @import("expr_containers.zig").runtimeTypeError(self, node, scope, try std.fmt.allocPrint(self.arena, "bad operand type for unary {s}: '{s}'", .{ sym, pyTypeName(nt) }));
            }
            return nt;
        },
        .not => {
            // `not obj` tests truthiness: specialize __bool__/__len__.
            try specializeTruthy(self, ot, node.line, node.col);
            return self.store.mkBool();
        },
        // `~x` of a machine integer: Python's `-(x + 1)`, an exact `int`.
        .bit_not => {
            if (ot.kind == .int and !ot.int.boxed) return self.store.mkInt(64, true);
            // `~True` is `-2`: a bool is an int.
            if (ot.kind == .bool) return self.store.mkInt(64, true);
            // Any other built-in value (`~"a"`, `~1.5`): Python's TypeError
            // when it runs.
            switch (ot.kind) {
                .string, .float, .list, .dict, .set, .tuple, .bytes, .bytearray, .none, .range => return @import("expr_containers.zig").runtimeTypeError(self, node, scope, try std.fmt.allocPrint(self.arena, "bad operand type for unary ~: '{s}'", .{pyTypeName(ot)})),
                else => return ot,
            }
        },
    }
}


/// `.if_expr` in `walkExprInner`.
pub fn walkIfExpr(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!*Type {
    self.markTruth(node.data.if_expr.cond);
    try specializeTruthy(self, try walkExpr(self, node.data.if_expr.cond, scope), node.line, node.col);
    // `c if y is None else y` con el parámetro decidido por su tipo:
    // solo la rama viva.
    node.data.if_expr.cond.decided = static_none.decide(node.data.if_expr.cond, self.cur_body, ParamCtx{ .m = self, .scope = scope }, ParamCtx.ty);
    if (node.data.if_expr.cond.decided) |live| {
        return walkExpr(self, if (live) node.data.if_expr.then_val else node.data.if_expr.else_val, scope);
    }
    var tt = try walkExpr(self, node.data.if_expr.then_val, scope);
    var et = try walkExpr(self, node.data.if_expr.else_val, scope);
    // `d if x is None else x` / `x if x is not None else d`: the `x`
    // branch is not None.
    const cnd = node.data.if_expr.cond;
    if (cnd.kind == .binary_op and (cnd.data.binary_op.op == .is or cnd.data.binary_op.op == .is_not) and
        cnd.data.binary_op.right.kind == .none_literal and cnd.data.binary_op.left.kind == .identifier)
    {
        const xn = cnd.data.binary_op.left.data.identifier.name;
        const branch = if (cnd.data.binary_op.op == .is) node.data.if_expr.else_val else node.data.if_expr.then_val;
        const bt = if (cnd.data.binary_op.op == .is) &et else &tt;
        if (branch.kind == .identifier and std.mem.eql(u8, branch.data.identifier.name, xn) and
            bt.*.kind == .optional and bt.*.elem != null)
        {
            bt.* = bt.*.elem.?;
            branch.type_id = self.tid(bt.*);
        }
    }
    // A branch not known yet (a call of a function whose result a later
    // pass learns): the other one for now; its hole is not this branch's
    // type to bind.
    if (tt.kind == .unknown) return et;
    if (et.kind == .unknown) return tt;
    // Either branch is the result: they meet (`[] if p else opts`), as two
    // values assigned to one name do.
    @import("type_rules.zig").meet(tt, et);
    const joined = (try instances.unifyAssign(self, tt, et)) orelse try self.store.mkDynamic();
    // A container that comes out as a dynamic value: one of items of any
    // type where it is held (`shareIntoDynamic`).
    if (joined.kind == .dynamic) {
        const fv_mod = @import("function_values.zig");
        if (tt.kind == .func or fv_mod.holdsFunction(self, node.data.if_expr.then_val)) try fv_mod.markFnBoxedNode(self, node.data.if_expr.then_val);
        if (et.kind == .func or fv_mod.holdsFunction(self, node.data.if_expr.else_val)) try fv_mod.markFnBoxedNode(self, node.data.if_expr.else_val);
        try @import("type_rules.zig").dynifyNode(self, node.data.if_expr.then_val);
        try @import("type_rules.zig").dynifyNode(self, node.data.if_expr.else_val);
    }
    return joined;
}


/// Whether a comparison `op` with an operand of no fixed type may give a
/// value that is no bool: the program has arrays of `math`, or the method of
/// a class of its objects that may take it (`op`'s or the reflected one,
/// `__eq__` for `!=`), for an argument of no fixed type, gives one.
fn dynCmpGivesValue(self: *Monomorphizer, op: ast.BinOp, line: usize, col: usize) MonoError!bool {
    if (self.programHasArrays()) return true;
    const group: usize = switch (op) {
        .eq => 0,
        .neq => 1,
        .lt => 2,
        .gt => 3,
        .le => 4,
        else => 5,
    };
    const names: []const []const u8 = switch (group) {
        0 => &.{"__eq__"},
        1 => &.{ "__ne__", "__eq__" },
        2 => &.{ "__lt__", "__gt__" },
        3 => &.{ "__gt__", "__lt__" },
        4 => &.{ "__le__", "__ge__" },
        else => &.{ "__ge__", "__le__" },
    };
    // The specializations it looked at the last time, while the classes
    // built and the specializations made are the same (every comparison of
    // a value of no fixed type asks): each read again as a call to it would.
    const cache = &self.dyn_cmp_cache[group];
    if (cache.valid and cache.constructed == self.constructed.count() and cache.generation == self.spec_generation) cached: {
        // (Each still the specialization at its place among the methods:
        // one taken away or moved is made again.)
        for (cache.specs.items, cache.slots.items) |spec, slot| {
            if (slot >= self.methods.items.len) break :cached;
            const have = self.methods.items[slot].mangled_name;
            if (have.ptr != spec.ptr and !std.mem.eql(u8, have, spec)) break :cached;
        }
        // (Each walk that reads them is walked again when what one of them
        // returns changes: noted once, `DynCmpCache.readers`; reached by
        // the program's own code once, they are no longer speculative.)
        try cache.readers.put(self.arena, self.cur_spec, {});
        if (!cache.unspeculated and !self.speculative) {
            for (cache.specs.items) |spec| try self.unspeculate('M', spec);
            cache.unspeculated = true;
        }
        for (cache.slots.items) |slot| switch (self.methods.items[slot].ret.kind) {
            .bool, .unknown, .dynamic, .optional, .notimplemented, .void, .none => {},
            else => return true,
        };
        return false;
    }
    cache.specs.clearRetainingCapacity();
    cache.slots.clearRetainingCapacity();
    // (Its readers are those of every set of specializations this pass made
    // for the group: a step's walk may read the set before this one.)
    if (cache.generation != self.spec_generation) cache.readers.clearRetainingCapacity();
    try cache.readers.put(self.arena, self.cur_spec, {});
    var gives = false;
    var complete = true;
    var it = self.classes.iterator();
    while (it.next()) |e| {
        const cn = e.key_ptr.*;
        if (self.inactive_classes.contains(cn) or !self.constructed.contains(cn) or classes.isAbstract(self, cn)) continue;
        for (names) |nm| {
            const m = classes.classMethod(self, cn, nm) orelse continue;
            if (!@import("expr_calls.zig").methodArityFits(m, 1)) continue;
            const saved = self.diag;
            const spec = classes.specializeOnReceiver(self, cn, m, try self.store.mkInstance(cn), &[_]*Type{try self.store.mkDynamic()}, line, col) catch {
                self.diag = saved;
                continue;
            };
            const g = try self.dyn_cmp_keys.getOrPut(self.arena, self.method_hint_keys.get(spec) orelse spec);
            if (!g.found_existing) g.value_ptr.* = 0;
            g.value_ptr.* |= @as(u8, 1) << @intCast(group);
            // (One not among the methods yet, being walked: the set is made
            // again at the next comparison.)
            const slot = self.method_index.get(spec) orelse {
                complete = false;
                continue;
            };
            try cache.specs.append(self.arena, spec);
            try cache.slots.append(self.arena, slot);
            if (self.methodNamed(spec)) |mi| switch (mi.ret.kind) {
                .bool, .unknown, .dynamic, .optional, .notimplemented, .void, .none => {},
                else => gives = true,
            };
        }
    }
    cache.valid = complete;
    cache.unspeculated = !self.speculative;
    cache.constructed = self.constructed.count();
    cache.generation = self.spec_generation;
    return gives;
}

/// Whether `a op b` runs Python's whole protocol when it runs
/// (`Node.dyn_proto`, runtime `ZyAny.arithImpl` / `cmpProto`): the method
/// that goes first may give NotImplemented (then the other operand's
/// reflected one, then TypeError), or the right operand's class is a proper
/// subclass of the left one's that defines the reflected dunder `rname`
/// itself (it goes first). Else the method chosen is called as it is.
fn needsProto(self: *Monomorphizer, fwd: ?*Node, fwd_spec: ?[]const u8, rev: ?*Node, rev_spec: ?[]const u8, lt: *Type, rt: *Type, rname: []const u8) bool {
    if (fwd) |m| if (givesNotImplemented(self, m, fwd_spec)) return true;
    if (fwd == null) if (rev) |m| if (givesNotImplemented(self, m, rev_spec)) return true;
    if (rev != null and lt.kind == .instance and rt.kind == .instance and !std.mem.eql(u8, lt.class_name, rt.class_name) and
        self.isSubclassOf(rt.class_name, lt.class_name))
    {
        if (self.classes.get(rt.class_name)) |cn| for (cn.data.class_def.methods) |mm| {
            if (mm.kind == .function_def and std.mem.eql(u8, mm.data.function_def.name, rname)) return true;
        };
    }
    return false;
}
/// Can the method `m`, as its specialization `spec` runs, give
/// `NotImplemented`? What the specialization returns says so when it is
/// known: a `return NotImplemented` its types rule out does not count (`if
/// other.__class__ is self.__class__:` for an object of the same class,
/// static_none `decideSameType`). Else the method's text.
fn givesNotImplemented(self: *Monomorphizer, m: *Node, spec: ?[]const u8) bool {
    if (spec) |s| if (methodRetNamed(self, s)) |rt| switch (rt.kind) {
        .notimplemented => return true,
        .unknown, .dynamic, .optional => {},
        else => return false,
    };
    return returnsNotImplemented(m);
}
/// Whether the body of the method `m` can give `NotImplemented` (a `return
/// NotImplemented`, not inside a nested function).
fn returnsNotImplemented(m: *Node) bool {
    if (m.kind != .function_def) return false;
    const V = struct {
        found: bool = false,
        fn go(v: *@This(), n: *Node) void {
            if (v.found) return;
            switch (n.kind) {
                .function_def, .lambda_expr, .class_def => return,
                // `return NotImplemented`, or a value that may be it: a
                // name holding it (`r = self.__eq__(o); if r is
                // NotImplemented: return r`), what a call gives (`return
                // self._richcmp(other, op)`), an attribute, a choice.
                .return_stmt => if (n.data.return_stmt.value) |val| switch (val.kind) {
                    .identifier, .call, .member, .if_expr => {
                        v.found = true;
                        return;
                    },
                    else => {},
                },
                else => {},
            }
            ast.forEachChild(n, v, go);
        }
    };
    var v = V{};
    for (m.data.function_def.body) |st| V.go(&v, st);
    return v.found;
}

/// The numeric/bitwise dunder method name for a binary operator, or null if
/// the operator is not an instance-overloadable arithmetic/bitwise operator.
fn powIntValuedExp(e: *const Node) bool {
    return switch (e.kind) {
        .int_literal => true,
        .float_literal => @trunc(e.data.float_literal.value) == e.data.float_literal.value,
        .unary_op => (e.data.unary_op.op == .neg or e.data.unary_op.op == .pos) and powIntValuedExp(e.data.unary_op.operand),
        else => false,
    };
}

fn powNegLiteral(e: *const Node) bool {
    return switch (e.kind) {
        .int_literal => e.data.int_literal.value < 0,
        .float_literal => e.data.float_literal.value < 0.0,
        .unary_op => e.data.unary_op.op == .neg and switch (e.data.unary_op.operand.kind) {
            .int_literal => e.data.unary_op.operand.data.int_literal.value > 0,
            .float_literal => e.data.unary_op.operand.data.float_literal.value > 0.0,
            else => false,
        },
        else => false,
    };
}

fn samePureExpr(a: *const Node, b: *const Node) bool {
    if (a.kind != b.kind) return false;
    return switch (a.kind) {
        .identifier => std.mem.eql(u8, a.data.identifier.name, b.data.identifier.name),
        .member => std.mem.eql(u8, a.data.member.name, b.data.member.name) and samePureExpr(a.data.member.target, b.data.member.target),
        .index => samePureExpr(a.data.index.target, b.data.index.target) and samePureExpr(a.data.index.index, b.data.index.index),
        else => false,
    };
}

pub fn powNonNegExpr(e: *const Node, scope: ?*Scope) bool {
    return switch (e.kind) {
        .int_literal => e.data.int_literal.value >= 0,
        .float_literal => e.data.float_literal.value >= 0.0,
        .identifier => blk: {
            if (scope) |sc| if (sc.lookup(e.data.identifier.name)) |vi| {
                if (vi.non_neg) break :blk true;
                if (vi.ty.kind == .int and !vi.ty.int.boxed and !vi.ty.int.signed) break :blk true;
            };
            break :blk false;
        },
        .binary_op => blk: {
            const b = e.data.binary_op;
            if (b.op == .add or b.op == .mul or b.op == .div or b.op == .floordiv) {
                if (b.op == .mul and samePureExpr(b.left, b.right)) break :blk true;
                break :blk powNonNegExpr(b.left, scope) and powNonNegExpr(b.right, scope);
            }
            if (b.op == .pow) {
                if (b.right.kind == .int_literal and @mod(b.right.data.int_literal.value, 2) == 0) break :blk true;
                if (b.right.kind == .float_literal) {
                    const fv = b.right.data.float_literal.value;
                    if (std.math.isFinite(fv) and @trunc(fv) == fv and @mod(@as(i64, @intFromFloat(fv)), 2) == 0) break :blk true;
                }
                break :blk powNonNegExpr(b.left, scope);
            }
            break :blk false;
        },
        .call => blk: {
            if (e.data.call.callee.kind == .identifier) {
                const nm = e.data.call.callee.data.identifier.name;
                if (std.mem.eql(u8, nm, "abs") or std.mem.eql(u8, nm, "len") or
                    std.mem.eql(u8, nm, "__zy_math_sqrt") or std.mem.eql(u8, nm, "__zy_math_hypot") or
                    std.mem.eql(u8, nm, "__zy_math_exp") or std.mem.eql(u8, nm, "__zy_math_fabs") or
                    std.mem.eql(u8, nm, "__zy_math_dist")) break :blk true;
            }
            break :blk false;
        },
        else => false,
    };
}

/// Bit width if `e` originates from an unsigned low-level integer (`u8`..`u64`,
/// `UInt[N]`, `Ptr[uN][i]`, or a variable bound from one), else 0.
pub fn exprUnsignedBits(self: *Monomorphizer, e: *const Node, scope: ?*Scope) u8 {
    if (e.type_id > 0 and e.type_id <= self.store.types.items.len) {
        const t = self.store.types.items[e.type_id - 1];
        if (t.kind == .int and !t.int.boxed and !t.int.signed) return t.int.bits;
    }
    if (e.kind == .index) {
        const tgt = e.data.index.target;
        if (tgt.type_id > 0 and tgt.type_id <= self.store.types.items.len) {
            const tt = self.store.types.items[tgt.type_id - 1];
            if (tt.kind == .instance and tt.elem != null and
                (std.mem.eql(u8, tt.class_name, "__ZyPtr") or std.mem.eql(u8, tt.class_name, "__ZyVec")))
            {
                const el = tt.elem.?;
                if (el.kind == .int and !el.int.boxed and !el.int.signed) return el.int.bits;
            }
        }
    }
    if (e.kind == .identifier) {
        if (scope) |sc| if (sc.lookup(e.data.identifier.name)) |vi| {
            if (vi.unsigned_bits > 0) return vi.unsigned_bits;
            if (vi.ty.kind == .int and !vi.ty.int.boxed and !vi.ty.int.signed) return vi.ty.int.bits;
        };
    }
    return 0;
}

fn ensureComplexClass(self: *Monomorphizer, line: usize, col: usize) MonoError!void {
    try self.needsModuleOf("zy_cmath__complex");
    const cty = try self.store.mkInstance("zy_cmath__complex");
    const fty = try self.store.mkFloat(64);
    const saved = self.speculative;
    self.speculative = false;
    defer self.speculative = saved;
    if (self.classMethod("zy_cmath__complex", "__init__")) |m| {
        try self.specializeMethod("zy_cmath__complex", m, cty, &.{ fty, fty }, line, col);
    }
    if (self.classMethod("zy_cmath__complex", "__repr__")) |m| {
        try self.specializeMethod("zy_cmath__complex", m, cty, &.{}, line, col);
    }
    if (self.classMethod("zy_cmath__complex", "__str__")) |m| {
        try self.specializeMethod("zy_cmath__complex", m, cty, &.{}, line, col);
    }
}

pub fn numericDunder(op: ast.BinOp) ?[]const u8 {
    return switch (op) {
        .add => "__add__",
        .sub => "__sub__",
        .mul => "__mul__",
        .div => "__truediv__",
        .floordiv => "__floordiv__",
        .mod => "__mod__",
        .pow => "__pow__",
        .bit_and => "__and__",
        .bit_or => "__or__",
        .bit_xor => "__xor__",
        .bit_lshift => "__lshift__",
        .bit_rshift => "__rshift__",
        .matmul => "__matmul__",
        else => null,
    };
}


/// The comparison dunder name for a comparison operator, or null.
pub fn comparisonDunder(op: ast.BinOp) ?[]const u8 {
    return switch (op) {
        .eq => "__eq__",
        .neq => "__ne__",
        .lt => "__lt__",
        .gt => "__gt__",
        .le => "__le__",
        .ge => "__ge__",
        else => null,
    };
}


/// The comparison with the operands swapped (`a < b` is `b > a`).
pub fn reflectedComparison(op: ast.BinOp) ast.BinOp {
    return switch (op) {
        .lt => .gt,
        .gt => .lt,
        .le => .ge,
        .ge => .le,
        else => op,
    };
}

/// The reflected dunder (e.g. `__radd__`) for a binary operator.
pub fn reflectedDunder(op: ast.BinOp) ?[]const u8 {
    return switch (op) {
        .add => "__radd__",
        .sub => "__rsub__",
        .mul => "__rmul__",
        .div => "__rtruediv__",
        .floordiv => "__rfloordiv__",
        .mod => "__rmod__",
        .pow => "__rpow__",
        .bit_and => "__rand__",
        .bit_or => "__ror__",
        .bit_xor => "__rxor__",
        .bit_lshift => "__rlshift__",
        .bit_rshift => "__rrshift__",
        .matmul => "__rmatmul__",
        else => null,
    };
}


pub fn binOpSymbol(op: ast.BinOp) []const u8 {
    return switch (op) {
        .add => "+",
        .sub => "-",
        .mul => "*",
        .div => "/",
        .floordiv => "//",
        .mod => "%",
        .pow => "** or pow()",
        .bit_and => "&",
        .bit_or => "|",
        .bit_xor => "^",
        .bit_lshift => "<<",
        .bit_rshift => ">>",
        .matmul => "@",
        .lt => "<",
        .gt => ">",
        .le => "<=",
        .ge => ">=",
        else => "?",
    };
}


/// El nombre de Python del tipo (para los mensajes de error).
pub fn pyTypeName(t: *Type) []const u8 {
    return switch (t.kind) {
        .string => "str",
        .int => "int",
        .float => "float",
        .bool => "bool",
        .list => if (t.fixed_len != null or t.var_tuple) "tuple" else "list",
        .tuple => "tuple",
        .dict => "dict",
        .set => "set",
        .bytes => "bytes",
        .bytearray => "bytearray",
        .slice => "slice",
        .range => "range",
        .none => "NoneType",
        .dictview => t.class_name,
        // (A class of a module standing for a C module: as CPython names
        // a C type, `decimal.Decimal`.)
        .instance => if (std.mem.eql(u8, t.class_name, "__ZyObject")) "object" else @import("../../desugar/classes.zig").c_type_names.get(t.class_name) orelse ast.displayName(t.class_name),
        // A built-in (a wrapper of one, or a function of a module standing
        // for a C module) or a function of the program.
        .func => if (@import("../../desugar/classes.zig").isBuiltinFn(t.class_name)) "builtin_function_or_method" else "function",
        .closure, .closure_union => "function",
        .bound => "method",
        else => "object",
    };
}


/// Compile-time integer of a node (literal or `-literal`), else null.
pub fn constIntOf(node: *Node) ?i128 {
    if (node.kind == .int_literal) return if (node.data.int_literal.big) null else node.data.int_literal.value;
    if (node.kind == .unary_op and node.data.unary_op.op == .neg and
        node.data.unary_op.operand.kind == .int_literal)
    {
        return -node.data.unary_op.operand.data.int_literal.value;
    }
    return null;
}


/// Types a `ZyAny` can hold (mixed `and`/`or` operands share one).
pub fn anyScalar(k: types.TypeKind) bool {
    return switch (k) {
        .int, .float, .bool, .string, .none, .dynamic => true,
        else => false,
    };
}

/// Whether Python rejects `l <op> r` for these builtin types (no object, no
/// dynamic or unsettled value, no array is involved).
/// The operator the runtime's `__zy_inplace` takes for `x op= v` with `x` of type `lt`,
/// when `x` is an object Python changes in place: a list (or deque) for `+=`
/// and `*=`, a bytearray for `+=` and `*=`, a set for `|=`, `-=`, `&=`,
/// `^=`, a dict for `|=` (a Counter for `+=`, `-=`, `&=` too). Null for a
/// value that `x = x op v` rebinds (a tuple, a number, a string).
pub fn inplaceOp(lt: *Type, rt: ?*Type, op: ast.BinOp) ?u8 {
    const c: u8 = switch (op) {
        .add => '+',
        .mul => '*',
        .bit_or => '|',
        .sub => '-',
        .bit_and => '&',
        .bit_xor => '^',
        else => return null,
    };
    return switch (lt.kind) {
        .list => if (!lt.var_tuple and lt.fixed_len == null and (c == '+' or c == '*')) c else null,
        .bytearray => if (c == '+' or c == '*') c else null,
        .set => if (c == '|' or c == '-' or c == '&' or c == '^') c else null,
        .dict => if (c == '|' or ((c == '+' or c == '-' or c == '&') and rt != null and rt.?.kind == .dict)) c else null,
        else => null,
    };
}

/// Whether `l op= r` is Python's TypeError for these types: a list's `+=`
/// takes any iterable (it is `extend`) and a dict's `|=` pairs too
/// (`update`), so only a scalar is wrong for them (`notIterable`); every
/// other in-place operator takes what the binary one takes.
pub fn unsupportedInplace(op: ast.BinOp, l: *Type, r: *Type) bool {
    if (notIterable(op, l, r)) return true;
    if (looseInplace(op, l, r)) return false;
    return unsupportedOperands(op, l, r);
}
/// `xs += 5`, `d |= None`: the operand is no iterable.
pub fn notIterable(op: ast.BinOp, l: *Type, r: *Type) bool {
    return looseInplace(op, l, r) and (r.kind == .int or r.kind == .float or r.kind == .bool or r.kind == .none);
}
fn looseInplace(op: ast.BinOp, l: *Type, r: *Type) bool {
    return ((l.kind == .list and op == .add) or (l.kind == .dict and op == .bit_or)) and inplaceOp(l, r, op) != null;
}

pub fn unsupportedOperands(op: ast.BinOp, l: *Type, r: *Type) bool {
    const settled = struct {
        fn f(t: *Type) bool {
            return switch (t.kind) {
                .int, .float, .bool, .string, .list, .tuple, .dict, .set, .bytes, .bytearray, .none, .range => true,
                else => false,
            };
        }
    }.f;
    if (!settled(l) or !settled(r)) return false;
    const num = struct {
        fn f(t: *Type) bool {
            return t.kind == .int or t.kind == .float or t.kind == .bool;
        }
    }.f;
    const seq = struct {
        fn f(t: *Type) bool {
            return t.kind == .string or t.kind == .list or t.kind == .tuple or t.kind == .bytes or t.kind == .bytearray;
        }
    }.f;
    const intlike = struct {
        fn f(t: *Type) bool {
            return t.kind == .int or t.kind == .bool;
        }
    }.f;
    // A tuple and a list are two types for `+` and ordering; an array of
    // fixed size (`fixed_len`) goes with either.
    const listOrTuple = struct {
        fn f(a: *Type, b: *Type) bool {
            if ((a.kind != .list and a.kind != .tuple) or (b.kind != .list and b.kind != .tuple)) return false;
            if (a.fixed_len != null or b.fixed_len != null) return true;
            const at = a.kind == .tuple or a.var_tuple;
            const bt = b.kind == .tuple or b.var_tuple;
            return at == bt;
        }
    }.f;
    // A `Counter` is a dict of the runtime: `+ - & |` between dicts are
    // decided when they run.
    if (l.kind == .dict and r.kind == .dict and (op == .add or op == .sub or op == .bit_and or op == .bit_or or
        op == .lt or op == .gt or op == .le or op == .ge)) return false;
    return switch (op) {
        .matmul => true,
        .add => !(num(l) and num(r)) and !(seq(l) and l.kind == r.kind and l.kind != .list) and
            !listOrTuple(l, r) and !((l.kind == .bytes or l.kind == .bytearray) and (r.kind == .bytes or r.kind == .bytearray)),
        .mul => !(num(l) and num(r)) and !(seq(l) and intlike(r)) and !(intlike(l) and seq(r)),
        .sub => !(num(l) and num(r)) and !(l.kind == .set and r.kind == .set),
        .div, .floordiv, .pow => !(num(l) and num(r)),
        .mod => !(num(l) and num(r)) and l.kind != .string and l.kind != .bytes and l.kind != .bytearray,
        .bit_and, .bit_or, .bit_xor => !(intlike(l) and intlike(r)) and !(l.kind == .set and r.kind == .set) and !(op == .bit_or and l.kind == .dict and r.kind == .dict),
        .bit_lshift, .bit_rshift => !(intlike(l) and intlike(r)),
        // Ordering: numbers with numbers, and each sequence or set with its
        // own kind.
        .lt, .gt, .le, .ge => !(num(l) and num(r)) and !(l.kind == r.kind and l.kind != .dict and l.kind != .none and l.kind != .list) and
            !listOrTuple(l, r) and
            !((l.kind == .bytes or l.kind == .bytearray) and (r.kind == .bytes or r.kind == .bytearray)),
        else => false,
    };
}

/// Whether `n` is `d.keys()` or `d.items()` of a dict (a set-like view).
fn isDictView(self: *Monomorphizer, n: *Node, scope: *Scope) MonoError!bool {
    // (Any expression that is one: `d.keys()`, a name holding it.)
    const t = try walkExpr(self, n, scope);
    return t.kind == .dictview and !std.mem.eql(u8, t.class_name, "dict_values");
}

/// `set(n)`.
fn setOf(self: *Monomorphizer, n: *Node) MonoError!*Node {
    const callee = try self.arena.create(Node);
    callee.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = "set" } } };
    const args = try self.arena.alloc(*Node, 1);
    args[0] = n;
    const c = try self.arena.create(Node);
    c.* = .{ .kind = .call, .line = n.line, .col = n.col, .file = n.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
    return c;
}

/// Whether the class of the program is a named tuple or derives from one.
fn namedTupleLine(self: *Monomorphizer, class_name: []const u8) bool {
    for (@import("../classes.zig").mro(self, class_name)) |cn| if (self.classes.get(cn)) |cnode| {
        if (cnode.data.class_def.is_namedtuple) return true;
    };
    return false;
}
