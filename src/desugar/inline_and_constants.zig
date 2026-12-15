//! Speed passes: inlining integer temporaries (`InlineTemps`) and
//! propagating module constants (`ConstProp`), `pow` as an operator.
//!
//! Part of `desugar.zig` (split from it; the index re-exports every name).

const std = @import("std");
const ast = @import("../ast.zig");
const lexer = @import("../lexer.zig");
const parser = @import("../parser.zig");
const decorators = @import("../decorators.zig");
const clone = @import("../ast/clone.zig");
const Node = ast.Node;
const Diag = struct { msg: []const u8, line: usize, col: usize, file: u16 };
const run = @import("../desugar.zig").run;
const redefinitions = @import("classes.zig").redefinitions;
const lambdaDefs = @import("functions_and_values.zig").lambdaDefs;
const isCopyCapture = @import("functions_and_values.zig").isCopyCapture;
const lambdaValues = @import("functions_and_values.zig").lambdaValues;
const loopVarCells = @import("functions_and_values.zig").loopVarCells;
const bindsDeep = @import("functions_and_values.zig").bindsDeep;
const builtinValues = @import("functions_and_values.zig").builtinValues;
const descriptors = @import("classes.zig").descriptors;
const generatorMethods = @import("classes.zig").generatorMethods;
const newMethods = @import("classes.zig").newMethods;
const classGetitem = @import("classes.zig").classGetitem;
const exceptStar = @import("exceptions_and_with.zig").exceptStar;
const withInGenerators = @import("exceptions_and_with.zig").withInGenerators;
const starUnpackSources = @import("loops_and_scopes.zig").starUnpackSources;
const objectAttrCalls = @import("functions_and_values.zig").objectAttrCalls;
const posOnlyKwargs = @import("functions_and_values.zig").posOnlyKwargs;
const partialDefs = @import("functions_and_values.zig").partialDefs;
const unboundMethodCalls = @import("classes.zig").unboundMethodCalls;
const pruneUnusedModuleClasses = @import("classes.zig").pruneUnusedModuleClasses;
const MatchCtx = @import("match.zig").MatchCtx;
const MapCtx = @import("match.zig").MapCtx;
const capiRewrite = @import("modules_and_libs.zig").capiRewrite;
const subprocessText = @import("modules_and_libs.zig").subprocessText;
const gradPrelink = @import("modules_and_libs.zig").gradPrelink;
const loopVarsAfter = @import("loops_and_scopes.zig").loopVarsAfter;
const collectFors = @import("loops_and_scopes.zig").collectFors;
const usedOutside = @import("loops_and_scopes.zig").usedOutside;
const Level = @import("loops_and_scopes.zig").Level;
const findPath = @import("loops_and_scopes.zig").findPath;
const findPathIn = @import("loops_and_scopes.zig").findPathIn;
const Scan = @import("loops_and_scopes.zig").Scan;
const scanAfter = @import("loops_and_scopes.zig").scanAfter;
const mentions = @import("loops_and_scopes.zig").mentions;
const usedAnywhere = @import("loops_and_scopes.zig").usedAnywhere;
const walkBody = @import("loops_and_scopes.zig").walkBody;
const expandUnpacks = @import("loops_and_scopes.zig").expandUnpacks;
const bareRaise = @import("exceptions_and_with.zig").bareRaise;
const mutableDefault = @import("default_args.zig").mutableDefault;
const Guarded = @import("default_args.zig").Guarded;
const renameVar = @import("default_args.zig").renameVar;
const hoistable = @import("default_args.zig").hoistable;
const callableValues = @import("functions_and_values.zig").callableValues;
const zigReservedNames = @import("functions_and_values.zig").zigReservedNames;
const NameSet = @import("functions_and_values.zig").NameSet;
const boundNames = @import("functions_and_values.zig").boundNames;
const cmYieldSlot = @import("exceptions_and_with.zig").cmYieldSlot;
const countYields = @import("exceptions_and_with.zig").countYields;
const contextlibWith = @import("exceptions_and_with.zig").contextlibWith;
const enumClasses = @import("classes.zig").enumClasses;
const unittestMain = @import("modules_and_libs.zig").unittestMain;
const asyncFors = @import("loops_and_scopes.zig").asyncFors;
const initSubclass = @import("classes.zig").initSubclass;
const hasReturn = @import("classes.zig").hasReturn;
const poolMethods = @import("modules_and_libs.zig").poolMethods;
const reGroupCount = @import("modules_and_libs.zig").reGroupCount;
const reCalls = @import("modules_and_libs.zig").reCalls;
const docOf = @import("classes.zig").docOf;
const classDoc = @import("classes.zig").classDoc;
const docStrings = @import("classes.zig").docStrings;
const compScopes = @import("loops_and_scopes.zig").compScopes;
const delNames = @import("exceptions_and_with.zig").delNames;
const deletedRest = @import("exceptions_and_with.zig").deletedRest;
const raiseUnbound = @import("exceptions_and_with.zig").raiseUnbound;
const noneDefaultArgs = @import("default_args.zig").noneDefaultArgs;
const guardedDefault = @import("default_args.zig").guardedDefault;

