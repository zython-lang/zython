// ---- runtime/15_format_spec.zig ----
// ---- Python format mini-language (Fase 0) ----
// Parsed form of a format spec:
//   [[fill]align][sign][#][0][width][grouping][.precision][type]
const __ZyFmtSpec = struct {
    fill: []const u8 = " ", // one character (UTF-8)
    @"align": u8 = 0, // '<','>','^','=' or 0 (default depends on type)
    sign: u8 = 0, // '-','+',' ' or 0 (not given)
    alt: bool = false, // '#'
    zero: bool = false, // '0' padding
    z: bool = false, // 'z': -0.0 shows as 0.0
    frac_grouping: u8 = 0, // ',' or '_' after the precision (3.14)
    width: usize = 0,
    grouping: u8 = 0, // ',' or '_' or 0
    has_prec: bool = false,
    precision: usize = 0,
    @"type": u8 = 0, // presentation type: b,c,d,o,x,X,n,e,E,f,F,g,G,%,s or 0
};
/// A format spec as CPython's `parse_internal_render_format_spec` reads it,
/// for a value of type `tname`: `num`, a number (a `0` aligns after the
/// sign), `default_type` its type when the spec names none. A spec that
/// does not parse is Python's ValueError, with its words.
fn __zy_parse_spec_try(spec: []const u8, num: bool, tname: []const u8, default_type: u8) __zy_RErr!__ZyFmtSpec {
    var r = __ZyFmtSpec{};
    var i: usize = 0;
    const isAlign = struct {
        fn f(c: u8) bool {
            return c == '<' or c == '>' or c == '^' or c == '=';
        }
    }.f;
    // fill+align: if the character after the first is an align char, the
    // first (a whole UTF-8 character) is the fill.
    const first_len: usize = if (spec.len > 0) (std.unicode.utf8ByteSequenceLength(spec[0]) catch 1) else 0;
    var fill_given = false;
    if (spec.len > first_len and first_len > 0 and isAlign(spec[first_len])) {
        r.fill = spec[0..first_len];
        r.@"align" = spec[first_len];
        fill_given = true;
        i = first_len + 1;
    } else if (spec.len >= 1 and isAlign(spec[0])) {
        r.@"align" = spec[0];
        i = 1;
    }
    if (i < spec.len and (spec[i] == '+' or spec[i] == '-' or spec[i] == ' ')) {
        r.sign = spec[i];
        i += 1;
    }
    if (i < spec.len and spec[i] == 'z') {
        r.z = true;
        i += 1;
    }
    if (i < spec.len and spec[i] == '#') {
        r.alt = true;
        i += 1;
    }
    // `0`: zero fill (a number's after its sign), unless a fill was given.
    if (!fill_given and i < spec.len and spec[i] == '0') {
        r.zero = true;
        r.fill = "0";
        if (r.@"align" == 0 and num) r.@"align" = '=';
        i += 1;
    }
    const digits = struct {
        fn f(sp: []const u8, at: *usize, out: *usize) __zy_RErr!bool {
            const start = at.*;
            var v: usize = 0;
            while (at.* < sp.len and sp[at.*] >= '0' and sp[at.*] <= '9') : (at.* += 1) {
                const m = @mulWithOverflow(v, 10);
                const ad = @addWithOverflow(m[0], sp[at.*] - '0');
                if (m[1] != 0 or ad[1] != 0 or ad[0] > std.math.maxInt(i64)) return __zy_raise(__ZY_VALUE_ERROR, "Too many decimal digits in format string");
                v = ad[0];
            }
            out.* = v;
            return at.* > start;
        }
    }.f;
    _ = try digits(spec, &i, &r.width);
    const grouping = struct {
        fn f(sp: []const u8, at: *usize, out: *u8) __zy_RErr!void {
            if (at.* < sp.len and (sp[at.*] == ',' or sp[at.*] == '_')) {
                out.* = sp[at.*];
                at.* += 1;
                if (at.* < sp.len and (sp[at.*] == ',' or sp[at.*] == '_')) {
                    if (sp[at.*] != out.*) return __zy_raise(__ZY_VALUE_ERROR, "Cannot specify both ',' and '_'.");
                    return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "Cannot specify '{c}' with '{c}'.", .{ out.*, out.* }) catch "ValueError");
                }
            }
        }
    }.f;
    try grouping(spec, &i, &r.grouping);
    if (i < spec.len and spec[i] == '.') {
        i += 1;
        r.has_prec = true;
        if (!try digits(spec, &i, &r.precision)) return __zy_raise(__ZY_VALUE_ERROR, "Format specifier missing precision");
        try grouping(spec, &i, &r.frac_grouping);
    }
    // At most one character is left: the presentation type.
    if (i < spec.len) {
        const rest = spec[i..];
        if ((std.unicode.utf8CountCodepoints(rest) catch rest.len) > 1)
            return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "Invalid format specifier '{s}' for object of type '{s}'", .{ spec, tname }) catch "ValueError");
        r.@"type" = rest[0];
    }
    // A thousands separator goes with some types only.
    if (r.grouping != 0) {
        const t = if (r.@"type" == 0) default_type else r.@"type";
        const ok = switch (t) {
            'd', 'e', 'f', 'g', 'E', 'G', '%', 'F', 0 => true,
            'b', 'o', 'x', 'X' => r.grouping == '_',
            else => false,
        };
        if (!ok) return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "Cannot specify '{c}' with '{c}'.", .{ r.grouping, t }) catch "ValueError");
    }
    return r;
}
/// A spec the compiler wrote (no value's type to check it against).
fn __zy_parse_spec(spec: []const u8) __ZyFmtSpec {
    return __zy_parse_spec_try(spec, true, "object", 0) catch __zy_unhandled();
}
/// Python's ValueError for a presentation type the value's type has not.
fn __zy_unknown_code(t: u8, tname: []const u8) __zy_RErr {
    if (t > 32 and t < 128) return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "Unknown format code '{c}' for object of type '{s}'", .{ t, tname }) catch "ValueError");
    return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "Unknown format code '\\x{x}' for object of type '{s}'", .{ t, tname }) catch "ValueError");
}

// Insert thousands separators (',' or '_') into a digit string `digits`
// (no sign), returning a freshly allocated string.
fn __zy_group_digits(digits: []const u8, sep: u8) []const u8 {
    return __zy_group_digits_n(digits, sep, 3);
}
/// The same in groups of `n` (four for binary, octal and hex).
fn __zy_group_digits_n(digits: []const u8, sep: u8, n: usize) []const u8 {
    if (digits.len <= n) return digits;
    const groups = (digits.len - 1) / n;
    const out = __zy_str_alloc().alloc(u8, digits.len + groups) catch return digits;
    var di: usize = digits.len;
    var oi: usize = out.len;
    var count: usize = 0;
    while (di > 0) {
        di -= 1;
        oi -= 1;
        out[oi] = digits[di];
        count += 1;
        if (count % n == 0 and di > 0) { oi -= 1; out[oi] = sep; }
    }
    return out;
}

