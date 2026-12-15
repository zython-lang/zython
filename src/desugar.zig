//! Reescrituras del AST previas al tipado.
//!
//! Son transformaciones fuente-a-fuente: convierten un idioma de Python en otro
//! que el resto del compilador ya entiende, sin tocar su significado. Se aplican
//! después de enlazar los módulos y antes del typechecker.

pub const std = @import("std");
pub const ast = @import("ast.zig");
pub const lexer = @import("lexer.zig");
pub const parser = @import("parser.zig");
pub const decorators = @import("decorators.zig");
pub const clone = @import("ast/clone.zig");
pub const Node = ast.Node;

/// Un error en el programa que una reescritura encontró (un patrón de
/// `case` inválido): lo imprime el CLI como los del typechecker.
pub const Diag = struct { msg: []const u8, line: usize, col: usize, file: u16 };
pub var diag: ?Diag = null;
/// `core_strict_noalloc = true` in build.zy: forbid implicit allocations in all
/// functions not explicitly decorated with `@boot_init`.
pub var core_strict_noalloc: bool = false;

/// Aplica todas las reescrituras al programa.
pub fn run(a: std.mem.Allocator, program: *Node) !void {
    // `a = b = v`: `t = v; a = t; b = t` (one value, each target bound as
    // an assignment of its own).
    try chainedAssigns(a, program);
    // A `def` or `class` inside a block of module code (`try: ... except:
    // def f`): a module definition under its own name, and the block binds
    // `f` to it.
    try moduleBlockDefs(a, program);
    // `class Movie(TypedDict)`: a type whose objects are dicts.
    try @import("desugar/classes.zig").typedDicts(a, program);
    // `Ptr[T](...)`, `Vec[T, N]`, `sizeof(T)`: the types as text, before any
    // pass takes `T` for a value.
    try lowlevelCalls(a, program);
    // `@gpu.kernel`: kernels leave the program; launches name them.
    try @import("desugar/gpu.zig").gpuKernels(a, program);
    try genThrows(a, program);
    // `(e for x in xs)` kept or passed on: a generator, as in Python.
    try @import("desugar/genexps.zig").lazyGenexps(a, program);
    // `zip`/`enumerate` of generators: generators too (mono picks them).
    try @import("desugar/functions_and_values.zig").lazyIterHelpers(a, program);
    // A `yield` inside an expression: taken out to the statement before.
    try @import("desugar/yield_lift.zig").liftYields(a, program);
    try @import("desugar/classes.zig").enumNewMethods(a, program);
    try localMethodAliases(a, program);
    try localTypeAliases(a, program);
    try tryElseYields(a, program);
    try liftNestedGenerators(a, program);
    // Una función redefinida (`def f` dos veces): cada versión con su nombre.
    try flattenConstIfs(a, program);
    try liftLocalClasses(a, program);
    threadSubclasses(program);
    try classBodyLocals(a, program);
    try classBodyFactories(a, program);
    captureDefaults(program);
    try chainedRebinds(a, program);
    // `def f(x): x = asarray(x)`: from there on another variable.
    try paramRebinds(a, program);
    try starDisplays(a, program);
    literalStarArgs(a, program);
    try redefinitions(a, program);
    try isinstanceRebinds(a, program);
    @import("desugar/functions_and_values.zig").getattrLiterals(a, program);
    try aliasNames(a, program);
    // Enumerations, as `EnumType` makes them (before their metaclass's
    // methods: the code it writes uses the class as EnumType's methods do).
    try enumClasses(a, program);
    try metaclassMethods(a, program);
    try metaclasses(a, program);
    try @import("desugar/classes.zig").reboundClassParams(a, program);
    try classTupleLoops(a, program);
    try abstractMethodsAttr(a, program);
    try abcRegister(a, program);
    try @import("desugar/classes.zig").protocolChecks(a, program);
    exitBuiltins(program);
    openTempStatements(a, program);
    zipGroups(a, program);
    growingTuples(a, program);
    try iterSentinel(a, program);
    try objectMethodAttrs(a, program);
    try classModuleAssign(a, program);
    try classOfName(a, program);
    try methodAliases(a, program);
    try instanceMethodOverrides(a, program);
    try propertyValues(a, program);
    try parLoops(a, program);
    // `with` sobre `@contextmanager`, `suppress`, `closing`, `nullcontext`
    // (antes que los decoradores: el de `contextmanager` se resuelve aquí).
    try contextlibWith(a, program);
    try withAsRebinds(a, program);
    try exitVarargs(a, program);
    try mroCalls(a, program);
    zigReservedNames(program);
    try localPrimitiveNames(a, program);
    try moduleRebinds(a, program);
    try @import("desugar/classes.zig").classBodyUnpacks(a, program);
    try classGetitem(a, program);
    try @import("desugar/classes.zig").slotsFromOtherClass(a, program);
    try descriptors(a, program);
    try newMethods(a, program);
    // (Before `generatorMethods` takes a generator method's body out of its
    // class: its calls of a method an object may hide are rewritten too.)
    try shadowedMethods(a, program);
    try generatorMethods(a, program);
    try cachedMethods(a, program);
    try builtinExcInitCalls(a, program);
    try builtinBaseData(a, program);
    try classValueFactories(a, program);
    try objectSuper(a, program);
    try @import("desugar/classes.zig").seqIterHelper(a, program);
    try classIntrospection(a, program);
    try @import("desugar/classes.zig").classBodyWrappedMethods(a, program);
    // (After it: what is left of `staticmethod(f)` / `classmethod(f)`.)
    try @import("desugar/classes.zig").descrWrapCalls(a, program);
    // Dynamic class method/attribute assignments (`C.m = f`, `setattr(C, ...)`)
    // are executed faithfully at runtime into `C`'s namespace so temporal
    // ordering, conditional branches, closures, and `del C.m` match CPython.
    // (Do NOT fold `C.m = f` statically into `cd.methods`.)
    try classReassigns(a, program);
    try classPropertyCalls(a, program);
    try @import("desugar/classes.zig").propertyCalls(a, program);
    try classMethodAliases(a, program);
    try classValuedAttrs(a, program);
    try mapBoundMethods(a, program);
    try functionDunders(a, program);
    try formatFields(a, program);
    // Los decoradores, lo primero: lo que producen es código normal.
    // Before the decorators: a TestCase's `@unittest.skip` class decorator
    // becomes its skip reason.
    try unittestMain(a, program);
    exportDecorators(a, program);
    try typeAliasClass(a, program);
    try sumObjsHelper(a, program);
    try dictOfHelper(a, program);
    try attrDecorators(a, program);
    try noallocCheck(a, program);
    decorators.run(a, program) catch |e| {
        if (decorators.diag) |d| diag = .{ .msg = d.msg, .line = d.line, .col = d.col, .file = d.file };
        return e;
    };
    // (After them: a decorator that reads the annotations, `@f.register`,
    // gets the function the `def` made, its `__annotate__` set.)
    try @import("desugar/functions_and_values.zig").annotateFunctions(a, program);
    try @import("desugar/functions_and_values.zig").annotateClasses(a, program);
    // (After them: a wrapper made a method may take `*args` first.)
    try @import("desugar/classes.zig").methodSelfInVarargs(a, program);
    // Again, for the `f = classmethod(f)` of a decorated nested def.
    try @import("desugar/classes.zig").descrWrapCalls(a, program);
    // (A function's attributes are its own dict now: runtime `__zy_fattrs`.)
    // Again, for the class attributes the decorators made (a method
    // decorated with a descriptor class).
    try descriptors(a, program);
    // Again, for what the decorators produced (`fn.__name__` in a wrapper).
    try functionDunders(a, program);
    try initSubclass(a, program);
    try classAttrAssigns(a, program);
    try asyncIters(a, program);
    try asyncFors(a, program);
    try pruneUnusedModuleClasses(a, program);
    unboundTypeMethodValues(program, a);
    try unboundMethodCalls(a, program);
    try immediateLambdas(a, &program.data.program.body);
    try lambdaDefs(a, &program.data.program.body);
    try lambdaValues(a, program);
    try @import("desugar/functions_and_values.zig").comprehensionClosures(a, program);
    try loopVarCells(a, program);
    var classes = std.StringHashMap(void).init(a);
    for (program.data.program.body) |st| {
        if (st.kind == .class_def) try classes.put(st.data.class_def.name, {});
    }
    try walkBody(a, &program.data.program.body, &classes);
    try boundBuiltinMethods(a, program);
    @import("desugar/functions_and_values.zig").builtinTypeValues(a, program);
    try builtinValues(a, program);
    try @import("desugar/functions_and_values.zig").nextDefaultHelper(a, program);
    // Again, for the wrappers of built-ins used as values just made
    // (`compiler = compile`).
    exitBuiltins(program);
    try partialDefs(a, program);
    try posOnlyKwargs(a, program);
    try noneOperands(a, program);
    starUnpackSources(a, program);
    try withInGenerators(a, program);
    objectAttrCalls(a, program);
    try exceptStar(a, program);
    try noneDefaultArgs(a, program);
    try delNames(a, program.data.program.body, false);
    try compScopes(a, program);
    try typeMethodCalls(a, program);
    try callableValues(a, program);
    try @import("desugar/functions_and_values.zig").typeMethodValues(a, program);
    try poolMethods(a, program);
    try reCalls(a, program);
    try docStrings(a, program);
    for (program.data.program.body) |st| subprocessText(a, st);
    for (program.data.program.body) |st| capiRewrite(a, st);
    var n: usize = 0;
    try loopVarsAfter(a, program.data.program.body, &n);
    var defs = std.StringHashMap(void).init(a);
    for (program.data.program.body) |st| switch (st.kind) {
        .function_def => try defs.put(st.data.function_def.name, {}),
        .class_def => try defs.put(st.data.class_def.name, {}),
        .assign => if (st.data.assign.target_node == null) try defs.put(st.data.assign.target, {}),
        else => {},
    };
    var mc = MapCtx{ .a = a, .defs = &defs };
    for (program.data.program.body) |st| mc.visit(st);
    var class_nodes = std.StringHashMap(*Node).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try class_nodes.put(st.data.class_def.name, st);
    var mt = MatchCtx{ .a = a, .classes = &class_nodes };
    for (program.data.program.body) |st| mt.visit(st);
    if (mt.err) |e| return e;
    foldConstants(a, program);
    try constProp(a, program);
    var it = InlineTemps{ .a = a };
    for (program.data.program.body) |st| it.visit(st);
}

/// `append = out.append` / `startswith = s.startswith` in a function, the
/// alias only ever called: each `append(x)` is `out.append(x)`. Only when
/// neither the alias nor the object it was read from is bound again in the
/// function (then the call reaches the same object the alias holds).
/// `class Worker(threading.Thread)`: the runtime's thread is no class of the
/// program, so such a class derives from `threading._ZyThreadBase`
/// (stdlib/_ext/threading.py), which runs the object's `run()` in a thread
/// of the runtime; `threading.Thread.__init__(self, ...)` in it is that
/// class's `__init__`.
fn threadSubclasses(program: *Node) void {
    const native = "__zy_threading_Thread";
    var base_name: ?[]const u8 = null;
    for (program.data.program.body) |st| if (st.kind == .class_def and std.mem.endsWith(u8, st.data.class_def.name, "_ZyThreadBase")) {
        base_name = st.data.class_def.name;
    };
    const bn = base_name orelse return;
    const R = struct {
        new: []const u8,
        fn go(r: *@This(), n: *Node) void {
            if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, native)) n.data.identifier.name = r.new;
            ast.forEachChild(n, r, go);
        }
    };
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = &st.data.class_def;
        var hit = false;
        for (cd.bases) |*b| if (std.mem.eql(u8, b.*, native)) {
            b.* = bn;
            hit = true;
        };
        if (cd.base) |b| if (std.mem.eql(u8, b, native)) {
            cd.base = bn;
            hit = true;
        };
        if (!hit) continue;
        var r = R{ .new = bn };
        for (cd.methods) |m| r.go(m);
    }
}

