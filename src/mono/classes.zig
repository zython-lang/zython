// Class specialization for monomorphization: MRO (C3 linearization), method
// resolution through the MRO, decorator inspection (@property / @staticmethod /
// @classmethod / @<prop>.setter), and the specialization of constructors,
// methods, and super() calls. Extracted from mono/mod.zig as part of the
// Fase 0 (0.3) reorganization. These are free functions over `*Monomorphizer`;
// the struct in mod.zig keeps thin delegating methods for the entry points it
// uses internally and that codegen consumes (mro, classMethod, isProperty,
// hasSetter, propertySetter, isStaticMethod, isClassMethod, classMethodAfter).
const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");

const Node = ast.Node;
const Type = types.Type;
const mono = @import("mod.zig");
const instances = @import("instances.zig");
const excnames = @import("../excnames.zig");
const Monomorphizer = mono.Monomorphizer;
const MonoError = mono.MonoError;
const ParamBinding = mono.ParamBinding;
const Scope = mono.Scope;
const VarInfo = mono.VarInfo;

/// Result of resolving a method via `super()` dispatch: the method node and the
/// class in the MRO that owns it. Named (not anonymous) so the delegating
/// wrapper in mod.zig can share the exact return type.
pub const MethodAfter = struct { node: *Node, owner: []const u8 };

/// Un parámetro que llega con una colección vacía (el `log=[]` por defecto)
/// toma los elementos que el cuerpo le da, como en una función.
fn fixEmptyParams(self: *Monomorphizer, bindings: []ParamBinding, f: ast.FunctionDef, scope: *Scope) MonoError!void {
    for (bindings, 0..) |*b, bi| {
        // An instance method's receiver stays the object it is called on,
        // even when the body rebinds `self` (`self, other = _convert(self,
        // other)`): that is a local of its own. (A classmethod's `cls` may be
        // a subclass: it is widened as any parameter.)
        if (bi == 0 and !isStaticDef(f) and !hasDecorator(f.decorators, "classmethod")) continue;
        // Reassigned with another type, or a `None` the body sets to a value:
        // as in a function (see `instances.specialize`).
        if (scope.vars.get(b.name)) |vi0| {
            if ((vi0.ty.kind == .dynamic and b.ty.kind != .dynamic and b.ty.kind != .unknown) or
                (vi0.ty.kind == .optional and b.ty.kind == .none))
            {
                b.ty = vi0.ty;
                continue;
            }
        }
        if (!instances.collectionHasUnknown(self, b.ty)) continue;
        const vi = scope.vars.get(b.name) orelse continue;
        if (instances.collectionHasUnknown(self, vi.ty)) continue;
        b.ty = vi.ty;
        if (bi < f.params.len) {
            if (f.params[bi].default) |d| d.type_id = self.tid(vi.ty);
        }
    }
}

/// Whether the class still lacks an implementation of an `@abstractmethod`
/// of its bases (or its own): no object of it can exist.
pub fn isAbstract(self: *Monomorphizer, class_name: []const u8) bool {
    if (self.abstract_cache.get(class_name)) |a| return a;
    const a = for (self.mro(class_name)) |cn| {
        const cnode = self.classes.get(cn) orelse continue;
        const hit = for (cnode.data.class_def.methods) |m| {
            if (m.kind != .function_def or !m.data.function_def.is_abstract) continue;
            const resolved = classMethod(self, class_name, m.data.function_def.name) orelse continue;
            if (resolved.data.function_def.is_abstract) break true;
        } else false;
        if (hit) break true;
    } else false;
    self.abstract_cache.put(self.arena, class_name, a) catch {};
    return a;
}

/// A function of no receiver: a @staticmethod, or a def of the class body
/// with no parameters (only callable through the class, `C.f()`).
pub fn isStaticDef(f: ast.FunctionDef) bool {
    return hasDecorator(f.decorators, "staticmethod") or
        (f.params.len == 0 and !hasDecorator(f.decorators, "classmethod") and !hasDecorator(f.decorators, "property"));
}

pub fn hasDecorator(decorators: []*ast.Node, name: []const u8) bool {
    for (decorators) |d| {
        if (d.kind == .identifier and std.mem.eql(u8, d.data.identifier.name, name)) return true;
        if (d.kind == .call and d.data.call.callee.kind == .identifier and
            std.mem.eql(u8, d.data.call.callee.data.identifier.name, name)) return true;
    }
    return false;
}

/// If the decorators contain a property-setter form `@<prop>.setter`, returns
/// the property name (`<prop>`); otherwise null. A setter shares its method name
/// with the matching @property getter, so it is emitted under a distinct mangled
/// name (`Class_<prop>_setter`).
pub fn setterPropName(decorators: []*ast.Node) ?[]const u8 {
    return accessorPropName(decorators, "setter");
}

/// If the decorators contain a property-deleter form `@<prop>.deleter`, returns
/// the property name (`<prop>`); otherwise null. A deleter shares its method
/// name with the getter, so it is emitted under a distinct mangled name
/// (`Class_<prop>_deleter`).
pub fn deleterPropName(decorators: []*ast.Node) ?[]const u8 {
    return accessorPropName(decorators, "deleter");
}

/// Shared scanner for `@<prop>.<accessor>` decorators (accessor is "setter" or
/// "deleter"), returning the property name `<prop>` when present.
fn accessorPropName(decorators: []*ast.Node, accessor: []const u8) ?[]const u8 {
    for (decorators) |d| {
        if (d.kind == .member and std.mem.eql(u8, d.data.member.name, accessor) and
            d.data.member.target.kind == .identifier)
        {
            return d.data.member.target.data.identifier.name;
        }
    }
    return null;
}

/// Direct base class names of a class, in declaration order.
pub fn directBases(self: *Monomorphizer, class_name: []const u8) [][]const u8 {
    if (self.classes.get(class_name)) |cnode| {
        const cd = cnode.data.class_def;
        if (cd.bases.len > 0) return cd.bases;
        if (cd.base) |b| {
            // Synthesize a single-element slice for legacy single-base nodes.
            const one = self.arena.alloc([]const u8, 1) catch return &.{};
            one[0] = b;
            return one;
        }
    }
    return &.{};
}

