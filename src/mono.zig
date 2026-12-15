// Split into the `mono/` directory (mono/mod.zig). Re-exports the public
// surface so existing `@import("mono.zig")` call sites keep working.
const mod = @import("mono/mod.zig");

pub const MonoError = mod.MonoError;
pub const Diagnostic = mod.Diagnostic;
pub const Instance = mod.Instance;
pub const ParamBinding = mod.ParamBinding;
pub const ClosureSpec = mod.ClosureSpec;
pub const FieldMap = mod.FieldMap;
pub const isSetterDecorated = mod.isSetterDecorated;
pub const MethodInstance = mod.MethodInstance;
pub const Monomorphizer = mod.Monomorphizer;
