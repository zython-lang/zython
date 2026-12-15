//! Token kinds and the token struct.

pub const TokenKind = enum {
    // Literals
    int,
    float,
    /// `4j`, `2.5j`: un imaginario (el lexema, sin la `j`).
    imag,
    string,
    /// `b"..."`: un literal de bytes (el lexema, como en `.string`).
    bytes_string,
    true_kw,
    false_kw,
    identifier,

    none_kw,

    // Keywords (Python-native, English)
    kw_def,
    kw_if,
    kw_else,
    kw_elif,
    kw_while,
    kw_for,
    kw_in,
    kw_return,
    kw_import,
    kw_from,
    kw_as,
    kw_and,
    kw_or,
    kw_not,
    kw_is,
    kw_pass,
    kw_break,
    kw_continue,
    kw_class,
    kw_lambda,
    kw_global,
    kw_nonlocal,
    kw_del,
    kw_assert,
    kw_try,
    kw_except,
    kw_finally,
    kw_raise,
    kw_with,
    kw_yield,

    // Memory annotations

    // Decorator marker '@' (followed by a decorator expression)
    at_decorator,

    // Operators
    plus,
    minus,
    star,
    starstar, // **
    slash,
    slashslash, // //
    percent,
    eq, // ==
    neq, // !=
    lt, // <
    gt, // >
    le, // <=
    ge, // >=
    assign, // =
    plus_assign, // +=
    minus_assign, // -=
    star_assign, // *=
    slash_assign, // /=
    slashslash_assign, // //=
    percent_assign, // %=
    starstar_assign, // **=
    ampersand, // &
    fstring, // f"..." raw content
    pipe, // |
    caret, // ^
    tilde, // ~
    lshift, // <<
    rshift, // >>
    ampersand_assign, // &=
    pipe_assign, // |=
    caret_assign, // ^=
    lshift_assign, // <<=
    rshift_assign, // >>=
    at_assign, // @=
    walrus, // :=

    // Delimiters
    lparen,
    rparen,
    lbracket,
    rbracket,
    lbrace,
    rbrace,
    colon,
    comma,
    semicolon, // `a = 1; b = 2`
    dot,
    ellipsis, // ...
    arrow, // ->

    // Layout
    newline,
    indent,
    dedent,

    eof,
};

pub const Token = struct {
    kind: TokenKind,
    lexeme: []const u8,
    line: usize,
    col: usize,
};

pub const LexError = error{
    UnexpectedCharacter,
    UnterminatedString,
    InconsistentIndentation,
    OutOfMemory,
};
