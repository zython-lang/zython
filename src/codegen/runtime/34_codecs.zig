// Text codecs: the encodings `bytes.decode`, `str.encode`, the text files
// (`open(..., encoding=...)`) and the codec functions of `_codecs`
// (stdlib/_codecs.py, through `_zycodecs`) take, with CPython's error
// handlers (`strict`, `ignore`, `replace`, `backslashreplace`,
// `surrogateescape`, `surrogatepass`, `xmlcharrefreplace`, `namereplace`)
// and CPython's messages. A text is UTF-8 here (WTF-8: a lone surrogate, as
// `surrogateescape` leaves it, is kept as its 3 bytes).

const __ZyCodec = enum { utf8, utf8sig, ascii, latin1, cp1252, latin9, utf16, utf16le, utf16be, utf32, utf32le, utf32be, utf7, unicode_escape, raw_unicode_escape, idna, punycode, charmap };

/// The table of a `charmap` codec: a decoding table (a text, the character
/// of each byte; U+FFFE: undefined), the packed table `charmap_build` makes
/// of one (`EncodingMap`: 4 bytes per character, its code point big-endian
/// in 3 and its byte, sorted by code point), or any mapping, read item by
/// item as CPython does (`mapping[ord(c)]`, `mapping[byte]`).
const __ZyCharmap = union(enum) { none, table: []const u8, packed_map: []const u8, any: ZyAny };
/// A codec, with its table when it is a charmap.
const __ZyCodecX = struct { c: __ZyCodec, map: __ZyCharmap = .none };

/// The codec of an encoding name (CPython's aliases: case, `_`, ` ` and `-`
/// alike), or null.
fn __zy_codec_lookup(name_in: []const u8) ?__ZyCodec {
    const name = std.mem.trim(u8, name_in, " ");
    var nb: [32]u8 = undefined;
    if (name.len > nb.len) return null;
    for (name, 0..) |ch, i| nb[i] = if (ch == '_' or ch == ' ') '-' else std.ascii.toLower(ch);
    const e = nb[0..name.len];
    const tbl = [_]struct { []const u8, __ZyCodec }{
        .{ "utf-8", .utf8 },          .{ "utf8", .utf8 },            .{ "u8", .utf8 },             .{ "utf", .utf8 },           .{ "cp65001", .utf8 },
        .{ "utf-8-sig", .utf8sig },   .{ "utf8-sig", .utf8sig },
        .{ "ascii", .ascii },         .{ "us-ascii", .ascii },       .{ "646", .ascii },           .{ "us", .ascii },
        .{ "latin-1", .latin1 },      .{ "latin1", .latin1 },        .{ "latin", .latin1 },        .{ "l1", .latin1 },          .{ "iso-8859-1", .latin1 },
        .{ "iso8859-1", .latin1 },    .{ "8859", .latin1 },          .{ "cp819", .latin1 },        .{ "iso-ir-100", .latin1 },
        .{ "cp1252", .cp1252 },       .{ "windows-1252", .cp1252 },
        .{ "iso8859-15", .latin9 },   .{ "iso-8859-15", .latin9 },   .{ "latin9", .latin9 },       .{ "latin-9", .latin9 },     .{ "l9", .latin9 },
        .{ "utf-16", .utf16 },        .{ "utf16", .utf16 },          .{ "utf-16-le", .utf16le },   .{ "utf-16le", .utf16le },   .{ "utf-16-be", .utf16be },
        .{ "utf-16be", .utf16be },    .{ "utf-32", .utf32 },         .{ "utf32", .utf32 },         .{ "utf-32-le", .utf32le },  .{ "utf-32le", .utf32le },
        .{ "utf-32-be", .utf32be },   .{ "utf-32be", .utf32be },
        .{ "utf-7", .utf7 },          .{ "utf7", .utf7 },            .{ "u7", .utf7 },             .{ "unicode-1-1-utf-7", .utf7 },
        .{ "csunicode11utf7", .utf7 }, .{ "unicode-escape", .unicode_escape }, .{ "raw-unicode-escape", .raw_unicode_escape },
        .{ "idna", .idna },            .{ "punycode", .punycode },
    };
    for (tbl) |t| if (std.mem.eql(u8, t[0], e)) return t[1];
    return null;
}
/// The codec's name as `codecs.lookup(...).name` and a text file's
/// `.encoding` give it.
fn __zy_codec_name(c: __ZyCodec) []const u8 {
    return switch (c) {
        .utf8 => "utf-8",
        .utf8sig => "utf-8-sig",
        .ascii => "ascii",
        .latin1 => "iso8859-1",
        .cp1252 => "cp1252",
        .latin9 => "iso8859-15",
        .utf16 => "utf-16",
        .utf16le => "utf-16-le",
        .utf16be => "utf-16-be",
        .utf32 => "utf-32",
        .utf32le => "utf-32-le",
        .utf32be => "utf-32-be",
        .utf7 => "utf-7",
        .unicode_escape => "unicode-escape",
        .raw_unicode_escape => "raw-unicode-escape",
        .idna => "idna",
        .punycode => "punycode",
        .charmap => "charmap",
    };
}
/// The codec of a name, or CPython's LookupError.
fn __zy_codec_try(name: []const u8) __zy_RErr!__ZyCodec {
    return __zy_codec_lookup(name) orelse __zy_raise(__ZY_LOOKUP_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "unknown encoding: {s}", .{name}) catch "unknown encoding");
}
fn __zy_codec_handler_known(errors: []const u8) bool {
    for ([_][]const u8{ "strict", "ignore", "replace", "backslashreplace", "surrogateescape", "surrogatepass", "xmlcharrefreplace", "namereplace" }) |h| if (std.mem.eql(u8, h, errors)) return true;
    return false;
}
fn __zy_codec_bad_handler(errors: []const u8) __zy_RErr {
    return __zy_raise(__ZY_LOOKUP_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "unknown error handler name '{s}'", .{errors}) catch "unknown error handler name");
}

var __zy_codec_err_handlers: ?ZyDict([]const u8, ZyAny) = null;
fn __zy__zycodecs_set_error_handler(name: anytype, handler: anytype) void {
    if (__zy_codec_err_handlers == null) __zy_codec_err_handlers = ZyDict([]const u8, ZyAny).init();
    __zy_codec_err_handlers.?.put(__zy_str(name), ZyAny.from(handler));
}
fn __zy__zycodecs_del_error_handler(name: anytype) void {
    if (__zy_codec_err_handlers) |*d| _ = d.pop(__zy_str(name));
}
fn __zy_codec_custom_handler(errors: []const u8) ?ZyAny {
    if (__zy_codec_err_handlers) |d| return d.get(errors);
    return null;
}
fn __zy_codec_call_handler(handler: ZyAny, id: u32, cname: []const u8, obj: ZyAny, obj_len: usize, start: usize, end: usize, why: []const u8) __zy_RErr!struct { ZyAny, usize } {
    if (comptime !@hasDecl(@This(), "__zy_dyn_call_try")) return __zy_raise(__ZY_LOOKUP_ERROR, "unknown error handler");
    const st: i64 = @intCast(start);
    const en: i64 = @intCast(end);
    var xs = ZyList(ZyAny).init();
    xs.is_tuple = true;
    xs.append(ZyAny{ .str = cname });
    xs.append(obj);
    xs.append(ZyAny.from(st));
    xs.append(ZyAny.from(en));
    xs.append(ZyAny{ .str = why });
    const ev = __ZyExcVal{
        .type_id = id,
        .msg = __zy_unicode_err_msg(id, cname, obj, st, en, why),
        .args_v = .{ .tuple = __zy_box_handle(xs) },
        .uid = __zy_exc_next_uid(),
    };
    const res = (try @This().__zy_dyn_call_try(handler, .{ZyAny.from(ev)})).unview();
    if (res != .tuple) return __zy_raise(__ZY_TYPE_ERROR, "error handler must return a tuple of (replacement, new position)");
    const pair = res.iterSlice();
    if (pair.len != 2) return __zy_raise(__ZY_TYPE_ERROR, "error handler must return a tuple of (replacement, new position)");
    const pv = pair[1].unview();
    if (pv != .int and pv != .boolean) return __zy_raise(__ZY_TYPE_ERROR, "error handler must return a tuple of (replacement, new position)");
    var pos = pv.asI64();
    const nlen: i64 = @intCast(obj_len);
    if (pos < 0) pos += nlen;
    if (pos < 0 or pos > nlen) return __zy_raise(__ZY_INDEX_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "position {d} from error handler out of bounds", .{pos}) catch "position from error handler out of bounds");
    return .{ pair[0], @intCast(pos) };
}

