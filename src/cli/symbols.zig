//! `zy check --symbols`: the program's names with the types the compiler
//! inferred, as JSON, for the language server (`zy lsp`, lsp.zig). Run in a
//! process of its own so each analysis starts from a clean compiler state.

const std = @import("std");
const ast = @import("../ast.zig");
const types = @import("../types.zig");
const mono = @import("../mono.zig");
const Type = types.Type;
const Node = ast.Node;
const Writer = std.Io.Writer;

/// A type as Python writes it in an annotation (`list[int]`, `str | None`).
pub fn pyAnnot(a: std.mem.Allocator, t: *const Type) ![]const u8 {
    return switch (t.kind) {
        .int => if (t.int.boxed) "int" else try std.fmt.allocPrint(a, "{s}{d}", .{ if (t.int.signed) "i" else "u", t.int.bits }),
        .float => if (t.float.bits == 32) "f32" else "float",
        .bool => "bool",
        .string => "str",
        .bytes => "bytes",
        .bytearray => "bytearray",
        .range => "range",
        .dictview => t.class_name,
        .slice => "slice",
        .none, .void => "None",
        .dynamic, .unknown => "Any",
        .ellipsis => "ellipsis",
        .notimplemented => "NotImplementedType",
        .list => if (t.elem) |e| try std.fmt.allocPrint(a, "list[{s}]", .{try pyAnnot(a, e)}) else "list",
        .set => if (t.elem) |e| try std.fmt.allocPrint(a, "set[{s}]", .{try pyAnnot(a, e)}) else "set",
        .dict => if (t.key != null and t.elem != null) try std.fmt.allocPrint(a, "dict[{s}, {s}]", .{ try pyAnnot(a, t.key.?), try pyAnnot(a, t.elem.?) }) else "dict",
        .optional => if (t.elem) |e| try std.fmt.allocPrint(a, "{s} | None", .{try pyAnnot(a, e)}) else "None",
        .tuple => blk: {
            var b = std.ArrayList(u8).empty;
            try b.appendSlice(a, "tuple[");
            for (t.tuple_elems, 0..) |e, i| {
                if (i > 0) try b.appendSlice(a, ", ");
                try b.appendSlice(a, try pyAnnot(a, e));
            }
            if (t.tuple_elems.len == 0) try b.appendSlice(a, "()");
            try b.appendSlice(a, "]");
            break :blk b.items;
        },
        .instance => if (t.is_class_ref) try std.fmt.allocPrint(a, "type[{s}]", .{ast.displayName(t.class_name)}) else ast.displayName(t.class_name),
        .generator => if (t.elem) |e| try std.fmt.allocPrint(a, "Iterator[{s}]", .{try pyAnnot(a, e)}) else "Iterator",
        .func, .closure, .closure_union, .bound => "Callable",
    };
}

fn docOf(fd_body: []*Node) ?[]const u8 {
    if (fd_body.len == 0) return null;
    const first = fd_body[0];
    if (first.kind == .expr_stmt and first.data.expr_stmt.expr.kind == .string_literal) return first.data.expr_stmt.expr.data.string_literal.value;
    return null;
}

fn fileOf(n: *const Node) []const u8 {
    return if (n.file < ast.files.items.len) ast.files.items[n.file] else "";
}

/// Does this file belong to the program (not to Zython's standard library)?
fn ownFile(path: []const u8) bool {
    return std.mem.indexOf(u8, path, "/stdlib/") == null and std.mem.indexOf(u8, path, "\\stdlib\\") == null;
}

