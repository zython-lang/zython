// ---- runtime/14_bytes_range_print.zig ----
// ---- Fase 0: tuple / bytes / bytearray / range / slice / singletons ----
// The Ellipsis and NotImplemented singletons. Zero-sized marker structs so
// they cost nothing at runtime but carry a distinct type for dispatch/print.
// (Held as a dynamic value, printed by their names; one byte each, so each
// cell has an address of its own: a pointer to a zero-sized value has none,
// and the two singletons were then the same object.)
const __ZyEllipsis = struct {
    __zy_pad: u8 = 0,
    pub fn __zy_str_m(_: *const @This()) []const u8 {
        return "Ellipsis";
    }
    pub fn __zy_repr_m(_: *const @This()) []const u8 {
        return "Ellipsis";
    }
};
const __ZyNotImplemented = struct {
    __zy_pad: u8 = 0,
    pub fn __zy_str_m(_: *const @This()) []const u8 {
        return "NotImplemented";
    }
    pub fn __zy_repr_m(_: *const @This()) []const u8 {
        return "NotImplemented";
    }
};
const __zy_Ellipsis: __ZyEllipsis = .{};
const __zy_NotImplemented: __ZyNotImplemented = .{};
/// The one object each of them is, as a dynamic value.
var __zy_ellipsis_cell: __ZyEllipsis = .{};
var __zy_notimpl_cell: __ZyNotImplemented = .{};

// Immutable byte string. Backed by a `[]const u8`; methods never mutate.
const ZyBytes = struct {
    data: []const u8 = "",
    /// Dentro de un dinámico se imprime como valor (`b'..'`), no como objeto.
    const __zy_prints = true;
    const __zy_pytype = "bytes";
    fn __zy_eq_m(self: ZyBytes, o: ZyBytes) bool { return std.mem.eql(u8, self.data, o.data); }
    fn fromSlice(s: []const u8) ZyBytes { return .{ .data = s }; }
    fn len(self: ZyBytes) i64 { return @intCast(self.data.len); }
    // __ZIndex a single byte (Python `b[i]` -> int), with negative-index support.
    fn getTry(self: ZyBytes, i: i64) __zy_RErr!ZyInt {
        var idx = i;
        const n: i64 = @intCast(self.data.len);
        if (idx < 0) idx += n;
        if (idx < 0 or idx >= n) return __zy_raise(__ZY_INDEX_ERROR, "index out of range");
        return ZyInt.fromI64(self.data[@intCast(idx)]);
    }
    fn get(self: ZyBytes, i: i64) ZyInt {
        return self.getTry(i) catch __zy_unhandled();
    }
    fn eql(self: ZyBytes, other: ZyBytes) bool { return std.mem.eql(u8, self.data, other.data); }
};

// Mutable byte string (Python bytearray). Grows via an ArrayList of bytes.
// Un objeto mutable que se comparte, como `list`: la estructura es un
// asa y los bytes viven detrás de un puntero (`b = a; b.append(1)` cambia
// `a`, como en Python).
const ZyBytearray = struct {
    items: *std.ArrayList(u8),
    /// Its name in Python (`type(x).__name__`, `isinstance` of a dynamic);
    /// inside a dynamic value it prints as a value (`bytearray(b'..')`).
    const __zy_pytype = "bytearray";
    const __zy_prints = true;
    fn init() ZyBytearray {
        const p = __zy_coll_alloc().create(std.ArrayList(u8)) catch @panic("MemoryError");
        p.* = .empty;
        return .{ .items = p };
    }
    fn fromSlice(s: []const u8) ZyBytearray {
        var self = ZyBytearray.init();
        self.items.appendSlice(__zy_coll_alloc(), s) catch @panic("MemoryError");
        return self;
    }
    fn len(self: *const ZyBytearray) i64 { return @intCast(self.items.items.len); }
    /// `ba.append(x)`: an int in range(0, 256) (a dynamic value holding
    /// one too), else CPython's ValueError.
    fn append(self: *ZyBytearray, b: anytype) void {
        if (comptime @TypeOf(b) == ZyAny) {
            const bv = b.builtinValue();
            if (bv != .int and bv != .boolean) @panic(std.fmt.allocPrint(__zy_str_alloc(), "TypeError: '{s}' object cannot be interpreted as an integer", .{__zy_type_repr_name(__zy_dyn_typename(b))}) catch "TypeError");
        }
        const n: i64 = __zy_i64_of(b);
        if (n < 0 or n > 255) @panic("ValueError: byte must be in range(0, 256)");
        self.items.append(__zy_coll_alloc(), @intCast(n)) catch @panic("MemoryError");
    }
    fn getTry(self: *const ZyBytearray, i: i64) __zy_RErr!ZyInt {
        var idx = i;
        const n: i64 = @intCast(self.items.items.len);
        if (idx < 0) idx += n;
        if (idx < 0 or idx >= n) return __zy_raise(__ZY_INDEX_ERROR, "bytearray index out of range");
        return ZyInt.fromI64(self.items.items[@intCast(idx)]);
    }
    fn get(self: *const ZyBytearray, i: i64) ZyInt {
        return self.getTry(i) catch __zy_unhandled();
    }
    fn setTry(self: *ZyBytearray, i: i64, b: anytype) __zy_RErr!void {
        var idx = i;
        const n: i64 = @intCast(self.items.items.len);
        if (idx < 0) idx += n;
        if (idx < 0 or idx >= n) return __zy_raise(__ZY_INDEX_ERROR, "bytearray index out of range");
        self.items.items[@intCast(idx)] = try byteOfTry(b);
    }
    fn set(self: *ZyBytearray, i: i64, b: anytype) void {
        self.setTry(i, b) catch __zy_unhandled();
    }
    fn slice(self: *const ZyBytearray) []const u8 { return self.items.items; }
    fn byteOfTry(b: anytype) __zy_RErr!u8 {
        if (comptime @typeInfo(@TypeOf(b)) == .optional) return byteOfTry(b.?);
        if (comptime @TypeOf(b) == ZyAny) return byteOfTry(__zy_dyn_as(ZyInt, b));
        const v: i64 = if (@TypeOf(b) == ZyInt) b.small() else @intCast(b);
        if (v < 0 or v > 255) return __zy_raise(__ZY_VALUE_ERROR, "byte must be in range(0, 256)");
        return @intCast(v);
    }
    fn byteOf(b: anytype) u8 {
        return byteOfTry(b) catch __zy_unhandled();
    }
    /// `extend(x)`: otro bytes-like o un iterable de enteros.
    fn extend(self: *ZyBytearray, x: anytype) void {
        const T = @TypeOf(x);
        if (T == ZyBytes or T == ZyBytearray or comptime isStringType(T)) {
            const v = __zy_b_view(x);
            // Una copia: `ba.extend(ba)` lee de lo que está creciendo.
            const cp = __zy_coll_alloc().dupe(u8, v) catch @panic("MemoryError");
            self.items.appendSlice(__zy_coll_alloc(), cp) catch @panic("MemoryError");
            return;
        }
        if (comptime T == ZyAny) {
            // A bytes object held as a dynamic value, or an iterable of ints.
            if (x == .obj and x.obj.vt == __zy_obj_vt(ZyBytes)) {
                const p: *ZyBytes = @ptrCast(@alignCast(x.obj.ptr));
                return self.extend(p.*);
            }
            if (x == .obj and x.obj.vt == __zy_obj_vt(ZyBytearray)) {
                const p: *ZyBytearray = @ptrCast(@alignCast(x.obj.ptr));
                return self.extend(p.*);
            }
            for (x.iterSlice()) |e| self.items.append(__zy_coll_alloc(), byteOf(e)) catch @panic("MemoryError");
            return;
        }
        // An optional bytes: what it holds (None, Python's TypeError).
        if (comptime @typeInfo(T) == .optional) {
            if (x) |v| return self.extend(v);
            __zy_raise(__ZY_TYPE_ERROR, "can't concat NoneType to bytearray") catch {};
            __zy_unhandled();
        }
        // Any other iterable of ints, as iteration takes it.
        for (__zy_as_slice(x)) |e| self.items.append(__zy_coll_alloc(), byteOf(e)) catch @panic("MemoryError");
    }
    /// `ba.__iadd__(b)`, `ba.__imul__(n)`: the in-place operators by name.
    fn __iadd__(self: *ZyBytearray, v: anytype) ZyBytearray { return __zy_inplace('+', self, v); }
    fn __imul__(self: *ZyBytearray, n: anytype) ZyBytearray { return __zy_inplace('*', self, n); }
    /// `ba *= n`: the bytes repeated `n` times, in place (none for `n <= 0`).
    fn imul(self: *ZyBytearray, n_in: anytype) void {
        const n = __zy_i64_of(n_in);
        if (n <= 0) return self.items.clearRetainingCapacity();
        const once = __zy_coll_alloc().dupe(u8, self.items.items) catch @panic("MemoryError");
        var r: i64 = 1;
        while (r < n) : (r += 1) self.items.appendSlice(__zy_coll_alloc(), once) catch @panic("MemoryError");
    }
    fn insert(self: *ZyBytearray, i: i64, b: anytype) void {
        const n: i64 = @intCast(self.items.items.len);
        var k = i;
        if (k < 0) k += n;
        if (k < 0) k = 0;
        if (k > n) k = n;
        self.items.insert(__zy_coll_alloc(), @intCast(k), byteOf(b)) catch @panic("MemoryError");
    }
    fn popTry(self: *ZyBytearray, i: ?i64) __zy_RErr!ZyInt {
        const n: i64 = @intCast(self.items.items.len);
        if (n == 0) return __zy_raise(__ZY_INDEX_ERROR, "pop from empty bytearray");
        var k = i orelse n - 1;
        if (k < 0) k += n;
        if (k < 0 or k >= n) return __zy_raise(__ZY_INDEX_ERROR, "pop index out of range");
        return ZyInt.fromI64(self.items.orderedRemove(@intCast(k)));
    }
    fn pop(self: *ZyBytearray, i: ?i64) ZyInt { return self.popTry(i) catch __zy_unhandled(); }
    /// `del ba[i]`: the byte at `i` goes (IndexError if there is none).
    fn delTry(self: *ZyBytearray, i: i64) __zy_RErr!void {
        const n: i64 = @intCast(self.items.items.len);
        const k = if (i < 0) i + n else i;
        if (k < 0 or k >= n) return __zy_raise(__ZY_INDEX_ERROR, "bytearray index out of range");
        _ = self.items.orderedRemove(@intCast(k));
    }
    fn del(self: *ZyBytearray, i: i64) void { self.delTry(i) catch __zy_unhandled(); }
    fn removeTry(self: *ZyBytearray, b: anytype) __zy_RErr!void {
        const v = byteOf(b);
        const k = std.mem.indexOfScalar(u8, self.items.items, v) orelse return __zy_raise(__ZY_VALUE_ERROR, "value not found in bytearray");
        _ = self.items.orderedRemove(k);
    }
    fn remove(self: *ZyBytearray, b: anytype) void { self.removeTry(b) catch __zy_unhandled(); }
    fn clear(self: *ZyBytearray) void { self.items.clearRetainingCapacity(); }
    fn reverse(self: *ZyBytearray) void { std.mem.reverse(u8, self.items.items); }
    fn copy(self: *const ZyBytearray) ZyBytearray { return ZyBytearray.fromSlice(self.items.items); }
};

