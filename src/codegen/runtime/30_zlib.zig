// ---- `_zyzlib`: deflate for stdlib/zlib.py and gzip.py ----
//
// The streams are the ones `std.compress.flate` writes and reads: raw
// deflate, the zlib container (RFC 1950) or the gzip one (RFC 1952). The
// checksums are computed here so that a running value can be carried
// across calls, as `zlib.crc32(data, value)` does.

/// 0 raw, 1 zlib, 2 gzip.
fn __zy_zlib_container(c: i64) std.compress.flate.Container {
    return switch (c) {
        0 => .raw,
        2 => .gzip,
        else => .zlib,
    };
}

fn __zy_zlib_opts(level: i64) std.compress.flate.Compress.Options {
    const F = std.compress.flate.Compress.Options;
    return switch (level) {
        0, 1 => F.level_1,
        2 => F.level_2,
        3 => F.level_3,
        4 => F.level_4,
        5 => F.level_5,
        7 => F.level_7,
        8 => F.level_8,
        9 => F.level_9,
        else => F.level_6,
    };
}

fn __zy__zyzlib_compress_try(data: ZyBytes, level: i64, container: i64) __zy_RErr!ZyBytes {
    if (level < -1 or level > 9) return __zy_raise(__ZY_VALUE_ERROR, "Bad compression level");
    const a = __zy_str_alloc();
    var out = std.Io.Writer.Allocating.initCapacity(a, data.data.len / 2 + 64) catch @panic("MemoryError");
    const window = a.alloc(u8, std.compress.flate.max_window_len) catch @panic("MemoryError");
    defer a.free(window);
    var c = std.compress.flate.Compress.init(&out.writer, window, __zy_zlib_container(container), __zy_zlib_opts(level)) catch @panic("MemoryError");
    c.writer.writeAll(data.data) catch @panic("MemoryError");
    c.finish() catch @panic("MemoryError");
    return ZyBytes.fromSlice(out.written());
}
fn __zy__zyzlib_compress(data: ZyBytes, level: i64, container: i64) ZyBytes {
    return __zy__zyzlib_compress_try(data, level, container) catch __zy_unhandled();
}

/// What is wrong with a stream's first two bytes, as zlib checks them (the
/// decoder checks less: `xy` passes it), or null; `code` is zlib's.
fn __zy_zlib_header_error(container: i64, h: []const u8, code: *i64) ?[]const u8 {
    code.* = -3;
    if (h.len < 2) return null;
    switch (container) {
        1 => {
            if ((@as(u16, h[0]) << 8 | h[1]) % 31 != 0) return "incorrect header check";
            if (h[0] & 0x0f != 8) return "unknown compression method";
            if (h[0] >> 4 > 7) return "invalid window size";
            if (h[1] & 0x20 != 0) {
                code.* = 2; // Z_NEED_DICT
                return "";
            }
        },
        2 => {
            if (h[0] != 0x1f or h[1] != 0x8b) return "incorrect header check";
            if (h.len >= 3 and h[2] != 8) return "unknown compression method";
        },
        else => {},
    }
    return null;
}

fn __zy_zlib_header_raise(what: []const u8, code: i64) __zy_RErr {
    const msg = if (what.len == 0)
        std.fmt.allocPrint(__zy_str_alloc(), "Error {d} while decompressing data", .{code})
    else
        std.fmt.allocPrint(__zy_str_alloc(), "Error {d} while decompressing data: {s}", .{ code, what });
    return __zy_raise(__ZY_VALUE_ERROR, msg catch "Error -3 while decompressing data");
}

// The decoder reads past what it is given: a symbol near the end is looked
// up with zero bits after it, and `tossBitsShort` lets it consume those
// (it checks `bufferedLen*8 + consumed_bits`, not `-`), after which it
// underflows. So its input ends with `__zy_inflate_pad` zero bytes, and a
// result that reached them, or an error taken within 3 bytes of them (a
// symbol is found from at most 22 bits ahead), is the end of the input,
// not of the stream. A call writes at most `__zy_inflate_step` bytes, each
// from at most 2 bytes of input (a match: 48 bits for 3 or more), after a
// block header of at most ~300: it never reads past the zeros.
const __zy_inflate_step = 4096;
const __zy_inflate_pad = 2 * __zy_inflate_step + 512;
/// Where the decoder is in its input, in bits.
fn __zy_inflate_pos(in: *const std.Io.Reader, d: *const std.compress.flate.Decompress) usize {
    return in.seek * 8 + d.consumed_bits;
}