/// Sustituye el nodo `n` por una copia de `by` conservando lo que pertenece
/// al sitio y no a la expresión: el formato de un campo de f-string
/// (`f"{n:05d}"`) y la posición.
pub fn replaceKeepFormat(n: *Node, by: *const Node) void {
    const spec = n.format_spec;
    const spec_node = n.format_spec_node;
    const line = n.line;
    const col = n.col;
    n.* = by.*;
    n.format_spec = spec;
    n.format_spec_node = spec_node;
    n.line = line;
    n.col = col;
}


/// Temporales aritméticos de una sola asignación: en
///
///     k = (i * SIDE + j) * 4
///     inst[k] = x
///     inst[k + 1] = y
///
/// `k` es un entero de Python (sin tope de tamaño), así que se guarda como un
/// entero exacto de dos palabras y cada `k + 1` comprueba desbordamiento.
/// Sustituida por su expresión, cada índice es aritmética sobre los contadores
/// del bucle, de rango conocido: entera nativa, y LLVM comparte el cálculo
/// (`k` ya no existe, pero el cálculo se hace una vez por iteración). En
/// WebAssembly, con el ejemplo de los cubos: 101 → 71 µs por fotograma.
///
/// Solo cuando es exacto: la expresión es aritmética pura sobre locales
/// (`+ - *`, negación, literales; nada que pueda lanzar ni depender de un
/// efecto), el nombre se asigna una vez y todos sus usos están después, en el
/// mismo bloque, y ningún operando cambia entre la asignación y el último uso.
pub const InlineTemps = struct {
    a: std.mem.Allocator,
    /// Nombres que valen un entero seguro ahora mismo (ver `intish`).
    ints: std.StringHashMap(void) = undefined,
    ready: bool = false,

    pub const max_nodes = 12;

    pub fn visit(c: *InlineTemps, n: *Node) void {
        if (n.kind == .function_def) c.function(n);
        ast.forEachChild(n, c, visitChild);
    }
    pub fn visitChild(c: *InlineTemps, n: *Node) void {
        c.visit(n);
    }

    pub fn function(c: *InlineTemps, f: *Node) void {
        const fd = f.data.function_def;
        if (fd.is_generator or hasKind(fd.body, .nonlocal_stmt) or hasKind(fd.body, .global_stmt)) return;
        c.ints = std.StringHashMap(void).init(c.a);
        for (fd.params) |p| {
            const an = p.type_annot orelse continue;
            if (!std.mem.eql(u8, an, "int") or p.is_vararg or p.is_kwarg) continue;
            var n: u32 = 0;
            for (fd.body) |x| n += binds(x, p.name);
            if (n == 0) c.ints.put(p.name, {}) catch {};
        }
        c.block(fd.body, fd.body, fd.params);
    }

    /// ¿Hay una sentencia de esa clase en algún sitio de `body`?
    pub fn hasKind(body: []*Node, k: ast.NodeKind) bool {
        const Ctx = struct {
            k: ast.NodeKind,
            found: bool = false,
            fn go(ctx: *@This(), n: *Node) void {
                if (ctx.found) return;
                if (n.kind == ctx.k) {
                    ctx.found = true;
                    return;
                }
                ast.forEachChild(n, ctx, go);
            }
        };
        var ctx = Ctx{ .k = k };
        for (body) |st| Ctx.go(&ctx, st);
        return ctx.found;
    }

    /// ¿Cuántas veces ata `name` este subárbol? (`assign`, `for`, `with`,
    /// `except as`, `:=`, desempaquetado, `del`, `def`, `class`, `import`)
    pub fn binds(n: *Node, name: []const u8) u32 {
        var cnt: u32 = 0;
        switch (n.kind) {
            .assign => {
                const asg = n.data.assign;
                if (asg.target_node == null and std.mem.eql(u8, asg.target, name)) cnt += 1;
                for (asg.extra_targets) |t| if (t.kind == .identifier and std.mem.eql(u8, t.data.identifier.name, name)) {
                    cnt += 1;
                };
            },
            .aug_assign => if (n.data.aug_assign.target_node == null and std.mem.eql(u8, n.data.aug_assign.target, name)) {
                cnt += 1;
            },
            .tuple_unpack => for (n.data.tuple_unpack.targets) |t| if (std.mem.eql(u8, t, name)) {
                cnt += 1;
            },
            .for_stmt => if (std.mem.eql(u8, n.data.for_stmt.var_name, name)) {
                cnt += 1;
            },
            .with_stmt => for (n.data.with_stmt.items) |it| if (it.var_name) |v| if (std.mem.eql(u8, v, name)) {
                cnt += 1;
            },
            .try_stmt => for (n.data.try_stmt.handlers) |h| if (h.name) |v| if (std.mem.eql(u8, v, name)) {
                cnt += 1;
            },
            .walrus_expr => if (std.mem.eql(u8, n.data.walrus_expr.name, name)) {
                cnt += 1;
            },
            .del_stmt => if (n.data.del_stmt.target.kind == .identifier and std.mem.eql(u8, n.data.del_stmt.target.data.identifier.name, name)) {
                cnt += 1;
            },
            .function_def => if (std.mem.eql(u8, n.data.function_def.name, name)) {
                cnt += 1;
            },
            .class_def => if (std.mem.eql(u8, n.data.class_def.name, name)) {
                cnt += 1;
            },
            .import_stmt => {
                const imp = n.data.import_stmt;
                if (imp.alias) |al| if (std.mem.eql(u8, al, name)) {
                    cnt += 1;
                };
                for (imp.names) |nm| if (std.mem.eql(u8, nm.alias orelse nm.name, name)) {
                    cnt += 1;
                };
            },
            .match_stmt => cnt += 1, // patrones: en la duda, ata
            else => {},
        }
        const Ctx = struct {
            name: []const u8,
            cnt: u32,
            fn go(ctx: *@This(), x: *Node) void {
                ctx.cnt += binds(x, ctx.name);
            }
        };
        var ctx = Ctx{ .name = name, .cnt = cnt };
        ast.forEachChild(n, &ctx, Ctx.go);
        return ctx.cnt;
    }

    /// Lecturas de `name` (identificadores) en el subárbol, y si alguna cae
    /// dentro de un lambda, una comprensión o una función anidada.
    pub const Refs = struct { n: u32 = 0, hidden: bool = false };
    pub fn refs(n: *Node, name: []const u8, inner: bool, out: *Refs) void {
        if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, name)) {
            out.n += 1;
            if (inner) out.hidden = true;
        }
        const in_nested = inner or n.kind == .lambda_expr or n.kind == .list_comp or n.kind == .set_comp or
            n.kind == .dict_comp or n.kind == .function_def or n.kind == .class_def or n.kind == .yield_expr;
        const Ctx = struct {
            name: []const u8,
            nested: bool,
            out: *Refs,
            fn go(ctx: *@This(), x: *Node) void {
                refs(x, ctx.name, ctx.nested, ctx.out);
            }
        };
        var ctx = Ctx{ .name = name, .nested = in_nested, .out = out };
        ast.forEachChild(n, &ctx, Ctx.go);
    }

    /// La expresión es aritmética pura: literales, nombres y `+ - *`.
    pub fn pure(e: *Node, count: *u32) bool {
        count.* += 1;
        if (count.* > max_nodes) return false;
        return switch (e.kind) {
            .int_literal, .float_literal, .identifier => true,
            .unary_op => e.data.unary_op.op == .neg and pure(e.data.unary_op.operand, count),
            .binary_op => blk: {
                const b = e.data.binary_op;
                if (b.op != .add and b.op != .sub and b.op != .mul) break :blk false;
                break :blk pure(b.left, count) and pure(b.right, count);
            },
            else => false,
        };
    }

    pub fn operands(e: *Node, out: *std.ArrayList([]const u8), a: std.mem.Allocator) void {
        switch (e.kind) {
            .identifier => out.append(a, e.data.identifier.name) catch {},
            .unary_op => operands(e.data.unary_op.operand, out, a),
            .binary_op => {
                operands(e.data.binary_op.left, out, a);
                operands(e.data.binary_op.right, out, a);
            },
            else => {},
        }
    }

    pub fn clone(c: *InlineTemps, e: *Node) ?*Node {
        const x = c.a.create(Node) catch return null;
        x.* = e.*;
        switch (e.kind) {
            .unary_op => x.data = .{ .unary_op = .{ .op = e.data.unary_op.op, .operand = c.clone(e.data.unary_op.operand) orelse return null } },
            .binary_op => x.data = .{ .binary_op = .{ .op = e.data.binary_op.op, .left = c.clone(e.data.binary_op.left) orelse return null, .right = c.clone(e.data.binary_op.right) orelse return null } },
            else => {},
        }
        x.type_id = 0;
        return x;
    }

    pub fn substitute(c: *InlineTemps, n: *Node, name: []const u8, expr: *Node) void {
        const Ctx = struct {
            c: *InlineTemps,
            name: []const u8,
            expr: *Node,
            fn go(ctx: *@This(), x: *Node) void {
                ctx.c.substitute(x, ctx.name, ctx.expr);
            }
        };
        var ctx = Ctx{ .c = c, .name = name, .expr = expr };
        ast.forEachChild(n, &ctx, Ctx.go);
        if (n.kind == .identifier and std.mem.eql(u8, n.data.identifier.name, name)) {
            if (c.clone(expr)) |cl| replaceKeepFormat(n, cl);
        }
    }

    /// Un bloque: sus asignaciones candidatas, y los bloques de dentro.
    pub fn block(c: *InlineTemps, body: []*Node, fn_body: []*Node, params: []ast.Param) void {
        var i: usize = 0;
        while (i < body.len) : (i += 1) {
            const st = body[i];
            if (st.kind == .assign) if (c.tryInline(body, i, fn_body, params)) {
                // La asignación ya no está: se quita del bloque (el bloque es
                // un slice del AST; se compacta y se recorta).
                continue;
            };
            c.nested(st, fn_body, params);
        }
    }

    pub fn nested(c: *InlineTemps, st: *Node, fn_body: []*Node, params: []ast.Param) void {
        switch (st.kind) {
            .for_stmt => {
                const f = st.data.for_stmt;
                // El contador de un `for ... in range(...)` es un entero, si
                // solo se ata ahí.
                const is_range = f.iter.kind == .call and f.iter.data.call.callee.kind == .identifier and
                    std.mem.eql(u8, f.iter.data.call.callee.data.identifier.name, "range");
                var added = false;
                if (is_range) {
                    var n: u32 = 0;
                    for (fn_body) |x| n += binds(x, f.var_name);
                    if (n == 1 and !c.ints.contains(f.var_name)) {
                        c.ints.put(f.var_name, {}) catch {};
                        added = true;
                    }
                }
                c.block(f.body, fn_body, params);
                if (added) _ = c.ints.remove(f.var_name);
            },
            .while_stmt => c.block(st.data.while_stmt.body, fn_body, params),
            .if_stmt => {
                c.block(st.data.if_stmt.then_body, fn_body, params);
                if (st.data.if_stmt.else_body) |eb| c.block(eb, fn_body, params);
            },
            .with_stmt => c.block(st.data.with_stmt.body, fn_body, params),
            else => {},
        }
    }

    /// ¿Es un entero seguro? Literales, contadores de un `for ... in range`
    /// (atados solo ahí) y parámetros `int` sin reasignar, con `+ - *` y la
    /// negación. Con ellos, sustituir no cambia nada observable: los enteros
    /// no se mutan, no hay alias ni identidad, y la aritmética no lanza.
    pub fn intish(c: *InlineTemps, e: *Node) bool {
        return switch (e.kind) {
            .int_literal => true,
            .identifier => c.ints.contains(e.data.identifier.name),
            .unary_op => e.data.unary_op.op == .neg and c.intish(e.data.unary_op.operand),
            .binary_op => blk: {
                const b = e.data.binary_op;
                if (b.op != .add and b.op != .sub and b.op != .mul) break :blk false;
                break :blk c.intish(b.left) and c.intish(b.right);
            },
            else => false,
        };
    }

    pub fn tryInline(c: *InlineTemps, body: []*Node, i: usize, fn_body: []*Node, params: []ast.Param) bool {
        const st = body[i];
        const asg = st.data.assign;
        if (asg.target_node != null or asg.extra_targets.len != 0 or asg.type_annot != null or asg.target.len == 0) return false;
        const name = asg.target;
        var cnt: u32 = 0;
        if (!pure(asg.value, &cnt) or !c.intish(asg.value)) return false;
        // Se asigna una sola vez en toda la función, y no es un parámetro.
        var total: u32 = 0;
        for (fn_body) |x| total += binds(x, name);
        if (total != 1) return false;
        for (params) |p| if (std.mem.eql(u8, p.name, name)) return false;
        // Todos sus usos están después, en este bloque, y a la vista (no
        // dentro de un lambda, una comprensión o una función anidada).
        var all = Refs{};
        for (fn_body) |x| refs(x, name, false, &all);
        var after = Refs{};
        for (body[i + 1 ..]) |x| refs(x, name, false, &after);
        if (all.n != after.n or after.hidden or after.n == 0 or after.n > 8) return false;
        // Los operandos no cambian entre la asignación y el último uso.
        var ops = std.ArrayList([]const u8).empty;
        operands(asg.value, &ops, c.a);
        for (ops.items) |op| {
            if (std.mem.eql(u8, op, name)) return false;
            for (body[i + 1 ..]) |x| if (binds(x, op) != 0) return false;
        }
        for (body[i + 1 ..]) |x| c.substitute(x, name, asg.value);
        st.kind = .pass_stmt;
        st.data = .{ .pass_stmt = {} };
        return true;
    }
};


