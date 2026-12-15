// ---- runtime/07_strings_split_lines.zig ----
fn __zy_str_split_x_try(s: []const u8, sep: ?[]const u8, maxsplit: i64) __zy_RErr!ZyList([]const u8) {
    if (sep != null and sep.?.len == 0) return __zy_raise(__ZY_VALUE_ERROR, "empty separator");
    return __zy_str_split_x(s, sep, maxsplit);
}
fn __zy_str_rsplit_x_try(s: []const u8, sep: ?[]const u8, maxsplit: i64) __zy_RErr!ZyList([]const u8) {
    if (sep != null and sep.?.len == 0) return __zy_raise(__ZY_VALUE_ERROR, "empty separator");
    return __zy_str_rsplit_x(s, sep, maxsplit);
}
fn __zy_b_split_x_try(s: []const u8, sep: ?[]const u8, maxsplit: i64) __zy_RErr!ZyList([]const u8) {
    if (sep != null and sep.?.len == 0) return __zy_raise(__ZY_VALUE_ERROR, "empty separator");
    return __zy_b_split_x(s, sep, maxsplit);
}
fn __zy_b_rsplit_x_try(s: []const u8, sep: ?[]const u8, maxsplit: i64) __zy_RErr!ZyList([]const u8) {
    if (sep != null and sep.?.len == 0) return __zy_raise(__ZY_VALUE_ERROR, "empty separator");
    return __zy_b_rsplit_x(s, sep, maxsplit);
}
fn __zy_empty_sep() noreturn {
    __zy_raise(__ZY_VALUE_ERROR, "empty separator") catch {};
    __zy_unhandled();
}
/// `split(sep, maxsplit)`; `sep == null` parte por espacios (y descarta los
/// de los extremos); `maxsplit < 0` es sin límite.
fn __zy_str_split_x(s: []const u8, sep: ?[]const u8, maxsplit: i64) ZyList([]const u8) {
    var out = ZyList([]const u8).init();
    var done: i64 = 0;
    if (sep) |sp| {
        if (sp.len == 0) __zy_empty_sep();
        var i: usize = 0;
        while (maxsplit < 0 or done < maxsplit) : (done += 1) {
            const at = std.mem.indexOfPos(u8, s, i, sp) orelse break;
            out.append(s[i..at]);
            i = at + sp.len;
        }
        out.append(s[i..]);
        return out;
    }
    var i: usize = 0;
    while (true) {
        while (i < s.len) {
            const k = __zy_ws_len(s, i);
            if (k == 0) break;
            i += k;
        }
        if (i >= s.len) break;
        if (maxsplit >= 0 and done >= maxsplit) {
            out.append(s[i..]);
            break;
        }
        const a = i;
        while (i < s.len and __zy_ws_len(s, i) == 0) i += __zy_utf8_size(s[i]);
        out.append(s[a..@min(i, s.len)]);
        done += 1;
    }
    return out;
}
fn __zy_str_rsplit_x(s: []const u8, sep: ?[]const u8, maxsplit: i64) ZyList([]const u8) {
    if (maxsplit < 0) return __zy_str_split_x(s, sep, -1);
    var parts = std.ArrayList([]const u8).empty;
    defer parts.deinit(__zy_coll_alloc());
    var done: i64 = 0;
    if (sep) |sp| {
        if (sp.len == 0) __zy_empty_sep();
        var j: usize = s.len;
        while (done < maxsplit) : (done += 1) {
            const at = std.mem.lastIndexOf(u8, s[0..j], sp) orelse break;
            parts.append(__zy_coll_alloc(), s[at + sp.len .. j]) catch @panic("MemoryError");
            j = at;
        }
        parts.append(__zy_coll_alloc(), s[0..j]) catch @panic("MemoryError");
    } else {
        var j: usize = s.len;
        while (true) {
            while (j > 0) {
                const k = __zy_ws_len_back(s, j);
                if (k == 0) break;
                j -= k;
            }
            if (j == 0) break;
            if (done >= maxsplit) {
                parts.append(__zy_coll_alloc(), s[0..j]) catch @panic("MemoryError");
                break;
            }
            const b = j;
            while (j > 0 and __zy_ws_len_back(s, j) == 0) {
                j -= 1;
                while (j > 0 and (s[j] & 0xC0) == 0x80) j -= 1;
            }
            parts.append(__zy_coll_alloc(), s[j..b]) catch @panic("MemoryError");
            done += 1;
        }
    }
    var out = ZyList([]const u8).init();
    var k = parts.items.len;
    while (k > 0) {
        k -= 1;
        out.append(parts.items[k]);
    }
    return out;
}