/// The data a complete stream holds. An incomplete or damaged one raises
/// ValueError (stdlib/zlib.py turns it into `zlib.error`).
fn __zy__zyzlib_decompress_try(data: ZyBytes, container: i64) __zy_RErr!ZyBytes {
    const a = __zy_str_alloc();
    var hcode: i64 = 0;
    if (__zy_zlib_header_error(container, data.data, &hcode)) |what| return __zy_zlib_header_raise(what, hcode);
    const padded = a.alloc(u8, data.data.len + __zy_inflate_pad) catch @panic("MemoryError");
    defer a.free(padded);
    @memcpy(padded[0..data.data.len], data.data);
    @memset(padded[data.data.len..], 0);
    const end_bits = data.data.len * 8;
    var in: std.Io.Reader = .fixed(padded);
    var out = std.Io.Writer.Allocating.initCapacity(a, data.data.len * 3 + 64) catch @panic("MemoryError");
    var d: std.compress.flate.Decompress = .init(&in, __zy_zlib_container(container), &.{});
    const incomplete = "Error -5 while decompressing data: incomplete or truncated stream";
    while (true) {
        _ = d.reader.stream(&out.writer, .limited(__zy_inflate_step)) catch |err| {
            if (err == error.EndOfStream) break; // (the trailer was read)
            if (__zy_inflate_pos(&in, &d) + 24 > end_bits) return __zy_raise(__ZY_VALUE_ERROR, incomplete);
            const what: []const u8 = if (d.err) |e| switch (e) {
                error.EndOfStream => "incomplete or truncated stream",
                error.BadGzipHeader, error.BadZlibHeader => "incorrect header check",
                error.WrongGzipChecksum, error.WrongZlibChecksum => "incorrect data check",
                error.WrongGzipSize => "incorrect length check",
                else => "invalid stored block lengths",
            } else "invalid stored block lengths";
            const code: i64 = if (d.err != null and d.err.? == error.EndOfStream) -5 else -3;
            return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(a, "Error {d} while decompressing data: {s}", .{ code, what }) catch "Error -3 while decompressing data");
        };
        if (__zy_inflate_pos(&in, &d) > end_bits) return __zy_raise(__ZY_VALUE_ERROR, incomplete);
    }
    // The trailer checks what came out.
    switch (d.container_metadata) {
        .zlib => |m| if (m.adler != std.hash.Adler32.hash(out.written())) return __zy_inflate_error("incorrect data check"),
        .gzip => |m| {
            if (m.crc != std.hash.Crc32.hash(out.written())) return __zy_inflate_error("incorrect data check");
            if (m.count != @as(u32, @truncate(out.written().len))) return __zy_inflate_error("incorrect length check");
        },
        .raw => {},
    }
    return ZyBytes.fromSlice(out.written());
}
fn __zy__zyzlib_decompress(data: ZyBytes, container: i64) ZyBytes {
    return __zy__zyzlib_decompress_try(data, container) catch __zy_unhandled();
}

// ---- A stream inflated as its data comes (`decompressobj`,
// `_ZlibDecompressor`): what each call's input lets out, as zlib gives it.

const __ZyInflate = struct {
    /// What came in and the decoder has not let go of yet (`in` reads it).
    in_buf: std.ArrayList(u8) = .empty,
    in: std.Io.Reader = .fixed(&.{}),
    /// What came out, the last `history_len` bytes of it at least (the
    /// matches copy from there); `out_end` is where the next byte goes.
    window: []u8 = &.{},
    out_end: usize = 0,
    d: std.compress.flate.Decompress = undefined,
    /// The checksum of what came out and its length, for the container's
    /// trailer.
    crc: std.hash.Crc32 = .init(),
    adler: std.hash.Adler32 = .{},
    out_len: u64 = 0,
    /// 0 raw, 1 zlib, 2 gzip (`__zy_zlib_container`).
    container: i64 = 1,
    /// What came out past a call's `max_length` (a match it cut): the next
    /// call's first bytes.
    pending: std.ArrayList(u8) = .empty,
    done: bool = false,
    /// The input a call limited by `max_length` left unseen (`unconsumed_tail`).
    tail: []const u8 = &.{},
};
/// By number (`inflate_new`), until the stream ends or is dropped.
var __zy_inflaters: std.ArrayList(?*__ZyInflate) = .empty;

