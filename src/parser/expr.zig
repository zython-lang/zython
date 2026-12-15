// Expression parsing for the recursive-descent parser: the precedence-climbing
// chain (parseExpression -> parseOr -> ... -> parsePower -> parsePostfix ->
// parsePrimary), plus `lambda`, `yield`, f-string interpolation, comprehension
// clauses, decorator stacks, and the numeric literal helpers. Extracted from
// parser/mod.zig as part of the Fase 0 (0.4) reorganization. These are free
// functions over `*Parser`; the struct in mod.zig keeps thin delegating methods
// so existing `self.parseXxx(...)` call sites (here and in the sibling files)
// keep working. Token-stream primitives (peek/advance/check/match/expect/
// newNode/fail/skipNewlines) live on the struct and are `pub`.
const std = @import("std");
const lexer = @import("../lexer.zig");
const ast = @import("../ast.zig");

const Node = ast.Node;
const parser = @import("mod.zig");
const Parser = parser.Parser;
const ParseError = parser.ParseError;

// ---------- Expressions (precedence climbing) ----------

/// Una lista de expresiones separadas por comas **sin paréntesis**, que en la
/// gramática de Python es una tupla: `return a, b`, `x = 1, 2`, `yield a, b`.
/// Los paréntesis son opcionales ahí, no parte del valor, así que el sitio que
/// admite un `expression_list` llama a esto y no a `parseExpression`.
pub fn parseExprList(self: *Parser) ParseError!*Node {
    // (`return *specs, opts`: an unpacked iterable among the items too.)
    const first = if (self.check(.star)) try parseStarElement(self) else try parseExpression(self);
    if (!self.check(.comma)) return first;
    var elems = std.ArrayList(*Node).empty;
    try elems.append(self.allocator, first);
    while (self.match(.comma)) {
        // Coma final: `return a,` es la tupla de un elemento.
        if (self.check(.newline) or self.check(.eof) or self.check(.dedent) or
            self.check(.assign) or self.check(.rparen) or self.check(.rbracket) or self.check(.colon)) break;
        try elems.append(self.allocator, try parseStarElement(self));
    }
    const slice = try elems.toOwnedSlice(self.allocator);
    return self.newNode(.tuple, .{ .tuple = .{ .elements = slice } }, first.line, first.col);
}

pub fn parseExpression(self: *Parser) ParseError!*Node {
    if (self.check(.kw_lambda)) return self.parseLambda();
    if (self.check(.kw_yield)) return self.parseYield();
    const val = try self.parseOr();
    // Ternary: `val if cond else alt`
    if (self.check(.kw_if)) {
        const t = self.advance(); // if
        const cond = try self.parseOr();
        _ = try self.expect(.kw_else, "expected 'else' in ternary expression");
        const alt = try self.parseExpression();
        return self.newNode(.if_expr, .{ .if_expr = .{ .cond = cond, .then_val = val, .else_val = alt } }, t.line, t.col);
    }
    return val;
}

/// Parse `yield [from] [expr]`. Marks the enclosing function as a generator.
/// `yield from expr` delegates to a sub-iterable (is_from = true).
/// A bare `yield` (followed by newline/`)`/`,`) yields None.
pub fn parseYield(self: *Parser) ParseError!*Node {
    const y_tok = self.advance(); // yield
    self.saw_yield = true;
    // `yield from expr`
    if (self.check(.kw_from)) {
        _ = self.advance(); // from
        const sub = try self.parseExpression();
        return self.newNode(.yield_expr, .{ .yield_expr = .{ .value = sub, .is_from = true } }, y_tok.line, y_tok.col);
    }
    var value: ?*Node = null;
    if (!self.check(.newline) and !self.check(.rparen) and
        !self.check(.comma) and !self.check(.eof) and !self.check(.dedent))
    {
        // `yield a, b` yields the tuple.
        value = try parseExprList(self);
    }
    return self.newNode(.yield_expr, .{ .yield_expr = .{ .value = value } }, y_tok.line, y_tok.col);
}

/// Parse `lambda [params]: expr`. Parameters are comma-separated and have no
/// surrounding parentheses; the body is a single expression.
pub fn parseLambda(self: *Parser) ParseError!*Node {
    const lam_tok = self.advance(); // lambda
    var params = std.ArrayList(ast.Param).empty;
    if (!self.check(.colon)) {
        // After `*` or `*args`, parameters are keyword-only; `/` ends the
        // positional-only ones.
        var kw_only = false;
        while (true) {
            var is_vararg = false;
            var is_kwarg = false;
            if (self.match(.starstar)) {
                is_kwarg = true;
            } else if (self.match(.star)) {
                // A bare `*`: no `*args`, the rest by keyword only.
                if (self.check(.comma)) {
                    kw_only = true;
                    _ = self.advance();
                    continue;
                }
                is_vararg = true;
            } else if (self.match(.slash)) {
                for (params.items) |*p| p.pos_only = true;
                if (!self.match(.comma)) break;
                continue;
            }
            const p_tok = try self.expect(.identifier, "expected lambda parameter name");
            var default: ?*Node = null;
            if (!is_vararg and !is_kwarg and self.match(.assign)) {
                default = try self.parseExpression();
            }
            try params.append(self.allocator, .{
                .name = p_tok.lexeme,
                .is_vararg = is_vararg,
                .is_kwarg = is_kwarg,
                .default = default,
                .kw_only = kw_only and !is_vararg and !is_kwarg,
            });
            if (is_vararg) kw_only = true;
            if (!self.match(.comma)) break;
        }
    }
    _ = try self.expect(.colon, "expected ':' in lambda");
    // (A `yield` in it makes the lambda a generator, not the function
    // around it: desugar `genLambda`.)
    const saved_saw_yield = self.saw_yield;
    const body = try self.parseExpression();
    self.saw_yield = saved_saw_yield;
    return self.newNode(.lambda_expr, .{ .lambda_expr = .{
        .params = try params.toOwnedSlice(self.allocator),
        .body = body,
    } }, lam_tok.line, lam_tok.col);
}

pub fn parseOr(self: *Parser) ParseError!*Node {
    var left = try self.parseAnd();
    while (self.check(.kw_or)) {
        const t = self.advance();
        const right = try self.parseAnd();
        left = try self.newNode(.binary_op, .{ .binary_op = .{
            .op = .logic_or,
            .left = left,
            .right = right,
        } }, t.line, t.col);
    }
    return left;
}

pub fn parseAnd(self: *Parser) ParseError!*Node {
    var left = try self.parseNot();
    while (self.check(.kw_and)) {
        const t = self.advance();
        const right = try self.parseNot();
        left = try self.newNode(.binary_op, .{ .binary_op = .{
            .op = .logic_and,
            .left = left,
            .right = right,
        } }, t.line, t.col);
    }
    return left;
}

pub fn parseNot(self: *Parser) ParseError!*Node {
    if (self.check(.kw_not)) {
        const t = self.advance();
        const operand = try self.parseNot();
        return self.newNode(.unary_op, .{ .unary_op = .{ .op = .not, .operand = operand } }, t.line, t.col);
    }
    return self.parseComparison();
}