/// Los saltos de línea de Python: \n \r \r\n \v \f \x1c \x1d \x1e \x85
///    . Devuelve los bytes del salto en `i`, o 0.
fn __zy_nl_len(s: []const u8, i: usize) usize {
    const b = s[i];
    switch (b) {
        '\n', 0x0b, 0x0c, 0x1c, 0x1d, 0x1e => return 1,
        '\r' => return if (i + 1 < s.len and s[i + 1] == '\n') 2 else 1,
        0xC2 => return if (i + 1 < s.len and s[i + 1] == 0x85) 2 else 0,
        0xE2 => return if (i + 2 < s.len and s[i + 1] == 0x80 and (s[i + 2] == 0xA8 or s[i + 2] == 0xA9)) 3 else 0,
        else => return 0,
    }
}
fn __zy_str_splitlines_x(s: []const u8, keepends: bool) ZyList([]const u8) {
    var out = ZyList([]const u8).init();
    var i: usize = 0;
    var start: usize = 0;
    while (i < s.len) {
        const k = __zy_nl_len(s, i);
        if (k == 0) {
            i += 1;
            continue;
        }
        out.append(if (keepends) s[start .. i + k] else s[start..i]);
        i += k;
        start = i;
    }
    if (start < s.len) out.append(s[start..]);
    return out;
}

/// ¿El punto de código `cp` está en `chars` (que puede tener caracteres
/// de varios bytes)? `chars == null`: espacio en blanco.
fn __zy_strip_has(cp: u21, chars: ?[]const u8) bool {
    const cs = chars orelse return __zy_cp_space(cp);
    var i: usize = 0;
    while (i < cs.len) {
        const d = __zy_cp_at(cs, i);
        if (d.cp == cp) return true;
        i += d.size;
    }
    return false;
}
fn __zy_str_strip_x(s: []const u8, chars: ?[]const u8, comptime left: bool, comptime right: bool) []const u8 {
    var lo: usize = 0;
    var hi: usize = s.len;
    if (left) while (lo < hi) {
        const d = __zy_cp_at(s, lo);
        if (!__zy_strip_has(d.cp, chars)) break;
        lo += d.size;
    };
    if (right) while (hi > lo) {
        var k = hi - 1;
        while (k > lo and (s[k] & 0xC0) == 0x80) k -= 1;
        const d = __zy_cp_at(s, k);
        if (!__zy_strip_has(d.cp, chars)) break;
        hi = k;
    };
    return s[lo..hi];
}

fn __zy_str_removeprefix(s: []const u8, p: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, s, p)) s[p.len..] else s;
}
fn __zy_str_removesuffix(s: []const u8, p: []const u8) []const u8 {
    return if (p.len > 0 and std.mem.endsWith(u8, s, p)) s[0 .. s.len - p.len] else s;
}

fn __zy_str_expandtabs(s: []const u8, tabsize: i64) []const u8 {
    if (std.mem.indexOfScalar(u8, s, '\t') == null) return s;
    var out = std.ArrayList(u8).empty;
    var col: i64 = 0;
    var i: usize = 0;
    while (i < s.len) {
        const b = s[i];
        if (b == '\t') {
            if (tabsize > 0) {
                const n = tabsize - @mod(col, tabsize);
                out.appendNTimes(__zy_str_alloc(), ' ', @intCast(n)) catch @panic("MemoryError");
                col += n;
            }
            i += 1;
            continue;
        }
        const k = __zy_utf8_size(b);
        out.appendSlice(__zy_str_alloc(), s[i..@min(i + k, s.len)]) catch @panic("MemoryError");
        col = if (b == '\n' or b == '\r') 0 else col + 1;
        i += k;
    }
    return out.toOwnedSlice(__zy_str_alloc()) catch out.items;
}

/// `casefold()`: the full case folding (`"ß"` → `"ss"`).
fn __zy_str_casefold(s: []const u8) []const u8 {
    if (__zy_str_ascii(s)) return __zy_str_ascii_case(s, false);
    return __zy_str_map_case(s, __zy_case_fold);
}