// Apply fill/align/width padding to `body`. `sign_str` is any sign/prefix
// that must stay attached to the number for '=' alignment.
fn __zy_pad(spec: __ZyFmtSpec, sign_str: []const u8, body: []const u8, default_align: u8) []const u8 {
    // Widths count characters, not UTF-8 bytes (`f"{'日':3}"`).
    const total = (std.unicode.utf8CountCodepoints(sign_str) catch sign_str.len) + (std.unicode.utf8CountCodepoints(body) catch body.len);
    if (total >= spec.width) {
        return std.mem.concat(__zy_str_alloc(), u8, &[_][]const u8{ sign_str, body }) catch body;
    }
    const pad = spec.width - total;
    const al = if (spec.@"align" != 0) spec.@"align" else default_align;
    var out = std.ArrayList(u8).empty;
    const a = __zy_str_alloc();
    const fill = struct {
        fn f(o: *std.ArrayList(u8), al2: std.mem.Allocator, c: []const u8, n: usize) void {
            var k: usize = 0;
            while (k < n) : (k += 1) o.appendSlice(al2, c) catch {};
        }
    }.f;
    switch (al) {
        '<' => {
            out.appendSlice(a, sign_str) catch {};
            out.appendSlice(a, body) catch {};
            fill(&out, a, spec.fill, pad);
        },
        '^' => {
            const left = pad / 2;
            fill(&out, a, spec.fill, left);
            out.appendSlice(a, sign_str) catch {};
            out.appendSlice(a, body) catch {};
            fill(&out, a, spec.fill, pad - left);
        },
        '=' => {
            out.appendSlice(a, sign_str) catch {};
            fill(&out, a, spec.fill, pad);
            out.appendSlice(a, body) catch {};
        },
        else => { // '>' default for numbers
            fill(&out, a, spec.fill, pad);
            out.appendSlice(a, sign_str) catch {};
            out.appendSlice(a, body) catch {};
        },
    }
    return out.items;
}

fn __zy_sign_prefix(neg: bool, spec: __ZyFmtSpec) []const u8 {
    if (neg) return "-";
    if (spec.sign == '+') return "+";
    if (spec.sign == ' ') return " ";
    return "";
}

/// Un entero que no cabe en i128 (`format(1 << 130, "x")`): sus cifras
/// salen del entero grande; el resto (signo, prefijo, relleno) es igual.
fn __zy_format_big(v: ZyInt, spec: __ZyFmtSpec) []const u8 {
    const c = v.bigPtr().toConst();
    const neg = !c.positive;
    const base: u8 = switch (spec.@"type") {
        'x', 'X' => 16,
        'o' => 8,
        'b' => 2,
        else => 10,
    };
    var abs = c;
    abs.positive = true;
    var digits: []const u8 = abs.toStringAlloc(__zy_str_alloc(), base, if (spec.@"type" == 'X') .upper else .lower) catch return "?";
    if (spec.grouping != 0) digits = if (base == 10) __zy_group_digits(digits, spec.grouping) else __zy_group_digits_n(digits, spec.grouping, 4);
    var prefix: []const u8 = "";
    if (spec.alt) {
        prefix = switch (spec.@"type") {
            'x' => "0x", 'X' => "0X", 'o' => "0o", 'b' => "0b", else => "",
        };
    }
    const sign = __zy_sign_prefix(neg, spec);
    var sign_buf: [4]u8 = undefined;
    @memcpy(sign_buf[0..sign.len], sign);
    @memcpy(sign_buf[sign.len .. sign.len + prefix.len], prefix);
    return __zy_str_dupe(__zy_pad(spec, sign_buf[0 .. sign.len + prefix.len], digits, '>'));
}
fn __zy_format_int(n_in: i128, spec: __ZyFmtSpec) []const u8 {
    const neg = n_in < 0;
    const mag: u128 = if (neg) @intCast(-n_in) else @intCast(n_in);
    // Los intermedios, en la pila: solo el texto final sale del montón.
    var stack: [161]u8 = undefined;
    const buf = stack[0..160];
    var digits: []const u8 = switch (spec.@"type") {
        'x' => std.fmt.bufPrint(buf, "{x}", .{mag}) catch return "?",
        'X' => std.fmt.bufPrint(buf, "{X}", .{mag}) catch return "?",
        'b' => std.fmt.bufPrint(buf, "{b}", .{mag}) catch return "?",
        'o' => std.fmt.bufPrint(buf, "{o}", .{mag}) catch return "?",
        'c' => blk: {
            stack[160] = @intCast(mag & 0xFF);
            break :blk stack[160..161];
        },
        else => std.fmt.bufPrint(buf, "{d}", .{mag}) catch return "?",
    };
    var grouped: ?[]const u8 = null;
    if (spec.grouping != 0 and spec.@"type" != 'c') {
        // (Binary, octal and hex digits go in fours.)
        const g = if (spec.@"type" == 0 or spec.@"type" == 'd') __zy_group_digits(digits, spec.grouping) else __zy_group_digits_n(digits, spec.grouping, 4);
        if (g.ptr != digits.ptr) grouped = g;
        digits = g;
    }
    // Alternate form prefix (0x/0o/0b) sticks to the digits but before pad
    // when '=' aligned; treat it as part of the sign block.
    var prefix: []const u8 = "";
    if (spec.alt) {
        prefix = switch (spec.@"type") {
            'x' => "0x", 'X' => "0X", 'o' => "0o", 'b' => "0b", else => "",
        };
    }
    const sign = __zy_sign_prefix(neg, spec);
    var sign_buf: [4]u8 = undefined;
    @memcpy(sign_buf[0..sign.len], sign);
    @memcpy(sign_buf[sign.len .. sign.len + prefix.len], prefix);
    const res = __zy_pad(spec, sign_buf[0 .. sign.len + prefix.len], digits, '>');
    if (grouped) |g| __zy_str_alloc().free(@constCast(g));
    // Sin memoria, `__zy_pad` devuelve el cuerpo tal cual.
    const lo = @intFromPtr(&stack);
    if (@intFromPtr(res.ptr) >= lo and @intFromPtr(res.ptr) < lo + stack.len) return __zy_str_dupe(res);
    return res;
}

// Reformat Zig's scientific output (e.g. `1.23e5` / `1.23e-5`) to match
// Python's convention: signed exponent with minimum 2 digits
// (`1.23e+05` / `1.23e-05`). `marker` is `e` or `E`.
fn __zy_py_scientific(s: []const u8, marker: u8) []const u8 {
    const epos = std.mem.indexOfScalar(u8, s, marker) orelse return s;
    var out = __zy_str_alloc().alloc(u8, s.len + 2) catch return s;
    @memcpy(out[0..epos], s[0..epos]);
    out[epos] = marker;
    // Exponent string after the marker.
    const exp_src = s[epos + 1 ..];
    var ei: usize = 0;
    // Optional sign.
    if (ei < exp_src.len and (exp_src[ei] == '+' or exp_src[ei] == '-')) {
        out[epos + 1] = exp_src[ei];
        ei += 1;
    } else {
        out[epos + 1] = '+';
    }
    // Skip any leading zeros to find the digit run.
    const digits_start = ei;
    while (ei < exp_src.len and exp_src[ei] == '0') ei += 1;
    const digit_count = exp_src.len - ei;
    if (digit_count == 0) {
        // No digits (e.g. `e+` only) — keep as-is, padding zeros.
        const pad = 2;
        var z: usize = 0;
        while (z < pad) : (z += 1) out[epos + 2 + z] = '0';
        @memcpy(out[epos + 2 + pad ..], exp_src[digits_start..]);
        return out[0 .. epos + 2 + pad + exp_src.len - digits_start];
    }
    // Zero-pad to 2 digits if needed.
    const pad: usize = if (digit_count >= 2) 0 else 1;
    var p: usize = 0;
    while (p < pad) : (p += 1) out[epos + 2 + p] = '0';
    @memcpy(out[epos + 2 + pad ..][0..digit_count], exp_src[ei..]);
    // Trailing chars after the exponent (shouldn't be any).
    return out[0 .. epos + 2 + pad + digit_count];
}

