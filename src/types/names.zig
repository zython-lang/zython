//! Type names: the Zig name of a type, mangling suffixes, and parsing of
//! annotations (`int`, `list[str]`, `i32`, `Optional[...]`).

const std = @import("std");
const type_mod = @import("type.zig");
const store_mod = @import("store.zig");

const Type = type_mod.Type;
const TypeKind = type_mod.TypeKind;
const IntInfo = type_mod.IntInfo;
const TypeStore = store_mod.TypeStore;

/// Clases que el generador emite como `struct` por valor (codegen/valueclass.zig).
/// Su tipo es el struct, no un puntero al objeto. Lo fija el generador antes de
/// emitir; mientras es null, toda instancia es un puntero.
pub var value_classes: ?*const std.StringHashMap(void) = null;

/// Integer type for a literal value. To mirror Python's arbitrary-precision
/// integers (which never overflow on ordinary arithmetic), integer literals
/// default to a signed 64-bit machine word. Values that exceed i64 fall back
/// to u64. Finer-grained sizing is only applied via explicit annotations.
pub fn intTypeForValue(v: i128) IntInfo {
    if (v >= std.math.minInt(i64) and v <= std.math.maxInt(i64)) {
        return .{ .bits = 64, .signed = true };
    }
    if (v >= 0 and v <= std.math.maxInt(u64)) {
        return .{ .bits = 64, .signed = false };
    }
    return .{ .bits = 64, .signed = true };
}

/// Render a type as a Zig type name string.
/// Element type of a collection whose contents never revealed a type (an
/// empty literal that is only ever passed around): its items, should any
/// come, are of any type.
fn elemTypeName(allocator: std.mem.Allocator, elem: ?*Type) std.mem.Allocator.Error![]const u8 {
    const e = elem orelse return allocator.dupe(u8, "ZyAny");
    if (e.kind == .unknown) return allocator.dupe(u8, "ZyAny");
    return zigTypeName(allocator, e);
}