// `bytes(x)` / `bytearray(x)` constructors. From an int -> that many zero
// bytes; from a string -> its UTF-8 bytes; from a list of ints -> those bytes.
fn __zy_bytes(x: anytype) ZyBytes {
    const T = @TypeOf(x);
    // A new object of its own: the result is owned (and freed) apart from
    // the argument, which stays alive.
    if (T == ZyBytes) return .{ .data = __zy_bytes_dupe(x.data) };
    if (T == ZyBytearray) return .{ .data = __zy_bytes_dupe(x.items.items) };
    if (comptime isStringType(T)) return .{ .data = __zy_bytes_dupe(x) };
    // A dynamic value: what it holds.
    if (T == ZyAny) {
        const xv = x.builtinValue();
        switch (xv) {
            .obj => {
                if (xv.obj.vt == __zy_obj_vt(ZyBytes)) return __zy_bytes(@as(*ZyBytes, @ptrCast(@alignCast(xv.obj.ptr))).*);
                if (xv.obj.vt == __zy_obj_vt(ZyBytearray)) return __zy_bytes(@as(*ZyBytearray, @ptrCast(@alignCast(xv.obj.ptr))).*);
                // An object of a class: its `__bytes__`, else its ints.
                if (__zy_rt_has(xv, "__bytes__")) {
                    const r = __zy_dyn_callmethod_try(xv, "__bytes__", .{}, __zy_kwdict(.{})) catch __zy_unhandled();
                    return __zy_bytes(r);
                }
                if (__zy_rt_has(xv, "__iter__") or __zy_rt_has(xv, "__getitem__")) {
                    var out = std.ArrayList(u8).empty;
                    for (xv.iterSlice()) |e| {
                        const v = e.asI64();
                        if (v < 0 or v > 255) @panic("ValueError: bytes must be in range(0, 256)");
                        out.append(__zy_coll_alloc(), @intCast(v)) catch @panic("MemoryError");
                    }
                    return .{ .data = out.items };
                }
            },
            .int, .boolean => return __zy_bytes(xv.asZyInt()),
            .list, .tuple => {
                var out = std.ArrayList(u8).empty;
                for (xv.iterSlice()) |e| {
                    const v = e.asI64();
                    if (v < 0 or v > 255) @panic("ValueError: bytes must be in range(0, 256)");
                    out.append(__zy_coll_alloc(), @intCast(v)) catch @panic("MemoryError");
                }
                return .{ .data = out.items };
            },
            .str => @panic("TypeError: string argument without an encoding"),
            else => {},
        }
        @panic("TypeError: cannot convert object to bytes");
    }
    // `bytes(range(a, b))`: its values, each a byte.
    if (T == ZyRange) {
        var out = std.ArrayList(u8).empty;
        var i = x.start;
        while (if (x.step > 0) i < x.stop else i > x.stop) : (i += x.step) {
            if (i < 0 or i > 255) @panic("ValueError: bytes must be in range(0, 256)");
            out.append(__zy_coll_alloc(), @intCast(i)) catch @panic("MemoryError");
        }
        return .{ .data = out.items };
    }
    if (T == ZyInt or comptime @typeInfo(T) == .int) {
        const n: usize = @intCast(@max(if (T == ZyInt) x.small() else @as(i64, @intCast(x)), 0));
        const buf = __zy_coll_alloc().alloc(u8, n) catch return ZyBytes.fromSlice("");
        @memset(buf, 0);
        return .{ .data = buf };
    }
    // Iterable of ints (ZyList or slice).
    if (comptime @typeInfo(T) == .@"struct" and @hasField(T, "items")) {
        var out = std.ArrayList(u8).empty;
        for (x.items.items) |e| {
            const v: u8 = ZyBytearray.byteOf(e);
            out.append(__zy_coll_alloc(), v) catch @panic("MemoryError");
        }
        return ZyBytes.fromSlice(out.items);
    }
    // A tuple of ints (`bytes((c,))`).
    if (comptime @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) {
        var out = std.ArrayList(u8).empty;
        inline for (x) |e| out.append(__zy_coll_alloc(), ZyBytearray.byteOf(e)) catch @panic("MemoryError");
        return ZyBytes.fromSlice(out.items);
    }
    return ZyBytes.fromSlice("");
}
fn __zy_bytes_empty() ZyBytes { return ZyBytes.fromSlice(""); }
/// `bytes.translate(tabla, delete)`: borra los bytes de `delete` y cambia
/// cada uno de los demás por su posición en `tabla` (256 bytes, o None).
fn __zy_b_translate(s: []const u8, table: ?[]const u8, delete: []const u8) []const u8 {
    if (table) |t| if (t.len != 256) {
        __zy_raise(__ZY_VALUE_ERROR, "translation table must be 256 characters long") catch {};
        __zy_unhandled();
    };
    var del = [_]bool{false} ** 256;
    for (delete) |c| del[c] = true;
    var out = std.ArrayList(u8).empty;
    for (s) |c| {
        if (del[c]) continue;
        out.append(__zy_str_alloc(), if (table) |t| t[c] else c) catch @panic("MemoryError");
    }
    return out.items;
}
/// `bytes.maketrans(desde, hacia)`: la tabla de 256 bytes de `translate`.
fn __zy_bytes_maketrans(frm: anytype, to: anytype) ZyBytes {
    return __zy_bytes_maketrans_try(frm, to) catch __zy_unhandled();
}
fn __zy_bytes_maketrans_try(frm: anytype, to: anytype) __zy_RErr!ZyBytes {
    const a = __zy_bytes_of(frm);
    const b = __zy_bytes_of(to);
    if (a.len != b.len) return __zy_raise(__ZY_VALUE_ERROR, "maketrans arguments must have same length");
    const t = __zy_str_alloc().alloc(u8, 256) catch @panic("MemoryError");
    for (t, 0..) |*x, i| x.* = @intCast(i);
    for (a, b) |x, y| t[x] = y;
    return ZyBytes.fromSlice(t);
}
fn __zy_bytes_concat(a: ZyBytes, b: ZyBytes) ZyBytes {
    const buf = __zy_str_alloc().alloc(u8, a.data.len + b.data.len) catch @panic("MemoryError");
    @memcpy(buf[0..a.data.len], a.data);
    @memcpy(buf[a.data.len..], b.data);
    return .{ .data = buf };
}
/// `b.hex()`: dos cifras hexadecimales por byte.
fn __zy_bytes_hex(d: []const u8) []const u8 {
    const buf = __zy_str_alloc().alloc(u8, d.len * 2) catch @panic("MemoryError");
    const digits = "0123456789abcdef";
    for (d, 0..) |c, i| {
        buf[2 * i] = digits[c >> 4];
        buf[2 * i + 1] = digits[c & 15];
    }
    return buf;
}
/// `bytes.fromhex("0a ff")`: los espacios entre bytes se ignoran.
fn __zy_bytes_fromhex_try(s: []const u8) __zy_RErr!ZyBytes {
    var out = std.ArrayList(u8).empty;
    var i: usize = 0;
    while (i < s.len) {
        if (std.ascii.isWhitespace(s[i])) {
            i += 1;
            continue;
        }
        if (i + 1 >= s.len) return __zy_raise(__ZY_VALUE_ERROR, "non-hexadecimal number found in fromhex() arg");
        const hi = std.fmt.charToDigit(s[i], 16) catch return __zy_raise(__ZY_VALUE_ERROR, "non-hexadecimal number found in fromhex() arg");
        const lo = std.fmt.charToDigit(s[i + 1], 16) catch return __zy_raise(__ZY_VALUE_ERROR, "non-hexadecimal number found in fromhex() arg");
        out.append(__zy_str_alloc(), hi * 16 + lo) catch @panic("MemoryError");
        i += 2;
    }
    return .{ .data = out.items };
}
fn __zy_bytes_fromhex(s: []const u8) ZyBytes {
    return __zy_bytes_fromhex_try(s) catch __zy_unhandled();
}
/// `s.encode()`: el texto ya es UTF-8.
fn __zy_str_encode_b(s: []const u8) ZyBytes {
    return .{ .data = s };
}
/// `s.encode(encoding)`: `s.encode(encoding, "strict")`.
fn __zy_str_encode_enc(s: []const u8, enc_in: []const u8) ZyBytes {
    return __zy_str_encode_full(s, enc_in, "strict");
}
fn __zy_bytearray(x: anytype) ZyBytearray {
    const T = @TypeOf(x);
    if (T == ZyBytearray) return x.copy();
    // `bytearray(n)` reserva **una** vez. Pasar por `__zy_bytes` dejaba
    // atrás dos buffers de n bytes por llamada, y en un bucle de
    // fotogramas eso son megabytes por segundo.
    if (T == ZyInt or comptime @typeInfo(T) == .int) {
        const n: usize = @intCast(@max(if (T == ZyInt) x.small() else @as(i64, @intCast(x)), 0));
        var out = ZyBytearray.init();
        out.items.appendNTimes(__zy_coll_alloc(), 0, n) catch @panic("MemoryError");
        return out;
    }
    const b = __zy_bytes(x);
    return ZyBytearray.fromSlice(b.data);
}
fn __zy_bytearray_empty() ZyBytearray { return ZyBytearray.init(); }

