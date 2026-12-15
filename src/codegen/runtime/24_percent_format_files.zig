// ---- runtime/24_percent_format_files.zig ----
// ---- formato con % (`"%s tiene %d" % (a, b)`) ----
// Se traduce a la misma maquinaria que `format()` y las f-strings: cada
// conversión se convierte en un `__ZyFmtSpec` y se formatea con ella. Los
// argumentos se comprueban como en CPython (PyUnicode_Format): su número,
// su tipo para cada conversión y la clave de un diccionario, con la misma
// excepción y el mismo texto.
const __ZyPctConv = struct { spec: __ZyFmtSpec = .{}, conv: u8 = 0, conv_at: usize = 0, end: usize = 0, star_w: bool = false, star_p: bool = false };

/// Lee una conversión `%[banderas][ancho][.precisión][hlL]tipo` desde `i`;
/// `conv` es 0 si el formato acaba antes del tipo.
fn __zy_pct_parse(fmt: []const u8, start: usize) __ZyPctConv {
    var r = __ZyPctConv{};
    var i = start;
    while (i < fmt.len) : (i += 1) {
        switch (fmt[i]) {
            '-' => r.spec.@"align" = '<',
            '+' => r.spec.sign = '+',
            ' ' => { if (r.spec.sign != '+') r.spec.sign = ' '; },
            '#' => r.spec.alt = true,
            '0' => r.spec.zero = true,
            else => break,
        }
    }
    if (i < fmt.len and fmt[i] == '*') {
        r.star_w = true;
        i += 1;
    } else while (i < fmt.len and fmt[i] >= '0' and fmt[i] <= '9') : (i += 1) {
        r.spec.width = r.spec.width * 10 + (fmt[i] - '0');
    }
    if (i < fmt.len and fmt[i] == '.') {
        i += 1;
        r.spec.has_prec = true;
        if (i < fmt.len and fmt[i] == '*') {
            r.star_p = true;
            i += 1;
        } else while (i < fmt.len and fmt[i] >= '0' and fmt[i] <= '9') : (i += 1) {
            r.spec.precision = r.spec.precision * 10 + (fmt[i] - '0');
        }
    }
    // Los modificadores de longitud de C no cambian nada.
    while (i < fmt.len and (fmt[i] == 'h' or fmt[i] == 'l' or fmt[i] == 'L')) i += 1;
    r.conv_at = i;
    if (i < fmt.len) {
        r.conv = fmt[i];
        i += 1;
    }
    r.end = i;
    return r;
}
/// The spec's zero flag, once the width and the alignment are final.
fn __zy_pct_zero(spec: *__ZyFmtSpec) void {
    if (spec.zero and spec.@"align" == 0) {
        spec.@"align" = '=';
        spec.fill = "0";
    }
}

/// A text conversion (`%s`, `%r`, `%a`, `%c`): `%` right-aligns text by default,
/// and width and precision count characters, not bytes.
fn __zy_pct_str(w: *__ZyBuf, s: []const u8, spec: __ZyFmtSpec) void {
    var body = s;
    var chars = std.unicode.utf8CountCodepoints(s) catch s.len;
    if (spec.has_prec and spec.precision < chars) {
        var it = (std.unicode.Utf8View.init(s) catch return w.writeAll(s)).iterator();
        var n: usize = 0;
        while (n < spec.precision) : (n += 1) _ = it.nextCodepointSlice();
        body = s[0..it.i];
        chars = spec.precision;
    }
    const pad = if (spec.width > chars) spec.width - chars else 0;
    const left = spec.@"align" == '<';
    if (!left) for (0..pad) |_| w.writeAll(" ");
    w.writeAll(body);
    if (left) for (0..pad) |_| w.writeAll(" ");
}

/// The name of the type of `v` for a message (`not str`).
fn __zy_pct_tname(v: anytype) []const u8 {
    const T = @TypeOf(v);
    if (comptime isStringType(T)) return "str";
    if (comptime @typeInfo(T) == .optional) {
        if (v) |x| return __zy_pct_tname(x);
        return "NoneType";
    }
    if (comptime T == @TypeOf(null) or T == void) return "NoneType";
    return __zy_type_repr_name(__zy_dyn_typename(ZyAny.from(v)));
}