fn __zy__zyzlib_inflate_new(container: i64) ZyInt {
    const a = std.heap.c_allocator;
    const z = a.create(__ZyInflate) catch @panic("MemoryError");
    z.* = .{ .container = container };
    z.window = a.alloc(u8, std.compress.flate.max_window_len) catch @panic("MemoryError");
    z.in = .fixed(z.in_buf.items);
    // (No buffer of its own: it writes where each call says, `window`.)
    z.d = .init(&z.in, __zy_zlib_container(container), &.{});
    __zy_inflaters.append(a, z) catch @panic("MemoryError");
    return ZyInt.fromI64(@intCast(__zy_inflaters.items.len - 1));
}

fn __zy_inflater(id: i64) ?*__ZyInflate {
    if (id < 0 or id >= __zy_inflaters.items.len) return null;
    return __zy_inflaters.items[@intCast(id)];
}

fn __zy_inflate_error(what: []const u8) __zy_RErr {
    return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "Error -3 while decompressing data: {s}", .{what}) catch "Error -3 while decompressing data");
}

/// `data` added to the stream, and what it lets out (at most `max_length`
/// bytes when that is above 0; the input it then leaves unseen is the
/// tail, `inflate_tail`). The decoder writes at most a call's number of
/// bytes into the window; a call the input does not finish is undone (the
/// decoder's state, where it read and where it wrote are the ones from
/// before it) and a smaller one is tried, so all that the data decides
/// comes out, as zlib's `inflate` gives it.
fn __zy__zyzlib_inflate_try(id: i64, data: ZyBytes, max_length: i64) __zy_RErr!ZyBytes {
    const a = std.heap.c_allocator;
    const flate = std.compress.flate;
    const z = __zy_inflater(id) orelse return ZyBytes.fromSlice("");
    z.tail = &.{};
    var out = std.ArrayList(u8).empty;
    defer out.deinit(a);
    if (z.pending.items.len > 0) {
        const n = if (max_length > 0) @min(z.pending.items.len, @as(usize, @intCast(max_length))) else z.pending.items.len;
        out.appendSlice(a, z.pending.items[0..n]) catch @panic("MemoryError");
        z.pending.replaceRange(a, 0, n, &.{}) catch @panic("MemoryError");
    }
    if (z.done) {
        z.in_buf.appendSlice(a, data.data) catch @panic("MemoryError");
        z.in.buffer = z.in_buf.items;
        z.in.end = z.in_buf.items.len;
        return ZyBytes.fromSlice(__zy_str_alloc().dupe(u8, out.items) catch @panic("MemoryError"));
    }
    // (What the decoder let go of goes first, when it is much.)
    if (z.in.seek > 65536) {
        const keep = z.in_buf.items[z.in.seek..];
        std.mem.copyForwards(u8, z.in_buf.items[0..keep.len], keep);
        z.in_buf.items.len = keep.len;
        z.in.seek = 0;
    }
    z.in_buf.appendSlice(a, data.data) catch @panic("MemoryError");
    if (z.d.state == .protocol_header and z.in.seek == 0) {
        var hcode: i64 = 0;
        if (__zy_zlib_header_error(z.container, z.in_buf.items, &hcode)) |what| return __zy_zlib_header_raise(what, hcode);
    }
    // (The zero bytes after the input while the decoder runs.)
    var real_end = z.in_buf.items.len;
    z.in_buf.appendNTimes(a, 0, __zy_inflate_pad) catch @panic("MemoryError");
    z.in.buffer = z.in_buf.items;
    z.in.end = z.in_buf.items.len;
    defer {
        z.in_buf.items.len = real_end;
        z.in.buffer = z.in_buf.items;
        z.in.end = real_end;
    }
    const most: usize = __zy_inflate_step;
    var want: usize = most;
    var whole = false; // (a match is written whole, past `max_length` if it must)
    while (max_length <= 0 or out.items.len < @as(usize, @intCast(max_length))) {
        if (max_length > 0 and !whole) want = @min(want, @as(usize, @intCast(max_length)) - out.items.len);
        whole = false;
        // Room for `want` bytes, the history kept before them.
        if (z.window.len - z.out_end < want) {
            const keep = z.window[z.out_end - flate.history_len .. z.out_end];
            std.mem.copyForwards(u8, z.window[0..keep.len], keep);
            z.out_end = keep.len;
        }
        var w: std.Io.Writer = .{
            .buffer = z.window,
            .end = z.out_end,
            .vtable = &.{ .drain = std.Io.Writer.unreachableDrain, .rebase = std.Io.Writer.unreachableRebase },
        };
        const saved_d = z.d;
        const saved_seek = z.in.seek;
        var n_opt: ?usize = z.d.reader.stream(&w, .limited(want)) catch |err| blk: {
            if (err == error.EndOfStream) {
                // The trailer was read: what came out is checked by it.
                switch (z.d.container_metadata) {
                    .zlib => |m| if (m.adler != z.adler.adler) return __zy_inflate_error("incorrect data check"),
                    .gzip => |m| {
                        if (m.crc != z.crc.final()) return __zy_inflate_error("incorrect data check");
                        if (m.count != @as(u32, @truncate(z.out_len))) return __zy_inflate_error("incorrect length check");
                    },
                    .raw => {},
                }
                z.done = true;
                break;
            }
            if (__zy_inflate_pos(&z.in, &z.d) + 24 > real_end * 8) break :blk null;
            return __zy_inflate_error(if (z.d.err) |e| switch (e) {
                error.BadGzipHeader, error.BadZlibHeader => "incorrect header check",
                error.InvalidMatch => "invalid distance too far back",
                error.InvalidBlockType => "invalid block type",
                error.InvalidCode => "invalid code lengths set",
                else => "invalid stored block lengths",
            } else "invalid stored block lengths");
        };
        // (What read past the input is undone too.)
        if (n_opt != null and __zy_inflate_pos(&z.in, &z.d) > real_end * 8) n_opt = null;
        const n = n_opt orelse {
            z.d = saved_d;
            z.d.err = null;
            z.in.seek = saved_seek;
            // (A match waiting to be written comes out whole or not at all.)
            const match_len: usize = switch (z.d.state) {
                .fixed_block_match, .dynamic_block_match => |len| len,
                else => 0,
            };
            if (match_len > 0) {
                if (want <= match_len) break;
                want = match_len;
                whole = true;
                continue;
            }
            if (want > 1) {
                want /= 2;
                continue;
            }
            break;
        };
        const got = z.window[z.out_end..w.end];
        z.out_end = w.end;
        out.appendSlice(a, got) catch @panic("MemoryError");
        z.crc.update(got);
        z.adler.update(got);
        z.out_len += got.len;
        // A match longer than the call's room comes out in the next one.
        switch (z.d.state) {
            .fixed_block_match, .dynamic_block_match => |len| if (n == 0) {
                want = len;
                whole = true;
                continue;
            },
            else => {},
        }
        want = most;
    }
    // Past `max_length` (a match written whole): the rest is the next call's.
    if (max_length > 0 and out.items.len > @as(usize, @intCast(max_length))) {
        const lim: usize = @intCast(max_length);
        z.pending.appendSlice(a, out.items[lim..]) catch @panic("MemoryError");
        out.items.len = lim;
    }
    // Stopped by `max_length`: what the decoder has not reached is the
    // caller's to give again (the byte it is in the middle of stays).
    if (!z.done and max_length > 0 and out.items.len >= @as(usize, @intCast(max_length))) {
        const held = z.in.seek + @intFromBool(z.d.consumed_bits != 0);
        if (held < real_end) {
            z.tail = a.dupe(u8, z.in_buf.items[held..real_end]) catch @panic("MemoryError");
            real_end = held; // (the input ends there: `defer` above)
        }
    }
    return ZyBytes.fromSlice(__zy_str_alloc().dupe(u8, out.items) catch @panic("MemoryError"));
}
fn __zy__zyzlib_inflate(id: i64, data: ZyBytes, max_length: i64) ZyBytes {
    return __zy__zyzlib_inflate_try(id, data, max_length) catch __zy_unhandled();
}

