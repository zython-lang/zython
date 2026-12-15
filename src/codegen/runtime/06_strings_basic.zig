// ---- runtime/06_strings_basic.zig ----
fn __zy_str_alloc() std.mem.Allocator { return __zy_a_str; }

// ── Texto por caracteres ──────────────────────────────────────────
//
// Un `str` de Python es una secuencia de **caracteres**, no de bytes:
// `len("añejo")` es 5 en cualquier alfabeto. Aquí el texto se guarda como
// UTF-8, así que cada operación que habla de posiciones tiene que contar
// caracteres y no bytes. Los bytes de continuación de UTF-8 son los que
// valen `10xxxxxx`, así que contar caracteres es contar los que no lo son.
//
// El caso corriente es texto ASCII, donde cada carácter es un byte y no
// hay nada que recorrer. Por eso todo pasa primero por una comprobación
// vectorizada de "¿hay algún byte alto?", y por una caché: el idioma
// `while i < len(s)` llama a `len` en cada vuelta, y sin recordar la
// respuesta un bucle sobre un texto largo pasaría a ser cuadrático.
const __ZyStrLenCache = struct {
    ptr: usize = 0,
    bytes: usize = 0,
    chars: usize = 0,
};
var __zy_strlen_cache = [_]__ZyStrLenCache{.{}} ** 8;

// ¿Es todo ASCII? De 16 en 16 bytes: un texto normal se despacha en unos
// pocos ciclos y no se llega a contar nada.
fn __zy_str_ascii(s: []const u8) bool {
    var i: usize = 0;
    const V = @Vector(16, u8);
    while (i + 16 <= s.len) : (i += 16) {
        const v: V = s[i..][0..16].*;
        if (@reduce(.Or, v) >= 0x80) return false;
    }
    while (i < s.len) : (i += 1) {
        if (s[i] >= 0x80) return false;
    }
    return true;
}

// Cuántos caracteres tiene el texto.
fn __zy_str_len(s: []const u8) usize {
    if (s.len == 0) return 0;
    const key = @intFromPtr(s.ptr);
    const slot = (key >> 4) & 7;
    const c = __zy_strlen_cache[slot];
    if (c.ptr == key and c.bytes == s.len) return c.chars;
    var n: usize = s.len;
    if (!__zy_str_ascii(s)) {
        n = 0;
        for (s) |b| {
            if ((b & 0xC0) != 0x80) n += 1;
        }
    }
    __zy_strlen_cache[slot] = .{ .ptr = key, .bytes = s.len, .chars = n };
    return n;
}

// Cuántos bytes ocupa el carácter que empieza en `i`.
fn __zy_utf8_size(b: u8) usize {
    if (b < 0x80) return 1;
    if (b >= 0xF0) return 4;
    if (b >= 0xE0) return 3;
    if (b >= 0xC0) return 2;
    return 1; // byte suelto: se trata como uno, no se pierde
}

// Los caracteres de un texto, cada uno como texto (lo que recorre una
// comprehension `[... for c in s]`): trozos del propio texto, sin copiarlo.
fn __zy_str_chars(s: []const u8) []const []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) i += __zy_utf8_size(s[i]);
    const out = __zy_coll_alloc().alloc([]const u8, n) catch @panic("MemoryError");
    i = 0;
    for (out) |*c| {
        const b = s[i];
        if (b < 0x80) {
            c.* = __zy_chr_bytes[b][0..1];
            i += 1;
        } else {
            const k = __zy_utf8_size(b);
            c.* = s[i..@min(i + k, s.len)];
            i += k;
        }
    }
    return out;
}

// El byte donde empieza el carácter número `ci`. `s.len` si se pasa.
fn __zy_str_byte_off(s: []const u8, ci: usize) usize {
    // (ASCII: as many characters as bytes, which the length's cache knows
    // without going through the text again: `text[i]` in a loop is O(1).)
    if (__zy_str_len(s) == s.len) return @min(ci, s.len);
    var i: usize = 0;
    var n: usize = 0;
    while (i < s.len and n < ci) : (n += 1) i += __zy_utf8_size(s[i]);
    return i;
}

// `s[i]` -> a 1-char string, applying Python negative-index semantics and
// raising IndexError on out-of-range access. ASCII characters return an
// interned singleton slice (`__zy_chr_bytes`) so extracting a single char
// never pins the parent string in the GC.
fn __zy_str_at(s: []const u8, i: i64) []const u8 {
    const slen = __zy_str_len(s);
    const n: i64 = @intCast(slen);
    var idx = i;
    if (idx < 0) idx += n;
    if (idx < 0 or idx >= n) @panic("IndexError: string index out of range");
    const u: usize = @intCast(idx);
    if (slen == s.len) return __zy_chr_bytes[s[u]][0..1];
    const a = __zy_str_byte_off(s, u);
    const b = s[a];
    if (b < 0x80) return __zy_chr_bytes[b][0..1];
    return s[a .. a + __zy_utf8_size(b)];
}