/// `def f(a: int, b) -> int` with the types of each specialization (one
/// line each), or the annotations when it is never called.
fn funcDetail(a: std.mem.Allocator, m: *mono.Monomorphizer, fd: ast.FunctionDef, class_name: ?[]const u8) ![]const u8 {
    var b = std.ArrayList(u8).empty;
    var any = false;
    const name = if (class_name != null) fd.name else ast.displayName(fd.name);
    if (class_name) |cn| {
        for (m.methods.items) |mi| {
            if (!std.mem.eql(u8, mi.class_name, cn) or !std.mem.eql(u8, mi.method_name, fd.name)) continue;
            if (std.mem.indexOf(u8, mi.mangled_name, "__super_") != null) continue;
            if (any) try b.append(a, '\n');
            try b.print(a, "def {s}(", .{name});
            for (mi.params, 0..) |p, i| {
                if (i > 0) try b.appendSlice(a, ", ");
                if (i == 0) try b.appendSlice(a, p.name) else try b.print(a, "{s}: {s}", .{ p.name, try pyAnnot(a, p.ty) });
            }
            try b.print(a, ") -> {s}", .{try pyAnnot(a, mi.ret)});
            any = true;
        }
    } else {
        for (m.instances.items) |inst| {
            if (!std.mem.eql(u8, inst.base_name, fd.name)) continue;
            if (any) try b.append(a, '\n');
            try b.print(a, "def {s}(", .{name});
            for (inst.params, 0..) |p, i| {
                if (i > 0) try b.appendSlice(a, ", ");
                try b.print(a, "{s}: {s}", .{ p.name, try pyAnnot(a, p.ty) });
            }
            try b.print(a, ") -> {s}", .{try pyAnnot(a, inst.ret)});
            any = true;
        }
    }
    if (!any) {
        try b.print(a, "def {s}(", .{name});
        for (fd.params, 0..) |p, i| {
            if (i > 0) try b.appendSlice(a, ", ");
            if (p.is_vararg) try b.append(a, '*');
            if (p.is_kwarg) try b.appendSlice(a, "**");
            try b.appendSlice(a, p.name);
            if (p.type_annot) |an| try b.print(a, ": {s}", .{an});
        }
        try b.append(a, ')');
        if (fd.return_annot) |r| try b.print(a, " -> {s}", .{r});
    }
    return b.items;
}

fn jsonStr(w: *Writer, s: []const u8) !void {
    try std.json.Stringify.value(s, .{}, w);
}

fn writeSym(w: *Writer, first: *bool, kind: []const u8, name: []const u8, file: []const u8, line: usize, col: usize, detail: []const u8, doc: ?[]const u8) !void {
    return writeSymScoped(w, first, kind, name, file, line, col, detail, doc, 0, 0);
}

fn writeSymScoped(w: *Writer, first: *bool, kind: []const u8, name: []const u8, file: []const u8, line: usize, col: usize, detail: []const u8, doc: ?[]const u8, scope_start: usize, scope_end: usize) !void {
    if (!first.*) try w.writeAll(",");
    first.* = false;
    try w.writeAll("{\"kind\":");
    try jsonStr(w, kind);
    try w.writeAll(",\"name\":");
    try jsonStr(w, name);
    try w.writeAll(",\"file\":");
    try jsonStr(w, file);
    try w.print(",\"line\":{d},\"col\":{d},\"detail\":", .{ line, col });
    try jsonStr(w, detail);
    if (doc) |d| {
        try w.writeAll(",\"doc\":");
        try jsonStr(w, d);
    }
    if (scope_start > 0) {
        try w.print(",\"scope_start\":{d},\"scope_end\":{d}", .{ scope_start, scope_end });
    }
    try w.writeAll("}");
}

fn bodyEndLine(body: []*Node, start: usize) usize {
    const C = struct {
        max_l: usize,
        fn visit(c: *@This(), n: *Node) void {
            if (n.line > c.max_l) c.max_l = n.line;
            ast.forEachChild(n, c, visit);
        }
    };
    var c = C{ .max_l = start };
    for (body) |st| C.visit(&c, st);
    return c.max_l;
}