pub fn parseBitOr(self: *Parser) ParseError!*Node {
    var left = try self.parseBitXor();
    while (self.check(.pipe)) {
        const t = self.advance();
        const right = try self.parseBitXor();
        left = try self.newNode(.binary_op, .{ .binary_op = .{ .op = .bit_or, .left = left, .right = right } }, t.line, t.col);
    }
    return left;
}

pub fn parseBitXor(self: *Parser) ParseError!*Node {
    var left = try self.parseBitAnd();
    while (self.check(.caret)) {
        const t = self.advance();
        const right = try self.parseBitAnd();
        left = try self.newNode(.binary_op, .{ .binary_op = .{ .op = .bit_xor, .left = left, .right = right } }, t.line, t.col);
    }
    return left;
}

pub fn parseBitAnd(self: *Parser) ParseError!*Node {
    var left = try self.parseShift();
    while (self.check(.ampersand)) {
        const t = self.advance();
        const right = try self.parseShift();
        left = try self.newNode(.binary_op, .{ .binary_op = .{ .op = .bit_and, .left = left, .right = right } }, t.line, t.col);
    }
    return left;
}

pub fn parseShift(self: *Parser) ParseError!*Node {
    var left = try self.parseAdditive();
    while (true) {
        const op: ?ast.BinOp = switch (self.peekKind()) {
            .lshift => .bit_lshift,
            .rshift => .bit_rshift,
            else => null,
        };
        if (op == null) break;
        const t = self.advance();
        const right = try self.parseAdditive();
        left = try self.newNode(.binary_op, .{ .binary_op = .{ .op = op.?, .left = left, .right = right } }, t.line, t.col);
    }
    return left;
}

pub fn parseComparison(self: *Parser) ParseError!*Node {
    const first = try self.parseBitOr();
    // Collect all chained comparison operators.
    var operands = std.ArrayList(*Node).empty;
    var ops = std.ArrayList(ast.BinOp).empty;
    try operands.append(self.allocator, first);
    while (true) {
        var op: ?ast.BinOp = switch (self.peekKind()) {
            .eq => .eq,
            .neq => .neq,
            .lt => .lt,
            .gt => .gt,
            .le => .le,
            .ge => .ge,
            .kw_in => .in,
            .kw_is => .is,
            else => null,
        };
        // Handle multi-word operators: `not in`, `is not`.
        if (op == null and self.check(.kw_not) and self.peekAt(1).kind == .kw_in) {
            _ = self.advance(); // not
            op = .not_in;
        } else if (op != null and op.? == .is and self.peekAt(1).kind == .kw_not) {
            _ = self.advance(); // is
            op = .is_not;
        }
        if (op == null) break;
        const t = self.advance();
        const right = try self.parseBitOr();
        try ops.append(self.allocator, op.?);
        try operands.append(self.allocator, right);
        _ = t;
    }
    if (ops.items.len == 0) return operands.items[0];
    if (ops.items.len == 1) {
        // Simple binary comparison — keep existing path.
        return self.newNode(.binary_op, .{ .binary_op = .{
            .op = ops.items[0],
            .left = operands.items[0],
            .right = operands.items[1],
        } }, operands.items[0].line, operands.items[0].col);
    }
    // Chained comparison.
    const op_slice = try ops.toOwnedSlice(self.allocator);
    const operand_slice = try operands.toOwnedSlice(self.allocator);
    return self.newNode(.chained_cmp, .{ .chained_cmp = .{
        .operands = operand_slice,
        .ops = op_slice,
    } }, operand_slice[0].line, operand_slice[0].col);
}

pub fn parseAdditive(self: *Parser) ParseError!*Node {
    var left = try self.parseMultiplicative();
    while (true) {
        const op: ?ast.BinOp = switch (self.peekKind()) {
            .plus => .add,
            .minus => .sub,
            else => null,
        };
        if (op == null) break;
        const t = self.advance();
        const right = try self.parseMultiplicative();
        left = try self.newNode(.binary_op, .{ .binary_op = .{
            .op = op.?,
            .left = left,
            .right = right,
        } }, t.line, t.col);
    }
    return left;
}

pub fn parseMultiplicative(self: *Parser) ParseError!*Node {
    var left = try self.parseUnary();
    while (true) {
        const op: ?ast.BinOp = switch (self.peekKind()) {
            .star => .mul,
            .slash => .div,
            .slashslash => .floordiv,
            .percent => .mod,
            // `a @ b`: el lexer lo da como el `@` de los decoradores; en medio
            // de una expresión es el producto de matrices.
            .at_decorator => .matmul,
            else => null,
        };
        if (op == null) break;
        const t = self.advance();
        const right = try self.parseUnary();
        left = try self.newNode(.binary_op, .{ .binary_op = .{
            .op = op.?,
            .left = left,
            .right = right,
        } }, t.line, t.col);
    }
    return left;
}

/// `asyncio.gather(f(), g())` / `asyncio.run(main())`: las llamadas de los
/// argumentos se lanzan como tareas, no son valores corrutina.
pub fn markTaskArgs(call: *Node) void {
    const c = call.data.call;
    const name = switch (c.callee.kind) {
        .member => c.callee.data.member.name,
        .identifier => c.callee.data.identifier.name,
        else => return,
    };
    // `wait_for(f(x), plazo)`: la corrutina es el primero.
    if (std.mem.eql(u8, name, "wait_for")) {
        if (c.args.len > 0 and c.args[0].kind == .call) c.args[0].data.call.direct = true;
        return;
    }
    if (!std.mem.eql(u8, name, "gather") and !std.mem.eql(u8, name, "run")) return;
    for (c.args) |a| {
        if (a.kind == .call) a.data.call.direct = true;
    }
}

/// ¿Empieza aquí una cláusula `for` de una comprensión? Una `async for`
/// (`[x async for x in agen()]`) recorre igual el generador asíncrono.
fn checkFor(self: *Parser) bool {
    if (self.check(.identifier) and std.mem.eql(u8, self.peekAt(0).lexeme, "async") and self.peekAt(1).kind == .kw_for) _ = self.advance();
    return self.check(.kw_for);
}

pub fn parseUnary(self: *Parser) ParseError!*Node {
    // `await x` se lee como la llamada `__zy_await(x)` (ver rt_async.zig):
    // así no hace falta un nodo nuevo en todas las fases.
    if (self.check(.identifier) and std.mem.eql(u8, self.peekAt(0).lexeme, "await")) {
        const nk = self.peekAt(1).kind;
        if (nk == .identifier or nk == .lparen or nk == .lbracket) {
            const t = self.advance();
            const operand = try self.parseUnary();
            // `await f(x)`: la corrutina corre aquí mismo, no es un valor. Y
            // `await asyncio.gather(f(), g())`: tampoco las de dentro.
            if (operand.kind == .call) {
                operand.data.call.direct = true;
                markTaskArgs(operand);
            }
            const callee = try self.newNode(.identifier, .{ .identifier = .{ .name = "__zy_await" } }, t.line, t.col);
            const args = try self.allocator.alloc(*Node, 1);
            args[0] = operand;
            return self.newNode(.call, .{ .call = .{ .callee = callee, .args = args } }, t.line, t.col);
        }
    }
    if (self.check(.minus)) {
        const t = self.advance();
        const operand = try self.parseUnary();
        return self.newNode(.unary_op, .{ .unary_op = .{ .op = .neg, .operand = operand } }, t.line, t.col);
    }
    if (self.check(.tilde)) {
        const t = self.advance();
        const operand = try self.parseUnary();
        return self.newNode(.unary_op, .{ .unary_op = .{ .op = .bit_not, .operand = operand } }, t.line, t.col);
    }
    // `+x`: a number literal is itself; anything else the operator (an
    // object's `__pos__`).
    if (self.check(.plus)) {
        const t = self.advance();
        const operand = try self.parseUnary();
        if (operand.kind == .int_literal or operand.kind == .float_literal) return operand;
        return self.newNode(.unary_op, .{ .unary_op = .{ .op = .pos, .operand = operand } }, t.line, t.col);
    }
    return self.parsePower();
}