// `format(x, ".Nf")` como Python: el decimal de N cifras más cercano al
// valor **exacto** del double, con los empates al par. El `render` de Zig
// redondea sobre la representación más corta (`2.675` en vez de
// `2.67499999999999982236431605997495353221893310546875`), y por eso
// `f"{2.675:.2f}"` daba `2.68` donde Python da `2.67`.
//
// `mag` es finito y no negativo. El double es m·2^e; el resultado es
// round(m·10^N / 2^-e) con los últimos N dígitos detrás del punto.
fn __zy_fixed(buf: []u8, mag: f64, prec: usize) []const u8 {
    const bits: u64 = @bitCast(mag);
    const eb: i64 = @intCast((bits >> 52) & 0x7FF);
    const frac = bits & ((@as(u64, 1) << 52) - 1);
    const m: u64 = if (eb == 0) frac else frac | (@as(u64, 1) << 52);
    const e: i64 = if (eb == 0) -1074 else eb - 1075;
    var digits_buf: [1200]u8 = undefined;
    var digits: []const u8 = undefined;
    if (prec <= 22 and e <= 0 and e >= -127) {
        // m < 2^53 y 10^22 < 2^74: el producto cabe en u128.
        const num: u128 = @as(u128, m) * std.math.pow(u128, 10, prec);
        const sh: u7 = @intCast(-e);
        var q: u128 = if (sh == 0) num else num >> sh;
        if (sh > 0) {
            const r = num & ((@as(u128, 1) << sh) - 1);
            const half = @as(u128, 1) << (sh - 1);
            if (r > half or (r == half and (q & 1) == 1)) q += 1;
        }
        digits = std.fmt.bufPrint(&digits_buf, "{d}", .{q}) catch return "?";
    } else {
        digits = __zy_fixed_big(&digits_buf, m, e, prec) orelse return "?";
    }
    // Punto delante de los últimos `prec` dígitos, con ceros a la izquierda
    // si hacen falta (`0.05` son los dígitos "5" con prec 2).
    var out_len: usize = 0;
    if (prec == 0) {
        if (digits.len > buf.len) return "?";
        @memcpy(buf[0..digits.len], digits);
        return buf[0..digits.len];
    }
    const int_len = if (digits.len > prec) digits.len - prec else 0;
    const need = @max(int_len, 1) + 1 + prec;
    if (need > buf.len) return "?";
    if (int_len == 0) {
        buf[0] = '0';
        out_len = 1;
    } else {
        @memcpy(buf[0..int_len], digits[0..int_len]);
        out_len = int_len;
    }
    buf[out_len] = '.';
    out_len += 1;
    const frac_digits = digits[int_len..];
    const pad = prec - frac_digits.len;
    @memset(buf[out_len .. out_len + pad], '0');
    out_len += pad;
    @memcpy(buf[out_len .. out_len + frac_digits.len], frac_digits);
    out_len += frac_digits.len;
    return buf[0..out_len];
}

/// El mismo cálculo con enteros grandes, para exponentes o precisiones
/// que no caben en u128. Devuelve los dígitos del entero redondeado.
fn __zy_fixed_big(out: []u8, m: u64, e: i64, prec: usize) ?[]const u8 {
    const A = __zy_heap;
    var num = std.math.big.int.Managed.initSet(A, m) catch return null;
    defer num.deinit();
    var ten = std.math.big.int.Managed.initSet(A, 10) catch return null;
    defer ten.deinit();
    var p10 = std.math.big.int.Managed.init(A) catch return null;
    defer p10.deinit();
    p10.pow(&ten, @intCast(prec)) catch return null;
    num.mul(&num, &p10) catch return null;
    if (e >= 0) {
        num.shiftLeft(&num, @intCast(e)) catch return null;
    } else {
        const sh: usize = @intCast(-e);
        var q = std.math.big.int.Managed.init(A) catch return null;
        defer q.deinit();
        q.shiftRight(&num, sh) catch return null;
        // resto = num - q·2^sh, comparado con la mitad 2^(sh-1).
        var back = std.math.big.int.Managed.init(A) catch return null;
        defer back.deinit();
        back.shiftLeft(&q, sh) catch return null;
        var r = std.math.big.int.Managed.init(A) catch return null;
        defer r.deinit();
        r.sub(&num, &back) catch return null;
        var half = std.math.big.int.Managed.initSet(A, 1) catch return null;
        defer half.deinit();
        half.shiftLeft(&half, sh - 1) catch return null;
        const ord = r.order(half);
        const q_odd = q.isOdd();
        if (ord == .gt or (ord == .eq and q_odd)) {
            q.addScalar(&q, 1) catch return null;
        }
        num.copy(q.toConst()) catch return null;
    }
    const s = num.toString(A, 10, .lower) catch return null;
    defer A.free(s);
    if (s.len > out.len) return null;
    @memcpy(out[0..s.len], s);
    return out[0..s.len];
}

/// Las `nd` primeras cifras significativas de `mag` (finito, > 0), exactas y
/// redondeadas al par como en Python (`format(x, ".3e")` redondea el valor
/// exacto del double, no su forma corta), y el exponente decimal del
/// primer dígito. `out` recibe exactamente `nd` dígitos.
fn __zy_sig_digits(mag: f64, nd: usize, out: []u8) ?i32 {
    if (mag == 0) {
        @memset(out[0..nd], '0');
        return 0;
    }
    const bits: u64 = @bitCast(mag);
    const eb: i64 = @intCast((bits >> 52) & 0x7FF);
    const frac = bits & ((@as(u64, 1) << 52) - 1);
    const m: u64 = if (eb == 0) frac else frac | (@as(u64, 1) << 52);
    const e: i64 = if (eb == 0) -1074 else eb - 1075;
    const A = __zy_heap;
    var x: i32 = @intFromFloat(@floor(@log10(mag)));
    var attempt: usize = 0;
    while (attempt < 6) : (attempt += 1) {
        var n = std.math.big.int.Managed.initSet(A, m) catch return null;
        defer n.deinit();
        var d = std.math.big.int.Managed.initSet(A, 1) catch return null;
        defer d.deinit();
        if (e >= 0) n.shiftLeft(&n, @intCast(e)) catch return null else d.shiftLeft(&d, @intCast(-e)) catch return null;
        const sc: i64 = @as(i64, @intCast(nd)) - 1 - x;
        var ten = std.math.big.int.Managed.initSet(A, 10) catch return null;
        defer ten.deinit();
        var p10 = std.math.big.int.Managed.init(A) catch return null;
        defer p10.deinit();
        p10.pow(&ten, @intCast(@abs(sc))) catch return null;
        if (sc >= 0) n.mul(&n, &p10) catch return null else d.mul(&d, &p10) catch return null;
        var q = std.math.big.int.Managed.init(A) catch return null;
        defer q.deinit();
        var r = std.math.big.int.Managed.init(A) catch return null;
        defer r.deinit();
        q.divFloor(&r, &n, &d) catch return null;
        r.shiftLeft(&r, 1) catch return null;
        const ord = r.order(d);
        if (ord == .gt or (ord == .eq and q.isOdd())) q.addScalar(&q, 1) catch return null;
        const str = q.toString(A, 10, .lower) catch return null;
        defer A.free(str);
        if (str.len == nd) {
            @memcpy(out[0..nd], str);
            return x;
        }
        if (str.len > nd) x += 1 else x -= 1;
    }
    return null;
}

