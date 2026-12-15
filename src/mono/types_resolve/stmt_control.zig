//! Types through `if`, `while`, `for`, `return`, `try`, `match`, `with` and
//! nested `def`; the variables a `for` binds.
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
const walkAugAssignStmt = @import("stmt_assign.zig").walkAugAssignStmt;
const walkDelStmt = @import("stmt_assign.zig").walkDelStmt;
const walkTupleUnpackStmt = @import("stmt_assign.zig").walkTupleUnpackStmt;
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

/// `.return_stmt` in `walkStmt`.
pub fn walkReturnStmt(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!?*Type {
    const r = node.data.return_stmt;
    if (r.value) |v| {
        const rt = try walkExpr(self, v, scope);
        node.type_id = self.tid(rt);
        return rt;
    }
    return try self.store.mkVoid();
}


/// `.if_stmt` in `walkStmt`.
pub fn walkIfStmt(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!?*Type {
    const s = node.data.if_stmt;
    self.markTruth(s.cond);
    const ct = try walkExpr(self, s.cond, scope);
    try specializeTruthy(self, ct, node.line, node.col);
    // `if y is None:` sobre un parámetro que el tipo ya decide: la
    // rama muerta no se recorre (no tiene por qué tener tipo).
    var live = static_none.decide(s.cond, self.cur_body, ParamCtx{ .m = self, .scope = scope }, ParamCtx.ty);
    // An entry in the wildcard dynamic-import table (`__zy_import_one`) for a
    // lazy-only module whose import was never reached: keep it inactive until
    // reached code actually imports that module.
    if (live == null and s.then_body.len > 0 and s.else_body == null) {
        if (Monomorphizer.blockMarker(s.then_body[0], "\x00import_active:")) |pfx| {
            if (!(self.block_active.get(pfx) orelse true)) live = false;
        }
    }
    s.cond.decided = live;
    node.ends_block = false;
    // Python has no block scoping: variables assigned inside the
    // branches are visible in the enclosing scope, so walk the
    // bodies in `scope` directly rather than child scopes.
    var ret: ?*Type = null;
    // `if isinstance(v, C):` con `v` dinámico: dentro de la rama es
    // un `C` (el codegen desenvuelve el valor igual).
    var nar_owner: ?*Scope = null;
    var nar_saved: VarInfo = undefined;
    const nar = static_none.dynIsinstance(s.cond);
    if (nar) |n| if (!static_none.bodyAssigns(s.then_body, n.name)) if (scope.owner(n.name)) |ow| {
        const vi = ow.vars.get(n.name).?;
        if (vi.ty.kind == .dynamic) if (try dynNarrowType(self, n.cls)) |nt| {
            nar_owner = ow;
            nar_saved = vi;
            var nvi = vi;
            nvi.ty = nt;
            try ow.vars.put(n.name, nvi);
        };
    };
    // `if v is not None:` con `v` opcional: dentro de la rama es su
    // contenido (codegen: `narrowNonNone`); en el `else` de un
    // `if v is None:`, igual.
    const none_t = monoNoneTest(s.cond);
    const mem_t = memberNoneTest(self, s.cond);
    // The live branch of a decided `if` ends in dead code (an inner `if`
    // decided the same way that always leaves): so does this one.
    var live_dead = false;
    if (live != false) {
        const sv = try narrowOptIn(scope, none_t, false);
        const mk = try narrowMember(self, mem_t, false, s.then_body);
        defer if (mk) |k| {
            _ = self.narrowed_members.remove(k);
        };
        const nmark = self.narrow_log.items.len;
        for (s.then_body) |st| {
            if (try walkStmt(self, st, scope)) |rt| ret = try mergeRet(self, ret, rt);
            if (self.takeDead()) {
                if (live == true) live_dead = true;
                break;
            }
        }
        // (What an inner `if` narrowed holds only inside this branch.)
        try self.undoNarrows(nmark, scope);
        try restoreOpt(scope, sv);
    }
    if (nar_owner) |ow| try ow.vars.put(nar.?.name, nar_saved);
    if (s.else_body) |eb| if (live != true) {
        const sv = try narrowOptIn(scope, none_t, true);
        const mk = try narrowMember(self, mem_t, true, eb);
        defer if (mk) |k| {
            _ = self.narrowed_members.remove(k);
        };
        const nmark = self.narrow_log.items.len;
        for (eb) |st| {
            if (try walkStmt(self, st, scope)) |rt| ret = try mergeRet(self, ret, rt);
            if (self.takeDead()) {
                if (live == false) live_dead = true;
                break;
            }
        }
        try self.undoNarrows(nmark, scope);
        try restoreOpt(scope, sv);
    };
    // La rama viva sale siempre: lo que sigue en el bloque no se ejecuta.
    if (live) |l| {
        const lb: []const *Node = if (l) s.then_body else (s.else_body orelse &.{});
        if (static_none.alwaysExits(lb) or live_dead) {
            narrowNoneAfterIf(self, s, scope) catch {};
            self.dead_after = true;
            node.ends_block = true;
            return ret;
        }
    }
    // `if x is None: return ...` y la rama se va: a partir de aquí el
    // nombre ya no puede ser `None`, así que deja de ser opcional. Sin
    // esto, `return x` al final devolvía `?T` y quien lo recibía no
    // podía usarlo sin desenvolverlo —que es justo lo que la
    // comprobación acaba de hacer.
    try narrowNoneAfterIf(self, s, scope);
    // Any variable written conditionally in either branch may have merged
    // paths: drop branch-local flow facts (non_neg / unsigned_bits).
    clearFlowAttrsInBody(s.then_body, scope);
    if (s.else_body) |eb| clearFlowAttrsInBody(eb, scope);
    return ret;
}

fn clearFlowAttrsInBody(body: []const *Node, scope: *Scope) void {
    const W = struct {
        scope: *Scope,
        fn clear(w: *@This(), nm: []const u8) void {
            const owner = w.scope.owner(nm) orelse return;
            if (owner.vars.getPtr(nm)) |vp| {
                vp.non_neg = false;
                vp.unsigned_bits = 0;
            }
        }
        fn visit(w: *@This(), n: *Node) void {
            switch (n.kind) {
                .function_def, .class_def, .lambda_expr => return,
                .assign => if (n.data.assign.target_node == null) w.clear(n.data.assign.target),
                .aug_assign => if (n.data.aug_assign.target_node == null) w.clear(n.data.aug_assign.target),
                .tuple_unpack => for (n.data.tuple_unpack.targets) |t| w.clear(t),
                else => {},
            }
            ast.forEachChild(n, w, visit);
        }
    };
    var w = W{ .scope = scope };
    for (body) |st| w.visit(@constCast(st));
}


const MemberNone = struct { key: []const u8, attr: []const u8, true_means_none: bool };

/// `obj.attr is None` / `is not None` (also `not ...`): the key `"obj.attr"`.
fn memberNoneTest(self: *Monomorphizer, cond: *Node) ?MemberNone {
    if (cond.kind == .unary_op and cond.data.unary_op.op == .not) {
        var inner = memberNoneTest(self, cond.data.unary_op.operand) orelse return null;
        inner.true_means_none = !inner.true_means_none;
        return inner;
    }
    if (cond.kind != .binary_op) return null;
    const b = cond.data.binary_op;
    if (b.op != .is and b.op != .is_not) return null;
    const mem = if (b.right.kind == .none_literal) b.left else if (b.left.kind == .none_literal) b.right else return null;
    if (mem.kind != .member or mem.data.member.target.kind != .identifier) return null;
    const key = std.fmt.allocPrint(self.arena, "{s}.{s}", .{ mem.data.member.target.data.identifier.name, mem.data.member.name }) catch return null;
    return .{ .key = key, .attr = mem.data.member.name, .true_means_none = b.op == .is };
}

/// Marks the field as not None for the branch, unless the branch assigns
/// it (or rebinds the object). Returns the key to unmark afterwards.
fn narrowMember(self: *Monomorphizer, t: ?MemberNone, in_else: bool, body: []*Node) MonoError!?[]const u8 {
    const m = t orelse return null;
    if (m.true_means_none != in_else) return null;
    if (self.narrowed_members.contains(m.key)) return null;
    const dot = std.mem.indexOfScalar(u8, m.key, '.').?;
    if (static_none.bodyAssigns(body, m.key[0..dot]) or assignsAttr(body, m.attr)) return null;
    try self.narrowed_members.put(self.arena, m.key, {});
    return m.key;
}

fn assignsAttr(body: []*Node, attr: []const u8) bool {
    const W = struct {
        attr: []const u8,
        found: bool = false,
        fn go(w: *@This(), n: *Node) void {
            if (w.found) return;
            if (n.kind == .assign) if (n.data.assign.target_node) |tn| {
                if (tn.kind == .member and std.mem.eql(u8, tn.data.member.name, w.attr)) w.found = true;
            };
            ast.forEachChild(n, w, go);
        }
    };
    var w = W{ .attr = attr };
    for (body) |n| W.go(&w, n);
    return w.found;
}

/// `.while_stmt` in `walkStmt`.
/// At the head of a loop, a variable its body assigns may hold what any
/// iteration left in it: its flow type is its declared one (the union of all
/// it holds, `var_hints`), not the narrower one of the assignment before the
/// loop.
fn joinAtLoopHead(self: *Monomorphizer, body: []const *Node, scope: *Scope) MonoError!void {
    const W = struct {
        m: *Monomorphizer,
        scope: *Scope,
        fn name(w: *@This(), nm: []const u8) void {
            const owner = w.scope.owner(nm) orelse return;
            if (owner.vars.getPtr(nm)) |vp| {
                vp.non_neg = false;
                vp.unsigned_bits = 0;
            }
            const decl = w.m.decl_nodes.get(nm) orelse return;
            const h = w.m.varHint(nm, decl) orelse return;
            owner.vars.put(nm, .{ .ty = h }) catch {};
        }
        fn visit(w: *@This(), n: *Node) void {
            switch (n.kind) {
                .function_def, .class_def, .lambda_expr => return,
                .assign => if (n.data.assign.target_node == null) w.name(n.data.assign.target),
                .aug_assign => if (n.data.aug_assign.target_node == null) w.name(n.data.aug_assign.target),
                .tuple_unpack => for (n.data.tuple_unpack.targets) |t| w.name(t),
                else => {},
            }
            ast.forEachChild(n, w, visit);
        }
    };
    var w = W{ .m = self, .scope = scope };
    for (body) |st| w.visit(@constCast(st));
}

pub fn walkWhileStmt(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!?*Type {
    const s = node.data.while_stmt;
    try joinAtLoopHead(self, s.body, scope);
    self.markTruth(s.cond);
    const ct = try walkExpr(self, s.cond, scope);
    try specializeTruthy(self, ct, node.line, node.col);
    // No block scoping (see if_stmt): walk the body in `scope`.
    var ret: ?*Type = null;
    const nmark = self.narrow_log.items.len;
    for (s.body) |st| {
        if (try walkStmt(self, st, scope)) |rt| ret = try mergeRet(self, ret, rt); if (self.takeDead()) break;
    }
    // (The body may not run at all.)
    try self.undoNarrows(nmark, scope);
    if (s.orelse_body) |ob| {
        for (ob) |st| {
            if (try walkStmt(self, st, scope)) |rt| ret = try mergeRet(self, ret, rt); if (self.takeDead()) break;
        }
    }
    return ret;
}


/// `.for_stmt` in `walkStmt`.
pub fn walkForStmt(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!?*Type {
    const s = &node.data.for_stmt;
    // `for ... in dict.items()/.keys()/.values()`.
    if (try walkDictIterFor(self, s.*, scope)) |ret| return ret;
    // (`for cls in (A, B)`: the classes stay the classes, one pass each.)
    // `for i, x in enumerate(obj)` with `obj`'s `__iter__` a generator:
    // that generator (`obj.__iter__()`), stepped with the loop below.
    var enum_gen: ?*Type = null;
    // (Not a loop with a `yield` in it: a generator's state machine keeps
    // its iterator in a field of the iterable's own type.)
    const has_yield = blk: {
        const Y = struct {
            found: bool = false,
            fn go(y: *@This(), n: *Node) void {
                if (y.found) return;
                if (n.kind == .yield_expr) {
                    y.found = true;
                    return;
                }
                if (n.kind == .function_def or n.kind == .lambda_expr or n.kind == .class_def) return;
                ast.forEachChild(n, y, go);
            }
        };
        var y = Y{};
        for (s.body) |st| Y.go(&y, st);
        break :blk y.found;
    };
    if (s.iter.kind == .call and !has_yield) {
        const ec = s.iter.data.call;
        if (ec.callee.kind == .identifier and std.mem.eql(u8, ec.callee.data.identifier.name, "enumerate") and
            ec.args.len >= 1 and ec.star_args == null and scope.lookup("enumerate") == null and !self.funcs.contains("enumerate"))
        {
            const at = try walkExpr(self, ec.args[0], scope);
            if (at.kind == .instance and !at.is_class_ref and self.classes.contains(at.class_name) and classes.classMethod(self, at.class_name, "__iter__") != null and
                classes.classMethod(self, at.class_name, "__next__") == null)
            {
                const im = classes.classMethod(self, at.class_name, "__iter__").?;
                if (im.data.function_def.is_generator) {
                    const arg = ec.args[0];
                    const mem = try self.arena.create(Node);
                    mem.* = .{ .kind = .member, .line = arg.line, .col = arg.col, .file = arg.file, .data = .{ .member = .{ .target = arg, .name = "__iter__" } } };
                    const call = try self.arena.create(Node);
                    call.* = .{ .kind = .call, .line = arg.line, .col = arg.col, .file = arg.file, .data = .{ .call = .{ .callee = mem, .args = &.{} } } };
                    s.iter.data.call.args[0] = call;
                }
            }
            const at2 = try walkExpr(self, s.iter.data.call.args[0], scope);
            if (at2.kind == .generator and at2.gen_id != @import("../../types.zig").TypeStore.iter_gen_id) enum_gen = at2;
        }
    }
    const saved_fit = self.for_iter_tuple;
    self.for_iter_tuple = s.iter;
    var it = walkExpr(self, s.iter, scope) catch |e| {
        self.for_iter_tuple = saved_fit;
        return e;
    };
    self.for_iter_tuple = saved_fit;
    // `for i, x in enumerate(g)` over a generator (or an object whose
    // `__iter__` is one, a file's lines...): stepped with it, not gathered
    // first (an endless one, `enumerate(count())` left by `break`), a
    // generator of the pairs (codegen `__zy_enumerate_lazy`).
    if (it.kind == .list and it.elem != null and s.iter.kind == .call) {
        const ec = s.iter.data.call;
        if (ec.callee.kind == .identifier and std.mem.eql(u8, ec.callee.data.identifier.name, "enumerate") and
            ec.args.len >= 1 and ec.star_args == null and scope.lookup("enumerate") == null and !self.funcs.contains("enumerate"))
        {
            if (enum_gen) |g| {
                const lazy = try self.store.mkGenerator(it.elem.?, g.gen_id);
                s.iter.type_id = self.tid(lazy);
                // (The generator itself, not gathered into a list.)
                ec.args[0].type_id = self.tid(g);
                it = lazy;
            }
        }
    }
    // `for x in opcional`: el contenido (o el TypeError de Python).
    if (optPayload(it)) |_| it = try unwrapOptNode(self, &node.data.for_stmt.iter, it, "'NoneType' object is not iterable", false);
    if (try @import("expr_containers.zig").structTimeTuple(self, &node.data.for_stmt.iter, it, scope)) |t| it = t;
    // `for x in 5`: the value, then Python's TypeError (catchable: a call
    // that raises, `notIterableError`).
    if (try @import("expr_containers.zig").notIterableError(self, node.data.for_stmt.iter, it, scope, "'{s}' object is not iterable")) |t| it = t;
    // `for x in None` (a value that is always None here): the TypeError of
    // Python when it runs (codegen), and the body is never reached.
    if (it.kind == .none) return null;
    // An iterator object of the program (its class has `__next__`): a
    // generator's `for` steps it by name when it runs (codegen
    // `iterObjLazy`), its `__next__` of no fixed receiver.
    if (it.kind == .instance and !it.is_class_ref and self.classes.contains(it.class_name) and classes.classMethod(self, it.class_name, "__next__") != null) {
        try self.bound_names.put(self.arena, "__next__", {});
        try @import("expr_calls.zig").dynDunder(self, "__next__", 0, node.line, node.col);
    }
    var elem: *Type = undefined;
    if (it.kind == .list or it.kind == .generator or it.kind == .set) {
        elem = it.elem orelse try self.store.mkUnknown();
    } else if (it.kind == .dict) {
        elem = it.key orelse try self.store.mkUnknown();
    } else if (it.kind == .string) {
        // Iterating a string yields 1-char strings (Python).
        elem = try self.store.mkString();
    } else if (it.kind == .range or it.kind == .bytes or it.kind == .bytearray) {
        // range / bytes / bytearray iteration yields ints.
        elem = try self.store.mkInt(64, true);
    } else if (it.kind == .dictview) {
        elem = it.ret.?;
    } else if (it.kind == .tuple) {
        // The name holds each item in turn: one type for all of them.
        elem = try tupleItemType(self, it);
    } else if (it.kind == .instance and std.mem.eql(u8, it.class_name, "__ZyFile")) {
        // `for línea in fh`: cada línea, con su salto, como en Python.
        elem = try self.store.mkString();
    } else if (it.kind == .instance and std.mem.eql(u8, it.class_name, "__ZyFileB")) {
        elem = try self.store.mkBytes();
    } else if (try arrmod.iterType(self.store, it)) |et| {
        elem = et;
    } else if (it.kind == .instance and classes.classMethod(self, it.class_name, "__iter__") != null) {
        // Iterator protocol: specialize __iter__ to learn the iterator
        // type, then __next__ on that iterator. The loop element type
        // is __next__'s return type (the user returns None to stop).
        const iter_m = classes.classMethod(self, it.class_name, "__iter__").?;
        // `__iter__` written as a generator (`yield`), or returning
        // something iterable that is not an iterator object (a list,
        // `iter(self.items)`): the loop runs over `obj.__iter__()`.
        // (Once: an iterable that is already `x.__iter__()`, rewritten by an
        // earlier walk, is not wrapped again, `x.__iter__().__iter__()`, at
        // every walk: what it gives is iterated as it is.)
        const rewritten = s.iter.kind == .call and s.iter.data.call.args.len == 0 and s.iter.data.call.callee.kind == .member and
            std.mem.eql(u8, s.iter.data.call.callee.data.member.name, "__iter__");
        if (!rewritten) {
            const gen = iter_m.data.function_def.is_generator;
            var other = false;
            if (!gen) {
                try classes.specializeMethod(self, it.class_name, iter_m, it, &[_]*Type{}, node.line, node.col);
                if (methodRetFor(self, it.class_name, "__iter__", &.{})) |rt| other = rt.kind != .instance and rt.kind != .unknown;
            }
            if (gen or other) {
                const mem = try self.arena.create(Node);
                mem.* = .{ .kind = .member, .line = s.iter.line, .col = s.iter.col, .file = s.iter.file, .data = .{ .member = .{ .target = s.iter, .name = "__iter__" } } };
                const call = try self.arena.create(Node);
                call.* = .{ .kind = .call, .line = s.iter.line, .col = s.iter.col, .file = s.iter.file, .data = .{ .call = .{ .callee = mem, .args = &.{} } } };
                node.data.for_stmt.iter = call;
                return walkStmt(self, node, scope);
            }
        }
        try classes.specializeMethod(self, it.class_name, iter_m, it, &[_]*Type{}, node.line, node.col);
        var iter_ty: *Type = it;
        for (self.methods.items) |mi| {
            if (std.mem.eql(u8, mi.class_name, it.class_name) and
                std.mem.eql(u8, mi.method_name, "__iter__"))
            {
                if (mi.ret.kind == .instance) iter_ty = mi.ret;
                break;
            }
        }
        elem = try self.store.mkUnknown();
        if (classes.classMethod(self, iter_ty.class_name, "__next__")) |next_m| {
            try classes.specializeMethod(self, iter_ty.class_name, next_m, iter_ty, &[_]*Type{}, node.line, node.col);
            for (self.methods.items) |mi| {
                if (std.mem.eql(u8, mi.class_name, iter_ty.class_name) and
                    std.mem.eql(u8, mi.method_name, "__next__"))
                {
                    elem = mi.ret;
                    break;
                }
            }
        } else {
            return self.fail("iterator class is missing __next__", s.iter.line, s.iter.col, MonoError.NotIterable);
        }
    } else if (it.kind == .unknown) {
        elem = try self.store.mkUnknown();
    } else if (it.kind == .dynamic) {
        elem = try self.store.mkDynamic();
    } else if (it.kind == .void and s.iter.kind == .call) {
        // A call that never returns here (its body fails first, on a value
        // that is always None in this program): the loop is never reached.
        elem = try self.store.mkDynamic();
    } else if (it.kind == .instance and self.classes.contains(it.class_name) and
        classes.classMethod(self, it.class_name, "__getitem__") == null)
    {
        // An object of a class with no `__iter__` (an abstract mixin's
        // `for x in self`): the TypeError of Python when it runs (codegen).
        return null;
    } else if (!(it.kind == .instance and self.classes.contains(it.class_name))) {
        // Something that does not iterate (`for x in 5`): Python's TypeError
        // when it runs (codegen).
        return null;
    } else if (self.classes.contains("_ZySeqIter")) {
        // An object with `__getitem__` and no `__iter__`: Python goes
        // through it by index until IndexError (`iter(obj)`).
        const callee = try self.arena.create(Node);
        callee.* = .{ .kind = .identifier, .line = s.iter.line, .col = s.iter.col, .file = s.iter.file, .data = .{ .identifier = .{ .name = "_ZySeqIter" } } };
        const args = try self.arena.alloc(*Node, 1);
        args[0] = s.iter;
        const call = try self.arena.create(Node);
        call.* = .{ .kind = .call, .line = s.iter.line, .col = s.iter.col, .file = s.iter.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
        node.data.for_stmt.iter = call;
        return walkStmt(self, node, scope);
    } else {
        return self.fail(try std.fmt.allocPrint(self.arena, "for loop requires an iterable list or generator (got {s})", .{@tagName(it.kind)}), s.iter.line, s.iter.col, MonoError.NotIterable);
    }
    // The body gives the loop variable values of other types too (the
    // previous pass found it wider than the items): the loop runs over a
    // hidden variable of the items' type, and the body starts by assigning
    // it to the name, which is then declared like any assignment.
    if (std.mem.indexOfScalar(u8, s.var_name, ',') == null and !std.mem.startsWith(u8, s.var_name, "__zy_lv")) {
        if (self.varHint(s.var_name, node)) |h| if (!h.eql(elem)) {
            // (Numbered, not named after the node's address: the same name
            // from one build to the next. The desugarer's are `__zy_lv<n>_<name>`.)
            self.lv_seq += 1;
            const hidden = try std.fmt.allocPrint(self.arena, "__zy_lv{d}", .{self.lv_seq});
            const id = try self.arena.create(Node);
            id.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = hidden } } };
            const asg = try self.arena.create(Node);
            asg.* = .{ .kind = .assign, .line = node.line, .col = node.col, .file = node.file, .data = .{ .assign = .{ .target = s.var_name, .value = id } } };
            const nb = try self.arena.alloc(*Node, s.body.len + 1);
            nb[0] = asg;
            @memcpy(nb[1..], s.body);
            s.body = nb;
            s.var_name = hidden;
        };
    }
    // No block scoping: the loop variable and any variables
    // assigned in the body escape into the enclosing scope (Python
    // semantics), so register them directly in `scope`.
    if (std.mem.startsWith(u8, s.var_name, "__zy_lv")) {
        try scope.vars.put(s.var_name, .{ .ty = elem });
    } else try @import("stmt_assign.zig").bindDeclared(self, scope, s.var_name, elem, node);
    try joinAtLoopHead(self, s.body, scope);
    var ret: ?*Type = null;
    const nmark = self.narrow_log.items.len;
    for (s.body) |st| {
        if (try walkStmt(self, st, scope)) |rt| ret = try mergeRet(self, ret, rt); if (self.takeDead()) break;
    }
    // (The body may not run at all.)
    try self.undoNarrows(nmark, scope);
    if (s.orelse_body) |ob| {
        for (ob) |st| {
            if (try walkStmt(self, st, scope)) |rt| ret = try mergeRet(self, ret, rt); if (self.takeDead()) break;
        }
    }
    return ret;
}


/// The names the nested `def` `def_node` reads that `body` (its function's)
/// binds only after it (not in `snap`, what the def sees when it is made),
/// each with its first binding there.
fn lateNames(self: *Monomorphizer, body: []const *Node, def_node: *Node, snap: *Scope) ![]const @import("../mod.zig").LateName {
    const LateName = @import("../mod.zig").LateName;
    // What the def reads.
    const R = struct {
        a: std.mem.Allocator,
        names: std.StringHashMapUnmanaged(void) = .empty,
        fn visit(r: *@This(), n: *Node) void {
            if (n.kind == .identifier) r.names.put(r.a, n.data.identifier.name, {}) catch {};
            ast.forEachChild(n, r, visit);
        }
    };
    var r = R{ .a = self.arena };
    for (def_node.data.function_def.body) |st| R.visit(&r, st);
    // The function's bindings of them after the def.
    const B = struct {
        a: std.mem.Allocator,
        reads: *std.StringHashMapUnmanaged(void),
        snap: *Scope,
        def_node: *Node,
        /// Past the def (in the order the body runs).
        after: bool = false,
        out: std.ArrayList(LateName) = .empty,
        fn visit(b: *@This(), n: *Node) void {
            if (n == b.def_node) b.after = true;
            switch (n.kind) {
                .function_def, .class_def, .lambda_expr => return,
                .assign => if (n.data.assign.target_node == null and b.after) {
                    const nm = n.data.assign.target;
                    if (b.reads.contains(nm) and b.snap.vars.get(nm) == null) {
                        const seen = for (b.out.items) |o| {
                            if (std.mem.eql(u8, o.name, nm)) break true;
                        } else false;
                        if (!seen) b.out.append(b.a, .{ .name = nm, .decl = n }) catch {};
                    }
                },
                else => {},
            }
            ast.forEachChild(n, b, visit);
        }
    };
    var b = B{ .a = self.arena, .reads = &r.names, .snap = snap, .def_node = def_node };
    for (body) |st| B.visit(&b, st);
    return b.out.items;
}

/// The names a `def` anywhere in `body` (under an `if`, a loop, a `try`
/// too) declares `nonlocal`: the function's variables that live in cells.
pub fn cellNames(self: *Monomorphizer, body: []const *Node) ![]const []const u8 {
    const C = struct {
        a: std.mem.Allocator,
        out: std.ArrayList([]const u8) = .empty,
        /// Where `n` is: a `def`'s body (its own `nonlocal`s) or around it.
        in_def: bool,
        fn visit(c: *@This(), n: *Node) void {
            switch (n.kind) {
                .nonlocal_stmt => if (c.in_def) for (n.data.nonlocal_stmt.names) |nm| {
                    const seen = for (c.out.items) |o| {
                        if (std.mem.eql(u8, o, nm)) break true;
                    } else false;
                    if (!seen) c.out.append(c.a, nm) catch {};
                },
                .function_def => if (!c.in_def) {
                    c.in_def = true;
                    defer c.in_def = false;
                    for (n.data.function_def.body) |st| visit(c, st);
                },
                .class_def, .lambda_expr => {},
                else => ast.forEachChild(n, c, visit),
            }
        }
    };
    var c = C{ .a = self.arena, .in_def = false };
    for (body) |st| C.visit(&c, st);
    return c.out.items;
}


/// The names a nested def sees where it is defined, as they are typed now
/// (`walkNestedDefStmt`); in its own body its name is itself (a recursive
/// call).
fn defSnapshot(self: *Monomorphizer, scope: *Scope, name: []const u8, clo: *Type) MonoError!*Scope {
    const snap = try self.arena.create(Scope);
    snap.* = .{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = null };
    var s: ?*Scope = scope;
    while (s) |sc| {
        if ((self.module_scope != null and sc == self.module_scope.?) or sc.is_mod_snap) snap.is_mod_snap = true;
        var vit = sc.vars.iterator();
        while (vit.next()) |e| {
            if (!snap.vars.contains(e.key_ptr.*)) {
                var vi = e.value_ptr.*;
                // A variable that holds a class (`kind` in `def maker(kind):
                // def make(): kind()`): the closure keeps the class object
                // (codegen `capturedType`).
                if (vi.ty.kind == .instance and vi.ty.is_class_ref) vi.ty = try self.store.mkDynamic();
                try snap.vars.put(e.key_ptr.*, vi);
            }
        }
        s = sc.parent;
    }
    try snap.vars.put(name, .{ .ty = clo });
    return snap;
}
/// Whether two snapshots give every name the same type.
fn sameSnapshot(a: *Scope, b: *Scope) bool {
    if (a.vars.count() != b.vars.count()) return false;
    var it = a.vars.iterator();
    while (it.next()) |e| {
        const o = b.vars.get(e.key_ptr.*) orelse return false;
        if (o.ty != e.value_ptr.ty and !o.ty.eql(e.value_ptr.ty)) return false;
    }
    return true;
}
/// The specializations of closure `id` made so far in this pass: made again
/// at its next call.
fn forgetClosureSpecs(self: *Monomorphizer, id: usize) MonoError!void {
    var gone = std.ArrayList([]const u8).empty;
    for (self.closure_specs.keys(), self.closure_specs.values()) |k, cs| if (cs.closure_id == id) try gone.append(self.arena, k);
    for (gone.items) |k| {
        _ = self.closure_specs.orderedRemove(k);
        _ = self.closure_owner.remove(k);
    }
}

/// `.function_def` in `walkStmt`.
/// A `def` of a name this body has declared already (`def f` in an `if`,
/// then `def f` after it; or an assignment, then a `def`): one variable, as in
/// Python, bound again here; it holds either function, a value of any type
/// when they differ. False when the name is not declared yet here.
fn bindAgain(self: *Monomorphizer, scope: *Scope, name: []const u8, clo: *Type, node: *Node) MonoError!bool {
    const prev_decl = self.decl_nodes.get(name) orelse return false;
    if (prev_decl == node) return false;
    const pv = scope.lookup(name) orelse return false;
    const held = if (pv.ty.eql(clo)) clo else (try instances.unifyClosures(self, pv.ty, clo)) orelse try self.store.mkDynamic();
    try self.noteBinding(node, name);
    try self.noteVarType(name, held);
    const declared = self.varHint(name, prev_decl) orelse held;
    if (scope.owner(name)) |ow| try ow.vars.put(name, .{ .ty = declared });
    return true;
}

pub fn walkNestedDefStmt(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!?*Type {
    // Nested `def` (a function defined inside another function/body).
    // Model it as a first-class closure value bound to its name in the
    // local scope. The body is specialized lazily when the closure is
    // called (see the closure-call branch in walkExprInner). We also
    // register it under a unique name in `self.funcs` so `specialize`
    // can find it, and record its captured free variables so codegen
    // can emit a capturing struct.
    const fd = node.data.function_def;
    // Its defaults are computed here, where the `def` runs, in this scope
    // (`end=self._end`: the bound method).
    for (fd.params) |p| if (p.default) |d| {
        _ = try walkExpr(self, d, scope);
    };
    // Build a closure type referencing this def node, with unknown
    // params/return resolved at the call site. We do NOT register the
    // nested def in `self.funcs` (that map is for top-level functions
    // and would risk name collisions); the closure type carries the
    // def node pointer directly so the call site can specialize it.
    // Reuse an existing closure type already attached to this node
    // (e.g. from a prior walk of the same specialization) so the call
    // site mutates the same type pointer the node references.
    // (`priorType`: also what an earlier walk of this body copy gave it.)
    if (@import("type_rules.zig").priorType(self, node)) |existing| {
        if (existing.kind == .closure) {
            // What it sees of the names around it is what they are now (a
            // dict filled since the earlier walk, `strategies[k] = ...`
            // before the `def`): the specializations made with what they
            // were are made again when it is called.
            const fresh = try defSnapshot(self, scope, fd.name, existing);
            if (existing.def_scope) |old_ptr| {
                const old: *Scope = @ptrCast(@alignCast(old_ptr));
                if (!sameSnapshot(old, fresh)) {
                    existing.def_scope = @ptrCast(fresh);
                    try forgetClosureSpecs(self, existing.closure_id);
                }
            } else existing.def_scope = @ptrCast(fresh);
            // A `def` binds its name like an assignment (the same name
            // bound to two functions is a variable of either).
            if (!try bindAgain(self, scope, fd.name, existing, node))
                try @import("stmt_assign.zig").bindDeclared(self, scope, fd.name, existing, node);
            const owner_m = if (self.cur_closure_key.len > 0) self.cur_closure_key else if (self.cur_mangled.len > 0) self.cur_mangled else if (self.cur_closure_def) |cd| (self.closure_owner_mangled.get(cd) orelse "") else "";
            if (owner_m.len > 0) try self.closure_owner_mangled.put(self.arena, node, owner_m);
            try self.noteClosureProduced(existing.closure_id);
            node.type_id = self.tid(existing);
            return null;
        }
    }
    const params = try self.arena.alloc(*Type, fd.params.len);
    for (params) |*p| p.* = try self.store.mkUnknown();
    const ret = try self.store.mkUnknown();
    const clo = try self.store.mkClosure(@ptrCast(node), params, ret);
    try self.noteClosureProduced(clo.closure_id);
    // Record the lexical definition environment so a call site can
    // resolve captured free variables (e.g. the enclosing function's
    // params). The call site outlives the defining function's stack
    // scope, so snapshot the visible variables into an arena-allocated
    // scope that persists for the whole compilation.
    const snap = try defSnapshot(self, scope, fd.name, clo);
    // (Its own: a `nonlocal` name is never the module's.)
    try self.closure_decls.put(self.arena, node, try self.decl_nodes.own.clone());
    try self.closure_outer_body.put(self.arena, node, @intFromPtr(self.cur_body.ptr));
    try self.closure_cells.put(self.arena, node, try cellNames(self, self.cur_body));
    try self.closure_late.put(self.arena, node, try lateNames(self, self.cur_body, node, snap));
    const owner_m = if (self.cur_closure_key.len > 0) self.cur_closure_key else if (self.cur_mangled.len > 0) self.cur_mangled else if (self.cur_closure_def) |cd| (self.closure_owner_mangled.get(cd) orelse "") else "";
    if (owner_m.len > 0) try self.closure_owner_mangled.put(self.arena, node, owner_m);
    clo.def_scope = @ptrCast(snap);
    // A name that already holds another function (a parameter `onexc`, or
    // another `def onexc` in a branch): it holds either, a dynamic value
    // called when it runs.
    const prev_ty: ?*Type = if (scope.lookup(fd.name)) |pv| pv.ty else null;
    const other_fn = if (prev_ty) |pt| pt.kind != .unknown and !pt.eql(clo) and
        (pt.kind == .closure or pt.kind == .closure_union or pt.kind == .func or pt.kind == .dynamic or pt.kind == .none or pt.kind == .optional) else false;
    if (try bindAgain(self, scope, fd.name, clo, node)) {
        // (Another binding of a variable this body declared: above.)
    } else if (other_fn) {
        const joined = if (prev_ty) |pt| (try instances.unifyClosures(self, pt, clo)) orelse try self.store.mkDynamic() else try self.store.mkDynamic();
        try @import("stmt_assign.zig").bindDeclared(self, scope, fd.name, joined, node);
        try self.noteVarType(fd.name, joined);
    } else try @import("stmt_assign.zig").bindDeclared(self, scope, fd.name, clo, node);
    node.type_id = self.tid(clo);
    // `out = []` outside and `out.append(x)` inside: the body is typed only
    // when the closure is called (maybe much later, through a function
    // value), after the list's declaration is fixed. A still-empty list the
    // closure fills holds dynamic values.
    const V = struct {
        names: *std.ArrayList([]const u8),
        a: std.mem.Allocator,
        fn visit(v: @This(), x: *Node) void {
            if (x.kind == .call and x.data.call.callee.kind == .member and x.data.call.callee.data.member.target.kind == .identifier) {
                const mn = x.data.call.callee.data.member.name;
                if (std.mem.eql(u8, mn, "append") or std.mem.eql(u8, mn, "add") or std.mem.eql(u8, mn, "insert") or std.mem.eql(u8, mn, "appendleft"))
                    v.names.append(v.a, x.data.call.callee.data.member.target.data.identifier.name) catch {};
            }
            ast.forEachChild(x, v, visit);
        }
    };
    var filled = std.ArrayList([]const u8).empty;
    for (fd.body) |st| V.visit(.{ .names = &filled, .a = self.arena }, st);
    for (filled.items) |nm| {
        var own = false;
        for (fd.params) |p| if (std.mem.eql(u8, p.name, nm)) {
            own = true;
        };
        if (own) continue;
        const owner_scope = scope.owner(nm) orelse continue;
        const vi = owner_scope.vars.getPtr(nm) orelse continue;
        if (self.unknown_dynamic) if (vi.ty.kind == .list or vi.ty.kind == .set) if (vi.ty.elem) |e| if (e.kind == .unknown) {
            _ = @import("type_rules.zig").bindHoles(e, try self.store.mkDynamic());
        };
    }
    return null;
}


/// `.try_stmt` in `walkStmt`.
pub fn walkTryStmt(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!?*Type {
    const s = node.data.try_stmt;
    var ret: ?*Type = null;
    for (s.body) |st| {
        if (try walkStmt(self, st, scope)) |rt| ret = try mergeRet(self, ret, rt); if (self.takeDead()) break;
    }
    for (s.handlers) |h| {
        // An attribute chain of a value (`except self._error`), matched by
        // value when it runs: typed as any expression.
        for (h.type_nodes) |tn| if (excbind.handlerValueNode(tn, scope)) |x| {
            _ = try walkExpr(self, x, scope);
        };
        var inner = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = scope };
        if (h.name) |nm| {
            const ty = if (excbind.exactHandlerClass(h.types, &self.classes, self.arena)) |cn|
                try self.store.mkInstance(cn)
            else if (excbind.userHandlerHierarchy(h.types, &self.classes, self.arena))
                try self.store.mkDynamic()
            else
                try self.store.mkInstance("__ZyExcVal");
            try inner.vars.put(nm, .{ .ty = ty });
        }
        for (h.body) |st| {
            if (try walkStmt(self, st, &inner)) |rt| ret = try mergeRet(self, ret, rt); if (self.takeDead()) break;
        }
        // Lo que el manejador ata sigue existiendo después (Python no abre
        // ámbito con `except`), salvo el nombre de la excepción.
        var vit = inner.vars.iterator();
        while (vit.next()) |e| {
            if (h.name) |nm| if (std.mem.eql(u8, nm, e.key_ptr.*)) continue;
            if (scope.lookup(e.key_ptr.*) == null) try scope.vars.put(e.key_ptr.*, e.value_ptr.*);
        }
    }
    if (s.orelse_body) |ob| {
        for (ob) |st| {
            if (try walkStmt(self, st, scope)) |rt| ret = try mergeRet(self, ret, rt); if (self.takeDead()) break;
        }
    }
    if (s.finally_body) |fb| {
        for (fb) |st| {
            if (try walkStmt(self, st, scope)) |rt| ret = try mergeRet(self, ret, rt); if (self.takeDead()) break;
        }
    }
    return ret;
}


/// `.match_stmt` in `walkStmt`.
pub fn walkMatchStmt(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!?*Type {
    const s = node.data.match_stmt;
    const subj_ty = try walkExpr(self, s.subject, scope);
    var ret: ?*Type = null;
    for (s.cases) |c| {
        var inner = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = scope };
        if (c.capture_name) |cap| {
            if (!std.mem.eql(u8, cap, "_")) {
                try inner.vars.put(cap, .{ .ty = subj_ty });
            }
        }
        _ = walkExpr(self, c.pattern, &inner) catch {};
        if (c.guard) |g| _ = walkExpr(self, g, &inner) catch {};
        for (c.body) |st| {
            if (try walkStmt(self, st, &inner)) |rt| ret = try mergeRet(self, ret, rt); if (self.takeDead()) break;
        }
    }
    return ret;
}


/// `.with_stmt` in `walkStmt`.
/// The TypeError message of `with x:` when `x`'s type has no context
/// manager protocol (CPython 3.14 looks for `__exit__` first), else null.
fn withProtocolMissing(self: *Monomorphizer, t: *Type) MonoError!?[]const u8 {
    const fmt = "'{s}' object does not support the context manager protocol (missed {s} method)";
    switch (t.kind) {
        .int, .float, .bool, .string, .list, .dict, .set, .tuple, .none, .bytes => {
            return try std.fmt.allocPrint(self.arena, fmt, .{ @import("expr_operators.zig").pyTypeName(t), "__exit__" });
        },
        .instance => {
            if (t.is_class_ref) return null;
            const cn = self.classes.get(t.class_name) orelse return null;
            // (A class over a built-in base: its base's.)
            if (cn.data.class_def.builtin_base != null) return null;
            const missing: []const u8 = if (classes.classMethod(self, t.class_name, "__exit__") == null) "__exit__" else if (classes.classMethod(self, t.class_name, "__enter__") == null) "__enter__" else return null;
            return try std.fmt.allocPrint(self.arena, fmt, .{ ast.displayName(t.class_name), missing });
        },
        else => return null,
    }
}

pub fn walkWithStmt(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!?*Type {
    const s = node.data.with_stmt;
    // Python no crea ámbito con `with`: ni el nombre del `as` ni lo que
    // se asigne dentro desaparecen al cerrar el bloque.
    const inner = scope;
    for (s.items) |item| {
        var cty = try walkExpr(self, item.expr, inner);
        // A manager without the protocol (an object of a class that lacks
        // `__exit__` or `__enter__`, a number, a text...): Python's TypeError
        // when it runs, after evaluating it (once the types settled).
        if (self.unknown_dynamic) if (try withProtocolMissing(self, cty)) |msg| {
            const v = item.expr;
            const orig = try self.arena.create(Node);
            orig.* = v.*;
            const callee = try self.arena.create(Node);
            callee.* = .{ .kind = .identifier, .line = v.line, .col = v.col, .file = v.file, .data = .{ .identifier = .{ .name = "__zy_sys___zy_type_error_after" } } };
            const lit = try self.arena.create(Node);
            lit.* = .{ .kind = .string_literal, .line = v.line, .col = v.col, .file = v.file, .data = .{ .string_literal = .{ .value = msg } } };
            const args = try self.arena.alloc(*Node, 2);
            args[0] = orig;
            args[1] = lit;
            v.kind = .call;
            v.data = .{ .call = .{ .callee = callee, .args = args } };
            cty = try walkExpr(self, v, inner);
        };
        var bound = cty;
        if (cty.kind == .instance) {
            // Specialize __enter__/__exit__ so they are emitted, and
            // bind the `as` name to __enter__'s return type.
            if (classes.classMethod(self, cty.class_name, "__enter__")) |m| {
                try classes.specializeMethod(self, cty.class_name, m, cty, &.{}, node.line, node.col);
                for (self.methods.items) |mi| {
                    if (std.mem.eql(u8, mi.class_name, cty.class_name) and
                        std.mem.eql(u8, mi.method_name, "__enter__")) bound = mi.ret;
                }
            }
            if (classes.classMethod(self, cty.class_name, "__exit__")) |m| {
                // `__exit__(exc_type, exc_value, traceback)`: la
                // excepción (o None) en los dos primeros, None en el
                // tercero.
                const np = m.data.function_def.params.len;
                const extra = if (np > 0) np - 1 else 0;
                const ats = try self.arena.alloc(*Type, extra);
                const exc_opt = try self.store.mkOptional(try self.store.mkInstance("__ZyExcVal"));
                for (ats, 0..) |*t, k| t.* = if (k < 2) exc_opt else try self.store.mkNone();
                try classes.specializeMethod(self, cty.class_name, m, cty, ats, node.line, node.col);
            }
        }
        // A manager of no fixed class: its `__enter__`/`__exit__` called by
        // name when it runs (`__zy_dyn_cm_enter_try`).
        if (cty.kind == .dynamic) {
            try self.bound_names.put(self.arena, "__enter__", {});
            try self.bound_names.put(self.arena, "__exit__", {});
        }
        if (item.var_name) |nm| try inner.vars.put(nm, .{ .ty = bound });
    }
    var ret: ?*Type = null;
    for (s.body) |st| {
        if (try walkStmt(self, st, inner)) |rt| ret = try mergeRet(self, ret, rt); if (self.takeDead()) break;
    }
    return ret;
}


/// Handle `for ... in dict.items()/.keys()/.values()` during mono. Returns
/// an outer optional: null means "not this kind of loop" (caller proceeds);
/// a present value is the (optional) return type produced by the body.
/// `for k, v in d.items()`: the parser's two bindings of the pair
/// (`k = __unpack_for...[0]`, `v = ...[1]`) open the body.
pub fn itemsUnpacked(s: anytype) bool {
    return std.mem.startsWith(u8, s.var_name, "__unpack_for") and s.body.len >= 2 and
        s.body[0].kind == .assign and s.body[1].kind == .assign;
}

pub fn walkDictIterFor(self: *Monomorphizer, s: anytype, scope: *Scope) MonoError!?(?*Type) {
    const iter = s.iter;
    if (iter.kind != .call or iter.data.call.callee.kind != .member) return null;
    const recv = iter.data.call.callee.data.member.target;
    const method = iter.data.call.callee.data.member.name;
    const recv_ty = try walkExpr(self, recv, scope);
    if (recv_ty.kind != .dict) return null;

    const is_items = std.mem.eql(u8, method, "items");
    const is_keys = std.mem.eql(u8, method, "keys");
    const is_values = std.mem.eql(u8, method, "values");
    if (!is_items and !is_keys and !is_values) return null;
    // `for item in d.items()`, one name for the pair: the loop of any
    // iterable, over the (key, value) tuples.
    if (is_items and !itemsUnpacked(s)) return null;

    const kt = recv_ty.key orelse try self.store.mkUnknown();
    const vt = recv_ty.elem orelse try self.store.mkUnknown();
    // What the call gives (a list of the pairs, keys or values) and what
    // the loop variable holds, as the loop of any iterable notes them (a
    // generator's state keeps both).
    const elem_t = if (is_items) blk: {
        const pair = try self.store.arena.alloc(*Type, 2);
        pair[0] = kt;
        pair[1] = vt;
        break :blk try self.store.mkTuple(pair);
    } else if (is_keys) kt else vt;
    iter.type_id = self.tid(try self.store.mkList(elem_t));

    // No block scoping: loop variables and body assignments escape into the
    // enclosing scope (Python semantics), so register them in `scope`.
    var body: []*Node = s.body;
    if (is_items) {
        {
            // `k = item[0]`, `v = item[1]`: bindings like any assignment.
            try @import("stmt_assign.zig").bindDeclared(self, scope, s.body[0].data.assign.target, kt, s.body[0]);
            try @import("stmt_assign.zig").bindDeclared(self, scope, s.body[1].data.assign.target, vt, s.body[1]);
            s.body[0].data.assign.value.type_id = self.tid(kt);
            s.body[1].data.assign.value.type_id = self.tid(vt);
            try scope.vars.put(s.var_name, .{ .ty = elem_t });
            // (`item` in `item[0]`: the pair.)
            for (s.body[0..2]) |b| if (b.data.assign.value.kind == .index) {
                b.data.assign.value.data.index.target.type_id = self.tid(elem_t);
            };
            body = s.body[2..];
        }
    } else {
        try scope.vars.put(s.var_name, .{ .ty = if (is_keys) kt else vt });
    }
    var ret: ?*Type = null;
    const nmark = self.narrow_log.items.len;
    for (body) |st| {
        if (try walkStmt(self, st, scope)) |rt| ret = try mergeRet(self, ret, rt); if (self.takeDead()) break;
    }
    try self.undoNarrows(nmark, scope);
    // (Its `else:`, run when the loop ends without `break`.)
    if (s.orelse_body) |ob| {
        for (ob) |st| {
            if (try walkStmt(self, st, scope)) |rt| ret = try mergeRet(self, ret, rt); if (self.takeDead()) break;
        }
    }
    return ret;
}




/// Acumula el tipo de retorno de varias ramas. Quedarse con **la última** era
/// un error silencioso: en `try: return s` / `except: return None`, el `None`
/// pisaba al objeto y la función acababa devolviendo `?void`, que no se puede
/// usar para nada. Unificar da `?T`, que es lo que Python tiene ahí.
pub fn mergeRet(self: *Monomorphizer, acc: ?*Type, rt: *Type) MonoError!*Type {
    const a = acc orelse return rt;
    return instances.unifyReturn(self, a, rt);
}


/// What a name holds going through a tuple of fixed items: the type of all
/// of them (`(None, len)`: an optional function; mixed values: dynamic).
pub fn tupleItemType(self: *Monomorphizer, it: *Type) MonoError!*Type {
    if (it.tuple_elems.len == 0) return self.store.mkUnknown();
    var elem = it.tuple_elems[0];
    for (it.tuple_elems[1..]) |e| elem = try instances.unifyElem(self, elem, e);
    if (elem.is_class_ref) elem = try self.store.mkDynamic();
    return elem;
}
