//! Named tuples (`namedtuple(...)`, `class P(NamedTuple)`) and `bare.layout`
//! classes (`@packed`, `@c_layout`): the methods their fields give, written
//! as AST (`__init__`, `__repr__`, `__eq__`, the ordering ones, `__hash__`).
//! A `ClassVar[...]` annotation is no field. (`@dataclass` is CPython's
//! own module, lowered by desugar/dataclasses.zig.)
const std = @import("std");
const ast = @import("../ast.zig");
const lexer = @import("../lexer.zig");
const Parser = @import("mod.zig").Parser;
const Node = ast.Node;
const ParseError = @import("mod.zig").ParseError;

pub const Options = struct {
    init: bool = true,
    repr: bool = true,
    eq: bool = true,
    order: bool = false,
    frozen: bool = false,
    unsafe_hash: bool = false,
    kw_only: bool = false,
    /// El nombre del `repr` si no es el de la clase (`P = namedtuple("Punto", ...)`).
    repr_name: ?[]const u8 = null,
    /// A named tuple: the tuple of its fields (`for v in p`, `len(p)`,
    /// `p[i]`, `v in p`).
    tuple: bool = false,
};

pub const Field = struct {
    name: []const u8,
    annot: ?[]const u8,
    default: ?*Node = null,
    factory: ?*Node = null,
    init: bool = true,
    repr: bool = true,
    compare: bool = true,
    kw_only: bool = false,
};

fn boolOf(n: *Node) ?bool {
    if (n.kind == .bool_literal) return n.data.bool_literal.value;
    return null;
}

/// Los campos: los atributos de clase con anotación (menos `ClassVar`).
pub fn fields(p: *Parser, attrs: []*Node, o: Options) ParseError![]Field {
    var out = std.ArrayList(Field).empty;
    for (attrs) |a| {
        if (a.kind != .assign) continue;
        const ad = a.data.assign;
        const an = ad.type_annot orelse continue;
        if (std.mem.startsWith(u8, an, "ClassVar") or std.mem.indexOf(u8, an, ".ClassVar") != null) continue;
        var f = Field{ .name = ad.target, .annot = an, .kw_only = o.kw_only };
        if (!ad.bare_annot) {
            const v = ad.value;
            const is_field = v.kind == .call and blk: {
                const c = v.data.call.callee;
                if (c.kind == .identifier) break :blk std.mem.eql(u8, c.data.identifier.name, "field") or std.mem.endsWith(u8, c.data.identifier.name, "__field");
                if (c.kind == .member) break :blk std.mem.eql(u8, c.data.member.name, "field");
                break :blk false;
            };
            if (is_field) {
                for (v.data.call.kwargs) |kw| {
                    if (std.mem.eql(u8, kw.name, "default")) f.default = kw.value;
                    if (std.mem.eql(u8, kw.name, "default_factory")) f.factory = kw.value;
                    if (std.mem.eql(u8, kw.name, "init")) f.init = boolOf(kw.value) orelse true;
                    if (std.mem.eql(u8, kw.name, "repr")) f.repr = boolOf(kw.value) orelse true;
                    if (std.mem.eql(u8, kw.name, "compare")) f.compare = boolOf(kw.value) orelse true;
                    if (std.mem.eql(u8, kw.name, "kw_only")) f.kw_only = boolOf(kw.value) orelse f.kw_only;
                }
            } else f.default = v;
        }
        try out.append(p.allocator, f);
    }
    return out.toOwnedSlice(p.allocator);
}

// ── Pequeños constructores de AST ──

