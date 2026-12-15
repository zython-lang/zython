//! `@dataclass` of CPython's own `dataclasses.py` (stdlib/cpython/), run
//! when the program compiles.
//!
//! The decorator (`dataclass()` → `_process_class`) changes the class when
//! the program runs: it reads the class's annotations, makes a `Field` for
//! each, and adds the methods it writes as text and runs with `exec`
//! (`_FuncBuilder`). Zython makes its classes when it compiles, so this pass
//! does that work here and leaves the class as the decorator leaves it:
//!
//!   - in the class body, `__dataclass_params__` (a `_DataclassParams`),
//!     `__dataclass_fields__` (a `Field` object for each field, made by the
//!     module's own `field()`; the inherited ones are the bases' objects),
//!     `__match_args__`, `__hash__ = None` when the decorator sets it and
//!     `__replace__`; the class attribute of a field is its default, or
//!     there is none (`field(default_factory=...)`), as `_process_class`
//!     leaves it;
//!   - the methods `_FuncBuilder` would write, from the same text
//!     (`__init__`, `__repr__` under `reprlib.recursive_repr`, `__eq__`, the
//!     ordering ones, `__setattr__`/`__delattr__` of a frozen class,
//!     `__hash__`), parsed as Zython parses any code;
//!   - after the class statement, where the decorator runs, each own
//!     `Field` gets what `_get_field` sets (`name`, `type`, `_field_type`,
//!     `kw_only`), and what the decorator raises (a field without a default
//!     after one with it, `order` without `eq`...) is raised there, the
//!     same exception with the same message.
//!
//! Everything else is the module's own code when the program runs:
//! `fields`, `asdict`, `astuple`, `replace`, `is_dataclass`, `Field`,
//! `FrozenInstanceError`... A `dataclass(...)` whose options are not
//! written as `True`/`False` cannot be run here: a compile error says so.
const std = @import("std");
const ast = @import("../ast.zig");
const lexer = @import("../lexer.zig");
const parser = @import("../parser.zig");
const clone = @import("../ast/clone.zig");
const Node = ast.Node;
const __vars_desugar = @import("../desugar.zig");

/// The names the linker gives the module's own (`zy_dataclasses__field`).
const M = "zy_dataclasses__";

const Kind = enum { field, classvar, initvar };

/// What `_process_class` knows of a field (its `Field`).
const FieldInfo = struct {
    name: []const u8,
    kind: Kind,
    has_default: bool,
    has_factory: bool,
    /// The factory as an expression to call (`list`, `Point`, a lambda):
    /// the same object each time; else null (it is read from the `Field`).
    factory: ?*Node = null,
    init: bool = true,
    repr: bool = true,
    compare: bool = true,
    /// `field(hash=...)`: null is `None`.
    hash: ?bool = null,
    kw_only: bool = false,
    /// The class whose `__dataclass_fields__` holds its `Field`, and whose
    /// attribute is its default.
    owner: []const u8,
    /// Its annotation's text.
    annot: []const u8 = "",
};

const Params = struct {
    init: bool = true,
    repr: bool = true,
    eq: bool = true,
    order: bool = false,
    unsafe_hash: bool = false,
    frozen: bool = false,
    match_args: bool = true,
    kw_only: bool = false,
    slots: bool = false,
    weakref_slot: bool = false,
};

const Info = struct { fields: []FieldInfo, params: Params };

const Failed = error{InvalidDataclass} || std.mem.Allocator.Error;