// `s[lo:hi:step]` por caracteres. Con paso 1 es un subrango de los bytes
// originales (no copia); con cualquier otro paso hay que construirlo.
fn __zy_str_slice(s: []const u8, lo: i64, hi: i64, step: i64) []const u8 {
    const slen = __zy_str_len(s);
    const n: i64 = @intCast(slen);
    const st: i64 = if (step == 0) 1 else step;
    var a: i64 = if (lo == std.math.maxInt(i64)) (if (st > 0) 0 else n - 1) else lo;
    var b: i64 = if (hi == std.math.minInt(i64)) (if (st > 0) n else -1) else hi;
    if (a < 0) a += n;
    if (b < 0 and hi != std.math.minInt(i64)) b += n;
    if (st > 0) {
        a = @max(a, 0);
        b = @min(b, n);
        if (a >= b) return "";
        if (st == 1) {
            const ba = if (slen == s.len) @as(usize, @intCast(a)) else __zy_str_byte_off(s, @intCast(a));
            const bb = if (slen == s.len) @as(usize, @intCast(b)) else __zy_str_byte_off(s, @intCast(b));
            if (bb - ba == 1 and s[ba] < 0x80) return __zy_chr_bytes[s[ba]][0..1];
            return s[ba..bb];
        }
    } else {
        a = @min(a, n - 1);
        if (a < 0) return "";
    }
    if (slen == s.len) {
        // ASCII fast path: exact O(N) allocation with zero UTF-8 lookups.
        const count: usize = if (st > 0)
            @intCast(@divTrunc(b - a - 1, st) + 1)
        else blk: {
            if (a <= b) return "";
            break :blk @intCast(@divTrunc(a - b - 1, -st) + 1);
        };
        const buf = __zy_str_alloc().alloc(u8, count) catch @panic("MemoryError");
        if (st == -1) {
            var pos: usize = @intCast(a);
            var out_i: usize = 0;
            while (out_i < count) : (out_i += 1) {
                buf[out_i] = s[pos];
                pos -%= 1;
            }
        } else {
            var k: i64 = a;
            var out_i: usize = 0;
            while (out_i < count) : ({ out_i += 1; k += st; }) {
                buf[out_i] = s[@intCast(k)];
            }
        }
        return buf;
    }
    // UTF-8 O(N) path: collect codepoint byte starts in one linear pass (never O(N^2)).
    const sa = __zy_str_alloc();
    var out = std.ArrayList(u8).empty;
    if (st > 0) {
        var off = __zy_str_byte_off(s, @intCast(a));
        var k: i64 = a;
        while (k < b and off < s.len) {
            const clen = __zy_utf8_size(s[off]);
            out.appendSlice(sa, s[off .. off + clen]) catch @panic("MemoryError");
            const next_k = k + st;
            while (k < next_k and off < s.len) : (k += 1) off += __zy_utf8_size(s[off]);
        }
    } else {
        if (a <= b) return "";
        const hi_c: usize = @intCast(a);
        const lo_c: usize = @intCast(@max(b + 1, 0));
        const span = hi_c - lo_c + 1;
        const offs = __zy_alloc_for(usize).alloc(usize, span) catch @panic("MemoryError");
        defer __zy_alloc_for(usize).free(offs);
        var off = __zy_str_byte_off(s, lo_c);
        for (0..span) |idx| {
            offs[idx] = off;
            off += __zy_utf8_size(s[off]);
        }
        var k: i64 = a;
        while (k > b and k >= 0) : (k += st) {
            const o = offs[@intCast(k - @as(i64, @intCast(lo_c)))];
            out.appendSlice(sa, s[o .. o + __zy_utf8_size(s[o])]) catch @panic("MemoryError");
        }
    }
    return out.items;
}

// El índice de carácter que corresponde al byte `bo`. Lo necesitan los
// métodos que devuelven una posición (`find`, `index`, `rfind`): por
// dentro buscan sobre bytes, pero lo que devuelven es una posición del
// texto, y en Python eso se cuenta en caracteres.
fn __zy_str_char_off(s: []const u8, bo: i64) i64 {
    if (bo <= 0) return bo;
    const target: usize = @min(@as(usize, @intCast(bo)), s.len);
    // Check only the prefix `s[0..target]` (never scan the entire string!).
    if (__zy_str_ascii(s[0..target])) return @intCast(target);
    var i: usize = 0;
    var n: i64 = 0;
    while (i < target) : (n += 1) i += __zy_utf8_size(s[i]);
    return n;
}

// `str * n` / `n * str` repetition.
/// A str method's str argument that may be None (`s.replace("%s", url)`
/// with `url` None): the str, or CPython's TypeError `msg`.
fn __zy_str_arg(x: anytype, comptime msg: []const u8) []const u8 {
    const T = @TypeOf(x);
    if (comptime @typeInfo(T) == .optional) {
        if (x) |v| return __zy_str_arg(v, msg);
    } else if (comptime T != void and T != @TypeOf(null)) {
        return __zy_conv_as([]const u8, x);
    }
    __zy_raise(__ZY_TYPE_ERROR, msg) catch {};
    __zy_unhandled();
}
/// `seq * n` of a dynamic value: the count as an index, CPython's
/// OverflowError when it does not fit one.
fn __zy_repeat_count(n: ZyAny) __zy_RErr!i64 {
    if (n == .boolean) return @intFromBool(n.boolean);
    const z = n.asZyInt();
    if (z.isBig()) return __zy_raise(__ZY_OVERFLOW_ERROR, "cannot fit 'int' into an index-sized integer");
    return z.small();
}
/// `s * count` where what it raises can be caught: CPython's OverflowError
/// when the result's length does not fit, MemoryError when it cannot be
/// made.
fn __zy_str_repeat_try(s: []const u8, count: i64, comptime too_long: []const u8) __zy_RErr![]const u8 {
    if (count <= 0 or s.len == 0) return "";
    const c: usize = @intCast(count);
    const total = std.math.mul(usize, s.len, c) catch return __zy_raise(__ZY_OVERFLOW_ERROR, too_long);
    if (total > std.math.maxInt(i64)) return __zy_raise(__ZY_OVERFLOW_ERROR, too_long);
    const buf = __zy_str_alloc().alloc(u8, total) catch return __zy_raise(__ZY_MEMORY_ERROR, "");
    var i: usize = 0;
    while (i < c) : (i += 1) @memcpy(buf[i * s.len .. (i + 1) * s.len], s);
    return buf;
}
fn __zy_str_repeat(s: []const u8, n: anytype) []const u8 {
    const count: i64 = if (@TypeOf(n) == ZyInt) n.small() else @intCast(n);
    if (count <= 0 or s.len == 0) return "";
    const c: usize = @intCast(count);
    const buf = __zy_str_alloc().alloc(u8, s.len * c) catch return s;
    var i: usize = 0;
    while (i < c) : (i += 1) @memcpy(buf[i * s.len .. (i + 1) * s.len], s);
    return buf;
}