fn localMethodAliases(a: std.mem.Allocator, program: *Node) !void {
    const Fn = struct {
        a: std.mem.Allocator,
        err: ?anyerror = null,
        fn go(f: *@This(), n: *Node) void {
            if (n.kind == .function_def) f.func(n) catch |e| {
                f.err = e;
            };
            ast.forEachChild(n, f, go);
        }
        /// The root name of `x`, `x.a`, `x.a.b`; a text literal has none.
        fn root(e: *Node) ?[]const u8 {
            return switch (e.kind) {
                .identifier => e.data.identifier.name,
                .member => root(e.data.member.target),
                else => null,
            };
        }
        fn simple(e: *Node) bool {
            return switch (e.kind) {
                .identifier, .string_literal => true,
                .member => simple(e.data.member.target),
                else => false,
            };
        }
        /// The assignments of the function (in any block, not in nested
        /// functions) that could be aliases.
        fn candidates(a2: std.mem.Allocator, stmts: []*Node, out: *std.ArrayList(*Node)) !void {
            for (stmts) |st| switch (st.kind) {
                .assign => try out.append(a2, st),
                .if_stmt => {
                    try candidates(a2, st.data.if_stmt.then_body, out);
                    if (st.data.if_stmt.else_body) |eb| try candidates(a2, eb, out);
                },
                .while_stmt => try candidates(a2, st.data.while_stmt.body, out),
                .for_stmt => try candidates(a2, st.data.for_stmt.body, out),
                .with_stmt => try candidates(a2, st.data.with_stmt.body, out),
                .try_stmt => try candidates(a2, st.data.try_stmt.body, out),
                else => {},
            };
        }
        fn func(f: *@This(), fnode: *Node) !void {
            const body = fnode.data.function_def.body;
            var cands = std.ArrayList(*Node).empty;
            try candidates(f.a, body, &cands);
            for (cands.items) |st| {
                if (st.kind != .assign or st.data.assign.target_node != null or st.data.assign.extra_targets.len != 0) continue;
                const v = st.data.assign.value;
                if (v.kind != .member or !simple(v.data.member.target)) continue;
                const alias = st.data.assign.target;
                if (alias.len == 0) continue;
                // A parameter of that name, or anything else binding it.
                var bad = false;
                for (fnode.data.function_def.params) |p| if (std.mem.eql(u8, p.name, alias)) {
                    bad = true;
                };
                if (bad) continue;
                var c = Count{ .alias = alias, .root = root(v.data.member.target), .chain = v.data.member.target };
                for (body) |b| Count.go(&c, b);
                // The object may be a local bound once (`rawdata = self.rawdata`
                // and then `startswith = rawdata.startswith`).
                if (c.binds != 1 or c.other_uses != 0 or c.calls == 0 or c.root_binds > 1) continue;
                var r = Repl{ .a = f.a, .alias = alias, .with = v };
                for (body) |b| Repl.go(&r, b);
                if (r.err) |e| return e;
                st.kind = .pass_stmt;
                st.data = .{ .pass_stmt = {} };
            }
        }
        const Count = struct {
            alias: []const u8,
            root: ?[]const u8,
            chain: *Node,
            binds: u32 = 0,
            calls: u32 = 0,
            other_uses: u32 = 0,
            root_binds: u32 = 0,
            fn isAlias(c: *@This(), n: *Node) bool {
                return n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, c.alias);
            }
            fn bindsName(c: *@This(), name: []const u8) void {
                if (std.mem.eql(u8, name, c.alias)) c.binds += 1;
                if (c.root) |r| if (std.mem.eql(u8, name, r)) {
                    c.root_binds += 1;
                };
            }
            fn go(c: *@This(), n: *Node) void {
                switch (n.kind) {
                    .assign => {
                        const as = n.data.assign;
                        if (as.target_node) |tn| {
                            // `self.items = ...` when the alias is `self.items.append`.
                            if (tn.kind == .member and c.chain.kind == .member and std.mem.eql(u8, tn.data.member.name, c.chain.data.member.name)) c.root_binds += 1;
                        } else c.bindsName(as.target);
                        for (as.extra_targets) |t| if (t.kind == .identifier) c.bindsName(t.data.identifier.name);
                    },
                    .aug_assign => if (n.data.aug_assign.target_node == null) c.bindsName(n.data.aug_assign.target),
                    .for_stmt => c.bindsName(n.data.for_stmt.var_name),
                    .tuple_unpack => for (n.data.tuple_unpack.targets) |t| c.bindsName(t),
                    .walrus_expr => c.bindsName(n.data.walrus_expr.name),
                    .global_stmt, .nonlocal_stmt => {
                        const names = if (n.kind == .global_stmt) n.data.global_stmt.names else n.data.nonlocal_stmt.names;
                        for (names) |nm| if (std.mem.eql(u8, nm, c.alias)) {
                            c.binds += 10;
                        };
                    },
                    .function_def => for (n.data.function_def.params) |p| c.bindsName(p.name),
                    .call => if (c.isAlias(n.data.call.callee)) {
                        c.calls += 1;
                        for (n.data.call.args) |x| Count.go(c, x);
                        for (n.data.call.kwargs) |kw| Count.go(c, kw.value);
                        if (n.data.call.star_args) |x| Count.go(c, x);
                        if (n.data.call.star_kwargs) |x| Count.go(c, x);
                        return;
                    },
                    .identifier => if (c.isAlias(n)) {
                        c.other_uses += 1;
                    },
                    else => {},
                }
                ast.forEachChild(n, c, Count.go);
            }
        };
        const Repl = struct {
            a: std.mem.Allocator,
            alias: []const u8,
            with: *Node,
            err: ?anyerror = null,
            fn go(r: *@This(), n: *Node) void {
                if (n.kind == .call) {
                    const ce = n.data.call.callee;
                    if (ce.kind == .identifier and std.mem.eql(u8, ce.data.identifier.name, r.alias)) {
                        const m = @import("ast/clone.zig").node(r.a, r.with) catch |e| {
                            r.err = e;
                            return;
                        };
                        m.line = ce.line;
                        m.col = ce.col;
                        n.data.call.callee = m;
                    }
                }
                ast.forEachChild(n, r, Repl.go);
            }
        };
    };
    var f = Fn{ .a = a };
    for (program.data.program.body) |st| Fn.go(&f, st);
    if (f.err) |e| return e;
}

/// `try: A / except E: B / else: C` with a `yield` in `C` (and no
/// `finally`): `ok = False; try: A; ok = True / except E: B; if ok: C`.
/// The same thing (an exception in `C` is not caught by `except E`), in the
/// form the generator state machine handles.
fn tryElseYields(a: std.mem.Allocator, program: *Node) !void {
    const V = struct {
        a: std.mem.Allocator,
        n: usize = 0,
        err: ?anyerror = null,
        fn hasYield(n: *Node) bool {
            const H = struct {
                found: bool = false,
                fn go(h: *@This(), x: *Node) void {
                    if (h.found) return;
                    switch (x.kind) {
                        .yield_expr => {
                            h.found = true;
                            return;
                        },
                        .function_def, .class_def, .lambda_expr => return,
                        else => {},
                    }
                    ast.forEachChild(x, h, @This().go);
                }
            };
            var h = H{};
            H.go(&h, n);
            return h.found;
        }
        fn body(v: *@This(), stmts: *[]*Node) !void {
            var out = std.ArrayList(*Node).empty;
            var changed = false;
            for (stmts.*) |st| {
                if (st.kind == .try_stmt and st.data.try_stmt.orelse_body != null and st.data.try_stmt.finally_body == null) {
                    const ob = st.data.try_stmt.orelse_body.?;
                    var y = false;
                    for (ob) |x| if (hasYield(x)) {
                        y = true;
                    };
                    if (y) {
                        const flag = try std.fmt.allocPrint(v.a, "__zy_tryok{d}", .{v.n});
                        v.n += 1;
                        try out.append(v.a, try v.assignBool(st, flag, false));
                        const t = &st.data.try_stmt;
                        t.body = try std.mem.concat(v.a, *Node, &.{ t.body, &.{try v.assignBool(st, flag, true)} });
                        t.orelse_body = null;
                        try out.append(v.a, st);
                        const cond = try v.a.create(Node);
                        cond.* = .{ .kind = .identifier, .line = st.line, .col = st.col, .file = st.file, .data = .{ .identifier = .{ .name = flag } } };
                        const ifn = try v.a.create(Node);
                        ifn.* = .{ .kind = .if_stmt, .line = st.line, .col = st.col, .file = st.file, .data = .{ .if_stmt = .{ .cond = cond, .then_body = ob, .else_body = null } } };
                        try out.append(v.a, ifn);
                        changed = true;
                        continue;
                    }
                }
                try out.append(v.a, st);
            }
            if (changed) stmts.* = try out.toOwnedSlice(v.a);
        }
        fn assignBool(v: *@This(), at: *Node, name: []const u8, val: bool) !*Node {
            const lit = try v.a.create(Node);
            lit.* = .{ .kind = .bool_literal, .line = at.line, .col = at.col, .file = at.file, .data = .{ .bool_literal = .{ .value = val } } };
            const asn = try v.a.create(Node);
            asn.* = .{ .kind = .assign, .line = at.line, .col = at.col, .file = at.file, .data = .{ .assign = .{ .target = name, .value = lit } } };
            return asn;
        }
        fn go(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, go);
            const r = switch (n.kind) {
                .function_def => v.body(&n.data.function_def.body),
                .for_stmt => v.body(&n.data.for_stmt.body),
                .while_stmt => v.body(&n.data.while_stmt.body),
                .if_stmt => blk: {
                    v.body(&n.data.if_stmt.then_body) catch |e| break :blk e;
                    if (n.data.if_stmt.else_body) |*eb| break :blk v.body(eb);
                },
                .try_stmt => v.body(&n.data.try_stmt.body),
                .with_stmt => v.body(&n.data.with_stmt.body),
                else => {},
            };
            r catch |e| {
                v.err = e;
            };
        }
    };
    var v = V{ .a = a };
    for (program.data.program.body) |st| V.go(&v, st);
    if (v.err) |e| return e;
}

/// `(_ for _ in ()).throw(e)`, the idiom that raises inside a lambda: a call
/// to `def __zy_throw(e): raise e`. Also `next(<generator expression>)`.
fn genThrows(a: std.mem.Allocator, program: *Node) !void {
    const V = struct {
        a: std.mem.Allocator,
        used: bool = false,
        fn go(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, go);
            // `next(x for x in xs if c)`: the generator expression is built as
            // a list, so `next(iter(...))`.
            if (n.kind == .call and n.data.call.callee.kind == .identifier and std.mem.eql(u8, n.data.call.callee.data.identifier.name, "next") and
                n.data.call.args.len >= 1 and n.data.call.args[0].kind == .list_comp)
            {
                const g = n.data.call.args[0];
                const it = v.a.create(Node) catch return;
                it.* = .{ .kind = .identifier, .line = g.line, .col = g.col, .file = g.file, .data = .{ .identifier = .{ .name = "iter" } } };
                const args = v.a.alloc(*Node, 1) catch return;
                args[0] = g;
                const c = v.a.create(Node) catch return;
                c.* = .{ .kind = .call, .line = g.line, .col = g.col, .file = g.file, .data = .{ .call = .{ .callee = it, .args = args } } };
                n.data.call.args[0] = c;
                return;
            }
            if (n.kind != .call or n.data.call.args.len != 1 or n.data.call.kwargs.len != 0) return;
            const cal = n.data.call.callee;
            if (cal.kind != .member or !std.mem.eql(u8, cal.data.member.name, "throw") or cal.data.member.target.kind != .list_comp) return;
            const id = v.a.create(Node) catch return;
            id.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = "__zy_throw" } } };
            n.data.call.callee = id;
            v.used = true;
        }
    };
    var v = V{ .a = a };
    for (program.data.program.body) |st| V.go(&v, st);
    if (!v.used) return;
    const at = program.data.program.body[0];
    const ev = try a.create(Node);
    ev.* = .{ .kind = .identifier, .line = at.line, .col = at.col, .file = at.file, .data = .{ .identifier = .{ .name = "e" } } };
    const r = try a.create(Node);
    r.* = .{ .kind = .raise_stmt, .line = at.line, .col = at.col, .file = at.file, .data = .{ .raise_stmt = .{ .value = ev } } };
    const body = try a.alloc(*Node, 1);
    body[0] = r;
    const ps = try a.alloc(ast.Param, 1);
    ps[0] = .{ .name = "e" };
    const f = try a.create(Node);
    f.* = .{ .kind = .function_def, .line = at.line, .col = at.col, .file = at.file, .data = .{ .function_def = .{ .name = "__zy_throw", .params = ps, .body = body } } };
    program.data.program.body = try std.mem.concat(a, *Node, &.{ &.{f}, program.data.program.body });
}

/// `locals()` in a class body: the class's namespace so far, as a dict of
/// the names its body assigned before (`b = locals()["a"] + 1`), with
/// `__module__` and `__qualname__` first as CPython fills them.
fn classBodyLocals(a: std.mem.Allocator, program: *Node) !void {
    const W = struct {
        a: std.mem.Allocator,
        names: *std.ArrayList([]const u8),
        cls: []const u8,
        fn go(w: *@This(), n: *Node) void {
            if (n.kind == .lambda_expr or n.kind == .function_def or n.kind == .class_def) return;
            if (n.kind == .call and n.data.call.args.len == 0 and n.data.call.callee.kind == .identifier and
                std.mem.eql(u8, n.data.call.callee.data.identifier.name, "locals"))
            {
                w.replace(n) catch {};
                return;
            }
            ast.forEachChild(n, w, go);
        }
        fn str(w: *@This(), at: *Node, v: []const u8) !*Node {
            const x = try w.a.create(Node);
            x.* = .{ .kind = .string_literal, .line = at.line, .col = at.col, .file = at.file, .data = .{ .string_literal = .{ .value = v } } };
            return x;
        }
        fn replace(w: *@This(), n: *Node) !void {
            var es = std.ArrayList(ast.DictEntry).empty;
            try es.append(w.a, .{ .key = try w.str(n, "__module__"), .value = try w.str(n, "__main__") });
            try es.append(w.a, .{ .key = try w.str(n, "__qualname__"), .value = try w.str(n, ast.displayName(w.cls)) });
            for (w.names.items) |nm| {
                const id = try w.a.create(Node);
                id.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = nm } } };
                try es.append(w.a, .{ .key = try w.str(n, nm), .value = id });
            }
            n.kind = .dict;
            n.data = .{ .dict = .{ .entries = es.items } };
        }
    };
    for (program.data.program.body) |st| {
        if (st.kind != .class_def) continue;
        const cd = &st.data.class_def;
        var names = std.ArrayList([]const u8).empty;
        var w = W{ .a = a, .names = &names, .cls = cd.name };
        for (cd.class_attrs) |ca| {
            W.go(&w, ca);
            if (ca.kind == .assign and ca.data.assign.target_node == null) try names.append(a, ca.data.assign.target);
        }
    }
}

/// A generator defined inside a function or method (`def g(m): ... yield`,
/// in any block): it becomes a module-level generator that takes the names
/// it reads from the enclosing function as its first arguments, and `g`
/// a function that makes it (`def g(m): return __zy_gen0_g(x, self, m)`),
/// called or used as a value like any other. Not when `g` assigns those
/// names (`nonlocal`) or the enclosing function binds them again after the
/// `def` (the generator reads them while it runs).
/// The functions `liftNestedGenerators` left in place of a nested async
/// generator: they make it (an async generator, not a coroutine).
var agen_makers: std.AutoHashMapUnmanaged(*Node, void) = .empty;