/// `d.ddde±XX` a partir de las cifras (con `strip`, sin ceros a la derecha).
fn __zy_sci_text(out: []u8, d: []const u8, x: i32, marker: u8, strip: bool) []const u8 {
    var n: usize = 0;
    out[n] = d[0];
    n += 1;
    var fr = d[1..];
    if (strip) while (fr.len > 0 and fr[fr.len - 1] == '0') {
        fr = fr[0 .. fr.len - 1];
    };
    if (fr.len > 0) {
        out[n] = '.';
        n += 1;
        @memcpy(out[n..][0..fr.len], fr);
        n += fr.len;
    }
    out[n] = marker;
    n += 1;
    out[n] = if (x < 0) '-' else '+';
    n += 1;
    const es = std.fmt.bufPrint(out[n..], "{d:0>2}", .{@abs(x)}) catch return "?";
    return out[0 .. n + es.len];
}

/// `format(x, ".Pg")` (y el formato sin tipo con precisión): P cifras
/// significativas, notación fija si el exponente cae en [-4, P) y
/// científica si no, sin ceros a la derecha. `dot0`: el formato sin tipo
/// deja al menos un decimal en notación fija (`2.0`).
fn __zy_g_text(out: []u8, digs: []u8, mag: f64, p_in: usize, marker: u8, dot0: bool, alt: bool) []const u8 {
    const P: usize = if (p_in == 0) 1 else p_in;
    if (P > digs.len) return "?";
    const x = __zy_sig_digits(mag, P, digs[0..P]) orelse return "?";
    const d = digs[0..P];
    // Sin tipo (`dot0`) el umbral es uno menos: `format(255.0, ".3")` es
    // `2.55e+02` (CPython: `decpt > precision - 1` cuando añade el `.0`).
    const hi: i32 = @as(i32, @intCast(P)) - (if (dot0) @as(i32, 1) else 0);
    if (x >= -4 and x < hi) {
        var n: usize = 0;
        var fr: []const u8 = undefined;
        if (x >= 0) {
            const il: usize = @intCast(x + 1);
            @memcpy(out[0..il], d[0..il]);
            n = il;
            fr = d[il..];
        } else {
            out[0] = '0';
            n = 1;
            fr = d;
        }
        const zeros: usize = if (x < 0) @intCast(-x - 1) else 0;
        var flen = fr.len + zeros;
        // Los ceros a la derecha: sin `#`, fuera.
        var trim: usize = 0;
        if (!alt) while (trim < fr.len and fr[fr.len - 1 - trim] == '0') : (trim += 1) {};
        if (trim == fr.len and !alt) flen = 0 else flen -= trim;
        if (flen > 0) {
            out[n] = '.';
            n += 1;
            var w: usize = 0;
            while (w < zeros and w < flen) : (w += 1) out[n + w] = '0';
            const rest = flen - w;
            @memcpy(out[n + w ..][0..rest], fr[0..rest]);
            n += flen;
        } else if (dot0 or alt) {
            out[n] = '.';
            out[n + 1] = if (alt) '\x00' else '0';
            n += if (alt) 1 else 2;
        }
        return out[0..n];
    }
    return __zy_sci_text(out, d, x, marker, !alt);
}