// ── Mayúsculas y minúsculas ───────────────────────────────────────
//
// Por punto de código, no por byte: `"añejo".upper()` tiene que dar
// `"AÑEJO"`. ASCII se resuelve aquí mismo; el resto, con la base de datos
// Unicode (`zy_unicode.zig`, que Zig solo lee si el programa la usa).
const __zy_ucd = @import("zy_unicode.zig");
fn __zy_cp_flags(c: u21) u16 {
    return __zy_ucd.rec(c).flags;
}
/// The simple (one-character) mappings.
fn __zy_cp_upper(c: u21) u21 {
    if (c < 128) return if (c >= 'a' and c <= 'z') c - 32 else c;
    const d = __zy_ucd.rec(c).up;
    return if (d == __zy_ucd.SPECIAL) c else @intCast(@as(i32, c) + d);
}
fn __zy_cp_lower(c: u21) u21 {
    if (c < 128) return if (c >= 'A' and c <= 'Z') c + 32 else c;
    const d = __zy_ucd.rec(c).lo;
    return if (d == __zy_ucd.SPECIAL) c else @intCast(@as(i32, c) + d);
}

// El punto de código que empieza en `i`, y cuántos bytes ocupa.
fn __zy_cp_at(s: []const u8, i: usize) struct { cp: u21, size: usize } {
    const size = __zy_utf8_size(s[i]);
    if (size == 1 or i + size > s.len) return .{ .cp = s[i], .size = 1 };
    const cp = std.unicode.utf8Decode(s[i .. i + size]) catch {
        // A lone surrogate (WTF-8, as `surrogateescape` leaves one): one
        // character, of category Cs.
        if (size == 3 and s[i] == 0xED and (s[i + 1] & 0xE0) == 0xA0 and (s[i + 2] & 0xC0) == 0x80)
            return .{ .cp = 0xD000 | (@as(u21, s[i + 1] & 0x3F) << 6) | (s[i + 2] & 0x3F), .size = 3 };
        return .{ .cp = s[i], .size = 1 };
    };
    return .{ .cp = cp, .size = size };
}

/// What a case change does with one character.
const __ZyCase = enum(u3) { up = 0, lo = 1, ti = 2, fold = 3, keep = 4 };

/// The full mapping of `c` (`"ß".upper()` is `"SS"`), written to `out`.
fn __zy_case_put(out: *std.ArrayList(u8), c: u21, k: __ZyCase, s: []const u8, i: usize, size: usize) void {
    var buf: [4]u8 = undefined;
    var r: u21 = c;
    if (k != .keep) {
        if (c < 128) {
            r = switch (k) {
                .up, .ti => if (c >= 'a' and c <= 'z') c - 32 else c,
                else => if (c >= 'A' and c <= 'Z') c + 32 else c,
            };
        } else {
            const rec = __zy_ucd.rec(c);
            const d = switch (k) {
                .up => rec.up,
                .lo => rec.lo,
                .ti => rec.ti,
                else => rec.fo,
            };
            if (d == __zy_ucd.SPECIAL) {
                out.appendSlice(__zy_str_alloc(), __zy_ucd.special(c, @intCast(@intFromEnum(k)))) catch @panic("MemoryError");
                return;
            }
            r = @intCast(@as(i32, c) + d);
            // Σ at the end of a word is ς (Unicode's Final_Sigma).
            if (k == .lo and c == 0x3A3 and __zy_final_sigma(s, i, size)) r = 0x3C2;
        }
    }
    const n = std.unicode.utf8Encode(r, &buf) catch blk: {
        buf[0] = s[i];
        break :blk 1;
    };
    out.appendSlice(__zy_str_alloc(), buf[0..n]) catch @panic("MemoryError");
}

/// Whether the Σ at `i` closes a word: a cased letter before it and none
/// after it, skipping case-ignorable characters on both sides.
fn __zy_final_sigma(s: []const u8, i: usize, size: usize) bool {
    var j = i;
    var before = false;
    while (j > 0) {
        j -= 1;
        while (j > 0 and (s[j] & 0xC0) == 0x80) j -= 1;
        const f = __zy_cp_flags(__zy_cp_at(s, j).cp);
        if (f & __zy_ucd.CASE_IGNORABLE != 0) continue;
        before = f & __zy_ucd.CASED != 0;
        break;
    }
    if (!before) return false;
    j = i + size;
    while (j < s.len) {
        const d = __zy_cp_at(s, j);
        const f = __zy_cp_flags(d.cp);
        if (f & __zy_ucd.CASE_IGNORABLE == 0) return f & __zy_ucd.CASED == 0;
        j += d.size;
    }
    return true;
}

// Recorre el texto aplicando `f` a cada punto de código. `f` recibe también
// si el carácter anterior tenía caja, que es lo que `title()` necesita, y
// devuelve qué hacer con él.
fn __zy_str_map_case(s: []const u8, comptime f: fn (u21, bool, usize) __ZyCase) []const u8 {
    var out = std.ArrayList(u8).empty;
    out.ensureTotalCapacity(__zy_str_alloc(), s.len) catch return s;
    var i: usize = 0;
    var prev_cased = false;
    while (i < s.len) {
        const d = __zy_cp_at(s, i);
        __zy_case_put(&out, d.cp, f(d.cp, prev_cased, i), s, i, d.size);
        prev_cased = __zy_cp_cased(d.cp);
        i += d.size;
    }
    // Del tamaño exacto: el resultado es un string fresco que el
    // compilador puede soltar, y soltarlo con otro tamaño que el de la
    // reserva corrompe el montón (un cambio de caja Unicode puede alargarlo).
    return out.toOwnedSlice(__zy_str_alloc()) catch out.items;
}
fn __zy_cp_cased(c: u21) bool {
    if (c < 128) return std.ascii.isAlphabetic(@intCast(c));
    return __zy_cp_flags(c) & __zy_ucd.CASED != 0;
}
fn __zy_cp_alpha(c: u21) bool {
    if (c < 128) return std.ascii.isAlphabetic(@intCast(c));
    return __zy_cp_flags(c) & __zy_ucd.ALPHA != 0;
}

