// ---- runtime/01_prelude_bigint.zig ----
// ---- Zython runtime prelude ----
// El asignador de base: el montón de Zython con su recolector
// (`__ZyGc`, en runtime_gc.zig). Todo lo que reserva el runtime sale de
// ahí, así que todo lo que el compilador no libera lo puede recoger.
// The runtime's own permanent tables that hold references to collected
// objects (caches by name, a function's attribute dict, an exception's
// notes) live here too: reachable from their global, the collector scans
// them. In memory of another allocator it would not see those references
// and would free what they hold.
const __zy_is_wasm = @import("builtin").cpu.arch.isWasm();
const __zy_heap: std.mem.Allocator = __zy_gc_allocator;
// Arbitrary-precision integer with a small-int fast path. The value is stored
// in a single tagged 64-bit word so it travels in a register (native speed):
//   * bit 0 == 0  -> "small": the signed value is `r >> 1` (a 63-bit int).
//   * bit 0 == 1  -> "big":   `r & ~1` is a *std.math.big.int.Managed pointer.
// Ordinary programs allocate nothing on the hot path. On overflow (or when a
// literal does not fit in 63 bits) the value transparently promotes to a
// heap-allocated big integer, matching Python's unbounded int semantics. The
// slow paths are `noinline` + `.cold` so they never bloat hot code, letting
// the optimizer compile small-int arithmetic to plain native instructions.
const ZyInt = packed struct(i64) {
    r: i64 = 0,

    const __ZSelf = @This();
    const __ZBigInt = std.math.big.int.Managed;

    // Backing allocator for big integers. The fast (i63) path never touches
    // it. Must be a reusing general-purpose allocator, NOT page_allocator:
    // a big accumulator loop (e.g. `total += i*i` after `total` exceeds i63)
    // allocates and frees a big-int every iteration. With page_allocator each
    // of those is an mmap/munmap syscall, so the loop becomes syscall-bound
    // (observed >90% time in sys). smp_allocator recycles freed limbs in user
    // space, eliminating the per-iteration syscalls.
    fn alloc() std.mem.Allocator {
        return __zy_heap;
    }
    /// The digits of a big integer: memory with no pointers in it, which
    /// the collector neither clears when it hands it out nor reads when it
    /// marks (the `__ZBigInt` that holds them is `alloc()`'s, and is read).
    fn limbs() std.mem.Allocator {
        return if (comptime !__zy_core_mode) __zy_gc_atomic else alloc();
    }

    inline fn isBig(self: __ZSelf) bool {
        return (self.r & 1) != 0;
    }

    /// The signed value of a small ZyInt (undefined for big ones).
    inline fn small(self: __ZSelf) i64 {
        return self.r >> 1;
    }

    /// The big-int pointer of a big ZyInt (undefined for small ones).
    inline fn bigPtr(self: __ZSelf) *__ZBigInt {
        // Por valor y no por bits: en wasm32 un puntero ocupa 32 bits y el
        // entero etiquetado 64. Las direcciones de usuario son positivas.
        return @ptrFromInt(@as(usize, @intCast(self.r & ~@as(i64, 1))));
    }

    inline fn fromI64(v: i64) __ZSelf {
        // Encode as (v << 1) with tag bit 0. If it does not fit in 63 bits the
        // shift overflows and we fall back to the boxed big-int path.
        const s = @shlWithOverflow(v, 1);
        if (s[1] == 0) return .{ .r = s[0] };
        return promoteI64(v);
    }

    /// The position of an item in memory (`enumerate`'s count): always far
    /// below 2^62, so a small int, with no other path (nothing to keep the
    /// conversion where it is written: it goes where it is used).
    inline fn fromIndex(i: usize) __ZSelf {
        return .{ .r = @as(i64, @intCast(i)) << 1 };
    }

    noinline fn promoteI64(v: i64) __ZSelf {
        @branchHint(.cold);
        const p = alloc().create(__ZBigInt) catch unreachable;
        p.* = __ZBigInt.initSet(limbs(), v) catch unreachable;
        return .{ .r = @as(i64, @intCast(@intFromPtr(p))) | 1 };
    }

    /// Construct a ZyInt from a native i128 (the representation used by
    /// promoted register accumulators). Collapses to an inline small int when
    /// it fits in i63, else builds a heap big-int. This is how an i128
    /// accumulator is converted back to a Python int at a boundary (return,
    /// print, mixing with arbitrary-precision values).
    fn fromI128(v: i128) __ZSelf {
        if (v >= -(1 << 62) and v < (1 << 62)) {
            return .{ .r = @as(i64, @intCast(v)) << 1 };
        }
        return promoteI128(v);
    }

    noinline fn promoteI128(v: i128) __ZSelf {
        @branchHint(.cold);
        const p = alloc().create(__ZBigInt) catch unreachable;
        p.* = __ZBigInt.initSet(limbs(), v) catch unreachable;
        return .{ .r = @as(i64, @intCast(@intFromPtr(p))) | 1 };
    }

    /// The Python int of a machine integer of any width and sign (`u64`,
    /// `u128`, `Int[N]`): in the narrowest form that holds every value of
    /// its type.
    fn fromInt(v: anytype) __ZSelf {
        const I = @typeInfo(@TypeOf(v)).int;
        if (comptime (I.signedness == .signed and I.bits <= 64) or (I.signedness == .unsigned and I.bits < 64)) return fromI64(@intCast(v));
        if (comptime (I.signedness == .signed and I.bits <= 128) or (I.signedness == .unsigned and I.bits < 128)) return fromI128(@intCast(v));
        var m = __ZBigInt.initSet(limbs(), v) catch unreachable;
        return fromManaged(&m);
    }

    /// Construct a ZyInt from a decimal literal of arbitrary magnitude (used
    /// for source literals that do not fit in i64). Collapses to a small int
    /// when it fits in 63 bits, else keeps a heap-allocated big integer.
    /// A literal is one constant of the program: made the first time it is
    /// evaluated and kept in a global (a root of the collector), not parsed
    /// again at each evaluation. Nothing frees or grows it in place (a
    /// literal that is not small is no fresh int: `freshness.freshInt`).
    /// (Two threads that make it at once each make a valid one; the one not
    /// kept is garbage.) (`K` names `s`: a type that captured nothing would
    /// be one for every literal.)
    fn fromDecimal(comptime s: []const u8) __ZSelf {
        if (comptime __zy_core_mode) {
            const v = comptime std.fmt.parseInt(i64, s, 10) catch @compileError("OverflowError: integer literal too large for Zython Core");
            return fromI64(v);
        }
        const K = struct {
            const text = s;
            var made: i64 = 0;
        };
        // (WebAssembly has no 64-bit atomics here; its threads take turns,
        // never two at once.)
        const plain = comptime __zy_is_wasm;
        const r = if (plain) K.made else @atomicLoad(i64, &K.made, .acquire);
        if (r != 0) return .{ .r = r };
        // (Immortal: its box and digits outside the collected heap, never
        // freed, `isImmortal`: a variable that starts from a literal may free
        // the values it held, `freshness.freshInt`, and freeing this one does
        // nothing.)
        var m = __ZBigInt.init(std.heap.page_allocator) catch unreachable;
        m.setString(10, s) catch unreachable;
        const v: __ZSelf = blk: {
            if (m.toInt(i64)) |sv| {
                const sh = @shlWithOverflow(sv, 1);
                if (sh[1] == 0) {
                    m.deinit();
                    break :blk .{ .r = sh[0] };
                }
            } else |_| {}
            const p = std.heap.page_allocator.create(__ZBigInt) catch unreachable;
            p.* = m;
            break :blk .{ .r = @as(i64, @intCast(@intFromPtr(p))) | 1 };
        };
        if (v.isBig()) {
            if (plain) K.made = v.r else @atomicStore(i64, &K.made, v.r, .release);
        }
        return v;
    }

    /// Release any heap memory owned by this value. Callers that overwrite a
    /// big-backed variable should deinit the old value first. Small ints own
    /// nothing, so this is a no-op for them.
    /// A literal's value (`fromDecimal`): shared by every use of the literal,
    /// never freed nor changed in place.
    inline fn isImmortal(self: __ZSelf) bool {
        if (comptime __zy_core_mode) return false;
        return self.isBig() and self.bigPtr().allocator.vtable == std.heap.page_allocator.vtable;
    }

    fn deinit(self: *__ZSelf) void {
        if (self.isImmortal()) return;
        if (self.isBig()) {
            const b = self.bigPtr();
            b.deinit();
            alloc().destroy(b);
            self.r = 0;
        }
    }

    /// Materialize a temporary Managed copy of this value. The caller owns it
    /// and must deinit it.
    fn toTemp(self: __ZSelf) __ZBigInt {
        if (self.isBig()) return self.bigPtr().cloneWithDifferentAllocator(limbs()) catch unreachable;
        return __ZBigInt.initSet(limbs(), self.small()) catch unreachable;
    }

    /// Wrap a computed Managed result into a ZyInt, collapsing to a small int
    /// when it fits in 63 bits (freeing the Managed), else taking ownership.
    fn fromManaged(m: *__ZBigInt) __ZSelf {
        if (m.toInt(i64)) |v| {
            const s = @shlWithOverflow(v, 1);
            if (s[1] == 0) {
                m.deinit();
                return .{ .r = s[0] };
            }
        } else |_| {}
        const p = alloc().create(__ZBigInt) catch unreachable;
        p.* = m.*;
        return .{ .r = @as(i64, @intCast(@intFromPtr(p))) | 1 };
    }

    /// The value as a machine word when it is one (0 <= v < 2^64): a small
    /// int not negative, or a big one of a single limb, positive. The
    /// values of a 64-bit hash or a xorshift.
    inline fn word(self: __ZSelf) ?u64 {
        if (!self.isBig()) {
            const v = self.small();
            return if (v >= 0) @intCast(v) else null;
        }
        if (comptime @sizeOf(std.math.big.Limb) != 8) return null;
        const m = self.bigPtr();
        if (!m.isPositive() or m.len() != 1) return null;
        return m.limbs[0];
    }
    /// A machine word as a Python int.
    fn fromWord(v: u64) __ZSelf {
        if (v < (@as(u64, 1) << 62)) return .{ .r = @as(i64, @intCast(v)) << 1 };
        var m = __ZBigInt.initSet(limbs(), v) catch unreachable;
        const p = alloc().create(__ZBigInt) catch unreachable;
        p.* = m;
        _ = &m;
        return .{ .r = @as(i64, @intCast(@intFromPtr(p))) | 1 };
    }
    /// `a & b` with `a` not negative (any size) and `b` a machine word: the
    /// low word of `a`, masked (a 64-bit mask: `(x << 13) & M`).
    inline fn maskWord(a: __ZSelf, bv: u64) ?u64 {
        if (!a.isBig()) {
            const v = a.small();
            return if (v >= 0) @as(u64, @intCast(v)) & bv else null;
        }
        if (comptime @sizeOf(std.math.big.Limb) != 8) return null;
        const m = a.bigPtr();
        if (!m.isPositive()) return null;
        return m.limbs[0] & bv;
    }
    /// A value below 2^128 as a Python int.
    fn fromWide(v: u128) __ZSelf {
        if (v <= std.math.maxInt(u64)) return fromWord(@intCast(v));
        var m = __ZBigInt.initSet(limbs(), v) catch unreachable;
        const p = alloc().create(__ZBigInt) catch unreachable;
        p.* = m;
        _ = &m;
        return .{ .r = @as(i64, @intCast(@intFromPtr(p))) | 1 };
    }

    /// `a op b` on two machine words, when the result is one too (Python's
    /// value, exactly); null when it is not (a negative difference, a carry,
    /// a shift out of the word): the general way.
    inline fn wordOp(av: u64, bv: u64, comptime op: u8) ?u64 {
        return switch (op) {
            '&' => av & bv,
            '|' => av | bv,
            '^' => av ^ bv,
            '+' => blk: {
                const s = @addWithOverflow(av, bv);
                break :blk if (s[1] == 0) s[0] else null;
            },
            '-' => if (av >= bv) av - bv else null,
            '>' => if (bv >= 64) 0 else av >> @intCast(bv),
            '<' => if (bv >= 64) (if (av == 0) 0 else null) else if (bv == 0) av else if ((av >> @intCast(64 - bv)) == 0) av << @intCast(bv) else null,
            'm' => if (bv != 0) av % bv else null,
            'f' => if (bv != 0) av / bv else null,
            else => null,
        };
    }

    /// The value as a big int to read only (never freed, never written):
    /// a big one's own, a small one's in `buf`. No copy, nothing reserved.
    inline fn view(self: __ZSelf, buf: *[2]std.math.big.Limb) __ZBigInt {
        if (self.isBig()) return self.bigPtr().*;
        const m = std.math.big.int.Mutable.init(buf, self.small());
        var r = __ZBigInt{ .allocator = limbs(), .limbs = buf, .metadata = 0 };
        r.setMetadata(m.positive, m.len);
        return r;
    }

    /// `a <method> b` where `a` is a new int nobody else holds (the result
    /// of the operation before, `(x << 13) & M`): a big one is overwritten
    /// with the result, nothing reserved; anything else, as `method` does,
    /// `a` given back after.
    inline fn into(comptime method: []const u8, a: __ZSelf, b: __ZSelf) __ZSelf {
        const op: u8 = comptime if (std.mem.eql(u8, method, "add")) '+' else if (std.mem.eql(u8, method, "sub")) '-' else if (std.mem.eql(u8, method, "mul")) '*' else if (std.mem.eql(u8, method, "bit_and")) '&' else if (std.mem.eql(u8, method, "bit_or")) '|' else if (std.mem.eql(u8, method, "bit_xor")) '^' else if (std.mem.eql(u8, method, "bit_lshift")) '<' else if (std.mem.eql(u8, method, "bit_rshift")) '>' else 0;
        if (op != 0 and a.isBig() and a.r != b.r and !a.isImmortal()) {
            if (intoBig(a, b, op)) |r| return r;
        }
        const r = @field(__ZSelf, method)(a, b);
        if (comptime !__zy_core_mode) __zy_int_drop(a, r);
        return r;
    }
    inline fn intoTry(comptime method: []const u8, a: __ZSelf, b: __ZSelf) __zy_RErr!__ZSelf {
        const op: u8 = comptime if (std.mem.eql(u8, method, "bit_lshiftTry")) '<' else if (std.mem.eql(u8, method, "bit_rshiftTry")) '>' else 0;
        if (op != 0 and a.isBig() and a.r != b.r and !a.isImmortal()) {
            if (intoBig(a, b, op)) |r| return r;
        }
        const r = try @field(__ZSelf, method)(a, b);
        if (comptime !__zy_core_mode) __zy_int_drop(a, r);
        return r;
    }
    noinline fn intoBig(a: __ZSelf, b: __ZSelf, comptime op: u8) ?__ZSelf {
        const m = a.bigPtr();
        if (comptime @sizeOf(std.math.big.Limb) == 8) {
            // (A mask of a word: its low word, `(x << 13) & M`.)
            if (op == '&') if (b.word()) |bv| if (maskWord(a, bv)) |r| {
                if (r < (@as(u64, 1) << 62)) {
                    var t = a;
                    t.deinit();
                    return .{ .r = @as(i64, @intCast(r)) << 1 };
                }
                m.limbs[0] = r;
                m.setMetadata(true, 1);
                return a;
            };
            // (A product of two machine words: 128 bits, in place.)
            if (op == '*') {
                const av = a.word() orelse return null;
                const bv = b.word() orelse return null;
                const pr = @as(u128, av) * bv;
                if (pr < (@as(u128, 1) << 62)) {
                    var t = a;
                    t.deinit();
                    return .{ .r = @as(i64, @intCast(pr)) << 1 };
                }
                if (pr <= std.math.maxInt(u64)) {
                    m.limbs[0] = @intCast(pr);
                    m.setMetadata(true, 1);
                    return a;
                }
                m.ensureCapacity(2) catch unreachable;
                m.limbs[0] = @truncate(pr);
                m.limbs[1] = @intCast(pr >> 64);
                m.setMetadata(true, 2);
                return a;
            }
            // (Two machine words: the word, in place.)
            if (a.word()) |av| if (b.word()) |bv| if (wordOp(av, bv, op)) |r| {
                if (r < (@as(u64, 1) << 62)) {
                    var t = a;
                    t.deinit();
                    return .{ .r = @as(i64, @intCast(r)) << 1 };
                }
                m.limbs[0] = r;
                m.setMetadata(true, 1);
                return a;
            };
        }
        var bb: [2]std.math.big.Limb = undefined;
        const mb = b.view(&bb);
        switch (op) {
            '+' => m.add(m, &mb) catch unreachable,
            '-' => m.sub(m, &mb) catch unreachable,
            '&' => m.bitAnd(m, &mb) catch unreachable,
            // (Zig's `bitOr` is wrong with a negative operand: `bitBig`.)
            '|' => if (m.isPositive() and mb.isPositive()) (m.bitOr(m, &mb) catch unreachable) else return null,
            '^' => m.bitXor(m, &mb) catch unreachable,
            '<', '>' => {
                if (b.isBig() or b.small() < 0 or b.small() > 65536) return null;
                if (op == '<') m.shiftLeft(m, @intCast(b.small())) catch unreachable else m.shiftRight(m, @intCast(b.small())) catch unreachable;
            },
            else => return null,
        }
        // (A result that fits 63 bits is a small int: the box goes.)
        if (m.toInt(i64)) |v| {
            const s = @shlWithOverflow(v, 1);
            if (s[1] == 0) {
                var t = a;
                t.deinit();
                return .{ .r = s[0] };
            }
        } else |_| {}
        return a;
    }

    noinline fn binBig(a: __ZSelf, b: __ZSelf, comptime op: u8) __ZSelf {
        @branchHint(.cold);
        if (comptime op != '*') if (a.word()) |av| if (b.word()) |bv| if (wordOp(av, bv, op)) |r| return fromWord(r);
        // (Two machine words: their product, 128 bits at most.)
        if (comptime op == '*') if (a.word()) |av| if (b.word()) |bv| return fromWide(@as(u128, av) * bv);
        var ba: [2]std.math.big.Limb = undefined;
        var bb: [2]std.math.big.Limb = undefined;
        const ma = a.view(&ba);
        const mb = b.view(&bb);
        var res = __ZBigInt.init(limbs()) catch unreachable;
        switch (op) {
            '+' => res.add(&ma, &mb) catch unreachable,
            '-' => res.sub(&ma, &mb) catch unreachable,
            '*' => res.mul(&ma, &mb) catch unreachable,
            else => unreachable,
        }
        return fromManaged(&res);
    }

    inline fn add(a: __ZSelf, b: __ZSelf) __ZSelf {
        if (((a.r | b.r) & 1) == 0) {
            // Both are (value << 1); their sum is (a+b) << 1 unless it overflows.
            const s = @addWithOverflow(a.r, b.r);
            if (s[1] == 0) return .{ .r = s[0] };
        }
        // Fast path for big ± small (the common accumulator case, e.g.
        // `total += i*i` once `total` overflows i63). `addScalar` adds an
        // i64 directly to the big value without allocating/cloning a second
        // Managed, turning 3 heap operations per iteration into 1.
        if (a.isBig() and !b.isBig()) return a.addScalarBig(b.small());
        if (!a.isBig() and b.isBig()) return b.addScalarBig(a.small());
        return binBig(a, b, '+');
    }

    // Compute (big a) + (i64 s) as a new ZyInt. Clones `a`'s magnitude once
    // into the result, then adds the scalar in place.
    noinline fn addScalarBig(a: __ZSelf, s: i64) __ZSelf {
        @branchHint(.cold);
        var res = a.bigPtr().cloneWithDifferentAllocator(limbs()) catch unreachable;
        res.addScalar(&res, s) catch unreachable;
        return fromManaged(&res);
    }

    // In-place accumulate: `self.* += b`, mutating the big-int buffer instead
    // of allocating a fresh value and freeing the old one each time. This is
    // the hot accumulator pattern (`total += expr` in a loop). Once `self` is
    // big it stays big and grows its own limbs, so a 10M-iteration sum does
    // O(1) allocations total instead of O(N) clones. Falls back to the value
    // path while both sides are still small.
    /// True when the value is small and |v| < 2^bits. Guards the native
    /// i64 lowering of `for ... in range()` loops.
    inline fn fitsBits(self: __ZSelf, comptime bits: u6) bool {
        if (self.isBig()) return false;
        const v = self.small();
        return v > -(@as(i64, 1) << bits) and v < (@as(i64, 1) << bits);
    }

    /// True when |v| < 2^bits (bits >= 63), including big values. Guards
    /// loading an accumulator into an i128 register.
    fn fitsBitsWide(self: __ZSelf, comptime bits: u8) bool {
        if (!self.isBig()) return true;
        return self.bigPtr().bitCountAbs() <= bits;
    }

    /// A value this owner may mutate in place (`iadd`/`isub` grow the big-int
    /// buffer directly): small ints are plain values; a big int is cloned so
    /// the caller's buffer is never touched. Used for reassigned parameters.
    fn own(self: __ZSelf) __ZSelf {
        if (!self.isBig()) return self;
        const p = alloc().create(__ZBigInt) catch unreachable;
        p.* = self.bigPtr().cloneWithDifferentAllocator(limbs()) catch unreachable;
        return .{ .r = @as(i64, @intCast(@intFromPtr(p))) | 1 };
    }

    inline fn iadd(self: *__ZSelf, b: __ZSelf) void {
        if (((self.r | b.r) & 1) == 0) {
            const s = @addWithOverflow(self.r, b.r);
            if (s[1] == 0) { self.r = s[0]; return; }
        }
        self.iaddSlow(b);
    }

    noinline fn iaddSlow(self: *__ZSelf, b: __ZSelf) void {
        @branchHint(.cold);
        // Ensure `self` is a heap big-int we own, then add `b` into it.
        if (!self.isBig()) self.* = promoteI64(self.small());
        if (self.isImmortal()) self.* = self.own();
        const dst = self.bigPtr();
        if (b.isBig()) {
            dst.add(dst, b.bigPtr()) catch unreachable;
        } else {
            dst.addScalar(dst, b.small()) catch unreachable;
        }
        // The sum may have shrunk back into i63 range; re-collapse so future
        // operations take the fast inline path and we free the buffer.
        if (dst.toInt(i64)) |v| {
            const s = @shlWithOverflow(v, 1);
            if (s[1] == 0) { dst.deinit(); alloc().destroy(dst); self.r = s[0]; }
        } else |_| {}
    }

    inline fn isub(self: *__ZSelf, b: __ZSelf) void {
        if (((self.r | b.r) & 1) == 0) {
            const s = @subWithOverflow(self.r, b.r);
            if (s[1] == 0) { self.r = s[0]; return; }
        }
        self.isubSlow(b);
    }

    noinline fn isubSlow(self: *__ZSelf, b: __ZSelf) void {
        @branchHint(.cold);
        if (!self.isBig()) self.* = promoteI64(self.small());
        if (self.isImmortal()) self.* = self.own();
        const dst = self.bigPtr();
        if (b.isBig()) {
            dst.sub(dst, b.bigPtr()) catch unreachable;
        } else {
            dst.addScalar(dst, -b.small()) catch unreachable;
        }
        if (dst.toInt(i64)) |v| {
            const s = @shlWithOverflow(v, 1);
            if (s[1] == 0) { dst.deinit(); alloc().destroy(dst); self.r = s[0]; }
        } else |_| {}
    }

    inline fn sub(a: __ZSelf, b: __ZSelf) __ZSelf {
        if (((a.r | b.r) & 1) == 0) {
            const s = @subWithOverflow(a.r, b.r);
            if (s[1] == 0) return .{ .r = s[0] };
        }
        if (a.isBig() and !b.isBig()) return a.addScalarBig(-b.small());
        return binBig(a, b, '-');
    }

    inline fn mul(a: __ZSelf, b: __ZSelf) __ZSelf {
        if (((a.r | b.r) & 1) == 0) {
            // (a<<1) * (b) gives (a*b)<<1 after shifting one operand back down.
            const s = @mulWithOverflow(a.r, b.r >> 1);
            if (s[1] == 0) return .{ .r = s[0] };
        }
        return binBig(a, b, '*');
    }

    inline fn floordiv(a: __ZSelf, b: __ZSelf) __ZSelf {
        if (((a.r | b.r) & 1) == 0) {
            const bs = b.small();
            if (bs != 0) return fromI64(@divFloor(a.small(), bs));
        }
        return divmodBig(a, b, false);
    }

    inline fn mod(a: __ZSelf, b: __ZSelf) __ZSelf {
        if (((a.r | b.r) & 1) == 0) {
            const bs = b.small();
            // Result has magnitude < |bs| <= 2^62, so it always fits i63.
            if (bs != 0) return .{ .r = @mod(a.small(), bs) << 1 };
        }
        return divmodBig(a, b, true);
    }

    noinline fn divmodBig(a: __ZSelf, b: __ZSelf, want_rem: bool) __ZSelf {
        @branchHint(.cold);
        // (Two machine words, the divisor not 0: floor division of
        // non-negative values is the machine's.)
        if (a.word()) |av| if (b.word()) |bv| if (bv != 0) return fromWord(if (want_rem) av % bv else av / bv);
        var ba: [2]std.math.big.Limb = undefined;
        var bb: [2]std.math.big.Limb = undefined;
        const ma = a.view(&ba);
        const mb = b.view(&bb);
        var q = __ZBigInt.init(limbs()) catch unreachable;
        var r = __ZBigInt.init(limbs()) catch unreachable;
        q.divFloor(&r, &ma, &mb) catch unreachable;
        if (want_rem) {
            q.deinit();
            return fromManaged(&r);
        }
        r.deinit();
        return fromManaged(&q);
    }

    /// `a ** b` entre enteros: cuadrados sucesivos (log b multiplicaciones).
    /// Un exponente negativo da float en Python; cuando el compilador lo ve
    /// (un literal negativo) ya emite la potencia de floats. Si solo se
    /// sabe al ejecutar, 0 es ZeroDivisionError, como en Python, y el resto
    /// un error que dice cómo escribirlo.
    fn powi(base: __ZSelf, exp: __ZSelf) __ZSelf {
        if (exp.isBig()) @panic("OverflowError: exponent too large");
        var e = exp.small();
        if (e < 0) {
            if (!base.isBig() and base.small() == 0) @panic("ZeroDivisionError: zero to a negative power");
            @panic("ValueError: int ** negative int is a float in Python; write float(a) ** b in Zython");
        }
        var result = fromI64(1);
        var sq = base;
        var sq_owned = false;
        while (e > 0) {
            if (e & 1 == 1) {
                const next = result.mul(sq);
                result.deinit(); // free the previous big result, if any
                result = next;
            }
            e >>= 1;
            if (e > 0) {
                const nsq = sq.mul(sq);
                if (sq_owned) sq.deinit();
                sq = nsq;
                sq_owned = true;
            }
        }
        if (sq_owned) sq.deinit();
        return result;
    }

    inline fn neg(a: __ZSelf) __ZSelf {
        if (!a.isBig()) {
            const s = @subWithOverflow(@as(i64, 0), a.r);
            if (s[1] == 0) return .{ .r = s[0] };
        }
        return negBig(a);
    }
    noinline fn negBig(a: __ZSelf) __ZSelf {
        @branchHint(.cold);
        // `ma` is consumed by fromManaged (ownership transfer), so it must not
        // also be deinited here, or its limbs would be freed under the result.
        var ma = a.toTemp();
        ma.negate();
        return fromManaged(&ma);
    }

    inline fn cmp(a: __ZSelf, b: __ZSelf) std.math.Order {
        // The (value << 1) encoding preserves signed ordering, so small ints
        // can be compared directly on the tagged words.
        if (((a.r | b.r) & 1) == 0) return std.math.order(a.r, b.r);
        return cmpBig(a, b);
    }

    noinline fn cmpBig(a: __ZSelf, b: __ZSelf) std.math.Order {
        @branchHint(.cold);
        var ba: [2]std.math.big.Limb = undefined;
        var bb: [2]std.math.big.Limb = undefined;
        return a.view(&ba).toConst().order(b.view(&bb).toConst());
    }

    inline fn eq(a: __ZSelf, b: __ZSelf) bool {
        // Small ints are canonical (a value that fits is never boxed big).
        if (((a.r | b.r) & 1) == 0) return a.r == b.r;
        if (a.r == b.r) return true;
        return cmpBig(a, b) == .eq;
    }
    inline fn lt(a: __ZSelf, b: __ZSelf) bool {
        if (((a.r | b.r) & 1) == 0) return a.r < b.r;
        return cmpBig(a, b) == .lt;
    }
    inline fn gt(a: __ZSelf, b: __ZSelf) bool {
        if (((a.r | b.r) & 1) == 0) return a.r > b.r;
        return cmpBig(a, b) == .gt;
    }

    inline fn bit_and(a: __ZSelf, b: __ZSelf) __ZSelf {
        if (((a.r | b.r) & 1) == 0) return .{ .r = a.r & b.r };
        return bitBig(a, b, '&');
    }
    inline fn bit_or(a: __ZSelf, b: __ZSelf) __ZSelf {
        if (((a.r | b.r) & 1) == 0) return .{ .r = a.r | b.r };
        return bitBig(a, b, '|');
    }
    inline fn bit_xor(a: __ZSelf, b: __ZSelf) __ZSelf {
        if (((a.r | b.r) & 1) == 0) return .{ .r = a.r ^ b.r };
        return bitBig(a, b, '^');
    }
    noinline fn bitBig(a: __ZSelf, b: __ZSelf, comptime op: u8) __ZSelf {
        @branchHint(.cold);
        if (op == '&') {
            if (b.word()) |bv| if (maskWord(a, bv)) |r| return fromWord(r);
            if (a.word()) |av| if (maskWord(b, av)) |r| return fromWord(r);
        }
        if (a.word()) |av| if (b.word()) |bv| if (wordOp(av, bv, op)) |r| return fromWord(r);
        var ba: [2]std.math.big.Limb = undefined;
        var bb: [2]std.math.big.Limb = undefined;
        const ma = a.view(&ba);
        const mb = b.view(&bb);
        var res = __ZBigInt.init(limbs()) catch unreachable;
        switch (op) {
            '&' => res.bitAnd(&ma, &mb) catch unreachable,
            // (Zig's `bitOr` gives a wrong result for a negative operand
            // of another length: `a | b` is `(a ^ b) + (a & b)`, two parts
            // with no bit in common, from `bitXor` and `bitAnd`.)
            '|' => if (ma.isPositive() and mb.isPositive()) {
                res.bitOr(&ma, &mb) catch unreachable;
            } else {
                var x = __ZBigInt.init(limbs()) catch unreachable;
                defer x.deinit();
                var n = __ZBigInt.init(limbs()) catch unreachable;
                defer n.deinit();
                x.bitXor(&ma, &mb) catch unreachable;
                n.bitAnd(&ma, &mb) catch unreachable;
                res.add(&x, &n) catch unreachable;
            },
            '^' => res.bitXor(&ma, &mb) catch unreachable,
            else => unreachable,
        }
        return fromManaged(&res);
    }
    inline fn bit_lshift(a: __ZSelf, b: __ZSelf) __ZSelf {
        if (((a.r | b.r) & 1) == 0) {
            const sh = b.small();
            if (@as(u64, @bitCast(sh)) < 63) {
                const r = @shlWithOverflow(a.r, @as(u6, @intCast(sh)));
                if (r[1] == 0) return .{ .r = r[0] };
            }
        }
        return shiftBig(a, b, true);
    }
    inline fn bit_rshift(a: __ZSelf, b: __ZSelf) __ZSelf {
        if (((a.r | b.r) & 1) == 0 and b.r >= 0) {
            const sh: u6 = @intCast(@min(b.small(), 63));
            return .{ .r = (a.r >> sh) & ~@as(i64, 1) };
        }
        return shiftBig(a, b, false);
    }
    inline fn bit_lshiftTry(a: __ZSelf, b: __ZSelf) __zy_RErr!__ZSelf {
        if (((a.r | b.r) & 1) == 0) {
            const sh = b.small();
            if (@as(u64, @bitCast(sh)) < 63) {
                const r = @shlWithOverflow(a.r, @as(u6, @intCast(sh)));
                if (r[1] == 0) return .{ .r = r[0] };
            }
        }
        return shiftBigTry(a, b, true);
    }
    inline fn bit_rshiftTry(a: __ZSelf, b: __ZSelf) __zy_RErr!__ZSelf {
        if (((a.r | b.r) & 1) == 0 and b.r >= 0) {
            const sh: u6 = @intCast(@min(b.small(), 63));
            return .{ .r = (a.r >> sh) & ~@as(i64, 1) };
        }
        return shiftBigTry(a, b, false);
    }
    noinline fn shiftBig(a: __ZSelf, b: __ZSelf, comptime left: bool) __ZSelf {
        @branchHint(.cold);
        if (comptime __zy_core_mode) {
            return shiftBigTry(a, b, left) catch @panic("ValueError: negative shift count");
        } else {
            return shiftBigTry(a, b, left) catch __zy_unhandled();
        }
    }
    noinline fn shiftBigTry(a: __ZSelf, b: __ZSelf, comptime left: bool) __zy_RErr!__ZSelf {
        @branchHint(.cold);
        const b_neg = if (b.isBig()) !b.bigPtr().isPositive() else b.small() < 0;
        if (b_neg) {
            if (comptime __zy_core_mode) @panic("ValueError: negative shift count") else return __zy_raise(__ZY_VALUE_ERROR, "negative shift count");
        }
        if (!a.isBig() and a.small() == 0) return fromI64(0);
        const a_neg = if (a.isBig()) !a.bigPtr().isPositive() else a.small() < 0;
        if (b.isBig()) {
            if (!left) return fromI64(if (a_neg) -1 else 0);
            if (comptime __zy_core_mode) @panic("OverflowError: too many digits in integer") else return __zy_raise(__ZY_OVERFLOW_ERROR, "too many digits in integer");
        }
        if (a.word()) |av| if (b.word()) |bv| if (wordOp(av, bv, if (left) '<' else '>')) |r| return fromWord(r);
        // (A word shifted left by less than a word: 128 bits at most.)
        if (left) if (a.word()) |av| if (b.word()) |bv| if (bv < 64) return fromWide(@as(u128, av) << @intCast(bv));
        const sh: u64 = @intCast(b.small());
        if (!left) {
            if (!a.isBig()) return fromI64(a.small() >> @as(u6, @intCast(@min(sh, 63))));
            if (sh >= a.bigPtr().bitCountAbs()) return fromI64(if (a_neg) -1 else 0);
        } else {
            if (sh > (1 << 28)) {
                if (comptime __zy_core_mode) @panic("OverflowError: too many digits in integer") else return __zy_raise(__ZY_OVERFLOW_ERROR, "too many digits in integer");
            }
        }
        var ba: [2]std.math.big.Limb = undefined;
        const ma = a.view(&ba);
        var res = __ZBigInt.init(limbs()) catch unreachable;
        if (left) {
            res.shiftLeft(&ma, @intCast(sh)) catch {
                res.deinit();
                if (comptime __zy_core_mode) @panic("MemoryError") else return __zy_raise(__ZY_MEMORY_ERROR, "");
            };
        } else {
            res.shiftRight(&ma, @intCast(sh)) catch unreachable;
        }
        return fromManaged(&res);
    }
    inline fn bit_not(a: __ZSelf) __ZSelf {
        // Python: ~x == -(x+1); on tagged (x << 1), (~x) << 1 == (~(x << 1)) ^ 1.
        if (!a.isBig()) return .{ .r = (~a.r) ^ 1 };
        return bitNotBig(a);
    }
    noinline fn bitNotBig(a: __ZSelf) __ZSelf {
        @branchHint(.cold);
        var ma = a.toTemp(); defer ma.deinit();
        var one = __ZBigInt.initSet(limbs(), 1) catch unreachable; defer one.deinit();
        var res = __ZBigInt.init(limbs()) catch unreachable;
        res.add(&ma, &one) catch unreachable;
        res.negate();
        return fromManaged(&res);
    }

    /// The value as an i64 for a native context (index, native list slot,
    /// count). Python raises OverflowError when an int is too large for
    /// such a context; reading the tagged word of a big int would silently
    /// produce garbage instead.
    /// The value in a fixed-width native integer (`i128`, `u64`, `i8`...);
    /// OverflowError when it does not fit.
    fn toFixed(self: __ZSelf, comptime T: type) T {
        if (!self.isBig()) return std.math.cast(T, self.small()) orelse @panic("OverflowError: int too large to convert to " ++ @typeName(T));
        return self.bigPtr().toInt(T) catch @panic("OverflowError: int too large to convert to " ++ @typeName(T));
    }
    inline fn toI64(self: __ZSelf) i64 {
        if (self.isBig()) return toI64Big(self);
        return self.small();
    }

    noinline fn toI64Big(self: __ZSelf) i64 {
        @branchHint(.cold);
        // A big int may still fit an i64 (it only exceeds the 63-bit small
        // encoding); anything wider is an error.
        return self.bigPtr().toInt(i64) catch @panic("OverflowError: Python int too large to convert to C ssize_t");
    }

    /// `a / b` of two ints, as Python's: of ints past a float's range
    /// too (`10**400 / 10**399` is 10.0), from a quotient of 64 bits
    /// scaled back by its power of two. (b is not 0: the caller checks.)
    inline fn truediv(a: __ZSelf, b: __ZSelf) f64 {
        // As CPython (`long_true_divide`): two ints a float holds exactly,
        // one division (correctly rounded); any other, the quotient of the
        // ints rounded once (`fa / fb` would round three times).
        const exact: i64 = 1 << 53;
        if (((a.r | b.r) & 1) == 0 and @abs(a.small()) <= exact and @abs(b.small()) <= exact)
            return @as(f64, @floatFromInt(a.small())) / @as(f64, @floatFromInt(b.small()));
        return truedivBig(a, b);
    }
    noinline fn truedivBig(a: __ZSelf, b: __ZSelf) f64 {
        @branchHint(.cold);
        var x = a.toTemp();
        defer x.deinit();
        var y = b.toTemp();
        defer y.deinit();
        const neg_res = x.isPositive() != y.isPositive() and !x.eqlZero();
        x.abs();
        y.abs();
        const e: i64 = @as(i64, @intCast(x.bitCountAbs())) - @as(i64, @intCast(y.bitCountAbs()));
        const shift: i64 = 64 - e;
        if (shift >= 0) x.shiftLeft(&x, @intCast(shift)) catch unreachable else y.shiftLeft(&y, @intCast(-shift)) catch unreachable;
        var q = __ZBigInt.init(limbs()) catch unreachable;
        defer q.deinit();
        var r = __ZBigInt.init(limbs()) catch unreachable;
        defer r.deinit();
        q.divTrunc(&r, &x, &y) catch unreachable;
        // A remainder left: a sticky low bit, so the rounding sees it.
        if (!r.eqlZero()) {
            q.shiftLeft(&q, 1) catch unreachable;
            q.addScalar(&q, 1) catch unreachable;
            const qf = q.toFloat(f64, .nearest_even)[0];
            const res = std.math.ldexp(qf, @intCast(std.math.clamp(-shift - 1, -100000, 100000)));
            if (std.math.isInf(res)) @panic("OverflowError: integer division result too large for a float");
            return if (neg_res) -res else res;
        }
        const qf = q.toFloat(f64, .nearest_even)[0];
        const res = std.math.ldexp(qf, @intCast(std.math.clamp(-shift, -100000, 100000)));
        if (std.math.isInf(res)) @panic("OverflowError: integer division result too large for a float");
        return if (neg_res) -res else res;
    }

    inline fn toF64(self: __ZSelf) f64 {
        if (self.isBig()) return toF64Big(self);
        return @floatFromInt(self.small());
    }
    noinline fn toF64Big(self: __ZSelf) f64 {
        @branchHint(.cold);
        return self.bigPtr().toFloat(f64, .nearest_even)[0];
    }

    /// Exact low 64 bits in two's complement (`self & 0xFFFFFFFFFFFFFFFF`).
    inline fn low64(self: __ZSelf) u64 {
        if (!self.isBig()) return @bitCast(self.small());
        return self.low64Big();
    }
    noinline fn low64Big(self: __ZSelf) u64 {
        @branchHint(.cold);
        const m = self.bigPtr();
        if (m.len() == 0) return 0;
        const lo: u64 = if (comptime @sizeOf(std.math.big.Limb) == 8)
            @intCast(m.limbs[0])
        else
            @as(u64, m.limbs[0]) | (if (m.len() > 1) (@as(u64, m.limbs[1]) << 32) else 0);
        return if (m.isPositive()) lo else (0 -% lo);
    }

    /// Zero-allocation masked 64-bit unsigned operations: `(a op b) & mask`
    /// for any `0 <= mask <= 2^64 - 1`. Exact Python two's-complement bits
    /// 0..63 without constructing an intermediate 128-bit big-int.
    inline fn shlMask64(a: __ZSelf, b: __ZSelf, mask: u64) __ZSelf {
        if (a.word()) |av| if (b.word()) |bv| {
            const r: u64 = if (bv >= 64) 0 else (av << @intCast(bv)) & mask;
            return fromWord(r);
        };
        return into("bit_and", a.bit_lshift(b), fromWord(mask));
    }
    inline fn mulMask64(a: __ZSelf, b: __ZSelf, mask: u64) __ZSelf {
        if (a.word()) |av| if (b.word()) |bv| return fromWord((av *% bv) & mask);
        return into("bit_and", a.mul(b), fromWord(mask));
    }
    inline fn addMask64(a: __ZSelf, b: __ZSelf, mask: u64) __ZSelf {
        if (a.word()) |av| if (b.word()) |bv| return fromWord((av +% bv) & mask);
        return into("bit_and", a.add(b), fromWord(mask));
    }
    inline fn subMask64(a: __ZSelf, b: __ZSelf, mask: u64) __ZSelf {
        if (a.word()) |av| if (b.word()) |bv| return fromWord((av -% bv) & mask);
        return into("bit_and", a.sub(b), fromWord(mask));
    }
    inline fn negMask64(a: __ZSelf, mask: u64) __ZSelf {
        if (a.word()) |av| return fromWord((0 -% av) & mask);
        return into("bit_and", a.neg(), fromWord(mask));
    }
    /// `u64 % ZyInt` and `u64 // ZyInt` without boxing `u64` when divisor > 0.
    inline fn modU64(av: u64, b: __ZSelf) __ZSelf {
        if (!b.isBig()) {
            const bs = b.small();
            if (bs > 0) return fromWord(av % @as(u64, @intCast(bs)));
        }
        return fromWord(av).mod(b);
    }
    inline fn floordivU64(av: u64, b: __ZSelf) __ZSelf {
        if (!b.isBig()) {
            const bs = b.small();
            if (bs > 0) return fromWord(av / @as(u64, @intCast(bs)));
        }
        return fromWord(av).floordiv(b);
    }

    fn format(self: __ZSelf, w: anytype) void {
        if (self.isBig()) {
            const s = self.bigPtr().toString(alloc(), 10, .lower) catch return;
            defer alloc().free(s);
            w.writeAll(s);
        } else {
            const v = self.small();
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
    }
};
inline fn __zy_u64_shl(a: u64, b: u64) u64 {
    return if (b >= 64) 0 else a << @intCast(b);
}
inline fn __zy_u64_shr(a: u64, b: u64) u64 {
    return if (b >= 64) 0 else a >> @intCast(b);
}