/// Compute the C3 linearization (Python's MRO) for a class. The result starts
/// with the class itself, followed by its ancestors in C3 order. Unknown bases
/// (not declared in this program) are skipped. Falls back to a simple
/// depth-first order if C3 cannot be satisfied (mirrors a best-effort resolve).
pub fn mro(self: *Monomorphizer, class_name: []const u8) [][]const u8 {
    // (The classes' bases do not change: each one's order is computed once.)
    if (self.mro_cache.get(class_name)) |m| return m;
    var result = std.ArrayList([]const u8).empty;
    c3(self, class_name, &result) catch {};
    const m = result.toOwnedSlice(self.arena) catch return &.{};
    self.mro_cache.put(self.arena, class_name, m) catch {};
    return m;
}

fn c3(self: *Monomorphizer, class_name: []const u8, out: *std.ArrayList([]const u8)) MonoError!void {
    // Build the list of linearizations to merge: L[base] for each base, then
    // the list of direct bases themselves.
    const bases = directBases(self, class_name);
    var seqs = std.ArrayList([][]const u8).empty;
    for (bases) |b| {
        try seqs.append(self.arena, mro(self, b));
    }
    if (bases.len > 0) try seqs.append(self.arena, bases);

    try appendUnique(self, out, class_name);
    // C3 merge.
    while (true) {
        var any = false;
        var picked: ?[]const u8 = null;
        for (seqs.items) |seq| {
            if (seq.len == 0) continue;
            any = true;
            const head = seq[0];
            // head is a valid candidate if it does not appear in the tail of
            // any sequence.
            var in_tail = false;
            for (seqs.items) |other| {
                if (other.len <= 1) continue;
                for (other[1..]) |t| {
                    if (std.mem.eql(u8, t, head)) {
                        in_tail = true;
                        break;
                    }
                }
                if (in_tail) break;
            }
            if (!in_tail) {
                picked = head;
                break;
            }
        }
        if (!any) break;
        const head = picked orelse blk: {
            // Inconsistent hierarchy: fall back to the first non-empty head.
            for (seqs.items) |seq| {
                if (seq.len > 0) break :blk seq[0];
            }
            break;
        };
        try appendUnique(self, out, head);
        // Remove `head` from the front of every sequence where it leads.
        for (seqs.items) |*seq| {
            if (seq.len > 0 and std.mem.eql(u8, seq.*[0], head)) {
                seq.* = seq.*[1..];
            }
        }
    }
}

fn appendUnique(self: *Monomorphizer, out: *std.ArrayList([]const u8), name: []const u8) MonoError!void {
    for (out.items) |x| {
        if (std.mem.eql(u8, x, name)) return;
    }
    try out.append(self.arena, name);
}

/// Resolve a method by searching the class's MRO (Python lookup order).
pub fn classMethod(self: *Monomorphizer, class_name: []const u8, method: []const u8) ?*Node {
    // (The classes' bodies do not change while the program is
    // monomorphized: each answer is looked for once.)
    const key = MethodKey{ .class_name = class_name, .method = method };
    if (self.class_method_cache.get(key)) |found| return found;
    const found = classMethodUncached(self, class_name, method);
    self.class_method_cache.put(self.arena, key, found) catch {};
    return found;
}

/// The classes that have a method `name` (`classMethod`), in the order the
/// program's classes are kept (`Monomorphizer.classes`): found once per name.
pub fn withMethod(self: *Monomorphizer, name: []const u8) []const []const u8 {
    if (self.classes_with_method.get(name)) |cs| return cs;
    var out = std.ArrayList([]const u8).empty;
    var it = self.classes.iterator();
    while (it.next()) |e| if (classMethod(self, e.key_ptr.*, name) != null) out.append(self.arena, e.key_ptr.*) catch {};
    self.classes_with_method.put(self.arena, name, out.items) catch {};
    return out.items;
}

/// The key of `Monomorphizer.class_method_cache`: a class and a name, by
/// their texts.
pub const MethodKey = struct {
    class_name: []const u8,
    method: []const u8,
    pub const Ctx = struct {
        pub fn hash(_: Ctx, k: MethodKey) u64 {
            var h = std.hash.Wyhash.init(0);
            h.update(k.class_name);
            h.update(&.{0});
            h.update(k.method);
            return h.final();
        }
        pub fn eql(_: Ctx, a: MethodKey, b: MethodKey) bool {
            return std.mem.eql(u8, a.class_name, b.class_name) and std.mem.eql(u8, a.method, b.method);
        }
    };
};

fn classMethodUncached(self: *Monomorphizer, class_name: []const u8, method: []const u8) ?*Node {
    const order = mro(self, class_name);
    for (order) |cn| {
        if (self.classes.get(cn)) |cnode| {
            for (cnode.data.class_def.methods) |m| {
                if (std.mem.eql(u8, m.data.function_def.name, method)) return m;
            }
            // A class attribute of that name in a class before the one
            // with the method hides it (`concat_path = operator.add` over
            // a base's staticmethod).
            for (cnode.data.class_def.class_attrs) |ca| if (ca.kind == .assign and ca.data.assign.target_node == null and
                !ca.data.assign.bare_annot and std.mem.eql(u8, ca.data.assign.target, method)) return null;
        }
    }
    return null;
}

/// Whether instances of the program's class are hashable, as Python says:
/// the first class of the MRO that defines `__hash__` or `__eq__` decides
/// (an `__eq__` with no `__hash__` beside it, or `__hash__ = None`, drops
/// the hash); with neither, `object`'s.
pub fn classHashable(self: *Monomorphizer, class_name: []const u8) bool {
    for (mro(self, class_name)) |cn| {
        const cnode = self.classes.get(cn) orelse continue;
        const cd = cnode.data.class_def;
        for (cd.class_attrs) |ca| if (ca.kind == .assign and ca.data.assign.target_node == null and
            std.mem.eql(u8, ca.data.assign.target, "__hash__"))
        {
            return ca.data.assign.value.kind != .none_literal;
        };
        var eq = false;
        for (cd.methods) |m| {
            if (std.mem.eql(u8, m.data.function_def.name, "__hash__")) return true;
            if (std.mem.eql(u8, m.data.function_def.name, "__eq__")) eq = true;
        }
        if (eq) return false;
    }
    return true;
}