pub fn zigTypeName(allocator: std.mem.Allocator, t: *const Type) ![]const u8 {
    return switch (t.kind) {
        .int => blk: {
            if (t.int.boxed) break :blk allocator.dupe(u8, "ZyInt");
            const prefix: u8 = if (t.int.signed) 'i' else 'u';
            break :blk std.fmt.allocPrint(allocator, "{c}{d}", .{ prefix, t.int.bits });
        },
        .float => std.fmt.allocPrint(allocator, "f{d}", .{t.float.bits}),
        .bool => allocator.dupe(u8, "bool"),
        .string => allocator.dupe(u8, "[]const u8"),
        .void => allocator.dupe(u8, "void"),
        .list => blk: {
            const inner = try elemTypeName(allocator, t.elem);
            // Un array de tamaño fijo es un valor de Zig, no un handle.
            if (t.fixed_len) |n| break :blk std.fmt.allocPrint(allocator, "[{d}]{s}", .{ n, inner });
            break :blk std.fmt.allocPrint(allocator, "ZyList({s})", .{inner});
        },
        .dict => blk: {
            const k = try elemTypeName(allocator, t.key orelse t.elem);
            const v = try elemTypeName(allocator, t.elem);
            break :blk std.fmt.allocPrint(allocator, "ZyDict({s}, {s})", .{ k, v });
        },
        .set => blk: {
            const e = try elemTypeName(allocator, t.elem);
            break :blk std.fmt.allocPrint(allocator, "ZySet({s})", .{e});
        },
        .unknown => allocator.dupe(u8, "anytype"),
        .func => blk: {
            // Un callback de C (`Callable[[A], R]`): puntero a función.
            if (t.ret) |r| {
                var buf = std.ArrayList(u8).empty;
                try buf.appendSlice(allocator, "*const fn (");
                for (t.params, 0..) |p, i| {
                    if (i > 0) try buf.appendSlice(allocator, ", ");
                    try buf.appendSlice(allocator, try cTypeName(allocator, p));
                }
                try buf.appendSlice(allocator, ") callconv(.c) ");
                try buf.appendSlice(allocator, try cTypeName(allocator, r));
                break :blk buf.items;
            }
            break :blk allocator.dupe(u8, "ZyFn");
        },
        .closure => std.fmt.allocPrint(allocator, "__ZyClosure{d}", .{t.closure_id}),
        .closure_union => std.fmt.allocPrint(allocator, "__ZyClosU{d}", .{t.union_id}),
        .bound => std.fmt.allocPrint(allocator, "__ZyBoundM({s}, \"{s}\")", .{ try zigTypeName(allocator, t.elem.?), t.class_name }),
        // Un objeto de Python es una referencia: `b = a` comparte la misma
        // instancia y mutarla por un nombre se ve por el otro. Por eso el valor
        // de una instancia es un puntero al montón, igual que ya ocurría con
        // listas, dicts y sets. El union polimórfico sigue siendo un valor: lo
        // que guarda en cada variante es un puntero.
        // Un puntero opaco de C, no un objeto de Python.
        .instance => if (std.mem.eql(u8, t.class_name, "__ZyCPtr"))
            allocator.dupe(u8, "?*anyopaque")
        else if (t.elem != null and std.mem.eql(u8, t.class_name, "__ZyCoro"))
            // Una corrutina / una tarea de asyncio (rt_async.zig), según lo
            // que dan.
            std.fmt.allocPrint(allocator, "__ZyCoro({s})", .{try zigTypeName(allocator, t.elem.?)})
        else if (t.elem != null and std.mem.eql(u8, t.class_name, "__ZyVec"))
            std.fmt.allocPrint(allocator, "@Vector({d}, {s})", .{ t.fixed_len orelse 1, try zigTypeName(allocator, t.elem.?) })
        else if (t.elem != null and std.mem.eql(u8, t.class_name, "__ZyPtr"))
            // A pointer to a class's struct (`Ptr[Header]`), not to a reference.
            std.fmt.allocPrint(allocator, "ZyPtr({s})", .{blk: {
                const en = try zigTypeName(allocator, t.elem.?);
                break :blk if (t.elem.?.kind == .instance and en.len > 0 and en[0] == '*') en[1..] else en;
            }})
        else if (t.elem != null and std.mem.eql(u8, t.class_name, "__ZyTask"))
            std.fmt.allocPrint(allocator, "*__ZyTask({s})", .{try zigTypeName(allocator, t.elem.?)})
        else if (t.is_polymorphic)
            std.fmt.allocPrint(allocator, "__ZyPoly_{s}", .{t.class_name})
        else if (std.mem.startsWith(u8, t.class_name, "__Zy"))
            // Los objetos integrados del runtime (un fichero, un hash, un
            // proceso) son valores opacos que sus funciones devuelven por
            // valor; no son objetos de Python con identidad.
            allocator.dupe(u8, t.class_name)
        else if (value_classes != null and value_classes.?.contains(t.class_name))
            allocator.dupe(u8, t.class_name)
        else
            std.fmt.allocPrint(allocator, "*{s}", .{t.class_name}),
        .generator => if (t.gen_id == TypeStore.iter_gen_id)
            std.fmt.allocPrint(allocator, "__ZyIter({s})", .{try zigTypeName(allocator, t.elem orelse return error.OutOfMemory)})
        else
            std.fmt.allocPrint(allocator, "__ZyGen{d}", .{t.gen_id}),
        .optional => blk: {
            const inner = try elemTypeName(allocator, t.elem);
            break :blk std.fmt.allocPrint(allocator, "?{s}", .{inner});
        },
        // A bare None whose payload type was never resolved: emit an optional
        // of void so it still lowers to a valid (if empty) Zig type.
        .none => allocator.dupe(u8, "?void"),
        .tuple => blk: {
            // Tuples lower to anonymous Zig tuple structs `struct { T0, T1, ... }`.
            // The empty one is the empty tuple's type (`struct {}` would be
            // a new, distinct struct type in each place it is written).
            if (t.tuple_elems.len == 0) break :blk allocator.dupe(u8, "@TypeOf(.{})");
            var buf = std.ArrayList(u8).empty;
            try buf.appendSlice(allocator, "struct { ");
            for (t.tuple_elems, 0..) |e, i| {
                if (i > 0) try buf.appendSlice(allocator, ", ");
                // An item of no known type: any value (`anytype` is not a
                // type a struct field can have).
                const en = try zigTypeName(allocator, e);
                try buf.appendSlice(allocator, if (std.mem.eql(u8, en, "anytype")) "ZyAny" else en);
            }
            try buf.appendSlice(allocator, " }");
            break :blk buf.toOwnedSlice(allocator);
        },
        .bytes => allocator.dupe(u8, "ZyBytes"),
        .bytearray => allocator.dupe(u8, "ZyBytearray"),
        .range => allocator.dupe(u8, "ZyRange"),
        .dictview => std.fmt.allocPrint(allocator, "ZyDictView({s}, {s}, .{s})", .{ try elemTypeName(allocator, t.key), try elemTypeName(allocator, t.elem), t.class_name["dict_".len..] }),
        .slice => allocator.dupe(u8, "ZySlice"),
        .ellipsis => allocator.dupe(u8, "__ZyEllipsis"),
        .notimplemented => allocator.dupe(u8, "__ZyNotImplemented"),
        .dynamic => allocator.dupe(u8, "ZyAny"),
    };
}

