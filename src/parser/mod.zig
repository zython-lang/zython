//! The parser's entry point and shared state (`Parser`); statements and
//! expressions live in `stmt.zig` and `expr.zig` next to it.

const std = @import("std");
const lexer = @import("../lexer.zig");
const ast = @import("../ast.zig");

const Token = lexer.Token;
const TokenKind = lexer.TokenKind;
const Node = ast.Node;

// Sibling implementation files (Fase 0, 0.4 reorganization). See the
// delegating wrappers inside `Parser` for the mapping of each parse method.
const stmt = @import("stmt.zig");
const expr = @import("expr.zig");
const pattern = @import("pattern.zig");

pub const ParseError = error{
    UnexpectedToken,
    ExpectedExpression,
    ExpectedIndent,
    ExpectedColon,
    InvalidAssignTarget,
    InvalidNumber,
    Unsupported,
    OutOfMemory,
};

pub fn augOpFor(k: TokenKind) ?ast.BinOp {
    return switch (k) {
        .plus_assign => .add,
        .minus_assign => .sub,
        .star_assign => .mul,
        .slash_assign => .div,
        .slashslash_assign => .floordiv,
        .percent_assign => .mod,
        .starstar_assign => .pow,
        .ampersand_assign => .bit_and,
        .pipe_assign => .bit_or,
        .caret_assign => .bit_xor,
        .lshift_assign => .bit_lshift,
        .rshift_assign => .bit_rshift,
        .at_assign => .matmul,
        else => null,
    };
}

pub const ParseDiag = struct {
    msg: []const u8,
    line: usize,
    col: usize,
};

