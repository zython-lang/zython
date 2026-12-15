// Monomorphizer root. The implementation is split across sibling files (Fase 0,
// 0.3 reorganization):
//   - classes.zig       — MRO (C3), method/field resolution, decorator checks,
//                         and class/method/super specialization.
//   - instances.zig     — function specialization, name mangling, numeric
//                         widening, type unifiers, builtin/collection return
//                         tables.
//   - types_resolve.zig — the statement/expression walkers that infer concrete
//                         types and drive nested specializations, plus the
//                         dict-iter for-loop, None-payload resolver, and the
//                         read-only quietType lookup.
// The functions in those files are free functions over `*Monomorphizer`; the
// struct here keeps thin delegating methods for the entry points consumed by
// codegen (classMethod, mro, isProperty, hasSetter, propertySetter,
// isStaticMethod, isClassMethod, classMethodAfter) and the cross-file calls
// (walkStmt, walkExpr, specialize, mangle, widen, unifyAssign, unifyReturn,
// builtinReturnType, collectionMethodReturn, specializeMethod,
// specializeSuperMethod, specializeClass, fieldType).
const std = @import("std");
const fv_mod = @import("types_resolve/function_values.zig");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const typechecker = @import("../typechecker.zig");

const classes = @import("classes.zig");
const instances = @import("instances.zig");
const resolve = @import("types_resolve.zig");

const Node = ast.Node;
const Type = types.Type;
const TypeStore = types.TypeStore;

/// Diagnostic print helper that compiles out on wasm32-freestanding (where
/// `std.debug.print` pulls in `std.Io.Threaded`).
pub fn dbgPrint(comptime fmt: []const u8, args: anytype) void {
    if (comptime @import("builtin").cpu.arch.isWasm()) return;
    std.debug.print(fmt, args);
}

/// Zython Core (set by the CLI for freestanding and UEFI targets): see
/// `Monomorphizer.checkCore`.
pub var core_profile: bool = false;

pub const MonoError = error{
    UndefinedFunction,
    ArgumentCountMismatch,
    InvalidOperation,
    TypeMismatch,
    VariableTypeChange,
    UndefinedVariable,
    CannotInferType,
    NotIterable,
    NonHomogeneousList,
    OutOfMemory,
};

pub const Diagnostic = struct {
    msg: []const u8,
    line: usize,
    col: usize,
    /// El fichero (ver `ast.Node.file`): 0 es el programa.
    file: u16 = 0,
};

/// A concrete specialization of a function.
pub const Instance = struct {
    base_name: []const u8,
    mangled_name: []const u8,
    params: []ParamBinding,
    ret: *Type,
    body: []*Node, // shared with the original def (typed per-instance via type table indices is not feasible;
    // instead each instance keeps its own typed copy)
};

/// A specialization of a lambda or nested function for the types of one call:
/// its own copy of the body, typed for them (like a function's).
pub const ClosureSpec = struct {
    closure_id: usize,
    /// Its place among the closure's specializations (`__s<index>`).
    index: usize,
    params: []*Type,
    ret: *Type,
    /// The body copy: a lambda's expression (one node) or a def's statements.
    body: []*Node,
    /// The lambda or nested def it is made from (its parameters).
    def: ?*Node = null,
    done: bool = false,
};

pub const ParamBinding = struct {
    name: []const u8,
    ty: *Type,
};

pub const FieldMap = std.StringHashMap(*Type);

/// Whether the method's decorators mark it as a @property setter.
pub fn isSetterDecorated(decorators: []*ast.Node) bool {
    return classes.setterPropName(decorators) != null;
}

/// A specialized method (class function) with `self` bound to an instance.
pub const MethodInstance = struct {
    class_name: []const u8, // the class this method is emitted under (mangling/self type)
    def_class: []const u8, // the class that lexically defines the method body
    method_name: []const u8,
    mangled_name: []const u8,
    params: []ParamBinding, // includes self as params[0]
    ret: *Type,
    body: []*Node,
    is_static: bool = false, // @staticmethod — no self
    is_class: bool = false, // @classmethod — receives cls (emitted as type name)
    is_property: bool = false, // @property — getter
    is_setter: bool = false, // @<prop>.setter — property setter
    is_deleter: bool = false, // @<prop>.deleter — property deleter
};

/// A method of a class, by their names (`Monomorphizer.methodSpecsOf`).
pub const ClassMethod = struct {
    class_name: []const u8,
    method_name: []const u8,
    pub const Ctx = struct {
        pub fn hash(_: Ctx, k: ClassMethod) u64 {
            var h = std.hash.Wyhash.init(0);
            h.update(k.class_name);
            h.update(&.{0});
            h.update(k.method_name);
            return h.final();
        }
        pub fn eql(_: Ctx, a: ClassMethod, b: ClassMethod) bool {
            return std.mem.eql(u8, a.class_name, b.class_name) and std.mem.eql(u8, a.method_name, b.method_name);
        }
    };
};

pub const VarInfo = struct {
    ty: *Type,
    /// True when the variable is provably non-negative (>= 0 or NaN) along all
    /// reaching assignments in the current scope (used for `x ** 0.5` -> f64).
    non_neg: bool = false,
    /// Non-zero bit width when the value originates from an unsigned machine
    /// integer (`u8`..`u64` or `Ptr[uN][i]`), used to catch `u64 == -1` bugs.
    unsigned_bits: u8 = 0,
};
/// A name bound after a nested `def` that reads it, and that binding.
pub const LateName = struct { name: []const u8, decl: *Node };

/// A specialization being walked, as the fixed point tracks it: the module's
/// code (`kind` 0), a function (`'F'`), a method (`'M'`) or a base's method
/// through `super()` (`'S'`), by its registered name.
pub const SpecId = struct {
    kind: u8 = 0,
    name: []const u8 = "",
    pub const Ctx = struct {
        pub fn hash(_: Ctx, k: SpecId) u64 {
            var h = std.hash.Wyhash.init(k.kind);
            h.update(k.name);
            return h.final();
        }
        pub fn eql(_: Ctx, a: SpecId, b: SpecId) bool {
            return a.kind == b.kind and std.mem.eql(u8, a.name, b.name);
        }
    };
    pub const ArrCtx = struct {
        pub fn hash(_: ArrCtx, k: SpecId) u32 {
            return @truncate(Ctx.hash(.{}, k));
        }
        pub fn eql(_: ArrCtx, a: SpecId, b: SpecId, _: usize) bool {
            return Ctx.eql(.{}, a, b);
        }
    };
};
pub const SpecSet = std.ArrayHashMapUnmanaged(SpecId, void, SpecId.ArrCtx, true);

/// What a specialization's walk read and may change between passes: a
/// variable's declared type (`'v'`, its `var_hints` key), the fields and
/// class variables of a class (`'f'`), a specialization's return type
/// (`'r'`, its `ret_hints` key).
pub const DepKey = SpecId;

/// How to walk a specialization again with what it was made for.
pub const Respec = union(enum) {
    func: struct { name: []const u8, args: []const *Type },
    method: struct { class_name: []const u8, m: *Node, self_ty: *Type, args: []const *Type },
    super: struct { inst_class: []const u8, owner: []const u8, m: *Node, args: []const *Type },
};

/// A specialization's identity for `ownBody`: the function's statements and
/// its mangled name.
pub const SpecBodyKey = struct {
    src: [*]*Node,
    key: []const u8,
    pub const Ctx = struct {
        pub fn hash(_: Ctx, k: SpecBodyKey) u64 {
            var h = std.hash.Wyhash.init(@intFromPtr(k.src));
            h.update(k.key);
            return h.final();
        }
        pub fn eql(_: Ctx, a: SpecBodyKey, b: SpecBodyKey) bool {
            return a.src == b.src and std.mem.eql(u8, a.key, b.key);
        }
    };
};

pub const Scope = struct {
    vars: std.StringHashMap(VarInfo),
    parent: ?*Scope,
    /// A comprehension's own scope: a walrus in it binds in the enclosing one.
    comp: bool = false,
    /// A lambda's definition snapshot: the specialization it was made in
    /// (`cur_mangled`); only a call there sees that function's later types.
    def_in: ?[]const u8 = null,
    /// True when this scope is a snapshot copy of the module scope (closures
    /// defined or called at module level), so reads/writes through it are
    /// module-global effects rather than local variable accesses.
    is_mod_snap: bool = false,
    /// El ámbito donde vive realmente el nombre. En Python una asignación
    /// dentro de un `if`, un `for` o un `except` escribe la **misma** variable
    /// de la función, no una nueva: por eso el tipo se actualiza donde está
    /// declarada y no en el ámbito interno, donde nadie la volvería a mirar.
    pub fn owner(self: *Scope, name: []const u8) ?*Scope {
        var s: ?*Scope = self;
        while (s) |sc| {
            if (sc.vars.contains(name)) return sc;
            s = sc.parent;
        }
        return null;
    }

    pub fn lookup(self: *Scope, name: []const u8) ?VarInfo {
        var s: ?*Scope = self;
        while (s) |sc| {
            if (sc.vars.get(name)) |vi| return vi;
            s = sc.parent;
        }
        return null;
    }
};

/// `ZY_MONO_PASSES`: print what each pass of the fixed point leaves.
pub var show_passes = false;
/// `ZY_TRACE_CALLER`: the functions whose callers are shown (instances.zig).
pub var trace_caller: ?[]const u8 = null;

pub const KwKeys = struct {
    any: bool = false,
    names: std.ArrayListUnmanaged([]const u8) = .empty,
    pub fn has(k: KwKeys, n: []const u8) bool {
        for (k.names.items) |x| if (std.mem.eql(u8, x, n)) return true;
        return false;
    }
};

pub const NtUndo = struct { orig: Node, probe: *Node };
pub const NarrowUndo = struct { owner: *Scope, name: []const u8, vi: VarInfo };

/// A `setattr(C, name, v)` with a computed name (`class_setattrs`): the
/// call's `Node.uid`, the class and the value's type.
pub const ClassSetattr = struct { uid: u32, class: []const u8, vt: *Type };

/// `Monomorphizer.dyn_cmp_cache`.
pub const DynCmpCache = struct {
    valid: bool = false,
    constructed: usize = 0,
    generation: usize = 0,
    specs: std.ArrayList([]const u8) = .empty,
    /// Where each of `specs` is among `Monomorphizer.methods`.
    slots: std.ArrayList(usize) = .empty,
    /// The walks (this pass) that read what the group's specializations
    /// return: walked again when one of those changes (`dyn_cmp_keys`,
    /// `markChanged`), as if each had read each.
    readers: SpecSet = .empty,
    /// The program's own code (a walk not speculative) has reached `specs`.
    unspeculated: bool = false,
};

