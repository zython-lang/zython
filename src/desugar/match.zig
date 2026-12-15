//! `match`/`case` rewritten as `if` chains (`MatchCtx`, `MapCtx`).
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
const __vars_desugar = @import("../desugar.zig");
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
const replaceKeepFormat = @import("inline_and_constants.zig").replaceKeepFormat;
const InlineTemps = @import("inline_and_constants.zig").InlineTemps;
const constProp = @import("inline_and_constants.zig").constProp;
const ConstProp = @import("inline_and_constants.zig").ConstProp;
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
const powCalls = @import("inline_and_constants.zig").powCalls;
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

/// `match` → una cadena de `if` con la semántica de Python (PEP 634):
///
///     match <sujeto>:                  __zy_matchN = <sujeto>
///         case [a, *r] if a > 0:       if (isinstance(__zy_matchN, list) or
///             ...                          isinstance(__zy_matchN, tuple)) and
///         case {"k": v}:                   len(__zy_matchN) >= 1:
///             ...                          a = __zy_matchN[0]
///                                          r = list(__zy_matchN[1:])
///                                          if a > 0: __zy_mdoneN = True; ...
///                                      if not __zy_mdoneN: ...
///
/// Las comprobaciones de tipo sobre un sujeto de tipo conocido se deciden al
/// compilar (static_none.zig), y la rama imposible ni se tipa ni se emite: un
/// `match` sobre un int no genera nada de los casos de listas.
pub const MatchCtx = struct {
    a: std.mem.Allocator,
    classes: *std.StringHashMap(*Node),
    n: usize = 0,
    err: ?anyerror = null,

    pub const Stmts = std.ArrayList(*Node);
    pub const builtin_classes = [_][]const u8{ "bool", "bytearray", "bytes", "dict", "float", "frozenset", "int", "list", "set", "str", "tuple" };

    pub fn visit(c: *MatchCtx, x: *Node) void {
        ast.forEachChild(x, c, visitChild);
        if (x.kind == .match_stmt) c.lower(x) catch |e| {
            if (c.err == null) c.err = e;
        };
    }
    pub fn visitChild(c: *MatchCtx, x: *Node) void {
        c.visit(x);
    }

    // ── Constructores de nodos ──
    pub fn mk(c: *MatchCtx, at: *Node, kind: ast.NodeKind, data: Node.Data) !*Node {
        const x = try c.a.create(Node);
        x.* = .{ .kind = kind, .line = at.line, .col = at.col, .file = at.file, .data = data };
        return x;
    }
    pub fn id(c: *MatchCtx, at: *Node, name: []const u8) !*Node {
        return c.mk(at, .identifier, .{ .identifier = .{ .name = name } });
    }
    pub fn int(c: *MatchCtx, at: *Node, v: i128) !*Node {
        const lit = try c.mk(at, .int_literal, .{ .int_literal = .{ .text = try std.fmt.allocPrint(c.a, "{d}", .{@abs(v)}), .value = @intCast(@abs(v)) } });
        if (v >= 0) return lit;
        return c.mk(at, .unary_op, .{ .unary_op = .{ .op = .neg, .operand = lit } });
    }
    pub fn str(c: *MatchCtx, at: *Node, v: []const u8) !*Node {
        return c.mk(at, .string_literal, .{ .string_literal = .{ .value = v } });
    }
    pub fn boolean(c: *MatchCtx, at: *Node, v: bool) !*Node {
        return c.mk(at, .bool_literal, .{ .bool_literal = .{ .value = v } });
    }
    /// The subject and its parts are named in several places (the test,
    /// the bindings): each use gets its own node, so the type one use takes
    /// (a binding inside a narrowed branch) does not leak into another.
    pub fn fresh(c: *MatchCtx, n: *Node) !*Node {
        return switch (n.kind) {
            .identifier, .index, .member => try clone.node(c.a, n),
            else => n,
        };
    }
    pub fn call(c: *MatchCtx, at: *Node, callee: *Node, args: []const *Node) !*Node {
        const as = try c.a.alloc(*Node, args.len);
        for (args, 0..) |x, i| as[i] = try c.fresh(x);
        return c.mk(at, .call, .{ .call = .{ .callee = callee, .args = as } });
    }
    pub fn callName(c: *MatchCtx, at: *Node, name: []const u8, args: []const *Node) !*Node {
        return c.call(at, try c.id(at, name), args);
    }
    pub fn bin(c: *MatchCtx, at: *Node, op: ast.BinOp, l: *Node, r: *Node) !*Node {
        return c.mk(at, .binary_op, .{ .binary_op = .{ .op = op, .left = try c.fresh(l), .right = try c.fresh(r) } });
    }
    pub fn not_(c: *MatchCtx, at: *Node, x: *Node) !*Node {
        return c.mk(at, .unary_op, .{ .unary_op = .{ .op = .not, .operand = x } });
    }
    pub fn index(c: *MatchCtx, at: *Node, t: *Node, i: *Node) !*Node {
        return c.mk(at, .index, .{ .index = .{ .target = try c.fresh(t), .index = i } });
    }
    pub fn member(c: *MatchCtx, at: *Node, t: *Node, name: []const u8) !*Node {
        return c.mk(at, .member, .{ .member = .{ .target = try c.fresh(t), .name = name } });
    }
    pub fn assign(c: *MatchCtx, at: *Node, name: []const u8, v: *Node) !*Node {
        return c.mk(at, .assign, .{ .assign = .{ .target = name, .value = try c.fresh(v) } });
    }
    pub fn ifStmt(c: *MatchCtx, at: *Node, cond: *Node, then: []*Node, els: ?[]*Node) !*Node {
        return c.mk(at, .if_stmt, .{ .if_stmt = .{ .cond = cond, .then_body = then, .else_body = els } });
    }
    pub fn exprStmt(c: *MatchCtx, at: *Node, e: *Node) !*Node {
        return c.mk(at, .expr_stmt, .{ .expr_stmt = .{ .expr = e } });
    }
    /// `l and r`, con null como "siempre cierto".
    pub fn and_(c: *MatchCtx, at: *Node, l: ?*Node, r: ?*Node) !?*Node {
        const x = l orelse return r;
        const y = r orelse return x;
        return try c.bin(at, .logic_and, x, y);
    }

    pub fn fail(c: *MatchCtx, at: *Node, comptime msg: []const u8) anyerror {
        _ = c;
        __vars_desugar.diag = .{ .msg = msg, .line = at.line, .col = at.col, .file = at.file };
        return error.InvalidPattern;
    }

    // ── Patrones ──

    /// ¿Ata el patrón algún nombre?
    pub fn captures(p: *Node) bool {
        return switch (p.kind) {
            .identifier => !std.mem.eql(u8, p.data.identifier.name, "_"),
            .walrus_expr => true,
            .star_expr => !std.mem.eql(u8, p.data.star_expr.value.data.identifier.name, "_"),
            .list => for (p.data.list.elements) |e| {
                if (captures(e)) break true;
            } else false,
            .tuple => for (p.data.tuple.elements) |e| {
                if (captures(e)) break true;
            } else false,
            .dict => for (p.data.dict.entries) |e| {
                if (e.key.kind == .star_expr) break true;
                if (captures(e.value)) break true;
            } else false,
            .call => blk: {
                for (p.data.call.args) |e| if (captures(e)) break :blk true;
                for (p.data.call.kwargs) |k| if (captures(k.value)) break :blk true;
                break :blk false;
            },
            .binary_op => p.data.binary_op.op == .bit_or and (captures(p.data.binary_op.left) or captures(p.data.binary_op.right)),
            else => false,
        };
    }

    /// Las alternativas de un patrón: un `|` con capturas se reparte hacia
    /// fuera (`[1 | 2 as d]` → `[1 as d]`, `[2 as d]`); sin capturas se queda
    /// como un `or` dentro de la comprobación.
    pub fn alternatives(c: *MatchCtx, p: *Node) error{OutOfMemory}![]*Node {
        var out = Stmts.empty;
        switch (p.kind) {
            .binary_op => if (p.data.binary_op.op == .bit_or and captures(p)) {
                try out.appendSlice(c.a, try c.alternatives(p.data.binary_op.left));
                try out.appendSlice(c.a, try c.alternatives(p.data.binary_op.right));
                return out.items;
            },
            .walrus_expr => {
                for (try c.alternatives(p.data.walrus_expr.value)) |alt| {
                    try out.append(c.a, try c.mk(p, .walrus_expr, .{ .walrus_expr = .{ .name = p.data.walrus_expr.name, .value = alt } }));
                }
                return out.items;
            },
            .list, .tuple => {
                const elems = if (p.kind == .list) p.data.list.elements else p.data.tuple.elements;
                const combos = try c.product(elems);
                for (combos) |cmb| {
                    try out.append(c.a, if (p.kind == .list)
                        try c.mk(p, .list, .{ .list = .{ .elements = cmb } })
                    else
                        try c.mk(p, .tuple, .{ .tuple = .{ .elements = cmb } }));
                }
                return out.items;
            },
            .call => {
                const cl = p.data.call;
                const vals = try c.a.alloc(*Node, cl.args.len + cl.kwargs.len);
                for (cl.args, 0..) |x, i| vals[i] = x;
                for (cl.kwargs, 0..) |k, i| vals[cl.args.len + i] = k.value;
                for (try c.product(vals)) |cmb| {
                    const kws = try c.a.alloc(ast.KwArg, cl.kwargs.len);
                    for (cl.kwargs, 0..) |k, i| kws[i] = .{ .name = k.name, .value = cmb[cl.args.len + i] };
                    try out.append(c.a, try c.mk(p, .call, .{ .call = .{ .callee = cl.callee, .args = cmb[0..cl.args.len], .kwargs = kws } }));
                }
                return out.items;
            },
            .dict => {
                const es = p.data.dict.entries;
                const vals = try c.a.alloc(*Node, es.len);
                for (es, 0..) |e, i| vals[i] = e.value;
                for (try c.product(vals)) |cmb| {
                    const ne = try c.a.alloc(ast.DictEntry, es.len);
                    for (es, 0..) |e, i| ne[i] = .{ .key = e.key, .value = cmb[i] };
                    try out.append(c.a, try c.mk(p, .dict, .{ .dict = .{ .entries = ne } }));
                }
                return out.items;
            },
            else => {},
        }
        try out.append(c.a, p);
        return out.items;
    }

    /// Todas las combinaciones de las alternativas de cada elemento.
    pub fn product(c: *MatchCtx, elems: []const *Node) error{OutOfMemory}![][]*Node {
        var acc = std.ArrayList([]*Node).empty;
        try acc.append(c.a, &.{});
        for (elems) |e| {
            const alts: []*Node = if (e.kind == .star_expr) try c.a.dupe(*Node, &.{e}) else try c.alternatives(e);
            var next = std.ArrayList([]*Node).empty;
            for (acc.items) |prefix| for (alts) |alt| {
                const cmb = try c.a.alloc(*Node, prefix.len + 1);
                @memcpy(cmb[0..prefix.len], prefix);
                cmb[prefix.len] = alt;
                try next.append(c.a, cmb);
            };
            acc = next;
        }
        return acc.items;
    }

    /// Los nombres de `__match_args__` de una clase del programa: el de la
    /// clase, o los campos de una `@dataclass` en orden. null si no tiene.
    pub fn matchArgs(c: *MatchCtx, name: []const u8) !?[]const []const u8 {
        const cd_node = c.classes.get(name) orelse return null;
        const cd = cd_node.data.class_def;
        for (cd.class_attrs) |ca| {
            if (ca.kind != .assign or ca.data.assign.target_node != null) continue;
            if (!std.mem.eql(u8, ca.data.assign.target, "__match_args__")) continue;
            const v = ca.data.assign.value;
            const els: []*Node = switch (v.kind) {
                .tuple => v.data.tuple.elements,
                .list => v.data.list.elements,
                else => return null,
            };
            var names = std.ArrayList([]const u8).empty;
            for (els) |e| {
                if (e.kind != .string_literal) return null;
                try names.append(c.a, e.data.string_literal.value);
            }
            return names.items;
        }
        if (!cd.is_dataclass) return null;
        // Los de una dataclass: sus campos de `__init__` que no son solo por
        // nombre, en orden (como CPython).
        var names = std.ArrayList([]const u8).empty;
        for (cd.dc_fields) |f| if (f.init and !f.kw_only) try names.append(c.a, f.name);
        return names.items;
    }

    pub fn isBuiltinClass(name: []const u8) bool {
        for (builtin_classes) |b| if (std.mem.eql(u8, b, name)) return true;
        return false;
    }

    /// La comprobación de que `s` encaja con `p` (null: siempre), y en
    /// `binds` las asignaciones de sus capturas, en orden.
    pub fn check(c: *MatchCtx, p: *Node, s: *Node, binds: *Stmts) anyerror!?*Node {
        switch (p.kind) {
            .identifier => {
                const nm = p.data.identifier.name;
                if (!std.mem.eql(u8, nm, "_")) try binds.append(c.a, try c.assign(p, nm, s));
                return null;
            },
            .walrus_expr => {
                const t = try c.check(p.data.walrus_expr.value, s, binds);
                try binds.append(c.a, try c.assign(p, p.data.walrus_expr.name, s));
                return t;
            },
            .member => return try c.bin(p, .eq, s, p),
            .none_literal => return try c.bin(p, .is, s, p),
            // `case True:` solo encaja con True (1 == True, pero no es True).
            .bool_literal => return try c.and_(p, try c.callName(p, "isinstance", &.{ s, try c.id(p, "bool") }), try c.bin(p, .eq, s, p)),
            .int_literal, .float_literal, .string_literal, .unary_op, .fstring => return try c.bin(p, .eq, s, p),
            .binary_op => {
                const b = p.data.binary_op;
                if (b.op != .bit_or) return c.fail(p, "unsupported pattern");
                var none_binds = Stmts.empty;
                const l = try c.check(b.left, s, &none_binds);
                const r = try c.check(b.right, s, &none_binds);
                if (l == null or r == null) return null;
                return try c.bin(p, .logic_or, l.?, r.?);
            },
            .list, .tuple => {
                const elems = if (p.kind == .list) p.data.list.elements else p.data.tuple.elements;
                var star: ?usize = null;
                for (elems, 0..) |e, i| if (e.kind == .star_expr) {
                    if (star != null) return c.fail(p, "multiple starred names in sequence pattern");
                    star = i;
                };
                const n = elems.len;
                var t: ?*Node = try c.bin(p, .logic_or, try c.callName(p, "isinstance", &.{ s, try c.id(p, "list") }), try c.callName(p, "isinstance", &.{ s, try c.id(p, "tuple") }));
                const len_s = try c.callName(p, "len", &.{s});
                t = try c.and_(p, t, if (star) |_| try c.bin(p, .ge, len_s, try c.int(p, @intCast(n - 1))) else try c.bin(p, .eq, len_s, try c.int(p, @intCast(n))));
                for (elems, 0..) |e, i| {
                    if (star) |k| if (i == k) {
                        const nm = e.data.star_expr.value.data.identifier.name;
                        if (std.mem.eql(u8, nm, "_")) continue;
                        const after = n - 1 - k;
                        const upper: ?*Node = if (after == 0) null else try c.bin(p, .sub, try c.callName(p, "len", &.{s}), try c.int(p, @intCast(after)));
                        const sl = try c.mk(p, .slice, .{ .slice = .{ .target = s, .lower = try c.int(p, @intCast(k)), .upper = upper, .step = null } });
                        try binds.append(c.a, try c.assign(p, nm, try c.callName(p, "list", &.{sl})));
                        continue;
                    };
                    const ix: i128 = if (star) |k| (if (i < k) @intCast(i) else -@as(i128, @intCast(n - i))) else @intCast(i);
                    t = try c.and_(p, t, try c.check(e, try c.index(p, s, try c.int(p, ix)), binds));
                }
                return t;
            },
            .dict => {
                var t: ?*Node = try c.callName(p, "isinstance", &.{ s, try c.id(p, "dict") });
                var keys = Stmts.empty;
                var rest: ?[]const u8 = null;
                for (p.data.dict.entries) |e| {
                    if (e.key.kind == .star_expr) {
                        rest = e.key.data.star_expr.value.data.identifier.name;
                        continue;
                    }
                    try keys.append(c.a, e.key);
                    t = try c.and_(p, t, try c.bin(p, .in, e.key, s));
                    t = try c.and_(p, t, try c.check(e.value, try c.index(p, s, e.key), binds));
                }
                if (rest) |r| {
                    // `**rest`: `{k: s[k] for k in s if k not in (<keys>)}`,
                    // which also works when `s` is a dynamic value.
                    c.n += 1;
                    const kv = try std.fmt.allocPrint(c.a, "__zy_mk{d}", .{c.n});
                    const clauses = try c.a.alloc(ast.CompClause, 1);
                    var cond: ?*Node = null;
                    if (keys.items.len > 0) {
                        const tup = try c.mk(p, .list, .{ .list = .{ .elements = try c.a.dupe(*Node, keys.items) } });
                        cond = try c.bin(p, .not_in, try c.id(p, kv), tup);
                    }
                    clauses[0] = .{ .var_name = kv, .iter = s, .cond = cond };
                    const comp = try c.mk(p, .dict_comp, .{ .dict_comp = .{ .key = try c.id(p, kv), .value = try c.index(p, s, try c.id(p, kv)), .clauses = clauses } });
                    try binds.append(c.a, try c.assign(p, r, comp));
                }
                return t;
            },
            .call => {
                const cl = p.data.call;
                const cname: []const u8 = switch (cl.callee.kind) {
                    .identifier => cl.callee.data.identifier.name,
                    .member => cl.callee.data.member.name,
                    else => return c.fail(p, "unsupported class pattern"),
                };
                var t: ?*Node = try c.callName(p, "isinstance", &.{ s, cl.callee });
                if (cl.args.len > 0) {
                    if (isBuiltinClass(cname)) {
                        if (cl.args.len > 1) return c.fail(p, "a builtin class pattern accepts 1 positional sub-pattern");
                        t = try c.and_(p, t, try c.check(cl.args[0], s, binds));
                    } else if (try c.matchArgs(cname)) |ma| {
                        if (cl.args.len > ma.len) {
                            const msg = try std.fmt.allocPrint(c.a, "{s}() accepts {d} positional sub-pattern{s} ({d} given)", .{ cname, ma.len, if (ma.len == 1) "" else "s", cl.args.len });
                            try binds.append(c.a, try c.mk(p, .raise_stmt, .{ .raise_stmt = .{ .value = try c.callName(p, "TypeError", &.{try c.str(p, msg)}) } }));
                        } else for (cl.args, 0..) |x, i| {
                            t = try c.and_(p, t, try c.check(x, try c.member(p, s, ma[i]), binds));
                        }
                    } else {
                        const msg = try std.fmt.allocPrint(c.a, "{s}() accepts 0 positional sub-patterns ({d} given)", .{ cname, cl.args.len });
                        try binds.append(c.a, try c.mk(p, .raise_stmt, .{ .raise_stmt = .{ .value = try c.callName(p, "TypeError", &.{try c.str(p, msg)}) } }));
                    }
                }
                for (cl.kwargs) |k| t = try c.and_(p, t, try c.check(k.value, try c.member(p, s, k.name), binds));
                return t;
            },
            else => return c.fail(p, "unsupported pattern"),
        }
    }

    pub fn lower(c: *MatchCtx, st: *Node) !void {
        const m = st.data.match_stmt;
        const n = c.n;
        c.n += 1;
        const sv = try std.fmt.allocPrint(c.a, "{s}{d}", .{ @import("../static_none.zig").match_prefix, n });
        const done = try std.fmt.allocPrint(c.a, "__zy_mdone{d}", .{n});
        var has_guard = false;
        for (m.cases) |cs| if (cs.guard != null) {
            has_guard = true;
        };
        const subj = try c.id(st, sv);

        // De atrás adelante: cada caso lleva el resto en su `else`.
        var rest: []*Node = &.{};
        var ci = m.cases.len;
        while (ci > 0) {
            ci -= 1;
            const cs = m.cases[ci];
            const at = cs.pattern;
            var pre = Stmts.empty;
            var binds = Stmts.empty;
            var t: ?*Node = null;
            if (!cs.is_wildcard) {
                const alts = try c.alternatives(cs.pattern);
                if (alts.len == 1) {
                    t = try c.check(alts[0], subj, &binds);
                } else {
                    // `|` con capturas: cada alternativa ata sus nombres y
                    // marca que encajó; el cuerpo va una sola vez.
                    const hit = try std.fmt.allocPrint(c.a, "__zy_mhit{d}_{d}", .{ n, ci });
                    try pre.append(c.a, try c.assign(at, hit, try c.boolean(at, false)));
                    var chain: ?[]*Node = null;
                    var ai = alts.len;
                    while (ai > 0) {
                        ai -= 1;
                        var ab = Stmts.empty;
                        const at_ = try c.check(alts[ai], subj, &ab);
                        try ab.append(c.a, try c.assign(at, hit, try c.boolean(at, true)));
                        if (at_) |cond| {
                            const one = try c.a.dupe(*Node, &.{try c.ifStmt(at, cond, ab.items, chain)});
                            chain = one;
                        } else chain = ab.items;
                    }
                    try pre.appendSlice(c.a, chain.?);
                    t = try c.id(at, hit);
                }
            }
            var then = Stmts.empty;
            try then.appendSlice(c.a, binds.items);
            if (cs.guard) |g| {
                var gbody = Stmts.empty;
                try gbody.append(c.a, try c.assign(at, done, try c.boolean(at, true)));
                try gbody.appendSlice(c.a, cs.body);
                try then.append(c.a, try c.ifStmt(at, g, gbody.items, null));
            } else {
                if (has_guard) try then.append(c.a, try c.assign(at, done, try c.boolean(at, true)));
                try then.appendSlice(c.a, cs.body);
            }
            var out = Stmts.empty;
            try out.appendSlice(c.a, pre.items);
            if (cs.guard != null) {
                if (t) |cond| try out.append(c.a, try c.ifStmt(at, cond, then.items, null)) else try out.appendSlice(c.a, then.items);
                if (rest.len > 0) try out.append(c.a, try c.ifStmt(at, try c.not_(at, try c.id(at, done)), rest, null));
            } else if (t) |cond| {
                try out.append(c.a, try c.ifStmt(at, cond, then.items, if (rest.len > 0) rest else null));
            } else {
                // Encaja siempre: lo que sigue es inalcanzable.
                try out.appendSlice(c.a, then.items);
            }
            rest = out.items;
        }
        var body = Stmts.empty;
        try body.append(c.a, try c.assign(st, sv, m.subject));
        if (has_guard) try body.append(c.a, try c.assign(st, done, try c.boolean(st, false)));
        try body.appendSlice(c.a, rest);
        st.kind = .if_stmt;
        st.data = .{ .if_stmt = .{ .cond = try c.boolean(st, true), .then_body = body.items, .else_body = null } };
    }
};