// ── Clases de caracteres (Unicode) ──
fn __zy_cp_has(c: u21, comptime flag: u16) bool {
    return __zy_cp_flags(c) & flag != 0;
}
fn __zy_cp_letter(c: u21) bool {
    if (c < 0x80) return std.ascii.isAlphabetic(@intCast(c));
    return __zy_cp_has(c, __zy_ucd.ALPHA);
}
fn __zy_cp_decimal(c: u21) bool {
    if (c < 0x80) return c >= '0' and c <= '9';
    return __zy_cp_has(c, __zy_ucd.DECIMAL);
}
fn __zy_cp_digit(c: u21) bool {
    if (c < 0x80) return c >= '0' and c <= '9';
    return __zy_cp_has(c, __zy_ucd.DIGIT);
}
fn __zy_cp_numeric(c: u21) bool {
    if (c < 0x80) return c >= '0' and c <= '9';
    return __zy_cp_has(c, __zy_ucd.NUMERIC);
}
fn __zy_str_all(s: []const u8, comptime f: fn (u21) bool) bool {
    if (s.len == 0) return false;
    var i: usize = 0;
    while (i < s.len) {
        const d = __zy_cp_at(s, i);
        if (!f(d.cp)) return false;
        i += d.size;
    }
    return true;
}
fn __zy_cp_alnum(c: u21) bool {
    return __zy_cp_letter(c) or __zy_cp_numeric(c);
}
fn __zy_str_isalpha_u(s: []const u8) bool { return __zy_str_all(s, __zy_cp_letter); }
fn __zy_str_isalnum_u(s: []const u8) bool { return __zy_str_all(s, __zy_cp_alnum); }
fn __zy_str_isdigit_u(s: []const u8) bool { return __zy_str_all(s, __zy_cp_digit); }
fn __zy_str_isdecimal(s: []const u8) bool { return __zy_str_all(s, __zy_cp_decimal); }
fn __zy_str_isnumeric(s: []const u8) bool { return __zy_str_all(s, __zy_cp_numeric); }
fn __zy_str_isspace_u(s: []const u8) bool { return __zy_str_all(s, __zy_cp_space); }
fn __zy_str_isascii(s: []const u8) bool { return __zy_str_ascii(s); }
fn __zy_cp_is_upper(c: u21) bool {
    if (c < 0x80) return c >= 'A' and c <= 'Z';
    return __zy_cp_has(c, __zy_ucd.UPPER);
}
fn __zy_cp_is_lower(c: u21) bool {
    if (c < 0x80) return c >= 'a' and c <= 'z';
    return __zy_cp_has(c, __zy_ucd.LOWER);
}
fn __zy_cp_is_title(c: u21) bool {
    return c >= 0x80 and __zy_cp_has(c, __zy_ucd.TITLE);
}
/// `islower()`/`isupper()`: no character of the other case (or titlecase),
/// and at least one of this one.
fn __zy_str_cased(s: []const u8, comptime want_upper: bool) bool {
    var cased = false;
    var i: usize = 0;
    while (i < s.len) {
        const d = __zy_cp_at(s, i);
        const up = __zy_cp_is_upper(d.cp);
        const lo = __zy_cp_is_lower(d.cp);
        if ((if (want_upper) lo else up) or __zy_cp_is_title(d.cp)) return false;
        if (if (want_upper) up else lo) cased = true;
        i += d.size;
    }
    return cased;
}
fn __zy_str_islower_u(s: []const u8) bool { return __zy_str_cased(s, false); }
fn __zy_str_isupper_u(s: []const u8) bool { return __zy_str_cased(s, true); }
fn __zy_str_istitle(s: []const u8) bool {
    var cased = false;
    var prev_cased = false;
    var i: usize = 0;
    while (i < s.len) {
        const d = __zy_cp_at(s, i);
        if (__zy_cp_is_upper(d.cp) or __zy_cp_is_title(d.cp)) {
            if (prev_cased) return false;
            prev_cased = true;
            cased = true;
        } else if (__zy_cp_is_lower(d.cp)) {
            if (!prev_cased) return false;
            prev_cased = true;
            cased = true;
        } else prev_cased = false;
        i += d.size;
    }
    return cased;
}
fn __zy_str_isprintable(s: []const u8) bool {
    var i: usize = 0;
    while (i < s.len) {
        const d = __zy_cp_at(s, i);
        const c = d.cp;
        if (c < 0x80) {
            if (c < 0x20 or c == 0x7F) return false;
        } else if (!__zy_cp_has(c, __zy_ucd.PRINTABLE)) return false;
        i += d.size;
    }
    return true;
}
fn __zy_str_isidentifier(s: []const u8) bool {
    if (s.len == 0) return false;
    var i: usize = 0;
    var first = true;
    while (i < s.len) {
        const d = __zy_cp_at(s, i);
        const c = d.cp;
        const ok = if (c < 0x80)
            c == '_' or std.ascii.isAlphabetic(@intCast(c)) or (!first and c >= '0' and c <= '9')
        else
            __zy_cp_flags(c) & @as(u16, if (first) __zy_ucd.XID_START else __zy_ucd.XID_CONTINUE) != 0;
        if (!ok) return false;
        first = false;
        i += d.size;
    }
    return true;
}