// cp1252 and iso8859-15: what differs from Latin-1 (0: undefined).
const __zy_cp1252_hi = [32]u21{
    0x20AC, 0,      0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0,      0x017D, 0,
    0,      0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0,      0x017E, 0x0178,
};
fn __zy_charmap_dec(c: __ZyCodec, b: u8) ?u21 {
    if (c == .cp1252) {
        if (b >= 0x80 and b < 0xA0) {
            const cp = __zy_cp1252_hi[b - 0x80];
            return if (cp == 0) null else cp;
        }
        return b;
    }
    return switch (b) {
        0xA4 => 0x20AC,
        0xA6 => 0x0160,
        0xA8 => 0x0161,
        0xB4 => 0x017D,
        0xB8 => 0x017E,
        0xBC => 0x0152,
        0xBD => 0x0153,
        0xBE => 0x0178,
        else => b,
    };
}
fn __zy_charmap_enc(c: __ZyCodec, cp: u21) ?u8 {
    if (cp < 0x80) return @intCast(cp);
    var b: u16 = 0x80;
    while (b < 0x100) : (b += 1) {
        if (__zy_charmap_dec(c, @intCast(b))) |d| if (d == cp) return @intCast(b);
    }
    return null;
}

/// Each byte as a 1-byte slice (what a charmap gives for a character).
const __zy_byte_slices: [256]u8 = blk: {
    var t: [256]u8 = undefined;
    for (&t, 0..) |*b, i| b.* = @intCast(i);
    break :blk t;
};

/// What a charmap's mapping gives for the character `cp`: its bytes, or
/// null when it maps to nothing (undefined). CPython's rule: an `int` in
/// range(256), `bytes` or None; a missing key (LookupError) is undefined.
fn __zy_cmap_enc_try(m: __ZyCharmap, cp: u21) __zy_RErr!?[]const u8 {
    switch (m) {
        .packed_map => |p| {
            var lo: usize = 0;
            var hi: usize = p.len / 4;
            while (lo < hi) {
                const mid = (lo + hi) / 2;
                const e = p[mid * 4 ..][0..4];
                const k: u21 = (@as(u21, e[0]) << 16) | (@as(u21, e[1]) << 8) | e[2];
                if (k == cp) return __zy_byte_slices[e[3]..][0..1];
                if (k < cp) lo = mid + 1 else hi = mid;
            }
            return null;
        },
        .any => |mp| {
            const v = __zy_any_getitem_try(mp, ZyAny.from(@as(i64, cp))) catch |err| {
                if (__zy_exc_isa(__zy_exc.type_id, __ZY_LOOKUP_ERROR)) return null;
                return err;
            };
            switch (v) {
                .none => return null,
                .int, .boolean => {
                    const i = v.asI64();
                    if (i < 0 or i > 255) return __zy_raise(__ZY_TYPE_ERROR, "character mapping must be in range(256)");
                    return __zy_byte_slices[@intCast(i)..][0..1];
                },
                else => {
                    if (v.isBytesLike() and v.obj.vt == __zy_obj_vt(ZyBytes)) return __zy_b_view(v);
                    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "character mapping must return integer, bytes or None, not {s}", .{v.pyType()}) catch "character mapping must return integer, bytes or None");
                },
            }
        },
        else => return null,
    }
}

/// A decoding table's characters, one per byte (U+FFFE where it has none).
fn __zy_cmap_table(t: []const u8) [256]u21 {
    var out = [_]u21{0xFFFE} ** 256;
    var i: usize = 0;
    var k: usize = 0;
    while (i < t.len and k < 256) : (k += 1) {
        const d = __zy_wtf8_cp(t, i);
        out[k] = d.cp;
        i += d.n;
    }
    return out;
}

fn __zy_wtf8_put(out: *std.ArrayList(u8), cp: u21) void {
    var b: [4]u8 = undefined;
    // A lone surrogate: its 3 bytes (std's encoder refuses it).
    if (cp >= 0xD800 and cp <= 0xDFFF) {
        b[0] = 0xED;
        b[1] = @intCast(0x80 | ((cp >> 6) & 0x3F));
        b[2] = @intCast(0x80 | (cp & 0x3F));
        out.appendSlice(__zy_str_alloc(), b[0..3]) catch @panic("MemoryError");
        return;
    }
    const n = std.unicode.utf8Encode(cp, &b) catch 0;
    out.appendSlice(__zy_str_alloc(), b[0..n]) catch @panic("MemoryError");
}

/// A decoding error over `s[start..end]`: what the handler puts instead, or
/// CPython's UnicodeDecodeError. Gives where decoding goes on (`end`, or
/// less when the handler takes less: `surrogateescape`).
fn __zy_dec_error(out: *std.ArrayList(u8), errors: []const u8, cname: []const u8, s: []const u8, start: usize, end: usize, why: []const u8) __zy_RErr!usize {
    const eq = std.mem.eql;
    if (__zy_codec_custom_handler(errors)) |h| {
        const r = try __zy_codec_call_handler(h, __ZY_UNICODE_DECODE_ERROR, cname, ZyAny.from(ZyBytes{ .data = s }), s.len, start, end, why);
        if (r[0].strOf()) |rep| {
            out.appendSlice(__zy_str_alloc(), rep) catch @panic("MemoryError");
            return r[1];
        }
        return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "decoding error handler must return (str, int) tuple, not ({s}, int)", .{r[0].pyType()}) catch "decoding error handler must return (str, int) tuple");
    }
    if (eq(u8, errors, "ignore")) return end;
    if (eq(u8, errors, "replace")) {
        __zy_wtf8_put(out, 0xFFFD);
        return end;
    }
    if (eq(u8, errors, "backslashreplace")) {
        for (s[start..end]) |b| {
            var hb: [4]u8 = undefined;
            out.appendSlice(__zy_str_alloc(), std.fmt.bufPrint(&hb, "\\x{x:0>2}", .{b}) catch "") catch @panic("MemoryError");
        }
        return end;
    }
    if (eq(u8, errors, "surrogateescape")) {
        // Up to 4 bytes past ASCII become U+DC80..U+DCFF; decoding goes on
        // after them.
        var n: usize = 0;
        while (n < 4 and start + n < end and s[start + n] >= 0x80) : (n += 1) __zy_wtf8_put(out, 0xDC00 + @as(u21, s[start + n]));
        if (n > 0) return start + n;
    } else if (!eq(u8, errors, "strict") and !__zy_codec_handler_known(errors)) return __zy_codec_bad_handler(errors);
    return __zy_raise_unicode(__ZY_UNICODE_DECODE_ERROR, cname, ZyAny.from(ZyBytes{ .data = s }), start, end, why);
}

/// What a decoder gives: the text, and how many bytes it took (an
/// incremental decoder leaves an incomplete sequence at the end for the
/// next call).
const __ZyDecoded = struct { text: []const u8, consumed: usize };

/// `s` decoded from `c` (as UTF-8, WTF-8 for what `surrogateescape` and
/// `surrogatepass` give).
fn __zy_decode_try(s: []const u8, c: __ZyCodec, errors: []const u8) __zy_RErr![]const u8 {
    return (try __zy_decode_x_try(s, .{ .c = c }, errors, true)).text;
}

/// How much of `s` a decoder that is not at the end of its input takes: all
/// of it but an incomplete sequence at the end.
fn __zy_decode_avail(s: []const u8, c: __ZyCodec) usize {
    switch (c) {
        .utf8, .utf8sig => {
            // The last sequence's lead byte, and whether what follows it is
            // a valid start of that sequence.
            var k: usize = 0;
            while (k < 3 and k < s.len and s[s.len - 1 - k] & 0xC0 == 0x80) k += 1;
            if (k == s.len) return s.len;
            const li = s.len - 1 - k;
            const b = s[li];
            const n: usize = if (b >= 0xC2 and b <= 0xDF) 2 else if (b >= 0xE0 and b <= 0xEF) 3 else if (b >= 0xF0 and b <= 0xF4) 4 else 0;
            if (n == 0 or k + 1 >= n) return s.len;
            if (k >= 1) {
                const lo: u8 = if (b == 0xE0) 0xA0 else if (b == 0xF0) 0x90 else 0x80;
                const hi: u8 = if (b == 0xED) 0x9F else if (b == 0xF4) 0x8F else 0xBF;
                if (s[li + 1] < lo or s[li + 1] > hi) return s.len;
            }
            return li;
        },
        .utf16, .utf16le, .utf16be => {
            const big = c == .utf16be or (c == .utf16 and s.len >= 2 and s[0] == 0xFE and s[1] == 0xFF);
            var n = s.len & ~@as(usize, 1);
            if (n >= 2) {
                const u: u16 = if (big) (@as(u16, s[n - 2]) << 8) | s[n - 1] else (@as(u16, s[n - 1]) << 8) | s[n - 2];
                if (u >= 0xD800 and u <= 0xDBFF) n -= 2;
            }
            return n;
        },
        .utf32, .utf32le, .utf32be => return s.len & ~@as(usize, 3),
        else => return s.len,
    }
}

