// Statement checking for the type checker: the top-level `check` driver, body /
// block checking with the trailing-statement (`pending_rest`) and prescan
// machinery, the per-statement `checkStmt` switch, generic class/function body
// checking, the `global`/`nonlocal` injection pre-scan, the simple-assignment
// prepopulation, and the `for ... in dict.items()/.keys()/.values()` handler.
// Extracted from typechecker/mod.zig as part of the Fase 0 (0.5) reorganization.
// These are free functions over `*TypeChecker`; the struct in mod.zig keeps thin
// delegating methods for the entry points its siblings call. Inference and
// empty-collection scanning live in infer.zig / collections.zig.
const std = @import("std");
const static_none = @import("../static_none.zig");
const infer_mod = @import("infer.zig");
const excbind = @import("../excbind.zig");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const arrmod = @import("../stdlib/arrays.zig");

const Node = ast.Node;
const Type = types.Type;
const tc = @import("mod.zig");
const TypeChecker = tc.TypeChecker;
const TypeError = tc.TypeError;
const Scope = tc.Scope;
const VarInfo = tc.VarInfo;

const coll = @import("collections.zig");
const inferMod = @import("infer.zig");

/// True if a value of this type can be used in a boolean context (Python
/// truthiness). Python tests truthiness on every object, so this is permissive:
/// numbers, containers, strings, None/optionals, dynamic values, and class
/// instances (which may define `__bool__`/`__len__`) are all testable. The
/// codegen lowers each kind to the proper Zig boolean test (see `emitTruthy`).
fn isTruthyTestable(t: *Type) bool {
    return switch (t.kind) {
        .bool, .unknown, .dynamic, .int, .float, .instance, .optional, .none, .string, .list, .dict, .set, .tuple, .bytes, .bytearray, .range => true,
        else => false,
    };
}

pub fn check(self: *TypeChecker, program: *Node) TypeError!void {
    std.debug.assert(program.kind == .program);
    // Collect function and class definitions first (hoisting).
    for (program.data.program.body) |stmt| {
        if (stmt.kind == .function_def) {
            try self.funcs.put(stmt.data.function_def.name, stmt);
        } else if (stmt.kind == .class_def) {
            try self.classes.put(stmt.data.class_def.name, stmt);
        }
    }

    var global = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = null };

    // Pre-pass: register the types of simple top-level assignments into a
    // separate prescan scope so empty-collection usage scanning (which may
    // reference variables defined later in the block) can resolve types.
    var prescan = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = null };
    computeFnReads(self.arena, program);
    try prepopulateSimpleAssigns(self, program.data.program.body, &prescan, true);
    // Los globales que solo se atan dentro de un bloque del módulo (`try:` /
    // `except ImportError: _x = None`, un `if`): existen para las funciones.
    try registerNestedGlobals(self, program.data.program.body, &prescan, false);
    const saved_prescan = self.prescan;
    self.prescan = &prescan;
    defer self.prescan = saved_prescan;
    const saved_module = self.module_scope;
    self.module_scope = &prescan;
    defer self.module_scope = saved_module;
    const saved_block = self.cur_block;
    self.cur_block = program.data.program.body;
    defer self.cur_block = saved_block;

    // Type-check top-level statements (skip function bodies; those are checked at mono time,
    // but we still verify their bodies in a generic pass to surface obvious errors).
    const body = program.data.program.body;
    for (body, 0..) |stmt, i| {
        if (stmt.kind == .function_def) {
            try checkFunctionGeneric(self, stmt);
        } else if (stmt.kind == .class_def) {
            try checkClassGeneric(self, stmt);
        } else {
            const saved_rest = self.pending_rest;
            self.pending_rest = body[i + 1 ..];
            defer self.pending_rest = saved_rest;
            try checkStmt(self, stmt, &global);
        }
    }
}

fn registerNestedGlobals(self: *TypeChecker, body: []*Node, scope: *Scope, nested: bool) TypeError!void {
    for (body) |st| switch (st.kind) {
        .assign => if (nested and st.data.assign.target_node == null and st.data.assign.target.len > 0 and !scope.vars.contains(st.data.assign.target)) {
            const t = self.tryInfer(st.data.assign.value, scope) orelse try self.store.mkUnknown();
            try scope.vars.put(st.data.assign.target, .{ .ty = t, .declared_line = st.line });
        },
        .if_stmt => {
            try registerNestedGlobals(self, st.data.if_stmt.then_body, scope, true);
            if (st.data.if_stmt.else_body) |eb| try registerNestedGlobals(self, eb, scope, true);
        },
        .try_stmt => {
            const t = st.data.try_stmt;
            try registerNestedGlobals(self, t.body, scope, true);
            for (t.handlers) |h| try registerNestedGlobals(self, h.body, scope, true);
            if (t.orelse_body) |ob| try registerNestedGlobals(self, ob, scope, true);
            if (t.finally_body) |fb| try registerNestedGlobals(self, fb, scope, true);
        },
        .with_stmt => try registerNestedGlobals(self, st.data.with_stmt.body, scope, true),
        .for_stmt => try registerNestedGlobals(self, st.data.for_stmt.body, scope, true),
        .while_stmt => try registerNestedGlobals(self, st.data.while_stmt.body, scope, true),
        else => {},
    };
}

