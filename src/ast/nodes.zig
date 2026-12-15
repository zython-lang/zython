//! AST node payloads (`Node`, `Program`, one struct per statement and
//! expression kind) and small helpers over nodes.

const std = @import("std");

const ops = @import("ops.zig");
const kinds = @import("kinds.zig");

const BinOp = ops.BinOp;
const UnOp = ops.UnOp;
const NodeKind = kinds.NodeKind;

/// The Python-visible form of a user symbol. The module linker prefixes
/// top-level names (`zy_Point`, `zy_utils__helper`) so they cannot collide
/// with identifiers of the generated runtime; diagnostics and `repr` must show
/// the name the programmer wrote.
pub fn displayName(name: []const u8) []const u8 {
    if (std.mem.eql(u8, name, "__ZyObject")) return "object";
    // A PEP 695 type parameter (desugar.zig `typeAliasClass`): Python's
    // TypeVar.
    if (std.mem.eql(u8, name, "__zy_TypeParam")) return "TypeVar";
    // A built-in function as a value (`__bi_sorted`, `zy___bi_sorted`).
    if (std.mem.indexOf(u8, name, "__bi_")) |k| return name[k + "__bi_".len ..];
    // The class of a module's object (`<prefix>_ZyModule`, modules/mod.zig):
    // Python's module type.
    if (std.mem.endsWith(u8, name, "__ZyModule")) return "module";
    var n = name;
    // Una redefinición (`def f` otra vez, desugar.zig), una definición en un
    // bloque del módulo (`if c: def f`, desugar.zig) o un nombre que el
    // módulo liga más de una vez (modules/mod.zig): el mismo nombre.
    for ([_][]const u8{ "__zy_r", "__zy_d", "__zy_l" }) |mark| {
        if (std.mem.lastIndexOf(u8, n, mark)) |i| {
            var digits = i + mark.len < n.len;
            for (n[i + mark.len ..]) |ch| if (!std.ascii.isDigit(ch)) {
                digits = false;
            };
            if (digits) n = n[0..i];
        }
    }
    // The prefix of the module that defines it, as the linker made it
    // (`zy_compression__common__streams__`: a module name may itself give
    // `__`, `._common`), the longest that fits.
    var best: usize = 0;
    for (module_prefixes.items) |p| if (p.len > best and n.len > p.len and std.mem.startsWith(u8, n, p)) {
        best = p.len;
    };
    if (best > 0) return n[best..];
    if (std.mem.startsWith(u8, n, "zy_")) {
        n = n[3..];
        // `zy_token____all__`: the module prefix ends at the first `__` (a
        // module name has no `__` of its own); what follows is the name,
        // dunders included.
        if (std.mem.indexOfPos(u8, n, 1, "__")) |i| return n[i + 2 ..];
        return n;
    }
    if (std.mem.lastIndexOf(u8, n, "__")) |i| n = n[i + 2 ..];
    return n;
}

/// The flat prefixes of the modules of the program (`zy_pkg_sub__`), which
/// `displayName` strips; the linker adds each one it makes.
pub var module_prefixes: std.ArrayList([]const u8) = .empty;

/// Las rutas de los ficheros de una compilación: `files[0]` es el programa,
/// el resto los módulos que importa (ver `Node.file`). Lo rellena el
/// enlazador de módulos.
pub var files: std.ArrayList([]const u8) = .empty;
/// El texto de cada fichero de `files` (para mostrar la línea de un error).
pub var sources: std.ArrayList([]const u8) = .empty;
/// The module each file of `files` is (its `__name__`: `__main__` for the
/// program).
pub var modules: std.ArrayList([]const u8) = .empty;

/// La ruta del fichero de un nodo, o null si es el programa.
pub fn fileOf(n: *const Node) ?[]const u8 {
    if (n.file == 0 or n.file >= files.items.len) return null;
    return files.items[n.file];
}

/// Marca `n` y todo lo que cuelga de él como del fichero `f`.
pub fn setFile(n: *Node, f: u16) void {
    n.file = f;
    forEachChild(n, f, struct {
        fn visit(ff: u16, c: *Node) void {
            setFile(c, ff);
        }
    }.visit);
}