fn __zy_decode_x_try(s_all: []const u8, cx: __ZyCodecX, errors: []const u8, final: bool) __zy_RErr!__ZyDecoded {
    const c = cx.c;
    switch (c) {
        .utf7 => return __zy_utf7_decode_try(s_all, errors, final),
        .unicode_escape, .raw_unicode_escape => return __zy_uesc_decode_try(s_all, errors, final, c == .raw_unicode_escape),
        .punycode => return __zy_punycode_decode_try(s_all, errors),
        .idna => return __zy_idna_decode_try(s_all, errors),
        else => {},
    }
    const s = if (final) s_all else s_all[0..__zy_decode_avail(s_all, c)];
    var out = std.ArrayList(u8).empty;
    out.ensureTotalCapacity(__zy_str_alloc(), s.len) catch @panic("MemoryError");
    switch (c) {
        .utf8, .utf8sig => {
            const body = if (c == .utf8sig and std.mem.startsWith(u8, s, "\xef\xbb\xbf")) s[3..] else s;
            const off = s.len - body.len;
            // The common case, all valid: as it is.
            if (std.unicode.utf8ValidateSlice(body)) return .{ .text = body, .consumed = s.len };
            var i: usize = 0;
            while (i < body.len) {
                const b = body[i];
                if (b < 0x80) {
                    out.append(__zy_str_alloc(), b) catch @panic("MemoryError");
                    i += 1;
                    continue;
                }
                // The length the lead byte says, and the range of the
                // second byte (CPython's "maximal subpart" rule).
                const n: usize = if (b >= 0xC2 and b <= 0xDF) 2 else if (b >= 0xE0 and b <= 0xEF) 3 else if (b >= 0xF0 and b <= 0xF4) 4 else 0;
                if (n == 0) {
                    i = (try __zy_dec_error(&out, errors, "utf-8", s, off + i, off + i + 1, "invalid start byte")) - off;
                    continue;
                }
                const lo: u8 = if (b == 0xE0) 0xA0 else if (b == 0xF0) 0x90 else 0x80;
                const pass = std.mem.eql(u8, errors, "surrogatepass");
                const hi: u8 = if (b == 0xED and !pass) 0x9F else if (b == 0xF4) 0x8F else 0xBF;
                var k: usize = 1;
                while (k < n and i + k < body.len) : (k += 1) {
                    const cb = body[i + k];
                    const in_range = if (k == 1) cb >= lo and cb <= hi else cb >= 0x80 and cb <= 0xBF;
                    if (!in_range) break;
                }
                if (k == n) {
                    out.appendSlice(__zy_str_alloc(), body[i .. i + n]) catch @panic("MemoryError");
                    i += n;
                    continue;
                }
                const why: []const u8 = if (i + k >= body.len) "unexpected end of data" else "invalid continuation byte";
                i = (try __zy_dec_error(&out, errors, "utf-8", s, off + i, off + i + k, why)) - off;
            }
        },
        .ascii => for (s, 0..) |b, i| {
            if (b < 0x80) out.append(__zy_str_alloc(), b) catch @panic("MemoryError") else _ = try __zy_dec_error(&out, errors, "ascii", s, i, i + 1, "ordinal not in range(128)");
        },
        .latin1 => for (s) |b| __zy_wtf8_put(&out, b),
        .cp1252, .latin9 => for (s, 0..) |b, i| {
            if (__zy_charmap_dec(c, b)) |cp| __zy_wtf8_put(&out, cp) else _ = try __zy_dec_error(&out, errors, "charmap", s, i, i + 1, "character maps to <undefined>");
        },
        .charmap => switch (cx.map) {
            .table => |t| {
                const tbl = __zy_cmap_table(t);
                for (s, 0..) |b, i| {
                    if (tbl[b] != 0xFFFE) __zy_wtf8_put(&out, tbl[b]) else _ = try __zy_dec_error(&out, errors, "charmap", s, i, i + 1, "character maps to <undefined>");
                }
            },
            .any => |mp| for (s, 0..) |b, i| {
                if (try __zy_cmap_dec_any_try(&out, mp, b)) continue;
                _ = try __zy_dec_error(&out, errors, "charmap", s, i, i + 1, "character maps to <undefined>");
            },
            else => for (s) |b| __zy_wtf8_put(&out, b),
        },
        .utf16, .utf16le, .utf16be => {
            var big = c == .utf16be;
            var i: usize = 0;
            if (c == .utf16 and s.len >= 2) {
                if (s[0] == 0xFF and s[1] == 0xFE) i = 2 else if (s[0] == 0xFE and s[1] == 0xFF) {
                    big = true;
                    i = 2;
                }
            }
            const cname: []const u8 = if (big) "utf-16-be" else "utf-16-le";
            const pass = std.mem.eql(u8, errors, "surrogatepass");
            while (i < s.len) {
                if (i + 2 > s.len) {
                    i = try __zy_dec_error(&out, errors, cname, s, i, s.len, "truncated data");
                    continue;
                }
                const u: u21 = if (big) (@as(u21, s[i]) << 8) | s[i + 1] else (@as(u21, s[i + 1]) << 8) | s[i];
                if (u >= 0xD800 and u <= 0xDBFF) {
                    if (i + 4 > s.len) {
                        if (pass) {
                            __zy_wtf8_put(&out, u);
                            i += 2;
                            continue;
                        }
                        i = try __zy_dec_error(&out, errors, cname, s, i, s.len, "unexpected end of data");
                        continue;
                    }
                    const lo2: u21 = if (big) (@as(u21, s[i + 2]) << 8) | s[i + 3] else (@as(u21, s[i + 3]) << 8) | s[i + 2];
                    if (lo2 >= 0xDC00 and lo2 <= 0xDFFF) {
                        __zy_wtf8_put(&out, 0x10000 + ((u - 0xD800) << 10) + (lo2 - 0xDC00));
                        i += 4;
                        continue;
                    }
                    if (pass) {
                        __zy_wtf8_put(&out, u);
                        i += 2;
                    } else i = try __zy_dec_error(&out, errors, cname, s, i, i + 2, "illegal UTF-16 surrogate");
                    continue;
                }
                if (u >= 0xDC00 and u <= 0xDFFF) {
                    if (pass) {
                        __zy_wtf8_put(&out, u);
                        i += 2;
                    } else i = try __zy_dec_error(&out, errors, cname, s, i, i + 2, "illegal encoding");
                    continue;
                }
                __zy_wtf8_put(&out, u);
                i += 2;
            }
        },
        .utf32, .utf32le, .utf32be => {
            var big = c == .utf32be;
            var i: usize = 0;
            if (c == .utf32 and s.len >= 4) {
                if (std.mem.eql(u8, s[0..4], "\xff\xfe\x00\x00")) i = 4 else if (std.mem.eql(u8, s[0..4], "\x00\x00\xfe\xff")) {
                    big = true;
                    i = 4;
                }
            }
            const cname: []const u8 = if (big) "utf-32-be" else "utf-32-le";
            const pass = std.mem.eql(u8, errors, "surrogatepass");
            while (i < s.len) {
                if (i + 4 > s.len) {
                    i = try __zy_dec_error(&out, errors, cname, s, i, s.len, "truncated data");
                    continue;
                }
                const w = s[i .. i + 4];
                const u: u32 = if (big) std.mem.readInt(u32, w[0..4], .big) else std.mem.readInt(u32, w[0..4], .little);
                if (u > 0x10FFFF) {
                    i = try __zy_dec_error(&out, errors, cname, s, i, i + 4, "code point not in range(0x110000)");
                } else if (u >= 0xD800 and u <= 0xDFFF and !pass) {
                    i = try __zy_dec_error(&out, errors, cname, s, i, i + 4, "code point in surrogate code point range(0xd800, 0xe000)");
                } else {
                    __zy_wtf8_put(&out, @intCast(u));
                    i += 4;
                }
            }
        },
        .utf7, .unicode_escape, .raw_unicode_escape, .idna, .punycode => unreachable,
    }
    return .{ .text = out.toOwnedSlice(__zy_str_alloc()) catch out.items, .consumed = s.len };
}

/// One byte through a mapping (CPython's charmap decoder): an `int` code
/// point, a `str`, or None / a missing key / U+FFFE for undefined (false).
fn __zy_cmap_dec_any_try(out: *std.ArrayList(u8), mp: ZyAny, b: u8) __zy_RErr!bool {
    const v = __zy_any_getitem_try(mp, ZyAny.from(@as(i64, b))) catch |err| {
        if (__zy_exc_isa(__zy_exc.type_id, __ZY_LOOKUP_ERROR)) return false;
        return err;
    };
    switch (v) {
        .none => return false,
        .int, .boolean => {
            const i = v.asI64();
            if (i < 0 or i > 0x10FFFF) return __zy_raise(__ZY_TYPE_ERROR, "character mapping must be in range(0x110000)");
            if (i == 0xFFFE) return false;
            __zy_wtf8_put(out, @intCast(i));
            return true;
        },
        .str => |t| {
            if (std.mem.eql(u8, t, "\u{FFFE}")) return false;
            out.appendSlice(__zy_str_alloc(), t) catch @panic("MemoryError");
            return true;
        },
        else => return __zy_raise(__ZY_TYPE_ERROR, "character mapping must return integer, None or str"),
    }
}