pub const Parser = struct {
    tokens: []Token,
    pos: usize = 0,
    allocator: std.mem.Allocator,
    err_msg: ?[]const u8 = null,
    err_line: usize = 0,
    err_col: usize = 0,
    /// When true, syntax errors are recorded into `errors` and parsing
    /// synchronizes to the next statement so all diagnostics in a file are
    /// reported at once (`zy check --json` / LSP).
    recover: bool = false,
    errors: std.ArrayList(ParseDiag) = .empty,
    // Set when a `yield` is parsed; consumed by the enclosing function def to
    // mark it as a generator. Saved/restored around nested defs.
    saw_yield: bool = false,
    /// Sentencias que vinieron en la misma línea que la última devuelta
    /// (`a = 1; b = 2`, `import os, sys`): quien lee un bloque las recoge
    /// justo detrás (stmt.zig: `takeQueued`).
    queued: std.ArrayList(*Node) = .empty,
    /// Classes nested in a class body, renamed and lifted: they go right
    /// before the statement that holds them (stmt.zig: `flushNested`).
    nested_before: std.ArrayList(*Node) = .empty,
    /// (outer class, nested name, lifted name, qualified name).
    nested_names: std.ArrayList([4][]const u8) = .empty,
    /// `from collections import namedtuple as nt`: the name it goes by.
    nt_alias: ?[]const u8 = null,

    pub fn init(allocator: std.mem.Allocator, tokens: []Token) Parser {
        return .{ .tokens = tokens, .allocator = allocator };
    }

    // Token-stream primitives. Made `pub` so the sibling files (parser/stmt.zig,
    // parser/expr.zig, parser/pattern.zig) can drive the parser as free
    // functions over `*Parser`. See the 0.4 reorganization note in mod.zig.
    pub fn peek(self: *Parser) Token {
        return self.tokens[self.pos];
    }

    pub fn peekKind(self: *Parser) TokenKind {
        return self.tokens[self.pos].kind;
    }

    pub fn peekAt(self: *Parser, off: usize) Token {
        const i = self.pos + off;
        if (i >= self.tokens.len) return self.tokens[self.tokens.len - 1];
        return self.tokens[i];
    }

    pub fn advance(self: *Parser) Token {
        const t = self.tokens[self.pos];
        if (self.pos < self.tokens.len - 1) self.pos += 1;
        return t;
    }

    pub fn check(self: *Parser, k: TokenKind) bool {
        return self.peekKind() == k;
    }

    pub fn match(self: *Parser, k: TokenKind) bool {
        if (self.check(k)) {
            _ = self.advance();
            return true;
        }
        return false;
    }

    pub fn fail(self: *Parser, msg: []const u8, comptime e: ParseError) ParseError {
        const t = self.peek();
        self.err_msg = msg;
        self.err_line = t.line;
        self.err_col = t.col;
        return e;
    }

    pub fn expect(self: *Parser, k: TokenKind, msg: []const u8) ParseError!Token {
        if (self.check(k)) return self.advance();
        return self.fail(msg, ParseError.UnexpectedToken);
    }

    pub fn newNode(self: *Parser, kind: ast.NodeKind, data: Node.Data, line: usize, col: usize) ParseError!*Node {
        const n = try self.allocator.create(Node);
        n.* = .{ .kind = kind, .data = data, .line = line, .col = col };
        return n;
    }

    pub fn skipNewlines(self: *Parser) void {
        while (self.check(.newline)) _ = self.advance();
    }

    // ---- delegating wrappers ----
    // The parser implementation is split across sibling files (Fase 0, 0.4):
    //   - stmt.zig    — program/block drivers, statement dispatch, control flow,
    //                   simple statements, imports, and function/class defs.
    //   - expr.zig    — the precedence-climbing expression chain, lambda, yield,
    //                   f-strings, comprehension clauses, decorators, literals.
    //   - pattern.zig — tuple-unpack targets and self-field collection.
    // Those are free functions over `*Parser`; the struct keeps these thin
    // delegating methods so internal/cross-file `self.parseXxx(...)` call sites
    // keep working. Token-stream primitives above remain on the struct.

    // stmt.zig
    pub fn parseProgram(self: *Parser) ParseError!*Node {
        return stmt.parseProgram(self);
    }
    pub fn parseBlock(self: *Parser) ParseError![]*Node {
        return stmt.parseBlock(self);
    }
    pub fn parseStatement(self: *Parser) ParseError!*Node {
        return stmt.parseStatement(self);
    }
    pub fn parseWith(self: *Parser) ParseError!*Node {
        return stmt.parseWith(self);
    }
    pub fn parseGlobal(self: *Parser) ParseError!*Node {
        return stmt.parseGlobal(self);
    }
    pub fn parseNonlocal(self: *Parser) ParseError!*Node {
        return stmt.parseNonlocal(self);
    }
    pub fn parseDel(self: *Parser) ParseError!*Node {
        return stmt.parseDel(self);
    }
    pub fn parseAssert(self: *Parser) ParseError!*Node {
        return stmt.parseAssert(self);
    }
    pub fn parseFromImport(self: *Parser) ParseError!*Node {
        return stmt.parseFromImport(self);
    }
    pub fn parseSimpleStatement(self: *Parser) ParseError!*Node {
        return stmt.parseSimpleStatement(self);
    }
    pub fn parseParamList(self: *Parser) ParseError![]ast.Param {
        return stmt.parseParamList(self);
    }
    pub fn parseTypeAnnotation(self: *Parser) ParseError![]const u8 {
        return stmt.parseTypeAnnotation(self);
    }
    pub fn parseFunctionDef(self: *Parser) ParseError!*Node {
        return stmt.parseFunctionDef(self);
    }
    pub fn parseFunctionDefWith(self: *Parser, decorators: []*Node) ParseError!*Node {
        return stmt.parseFunctionDefWith(self, decorators);
    }
    pub fn parseClass(self: *Parser) ParseError!*Node {
        return stmt.parseClass(self);
    }
    pub fn parseClassWith(self: *Parser, decorators: []*Node) ParseError!*Node {
        return stmt.parseClassWith(self, decorators);
    }
    pub fn checkDecoratorStart(self: *Parser) bool {
        return stmt.checkDecoratorStart(self);
    }
    pub fn parseTry(self: *Parser) ParseError!*Node {
        return stmt.parseTry(self);
    }
    pub fn parseRaise(self: *Parser) ParseError!*Node {
        return stmt.parseRaise(self);
    }
    pub fn parseMatch(self: *Parser) ParseError!*Node {
        return stmt.parseMatch(self);
    }
    pub fn looksLikeMatchStatement(self: *Parser) bool {
        return stmt.looksLikeMatchStatement(self);
    }
    pub fn parseIf(self: *Parser) ParseError!*Node {
        return stmt.parseIf(self);
    }
    pub fn parseWhile(self: *Parser) ParseError!*Node {
        return stmt.parseWhile(self);
    }
    pub fn parseFor(self: *Parser) ParseError!*Node {
        return stmt.parseFor(self);
    }
    pub fn parseReturn(self: *Parser) ParseError!*Node {
        return stmt.parseReturn(self);
    }
    pub fn parseImport(self: *Parser) ParseError!*Node {
        return stmt.parseImport(self);
    }

    // pattern.zig
    pub fn isTupleUnpackTarget(self: *Parser) bool {
        return pattern.isTupleUnpackTarget(self);
    }
    pub fn parseTupleUnpack(self: *Parser) ParseError!*Node {
        return pattern.parseTupleUnpack(self);
    }
    pub fn collectSelfFields(self: *Parser, body: []*Node, fields: *std.ArrayList([]const u8)) ParseError!void {
        return pattern.collectSelfFields(self, body, fields);
    }

    // expr.zig
    pub fn parseExprList(self: *Parser) ParseError!*Node {
        return expr.parseExprList(self);
    }

    pub fn parseExpression(self: *Parser) ParseError!*Node {
        return expr.parseExpression(self);
    }
    pub fn parseYield(self: *Parser) ParseError!*Node {
        return expr.parseYield(self);
    }
    pub fn parseLambda(self: *Parser) ParseError!*Node {
        return expr.parseLambda(self);
    }
    pub fn parseOr(self: *Parser) ParseError!*Node {
        return expr.parseOr(self);
    }
    pub fn parseAnd(self: *Parser) ParseError!*Node {
        return expr.parseAnd(self);
    }
    pub fn parseNot(self: *Parser) ParseError!*Node {
        return expr.parseNot(self);
    }
    pub fn parseBitOr(self: *Parser) ParseError!*Node {
        return expr.parseBitOr(self);
    }
    pub fn parseBitXor(self: *Parser) ParseError!*Node {
        return expr.parseBitXor(self);
    }
    pub fn parseBitAnd(self: *Parser) ParseError!*Node {
        return expr.parseBitAnd(self);
    }
    pub fn parseShift(self: *Parser) ParseError!*Node {
        return expr.parseShift(self);
    }
    pub fn parseComparison(self: *Parser) ParseError!*Node {
        return expr.parseComparison(self);
    }
    pub fn parseAdditive(self: *Parser) ParseError!*Node {
        return expr.parseAdditive(self);
    }
    pub fn parseMultiplicative(self: *Parser) ParseError!*Node {
        return expr.parseMultiplicative(self);
    }
    pub fn parseUnary(self: *Parser) ParseError!*Node {
        return expr.parseUnary(self);
    }
    pub fn parsePower(self: *Parser) ParseError!*Node {
        return expr.parsePower(self);
    }
    pub fn parsePostfix(self: *Parser) ParseError!*Node {
        return expr.parsePostfix(self);
    }
    pub fn parsePrimary(self: *Parser) ParseError!*Node {
        return expr.parsePrimary(self);
    }
    pub fn parseCompClauses(self: *Parser, heads: []const *Node) ParseError![]ast.CompClause {
        return expr.parseCompClauses(self, heads);
    }
    pub fn parseDecorators(self: *Parser) ParseError![]*Node {
        return expr.parseDecorators(self);
    }
    pub fn parseFString(self: *Parser, tok: lexer.Token) ParseError!*Node {
        return expr.parseFString(self, tok);
    }
};