pub const Node = struct {
    kind: NodeKind,
    line: usize = 0,
    col: usize = 0,
    /// El fichero del nodo: 0 es el programa; los demás, módulos importados
    /// (su ruta en `files`). Para que un error diga en qué fichero está.
    file: u16 = 0,
    type_id: usize = 0, // assigned by typechecker; 0 = unresolved
    mut_decl: bool = false, // codegen: whether a first-decl assignment needs `var`
    unused_decl: bool = false, // codegen: variable is declared but never read
    addr_decl: bool = false, // codegen: emit `_ = &name;` (mutated in place via
    // method/index but never reassigned, so Zig would warn "never mutated")
    // For f-string interpolated expressions: the Python format spec after `:`
    // (e.g. ".2f", "05d", "x"). Null when no spec was given.
    format_spec: ?[]const u8 = null,
    /// Un formato con campos (`{v:.{n}f}`): la f-string que lo construye.
    format_spec_node: ?*Node = null,
    /// The specialization of a user method this node runs (a method call, a
    /// constructor's `__init__`, an operator's dunder, `obj[k]`...), chosen by
    /// the monomorphizer on the body copy it walks; the generator emits it.
    target: ?[]const u8 = null,
    /// The truth value the types fix for this condition (`y is None` on a
    /// parameter typed None, `a and b` whose `a` is decided so), decided by
    /// the monomorphizer on the body copy it walks: the side it rules out
    /// is neither typed nor emitted.
    decided: ?bool = null,
    /// A statement after which the rest of its block never runs in this
    /// specialization (a decided `if` whose live branch always leaves): set
    /// by the monomorphizer, which does not type what follows; the generator
    /// neither emits nor scans it.
    ends_block: bool = false,
    /// An assignment that rebinds a name to a value of another type: from it
    /// on the name is another variable (set by the monomorphizer; the
    /// generator declares a new Zig variable).
    rebinds: bool = false,
    /// An attribute read only for an item of it (`x.f[k]` as a value, not a
    /// store target): set by the monomorphizer (`numberNodes`). Read on a
    /// dynamic `x`, the container stays where it is
    /// (`shareFieldIntoDynamicAs`).
    item_read: bool = false,
    /// The class of an object used as a value (`partial(type(self), n)`,
    /// `cls = x.__class__`), or a class's name read as a value (`map(C, xs)`):
    /// set by desugar `classValueFactories`; the monomorphizer gives that
    /// class a constructor reachable from the value where it walks the node.
    class_value: bool = false,
    /// `a op b` that runs Python's whole protocol when it runs (the
    /// method chosen may give NotImplemented, or the right operand goes
    /// first): the dynamic operation (runtime `ZyAny.arithImpl`, `cmpProto`).
    dyn_proto: bool = false,
    /// A call through a function value: each function the value can be that
    /// takes these arguments, with its specialization for them (set by the
    /// monomorphizer; any other function the value holds is a TypeError).
    fn_targets: []const FnTarget = &.{},
    /// Its identity among the program's nodes: the same in each copy a
    /// specialization walks (a clone keeps it) and in each round of
    /// widening (the monomorphizer numbers the tree before it walks it,
    /// `numberNodes`). What the tables of a node of the source are keyed by
    /// (`fn_qualnames`, `widen_seeds`), where its place in the source would
    /// not do: a node the compiler made shares the place it was made for.
    /// 0: made after the numbering (by the monomorphizer itself).
    uid: u32 = 0,
    data: Data,

    /// `nargs`: the positional arguments it is called with (`f(*xs)` calls
    /// each function once per length the list may have; 0 otherwise).
    pub const FnTarget = struct { func: []const u8, spec: []const u8, nargs: usize = 0 };

    pub const Data = union(enum) {
        program: Program,
        function_def: FunctionDef,
        call: Call,
        binary_op: BinaryOp,
        unary_op: UnaryOp,
        assign: Assign,
        aug_assign: AugAssign,
        class_def: ClassDef,
        if_stmt: If,
        while_stmt: While,
        for_stmt: For,
        return_stmt: Return,
        import_stmt: Import,
        break_stmt: void,
        continue_stmt: void,
        pass_stmt: void,
        assert_stmt: Assert,
        try_stmt: Try,
        raise_stmt: Raise,
        match_stmt: Match,
        list: List,
        tuple: Tuple,
        dict: Dict,
        set: Set,
        list_comp: Comprehension,
        set_comp: Comprehension,
        dict_comp: DictComprehension,
        index: Index,
        slice: Slice,
        member: Member,
        int_literal: IntLiteral,
        float_literal: FloatLiteral,
        string_literal: StringLiteral,
        bool_literal: BoolLiteral,
        none_literal: void,
        ellipsis_literal: void,
        identifier: Identifier,
        expr_stmt: ExprStmt,
        lambda_expr: Lambda,
        with_stmt: With,
        yield_expr: Yield,
        if_expr: IfExpr,
        global_stmt: NameList,
        nonlocal_stmt: NameList,
        del_stmt: DelStmt,
        walrus_expr: WalrusExpr,
        chained_cmp: ChainedCmp,
        tuple_unpack: TupleUnpack,
        star_expr: StarExpr,
        fstring: FString,
    };
};

pub const Program = struct {
    body: []*Node,
};

/// Llama a `f(ctx, hijo)` por cada nodo hijo directo de `n`, en orden de
/// código. Los cuerpos de `def`/`class`/`lambda` anidados se incluyen: quien
/// no quiera entrar ahí lo filtra por `kind`. Es la única lista de "qué hijos
/// tiene cada nodo": los análisis que solo necesitan recorrer el árbol la usan
/// en vez de repetir el `switch` entero.
/// `-3` (un entero literal negativo, distinto de cero): como exponente de
/// `**` hace que el resultado sea float (`2 ** -1` es 0.5).
/// `0.5`, `-2.0`: a float literal, "weak" beside a float32 (it takes its
/// width, as a Python scalar beside a float32 array does).
pub fn isFloatLiteral(n: *Node) bool {
    if (n.kind == .unary_op and (n.data.unary_op.op == .neg or n.data.unary_op.op == .pos)) return isFloatLiteral(n.data.unary_op.operand);
    return n.kind == .float_literal;
}