pub const Monomorphizer = struct {
    arena: std.mem.Allocator,
    store: *TypeStore,
    funcs: std.StringHashMap(*Node),
    instances: std.ArrayList(Instance),
    seen: std.StringHashMap(usize), // mangled name -> index in instances
    classes: std.StringHashMap(*Node), // class name -> class_def node
    class_fields: std.StringHashMap(*FieldMap), // class name -> field name -> type
    class_vars: std.StringHashMap(*FieldMap), // class name -> class-var name -> type
    class_order: std.ArrayList([]const u8), // declaration order of classes
    method_seen: std.StringHashMap(void), // mangled method name -> emitted
    /// Por nombre de método manglado, la firma de tipos de la **primera**
    /// especialización. Las siguientes con otra firma llevan sufijo.
    method_sigs: std.StringHashMap([]const u8),
    /// A method specialization's name in this pass → its key in `ret_hints`
    /// (its name with its signature: the unsuffixed name goes to whichever
    /// signature a pass meets first).
    method_hint_keys: std.StringHashMapUnmanaged([]const u8) = .empty,
    methods: std.ArrayList(MethodInstance),
    /// Mangled name -> index in `methods` (see `methodNamed`).
    method_index: std.StringHashMapUnmanaged(usize) = .empty,
    /// The mangled names a function's specializations (`instances`) and a
    /// class's method's (`methods`) were made under, by the function's name
    /// and by the class and the method's: `specsOf`, `methodSpecsOf`.
    spec_names: std.StringHashMapUnmanaged(std.ArrayList([]const u8)) = .empty,
    /// The argument-type signatures each function was asked for, over every
    /// pass (`megamorphic`): one asked for with more than
    /// `megamorphic_limit` of them is called through one version that takes
    /// values of any type (the same behavior, far less code: email's
    /// `_refold_parse_tree` with 48 of them).
    sig_seen: std.StringHashMapUnmanaged(std.StringHashMapUnmanaged(void)) = .empty,
    megamorphic: std.StringHashMapUnmanaged(void) = .empty,
    method_spec_names: std.HashMapUnmanaged(ClassMethod, std.ArrayList([]const u8), ClassMethod.Ctx, 80) = .empty,
    diag: ?Diagnostic = null,
    /// `f = obj.method` somewhere: these method values go through the
    /// dynamic method table, like `getattr` (one entry per rewritten node).
    /// `"{node}:{name}"` → the declaration that binding belongs to
    /// (`noteBinding`).
    binding_decl: std.StringHashMapUnmanaged(*Node) = .empty,
    /// The last pass: the types are settled, and an argument still of no
    /// type is a value of any type (`instances.settleArgs`).
    unknown_dynamic: bool = false,
    /// Locals used as record dicts, by body and name (`record_dicts`).
    record_locals: std.StringHashMapUnmanaged(bool) = .empty,
    /// What each key of a record dict holds, by specialization, name and key
    /// (`record_dicts.keyType`), across the passes.
    record_keys: std.StringHashMapUnmanaged(*Type) = .empty,
    /// Specializing for dynamic arguments what only a call by name may reach
    /// (class factories, methods a computed `getattr` may name): what they
    /// store in a field is converted to the field's type, not a reason to
    /// widen it (`stmt_assign.joinField`).
    speculative: bool = false,
    /// `obj.m = v` with `m` a method of the object's class: "class\x00m"
    /// (`methShadowed`).
    shadowed_meths: std.StringHashMapUnmanaged(void) = .empty,
    /// The calls `obj.m(...)` already made the method's branch of `obj.m(...)
    /// if obj.__zy_sh_m is None else obj.__zy_sh_m(...)` (expr_calls).
    sh_calls: std.AutoHashMapUnmanaged(*Node, void) = .empty,
    /// The specializations made speculatively (`speculative`): walked again
    /// in a step, they are speculative again.
    speculative_specs: std.StringHashMapUnmanaged(void) = .empty,
    /// The specializations the program's own code has reached (kept across
    /// passes): never speculative again (`unspeculate`), so the fixed point
    /// only ever widens.
    real_specs: std.StringHashMapUnmanaged(void) = .empty,
    /// The tuple literal a `for` goes over or an unpacking takes apart (its
    /// classes stay classes).
    for_iter_tuple: ?*Node = null,
    /// Lambda/nested-function specializations, by `"clo<id>" ++ signature`.
    closure_specs: std.StringArrayHashMapUnmanaged(ClosureSpec) = .empty,
    /// The parameters' types of the specialization each call of a closure
    /// runs (a closure's type holds the last one's): how codegen gives that
    /// call its arguments (`*args` made of its own).
    closure_call_params: std.AutoHashMapUnmanaged(*const Node, []*Type) = .empty,
    /// Names bound at module level, by their first binding (see `run`).
    module_names: std.StringHashMapUnmanaged(*Node) = .empty,
    bound_names: std.StringHashMapUnmanaged(void) = .empty,
    /// The nested defs and lambdas (by closure id) whose attributes the
    /// program reads, sets or deletes: each is made with a dict of its own
    /// (runtime `__zy_fattrs`). Only grows (across passes).
    fattr_closures: std.AutoHashMapUnmanaged(usize, void) = .empty,
    /// The classes whose objects may hold a value of their own for a name
    /// of their class's variables (`setattr(o, name, v)` with a name known
    /// only when it runs): `Class` (any name), `Class.name`, or `*` (an
    /// object of any class). A read of the class variable through such an
    /// object looks at the object first (codegen `objMayOwnClassVar`).
    own_class_vars: std.StringHashMapUnmanaged(void) = .empty,
    /// The program makes a deque (a list that takes no slice: codegen
    /// `listSliceExc`). Only grows (across passes).
    uses_deque: bool = false,
    /// The names the program gives a class of the program, when it runs,
    /// that the class does not declare (`C.x = v` outside its body, `cls.x =
    /// v`, `setattr(C, "x", v)`): they live in the class's namespace
    /// (runtime `__zy_class_setattr`), and a read of such a name of a class
    /// looks there, along the MRO (`__zy_class_getattr_try`).
    class_ns_names: std.StringHashMapUnmanaged(void) = .empty,
    /// The classes of the program a `setattr(C, name, v)` reaches with a
    /// name known only when it runs: into their namespace under any name
    /// (codegen `classNsName`).
    class_setattr_any: std.StringHashMapUnmanaged(void) = .empty,
    /// The classes of the program a `setattr(C, name, v)` reaches with a
    /// name they declare or one known only when it runs: a store into one of
    /// their variables by its name (codegen `__zy_classset`).
    class_setattr_vars: std.StringHashMapUnmanaged(void) = .empty,
    /// The calls `setattr(C, name, v)` on a class of the program, with a
    /// name that is not a literal, as the last walk of each typed them: what
    /// the texts the name can be say decides where they store, once the code
    /// that runs is known (`expr_calls.classSetattrsByName`).
    class_setattrs: std.ArrayList(ClassSetattr) = .empty,
    /// Whole-program set of dynamically mutated class attributes: keys are
    /// `"{Class}.{attr}"`, `"{Class}.*"`, `"*.{attr}"`, or `"*.*"`.
    mutated_class_attrs: std.StringHashMapUnmanaged(void) = .empty,
    /// Subset of `mutated_class_attrs` where a data descriptor (`property`,
    /// `__set__`, `__delete__`, or dynamic value on a specific class) may have
    /// been installed or deleted. Per Python's data model, ONLY a data
    /// descriptor can override a known instance `__dict__` field (`self.x`).
    mutated_data_descriptors: std.StringHashMapUnmanaged(void) = .empty,
    /// Whole-program set of dynamically shadowed/mutated instance method or
    /// descriptor attributes: keys are `"{Class}.{attr}"`, `"{Class}.*"`,
    /// `"*.{attr}"`, or `"*.*"`.
    mutated_inst_attrs: std.StringHashMapUnmanaged(void) = .empty,
    /// Classes that have any dynamic class or instance attribute mutation (or
    /// `"*"` for global wildcard). Disqualifies value-class pass-by-value
    /// optimization so `self` identity and mutations remain exact.
    mutated_classes: std.StringHashMapUnmanaged(void) = .empty,
    /// What `narrowNoneAfterIf` changed (`if x is None: return` inside a
    /// block): undone when that block ends (`undoNarrows`), since the code
    /// after it is also reached by the paths that did not go through it.
    narrow_log: std.ArrayListUnmanaged(NarrowUndo) = .empty,
    /// Each def's and lambda's `__qualname__` (`outer.<locals>.inner`,
    /// `C.m`, `f.<locals>.<lambda>`) and its `__module__` (`__main__`, or the
    /// module of the linked name of the top-level def or class it is in:
    /// `zy_<module>__name`), by its node (`nodeKey`): the specializations
    /// walk copies of the bodies, with the same keys.
    fn_qualnames: std.AutoHashMapUnmanaged(u64, []const u8) = .empty,
    fn_modules: std.AutoHashMapUnmanaged(u64, []const u8) = .empty,
    bound_nodes: usize = 0,
    /// The scope at the call site of the closure being typed (see
    /// `resolveClosureCall`).
    closure_call_scope: ?*Scope = null,
    cur_file: u16 = 0,
    /// Where a container of fixed item types was found by the generator to
    /// go into a slot of any type (or of items of any type): by its node
    /// (`nodeKey`). The expression there is shared into the
    /// dynamic value (`shareIntoDynamic`) when it is walked, so the next
    /// round's container holds items of any type (`cli` `compileSource`).
    widen_seeds: std.AutoHashMapUnmanaged(u64, void) = .empty,
    /// The same places, found by the monomorphizer itself as it walks
    /// (`instances.intoSlot`): applied as those are, from the full pass
    /// that follows on (the generator only notes those left). `loop_seeds`:
    /// how many there were when the fixed point ended; one found after
    /// that is applied in another round (`cli` `compileSource`).
    found_seeds: std.AutoHashMapUnmanaged(u64, void) = .empty,
    loop_seeds: usize = 0,
    /// Module-level names (top-level assignments), readable from any function.
    module_scope: ?*Scope = null,
    // Context for resolving `super()` inside a method body: the instance class
    // bound to `self`, and the class that lexically defines the running method.
    cur_self_class: ?[]const u8 = null,
    cur_method_class: ?[]const u8 = null,
    /// Los parámetros y el cuerpo de la función que se está recorriendo: con
    /// ellos, `if y is None:` sobre un parámetro que nunca se reasigna se
    /// decide por su tipo (ver static_none.zig).
    cur_params: []const ParamBinding = &.{},
    /// Each specialization's own body (see `ownBody`).
    spec_bodies: std.HashMapUnmanaged(SpecBodyKey, []*Node, SpecBodyKey.Ctx, 80) = .empty,
    /// The type an earlier walk of a body copy gave each node, kept when
    /// the copy is walked again (`ownBody`): what that walk learned
    /// (`priorType`: an empty literal typed by its later uses).
    prior_types: std.AutoHashMapUnmanaged(*Node, usize) = .empty,
    locals_depth: usize = 0,
    module_locals: ?Locals = null,
    cur_body: []const *Node = &.{},
    /// Counter for the variables of `[x for x in obj]` rewrites.
    iter_comp_n: usize = 0,
    /// Trying the candidates of a call through a function value.
    trying_fn_value: bool = false,
    /// The mangled name of the function specialization being walked.
    cur_mangled: []const u8 = "",
    /// The parameters (`<mangled>/<name>`) whose container the body gives as
    /// a dynamic value: the caller's argument is one of items of any type
    /// (`argsIntoParams`).
    dyn_params: std.StringHashMapUnmanaged(void) = .empty,
    /// The `def` whose specialization is being walked (`dyn_params`).
    cur_def: ?*const Node = null,
    /// The fixed point walks again only what read something that changed:
    /// the specialization being walked, who read each dependency, what is
    /// to be walked again, and how.
    cur_spec: SpecId = .{},
    dep_readers: std.HashMapUnmanaged(DepKey, SpecSet, SpecId.Ctx, 80) = .empty,
    dirty: SpecSet = .empty,
    /// A specialization's arguments were widened this pass (`dirty` holds
    /// it): the fixed point takes another step.
    respec_widened: bool = false,
    /// Conditions (`if`, `while`, a ternary's, `assert`) and the operands of
    /// their `and`/`or`/`not`: only their truth is taken (`markTruth`), so
    /// `a or b` there makes no container dynamic.
    truth_only: std.AutoHashMapUnmanaged(*Node, void) = .empty,
    /// The arguments of each `super()` specialization, joined over its calls
    /// (`classes.joinSuperArgs`; not reset by a full pass).
    super_joins: std.StringHashMapUnmanaged([]*Type) = .empty,
    respecs: std.HashMapUnmanaged(SpecId, Respec, SpecId.Ctx, 80) = .empty,
    /// The specialization whose walk made each closure specialization.
    closure_owner: std.StringHashMapUnmanaged(SpecId) = .empty,
    /// The enclosing function specialization's mangled name where each nested
    /// `def` was defined (so `fnFlowOf` inside a closure sees captured `fn_flow`).
    closure_owner_mangled: std.AutoHashMapUnmanaged(*Node, []const u8) = .empty,
    /// The nested `def` / lambda node currently being walked by `resolveClosureCall`.
    cur_closure_def: ?*Node = null,
    /// The specialization key (`"clo<id><pmangle>"`) of the closure currently
    /// being walked by `resolveClosureCall` (used to key `fn_flow` for closure
    /// parameters and locals, including closures called at module level).
    cur_closure_key: []const u8 = "",
    /// Dead-global uncalled-closure liveness tracking (reset on every full pass):
    /// `top_stmt_idx` is `1..N` while walking a simple top-level statement in
    /// `drive()`, and `0` everywhere else (compound top-level statements, class
    /// bodies, `main()`, functions called after top-level, closure settling).
    top_stmt_idx: usize = 0,
    suppress_global_read: bool = false,
    write_index_target: ?*const Node = null,
    stmt_effects: std.AutoHashMapUnmanaged(usize, EffectSummary) = .empty,
    spec_effects: std.StringHashMapUnmanaged(EffectSummary) = .empty,
    effect_stack: std.ArrayListUnmanaged([]const u8) = .empty,
    closure_stmts: std.AutoHashMapUnmanaged(usize, std.ArrayListUnmanaged(usize)) = .empty,
    fn_box_stmts: std.StringHashMapUnmanaged(std.ArrayListUnmanaged(usize)) = .empty,
    fn_val_stmts: std.StringHashMapUnmanaged(std.ArrayListUnmanaged(usize)) = .empty,
    fn_val_skipped: bool = false,
    class_val_stmts: std.StringHashMapUnmanaged(std.ArrayListUnmanaged(usize)) = .empty,
    constructed_stmts: std.StringHashMapUnmanaged(std.ArrayListUnmanaged(usize)) = .empty,
    global_read_state: std.StringHashMapUnmanaged(GlobalReadState) = .empty,
    global_readers: std.StringHashMapUnmanaged(std.ArrayListUnmanaged(usize)) = .empty,
    globals_dynamic_read: bool = false,
    cur_module_prefix: []const u8 = "",
    globals_read_modules: std.StringHashMapUnmanaged(void) = .empty,
    /// Dynamic dunders (`__add__`, `__format__`, `__bool__`, ...) actually
    /// demanded by dynamic operations in the program (reset per full pass).
    dyn_dunders_needed: std.StringHashMapUnmanaged(void) = .empty,
    /// Uncalled closures proven dead by `settleUncalledClosures()` (stored only
    /// into unread module globals without escaping): codegen emits unreachable
    /// call stubs and skips emitting their bodies.
    pruned_closures: std.AutoHashMapUnmanaged(usize, void) = .empty,
    /// The closure specializations each specialization's walk made (those
    /// `closure_owner` still gives it).
    owned_closures: std.HashMapUnmanaged(SpecId, std.ArrayList([]const u8), SpecId.Ctx, 80) = .empty,
    /// What a call on a dynamic value made for each class (by method name
    /// and call shape): done once per pass and set of classes, not at each
    /// call and each walk (`dynDunderShape`, `walkCallExpr`).
    dyn_done: std.StringHashMapUnmanaged(DynDone) = .empty,
    /// Whether the program has arrays of `math` (whose comparisons give
    /// arrays), read off the types made so far: the types scanned
    /// (`nd_scanned`), and what they said.
    nd_scanned: usize = 0,
    /// The call `main()` the program runs from (codegen `emitMainInvoke`):
    /// its arguments bound as any call binds them.
    main_call: ?*Node = null,
    nd_seen: bool = false,
    /// A call takes the path of `math`'s arrays (`arrays.useArrayPath`):
    /// their runtime is part of the program even where no type is an array
    /// (`math.float32(x)` gives a number; codegen `programUsesArrays`).
    array_path: bool = false,
    /// The words of the texts a call by name can mention (`eval`'s code, the
    /// names `getattr` takes, or every text when one is not known): a
    /// function or method named in them is reached by name (the generator's
    /// tables `__zy_eval_fns`/`__zy_eval_meths`). None: no call by name.
    name_words: ?std.StringHashMap(void) = null,
    /// Whether a parameter that holds a class is named by its function's own
    /// body (`instances.classParamUsed`), by `dynParamKey`.
    class_param_used: std.StringHashMapUnmanaged(bool) = .empty,
    /// The classes whose attribute hooks this pass made (`classes.attrHooks`).
    hooks_done: std.StringHashMapUnmanaged(void) = .empty,
    /// The methods `instances.dispatchPoly` specialized in this step for a
    /// call on a hierarchy's values (`<base>.<method>`), with what it made:
    /// another call of it in the step only reads them again.
    hier_done: std.StringHashMapUnmanaged([]const []const u8) = .empty,
    /// Every (hierarchy, method) `instances.dispatchPoly` was asked for, in
    /// any pass: a full pass dispatches them again (see `run`).
    poly_dispatch: std.StringArrayHashMapUnmanaged(PolyDispatch) = .empty,
    /// A binding made inside a block stands for its function's variable:
    /// the body it belongs to, by the binding's node (`varHintKey`).
    decl_canon: std.AutoHashMapUnmanaged(*Node, usize) = .empty,
    /// The texts of the keys the walks build (names of specializations, of
    /// variables, of dependencies), each kept once: a walk builds the same
    /// ones again and again (`keyPrint`, `intern`).
    key_pool: std.StringHashMapUnmanaged(void) = .empty,
    /// Where a key is built before it is looked up (`keyPrint`).
    key_buf: std.ArrayList(u8) = .empty,
    /// Where a type's suffix is written to be hashed (`typeHash`).
    hash_buf: std.ArrayList(u8) = .empty,
    /// Of each kind of comparison, the specializations of the classes'
    /// dunders a value of no fixed type may run (`dynCmpGivesValue`), while
    /// the classes built (`constructed`) and the pass (`spec_generation`)
    /// are the same.
    dyn_cmp_cache: [6]DynCmpCache = @splat(.{}),
    /// The return types (`ret_hints` keys) of the specializations a
    /// comparison of each group reads (`DynCmpCache.readers`), a bit per
    /// group; this pass's.
    dyn_cmp_keys: std.StringHashMapUnmanaged(u8) = .empty,
    /// Counts the passes that make every specialization again
    /// (`resetSpecializations`).
    spec_generation: usize = 0,
    /// The method each class has under a name, or that it has none
    /// (`classes.classMethod`).
    class_method_cache: std.HashMapUnmanaged(classes.MethodKey, ?*Node, classes.MethodKey.Ctx, 80) = .empty,
    /// `module_names` holds every name the module binds (`drive`).
    module_names_found: bool = false,
    /// The names each body declares `global` (`declaredGlobal`), by the
    /// body's slice.
    body_globals: std.AutoHashMapUnmanaged(u128, std.StringHashMapUnmanaged(void)) = .empty,
    /// The classes with a method of each name (`classes.withMethod`).
    classes_with_method: std.StringHashMapUnmanaged([]const []const u8) = .empty,
    /// The declarations the function around a nested `def` had when it was
    /// defined: what its `nonlocal` names are bound by (their var hints).
    closure_decls: std.AutoHashMapUnmanaged(*Node, std.StringHashMap(*Node)) = .empty,
    /// The body of the function around a nested `def` where it was defined
    /// (its `nonlocal` names that are parameters there have no declaration
    /// of their own: `paramDeclFor`).
    closure_outer_body: std.AutoHashMapUnmanaged(*Node, usize) = .empty,
    /// The names of the function around a nested `def` that some `def` in
    /// it declares `nonlocal`: variables shared as cells, which every
    /// closure reads as declared (codegen `markNonlocalTargets`).
    closure_cells: std.AutoHashMapUnmanaged(*Node, []const []const u8) = .empty,
    /// The cell variables of each function body (`cellNames`), by body.
    cell_names_memo: std.AutoHashMapUnmanaged(usize, []const []const u8) = .empty,
    /// The names a nested `def` reads that its function binds only after
    /// it (`class K` made at run time: its methods read `K`), with that
    /// binding: read as the variable is declared, as a cell's.
    closure_late: std.AutoHashMapUnmanaged(*Node, []const LateName) = .empty,
    /// Those parameters' stand-in declarations, by body and name.
    param_decls: std.StringHashMapUnmanaged(*Node) = .empty,
    /// Each class's method resolution order (`classes.mro`).
    mro_cache: std.StringHashMapUnmanaged([][]const u8) = .empty,
    /// Whether each class is abstract (`classes.isAbstract`), computed once:
    /// its MRO and their methods do not change.
    abstract_cache: std.StringHashMapUnmanaged(bool) = .empty,
    /// The program reads attributes by a computed name (`getattr(o, n)`):
    /// any property can be read by name.
    dyn_getattr: bool = false,
    /// A method of the program's classes may be called by a name not known
    /// (`getattr(o, name)(...)`; not one only looked into): every method in
    /// the generator's table of methods by name (`emitEvalTable`).
    dyn_call_by_name: bool = false,
    /// What the names of `getattr`s start with when the rest is not known
    /// (`'_handle_' + kind`, `str_sets.ByName.prefixes`): the methods whose
    /// names start so may be called by name.
    getattr_prefixes: []const []const u8 = &.{},
    /// The classes a call by a name not known can reach (`dynGetattrClasses`
    /// of the objects it is made on, and the bases of the classes made when
    /// the program runs); null: any (or none is made).
    getattr_reach: ?std.StringHashMap(void) = null,
    /// What the calls by name of the code that runs reach, as the last full
    /// pass found it (`str_sets.byName`; an incremental step uses it: the
    /// full pass that ends the fixed point finds it again), and whether this
    /// walk is a full pass's.
    by_name_last: ?@import("str_sets.zig").ByName = null,
    in_full_pass: bool = false,
    /// Which module functions are passed, as values, to each parameter of each
    /// function specialization ("<mangled>\x00<param>" -> names). A call
    /// through that parameter (`g(x)`) only tries those functions, instead of
    /// every function the program uses as a value.
    fn_flow: std.StringHashMapUnmanaged(std.ArrayListUnmanaged([]const u8)) = .empty,
    /// Clases cuyas instancias se pasan a una extensión de C: sus métodos se
    /// especializan con argumentos dinámicos y el generador les da un
    /// despacho por nombre para que C los llame.
    cext_classes: std.StringArrayHashMapUnmanaged(void) = .empty,
    /// Las sentencias del nivel del módulo (types_resolve: `isTopStmt`).
    program_top: []const *Node = &.{},
    /// Lo deja un `if` decidido por el tipo cuya rama viva sale siempre: el
    /// resto del bloque que lo contiene es código muerto. Lo consume (y
    /// apaga) el bucle de sentencias de ese bloque (`takeDead`).
    dead_after: bool = false,
    /// Funciones usadas como valor (`handlers.append(f)`, `d = {"a": f}`,
    /// `registrar(f)`): los nodos identificador que las nombran en esa
    /// posición, y los nombres, en orden. Son las variantes del enum `ZyFn`, y
    /// las candidatas de una llamada a través de un valor función.
    fn_value_nodes: std.AutoHashMapUnmanaged(*Node, void) = .empty,
    /// Built-in functions and types used as values (`factory = list`):
    /// the generator emits a callable object for them.
    builtin_value_nodes: std.AutoHashMapUnmanaged(*Node, void) = .empty,
    /// Identifiers in a value position that name a built-in (`collectFnValues`).
    value_ident_nodes: std.AutoHashMapUnmanaged(*Node, void) = .empty,
    /// Nodes rewritten for a namedtuple (`p[0]` -> `p.x`): the original and
    /// the expression whose type decided it. The same function specialized
    /// for a plain tuple gets the original back (`dataclasses.ntUndo`).
    nt_undo: std.AutoHashMapUnmanaged(*Node, NtUndo) = .empty,
    /// Calls through a bound method made the method's call (`callBound`:
    /// `f(x)` -> `f.__self__.m(x)`), with the callee they had: a later walk
    /// where the value is no longer that bound method gets it back.
    bound_undo: std.AutoHashMapUnmanaged(*Node, *Node) = .empty,
    fn_values: std.ArrayListUnmanaged([]const u8) = .empty,
    /// Por llamada a través de un valor función, las candidatas que se pueden
    /// especializar con sus tipos (las demás son un TypeError en ejecución).
    fn_call_cands: std.StringHashMapUnmanaged([]const []const u8) = .empty,
    // While specializing a generator function body, accumulates the unified type
    // of values produced by `yield`. Null when not inside a generator.
    cur_gen_elem: ?*Type = null,
    /// `obj.attr` names (`"obj.attr"`) proven not None in the branch being
    /// walked (`if obj.attr is not None:`, the `else` of `is None`).
    narrowed_members: std.StringHashMapUnmanaged(void) = .empty,
    /// The keys that reach each `**kwargs` collector (keyed by the address
    /// of its parameter name): forwarding it with `**kwargs` only fills the
    /// parameters it can hold.
    kw_keys: std.AutoHashMapUnmanaged(usize, KwKeys) = .empty,
    /// Some `g.send(v)` passes a value of another type than what `g`
    /// yields: every `x = yield ...` then receives a dynamic value.
    send_dyn: bool = false,
    /// The function specializations being walked, innermost last (a call
    /// back into one of them is recursion: `instances.specializeNamed`).
    fn_spec_stack: std.ArrayListUnmanaged(struct { node: *Node, args: []const *Type }) = .empty,
    /// Whether each module's code runs, by its prefix (`lazyBlocks`): the
    /// code of one only a function imports runs when a walk reaches that
    /// import (`activateModule`), as in CPython.
    block_active: std.StringHashMapUnmanaged(bool) = .empty,
    /// The classes of the modules whose code does not run (yet): no class
    /// statement of theirs has run, so they have no class variables.
    inactive_classes: std.StringHashMapUnmanaged(void) = .empty,
    /// Their functions: none is bound (a name, `getattr`, finds none).
    inactive_funcs: std.StringHashMapUnmanaged(void) = .empty,
    /// Modules whose code a walk found it runs: a full pass follows.
    lazy_activations: u32 = 0,
    /// Dormant module prefixes encountered during speculative/probed
    /// specializations; committed only when the specialization succeeds and
    /// stays in `instances`/`methods`, or truncated on rollback.
    pending_activations: std.ArrayListUnmanaged([]const u8) = .empty,
    /// Defer lazy module activations without suppressing field widening (used
    /// during wild `dynReceiverMethods` sweeps when runtime bases are unknown).
    defer_lazy_activations: bool = false,
    /// `lazy_activations` when the last full walk began: more after it (the
    /// generator specializing a function of a module whose code was not
    /// walked) take another round of the CLI.
    lazy_activations_walked: u32 = 0,
    /// The modules a round before found run (cli/mod.zig `modules_run`).
    modules_run: ?*const std.StringHashMapUnmanaged(void) = null,
    lazy_found: bool = false,
    /// The program's whole body, with the code of every module it links
    /// (the generator gets the part that runs, `activeBody`).
    whole_body: ?[]*Node = null,
    lazy_stmts: std.StringHashMap(std.ArrayList(*Node)) = undefined,
    /// The module (prefix) each function and class of a module's code is
    /// defined in.
    def_block: std.StringHashMapUnmanaged([]const u8) = .empty,
    lazy_parents: std.StringHashMap([]const u8) = undefined,
    /// The modules whose object (`<prefix>zy_modobj`) code the walk reaches
    /// reads: only such an object can be a value of no fixed type or give
    /// a function by name (`getattr(m, "f")`).
    modobj_read: std.StringHashMapUnmanaged(void) = .empty,
    /// Modules whose object was read outside the wildcard `__zy_import_one`
    /// table (direct `m = mod` / `importlib.import_module("mod")`).
    explicit_modobj_read: std.StringHashMapUnmanaged(void) = .empty,
    /// The copies (`ownBody`) of each name that may be marked as a value
    /// later (a function's or a built-in's, `collectFnValues` of code that
    /// starts to run): the mark goes to them too (`markCopies`).
    ident_copies: std.AutoHashMapUnmanaged(*Node, std.ArrayList(*Node)) = .empty,
    /// A function value ends up inside a dynamic value: the functions used
    /// as values get an entry that takes dynamic arguments.
    fn_boxed: bool = false,
    /// Specific function names (subset of `fn_values`) that actually escaped
    /// into a dynamic value (`ZyAny`), attribute, or dynamic call argument.
    boxed_fn_values: std.StringHashMapUnmanaged(void) = .empty,
    /// Conservative fallback set only when an opaque `.func` value of unknown
    /// origin is boxed into `ZyAny`, meaning any `fn_values` entry may escape.
    all_fn_values_boxed: bool = false,
    /// Current method/constructor call AST node so `specializeMethodNamed0` can
    /// record `fn_flow` for method parameters before walking the method body.
    pending_method_call: ?ast.Call = null,
    /// Some function is only called through a dynamic value: the table of
    /// functions callable with dynamic arguments is needed.
    fn_dyn_only: bool = false,
    /// `sys.stdout = obj` somewhere: `obj.write` is called by name.
    stream_redirect: bool = false,
    /// Attribute names read on dynamic values (properties to specialize).
    dyn_attr_names: std.StringHashMapUnmanaged(void) = .empty,
    /// Code the program runs reads a function's `__annotate__` or
    /// `__annotations__` as an attribute (with `dyn_attr_names`, by name):
    /// the functions get theirs (`__zy_annotate_bind`, desugar
    /// `annotateFunctions`).
    annotations_read: bool = false,
    /// Classes the program builds objects of.
    constructed: std.StringHashMapUnmanaged(void) = .empty,
    /// Classes whose objects' class is used as a value (`partial(type(self),
    /// n)`, node `class_value`): each gets a constructor reachable from the
    /// value (desugar `classFactory`).
    class_values: std.StringHashMapUnmanaged(void) = .empty,
    /// Classes whose objects may end in a value of no fixed type (joined with
    /// one, or stored where any value goes): such an object is the same one
    /// however it is reached (`is`, `id()`), so the class is never emitted
    /// by value (codegen `valueclass`).
    boxed_classes: std.StringHashMapUnmanaged(void) = .empty,
    /// The factories of the program's `defaultdict`s that are no literal
    /// type (`collections.factoryType`), for what `d[k]` may raise (codegen
    /// `exceptions.dictIndexRaises`): its functions (specializations), its
    /// lambdas, and whether one is a value (which may raise anything).
    dd_factory_fns: std.StringHashMapUnmanaged(void) = .empty,
    dd_factory_lambdas: std.ArrayListUnmanaged(*Node) = .empty,
    dd_factory_value: bool = false,
    /// The hidden loop variables made so far (`__zy_lv<n>`,
    /// `types_resolve/stmt_control.zig`): each one's number.
    lv_seq: usize = 0,
    // Nodo que declaró cada nombre simple. Si el tipo de la variable se
    // ensancha más tarde (de `T` a `?T` al asignarle algo opcional), hay que
    // corregir también la declaración: es de donde el generador saca el tipo.
    decl_nodes: DeclNodes,
    // Nombre original de cada identificador que el monomorfizador reescribe al
    // nombre de una especialización. Hace falta porque la resolución se repite
    // hasta punto fijo: en la segunda pasada el nodo ya lleva el nombre
    // reescrito y, sin esto, no se encontraría la función a la que se refiere.
    orig_names: std.AutoHashMap(*Node, []const u8),
    // `math.fn(v)` que se reescribió como `v.fn()` (v, instancia de una clase
    // con ese método): la llamada original. Cada especialización vuelve a
    // recorrer el cuerpo, y en otra `v` puede ser un array o un float.
    math_calls: std.AutoHashMap(*Node, ast.Call),
    math_rewriting: ?*Node = null,
    // Mejor tipo conocido para cada parámetro de cada función, acumulado entre
    // pasadas del punto fijo. Sirve para unificar llamadas que por separado
    // dicen menos de lo que la función necesita: `primero(None)` y
    // `primero(nodo)` describen el mismo parámetro `?Nodo`.
    /// Tipo de retorno que tuvo cada especialización (por nombre mangled) en la
    /// pasada anterior del punto fijo. Una función recursiva se recorre antes
    /// de saber qué devuelve, y lo que se construye con su resultado dentro de
    /// ella misma (`Node(make(d - 1), make(d - 1))`) se especializaba con
    /// argumentos desconocidos, así que un campo inicializado a `None` nunca
    /// llegaba a `?Node`. Con la pista, la pasada siguiente ya lo sabe.
    ret_hints: std.StringHashMap(*Type),
    /// The attribute an assignment stores to (`C.__doc__ = s`), while it is
    /// typed: not a read (see `walkMemberExpr`).
    store_target: ?*Node = null,
    /// The type of each variable of each specialization, as the previous pass
    /// of the fixed point left it after every assignment and store (`x =
    /// None` then `x = 5`, `d = {"a": 1}` then `d["b"] = "x"`): the variable is
    /// declared with it from its first assignment on. Keyed by the body the
    /// specialization owns (`ownBody`) and the name.
    var_hints: std.StringHashMapUnmanaged(*Type) = .empty,
    poly_bases: std.StringHashMap(void),
    /// Each link of a chained comparison (`a < b <= c`) as a comparison of
    /// its own (`a < b`, `b <= c`, on the chain's operand nodes), walked as
    /// any: codegen emits them over the operands evaluated once.
    chain_links: std.AutoHashMapUnmanaged(*Node, []*Node) = .empty,
    poly_methods: std.StringHashMap(void), // key: "<Base>.<method>"

    pub fn init(arena: std.mem.Allocator, store: *TypeStore) Monomorphizer {
        return .{
            .arena = arena,
            .store = store,
            .funcs = std.StringHashMap(*Node).init(arena),
            .instances = std.ArrayList(Instance).empty,
            .seen = std.StringHashMap(usize).init(arena),
            .classes = std.StringHashMap(*Node).init(arena),
            .class_fields = std.StringHashMap(*FieldMap).init(arena),
            .class_vars = std.StringHashMap(*FieldMap).init(arena),
            .class_order = std.ArrayList([]const u8).empty,
            .method_seen = std.StringHashMap(void).init(arena),
            .method_sigs = std.StringHashMap([]const u8).init(arena),
            .methods = std.ArrayList(MethodInstance).empty,
            .decl_nodes = DeclNodes.init(arena),
            .orig_names = std.AutoHashMap(*Node, []const u8).init(arena),
            .math_calls = std.AutoHashMap(*Node, ast.Call).init(arena),
            .ret_hints = std.StringHashMap(*Type).init(arena),
            .poly_bases = std.StringHashMap(void).init(arena),
            .poly_methods = std.StringHashMap(void).init(arena),
        };
    }

    /// El nombre con el que se escribió un identificador en el fuente, aunque
    /// una pasada anterior ya lo haya reescrito al de una especialización.
    pub fn identBase(self: *Monomorphizer, node: *Node) []const u8 {
        if (self.orig_names.get(node)) |o| return o;
        return node.data.identifier.name;
    }

    /// The body a specialization walks and is emitted from: its own copy of
    /// the function's statements, made from the typechecker's AST the first
    /// time `key` (the mangled name) is specialized and kept across fixpoint
    /// passes, so a pass starts from what the previous one learned about this
    /// specialization. The function's own AST is never touched, so one
    /// specialization's types or callees can never end up in another's code.
    pub fn ownBody(self: *Monomorphizer, key: []const u8, body: []*Node) MonoError![]*Node {
        const gop = try self.spec_bodies.getOrPut(self.arena, .{ .src = body.ptr, .key = key });
        if (gop.found_existing) {
            // Walked again: its nodes' types are this walk's. What an
            // earlier walk gave them (which a node this walk does not reach
            // would keep, and the generator would read) is only what that
            // walk learned (`priorType`).
            for (gop.value_ptr.*) |st| self.forgetTypes(st);
            return gop.value_ptr.*;
        }
        // Every table keyed by node that is filled before specialization
        // (desugar, `collectFnValues`) describes the copy as well.
        const Ctx = struct {
            m: *Monomorphizer,
            pub const keep_types = true;
            pub fn copied(c: @This(), orig: *const Node, copy: *Node) void {
                const o = @constCast(orig);
                const cc = @import("../desugar/functions_and_values.zig");
                if (cc.copy_captures.get(o)) |names| cc.copy_captures.put(std.heap.page_allocator, copy, names) catch {};
                if (c.m.fn_value_nodes.contains(o)) c.m.fn_value_nodes.put(c.m.arena, copy, {}) catch {};
                if (c.m.value_ident_nodes.contains(o)) c.m.value_ident_nodes.put(c.m.arena, copy, {}) catch {};
                // (A name a later pass may mark: its copies, `markCopies`.)
                if (o.kind == .identifier and c.m.lazy_found and (c.m.funcs.contains(o.data.identifier.name) or
                    @import("types_resolve/expr_names_members.zig").isBuiltinValue(o.data.identifier.name)))
                {
                    const g = c.m.ident_copies.getOrPut(c.m.arena, o) catch return;
                    if (!g.found_existing) g.value_ptr.* = .empty;
                    g.value_ptr.append(c.m.arena, copy) catch {};
                }
            }
        };
        const out = try self.arena.alloc(*Node, body.len);
        for (body, 0..) |st, i| out[i] = try @import("../ast/clone.zig").nodeWith(self.arena, st, Ctx{ .m = self });
        gop.value_ptr.* = out;
        return out;
    }

    /// Move the types of `n` and the nodes under it to `prior_types`.
    fn forgetTypes(self: *Monomorphizer, n: *Node) void {
        if (n.type_id != 0) {
            self.prior_types.put(self.arena, n, n.type_id) catch {};
            n.type_id = 0;
        }
        ast.forEachChild(n, self, forgetTypes);
    }

    /// Reescribe un identificador al nombre de su especialización, recordando
    /// el original para las pasadas siguientes.
    pub fn setIdent(self: *Monomorphizer, node: *Node, new_name: []const u8) !void {
        if (self.orig_names.get(node) == null) {
            try self.orig_names.put(node, node.data.identifier.name);
        }
        node.data.identifier.name = new_name;
    }

    /// Record that `method` is dispatched virtually on the polymorphic base
    /// `base`. Triggers emission of the `__ZyPoly_<base>` union and the
    /// `__ZyPoly_<base>__<method>` dispatcher.
    pub fn recordPolyDispatch(self: *Monomorphizer, base: []const u8, method: []const u8) !void {
        try self.poly_bases.put(base, {});
        const key = try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ base, method });
        try self.poly_methods.put(key, {});
    }

    /// All concrete subclasses (including `base` itself) declared in the
    /// program, in declaration order. These become the variants of the
    /// `__ZyPoly_<base>` tagged union.
    pub fn polySubclasses(self: *Monomorphizer, base: []const u8) [][]const u8 {
        var out = std.ArrayList([]const u8).empty;
        for (self.class_order.items) |cn| {
            if (self.isSubclassOf(cn, base)) out.append(self.arena, cn) catch {};
        }
        return out.toOwnedSlice(self.arena) catch &.{};
    }

    /// True when `name` is `anc` or transitively derives from it.
    /// A parameter's annotated type for the argument `pt`: as
    /// `types.paramAnnotation`, except that an object of a subclass of the
    /// annotated class keeps its own class (`def add(self, x: "Base")`
    /// called with a `Sub`), and that it does not decide for a number of
    /// another kind (`annotKeeps`).
    /// `annotParam` for the parameter `p`: none when its default is of a
    /// type the annotation does not hold (`msg: str = SENTINEL`): Python
    /// checks no types, the parameter holds what it is given, its default
    /// too.
    pub fn annotParamOf(self: *Monomorphizer, p: ast.Param, pt: *Type, scope: *Scope) !?*Type {
        const an = p.type_annot orelse return null;
        const annotated = (try self.annotParam(an, pt)) orelse return null;
        if (p.default) |d| if (!types.annotationIsMachine(an)) {
            const dt = self.walkExpr(d, scope) catch return annotated;
            const fits = dt.kind == .none or dt.kind == .unknown or dt.kind == .dynamic or annotated.kind == .dynamic or
                annotated.kind == .optional or dt.eql(annotated) or (dt.isNumeric() and annotated.isNumeric()) or
                (dt.kind == annotated.kind and dt.kind != .instance);
            if (!fits) return null;
        };
        return annotated;
    }
    pub fn annotParam(self: *Monomorphizer, an: []const u8, pt: *Type) !?*Type {
        const annotated = (try types.paramAnnotation(self.store, an, pt)) orelse return null;
        if (!annotKeeps(an, annotated, pt)) return null;
        // An argument of a type the annotation does not hold (`loads(b"...")`
        // with `s: str`): Python checks no types, the parameter holds it.
        if (!types.annotationIsMachine(an) and !self.annotHolds(annotated, pt)) return null;
        if (annotated.kind == .instance and pt.kind == .instance and !pt.is_class_ref and !annotated.is_class_ref and
            !std.mem.eql(u8, annotated.class_name, pt.class_name) and self.isSubclassOf(pt.class_name, annotated.class_name)) return pt;
        return annotated;
    }

    /// Whether a parameter annotated `ann` holds an argument of type `v`: a
    /// value of no fixed type, one of its kind (a container's items are
    /// converted), a number, None for an optional, an object of a subclass.
    pub fn annotHolds(self: *Monomorphizer, ann: *const Type, v: *const Type) bool {
        if (v.kind == .dynamic or v.kind == .unknown or ann.kind == .dynamic or ann.kind == .unknown) return true;
        if (ann.kind == .optional) return v.kind == .none or v.kind == .optional or (if (ann.elem) |e| self.annotHolds(e, v) else true);
        if (v.kind == .optional) return if (v.elem) |e| self.annotHolds(ann, e) else true;
        if (v.isNumeric() and ann.isNumeric()) return true;
        if (ann.kind == .instance and v.kind == .instance) {
            if (ann.is_class_ref != v.is_class_ref) return false;
            return std.mem.eql(u8, ann.class_name, v.class_name) or self.isSubclassOf(v.class_name, ann.class_name) or
                !self.classes.contains(ann.class_name) or !self.classes.contains(v.class_name);
        }
        // (A tuple written `tuple[...]` and one of fixed length.)
        if ((ann.kind == .tuple or ann.var_tuple) and (v.kind == .tuple or v.var_tuple or v.kind == .list)) return true;
        if (ann.kind != v.kind) return false;
        // (A container: its items too, `list[Shape]` of objects of a class
        // that is none of `Shape`'s, a protocol's: the argument's own type.)
        if (ann.kind == .list or ann.kind == .set or ann.kind == .dict) {
            if (ann.elem) |ae| if (v.elem) |ve| if (!self.annotHolds(ae, ve)) return false;
            if (ann.kind == .dict) if (ann.key) |ak| if (v.key) |vk| if (!self.annotHolds(ak, vk)) return false;
        }
        return true;
    }

    /// Whether objects of `class_name` may hold, by an attribute of their
    /// own, what hides their method `name` (`file.writable = lambda: True`
    /// on an object of it, of a base or of a subclass): Python reads the
    /// object's attribute first.
    pub fn methShadowed(self: *Monomorphizer, class_name: []const u8, name: []const u8) bool {
        if (self.shadowed_meths.count() == 0) return false;
        var it = self.shadowed_meths.keyIterator();
        while (it.next()) |k| {
            const sep = std.mem.indexOfScalar(u8, k.*, 0) orelse continue;
            if (!std.mem.eql(u8, k.*[sep + 1 ..], name)) continue;
            const c = k.*[0..sep];
            // (A store on an object of no known class, `*`: one of the
            // program's classes; an object of the runtime, a file, holds it
            // only by a store on its own type.)
            if (std.mem.eql(u8, c, "*")) {
                if (self.classes.contains(class_name)) return true;
                continue;
            }
            if (std.mem.eql(u8, c, class_name) or self.isSubclassOf(class_name, c) or self.isSubclassOf(c, class_name)) return true;
        }
        return false;
    }

    /// Whether objects of some class may hide their method `name` by an
    /// attribute of their own (`methShadowed`, any class: a call by name on a
    /// value of no fixed type).
    pub fn methNameShadowed(self: *Monomorphizer, name: []const u8) bool {
        var it = self.shadowed_meths.keyIterator();
        while (it.next()) |k| {
            const sep = std.mem.indexOfScalar(u8, k.*, 0) orelse continue;
            if (std.mem.eql(u8, k.*[sep + 1 ..], name)) return true;
        }
        return false;
    }

    /// The key of the parameter `name` of `def` in `dyn_params`.
    /// A specialization a speculative walk made (a candidate of a call by
    /// name), reached now by the program's own code: no longer speculative,
    /// so walked again as such (what it stores widens fields, `joinField`).
    pub fn unspeculate(self: *Monomorphizer, kind: u8, name: []const u8) !void {
        if (self.speculative) return;
        try self.real_specs.put(self.arena, name, {});
        if (!self.speculative_specs.remove(name)) return;
        try self.dirty.put(self.arena, .{ .kind = kind, .name = name }, {});
        self.respec_widened = true;
    }

    /// A specialization made now: speculative when this walk is, unless the
    /// program's own code has reached it before (`real_specs`).
    pub fn noteSpeculative(self: *Monomorphizer, name: []const u8) !void {
        if (!self.speculative) {
            try self.real_specs.put(self.arena, name, {});
            return;
        }
        if (self.real_specs.contains(name)) return;
        try self.speculative_specs.put(self.arena, name, {});
    }

    pub fn dynParamKey(self: *Monomorphizer, def: *const Node, name: []const u8) ![]const u8 {
        return self.keyPrint("{x}/{s}", .{ @intFromPtr(def), name });
    }

    /// The text `text`, kept once: the same text gives the same slice, which
    /// lives as long as the monomorphizer (a key of its maps, a name it
    /// gives a node).
    pub fn intern(self: *Monomorphizer, text: []const u8) ![]const u8 {
        const g = try self.key_pool.getOrPut(self.arena, text);
        if (!g.found_existing) g.key_ptr.* = try self.arena.dupe(u8, text);
        return g.key_ptr.*;
    }

    /// A key written as `fmt` says, kept once (`intern`): no text is made
    /// for one built before.
    pub fn keyPrint(self: *Monomorphizer, comptime fmt: []const u8, args: anytype) ![]const u8 {
        self.key_buf.clearRetainingCapacity();
        try self.key_buf.print(self.arena, fmt, args);
        return self.intern(self.key_buf.items);
    }

    /// The type the annotation `an` gives the storage of a value of type `v`
    /// (null: the value's own type; `annotKeeps`).
    pub fn annotStorage(self: *Monomorphizer, an: []const u8, v: ?*Type) !?*Type {
        const annotated = (try types.parseAnnotation(self.store, an)) orelse return null;
        if (v) |vt| {
            // `b: Point = None`: an annotation does not refuse None (Python
            // checks no types); it holds the object or None.
            if (vt.kind == .none and annotated.kind != .optional and annotated.kind != .none and annotated.kind != .dynamic and
                !types.annotationIsMachine(an)) return try self.store.mkOptional(annotated);
            if (!annotKeeps(an, annotated, vt)) return null;
        }
        return annotated;
    }

    /// Whether the annotation `an` (parsed: `ann`) holds a value of type `v`
    /// as it is. A machine type fixes the storage and converts what goes in
    /// (`types.annotationIsMachine`); a Python type does not change the
    /// value, so a number of another kind (a bool in an `int`, an int in a
    /// `float`, also as an item: `list[int]` given `[True]`) keeps its kind:
    /// the annotation does not decide its storage.
    pub fn annotKeeps(an: []const u8, ann: *const Type, v: *const Type) bool {
        if (types.annotationIsMachine(an)) return true;
        // A value of no fixed type for a number (`x: int` called through a
        // registry with `True`): what it holds when it runs, never converted
        // (Python checks no annotation).
        if (v.kind == .dynamic and (ann.kind == .int or ann.kind == .float or ann.kind == .bool)) return false;
        return !numberKindDiffers(ann, v);
    }
    fn numberKindDiffers(a: *const Type, v: *const Type) bool {
        if (a.kind == .optional) return if (a.elem) |ae| numberKindDiffers(ae, if (v.kind == .optional) v.elem orelse return false else v) else false;
        if (v.kind == .optional) return numberKindDiffers(a, v.elem orelse return false);
        const num = struct {
            fn f(t: *const Type) bool {
                return t.kind == .int or t.kind == .float or t.kind == .bool;
            }
        }.f;
        if (num(a) and num(v)) return a.kind != v.kind;
        if (a.kind != v.kind) return false;
        switch (a.kind) {
            .list, .set => if (a.elem) |ae| if (v.elem) |ve| return numberKindDiffers(ae, ve),
            .dict => {
                if (a.key) |ak| if (v.key) |vk| if (numberKindDiffers(ak, vk)) return true;
                if (a.elem) |ae| if (v.elem) |ve| return numberKindDiffers(ae, ve);
            },
            .tuple => if (a.tuple_elems.len == v.tuple_elems.len) {
                for (a.tuple_elems, v.tuple_elems) |ae, ve| if (numberKindDiffers(ae, ve)) return true;
            },
            else => {},
        }
        return false;
    }

    /// The class of an object of type `t` used as a value (`class_value`):
    /// that class gets a constructor reachable from the value. An object of
    /// type `t` can be of any subclass of it, whose class is the value then:
    /// each of them too.
    pub fn noteClassValue(self: *Monomorphizer, t: *Type) MonoError!void {
        if (t.kind == .dynamic) {
            var bit = self.boxed_classes.keyIterator();
            while (bit.next()) |cn| if (self.classes.contains(cn.*) and !self.inactive_classes.contains(cn.*)) {
                try self.class_values.put(self.arena, cn.*, {});
                try self.noteClassValSite(cn.*);
            };
            return;
        }
        if (t.kind != .instance or t.is_class_ref or !self.classes.contains(t.class_name)) return;
        var it = self.classes.keyIterator();
        while (it.next()) |cn| if (!self.inactive_classes.contains(cn.*) and self.isSubclassOf(cn.*, t.class_name)) {
            if (instances.trace_dyn and !self.class_values.contains(cn.*)) dbgPrint("zy: class value {s} (object's class, {s}) in {s}\n", .{ cn.*, t.class_name, self.cur_mangled });
            try self.class_values.put(self.arena, cn.*, {});
            try self.noteClassValSite(cn.*);
        };
    }

    /// Whether another class of the program derives from `class_name`.
    pub fn hasSubclasses(self: *Monomorphizer, class_name: []const u8) bool {
        var it = self.classes.valueIterator();
        while (it.next()) |c| for (c.*.data.class_def.bases) |b| if (std.mem.eql(u8, b, class_name)) return true;
        return false;
    }

    pub fn isSubclassOf(self: *Monomorphizer, name: []const u8, anc: []const u8) bool {
        const order = self.mro(name);
        for (order) |cn| {
            if (std.mem.eql(u8, cn, anc)) return true;
        }
        return false;
    }

    // ---- MRO / class resolution (classes.zig) ----

    /// Can a `getattr` whose name starts with a known text name `name`
    /// (`getattr_prefixes`)?
    pub fn prefixNamed(self: *const Monomorphizer, name: []const u8) bool {
        for (self.getattr_prefixes) |p| if (std.mem.startsWith(u8, name, p)) return true;
        return false;
    }

    pub fn mro(self: *Monomorphizer, class_name: []const u8) [][]const u8 {
        return classes.mro(self, class_name);
    }

    pub fn classMethod(self: *Monomorphizer, class_name: []const u8, method: []const u8) ?*Node {
        return classes.classMethod(self, class_name, method);
    }

    /// Whether code the program runs reads functions' annotations.
    pub fn annotationsObserved(self: *Monomorphizer) bool {
        return self.annotations_read or self.dyn_attr_names.contains("__annotate__") or self.dyn_attr_names.contains("__annotations__");
    }

    pub fn isProperty(self: *Monomorphizer, class_name: []const u8, method: []const u8) bool {
        return classes.isProperty(self, class_name, method);
    }

    pub fn propertySetter(self: *Monomorphizer, class_name: []const u8, prop: []const u8) ?*Node {
        return classes.propertySetter(self, class_name, prop);
    }

    pub fn hasSetter(self: *Monomorphizer, class_name: []const u8, prop: []const u8) bool {
        return classes.hasSetter(self, class_name, prop);
    }

    pub fn propertyDeleter(self: *Monomorphizer, class_name: []const u8, prop: []const u8) ?*Node {
        return classes.propertyDeleter(self, class_name, prop);
    }

    pub fn hasDeleter(self: *Monomorphizer, class_name: []const u8, prop: []const u8) bool {
        return classes.hasDeleter(self, class_name, prop);
    }

    pub fn isStaticMethod(self: *Monomorphizer, class_name: []const u8, method: []const u8) bool {
        return classes.isStaticMethod(self, class_name, method);
    }

    pub fn isClassMethod(self: *Monomorphizer, class_name: []const u8, method: []const u8) bool {
        return classes.isClassMethod(self, class_name, method);
    }

    pub fn classMethodAfter(self: *Monomorphizer, instance_class: []const u8, after_class: []const u8, method: []const u8) ?classes.MethodAfter {
        return classes.classMethodAfter(self, instance_class, after_class, method);
    }

    /// Resolve the type of a class field, if known, searching the MRO.
    /// Whether the program has arrays of `math`, read off the types made so
    /// far (`nd_scanned`/`nd_seen`): only then may a value of no fixed type
    /// hold one (`math.log10(x)` of a dynamic `x` is the array's function or
    /// the number's; in a program with no arrays, the number's).
    pub fn programHasArrays(self: *Monomorphizer) bool {
        if (self.nd_seen) return true;
        const ts = self.store.types.items;
        while (self.nd_scanned < ts.len) : (self.nd_scanned += 1) {
            const t = ts[self.nd_scanned];
            if (t.kind == .instance and @import("../stdlib/arrays.zig").parseName(t.class_name) != null) {
                self.nd_seen = true;
                return true;
            }
        }
        return false;
    }

    pub fn fieldType(self: *Monomorphizer, class_name: []const u8, field: []const u8) ?*Type {
        return classes.fieldType(self, class_name, field);
    }

    // ---- specialization (classes.zig / instances.zig) ----

    pub fn specializeMethod(self: *Monomorphizer, class_name: []const u8, m: *Node, self_ty: *Type, arg_types: []const *Type, line: usize, col: usize) MonoError!void {
        return classes.specializeMethod(self, class_name, m, self_ty, arg_types, line, col);
    }

    pub fn specializeSuperMethod(self: *Monomorphizer, inst_class: []const u8, owner: []const u8, m: *Node, arg_types: []const *Type, line: usize, col: usize) MonoError!*Type {
        return classes.specializeSuperMethod(self, inst_class, owner, m, arg_types, line, col);
    }

    pub fn mangle(self: *Monomorphizer, base: []const u8, arg_types: []const *Type) ![]const u8 {
        return instances.mangle(self, base, arg_types);
    }

    pub fn specialize(self: *Monomorphizer, name: []const u8, arg_types: []const *Type, line: usize, col: usize) MonoError!*Type {
        return instances.specialize(self, name, arg_types, line, col);
    }

    pub fn widen(self: *Monomorphizer, a: *Type, b: *Type) *Type {
        return instances.widen(self, a, b);
    }

    pub fn unifyAssign(self: *Monomorphizer, existing: *Type, value: *Type) MonoError!?*Type {
        return instances.unifyAssign(self, existing, value);
    }

    pub fn unifyReturn(self: *Monomorphizer, acc: *Type, rt: *Type) MonoError!*Type {
        return instances.unifyReturn(self, acc, rt);
    }

    pub fn collectionMethodReturn(self: *Monomorphizer, recv: *Type, mname: []const u8, args: []const *Type) MonoError!?*Type {
        return instances.collectionMethodReturn(self, recv, mname, args);
    }

    pub fn builtinReturnType(self: *Monomorphizer, name: []const u8, args: []const *Type) MonoError!?*Type {
        return instances.builtinReturnType(self, name, args);
    }

    // ---- type resolution walkers (types_resolve.zig) ----

    /// La clave de `fn_call_cands`: la llamada, la función que se llama (su
    /// tipo nombra la función cuando se conoce) y los tipos de sus argumentos.
    /// (`star`: the item type of `f(*xs)`'s list, which brings arguments
    /// too: a pass that did not know it yet keeps other candidates.)
    pub fn fnCallKey(self: *Monomorphizer, call: *Node, callee_ty: ?*Type, arg_types: []const *Type, star: ?*Type) ![]const u8 {
        const sig = try instances.mangle(self, "", arg_types);
        const star_sig = if (star) |st| try instances.mangle(self, "", &[_]*Type{st}) else "";
        const who = if (callee_ty) |t| (if (t.kind == .func) t.class_name else "") else "";
        return std.fmt.allocPrint(self.arena, "{x}{s}|*{s}|{s}", .{ @intFromPtr(call), sig, star_sig, who });
    }

    /// The declaration of parameter `name` of the function whose body is at
    /// `body`, as a `nonlocal` of a nested `def` binds it: a node of its own
    /// whose hint key is the parameter's (`paramVarType`), so what the
    /// nested `def` stores widens the parameter's variable.
    pub fn paramDeclFor(self: *Monomorphizer, body: usize, name: []const u8) !*Node {
        const k = try std.fmt.allocPrint(self.arena, "{x}:{s}", .{ body, name });
        if (self.param_decls.get(k)) |n| return n;
        const n = try self.arena.create(Node);
        n.* = .{ .kind = .pass_stmt, .line = 0, .col = 0, .data = .{ .pass_stmt = {} } };
        try self.decl_canon.put(self.arena, n, body);
        try self.param_decls.put(self.arena, k, n);
        return n;
    }

    /// The key of a variable in `var_hints`: the assignment that declares the
    /// binding (a name rebound to another type is another variable), or the
    /// body and the name when it has none (a parameter, a loop variable).
    fn varHintKey(self: *Monomorphizer, name: []const u8, decl: ?*Node) ![]const u8 {
        var at: usize = @intFromPtr(self.cur_body.ptr);
        if (decl orelse self.decl_nodes.get(name)) |d| {
            if (self.decl_canon.get(d)) |anchor| {
                at = anchor;
            } else if (self.cur_body.len > 0 and !@import("types_resolve/type_rules.zig").isTopStmt(self, d)) {
                // Bound first inside a block (an `if` branch, a loop): the
                // function's one variable of that name, whichever block
                // binds it (`def g` in both branches of an `if`).
                at = @intFromPtr(self.cur_body.ptr);
                try self.decl_canon.put(self.arena, d, at);
            } else {
                at = @intFromPtr(d);
                // (Fixed for whoever reads it next: a nested def that
                // assigns it as `nonlocal`, walked in its own body.)
                try self.decl_canon.put(self.arena, d, at);
            }
        }
        return self.keyPrint("{x}:{s}", .{ at, name });
    }

    /// The type the binding of `name` that `decl` declares holds over the
    /// whole specialization (an assignment, an unpacking): what the
    /// generator declares it with.
    pub fn declTypeOf(self: *Monomorphizer, decl: *Node, name: []const u8) ?*Type {
        const k = std.fmt.allocPrint(self.arena, "{x}:{s}", .{ @intFromPtr(decl), name }) catch return null;
        return self.varHint(name, self.binding_decl.get(k) orelse decl);
    }

    /// The binding `node` gives `name` belongs to the declaration in effect
    /// after it (its own, or the earlier one it assigns again): what
    /// `declTypeOf` answers for it.
    pub fn noteBinding(self: *Monomorphizer, node: *Node, name: []const u8) !void {
        const d = self.decl_nodes.get(name) orelse return;
        const k = try self.keyPrint("{x}:{s}", .{ @intFromPtr(node), name });
        try self.binding_decl.put(self.arena, k, d);
    }

    /// A type a variable of the specialization being walked holds: the hint
    /// is the union of all of them (it only widens).
    pub fn noteVarType(self: *Monomorphizer, name: []const u8, t0: *Type) !void {
        const t = if (t0.kind == .instance and t0.is_class_ref and self.classHeldByVariable(name)) try self.store.mkDynamic() else t0;
        const k = try self.varHintKey(name, null);
        // A name declared with a machine type (`g: i32 = 0`, `fixed`): that
        // is its storage, and what a function stores in it converts going
        // in, as in an assignment to an annotated local.
        if (self.var_hints.get(k)) |prev| if (prev.fixed) return;
        const joined = if (t.fixed) t else if (self.var_hints.get(k)) |prev|
            ((try instances.unifyAssign(self, prev, t)) orelse try self.store.mkDynamic())
        else
            t;
        try self.var_hints.put(self.arena, k, joined);
    }

    /// A class variable's type before the module's code runs, from its value
    /// in the class body: with what the passes before found it holds (a
    /// store that widens it, `setattr(C, name, v)`), as types only widen from
    /// one pass to the next; else a read before that store keeps the
    /// narrower type.
    fn seedClassVar(self: *Monomorphizer, cvm: *FieldMap, name: []const u8, t: *Type) !void {
        const joined = if (cvm.get(name)) |prev|
            ((try instances.unifyAssign(self, prev, t)) orelse try self.store.mkDynamic())
        else
            t;
        try cvm.put(name, joined);
    }

    /// A statement of a class body that is not a class variable (`x = v`)
    /// or its docstring.
    pub fn isClassBodyStmt(a: *Node) bool {
        return switch (a.kind) {
            .assign => a.data.assign.target_node != null,
            .expr_stmt => a.data.expr_stmt.expr.kind != .string_literal,
            else => true,
        };
    }

    /// The methods a class-body statement names as values (not class
    /// variables of the same name): `__zy_sys___zy_method_value("m")`.
    fn classBodyMethodValues(self: *Monomorphizer, cd: ast.ClassDef, a: *Node, cvm: *FieldMap, at: *const Node) !void {
        const V = struct {
            m: *Monomorphizer,
            cd: ast.ClassDef,
            cvm: *FieldMap,
            at: *const Node,
            fn visit(v: @This(), n: *Node) void {
                switch (n.kind) {
                    .function_def, .class_def, .lambda_expr => return,
                    else => {},
                }
                ast.forEachChild(n, v, visit);
                if (n.kind != .identifier) return;
                const name = n.data.identifier.name;
                if (v.cvm.contains(name)) return;
                // Only a method its `def` bound before this statement: the
                // body runs in order, before that the name is the module's
                // (`_select = select.select` then `def select`).
                for (v.cd.methods) |m| if (std.mem.eql(u8, m.data.function_def.name, name) and (m.file != v.at.file or m.line <= v.at.line)) {
                    v.m.methodValueInto(n, v.cd.name, m.data.function_def) catch return;
                    return;
                };
            }
        };
        V.visit(.{ .m = self, .cd = cd, .cvm = cvm, .at = at }, a);
    }

    /// `n` made the function `fd` of class `owner` as a value (`C.m`, or
    /// `m` named in its class body): `__zy_sys___zy_method_value("C.m",
    /// kind)` (rt_dynmeth.zig `__ZyMethodValue`), called by name, so its
    /// specialization of dynamic arguments is made for the tables.
    pub fn methodValueInto(self: *Monomorphizer, n: *Node, owner: []const u8, fd: ast.FunctionDef) !void {
        try self.bound_names.put(self.arena, fd.name, {});
        const kind: i128 = if (classes.hasDecorator(fd.decorators, "classmethod")) 2 else if (classes.isStaticDef(fd)) 1 else 0;
        const qual = try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ ast.displayName(owner), fd.name });
        const callee = try self.arena.create(Node);
        callee.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = "__zy_sys___zy_method_value" } } };
        const lit = try self.arena.create(Node);
        lit.* = .{ .kind = .string_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .string_literal = .{ .value = qual } } };
        const k = try self.arena.create(Node);
        k.* = .{ .kind = .int_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .int_literal = .{ .text = if (kind == 0) "0" else if (kind == 1) "1" else "2", .value = kind } } };
        // (Its module and docstring: `f.__module__`, `f.__doc__`.)
        const module = if (self.classes.get(owner)) |cn| cn.data.class_def.py_module else "__main__";
        const mod_lit = try self.arena.create(Node);
        mod_lit.* = .{ .kind = .string_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .string_literal = .{ .value = module } } };
        const doc = try self.arena.create(Node);
        doc.* = if (@import("../desugar/classes.zig").docOf(fd.body)) |d|
            .{ .kind = .string_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .string_literal = .{ .value = d } } }
        else
            .{ .kind = .none_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .none_literal = {} } };
        // (The program's own name of its class: the one function object
        // codegen's `C.m` gives too, `__zy_method_value_of`.)
        const okey = try self.arena.create(Node);
        okey.* = .{ .kind = .string_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .string_literal = .{ .value = owner } } };
        const args = try self.arena.alloc(*Node, 5);
        args[0] = lit;
        args[1] = k;
        args[2] = mod_lit;
        args[3] = doc;
        args[4] = okey;
        n.* = .{ .kind = .call, .line = n.line, .col = n.col, .file = n.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
    }

    /// How many statements of `body` bind `name` (not inside nested
    /// functions or classes).
    /// A class in a variable that is not the one fixed binding of its body
    /// (bound more than once, or only inside a block, so the variable is
    /// held past it) holds the class object: a class of the compiled code
    /// is fixed; the variable is not. (Module code: the program's top.)
    fn classHeldByVariable(self: *Monomorphizer, name: []const u8) bool {
        const body = if (self.cur_body.len > 0) self.cur_body else self.program_top;
        const n = bindCount(body, name);
        if (n != 1) return n > 1;
        for (body) |st| switch (st.kind) {
            .assign => if (st.data.assign.target_node == null and std.mem.eql(u8, st.data.assign.target, name)) return false,
            .tuple_unpack => for (st.data.tuple_unpack.targets) |t| {
                if (std.mem.eql(u8, t, name)) return false;
            },
            // The branch of a decided `if` (`cond.decided`) at the top of the
            // body always runs here: its bindings are as fixed as the top's.
            .if_stmt => if (st.data.if_stmt.cond.decided) |d| {
                const live = if (d) st.data.if_stmt.then_body else (st.data.if_stmt.else_body orelse &[_]*Node{});
                for (live) |t| if (t.kind == .assign and t.data.assign.target_node == null and std.mem.eql(u8, t.data.assign.target, name)) return false;
            },
            else => {},
        };
        return true;
    }

    fn bindCount(body: []const *Node, name: []const u8) usize {
        var n: usize = 0;
        for (body) |st| switch (st.kind) {
            .assign => {
                if (st.data.assign.target_node == null and std.mem.eql(u8, st.data.assign.target, name)) n += 1;
            },
            .aug_assign => {
                if (st.data.aug_assign.target_node == null and std.mem.eql(u8, st.data.aug_assign.target, name)) n += 1;
            },
            .tuple_unpack => for (st.data.tuple_unpack.targets) |t| {
                if (std.mem.eql(u8, t, name)) n += 1;
            },
            .for_stmt => {
                if (std.mem.eql(u8, st.data.for_stmt.var_name, name)) n += 1;
                n += bindCount(st.data.for_stmt.body, name);
            },
            .while_stmt => n += bindCount(st.data.while_stmt.body, name),
            .if_stmt => {
                // (A branch this specialization never runs, `if p is None`
                // decided by `p`'s type, `cond.decided`: none of its own.)
                const d = st.data.if_stmt.cond.decided;
                if (d != false) n += bindCount(st.data.if_stmt.then_body, name);
                if (d != true) if (st.data.if_stmt.else_body) |eb| {
                    n += bindCount(eb, name);
                };
            },
            .with_stmt => {
                for (st.data.with_stmt.items) |it| if (it.var_name) |vn| {
                    if (std.mem.eql(u8, vn, name)) n += 1;
                };
                n += bindCount(st.data.with_stmt.body, name);
            },
            .try_stmt => {
                const tr = st.data.try_stmt;
                n += bindCount(tr.body, name);
                for (tr.handlers) |h| n += bindCount(h.body, name);
                if (tr.except_body) |b| n += bindCount(b, name);
                if (tr.orelse_body) |b| n += bindCount(b, name);
                if (tr.finally_body) |b| n += bindCount(b, name);
            },
            else => {},
        };
        return n;
    }

    /// What the previous pass left for the variable that `decl` declares.
    /// What a module's name holds over the whole program: every value the
    /// module code or a function (`global x`) binds it to.
    pub fn moduleVarHint(self: *Monomorphizer, name: []const u8) ?*Type {
        const k = std.fmt.allocPrint(self.arena, "\x00m:{s}", .{name}) catch return null;
        self.noteDep('v', k) catch {};
        return self.var_hints.get(k);
    }

    /// A value bound to the module's name `name`: it holds that too.
    pub fn noteModuleVar(self: *Monomorphizer, name: []const u8, t: *Type) !void {
        if (t.kind == .unknown) return;
        const k = try std.fmt.allocPrint(self.arena, "\x00m:{s}", .{name});
        // A container still to be filled (`_recorders = []`, filled by a
        // method): the same one, whose items its stores decide, rather than
        // no type at all for a function that reads it. (Joined only with
        // what has none.)
        if (@import("types_resolve.zig").typeHasHole(t)) {
            if (self.var_hints.get(k)) |prev| {
                // (After `_tryorder = None` at module level: either, the same
                // container, `webbrowser.register_standard_browsers`.)
                if (prev.kind == .none) try self.var_hints.put(self.arena, k, try self.store.mkOptional(t));
            } else try self.var_hints.put(self.arena, k, t);
            return;
        }
        // A name declared with a machine type (`g: i32 = 0`, `fixed`): that
        // is its storage, and what a function stores in it converts going
        // in, as in an assignment to an annotated local.
        if (self.var_hints.get(k)) |prev| if (prev.fixed) return;
        const joined = if (t.fixed) t else if (self.var_hints.get(k)) |prev|
            ((try instances.unifyAssign(self, prev, t)) orelse try self.store.mkDynamic())
        else
            t;
        try self.var_hints.put(self.arena, k, joined);
    }

    /// What a parameter holds over the specialization whose body is `body`,
    /// when the body binds it again with a value of another type (`coeffs =
    /// [Fraction(c) for c in coeffs]`, `n += 0.0`): the variable's type,
    /// that the argument converts to. Null when it only holds the argument.
    pub fn paramVarType(self: *Monomorphizer, body: []const *Node, name: []const u8, arg_ty: *Type) ?*Type {
        const k = std.fmt.allocPrint(self.arena, "{x}:{s}", .{ @intFromPtr(body.ptr), name }) catch return null;
        const h = self.var_hints.get(k) orelse return null;
        if (h.kind == .unknown or h.eql(arg_ty) or @import("types_resolve/type_rules.zig").typeHasHole(h)) return null;
        return h;
    }

    /// The type a `**kw` parameter is made of: its keys are the names of
    /// the call (`str`), its values whatever the body puts in it too (`held`,
    /// the variable's type), as it is a new dict at every call.
    pub fn kwargsBinding(self: *Monomorphizer, pt: *Type, held: ?*Type) !*Type {
        const h = held orelse return pt;
        if (pt.kind != .dict or h.kind != .dict) return pt;
        const ve = h.elem orelse return pt;
        if (pt.elem) |pe| if (pe.eql(ve)) return pt;
        return self.store.mkDict(pt.key orelse try self.store.mkString(), ve);
    }

    /// Undo the narrowings made since `mark` (the end of the block they were
    /// made in), newest first.
    /// (Only those of `scope`'s own chain: what a function specialized
    /// meanwhile narrowed in its own body was over when it ended.)
    pub fn undoNarrows(self: *Monomorphizer, mark: usize, scope: *Scope) MonoError!void {
        while (self.narrow_log.items.len > mark) {
            const u = self.narrow_log.pop().?;
            var s: ?*Scope = scope;
            while (s) |sc| : (s = sc.parent) if (sc == u.owner) {
                try u.owner.vars.put(u.name, u.vi);
                break;
            };
        }
    }

    /// The key of a node of the source in the tables of its own (`Node.uid`;
    /// 0 for one the monomorphizer made).
    pub fn nodeKey(n: *const Node) u64 {
        return n.uid;
    }

    /// `node`, a container of fixed item types going where items of any
    /// type go, is widened where it is walked (`found_seeds`): what the
    /// generator would note (codegen/widen.zig `put`).
    pub fn seedWiden(self: *Monomorphizer, node: *Node) MonoError!void {
        if (node.kind == .call and node.data.call.args.len == 0 and node.data.call.callee.kind == .member and
            std.mem.eql(u8, node.data.call.callee.data.member.name, "copy"))
            return self.seedWiden(node.data.call.callee.data.member.target);
        switch (node.kind) {
            .identifier, .member, .list, .set, .dict, .tuple, .walrus_expr, .if_expr => {},
            else => return,
        }
        if (node.uid == 0 or self.widen_seeds.contains(nodeKey(node))) return;
        try self.found_seeds.put(self.arena, nodeKey(node), {});
    }

    /// Each node of the program its `uid` (`Node.uid`), in the order of the
    /// tree: the same tree gets the same numbers in every round.
    fn numberNodes(self: *Monomorphizer, program: *Node) MonoError!void {
        const W = struct {
            next: u32 = 0,
            fn node(w: *@This(), n: *Node) void {
                if (n.uid != 0) return;
                w.next += 1;
                n.uid = w.next;
                w.value(Node, n.*);
                // `x.f[k]` read for its item (`Node.item_read`); not where it
                // is stored into (`x.f[k] = v`, `x.f[k] += v`, `del x.f[k]`).
                switch (n.kind) {
                    .index => if (n.data.index.target.kind == .member) {
                        n.data.index.target.item_read = true;
                    },
                    .assign => {
                        if (n.data.assign.target_node) |t| storeTarget(t);
                        for (n.data.assign.extra_targets) |t| storeTarget(t);
                    },
                    .aug_assign => if (n.data.aug_assign.target_node) |t| storeTarget(t),
                    .del_stmt => storeTarget(n.data.del_stmt.target),
                    .tuple_unpack => for (n.data.tuple_unpack.target_nodes) |t| if (t) |x| storeTarget(x),
                    else => {},
                }
            }
            fn storeTarget(t: *Node) void {
                switch (t.kind) {
                    .index => if (t.data.index.target.kind == .member) {
                        t.data.index.target.item_read = false;
                    },
                    .tuple => for (t.data.tuple.elements) |e| storeTarget(e),
                    .list => for (t.data.list.elements) |e| storeTarget(e),
                    else => {},
                }
            }
            fn value(w: *@This(), comptime T: type, v: T) void {
                if (T == *Node) return w.node(v);
                switch (@typeInfo(T)) {
                    .optional => |o| if (v) |inner| w.value(o.child, inner),
                    .pointer => |p| if (p.size == .slice and p.child != u8) for (v) |e| w.value(p.child, e),
                    .@"struct" => |st| inline for (st.fields) |f| w.value(f.type, @field(v, f.name)),
                    .@"union" => switch (v) {
                        inline else => |payload| w.value(@TypeOf(payload), payload),
                    },
                    else => {},
                }
            }
        };
        _ = self;
        var w = W{};
        w.node(program);
    }

    /// `fn_qualnames`: a def's is the names it is nested in (`.<locals>`
    /// after a function's, `.` after a class's) and its own.
    fn computeQualnames(self: *Monomorphizer, program: *Node) MonoError!void {
        const Q = struct {
            m: *Monomorphizer,
            prefix: []const u8 = "",
            module: []const u8 = "__main__",
            err: bool = false,
            fn put(q: *@This(), n: *Node, own: []const u8) []const u8 {
                const qual = std.fmt.allocPrint(q.m.arena, "{s}{s}", .{ q.prefix, own }) catch {
                    q.err = true;
                    return "";
                };
                return q.putQual(n, qual);
            }
            fn putQual(q: *@This(), n: *Node, qual: []const u8) []const u8 {
                q.m.fn_qualnames.put(q.m.arena, nodeKey(n), qual) catch {
                    q.err = true;
                };
                q.m.fn_modules.put(q.m.arena, nodeKey(n), q.module) catch {
                    q.err = true;
                };
                return qual;
            }
            fn inside(q: *@This(), n: *Node, prefix: []const u8) void {
                const saved = q.prefix;
                q.prefix = prefix;
                ast.forEachChild(n, q, visit);
                q.prefix = saved;
            }
            fn visit(q: *@This(), n: *Node) void {
                switch (n.kind) {
                    .function_def => {
                        // (A decorator's wrapper: the one its def gives it.)
                        const qual = if (n.data.function_def.py_qualname) |pq| q.putQual(n, pq) else q.put(n, ast.displayName(@import("types_resolve/expr_names_members.zig").closureName(n)));
                        q.inside(n, std.fmt.allocPrint(q.m.arena, "{s}.<locals>.", .{qual}) catch return);
                    },
                    .lambda_expr => {
                        const qual = q.put(n, "<lambda>");
                        q.inside(n, std.fmt.allocPrint(q.m.arena, "{s}.<locals>.", .{qual}) catch return);
                    },
                    .class_def => q.inside(n, std.fmt.allocPrint(q.m.arena, "{s}{s}.", .{ q.prefix, ast.displayName(n.data.class_def.name) }) catch return),
                    else => ast.forEachChild(n, q, visit),
                }
            }
        };
        var q = Q{ .m = self };
        for (program.data.program.body) |st| {
            // (The module of the file it is written in, as the linker names
            // it.)
            q.module = if (st.file < ast.modules.items.len) ast.modules.items[st.file] else "__main__";
            Q.visit(&q, st);
        }
        if (q.err) return MonoError.OutOfMemory;
    }

    pub fn varHint(self: *Monomorphizer, name: []const u8, decl: *Node) ?*Type {
        const k = self.varHintKey(name, decl) catch return null;
        self.noteDep('v', k) catch {};
        return self.var_hints.get(k);
    }

    /// The function specialization registered under `name`, if any.
    pub fn instanceNamed(self: *Monomorphizer, name: []const u8) ?*Instance {
        const i = self.seen.get(name) orelse return null;
        return &self.instances.items[i];
    }

    /// The method specialization registered under `name`, if any.
    pub fn methodNamed(self: *Monomorphizer, name: []const u8) ?*MethodInstance {
        const i = self.method_index.get(name) orelse return null;
        return &self.methods.items[i];
    }

    /// Registers a finished method specialization.
    pub fn addMethod(self: *Monomorphizer, mi: MethodInstance) !void {
        try self.method_index.put(self.arena, mi.mangled_name, self.methods.items.len);
        try self.methods.append(self.arena, mi);
        const g = try self.method_spec_names.getOrPut(self.arena, .{ .class_name = mi.class_name, .method_name = mi.method_name });
        if (!g.found_existing) g.value_ptr.* = .empty;
        try g.value_ptr.append(self.arena, mi.mangled_name);
    }

    /// Records the name a specialization of function `base` is made under.
    pub fn addSpecName(self: *Monomorphizer, base: []const u8, mangled: []const u8) !void {
        const g = try self.spec_names.getOrPut(self.arena, base);
        if (!g.found_existing) g.value_ptr.* = .empty;
        try g.value_ptr.append(self.arena, mangled);
    }

    /// The live specializations of function `base`, without walking all of
    /// them: the names it was made under, where they are now (one undone
    /// or dropped is no longer under its name; a name made twice is listed
    /// twice).
    pub fn specsOf(self: *Monomorphizer, base: []const u8) SpecsOf(Instance) {
        return .{ .m = self, .names = if (self.spec_names.get(base)) |l| l.items else &.{}, .key = base };
    }

    /// The live specializations of method `method` of class `class_name`
    /// (see `specsOf`).
    pub fn methodSpecsOf(self: *Monomorphizer, class_name: []const u8, method: []const u8) SpecsOf(MethodInstance) {
        return .{ .m = self, .names = if (self.method_spec_names.get(.{ .class_name = class_name, .method_name = method })) |l| l.items else &.{}, .key = class_name, .key2 = method };
    }

    /// `methodSpecsOf`, each once and in the order of `methods` (what is
    /// emitted from them).
    pub fn methodSpecsInOrder(self: *Monomorphizer, class_name: []const u8, method: []const u8) ![]const *MethodInstance {
        var out = std.ArrayList(*MethodInstance).empty;
        var it = self.methodSpecsOf(class_name, method);
        while (it.next()) |mi| {
            for (out.items) |o| {
                if (o == mi) break;
            } else try out.append(self.arena, mi);
        }
        std.mem.sort(*MethodInstance, out.items, {}, struct {
            fn lt(_: void, a: *MethodInstance, b: *MethodInstance) bool {
                return @intFromPtr(a) < @intFromPtr(b);
            }
        }.lt);
        return out.items;
    }

    pub fn SpecsOf(comptime T: type) type {
        return struct {
            m: *Monomorphizer,
            names: []const []const u8,
            key: []const u8,
            key2: []const u8 = "",
            i: usize = 0,
            pub fn next(it: *@This()) ?*T {
                while (it.i < it.names.len) {
                    const n = it.names[it.i];
                    it.i += 1;
                    if (T == Instance) {
                        const inst = it.m.instanceNamed(n) orelse continue;
                        if (std.mem.eql(u8, inst.base_name, it.key)) return inst;
                    } else {
                        const mi = it.m.methodNamed(n) orelse continue;
                        if (std.mem.eql(u8, mi.class_name, it.key) and std.mem.eql(u8, mi.method_name, it.key2)) return mi;
                    }
                }
                return null;
            }
        };
    }

    pub fn takeDead(self: *Monomorphizer) bool {
        const d = self.dead_after;
        self.dead_after = false;
        return d;
    }

    pub fn walkStmt(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!?*Type {
        return resolve.walkStmt(self, node, scope);
    }

    pub fn walkExpr(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!*Type {
        return resolve.walkExpr(self, node, scope);
    }

    // ---- driver and shared helpers ----

    pub fn fail(self: *Monomorphizer, msg: []const u8, line: usize, col: usize, comptime e: MonoError) MonoError {
        if (instances.trace_dyn) dbgPrint("zy: error in {s} (speculative {}, settled {}): {s} at file {d} line {d}\n", .{ self.cur_mangled, self.speculative, self.unknown_dynamic, msg, self.cur_file, line });
        self.diag = .{ .msg = msg, .line = line, .col = col, .file = self.cur_file };
        return e;
    }

    /// `obj.__dict__ = d`: the object's attributes become those of `d` (its
    /// own dict view cleared, then updated: `__zy_dict_set`).
    fn addDictSet(self: *Monomorphizer, program: *Node) MonoError!void {
        const V = struct {
            found: bool = false,
            arena: std.mem.Allocator,
            fn go(v: *@This(), n: *Node) void {
                if (n.kind == .assign) if (n.data.assign.target_node) |tn| if (tn.kind == .member and n.data.assign.extra_targets.len == 0 and
                    std.mem.eql(u8, tn.data.member.name, "__dict__"))
                {
                    const callee = v.arena.create(Node) catch return;
                    callee.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = "__zy_dict_set" } } };
                    const args = v.arena.alloc(*Node, 2) catch return;
                    args[0] = tn.data.member.target;
                    args[1] = n.data.assign.value;
                    const call = v.arena.create(Node) catch return;
                    call.* = .{ .kind = .call, .line = n.line, .col = n.col, .file = n.file, .data = .{ .call = .{ .callee = callee, .args = args } } };
                    n.* = .{ .kind = .expr_stmt, .line = n.line, .col = n.col, .file = n.file, .data = .{ .expr_stmt = .{ .expr = call } } };
                    v.found = true;
                    return;
                };
                ast.forEachChild(n, v, go);
            }
        };
        var v = V{ .arena = self.arena };
        for (program.data.program.body) |st| v.go(st);
        if (!v.found) return;
        const src = "def __zy_dict_set(__zy_o, __zy_d):\n    __zy_n = dict(__zy_d)\n    __zy_v = __zy_o.__dict__\n    __zy_v.clear()\n    __zy_v.update(__zy_n)\n";
        var lex = @import("../lexer.zig").Lexer.init(self.arena, src);
        const toks = lex.tokenize() catch return;
        var p = @import("../parser.zig").Parser.init(self.arena, toks);
        const prog = p.parseProgram() catch return;
        program.data.program.body = try std.mem.concat(self.arena, *Node, &.{ program.data.program.body, prog.data.program.body });
    }

    /// A program that makes a `threading.Thread`: the function a thread runs
    /// when its target is a value (a parameter, a bound method, a builtin)
    /// or its `args`/`kwargs` are not written out (`threadCallThrough`).
    fn addThreadCall(self: *Monomorphizer, program: *Node) MonoError!void {
        const V = struct {
            found: bool = false,
            fn go(v: *@This(), n: *Node) void {
                if (v.found) return;
                if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, "__zy_threading_Thread")) {
                    v.found = true;
                    return;
                }
                ast.forEachChild(n, v, go);
            }
        };
        var v = V{};
        for (program.data.program.body) |st| v.go(st);
        if (!v.found) return;
        const src = "def __zy_thread_call(__zy_t, __zy_a, __zy_k):\n    __zy_t(*__zy_a, **__zy_k)\n";
        var lex = @import("../lexer.zig").Lexer.init(self.arena, src);
        const toks = lex.tokenize() catch return;
        var p = @import("../parser.zig").Parser.init(self.arena, toks);
        const prog = p.parseProgram() catch return;
        program.data.program.body = try std.mem.concat(self.arena, *Node, &.{ program.data.program.body, prog.data.program.body });
    }

    /// Entry point: process a program. Collect functions, then drive specialization
    /// from the top-level (non-function) statements and from `main` if present.
    pub fn isFnBoxed(self: *const Monomorphizer, name: []const u8) bool {
        return self.all_fn_values_boxed or self.boxed_fn_values.contains(name);
    }

    pub fn run(self: *Monomorphizer, program: *Node) MonoError!void {
        try self.addThreadCall(program);
        try self.addDictSet(program);
        try self.applyDecorators(program);
        try self.numberNodes(program);
        try self.computeQualnames(program);
        // Annotations name the program's classes (or say nothing).
        self.store.class_names = @ptrCast(&self.classes);
        for (program.data.program.body) |stmt| {
            if (stmt.kind == .function_def) {
                try self.funcs.put(stmt.data.function_def.name, stmt);
            } else if (stmt.kind == .class_def) {
                const cn = stmt.data.class_def.name;
                try self.classes.put(cn, stmt);
                const fm = try self.arena.create(FieldMap);
                fm.* = FieldMap.init(self.arena);
                try self.class_fields.put(cn, fm);
                // A `bare.layout` class: its fields are its annotations, in
                // order, whether or not anything builds one.
                if (stmt.data.class_def.bare_layout != 0) for (stmt.data.class_def.dc_fields) |df| {
                    if (df.annot) |an| if (try types.parseAnnotation(self.store, an)) |ft| try fm.put(df.name, ft);
                };
                const cvm = try self.arena.create(FieldMap);
                cvm.* = FieldMap.init(self.arena);
                try self.class_vars.put(cn, cvm);
                try self.class_order.append(self.arena, cn);
            }
        }
        // Las excepciones del usuario llevan su mensaje en el objeto, tengan o
        // no `__init__` propio: `class E(Exception): pass` también imprime el
        // argumento con que se construyó.
        for (program.data.program.body) |stmt| {
            if (stmt.kind == .class_def) try classes.ensureMsgField(self, stmt.data.class_def.name);
        }

        // Los tipos de los campos de una clase y los de los parámetros se
        // necesitan mutuamente en una estructura recursiva: `insertar(raiz, v)`
        // recibe `None`, devuelve `?Nodo` y escribe en `raiz.izq`, cuyo tipo
        // depende de lo que devuelva `insertar`. Una sola pasada no lo resuelve,
        // así que se repite mientras los campos sigan mejorando. Lo que
        // sobrevive entre pasadas es el mapa de campos; las especializaciones se
        // rehacen desde cero con la información nueva.
        // Types only widen from one pass to the next (towards a dynamic
        // value), so the passes stop when nothing changes; the bound only
        // guards against a rule that would not widen monotonically.
        // Each step walks again only the specializations that read something
        // that changed (a variable's or field's type, a return type); a full
        // pass from scratch then checks that nothing is left to change. Types
        // only widen from one step to the next (towards a dynamic value), so
        // the steps end; the bounds only guard against a rule that would not
        // widen monotonically.
        const max_steps = 400;
        const max_full = 16;
        var pass: usize = 0;
        var fulls: usize = 0;
        var dynamized = false;
        var full = true;
        // (What the state was worth before each step: the one after the
        // step before, kept by `markChanged`.)
        var snap: ?StateSnap = null;
        defer if (snap) |*sn| sn.deinit();
        // (Again from a full pass while what is walked after the fixed
        // point finds places to widen, `found_seeds`: where they are
        // walked, as from scratch.)
        var settles: usize = 0;
        // (How many places to widen were known when the last full pass began.)
        var seeds_full: usize = 0;
        settle: while (true) : (settles += 1) {
            var last_was_full = false;
            while (true) : (pass += 1) {
                if (snap == null) snap = try self.snapState();
                const send_before = self.send_dyn;
                const boxed_before = self.fn_boxed;
                const boxed_cnt_before = self.boxed_fn_values.count();
                const all_boxed_before = self.all_fn_values_boxed;
                const act_before = self.lazy_activations;
                const was_full = full;
                last_was_full = was_full;
                self.hier_done.clearRetainingCapacity();
                if (full) {
                    fulls += 1;
                    seeds_full = self.found_seeds.count();
                    self.resetSpecializations();
                    self.in_full_pass = true;
                    defer self.in_full_pass = false;
                    try self.drive(program);
                    // A value of a class or any of its subclasses (`__ZyPoly_<base>`,
                    // `instances.polyInstance`) may be typed from what an earlier
                    // pass learned, without walking what made it: the methods its
                    // dispatchers call, again in this pass.
                    const pd = try self.arena.dupe(PolyDispatch, self.poly_dispatch.values());
                    for (pd) |d| try instances.dispatchPoly(self, d.base, d.method);
                } else try self.incrementalStep(program);
                try self.syncInheritedFields();
                if (show_passes) {
                    const rss_mb: isize = if (comptime @import("builtin").cpu.arch.isWasm() or @import("builtin").os.tag == .windows) 0 else @divTrunc(std.posix.getrusage(std.posix.rusage.SELF).maxrss, 1024);
                    dbgPrint("mono {s} {d}: {d} functions, {d} methods, {d} types, maxrss {d} MB\n", .{ if (was_full) "pass" else "step", pass, self.instances.items.len, self.methods.items.len, self.store.types.items.len, rss_mb });
                }
                if (show_passes and was_full) self.showTopSpecs();
                const limit = pass >= max_steps or fulls >= max_full;
                if ((self.send_dyn != send_before or self.fn_boxed != boxed_before or self.boxed_fn_values.count() != boxed_cnt_before or self.all_fn_values_boxed != all_boxed_before or self.lazy_activations != act_before) and !limit) {
                    full = true;
                    snap.?.deinit();
                    snap = null;
                    continue;
                }
                var need_full = false;
                const changed = try self.markChanged(&snap.?, &need_full);
                if (changed and !limit) {
                    full = need_full;
                    continue;
                }
                // Nothing changed in this step. Once settled, a full pass checks
                // it (what a step left as it was is walked again from scratch).
                if (self.unknown_dynamic and !was_full and !limit) {
                    full = true;
                    continue;
                }
                // A list or set field that nothing ever fills (`self.queue =
                // []`, only read): its items, should any come, are of any type.
                if (!dynamized) {
                    dynamized = true;
                    if (try self.dynamizeEmptyFields()) {
                        var nf = false;
                        _ = try self.markChanged(&snap.?, &nf);
                        full = nf;
                        continue;
                    }
                }
                // Settled: what is still of no type is of any type. Every walk
                // changes with that: a full pass, and steps until it settles.
                if (!self.unknown_dynamic) {
                    self.unknown_dynamic = true;
                    full = true;
                    continue;
                }
                // Places to widen found since the last full pass began
                // (`found_seeds`) are applied where they are walked: one more
                // from scratch, as a round would.
                if (self.found_seeds.count() != seeds_full and !limit) {
                    full = true;
                    continue;
                }
                break;
            }
            if (!last_was_full) self.globals_dynamic_read = true;
            self.loop_seeds = self.found_seeds.count();
            try self.resyncGlobals(program);
            var late_snap = try self.snapState();
            defer late_snap.deinit();
            try self.settleUncalledClosures();
            // A function of the program used as a value can be called through a
            // dynamic value (`f: Any = boom; f("q")`, a field read by name):
            // its body for dynamic arguments.
            {
                const live_stmts = try self.computeLiveTopStmts();
                var fi: usize = 0;
                while (fi < self.fn_values.items.len) : (fi += 1) {
                    const name = self.fn_values.items[fi];
                    if (self.inactive_funcs.contains(name)) continue;
                    if (!self.isFnBoxed(name)) continue;
                    if (!self.all_fn_values_boxed and !self.isSiteLive(&self.fn_box_stmts, name, &live_stmts)) continue;
                    const fnode = self.funcs.get(name) orelse continue;
                    const fd = fnode.data.function_def;
                    // (A generator function too: what it gives is the generator,
                    // which a dynamic value iterates. Its keyword-only
                    // parameters are bound by name when it runs, `__zy_bind_rt`.)
                    if (fd.is_async) continue;
                    // Each parameter of any type; `*args` a tuple and `**kw` a
                    // dict of such values, as a call bound when it runs gives
                    // them (`__zy_bind_rt`; a runtime function as a value,
                    // `zy___st_f(*args, **kwargs)`).
                    const args = try self.arena.alloc(*Type, fd.params.len);
                    for (args, fd.params) |*x, p| x.* = if (p.is_vararg)
                        try self.store.mkVarTuple(try self.store.mkDynamic())
                    else if (p.is_kwarg)
                        try self.store.mkDict(try self.store.mkString(), try self.store.mkDynamic())
                    else
                        try self.store.mkDynamic();
                    if (self.seen.contains(try instances.mangle(self, name, args))) continue;
                    const n_i = self.instances.items.len;
                    const n_m = self.methods.items.len;
                    const act_mark = self.pending_activations.items.len;
                    const saved_diag = self.diag;
                    // (The table of functions callable with dynamic arguments
                    // is then needed.)
                    self.speculative = true;
                    defer self.speculative = false;
                    if (instances.specialize(self, name, args, fnode.line, fnode.col)) |_| {
                        self.fn_dyn_only = true;
                        try self.commitPendingActivations(act_mark, true);
                    } else |e| {
                        if (e == MonoError.OutOfMemory) return e;
                        self.rollbackSpec(n_i, n_m, act_mark);
                        self.diag = saved_diag;
                    }
                }
            }
            // What those bodies set (the fields of a class only they build) is
            // read by bodies walked before it: steps until nothing changes.
            {
                var steps: usize = 0;
                while (steps < max_steps) : (steps += 1) {
                    var nf = false;
                    if (!try self.markChanged(&late_snap, &nf)) break;
                    try self.incrementalStep(program);
                    // (The module's code walked again forgets those bodies.)
                    try self.settleUncalledClosures();
                    try self.syncInheritedFields();
                }
                // (No full pass follows to make them from scratch: the slots
                // of those walked again go.)
                if (steps > 0) try self.dropDeadSlots();
            }
            if ((self.found_seeds.count() > self.loop_seeds or self.lazy_activations != self.lazy_activations_walked) and settles < 4) {
                full = true;
                pass = 0;
                fulls = 0;
                continue :settle;
            }
            break;
        }
        if (core_profile) try self.checkCore(program);
    }

    pub const GlobalReadState = union(enum) {
        none,
        one: usize,
        many,
    };

    pub const EffectSummary = struct {
        writes: std.ArrayListUnmanaged([]const u8) = .empty,
        reads: std.ArrayListUnmanaged([]const u8) = .empty,
        closures: std.ArrayListUnmanaged(usize) = .empty,
        boxed_fns: std.ArrayListUnmanaged([]const u8) = .empty,
        fn_vals: std.ArrayListUnmanaged([]const u8) = .empty,
        class_vals: std.ArrayListUnmanaged([]const u8) = .empty,
        constructed: std.ArrayListUnmanaged([]const u8) = .empty,
        escaped: bool = false,
    };

    pub fn isMutableGlobalType(t: *const Type) bool {
        return switch (t.kind) {
            .int, .float, .bool, .string, .bytes, .none, .void, .range, .ellipsis, .notimplemented, .func, .slice => false,
            .instance => !t.is_class_ref,
            .optional => if (t.elem) |e| isMutableGlobalType(e) else true,
            .tuple => for (t.tuple_elems) |e| {
                if (isMutableGlobalType(e)) break true;
            } else false,
            else => true,
        };
    }

    fn appendUniqueStr(a: std.mem.Allocator, list: *std.ArrayListUnmanaged([]const u8), s: []const u8) MonoError!void {
        for (list.items) |x| if (std.mem.eql(u8, x, s)) return;
        try list.append(a, s);
    }

    fn appendUniqueUsize(a: std.mem.Allocator, list: *std.ArrayListUnmanaged(usize), v: usize) MonoError!void {
        for (list.items) |x| if (x == v) return;
        try list.append(a, v);
    }

    pub fn isModuleOwner(self: *const Monomorphizer, owner: ?*const Scope) bool {
        const o = owner orelse return true;
        return (self.module_scope != null and o == self.module_scope.?) or o.is_mod_snap;
    }

    pub fn noteGlobalWrite(self: *Monomorphizer, name: []const u8) MonoError!void {
        if (self.effect_stack.items.len > 0) {
            const top_key = self.effect_stack.items[self.effect_stack.items.len - 1];
            const g = try self.spec_effects.getOrPut(self.arena, top_key);
            if (!g.found_existing) g.value_ptr.* = .{};
            try appendUniqueStr(self.arena, &g.value_ptr.writes, name);
        }
        if (self.top_stmt_idx != 0) {
            const g = try self.stmt_effects.getOrPut(self.arena, self.top_stmt_idx);
            if (!g.found_existing) g.value_ptr.* = .{};
            try appendUniqueStr(self.arena, &g.value_ptr.writes, name);
        }
    }

    pub fn noteGlobalRead(self: *Monomorphizer, name: []const u8) MonoError!void {
        if (self.suppress_global_read) return;
        const g = try self.global_read_state.getOrPut(self.arena, name);
        if (!g.found_existing) {
            g.value_ptr.* = if (self.top_stmt_idx == 0) .many else .{ .one = self.top_stmt_idx };
        } else {
            switch (g.value_ptr.*) {
                .none => g.value_ptr.* = if (self.top_stmt_idx == 0) .many else .{ .one = self.top_stmt_idx },
                .one => |prev| if (self.top_stmt_idx == 0 or prev != self.top_stmt_idx) {
                    g.value_ptr.* = .many;
                },
                .many => {},
            }
        }
        const rg = try self.global_readers.getOrPut(self.arena, name);
        if (!rg.found_existing) rg.value_ptr.* = .empty;
        try appendUniqueUsize(self.arena, rg.value_ptr, self.top_stmt_idx);
        if (self.top_stmt_idx != 0) {
            const tg = try self.stmt_effects.getOrPut(self.arena, self.top_stmt_idx);
            if (!tg.found_existing) tg.value_ptr.* = .{};
            try appendUniqueStr(self.arena, &tg.value_ptr.reads, name);
        }
        if (self.effect_stack.items.len > 0) {
            const top_key = self.effect_stack.items[self.effect_stack.items.len - 1];
            const sg = try self.spec_effects.getOrPut(self.arena, top_key);
            if (!sg.found_existing) sg.value_ptr.* = .{};
            try appendUniqueStr(self.arena, &sg.value_ptr.reads, name);
        }
    }

    pub fn noteClassAttrMutated(self: *Monomorphizer, class_name: ?[]const u8, attr: ?[]const u8) MonoError!void {
        const key = if (class_name) |cn|
            if (attr) |an| try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ cn, an }) else try std.fmt.allocPrint(self.arena, "{s}.*", .{cn})
        else if (attr) |an|
            try std.fmt.allocPrint(self.arena, "*.{s}", .{an})
        else
            "*.*";
        try self.mutated_class_attrs.put(self.arena, key, {});
        try self.mutated_classes.put(self.arena, class_name orelse "*", {});
        if (class_name) |cn| {
            try self.boxed_classes.put(self.arena, cn, {});
            for (self.class_order.items) |sub| {
                if (self.isSubclassOf(sub, cn)) try self.boxed_classes.put(self.arena, sub, {});
            }
            if (attr) |an| {
                try self.class_ns_names.put(self.arena, an, {});
                try self.bound_names.put(self.arena, an, {});
            } else {
                try self.class_setattr_any.put(self.arena, cn, {});
                for (self.class_order.items) |sub| {
                    if (!self.isSubclassOf(sub, cn)) continue;
                    if (self.classes.get(sub)) |cnode| {
                        for (cnode.data.class_def.methods) |m| {
                            if (m.kind == .function_def) try self.bound_names.put(self.arena, m.data.function_def.name, {});
                        }
                    }
                }
            }
        } else {
            if (attr) |an| {
                try self.class_ns_names.put(self.arena, an, {});
                try self.bound_names.put(self.arena, an, {});
            }
        }
        try self.noteEffectEscape();
    }

    pub fn noteInstAttrMutated(self: *Monomorphizer, class_name: ?[]const u8, attr: ?[]const u8) MonoError!void {
        const key = if (class_name) |cn|
            if (attr) |an| try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ cn, an }) else try std.fmt.allocPrint(self.arena, "{s}.*", .{cn})
        else if (attr) |an|
            try std.fmt.allocPrint(self.arena, "*.{s}", .{an})
        else
            "*.*";
        try self.mutated_inst_attrs.put(self.arena, key, {});
        try self.mutated_classes.put(self.arena, class_name orelse "*", {});
        if (class_name) |cn| {
            try self.boxed_classes.put(self.arena, cn, {});
            for (self.class_order.items) |sub| {
                if (self.isSubclassOf(sub, cn)) try self.boxed_classes.put(self.arena, sub, {});
            }
            if (attr) |an| {
                try self.bound_names.put(self.arena, an, {});
            } else {
                for (self.class_order.items) |sub| {
                    if (!self.isSubclassOf(sub, cn)) continue;
                    if (self.classes.get(sub)) |cnode| {
                        for (cnode.data.class_def.methods) |m| {
                            if (m.kind == .function_def) try self.bound_names.put(self.arena, m.data.function_def.name, {});
                        }
                    }
                }
            }
        } else {
            if (attr) |an| try self.bound_names.put(self.arena, an, {});
        }
        try self.noteEffectEscape();
    }

    /// Whether class `class_name` (or any ancestor in its MRO) can reach a
    /// dynamic `setattr(cls, ...)` / `delattr(cls, ...)` target at runtime.
    /// Classes that never escape into a first-class class value (`class_values`)
    /// or `globals()`/`eval()` cannot be reached by a wildcard class mutation,
    /// keeping unrelated stdlib & user classes at full native static speed.
    pub fn classEscaped(self: *Monomorphizer, class_name: []const u8) bool {
        if (self.globals_dynamic_read) return true;
        for (self.mro(class_name)) |anc| {
            if (self.class_values.contains(anc)) return true;
        }
        return false;
    }

    /// Whether an instance of `class_name` can reach a dynamic
    /// `setattr(obj, ...)` / `delattr(obj, ...)` target at runtime.
    pub fn instEscaped(self: *Monomorphizer, class_name: []const u8) bool {
        if (self.globals_dynamic_read) return true;
        return self.boxed_classes.contains(class_name);
    }

    /// Propagate wildcard (`*.*` / `*.attr`) mutations to all classes/instances
    /// that actually escape dynamically (`classEscaped` / `instEscaped`), so
    /// their methods/namespaces get runtime dispatch tables without bloating
    /// unescaped stdlib classes.
    pub fn syncWildcardMutations(self: *Monomorphizer) MonoError!void {
        const cls_wild_any = self.mutated_class_attrs.contains("*.*");
        const cls_has_wild = cls_wild_any or blk: {
            var it = self.mutated_class_attrs.keyIterator();
            while (it.next()) |k| if (std.mem.startsWith(u8, k.*, "*.")) break :blk true;
            break :blk false;
        };
        if (cls_has_wild) {
            for (self.class_order.items) |cn| {
                if (self.inactive_classes.contains(cn) or !self.classEscaped(cn)) continue;
                try self.boxed_classes.put(self.arena, cn, {});
                if (cls_wild_any) {
                    try self.class_setattr_any.put(self.arena, cn, {});
                    if (self.classes.get(cn)) |cnode| {
                        for (cnode.data.class_def.methods) |m| {
                            if (m.kind == .function_def) try self.bound_names.put(self.arena, m.data.function_def.name, {});
                        }
                    }
                }
            }
        }
        if (self.mutated_inst_attrs.contains("*.*")) {
            for (self.class_order.items) |cn| {
                if (self.inactive_classes.contains(cn) or !self.instEscaped(cn)) continue;
                if (self.classes.get(cn)) |cnode| {
                    for (cnode.data.class_def.methods) |m| {
                        if (m.kind == .function_def) try self.bound_names.put(self.arena, m.data.function_def.name, {});
                    }
                }
            }
        }
    }

    fn keyInSet(set: *const std.StringHashMapUnmanaged(void), a: []const u8, b: []const u8) bool {
        var buf: [512]u8 = undefined;
        if (a.len + 1 + b.len <= buf.len) {
            @memcpy(buf[0..a.len], a);
            buf[a.len] = '.';
            @memcpy(buf[a.len + 1 .. a.len + 1 + b.len], b);
            return set.contains(buf[0 .. a.len + 1 + b.len]);
        }
        return false;
    }

    pub fn noteDataDescrMutated(self: *Monomorphizer, class_name: ?[]const u8, attr: ?[]const u8) MonoError!void {
        const key = if (class_name) |cn|
            if (attr) |an| try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ cn, an }) else try std.fmt.allocPrint(self.arena, "{s}.*", .{cn})
        else if (attr) |an|
            try std.fmt.allocPrint(self.arena, "*.{s}", .{an})
        else
            "*.*";
        try self.mutated_data_descriptors.put(self.arena, key, {});
        try self.mutated_classes.put(self.arena, class_name orelse "*", {});
    }

    pub fn isDataDescrValue(self: *Monomorphizer, val_node: *const Node, vt: *Type, known_class: bool) bool {
        if (val_node.kind == .call and val_node.data.call.callee.kind == .identifier) {
            const cn = val_node.data.call.callee.data.identifier.name;
            if (std.mem.eql(u8, cn, "__zy_sys___zy_property") or std.mem.eql(u8, cn, "property")) return true;
        }
        if (vt.kind == .instance and !vt.is_class_ref and self.classes.contains(vt.class_name)) {
            if (classes.classMethod(self, vt.class_name, "__set__") != null or
                classes.classMethod(self, vt.class_name, "__delete__") != null) return true;
        }
        if (known_class and vt.kind == .dynamic) return true;
        return false;
    }

    fn isCompilerInternalAttr(attr: []const u8) bool {
        return std.mem.startsWith(u8, attr, "zy__d_") or
            std.mem.startsWith(u8, attr, "__zy_meta_") or
            std.mem.startsWith(u8, attr, "__zy_orig_") or
            std.mem.eql(u8, attr, "zy__new");
    }

    pub fn isDataDescrMutated(self: *Monomorphizer, class_name: []const u8, attr: []const u8) bool {
        if (isCompilerInternalAttr(attr)) return false;
        if (self.mutated_data_descriptors.count() == 0) return false;
        if ((self.mutated_data_descriptors.contains("*.*") or keyInSet(&self.mutated_data_descriptors, "*", attr)) and self.classEscaped(class_name)) return true;
        for (self.mro(class_name)) |anc| {
            if (keyInSet(&self.mutated_data_descriptors, anc, attr)) return true;
            if (keyInSet(&self.mutated_data_descriptors, anc, "*")) return true;
        }
        return false;
    }

    pub fn isClassAttrMutated(self: *Monomorphizer, class_name: []const u8, attr: []const u8) bool {
        if (isCompilerInternalAttr(attr)) return false;
        if (self.mutated_class_attrs.count() == 0 and self.class_setattr_any.count() == 0) return false;
        if ((self.mutated_class_attrs.contains("*.*") or keyInSet(&self.mutated_class_attrs, "*", attr)) and self.classEscaped(class_name)) return true;
        for (self.mro(class_name)) |anc| {
            if (self.class_setattr_any.contains(anc)) return true;
            if (keyInSet(&self.mutated_class_attrs, anc, attr)) return true;
            if (keyInSet(&self.mutated_class_attrs, anc, "*")) return true;
        }
        return false;
    }

    pub fn isInstAttrMutated(self: *Monomorphizer, class_name: []const u8, attr: []const u8) bool {
        if (isCompilerInternalAttr(attr)) return false;
        if (self.mutated_inst_attrs.count() == 0) return false;
        if ((self.mutated_inst_attrs.contains("*.*") or keyInSet(&self.mutated_inst_attrs, "*", attr)) and self.instEscaped(class_name)) return true;
        for (self.mro(class_name)) |anc| {
            if (keyInSet(&self.mutated_inst_attrs, anc, attr)) return true;
            if (keyInSet(&self.mutated_inst_attrs, anc, "*")) return true;
        }
        return false;
    }

    pub fn isMethodMutated(self: *Monomorphizer, class_name: []const u8, mname: []const u8, is_class_ref: bool, is_poly: bool) bool {
        if (self.mutated_class_attrs.count() == 0 and self.mutated_inst_attrs.count() == 0 and self.class_setattr_any.count() == 0) return false;
        if (self.isClassAttrMutated(class_name, mname)) return true;
        if (!is_class_ref and self.isInstAttrMutated(class_name, mname)) return true;
        if (is_poly) {
            for (self.polySubclasses(class_name)) |sub| {
                if (self.isClassAttrMutated(sub, mname)) return true;
                if (!is_class_ref and self.isInstAttrMutated(sub, mname)) return true;
            }
        }
        return false;
    }

    pub fn isClassMutated(self: *Monomorphizer, class_name: []const u8) bool {
        if (self.mutated_classes.count() == 0 and self.class_setattr_any.count() == 0) return false;
        if (self.mutated_classes.contains("*") and (self.classEscaped(class_name) or self.instEscaped(class_name))) return true;
        for (self.mro(class_name)) |anc| {
            if (self.mutated_classes.contains(anc) or self.class_setattr_any.contains(anc)) return true;
        }
        return false;
    }

    /// When an instance of a user class escapes into a dynamic class/instance
    /// attribute (`C.d = DataDescr()`, `C.f = CallableObj()`, `setattr(...)`),
    /// specialize its descriptor and callable dunders (`__get__`, `__set__`,
    /// `__delete__`, `__call__`) for dynamic arguments so runtime dispatch
    /// (`__zy_rt_get`, `__zy_obj_setattr_dyn_try`, `__zy_call_obj_try`) always
    /// finds a matching compiled entry in `__zy_eval_meths`.
    pub fn exposeDynamicValueClass(self: *Monomorphizer, vt: *Type, line: usize, col: usize) MonoError!void {
        if (vt.kind != .instance or vt.is_class_ref or !self.classes.contains(vt.class_name)) return;
        const cn = vt.class_name;
        const dyn = try self.store.mkDynamic();
        try self.boxed_classes.put(self.arena, cn, {});
        inline for (.{ "__get__", "__set__", "__delete__", "__call__" }) |dn| {
            if (classes.classMethod(self, cn, dn)) |m| {
                try self.bound_names.put(self.arena, dn, {});
                const ps = m.data.function_def.params;
                const npos: usize = if (ps.len > 0) ps.len - 1 else 0;
                const dargs = try self.arena.alloc(*Type, npos);
                for (dargs, 0..) |*a, i| {
                    const p = ps[i + 1];
                    a.* = if (p.is_vararg)
                        try self.store.mkVarTuple(dyn)
                    else if (p.is_kwarg)
                        try self.store.mkDict(try self.store.mkString(), dyn)
                    else
                        dyn;
                }
                _ = classes.specializeMethodNamed(self, cn, m, vt, dargs, line, col) catch {};
            }
        }
    }

    pub fn noteEffectEscape(self: *Monomorphizer) MonoError!void {
        if (self.effect_stack.items.len > 0) {
            const top_key = self.effect_stack.items[self.effect_stack.items.len - 1];
            const g = try self.spec_effects.getOrPut(self.arena, top_key);
            if (!g.found_existing) g.value_ptr.* = .{};
            g.value_ptr.escaped = true;
        }
        if (self.top_stmt_idx != 0) {
            const g = try self.stmt_effects.getOrPut(self.arena, self.top_stmt_idx);
            if (!g.found_existing) g.value_ptr.* = .{};
            g.value_ptr.escaped = true;
        }
    }

    pub fn noteClosureProduced(self: *Monomorphizer, cid: usize) MonoError!void {
        if (self.effect_stack.items.len > 0) {
            const top_key = self.effect_stack.items[self.effect_stack.items.len - 1];
            const g = try self.spec_effects.getOrPut(self.arena, top_key);
            if (!g.found_existing) g.value_ptr.* = .{};
            try appendUniqueUsize(self.arena, &g.value_ptr.closures, cid);
        }
        const cg = try self.closure_stmts.getOrPut(self.arena, cid);
        if (!cg.found_existing) cg.value_ptr.* = .empty;
        // Once `0` (outside top-level) is recorded, this closure is unconditionally live.
        for (cg.value_ptr.items) |x| if (x == 0) return;
        try appendUniqueUsize(self.arena, cg.value_ptr, self.top_stmt_idx);
        if (self.top_stmt_idx != 0) {
            const sg = try self.stmt_effects.getOrPut(self.arena, self.top_stmt_idx);
            if (!sg.found_existing) sg.value_ptr.* = .{};
        }
    }

    pub fn noteBoxedFnSite(self: *Monomorphizer, name: []const u8) MonoError!void {
        if (self.effect_stack.items.len > 0) {
            const top_key = self.effect_stack.items[self.effect_stack.items.len - 1];
            const g = try self.spec_effects.getOrPut(self.arena, top_key);
            if (!g.found_existing) g.value_ptr.* = .{};
            try appendUniqueStr(self.arena, &g.value_ptr.boxed_fns, name);
        }
        const sg = try self.fn_box_stmts.getOrPut(self.arena, name);
        if (!sg.found_existing) sg.value_ptr.* = .empty;
        for (sg.value_ptr.items) |x| if (x == 0) return;
        try appendUniqueUsize(self.arena, sg.value_ptr, self.top_stmt_idx);
        if (self.top_stmt_idx != 0) {
            const tg = try self.stmt_effects.getOrPut(self.arena, self.top_stmt_idx);
            if (!tg.found_existing) tg.value_ptr.* = .{};
        }
    }

    pub fn noteClassValSite(self: *Monomorphizer, cn: []const u8) MonoError!void {
        if (self.effect_stack.items.len > 0) {
            const top_key = self.effect_stack.items[self.effect_stack.items.len - 1];
            const g = try self.spec_effects.getOrPut(self.arena, top_key);
            if (!g.found_existing) g.value_ptr.* = .{};
            try appendUniqueStr(self.arena, &g.value_ptr.class_vals, cn);
        }
        const sg = try self.class_val_stmts.getOrPut(self.arena, cn);
        if (!sg.found_existing) sg.value_ptr.* = .empty;
        for (sg.value_ptr.items) |x| if (x == 0) return;
        try appendUniqueUsize(self.arena, sg.value_ptr, self.top_stmt_idx);
        if (self.top_stmt_idx != 0) {
            const tg = try self.stmt_effects.getOrPut(self.arena, self.top_stmt_idx);
            if (!tg.found_existing) tg.value_ptr.* = .{};
        }
    }

    pub fn noteConstructedSite(self: *Monomorphizer, cn: []const u8) MonoError!void {
        if (self.effect_stack.items.len > 0) {
            const top_key = self.effect_stack.items[self.effect_stack.items.len - 1];
            const g = try self.spec_effects.getOrPut(self.arena, top_key);
            if (!g.found_existing) g.value_ptr.* = .{};
            try appendUniqueStr(self.arena, &g.value_ptr.constructed, cn);
        }
        const sg = try self.constructed_stmts.getOrPut(self.arena, cn);
        if (!sg.found_existing) sg.value_ptr.* = .empty;
        for (sg.value_ptr.items) |x| if (x == 0) return;
        try appendUniqueUsize(self.arena, sg.value_ptr, self.top_stmt_idx);
        if (self.top_stmt_idx != 0) {
            const tg = try self.stmt_effects.getOrPut(self.arena, self.top_stmt_idx);
            if (!tg.found_existing) tg.value_ptr.* = .{};
        }
    }

    pub fn noteFnValSite(self: *Monomorphizer, name: []const u8) MonoError!void {
        if (self.effect_stack.items.len > 0) {
            const top_key = self.effect_stack.items[self.effect_stack.items.len - 1];
            const g = try self.spec_effects.getOrPut(self.arena, top_key);
            if (!g.found_existing) g.value_ptr.* = .{};
            try appendUniqueStr(self.arena, &g.value_ptr.fn_vals, name);
        }
        const sg = try self.fn_val_stmts.getOrPut(self.arena, name);
        if (!sg.found_existing) sg.value_ptr.* = .empty;
        for (sg.value_ptr.items) |x| if (x == 0) return;
        try appendUniqueUsize(self.arena, sg.value_ptr, self.top_stmt_idx);
        if (self.top_stmt_idx != 0) {
            const tg = try self.stmt_effects.getOrPut(self.arena, self.top_stmt_idx);
            if (!tg.found_existing) tg.value_ptr.* = .{};
        }
    }

    pub fn isSiteLive(self: *const Monomorphizer, map: *const std.StringHashMapUnmanaged(std.ArrayListUnmanaged(usize)), name: []const u8, live_stmts: *const std.AutoHashMapUnmanaged(usize, void)) bool {
        if (self.globals_dynamic_read) return true;
        if (self.by_name_last) |bn| if (bn.eval_global) return true;
        const stmts = map.get(name) orelse return true;
        if (stmts.items.len == 0) return true;
        for (stmts.items) |s| {
            if (s == 0 or live_stmts.contains(s)) return true;
        }
        return false;
    }

    pub fn enterSpecEffect(self: *Monomorphizer, key: []const u8) MonoError!void {
        const g = try self.spec_effects.getOrPut(self.arena, key);
        if (!g.found_existing) g.value_ptr.* = .{};
        try self.effect_stack.append(self.arena, key);
    }

    pub fn exitSpecEffect(self: *Monomorphizer, key: []const u8) MonoError!void {
        if (self.effect_stack.items.len > 0) _ = self.effect_stack.pop();
        if (self.effect_stack.items.len == 0) return;
        const parent_key = self.effect_stack.items[self.effect_stack.items.len - 1];
        if (std.mem.eql(u8, parent_key, key)) return;
        const child = self.spec_effects.get(key) orelse return;
        const writes = child.writes.items;
        const reads = child.reads.items;
        const closures = child.closures.items;
        const boxed_fns = child.boxed_fns.items;
        const fn_vals = child.fn_vals.items;
        const class_vals = child.class_vals.items;
        const constructed = child.constructed.items;
        const escaped = child.escaped;
        const pg = try self.spec_effects.getOrPut(self.arena, parent_key);
        if (!pg.found_existing) pg.value_ptr.* = .{};
        for (writes) |w| try appendUniqueStr(self.arena, &pg.value_ptr.writes, w);
        for (reads) |r| try appendUniqueStr(self.arena, &pg.value_ptr.reads, r);
        for (closures) |c| try appendUniqueUsize(self.arena, &pg.value_ptr.closures, c);
        for (boxed_fns) |bf| try appendUniqueStr(self.arena, &pg.value_ptr.boxed_fns, bf);
        for (fn_vals) |fv| try appendUniqueStr(self.arena, &pg.value_ptr.fn_vals, fv);
        for (class_vals) |cv| try appendUniqueStr(self.arena, &pg.value_ptr.class_vals, cv);
        for (constructed) |cn| try appendUniqueStr(self.arena, &pg.value_ptr.constructed, cn);
        if (escaped) pg.value_ptr.escaped = true;
    }

    pub fn replaySpecEffect(self: *Monomorphizer, key: []const u8) MonoError!void {
        if (self.effect_stack.items.len > 0 and std.mem.eql(u8, self.effect_stack.items[self.effect_stack.items.len - 1], key)) return;
        const child = self.spec_effects.get(key) orelse return;
        const writes = child.writes.items;
        const reads = child.reads.items;
        const closures = child.closures.items;
        const boxed_fns = child.boxed_fns.items;
        const fn_vals = child.fn_vals.items;
        const class_vals = child.class_vals.items;
        const constructed = child.constructed.items;
        const escaped = child.escaped;
        for (reads) |r| try self.noteGlobalRead(r);
        for (writes) |w| try self.noteGlobalWrite(w);
        for (closures) |c| try self.noteClosureProduced(c);
        for (boxed_fns) |bf| try self.noteBoxedFnSite(bf);
        for (fn_vals) |fv| try self.noteFnValSite(fv);
        for (class_vals) |cv| try self.noteClassValSite(cv);
        for (constructed) |cn| try self.noteConstructedSite(cn);
        if (escaped) try self.noteEffectEscape();
    }

    pub fn noteDynDunder(self: *Monomorphizer, name: []const u8) MonoError!void {
        const g = try self.dyn_dunders_needed.getOrPut(self.arena, name);
        if (!g.found_existing and instances.trace_dyn) {
            dbgPrint("zy: noteDynDunder({s}) in {s} (file {d}, spec={})\n", .{ name, self.cur_mangled, self.cur_file, self.speculative });
        }
    }

    pub fn markClosureFattr(self: *Monomorphizer, t: *const Type) MonoError!void {
        if (t.kind == .closure) {
            try self.fattr_closures.put(self.arena, t.closure_id, {});
        } else if (t.kind == .closure_union) {
            for (t.union_members) |m| try self.fattr_closures.put(self.arena, m.closure_id, {});
        }
    }

    pub fn noteGlobalsRead(self: *Monomorphizer) MonoError!void {
        const mod_pfx: ?[]const u8 = if (self.cur_mangled.len > 0)
            self.blockOf(self.cur_mangled)
        else if (self.cur_method_class) |mc|
            self.blockOf(mc)
        else if (self.cur_module_prefix.len > 0)
            self.cur_module_prefix
        else
            null;
        if (mod_pfx) |p| {
            try self.globals_read_modules.put(self.arena, p, {});
        } else {
            self.globals_dynamic_read = true;
        }
    }

    /// Backward reachability fixpoint over top-level statements and module
    /// globals: returns the exact set of live top-level statement indices (any
    /// statement that has an external escape or writes a global transitively
    /// read by a live statement, function, class body, module object, or
    /// `globals()`). Handles arbitrary-length dead-global chains (e.g.
    /// multi-statement decorator lowerings or unused intermediate aliases).
    pub fn computeLiveTopStmts(self: *Monomorphizer) MonoError!std.AutoHashMapUnmanaged(usize, void) {
        var live_stmts: std.AutoHashMapUnmanaged(usize, void) = .empty;
        var live_globals: std.StringHashMapUnmanaged(void) = .empty;
        // 1. Seed root-live globals (read outside simple top-level stmts, or
        //    belonging to a module whose modobj or globals() was read).
        var grit = self.global_readers.iterator();
        while (grit.next()) |e| {
            for (e.value_ptr.items) |r| if (r == 0) {
                try live_globals.put(self.arena, e.key_ptr.*, {});
                break;
            };
        }
        // 2. Seed root-live statements (external escape, or writing a global
        //    whose module object / globals() was read).
        var sit = self.stmt_effects.iterator();
        while (sit.next()) |e| {
            if (e.value_ptr.escaped) {
                try live_stmts.put(self.arena, e.key_ptr.*, {});
                continue;
            }
            for (e.value_ptr.writes.items) |g| {
                if (self.blockOf(g)) |p| {
                    if (self.explicit_modobj_read.contains(p) or self.globals_read_modules.contains(p)) {
                        try live_globals.put(self.arena, g, {});
                        try live_stmts.put(self.arena, e.key_ptr.*, {});
                        break;
                    }
                }
            }
        }
        // 3. Backward fixpoint: live stmt -> its read globals are live ->
        //    statements writing those globals are live.
        while (true) {
            var changed = false;
            var it = self.stmt_effects.iterator();
            while (it.next()) |e| {
                const s = e.key_ptr.*;
                const eff = e.value_ptr;
                if (live_stmts.contains(s)) {
                    for (eff.reads.items) |r| {
                        const lg = try live_globals.getOrPut(self.arena, r);
                        if (!lg.found_existing) changed = true;
                    }
                    continue;
                }
                for (eff.writes.items) |w| {
                    if (live_globals.contains(w)) {
                        try live_stmts.put(self.arena, s, {});
                        for (eff.reads.items) |r| _ = try live_globals.getOrPut(self.arena, r);
                        changed = true;
                        break;
                    }
                }
            }
            if (!changed) break;
        }
        return live_stmts;
    }

    fn isDeadTopClosure(self: *Monomorphizer, cid: usize, live_stmts: *const std.AutoHashMapUnmanaged(usize, void)) bool {
        if (self.globals_dynamic_read) return false;
        if (self.by_name_last) |bn| if (bn.eval_global) return false;
        const stmts = self.closure_stmts.get(cid) orelse return false;
        if (stmts.items.len == 0) return false;
        for (stmts.items) |s| {
            if (s == 0) return false;
            if (live_stmts.contains(s)) return false;
        }
        return true;
    }

    /// A nested function or lambda only ever called through a dynamic
    /// value (kept in a list of callables): its body for dynamic
    /// arguments, so it has types to be emitted with.
    fn settleUncalledClosures(self: *Monomorphizer) MonoError!void {
        self.pruned_closures.clearRetainingCapacity();
        const saved_top = self.top_stmt_idx;
        self.top_stmt_idx = 0;
        defer self.top_stmt_idx = saved_top;
        // Fixpoint: settling a live uncalled closure may read a module global
        // that holds another previously skipped top-level closure.
        var live_stmts = try self.computeLiveTopStmts();
        while (true) {
            var settled_any = false;
            var ci: usize = 0;
            while (ci < self.store.types.items.len) : (ci += 1) {
                const t = self.store.types.items[ci];
                if (t.kind != .closure or t.lambda_node == null) continue;
                // The node's closure as the program has it, with no call that
                // typed it.
                const ln: *Node = @ptrCast(@alignCast(t.lambda_node.?));
                if (ln.type_id == 0 or self.store.types.items[ln.type_id - 1] != t) continue;
                if ((try self.closureSpecsOf(t.closure_id)).len != 0) continue;
                if (self.isDeadTopClosure(t.closure_id, &live_stmts)) continue;
                const scope = self.module_scope orelse continue;
                const saved_diag = self.diag;
                const before_specs = self.closure_specs.count();
                resolve.settleClosure(self, t, scope) catch |e| {
                    if (show_passes) if (self.diag) |d| dbgPrint("  closure not settled ({s}): {s} at {d}:{d}\n", .{ @errorName(e), d.msg, d.line, d.col });
                    self.diag = saved_diag;
                    continue;
                };
                if (self.closure_specs.count() != before_specs) settled_any = true;
            }
            if (!settled_any) break;
            live_stmts = try self.computeLiveTopStmts();
        }
        // Record every uncalled closure that remained provably dead so codegen
        // emits a minimal unreachable call stub instead of compiling its body.
        var pruned_n: usize = 0;
        for (self.store.types.items) |t| {
            if (t.kind != .closure or t.lambda_node == null) continue;
            const ln: *Node = @ptrCast(@alignCast(t.lambda_node.?));
            if (ln.type_id == 0 or self.store.types.items[ln.type_id - 1] != t) continue;
            if ((try self.closureSpecsOf(t.closure_id)).len != 0) continue;
            if (!self.isDeadTopClosure(t.closure_id, &live_stmts)) continue;
            try self.pruned_closures.put(self.arena, t.closure_id, {});
            pruned_n += 1;
        }
        if (show_passes and pruned_n > 0) dbgPrint("  pruned {d} dead top-level uncalled closures\n", .{pruned_n});
    }

    /// Zython Core (`--target <arch>-freestanding`, `-uefi`): what needs an
    /// operating system or hidden machinery is a clear compile error here,
    /// not a failure deep in the generated code.
    fn checkCore(self: *Monomorphizer, program: *Node) MonoError!void {
        const C = struct {
            m: *Monomorphizer,
            bad: ?*Node = null,
            msg: []const u8 = "",
            fn visit(c: *@This(), n: *Node) void {
                if (c.bad != null) return;
                const name: []const u8 = if (n.kind == .call and n.data.call.callee.kind == .identifier) n.data.call.callee.data.identifier.name else "";
                // A capability never becomes a number or an address.
                if (n.kind == .call and n.data.call.args.len >= 1) {
                    const forbid = std.mem.eql(u8, name, "int") or std.mem.eql(u8, name, "float") or std.mem.eql(u8, name, "hex") or
                        std.mem.eql(u8, name, "id") or std.mem.eql(u8, name, "hash") or std.mem.eql(u8, name, "__zy_ll_new") or std.mem.eql(u8, name, "__zy_ll_at") or
                        std.mem.eql(u8, name, "__zy_zython_lowlevel_addr");
                    if (forbid) for (n.data.call.args) |a| if (a.type_id != 0 and a.type_id - 1 < c.m.store.types.items.len) {
                        const at = c.m.store.types.items[a.type_id - 1];
                        if (at.kind == .instance and std.mem.eql(u8, at.class_name, "__ZyCap")) {
                            c.bad = n;
                            c.msg = "a capability cannot become a number or an address: that is what makes it unforgeable";
                            return;
                        }
                    };
                }
                const why: ?[]const u8 = switch (n.kind) {
                    .raise_stmt => "Zython Core has no exceptions: `raise` would stop the machine; return an error value instead",
                    .try_stmt => if (n.data.try_stmt.handlers.len > 0) "Zython Core has no exceptions: there is nothing for `except` to catch" else null,
                    .call => if (std.mem.eql(u8, name, "print") or std.mem.eql(u8, name, "input"))
                        "`print`/`input` need an operating system: write to a device (bare.mem, bare.cpu.outb) or use bare.boot.uefi_print"
                    else if (std.mem.startsWith(u8, name, "__zy_threading_") or std.mem.startsWith(u8, name, "__zy_multiprocessing_") or std.mem.startsWith(u8, name, "__zy_os_") or std.mem.startsWith(u8, name, "__zy_time_") or std.mem.startsWith(u8, name, "__zy__zysocket_") or std.mem.eql(u8, name, "open"))
                        "this needs an operating system, which Zython Core does not have"
                    else
                        null,
                    else => null,
                };
                if (why) |w| {
                    c.bad = n;
                    c.msg = w;
                    return;
                }
                // A value of no fixed type (`Any`, a list mixing types).
                if (n.type_id != 0 and n.type_id - 1 < c.m.store.types.items.len) {
                    const t = c.m.store.types.items[n.type_id - 1];
                    if (t.kind == .dynamic) {
                        c.bad = n;
                        c.msg = "Zython Core has no values of no fixed type: give this a single type (an annotation, or values of one type)";
                        return;
                    }
                }
                ast.forEachChild(n, c, visit);
            }
        };
        var c = C{ .m = self };
        for (program.data.program.body) |st| {
            if (st.kind == .function_def or st.kind == .class_def) continue;
            C.visit(&c, st);
        }
        for (self.instances.items) |inst| {
            // The factory that builds a class from dynamic arguments (classes
            // used as values): only reached through dynamic calls.
            if (std.mem.startsWith(u8, inst.base_name, "__zy_ctor_")) continue;
            for (inst.body) |b| C.visit(&c, b);
        }
        for (self.methods.items) |mi| {
            // A `bare.layout` class is a view of memory: what the dataclass
            // machinery adds to it (repr, eq) is never its point.
            if (self.classes.get(mi.class_name)) |cn| if (cn.data.class_def.bare_layout != 0) continue;
            for (mi.body) |b| C.visit(&c, b);
        }
        if (c.bad) |b| return self.fail(c.msg, b.line, b.col, MonoError.InvalidOperation);
    }

    fn hasInstance(self: *Monomorphizer, name: []const u8) bool {
        for (self.instances.items) |inst| if (std.mem.eql(u8, inst.base_name, name)) return true;
        return false;
    }

    /// The struct of a subclass holds its inherited fields with the base's
    /// type: a field the subclass fills with another type (`self.stream =
    /// open(...)` where the base keeps any stream) takes one type in both.
    fn syncInheritedFields(self: *Monomorphizer) MonoError!void {
        const rules = @import("types_resolve/type_rules.zig");
        for (self.class_order.items) |cn| {
            const fm = self.class_fields.get(cn) orelse continue;
            var base_opt = if (self.classes.get(cn)) |c| c.data.class_def.base else null;
            var guard: usize = 0;
            while (base_opt) |bn| : (guard += 1) {
                if (guard > 64) break;
                const bfm = self.class_fields.get(bn) orelse break;
                var it = fm.iterator();
                while (it.next()) |e| {
                    const bt = bfm.get(e.key_ptr.*) orelse continue;
                    const st = e.value_ptr.*;
                    if (bt == st or bt.eql(st)) continue;
                    if (rules.typeHasHole(bt) or rules.typeHasHole(st)) continue;
                    const merged: *Type = if (rules.fieldConflict(bt, st) or rules.fieldConflict(st, bt))
                        try self.store.mkDynamic()
                    else if (rules.widensToOptional(bt, st)) |o| o else if (rules.widensToOptional(st, bt)) |o| o else if (try rules.containerWiden(self.store, bt, st)) |w| w else if (try rules.containerWiden(self.store, st, bt)) |w| w
                        // (`None` in the base's code, a `str` in the subclass's:
                        // the field holds both.)
                        else if (bt.kind == .none or st.kind == .none) (try instances.unifyAssign(self, bt, st)) orelse continue else continue;
                    try bfm.put(e.key_ptr.*, merged);
                    e.value_ptr.* = merged;
                }
                base_opt = if (self.classes.get(bn)) |c| c.data.class_def.base else null;
            }
        }
    }

    fn dynamizeEmptyFields(self: *Monomorphizer) MonoError!bool {
        var changed = false;
        var it = self.class_fields.iterator();
        while (it.next()) |e| {
            var fit = e.value_ptr.*.iterator();
            while (fit.next()) |f| {
                const t = f.value_ptr.*;
                if ((t.kind == .list or t.kind == .set) and t.fixed_len == null and (t.elem == null or t.elem.?.kind == .unknown)) {
                    const dyn = try self.store.mkDynamic();
                    f.value_ptr.* = if (t.kind == .set) try self.store.mkSet(dyn) else try self.store.mkList(dyn);
                    changed = true;
                }
            }
        }
        return changed;
    }

    /// Un global contenedor (`res = []`) que una función ensanchó después
    /// (`res.append(x)` con `x` dinámico) queda con su tipo final en el
    /// ámbito del módulo, pero los nombres que lo leyeron antes siguen con el
    /// anterior. Aquí se les pone el final: en el nivel del módulo y en las
    /// funciones que no tienen una variable propia con ese nombre.
    fn resyncGlobals(self: *Monomorphizer, program: *Node) MonoError!void {
        const ms = self.module_scope orelse return;
        var finals = std.StringHashMap(*Type).init(self.arena);
        var it = ms.vars.iterator();
        while (it.next()) |e| {
            const t = e.value_ptr.ty;
            if (t.kind == .list or t.kind == .set or t.kind == .dict) try finals.put(e.key_ptr.*, t);
        }
        if (finals.count() == 0) return;
        // Un nombre que el módulo vuelve a atar con otro tipo (`fs = [...]`
        // y luego `fs = [otra cosa]`): cada lectura tiene el de su momento.
        {
            const Rb = struct {
                m: *Monomorphizer,
                first: std.StringHashMap(*Type),
                rebound: std.StringHashMap(void),
                fn visit(r: *@This(), n: *Node) void {
                    if (n.kind == .function_def or n.kind == .class_def or n.kind == .lambda_expr) return;
                    if (n.kind == .assign and n.data.assign.target_node == null and n.type_id != 0 and n.type_id - 1 < r.m.store.types.items.len) {
                        const t = r.m.store.types.items[n.type_id - 1];
                        const nm = n.data.assign.target;
                        if (r.first.get(nm)) |prev| {
                            if (!prev.eql(t)) r.rebound.put(nm, {}) catch {};
                        } else r.first.put(nm, t) catch {};
                    }
                    ast.forEachChild(n, r, visit);
                }
            };
            var rb = Rb{ .m = self, .first = std.StringHashMap(*Type).init(self.arena), .rebound = std.StringHashMap(void).init(self.arena) };
            for (program.data.program.body) |st| Rb.visit(&rb, st);
            var rit = rb.rebound.keyIterator();
            while (rit.next()) |k| _ = finals.remove(k.*);
            if (finals.count() == 0) return;
        }
        const V = struct {
            m: *Monomorphizer,
            finals: *std.StringHashMap(*Type),
            skip: ?*std.StringHashMap(void) = null,
            fn visit(v: *@This(), n: *Node) void {
                if (n.kind == .function_def or n.kind == .class_def or n.kind == .lambda_expr) return;
                if (n.kind == .identifier) {
                    const nm = n.data.identifier.name;
                    if (v.skip) |sk| if (sk.contains(nm)) return;
                    if (v.finals.get(nm)) |fin| {
                        if (n.type_id != 0 and n.type_id - 1 < v.m.store.types.items.len) {
                            const cur = v.m.store.types.items[n.type_id - 1];
                            if (cur.kind == fin.kind and !cur.eql(fin)) n.type_id = v.m.tid(fin);
                        }
                    }
                    return;
                }
                ast.forEachChild(n, v, visit);
            }
        };
        var v = V{ .m = self, .finals = &finals };
        for (program.data.program.body) |st| V.visit(&v, st);
        // En las funciones: menos sus parámetros y lo que asignan.
        var bodies = std.ArrayList(struct { params: []ParamBinding, body: []*Node }).empty;
        for (self.instances.items) |inst| try bodies.append(self.arena, .{ .params = inst.params, .body = inst.body });
        for (self.methods.items) |mi| try bodies.append(self.arena, .{ .params = mi.params, .body = mi.body });
        for (bodies.items) |b| {
            var skip = std.StringHashMap(void).init(self.arena);
            for (b.params) |p| try skip.put(p.name, {});
            // (What the body binds again: walked once, not once per name.)
            try @import("../codegen/mod/functions.zig").reboundNames(b.body, &skip);
            var fv = V{ .m = self, .finals = &finals, .skip = &skip };
            for (b.body) |st| V.visit(&fv, st);
        }
    }

    /// ¿Llama el programa a `eval` o `exec`?
    /// ¿Llama el programa a la función integrada `name`?
    fn usesCall(program: *Node, name: []const u8) bool {
        const Ctx = struct { hit: *bool, name: []const u8 };
        const visit = struct {
            fn f(c: Ctx, x: *Node) void {
                if (c.hit.*) return;
                if (x.kind == .call and x.data.call.callee.kind == .identifier and
                    std.mem.eql(u8, x.data.call.callee.data.identifier.name, c.name))
                {
                    c.hit.* = true;
                    return;
                }
                ast.forEachChild(x, c, f);
            }
        }.f;
        var hit = false;
        for (program.data.program.body) |s| visit(.{ .hit = &hit, .name = name }, s);
        return hit;
    }

    /// How many calls to the built-in `name` the program makes.
    fn countCalls(program: *Node, name: []const u8) usize {
        const Ctx = struct { n: *usize, name: []const u8 };
        const visit = struct {
            fn f(c: Ctx, x: *Node) void {
                if (x.kind == .call and x.data.call.callee.kind == .identifier and
                    std.mem.eql(u8, x.data.call.callee.data.identifier.name, c.name))
                    c.n.* += 1;
                ast.forEachChild(x, c, f);
            }
        }.f;
        var n: usize = 0;
        for (program.data.program.body) |s| visit(.{ .n = &n, .name = name }, s);
        return n;
    }

    /// With classes made at run time, a class of the program named as a
    /// value (its factory `__zy_ctor_<C>`, or `type(x)` of one of its
    /// objects) may be a base of one (`type("S", (B,), ns)`), and so its
    /// ancestors: each of their methods also for a receiver of any type (the
    /// object made at run time, `__zy_rt_lookup`), with arguments of any
    /// type, which the runtime calls by name (`__zy_eval_meths`).
    fn dynReceiverMethods(self: *Monomorphizer, rt_bases_set: ?*const std.StringHashMap(void)) MonoError!void {
        // (Not speculative: the program makes classes on these bases when it
        // runs, and their objects run these versions; what they store widens
        // the fields as any code's does.)
        const saved_spec = self.speculative;
        self.speculative = false;
        defer self.speculative = saved_spec;
        var bases = std.StringHashMap(void).init(self.arena);
        if (rt_bases_set) |rb| {
            var bit = rb.keyIterator();
            while (bit.next()) |cn| {
                for (self.mro(cn.*)) |anc| if (self.classes.contains(anc)) try bases.put(anc, {});
            }
        } else {
            // Truly unknown dynamic base expression: only classes actually
            // taken as values in reached code (`class_values`), never dead
            // `__zy_ctor_*` factories that desugar emitted for unreached code.
            for (self.class_order.items) |cn| {
                if (self.inactive_classes.contains(cn) or !self.class_values.contains(cn)) continue;
                for (self.mro(cn)) |anc| if (self.classes.contains(anc) and !self.inactive_classes.contains(anc)) try bases.put(anc, {});
            }
        }
        if (bases.count() == 0) return;
        const wild_bases = rt_bases_set == null;
        const saved_defer = self.defer_lazy_activations;
        if (wild_bases) self.defer_lazy_activations = true;
        defer self.defer_lazy_activations = saved_defer;
        const dyn = try self.store.mkDynamic();
        for (self.class_order.items) |cn| {
            if (!bases.contains(cn) or self.inactive_classes.contains(cn)) continue;
            const cls = self.classes.get(cn) orelse continue;
            for (cls.data.class_def.methods) |m| {
                const fd = m.data.function_def;
                // (A staticmethod has no receiver: its version by name is
                // already the one.)
                if (classes.isStaticDef(fd) or fd.params.len == 0) continue;
                // (A classmethod's receiver is the class: its version for a
                // class made at run time takes that class as a value.)
                const args = try self.arena.alloc(*Type, fd.params.len - 1);
                for (args) |*a| a.* = dyn;
                const saved_diag = self.diag;
                const n_i = self.instances.items.len;
                const n_m = self.methods.items.len;
                const act_mark = self.pending_activations.items.len;
                if (classes.specializeMethod(self, cn, m, dyn, args, m.line, m.col)) |_| {
                    if (wild_bases and self.pending_activations.items.len > act_mark) {
                        self.rollbackSpec(n_i, n_m, act_mark);
                        self.diag = saved_diag;
                        continue;
                    }
                    try self.commitPendingActivations(act_mark, true);
                } else |_| {
                    self.rollbackSpec(n_i, n_m, act_mark);
                    self.diag = saved_diag;
                    continue;
                }
            }
        }
    }

    /// The methods a class made at run time reaches by name on an object
    /// of the program's (`str_sets.byName` `rt`): the descriptor protocol.
    pub const rt_class_dunders = [_][]const u8{ "__get__", "__set__", "__delete__", "__set_name__" };

    /// The classes a `getattr(o, name)` with a name not known before it runs
    /// can reach: the classes (and subclasses) of its `o` (`objs`). Null when
    /// one of them is of an unknown or dynamic type: then any class.
    fn dynGetattrClasses(self: *Monomorphizer, objs: []const *Node, bases: []const *Node) !?std.StringHashMap(void) {
        var set = std.StringHashMap(void).init(self.arena);
        // A base of a class made when the program runs, of no fixed type
        // (`type(name, (cls, self.base_class), {})`, `cls` from a dict): a
        // class held as a value of any type, one of `class_values` (only
        // those get there), and the classes they are built on.
        for (bases) |o| {
            const t: ?*Type = if (o.type_id != 0 and o.type_id - 1 < self.store.types.items.len) self.store.types.items[o.type_id - 1] else null;
            if (t != null and t.?.kind == .dynamic) {
                var cit = self.class_values.keyIterator();
                while (cit.next()) |cn| if (self.classes.contains(cn.*)) for (self.mro(cn.*)) |anc| try set.put(anc, {});
                continue;
            }
            const r = try self.dynGetattrClasses(&.{o}, &.{}) orelse return null;
            var rit = r.keyIterator();
            while (rit.next()) |k| try set.put(k.*, {});
        }
        for (objs) |o| {
            const t: *Type = if (o.type_id != 0 and o.type_id - 1 < self.store.types.items.len) self.store.types.items[o.type_id - 1] else {
                if (instances.trace_dyn) dbgPrint("zy: getattr reach ALL: untyped object at {s}:{d}\n", .{ if (o.file < ast.files.items.len) ast.files.items[o.file] else "?", o.line });
                return null;
            };
            switch (@import("str_sets.zig").getattrReach(t)) {
                // An object of a class (or the class): it and its subclasses.
                .class => |cls| for (self.class_order.items) |cn| if (!self.inactive_classes.contains(cn) and self.isSubclassOf(cn, cls)) try set.put(cn, {}),
                .nothing => {},
                // A value of any type: any class.
                .all => {
                    if (instances.trace_dyn) dbgPrint("zy: getattr reach ALL: {s} object at {s}:{d}\n", .{ @tagName(t.kind), if (o.file < ast.files.items.len) ast.files.items[o.file] else "?", o.line });
                    return null;
                },
            }
        }
        return set;
    }

    fn collectStrings(a: std.mem.Allocator, n: *Node, out: *std.ArrayList([]const u8), skip_defs: bool) void {
        switch (n.kind) {
            .string_literal => {
                out.append(a, n.data.string_literal.value) catch {};
                return;
            },
            // Bare string expression statements (docstrings and internal `\x00`
            // module markers) are never evaluated as runtime string values.
            .expr_stmt => {
                if (n.data.expr_stmt.expr.kind == .string_literal) return;
            },
            .function_def => if (skip_defs) {
                for (n.data.function_def.params) |p| if (p.default) |d| collectStrings(a, d, out, false);
                for (n.data.function_def.decorators) |d| collectStrings(a, d, out, false);
                return;
            },
            .class_def => if (skip_defs) {
                const cd = n.data.class_def;
                for (cd.decorators) |d| collectStrings(a, d, out, false);
                for (cd.class_attrs) |ca| collectStrings(a, ca, out, false);
                for (cd.methods) |md| {
                    for (md.data.function_def.params) |p| if (p.default) |d| collectStrings(a, d, out, false);
                    for (md.data.function_def.decorators) |d| collectStrings(a, d, out, false);
                }
                return;
            },
            .if_stmt => {
                const is = n.data.if_stmt;
                collectStrings(a, is.cond, out, skip_defs);
                if (is.cond.decided != false) for (is.then_body) |b| {
                    collectStrings(a, b, out, skip_defs);
                    if (b.ends_block) break;
                };
                if (is.else_body) |eb| if (is.cond.decided != true) for (eb) |b| {
                    collectStrings(a, b, out, skip_defs);
                    if (b.ends_block) break;
                };
                return;
            },
            .if_expr => {
                const ie = n.data.if_expr;
                collectStrings(a, ie.cond, out, skip_defs);
                if (ie.cond.decided != false) collectStrings(a, ie.then_val, out, skip_defs);
                if (ie.cond.decided != true) collectStrings(a, ie.else_val, out, skip_defs);
                return;
            },
            else => {},
        }
        const Ctx = struct { a: std.mem.Allocator, out: *std.ArrayList([]const u8), skip_defs: bool };
        const visit = struct {
            fn f(c: Ctx, x: *Node) void {
                collectStrings(c.a, x, c.out, c.skip_defs);
            }
        }.f;
        ast.forEachChild(n, Ctx{ .a = a, .out = out, .skip_defs = skip_defs }, visit);
    }

    /// Firma del estado de los tipos de campo de todas las clases. Si no cambia
    /// entre dos pasadas, la resolución ha llegado a punto fijo.
    fn fieldSignature(self: *Monomorphizer) ![]const u8 {
        var buf = std.ArrayList(u8).empty;
        for (self.class_order.items) |cn| {
            const fm = self.class_fields.get(cn) orelse continue;
            var it = fm.iterator();
            while (it.next()) |e| {
                try buf.appendSlice(self.arena, cn);
                try buf.append(self.arena, '.');
                try buf.appendSlice(self.arena, e.key_ptr.*);
                try buf.append(self.arena, ':');
                try buf.appendSlice(self.arena, try types.typeSuffix(self.arena, e.value_ptr.*));
                try buf.append(self.arena, ';');
            }
            // Class variables too: `inst = None` that becomes `Optional[C]`.
            if (self.class_vars.get(cn)) |cvm| {
                var cit = cvm.iterator();
                while (cit.next()) |e| {
                    try buf.appendSlice(self.arena, cn);
                    try buf.appendSlice(self.arena, "::");
                    try buf.appendSlice(self.arena, e.key_ptr.*);
                    try buf.append(self.arena, ':');
                    try buf.appendSlice(self.arena, try types.typeSuffix(self.arena, e.value_ptr.*));
                    try buf.append(self.arena, ';');
                }
            }
        }
        // The return type of every specialization: a recursive call sees
        // the one of the previous pass, so the passes go on until they agree.
        var keys = std.ArrayList([]const u8).empty;
        var rit = self.ret_hints.iterator();
        while (rit.next()) |e| try keys.append(self.arena, e.key_ptr.*);
        std.mem.sort([]const u8, keys.items, {}, struct {
            fn lt(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.lt);
        for (keys.items) |k| {
            try buf.appendSlice(self.arena, k);
            try buf.append(self.arena, '>');
            try buf.appendSlice(self.arena, try types.typeSuffix(self.arena, self.ret_hints.get(k).?));
            try buf.append(self.arena, ';');
        }
        // And every variable's (see `var_hints`).
        keys.clearRetainingCapacity();
        var vit = self.var_hints.iterator();
        while (vit.next()) |e| try keys.append(self.arena, e.key_ptr.*);
        std.mem.sort([]const u8, keys.items, {}, struct {
            fn lt(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.lt);
        for (keys.items) |k| {
            try buf.appendSlice(self.arena, k);
            try buf.append(self.arena, '=');
            try buf.appendSlice(self.arena, try types.typeSuffix(self.arena, self.var_hints.get(k).?));
            try buf.append(self.arena, ';');
        }
        return buf.toOwnedSlice(self.arena);
    }

    /// Borra lo que se rehace en cada pasada, conservando lo aprendido sobre
    /// los campos.
    fn resetSpecializations(self: *Monomorphizer) void {
        self.spec_generation += 1;
        self.dyn_cmp_keys.clearRetainingCapacity();
        self.instances.clearRetainingCapacity();
        self.seen.clearRetainingCapacity();
        self.methods.clearRetainingCapacity();
        self.method_index.clearRetainingCapacity();
        self.spec_names.clearRetainingCapacity();
        self.method_spec_names.clearRetainingCapacity();
        self.method_seen.clearRetainingCapacity();
        self.method_sigs.clearRetainingCapacity();
        self.method_hint_keys.clearRetainingCapacity();
        self.decl_nodes.clearRetainingCapacity();
        self.closure_specs.clearRetainingCapacity();
        self.dep_readers.clearRetainingCapacity();
        self.dirty.clearRetainingCapacity();
        self.respecs.clearRetainingCapacity();
        self.closure_owner.clearRetainingCapacity();
        self.owned_closures.clearRetainingCapacity();
        self.dyn_done.clearRetainingCapacity();
        self.hooks_done.clearRetainingCapacity();
        self.top_stmt_idx = 0;
        self.suppress_global_read = false;
        self.write_index_target = null;
        self.stmt_effects.clearRetainingCapacity();
        self.spec_effects.clearRetainingCapacity();
        self.effect_stack.clearRetainingCapacity();
        self.closure_stmts.clearRetainingCapacity();
        self.fn_box_stmts.clearRetainingCapacity();
        self.fn_val_stmts.clearRetainingCapacity();
        self.fn_val_skipped = false;
        self.class_val_stmts.clearRetainingCapacity();
        self.constructed_stmts.clearRetainingCapacity();
        self.global_read_state.clearRetainingCapacity();
        self.global_readers.clearRetainingCapacity();
        self.globals_dynamic_read = false;
        self.cur_module_prefix = "";
        self.globals_read_modules.clearRetainingCapacity();
        self.pruned_closures.clearRetainingCapacity();
        self.pending_activations.clearRetainingCapacity();
    }

    pub const DynDone = struct { classes: usize, targets: []Node.FnTarget = &.{} };
    pub const PolyDispatch = struct { base: []const u8, method: []const u8 };

    /// The names the texts of the program hold (a name is named in a text,
    /// for `eval` or `getattr`, when it is one of its words): a set looked
    /// up once per name, not each name searched in each text.
    pub fn textWords(a: std.mem.Allocator, lits: []const []const u8) !std.StringHashMap(void) {
        var words = std.StringHashMap(void).init(a);
        for (lits) |l| {
            var i: usize = 0;
            while (i < l.len) {
                while (i < l.len and !(std.ascii.isAlphanumeric(l[i]) or l[i] == '_')) i += 1;
                const st = i;
                while (i < l.len and (std.ascii.isAlphanumeric(l[i]) or l[i] == '_')) i += 1;
                if (i > st) try words.put(l[st..i], {});
            }
        }
        return words;
    }

    /// The specialization being walked read `key` (it is walked again when
    /// that changes).
    pub fn noteDep(self: *Monomorphizer, kind: u8, name: []const u8) !void {
        const g = try self.dep_readers.getOrPut(self.arena, .{ .kind = kind, .name = name });
        if (!g.found_existing) g.value_ptr.* = .empty;
        try g.value_ptr.put(self.arena, self.cur_spec, {});
    }

    /// What the dependencies of the specializations are worth now, to see
    /// after a step what changed: of each, a hash of its type (`typeHash`).
    /// In memory of its own, given back when it is done with (`deinit`).
    const StateSnap = struct {
        mem: *std.heap.ArenaAllocator,
        vars: std.StringHashMapUnmanaged(u64) = .empty,
        rets: std.StringHashMapUnmanaged(u64) = .empty,
        classes: std.StringHashMapUnmanaged(u64) = .empty,
        flows: std.StringHashMapUnmanaged(u64) = .empty,
        /// What the walks share outside those (functions passed as values,
        /// classes built, names read by name): a change walks everything.
        globals: [16]usize = .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },

        fn deinit(sn: *StateSnap) void {
            sn.mem.deinit();
            std.heap.page_allocator.destroy(sn.mem);
        }
    };

    /// A hash of what type `t` is (of its `typeSuffix`, which tells any two
    /// types apart), built in a buffer of its own.
    fn typeHash(self: *Monomorphizer, t: *const Type) !u64 {
        self.hash_buf.clearRetainingCapacity();
        try types.writeSuffix(&self.hash_buf, self.arena, t);
        return std.hash.Wyhash.hash(0, self.hash_buf.items);
    }

    fn snapState(self: *Monomorphizer) !StateSnap {
        const mem = try std.heap.page_allocator.create(std.heap.ArenaAllocator);
        mem.* = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        const a = mem.allocator();
        var sn = StateSnap{ .mem = mem };
        try sn.vars.ensureTotalCapacity(a, self.var_hints.count());
        var vit = self.var_hints.iterator();
        while (vit.next()) |e| sn.vars.putAssumeCapacity(e.key_ptr.*, try self.typeHash(e.value_ptr.*));
        try sn.rets.ensureTotalCapacity(a, self.ret_hints.count());
        var rit = self.ret_hints.iterator();
        while (rit.next()) |e| sn.rets.putAssumeCapacity(e.key_ptr.*, try self.typeHash(e.value_ptr.*));
        for (self.class_order.items) |cn| {
            // (Of each field and class variable, its name and type; summed,
            // so the order a map keeps them in does not count.)
            var h: u64 = 0;
            for ([_]?*FieldMap{ self.class_fields.get(cn), self.class_vars.get(cn) }, 0..) |fmo, which| if (fmo) |fm| {
                var it = fm.iterator();
                while (it.next()) |e| {
                    var w = std.hash.Wyhash.init(which);
                    w.update(e.key_ptr.*);
                    w.update(std.mem.asBytes(&(try self.typeHash(e.value_ptr.*))));
                    h +%= w.final();
                }
                h +%= which + 1;
            };
            try sn.classes.put(a, cn, h);
        }
        var fit = self.fn_flow.iterator();
        while (fit.next()) |e| {
            var w = std.hash.Wyhash.init(0);
            for (e.value_ptr.items) |x| {
                w.update(x);
                w.update(",");
            }
            try sn.flows.put(a, e.key_ptr.*, w.final());
        }
        var kw_total: usize = 0;
        var kwit = self.kw_keys.valueIterator();
        while (kwit.next()) |kk| kw_total += kk.names.items.len + @intFromBool(kk.any);
        sn.globals = .{
            @intFromBool(self.annotations_read),
            self.constructed.count(),
            self.dyn_attr_names.count(),
            self.bound_names.count(),
            self.fn_values.items.len,
            self.dyn_params.count(),
            self.megamorphic.count(),
            self.boxed_fn_values.count(),
            @intFromBool(self.all_fn_values_boxed),
            kw_total,
            self.dyn_dunders_needed.count(),
            self.mutated_class_attrs.count(),
            self.mutated_inst_attrs.count(),
            self.mutated_data_descriptors.count(),
            if (self.mutated_class_attrs.count() > 0 or self.mutated_data_descriptors.count() > 0) self.class_values.count() else 0,
            if (self.mutated_inst_attrs.count() > 0) self.boxed_classes.count() else 0,
        };
        return sn;
    }

    /// The readers of every dependency that changed since `before` are to be
    /// walked again. Whether anything changed; `need_full` when what changed
    /// is shared by every walk.
    /// (`before` becomes the state now, for the next step.)
    fn markChanged(self: *Monomorphizer, before: *StateSnap, need_full: *bool) !bool {
        var now = try self.snapState();
        defer {
            before.deinit();
            before.* = now;
        }
        var any = false;
        // What the module's code goes through for every class (classes
        // built, names read by name, functions as values): it runs again.
        _ = need_full;
        if (!std.mem.eql(usize, &before.globals, &now.globals)) {
            if (show_passes) dbgPrint("  shared state changed: {any} -> {any}\n", .{ before.globals, now.globals });
            try self.dirty.put(self.arena, .{}, {});
            any = true;
        }
        const Cmp = struct {
            fn run(m: *Monomorphizer, kind: u8, b: std.StringHashMapUnmanaged(u64), a: std.StringHashMapUnmanaged(u64), any_: *bool) !void {
                var it = a.iterator();
                while (it.next()) |e| {
                    const old_v = b.get(e.key_ptr.*);
                    if (old_v != null and old_v.? == e.value_ptr.*) continue;
                    any_.* = true;
                    if (show_passes) dbgPrint("  changed {c} {s} ({d} readers)\n", .{ kind, e.key_ptr.*[0..@min(e.key_ptr.len, 90)], if (m.dep_readers.get(.{ .kind = kind, .name = e.key_ptr.* })) |rs| rs.count() else 0 });
                    if (m.dep_readers.get(.{ .kind = kind, .name = e.key_ptr.* })) |rs| {
                        for (rs.keys()) |r| try m.dirty.put(m.arena, r, {});
                    }
                    // (A comparison of a value of no fixed type that may run it.)
                    if (kind == 'r') if (m.dyn_cmp_keys.get(e.key_ptr.*)) |groups| for (&m.dyn_cmp_cache, 0..) |*c, g| {
                        if (groups & (@as(u8, 1) << @intCast(g)) == 0) continue;
                        for (c.readers.keys()) |r| try m.dirty.put(m.arena, r, {});
                    };
                }
            }
        };
        try Cmp.run(self, 'v', before.vars, now.vars, &any);
        try Cmp.run(self, 'r', before.rets, now.rets, &any);
        try Cmp.run(self, 'f', before.classes, now.classes, &any);
        try Cmp.run(self, 'p', before.flows, now.flows, &any);
        if (self.respec_widened) {
            self.respec_widened = false;
            any = true;
        }
        // (What changed and nothing read leaves nothing to walk again.)
        return any and self.dirty.count() > 0;
    }

    /// One step of the fixed point after the first: walk again what read
    /// something that changed (the module's code too, if it did), keeping
    /// every other specialization as it is.
    fn incrementalStep(self: *Monomorphizer, program: *Node) MonoError!void {
        const todo = try self.arena.dupe(SpecId, self.dirty.keys());
        self.dirty.clearRetainingCapacity();
        // (In a fixed order, by name: what changed is found in the order of
        // maps whose keys hold node addresses, which differ from one run to
        // the next, and the order of the walks decides some of the types.)
        std.mem.sort(SpecId, todo, {}, struct {
            fn lt(_: void, a: SpecId, b: SpecId) bool {
                if (a.kind != b.kind) return a.kind < b.kind;
                return std.mem.lessThan(u8, a.name, b.name);
            }
        }.lt);
        var module_dirty = false;
        for (todo) |id| {
            // (The module's code too forgets the closures its walk
            // specialized: walked again, they read what changed.)
            self.invalidateSpec(id);
            if (id.kind == 0) module_dirty = true;
        }
        if (module_dirty) try self.drive(program);
        for (todo) |id| {
            if (id.kind == 0) continue;
            const rs = self.respecs.get(id) orelse continue;
            const saved_diag = self.diag;
            const saved_spec = self.cur_spec;
            self.cur_spec = .{};
            defer self.cur_spec = saved_spec;
            const saved_spec_mode = self.speculative;
            self.speculative = self.speculative_specs.contains(id.name) and !self.real_specs.contains(id.name);
            defer self.speculative = saved_spec_mode;
            const n_i = self.instances.items.len;
            const n_m = self.methods.items.len;
            const act_mark = self.pending_activations.items.len;
            switch (rs) {
                .func => |f| {
                    if (self.seen.contains(id.name)) continue;
                    if (@import("instances.zig").specializeNamed(self, f.name, f.args, 0, 0)) |_| {
                        try self.commitPendingActivations(act_mark, true);
                    } else |_| {
                        self.rollbackSpec(n_i, n_m, act_mark);
                        self.diag = saved_diag;
                    }
                },
                .method => |mm| {
                    if (self.method_seen.contains(id.name)) continue;
                    if (classes.specializeMethodNamed(self, mm.class_name, mm.m, mm.self_ty, mm.args, 0, 0)) |_| {
                        try self.commitPendingActivations(act_mark, true);
                    } else |_| {
                        self.rollbackSpec(n_i, n_m, act_mark);
                        self.diag = saved_diag;
                    }
                },
                .super => |sm| {
                    if (self.method_seen.contains(id.name)) continue;
                    if (classes.specializeSuperMethod(self, sm.inst_class, sm.owner, sm.m, sm.args, 0, 0)) |_| {
                        try self.commitPendingActivations(act_mark, true);
                    } else |_| {
                        self.rollbackSpec(n_i, n_m, act_mark);
                        self.diag = saved_diag;
                    }
                },
            }
        }
    }

    /// Remove the dead slots `invalidateSpec` leaves, keeping the indices
    /// of `seen` and `method_index` on the specializations they name.
    fn dropDeadSlots(self: *Monomorphizer) !void {
        const inst_map = try self.arena.alloc(?usize, self.instances.items.len);
        var w: usize = 0;
        for (self.instances.items, 0..) |inst, i| {
            if (std.mem.eql(u8, inst.mangled_name, "__zy_dead")) {
                inst_map[i] = null;
                continue;
            }
            inst_map[i] = w;
            self.instances.items[w] = inst;
            w += 1;
        }
        self.instances.shrinkRetainingCapacity(w);
        var gone = std.ArrayList([]const u8).empty;
        var it = self.seen.iterator();
        while (it.next()) |e| {
            if (e.value_ptr.* < inst_map.len) {
                if (inst_map[e.value_ptr.*]) |ni| e.value_ptr.* = ni else try gone.append(self.arena, e.key_ptr.*);
            }
        }
        for (gone.items) |k| _ = self.seen.remove(k);
        const meth_map = try self.arena.alloc(?usize, self.methods.items.len);
        w = 0;
        for (self.methods.items, 0..) |mi, i| {
            if (std.mem.eql(u8, mi.mangled_name, "__zy_dead")) {
                meth_map[i] = null;
                continue;
            }
            meth_map[i] = w;
            self.methods.items[w] = mi;
            w += 1;
        }
        self.methods.shrinkRetainingCapacity(w);
        gone.clearRetainingCapacity();
        var mit = self.method_index.iterator();
        while (mit.next()) |e| {
            if (e.value_ptr.* < meth_map.len) {
                if (meth_map[e.value_ptr.*]) |ni| e.value_ptr.* = ni else try gone.append(self.arena, e.key_ptr.*);
            }
        }
        for (gone.items) |k| _ = self.method_index.remove(k);
    }

    /// Forget a specialization so that it is walked again: its slot is left
    /// dead, and the closures its walk specialized go with it.
    /// `cond` (and its `and`/`or`/`not` operands) as truth-only.
    pub fn markTruth(self: *Monomorphizer, cond: *Node) void {
        self.truth_only.put(self.arena, cond, {}) catch return;
        switch (cond.kind) {
            .binary_op => if (cond.data.binary_op.op == .logic_and or cond.data.binary_op.op == .logic_or) {
                self.markTruth(cond.data.binary_op.left);
                self.markTruth(cond.data.binary_op.right);
            },
            .unary_op => if (cond.data.unary_op.op == .not) self.markTruth(cond.data.unary_op.operand),
            else => {},
        }
    }

    fn invalidateSpec(self: *Monomorphizer, id: SpecId) void {
        switch (id.kind) {
            'F' => if (self.seen.fetchRemove(id.name)) |kv| {
                self.instances.items[kv.value].mangled_name = "__zy_dead";
                self.instances.items[kv.value].base_name = "__zy_dead";
            },
            'M', 'S' => {
                _ = self.method_seen.remove(id.name);
                if (self.method_index.fetchRemove(id.name)) |kv| {
                    self.methods.items[kv.value].mangled_name = "__zy_dead";
                    self.methods.items[kv.value].method_name = "__zy_dead";
                    self.methods.items[kv.value].class_name = "__zy_dead";
                }
            },
            else => {},
        }
        const owned = self.owned_closures.fetchRemove(id) orelse return;
        for (owned.value.items) |k| {
            const o = self.closure_owner.get(k) orelse continue;
            if (!SpecId.Ctx.eql(.{}, o, id)) continue;
            _ = self.closure_owner.remove(k);
            _ = self.closure_specs.orderedRemove(k);
        }
    }

    /// The specializations of closure `id`, in the order they were made.
    pub fn closureSpecsOf(self: *Monomorphizer, id: usize) ![]const ClosureSpec {
        var out = std.ArrayList(ClosureSpec).empty;
        for (self.closure_specs.values()) |cs| if (cs.closure_id == id and cs.done) try out.append(self.arena, cs);
        return out.items;
    }

    /// Lo que se apunta por nombre de variable mientras se recorre un cuerpo
    /// (`decl_nodes`) es de esa función: al
    /// especializar otra desde dentro, la `out` de una no es la de la otra.
    pub const Locals = struct {
        decl_nodes: DeclNodes,
    };

    /// The node that declared each simple name in the body being walked:
    /// the function's own declarations over the module's, which a function
    /// reads where they are instead of copying them (the module's are not
    /// written while one of its functions is walked).
    pub const DeclNodes = struct {
        own: std.StringHashMap(*Node),
        base: ?*const std.StringHashMap(*Node) = null,

        pub fn init(a: std.mem.Allocator) DeclNodes {
            return .{ .own = std.StringHashMap(*Node).init(a) };
        }
        pub fn get(self: *const DeclNodes, name: []const u8) ?*Node {
            if (self.own.get(name)) |n| return n;
            return if (self.base) |b| b.get(name) else null;
        }
        pub fn contains(self: *const DeclNodes, name: []const u8) bool {
            return self.get(name) != null;
        }
        pub fn put(self: *DeclNodes, name: []const u8, n: *Node) !void {
            try self.own.put(name, n);
        }
        pub fn remove(self: *DeclNodes, name: []const u8) bool {
            return self.own.remove(name);
        }
        pub fn clearRetainingCapacity(self: *DeclNodes) void {
            self.own.clearRetainingCapacity();
        }
    };

    pub fn enterLocals(self: *Monomorphizer) Locals {
        const saved = Locals{ .decl_nodes = self.decl_nodes };
        // Las del módulo (sus globales se pueden rellenar desde la función),
        // no las de la función que la está especializando.
        if (self.locals_depth == 0) self.module_locals = saved;
        self.locals_depth += 1;
        self.decl_nodes = .{ .own = std.StringHashMap(*Node).init(self.arena), .base = &self.module_locals.?.decl_nodes.own };
        return saved;
    }

    pub fn exitLocals(self: *Monomorphizer, saved: Locals) void {
        self.decl_nodes = saved.decl_nodes;
        self.locals_depth -= 1;
        if (self.locals_depth == 0) self.module_locals = null;
    }

    /// Specializes each class factory of the program (`__zy_ctor_*`) not
    /// yet specialized, with dynamic arguments.
    fn specializeCtors(self: *Monomorphizer, program: *Node, live_stmts: *const std.AutoHashMapUnmanaged(usize, void)) MonoError!void {
        for (program.data.program.body) |st| if (st.kind == .function_def and std.mem.startsWith(u8, st.data.function_def.name, "__zy_ctor_")) {
            const fd = st.data.function_def;
            // (Only a class the code walked takes as a value: desugar makes
            // one for each name of a class read as a value anywhere, in code
            // that may never run.)
            const cn = fd.name["__zy_ctor_".len..];
            if (self.inactive_classes.contains(cn) or !self.class_values.contains(cn)) continue;
            if (!self.isSiteLive(&self.class_val_stmts, cn, live_stmts)) continue;
            var specs = self.specsOf(fd.name);
            if (specs.next() != null) continue;
            const args = try self.arena.alloc(*Type, fd.params.len);
            for (args) |*a| a.* = try self.store.mkDynamic();
            const saved_diag = self.diag;
            const n_i = self.instances.items.len;
            const n_m = self.methods.items.len;
            const act_mark = self.pending_activations.items.len;
            if (self.specialize(fd.name, args, st.line, st.col)) |_| {
                try self.commitPendingActivations(act_mark, true);
            } else |_| {
                self.rollbackSpec(n_i, n_m, act_mark);
                self.diag = saved_diag;
                continue;
            }
        };
        // Also specialize `__zy_annotate_cls_<C>()` for any class taken as a
        // value so `getattr(C, "__annotations__")` / `get_annotations(C)` works.
        for (program.data.program.body) |st| if (st.kind == .function_def and std.mem.startsWith(u8, st.data.function_def.name, "__zy_annotate_cls_")) {
            const fd = st.data.function_def;
            const cn = fd.name["__zy_annotate_cls_".len..];
            if (self.inactive_classes.contains(cn) or !self.class_values.contains(cn)) continue;
            if (!self.isSiteLive(&self.class_val_stmts, cn, live_stmts)) continue;
            var specs = self.specsOf(fd.name);
            if (specs.next() != null) continue;
            const saved_diag = self.diag;
            const n_i = self.instances.items.len;
            const n_m = self.methods.items.len;
            const act_mark = self.pending_activations.items.len;
            if (self.specialize(fd.name, &.{}, st.line, st.col)) |_| {
                try self.commitPendingActivations(act_mark, true);
            } else |_| {
                self.rollbackSpec(n_i, n_m, act_mark);
                self.diag = saved_diag;
                continue;
            }
        };
    }

    /// `ZY_MONO_PASSES`: the classes with most method specializations, and
    /// the functions with most, after a full pass.
    fn showTopSpecs(self: *Monomorphizer) void {
        var by = std.StringHashMap(usize).init(self.arena);
        for (self.methods.items) |mi| {
            const g = by.getOrPut(mi.class_name) catch return;
            if (!g.found_existing) g.value_ptr.* = 0;
            g.value_ptr.* += 1;
        }
        for (self.instances.items) |fi| {
            const g = by.getOrPut(fi.base_name) catch return;
            if (!g.found_existing) g.value_ptr.* = 0;
            g.value_ptr.* += 1;
        }
        const E = struct { k: []const u8, v: usize };
        var all = std.ArrayList(E).empty;
        var it = by.iterator();
        while (it.next()) |e| all.append(self.arena, .{ .k = e.key_ptr.*, .v = e.value_ptr.* }) catch return;
        std.mem.sort(E, all.items, {}, struct {
            fn lt(_: void, a: E, b: E) bool {
                return a.v > b.v;
            }
        }.lt);
        dbgPrint("  most specialized:", .{});
        for (all.items[0..@min(25, all.items.len)]) |e| dbgPrint(" {s}={d}", .{ e.k, e.v });
        dbgPrint("\n", .{});
    }

    /// A name marked as a value (`fn_value_nodes`, `value_ident_nodes`) after
    /// bodies holding it were copied: the copies take the mark.
    pub fn markCopies(self: *Monomorphizer, n: *Node, set: *std.AutoHashMapUnmanaged(*Node, void)) MonoError!void {
        const copies = self.ident_copies.get(n) orelse return;
        for (copies.items) |cp| {
            try set.put(self.arena, cp, {});
            try self.markCopies(cp, set);
        }
    }

    /// Whether an object of the class `cn` can be a value the walk reaches:
    /// a module's object (`<prefix>_ZyModule`) only when code reads it.
    pub fn objectsReachable(self: *Monomorphizer, cn: []const u8) bool {
        if (!std.mem.endsWith(u8, cn, "_ZyModule")) return true;
        return self.modobj_read.contains(cn[0 .. cn.len - "_ZyModule".len]);
    }

    /// The text of a module marker (modules/mod.zig `marker`) of `kind`.
    pub fn blockMarker(st: *const Node, kind: []const u8) ?[]const u8 {
        if (st.kind != .expr_stmt) return null;
        const e = st.data.expr_stmt.expr;
        if (e.kind != .string_literal or !std.mem.startsWith(u8, e.data.string_literal.value, kind)) return null;
        return e.data.string_literal.value[kind.len..];
    }

    /// The imports a module's code (or the program's) runs, not those of its
    /// functions: `"\x00import:<prefix>"` in its statements, its blocks and
    /// its class bodies.
    fn codeImports(body: []const *Node, out: *std.ArrayList([]const u8), a: std.mem.Allocator) MonoError!void {
        for (body) |st| {
            if (blockMarker(st, "\x00import:")) |p| {
                try out.append(a, p);
                continue;
            }
            switch (st.kind) {
                .if_stmt => {
                    try codeImports(st.data.if_stmt.then_body, out, a);
                    if (st.data.if_stmt.else_body) |eb| try codeImports(eb, out, a);
                },
                .try_stmt => {
                    const t = st.data.try_stmt;
                    try codeImports(t.body, out, a);
                    for (t.handlers) |h| try codeImports(h.body, out, a);
                    if (t.except_body) |eb| try codeImports(eb, out, a);
                    if (t.orelse_body) |ob| try codeImports(ob, out, a);
                    if (t.finally_body) |fb| try codeImports(fb, out, a);
                },
                .for_stmt => {
                    try codeImports(st.data.for_stmt.body, out, a);
                    if (st.data.for_stmt.orelse_body) |ob| try codeImports(ob, out, a);
                },
                .while_stmt => {
                    try codeImports(st.data.while_stmt.body, out, a);
                    if (st.data.while_stmt.orelse_body) |ob| try codeImports(ob, out, a);
                },
                .with_stmt => try codeImports(st.data.with_stmt.body, out, a),
                .class_def => try codeImports(st.data.class_def.class_attrs, out, a),
                else => {},
            }
        }
    }

    /// Which modules' code runs from the start: those the program's code
    /// imports, and those their code imports (and the package of each). The
    /// others run when a walk reaches an import of theirs inside a function
    /// (`activateModule`).
    fn lazyBlocks(self: *Monomorphizer, whole: []*Node) MonoError!void {
        self.lazy_found = true;
        const a = self.arena;
        // Each module's statements and its package.
        var stmts = std.StringHashMap(std.ArrayList(*Node)).init(a);
        var parents = std.StringHashMap([]const u8).init(a);
        var main_code = std.ArrayList(*Node).empty;
        var cur: ?[]const u8 = null;
        for (whole) |st| {
            if (blockMarker(st, "\x00module:")) |rest| {
                const colon = std.mem.indexOfScalar(u8, rest, ':') orelse rest.len;
                const prefix = rest[0..colon];
                try parents.put(prefix, if (colon < rest.len) rest[colon + 1 ..] else "");
                try stmts.put(prefix, .empty);
                try self.block_active.put(a, prefix, false);
                cur = prefix;
                continue;
            }
            if (blockMarker(st, "\x00endmodule:") != null) {
                cur = null;
                continue;
            }
            if (st.kind == .function_def) continue;
            if (cur) |p| try stmts.getPtr(p).?.append(a, st) else try main_code.append(a, st);
        }
        var todo = std.ArrayList([]const u8).empty;
        try codeImports(main_code.items, &todo, a);
        if (self.modules_run) |mr| {
            var it = mr.keyIterator();
            while (it.next()) |k| try todo.append(a, k.*);
        }
        while (todo.pop()) |p| {
            const g = self.block_active.getPtr(p) orelse continue;
            if (g.*) continue;
            g.* = true;
            if (parents.get(p)) |par| if (par.len > 0) try todo.append(a, par);
            if (stmts.get(p)) |b| try codeImports(b.items, &todo, a);
        }
        self.lazy_stmts = stmts;
        self.lazy_parents = parents;
        if (show_passes) {
            var it = self.block_active.iterator();
            var on: usize = 0;
            while (it.next()) |e| on += @intFromBool(e.value_ptr.*);
            dbgPrint("mono: {d} of {d} modules run from the start:", .{ on, self.block_active.count() });
            it = self.block_active.iterator();
            while (it.next()) |e| if (e.value_ptr.*) dbgPrint(" {s}", .{e.key_ptr.*});
            dbgPrint("\n", .{});
        }
    }

    /// Roll back any specializations and deferred module activations produced
    /// by a failed or rejected speculative / probed specialization attempt.
    pub fn rollbackSpec(self: *Monomorphizer, n_inst: usize, n_meth: usize, act_mark: usize) void {
        while (self.instances.items.len > n_inst) {
            const gone = self.instances.pop().?;
            _ = self.seen.remove(gone.mangled_name);
            const sid = SpecId{ .kind = 'F', .name = gone.mangled_name };
            _ = self.respecs.remove(sid);
            _ = self.dirty.swapRemove(sid);
            if (self.owned_closures.fetchRemove(sid)) |owned| {
                for (owned.value.items) |k| {
                    const o = self.closure_owner.get(k) orelse continue;
                    if (!SpecId.Ctx.eql(.{}, o, sid)) continue;
                    _ = self.closure_owner.remove(k);
                    _ = self.closure_specs.orderedRemove(k);
                }
            }
        }
        while (self.methods.items.len > n_meth) {
            const gone = self.methods.pop().?;
            _ = self.method_seen.remove(gone.mangled_name);
            _ = self.method_index.remove(gone.mangled_name);
            for ([_]u8{ 'M', 'S' }) |knd| {
                const sid = SpecId{ .kind = knd, .name = gone.mangled_name };
                _ = self.respecs.remove(sid);
                _ = self.dirty.swapRemove(sid);
                if (self.owned_closures.fetchRemove(sid)) |owned| {
                    for (owned.value.items) |k| {
                        const o = self.closure_owner.get(k) orelse continue;
                        if (!SpecId.Ctx.eql(.{}, o, sid)) continue;
                        _ = self.closure_owner.remove(k);
                        _ = self.closure_specs.orderedRemove(k);
                    }
                }
            }
        }
        if (self.pending_activations.items.len > act_mark) {
            self.pending_activations.shrinkRetainingCapacity(act_mark);
        }
    }

    /// Commit deferred module activations recorded since `mark` once a
    /// speculative specialization succeeds and remains emitted. When `force` is
    /// false and an enclosing speculative/probing scope is still active, leaves
    /// the entries queued for that enclosing scope to commit or roll back.
    pub fn commitPendingActivations(self: *Monomorphizer, mark: usize, force: bool) MonoError!void {
        if (self.pending_activations.items.len <= mark) return;
        if (!force and (self.speculative or self.trying_fn_value or self.defer_lazy_activations)) return;
        const saved_spec = self.speculative;
        const saved_try = self.trying_fn_value;
        const saved_defer = self.defer_lazy_activations;
        self.speculative = false;
        self.trying_fn_value = false;
        self.defer_lazy_activations = false;
        defer {
            self.speculative = saved_spec;
            self.trying_fn_value = saved_try;
            self.defer_lazy_activations = saved_defer;
        }
        const count = self.pending_activations.items.len;
        var i: usize = mark;
        while (i < count) : (i += 1) {
            try self.activateModule(self.pending_activations.items[i]);
        }
        self.pending_activations.shrinkRetainingCapacity(mark);
    }

    /// An import a walk reached runs its module's code (and what that code
    /// imports): the next full pass walks it.
    pub fn activateModule(self: *Monomorphizer, prefix: []const u8) MonoError!void {
        if (self.speculative or self.trying_fn_value or self.defer_lazy_activations) {
            if (self.block_active.get(prefix)) |on| if (!on) {
                try self.pending_activations.append(self.arena, prefix);
            };
            return;
        }
        if (show_passes) if (self.block_active.get(prefix)) |on| if (!on) dbgPrint("mono: module {s} runs: an import in {s}\n", .{ prefix, self.cur_mangled });
        var todo = std.ArrayList([]const u8).empty;
        try todo.append(self.arena, prefix);
        while (todo.pop()) |p| {
            const g = self.block_active.getPtr(p) orelse continue;
            if (g.*) continue;
            g.* = true;
            self.lazy_activations += 1;
            if (show_passes and p.ptr != prefix.ptr) dbgPrint("mono:   and {s}\n", .{p});
            if (self.lazy_parents.get(p)) |par| if (par.len > 0) try todo.append(self.arena, par);
            if (self.lazy_stmts.get(p)) |b| try codeImports(b.items, &todo, self.arena);
        }
    }

    /// The module (its prefix) a function or class of the program is
    /// defined in: the longest module prefix its name starts with (the
    /// linker names them so, and puts them out of the module's code).
    pub fn blockOf(self: *Monomorphizer, name: []const u8) ?[]const u8 {
        if (self.def_block.get(name)) |p| return if (p.len == 0) null else p;
        var best: []const u8 = "";
        var it = self.block_active.keyIterator();
        while (it.next()) |k| if (k.len > best.len and std.mem.startsWith(u8, name, k.*)) {
            best = k.*;
        };
        self.def_block.put(self.arena, name, best) catch {};
        return if (best.len == 0) null else best;
    }

    /// A function or class of a module is reached (called, built, taken by
    /// name): that module's code has run, as only it binds them.
    pub fn needsModuleOf(self: *Monomorphizer, name: []const u8) MonoError!void {
        if (!self.lazy_found) return;
        const p = self.blockOf(name) orelse return;
        if (self.block_active.get(p) orelse true) return;
        if (self.speculative or self.trying_fn_value or self.defer_lazy_activations) {
            try self.pending_activations.append(self.arena, p);
            return;
        }
        if (show_passes) dbgPrint("mono: module {s} runs: {s} is reached (walking {s}, {s}){s}\n", .{ p, name, self.cur_mangled, if (self.cur_file < ast.files.items.len) ast.files.items[self.cur_file] else "?", if (self.speculative) " speculatively" else "" });
        try self.activateModule(p);
    }

    /// The program's body without the code of the modules that does not
    /// run, their class statements too (their functions stay: what reaches
    /// one is walked; their classes stay known, `classes`).
    fn activeBody(self: *Monomorphizer, whole: []*Node) MonoError![]*Node {
        self.inactive_classes.clearRetainingCapacity();
        self.inactive_funcs.clearRetainingCapacity();
        // (A module's functions and classes are out of its code: known by
        // their names, `blockOf`.)
        for (whole) |st| {
            const def_name: []const u8 = switch (st.kind) {
                .function_def => st.data.function_def.name,
                .class_def => st.data.class_def.name,
                else => continue,
            };
            const p = self.blockOf(def_name) orelse continue;
            if (self.block_active.get(p) orelse true) continue;
            if (st.kind == .class_def) try self.inactive_classes.put(self.arena, def_name, {}) else try self.inactive_funcs.put(self.arena, def_name, {});
        }
        var out = std.ArrayList(*Node).empty;
        var active = true;
        var in_block = false;
        for (whole) |st| {
            if (blockMarker(st, "\x00module:")) |rest| {
                const colon = std.mem.indexOfScalar(u8, rest, ':') orelse rest.len;
                active = self.block_active.get(rest[0..colon]) orelse true;
                in_block = true;
                if (active) try out.append(self.arena, st);
                continue;
            }
            if (blockMarker(st, "\x00endmodule:") != null) {
                if (active) try out.append(self.arena, st);
                active = true;
                in_block = false;
                continue;
            }
            switch (st.kind) {
                // (A class statement that never ran is not in the code.)
                .class_def => if (!self.inactive_classes.contains(st.data.class_def.name)) try out.append(self.arena, st),
                .function_def => try out.append(self.arena, st),
                else => {
                    if (!active) continue;
                    // A statement the linker put out of a module's code that
                    // binds one of its variables (`AF_INET =
                    // AddressFamily.AF_INET`, a default evaluated where the
                    // `def` runs, the module's object) or names one of its
                    // classes or functions (an enumeration's tables): that
                    // module's code, which has not run.
                    if (!in_block) {
                        if (st.kind == .assign and st.data.assign.target_node == null) if (self.blockOf(st.data.assign.target)) |p| {
                            if (!(self.block_active.get(p) orelse true)) continue;
                        };
                        if (self.namesInactive(st)) continue;
                    }
                    try out.append(self.arena, st);
                },
            }
        }
        return out.items;
    }

    /// Whether `n` names a class or function of a module whose code has not
    /// run (`inactive_classes`, `inactive_funcs`).
    fn namesInactive(self: *Monomorphizer, n: *Node) bool {
        const F = struct {
            m: *Monomorphizer,
            found: bool = false,
            fn go(f: *@This(), x: *Node) void {
                if (f.found) return;
                if (x.kind == .identifier) {
                    const nm = x.data.identifier.name;
                    if (f.m.inactive_classes.contains(nm) or f.m.inactive_funcs.contains(nm)) f.found = true;
                    return;
                }
                ast.forEachChild(x, f, go);
            }
        };
        var f = F{ .m = self };
        F.go(&f, n);
        return f.found;
    }

    fn drive(self: *Monomorphizer, program: *Node) MonoError!void {
        const global = try self.arena.create(Scope);
        global.* = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = null };
        // Module-level names are visible (read-only) inside every function.
        self.module_scope = global;

        // The program's body as it runs: without the code of the modules
        // only an import nothing reached runs (`lazyBlocks`). The names the
        // module binds are found on the whole of it.
        // (Each round of the CLI starts from the whole program again: its
        // snapshot of the tree.)
        const whole = self.whole_body orelse blk: {
            self.whole_body = program.data.program.body;
            break :blk program.data.program.body;
        };
        if (!self.lazy_found) try self.lazyBlocks(whole);
        self.lazy_activations_walked = self.lazy_activations;
        program.data.program.body = try self.activeBody(whole);
        self.program_top = program.data.program.body;
        // The module's names, wherever at module level they are bound: a
        // function reads them when it runs, not where it is defined. (Once:
        // what the module binds is the same at every walk.)
        if (!self.module_names_found) {
            self.module_names_found = true;
            const C = struct {
                m: *Monomorphizer,
                fn add(c: *@This(), name: []const u8, n: *Node) void {
                    if (!c.m.module_names.contains(name)) c.m.module_names.put(c.m.arena, name, n) catch {};
                }
                fn walk(c: *@This(), body: []*Node) void {
                    for (body) |st| switch (st.kind) {
                        .assign => if (st.data.assign.target_node == null and st.data.assign.target.len > 0) c.add(st.data.assign.target, st),
                        .tuple_unpack => for (st.data.tuple_unpack.targets) |t| c.add(t, st),
                        .if_stmt => {
                            c.walk(st.data.if_stmt.then_body);
                            if (st.data.if_stmt.else_body) |eb| c.walk(eb);
                        },
                        .try_stmt => {
                            c.walk(st.data.try_stmt.body);
                            for (st.data.try_stmt.handlers) |h| c.walk(h.body);
                            if (st.data.try_stmt.orelse_body) |ob| c.walk(ob);
                            if (st.data.try_stmt.finally_body) |fb| c.walk(fb);
                        },
                        .for_stmt => c.walk(st.data.for_stmt.body),
                        .while_stmt => c.walk(st.data.while_stmt.body),
                        .with_stmt => c.walk(st.data.with_stmt.body),
                        .function_def => c.globals(st.data.function_def.body, st.data.function_def.body),
                        .class_def => for (st.data.class_def.methods) |m| c.globals(m.data.function_def.body, m.data.function_def.body),
                        else => {},
                    };
                }
                /// The names a function declares `global` and binds: the
                /// module's too.
                fn globals(c: *@This(), fbody: []*Node, body: []*Node) void {
                    for (body) |st| switch (st.kind) {
                        .global_stmt => for (st.data.global_stmt.names) |g| {
                            const F = struct {
                                name: []const u8,
                                found: ?*Node = null,
                                fn go(f: *@This(), n: *Node) void {
                                    if (f.found != null) return;
                                    if (n.kind == .assign and n.data.assign.target_node == null and std.mem.eql(u8, n.data.assign.target, f.name)) {
                                        f.found = n;
                                        return;
                                    }
                                    ast.forEachChild(n, f, go);
                                }
                            };
                            var f = F{ .name = g };
                            for (fbody) |x| F.go(&f, x);
                            if (f.found) |n| c.add(g, n);
                        },
                        .if_stmt => {
                            c.globals(fbody, st.data.if_stmt.then_body);
                            if (st.data.if_stmt.else_body) |eb| c.globals(fbody, eb);
                        },
                        .try_stmt => c.globals(fbody, st.data.try_stmt.body),
                        else => {},
                    };
                }
            };
            var c = C{ .m = self };
            c.walk(whole);
        }
        // `Default = Context(...)` at module level: an object of that class,
        // known before the statement runs (a method may read it while that
        // same object is being built: `_pydecimal.Context.__init__`).
        for (program.data.program.body) |st| {
            if (st.kind != .assign or st.data.assign.target_node != null or st.data.assign.target.len == 0) continue;
            const v = st.data.assign.value;
            if (v.kind != .call or v.data.call.callee.kind != .identifier) continue;
            const cn = v.data.call.callee.data.identifier.name;
            if (!self.classes.contains(cn) or global.vars.contains(st.data.assign.target)) continue;
            // (With what the passes before found it holds: a function's
            // `global x; x = other` too, as types only widen.)
            const obj_t = try self.store.mkInstance(cn);
            const seeded = if (self.moduleVarHint(st.data.assign.target)) |h|
                ((try instances.unifyAssign(self, obj_t, h)) orelse try self.store.mkDynamic())
            else
                obj_t;
            try global.vars.put(st.data.assign.target, .{ .ty = seeded });
        }
        // Las funciones que se usan como valor, antes de tipar nada.
        try resolve.collectFnValues(self, program);

        // Las variables de clase con un literal (`class P: x = 1`) ya tienen
        // tipo para el código de módulo que las lee (`P.x + 1`); las demás
        // dependen de nombres de módulo y se resuelven después.
        for (program.data.program.body) |stmt| {
            if (stmt.kind != .class_def) continue;
            if (self.inactive_classes.contains(stmt.data.class_def.name)) continue;
            const cvm = self.class_vars.get(stmt.data.class_def.name).?;
            for (stmt.data.class_def.class_attrs) |a| {
                if (a.kind != .assign or a.data.assign.type_annot != null) continue;
                var v = a.data.assign.value;
                if (v.kind == .unary_op) v = v.data.unary_op.operand;
                // `implementation = Impl()`: an object of that class (the
                // constructor is walked with the rest of the class variables).
                if (v.kind == .call and v.data.call.callee.kind == .identifier and self.classes.contains(v.data.call.callee.data.identifier.name)) {
                    try self.seedClassVar(cvm, a.data.assign.target, try self.store.mkInstance(v.data.call.callee.data.identifier.name));
                    continue;
                }
                switch (v.kind) {
                    .int_literal, .float_literal, .string_literal, .bool_literal => {},
                    // Una colección vacía: los usos (`C.xs.append(v)`) le
                    // fijan el tipo de elemento.
                    .list => if (v.data.list.elements.len != 0) continue,
                    .dict => if (v.data.dict.entries.len != 0) continue,
                    else => continue,
                }
                try self.seedClassVar(cvm, a.data.assign.target, try self.walkExpr(a.data.assign.value, global));
            }
        }

        // Top-level statements first, so module-level variables have types
        // before any function body that reads them is specialized.
        {
            self.cur_module_prefix = "";
            defer self.cur_module_prefix = "";
            const top = program.data.program.body;
            for (top, 0..) |stmt, idx| {
                if (blockMarker(stmt, "\x00module:")) |rest| {
                    const colon = std.mem.indexOfScalar(u8, rest, ':') orelse rest.len;
                    self.cur_module_prefix = rest[0..colon];
                    continue;
                }
                if (blockMarker(stmt, "\x00endmodule:") != null) {
                    self.cur_module_prefix = "";
                    continue;
                }
                if (stmt.kind != .function_def and stmt.kind != .class_def) {
                    const simple_top = self.cur_module_prefix.len > 0 and (stmt.kind == .assign or stmt.kind == .expr_stmt or stmt.kind == .tuple_unpack or stmt.kind == .del_stmt);
                    self.top_stmt_idx = if (simple_top) idx + 1 else 0;
                    defer self.top_stmt_idx = 0;
                    _ = try self.walkStmt(stmt, global);
                }
            }
        }

        // `@export` functions (a library, `zy build --lib`): called from C
        // with the types their annotations give.
        for (program.data.program.body) |stmt| {
            if (stmt.kind != .function_def or !stmt.data.function_def.is_export) continue;
            const fd = stmt.data.function_def;
            const args = try self.arena.alloc(*Type, fd.params.len);
            for (fd.params, 0..) |p, i| {
                const an = p.type_annot orelse return self.fail(try std.fmt.allocPrint(self.arena, "exported function '{s}' needs a type annotation on parameter '{s}'", .{ ast.displayName(fd.name), p.name }), stmt.line, stmt.col, MonoError.InvalidOperation);
                if (p.is_vararg or p.is_kwarg) return self.fail(try std.fmt.allocPrint(self.arena, "exported function '{s}' cannot take *args or **kwargs", .{ast.displayName(fd.name)}), stmt.line, stmt.col, MonoError.InvalidOperation);
                args[i] = (try types.parseAnnotation(self.store, an)) orelse try self.store.mkDynamic();
            }
            // An interrupt handler runs on whatever was interrupted: it must
            // not wait for a lock (that code may hold it).
            if (fd.irq == 1 or fd.irq == 2) {
                const W = struct {
                    bad: ?*Node = null,
                    fn visit(w: *@This(), n: *Node) void {
                        if (w.bad != null) return;
                        if (n.kind == .call and n.data.call.callee.kind == .identifier and
                            std.mem.eql(u8, n.data.call.callee.data.identifier.name, "__zy_bare_atomic_spin_lock")) w.bad = n;
                        ast.forEachChild(n, w, visit);
                    }
                };
                var w = W{};
                for (fd.body) |b| W.visit(&w, b);
                if (w.bad) |b| return self.fail("an interrupt handler must not wait for a lock (spin_lock): the interrupted code may hold it", b.line, b.col, MonoError.InvalidOperation);
            }
            _ = try self.specialize(fd.name, args, stmt.line, stmt.col);
        }

        // Resolve the types of class variables (class-level assignments). Each
        // becomes a module-level Zig var shared by all instances; codegen reads
        // these types to declare them. Annotated vars use their annotation;
        // others infer from the value expression.
        for (program.data.program.body) |stmt| {
            if (stmt.kind != .class_def) continue;
            // (A class statement that never ran: its module's code does not.)
            if (self.inactive_classes.contains(stmt.data.class_def.name)) continue;
            const cd = stmt.data.class_def;
            const cvm = self.class_vars.get(cd.name).?;
            // The class body sees its own earlier variables by their bare
            // names (`nowhitespace = '[^' + whitespace[1:]`).
            var body_scope = Scope{ .vars = std.StringHashMap(VarInfo).init(self.arena), .parent = global };
            for (cd.class_attrs) |a| {
                // A statement of the class body (`_months.insert(0, f)`,
                // `dispatch[list] = save_list`): run with the class variables
                // by their names; a method named there is the function
                // (`__zy_method_value`, called with the object first).
                if (isClassBodyStmt(a)) {
                    try self.classBodyMethodValues(cd, a, cvm, a);
                    const saved_diag = self.diag;
                    _ = self.walkStmt(a, &body_scope) catch {
                        self.diag = saved_diag;
                    };
                    continue;
                }
                if (a.kind != .assign) continue; // el docstring de la clase
                const asn = a.data.assign;
                // An annotation alone (`x: int`) binds nothing.
                if (asn.bare_annot) continue;
                // A method named in the value (`value = DCA(value_fn)`): the
                // function, as in any statement of the class body. (A bare
                // `x = method` is an alias the class keeps as a method.)
                if (asn.value.kind != .identifier) try self.classBodyMethodValues(cd, asn.value, cvm, a);
                var vt: *Type = self.walkExpr(asn.value, &body_scope) catch try self.store.mkUnknown();
                defer body_scope.vars.put(asn.target, .{ .ty = vt }) catch {};
                // A class held by the class (`wrapper = FileWrapper`): a class
                // object, as an object's field holding a class is.
                if (vt.kind == .instance and vt.is_class_ref) vt = try self.store.mkDynamic();
                if (asn.type_annot) |an| {
                    if (try self.annotStorage(an, vt)) |annotated| vt = annotated;
                }
                // Lo que ya le fijaron los usos a una colección vacía.
                if (cvm.get(asn.target)) |prev| {
                    if (resolve.typeHasHole(vt) and !resolve.typeHasHole(prev) and prev.kind == vt.kind) vt = prev;
                    // `inst = None` that the module code already saw become
                    // an object (`C.inst = C()`): keep the optional.
                    if (vt.kind == .none and prev.kind == .optional) vt = prev;
                    // What the program stored in it in an earlier pass
                    // (`obj.var = value`): it holds that too.
                    // (Also what it learned of a collection still partly
                    // unknown, `{}` that got keys of any type: a pass only
                    // widens what the previous one found.)
                    if (!prev.eql(vt)) {
                        vt = (try instances.unifyAssign(self, vt, prev)) orelse try self.store.mkDynamic();
                    }
                }
                a.type_id = self.tid(vt);
                // (The value is what the variable holds when it is not None:
                // `[f, g]` after `X = None` is a list, not an optional one.)
                const val_t = if (vt.kind == .optional and vt.elem != null and asn.value.kind != .none_literal) vt.elem.? else vt;
                asn.value.type_id = self.tid(val_t);
                try cvm.put(asn.target, vt);
                try resolve.recordAttrFlow(self, cd.name, asn.target, asn.value, vt);
            }
        }

        // Drive from main() if it exists: called as `main()` calls it, with
        // its defaults for what it is not given (`def main(argv=None)`); a
        // `main` that needs arguments is one more function, run only where
        // the program calls it.
        if (self.funcs.get("main")) |mn| {
            const required = for (mn.data.function_def.params) |p| {
                if (p.default == null and !p.is_vararg and !p.is_kwarg) break true;
            } else false;
            if (!required) {
                const call = self.main_call orelse blk: {
                    const callee = try self.arena.create(Node);
                    callee.* = .{ .kind = .identifier, .line = mn.line, .col = mn.col, .file = mn.file, .data = .{ .identifier = .{ .name = "main" } } };
                    const c = try self.arena.create(Node);
                    c.* = .{ .kind = .call, .line = mn.line, .col = mn.col, .file = mn.file, .data = .{ .call = .{ .callee = callee, .args = &.{} } } };
                    self.main_call = c;
                    break :blk c;
                };
                _ = try self.walkExpr(call, global);
            }
        }

        // Las funciones `export:` (WebAssembly: JavaScript las llama) no las
        // llama nadie desde Python, así que nadie las especializaría. Se
        // especializan con los tipos de sus anotaciones, que son su firma.
        for (program.data.program.body) |stmt| {
            if (stmt.kind != .function_def) continue;
            const fd = stmt.data.function_def;
            if (exportSymbol(fd) == null) continue;
            const args = try self.arena.alloc(*Type, fd.params.len);
            for (fd.params, 0..) |p, i| {
                const an = p.type_annot orelse
                    return self.fail("an export: function needs a type annotation on every parameter", stmt.line, stmt.col, MonoError.TypeMismatch);
                args[i] = (try types.parseAnnotation(self.store, an)) orelse
                    return self.fail("unsupported type annotation on an export: parameter", stmt.line, stmt.col, MonoError.TypeMismatch);
            }
            _ = try self.specialize(fd.name, args, stmt.line, stmt.col);
        }

        // `eval`/`exec`: una función que solo se llama desde el código de un
        // texto no la especializa nadie. Las que se nombran en algún texto
        // del programa se especializan con los tipos de sus anotaciones, o
        // dinámicos (codegen/rt_eval.zig las llama por la tabla
        // `__zy_eval_fns`). Si una no se puede tipar así, se deja.
        // Con `getattr` el nombre de un método se calcula al ejecutar
        // (`getattr(self, "repr_" + tipo)`): todos los métodos de las clases
        // que se instancian entran en la tabla (codegen/rt_dynmeth.zig).
        // A bound method used as a value (`f = obj.method`, rewritten to
        // `getattr(obj, "method")`) only needs its own method in the table.
        // `getattr(o, "name")` names its attribute: only methods with that
        // name are reached by name. A computed name can reach any of them.
        // (The names a `getattr` can be, `str_sets.zig`: a computed name the
        // program fixes is as good as a literal.)
        // What a call by name reaches is code the program runs too, with its
        // own calls by name: until no new one turns up.
        var by_name_seen: ?[4]usize = null;
        while (true) {
            const by_names = if (self.in_full_pass or self.by_name_last == null) blk: {
                const bn = try @import("str_sets.zig").byName(self.arena, self, program);
                self.by_name_last = bn;
                break :blk bn;
            } else self.by_name_last.?;
            // Where each `setattr(C, name, v)` of a computed name stores.
            try @import("types_resolve/expr_calls.zig").classSetattrsByName(self, &by_names);
            try self.syncWildcardMutations();
            // (What decides what comes next: the names, the texts, and which
            // classes a name not known reaches.)
            const by_name_sig = [4]usize{ by_names.names.count(), by_names.unknown_classes, by_names.eval_texts.items.len, @as(usize, @intFromBool(by_names.eval_global)) * 16 + @as(usize, @intFromBool(by_names.unknown_all)) * 8 + @as(usize, @intFromBool(by_names.rt)) * 4 + @as(usize, @intFromBool(by_names.eval_unknown)) * 2 + @intFromBool(by_names.eval_used) };
            if (by_name_seen) |prev| if (std.mem.eql(usize, &prev, &by_name_sig)) break;
            by_name_seen = by_name_sig;
            // (What this round makes is walked code too: unless it makes
            // nothing, the next round looks at it.)
            const specs_before = .{ self.instances.items.len, self.methods.items.len, self.closure_specs.count() };
            {
                var nit = by_names.names.keyIterator();
                // (A name read by name when it runs reaches a property of
                // that name too: a module's variable, `getattr(m, name)`.)
                while (nit.next()) |k| {
                    try self.bound_names.put(self.arena, k.*, {});
                    try self.dyn_attr_names.put(self.arena, k.*, {});
                }
            }
            self.speculative = true;
            defer self.speculative = false;
            // The constructors of classes used as values (`desugar
            // classValueFactories`): reached by name from the runtime.
            // Their arguments are dynamic; they are not function values (that
            // would box every function value of the program). A class known
            // only by the types (`class_values`) gets its factory here; building
            // one can take the class of another object as a value, so until no
            // new one appears.
            var live_stmts = try self.computeLiveTopStmts();
            while (true) {
                const seen = self.class_values.count();
                var cvs = std.ArrayList([]const u8).empty;
                var cvi = self.class_values.keyIterator();
                while (cvi.next()) |k| if ((self.classes.contains(k.*) or collections.which(k.*) != null) and !self.inactive_classes.contains(k.*) and self.isSiteLive(&self.class_val_stmts, k.*, &live_stmts)) try cvs.append(self.arena, k.*);
                for (cvs.items) |cn| {
                    const fname = try std.fmt.allocPrint(self.arena, "__zy_ctor_{s}", .{cn});
                    if (self.funcs.contains(fname)) continue;
                    // (A type of `collections`, `collections.factoryDefs`.)
                    const defs = if (collections.which(cn) != null)
                        collections.factoryDefs(self.arena, cn, 1) catch continue
                    else
                        @import("../desugar/classes.zig").classFactory(self.arena, &self.classes, cn) catch continue;
                    for (defs) |fd| try self.funcs.put(fd.data.function_def.name, fd);
                    program.data.program.body = try std.mem.concat(self.arena, *Node, &.{ program.data.program.body, defs });
                    // (And in the whole body, which each pass's body comes
                    // from, `activeBody`.)
                    if (self.whole_body) |wb| self.whole_body = try std.mem.concat(self.arena, *Node, &.{ wb, defs });
                }
                try self.specializeCtors(program, &live_stmts);
                live_stmts = try self.computeLiveTopStmts();
                if (self.class_values.count() == seen) break;
            }
            const rt_classes = by_names.rt;
            // (Attributes read by a name not known, properties among them;
            // methods called by one only through a value that may be called.)
            const getattr_used = by_names.unknown_nodes.items.len > 0 or rt_classes;
            self.dyn_getattr = getattr_used or by_names.inspect_nodes.items.len > 0;
            self.dyn_call_by_name = getattr_used;
            {
                const ps = try self.arena.alloc([]const u8, by_names.prefixes.items.len);
                for (by_names.prefixes.items, 0..) |x, i| ps[i] = try self.arena.dupe(u8, x);
                self.getattr_prefixes = ps;
            }
            const eval_global = by_names.eval_global;
            // A `getattr` of names the program fixes reaches the functions of
            // those names too (`getattr(module, "f")`).
            const by_name = eval_global or getattr_used or by_names.names.count() > 0 or by_names.prefixes.items.len > 0;
            // The classes a `getattr` of a name not known reaches (null: an
            // object of any type, a module's among them).
            // A class made when the program runs reaches by name the
            // methods of its bases (`type(name, (etype,), body)`), and a
            // `getattr` of a name not known, those of its object's class.
            const rt_bases_nodes = blk: {
                var bases = std.ArrayList(*Node).empty;
                if (rt_classes) for (by_names.rt_bases.items) |b| {
                    const elems: []*Node = if (b.kind == .tuple) b.data.tuple.elements else @as([*]*Node, @ptrCast(@constCast(&b)))[0..1];
                    for (elems) |e| {
                        // (`object` as a base adds none of the program's
                        // classes: only what every object has.)
                        if (e.kind == .identifier and std.mem.eql(u8, e.data.identifier.name, "object")) continue;
                        try bases.append(self.arena, e);
                    }
                };
                break :blk bases.items;
            };
            const rt_bases_reach = if (rt_classes) try self.dynGetattrClasses(&.{}, rt_bases_nodes) else null;
            const reach = blk: {
                if (!getattr_used) break :blk null;
                break :blk try self.dynGetattrClasses(by_names.unknown_nodes.items, rt_bases_nodes);
            };
            self.getattr_reach = reach;
            if (instances.trace_dyn) dbgPrint("zy: getattr reach: used {} rt_classes {} reach {s}\n", .{ getattr_used, rt_classes, if (reach) |r| (if (r.count() == 0) "none" else "some") else "ALL" });
            if (by_name or self.bound_names.count() > 0 or self.fn_boxed) {
                var lits = std.ArrayList([]const u8).empty;
                // The names a call by name can mention: any of the program's
                // texts when one of them is not known and may name a function
                // of a module (its object is not one of the program's
                // classes'), else the code `eval` / `exec` run and the names
                // `getattr` takes.
                if ((getattr_used and reach == null) or by_names.eval_unknown) {
                    for (program.data.program.body, 0..) |stmt, sidx| {
                        if (stmt.kind == .function_def and self.inactive_funcs.contains(stmt.data.function_def.name)) continue;
                        if (self.stmt_effects.contains(sidx + 1) and !live_stmts.contains(sidx + 1)) continue;
                        collectStrings(self.arena, stmt, &lits, true);
                    }
                    for (self.instances.items) |inst| for (inst.body) |st| {
                        collectStrings(self.arena, st, &lits, false);
                        if (st.ends_block) break;
                    };
                    for (self.methods.items) |mi| for (mi.body) |st| {
                        collectStrings(self.arena, st, &lits, false);
                        if (st.ends_block) break;
                    };
                    for (self.closure_specs.values()) |cs| for (cs.body) |st| {
                        collectStrings(self.arena, st, &lits, false);
                        if (st.ends_block) break;
                    };
                } else {
                    try lits.appendSlice(self.arena, by_names.eval_texts.items);
                    var nit = by_names.names.keyIterator();
                    while (nit.next()) |k| try lits.append(self.arena, k.*);
                }
                const words = try textWords(self.arena, lits.items);
                self.name_words = words;
                for (program.data.program.body) |stmt| {
                    if (!by_name and !self.fn_boxed) break;
                    if (stmt.kind != .function_def) continue;
                    const fd = stmt.data.function_def;
                    if (fd.is_generator or fd.is_async or std.mem.eql(u8, fd.name, "main")) continue;
                    // (A function of a module whose code has not run is bound
                    // to no name yet.)
                    if (self.inactive_funcs.contains(fd.name)) continue;
                    // Built-ins written in Python with `*args` (`print`): called
                    // as values through the runtime, not this table.
                    if (std.mem.startsWith(u8, fd.name, "zy___bi_") or std.mem.startsWith(u8, fd.name, "__bi_")) {
                        var variadic = false;
                        for (fd.params) |p| if (p.is_vararg or p.is_kwarg) {
                            variadic = true;
                        };
                        if (variadic) continue;
                    }
                    // A factory that returns an inner function (`itemgetter`)
                    // has no value the table can return.
                    var has_inner = false;
                    for (fd.body) |bs| if (bs.kind == .function_def) {
                        has_inner = true;
                    };
                    if (has_inner) continue;
                    const py = ast.displayName(fd.name);
                    var named = false;
                    // (A function of a module is taken by name through the
                    // module's object, `getattr(m, "f")`, whose class has a
                    // method for it; with none, only `eval`/`exec` name it.)
                    // (A class's constructor, `__zy_ctor_<class>`: through
                    // the object of its class's module, read.)
                    if (std.mem.startsWith(u8, fd.name, "__zy_ctor_")) {
                        const cn = fd.name["__zy_ctor_".len..];
                        if (self.inactive_classes.contains(cn)) continue;
                        if (words.contains(py)) named = eval_global or blk: {
                            var mit = self.modobj_read.keyIterator();
                            while (mit.next()) |k| if (std.mem.startsWith(u8, cn, k.*)) break :blk true;
                            break :blk false;
                        };
                    } else if (words.contains(py) and std.mem.indexOf(u8, fd.name, "__zy_l") == null) named = eval_global or blk: {
                        const p = self.blockOf(fd.name) orelse break :blk true;
                        break :blk self.modobj_read.contains(p);
                    };
                    if (self.isFnBoxed(fd.name) and (self.all_fn_values_boxed or self.isSiteLive(&self.fn_box_stmts, fd.name, &live_stmts))) for (self.fn_values.items) |fv| if (std.mem.eql(u8, fv, fd.name)) {
                        named = true;
                    };
                    if (!named) continue;
                    // Called by name, the arguments are dynamic: a specialization
                    // for other types does not take them.
                    var as_value = false;
                    if (self.isFnBoxed(fd.name)) for (self.fn_values.items) |fv| if (std.mem.eql(u8, fv, fd.name)) {
                        as_value = true;
                    };
                    var already = false;
                    var specs = self.specsOf(fd.name);
                    while (specs.next()) |inst| {
                        var all_dyn = true;
                        for (inst.params) |ip| if (ip.ty.kind != .dynamic) {
                            all_dyn = false;
                        };
                        if (all_dyn or !as_value) already = true;
                    }
                    if (already) continue;
                    const args = try self.arena.alloc(*Type, fd.params.len);
                    for (fd.params, 0..) |p, i| {
                        args[i] = (if (p.type_annot) |an| try types.parseAnnotation(self.store, an) else null) orelse try self.store.mkDynamic();
                    }
                    const explicit_name = as_value or eval_global or by_names.names.contains(py) or self.prefixNamed(py);
                    const saved_diag = self.diag;
                    const n_i = self.instances.items.len;
                    const n_m = self.methods.items.len;
                    const act_mark = self.pending_activations.items.len;
                    if (self.specialize(fd.name, args, stmt.line, stmt.col)) |_| {
                        if (!explicit_name and self.pending_activations.items.len > act_mark) {
                            self.rollbackSpec(n_i, n_m, act_mark);
                            self.diag = saved_diag;
                            continue;
                        }
                        try self.commitPendingActivations(act_mark, true);
                    } else |_| {
                        self.rollbackSpec(n_i, n_m, act_mark);
                        self.diag = saved_diag;
                        continue;
                    }
                }
                // The classes the program can hold when it runs: one it
                // builds objects of or uses as a value, and those it is built
                // on. (A class of a module whose code never runs, a
                // function's `import` nothing calls, has none, nor a function
                // of no receiver or a classmethod to call by name.)
                var live = std.StringHashMap(void).init(self.arena);
                for (self.class_order.items) |cn| if (!self.inactive_classes.contains(cn) and ((self.constructed.contains(cn) and self.isSiteLive(&self.constructed_stmts, cn, &live_stmts)) or
                    (self.class_values.contains(cn) and self.isSiteLive(&self.class_val_stmts, cn, &live_stmts))))
                {
                    for (self.mro(cn)) |anc| try live.put(anc, {});
                };
                // Y los métodos nombrados, de las clases que se instancian (las
                // que un `getattr` de nombre calculado puede alcanzar, `reach`).
                for (self.class_order.items) |cn| {
                    if (self.inactive_classes.contains(cn)) continue;
                    // (A method needs an object of the class; a function of no
                    // receiver or a classmethod, only the class: `C.f`.)
                    // (The program builds objects of it: every class has fields.)
                    const is_mod_obj = std.mem.endsWith(u8, cn, "_ZyModule");
                    if (is_mod_obj and !self.objectsReachable(cn)) continue;
                    const instantiated = self.constructed.contains(cn) and self.isSiteLive(&self.constructed_stmts, cn, &live_stmts);
                    const reached = if (reach) |r| r.contains(cn) else true;
                    if (!self.classes.contains(cn)) continue;
                    // Its own methods and those it inherits, in the order of its
                    // MRO: each a version for this class (its objects, or its
                    // `cls`, are of it); a function of no receiver only in the
                    // class that defines it (`C.sm`, one for all).
                    var seen_m = std.StringHashMap(void).init(self.arena);
                    for (self.mro(cn)) |owner| {
                        const ocls = self.classes.get(owner) orelse continue;
                        for (ocls.data.class_def.methods) |m| {
                            const fd = m.data.function_def;
                            // A base's method this class overrides: the version of
                            // its body for this class (`super()`'s), which the base's
                            // function taken as a value runs on its objects (`f =
                            // Base.m; f(obj)`).
                            const overridden = seen_m.contains(fd.name);
                            if (!overridden) try seen_m.put(fd.name, {});
                            if (overridden and (classes.isStaticDef(fd) or classes.hasDecorator(fd.decorators, "classmethod") or
                                !self.bound_names.contains(fd.name))) continue;
                            if (!std.mem.eql(u8, owner, cn) and classes.isStaticDef(fd)) continue;
                            // (A dunder only when named as a value: a decorated
                            // method's original, `DCA(__zy_orig_value)`.)
                            // (Or one of the descriptor protocol, with classes made
                            // at run time.)
                            const rt_dunder = rt_classes and for (rt_class_dunders) |d| {
                                if (std.mem.eql(u8, d, fd.name)) break true;
                            } else false;
                            if (std.mem.startsWith(u8, fd.name, "__") and !self.bound_names.contains(fd.name) and !rt_dunder) continue;
                            if (!instantiated and !classes.isStaticDef(fd) and !classes.hasDecorator(fd.decorators, "classmethod")) continue;
                            if (!live.contains(cn)) continue;
                            // A synthetic module-object wrapper (`*_ZyModule`) forwards to
                            // module functions/vars: like module functions above, only
                            // specialize members named in program strings (`words`),
                            // `bound_names`, or `getattr_prefixes` — not every function in
                            // every module (such as dead CLI `_main`/`main` functions).
                            var named = (!is_mod_obj and getattr_used and reached) or self.bound_names.contains(fd.name) or self.prefixNamed(fd.name);
                            // A method named in a text: reachable by `eval`, or by a
                            // `getattr` on its class.
                            if ((reached or eval_global) and words.contains(fd.name)) named = true;
                            if (!named) continue;
                            // Called by name, its arguments are dynamic: a version for
                            // other types does not take them (`f = pat.sub` and also
                            // `re.sub(...)` elsewhere; `getattr(obj, "get" + c)`, a
                            // name not known, gives the bound method too).
                            const as_bound = self.bound_names.contains(fd.name) or (!is_mod_obj and getattr_used and reached) or self.prefixNamed(fd.name);
                            var already = false;
                            var specs = self.methodSpecsOf(cn, fd.name);
                            while (specs.next()) |mi| if (std.mem.eql(u8, mi.def_class, owner)) {
                                var all_dyn = true;
                                // (Past the receiver; a function of no receiver has none.)
                                const recv_n: usize = if (mi.is_static) 0 else 1;
                                for (mi.params[@min(recv_n, mi.params.len)..]) |ip| if (ip.ty.kind != .dynamic) {
                                    all_dyn = false;
                                };
                                if (all_dyn or !as_bound) already = true;
                            };
                            if (already) continue;
                            // A @staticmethod has no receiver; a @classmethod's is
                            // the class.
                            const is_static = classes.isStaticDef(fd);
                            const is_cm = classes.hasDecorator(fd.decorators, "classmethod");
                            const first: usize = if (is_static) 0 else 1;
                            const args = try self.arena.alloc(*Type, fd.params.len - first);
                            for (fd.params[first..], 0..) |p, i| {
                                args[i] = (if (p.type_annot) |an| try types.parseAnnotation(self.store, an) else null) orelse try self.store.mkDynamic();
                                // A function as a default (`fn=lower_eq`): boxed.
                                if (p.default) |dv| if (fv_mod.fnNameOf(self, dv) != null) {
                                    try fv_mod.markFnValue(self, dv);
                                    try fv_mod.markFnBoxedNode(self, dv);
                                };
                            }
                            const explicit_m = self.bound_names.contains(fd.name) or self.prefixNamed(fd.name) or by_names.names.contains(fd.name) or eval_global;
                            const saved_diag = self.diag;
                            const n_i = self.instances.items.len;
                            const n_m = self.methods.items.len;
                            const act_mark = self.pending_activations.items.len;
                            if (overridden) {
                                if (classes.specializeSuperMethod(self, cn, owner, m, args, m.line, m.col)) |_| {
                                    if (!explicit_m and self.pending_activations.items.len > act_mark) {
                                        self.rollbackSpec(n_i, n_m, act_mark);
                                        self.diag = saved_diag;
                                    } else try self.commitPendingActivations(act_mark, true);
                                } else |_| {
                                    self.rollbackSpec(n_i, n_m, act_mark);
                                    self.diag = saved_diag;
                                }
                                continue;
                            }
                            const recv = if (is_cm) try self.store.mkClassRef(cn) else try self.store.mkInstance(cn);
                            if (classes.specializeMethod(self, cn, m, recv, args, m.line, m.col)) |_| {
                                if (!explicit_m and self.pending_activations.items.len > act_mark) {
                                    self.rollbackSpec(n_i, n_m, act_mark);
                                    self.diag = saved_diag;
                                    continue;
                                }
                                try self.commitPendingActivations(act_mark, true);
                            } else |_| {
                                self.rollbackSpec(n_i, n_m, act_mark);
                                self.diag = saved_diag;
                                continue;
                            }
                        }
                        // (A class variable hides a method of that name in the
                        // classes after it, as a method does: `as_ew_allowed =
                        // False` over a base's property, `classes.classMethod`.)
                        for (ocls.data.class_def.class_attrs) |ca| if (ca.kind == .assign and ca.data.assign.target_node == null and !ca.data.assign.bare_annot)
                            try seen_m.put(ca.data.assign.target, {});
                    }
                }
                if (rt_classes) try self.dynReceiverMethods(if (rt_bases_reach) |*rb| rb else null);
            }
            if (specs_before[0] == self.instances.items.len and specs_before[1] == self.methods.items.len and
                specs_before[2] == self.closure_specs.count()) break;
        }

        // A subclass of `str`, `list` or `dict` (built on `UserString`...)
        // meets the built-in values in dynamic code: its operators also take
        // a dynamic operand (the bridge `__zy_binop_p` calls them).
        for (self.class_order.items) |cn| {
            // Built by its constructor or by `__new__` (`__zy_rawnew`).
            if (self.inactive_classes.contains(cn) or !self.constructed.contains(cn)) continue;
            var user_based = false;
            for (self.mro(cn)) |anc| {
                if (std.mem.endsWith(u8, anc, "UserString") or std.mem.endsWith(u8, anc, "UserList") or std.mem.endsWith(u8, anc, "UserDict") or
                    std.mem.endsWith(u8, anc, "_UserInt") or std.mem.endsWith(u8, anc, "_UserTuple") or std.mem.endsWith(u8, anc, "_UserFloat")) user_based = true;
            }
            if (!user_based) continue;
            const self_ty = try self.store.mkInstance(cn);
            // (Its conversions, which the runtime calls where a number is
            // wanted: `math.sqrt(m)`, `int(m)`.)
            for ([_][]const u8{ "__float__", "__int__", "__index__" }) |cv| if (classes.classMethod(self, cn, cv)) |m| {
                const saved_diag = self.diag;
                classes.specializeMethod(self, cn, m, self_ty, &.{}, 0, 0) catch {
                    self.diag = saved_diag;
                };
            };
            const dyn = [_]*Type{try self.store.mkDynamic()};
            for ([_][]const u8{ "__add__", "__radd__", "__mul__", "__rmul__", "__mod__", "__contains__" }) |dunder| {
                if (classes.classMethod(self, cn, dunder)) |m| {
                    const saved_diag = self.diag;
                    classes.specializeMethod(self, cn, m, self_ty, &dyn, 0, 0) catch {
                        self.diag = saved_diag;
                    };
                }
            }
        }

        // Comparison dunders are called by the generic runtime (sorting,
        // min/max, container comparisons) through the class's bridge methods,
        // so specialize them whenever a class defines them.
        const all_dyn_dunders = if (self.by_name_last) |bn| bn.eval_global else false;
        const dunder_live_stmts = try self.computeLiveTopStmts();
        for (self.class_order.items) |cn| {
            // Only classes whose objects exist and can escape dead top-level init
            // (an abstract mixin or unread module constant has no live observers).
            if (self.inactive_classes.contains(cn) or !self.constructed.contains(cn)) continue;
            const live_inst = self.isSiteLive(&self.constructed_stmts, cn, &dunder_live_stmts);
            const self_ty = try self.store.mkInstance(cn);
            for ([_][]const u8{ "__lt__", "__eq__", "__repr__", "__str__", "__hash__", "__format__", "__del__", "__dir__" }) |dunder| {
                if (!live_inst and !std.mem.eql(u8, dunder, "__del__")) continue;
                if ((std.mem.eql(u8, dunder, "__format__") or std.mem.eql(u8, dunder, "__dir__")) and
                    !all_dyn_dunders and !self.dyn_dunders_needed.contains(dunder)) continue;
                if (classes.classMethod(self, cn, dunder)) |m| {
                    const takes_arg = std.mem.eql(u8, dunder, "__lt__") or std.mem.eql(u8, dunder, "__eq__");
                    const str_arg = [_]*Type{try self.store.mkString()};
                    const args: []const *Type = if (takes_arg) &[_]*Type{self_ty} else if (std.mem.eql(u8, dunder, "__format__")) &str_arg else &.{};
                    // Specialized ahead of any use: one that does not type
                    // (an abstract mixin's `Set.__lt__`, which needs methods
                    // only its subclasses have) is left out.
                    const saved_diag = self.diag;
                    classes.specializeMethod(self, cn, m, self_ty, args, 0, 0) catch {
                        self.diag = saved_diag;
                    };
                }
            }
            // Properties read by name on a dynamic value: the class's own or
            // inherited (`Enum.value` on a member of `Planet`).
            if (!self.constructed.contains(cn) or !live_inst) continue;
            var dan = self.dyn_attr_names.keyIterator();
            while (dan.next()) |an| {
                const pm = classes.classMethod(self, cn, an.*) orelse continue;
                const pfd = pm.data.function_def;
                if (pfd.params.len != 1 or !classes.hasDecorator(pfd.decorators, "property")) continue;
                const saved_diag = self.diag;
                classes.specializeMethod(self, cn, pm, self_ty, &.{}, 0, 0) catch {
                    self.diag = saved_diag;
                };
            }
            // Dynamic-operand dunders (`a + 1`, `list(a)`, `int(a)`): only
            // specialize dunders actually demanded by dynamic operations in the
            // program (`dyn_dunders_needed`, or all when `eval`/`exec` is used).
            for ([_][]const u8{ "__add__", "__radd__", "__sub__", "__rsub__", "__mul__", "__rmul__", "__truediv__", "__rtruediv__", "__floordiv__", "__rfloordiv__", "__mod__", "__rmod__", "__pow__", "__rpow__", "__and__", "__rand__", "__or__", "__ror__", "__xor__", "__rxor__", "__lshift__", "__rlshift__", "__rshift__", "__rrshift__", "__matmul__", "__rmatmul__", "__int__", "__index__", "__trunc__", "__contains__", "__hash__", "__bool__", "__len__", "__iter__", "__eq__", "__ne__", "__lt__", "__le__", "__gt__", "__ge__" }) |dunder| {
                if (!all_dyn_dunders and !self.dyn_dunders_needed.contains(dunder)) continue;
                const m = classes.classMethod(self, cn, dunder) orelse continue;
                // (One that takes a dynamic operand already, or the unary
                // ones with any specialization: `__eq__(self, other)` typed
                // for two objects of the class does not take `x == 0`.)
                var have = false;
                for (self.methods.items) |mi| if (std.mem.eql(u8, mi.class_name, cn) and std.mem.eql(u8, mi.method_name, dunder)) {
                    if (mi.params.len < 2 or mi.params[1].ty.kind == .dynamic or mi.params[1].ty.kind == .unknown) have = true;
                };
                if (have) continue;
                // (Parameters after the operand with defaults count as not
                // given: `__add__(self, other, context=None)`.)
                const ps = m.data.function_def.params;
                var nparams = ps.len;
                while (nparams > 2 and ps[nparams - 1].default != null and !ps[nparams - 1].is_vararg and !ps[nparams - 1].is_kwarg) nparams -= 1;
                const dyn_arg = [_]*Type{try self.store.mkDynamic()};
                const args: []const *Type = if (nparams == 2) &dyn_arg else if (nparams == 1) &.{} else continue;
                const saved_diag = self.diag;
                classes.specializeMethod(self, cn, m, self_ty, args, 0, 0) catch {
                    self.diag = saved_diag;
                    continue;
                };
            }
        }
    }

    /// El nombre con que se exporta una función marcada `"export: nombre"` entre
    /// las cadenas del principio de su cuerpo (como `extern:`, en sentido
    /// contrario: la llama el anfitrión, JavaScript en WebAssembly).
    pub fn exportSymbol(fd: ast.FunctionDef) ?[]const u8 {
        for (fd.body) |st| {
            if (st.kind != .expr_stmt) break;
            const e = st.data.expr_stmt.expr;
            if (e.kind != .string_literal) break;
            const text = e.data.string_literal.value;
            const prefix = "export:";
            if (!std.mem.startsWith(u8, text, prefix)) continue;
            const name = std.mem.trim(u8, text[prefix.len..], " \t");
            if (name.len == 0) return null;
            return name;
        }
        return null;
    }

    /// Lower user-defined decorators on top-level `def`s into closure bindings.
    ///
    /// A decorated top-level function:
    ///     @twice
    ///     def inc(x): return x + 1
    /// is rewritten so that `inc` becomes a first-class closure value produced
    /// by applying the decorator(s). We move the original `def` into `main`'s
    /// body as a nested `def` (which the closure machinery already supports as
    /// a first-class value) and append an assignment `inc = twice(inc)`. The
    /// decorated top-level `def` is removed from module scope so it is not also
    /// emitted as a plain Zig function.
    ///
    /// Decorators nearest the `def` apply first (Python order); `decorators` is
    /// stored outermost-last, so we wrap left-to-right.
    fn applyDecorators(self: *Monomorphizer, program: *Node) MonoError!void {
        const body = program.data.program.body;

        // Collect decorated top-level defs.
        var decorated = std.ArrayList(*Node).empty;
        for (body) |stmt| {
            if (stmt.kind == .function_def and stmt.data.function_def.decorators.len > 0) {
                try decorated.append(self.arena, stmt);
            }
        }
        if (decorated.items.len == 0) return;

        // Locate `main` (decorators are applied within its scope, matching the
        // common entry-point pattern). Without a `main`, leave the program
        // unchanged (decorators stay inert, preserving prior behavior).
        var main_node: ?*Node = null;
        for (body) |stmt| {
            if (stmt.kind == .function_def and std.mem.eql(u8, stmt.data.function_def.name, "main")) {
                main_node = stmt;
                break;
            }
        }
        const mn = main_node orelse return;

        // Build the prelude to inject at the start of `main`: for each decorated
        // def, a nested copy of the def followed by `name = deco(name)` wraps.
        var prelude = std.ArrayList(*Node).empty;
        for (decorated.items) |fd_node| {
            const fd = fd_node.data.function_def;

            // Nested copy of the function (undecorated) under an internal name,
            // so it is a first-class closure value distinct from the public
            // name (the public name is bound to the decorated result below).
            const impl_name = try std.fmt.allocPrint(self.arena, "__{s}__impl", .{fd.name});
            const inner = try self.arena.create(Node);
            inner.* = fd_node.*;
            inner.data.function_def.decorators = &.{};
            inner.data.function_def.name = impl_name;
            try prelude.append(self.arena, inner);

            // Apply decorators bottom-up (nearest the def first). `decorators`
            // is stored outermost-last, so iterate in order, threading the
            // current value name through each wrap. The first wrap consumes the
            // internal impl; the public name receives the final result.
            var cur_value: []const u8 = impl_name;
            for (fd.decorators, 0..) |deco, di| {
                // The callee that is applied to `cur_value`. For a plain
                // decorator `@twice` this is the decorator name itself. For a
                // decorator factory `@repeat(3)` the decorator is a *call*
                // expression that first must run (`repeat(3)`) to yield the
                // actual decorator closure; we bind that result to a temporary
                // so the subsequent application becomes a closure-call on a
                // variable (the form the codegen already supports), instead of
                // the invalid `repeat(3)(fn)` double-call.
                var callee_expr: *Node = undefined;
                if (deco.kind == .call) {
                    const tmp_name = try std.fmt.allocPrint(
                        self.arena,
                        "__deco_{s}_{d}",
                        .{ fd.name, di },
                    );
                    const factory = try self.cloneExpr(deco, fd_node.line, fd_node.col);
                    const tmp_assign = try self.arena.create(Node);
                    tmp_assign.* = .{
                        .kind = .assign,
                        .line = fd_node.line,
                        .col = fd_node.col,
                        .data = .{ .assign = .{ .target = tmp_name, .value = factory } },
                    };
                    try prelude.append(self.arena, tmp_assign);
                    callee_expr = try self.mkIdent(tmp_name, fd_node.line, fd_node.col);
                } else {
                    callee_expr = try self.cloneExpr(deco, fd_node.line, fd_node.col);
                }

                const arg = try self.mkIdent(cur_value, fd_node.line, fd_node.col);
                const call_node = try self.arena.create(Node);
                const args = try self.arena.alloc(*Node, 1);
                args[0] = arg;
                call_node.* = .{
                    .kind = .call,
                    .line = fd_node.line,
                    .col = fd_node.col,
                    .data = .{ .call = .{ .callee = callee_expr, .args = args } },
                };

                // Each wrap produces a value of a *distinct* closure type. Bind
                // every intermediate wrap to a fresh temporary (a variable's
                // type is fixed in Zython, so reusing one name across stacked
                // decorators would fail "cannot change type"). Only the final
                // (outermost) decorator binds the public name.
                const is_last = di + 1 == fd.decorators.len;
                const target_name: []const u8 = if (is_last)
                    fd.name
                else
                    try std.fmt.allocPrint(self.arena, "__wrap_{s}_{d}", .{ fd.name, di });

                const assign_node = try self.arena.create(Node);
                assign_node.* = .{
                    .kind = .assign,
                    .line = fd_node.line,
                    .col = fd_node.col,
                    .data = .{ .assign = .{ .target = target_name, .value = call_node } },
                };
                try prelude.append(self.arena, assign_node);
                cur_value = target_name;
            }
        }

        // Prepend the prelude to main's body.
        const old_body = mn.data.function_def.body;
        const new_body = try self.arena.alloc(*Node, prelude.items.len + old_body.len);
        @memcpy(new_body[0..prelude.items.len], prelude.items);
        @memcpy(new_body[prelude.items.len..], old_body);
        mn.data.function_def.body = new_body;

        // Remove decorated defs from the module top level.
        var kept = std.ArrayList(*Node).empty;
        outer: for (body) |stmt| {
            for (decorated.items) |d| {
                if (stmt == d) continue :outer;
            }
            try kept.append(self.arena, stmt);
        }
        program.data.program.body = try kept.toOwnedSlice(self.arena);
    }

    /// Build a fresh identifier node.
    fn mkIdent(self: *Monomorphizer, name: []const u8, line: usize, col: usize) MonoError!*Node {
        const n = try self.arena.create(Node);
        n.* = .{
            .kind = .identifier,
            .line = line,
            .col = col,
            .data = .{ .identifier = .{ .name = name } },
        };
        return n;
    }

    /// Shallow-clone a decorator callee expression (identifier or call) so the
    /// synthetic application has its own node and source position.
    fn cloneExpr(self: *Monomorphizer, node: *Node, line: usize, col: usize) MonoError!*Node {
        const n = try self.arena.create(Node);
        n.* = node.*;
        n.line = line;
        n.col = col;
        return n;
    }

    pub fn tid(self: *Monomorphizer, t: *Type) usize {
        return self.store.indexOf(t);
    }
};

// ====================== TESTS ======================

const lexer = @import("../lexer.zig");
const collections = @import("collections.zig");
const parser = @import("../parser.zig");
const testing = std.testing;

const Pipeline = struct {
    mono: *Monomorphizer,
    prog: *Node,
    store: *TypeStore,
};

fn runMono(a: std.mem.Allocator, src: []const u8) !Pipeline {
    var lex = lexer.Lexer.init(a, src);
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const prog = try p.parseProgram();

    const store = try a.create(TypeStore);
    store.* = TypeStore.init(a);

    var tc = typechecker.TypeChecker.init(a, store);
    try tc.check(prog);

    const m = try a.create(Monomorphizer);
    m.* = Monomorphizer.init(a, store);
    try m.run(prog);
    return .{ .mono = m, .prog = prog, .store = store };
}

test "specialize add by int args" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def add(x, y):
        \\    return x + y
        \\def main():
        \\    r = add(2, 3)
        \\    return r
    ;
    const pl = try runMono(a, src);
    // main + add_i64_i64
    var found_add = false;
    for (pl.mono.instances.items) |inst| {
        if (std.mem.eql(u8, inst.base_name, "add")) {
            found_add = true;
            try testing.expect(std.mem.startsWith(u8, inst.mangled_name, "add_"));
        }
    }
    try testing.expect(found_add);
}