/// Constantes de módulo: `SIDE = 40`, `N = SIDE * SIDE`, `PI = 3.14`... Un
/// nombre de nivel de módulo que se asigna una sola vez, con un literal o una
/// expresión de constantes, vale lo mismo en todo el programa: sus lecturas
/// pasan a ser el literal. Sin esto `i * SIDE + j` es aritmética entera exacta
/// sobre una variable global (con comprobación de desbordamiento en cada
/// operación); con `40` el compilador sabe el rango de todo y lo hace nativo.
/// La asignación se queda (el nombre sigue existiendo para `globals()`, para
/// un `import` desde otro módulo...). No se toca en un programa que use
/// `eval`/`exec`/`globals`/`vars`/`setattr`/`getattr`: el texto podría
/// reasignarlo.
pub fn constProp(a: std.mem.Allocator, program: *Node) !void {
    const body = program.data.program.body;
    var cp = ConstProp{ .a = a, .consts = std.StringHashMap(*Node).init(a), .binds = std.StringHashMap(u32).init(a) };
    // 1. Todo lo que ata un nombre, en el programa entero.
    for (body) |st| cp.countBinds(st);
    if (cp.dynamic) return;
    // 2. Los candidatos: asignaciones de nivel de módulo, en orden (una
    // constante puede usar las anteriores).
    for (body) |st| {
        if (st.kind != .assign) continue;
        const asg = st.data.assign;
        if (asg.target_node != null or asg.extra_targets.len != 0 or asg.target.len == 0) continue;
        if (asg.type_annot) |an| if (!std.mem.eql(u8, an, "int") and !std.mem.eql(u8, an, "float")) continue;
        if ((cp.binds.get(asg.target) orelse 0) != 1) continue;
        if (cp.fold(asg.value)) |lit| {
            // `X: float = 3` no es un entero.
            if (asg.type_annot != null and std.mem.eql(u8, asg.type_annot.?, "float") and lit.kind != .float_literal) continue;
            if (asg.type_annot != null and std.mem.eql(u8, asg.type_annot.?, "int") and lit.kind != .int_literal) continue;
            try cp.consts.put(asg.target, lit);
        }
    }
    if (cp.consts.count() == 0) return;
    // 3. Las lecturas.
    for (body) |st| cp.substitute(st);
}