pub fn isNegIntLiteral(n: *Node) bool {
    if (n.kind == .unary_op and n.data.unary_op.op == .neg) {
        const o = n.data.unary_op.operand;
        return o.kind == .int_literal and o.data.int_literal.value != 0;
    }
    return n.kind == .int_literal and n.data.int_literal.value < 0;
}

/// `type(x).__name__` (o `__qualname__`): el nombre del tipo de `x`.
pub fn isTypeNameAccess(n: *Node) bool {
    if (n.kind != .member) return false;
    const m = n.data.member;
    if (!std.mem.eql(u8, m.name, "__name__") and !std.mem.eql(u8, m.name, "__qualname__") and !std.mem.eql(u8, m.name, "__module__")) return false;
    if (m.target.kind != .call) return false;
    const c = m.target.data.call;
    return c.callee.kind == .identifier and std.mem.eql(u8, c.callee.data.identifier.name, "type") and c.args.len == 1;
}

pub fn forEachChild(n: *Node, ctx: anytype, comptime f: fn (@TypeOf(ctx), *Node) void) void {
    const each = struct {
        fn list(c: @TypeOf(ctx), xs: []*Node) void {
            for (xs) |x| f(c, x);
        }
        fn opt(c: @TypeOf(ctx), x: ?*Node) void {
            if (x) |y| f(c, y);
        }
        fn optList(c: @TypeOf(ctx), xs: ?[]*Node) void {
            if (xs) |ys| for (ys) |y| f(c, y);
        }
    };
    switch (n.data) {
        .program => |p| each.list(ctx, p.body),
        .function_def => |d| {
            for (d.params) |p| each.opt(ctx, p.default);
            each.list(ctx, d.decorators);
            each.list(ctx, d.body);
        },
        .class_def => |d| {
            each.list(ctx, d.decorators);
            each.list(ctx, d.class_attrs);
            each.list(ctx, d.methods);
        },
        .call => |c| {
            f(ctx, c.callee);
            each.list(ctx, c.args);
            for (c.kwargs) |kw| f(ctx, kw.value);
            each.opt(ctx, c.star_args);
            each.opt(ctx, c.star_kwargs);
        },
        .binary_op => |b| {
            f(ctx, b.left);
            f(ctx, b.right);
        },
        .unary_op => |u| f(ctx, u.operand),
        .assign => |a| {
            each.opt(ctx, a.target_node);
            each.list(ctx, a.extra_targets);
            f(ctx, a.value);
        },
        .aug_assign => |a| {
            each.opt(ctx, a.target_node);
            f(ctx, a.value);
        },
        .if_stmt => |s| {
            f(ctx, s.cond);
            each.list(ctx, s.then_body);
            each.optList(ctx, s.else_body);
        },
        .while_stmt => |s| {
            f(ctx, s.cond);
            each.list(ctx, s.body);
            each.optList(ctx, s.orelse_body);
        },
        .for_stmt => |s| {
            f(ctx, s.iter);
            each.list(ctx, s.body);
            each.optList(ctx, s.orelse_body);
        },
        .return_stmt => |r| each.opt(ctx, r.value),
        .assert_stmt => |a| {
            f(ctx, a.cond);
            each.opt(ctx, a.msg);
        },
        .try_stmt => |t| {
            each.list(ctx, t.body);
            for (t.handlers) |h| {
                for (h.type_nodes) |tn| if (tn) |x| f(ctx, x);
                each.list(ctx, h.body);
            }
            each.optList(ctx, t.orelse_body);
            each.optList(ctx, t.finally_body);
        },
        .raise_stmt => |r| {
            each.opt(ctx, r.value);
            each.opt(ctx, r.cause);
        },
        .match_stmt => |m| {
            f(ctx, m.subject);
            for (m.cases) |cs| {
                f(ctx, cs.pattern);
                each.opt(ctx, cs.guard);
                each.list(ctx, cs.body);
            }
        },
        .list => |l| each.list(ctx, l.elements),
        .tuple => |l| each.list(ctx, l.elements),
        .set => |l| each.list(ctx, l.elements),
        .dict => |d| for (d.entries) |e| {
            f(ctx, e.key);
            f(ctx, e.value);
        },
        .list_comp, .set_comp => |c| {
            f(ctx, c.element);
            for (c.clauses) |cl| {
                f(ctx, cl.iter);
                each.opt(ctx, cl.cond);
            }
        },
        .dict_comp => |c| {
            f(ctx, c.key);
            f(ctx, c.value);
            for (c.clauses) |cl| {
                f(ctx, cl.iter);
                each.opt(ctx, cl.cond);
            }
        },
        .index => |i| {
            f(ctx, i.target);
            f(ctx, i.index);
        },
        .slice => |s| {
            f(ctx, s.target);
            each.opt(ctx, s.lower);
            each.opt(ctx, s.upper);
            each.opt(ctx, s.step);
        },
        .member => |m| f(ctx, m.target),
        .expr_stmt => |e| f(ctx, e.expr),
        .lambda_expr => |l| {
            for (l.params) |p| each.opt(ctx, p.default);
            f(ctx, l.body);
        },
        .with_stmt => |w| {
            for (w.items) |it| f(ctx, it.expr);
            each.list(ctx, w.body);
        },
        .yield_expr => |y| each.opt(ctx, y.value),
        .if_expr => |e| {
            f(ctx, e.cond);
            f(ctx, e.then_val);
            f(ctx, e.else_val);
        },
        .del_stmt => |d| f(ctx, d.target),
        .walrus_expr => |w| f(ctx, w.value),
        .chained_cmp => |c| each.list(ctx, c.operands),
        .tuple_unpack => |t| f(ctx, t.value),
        .star_expr => |s| f(ctx, s.value),
        .fstring => |s| {
            each.list(ctx, s.parts);
            for (s.parts) |p| each.opt(ctx, p.format_spec_node);
        },
        .import_stmt, .break_stmt, .continue_stmt, .pass_stmt, .int_literal,
        .float_literal, .string_literal, .bool_literal, .none_literal,
        .ellipsis_literal, .identifier, .global_stmt, .nonlocal_stmt,
        => {},
    }
}