const Pass = struct {
    a: std.mem.Allocator,
    /// The dataclasses made so far, by class name.
    done: std.StringHashMap(Info),
    /// Every class of the program, by name (bases, `__post_init__`).
    classes: std.StringHashMap(*Node),

    fn fail(p: *Pass, at: *const Node, msg: []const u8) Failed {
        _ = p;
        __vars_desugar.diag = .{ .msg = msg, .line = at.line, .col = at.col, .file = at.file };
        return error.InvalidDataclass;
    }

    fn mk(p: *Pass, at: *const Node, kind: ast.NodeKind, data: Node.Data) !*Node {
        const n = try p.a.create(Node);
        n.* = .{ .kind = kind, .line = at.line, .col = at.col, .file = at.file, .data = data };
        return n;
    }

    fn ident(p: *Pass, at: *const Node, name: []const u8) !*Node {
        return p.mk(at, .identifier, .{ .identifier = .{ .name = name } });
    }

    /// Statements written as Python text (the names as the linker left
    /// them), parsed as any code is, placed at `at`.
    fn stmts(p: *Pass, at: *const Node, src: []const u8) ![]*Node {
        var lx = lexer.Lexer.init(p.a, src);
        const toks = try lx.tokenize();
        var pr = parser.Parser.init(p.a, toks);
        const prog = try pr.parseProgram();
        const out = prog.data.program.body;
        for (out) |st| place(st, at);
        return out;
    }

    fn expr(p: *Pass, at: *const Node, src: []const u8) !*Node {
        const text = try std.fmt.allocPrint(p.a, "__zy_e = {s}\n", .{src});
        return (try p.stmts(at, text))[0].data.assign.value;
    }

    /// Every bound `__post_init__`: the class's or a base's.
    fn hasMethod(p: *Pass, cls: []const u8, name: []const u8, depth: usize) bool {
        if (depth > 32) return false;
        const cn = p.classes.get(cls) orelse return false;
        for (cn.data.class_def.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, name)) return true;
        for (cn.data.class_def.bases) |b| if (p.hasMethod(b, name, depth + 1)) return true;
        return false;
    }

    /// A body: each class under `@dataclass` made one, with what the
    /// decorator does after it.
    fn body(p: *Pass, list: *[]*Node) !void {
        var out = std.ArrayList(*Node).empty;
        var changed = false;
        for (list.*) |st| {
            try out.append(p.a, st);
            switch (st.kind) {
                .class_def => if (try p.class(st)) |after| {
                    try out.appendSlice(p.a, after);
                    changed = true;
                },
                .function_def => try p.body(&st.data.function_def.body),
                .if_stmt => {
                    try p.body(&st.data.if_stmt.then_body);
                    if (st.data.if_stmt.else_body) |*eb| try p.body(eb);
                },
                .for_stmt => try p.body(&st.data.for_stmt.body),
                .while_stmt => try p.body(&st.data.while_stmt.body),
                .with_stmt => try p.body(&st.data.with_stmt.body),
                .try_stmt => {
                    try p.body(&st.data.try_stmt.body);
                    for (st.data.try_stmt.handlers) |*h| try p.body(&h.body);
                    if (st.data.try_stmt.orelse_body) |*ob| try p.body(ob);
                    if (st.data.try_stmt.finally_body) |*fb| try p.body(fb);
                },
                else => {},
            }
        }
        if (changed) list.* = try out.toOwnedSlice(p.a);
    }

    /// `@dataclass` / `@dataclass(...)` among the class's decorators: its
    /// options (and the decorator is taken off), or null.
    fn decorator(p: *Pass, cls: *Node) !?struct { params: Params, at: *Node } {
        const cd = &cls.data.class_def;
        for (cd.decorators, 0..) |d, i| {
            const callee = if (d.kind == .call) d.data.call.callee else d;
            if (callee.kind != .identifier or !std.mem.eql(u8, callee.data.identifier.name, M ++ "dataclass")) continue;
            var o = Params{};
            if (d.kind == .call) {
                const c = d.data.call;
                if (c.args.len != 0 or c.star_args != null or c.star_kwargs != null)
                    return p.fail(d, "dataclass() options must be written as keywords with True or False to be run when the program compiles");
                for (c.kwargs) |kw| {
                    if (kw.value.kind != .bool_literal)
                        return p.fail(kw.value, try std.fmt.allocPrint(p.a, "dataclass({s}=...) must be True or False to be run when the program compiles", .{kw.name}));
                    const v = kw.value.data.bool_literal.value;
                    inline for (std.meta.fields(Params)) |f| {
                        if (std.mem.eql(u8, kw.name, f.name)) {
                            @field(o, f.name) = v;
                            break;
                        }
                    } else return p.fail(kw.value, try std.fmt.allocPrint(p.a, "dataclass() got an unexpected keyword argument '{s}'", .{kw.name}));
                }
            }
            var keep = std.ArrayList(*Node).empty;
            for (cd.decorators, 0..) |d2, j| if (j != i) try keep.append(p.a, d2);
            cd.decorators = try keep.toOwnedSlice(p.a);
            return .{ .params = o, .at = d };
        }
        return null;
    }

    /// The class made a dataclass: the statements that follow the class
    /// statement, or null if it is not one.
    fn class(p: *Pass, cls: *Node) !?[]*Node {
        const deco = (try p.decorator(cls)) orelse return null;
        const params = deco.params;
        const cd = &cls.data.class_def;
        const C = cd.name;
        var after = std.ArrayList(u8).empty;
        // What the decorator raises: the first, in `_process_class`'s order.
        var raise_: ?[]const u8 = null;

        // The bases' fields, the most basic first (`__mro__` reversed).
        var fields = std.ArrayList(FieldInfo).empty;
        var any_frozen_base = false;
        var all_frozen_bases: ?bool = null;
        {
            var mro = std.ArrayList([]const u8).empty;
            try p.mroOf(C, &mro, 0);
            var k = mro.items.len;
            while (k > 1) {
                k -= 1;
                const info = p.done.get(mro.items[k]) orelse continue;
                for (info.fields) |f| try putField(p.a, &fields, f);
                all_frozen_bases = (all_frozen_bases orelse true) and info.params.frozen;
                any_frozen_base = any_frozen_base or info.params.frozen;
            }
        }

        // The class's own annotations, in order.
        var kw_only = params.kw_only;
        var kw_only_seen = false;
        var own = std.ArrayList(FieldInfo).empty;
        var own_fields = std.ArrayList(*Node).empty; // their `Field` expressions
        var own_types = std.ArrayList([]const u8).empty; // the `type` of each
        var own_kw_given = std.ArrayList(bool).empty;
        for (cd.class_attrs) |ca| {
            if (ca.kind != .assign or ca.data.assign.target_node != null) continue;
            const asn = &ca.data.assign;
            const annot = std.mem.trim(u8, asn.type_annot orelse continue, " ");
            const annot_unq = if (annot.len >= 2 and ((annot[0] == '"' and annot[annot.len - 1] == '"') or (annot[0] == '\'' and annot[annot.len - 1] == '\'')))
                std.mem.trim(u8, annot[1 .. annot.len - 1], " ")
            else
                annot;
            const name = asn.target;
            if (isNamed(annot_unq, "KW_ONLY", M)) {
                if (kw_only_seen) raise_ = raise_ orelse try p.err("TypeError", try std.fmt.allocPrint(p.a, "'{s}' is KW_ONLY, but KW_ONLY has already been specified", .{name}));
                kw_only_seen = true;
                kw_only = true;
                // (Not a field; the marker stays an annotation only.)
                continue;
            }
            const kind: Kind = if (isNamed(annot_unq, "ClassVar", "zy_typing__") or isNamed(annot_unq, "ClassVar", "typing."))
                .classvar
            else if (isNamed(annot_unq, "InitVar", M))
                .initvar
            else
                .field;
            var f = FieldInfo{ .name = name, .kind = kind, .has_default = false, .has_factory = false, .owner = C, .annot = annot };
            var kw_given = false;
            var field_call: *Node = undefined;
            const v = asn.value;
            if (!asn.bare_annot and v.kind == .call and v.data.call.callee.kind == .identifier and
                std.mem.eql(u8, v.data.call.callee.data.identifier.name, M ++ "field"))
            {
                // `field(...)`: its options, and its default becomes the class
                // attribute (or there is none).
                const c = v.data.call;
                if (c.args.len != 0 or c.star_args != null or c.star_kwargs != null)
                    return p.fail(v, "field() takes keyword arguments only");
                var kws = std.ArrayList(ast.KwArg).empty;
                var default: ?*Node = null;
                for (c.kwargs) |kw| {
                    const eq = std.mem.eql;
                    if (eq(u8, kw.name, "default")) {
                        default = kw.value;
                        f.has_default = true;
                        try kws.append(p.a, .{ .name = "default", .value = try p.ident(kw.value, name) });
                        continue;
                    }
                    if (eq(u8, kw.name, "default_factory")) {
                        f.has_factory = true;
                        if (kw.value.kind == .identifier or kw.value.kind == .member or kw.value.kind == .lambda_expr) f.factory = kw.value;
                    } else if (eq(u8, kw.name, "init") or eq(u8, kw.name, "repr") or eq(u8, kw.name, "compare") or eq(u8, kw.name, "kw_only")) {
                        if (kw.value.kind != .bool_literal)
                            return p.fail(kw.value, try std.fmt.allocPrint(p.a, "field({s}=...) must be True or False to be run when the program compiles", .{kw.name}));
                        const b = kw.value.data.bool_literal.value;
                        if (eq(u8, kw.name, "init")) f.init = b;
                        if (eq(u8, kw.name, "repr")) f.repr = b;
                        if (eq(u8, kw.name, "compare")) f.compare = b;
                        if (eq(u8, kw.name, "kw_only")) {
                            f.kw_only = b;
                            kw_given = true;
                        }
                    } else if (eq(u8, kw.name, "hash")) {
                        f.hash = switch (kw.value.kind) {
                            .none_literal => null,
                            .bool_literal => kw.value.data.bool_literal.value,
                            else => return p.fail(kw.value, "field(hash=...) must be None, True or False to be run when the program compiles"),
                        };
                    }
                    try kws.append(p.a, kw);
                }
                if (f.has_default and f.has_factory) raise_ = raise_ orelse try p.err("ValueError", "cannot specify both default and default_factory");
                if (default) |d| {
                    asn.value = d;
                } else {
                    // No default: no class attribute (`delattr`).
                    asn.bare_annot = true;
                    asn.value = try p.mk(ca, .int_literal, .{ .int_literal = .{ .text = "0", .value = 0 } });
                }
                field_call = try p.mk(v, .call, .{ .call = .{ .callee = c.callee, .args = &.{}, .kwargs = try kws.toOwnedSlice(p.a) } });
            } else {
                const callee = try p.ident(ca, M ++ "field");
                var kws: []ast.KwArg = &.{};
                if (!asn.bare_annot) {
                    f.has_default = true;
                    kws = try p.a.alloc(ast.KwArg, 1);
                    // (With `__slots__` the class keeps no attribute of that
                    // name: the value itself, read once, in the `Field`.)
                    kws[0] = .{ .name = "default", .value = if (params.slots) asn.value else try p.ident(ca, name) };
                }
                field_call = try p.mk(ca, .call, .{ .call = .{ .callee = callee, .args = &.{}, .kwargs = kws } });
            }
            // `_get_field`'s checks.
            if (f.kind != .field and f.has_factory)
                raise_ = raise_ orelse try p.err("TypeError", try std.fmt.allocPrint(p.a, "field {s} cannot have a default factory", .{name}));
            if (f.kind == .classvar and kw_given)
                raise_ = raise_ orelse try p.err("TypeError", try std.fmt.allocPrint(p.a, "field {s} is a ClassVar but specifies kw_only", .{name}));
            if (f.kind != .classvar and !kw_given) f.kw_only = kw_only;
            if (f.kind == .field and f.has_default) if (mutableType(asn.value)) |tn| {
                raise_ = raise_ orelse try p.err("ValueError", try std.fmt.allocPrint(p.a, "mutable default <class '{s}'> for field {s} is not allowed: use default_factory", .{ tn, name }));
            };
            try own.append(p.a, f);
            try own_fields.append(p.a, field_call);
            try own_types.append(p.a, annot);
            try own_kw_given.append(p.a, kw_given);
            try putField(p.a, &fields, f);
        }
        // A `field()` with no annotation.
        for (cd.class_attrs) |ca| {
            if (ca.kind != .assign or ca.data.assign.target_node != null or ca.data.assign.type_annot != null) continue;
            const v = ca.data.assign.value;
            if (v.kind == .call and v.data.call.callee.kind == .identifier and std.mem.eql(u8, v.data.call.callee.data.identifier.name, M ++ "field"))
                raise_ = raise_ orelse try p.err("TypeError", try std.fmt.allocPrint(p.a, "'{s}' is a field but has no type annotation", .{ca.data.assign.target}));
        }
        if (all_frozen_bases != null) {
            if (any_frozen_base and !params.frozen) raise_ = raise_ orelse try p.err("TypeError", "cannot inherit non-frozen dataclass from a frozen one");
            if (all_frozen_bases == false and params.frozen) raise_ = raise_ orelse try p.err("TypeError", "cannot inherit frozen dataclass from a non-frozen one");
        }
        try p.done.put(C, .{ .fields = fields.items, .params = params });

        // `__hash__` of the class itself.
        var class_hash: enum { missing, none, explicit } = .missing;
        var own_eq = false;
        for (cd.methods) |m| if (m.kind == .function_def) {
            if (std.mem.eql(u8, m.data.function_def.name, "__hash__")) class_hash = .explicit;
            if (std.mem.eql(u8, m.data.function_def.name, "__eq__")) own_eq = true;
        };
        for (cd.class_attrs) |ca| if (ca.kind == .assign and ca.data.assign.target_node == null and std.mem.eql(u8, ca.data.assign.target, "__hash__")) {
            class_hash = if (ca.data.assign.value.kind == .none_literal) .none else .explicit;
        };
        const has_explicit_hash = !(class_hash == .missing or (class_hash == .none and own_eq));
        if (params.order and !params.eq) raise_ = raise_ orelse try p.err("ValueError", "eq must be true if order is true");

        // The fields `__init__` takes, in its order.
        var std_init = std.ArrayList(FieldInfo).empty;
        var kw_init = std.ArrayList(FieldInfo).empty;
        for (fields.items) |f| if (f.kind != .classvar) {
            if (f.kw_only) try kw_init.append(p.a, f) else try std_init.append(p.a, f);
        };
        if (params.init) {
            var seen_default: ?[]const u8 = null;
            for (std_init.items) |f| if (f.init) {
                if (f.has_default or f.has_factory) {
                    seen_default = f.name;
                } else if (seen_default) |sd| {
                    raise_ = raise_ orelse try p.err("TypeError", try std.fmt.allocPrint(p.a, "non-default argument '{s}' follows default argument '{s}'", .{ f.name, sd }));
                }
            };
        }

        // The methods `_FuncBuilder` writes.
        var src = std.ArrayList(u8).empty;
        try src.appendSlice(p.a, "class __ZyDC:\n");
        var names = std.ArrayList([]const u8).empty;
        var self_name: []const u8 = "self";
        for (fields.items) |f| if (std.mem.eql(u8, f.name, "self")) {
            self_name = "__dataclass_self__";
        };
        var factories = std.ArrayList(*Node).empty;
        if (params.init) {
            try src.print(p.a, " def __init__({s}", .{self_name});
            for (std_init.items) |f| if (f.init) try p.initParam(&src, f, C, params);
            if (kw_init.items.len > 0) {
                try src.appendSlice(p.a, ",*");
                for (kw_init.items) |f| if (f.init) try p.initParam(&src, f, C, params);
            }
            try src.appendSlice(p.a, "):\n");
            var lines: usize = 0;
            for (fields.items) |f| {
                if (f.kind == .classvar) continue;
                var value: ?[]const u8 = null;
                if (f.has_factory) {
                    const fac = if (f.factory) |fx| blk: {
                        try factories.append(p.a, fx);
                        break :blk try std.fmt.allocPrint(p.a, "__zy_dcfac{d}", .{factories.items.len - 1});
                    } else try std.fmt.allocPrint(p.a, "{s}.__dataclass_fields__['{s}'].default_factory", .{ f.owner, f.name });
                    value = if (f.init)
                        try std.fmt.allocPrint(p.a, "{s}() if {s} is {s}_HAS_DEFAULT_FACTORY else {s}", .{ fac, f.name, M, f.name })
                    else
                        try std.fmt.allocPrint(p.a, "{s}()", .{fac});
                } else if (f.init) {
                    value = f.name;
                } else if (params.slots and f.has_default) {
                    value = try std.fmt.allocPrint(p.a, "{s}.__dataclass_fields__['{s}'].default", .{ f.owner, f.name });
                }
                if (f.kind == .initvar) continue;
                const v = value orelse continue;
                if (params.frozen) {
                    try src.print(p.a, "  object.__setattr__({s},'{s}',{s})\n", .{ self_name, f.name, v });
                } else try src.print(p.a, "  {s}.{s}={s}\n", .{ self_name, f.name, v });
                lines += 1;
            }
            if (p.hasMethod(C, "__post_init__", 0)) {
                try src.print(p.a, "  {s}.__post_init__(", .{self_name});
                var first = true;
                for (fields.items) |f| if (f.kind == .initvar) {
                    try src.print(p.a, "{s}{s}", .{ if (first) "" else ",", f.name });
                    first = false;
                };
                try src.appendSlice(p.a, ")\n");
                lines += 1;
            }
            if (lines == 0) try src.appendSlice(p.a, "  pass\n");
            try names.append(p.a, "__init__");
        }
        var plain = std.ArrayList(FieldInfo).empty;
        for (fields.items) |f| if (f.kind == .field) try plain.append(p.a, f);
        if (params.repr) {
            try src.print(p.a, " @zy_reprlib__recursive_repr()\n def __repr__(self):\n  return f\"{{self.__class__.__qualname__}}(", .{});
            var first = true;
            for (plain.items) |f| if (f.repr) {
                try src.print(p.a, "{s}{s}={{self.{s}!r}}", .{ if (first) "" else ", ", f.name, f.name });
                first = false;
            };
            try src.appendSlice(p.a, ")\"\n");
            try names.append(p.a, "__repr__");
        }
        if (params.eq) {
            var terms = std.ArrayList(u8).empty;
            for (plain.items) |f| if (f.compare) {
                if (terms.items.len > 0) try terms.appendSlice(p.a, " and ");
                try terms.print(p.a, "self.{s}==other.{s}", .{ f.name, f.name });
            };
            try src.print(p.a, " def __eq__(self, other):\n  if self is other:\n   return True\n  if other.__class__ is self.__class__:\n   return {s}\n  return NotImplemented\n", .{if (terms.items.len > 0) terms.items else "True"});
            try names.append(p.a, "__eq__");
        }
        if (params.order) {
            const ops = [_][2][]const u8{ .{ "__lt__", "<" }, .{ "__le__", "<=" }, .{ "__gt__", ">" }, .{ "__ge__", ">=" } };
            for (ops) |op| {
                try src.print(p.a, " def {s}(self, other):\n  if other.__class__ is self.__class__:\n   return {s}{s}{s}\n  return NotImplemented\n", .{ op[0], try tupleStr(p.a, "self", plain.items), op[1], try tupleStr(p.a, "other", plain.items) });
                try names.append(p.a, op[0]);
            }
        }
        if (params.frozen) {
            var cond = std.ArrayList(u8).empty;
            try cond.print(p.a, "type(self) is {s}", .{C});
            if (plain.items.len > 0) {
                try cond.appendSlice(p.a, " or name in {");
                for (plain.items, 0..) |f, i| try cond.print(p.a, "{s}'{s}'", .{ if (i > 0) ", " else "", f.name });
                try cond.appendSlice(p.a, "}");
            }
            try src.print(p.a, " def __setattr__(self, name, value):\n  if {s}:\n   raise {s}FrozenInstanceError(f\"cannot assign to field {{name!r}}\")\n  super({s}, self).__setattr__(name, value)\n", .{ cond.items, M, C });
            try src.print(p.a, " def __delattr__(self, name):\n  if {s}:\n   raise {s}FrozenInstanceError(f\"cannot delete field {{name!r}}\")\n  super({s}, self).__delattr__(name)\n", .{ cond.items, M, C });
            try names.append(p.a, "__setattr__");
            try names.append(p.a, "__delattr__");
        }
        // `_hash_action`.
        const HashAction = enum { none, set_none, add, exception };
        const action: HashAction = if (params.unsafe_hash)
            (if (has_explicit_hash) .exception else .add)
        else if (params.eq and !has_explicit_hash)
            (if (params.frozen) .add else .set_none)
        else
            .none;
        if (action == .exception) raise_ = raise_ orelse try p.err("TypeError", try std.fmt.allocPrint(p.a, "Cannot overwrite attribute __hash__ in class {s}", .{ast.displayName(C)}));
        if (action == .add) {
            var hf = std.ArrayList(FieldInfo).empty;
            for (plain.items) |f| if (f.hash orelse f.compare) try hf.append(p.a, f);
            try src.print(p.a, " def __hash__(self):\n  return hash({s})\n", .{try tupleStr(p.a, "self", hf.items)});
        }
        // `_set_new_attribute`: what the class defines itself stays; the
        // ordering ones and a frozen class's `__setattr__` cannot be.
        var keep_names = std.ArrayList([]const u8).empty;
        for (names.items) |n| {
            if (definesAttr(cd.*, n)) {
                const is_order = std.mem.eql(u8, n, "__lt__") or std.mem.eql(u8, n, "__le__") or std.mem.eql(u8, n, "__gt__") or std.mem.eql(u8, n, "__ge__");
                const is_frozen = std.mem.eql(u8, n, "__setattr__") or std.mem.eql(u8, n, "__delattr__");
                if (is_order) raise_ = raise_ orelse try p.err("TypeError", try std.fmt.allocPrint(p.a, "Cannot overwrite attribute {s} in class {s}. Consider using functools.total_ordering", .{ n, ast.displayName(C) }));
                if (is_frozen) raise_ = raise_ orelse try p.err("TypeError", try std.fmt.allocPrint(p.a, "Cannot overwrite attribute {s} in class {s}", .{ n, ast.displayName(C) }));
                continue;
            }
            try keep_names.append(p.a, n);
        }
        if (action == .add) try keep_names.append(p.a, "__hash__");
        if (params.weakref_slot and !params.slots) raise_ = raise_ orelse try p.err("TypeError", "weakref_slot is True but slots is False");

        if (raise_) |r| {
            // The decorator raised (there, at `@dataclass`): the class as
            // the program wrote it.
            return try p.stmts(deco.at, r);
        }

        // The methods, into the class (after everything its body binds).
        const last = lastLine(cls);
        {
            const parsed = try p.stmts(cls, src.items);
            const tmp = parsed[0].data.class_def;
            var methods = std.ArrayList(*Node).empty;
            try methods.appendSlice(p.a, cd.methods);
            for (tmp.methods) |m| {
                var wanted = false;
                for (keep_names.items) |n| if (std.mem.eql(u8, n, m.data.function_def.name)) {
                    wanted = true;
                };
                if (!wanted) continue;
                m.data.function_def.class_name = C;
                m.line = last + 1;
                try substFactories(p.a, m, factories.items);
                try methods.append(p.a, m);
            }
            cd.methods = try methods.toOwnedSlice(p.a);
        }

        // The class attributes it sets.
        var attrs = std.ArrayList(*Node).empty;
        try attrs.appendSlice(p.a, cd.class_attrs);
        {
            var t = std.ArrayList(u8).empty;
            try t.print(p.a, "{s}_DataclassParams(", .{M});
            inline for (std.meta.fields(Params), 0..) |f, i| try t.print(p.a, "{s}{s}", .{ if (i > 0) ", " else "", if (@field(params, f.name)) "True" else "False" });
            try t.appendSlice(p.a, ")");
            try attrs.append(p.a, try p.classAttr(cls, "__dataclass_params__", try p.expr(cls, t.items), last));
        }
        {
            var entries = std.ArrayList(ast.DictEntry).empty;
            for (fields.items) |f| {
                const key = try p.mk(cls, .string_literal, .{ .string_literal = .{ .value = f.name } });
                const value = if (std.mem.eql(u8, f.owner, C)) blk: {
                    for (own.items, 0..) |o, i| if (std.mem.eql(u8, o.name, f.name)) break :blk own_fields.items[i];
                    unreachable;
                } else try p.expr(cls, try std.fmt.allocPrint(p.a, "{s}.__dataclass_fields__['{s}']", .{ f.owner, f.name }));
                try entries.append(p.a, .{ .key = key, .value = value });
            }
            const d = try p.mk(cls, .dict, .{ .dict = .{ .entries = try entries.toOwnedSlice(p.a) } });
            try attrs.append(p.a, try p.classAttr(cls, "__dataclass_fields__", d, last));
        }
        if (params.match_args and !definesAttr(cd.*, "__match_args__")) {
            var t = std.ArrayList(u8).empty;
            try t.appendSlice(p.a, "(");
            for (std_init.items) |f| try t.print(p.a, "'{s}',", .{f.name});
            try t.appendSlice(p.a, ")");
            try attrs.append(p.a, try p.classAttr(cls, "__match_args__", try p.expr(cls, t.items), last));
        }
        if (action == .set_none) {
            var kept = std.ArrayList(*Node).empty;
            for (attrs.items) |at| if (!(at.kind == .assign and at.data.assign.target_node == null and std.mem.eql(u8, at.data.assign.target, "__hash__"))) try kept.append(p.a, at);
            attrs = kept;
            try attrs.append(p.a, try p.classAttr(cls, "__hash__", try p.mk(cls, .none_literal, .{ .none_literal = {} }), last));
        }
        if (!definesAttr(cd.*, "__replace__"))
            try attrs.append(p.a, try p.classAttr(cls, "__replace__", try p.ident(cls, M ++ "_replace"), last));
        if (params.slots) {
            var t = std.ArrayList(u8).empty;
            var slot_names = std.ArrayList([]const u8).empty;
            try t.appendSlice(p.a, "(");
            for (fields.items) |f| if (f.kind == .field) {
                try t.print(p.a, "'{s}',", .{f.name});
                try slot_names.append(p.a, f.name);
            };
            if (params.weakref_slot) try t.appendSlice(p.a, "'__weakref__',");
            try t.appendSlice(p.a, ")");
            try attrs.append(p.a, try p.classAttr(cls, "__slots__", try p.expr(cls, t.items), last));
            cd.slots = try slot_names.toOwnedSlice(p.a);
            // (The fields' defaults are not class attributes of a class with
            // `__slots__`: `__init__` reads them from the `Field`.)
            for (cd.class_attrs) |ca| if (ca.kind == .assign and ca.data.assign.target_node == null and ca.data.assign.type_annot != null) {
                for (own.items) |f| if (f.kind == .field and std.mem.eql(u8, f.name, ca.data.assign.target) and !ca.data.assign.bare_annot) {
                    ca.data.assign.bare_annot = true;
                };
            };
            if (params.frozen) {
                try attrs.append(p.a, try p.classAttr(cls, "__getstate__", try p.ident(cls, M ++ "_dataclass_getstate"), last));
                try attrs.append(p.a, try p.classAttr(cls, "__setstate__", try p.ident(cls, M ++ "_dataclass_setstate"), last));
            }
        }
        cd.class_attrs = try attrs.toOwnedSlice(p.a);

        // After the class statement: what `_get_field` sets on each own
        // `Field`.
        for (own.items, 0..) |f, i| {
            const fref = try std.fmt.allocPrint(p.a, "{s}.__dataclass_fields__['{s}']", .{ C, f.name });
            try after.print(p.a, "{s}.name = '{s}'\n", .{ fref, f.name });
            try after.print(p.a, "{s}.type = {s}\n", .{ fref, try typeValueIn(p, own_types.items[i]) });
            try after.print(p.a, "{s}._field_type = {s}{s}\n", .{ fref, M, switch (f.kind) {
                .field => "_FIELD",
                .classvar => "_FIELD_CLASSVAR",
                .initvar => "_FIELD_INITVAR",
            } });
            if (f.kind != .classvar and !own_kw_given.items[i]) try after.print(p.a, "{s}.kw_only = {s}\n", .{ fref, if (f.kw_only) "True" else "False" });
        }
        // `__doc__`, when the class has none: its name and `__init__`'s
        // signature, as `inspect.signature` writes it.
        if (params.init and @import("classes.zig").classDoc(cd.*) == null) {
            var d = std.ArrayList(u8).empty;
            try d.print(p.a, "{s}.__doc__ = \"{s}(", .{ C, ast.displayName(C) });
            var first = true;
            var star = false;
            for ([_][]FieldInfo{ std_init.items, kw_init.items }, 0..) |group, gi| for (group) |f| {
                if (!f.init) continue;
                if (!first) try d.appendSlice(p.a, ", ");
                first = false;
                if (gi == 1 and !star) {
                    try d.appendSlice(p.a, "*, ");
                    star = true;
                }
                try d.print(p.a, "{s}: {f}", .{ f.name, std.zig.fmtString(try p.annotShown(f)) });
                if (f.has_default) {
                    const dflt = if (params.slots or (if (p.done.get(f.owner)) |oi| oi.params.slots else false))
                        try std.fmt.allocPrint(p.a, "{s}.__dataclass_fields__['{s}'].default", .{ f.owner, f.name })
                    else
                        try std.fmt.allocPrint(p.a, "{s}.{s}", .{ f.owner, f.name });
                    try d.print(p.a, " = \" + repr({s}) + \"", .{dflt});
                } else if (f.has_factory) try d.appendSlice(p.a, " = <factory>");
            };
            try d.appendSlice(p.a, ")\"\n");
            try after.appendSlice(p.a, d.items);
        }
        return try p.stmts(cls, after.items);
    }

    /// A field's annotation as `inspect` writes it in a signature: a
    /// built-in type by its name, a class with its module
    /// (`__main__.Point`), `dataclasses.InitVar[int]`; anything else as it
    /// is written.
    fn annotShown(p: *Pass, f: FieldInfo) ![]const u8 {
        const t = f.annot;
        var name = t;
        if (std.mem.indexOf(u8, t, M ++ "InitVar")) |k| {
            const rest = t[k..];
            if (std.mem.startsWith(u8, rest, M ++ "InitVar[") and std.mem.endsWith(u8, rest, "]")) {
                const inner = rest[M.len + "InitVar[".len .. rest.len - 1];
                return std.fmt.allocPrint(p.a, "dataclasses.InitVar[{s}]", .{ast.displayName(inner)});
            }
            name = rest;
        }
        for (name) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '.')) return demangled(p.a, t);
        if (p.classes.get(name)) |cn| return std.fmt.allocPrint(p.a, "{s}.{s}", .{ cn.data.class_def.py_module, ast.displayName(name) });
        return demangled(p.a, t);
    }

    /// `raise E(msg)` where the decorator runs.
    fn err(p: *Pass, exc: []const u8, msg: []const u8) ![]const u8 {
        return std.fmt.allocPrint(p.a, "raise {s}(\"{f}\")\n", .{ exc, std.zig.fmtString(msg) });
    }

    fn initParam(p: *Pass, src: *std.ArrayList(u8), f: FieldInfo, C: []const u8, params: Params) !void {
        try src.print(p.a, ",{s}", .{f.name});
        if (f.has_default) {
            // The default, the field's own object: the class attribute (a
            // name of the class body, evaluated once, `defaultsAtDef`), the
            // base's for an inherited one, the `Field`'s with `__slots__`.
            if (params.slots or (if (p.done.get(f.owner)) |oi| oi.params.slots else false)) {
                try src.print(p.a, "={s}.__dataclass_fields__['{s}'].default", .{ f.owner, f.name });
            } else if (std.mem.eql(u8, f.owner, C)) {
                try src.print(p.a, "={s}", .{f.name});
            } else try src.print(p.a, "={s}.{s}", .{ f.owner, f.name });
        } else if (f.has_factory) {
            try src.print(p.a, "={s}_HAS_DEFAULT_FACTORY", .{M});
        }
    }

    fn classAttr(p: *Pass, at: *const Node, name: []const u8, value: *Node, line: usize) !*Node {
        const n = try p.mk(at, .assign, .{ .assign = .{ .target = name, .value = value } });
        n.line = line;
        return n;
    }

    /// The class and its bases (the program's), in a depth-first order
    /// that is the MRO for single inheritance and diamonds alike enough
    /// for fields (each class once, the class first).
    fn mroOf(p: *Pass, cls: []const u8, out: *std.ArrayList([]const u8), depth: usize) !void {
        if (depth > 32) return;
        const cn = p.classes.get(cls) orelse return;
        for (out.items) |x| if (std.mem.eql(u8, x, cls)) return;
        try out.append(p.a, cls);
        for (cn.data.class_def.bases) |b| try p.mroOf(b, out, depth + 1);
    }
};