/// Short type suffix used for monomorphized function names. Two types that
/// are not the same give two different suffixes: a specialization is named
/// by its types, and two specializations must never share a name.
pub fn typeSuffix(allocator: std.mem.Allocator, t: *const Type) ![]const u8 {
    var buf = std.ArrayList(u8).empty;
    try writeSuffix(&buf, allocator, t);
    return buf.toOwnedSlice(allocator);
}

/// `typeSuffix`, written at the end of `buf` (no text of its own made: the
/// monomorphizer builds its keys in one buffer, `Monomorphizer.keyPrint`).
pub fn writeSuffix(buf: *std.ArrayList(u8), a: std.mem.Allocator, t: *const Type) std.mem.Allocator.Error!void {
    switch (t.kind) {
        .int => {
            if (t.int.boxed) return buf.appendSlice(a, "int");
            try buf.print(a, "{c}{d}", .{ @as(u8, if (t.int.signed) 'i' else 'u'), t.int.bits });
        },
        .float => try buf.print(a, "f{d}", .{t.float.bits}),
        .bool => try buf.appendSlice(a, "bool"),
        .string => try buf.appendSlice(a, "str"),
        .void => try buf.appendSlice(a, "void"),
        .list => {
            if (t.fixed_len) |n| {
                try buf.print(a, "arr{d}_", .{n});
            } else if (t.var_tuple) try buf.appendSlice(a, "vtuple_") else try buf.appendSlice(a, "list_");
            try writeElemSuffix(buf, a, t.elem);
        },
        .dict => {
            try buf.appendSlice(a, "dict_");
            try writeElemSuffix(buf, a, t.key orelse t.elem);
            try buf.append(a, '_');
            try writeElemSuffix(buf, a, t.elem);
        },
        .set => {
            try buf.appendSlice(a, "set_");
            try writeElemSuffix(buf, a, t.elem);
        },
        .unknown => try buf.appendSlice(a, "unk"),
        .func => {
            // A C callback (`Callable[[A], R]`): its parameters and result.
            if (t.ret) |r| {
                try buf.appendSlice(a, "cfn");
                for (t.params) |p| {
                    try buf.append(a, '_');
                    try writeSuffix(buf, a, p);
                }
                try buf.appendSlice(a, "_ret_");
                return writeSuffix(buf, a, r);
            }
            if (t.class_name.len > 0) return buf.print(a, "fn_{s}", .{t.class_name});
            try buf.appendSlice(a, "fn");
        },
        .closure => try buf.print(a, "closure{d}", .{t.closure_id}),
        .closure_union => try buf.print(a, "closu{d}", .{t.union_id}),
        .bound => {
            try buf.print(a, "bm_{s}_", .{t.class_name});
            try writeSuffix(buf, a, t.elem.?);
        },
        .instance => {
            // The class itself (`cls`), not one of its objects.
            if (t.is_class_ref) try buf.appendSlice(a, "cls_");
            if (t.is_polymorphic) {
                try buf.print(a, "poly_{s}", .{t.class_name});
            } else if (t.elem) |e| {
                if (t.fixed_len) |n| try buf.print(a, "{s}{d}_", .{ t.class_name, n }) else try buf.print(a, "{s}_", .{t.class_name});
                try writeSuffix(buf, a, e);
            } else try buf.appendSlice(a, t.class_name);
        },
        // (The runtime's iterator is one per item type: `iter` and the item.)
        .generator => if (t.gen_id == TypeStore.iter_gen_id) {
            try buf.appendSlice(a, "iter_");
            try writeElemSuffix(buf, a, t.elem);
        } else {
            try buf.print(a, "gen{d}_", .{t.gen_id});
            try writeElemSuffix(buf, a, t.elem);
            if (t.ret) |rt| {
                try buf.appendSlice(a, "_ret_");
                try writeSuffix(buf, a, rt);
            }
        },
        .optional => {
            try buf.appendSlice(a, "opt_");
            try writeElemSuffix(buf, a, t.elem);
        },
        .none => try buf.appendSlice(a, "none"),
        .tuple => {
            try buf.appendSlice(a, "tuple");
            for (t.tuple_elems) |e| {
                try buf.append(a, '_');
                try writeSuffix(buf, a, e);
            }
        },
        .bytes => try buf.appendSlice(a, "bytes"),
        .bytearray => try buf.appendSlice(a, "bytearray"),
        .range => try buf.appendSlice(a, "range"),
        .dictview => {
            try buf.print(a, "{s}_", .{t.class_name});
            try writeElemSuffix(buf, a, t.key);
            try buf.append(a, '_');
            try writeElemSuffix(buf, a, t.elem);
        },
        .slice => try buf.appendSlice(a, "slice"),
        .ellipsis => try buf.appendSlice(a, "ellipsis"),
        .notimplemented => try buf.appendSlice(a, "notimplemented"),
        .dynamic => try buf.appendSlice(a, "any"),
    }
}

