//! The lexer: Python source to tokens (indentation, strings, f-strings, numbers).

const std = @import("std");
const token = @import("token.zig");

pub const TokenKind = token.TokenKind;
pub const Token = token.Token;
pub const LexError = token.LexError;

/// A replacement field of an f-string (`{expr!c:spec}`), as PEP 701 reads
/// it: the expression may hold strings with the same quotes, nested
/// f-strings, brackets, a `#` comment and newlines (in a triple-quoted
/// f-string). Positions are in the text the field was scanned in.
pub const FField = struct {
    /// The `}` that closes the field.
    end: usize,
    /// The `!` of a conversion (`!r`), if any.
    conv: ?usize = null,
    /// The `:` that starts the format spec, if any.
    spec: ?usize = null,
};

fn isFPrefixChar(c: u8) bool {
    return switch (c) {
        'r', 'R', 'b', 'B', 'u', 'U', 'f', 'F' => true,
        else => false,
    };
}

/// The field that starts at `start` (just after its `{`), or null if it
/// is not closed.
pub fn fstringField(src: []const u8, start: usize) ?FField {
    var f = FField{ .end = 0 };
    var depth: usize = 0;
    var i = start;
    while (i < src.len) {
        const c = src[i];
        switch (c) {
            '\'', '"' => {
                i = skipStringLit(src, i) orelse return null;
                continue;
            },
            '#' => {
                // A comment, to the end of its line (a multi-line field).
                while (i < src.len and src[i] != '\n') i += 1;
                continue;
            },
            '(', '[', '{' => depth += 1,
            ')', ']' => depth -|= 1,
            '}' => {
                if (depth == 0) {
                    f.end = i;
                    return f;
                }
                depth -= 1;
            },
            '!' => if (depth == 0 and (i + 1 >= src.len or src[i + 1] != '=')) {
                f.conv = i;
            },
            ':' => if (depth == 0) {
                // The format spec: text with nested fields, to the `}`.
                f.spec = i;
                i += 1;
                while (i < src.len) {
                    if (src[i] == '{') {
                        const inner = fstringField(src, i + 1) orelse return null;
                        i = inner.end + 1;
                        continue;
                    }
                    if (src[i] == '}') {
                        f.end = i;
                        return f;
                    }
                    i += 1;
                }
                return null;
            },
            else => {},
        }
        i += 1;
    }
    return null;
}

/// The position just after the string literal whose opening quote is at
/// `q` (its prefix, if any, is the letters right before it). An f-string's
/// fields are scanned as fields (PEP 701: they may hold the same quotes).
pub fn skipStringLit(src: []const u8, q: usize) ?usize {
    var p = q;
    while (p > 0 and isFPrefixChar(src[p - 1]) and q - (p - 1) <= 3) p -= 1;
    // (A raw string ends at its quote too: a backslash still keeps one.)
    var is_f = false;
    for (src[p..q]) |c| {
        if (c == 'f' or c == 'F') is_f = true;
    }
    const quote = src[q];
    const triple = q + 2 < src.len and src[q + 1] == quote and src[q + 2] == quote;
    var i = q + (if (triple) @as(usize, 3) else 1);
    while (i < src.len) {
        const c = src[i];
        if (c == '\\') {
            i += 2;
            continue;
        }
        if (c == quote) {
            if (!triple) return i + 1;
            if (i + 2 < src.len and src[i + 1] == quote and src[i + 2] == quote) return i + 3;
        }
        if (!triple and c == '\n') return null;
        if (is_f and c == '{') {
            if (i + 1 < src.len and src[i + 1] == '{') {
                i += 2;
                continue;
            }
            const fld = fstringField(src, i + 1) orelse return null;
            i = fld.end + 1;
            continue;
        }
        i += 1;
    }
    return null;
}