/// A field into the ordered fields: a later one of the same name takes its
/// place (a dict keeps the first position).
fn putField(a: std.mem.Allocator, fields: *std.ArrayList(FieldInfo), f: FieldInfo) !void {
    for (fields.items) |*x| if (std.mem.eql(u8, x.name, f.name)) {
        x.* = f;
        return;
    };
    try fields.append(a, f);
}

/// Is the annotation `name` (or `name[...]`) of the module whose names
/// start with `prefix` (`zy_dataclasses__InitVar`, `dataclasses.InitVar`
/// as the linker leaves it, `typing.ClassVar`), or `name` itself?
fn isNamed(annot: []const u8, name: []const u8, prefix: []const u8) bool {
    var t = annot;
    // (`dataclasses.zy_dataclasses__InitVar`: the linker's name after a
    // module's.)
    if (std.mem.indexOf(u8, t, "zy_")) |k| t = t[k..];
    // (`dataclasses.KW_ONLY`, `typing.ClassVar[int]`: the module's name as
    // written.)
    const head = t[0 .. std.mem.indexOfScalar(u8, t, '[') orelse t.len];
    if (std.mem.lastIndexOfScalar(u8, head, '.')) |d| if (!std.mem.startsWith(u8, t, "zy_")) {
        t = t[d + 1 ..];
    };
    for ([_][]const u8{ prefix, "" }) |pre| {
        if (!std.mem.startsWith(u8, t, pre)) continue;
        const rest = t[pre.len..];
        if (std.mem.startsWith(u8, rest, name) and (rest.len == name.len or rest[name.len] == '[')) return true;
    }
    return false;
}

