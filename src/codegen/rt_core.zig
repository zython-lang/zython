// ---- rt_core.zig: the runtime of Zython Core ----
//
// `zy build --target <arch>-freestanding`: no operating system, no libc, no
// collector. Python's `int` is a machine word (`i64`), nothing reserves memory
// behind the program's back, and an error that would be an exception stops the
// machine (`__zy_core_panic`). The program starts at `_start`: the stack is
// the one the loader (or the boot code in `bare.boot`) set up.

const __zy_core_mode = true;
const __zy_RErr = error{ZyRaise};
const __zy_is_windows = false;
const __zy_is_wasm = false;

/// Zython Core integer: an untagged 64-bit machine word (`i64`).
/// Unlike full Zython's 63-bit tagged + heap big-int `ZyInt`, Core mode holds
/// all 64 bits directly without tagging, so physical/virtual higher-half
/// addresses, page-table entries (NX bit `1 << 63`), MSRs, and MMIO words are
/// lossless and never allocate.
const ZyInt = packed struct(i64) {
    r: i64 = 0,

    const __ZSelf = @This();

    inline fn isBig(_: __ZSelf) bool {
        return false;
    }
    inline fn isImmortal(_: __ZSelf) bool {
        return false;
    }
    inline fn small(self: __ZSelf) i64 {
        return self.r;
    }
    inline fn own(self: __ZSelf) __ZSelf {
        return self;
    }
    inline fn deinit(_: *__ZSelf) void {}

    inline fn fromI64(v: i64) __ZSelf {
        return .{ .r = v };
    }
    inline fn fromWord(v: u64) __ZSelf {
        return .{ .r = @bitCast(v) };
    }
    inline fn fromWide(v: u128) __ZSelf {
        return .{ .r = @bitCast(@as(u64, @truncate(v))) };
    }
    inline fn fromIndex(i: usize) __ZSelf {
        return .{ .r = @bitCast(@as(u64, i)) };
    }
    inline fn fromI128(v: i128) __ZSelf {
        return .{ .r = @bitCast(@as(u64, @truncate(@as(u128, @bitCast(v))))) };
    }
    inline fn fromInt(v: anytype) __ZSelf {
        const I = @typeInfo(@TypeOf(v)).int;
        if (comptime I.signedness == .unsigned and I.bits == 64) return .{ .r = @bitCast(v) };
        if (comptime (I.signedness == .signed and I.bits <= 64) or (I.signedness == .unsigned and I.bits < 64)) return .{ .r = @intCast(v) };
        const w: u128 = if (comptime I.signedness == .signed) @bitCast(@as(i128, @intCast(v))) else @intCast(v);
        return .{ .r = @bitCast(@as(u64, @truncate(w))) };
    }
    fn fromDecimal(comptime s: []const u8) __ZSelf {
        const v: i64 = comptime blk: {
            var buf: [s.len]u8 = undefined;
            var n: usize = 0;
            for (s) |ch| {
                if (ch != '_') {
                    buf[n] = ch;
                    n += 1;
                }
            }
            const clean = buf[0..n];
            if (std.fmt.parseInt(i64, clean, 0)) |sv| break :blk sv else |_| {}
            if (std.fmt.parseInt(u64, clean, 0)) |uv| break :blk @bitCast(uv) else |_| {}
            @compileError("OverflowError: integer literal too large for 64-bit Zython Core: " ++ s);
        };
        return .{ .r = v };
    }

    inline fn word(self: __ZSelf) ?u64 {
        return @bitCast(self.r);
    }
    inline fn low64(self: __ZSelf) u64 {
        return @bitCast(self.r);
    }
    inline fn toI64(self: __ZSelf) i64 {
        return self.r;
    }
    inline fn toFixed(self: __ZSelf, comptime T: type) T {
        if (comptime T == i64) return self.r;
        if (comptime T == u64) return @bitCast(self.r);
        if (comptime T == i128) return @as(i128, self.r);
        if (comptime T == u128) return @as(u128, @as(u64, @bitCast(self.r)));
        return std.math.cast(T, self.r) orelse __zy_core_panic("OverflowError: int too large to convert", null);
    }
    inline fn toF64(self: __ZSelf) f64 {
        return @floatFromInt(self.r);
    }
    inline fn fitsBits(self: __ZSelf, comptime bits: u6) bool {
        return self.r > -(@as(i64, 1) << bits) and self.r < (@as(i64, 1) << bits);
    }
    inline fn fitsBitsWide(_: __ZSelf, comptime _: u8) bool {
        return true;
    }

    inline fn add(a: __ZSelf, b: __ZSelf) __ZSelf {
        return .{ .r = a.r +% b.r };
    }
    inline fn sub(a: __ZSelf, b: __ZSelf) __ZSelf {
        return .{ .r = a.r -% b.r };
    }
    inline fn mul(a: __ZSelf, b: __ZSelf) __ZSelf {
        return .{ .r = a.r *% b.r };
    }
    inline fn iadd(self: *__ZSelf, b: __ZSelf) void {
        self.r +%= b.r;
    }
    inline fn isub(self: *__ZSelf, b: __ZSelf) void {
        self.r -%= b.r;
    }
    inline fn neg(a: __ZSelf) __ZSelf {
        return .{ .r = 0 -% a.r };
    }
    inline fn floordiv(a: __ZSelf, b: __ZSelf) __ZSelf {
        if (b.r == 0) __zy_core_panic("ZeroDivisionError: division by zero", null);
        return .{ .r = @divFloor(a.r, b.r) };
    }
    inline fn mod(a: __ZSelf, b: __ZSelf) __ZSelf {
        if (b.r == 0) __zy_core_panic("ZeroDivisionError: modulo by zero", null);
        return .{ .r = @mod(a.r, b.r) };
    }
    inline fn truediv(a: __ZSelf, b: __ZSelf) f64 {
        if (b.r == 0) __zy_core_panic("ZeroDivisionError: division by zero", null);
        return @as(f64, @floatFromInt(a.r)) / @as(f64, @floatFromInt(b.r));
    }
    fn powi(base: __ZSelf, exp: __ZSelf) __ZSelf {
        if (exp.r < 0) __zy_core_panic("ValueError: negative exponent in Zython Core", null);
        var e: u64 = @intCast(exp.r);
        var res: i64 = 1;
        var sq: i64 = base.r;
        while (e > 0) {
            if ((e & 1) != 0) res *%= sq;
            e >>= 1;
            if (e > 0) sq *%= sq;
        }
        return .{ .r = res };
    }
    inline fn cmp(a: __ZSelf, b: __ZSelf) std.math.Order {
        return std.math.order(a.r, b.r);
    }
    inline fn eq(a: __ZSelf, b: __ZSelf) bool {
        return a.r == b.r;
    }
    inline fn lt(a: __ZSelf, b: __ZSelf) bool {
        return a.r < b.r;
    }
    inline fn gt(a: __ZSelf, b: __ZSelf) bool {
        return a.r > b.r;
    }
    inline fn bit_and(a: __ZSelf, b: __ZSelf) __ZSelf {
        return .{ .r = a.r & b.r };
    }
    inline fn bit_or(a: __ZSelf, b: __ZSelf) __ZSelf {
        return .{ .r = a.r | b.r };
    }
    inline fn bit_xor(a: __ZSelf, b: __ZSelf) __ZSelf {
        return .{ .r = a.r ^ b.r };
    }
    inline fn bit_not(a: __ZSelf) __ZSelf {
        return .{ .r = ~a.r };
    }
    inline fn bit_lshift(a: __ZSelf, b: __ZSelf) __ZSelf {
        if (b.r < 0) __zy_core_panic("ValueError: negative shift count", null);
        if (b.r >= 64) return .{ .r = 0 };
        return .{ .r = @bitCast(@as(u64, @bitCast(a.r)) << @as(u6, @intCast(b.r))) };
    }
    inline fn bit_rshift(a: __ZSelf, b: __ZSelf) __ZSelf {
        if (b.r < 0) __zy_core_panic("ValueError: negative shift count", null);
        if (b.r >= 64) return .{ .r = if (a.r < 0) -1 else 0 };
        return .{ .r = a.r >> @as(u6, @intCast(b.r)) };
    }
    inline fn bit_lshiftTry(a: __ZSelf, b: __ZSelf) __zy_RErr!__ZSelf {
        return bit_lshift(a, b);
    }
    inline fn bit_rshiftTry(a: __ZSelf, b: __ZSelf) __zy_RErr!__ZSelf {
        return bit_rshift(a, b);
    }
    inline fn into(comptime method: []const u8, a: __ZSelf, b: __ZSelf) __ZSelf {
        return @field(__ZSelf, method)(a, b);
    }
    inline fn intoTry(comptime method: []const u8, a: __ZSelf, b: __ZSelf) __zy_RErr!__ZSelf {
        return @field(__ZSelf, method)(a, b);
    }
    inline fn shlMask64(a: __ZSelf, b: __ZSelf, mask: u64) __ZSelf {
        const av: u64 = @bitCast(a.r);
        const bv: u64 = @bitCast(b.r);
        const r: u64 = if (bv >= 64) 0 else (av << @intCast(bv)) & mask;
        return .{ .r = @bitCast(r) };
    }
    inline fn mulMask64(a: __ZSelf, b: __ZSelf, mask: u64) __ZSelf {
        return .{ .r = @bitCast((@as(u64, @bitCast(a.r)) *% @as(u64, @bitCast(b.r))) & mask) };
    }
    inline fn addMask64(a: __ZSelf, b: __ZSelf, mask: u64) __ZSelf {
        return .{ .r = @bitCast((@as(u64, @bitCast(a.r)) +% @as(u64, @bitCast(b.r))) & mask) };
    }
    inline fn subMask64(a: __ZSelf, b: __ZSelf, mask: u64) __ZSelf {
        return .{ .r = @bitCast((@as(u64, @bitCast(a.r)) -% @as(u64, @bitCast(b.r))) & mask) };
    }
    inline fn negMask64(a: __ZSelf, mask: u64) __ZSelf {
        return .{ .r = @bitCast((0 -% @as(u64, @bitCast(a.r))) & mask) };
    }
    inline fn modU64(av: u64, b: __ZSelf) __ZSelf {
        if (b.r > 0) return .{ .r = @bitCast(av % @as(u64, @intCast(b.r))) };
        return fromWord(av).mod(b);
    }
    inline fn floordivU64(av: u64, b: __ZSelf) __ZSelf {
        if (b.r > 0) return .{ .r = @bitCast(av / @as(u64, @intCast(b.r))) };
        return fromWord(av).floordiv(b);
    }
    fn format(self: __ZSelf, w: anytype) void {
        const v = self.r;
        var tmp: [24]u8 = undefined;
        var i: usize = tmp.len;
        var u: u64 = @abs(v);
        while (true) {
            i -= 1;
            tmp[i] = @intCast('0' + (u % 10));
            u /= 10;
            if (u == 0) break;
        }
        if (v < 0) {
            i -= 1;
            tmp[i] = '-';
        }
        w.writeAll(tmp[i..]);
    }
};
inline fn __zy_u64_shl(a: u64, b: u64) u64 {
    return if (b >= 64) 0 else a << @intCast(b);
}
inline fn __zy_u64_shr(a: u64, b: u64) u64 {
    return if (b >= 64) 0 else a >> @intCast(b);
}

