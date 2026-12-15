// This file was split into the `lexer/` directory: token.zig (TokenKind, Token,
// LexError) and mod.zig (the Lexer state machine). It re-exports the public
// surface so existing `@import("lexer.zig")` call sites keep working.
const mod = @import("lexer/mod.zig");

pub const TokenKind = mod.TokenKind;
pub const Token = mod.Token;
pub const LexError = mod.LexError;
pub const Lexer = mod.Lexer;
