//! `collections` (deque, Counter, defaultdict, OrderedDict) en el
//! monomorfizador.
//!
//! No son clases aparte: son la lista y el dict del runtime con un modo (el
//! `deque` una lista marcada, los demás un dict que sabe qué hacer con una
//! clave que falta). Aquí se tipa la llamada que los crea: su tipo es el de
//! la lista o el dict, y el resto del compilador los trata como tales.
const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const mono = @import("mod.zig");
const tr = @import("types_resolve.zig");
const instances = @import("instances.zig");

const Node = ast.Node;
const Type = types.Type;
const Monomorphizer = mono.Monomorphizer;
const MonoError = mono.MonoError;
const Scope = mono.Scope;

pub const prefix = "__zy_collections_";

/// The constructor of one of these types held as a value (`factory =
/// defaultdict`, a class object when it runs: `__zy_class_call`), as a
/// function of a positional tuple and a keyword dict (the shape of desugar
/// `classFactory`): the call written in the program, so it builds by the
/// same lowering. `sym`: the type's symbol (`__zy_collections_defaultdict`).
pub fn factoryDefs(a: std.mem.Allocator, sym: []const u8, line: usize) ![]*Node {
    const w = which(sym) orelse return &.{};
    const body: []const u8 = if (std.mem.eql(u8, w, "defaultdict"))
        \\    __zy_d = SYM(__zy_a[0] if len(__zy_a) > 0 else None)
        \\    if len(__zy_a) > 1:
        \\        __zy_d.update(__zy_a[1])
        \\    __zy_d.update(__zy_kw)
        \\    return __zy_d
    else if (std.mem.eql(u8, w, "deque"))
        \\    __zy_it = __zy_a[0] if len(__zy_a) > 0 else __zy_kw.get("iterable", ())
        \\    __zy_m = __zy_a[1] if len(__zy_a) > 1 else __zy_kw.get("maxlen")
        \\    return SYM(__zy_it, __zy_m)
    else if (std.mem.eql(u8, w, "Counter"))
        \\    __zy_c = SYM(__zy_a[0]) if len(__zy_a) > 0 else SYM()
        \\    __zy_c.update(__zy_kw)
        \\    return __zy_c
    else
        \\    __zy_d = SYM(__zy_a[0]) if len(__zy_a) > 0 else SYM()
        \\    __zy_d.update(__zy_kw)
        \\    return __zy_d
    ;
    var src = std.ArrayList(u8).empty;
    try src.print(a, "def __zy_ctor_{s}(__zy_a, __zy_kw):\n", .{sym});
    try src.appendSlice(a, try std.mem.replaceOwned(u8, a, body, "SYM", sym));
    try src.append(a, '\n');
    var lex = @import("../lexer.zig").Lexer.init(a, src.items);
    const toks = try lex.tokenize();
    var p = @import("../parser.zig").Parser.init(a, toks);
    const prog = try p.parseProgram();
    for (prog.data.program.body) |d| d.line = line;
    return prog.data.program.body;
}

pub fn which(name: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, name, prefix)) return null;
    const w = name[prefix.len..];
    const known = [_][]const u8{ "deque", "Counter", "defaultdict", "OrderedDict" };
    for (known) |k| if (std.mem.eql(u8, w, k)) return w;
    return null;
}

fn kwarg(c: ast.Call, name: []const u8) ?*Node {
    for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, name)) return kw.value;
    return null;
}

