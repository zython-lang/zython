//! Types of names and attributes (`x`, `obj.attr`, class variables,
//! optionals unwrapped with Python's AttributeError), lambdas, `yield`.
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
const binOpSymbol = @import("expr_operators.zig").binOpSymbol;
const pyTypeName = @import("expr_operators.zig").pyTypeName;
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
const walkBinaryOpExpr = @import("expr_operators.zig").walkBinaryOpExpr;
const walkUnaryOpExpr = @import("expr_operators.zig").walkUnaryOpExpr;
const walkListExpr = @import("expr_containers.zig").walkListExpr;
const walkIndexExpr = @import("expr_containers.zig").walkIndexExpr;
const walkSliceExpr = @import("expr_containers.zig").walkSliceExpr;
const walkDictExpr = @import("expr_containers.zig").walkDictExpr;
const walkSetExpr = @import("expr_containers.zig").walkSetExpr;
const walkListCompExpr = @import("expr_containers.zig").walkListCompExpr;
const walkDictCompExpr = @import("expr_containers.zig").walkDictCompExpr;
const walkCallExpr = @import("expr_calls.zig").walkCallExpr;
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

/// A module's name read from a function: what it holds over the whole
/// module (it may be bound again after the function is defined, or not be
/// bound yet where this walk is). Null for a name the function binds, or
/// outside a function.
pub fn moduleNameInFunction(self: *Monomorphizer, name: []const u8, scope: *Scope) ?*Type {
    const in_function = self.cur_mangled.len > 0 or self.cur_method_class != null;
    if (!in_function) return null;
    const owner = scope.owner(name);
    if (owner != null and owner != self.module_scope) return null;
    if (!self.module_names.contains(name)) return null;
    return self.moduleVarHint(name);
}

const class_aliases = &@import("../../desugar/classes.zig").class_aliases;

/// The classes an alias bound read as a value: values, as their names read so.
pub fn classAliasValues(self: *Monomorphizer, cs: []const []const u8) MonoError!void {
    for (cs) |cn| if (self.classes.contains(cn) and !self.inactive_classes.contains(cn) and !self.class_values.contains(cn)) {
        if (@import("../instances.zig").trace_dyn) mono.dbgPrint("zy: class value {s} (by an alias) in {s}\n", .{ cn, self.cur_mangled });
        try self.class_values.put(self.arena, cn, {});
        try self.noteClassValSite(cn);
        try self.needsModuleOf(cn);
    };
}

/// `.identifier` in `walkExprInner`.
pub fn walkIdentifierExpr(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!*Type {
    const name = node.data.identifier.name;
    // A class's name read as a value: reached, its constructor is made
    // (`specializeCtors`).
    // A module's object read: it can be a value (`objectsReachable`).
    // (A new one: the dynamic calls and the names decided before may reach
    // its functions, a full pass, as a module that starts to run.)
    if (std.mem.endsWith(u8, name, "zy_modobj")) {
        const pfx = name[0 .. name.len - "zy_modobj".len];
        const g = try self.modobj_read.getOrPut(self.arena, pfx);
        if (!std.mem.startsWith(u8, self.cur_mangled, "__zy_import_one")) {
            try self.explicit_modobj_read.put(self.arena, pfx, {});
        }
        if (!g.found_existing) self.lazy_activations += 1;
        if (!g.found_existing and @import("../instances.zig").trace_dyn) mono.dbgPrint("zy: module object {s} read in {s} (file {d} line {d})\n", .{ name, self.cur_mangled, node.file, node.line });
        // (It holds its aliases of classes: those classes are values.)
        if (!g.found_existing) {
            var ait = class_aliases.iterator();
            while (ait.next()) |e| if (self.blockOf(e.key_ptr.*)) |p| if (std.mem.eql(u8, p, g.key_ptr.*)) try classAliasValues(self, e.value_ptr.items);
        }
    }
    if (node.class_value and self.classes.contains(name)) {
        if (@import("../instances.zig").trace_dyn and !self.class_values.contains(name)) { mono.dbgPrint("zy: class value {s} in {s} (file {d} line {d})\n", .{ name, self.cur_mangled, node.file, node.line }); }
        try self.class_values.put(self.arena, name, {});
        try self.noteClassValSite(name);
        // (Its class statement has run: its module's code.)
        try self.needsModuleOf(name);
    }
    // An alias of classes read as a value (desugar `classValueFactories`):
    // each class it takes is one.
    if (node.class_value and !self.classes.contains(name)) if (class_aliases.get(name)) |cs| try classAliasValues(self, cs.items);
    const is_write_idx_target = self.write_index_target != null and self.write_index_target.? == node;
    if (moduleNameInFunction(self, name, scope)) |h| {
        if (!is_write_idx_target) try self.noteGlobalRead(name);
        if (Monomorphizer.isMutableGlobalType(h)) try self.noteGlobalWrite(name);
        return h;
    }
    // A variable of this function that a `def` inside rebinds (`nonlocal`,
    // a cell): any call may have changed it, so it is read as declared (what
    // every binding can leave in it), not as the last assignment here left
    // it (`name = None`, then `opener()` stores a str in it).
    if (self.cur_body.len > 0) if (self.decl_nodes.get(name)) |d| {
        const key = @intFromPtr(self.cur_body.ptr);
        const cells = self.cell_names_memo.get(key) orelse blk: {
            const c = try @import("stmt_control.zig").cellNames(self, self.cur_body);
            try self.cell_names_memo.put(self.arena, key, c);
            break :blk c;
        };
        for (cells) |c| if (std.mem.eql(u8, c, name)) {
            if (self.varHint(name, d)) |h| return h;
        };
    };
    if (scope.lookup(name)) |vi| {
        if (self.module_scope != null and self.isModuleOwner(scope.owner(name)) and (self.module_scope.?.vars.contains(name) or self.module_names.contains(name))) {
            if (!is_write_idx_target) try self.noteGlobalRead(name);
            if (Monomorphizer.isMutableGlobalType(vi.ty)) try self.noteGlobalWrite(name);
        }
        return vi.ty;
    }
    // Module-level variable read from inside a function.
    if (self.module_scope) |ms| {
        if (ms.lookup(name)) |vi| {
            if (!is_write_idx_target) try self.noteGlobalRead(name);
            if (Monomorphizer.isMutableGlobalType(vi.ty)) try self.noteGlobalWrite(name);
            return vi.ty;
        }
    }
    // Una constante de math usada como valor.
    if (try arrmod.symValueType(self.store, name)) |t| return t;
    // A type of `collections` as a value (`factory = defaultdict`): its
    // class object, the one `type(x)` names (codegen `__zy_builtin_type`),
    // which builds through its constructor (`collections.factoryDefs`).
    if (collmod.which(name) != null) {
        try self.builtin_value_nodes.put(self.arena, node, {});
        try self.class_values.put(self.arena, name, {});
        try self.noteClassValSite(name);
        return self.store.mkDynamic();
    }
    // A built-in module constant (`math.pi`) or function reference.
    if (stdlib.findSymbol(name)) |mem| {
        if (mem.value != null or mem.attr) return instances.stdlibType(self, mem, &.{});
        return self.store.mkUnknown();
    }
    if (std.mem.eql(u8, name, "NotImplemented")) return self.store.mkNotImplemented();
    if (std.mem.eql(u8, name, "Ellipsis")) return self.store.mkEllipsis();
    // A bare class name is a reference to the class itself, used to
    // dispatch @staticmethod / @classmethod calls like `Class.m(...)`.
    if (self.classes.contains(name)) return self.store.mkClassRef(name);
    // Una función usada como valor (ver collectFnValues).
    // It carries the function's name: a function that receives it is
    // specialized for that function (see `recordFnFlow`); the name
    // does not take part in type equality.
    if (self.fn_value_nodes.contains(node)) {
        try @import("function_values.zig").addFnValue(self, name);
        const ft = try self.store.mkFunc();
        ft.class_name = name;
        return ft;
    }
    if (self.funcs.contains(name)) return self.store.mkUnknown();
    // Una referencia a función ya reescrita a su especialización
    // (`target=f` de un hilo) en una pasada anterior.
    if (self.funcs.contains(self.identBase(node))) return self.store.mkUnknown();
    // A built-in exception class as a value (`cat = UserWarning`), a native
    // module's too (`json.JSONDecodeError`, its name as the linker writes it).
    if (@import("../../excnames.zig").macroOf(name) != null)
        return self.store.mkInstance("__ZyExcClass");
    if (if (@import("../../pybuiltins.zig").find(name)) |b| b.kind != .value else false) {
        try self.builtin_value_nodes.put(self.arena, node, {});
        return self.store.mkDynamic();
    }
    if (typechecker.isBuiltin(name)) return self.store.mkUnknown();
    // A module name bound later in the module (read by a function when it
    // runs): what that binding holds.
    if (self.module_names.contains(name)) {
        const h = self.moduleVarHint(name);
        if (!is_write_idx_target) try self.noteGlobalRead(name);
        if (h == null or Monomorphizer.isMutableGlobalType(h.?)) try self.noteGlobalWrite(name);
        return h orelse self.store.mkUnknown();
    }
    // Bound nowhere: Python's NameError when the read runs.
    const callee = try self.arena.create(Node);
    callee.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "__zy_sys___zy_undefined" } } };
    const lit = try self.arena.create(Node);
    lit.* = .{ .kind = .string_literal, .line = node.line, .col = node.col, .file = node.file, .data = .{ .string_literal = .{ .value = ast.displayName(name) } } };
    const args = try self.arena.alloc(*Node, 1);
    args[0] = lit;
    node.kind = .call;
    node.data = .{ .call = .{ .callee = callee, .args = args } };
    return walkExpr(self, node, scope);
}


