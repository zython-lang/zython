// ---- `_zybz2`: the bzip2 format, for stdlib/bz2.py ----
//
// Burrows-Wheeler blocks with move-to-front, run-length and Huffman coding,
// as bzip2 writes them: anything `bzip2` produces decompresses here, and
// what this writes, `bzip2 -d` reads.

const __ZY_BZ_BLOCK_MAGIC: u64 = 0x314159265359;
const __ZY_BZ_END_MAGIC: u64 = 0x177245385090;
const __ZY_BZ_MAX_GROUPS = 6;
const __ZY_BZ_MAX_ALPHA = 258;
const __ZY_BZ_GROUP_SIZE = 50;

var __zy_bz_crc_table: ?[256]u32 = null;
fn __zy_bz_crc_tab() *const [256]u32 {
    if (__zy_bz_crc_table == null) {
        var t: [256]u32 = undefined;
        for (&t, 0..) |*e, i| {
            var c: u32 = @as(u32, @intCast(i)) << 24;
            for (0..8) |_| c = if (c & 0x80000000 != 0) (c << 1) ^ 0x04C11DB7 else c << 1;
            e.* = c;
        }
        __zy_bz_crc_table = t;
    }
    return &__zy_bz_crc_table.?;
}
fn __zy_bz_crc_update(crc: u32, b: u8) u32 {
    return (crc << 8) ^ __zy_bz_crc_tab()[@as(u8, @truncate(crc >> 24)) ^ b];
}

const __ZyBzWriter = struct {
    out: std.ArrayList(u8) = .empty,
    acc: u64 = 0,
    n: u6 = 0,
    fn bits(w: *__ZyBzWriter, v: u64, count: u6) void {
        var c = count;
        while (c > 0) {
            const take: u6 = @min(c, 8);
            c -= take;
            const part: u64 = (v >> c) & ((@as(u64, 1) << take) - 1);
            w.acc = (w.acc << take) | part;
            w.n += take;
            while (w.n >= 8) {
                w.n -= 8;
                w.out.append(__zy_str_alloc(), @truncate(w.acc >> w.n)) catch @panic("MemoryError");
            }
        }
    }
    fn flush(w: *__ZyBzWriter) void {
        if (w.n > 0) {
            w.out.append(__zy_str_alloc(), @truncate(w.acc << (8 - w.n))) catch @panic("MemoryError");
            w.n = 0;
        }
    }
};

/// Code lengths (at most `limit` bits) for the symbol frequencies.
fn __zy_bz_code_lengths(freq_in: []const u32, lens: []u8, limit: u8) void {
    const n = freq_in.len;
    var freq: [__ZY_BZ_MAX_ALPHA]u64 = undefined;
    for (0..n) |i| freq[i] = @max(freq_in[i], 1);
    while (true) {
        // Huffman by repeatedly merging the two lightest nodes.
        var weight: [2 * __ZY_BZ_MAX_ALPHA]u64 = undefined;
        var parent: [2 * __ZY_BZ_MAX_ALPHA]i32 = undefined;
        var alive: [2 * __ZY_BZ_MAX_ALPHA]bool = undefined;
        for (0..n) |i| {
            weight[i] = freq[i];
            parent[i] = -1;
            alive[i] = true;
        }
        var nodes = n;
        while (true) {
            var a: ?usize = null;
            var b: ?usize = null;
            for (0..nodes) |i| {
                if (!alive[i]) continue;
                if (a == null or weight[i] < weight[a.?]) {
                    b = a;
                    a = i;
                } else if (b == null or weight[i] < weight[b.?]) b = i;
            }
            if (b == null) break;
            weight[nodes] = weight[a.?] + weight[b.?];
            parent[nodes] = -1;
            alive[nodes] = true;
            alive[a.?] = false;
            alive[b.?] = false;
            parent[a.?] = @intCast(nodes);
            parent[b.?] = @intCast(nodes);
            nodes += 1;
        }
        var too_long = false;
        for (0..n) |i| {
            var d: u8 = 0;
            var k: i32 = parent[i];
            while (k >= 0) : (k = parent[@intCast(k)]) d += 1;
            if (d == 0) d = 1;
            lens[i] = d;
            if (d > limit) too_long = true;
        }
        if (!too_long) return;
        for (0..n) |i| freq[i] = 1 + freq[i] / 2;
    }
}