pub const Lexer = struct {
    src: []const u8,
    pos: usize = 0,
    line: usize = 1,
    col: usize = 1,
    tokens: std.ArrayList(Token),
    indent_stack: std.ArrayList(usize),
    at_line_start: bool = true,
    paren_depth: usize = 0,
    allocator: std.mem.Allocator,
    err_msg: ?[]const u8 = null,
    err_line: usize = 0,
    err_col: usize = 0,

    pub fn init(allocator: std.mem.Allocator, src: []const u8) Lexer {
        return .{
            .src = src,
            .tokens = std.ArrayList(Token).empty,
            .indent_stack = std.ArrayList(usize).empty,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Lexer) void {
        self.tokens.deinit(self.allocator);
        self.indent_stack.deinit(self.allocator);
    }

    fn peek(self: *Lexer) u8 {
        if (self.pos >= self.src.len) return 0;
        return self.src[self.pos];
    }

    fn peekAt(self: *Lexer, off: usize) u8 {
        if (self.pos + off >= self.src.len) return 0;
        return self.src[self.pos + off];
    }

    fn advance(self: *Lexer) u8 {
        const c = self.src[self.pos];
        self.pos += 1;
        if (c == '\n') {
            self.line += 1;
            self.col = 1;
        } else {
            self.col += 1;
        }
        return c;
    }

    fn isAtEnd(self: *Lexer) bool {
        return self.pos >= self.src.len;
    }

    fn fail(self: *Lexer, msg: []const u8, comptime e: LexError) LexError {
        self.err_msg = msg;
        self.err_line = self.line;
        self.err_col = self.col;
        return e;
    }

    fn addToken(self: *Lexer, kind: TokenKind, lexeme: []const u8, line: usize, col: usize) LexError!void {
        try self.tokens.append(self.allocator, .{
            .kind = kind,
            .lexeme = lexeme,
            .line = line,
            .col = col,
        });
    }

    pub fn tokenize(self: *Lexer) LexError![]Token {
        try self.indent_stack.append(self.allocator, 0);

        while (!self.isAtEnd()) {
            if (self.at_line_start and self.paren_depth == 0) {
                try self.handleLineStart();
                if (self.isAtEnd()) break;
            }

            const c = self.peek();

            switch (c) {
                ' ', '\t', '\r' => {
                    _ = self.advance();
                },
                '\\' => {
                    // Explicit line continuation: a backslash immediately
                    // followed by a newline joins the two physical lines (the
                    // backslash and newline are consumed, no NEWLINE emitted).
                    if (self.peekAt(1) == '\n') {
                        _ = self.advance(); // backslash
                        _ = self.advance(); // newline
                    } else if (self.peekAt(1) == '\r' and self.peekAt(2) == '\n') {
                        _ = self.advance(); // backslash
                        _ = self.advance(); // \r
                        _ = self.advance(); // \n
                    } else {
                        return self.fail("unexpected character '\\'", LexError.UnexpectedCharacter);
                    }
                },
                '\n' => {
                    const ln = self.line;
                    const cl = self.col;
                    _ = self.advance();
                    if (self.paren_depth == 0) {
                        if (self.shouldEmitNewline()) {
                            try self.addToken(.newline, "\\n", ln, cl);
                        }
                        self.at_line_start = true;
                    }
                },
                '#' => {
                    while (!self.isAtEnd() and self.peek() != '\n') {
                        _ = self.advance();
                    }
                },
                '0'...'9' => try self.lexNumber(),
                '"' => try self.lexString('"'),
                '\'' => try self.lexString('\''),
                '@' => try self.lexAnnotation(),
                'a'...'z', 'A'...'Z', '_' => try self.lexIdentifier(),
                else => try self.lexOperator(),
            }
        }

        if (self.shouldEmitNewline()) {
            try self.addToken(.newline, "\\n", self.line, self.col);
        }

        while (self.indent_stack.items.len > 1) {
            _ = self.indent_stack.pop();
            try self.addToken(.dedent, "", self.line, self.col);
        }

        try self.addToken(.eof, "", self.line, self.col);
        return self.tokens.items;
    }

    fn shouldEmitNewline(self: *Lexer) bool {
        if (self.tokens.items.len == 0) return false;
        const last = self.tokens.items[self.tokens.items.len - 1].kind;
        return switch (last) {
            .newline, .indent, .dedent => false,
            else => true,
        };
    }

    fn handleLineStart(self: *Lexer) LexError!void {
        while (true) {
            var width: usize = 0;
            while (!self.isAtEnd()) {
                const c = self.peek();
                if (c == ' ') {
                    width += 1;
                    _ = self.advance();
                } else if (c == '\t') {
                    width += 8 - (width % 8);
                    _ = self.advance();
                } else break;
            }

            if (self.isAtEnd()) {
                self.at_line_start = false;
                return;
            }
            const c = self.peek();
            if (c == '\n') {
                _ = self.advance();
                continue;
            }
            if (c == '#') {
                while (!self.isAtEnd() and self.peek() != '\n') _ = self.advance();
                if (!self.isAtEnd()) _ = self.advance();
                continue;
            }
            if (c == '\r') {
                _ = self.advance();
                continue;
            }

            const cur = self.indent_stack.items[self.indent_stack.items.len - 1];
            if (width > cur) {
                try self.indent_stack.append(self.allocator, width);
                try self.addToken(.indent, "", self.line, self.col);
            } else if (width < cur) {
                while (self.indent_stack.items.len > 1 and
                    self.indent_stack.items[self.indent_stack.items.len - 1] > width)
                {
                    _ = self.indent_stack.pop();
                    try self.addToken(.dedent, "", self.line, self.col);
                }
                if (self.indent_stack.items[self.indent_stack.items.len - 1] != width) {
                    return self.fail("inconsistent indentation", LexError.InconsistentIndentation);
                }
            }
            self.at_line_start = false;
            return;
        }
    }

    fn lexNumber(self: *Lexer) LexError!void {
        const start = self.pos;
        const ln = self.line;
        const cl = self.col;
        var is_float = false;
        // Radix-prefixed integer literals: 0x.. (hex), 0o.. (octal), 0b..
        // (binary). Digits (and `_` separators) are consumed verbatim; the
        // parser decodes the base from the prefix.
        if (self.peek() == '0' and (self.peekAt(1) == 'x' or self.peekAt(1) == 'X' or
            self.peekAt(1) == 'o' or self.peekAt(1) == 'O' or
            self.peekAt(1) == 'b' or self.peekAt(1) == 'B'))
        {
            _ = self.advance(); // 0
            _ = self.advance(); // x/o/b
            while (!self.isAtEnd() and (isHexDigit(self.peek()) or self.peek() == '_')) {
                _ = self.advance();
            }
            const lexeme = self.src[start..self.pos];
            try self.addToken(.int, lexeme, ln, cl);
            return;
        }
        while (!self.isAtEnd() and (isDigit(self.peek()) or self.peek() == '_')) {
            _ = self.advance();
        }
        // `4.5`, and also `4.` (`4./6.`, `1.e5`): a dot right after the
        // digits belongs to the number (`4.real` is not Python; `4..real` is
        // `4.` then `.real`).
        if (self.peek() == '.' and (isDigit(self.peekAt(1)) or !(isAlpha(self.peekAt(1)) and self.peekAt(1) != 'e' and self.peekAt(1) != 'E' and self.peekAt(1) != 'j' and self.peekAt(1) != 'J'))) {
            is_float = true;
            _ = self.advance();
            while (!self.isAtEnd() and (isDigit(self.peek()) or self.peek() == '_')) {
                _ = self.advance();
            }
        }
        if (self.peek() == 'e' or self.peek() == 'E') {
            is_float = true;
            _ = self.advance();
            if (self.peek() == '+' or self.peek() == '-') _ = self.advance();
            while (!self.isAtEnd() and isDigit(self.peek())) _ = self.advance();
        }
        const lexeme = self.src[start..self.pos];
        if (self.peek() == 'j' or self.peek() == 'J') {
            _ = self.advance();
            try self.addToken(.imag, lexeme, ln, cl);
            return;
        }
        try self.addToken(if (is_float) .float else .int, lexeme, ln, cl);
    }

    fn lexString(self: *Lexer, quote: u8) LexError!void {
        const ln = self.line;
        const cl = self.col;
        _ = self.advance(); // opening quote
        // Detect triple-quoted strings: """ or '''
        const triple = self.peek() == quote and self.peekAt(1) == quote;
        if (triple) {
            _ = self.advance(); // second quote
            _ = self.advance(); // third quote
            const start = self.pos;
            while (!self.isAtEnd()) {
                if (self.peek() == '\\') {
                    _ = self.advance();
                    if (!self.isAtEnd()) _ = self.advance();
                    continue;
                }
                if (self.peek() == quote and self.peekAt(1) == quote and self.peekAt(2) == quote) {
                    const lexeme = try self.dropLineContinuations(self.src[start..self.pos]);
                    _ = self.advance();
                    _ = self.advance();
                    _ = self.advance();
                    try self.addToken(.string, lexeme, ln, cl);
                    return;
                }
                _ = self.advance();
            }
            return self.fail("unterminated triple-quoted string", LexError.UnterminatedString);
        }
        const start = self.pos;
        while (!self.isAtEnd() and self.peek() != quote) {
            if (self.peek() == '\\') {
                _ = self.advance();
                if (!self.isAtEnd()) _ = self.advance();
            } else {
                _ = self.advance();
            }
        }
        if (self.isAtEnd()) {
            return self.fail("unterminated string literal", LexError.UnterminatedString);
        }
        const lexeme = try self.dropLineContinuations(self.src[start..self.pos]);
        _ = self.advance(); // closing quote
        try self.addToken(.string, lexeme, ln, cl);
    }

    /// In a string that is not raw, a backslash at the end of a line joins
    /// the lines: the backslash and the newline are not part of the value
    /// (`"a\<newline>b"` is `"ab"`). Walks escape pairs, so `\\` followed by
    /// a newline is a backslash and a newline. Allocates only when needed.
    fn dropLineContinuations(self: *Lexer, s: []const u8) LexError![]const u8 {
        if (std.mem.indexOf(u8, s, "\\\n") == null and std.mem.indexOf(u8, s, "\\\r\n") == null) return s;
        var out = std.ArrayList(u8).empty;
        var i: usize = 0;
        while (i < s.len) {
            if (s[i] == '\\' and i + 1 < s.len) {
                if (s[i + 1] == '\n') {
                    i += 2;
                    continue;
                }
                if (s[i + 1] == '\r' and i + 2 < s.len and s[i + 2] == '\n') {
                    i += 3;
                    continue;
                }
                try out.appendSlice(self.allocator, s[i .. i + 2]);
                i += 2;
                continue;
            }
            try out.append(self.allocator, s[i]);
            i += 1;
        }
        return out.items;
    }

    /// Lex a raw string (`r"..."`): backslashes are literal, so no escape
    /// processing. Supports triple-quoted raw strings too. The opening quote
    /// has not been consumed yet.
    fn lexRawString(self: *Lexer, quote: u8, ln: usize, cl: usize) LexError!void {
        _ = self.advance(); // opening quote
        const triple = self.peek() == quote and self.peekAt(1) == quote;
        if (triple) {
            _ = self.advance();
            _ = self.advance();
            const start = self.pos;
            while (!self.isAtEnd()) {
                if (self.peek() == quote and self.peekAt(1) == quote and self.peekAt(2) == quote) {
                    const lexeme = self.src[start..self.pos];
                    _ = self.advance();
                    _ = self.advance();
                    _ = self.advance();
                    // Backslashes stay literal, as in the one-line form.
                    try self.addToken(.string, try self.escapeBackslashes(lexeme), ln, cl);
                    return;
                }
                _ = self.advance();
            }
            return self.fail("unterminated raw triple-quoted string", LexError.UnterminatedString);
        }
        const start = self.pos;
        // In a raw string a backslash does not start an escape, but it does
        // keep the next character from ending the string: `r"\""` is a
        // backslash and a quote (both kept, as in Python).
        while (!self.isAtEnd() and self.peek() != quote) {
            if (self.peek() == '\\' and !self.isAtEnd()) {
                _ = self.advance();
                if (self.isAtEnd()) break;
            }
            _ = self.advance();
        }
        if (self.isAtEnd()) return self.fail("unterminated raw string literal", LexError.UnterminatedString);
        const lexeme = self.src[start..self.pos];
        _ = self.advance(); // closing quote
        // The downstream string-escape decoder interprets backslash escapes.
        // For a raw string, backslashes must remain literal, so double every
        // backslash (`\` -> `\\`) which the decoder folds back to a single one.
        const escaped = try self.escapeBackslashes(lexeme);
        try self.addToken(.string, escaped, ln, cl);
    }

    /// Return a copy of `s` with each backslash doubled. Used for raw strings
    /// so the escape decoder preserves backslashes literally. Allocates only
    /// when a backslash is present; otherwise returns `s` unchanged.
    fn escapeBackslashes(self: *Lexer, s: []const u8) LexError![]const u8 {
        var count: usize = 0;
        for (s) |c| {
            if (c == '\\') count += 1;
        }
        if (count == 0) return s;
        var out = try self.allocator.alloc(u8, s.len + count);
        var j: usize = 0;
        for (s) |c| {
            out[j] = c;
            j += 1;
            if (c == '\\') {
                out[j] = '\\';
                j += 1;
            }
        }
        return out;
    }

    fn lexAnnotation(self: *Lexer) LexError!void {
        const ln = self.line;
        const cl = self.col;
        _ = self.advance(); // @
        // `x @= y`: the augmented matrix product.
        if (self.peek() == '=') {
            _ = self.advance();
            try self.addToken(.at_assign, "@=", ln, cl);
            return;
        }
        // Marca de decorador: el parser lee después la expresión (nombre,
        // nombre punteado o llamada) por su cuenta.
        try self.addToken(.at_decorator, "@", ln, cl);
    }

    fn lexIdentifier(self: *Lexer) LexError!void {
        const start = self.pos;
        const ln = self.line;
        const cl = self.col;
        while (!self.isAtEnd() and (isAlpha(self.peek()) or isDigit(self.peek()))) {
            _ = self.advance();
        }
        const text = self.src[start..self.pos];
        // f-string prefix: f"..." or f'...'
        if ((std.mem.eql(u8, text, "f") or std.mem.eql(u8, text, "F")) and
            !self.isAtEnd() and (self.peek() == '"' or self.peek() == '\''))
        {
            return self.lexFString(ln, cl, false);
        }
        // Raw f-string (`fr"..."`, `rf"..."`, cualquier caja): como una
        // f-string, con las barras del texto literal tomadas tal cual (se
        // duplican para que el procesado de escapes las deje como estaban).
        if (text.len == 2 and hasPrefixChar(text, 'f') and hasPrefixChar(text, 'r') and
            !self.isAtEnd() and (self.peek() == '"' or self.peek() == '\''))
        {
            try self.lexFString(ln, cl, true);
            const tok = &self.tokens.items[self.tokens.items.len - 1];
            var out = std.ArrayList(u8).empty;
            const lx = tok.lexeme;
            var i: usize = 0;
            while (i < lx.len) {
                // A replacement field is code: copied as it is.
                if (lx[i] == '{' and !(i + 1 < lx.len and lx[i + 1] == '{')) {
                    if (fstringField(lx, i + 1)) |f| {
                        try out.appendSlice(self.allocator, lx[i .. f.end + 1]);
                        i = f.end + 1;
                        continue;
                    }
                }
                if (lx[i] == '{' or lx[i] == '}') if (i + 1 < lx.len and lx[i + 1] == lx[i]) {
                    try out.appendSlice(self.allocator, lx[i .. i + 2]);
                    i += 2;
                    continue;
                };
                if (lx[i] == '\\') try out.append(self.allocator, '\\');
                try out.append(self.allocator, lx[i]);
                i += 1;
            }
            tok.lexeme = out.items;
            return;
        }
        // Raw / bytes string prefixes: r"...", b"...", and the combinations
        // rb"..."/br"..." (case-insensitive). `r` disables backslash-escape
        // processing; `b` marks a bytes literal. Both are lexed as a regular
        // `.string` token (the parser/codegen treat bytes like str here); raw
        // strings keep backslashes verbatim.
        if (!self.isAtEnd() and (self.peek() == '"' or self.peek() == '\'') and
            isStringPrefix(text))
        {
            const is_raw = hasPrefixChar(text, 'r');
            const q = self.peek();
            if (is_raw) try self.lexRawString(q, ln, cl) else try self.lexString(q);
            if (hasPrefixChar(text, 'b')) self.tokens.items[self.tokens.items.len - 1].kind = .bytes_string;
            return;
        }
        const kind = keywordKind(text);
        try self.addToken(kind, text, ln, cl);
    }

    fn lexFString(self: *Lexer, ln: usize, cl: usize, raw: bool) LexError!void {
        const quote = self.advance(); // opening quote
        // Triple-quoted f-strings: f"""..."""
        const triple = self.peek() == quote and self.peekAt(1) == quote;
        if (triple) {
            _ = self.advance();
            _ = self.advance();
        }
        const start = self.pos;
        if (triple) {
            while (!self.isAtEnd()) {
                if (self.peek() == quote and self.peekAt(1) == quote and self.peekAt(2) == quote) {
                    const lexeme = self.src[start..self.pos];
                    _ = self.advance();
                    _ = self.advance();
                    _ = self.advance();
                    try self.addToken(.fstring, lexeme, ln, cl);
                    return;
                }
                if (self.peek() == '\\') {
                    self.skipFEscape(raw, quote);
                    continue;
                }
                if (self.peek() == '{') {
                    try self.skipFField();
                    continue;
                }
                _ = self.advance();
            }
            return self.fail("unterminated f-string", LexError.UnterminatedString);
        }
        while (!self.isAtEnd() and self.peek() != quote) {
            if (self.peek() == '\\') {
                self.skipFEscape(raw, quote);
            } else if (self.peek() == '{') {
                try self.skipFField();
            } else {
                _ = self.advance();
            }
        }
        if (self.isAtEnd()) return self.fail("unterminated f-string", LexError.UnterminatedString);
        const lexeme = self.src[start..self.pos];
        _ = self.advance(); // closing quote
        try self.addToken(.fstring, lexeme, ln, cl);
    }

    /// At a `\` of an f-string's text: the escape, `\N{NAME}` whole (its
    /// braces are no field); in a raw one only a quote or a backslash after
    /// it is kept from its meaning (`rf"\{x}"` has a field).
    fn skipFEscape(self: *Lexer, raw: bool, quote: u8) void {
        _ = self.advance();
        if (self.isAtEnd()) return;
        if (raw) {
            if (self.peek() == quote or self.peek() == '\\') _ = self.advance();
            return;
        }
        if (self.peek() == 'N' and self.peekAt(1) == '{') {
            while (!self.isAtEnd() and self.peek() != '}' and self.peek() != quote) _ = self.advance();
            if (!self.isAtEnd() and self.peek() == '}') _ = self.advance();
            return;
        }
        _ = self.advance();
    }

    /// At a `{` of an f-string: `{{`, or a whole replacement field (which
    /// may hold the f-string's own quotes, PEP 701).
    fn skipFField(self: *Lexer) LexError!void {
        if (self.peekAt(1) == '{') {
            _ = self.advance();
            _ = self.advance();
            return;
        }
        const f = fstringField(self.src, self.pos + 1) orelse
            return self.fail("f-string: expecting '}'", LexError.UnterminatedString);
        while (self.pos <= f.end) _ = self.advance();
    }

    fn lexOperator(self: *Lexer) LexError!void {
        const ln = self.line;
        const cl = self.col;
        const c = self.advance();
        switch (c) {
            '+' => {
                if (self.peek() == '=') {
                    _ = self.advance();
                    try self.addToken(.plus_assign, "+=", ln, cl);
                } else {
                    try self.addToken(.plus, "+", ln, cl);
                }
            },
            '-' => {
                if (self.peek() == '>') {
                    _ = self.advance();
                    try self.addToken(.arrow, "->", ln, cl);
                } else if (self.peek() == '=') {
                    _ = self.advance();
                    try self.addToken(.minus_assign, "-=", ln, cl);
                } else {
                    try self.addToken(.minus, "-", ln, cl);
                }
            },
            '*' => {
                if (self.peek() == '*') {
                    _ = self.advance();
                    if (self.peek() == '=') {
                        _ = self.advance();
                        try self.addToken(.starstar_assign, "**=", ln, cl);
                    } else {
                        try self.addToken(.starstar, "**", ln, cl);
                    }
                } else if (self.peek() == '=') {
                    _ = self.advance();
                    try self.addToken(.star_assign, "*=", ln, cl);
                } else {
                    try self.addToken(.star, "*", ln, cl);
                }
            },
            '/' => {
                if (self.peek() == '/') {
                    _ = self.advance();
                    if (self.peek() == '=') {
                        _ = self.advance();
                        try self.addToken(.slashslash_assign, "//=", ln, cl);
                    } else {
                        try self.addToken(.slashslash, "//", ln, cl);
                    }
                } else if (self.peek() == '=') {
                    _ = self.advance();
                    try self.addToken(.slash_assign, "/=", ln, cl);
                } else {
                    try self.addToken(.slash, "/", ln, cl);
                }
            },
            '%' => {
                if (self.peek() == '=') {
                    _ = self.advance();
                    try self.addToken(.percent_assign, "%=", ln, cl);
                } else {
                    try self.addToken(.percent, "%", ln, cl);
                }
            },
            '=' => {
                if (self.peek() == '=') {
                    _ = self.advance();
                    try self.addToken(.eq, "==", ln, cl);
                } else {
                    try self.addToken(.assign, "=", ln, cl);
                }
            },
            '!' => {
                if (self.peek() == '=') {
                    _ = self.advance();
                    try self.addToken(.neq, "!=", ln, cl);
                } else {
                    return self.fail("unexpected character '!'", LexError.UnexpectedCharacter);
                }
            },
            '<' => {
                if (self.peek() == '<') {
                    _ = self.advance();
                    if (self.peek() == '=') {
                        _ = self.advance();
                        try self.addToken(.lshift_assign, "<<=", ln, cl);
                    } else {
                        try self.addToken(.lshift, "<<", ln, cl);
                    }
                } else if (self.peek() == '=') {
                    _ = self.advance();
                    try self.addToken(.le, "<=", ln, cl);
                } else {
                    try self.addToken(.lt, "<", ln, cl);
                }
            },
            '>' => {
                if (self.peek() == '>') {
                    _ = self.advance();
                    if (self.peek() == '=') {
                        _ = self.advance();
                        try self.addToken(.rshift_assign, ">>=", ln, cl);
                    } else {
                        try self.addToken(.rshift, ">>", ln, cl);
                    }
                } else if (self.peek() == '=') {
                    _ = self.advance();
                    try self.addToken(.ge, ">=", ln, cl);
                } else {
                    try self.addToken(.gt, ">", ln, cl);
                }
            },
            '&' => {
                if (self.peek() == '=') {
                    _ = self.advance();
                    try self.addToken(.ampersand_assign, "&=", ln, cl);
                } else {
                    try self.addToken(.ampersand, "&", ln, cl);
                }
            },
            '|' => {
                if (self.peek() == '=') {
                    _ = self.advance();
                    try self.addToken(.pipe_assign, "|=", ln, cl);
                } else {
                    try self.addToken(.pipe, "|", ln, cl);
                }
            },
            '^' => {
                if (self.peek() == '=') {
                    _ = self.advance();
                    try self.addToken(.caret_assign, "^=", ln, cl);
                } else {
                    try self.addToken(.caret, "^", ln, cl);
                }
            },
            '~' => try self.addToken(.tilde, "~", ln, cl),
            '(' => {
                self.paren_depth += 1;
                try self.addToken(.lparen, "(", ln, cl);
            },
            ')' => {
                if (self.paren_depth > 0) self.paren_depth -= 1;
                try self.addToken(.rparen, ")", ln, cl);
            },
            '[' => {
                self.paren_depth += 1;
                try self.addToken(.lbracket, "[", ln, cl);
            },
            ']' => {
                if (self.paren_depth > 0) self.paren_depth -= 1;
                try self.addToken(.rbracket, "]", ln, cl);
            },
            '{' => {
                self.paren_depth += 1;
                try self.addToken(.lbrace, "{", ln, cl);
            },
            '}' => {
                if (self.paren_depth > 0) self.paren_depth -= 1;
                try self.addToken(.rbrace, "}", ln, cl);
            },
            ':' => {
                if (self.peek() == '=') {
                    _ = self.advance();
                    try self.addToken(.walrus, ":=", ln, cl);
                } else {
                    try self.addToken(.colon, ":", ln, cl);
                }
            },
            ',' => try self.addToken(.comma, ",", ln, cl),
            ';' => try self.addToken(.semicolon, ";", ln, cl),
            '.' => {
                // `.5`: a float with no integer part.
                if (isDigit(self.peek())) {
                    const start = self.pos - 1;
                    while (!self.isAtEnd() and (isDigit(self.peek()) or self.peek() == '_')) _ = self.advance();
                    if (self.peek() == 'e' or self.peek() == 'E') {
                        _ = self.advance();
                        if (self.peek() == '+' or self.peek() == '-') _ = self.advance();
                        while (!self.isAtEnd() and isDigit(self.peek())) _ = self.advance();
                    }
                    const lexeme = self.src[start..self.pos];
                    if (self.peek() == 'j' or self.peek() == 'J') {
                        _ = self.advance();
                        try self.addToken(.imag, lexeme, ln, cl);
                    } else try self.addToken(.float, lexeme, ln, cl);
                    return;
                }
                // `...` is the Ellipsis literal; a lone `.` is member access.
                if (self.peek() == '.' and self.peekAt(1) == '.') {
                    _ = self.advance();
                    _ = self.advance();
                    try self.addToken(.ellipsis, "...", ln, cl);
                } else {
                    try self.addToken(.dot, ".", ln, cl);
                }
            },
            else => {
                return self.fail("unexpected character", LexError.UnexpectedCharacter);
            },
        }
    }
};

fn isDigit(c: u8) bool {
    return c >= '0' and c <= '9';
}

fn isHexDigit(c: u8) bool {
    return (c >= '0' and c <= '9') or (c >= 'a' and c <= 'f') or (c >= 'A' and c <= 'F');
}

fn isAlpha(c: u8) bool {
    return (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or c == '_';
}

/// True if `text` is a valid string prefix combination: r, b, rb, br
/// (case-insensitive). `f`/`fr` are handled separately by the f-string path.
fn isStringPrefix(text: []const u8) bool {
    if (text.len == 0 or text.len > 2) return false;
    // `u"..."` (any case): a plain str, as in Python 3.
    if (text.len == 1 and (text[0] == 'u' or text[0] == 'U')) return true;
    var saw_r = false;
    var saw_b = false;
    for (text) |ch| {
        switch (ch) {
            'r', 'R' => {
                if (saw_r) return false;
                saw_r = true;
            },
            'b', 'B' => {
                if (saw_b) return false;
                saw_b = true;
            },
            else => return false,
        }
    }
    return saw_r or saw_b;
}

/// True if the prefix string contains the given prefix char (case-insensitive).
fn hasPrefixChar(text: []const u8, comptime ch: u8) bool {
    const upper = ch - 32; // ascii lower -> upper
    for (text) |c| {
        if (c == ch or c == upper) return true;
    }
    return false;
}

fn keywordKind(text: []const u8) TokenKind {
    const kws = .{
        .{ "def", TokenKind.kw_def },
        .{ "if", TokenKind.kw_if },
        .{ "else", TokenKind.kw_else },
        .{ "elif", TokenKind.kw_elif },
        .{ "while", TokenKind.kw_while },
        .{ "for", TokenKind.kw_for },
        .{ "in", TokenKind.kw_in },
        .{ "return", TokenKind.kw_return },
        .{ "import", TokenKind.kw_import },
        .{ "from", TokenKind.kw_from },
        .{ "as", TokenKind.kw_as },
        .{ "and", TokenKind.kw_and },
        .{ "or", TokenKind.kw_or },
        .{ "not", TokenKind.kw_not },
        .{ "is", TokenKind.kw_is },
        .{ "pass", TokenKind.kw_pass },
        .{ "break", TokenKind.kw_break },
        .{ "continue", TokenKind.kw_continue },
        .{ "class", TokenKind.kw_class },
        .{ "lambda", TokenKind.kw_lambda },
        .{ "global", TokenKind.kw_global },
        .{ "nonlocal", TokenKind.kw_nonlocal },
        .{ "del", TokenKind.kw_del },
        .{ "assert", TokenKind.kw_assert },
        .{ "try", TokenKind.kw_try },
        .{ "except", TokenKind.kw_except },
        .{ "finally", TokenKind.kw_finally },
        .{ "raise", TokenKind.kw_raise },
        .{ "with", TokenKind.kw_with },
        .{ "yield", TokenKind.kw_yield },
        .{ "True", TokenKind.true_kw },
        .{ "False", TokenKind.false_kw },
        .{ "None", TokenKind.none_kw },
    };
    inline for (kws) |kw| {
        if (std.mem.eql(u8, text, kw[0])) return kw[1];
    }
    return .identifier;
}

// ====================== TESTS ======================

const testing = std.testing;

fn kindsOf(allocator: std.mem.Allocator, src: []const u8) ![]TokenKind {
    var lex = Lexer.init(allocator, src);
    const toks = try lex.tokenize();
    var list = std.ArrayList(TokenKind).empty;
    for (toks) |t| try list.append(allocator, t.kind);
    return list.toOwnedSlice(allocator);
}

test "lex integers and floats" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var lex = Lexer.init(a, "42 3.14 100");
    const toks = try lex.tokenize();
    try testing.expectEqual(TokenKind.int, toks[0].kind);
    try testing.expectEqualStrings("42", toks[0].lexeme);
    try testing.expectEqual(TokenKind.float, toks[1].kind);
    try testing.expectEqualStrings("3.14", toks[1].lexeme);
    try testing.expectEqual(TokenKind.int, toks[2].kind);
}

test "lex keywords english python" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var lex = Lexer.init(a, "def if else while for in return import True False and or not");
    const toks = try lex.tokenize();
    const expected = [_]TokenKind{ .kw_def, .kw_if, .kw_else, .kw_while, .kw_for, .kw_in, .kw_return, .kw_import, .true_kw, .false_kw, .kw_and, .kw_or, .kw_not };
    for (expected, 0..) |e, i| {
        try testing.expectEqual(e, toks[i].kind);
    }
}