fn liftNestedGenerators(a: std.mem.Allocator, program: *Node) !void {
    agen_makers = .empty;
    const fv = @import("desugar/functions_and_values.zig");
    const L = struct {
        a: std.mem.Allocator,
        lifted: std.ArrayList(*Node) = .empty,
        n: usize = 0,
        fn usedNames(x: *Node, out: *fv.NameSet) void {
            const U = struct {
                out: *fv.NameSet,
                fn go(u: *@This(), y: *Node) void {
                    if (y.kind == .identifier) u.out.put(y.data.identifier.name, {}) catch {};
                    ast.forEachChild(y, u, @This().go);
                }
            };
            var u = U{ .out = out };
            U.go(&u, x);
        }
        fn hasNonlocal(x: *Node) bool {
            const H = struct {
                found: bool = false,
                fn go(h: *@This(), y: *Node) void {
                    if (y.kind == .nonlocal_stmt or y.kind == .global_stmt) h.found = true;
                    ast.forEachChild(y, h, @This().go);
                }
            };
            var h = H{};
            H.go(&h, x);
            return h.found;
        }
        /// Uses of `name` that are not the callee of a call.
        fn valueUses(stmts: []*Node, name: []const u8) usize {
            const C = struct {
                name: []const u8,
                n: usize = 0,
                fn go(c: *@This(), y: *Node) void {
                    if (y.kind == .call and y.data.call.callee.kind == .identifier and std.mem.eql(u8, y.data.call.callee.data.identifier.name, c.name)) {
                        for (y.data.call.args) |x| @This().go(c, x);
                        for (y.data.call.kwargs) |kw| @This().go(c, kw.value);
                        if (y.data.call.star_args) |x| @This().go(c, x);
                        if (y.data.call.star_kwargs) |x| @This().go(c, x);
                        return;
                    }
                    if (y.kind == .identifier and std.mem.eql(u8, y.data.identifier.name, c.name)) c.n += 1;
                    ast.forEachChild(y, c, @This().go);
                }
            };
            var c = C{ .name = name };
            for (stmts) |st| C.go(&c, st);
            return c.n;
        }
        /// Binding sites of `name` in `stmts` (deep, not inside nested
        /// functions).
        fn bindingCount(stmts: []*Node, name: []const u8) usize {
            var n: usize = 0;
            for (stmts) |st| {
                if (fv.bindsDeep(st, name)) n += 1;
            }
            return n;
        }
        fn func(l: *@This(), f: *Node) !void {
            const fd = &f.data.function_def;
            try l.block(fd, fd.body, &.{});
        }
        /// The generators defined in `body` (a block of `fd`, at any depth).
        /// `after`: what can run after `body` finishes (the rest of each
        /// enclosing block, a whole enclosing loop).
        fn block(l: *@This(), fd: *ast.FunctionDef, body: []*Node, after: []const []*Node) anyerror!void {
            var cands = std.ArrayList(Cand).empty;
            for (body, 0..) |g, bi| {
                const later = try std.mem.concat(l.a, []*Node, &.{ after, &.{body[bi + 1 ..]} });
                const loop_later = try std.mem.concat(l.a, []*Node, &.{ later, &.{body[bi .. bi + 1]} });
                switch (g.kind) {
                    .if_stmt => {
                        try l.block(fd, g.data.if_stmt.then_body, later);
                        if (g.data.if_stmt.else_body) |eb| try l.block(fd, eb, later);
                        continue;
                    },
                    .for_stmt => {
                        try l.block(fd, g.data.for_stmt.body, loop_later);
                        continue;
                    },
                    .while_stmt => {
                        try l.block(fd, g.data.while_stmt.body, loop_later);
                        continue;
                    },
                    .try_stmt => {
                        try l.block(fd, g.data.try_stmt.body, later);
                        for (g.data.try_stmt.handlers) |h| try l.block(fd, h.body, later);
                        if (g.data.try_stmt.orelse_body) |ob| try l.block(fd, ob, later);
                        if (g.data.try_stmt.finally_body) |fb| try l.block(fd, fb, later);
                        continue;
                    },
                    .with_stmt => {
                        try l.block(fd, g.data.with_stmt.body, later);
                        continue;
                    },
                    .function_def => {},
                    else => continue,
                }
                const gd = g.data.function_def;
                if (!gd.is_generator or gd.decorators.len != 0) continue;
                // `nonlocal n` in it: `n` a cell it and the function share
                // (`cellify`), when the function binds it only by `n = v`
                // and `n op= v`; else it stays where it is.
                if (hasNonlocal(g)) {
                    if (!try l.cellifyNonlocals(fd, g)) continue;
                }
                // What can run after the `def`: its block's rest, and what
                // follows the block unless that rest always leaves
                // (`return select`).
                const leaves = for (body[bi + 1 ..]) |st| {
                    if (st.kind == .return_stmt or st.kind == .raise_stmt) break true;
                } else false;
                const reach: []const []*Node = if (leaves) &.{body[bi + 1 ..]} else later;
                try cands.append(l.a, .{ .g = g, .reach = reach, .free = fv.NameSet.init(l.a), .calls = fv.NameSet.init(l.a) });
            }
            if (cands.items.len == 0) return;
            // The enclosing function's own names.
            var outer = fv.NameSet.init(l.a);
            for (fd.params) |p| try outer.put(p.name, {});
            try fv.boundNames(l.a, fd.body, &outer);
            for (fd.body) |st| if (st.kind == .function_def) try outer.put(st.data.function_def.name, {});
            // The generators of this block that may call each other (and
            // themselves) by name: each `def` the only binding of its name.
            // Lifted together, such a call is a call of the lifted copy.
            var group = fv.NameSet.init(l.a);
            for (cands.items) |c| {
                const name = c.g.data.function_def.name;
                var defs: usize = 0;
                for (body) |st| if (st.kind == .function_def and std.mem.eql(u8, st.data.function_def.name, name)) {
                    defs += 1;
                };
                const is_param = for (fd.params) |p| {
                    if (std.mem.eql(u8, p.name, name)) break true;
                } else false;
                // (Its own `def` is its one binding.)
                if (defs == 1 and !is_param and bindingCount(fd.body, name) == 1) try group.put(name, {});
            }
            // Which ones can be lifted, and the names each one receives:
            // its own free names and those of the ones it calls.
            while (true) {
                var changed = false;
                for (cands.items) |*c| if (!c.out) {
                    if (!try analyze(l, c, &outer, &group)) {
                        drop(c, &group);
                        changed = true;
                    }
                };
                if (changed) continue;
                var grew = true;
                while (grew) {
                    grew = false;
                    for (cands.items) |*c| if (!c.out) for (c.calls.keys()) |cn| {
                        const d = findCand(cands.items, cn) orelse continue;
                        for (d.free.keys()) |f| if (!c.free.m.contains(f)) {
                            try c.free.put(f, {});
                            grew = true;
                        };
                    };
                }
                // Bound again by what can run after the `def`: the
                // generator, which reads it while it runs, sees the value it
                // has then. Bound only by `u = v` / `u op= v`, the name
                // becomes a cell the function and the generator share
                // (`cellify`); else the generator stays where it is.
                for (cands.items) |*c| if (!c.out) for (c.free.keys()) |u| {
                    const rebound = for (c.reach) |sl| {
                        if (bindingCount(sl, u) > 0) break true;
                    } else false;
                    if (rebound) {
                        if (cellable(fd, u)) {
                            try outer.put(try l.cellify(fd, u), {});
                        } else drop(c, &group);
                        changed = true;
                        break;
                    }
                };
                if (!changed) break;
            }
            for (cands.items) |*c| if (!c.out) {
                c.lname = try std.fmt.allocPrint(l.a, "__zy_gen{d}_{s}", .{ l.n, c.g.data.function_def.name });
                l.n += 1;
            };
            for (cands.items) |*c| if (!c.out) try l.lift(c, cands.items);
        }
        /// Whether `fd` binds `u` only by `u = v` and `u op= v` (and as a
        /// parameter), never `nonlocal`/`global` anywhere in it.
        fn cellable(fd: *ast.FunctionDef, u: []const u8) bool {
            return cellableWith(fd, u, null);
        }
        /// The same, the bindings of `shared` (a nested generator that
        /// declares `u` nonlocal) made through the cell too.
        fn cellableWith(fd: *ast.FunctionDef, u: []const u8, shared: ?*Node) bool {
            const C = struct {
                u: []const u8,
                shared: ?*Node = null,
                ok: bool = true,
                fn names(c: *@This(), v: []const u8) void {
                    if (std.mem.eql(u8, v, c.u)) c.ok = false;
                }
                fn go(c: *@This(), n: *Node) void {
                    if (!c.ok) return;
                    if (c.shared == n) return;
                    switch (n.kind) {
                        .nonlocal_stmt => for (n.data.nonlocal_stmt.names) |x| c.names(x),
                        .global_stmt => for (n.data.global_stmt.names) |x| c.names(x),
                        .assign => {
                            const a2 = n.data.assign;
                            const simple = a2.target_node == null and a2.extra_targets.len == 0;
                            if (!simple) {
                                var b = @This(){ .u = c.u };
                                ast.forEachBound(n, &b, @This().names);
                                if (!b.ok) c.ok = false;
                            }
                        },
                        .aug_assign => {},
                        // (Its own scope: what it binds is its own.)
                        .function_def, .lambda_expr, .class_def => {
                            var b = @This(){ .u = c.u };
                            ast.forEachBound(n, &b, @This().names);
                            if (!b.ok) c.ok = false;
                        },
                        else => {
                            var b = @This(){ .u = c.u };
                            const own_bind = switch (n.kind) {
                                // (`for u in it:` stores each item in the cell:
                                // `cellify`'s `forTarget`.)
                                .for_stmt => !std.mem.eql(u8, n.data.for_stmt.var_name, c.u),
                                .tuple_unpack, .with_stmt, .try_stmt, .walrus_expr, .del_stmt, .import_stmt, .match_stmt => true,
                                else => false,
                            };
                            if (own_bind) {
                                ast.forEachBound(n, &b, @This().names);
                                if (!b.ok) c.ok = false;
                            }
                        },
                    }
                    ast.forEachChild(n, c, @This().go);
                }
            };
            var c = C{ .u = u, .shared = shared };
            for (fd.body) |st| C.go(&c, st);
            return c.ok;
        }
        /// The names the generator `g` (defined in `fd`) declares
        /// `nonlocal`, each made a cell they share; its `nonlocal` goes
        /// away. False (nothing changed): one that can't be.
        fn cellifyNonlocals(l: *@This(), fd: *ast.FunctionDef, g: *Node) !bool {
            var names = std.ArrayList([]const u8).empty;
            for (g.data.function_def.body) |st| if (st.kind == .nonlocal_stmt) try names.appendSlice(l.a, st.data.nonlocal_stmt.names);
            // (Only at its top level: a deeper one is another function's.)
            if (names.items.len == 0 or hasDeepNonlocal(g)) return false;
            for (names.items) |u| if (!cellableWith(fd, u, g)) return false;
            for (names.items) |u| _ = try l.cellifyWith(fd, u, g);
            var kept = std.ArrayList(*Node).empty;
            for (g.data.function_def.body) |st| if (st.kind != .nonlocal_stmt) try kept.append(l.a, st);
            g.data.function_def.body = kept.items;
            return true;
        }
        /// A `nonlocal`/`global` below the top level of `g` (in a function
        /// it defines, a block).
        fn hasDeepNonlocal(g: *Node) bool {
            const H = struct {
                found: bool = false,
                fn go(h: *@This(), y: *Node) void {
                    if (y.kind == .nonlocal_stmt or y.kind == .global_stmt) h.found = true;
                    ast.forEachChild(y, h, @This().go);
                }
            };
            var h = H{};
            for (g.data.function_def.body) |st| {
                if (st.kind == .nonlocal_stmt) continue;
                H.go(&h, st);
            }
            return h.found;
        }
        /// `u` in `fd` (its reads, its `u = v`, `u op= v`, those of the
        /// functions inside that read it) as the field of a cell made when
        /// `fd` starts (`__zy_cellN_u = __zy_CellN()`, a class of its own so
        /// its field has the type `u` has); a parameter starts it. The name of
        /// the cell.
        fn cellify(l: *@This(), fd: *ast.FunctionDef, u: []const u8) ![]const u8 {
            return l.cellifyWith(fd, u, null);
        }
        fn cellifyWith(l: *@This(), fd: *ast.FunctionDef, u: []const u8, shared: ?*Node) ![]const u8 {
            const k = l.n;
            l.n += 1;
            const cell = try std.fmt.allocPrint(l.a, "__zy_cell{d}_{s}", .{ k, u });
            const is_param = for (fd.params) |p| {
                if (std.mem.eql(u8, p.name, u)) break true;
            } else false;
            const src = try std.fmt.allocPrint(l.a, "class __zy_Cell{d}:\n    pass\n{s} = __zy_Cell{d}()\n{s}", .{ k, cell, k, if (is_param) try std.fmt.allocPrint(l.a, "{s}.v = {s}\n", .{ cell, u }) else "" });
            var lex = lexer.Lexer.init(l.a, src);
            const toks = try lex.tokenize();
            var p = parser.Parser.init(l.a, toks);
            const prog = try p.parseProgram();
            const body = prog.data.program.body;
            try l.lifted.append(l.a, body[0]);
            const R = struct {
                a: std.mem.Allocator,
                u: []const u8,
                cell: []const u8,
                shared: ?*Node = null,
                n_for: usize = 0,
                err: ?anyerror = null,
                fn forTarget(r: *@This(), n: *Node) !void {
                    const tmp = try std.fmt.allocPrint(r.a, "__zy_cfor{d}_{s}", .{ r.n_for, r.u });
                    r.n_for += 1;
                    n.data.for_stmt.var_name = tmp;
                    const asn = try r.a.create(Node);
                    asn.* = .{ .kind = .assign, .line = n.line, .col = n.col, .file = n.file, .data = .{ .assign = .{ .target = "", .value = try mkId(r.a, n, tmp), .target_node = try r.field(n) } } };
                    n.data.for_stmt.body = try std.mem.concat(r.a, *Node, &.{ &.{asn}, n.data.for_stmt.body });
                }
                fn field(r: *@This(), at: *Node) !*Node {
                    const t = try mkId(r.a, at, r.cell);
                    const m = try r.a.create(Node);
                    m.* = .{ .kind = .member, .line = at.line, .col = at.col, .file = at.file, .data = .{ .member = .{ .target = t, .name = "v" } } };
                    return m;
                }
                fn bindsHere(r: *@This(), n: *Node) bool {
                    var b = struct {
                        u: []const u8,
                        hit: bool = false,
                        fn f(x: *@This(), v: []const u8) void {
                            if (std.mem.eql(u8, v, x.u)) x.hit = true;
                        }
                    }{ .u = r.u };
                    switch (n.kind) {
                        .function_def => {
                            for (n.data.function_def.params) |pp| if (std.mem.eql(u8, pp.name, r.u)) return true;
                            for (n.data.function_def.body) |st| ast.forEachBound(st, &b, @TypeOf(b).f);
                        },
                        .lambda_expr => for (n.data.lambda_expr.params) |pp| if (std.mem.eql(u8, pp.name, r.u)) return true,
                        .list_comp, .set_comp => for (n.data.list_comp.clauses) |cl| if (clauseBinds(cl.var_name, r.u)) return true,
                        .dict_comp => for (n.data.dict_comp.clauses) |cl| if (clauseBinds(cl.var_name, r.u)) return true,
                        else => {},
                    }
                    return b.hit;
                }
                fn clauseBinds(v: []const u8, name: []const u8) bool {
                    var it = std.mem.tokenizeAny(u8, v, ", ()");
                    while (it.next()) |x| if (std.mem.eql(u8, x, name)) return true;
                    return false;
                }
                fn go(r: *@This(), n: *Node) void {
                    if (r.err != null) return;
                    switch (n.kind) {
                        // (A scope of its own that binds the name: its own.)
                        .function_def, .lambda_expr, .list_comp, .set_comp, .dict_comp, .class_def => if (n.kind != .class_def and n != r.shared and r.bindsHere(n)) return,
                        // `for u in it:` (the generator's, `u` nonlocal): a
                        // name of its own, stored in the cell first thing.
                        .for_stmt => if (std.mem.eql(u8, n.data.for_stmt.var_name, r.u)) {
                            r.forTarget(n) catch |e| {
                                r.err = e;
                                return;
                            };
                        },
                        .identifier => if (std.mem.eql(u8, n.data.identifier.name, r.u)) {
                            const f = r.field(n) catch |e| {
                                r.err = e;
                                return;
                            };
                            n.* = f.*;
                            return;
                        },
                        .assign => if (n.data.assign.target_node == null and std.mem.eql(u8, n.data.assign.target, r.u)) {
                            n.data.assign.target_node = r.field(n) catch |e| {
                                r.err = e;
                                return;
                            };
                            n.data.assign.type_annot = null;
                            n.data.assign.is_first = false;
                        },
                        .aug_assign => if (n.data.aug_assign.target_node == null and std.mem.eql(u8, n.data.aug_assign.target, r.u)) {
                            n.data.aug_assign.target_node = r.field(n) catch |e| {
                                r.err = e;
                                return;
                            };
                        },
                        else => {},
                    }
                    ast.forEachChild(n, r, @This().go);
                }
            };
            var r = R{ .a = l.a, .u = u, .cell = cell, .shared = shared };
            for (fd.body) |st| R.go(&r, st);
            if (r.err) |e| return e;
            fd.body = try std.mem.concat(l.a, *Node, &.{ body[1..], fd.body });
            return cell;
        }
        const Cand = struct {
            g: *Node,
            reach: []const []*Node,
            /// The enclosing function's names it reads (passed to the copy).
            free: fv.NameSet,
            /// The generators of its group it calls.
            calls: fv.NameSet,
            /// Stays where it is.
            out: bool = false,
            lname: []const u8 = "",
        };
        fn drop(c: *Cand, group: *fv.NameSet) void {
            c.out = true;
            _ = group.m.swapRemove(c.g.data.function_def.name);
        }
        fn findCand(cands: []Cand, name: []const u8) ?*Cand {
            for (cands) |*c| if (!c.out and std.mem.eql(u8, c.g.data.function_def.name, name)) return c;
            return null;
        }
        /// Its own free names and the calls of its group; false: it reads
        /// a name it can't take along.
        fn analyze(l: *@This(), c: *Cand, outer: *fv.NameSet, group: *fv.NameSet) !bool {
            const gd = c.g.data.function_def;
            c.free = fv.NameSet.init(l.a);
            c.calls = fv.NameSet.init(l.a);
            var own = fv.NameSet.init(l.a);
            for (gd.params) |p| try own.put(p.name, {});
            try fv.boundNames(l.a, gd.body, &own);
            var used = fv.NameSet.init(l.a);
            for (gd.body) |st| usedNames(st, &used);
            var defaults = std.ArrayList(*Node).empty;
            for (gd.params) |p| if (p.default) |d| {
                usedNames(d, &used);
                try defaults.append(l.a, d);
            };
            for (used.keys()) |u| {
                if (own.m.contains(u) or !outer.m.contains(u)) continue;
                if (group.m.contains(u)) {
                    // Only called (a call of its lifted copy).
                    if (valueUses(gd.body, u) != 0 or valueUses(defaults.items, u) != 0) return false;
                    try c.calls.put(u, {});
                    continue;
                }
                if (std.mem.eql(u8, u, gd.name)) return false; // recursive, its name bound elsewhere too
                try c.free.put(u, {});
            }
            return true;
        }
        /// The generator, at module level, receiving its free names first:
        /// `def lname(free..., params...)`; in its place, a function that
        /// makes it: `def g(params...): return lname(free..., params...)`.
        fn lift(l: *@This(), c: *Cand, cands: []Cand) !void {
            const g = c.g;
            const gd = g.data.function_def;
            const free = c.free.keys();
            const ps = try l.a.alloc(ast.Param, free.len + gd.params.len);
            for (free, 0..) |fname, k| ps[k] = .{ .name = fname };
            for (gd.params, 0..) |p, k| ps[free.len + k] = p;
            const ng = try l.a.create(Node);
            ng.* = g.*;
            ng.data.function_def.name = c.lname;
            ng.data.function_def.params = ps;
            ng.data.function_def.class_name = null;
            var own = fv.NameSet.init(l.a);
            for (gd.params) |p| try own.put(p.name, {});
            try fv.boundNames(l.a, gd.body, &own);
            var group_calls = GroupCalls{ .a = l.a, .cands = cands, .own = &own };
            for (gd.body) |st| try group_calls.go(st);
            try l.lifted.append(l.a, ng);
            const args = try l.a.alloc(*Node, free.len + gd.params.len);
            var star: ?*Node = null;
            var dstar: ?*Node = null;
            var kwargs = std.ArrayList(ast.KwArg).empty;
            var na: usize = 0;
            for (free) |fname| {
                args[na] = try mkId(l.a, g, fname);
                na += 1;
            }
            for (gd.params) |p| {
                const id = try mkId(l.a, g, p.name);
                if (p.is_vararg) star = id else if (p.is_kwarg) dstar = id else if (p.kw_only) try kwargs.append(l.a, .{ .name = p.name, .value = id }) else {
                    args[na] = id;
                    na += 1;
                }
            }
            const call = try l.a.create(Node);
            call.* = .{ .kind = .call, .line = g.line, .col = g.col, .file = g.file, .data = .{ .call = .{ .callee = try mkId(l.a, g, c.lname), .args = args[0..na], .kwargs = kwargs.items, .star_args = star, .star_kwargs = dstar } } };
            const ret = try l.a.create(Node);
            ret.* = .{ .kind = .return_stmt, .line = g.line, .col = g.col, .file = g.file, .data = .{ .return_stmt = .{ .value = call } } };
            const wbody = try l.a.alloc(*Node, 1);
            wbody[0] = ret;
            g.data.function_def.body = wbody;
            g.data.function_def.is_generator = false;
            // Calling an `async def` with `yield` gives the generator
            // itself, not a coroutine: the function that makes it is
            // a plain one (`asyncIters` knows it by `agen_makers`).
            if (gd.is_async) try agen_makers.put(l.a, g, {});
            g.data.function_def.is_async = false;
        }
        /// In a lifted body, `name(args...)` of a generator lifted with it
        /// → `lname(free..., args...)` (its free names are among the
        /// caller's).
        const GroupCalls = struct {
            a: std.mem.Allocator,
            cands: []Cand,
            /// The lifted function's own names (not the group's).
            own: *fv.NameSet,
            err: ?anyerror = null,
            fn go(c: *@This(), y: *Node) !void {
                c.visit(y);
                if (c.err) |e| return e;
            }
            fn visit(c: *@This(), y: *Node) void {
                // A nested function with a parameter of such a name has its own.
                if (y.kind == .function_def) for (y.data.function_def.params) |p| {
                    if (findCand(c.cands, p.name) != null) return;
                };
                if (y.kind == .call and y.data.call.callee.kind == .identifier and !c.own.m.contains(y.data.call.callee.data.identifier.name)) {
                    if (findCand(c.cands, y.data.call.callee.data.identifier.name)) |d| c.rewrite(y, d) catch |e| {
                        c.err = e;
                    };
                }
                ast.forEachChild(y, c, @This().visit);
            }
            fn rewrite(c: *@This(), y: *Node, d: *Cand) !void {
                const cd = &y.data.call;
                const free = d.free.keys();
                const args = try c.a.alloc(*Node, free.len + cd.args.len);
                for (free, 0..) |fname, k| args[k] = try mkId(c.a, y, fname);
                @memcpy(args[free.len..], cd.args);
                cd.args = args;
                cd.callee = try mkId(c.a, cd.callee, d.lname);
            }
        };
        fn mkId(a2: std.mem.Allocator, at: *Node, name: []const u8) !*Node {
            const id = try a2.create(Node);
            id.* = .{ .kind = .identifier, .line = at.line, .col = at.col, .file = at.file, .data = .{ .identifier = .{ .name = name } } };
            return id;
        }
        fn go(l: *@This(), y: *Node) void {
            if (y.kind == .function_def) l.func(y) catch {};
            ast.forEachChild(y, l, @This().go);
        }
    };
    var l = L{ .a = a };
    for (program.data.program.body) |st| L.go(&l, st);
    if (l.lifted.items.len > 0)
        program.data.program.body = try std.mem.concat(a, *Node, &.{ program.data.program.body, l.lifted.items });
}

