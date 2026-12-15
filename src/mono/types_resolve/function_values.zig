//! Functions used as values: which functions flow where, calls through a
//! function value (each candidate specialized), C callbacks.
//!
//! Part of `types_resolve.zig` (split from it; the index re-exports every name).

const std = @import("std");
const pybuiltins = @import("../../pybuiltins.zig");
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

pub const FnCollect = struct {
    m: *Monomorphizer,
    /// The variables of each enclosing scope (function, lambda,
    /// comprehension): there a name is that variable, not a module-level
    /// `def`.
    locals: std.ArrayListUnmanaged(std.StringHashMap(void)) = .empty,
    /// What the module binds other than by `def`/`class`.
    module_vars: std.StringHashMap(void),
    pub fn visit(ctx: *FnCollect, n: *Node) void {
        collectIn(ctx, n) catch {};
    }
    /// Whether `name` here is a variable: bound in an enclosing scope, or at
    /// module level by something other than its `def` (in Python `def g` is
    /// one more assignment to `g`; `g = gen(...)` makes it a variable).
    fn isVariable(ctx: *FnCollect, name: []const u8) bool {
        for (ctx.locals.items) |l| if (l.contains(name)) return true;
        return ctx.module_vars.contains(name) or ctx.m.module_names.contains(name);
    }
    /// A function's (or lambda's) variables: its parameters and what its body
    /// binds (the linker's table, `scopeBindings`).
    fn localsOf(ctx: *FnCollect, params: []const ast.Param, body: []*Node) MonoError!std.StringHashMap(void) {
        var out = std.StringHashMap(void).init(ctx.m.arena);
        for (params) |p| try out.put(p.name, {});
        try @import("../../modules/mod.zig").scopeBindings(body, &out, true);
        return out;
    }
};


pub fn fnNameOf(self: *Monomorphizer, n: *Node) ?[]const u8 {
    if (n.kind != .identifier) return null;
    const name = n.data.identifier.name;
    if (!self.funcs.contains(name)) return null;
    return name;
}


/// Record that `n` is an AST node referencing a function as a value (static
/// pre-pass `collectFnValues`): marks `fn_value_nodes` only, WITHOUT adding
/// dead/uncalled functions to `self.fn_values` until a reached walk visits `n`.
pub fn markFnValueNode(self: *Monomorphizer, n: *Node) MonoError!void {
    if (fnNameOf(self, n) == null) return;
    try self.fn_value_nodes.put(self.arena, n, {});
    try self.markCopies(n, &self.fn_value_nodes);
}

/// Register a reached function name in `self.fn_values` (so `ZyFn` and dynamic
/// function calls only include functions that reached code can actually produce).
pub fn addFnValue(self: *Monomorphizer, name: []const u8) MonoError!void {
    if (!self.funcs.contains(name) or self.inactive_funcs.contains(name)) return;
    try self.noteFnValSite(name);
    for (self.fn_values.items) |v| if (std.mem.eql(u8, v, name)) return;
    try self.fn_values.append(self.arena, name);
}

pub fn markFnValue(self: *Monomorphizer, n: *Node) MonoError!void {
    const name = fnNameOf(self, n) orelse return;
    try markFnValueNode(self, n);
    try addFnValue(self, name);
}

/// True when type `t` is `.func` or a container/optional wrapping `.func`.
pub fn typeHoldsFunc(t: *const Type) bool {
    return switch (t.kind) {
        .func => true,
        .optional, .list, .set => if (t.elem) |e| typeHoldsFunc(e) else false,
        .dict => (if (t.key) |k| typeHoldsFunc(k) else false) or (if (t.elem) |e| typeHoldsFunc(e) else false),
        .tuple => blk: {
            for (t.tuple_elems) |e| if (typeHoldsFunc(e)) break :blk true;
            break :blk false;
        },
        else => false,
    };
}

/// Mark every named `.func` inside type `t` as boxed. Returns true iff at
/// least one `.func` was found and every `.func` inside `t` had a concrete
/// `class_name` (so no opaque `.func` needs `all_fn_values_boxed`).
pub fn markFnBoxedType(self: *Monomorphizer, t: *const Type) MonoError!bool {
    switch (t.kind) {
        .func => {
            if (t.class_name.len > 0) {
                try markFnBoxedName(self, t.class_name);
                return true;
            }
            return false;
        },
        .optional, .list, .set => return if (t.elem) |e| markFnBoxedType(self, e) else false,
        .dict => {
            const hk = if (t.key) |k| typeHoldsFunc(k) else false;
            const hv = if (t.elem) |e| typeHoldsFunc(e) else false;
            if (!hk and !hv) return false;
            var ok = true;
            if (hk) if (!try markFnBoxedType(self, t.key.?)) {
                ok = false;
            };
            if (hv) if (!try markFnBoxedType(self, t.elem.?)) {
                ok = false;
            };
            return ok;
        },
        .tuple => {
            var any = false;
            var ok = true;
            for (t.tuple_elems) |e| if (typeHoldsFunc(e)) {
                any = true;
                if (!try markFnBoxedType(self, e)) ok = false;
            };
            return any and ok;
        },
        else => return false,
    }
}

/// True when `n` is a function name, a container literal holding one, or an
/// expression whose resolved type holds a `.func` (e.g. `?ZyFn`, `dict[str, ZyFn]`).
pub fn holdsFunction(self: *Monomorphizer, n: *Node) bool {
    if (n.type_id != 0 and n.type_id - 1 < self.store.types.items.len and
        typeHoldsFunc(self.store.types.items[n.type_id - 1])) return true;
    switch (n.kind) {
        .identifier => return self.funcs.contains(n.data.identifier.name),
        .tuple => {
            for (n.data.tuple.elements) |e| if (holdsFunction(self, e)) return true;
            return false;
        },
        .list => {
            for (n.data.list.elements) |e| if (holdsFunction(self, e)) return true;
            return false;
        },
        .dict => {
            for (n.data.dict.entries) |en| if (holdsFunction(self, en.key) or holdsFunction(self, en.value)) return true;
            return false;
        },
        .set => {
            for (n.data.set.elements) |e| if (holdsFunction(self, e)) return true;
            return false;
        },
        else => return false,
    }
}