fn __zy_bz_cyclic_sort(block: []const u8, sa: []u32) void {
    const n = block.len;
    const a = __zy_str_alloc();
    const rank = a.alloc(u32, n) catch @panic("MemoryError");
    defer a.free(rank);
    const tmp = a.alloc(u32, n) catch @panic("MemoryError");
    defer a.free(tmp);
    for (0..n) |i| {
        sa[i] = @intCast(i);
        rank[i] = block[i];
    }
    var k: usize = 1;
    while (true) {
        const Ctx = struct {
            rank: []const u32,
            k: usize,
            n: usize,
            fn lt(c: @This(), x: u32, y: u32) bool {
                if (c.rank[x] != c.rank[y]) return c.rank[x] < c.rank[y];
                return c.rank[(x + c.k) % c.n] < c.rank[(y + c.k) % c.n];
            }
        };
        const ctx = Ctx{ .rank = rank, .k = k, .n = n };
        std.sort.pdq(u32, sa, ctx, Ctx.lt);
        tmp[sa[0]] = 0;
        for (1..n) |i| tmp[sa[i]] = tmp[sa[i - 1]] + @intFromBool(Ctx.lt(ctx, sa[i - 1], sa[i]));
        @memcpy(rank, tmp);
        if (rank[sa[n - 1]] == n - 1 or k >= n) break;
        k *= 2;
    }
}

fn __zy_bz_write_block(w: *__ZyBzWriter, block: []const u8, crc: u32) void {
    const a = __zy_str_alloc();
    const n = block.len;
    // Burrows-Wheeler: the last column of the sorted rotations.
    const sa = a.alloc(u32, n) catch @panic("MemoryError");
    defer a.free(sa);
    __zy_bz_cyclic_sort(block, sa);
    var orig: u32 = 0;
    const last = a.alloc(u8, n) catch @panic("MemoryError");
    defer a.free(last);
    for (0..n) |i| {
        if (sa[i] == 0) orig = @intCast(i);
        last[i] = block[(sa[i] + n - 1) % n];
    }
    // The bytes in use and their order.
    var in_use = [_]bool{false} ** 256;
    for (block) |b| in_use[b] = true;
    var unseq_to_seq: [256]u8 = undefined;
    var n_in_use: usize = 0;
    for (0..256) |i| if (in_use[i]) {
        unseq_to_seq[i] = @intCast(n_in_use);
        n_in_use += 1;
    };
    const alpha = n_in_use + 2;
    const eob: u16 = @intCast(n_in_use + 1);
    // Move-to-front, with the runs of zeros as RUNA/RUNB.
    var syms = std.ArrayList(u16).empty;
    defer syms.deinit(a);
    var mtf: [256]u8 = undefined;
    for (0..n_in_use) |i| mtf[i] = @intCast(i);
    var zrun: u32 = 0;
    const flushRun = struct {
        fn f(list: *std.ArrayList(u16), al: std.mem.Allocator, z_in: u32) void {
            var z = z_in - 1;
            while (true) {
                list.append(al, @intCast(z & 1)) catch @panic("MemoryError");
                if (z < 2) break;
                z = (z - 2) / 2;
            }
        }
    }.f;
    for (last) |b| {
        const s = unseq_to_seq[b];
        var j: usize = 0;
        while (mtf[j] != s) j += 1;
        if (j == 0) {
            zrun += 1;
            continue;
        }
        if (zrun > 0) {
            flushRun(&syms, a, zrun);
            zrun = 0;
        }
        var k = j;
        while (k > 0) : (k -= 1) mtf[k] = mtf[k - 1];
        mtf[0] = s;
        syms.append(a, @intCast(j + 1)) catch @panic("MemoryError");
    }
    if (zrun > 0) flushRun(&syms, a, zrun);
    syms.append(a, eob) catch @panic("MemoryError");
    // One Huffman table (written twice: the format wants at least two).
    var freq = [_]u32{0} ** __ZY_BZ_MAX_ALPHA;
    for (syms.items) |s| freq[s] += 1;
    var lens: [__ZY_BZ_MAX_ALPHA]u8 = undefined;
    __zy_bz_code_lengths(freq[0..alpha], lens[0..alpha], 17);
    var codes: [__ZY_BZ_MAX_ALPHA]u32 = undefined;
    {
        var code: u32 = 0;
        var l: u8 = 1;
        while (l <= 20) : (l += 1) {
            for (0..alpha) |i| if (lens[i] == l) {
                codes[i] = code;
                code += 1;
            };
            code <<= 1;
        }
    }
    // Header.
    w.bits(__ZY_BZ_BLOCK_MAGIC, 48);
    w.bits(crc, 32);
    w.bits(0, 1);
    w.bits(orig, 24);
    var used16: u16 = 0;
    for (0..16) |i| {
        for (0..16) |j| if (in_use[i * 16 + j]) {
            used16 |= @as(u16, 1) << @intCast(15 - i);
        };
    }
    w.bits(used16, 16);
    for (0..16) |i| if (used16 & (@as(u16, 1) << @intCast(15 - i)) != 0) {
        var m: u16 = 0;
        for (0..16) |j| if (in_use[i * 16 + j]) {
            m |= @as(u16, 1) << @intCast(15 - j);
        };
        w.bits(m, 16);
    };
    const n_groups = 2;
    const n_sel = (syms.items.len + __ZY_BZ_GROUP_SIZE - 1) / __ZY_BZ_GROUP_SIZE;
    w.bits(n_groups, 3);
    w.bits(n_sel, 15);
    for (0..n_sel) |_| w.bits(0, 1);
    for (0..n_groups) |_| {
        var cur: u8 = lens[0];
        w.bits(cur, 5);
        for (0..alpha) |i| {
            while (cur < lens[i]) : (cur += 1) w.bits(2, 2);
            while (cur > lens[i]) : (cur -= 1) w.bits(3, 2);
            w.bits(0, 1);
        }
    }
    for (syms.items) |s| w.bits(codes[s], @intCast(lens[s]));
}