/// `cls = type(x)` in a function, `cls` only read as `cls.__name__`,
/// `cls.__qualname__` or `cls.__module__`: those are `type(x).__name__`...
/// (`x` and `cls` bound nowhere else in the function).
fn localTypeAliases(a: std.mem.Allocator, program: *Node) !void {
    const T = struct {
        a: std.mem.Allocator,
        err: ?anyerror = null,
        fn isTypeCall(v: *Node) bool {
            return v.kind == .call and v.data.call.callee.kind == .identifier and
                std.mem.eql(u8, v.data.call.callee.data.identifier.name, "type") and
                v.data.call.args.len == 1 and v.data.call.args[0].kind == .identifier and v.data.call.kwargs.len == 0;
        }
        fn go(t: *@This(), n: *Node) void {
            if (n.kind == .function_def) t.func(n) catch |e| {
                t.err = e;
            };
            ast.forEachChild(n, t, @This().go);
        }
        fn func(t: *@This(), f: *Node) !void {
            const fd = f.data.function_def;
            for (fd.body) |st| {
                if (st.kind != .assign or st.data.assign.target_node != null or st.data.assign.extra_targets.len != 0) continue;
                const v = st.data.assign.value;
                // Also `sup = super(C, self)` read only as `sup.m(...)`,
                // `sup.x`: each use is the `super(...)` itself.
                const is_super = isSuperCall(v);
                if (!isTypeCall(v) and !is_super) continue;
                const alias = st.data.assign.target;
                const xname: []const u8 = if (!is_super) v.data.call.args[0].data.identifier.name else if (v.data.call.args.len == 2 and v.data.call.args[1].kind == .identifier) v.data.call.args[1].data.identifier.name else "";
                var c = C{ .alias = alias, .x = xname, .any_attr = is_super };
                for (fd.body) |b| C.go(&c, b);
                if (c.alias_binds != 1 or c.x_binds != 0 or c.other != 0 or c.attr == 0) continue;
                var r = R{ .a = t.a, .alias = alias, .with = v };
                for (fd.body) |b| R.go(&r, b);
                if (r.err) |e| return e;
                st.kind = .pass_stmt;
                st.data = .{ .pass_stmt = {} };
            }
        }
        /// `super()` or `super(C, obj)`.
        fn isSuperCall(v: *Node) bool {
            return v.kind == .call and v.data.call.callee.kind == .identifier and
                std.mem.eql(u8, v.data.call.callee.data.identifier.name, "super") and
                (v.data.call.args.len == 0 or v.data.call.args.len == 2) and v.data.call.kwargs.len == 0;
        }
        /// `getattr(cls, "__module__", d)`: the attribute name.
        fn getattrOf(n: *Node, alias: []const u8) ?[]const u8 {
            const cl = n.data.call;
            if (cl.callee.kind != .identifier or !std.mem.eql(u8, cl.callee.data.identifier.name, "getattr")) return null;
            if (cl.args.len < 2 or cl.args[0].kind != .identifier or !std.mem.eql(u8, cl.args[0].data.identifier.name, alias)) return null;
            if (cl.args[1].kind != .string_literal or !typeAttr(cl.args[1].data.string_literal.value)) return null;
            return cl.args[1].data.string_literal.value;
        }
        fn typeAttr(name: []const u8) bool {
            return std.mem.eql(u8, name, "__name__") or std.mem.eql(u8, name, "__qualname__") or std.mem.eql(u8, name, "__module__");
        }
        const C = struct {
            alias: []const u8,
            x: []const u8,
            /// Any attribute is one it stands for (a `super(...)`).
            any_attr: bool = false,
            alias_binds: u32 = 0,
            x_binds: u32 = 0,
            attr: u32 = 0,
            other: u32 = 0,
            fn bind(c: *@This(), nm: []const u8) void {
                if (std.mem.eql(u8, nm, c.alias)) c.alias_binds += 1;
                if (std.mem.eql(u8, nm, c.x)) c.x_binds += 1;
            }
            fn go(c: *@This(), n: *Node) void {
                switch (n.kind) {
                    .assign => if (n.data.assign.target_node == null) c.bind(n.data.assign.target),
                    .aug_assign => if (n.data.aug_assign.target_node == null) c.bind(n.data.aug_assign.target),
                    .for_stmt => c.bind(n.data.for_stmt.var_name),
                    .tuple_unpack => for (n.data.tuple_unpack.targets) |tg| c.bind(tg),
                    .walrus_expr => c.bind(n.data.walrus_expr.name),
                    .member => if (n.data.member.target.kind == .identifier and std.mem.eql(u8, n.data.member.target.data.identifier.name, c.alias)) {
                        if (c.any_attr or typeAttr(n.data.member.name)) c.attr += 1 else c.other += 1;
                        return;
                    },
                    .call => if (getattrOf(n, c.alias) != null) {
                        c.attr += 1;
                        return;
                    },
                    .identifier => if (std.mem.eql(u8, n.data.identifier.name, c.alias)) {
                        c.other += 1;
                    },
                    else => {},
                }
                ast.forEachChild(n, c, @This().go);
            }
        };
        const R = struct {
            a: std.mem.Allocator,
            alias: []const u8,
            with: *Node,
            err: ?anyerror = null,
            fn go(r: *@This(), n: *Node) void {
                if (n.kind == .call) if (getattrOf(n, r.alias)) |an| {
                    const tgt = clone.node(r.a, r.with) catch |e| {
                        r.err = e;
                        return;
                    };
                    n.kind = .member;
                    n.data = .{ .member = .{ .target = tgt, .name = an } };
                    return;
                };
                if (n.kind == .member and n.data.member.target.kind == .identifier and std.mem.eql(u8, n.data.member.target.data.identifier.name, r.alias)) {
                    n.data.member.target = clone.node(r.a, r.with) catch |e| {
                        r.err = e;
                        return;
                    };
                    return;
                }
                ast.forEachChild(n, r, @This().go);
            }
        };
    };
    var t = T{ .a = a };
    for (program.data.program.body) |st| T.go(&t, st);
    if (t.err) |e| return e;
}

