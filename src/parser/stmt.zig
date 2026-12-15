// Statement parsing for the recursive-descent parser: the top-level program /
// block drivers, statement dispatch, control flow (if/while/for/try/with/raise),
// simple statements (assignment forms, aug-assign, annotated assign), imports,
// global/nonlocal/del/assert/pass/break/continue, and function/class
// definitions with decorators and parameter lists. Extracted from parser/mod.zig
// as part of the Fase 0 (0.4) reorganization. These are free functions over
// `*Parser`; the struct in mod.zig keeps thin delegating methods so existing
// `self.parseXxx(...)` call sites (here and in the sibling files) keep working.
const std = @import("std");
const ast = @import("../ast.zig");

const Node = ast.Node;
const lexer = @import("../lexer.zig");
const TokenKind = lexer.TokenKind;
const Token = lexer.Token;
const dataclass = @import("dataclass.zig");
const parser = @import("mod.zig");
const Parser = parser.Parser;
const ParseError = parser.ParseError;
const augOpFor = parser.augOpFor;

fn syncToNextStmt(self: *Parser, start_pos: usize) void {
    if (self.pos == start_pos and !self.check(.eof)) _ = self.advance();
    while (!self.check(.eof) and !self.check(.newline) and !self.check(.dedent)) {
        _ = self.advance();
    }
    self.skipNewlines();
}

fn recordError(self: *Parser) void {
    if (self.errors.items.len >= 32) return;
    const msg = self.err_msg orelse "syntax error";
    const ln = self.err_line;
    const cl = self.err_col;
    // Avoid duplicate error on the exact same line.
    if (self.errors.items.len > 0 and self.errors.items[self.errors.items.len - 1].line == ln) return;
    self.errors.append(self.allocator, .{ .msg = msg, .line = ln, .col = cl }) catch {};
}

pub fn parseProgram(self: *Parser) ParseError!*Node {
    var body = std.ArrayList(*Node).empty;
    self.skipNewlines();
    while (!self.check(.eof)) {
        const mark = self.queued.items.len;
        const start_pos = self.pos;
        const stmt = self.parseStatement() catch |e| {
            if (!self.recover or e == ParseError.OutOfMemory) return e;
            recordError(self);
            self.queued.shrinkRetainingCapacity(mark);
            syncToNextStmt(self, start_pos);
            continue;
        };
        try flushNested(self, &body, 0);
        try takeQueued(self, &body, mark, stmt);
        self.skipNewlines();
    }
    if (self.recover and self.errors.items.len > 0) {
        self.err_msg = self.errors.items[0].msg;
        self.err_line = self.errors.items[0].line;
        self.err_col = self.errors.items[0].col;
        return ParseError.UnexpectedToken;
    }
    const slice = try body.toOwnedSlice(self.allocator);
    try cleanBodyDoc(self, slice);
    const prog = try self.newNode(.program, .{ .program = .{ .body = slice } }, 1, 1);
    try moduleValueAliases(self, slice);
    if (self.nested_names.items.len > 0) {
        const R = struct {
            p: *Parser,
            fn walk(r: @This(), n: *Node) void {
                ast.forEachChild(n, r, walk);
                if (n.kind != .member or n.data.member.target.kind != .identifier) return;
                const t = n.data.member.target.data.identifier.name;
                const name = n.data.member.name;
                for (r.p.nested_names.items) |e| {
                    // `Outer.Inner.__qualname__`
                    if (std.mem.eql(u8, t, e[2]) and std.mem.eql(u8, name, "__qualname__")) {
                        n.kind = .string_literal;
                        n.data = .{ .string_literal = .{ .value = e[3] } };
                        return;
                    }
                    if (std.mem.eql(u8, t, e[0]) and std.mem.eql(u8, name, e[1])) {
                        n.kind = .identifier;
                        n.data = .{ .identifier = .{ .name = e[2] } };
                        return;
                    }
                }
            }
        };
        ast.forEachChild(prog, R{ .p = self }, R.walk);
    }
    return prog;
}

/// `m = math` at module level, with `import math` and `m` never assigned
/// again: `import math as m`.
fn moduleValueAliases(self: *Parser, body: []*Node) ParseError!void {
    var mods = std.StringHashMap([]const u8).init(self.allocator);
    var assigns = std.StringHashMap(usize).init(self.allocator);
    const C = struct {
        fn walk(m: *std.StringHashMap(usize), n: *Node) void {
            if (n.kind == .assign and n.data.assign.target_node == null) {
                const e = m.getOrPut(n.data.assign.target) catch return;
                e.value_ptr.* = if (e.found_existing) e.value_ptr.* + 1 else 1;
            }
            ast.forEachChild(n, m, walk);
        }
    };
    for (body) |st| C.walk(&assigns, st);
    for (body) |st| {
        if (st.kind == .import_stmt and !st.data.import_stmt.is_from) {
            const im = st.data.import_stmt;
            if (im.alias) |al| try mods.put(al, im.module) else if (std.mem.indexOfScalar(u8, im.module, '.') == null) try mods.put(im.module, im.module);
            continue;
        }
        if (st.kind != .assign or st.data.assign.target_node != null or st.data.assign.type_annot != null) continue;
        const v = st.data.assign.value;
        if (v.kind != .identifier) continue;
        const module = mods.get(v.data.identifier.name) orelse continue;
        if ((assigns.get(st.data.assign.target) orelse 0) != 1) continue;
        const target = st.data.assign.target;
        st.kind = .import_stmt;
        st.data = .{ .import_stmt = .{ .module = module, .alias = target } };
    }
}

/// The classes nested in the class bodies of the last statement: before it.
/// `base`: how many were pending when the block began (those belong to an
/// enclosing class body, whose statement is the one they go before).
fn flushNested(self: *Parser, body: *std.ArrayList(*Node), base: usize) ParseError!void {
    if (self.nested_before.items.len <= base) return;
    try body.appendSlice(self.allocator, self.nested_before.items[base..]);
    self.nested_before.shrinkRetainingCapacity(base);
}

/// A docstring as CPython 3.13+ keeps it (`_PyCompile_CleanDoc`): tabs
/// expanded, the first line without its leading spaces, the indentation
/// the following non-blank lines share removed from each of them.
fn cleanDoc(self: *Parser, doc0: []const u8) ParseError![]const u8 {
    // (Tabs to the next multiple of 8, as `str.expandtabs()`.)
    var exp = std.ArrayList(u8).empty;
    var col: usize = 0;
    for (doc0) |ch| {
        if (ch == '\t') {
            const n = 8 - col % 8;
            try exp.appendNTimes(self.allocator, ' ', n);
            col += n;
        } else {
            try exp.append(self.allocator, ch);
            col = if (ch == '\n' or ch == '\r') 0 else col + 1;
        }
    }
    const doc = exp.items;
    var margin: usize = std.math.maxInt(usize);
    var p: usize = std.mem.indexOfScalar(u8, doc, '\n') orelse doc.len;
    if (p < doc.len) p += 1;
    while (p < doc.len) {
        const st = p;
        while (p < doc.len and doc[p] == ' ') p += 1;
        if (p < doc.len and doc[p] != '\n') margin = @min(margin, p - st);
        while (p < doc.len and doc[p] != '\n') p += 1;
        if (p < doc.len) p += 1;
    }
    if (margin == std.math.maxInt(usize)) margin = 0;
    var out = std.ArrayList(u8).empty;
    var q: usize = 0;
    while (q < doc.len and doc[q] == ' ') q += 1;
    while (q < doc.len and doc[q] != '\n') : (q += 1) try out.append(self.allocator, doc[q]);
    while (q < doc.len) {
        // (`q` at the newline that ends the previous line.)
        try out.append(self.allocator, '\n');
        q += 1;
        var k: usize = 0;
        while (k < margin and q < doc.len and doc[q] == ' ') : (k += 1) q += 1;
        while (q < doc.len and doc[q] != '\n') : (q += 1) try out.append(self.allocator, doc[q]);
    }
    return out.items;
}

/// The docstring of a body (its first statement a text): cleaned.
fn cleanBodyDoc(self: *Parser, body: []*Node) ParseError!void {
    if (body.len == 0) return;
    const st = body[0];
    if (st.kind != .expr_stmt or st.data.expr_stmt.expr.kind != .string_literal) return;
    const lit = &st.data.expr_stmt.expr.data.string_literal;
    if (lit.is_bytes) return;
    lit.value = try cleanDoc(self, lit.value);
}

pub fn parseBlock(self: *Parser) ParseError![]*Node {
    const body = try parseBlockRaw(self);
    try cleanBodyDoc(self, body);
    return body;
}

fn parseBlockRaw(self: *Parser) ParseError![]*Node {
    var body = std.ArrayList(*Node).empty;
    // El cuerpo en la misma línea: `if x: y = 1; z = 2`.
    if (!self.check(.newline) and !self.check(.eof)) {
        const mark = self.queued.items.len;
        const stmt = try self.parseStatement();
        try takeQueued(self, &body, mark, stmt);
        _ = self.match(.newline);
        return body.toOwnedSlice(self.allocator);
    }
    _ = try self.expect(.newline, "expected newline before block");
    self.skipNewlines();
    _ = try self.expect(.indent, "expected indented block");
    self.skipNewlines();
    const nested_base = self.nested_before.items.len;
    while (!self.check(.dedent) and !self.check(.eof)) {
        const mark = self.queued.items.len;
        const start_pos = self.pos;
        const stmt = self.parseStatement() catch |e| {
            if (!self.recover or e == ParseError.OutOfMemory) return e;
            recordError(self);
            self.queued.shrinkRetainingCapacity(mark);
            syncToNextStmt(self, start_pos);
            continue;
        };
        try flushNested(self, &body, nested_base);
        try takeQueued(self, &body, mark, stmt);
        self.skipNewlines();
    }
    _ = self.match(.dedent);
    return body.toOwnedSlice(self.allocator);
}

/// Salta el `async` de `async def` / `async for` / `async with`; dice si lo
/// había delante de un `def`.
fn skipAsync(self: *Parser) bool {
    if (self.check(.identifier) and std.mem.eql(u8, self.peekAt(0).lexeme, "async")) {
        const k = self.peekAt(1).kind;
        if (k == .kw_def or k == .kw_for or k == .kw_with) {
            _ = self.advance();
            return k == .kw_def;
        }
    }
    return false;
}

/// `stmt` y detrás las sentencias que vinieron con ella en la misma línea
/// (encoladas desde `mark`).
pub fn takeQueued(self: *Parser, body: *std.ArrayList(*Node), mark: usize, stmt: *Node) ParseError!void {
    try body.append(self.allocator, stmt);
    try body.appendSlice(self.allocator, self.queued.items[mark..]);
    self.queued.shrinkRetainingCapacity(mark);
}

/// Una sentencia; las que la siguen tras `;` en la misma línea quedan en
/// `self.queued`, en orden.
pub fn parseStatement(self: *Parser) ParseError!*Node {
    var first = try parseStatementOne(self);
    // `P = namedtuple("P", "x y")`: la clase que Python crea.
    if (try dataclass.namedTupleFromAssign(self, first)) |cls| first = cls;
    while (self.match(.semicolon)) {
        if (self.check(.newline) or self.check(.eof) or self.check(.dedent)) break;
        const mark = self.queued.items.len;
        const next = try parseStatementOne(self);
        try self.queued.insert(self.allocator, mark, next);
    }
    return first;
}