fn __zy__zybz2_compress(data: ZyBytes, level_in: i64) ZyBytes {
    const level: usize = @intCast(std.math.clamp(level_in, 1, 9));
    const max_block = level * 100000 - 19;
    var w = __ZyBzWriter{};
    w.bits('B', 8);
    w.bits('Z', 8);
    w.bits('h', 8);
    w.bits('0' + @as(u8, @intCast(level)), 8);
    var combined: u32 = 0;
    const a = __zy_str_alloc();
    var block = std.ArrayList(u8).empty;
    defer block.deinit(a);
    const src = data.data;
    var i: usize = 0;
    while (i < src.len) {
        block.clearRetainingCapacity();
        var crc: u32 = 0xFFFFFFFF;
        // The first run-length stage: four equal bytes and then a count.
        while (i < src.len and block.items.len + 5 <= max_block) {
            const b = src[i];
            var run: usize = 1;
            while (i + run < src.len and src[i + run] == b and run < 255 + 4) run += 1;
            for (0..run) |_| crc = __zy_bz_crc_update(crc, b);
            if (run >= 4) {
                block.appendNTimes(a, b, 4) catch @panic("MemoryError");
                block.append(a, @intCast(run - 4)) catch @panic("MemoryError");
            } else block.appendNTimes(a, b, run) catch @panic("MemoryError");
            i += run;
        }
        crc = ~crc;
        combined = ((combined << 1) | (combined >> 31)) ^ crc;
        __zy_bz_write_block(&w, block.items, crc);
    }
    w.bits(__ZY_BZ_END_MAGIC, 48);
    w.bits(combined, 32);
    w.flush();
    return ZyBytes.fromSlice(w.out.items);
}

const __ZyBzReader = struct {
    data: []const u8,
    pos: usize = 0,
    acc: u64 = 0,
    n: u6 = 0,
    fn bits(r: *__ZyBzReader, count: u6) error{EndOfStream}!u32 {
        while (r.n < count) {
            if (r.pos >= r.data.len) return error.EndOfStream;
            r.acc = (r.acc << 8) | r.data[r.pos];
            r.pos += 1;
            r.n += 8;
        }
        r.n -= count;
        return @truncate((r.acc >> r.n) & ((@as(u64, 1) << count) - 1));
    }
    fn bit(r: *__ZyBzReader) error{EndOfStream}!u32 {
        return r.bits(1);
    }
    fn align8(r: *__ZyBzReader) void {
        r.n -= r.n % 8;
    }
};

const __ZyBzError = error{ EndOfStream, Invalid, BadCrc };