/// Exponentiation binds tighter than unary on the right (Python: -2**2 == -4),
/// and is right-associative (2**3**2 == 2**9).
pub fn parsePower(self: *Parser) ParseError!*Node {
    const base = try self.parsePostfix();
    if (self.check(.starstar)) {
        const t = self.advance();
        const exp = try self.parseUnary(); // right-assoc, allows -exponent
        return self.newNode(.binary_op, .{ .binary_op = .{
            .op = .pow,
            .left = base,
            .right = exp,
        } }, t.line, t.col);
    }
    return base;
}

pub fn parsePostfix(self: *Parser) ParseError!*Node {
    var expr = try self.parsePrimary();
    while (true) {
        switch (self.peekKind()) {
            .lparen => {
                const t = self.advance();
                var args = std.ArrayList(*Node).empty;
                var kwargs = std.ArrayList(ast.KwArg).empty;
                var star_args: ?*Node = null;
                var star_kwargs: ?*Node = null;
                // Positionals after a `*xs` (and more `*ys`): `f(*xs, 9)` is
                // `f(*[*xs, 9])`, in that order.
                var after_star = std.ArrayList(*Node).empty;
                if (!self.check(.rparen)) {
                    while (true) {
                        // A trailing comma before `)` ends the argument list.
                        if (self.check(.rparen)) break;
                        if (self.check(.starstar)) {
                            _ = self.advance();
                            star_kwargs = try self.parseExpression();
                        } else if (self.check(.star)) {
                            const st = self.advance();
                            const v = try self.parseExpression();
                            if (star_args == null) {
                                star_args = v;
                            } else {
                                const se = try self.newNode(.star_expr, .{ .star_expr = .{ .value = v } }, st.line, st.col);
                                try after_star.append(self.allocator, se);
                            }
                        } else if (self.check(.identifier) and self.peekAt(1).kind == .assign) {
                            // keyword argument: name=value
                            const kname = self.advance().lexeme;
                            _ = self.advance(); // =
                            const kval = try self.parseExpression();
                            try kwargs.append(self.allocator, .{ .name = kname, .value = kval });
                        } else {
                            const arg = try self.parseExpression();
                            // Generator expression: `f(expr for x in iter [if cond])`
                            // Treat as a list comprehension passed as argument.
                            if (checkFor(self)) {
                                const clauses = try self.parseCompClauses(&.{arg});
                                const genexpr = try self.newNode(.list_comp, .{ .list_comp = .{
                                    .element = arg,
                                    .clauses = clauses,
                                    .is_gen = true,
                                } }, arg.line, arg.col);
                                try args.append(self.allocator, genexpr);
                                // Generator expression consumes the whole arg list.
                                break;
                            }
                            if (star_args != null) try after_star.append(self.allocator, arg) else try args.append(self.allocator, arg);
                        }
                        if (!self.match(.comma)) break;
                    }
                }
                if (after_star.items.len > 0) {
                    const first = star_args.?;
                    const se0 = try self.newNode(.star_expr, .{ .star_expr = .{ .value = first } }, first.line, first.col);
                    try after_star.insert(self.allocator, 0, se0);
                    star_args = try self.newNode(.list, .{ .list = .{ .elements = try after_star.toOwnedSlice(self.allocator) } }, first.line, first.col);
                }
                _ = try self.expect(.rparen, "expected ')' after arguments");
                const slice = try args.toOwnedSlice(self.allocator);
                const kslice = try kwargs.toOwnedSlice(self.allocator);
                expr = try self.newNode(.call, .{ .call = .{
                    .callee = expr,
                    .args = slice,
                    .kwargs = kslice,
                    .star_args = star_args,
                    .star_kwargs = star_kwargs,
                } }, t.line, t.col);
                markTaskArgs(expr);
            },
            .lbracket => {
                const t = self.advance();
                // Distinguish indexing `a[i]` from slicing `a[i:j:k]`.
                var lower: ?*Node = null;
                if (!self.check(.colon)) {
                    lower = try self.parseExpression();
                }
                if (self.check(.colon)) {
                    _ = self.advance();
                    var upper: ?*Node = null;
                    var step: ?*Node = null;
                    if (!self.check(.colon) and !self.check(.rbracket) and !self.check(.comma)) {
                        upper = try self.parseExpression();
                    }
                    if (self.match(.colon)) {
                        if (!self.check(.rbracket) and !self.check(.comma)) step = try self.parseExpression();
                    }
                    if (self.check(.comma)) {
                        // `a[1:3, 0]`: varios índices; el corte es `slice(1, 3)`.
                        const first = try sliceObject(self, lower, upper, step, t);
                        expr = try parseSubscriptTuple(self, expr, first, t);
                        continue;
                    }
                    _ = try self.expect(.rbracket, "expected ']' after slice");
                    expr = try self.newNode(.slice, .{ .slice = .{
                        .target = expr,
                        .lower = lower,
                        .upper = upper,
                        .step = step,
                    } }, t.line, t.col);
                } else if (self.check(.comma)) {
                    // `a[i, j]` es `a[(i, j)]`.
                    expr = try parseSubscriptTuple(self, expr, lower.?, t);
                } else {
                    _ = try self.expect(.rbracket, "expected ']' after index");
                    expr = try self.newNode(.index, .{ .index = .{ .target = expr, .index = lower.? } }, t.line, t.col);
                }
            },
            .dot => {
                const t = self.advance();
                const name = try self.expect(.identifier, "expected member name after '.'");
                expr = try self.newNode(.member, .{ .member = .{ .target = expr, .name = name.lexeme } }, t.line, t.col);
            },
            else => break,
        }
    }
    return expr;
}

/// `slice(lower, upper, step)`, con `None` en lo que falte: un corte dentro de
/// un subíndice múltiple, como lo ve Python.
fn sliceObject(self: *Parser, lower: ?*Node, upper: ?*Node, step: ?*Node, t: lexer.Token) ParseError!*Node {
    const none = struct {
        fn mk(p: *Parser, tok: lexer.Token) ParseError!*Node {
            return p.newNode(.none_literal, .{ .none_literal = {} }, tok.line, tok.col);
        }
    };
    const args = try self.allocator.alloc(*Node, 3);
    args[0] = lower orelse try none.mk(self, t);
    args[1] = upper orelse try none.mk(self, t);
    args[2] = step orelse try none.mk(self, t);
    const callee = try self.newNode(.identifier, .{ .identifier = .{ .name = "slice" } }, t.line, t.col);
    return self.newNode(.call, .{ .call = .{ .callee = callee, .args = args } }, t.line, t.col);
}