// Names the shared runtime pieces mention but Zython Core has no use for
// (dynamic values, lists, exceptions as objects): declared empty so the
// program compiles; using one is a compile error at that use.
const ZyAny = struct {};
const ZyBytes = struct { data: []const u8 = "" };
const ZyBytearray = struct { items: *std.ArrayList(u8) = undefined };
const __zy_gc_atomic: std.mem.Allocator = .{ .ptr = undefined, .vtable = undefined };
inline fn __zy_free(v: anytype) void {
    _ = v;
}
inline fn __zy_int_drop(a: anytype, r: anytype) void {
    _ = a;
    _ = r;
}
inline fn __zy_int_drop_any(a: anytype, r: anytype) void {
    _ = a;
    _ = r;
}
inline fn __zy_free_value(v: anytype) void {
    _ = v;
}
inline fn __zy_free_str_list(v: anytype) void {
    _ = v;
}
inline fn __zy_free_str_owned(v: anytype) void {
    _ = v;
}
fn ZyList(comptime T: type) type {
    _ = T;
    return struct {};
}
fn ZyDict(comptime K: type, comptime V: type) type {
    _ = K;
    _ = V;
    return struct {};
}
fn ZySet(comptime T: type) type {
    _ = T;
    return struct {};
}
const __ZyExcVal = struct { type_id: u32 = 0, msg: []const u8 = "" };
// The exception being handled (`__zy_exc_any`, `sys.exception()`): none here.
const ZyExc = struct {};
var __zy_exc: ZyExc = .{};
fn __zy_exc_val_of(x: *ZyExc) __ZyExcVal {
    _ = x;
    return .{};
}
/// The value a new object's field holds until something stores it (the full
/// runtime's `__zy_zero_of`): zero, empty, null; never `undefined`.
fn __zy_zero_of(comptime V: type) V {
    if (comptime V == ZyInt) return ZyInt.fromI64(0);
    switch (@typeInfo(V)) {
        .int, .float => return 0,
        .bool => return false,
        .optional => return null,
        .@"struct" => |si| if (si.layout != .@"extern") {
            var s: V = undefined;
            inline for (si.fields) |f| {
                if (!f.is_comptime) @field(s, f.name) = __zy_zero_of(f.type);
            }
            return s;
        },
        .pointer => |pi| if (pi.size == .one or pi.size == .many) @compileError("Zython Core: uninitialized non-optional pointer field (use an explicit value or Optional)"),
        else => {},
    }
    return std.mem.zeroes(V);
}
// A function of a class as a value (`__zy_classattr`): a dynamic value.
fn __zy_method_value(qual: []const u8, kind: anytype, module: []const u8, doc: ?[]const u8) ZyAny {
    _ = qual;
    _ = kind;
    _ = module;
    _ = doc;
    @compileError("a function as a value is a dynamic value, which Zython Core does not have");
}
/// The constants of the system's sockets (`_zysocket`, runtime/23_sockets):
/// named by the constants of the native modules every program has, used only
/// by a program that opens sockets, which Zython Core does not.
fn __zy_sockc(comptime group: []const u8, comptime name: []const u8, comptime linux: i64) ZyInt {
    _ = group;
    _ = name;
    _ = linux;
    @compileError("sockets need an operating system, which Zython Core does not have");
}
fn __zy_method_value_of(okey: []const u8, qual: []const u8, kind: anytype, module: []const u8, doc: ?[]const u8) ZyAny {
    _ = okey;
    return __zy_method_value(qual, kind, module, doc);
}
fn __zy_method_value_named(v: ZyAny, name: []const u8, qual: []const u8) ZyAny {
    _ = v;
    _ = name;
    _ = qual;
    @compileError("a function as a value is a dynamic value, which Zython Core does not have");
}
const __ZY_EXCEPTION: u32 = 1;
fn __zy_exc_val() __ZyExcVal {
    return .{};
}