/// `map(int, xs)`, `map(str, xs)`, `filter(None, xs)`, `filter(bool, xs)`:
/// una función integrada como valor no existe en el código generado, así que
/// se escriben como la comprensión equivalente:
///     map(B, xs)       ->  [B(v) for v in xs]
///     filter(None, xs) ->  [v for v in xs if v]
///     filter(B, xs)    ->  [v for v in xs if B(v)]
/// Lo que se pierde es la pereza del iterador, que no cambia ningún
/// resultado salvo con iteradores infinitos o con efectos intercalados.
pub const MapCtx = struct {
    a: std.mem.Allocator,
    defs: *std.StringHashMap(void),
    n: usize = 0,

    pub const builtins = [_][]const u8{ "int", "float", "str", "bool", "abs", "len", "repr", "ord", "chr", "round", "hex", "bin", "oct", "sorted", "list", "set", "tuple", "sum", "min", "max", "type" };

    pub fn isBuiltin(c: *MapCtx, e: *Node) bool {
        if (e.kind != .identifier) return false;
        const name = e.data.identifier.name;
        if (c.defs.contains(name)) return false;
        for (builtins) |b| if (std.mem.eql(u8, b, name)) return true;
        return false;
    }

    pub fn mk(c: *MapCtx, at: *Node, kind: ast.NodeKind, data: Node.Data) *Node {
        const x = c.a.create(Node) catch @panic("OOM");
        x.* = .{ .kind = kind, .line = at.line, .col = at.col, .file = at.file, .data = data };
        return x;
    }

    pub fn visit(c: *MapCtx, m: *Node) void {
        ast.forEachChild(m, c, visitChild);
        if (m.kind != .call or m.data.call.callee.kind != .identifier) return;
        const cl = m.data.call;
        // `dict(a=1, b=2)` -> `{"a": 1, "b": 2}`; `dict(x, a=1, **m)` ->
        // `{**dict(x), "a": 1, **m}`, built in the same order.
        if (std.mem.eql(u8, cl.callee.data.identifier.name, "dict") and !c.defs.contains("dict") and
            cl.args.len <= 1 and (cl.kwargs.len > 0 or cl.star_kwargs != null) and cl.star_args == null)
        {
            var entries = std.ArrayList(ast.DictEntry).empty;
            if (cl.args.len == 1) {
                const copy = c.mk(m, .call, .{ .call = .{ .callee = cl.callee, .args = cl.args } });
                const spread = c.mk(m, .star_expr, .{ .star_expr = .{ .value = copy, .double = true } });
                entries.append(c.a, .{ .key = spread, .value = spread }) catch @panic("OOM");
            }
            for (cl.kwargs) |k| entries.append(c.a, .{ .key = c.mk(m, .string_literal, .{ .string_literal = .{ .value = k.name } }), .value = k.value }) catch @panic("OOM");
            if (cl.star_kwargs) |sk| {
                const spread = c.mk(m, .star_expr, .{ .star_expr = .{ .value = sk, .double = true } });
                entries.append(c.a, .{ .key = spread, .value = spread }) catch @panic("OOM");
            }
            m.kind = .dict;
            m.data = .{ .dict = .{ .entries = entries.items } };
            return;
        }
        // `max(a, b, key=f)`: the items as one tuple, `max((a, b), key=f)`
        // (the first of the largest, as Python's).
        {
            const mn = cl.callee.data.identifier.name;
            if ((std.mem.eql(u8, mn, "min") or std.mem.eql(u8, mn, "max")) and !c.defs.contains(mn) and
                cl.args.len >= 2 and cl.star_args == null and cl.star_kwargs == null and cl.kwargs.len > 0)
            {
                const elems = c.a.dupe(*Node, cl.args) catch @panic("OOM");
                const args = c.a.alloc(*Node, 1) catch @panic("OOM");
                args[0] = c.mk(m, .tuple, .{ .tuple = .{ .elements = elems } });
                m.data.call.args = args;
                return;
            }
        }
        if (cl.args.len != 2 or cl.kwargs.len != 0 or cl.star_args != null) return;
        const fname = cl.callee.data.identifier.name;
        const is_map = std.mem.eql(u8, fname, "map");
        const is_filter = std.mem.eql(u8, fname, "filter");
        if (!(is_map or is_filter) or c.defs.contains(fname)) return;
        const f = cl.args[0];
        const none_pred = is_filter and f.kind == .none_literal;
        if (!none_pred and !c.isBuiltin(f)) return;
        const v = std.fmt.allocPrint(c.a, "__zy_mv{d}", .{c.n}) catch @panic("OOM");
        c.n += 1;
        const vref = c.mk(m, .identifier, .{ .identifier = .{ .name = v } });
        const applied = if (none_pred) vref else blk: {
            const args = c.a.alloc(*Node, 1) catch @panic("OOM");
            args[0] = vref;
            break :blk c.mk(m, .call, .{ .call = .{ .callee = f, .args = args } });
        };
        const clauses = c.a.alloc(ast.CompClause, 1) catch @panic("OOM");
        clauses[0] = .{ .var_name = v, .iter = cl.args[1], .cond = if (is_filter) applied else null };
        const elem = if (is_map) applied else c.mk(m, .identifier, .{ .identifier = .{ .name = v } });
        m.kind = .list_comp;
        m.data = .{ .list_comp = .{ .element = elem, .clauses = clauses } };
    }

    pub fn visitChild(c: *MapCtx, x: *Node) void {
        c.visit(x);
    }
};