fn __zy_b64_val(b: u8) ?u6 {
    return switch (b) {
        'A'...'Z' => @intCast(b - 'A'),
        'a'...'z' => @intCast(b - 'a' + 26),
        '0'...'9' => @intCast(b - '0' + 52),
        '+' => 62,
        '/' => 63,
        else => null,
    };
}
const __zy_b64_chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

/// UTF-7 (RFC 2152), CPython's decoder: base64 sections after `+`, ended by
/// `-` (taken) or any other character (kept). Not at the end of its input,
/// an unfinished section waits for the next call.
fn __zy_utf7_decode_try(s: []const u8, errors: []const u8, final: bool) __zy_RErr!__ZyDecoded {
    const a = __zy_str_alloc();
    var out = std.ArrayList(u8).empty;
    out.ensureTotalCapacity(a, s.len) catch @panic("MemoryError");
    var in_shift = false;
    var bits: u6 = 0;
    var buf: u32 = 0;
    var surrogate: u21 = 0;
    var start: usize = 0;
    var shift_out: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const ch = s[i];
        if (in_shift) {
            if (__zy_b64_val(ch)) |v| {
                buf = (buf << 6) | v;
                bits += 6;
                i += 1;
                if (bits >= 16) {
                    const u: u21 = @intCast((buf >> @intCast(bits - 16)) & 0xFFFF);
                    bits -= 16;
                    buf &= (@as(u32, 1) << @intCast(bits)) - 1;
                    if (surrogate != 0) {
                        if (u >= 0xDC00 and u <= 0xDFFF) {
                            __zy_wtf8_put(&out, 0x10000 + ((surrogate - 0xD800) << 10) + (u - 0xDC00));
                            surrogate = 0;
                            continue;
                        }
                        __zy_wtf8_put(&out, surrogate);
                        surrogate = 0;
                    }
                    if (u >= 0xD800 and u <= 0xDBFF) surrogate = u else __zy_wtf8_put(&out, u);
                }
                continue;
            }
            // Leaving the section.
            in_shift = false;
            if (bits > 6) {
                i += 1;
                i = try __zy_dec_error(&out, errors, "utf7", s, start, i, "partial character in shift sequence");
                continue;
            }
            if (bits > 0 and buf != 0) {
                i += 1;
                i = try __zy_dec_error(&out, errors, "utf7", s, start, i, "non-zero padding bits in shift sequence");
                continue;
            }
            if (surrogate != 0 and ch <= 127 and ch != '+') __zy_wtf8_put(&out, surrogate);
            surrogate = 0;
            // `-` is taken; any other character stays.
            if (ch == '-') i += 1;
            continue;
        }
        if (ch == '+') {
            start = i;
            i += 1;
            if (i < s.len and s[i] == '-') {
                i += 1;
                out.append(a, '+') catch @panic("MemoryError");
            } else if (i < s.len and __zy_b64_val(s[i]) == null) {
                i += 1;
                i = try __zy_dec_error(&out, errors, "utf7", s, start, i, "ill-formed sequence");
            } else {
                in_shift = true;
                surrogate = 0;
                shift_out = out.items.len;
                bits = 0;
                buf = 0;
            }
            continue;
        }
        if (ch <= 127) {
            out.append(a, ch) catch @panic("MemoryError");
            i += 1;
            continue;
        }
        start = i;
        i += 1;
        i = try __zy_dec_error(&out, errors, "utf7", s, start, i, "unexpected special character");
    }
    if (in_shift and !final) {
        // The section waits: what it gave so far goes.
        out.shrinkRetainingCapacity(shift_out);
        return .{ .text = out.items, .consumed = start };
    }
    if (in_shift and (surrogate != 0 or bits >= 6 or (bits > 0 and buf != 0)))
        _ = try __zy_dec_error(&out, errors, "utf7", s, start, s.len, "unterminated shift sequence");
    return .{ .text = out.items, .consumed = s.len };
}

/// `unicode_escape` (CPython's escapes in a string literal, every other
/// byte its Latin-1 character) and `raw_unicode_escape` (only `\uXXXX` and
/// `\UXXXXXXXX` after an odd number of backslashes). Not at the end of its
/// input, an escape cut short waits for the next call.
fn __zy_uesc_decode_try(s: []const u8, errors: []const u8, final: bool, raw: bool) __zy_RErr!__ZyDecoded {
    const a = __zy_str_alloc();
    const cname: []const u8 = if (raw) "rawunicodeescape" else "unicodeescape";
    var out = std.ArrayList(u8).empty;
    out.ensureTotalCapacity(a, s.len) catch @panic("MemoryError");
    var i: usize = 0;
    while (i < s.len) {
        const b = s[i];
        if (b != '\\') {
            __zy_wtf8_put(&out, b);
            i += 1;
            continue;
        }
        const start = i;
        i += 1;
        if (i >= s.len) {
            if (!final) return .{ .text = out.items, .consumed = start };
            if (raw) {
                out.append(a, '\\') catch @panic("MemoryError");
                continue;
            }
            i = try __zy_dec_error(&out, errors, cname, s, start, s.len, "\\ at end of string");
            continue;
        }
        const e = s[i];
        if (raw and e != 'u' and e != 'U') {
            // A backslash and what follows, as they are (a second backslash
            // too: the pair is not an escape).
            out.append(a, '\\') catch @panic("MemoryError");
            __zy_wtf8_put(&out, e);
            i += 1;
            continue;
        }
        i += 1;
        const simple: ?u8 = switch (e) {
            '\n' => 0,
            '\\' => '\\',
            '\'' => '\'',
            '"' => '"',
            'b' => 0x08,
            'f' => 0x0C,
            't' => '\t',
            'n' => '\n',
            'r' => '\r',
            'v' => 0x0B,
            'a' => 0x07,
            else => null,
        };
        if (!raw) if (simple) |v| {
            if (e != '\n') out.append(a, v) catch @panic("MemoryError");
            continue;
        };
        if (!raw and e >= '0' and e <= '7') {
            var v: u21 = e - '0';
            var k: usize = 0;
            while (k < 2 and i < s.len and s[i] >= '0' and s[i] <= '7') : (k += 1) {
                v = (v << 3) + (s[i] - '0');
                i += 1;
            }
            __zy_wtf8_put(&out, v);
            continue;
        }
        const count: usize = switch (e) {
            'x' => if (raw) 0 else 2,
            'u' => 4,
            'U' => 8,
            else => 0,
        };
        if (count > 0) {
            const what: []const u8 = switch (e) {
                'x' => "truncated \\xXX escape",
                'u' => "truncated \\uXXXX escape",
                else => "truncated \\UXXXXXXXX escape",
            };
            var v: u32 = 0;
            var k: usize = 0;
            while (k < count) : (k += 1) {
                if (i >= s.len) break;
                const d = std.fmt.charToDigit(s[i], 16) catch break;
                v = (v << 4) | d;
                i += 1;
            }
            if (k < count) {
                if (i >= s.len and !final) return .{ .text = out.items, .consumed = start };
                i = try __zy_dec_error(&out, errors, cname, s, start, i, what);
                continue;
            }
            if (v > 0x10FFFF) {
                i = try __zy_dec_error(&out, errors, cname, s, start, i, if (raw) "\\Uxxxxxxxx out of range" else "illegal Unicode character");
                continue;
            }
            __zy_wtf8_put(&out, @intCast(v));
            continue;
        }
        if (e == 'N') {
            // `\N{name}`.
            if (i >= s.len) {
                if (!final) return .{ .text = out.items, .consumed = start };
                i = try __zy_dec_error(&out, errors, cname, s, start, i, "malformed \\N character escape");
                continue;
            }
            if (s[i] == '{') {
                const ns = i + 1;
                var j = ns;
                while (j < s.len and s[j] != '}') j += 1;
                if (j >= s.len) {
                    if (!final) return .{ .text = out.items, .consumed = start };
                    i = j;
                    i = try __zy_dec_error(&out, errors, cname, s, start, i, "malformed \\N character escape");
                    continue;
                }
                i = j;
                if (j > ns) {
                    i = j + 1;
                    const cp = __zy_ucd_lookup(s[ns..j]);
                    if (cp >= 0) {
                        __zy_wtf8_put(&out, @intCast(cp));
                        continue;
                    }
                    i = try __zy_dec_error(&out, errors, cname, s, start, i, "unknown Unicode character name");
                    continue;
                }
            }
            i = try __zy_dec_error(&out, errors, cname, s, start, i, "malformed \\N character escape");
            continue;
        }
        // Not an escape: the backslash and the character stay.
        out.append(a, '\\') catch @panic("MemoryError");
        __zy_wtf8_put(&out, e);
    }
    return .{ .text = out.items, .consumed = s.len };
}

