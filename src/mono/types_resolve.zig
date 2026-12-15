// Type resolution during monomorphization: the statement/expression walkers
// (`walkStmt`/`walkExpr`/`walkExprInner`) that infer concrete types, drive
// nested specializations, and resolve calls (functions, methods, super(),
// closures, builtins). Also the dict-iteration for-loop handler, the `x = None`
// optional payload resolver, and the read-only `quietType` lookup. Extracted
// from mono/mod.zig as part of the Fase 0 (0.3) reorganization. These are free
// functions over `*Monomorphizer`; the struct in mod.zig keeps thin delegating
// methods for the entry points its siblings call (walkStmt, walkExpr).
pub const std = @import("std");
pub const excbind = @import("../excbind.zig");
pub const stdlib = @import("../stdlib/mod.zig");
pub const arrmod = @import("../stdlib/arrays.zig");
pub const static_none = @import("../static_none.zig");
pub const nummethods = @import("../nummethods.zig");

pub const ast = @import("../ast.zig");
pub const types = @import("../types.zig");
pub const typechecker = @import("../typechecker.zig");

pub const Node = ast.Node;
pub const Type = types.Type;
pub const mono = @import("mod.zig");
pub const Monomorphizer = mono.Monomorphizer;
pub const MonoError = mono.MonoError;
pub const Scope = mono.Scope;
pub const VarInfo = mono.VarInfo;
pub const isSetterDecorated = mono.isSetterDecorated;

// Sibling modules.
pub const classes = @import("classes.zig");
pub const instances = @import("instances.zig");
pub const dcmod = @import("dataclasses.zig");
pub const collmod = @import("collections.zig");