fn parseStatementOne(self: *Parser) ParseError!*Node {
    // `async def` / `async for` / `async with`: una corrutina se ejecuta como
    // una función más dentro de su tarea (las tareas son fibras del runtime,
    // ver rt_async.zig); `async def` solo marca la función (`is_async`).
    const async_for = self.check(.identifier) and std.mem.eql(u8, self.peekAt(0).lexeme, "async") and self.peekAt(1).kind == .kw_for;
    const is_async = skipAsync(self);
    if (async_for) {
        const f = try self.parseFor();
        f.data.for_stmt.is_async = true;
        return f;
    }
    // Decorator stack preceding a `def` or `class`.
    if (self.check(.at_decorator)) {
        const decs = try self.parseDecorators();
        const dec_async = skipAsync(self);
        if (self.check(.kw_def)) {
            const f = try self.parseFunctionDefWith(decs);
            f.data.function_def.is_async = dec_async;
            return f;
        }
        // `@par(...)` sobre un `for` (la sintaxis de Codon): es
        // `for v in par(iterable, ...)`, la forma que sí es Python.
        if (self.check(.kw_for) and decs.len == 1) {
            const f = try self.parseFor();
            const d = decs[0];
            const is_par = (d.kind == .identifier and std.mem.eql(u8, d.data.identifier.name, "par")) or
                (d.kind == .call and d.data.call.callee.kind == .identifier and std.mem.eql(u8, d.data.call.callee.data.identifier.name, "par"));
            // `@simd`: `for v in simd(iterable)`.
            if (d.kind == .identifier and std.mem.eql(u8, d.data.identifier.name, "simd")) {
                const args = try self.allocator.alloc(*Node, 1);
                args[0] = f.data.for_stmt.iter;
                f.data.for_stmt.iter = try self.newNode(.call, .{ .call = .{ .callee = d, .args = args, .kwargs = &.{} } }, d.line, d.col);
                return f;
            }
            if (!is_par) return self.fail("only '@par' or '@simd' can decorate a 'for' loop", ParseError.UnexpectedToken);
            const old_args: []*Node = if (d.kind == .call) d.data.call.args else &.{};
            const args = try self.allocator.alloc(*Node, old_args.len + 1);
            args[0] = f.data.for_stmt.iter;
            @memcpy(args[1..], old_args);
            const callee = if (d.kind == .call) d.data.call.callee else d;
            const kws: []ast.KwArg = if (d.kind == .call) d.data.call.kwargs else &.{};
            f.data.for_stmt.iter = try self.newNode(.call, .{ .call = .{ .callee = callee, .args = args, .kwargs = kws } }, d.line, d.col);
            return f;
        }
        return switch (self.peekKind()) {
            .kw_class => self.parseClassWith(decs),
            else => self.fail("expected 'def' or 'class' after decorator", ParseError.UnexpectedToken),
        };
    }
    if (is_async and self.check(.kw_def)) {
        const f = try self.parseFunctionDef();
        f.data.function_def.is_async = true;
        return f;
    }
    // `type Alias[T] = <type>` (PEP 695): a type alias. Types are inferred,
    // so it only names a type for annotations: nothing runs.
    if (self.check(.identifier) and std.mem.eql(u8, self.peekAt(0).lexeme, "type") and
        self.peekAt(1).kind == .identifier and (self.peekAt(2).kind == .assign or self.peekAt(2).kind == .lbracket))
    {
        const t = self.advance();
        const name_tok = self.advance();
        const tparams = skipTypeParams(self);
        _ = try self.expect(.assign, "expected '=' in type alias");
        // The value's text, for `Alias.__value__` (a type alias is also a
        // value: `Alias.__name__`).
        var text = std.ArrayList(u8).empty;
        const start = self.pos;
        _ = try self.parseExpression();
        var prev: []const u8 = "";
        for (self.tokens[start..self.pos]) |tk| {
            const lx = tk.lexeme;
            const tight_before = std.mem.eql(u8, lx, "]") or std.mem.eql(u8, lx, ",") or std.mem.eql(u8, lx, ")") or
                std.mem.eql(u8, lx, ".") or std.mem.eql(u8, lx, "[") or std.mem.eql(u8, lx, "(");
            const tight_after = std.mem.eql(u8, prev, "[") or std.mem.eql(u8, prev, "(") or std.mem.eql(u8, prev, ".");
            if (text.items.len > 0 and !tight_before and !tight_after) try text.append(self.allocator, ' ');
            try text.appendSlice(self.allocator, lx);
            prev = lx;
        }
        const callee = try self.newNode(.identifier, .{ .identifier = .{ .name = "__zy_TypeAliasType" } }, t.line, t.col);
        const args = try self.allocator.alloc(*ast.Node, 3);
        args[0] = try self.newNode(.string_literal, .{ .string_literal = .{ .value = name_tok.lexeme } }, t.line, t.col);
        args[1] = try self.newNode(.string_literal, .{ .string_literal = .{ .value = text.items } }, t.line, t.col);
        // (Its type parameters' names, for `Alias.__type_params__`.)
        const pnames = try self.allocator.alloc(*ast.Node, tparams.len);
        for (tparams, 0..) |pn, k| pnames[k] = try self.newNode(.string_literal, .{ .string_literal = .{ .value = pn } }, t.line, t.col);
        args[2] = try self.newNode(.list, .{ .list = .{ .elements = pnames } }, t.line, t.col);
        const call = try self.newNode(.call, .{ .call = .{ .callee = callee, .args = args } }, t.line, t.col);
        return self.newNode(.assign, .{ .assign = .{ .target = name_tok.lexeme, .value = call } }, t.line, t.col);
    }

    return switch (self.peekKind()) {
        .kw_def => self.parseFunctionDef(),
        .kw_class => self.parseClass(),
        .kw_if => self.parseIf(),
        .kw_while => self.parseWhile(),
        .kw_for => self.parseFor(),
        .kw_return => self.parseReturn(),
        .kw_import => self.parseImport(),
        .kw_from => self.parseFromImport(),
        .kw_try => self.parseTry(),
        .kw_raise => self.parseRaise(),
        .kw_pass => blk: {
            const t = self.advance();
            break :blk self.newNode(.pass_stmt, .{ .pass_stmt = {} }, t.line, t.col);
        },
        .kw_break => blk: {
            const t = self.advance();
            break :blk self.newNode(.break_stmt, .{ .break_stmt = {} }, t.line, t.col);
        },
        .kw_continue => blk: {
            const t = self.advance();
            break :blk self.newNode(.continue_stmt, .{ .continue_stmt = {} }, t.line, t.col);
        },
        .kw_assert => self.parseAssert(),
        .kw_with => self.parseWith(),
        .kw_global => self.parseGlobal(),
        .kw_nonlocal => self.parseNonlocal(),
        .kw_del => self.parseDel(),
        .identifier => if (self.looksLikeMatchStatement())
            self.parseMatch()
        else
            self.parseSimpleStatement(),
        else => self.parseSimpleStatement(),
    };
}

/// Soft-keyword detection for `match`. Returns true only when the current token
/// is the identifier `match` used as a statement head (`match <expr>:` on its
/// own line), never when `match` is an ordinary identifier (e.g. `match = 5`,
/// `match(x)`, `match.foo`, `match[i]`, `match += 1`).
pub fn looksLikeMatchStatement(self: *Parser) bool {
    if (!std.mem.eql(u8, self.peek().lexeme, "match")) return false;
    const next = self.peekAt(1).kind;
    return switch (next) {
        // Anything that makes `match` a plain expression/assignment target.
        .assign, .lparen, .lbracket, .dot, .colon, .newline, .eof, .comma, .rparen, .rbracket => false,
        .plus_assign, .minus_assign, .star_assign, .slash_assign, .slashslash_assign, .percent_assign, .starstar_assign, .ampersand_assign, .pipe_assign, .caret_assign, .lshift_assign, .rshift_assign, .at_assign => false,
        // Binary operators after `match` -> `match` is an operand, not a keyword.
        .plus, .minus, .star, .slash, .percent, .eq, .neq, .lt, .gt, .le, .ge, .kw_and, .kw_or, .walrus => false,
        else => true,
    };
}

/// Parse `with expr [as name] [, expr [as name]]*: body`.
pub fn parseWith(self: *Parser) ParseError!*Node {
    const w_tok = self.advance(); // with
    var items = std.ArrayList(ast.WithItem).empty;
    // `with cm() as (a, b):`, `with cm() as obj.attr:`: el valor va a un
    // temporal y se reparte al principio del cuerpo, como en un `for`.
    var pre = std.ArrayList(*Node).empty;
    // `with (A() as a, B() as b):`: the managers in parentheses (the closing
    // one followed by the colon).
    const grouped = blk: {
        if (!self.check(.lparen)) break :blk false;
        var depth: usize = 0;
        var off: usize = 0;
        while (self.pos + off < self.tokens.len) : (off += 1) {
            switch (self.peekAt(off).kind) {
                .lparen, .lbracket, .lbrace => depth += 1,
                .rparen, .rbracket, .rbrace => {
                    depth -= 1;
                    if (depth == 0) break :blk self.peekAt(off + 1).kind == .colon;
                },
                .eof => break :blk false,
                else => {},
            }
        }
        break :blk false;
    };
    if (grouped) _ = self.advance();
    while (true) {
        if (grouped and self.check(.rparen)) break;
        const expr = try self.parseExpression();
        var var_name: ?[]const u8 = null;
        if (self.match(.kw_as)) {
            if (self.check(.identifier) and self.peekAt(1).kind != .dot and self.peekAt(1).kind != .lbracket and self.peekAt(1).kind != .lparen) {
                var_name = self.advance().lexeme;
            } else {
                const tgt = try parseForTargetItem(self);
                const tmp = try std.fmt.allocPrint(self.allocator, "__with_tgt{d}_{d}", .{ expr.line, expr.col });
                var_name = tmp;
                var depth: usize = 0;
                const one = try self.allocator.alloc(ForTarget, 1);
                one[0] = tgt;
                if (tgt.group) |g| {
                    try lowerForTargets(self, g, tmp, w_tok.line, w_tok.col, &depth, &pre);
                    try forNodeAssigns(self, g, w_tok.line, w_tok.col, &pre);
                } else if (tgt.node) |n| {
                    const v = try self.newNode(.identifier, .{ .identifier = .{ .name = tmp } }, w_tok.line, w_tok.col);
                    try pre.append(self.allocator, try self.newNode(.assign, .{ .assign = .{ .target = "", .value = v, .target_node = n } }, w_tok.line, w_tok.col));
                }
            }
        }
        try items.append(self.allocator, .{ .expr = expr, .var_name = var_name });
        if (!self.match(.comma)) break;
    }
    if (grouped) _ = try self.expect(.rparen, "expected ')'");
    _ = try self.expect(.colon, "expected ':' after with clause");
    const body0 = try self.parseBlock();
    const body = if (pre.items.len == 0) body0 else try std.mem.concat(self.allocator, *Node, &.{ pre.items, body0 });
    return self.newNode(.with_stmt, .{ .with_stmt = .{
        .items = try items.toOwnedSlice(self.allocator),
        .body = body,
    } }, w_tok.line, w_tok.col);
}

/// Python's private names: inside `class C`, an attribute or method named
/// `__x` (not `__x__`) is `_C__x`.
fn manglePrivate(a: std.mem.Allocator, class_name: []const u8, nodes: []*Node, idents: bool) void {
    var stripped = class_name;
    while (stripped.len > 0 and stripped[0] == '_') stripped = stripped[1..];
    if (stripped.len == 0) return;
    const V = struct {
        a: std.mem.Allocator,
        cls: []const u8,
        /// The names the class body reads (`f = property(__get_f)`), as
        /// CPython's compiler mangles every name in it.
        idents: bool,
        fn private(n: []const u8) bool {
            // (`__zy...` are the compiler's own names.)
            return n.len > 2 and std.mem.startsWith(u8, n, "__") and !std.mem.endsWith(u8, n, "__") and !std.mem.startsWith(u8, n, "__zy");
        }
        fn mangled(v: @This(), n: []const u8) []const u8 {
            return std.fmt.allocPrint(v.a, "_{s}{s}", .{ v.cls, n }) catch n;
        }
        fn visit(v: @This(), x: *Node) void {
            switch (x.kind) {
                .member => if (private(x.data.member.name)) {
                    x.data.member.name = v.mangled(x.data.member.name);
                },
                .function_def => if (private(x.data.function_def.name)) {
                    x.data.function_def.name = v.mangled(x.data.function_def.name);
                },
                .identifier => if (v.idents and private(x.data.identifier.name)) {
                    x.data.identifier.name = v.mangled(x.data.identifier.name);
                },
                // (A lambda's parameters are not mangled here: neither are
                // its body's names; its attributes are.)
                .lambda_expr => if (v.idents) {
                    var w = v;
                    w.idents = false;
                    ast.forEachChild(x, w, visit);
                    return;
                },
                // A nested class mangles with its own name.
                .class_def => return,
                else => {},
            }
            ast.forEachChild(x, v, visit);
        }
    };
    const v = V{ .a = a, .cls = stripped, .idents = idents };
    for (nodes) |n| {
        // `__count = 0` in the class body: a class variable.
        if (n.kind == .assign and n.data.assign.target_node == null and V.private(n.data.assign.target))
            n.data.assign.target = v.mangled(n.data.assign.target);
        V.visit(v, n);
    }
}

pub fn parseGlobal(self: *Parser) ParseError!*Node {
    const t = self.advance(); // global
    var names = std.ArrayList([]const u8).empty;
    while (self.check(.identifier)) {
        try names.append(self.allocator, self.advance().lexeme);
        if (!self.match(.comma)) break;
    }
    return self.newNode(.global_stmt, .{ .global_stmt = .{ .names = try names.toOwnedSlice(self.allocator) } }, t.line, t.col);
}