/// Returns true if the named method on the class (or its MRO) is a @property.
pub fn isProperty(self: *Monomorphizer, class_name: []const u8, method: []const u8) bool {
    if (classMethod(self, class_name, method)) |m| {
        return hasDecorator(m.data.function_def.decorators, "property");
    }
    return false;
}

/// Resolve the @<prop>.setter method for a property, searching the MRO.
/// Because a getter and setter share a name, this matches specifically the
/// definition decorated with `@<prop>.setter`.
pub fn propertySetter(self: *Monomorphizer, class_name: []const u8, prop: []const u8) ?*Node {
    const order = mro(self, class_name);
    for (order) |cn| {
        if (self.classes.get(cn)) |cnode| {
            for (cnode.data.class_def.methods) |m| {
                const f = m.data.function_def;
                if (std.mem.eql(u8, f.name, prop)) {
                    if (setterPropName(f.decorators)) |_| return m;
                }
            }
        }
    }
    return null;
}

/// Returns true if the named property on the class (or its MRO) has a setter.
pub fn hasSetter(self: *Monomorphizer, class_name: []const u8, prop: []const u8) bool {
    return propertySetter(self, class_name, prop) != null;
}

/// Resolve the @<prop>.deleter method for a property, searching the MRO.
/// Matches specifically the definition decorated with `@<prop>.deleter`.
pub fn propertyDeleter(self: *Monomorphizer, class_name: []const u8, prop: []const u8) ?*Node {
    const order = mro(self, class_name);
    for (order) |cn| {
        if (self.classes.get(cn)) |cnode| {
            for (cnode.data.class_def.methods) |m| {
                const f = m.data.function_def;
                if (std.mem.eql(u8, f.name, prop)) {
                    if (deleterPropName(f.decorators)) |_| return m;
                }
            }
        }
    }
    return null;
}

/// Returns true if the named property on the class (or its MRO) has a deleter.
pub fn hasDeleter(self: *Monomorphizer, class_name: []const u8, prop: []const u8) bool {
    return propertyDeleter(self, class_name, prop) != null;
}

/// Returns true if the named method on the class (or its MRO) is a @staticmethod.
pub fn isStaticMethod(self: *Monomorphizer, class_name: []const u8, method: []const u8) bool {
    if (classMethod(self, class_name, method)) |m| {
        return isStaticDef(m.data.function_def);
    }
    return false;
}

/// Returns true if the named method on the class (or its MRO) is a @classmethod.
pub fn isClassMethod(self: *Monomorphizer, class_name: []const u8, method: []const u8) bool {
    if (classMethod(self, class_name, method)) |m| {
        return hasDecorator(m.data.function_def.decorators, "classmethod");
    }
    return false;
}

/// Resolve a method starting *after* a given class in another class's MRO.
/// This implements `super()` dispatch: the next definition in linearization
/// order after `after_class`.
pub fn classMethodAfter(self: *Monomorphizer, instance_class: []const u8, after_class: []const u8, method: []const u8) ?MethodAfter {
    const order = mro(self, instance_class);
    var past = false;
    for (order) |cn| {
        if (!past) {
            if (std.mem.eql(u8, cn, after_class)) past = true;
            continue;
        }
        if (self.classes.get(cn)) |cnode| {
            for (cnode.data.class_def.methods) |m| {
                if (std.mem.eql(u8, m.data.function_def.name, method)) {
                    return .{ .node = m, .owner = cn };
                }
            }
        }
    }
    return null;
}

/// `Base.m(self, ...)`: el primer `m` del MRO de la instancia a partir de
/// `from` (incluida).
pub fn classMethodFrom(self: *Monomorphizer, instance_class: []const u8, from: []const u8, method: []const u8) ?MethodAfter {
    const order = mro(self, instance_class);
    var on = false;
    for (order) |cn| {
        if (!on and !std.mem.eql(u8, cn, from)) continue;
        on = true;
        if (self.classes.get(cn)) |cnode| {
            for (cnode.data.class_def.methods) |m| {
                if (std.mem.eql(u8, m.data.function_def.name, method)) {
                    return .{ .node = m, .owner = cn };
                }
            }
        }
    }
    return null;
}

/// La clase explícita de un `super("Base")` que produce `Base.m(self, ...)`
/// (ver desugar.zig), o null para un `super()` normal.
pub fn superFrom(call: *const Node) ?[]const u8 {
    const c = call.data.call;
    if (c.args.len != 1 or c.args[0].kind != .string_literal) return null;
    return c.args[0].data.string_literal.value;
}

/// Resolve the type of a class field, if known, searching the MRO.
pub fn fieldType(self: *Monomorphizer, class_name: []const u8, field: []const u8) ?*Type {
    const order = mro(self, class_name);
    for (order) |cn| {
        self.noteDep('f', cn) catch {};
        if (self.class_fields.get(cn)) |fm| {
            if (fm.get(field)) |t| return t;
        }
    }
    return null;
}

/// Specialize a class constructor: bind self + args, walk __init__ to learn
/// field types, and record them. Returns the instance type.
/// `site`, the call that builds the object, records its `__init__`.
pub fn specializeClass(self: *Monomorphizer, class_name: []const u8, arg_types: []const *Type, line: usize, col: usize, site: ?*Node) MonoError!*Type {
    const inst_ty = try self.store.mkInstance(class_name);
    // (An object of it is built: its class statement ran, its module's code.)
    try self.needsModuleOf(class_name);
    try self.constructed.put(self.arena, class_name, {});
    try self.noteConstructedSite(class_name);
    const init_m = classMethod(self, class_name, "__init__");
    if (init_m) |m| {
        const target = try specializeMethodNamed(self, class_name, m, inst_ty, arg_types, line, col);
        if (site) |n| n.target = target;
    }
    // Dynamic attribute hooks are invoked implicitly by codegen (on attribute
    // read/write), never via an explicit call site, so force their
    // specialization here (after __init__, so field types learned from the
    // constructor are already recorded).
    try attrHooks(self, class_name, inst_ty, line, col);
    return inst_ty;
}