/// What a numeric conversion reads from a value: an int, a float, or
/// neither (Python's TypeError).
const __ZyPctNum = union(enum) { int: ZyInt, float: f64, none };
fn __zy_pct_num(v: anytype, comptime want_float: bool) __zy_RErr!__ZyPctNum {
    const T = @TypeOf(v);
    if (comptime T == ZyInt) return .{ .int = v };
    if (comptime T == bool) return .{ .int = ZyInt.fromI64(@intFromBool(v)) };
    if (comptime @typeInfo(T) == .int or @typeInfo(T) == .comptime_int) return .{ .int = __zy_zint(v) };
    if (comptime @typeInfo(T) == .float or @typeInfo(T) == .comptime_float) return .{ .float = v };
    if (comptime isStringType(T)) return .none;
    if (comptime @typeInfo(T) == .optional) {
        if (v) |x| return __zy_pct_num(x, want_float);
        return .none;
    }
    if (comptime T == @TypeOf(null) or T == void) return .none;
    const d: ZyAny = if (comptime T == ZyAny) v else ZyAny.from(v);
    switch (d) {
        .int => |x| return .{ .int = x },
        .float => |x| return .{ .float = x },
        .boolean => |x| return .{ .int = ZyInt.fromI64(@intFromBool(x)) },
        .obj => {
            // A subclass of int or float: its value; an object with
            // `__float__` / `__index__` / `__int__`: what it gives.
            const b = d.builtinValue();
            if (b == .int or b == .float or b == .boolean) return __zy_pct_num(b, want_float);
            const names: []const []const u8 = if (want_float) &.{ "__float__", "__index__" } else &.{ "__index__", "__int__" };
            for (names) |nm| if (__zy_getattr_opt(d, nm) != null) {
                const r = try __zy_dyn_callmethod_try(d, nm, .{}, __zy_kwdict(.{}));
                if (r == .int or r == .float or r == .boolean) return __zy_pct_num(r, want_float);
            };
            return .none;
        },
        else => return .none,
    }
}
/// A whole float as the int it is (`%d` truncates).
fn __zy_pct_trunc(f: f64) __zy_RErr!ZyInt {
    if (std.math.isNan(f)) return __zy_raise(__ZY_VALUE_ERROR, "cannot convert float NaN to integer");
    if (std.math.isInf(f)) return __zy_raise(__ZY_OVERFLOW_ERROR, "cannot convert float infinity to integer");
    const t = @trunc(f);
    if (@abs(t) < 9223372036854775808.0) return ZyInt.fromI64(@intFromFloat(t));
    const fr = std.math.frexp(t);
    return ZyInt.fromI64(@intFromFloat(std.math.ldexp(fr.significand, 53))).bit_lshift(ZyInt.fromI64(fr.exponent - 53));
}
fn __zy_pct_fmt_int(n: ZyInt, spec: __ZyFmtSpec) []const u8 {
    if (n.isBig()) if (n.bigPtr().toInt(i128)) |_| {} else |_| return __zy_format_big(n, spec);
    return __zy_format_int(__zy_as_i128(n), spec);
}
/// `%d`, `%x`, `%o` of an int: a precision is the least number of digits
/// (`'%.3d' % 5` is `005`), within the width.
fn __zy_pct_int(w: *__ZyBuf, c: __ZyPctConv, n: ZyInt) void {
    var spec = c.spec;
    spec.@"type" = if (c.conv == 'i' or c.conv == 'u') 'd' else c.conv;
    spec.has_prec = false;
    spec.precision = 0;
    if (!c.spec.has_prec) {
        __zy_pct_zero(&spec);
        return w.writeAll(__zy_pct_fmt_int(n, spec));
    }
    const neg = n.cmp(ZyInt.fromI64(0)) == .lt;
    const signlen: usize = if (neg or spec.sign == '+' or spec.sign == ' ') 1 else 0;
    const prefixlen: usize = if (spec.alt and spec.@"type" != 'd') 2 else 0;
    const least = signlen + prefixlen + c.spec.precision;
    if (spec.zero and spec.@"align" == 0) {
        spec.width = @max(spec.width, least);
        __zy_pct_zero(&spec);
        return w.writeAll(__zy_pct_fmt_int(n, spec));
    }
    var inner = spec;
    inner.width = least;
    inner.@"align" = '=';
    inner.fill = "0";
    __zy_pct_str(w, __zy_pct_fmt_int(n, inner), .{ .width = spec.width, .@"align" = spec.@"align" });
}