fn __zy_case_up(_: u21, _: bool, _: usize) __ZyCase { return .up; }
fn __zy_case_low(_: u21, _: bool, _: usize) __ZyCase { return .lo; }
fn __zy_case_fold(_: u21, _: bool, _: usize) __ZyCase { return .fold; }
fn __zy_case_swap(c: u21, _: bool, _: usize) __ZyCase {
    if (c < 128) return if (c >= 'A' and c <= 'Z') .lo else .up;
    const fl = __zy_cp_flags(c);
    if (fl & __zy_ucd.UPPER != 0) return .lo;
    if (fl & __zy_ucd.LOWER != 0) return .up;
    return .keep;
}
fn __zy_case_cap(_: u21, _: bool, i: usize) __ZyCase {
    return if (i == 0) .ti else .lo;
}
fn __zy_case_title(_: u21, prev_cased: bool, _: usize) __ZyCase {
    return if (prev_cased) .lo else .ti;
}

fn __zy_str_upper(s: []const u8) []const u8 {
    if (__zy_str_ascii(s)) return __zy_str_ascii_case(s, true);
    return __zy_str_map_case(s, __zy_case_up);
}
fn __zy_str_lower(s: []const u8) []const u8 {
    if (__zy_str_ascii(s)) return __zy_str_ascii_case(s, false);
    return __zy_str_map_case(s, __zy_case_low);
}
fn __zy_str_ascii_case(s: []const u8, comptime up: bool) []const u8 {
    const out = __zy_str_alloc().alloc(u8, s.len) catch @panic("MemoryError");
    for (s, out) |c, *o| o.* = if (up) std.ascii.toUpper(c) else std.ascii.toLower(c);
    return out;
}
fn __zy_str_swapcase(s: []const u8) []const u8 { return __zy_str_map_case(s, __zy_case_swap); }
fn __zy_str_capitalize(s: []const u8) []const u8 { return __zy_str_map_case(s, __zy_case_cap); }
fn __zy_str_title(s: []const u8) []const u8 { return __zy_str_map_case(s, __zy_case_title); }

fn __zy_str_isdigit(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}
fn __zy_str_isalpha(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| if (!std.ascii.isAlphabetic(c)) return false;
    return true;
}
fn __zy_str_isalnum(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| if (!std.ascii.isAlphanumeric(c)) return false;
    return true;
}
fn __zy_str_isspace(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| if (!std.ascii.isWhitespace(c)) return false;
    return true;
}
fn __zy_str_islower(s: []const u8) bool {
    var has_cased = false;
    for (s) |c| {
        if (std.ascii.isUpper(c)) return false;
        if (std.ascii.isLower(c)) has_cased = true;
    }
    return has_cased;
}
fn __zy_str_isupper(s: []const u8) bool {
    var has_cased = false;
    for (s) |c| {
        if (std.ascii.isLower(c)) return false;
        if (std.ascii.isUpper(c)) has_cased = true;
    }
    return has_cased;
}

// True if byte `c` is in the strip set `chars`; when `chars` is empty the
// set is ASCII whitespace (Python's default for .strip() with no args).
fn __zy_str_in_set(c: u8, chars: []const u8) bool {
    if (chars.len == 0) return std.ascii.isWhitespace(c);
    return std.mem.indexOfScalar(u8, chars, c) != null;
}
fn __zy_str_strip(s: []const u8, chars: []const u8) []const u8 {
    var lo: usize = 0;
    var hi: usize = s.len;
    while (lo < hi and __zy_str_in_set(s[lo], chars)) lo += 1;
    while (hi > lo and __zy_str_in_set(s[hi - 1], chars)) hi -= 1;
    return s[lo..hi];
}
fn __zy_str_lstrip(s: []const u8, chars: []const u8) []const u8 {
    var lo: usize = 0;
    while (lo < s.len and __zy_str_in_set(s[lo], chars)) lo += 1;
    return s[lo..];
}
fn __zy_str_rstrip(s: []const u8, chars: []const u8) []const u8 {
    var hi: usize = s.len;
    while (hi > 0 and __zy_str_in_set(s[hi - 1], chars)) hi -= 1;
    return s[0..hi];
}

fn __zy_str_startswith(s: []const u8, prefix: []const u8) bool {
    return std.mem.startsWith(u8, s, prefix);
}
fn __zy_str_endswith(s: []const u8, suffix: []const u8) bool {
    return std.mem.endsWith(u8, s, suffix);
}