/// The attribute hooks of the class (`__setattr__`, `__getattr__`,
/// `__delattr__`, `__getattribute__`) for an object of it: `name` is always a string,
/// `value` dynamic. Once per pass and class (`hooks_done`).
fn attrHooks(self: *Monomorphizer, class_name: []const u8, inst_ty: *Type, line: usize, col: usize) MonoError!void {
    if (self.hooks_done.contains(class_name)) return;
    try self.hooks_done.put(self.arena, class_name, {});
    const str_ty = try self.store.mkString();
    if (classMethod(self, class_name, "__setattr__")) |m| {
        try specializeMethod(self, class_name, m, inst_ty, &[_]*Type{ str_ty, try self.store.mkUnknown() }, line, col);
    }
    if (classMethod(self, class_name, "__getattr__")) |m| {
        try specializeMethod(self, class_name, m, inst_ty, &[_]*Type{str_ty}, line, col);
    }
    // (`del obj.x` goes through it: codegen unpack_and_del.)
    if (classMethod(self, class_name, "__delattr__")) |m| {
        try specializeMethod(self, class_name, m, inst_ty, &[_]*Type{str_ty}, line, col);
    }
    if (classMethod(self, class_name, "__getattribute__")) |m| {
        try specializeMethod(self, class_name, m, inst_ty, &[_]*Type{str_ty}, line, col);
    }
}

/// Specialize a method, binding self (params[0]) to the instance type and the
/// remaining params to the call argument types. Walks the body to learn field
/// and return types, and to drive nested specializations.
/// ¿El cuerpo llama a `super().__init__(...)` sin que haya un `__init__` de
/// usuario por encima? Entonces la base es integrada (una excepción) y el
/// mensaje se guarda en el objeto.
fn bodyCallsBuiltinSuperInit(self: *Monomorphizer, class_name: []const u8, definer: []const u8, body: []const *Node) bool {
    for (body) |st| {
        if (st.kind != .expr_stmt) continue;
        const e = st.data.expr_stmt.expr;
        if (e.kind != .call or e.data.call.callee.kind != .member) continue;
        const mem = e.data.call.callee.data.member;
        if (!std.mem.eql(u8, mem.name, "__init__")) continue;
        if (mem.target.kind != .call) continue;
        if (mem.target.data.call.callee.kind != .identifier) continue;
        if (!std.mem.eql(u8, mem.target.data.call.callee.data.identifier.name, "super")) continue;
        // El `super()` se resuelve desde la clase que **define** el método, no
        // desde la instancia: un `__init__` heredado sigue apuntando a la
        // excepción integrada aunque la subclase tenga ancestros por medio.
        if (classMethodAfter(self, class_name, definer, "__init__") == null) return true;
    }
    return false;
}

/// Toda excepción del usuario lleva su mensaje en el objeto.
///
/// En Python el mensaje no lo pone `super().__init__`: lo pone
/// `BaseException.__new__`, que guarda los argumentos del constructor, y
/// `str(e)` es el primero de ellos. Una clase que solo hace `self.m = msg` sin
/// llamar a `super()` imprime igualmente el mensaje. Por eso el campo existe en
/// cuanto la clase es una excepción, y no solo cuando hay un `super()` a la
/// vista.
pub fn ensureMsgField(self: *Monomorphizer, class_name: []const u8) MonoError!void {
    if (!isExceptionClass(self, class_name)) return;
    if (self.class_fields.get(class_name)) |fm| {
        if (fm.get("__zy_msg") == null) {
            try fm.put("__zy_msg", try self.store.mkString());
        }
        // The constructor's arguments, for `e.args` (a dynamic tuple, or
        // None when they cannot be held that way).
        if (fm.get("__zy_args") == null) {
            try fm.put("__zy_args", try self.store.mkDynamic());
        }
    }
}

/// ¿Desciende esta clase de una excepción integrada?
pub fn isExceptionClass(self: *Monomorphizer, name: []const u8) bool {
    var cur: ?[]const u8 = name;
    var guard: usize = 0;
    while (cur) |cn| : (guard += 1) {
        if (guard > 64) return false;
        if (isBuiltinExcName(cn)) return true;
        const cnode = self.classes.get(cn) orelse return false;
        cur = cnode.data.class_def.base;
    }
    return false;
}

fn isBuiltinExcName(name: []const u8) bool {
    for (excnames.builtin_exc) |b| {
        if (std.mem.eql(u8, b.name, name)) return true;
    }
    return false;
}

pub fn specializeMethod(self: *Monomorphizer, class_name: []const u8, m: *Node, self_ty: *Type, arg_types_in: []const *Type, line: usize, col: usize) MonoError!void {
    if (@import("instances.zig").trace_dyn) for (arg_types_in, 0..) |at, i| {
        if (!self.speculative and (at.kind == .dynamic or (at.elem != null and at.elem.?.kind == .dynamic))) mono.dbgPrint("zy: dynamic argument {d} ({s}) of {s}.{s}, from {s} at file {d} line {d}\n", .{ i, @import("../types.zig").typeSuffix(self.arena, at) catch "?", class_name, m.data.function_def.name, self.cur_mangled, self.cur_file, line });
    };
    _ = try specializeMethodNamed(self, class_name, m, self_ty, arg_types_in, line, col);
}

/// `specializeMethod`, returning the name of the specialization (what a
/// node that runs it records in `Node.target`).
/// Whether an object of class `c` of the program is one of the built-in
/// type `t` (`class L(list)`; a named tuple is a `tuple`; every class is an
/// `object`).
pub fn builtinBased(m: *Monomorphizer, c: []const u8, t: []const u8) bool {
    if (std.mem.eql(u8, t, "object")) return true;
    const bt = builtinBaseOf(m, c) orelse return false;
    return std.mem.eql(u8, bt, t);
}
/// The built-in type class `c` of the program is built on (in its MRO
/// before `object`): `class L(list)`'s `list`, a named tuple's `tuple`.
pub fn builtinBaseOf(m: *Monomorphizer, c: []const u8) ?[]const u8 {
    for (m.mro(c)) |anc| if (m.classes.get(anc)) |cn| {
        const cd = cn.data.class_def;
        if (cd.builtin_base) |bb| return bb;
        if (cd.is_namedtuple) return "tuple";
    };
    return null;
}