pub const B = struct {
    p: *Parser,
    line: usize,
    col: usize,

    fn node(b: B, kind: ast.NodeKind, data: Node.Data) ParseError!*Node {
        return b.p.newNode(kind, data, b.line, b.col);
    }
    fn ident(b: B, name: []const u8) ParseError!*Node {
        return b.node(.identifier, .{ .identifier = .{ .name = name } });
    }
    fn str(b: B, s: []const u8) ParseError!*Node {
        return b.node(.string_literal, .{ .string_literal = .{ .value = s } });
    }
    fn member(b: B, target: []const u8, name: []const u8) ParseError!*Node {
        return b.node(.member, .{ .member = .{ .target = try b.ident(target), .name = name } });
    }
    fn call(b: B, callee: *Node, args: []const *Node) ParseError!*Node {
        return b.node(.call, .{ .call = .{ .callee = callee, .args = try b.p.allocator.dupe(*Node, args) } });
    }
    fn bin(b: B, op: ast.BinOp, l: *Node, r: *Node) ParseError!*Node {
        return b.node(.binary_op, .{ .binary_op = .{ .op = op, .left = l, .right = r } });
    }
    fn ret(b: B, v: *Node) ParseError!*Node {
        return b.node(.return_stmt, .{ .return_stmt = .{ .value = v } });
    }
    fn setSelf(b: B, name: []const u8, v: *Node) ParseError!*Node {
        return b.node(.assign, .{ .assign = .{ .target = name, .value = v, .target_node = try b.member("self", name), .init_field = true } });
    }
    /// `(self.a, self.b)` (o `other.`) de los campos que comparan.
    fn tupleOf(b: B, who: []const u8, fs: []const Field) ParseError!*Node {
        var els = std.ArrayList(*Node).empty;
        for (fs) |f| if (f.compare) try els.append(b.p.allocator, try b.member(who, f.name));
        return b.node(.tuple, .{ .tuple = .{ .elements = try els.toOwnedSlice(b.p.allocator) } });
    }
    fn method(b: B, class_name: []const u8, name: []const u8, params: []const []const u8, body: []const *Node) ParseError!*Node {
        const ps = try b.p.allocator.alloc(ast.Param, params.len);
        for (params, 0..) |pn, i| ps[i] = .{ .name = pn };
        return b.node(.function_def, .{ .function_def = .{
            .name = name,
            .params = ps,
            .body = try b.p.allocator.dupe(*Node, body),
            .class_name = class_name,
        } });
    }
};

fn hasMethod(methods: []*Node, name: []const u8) bool {
    for (methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, name)) return true;
    return false;
}

