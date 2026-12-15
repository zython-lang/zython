// Split into the `typechecker/` directory (typechecker/mod.zig). Re-exports the
// public surface so existing `@import("typechecker.zig")` call sites keep working.
const mod = @import("typechecker/mod.zig");

pub const TypeError = mod.TypeError;
pub const Diagnostic = mod.Diagnostic;
pub const FuncSig = mod.FuncSig;
pub const TypeHints = mod.TypeHints;
pub const TypeChecker = mod.TypeChecker;
pub const isBuiltin = mod.isBuiltin;
pub const ternaryType = @import("typechecker/infer.zig").ternaryType;
pub const retypeNeedsRebind = mod.retypeNeedsRebind;
pub const retypeRebindsScalar = mod.retypeRebindsScalar;