// Lazy range object: start/stop/step with no materialized storage. Supports
// len, membership, indexing and iteration (via its own next()).
const ZyRange = struct {
    /// Its type as Python names it (`type(r)`, a dynamic value's).
    pub const __zy_pytype = "range";
    pub const __zy_typename = "<class 'range'>";
    start: i64 = 0,
    stop: i64 = 0,
    step: i64 = 1,
    fn len(self: ZyRange) i64 {
        if (self.step > 0) {
            if (self.stop <= self.start) return 0;
            return @divFloor(self.stop - self.start - 1, self.step) + 1;
        } else {
            if (self.stop >= self.start) return 0;
            return @divFloor(self.start - self.stop - 1, -self.step) + 1;
        }
    }
    fn get(self: ZyRange, i: i64) ZyInt {
        var idx = i;
        const n = self.len();
        if (idx < 0) idx += n;
        if (idx < 0 or idx >= n) @panic("IndexError: range object index out of range");
        return ZyInt.fromI64(self.start + idx * self.step);
    }
    /// The integer `v` is, for `in`/`index`/`count` (null: no int, never in
    /// a range).
    fn intOf(v: anytype) ?i64 {
        const T = @TypeOf(v);
        if (comptime T == ZyAny) return switch (v.builtinValue()) {
            .int => |i| i.toI64(),
            .boolean => |b| @intFromBool(b),
            else => null,
        };
        if (comptime T == ZyInt) return v.small();
        if (comptime T == bool) return @intFromBool(v);
        return @intCast(v);
    }
    fn contains(self: ZyRange, v: anytype) bool {
        const x = intOf(v) orelse return false;
        if (self.step > 0) {
            if (x < self.start or x >= self.stop) return false;
        } else {
            if (x > self.start or x <= self.stop) return false;
        }
        return @mod(x - self.start, self.step) == 0;
    }
    /// `r.index(x)`: the position of `x`, or ValueError as CPython words it.
    fn index_try(self: ZyRange, v: anytype) __zy_RErr!ZyInt {
        if (self.contains(v)) {
            const x = intOf(v).?;
            return ZyInt.fromI64(@divExact(x - self.start, self.step));
        }
        const x = intOf(v) orelse return __zy_raise(__ZY_VALUE_ERROR, "sequence.index(x): x not in sequence");
        var buf: [48]u8 = undefined;
        return __zy_raise(__ZY_VALUE_ERROR, std.fmt.bufPrint(&buf, "{d} is not in range", .{x}) catch "value is not in range");
    }
    fn index(self: ZyRange, v: anytype) ZyInt { return self.index_try(v) catch __zy_unhandled(); }
    /// `r.count(x)`: 1 when `x` is in the range, else 0 (a range has no repeats).
    fn count(self: ZyRange, v: anytype) ZyInt {
        return ZyInt.fromI64(if (self.contains(v)) 1 else 0);
    }
    // Iterator state lives in a separate cursor struct so the range itself
    // stays an immutable description.
    const Iter = struct {
        cur: i64,
        stop: i64,
        step: i64,
        fn next(self: *Iter) ?ZyInt {
            if ((self.step > 0 and self.cur >= self.stop) or (self.step < 0 and self.cur <= self.stop)) return null;
            const v = self.cur;
            self.cur += self.step;
            return ZyInt.fromI64(v);
        }
    };
    fn iter(self: ZyRange) Iter { return .{ .cur = self.start, .stop = self.stop, .step = self.step }; }
};
/// `range(a, *t)`: the call's own arguments, then the items of `t`.
fn __zy_range_star_try(pre: anytype, star: anytype) __zy_RErr!ZyRange {
    var xs: [3]i64 = undefined;
    var n: usize = 0;
    inline for (@typeInfo(@TypeOf(pre)).@"struct".fields) |f| {
        if (n < 3) xs[n] = @field(pre, f.name);
        n += 1;
    }
    for (__zy_native_star(star)) |v| {
        if (n < 3) xs[n] = __zy_i64_of(v);
        n += 1;
    }
    if (n == 0) return __zy_raise(__ZY_TYPE_ERROR, "range expected at least 1 argument, got 0");
    if (n > 3) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "range expected at most 3 arguments, got {d}", .{n}) catch "TypeError");
    return switch (n) {
        1 => __zy_range1(xs[0]),
        2 => __zy_range2(xs[0], xs[1]),
        else => __zy_range3(xs[0], xs[1], xs[2]),
    };
}
fn __zy_range_star(pre: anytype, star: anytype) ZyRange {
    return __zy_range_star_try(pre, star) catch __zy_unhandled();
}
fn __zy_range1(stop: anytype) ZyRange {
    const s: i64 = if (@TypeOf(stop) == ZyInt) stop.small() else @intCast(stop);
    return .{ .start = 0, .stop = s, .step = 1 };
}
fn __zy_range2(start: anytype, stop: anytype) ZyRange {
    const a: i64 = if (@TypeOf(start) == ZyInt) start.small() else @intCast(start);
    const b: i64 = if (@TypeOf(stop) == ZyInt) stop.small() else @intCast(stop);
    return .{ .start = a, .stop = b, .step = 1 };
}
fn __zy_range3(start: anytype, stop: anytype, step: anytype) ZyRange {
    const a: i64 = if (@TypeOf(start) == ZyInt) start.small() else @intCast(start);
    const b: i64 = if (@TypeOf(stop) == ZyInt) stop.small() else @intCast(stop);
    const c: i64 = if (@TypeOf(step) == ZyInt) step.small() else @intCast(step);
    if (c == 0) @panic("ValueError: range() arg 3 must not be zero");
    return .{ .start = a, .stop = b, .step = c };
}