/// The method `m` of `class_name` called on a receiver of type `recv_ty`
/// (a method call, an operator's dunder, `obj[k]`, `x in obj`): its
/// specialization for these types; for a value of the class or of any of
/// its subclasses (`__ZyPoly_<base>`), the dispatcher runs the version each
/// class of the hierarchy has (`instances.dispatchPoly`), and
/// the base's is the one named here (codegen `methodCallee`).
pub fn specializeOnReceiver(self: *Monomorphizer, class_name: []const u8, m: *Node, recv_ty: *Type, arg_types: []const *Type, line: usize, col: usize) MonoError![]const u8 {
    if (recv_ty.kind == .instance and recv_ty.is_polymorphic and !recv_ty.is_class_ref) {
        try instances.dispatchPoly(self, recv_ty.class_name, m.data.function_def.name);
        return std.fmt.allocPrint(self.arena, "{s}_{s}", .{ class_name, m.data.function_def.name });
    }
    return specializeMethodNamed(self, class_name, m, recv_ty, arg_types, line, col);
}

pub fn specializeMethodNamed(self: *Monomorphizer, class_name: []const u8, m: *Node, self_ty_in: *Type, arg_types_in: []const *Type, line: usize, col: usize) MonoError![]const u8 {
    const r = try specializeMethodNamed0(self, class_name, m, self_ty_in, arg_types_in, line, col);
    // `__iter__` of a class that is its own iterator (`__next__` too): an
    // object iterated as a value of any type runs its `__next__` (the
    // generator's `__zy_iter_p`), so it is needed as well.
    if (std.mem.eql(u8, m.data.function_def.name, "__iter__") and self_ty_in.kind == .instance and !self_ty_in.is_class_ref) {
        if (classMethod(self, class_name, "__next__")) |nx| if (nx.data.function_def.params.len == 1) {
            _ = try specializeMethodNamed0(self, class_name, nx, self_ty_in, &.{}, line, col);
        };
    }
    return r;
}