/// The built-in type of a default that is mutable (`[]`, `{}`, `set()`):
/// unhashable, which `_get_field` refuses.
fn mutableType(v: *const Node) ?[]const u8 {
    return switch (v.kind) {
        .list, .list_comp => "list",
        .dict, .dict_comp => "dict",
        .set, .set_comp => "set",
        .call => blk: {
            const c = v.data.call.callee;
            if (c.kind != .identifier) break :blk null;
            for ([_][]const u8{ "list", "dict", "set", "bytearray" }) |n| if (std.mem.eql(u8, c.data.identifier.name, n)) break :blk n;
            break :blk null;
        },
        else => null,
    };
}

/// `Field.type`: the annotation's value, as CPython evaluates it, when it
/// is a name (`int`, a class) or `InitVar[name]`; else its text (a typing
/// construct: Zython's `typing` has no objects for them yet).
/// The same, where a plain name neither a built-in type nor a class of the
/// program (an imported name, `Any`, which the linker renamed in the code
/// but not in the annotation's text) is its text, as an annotation not yet
/// evaluated.
fn typeValueIn(p: *Pass, annot: []const u8) ![]const u8 {
    const v = try typeValue(p.a, annot);
    if (v.len > 0 and v[0] == '"') return v;
    if (std.mem.indexOfScalar(u8, v, '.') != null) return v;
    const builtins = [_][]const u8{ "int", "float", "str", "bool", "bytes", "bytearray", "list", "dict", "set", "frozenset", "tuple", "object", "complex", "type", "range", "memoryview" };
    for (builtins) |b| if (std.mem.eql(u8, v, b)) return v;
    if (p.classes.contains(v)) return v;
    return std.fmt.allocPrint(p.a, "\"{f}\"", .{std.zig.fmtString(try demangled(p.a, annot))});
}