fn __zy_pct_one(w: *__ZyBuf, c: __ZyPctConv, v: anytype, fmt: []const u8) __zy_RErr!void {
    switch (c.conv) {
        's' => __zy_pct_str(w, __zy_str(v), c.spec),
        'r' => __zy_pct_str(w, __zy_repr(v), c.spec),
        'a' => __zy_pct_str(w, __zy_ascii(__zy_repr(v)), c.spec),
        'd', 'i', 'u', 'x', 'X', 'o' => {
            const whole = c.conv == 'x' or c.conv == 'X' or c.conv == 'o';
            const n: ZyInt = switch (try __zy_pct_num(v, false)) {
                .int => |x| x,
                .float => |f| if (whole)
                    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "%{c} format: an integer is required, not float", .{c.conv}) catch "TypeError")
                else
                    try __zy_pct_trunc(f),
                .none => return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "%{c} format: {s} is required, not {s}", .{ c.conv, if (whole) "an integer" else "a real number", __zy_pct_tname(v) }) catch "TypeError"),
            };
            __zy_pct_int(w, c, n);
        },
        'f', 'F', 'e', 'E', 'g', 'G' => {
            const f: f64 = switch (try __zy_pct_num(v, true)) {
                .float => |x| x,
                .int => |x| blk: {
                    const f = x.toF64();
                    if (std.math.isInf(f)) return __zy_raise(__ZY_OVERFLOW_ERROR, "int too large to convert to float");
                    break :blk f;
                },
                .none => return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "must be real number, not {s}", .{__zy_pct_tname(v)}) catch "TypeError"),
            };
            var spec = c.spec;
            spec.@"type" = c.conv;
            // `%f` sin precisión son 6 decimales en Python.
            if (!spec.has_prec) {
                spec.has_prec = true;
                spec.precision = 6;
            }
            __zy_pct_zero(&spec);
            w.writeAll(__zy_format_float(f, spec));
        },
        'c' => {
            // A one-character string stands for itself; an int is a code point.
            const T = @TypeOf(v);
            const text: ?[]const u8 = if (comptime isStringType(T)) v else if (comptime T == ZyAny) (if (v == .str) v.str else null) else null;
            if (text) |t| {
                const n = std.unicode.utf8CountCodepoints(t) catch t.len;
                if (n != 1) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "%c requires an int or a unicode character, not a string of length {d}", .{n}) catch "TypeError");
                return __zy_pct_str(w, t, c.spec);
            }
            const n: ZyInt = switch (try __zy_pct_num(v, false)) {
                .int => |x| x,
                else => return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "%c requires an int or a unicode character, not {s}", .{__zy_pct_tname(v)}) catch "TypeError"),
            };
            if (n.isBig() or n.small() < 0 or n.small() > 0x10FFFF) return __zy_raise(__ZY_OVERFLOW_ERROR, "%c arg not in range(0x110000)");
            __zy_pct_str(w, __zy_chr(n.small()), c.spec);
        },
        else => {
            // CPython names an ASCII character and writes '?' for any other,
            // at its index in characters.
            const at = std.unicode.utf8CountCodepoints(fmt[0..c.conv_at]) catch c.conv_at;
            const cp: u21 = blk: {
                const l = std.unicode.utf8ByteSequenceLength(c.conv) catch break :blk c.conv;
                if (c.conv_at + l > fmt.len) break :blk c.conv;
                break :blk std.unicode.utf8Decode(fmt[c.conv_at .. c.conv_at + l]) catch c.conv;
            };
            const shown: u8 = if (cp >= 32 and cp < 127) @intCast(cp) else '?';
            return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "unsupported format character '{c}' (0x{x}) at index {d}", .{ shown, cp, at }) catch "ValueError");
        },
    }
}