/// `s.count(sub)`: apariciones sin solaparse. Un solo byte (`"\n"`, lo
/// más común) se cuenta de 32 en 32 con comparación vectorial; una
/// subcadena más larga, saltando de coincidencia en coincidencia.
fn __zy_str_count(s: []const u8, sub: []const u8) ZyInt {
    // `"".count` cuenta posiciones entre caracteres, no entre bytes.
    if (sub.len == 0) return ZyInt.fromI64(@intCast(__zy_str_len(s) + 1));
    if (sub.len == 1) return ZyInt.fromI64(@intCast(__zy_count_byte(s, sub[0])));
    var n: i64 = 0;
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, s, i, sub)) |at| {
        n += 1;
        i = at + sub.len;
    }
    return ZyInt.fromI64(n);
}
fn __zy_count_byte(s: []const u8, b: u8) usize {
    const L = 32;
    const V = @Vector(L, u8);
    const splat: V = @splat(b);
    var n: usize = 0;
    var i: usize = 0;
    while (i + L <= s.len) : (i += L) {
        const v: V = s[i..][0..L].*;
        const m: u32 = @bitCast(v == splat);
        n += @popCount(m);
    }
    while (i < s.len) : (i += 1) n += @intFromBool(s[i] == b);
    return n;
}
// La búsqueda se hace sobre los bytes —UTF-8 se sincroniza solo, así que
// una subcadena nunca casa a medias—, pero lo que se devuelve es una
// posición del texto, y en Python eso se cuenta en caracteres.
fn __zy_str_find(s: []const u8, sub: []const u8) ZyInt {
    if (std.mem.indexOf(u8, s, sub)) |idx| return ZyInt.fromI64(__zy_str_char_off(s, @intCast(idx)));
    return ZyInt.fromI64(-1);
}
fn __zy_str_rfind(s: []const u8, sub: []const u8) ZyInt {
    if (std.mem.lastIndexOf(u8, s, sub)) |idx| return ZyInt.fromI64(__zy_str_char_off(s, @intCast(idx)));
    return ZyInt.fromI64(-1);
}
fn __zy_str_index(s: []const u8, sub: []const u8) ZyInt {
    if (std.mem.indexOf(u8, s, sub)) |idx| return ZyInt.fromI64(__zy_str_char_off(s, @intCast(idx)));
    @panic("ValueError: substring not found");
}
fn __zy_str_rindex(s: []const u8, sub: []const u8) ZyInt {
    if (std.mem.lastIndexOf(u8, s, sub)) |idx| return ZyInt.fromI64(__zy_str_char_off(s, @intCast(idx)));
    @panic("ValueError: substring not found");
}
fn __zy_str_index_try(s: []const u8, sub: []const u8) __zy_RErr!ZyInt {
    if (std.mem.indexOf(u8, s, sub)) |idx| return ZyInt.fromI64(__zy_str_char_off(s, @intCast(idx)));
    return __zy_raise(__ZY_VALUE_ERROR, "substring not found");
}
fn __zy_str_rindex_try(s: []const u8, sub: []const u8) __zy_RErr!ZyInt {
    if (std.mem.lastIndexOf(u8, s, sub)) |idx| return ZyInt.fromI64(__zy_str_char_off(s, @intCast(idx)));
    return __zy_raise(__ZY_VALUE_ERROR, "substring not found");
}
fn __zy_str_at_try(s: []const u8, i: i64) __zy_RErr![]const u8 {
    const n: i64 = @intCast(__zy_str_len(s));
    var idx = i;
    if (idx < 0) idx += n;
    if (idx < 0 or idx >= n) return __zy_raise(__ZY_INDEX_ERROR, "string index out of range");
    const a = __zy_str_byte_off(s, @intCast(idx));
    return s[a .. a + __zy_utf8_size(s[a])];
}
// `s.partition(sep)` / `s.rpartition(sep)`: el trozo de antes, el propio
// separador y el de después. Si no aparece, Python devuelve el texto
// entero en un extremo y dos cadenas vacías.
fn __zy_str_partition(s: []const u8, sep: []const u8) struct { []const u8, []const u8, []const u8 } {
    if (sep.len > 0) {
        if (std.mem.indexOf(u8, s, sep)) |i| return .{ s[0..i], sep, s[i + sep.len ..] };
    }
    return .{ s, "", "" };
}
fn __zy_str_rpartition(s: []const u8, sep: []const u8) struct { []const u8, []const u8, []const u8 } {
    if (sep.len > 0) {
        if (std.mem.lastIndexOf(u8, s, sep)) |i| return .{ s[0..i], sep, s[i + sep.len ..] };
    }
    return .{ "", "", s };
}

fn __zy_str_replace(s: []const u8, old: []const u8, new: []const u8) []const u8 {
    if (old.len == 0) return s;
    const occurrences = std.mem.count(u8, s, old);
    if (occurrences == 0) return s;
    const out_len = s.len - occurrences * old.len + occurrences * new.len;
    const buf = __zy_str_alloc().alloc(u8, out_len) catch return s;
    _ = std.mem.replace(u8, s, old, new, buf);
    return buf;
}

fn __zy_str_split(s: []const u8, sep: []const u8) ZyList([]const u8) {
    var out = ZyList([]const u8).init();
    if (sep.len == 0) {
        // Split on runs of whitespace, ignoring leading/trailing.
        var it = std.mem.tokenizeAny(u8, s, " \t\n\r\x0b\x0c");
        while (it.next()) |tok| out.append(tok);
        return out;
    }
    var i: usize = 0;
    while (true) {
        if (std.mem.indexOfPos(u8, s, i, sep)) |idx| {
            out.append(s[i..idx]);
            i = idx + sep.len;
        } else {
            out.append(s[i..]);
            break;
        }
    }
    return out;
}
fn __zy_str_rsplit(s: []const u8, sep: []const u8) ZyList([]const u8) {
    // Without maxsplit, rsplit yields the same parts as split.
    return __zy_str_split(s, sep);
}
fn __zy_str_splitlines(s: []const u8) ZyList([]const u8) {
    var out = ZyList([]const u8).init();
    var i: usize = 0;
    var start: usize = 0;
    while (i < s.len) {
        if (s[i] == '\n') {
            out.append(s[start..i]);
            i += 1;
            start = i;
        } else if (s[i] == '\r') {
            out.append(s[start..i]);
            i += 1;
            if (i < s.len and s[i] == '\n') i += 1;
            start = i;
        } else i += 1;
    }
    if (start < s.len) out.append(s[start..]);
    return out;
}