/// Record that a specific function escaped into `ZyAny` (may be called through
/// `__zy_eval_fns` / `__zy_fn_dyncall_kw`).
pub fn markFnBoxedName(self: *Monomorphizer, name: []const u8) MonoError!void {
    self.fn_boxed = true;
    try self.boxed_fn_values.put(self.arena, name, {});
    try self.noteBoxedFnSite(name);
}

/// Record that any function(s) produced by `node` escaped into `ZyAny`.
/// Resolves concrete function names and `fn_flow` sets when available; falls
/// back to `all_fn_values_boxed` only for opaque `.func` values of unknown origin.
pub fn markFnBoxedNode(self: *Monomorphizer, node: *Node) MonoError!void {
    self.fn_boxed = true;
    if (fnNameOf(self, node)) |nm| {
        try self.boxed_fn_values.put(self.arena, nm, {});
        try self.noteBoxedFnSite(nm);
        return;
    }
    if (try fnFlowOf(self, node)) |fl| if (fl.len > 0) {
        var all_known = true;
        for (fl) |k| {
            if (k.len == 0) {
                all_known = false;
            } else {
                try self.boxed_fn_values.put(self.arena, k, {});
                try self.noteBoxedFnSite(k);
            }
        }
        if (all_known) return;
    };
    switch (node.kind) {
        .tuple => {
            for (node.data.tuple.elements) |e| if (holdsFunction(self, e)) try markFnBoxedNode(self, e);
            return;
        },
        .list => {
            for (node.data.list.elements) |e| if (holdsFunction(self, e)) try markFnBoxedNode(self, e);
            return;
        },
        .dict => {
            for (node.data.dict.entries) |en| {
                if (holdsFunction(self, en.key)) try markFnBoxedNode(self, en.key);
                if (holdsFunction(self, en.value)) try markFnBoxedNode(self, en.value);
            }
            return;
        },
        .set => {
            for (node.data.set.elements) |e| if (holdsFunction(self, e)) try markFnBoxedNode(self, e);
            return;
        },
        else => {},
    }
    if (node.type_id != 0 and node.type_id - 1 < self.store.types.items.len) {
        const nt = self.store.types.items[node.type_id - 1];
        if (typeHoldsFunc(nt) and try markFnBoxedType(self, nt)) return;
    }
    if (mono.show_passes and !self.all_fn_values_boxed) {
        const nm: []const u8 = if (node.kind == .identifier) node.data.identifier.name else @tagName(node.kind);
        mono.dbgPrint("zy: all_fn_values_boxed from markFnBoxedNode({s}) in {s} at L{d}\n", .{ nm, self.cur_mangled, node.line });
    }
    self.all_fn_values_boxed = true;
}

/// Record that any function(s) previously held in variable `name` escaped into `ZyAny`.
pub fn markFnBoxedVar(self: *Monomorphizer, name: []const u8) MonoError!void {
    var synth = Node{ .kind = .identifier, .line = 0, .col = 0, .data = .{ .identifier = .{ .name = name } } };
    try markFnBoxedNode(self, &synth);
}


/// ¿Recibe esta llamada funciones como valores? Sí, salvo donde quien la
/// recibe la llama él mismo y la toma por su nombre: los integrados que
/// llaman a su argumento (`map(f, xs)`, `sorted(xs, key=f)`), las funciones
/// del runtime (`defaultdict(f)`, `Thread(target=f)`) y los métodos que
/// reparten trabajo (`pool.map(f, xs)`).
pub fn callTakesFnValues(self: *Monomorphizer, c: ast.Call) bool {
    switch (c.callee.kind) {
        .identifier => {
            const cn = c.callee.data.identifier.name;
            if (self.funcs.contains(cn) or self.classes.contains(cn)) return true;
            // A runtime function that keeps what it is given as a value.
            if (@import("../../stdlib/mod.zig").findSymbol(cn)) |m| if (m.fn_values) return true;
            const callers = [_][]const u8{ "map", "filter", "sorted", "min", "max", "iter" };
            for (callers) |s| if (std.mem.eql(u8, s, cn)) return false;
            // (A member of `sys` the compiler calls, `__zy_sys___zy_descr_wrap(f,
            // 2)`, takes values like any native function.)
            if (std.mem.startsWith(u8, cn, "__zy_sys_")) return true;
            return !std.mem.startsWith(u8, cn, "__zy_");
        },
        .member => {
            const mn = c.callee.data.member.name;
            const special = [_][]const u8{ "map", "imap", "starmap", "submit", "apply", "apply_async", "sort" };
            // (Unless a class of the program has that method, an executor
            // written in Python (`concurrent.futures`): it takes the
            // function as a value and calls it as one.)
            for (special) |s| if (std.mem.eql(u8, s, mn)) {
                var it = self.classes.iterator();
                while (it.next()) |e| if (@import("../classes.zig").classMethod(self, e.key_ptr.*, mn) != null) return true;
                return false;
            };
            return true;
        },
        else => return true,
    }
}