/// Check a sequence of statements in `scope`, exposing the trailing
/// statements to each `checkStmt` via `pending_rest` so empty-collection
/// types can be resolved from later usage.
pub fn checkBody(self: *TypeChecker, body: []*Node, scope: *Scope) TypeError!void {
    var prescan = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = scope };
    try prepopulateSimpleAssigns(self, body, &prescan, false);
    const saved_prescan = self.prescan;
    self.prescan = &prescan;
    defer self.prescan = saved_prescan;
    const saved_block = self.cur_block;
    self.cur_block = body;
    defer self.cur_block = saved_block;
    for (body, 0..) |stmt, i| {
        const saved_rest = self.pending_rest;
        self.pending_rest = body[i + 1 ..];
        defer self.pending_rest = saved_rest;
        try checkStmt(self, stmt, scope);
    }
}

/// Register the types of unambiguous simple assignments (`x = <expr>` where
/// the value isn't an empty collection) into `scope` ahead of full checking.
/// This lets usage-based inference of empty collections reference variables
/// declared later in the same block (e.g. iterating a list defined below).
/// Best-effort: inference errors are swallowed and just skip that name.
///
/// Fase 1 (tipado dinámico): also detects variables that are assigned
/// incompatible types across multiple assignments in the same block and
/// pre-registers them as `dynamic` (ZyAny). This ensures the codegen
/// declares them as `ZyAny` from the first assignment, avoiding Zig type
/// mismatches when the variable is later reassigned to a different type.
fn prepopulateSimpleAssigns(self: *TypeChecker, body: []*Node, scope: *Scope, at_module: bool) TypeError!void {
    // First pass: collect the inferred type of each simple assignment.
    // For variables assigned multiple times with incompatible types, mark
    // them as dynamic so the codegen declares them as ZyAny from the start.
    var first_types = std.StringHashMap(*Type).init(self.arena);
    var dynamic_vars = std.StringHashMap(void).init(self.arena);
    for (body) |stmt| {
        if (stmt.kind != .assign) continue;
        const a = stmt.data.assign;
        if (a.target_node != null) continue;
        const v = a.value;
        const is_empty = (v.kind == .list and v.data.list.elements.len == 0) or
            (v.kind == .dict and v.data.dict.entries.len == 0) or
            (v.kind == .set and v.data.set.elements.len == 0);
        if (is_empty) continue;
        const t = self.tryInfer(v, scope) orelse continue;
        if (t.kind == .unknown) continue;
        if (first_types.get(a.target)) |existing| {
            // Variable assigned again: check if types are compatible.
            if (!existing.eql(t)) {
                const unified = inferMod.unifyAssign(self, existing, t);
                if (unified == null and !retypeNeedsRebind(existing, t) and
                    !(self.branch_depth == 0 and retypeRebindsScalar(existing, t, a.target, at_module)))
                {
                    // Incompatible types: this variable will be dynamic.
                    try dynamic_vars.put(a.target, {});
                }
            }
        } else {
            try first_types.put(a.target, t);
        }
    }

    // Second pass: register types into scope, using dynamic for promoted vars.
    var seen = std.StringHashMap(void).init(self.arena);
    for (body) |stmt| {
        if (stmt.kind != .assign) continue;
        const a = stmt.data.assign;
        if (a.target_node != null) continue;
        if (scope.vars.contains(a.target)) continue;
        if (seen.contains(a.target)) continue;
        // Un literal vacío no fija su tipo aquí —lo cierra su uso— pero el
        // nombre tiene que quedar registrado igual: este ámbito es también el
        // de módulo, y sin él una lista global (`CACHE = []`) no existía para
        // ninguna función que la leyera.
        const v = a.value;
        const is_empty = (v.kind == .list and v.data.list.elements.len == 0) or
            (v.kind == .dict and v.data.dict.entries.len == 0) or
            (v.kind == .set and v.data.set.elements.len == 0);
        if (is_empty) {
            const et = self.tryInfer(v, scope) orelse continue;
            try scope.vars.put(a.target, .{ .ty = et, .declared_line = stmt.line });
            continue;
        }
        if (dynamic_vars.contains(a.target)) {
            // Variable will be promoted to dynamic: register as ZyAny.
            const dyn = try self.store.mkDynamic();
            try scope.vars.put(a.target, .{ .ty = dyn, .declared_line = stmt.line });
            try seen.put(a.target, {});
            continue;
        }
        // Un valor que aquí no se sabe tipar (`Y = M.JAN`, lo que da una
        // función aún no vista): en el ámbito de módulo el nombre existe
        // igual, sin tipo, para las funciones que lo leen.
        const t = self.tryInfer(v, scope) orelse (if (at_module) try self.store.mkUnknown() else continue);
        if (t.kind == .unknown and !at_module) continue;
        try scope.vars.put(a.target, .{ .ty = t, .declared_line = stmt.line });
        try seen.put(a.target, {});
    }
}

/// ¿Reatar este nombre pide una variable nueva en vez de promover a dinámico?
/// Con escalares, `ZyAny` resuelve el caso y es lo que Python hace. Con un
/// contenedor por medio no puede (ver FASE J), y además declarar otra variable
/// es exacto: tras `xs = [1]; xs = ["a"]` la primera lista ya no es alcanzable.
/// Los nombres que se leen o se declaran `global` dentro de alguna función o
/// método: una variable de módulo así es un global de Zig y no se puede
/// reatar a otro tipo (la función vería la anterior).
pub var fn_reads: std.StringHashMap(void) = undefined;
var fn_reads_ready = false;

pub fn computeFnReads(a: std.mem.Allocator, program: *Node) void {
    fn_reads = std.StringHashMap(void).init(a);
    fn_reads_ready = true;
    const V = struct {
        fn visit(_: *@This(), n: *Node) void {
            switch (n.kind) {
                .identifier => fn_reads.put(n.data.identifier.name, {}) catch {},
                .global_stmt => for (n.data.global_stmt.names) |nm| fn_reads.put(nm, {}) catch {},
                else => {},
            }
            var v = @This(){};
            ast.forEachChild(n, &v, visit);
        }
    };
    var v = V{};
    for (program.data.program.body) |st| switch (st.kind) {
        .function_def => for (st.data.function_def.body) |b| V.visit(&v, b),
        .class_def => for (st.data.class_def.methods) |m| {
            for (m.data.function_def.body) |b| V.visit(&v, b);
        },
        else => {},
    };
}