fn specializeMethodNamed0(self: *Monomorphizer, class_name: []const u8, m: *Node, self_ty_in: *Type, arg_types_in: []const *Type, line: usize, col: usize) MonoError![]const u8 {
    // (Its class, and the one that defines it, exist: their modules ran.)
    try self.needsModuleOf(class_name);
    if (m.data.function_def.class_name) |owner| try self.needsModuleOf(owner);
    // A classmethod gets the class, also when called through an object of it
    // (`obj.make()`: `cls` is `type(obj)`).
    const self_ty = if (hasDecorator(m.data.function_def.decorators, "classmethod") and self_ty_in.kind == .instance and !self_ty_in.is_class_ref and !self_ty_in.is_polymorphic)
        try self.store.mkClassRef(self_ty_in.class_name)
    else
        self_ty_in;
    // A classmethod whose `cls` a function defined in it captures (`def
    // create(): return cls(...)`, held as a value of any type): the class
    // is built from that value when it runs, so its constructor by value
    // exists (`class_values`).
    if (self_ty.kind == .instance and self_ty.is_class_ref and m.data.function_def.params.len > 0 and
        clsCapturedInNested(m.data.function_def.body, m.data.function_def.params[0].name))
    {
        var it = self.classes.keyIterator();
        while (it.next()) |cn| if (!self.inactive_classes.contains(cn.*) and self.isSubclassOf(cn.*, self_ty.class_name)) {
            if (@import("instances.zig").trace_dyn and !self.class_values.contains(cn.*)) mono.dbgPrint("zy: class value {s} (a classmethod's captured cls)\n", .{cn.*});
            try self.class_values.put(self.arena, cn.*, {});
            try self.noteClassValSite(cn.*);
        };
    }
    // An object of the class has its attribute hooks (`__getattr__`...),
    // which the generator calls on reads of names the class lacks, whether
    // or not the program builds one itself (a method of a base reached
    // through a subclass's object).
    if (self_ty.kind == .instance and !self_ty.is_class_ref) try attrHooks(self, class_name, self_ty, line, col);
    // `super().__init__(msg)` sobre una excepción integrada guarda el mensaje
    // en el objeto (ver codegen/call.zig): el campo tiene que existir.
    const f = m.data.function_def;
    // A @property setter/deleter shares its method name with the getter, so
    // each is emitted under a distinct mangled name (`Class_<prop>_setter` /
    // `Class_<prop>_deleter`).
    const is_setter = setterPropName(f.decorators) != null;
    const is_deleter = deleterPropName(f.decorators) != null;
    // For a receiver of any type (an object of a class made at run time
    // that inherits it, `__zy_rt_lookup`): a version of its own.
    const dyn_recv: []const u8 = if (!isStaticDef(f) and self_ty.kind == .dynamic) "__zydyn" else "";
    const mangled = if (is_setter)
        try self.keyPrint("{s}_{s}_setter{s}", .{ class_name, f.name, dyn_recv })
    else if (is_deleter)
        try self.keyPrint("{s}_{s}_deleter{s}", .{ class_name, f.name, dyn_recv })
    else
        try self.keyPrint("{s}_{s}{s}", .{ class_name, f.name, dyn_recv });
    const arg_types = try instances.settleArgs(self, m, if (isStaticDef(f)) 0 else 1, arg_types_in);
    // Una función se especializa por la combinación de tipos de sus
    // argumentos; un método tiene que hacer lo mismo, o `e.dos(3)` y
    // `e.dos("ab")` chocan.
    //
    // La primera especialización conserva el nombre **sin sufijo**, y solo las
    // siguientes lo llevan. No es una comodidad: los dunders se nombran a pelo
    // en muchos sitios —los puentes del runtime, los despachadores
    // polimórficos, `super()`— y renombrarlos todos a la vez sería un cambio
    // enorme para un caso que casi nunca aparece. Así, el programa monomórfico
    // de siempre genera exactamente el mismo código que antes.
    const sig = try instances.mangle(self, "", arg_types);
    const mangled_full = if (self.method_sigs.get(mangled)) |first|
        (if (std.mem.eql(u8, first, sig))
            mangled
        else if (classMethod(self, class_name, try self.keyPrint("{s}{s}", .{ m.data.function_def.name, sig })) != null)
            // `save` for a str would be `save_str`, the name of another
            // method of the class: a separator of its own.
            try self.keyPrint("{s}__zs{s}", .{ mangled, sig })
        else
            try self.keyPrint("{s}{s}", .{ mangled, sig }))
    else blk: {
        try self.method_sigs.put(mangled, sig);
        break :blk mangled;
    };
    const pending_mc = self.pending_method_call;
    self.pending_method_call = null;
    if (pending_mc) |mc| {
        const skip: usize = if (isStaticDef(f)) 0 else 1;
        try @import("types_resolve/function_values.zig").recordParamsFnFlow(self, mangled_full, f.params[@min(skip, f.params.len)..], mc, arg_types);
    }
    const eff_key = try self.keyPrint("M:{s}", .{mangled_full});
    if (self.method_seen.contains(mangled_full)) {
        // Whoever calls it reads what it returns.
        try self.noteDep('r', self.method_hint_keys.get(mangled_full) orelse mangled_full);
        try self.unspeculate('M', mangled_full);
        try self.replaySpecEffect(eff_key);
        return mangled_full;
    }
    try self.enterSpecEffect(eff_key);
    var eff_ok = false;
    defer if (eff_ok) self.exitSpecEffect(eff_key) catch {} else {
        if (self.effect_stack.items.len > 0) _ = self.effect_stack.pop();
    };
    try self.method_seen.put(mangled_full, {});
    // A specialization that fails (caught by whoever tries it for a table
    // by name) does not exist: a later call specializes it again.
    errdefer _ = self.method_seen.remove(mangled_full);
    // This specialization's own copy of the body (`ownBody`) and its return
    // type from the previous pass (`ret_hints`), by its types: the
    // unsuffixed name goes to whichever signature a pass meets first.
    const spec_key = try self.keyPrint("{s}{s}", .{ mangled, sig });
    try self.method_hint_keys.put(self.arena, mangled_full, spec_key);
    try self.noteDep('r', spec_key);
    try self.noteSpeculative(mangled_full);
    // (One the program's own code reaches is walked as such.)
    const saved_speculative = self.speculative;
    if (self.real_specs.contains(mangled_full)) self.speculative = false;
    defer self.speculative = saved_speculative;
    try self.respecs.put(self.arena, .{ .kind = 'M', .name = mangled_full }, .{ .method = .{ .class_name = class_name, .m = m, .self_ty = self_ty, .args = try self.arena.dupe(*Type, arg_types) } });
    const saved_spec = self.cur_spec;
    self.cur_spec = .{ .kind = 'M', .name = mangled_full };
    defer self.cur_spec = saved_spec;
    const body = try self.ownBody(spec_key, f.body);

    const is_static = isStaticDef(f);

    var scope = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = null };
    var bindings = try self.arena.alloc(ParamBinding, f.params.len);
    for (f.params, 0..) |p, i| {
        var pt: *Type = undefined;
        // @staticmethod has no implicit first parameter: every parameter maps
        // directly to a call argument. @classmethod / instance methods bind
        // the first parameter (cls / self) to self_ty.
        const implicit_self = !is_static;
        if (i == 0 and implicit_self) {
            pt = self_ty;
        } else {
            const ai = if (implicit_self) i - 1 else i;
            // A parameter the call did not supply positionally takes the type
            // of its default (it may still be passed by keyword, whose value
            // has the same type in practice); without a default it stays
            // unknown.
            pt = if (ai < arg_types.len)
                arg_types[ai]
            else if (p.default) |d|
                self.walkExpr(d, &scope) catch try self.store.mkUnknown()
            else
                try self.store.mkUnknown();
            if (p.type_annot != null) {
                if (try self.annotParamOf(p, pt, &scope)) |annotated| pt = annotated;
            }
            // `**kw` is a dict of str keys whatever the call gave it (a
            // specialization made ahead of any call has no type for it).
            if (p.is_kwarg and pt.kind != .dict) pt = try self.store.mkDict(try self.store.mkString(), try self.store.mkDynamic());
            // A default function value passed into a dynamic parameter slot
            // (e.g. `def __int__(a, _index=operator.index):` called as `int(f)`)
            // is boxed into `ZyAny` at the call site: mark it boxed so it is
            // callable through `__zy_eval_fns`, and record its `fn_flow`.
            if (p.default) |d| {
                const fv_mod = @import("types_resolve/function_values.zig");
                if (ai >= arg_types.len) try fv_mod.recordParamFlow(self, mangled_full, p.name, d, pt);
                if (pt.kind == .dynamic) {
                    const dt: ?*Type = if (d.type_id != 0) self.store.types.items[d.type_id - 1] else null;
                    if ((dt != null and dt.?.kind == .func) or fv_mod.holdsFunction(self, d) or (try fv_mod.fnFlowOf(self, d)) != null) {
                        try fv_mod.markFnBoxedNode(self, d);
                    }
                }
            }
        }
        // (The variable may hold more than the argument: see paramVarType.
        // Not the receiver, `self`/`cls`, which is the object or the class.)
        const held = if (i == 0 and implicit_self) null else self.paramVarType(body, p.name, pt);
        try scope.vars.put(p.name, .{ .ty = held orelse pt });
        // `**kw` is a new dict at every call: it is made of the type of
        // what the body puts in it too.
        bindings[i] = .{ .name = p.name, .ty = if (p.is_kwarg) try self.kwargsBinding(pt, held) else pt };
    }
    // Las pistas se indexan como los argumentos de la llamada, sin `self`.

    const saved_self = self.cur_self_class;
    const saved_method = self.cur_method_class;
    const saved_params = self.cur_params;
    const saved_body = self.cur_body;
    const saved_mangled = self.cur_mangled;
    self.cur_self_class = if (self_ty.kind == .instance) self_ty.class_name else class_name;
    self.cur_method_class = f.class_name orelse class_name;
    const saved_def = self.cur_def;
    self.cur_def = m;
    self.cur_params = bindings;
    self.cur_body = body;
    self.cur_mangled = mangled_full;
    const saved_locals = self.enterLocals();
    defer self.exitLocals(saved_locals);
    defer {
        self.cur_self_class = saved_self;
        self.cur_method_class = saved_method;
        self.cur_params = saved_params;
        self.cur_body = saved_body;
        self.cur_mangled = saved_mangled;
        self.cur_def = saved_def;
    }

    var ret_ty: *Type = try self.store.mkVoid();
    var unknown_ret = false;
    var dead = false;
    var saw_bare = false;
    for (body) |stmt| {
        if (self.takeDead()) {
            dead = true;
            break;
        }
        const maybe_ret = try self.walkStmt(stmt, &scope);
        if (maybe_ret) |rt| {
            // A value not known yet (a call back into a method still being
            // specialized): the method does return something.
            if (rt.kind == .unknown) unknown_ret = true;
            // A `return` with no value: None where it runs.
            if (rt.kind == .void) saw_bare = true;
            ret_ty = try self.unifyReturn(ret_ty, rt);
        }
    }
    if (self.takeDead()) dead = true;
    if (unknown_ret and !f.is_generator and (ret_ty.kind == .void or ret_ty.kind == .unknown))
        ret_ty = if (self.unknown_dynamic) try self.store.mkDynamic() else try self.store.mkUnknown();
    if (!f.is_generator and saw_bare and ret_ty.kind != .void and ret_ty.kind != .none and ret_ty.kind != .unknown)
        ret_ty = (try instances.unifyAssign(self, ret_ty, try self.store.mkNone())) orelse try self.store.mkDynamic();
    // `out = []`, `return out` y después `out.append(x)`: el `return` se vio
    // con la lista sin tipo; una segunda vuelta lo ve ya fijado.
    if (!f.is_generator and @import("types_resolve.zig").typeHasHole(ret_ty) and ret_ty.kind != .unknown) {
        var ret2: *Type = try self.store.mkVoid();
        for (body) |stmt| {
            if (self.takeDead()) break;
            if (try self.walkStmt(stmt, &scope)) |rt| ret2 = try self.unifyReturn(ret2, rt);
        }
        _ = self.takeDead();
        if (ret2.kind != .void) ret_ty = ret2;
    }
    if (!f.is_generator) ret_ty = try instances.fallOffRet(self, ret_ty, body, dead);
    ret_ty = try instances.retAsValue(self, ret_ty);
    try instances.retIntoDynamic(self, f.is_generator, ret_ty, body);
    try fixEmptyParams(self, bindings, f, &scope);
    if (ret_ty.kind != .unknown and ret_ty.kind != .void) try self.ret_hints.put(spec_key, ret_ty);

    try self.addMethod(.{
        .class_name = class_name,
        .def_class = f.class_name orelse class_name,
        .method_name = f.name,
        .mangled_name = mangled_full,
        .params = bindings,
        .ret = ret_ty,
        .body = body,
        .is_static = isStaticDef(f),
        .is_class = hasDecorator(f.decorators, "classmethod"),
        .is_property = hasDecorator(f.decorators, "property"),
        .is_setter = is_setter,
        .is_deleter = is_deleter,
    });
    eff_ok = true;
    return mangled_full;
}