fn scanLocalVars(
    a: std.mem.Allocator,
    m: *mono.Monomorphizer,
    w: *Writer,
    first: *bool,
    seen: *std.StringHashMap(void),
    body: []*Node,
    file: []const u8,
    scope_start: usize,
    scope_end: usize,
) !void {
    for (body) |st| {
        switch (st.kind) {
            .assign => {
                const asn = st.data.assign;
                if (asn.target_node == null and asn.target.len > 0 and !std.mem.startsWith(u8, asn.target, "__zy") and !seen.contains(asn.target)) {
                    try seen.put(asn.target, {});
                    const ty_str: []const u8 = if (staticTypeOf(m, asn.value)) |t|
                        try pyAnnot(a, t)
                    else if (asn.type_annot) |an|
                        an
                    else
                        "Any";
                    const detail = try std.fmt.allocPrint(a, "{s}: {s}", .{ asn.target, ty_str });
                    try writeSymScoped(w, first, "local", asn.target, file, st.line, st.col, detail, null, scope_start, scope_end);
                }
            },
            .for_stmt => {
                const fs = st.data.for_stmt;
                if (fs.var_name.len > 0 and !std.mem.startsWith(u8, fs.var_name, "__zy") and !seen.contains(fs.var_name)) {
                    try seen.put(fs.var_name, {});
                    var ty_str: []const u8 = "Any";
                    if (staticTypeOf(m, fs.iter)) |it| {
                        if (it.kind == .range) ty_str = "int" else if (it.elem) |el| ty_str = try pyAnnot(a, el) else if (it.kind == .string) ty_str = "str";
                    }
                    const detail = try std.fmt.allocPrint(a, "{s}: {s}", .{ fs.var_name, ty_str });
                    try writeSymScoped(w, first, "local", fs.var_name, file, st.line, st.col, detail, null, scope_start, scope_end);
                }
                try scanLocalVars(a, m, w, first, seen, fs.body, file, scope_start, scope_end);
            },
            .if_stmt => {
                try scanLocalVars(a, m, w, first, seen, st.data.if_stmt.then_body, file, scope_start, scope_end);
                if (st.data.if_stmt.else_body) |eb| try scanLocalVars(a, m, w, first, seen, eb, file, scope_start, scope_end);
            },
            .while_stmt => try scanLocalVars(a, m, w, first, seen, st.data.while_stmt.body, file, scope_start, scope_end),
            .with_stmt => {
                const ws = st.data.with_stmt;
                for (ws.items) |it| {
                    if (it.var_name) |vn| if (vn.len > 0 and !std.mem.startsWith(u8, vn, "__zy") and !seen.contains(vn)) {
                        try seen.put(vn, {});
                        const detail = try std.fmt.allocPrint(a, "{s}: Any", .{vn});
                        try writeSymScoped(w, first, "local", vn, file, st.line, st.col, detail, null, scope_start, scope_end);
                    };
                }
                try scanLocalVars(a, m, w, first, seen, ws.body, file, scope_start, scope_end);
            },
            .try_stmt => {
                const ts = st.data.try_stmt;
                try scanLocalVars(a, m, w, first, seen, ts.body, file, scope_start, scope_end);
                for (ts.handlers) |h| try scanLocalVars(a, m, w, first, seen, h.body, file, scope_start, scope_end);
                if (ts.orelse_body) |eb| try scanLocalVars(a, m, w, first, seen, eb, file, scope_start, scope_end);
                if (ts.finally_body) |fb| try scanLocalVars(a, m, w, first, seen, fb, file, scope_start, scope_end);
            },
            else => {},
        }
    }
}