/// Reasignar con un tipo de otra clase (`r = "a"` y luego `r = 5`, o dos
/// objetos integrados distintos) en el nivel de la función: otra variable,
/// como con las colecciones, en vez de un dinámico. No con números (se
/// ensanchan), `None`/opcionales (se unifican) ni dinámicos; en el módulo,
/// no si alguna función lee el nombre.
pub fn retypeRebindsScalar(old_ty: *Type, new_ty: *Type, name: []const u8, at_module: bool) bool {
    // Un opcional y otro tipo (`m = re.search(...)` y luego `m = M()`): se
    // decide por lo que lleva dentro. `x = None` y `x = 5` no llegan aquí
    // (se unen en `?int`).
    if (old_ty.kind == .optional or new_ty.kind == .optional) {
        const o = if (old_ty.kind == .optional) old_ty.elem else old_ty;
        const n = if (new_ty.kind == .optional) new_ty.elem else new_ty;
        if (o == null or n == null) return false;
        if (o.?.kind == .optional or n.?.kind == .optional) return false;
        if (o.?.kind == .none or n.?.kind == .none or o.?.eql(n.?)) return false;
        return retypeRebindsScalar(o.?, n.?, name, at_module);
    }
    const bad = struct {
        fn is(t: *Type) bool {
            return switch (t.kind) {
                .dynamic, .unknown, .void, .none, .optional => true,
                else => t.is_class_ref,
            };
        }
    };
    if (bad.is(old_ty) or bad.is(new_ty)) return false;
    const numeric = struct {
        fn is(t: *Type) bool {
            return t.kind == .int or t.kind == .float or t.kind == .bool;
        }
    };
    if (old_ty.kind == new_ty.kind) {
        if (old_ty.kind != .instance) return false;
        if (old_ty.is_polymorphic or new_ty.is_polymorphic) return false;
        if (std.mem.eql(u8, old_ty.class_name, new_ty.class_name)) return false;
    } else if (numeric.is(old_ty) and numeric.is(new_ty)) return false;
    if (at_module and fn_reads_ready and fn_reads.contains(name)) return false;
    return true;
}

pub fn retypeNeedsRebind(old_ty: *Type, new_ty: *Type) bool {
    if (old_ty.kind == .dynamic or new_ty.kind == .dynamic) return false;
    if (old_ty.kind == .unknown or new_ty.kind == .unknown) return false;
    const container = struct {
        fn is(k: types.TypeKind) bool {
            return switch (k) {
                .list, .dict, .set => true,
                else => false,
            };
        }
    };
    return container.is(old_ty.kind) or container.is(new_ty.kind);
}

/// Validate `__slots__`: every attribute assigned via `self.NAME = ...` in any
/// method must be declared in the class's slots (its own or an inherited
/// `__slots__`). `@property` setters and `__setattr__`/`__getattr__` are exempt.
/// Mirrors Python raising AttributeError for an attribute not listed in slots.
fn checkSlots(self: *TypeChecker, cls: *Node) TypeError!void {
    const cd = cls.data.class_def;
    if (cd.slots == null) return;
    // Build the permitted name set from this class and all ancestors that also
    // declare `__slots__`. A property name is also permitted (it is a managed
    // attribute, not stored in slots). (The class itself by its node: one
    // defined in a function is no module's class.)
    var allowed = std.StringHashMap(void).init(self.arena);
    var cur_node: ?*Node = cls;
    var guard: usize = 0;
    while (cur_node) |cnode| {
        if (guard > 64) break;
        guard += 1;
        {
            const ccd = cnode.data.class_def;
            if (ccd.slots) |sl| {
                for (sl) |s| try allowed.put(s, {});
            } else return; // A base without `__slots__`: instances have a `__dict__`.
            // Property getters/setters expose managed attributes.
            for (ccd.methods) |m| {
                if (hasDecoratorNamed(m.data.function_def.decorators, "property"))
                    try allowed.put(m.data.function_def.name, {});
            }
            cur_node = if (ccd.base) |b| self.classes.get(b) else null;
        }
    }
    // If any class in the chain defines __setattr__, slot enforcement is
    // bypassed (attribute writes are fully custom). Mirror Python loosely.
    if (self.classMethod(cd.name, "__setattr__") != null) return;

    for (cd.methods) |m| {
        try checkSlotAssigns(self, m.data.function_def.body, &allowed, cd.name);
    }
}

fn hasDecoratorNamed(decorators: []*Node, name: []const u8) bool {
    for (decorators) |d| {
        if (d.kind == .identifier and std.mem.eql(u8, d.data.identifier.name, name)) return true;
        if (d.kind == .member and std.mem.eql(u8, d.data.member.name, name)) return true;
    }
    return false;
}