pub fn parseNonlocal(self: *Parser) ParseError!*Node {
    const t = self.advance(); // nonlocal
    var names = std.ArrayList([]const u8).empty;
    while (self.check(.identifier)) {
        try names.append(self.allocator, self.advance().lexeme);
        if (!self.match(.comma)) break;
    }
    return self.newNode(.nonlocal_stmt, .{ .nonlocal_stmt = .{ .names = try names.toOwnedSlice(self.allocator) } }, t.line, t.col);
}

pub fn parseDel(self: *Parser) ParseError!*Node {
    const t = self.advance(); // del
    const target = try self.parseExpression();
    // `del a, b, c`: un `del` por destino, en orden.
    while (self.match(.comma)) {
        if (self.check(.newline) or self.check(.eof) or self.check(.semicolon)) break;
        const more = try self.parseExpression();
        try self.queued.append(self.allocator, try self.newNode(.del_stmt, .{ .del_stmt = .{ .target = more } }, t.line, t.col));
    }
    return self.newNode(.del_stmt, .{ .del_stmt = .{ .target = target } }, t.line, t.col);
}

pub fn parseAssert(self: *Parser) ParseError!*Node {
    const t = self.advance(); // assert
    const cond = try self.parseExpression();
    var msg: ?*Node = null;
    if (self.match(.comma)) {
        msg = try self.parseExpression();
    }
    return self.newNode(.assert_stmt, .{ .assert_stmt = .{ .cond = cond, .msg = msg } }, t.line, t.col);
}

pub fn parseFromImport(self: *Parser) ParseError!*Node {
    const t = self.advance(); // from
    // Import relativo: `from . import x`, `from ..pkg import y`. Los puntos
    // van delante del nombre en el texto del módulo; el enlazador los
    // resuelve contra el paquete del módulo que importa.
    var dots: usize = 0;
    while (true) {
        if (self.match(.dot)) {
            dots += 1;
        } else if (self.match(.ellipsis)) {
            dots += 3;
        } else break;
    }
    const mod = if (dots > 0) blk: {
        var buf = std.ArrayList(u8).empty;
        for (0..dots) |_| try buf.append(self.allocator, '.');
        if (self.check(.identifier)) try buf.appendSlice(self.allocator, try parseDottedName(self));
        break :blk try buf.toOwnedSlice(self.allocator);
    } else try parseDottedName(self);
    _ = try self.expect(.kw_import, "expected 'import' in from-import");
    var names = std.ArrayList(ast.ImportName).empty;
    var star = false;
    if (self.match(.star)) {
        star = true;
    } else {
        // Optional parenthesized list: `from m import (a, b)`.
        const paren = self.match(.lparen);
        while (self.check(.identifier)) {
            const nm = self.advance();
            var alias: ?[]const u8 = null;
            if (self.match(.kw_as)) {
                const al = try self.expect(.identifier, "expected name after 'as'");
                alias = al.lexeme;
            }
            try names.append(self.allocator, .{ .name = nm.lexeme, .alias = alias });
            if (alias != null and std.mem.eql(u8, nm.lexeme, "namedtuple")) self.nt_alias = alias;
            if (!self.match(.comma)) break;
        }
        if (paren) _ = self.match(.rparen);
        if (names.items.len == 0) {
            self.err_msg = "expected a name to import";
            self.err_line = t.line;
            self.err_col = t.col;
            return ParseError.UnexpectedToken;
        }
    }
    return self.newNode(.import_stmt, .{ .import_stmt = .{
        .module = mod,
        .names = try names.toOwnedSlice(self.allocator),
        .is_from = true,
        .star = star,
    } }, t.line, t.col);
}

/// `a`, or `a.b.c` for a module inside packages.
fn parseDottedName(self: *Parser) ParseError![]const u8 {
    const first = try self.expect(.identifier, "expected module name");
    var buf = std.ArrayList(u8).empty;
    try buf.appendSlice(self.allocator, first.lexeme);
    while (self.check(.dot)) {
        _ = self.advance();
        const part = try self.expect(.identifier, "expected name after '.' in module path");
        try buf.append(self.allocator, '.');
        try buf.appendSlice(self.allocator, part.lexeme);
    }
    return buf.toOwnedSlice(self.allocator);
}

/// Tras `first` viene una coma: o es un desempaquetado con destinos
/// cualesquiera (`self.x, a[i] = v`), o una tupla suelta como sentencia
/// (`f(), g()`). Los destinos que no son un nombre se desempaquetan a un
/// temporal y `desugar` añade la asignación de cada uno.
fn parseGeneralUnpack(self: *Parser, first: *Node) ParseError!?*Node {
    var items = std.ArrayList(*Node).empty;
    // `(a, b) = v` / `[a, b] = v`: the parenthesised targets.
    const bracketed = (first.kind == .tuple or first.kind == .list) and self.check(.assign);
    if (bracketed) {
        const els = if (first.kind == .tuple) first.data.tuple.elements else first.data.list.elements;
        for (els) |e| try items.append(self.allocator, e);
    } else try items.append(self.allocator, first);
    while (!bracketed and self.match(.comma)) {
        if (self.check(.assign) or self.check(.newline) or self.check(.eof)) break;
        // `(p, q), *r = ...`: a starred target.
        if (self.check(.star)) {
            const st = self.advance();
            const v = try self.parseExpression();
            try items.append(self.allocator, try self.newNode(.star_expr, .{ .star_expr = .{ .value = v } }, st.line, st.col));
            continue;
        }
        try items.append(self.allocator, try self.parseExpression());
    }
    if (!self.check(.assign)) {
        const tup = try self.newNode(.tuple, .{ .tuple = .{ .elements = try items.toOwnedSlice(self.allocator) } }, first.line, first.col);
        return try self.newNode(.expr_stmt, .{ .expr_stmt = .{ .expr = tup } }, first.line, first.col);
    }
    const eq = self.advance();
    const value = try @import("pattern.zig").chainedUnpackValue(self, try self.parseExprList());
    const n = items.items.len;
    const names = try self.allocator.alloc([]const u8, n);
    const nodes = try self.allocator.alloc(?*Node, n);
    var star_index: ?usize = null;
    // With a target that is no plain name (`cur.next, prev, cur = ...`), every
    // target goes through a temporary and they are assigned left to right, as
    // Python does: `cur.next` is that of the `cur` before `cur` is rebound.
    const complex = for (items.items) |it| {
        const t = if (it.kind == .star_expr) it.data.star_expr.value else it;
        if (t.kind != .identifier) break true;
    } else false;
    for (items.items, 0..) |it, i| {
        var t = it;
        if (t.kind == .star_expr) {
            star_index = i;
            t = t.data.star_expr.value;
        }
        if (t.kind == .identifier and complex) {
            names[i] = try std.fmt.allocPrint(self.allocator, "__tu{d}_{d}_{d}", .{ eq.line, eq.col, i });
            nodes[i] = t;
        } else if (t.kind == .identifier) {
            names[i] = t.data.identifier.name;
            nodes[i] = null;
        } else if (t.kind == .member or t.kind == .index or t.kind == .slice or t.kind == .tuple or t.kind == .list) {
            // A nested target (`(a, b), c = ...`) is unpacked from the
            // temporary afterwards (desugar.expandUnpacks).
            names[i] = try std.fmt.allocPrint(self.allocator, "__tu{d}_{d}_{d}", .{ eq.line, eq.col, i });
            nodes[i] = t;
        } else {
            return self.fail("cannot assign to this expression in a tuple unpack", ParseError.InvalidAssignTarget);
        }
    }
    return try self.newNode(.tuple_unpack, .{ .tuple_unpack = .{
        .targets = names,
        .value = value,
        .star_index = star_index,
        .target_nodes = nodes,
    } }, first.line, first.col);
}

pub fn parseSimpleStatement(self: *Parser) ParseError!*Node {
    // Tuple unpacking: `a, b = expr` or `a, *rest = expr`
    // Detect: identifier (or star identifier) followed by comma, eventually `=`.
    if (self.isTupleUnpackTarget()) {
        return self.parseTupleUnpack();
    }

    // Annotated assignment: `ident: type = expr` or `ident: type`.
    if (self.check(.identifier) and self.peekAt(1).kind == .colon) {
        const name_tok = self.advance();
        _ = self.advance(); // :
        const ty = try self.parseTypeAnnotation();
        if (self.match(.assign)) {
            const value = try self.parseExpression();
            return self.newNode(.assign, .{ .assign = .{
                .target = name_tok.lexeme,
                .value = value,
                .type_annot = ty,
            } }, name_tok.line, name_tok.col);
        }
        // Bare annotation with no value: treat as a declaration with zero value.
        const zero = try self.newNode(.int_literal, .{ .int_literal = .{ .text = "0", .value = 0 } }, name_tok.line, name_tok.col);
        return self.newNode(.assign, .{ .assign = .{
            .target = name_tok.lexeme,
            .value = zero,
            .type_annot = ty,
            .bare_annot = true,
        } }, name_tok.line, name_tok.col);
    }

    // Simple assignment `ident = expr`, and chained assignment
    // `ident = b = c = expr`. The primary target is `ident`; any further
    // `=`-separated names/targets before the final value become extra targets.
    if (self.check(.identifier) and self.peekAt(1).kind == .assign) {
        const name_tok = self.advance();
        _ = self.advance(); // =
        var value = try self.parseExprList();
        // Collect chained targets: each time another `=` follows, the just
        // parsed expression was actually an intermediate target.
        var extras = std.ArrayList(*Node).empty;
        while (self.match(.assign)) {
            try extras.append(self.allocator, value);
            value = try self.parseExprList();
        }
        return self.newNode(.assign, .{ .assign = .{
            .target = name_tok.lexeme,
            .value = value,
            .extra_targets = try extras.toOwnedSlice(self.allocator),
        } }, name_tok.line, name_tok.col);
    }

    // Augmented assignment to a plain name: `ident += expr`.
    if (self.check(.identifier) and augOpFor(self.peekAt(1).kind) != null) {
        const name_tok = self.advance();
        const op = augOpFor(self.advance().kind).?;
        const value = try self.parseExpression();
        return self.newNode(.aug_assign, .{ .aug_assign = .{
            .target = name_tok.lexeme,
            .op = op,
            .value = value,
        } }, name_tok.line, name_tok.col);
    }

    // Otherwise parse a full expression; it may be a target for indexed/attr assignment.
    const expr = try self.parseExpression();

    // `self.x, self.y = ...`, `a[i], a[j] = a[j], a[i]`: desempaquetado hacia
    // destinos que no son nombres (con los nombres ya lo resuelve
    // `isTupleUnpackTarget`).
    if (self.check(.comma) or ((expr.kind == .tuple or expr.kind == .list) and self.check(.assign))) {
        if (try parseGeneralUnpack(self, expr)) |node| return node;
    }

    // Asignación anotada a un atributo: `self.chars: list[str] = []`. Es Python
    // válido (PEP 526) y la anotación es lo que cierra el tipo de un campo que
    // se inicializa vacío y solo se usa desde otros métodos.
    if (self.check(.colon)) {
        _ = self.advance();
        const ty = try self.parseTypeAnnotation();
        _ = try self.expect(.assign, "expected '=' after annotated attribute");
        const value = try self.parseExprList();
        return self.newNode(.assign, .{ .assign = .{
            .target = "",
            .value = value,
            .target_node = expr,
            .type_annot = ty,
        } }, expr.line, expr.col);
    }

    if (self.check(.assign)) {
        const t = self.advance();
        var value = try self.parseExprList();
        // Chained assignment with an expression primary target:
        // `a[i] = b = value` / `obj.x = y = value`.
        var extras = std.ArrayList(*Node).empty;
        while (self.match(.assign)) {
            try extras.append(self.allocator, value);
            value = try self.parseExprList();
        }
        return self.newNode(.assign, .{ .assign = .{
            .target = "",
            .value = value,
            .target_node = expr,
            .extra_targets = try extras.toOwnedSlice(self.allocator),
        } }, t.line, t.col);
    }
    if (augOpFor(self.peekKind())) |op| {
        _ = self.advance();
        const value = try self.parseExpression();
        return self.newNode(.aug_assign, .{ .aug_assign = .{
            .target = "",
            .op = op,
            .value = value,
            .target_node = expr,
        } }, expr.line, expr.col);
    }

    return self.newNode(.expr_stmt, .{ .expr_stmt = .{ .expr = expr } }, expr.line, expr.col);
}