// A slice object `slice(start, stop, step)`. Bounds are optional (Python
// uses None); we model "absent" with a present:bool flag per field.
const ZySlice = struct {
    pub const __zy_pytype = "slice";
    pub const __zy_typename = "<class 'slice'>";
    pub const __zy_dyncall = __zy_slice_dyncall;
    start: ?i64 = null,
    stop: ?i64 = null,
    step: ?i64 = null,
    pub fn __zy_eq_m(self: ZySlice, o: ZySlice) bool {
        return std.meta.eql(self, o);
    }
};
fn __zy_slice_dyncall(p: *anyopaque, name: []const u8, args: ZyAny, _: ZyAny) __zy_RErr!ZyAny {
    const s: *const ZySlice = @ptrCast(@alignCast(p));
    if (std.mem.eql(u8, name, "indices")) {
        const xs = args.iterSlice();
        if (xs.len != 1) return __zy_raise(__ZY_TYPE_ERROR, "slice.indices() takes exactly one argument");
        const r = try __zy_slice_indices_try(s.*, __zy_i64(xs[0]));
        var out = ZyList(ZyAny).init();
        out.append(ZyAny.from(r[0]));
        out.append(ZyAny.from(r[1]));
        out.append(ZyAny.from(r[2]));
        return .{ .tuple = __zy_box_handle(out) };
    }
    return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'slice' object has no attribute '{s}'", .{name}) catch "AttributeError");
}
/// `s.start` / `s.stop` / `s.step`: an int or None.
fn __zy_slice_part(v: ?i64) ?ZyInt {
    return if (v) |x| ZyInt.fromI64(x) else null;
}
/// `slice.indices(n)`: the start, stop and step a sequence of length `n`
/// would use, as CPython computes them.
fn __zy_slice_indices(s: ZySlice, n: i64) struct { ZyInt, ZyInt, ZyInt } {
    return __zy_slice_indices_try(s, n) catch __zy_unhandled();
}
fn __zy_slice_indices_try(s: ZySlice, n: i64) __zy_RErr!struct { ZyInt, ZyInt, ZyInt } {
    const step = s.step orelse 1;
    if (step == 0) return __zy_raise(__ZY_VALUE_ERROR, "slice step cannot be zero");
    const lo: i64 = if (step < 0) -1 else 0;
    const hi: i64 = if (step < 0) n - 1 else n;
    var start: i64 = if (s.start) |v| v else (if (step < 0) hi else lo);
    var stop: i64 = if (s.stop) |v| v else (if (step < 0) lo else hi);
    if (s.start != null) {
        if (start < 0) { start += n; if (start < lo) start = lo; } else if (start > hi) start = hi;
    }
    if (s.stop != null) {
        if (stop < 0) { stop += n; if (stop < lo) stop = lo; } else if (stop > hi) stop = hi;
    }
    return .{ ZyInt.fromI64(start), ZyInt.fromI64(stop), ZyInt.fromI64(step) };
}
fn __zy_slice_obj1(stop: anytype) ZySlice {
    return .{ .stop = __zy_opt_i64(stop) };
}
fn __zy_slice_obj2(start: anytype, stop: anytype) ZySlice {
    return .{ .start = __zy_opt_i64(start), .stop = __zy_opt_i64(stop) };
}
fn __zy_slice_obj3(start: anytype, stop: anytype, step: anytype) ZySlice {
    return .{ .start = __zy_opt_i64(start), .stop = __zy_opt_i64(stop), .step = __zy_opt_i64(step) };
}
// Coerce an argument (int / ZyInt / null) to ?i64 for slice fields.
fn __zy_opt_i64(v: anytype) ?i64 {
    const T = @TypeOf(v);
    if (comptime T == @TypeOf(null) or T == void) return null;
    if (comptime @typeInfo(T) == .optional) {
        if (v) |__zy_payload| return __zy_opt_i64(__zy_payload) else return null;
    }
    if (T == ZyInt) return v.small();
    // A value of no fixed type: None, or an int (a bool too).
    if (comptime T == ZyAny) return if (v == .none) null else __zy_i64(v);
    if (comptime T == bool) return @intFromBool(v);
    return @intCast(v);
}

fn __zy_print_dict(w: *__ZyBuf, v: anytype) void {
    const mode: u8 = if (comptime @hasField(@TypeOf(v), "hidx") and @hasField(@TypeOf(v.hidx.*), "mode")) v.hidx.mode else 0;
    if (mode != 0) {
        const empty = v.len() == 0;
        const VT = @TypeOf(v.items.items[0].value);
        // (Counts of any type too: a Counter held as a dynamic value is
        // still one, its counts compared when it runs.)
        const numeric = comptime (VT == ZyInt or VT == ZyAny or @typeInfo(VT) == .int or @typeInfo(VT) == .float);
        if (numeric and mode == __ZyDictMode.counter) {
            if (empty) return w.writeAll("Counter()");
            w.writeAll("Counter({");
            const mc = v.most_common(null);
            for (mc.items.items, 0..) |e, i| {
                if (i > 0) w.writeAll(", ");
                __zy_print_repr(w, e[0]);
                w.writeAll(": ");
                __zy_print_repr(w, e[1]);
            }
            return w.writeAll("})");
        }
        if (mode == __ZyDictMode.ordered) {
            if (empty) return w.writeAll("OrderedDict()");
            w.writeAll("OrderedDict(");
        } else {
            w.writeAll("defaultdict(");
            // A factory held as a value (a class, a partial): its repr.
            if (mode == __ZyDictMode.dd_func and v.hidx.dflt_box != null and v.hidx.dflt != null) {
                __zy_print_repr(w, @as(*const ZyAny, @ptrCast(@alignCast(v.hidx.dflt.?))).*);
            } else w.writeAll(__ZyDictMode.factoryName(mode));
            w.writeAll(", ");
        }
    }
    // (A dict that holds itself: `{...}` where it comes again, as CPython's
    // `Py_ReprEnter`.)
    const rid = @intFromPtr(v.items);
    if (!__ZyReprGuard.enter(rid)) return w.writeAll(if (mode != 0) "{...})" else "{...}");
    defer __ZyReprGuard.leave(rid);
    w.writeAll("{");
    var first = true;
    var dit = v.iter();
    while (dit.next()) |e| {
        if (!first) w.writeAll(", ");
        first = false;
        __zy_print_repr(w, e.key);
        w.writeAll(": ");
        __zy_print_repr(w, e.value);
    }
    w.writeAll("}");
    if (mode != 0) w.writeAll(")");
}