// ── unicodedata (`_zyunicode`): the database by code point ──
fn __zy_ucd_rec(cp: i64) *const __zy_ucd.Rec {
    return __zy_ucd.rec(if (cp < 0 or cp > 0x10FFFF) 0xFFFF else @intCast(cp));
}
fn __zy__zyunicode_category(cp: i64) []const u8 { return __zy_ucd.categories[__zy_ucd_rec(cp).cat]; }
fn __zy__zyunicode_bidirectional(cp: i64) []const u8 { return __zy_ucd.bidirectionals[__zy_ucd_rec(cp).bidi]; }
fn __zy__zyunicode_east_asian_width(cp: i64) []const u8 { return __zy_ucd.widths[__zy_ucd_rec(cp).width]; }
fn __zy__zyunicode_combining(cp: i64) ZyInt { return ZyInt.fromI64(__zy_ucd_rec(cp).combining); }
fn __zy__zyunicode_mirrored(cp: i64) ZyInt { return ZyInt.fromI64(@intFromBool(__zy_ucd_rec(cp).flags & __zy_ucd.MIRRORED != 0)); }
fn __zy__zyunicode_decimal(cp: i64) ZyInt { return ZyInt.fromI64(__zy_ucd_rec(cp).decimal); }
fn __zy__zyunicode_digit(cp: i64) ZyInt { return ZyInt.fromI64(__zy_ucd_rec(cp).digit); }
/// The numeric value, or NaN when the character has none.
fn __zy__zyunicode_numeric(cp: i64) f64 { return __zy_ucd_rec(cp).numeric orelse std.math.nan(f64); }
const __zy_unicode_names = @embedFile("zy_unicode_names.txt");
/// The character's name, or "" (Hangul syllables and ideographs are
/// computed: their names end in the code point).
fn __zy__zyunicode_name(cp: i64) []const u8 {
    if ((cp >= 0x3400 and cp <= 0x4DBF) or (cp >= 0x4E00 and cp <= 0x9FFF) or (cp >= 0x20000 and cp <= 0x323AF)) {
        if (std.mem.eql(u8, __zy__zyunicode_category(cp), "Lo"))
            return std.fmt.allocPrint(__zy_str_alloc(), "CJK UNIFIED IDEOGRAPH-{X}", .{cp}) catch "";
    }
    var it = std.mem.splitScalar(u8, __zy_unicode_names, '\n');
    while (it.next()) |line| {
        if (line.len == 0 or line[0] == '=') continue;
        const semi = std.mem.lastIndexOfScalar(u8, line, ';') orelse continue;
        const v = std.fmt.parseInt(i64, line[semi + 1 ..], 16) catch continue;
        if (v == cp) return line[0..semi];
    }
    return "";
}
/// The code point named `name` (any case), or -1.
fn __zy__zyunicode_lookup(name: []const u8) ZyInt {
    return ZyInt.fromI64(__zy_ucd_lookup(name));
}
fn __zy_ucd_lookup(name: []const u8) i64 {
    var buf: [128]u8 = undefined;
    if (name.len == 0 or name.len > buf.len) return -1;
    const up = std.ascii.upperString(&buf, name);
    inline for (.{ "CJK UNIFIED IDEOGRAPH-", "CJK COMPATIBILITY IDEOGRAPH-", "TANGUT IDEOGRAPH-", "KHITAN SMALL SCRIPT CHARACTER-", "NUSHU CHARACTER-", "EGYPTIAN HIEROGLYPH-" }) |p| {
        if (std.mem.startsWith(u8, up, p)) {
            const cp = std.fmt.parseInt(i64, up[p.len..], 16) catch return -1;
            return if (__zy__zyunicode_name(cp).len > 0) cp else -1;
        }
    }
    var it = std.mem.splitScalar(u8, __zy_unicode_names, '\n');
    while (it.next()) |line| {
        const semi = std.mem.lastIndexOfScalar(u8, line, ';') orelse continue;
        const nm = if (line.len > 0 and line[0] == '=') line[1..semi] else line[0..semi];
        if (std.mem.eql(u8, nm, up)) return std.fmt.parseInt(i64, line[semi + 1 ..], 16) catch -1;
    }
    return -1;
}
const __zy_ucd_norm = @import("zy_unicode_norm.zig");
/// `unicodedata.decomposition`: `"0065 0301"`, `"<compat> 0020"` or "".
fn __zy__zyunicode_decomposition(cp: i64) []const u8 {
    const ds = &__zy_ucd_norm.decomps;
    var lo: usize = 0;
    var hi: usize = ds.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (ds[mid].cp < cp) lo = mid + 1 else hi = mid;
    }
    return if (lo < ds.len and ds[lo].cp == cp) ds[lo].d else "";
}
/// The canonical composite of `a` and `b`, or -1.
fn __zy__zyunicode_compose(a: i64, b: i64) ZyInt {
    return ZyInt.fromI64(__zy_ucd_compose(a, b));
}
fn __zy_ucd_compose(a: i64, b: i64) i64 {
    const ps = &__zy_ucd_norm.pairs;
    var lo: usize = 0;
    var hi: usize = ps.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (ps[mid][0] < a or (ps[mid][0] == a and ps[mid][1] < b)) lo = mid + 1 else hi = mid;
    }
    return if (lo < ps.len and ps[lo][0] == a and ps[lo][1] == b) ps[lo][2] else -1;
}

