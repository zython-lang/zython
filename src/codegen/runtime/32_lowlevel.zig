// ---- runtime/32_lowlevel.zig ----
// `zython.lowlevel`: typed pointers. `Ptr[T](n)` reserves `n` zeroed
// elements outside the collector (the program frees them with `p.free()`),
// `Ptr[T](q)` reinterprets another pointer, `Ptr[T]()` is the null pointer.
// Indexing reads and writes memory directly; `p + k` / `p - k` move by
// elements and `p - q` is the distance in elements, as in C. Nothing is
// checked: this is the unsafe layer that `bare` and drivers build on.

/// Python's `int` here: the arbitrary-precision integer, or in Zython Core a
/// machine word.
const __zy_py_int = ZyInt;
inline fn __zy_py_int_of(x: anytype) __zy_py_int {
    const X = @TypeOf(x);
    if (comptime @typeInfo(X) == .int) return ZyInt.fromInt(x);
    return ZyInt.fromI64(@intCast(x));
}

fn ZyPtr(comptime T: type) type {
    return struct {
        p: ?[*]T = null,
        const Self = @This();
        pub const __zy_pyname = "Ptr";
        pub const __zy_is_ptr = true;
        pub const Elem = T;
        /// `p[i]` and `p[i] = v` on a pointer held as a dynamic value (a
        /// module variable bound to a number first, then to a pointer).
        pub fn __zy_getitem_p(s: *Self, k: ZyAny) __zy_RErr!ZyAny {
            return ZyAny.from(__zy_ll_py(s.get(k.asI64())));
        }
        pub fn __zy_setitem_p(s: *Self, k: ZyAny, v: ZyAny) __zy_RErr!void {
            s.set(k.asI64(), __zy_conv_as(T, v));
        }

        fn new(args: anytype) Self {
            const fs = @typeInfo(@TypeOf(args)).@"struct".fields;
            if (fs.len == 0) return .{};
            const arg = args[0];
            const A = @TypeOf(arg);
            // Another pointer: the same address, seen as `T`.
            if (comptime @typeInfo(A) == .@"struct" and @hasDecl(A, "__zy_is_ptr")) {
                return .{ .p = if (arg.p) |q| @ptrCast(@alignCast(q)) else null };
            }
            // A `math` array (`Ptr[f32](a)`): its data, in place (C order;
            // an array laid out otherwise is no run of elements to point to).
            if (comptime @typeInfo(A) == .@"struct" and @hasField(A, "data") and @hasField(A, "strides") and @hasDecl(A, "contig")) {
                if (!arg.contig()) @panic("ValueError: Ptr of an array that is not contiguous (math.ascontiguousarray gives one that is)");
                return .{ .p = @ptrCast(@alignCast(arg.data)) };
            }
            // The bytes of a string (`Ptr[u8](s)`): its first one.
            if (comptime @typeInfo(A) == .pointer and @typeInfo(A).pointer.size == .slice) {
                return .{ .p = @ptrCast(@constCast(arg.ptr)) };
            }
            if (comptime __zy_core_mode) @compileError("Ptr[T](n) reserves memory, and Zython Core has no heap: use Ptr[T].static(N), Ptr[T].stack(N) or an allocator of bare.alloc");
            const n = __zy_i64(arg);
            if (n <= 0) return .{};
            const raw = std.c.calloc(@intCast(n), @sizeOf(T)) orelse @panic("MemoryError");
            return .{ .p = @ptrCast(@alignCast(raw)) };
        }
        /// The memory at an address given as a number (`Ptr[u8].at(0xb8000)`).
        fn at(addr: anytype) Self {
            const a: usize = @bitCast(__zy_i64(addr));
            return .{ .p = if (a == 0) null else @ptrFromInt(a) };
        }
        inline fn offset(s: Self, k: i64) [*]T {
            // A NULL pointer is the ValueError in a safe (Debug) build. Built
            // for speed, `p[i]` is the machine's own access, as in C: one
            // address computation (a negative index in two's complement), no
            // test in a loop that would keep it from vectorizing.
            if (comptime std.debug.runtime_safety) {
                const base = s.p orelse @panic("ValueError: NULL pointer access");
                return if (k >= 0) base + @as(usize, @intCast(k)) else base - @as(usize, @intCast(-k));
            }
            return s.p.? + @as(usize, @bitCast(k));
        }
        /// `p[i].field = v`: the element itself.
        fn ref(s: Self, i: anytype) *T {
            return &s.offset(__zy_i64(i))[0];
        }
        fn get(s: Self, i: anytype) T {
            return s.offset(__zy_i64(i))[0];
        }
        fn set(s: Self, i: anytype, v: anytype) void {
            s.offset(__zy_i64(i))[0] = __zy_ll_to(T, v);
        }
        fn add(s: Self, k: anytype) Self {
            if (s.p == null) return s;
            return .{ .p = s.offset(__zy_i64(k)) };
        }
        fn sub(s: Self, k: anytype) Self {
            if (s.p == null) return s;
            return .{ .p = s.offset(-__zy_i64(k)) };
        }
        /// `p - q`: how many elements apart.
        fn diff(s: Self, q: Self) i64 {
            const a: u64 = @intFromPtr(s.p);
            const b: u64 = @intFromPtr(q.p);
            return @divTrunc(@as(i64, @bitCast(a -% b)), @as(i64, @sizeOf(T)));
        }
        fn eq(s: Self, q: anytype) bool {
            return @intFromPtr(s.p) == @intFromPtr(q.p);
        }
        fn address(s: Self) i64 {
            return @bitCast(@as(u64, @intFromPtr(s.p)));
        }
        fn free(s: Self) void {
            if (s.p) |q| std.c.free(@ptrCast(q));
        }
        fn truthy(s: Self) bool {
            return s.p != null;
        }
        fn __zy_str_m(s: Self) []const u8 {
            return std.fmt.allocPrint(__zy_str_alloc(), "<Ptr 0x{x}>", .{@intFromPtr(s.p)}) catch "<Ptr>";
        }
        fn __zy_repr_m(s: Self) []const u8 {
            return s.__zy_str_m();
        }
    };
}