pub fn collectIn(ctx: *FnCollect, n: *Node) MonoError!void {
    const self = ctx.m;
    switch (n.kind) {
        .call => {
            const c = n.data.call;
            // El nombre llamado no es un valor; lo de dentro sí se recorre.
            if (c.callee.kind != .identifier) try collectIn(ctx, c.callee);
            // A built-in passed to a function or class of the program
            // (`Q(dict)`); the built-ins' own `key=`, `map(str, ...)` and
            // `defaultdict(list)` are handled where they are called.
            const user_callee = c.callee.kind == .identifier and
                (self.funcs.contains(c.callee.data.identifier.name) or self.classes.contains(c.callee.data.identifier.name));
            // A function the callee calls itself is not a value there.
            const takes = callTakesFnValues(self, c);
            for (c.args) |a| {
                if (user_callee) try markBuiltinValue(self, a);
                if (takes or a.kind != .identifier) try collectIn(ctx, a);
            }
            for (c.kwargs) |kw| {
                if (user_callee) try markBuiltinValue(self, kw.value);
                if (takes or kw.value.kind != .identifier) try collectIn(ctx, kw.value);
            }
            if (c.star_args) |sa| try collectIn(ctx, sa);
            if (c.star_kwargs) |sk| try collectIn(ctx, sk);
            return;
        },
        .function_def => {
            // Los decoradores no son valores (se aplican al definir).
            // A default that names a function (`timer=perf_counter`) is a value.
            // (Defaults are evaluated where the function is defined; its body
            // sees its own variables.)
            for (n.data.function_def.params) |p| if (p.default) |d| {
                try markBuiltinValue(self, d);
                try collectIn(ctx, d);
            };
            try ctx.locals.append(self.arena, try ctx.localsOf(n.data.function_def.params, n.data.function_def.body));
            defer _ = ctx.locals.pop();
            for (n.data.function_def.body) |s| try collectIn(ctx, s);
            return;
        },
        .lambda_expr => {
            // Its defaults too, as a def's (where it is made: `map(P(min,
            // 10), xs)` keeps the callable as a lambda's default).
            for (n.data.lambda_expr.params) |p| if (p.default) |d| {
                try markBuiltinValue(self, d);
                try collectIn(ctx, d);
            };
            var body = [_]*Node{n.data.lambda_expr.body};
            try ctx.locals.append(self.arena, try ctx.localsOf(n.data.lambda_expr.params, &body));
            defer _ = ctx.locals.pop();
            try collectIn(ctx, n.data.lambda_expr.body);
            return;
        },
        // A comprehension's loop variables are its own.
        .list_comp, .set_comp, .dict_comp => {
            var vars = std.StringHashMap(void).init(self.arena);
            const clauses = if (n.kind == .dict_comp) n.data.dict_comp.clauses else if (n.kind == .list_comp) n.data.list_comp.clauses else n.data.set_comp.clauses;
            for (clauses) |cl| try vars.put(cl.var_name, {});
            try ctx.locals.append(self.arena, vars);
            defer _ = ctx.locals.pop();
            ast.forEachChild(n, ctx, FnCollect.visit);
            return;
        },
        .assign => {
            const a = n.data.assign;
            try markBuiltinValue(self, a.value);
            for (a.extra_targets) |t| try collectIn(ctx, t);
            if (a.target_node) |tn| try collectIn(ctx, tn);
            try collectIn(ctx, a.value);
            return;
        },
        .return_stmt => if (n.data.return_stmt.value) |v| {
            try markBuiltinValue(self, v);
        },
        .list => try markMixed(ctx, n.data.list.elements),
        .tuple => try markMixed(ctx, n.data.tuple.elements),
        .dict => for (n.data.dict.entries) |e| {
            try markBuiltinValue(self, e.value);
        },
        .if_expr => {
            try markBuiltinValue(self, n.data.if_expr.then_val);
            try markBuiltinValue(self, n.data.if_expr.else_val);
        },
        // `f is g`, `a.type == int`: comparing function values.
        .binary_op => {
            const b = n.data.binary_op;
            // `parse_float is float`: the built-in as a value.
            if (b.op == .is or b.op == .is_not) {
                try markBuiltinValue(self, b.left);
                try markBuiltinValue(self, b.right);
            }
        },
        // A function named anywhere but as the callee of a call (which the
        // `.call` case leaves out) is a value: `f = g`, `isinstance(g,
        // Callable)`, `map(g, xs)`, `return g`...
        .identifier => if (!ctx.isVariable(n.data.identifier.name)) try markFnValueNode(self, n),
        else => {},
    }
    ast.forEachChild(n, ctx, FnCollect.visit);
}


/// The items of a list or tuple literal. Built-ins and functions of the
/// program side by side (`[str, show]`) are all held as dynamic callables,
/// the functions called by name. (A name that is a variable there is the
/// variable: `return main, sub` with a local `main`.)
fn markMixed(ctx: *FnCollect, elems: []const *Node) MonoError!void {
    const self = ctx.m;
    for (elems) |e| {
        if (e.kind == .identifier and ctx.isVariable(e.data.identifier.name)) continue;
        try markFnValueNode(self, e);
        try markBuiltinValue(self, e);
    }
}


/// A built-in function or type named where a value goes (`factory = list`).
fn markBuiltinValue(self: *Monomorphizer, n: *Node) MonoError!void {
    if (n.kind != .identifier) return;
    if (!@import("expr_names_members.zig").isBuiltinValue(n.data.identifier.name)) return;
    try self.value_ident_nodes.put(self.arena, n, {});
    try self.markCopies(n, &self.value_ident_nodes);
}


pub fn collectFnValues(self: *Monomorphizer, program: *Node) MonoError!void {
    var ctx = FnCollect{ .m = self, .module_vars = std.StringHashMap(void).init(self.arena) };
    try @import("../../modules/mod.zig").scopeBindings(program.data.program.body, &ctx.module_vars, false);
    try collectIn(&ctx, program);
}


/// ¿Admite la función `name` una llamada con `nargs` argumentos posicionales?
pub fn fnArityOk(self: *Monomorphizer, name: []const u8, nargs: usize) bool {
    const fd = (self.funcs.get(name) orelse return false).data.function_def;
    var required: usize = 0;
    var total: usize = 0;
    for (fd.params) |p| {
        if (p.is_vararg or p.is_kwarg) return nargs >= required;
        total += 1;
        if (p.default == null) required += 1;
    }
    return nargs >= required and nargs <= total;
}