fn __zy_print_set(w: *__ZyBuf, v: anytype) void {
    const frozen = comptime @hasField(@TypeOf(v), "frozen");
    const is_frozen = if (frozen) v.frozen else false;
    if (v.slice().len == 0) {
        w.writeAll(if (is_frozen) "frozenset()" else "set()");
        return;
    }
    if (is_frozen) w.writeAll("frozenset(");
    w.writeAll("{");
    for (v.slice(), 0..) |e, i| {
        if (i > 0) w.writeAll(", ");
        __zy_print_repr(w, e);
    }
    w.writeAll("}");
    if (is_frozen) w.writeAll(")");
}

/// ¿Es un objeto de una clase del programa sin `__repr__` (ni `__str__`,
/// si `for_str`)? Entonces se imprime como CPython: `<__main__.C object at 0x...>`.
fn __zy_plain_obj(comptime T: type, comptime for_str: bool) bool {
    if (@typeInfo(T) != .@"struct") return false;
    if (!@hasDecl(T, "__zy_pyname")) return false;
    if (@hasDecl(T, "__zy_repr_m")) return false;
    if (for_str and @hasDecl(T, "__zy_str_m")) return false;
    return true;
}
/// `object()`: un objeto sin nada, que solo vale por su identidad (un
/// centinela: `_FALTA = object()`).
const __ZyObjectCell = struct {
    __zy_pad: u8 = 0,
    pub const __zy_pyname = "object";
    pub const __zy_builtin_obj = true;
};
const __ZyObject = *__ZyObjectCell;
fn __zy_object_new() __ZyObject {
    const p = __zy_pool_create(__ZyObjectCell);
    p.* = .{};
    return p;
}
fn __zy_print_plain_obj(w: *__ZyBuf, comptime T: type, addr: usize) void {
    var buf: [48]u8 = undefined;
    if (comptime @hasDecl(T, "__zy_builtin_obj")) {
        w.writeAll("<object object at ");
        w.writeAll(std.fmt.bufPrint(&buf, "0x{x}", .{addr}) catch "0x0");
        w.writeAll(">");
        return;
    }
    w.writeAll("<");
    w.writeAll(if (comptime @hasDecl(T, "__zy_module")) T.__zy_module else "__main__");
    w.writeAll(".");
    w.writeAll(T.__zy_pyname);
    w.writeAll(" object at ");
    w.writeAll(std.fmt.bufPrint(&buf, "0x{x}", .{addr}) catch "0x0");
    w.writeAll(">");
}
fn __zy_print_repr(w: *__ZyBuf, v: anytype) void {
    // (A class of the program held as its type: its class object.)
    if (comptime @TypeOf(v) == type) {
        if (comptime @typeInfo(v) == .@"struct" and @hasDecl(v, "__zy_pyname")) return __zy_print_repr(w, __zy_class_obj(v));
    }
    if (comptime __zy_isObjPtr(@TypeOf(v))) {
        const C = @typeInfo(@TypeOf(v)).pointer.child;
        if (comptime __zy_plain_obj(C, false)) return __zy_print_plain_obj(w, C, @intFromPtr(v));
        // `__repr__` on the object itself, not on a copy (its `id`, and the
        // attributes set by name, are those of its address).
        if (comptime @typeInfo(C) == .@"struct" and @hasDecl(C, "__zy_repr_m")) {
            w.print("{s}", .{@constCast(v).__zy_repr_m()});
            return;
        }
        return __zy_print_repr(w, v.*);
    }
    if (comptime __zy_plain_obj(@TypeOf(v), false)) return __zy_print_plain_obj(w, @TypeOf(v), @intFromPtr(&v));
    const T = @TypeOf(v);
    if (comptime @typeInfo(T) == .optional) {
        if (v) |__zy_inner| { __zy_print_repr(w, __zy_inner); } else { w.print("None", .{}); }
        return;
    }
    if (T == ZyAny) {
        v.repr(w);
        return;
    }
    // A class defining __repr__ prints through it, including inside
    // containers (Python uses repr for a container's elements).
    if (comptime (@typeInfo(T) == .@"struct" or @typeInfo(T) == .@"union" or @typeInfo(T) == .@"enum") and @hasDecl(T, "__zy_repr_m")) {
        w.print("{s}", .{v.__zy_repr_m()});
        return;
    }
    if (comptime isStringType(T)) {
        __zy_write_str_repr(w, v);
    } else {
        __zy_print_one(w, v);
    }
}

// Un dict y un conjunto **los dos** tienen índice hash (`findIdx`), así que
// distinguirlos por ahí confundía uno con otro: `print({1, 2, 3})` ni
// compilaba, porque el conjunto se imprimía como si tuviera entradas de
// dict. Lo que solo tiene un dict es el par clave/valor.
fn __zy_isDict(comptime __ZT: type) bool {
    return @hasDecl(__ZT, "keysList");
}
fn __zy_isSet(comptime __ZT: type) bool {
    return @hasDecl(__ZT, "add") and @hasField(__ZT, "items") and !__zy_isDict(__ZT);
}
fn __zy_isList(comptime __ZT: type) bool {
    return @hasDecl(__ZT, "append") and @hasDecl(__ZT, "slice") and @hasField(__ZT, "items") and !@hasDecl(__ZT, "add");
}
fn __zy_print_list(w: *__ZyBuf, v: anytype) void {
    const tup = comptime @hasField(@TypeOf(v), "is_tuple");
    const is_t = if (tup) v.is_tuple else false;
    if (comptime @hasField(@TypeOf(v), "is_deque")) {
        if (v.is_deque) {
            w.writeAll("deque([");
            for (v.items.items, 0..) |e, i| {
                if (i > 0) w.writeAll(", ");
                __zy_print_repr(w, e);
            }
            w.writeAll("]");
            if (v.maxlen1 != 0) {
                var nb: [24]u8 = undefined;
                w.writeAll(", maxlen=");
                w.writeAll(std.fmt.bufPrint(&nb, "{d}", .{v.maxlen1 - 1}) catch "?");
            }
            w.writeAll(")");
            return;
        }
    }
    // (A list that holds itself: `[...]` where it comes again.)
    const rid = @intFromPtr(v.items);
    if (!__ZyReprGuard.enter(rid)) return w.writeAll(if (is_t) "(...)" else "[...]");
    defer __ZyReprGuard.leave(rid);
    w.writeAll(if (is_t) "(" else "[");
    for (v.items.items, 0..) |e, i| {
        if (i > 0) w.writeAll(", ");
        __zy_print_repr(w, e);
    }
    if (is_t and v.items.items.len == 1) w.writeAll(",");
    w.writeAll(if (is_t) ")" else "]");
}
/// The containers whose repr is being written (`Py_ReprEnter`): one met
/// again inside itself is written `[...]` / `{...}`.
const __ZyReprGuard = struct {
    threadlocal var ids: [64]usize = undefined;
    threadlocal var n: usize = 0;
    fn enter(id: usize) bool {
        for (ids[0..n]) |x| if (x == id) return false;
        if (n < ids.len) {
            ids[n] = id;
            n += 1;
        }
        return true;
    }
    fn leave(id: usize) void {
        if (n > 0 and ids[n - 1] == id) n -= 1;
    }
};
/// `tuple(xs)` de un iterable cualquiera: una tupla de longitud variable.
fn __zy_tuple_from(comptime __ZE: type, xs: anytype) ZyList(__ZE) {
    var out = __zy_list_copy(__ZE, xs);
    out.is_tuple = true;
    return out;
}
/// `t.count(v)` de una tupla fija (un struct de Zig).
fn __zy_tuple_count(t: anytype, v: anytype) ZyInt {
    // (Items and value of any types: Python's `==`, `__zy_deep_eq`.)
    var n: i64 = 0;
    inline for (t) |e| {
        if (__zy_deep_eq(e, v)) n += 1;
    }
    return ZyInt.fromI64(n);
}
/// `t.index(v)` de una tupla fija: la primera posición, o ValueError.
fn __zy_tuple_index_try(t: anytype, v: anytype) __zy_RErr!ZyInt {
    inline for (t, 0..) |e, i| {
        if (__zy_deep_eq(e, v)) return ZyInt.fromI64(@intCast(i));
    }
    return __zy_raise(__ZY_VALUE_ERROR, "tuple.index(x): x not in tuple");
}
fn __zy_tuple_index(t: anytype, v: anytype) ZyInt {
    return __zy_tuple_index_try(t, v) catch __zy_unhandled();
}
/// `type(xs).__name__` de una lista: `list`, `tuple` o `deque`.
fn __zy_list_type_name(v: anytype) []const u8 {
    if (v.is_tuple) return "tuple";
    if (v.is_deque) return "deque";
    return "list";
}
/// `type(d).__name__` de un dict: `dict`, `Counter`, `defaultdict`, `OrderedDict`.
fn __zy_dict_type_name(v: anytype) []const u8 {
    const m = v.hidx.mode;
    if (m == 0) return "dict";
    if (m == __ZyDictMode.counter) return "Counter";
    if (m == __ZyDictMode.ordered) return "OrderedDict";
    return "defaultdict";
}
/// ¿Es una tupla? (una lista con la marca, o una tupla de Zig)
fn __zy_is_vtuple(v: anytype) bool {
    const T = @TypeOf(v);
    if (comptime @typeInfo(T) == .@"struct" and @hasField(T, "is_tuple")) return v.is_tuple;
    return false;
}