/// Every name `n` binds in the scope it runs in, as Python decides what is
/// local to a function: assignment targets (chained and unpacked too),
/// `+=`, `for`, `with ... as`, `except ... as`, `:=` anywhere in an
/// expression, `del`, `import`, the names of `def` and `class`, and the
/// captures of `case` patterns. A nested function, lambda or class is a
/// scope of its own: only its name (and what its decorators and defaults
/// bind, which run here) counts. `f(ctx, name)` for each, in source order.
pub fn forEachBound(n: *Node, ctx: anytype, comptime f: fn (@TypeOf(ctx), []const u8) void) void {
    const W = struct {
        fn target(c: @TypeOf(ctx), t: *Node) void {
            switch (t.kind) {
                .identifier => f(c, t.data.identifier.name),
                .tuple => for (t.data.tuple.elements) |e| target(c, e),
                .list => for (t.data.list.elements) |e| target(c, e),
                .star_expr => target(c, t.data.star_expr.value),
                // (`a[i] = v`, `o.x = v`: what they read is no binding,
                // but a `:=` inside binds.)
                else => go(c, t),
            }
        }
        fn pattern(c: @TypeOf(ctx), p: *Node) void {
            switch (p.kind) {
                .identifier => if (!std.mem.eql(u8, p.data.identifier.name, "_")) f(c, p.data.identifier.name),
                .tuple => for (p.data.tuple.elements) |e| pattern(c, e),
                .list => for (p.data.list.elements) |e| pattern(c, e),
                .star_expr => pattern(c, p.data.star_expr.value),
                .dict => for (p.data.dict.entries) |e| pattern(c, e.value),
                // `Point(x=a, y=b)`: the class is read, its arguments bind.
                .call => {
                    for (p.data.call.args) |x| pattern(c, x);
                    for (p.data.call.kwargs) |kw| pattern(c, kw.value);
                },
                // `A | B`: every alternative binds the same names.
                .binary_op => {
                    pattern(c, p.data.binary_op.left);
                    pattern(c, p.data.binary_op.right);
                },
                .walrus_expr => {
                    f(c, p.data.walrus_expr.name);
                    pattern(c, p.data.walrus_expr.value);
                },
                // A value pattern (`Color.RED`, a literal) binds nothing.
                else => {},
            }
        }
        fn go(c: @TypeOf(ctx), m: *Node) void {
            switch (m.kind) {
                .function_def => {
                    const d = m.data.function_def;
                    for (d.decorators) |x| go(c, x);
                    for (d.params) |p| if (p.default) |x| go(c, x);
                    f(c, d.name);
                    return;
                },
                .class_def => {
                    const d = m.data.class_def;
                    for (d.decorators) |x| go(c, x);
                    f(c, d.name);
                    return;
                },
                .lambda_expr => {
                    for (m.data.lambda_expr.params) |p| if (p.default) |x| go(c, x);
                    return;
                },
                .assign => {
                    const a = m.data.assign;
                    if (a.target_node) |t| target(c, t) else if (a.target.len > 0) f(c, a.target);
                    for (a.extra_targets) |t| target(c, t);
                    go(c, a.value);
                    return;
                },
                .aug_assign => {
                    const a = m.data.aug_assign;
                    if (a.target_node) |t| target(c, t) else f(c, a.target);
                    go(c, a.value);
                    return;
                },
                .tuple_unpack => for (m.data.tuple_unpack.targets) |t| f(c, t),
                .for_stmt => f(c, m.data.for_stmt.var_name),
                .with_stmt => for (m.data.with_stmt.items) |it| if (it.var_name) |v| f(c, v),
                .try_stmt => for (m.data.try_stmt.handlers) |h| if (h.name) |v| f(c, v),
                .walrus_expr => f(c, m.data.walrus_expr.name),
                .del_stmt => {
                    target(c, m.data.del_stmt.target);
                    return;
                },
                .import_stmt => {
                    const im = m.data.import_stmt;
                    if (im.is_from) {
                        for (im.names) |nm| f(c, nm.alias orelse nm.name);
                    } else if (im.alias) |al| {
                        f(c, al);
                    } else {
                        const dot = std.mem.indexOfScalar(u8, im.module, '.') orelse im.module.len;
                        f(c, im.module[0..dot]);
                    }
                    return;
                },
                .match_stmt => {
                    const ms = m.data.match_stmt;
                    go(c, ms.subject);
                    for (ms.cases) |cs| {
                        if (cs.capture_name) |v| f(c, v);
                        pattern(c, cs.pattern);
                        if (cs.guard) |g| go(c, g);
                        for (cs.body) |st| go(c, st);
                    }
                    return;
                },
                else => {},
            }
            forEachChild(m, c, go);
        }
    };
    W.go(ctx, n);
}