fn __zy_EuPayload(comptime T: type) type {
    return if (@typeInfo(T) == .error_union) @typeInfo(T).error_union.payload else T;
}
fn __zy_eu(v: anytype) __zy_RErr!__zy_EuPayload(@TypeOf(v)) {
    return v;
}
fn __zy_noerr(v: anytype) __zy_EuPayload(@TypeOf(v)) {
    if (comptime @typeInfo(@TypeOf(v)) == .error_union) return v catch __zy_core_panic("unhandled error", null);
    return v;
}
fn __zy_unhandled() noreturn {
    __zy_core_panic("unhandled exception", null);
}
fn __zy_UnwrapNextT(comptime R: type) type {
    return if (@typeInfo(R) == .optional) @typeInfo(R).optional.child else R;
}
fn __zy_unwrap_next(r: anytype) __zy_UnwrapNextT(@TypeOf(r)) {
    const R = @TypeOf(r);
    if (comptime @typeInfo(R) == .optional) {
        return r orelse __zy_core_panic("StopIteration", null);
    }
    return r;
}

// Frames and lines are no-ops in Zython Core (no global sink, zero SMP false sharing).
inline fn __zy_push(name: []const u8) void {
    _ = name;
}
inline fn __zy_push_f(name: []const u8, file: []const u8) void {
    _ = name;
    _ = file;
}
inline fn __zy_pop() void {}
inline fn __zy_at(line: u32) void {
    _ = line;
}