fn checkSlotAssigns(self: *TypeChecker, body: []*Node, allowed: *std.StringHashMap(void), class_name: []const u8) TypeError!void {
    for (body) |stmt| {
        switch (stmt.kind) {
            .assign => {
                if (stmt.data.assign.target_node) |tn| {
                    if (tn.kind == .member and tn.data.member.target.kind == .identifier and
                        std.mem.eql(u8, tn.data.member.target.data.identifier.name, "self"))
                    {
                        const attr = tn.data.member.name;
                        if (!allowed.contains(attr)) {
                            const msg = try std.fmt.allocPrint(self.arena, "'{s}' object has no attribute '{s}' (not in __slots__)", .{ ast.displayName(class_name), attr });
                            return self.fail(msg, tn.line, tn.col, TypeError.InvalidOperation);
                        }
                    }
                }
            },
            .if_stmt => {
                try checkSlotAssigns(self, stmt.data.if_stmt.then_body, allowed, class_name);
                if (stmt.data.if_stmt.else_body) |eb| try checkSlotAssigns(self, eb, allowed, class_name);
            },
            .while_stmt => try checkSlotAssigns(self, stmt.data.while_stmt.body, allowed, class_name),
            .for_stmt => try checkSlotAssigns(self, stmt.data.for_stmt.body, allowed, class_name),
            else => {},
        }
    }
}

/// Generic check of a class: verify each method body structurally, binding
/// `self` to an instance type of this class so that attribute access checks.
pub fn checkClassGeneric(self: *TypeChecker, cls: *Node) TypeError!void {
    const cd = cls.data.class_def;
    try checkSlots(self, cls);
    for (cd.methods) |m| {
        const f = m.data.function_def;
        var scope = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = null };
        for (f.params, 0..) |p, i| {
            const ty = if (i == 0 and std.mem.eql(u8, p.name, "self"))
                try self.store.mkInstance(cd.name)
            else if (p.type_annot) |an|
                (try types.parseAnnotation(self.store, an)) orelse try self.store.mkUnknown()
            else
                try self.store.mkUnknown();
            try scope.vars.put(p.name, .{ .ty = ty, .declared_line = m.line });
        }
        // `global x` / `nonlocal x` in a method, as in a function.
        try injectGlobalNonlocal(self, f.body, &scope, m.line);
        const saved = self.current_ret;
        const saved_gen = self.in_generic;
        self.current_ret = try self.store.mkUnknown();
        self.in_generic = true;
        defer {
            self.current_ret = saved;
            self.in_generic = saved_gen;
        }
        try checkBody(self, f.body, &scope);
    }
}

/// Generic check of a function body: parameters get fresh unknown types,
/// so we only catch structural errors here. Concrete typing happens in mono.
pub fn checkFunctionGeneric(self: *TypeChecker, fd: *Node) TypeError!void {
    const f = fd.data.function_def;
    var scope = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = null };
    for (f.params) |p| {
        const ty = if (p.type_annot) |an|
            (try types.parseAnnotation(self.store, an)) orelse try self.store.mkUnknown()
        else
            try self.store.mkUnknown();
        try scope.vars.put(p.name, .{ .ty = ty, .declared_line = fd.line });
    }
    // Pre-scan for `global` and `nonlocal` declarations: add those names to
    // the function scope as unknown so aug-assigns and reads don't fail.
    try injectGlobalNonlocal(self, f.body, &scope, fd.line);
    const saved = self.current_ret;
    const saved_gen = self.in_generic;
    self.current_ret = try self.store.mkUnknown();
    self.in_generic = true;
    defer {
        self.current_ret = saved;
        self.in_generic = saved_gen;
    }
    try checkBody(self, f.body, &scope);
}

/// Generic check of a nested function body. Like `checkFunctionGeneric`, but
/// the body's scope chains to the enclosing `parent` scope so the nested def
/// can reference captured variables (the outer function's parameters/locals).
pub fn checkNestedFunction(self: *TypeChecker, fd: *Node, parent: *Scope) TypeError!void {
    const f = fd.data.function_def;
    var scope = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = parent };
    for (f.params) |p| {
        const ty = if (p.type_annot) |an|
            (try types.parseAnnotation(self.store, an)) orelse try self.store.mkUnknown()
        else
            try self.store.mkUnknown();
        try scope.vars.put(p.name, .{ .ty = ty, .declared_line = fd.line });
    }
    try injectGlobalNonlocal(self, f.body, &scope, fd.line);
    const saved = self.current_ret;
    const saved_gen = self.in_generic;
    self.current_ret = try self.store.mkUnknown();
    self.in_generic = true;
    defer {
        self.current_ret = saved;
        self.in_generic = saved_gen;
    }
    try checkBody(self, f.body, &scope);
}

pub fn checkBlock(self: *TypeChecker, body: []*Node, parent: *Scope) TypeError!void {
    // Python has no block scoping: variables assigned inside if/while/try
    // blocks remain visible in the enclosing scope. Check the body directly
    // against the parent scope so such names are not lost.
    try checkBody(self, body, parent);
}

/// Scan a function body for `global x, y` and `nonlocal x, y` statements
/// and inject those names into the given scope as unknown type so that
/// aug-assigns and reads of those names don't fail during generic checking.
fn injectGlobalNonlocal(self: *TypeChecker, body: []*Node, scope: *Scope, line: usize) TypeError!void {
    for (body) |stmt| {
        switch (stmt.kind) {
            .global_stmt, .nonlocal_stmt => {
                const names = if (stmt.kind == .global_stmt)
                    stmt.data.global_stmt.names
                else
                    stmt.data.nonlocal_stmt.names;
                for (names) |nm| {
                    if (!scope.vars.contains(nm)) {
                        try scope.vars.put(nm, .{ .ty = try self.store.mkUnknown(), .declared_line = line });
                    }
                }
            },
            .if_stmt => {
                try injectGlobalNonlocal(self, stmt.data.if_stmt.then_body, scope, line);
                if (stmt.data.if_stmt.else_body) |eb| try injectGlobalNonlocal(self, eb, scope, line);
            },
            .while_stmt => try injectGlobalNonlocal(self, stmt.data.while_stmt.body, scope, line),
            .for_stmt => try injectGlobalNonlocal(self, stmt.data.for_stmt.body, scope, line),
            else => {},
        }
    }
}