/// El resto de `a[x, y:z, ...]` tras el primer elemento: cada uno es una
/// expresión o un corte. El subíndice es la tupla de todos.
fn parseSubscriptTuple(self: *Parser, target: *Node, first: *Node, t: lexer.Token) ParseError!*Node {
    var items = std.ArrayList(*Node).empty;
    try items.append(self.allocator, first);
    while (self.match(.comma)) {
        if (self.check(.rbracket)) break;
        var lower: ?*Node = null;
        if (!self.check(.colon)) lower = try self.parseExpression();
        if (self.match(.colon)) {
            var upper: ?*Node = null;
            var step: ?*Node = null;
            if (!self.check(.colon) and !self.check(.rbracket) and !self.check(.comma)) upper = try self.parseExpression();
            if (self.match(.colon)) {
                if (!self.check(.rbracket) and !self.check(.comma)) step = try self.parseExpression();
            }
            try items.append(self.allocator, try sliceObject(self, lower, upper, step, t));
        } else {
            try items.append(self.allocator, lower.?);
        }
    }
    _ = try self.expect(.rbracket, "expected ']' after index");
    const tup = try self.newNode(.tuple, .{ .tuple = .{ .elements = try items.toOwnedSlice(self.allocator) } }, t.line, t.col);
    return self.newNode(.index, .{ .index = .{ .target = target, .index = tup } }, t.line, t.col);
}

/// Parse one element of a collection literal, allowing the unpacking forms
/// `*iterable` (list/set/tuple) and `**mapping` (dict).
fn parseStarElement(self: *Parser) ParseError!*Node {
    if (self.check(.star) or self.check(.starstar)) {
        const t = self.advance();
        const double = t.kind == .starstar;
        const val = try self.parseExpression();
        return self.newNode(.star_expr, .{ .star_expr = .{ .value = val, .double = double } }, t.line, t.col);
    }
    return self.parseExpression();
}

/// Continue an implicit string-concatenation run that starts with the plain
/// string token `t` and is followed by at least one f-string.
fn joinStringRun(self: *Parser, t: lexer.Token) ParseError!*Node {
    const lit = try self.newNode(.string_literal, .{ .string_literal = .{ .value = t.lexeme } }, t.line, t.col);
    return joinStringRunFrom(self, lit, t);
}

/// Build the f-string that results from concatenating `first` with the
/// following run of adjacent string / f-string literals. Python concatenates
/// them at parse time, and any f-string in the run makes the result an
/// f-string whose parts are all the pieces in order.
fn joinStringRunFrom(self: *Parser, first: *Node, t: lexer.Token) ParseError!*Node {
    var parts = std.ArrayList(*Node).empty;
    try appendStringParts(self, &parts, first);
    while (self.check(.string) or self.check(.fstring)) {
        const nxt = self.advance();
        const node = if (nxt.kind == .fstring)
            try self.parseFString(nxt)
        else
            try self.newNode(.string_literal, .{ .string_literal = .{ .value = nxt.lexeme } }, nxt.line, nxt.col);
        try appendStringParts(self, &parts, node);
    }
    return self.newNode(.fstring, .{ .fstring = .{ .parts = try parts.toOwnedSlice(self.allocator) } }, t.line, t.col);
}

/// Append `node`'s pieces to `parts`, flattening an f-string into its own parts.
fn appendStringParts(self: *Parser, parts: *std.ArrayList(*Node), node: *Node) ParseError!void {
    if (node.kind == .fstring) {
        for (node.data.fstring.parts) |p| try parts.append(self.allocator, p);
        return;
    }
    try parts.append(self.allocator, node);
}