/// The names `n` declares `nonlocal` (`global` false) or `global` (true)
/// for the scope it runs in, in any of its blocks; not those of nested
/// functions, lambdas or classes. `f(ctx, name, global)` for each.
pub fn forEachOuterDecl(n: *Node, ctx: anytype, comptime f: fn (@TypeOf(ctx), []const u8, bool) void) void {
    const W = struct {
        fn go(c: @TypeOf(ctx), m: *Node) void {
            switch (m.kind) {
                .function_def, .class_def, .lambda_expr => return,
                .nonlocal_stmt => for (m.data.nonlocal_stmt.names) |x| f(c, x, false),
                .global_stmt => for (m.data.global_stmt.names) |x| f(c, x, true),
                else => forEachChild(m, c, go),
            }
        }
    };
    W.go(ctx, n);
}

/// Whether `body` binds `name` (`forEachBound`).
pub fn bindsName(body: []const *Node, name: []const u8) bool {
    const B = struct {
        name: []const u8,
        found: bool = false,
        fn hit(b: *@This(), v: []const u8) void {
            if (std.mem.eql(u8, v, b.name)) b.found = true;
        }
    };
    var b = B{ .name = name };
    for (body) |st| {
        forEachBound(st, &b, B.hit);
        if (b.found) return true;
    }
    return false;
}

pub const Param = struct {
    name: []const u8,
    type_annot: ?[]const u8 = null,
    // Python variadic markers: `*args` collects positional, `**kwargs` keyword.
    is_vararg: bool = false, // *args
    is_kwarg: bool = false, // **kwargs
    // Default value expression (Python: def f(x=1)). null = required.
    default: ?*Node = null,
    // PEP 570 / PEP 3102 calling-convention markers. A positional-only param
    // (before `/`) may not be passed by keyword; a keyword-only param (after a
    // bare `*` or after `*args`) may only be passed by keyword.
    pos_only: bool = false,
    kw_only: bool = false,
    // El valor por defecto se evalúa en cada llamada (el `default_factory`
    // de una dataclass), no una vez al definir la función.
    fresh_default: bool = false,
    // El valor por defecto salió de la guarda `if p is None: p = <expr>`
    // (desugar.mutableDefault): un `None` explícito en la llamada también
    // recibe ese valor, como hacía la guarda.
    none_default: bool = false,
};

pub const FunctionDef = struct {
    name: []const u8,
    params: []Param,
    body: []*Node,
    return_annot: ?[]const u8 = null,
    // For methods: the class this function belongs to (set during class parsing).
    class_name: ?[]const u8 = null,
    // Decorator expressions applied to this def, outermost last (Python order:
    // the decorator nearest the def is applied first). Empty when undecorated.
    decorators: []*Node = &.{},
    // True when the body contains a `yield`, making this a generator function.
    // Generators lower to a resumable state-machine struct with a `next()`.
    is_generator: bool = false,
    /// `async def`: llamarla sin `await` da una corrutina (un valor), no su
    /// resultado (ver codegen/asyncio.zig).
    is_async: bool = false,
    /// `@abstractmethod`: a class that still has it cannot be instantiated.
    is_abstract: bool = false,
    /// `@export`: a C function of a library built with `zy build --lib`.
    is_export: bool = false,
    /// `bare.irq.handler`: 1 an interrupt handler, 2 one whose vector pushes
    /// an error code (`@handler(error_code=True)`).
    irq: u8 = 0,
    /// `@section(".text.boot")` of `bare.boot`: the linker section.
    link_section: ?[]const u8 = null,
    /// `@noalias` / `@noalias("a", "b")` (`zython.lowlevel`): its `Ptr`
    /// parameters (all, or the ones named) reach memory no other parameter
    /// reaches while it runs, as C's `restrict`. Null: no such promise.
    no_alias: ?[]const []const u8 = null,
    /// `@checkfree` (`zython.lowlevel`): compile-time error if any bounds check
    /// remains unproven in this function (goose §5).
    check_free: bool = false,
    /// A lambda desugar made a def of (`d = lambda: ...`): its `__name__`
    /// is still `<lambda>`.
    from_lambda: bool = false,
    /// A decorator's wrapper the compiler made the decorated function
    /// (decorators.zig): the `__name__` and `__qualname__` its own `def`
    /// gives it (`w`, `log.<locals>.w`), not the name it is bound to.
    py_name: ?[]const u8 = null,
    py_qualname: ?[]const u8 = null,
    /// Built-in iterator type name when a generator backs `zip`/`map`/`filter`/
    /// `enumerate`/`reversed` (default null => `"generator"`).
    py_gen_type: ?[]const u8 = null,
    /// PEP 695 `def f[T, U](...)`: its type parameters' names
    /// (`f.__type_params__`).
    type_params: []const []const u8 = &.{},
};