/// The arguments of the one specialization of a `super()` target, joined
/// with `args` (kept across passes: a full pass starts from what every call
/// gave). The new join when it widened, else null.
fn joinSuperArgs(self: *Monomorphizer, mangled: []const u8, args: []const *Type) MonoError!?[]*Type {
    const prev = self.super_joins.get(mangled) orelse {
        try self.super_joins.put(self.arena, mangled, try self.arena.dupe(*Type, args));
        return null;
    };
    var joined = prev;
    var widened = false;
    for (args, 0..) |at, i| {
        if (i >= joined.len or joined[i].eql(at) or at.kind == .unknown) continue;
        if (joined[i].kind == .unknown) {
            if (!widened) joined = try self.arena.dupe(*Type, joined);
            joined[i] = at;
            widened = true;
            continue;
        }
        const j = (try instances.unifyAssign(self, joined[i], at)) orelse try self.store.mkDynamic();
        if (j.eql(joined[i])) continue;
        if (!widened) joined = try self.arena.dupe(*Type, joined);
        joined[i] = j;
        widened = true;
    }
    if (!widened) return null;
    try self.super_joins.put(self.arena, mangled, joined);
    return joined;
}

/// The name of the `super()` specialization of `owner`'s method `name` for
/// an object of `inst_class` (`specializeSuperMethod`).
pub fn superSpecName(self: *Monomorphizer, inst_class: []const u8, owner: []const u8, name: []const u8) ![]const u8 {
    return std.fmt.allocPrint(self.arena, "{s}__super_{s}_{s}", .{ inst_class, owner, name });
}