test "lex operators" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var lex = Lexer.init(a, "+ - * / % == != < > <= >= = ->");
    const toks = try lex.tokenize();
    const expected = [_]TokenKind{ .plus, .minus, .star, .slash, .percent, .eq, .neq, .lt, .gt, .le, .ge, .assign, .arrow };
    for (expected, 0..) |e, i| {
        try testing.expectEqual(e, toks[i].kind);
    }
}

test "lex string" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var lex = Lexer.init(a, "\"hello world\"");
    const toks = try lex.tokenize();
    try testing.expectEqual(TokenKind.string, toks[0].kind);
    try testing.expectEqualStrings("hello world", toks[0].lexeme);
}

test "indent dedent simple" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def f():
        \\    x = 1
        \\    return x
    ;
    const kinds = try kindsOf(a, src);
    try testing.expectEqual(TokenKind.kw_def, kinds[0]);
    try testing.expectEqual(TokenKind.identifier, kinds[1]);
    try testing.expectEqual(TokenKind.lparen, kinds[2]);
    try testing.expectEqual(TokenKind.rparen, kinds[3]);
    try testing.expectEqual(TokenKind.colon, kinds[4]);
    try testing.expectEqual(TokenKind.newline, kinds[5]);
    try testing.expectEqual(TokenKind.indent, kinds[6]);
}