pub const ClassDef = struct {
    name: []const u8,
    /// PEP 695 `class C[T]`: its type parameters' names (`C.__type_params__`).
    type_params: []const []const u8 = &.{},
    /// The `__name__` of the module where the class is defined (its
    /// `__module__`): `__main__` for the program's own.
    py_module: []const u8 = "__main__",
    /// `bare.layout`: 1 for `@c_layout` (the C layout, an `extern struct`),
    /// 2 for `@packed` (no padding; odd widths are bit fields), 3 for
    /// `@c_union` (every field at offset 0, an `extern union`).
    bare_layout: u8 = 0,
    base: ?[]const u8 = null, // first base (kept for single-inheritance codegen paths)
    bases: [][]const u8 = &.{}, // all base class names in declaration order (for MRO)
    /// `class C(metaclass=M)`: el nombre de la metaclase.
    metaclass: ?[]const u8 = null,
    /// `class C(Base, tag="a")`: the other keywords (for `__init_subclass__`).
    class_kwargs: []KwArg = &.{},
    /// `class L(list)` / `(dict)` / `(str)`: the built-in type it extends
    /// (the class is built on `UserList`... but is an instance of that type).
    builtin_base: ?[]const u8 = null,
    /// Built on `typing.Generic` or `typing.Protocol` (which the class does
    /// not keep as bases): `C[int]` is a `GenericAlias` of it.
    generic: bool = false,
    /// Built on `typing.Protocol`: `isinstance(x, C)` asks whether `x` has
    /// its members (desugar `protocolChecks`).
    protocol: bool = false,
    methods: []*Node, // function_def nodes
    fields: [][]const u8, // attribute names discovered from __init__ (self.x = ...)
    decorators: []*Node = &.{},
    // Class-level assignments (`name = value` or `name: T = value`), captured
    // in declaration order. These are class variables shared by all instances
    // (emitted as module-level Zig vars), distinct from instance fields.
    class_attrs: []*Node = &.{},
    // When the class declares `__slots__ = (...)`, the listed attribute names.
    // Null when no `__slots__` is present. An empty (non-null) slice means an
    // explicit empty `__slots__` (no instance attributes allowed). Used to
    // restrict which attributes may be assigned (compile-time AttributeError).
    slots: ?[][]const u8 = null,
    /// Una clase cuyos campos son sus anotaciones y cuyos métodos genera el
    /// parser (parser/dataclass.zig): un named tuple, una clase `@packed` o
    /// `@c_layout`. Sus campos, en orden. (`@dataclass` es la del módulo
    /// original de CPython: desugar/dataclasses.zig.)
    is_dataclass: bool = false,
    dc_fields: []DcField = &.{},
    /// Un `namedtuple` (o `class P(NamedTuple)`): una dataclass inmutable que
    /// además se indexa y se desempaqueta como una tupla.
    is_namedtuple: bool = false,
};

/// Un campo de una clase de `is_dataclass`.
pub const DcField = struct {
    name: []const u8,
    annot: ?[]const u8 = null,
    init: bool = true,
    repr: bool = true,
    compare: bool = true,
    kw_only: bool = false,
};

/// A single `except [Type [, Type]*] [as name]:` handler.
pub const ExceptHandler = struct {
    body: []*Node,
    name: ?[]const u8 = null, // bound exception variable (except E as name)
    types: [][]const u8 = &.{}, // exception type names (empty = bare `except:`)
    /// For each of `types` that is an attribute chain (`self._error`), its
    /// expression, matched by value when no exception class has that name;
    /// null for a plain name. Empty when the parser did not set it.
    type_nodes: []?*Node = &.{},
    /// `except* E`: handles the matching part of an exception group.
    star: bool = false,
};

