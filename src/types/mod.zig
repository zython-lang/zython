//! The `types` module: re-exports `Type`, `TypeStore` and the naming helpers.

const std = @import("std");
const type_mod = @import("type.zig");
const store_mod = @import("store.zig");
const names_mod = @import("names.zig");

// Re-export the public surface so callers can keep using `types.X`.
pub const TypeKind = type_mod.TypeKind;
pub const IntInfo = type_mod.IntInfo;
pub const FloatInfo = type_mod.FloatInfo;
pub const Type = type_mod.Type;

pub const TypeStore = store_mod.TypeStore;

pub const intTypeForValue = names_mod.intTypeForValue;
pub const zigTypeName = names_mod.zigTypeName;
pub const typeSuffix = names_mod.typeSuffix;
pub const writeSuffix = names_mod.writeSuffix;
pub const parseAnnotation = names_mod.parseAnnotation;
pub const paramAnnotation = names_mod.paramAnnotation;
pub const annotationIsMachine = names_mod.annotationIsMachine;
pub const isThreadLocal = names_mod.isThreadLocal;
pub const holdsTyped = @import("widen.zig").holdsTyped;
pub const wider = @import("widen.zig").wider;

const testing = std.testing;

test "intTypeForValue defaults to i64 (Python-like)" {
    // Integer literals behave like Python's arbitrary-precision ints: they
    // default to a signed 64-bit word so ordinary arithmetic never overflows.
    try testing.expectEqual(@as(u8, 64), intTypeForValue(5).bits);
    try testing.expectEqual(true, intTypeForValue(5).signed);
    try testing.expectEqual(@as(u8, 64), intTypeForValue(255).bits);
    try testing.expectEqual(@as(u8, 64), intTypeForValue(70000).bits);
    try testing.expectEqual(@as(u8, 64), intTypeForValue(-5).bits);
    try testing.expectEqual(true, intTypeForValue(-5).signed);
    // Values beyond i64 fall back to u64.
    try testing.expectEqual(false, intTypeForValue(@as(i128, std.math.maxInt(i64)) + 1).signed);
}

test "zigTypeName" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store = TypeStore.init(a);
    // Native (annotated) integers keep their fixed width.
    const i32t = try store.mkNativeInt(32, true);
    try testing.expectEqualStrings("i32", try zigTypeName(a, i32t));
    const f64t = try store.mkFloat(64);
    try testing.expectEqualStrings("f64", try zigTypeName(a, f64t));
    // Lists are growable Python lists, lowered to the runtime `ZyList(T)` type
    // (Fase 2), not a fixed Zig slice.
    const listi = try store.mkList(try store.mkNativeInt(64, true));
    try testing.expectEqualStrings("ZyList(i64)", try zigTypeName(a, listi));
    // Boxed Python integers map to the arbitrary-precision ZyInt type.
    const boxed = try store.mkInt(64, true);
    try testing.expectEqualStrings("ZyInt", try zigTypeName(a, boxed));
}