/// The functions that can be in a variable at this point, when it is a
/// parameter of the specialization being walked and every call site passed
/// it a known function (see `recordFnFlow`); null if unknown.
pub fn fnFlowOf(self: *Monomorphizer, n: *Node) !?[]const []const u8 {
    if (n.kind == .member) {
        const tg = n.data.member.target;
        if (tg.type_id == 0 or tg.type_id - 1 >= self.store.types.items.len) return null;
        const tt0 = self.store.types.items[tg.type_id - 1];
        const tt = if (tt0.kind == .optional and tt0.elem != null) tt0.elem.? else tt0;
        if (tt.kind != .instance or !self.classes.contains(tt.class_name)) return null;
        const mname = n.data.member.name;
        const wild_all = "\x01*\x00*";
        try self.noteDep('p', wild_all);
        if (self.fn_flow.contains(wild_all)) return null;
        const wild_attr = try std.fmt.allocPrint(self.arena, "\x01*\x00{s}", .{mname});
        try self.noteDep('p', wild_attr);
        if (self.fn_flow.contains(wild_attr)) return null;
        var out = std.ArrayList([]const u8).empty;
        var seen_cls = std.StringHashMap(void).init(self.arena);
        for (self.mro(tt.class_name)) |c| try seen_cls.put(c, {});
        for (self.class_order.items) |sub| {
            if (!self.inactive_classes.contains(sub) and self.isSubclassOf(sub, tt.class_name)) try seen_cls.put(sub, {});
        }
        var cit = seen_cls.keyIterator();
        while (cit.next()) |cp| {
            const c = cp.*;
            const cw = try std.fmt.allocPrint(self.arena, "\x01{s}\x00*", .{c});
            try self.noteDep('p', cw);
            if (self.fn_flow.contains(cw)) return null;
            const ck = try std.fmt.allocPrint(self.arena, "\x01{s}\x00{s}", .{ c, mname });
            try self.noteDep('p', ck);
            if (self.fn_flow.get(ck)) |l| {
                for (l.items) |nm| {
                    if (nm.len == 0) return null;
                    var dup = false;
                    for (out.items) |e| if (std.mem.eql(u8, e, nm)) {
                        dup = true;
                        break;
                    };
                    if (!dup) try out.append(self.arena, nm);
                }
            }
        }
        return if (out.items.len > 0) out.items else null;
    }
    if (n.kind != .identifier) return null;
    const nm = n.data.identifier.name;
    // Inside a nested `def` / closure: check this closure specialization's own
    // `fn_flow` (for its parameters and locals) first, then its enclosing
    // function/closure's `fn_flow` for captured parameters/locals whenever `nm`
    // is not one of the closure's own parameters.
    if (self.cur_closure_key.len > 0) {
        const own_key = try std.fmt.allocPrint(self.arena, "{s}\x00{s}", .{ self.cur_closure_key, nm });
        try self.noteDep('p', own_key);
        if (self.fn_flow.get(own_key)) |l| return l.items;
    }
    if (self.cur_closure_def) |cdef| {
        const is_own_param = blk: {
            const ps: []const ast.Param = switch (cdef.kind) {
                .function_def => cdef.data.function_def.params,
                .lambda_expr => cdef.data.lambda_expr.params,
                else => &.{},
            };
            for (ps) |p| if (std.mem.eql(u8, p.name, nm)) break :blk true;
            break :blk false;
        };
        if (!is_own_param) {
            if (self.closure_owner_mangled.get(cdef)) |owner_m| if (owner_m.len > 0) {
                const ckey = try std.fmt.allocPrint(self.arena, "{s}\x00{s}", .{ owner_m, nm });
                try self.noteDep('p', ckey);
                if (self.fn_flow.get(ckey)) |l| return l.items;
            };
        }
    }
    if (self.cur_mangled.len > 0) {
        const key = try std.fmt.allocPrint(self.arena, "{s}\x00{s}", .{ self.cur_mangled, nm });
        try self.noteDep('p', key);
        if (self.fn_flow.get(key)) |l| return l.items;
    }
    // A variable of the module (`insort = insort_right`), read anywhere.
    if (!self.module_names.contains(nm)) return null;
    const mkey = try std.fmt.allocPrint(self.arena, "\x00{s}", .{nm});
    try self.noteDep('p', mkey);
    const l = self.fn_flow.get(mkey) orelse return null;
    return l.items;
}


/// `apply(abs_value, x)`: which function each parameter of the `apply`
/// specialization receives. A module function passed by name is recorded;
/// a parameter passed on (`apply2(g, x)` inside `apply`) passes on what it
/// received. Anything else (a function chosen at run time) is recorded as
/// unknown, and calls through that parameter try every candidate.
pub fn recordFnFlow(self: *Monomorphizer, callee: []const u8, mangled: []const u8, c: ast.Call, arg_types: []const *Type) !void {
    const fd = (self.funcs.get(callee) orelse return).data.function_def;
    return recordParamsFnFlow(self, mangled, fd.params, c, arg_types);
}