pub fn parsePrimary(self: *Parser) ParseError!*Node {
    const t = self.peek();
    switch (t.kind) {
        .int => {
            _ = self.advance();
            const v = parseIntLiteral(t.lexeme) catch {
                // Too big for i128: the decimal digits, for an arbitrary
                // precision integer.
                const dec = bigIntDecimal(self.allocator, t.lexeme) catch return self.fail("invalid integer literal", ParseError.InvalidNumber);
                return self.newNode(.int_literal, .{ .int_literal = .{ .text = dec, .value = std.math.maxInt(i128), .big = true } }, t.line, t.col);
            };
            // Store the canonical decimal form so codegen never has to deal
            // with `_` separators or an uppercase base prefix (`0XAB`, `0O17`,
            // `0B1010`), neither of which Zig accepts verbatim.
            const text = std.fmt.allocPrint(self.allocator, "{d}", .{v}) catch
                return self.fail("invalid integer literal", ParseError.InvalidNumber);
            return self.newNode(.int_literal, .{ .int_literal = .{ .text = text, .value = v } }, t.line, t.col);
        },
        .float => {
            _ = self.advance();
            const v = parseFloatLiteral(self.allocator, t.lexeme) catch return self.fail("invalid float literal", ParseError.InvalidNumber);
            // Strip `_` separators: Zig rejects them in this position. And
            // `.5`, `4.`, `1.e5` get the digit Zig wants on each side.
            const text0 = stripUnderscores(self.allocator, t.lexeme) catch
                return self.fail("invalid float literal", ParseError.InvalidNumber);
            var text = text0;
            if (text.len > 0 and text[0] == '.') text = try std.fmt.allocPrint(self.allocator, "0{s}", .{text});
            if (std.mem.indexOfScalar(u8, text, '.')) |dot| {
                if (dot + 1 == text.len or !std.ascii.isDigit(text[dot + 1]))
                    text = try std.fmt.allocPrint(self.allocator, "{s}0{s}", .{ text[0 .. dot + 1], text[dot + 1 ..] });
            }
            return self.newNode(.float_literal, .{ .float_literal = .{ .text = text, .value = v } }, t.line, t.col);
        },
        .imag => {
            // `4j` es `complex(0.0, 4.0)`.
            _ = self.advance();
            const v = parseFloatLiteral(self.allocator, t.lexeme) catch return self.fail("invalid imaginary literal", ParseError.InvalidNumber);
            const text = std.fmt.allocPrint(self.allocator, "{e}", .{v}) catch return self.fail("invalid imaginary literal", ParseError.InvalidNumber);
            const args = try self.allocator.alloc(*Node, 2);
            args[0] = try self.newNode(.float_literal, .{ .float_literal = .{ .text = "0.0", .value = 0.0 } }, t.line, t.col);
            args[1] = try self.newNode(.float_literal, .{ .float_literal = .{ .text = text, .value = v } }, t.line, t.col);
            const callee = try self.newNode(.identifier, .{ .identifier = .{ .name = "complex" } }, t.line, t.col);
            return self.newNode(.call, .{ .call = .{ .callee = callee, .args = args } }, t.line, t.col);
        },
        .string => {
            _ = self.advance();
            // Implicit concatenation of adjacent string literals: `"a" "b"` is
            // a single string "ab" (Python lexer-level concatenation). We merge
            // consecutive `.string` tokens by joining their raw lexemes. An
            // adjacent f-string makes the whole run an f-string.
            if (self.check(.fstring)) return joinStringRun(self, t);
            if (self.check(.string)) {
                var buf = std.ArrayList(u8).empty;
                try buf.appendSlice(self.allocator, t.lexeme);
                while (self.check(.string)) {
                    const nxt = self.advance();
                    try buf.appendSlice(self.allocator, nxt.lexeme);
                    if (self.check(.fstring)) {
                        const lit = try self.newNode(.string_literal, .{ .string_literal = .{ .value = try buf.toOwnedSlice(self.allocator) } }, t.line, t.col);
                        return joinStringRunFrom(self, lit, t);
                    }
                }
                const joined = try buf.toOwnedSlice(self.allocator);
                return self.newNode(.string_literal, .{ .string_literal = .{ .value = joined } }, t.line, t.col);
            }
            return self.newNode(.string_literal, .{ .string_literal = .{ .value = t.lexeme } }, t.line, t.col);
        },
        .bytes_string => {
            _ = self.advance();
            // `b"a" b"b"` es un solo literal, como con los textos.
            var value = t.lexeme;
            if (self.check(.bytes_string)) {
                var buf = std.ArrayList(u8).empty;
                try buf.appendSlice(self.allocator, t.lexeme);
                while (self.check(.bytes_string)) try buf.appendSlice(self.allocator, self.advance().lexeme);
                value = try buf.toOwnedSlice(self.allocator);
            }
            return self.newNode(.string_literal, .{ .string_literal = .{ .value = value, .is_bytes = true } }, t.line, t.col);
        },
        .fstring => {
            _ = self.advance();
            const first = try self.parseFString(t);
            if (self.check(.string) or self.check(.fstring)) {
                return joinStringRunFrom(self, first, t);
            }
            return first;
        },
        .true_kw => {
            _ = self.advance();
            return self.newNode(.bool_literal, .{ .bool_literal = .{ .value = true } }, t.line, t.col);
        },
        .false_kw => {
            _ = self.advance();
            return self.newNode(.bool_literal, .{ .bool_literal = .{ .value = false } }, t.line, t.col);
        },
        .none_kw => {
            _ = self.advance();
            return self.newNode(.none_literal, .{ .none_literal = {} }, t.line, t.col);
        },
        .ellipsis => {
            _ = self.advance();
            return self.newNode(.ellipsis_literal, .{ .ellipsis_literal = {} }, t.line, t.col);
        },
        .identifier => {
            _ = self.advance();
            // Walrus operator: `name := expr`
            if (self.check(.walrus)) {
                const w_tok = self.advance(); // :=
                const val = try self.parseExpression();
                return self.newNode(.walrus_expr, .{ .walrus_expr = .{ .name = t.lexeme, .value = val } }, w_tok.line, w_tok.col);
            }
            // `__debug__`: a constant, True (no `-O`), as CPython's compiler
            // folds it.
            if (std.mem.eql(u8, t.lexeme, "__debug__")) return self.newNode(.bool_literal, .{ .bool_literal = .{ .value = true } }, t.line, t.col);
            return self.newNode(.identifier, .{ .identifier = .{ .name = t.lexeme } }, t.line, t.col);
        },
        .lparen => {
            _ = self.advance();
            // Empty tuple `()`.
            if (self.check(.rparen)) {
                _ = self.advance();
                const empty = try self.allocator.alloc(*Node, 0);
                return self.newNode(.tuple, .{ .tuple = .{ .elements = empty } }, t.line, t.col);
            }
            // `(*xs, y)`: un desempaquetado también puede ir primero.
            const first = try parseStarElement(self);
            // Generator expression `(expr for x in iter [if cond] ...)`: a
            // comprehension marked as one (desugar/genexps.zig makes it a
            // generator where nothing consumes it whole at once).
            if (checkFor(self)) {
                const clauses = try self.parseCompClauses(&.{first});
                _ = try self.expect(.rparen, "expected ')' after generator expression");
                return self.newNode(.list_comp, .{ .list_comp = .{ .element = first, .clauses = clauses, .is_gen = true } }, t.line, t.col);
            }
            // Tuple if a comma follows.
            if (self.check(.comma)) {
                var elems = std.ArrayList(*Node).empty;
                try elems.append(self.allocator, first);
                while (self.match(.comma)) {
                    if (self.check(.rparen)) break;
                    try elems.append(self.allocator, try parseStarElement(self));
                }
                _ = try self.expect(.rparen, "expected ')' after tuple");
                const slice = try elems.toOwnedSlice(self.allocator);
                return self.newNode(.tuple, .{ .tuple = .{ .elements = slice } }, t.line, t.col);
            }
            _ = try self.expect(.rparen, "expected ')'");
            return first;
        },
        .lbrace => {
            _ = self.advance();
            // Empty braces are an empty dict (Python semantics).
            if (self.check(.rbrace)) {
                _ = self.advance();
                const empty = try self.allocator.alloc(ast.DictEntry, 0);
                return self.newNode(.dict, .{ .dict = .{ .entries = empty } }, t.line, t.col);
            }
            const first = try parseStarElement(self);
            // A leading `**mapping` makes this a dict literal with no `:` part.
            if (first.kind == .star_expr and first.data.star_expr.double) {
                var entries = std.ArrayList(ast.DictEntry).empty;
                try entries.append(self.allocator, .{ .key = first, .value = first });
                while (self.match(.comma)) {
                    if (self.check(.rbrace)) break;
                    const k2 = try parseStarElement(self);
                    if (k2.kind == .star_expr and k2.data.star_expr.double) {
                        try entries.append(self.allocator, .{ .key = k2, .value = k2 });
                        continue;
                    }
                    _ = try self.expect(.colon, "expected ':' in dict literal");
                    const v2 = try self.parseExpression();
                    try entries.append(self.allocator, .{ .key = k2, .value = v2 });
                }
                _ = try self.expect(.rbrace, "expected '}' after dict");
                const slice = try entries.toOwnedSlice(self.allocator);
                return self.newNode(.dict, .{ .dict = .{ .entries = slice } }, t.line, t.col);
            }
            // Dict (key: value) vs set ({elem}).
            if (self.match(.colon)) {
                const v = try self.parseExpression();
                // Dict comprehension: `{k: v for ...}`.
                if (checkFor(self)) {
                    const clauses = try self.parseCompClauses(&.{ first, v });
                    _ = try self.expect(.rbrace, "expected '}' after dict comprehension");
                    return self.newNode(.dict_comp, .{ .dict_comp = .{ .key = first, .value = v, .clauses = clauses } }, t.line, t.col);
                }
                var entries = std.ArrayList(ast.DictEntry).empty;
                try entries.append(self.allocator, .{ .key = first, .value = v });
                while (self.match(.comma)) {
                    if (self.check(.rbrace)) break;
                    const k2 = try parseStarElement(self);
                    // `**mapping` spreads a dict; it has no `: value` part and
                    // is recorded with the star node in both slots.
                    if (k2.kind == .star_expr and k2.data.star_expr.double) {
                        try entries.append(self.allocator, .{ .key = k2, .value = k2 });
                        continue;
                    }
                    _ = try self.expect(.colon, "expected ':' in dict literal");
                    const v2 = try self.parseExpression();
                    try entries.append(self.allocator, .{ .key = k2, .value = v2 });
                }
                _ = try self.expect(.rbrace, "expected '}' after dict");
                const slice = try entries.toOwnedSlice(self.allocator);
                return self.newNode(.dict, .{ .dict = .{ .entries = slice } }, t.line, t.col);
            }
            // Set comprehension: `{expr for ...}`.
            if (checkFor(self)) {
                const clauses = try self.parseCompClauses(&.{first});
                _ = try self.expect(.rbrace, "expected '}' after set comprehension");
                return self.newNode(.set_comp, .{ .set_comp = .{ .element = first, .clauses = clauses } }, t.line, t.col);
            }
            // Set literal: `{a, b, c}`.
            var elems = std.ArrayList(*Node).empty;
            try elems.append(self.allocator, first);
            while (self.match(.comma)) {
                if (self.check(.rbrace)) break;
                try elems.append(self.allocator, try parseStarElement(self));
            }
            _ = try self.expect(.rbrace, "expected '}' after set");
            const slice = try elems.toOwnedSlice(self.allocator);
            return self.newNode(.set, .{ .set = .{ .elements = slice } }, t.line, t.col);
        },
        .lbracket => {
            _ = self.advance();
            if (self.check(.rbracket)) {
                _ = self.advance();
                const empty = try self.allocator.alloc(*Node, 0);
                return self.newNode(.list, .{ .list = .{ .elements = empty } }, t.line, t.col);
            }
            const first = try parseStarElement(self);
            // List comprehension: `[expr for x in iter if cond ...]`.
            if (checkFor(self)) {
                const clauses = try self.parseCompClauses(&.{first});
                _ = try self.expect(.rbracket, "expected ']' after list comprehension");
                return self.newNode(.list_comp, .{ .list_comp = .{ .element = first, .clauses = clauses } }, t.line, t.col);
            }
            var elems = std.ArrayList(*Node).empty;
            try elems.append(self.allocator, first);
            while (self.match(.comma)) {
                if (self.check(.rbracket)) break;
                try elems.append(self.allocator, try parseStarElement(self));
            }
            _ = try self.expect(.rbracket, "expected ']' after list");
            const slice = try elems.toOwnedSlice(self.allocator);
            return self.newNode(.list, .{ .list = .{ .elements = slice } }, t.line, t.col);
        },
        else => return self.fail("expected expression", ParseError.ExpectedExpression),
    }
}