/// Añade a `methods` lo que la dataclass genera y la clase no define.
pub fn synthesize(p: *Parser, class_name: []const u8, fs: []const Field, o: Options, methods: *std.ArrayList(*Node), tok: lexer.Token) ParseError!void {
    const b = B{ .p = p, .line = tok.line, .col = tok.col };
    const A = p.allocator;
    // __init__
    if (o.init and !hasMethod(methods.items, "__init__")) {
        var params = std.ArrayList(ast.Param).empty;
        try params.append(A, .{ .name = "self" });
        var body = std.ArrayList(*Node).empty;
        // Los solo-por-nombre van al final, como en CPython.
        for ([_]bool{ false, true }) |kwpass| {
            for (fs) |f| {
                if (!f.init or f.kw_only != kwpass) continue;
                var prm = ast.Param{ .name = f.name, .type_annot = f.annot, .kw_only = f.kw_only };
                if (f.factory) |fac| {
                    // Con `default_factory`: la fábrica, llamada en cada
                    // construcción.
                    prm.default = try b.call(fac, &.{});
                    prm.fresh_default = true;
                    // Sin anotación: el tipo sale de la fábrica y del uso
                    // (`list` a secas no dice de qué es la lista).
                    prm.type_annot = null;
                } else prm.default = f.default;
                try params.append(A, prm);
            }
        }
        for (fs) |f| {
            var val: *Node = undefined;
            if (!f.init) {
                val = if (f.factory) |fac| try b.call(fac, &.{}) else (f.default orelse continue);
            } else val = try b.ident(f.name);
            try body.append(A, try b.setSelf(f.name, val));
        }
        if (hasMethod(methods.items, "__post_init__")) {
            const pc = try b.call(try b.member("self", "__post_init__"), &.{});
            try body.append(A, try b.node(.expr_stmt, .{ .expr_stmt = .{ .expr = pc } }));
        }
        if (body.items.len == 0) try body.append(A, try b.node(.pass_stmt, .{ .pass_stmt = {} }));
        const init = try b.node(.function_def, .{ .function_def = .{
            .name = "__init__",
            .params = try params.toOwnedSlice(A),
            .body = try body.toOwnedSlice(A),
            .class_name = class_name,
        } });
        try methods.insert(A, 0, init);
    }
    // __repr__: `C(a=1, b='x')` con los campos de `repr=True`.
    if (o.repr and !hasMethod(methods.items, "__repr__")) {
        // (A named tuple: `self.__class__.__name__`, so a subclass shows its
        // own name, as CPython's.)
        const dyn_name = o.tuple and (o.repr_name == null or std.mem.eql(u8, o.repr_name.?, class_name));
        var acc: *Node = if (dyn_name) try b.bin(.add, try b.node(.member, .{ .member = .{ .target = try b.member("self", "__class__"), .name = "__name__" } }), try b.str("(")) else try b.str(try std.fmt.allocPrint(A, "{s}(", .{o.repr_name orelse class_name}));
        var first = true;
        for (fs) |f| {
            if (!f.repr) continue;
            const label = try std.fmt.allocPrint(A, "{s}{s}=", .{ if (first) "" else ", ", f.name });
            first = false;
            acc = try b.bin(.add, acc, try b.str(label));
            acc = try b.bin(.add, acc, try b.call(try b.ident("repr"), &.{try b.member("self", f.name)}));
        }
        acc = try b.bin(.add, acc, try b.str(")"));
        try methods.append(A, try b.method(class_name, "__repr__", &.{"self"}, &.{try b.ret(acc)}));
    }
    // A named tuple compares as a tuple, with any tuple (`tuple.__eq__`):
    // `if isinstance(other, tuple): return tuple(self) OP tuple(other)`,
    // else NotImplemented.
    const tupleCmp = struct {
        fn f(bb: B, op: ast.BinOp, all: []const Field) ParseError![]const *Node {
            _ = all;
            const al = bb.p.allocator;
            const cond = try bb.call(try bb.ident("isinstance"), &.{ try bb.ident("other"), try bb.ident("tuple") });
            const cmp = try bb.bin(op, try bb.call(try bb.ident("tuple"), &.{try bb.ident("self")}), try bb.call(try bb.ident("tuple"), &.{try bb.ident("other")}));
            const then = try al.alloc(*Node, 1);
            then[0] = try bb.ret(cmp);
            const out = try al.alloc(*Node, 2);
            out[0] = try bb.node(.if_stmt, .{ .if_stmt = .{ .cond = cond, .then_body = then, .else_body = null } });
            out[1] = try bb.ret(try bb.ident("NotImplemented"));
            return out;
        }
    }.f;
    // __eq__: las tuplas de los campos que comparan.
    if (o.eq and !hasMethod(methods.items, "__eq__")) {
        if (o.tuple) {
            try methods.append(A, try b.method(class_name, "__eq__", &.{ "self", "other" }, try tupleCmp(b, .eq, fs)));
        } else {
            const cmp = try b.bin(.eq, try b.tupleOf("self", fs), try b.tupleOf("other", fs));
            try methods.append(A, try b.method(class_name, "__eq__", &.{ "self", "other" }, &.{try b.ret(cmp)}));
        }
    }
    // order=True: <, <=, >, >= sobre las mismas tuplas.
    if (o.order) {
        const ops = [_]struct { name: []const u8, op: ast.BinOp }{
            .{ .name = "__lt__", .op = .lt }, .{ .name = "__le__", .op = .le },
            .{ .name = "__gt__", .op = .gt }, .{ .name = "__ge__", .op = .ge },
        };
        for (ops) |oo| {
            if (hasMethod(methods.items, oo.name)) continue;
            if (o.tuple) {
                try methods.append(A, try b.method(class_name, oo.name, &.{ "self", "other" }, try tupleCmp(b, oo.op, fs)));
                continue;
            }
            const cmp = try b.bin(oo.op, try b.tupleOf("self", fs), try b.tupleOf("other", fs));
            try methods.append(A, try b.method(class_name, oo.name, &.{ "self", "other" }, &.{try b.ret(cmp)}));
        }
    }
    // __hash__: con frozen=True (y eq), o unsafe_hash=True.
    if (((o.frozen and o.eq) or o.unsafe_hash) and !hasMethod(methods.items, "__hash__")) {
        const h = try b.call(try b.ident("hash"), &.{try b.tupleOf("self", fs)});
        try methods.append(A, try b.method(class_name, "__hash__", &.{"self"}, &.{try b.ret(h)}));
    }
    // A named tuple is a tuple: what `tuple` does, on `(self.a, self.b, ...)`.
    if (o.tuple) {
        const allOf = struct {
            fn f(bb: B, all: []const Field) ParseError!*Node {
                var els = std.ArrayList(*Node).empty;
                for (all) |f0| try els.append(bb.p.allocator, try bb.member("self", f0.name));
                return bb.node(.tuple, .{ .tuple = .{ .elements = try els.toOwnedSlice(bb.p.allocator) } });
            }
        }.f;
        if (!hasMethod(methods.items, "__iter__"))
            try methods.append(A, try b.method(class_name, "__iter__", &.{"self"}, &.{try b.ret(try b.call(try b.ident("iter"), &.{try allOf(b, fs)}))}));
        if (!hasMethod(methods.items, "__len__"))
            try methods.append(A, try b.method(class_name, "__len__", &.{"self"}, &.{try b.ret(try b.call(try b.ident("len"), &.{try allOf(b, fs)}))}));
        if (!hasMethod(methods.items, "__getitem__")) {
            const ix = try b.node(.index, .{ .index = .{ .target = try allOf(b, fs), .index = try b.ident("i") } });
            try methods.append(A, try b.method(class_name, "__getitem__", &.{ "self", "i" }, &.{try b.ret(ix)}));
        }
        if (!hasMethod(methods.items, "__contains__")) {
            const in = try b.node(.binary_op, .{ .binary_op = .{ .op = .in, .left = try b.ident("v"), .right = try allOf(b, fs) } });
            try methods.append(A, try b.method(class_name, "__contains__", &.{ "self", "v" }, &.{try b.ret(in)}));
        }
        // `_replace(**kwds)` and `_asdict()`, as collections.namedtuple's:
        // methods of the class, called by name on a value of no fixed type
        // too (mono `rewriteNtCall` writes them out where the class is
        // known).
        {
            var src = std.ArrayList(u8).empty;
            if (!hasMethod(methods.items, "_replace")) {
                // (`type(self)`: a subclass's `_replace` makes one of it, as
                // CPython's `self._make(...)` does.)
                try src.appendSlice(A, "def _replace(self, /, **kwds):\n    result = type(self)(");
                for (fs, 0..) |f, i| try src.print(A, "{s}kwds.pop('{s}', self.{s})", .{ if (i > 0) ", " else "", f.name, f.name });
                try src.appendSlice(A, ")\n    if kwds:\n        raise TypeError('Got unexpected field names: %r' % (list(kwds),))\n    return result\n");
            }
            if (!hasMethod(methods.items, "_asdict")) {
                try src.appendSlice(A, "def _asdict(self):\n    return {");
                for (fs, 0..) |f, i| try src.print(A, "{s}'{s}': self.{s}", .{ if (i > 0) ", " else "", f.name, f.name });
                try src.appendSlice(A, "}\n");
            }
            // `p + q`, `p + (1,)`, `(1,) + p`, `p * 2`: tuple's, giving a
            // tuple.
            var own = std.ArrayList(u8).empty;
            try own.append(A, '(');
            for (fs) |f| try own.print(A, "self.{s}, ", .{f.name});
            try own.append(A, ')');
            if (!hasMethod(methods.items, "__add__"))
                try src.print(A, "def __add__(self, other):\n    if not isinstance(other, tuple):\n        return NotImplemented\n    return {s} + tuple(other)\n", .{own.items});
            if (!hasMethod(methods.items, "__radd__"))
                try src.print(A, "def __radd__(self, other):\n    if not isinstance(other, tuple):\n        return NotImplemented\n    return tuple(other) + {s}\n", .{own.items});
            if (!hasMethod(methods.items, "__mul__"))
                try src.print(A, "def __mul__(self, n):\n    return {s} * n\n", .{own.items});
            if (!hasMethod(methods.items, "__rmul__"))
                try src.print(A, "def __rmul__(self, n):\n    return {s} * n\n", .{own.items});
            if (src.items.len > 0) {
                var lex = lexer.Lexer.init(A, src.items);
                const toks = lex.tokenize() catch return ParseError.UnexpectedToken;
                var sub = Parser.init(A, toks);
                const prog = sub.parseProgram() catch return ParseError.UnexpectedToken;
                const at = try b.ident("_");
                const P = struct {
                    at: *Node,
                    fn visit(pp: *@This(), n: *Node) void {
                        n.line = pp.at.line;
                        n.col = pp.at.col;
                        n.file = pp.at.file;
                        ast.forEachChild(n, pp, visit);
                    }
                };
                var pp = P{ .at = at };
                for (prog.data.program.body) |f| {
                    pp.visit(f);
                    f.data.function_def.class_name = class_name;
                    try methods.append(A, f);
                }
            }
        }
    }
}