fn typeValue(a: std.mem.Allocator, annot: []const u8) ![]const u8 {
    var t = annot;
    if (std.mem.indexOf(u8, t, M ++ "InitVar")) |k| t = t[k..];
    const inner = if (std.mem.startsWith(u8, t, M ++ "InitVar[") and std.mem.endsWith(u8, t, "]")) t[M.len + "InitVar[".len .. t.len - 1] else t;
    var simple = inner.len > 0;
    for (inner) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '.')) {
        simple = false;
    };
    if (simple) return t;
    return std.fmt.allocPrint(a, "\"{f}\"", .{std.zig.fmtString(try demangled(a, annot))});
}

/// The text as written: the linker's names as the program named them
/// (`dataclasses.zy_dataclasses__InitVar` → `dataclasses.InitVar`).
fn demangled(a: std.mem.Allocator, annot: []const u8) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    var i: usize = 0;
    while (i < annot.len) {
        if (std.mem.startsWith(u8, annot[i..], "zy_") and (i == 0 or !(std.ascii.isAlphanumeric(annot[i - 1]) or annot[i - 1] == '_'))) {
            var j = i;
            while (j < annot.len and (std.ascii.isAlphanumeric(annot[j]) or annot[j] == '_')) j += 1;
            try out.appendSlice(a, ast.displayName(annot[i..j]));
            i = j;
            continue;
        }
        try out.append(a, annot[i]);
        i += 1;
    }
    return out.items;
}