fn __zy_format_float(x_in: f64, spec: __ZyFmtSpec) []const u8 {
    const neg = x_in < 0 or (x_in == 0 and std.math.signbit(x_in));
    const mag = @abs(x_in);
    // Todo lo intermedio va a un búfer de la pila (con el resultado final
    // se hace un texto nuevo en `__zy_pad`); antes eran 1400 bytes del
    // montón por cada número formateado, que nadie soltaba.
    var scratch: [6144]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&scratch);
    const ta = fba.allocator();
    const buf = ta.alloc(u8, 1400) catch return "?";
    const prec = if (spec.has_prec) spec.precision else 6;
    var body: []const u8 = undefined;
    const upper = spec.@"type" == 'E' or spec.@"type" == 'G' or spec.@"type" == 'F';
    if (!std.math.isFinite(mag) and spec.@"type" != '%' and spec.@"type" != 0) {
        body = if (std.math.isNan(mag)) "nan" else "inf";
        if (upper) {
            const up = ta.alloc(u8, body.len) catch return "?";
            for (body, 0..) |c, i| up[i] = std.ascii.toUpper(c);
            body = up;
        }
        return __zy_pad(spec, __zy_sign_prefix(neg and !std.math.isNan(mag), spec), body, '>');
    }
    var owned: ?[]const u8 = null;
    switch (spec.@"type") {
        'e', 'E' => {
            if (prec + 1 > 1300) return "?";
            const obuf = ta.alloc(u8, 1400) catch return "?";
            const x = __zy_sig_digits(mag, prec + 1, buf[0 .. prec + 1]) orelse return "?";
            body = __zy_sci_text(obuf, buf[0 .. prec + 1], x, if (upper) 'E' else 'e', false);
        },
        '%' => {
            const pbuf = ta.alloc(u8, 1400) catch return "?";
            body = if (std.math.isFinite(mag))
                __zy_fixed(pbuf, mag * 100.0, prec)
            else
                std.fmt.float.render(pbuf, mag * 100.0, .{ .mode = .decimal, .precision = prec }) catch return "?";
            const tbuf = ta.alloc(u8, body.len + 1) catch return "?";
            @memcpy(tbuf[0..body.len], body);
            tbuf[body.len] = '%';
            body = tbuf;
        },
        'g', 'G' => {
            const obuf = ta.alloc(u8, 1400) catch return "?";
            body = __zy_g_text(obuf, buf, mag, if (spec.has_prec) prec else 6, if (upper) 'E' else 'e', false, spec.alt);
        },
        0 => {
            // Sin tipo: sin precisión es `str(x)` (`f"{x:>8}"`); con ella,
            // como 'g' pero con al menos un decimal en forma corriente.
            if (!spec.has_prec) {
                var w = __ZyBuf{};
                __zy_print_float(&w, mag);
                body = __zy_str_dupe(w.bytes());
                owned = body;
            } else {
                if (!std.math.isFinite(mag)) {
                    body = if (std.math.isNan(mag)) "nan" else "inf";
                } else {
                    const obuf = ta.alloc(u8, 1400) catch return "?";
                    body = __zy_g_text(obuf, buf, mag, prec, 'e', true, false);
                }
            }
        },
        else => { // 'f','F'
            body = if (std.math.isFinite(mag))
                __zy_fixed(buf, mag, prec)
            else
                std.fmt.float.render(buf, mag, .{ .mode = .decimal, .precision = prec }) catch return "?";
        },
    }
    // `#`: the point stays (`f"{42:#.0f}"` is `42.`).
    if (spec.alt and std.math.isFinite(mag) and std.mem.indexOfScalar(u8, body, '.') == null) switch (spec.@"type") {
        'f', 'F', '%', 'e', 'E' => {
            const at = std.mem.indexOfAny(u8, body, "eE%") orelse body.len;
            const out = ta.alloc(u8, body.len + 1) catch return "?";
            @memcpy(out[0..at], body[0..at]);
            out[at] = '.';
            @memcpy(out[at + 1 ..], body[at..]);
            body = out;
        },
        else => {},
    };
    // `f"{x:.4_f}"` (3.14): the fraction in groups of three, from the point.
    if (spec.frac_grouping != 0) if (std.mem.indexOfScalar(u8, body, '.')) |dot| {
        var e = dot + 1;
        while (e < body.len and std.ascii.isDigit(body[e])) e += 1;
        const frac = body[dot + 1 .. e];
        if (frac.len > 3) {
            const out = ta.alloc(u8, body.len + (frac.len - 1) / 3) catch return "?";
            var o: usize = 0;
            @memcpy(out[0 .. dot + 1], body[0 .. dot + 1]);
            o = dot + 1;
            for (frac, 0..) |ch, k| {
                if (k > 0 and k % 3 == 0) {
                    out[o] = spec.frac_grouping;
                    o += 1;
                }
                out[o] = ch;
                o += 1;
            }
            @memcpy(out[o..], body[e..]);
            body = out;
        }
    };
    // `z`: a negative number that rounds to zero shows no sign.
    const neg_shown = neg and !(spec.z and for (body) |ch| {
        if (ch == 'e' or ch == 'E' or ch == '%') break true;
        if (ch != '0' and ch != '.' and ch != ',' and ch != '_') break false;
    } else true);
    // `f"{x:,.2f}"`: the integer part in groups of three.
    if (spec.grouping != 0 and body.len > 0 and std.ascii.isDigit(body[0])) {
        var k: usize = 0;
        while (k < body.len and std.ascii.isDigit(body[k])) k += 1;
        if (k > 3) {
            const g = __zy_group_digits(body[0..k], spec.grouping);
            const joined = ta.alloc(u8, g.len + body.len - k) catch return "?";
            @memcpy(joined[0..g.len], g);
            @memcpy(joined[g.len..], body[k..]);
            body = joined;
        }
    }
    const sign = __zy_sign_prefix(neg_shown, spec);
    const res = __zy_pad(spec, sign, body, '>');
    if (owned) |o| if (o.ptr != res.ptr) __zy_str_alloc().free(@constCast(o));
    // Sin memoria, `__zy_pad` devuelve el cuerpo tal cual: no puede ser un
    // trozo de la pila.
    const lo = @intFromPtr(&scratch);
    if (@intFromPtr(res.ptr) >= lo and @intFromPtr(res.ptr) < lo + scratch.len) return __zy_str_dupe(res);
    return res;
}

fn __zy_format_str(s: []const u8, spec: __ZyFmtSpec) []const u8 {
    var body = s;
    // (The precision counts characters.)
    if (spec.has_prec and spec.precision < body.len) {
        var it = (std.unicode.Utf8View.init(s) catch return __zy_pad(spec, "", s[0..spec.precision], '<')).iterator();
        var n: usize = 0;
        while (n < spec.precision) : (n += 1) if (it.nextCodepointSlice() == null) break;
        body = s[0..it.i];
    }
    // Strings default to left alignment.
    return __zy_pad(spec, "", body, '<');
}