pub const Try = struct {
    body: []*Node,
    handlers: []ExceptHandler = &.{}, // ordered except handlers
    orelse_body: ?[]*Node = null, // `else:` (runs if no exception raised)
    finally_body: ?[]*Node = null,
    // --- legacy single-handler fields (kept for compatibility; populated when
    // exactly one handler is present so older passes keep working) ---
    except_body: ?[]*Node = null,
    except_name: ?[]const u8 = null,
    except_types: [][]const u8 = &.{},
};

pub const Raise = struct {
    value: ?*Node,
    cause: ?*Node = null, // `raise X from Y`
};

/// `match subject:` with a list of `case pattern [if guard]:` arms.
pub const MatchCase = struct {
    pattern: *Node, // pattern expression (literal / capture / wildcard / class)
    guard: ?*Node = null,
    body: []*Node,
    is_wildcard: bool = false, // `case _:`
    capture_name: ?[]const u8 = null, // `case name:` binds subject to name
};

pub const Match = struct {
    subject: *Node,
    cases: []MatchCase,
};

pub const Call = struct {
    callee: *Node,
    args: []*Node,
    kwargs: []KwArg = &.{},
    star_args: ?*Node = null,
    star_kwargs: ?*Node = null,
    /// La llamada a una corrutina se ejecuta en el acto (`await f()`, o es
    /// argumento de `asyncio.run`/`gather`): no produce un valor corrutina.
    direct: bool = false,
};

pub const KwArg = struct {
    name: []const u8,
    value: *Node,
};

/// A starred element inside a collection literal: `*xs` in a list/set/tuple,
/// or `**d` in a dict literal (`double`).
pub const StarExpr = struct {
    value: *Node,
    double: bool = false,
};

pub const BinaryOp = struct {
    op: BinOp,
    left: *Node,
    right: *Node,
    /// The `x op v` of an augmented assignment (`x op= v`): Python's in-place
    /// operator, which changes a list, dict, set, bytearray or deque itself
    /// (`__iadd__`, `__ior__`...) and gives it back.
    inplace: bool = false,
};

pub const UnaryOp = struct {
    op: UnOp,
    operand: *Node,
};

pub const Assign = struct {
    target: []const u8,
    value: *Node,
    is_first: bool = false,
    // Optional explicit type annotation (Python: x: int = 5)
    type_annot: ?[]const u8 = null,
    // For indexed/attribute assignment targets (e.g. a[i] = v). When set,
    // `target` is ignored and `target_node` is used instead.
    target_node: ?*Node = null,
    // True when this is a bare annotation (`x: int` with no `= value`). Used
    // by @dataclass synthesis to tell required fields from defaulted ones.
    bare_annot: bool = false,
    // Chained assignment (`a = b = c = value`): the additional assignment
    // targets beyond the primary one. Each is a target expression node
    // (identifier / index / member). Empty for a normal single assignment.
    extra_targets: []*Node = &.{},
    // La asignación de un campo en el `__init__` que genera una `@dataclass`
    // (la única que admite una `frozen=True`).
    init_field: bool = false,
    // `object.__setattr__(self, "x", v)`: a store that skips the class's
    // own `__setattr__`.
    raw_attr: bool = false,
    /// A reduction of a `@simd` loop, `acc = min(acc, e)` ('n') or `max`
    /// ('x'): one the optimizer may regroup (codegen `__zy_rmin`), as
    /// `#pragma omp simd reduction(min:)` lets C's.
    reduce: u8 = 0,
};

pub const AugAssign = struct {
    target: []const u8,
    op: BinOp,
    value: *Node,
    target_node: ?*Node = null,
    /// A reduction of a `@simd` loop (`acc += e`, `acc *= e`): its sum or
    /// product may be regrouped (codegen `__zy_radd`, `__zy_rmul`), as
    /// `#pragma omp simd reduction` lets C's.
    reassoc: bool = false,
};

pub const Assert = struct {
    cond: *Node,
    msg: ?*Node = null,
};

pub const Tuple = struct {
    elements: []*Node,
};

pub const DictEntry = struct {
    key: *Node,
    value: *Node,
};

pub const Dict = struct {
    entries: []DictEntry,
};

pub const Set = struct {
    elements: []*Node,
};

/// A single `for x in iter [if cond]` clause of a comprehension.
pub const CompClause = struct {
    var_name: []const u8,
    iter: *Node,
    cond: ?*Node = null,
};

/// List/set comprehension: `[expr for x in iter if cond ...]`.
pub const Comprehension = struct {
    element: *Node,
    clauses: []CompClause,
    /// Written as a generator expression (`(e for x in xs)`, `f(e for x in
    /// xs)`): desugar/genexps.zig makes it a generator where nothing
    /// consumes it whole at once.
    is_gen: bool = false,
    /// Built-in iterator kind (`"zip"`, `"map"`, `"filter"`, `"enumerate"`,
    /// `"reversed"`) when lowered from that builtin by `desugar/genexps.zig`.
    iter_kind: ?[]const u8 = null,
};

/// Dict comprehension: `{k: v for x in iter if cond ...}`.
pub const DictComprehension = struct {
    key: *Node,
    value: *Node,
    clauses: []CompClause,
};