// sep.join(parts) where parts is a ZyList([]const u8) (or any iterable of
// strings carrying its elements in `.items.items`).
fn __zy_str_join(sep: []const u8, parts: anytype) []const u8 {
    // Stream a generator directly into a single byte buffer instead of
    // materializing an intermediate list of slices first.
    if (comptime __zy_isGenerator(@TypeOf(parts))) {
        var it = parts;
        const E = __zy_GenElem(@TypeOf(parts));
        var out = std.ArrayList(u8).empty;
        const alloc = __zy_str_alloc();
        var idx: usize = 0;
        while (__zy_gstep(&it)) |item| : (idx += 1) {
            const s: []const u8 = if (comptime E == ZyAny)
                item.strOf() orelse {
                    __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(alloc, "sequence item {d}: expected str instance, {s} found", .{ idx, switch (item) { .none => "NoneType", .boolean => "bool", .obj => |o| o.vt.mro[0], else => @tagName(item) } }) catch "TypeError") catch {};
                    __zy_unhandled();
                }
            else if (comptime @typeInfo(E) == .optional)
                item orelse {
                    __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(alloc, "sequence item {d}: expected str instance, NoneType found", .{idx}) catch "TypeError") catch {};
                    __zy_unhandled();
                }
            else if (comptime isStringType(E))
                item
            else
                ZyAny.from(item).strOf() orelse {
                    __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(alloc, "sequence item {d}: expected str instance", .{idx}) catch "TypeError") catch {};
                    __zy_unhandled();
                };
            if (idx > 0 and sep.len > 0) out.appendSlice(alloc, sep) catch @panic("MemoryError");
            if (s.len > 0) out.appendSlice(alloc, s) catch @panic("MemoryError");
        }
        return out.items;
    }
    // An iterator over a list (`iter(xs)`): what is left of it, used up.
    if (comptime __zy_isPosIter(@TypeOf(parts))) return __zy_str_join(sep, __zy_as_slice(parts));
    if (@TypeOf(parts) == ZyAny) return __zy_str_join(sep, parts.iterSlice());
    // A view of a dict: what the dict holds now.
    if (comptime @typeInfo(@TypeOf(parts)) == .@"struct" and @hasDecl(@TypeOf(parts), "__zy_dictview")) return __zy_str_join(sep, parts.slice());
    // A string: its characters.
    if (comptime isStringType(@TypeOf(parts))) {
        var chars = ZyList([]const u8).init();
        for (__zy_str_chars(parts)) |ch| chars.append(ch);
        return __zy_str_join(sep, chars);
    }
    // A tuple of fixed arity (`" ".join(pair)`): its items, as dynamic
    // values (each has to be a str).
    if (comptime @typeInfo(@TypeOf(parts)) == .@"struct" and @typeInfo(@TypeOf(parts)).@"struct".is_tuple) {
        var xs = ZyList(ZyAny).init();
        inline for (parts) |p| xs.append(ZyAny.from(p));
        return __zy_str_join(sep, xs);
    }
    const items = if (@hasField(@TypeOf(parts), "items")) parts.items.items else parts;
    // Elementos dinámicos: tienen que ser textos.
    if (comptime std.meta.Elem(@TypeOf(items)) == ZyAny) {
        const strs = __zy_str_alloc().alloc([]const u8, items.len) catch return "";
        for (items, 0..) |p, i| {
            strs[i] = p.strOf() orelse {
                __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "sequence item {d}: expected str instance, {s} found", .{ i, switch (p) { .none => "NoneType", .boolean => "bool", .obj => |o| o.vt.mro[0], else => @tagName(p) } }) catch "TypeError") catch {};
                __zy_unhandled();
            };
        }
        return __zy_str_join(sep, strs);
    }
    // Textos opcionales: un None es el TypeError de Python.
    if (comptime @typeInfo(std.meta.Elem(@TypeOf(items))) == .optional) {
        const strs = __zy_str_alloc().alloc([]const u8, items.len) catch return "";
        for (items, 0..) |p, i| {
            strs[i] = p orelse {
                __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "sequence item {d}: expected str instance, NoneType found", .{i}) catch "TypeError") catch {};
                __zy_unhandled();
            };
        }
        return __zy_str_join(sep, strs);
    }
    if (items.len == 0) return "";
    // Items that are not texts by their type (objects of a subclass of
    // `str`, or of anything else): as dynamic values, which give their
    // text or Python's TypeError naming the item.
    if (comptime !isStringType(std.meta.Elem(@TypeOf(items)))) {
        var xs = ZyList(ZyAny).init();
        for (items) |p| xs.append(ZyAny.from(p));
        return __zy_str_join(sep, xs.items.items);
    }
    var total: usize = 0;
    var all_one = true;
    for (items) |p| {
        total += p.len;
        if (p.len != 1) all_one = false;
    }
    if (sep.len == 0) {
        if (total == 0) return "";
        if (total == 1) {
            for (items) |p| if (p.len == 1) return if (p[0] < 0x80) __zy_chr_bytes[p[0]][0..1] else p;
        }
        const buf = __zy_str_alloc().alloc(u8, total) catch return "";
        if (all_one) {
            // Fast path for `"".join(chars)` where every piece is 1 byte.
            for (items, 0..) |p, i| buf[i] = p[0];
            return buf;
        }
        var off: usize = 0;
        for (items) |p| {
            if (p.len == 1) {
                buf[off] = p[0];
                off += 1;
            } else if (p.len > 0) {
                @memcpy(buf[off .. off + p.len], p);
                off += p.len;
            }
        }
        return buf;
    }
    total += sep.len * (items.len - 1);
    const buf = __zy_str_alloc().alloc(u8, total) catch return "";
    var off: usize = 0;
    for (items, 0..) |p, i| {
        if (i > 0) { @memcpy(buf[off .. off + sep.len], sep); off += sep.len; }
        @memcpy(buf[off .. off + p.len], p);
        off += p.len;
    }
    return buf;
}