/// The arguments of a `%` format: the items of a Zig tuple (a literal
/// tuple, a tuple value, or the one value that is no tuple).
fn __ZyPctTuple(comptime T: type) type {
    return struct {
        t: T,
        const fields = @typeInfo(T).@"struct".fields;
        fn len(_: @This()) usize {
            return fields.len;
        }
        fn one(self: @This(), k: usize, w: *__ZyBuf, c: __ZyPctConv, fmt: []const u8) __zy_RErr!void {
            inline for (fields, 0..) |f, j| if (j == k) return __zy_pct_one(w, c, @field(self.t, f.name), fmt);
            unreachable;
        }
        fn int(self: @This(), k: usize) __zy_RErr!i64 {
            inline for (fields, 0..) |f, j| if (j == k) return __zy_pct_star(@field(self.t, f.name));
            unreachable;
        }
    };
}
/// The same, known only when it runs (a dynamic tuple).
const __ZyPctSlice = struct {
    xs: []const ZyAny,
    fn len(self: @This()) usize {
        return self.xs.len;
    }
    fn one(self: @This(), k: usize, w: *__ZyBuf, c: __ZyPctConv, fmt: []const u8) __zy_RErr!void {
        return __zy_pct_one(w, c, self.xs[k], fmt);
    }
    fn int(self: @This(), k: usize) __zy_RErr!i64 {
        return __zy_pct_star(self.xs[k]);
    }
};
/// A `*` width or precision: an int.
fn __zy_pct_star(v: anytype) __zy_RErr!i64 {
    const T = @TypeOf(v);
    if (comptime T == bool or T == ZyInt or T == ZyAny or @typeInfo(T) == .int or @typeInfo(T) == .comptime_int) {
        if (comptime T == ZyAny) if (v != .int and v != .boolean) return __zy_raise(__ZY_TYPE_ERROR, "* wants int");
        const z = __zy_zint(v);
        if (z.isBig()) return __zy_raise(__ZY_OVERFLOW_ERROR, "Python int too large to convert to C ssize_t");
        return z.small();
    }
    return __zy_raise(__ZY_TYPE_ERROR, "* wants int");
}

/// `%(key)s`: the value `map[key]` (no mapping: void).
fn __zy_pct_keyed(w: *__ZyBuf, c: __ZyPctConv, map: anytype, key: []const u8, fmt: []const u8) __zy_RErr!void {
    const M = @TypeOf(map);
    if (comptime M == void) return __zy_raise(__ZY_TYPE_ERROR, "format requires a mapping");
    if (comptime M == ZyAny) {
        if (map == .dict) {
            const v = map.asDict().get(ZyAny.from(key)) orelse return __zy_key_raise(key);
            return __zy_pct_one(w, c, v, fmt);
        }
        if (map == .list) return __zy_raise(__ZY_TYPE_ERROR, "list indices must be integers or slices, not str");
        // Any other mapping (an object's `vars()`, a class with
        // `__getitem__`): its item, as CPython takes any object that
        // subscripts.
        if (map == .obj) return __zy_pct_one(w, c, try __zy_any_getitem_try(map, ZyAny.from(key)), fmt);
        return __zy_raise(__ZY_TYPE_ERROR, "format requires a mapping");
    } else if (comptime @typeInfo(M) == .@"struct" and __zy_isDict(M)) {
        var d = map;
        const K = @FieldType(M.__ZEntry, "key");
        // (A dict of keys of another type: no text is one of them.)
        if (comptime !(K == ZyAny or isStringType(K))) return __zy_key_raise(key);
        const kv = if (comptime K == ZyAny) ZyAny.from(key) else key;
        const v = @constCast(&d).get(kv) orelse return __zy_key_raise(key);
        return __zy_pct_one(w, c, v, fmt);
    } else {
        if (comptime @typeInfo(M) == .@"struct" and @hasField(M, "items")) return __zy_raise(__ZY_TYPE_ERROR, "list indices must be integers or slices, not str");
        return __zy_raise(__ZY_TYPE_ERROR, "format requires a mapping");
    }
}