/// An encoding error over the characters `cps[start..end]` (`pos`: the
/// index of the first): what the handler puts instead, or CPython's
/// UnicodeEncodeError.
fn __zy_enc_error(out: *std.ArrayList(u8), cx: __ZyCodecX, errors: []const u8, cps: []const u21, start: usize, end: usize, why: []const u8) __zy_RErr!usize {
    const c = cx.c;
    const eq = std.mem.eql;
    const sub = cps[start..end];
    const cname: []const u8 = switch (c) {
        .utf8, .utf8sig => "utf-8",
        .ascii => "ascii",
        .latin1 => "latin-1",
        .cp1252, .latin9, .charmap => "charmap",
        .utf16 => "utf-16",
        .utf16le => "utf-16-le",
        .utf16be => "utf-16-be",
        .utf32 => "utf-32",
        .utf32le => "utf-32-le",
        .utf32be => "utf-32-be",
        .utf7 => "utf-7",
        .unicode_escape => "unicodeescape",
        .raw_unicode_escape => "rawunicodeescape",
        .idna => "idna",
        .punycode => "punycode",
    };
    if (__zy_codec_custom_handler(errors)) |h| {
        var text = std.ArrayList(u8).empty;
        for (cps) |cp| __zy_wtf8_put(&text, cp);
        const r = try __zy_codec_call_handler(h, __ZY_UNICODE_ENCODE_ERROR, cname, ZyAny{ .str = text.items }, cps.len, start, end, why);
        if (r[0].strOf()) |rep| {
            var ri: usize = 0;
            while (ri < rep.len) {
                const d = __zy_wtf8_cp(rep, ri);
                if (!try __zy_enc_put(out, cx, d.cp)) {
                    return __zy_raise_unicode(__ZY_UNICODE_ENCODE_ERROR, cname, ZyAny{ .str = rep }, ri, ri + d.n, why);
                }
                ri += d.n;
            }
            return r[1];
        }
        if (r[0].builtinValue().isBytesLike()) {
            out.appendSlice(__zy_str_alloc(), __zy_b_view(r[0])) catch @panic("MemoryError");
            return r[1];
        }
        return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "encoding error handler must return (str/bytes, int) tuple, not ({s}, int)", .{r[0].pyType()}) catch "encoding error handler must return (str/bytes, int) tuple");
    }
    // What a handler puts in goes through the codec too; a charmap that has
    // not got it gives the error itself.
    var put_ok = true;
    if (eq(u8, errors, "ignore")) return end;
    if (eq(u8, errors, "replace")) {
        for (sub) |_| put_ok = put_ok and try __zy_enc_put(out, cx, '?');
        if (put_ok) return end;
    } else if (eq(u8, errors, "backslashreplace") or eq(u8, errors, "xmlcharrefreplace") or eq(u8, errors, "namereplace")) {
        const xml = eq(u8, errors, "xmlcharrefreplace");
        const named = eq(u8, errors, "namereplace");
        for (sub) |cp| {
            var b: [24]u8 = undefined;
            const name: []const u8 = if (named) __zy__zyunicode_name(@intCast(cp)) else "";
            const t = if (xml)
                std.fmt.bufPrint(&b, "&#{d};", .{cp}) catch ""
            else if (name.len > 0)
                std.fmt.allocPrint(__zy_str_alloc(), "\\N{{{s}}}", .{name}) catch ""
            else if (cp < 0x100)
                std.fmt.bufPrint(&b, "\\x{x:0>2}", .{cp}) catch ""
            else if (cp < 0x10000)
                std.fmt.bufPrint(&b, "\\u{x:0>4}", .{cp}) catch ""
            else
                std.fmt.bufPrint(&b, "\\U{x:0>8}", .{cp}) catch "";
            for (t) |ch| put_ok = put_ok and try __zy_enc_put(out, cx, ch);
        }
        if (put_ok) return end;
    } else if (eq(u8, errors, "surrogateescape")) {
        const bytewise = switch (c) {
            .utf8, .utf8sig, .ascii, .latin1, .cp1252, .latin9, .charmap => true,
            else => false,
        };
        const ok = for (sub) |cp| {
            if (cp < 0xDC80 or cp > 0xDCFF) break false;
        } else bytewise;
        if (ok) {
            for (sub) |cp| out.append(__zy_str_alloc(), @intCast(cp - 0xDC00)) catch @panic("MemoryError");
            return end;
        }
    } else if (eq(u8, errors, "surrogatepass")) {
        const ok = for (sub) |cp| {
            if (cp < 0xD800 or cp > 0xDFFF) break false;
        } else switch (c) {
            .utf8, .utf8sig, .utf16, .utf16le, .utf16be, .utf32, .utf32le, .utf32be => true,
            else => false,
        };
        if (ok) {
            for (sub) |cp| __zy_enc_cp_raw(out, c, cp);
            return end;
        }
    } else if (!eq(u8, errors, "strict")) return __zy_codec_bad_handler(errors);
    // (The text it was encoding, as a str: the error's `object`.)
    var text = std.ArrayList(u8).empty;
    for (cps) |cp| __zy_wtf8_put(&text, cp);
    return __zy_raise_unicode(__ZY_UNICODE_ENCODE_ERROR, cname, ZyAny{ .str = text.items }, start, end, why);
}
/// One code point the codec can take, encoded (a surrogate too: for
/// `surrogatepass`). Not for a charmap with a table, nor UTF-7 (stateful).
fn __zy_enc_cp_raw(out: *std.ArrayList(u8), c: __ZyCodec, cp: u21) void {
    const a = __zy_str_alloc();
    switch (c) {
        .utf8, .utf8sig => __zy_wtf8_put(out, cp),
        .ascii, .latin1, .charmap => out.append(a, @intCast(cp)) catch @panic("MemoryError"),
        .cp1252, .latin9 => out.append(a, __zy_charmap_enc(c, cp).?) catch @panic("MemoryError"),
        .utf16, .utf16le, .utf16be => {
            const big = c == .utf16be;
            var units: [2]u16 = undefined;
            var n: usize = 1;
            if (cp >= 0x10000) {
                units[0] = @intCast(0xD800 + ((cp - 0x10000) >> 10));
                units[1] = @intCast(0xDC00 + ((cp - 0x10000) & 0x3FF));
                n = 2;
            } else units[0] = @intCast(cp);
            for (units[0..n]) |u| {
                var b: [2]u8 = undefined;
                std.mem.writeInt(u16, &b, u, if (big) .big else .little);
                out.appendSlice(a, &b) catch @panic("MemoryError");
            }
        },
        .utf32, .utf32le, .utf32be => {
            var b: [4]u8 = undefined;
            std.mem.writeInt(u32, &b, cp, if (c == .utf32be) .big else .little);
            out.appendSlice(a, &b) catch @panic("MemoryError");
        },
        .unicode_escape, .raw_unicode_escape => {
            var b: [12]u8 = undefined;
            const t: []const u8 = if (cp >= 0x10000)
                std.fmt.bufPrint(&b, "\\U{x:0>8}", .{cp}) catch ""
            else if (cp >= 0x100)
                std.fmt.bufPrint(&b, "\\u{x:0>4}", .{cp}) catch ""
            else if (c == .raw_unicode_escape)
                __zy_byte_slices[cp..][0..1]
            else switch (cp) {
                '\\' => "\\\\",
                '\t' => "\\t",
                '\n' => "\\n",
                '\r' => "\\r",
                else => if (cp < 0x20 or cp >= 0x7F) std.fmt.bufPrint(&b, "\\x{x:0>2}", .{cp}) catch "" else __zy_byte_slices[cp..][0..1],
            };
            out.appendSlice(a, t) catch @panic("MemoryError");
        },
        .utf7, .idna, .punycode => unreachable,
    }
}
/// Encodes one code point if the codec has it (false: it has not).
fn __zy_enc_put(out: *std.ArrayList(u8), cx: __ZyCodecX, cp: u21) __zy_RErr!bool {
    if (cx.c == .charmap and cx.map != .none) {
        const bs = (try __zy_cmap_enc_try(cx.map, cp)) orelse return false;
        out.appendSlice(__zy_str_alloc(), bs) catch @panic("MemoryError");
        return true;
    }
    if (!__zy_enc_has(cx.c, cp)) return false;
    __zy_enc_cp_raw(out, cx.c, cp);
    return true;
}
/// Whether the codec has the code point (a surrogate: only the escape
/// codecs and UTF-7 have it).
fn __zy_enc_has(c: __ZyCodec, cp: u21) bool {
    switch (c) {
        .unicode_escape, .raw_unicode_escape, .utf7 => return true,
        else => {},
    }
    if (cp >= 0xD800 and cp <= 0xDFFF) return false;
    return switch (c) {
        .ascii => cp < 0x80,
        .latin1, .charmap => cp < 0x100,
        .cp1252, .latin9 => __zy_charmap_enc(c, cp) != null,
        else => true,
    };
}
fn __zy_enc_has_x_try(cx: __ZyCodecX, cp: u21) __zy_RErr!bool {
    if (cx.c == .charmap and cx.map != .none) return (try __zy_cmap_enc_try(cx.map, cp)) != null;
    return __zy_enc_has(cx.c, cp);
}