/// Specialize a base-class method reached via `super()`, but bound to the
/// derived (instance) type. Because the codegen flattens inherited fields into
/// the derived struct, the base body runs correctly against `*Derived`. The
/// generated function gets a unique name so it never collides with the
/// derived class's own method of the same name. Returns its return type.
pub fn specializeSuperMethod(self: *Monomorphizer, inst_class: []const u8, owner: []const u8, m: *Node, arg_types_in: []const *Type, line: usize, col: usize) MonoError!*Type {
    const f = m.data.function_def;
    // A classmethod gets the class (`specializeMethodNamed`); a
    // staticmethod, no receiver.
    const is_static = isStaticDef(f);
    const is_class = !is_static and hasDecorator(f.decorators, "classmethod");
    const recv: usize = if (is_static) 0 else 1;
    const settled = try instances.settleArgs(self, m, recv, arg_types_in);
    const mangled = try superSpecName(self, inst_class, owner, f.name);
    // (With the arguments every call so far gave it, `joinSuperArgs`.)
    const arg_types = if (self.method_seen.contains(mangled)) settled else blk: {
        _ = try joinSuperArgs(self, mangled, settled);
        break :blk self.super_joins.get(mangled).?;
    };
    const spec_key = try instances.mangle(self, mangled, arg_types);
    try self.noteDep('r', spec_key);
    const eff_key = try self.keyPrint("S:{s}", .{mangled});
    if (self.method_seen.get(mangled)) |_| {
        try self.unspeculate('S', mangled);
        try self.replaySpecEffect(eff_key);
        // One specialization per class and method (its name says no more):
        // called again with arguments of other types (`Menu(menubar)` after
        // `Menu(root)`), each parameter takes both, walked again next step.
        if (try joinSuperArgs(self, mangled, arg_types)) |joined| {
            if (self.respecs.getPtr(.{ .kind = 'S', .name = mangled })) |rs| rs.super.args = joined;
            try self.dirty.put(self.arena, .{ .kind = 'S', .name = mangled }, {});
            self.respec_widened = true;
        }
        if (self.methodNamed(mangled)) |mi| return mi.ret;
        // Still being specialized (a recursive call): the previous pass's.
        return self.ret_hints.get(spec_key) orelse self.store.mkUnknown();
    }
    try self.enterSpecEffect(eff_key);
    var eff_ok = false;
    defer if (eff_ok) self.exitSpecEffect(eff_key) catch {} else {
        if (self.effect_stack.items.len > 0) _ = self.effect_stack.pop();
    };
    try self.method_seen.put(mangled, {});
    errdefer _ = self.method_seen.remove(mangled);
    try self.method_hint_keys.put(self.arena, mangled, spec_key);
    try self.noteSpeculative(mangled);
    // (One the program's own code reaches is walked as such.)
    const saved_speculative = self.speculative;
    if (self.real_specs.contains(mangled)) self.speculative = false;
    defer self.speculative = saved_speculative;
    try self.respecs.put(self.arena, .{ .kind = 'S', .name = mangled }, .{ .super = .{ .inst_class = inst_class, .owner = owner, .m = m, .args = try self.arena.dupe(*Type, arg_types) } });
    const saved_spec = self.cur_spec;
    self.cur_spec = .{ .kind = 'S', .name = mangled };
    defer self.cur_spec = saved_spec;
    const body = try self.ownBody(spec_key, f.body);

    const self_ty = if (is_class) try self.store.mkClassRef(inst_class) else try self.store.mkInstance(inst_class);
    var scope = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = null };
    var bindings = try self.arena.alloc(ParamBinding, f.params.len);
    for (f.params, 0..) |p, i| {
        var pt: *Type = undefined;
        if (i == 0 and recv == 1) {
            pt = self_ty;
        } else {
            const ai = i - recv;
            pt = if (ai < arg_types.len) arg_types[ai] else try self.store.mkUnknown();
            if (p.type_annot != null) {
                if (try self.annotParamOf(p, pt, &scope)) |annotated| pt = annotated;
            }
        }
        try scope.vars.put(p.name, .{ .ty = self.paramVarType(body, p.name, pt) orelse pt });
        bindings[i] = .{ .name = p.name, .ty = pt };
    }

    // Run the body in the context of the derived instance, with the defining
    // class set to `owner` so a nested super() chains to the next ancestor.
    const saved_self = self.cur_self_class;
    const saved_method = self.cur_method_class;
    const saved_params = self.cur_params;
    const saved_body = self.cur_body;
    const saved_mangled = self.cur_mangled;
    self.cur_self_class = inst_class;
    self.cur_method_class = owner;
    const saved_def = self.cur_def;
    self.cur_def = m;
    self.cur_params = bindings;
    self.cur_body = body;
    self.cur_mangled = mangled;
    const saved_locals = self.enterLocals();
    defer self.exitLocals(saved_locals);
    defer {
        self.cur_self_class = saved_self;
        self.cur_method_class = saved_method;
        self.cur_params = saved_params;
        self.cur_body = saved_body;
        self.cur_mangled = saved_mangled;
        self.cur_def = saved_def;
    }

    var ret_ty: *Type = try self.store.mkVoid();
    var unknown_ret = false;
    var dead = false;
    for (body) |stmt| {
        if (self.takeDead()) {
            dead = true;
            break;
        }
        const maybe_ret = try self.walkStmt(stmt, &scope);
        if (maybe_ret) |rt| {
            // A value not known yet (a call back into a method still being
            // specialized): the method does return something.
            if (rt.kind == .unknown) unknown_ret = true;
            ret_ty = try self.unifyReturn(ret_ty, rt);
        }
    }
    if (self.takeDead()) dead = true;
    if (unknown_ret and !f.is_generator and (ret_ty.kind == .void or ret_ty.kind == .unknown))
        ret_ty = if (self.unknown_dynamic) try self.store.mkDynamic() else try self.store.mkUnknown();
    if (!f.is_generator) ret_ty = try instances.fallOffRet(self, ret_ty, body, dead);
    ret_ty = try instances.retAsValue(self, ret_ty);
    try instances.retIntoDynamic(self, f.is_generator, ret_ty, body);
    _ = line;
    _ = col;
    try fixEmptyParams(self, bindings, f, &scope);
    if (ret_ty.kind != .unknown and ret_ty.kind != .void) try self.ret_hints.put(spec_key, ret_ty);

    try self.addMethod(.{
        .class_name = inst_class,
        .def_class = owner,
        .method_name = f.name,
        .mangled_name = mangled,
        .params = bindings,
        .ret = ret_ty,
        .body = body,
        .is_static = is_static,
        .is_class = is_class,
    });
    eff_ok = true;
    return ret_ty;
}

/// Whether a function or lambda defined in `body` reads the name `cls`.
fn clsCapturedInNested(body: []*Node, cls: []const u8) bool {
    const V = struct {
        cls: []const u8,
        depth: usize = 0,
        found: bool = false,
        fn go(v: *@This(), n: *Node) void {
            if (v.found) return;
            if (n.kind == .identifier and v.depth > 0 and std.mem.eql(u8, n.data.identifier.name, v.cls)) {
                v.found = true;
                return;
            }
            const nested = n.kind == .function_def or n.kind == .lambda_expr;
            if (nested) v.depth += 1;
            ast.forEachChild(n, v, go);
            if (nested) v.depth -= 1;
        }
    };
    var v = V{ .cls = cls };
    for (body) |st| v.go(st);
    return v.found;
}

/// A class of the `types` module standing for a type of the interpreter
/// (`types.CoroutineType`; `FunctionType` and the others are the types
/// themselves, `type(f)`, as in CPython): a value is one by its
/// kind (a function, a generator), not by being an object of the class
/// (codegen `isInstanceResult`), so `isinstance` does not narrow to it.
pub fn interpreterTypeStandIn(name: []const u8) bool {
    const pre = "zy_types__";
    if (!std.mem.startsWith(u8, name, pre)) return false;
    const tn = name[pre.len..];
    for ([_][]const u8{ "CoroutineType", "AsyncGeneratorType" }) |n| {
        if (std.mem.eql(u8, n, tn)) return true;
    }
    return false;
}