// ── Re-exported from the parts in `desugar/` ──
// classes.zig
pub const redefinitions = @import("desugar/classes.zig").redefinitions;
pub const classGetitem = @import("desugar/classes.zig").classGetitem;
pub const descriptors = @import("desugar/classes.zig").descriptors;
pub const cachedMethods = @import("desugar/classes.zig").cachedMethods;
pub const shadowedMethods = @import("desugar/classes.zig").shadowedMethods;
pub const builtinExcInitCalls = @import("desugar/classes.zig").builtinExcInitCalls;
pub const builtinBaseData = @import("desugar/classes.zig").builtinBaseData;
pub const classValueFactories = @import("desugar/classes.zig").classValueFactories;
pub const objectSuper = @import("desugar/classes.zig").objectSuper;
pub const classValuedAttrs = @import("desugar/classes.zig").classValuedAttrs;
pub const classMethodAliases = @import("desugar/classes.zig").classMethodAliases;
pub const classPropertyCalls = @import("desugar/classes.zig").classPropertyCalls;
pub const classIntrospection = @import("desugar/classes.zig").classIntrospection;
pub const classMethodAssigns = @import("desugar/classes.zig").classMethodAssigns;
pub const classReassigns = @import("desugar/classes.zig").classReassigns;
pub const instanceMethodOverrides = @import("desugar/classes.zig").instanceMethodOverrides;
pub const mroCalls = @import("desugar/classes.zig").mroCalls;
pub const exitVarargs = @import("desugar/classes.zig").exitVarargs;
pub const withAsRebinds = @import("desugar/loops_and_scopes.zig").withAsRebinds;
pub const mapBoundMethods = @import("desugar/functions_and_values.zig").mapBoundMethods;
pub const functionDunders = @import("desugar/functions_and_values.zig").functionDunders;
pub const formatFields = @import("desugar/functions_and_values.zig").formatFields;
pub const unboundTypeMethodValues = @import("desugar/functions_and_values.zig").unboundTypeMethodValues;
pub const generatorMethods = @import("desugar/classes.zig").generatorMethods;
pub const newMethods = @import("desugar/classes.zig").newMethods;
pub const classTupleLoops = @import("desugar/classes.zig").classTupleLoops;
pub const abstractMethodsAttr = @import("desugar/classes.zig").abstractMethodsAttr;
pub const unboundMethodCalls = @import("desugar/classes.zig").unboundMethodCalls;
pub const pruneUnusedModuleClasses = @import("desugar/classes.zig").pruneUnusedModuleClasses;
pub const enumClasses = @import("desugar/classes.zig").enumClasses;
pub const initSubclass = @import("desugar/classes.zig").initSubclass;
pub const classAttrAssigns = @import("desugar/classes.zig").classAttrAssigns;
pub const hasReturn = @import("desugar/classes.zig").hasReturn;
pub const docOf = @import("desugar/classes.zig").docOf;
pub const classDoc = @import("desugar/classes.zig").classDoc;
pub const docStrings = @import("desugar/classes.zig").docStrings;
// functions_and_values.zig
pub const lambdaDefs = @import("desugar/functions_and_values.zig").lambdaDefs;
pub const isCopyCapture = @import("desugar/functions_and_values.zig").isCopyCapture;
pub const lambdaValues = @import("desugar/functions_and_values.zig").lambdaValues;
pub const loopVarCells = @import("desugar/functions_and_values.zig").loopVarCells;
pub const bindsDeep = @import("desugar/functions_and_values.zig").bindsDeep;
pub const builtinValues = @import("desugar/functions_and_values.zig").builtinValues;
pub const boundBuiltinMethods = @import("desugar/functions_and_values.zig").boundBuiltinMethods;
pub const openTempStatements = @import("desugar/functions_and_values.zig").openTempStatements;
pub const zipGroups = @import("desugar/functions_and_values.zig").zipGroups;
pub const growingTuples = @import("desugar/functions_and_values.zig").growingTuples;
pub const iterSentinel = @import("desugar/functions_and_values.zig").iterSentinel;
pub const objectMethodAttrs = @import("desugar/functions_and_values.zig").objectMethodAttrs;
pub const partialDefs = @import("desugar/functions_and_values.zig").partialDefs;
pub const posOnlyKwargs = @import("desugar/functions_and_values.zig").posOnlyKwargs;
pub const objectAttrCalls = @import("desugar/functions_and_values.zig").objectAttrCalls;
pub const noneOperands = @import("desugar/functions_and_values.zig").noneOperands;
pub const literalStarArgs = @import("desugar/functions_and_values.zig").literalStarArgs;
pub const immediateLambdas = @import("desugar/functions_and_values.zig").immediateLambdas;
pub const callableValues = @import("desugar/functions_and_values.zig").callableValues;
pub const typeMethodCalls = @import("desugar/functions_and_values.zig").typeMethodCalls;
pub const zigReservedNames = @import("desugar/functions_and_values.zig").zigReservedNames;
pub const localPrimitiveNames = @import("desugar/functions_and_values.zig").localPrimitiveNames;
pub const moduleRebinds = @import("desugar/functions_and_values.zig").moduleRebinds;
pub const NameSet = @import("desugar/functions_and_values.zig").NameSet;
pub const boundNames = @import("desugar/functions_and_values.zig").boundNames;
// exceptions_and_with.zig
pub const exceptStar = @import("desugar/exceptions_and_with.zig").exceptStar;
pub const withInGenerators = @import("desugar/exceptions_and_with.zig").withInGenerators;
pub const cmYieldSlot = @import("desugar/exceptions_and_with.zig").cmYieldSlot;
pub const countYields = @import("desugar/exceptions_and_with.zig").countYields;
pub const contextlibWith = @import("desugar/exceptions_and_with.zig").contextlibWith;
pub const delNames = @import("desugar/exceptions_and_with.zig").delNames;
pub const deletedRest = @import("desugar/exceptions_and_with.zig").deletedRest;
pub const raiseUnbound = @import("desugar/exceptions_and_with.zig").raiseUnbound;
pub const bareRaise = @import("desugar/exceptions_and_with.zig").bareRaise;
// inline_and_constants.zig
pub const replaceKeepFormat = @import("desugar/inline_and_constants.zig").replaceKeepFormat;
pub const InlineTemps = @import("desugar/inline_and_constants.zig").InlineTemps;
pub const constProp = @import("desugar/inline_and_constants.zig").constProp;
pub const foldConstants = @import("desugar/inline_and_constants.zig").foldConstants;
pub const ConstProp = @import("desugar/inline_and_constants.zig").ConstProp;
pub const powCalls = @import("desugar/inline_and_constants.zig").powCalls;
// match.zig
pub const MatchCtx = @import("desugar/match.zig").MatchCtx;
pub const MapCtx = @import("desugar/match.zig").MapCtx;
// modules_and_libs.zig
pub const capiRewrite = @import("desugar/modules_and_libs.zig").capiRewrite;
pub const subprocessText = @import("desugar/modules_and_libs.zig").subprocessText;
pub const gradPrelink = @import("desugar/modules_and_libs.zig").gradPrelink;
pub const unittestMain = @import("desugar/modules_and_libs.zig").unittestMain;
pub const poolMethods = @import("desugar/modules_and_libs.zig").poolMethods;
pub const reGroupCount = @import("desugar/modules_and_libs.zig").reGroupCount;
pub const reCalls = @import("desugar/modules_and_libs.zig").reCalls;
// loops_and_scopes.zig
pub const starUnpackSources = @import("desugar/loops_and_scopes.zig").starUnpackSources;
pub const loopVarsAfter = @import("desugar/loops_and_scopes.zig").loopVarsAfter;
pub const isinstanceRebinds = @import("desugar/loops_and_scopes.zig").isinstanceRebinds;
pub const parLoops = @import("desugar/loops_and_scopes.zig").parLoops;
pub const flattenConstIfs = @import("desugar/loops_and_scopes.zig").flattenConstIfs;
pub const captureDefaults = @import("desugar/loops_and_scopes.zig").captureDefaults;
pub const chainedRebinds = @import("desugar/loops_and_scopes.zig").chainedRebinds;
pub const paramRebinds = @import("desugar/loops_and_scopes.zig").paramRebinds;
pub const starDisplays = @import("desugar/loops_and_scopes.zig").starDisplays;
pub const metaclasses = @import("desugar/classes.zig").metaclasses;
pub const aliasNames = @import("desugar/classes.zig").aliasNames;
pub const methodAliases = @import("desugar/classes.zig").methodAliases;
pub const abcRegister = @import("desugar/classes.zig").abcRegister;
pub const propertyValues = @import("desugar/classes.zig").propertyValues;
pub const exitBuiltins = @import("desugar/functions_and_values.zig").exitBuiltins;
pub const collectFors = @import("desugar/loops_and_scopes.zig").collectFors;
pub const usedOutside = @import("desugar/loops_and_scopes.zig").usedOutside;
pub const Level = @import("desugar/loops_and_scopes.zig").Level;
pub const findPath = @import("desugar/loops_and_scopes.zig").findPath;
pub const findPathIn = @import("desugar/loops_and_scopes.zig").findPathIn;
pub const Scan = @import("desugar/loops_and_scopes.zig").Scan;
pub const scanAfter = @import("desugar/loops_and_scopes.zig").scanAfter;
pub const mentions = @import("desugar/loops_and_scopes.zig").mentions;
pub const usedAnywhere = @import("desugar/loops_and_scopes.zig").usedAnywhere;
pub const walkBody = @import("desugar/loops_and_scopes.zig").walkBody;
pub const expandUnpacks = @import("desugar/loops_and_scopes.zig").expandUnpacks;
pub const asyncFors = @import("desugar/loops_and_scopes.zig").asyncFors;
pub const compScopes = @import("desugar/loops_and_scopes.zig").compScopes;
// default_args.zig
pub const mutableDefault = @import("desugar/default_args.zig").mutableDefault;
pub const Guarded = @import("desugar/default_args.zig").Guarded;
pub const renameVar = @import("desugar/default_args.zig").renameVar;
pub const hoistable = @import("desugar/default_args.zig").hoistable;
pub const noneDefaultArgs = @import("desugar/default_args.zig").noneDefaultArgs;
pub const guardedDefault = @import("desugar/default_args.zig").guardedDefault;
// Container-level `var`s of the parts, as pointers (`desugar.copy_captures.get(...)` reads through it).
pub const copy_captures = &@import("desugar/functions_and_values.zig").copy_captures;

/// `@export` on a module function (`zy build --lib`): the decorator goes and
/// the function is marked to be a C function of the library.
fn exportDecorators(a: std.mem.Allocator, program: *Node) void {
    for (program.data.program.body) |st| {
        if (st.kind != .function_def) continue;
        const fd = &st.data.function_def;
        var keep: usize = 0;
        for (fd.decorators) |d| {
            // `@section(".text.boot")` of `bare.boot`: where it is linked.
            if (d.kind == .call and d.data.call.callee.kind == .identifier and
                std.mem.eql(u8, d.data.call.callee.data.identifier.name, "__zy_bare_boot_section") and
                d.data.call.args.len == 1 and d.data.call.args[0].kind == .string_literal)
            {
                fd.link_section = d.data.call.args[0].data.string_literal.value;
                continue;
            }
            // `@noalias` / `@noalias("a", "b")`: its `Ptr` parameters do not
            // overlap (C's `restrict`; codegen passes them as `noalias`).
            {
                const r0 = if (d.kind == .call) d.data.call.callee else d;
                if (r0.kind == .identifier and (std.mem.eql(u8, r0.data.identifier.name, "noalias") or std.mem.eql(u8, r0.data.identifier.name, "__zy_zython_lowlevel_noalias"))) {
                    var names = std.ArrayList([]const u8).empty;
                    if (d.kind == .call) for (d.data.call.args) |arg| if (arg.kind == .string_literal) names.append(a, arg.data.string_literal.value) catch {};
                    fd.no_alias = names.items;
                    continue;
                }
                if (r0.kind == .identifier and (std.mem.eql(u8, r0.data.identifier.name, "checkfree") or std.mem.eql(u8, r0.data.identifier.name, "__zy_zython_lowlevel_checkfree"))) {
                    fd.check_free = true;
                    continue;
                }
            }
            // `@handler` / `@handler(error_code=True)` of `bare.irq`: an
            // interrupt handler, specialized from its annotations as an
            // exported function is.
            const ref = if (d.kind == .call) d.data.call.callee else d;
            if (ref.kind == .identifier and std.mem.eql(u8, ref.data.identifier.name, "__zy_bare_irq_handler")) {
                fd.irq = 1;
                if (d.kind == .call) for (d.data.call.kwargs) |kw| {
                    if (std.mem.eql(u8, kw.name, "error_code") and kw.value.kind == .bool_literal and kw.value.data.bool_literal.value) fd.irq = 2;
                    if (std.mem.eql(u8, kw.name, "dispatch") and kw.value.kind == .bool_literal and kw.value.data.bool_literal.value) fd.irq = 3;
                };
                fd.is_export = true;
                continue;
            }
            const is_exp = (d.kind == .identifier and (std.mem.eql(u8, d.data.identifier.name, "export") or std.mem.endsWith(u8, d.data.identifier.name, "__export"))) or
                (d.kind == .member and std.mem.eql(u8, d.data.member.name, "export"));
            if (is_exp) {
                fd.is_export = true;
                continue;
            }
            fd.decorators[keep] = d;
            keep += 1;
        }
        fd.decorators = fd.decorators[0..keep];
    }
}

