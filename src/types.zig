// This file was split into the `types/` directory. It re-exports the public
// surface from `types/mod.zig` so existing `@import("types.zig")` call sites
// keep working until they are migrated to import `types/mod.zig` directly.
const mod = @import("types/mod.zig");

pub const TypeKind = mod.TypeKind;
pub const IntInfo = mod.IntInfo;
pub const FloatInfo = mod.FloatInfo;
pub const Type = mod.Type;
pub const TypeStore = mod.TypeStore;

pub const intTypeForValue = mod.intTypeForValue;
pub const zigTypeName = mod.zigTypeName;
pub const typeSuffix = mod.typeSuffix;
pub const writeSuffix = mod.writeSuffix;
pub const parseAnnotation = mod.parseAnnotation;
pub const paramAnnotation = mod.paramAnnotation;
pub const annotationIsMachine = mod.annotationIsMachine;
pub const isThreadLocal = mod.isThreadLocal;
pub const holdsTyped = mod.holdsTyped;
pub const wider = mod.wider;