/// `fmt % args`, CPython's algorithm: `args` gives the positional values,
/// `map` the mapping of `%(key)` conversions (void: none); `lenient`, a
/// single value that subscripts (a dict, a list), leaves values unused.
fn __zy_pct_core(fmt: []const u8, args: anytype, map: anytype, lenient: bool) __zy_RErr![]const u8 {
    var w = __ZyBuf{};
    const n = args.len();
    var k: usize = 0;
    // After a `%(key)` conversion the positional values are spent.
    var keyed = false;
    var i: usize = 0;
    while (i < fmt.len) {
        const pct = std.mem.indexOfScalarPos(u8, fmt, i, '%') orelse {
            w.writeAll(fmt[i..]);
            break;
        };
        w.writeAll(fmt[i..pct]);
        i = pct + 1;
        if (i < fmt.len and fmt[i] == '%') {
            w.writeAll("%");
            i += 1;
            continue;
        }
        var key: ?[]const u8 = null;
        if (i < fmt.len and fmt[i] == '(') {
            if (comptime @TypeOf(map) == void) return __zy_raise(__ZY_TYPE_ERROR, "format requires a mapping");
            var depth: usize = 1;
            var j = i + 1;
            while (j < fmt.len and depth > 0) : (j += 1) {
                if (fmt[j] == '(') depth += 1 else if (fmt[j] == ')') depth -= 1;
            }
            if (depth > 0) return __zy_raise(__ZY_VALUE_ERROR, "incomplete format key");
            key = fmt[i + 1 .. j - 1];
            i = j;
        }
        var c = __zy_pct_parse(fmt, i);
        // `*` takes the width / precision from the values.
        if (c.star_w) {
            if (keyed or k >= n) return __zy_raise(__ZY_TYPE_ERROR, "not enough arguments for format string");
            const wv = try args.int(k);
            k += 1;
            if (wv < 0) c.spec.@"align" = '<';
            c.spec.width = @intCast(if (wv < 0) -wv else wv);
        }
        if (c.star_p) {
            if (keyed or k >= n) return __zy_raise(__ZY_TYPE_ERROR, "not enough arguments for format string");
            c.spec.precision = @intCast(@max(try args.int(k), 0));
            k += 1;
        }
        if (c.conv == 0) return __zy_raise(__ZY_VALUE_ERROR, "incomplete format");
        i = c.end;
        if (key) |kk| {
            keyed = true;
            try __zy_pct_keyed(&w, c, map, kk, fmt);
            continue;
        }
        if (keyed or k >= n) return __zy_raise(__ZY_TYPE_ERROR, "not enough arguments for format string");
        try args.one(k, &w, c, fmt);
        k += 1;
    }
    if (k < n and !lenient and !keyed) return __zy_raise(__ZY_TYPE_ERROR, "not all arguments converted during string formatting");
    return __zy_str_dupe(w.bytes());
}

/// Whether one value that is no tuple subscripts (CPython's mapping check:
/// a dict, a list, bytes): then it may go unused (`'abc' % [1]`).
fn __zy_pct_lenient(x: anytype) bool {
    const T = @TypeOf(x);
    if (comptime T == ZyAny) return x == .dict or (x == .list and !x.seq().is_tuple) or x.bytesKind() != 0;
    if (comptime T == ZyBytes or T == ZyBytearray) return true;
    if (comptime @typeInfo(T) == .@"struct" and __zy_isDict(T)) return true;
    if (comptime @typeInfo(T) == .@"struct" and @hasField(T, "items") and @hasDecl(T, "append")) {
        if (comptime @hasField(T, "is_tuple")) return !x.is_tuple;
        return true;
    }
    return false;
}
/// The mapping a single value is for `%(key)` (void: it is none).
fn __zy_pct_mapOf(x: anytype) if (@TypeOf(x) == ZyAny or (@typeInfo(@TypeOf(x)) == .@"struct" and __zy_isDict(@TypeOf(x)))) @TypeOf(x) else void {
    const T = @TypeOf(x);
    if (comptime T == ZyAny or (@typeInfo(T) == .@"struct" and __zy_isDict(T))) return x;
    return {};
}