/// Record `fn_flow` for a function or method's parameter slice `params` (with
/// `self`/`cls` already stripped for non-static methods) before its body is walked.
pub fn recordParamsFnFlow(self: *Monomorphizer, mangled: []const u8, params: []const ast.Param, c: ast.Call, arg_types: []const *Type) !void {
    for (c.args, 0..) |arg, i| {
        if (i >= params.len or params[i].is_vararg or params[i].is_kwarg) break;
        try recordParamFlow(self, mangled, params[i].name, arg, if (i < arg_types.len) arg_types[i] else null);
    }
    // A keyword argument flows into the parameter of its name.
    for (c.kwargs) |kw| for (params) |p| {
        if (p.is_vararg or p.is_kwarg or !std.mem.eql(u8, p.name, kw.name)) continue;
        const t: ?*Type = if (kw.value.type_id != 0) self.store.types.items[kw.value.type_id - 1] else null;
        try recordParamFlow(self, mangled, p.name, kw.value, t);
        break;
    };
    // An omitted parameter with a default value flows its default into the parameter
    // (e.g. `def _make_key(..., len=len):`, `def __int__(a, _index=operator.index):`).
    for (params, 0..) |p, i| {
        if (p.is_vararg or p.is_kwarg) continue;
        const def_node = p.default orelse continue;
        if (i < c.args.len) continue;
        var by_kw = false;
        for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, p.name)) {
            by_kw = true;
            break;
        };
        if (by_kw) continue;
        const dt: ?*Type = if (def_node.type_id != 0) self.store.types.items[def_node.type_id - 1] else null;
        try recordParamFlow(self, mangled, p.name, def_node, dt);
    }
}

/// `v = f` inside a function: the functions the variable can hold, like a
/// parameter's (`recordFnFlow`).
pub fn recordAssignFlow(self: *Monomorphizer, scope: *Scope, name: []const u8, value: *Node) !void {
    const t: ?*Type = if (value.type_id != 0) self.store.types.items[value.type_id - 1] else null;
    // A variable of the module (also `global` in a function): one for the
    // whole module.
    const module_var = (self.cur_mangled.len == 0 and self.cur_closure_key.len == 0) or (self.module_names.contains(name) and scope.owner(name) == self.module_scope);
    const owner = if (module_var) "" else if (self.cur_closure_key.len > 0) self.cur_closure_key else self.cur_mangled;
    try recordParamFlow(self, owner, name, value, t);
}

pub fn recordParamFlow(self: *Monomorphizer, mangled: []const u8, pname: []const u8, arg: *Node, arg_ty: ?*Type) !void {
    var names: []const []const u8 = &.{};
    var known = false;
    if (arg.kind == .identifier) {
        const an = arg.data.identifier.name;
        // A function of the program by its name (a module's, `heapq.heappop`,
        // is linked to its name too).
        if (self.funcs.contains(an) and (self.fn_value_nodes.contains(arg) or (arg_ty != null and arg_ty.?.kind == .func))) {
            names = try self.arena.dupe([]const u8, &.{an});
            known = true;
        } else if (try fnFlowOf(self, arg)) |fl| {
            names = fl;
            known = true;
        }
    } else if (arg.kind == .member) {
        if (try fnFlowOf(self, arg)) |fl| {
            names = fl;
            known = true;
        }
    }
    // Only function values matter.
    if (!known and (arg_ty == null or arg_ty.?.kind != .func)) return;
    const key = try std.fmt.allocPrint(self.arena, "{s}\x00{s}", .{ mangled, pname });
    const e = try self.fn_flow.getOrPut(self.arena, key);
    if (!e.found_existing) e.value_ptr.* = .empty;
    if (!known) {
        // Unknown source: poison the entry with an empty marker so every
        // candidate stays possible (once).
        for (e.value_ptr.items) |x| if (x.len == 0) return;
        try e.value_ptr.append(self.arena, "");
        return;
    }
    for (names) |nm| {
        var dup = false;
        for (e.value_ptr.items) |x| if (std.mem.eql(u8, x, nm)) {
            dup = true;
        };
        if (!dup) try e.value_ptr.append(self.arena, nm);
    }
}

/// Record a function-value store into a class variable or instance field
/// (`C.attr = f`, `obj.attr = f`, `setattr(o, name, f)`). Non-function scalar/
/// container values are ignored; dynamic or unknown function values poison the
/// corresponding key so `fnFlowOf` conservatively falls back to all candidates.
pub fn recordAttrFlow(self: *Monomorphizer, cls_opt: ?[]const u8, attr_opt: ?[]const u8, val_node: ?*Node, val_ty: ?*Type) !void {
    const may_be_fn = val_ty == null or switch (val_ty.?.kind) {
        .func, .dynamic, .unknown => true,
        .optional => if (val_ty.?.elem) |el| (el.kind == .func or el.kind == .dynamic or el.kind == .unknown) else true,
        else => false,
    };
    if (!may_be_fn and (val_node == null or fnNameOf(self, val_node.?) == null)) return;
    const owner = try std.fmt.allocPrint(self.arena, "\x01{s}", .{cls_opt orelse "*"});
    const pname = attr_opt orelse "*";
    if (cls_opt != null and attr_opt != null and val_node != null and (val_ty == null or val_ty.?.kind != .dynamic)) {
        try recordParamFlow(self, owner, pname, val_node.?, val_ty);
        return;
    }
    const key = try std.fmt.allocPrint(self.arena, "{s}\x00{s}", .{ owner, pname });
    const e = try self.fn_flow.getOrPut(self.arena, key);
    if (!e.found_existing) e.value_ptr.* = .empty;
    for (e.value_ptr.items) |x| if (x.len == 0) return;
    try e.value_ptr.append(self.arena, "");
}