/// The suffix of an element type that may not be resolved yet.
fn writeElemSuffix(buf: *std.ArrayList(u8), a: std.mem.Allocator, e: ?*const Type) std.mem.Allocator.Error!void {
    if (e) |x| return writeSuffix(buf, a, x);
    try buf.appendSlice(a, "unk");
}

/// Parse an explicit type annotation string (from build.zy or signatures).
/// La posición del primer `|` fuera de corchetes, si lo hay.
fn topLevelPipe(text: []const u8) ?usize {
    var depth: usize = 0;
    for (text, 0..) |c, i| {
        switch (c) {
            '[' => depth += 1,
            ']' => depth -|= 1,
            '|' => if (depth == 0) return i,
            else => {},
        }
    }
    return null;
}

/// Whether an annotation is `ThreadLocal[T]` (`zython.lowlevel`), as written
/// or as the linker names it.
pub fn isThreadLocal(text: []const u8) bool {
    return std.mem.startsWith(u8, text, "ThreadLocal[") or std.mem.indexOf(u8, text, ".ThreadLocal[") != null or
        std.mem.indexOf(u8, text, "_lowlevel_ThreadLocal[") != null;
}

/// Whether an annotation names a machine type (`i32`, `u8`, `f32`, `f64`,
/// `Int[N]`, `Static[T]`, `Ptr[T]`, `Vec[T, N]`, `array[T, N]`, of
/// `zython.lowlevel` and `bare`; also inside another, `list[f32]`): it fixes
/// the storage, and a value of another type converts going in. A Python
/// type (`int`, `float`, `list[int]`) does not change the value: the name
/// holds what it is given.
pub fn annotationIsMachine(text: []const u8) bool {
    if (std.mem.indexOf(u8, text, "_lowlevel_") != null or std.mem.indexOf(u8, text, "bare_cap_") != null or
        std.mem.indexOf(u8, text, "_layout_") != null) return true;
    const subscripted = [_][]const u8{ "Int", "UInt", "Static", "ThreadLocal", "Ptr", "Vec", "Aligned", "array" };
    const plain = [_][]const u8{ "f16", "f32", "f64", "f80", "f128", "Cap", "ptr" };
    var i: usize = 0;
    while (i < text.len) {
        if (!(std.ascii.isAlphabetic(text[i]) or text[i] == '_')) {
            i += 1;
            continue;
        }
        const start = i;
        while (i < text.len and (std.ascii.isAlphanumeric(text[i]) or text[i] == '_')) i += 1;
        const tok = text[start..i];
        if (fixedWidth(tok) != null) return true;
        for (plain) |p| if (std.mem.eql(u8, tok, p)) return true;
        if (i < text.len and text[i] == '[') for (subscripted) |s| if (std.mem.eql(u8, tok, s)) return true;
    }
    return false;
}