fn __zy_str_zfill(s: []const u8, width: i64) []const u8 {
    const w: usize = if (width < 0) 0 else @intCast(width);
    if (s.len >= w) return s;
    const buf = __zy_str_alloc().alloc(u8, w) catch return s;
    const pad = w - s.len;
    // Preserve a leading sign before the zero padding.
    var body_start: usize = 0;
    if (s.len > 0 and (s[0] == '+' or s[0] == '-')) {
        buf[0] = s[0];
        body_start = 1;
    }
    var k: usize = body_start;
    while (k < body_start + pad) : (k += 1) buf[k] = '0';
    @memcpy(buf[body_start + pad ..], s[body_start..]);
    return buf;
}
// El ancho de `ljust`/`rjust`/`center` se cuenta en caracteres, no en
// bytes: `"café".ljust(6)` deja dos espacios, no uno.
fn __zy_str_pad(s: []const u8, width: i64, fill: []const u8, left: usize, right: usize) []const u8 {
    const fc: []const u8 = if (fill.len > 0) fill[0..__zy_utf8_size(fill[0])] else " ";
    var out = std.ArrayList(u8).empty;
    out.ensureTotalCapacity(__zy_str_alloc(), s.len + (left + right) * fc.len) catch return s;
    var k: usize = 0;
    while (k < left) : (k += 1) out.appendSlice(__zy_str_alloc(), fc) catch @panic("MemoryError");
    out.appendSlice(__zy_str_alloc(), s) catch @panic("MemoryError");
    k = 0;
    while (k < right) : (k += 1) out.appendSlice(__zy_str_alloc(), fc) catch @panic("MemoryError");
    _ = width;
    return out.items;
}
fn __zy_str_ljust(s: []const u8, width: i64, fill: []const u8) []const u8 {
    const w: usize = if (width < 0) 0 else @intCast(width);
    const n = __zy_str_len(s);
    if (n >= w) return s;
    return __zy_str_pad(s, width, fill, 0, w - n);
}
fn __zy_str_rjust(s: []const u8, width: i64, fill: []const u8) []const u8 {
    const w: usize = if (width < 0) 0 else @intCast(width);
    const n = __zy_str_len(s);
    if (n >= w) return s;
    return __zy_str_pad(s, width, fill, w - n, 0);
}
fn __zy_str_center(s: []const u8, width: i64, fill: []const u8) []const u8 {
    const w: usize = if (width < 0) 0 else @intCast(width);
    const n = __zy_str_len(s);
    if (n >= w) return s;
    const total = w - n;
    // Como CPython: el carácter de más va a la izquierda cuando el ancho
    // y el relleno son impares.
    const left = total / 2 + (total & w & 1);
    return __zy_str_pad(s, width, fill, left, total - left);
}

// ── Métodos de str con todos sus argumentos ─────────────────────────
//
// `start`/`end` son posiciones de carácter con la semántica de un corte
// (negativas desde el final, recortadas al texto); `null` es no darlas.