/// Parse a parameter list (inside the parentheses) supporting positional
/// params with optional annotations and defaults, plus Python variadics
/// `*args` and `**kwargs`. The caller has already consumed '('.
/// Parse a type annotation, returning its source text. Supports a bare name
/// (`int`), dotted names (`typing.List`), and PEP 585 / typing subscripts
/// (`list[int]`, `dict[str, int]`, `tuple[int, ...]`, `Optional[int]`), with
/// arbitrary nesting. The reconstructed string is later resolved to a concrete
/// type by `types.parseAnnotation`.
pub fn parseTypeAnnotation(self: *Parser) ParseError![]const u8 {
    // `A | B` (PEP 604): cada lado es una anotación.
    var first = try parseTypeAnnotationOne(self);
    while (self.check(.pipe)) {
        _ = self.advance();
        const rhs = try parseTypeAnnotationOne(self);
        first = try std.fmt.allocPrint(self.allocator, "{s} | {s}", .{ first, rhs });
    }
    return first;
}

fn parseTypeAnnotationOne(self: *Parser) ParseError![]const u8 {
    var buf = std.ArrayList(u8).empty;
    // `-> None` es la anotación de "no devuelve nada" en Python, y `None` es
    // una palabra reservada, no un identificador.
    if (self.check(.none_kw)) {
        _ = self.advance();
        try buf.appendSlice(self.allocator, "None");
        return buf.toOwnedSlice(self.allocator);
    }
    // A quoted forward-reference annotation (`-> "Vec3"`, PEP 484): preserve
    // quotes so `__annotations__` evaluates it to the string `'Vec3'`, while
    // `types.parseAnnotation` strips them for static type resolution.
    if (self.check(.string)) {
        const s = self.advance();
        try buf.append(self.allocator, '"');
        for (s.lexeme) |ch| {
            if (ch == '\\' or ch == '"') try buf.append(self.allocator, '\\');
            try buf.append(self.allocator, ch);
        }
        try buf.append(self.allocator, '"');
        return buf.toOwnedSlice(self.allocator);
    }
    const base = try self.expect(.identifier, "expected type name");
    try buf.appendSlice(self.allocator, base.lexeme);
    // Dotted name: `a.b.c`.
    while (self.check(.dot)) {
        _ = self.advance();
        const part = try self.expect(.identifier, "expected name after '.' in type");
        try buf.append(self.allocator, '.');
        try buf.appendSlice(self.allocator, part.lexeme);
    }
    // A call in an annotation (`type(None)`, `Literal` helpers): `type(None)`
    // is `None`; anything else is a value of any type.
    if (self.check(.lparen)) {
        const is_type_none = std.mem.eql(u8, buf.items, "type") and self.peekAt(1).kind == .none_kw and self.peekAt(2).kind == .rparen;
        var depth: usize = 0;
        while (!self.check(.eof)) {
            const k = self.advance().kind;
            if (k == .lparen) depth += 1;
            if (k == .rparen) {
                depth -= 1;
                if (depth == 0) break;
            }
        }
        buf.clearRetainingCapacity();
        try buf.appendSlice(self.allocator, if (is_type_none) "None" else "object");
        return buf.toOwnedSlice(self.allocator);
    }
    // Subscript: `name[ ... ]` with comma-separated inner annotations and an
    // optional `...` (for `tuple[int, ...]`).
    if (self.check(.lbracket)) {
        _ = self.advance();
        try buf.append(self.allocator, '[');
        var first = true;
        while (!self.check(.rbracket) and !self.check(.eof)) {
            if (!first) {
                _ = self.match(.comma);
                try buf.appendSlice(self.allocator, ", ");
            }
            first = false;
            if (self.check(.ellipsis)) {
                _ = self.advance();
                try buf.appendSlice(self.allocator, "...");
            } else if (self.check(.int)) {
                // La longitud de `array[f64, 4]` es un número, no un tipo.
                const num = self.advance();
                try buf.appendSlice(self.allocator, num.lexeme);
            } else if (self.check(.lbracket)) {
                // La lista de parámetros de `Callable[[A, B], R]`.
                _ = self.advance();
                try buf.append(self.allocator, '[');
                var first_p = true;
                while (!self.check(.rbracket) and !self.check(.eof)) {
                    if (!first_p) try buf.appendSlice(self.allocator, ", ");
                    first_p = false;
                    try buf.appendSlice(self.allocator, try parseTypeAnnotation(self));
                    if (!self.match(.comma)) break;
                }
                _ = try self.expect(.rbracket, "expected ']' to close the parameter list");
                try buf.append(self.allocator, ']');
            } else {
                const inner = try parseTypeAnnotation(self);
                try buf.appendSlice(self.allocator, inner);
            }
            if (!self.check(.comma)) break;
        }
        _ = try self.expect(.rbracket, "expected ']' to close type subscript");
        try buf.append(self.allocator, ']');
    }
    return buf.toOwnedSlice(self.allocator);
}

pub fn parseParamList(self: *Parser) ParseError![]ast.Param {
    var params = std.ArrayList(ast.Param).empty;
    // `after_star` becomes true once a `*` / `*args` separator is seen, so any
    // following named params are keyword-only (PEP 3102). `seen_vararg` tracks
    // whether an actual `*args` was already collected.
    var after_star = false;
    var seen_vararg = false;
    if (!self.check(.rparen)) {
        while (true) {
            // A trailing comma before `)` ends the parameter list.
            if (self.check(.rparen)) break;
            // Positional-only marker `/`: everything parsed so far becomes
            // positional-only (PEP 570). It carries no parameter of its own.
            if (self.match(.slash)) {
                for (params.items) |*pp| {
                    if (!pp.is_vararg and !pp.is_kwarg) pp.pos_only = true;
                }
                if (!self.match(.comma)) break;
                continue;
            }
            var is_vararg = false;
            var is_kwarg = false;
            if (self.match(.starstar)) {
                is_kwarg = true;
            } else if (self.match(.star)) {
                // A bare `*` (immediately followed by `,` or `)`) is the
                // keyword-only separator; `*name` is a real `*args` param.
                if (self.check(.comma) or self.check(.rparen)) {
                    after_star = true;
                    if (!self.match(.comma)) break;
                    continue;
                }
                is_vararg = true;
                seen_vararg = true;
            }
            const p_tok = try self.expect(.identifier, "expected parameter name");
            var annot: ?[]const u8 = null;
            if (self.match(.colon)) {
                annot = try self.parseTypeAnnotation();
            }
            var default: ?*Node = null;
            if (!is_vararg and !is_kwarg and self.match(.assign)) {
                default = try self.parseExpression();
            }
            // A named param after a `*`/`*args` separator is keyword-only.
            const kw_only = (after_star or seen_vararg) and !is_vararg and !is_kwarg;
            try params.append(self.allocator, .{
                .name = p_tok.lexeme,
                .type_annot = annot,
                .is_vararg = is_vararg,
                .is_kwarg = is_kwarg,
                .default = default,
                .kw_only = kw_only,
            });
            if (!self.match(.comma)) break;
        }
    }
    return params.toOwnedSlice(self.allocator);
}

pub fn parseFunctionDef(self: *Parser) ParseError!*Node {
    return self.parseFunctionDefWith(&.{});
}

/// Parse a `def`, attaching any decorators collected by the caller.
/// Skips a PEP 695 type-parameter list, `[T, U: int, *Ts, **P]`, after a
/// function, class or `type` alias name. The compiler specializes generic
/// code by itself, so the parameters carry no extra information.
pub fn skipTypeParams(self: *Parser) []const []const u8 {
    if (!self.check(.lbracket)) return &.{};
    var names = std.ArrayList([]const u8).empty;
    var depth: usize = 0;
    var expect_name = true;
    while (!self.check(.eof)) {
        if (self.check(.lbracket)) {
            depth += 1;
            _ = self.advance();
            continue;
        }
        if (self.check(.rbracket)) {
            depth -= 1;
            _ = self.advance();
            if (depth == 0) return names.items;
            continue;
        }
        const t = self.advance();
        if (depth == 1 and t.kind == .comma) {
            expect_name = true;
        } else if (depth == 1 and expect_name and t.kind == .identifier) {
            names.append(self.allocator, t.lexeme) catch {};
            expect_name = false;
        } else if (t.kind != .star and t.kind != .starstar) {
            expect_name = false;
        }
    }
    return names.items;
}

/// Whether the annotation text names one of the type parameters.
fn annotUsesParams(an: []const u8, names: []const []const u8) bool {
    for (names) |nm| {
        var i: usize = 0;
        while (std.mem.indexOfPos(u8, an, i, nm)) |at| {
            const before_ok = at == 0 or !(std.ascii.isAlphanumeric(an[at - 1]) or an[at - 1] == '_');
            const end = at + nm.len;
            const after_ok = end >= an.len or !(std.ascii.isAlphanumeric(an[end]) or an[end] == '_');
            if (before_ok and after_ok) return true;
            i = at + 1;
        }
    }
    return false;
}

/// Drops the annotations that name a type parameter (`x: T`, `-> list[T]`):
/// the compiler infers those types from the call sites.
fn dropTypeParamAnnots(n: *Node, names: []const []const u8) void {
    if (names.len == 0) return;
    const D = struct {
        names: []const []const u8,
        fn go(d: *@This(), x: *Node) void {
            switch (x.kind) {
                .function_def => {
                    const fd = &x.data.function_def;
                    for (fd.params) |*p| if (p.type_annot) |an| {
                        if (annotUsesParams(an, d.names)) p.type_annot = null;
                    };
                    if (fd.return_annot) |an| if (annotUsesParams(an, d.names)) {
                        fd.return_annot = null;
                    };
                },
                .assign => if (x.data.assign.type_annot) |an| if (annotUsesParams(an, d.names)) {
                    x.data.assign.type_annot = null;
                },
                else => {},
            }
            ast.forEachChild(x, d, go);
        }
    };
    var d = D{ .names = names };
    D.go(&d, n);
}

pub fn parseFunctionDefWith(self: *Parser, decorators: []*Node) ParseError!*Node {
    const def_tok = self.advance(); // def
    const name_tok = try self.expect(.identifier, "expected function name");
    const tparams = skipTypeParams(self);
    _ = try self.expect(.lparen, "expected '(' after function name");

    const slice = try self.parseParamList();
    _ = try self.expect(.rparen, "expected ')' after parameters");

    var ret_annot: ?[]const u8 = null;
    if (self.match(.arrow)) {
        ret_annot = try self.parseTypeAnnotation();
    }
    _ = try self.expect(.colon, "expected ':' after function signature");

    // Track yields for THIS def; nested defs save/restore so an inner
    // generator does not mark its enclosing function as a generator.
    const saved_saw_yield = self.saw_yield;
    self.saw_yield = false;
    const body = try self.parseBlock();
    const is_gen = self.saw_yield;
    self.saw_yield = saved_saw_yield;

    const fnode = try self.newNode(.function_def, .{ .function_def = .{
        .name = name_tok.lexeme,
        .params = slice,
        .body = body,
        .return_annot = ret_annot,
        .decorators = decorators,
        .is_generator = is_gen,
        .type_params = tparams,
    } }, def_tok.line, def_tok.col);
    dropTypeParamAnnots(fnode, tparams);
    return fnode;
}

pub fn parseClass(self: *Parser) ParseError!*Node {
    return self.parseClassWith(&.{});
}

/// Parse a `class`, attaching any decorators collected by the caller.
/// `class G(A if c else B):` is what Python makes of it: the class on `A`
/// when `c` is true and on `B` otherwise (an `if` of the two classes).
pub fn parseClassWith(self: *Parser, decorators_in: []*Node) ParseError!*Node {
    const start = self.pos;
    const cb = condBase(self, start) orelse return parseClassWith1(self, decorators_in);
    const all = self.tokens;
    const cls_tok = all[start];
    // The condition, from the original tokens.
    self.pos = cb.if_at + 1;
    const cond = try self.parseExpression();
    // The class on `A`: the header without `if c else B`.
    const toks_a = try std.mem.concat(self.allocator, Token, &.{ all[start..cb.if_at], all[cb.end..] });
    self.tokens = toks_a;
    self.pos = 0;
    const cls_a = parseClassWith1(self, decorators_in) catch |e| {
        self.tokens = all;
        return e;
    };
    const after = start + self.pos + (cb.end - cb.if_at);
    // The class on `B`: the header without `A if c else`.
    const toks_b = try std.mem.concat(self.allocator, Token, &.{ all[start..cb.base_at], all[cb.else_at + 1 ..] });
    self.tokens = toks_b;
    self.pos = 0;
    const cls_b = parseClassWith1(self, decorators_in) catch |e| {
        self.tokens = all;
        return e;
    };
    self.tokens = all;
    self.pos = after;
    const then_b = try self.allocator.alloc(*Node, 1);
    then_b[0] = cls_a;
    const else_b = try self.allocator.alloc(*Node, 1);
    else_b[0] = cls_b;
    return self.newNode(.if_stmt, .{ .if_stmt = .{ .cond = cond, .then_body = then_b, .else_body = else_b } }, cls_tok.line, cls_tok.col);
}