inline fn __zy_i64_of_i128(v: i128) i64 {
    return @truncate(v);
}
inline fn __zy_ptr_ix(v: i128) i64 {
    return @truncate(v);
}
inline fn __zy_i64(x: anytype) i64 {
    const T = @TypeOf(x);
    if (comptime T == ZyInt) return x.toI64();
    if (comptime T == bool) return @intFromBool(x);
    if (comptime @typeInfo(T) == .float) return @intFromFloat(x);
    if (comptime @typeInfo(T) == .int and @typeInfo(T).int.signedness == .unsigned and @typeInfo(T).int.bits == 64) return @bitCast(x);
    return @intCast(x);
}
/// `x` as a value of type `T`: the one conversion every store goes through
/// (see the full runtime's `__zy_conv_as`, which adds the containers and the
/// dynamic values Zython Core does not have).
fn __zy_conv_as(comptime T: type, x: anytype) T {
    const X = @TypeOf(x);
    if (comptime T == X) return x;
    if (comptime (X == comptime_int or X == comptime_float) and (@typeInfo(T) == .int or @typeInfo(T) == .float)) return x;
    if (comptime T == ZyInt) return ZyInt.fromI64(__zy_i64(x));
    if (comptime X == ZyInt and @typeInfo(T) == .float) return @floatFromInt(x.toI64());
    if (comptime X == ZyInt) return __zy_conv_as(T, x.toI64());
    if (comptime @typeInfo(T) == .optional) {
        if (comptime X == @TypeOf(null)) return null;
        if (comptime @typeInfo(X) == .optional) return if (x) |v| __zy_conv_as(@typeInfo(T).optional.child, v) else null;
        return __zy_conv_as(@typeInfo(T).optional.child, x);
    }
    if (comptime @typeInfo(X) == .optional) return __zy_conv_as(T, x.?);
    switch (comptime @typeInfo(T)) {
        .int => {
            if (comptime @typeInfo(X) == .float) return @intFromFloat(x);
            if (comptime X == bool) return @intFromBool(x);
            if (comptime @typeInfo(X) == .int) return std.math.cast(T, x) orelse __zy_core_panic("OverflowError: int too large to convert", null);
        },
        .float => {
            if (comptime @typeInfo(X) == .int) return @floatFromInt(x);
            if (comptime X == bool) return @floatFromInt(@intFromBool(x));
            if (comptime @typeInfo(X) == .float) return @floatCast(x);
        },
        .bool => return __zy_truthy(x),
        else => {},
    }
    return x;
}
fn __zy_NativeArgT(comptime F: type, comptime i: usize, comptime X: type) type {
    const info = @typeInfo(F);
    if (info != .@"fn" or i >= info.@"fn".params.len) return X;
    return info.@"fn".params[i].type orelse X;
}
/// An argument of a native function: in the type of its parameter.
fn __zy_native_arg(comptime F: type, comptime i: usize, x: anytype) __zy_NativeArgT(F, i, @TypeOf(x)) {
    return __zy_conv_as(__zy_NativeArgT(F, i, @TypeOf(x)), x);
}
fn __zy_truthy(v: anytype) bool {
    const T = @TypeOf(v);
    if (comptime T == bool) return v;
    if (comptime T == ZyInt) return v.toI64() != 0;
    if (comptime @typeInfo(T) == .int or @typeInfo(T) == .comptime_int) return v != 0;
    if (comptime @typeInfo(T) == .float) return v != 0;
    if (comptime @typeInfo(T) == .optional) return v != null;
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "truthy")) return v.truthy();
    return true;
}
/// `len(s)`: its code points.
fn __zy_str_len(s: []const u8) usize {
    var n: usize = 0;
    for (s) |c| {
        if (c & 0xC0 != 0x80) n += 1;
    }
    return n;
}
fn __zy_utf8_size(b: u8) usize {
    if (b < 0x80) return 1;
    if (b >= 0xF0) return 4;
    if (b >= 0xE0) return 3;
    if (b >= 0xC0) return 2;
    return 1;
}
/// `ord(c)`: the code point of a one-character string.
fn __zy_ord(x: []const u8) ZyInt {
    const cp = std.unicode.utf8Decode(x) catch __zy_core_panic("TypeError: ord() expected a character", null);
    return ZyInt.fromI64(cp);
}
// Division by zero stops the machine (there is no exception to raise).
inline fn __zy_is_zero(d: anytype) bool {
    const T = @TypeOf(d);
    if (comptime T == ZyInt) return d.toI64() == 0;
    return d == 0;
}
inline fn __zy_nz_fatal_at(d: anytype, file: []const u8, line: u32) @TypeOf(d) {
    _ = file;
    _ = line;
    if (__zy_is_zero(d)) __zy_core_panic("ZeroDivisionError: division by zero", null);
    return d;
}
inline fn __zy_nz_fatal(d: anytype) @TypeOf(d) {
    if (__zy_is_zero(d)) __zy_core_panic("ZeroDivisionError: division by zero", null);
    return d;
}
inline fn __zy_nz_at(d: anytype, file: []const u8, line: u32) __zy_RErr!@TypeOf(d) {
    return __zy_nz_fatal_at(d, file, line);
}
inline fn __zy_nz(d: anytype) __zy_RErr!@TypeOf(d) {
    return __zy_nz_fatal(d);
}
// Python `//` and `%` on native integers (range counters), as the full
// runtime has them.
inline fn __zy_nfloordiv(a: anytype, b: anytype) @TypeOf(a, b) {
    return @divFloor(a, __zy_nz_fatal(b));
}
inline fn __zy_nmod(a: anytype, b: anytype) @TypeOf(a, b) {
    return @mod(a, __zy_nz_fatal(b));
}
fn __zy_as_i128(v: anytype) i128 {
    const T = @TypeOf(v);
    if (comptime T == ZyInt) return v.toI64();
    if (comptime T == bool) return @intFromBool(v);
    return @intCast(v);
}
fn __zy_abs(v: anytype) @TypeOf(v) {
    const T = @TypeOf(v);
    if (comptime T == ZyInt) return if (v.lt(ZyInt.fromI64(0))) v.neg() else v;
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_abs_m")) return v.__zy_abs_m();
    return if (v < 0) -v else v;
}