/// 1 once the stream has ended.
fn __zy__zyzlib_inflate_eof(id: i64) ZyInt {
    const z = __zy_inflater(id) orelse return ZyInt.fromI64(1);
    return ZyInt.fromI64(@intFromBool(z.done and z.pending.items.len == 0));
}

/// What follows the end of the stream (`unused_data`).
fn __zy__zyzlib_inflate_unused(id: i64) ZyBytes {
    const z = __zy_inflater(id) orelse return ZyBytes.fromSlice("");
    if (!z.done) return ZyBytes.fromSlice("");
    return ZyBytes.fromSlice(__zy_str_alloc().dupe(u8, z.in_buf.items[z.in.seek..z.in.end]) catch @panic("MemoryError"));
}

/// The input the last call left unseen (`unconsumed_tail`).
fn __zy__zyzlib_inflate_tail(id: i64) ZyBytes {
    const z = __zy_inflater(id) orelse return ZyBytes.fromSlice("");
    return ZyBytes.fromSlice(__zy_str_alloc().dupe(u8, z.tail) catch @panic("MemoryError"));
}

/// Another stream where this one is (`decompressobj().copy()`): what each
/// goes on to take does not reach the other.
fn __zy__zyzlib_inflate_copy(id: i64) ZyInt {
    const a = std.heap.c_allocator;
    const z = __zy_inflater(id) orelse return ZyInt.fromI64(-1);
    const c = a.create(__ZyInflate) catch @panic("MemoryError");
    c.* = z.*;
    c.in_buf = z.in_buf.clone(a) catch @panic("MemoryError");
    c.in = z.in;
    c.in.buffer = c.in_buf.items;
    c.window = a.dupe(u8, z.window) catch @panic("MemoryError");
    c.pending = z.pending.clone(a) catch @panic("MemoryError");
    c.tail = if (z.tail.len > 0) a.dupe(u8, z.tail) catch @panic("MemoryError") else &.{};
    c.d.input = &c.in;
    __zy_inflaters.append(a, c) catch @panic("MemoryError");
    return ZyInt.fromI64(@intCast(__zy_inflaters.items.len - 1));
}