/// El tipo de un parámetro anotado que recibe `actual`. Una anotación genérica
/// sin parámetros (`list`, `dict`, `set`, `tuple`) no fija los elementos:
/// si llega el mismo contenedor con elementos conocidos, vale el que llega
/// (`def f(x: list)` con `["a"]` es una lista de str).
pub fn paramAnnotation(store: *TypeStore, text_in: []const u8, actual: ?*Type) !?*Type {
    const ann = (try parseAnnotation(store, text_in)) orelse return null;
    const a = actual orelse return ann;
    const text = std.mem.trim(u8, text_in, " ");
    const bare = [_][]const u8{ "list", "List", "dict", "Dict", "set", "Set", "frozenset", "tuple", "Tuple" };
    for (bare) |b| if (std.mem.eql(u8, text, b)) {
        // (`x: tuple` given a tuple: that tuple, its items' types.)
        if ((std.mem.eql(u8, b, "tuple") or std.mem.eql(u8, b, "Tuple")) and (a.kind == .tuple or a.var_tuple)) return a;
        if (a.kind == ann.kind) {
            const known = switch (a.kind) {
                .list, .set => a.elem != null and a.elem.?.kind != .unknown,
                .dict => a.key != null and a.key.?.kind != .unknown and a.elem != null and a.elem.?.kind != .unknown,
                .tuple => true,
                else => false,
            };
            if (known) return a;
        }
        return ann;
    };
    return ann;
}