/// UTF-7 as CPython writes it: the characters of RFC 2152's sets D and O
/// and whitespace as themselves, `+` as `+-`, the rest in base64 sections.
fn __zy_utf7_encode(out: *std.ArrayList(u8), cps: []const u21) void {
    const a = __zy_str_alloc();
    const direct = struct {
        fn f(ch: u21) bool {
            if (ch == 0 or ch >= 128) return false;
            return switch (ch) {
                1...8, 11, 12, 14...31, '+', '\\', '~', 127 => false,
                else => true,
            };
        }
    }.f;
    var in_shift = false;
    var bits: u6 = 0;
    var buf: u32 = 0;
    for (cps) |cp0| {
        var ch = cp0;
        if (in_shift) {
            if (direct(ch)) {
                if (bits > 0) {
                    out.append(a, __zy_b64_chars[@intCast((buf << @intCast(6 - bits)) & 0x3F)]) catch @panic("MemoryError");
                    buf = 0;
                    bits = 0;
                }
                in_shift = false;
                // A base64 character (or `-`) right after would be read as
                // part of the section: the `-` that ends it.
                if (__zy_b64_val(@intCast(ch)) != null or ch == '-') out.append(a, '-') catch @panic("MemoryError");
                out.append(a, @intCast(ch)) catch @panic("MemoryError");
                continue;
            }
        } else if (ch == '+') {
            out.appendSlice(a, "+-") catch @panic("MemoryError");
            continue;
        } else if (direct(ch)) {
            out.append(a, @intCast(ch)) catch @panic("MemoryError");
            continue;
        } else {
            out.append(a, '+') catch @panic("MemoryError");
            in_shift = true;
        }
        if (ch >= 0x10000) {
            const hi: u32 = 0xD800 + ((ch - 0x10000) >> 10);
            buf = (buf << 16) | hi;
            bits += 16;
            while (bits >= 6) {
                out.append(a, __zy_b64_chars[@intCast((buf >> @intCast(bits - 6)) & 0x3F)]) catch @panic("MemoryError");
                bits -= 6;
            }
            buf &= (@as(u32, 1) << @intCast(bits)) - 1;
            ch = @intCast(0xDC00 + ((ch - 0x10000) & 0x3FF));
        }
        buf = (buf << 16) | ch;
        bits += 16;
        while (bits >= 6) {
            out.append(a, __zy_b64_chars[@intCast((buf >> @intCast(bits - 6)) & 0x3F)]) catch @panic("MemoryError");
            bits -= 6;
        }
        buf &= (@as(u32, 1) << @intCast(bits)) - 1;
    }
    if (bits > 0) out.append(a, __zy_b64_chars[@intCast((buf << @intCast(6 - bits)) & 0x3F)]) catch @panic("MemoryError");
    if (in_shift) out.append(a, '-') catch @panic("MemoryError");
}

// ---- Punycode (RFC 3492) & IDNA (RFC 3490) ----

fn __zy_puny_adapt(delta_in: u32, numpoints: u32, firsttime: bool) u32 {
    var d: u32 = if (firsttime) delta_in / 700 else delta_in / 2;
    d += d / numpoints;
    var k: u32 = 0;
    while (d > 455) : (k += 36) d /= 35;
    return k + (36 * d) / (d + 38);
}
fn __zy_puny_enc_digit(d: u32) u8 {
    return if (d < 26) @intCast('a' + d) else @intCast('0' + (d - 26));
}
fn __zy_puny_dec_digit(b: u8) ?u32 {
    if (b >= '0' and b <= '9') return 26 + @as(u32, b - '0');
    if (b >= 'a' and b <= 'z') return @as(u32, b - 'a');
    if (b >= 'A' and b <= 'Z') return @as(u32, b - 'A');
    return null;
}
fn __zy_punycode_encode(out: *std.ArrayList(u8), cps: []const u21) void {
    const a = __zy_str_alloc();
    var basic: u32 = 0;
    for (cps) |cp| if (cp < 0x80) {
        out.append(a, @intCast(cp)) catch @panic("MemoryError");
        basic += 1;
    };
    var h: u32 = basic;
    if (basic > 0) out.append(a, '-') catch @panic("MemoryError");
    var n: u32 = 128;
    var delta: u32 = 0;
    var bias: u32 = 72;
    while (h < cps.len) {
        var m: u32 = 0x110000;
        for (cps) |cp| {
            if (cp >= n and cp < m) m = cp;
        }
        delta += (m - n) * (h + 1);
        n = m;
        for (cps) |cp| {
            if (cp < n) {
                delta += 1;
            } else if (cp == n) {
                var q = delta;
                var k: u32 = 36;
                while (true) : (k += 36) {
                    const t: u32 = if (k <= bias) 1 else if (k >= bias + 26) 26 else k - bias;
                    if (q < t) break;
                    out.append(a, __zy_puny_enc_digit(t + (q - t) % (36 - t))) catch @panic("MemoryError");
                    q = (q - t) / (36 - t);
                }
                out.append(a, __zy_puny_enc_digit(q)) catch @panic("MemoryError");
                bias = __zy_puny_adapt(delta, h + 1, h == basic);
                delta = 0;
                h += 1;
            }
        }
        delta += 1;
        n += 1;
    }
}
fn __zy_punycode_decode_bytes_try(inp: []const u8, errors: []const u8) __zy_RErr![]const u8 {
    _ = errors;
    const a = __zy_str_alloc();
    var cps = std.ArrayList(u21).empty;
    defer cps.deinit(a);
    var idx: usize = 0;
    if (std.mem.lastIndexOfScalar(u8, inp, '-')) |delim| {
        for (inp[0..delim]) |b| {
            if (b >= 0x80) return __zy_raise(__ZY_UNICODE_ERROR, "Invalid punycode input");
            cps.append(a, b) catch @panic("MemoryError");
        }
        idx = delim + 1;
    }
    var n: u32 = 128;
    var i: u32 = 0;
    var bias: u32 = 72;
    while (idx < inp.len) {
        const oldi = i;
        var w: u32 = 1;
        var k: u32 = 36;
        while (true) : (k += 36) {
            if (idx >= inp.len) return __zy_raise(__ZY_UNICODE_ERROR, "incomplete punycode string");
            const digit = __zy_puny_dec_digit(inp[idx]) orelse return __zy_raise(__ZY_UNICODE_ERROR, "Invalid extended code point");
            idx += 1;
            const mul = @mulWithOverflow(digit, w);
            if (mul[1] != 0) return __zy_raise(__ZY_UNICODE_ERROR, "punycode overflow");
            const add = @addWithOverflow(i, mul[0]);
            if (add[1] != 0) return __zy_raise(__ZY_UNICODE_ERROR, "punycode overflow");
            i = add[0];
            const t: u32 = if (k <= bias) 1 else if (k >= bias + 26) 26 else k - bias;
            if (digit < t) break;
            const wm = @mulWithOverflow(w, 36 - t);
            if (wm[1] != 0) return __zy_raise(__ZY_UNICODE_ERROR, "punycode overflow");
            w = wm[0];
        }
        const out_len: u32 = @intCast(cps.items.len + 1);
        bias = __zy_puny_adapt(i - oldi, out_len, oldi == 0);
        n += i / out_len;
        i %= out_len;
        if (n > 0x10FFFF) return __zy_raise(__ZY_UNICODE_ERROR, "Invalid extended code point");
        cps.insert(a, i, @intCast(n)) catch @panic("MemoryError");
        i += 1;
    }
    var out = std.ArrayList(u8).empty;
    for (cps.items) |cp| __zy_wtf8_put(&out, cp);
    return out.toOwnedSlice(a) catch out.items;
}
fn __zy_punycode_decode_try(s_all: []const u8, errors: []const u8) __zy_RErr!__ZyDecoded {
    return .{ .text = try __zy_punycode_decode_bytes_try(s_all, errors), .consumed = s_all.len };
}
fn __zy_idna_is_dot(cp: u21) bool {
    return cp == '.' or cp == 0x3002 or cp == 0xFF0E or cp == 0xFF61;
}
fn __zy_idna_encode_try(s: []const u8, count: usize) __zy_RErr!__ZyEncoded {
    const a = __zy_str_alloc();
    if (s.len == 0) return .{ .bytes = "", .count = 0 };
    var out = std.ArrayList(u8).empty;
    var pos: usize = 0;
    var first = true;
    var trailing_dot = false;
    while (pos < s.len) {
        const start = pos;
        var ascii_only = true;
        while (pos < s.len) {
            const d = __zy_wtf8_cp(s, pos);
            if (__zy_idna_is_dot(d.cp)) {
                if (pos + d.n == s.len) trailing_dot = true;
                break;
            }
            if (d.cp >= 0x80) ascii_only = false;
            pos += d.n;
        }
        const label = s[start..pos];
        if (!first) out.append(a, '.') catch @panic("MemoryError");
        first = false;
        if (label.len == 0) return __zy_raise(__ZY_UNICODE_ERROR, "label empty or too long");
        if (ascii_only) {
            if (label.len > 63) return __zy_raise(__ZY_UNICODE_ERROR, "label empty or too long");
            out.appendSlice(a, label) catch @panic("MemoryError");
        } else {
            const folded = __zy_str_casefold(label);
            var fcps = std.ArrayList(u21).empty;
            defer fcps.deinit(a);
            var fi: usize = 0;
            var all_ascii = true;
            while (fi < folded.len) {
                const fd = __zy_wtf8_cp(folded, fi);
                if (fd.cp >= 0x80) all_ascii = false;
                fcps.append(a, fd.cp) catch @panic("MemoryError");
                fi += fd.n;
            }
            const before = out.items.len;
            if (all_ascii) {
                out.appendSlice(a, folded) catch @panic("MemoryError");
            } else {
                out.appendSlice(a, "xn--") catch @panic("MemoryError");
                __zy_punycode_encode(&out, fcps.items);
            }
            const elen = out.items.len - before;
            if (elen == 0 or elen > 63) return __zy_raise(__ZY_UNICODE_ERROR, "label empty or too long");
        }
        if (pos < s.len) {
            const sep = __zy_wtf8_cp(s, pos);
            pos += sep.n;
        }
    }
    if (trailing_dot) out.append(a, '.') catch @panic("MemoryError");
    return .{ .bytes = out.toOwnedSlice(a) catch out.items, .count = count };
}
fn __zy_idna_decode_try(s_all: []const u8, errors: []const u8) __zy_RErr!__ZyDecoded {
    const a = __zy_str_alloc();
    if (s_all.len == 0) return .{ .text = "", .consumed = 0 };
    var out = std.ArrayList(u8).empty;
    var it = std.mem.splitScalar(u8, s_all, '.');
    var first = true;
    while (it.next()) |label| {
        if (!first) out.append(a, '.') catch @panic("MemoryError");
        first = false;
        if (label.len >= 4 and std.ascii.eqlIgnoreCase(label[0..4], "xn--")) {
            const dec = try __zy_punycode_decode_bytes_try(label[4..], errors);
            out.appendSlice(a, dec) catch @panic("MemoryError");
        } else {
            for (label) |b| if (b >= 0x80) return __zy_raise(__ZY_UNICODE_ERROR, "IDNA label contains non-ASCII byte");
            out.appendSlice(a, label) catch @panic("MemoryError");
        }
    }
    return .{ .text = out.toOwnedSlice(a) catch out.items, .consumed = s_all.len };
}