/// Los límites en caracteres, como `ADJUST_INDICES` de CPython: `end` se
/// recorta al largo; `start` negativo cuenta desde el final (y no se
/// recorta por arriba: un `start` pasado del final no encuentra nada).
const __ZyStrSpan = struct { a: i64, b: i64, n: i64 };
fn __zy_str_adjust(s: []const u8, start: ?i64, end: ?i64) __ZyStrSpan {
    const n: i64 = @intCast(__zy_str_len(s));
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
/// Los bytes de `s[a:b]` (con `a <= b <= n`).
fn __zy_str_span_bytes(s: []const u8, sp: __ZyStrSpan) []const u8 {
    if (sp.a >= sp.b) return s[0..0];
    const lo = __zy_str_byte_off(s, @intCast(sp.a));
    const hi = __zy_str_byte_off(s, @intCast(sp.b));
    return s[lo..hi];
}

fn __zy_str_count_x(s: []const u8, sub: []const u8, start: ?i64, end: ?i64) ZyInt {
    if (start == null and end == null) return __zy_str_count(s, sub);
    const sp = __zy_str_adjust(s, start, end);
    if (sub.len == 0) return ZyInt.fromI64(if (sp.a <= sp.b) sp.b - sp.a + 1 else 0);
    if (sp.a > sp.b) return ZyInt.fromI64(0);
    return __zy_str_count(__zy_str_span_bytes(s, sp), sub);
}
/// La posición (en caracteres) de `sub` en `s[start:end]`, o -1.
fn __zy_str_find_pos(s: []const u8, sub: []const u8, start: ?i64, end: ?i64, comptime last: bool) i64 {
    if (start == null and end == null) {
        const idx = if (last) std.mem.lastIndexOf(u8, s, sub) else std.mem.indexOf(u8, s, sub);
        return if (idx) |i| __zy_str_char_off(s, @intCast(i)) else -1;
    }
    const sp = __zy_str_adjust(s, start, end);
    if (sp.a > sp.b) return -1;
    if (sub.len == 0) return if (last) sp.b else sp.a;
    const part = __zy_str_span_bytes(s, sp);
    const idx = if (last) std.mem.lastIndexOf(u8, part, sub) else std.mem.indexOf(u8, part, sub);
    return if (idx) |i| sp.a + __zy_str_char_off(part, @intCast(i)) else -1;
}
fn __zy_str_find_x(s: []const u8, sub: []const u8, start: ?i64, end: ?i64) ZyInt {
    return ZyInt.fromI64(__zy_str_find_pos(s, sub, start, end, false));
}
fn __zy_str_rfind_x(s: []const u8, sub: []const u8, start: ?i64, end: ?i64) ZyInt {
    return ZyInt.fromI64(__zy_str_find_pos(s, sub, start, end, true));
}
fn __zy_str_index_x_try(s: []const u8, sub: []const u8, start: ?i64, end: ?i64) __zy_RErr!ZyInt {
    const p = __zy_str_find_pos(s, sub, start, end, false);
    if (p < 0) return __zy_raise(__ZY_VALUE_ERROR, "substring not found");
    return ZyInt.fromI64(p);
}
fn __zy_str_rindex_x_try(s: []const u8, sub: []const u8, start: ?i64, end: ?i64) __zy_RErr!ZyInt {
    const p = __zy_str_find_pos(s, sub, start, end, true);
    if (p < 0) return __zy_raise(__ZY_VALUE_ERROR, "substring not found");
    return ZyInt.fromI64(p);
}
fn __zy_str_index_x(s: []const u8, sub: []const u8, start: ?i64, end: ?i64) ZyInt {
    return __zy_str_index_x_try(s, sub, start, end) catch __zy_unhandled();
}
fn __zy_str_rindex_x(s: []const u8, sub: []const u8, start: ?i64, end: ?i64) ZyInt {
    return __zy_str_rindex_x_try(s, sub, start, end) catch __zy_unhandled();
}

/// `startswith` / `endswith` con un prefijo o una tupla de prefijos.
fn __zy_str_affix(s: []const u8, fix: anytype, start: ?i64, end: ?i64, comptime ends: bool) bool {
    const T = @TypeOf(fix);
    if (comptime isStringType(T)) {
        const f: []const u8 = fix;
        if (start == null and end == null) return if (ends) std.mem.endsWith(u8, s, f) else std.mem.startsWith(u8, s, f);
        const sp = __zy_str_adjust(s, start, end);
        if (sp.a > sp.n) return false;
        if (sp.a > sp.b) return f.len == 0 and false;
        const part = __zy_str_span_bytes(s, sp);
        return if (ends) std.mem.endsWith(u8, part, f) else std.mem.startsWith(u8, part, f);
    }
    if (T == ZyAny) {
        if (fix == .str) return __zy_str_affix(s, fix.str, start, end, ends);
        for (fix.iterSlice()) |x| if (__zy_str_affix(s, x, start, end, ends)) return true;
        return false;
    }
    if (comptime @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) {
        inline for (fix) |x| if (__zy_str_affix(s, x, start, end, ends)) return true;
        return false;
    }
    if (comptime @typeInfo(T) == .@"struct" and @hasField(T, "items")) {
        for (fix.items.items) |x| if (__zy_str_affix(s, x, start, end, ends)) return true;
        return false;
    }
    @compileError("startswith/endswith: expected str or a tuple of str");
}
fn __zy_str_startswith_x(s: []const u8, fix: anytype, start: ?i64, end: ?i64) bool {
    return __zy_str_affix(s, fix, start, end, false);
}
fn __zy_str_endswith_x(s: []const u8, fix: anytype, start: ?i64, end: ?i64) bool {
    return __zy_str_affix(s, fix, start, end, true);
}

/// `replace(old, new, count)`; `count < 0` es todas. Con `old` vacío,
/// `new` va delante de cada carácter y al final, como en Python.
fn __zy_str_replace_x(s: []const u8, old: []const u8, new: []const u8, count: i64) []const u8 {
    if (count < 0 and old.len > 0) return __zy_str_replace(s, old, new);
    if (count == 0) return s;
    var out = std.ArrayList(u8).empty;
    var done: i64 = 0;
    if (old.len == 0) {
        var i: usize = 0;
        while (true) {
            if (count < 0 or done < count) {
                out.appendSlice(__zy_str_alloc(), new) catch @panic("MemoryError");
                done += 1;
            }
            if (i >= s.len) break;
            const k = __zy_utf8_size(s[i]);
            out.appendSlice(__zy_str_alloc(), s[i..@min(i + k, s.len)]) catch @panic("MemoryError");
            i += k;
        }
        return out.toOwnedSlice(__zy_str_alloc()) catch out.items;
    }
    var i: usize = 0;
    while (done < count) {
        const at = std.mem.indexOfPos(u8, s, i, old) orelse break;
        out.appendSlice(__zy_str_alloc(), s[i..at]) catch @panic("MemoryError");
        out.appendSlice(__zy_str_alloc(), new) catch @panic("MemoryError");
        i = at + old.len;
        done += 1;
    }
    if (done == 0) return s;
    out.appendSlice(__zy_str_alloc(), s[i..]) catch @panic("MemoryError");
    return out.toOwnedSlice(__zy_str_alloc()) catch out.items;
}

/// ¿Hay un espacio en blanco de Unicode en `i`? Sus bytes, o 0.
fn __zy_ws_len(s: []const u8, i: usize) usize {
    const b = s[i];
    if (b < 0x80) return switch (b) {
        ' ', '\t', '\n', '\r', 0x0b, 0x0c, 0x1c, 0x1d, 0x1e, 0x1f => 1,
        else => 0,
    };
    const d = __zy_cp_at(s, i);
    return if (__zy_cp_space(d.cp)) d.size else 0;
}
fn __zy_cp_space(cp: u21) bool {
    return switch (cp) {
        ' ', '\t', '\n', '\r', 0x0b, 0x0c, 0x1c, 0x1d, 0x1e, 0x1f, 0x85, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000 => true,
        0x2000...0x200A => true,
        else => false,
    };
}
/// El espacio en blanco que termina justo antes de `j`: sus bytes, o 0.
fn __zy_ws_len_back(s: []const u8, j: usize) usize {
    var i = j - 1;
    while (i > 0 and (s[i] & 0xC0) == 0x80 and j - i < 4) i -= 1;
    const k = __zy_ws_len(s, i);
    return if (k == j - i) k else 0;
}