/// `prefetch(p)`: a hint that `p[0]` will be read soon.
fn __zy_zython_lowlevel_prefetch(p: anytype) void {
    if (p.p) |q| @prefetch(q, .{});
}
/// `free(p)` as a function.
fn __zy_zython_lowlevel_free(p: anytype) void {
    p.free();
}
fn __zy_ptr_free(p: anytype) void {
    p.free();
}
fn __zy_ptr_address(p: anytype) __zy_py_int {
    return __zy_py_int_of(p.address());
}
/// A Python value stored as `T`: integers keep their low bits, as in C.
/// The low 128 bits of an integer of any kind and size, in two's
/// complement (what `wrap` keeps of it).
fn __zy_low_bits(v: anytype) u128 {
    const V = @TypeOf(v);
    if (comptime V == ZyInt) {
        if (comptime __zy_core_mode) return @bitCast(@as(i128, v.r));
        if (!v.isBig()) return @bitCast(@as(i128, v.small()));
        const c = v.bigPtr().toConst();
        var m: u128 = 0;
        const per = @bitSizeOf(std.math.big.Limb);
        for (c.limbs[0..@min(c.limbs.len, 128 / per)], 0..) |l, i| m |= @as(u128, l) << @intCast(i * per);
        return if (c.positive) m else 0 -% m;
    }
    if (comptime V == comptime_int) return @intCast(@mod(v, 1 << 128));
    if (comptime V == bool) return @intFromBool(v);
    if (comptime V == ZyAny) return __zy_low_bits(__zy_conv_as(ZyInt, v));
    if (comptime @typeInfo(V) == .int) {
        if (comptime @typeInfo(V).int.signedness == .signed) return @bitCast(@as(i128, v));
        return @as(u128, v);
    }
    return __zy_low_bits(__zy_conv_as(ZyInt, v));
}
/// `x << s` in the machine type T, modulo 2**bits (a count past its width
/// gives 0, as the exact shift then `wrap` does).
inline fn __zy_shl_wrap(comptime T: type, x: T, s: anytype) T {
    const n: i128 = __zy_wide_int(s);
    if (n < 0) @panic("ValueError: negative shift count");
    if (n >= @bitSizeOf(T)) return 0;
    const U = std.meta.Int(.unsigned, @bitSizeOf(T));
    return @bitCast(@as(U, @bitCast(x)) << @intCast(n));
}
fn __zy_ll_to(comptime T: type, v: anytype) T {
    const V = @TypeOf(v);
    if (comptime V == T) return v;
    switch (comptime @typeInfo(T)) {
        .int => |ti| {
            if (comptime @typeInfo(V) == .float) return @intFromFloat(v);
            // The low bits of the integer, of any size (C's conversion).
            const U = std.meta.Int(.unsigned, ti.bits);
            return @bitCast(@as(U, @truncate(__zy_low_bits(v))));
        },
        .float => {
            if (comptime @typeInfo(V) == .float) return @floatCast(v);
            if (comptime V == ZyInt) return @floatCast(v.toF64());
            // A value of any type: its number (a float stays a float).
            if (comptime V == ZyAny) return @floatCast(v.asF64());
            if (comptime @typeInfo(V) == .optional) return __zy_ll_to(T, v orelse @panic("TypeError: must be real number, not NoneType"));
            return @floatFromInt(__zy_i64(v));
        },
        .bool => return __zy_truthy(v),
        else => return __zy_conv_as(T, v),
    }
}
/// What `p[i]` gives Python: machine integers are `int`, floats `float`.
inline fn __zy_ll_py(x: anytype) if (@typeInfo(@TypeOf(x)) == .int) __zy_py_int else if (@typeInfo(@TypeOf(x)) == .float) f64 else @TypeOf(x) {
    const X = @TypeOf(x);
    if (comptime @typeInfo(X) == .int) {
        // Up to 62 bits a value is always a small `int` (no check).
        if (comptime !__zy_core_mode and @typeInfo(X).int.bits <= 62 and __zy_py_int == ZyInt) return .{ .r = @as(i64, x) << 1 };
        return ZyInt.fromInt(x);
    }
    if (comptime @typeInfo(X) == .float) return @floatCast(x);
    return x;
}
/// An `asm` input as a machine value: Python ints are words, pointers
/// their address, bools 0/1.
inline fn __zy_ll_asm_in(v: anytype) if (@TypeOf(v) == ZyInt or (!__zy_core_mode and @TypeOf(v) == ZyAny)) i64 else if (@TypeOf(v) == bool) u8 else if (@typeInfo(@TypeOf(v)) == .@"struct" and @hasDecl(@TypeOf(v), "__zy_is_ptr")) usize else @TypeOf(v) {
    const V = @TypeOf(v);
    if (comptime V == ZyInt or (!__zy_core_mode and V == ZyAny)) return __zy_i64(v);
    if (comptime V == bool) return @intFromBool(v);
    if (comptime @typeInfo(V) == .@"struct" and @hasDecl(V, "__zy_is_ptr")) return @intFromPtr(v.p);
    return v;
}