/// `(self.a,self.b,)` of the fields (`_tuple_str`).
fn tupleStr(a: std.mem.Allocator, obj: []const u8, fs: []const FieldInfo) ![]const u8 {
    if (fs.len == 0) return "()";
    var t = std.ArrayList(u8).empty;
    try t.append(a, '(');
    for (fs) |f| try t.print(a, "{s}.{s},", .{ obj, f.name });
    try t.append(a, ')');
    return t.items;
}

/// Does the class's own body define `name` (a method or an attribute)?
fn definesAttr(cd: ast.ClassDef, name: []const u8) bool {
    for (cd.methods) |m| if (m.kind == .function_def and std.mem.eql(u8, m.data.function_def.name, name)) return true;
    for (cd.class_attrs) |ca| if (ca.kind == .assign and ca.data.assign.target_node == null and std.mem.eql(u8, ca.data.assign.target, name) and !ca.data.assign.bare_annot) return true;
    return false;
}

/// The last line of the class's body.
fn lastLine(cls: *const Node) usize {
    var l = cls.line;
    for (cls.data.class_def.class_attrs) |ca| l = @max(l, ca.line);
    for (cls.data.class_def.methods) |m| l = @max(l, m.line);
    return l;
}

/// Generated code takes the place (file, line) of the class it is for.
fn place(n: *Node, at: *const Node) void {
    n.file = at.file;
    n.line = at.line;
    n.col = at.col;
    ast.forEachChild(n, at, struct {
        fn f(at2: *const Node, c: *Node) void {
            place(c, at2);
        }
    }.f);
}