fn __zy_print_one(w: *__ZyBuf, v: anytype) void {
    // A class of the program held as its type (`print(C)`): its class
    // object, `<class '__main__.C'>`.
    if (comptime @TypeOf(v) == type) {
        if (comptime @typeInfo(v) == .@"struct" and @hasDecl(v, "__zy_pyname")) return __zy_print_one(w, __zy_class_obj(v));
    }
    if (comptime @TypeOf(v) == @TypeOf(null) or @TypeOf(v) == void) {
        w.print("None", .{});
        return;
    }
    // A SIMD vector (`zython.lowlevel.Vec`): `Vec([1.0, 2.0])`.
    if (comptime @typeInfo(@TypeOf(v)) == .vector) {
        const n = @typeInfo(@TypeOf(v)).vector.len;
        w.print("Vec([", .{});
        inline for (0..n) |i| {
            if (i > 0) w.print(", ", .{});
            __zy_print_one(w, __zy_ll_py(v[i]));
        }
        w.print("])", .{});
        return;
    }
    if (comptime __zy_isObjPtr(@TypeOf(v))) {
        const C = @typeInfo(@TypeOf(v)).pointer.child;
        if (comptime __zy_plain_obj(C, true)) return __zy_print_plain_obj(w, C, @intFromPtr(v));
        // `__str__`/`__repr__` on the object itself, not on a copy: the
        // attributes set by name (`setattr`) are kept by its address.
        if (comptime (@typeInfo(C) == .@"struct") and @hasDecl(C, "__zy_str_m")) {
            w.print("{s}", .{@constCast(v).__zy_str_m()});
            return;
        }
        if (comptime (@typeInfo(C) == .@"struct") and @hasDecl(C, "__zy_repr_m")) {
            w.print("{s}", .{@constCast(v).__zy_repr_m()});
            return;
        }
        return __zy_print_one(w, v.*);
    }
    if (comptime __zy_plain_obj(@TypeOf(v), true)) return __zy_print_plain_obj(w, @TypeOf(v), @intFromPtr(&v));
    const T = @TypeOf(v);
    // `print(obj)` uses __str__, falling back to __repr__ (Python).
    if (comptime (@typeInfo(T) == .@"struct" or @typeInfo(T) == .@"union" or @typeInfo(T) == .@"enum") and @hasDecl(T, "__zy_str_m")) {
        w.print("{s}", .{v.__zy_str_m()});
        return;
    }
    if (comptime (@typeInfo(T) == .@"struct" or @typeInfo(T) == .@"union" or @typeInfo(T) == .@"enum") and @hasDecl(T, "__zy_repr_m")) {
        w.print("{s}", .{v.__zy_repr_m()});
        return;
    }
    if (comptime @typeInfo(T) == .optional) {
        if (v) |__zy_inner| { __zy_print_one(w, __zy_inner); } else { w.print("None", .{}); }
        return;
    }
    if (T == ZyAny) {
        v.print(w);
    } else if (T == ZyInt) {
        v.format(w);
    } else if (T == __ZyEllipsis) {
        w.writeAll("Ellipsis");
    } else if (T == __ZyNotImplemented) {
        w.writeAll("NotImplemented");
    } else if (T == ZyBytes) {
        __zy_print_bytes(w, v.data);
    } else if (T == ZyBytearray) {
        w.writeAll("bytearray(");
        __zy_print_bytes(w, v.items.items);
        w.writeAll(")");
    } else if (T == ZyRange) {
        if (v.step == 1) {
            w.print("range({d}, {d})", .{ v.start, v.stop });
        } else {
            w.print("range({d}, {d}, {d})", .{ v.start, v.stop, v.step });
        }
    } else if (T == ZySlice) {
        w.writeAll("slice(");
        __zy_print_opt_i64(w, v.start);
        w.writeAll(", ");
        __zy_print_opt_i64(w, v.stop);
        w.writeAll(", ");
        __zy_print_opt_i64(w, v.step);
        w.writeAll(")");
    } else if (comptime isStringType(T)) {
        w.print("{s}", .{v});
    } else if (comptime @typeInfo(T) == .@"struct" and __zy_isDict(T)) {
        __zy_print_dict(w, v);
    } else if (comptime @typeInfo(T) == .@"struct" and __zy_isSet(T)) {
        __zy_print_set(w, v);
    } else if (comptime @typeInfo(T) == .@"struct" and __zy_isList(T)) {
        __zy_print_list(w, v);
    } else if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .slice) {
        w.writeAll("[");
        for (v, 0..) |e, i| {
            if (i > 0) w.writeAll(", ");
            __zy_print_repr(w, e);
        }
        w.writeAll("]");
    } else if (comptime __zy_isTupleStruct(T)) {
        // Anonymous tuple struct (e.g. divmod's {q, r}): print Python-style
        // as (a, b, ...).
        w.writeAll("(");
        const fields = @typeInfo(T).@"struct".fields;
        inline for (fields, 0..) |f, i| {
            if (i > 0) w.writeAll(", ");
            __zy_print_repr(w, @field(v, f.name));
        }
        if (fields.len == 1) w.writeAll(",");
        w.writeAll(")");
    } else switch (@typeInfo(T)) {
        .bool => w.print("{s}", .{if (v) "True" else "False"}),
        .float, .comptime_float => __zy_print_float(w, v),
        .void => w.print("None", .{}),
        else => w.print("{any}", .{v}),
    }
}

// True for an anonymous tuple struct (the kind produced by divmod / popitem),
// but not for our named collection structs (which carry an `items` field).
fn __zy_isTupleStruct(comptime __ZT: type) bool {
    const info = @typeInfo(__ZT);
    if (info != .@"struct") return false;
    // `()`: the generated `struct {}` (no fields, no declarations).
    if (info.@"struct".fields.len == 0 and info.@"struct".decls.len == 0) return true;
    return info.@"struct".is_tuple;
}

// Format a float the way Python's repr/str does: the shortest decimal that
// round-trips, but always carrying a fractional part (`3` -> `3.0`) and using
// `inf`/`-inf`/`nan` for the non-finite cases.
/// Un float como lo escribe Python: la representación más corta que vuelve
/// al mismo valor (la de float32 para un f32).
fn __zy_print_float(w: *__ZyBuf, v_in: anytype) void {
    const v = if (@TypeOf(v_in) == f32) v_in else @as(f64, v_in);
    if (std.math.isNan(v)) { w.writeAll("nan"); return; }
    if (std.math.isInf(v)) { w.writeAll(if (v < 0) "-inf" else "inf"); return; }
    // Python decide la notación por el exponente decimal: con la coma por
    // delante de la primera cifra en `decpt`, escribe en forma exponencial
    // si `decpt > 16` o `decpt <= -4`, y en forma corriente si no. Sin esto
    // `1e-09` salía como `0.000000001`, que es el mismo número pero no es
    // lo que imprime Python.
    var etmp: [64]u8 = undefined;
    const es = std.fmt.bufPrint(&etmp, "{e}", .{v}) catch { w.print("{d}", .{v}); return; };
    const at = std.mem.indexOfScalar(u8, es, 'e') orelse { w.writeAll(es); return; };
    const mant = es[0..at];
    const exp = std.fmt.parseInt(i32, es[at + 1 ..], 10) catch 0;
    const decpt = exp + 1;
    if (decpt > 16 or decpt <= -4) {
        w.writeAll(mant);
        w.writeAll("e");
        w.writeAll(if (exp < 0) "-" else "+");
        const mag: u32 = @intCast(if (exp < 0) -exp else exp);
        if (mag < 10) w.writeAll("0");
        w.print("{d}", .{mag});
        return;
    }
    var tmp: [512]u8 = undefined;
    const s = std.fmt.bufPrint(&tmp, "{d}", .{v}) catch { w.print("{d}", .{v}); return; };
    w.writeAll(s);
    // Un `.0` al final cuando lo escrito no lleva coma, para que un float
    // de valor entero se distinga de un entero (semántica de Python).
    var has_dot = false;
    for (s) |c| {
        if (c == '.' or c == 'e' or c == 'E') { has_dot = true; break; }
    }
    if (!has_dot) w.writeAll(".0");
}