/// The parameter types of a function with `*args`/`**kw` called with
/// arguments of these types (and `*xs`, a list of `star_elem`; with
/// `with_kw`, the call's keyword arguments and `**kw` too): as for the direct
/// call (`buildVariadicArgTypes`).
fn argTypesAsCall(self: *Monomorphizer, call: *Node, params: []const ast.Param, arg_types: []const *Type, star_elem: ?*Type, with_kw: bool, scope: *Scope) MonoError![]*Type {
    var tmp = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = scope };
    const anodes = try self.arena.alloc(*Node, arg_types.len);
    for (arg_types, 0..) |t, i| {
        const nm = try std.fmt.allocPrint(self.arena, "__zy_fva{d}", .{i});
        try tmp.vars.put(nm, .{ .ty = t });
        const id = try self.arena.create(Node);
        id.* = .{ .kind = .identifier, .line = call.line, .col = call.col, .file = call.file, .data = .{ .identifier = .{ .name = nm } } };
        anodes[i] = id;
    }
    var star: ?*Node = null;
    if (star_elem) |se| {
        try tmp.vars.put("__zy_fvs", .{ .ty = try self.store.mkList(se) });
        const id = try self.arena.create(Node);
        id.* = .{ .kind = .identifier, .line = call.line, .col = call.col, .file = call.file, .data = .{ .identifier = .{ .name = "__zy_fvs" } } };
        star = id;
    }
    const sc = ast.Call{
        .callee = call.data.call.callee,
        .args = anodes,
        .star_args = star,
        .kwargs = if (with_kw) call.data.call.kwargs else &.{},
        .star_kwargs = if (with_kw) call.data.call.star_kwargs else null,
    };
    return buildVariadicArgTypes(self, sc, params, &tmp);
}

/// A parameter `f(*xs, **kw)` leaves to its default when `xs` is short: its
/// default, or what `kw` holds for it (the generator passes `kw`'s value
/// when it has the key, `__zy_kw_or`).
fn defaultOrKwType(self: *Monomorphizer, call: *Node, p: ast.Param, scope: *Scope) MonoError!*Type {
    const dt = try walkExpr(self, p.default.?, scope);
    const sk = call.data.call.star_kwargs orelse return dt;
    if (!@import("expr_calls.zig").kwMayHold(self, sk, p.name)) return dt;
    const st = try walkExpr(self, sk, scope);
    if (st.kind != .dict) return dt;
    const v = st.elem orelse return dt;
    if (v.kind == .unknown or v.eql(dt)) return dt;
    return instances.unifyElem(self, dt, v);
}

/// La llamada a través de un valor función: se especializa cada candidata
/// con los tipos de la llamada y el resultado es el tipo común (o dinámico si
/// no coinciden).
/// `f(*xs)` with `xs` neither a tuple nor a list of one item type (a value
/// of any type): how many arguments it brings is known when it runs, so
/// the call is bound then, as one with keywords (codegen
/// `emitFuncValueCall`, the same rule).
pub fn starBoundAtRun(self: *Monomorphizer, c: ast.Call, scope: *Scope) MonoError!bool {
    const sa = c.star_args orelse return false;
    const st = if (sa.type_id != 0) self.store.types.items[sa.type_id - 1] else try walkExpr(self, sa, scope);
    return st.kind != .tuple and !(st.kind == .list and st.elem != null);
}