fn emitFunctionLocals(
    a: std.mem.Allocator,
    m: *mono.Monomorphizer,
    w: *Writer,
    first: *bool,
    fd: ast.FunctionDef,
    file: []const u8,
    start_line: usize,
    class_name: ?[]const u8,
) !void {
    const end_line = bodyEndLine(fd.body, start_line);
    var seen = std.StringHashMap(void).init(a);
    var spec_body: ?[]*Node = null;
    if (class_name) |cn| {
        for (m.methods.items) |mi| {
            if (!std.mem.eql(u8, mi.class_name, cn) or !std.mem.eql(u8, mi.method_name, fd.name)) continue;
            if (std.mem.indexOf(u8, mi.mangled_name, "__super_") != null) continue;
            for (mi.params) |p| {
                if (std.mem.startsWith(u8, p.name, "__zy") or seen.contains(p.name)) continue;
                try seen.put(p.name, {});
                const detail = try std.fmt.allocPrint(a, "{s}: {s}", .{ p.name, try pyAnnot(a, p.ty) });
                try writeSymScoped(w, first, "local", p.name, file, start_line, 1, detail, null, start_line, end_line);
            }
            spec_body = mi.body;
            break;
        }
    } else {
        for (m.instances.items) |inst| {
            if (!std.mem.eql(u8, inst.base_name, fd.name)) continue;
            for (inst.params) |p| {
                if (std.mem.startsWith(u8, p.name, "__zy") or seen.contains(p.name)) continue;
                try seen.put(p.name, {});
                const detail = try std.fmt.allocPrint(a, "{s}: {s}", .{ p.name, try pyAnnot(a, p.ty) });
                try writeSymScoped(w, first, "local", p.name, file, start_line, 1, detail, null, start_line, end_line);
            }
            spec_body = inst.body;
            break;
        }
    }
    if (spec_body == null) {
        for (fd.params) |p| {
            if (std.mem.startsWith(u8, p.name, "__zy") or seen.contains(p.name)) continue;
            try seen.put(p.name, {});
            const ty_str = if (p.type_annot) |an| an else if (class_name != null and std.mem.eql(u8, p.name, "self")) ast.displayName(class_name.?) else "Any";
            const detail = try std.fmt.allocPrint(a, "{s}: {s}", .{ p.name, ty_str });
            try writeSymScoped(w, first, "local", p.name, file, start_line, 1, detail, null, start_line, end_line);
        }
    }
    try scanLocalVars(a, m, w, first, &seen, spec_body orelse fd.body, file, start_line, end_line);
}

pub const StaticDiag = struct {
    file: []const u8,
    line: usize,
    col: usize,
    msg: []const u8,
};

fn staticTypeOf(m: *mono.Monomorphizer, n: *const Node) ?*const Type {
    if (n.type_id == 0 or n.type_id - 1 >= m.store.types.items.len) return null;
    return m.store.types.items[n.type_id - 1];
}

fn opAllowedStatic(op: ast.BinOp, l: *const Type, r: *const Type) bool {
    const lk = l.kind;
    const rk = r.kind;
    const num = struct {
        fn f(k: types.TypeKind) bool {
            return k == .int or k == .float or k == .bool;
        }
    }.f;
    const intish = struct {
        fn f(k: types.TypeKind) bool {
            return k == .int or k == .bool;
        }
    }.f;
    return switch (op) {
        .add => (num(lk) and num(rk)) or (lk == .string and rk == .string) or
            (lk == .bytes and (rk == .bytes or rk == .bytearray)) or
            (lk == .bytearray and (rk == .bytes or rk == .bytearray)) or
            (lk == .list and rk == .list) or (lk == .tuple and rk == .tuple),
        .sub => (num(lk) and num(rk)) or (lk == .set and rk == .set) or (lk == .dictview and (rk == .set or rk == .dictview)),
        .mul => (num(lk) and num(rk)) or
            ((lk == .string or lk == .bytes or lk == .bytearray or lk == .list or lk == .tuple) and intish(rk)) or
            (intish(lk) and (rk == .string or rk == .bytes or rk == .bytearray or rk == .list or rk == .tuple)),
        .div, .floordiv, .pow => num(lk) and num(rk),
        .mod => (num(lk) and num(rk)) or lk == .string or lk == .bytes,
        .bit_and, .bit_or, .bit_xor => (intish(lk) and intish(rk)) or
            (lk == .set and rk == .set) or (lk == .dictview and (rk == .set or rk == .dictview)) or
            (op == .bit_or and lk == .dict and rk == .dict),
        .bit_lshift, .bit_rshift => intish(lk) and intish(rk),
        else => true,
    };
}