const CondBase = struct { base_at: usize, if_at: usize, else_at: usize, end: usize };

/// A base of the header `class N(..., A if c else B, ...)`: where `A`
/// starts, its `if` and `else`, and where the base ends (`,` or `)`).
fn condBase(self: *Parser, start: usize) ?CondBase {
    const t = self.tokens;
    var i = start + 2;
    if (i >= t.len or t[i].kind != .lparen) return null;
    i += 1;
    var depth: usize = 0;
    var base_at = i;
    var if_at: ?usize = null;
    var else_at: ?usize = null;
    while (i < t.len and t[i].kind != .eof and t[i].kind != .newline) : (i += 1) {
        switch (t[i].kind) {
            .lparen, .lbracket, .lbrace => depth += 1,
            .rparen, .rbracket, .rbrace => {
                if (depth == 0) {
                    if (if_at != null and else_at != null) return .{ .base_at = base_at, .if_at = if_at.?, .else_at = else_at.?, .end = i };
                    return null;
                }
                depth -= 1;
            },
            .comma => if (depth == 0) {
                if (if_at != null and else_at != null) return .{ .base_at = base_at, .if_at = if_at.?, .else_at = else_at.?, .end = i };
                base_at = i + 1;
                if_at = null;
                else_at = null;
            },
            .kw_if => if (depth == 0 and if_at == null) {
                if_at = i;
            },
            .kw_else => if (depth == 0 and if_at != null) {
                else_at = i;
            },
            else => {},
        }
    }
    return null;
}

fn parseClassWith1(self: *Parser, decorators_in: []*Node) ParseError!*Node {
    var decorators = decorators_in;
    const cls_tok = self.advance(); // class
    const name_tok = try self.expect(.identifier, "expected class name");
    const tparams = skipTypeParams(self);
    var bases = std.ArrayList([]const u8).empty;
    var metaclass: ?[]const u8 = null;
    var class_kwargs = std.ArrayList(ast.KwArg).empty;
    var builtin_base: ?[]const u8 = null;
    var generic = false;
    var protocol = false;
    var nt_base_fields: ?[]dataclass.Field = null;
    if (self.match(.lparen)) {
        while (self.check(.identifier)) {
            // `metaclass=ABCMeta` y otros argumentos por nombre: no son bases.
            if (self.peekAt(1).kind == .assign) {
                const kw = self.advance().lexeme;
                _ = self.advance();
                const kv = try self.parseExpression();
                if (std.mem.eql(u8, kw, "metaclass") and kv.kind == .identifier) metaclass = kv.data.identifier.name;
                if (!std.mem.eql(u8, kw, "metaclass")) try class_kwargs.append(self.allocator, .{ .name = kw, .value = kv });
                if (!self.match(.comma)) break;
                continue;
            }
            // `class P(namedtuple("P", "x y")):` la base es una clase que se
            // crea ahí mismo: se declara con un nombre propio (va en la cola,
            // tras esta clase; el orden de las clases no importa).
            // Also through a module: `class T(collections.namedtuple(...))`.
            // `class S(type(B))`: the metaclass of B (desugar metaclassMethods).
            if (std.mem.eql(u8, self.peek().lexeme, "type") and self.peekAt(1).kind == .lparen and
                self.peekAt(2).kind == .identifier and self.peekAt(3).kind == .rparen)
            {
                const of = self.peekAt(2).lexeme;
                _ = self.advance();
                _ = self.advance();
                _ = self.advance();
                _ = self.advance();
                try bases.append(self.allocator, try std.fmt.allocPrint(self.allocator, "__zy_typeof_{s}", .{of}));
                if (!self.match(.comma)) break;
                continue;
            }
            if (self.peekAt(1).kind == .lparen or
                (self.peekAt(1).kind == .dot and self.peekAt(2).kind == .identifier and self.peekAt(3).kind == .lparen))
            {
                const call = try self.parsePostfix();
                // `class P(namedtuple("P", "x y")):` P is itself the named
                // tuple, with those fields first (like `class P(NamedTuple)`).
                if (try dataclass.namedTupleFields(self, call)) |fs| {
                    nt_base_fields = fs;
                    if (!self.match(.comma)) break;
                    continue;
                }
                const bname = try std.fmt.allocPrint(self.allocator, "{s}__base{d}", .{ name_tok.lexeme, bases.items.len });
                const asg = try self.newNode(.assign, .{ .assign = .{ .target = bname, .value = call } }, call.line, call.col);
                const cls = (try dataclass.namedTupleFromAssign(self, asg)) orelse
                    return self.fail("a call as a base class is only supported for namedtuple(...)", ParseError.UnexpectedToken);
                try self.queued.append(self.allocator, cls);
                try bases.append(self.allocator, bname);
                if (!self.match(.comma)) break;
                continue;
            }
            // `module.Class` (`unittest.TestCase`): el nombre con sus puntos.
            var name = self.advance().lexeme;
            while (self.check(.dot) and self.peekAt(1).kind == .identifier) {
                _ = self.advance();
                name = try std.fmt.allocPrint(self.allocator, "{s}.{s}", .{ name, self.advance().lexeme });
            }
            // `Generic[T]`, `Base[int]`: la clase es la de antes de `[`.
            if (self.check(.lbracket)) {
                var depth: usize = 0;
                while (!self.check(.eof)) {
                    if (self.check(.lbracket)) depth += 1;
                    if (self.check(.rbracket)) {
                        depth -= 1;
                        _ = self.advance();
                        if (depth == 0) break;
                        continue;
                    }
                    _ = self.advance();
                }
            }
            const last = if (std.mem.lastIndexOfScalar(u8, name, '.')) |k| name[k + 1 ..] else name;
            // `class L(list)`, `class D(dict)`, `class S(str)`: the class is
            // built on `collections.UserDict`/`UserString`, which keep the
            // value in `self.data` and give it the whole interface.
            // `class L(list)`, `class P(int)` and `class T(tuple)` likewise,
            // on the internal `_UserList`/`_UserInt`/`_UserTuple`.
            if (std.mem.eql(u8, name, "list") or std.mem.eql(u8, name, "dict") or std.mem.eql(u8, name, "str") or
                std.mem.eql(u8, name, "int") or std.mem.eql(u8, name, "tuple") or std.mem.eql(u8, name, "float") or std.mem.eql(u8, name, "set"))
            {
                builtin_base = name;
                const user = if (name[0] == 'l') "_UserList" else if (name[0] == 'd') "UserDict" else if (name[0] == 'i') "_UserInt" else if (name[0] == 't') "_UserTuple" else if (name[0] == 'f') "_UserFloat" else if (std.mem.eql(u8, name, "set")) "_UserSet" else "UserString";
                const alias = try std.fmt.allocPrint(self.allocator, "__zy_{s}_base", .{name});
                const names = try self.allocator.alloc(ast.ImportName, 1);
                names[0] = .{ .name = user, .alias = alias };
                const imp = try self.newNode(.import_stmt, .{ .import_stmt = .{ .module = "collections", .names = names, .is_from = true } }, name_tok.line, name_tok.col);
                try self.queued.append(self.allocator, imp);
                name = alias;
            }
            // `Generic`/`Protocol` de typing no aportan nada a la clase.
            if (!std.mem.eql(u8, last, "Generic") and !std.mem.eql(u8, last, "Protocol") and !std.mem.eql(u8, last, "object"))
                try bases.append(self.allocator, name)
            else if (!std.mem.eql(u8, last, "object")) {
                generic = true;
                if (std.mem.eql(u8, last, "Protocol")) protocol = true;
            }
            if (!self.match(.comma)) break;
        }
        _ = try self.expect(.rparen, "expected ')' after base classes");
    }
    _ = try self.expect(.colon, "expected ':' after class header");

    // Parse the class body block: a sequence of method defs (and pass).
    // En la misma línea (`class E(Exception): pass`) no hay sangría.
    const inline_body = !self.check(.newline) and !self.check(.eof);
    if (!inline_body) {
        _ = try self.expect(.newline, "expected newline before class body");
        self.skipNewlines();
        _ = try self.expect(.indent, "expected indented class body");
    }
    var methods = std.ArrayList(*Node).empty;
    // Class-level assignments (`name = value` or `name: T = value`), captured
    // in declaration order. These are class variables. The annotated subset is
    // also used to synthesize a @dataclass __init__.
    var class_attrs = std.ArrayList(*Node).empty;
    if (!inline_body) self.skipNewlines();
    while (!self.check(.dedent) and !self.check(.eof) and !(inline_body and self.check(.newline))) {
        const m_async = skipAsync(self); // `async def` de un método
        if (self.check(.kw_def)) {
            const m = try self.parseFunctionDef();
            m.data.function_def.class_name = name_tok.lexeme;
            m.data.function_def.is_async = m_async;
            try methods.append(self.allocator, m);
        } else if (self.checkDecoratorStart()) {
            const decs = try self.parseDecorators();
            const d_async = skipAsync(self);
            const m = try self.parseFunctionDefWith(decs);
            m.data.function_def.class_name = name_tok.lexeme;
            m.data.function_def.is_async = d_async;
            try methods.append(self.allocator, m);
        } else if (self.check(.kw_pass)) {
            _ = self.advance();
        } else {
            // Class-level statement. A simple assignment to a plain name
            // (annotated or not) is a class variable; others are skipped.
            const mark = self.queued.items.len;
            var line = std.ArrayList(*Node).empty;
            try takeQueued(self, &line, mark, try self.parseStatement());
            for (line.items) |s| {
                if (s.kind == .assign and s.data.assign.target_node == null) {
                    try class_attrs.append(self.allocator, s);
                } else if (s.kind == .expr_stmt and s.data.expr_stmt.expr.kind == .string_literal) {
                    // El docstring de la clase. No es código, pero sí es donde vive
                    // el marcador `"clayout"`: sin guardarlo, el generador no tenía
                    // forma de saber que la estructura cruza a C y la emitía con el
                    // orden de campos que quisiera el compilador.
                    try class_attrs.append(self.allocator, s);
                } else if (s.kind == .expr_stmt and s.data.expr_stmt.expr.kind == .call) {
                    // A call in the class body (`_months.insert(0, f)`): runs
                    // where the class is defined (codegen emitClassVarsAt).
                    try class_attrs.append(self.allocator, s);
                } else if (s.kind == .class_def) {
                    // A nested class: lifted before this one, as
                    // `Inner__zy_r8<line>` (its `__name__` stays `Inner`).
                    const cd = &s.data.class_def;
                    const new = try std.fmt.allocPrint(self.allocator, "{s}__zy_r8{d}{d:0>4}", .{ cd.name, s.line, s.col });
                    // What was nested in it now hangs from its new name.
                    for (self.nested_names.items) |*e| if (std.mem.eql(u8, e[0], cd.name)) {
                        e[0] = new;
                        e[3] = try std.fmt.allocPrint(self.allocator, "{s}.{s}", .{ name_tok.lexeme, e[3] });
                    };
                    try self.nested_names.append(self.allocator, .{ name_tok.lexeme, cd.name, new, try std.fmt.allocPrint(self.allocator, "{s}.{s}", .{ name_tok.lexeme, cd.name }) });
                    for (cd.methods) |m| m.data.function_def.class_name = new;
                    cd.name = new;
                    try self.nested_before.append(self.allocator, s);
                } else if (s.kind == .import_stmt and s.data.import_stmt.is_from and !s.data.import_stmt.star) {
                    // `from m import f [as g]` in the class body binds `g` in
                    // the class's namespace (a function there is a method,
                    // email's `Message.walk`): the import before the class,
                    // under a name of its own, and `g = <that name>` here.
                    const im = &s.data.import_stmt;
                    for (im.names) |*n| {
                        const bound = n.alias orelse n.name;
                        const private = try std.fmt.allocPrint(self.allocator, "__zy_ci_{s}_{s}", .{ name_tok.lexeme, bound });
                        n.alias = private;
                        const ref = try self.newNode(.identifier, .{ .identifier = .{ .name = private } }, s.line, s.col);
                        try class_attrs.append(self.allocator, try self.newNode(.assign, .{ .assign = .{ .target = bound, .value = ref } }, s.line, s.col));
                    }
                    try self.nested_before.append(self.allocator, s);
                } else if (s.kind == .tuple_unpack and s.data.tuple_unpack.target_nodes.len == 0 and
                    s.data.tuple_unpack.value.kind == .call)
                {
                    // `__add__, __radd__ = _fallbacks(op)`: methods a function
                    // of the class body makes (desugar classBodyFactories).
                    try class_attrs.append(self.allocator, s);
                } else if (s.kind != .import_stmt and s.kind != .pass_stmt) {
                    // Any other statement (`dispatch[list] = save_list`):
                    // it runs where the class is defined, as in Python. A
                    // `def` in one of its blocks is a method of the class.
                    try liftBlockMethods(self, s, name_tok.lexeme, &methods);
                    try class_attrs.append(self.allocator, s);
                }
            }
        }
        if (!inline_body) self.skipNewlines();
    }
    if (inline_body) _ = self.match(.newline) else _ = self.match(.dedent);

    // `self.Inner` / `cls.Inner` in the methods, `Inner` in the class body:
    // the lifted nested class.
    {
        const N = struct {
            p: *Parser,
            outer: []const u8,
            bare: bool,
            fn find(v: @This(), name: []const u8) ?[]const u8 {
                for (v.p.nested_names.items) |e| if (std.mem.eql(u8, e[0], v.outer) and std.mem.eql(u8, e[1], name)) return e[2];
                return null;
            }
            fn walk(v: @This(), n: *Node) void {
                if (n.kind == .member and n.data.member.target.kind == .identifier) {
                    const t = n.data.member.target.data.identifier.name;
                    if (std.mem.eql(u8, t, "self") or std.mem.eql(u8, t, "cls")) if (v.find(n.data.member.name)) |new| {
                        n.kind = .identifier;
                        n.data = .{ .identifier = .{ .name = new } };
                        return;
                    };
                }
                if (v.bare and n.kind == .identifier) if (v.find(n.data.identifier.name)) |new| {
                    n.data.identifier.name = new;
                };
                ast.forEachChild(n, v, walk);
            }
        };
        for (methods.items) |m| N.walk(.{ .p = self, .outer = name_tok.lexeme, .bare = false }, m);
        for (class_attrs.items) |ca| N.walk(.{ .p = self, .outer = name_tok.lexeme, .bare = true }, ca);
    }
    // `self.__x` inside `class C` is `self._C__x` (private name mangling).
    manglePrivate(self.allocator, name_tok.lexeme, methods.items, false);
    manglePrivate(self.allocator, name_tok.lexeme, class_attrs.items, true);

    // Named tuples and `bare.layout` classes: the methods their fields
    // give (parser/dataclass.zig).
    var dc_list = std.ArrayList(ast.DcField).empty;
    // `class P(NamedTuple)`: una dataclass inmutable y ordenable que además es
    // una tupla (la base no es una clase del programa: se quita).
    var is_nt = nt_base_fields != null;
    {
        var k: usize = 0;
        while (k < bases.items.len) {
            const bn = bases.items[k];
            if (std.mem.eql(u8, bn, "NamedTuple") or std.mem.endsWith(u8, bn, ".NamedTuple")) {
                is_nt = true;
                _ = bases.orderedRemove(k);
            } else k += 1;
        }
    }
    // `bare.layout`: `@packed` / `@c_layout` classes are fixed layouts whose
    // fields are their annotations (like a dataclass's).
    const layout: u8 = if (decoratorsContain(decorators, "packed")) 2 else if (decoratorsContain(decorators, "c_layout")) 1 else if (decoratorsContain(decorators, "c_union")) 3 else 0;
    if (layout != 0) {
        var keep = std.ArrayList(*Node).empty;
        for (decorators) |d| {
            const ref = if (d.kind == .call) d.data.call.callee else d;
            const nm = if (ref.kind == .identifier) ref.data.identifier.name else if (ref.kind == .member) ref.data.member.name else "";
            if (std.mem.eql(u8, nm, "packed") or std.mem.eql(u8, nm, "c_layout") or std.mem.eql(u8, nm, "c_union")) continue;
            try keep.append(self.allocator, d);
        }
        decorators = try keep.toOwnedSlice(self.allocator);
    }
    const is_dc = is_nt or layout != 0;
    if (is_dc) {
        var dco = dataclass.Options{};
        // A `bare.layout` class is a view of memory: its fields, and an
        // `__init__` only if something builds one; no repr or comparison.
        if (layout != 0) {
            dco.repr = false;
            dco.eq = false;
        }
        if (is_nt) {
            dco.frozen = true;
            dco.order = true;
            dco.eq = true;
            dco.tuple = true;
        }
        const own_dfs = try dataclass.fields(self, class_attrs.items, dco);
        const dfs = if (nt_base_fields) |bf| try std.mem.concat(self.allocator, dataclass.Field, &.{ bf, own_dfs }) else own_dfs;
        try dataclass.synthesize(self, name_tok.lexeme, dfs, dco, &methods, cls_tok);
        for (dfs) |f| try dc_list.append(self.allocator, .{
            .name = f.name,
            .annot = f.annot,
            .init = f.init,
            .repr = f.repr,
            .compare = f.compare,
            .kw_only = f.kw_only,
        });
        // `P._fields` of `class P(NamedTuple)`: the names, a tuple of texts.
        if (is_nt) {
            const elems = try self.allocator.alloc(*Node, dfs.len);
            for (dfs, 0..) |f, k| elems[k] = try self.newNode(.string_literal, .{ .string_literal = .{ .value = f.name } }, cls_tok.line, cls_tok.col);
            const tup = try self.newNode(.tuple, .{ .tuple = .{ .elements = elems } }, cls_tok.line, cls_tok.col);
            try class_attrs.append(self.allocator, try self.newNode(.assign, .{ .assign = .{ .target = "_fields", .value = tup } }, cls_tok.line, cls_tok.col));
            try class_attrs.append(self.allocator, try dataclass.fieldDefaults(.{ .p = self, .line = cls_tok.line, .col = cls_tok.col }, dfs));
        }
    }

    // Discover instance fields from `self.NAME = ...` inside any method.
    var fields = std.ArrayList([]const u8).empty;
    for (methods.items) |m| {
        try self.collectSelfFields(m.data.function_def.body, &fields);
    }

    // For a @dataclass, the annotated attributes become instance fields via the
    // synthesized __init__, so they are not class variables. The remaining
    // (non-annotated) class-level assignments stay as class variables.
    const is_dataclass = is_dc;
    var class_vars = std.ArrayList(*Node).empty;
    var slots: ?[][]const u8 = null;
    for (class_attrs.items) |a| {
        // El docstring viaja tal cual: no es una variable de clase, pero el
        // generador lo lee para saber si la clase lleva layout de C.
        if (a.kind != .assign) {
            try class_vars.append(self.allocator, a);
            continue;
        }
        // `__slots__ = (...)` declares the permitted instance attributes; it is
        // not a class variable. Extract the listed names from a tuple/list of
        // string literals.
        // (It stays a class attribute too: `P.__slots__`.)
        if (std.mem.eql(u8, a.data.assign.target, "__slots__")) {
            slots = extractSlotNames(self, a.data.assign.value);
            try class_vars.append(self.allocator, a);
            continue;
        }
        if (is_dataclass and a.data.assign.type_annot != null and
            !std.mem.startsWith(u8, a.data.assign.type_annot.?, "ClassVar")) continue;
        try class_vars.append(self.allocator, a);
    }

    // `@abstractmethod` / `@abc.abstractmethod`.
    for (methods.items) |m| {
        for (m.data.function_def.decorators) |d| {
            const dn = if (d.kind == .identifier) d.data.identifier.name else if (d.kind == .member) d.data.member.name else "";
            if (std.mem.eql(u8, dn, "abstractmethod")) m.data.function_def.is_abstract = true;
        }
    }
    const mslice = try methods.toOwnedSlice(self.allocator);
    const fslice = try fields.toOwnedSlice(self.allocator);
    const bslice = try bases.toOwnedSlice(self.allocator);
    const caslice = try class_vars.toOwnedSlice(self.allocator);
    // (Its docstring, cleaned as any: a text before any method.)
    if (caslice.len > 0 and (mslice.len == 0 or mslice[0].line > caslice[0].line)) try cleanBodyDoc(self, caslice[0..1]);
    const cnode = try self.newNode(.class_def, .{ .class_def = .{
        .name = name_tok.lexeme,
        .base = if (bslice.len > 0) bslice[0] else null,
        .bases = bslice,
        .metaclass = metaclass,
        .class_kwargs = try class_kwargs.toOwnedSlice(self.allocator),
        .builtin_base = builtin_base,
        .generic = generic,
        .protocol = protocol,
        .methods = mslice,
        .fields = fslice,
        .decorators = decorators,
        .class_attrs = caslice,
        .slots = slots,
        .is_dataclass = is_dc,
        .dc_fields = try dc_list.toOwnedSlice(self.allocator),
        .is_namedtuple = is_nt,
        .bare_layout = layout,
        .type_params = tparams,
    } }, cls_tok.line, cls_tok.col);
    if (tparams.len > 0) {
        for (mslice) |m| dropTypeParamAnnots(m, tparams);
        for (caslice) |ca| dropTypeParamAnnots(ca, tparams);
    }
    return cnode;
}