/// `type X = ...` (PEP 695) became `X = __zy_TypeAliasType("X", "text")`
/// (parser): the class of those values, added when a program has one.
/// A generic function or class (`def f[T](...)`, `class C[K, V]`) gets its
/// `__type_params__` right after its definition (`f.__type_params__ =
/// (__zy_TypeParam("T"),)`; a method's after its class).
fn typeAliasClass(a: std.mem.Allocator, program: *Node) !void {
    var used = false;
    for (program.data.program.body) |st| {
        if (st.kind == .assign and st.data.assign.value.kind == .call and st.data.assign.value.data.call.callee.kind == .identifier and
            std.mem.eql(u8, st.data.assign.value.data.call.callee.data.identifier.name, "__zy_TypeAliasType")) used = true;
    }
    const TP = struct {
        a: std.mem.Allocator,
        used: *bool,
        /// `<target>.__type_params__ = (__zy_TypeParam("T"), ...)`.
        fn assign(t: *@This(), at: *Node, target: []const u8, names: []const []const u8) !*Node {
            var src = std.ArrayList(u8).empty;
            try src.print(t.a, "{s}.__type_params__ = (", .{target});
            for (names) |nm| try src.print(t.a, "__zy_TypeParam(\"{s}\"), ", .{nm});
            try src.appendSlice(t.a, ")\n");
            var lex = lexer.Lexer.init(t.a, src.items);
            const toks = try lex.tokenize();
            var p = parser.Parser.init(t.a, toks);
            const st = (try p.parseProgram()).data.program.body[0];
            ast.setFile(st, at.file);
            st.line = at.line;
            t.used.* = true;
            return st;
        }
        fn block(t: *@This(), body: []*Node) anyerror![]*Node {
            var out = std.ArrayList(*Node).empty;
            var changed = false;
            for (body) |st| {
                try out.append(t.a, st);
                switch (st.kind) {
                    .function_def => {
                        const fd = &st.data.function_def;
                        fd.body = try t.block(fd.body);
                        if (fd.type_params.len > 0) {
                            try out.append(t.a, try t.assign(st, fd.name, fd.type_params));
                            changed = true;
                        }
                    },
                    .class_def => {
                        const cd = st.data.class_def;
                        for (cd.methods) |m| if (m.kind == .function_def) {
                            const md = &m.data.function_def;
                            md.body = try t.block(md.body);
                            if (md.type_params.len > 0) {
                                try out.append(t.a, try t.assign(st, try std.fmt.allocPrint(t.a, "{s}.{s}", .{ cd.name, md.name }), md.type_params));
                                changed = true;
                            }
                        };
                        if (cd.type_params.len > 0) {
                            try out.append(t.a, try t.assign(st, cd.name, cd.type_params));
                            changed = true;
                        }
                    },
                    else => {},
                }
            }
            return if (changed) out.items else body;
        }
    };
    var tp = TP{ .a = a, .used = &used };
    program.data.program.body = try tp.block(program.data.program.body);
    if (!used) return;
    const src =
        \\class __zy_TypeParam:
        \\    def __init__(self, name):
        \\        self.__name__ = name
        \\    def __repr__(self):
        \\        return self.__name__
        \\class __zy_TypeAliasType:
        \\    def __init__(self, name, value, params):
        \\        self.__name__ = name
        \\        self.__value__ = value
        \\        self.__type_params__ = tuple([__zy_TypeParam(p) for p in params])
        \\    def __repr__(self):
        \\        return self.__name__
        \\
    ;
    var lex = lexer.Lexer.init(a, src);
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const extra = try p.parseProgram();
    program.data.program.body = try std.mem.concat(a, *Node, &.{ extra.data.program.body, program.data.program.body });
}
pub const classModuleAssign = @import("desugar/functions_and_values.zig").classModuleAssign;
pub const classOfName = @import("desugar/functions_and_values.zig").classOfName;

/// `sum(xs)` of objects (they add with their own `+`): the helper the
/// monomorphizer calls instead of the numeric `sum`, added when the program
/// calls `sum` (an unused function is never compiled).
/// Helper functions written in Python, appended to the program.
fn appendHelpers(a: std.mem.Allocator, program: *Node, src: []const u8) !void {
    var lex = lexer.Lexer.init(a, src);
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const extra = try p.parseProgram();
    program.data.program.body = try std.mem.concat(a, *Node, &.{ program.data.program.body, extra.data.program.body });
}

/// `aiter(x)` / `anext(it)` / `x.__aiter__()` / `it.__anext__()`: an
/// asynchronous generator is a generator (`next`, StopAsyncIteration at its
/// end); any other object goes through its `__aiter__` / `__anext__`.
fn asyncIters(a: std.mem.Allocator, program: *Node) !void {
    var agens = std.StringHashMap(void).init(a);
    for (program.data.program.body) |st| switch (st.kind) {
        .function_def => if (st.data.function_def.is_async and st.data.function_def.is_generator) try agens.put(st.data.function_def.name, {}),
        .class_def => for (st.data.class_def.methods) |m| {
            if (m.kind == .function_def and m.data.function_def.is_async and m.data.function_def.is_generator) try agens.put(m.data.function_def.name, {});
        },
        else => {},
    };
    // What `liftNestedGenerators` leaves of a nested async generator (a
    // plain function that makes it), at any depth: calling it gives the
    // generator too.
    const W = struct {
        agens: *std.StringHashMap(void),
        fn go(w: *@This(), y: *Node) void {
            if (y.kind == .function_def and agen_makers.contains(y)) w.agens.put(y.data.function_def.name, {}) catch {};
            ast.forEachChild(y, w, @This().go);
        }
    };
    var wr = W{ .agens = &agens };
    for (program.data.program.body) |st| W.go(&wr, st);
    const V = struct {
        a: std.mem.Allocator,
        agens: *std.StringHashMap(void),
        vars: std.StringHashMap(void),
        used: bool = false,
        fn agenish(v: *@This(), e: *Node) bool {
            if (e.kind == .identifier) return v.vars.contains(e.data.identifier.name);
            if (e.kind != .call) return false;
            const cal = e.data.call.callee;
            const name = switch (cal.kind) {
                .identifier => cal.data.identifier.name,
                .member => cal.data.member.name,
                else => return false,
            };
            return v.agens.contains(name);
        }
        fn mkCall(v: *@This(), at: *Node, callee: *Node, args: []*Node) !void {
            at.kind = .call;
            at.data = .{ .call = .{ .callee = callee, .args = args } };
            _ = v;
        }
        fn ident(v: *@This(), at: *Node, name: []const u8) !*Node {
            const n = try v.a.create(Node);
            n.* = .{ .kind = .identifier, .data = .{ .identifier = .{ .name = name } }, .line = at.line, .col = at.col, .file = at.file };
            return n;
        }
        fn member(v: *@This(), at: *Node, t: *Node, name: []const u8) !*Node {
            const n = try v.a.create(Node);
            n.* = .{ .kind = .member, .data = .{ .member = .{ .target = t, .name = name } }, .line = at.line, .col = at.col, .file = at.file };
            return n;
        }
        fn rewrite(v: *@This(), n: *Node) !void {
            if (n.kind != .call or n.data.call.kwargs.len != 0) return;
            const c = n.data.call;
            var fname: []const u8 = "";
            var obj: ?*Node = null;
            var rest: []*Node = &.{};
            if (c.callee.kind == .identifier and c.args.len >= 1) {
                fname = c.callee.data.identifier.name;
                obj = c.args[0];
                rest = c.args[1..];
            } else if (c.callee.kind == .member and c.args.len == 0) {
                fname = c.callee.data.member.name;
                obj = c.callee.data.member.target;
            }
            // `ag.asend(v)` / `ag.aclose()` of an async generator: its
            // `send` / `close` (it runs where it is awaited).
            if (c.callee.kind == .member and v.agenish(c.callee.data.member.target)) {
                const mn = c.callee.data.member.name;
                if (std.mem.eql(u8, mn, "asend") and c.args.len == 1) {
                    c.callee.data.member.name = "send";
                    return;
                }
                if (std.mem.eql(u8, mn, "aclose") and c.args.len == 0) {
                    c.callee.data.member.name = "close";
                    return;
                }
            }
            const o = obj orelse return;
            if (std.mem.eql(u8, fname, "aiter") or std.mem.eql(u8, fname, "__aiter__")) {
                if (v.agenish(o)) {
                    n.* = o.*;
                } else if (c.callee.kind == .identifier) {
                    try v.mkCall(n, try v.member(n, o, "__aiter__"), &.{});
                }
            } else if (std.mem.eql(u8, fname, "anext") or std.mem.eql(u8, fname, "__anext__")) {
                if (v.agenish(o)) {
                    const args = try v.a.alloc(*Node, 1 + rest.len);
                    args[0] = o;
                    if (rest.len > 0) args[1] = rest[0];
                    v.used = v.used or rest.len == 0;
                    try v.mkCall(n, try v.ident(n, "next"), args);
                } else if (c.callee.kind == .identifier and rest.len == 0) {
                    try v.mkCall(n, try v.member(n, o, "__anext__"), &.{});
                }
            }
        }
        fn visit(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, visit);
            v.rewrite(n) catch {};
            if (n.kind == .assign and n.data.assign.target_node == null and v.agenish(n.data.assign.value))
                v.vars.put(n.data.assign.target, {}) catch {};
        }
    };
    var v = V{ .a = a, .agens = &agens, .vars = std.StringHashMap(void).init(a) };
    for (program.data.program.body) |st| V.visit(&v, st);
    if (!v.used) return;
    // The end of the generator raises StopIteration: what catches
    // StopAsyncIteration catches it too.
    const E = struct {
        a: std.mem.Allocator,
        fn widen(e: @This(), types: [][]const u8) ?[][]const u8 {
            var has = false;
            for (types) |t| if (std.mem.eql(u8, t, "StopAsyncIteration")) {
                has = true;
            };
            if (!has) return null;
            const out = e.a.alloc([]const u8, types.len + 1) catch return null;
            @memcpy(out[0..types.len], types);
            out[types.len] = "StopIteration";
            return out;
        }
        fn visit(e: @This(), n: *Node) void {
            if (n.kind == .try_stmt) {
                const t = &n.data.try_stmt;
                for (t.handlers) |*h| if (e.widen(h.types)) |w| {
                    h.types = w;
                };
                if (e.widen(t.except_types)) |w| t.except_types = w;
            }
            ast.forEachChild(n, e, visit);
        }
    };
    for (program.data.program.body) |st| E.visit(.{ .a = a }, st);
}

