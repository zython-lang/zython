// Aggregate test root. Because this file lives in `src/`, its module path is
// `src/`, so every imported module (including those in subdirectories that
// import siblings via `../`) resolves correctly. `zig build test` uses this as
// the single test root and runs all referenced tests via refAllDeclsRecursive.
comptime {
    _ = @import("lexer/mod.zig");
    _ = @import("ast.zig");
    _ = @import("parser/mod.zig");
    _ = @import("types/mod.zig");
    _ = @import("typechecker/mod.zig");
    _ = @import("mono/mod.zig");
    _ = @import("codegen/mod.zig");
    _ = @import("buildzy/mod.zig");
    _ = @import("cli/mod.zig");
    _ = @import("cli/upgrade.zig");
    _ = @import("ext/mod.zig");
}