test "comment lines skipped" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\# comment
        \\x = 5
    ;
    const kinds = try kindsOf(a, src);
    try testing.expectEqual(TokenKind.identifier, kinds[0]);
    try testing.expectEqual(TokenKind.assign, kinds[1]);
    try testing.expectEqual(TokenKind.int, kinds[2]);
}

test "tokenize 20 example programs" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const programs = [_][]const u8{
        "x = 5",
        "y = 3.14",
        "name = \"zython\"",
        "active = True",
        "z = 1 + 2 * 3",
        \\def add(a, b):
        \\    return a + b
        ,
        \\if x > 0:
        \\    y = 1
        \\else:
        \\    y = 2
        ,
        \\while x < 10:
        \\    x = x + 1
        ,
        \\for item in items:
        \\    total = total + item
        ,
        "numbers = [1, 2, 3, 4]",
        "import math",
        "r = math.sqrt(16)",
        "first = items[0]",
        "result = (a + b) * (c - d)",
        "ok = a == b and c != d",
        "neg = not active",
        \\def fib(n):
        \\    if n < 2:
        \\        return n
        \\    return fib(n - 1) + fib(n - 2)
        ,
        \\@arena
        \\buffer = [0, 0, 0]
        ,
        "cmp = a <= b or c >= d",
        \\def main():
        \\    x = 10
        \\    y = 20
        \\    s = x + y
        \\    return s
        ,
    };

    inline for (programs) |p| {
        var lex = Lexer.init(a, p);
        const toks = try lex.tokenize();
        try testing.expect(toks.len > 0);
        try testing.expectEqual(TokenKind.eof, toks[toks.len - 1].kind);
    }
}