// ── bytes / bytearray: los métodos, con semántica de bytes ──
//
// Posiciones por byte (no por carácter), espacios y mayúsculas solo ASCII,
// como Python. Reciben y dan `[]const u8`; el generador envuelve lo que
// vuelve en `bytes` o `bytearray` según el receptor.
const __ZyBSpan = struct { a: i64, b: i64, n: i64 };
fn __zy_b_adjust(s: []const u8, start: ?i64, end: ?i64) __ZyBSpan {
    const n: i64 = @intCast(s.len);
    var a: i64 = start orelse 0;
    var b: i64 = end orelse n;
    if (b > n) b = n else if (b < 0) {
        b += n;
        if (b < 0) b = 0;
    }
    if (a < 0) {
        a += n;
        if (a < 0) a = 0;
    }
    return .{ .a = a, .b = b, .n = n };
}
fn __zy_b_part(s: []const u8, sp: __ZyBSpan) []const u8 {
    if (sp.a >= sp.b) return s[0..0];
    return s[@intCast(sp.a)..@intCast(sp.b)];
}
fn __zy_b_count_x(s: []const u8, sub: []const u8, start: ?i64, end: ?i64) ZyInt {
    const sp = __zy_b_adjust(s, start, end);
    if (sub.len == 0) return ZyInt.fromI64(if (sp.a <= sp.b) sp.b - sp.a + 1 else 0);
    if (sp.a > sp.b) return ZyInt.fromI64(0);
    const p = __zy_b_part(s, sp);
    if (sub.len == 1) return ZyInt.fromI64(@intCast(__zy_count_byte(p, sub[0])));
    return ZyInt.fromI64(@intCast(std.mem.count(u8, p, sub)));
}
fn __zy_b_find_pos(s: []const u8, sub: []const u8, start: ?i64, end: ?i64, comptime last: bool) i64 {
    const sp = __zy_b_adjust(s, start, end);
    if (sp.a > sp.b) return -1;
    if (sub.len == 0) return if (last) sp.b else sp.a;
    const p = __zy_b_part(s, sp);
    const idx = if (last) std.mem.lastIndexOf(u8, p, sub) else std.mem.indexOf(u8, p, sub);
    return if (idx) |i| sp.a + @as(i64, @intCast(i)) else -1;
}