// ====================== TESTS ======================

const testing = std.testing;

fn parseSrc(a: std.mem.Allocator, src: []const u8) !*Node {
    var lex = lexer.Lexer.init(a, src);
    const toks = try lex.tokenize();
    var p = Parser.init(a, toks);
    return p.parseProgram();
}

test "parse assignment" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const prog = try parseSrc(a, "x = 5");
    try testing.expectEqual(ast.NodeKind.program, prog.kind);
    const body = prog.data.program.body;
    try testing.expectEqual(@as(usize, 1), body.len);
    try testing.expectEqual(ast.NodeKind.assign, body[0].kind);
    try testing.expectEqualStrings("x", body[0].data.assign.target);
    try testing.expectEqual(ast.NodeKind.int_literal, body[0].data.assign.value.kind);
    try testing.expectEqual(@as(i128, 5), body[0].data.assign.value.data.int_literal.value);
}

test "parse binary precedence" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const prog = try parseSrc(a, "z = 1 + 2 * 3");
    const val = prog.data.program.body[0].data.assign.value;
    try testing.expectEqual(ast.NodeKind.binary_op, val.kind);
    try testing.expectEqual(ast.BinOp.add, val.data.binary_op.op);
    // right side should be 2 * 3
    const right = val.data.binary_op.right;
    try testing.expectEqual(ast.BinOp.mul, right.data.binary_op.op);
}