// ---- Memory: SMP-safe bootstrap bump heap (lockable post-boot) ----
// Objects and strings during early boot come from a static `.bss` block or a
// region given via `bare.alloc.set_heap(base, size)`. Calling
// `bare.alloc.lock_heap()` seals the bootstrap allocator so Ring-0 code cannot
// implicitly allocate after memory-manager init; use explicit `bare.alloc`
// allocators (Buddy / Slab / Arena) for runtime memory management.
var __zy_core_heap_mem: [1 << 20]u8 align(16) = undefined;
var __zy_core_fba = std.heap.FixedBufferAllocator.init(&__zy_core_heap_mem);
var __zy_core_heap_lock: u32 = 0;
var __zy_core_heap_sealed: u32 = 0;

fn __zy_core_heap_acquire() void {
    while (@cmpxchgWeak(u32, &__zy_core_heap_lock, 0, 1, .acquire, .monotonic) != null) {
        switch (comptime @import("builtin").cpu.arch) {
            .x86_64, .x86 => asm volatile ("pause" ::: .{ .memory = true }),
            .aarch64 => asm volatile ("yield" ::: .{ .memory = true }),
            else => {},
        }
    }
}
fn __zy_core_heap_release() void {
    @atomicStore(u32, &__zy_core_heap_lock, 0, .release);
}
fn __zy_core_locked_alloc(_: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
    if (@atomicLoad(u32, &__zy_core_heap_sealed, .acquire) != 0) {
        __zy_core_panic("MemoryError: implicit bootstrap heap allocation after bare.alloc.lock_heap()", null);
    }
    __zy_core_heap_acquire();
    defer __zy_core_heap_release();
    return __zy_core_fba.allocator().rawAlloc(len, alignment, ret_addr);
}
fn __zy_core_locked_resize(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
    __zy_core_heap_acquire();
    defer __zy_core_heap_release();
    return __zy_core_fba.allocator().rawResize(memory, alignment, new_len, ret_addr);
}
fn __zy_core_locked_remap(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
    __zy_core_heap_acquire();
    defer __zy_core_heap_release();
    return __zy_core_fba.allocator().rawRemap(memory, alignment, new_len, ret_addr);
}
fn __zy_core_locked_free(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
    __zy_core_heap_acquire();
    defer __zy_core_heap_release();
    __zy_core_fba.allocator().rawFree(memory, alignment, ret_addr);
}
const __zy_core_alloc_vtable: std.mem.Allocator.VTable = .{
    .alloc = __zy_core_locked_alloc,
    .resize = __zy_core_locked_resize,
    .remap = __zy_core_locked_remap,
    .free = __zy_core_locked_free,
};
fn __zy_core_alloc() std.mem.Allocator {
    return .{ .ptr = undefined, .vtable = &__zy_core_alloc_vtable };
}
fn __zy_core_set_heap(base: usize, size: usize) void {
    __zy_core_heap_acquire();
    defer __zy_core_heap_release();
    const p: [*]u8 = @ptrFromInt(base);
    __zy_core_fba = std.heap.FixedBufferAllocator.init(p[0..size]);
    @atomicStore(u32, &__zy_core_heap_sealed, 0, .release);
}
fn __zy_core_lock_heap() void {
    @atomicStore(u32, &__zy_core_heap_sealed, 1, .release);
}
fn __zy_str_alloc() std.mem.Allocator {
    return __zy_core_alloc();
}
fn __zy_coll_alloc() std.mem.Allocator {
    return __zy_core_alloc();
}
fn __zy_pool_create(comptime T: type) *T {
    return __zy_core_alloc().create(T) catch __zy_core_panic("MemoryError: the Zython Core heap is full", null);
}