/// `@noalloc`, `@nothrow`, `@boot_init` (`bare.alloc`) and `core_strict_noalloc`:
/// transitive compile-time verification over the program's call graph.
/// - `@noalloc` (and every non-`@boot_init` function when `core_strict_noalloc` is set):
///   rejects lists, dicts, sets, comprehensions, f-strings, object instantiation,
///   `Ptr[T](n)`, string concatenation, container constructors, and any transitive
///   call to a function that reserves memory.
/// - `@nothrow`: rejects `raise`, `assert`, `try`/`except`, and any transitive call
///   to a function that may throw.
fn noallocCheck(a: std.mem.Allocator, program: *Node) !void {
    var classes = std.StringHashMap(void).init(a);
    for (program.data.program.body) |st| if (st.kind == .class_def) try classes.put(st.data.class_def.name, {});

    const FnInfo = struct {
        node: *Node,
        name: []const u8,
        noalloc: bool = false,
        nothrow: bool = false,
        boot_init: bool = false,
        alloc_node: ?*Node = null,
        alloc_what: []const u8 = "",
        throw_node: ?*Node = null,
        throw_what: []const u8 = "",
        callees: std.ArrayList(struct { name: []const u8, site: *Node }) = .empty,
    };

    var fns = std.ArrayList(FnInfo).empty;
    var fn_index = std.StringHashMap(usize).init(a);

    const Collect = struct {
        fn addFn(
            alloc: std.mem.Allocator,
            list: *std.ArrayList(FnInfo),
            idx_map: *std.StringHashMap(usize),
            st: *Node,
            full_name: []const u8,
            is_method: bool,
        ) !void {
            const fd = &st.data.function_def;
            var keep: usize = 0;
            var is_noalloc = false;
            var is_nothrow = false;
            var is_boot = false;
            for (fd.decorators) |d| {
                if (d.kind == .identifier) {
                    const dn = d.data.identifier.name;
                    if (std.mem.eql(u8, dn, "__zy_bare_alloc_noalloc")) {
                        is_noalloc = true;
                        continue;
                    }
                    if (std.mem.eql(u8, dn, "__zy_bare_alloc_nothrow")) {
                        is_nothrow = true;
                        continue;
                    }
                    if (std.mem.eql(u8, dn, "__zy_bare_alloc_boot_init")) {
                        is_boot = true;
                        continue;
                    }
                }
                fd.decorators[keep] = d;
                keep += 1;
            }
            fd.decorators = fd.decorators[0..keep];
            // Under `core_strict_noalloc`, every non-`@boot_init` user function
            // (and non-`__init__` method) must be allocation-free.
            const is_stdlib = st.file < ast.files.items.len and std.mem.indexOf(u8, ast.files.items[st.file], "/stdlib/") != null;
            if (core_strict_noalloc and !is_boot and !is_stdlib and !(is_method and std.mem.eql(u8, ast.displayName(fd.name), "__init__"))) {
                is_noalloc = true;
            }
            const id = list.items.len;
            try list.append(alloc, .{
                .node = st,
                .name = full_name,
                .noalloc = is_noalloc,
                .nothrow = is_nothrow,
                .boot_init = is_boot,
            });
            try idx_map.put(full_name, id);
        }
    };

    for (program.data.program.body) |st| {
        if (st.kind == .function_def) {
            try Collect.addFn(a, &fns, &fn_index, st, st.data.function_def.name, false);
        } else if (st.kind == .class_def) {
            const cd = st.data.class_def;
            for (cd.methods) |m| {
                if (m.kind == .function_def) {
                    const qname = try std.fmt.allocPrint(a, "{s}.{s}", .{ cd.name, m.data.function_def.name });
                    try Collect.addFn(a, &fns, &fn_index, m, qname, true);
                }
            }
        }
    }

    const AllocScan = struct {
        a: std.mem.Allocator,
        classes: *std.StringHashMap(void),
        info: *FnInfo,

        fn isAllocBuiltin(name: []const u8) ?[]const u8 {
            if (std.mem.eql(u8, name, "list")) return "list()";
            if (std.mem.eql(u8, name, "dict")) return "dict()";
            if (std.mem.eql(u8, name, "set")) return "set()";
            if (std.mem.eql(u8, name, "str")) return "str()";
            if (std.mem.eql(u8, name, "bytes")) return "bytes()";
            if (std.mem.eql(u8, name, "bytearray")) return "bytearray()";
            return null;
        }

        fn visit(v: *@This(), n: *Node) void {
            if (v.info.alloc_node == null) {
                const aw: ?[]const u8 = switch (n.kind) {
                    .list => "a list",
                    .dict => "a dict",
                    .set => "a set",
                    .list_comp, .set_comp, .dict_comp => "a comprehension",
                    .fstring => "an f-string",
                    .call => blk: {
                        const cal = n.data.call.callee;
                        if (cal.kind == .identifier) {
                            const cn = cal.data.identifier.name;
                            if (v.classes.contains(cn)) break :blk "building an object";
                            if (std.mem.eql(u8, cn, "__zy_ll_new") and n.data.call.args.len > 1) break :blk "Ptr[T](n)";
                            if (isAllocBuiltin(cn)) |ab| break :blk ab;
                        }
                        break :blk null;
                    },
                    .binary_op => if (n.data.binary_op.op == .add and (n.data.binary_op.left.kind == .string_literal or n.data.binary_op.right.kind == .string_literal)) "joining strings" else null,
                    else => null,
                };
                if (aw) |x| {
                    v.info.alloc_node = n;
                    v.info.alloc_what = x;
                }
            }
            if (v.info.throw_node == null) {
                const tw: ?[]const u8 = switch (n.kind) {
                    .raise_stmt => "raise",
                    .assert_stmt => "assert",
                    .try_stmt => "try/except",
                    else => null,
                };
                if (tw) |x| {
                    v.info.throw_node = n;
                    v.info.throw_what = x;
                }
            }
            if (n.kind == .call and n.data.call.callee.kind == .identifier) {
                v.info.callees.append(v.a, .{ .name = n.data.call.callee.data.identifier.name, .site = n }) catch {};
            }
            ast.forEachChild(n, v, visit);
        }
    };

    for (fns.items) |*info| {
        var s = AllocScan{ .a = a, .classes = &classes, .info = info };
        for (info.node.data.function_def.body) |b| AllocScan.visit(&s, b);
    }

    // Transitive fixed-point propagation for both allocations and throws.
    var changed = true;
    while (changed) {
        changed = false;
        for (fns.items) |*info| {
            for (info.callees.items) |edge| {
                const ci = fn_index.get(edge.name) orelse continue;
                const callee = &fns.items[ci];
                if (info.alloc_node == null and callee.alloc_node != null) {
                    info.alloc_node = edge.site;
                    info.alloc_what = try std.fmt.allocPrint(a, "calling '{s}' ({s})", .{ ast.displayName(callee.name), callee.alloc_what });
                    changed = true;
                }
                if (info.throw_node == null and callee.throw_node != null) {
                    info.throw_node = edge.site;
                    info.throw_what = try std.fmt.allocPrint(a, "calling '{s}' ({s})", .{ ast.displayName(callee.name), callee.throw_what });
                    changed = true;
                }
            }
        }
    }

    for (fns.items) |*info| {
        if (info.noalloc) {
            if (info.alloc_node) |b| {
                diag = .{
                    .msg = try std.fmt.allocPrint(a, "{s} reserves memory, and '{s}' is @noalloc", .{ info.alloc_what, ast.displayName(info.name) }),
                    .line = b.line,
                    .col = b.col,
                    .file = b.file,
                };
                return error.InvalidNoalloc;
            }
        }
        if (info.nothrow) {
            if (info.throw_node) |b| {
                diag = .{
                    .msg = try std.fmt.allocPrint(a, "{s} may raise an exception, and '{s}' is @nothrow", .{ info.throw_what, ast.displayName(info.name) }),
                    .line = b.line,
                    .col = b.col,
                    .file = b.file,
                };
                return error.InvalidNothrow;
            }
        }
    }
}

/// The text of a type written as an expression (`Ptr[float]`, `u8`).
fn typeText(a: std.mem.Allocator, n: *Node) ?[]const u8 {
    return switch (n.kind) {
        // (`from zython.lowlevel import u8`: the linker's name for it.)
        .identifier => if (std.mem.startsWith(u8, n.data.identifier.name, "__zy_zython_lowlevel_")) n.data.identifier.name["__zy_zython_lowlevel_".len..] else n.data.identifier.name,
        .none_literal => "None",
        .int_literal => std.fmt.allocPrint(a, "{d}", .{n.data.int_literal.value}) catch null,
        .member => blk: {
            const t = typeText(a, n.data.member.target) orelse return null;
            break :blk std.fmt.allocPrint(a, "{s}.{s}", .{ t, n.data.member.name }) catch null;
        },
        .index => blk: {
            const t = typeText(a, n.data.index.target) orelse return null;
            const i = typeText(a, n.data.index.index) orelse return null;
            break :blk std.fmt.allocPrint(a, "{s}[{s}]", .{ t, i }) catch null;
        },
        .tuple => blk: {
            var out = std.ArrayList(u8).empty;
            for (n.data.tuple.elements, 0..) |e, i| {
                if (i > 0) out.appendSlice(a, ", ") catch return null;
                out.appendSlice(a, typeText(a, e) orelse return null) catch return null;
            }
            break :blk out.items;
        },
        else => null,
    };
}

/// `zython.lowlevel`: `Ptr[T](...)` → `__zy_ll_new("T", ...)`,
/// `Ptr[T].at(addr)` → `__zy_ll_at("T", addr)`, `sizeof(T)` →
/// `__zy_ll_sizeof("T")`: the type goes as its text.
fn lowlevelCalls(a: std.mem.Allocator, program: *Node) !void {
    const ptr_sym = "__zy_zython_lowlevel_Ptr";
    const V = struct {
        a: std.mem.Allocator,
        fn isPtrOf(n: *Node) ?*Node {
            if (n.kind != .index or n.data.index.target.kind != .identifier) return null;
            if (!std.mem.eql(u8, n.data.index.target.data.identifier.name, ptr_sym)) return null;
            return n.data.index.index;
        }
        fn isVecOf(n: *Node) ?*Node {
            if (n.kind != .index or n.data.index.target.kind != .identifier) return null;
            if (!std.mem.eql(u8, n.data.index.target.data.identifier.name, "__zy_zython_lowlevel_Vec")) return null;
            return n.data.index.index;
        }
        fn str(v: @This(), at: *Node, text: []const u8) !*Node {
            const s = try v.a.create(Node);
            s.* = .{ .kind = .string_literal, .line = at.line, .col = at.col, .file = at.file, .data = .{ .string_literal = .{ .value = text } } };
            return s;
        }
        fn rewrite(v: @This(), n: *Node, fname: []const u8, tnode: *Node) !void {
            const text = typeText(v.a, tnode) orelse return;
            const c = n.data.call;
            const args = try v.a.alloc(*Node, c.args.len + 1);
            args[0] = try v.str(n, text);
            @memcpy(args[1..], c.args);
            const id = try v.a.create(Node);
            id.* = .{ .kind = .identifier, .line = n.line, .col = n.col, .file = n.file, .data = .{ .identifier = .{ .name = fname } } };
            n.data.call.callee = id;
            n.data.call.args = args;
        }
        fn visit(v: @This(), n: *Node) void {
            ast.forEachChild(n, v, visit);
            if (n.kind != .call) return;
            const cal = n.data.call.callee;
            if (isPtrOf(cal)) |t| return v.rewrite(n, "__zy_ll_new", t) catch {};
            // `Vec[T, N](x)` / `Vec[T, N].load(p)`: SIMD vectors.
            if (isVecOf(cal)) |t| return v.rewrite(n, "__zy_ll_vec", t) catch {};
            if (cal.kind == .member and std.mem.eql(u8, cal.data.member.name, "load")) if (isVecOf(cal.data.member.target)) |t| return v.rewrite(n, "__zy_ll_vecload", t) catch {};
            if (cal.kind == .member and std.mem.eql(u8, cal.data.member.name, "at")) if (isPtrOf(cal.data.member.target)) |t| return v.rewrite(n, "__zy_ll_at", t) catch {};
            if (cal.kind == .member and std.mem.eql(u8, cal.data.member.name, "stack")) if (isPtrOf(cal.data.member.target)) |t| return v.rewrite(n, "__zy_ll_stack", t) catch {};
            if (cal.kind == .member and std.mem.eql(u8, cal.data.member.name, "static")) if (isPtrOf(cal.data.member.target)) |t| return v.rewrite(n, "__zy_ll_static", t) catch {};
            // `asm[T](...)` / `asm(...)`: inline assembly.
            if (cal.kind == .index and cal.data.index.target.kind == .identifier and
                std.mem.eql(u8, cal.data.index.target.data.identifier.name, "__zy_zython_lowlevel_asm"))
                return v.rewrite(n, "__zy_ll_asm", cal.data.index.index) catch {};
            if (cal.kind == .identifier and std.mem.eql(u8, cal.data.identifier.name, "__zy_zython_lowlevel_asm")) {
                const none = v.a.create(Node) catch return;
                none.* = .{ .kind = .none_literal, .line = n.line, .col = n.col, .file = n.file, .data = .{ .none_literal = {} } };
                return v.rewrite(n, "__zy_ll_asm", none) catch {};
            }
            // `f32(x)`, `i32(x)`...: a machine type called is the number as
            // that type, as the dtype of the same name gives it
            // (`math.float32(x)`, arrays `dtypeCall`).
            if (cal.kind == .identifier and n.data.call.args.len == 1 and n.data.call.kwargs.len == 0 and
                std.mem.startsWith(u8, cal.data.identifier.name, "__zy_zython_lowlevel_"))
            {
                const arrmod = @import("stdlib/arrays.zig");
                if (arrmod.dtypeOfName(cal.data.identifier.name)) |d| if (d != .bool) {
                    const id = v.a.create(Node) catch return;
                    const name = std.fmt.allocPrint(v.a, "{s}{s}", .{ arrmod.sym_prefix, d.pyName() }) catch return;
                    id.* = .{ .kind = .identifier, .line = cal.line, .col = cal.col, .file = cal.file, .data = .{ .identifier = .{ .name = name } } };
                    n.data.call.callee = id;
                    return;
                };
            }
            // `wrap(T, v)`: v's low bits as the machine type T.
            if (cal.kind == .identifier and std.mem.eql(u8, cal.data.identifier.name, "__zy_zython_lowlevel_wrap") and n.data.call.args.len == 2) {
                const t = n.data.call.args[0];
                n.data.call.args = n.data.call.args[1..];
                return v.rewrite(n, "__zy_ll_wrap", t) catch {};
            }
            // `offsetof(C, "field")` (`bare.layout`).
            if (cal.kind == .identifier and std.mem.eql(u8, cal.data.identifier.name, "__zy_bare_layout_offsetof") and n.data.call.args.len == 2) {
                const t = n.data.call.args[0];
                n.data.call.args = n.data.call.args[1..];
                return v.rewrite(n, "__zy_ll_offsetof", t) catch {};
            }
            if (cal.kind == .identifier and (std.mem.eql(u8, cal.data.identifier.name, "__zy_zython_lowlevel_sizeof") or
                std.mem.eql(u8, cal.data.identifier.name, "__zy_bare_layout_sizeof")) and n.data.call.args.len == 1)
            {
                const t = n.data.call.args[0];
                n.data.call.args = &.{};
                v.rewrite(n, "__zy_ll_sizeof", t) catch {};
            }
        }
    };
    for (program.data.program.body) |st| V.visit(.{ .a = a }, st);
}

/// `dict(m)` with `m` an object of the program that is a mapping (`keys()`
/// and `__getitem__`): the helper monomorphization calls instead.
fn dictOfHelper(a: std.mem.Allocator, program: *Node) !void {
    const V = struct {
        found: bool = false,
        fn visit(v: *@This(), n: *Node) void {
            if (v.found) return;
            if (n.kind == .call and n.data.call.callee.kind == .identifier and std.mem.eql(u8, n.data.call.callee.data.identifier.name, "dict") and
                n.data.call.args.len == 1 and n.data.call.kwargs.len == 0)
            {
                v.found = true;
                return;
            }
            ast.forEachChild(n, v, visit);
        }
    };
    var v = V{};
    for (program.data.program.body) |st| V.visit(&v, st);
    if (!v.found) return;
    try appendHelpers(a, program,
        \\def __zy_dict_of(m):
        \\    return {k: m[k] for k in m.keys()}
        \\
    );
}

fn sumObjsHelper(a: std.mem.Allocator, program: *Node) !void {
    const V = struct {
        found: bool = false,
        fn visit(v: *@This(), n: *Node) void {
            if (v.found) return;
            if (n.kind == .call and n.data.call.callee.kind == .identifier and std.mem.eql(u8, n.data.call.callee.data.identifier.name, "sum")) {
                v.found = true;
                return;
            }
            ast.forEachChild(n, v, visit);
        }
    };
    var v = V{};
    for (program.data.program.body) |st| V.visit(&v, st);
    if (!v.found) return;
    const src =
        \\def __zy_sum_objs(xs):
        \\    if not xs:
        \\        return 0
        \\    total = xs[0]
        \\    for i in range(1, len(xs)):
        \\        total = total + xs[i]
        \\    return total
        \\
    ;
    var lex = lexer.Lexer.init(a, src);
    const toks = try lex.tokenize();
    var p = parser.Parser.init(a, toks);
    const extra = try p.parseProgram();
    program.data.program.body = try std.mem.concat(a, *Node, &.{ program.data.program.body, extra.data.program.body });
}
pub const attrDecorators = @import("desugar/functions_and_values.zig").attrDecorators;
pub const liftLocalClasses = @import("desugar/functions_and_values.zig").liftLocalClasses;
pub const classBodyFactories = @import("desugar/functions_and_values.zig").classBodyFactories;
pub const metaclassMethods = @import("desugar/classes.zig").metaclassMethods;