/// `.member` in `walkExprInner`.
pub fn walkMemberExpr(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!*Type {
    // (Read where the program runs: the functions' annotations are made.)
    if (std.mem.eql(u8, node.data.member.name, "__annotate__") or std.mem.eql(u8, node.data.member.name, "__annotations__")) self.annotations_read = true;
    // `super().prop`: the parent's property, read by its getter.
    if (isSuperCall(node.data.member.target)) if (self.cur_self_class) |inst_class| {
        const mname = node.data.member.name;
        const after = self.cur_method_class orelse inst_class;
        const found_opt = if (classes.superFrom(node.data.member.target)) |from|
            classes.classMethodFrom(self, inst_class, from, mname)
        else
            classes.classMethodAfter(self, inst_class, after, mname);
        if (found_opt) |found| if (classes.hasDecorator(found.node.data.function_def.decorators, "property")) {
            const mem = try self.arena.create(Node);
            mem.* = node.*;
            node.* = .{ .kind = .call, .line = node.line, .col = node.col, .file = node.file, .data = .{ .call = .{ .callee = mem, .args = &.{} } } };
            return walkExpr(self, node, scope);
        };
    };
    // `queue.Queue.__module__` / `__name__` / `__qualname__` of a member of
    // a native module (a function, or a type its constructor stands for):
    // known when compiling, its module's name and its own.
    if (node.data.member.target.kind == .identifier) {
        const an = node.data.member.name;
        const want_mod = std.mem.eql(u8, an, "__module__");
        if (want_mod or std.mem.eql(u8, an, "__name__") or std.mem.eql(u8, an, "__qualname__")) {
            const tn = node.data.member.target.data.identifier.name;
            if (scope.lookup(tn) == null and std.mem.startsWith(u8, tn, "__zy_")) if (stdlib.ownerOfSymbol(tn)) |o| {
                const txt = if (want_mod) o.module else o.name;
                node.* = .{ .kind = .string_literal, .line = node.line, .col = node.col, .file = node.file, .data = .{ .string_literal = .{ .value = txt } } };
                return self.store.mkString();
            };
        }
    }
    // `f.__name__` / `__qualname__` / `__doc__` of a lambda or a nested
    // def held as a value: its name ("<lambda>") and its docstring.
    {
        const an = node.data.member.name;
        if (std.mem.eql(u8, an, "__name__") or std.mem.eql(u8, an, "__qualname__") or std.mem.eql(u8, an, "__doc__")) {
            if (@import("type_rules.zig").quietType(self, node.data.member.target, scope)) |qt| if (qt.kind == .closure and qt.lambda_node != null) {
                _ = try walkExpr(self, node.data.member.target, scope);
                if (!std.mem.eql(u8, an, "__doc__")) return self.store.mkString();
                // (What the program may set it to: any value.)
                return self.store.mkDynamic();
            };
        }
    }
    // `func.__annotations__`: names to what each annotation evaluates to
    // (a class, a generic alias, a union, a text), without walking the
    // function-name target (functions aren't values here).
    if (std.mem.eql(u8, node.data.member.name, "__annotations__") and
        node.data.member.target.kind == .identifier and
        self.funcs.contains(node.data.member.target.data.identifier.name))
    {
        return self.store.mkDict(try self.store.mkString(), try self.store.mkDynamic());
    }
    // `f.__name__` of a function value: text.
    if (std.mem.eql(u8, node.data.member.name, "__name__") or std.mem.eql(u8, node.data.member.name, "__qualname__")) {
        if (node.data.member.target.kind == .identifier) if (scope.lookup(node.data.member.target.data.identifier.name)) |vi| {
            if (vi.ty.kind == .func and vi.ty.ret == null) {
                _ = try walkExpr(self, node.data.member.target, scope);
                return self.store.mkString();
            }
        };
    }
    // `type(x).__name__`: el nombre del tipo, un texto.
    if (ast.isTypeNameAccess(node)) {
        _ = try walkExpr(self, node.data.member.target, scope);
        return self.store.mkString();
    }
    var tt_raw = try walkExpr(self, node.data.member.target, scope);
    // `x.__class__` of a built-in value (a str, a number, a list): its
    // type, as `type(x)` gives it.
    if (std.mem.eql(u8, node.data.member.name, "__class__") and switch (tt_raw.kind) {
        .string, .int, .float, .bool, .bytes, .bytearray, .list, .dict, .set, .tuple, .none, .range => true,
        else => false,
    }) {
        const callee = try self.arena.create(Node);
        callee.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "type" } } };
        const args = try self.arena.alloc(*Node, 1);
        args[0] = node.data.member.target;
        node.* = .{ .kind = .call, .line = node.line, .col = node.col, .file = node.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
        return walkExpr(self, node, scope);
    }
    // `s.start` / `s.stop` / `s.step` of a slice object: an int or None.
    if (tt_raw.kind == .slice and (std.mem.eql(u8, node.data.member.name, "start") or std.mem.eql(u8, node.data.member.name, "stop") or std.mem.eql(u8, node.data.member.name, "step")))
        return try self.store.mkOptional(try self.store.mkInt(64, true));
    // `g.gi_running` / `g.gi_suspended` / `g.gi_frame` of a generator: read from its
    // state when it runs (`__zy_gi_running()`, `__zy_gi_frame()`).
    if (tt_raw.kind == .generator and (std.mem.eql(u8, node.data.member.name, "gi_running") or std.mem.eql(u8, node.data.member.name, "gi_suspended") or std.mem.eql(u8, node.data.member.name, "gi_frame"))) {
        const mem = try self.arena.create(Node);
        mem.* = node.*;
        mem.data.member.name = if (node.data.member.name[3] == 'r') "__zy_gi_running" else if (node.data.member.name[3] == 's') "__zy_gi_suspended" else "__zy_gi_frame";
        node.* = .{ .kind = .call, .line = node.line, .col = node.col, .file = node.file, .data = .{ .call = .{ .callee = mem, .args = &.{} } } };
        return walkExpr(self, node, scope);
    }
    // An attribute of an array of `math` that may be None (a field set to
    // None first): of the array (None: Python's AttributeError).
    if (optPayload(tt_raw)) |pl| if (arrmod.ndOf(pl) != null) {
        tt_raw = try unwrapOptNode(self, &node.data.member.target, tt_raw, node.data.member.name, true);
    };
    // The attribute of an object or class reads its class's fields and
    // class variables.
    if (tt_raw.kind == .instance or (tt_raw.kind == .optional and tt_raw.elem != null and tt_raw.elem.?.kind == .instance)) {
        const oc = if (tt_raw.kind == .optional) tt_raw.elem.? else tt_raw;
        try self.noteDep('f', oc.class_name);
    }
    // An attribute of a value that is always None here, not one None has:
    // Python's AttributeError when it runs.
    const only_none = tt_raw.kind == .none or (tt_raw.kind == .optional and (tt_raw.elem == null or tt_raw.elem.?.kind == .void or tt_raw.elem.?.kind == .none));
    if (only_none and self.unknown_dynamic) {
        const an = node.data.member.name;
        const has = for (@import("../../codegen/builtin_dir.zig").names("NoneType").?) |x| {
            if (std.mem.eql(u8, x, an)) break true;
        } else false;
        if (!has) return @import("expr_containers.zig").runtimeAttrError(self, node, scope, try std.fmt.allocPrint(self.arena, "'NoneType' object has no attribute '{s}'", .{an}));
    }
    // The same for a value of a built-in type (`n._sign` of an int). (Not a
    // list or dict: a deque or a Counter is one too, with more.)
    if (self.unknown_dynamic) switch (tt_raw.kind) {
        .int, .float, .string, .set, .tuple, .bytes => {
            const tn = @import("expr_operators.zig").pyTypeName(tt_raw);
            const an = node.data.member.name;
            if (@import("../../codegen/builtin_dir.zig").names(tn)) |ns| {
                const has = for (ns) |x| {
                    if (std.mem.eql(u8, x, an)) break true;
                } else false;
                if (!has) return @import("expr_containers.zig").runtimeAttrError(self, node, scope, try std.fmt.allocPrint(self.arena, "'{s}' object has no attribute '{s}'", .{ tn, an }));
            }
        },
        else => {},
    };
    // `d.maxlen` de un `deque`.
    if (tt_raw.kind == .list and std.mem.eql(u8, node.data.member.name, "maxlen")) return self.store.mkOptional(try self.store.mkInt(64, true));
    // `d.default_factory` of a `defaultdict` (None for another dict).
    if (tt_raw.kind == .dict and std.mem.eql(u8, node.data.member.name, "default_factory")) return self.store.mkDynamic();
    // Leer un atributo a través de un valor opcional (`raiz.izq` con
    // `raiz: ?*Nodo`) mira el objeto de dentro: en Python eso es un
    // AttributeError si es None, no un tipo distinto.
    const tt = if (tt_raw.kind == .optional and tt_raw.elem != null)
        tt_raw.elem.?
    else
        tt_raw;
    // `C.__new__` as a value: the class's own `__new__` (desugar
    // `newMethods` named it `zy__new`).
    if (tt.kind == .instance and tt.is_class_ref and std.mem.eql(u8, node.data.member.name, "__new__") and
        classes.classMethod(self, tt.class_name, "zy__new") != null) node.data.member.name = "zy__new";
    // A bound method's receiver and name; its other attributes (`__func__`)
    // those of the method as a dynamic value (rt_dynmeth.zig `__ZyBound`).
    if (tt.kind == .bound) {
        if (std.mem.eql(u8, node.data.member.name, "__self__")) return tt.elem.?;
        if (std.mem.eql(u8, node.data.member.name, "__name__")) return self.store.mkString();
        if (tt_raw.kind == .bound) return self.store.mkDynamic();
    }
    // An attribute of a function value (a nested def, a lambda, a function
    // of the module): its name as defined, or what the program set on it
    // (runtime `__zy_fattr_get_try`); a nested def or lambda read so is made
    // with a dict of its own.
    if (tt.kind == .closure or tt.kind == .closure_union or tt.kind == .func) {
        const an = node.data.member.name;
        if (std.mem.eql(u8, an, "__name__") or std.mem.eql(u8, an, "__qualname__") or std.mem.eql(u8, an, "__module__")) return self.store.mkString();
        try self.markClosureFattr(tt);
        return self.store.mkDynamic();
    }
    if (try arrmod.attrType(self.store, tt, node.data.member.name)) |t| return t;
    // An attribute of a value of no fixed type: of no fixed type too.
    if (tt.kind == .dynamic) {
        const an = node.data.member.name;
        // Read by name at run time: a property of that name in any class
        // needs its getter specialized.
        // (In the program's own code: a library's internal reads would pull
        // in every property it has.)
        if (node.file == 0) try self.dyn_attr_names.put(self.arena, an, {});
        // Reading `x.m` on a dynamic value can produce a bound method
        // (`stack.callback(file.detach)`): include `m` in `bound_names` so
        // live classes defining `m` emit its entry in `__zy_eval_meths`.
        if (self.store_target != node and classes.withMethod(self, an).len > 0) {
            try self.bound_names.put(self.arena, an, {});
        }
        // (Once the types are settled: a value is dynamic for good then; in
        // an earlier pass it may only be one whose type is not known yet,
        // and the fields of every class with that name would widen for
        // nothing. The passes go on while that changes anything.)
        if (self.unknown_dynamic and instances.trace_dyn) mono.dbgPrint("zy: .{s} read on a dynamic value (file {d} line {d}, in {s})\n", .{ an, node.file, node.line, self.cur_mangled });
        if (self.unknown_dynamic) try @import("stmt_assign.zig").shareFieldIntoDynamicAs(self, null, an, node.item_read);
        return self.store.mkDynamic();
    }
    // `n.real`, `n.imag`, `n.numerator`, `n.denominator` of an int or a
    // float: the number itself, zero or one.
    if (tt.kind == .int or tt.kind == .float) {
        const an = node.data.member.name;
        const same = std.mem.eql(u8, an, "real") or (tt.kind == .int and std.mem.eql(u8, an, "numerator"));
        const zero = std.mem.eql(u8, an, "imag");
        const one = tt.kind == .int and std.mem.eql(u8, an, "denominator");
        if (same) {
            const target = node.data.member.target;
            node.* = target.*;
            return walkExpr(self, node, scope);
        }
        if (zero or one) {
            if (tt.kind == .float) {
                node.kind = .float_literal;
                node.data = .{ .float_literal = .{ .text = "0.0", .value = 0.0 } };
            } else {
                node.kind = .int_literal;
                node.data = .{ .int_literal = .{ .text = if (one) "1" else "0", .value = if (one) 1 else 0 } };
            }
            return walkExpr(self, node, scope);
        }
    }
    // A method of a builtin value taken as a value (`add = res.append`,
    // `nx = it.__next__`): bound to its receiver. Calling it is calling the
    // method on the receiver (`walkCallExpr`, `callBound`).
    // (A name its type does not have is no method of it: what it is, if
    // anything, is known when it runs, AttributeError as Python's. Bound,
    // its result would be fed back as a receiver and grow without end:
    // `default=lambda o: {"P": o.x}` of `json.dumps`.)
    const bdir: ?[]const u8 = switch (tt.kind) {
        .list => "list",
        .dict => "dict",
        .set => "set",
        .string => "str",
        .bytes => "bytes",
        .bytearray => "bytearray",
        .tuple => "tuple",
        .generator => "generator",
        .int => "int",
        .float => "float",
        .bool => "bool",
        else => null,
    };
    if (bdir) |tn| if (@import("../../codegen/builtin_dir.zig").names(tn)) |ns| {
        const nm = node.data.member.name;
        const known = for (ns) |x| {
            if (std.mem.eql(u8, x, nm)) break true;
        } else false;
        if (!known) return self.store.mkDynamic();
    };
    switch (tt.kind) {
        .list, .dict, .set, .string, .bytes, .bytearray, .tuple, .generator => return self.store.mkBound(tt, node.data.member.name),
        // (A number's: `n.__repr__`; its data, `n.real`, is read above.)
        .int, .float, .bool => return self.store.mkBound(tt, node.data.member.name),
        else => {},
    }
    // `KeyError.__mro__` / `__bases__` of a built-in exception class.
    if (node.data.member.target.kind == .identifier and
        (std.mem.eql(u8, node.data.member.name, "__mro__") or std.mem.eql(u8, node.data.member.name, "__bases__")))
    {
        const en = node.data.member.target.data.identifier.name;
        const excn = @import("../../excnames.zig");
        if (!self.classes.contains(en) and (std.mem.eql(u8, en, "BaseException") or excn.builtinParent(en) != null))
            return self.store.mkList(try self.store.mkDynamic());
    }
    // `C.__name__`, `cls.__qualname__`, `C.__module__`: textos.
    if (tt.kind == .instance and tt.is_class_ref and self.classes.contains(tt.class_name)) {
        const an = node.data.member.name;
        if (std.mem.eql(u8, an, "__name__") or std.mem.eql(u8, an, "__qualname__") or std.mem.eql(u8, an, "__module__"))
            return self.store.mkString();
        // `C.__mro__` / `C.__bases__`: tuples of type objects.
        if (std.mem.eql(u8, an, "__mro__") or std.mem.eql(u8, an, "__bases__")) {
            for (self.mro(tt.class_name)) |anc| if (self.classes.contains(anc) and !self.inactive_classes.contains(anc)) {
                try self.class_values.put(self.arena, anc, {});
                try self.noteClassValSite(anc);
            };
            return self.store.mkList(try self.store.mkDynamic());
        }
    }
    // `obj.__class__`: su clase.
    if (tt.kind == .instance and !tt.is_class_ref and self.classes.contains(tt.class_name) and
        std.mem.eql(u8, node.data.member.name, "__class__"))
    {
        if (node.class_value) try self.noteClassValue(tt);
        return self.store.mkClassRef(tt.class_name);
    }
    // `obj.__class__` of an object of the runtime: `type(obj)`, the type
    // object the runtime gives (codegen: `__zy_rt_type`).
    if (tt.kind == .instance and !tt.is_class_ref and std.mem.startsWith(u8, tt.class_name, "__Zy") and
        !std.mem.eql(u8, tt.class_name, "__ZyExcVal") and !self.classes.contains(tt.class_name) and
        std.mem.eql(u8, node.data.member.name, "__class__"))
        return self.store.mkDynamic();
    // `obj.__dict__`: sus atributos, como `vars(obj)`.
    // (`C.__dict__` of a class of the program: its namespace.)
    // (An object's: the view of its attributes that is its dict, codegen
    // `__zy_objdict`, a dynamic value.)
    if (std.mem.eql(u8, node.data.member.name, "__dict__") and tt.kind == .instance and !tt.is_class_ref)
        return self.store.mkDynamic();
    if (std.mem.eql(u8, node.data.member.name, "__dict__") and tt.kind == .instance and
        (!tt.is_class_ref or self.classes.contains(tt.class_name)))
    {
        // (A class's: its functions, taken from it, may be called by name.)
        if (tt.is_class_ref) if (self.classes.get(tt.class_name)) |cn| for (cn.data.class_def.methods) |m| {
            if (m.kind == .function_def) try self.bound_names.put(self.arena, m.data.function_def.name, {});
        };
        return self.store.mkDict(try self.store.mkString(), try self.store.mkDynamic());
    }
    // Attribute of a built-in object (`d.year`).
    if (tt.kind == .instance and std.mem.startsWith(u8, tt.class_name, "__Zy")) {
        if (stdlib.findObjAttr(tt.class_name, node.data.member.name)) |a| {
            return instances.stdlibObjAttrType(self, a);
        }
        // A caught exception: what the raised object holds.
        if (std.mem.eql(u8, tt.class_name, "__ZyExcVal")) return self.store.mkDynamic();
        return self.store.mkUnknown();
    }
    if (tt.kind == .instance) {
        const mname = node.data.member.name;
        // On an object of a hierarchy where only some classes have it as a
        // property: the getter of each of those (codegen reads by the
        // object's class); what it gives, of no fixed type.
        if (!tt.is_class_ref and tt.is_polymorphic and !classes.isProperty(self, tt.class_name, mname) and self.store_target != node) {
            var any = false;
            for (self.polySubclasses(tt.class_name)) |sub| {
                if (!classes.isProperty(self, sub, mname)) continue;
                if (classes.classMethod(self, sub, mname)) |m| {
                    _ = try classes.specializeMethodNamed(self, sub, m, try self.store.mkInstance(sub), &[_]*Type{}, node.line, node.col);
                    any = true;
                }
            }
            if (any) return self.store.mkDynamic();
        }
        // @property access: specialize the getter method (no extra
        // args) so codegen emits Class_prop, and report its return type.
        if (!tt.is_class_ref and classes.isProperty(self, tt.class_name, mname)) {
            const mutated_prop = self.isMethodMutated(tt.class_name, mname, false, tt.is_polymorphic);
            // On a value of the class or of any of its subclasses: the
            // getter each one has (codegen's dispatcher).
            if (tt.is_polymorphic) {
                try @import("../instances.zig").dispatchPoly(self, tt.class_name, mname);
                if (mutated_prop) return self.store.mkDynamic();
                return (try @import("expr_calls.zig").polyMethodRet(self, tt.class_name, mname)) orelse try self.store.mkUnknown();
            }
            if (classes.classMethod(self, tt.class_name, mname)) |m| {
                const spec = try classes.specializeMethodNamed(self, tt.class_name, m, tt, &[_]*Type{}, node.line, node.col);
                if (mutated_prop) return self.store.mkDynamic();
                // (That getter: its setter and deleter share its name.)
                for (self.methods.items) |mi| {
                    if (std.mem.eql(u8, mi.mangled_name, spec)) return mi.ret;
                }
                // Still being specialized (read while its own getter is
                // typed, through the methods it reaches): what the previous
                // pass found. Its value either way, never the method bound.
                return @import("expr_calls.zig").methodRetNamed(self, spec) orelse try self.store.mkUnknown();
            }
        }
        // `C.prop` read through the class, `prop` a property: the property
        // object (`type(C.prop)`, `C.prop.fget`), read when it runs; its getter
        // and setter for a receiver of any type are what it is made over
        // (codegen `__zy_classown`, `__zy_native_property`).
        if (tt.kind == .instance and tt.is_class_ref and self.classes.contains(tt.class_name) and self.store_target != node and
            classes.isProperty(self, tt.class_name, node.data.member.name))
        {
            const pname = node.data.member.name;
            const callee = try self.arena.create(Node);
            callee.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "__zy_class_getattr" } } };
            const nm = try self.arena.create(Node);
            nm.* = .{ .kind = .string_literal, .line = node.line, .col = node.col, .file = node.file, .data = .{ .string_literal = .{ .value = pname } } };
            const args = try self.arena.alloc(*Node, 2);
            args[0] = node.data.member.target;
            args[1] = nm;
            node.* = .{ .kind = .call, .line = node.line, .col = node.col, .file = node.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
            return walkExpr(self, node, scope);
        }
        // A field of a value of a class or any of its subclasses: of the
        // type every one of them gives it; of any type when one has it as
        // an attribute of its own (no field) or another type (the
        // generator reads it so, a branch per class).
        if (!tt.is_class_ref and tt.is_polymorphic and classes.classMethod(self, tt.class_name, mname) == null) {
            var joined: ?*Type = null;
            var mixed = false;
            for (self.polySubclasses(tt.class_name)) |sc| {
                const ft = classes.fieldType(self, sc, mname) orelse {
                    mixed = true;
                    continue;
                };
                if (joined) |j| {
                    if (!j.eql(ft)) mixed = true;
                } else joined = ft;
            }
            if (joined) |j| return if (mixed) self.store.mkDynamic() else j;
        }
        // Instance field (does not apply to a bare class reference).
        if (!tt.is_class_ref) {
            if (classes.fieldType(self, tt.class_name, mname)) |ft| {
                // Only a dynamically installed data descriptor (`property`,
                // `__set__`/`__delete__`) can override a known instance field.
                if (self.store_target != node and self.isDataDescrMutated(tt.class_name, mname)) return self.store.mkDynamic();
                return ft;
            }
        }
        // A function the class holds, read through an object: bound to it
        // (codegen `__zy_descr_get`), a value of no fixed type.
        // (Called when it runs, with dynamic values: that specialization.)
        if (!tt.is_class_ref) if (classFnAttr(self, tt.class_name, mname)) |ft| {
            if (ft.kind == .closure) try @import("expr_calls.zig").settleClosure(self, ft, scope);
            return self.store.mkDynamic();
        };
        if (classAttrWhenRuns(self, tt.class_name, mname)) |_| return self.store.mkDynamic();
        // Class variable, looked up on the class and its bases. An
        // instance field of the same name shadows it (handled above).
        if (classVarType(self, tt.class_name, mname)) |cvt| {
            if (tt.is_class_ref and Monomorphizer.isMutableGlobalType(cvt)) try self.noteEffectEscape();
            if (self.isClassAttrMutated(tt.class_name, mname)) return self.store.mkDynamic();
            return cvt;
        }
        // `e.args` de una excepción del usuario: la tupla que recibió
        // `Exception.__init__`.
        if (!tt.is_class_ref and std.mem.eql(u8, mname, "args") and classes.isExceptionClass(self, tt.class_name))
            return self.store.mkDynamic();
        // Un atributo que la clase no declara (`obj.nuevo = v` en otra
        // parte, o `setattr`): propio de cada objeto, dinámico
        // (`__ZyXattr` en el runtime; codegen `isXattr`).
        if (!tt.is_class_ref and !tt.is_polymorphic and self.classes.contains(tt.class_name) and
            classes.classMethod(self, tt.class_name, mname) == null)
            return self.store.mkDynamic();
        // A method of an object taken as a value (`f = obj.method`): bound
        // to the object. When stored (`obj.method = fn`) or dynamically mutated,
        // treat as dynamic so runtime lookup/shadowing is exact.
        if (!tt.is_class_ref and self.classes.contains(tt.class_name) and
            classes.classMethod(self, tt.class_name, mname) != null and !classes.isStaticMethod(self, tt.class_name, mname))
        {
            try self.bound_names.put(self.arena, mname, {});
            if (self.store_target == node) {
                try self.noteInstAttrMutated(tt.class_name, mname);
                return self.store.mkDynamic();
            }
            if (self.isMethodMutated(tt.class_name, mname, false, tt.is_polymorphic)) {
                return self.store.mkDynamic();
            }
            self.bound_nodes += 1;
            return self.store.mkBound(tt, mname);
        }
        // `C.m` (`cls.m`) read as a value or assigned (`C.m = fn`), or a
        // staticmethod read through an object (`obj.sm`): through `__get__` /
        // class namespace when mutated.
        if ((tt.is_class_ref or classes.isStaticMethod(self, tt.class_name, mname)) and self.classes.contains(tt.class_name) and
            !classes.isProperty(self, tt.class_name, mname) and classes.classMethod(self, tt.class_name, mname) != null)
        {
            try self.bound_names.put(self.arena, mname, {});
            if (self.store_target == node and tt.is_class_ref) {
                try self.noteClassAttrMutated(tt.class_name, mname);
            }
            return self.store.mkDynamic();
        }
        // `Point.x` of a named tuple (or of a class derived from one): the
        // field's descriptor (`_tuplegetter`), one object per field of the
        // named tuple that defines it (runtime `__zy_sys___zy_tuplegetter`).
        if (tt.is_class_ref) for (self.mro(tt.class_name)) |nt_cn| if (self.classes.get(nt_cn)) |cnode| if (cnode.data.class_def.is_namedtuple) {
            for (cnode.data.class_def.fields, 0..) |f, i| if (std.mem.eql(u8, f, mname)) {
                const key = try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ nt_cn, mname });
                const callee = try self.arena.create(Node);
                callee.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "__zy_sys___zy_tuplegetter" } } };
                const k = try self.arena.create(Node);
                k.* = .{ .kind = .string_literal, .line = node.line, .col = node.col, .file = node.file, .data = .{ .string_literal = .{ .value = key } } };
                const ix = try self.arena.create(Node);
                ix.* = .{ .kind = .int_literal, .line = node.line, .col = node.col, .file = node.file, .data = .{ .int_literal = .{ .text = try std.fmt.allocPrint(self.arena, "{d}", .{i}), .value = @intCast(i) } } };
                const args = try self.arena.alloc(*Node, 2);
                args[0] = k;
                args[1] = ix;
                node.* = .{ .kind = .call, .line = node.line, .col = node.col, .file = node.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
                return walkExpr(self, node, scope);
            };
        };
        // `C.x` (`cls.x` in a classmethod) with no `x` in the class or its
        // bases: what the program gives the class when it runs (`C.x = v`
        // elsewhere), read along its MRO then, or Python's AttributeError
        // (a classmethod specialized for a base that leaves `x` to its
        // subclasses). Stored (`cls.x = v`): into the class's namespace.
        if (tt.is_class_ref and self.classes.contains(tt.class_name) and
            (self.store_target == node or (classes.classMethod(self, tt.class_name, mname) == null and !(std.mem.startsWith(u8, mname, "__") and std.mem.endsWith(u8, mname, "__")))))
        {
            if (self.store_target == node) try self.noteClassAttrMutated(tt.class_name, mname);
            return self.store.mkDynamic();
        }
    }
    // A special attribute the class (or None) has from its type and the
    // program does not define (`C.__init_subclass__`, `C.__new__`,
    // `None.__new__`): the object's, read when it runs
    // (`__zy_class_getattr`).
    {
        const mname = node.data.member.name;
        const special = std.mem.startsWith(u8, mname, "__") and std.mem.endsWith(u8, mname, "__");
        // (One its body binds is its own, typed with its other variables:
        // `C.__dataclass_fields__`.)
        if (special and self.store_target != node and (tt.kind == .none or (tt.kind == .instance and tt.is_class_ref and self.classes.contains(tt.class_name) and !bodyBinds(self, tt.class_name, mname)))) {
            const callee = try self.arena.create(Node);
            callee.* = .{ .kind = .identifier, .line = node.line, .col = node.col, .file = node.file, .data = .{ .identifier = .{ .name = "__zy_class_getattr" } } };
            const nm = try self.arena.create(Node);
            nm.* = .{ .kind = .string_literal, .line = node.line, .col = node.col, .file = node.file, .data = .{ .string_literal = .{ .value = mname } } };
            const args = try self.arena.alloc(*Node, 2);
            args[0] = node.data.member.target;
            args[1] = nm;
            node.* = .{ .kind = .call, .line = node.line, .col = node.col, .file = node.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
            return walkExpr(self, node, scope);
        }
    }
    return self.store.mkUnknown();
}