/// `__zy_dcfac<k>` in the generated `__init__`: the factory as written.
fn substFactories(a: std.mem.Allocator, m: *Node, facs: []*Node) !void {
    const V = struct {
        a: std.mem.Allocator,
        facs: []*Node,
        fn visit(v: *@This(), n: *Node) void {
            ast.forEachChild(n, v, visit);
            if (n.kind != .identifier or !std.mem.startsWith(u8, n.data.identifier.name, "__zy_dcfac")) return;
            const k = std.fmt.parseInt(usize, n.data.identifier.name["__zy_dcfac".len..], 10) catch return;
            const c = clone.node(v.a, v.facs[k]) catch return;
            n.* = c.*;
        }
    };
    var v = V{ .a = a, .facs = facs };
    V.visit(&v, m);
}

/// The dataclasses made so far and the classes seen, across the modules
/// (a base may be another module's).
var state: ?Pass = null;

pub fn reset() void {
    state = null;
}

/// `body`: a module's statements in the order its code runs them, as the
/// linker has them before it sets the definitions apart, so what the
/// decorator does runs where the class statement does (after its class
/// variables are made: the linker's marker follows the class). The modules
/// it imports come first.
pub fn dataclassClasses(a: std.mem.Allocator, body0: []*Node) ![]*Node {
    if (state == null) state = Pass{ .a = a, .done = std.StringHashMap(Info).init(a), .classes = std.StringHashMap(*Node).init(a) };
    const p = &state.?;
    const Collect = struct {
        fn go(cl: *std.StringHashMap(*Node), n: *Node) void {
            if (n.kind == .class_def) cl.put(n.data.class_def.name, n) catch {};
            ast.forEachChild(n, cl, go);
        }
    };
    for (body0) |st| Collect.go(&p.classes, st);
    var body = body0;
    try p.body(&body);
    return body;
}