/// `a = b = v` (and `x.f = n = v`): a temporary holding `v`, assigned to each
/// target in order, as Python does; each one an ordinary assignment.
/// An index expression with no effect that reading it twice could see:
/// names, integer literals and arithmetic over them.
fn pureIndex(n: *Node) bool {
    return switch (n.kind) {
        .identifier, .int_literal => true,
        .binary_op => switch (n.data.binary_op.op) {
            .add, .sub, .mul, .floordiv, .mod, .bit_and, .bit_or, .bit_xor, .bit_lshift, .bit_rshift => pureIndex(n.data.binary_op.left) and pureIndex(n.data.binary_op.right),
            else => false,
        },
        .unary_op => (n.data.unary_op.op == .neg or n.data.unary_op.op == .pos) and pureIndex(n.data.unary_op.operand),
        else => false,
    };
}

/// Whether `n` binds a name (`:=`), which could change a name an index reads.
fn hasWalrus(n: *Node) bool {
    if (n.kind == .walrus_expr) return true;
    const C = struct {
        hit: bool = false,
        fn go(c: *@This(), x: *Node) void {
            if (c.hit) return;
            if (x.kind == .walrus_expr) {
                c.hit = true;
                return;
            }
            ast.forEachChild(x, c, go);
        }
    };
    var c = C{};
    ast.forEachChild(n, &c, C.go);
    return c.hit;
}

fn chainedAssigns(a: std.mem.Allocator, program: *Node) !void {
    const W = struct {
        a: std.mem.Allocator,
        n: usize = 0,
        /// In a class body a temporary would be one more class attribute:
        /// there the first target holds the value and the others read it.
        in_class: bool = false,
        /// A copy of `n` when it is a name or an attribute chain of one
        /// (`Base.f`, `mod.Cls.f`), which reading again gives the same value.
        fn copyRef(w: *@This(), n: *Node) anyerror!?*Node {
            if (n.kind != .identifier and n.kind != .member) return null;
            if (n.kind == .member and (try w.copyRef(n.data.member.target)) == null) return null;
            const c = try w.a.create(Node);
            c.* = n.*;
            c.type_id = 0;
            if (n.kind == .member) c.data.member.target = (try w.copyRef(n.data.member.target)).?;
            return c;
        }
        fn body(w: *@This(), b: *[]*Node) anyerror!void {
            var out = std.ArrayList(*Node).empty;
            var changed = false;
            for (b.*) |st| {
                try w.node(st);
                // `t[k] op= v`: `t` and `k` once, the item updated as a
                // variable would be (`+=` on a list item extends that list),
                // then stored back: `x = t[k]; x op= v; t[k] = x`.
                if (st.kind == .aug_assign) if (st.data.aug_assign.target_node) |tn| if (tn.kind == .index) {
                    changed = true;
                    w.n += 1;
                    const tt = try w.temp(&out, st, tn.data.index.target, "t");
                    // An index computed from local names and literals
                    // (`a * 176 + i`) is the same value read twice: written
                    // again rather than held in a temporary (a temporary
                    // would make a loop counter in it a Python int).
                    const pure_k = pureIndex(tn.data.index.index) and !hasWalrus(st.data.aug_assign.value);
                    const kk = if (pure_k) "" else try w.temp(&out, st, tn.data.index.index, "k");
                    const item = try std.fmt.allocPrint(w.a, "__zy_ai{d}", .{w.n});
                    const k_get = if (pure_k) tn.data.index.index else try w.ident(st, kk);
                    const k_set = if (pure_k) try clone.node(w.a, tn.data.index.index) else try w.ident(st, kk);
                    const get = try w.mk(st, .index, .{ .index = .{ .target = try w.ident(st, tt), .index = k_get } });
                    try out.append(w.a, try w.mk(st, .assign, .{ .assign = .{ .target = item, .value = get } }));
                    try out.append(w.a, try w.mk(st, .aug_assign, .{ .aug_assign = .{ .target = item, .op = st.data.aug_assign.op, .value = st.data.aug_assign.value } }));
                    const set = try w.mk(st, .index, .{ .index = .{ .target = try w.ident(st, tt), .index = k_set } });
                    try out.append(w.a, try w.mk(st, .assign, .{ .assign = .{ .target = "", .value = try w.ident(st, item), .target_node = set } }));
                    continue;
                };
                if (st.kind != .assign or st.data.assign.extra_targets.len == 0) {
                    try out.append(w.a, st);
                    continue;
                }
                changed = true;
                const as = st.data.assign;
                w.n += 1;
                if (w.in_class and as.target_node == null) {
                    const first0 = try w.a.create(Node);
                    first0.* = .{ .kind = .assign, .line = st.line, .col = st.col, .file = st.file, .data = .{ .assign = .{ .target = as.target, .value = as.value, .type_annot = as.type_annot } } };
                    try out.append(w.a, first0);
                    for (as.extra_targets) |t| {
                        // (A name read again is the same value: `a = b = f`
                        // makes each an alias of `f`, as a method's; and so
                        // is an attribute of a name, `a = b = Base.f`, read
                        // again without side effects.)
                        const ref = if (as.value.kind == .identifier) try w.ident(st, as.value.data.identifier.name) else if (try w.copyRef(as.value)) |r| r else try w.ident(st, as.target);
                        const asg = try w.a.create(Node);
                        if (t.kind == .identifier) {
                            asg.* = .{ .kind = .assign, .line = st.line, .col = st.col, .file = st.file, .data = .{ .assign = .{ .target = t.data.identifier.name, .value = ref } } };
                        } else {
                            asg.* = .{ .kind = .assign, .line = st.line, .col = st.col, .file = st.file, .data = .{ .assign = .{ .target = "", .value = ref, .target_node = t } } };
                        }
                        try out.append(w.a, asg);
                    }
                    continue;
                }
                const tmp = try std.fmt.allocPrint(w.a, "__zy_ch{d}", .{w.n});
                const first = try w.a.create(Node);
                first.* = .{ .kind = .assign, .line = st.line, .col = st.col, .file = st.file, .data = .{ .assign = .{ .target = tmp, .value = as.value } } };
                try out.append(w.a, first);
                const targets = try std.mem.concat(w.a, *Node, &.{ &.{try w.targetNode(st)}, as.extra_targets });
                for (targets) |t| {
                    const ref = try w.a.create(Node);
                    ref.* = .{ .kind = .identifier, .line = st.line, .col = st.col, .file = st.file, .data = .{ .identifier = .{ .name = tmp } } };
                    const asg = try w.a.create(Node);
                    if (t.kind == .identifier) {
                        asg.* = .{ .kind = .assign, .line = st.line, .col = st.col, .file = st.file, .data = .{ .assign = .{ .target = t.data.identifier.name, .value = ref, .type_annot = if (t == targets[0]) as.type_annot else null } } };
                    } else {
                        asg.* = .{ .kind = .assign, .line = st.line, .col = st.col, .file = st.file, .data = .{ .assign = .{ .target = "", .value = ref, .target_node = t } } };
                    }
                    try out.append(w.a, asg);
                }
            }
            if (changed) b.* = out.items;
        }
        fn mk(w: *@This(), at: *Node, kind: ast.NodeKind, data: Node.Data) !*Node {
            const n = try w.a.create(Node);
            n.* = .{ .kind = kind, .data = data, .line = at.line, .col = at.col, .file = at.file };
            return n;
        }
        fn ident(w: *@This(), at: *Node, name: []const u8) !*Node {
            return w.mk(at, .identifier, .{ .identifier = .{ .name = name } });
        }
        /// `e` evaluated once: a name stays as it is; anything else goes into
        /// a temporary (whose name is returned).
        fn temp(w: *@This(), out: *std.ArrayList(*Node), at: *Node, e: *Node, tag: []const u8) ![]const u8 {
            if (e.kind == .identifier) return e.data.identifier.name;
            const nm = try std.fmt.allocPrint(w.a, "__zy_a{s}{d}", .{ tag, w.n });
            try out.append(w.a, try w.mk(at, .assign, .{ .assign = .{ .target = nm, .value = e } }));
            return nm;
        }
        /// The primary target of `st` as an expression node.
        fn targetNode(w: *@This(), st: *Node) !*Node {
            if (st.data.assign.target_node) |tn| return tn;
            const id = try w.a.create(Node);
            id.* = .{ .kind = .identifier, .line = st.line, .col = st.col, .file = st.file, .data = .{ .identifier = .{ .name = st.data.assign.target } } };
            return id;
        }
        fn node(w: *@This(), n: *Node) anyerror!void {
            switch (n.kind) {
                .class_def => {
                    const saved = w.in_class;
                    w.in_class = false;
                    for (n.data.class_def.methods) |m| try w.node(m);
                    w.in_class = true;
                    try w.body(&n.data.class_def.class_attrs);
                    w.in_class = saved;
                },
                // (Inside a function, a temporary is a local again.)
                .function_def => {
                    const saved = w.in_class;
                    w.in_class = false;
                    try w.body(&n.data.function_def.body);
                    w.in_class = saved;
                },
                .if_stmt => {
                    try w.body(&n.data.if_stmt.then_body);
                    if (n.data.if_stmt.else_body != null) try w.body(&n.data.if_stmt.else_body.?);
                },
                .while_stmt => {
                    try w.body(&n.data.while_stmt.body);
                    if (n.data.while_stmt.orelse_body != null) try w.body(&n.data.while_stmt.orelse_body.?);
                },
                .for_stmt => {
                    try w.body(&n.data.for_stmt.body);
                    if (n.data.for_stmt.orelse_body != null) try w.body(&n.data.for_stmt.orelse_body.?);
                },
                .with_stmt => try w.body(&n.data.with_stmt.body),
                .try_stmt => {
                    try w.body(&n.data.try_stmt.body);
                    for (n.data.try_stmt.handlers) |*h| try w.body(&h.body);
                    if (n.data.try_stmt.except_body != null) try w.body(&n.data.try_stmt.except_body.?);
                    if (n.data.try_stmt.orelse_body != null) try w.body(&n.data.try_stmt.orelse_body.?);
                    if (n.data.try_stmt.finally_body != null) try w.body(&n.data.try_stmt.finally_body.?);
                },
                .match_stmt => for (n.data.match_stmt.cases) |*cs| try w.body(&cs.body),
                else => {},
            }
        }
    };
    var w = W{ .a = a };
    try w.body(&program.data.program.body);
}

/// `if c: def f(): A` / `else: def f(): B` at module level: each `def` becomes
/// a module function of its own (`f__zy_d1`, ...) and its place in the block
/// an assignment `f = f__zy_d1`, so `f` is the module name bound to whichever
/// ran, as in Python. A `class` (and `X = namedtuple(...)`, a class too) in a
/// block is lifted the same way.
fn moduleBlockDefs(a: std.mem.Allocator, program: *Node) !void {
    const W = struct {
        a: std.mem.Allocator,
        lifted: std.ArrayList(*Node) = .empty,
        n: usize = 0,
        in_loop: usize = 0,
        fn body(w: *@This(), bp: *[]*Node) anyerror!void {
            var out = std.ArrayList(*Node).empty;
            for (bp.*) |st| {
                try out.append(w.a, st);
                switch (st.kind) {
                    .function_def, .class_def => {
                        // A `def` a loop runs is a function made each time,
                        // with the defaults it is made with: it stays where
                        // it is (a closure of the module's code).
                        if (st.kind == .function_def and w.in_loop > 0) continue;
                        w.n += 1;
                        const name = if (st.kind == .function_def) st.data.function_def.name else st.data.class_def.name;
                        const fresh = try std.fmt.allocPrint(w.a, "{s}__zy_d{d}", .{ name, w.n });
                        const def = try w.a.create(Node);
                        def.* = st.*;
                        if (st.kind == .function_def) {
                            def.data.function_def.name = fresh;
                        } else {
                            def.data.class_def.name = fresh;
                            for (def.data.class_def.methods) |m| {
                                if (m.kind == .function_def) m.data.function_def.class_name = fresh;
                            }
                        }
                        try w.lifted.append(w.a, def);
                        const ref = try w.a.create(Node);
                        ref.* = .{ .kind = .identifier, .line = st.line, .col = st.col, .file = st.file, .data = .{ .identifier = .{ .name = fresh } } };
                        st.* = .{ .kind = .assign, .line = st.line, .col = st.col, .file = st.file, .data = .{ .assign = .{ .target = name, .value = ref } } };
                        // Where the class statement runs: what it runs once
                        // the class is made goes there (the linker's marker).
                        if (def.kind == .class_def) try out.append(w.a, try @import("modules/mod.zig").Linker.classMarker(w.a, def));
                    },
                    else => try w.blocks(st),
                }
            }
            if (out.items.len != bp.len) bp.* = out.items;
        }
        fn loop(w: *@This(), b: *[]*Node) anyerror!void {
            w.in_loop += 1;
            defer w.in_loop -= 1;
            try w.body(b);
        }
        fn blocks(w: *@This(), st: *Node) anyerror!void {
            switch (st.kind) {
                .if_stmt => {
                    try w.body(&st.data.if_stmt.then_body);
                    if (st.data.if_stmt.else_body != null) try w.body(&st.data.if_stmt.else_body.?);
                },
                .while_stmt => try w.loop(&st.data.while_stmt.body),
                .for_stmt => try w.loop(&st.data.for_stmt.body),
                .with_stmt => try w.body(&st.data.with_stmt.body),
                .try_stmt => {
                    const t = &st.data.try_stmt;
                    try w.body(&t.body);
                    for (t.handlers) |*h| try w.body(&h.body);
                    if (t.except_body != null) try w.body(&t.except_body.?);
                    if (t.orelse_body != null) try w.body(&t.orelse_body.?);
                    if (t.finally_body != null) try w.body(&t.finally_body.?);
                },
                else => {},
            }
        }
    };
    var w = W{ .a = a };
    var out = std.ArrayList(*Node).empty;
    for (program.data.program.body) |st| {
        if (st.kind == .function_def or st.kind == .class_def) {
            try out.append(a, st);
            continue;
        }
        const before = w.lifted.items.len;
        try w.blocks(st);
        // The functions first (a module function exists before its code
        // runs), then the statement that binds the name.
        try out.appendSlice(a, w.lifted.items[before..]);
        try out.append(a, st);
    }
    if (w.lifted.items.len > 0) program.data.program.body = out.items;
}