/// Parse the `for x in iter [if cond]` clause sequence of a comprehension.
/// The opening bracket/brace and the element expression are already consumed;
/// the current token is `for`. Stops before the closing delimiter.
/// Las cláusulas `for ... in ... [if ...]` de una comprensión. `heads` son las
/// expresiones leídas antes (el elemento; la clave y el valor de un dict).
///
/// Un destino con varios nombres (`[i for i, x in enumerate(xs)]`) se lee
/// como en el `for` de sentencia: la cláusula ata un nombre interno y cada
/// uso de `i` o `x` —en `heads`, en los filtros y en las cláusulas
/// siguientes— pasa a ser `__unpack[0]`, `__unpack[1]`: sobre una tupla, un
/// acceso a campo, sin coste.
pub fn parseCompClauses(self: *Parser, heads: []const *Node) ParseError![]ast.CompClause {
    var clauses = std.ArrayList(ast.CompClause).empty;
    // Los desempaquetados vistos hasta ahora: nombre → (interno, posición).
    var subst = std.ArrayList(CompSubst).empty;
    var later = std.ArrayList(*Node).empty; // lo leído después de cada destino
    while (checkFor(self)) {
        const f_tok = self.advance(); // for
        // `for (a, b) in ...` / `for [a, b] in ...`: el mismo desempaquetado
        // que `for a, b in ...`.
        var targets = std.ArrayList(CompTarget).empty;
        var n: usize = 0;
        try parseCompTarget(self, &[_]i64{0}, &targets);
        n = 1;
        while (self.match(.comma)) {
            if (self.check(.kw_in)) break;
            const path = try self.allocator.alloc(i64, 1);
            path[0] = @intCast(n);
            try parseCompTarget(self, path, &targets);
            n += 1;
        }
        try fixStarTargets(self, targets.items, 0, n);
        // `for (a, b) in ...` / `for [a, b] in ...`: the same as `for a, b`.
        if (n == 1 and (targets.items.len != 1 or targets.items[0].path.len > 1)) {
            for (targets.items) |*t| t.path = t.path[1..];
        }
        var var_name: []const u8 = undefined;
        if (targets.items.len == 1 and targets.items[0].path.len <= 1 and n == 1) {
            // `for x in ...` / `for (x) in ...`: one name.
            var_name = targets.items[0].name;
        } else {
            var_name = try std.fmt.allocPrint(self.allocator, "__unpack_comp{d}_{d}", .{ f_tok.line, f_tok.col });
            // (Desde lo que sigue a su propio iterable, que se evalúa antes.)
            for (targets.items) |t| try subst.append(self.allocator, .{ .name = t.name, .src = var_name, .path = t.path, .star_after = t.star_after, .from = later.items.len + 1 });
        }
        _ = try self.expect(.kw_in, "expected 'in' in comprehension");
        // Use additive-level parsing for the iterable to avoid swallowing a
        // trailing `if` (a ternary) as part of the iterable expression.
        const iter = try self.parseOr();
        // El iterable de esta cláusula ve los destinos de las anteriores.
        try later.append(self.allocator, iter);
        // Python allows several `if` filters per `for` clause; they are
        // conjunctive, so fold them into a single `and` chain.
        var cond: ?*Node = null;
        while (self.check(.kw_if)) {
            const if_tok = self.advance();
            const c = try self.parseOr();
            cond = if (cond) |prev| try self.newNode(.binary_op, .{ .binary_op = .{
                .op = .logic_and,
                .left = prev,
                .right = c,
            } }, if_tok.line, if_tok.col) else c;
        }
        if (cond) |c| try later.append(self.allocator, c);
        try clauses.append(self.allocator, .{ .var_name = var_name, .iter = iter, .cond = cond });
    }
    for (subst.items) |s| {
        for (heads) |h| substIdent(self, h, s);
        for (later.items[@min(s.from, later.items.len)..]) |n| substIdent(self, n, s);
    }
    return clauses.toOwnedSlice(self.allocator);
}

const CompSubst = struct { name: []const u8, src: []const u8, path: []const i64, star_after: ?usize = null, from: usize };
/// A name a comprehension target binds, and where it sits in the item
/// (`for i, (p, q) in ...`: `q` is at `[1][1]`).
/// `star_after`: a starred target (`*rest`), with how many targets follow it
/// at its level; those read the item from its end (negative places).
const CompTarget = struct { name: []const u8, path: []const i64, star_after: ?usize = null };