// Format `v` according to a Python format spec string. Dispatches on the
// value's Zig type and the requested presentation type, checking the spec
// as the type's `__format__` does in CPython.
fn __zy_format_try(v: anytype, spec_str: []const u8) __zy_RErr![]const u8 {
    const T = @TypeOf(v);
    // Un objeto de una clase del programa: su `__format__`; sin él, con
    // formato vacío es `str(obj)` y con otro, el TypeError de Python.
    const OT = if (@typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) @typeInfo(T).pointer.child else T;
    if (comptime @typeInfo(OT) == .@"struct" and @hasDecl(OT, "__zy_pyname")) {
        // (On the object itself, by its pointer; a class by value, its value.)
        if (comptime @hasDecl(OT, "__zy_format_m")) return v.__zy_format_m(spec_str);
        if (spec_str.len == 0) return __zy_str(v);
        return __zy_raise(__ZY_TYPE_ERROR, "unsupported format string passed to " ++ OT.__zy_pyname ++ ".__format__");
    }
    // A dynamic value: as the value it holds.
    if (comptime T == ZyAny) switch (v) {
        .int => |n| return __zy_format_try(n, spec_str),
        .float => |f| return __zy_format_try(f, spec_str),
        .boolean => |b| return __zy_format_try(b, spec_str),
        .str => |t| return __zy_format_try(t, spec_str),
        // An object (a `Decimal`): its `__format__`, by name; with none,
        // `object.__format__`.
        .obj => |o| {
            for (o.vt.meths) |m| if (std.mem.eql(u8, m, "__format__")) {
                const r = try __zy_dyn_callmethod_try(v, "__format__", .{ZyAny.from(spec_str)}, __zy_kwdict(.{}));
                if (r == .str) return r.str;
                return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "__format__ must return a str, not {s}", .{__zy_type_repr_name(__zy_dyn_typename(r))}) catch "TypeError");
            };
            if (spec_str.len == 0) return __zy_str(v);
            // Of a subclass of a built-in type: the type's (`int.__format__`).
            if (o.vt.value) |val| return __zy_format_try(val(o.ptr), spec_str);
            return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "unsupported format string passed to {s}.__format__", .{__zy_type_repr_name(__zy_dyn_typename(v))}) catch "TypeError");
        },
        else => {
            if (spec_str.len == 0) return __zy_str_dupe(__zy_str(v));
            return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "unsupported format string passed to {s}.__format__", .{__zy_type_repr_name(__zy_dyn_typename(v))}) catch "TypeError");
        },
    };
    if (comptime @typeInfo(T) == .optional) {
        if (v) |x| return __zy_format_try(x, spec_str);
        return __zy_format_try(ZyAny.fromNone(), spec_str);
    }
    if (comptime T == @TypeOf(null)) return __zy_format_try(ZyAny.fromNone(), spec_str);
    const is_int = comptime T == ZyInt or T == bool or @typeInfo(T) == .int or @typeInfo(T) == .comptime_int;
    const is_float = comptime @typeInfo(T) == .float or @typeInfo(T) == .comptime_float;
    if (comptime is_int) {
        // `format(True, "")` is `str(True)`; any other spec, the int's.
        if (comptime T == bool) if (spec_str.len == 0) return __zy_str_dupe(if (v) "True" else "False");
        const tname = if (comptime T == bool) "bool" else "int";
        var spec = try __zy_parse_spec_try(spec_str, true, tname, 'd');
        const z: ZyInt = __zy_zint(v);
        switch (spec.@"type") {
            'e', 'E', 'f', 'F', 'g', 'G', '%' => {
                const f = z.toF64();
                if (std.math.isInf(f)) return __zy_raise(__ZY_OVERFLOW_ERROR, "int too large to convert to float");
                return __zy_format_float(f, spec);
            },
            0, 'd', 'n', 'b', 'o', 'x', 'X', 'c' => {},
            else => |t| return __zy_unknown_code(t, tname),
        }
        if (spec.has_prec) return __zy_raise(__ZY_VALUE_ERROR, "Precision not allowed in integer format specifier");
        if (spec.z) return __zy_raise(__ZY_VALUE_ERROR, "Negative zero coercion (z) not allowed in integer format specifier");
        if (spec.@"type" == 'n') spec.@"type" = 'd';
        if (spec.@"type" == 'c') {
            if (spec.sign != 0) return __zy_raise(__ZY_VALUE_ERROR, "Sign not allowed with integer format specifier 'c'");
            if (spec.alt) return __zy_raise(__ZY_VALUE_ERROR, "Alternate form (#) not allowed with integer format specifier 'c'");
            const cp: i64 = (if (z.isBig()) (z.bigPtr().toInt(i64) catch null) else z.small()) orelse return __zy_raise(__ZY_OVERFLOW_ERROR, "Python int too large to convert to C long");
            if (cp < 0 or cp > 0x10FFFF) return __zy_raise(__ZY_OVERFLOW_ERROR, "%c arg not in range(0x110000)");
            return __zy_pad(spec, "", __zy_chr(cp), '>');
        }
        if (z.isBig()) if (z.bigPtr().toInt(i128)) |_| {} else |_| return __zy_format_big(z, spec);
        return __zy_format_int(__zy_as_i128(z), spec);
    }
    if (comptime is_float) {
        var spec = try __zy_parse_spec_try(spec_str, true, "float", 0);
        switch (spec.@"type") {
            0, 'e', 'E', 'f', 'F', 'g', 'G', '%' => {},
            'n' => spec.@"type" = 'g',
            else => |t| return __zy_unknown_code(t, "float"),
        }
        return __zy_format_float(v, spec);
    }
    if (comptime isStringType(T)) {
        // (The text is the caller's to free: a copy.)
        if (spec_str.len == 0) return __zy_str_dupe(v);
        const spec = try __zy_parse_spec_try(spec_str, false, "str", 's');
        if (spec.@"type" != 0 and spec.@"type" != 's') return __zy_unknown_code(spec.@"type", "str");
        if (spec.sign != 0) return __zy_raise(__ZY_VALUE_ERROR, "Sign not allowed in string format specifier");
        if (spec.z) return __zy_raise(__ZY_VALUE_ERROR, "Negative zero coercion (z) not allowed in string format specifier");
        if (spec.alt) return __zy_raise(__ZY_VALUE_ERROR, "Alternate form (#) not allowed in string format specifier");
        if (spec.@"align" == '=') return __zy_raise(__ZY_VALUE_ERROR, "'=' alignment not allowed in string format specifier");
        return __zy_format_str(v, spec);
    }
    // Any other value (a list, None, bytes): `object.__format__`, its str
    // for an empty spec, else the TypeError.
    if (spec_str.len == 0) return __zy_str_dupe(__zy_str(v));
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "unsupported format string passed to {s}.__format__", .{__zy_pct_tname(v)}) catch "TypeError");
}
fn __zy_format(v: anytype, spec_str: []const u8) []const u8 {
    return __zy_format_try(v, spec_str) catch __zy_unhandled();
}

fn __zy_fmt_int(comptime base: u8, v: anytype) []const u8 {
    const T = @TypeOf(v);
    const n: i64 = if (T == ZyInt) v.small() else @intCast(v);
    var buf: [80]u8 = undefined;
    const s = switch (base) {
        'x' => std.fmt.bufPrint(&buf, "{x}", .{n}) catch return "?",
        'X' => std.fmt.bufPrint(&buf, "{X}", .{n}) catch return "?",
        'b' => std.fmt.bufPrint(&buf, "{b}", .{n}) catch return "?",
        'o' => std.fmt.bufPrint(&buf, "{o}", .{n}) catch return "?",
        else => std.fmt.bufPrint(&buf, "{d}", .{n}) catch return "?",
    };
    return __zy_str_dupe(s);
}

/// What `__str__`/`__repr__` gave, as the text `str()`/`repr()` give: a
/// value of any type must hold a str (Python's TypeError otherwise).
inline fn __zy_dunder_text(comptime dunder: []const u8, v: anytype) []const u8 {
    const T = @TypeOf(v);
    if (comptime isStringType(T)) return v;
    if (comptime T == ZyAny) {
        if (v == .str) return v.str;
        @panic(std.fmt.allocPrint(__zy_str_alloc(), "TypeError: " ++ dunder ++ " returned non-string (type {s})", .{__zy_type_repr_name(__zy_dyn_typename(v))}) catch "TypeError");
    }
    return __zy_str(v);
}
/// `f"{v}"`: `format(v, "")`, so an object's own `__format__` decides (one
/// of a class of the program, or held by a dynamic value); any other value,
/// its `str`. (A text of its own, as `__zy_str` gives: the f-string frees
/// it, and a `__format__` may give back one it keeps.)
fn __zy_fstr(v: anytype) []const u8 {
    const T = @TypeOf(v);
    const OT = if (@typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) @typeInfo(T).pointer.child else T;
    if (comptime @typeInfo(OT) == .@"struct" and @hasDecl(OT, "__zy_pyname") and @hasDecl(OT, "__zy_format_m")) return __zy_str_dupe(__zy_format(v, ""));
    if (comptime T == ZyAny) if (v == .obj) return __zy_str_dupe(__zy_format(v, ""));
    if (comptime @typeInfo(T) == .optional) {
        if (v) |inner| return __zy_fstr(inner) else return "None";
    }
    return __zy_str(v);
}

fn __zy_str(v: anytype) []const u8 {
    const T = @TypeOf(v);
    if (comptime @typeInfo(T) == .optional) {
        if (v) |__zy_inner| return __zy_str(__zy_inner) else return "None";
    }
    if (comptime @typeInfo(T) == .null) return "None";
    if (comptime isStringType(T)) return v;
    if (T == bool) return if (v) "True" else "False";
    if (T == ZyInt) {
        if (v.isBig()) return v.bigPtr().toString(__zy_str_alloc(), 10, .lower) catch "?";
        var buf: [64]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, "{d}", .{v.small()}) catch return "?";
        return __zy_str_dupe(s);
    }
    if (comptime @typeInfo(T) == .float or @typeInfo(T) == .comptime_float) {
        // El `repr` de Python (`2.0`, `1e+20`), el mismo que usa `print`.
        var w = __ZyBuf{};
        __zy_print_float(&w, v);
        return __zy_str_dupe(w.bytes());
    }
    if (comptime @typeInfo(T) == .int or @typeInfo(T) == .comptime_int) {
        var buf: [64]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, "{d}", .{v}) catch return "?";
        return __zy_str_dupe(s);
    }
    // Containers (list/tuple/dict/set/range/bytes) and other values render
    // through the shared print machinery so `str([1, 2])` yields "[1, 2]".
    {
        var w = __ZyBuf{};
        __zy_print_one(&w, v);
        const out = __zy_str_alloc().alloc(u8, w.len) catch return "?";
        @memcpy(out, w.bytes());
        return out;
    }
}