pub fn callFuncValue(self: *Monomorphizer, call: *Node, arg_types_in: []*Type, scope: *Scope, line: usize, col: usize) MonoError!*Type {
    // `f(*t)` with `t` a fixed tuple: its items are more arguments; `f(*xs)`
    // with a list: each candidate takes the rest of its parameters from it
    // (`star_elem`, the list's item type). Whatever holds the function: a
    // name, a field, an optional.
    var arg_types = arg_types_in;
    var star_elem: ?*Type = null;
    if (call.data.call.star_args) |sa| {
        const st = try walkExpr(self, sa, scope);
        if (st.kind == .tuple) {
            arg_types = try std.mem.concat(self.arena, *Type, &.{ arg_types_in, st.tuple_elems });
        } else if (st.kind == .list and st.elem != null) star_elem = st.elem.?;
    }
    var ret: ?*Type = null;
    var callee_ty: ?*Type = null;
    if (call.data.call.callee.kind == .identifier) {
        const nm = call.data.call.callee.data.identifier.name;
        for (self.cur_params) |p| if (std.mem.eql(u8, p.name, nm)) {
            callee_ty = p.ty;
        };
    }
    const key = try self.fnCallKey(call, callee_ty, arg_types, star_elem);
    var known = self.fn_call_cands.get(key);
    // The functions this parameter can hold, when every call site said so.
    var flow: ?[]const []const u8 = try fnFlowOf(self, call.data.call.callee);
    if (flow) |fl| for (fl) |x| if (x.len == 0) {
        flow = null;
        break;
    };
    if (flow != null) known = null;
    var ok = std.ArrayListUnmanaged([]const u8).empty;
    var targets = std.ArrayListUnmanaged(Node.FnTarget).empty;
    // With keywords or `**d`: bound when it runs by the function's
    // `__zy_dyncall` (CPython's rule, `__zy_bind_rt`; codegen
    // `emitFuncValueCall`), as any function value called so; each candidate
    // takes values of any type (`*args` a list of them, `**kw` a dict).
    var live_stmts_opt: ?std.AutoHashMapUnmanaged(usize, void) = null;
    const cc = call.data.call;
    if (cc.kwargs.len > 0 or cc.star_kwargs != null or try starBoundAtRun(self, cc, scope)) {
        for (cc.kwargs) |kw| _ = try walkExpr(self, kw.value, scope);
        if (cc.star_args) |sa| _ = try walkExpr(self, sa, scope);
        if (cc.star_kwargs) |sk| _ = try walkExpr(self, sk, scope);
        for (self.fn_values.items) |name| {
            if (self.inactive_funcs.contains(name)) continue;
            if (flow) |fl| {
                var found = false;
                for (fl) |k| if (std.mem.eql(u8, k, name)) {
                    found = true;
                };
                if (!found) continue;
            } else if (self.fn_val_stmts.get(name)) |stmts| {
                var top_only = stmts.items.len > 0;
                for (stmts.items) |s| if (s == 0) {
                    top_only = false;
                    break;
                };
                if (top_only) {
                    if (live_stmts_opt == null) live_stmts_opt = try self.computeLiveTopStmts();
                    if (!self.isSiteLive(&self.fn_val_stmts, name, &live_stmts_opt.?)) {
                        self.fn_val_skipped = true;
                        continue;
                    }
                }
            }
            try markFnBoxedName(self, name);
            const fd = self.funcs.get(name).?.data.function_def;
            const ps = try self.arena.alloc(*Type, fd.params.len);
            for (fd.params, 0..) |p, i| ps[i] = if (p.is_vararg)
                try self.store.mkVarTuple(try self.store.mkDynamic())
            else if (p.is_kwarg)
                try self.store.mkDict(try self.store.mkString(), try self.store.mkDynamic())
            else
                try self.store.mkDynamic();
            const cmangled = try instances.mangle(self, name, ps);
            try recordFnFlow(self, name, cmangled, call.data.call, ps);
            const n_inst = self.instances.items.len;
            const n_meth = self.methods.items.len;
            const act_mark = self.pending_activations.items.len;
            const saved_trying = self.trying_fn_value;
            self.trying_fn_value = true;
            const spec = instances.specializeNamed(self, name, ps, line, col);
            self.trying_fn_value = saved_trying;
            if (spec) |_| {
                try self.commitPendingActivations(act_mark, false);
            } else |e| {
                if (e == MonoError.OutOfMemory) return e;
                self.rollbackSpec(n_inst, n_meth, act_mark);
                self.diag = null;
            }
        }
        return self.store.mkDynamic();
    }
    for (self.fn_values.items) |name| {
        if (self.inactive_funcs.contains(name)) continue;
        if (star_elem == null and !fnArityOk(self, name, arg_types.len)) continue;
        if (flow) |fl| {
            var found = false;
            for (fl) |k| if (std.mem.eql(u8, k, name)) {
                found = true;
            };
            if (!found) continue;
        } else if (self.fn_val_stmts.get(name)) |stmts| {
            var top_only = stmts.items.len > 0;
            for (stmts.items) |s| if (s == 0) {
                top_only = false;
                break;
            };
            if (top_only) {
                if (live_stmts_opt == null) live_stmts_opt = try self.computeLiveTopStmts();
                if (!self.isSiteLive(&self.fn_val_stmts, name, &live_stmts_opt.?)) {
                    self.fn_val_skipped = true;
                    continue;
                }
            }
        }
        if (known) |ks| {
            var found = false;
            for (ks) |k| if (std.mem.eql(u8, k, name)) {
                found = true;
            };
            if (!found) continue;
        }
        const fd = self.funcs.get(name).?.data.function_def;
        // Los parámetros que la llamada no da, con el tipo de su valor por
        // omisión.
        var full = arg_types;
        var n_fixed: usize = 0;
        for (fd.params) |p| {
            if (p.is_vararg or p.is_kwarg) break;
            n_fixed += 1;
        }
        var variadic = false;
        for (fd.params) |p| if (p.is_vararg or p.is_kwarg) {
            variadic = true;
        };
        if (star_elem != null and variadic) {
            // `f(*xs)` into a function with `*args`/`**kw`: typed as that
            // direct call (the list fills the fixed parameters left and the
            // rest goes to `*args`).
            full = try argTypesAsCall(self, call, fd.params, arg_types, star_elem, true, scope);
        } else if (star_elem) |se| {
            // The fixed parameters past the explicit arguments come from
            // the list.
            if (n_fixed < arg_types.len) continue;
            full = try self.arena.alloc(*Type, n_fixed);
            for (0..n_fixed) |i| full[i] = if (i < arg_types.len) arg_types[i] else se;
            // A shorter list leaves the last parameters to their defaults
            // (or to `**kw`): those specializations too.
            var short = n_fixed;
            while (short > arg_types.len) {
                short -= 1;
                if (fd.params[short].default == null) break;
                const sf = try self.arena.alloc(*Type, n_fixed);
                for (0..n_fixed) |i| sf[i] = if (i < short) full[i] else try defaultOrKwType(self, call, fd.params[i], scope);
                const smangled = try instances.mangle(self, name, sf);
                try recordFnFlow(self, name, smangled, call.data.call, sf);
                const n_i = self.instances.items.len;
                const n_m = self.methods.items.len;
                const act_mark = self.pending_activations.items.len;
                const st = self.trying_fn_value;
                self.trying_fn_value = true;
                const sp_res = instances.specializeNamed(self, name, sf, line, col);
                self.trying_fn_value = st;
                if (sp_res) |sp| {
                    try self.commitPendingActivations(act_mark, false);
                    try targets.append(self.arena, .{ .func = name, .spec = sp.name, .nargs = short });
                } else |e| {
                    if (e == MonoError.OutOfMemory) return e;
                    self.rollbackSpec(n_i, n_m, act_mark);
                    self.diag = null;
                }
            }
        } else if (variadic) {
            // `*args`/`**kw` take their packed types, built as for a direct
            // call whose arguments have these types.
            full = try argTypesAsCall(self, call, fd.params, arg_types, null, false, scope);
        } else if (n_fixed > arg_types.len) {
            full = try self.arena.alloc(*Type, n_fixed);
            for (0..n_fixed) |i| {
                full[i] = if (i < arg_types.len) arg_types[i] else try walkExpr(self, fd.params[i].default.?, scope);
            }
        }
        // Which function the value holds is not known here: each candidate
        // takes the arguments as values of any type (a candidate that does
        // not take these is Python's TypeError when it runs, not a
        // specialization for types it never gets).
        if (flow == null and star_elem == null and !variadic) {
            const dyn = try self.arena.alloc(*Type, full.len);
            for (dyn) |*d| d.* = try self.store.mkDynamic();
            full = dyn;
        }
        // Una candidata que no admite estos tipos (`saludar(7)` con
        // `"hola " + nombre`) sería un TypeError en ejecución si se llamara:
        // se deshace lo que dejó a medias y esa rama no se especializa.
        const fmangled = try instances.mangle(self, name, full);
        try recordFnFlow(self, name, fmangled, call.data.call, full);
        const n_inst = self.instances.items.len;
        const n_meth = self.methods.items.len;
        const act_mark = self.pending_activations.items.len;
        const saved_trying = self.trying_fn_value;
        self.trying_fn_value = true;
        const spec = instances.specializeNamed(self, name, full, line, col);
        self.trying_fn_value = saved_trying;
        const sp = spec catch |e| {
            if (e == MonoError.OutOfMemory) return e;
            self.rollbackSpec(n_inst, n_meth, act_mark);
            self.diag = null;
            continue;
        };
        try self.commitPendingActivations(act_mark, false);
        try ok.append(self.arena, name);
        try targets.append(self.arena, .{ .func = name, .spec = sp.name, .nargs = full.len });
        const rt = sp.ret;
        if (ret) |r| {
            if (!r.eql(rt)) {
                // `int` from one and `float` from another: each keeps its
                // own (Python prints `1`, not `1.0`), so dynamic.
                ret = if (r.kind == rt.kind and r.isNumeric()) instances.widen(self, r, rt) else try self.store.mkDynamic();
            }
        } else ret = rt;
    }
    if (known == null) try self.fn_call_cands.put(self.arena, key, ok.items);
    call.fn_targets = targets.items;
    return ret orelse self.store.mkVoid();
}