/// The starred target among the targets of one level (`depth`, `count`
/// targets there, those from `ts`): what it takes, and the places of those
/// after it from the end.
fn fixStarTargets(self: *Parser, ts: []CompTarget, depth: usize, count: usize) ParseError!void {
    var star_k: ?i64 = null;
    for (ts) |t| if (t.star_after != null and t.path.len == depth + 1) {
        star_k = t.path[depth];
    };
    const sk = star_k orelse return;
    const cnt: i64 = @intCast(count);
    for (ts) |*t| {
        if (t.path.len <= depth) continue;
        if (t.star_after != null and t.path.len == depth + 1) {
            t.star_after = @intCast(cnt - sk - 1);
            continue;
        }
        if (t.path[depth] > sk) {
            const np = try self.allocator.dupe(i64, t.path);
            np[depth] -= cnt;
            t.path = np;
        }
    }
}

/// One element of a comprehension target: a name or a nested `(a, b)` /
/// `[a, b]`, at `path`.
fn parseCompTarget(self: *Parser, path: []const i64, out: *std.ArrayList(CompTarget)) ParseError!void {
    const close: ?lexer.TokenKind = if (self.match(.lparen)) .rparen else if (self.match(.lbracket)) .rbracket else null;
    if (close) |ck| {
        var k: usize = 0;
        const from = out.items.len;
        while (!self.check(ck)) {
            const sub = try self.allocator.alloc(i64, path.len + 1);
            @memcpy(sub[0..path.len], path);
            sub[path.len] = @intCast(k);
            try parseCompTarget(self, sub, out);
            k += 1;
            if (!self.match(.comma)) break;
        }
        _ = try self.expect(ck, "expected ')' or ']' after comprehension targets");
        try fixStarTargets(self, out.items[from..], path.len, k);
        return;
    }
    // `*rest`: the items between those before and those after it.
    const star = self.match(.star);
    const tok = try self.expect(.identifier, "expected comprehension variable");
    try out.append(self.allocator, .{ .name = tok.lexeme, .path = path, .star_after = if (star) 0 else null });
}

/// Cambia en su sitio cada identificador `s.name` de `n` por `s.src[s.pos]`.
/// No entra en lambdas (sus parámetros pueden tapar el nombre).
fn substIdent(self: *Parser, n: *Node, s: CompSubst) void {
    if (n.kind == .lambda_expr) return;
    if (n.kind == .identifier) {
        if (!std.mem.eql(u8, n.data.identifier.name, s.name)) return;
        var cur = self.newNode(.identifier, .{ .identifier = .{ .name = s.src } }, n.line, n.col) catch return;
        for (s.path, 0..) |pos, k| {
            const text = std.fmt.allocPrint(self.allocator, "{d}", .{pos}) catch return;
            const ix = self.newNode(.int_literal, .{ .int_literal = .{ .text = text, .value = @intCast(pos) } }, n.line, n.col) catch return;
            // `*rest`: `list(item[k:-after])`.
            if (k + 1 == s.path.len) if (s.star_after) |after| {
                var upper: ?*Node = null;
                if (after > 0) {
                    const ut = std.fmt.allocPrint(self.allocator, "-{d}", .{after}) catch return;
                    upper = self.newNode(.int_literal, .{ .int_literal = .{ .text = ut, .value = -@as(i128, @intCast(after)) } }, n.line, n.col) catch return;
                }
                const sl = self.newNode(.slice, .{ .slice = .{ .target = cur, .lower = ix, .upper = upper, .step = null } }, n.line, n.col) catch return;
                const callee = self.newNode(.identifier, .{ .identifier = .{ .name = "list" } }, n.line, n.col) catch return;
                const args = self.allocator.alloc(*Node, 1) catch return;
                args[0] = sl;
                n.kind = .call;
                n.data = .{ .call = .{ .callee = callee, .args = args } };
                return;
            };
            if (k + 1 == s.path.len) {
                n.kind = .index;
                n.data = .{ .index = .{ .target = cur, .index = ix } };
                return;
            }
            cur = self.newNode(.index, .{ .index = .{ .target = cur, .index = ix } }, n.line, n.col) catch return;
        }
        return;
    }
    const Ctx = struct { p: *Parser, s: CompSubst };
    const visit = struct {
        fn f(c: Ctx, x: *Node) void {
            substIdent(c.p, x, c.s);
        }
    }.f;
    ast.forEachChild(n, Ctx{ .p = self, .s = s }, visit);
}

/// Parse one or more stacked decorator lines: `@name` or `@name(args...)`.
/// Returns the decorator expressions in source (top-to-bottom) order.
pub fn parseDecorators(self: *Parser) ParseError![]*Node {
    var decs = std.ArrayList(*Node).empty;
    while (self.check(.at_decorator)) {
        _ = self.advance(); // '@'
        // Any primary with attribute access, calls (positional, keyword,
        // `*args`, `**kw`) and indexing, as Python 3.9 allows:
        // `@deco`, `@mod.deco`, `@lru_cache(maxsize=None)`, `@app.route("/")`.
        const expr = try self.parsePostfix();
        try decs.append(self.allocator, expr);
        self.skipNewlines();
    }
    return decs.toOwnedSlice(self.allocator);
}

/// El texto literal de una f-string: `{{` es `{` y `}}` es `}`.
fn collapseBraces(self: *Parser, lit: []const u8) ParseError![]const u8 {
    if (std.mem.indexOf(u8, lit, "{{") == null and std.mem.indexOf(u8, lit, "}}") == null) return lit;
    var out = std.ArrayList(u8).empty;
    var i: usize = 0;
    while (i < lit.len) : (i += 1) {
        try out.append(self.allocator, lit[i]);
        if ((lit[i] == '{' or lit[i] == '}') and i + 1 < lit.len and lit[i + 1] == lit[i]) i += 1;
    }
    return out.items;
}