// repr(v): like str(v) but strings are quoted and containers render their
// elements via repr. Mirrors Python's `repr`.
/// `ascii(x)`: el repr con cada carácter no ASCII escapado (\xhh,
/// \uhhhh o \Uhhhhhhhh), como Python.
fn __zy_ascii(s: []const u8) []const u8 {
    var need = false;
    for (s) |ch| if (ch >= 0x80) {
        need = true;
        break;
    };
    if (!need) return s;
    var out = std.ArrayList(u8).empty;
    defer out.deinit(__zy_coll_alloc());
    var i: usize = 0;
    while (i < s.len) {
        const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        if (n == 1 or i + n > s.len) {
            out.append(__zy_coll_alloc(), s[i]) catch @panic("MemoryError");
            i += 1;
            continue;
        }
        const cp = std.unicode.utf8Decode(s[i .. i + n]) catch s[i];
        var b: [12]u8 = undefined;
        const t = if (cp < 0x100)
            std.fmt.bufPrint(&b, "\\x{x:0>2}", .{cp}) catch ""
        else if (cp < 0x10000)
            std.fmt.bufPrint(&b, "\\u{x:0>4}", .{cp}) catch ""
        else
            std.fmt.bufPrint(&b, "\\U{x:0>8}", .{cp}) catch "";
        out.appendSlice(__zy_coll_alloc(), t) catch @panic("MemoryError");
        i += n;
    }
    return __zy_str_dupe(out.items);
}

fn __zy_repr(v: anytype) []const u8 {
    const T = @TypeOf(v);
    // (A class of the program held as its type: its class object's,
    // `<class 'collections.ChainMap'>`.)
    if (comptime T == type) return __zy_repr(ZyAny.from(v));
    if (comptime @typeInfo(T) == .optional) {
        if (v) |__zy_inner| return __zy_repr(__zy_inner) else return "None";
    }
    if (comptime isStringType(T)) {
        var w = __ZyBuf{};
        __zy_write_str_repr(&w, v);
        return __zy_str_dupe(w.bytes());
    }
    var w = __ZyBuf{};
    __zy_print_repr(&w, v);
    const out = __zy_str_alloc().alloc(u8, w.len) catch return "?";
    @memcpy(out, w.bytes());
    return out;
}