// ---- SIMD vectors: `Vec[T, N]` is `@Vector(N, T)` ----

/// `Vec[T, N](x)`: every lane `x`; from a list, its first N items; from
/// `bytes`/`bytearray`/`str`, N*sizeof(T) raw bytes; from another vector,
/// converted lane by lane.
fn __zy_vec_new(comptime V: type, x: anytype) V {
    const T = @typeInfo(V).vector.child;
    const n = @typeInfo(V).vector.len;
    const X = @TypeOf(x);
    if (comptime @typeInfo(X) == .vector) {
        var out: V = undefined;
        inline for (0..n) |i| out[i] = __zy_ll_to(T, x[i]);
        return out;
    }
    if (comptime !__zy_core_mode) {
        if (comptime X == ZyBytes or X == ZyBytearray or (X == []const u8)) {
            return __zy_vec_load_bytes(V, __zy_vec_bytes_slice(x), 0);
        }
    } else if (comptime X == []const u8) {
        return __zy_vec_load_bytes(V, x, 0);
    }
    if (comptime @typeInfo(X) == .@"struct" and @hasDecl(X, "__zy_list_elem")) {
        var out: V = @splat(__zy_ll_to(T, 0));
        const xs = @constCast(&x).slice();
        inline for (0..n) |i| {
            if (i < xs.len) out[i] = __zy_ll_to(T, xs[i]);
        }
        return out;
    }
    return @splat(__zy_ll_to(T, x));
}
fn __zy_vec_bytes_slice(x: anytype) []const u8 {
    const X = @TypeOf(x);
    if (comptime !__zy_core_mode) {
        if (comptime X == ZyBytes) return x.data;
        if (comptime X == ZyBytearray) return x.items.items;
        if (comptime @typeInfo(X) == .pointer and @typeInfo(X).pointer.child == ZyBytearray) return x.items.items;
    }
    return x;
}
fn __zy_vec_load_bytes(comptime V: type, data: []const u8, off_i: i64) V {
    const T = @typeInfo(V).vector.child;
    const n = @typeInfo(V).vector.len;
    const byte_len = n * @sizeOf(T);
    if (off_i < 0) @panic("ValueError: negative byte offset for Vec.load");
    const off: usize = @intCast(off_i);
    if (off + byte_len > data.len) @panic("ValueError: buffer too small for Vec.load");
    var arr: [n]T = undefined;
    @memcpy(std.mem.sliceAsBytes(arr[0..]), data[off .. off + byte_len]);
    return arr;
}
/// `Vec[T, N].load(p[, offset])`: N elements from a pointer, or N*sizeof(T)
/// bytes from `bytes`/`bytearray` (starting at byte `offset`).
fn __zy_vec_load(comptime V: type, p: anytype) V {
    return __zy_vec_load_at(V, p, 0);
}
fn __zy_vec_load_at(comptime V: type, p: anytype, offset: anytype) V {
    const X = @TypeOf(p);
    const off = __zy_i64(offset);
    if (comptime !__zy_core_mode) {
        if (comptime X == ZyBytes or X == ZyBytearray or X == []const u8 or (@typeInfo(X) == .pointer and @typeInfo(X).pointer.child == ZyBytearray)) {
            return __zy_vec_load_bytes(V, __zy_vec_bytes_slice(p), off);
        }
    } else if (comptime X == []const u8) {
        return __zy_vec_load_bytes(V, p, off);
    }
    const T = @typeInfo(V).vector.child;
    const n = @typeInfo(V).vector.len;
    const base = p.offset(off);
    var out: V = undefined;
    inline for (0..n) |i| out[i] = __zy_ll_to(T, base[i]);
    return out;
}
/// `v.store(p[, offset])`: its lanes into N elements of a pointer, or
/// N*sizeof(T) bytes of a `bytearray` (starting at byte `offset`).
fn __zy_vec_store(v: anytype, p: anytype) void {
    __zy_vec_store_at(v, p, 0);
}
fn __zy_vec_store_at(v: anytype, p: anytype, offset: anytype) void {
    const P = @TypeOf(p);
    const off = __zy_i64(offset);
    if (comptime !__zy_core_mode) {
        if (comptime P == ZyBytearray or (@typeInfo(P) == .pointer and @typeInfo(P).pointer.child == ZyBytearray)) {
            const V = @TypeOf(v);
            const T = @typeInfo(V).vector.child;
            const n = @typeInfo(V).vector.len;
            const byte_len = n * @sizeOf(T);
            const dst = p.items.items;
            if (off < 0) @panic("ValueError: negative byte offset for Vec.store");
            const uoff: usize = @intCast(off);
            if (uoff + byte_len > dst.len) @panic("ValueError: buffer too small for Vec.store");
            const arr: [n]T = v;
            @memcpy(dst[uoff .. uoff + byte_len], std.mem.sliceAsBytes(arr[0..]));
            return;
        }
    }
    const n = @typeInfo(@TypeOf(v)).vector.len;
    const E = P.Elem;
    const base = p.offset(off);
    inline for (0..n) |i| base[i] = __zy_ll_to(E, v[i]);
}
fn __zy_vec_get(v: anytype, i: anytype) @typeInfo(@TypeOf(v)).vector.child {
    const n = @typeInfo(@TypeOf(v)).vector.len;
    var k = __zy_i64(i);
    if (k < 0) k += n;
    if (k < 0 or k >= n) @panic("IndexError: vector index out of range");
    const arr: [n]@typeInfo(@TypeOf(v)).vector.child = v;
    return arr[@intCast(k)];
}
/// A scalar where a vector of type V goes: every lane.
inline fn __zy_vec_splat(comptime V: type, x: anytype) V {
    if (comptime @TypeOf(x) == V) return x;
    if (comptime @typeInfo(@TypeOf(x)) == .vector) return __zy_vec_new(V, x);
    return @splat(__zy_ll_to(@typeInfo(V).vector.child, x));
}
fn __zy_vec_tolist(v: anytype) ZyList(@TypeOf(__zy_ll_py(v[0]))) {
    const n = @typeInfo(@TypeOf(v)).vector.len;
    var out = ZyList(@TypeOf(__zy_ll_py(v[0]))).init();
    inline for (0..n) |i| out.append(__zy_ll_py(v[i]));
    return out;
}
/// `select(mask, a, b)`: `a` where the mask is true, `b` elsewhere.
fn __zy_vec_select(m: anytype, a: anytype, b: anytype) @TypeOf(a) {
    const V = @TypeOf(a);
    return @select(@typeInfo(V).vector.child, m, a, __zy_vec_splat(V, b));
}
/// `a // b`, `a % b` and `a / b` lane by lane (Python's floor rules for ints).
fn __zy_vec_floordiv(a: anytype, b: anytype) @TypeOf(a) {
    const V = @TypeOf(a);
    const bb = __zy_vec_splat(V, b);
    if (comptime @typeInfo(@typeInfo(V).vector.child) == .float) return @floor(a / bb);
    return @divFloor(a, bb);
}
fn __zy_vec_mod(a: anytype, b: anytype) @TypeOf(a) {
    const V = @TypeOf(a);
    return @mod(a, __zy_vec_splat(V, b));
}
fn __zy_vec_div(a: anytype, b: anytype) @TypeOf(a) {
    const V = @TypeOf(a);
    if (comptime @typeInfo(@typeInfo(V).vector.child) == .float) return a / __zy_vec_splat(V, b);
    return @divTrunc(a, __zy_vec_splat(V, b));
}
/// `p[i].f = v` of a structure seen through a pointer: the value as the
/// field's type.
fn __zy_ll_field_set(field: anytype, v: anytype) void {
    field.* = __zy_ll_to(@TypeOf(field.*), v);
}

