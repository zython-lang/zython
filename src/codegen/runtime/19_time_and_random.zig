// ---- runtime/19_time_and_random.zig ----
fn __zy_sleep_raw(seconds: f64) void {
    if (seconds <= 0) return;
    if (__zy_is_wasm) {
        // WASI: esperar a un reloj (`poll_oneoff`), relativo.
        const wasi = std.os.wasi;
        const sub = wasi.subscription_t{ .userdata = 0, .u = .{ .tag = .CLOCK, .u = .{ .clock = .{ .id = .MONOTONIC, .timeout = @intFromFloat(seconds * 1e9), .precision = 0, .flags = 0 } } } };
        var ev: wasi.event_t = undefined;
        var n: usize = 0;
        _ = wasi.poll_oneoff(&sub, &ev, 1, &n);
        return;
    }
    if (__zy_is_windows) {
        // Milisegundos, redondeando hacia arriba: nunca dormir menos.
        __ZyWinClock.Sleep(@intFromFloat(@min(@ceil(seconds * 1e3), 4294967294.0)));
        return;
    }
    var req: std.c.timespec = .{
        .sec = @intFromFloat(@floor(seconds)),
        .nsec = @intFromFloat((seconds - @floor(seconds)) * 1e9),
    };
    var rem: std.c.timespec = undefined;
    while (std.c.nanosleep(&req, &rem) == -1) req = rem;
}