/// `s` (UTF-8, WTF-8) encoded in `c`; `bom`: a BOM first, for the codecs
/// that write one (`utf-8-sig`, `utf-16`, `utf-32`).
fn __zy_encode_try(s: []const u8, c: __ZyCodec, errors: []const u8, bom: bool) __zy_RErr![]const u8 {
    if (c == .utf8 and std.unicode.utf8ValidateSlice(s)) return s;
    return (try __zy_encode_x_try(s, .{ .c = c }, errors, bom)).bytes;
}
/// What an encoder gives: the bytes, and how many characters it took.
const __ZyEncoded = struct { bytes: []const u8, count: usize };
fn __zy_encode_x_try(s: []const u8, cx: __ZyCodecX, errors: []const u8, bom: bool) __zy_RErr!__ZyEncoded {
    const c = cx.c;
    if (c == .utf8 and std.unicode.utf8ValidateSlice(s)) return .{ .bytes = s, .count = std.unicode.utf8CountCodepoints(s) catch s.len };
    var out = std.ArrayList(u8).empty;
    const a = __zy_str_alloc();
    if (bom) switch (c) {
        .utf8sig => out.appendSlice(a, "\xef\xbb\xbf") catch @panic("MemoryError"),
        .utf16 => out.appendSlice(a, "\xff\xfe") catch @panic("MemoryError"),
        .utf32 => out.appendSlice(a, "\xff\xfe\x00\x00") catch @panic("MemoryError"),
        else => {},
    };
    // Its code points (a lone surrogate too).
    var cps = std.ArrayList(u21).empty;
    defer cps.deinit(a);
    var i: usize = 0;
    while (i < s.len) {
        const d = __zy_wtf8_cp(s, i);
        cps.append(a, d.cp) catch @panic("MemoryError");
        i += d.n;
    }
    if (c == .utf7) {
        __zy_utf7_encode(&out, cps.items);
        return .{ .bytes = out.toOwnedSlice(a) catch out.items, .count = cps.items.len };
    }
    if (c == .punycode) {
        __zy_punycode_encode(&out, cps.items);
        return .{ .bytes = out.toOwnedSlice(a) catch out.items, .count = cps.items.len };
    }
    if (c == .idna) return __zy_idna_encode_try(s, cps.items.len);
    const why: []const u8 = switch (c) {
        .ascii => "ordinal not in range(128)",
        .latin1 => "ordinal not in range(256)",
        .cp1252, .latin9, .charmap => "character maps to <undefined>",
        else => "surrogates not allowed",
    };
    var k: usize = 0;
    while (k < cps.items.len) {
        if (try __zy_enc_put(&out, cx, cps.items[k])) {
            k += 1;
            continue;
        }
        // The run of characters it has not (CPython reports them at once;
        // the UTF-16 and UTF-32 encoders, one by one).
        var e = k + 1;
        const one = switch (c) {
            .utf16, .utf16le, .utf16be, .utf32, .utf32le, .utf32be => true,
            else => false,
        };
        while (!one and e < cps.items.len and !(try __zy_enc_has_x_try(cx, cps.items[e]))) e += 1;
        k = try __zy_enc_error(&out, cx, errors, cps.items, k, e, why);
    }
    return .{ .bytes = out.toOwnedSlice(a) catch out.items, .count = cps.items.len };
}

// ---- `_zycodecs`: what stdlib/_codecs.py builds the codec functions on ----

/// `(bytes, characters taken)` and `(text, bytes taken)`.
const __ZyCodecBytesN = struct { ZyBytes, ZyInt };
const __ZyCodecStrN = struct { []const u8, ZyInt };

/// The errors argument of a codec function (`None`: strict).
fn __zy_codec_errors(errors: anytype) []const u8 {
    const T = @TypeOf(errors);
    if (comptime T == @TypeOf(null)) return "strict";
    if (comptime @typeInfo(T) == .optional) return if (errors) |e| __zy_codec_errors(e) else "strict";
    if (comptime T == ZyAny) if (errors == .none) return "strict";
    return __zy_str(errors);
}

/// The bytes of a bytes-like argument (a text is CPython's TypeError).
fn __zy_codec_buf_try(x: anytype) __zy_RErr![]const u8 {
    const T = @TypeOf(x);
    // What a function that always raises gives (never reached).
    if (comptime T == void) unreachable;
    if (comptime isStringType(T)) return __zy_raise(__ZY_TYPE_ERROR, "a bytes-like object is required, not 'str'");
    if (comptime T == ZyAny) if (!x.builtinValue().isBytesLike())
        return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "a bytes-like object is required, not '{s}'", .{x.pyType()}) catch "a bytes-like object is required");
    return __zy_b_view(x);
}
/// A text argument (anything else is CPython's TypeError).
fn __zy_codec_text_try(x: anytype) __zy_RErr![]const u8 {
    const T = @TypeOf(x);
    if (comptime T == void) unreachable;
    if (comptime isStringType(T)) return x;
    if (comptime T == ZyAny) if (x.strOf()) |s| return s;
    const name: []const u8 = if (comptime T == ZyAny) x.pyType() else if (comptime T == ZyBytes) "bytes" else if (comptime T == ZyBytearray) "bytearray" else @typeName(T);
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "argument 1 must be str, not {s}", .{name}) catch "argument 1 must be str");
}