pub fn checkStmt(self: *TypeChecker, node: *Node, scope: *Scope) TypeError!void {
    self.cur_file = node.file; // de qué fichero es un error (módulos)
    switch (node.kind) {
        .assign => {
            const a = &node.data.assign;

            // Indexed/attribute assignment target (e.g. self.x = v, a[i] = v).
            if (a.target_node) |tn| {
                const vt = try self.infer(a.value, scope);
                _ = self.tryInfer(tn, scope);
                // Chained assignment whose primary target is an index/member
                // (`d[k] = n = value`): the extra targets still need binding.
                for (a.extra_targets) |tgt| {
                    if (tgt.kind == .identifier) {
                        const nm = tgt.data.identifier.name;
                        if (scope.vars.get(nm) == null) {
                            try scope.vars.put(nm, .{ .ty = vt, .declared_line = node.line });
                        }
                        tgt.type_id = self.tid(vt);
                    } else {
                        _ = self.tryInfer(tgt, scope);
                    }
                }
                return;
            }

            var value_ty = try self.infer(a.value, scope);
            // Chained assignment (`a = b = value`): the extra names are bound
            // here, before any of the early returns below (a value whose type
            // is only known later, a rebinding) can skip them.
            for (a.extra_targets) |tgt| if (tgt.kind == .identifier) {
                const nm = tgt.data.identifier.name;
                if (scope.vars.get(nm) == null) try scope.vars.put(nm, .{ .ty = value_ty, .declared_line = node.line });
            };

            // Empty collection literal (`x = []`, `x = {}`, `x = set()`):
            // its element/key/value types are unknown at the literal, so
            // infer them from how `x` is used in the rest of this block
            // (e.g. `x[k] = v`, `x.append(v)`, `x.add(v)`). This mirrors
            // Python, where the runtime type is determined by usage.
            if (coll.collectionHasUnknown(self, value_ty)) {
                if (try coll.resolveEmptyCollection(self, a.target, value_ty, scope)) |resolved| {
                    value_ty = resolved;
                    a.value.type_id = self.tid(resolved);
                }
            }

            // Resolve unknowns via hints if value type is ambiguous.
            // A function used as a value: its type is the monomorphizer's, not
            // a hint taken from how the variable is used (`h(4)` is no int).
            const fn_value = (a.value.kind == .identifier and self.funcs.contains(a.value.data.identifier.name)) or
                (a.value.kind == .if_expr and a.value.data.if_expr.then_val.kind == .identifier and
                    self.funcs.contains(a.value.data.if_expr.then_val.data.identifier.name));
            // A copy of a variable still waiting for the monomorphizer
            // (`subject = v` of a `match` on a parameter) has that variable's
            // type, not one guessed from how the copy is used later.
            const unknown_copy = a.value.kind == .identifier and
                if (scope.lookup(a.value.data.identifier.name)) |v| v.ty.kind == .unknown else false;
            if (value_ty.kind == .unknown) {
                if (if (fn_value or unknown_copy) null else self.lookupHint(a.target)) |h| {
                    value_ty = h;
                    a.value.type_id = self.tid(h);
                } else if (self.in_generic or a.value.kind == .call or a.value.kind == .member or a.value.kind == .index or
                    // Un operador sobre una instancia (`3 + 4j`, `v * 2`): lo
                    // resuelve el monomorfizador con el método especial.
                    a.value.kind == .binary_op or a.value.kind == .unary_op or
                    (a.value.kind == .identifier and self.funcs.contains(a.value.data.identifier.name)) or
                    // `op = add if c else sub`: one of two functions.
                    (a.value.kind == .if_expr and a.value.data.if_expr.then_val.kind == .identifier and
                        self.funcs.contains(a.value.data.if_expr.then_val.data.identifier.name)) or
                    // Copia de una variable que también espera al
                    // monomorfizador (`x = q.get()` y luego `y = x`).
                    (a.value.kind == .identifier and if (scope.lookup(a.value.data.identifier.name)) |v| v.ty.kind == .unknown else false))
                {
                    // Inside a generic function body, unresolved call results are
                    // resolved later during monomorphization. Record as unknown.
                    // Lo mismo con el resultado de una llamada a nivel de módulo
                    // (`fig = figura()`): el monomorfizador recorre el módulo y
                    // especializa la función, y ahí se sabe el tipo. Y con un
                    // atributo cuyo tipo solo da su anotación en `__init__`
                    // (`self.h: Optional[Hoja] = None`), que lee el
                    // monomorfizador.
                    try scope.vars.put(a.target, .{ .ty = value_ty, .declared_line = node.line });
                    a.is_first = true;
                    node.type_id = self.tid(value_ty);
                    return;
                } else {
                    // Any other value whose type is not known yet: Python
                    // binds the name to it; the monomorphizer types it.
                    try scope.vars.put(a.target, .{ .ty = value_ty, .declared_line = node.line });
                    a.is_first = true;
                    node.type_id = self.tid(value_ty);
                    return;
                }
            }

            if (scope.vars.get(a.target)) |existing| {
                // Reassignment. Types must be compatible. Python is dynamic,
                // but we keep static codegen sound by allowing numeric
                // promotion (int + f64 -> f64) and None/optional unification
                // (assigning None and a concrete T to the same variable
                // yields ?T). This commonly happens across if/else branches.
                if (!existing.ty.eql(value_ty)) {
                    // Solo en el nivel de la función: dentro de una rama las
                    // dos asignaciones pueden coexistir en ejecución y hace
                    // falta un tipo común, no dos variables.
                    if (self.branch_depth == 0 and (retypeNeedsRebind(existing.ty, value_ty) or
                        retypeRebindsScalar(existing.ty, value_ty, a.target, scope.parent == null)))
                    {
                        // Reatar el nombre a otro tipo de colección. No se
                        // promueve a dinámico porque `ZyAny` no sabe guardar
                        // contenedores (ver FASE J); en su lugar el generador
                        // declara otra variable, que es lo que Python hace de
                        // hecho: la anterior deja de ser alcanzable.
                        try scope.vars.put(a.target, .{ .ty = value_ty, .declared_line = node.line });
                        a.is_first = false;
                        node.type_id = self.tid(value_ty);
                        a.value.type_id = self.tid(value_ty);
                        return;
                    }
                    if (self.unifyAssign(existing.ty, value_ty)) |unified| {
                        // Widen the recorded type so all branches and later
                        // uses agree on the promoted/optional type.
                        try scope.vars.put(a.target, .{ .ty = unified, .declared_line = existing.declared_line });
                        value_ty = unified;
                    } else {
                        // Fase 1 (tipado dinámico): en lugar de rechazar la
                        // reasignación a un tipo incompatible, promover la
                        // variable a `dynamic` (ZyAny). Esto preserva la
                        // semántica de Python donde una variable puede cambiar
                        // de tipo libremente en runtime.
                        const dyn = try self.store.mkDynamic();
                        try scope.vars.put(a.target, .{ .ty = dyn, .declared_line = existing.declared_line });
                        value_ty = dyn;
                    }
                }
                a.is_first = false;
            } else {
                // First assignment. If the value is a bare `None`, the
                // variable is an optional; resolve its payload type from how
                // it is reassigned later in this block so codegen emits ?T.
                if (value_ty.kind == .none) {
                    if (coll.resolveNonePayload(self, a.target, scope)) |payload| {
                        value_ty = try self.store.mkOptional(payload);
                    }
                }
                // Fase 1 (tipado dinámico): if the prescan detected that this
                // variable will be assigned incompatible types later in the
                // block, declare it as `dynamic` (ZyAny) from the start so
                // the codegen emits `var x: ZyAny = ZyAny.from(initial)`.
                if (self.prescan) |ps| {
                    if (ps.vars.get(a.target)) |pvi| {
                        if (pvi.ty.kind == .dynamic and value_ty.kind != .dynamic) {
                            value_ty = pvi.ty;
                        }
                    }
                }
                try scope.vars.put(a.target, .{ .ty = value_ty, .declared_line = node.line });
                a.is_first = true;
            }
            node.type_id = self.tid(value_ty);
            a.value.type_id = self.tid(value_ty);
            // Chained assignment (`a = b = value`): register/typecheck each
            // extra target with the same value type. Identifier targets are
            // bound in scope; expression targets (index/member) are inferred.
            for (a.extra_targets) |tgt| {
                if (tgt.kind == .identifier) {
                    const nm = tgt.data.identifier.name;
                    if (scope.vars.get(nm) == null) {
                        try scope.vars.put(nm, .{ .ty = value_ty, .declared_line = node.line });
                    }
                    tgt.type_id = self.tid(value_ty);
                } else {
                    _ = self.tryInfer(tgt, scope);
                }
            }
        },
        .if_stmt => {
            const s = node.data.if_stmt;
            const ct = try self.infer(s.cond, scope);
            if (!isTruthyTestable(ct)) {
                return self.fail("if condition must be bool", s.cond.line, s.cond.col, TypeError.TypeMismatch);
            }
            self.branch_depth += 1;
            defer self.branch_depth -= 1;
            // La rama que el tipo hace imposible (`if isinstance(v, list):`
            // con `v` un int) no se comprueba: el monomorfizador tampoco la
            // tipa, y no tiene por qué tener tipo (static_none.zig).
            const live = static_none.decide(s.cond, &.{}, infer_mod.TcCtx{ .scope = scope }, infer_mod.TcCtx.ty);
            if (live != false) try checkBlock(self, s.then_body, scope);
            if (s.else_body) |eb| if (live != true) try checkBlock(self, eb, scope);
        },
        .while_stmt => {
            const s = node.data.while_stmt;
            const ct = try self.infer(s.cond, scope);
            if (!isTruthyTestable(ct)) {
                return self.fail("while condition must be bool", s.cond.line, s.cond.col, TypeError.TypeMismatch);
            }
            self.branch_depth += 1;
            defer self.branch_depth -= 1;
            try checkBlock(self, s.body, scope);
            if (s.orelse_body) |ob| try checkBlock(self, ob, scope);
        },
        .for_stmt => {
            const s = node.data.for_stmt;
            // `for ... in dict.items()/.keys()/.values()`. The parser
            // desugars tuple targets into `__unpack_for[idx]`; register the
            // real names with their key/value types so the body checks.
            if (try checkDictIterFor(self, s, scope, node.line)) return;

            const it0 = try self.infer(s.iter, scope);
            // An optional (checked by the program, or a TypeError on None):
            // its content.
            const it = if (it0.kind == .optional and it0.elem != null) it0.elem.? else it0;
            var elem_ty: *Type = undefined;
            if (it.kind == .list) {
                elem_ty = it.elem orelse try self.store.mkUnknown();
            } else if (it.kind == .set) {
                // Iterating a set yields its elements.
                elem_ty = it.elem orelse try self.store.mkUnknown();
            } else if (it.kind == .dict) {
                // Iterating a dict directly yields its keys (Python).
                elem_ty = it.key orelse try self.store.mkUnknown();
            } else if (it.kind == .string) {
                // Iterating a string yields 1-char strings (Python).
                elem_ty = try self.store.mkString();
            } else if (it.kind == .unknown) {
                elem_ty = try self.store.mkUnknown();
            } else if (it.kind == .dynamic) {
                // Recorrer un valor dinámico da valores dinámicos: dentro de un
                // `ZyAny` todo lo es, y un dict da sus claves, como en Python.
                elem_ty = try self.store.mkDynamic();
            } else if (it.kind == .generator) {
                elem_ty = it.elem orelse try self.store.mkUnknown();
            } else if (it.kind == .range) {
                // Iterating a range yields ints.
                elem_ty = try self.store.mkInt(64, true);
            } else if (it.kind == .dictview) {
                elem_ty = it.ret.?;
            } else if (it.kind == .bytes or it.kind == .bytearray) {
                // Iterating a byte string yields ints.
                elem_ty = try self.store.mkInt(64, true);
            } else if (it.kind == .tuple) {
                // Iterating a tuple yields its elements (heterogeneous): treat
                // each as the first element's type, or unknown when empty.
                elem_ty = if (it.tuple_elems.len > 0) it.tuple_elems[0] else try self.store.mkUnknown();
            } else if (it.kind == .instance and std.mem.eql(u8, it.class_name, "__ZyFile")) {
                // `for línea in fh`: como en Python, cada línea con su salto.
                elem_ty = try self.store.mkString();
            } else if (it.kind == .instance and std.mem.eql(u8, it.class_name, "__ZyFileB")) {
                elem_ty = try self.store.mkBytes();
            } else if (try arrmod.iterType(self.store, it)) |et| {
                elem_ty = et;
            } else if (it.kind == .instance and self.classMethod(it.class_name, "__iter__") != null) {
                // Iterator protocol: the element type (from __next__) is
                // resolved during monomorphization.
                elem_ty = try self.store.mkUnknown();
            } else if (it.kind == .instance and !it.is_class_ref and s.iter.kind == .identifier and std.mem.eql(u8, s.iter.data.identifier.name, "self")) {
                // `for x in self` en una clase base cuyo `__iter__` lo pone la
                // subclase (los mixins de `collections.abc`): lo resuelve el
                // monomorfizador con la clase de verdad.
                elem_ty = try self.store.mkUnknown();
            } else {
                // Not iterable: Python's TypeError when it runs.
                elem_ty = try self.store.mkDynamic();
            }
            var inner = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = scope };
            try inner.vars.put(s.var_name, .{ .ty = elem_ty, .declared_line = node.line });
            self.branch_depth += 1;
            defer self.branch_depth -= 1;
            try checkBody(self, s.body, &inner);
            if (s.orelse_body) |ob| try checkBody(self, ob, &inner);
            // Python no tiene ámbito de bloque: lo que el cuerpo asigna por
            // primera vez sigue existiendo después del bucle (como en un
            // `if` o un `while`). La variable del propio bucle, si se usa
            // después, ya la reescribió desugar.zig (`loopVarsAfter`).
            var vit = inner.vars.iterator();
            while (vit.next()) |e| {
                if (std.mem.eql(u8, e.key_ptr.*, s.var_name)) continue;
                if (scope.lookup(e.key_ptr.*) == null) try scope.vars.put(e.key_ptr.*, e.value_ptr.*);
            }
        },
        .return_stmt => {
            const r = node.data.return_stmt;
            if (r.value) |v| {
                const rt = try self.infer(v, scope);
                node.type_id = self.tid(rt);
                if (self.current_ret) |cr| {
                    if (cr.kind == .unknown) {
                        self.current_ret = rt;
                    }
                }
            }
        },
        .aug_assign => {
            const a = node.data.aug_assign;
            const vt = try self.infer(a.value, scope);
            if (a.target_node) |tn| {
                _ = try self.infer(tn, scope);
            } else if (scope.lookup(a.target)) |_| {
                // existing variable; type stays
            } else {
                return self.fail("augmented assignment to undefined variable", node.line, node.col, TypeError.UndefinedVariable);
            }
            node.type_id = self.tid(vt);
        },
        .import_stmt => {},
        .break_stmt, .continue_stmt, .pass_stmt => {},
        .class_def => try checkClassGeneric(self, node),
        .try_stmt => {
            const s = node.data.try_stmt;
            try checkBlock(self, s.body, scope);
            for (s.handlers) |h| {
                for (h.type_nodes) |tn| if (excbind.handlerValueNode(tn, scope)) |x| {
                    _ = self.tryInfer(x, scope);
                };
                var inner = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = scope };
                if (h.name) |nm| {
                    const ty = if (excbind.exactHandlerClass(h.types, &self.classes, self.arena)) |cn|
                        try self.store.mkInstance(cn)
                    else if (excbind.userHandlerHierarchy(h.types, &self.classes, self.arena))
                        try self.store.mkDynamic()
                    else
                        try self.store.mkInstance("__ZyExcVal");
                    try inner.vars.put(nm, .{ .ty = ty, .declared_line = node.line });
                }
                try checkBody(self, h.body, &inner);
            }
            if (s.orelse_body) |ob| try checkBlock(self, ob, scope);
            if (s.finally_body) |fb| try checkBlock(self, fb, scope);
        },
        .raise_stmt => {
            if (node.data.raise_stmt.value) |v| _ = self.tryInfer(v, scope);
            if (node.data.raise_stmt.cause) |c| _ = self.tryInfer(c, scope);
        },
        .match_stmt => {
            const s = node.data.match_stmt;
            const subj_ty = self.infer(s.subject, scope) catch try self.store.mkUnknown();
            for (s.cases) |c| {
                var inner = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = scope };
                if (c.capture_name) |cap| {
                    if (!std.mem.eql(u8, cap, "_")) {
                        try inner.vars.put(cap, .{ .ty = subj_ty, .declared_line = node.line });
                    }
                }
                if (c.guard) |g| _ = self.infer(g, &inner) catch {};
                try checkBody(self, c.body, &inner);
            }
        },
        .assert_stmt => {
            const s = node.data.assert_stmt;
            _ = try self.infer(s.cond, scope);
            if (s.msg) |m| _ = try self.infer(m, scope);
        },
        .expr_stmt => {
            _ = try self.infer(node.data.expr_stmt.expr, scope);
        },
        .tuple_unpack => {
            const tu = node.data.tuple_unpack;
            _ = self.infer(tu.value, scope) catch {};
            // Register each target variable in scope as unknown type.
            for (tu.targets) |tgt| {
                if (!scope.vars.contains(tgt)) {
                    try scope.vars.put(tgt, .{ .ty = try self.store.mkUnknown(), .declared_line = node.line });
                }
            }
        },
        .function_def => {
            // A nested `def` binds its name in the enclosing scope as a
            // closure value (so `return inner` / passing it as an argument
            // type-checks). Concrete param/return types are resolved at the
            // call site during monomorphization.
            const fname = node.data.function_def.name;
            const params = try self.arena.alloc(*types.Type, node.data.function_def.params.len);
            for (params) |*p| p.* = try self.store.mkUnknown();
            // A nested generator gives a generator when called.
            const ret = if (node.data.function_def.is_generator) try self.store.mkGenerator(try self.store.mkUnknown(), 0) else try self.store.mkUnknown();
            const clo = try self.store.mkClosure(@ptrCast(node), params, ret);
            try scope.vars.put(fname, .{ .ty = clo, .declared_line = node.line });
            try checkNestedFunction(self, node, scope);
        },
        .with_stmt => {
            // Python no crea ámbito con `with`: el nombre del `as` y todo lo
            // que se asigne dentro siguen vivos después del bloque, así que el
            // cuerpo se comprueba contra el mismo ámbito.
            const w = node.data.with_stmt;
            for (w.items) |item| {
                const cty = try self.infer(item.expr, scope);
                if (item.var_name) |nm| {
                    // The `as` name holds what `__enter__` returns: the
                    // manager itself (`return self`) or a value whose type
                    // the monomorphizer resolves.
                    var bound = cty;
                    if (cty.kind == .instance and !cty.is_class_ref) if (self.classMethod(cty.class_name, "__enter__")) |m| {
                        const body = m.data.function_def.body;
                        const returns_self = body.len > 0 and body[body.len - 1].kind == .return_stmt and
                            body[body.len - 1].data.return_stmt.value != null and
                            body[body.len - 1].data.return_stmt.value.?.kind == .identifier and
                            std.mem.eql(u8, body[body.len - 1].data.return_stmt.value.?.data.identifier.name, "self");
                        if (!returns_self) bound = try self.store.mkUnknown();
                    };
                    try scope.vars.put(nm, .{ .ty = bound, .declared_line = node.line });
                }
            }
            try checkBody(self, w.body, scope);
        },
        else => {
            _ = try self.infer(node, scope);
        },
    }
}