// The generator of `random`: CPython's Mersenne Twister (MT19937), seeded
// as CPython seeds it, so a seed gives CPython's sequence; each function
// draws from it as CPython's `random.py` does.
const __ZyMT = struct {
    mt: [624]u32 = undefined,
    /// The next word's index; past 624 the generator is not seeded yet.
    idx: u32 = 625,
    gauss_next: ?f64 = null,

    fn initGenrand(g: *__ZyMT, s: u32) void {
        g.mt[0] = s;
        var i: u32 = 1;
        while (i < 624) : (i += 1) g.mt[i] = 1812433253 *% (g.mt[i - 1] ^ (g.mt[i - 1] >> 30)) +% i;
        g.idx = 624;
    }
    fn initByArray(g: *__ZyMT, key: []const u32) void {
        g.initGenrand(19650218);
        var i: usize = 1;
        var j: usize = 0;
        var k: usize = @max(624, key.len);
        while (k > 0) : (k -= 1) {
            g.mt[i] = (g.mt[i] ^ ((g.mt[i - 1] ^ (g.mt[i - 1] >> 30)) *% 1664525)) +% key[j] +% @as(u32, @intCast(j));
            i += 1;
            j += 1;
            if (i >= 624) {
                g.mt[0] = g.mt[623];
                i = 1;
            }
            if (j >= key.len) j = 0;
        }
        k = 623;
        while (k > 0) : (k -= 1) {
            g.mt[i] = (g.mt[i] ^ ((g.mt[i - 1] ^ (g.mt[i - 1] >> 30)) *% 1566083941)) -% @as(u32, @intCast(i));
            i += 1;
            if (i >= 624) {
                g.mt[0] = g.mt[623];
                i = 1;
            }
        }
        g.mt[0] = 0x80000000;
        g.idx = 624;
        g.gauss_next = null;
    }
    fn next32(g: *__ZyMT) u32 {
        if (g.idx >= 624) {
            if (g.idx > 624) __zy_mt_seed_os(g);
            const mag01 = [2]u32{ 0, 0x9908b0df };
            var kk: usize = 0;
            while (kk < 624 - 397) : (kk += 1) {
                const y = (g.mt[kk] & 0x80000000) | (g.mt[kk + 1] & 0x7fffffff);
                g.mt[kk] = g.mt[kk + 397] ^ (y >> 1) ^ mag01[y & 1];
            }
            while (kk < 623) : (kk += 1) {
                const y = (g.mt[kk] & 0x80000000) | (g.mt[kk + 1] & 0x7fffffff);
                g.mt[kk] = g.mt[kk + 397 - 624] ^ (y >> 1) ^ mag01[y & 1];
            }
            const y = (g.mt[623] & 0x80000000) | (g.mt[0] & 0x7fffffff);
            g.mt[623] = g.mt[396] ^ (y >> 1) ^ mag01[y & 1];
            g.idx = 0;
        }
        var y = g.mt[g.idx];
        g.idx += 1;
        y ^= (y >> 11);
        y ^= (y << 7) & 0x9d2c5680;
        y ^= (y << 15) & 0xefc60000;
        y ^= (y >> 18);
        return y;
    }
    /// `random()`: 53 bits, from two words.
    fn random(g: *__ZyMT) f64 {
        const a: f64 = @floatFromInt(g.next32() >> 5);
        const b: f64 = @floatFromInt(g.next32() >> 6);
        return (a * 67108864.0 + b) * (1.0 / 9007199254740992.0);
    }
    /// `getrandbits(k)` for k <= 64: the words least significant first.
    fn bits64(g: *__ZyMT, k: u32) u64 {
        if (k == 0) return 0;
        if (k <= 32) return g.next32() >> @intCast(32 - k);
        const lo: u64 = g.next32();
        const hi: u64 = g.next32() >> @intCast(64 - k);
        return lo | (hi << 32);
    }
    /// `_randbelow(n)`: getrandbits of n's length until below n.
    fn below(g: *__ZyMT, n: u64) u64 {
        if (n == 0) return 0;
        const k: u32 = 64 - @clz(n);
        var r = g.bits64(k);
        while (r >= n) r = g.bits64(k);
        return r;
    }
};
var __zy_mt_main: __ZyMT = .{};
var __zy_mt_cur: *__ZyMT = &__zy_mt_main;
/// The generators of `random.Random` objects, by number (0, the module's).
var __zy_mt_gens: std.ArrayList(*__ZyMT) = .empty;
var __zy_mt_cur_h: i64 = 0;
fn __zy_mt() *__ZyMT {
    return __zy_mt_cur;
}
/// Seeded from the system's entropy, as CPython seeds with no seed.
fn __zy_mt_seed_os(g: *__ZyMT) void {
    var key: [624]u32 = undefined;
    __zy_csprng().bytes(std.mem.sliceAsBytes(&key));
    g.initByArray(&key);
}
/// Seeded by the int `n` (>= 0): its 32-bit words, least significant first.
fn __zy_mt_seed_zint(g: *__ZyMT, n: ZyInt) void {
    if (!n.isBig()) return __zy_mt_seed_u64(g, @abs(n.small()));
    var x = n.toTemp();
    defer x.deinit();
    x.abs();
    var words = std.ArrayList(u32).empty;
    defer words.deinit(__zy_coll_alloc());
    for (x.toConst().limbs) |limb| {
        const l: u64 = @intCast(limb);
        words.append(__zy_coll_alloc(), @truncate(l)) catch {};
        words.append(__zy_coll_alloc(), @truncate(l >> 32)) catch {};
    }
    while (words.items.len > 1 and words.items[words.items.len - 1] == 0) _ = words.pop();
    g.initByArray(words.items);
}
fn __zy_mt_seed_u64(g: *__ZyMT, v: u64) void {
    const key = [2]u32{ @truncate(v), @truncate(v >> 32) };
    g.initByArray(if (key[1] == 0) key[0..1] else key[0..2]);
}
/// Seeded by the big-endian int of `b` (CPython's version 2: the text and
/// its SHA-512 after it).
fn __zy_mt_seed_be(g: *__ZyMT, b: []const u8) void {
    var words = std.ArrayList(u32).empty;
    defer words.deinit(__zy_coll_alloc());
    var end: usize = b.len;
    while (end > 0) {
        const start = if (end >= 4) end - 4 else 0;
        var w: u32 = 0;
        for (b[start..end]) |c| w = (w << 8) | c;
        words.append(__zy_coll_alloc(), w) catch {};
        end = start;
    }
    while (words.items.len > 1 and words.items[words.items.len - 1] == 0) _ = words.pop();
    if (words.items.len == 0) words.append(__zy_coll_alloc(), 0) catch {};
    g.initByArray(words.items);
}
/// `random.seed(a=None, version=2)`: None seeds from the system's
/// entropy; an int by its absolute value; a str, bytes or bytearray by
/// CPython's version 2 (its SHA-512 appended) or version 1 (CPython's old
/// string hash); anything else (a float) by its hash, as CPython's.
fn __zy_random_seed_try(a: anytype, version: i64) __zy_RErr!void {
    const T = @TypeOf(a);
    const g = __zy_mt();
    if (comptime T == @TypeOf(null)) {
        __zy_mt_seed_os(g);
    } else if (comptime @typeInfo(T) == .optional) {
        return if (a) |x| __zy_random_seed_try(x, version) else __zy_random_seed_try(null, version);
    } else if (comptime T == ZyAny) {
        return switch (a) {
            .none => __zy_random_seed_try(null, version),
            .int => |x| __zy_random_seed_try(x, version),
            .float => |x| __zy_random_seed_try(x, version),
            .boolean => |x| __zy_random_seed_try(x, version),
            .str => |x| __zy_random_seed_try(x, version),
            .obj => |o| if (o.vt == __zy_obj_vt(ZyBytearray)) __zy_random_seed_try(@as(*ZyBytearray, @ptrCast(@alignCast(o.ptr))).*, version) else __zy_random_seed_try(__zy_dyn_as(ZyBytes, a), version),
            else => __zy_random_seed_try(__zy_dyn_as(ZyBytes, a), version),
        };
    } else if (comptime T == ZyInt) {
        __zy_mt_seed_zint(g, a);
    } else if (comptime T == i64 or T == comptime_int) {
        __zy_mt_seed_u64(g, @abs(@as(i64, a)));
    } else if (comptime T == bool) {
        __zy_mt_seed_u64(g, @intFromBool(a));
    } else if (comptime T == f64 or T == comptime_float) {
        __zy_mt_seed_u64(g, @bitCast(__zy_hash_f64(a)));
    } else if (comptime T == ZyBytes or T == ZyBytearray or isStringType(T)) {
        const b = __zy_bytes_of(a);
        if (version == 1) {
            __zy_mt_seed_u64(g, __zy_random_v1_seed(b, comptime isStringType(T)));
        } else {
            var digest: [64]u8 = undefined;
            std.crypto.hash.sha2.Sha512.hash(b, &digest, .{});
            const all = std.mem.concat(__zy_coll_alloc(), u8, &.{ b, &digest }) catch return;
            defer __zy_coll_alloc().free(all);
            __zy_mt_seed_be(g, all);
        }
    } else return __zy_raise(__ZY_TYPE_ERROR, "The only supported seed types are:\nNone, int, float, str, bytes, and bytearray.");
}
fn __zy_random_seed(a: anytype, version: i64) void {
    __zy_random_seed_try(a, version) catch __zy_unhandled();
}
/// CPython's version 1 seed of a text: a hash of its characters (a str's
/// code points; bytes as latin-1).
fn __zy_random_v1_seed(b: []const u8, is_str: bool) u64 {
    var x: u64 = 0;
    var n: u64 = 0;
    var it = std.unicode.Utf8View.initUnchecked(b).iterator();
    var i: usize = 0;
    while (true) : (n += 1) {
        const c: u64 = if (is_str) (it.nextCodepoint() orelse break) else blk: {
            if (i >= b.len) break;
            i += 1;
            break :blk b[i - 1];
        };
        if (n == 0) x = c << 7;
        x = (1000003 *% x) ^ c;
    }
    return x ^ n;
}
/// A generator of its own (`random.Random()`), by number.
fn __zy_random_gen_new() ZyInt {
    if (__zy_mt_gens.items.len == 0) __zy_mt_gens.append(__zy_coll_alloc(), &__zy_mt_main) catch {};
    const g = __zy_coll_alloc().create(__ZyMT) catch @panic("MemoryError");
    g.* = .{};
    __zy_mt_gens.append(__zy_coll_alloc(), g) catch {};
    return ZyInt.fromI64(@intCast(__zy_mt_gens.items.len - 1));
}
/// The module's functions draw from generator `h` from now on: the one
/// they drew from before.
fn __zy_random_gen_swap(h: i64) ZyInt {
    if (__zy_mt_gens.items.len == 0) __zy_mt_gens.append(__zy_coll_alloc(), &__zy_mt_main) catch {};
    const prev = __zy_mt_cur_h;
    if (h >= 0 and h < @as(i64, @intCast(__zy_mt_gens.items.len))) {
        __zy_mt_cur_h = h;
        __zy_mt_cur = __zy_mt_gens.items[@intCast(h)];
    }
    return ZyInt.fromI64(prev);
}
fn __zy_random_random() f64 {
    return __zy_mt().random();
}
fn __zy_random_uniform(a: f64, b: f64) f64 {
    return a + (b - a) * __zy_mt().random();
}
fn __zy_random_randint_try(a: i64, b: i64) __zy_RErr!ZyInt {
    if (b < a) return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "empty range in randint({d}, {d})", .{ a, b }) catch "empty range in randint()");
    const w: u64 = @intCast(@as(i128, b) - @as(i128, a) + 1);
    return ZyInt.fromI128(@as(i128, a) + __zy_mt().below(w));
}
fn __zy_random_randint(a: i64, b: i64) ZyInt {
    return __zy_random_randint_try(a, b) catch __zy_unhandled();
}
/// `randrange(stop)`, `randrange(start, stop[, step])`.
fn __zy_random_randrange_try(a0: i64, b0: i64, step: i64) __zy_RErr!ZyInt {
    const g = __zy_mt();
    if (b0 == std.math.minInt(i64)) {
        if (step != 1) return __zy_raise(__ZY_TYPE_ERROR, "Missing a non-None stop argument");
        if (a0 > 0) return ZyInt.fromI64(@intCast(g.below(@intCast(a0))));
        return __zy_raise(__ZY_VALUE_ERROR, "empty range for randrange()");
    }
    const width: i128 = @as(i128, b0) - a0;
    if (step == 1) {
        if (width > 0) return ZyInt.fromI128(a0 + @as(i128, g.below(@intCast(width))));
        return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "empty range in randrange({d}, {d})", .{ a0, b0 }) catch "empty range in randrange()");
    }
    if (step == 0) return __zy_raise(__ZY_VALUE_ERROR, "zero step for randrange()");
    const n: i128 = if (step > 0) @divFloor(width + step - 1, step) else @divFloor(width + step + 1, step);
    if (n <= 0) return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "empty range in randrange({d}, {d}, {d})", .{ a0, b0, step }) catch "empty range in randrange()");
    return ZyInt.fromI128(a0 + @as(i128, step) * g.below(@intCast(n)));
}
fn __zy_random_randrange(a0: i64, b0: i64, step: i64) ZyInt {
    return __zy_random_randrange_try(a0, b0, step) catch __zy_unhandled();
}
fn __zy_random_choice_try(xs: anytype) __zy_RErr!__zy_ElemOf(@TypeOf(xs)) {
    const s = __zy_as_slice(xs);
    if (s.len == 0) return __zy_raise(__ZY_INDEX_ERROR, "Cannot choose from an empty sequence");
    return s[@intCast(__zy_mt().below(s.len))];
}
fn __zy_random_choice(xs: anytype) __zy_ElemOf(@TypeOf(xs)) {
    return __zy_random_choice_try(xs) catch __zy_unhandled();
}
/// The indices CPython's `sample` picks among `n`, `k` of them, in order.
fn __zy_mt_sample_idx(g: *__ZyMT, n: usize, out: []usize) void {
    const k = out.len;
    var setsize: usize = 21;
    if (k > 5) setsize += std.math.pow(usize, 4, @intFromFloat(@ceil(@log(@as(f64, @floatFromInt(k * 3))) / @log(4.0))));
    if (n <= setsize) {
        const pool = __zy_coll_alloc().alloc(usize, n) catch @panic("MemoryError");
        defer __zy_coll_alloc().free(pool);
        for (pool, 0..) |*p, i| p.* = i;
        for (0..k) |i| {
            const j: usize = @intCast(g.below(n - i));
            out[i] = pool[j];
            pool[j] = pool[n - i - 1];
        }
    } else {
        var selected = std.AutoHashMap(usize, void).init(__zy_coll_alloc());
        defer selected.deinit();
        for (0..k) |i| {
            var j: usize = @intCast(g.below(n));
            while (selected.contains(j)) j = @intCast(g.below(n));
            selected.put(j, {}) catch {};
            out[i] = j;
        }
    }
}
/// `random.sample(population, k, *, counts=None)`: with `counts`, each
/// element as many times as its count.
fn __zy_random_sample_try(xs: anytype, k: i64, counts: anytype) __zy_RErr!ZyList(__zy_ElemOf(@TypeOf(xs))) {
    const s = __zy_as_slice(xs);
    const g = __zy_mt();
    var out = ZyList(__zy_ElemOf(@TypeOf(xs))).init();
    if (comptime @TypeOf(counts) == @TypeOf(null)) {
        if (k < 0 or k > @as(i64, @intCast(s.len))) return __zy_raise(__ZY_VALUE_ERROR, "Sample larger than population or is negative");
        const idx = __zy_coll_alloc().alloc(usize, @intCast(k)) catch @panic("MemoryError");
        defer __zy_coll_alloc().free(idx);
        __zy_mt_sample_idx(g, s.len, idx);
        for (idx) |j| out.append(s[j]);
    } else {
        const cs = __zy_as_slice(counts);
        if (cs.len != s.len) return __zy_raise(__ZY_VALUE_ERROR, "The number of counts does not match the population");
        var cum = std.ArrayList(i64).empty;
        defer cum.deinit(__zy_coll_alloc());
        var t: i64 = 0;
        for (cs) |c| {
            t += __zy_i64_of(c);
            cum.append(__zy_coll_alloc(), t) catch {};
        }
        if (cum.items.len == 0) return __zy_raise(__ZY_VALUE_ERROR, "Sample larger than population or is negative");
        const total = cum.pop().?;
        if (total < 0) return __zy_raise(__ZY_VALUE_ERROR, "Counts must be non-negative");
        if (k < 0 or k > total) return __zy_raise(__ZY_VALUE_ERROR, "Sample larger than population or is negative");
        const idx = __zy_coll_alloc().alloc(usize, @intCast(k)) catch @panic("MemoryError");
        defer __zy_coll_alloc().free(idx);
        __zy_mt_sample_idx(g, @intCast(total), idx);
        for (idx) |sel| {
            // bisect_right(cum_counts, sel)
            var lo: usize = 0;
            var hi: usize = cum.items.len;
            while (lo < hi) {
                const mid = (lo + hi) / 2;
                if (@as(i64, @intCast(sel)) < cum.items[mid]) hi = mid else lo = mid + 1;
            }
            out.append(s[lo]);
        }
    }
    return out;
}
fn __zy_random_sample(xs: anytype, k: i64, counts: anytype) ZyList(__zy_ElemOf(@TypeOf(xs))) {
    return __zy_random_sample_try(xs, k, counts) catch __zy_unhandled();
}
fn __zy_wnum(w: anytype) f64 {
    const T = @TypeOf(w);
    if (comptime T == ZyInt) return w.toF64();
    if (comptime T == ZyAny) return w.asF64();
    if (comptime @typeInfo(T) == .int) return @floatFromInt(w);
    return w;
}
/// The cumulative weights of `random.choices` from `w` (None, of any
/// type it may be held as, gives none).
fn __zy_acc_weights(acc: *std.ArrayList(f64), w: anytype, cumulative: bool) void {
    const T = @TypeOf(w);
    if (comptime T == @TypeOf(null) or T == void or T == ?void) return;
    if (comptime @typeInfo(T) == .optional) {
        if (w) |v| __zy_acc_weights(acc, v, cumulative);
        return;
    }
    if (comptime T == ZyAny) if (w == .none) return;
    var t: f64 = 0;
    for (__zy_as_slice(w)) |x| {
        if (cumulative) {
            acc.append(__zy_coll_alloc(), __zy_wnum(x)) catch {};
        } else {
            t += __zy_wnum(x);
            acc.append(__zy_coll_alloc(), t) catch {};
        }
    }
}
/// `random.choices(population, weights=None, *, cum_weights=None, k=1)`.
fn __zy_random_choices(xs: anytype, weights: anytype, cum: anytype, k: i64) ZyList(__zy_ElemOf(@TypeOf(xs))) {
    const s = __zy_as_slice(xs);
    const g = __zy_mt();
    var out = ZyList(__zy_ElemOf(@TypeOf(xs))).init();
    // Los pesos acumulados (de `weights`, o los dados).
    var acc = std.ArrayList(f64).empty;
    defer acc.deinit(__zy_coll_alloc());
    __zy_acc_weights(&acc, cum, true);
    if (acc.items.len == 0) __zy_acc_weights(&acc, weights, false);
    const n: f64 = @floatFromInt(s.len);
    if (acc.items.len == 0) {
        if (s.len == 0 and k > 0) @panic("IndexError: list index out of range");
        var i: i64 = 0;
        while (i < k) : (i += 1) out.append(s[@intFromFloat(@floor(g.random() * n))]);
        return out;
    }
    if (acc.items.len != s.len) @panic("ValueError: The number of weights does not match the population");
    const total = acc.items[acc.items.len - 1];
    if (!(total > 0.0)) @panic("ValueError: Total of weights must be greater than zero");
    if (!std.math.isFinite(total)) @panic("ValueError: Total of weights must be finite");
    const hi_max = s.len - 1;
    var i: i64 = 0;
    while (i < k) : (i += 1) {
        // bisect_right(cum_weights, random() * total, 0, n - 1)
        const x = g.random() * total;
        var lo: usize = 0;
        var hi: usize = hi_max;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (x < acc.items[mid]) hi = mid else lo = mid + 1;
        }
        out.append(s[lo]);
    }
    return out;
}
/// `gauss`: CPython's, two normals from two draws, the second kept.
fn __zy_random_gauss(mu: f64, sigma: f64) f64 {
    const g = __zy_mt();
    var z: f64 = undefined;
    if (g.gauss_next) |zn| {
        z = zn;
        g.gauss_next = null;
    } else {
        const x2pi = g.random() * (2.0 * std.math.pi);
        const g2rad = @sqrt(-2.0 * @log(1.0 - g.random()));
        z = @cos(x2pi) * g2rad;
        g.gauss_next = @sin(x2pi) * g2rad;
    }
    return mu + z * sigma;
}
/// `normalvariate`: Kinderman and Monahan's method, as CPython's.
fn __zy_random_normalvariate(mu: f64, sigma: f64) f64 {
    const g = __zy_mt();
    const nv_magic = 4.0 * @exp(-0.5) / @sqrt(2.0);
    while (true) {
        const uu1 = g.random();
        const uu2 = 1.0 - g.random();
        const z = nv_magic * (uu1 - 0.5) / uu2;
        const zz = z * z / 4.0;
        if (zz <= -@log(uu2)) return mu + z * sigma;
    }
}
fn __zy_random_lognormvariate(mu: f64, sigma: f64) f64 {
    return @exp(__zy_random_normalvariate(mu, sigma));
}
fn __zy_random_expovariate(lambd: f64) f64 {
    return -@log(1.0 - __zy_mt().random()) / lambd;
}
fn __zy_random_triangular(low: f64, high: f64, mode_in: anytype) f64 {
    var u = __zy_mt().random();
    if (high == low) return low;
    var c: f64 = if (comptime @TypeOf(mode_in) == @TypeOf(null)) 0.5 else (__zy_wnum(mode_in) - low) / (high - low);
    var lo = low;
    var hi = high;
    if (u > c) {
        u = 1.0 - u;
        c = 1.0 - c;
        const t = lo;
        lo = hi;
        hi = t;
    }
    return lo + (hi - lo) * @sqrt(u * c);
}
/// `random.getstate()`: CPython's `(3, (624 words and the index), gauss_next)`.
fn __zy_random_getstate() ZyAny {
    const g = __zy_mt();
    if (g.idx > 624) __zy_mt_seed_os(g);
    var ws = ZyList(ZyAny).init();
    for (g.mt) |w| ws.append(ZyAny.from(ZyInt.fromI64(w)));
    ws.append(ZyAny.from(ZyInt.fromI64(g.idx)));
    var t = ZyList(ZyAny).init();
    t.append(ZyAny.from(ZyInt.fromI64(3)));
    t.append(ZyAny{ .tuple = __zy_box_handle(ws) });
    t.append(if (g.gauss_next) |z| ZyAny.from(z) else ZyAny.fromNone());
    return .{ .tuple = __zy_box_handle(t) };
}
/// `random.setstate(state)`: a state `getstate()` gave.
fn __zy_random_setstate_try(st: anytype) __zy_RErr!void {
    // As random.py's `Random.setstate`: the version first (`state[0]`),
    // then `version, internalstate, gauss_next = state`; version 2 saved
    // the words as signed ints.
    const v = ZyAny.from(st);
    if (v != .tuple and v != .list) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object is not subscriptable", .{v.pyType()}) catch "TypeError");
    const xs = v.iterSlice();
    if (xs.len == 0) return __zy_raise(__ZY_INDEX_ERROR, "tuple index out of range");
    const version = xs[0];
    const v3 = ZyAny.eql(version, ZyAny.from(ZyInt.fromI64(3)));
    const v2 = ZyAny.eql(version, ZyAny.from(ZyInt.fromI64(2)));
    if (!v3 and !v2) return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "state with version {s} passed to Random.setstate() of version 3", .{__zy_str(version)}) catch "ValueError");
    if (xs.len != 3) return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s} values to unpack (expected 3, got {d})", .{ if (xs.len > 3) "too many" else "not enough", xs.len }) catch "ValueError");
    if (xs[1] != .tuple) return __zy_raise(__ZY_TYPE_ERROR, "state vector must be a tuple");
    const ws = xs[1].iterSlice();
    if (ws.len != 625) return __zy_raise(__ZY_VALUE_ERROR, "state vector is the wrong size");
    var mt: [624]u32 = undefined;
    for (ws[0..624], 0..) |w, i| {
        if (w != .int) return __zy_raise(__ZY_TYPE_ERROR, "state vector items must be integers");
        // (`x % 2**32`: a version 2 word, signed; a version 3 one as is.)
        mt[i] = @truncate(@as(u64, @bitCast(w.int.mod(ZyInt.fromI64(1 << 32)).toI64())));
    }
    if (ws[624] != .int) return __zy_raise(__ZY_TYPE_ERROR, "state vector items must be integers");
    const index = ws[624].int.toI64();
    if (index < 0 or index > 624) return __zy_raise(__ZY_VALUE_ERROR, "invalid state");
    const g = __zy_mt();
    g.mt = mt;
    g.idx = @intCast(index);
    g.gauss_next = switch (xs[2]) {
        .float => |z| z,
        .int => |z| z.toF64(),
        else => null,
    };
}
fn __zy_random_setstate(st: anytype) void {
    __zy_random_setstate_try(st) catch __zy_unhandled();
}
/// `getrandbits(k)`: k bits from words least significant first, the last
/// one's top bits.
fn __zy_random_getrandbits(k: i64) ZyInt {
    if (k < 0) @panic("ValueError: number of bits must be non-negative");
    const g = __zy_mt();
    if (k <= 62) return ZyInt.fromI64(@intCast(g.bits64(@intCast(k))));
    var r = ZyInt.fromI64(0);
    var left = k;
    var shift: i64 = 0;
    while (left > 0) {
        var w: u32 = g.next32();
        if (left < 32) w >>= @intCast(32 - left);
        r = ZyInt.bit_or(r, ZyInt.bit_lshift(ZyInt.fromI64(w), ZyInt.fromI64(shift)));
        shift += 32;
        left -= 32;
    }
    return r;
}
fn __zy_random_shuffle(xs: anytype) void {
    // (A list held in a dynamic value: its items.)
    if (comptime @TypeOf(xs) == ZyAny) {
        if (xs == .list) return __zy_random_shuffle(xs.asList().*);
        return;
    }
    const g = __zy_mt();
    const s = @constCast(&xs).items.items;
    var i: usize = s.len;
    while (i > 1) {
        i -= 1;
        const j: usize = @intCast(g.below(i + 1));
        const t = s[i];
        s[i] = s[j];
        s[j] = t;
    }
}

