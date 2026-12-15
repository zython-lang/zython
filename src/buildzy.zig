// This file was split into the `buildzy/` directory (buildzy/mod.zig).
// It re-exports the public surface so existing `@import("buildzy.zig")`
// call sites keep working.
const mod = @import("buildzy/mod.zig");

pub const BuildError = mod.BuildError;
pub const Diagnostic = mod.Diagnostic;
pub const Dep = mod.Dep;
pub const BuildConfig = mod.BuildConfig;
pub const Parser = mod.Parser;
pub const parseFile = mod.parseFile;