/// Escribe un string entre comillas como hace `repr` de Python, escapando
/// la barra, el salto de línea, el retorno, el tabulador y la comilla.
/// El `repr` de un texto, como CPython: comillas simples salvo que el
/// texto tenga una simple y ninguna doble; los caracteres no imprimibles,
/// escapados (\xhh, \uhhhh, \Uhhhhhhhh).
fn __zy_write_str_repr(w: *__ZyBuf, v: []const u8) void {
    const q: u8 = if (std.mem.indexOfScalar(u8, v, '\'') != null and std.mem.indexOfScalar(u8, v, '"') == null) '"' else '\'';
    w.writeAll(&[_]u8{q});
    var i: usize = 0;
    while (i < v.len) {
        const c = v[i];
        if (c < 0x80) {
            switch (c) {
                '\\' => w.writeAll("\\\\"),
                '\n' => w.writeAll("\\n"),
                '\r' => w.writeAll("\\r"),
                '\t' => w.writeAll("\\t"),
                else => {
                    if (c == q) {
                        w.writeAll(&[_]u8{ '\\', c });
                    } else if (c < 0x20 or c == 0x7f) {
                        w.print("\\x{x:0>2}", .{c});
                    } else w.writeAll(&[_]u8{c});
                },
            }
            i += 1;
            continue;
        }
        // (WTF-8: a lone surrogate, as `surrogateescape` leaves it, is one
        // character too.)
        const w8 = __zy_wtf8_cp(v, i);
        const d = .{ .cp = w8.cp, .size = w8.n };
        const cp = d.cp;
        // (What `str.isprintable` says, from the Unicode database: an
        // unassigned, private, format or separator character is escaped.)
        const printable = !(cp >= 0xD800 and cp <= 0xDFFF) and __zy_cp_has(cp, __zy_ucd.PRINTABLE);
        if (printable and d.size > 1) {
            w.writeAll(v[i .. i + d.size]);
        } else if (cp < 0x100) {
            w.print("\\x{x:0>2}", .{cp});
        } else if (cp < 0x10000) {
            w.print("\\u{x:0>4}", .{cp});
        } else w.print("\\U{x:0>8}", .{cp});
        i += d.size;
    }
    w.writeAll(&[_]u8{q});
}

// Print a byte string in Python's b'...' repr form, escaping non-printable
// bytes as \xNN and the usual C escapes.
fn __zy_print_bytes(w: *__ZyBuf, data: []const u8) void {
    const q: u8 = if (std.mem.indexOfScalar(u8, data, '\'') != null and std.mem.indexOfScalar(u8, data, '"') == null) '"' else '\'';
    w.writeAll(&[_]u8{ 'b', q });
    for (data) |c| {
        switch (c) {
            '\\' => w.writeAll("\\\\"),
            '\n' => w.writeAll("\\n"),
            '\r' => w.writeAll("\\r"),
            '\t' => w.writeAll("\\t"),
            else => {
                if (c == q) {
                    w.writeAll(&[_]u8{ '\\', c });
                } else if (c >= 0x20 and c < 0x7f) {
                    w.writeAll(&[_]u8{c});
                } else {
                    w.print("\\x{x:0>2}", .{c});
                }
            },
        }
    }
    w.writeAll(&[_]u8{q});
}
fn __zy_print_opt_i64(w: *__ZyBuf, v: ?i64) void {
    if (v) |x| w.print("{d}", .{x}) else w.writeAll("None");
}

fn __zy_print_items(items: anytype) void {
    var w = __ZyBuf{};
    const fields = @typeInfo(@TypeOf(items)).@"struct".fields;
    inline for (fields, 0..) |f, i| {
        if (i > 0) w.writeAll(" ");
        __zy_print_one(&w, @field(items, f.name));
    }
    w.writeAll("\n");
    w.flush();
}

// print(*items, sep=..., end=...): like __zy_print_items but with a
// caller-supplied separator and terminator (Python's `sep=`/`end=`).
fn __zy_print_items_se(sep: []const u8, end: []const u8, items: anytype) void {
    var w = __ZyBuf{};
    const fields = @typeInfo(@TypeOf(items)).@"struct".fields;
    inline for (fields, 0..) |f, i| {
        if (i > 0) w.writeAll(sep);
        __zy_print_one(&w, @field(items, f.name));
    }
    w.writeAll(end);
    w.flush();
}

/// `print(..., file=obj)` with an object of the program (a `StringIO`):
/// the line goes to its `write`.
fn __zy_print_items_obj(o: ZyAny, sep: []const u8, end: []const u8, items: anytype) __zy_RErr!void {
    var w = __ZyBuf{};
    const fields = @typeInfo(@TypeOf(items)).@"struct".fields;
    inline for (fields, 0..) |f, i| {
        if (i > 0) w.writeAll(sep);
        __zy_print_one(&w, @field(items, f.name));
    }
    w.writeAll(end);
    _ = try __zy_dyn_callmethod_try(o, "write", .{__zy_str_dupe(w.bytes())}, ZyAny.fromNone());
}
/// `print(a, *rest, sep=..., end=...)`.
fn __zy_print_star(sep: []const u8, end: []const u8, items: anytype, rest: anytype) void {
    var w = __ZyBuf{};
    var first = true;
    inline for (@typeInfo(@TypeOf(items)).@"struct".fields) |f| {
        if (!first) w.writeAll(sep);
        first = false;
        __zy_print_one(&w, @field(items, f.name));
    }
    const R = @TypeOf(rest);
    if (comptime @typeInfo(R) == .@"struct" and @typeInfo(R).@"struct".is_tuple) {
        inline for (@typeInfo(R).@"struct".fields) |f| {
            if (!first) w.writeAll(sep);
            first = false;
            __zy_print_one(&w, @field(rest, f.name));
        }
    } else {
        // (`*"ab"`: a string's characters.)
        // (Any other iterable, a range, a generator, a set: its items.)
        const xs = if (comptime isStringType(R)) __zy_str_chars(rest) else if (comptime R == ZyAny) rest.iterSlice() else if (comptime @typeInfo(R) == .@"struct" and @hasDecl(R, "slice")) @constCast(&rest).slice() else __zy_as_slice(rest);
        for (xs) |x| {
            if (!first) w.writeAll(sep);
            first = false;
            __zy_print_one(&w, x);
        }
    }
    w.writeAll(end);
    w.flush();
}