/// Integer arithmetic on literals (`(4) - 1`, `8 << 20`, `2 ** 10`) is the
/// literal of its value, as CPython's compiler folds it: anywhere in the
/// program, so a `range` bound or an operand written so is as known as a
/// literal. (Only what fits a small int; the operations Python defines the
/// same way at every evaluation.)
pub fn foldConstants(a: std.mem.Allocator, program: *Node) void {
    var cp = ConstProp{ .a = a, .consts = std.StringHashMap(*Node).init(a), .binds = std.StringHashMap(u32).init(a) };
    for (program.data.program.body) |st| foldIn(&cp, st);
}

fn foldIn(cp: *ConstProp, n: *Node) void {
    ast.forEachChild(n, cp, foldIn);
    if (n.kind != .binary_op or n.data.binary_op.inplace) return;
    const v = cp.intValue(n) orelse return;
    const lit = cp.lit(n, v) orelse return;
    replaceKeepFormat(n, lit);
}

pub const ConstProp = struct {
    a: std.mem.Allocator,
    consts: std.StringHashMap(*Node),
    binds: std.StringHashMap(u32),
    dynamic: bool = false,

    pub const dyn_names = [_][]const u8{ "eval", "exec", "globals", "vars", "locals", "setattr", "__zy_rawsetattr", "__zy_dictsetattr", "__import__" };

    pub fn bind(c: *ConstProp, name: []const u8) void {
        const e = c.binds.getOrPut(name) catch return;
        if (!e.found_existing) e.value_ptr.* = 0;
        e.value_ptr.* += 1;
    }

    pub fn countBinds(c: *ConstProp, n: *Node) void {
        switch (n.kind) {
            .assign => {
                const asg = n.data.assign;
                if (asg.target_node == null and asg.target.len > 0) c.bind(asg.target);
                for (asg.extra_targets) |t| if (t.kind == .identifier) c.bind(t.data.identifier.name);
            },
            .aug_assign => if (n.data.aug_assign.target_node == null) c.bind(n.data.aug_assign.target),
            .tuple_unpack => for (n.data.tuple_unpack.targets) |t| c.bind(t),
            .for_stmt => c.bind(n.data.for_stmt.var_name),
            .with_stmt => for (n.data.with_stmt.items) |it| if (it.var_name) |v| c.bind(v),
            .try_stmt => for (n.data.try_stmt.handlers) |h| if (h.name) |v| c.bind(v),
            .walrus_expr => c.bind(n.data.walrus_expr.name),
            .function_def => c.bind(n.data.function_def.name),
            .class_def => c.bind(n.data.class_def.name),
            .global_stmt => for (n.data.global_stmt.names) |v| c.bind(v),
            .nonlocal_stmt => for (n.data.nonlocal_stmt.names) |v| c.bind(v),
            .del_stmt => if (n.data.del_stmt.target.kind == .identifier) c.bind(n.data.del_stmt.target.data.identifier.name),
            .import_stmt => {
                const imp = n.data.import_stmt;
                if (imp.alias) |al| c.bind(al);
                for (imp.names) |nm| c.bind(nm.alias orelse nm.name);
            },
            .match_stmt => {},
            .identifier => {
                for (dyn_names) |d| if (std.mem.eql(u8, d, n.data.identifier.name)) {
                    c.dynamic = true;
                };
            },
            else => {},
        }
        ast.forEachChild(n, c, countChild);
    }
    pub fn countChild(c: *ConstProp, n: *Node) void {
        c.countBinds(n);
    }

    pub fn lit(c: *ConstProp, at: *Node, v: i128) ?*Node {
        // Dentro de un i64 sobrado: lo que se pliega tiene que seguir siendo
        // un entero nativo cómodo para el compilador.
        if (v > (1 << 62) or v < -(1 << 62)) return null;
        const x = c.a.create(Node) catch return null;
        const mag: i128 = if (v < 0) -v else v;
        const text = std.fmt.allocPrint(c.a, "{d}", .{mag}) catch return null;
        x.* = .{ .kind = .int_literal, .line = at.line, .col = at.col, .file = at.file, .data = .{ .int_literal = .{ .text = text, .value = mag } } };
        if (v >= 0) return x;
        const neg = c.a.create(Node) catch return null;
        neg.* = .{ .kind = .unary_op, .line = at.line, .col = at.col, .file = at.file, .data = .{ .unary_op = .{ .op = .neg, .operand = x } } };
        return neg;
    }

    pub fn intValue(c: *ConstProp, n: *Node) ?i128 {
        switch (n.kind) {
            .int_literal => return if (n.data.int_literal.big) null else n.data.int_literal.value,
            .unary_op => {
                const u = n.data.unary_op;
                if (u.op != .neg) return null;
                return -(c.intValue(u.operand) orelse return null);
            },
            .identifier => {
                const k = c.consts.get(n.data.identifier.name) orelse return null;
                return c.intValue(k);
            },
            .binary_op => {
                const b = n.data.binary_op;
                const l = c.intValue(b.left) orelse return null;
                const r = c.intValue(b.right) orelse return null;
                const lim: i128 = 1 << 62;
                switch (b.op) {
                    .add => return l + r,
                    .sub => return l - r,
                    .mul => {
                        if (@abs(l) >= lim or @abs(r) >= lim) return null;
                        return l * r;
                    },
                    .floordiv => {
                        if (r == 0) return null;
                        return @divFloor(l, r);
                    },
                    .mod => {
                        // (A negative divisor: Python's sign rule, not
                        // folded here.)
                        if (r <= 0) return null;
                        return @mod(l, r);
                    },
                    .pow => {
                        if (r < 0 or r > 64) return null;
                        var acc: i128 = 1;
                        var i: i128 = 0;
                        while (i < r) : (i += 1) {
                            if (@abs(acc) >= lim or @abs(l) >= lim) return null;
                            acc *= l;
                        }
                        return acc;
                    },
                    .bit_and => return l & r,
                    .bit_or => return l | r,
                    .bit_xor => return l ^ r,
                    .bit_lshift => {
                        if (r < 0 or r > 62) return null;
                        return l << @intCast(r);
                    },
                    .bit_rshift => {
                        if (r < 0 or r > 126) return null;
                        return l >> @intCast(r);
                    },
                    else => return null,
                }
            },
            else => return null,
        }
    }

    /// El literal equivalente a una expresión constante, o null.
    pub fn fold(c: *ConstProp, n: *Node) ?*Node {
        if (n.kind == .float_literal) return n;
        if (n.kind == .unary_op and n.data.unary_op.op == .neg and n.data.unary_op.operand.kind == .float_literal) return n;
        if (n.kind == .identifier) {
            if (c.consts.get(n.data.identifier.name)) |k| return k;
        }
        const v = c.intValue(n) orelse return null;
        return c.lit(n, v);
    }

    pub fn substitute(c: *ConstProp, n: *Node) void {
        // La asignación de la propia constante no se toca.
        if (n.kind == .assign and n.data.assign.target_node == null and c.consts.contains(n.data.assign.target)) return;
        ast.forEachChild(n, c, substChild);
        if (n.kind == .identifier) {
            if (c.consts.get(n.data.identifier.name)) |k| {
                replaceKeepFormat(n, k);
                n.type_id = 0;
            }
        }
    }
    pub fn substChild(c: *ConstProp, n: *Node) void {
        c.substitute(n);
    }
};


/// `pow(a, b)` es, en Python, exactamente `a ** b` (con tres argumentos es la
/// potencia modular, que no se toca). Escrito como operador sigue las mismas
/// reglas de tipos: `pow(2, -1)` es 0.5 igual que `2 ** -1`. Una función del
/// usuario llamada `pow` ya está renombrada (`zy_pow`) y no se confunde.
pub fn powCalls(n: *Node) void {
    ast.forEachChild(n, {}, struct {
        fn f(_: void, c: *Node) void {
            powCalls(c);
        }
    }.f);
    if (n.kind != .call) return;
    const c = n.data.call;
    if (c.callee.kind != .identifier or !std.mem.eql(u8, c.callee.data.identifier.name, "pow")) return;
    if (c.args.len != 2 or c.kwargs.len > 0 or c.star_args != null or c.star_kwargs != null) return;
    n.kind = .binary_op;
    n.data = .{ .binary_op = .{ .op = .pow, .left = c.args[0], .right = c.args[1] } };
}