/// `fmt % (a, b)`: the items of a literal tuple.
fn __zy_pct_try(fmt: []const u8, args: anytype) __zy_RErr![]const u8 {
    return __zy_pct_core(fmt, __ZyPctTuple(@TypeOf(args)){ .t = args }, {}, false);
}
fn __zy_pct(fmt: []const u8, args: anytype) []const u8 {
    return __zy_pct_try(fmt, args) catch __zy_unhandled();
}
/// `fmt % x` with `x` one value of any type: a tuple gives its items, any
/// other value is the one argument (a dict also the mapping).
fn __zy_pct_val_try(fmt: []const u8, x: anytype) __zy_RErr![]const u8 {
    const T = @TypeOf(x);
    if (comptime T == ZyAny) {
        if (x == .tuple) return __zy_pct_core(fmt, __ZyPctSlice{ .xs = x.asTuple().slice() }, {}, false);
        if (x == .list and x.seq().is_tuple) return __zy_pct_core(fmt, __ZyPctSlice{ .xs = x.seq().slice() }, {}, false);
        // An object of a class made at run time on `tuple` (a namedtuple
        // whose fields are known only then): its items, as a tuple's.
        if (x == .obj) if (__zy_rt_obj_of(x)) |o| if (o.value == .tuple or (o.value == .list and o.value.seq().is_tuple))
            return __zy_pct_val_try(fmt, o.value);
    } else if (comptime @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) {
        return __zy_pct_try(fmt, x);
    } else if (comptime @typeInfo(T) == .@"struct" and @hasField(T, "is_tuple") and @hasDecl(T, "ElemT")) {
        // A variable-length tuple (`*args`).
        if (x.is_tuple) {
            if (comptime T.ElemT == ZyAny) return __zy_pct_core(fmt, __ZyPctSlice{ .xs = x.items.items }, {}, false);
            const tmp = __zy_heap.alloc(ZyAny, x.items.items.len) catch @panic("MemoryError");
            defer __zy_heap.free(tmp);
            for (x.items.items, 0..) |e, j| tmp[j] = ZyAny.from(e);
            return __zy_pct_core(fmt, __ZyPctSlice{ .xs = tmp }, {}, false);
        }
    }
    return __zy_pct_core(fmt, __ZyPctTuple(struct { T }){ .t = .{x} }, __zy_pct_mapOf(x), __zy_pct_lenient(x));
}
fn __zy_pct_val(fmt: []const u8, x: anytype) []const u8 {
    return __zy_pct_val_try(fmt, x) catch __zy_unhandled();
}

// ---- ficheros ----
// `open(ruta, modo)` sobre la libc: el objeto guarda el FILE* y sus
// métodos son los de Python. La única diferencia: un fallo al abrir
// aborta con el mensaje de error en vez de lanzar `FileNotFoundError`,
// porque el runtime de los builtins no puede propagar excepciones.
const __zy_c_fwrite = @extern(*const fn ([*]const u8, usize, usize, ?*anyopaque) callconv(.c) usize, .{ .name = "fwrite" });
const __zy_c_fflush = @extern(*const fn (?*anyopaque) callconv(.c) c_int, .{ .name = "fflush" });
/// `f.fileno()`: the file's descriptor.
fn __zy_file_fileno(f: __ZyFile) ZyInt {
    if (f.fd >= 0) return ZyInt.fromI64(f.fd);
    if (f.h != null) return ZyInt.fromI64(__zy_c_fileno(f.h));
    return ZyInt.fromI64(-1);
}
/// `f.isatty()`: whether the file is a terminal.
fn __zy_file_isatty(f: __ZyFile) bool {
    return __zy_os_isatty(__zy_file_fileno(f).toI64());
}
fn __zy_fileb_isatty(f: __ZyFileB) bool {
    return __zy_os_isatty(__zy_fileb_fileno(f).toI64());
}
fn __zy_fileb_fileno(f: __ZyFileB) ZyInt {
    return __zy_file_fileno(f.f);
}
const __zy_c_fgetc = @extern(*const fn (?*anyopaque) callconv(.c) c_int, .{ .name = "fgetc" });
const __zy_c_ferror = @extern(*const fn (?*anyopaque) callconv(.c) c_int, .{ .name = "ferror" });
const __zy_c_ungetc = @extern(*const fn (c_int, ?*anyopaque) callconv(.c) c_int, .{ .name = "ungetc" });