/// Extract the attribute names from a `__slots__` value, which is a tuple,
/// list, or set of string literals (or a single string). Returns a (possibly
/// empty) slice of names; non-string entries are ignored.
fn extractSlotNames(self: *Parser, value: *Node) [][]const u8 {
    var names = std.ArrayList([]const u8).empty;
    const elems: []const *Node = switch (value.kind) {
        .tuple => value.data.tuple.elements,
        .list => value.data.list.elements,
        .set => value.data.set.elements,
        .string_literal => &[_]*Node{value},
        // (A dict: its keys, each value the slot's docstring.)
        .dict => blk: {
            var ks = std.ArrayList(*Node).empty;
            for (value.data.dict.entries) |en| ks.append(self.allocator, en.key) catch {};
            break :blk ks.items;
        },
        else => &.{},
    };
    for (elems) |e| {
        if (e.kind == .string_literal) {
            names.append(self.allocator, e.data.string_literal.value) catch {};
        }
    }
    return names.toOwnedSlice(self.allocator) catch &.{};
}

/// A decorator line starts with '@' followed by an identifier (not a
/// annotation like @gc/@arena/@manual, which the lexer tokenizes distinctly).
pub fn checkDecoratorStart(self: *Parser) bool {
    return self.check(.at_decorator);
}

/// Whether the decorator list contains a decorator named `name`, either bare
/// (`@dataclass`) or called (`@dataclass(...)`).
fn decoratorsContain(decorators: []*Node, name: []const u8) bool {
    for (decorators) |d| {
        // `@x`, `@x(...)` y `@modulo.x` / `@modulo.x(...)`.
        const ref = if (d.kind == .call) d.data.call.callee else d;
        if (ref.kind == .identifier and std.mem.eql(u8, ref.data.identifier.name, name)) return true;
        if (ref.kind == .member and std.mem.eql(u8, ref.data.member.name, name)) return true;
    }
    return false;
}

/// Whether any of the class methods is `__init__`.
fn methodsContainInit(methods: []*Node) bool {
    for (methods) |m| {
        if (std.mem.eql(u8, m.data.function_def.name, "__init__")) return true;
    }
    return false;
}

/// `Nombre` o `modulo.Nombre` (`except queue.Empty`).
fn dottedName(self: *Parser) ParseError![]const u8 {
    return (try dottedEntry(self)).name;
}

/// A name of an `except` (`E`, `queue.Empty`, `self._error`): its text and,
/// for an attribute chain, its expression (`ExceptHandler.type_nodes`).
fn dottedEntry(self: *Parser) ParseError!struct { name: []const u8, node: ?*Node } {
    const first = self.advance();
    var name = first.lexeme;
    var node: ?*Node = null;
    while (self.check(.dot) and self.peekAt(1).kind == .identifier) {
        _ = self.advance(); // .
        const part = self.advance();
        name = std.fmt.allocPrint(self.allocator, "{s}.{s}", .{ name, part.lexeme }) catch return error.OutOfMemory;
        const target = node orelse try self.newNode(.identifier, .{ .identifier = .{ .name = first.lexeme } }, first.line, first.col);
        node = try self.newNode(.member, .{ .member = .{ .target = target, .name = part.lexeme } }, part.line, part.col);
    }
    return .{ .name = name, .node = node };
}