/// The stream's memory given back (its object is gone, or it ended and
/// what follows it was taken).
fn __zy__zyzlib_inflate_free(id: i64) ZyInt {
    const z = __zy_inflater(id) orelse return ZyInt.fromI64(0);
    const a = std.heap.c_allocator;
    z.in_buf.deinit(a);
    z.pending.deinit(a);
    a.free(z.window);
    if (z.tail.len > 0) a.free(z.tail);
    a.destroy(z);
    __zy_inflaters.items[@intCast(id)] = null;
    return ZyInt.fromI64(0);
}

var __zy_crc32_table: ?[256]u32 = null;
fn __zy__zyzlib_crc32(data: ZyBytes, value: i64) ZyInt {
    if (__zy_crc32_table == null) {
        var t: [256]u32 = undefined;
        for (&t, 0..) |*e, i| {
            var c: u32 = @intCast(i);
            for (0..8) |_| c = if (c & 1 != 0) 0xEDB88320 ^ (c >> 1) else c >> 1;
            e.* = c;
        }
        __zy_crc32_table = t;
    }
    const t = &__zy_crc32_table.?;
    var c: u32 = ~@as(u32, @truncate(@as(u64, @bitCast(value))));
    for (data.data) |b| c = t[(c ^ b) & 0xff] ^ (c >> 8);
    return ZyInt.fromI64(@intCast(~c));
}

fn __zy__zyzlib_adler32(data: ZyBytes, value: i64) ZyInt {
    const v: u32 = @truncate(@as(u64, @bitCast(value)));
    var a: u32 = v & 0xffff;
    var b: u32 = v >> 16;
    var i: usize = 0;
    while (i < data.data.len) {
        // 5552 bytes keep the sums below 2^32 before the modulo.
        const end = @min(data.data.len, i + 5552);
        while (i < end) : (i += 1) {
            a += data.data[i];
            b += a;
        }
        a %= 65521;
        b %= 65521;
    }
    return ZyInt.fromI64(@intCast((b << 16) | a));
}