/// One stream (from its "BZh" header), appended to `out`.
fn __zy_bz_decode_stream(r: *__ZyBzReader, out: *std.ArrayList(u8)) __ZyBzError!void {
    const a = __zy_str_alloc();
    if (try r.bits(8) != 'B' or try r.bits(8) != 'Z' or try r.bits(8) != 'h') return error.Invalid;
    const lv = try r.bits(8);
    if (lv < '1' or lv > '9') return error.Invalid;
    const max_block: usize = (lv - '0') * 100000;
    var combined: u32 = 0;
    const tt = a.alloc(u32, max_block) catch @panic("MemoryError");
    defer a.free(tt);
    const ll = a.alloc(u8, max_block) catch @panic("MemoryError");
    defer a.free(ll);
    while (true) {
        const magic = (@as(u64, try r.bits(24)) << 24) | try r.bits(24);
        if (magic == __ZY_BZ_END_MAGIC) {
            const want = try r.bits(32);
            if (want != combined) return error.BadCrc;
            r.align8();
            return;
        }
        if (magic != __ZY_BZ_BLOCK_MAGIC) return error.Invalid;
        const want_crc = try r.bits(32);
        if (try r.bit() != 0) return error.Invalid; // randomised blocks: obsolete
        const orig = try r.bits(24);
        var in_use = [_]bool{false} ** 256;
        const used16 = try r.bits(16);
        for (0..16) |i| if (used16 & (@as(u32, 1) << @intCast(15 - i)) != 0) {
            const m = try r.bits(16);
            for (0..16) |j| if (m & (@as(u32, 1) << @intCast(15 - j)) != 0) {
                in_use[i * 16 + j] = true;
            };
        };
        var seq_to_unseq: [256]u8 = undefined;
        var n_in_use: usize = 0;
        for (0..256) |i| if (in_use[i]) {
            seq_to_unseq[n_in_use] = @intCast(i);
            n_in_use += 1;
        };
        if (n_in_use == 0) return error.Invalid;
        const alpha = n_in_use + 2;
        const n_groups = try r.bits(3);
        if (n_groups < 2 or n_groups > __ZY_BZ_MAX_GROUPS) return error.Invalid;
        const n_sel = try r.bits(15);
        if (n_sel == 0) return error.Invalid;
        const sels = a.alloc(u8, n_sel) catch @panic("MemoryError");
        defer a.free(sels);
        {
            var pos: [__ZY_BZ_MAX_GROUPS]u8 = .{ 0, 1, 2, 3, 4, 5 };
            for (0..n_sel) |i| {
                var j: usize = 0;
                while (try r.bit() == 1) {
                    j += 1;
                    if (j >= n_groups) return error.Invalid;
                }
                const v = pos[j];
                while (j > 0) : (j -= 1) pos[j] = pos[j - 1];
                pos[0] = v;
                sels[i] = v;
            }
        }
        // The code lengths of each table, and its canonical decoder.
        var lens: [__ZY_BZ_MAX_GROUPS][__ZY_BZ_MAX_ALPHA]u8 = undefined;
        var first_code: [__ZY_BZ_MAX_GROUPS][22]u32 = undefined;
        var first_idx: [__ZY_BZ_MAX_GROUPS][22]u32 = undefined;
        var count: [__ZY_BZ_MAX_GROUPS][22]u32 = undefined;
        var perm: [__ZY_BZ_MAX_GROUPS][__ZY_BZ_MAX_ALPHA]u16 = undefined;
        for (0..n_groups) |g| {
            var cur: i32 = @intCast(try r.bits(5));
            for (0..alpha) |i| {
                while (true) {
                    if (cur < 1 or cur > 20) return error.Invalid;
                    if (try r.bit() == 0) break;
                    if (try r.bit() == 0) cur += 1 else cur -= 1;
                }
                lens[g][i] = @intCast(cur);
            }
            @memset(&count[g], 0);
            for (0..alpha) |i| count[g][lens[g][i]] += 1;
            var pp: u32 = 0;
            var l: usize = 1;
            while (l <= 20) : (l += 1) {
                first_idx[g][l] = pp;
                for (0..alpha) |i| if (lens[g][i] == l) {
                    perm[g][pp] = @intCast(i);
                    pp += 1;
                };
            }
            first_code[g][1] = 0;
            l = 2;
            while (l <= 20) : (l += 1) first_code[g][l] = (first_code[g][l - 1] + count[g][l - 1]) << 1;
        }
        // The symbols, undoing move-to-front and the zero runs.
        var mtf: [256]u8 = undefined;
        for (0..256) |i| mtf[i] = @intCast(i);
        var counts = [_]u32{0} ** 256;
        var nblock: usize = 0;
        var run: u32 = 0;
        var run_w: u32 = 1;
        var sel_i: usize = 0;
        var left: usize = 0;
        var g: usize = 0;
        while (true) {
            if (left == 0) {
                if (sel_i >= n_sel) return error.Invalid;
                g = sels[sel_i];
                sel_i += 1;
                left = __ZY_BZ_GROUP_SIZE;
            }
            left -= 1;
            var code: u32 = 0;
            var l: usize = 1;
            const sym: u16 = while (l <= 20) : (l += 1) {
                code = (code << 1) | try r.bit();
                if (count[g][l] > 0 and code >= first_code[g][l] and code - first_code[g][l] < count[g][l])
                    break perm[g][first_idx[g][l] + code - first_code[g][l]];
            } else return error.Invalid;
            if (sym <= 1) {
                run += run_w << @intCast(sym);
                run_w <<= 1;
                if (run > max_block) return error.Invalid;
                continue;
            }
            if (run > 0) {
                const b = seq_to_unseq[mtf[0]];
                if (nblock + run > max_block) return error.Invalid;
                @memset(ll[nblock .. nblock + run], b);
                counts[b] += run;
                nblock += run;
                run = 0;
                run_w = 1;
            }
            if (sym == alpha - 1) break;
            const j: usize = sym - 1;
            if (j >= n_in_use) return error.Invalid;
            const v = mtf[j];
            var k = j;
            while (k > 0) : (k -= 1) mtf[k] = mtf[k - 1];
            mtf[0] = v;
            const b = seq_to_unseq[v];
            if (nblock >= max_block) return error.Invalid;
            ll[nblock] = b;
            counts[b] += 1;
            nblock += 1;
        }
        if (orig >= nblock) return error.Invalid;
        // Inverse Burrows-Wheeler.
        var cf: [256]u32 = undefined;
        var sum: u32 = 0;
        for (0..256) |i| {
            cf[i] = sum;
            sum += counts[i];
        }
        for (0..nblock) |i| {
            tt[cf[ll[i]]] = @intCast(i);
            cf[ll[i]] += 1;
        }
        // Undo the first run-length stage while walking the block.
        var crc: u32 = 0xFFFFFFFF;
        var p = tt[orig];
        var last: i32 = -1;
        var same: u32 = 0;
        var k: usize = 0;
        while (k < nblock) : (k += 1) {
            const b = ll[p];
            p = tt[p];
            if (same == 4) {
                for (0..b) |_| {
                    out.append(a, @intCast(last)) catch @panic("MemoryError");
                    crc = __zy_bz_crc_update(crc, @intCast(last));
                }
                same = 0;
                last = -1;
                continue;
            }
            if (b == last) same += 1 else {
                same = 1;
                last = b;
            }
            out.append(a, b) catch @panic("MemoryError");
            crc = __zy_bz_crc_update(crc, b);
        }
        crc = ~crc;
        if (crc != want_crc) return error.BadCrc;
        combined = ((combined << 1) | (combined >> 31)) ^ crc;
    }
}