fn scanStaticDiag(a: std.mem.Allocator, m: *mono.Monomorphizer, n: *Node) !?StaticDiag {
    if (n.kind == .try_stmt) return null;
    if (n.kind == .call and n.data.call.callee.kind == .identifier and
        std.mem.eql(u8, n.data.call.callee.data.identifier.name, "__zy_sys___zy_type_error") and
        n.data.call.args.len == 1 and n.data.call.args[0].kind == .string_literal)
    {
        const file = fileOf(n);
        if (ownFile(file)) {
            return .{ .file = file, .line = n.line, .col = n.col, .msg = n.data.call.args[0].data.string_literal.value };
        }
    }
    if (n.kind == .binary_op and n.target == null) {
        const b = n.data.binary_op;
        const file = fileOf(n);
        if (ownFile(file)) if (staticTypeOf(m, b.left)) |lt| if (staticTypeOf(m, b.right)) |rt| {
            const concrete = struct {
                fn f(k: types.TypeKind) bool {
                    return switch (k) {
                        .int, .float, .bool, .string, .bytes, .bytearray, .list, .dict, .set, .tuple, .none => true,
                        else => false,
                    };
                }
            }.f;
            if (concrete(lt.kind) and concrete(rt.kind) and !opAllowedStatic(b.op, lt, rt)) {
                const mo = @import("../mono/types_resolve/expr_operators.zig");
                const msg = try std.fmt.allocPrint(a, "unsupported operand type(s) for {s}: '{s}' and '{s}'", .{
                    mo.binOpSymbol(b.op),
                    mo.pyTypeName(@constCast(lt)),
                    mo.pyTypeName(@constCast(rt)),
                });
                return .{ .file = file, .line = n.line, .col = n.col, .msg = msg };
            }
        };
    }
    var found: ?StaticDiag = null;
    const C = struct {
        a: std.mem.Allocator,
        m: *mono.Monomorphizer,
        found: *?StaticDiag,
        fn go(c: *@This(), ch: *Node) void {
            if (c.found.* != null) return;
            c.found.* = scanStaticDiag(c.a, c.m, ch) catch null;
        }
    };
    var c = C{ .a = a, .m = m, .found = &found };
    ast.forEachChild(n, &c, C.go);
    return found;
}

/// Find the first definite built-in binary-op TypeError in the program's own
/// files (outside `try` blocks), for `zy check --symbols` / LSP diagnostics.
pub fn findStaticTypeError(a: std.mem.Allocator, prog: *Node, m: *mono.Monomorphizer) !?StaticDiag {
    for (prog.data.program.body) |st| {
        if (try scanStaticDiag(a, m, st)) |d| return d;
    }
    for (m.instances.items) |inst| {
        for (inst.body) |st| if (try scanStaticDiag(a, m, st)) |d| return d;
    }
    for (m.methods.items) |mi| {
        for (mi.body) |st| if (try scanStaticDiag(a, m, st)) |d| return d;
    }
    return null;
}

/// `{"ok":true,"symbols":[...]}`: functions, classes (and their members as
/// `Class.name`) and module variables of the program's own files.
pub fn dump(a: std.mem.Allocator, prog: *Node, m: *mono.Monomorphizer, w: *Writer) !void {
    try w.writeAll("{\"ok\":true,\"symbols\":[");
    var first = true;
    for (prog.data.program.body) |st| {
        const file = fileOf(st);
        if (!ownFile(file)) continue;
        switch (st.kind) {
            .function_def => {
                const fd = st.data.function_def;
                try writeSym(w, &first, "function", ast.displayName(fd.name), file, st.line, st.col, try funcDetail(a, m, fd, null), docOf(fd.body));
                try emitFunctionLocals(a, m, w, &first, fd, file, st.line, null);
            },
            .class_def => {
                const cd = st.data.class_def;
                const cname = ast.displayName(cd.name);
                var detail = std.ArrayList(u8).empty;
                try detail.print(a, "class {s}", .{cname});
                if (cd.bases.len > 0) {
                    try detail.append(a, '(');
                    for (cd.bases, 0..) |bn, i| {
                        if (i > 0) try detail.appendSlice(a, ", ");
                        try detail.appendSlice(a, ast.displayName(bn));
                    }
                    try detail.append(a, ')');
                }
                try writeSym(w, &first, "class", cname, file, st.line, st.col, detail.items, docOf(cd.methods));
                if (m.class_fields.get(cd.name)) |fm| {
                    var it = fm.iterator();
                    while (it.next()) |e| {
                        if (std.mem.startsWith(u8, e.key_ptr.*, "__zy")) continue;
                        const full = try std.fmt.allocPrint(a, "{s}.{s}", .{ cname, e.key_ptr.* });
                        try writeSym(w, &first, "field", full, file, st.line, st.col, try std.fmt.allocPrint(a, "{s}: {s}", .{ e.key_ptr.*, try pyAnnot(a, e.value_ptr.*) }), null);
                    }
                }
                for (cd.methods) |mn| {
                    if (mn.kind != .function_def) continue;
                    const fd = mn.data.function_def;
                    const full = try std.fmt.allocPrint(a, "{s}.{s}", .{ cname, fd.name });
                    const mf = fileOf(mn);
                    try writeSym(w, &first, "method", full, mf, mn.line, mn.col, try funcDetail(a, m, fd, cd.name), docOf(fd.body));
                    try emitFunctionLocals(a, m, w, &first, fd, mf, mn.line, cd.name);
                }
            },
            .assign => {
                const asn = st.data.assign;
                if (asn.target_node != null or asn.target.len == 0) continue;
                const ty: ?*Type = if (m.module_scope) |ms| (if (ms.vars.get(asn.target)) |vi| vi.ty else null) else null;
                const name = ast.displayName(asn.target);
                const detail = if (ty) |t| try std.fmt.allocPrint(a, "{s}: {s}", .{ name, try pyAnnot(a, t) }) else name;
                try writeSym(w, &first, "variable", name, file, st.line, st.col, detail, null);
            },
            else => {},
        }
    }
    try w.writeAll("]}\n");
}