/// Un archivo abierto (`FILE*` de C), o `sys.stdout`/`sys.stderr` (`fd`
/// 1 o 2), que escriben por el mismo camino que `print` para que las
/// salidas no se desordenen.
const __ZyFile = struct {
    h: ?*anyopaque = null,
    fd: i32 = -1,
    /// Python's name for its type (`type(f)`, messages).
    pub const __zy_typename = "<class '_io.TextIOWrapper'>";
    /// Its methods by name, for a method taken as a value
    /// (`self._readline = f.readline`).
    pub const __zy_dyncall = __zy_file_dyncall;
    /// What `hasattr(f, ...)` sees.
    pub const __zy_method_names = [_][]const u8{ "read", "readline", "readlines", "write", "writelines", "flush", "close", "fileno", "isatty", "seek", "tell", "__enter__", "__exit__", "__iter__", "__next__" };
    /// `next(f)`: its next line; none left, null (StopIteration).
    pub fn next(f: *__ZyFile) __zy_RErr!?[]const u8 {
        const l = try __zy_file_readline_try(f.*);
        return if (l.len == 0) null else l;
    }
    /// `for line in f` on one held in a dynamic value: its lines.
    pub fn __zy_iter_p(f: *__ZyFile) []const ZyAny {
        const ls = __zy_file_readlines_try(f.*) catch __zy_unhandled();
        var out = ZyList(ZyAny).init();
        for (ls.slice()) |l| out.append(ZyAny.from(l));
        return out.slice();
    }
};
fn __zy_file_dyncall(p: *anyopaque, name: []const u8, args: ZyAny, _: ZyAny) __zy_RErr!ZyAny {
    const f: *__ZyFile = @ptrCast(@alignCast(p));
    const a = args.iterSlice();
    const eq = std.mem.eql;
    if (eq(u8, name, "readline") and a.len == 0) return ZyAny.from(try __zy_file_readline_try(f.*));
    if (eq(u8, name, "readlines") and a.len == 0) return ZyAny.from(try __zy_file_readlines_try(f.*));
    if (eq(u8, name, "read") and a.len == 0) return ZyAny.from(try __zy_file_read_try(f.*));
    if (eq(u8, name, "read") and a.len == 1) return ZyAny.from(try __zy_file_read_n_try(f.*, if (a[0] == .none) -1 else a[0].asI64()));
    if (eq(u8, name, "write") and a.len == 1 and a[0] == .str) return ZyAny.from(try __zy_file_write_try(f.*, a[0].str));
    if (eq(u8, name, "flush") and a.len == 0) {
        __zy_file_flush(f.*);
        return ZyAny.fromNone();
    }
    if (eq(u8, name, "fileno") and a.len == 0) return ZyAny.from(ZyInt.fromI64(if (f.fd >= 0) f.fd else __zy_c_fileno(f.h)));
    if ((eq(u8, name, "close") and a.len == 0) or eq(u8, name, "__exit__")) {
        __zy_file_close(f.*);
        return ZyAny.fromNone();
    }
    if (eq(u8, name, "readline") and a.len == 1) return ZyAny.from(try __zy_file_readline_n_try(f.*, a[0]));
    if (eq(u8, name, "writelines") and a.len == 1) {
        try __zy_file_writelines_try(f.*, a[0]);
        return ZyAny.fromNone();
    }
    if (eq(u8, name, "seek") and (a.len == 1 or a.len == 2)) return ZyAny.from(try __zy_file_seek_try(f.*, a[0].asI64(), if (a.len > 1) a[1].asI64() else 0));
    if (eq(u8, name, "tell") and a.len == 0) return ZyAny.from(__zy_file_tell(f.*));
    if (eq(u8, name, "truncate") and a.len <= 1) return ZyAny.from(try __zy_file_truncate_try(f.*, if (a.len == 1) a[0] else ZyAny.fromNone()));
    if (eq(u8, name, "isatty") and a.len == 0) return ZyAny.from(__zy_file_isatty(f.*));
    if (eq(u8, name, "__enter__") or eq(u8, name, "__iter__")) return .{ .obj = __ZyObj.of(f) };
    // `__next__`: the next line, StopIteration at the end.
    if (eq(u8, name, "__next__") and a.len == 0) {
        const line = try __zy_file_readline_try(f.*);
        if (line.len == 0) return __zy_raise(__ZY_STOP_ITERATION, "");
        return ZyAny.from(line);
    }
    return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'TextIOWrapper' object has no attribute '{s}'", .{name}) catch "AttributeError");
}
fn __zy_file_has_method(name: []const u8) bool {
    for ([_][]const u8{ "readline", "readlines", "read", "write", "flush", "close", "fileno" }) |m| if (std.mem.eql(u8, m, name)) return true;
    return false;
}
fn __zy_sys_stdout() __ZyFile { return .{ .fd = 1 }; }
fn __zy_sys_stderr() __ZyFile { return .{ .fd = 2 }; }