/// El valor que da la fábrica de un `defaultdict` (`list`, `int`, una lambda).
pub fn factoryType(self: *Monomorphizer, f: *Node, scope: *Scope) MonoError!*Type {
    const s = self.store;
    if (f.kind == .identifier) {
        const n = f.data.identifier.name;
        if (std.mem.eql(u8, n, "int")) return s.mkInt(64, true);
        if (std.mem.eql(u8, n, "float")) return s.mkFloat(64);
        if (std.mem.eql(u8, n, "str")) return s.mkString();
        if (std.mem.eql(u8, n, "bool")) return s.mkBool();
        if (std.mem.eql(u8, n, "list")) return s.mkList(try s.mkUnknown());
        if (std.mem.eql(u8, n, "set")) return s.mkSet(try s.mkUnknown());
        if (std.mem.eql(u8, n, "dict")) return s.mkDict(try s.mkUnknown(), try s.mkUnknown());
        if (std.mem.eql(u8, n, "bytes")) return s.mkBytes();
        if (std.mem.eql(u8, n, "__zy_collections_Counter")) return s.mkDict(try s.mkUnknown(), try s.mkInt(64, true));
        // Una función del programa sin argumentos.
        if (self.funcs.contains(n)) {
            const ret = try instances.specialize(self, n, &.{}, f.line, f.col);
            const mangled = try instances.mangle(self, n, &.{});
            try self.setIdent(f, mangled);
            try self.dd_factory_fns.put(self.arena, mangled, {});
            return ret;
        }
    }
    if (f.kind == .lambda_expr and f.data.lambda_expr.params.len == 0) {
        try self.dd_factory_lambdas.append(self.arena, f);
        return tr.walkExpr(self, f.data.lambda_expr.body, scope);
    }
    self.dd_factory_value = true;
    // Any other value (a class, a `partial`, a parameter): typed where it
    // is written; what calling it gives, of any type (codegen
    // `__zy_dict_with_value_factory` calls it for a missing key).
    _ = try tr.walkExpr(self, f, scope);
    try @import("types_resolve/expr_calls.zig").dynDunder(self, "__call__", 0, f.line, f.col);
    return s.mkDynamic();
}

/// El tipo de `deque(...)`, `Counter(...)`, `defaultdict(...)` u
/// `OrderedDict(...)`, o null si la llamada no es de estas.
pub fn callType(self: *Monomorphizer, node: *Node, scope: *Scope) MonoError!?*Type {
    const c = node.data.call;
    if (c.callee.kind != .identifier) return null;
    const w = which(c.callee.data.identifier.name) orelse return null;
    const s = self.store;
    if (std.mem.eql(u8, w, "deque")) {
        self.uses_deque = true;
        if (kwarg(c, "maxlen")) |m| _ = try tr.walkExpr(self, m, scope);
        if (c.args.len >= 2) _ = try tr.walkExpr(self, c.args[1], scope);
        const src = if (c.args.len >= 1) c.args[0] else kwarg(c, "iterable");
        if (src) |x| {
            const t = try tr.walkExpr(self, x, scope);
            if (t.kind == .none) return try s.mkList(try s.mkUnknown());
            return try s.mkList(tr.iterElemMono(self, t));
        }
        return try s.mkList(try s.mkUnknown());
    }
    if (std.mem.eql(u8, w, "Counter")) {
        const int_t = try s.mkInt(64, true);
        for (c.kwargs) |kw| _ = try tr.walkExpr(self, kw.value, scope);
        if (c.args.len >= 1) {
            const t = try tr.walkExpr(self, c.args[0], scope);
            if (t.kind == .dict) return try s.mkDict(t.key orelse try s.mkUnknown(), t.elem orelse int_t);
            return try s.mkDict(tr.iterElemMono(self, t), int_t);
        }
        if (c.kwargs.len > 0) return try s.mkDict(try s.mkString(), int_t);
        return try s.mkDict(try s.mkUnknown(), int_t);
    }
    if (std.mem.eql(u8, w, "defaultdict")) {
        var vt: *Type = try s.mkUnknown();
        var kt: *Type = try s.mkUnknown();
        if (c.args.len >= 1 and c.args[0].kind != .none_literal) vt = try factoryType(self, c.args[0], scope);
        if (c.args.len >= 2) {
            const m = try tr.walkExpr(self, c.args[1], scope);
            if (m.kind == .dict) {
                if (m.key) |k| kt = k;
                if (vt.kind == .unknown or vt.kind == .dynamic) if (m.elem) |e| {
                    vt = e;
                };
            }
        }
        return try s.mkDict(kt, vt);
    }
    // OrderedDict(...): como dict(...).
    var ats = try self.arena.alloc(*Type, c.args.len);
    for (c.args, 0..) |a, i| ats[i] = try tr.walkExpr(self, a, scope);
    for (c.kwargs) |kw| _ = try tr.walkExpr(self, kw.value, scope);
    if (ats.len >= 1 and ats[0].kind == .dict) return ats[0];
    if (try instances.builtinReturnType(self, "dict", ats)) |t| {
        if (c.kwargs.len > 0 and t.kind == .dict and (t.key == null or t.key.?.kind == .unknown)) {
            return try s.mkDict(try s.mkString(), try tr.walkExpr(self, c.kwargs[0].value, scope));
        }
        return t;
    }
    return try s.mkDict(try s.mkUnknown(), try s.mkUnknown());
}