pub fn parseAnnotation(store: *TypeStore, text_in: []const u8) !?*Type {
    var text = std.mem.trim(u8, text_in, " ");
    if (text.len >= 2 and ((text[0] == '"' and text[text.len - 1] == '"') or (text[0] == '\'' and text[text.len - 1] == '\''))) {
        text = std.mem.trim(u8, text[1 .. text.len - 1], " ");
    }
    // A machine type imported from `zython.lowlevel` (the linker's name).
    if (std.mem.startsWith(u8, text, "__zy_zython_lowlevel_")) text = text["__zy_zython_lowlevel_".len..];
    // `A | None` (PEP 604) es `Optional[A]`. Otra unión (`int | str`) es un
    // valor dinámico, como `Any`.
    if (topLevelPipe(text)) |bar| {
        const l = std.mem.trim(u8, text[0..bar], " ");
        const r = std.mem.trim(u8, text[bar + 1 ..], " ");
        if (topLevelPipe(r) == null) {
            if (std.mem.eql(u8, r, "None")) {
                const inner = (try parseAnnotation(store, l)) orelse return null;
                return try store.mkOptional(inner);
            }
            if (std.mem.eql(u8, l, "None")) {
                const inner = (try parseAnnotation(store, r)) orelse return null;
                return try store.mkOptional(inner);
            }
        }
        return try store.mkDynamic();
    }
    const map = .{
        .{ "i8", TypeKind.int, @as(u8, 8), true },
        .{ "i16", TypeKind.int, @as(u8, 16), true },
        .{ "i32", TypeKind.int, @as(u8, 32), true },
        .{ "i64", TypeKind.int, @as(u8, 64), true },
        .{ "u8", TypeKind.int, @as(u8, 8), false },
        .{ "u16", TypeKind.int, @as(u8, 16), false },
        .{ "u32", TypeKind.int, @as(u8, 32), false },
        .{ "u64", TypeKind.int, @as(u8, 64), false },
    };
    inline for (map) |m| {
        if (std.mem.eql(u8, text, m[0])) {
            // Fixed-width annotations map to native integers for Zig interop.
            return try store.mkNativeInt(m[2], m[3]);
        }
    }
    // Cualquier ancho: `i128`, `u24`, y `Int[N]`/`UInt[N]` de Codon (enteros
    // de máquina de N bits, con signo o sin él; hasta 255).
    if (fixedWidth(text)) |fw| return try store.mkNativeInt(fw.bits, fw.signed);
    // `ThreadLocal[T]` of `zython.lowlevel`: a module variable of type T
    // each thread has its own copy of (codegen makes it `threadlocal`).
    if (isThreadLocal(text)) {
        const lb = std.mem.indexOfScalar(u8, text, '[').?;
        if (text[text.len - 1] == ']') return try parseAnnotation(store, text[lb + 1 .. text.len - 1]);
    }
    // `Static[T]` of `zython.lowlevel`: a parameter known when compiling;
    // its type is T as a machine type (codegen makes it `comptime`).
    if (std.mem.startsWith(u8, text, "Static[") or std.mem.indexOf(u8, text, ".Static[") != null or std.mem.indexOf(u8, text, "_lowlevel_Static[") != null) {
        const lb = std.mem.indexOfScalar(u8, text, '[').?;
        if (text[text.len - 1] == ']') {
            const inner_t = (try parseAnnotation(store, text[lb + 1 .. text.len - 1])) orelse return null;
            if (inner_t.kind == .int and inner_t.int.boxed) return try store.mkNativeInt(64, true);
            return inner_t;
        }
    }
    // `Aligned[T, N]` of `bare.layout`: a field of type T aligned to N
    // bytes (codegen/classes.zig `fieldAlign`).
    if (text.len > 0 and text[text.len - 1] == ']') if (std.mem.indexOfScalar(u8, text, '[')) |lb| {
        const head = text[0..lb];
        if (std.mem.eql(u8, head, "Aligned") or std.mem.endsWith(u8, head, ".Aligned") or std.mem.endsWith(u8, head, "_layout_Aligned")) {
            const inner = text[lb + 1 .. text.len - 1];
            const comma = std.mem.lastIndexOfScalar(u8, inner, ',') orelse return null;
            return parseAnnotation(store, std.mem.trim(u8, inner[0..comma], " "));
        }
    };
    // `Vec[T, N]` of `zython.lowlevel`: N lanes of the machine type T.
    if (text.len > 0 and text[text.len - 1] == ']') if (std.mem.indexOfScalar(u8, text, '[')) |lb| {
        const head = text[0..lb];
        if (std.mem.eql(u8, head, "Vec") or std.mem.endsWith(u8, head, ".Vec") or std.mem.endsWith(u8, head, "_lowlevel_Vec")) {
            const inner = text[lb + 1 .. text.len - 1];
            const comma = std.mem.lastIndexOfScalar(u8, inner, ',') orelse return null;
            const n = std.fmt.parseInt(u32, std.mem.trim(u8, inner[comma + 1 ..], " "), 0) catch return null;
            const et = (try parseAnnotation(store, inner[0..comma])) orelse return null;
            const elem = if (et.kind == .int and et.int.boxed) try store.mkNativeInt(64, true) else et;
            const v = try store.mkAioValue("__ZyVec", elem);
            v.fixed_len = n;
            return v;
        }
    };
    // `Ptr[T]` of `zython.lowlevel` (also `ll.Ptr[T]`): a typed pointer.
    // Python's `int` in it is a machine word (`i64`), as in C.
    if (text.len > 0 and text[text.len - 1] == ']') if (std.mem.indexOfScalar(u8, text, '[')) |lb| {
        const head = text[0..lb];
        if (std.mem.eql(u8, head, "Ptr") or std.mem.endsWith(u8, head, ".Ptr") or std.mem.endsWith(u8, head, "_lowlevel_Ptr")) {
            const inner_t = (try parseAnnotation(store, text[lb + 1 .. text.len - 1])) orelse return null;
            const elem = if (inner_t.kind == .int and inner_t.int.boxed) try store.mkNativeInt(64, true) else inner_t;
            return try store.mkAioValue("__ZyPtr", elem);
        }
    };
    // `Cap` of `bare.cap`: a capability (codegen/rt_bare.zig).
    if (std.mem.eql(u8, text, "Cap") or std.mem.endsWith(u8, text, ".Cap") or std.mem.eql(u8, text, "bare_cap_Cap") or std.mem.eql(u8, text, "__zy_bare_cap_Cap")) return try store.mkInstance("__ZyCap");
    // `ptr`: un puntero opaco, el handle que devuelve una biblioteca de C
    // (una ventana de SDL, un contexto de litehtml). El programa solo lo pasa
    // de vuelta, nunca lo desreferencia, que es como se usan estos handles.
    if (std.mem.eql(u8, text, "ptr")) return try store.mkInstance("__ZyCPtr");
    if (std.mem.eql(u8, text, "f32")) return try store.mkFloat(32);
    if (std.mem.eql(u8, text, "f64")) return try store.mkFloat(64);
    if (std.mem.eql(u8, text, "float")) return try store.mkFloat(64);
    // Python's `int` is the arbitrary-precision boxed integer.
    if (std.mem.eql(u8, text, "int")) return try store.mkInt(64, true);
    if (std.mem.eql(u8, text, "None")) return try store.mkVoid();
    if (std.mem.eql(u8, text, "bool")) return try store.mkBool();
    if (std.mem.eql(u8, text, "str") or std.mem.eql(u8, text, "string")) return try store.mkString();
    if (std.mem.eql(u8, text, "bytes")) return try store.mkBytes();
    if (std.mem.eql(u8, text, "bytearray")) return try store.mkBytearray();
    if (std.mem.eql(u8, text, "range")) return try store.mkRange();
    if (std.mem.eql(u8, text, "slice")) return try store.mkSlice();
    // Python's `Any` (and the `object` root) map to the dynamic runtime value.
    // (`typing.Any` by the name the linker gives the class of typing.py,
    // in that module's annotations and in those of code that imports it.)
    if (std.mem.eql(u8, text, "Any") or std.mem.eql(u8, text, "object") or std.mem.eql(u8, text, "zy_typing__Any")) return try store.mkDynamic();
    // Bare (un-parametrized) generic names default to dynamic element types.
    if (std.mem.eql(u8, text, "list") or std.mem.eql(u8, text, "List"))
        return try store.mkList(try store.mkDynamic());
    if (std.mem.eql(u8, text, "dict") or std.mem.eql(u8, text, "Dict"))
        return try store.mkDict(try store.mkDynamic(), try store.mkDynamic());
    if (std.mem.eql(u8, text, "set") or std.mem.eql(u8, text, "Set") or
        std.mem.eql(u8, text, "frozenset")) return try store.mkSet(try store.mkDynamic());
    // A tuple of any length and items (`t: tuple = (1, 2)`), as
    // `tuple[Any, ...]`: not the empty tuple.
    if (std.mem.eql(u8, text, "tuple") or std.mem.eql(u8, text, "Tuple"))
        return try store.mkVarTuple(try store.mkDynamic());
    // PEP 585 / typing subscripted generics: `name[ args ]`.
    if (parseSubscript(store, text)) |res| return res;
    // Un nombre que no es ninguno de los anteriores es el de una **clase del
    // programa**: `list[Snapshot]` tiene que dar una lista de `Snapshot`, no de
    // valores dinámicos. Si la clase no existe, el error sale más adelante y
    // con su nombre, que es mejor que convertirlo en dinámico en silencio.
    if (isIdentifier(text)) {
        if (store.class_names) |cn| if (!cn.contains(text) and !std.mem.startsWith(u8, text, "__Zy")) return null;
        return try store.mkInstance(text);
    }
    return null;
}