// ── namedtuple ──

fn strOf(n: *Node) ?[]const u8 {
    if (n.kind == .string_literal) return n.data.string_literal.value;
    return null;
}

/// `P = namedtuple("P", ["x", "y"])` (o `"x y"`, `"x, y"`, `defaults=[...]`):
/// la clase que Python crea, como un nodo `class_def`. null si la sentencia no
/// es eso.
pub fn namedTupleFromAssign(p: *Parser, st: *Node) ParseError!?*Node {
    if (st.kind != .assign or st.data.assign.target_node != null) return null;
    const v = st.data.assign.value;
    if (v.kind != .call) return null;
    const typename = if (v.data.call.args.len >= 1) (strOf(v.data.call.args[0]) orelse return null) else return null;
    const fs = (try namedTupleFields(p, v)) orelse return null;
    const tok = lexer.Token{ .kind = .identifier, .lexeme = st.data.assign.target, .line = st.line, .col = st.col };
    return try namedTupleClass(p, st.data.assign.target, typename, fs, tok);
}

/// The fields of a `namedtuple("P", "x y", defaults=[...])` call, or null
/// if it is not one.
pub fn namedTupleFields(p: *Parser, v: *Node) ParseError!?[]Field {
    if (v.kind != .call) return null;
    const c = v.data.call;
    const is_nt = (c.callee.kind == .identifier and (std.mem.eql(u8, c.callee.data.identifier.name, "namedtuple") or
        (if (p.nt_alias) |al| std.mem.eql(u8, c.callee.data.identifier.name, al) else false))) or
        (c.callee.kind == .member and std.mem.eql(u8, c.callee.data.member.name, "namedtuple"));
    if (!is_nt or c.args.len < 2) return null;
    _ = strOf(c.args[0]) orelse return null;
    const A = p.allocator;
    var names = std.ArrayList([]const u8).empty;
    switch (c.args[1].kind) {
        .string_literal => {
            var it = std.mem.tokenizeAny(u8, c.args[1].data.string_literal.value, " ,");
            while (it.next()) |w| try names.append(A, w);
        },
        .list, .tuple => {
            const els = if (c.args[1].kind == .list) c.args[1].data.list.elements else c.args[1].data.tuple.elements;
            for (els) |e| try names.append(A, strOf(e) orelse return null);
        },
        else => return null,
    }
    var defaults: []*Node = &.{};
    for (c.kwargs) |kw| if (std.mem.eql(u8, kw.name, "defaults")) {
        defaults = switch (kw.value.kind) {
            .list => kw.value.data.list.elements,
            .tuple => kw.value.data.tuple.elements,
            else => &.{},
        };
    };
    const fs = try A.alloc(Field, names.items.len);
    for (names.items, 0..) |n, i| {
        fs[i] = .{ .name = n, .annot = null };
        const from_end = names.items.len - i;
        if (from_end <= defaults.len) fs[i].default = defaults[defaults.len - from_end];
    }
    return fs;
}