/// Check a `for ... in dict.items()/.keys()/.values()` loop. Returns true if
/// it handled the loop (registering the iteration variables with concrete
/// key/value types and checking the body), false if not such a loop.
fn checkDictIterFor(self: *TypeChecker, s: anytype, scope: *Scope, line: usize) TypeError!bool {
    const iter = s.iter;
    if (iter.kind != .call or iter.data.call.callee.kind != .member) return false;
    const recv = iter.data.call.callee.data.member.target;
    const method = iter.data.call.callee.data.member.name;
    const recv_ty = coll.inferQuiet(self, recv, scope) orelse return false;
    if (recv_ty.kind != .dict) return false;

    const is_items = std.mem.eql(u8, method, "items");
    const is_keys = std.mem.eql(u8, method, "keys");
    const is_values = std.mem.eql(u8, method, "values");
    if (!is_items and !is_keys and !is_values) return false;

    const kt = recv_ty.key orelse try self.store.mkUnknown();
    const vt = recv_ty.elem orelse try self.store.mkUnknown();

    var inner = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = scope };
    if (is_items) {
        // Body prefix: name0 = __unpack_for[0]; name1 = __unpack_for[1].
        // Register the real names and check the remaining body.
        var body_start: usize = 0;
        if (s.body.len >= 2 and s.body[0].kind == .assign and s.body[1].kind == .assign) {
            try inner.vars.put(s.body[0].data.assign.target, .{ .ty = kt, .declared_line = line });
            try inner.vars.put(s.body[1].data.assign.target, .{ .ty = vt, .declared_line = line });
            s.body[0].data.assign.is_first = true;
            s.body[1].data.assign.is_first = true;
            body_start = 2;
        }
        try checkBody(self, s.body[body_start..], &inner);
    } else {
        try inner.vars.put(s.var_name, .{ .ty = if (is_keys) kt else vt, .declared_line = line });
        try checkBody(self, s.body, &inner);
    }
    // Como en cualquier `for`: lo que el cuerpo ata (las variables del bucle
    // incluidas, `k, v`) sigue existiendo después.
    var vit = inner.vars.iterator();
    while (vit.next()) |e| {
        if (scope.lookup(e.key_ptr.*) == null) try scope.vars.put(e.key_ptr.*, e.value_ptr.*);
    }
    return true;
}