const FixedWidth = struct { bits: u8, signed: bool };
fn fixedWidth(text: []const u8) ?FixedWidth {
    var signed = true;
    var digits: []const u8 = "";
    if (text.len >= 2 and (text[0] == 'i' or text[0] == 'u')) {
        signed = text[0] == 'i';
        digits = text[1..];
    } else if (std.mem.startsWith(u8, text, "Int[") and std.mem.endsWith(u8, text, "]")) {
        digits = std.mem.trim(u8, text[4 .. text.len - 1], " ");
    } else if (std.mem.startsWith(u8, text, "UInt[") and std.mem.endsWith(u8, text, "]")) {
        signed = false;
        digits = std.mem.trim(u8, text[5 .. text.len - 1], " ");
    } else return null;
    const n = std.fmt.parseInt(u16, digits, 10) catch return null;
    if (n == 0 or n > 255) return null;
    return .{ .bits = @intCast(n), .signed = signed };
}

/// El tipo de C de un parámetro de callback: el opaco `ptr` es `?*anyopaque`,
/// `None` es `void`; lo demás, su nombre de Zig.
fn cTypeName(allocator: std.mem.Allocator, t: *const Type) std.mem.Allocator.Error![]const u8 {
    if (t.kind == .void or t.kind == .none) return allocator.dupe(u8, "void");
    return zigTypeName(allocator, t) catch return error.OutOfMemory;
}

/// ¿Es este texto un identificador de Python? (letra o `_`, luego alfanuméricos).
fn isIdentifier(text: []const u8) bool {
    if (text.len == 0) return false;
    const c0 = text[0];
    if (!(std.ascii.isAlphabetic(c0) or c0 == '_')) return false;
    for (text[1..]) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '_')) return false;
    }
    return true;
}