/// `.lambda_expr` in `walkExprInner`.
pub fn walkLambdaExpr(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!*Type {
    // A lambda's parameter types are only known at the call site, so
    // here we just record the node and leave params/return unresolved.
    // The concrete return type is computed when the closure is called.
    const lam = node.data.lambda_expr;
    // El tipo de una pasada anterior (el mismo `__ZyClosureN`: un campo
    // o un retorno que lo nombra tiene que coincidir con la lambda).
    // (`priorType`: also what an earlier walk of this body copy gave it.)
    if (@import("type_rules.zig").priorType(self, node)) |existing| {
        if (existing.kind == .closure and existing.lambda_node == @as(*anyopaque, @ptrCast(node))) {
            for (lam.params) |p| {
                if (p.default) |d| _ = try walkExpr(self, d, scope);
            }
            try self.noteClosureProduced(existing.closure_id);
            return existing;
        }
    }
    const params = try self.arena.alloc(*Type, lam.params.len);
    for (params) |*p| p.* = try self.store.mkUnknown();
    // Resolve default-value expressions so codegen can emit them with
    // the correct boxing (e.g. an int default becomes `ZyInt.fromI64`).
    for (lam.params) |p| {
        if (p.default) |d| _ = try walkExpr(self, d, scope);
    }
    const ret = try self.store.mkUnknown();
    const clo = try self.store.mkClosure(@ptrCast(node), params, ret);
    try self.noteClosureProduced(clo.closure_id);
    // Lo que ve al definirse (una lambda que sale de su función y se
    // llama fuera sigue leyendo las variables que capturó).
    const snap = try self.arena.create(Scope);
    snap.* = .{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = null, .def_in = self.cur_mangled };
    var s: ?*Scope = scope;
    while (s) |sc| {
        if ((self.module_scope != null and sc == self.module_scope.?) or sc.is_mod_snap) snap.is_mod_snap = true;
        var vit = sc.vars.iterator();
        while (vit.next()) |e| {
            if (!snap.vars.contains(e.key_ptr.*)) try snap.vars.put(e.key_ptr.*, e.value_ptr.*);
        }
        s = sc.parent;
    }
    clo.def_scope = @ptrCast(snap);
    return clo;
}


/// `.yield_expr` in `walkExprInner`.
pub fn walkYieldExpr(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!*Type {
    // `yield from sub` — delegate to a sub-iterable.
    if (node.data.yield_expr.is_from) {
        if (node.data.yield_expr.value) |sub0| {
            var sub = sub0;
            var sub_ty = try walkExpr(self, sub, scope);
            // An object that iterates with its own `__iter__`: delegate to
            // what `__iter__()` returns.
            if (sub_ty.kind == .instance and !sub_ty.is_class_ref and classes.classMethod(self, sub_ty.class_name, "__iter__") != null) {
                const mem = try self.arena.create(Node);
                mem.* = .{ .kind = .member, .line = sub.line, .col = sub.col, .file = sub.file, .data = .{ .member = .{ .target = sub, .name = "__iter__" } } };
                const call = try self.arena.create(Node);
                call.* = .{ .kind = .call, .line = sub.line, .col = sub.col, .file = sub.file, .data = .{ .call = .{ .callee = mem, .args = &.{} } } };
                node.data.yield_expr.value = call;
                sub = call;
                sub_ty = try walkExpr(self, sub, scope);
            }
            const elem_ty: *Type = if (sub_ty.kind == .generator and sub_ty.elem != null)
                sub_ty.elem.?
            else if (sub_ty.kind == .list and sub_ty.elem != null)
                sub_ty.elem.?
            else
                // Any iterable: a range, a string, a set, a dict...
                iterElemMono(self, sub_ty);
            if (self.cur_gen_elem) |existing| {
                if (existing.kind == .void or existing.kind == .unknown) {
                    self.cur_gen_elem = elem_ty;
                } else if (!existing.eql(elem_ty) and elem_ty.kind != .unknown) {
                    self.cur_gen_elem = try instances.unifyElem(self, existing, elem_ty);
                }
            } else {
                self.cur_gen_elem = elem_ty;
            }
            // `r = yield from gen()`: what the sub-generator returns.
            if (sub_ty.kind == .generator) if (sub_ty.ret) |rt| return rt;
        }
        return self.store.mkVoid();
    }
    // Infer the yielded value's type and unify it into the current
    // generator's element type.
    if (node.data.yield_expr.value) |v| {
        const yt = try walkExpr(self, v, scope);
        if (yt.kind != .unknown) {
            if (self.cur_gen_elem) |existing| {
                if (existing.kind == .void) {
                    self.cur_gen_elem = yt;
                } else if (!existing.eql(yt)) {
                    // Dos `yield` del mismo generador unifican como
                    // unifica todo lo demás: dos listas por dentro, dos
                    // números ensanchando. Antes solo valían los
                    // números, así que `yield lote` en dos sitios —con
                    // el primero todavía sin cerrar su elemento— se
                    // declaraba incompatible consigo mismo.
                    // Values of several types: a dynamic element, as
                    // a list that mixes types.
                    self.cur_gen_elem = try instances.unifyElem(self, existing, yt);
                }
            } else {
                self.cur_gen_elem = yt;
            }
        }
    }
    // `x = yield v`: lo que llega con `.send(...)`, del mismo tipo que
    // lo que el generador produce (el generador guarda `__sent` así).
    // (Or None: what `next()` and a `for` send, as in Python.)
    if (self.send_dyn) return self.store.mkDynamic();
    if (self.cur_gen_elem) |ge| if (ge.kind != .void and ge.kind != .unknown) {
        // (A generator that yields None, `x = yield avg` with `avg` still
        // None: that says nothing of what is sent, a value of any type.)
        if (ge.kind == .none or (ge.kind == .optional and (ge.elem == null or ge.elem.?.kind == .void or ge.elem.?.kind == .none)))
            return self.store.mkDynamic();
        if (ge.kind == .dynamic or ge.kind == .optional) return ge;
        return self.store.mkOptional(ge);
    };
    // Un generador cuyos `yield` no llevan valor: lo que llegue con
    // `.send(v)` puede ser cualquier cosa (el generador lo guarda dinámico).
    if (node.data.yield_expr.value == null) return self.store.mkDynamic();
    return self.store.mkUnknown();
}


/// A function the class holds as a class variable (`scale = lambda self,
/// k: ...`), not a method and not shadowed by a field of its objects:
/// through an object it binds to it, Python's descriptor rule (as the
/// runtime's `__zy_descr_get`). Its type, or null. Mono and codegen both
/// decide by this. A built-in function (`concat_path = operator.add`, of
/// a module standing for a C module) does not bind (`isBuiltinFn`); a
/// function value that may be one of several (an
/// unnamed `func`) is decided when it runs (`classAttrWhenRuns`).
pub fn classFnAttr(self: *Monomorphizer, class_name: []const u8, name: []const u8) ?*Type {
    const t = classAttr(self, class_name, name) orelse return null;
    if (t.kind == .closure) return t;
    if (t.kind == .func and t.class_name.len > 0 and !@import("../../desugar/classes.zig").isBuiltinFn(t.class_name)) return t;
    return null;
}

/// A class variable read through `__zy_descr_get` when it runs, through
/// the class or an object: of no fixed type (it may hold a descriptor,
/// `staticmethod(f)`, or a function), or a function value that may be one
/// of several (bound unless a built-in, `ZyFn.__zy_fn_builtin`). Its type,
/// or null. Mono and codegen both decide by this.
/// Does the body of the class (or of a base) bind `name` (`name = v`)?
fn bodyBinds(self: *Monomorphizer, class_name: []const u8, name: []const u8) bool {
    for (classes.mro(self, class_name)) |cn| if (self.classes.get(cn)) |node| {
        for (node.data.class_def.class_attrs) |ca| if (ca.kind == .assign and ca.data.assign.target_node == null and
            !ca.data.assign.bare_annot and std.mem.eql(u8, ca.data.assign.target, name)) return true;
    };
    return false;
}

pub fn classAttrWhenRuns(self: *Monomorphizer, class_name: []const u8, name: []const u8) ?*Type {
    const t = classAttr(self, class_name, name) orelse return null;
    return if (t.kind == .dynamic or (t.kind == .func and t.class_name.len == 0)) t else null;
}

/// What a class variable holds, read through the class or one of its
/// objects (not a method, not shadowed by a field of the objects): its
/// type.
pub fn classAttr(self: *Monomorphizer, class_name: []const u8, name: []const u8) ?*Type {
    if (!self.classes.contains(class_name)) return null;
    if (classes.classMethod(self, class_name, name) != null) return null;
    if (self.class_fields.get(class_name)) |fm| if (fm.contains(name)) return null;
    return classVarType(self, class_name, name);
}

/// Look up the type of a class variable on `class_name` or any of its base
/// classes, or null if no such class variable exists.
pub fn classVarType(self: *Monomorphizer, class_name: []const u8, name: []const u8) ?*Type {
    const cvm = classVarMap(self, class_name, name) orelse return null;
    return cvm.get(name);
}


/// El mapa de variables de clase (de `class_name` o de la base que la
/// declara, por su MRO: también una base que no es la primera) que tiene
/// `name`, o null.
pub fn classVarMap(self: *Monomorphizer, class_name: []const u8, name: []const u8) ?*mono.FieldMap {
    for (classes.mro(self, class_name)) |cn| {
        self.noteDep('f', cn) catch {};
        if (self.class_vars.get(cn)) |cvm| {
            if (cvm.contains(name)) return cvm;
        }
    }
    return null;
}


/// El contenido de un opcional que se puede usar como valor, o null.
pub fn optPayload(t: *Type) ?*Type {
    if (t.kind != .optional) return null;
    const e = t.elem orelse return null;
    return switch (e.kind) {
        .none, .unknown, .void, .dynamic => null,
        else => e,
    };
}


/// Envuelve `slot` (un opcional) en `__zy_unwrap(x, msg)`: el generador lo
/// emite como su contenido, o lanza (TypeError, o AttributeError con
/// `attr`) si es None. Devuelve el tipo del contenido.
pub fn unwrapOptNode(self: *Monomorphizer, slot: **Node, t: *Type, msg: []const u8, attr: bool) MonoError!*Type {
    const inner = optPayload(t) orelse return t;
    const old = slot.*;
    const callee = try self.arena.create(Node);
    callee.* = .{ .kind = .identifier, .line = old.line, .col = old.col, .file = old.file, .data = .{ .identifier = .{ .name = if (attr) "__zy_unwrap_attr" else "__zy_unwrap" } } };
    const lit = try self.arena.create(Node);
    lit.* = .{ .kind = .string_literal, .line = old.line, .col = old.col, .file = old.file, .data = .{ .string_literal = .{ .value = msg } } };
    lit.type_id = self.tid(try self.store.mkString());
    const args = try self.arena.alloc(*Node, 2);
    args[0] = old;
    args[1] = lit;
    const call = try self.arena.create(Node);
    call.* = .{ .kind = .call, .line = old.line, .col = old.col, .file = old.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
    call.type_id = self.tid(inner);
    slot.* = call;
    return inner;
}


/// El TypeError de Python para un integrado que recibe None, o null si el
/// integrado lo admite (`str(None)`, `print`, `isinstance`...).
pub fn optArgMsg(name: []const u8) ?[]const u8 {
    const eq = std.mem.eql;
    if (eq(u8, name, "int")) return "int() argument must be a string, a bytes-like object or a real number, not 'NoneType'";
    if (eq(u8, name, "float")) return "float() argument must be a string or a real number, not 'NoneType'";
    if (eq(u8, name, "len")) return "object of type 'NoneType' has no len()";
    if (eq(u8, name, "abs")) return "bad operand type for abs(): 'NoneType'";
    if (eq(u8, name, "ord")) return "ord() expected string of length 1, but NoneType found";
    if (eq(u8, name, "round")) return "type NoneType doesn't define __round__ method";
    const iters = [_][]const u8{ "list", "tuple", "set", "frozenset", "sorted", "sum", "min", "max", "enumerate", "reversed", "iter", "any", "all", "zip", "dict" };
    for (iters) |it| if (eq(u8, name, it)) return "'NoneType' object is not iterable";
    return null;
}


/// Built-ins that can be held and called as values (`__zy_builtin_apply`).
pub fn isBuiltinValue(name: []const u8) bool {
    const names = [_][]const u8{
        "str",   "repr",      "int",  "float", "bool",     "len",      "abs",   "hash",  "list",     "tuple",
        "sorted", "set",      "frozenset", "dict", "min",  "max",      "sum",   "print", "super",    "type",
        "object", "bytes",    "bytearray", "range", "iter", "next",    "ord",   "chr",   "id",       "callable",
        "isinstance", "getattr", "any", "all",    "round",  "enumerate", "zip", "map",   "filter",   "reversed",
        "divmod", "pow",      "format",
    };
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

/// The docstring of a nested def (a lambda has none).
pub fn closureDoc(n: *Node) ?[]const u8 {
    if (n.kind != .function_def) return null;
    const b = n.data.function_def.body;
    if (b.len > 0 and b[0].kind == .expr_stmt and b[0].data.expr_stmt.expr.kind == .string_literal) return b[0].data.expr_stmt.expr.data.string_literal.value;
    return null;
}

/// The `__name__` of a lambda or a nested def.
pub fn closureName(n: *Node) []const u8 {
    if (n.kind != .function_def) return "<lambda>";
    // (A lambda desugar made a def of: `zy___lambdaN`, or `d = lambda: ...`.)
    if (n.data.function_def.from_lambda or std.mem.startsWith(u8, ast.displayName(n.data.function_def.name), "__lambda")) return "<lambda>";
    // (A decorator's wrapper made the decorated function: its own.)
    if (n.data.function_def.py_name) |pn| return pn;
    // (A decorated function's original: `__zy_orig_<name>`.)
    return @import("../../decorators.zig").pyFnName(n.data.function_def.name);
}

/// The getter and setter of the property `pname` of `class_name` (or of
/// the base that defines it) for a receiver of any type: what its property
/// object, read through the class (`C.prop`, `__zy_class_getattr`), is
/// made over (codegen `__zy_classown`, `__zy_native_property`).
pub fn specializePropertyObject(self: *Monomorphizer, class_name: []const u8, pname: []const u8, line: usize, col: usize) MonoError!void {
    if (!self.classes.contains(class_name) or !classes.isProperty(self, class_name, pname)) return;
    const dyn = try self.store.mkDynamic();
    // (Not speculative: the property object runs them, as
    // `dynReceiverMethods`' versions.)
    const saved_spec = self.speculative;
    self.speculative = false;
    defer self.speculative = saved_spec;
    for (self.mro(class_name)) |cn| {
        const cnode = self.classes.get(cn) orelse continue;
        var own = false;
        for (cnode.data.class_def.methods) |m| if (std.mem.eql(u8, m.data.function_def.name, pname)) {
            own = true;
            const fd = m.data.function_def;
            if (classes.hasDecorator(fd.decorators, "property") and fd.params.len == 1) {
                try classes.specializeMethod(self, cn, m, dyn, &.{}, line, col);
            } else if (fd.params.len == 2) {
                try classes.specializeMethod(self, cn, m, dyn, &[_]*Type{dyn}, line, col);
            }
        };
        if (own) break;
    }
}