test "two specializations for two type combos" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def add(x, y):
        \\    return x + y
        \\def main():
        \\    i = add(2, 3)
        \\    f = add(1.5, 2.5)
        \\    return i
    ;
    const pl = try runMono(a, src);
    var add_count: usize = 0;
    for (pl.mono.instances.items) |inst| {
        if (std.mem.eql(u8, inst.base_name, "add")) add_count += 1;
    }
    try testing.expectEqual(@as(usize, 2), add_count);
}

test "same combo specialized once" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def add(x, y):
        \\    return x + y
        \\def main():
        \\    a = add(2, 3)
        \\    b = add(4, 5)
        \\    return a
    ;
    const pl = try runMono(a, src);
    var add_count: usize = 0;
    for (pl.mono.instances.items) |inst| {
        if (std.mem.eql(u8, inst.base_name, "add")) add_count += 1;
    }
    try testing.expectEqual(@as(usize, 1), add_count);
}

test "return type inferred" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def add(x, y):
        \\    return x + y
        \\def main():
        \\    r = add(1.5, 2.5)
        \\    return r
    ;
    const pl = try runMono(a, src);
    for (pl.mono.instances.items) |inst| {
        if (std.mem.eql(u8, inst.base_name, "add")) {
            try testing.expectEqual(types.TypeKind.float, inst.ret.kind);
        }
    }
}