/// Whether the `except` clause names its exception as `E` or `a.b.E` (then
/// `as`, `:`), not by another expression (a call, a subscript).
fn exceptIsDotted(self: *Parser) bool {
    var i: usize = 1;
    while (self.peekAt(i).kind == .dot and self.peekAt(i + 1).kind == .identifier) i += 2;
    const k = self.peekAt(i).kind;
    return k == .colon or k == .kw_as or k == .comma;
}

pub fn parseTry(self: *Parser) ParseError!*Node {
    const t_tok = self.advance(); // try
    _ = try self.expect(.colon, "expected ':' after try");
    const body = try self.parseBlock();
    self.skipNewlines();

    var handlers = std.ArrayList(ast.ExceptHandler).empty;
    while (self.check(.kw_except)) {
        _ = self.advance();
        const star = self.match(.star);
        var types_list = std.ArrayList([]const u8).empty;
        var nodes_list = std.ArrayList(?*Node).empty;
        var name: ?[]const u8 = null;
        // optional exception type(s): `except E`, `except (A, B)`, `except E as name`
        if (self.check(.lparen)) {
            _ = self.advance(); // (
            while (self.check(.identifier)) {
                const e = try dottedEntry(self);
                try types_list.append(self.allocator, e.name);
                try nodes_list.append(self.allocator, e.node);
                if (!self.match(.comma)) break;
            }
            _ = try self.expect(.rparen, "expected ')' after exception types");
        } else if (self.check(.identifier) and exceptIsDotted(self)) {
            const e = try dottedEntry(self);
            try types_list.append(self.allocator, e.name);
            try nodes_list.append(self.allocator, e.node);
        } else if (!self.check(.colon) and !self.check(.kw_as)) {
            // Any other expression (`except ftperrors():`, `except
            // errors[0]:`): its value when it runs, as CPython's.
            const ex = try self.parseExpression();
            try types_list.append(self.allocator, "<expr>");
            try nodes_list.append(self.allocator, ex);
        }
        if (self.match(.kw_as)) {
            const nm = try self.expect(.identifier, "expected name after 'as'");
            name = nm.lexeme;
        }
        _ = try self.expect(.colon, "expected ':' after except");
        const hbody = try self.parseBlock();
        self.skipNewlines();
        try handlers.append(self.allocator, .{
            .body = hbody,
            .name = name,
            .types = try types_list.toOwnedSlice(self.allocator),
            .type_nodes = try nodes_list.toOwnedSlice(self.allocator),
            .star = star,
        });
    }

    var orelse_body: ?[]*Node = null;
    if (self.check(.kw_else)) {
        _ = self.advance();
        _ = try self.expect(.colon, "expected ':' after else");
        orelse_body = try self.parseBlock();
        self.skipNewlines();
    }

    var finally_body: ?[]*Node = null;
    if (self.check(.kw_finally)) {
        _ = self.advance();
        _ = try self.expect(.colon, "expected ':' after finally");
        finally_body = try self.parseBlock();
    }

    const hslice = try handlers.toOwnedSlice(self.allocator);
    // The legacy single-handler fields mirror the first handler (passes that
    // know only one read them; the handlers are what is true).
    var legacy_body: ?[]*Node = null;
    var legacy_name: ?[]const u8 = null;
    var legacy_types: [][]const u8 = &.{};
    if (hslice.len >= 1) {
        legacy_body = hslice[0].body;
        legacy_name = hslice[0].name;
        legacy_types = hslice[0].types;
    }

    return self.newNode(.try_stmt, .{ .try_stmt = .{
        .body = body,
        .handlers = hslice,
        .orelse_body = orelse_body,
        .finally_body = finally_body,
        .except_body = legacy_body,
        .except_name = legacy_name,
        .except_types = legacy_types,
    } }, t_tok.line, t_tok.col);
}

/// Parse the optional `else:` block that may follow a `while`/`for` loop.
fn parseLoopElse(self: *Parser) ParseError!?[]*Node {
    self.skipNewlines();
    if (self.check(.kw_else)) {
        _ = self.advance();
        _ = try self.expect(.colon, "expected ':' after else");
        return try self.parseBlock();
    }
    return null;
}

/// `match subject:` with `case` arms. `match`/`case` are soft keywords: they
/// are lexed as identifiers and only treated specially in statement position.
pub fn parseMatch(self: *Parser) ParseError!*Node {
    const m_tok = self.advance(); // `match` (identifier)
    const subject = try self.parseExpression();
    _ = try self.expect(.colon, "expected ':' after match subject");
    _ = try self.expect(.newline, "expected newline after match");
    self.skipNewlines();
    _ = try self.expect(.indent, "expected indented case block");
    self.skipNewlines();

    var cases = std.ArrayList(ast.MatchCase).empty;
    while (self.check(.identifier) and std.mem.eql(u8, self.peek().lexeme, "case")) {
        const case_tok = self.advance(); // `case`
        var is_wildcard = false;
        var capture_name: ?[]const u8 = null;
        // `case _:` is a wildcard; `case name:` (bare identifier) captures.
        var pattern: *Node = undefined;
        if (self.check(.identifier) and std.mem.eql(u8, self.peek().lexeme, "_") and
            (self.peekAt(1).kind == .colon or self.peekAt(1).kind == .kw_if))
        {
            _ = self.advance();
            is_wildcard = true;
            // Placeholder pattern node (never used for a wildcard).
            pattern = try self.newNode(.none_literal, .{ .none_literal = {} }, case_tok.line, case_tok.col);
        } else {
            pattern = try parsePatternTop(self);
            if (pattern.kind == .identifier) {
                capture_name = pattern.data.identifier.name;
            }
        }
        var guard: ?*Node = null;
        if (self.match(.kw_if)) {
            guard = try self.parseExpression();
        }
        _ = try self.expect(.colon, "expected ':' after case pattern");
        const cbody = try self.parseBlock();
        self.skipNewlines();
        try cases.append(self.allocator, .{
            .pattern = pattern,
            .guard = guard,
            .body = cbody,
            .is_wildcard = is_wildcard,
            .capture_name = capture_name,
        });
    }
    _ = self.match(.dedent);

    return self.newNode(.match_stmt, .{ .match_stmt = .{
        .subject = subject,
        .cases = try cases.toOwnedSlice(self.allocator),
    } }, m_tok.line, m_tok.col);
}

// ── Patrones de `case` ──────────────────────────────────────────────────
// Se representan con los nodos de las expresiones a las que se parecen
// (desugar.zig los convierte en comprobaciones):
//   literal, `None`, `-1`       el literal
//   `x` / `_`                   identifier (captura / comodín)
//   `a.b`                       member (patrón de valor)
//   `[p, *r]`, `(p, q)`, `p, q` list / tuple (con star_expr)
//   `{"k": p, **r}`             dict (`**r`: una entrada cuya clave es un
//                               star_expr doble)
//   `C(p, k=q)`                 call (patrón de clase)
//   `p | q`                     binary_op .bit_or
//   `p as n`                    walrus_expr (n := p)

/// El patrón de un `case`: puede ser una secuencia abierta (`case a, b:`).
fn parsePatternTop(self: *Parser) ParseError!*Node {
    const first = try parsePattern(self);
    if (!self.check(.comma)) return first;
    var elems = std.ArrayList(*Node).empty;
    try elems.append(self.allocator, first);
    while (self.match(.comma)) {
        if (self.check(.colon) or self.check(.kw_if)) break;
        try elems.append(self.allocator, try parsePattern(self));
    }
    return self.newNode(.tuple, .{ .tuple = .{ .elements = try elems.toOwnedSlice(self.allocator) } }, first.line, first.col);
}

/// `or_pattern ['as' NAME]`
fn parsePattern(self: *Parser) ParseError!*Node {
    var p = try parseOrPattern(self);
    if (self.match(.kw_as)) {
        const nm = try self.expect(.identifier, "expected a name after 'as' in pattern");
        p = try self.newNode(.walrus_expr, .{ .walrus_expr = .{ .name = nm.lexeme, .value = p } }, nm.line, nm.col);
    }
    return p;
}

fn parseOrPattern(self: *Parser) ParseError!*Node {
    var left = try parseClosedPattern(self);
    while (self.check(.pipe)) {
        const t = self.advance();
        const right = try parseClosedPattern(self);
        left = try self.newNode(.binary_op, .{ .binary_op = .{ .op = .bit_or, .left = left, .right = right } }, t.line, t.col);
    }
    return left;
}

/// Los patrones de dentro de `[...]`, `(...)` y de los argumentos de una
/// clase, hasta `close`; un `*nombre` va como star_expr.
fn parsePatternList(self: *Parser, close: TokenKind, allow_star: bool) ParseError!std.ArrayList(*Node) {
    var elems = std.ArrayList(*Node).empty;
    while (!self.check(close)) {
        if (allow_star and self.check(.star)) {
            const st = self.advance();
            const nm = try self.expect(.identifier, "expected a name after '*' in pattern");
            const id = try self.newNode(.identifier, .{ .identifier = .{ .name = nm.lexeme } }, nm.line, nm.col);
            try elems.append(self.allocator, try self.newNode(.star_expr, .{ .star_expr = .{ .value = id } }, st.line, st.col));
        } else {
            try elems.append(self.allocator, try parsePattern(self));
        }
        if (!self.match(.comma)) break;
    }
    return elems;
}

fn parseClosedPattern(self: *Parser) ParseError!*Node {
    const t = self.peek();
    switch (t.kind) {
        .lbracket => {
            _ = self.advance();
            var elems = try parsePatternList(self, .rbracket, true);
            _ = try self.expect(.rbracket, "expected ']' to close the sequence pattern");
            return self.newNode(.list, .{ .list = .{ .elements = try elems.toOwnedSlice(self.allocator) } }, t.line, t.col);
        },
        .lparen => {
            _ = self.advance();
            if (self.match(.rparen)) return self.newNode(.tuple, .{ .tuple = .{ .elements = &.{} } }, t.line, t.col);
            const first = if (self.check(.star)) null else try parsePattern(self);
            // `(p)` es un grupo; `(p,)` y `(p, q)`, una secuencia.
            if (first) |f| if (self.match(.rparen)) return f;
            var elems = std.ArrayList(*Node).empty;
            if (first) |f| {
                try elems.append(self.allocator, f);
                _ = try self.expect(.comma, "expected ',' or ')' in pattern");
            }
            var rest = try parsePatternList(self, .rparen, true);
            try elems.appendSlice(self.allocator, rest.items);
            rest.deinit(self.allocator);
            _ = try self.expect(.rparen, "expected ')' to close the sequence pattern");
            return self.newNode(.tuple, .{ .tuple = .{ .elements = try elems.toOwnedSlice(self.allocator) } }, t.line, t.col);
        },
        .lbrace => {
            _ = self.advance();
            var entries = std.ArrayList(ast.DictEntry).empty;
            while (!self.check(.rbrace)) {
                if (self.check(.starstar)) {
                    const st = self.advance();
                    const nm = try self.expect(.identifier, "expected a name after '**' in pattern");
                    const id = try self.newNode(.identifier, .{ .identifier = .{ .name = nm.lexeme } }, nm.line, nm.col);
                    const key = try self.newNode(.star_expr, .{ .star_expr = .{ .value = id, .double = true } }, st.line, st.col);
                    const none = try self.newNode(.none_literal, .{ .none_literal = {} }, st.line, st.col);
                    try entries.append(self.allocator, .{ .key = key, .value = none });
                } else {
                    const key = try parseClosedPattern(self);
                    _ = try self.expect(.colon, "expected ':' in mapping pattern");
                    const val = try parsePattern(self);
                    try entries.append(self.allocator, .{ .key = key, .value = val });
                }
                if (!self.match(.comma)) break;
            }
            _ = try self.expect(.rbrace, "expected '}' to close the mapping pattern");
            return self.newNode(.dict, .{ .dict = .{ .entries = try entries.toOwnedSlice(self.allocator) } }, t.line, t.col);
        },
        .minus => {
            _ = self.advance();
            const lit = try self.parsePrimary();
            return self.newNode(.unary_op, .{ .unary_op = .{ .op = .neg, .operand = lit } }, t.line, t.col);
        },
        .identifier => {
            _ = self.advance();
            var node = try self.newNode(.identifier, .{ .identifier = .{ .name = t.lexeme } }, t.line, t.col);
            while (self.match(.dot)) {
                const nm = try self.expect(.identifier, "expected a name after '.' in pattern");
                node = try self.newNode(.member, .{ .member = .{ .target = node, .name = nm.lexeme } }, nm.line, nm.col);
            }
            if (self.check(.lparen)) {
                // Patrón de clase: `C(p, q, k=r)`.
                const lp = self.advance();
                var args = std.ArrayList(*Node).empty;
                var kwargs = std.ArrayList(ast.KwArg).empty;
                while (!self.check(.rparen)) {
                    if (self.check(.identifier) and self.peekAt(1).kind == .assign) {
                        const kn = self.advance().lexeme;
                        _ = self.advance(); // =
                        try kwargs.append(self.allocator, .{ .name = kn, .value = try parsePattern(self) });
                    } else {
                        try args.append(self.allocator, try parsePattern(self));
                    }
                    if (!self.match(.comma)) break;
                }
                _ = try self.expect(.rparen, "expected ')' to close the class pattern");
                return self.newNode(.call, .{ .call = .{
                    .callee = node,
                    .args = try args.toOwnedSlice(self.allocator),
                    .kwargs = try kwargs.toOwnedSlice(self.allocator),
                } }, lp.line, lp.col);
            }
            return node;
        },
        // Literales: números, cadenas (también concatenadas), None/True/False.
        else => return self.parsePrimary(),
    }
}