/// `print(..., **d)`: its keywords known only when it runs, bound by
/// CPython's rule (`__zy_bind_rt`) to `print(*args, sep, end, file, flush)`.
/// `items` are the positional arguments, `rest` the `*xs` (or null), `kw`
/// the explicit keywords and `dstar` the `**d`.
const __zy_print_sig = __ZyRtSig{ .name = "print", .names = &.{ "args", "sep", "end", "file", "flush" }, .defaults = &.{ false, true, true, true, true }, .npos = 0, .star = 0 };
fn __zy_print_kw_try(items: anytype, rest: anytype, kw: ZyAny, dstar: anytype) __zy_RErr!void {
    var args = ZyList(ZyAny).init();
    inline for (@typeInfo(@TypeOf(items)).@"struct".fields) |f| args.append(ZyAny.from(@field(items, f.name)));
    if (comptime @TypeOf(rest) != @TypeOf(null)) for (__zy_native_star(rest)) |x| args.append(x);
    const dv = ZyAny.from(dstar).builtinValue();
    if (dv != .dict) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "print() argument after ** must be a mapping, not {s}", .{dv.pyType()}) catch "TypeError");
    for (dv.asDict().items.items) |e| if (e.used) {
        if (kw.asDict().contains(e.key)) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "print() got multiple values for keyword argument '{s}'", .{if (e.key == .str) e.key.str else "?"}) catch "TypeError");
        kw.asDict().put(e.key, e.value);
    };
    const slots = switch (__zy_bind_rt(&__zy_print_sig, args.slice(), kw)) {
        .ok => |sl| sl,
        .err => |m| return __zy_raise(__ZY_TYPE_ERROR, m),
    };
    const none = ZyAny.fromNone();
    const sep = try __zy_print_text_try(slots[1] orelse none, "sep", " ");
    const end = try __zy_print_text_try(slots[2] orelse none, "end", "\n");
    var w = __ZyBuf{};
    for (args.slice(), 0..) |x, i| {
        if (i > 0) w.writeAll(sep);
        __zy_print_one(&w, x);
    }
    w.writeAll(end);
    const file = slots[3] orelse none;
    const flush = if (slots[4]) |f| try f.truthyTry() else false;
    if (file == .none) {
        w.flush();
        if (flush) __zy_stdout_flush();
        return;
    }
    _ = try __zy_dyn_callmethod_try(file, "write", .{__zy_str_dupe(w.bytes())}, ZyAny.fromNone());
    if (flush) _ = try __zy_dyn_callmethod_try(file, "flush", .{}, ZyAny.fromNone());
}

fn __zy_println(s: []const u8) void {
    __zy_write_stdout(s);
    __zy_write_stdout("\n");
}

// input(prompt=''): write the prompt (no newline) and read one line from
// stdin (fd 0), returning it without the trailing newline. On EOF returns "".
fn __zy_input(prompt: []const u8) []const u8 {
    return __zy_input_try(prompt) catch __zy_unhandled();
}
/// `input(prompt)`: a line of the standard input; at its end with nothing
/// read, EOFError (CPython's "EOF when reading a line").
fn __zy_input_try(prompt: []const u8) __zy_RErr![]const u8 {
    if (prompt.len > 0) __zy_write_stdout(prompt);
    // (What was printed shows before the program waits, as CPython's.)
    __zy_stdout_flush();
    var buf = std.ArrayList(u8).empty;
    var ch: [1]u8 = undefined;
    while (true) {
        const n: isize = if (comptime @import("builtin").os.tag == .windows) __zy_crt_read(0, &ch, 1) else std.c.read(0, &ch, 1);
        if (n <= 0) {
            if (buf.items.len == 0) return __zy_raise(__ZY_EOF_ERROR, "EOF when reading a line");
            break;
        }
        // `\r\n` de la consola de Windows: el `\r` no es parte de la línea.
        if (comptime @import("builtin").os.tag == .windows) {
            if (ch[0] == '\r') continue;
        }
        if (ch[0] == '\n') break;
        buf.append(__zy_coll_alloc(), ch[0]) catch @panic("MemoryError");
    }
    var line = buf.items;
    if (line.len > 0 and line[line.len - 1] == '\r') line = line[0 .. line.len - 1];
    return line;
}

fn __zy_fmt_f(comptime prec: usize, v: f64) []const u8 {
    if (!std.math.isFinite(v)) {
        var ibuf: [64]u8 = undefined;
        const fmt = std.fmt.comptimePrint("{{d:.{d}}}", .{prec});
        const s = std.fmt.bufPrint(&ibuf, fmt, .{v}) catch return "?";
        return __zy_str_dupe(s);
    }
    // Los mismos dígitos que Python (ver `__zy_fixed`).
    var buf: [1400]u8 = undefined;
    const neg = v < 0 or (v == 0 and std.math.signbit(v));
    buf[0] = '-';
    const body = __zy_fixed(buf[1..], @abs(v), prec);
    return __zy_str_dupe(if (neg) buf[0 .. body.len + 1] else body);
}
fn __zy_bytes_dupe(s: []const u8) []const u8 {
    const out = __zy_coll_alloc().alloc(u8, s.len) catch @panic("MemoryError");
    @memcpy(out, s);
    return out;
}

/// `str(b, encoding, errors)`: bytes (or a dynamic value holding them)
/// decoded.
fn __zy_str_decode(x: anytype, enc: []const u8, errs: []const u8) __zy_RErr![]const u8 {
    const T = @TypeOf(x);
    if (comptime T == ZyBytes) return __zy_b_decode_try(x.data, enc, errs);
    if (comptime T == ZyBytearray) return __zy_b_decode_try(x.items.items, enc, errs);
    if (comptime T == ZyAny) {
        if (x.bytesKind() == 1) return __zy_b_decode_try(@as(*ZyBytes, @ptrCast(@alignCast(x.obj.ptr))).data, enc, errs);
        if (x.bytesKind() == 2) return __zy_b_decode_try(@as(*ZyBytearray, @ptrCast(@alignCast(x.obj.ptr))).items.items, enc, errs);
        if (x == .str) return __zy_raise(__ZY_TYPE_ERROR, "decoding str is not supported");
    }
    if (comptime isStringType(T)) return __zy_raise(__ZY_TYPE_ERROR, "decoding str is not supported");
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "decoding to str: need a bytes-like object, {s} found", .{__zy_pct_tname(x)}) catch "TypeError");
}

/// One code point of a text and its byte length; lone surrogates (kept as
/// WTF-8 by `surrogateescape`) decode too.
fn __zy_wtf8_cp(s: []const u8, i: usize) struct { cp: u21, n: usize } {
    const c = s[i];
    if (c < 0x80) return .{ .cp = c, .n = 1 };
    const n: usize = if (c >= 0xF0) 4 else if (c >= 0xE0) 3 else if (c >= 0xC0) 2 else 1;
    if (n == 1 or i + n > s.len) return .{ .cp = c, .n = 1 };
    var cp: u21 = @as(u21, c) & (if (n == 2) @as(u21, 0x1F) else if (n == 3) @as(u21, 0x0F) else @as(u21, 0x07));
    for (s[i + 1 .. i + n]) |b| cp = (cp << 6) | (b & 0x3F);
    return .{ .cp = cp, .n = n };
}
/// `s.encode(encoding, errors)`, raising a catchable UnicodeEncodeError
/// (`strict`), or with `ignore`, `replace`, `surrogateescape`,
/// `surrogatepass`, `backslashreplace` and `xmlcharrefreplace`.
fn __zy_str_encode_full_try(s: []const u8, enc: []const u8, errors: []const u8) __zy_RErr!ZyBytes {
    // The text codecs (runtime/34_codecs.zig).
    return .{ .data = try __zy_encode_try(s, try __zy_codec_try(enc), errors, true) };
}
fn __zy_str_encode_full(s: []const u8, enc: []const u8, errors: []const u8) ZyBytes {
    return __zy_str_encode_full_try(s, enc, errors) catch __zy_unhandled();
}

/// `r[lo:hi:step]` of a range: another range (Python's `slice.indices`; an
/// absent bound arrives as `maxInt`/`minInt`).
fn __zy_range_slice(r: ZyRange, lo: i64, hi: i64, step: i64) ZyRange {
    if (step == 0) @panic("ValueError: slice step cannot be zero");
    const n = r.len();
    const lower: i64 = if (step > 0) 0 else -1;
    const upper: i64 = if (step > 0) n else n - 1;
    const absent_lo = lo == std.math.maxInt(i64);
    const absent_hi = hi == std.math.minInt(i64) or hi == std.math.maxInt(i64);
    var start: i64 = if (absent_lo) (if (step < 0) upper else lower) else blk: {
        var v = lo;
        if (v < 0) v += n;
        break :blk @max(lower, @min(v, upper));
    };
    var stop: i64 = if (absent_hi) (if (step < 0) lower else upper) else blk: {
        var v = hi;
        if (v < 0) v += n;
        break :blk @max(lower, @min(v, upper));
    };
    _ = &start;
    _ = &stop;
    return .{ .start = r.start + start * r.step, .stop = r.start + stop * r.step, .step = r.step * step };
}