test "parse function def" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def add(a, b):
        \\    return a + b
    ;
    const prog = try parseSrc(a, src);
    const fd = prog.data.program.body[0];
    try testing.expectEqual(ast.NodeKind.function_def, fd.kind);
    try testing.expectEqualStrings("add", fd.data.function_def.name);
    try testing.expectEqual(@as(usize, 2), fd.data.function_def.params.len);
    try testing.expectEqual(@as(usize, 1), fd.data.function_def.body.len);
    try testing.expectEqual(ast.NodeKind.return_stmt, fd.data.function_def.body[0].kind);
}

test "parse if else" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\if x > 0:
        \\    y = 1
        \\else:
        \\    y = 2
    ;
    const prog = try parseSrc(a, src);
    const node = prog.data.program.body[0];
    try testing.expectEqual(ast.NodeKind.if_stmt, node.kind);
    try testing.expect(node.data.if_stmt.else_body != null);
    try testing.expectEqual(@as(usize, 1), node.data.if_stmt.then_body.len);
}

test "parse while" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\while x < 10:
        \\    x = x + 1
    ;
    const prog = try parseSrc(a, src);
    try testing.expectEqual(ast.NodeKind.while_stmt, prog.data.program.body[0].kind);
}

test "parse for" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\for item in items:
        \\    total = total + item
    ;
    const prog = try parseSrc(a, src);
    const node = prog.data.program.body[0];
    try testing.expectEqual(ast.NodeKind.for_stmt, node.kind);
    try testing.expectEqualStrings("item", node.data.for_stmt.var_name);
}

test "parse list literal" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const prog = try parseSrc(a, "nums = [1, 2, 3, 4]");
    const val = prog.data.program.body[0].data.assign.value;
    try testing.expectEqual(ast.NodeKind.list, val.kind);
    try testing.expectEqual(@as(usize, 4), val.data.list.elements.len);
}

test "parse call and member and index" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const prog = try parseSrc(a, "r = math.sqrt(16)");
    const val = prog.data.program.body[0].data.assign.value;
    try testing.expectEqual(ast.NodeKind.call, val.kind);
    try testing.expectEqual(ast.NodeKind.member, val.data.call.callee.kind);

    const prog2 = try parseSrc(a, "x = items[0]");
    const v2 = prog2.data.program.body[0].data.assign.value;
    try testing.expectEqual(ast.NodeKind.index, v2.kind);
}

test "parse import" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const prog = try parseSrc(a, "import math");
    const node = prog.data.program.body[0];
    try testing.expectEqual(ast.NodeKind.import_stmt, node.kind);
    try testing.expectEqualStrings("math", node.data.import_stmt.module);
}

test "parse unary not and neg" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const prog = try parseSrc(a, "x = not True");
    const val = prog.data.program.body[0].data.assign.value;
    try testing.expectEqual(ast.NodeKind.unary_op, val.kind);
    try testing.expectEqual(ast.UnOp.not, val.data.unary_op.op);

    const prog2 = try parseSrc(a, "y = -5");
    const v2 = prog2.data.program.body[0].data.assign.value;
    try testing.expectEqual(ast.NodeKind.unary_op, v2.kind);
    try testing.expectEqual(ast.UnOp.neg, v2.data.unary_op.op);
}

test "parse nested fib" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def fib(n):
        \\    if n < 2:
        \\        return n
        \\    return fib(n - 1) + fib(n - 2)
    ;
    const prog = try parseSrc(a, src);
    const fd = prog.data.program.body[0];
    try testing.expectEqual(ast.NodeKind.function_def, fd.kind);
    try testing.expectEqual(@as(usize, 2), fd.data.function_def.body.len);
}

test "parse varargs and kwargs and defaults" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def f(a, b=2, *args, **kwargs):
        \\    return a
    ;
    const prog = try parseSrc(a, src);
    const params = prog.data.program.body[0].data.function_def.params;
    try testing.expectEqual(@as(usize, 4), params.len);
    try testing.expect(params[1].default != null); // b=2
    try testing.expect(params[2].is_vararg); // *args
    try testing.expect(params[3].is_kwarg); // **kwargs
    try testing.expectEqualStrings("args", params[2].name);
    try testing.expectEqualStrings("kwargs", params[3].name);
}