pub fn parseRaise(self: *Parser) ParseError!*Node {
    const r_tok = self.advance(); // raise
    var value: ?*Node = null;
    if (!self.check(.newline) and !self.check(.eof) and !self.check(.dedent)) {
        value = try self.parseExpression();
    }
    var cause: ?*Node = null;
    if (self.check(.kw_from)) {
        _ = self.advance(); // from
        cause = try self.parseExpression();
    }
    return self.newNode(.raise_stmt, .{ .raise_stmt = .{ .value = value, .cause = cause } }, r_tok.line, r_tok.col);
}

pub fn parseIf(self: *Parser) ParseError!*Node {
    const if_tok = self.advance(); // if
    const cond = try self.parseExpression();
    _ = try self.expect(.colon, "expected ':' after if condition");
    const then_body = try self.parseBlock();
    self.skipNewlines();

    var else_body: ?[]*Node = null;
    if (self.check(.kw_elif)) {
        // treat elif as nested if in else branch
        const nested = try self.parseIf();
        const arr = try self.allocator.alloc(*Node, 1);
        arr[0] = nested;
        else_body = arr;
    } else if (self.check(.kw_else)) {
        _ = self.advance();
        _ = try self.expect(.colon, "expected ':' after else");
        else_body = try self.parseBlock();
    }

    return self.newNode(.if_stmt, .{ .if_stmt = .{
        .cond = cond,
        .then_body = then_body,
        .else_body = else_body,
    } }, if_tok.line, if_tok.col);
}

pub fn parseWhile(self: *Parser) ParseError!*Node {
    const w_tok = self.advance();
    const cond = try self.parseExpression();
    _ = try self.expect(.colon, "expected ':' after while condition");
    const body = try self.parseBlock();
    const orelse_body = try parseLoopElse(self);
    return self.newNode(.while_stmt, .{ .while_stmt = .{
        .cond = cond,
        .body = body,
        .orelse_body = orelse_body,
    } }, w_tok.line, w_tok.col);
}

/// Un destino de `for`: un nombre o un grupo (`(a, b)`, `[a, *r]`) anidado.
const ForTarget = struct {
    name: []const u8 = "",
    group: ?[]ForTarget = null,
    star: bool = false,
    /// Un destino que no es un nombre (`obj.attr`, `xs[i]`): se le asigna.
    node: ?*Node = null,
};

fn parseForTargetItem(self: *Parser) ParseError!ForTarget {
    const star = self.match(.star);
    if (self.check(.lparen) or self.check(.lbracket)) {
        const close: TokenKind = if (self.check(.lparen)) .rparen else .rbracket;
        _ = self.advance();
        var items = std.ArrayList(ForTarget).empty;
        while (!self.check(close)) {
            try items.append(self.allocator, try parseForTargetItem(self));
            if (!self.match(.comma)) break;
        }
        _ = try self.expect(close, "expected ')' or ']' in loop target");
        return .{ .group = try items.toOwnedSlice(self.allocator), .star = star };
    }
    // `for st.lineno, line in ...`, `for xs[i] in ...`: un atributo o un
    // índice como destino.
    if (self.check(.identifier) and (self.peekAt(1).kind == .dot or self.peekAt(1).kind == .lbracket or self.peekAt(1).kind == .lparen)) {
        const n = try self.parsePostfix();
        return .{ .name = try std.fmt.allocPrint(self.allocator, "__for_tgt{d}_{d}", .{ n.line, n.col }), .star = star, .node = n };
    }
    const t = try self.expect(.identifier, "expected loop variable");
    return .{ .name = t.lexeme, .star = star };
}

/// `obj.attr = nombre` para cada destino de `targets` que no es un nombre
/// (recursivo en los grupos).
fn forNodeAssigns(self: *Parser, targets: []ForTarget, line: usize, col: usize, out: *std.ArrayList(*Node)) ParseError!void {
    for (targets) |t| {
        if (t.node) |n| {
            const v = try self.newNode(.identifier, .{ .identifier = .{ .name = t.name } }, line, col);
            try out.append(self.allocator, try self.newNode(.assign, .{ .assign = .{ .target = "", .value = v, .target_node = n } }, line, col));
        }
        if (t.group) |g| try forNodeAssigns(self, g, line, col, out);
    }
}

/// Las sentencias que reparten `src` entre `targets` (recursivo en los grupos).
fn lowerForTargets(self: *Parser, targets: []ForTarget, src_name: []const u8, line: usize, col: usize, depth: *usize, out: *std.ArrayList(*Node)) ParseError!void {
    // Los grupos anidados reciben primero un temporal.
    var names = try self.allocator.alloc([]const u8, targets.len);
    var star_index: ?usize = null;
    for (targets, 0..) |t, i| {
        if (t.star) star_index = i;
        if (t.group != null) {
            depth.* += 1;
            names[i] = try std.fmt.allocPrint(self.allocator, "{s}_{d}", .{ src_name, depth.* });
        } else names[i] = t.name;
    }
    if (star_index != null) {
        const src = try self.newNode(.identifier, .{ .identifier = .{ .name = src_name } }, line, col);
        const tu = try self.newNode(.tuple_unpack, .{ .tuple_unpack = .{ .targets = names, .value = src, .star_index = star_index } }, line, col);
        try out.append(self.allocator, tu);
    } else {
        for (names, 0..) |vn, idx| {
            const idx_node = try self.newNode(.int_literal, .{ .int_literal = .{ .text = try std.fmt.allocPrint(self.allocator, "{d}", .{idx}), .value = @intCast(idx) } }, line, col);
            const target_node = try self.newNode(.identifier, .{ .identifier = .{ .name = src_name } }, line, col);
            const index_node = try self.newNode(.index, .{ .index = .{ .target = target_node, .index = idx_node } }, line, col);
            try out.append(self.allocator, try self.newNode(.assign, .{ .assign = .{ .target = vn, .value = index_node } }, line, col));
        }
    }
    for (targets, 0..) |t, i| {
        if (t.group) |g| try lowerForTargets(self, g, names[i], line, col, depth, out);
    }
}

pub fn parseFor(self: *Parser) ParseError!*Node {
    const f_tok = self.advance(); // for
    // El destino: `x`, `a, b`, `a, *r`, `i, (a, b)`, `(x, [y, z])`...
    var targets = std.ArrayList(ForTarget).empty;
    try targets.append(self.allocator, try parseForTargetItem(self));
    while (self.match(.comma)) {
        if (self.check(.kw_in)) break;
        try targets.append(self.allocator, try parseForTargetItem(self));
    }
    _ = try self.expect(.kw_in, "expected 'in' in for loop");
    // `for g in first, second:` iterates the tuple.
    const iter = try self.parseExprList();
    _ = try self.expect(.colon, "expected ':' after for clause");
    const body = try self.parseBlock();
    const orelse_body = try parseLoopElse(self);
    // `for (a, b) in`: un único grupo es lo mismo que `for a, b in`.
    var tl = targets.items;
    if (tl.len == 1 and tl[0].group != null and !tl[0].star) tl = tl[0].group.?;
    if (tl.len == 1 and tl[0].group == null and !tl[0].star) {
        var b1 = std.ArrayList(*Node).empty;
        try forNodeAssigns(self, tl, f_tok.line, f_tok.col, &b1);
        try b1.appendSlice(self.allocator, body);
        return self.newNode(.for_stmt, .{ .for_stmt = .{
            .var_name = tl[0].name,
            .iter = iter,
            .body = try b1.toOwnedSlice(self.allocator),
            .orelse_body = orelse_body,
        } }, f_tok.line, f_tok.col);
    }
    // Varios destinos: el elemento va a `__unpack_for<línea>_<columna>` y se
    // reparte al principio del cuerpo. Un nombre por bucle: dos `for a, b in`
    // anidados con el mismo nombre se tapaban el uno al otro en el Zig
    // generado.
    const unpack_name = try std.fmt.allocPrint(self.allocator, "__unpack_for{d}_{d}", .{ f_tok.line, f_tok.col });
    var new_body = std.ArrayList(*Node).empty;
    var depth: usize = 0;
    try lowerForTargets(self, tl, unpack_name, f_tok.line, f_tok.col, &depth, &new_body);
    try forNodeAssigns(self, tl, f_tok.line, f_tok.col, &new_body);
    for (body) |st| try new_body.append(self.allocator, st);
    return self.newNode(.for_stmt, .{ .for_stmt = .{
        .var_name = unpack_name,
        .iter = iter,
        .body = try new_body.toOwnedSlice(self.allocator),
        .orelse_body = orelse_body,
    } }, f_tok.line, f_tok.col);
}

pub fn parseReturn(self: *Parser) ParseError!*Node {
    const r_tok = self.advance();
    var value: ?*Node = null;
    if (!self.check(.newline) and !self.check(.eof) and !self.check(.dedent)) {
        value = try self.parseExprList();
    }
    return self.newNode(.return_stmt, .{ .return_stmt = .{ .value = value } }, r_tok.line, r_tok.col);
}

pub fn parseImport(self: *Parser) ParseError!*Node {
    const i_tok = self.advance();
    const mod = try parseDottedName(self);
    var alias: ?[]const u8 = null;
    if (self.match(.kw_as)) {
        const al = try self.expect(.identifier, "expected name after 'as'");
        alias = al.lexeme;
    }
    // `import os, sys as s`: una sentencia por módulo (las demás, en cola).
    while (self.match(.comma)) {
        const m2 = try parseDottedName(self);
        var a2: ?[]const u8 = null;
        if (self.match(.kw_as)) a2 = (try self.expect(.identifier, "expected name after 'as'")).lexeme;
        try self.queued.append(self.allocator, try self.newNode(.import_stmt, .{ .import_stmt = .{ .module = m2, .alias = a2 } }, i_tok.line, i_tok.col));
    }
    return self.newNode(.import_stmt, .{ .import_stmt = .{ .module = mod, .alias = alias } }, i_tok.line, i_tok.col);
}

/// The `def`s in the blocks of a class-body statement (`if HAVE_X: def m`):
/// methods of the class; each leaves a `pass` in its place.
fn liftBlockMethods(self: *Parser, st: *Node, class_name: []const u8, methods: *std.ArrayList(*Node)) std.mem.Allocator.Error!void {
    const Body = struct {
        fn lift(p: *Parser, body: []*Node, cn: []const u8, ms: *std.ArrayList(*Node)) std.mem.Allocator.Error!void {
            for (body) |b| {
                if (b.kind == .function_def) {
                    const m = try p.allocator.create(Node);
                    m.* = b.*;
                    m.data.function_def.class_name = cn;
                    try ms.append(p.allocator, m);
                    b.* = .{ .kind = .pass_stmt, .line = b.line, .col = b.col, .file = b.file, .data = .{ .pass_stmt = {} } };
                } else try liftBlockMethods(p, b, cn, ms);
            }
        }
    };
    switch (st.kind) {
        .if_stmt => {
            try Body.lift(self, st.data.if_stmt.then_body, class_name, methods);
            if (st.data.if_stmt.else_body) |eb| try Body.lift(self, eb, class_name, methods);
        },
        .try_stmt => {
            const t = st.data.try_stmt;
            try Body.lift(self, t.body, class_name, methods);
            for (t.handlers) |h| try Body.lift(self, h.body, class_name, methods);
            if (t.except_body) |eb| try Body.lift(self, eb, class_name, methods);
            if (t.orelse_body) |ob| try Body.lift(self, ob, class_name, methods);
            if (t.finally_body) |fb| try Body.lift(self, fb, class_name, methods);
        },
        .with_stmt => try Body.lift(self, st.data.with_stmt.body, class_name, methods),
        else => {},
    }
}