/// `zy doc`: the program's API in Markdown: each function and class with its
/// signature (the inferred types) and its docstring.
pub fn markdown(a: std.mem.Allocator, prog: *Node, m: *mono.Monomorphizer, title: []const u8, w: *Writer) !void {
    try w.print("# {s}\n\n", .{title});
    // The module docstring.
    for (prog.data.program.body) |st| {
        if (st.file != 0) continue;
        if (st.kind == .expr_stmt and st.data.expr_stmt.expr.kind == .string_literal) try w.print("{s}\n\n", .{std.mem.trim(u8, st.data.expr_stmt.expr.data.string_literal.value, " \n")});
        break;
    }
    for (prog.data.program.body) |st| {
        if (st.file != 0) continue;
        switch (st.kind) {
            .function_def => {
                const fd = st.data.function_def;
                if (std.mem.startsWith(u8, ast.displayName(fd.name), "_")) continue;
                try w.print("## `{s}`\n\n```python\n{s}\n```\n\n", .{ ast.displayName(fd.name), try funcDetail(a, m, fd, null) });
                if (docOf(fd.body)) |d| try w.print("{s}\n\n", .{std.mem.trim(u8, d, " \n")});
            },
            .class_def => {
                const cd = st.data.class_def;
                const cname = ast.displayName(cd.name);
                if (std.mem.startsWith(u8, cname, "_")) continue;
                try w.print("## class `{s}`\n\n", .{cname});
                if (docOf(cd.class_attrs)) |d| try w.print("{s}\n\n", .{std.mem.trim(u8, d, " \n")});
                if (m.class_fields.get(cd.name)) |fm| {
                    var it = fm.iterator();
                    var any = false;
                    while (it.next()) |e| {
                        if (std.mem.startsWith(u8, e.key_ptr.*, "_")) continue;
                        if (!any) try w.writeAll("Attributes:\n\n");
                        any = true;
                        try w.print("- `{s}: {s}`\n", .{ e.key_ptr.*, try pyAnnot(a, e.value_ptr.*) });
                    }
                    if (any) try w.writeAll("\n");
                }
                for (cd.methods) |mn| {
                    if (mn.kind != .function_def) continue;
                    const fd = mn.data.function_def;
                    if (std.mem.startsWith(u8, fd.name, "_") and !std.mem.eql(u8, fd.name, "__init__")) continue;
                    try w.print("### `{s}.{s}`\n\n```python\n{s}\n```\n\n", .{ cname, fd.name, try funcDetail(a, m, fd, cd.name) });
                    if (docOf(fd.body)) |d| try w.print("{s}\n\n", .{std.mem.trim(u8, d, " \n")});
                }
            },
            else => {},
        }
    }
}
