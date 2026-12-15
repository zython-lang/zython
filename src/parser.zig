// Split into the `parser/` directory (parser/mod.zig). Re-exports the public
// surface so existing `@import("parser.zig")` call sites keep working.
const mod = @import("parser/mod.zig");

pub const ParseError = mod.ParseError;
pub const Parser = mod.Parser;