// ── Callbacks de C ────────────────────────────────────────────────


/// El tipo `Callable[[A], R]` (callback de C) de un parámetro, si lo es.
pub fn callbackParamType(self: *Monomorphizer, fd: ast.FunctionDef, i: usize) ?*Type {
    if (i >= fd.params.len) return null;
    const an = fd.params[i].type_annot orelse return null;
    const t = (types.parseAnnotation(self.store, an) catch return null) orelse return null;
    if (t.kind != .func or t.ret == null) return null;
    return t;
}


/// `SDL_AddTimer(10, mi_funcion, None)`: la función que se pasa a un
/// parámetro `Callable[[A, B], R]` se especializa con esos tipos, que son los
/// que le dará C. El generador emite el trampolín con convención de C.
pub fn specializeCallbacks(self: *Monomorphizer, callee: []const u8, c: ast.Call, line: usize, col: usize) MonoError!void {
    const fd = (self.funcs.get(callee) orelse return).data.function_def;
    // Solo una función de C (`extern:`): en una de Python, `Callable[...]`
    // es una anotación más.
    if (!instances.isExternDecl(fd)) return;
    for (c.args, 0..) |a, i| {
        const cb = callbackParamType(self, fd, i) orelse continue;
        if (a.kind != .identifier or !self.funcs.contains(a.data.identifier.name)) {
            return self.fail("a C callback must be a module-level function passed by name", a.line, a.col, MonoError.TypeMismatch);
        }
        _ = try instances.specialize(self, a.data.identifier.name, cb.params, line, col);
    }
}

/// Is the parameter (position `i`, or the one named `kw`) of function or
/// class `callee` annotated `Any`?
fn anyParam(self: *Monomorphizer, callee: []const u8, i: usize, kw: ?[]const u8) bool {
    var ps: []const ast.Param = &.{};
    var off: usize = 0;
    if (self.funcs.get(callee)) |f| {
        ps = f.data.function_def.params;
    } else if (self.classes.get(callee)) |cn| {
        for (cn.data.class_def.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, "__init__")) {
            ps = m.data.function_def.params;
            off = 1;
        };
    } else return false;
    var p: ?ast.Param = null;
    if (kw) |k| {
        for (ps) |q| if (std.mem.eql(u8, q.name, k) and !q.is_vararg and !q.is_kwarg) {
            p = q;
        };
    } else if (i + off < ps.len and !ps[i + off].is_vararg and !ps[i + off].is_kwarg) p = ps[i + off];
    // Gathered by `*args`/`**kwargs`: passed on as a dynamic value.
    if (p == null) {
        for (ps) |q| if ((kw != null and q.is_kwarg) or (kw == null and q.is_vararg)) return true;
    }
    const q = p orelse return false;
    const an = q.type_annot orelse return false;
    return std.mem.eql(u8, an, "Any") or std.mem.endsWith(u8, an, ".Any") or std.mem.endsWith(u8, an, "__Any");
}

/// `Thread(target=f, args=(a, b), kwargs={"k": v})` (and `Process`): the
/// call the thread makes, `f(a, b, k=v)`, and the place of `target` among
/// the keyword arguments. Null without a target, or when `args`/`kwargs`
/// are not written out (a tuple, a dict with string keys).
pub fn targetCall(self: *Monomorphizer, c: ast.Call) std.mem.Allocator.Error!?struct { call: *Node, target: usize } {
    var target: ?usize = null;
    var args: []*Node = &.{};
    var kwargs = std.ArrayListUnmanaged(ast.KwArg).empty;
    for (c.kwargs, 0..) |kw, i| {
        if (std.mem.eql(u8, kw.name, "target")) target = i;
        if (std.mem.eql(u8, kw.name, "args")) {
            if (kw.value.kind != .tuple) return null;
            args = kw.value.data.tuple.elements;
        }
        if (std.mem.eql(u8, kw.name, "kwargs")) {
            if (kw.value.kind != .dict) return null;
            for (kw.value.data.dict.entries) |e| {
                if (e.key.kind != .string_literal) return null;
                try kwargs.append(self.arena, .{ .name = e.key.data.string_literal.value, .value = e.value });
            }
        }
    }
    const ti = target orelse return null;
    const t = c.kwargs[ti].value;
    const call = try self.arena.create(Node);
    call.* = .{ .kind = .call, .line = t.line, .col = t.col, .file = t.file, .data = .{ .call = .{ .callee = t, .args = args, .kwargs = kwargs.items } } };
    return .{ .call = call, .target = ti };
}