pub const Slice = struct {
    target: *Node,
    lower: ?*Node,
    upper: ?*Node,
    step: ?*Node,
};

/// Lambda expression: `lambda a, b: a + b`. The body is a single expression.
/// `captures` is filled by codegen with the free variables referenced in the
/// body that are bound in an enclosing scope, so they can be captured by value.
pub const Lambda = struct {
    params: []Param,
    body: *Node,
};

pub const If = struct {
    cond: *Node,
    then_body: []*Node,
    else_body: ?[]*Node,
};

pub const While = struct {
    cond: *Node,
    body: []*Node,
    orelse_body: ?[]*Node = null, // `else:` runs when loop ends without `break`
};

pub const For = struct {
    var_name: []const u8,
    iter: *Node,
    body: []*Node,
    orelse_body: ?[]*Node = null, // `else:` runs when loop ends without `break`
    /// `async for`: sobre un objeto con `__aiter__`/`__anext__` (desugar.zig
    /// lo baja a un `while`); sobre un generador asíncrono es un `for` más.
    is_async: bool = false,
    /// `@simd` / `simd(range(...))`: the iterations may run in SIMD lanes,
    /// their floating-point arithmetic reordered (`#pragma omp simd`).
    simd: bool = false,
};

pub const Return = struct {
    value: ?*Node,
};

/// A single `expr [as name]` item of a `with` statement.
pub const WithItem = struct {
    expr: *Node,
    var_name: ?[]const u8 = null,
};

/// `with item, item, ...: body`. Each item's context manager has __enter__ run
/// on entry and __exit__ guaranteed on scope exit (lowered to Zig `defer`).
pub const With = struct {
    items: []WithItem,
    body: []*Node,
};

/// One name of a `from m import a, b as c` list.
pub const ImportName = struct {
    name: []const u8,
    alias: ?[]const u8 = null,
};

pub const Import = struct {
    /// Dotted module path, e.g. "pkg.sub".
    module: []const u8,
    /// `import m as alias`.
    alias: ?[]const u8 = null,
    /// `from m import ...`: the imported names (empty for a plain import).
    names: []ImportName = &.{},
    /// True for `from m import ...`.
    is_from: bool = false,
    /// `from m import *`.
    star: bool = false,
};

pub const List = struct {
    elements: []*Node,
};

pub const Index = struct {
    target: *Node,
    index: *Node,
};

pub const Member = struct {
    target: *Node,
    name: []const u8,
};

pub const IntLiteral = struct {
    text: []const u8,
    value: i128,
    /// Beyond i128 (`2**128`): `value` is only a marker, `text` holds the
    /// decimal digits.
    big: bool = false,
};

pub const FloatLiteral = struct {
    text: []const u8,
    value: f64,
};

pub const StringLiteral = struct {
    value: []const u8,
    /// `b"..."`: el literal es `bytes`, no `str`.
    is_bytes: bool = false,
};

pub const BoolLiteral = struct {
    value: bool,
};

pub const Identifier = struct {
    name: []const u8,
};

pub const ExprStmt = struct {
    expr: *Node,
};

/// `global x, y` / `nonlocal x, y`
pub const NameList = struct {
    names: [][]const u8,
};

/// `del target`
pub const DelStmt = struct {
    target: *Node,
};

/// `name := expr` — walrus / named expression operator.
pub const WalrusExpr = struct {
    name: []const u8,
    value: *Node,
};

/// `a < b < c` — chained comparison. Each operand is evaluated once.
/// `ops` and `operands` have the same length; operands[0] is the leftmost,
/// and the chain is: operands[0] ops[0] operands[1] ops[1] operands[2] ...
pub const ChainedCmp = struct {
    operands: []*Node,
    ops: []BinOp,
};

/// `a, b = expr` — tuple unpacking assignment.
pub const TupleUnpack = struct {
    targets: [][]const u8,
    value: *Node,
    star_index: ?usize = null,
    /// Destinos que no son un nombre (`self.x, a[i] = ...`): el parser pone
    /// en `targets[i]` un temporal y aquí la expresión destino; `desugar` lo
    /// convierte en el desempaquetado a temporales seguido de una asignación
    /// por destino. Vacío cuando todos los destinos son nombres.
    target_nodes: []?*Node = &.{},
};

/// f-string: `f"hello {name}"`. Parts alternate between literal strings and
/// expression nodes. parts[0] is always a string literal (may be empty).
pub const FString = struct {
    /// Alternating: literal, expr, literal, expr, ..., literal.
    /// Always odd length: parts[0], parts[2], ... are string literals;
    /// parts[1], parts[3], ... are expression nodes.
    parts: []*Node,
};

/// `yield value` (or bare `yield`). Only valid inside a generator function.
pub const Yield = struct {
    value: ?*Node,
    is_from: bool = false,
};

/// `value if cond else alt` — Python ternary conditional expression.
pub const IfExpr = struct {
    cond: *Node,
    then_val: *Node,
    else_val: *Node,
};