/// Walk a statement; returns a return-type if it is a return statement (or contains one
/// that escapes). Simplified: only direct `return` reports.
pub fn walkStmt(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!?*Type {
    // De qué fichero es un error (módulos); back to the caller's when this
    // statement ends (a function of another module typed inside it).
    const saved_file = self.cur_file;
    self.cur_file = node.file;
    defer self.cur_file = saved_file;
    // What an `if x is None: return` inside a block of this statement (a
    // `try`, a `with`, a loop, a `match` case...) proved holds only inside
    // that block: the code after the statement is also reached without
    // going through it. (An `if` keeps its own guard for what follows it
    // and undoes its branches' itself.)
    const nmark = self.narrow_log.items.len;
    defer if (node.kind != .if_stmt) self.undoNarrows(nmark, scope) catch {};
    try dcmod.rewriteFrozenAssign(self, node, scope);
    try objItemAugAssign(self, node, scope);
    if (node.kind == .tuple_unpack) dcmod.ntUndo(self, node, scope);
    try dcmod.rewriteNtUnpack(self, node, scope);
    switch (node.kind) {
        .assign => {
            const r = try walkAssignStmt(self, node, scope);
            if (node.kind == .assign) try @import("types_resolve/stmt_assign.zig").shareAssigned(self, node, scope);
            // (It may have become the TypeError it raises.)
            if (node.kind == .assign and node.data.assign.target_node == null) {
                try self.noteBinding(node, node.data.assign.target);
                try @import("types_resolve/function_values.zig").recordAssignFlow(self, scope, node.data.assign.target, node.data.assign.value);
                // A binding of a module's name (in the module's code, or in
                // a function that declares it `global`): the module's
                // variable holds what it holds.
                const nm = node.data.assign.target;
                if (self.module_scope) |ms| {
                    const owner = scope.owner(nm);
                    const in_fn_global = self.cur_body.len != 0 and self.cur_body.ptr != self.program_top.ptr and
                        @import("types_resolve/stmt_assign.zig").declaredGlobal(self, self.cur_body, nm);
                    // (A function's `global` name the module binds too is
                    // the module scope's, out of the function's chain.)
                    // (In the module's code, a block's own scope below the
                    // module's (an `except`'s, which holds its exception's
                    // name) binds the module's names too: Python opens no
                    // scope there.)
                    const in_module_code = self.cur_body.len == 0 or self.cur_body.ptr == self.program_top.ptr;
                    const below_module = if (owner) |o| blk: {
                        var sc: ?*Scope = o;
                        while (sc) |x| : (sc = x.parent) if (x == ms) break :blk true;
                        break :blk false;
                    } else false;
                    const holder: ?*Scope = if (owner == ms) ms else if (in_fn_global) (owner orelse (if (ms.vars.contains(nm)) ms else null)) else if (in_module_code and below_module) owner else null;
                    if (holder) |h| {
                        try self.noteGlobalWrite(nm);
                        try self.noteModuleVar(nm, h.vars.get(nm).?.ty);
                        // What the binding is declared with (its value may
                        // be read narrower right after it).
                        if (node.type_id != 0) try self.noteModuleVar(nm, self.store.types.items[node.type_id - 1]);
                        // And what is bound: from a function (`global x; x =
                        // other`) a value of another type than the module's
                        // variable had, which then holds both.
                        const vtid = node.data.assign.value.type_id;
                        if (in_fn_global and vtid != 0) try self.noteModuleVar(nm, self.store.types.items[vtid - 1]);
                    }
                }
            }
            return r;
        },
        .return_stmt => return walkReturnStmt(self, node, scope),
        .if_stmt => return walkIfStmt(self, node, scope),
        .while_stmt => return walkWhileStmt(self, node, scope),
        .for_stmt => return walkForStmt(self, node, scope),
        .aug_assign => return walkAugAssignStmt(self, node, scope),
        .expr_stmt => {
            // An import inside a function that the walk reaches: its
            // module's code runs (`activateModule`).
            const e = node.data.expr_stmt.expr;
            if (e.kind == .string_literal and std.mem.startsWith(u8, e.data.string_literal.value, "\x00import:")) {
                try self.activateModule(e.data.string_literal.value["\x00import:".len..]);
                return null;
            }
            if (e.kind == .string_literal and std.mem.startsWith(u8, e.data.string_literal.value, "\x00import_active:")) {
                return null;
            }
            _ = try walkExpr(self, e, scope);
            return null;
        },
        .assert_stmt => {
            try self.noteEffectEscape();
            self.markTruth(node.data.assert_stmt.cond);
            try specializeTruthy(self, try walkExpr(self, node.data.assert_stmt.cond, scope), node.line, node.col);
            if (node.data.assert_stmt.msg) |m| _ = try walkExpr(self, m, scope);
            return null;
        },
        .del_stmt => return walkDelStmt(self, node, scope),
        .import_stmt, .break_stmt, .continue_stmt, .pass_stmt, .global_stmt, .nonlocal_stmt => return null,
        .tuple_unpack => {
            const r = try walkTupleUnpackStmt(self, node, scope);
            const in_mod = self.cur_body.len == 0 or self.cur_body.ptr == self.program_top.ptr;
            for (node.data.tuple_unpack.targets) |t| {
                try self.noteBinding(node, t);
                if (in_mod or @import("types_resolve/stmt_assign.zig").declaredGlobal(self, self.cur_body, t)) {
                    try self.noteGlobalWrite(t);
                }
            }
            return r;
        },
        .function_def => return walkNestedDefStmt(self, node, scope),
        .class_def => return null, // methods specialized on demand
        .try_stmt => return walkTryStmt(self, node, scope),
        .raise_stmt => {
            if (node.data.raise_stmt.value) |v| _ = walkExpr(self, v, scope) catch {};
            if (node.data.raise_stmt.cause) |c| _ = walkExpr(self, c, scope) catch {};
            return null;
        },
        .match_stmt => return walkMatchStmt(self, node, scope),
        .with_stmt => return walkWithStmt(self, node, scope),
        else => {
            _ = try walkExpr(self, node, scope);
            return null;
        },
    }
}

pub fn walkExpr(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!*Type {
    if (self.nt_undo.count() > 0) dcmod.ntUndo(self, node, scope);
    var t = try walkExprInner(self, node, scope);
    // Settled: a method of a value of any type gives a value of any type
    // (`x.split(".")` with `x` dynamic or None, dispatched when it runs).
    if (self.unknown_dynamic and t.kind == .unknown and node.kind == .call and node.data.call.callee.kind == .member) {
        const rt_id = node.data.call.callee.data.member.target.type_id;
        if (rt_id != 0) {
            const rt = self.store.types.items[rt_id - 1];
            const dynish = rt.kind == .dynamic or rt.kind == .unknown or
                (rt.kind == .optional and rt.elem != null and (rt.elem.?.kind == .dynamic or rt.elem.?.kind == .unknown));
            if (dynish) t = try self.store.mkDynamic();
        }
    }
    node.type_id = self.tid(t);
    if (node.uid != 0 and ((self.widen_seeds.count() != 0 and self.widen_seeds.contains(Monomorphizer.nodeKey(node))) or
        (self.found_seeds.count() != 0 and self.found_seeds.contains(Monomorphizer.nodeKey(node)))))
    {
        try @import("types_resolve/stmt_assign.zig").shareIntoDynamic(self, node, scope);
        return self.store.types.items[node.type_id - 1];
    }
    return t;
}

pub fn walkExprInner(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!*Type {
    switch (node.kind) {
        .int_literal => {
            const info = types.intTypeForValue(node.data.int_literal.value);
            return self.store.mkInt(info.bits, info.signed);
        },
        .float_literal => return self.store.mkFloat(64),
        .string_literal => return if (node.data.string_literal.is_bytes) self.store.mkBytes() else self.store.mkString(),
        .bool_literal => return self.store.mkBool(),
        .identifier => return walkIdentifierExpr(self, node, scope),
        .binary_op => {
            const t = try walkBinaryOpExpr(self, node, scope);
            // `args + (_noop,)` made dynamic: a function inside a dynamic
            // value is called through the table of dynamic entry points.
            if (t.kind == .dynamic and node.kind == .binary_op) {
                if (holdsFunction(self, node.data.binary_op.left)) try @import("types_resolve/function_values.zig").markFnBoxedNode(self, node.data.binary_op.left);
                if (holdsFunction(self, node.data.binary_op.right)) try @import("types_resolve/function_values.zig").markFnBoxedNode(self, node.data.binary_op.right);
            }
            return t;
        },
        .unary_op => return walkUnaryOpExpr(self, node, scope),
        .list => return walkListExpr(self, node, scope),
        .star_expr => {
            // `*iterable` in a collection literal yields the element type.
            const t = try walkExpr(self, node.data.star_expr.value, scope);
            return iterElemMono(self, t);
        },
        .none_literal => return self.store.mkNone(),
        .ellipsis_literal => return self.store.mkEllipsis(),
        .index => return walkIndexExpr(self, node, scope),
        .slice => return walkSliceExpr(self, node, scope),
        .tuple => {
            const elems = node.data.tuple.elements;
            var tys = try self.arena.alloc(*Type, elems.len);
            for (elems, 0..) |e, i| tys[i] = try walkExpr(self, e, scope);
            // A class held in a tuple (`return complex, (c.real, c.imag)`)
            // is the class object, a value (a `for` over the literal keeps
            // the classes).
            if (self.for_iter_tuple != node) for (tys) |*t| {
                if (t.*.kind == .instance and t.*.is_class_ref) t.* = try self.store.mkDynamic();
            };
            // `((a, b), (c,), (d, e, f))`: inner tuples of different lengths
            // whose items share one type are variable-length tuples
            // (`tuple([...])`), so the outer one is homogeneous and can be
            // iterated.
            if (elems.len >= 2) blk: {
                var common: ?*Type = null;
                var lens_differ = false;
                for (elems, 0..) |e, i| {
                    if (e.kind != .tuple or tys[i].kind != .tuple or tys[i].tuple_elems.len == 0) break :blk;
                    if (tys[i].tuple_elems.len != tys[0].tuple_elems.len) lens_differ = true;
                    for (tys[i].tuple_elems) |it| {
                        if (common) |c| {
                            if (!c.eql(it)) break :blk;
                        } else common = it;
                    }
                }
                if (!lens_differ) break :blk;
                for (elems, 0..) |e, i| {
                    const lst = try self.arena.create(Node);
                    lst.* = .{ .kind = .list, .line = e.line, .col = e.col, .file = e.file, .data = .{ .list = .{ .elements = e.data.tuple.elements } } };
                    const callee = try self.arena.create(Node);
                    callee.* = .{ .kind = .identifier, .line = e.line, .col = e.col, .file = e.file, .data = .{ .identifier = .{ .name = "tuple" } } };
                    const args = try self.arena.alloc(*Node, 1);
                    args[0] = lst;
                    e.kind = .call;
                    e.data = .{ .call = .{ .callee = callee, .args = args } };
                    tys[i] = try walkExpr(self, e, scope);
                }
            }
            return self.store.mkTuple(tys);
        },
        .dict => return walkDictExpr(self, node, scope),
        .set => return walkSetExpr(self, node, scope),
        .list_comp, .set_comp => return walkListCompExpr(self, node, scope),
        .dict_comp => return walkDictCompExpr(self, node, scope),
        .member => {
            const t = try walkMemberExpr(self, node, scope);
            // `if obj.attr is not None:`: inside, the field's content.
            if (t.kind == .optional and t.elem != null and self.narrowed_members.count() != 0 and node.data.member.target.kind == .identifier) {
                const key = try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ node.data.member.target.data.identifier.name, node.data.member.name });
                if (self.narrowed_members.contains(key)) return t.elem.?;
            }
            return t;
        },
        .lambda_expr => return walkLambdaExpr(self, node, scope),
        .call => return walkCallExpr(self, node, scope),
        .yield_expr => return walkYieldExpr(self, node, scope),
        .if_expr => return walkIfExpr(self, node, scope),
        .walrus_expr => {
            const we = node.data.walrus_expr;
            const vt = try walkExpr(self, we.value, scope);
            var ts = scope;
            while (ts.comp and ts.parent != null) ts = ts.parent.?;
            // A binding like an assignment's: declared with the type the
            // variable holds over the whole specialization, read as what was
            // just given to it. (A name already bound keeps its declaration.)
            // Its value is the variable's (what the generator gives back).
            const decl = if (ts.vars.contains(we.name)) (self.decl_nodes.get(we.name) orelse node) else node;
            const declared = self.varHint(we.name, decl);
            if (declared) |d| _ = @import("types_resolve/type_rules.zig").bindHoles(vt, d);
            const sa = @import("types_resolve/stmt_assign.zig");
            const bound = if (declared) |d| (if (sa.flowRefines(d, vt)) vt else d) else vt;
            try ts.vars.put(we.name, .{ .ty = bound });
            try self.decl_nodes.put(we.name, decl);
            try self.noteVarType(we.name, vt);
            return bound;
        },
        .chained_cmp => {
            const cc = node.data.chained_cmp;
            for (cc.operands) |op| _ = try walkExpr(self, op, scope);
            // Each link is a comparison of its own (an object's dunder, the
            // reflected one: `200 <= self <= 299` in an `IntEnum`).
            const links = self.chain_links.get(node) orelse blk: {
                const ls = try self.arena.alloc(*Node, cc.ops.len);
                for (cc.ops, 0..) |op, i| {
                    ls[i] = try self.arena.create(Node);
                    ls[i].* = .{ .kind = .binary_op, .line = node.line, .col = node.col, .file = node.file, .data = .{ .binary_op = .{ .op = op, .left = cc.operands[i], .right = cc.operands[i + 1] } } };
                }
                try self.chain_links.put(self.arena, node, ls);
                break :blk ls;
            };
            for (links) |l| _ = try walkExpr(self, l, scope);
            return self.store.mkBool();
        },
        .fstring => {
            for (node.data.fstring.parts) |p| {
                const pt = try walkExpr(self, p, scope);
                try @import("types_resolve/expr_calls.zig").needFormat(self, pt, p.line, p.col);
                if (p.format_spec_node) |sn| _ = try walkExpr(self, sn, scope);
            }
            return self.store.mkString();
        },
        else => return self.store.mkUnknown(),
    }
}

// ── Re-exported from the parts in `types_resolve/` ──
// stmt_assign.zig
pub const walkAssignStmt = @import("types_resolve/stmt_assign.zig").walkAssignStmt;
pub const walkAugAssignStmt = @import("types_resolve/stmt_assign.zig").walkAugAssignStmt;
pub const walkTupleUnpackStmt = @import("types_resolve/stmt_assign.zig").walkTupleUnpackStmt;
pub const walkDelStmt = @import("types_resolve/stmt_assign.zig").walkDelStmt;
pub const objItemAugAssign = @import("types_resolve/stmt_assign.zig").objItemAugAssign;
// stmt_control.zig
pub const walkReturnStmt = @import("types_resolve/stmt_control.zig").walkReturnStmt;
pub const walkIfStmt = @import("types_resolve/stmt_control.zig").walkIfStmt;
pub const walkWhileStmt = @import("types_resolve/stmt_control.zig").walkWhileStmt;
pub const walkForStmt = @import("types_resolve/stmt_control.zig").walkForStmt;
pub const walkNestedDefStmt = @import("types_resolve/stmt_control.zig").walkNestedDefStmt;
pub const walkTryStmt = @import("types_resolve/stmt_control.zig").walkTryStmt;
pub const walkMatchStmt = @import("types_resolve/stmt_control.zig").walkMatchStmt;
pub const walkWithStmt = @import("types_resolve/stmt_control.zig").walkWithStmt;
pub const walkDictIterFor = @import("types_resolve/stmt_control.zig").walkDictIterFor;
pub const mergeRet = @import("types_resolve/stmt_control.zig").mergeRet;
// expr_operators.zig
pub const walkBinaryOpExpr = @import("types_resolve/expr_operators.zig").walkBinaryOpExpr;
pub const walkUnaryOpExpr = @import("types_resolve/expr_operators.zig").walkUnaryOpExpr;
pub const walkIfExpr = @import("types_resolve/expr_operators.zig").walkIfExpr;
pub const numericDunder = @import("types_resolve/expr_operators.zig").numericDunder;
pub const comparisonDunder = @import("types_resolve/expr_operators.zig").comparisonDunder;
pub const reflectedDunder = @import("types_resolve/expr_operators.zig").reflectedDunder;
pub const binOpSymbol = @import("types_resolve/expr_operators.zig").binOpSymbol;
pub const pyTypeName = @import("types_resolve/expr_operators.zig").pyTypeName;
pub const constIntOf = @import("types_resolve/expr_operators.zig").constIntOf;
pub const anyScalar = @import("types_resolve/expr_operators.zig").anyScalar;
// expr_containers.zig
pub const walkListExpr = @import("types_resolve/expr_containers.zig").walkListExpr;
pub const walkIndexExpr = @import("types_resolve/expr_containers.zig").walkIndexExpr;
pub const walkSliceExpr = @import("types_resolve/expr_containers.zig").walkSliceExpr;
pub const walkDictExpr = @import("types_resolve/expr_containers.zig").walkDictExpr;
pub const walkSetExpr = @import("types_resolve/expr_containers.zig").walkSetExpr;
pub const walkListCompExpr = @import("types_resolve/expr_containers.zig").walkListCompExpr;
pub const walkDictCompExpr = @import("types_resolve/expr_containers.zig").walkDictCompExpr;
pub const iterOver = @import("types_resolve/expr_containers.zig").iterOver;
pub const iterElemMono = @import("types_resolve/expr_containers.zig").iterElemMono;
pub const iterObjElem = @import("types_resolve/expr_containers.zig").iterObjElem;
// expr_names_members.zig
pub const walkIdentifierExpr = @import("types_resolve/expr_names_members.zig").walkIdentifierExpr;
pub const walkMemberExpr = @import("types_resolve/expr_names_members.zig").walkMemberExpr;
pub const walkLambdaExpr = @import("types_resolve/expr_names_members.zig").walkLambdaExpr;
pub const walkYieldExpr = @import("types_resolve/expr_names_members.zig").walkYieldExpr;
pub const classVarType = @import("types_resolve/expr_names_members.zig").classVarType;
pub const classVarMap = @import("types_resolve/expr_names_members.zig").classVarMap;
pub const optPayload = @import("types_resolve/expr_names_members.zig").optPayload;
pub const unwrapOptNode = @import("types_resolve/expr_names_members.zig").unwrapOptNode;
pub const optArgMsg = @import("types_resolve/expr_names_members.zig").optArgMsg;
// expr_calls.zig
pub const walkCallExpr = @import("types_resolve/expr_calls.zig").walkCallExpr;
pub const methodArgTypes = @import("types_resolve/expr_calls.zig").methodArgTypes;
pub const methodRetFor = @import("types_resolve/expr_calls.zig").methodRetFor;
pub const methodRet = @import("types_resolve/expr_calls.zig").methodRet;
pub const stringMethodReturn = @import("types_resolve/expr_calls.zig").stringMethodReturn;
pub const resolveClosureCall = @import("types_resolve/expr_calls.zig").resolveClosureCall;
pub const settleClosure = @import("types_resolve/expr_calls.zig").settleClosure;
pub const isSuperCall = @import("types_resolve/expr_calls.zig").isSuperCall;
pub const hasOptionalParams = @import("types_resolve/expr_calls.zig").hasOptionalParams;
pub const hasVariadicParams = @import("types_resolve/expr_calls.zig").hasVariadicParams;
pub const buildVariadicArgTypes = @import("types_resolve/expr_calls.zig").buildVariadicArgTypes;
pub const specializeTruthy = @import("types_resolve/expr_calls.zig").specializeTruthy;
pub const exposeToC = @import("types_resolve/expr_calls.zig").exposeToC;
pub const dynObjMethod = @import("types_resolve/expr_calls.zig").dynObjMethod;
pub const methodArityFits = @import("types_resolve/expr_calls.zig").methodArityFits;
pub const methodCallFits = @import("types_resolve/expr_calls.zig").methodCallFits;
pub const specializeNamedKey = @import("types_resolve/expr_calls.zig").specializeNamedKey;
pub const ParamCtx = @import("types_resolve/expr_calls.zig").ParamCtx;
pub const ArrCtx = @import("types_resolve/expr_calls.zig").ArrCtx;
// empty_literals.zig
pub const isUnresolvedNone = @import("types_resolve/empty_literals.zig").isUnresolvedNone;
pub const isEmptyCollLiteral = @import("types_resolve/empty_literals.zig").isEmptyCollLiteral;
pub const declAnnotated = @import("types_resolve/empty_literals.zig").declAnnotated;
pub const widenElemFromAppend = @import("types_resolve/empty_literals.zig").widenElemFromAppend;
pub const valueAdoptsAnnotation = @import("types_resolve/empty_literals.zig").valueAdoptsAnnotation;
pub const adoptsDeclType = @import("types_resolve/empty_literals.zig").adoptsDeclType;
// type_rules.zig
pub const widensToOptional = @import("types_resolve/type_rules.zig").widensToOptional;
pub const fieldConflict = @import("types_resolve/type_rules.zig").fieldConflict;
pub const typeHasHole = @import("types_resolve/type_rules.zig").typeHasHole;
pub const quietType = @import("types_resolve/type_rules.zig").quietType;
pub const priorType = @import("types_resolve/type_rules.zig").priorType;
pub const unpackedType = @import("types_resolve/type_rules.zig").unpackedType;
pub const dynifyType = @import("types_resolve/type_rules.zig").dynifyType;
pub const dynifyNode = @import("types_resolve/type_rules.zig").dynifyNode;
pub const dynifyElements = @import("types_resolve/type_rules.zig").dynifyElements;
pub const isTopStmt = @import("types_resolve/type_rules.zig").isTopStmt;
// narrowing.zig
pub const dynNarrowType = @import("types_resolve/narrowing.zig").dynNarrowType;
pub const OptSaved = @import("types_resolve/narrowing.zig").OptSaved;
pub const narrowOptIn = @import("types_resolve/narrowing.zig").narrowOptIn;
pub const restoreOpt = @import("types_resolve/narrowing.zig").restoreOpt;
pub const narrowNoneAfterIf = @import("types_resolve/narrowing.zig").narrowNoneAfterIf;
pub const monoNoneTest = @import("types_resolve/narrowing.zig").monoNoneTest;
pub const blockExits = @import("types_resolve/narrowing.zig").blockExits;
// function_values.zig
pub const FnCollect = @import("types_resolve/function_values.zig").FnCollect;
pub const fnNameOf = @import("types_resolve/function_values.zig").fnNameOf;
pub const markFnValue = @import("types_resolve/function_values.zig").markFnValue;
pub const callTakesFnValues = @import("types_resolve/function_values.zig").callTakesFnValues;
pub const collectIn = @import("types_resolve/function_values.zig").collectIn;
pub const collectFnValues = @import("types_resolve/function_values.zig").collectFnValues;
pub const fnArityOk = @import("types_resolve/function_values.zig").fnArityOk;
pub const fnFlowOf = @import("types_resolve/function_values.zig").fnFlowOf;
pub const recordFnFlow = @import("types_resolve/function_values.zig").recordFnFlow;
pub const recordAttrFlow = @import("types_resolve/function_values.zig").recordAttrFlow;
pub const callFuncValue = @import("types_resolve/function_values.zig").callFuncValue;
pub const callbackParamType = @import("types_resolve/function_values.zig").callbackParamType;
pub const specializeCallbacks = @import("types_resolve/function_values.zig").specializeCallbacks;

/// A function named as a value in a tuple or list display (`(f, g)`).
fn holdsFunction(self: *Monomorphizer, n: *Node) bool {
    const elems = switch (n.kind) {
        .tuple => n.data.tuple.elements,
        .list => n.data.list.elements,
        .identifier => return self.funcs.contains(n.data.identifier.name),
        else => return false,
    };
    for (elems) |e| if (holdsFunction(self, e)) return true;
    return false;
}