/// Every stream in `data`, one after another. Raises ValueError (made
/// `OSError` by stdlib/bz2.py) on damaged data and EOFError on short data.
fn __zy__zybz2_decompress_try(data: ZyBytes) __zy_RErr!ZyBytes {
    var out = std.ArrayList(u8).empty;
    var r = __ZyBzReader{ .data = data.data };
    while (r.pos < data.data.len) {
        __zy_bz_decode_stream(&r, &out) catch |e| return switch (e) {
            error.EndOfStream => __zy_raise(__ZY_EOF_ERROR, "Compressed file ended before the end-of-stream marker was reached"),
            else => __zy_raise(__ZY_VALUE_ERROR, "Invalid data stream"),
        };
    }
    return ZyBytes.fromSlice(out.items);
}
fn __zy__zybz2_decompress(data: ZyBytes) ZyBytes {
    return __zy__zybz2_decompress_try(data) catch __zy_unhandled();
}

/// The bytes the first complete stream of `data` takes (0 if incomplete).
fn __zy__zybz2_stream_len(data: ZyBytes) ZyInt {
    var out = std.ArrayList(u8).empty;
    defer out.deinit(__zy_str_alloc());
    var r = __ZyBzReader{ .data = data.data };
    __zy_bz_decode_stream(&r, &out) catch return ZyInt.fromI64(0);
    return ZyInt.fromI64(@intCast(r.pos - r.n / 8));
}