/// Parse an f-string token into an FString node. The lexeme is the raw
/// content between the quotes. We split on `{...}` interpolations.
pub fn parseFString(self: *Parser, tok: lexer.Token) ParseError!*Node {
    const raw = tok.lexeme;
    var parts = std.ArrayList(*Node).empty;
    var i: usize = 0;
    var seg_start: usize = 0;
    while (i < raw.len) {
        // An escape of the text (`\N{BULLET}` names a character: its braces
        // are no field; a raw f-string's backslashes come doubled).
        if (raw[i] == '\\' and i + 1 < raw.len) {
            if (raw[i + 1] == 'N' and i + 2 < raw.len and raw[i + 2] == '{') {
                i = (std.mem.indexOfScalarPos(u8, raw, i + 3, '}') orelse raw.len - 1) + 1;
            } else i += 2;
            continue;
        }
        if (raw[i] == '{') {
            if (i + 1 < raw.len and raw[i + 1] == '{') {
                // Escaped brace `{{` -> literal `{`
                i += 2;
                continue;
            }
            // Emit the literal segment so far.
            const lit = try collapseBraces(self, raw[seg_start..i]);
            const lit_node = try self.newNode(.string_literal, .{ .string_literal = .{ .value = lit } }, tok.line, tok.col);
            try parts.append(self.allocator, lit_node);
            i += 1; // skip `{`
            const expr_start = i;
            // The field as PEP 701 reads it (strings with the same quotes,
            // nested f-strings, brackets): its `}`, conversion and spec.
            const fld = @import("../lexer/mod.zig").fstringField(raw, expr_start) orelse
                return self.fail("f-string: expecting '}'", ParseError.UnexpectedToken);
            const expr_end = fld.conv orelse fld.spec orelse fld.end;
            var expr_src = raw[expr_start..expr_end];
            const fmt_spec: ?[]const u8 = if (fld.spec) |sp| raw[sp + 1 .. fld.end] else null;
            i = fld.end + 1; // skip `}`
            seg_start = i;
            // La conversión `!r` / `!s` / `!a`: el valor pasa por repr(),
            // str() o ascii() antes de formatearse.
            var conv: u8 = 0;
            if (fld.conv) |cv| {
                const cend = fld.spec orelse fld.end;
                const ctext = std.mem.trim(u8, raw[cv + 1 .. cend], " ");
                if (ctext.len == 1 and (ctext[0] == 'r' or ctext[0] == 's' or ctext[0] == 'a')) {
                    conv = ctext[0];
                } else return self.fail("f-string: invalid conversion character: expected 's', 'r', or 'a'", ParseError.UnexpectedToken);
            }
            // `{expr=}`: el texto de la expresión (con el `=` y sus espacios)
            // va delante del valor, que sin formato ni conversión sale con
            // repr(), como en Python.
            {
                var end = expr_src.len;
                while (end > 0 and (expr_src[end - 1] == ' ' or expr_src[end - 1] == '\t')) end -= 1;
                if (end > 0 and expr_src[end - 1] == '=' and
                    (end < 2 or std.mem.indexOfScalar(u8, "=!<>", expr_src[end - 2]) == null))
                {
                    const lit_prev = parts.items[parts.items.len - 1];
                    lit_prev.data.string_literal.value = try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ lit_prev.data.string_literal.value, expr_src });
                    expr_src = expr_src[0 .. end - 1];
                    if (conv == 0 and fmt_spec == null) conv = 'r';
                }
            }
            // (Spaces around it are no indentation: `{ {"a": 1}["a"] }`.)
            expr_src = std.mem.trim(u8, expr_src, " \t");
            if (conv != 0) {
                const wrapper: []const u8 = switch (conv) {
                    'r' => "repr",
                    'a' => "ascii",
                    else => "str",
                };
                expr_src = try std.fmt.allocPrint(self.allocator, "{s}({s})", .{ wrapper, expr_src });
            } else if (std.mem.indexOfScalar(u8, expr_src, '\n') != null) {
                // Over several lines (a triple-quoted f-string): one
                // expression, as inside parentheses.
                expr_src = try std.fmt.allocPrint(self.allocator, "({s}\n)", .{expr_src});
            }
            // Parse the expression inside `{}`.
            var sub_lex = lexer.Lexer.init(self.allocator, expr_src);
            const sub_toks = sub_lex.tokenize() catch {
                // If sub-lexing fails, treat as a literal string.
                const fallback = try self.newNode(.string_literal, .{ .string_literal = .{ .value = expr_src } }, tok.line, tok.col);
                try parts.append(self.allocator, fallback);
                continue;
            };
            var sub_parser = Parser.init(self.allocator, sub_toks);
            const expr_node = sub_parser.parseExpression() catch {
                const fallback = try self.newNode(.string_literal, .{ .string_literal = .{ .value = expr_src } }, tok.line, tok.col);
                try parts.append(self.allocator, fallback);
                continue;
            };
            expr_node.format_spec = fmt_spec;
            // Un formato con campos (`{v:.{n}f}`) es a su vez una f-string que
            // se evalúa al formatear.
            if (fmt_spec) |fs| if (std.mem.indexOfScalar(u8, fs, '{') != null) {
                var spec_tok = tok;
                spec_tok.lexeme = fs;
                expr_node.format_spec_node = try parseFString(self, spec_tok);
            };
            try parts.append(self.allocator, expr_node);
        } else if (raw[i] == '}' and i + 1 < raw.len and raw[i + 1] == '}') {
            i += 2; // skip `}}`
        } else {
            i += 1;
        }
    }
    // Trailing literal.
    const tail = try collapseBraces(self, raw[seg_start..]);
    const tail_node = try self.newNode(.string_literal, .{ .string_literal = .{ .value = tail } }, tok.line, tok.col);
    try parts.append(self.allocator, tail_node);
    return self.newNode(.fstring, .{ .fstring = .{ .parts = try parts.toOwnedSlice(self.allocator) } }, tok.line, tok.col);
}

// ---------- numeric literal helpers ----------

/// The decimal digits of an integer literal of any size (`0x...`, `_`).
fn bigIntDecimal(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    var body = text;
    var base: u8 = 10;
    if (text.len >= 2 and text[0] == '0') switch (text[1]) {
        'x', 'X' => {
            base = 16;
            body = text[2..];
        },
        'o', 'O' => {
            base = 8;
            body = text[2..];
        },
        'b', 'B' => {
            base = 2;
            body = text[2..];
        },
        else => {},
    };
    var digits = std.ArrayList(u8).empty;
    for (body) |ch| if (ch != '_') try digits.append(a, ch);
    var m = try std.math.big.int.Managed.init(a);
    try m.setString(base, digits.items);
    return m.toString(a, 10, .lower);
}

pub fn parseIntLiteral(text: []const u8) !i128 {
    // Detect a radix prefix: 0x/0X (16), 0o/0O (8), 0b/0B (2). The remaining
    // digits are parsed in that base; everything else is decimal. `_` digit
    // separators are stripped in all cases.
    var body = text;
    var base: u8 = 10;
    if (text.len >= 2 and text[0] == '0') {
        switch (text[1]) {
            'x', 'X' => {
                base = 16;
                body = text[2..];
            },
            'o', 'O' => {
                base = 8;
                body = text[2..];
            },
            'b', 'B' => {
                base = 2;
                body = text[2..];
            },
            else => {},
        }
    }
    var buf: [64]u8 = undefined;
    var n: usize = 0;
    for (body) |c| {
        if (c == '_') continue;
        if (n >= buf.len) return error.Overflow;
        buf[n] = c;
        n += 1;
    }
    return std.fmt.parseInt(i128, buf[0..n], base);
}

/// Return a copy of `text` with `_` digit separators removed.
fn stripUnderscores(allocator: std.mem.Allocator, text: []const u8) ![]const u8 {
    if (std.mem.indexOfScalar(u8, text, '_') == null) return text;
    var out = std.ArrayList(u8).empty;
    for (text) |c| {
        if (c == '_') continue;
        try out.append(allocator, c);
    }
    return out.toOwnedSlice(allocator);
}

pub fn parseFloatLiteral(allocator: std.mem.Allocator, text: []const u8) !f64 {
    var list = std.ArrayList(u8).empty;
    defer list.deinit(allocator);
    for (text) |c| {
        if (c == '_') continue;
        try list.append(allocator, c);
    }
    return std.fmt.parseFloat(f64, list.items);
}