/// Stop the machine: interrupts off and halt, forever. A program can hang
/// its own handler first (`bare.cpu.on_panic`).
var __zy_core_panic_hook: ?*const fn ([]const u8) void = null;
var __zy_core_panic_raw: usize = 0;
fn __zy_core_panic(msg: []const u8, ret_addr: ?usize) noreturn {
    _ = ret_addr;
    if (__zy_core_panic_hook) |h| h(msg);
    if (__zy_core_panic_raw != 0) {
        const f: *const fn (i64, i64) callconv(.c) void = @ptrFromInt(__zy_core_panic_raw);
        f(@bitCast(@as(u64, @intFromPtr(msg.ptr))), @intCast(msg.len));
    }
    // A UEFI application can still say why, on the firmware console.
    if (comptime __zy_is_uefi) {
        __zy_bare_boot_uefi_print("\nZython Core stopped: ");
        __zy_bare_boot_uefi_print(msg);
        __zy_bare_boot_uefi_print("\n");
    }
    __zy_core_halt();
}
fn __zy_core_halt() noreturn {
    while (true) {
        switch (comptime @import("builtin").cpu.arch) {
            .x86_64, .x86 => asm volatile ("cli\n hlt"),
            .aarch64 => asm volatile ("wfi"),
            .riscv64, .riscv32 => asm volatile ("wfi"),
            else => {},
        }
    }
}
pub const panic = std.debug.FullPanic(__zy_core_panic);