/// `hash(x)` as CPython computes it: an int modulo 2**61 - 1 with its sign
/// (-1 is -2), a float by the same rule (`hash(1.0) == hash(1)`), None's
/// constant, a tuple and a frozenset from the hashes of their items, an
/// object by its class's `__hash__` or else by its identity. A list, dict or
/// set, or an object whose class defines `__eq__` and no `__hash__`, is the
/// TypeError. A str or bytes by a hash of its bytes (CPython's is random per
/// run, so no program depends on its value).
inline fn __zy_hash_zyint_i64(v: ZyInt) i64 {
    // CPython's: the value modulo 2**61 - 1, with its sign; -1 is -2.
    const p: i64 = (1 << 61) - 1;
    if (!v.isBig()) {
        const s = v.small();
        if (s > -p and s < p) return if (s == -1) -2 else s;
    }
    const neg = v.lt(ZyInt.fromI64(0));
    var h = (if (neg) v.neg() else v).mod(ZyInt.fromI64(p)).toI64();
    if (neg) h = -h;
    return if (h == -1) -2 else h;
}
fn __zy_hash_try(v: anytype) __zy_RErr!ZyInt {
    const T = @TypeOf(v);
    if (T == ZyInt) return ZyInt.fromI64(__zy_hash_zyint_i64(v));
    if (T == comptime_int) return __zy_hash_try(ZyInt.fromI64(v));
    if (comptime @typeInfo(T) == .int) return __zy_hash_try(ZyInt.fromI64(@intCast(v)));
    if (T == bool) return ZyInt.fromI64(if (v) 1 else 0);
    if (T == []const u8 or T == []u8) return ZyInt.fromI64(__zy_hash_bytes(v));
    if (T == f64 or T == f32 or T == comptime_float) return ZyInt.fromI64(__zy_hash_f64(@as(f64, v)));
    if (T == @TypeOf(null) or T == void) return ZyInt.fromI64(__ZY_HASH_NONE);
    if (comptime @typeInfo(T) == .optional) return if (v) |x| __zy_hash_try(x) else ZyInt.fromI64(__ZY_HASH_NONE);
    if (T == ZyAny) return __zy_hash_any(v);
    // A tuple of any length (a list marked as one): its items, as a tuple.
    if (comptime @typeInfo(T) == .@"struct" and __zy_isList(T)) if (v.is_tuple) {
        const lanes = __zy_str_alloc().alloc(i64, v.items.items.len) catch @panic("MemoryError");
        for (v.items.items, 0..) |x, i| lanes[i] = (try __zy_hash_try(x)).toI64();
        return ZyInt.fromI64(__zy_hash_tuple(lanes));
    };
    if (comptime @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) {
        var lanes: [@typeInfo(T).@"struct".fields.len]i64 = undefined;
        inline for (@typeInfo(T).@"struct".fields, 0..) |f, i| lanes[i] = (try __zy_hash_try(@field(v, f.name))).toI64();
        return ZyInt.fromI64(__zy_hash_tuple(&lanes));
    }
    return __zy_hash_any(ZyAny.from(v));
}
fn __zy_hash(v: anytype) ZyInt {
    return __zy_hash_try(v) catch __zy_unhandled();
}
/// `hash(None)`: a constant since CPython 3.12.
const __ZY_HASH_NONE: i64 = 0xFCA86420;
fn __zy_hash_bytes(b: []const u8) i64 {
    // The 64 bits, signed and cut to 62: a small int (no reserve).
    const h = @as(i64, @bitCast(std.hash.Wyhash.hash(0, b))) >> 2;
    return if (h == -1) -2 else h;
}
/// CPython's `_Py_HashDouble`: the float as the rational it is, modulo
/// 2**61 - 1; the infinities are ±314159, a NaN 0.
fn __zy_hash_f64(v: f64) i64 {
    const P: u64 = (1 << 61) - 1;
    if (std.math.isInf(v)) return if (v > 0) 314159 else -314159;
    if (std.math.isNan(v)) return 0;
    const fr = std.math.frexp(v);
    var m = fr.significand;
    var e: i64 = fr.exponent;
    var sign: i64 = 1;
    if (m < 0) {
        sign = -1;
        m = -m;
    }
    var x: u64 = 0;
    while (m != 0) {
        x = ((x << 28) & P) | (x >> (61 - 28));
        m *= 268435456.0;
        e -= 28;
        const y: u64 = @intFromFloat(m);
        m -= @floatFromInt(y);
        x += y;
        if (x >= P) x -= P;
    }
    const sh: u6 = @intCast(if (e >= 0) @mod(e, 61) else 61 - 1 - @mod(-1 - e, 61));
    x = ((x << sh) & P) | (x >> @as(u6, @intCast(61 - @as(u7, sh))));
    const r = @as(i64, @intCast(x)) * sign;
    return if (r == -1) -2 else r;
}
/// CPython's `tuplehash` (xxHash's mixing) over the items' hashes.
fn __zy_hash_tuple(lanes: []const i64) i64 {
    const XP1: u64 = 11400714785074694791;
    const XP2: u64 = 14029467366897019727;
    const XP5: u64 = 2870177450012600261;
    var acc: u64 = XP5;
    for (lanes) |l| {
        acc +%= @as(u64, @bitCast(l)) *% XP2;
        acc = std.math.rotl(u64, acc, 31);
        acc *%= XP1;
    }
    acc +%= @as(u64, lanes.len) ^ (XP5 ^ 3527539);
    if (acc == std.math.maxInt(u64)) return 1546275796;
    return @bitCast(acc);
}
/// CPython's `frozenset_hash`: the items' hashes, shuffled and combined
/// in any order.
fn __zy_hash_frozenset(hs: []const i64) i64 {
    var h: u64 = 0;
    for (hs) |x| {
        const u: u64 = @bitCast(x);
        h ^= ((u ^ 89869747) ^ (u << 16)) *% 3644798167;
    }
    h ^= (@as(u64, hs.len) + 1) *% 1927868237;
    h ^= (h >> 11) ^ (h >> 25);
    h = h *% 69069 +% 907133923;
    if (h == std.math.maxInt(u64)) return 590923713;
    return @bitCast(h);
}
fn __zy_unhashable(tn: []const u8) __zy_RErr!ZyInt {
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "unhashable type: '{s}'", .{tn}) catch "unhashable type");
}
/// The type of what `v` holds that has no hash (`v` itself, or an item of a
/// tuple, a frozenset), as `hash(v)` names it; null when it hashes.
fn __zy_unhashable_part(v0: ZyAny) ?[]const u8 {
    const v = v0.unview();
    switch (v) {
        .tuple => for (v.asTuple().slice()) |x| if (__zy_unhashable_part(x)) |n| return n,
        .list => return if (v.asList().is_tuple) blk: {
            for (v.asList().items.items) |x| if (__zy_unhashable_part(x)) |n| break :blk n;
            break :blk null;
        } else if (v.asList().is_deque) "collections.deque" else "list",
        .dict => return "dict",
        .set => if (!v.asSet().frozen) return "set",
        .obj => |o| if (o.vt != __zy_obj_vt(ZyBytes) and o.vt.hash == null and o.vt.unhashable) return __zy_type_repr_name(o.vt.typename),
        else => {},
    }
    return null;
}
/// A key of a dict or an item of a set (`what`) that may have no hash: the
/// key itself, or Python's TypeError (`cannot use 'list' as a dict key
/// (unhashable type: 'list')`). Codegen `emitHashed`.
fn __zy_key_hashed_try(k: anytype, comptime what: []const u8) __zy_RErr!@TypeOf(k) {
    const v = ZyAny.from(k);
    const part = __zy_unhashable_part(v) orelse return k;
    const outer = __zy_type_repr_name(__zy_dyn_typename(v));
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "cannot use '{s}' as a " ++ what ++ " (unhashable type: '{s}')", .{ outer, part }) catch "unhashable type");
}
fn __zy_key_hashed(k: anytype, comptime what: []const u8) @TypeOf(k) {
    return __zy_key_hashed_try(k, what) catch __zy_unhandled();
}
/// A set made from an iterable (`set(xs)`, `frozenset(xs)`) whose items may
/// have no hash: the set, or Python's TypeError of the first such item.
fn __zy_key_hashed_items_try(s: anytype, comptime what: []const u8) __zy_RErr!@TypeOf(s) {
    for (@constCast(&s).slice()) |x| _ = try __zy_key_hashed_try(x, what);
    return s;
}
/// `object.__hash__(x)`: of an object, its address rotated by 4 bits (what
/// `hash(x)` gives when its class defines no `__hash__`); of anything else,
/// its hash.
fn __zy_objhash(v: ZyAny) ZyInt {
    if (v != .obj) return __zy_hash_any(v) catch __zy_unhandled();
    const r: i64 = @bitCast(std.math.rotr(u64, @intFromPtr(v.obj.ptr), 4));
    return ZyInt.fromI64(if (r == -1) -2 else r);
}
fn __zy_hash_any(v0: ZyAny) __zy_RErr!ZyInt {
    const v = v0.unview();
    switch (v) {
        .none => return ZyInt.fromI64(__ZY_HASH_NONE),
        .int => |n| return __zy_hash_try(n),
        .boolean => |b| return ZyInt.fromI64(@intFromBool(b)),
        .float => |f| return ZyInt.fromI64(__zy_hash_f64(f)),
        .str => |s| return ZyInt.fromI64(__zy_hash_bytes(s)),
        .tuple => {
            const items = v.asTuple().slice();
            const lanes = __zy_str_alloc().alloc(i64, items.len) catch @panic("MemoryError");
            for (items, 0..) |x, i| lanes[i] = (try __zy_hash_any(x)).toI64();
            return ZyInt.fromI64(__zy_hash_tuple(lanes));
        },
        // A tuple of any length held as its list: as the equal tuple.
        .list => {
            const xs = v.asList();
            if (!xs.is_tuple) return __zy_unhashable(if (xs.is_deque) "collections.deque" else "list");
            const lanes = __zy_str_alloc().alloc(i64, xs.items.items.len) catch @panic("MemoryError");
            for (xs.items.items, 0..) |x, i| lanes[i] = (try __zy_hash_any(x)).toI64();
            return ZyInt.fromI64(__zy_hash_tuple(lanes));
        },
        .dict => return __zy_unhashable("dict"),
        .set => {
            const st = v.asSet();
            if (!st.frozen) return __zy_unhashable("set");
            const items = st.slice();
            const hs = __zy_str_alloc().alloc(i64, items.len) catch @panic("MemoryError");
            for (items, 0..) |x, i| hs[i] = (try __zy_hash_any(x)).toI64();
            return ZyInt.fromI64(__zy_hash_frozenset(hs));
        },
        .obj => |o| {
            if (o.vt == __zy_obj_vt(ZyBytes)) return ZyInt.fromI64(__zy_hash_bytes(__zy_b_view(v)));
            if (o.vt.hash) |h| return __zy_hash_dunder_try(h(o.ptr));
            if (o.vt.unhashable) return __zy_unhashable(__zy_type_repr_name(o.vt.typename));
            // A subclass of a built-in type: its value's (`str.__hash__`).
            if (o.vt.value) |val| return __zy_hash_any(val(o.ptr));
            return __zy_objhash(v);
        },
    }
}