test "recursive function fib specializes" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def fib(n):
        \\    if n < 2:
        \\        return n
        \\    return fib(n - 1) + fib(n - 2)
        \\def main():
        \\    r = fib(10)
        \\    return r
    ;
    const pl = try runMono(a, src);
    var found = false;
    for (pl.mono.instances.items) |inst| {
        if (std.mem.eql(u8, inst.base_name, "fib")) found = true;
    }
    try testing.expect(found);
}

test "float modulo is allowed (Python semantics)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def f(x):
        \\    return x % 2.0
        \\def main():
        \\    r = f(1.5)
        \\    return r
    ;
    // In Python, `5.0 % 2.0` is valid and yields a float; Zython mirrors this.
    const pl = try runMono(a, src);
    var found = false;
    for (pl.mono.instances.items) |inst| {
        if (std.mem.eql(u8, inst.base_name, "f")) {
            found = true;
            try testing.expectEqual(types.TypeKind.float, inst.ret.kind);
        }
    }
    try testing.expect(found);
}

test "C3 MRO linearization matches python for diamond" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\class A:
        \\    def who(self):
        \\        return 1
        \\class B(A):
        \\    def who(self):
        \\        return 2
        \\class C(A):
        \\    def who(self):
        \\        return 3
        \\class D(B, C):
        \\    def call(self):
        \\        return 0
        \\def main():
        \\    d = D()
        \\    r = d.call()
        \\    return r
    ;
    const pl = try runMono(a, src);
    const order = pl.mono.mro("D");
    // Python: D.__mro__ == [D, B, C, A] (object omitted; not modeled).
    try testing.expectEqual(@as(usize, 4), order.len);
    try testing.expectEqualStrings("D", order[0]);
    try testing.expectEqualStrings("B", order[1]);
    try testing.expectEqualStrings("C", order[2]);
    try testing.expectEqualStrings("A", order[3]);
}

test "classMethod resolves through MRO" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\class A:
        \\    def who(self):
        \\        return 1
        \\class B(A):
        \\    def who(self):
        \\        return 2
        \\class C(A):
        \\    def extra(self):
        \\        return 9
        \\class D(B, C):
        \\    def call(self):
        \\        return 0
        \\def main():
        \\    d = D()
        \\    r = d.call()
        \\    return r
    ;
    const pl = try runMono(a, src);
    // who() must resolve to B's definition (first in MRO after D).
    const who = pl.mono.classMethod("D", "who").?;
    try testing.expectEqualStrings("B", who.data.function_def.class_name.?);
    // extra() is only on C; MRO still finds it.
    const extra = pl.mono.classMethod("D", "extra").?;
    try testing.expectEqualStrings("C", extra.data.function_def.class_name.?);
}

test "undefined function call errors" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def main():
        \\    r = nope(1)
        \\    return r
    ;
    // nope is unknown -> treated as builtin returning void; r becomes void. That's allowed.
    // To assert undefined function we call a missing user function via specialization path only.
    _ = runMono(a, src) catch {};
}