const __zy_is_uefi = @import("builtin").os.tag == .uefi;
/// UEFI firmware calls `EfiMain` (Zig's start code), which calls this: the
/// module code, then back to the firmware.
pub fn main() void {
    __zy_main_body(null) catch |e| __zy_core_panic(@errorName(e), null);
}
comptime {
    if (!__zy_is_uefi) @export(&__zy_start, .{ .name = "_start" });
}
/// The stack the program runs on: its own, in the program's data, so it
/// does not matter what the loader left in the stack pointer (OpenSBI and
/// many boot loaders leave none).
export var __zy_boot_stack: [128 * 1024]u8 align(16) = undefined;
export var __zy_boot_arg: u64 = 0;

/// The entry point: our stack, the program, then halt. The first ABI argument
/// (`%rdi` / `x0` / `a0`) is preserved and forwarded into `__zy_core_entry` so
/// a kernel can inspect the boot-info pointer via `bare.boot.boot_arg()`.
fn __zy_start() linksection(".text.boot") callconv(.naked) noreturn {
    switch (comptime @import("builtin").cpu.arch) {
        .x86_64 => asm volatile (
            \\ xor %%rbp, %%rbp
            \\ lea %[stack:c]+131072(%%rip), %%rsp
            \\ call %[entry:c]
            :
            : [stack] "i" (&__zy_boot_stack),
              [entry] "i" (&__zy_core_entry),
        ),
        .aarch64 => asm volatile (
            \\ mov x29, xzr
            \\ mov x30, xzr
            \\ adrp x16, %[stack:c]
            \\ add x16, x16, :lo12:%[stack:c]
            \\ mov x17, #131072
            \\ add x16, x16, x17
            \\ mov sp, x16
            \\ bl %[entry:c]
            :
            : [stack] "S" (&__zy_boot_stack),
              [entry] "S" (&__zy_core_entry),
        ),
        .riscv64 => asm volatile (
            \\ li fp, 0
            \\ li ra, 0
            \\ la sp, %[stack:c]
            \\ li t0, 131072
            \\ add sp, sp, t0
            \\ call %[entry:c]
            :
            : [stack] "S" (&__zy_boot_stack),
              [entry] "S" (&__zy_core_entry),
        ),
        else => @compileError("Zython Core: this architecture has no entry yet"),
    }
}
export fn __zy_core_entry(arg: u64) callconv(.c) noreturn {
    __zy_boot_arg = arg;
    __zy_main_body(null) catch {};
    __zy_core_halt();
}