/// `P._field_defaults`: the fields that have a default, with it.
pub fn fieldDefaults(b: B, fs: []const Field) ParseError!*Node {
    var ents = std.ArrayList(ast.DictEntry).empty;
    for (fs) |f| if (f.default) |d| try ents.append(b.p.allocator, .{ .key = try b.str(f.name), .value = d });
    const dict = try b.node(.dict, .{ .dict = .{ .entries = try ents.toOwnedSlice(b.p.allocator) } });
    return b.node(.assign, .{ .assign = .{ .target = "_field_defaults", .value = dict } });
}

/// La clase de un namedtuple con sus campos.
pub fn namedTupleClass(p: *Parser, name: []const u8, typename: []const u8, fs: []Field, tok: lexer.Token) ParseError!*Node {
    const A = p.allocator;
    const b = B{ .p = p, .line = tok.line, .col = tok.col };
    var methods = std.ArrayList(*Node).empty;
    const o = Options{ .frozen = true, .order = true, .eq = true, .repr_name = typename, .tuple = true };
    try synthesize(p, name, fs, o, &methods, tok);
    // `p._asdict()`: a real method, so it also answers on a value known only
    // at run time (`max(pts, key=...)._asdict()`).
    {
        var ents = try A.alloc(ast.DictEntry, fs.len);
        for (fs, 0..) |f, i| ents[i] = .{ .key = try b.str(f.name), .value = try b.member("self", f.name) };
        const d = try b.node(.dict, .{ .dict = .{ .entries = ents } });
        const body = try A.alloc(*Node, 1);
        body[0] = try b.ret(d);
        try methods.append(A, try b.method(name, "_asdict", &.{"self"}, body));
    }
    var dcs = try A.alloc(ast.DcField, fs.len);
    var field_names = try A.alloc([]const u8, fs.len);
    var name_nodes = try A.alloc(*Node, fs.len);
    for (fs, 0..) |f, i| {
        dcs[i] = .{ .name = f.name, .annot = f.annot };
        field_names[i] = f.name;
        name_nodes[i] = try b.str(f.name);
    }
    // `P._fields`: los nombres, una tupla de textos.
    const fields_tuple = try b.node(.tuple, .{ .tuple = .{ .elements = name_nodes } });
    const attrs = try A.alloc(*Node, 2);
    attrs[0] = try b.node(.assign, .{ .assign = .{ .target = "_fields", .value = fields_tuple } });
    attrs[1] = try fieldDefaults(b, fs);
    return b.node(.class_def, .{ .class_def = .{
        .name = name,
        .methods = try methods.toOwnedSlice(A),
        .fields = field_names,
        .class_attrs = attrs,
        .is_dataclass = true,
        .dc_fields = dcs,
        .is_namedtuple = true,
    } });
}