test "parse multiple inheritance bases" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\class C(A, B, Mixin):
        \\    pass
    ;
    const prog = try parseSrc(a, src);
    const cd = prog.data.program.body[0].data.class_def;
    try testing.expectEqual(@as(usize, 3), cd.bases.len);
    try testing.expectEqualStrings("A", cd.bases[0]);
    try testing.expectEqualStrings("B", cd.bases[1]);
    try testing.expectEqualStrings("Mixin", cd.bases[2]);
    try testing.expectEqualStrings("A", cd.base.?); // first base preserved
}

test "parse decorators on def and class" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\@staticmethod
        \\@trace(level)
        \\def f():
        \\    return 1
    ;
    const prog = try parseSrc(a, src);
    const fd = prog.data.program.body[0].data.function_def;
    try testing.expectEqual(@as(usize, 2), fd.decorators.len);
    try testing.expectEqual(ast.NodeKind.identifier, fd.decorators[0].kind);
    try testing.expectEqualStrings("staticmethod", fd.decorators[0].data.identifier.name);
    try testing.expectEqual(ast.NodeKind.call, fd.decorators[1].kind); // trace(level)

    const src2 =
        \\@register
        \\class C:
        \\    pass
    ;
    const prog2 = try parseSrc(a, src2);
    const cd = prog2.data.program.body[0].data.class_def;
    try testing.expectEqual(@as(usize, 1), cd.decorators.len);
    try testing.expectEqualStrings("register", cd.decorators[0].data.identifier.name);
}

test "parse lambda expression" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def main():
        \\    f = lambda x, y: x + y
        \\    return f
    ;
    const prog = try parseSrc(a, src);
    const body = prog.data.program.body[0].data.function_def.body;
    const lam = body[0].data.assign.value;
    try testing.expectEqual(ast.NodeKind.lambda_expr, lam.kind);
    try testing.expectEqual(@as(usize, 2), lam.data.lambda_expr.params.len);
    try testing.expectEqualStrings("x", lam.data.lambda_expr.params[0].name);
    try testing.expectEqualStrings("y", lam.data.lambda_expr.params[1].name);
    try testing.expectEqual(ast.NodeKind.binary_op, lam.data.lambda_expr.body.kind);
}

test "parse yield from" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def outer():
        \\    yield from inner()
        \\    yield 3
    ;
    const prog = try parseSrc(a, src);
    const fd = prog.data.program.body[0].data.function_def;
    try testing.expect(fd.is_generator);
    const first = fd.body[0].data.expr_stmt.expr;
    try testing.expectEqual(ast.NodeKind.yield_expr, first.kind);
    try testing.expect(first.data.yield_expr.is_from);
    try testing.expect(first.data.yield_expr.value != null);
    // The second statement is a plain `yield 3`.
    const second = fd.body[1].data.expr_stmt.expr;
    try testing.expectEqual(ast.NodeKind.yield_expr, second.kind);
    try testing.expect(!second.data.yield_expr.is_from);
}

test "parse star args and double star kwargs in call" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def main():
        \\    f(*args, **kwargs)
    ;
    const prog = try parseSrc(a, src);
    const call = prog.data.program.body[0].data.function_def.body[0].data.expr_stmt.expr;
    try testing.expectEqual(ast.NodeKind.call, call.kind);
    try testing.expect(call.data.call.star_args != null);
    try testing.expect(call.data.call.star_kwargs != null);
    try testing.expectEqualStrings("args", call.data.call.star_args.?.data.identifier.name);
    try testing.expectEqualStrings("kwargs", call.data.call.star_kwargs.?.data.identifier.name);
}

test "parse yield as expression assignment" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def gen():
        \\    x = yield 1
        \\    yield x
    ;
    const prog = try parseSrc(a, src);
    const fd = prog.data.program.body[0].data.function_def;
    try testing.expect(fd.is_generator);
    // First statement: `x = yield 1` — an assign whose value is a yield_expr.
    const assign = fd.body[0];
    try testing.expectEqual(ast.NodeKind.assign, assign.kind);
    try testing.expectEqualStrings("x", assign.data.assign.target);
    try testing.expectEqual(ast.NodeKind.yield_expr, assign.data.assign.value.kind);
}