/// `encode(text, codec, errors)`: `(bytes, characters taken)`.
fn __zy__zycodecs_encode_try(s: anytype, codec: []const u8, errors: anytype) __zy_RErr!__ZyCodecBytesN {
    const r = try __zy_encode_x_try(try __zy_codec_text_try(s), .{ .c = try __zy_codec_try(codec) }, __zy_codec_errors(errors), true);
    return .{ .{ .data = r.bytes }, ZyInt.fromI64(@intCast(r.count)) };
}
fn __zy__zycodecs_encode(s: anytype, codec: []const u8, errors: anytype) __ZyCodecBytesN {
    return __zy__zycodecs_encode_try(s, codec, errors) catch __zy_unhandled();
}
/// `decode(data, codec, errors, final)`: `(text, bytes taken)`.
fn __zy__zycodecs_decode_try(data: anytype, codec: []const u8, errors: anytype, final: bool) __zy_RErr!__ZyCodecStrN {
    const r = try __zy_decode_x_try(try __zy_codec_buf_try(data), .{ .c = try __zy_codec_try(codec) }, __zy_codec_errors(errors), final);
    return .{ r.text, ZyInt.fromI64(@intCast(r.consumed)) };
}
fn __zy__zycodecs_decode(data: anytype, codec: []const u8, errors: anytype, final: bool) __ZyCodecStrN {
    return __zy__zycodecs_decode_try(data, codec, errors, final) catch __zy_unhandled();
}
/// `charmap_encode(text, errors, mapping)` through any mapping, and
/// `charmap_encode_packed(text, errors, table)` through an `EncodingMap`'s
/// packed table.
fn __zy_cmap_encode_try(s: anytype, errors: anytype, m: __ZyCharmap) __zy_RErr!__ZyCodecBytesN {
    const r = try __zy_encode_x_try(try __zy_codec_text_try(s), .{ .c = .charmap, .map = m }, __zy_codec_errors(errors), false);
    return .{ .{ .data = r.bytes }, ZyInt.fromI64(@intCast(r.count)) };
}
fn __zy__zycodecs_charmap_encode_try(s: anytype, errors: anytype, mapping: anytype) __zy_RErr!__ZyCodecBytesN {
    return __zy_cmap_encode_try(s, errors, .{ .any = ZyAny.from(mapping) });
}
fn __zy__zycodecs_charmap_encode(s: anytype, errors: anytype, mapping: anytype) __ZyCodecBytesN {
    return __zy__zycodecs_charmap_encode_try(s, errors, mapping) catch __zy_unhandled();
}
fn __zy__zycodecs_charmap_encode_packed_try(s: anytype, errors: anytype, table: anytype) __zy_RErr!__ZyCodecBytesN {
    return __zy_cmap_encode_try(s, errors, .{ .packed_map = try __zy_codec_buf_try(table) });
}
fn __zy__zycodecs_charmap_encode_packed(s: anytype, errors: anytype, table: anytype) __ZyCodecBytesN {
    return __zy__zycodecs_charmap_encode_packed_try(s, errors, table) catch __zy_unhandled();
}
/// `charmap_decode(data, errors, mapping)`: a decoding table (a text) or
/// any mapping.
fn __zy__zycodecs_charmap_decode_try(data: anytype, errors: anytype, mapping: anytype) __zy_RErr!__ZyCodecStrN {
    const M = @TypeOf(mapping);
    const m: __ZyCharmap = if (comptime isStringType(M)) .{ .table = mapping } else blk: {
        const v = ZyAny.from(mapping);
        break :blk if (v == .str) .{ .table = v.str } else .{ .any = v };
    };
    const s = try __zy_codec_buf_try(data);
    const r = try __zy_decode_x_try(s, .{ .c = .charmap, .map = m }, __zy_codec_errors(errors), true);
    return .{ r.text, ZyInt.fromI64(@intCast(r.consumed)) };
}
fn __zy__zycodecs_charmap_decode(data: anytype, errors: anytype, mapping: anytype) __ZyCodecStrN {
    return __zy__zycodecs_charmap_decode_try(data, errors, mapping) catch __zy_unhandled();
}
/// `charmap_build(table)` for an `EncodingMap`: each character's byte,
/// packed and sorted by character (U+FFFE skipped; a later byte wins).
fn __zy__zycodecs_charmap_build(t: anytype) ZyBytes {
    const tbl = __zy_cmap_table(__zy_str(t));
    var pairs: [256]u32 = undefined;
    var n: usize = 0;
    for (tbl, 0..) |cp, b| {
        if (cp == 0xFFFE) continue;
        // Packed as (cp << 8 | byte); the same character again: the later byte.
        var found = false;
        for (pairs[0..n]) |*p| if (p.* >> 8 == cp) {
            p.* = (@as(u32, cp) << 8) | @as(u32, @intCast(b));
            found = true;
        };
        if (!found) {
            pairs[n] = (@as(u32, cp) << 8) | @as(u32, @intCast(b));
            n += 1;
        }
    }
    std.mem.sort(u32, pairs[0..n], {}, std.sort.asc(u32));
    const out = __zy_str_alloc().alloc(u8, n * 4) catch @panic("MemoryError");
    for (pairs[0..n], 0..) |p, k| {
        out[k * 4] = @intCast(p >> 24);
        out[k * 4 + 1] = @intCast((p >> 16) & 0xFF);
        out[k * 4 + 2] = @intCast((p >> 8) & 0xFF);
        out[k * 4 + 3] = @intCast(p & 0xFF);
    }
    return .{ .data = out };
}
/// `escape_encode(data)`: the bytes as a bytes literal writes them
/// (without the quotes; `"` as it is).
fn __zy__zycodecs_escape_encode(data: anytype) ZyBytes {
    const s = __zy_b_view(data);
    const a = __zy_str_alloc();
    var out = std.ArrayList(u8).empty;
    for (s) |b| {
        var hb: [4]u8 = undefined;
        const t: []const u8 = switch (b) {
            '\\' => "\\\\",
            '\'' => "\\'",
            '\t' => "\\t",
            '\n' => "\\n",
            '\r' => "\\r",
            else => if (b < 0x20 or b >= 0x7F) std.fmt.bufPrint(&hb, "\\x{x:0>2}", .{b}) catch "" else __zy_byte_slices[b..][0..1],
        };
        out.appendSlice(a, t) catch @panic("MemoryError");
    }
    return .{ .data = out.items };
}
/// `escape_decode(data, errors)`: a bytes literal's escapes replaced;
/// `(bytes, bytes taken)`. Only `strict`, `ignore` and `replace` (CPython's
/// ValueError for the rest).
fn __zy__zycodecs_escape_decode_try(data: anytype, errors_in: anytype) __zy_RErr!__ZyCodecBytesN {
    const s = try __zy_codec_buf_try(data);
    const errors = __zy_codec_errors(errors_in);
    const a = __zy_str_alloc();
    var out = std.ArrayList(u8).empty;
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] != '\\') {
            out.append(a, s[i]) catch @panic("MemoryError");
            i += 1;
            continue;
        }
        i += 1;
        if (i >= s.len) return __zy_raise(__ZY_VALUE_ERROR, "Trailing \\ in string");
        const e = s[i];
        i += 1;
        const v: ?u8 = switch (e) {
            '\n' => null,
            '\\' => '\\',
            '\'' => '\'',
            '"' => '"',
            'b' => 0x08,
            'f' => 0x0C,
            't' => '\t',
            'n' => '\n',
            'r' => '\r',
            'v' => 0x0B,
            'a' => 0x07,
            '0'...'7' => blk: {
                var x: u32 = e - '0';
                var k: usize = 0;
                while (k < 2 and i < s.len and s[i] >= '0' and s[i] <= '7') : (k += 1) {
                    x = (x << 3) + (s[i] - '0');
                    i += 1;
                }
                break :blk @intCast(x & 0xFF);
            },
            'x' => blk: {
                if (i + 1 < s.len) {
                    const hi = std.fmt.charToDigit(s[i], 16) catch null;
                    const lo = std.fmt.charToDigit(s[i + 1], 16) catch null;
                    if (hi != null and lo != null) {
                        i += 2;
                        break :blk hi.? * 16 + lo.?;
                    }
                }
                // An invalid `\x`: the handler, over what it read.
                const pos = i - 2;
                while (i < s.len and i < pos + 4 and (std.fmt.charToDigit(s[i], 16) catch null) != null) i += 1;
                if (std.mem.eql(u8, errors, "strict"))
                    return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(a, "invalid \\x escape at position {d}", .{pos}) catch "invalid \\x escape");
                if (std.mem.eql(u8, errors, "replace")) {
                    out.append(a, '?') catch @panic("MemoryError");
                } else if (!std.mem.eql(u8, errors, "ignore"))
                    return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(a, "decoding error; unknown error handling code: {s}", .{errors}) catch "decoding error");
                continue;
            },
            else => {
                out.append(a, '\\') catch @panic("MemoryError");
                out.append(a, e) catch @panic("MemoryError");
                continue;
            },
        };
        if (v) |x| out.append(a, x) catch @panic("MemoryError");
    }
    return .{ .{ .data = out.items }, ZyInt.fromI64(@intCast(s.len)) };
}
fn __zy__zycodecs_escape_decode(data: anytype, errors: anytype) __ZyCodecBytesN {
    return __zy__zycodecs_escape_decode_try(data, errors) catch __zy_unhandled();
}