/// `a op b` in the machine integer type T, wrapping around on overflow (the
/// arithmetic of C and Codon for `u8`, `i32`, `Int[N]`).
inline fn __zy_wrap(comptime T: type, comptime op: u8, a: anytype, b: anytype) T {
    const x: i128 = __zy_wide_int(a);
    const y: i128 = __zy_wide_int(b);
    const r: i128 = switch (op) {
        '+' => x +% y,
        '-' => x -% y,
        else => x *% y,
    };
    const U = std.meta.Int(.unsigned, @typeInfo(T).int.bits);
    return @bitCast(@as(U, @truncate(@as(u128, @bitCast(r)))));
}
/// An integer of any kind (a machine one, a bool, a Python `int`) as a
/// Python `int`, exactly.
inline fn __zy_zyint_of(v: anytype) ZyInt {
    const V = @TypeOf(v);
    if (comptime V == ZyInt) return v;
    if (comptime V == bool) return ZyInt.fromI64(@intFromBool(v));
    if (comptime V == comptime_int) return ZyInt.fromI128(v);
    if (comptime @typeInfo(V).int.bits <= 127 or @typeInfo(V).int.signedness == .signed) return ZyInt.fromI128(@intCast(v));
    return __zy_conv_as(ZyInt, v);
}
inline fn __zy_wide_int(v: anytype) i128 {
    const V = @TypeOf(v);
    if (comptime V == ZyInt) return v.toFixed(i128);
    if (comptime V == comptime_int) return v;
    if (comptime @typeInfo(V) == .int and @typeInfo(V).int.bits == 128 and @typeInfo(V).int.signedness == .unsigned) return @bitCast(v);
    if (comptime V == bool) return @intFromBool(v);
    return @intCast(v);
}