/// Parse a subscripted type annotation `Base[arg, arg, ...]` (PEP 585 / typing).
/// Returns the resolved container type, or null when `text` is not subscripted
/// or the base is unrecognized. Inner args are parsed recursively via
/// `parseAnnotation`, so arbitrary nesting works (`dict[str, list[int]]`).
fn parseSubscript(store: *TypeStore, text: []const u8) ?*Type {
    const lb = std.mem.indexOfScalar(u8, text, '[') orelse return null;
    if (text.len == 0 or text[text.len - 1] != ']') return null;
    const base = std.mem.trim(u8, text[0..lb], " ");
    const inner = text[lb + 1 .. text.len - 1];

    // `array[T, N]`: un array de tamaño fijo, un valor de Zig. La longitud es
    // un número, no un tipo, así que se parsea aquí y no por el camino común.
    if (std.mem.eql(u8, base, "array")) {
        const comma = std.mem.lastIndexOfScalar(u8, inner, ',') orelse return null;
        const elem_txt = std.mem.trim(u8, inner[0..comma], " ");
        const len_txt = std.mem.trim(u8, inner[comma + 1 ..], " ");
        const n = std.fmt.parseInt(u32, len_txt, 10) catch return null;
        const et = (parseAnnotation(store, elem_txt) catch return null) orelse return null;
        const arr = store.mkList(et) catch return null;
        arr.fixed_len = n;
        return arr;
    }

    // `Callable[[A, B], R]`: una función que C llama (un callback). En Zig,
    // un puntero a función con convención de C.
    if (std.mem.eql(u8, base, "Callable")) {
        const t_in = std.mem.trim(u8, inner, " ");
        if (t_in.len < 2 or t_in[0] != '[') return null;
        const close = std.mem.lastIndexOfScalar(u8, t_in, ']') orelse return null;
        const ps_txt = t_in[1..close];
        const rest = std.mem.trim(u8, t_in[close + 1 ..], " ,");
        var ps = std.ArrayList(*Type).empty;
        var it = std.mem.splitScalar(u8, ps_txt, ',');
        while (it.next()) |p| {
            const pt = std.mem.trim(u8, p, " ");
            if (pt.len == 0) continue;
            ps.append(store.arena, (parseAnnotation(store, pt) catch return null) orelse return null) catch return null;
        }
        const rt = (parseAnnotation(store, if (rest.len == 0) "None" else rest) catch return null) orelse return null;
        return store.alloc(.{ .kind = .func, .params = ps.items, .ret = rt }) catch null;
    }

    // Split the inner text on top-level commas (ignoring nested brackets).
    var args: [8]?*Type = .{null} ** 8;
    var nargs: usize = 0;
    // `tuple[int, ...]`: a tuple of any length.
    var variadic = false;
    var depth: usize = 0;
    var start: usize = 0;
    var i: usize = 0;
    while (i <= inner.len) : (i += 1) {
        const at_end = i == inner.len;
        const c = if (at_end) @as(u8, ',') else inner[i];
        if (!at_end and c == '[') depth += 1;
        if (!at_end and c == ']') {
            if (depth > 0) depth -= 1;
        }
        if ((at_end or c == ',') and depth == 0) {
            const piece = std.mem.trim(u8, inner[start..i], " ");
            if (piece.len > 0 and nargs < args.len) {
                // `...` (Ellipsis in `tuple[int, ...]`) carries no element type.
                if (std.mem.eql(u8, piece, "...")) {
                    variadic = true;
                } else {
                    args[nargs] = parseAnnotation(store, piece) catch null;
                    nargs += 1;
                }
            }
            start = i + 1;
        }
    }

    // A part that names no type here (`List[math.ndarray]`): the annotation
    // constrains nothing (Python does not read it), as `X` alone; the type
    // comes from the values.
    for (args[0..nargs]) |a| if (a == null) return null;
    const dyn = store.mkDynamic() catch return null;
    const a0 = if (nargs >= 1 and args[0] != null) args[0].? else dyn;
    const a1 = if (nargs >= 2 and args[1] != null) args[1].? else dyn;

    if (std.mem.eql(u8, base, "list") or std.mem.eql(u8, base, "List") or
        std.mem.eql(u8, base, "Sequence") or std.mem.eql(u8, base, "Iterable"))
        return store.mkList(a0) catch null;
    if (std.mem.eql(u8, base, "set") or std.mem.eql(u8, base, "Set") or
        std.mem.eql(u8, base, "frozenset") or std.mem.eql(u8, base, "FrozenSet"))
        return store.mkSet(a0) catch null;
    if (std.mem.eql(u8, base, "dict") or std.mem.eql(u8, base, "Dict") or
        std.mem.eql(u8, base, "Mapping"))
        return store.mkDict(a0, a1) catch null;
    if (std.mem.eql(u8, base, "tuple") or std.mem.eql(u8, base, "Tuple")) {
        // Of any length (as `tuple(xs)` gives).
        if (variadic) return store.mkVarTuple(a0) catch null;
        var elems = store.arena.alloc(*Type, nargs) catch return store.mkTuple(&.{}) catch null;
        var k: usize = 0;
        while (k < nargs) : (k += 1) elems[k] = if (args[k]) |a| a else dyn;
        return store.mkTuple(elems) catch null;
    }
    if (std.mem.eql(u8, base, "Optional"))
        return store.mkOptional(a0) catch null;
    return null;
}
