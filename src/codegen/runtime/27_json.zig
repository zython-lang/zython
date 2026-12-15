// ---- runtime/27_json.zig ----
// ---- json ----
// `loads` produce exactamente las estructuras dinámicas de arriba, que es
// para lo que existen: un documento JSON es heterogéneo por definición, y
// decidir el tipo al construir —en vez de convertir después— es lo que
// permite que `d["tags"].append(x)` mute la lista de dentro.
const __ZyJson = struct {
    src: []const u8,
    i: usize = 0,

    fn ws(self: *@This()) void {
        while (self.i < self.src.len) : (self.i += 1) {
            switch (self.src[self.i]) {
                ' ', '\t', '\n', '\r' => {},
                else => return,
            }
        }
    }
    /// `json.JSONDecodeError(reason)` at the current position, with the
    /// message and the `msg`/`pos`/`lineno`/`colno` of CPython.
    fn failAt(self: *@This(), reason: []const u8, at: usize) __zy_RErr {
        var line: usize = 1;
        var col: usize = 1;
        for (self.src[0..@min(at, self.src.len)]) |ch| {
            if (ch == '\n') {
                line += 1;
                col = 1;
            } else col += 1;
        }
        const full = std.fmt.allocPrint(__zy_str_alloc(), "{s}: line {d} column {d} (char {d})", .{ reason, line, col, at }) catch reason;
        return __zy_raise(__ZY_JSON_DECODE_ERROR, full);
    }
    fn fail(self: *@This(), reason: []const u8) __zy_RErr {
        return self.failAt(reason, self.i);
    }
    fn value(self: *@This()) __zy_RErr!ZyAny {
        self.ws();
        if (self.i >= self.src.len) return self.fail("Expecting value");
        return switch (self.src[self.i]) {
            '{' => try self.object(),
            '[' => try self.array(),
            '"' => .{ .str = try self.string() },
            't' => try self.lit("true", .{ .boolean = true }),
            'f' => try self.lit("false", .{ .boolean = false }),
            'n' => try self.lit("null", .{ .none = {} }),
            else => try self.number(),
        };
    }
    fn lit(self: *@This(), text: []const u8, v: ZyAny) __zy_RErr!ZyAny {
        if (self.i + text.len > self.src.len or
            !std.mem.eql(u8, self.src[self.i .. self.i + text.len], text)) return self.fail("Expecting value");
        self.i += text.len;
        return v;
    }
    fn object(self: *@This()) __zy_RErr!ZyAny {
        self.i += 1;
        var d = ZyDict(ZyAny, ZyAny).init();
        self.ws();
        if (self.i < self.src.len and self.src[self.i] == '}') { self.i += 1; return ZyAny.from(d); }
        while (true) {
            self.ws();
            if (self.i >= self.src.len or self.src[self.i] != '"') return self.fail("Expecting property name enclosed in double quotes");
            const k = try self.string();
            self.ws();
            if (self.i >= self.src.len or self.src[self.i] != ':') return self.fail("Expecting ':' delimiter");
            self.i += 1;
            d.put(ZyAny{ .str = k }, try self.value());
            self.ws();
            if (self.i >= self.src.len) return self.fail("Expecting ',' delimiter");
            if (self.src[self.i] == ',') {
                const comma = self.i;
                self.i += 1;
                self.ws();
                if (self.i < self.src.len and self.src[self.i] == '}') return self.failAt("Illegal trailing comma before end of object", comma);
                continue;
            }
            if (self.src[self.i] == '}') { self.i += 1; break; }
            return self.fail("Expecting ',' delimiter");
        }
        return ZyAny.from(d);
    }
    fn array(self: *@This()) __zy_RErr!ZyAny {
        self.i += 1;
        var xs = ZyList(ZyAny).init();
        self.ws();
        if (self.i < self.src.len and self.src[self.i] == ']') { self.i += 1; return ZyAny.from(xs); }
        while (true) {
            xs.append(try self.value());
            self.ws();
            if (self.i >= self.src.len) return self.fail("Expecting ',' delimiter");
            if (self.src[self.i] == ',') {
                const comma = self.i;
                self.i += 1;
                self.ws();
                if (self.i < self.src.len and self.src[self.i] == ']') return self.failAt("Illegal trailing comma before end of array", comma);
                continue;
            }
            if (self.src[self.i] == ']') { self.i += 1; break; }
            return self.fail("Expecting ',' delimiter");
        }
        return ZyAny.from(xs);
    }
    fn string(self: *@This()) __zy_RErr![]const u8 {
        const s = self.src;
        const start = self.i;
        self.i += 1; // opening quote
        const content_start = self.i;
        // Fast path: scan unescaped strings directly with zero intermediate ArrayList.
        var j = content_start;
        while (j < s.len) : (j += 1) {
            const c = s[j];
            if (c == '"') {
                self.i = j + 1;
                if (j == content_start) return "";
                return __zy_str_dupe(s[content_start..j]);
            }
            if (c == '\\') break;
            if (c < 0x20) {
                self.i = j;
                return self.fail("Invalid control character at");
            }
        }
        if (j >= s.len) {
            self.i = j;
            return self.failAt("Unterminated string starting at", start);
        }
        // Slow path: string contains escape sequences. Build in atomic string
        // allocator (zero GC-scanned leaks, bulk chunk copies between escapes).
        const sa = __zy_str_alloc();
        var out = std.ArrayList(u8).empty;
        errdefer out.deinit(sa);
        var chunk_start = content_start;
        self.i = j;
        while (self.i < s.len) {
            const c = s[self.i];
            if (c == '"') {
                if (self.i > chunk_start) out.appendSlice(sa, s[chunk_start..self.i]) catch @panic("MemoryError");
                self.i += 1;
                return out.items;
            }
            if (c == '\\') {
                if (self.i > chunk_start) out.appendSlice(sa, s[chunk_start..self.i]) catch @panic("MemoryError");
                self.i += 1;
                if (self.i >= s.len) return self.failAt("Unterminated string starting at", start);
                const e = s[self.i];
                self.i += 1;
                const dec: u8 = switch (e) {
                    'n' => '\n', 't' => '\t', 'r' => '\r',
                    'b' => 8, 'f' => 12,
                    '"' => '"', '\\' => '\\', '/' => '/',
                    'u' => {
                        if (self.i + 4 > s.len) return self.fail("Invalid \\uXXXX escape");
                        var cp = std.fmt.parseInt(u21, s[self.i .. self.i + 4], 16) catch return self.fail("Invalid \\uXXXX escape");
                        self.i += 4;
                        if (cp >= 0xD800 and cp <= 0xDBFF and self.i + 6 <= s.len and
                            s[self.i] == '\\' and s[self.i + 1] == 'u')
                        {
                            if (std.fmt.parseInt(u21, s[self.i + 2 .. self.i + 6], 16)) |lo| {
                                if (lo >= 0xDC00 and lo <= 0xDFFF) {
                                    cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                                    self.i += 6;
                                }
                            } else |_| {}
                        }
                        var ub: [4]u8 = undefined;
                        const n = if (cp >= 0xD800 and cp <= 0xDFFF) blk: {
                            ub[0] = @intCast(0xE0 | (cp >> 12));
                            ub[1] = @intCast(0x80 | ((cp >> 6) & 0x3F));
                            ub[2] = @intCast(0x80 | (cp & 0x3F));
                            break :blk @as(usize, 3);
                        } else std.unicode.utf8Encode(cp, &ub) catch return self.fail("Invalid \\uXXXX escape");
                        out.appendSlice(sa, ub[0..n]) catch @panic("MemoryError");
                        chunk_start = self.i;
                        continue;
                    },
                    else => return self.failAt("Invalid \\escape", self.i - 2),
                };
                out.append(sa, dec) catch @panic("MemoryError");
                chunk_start = self.i;
                continue;
            }
            if (c < 0x20) return self.fail("Invalid control character at");
            self.i += 1;
        }
        return self.failAt("Unterminated string starting at", start);
    }
    /// A JSON number, as CPython's scanner reads it: `-?(0|[1-9][0-9]*)`,
    /// then `.digits` and `e[+-]digits` when they are complete (what is left
    /// is the next token's: `01` is `0` and extra data). `NaN`, `Infinity`
    /// and `-Infinity` too.
    fn number(self: *@This()) __zy_RErr!ZyAny {
        const s = self.src;
        const start = self.i;
        const digit = std.ascii.isDigit;
        if (start < s.len) {
            const c0 = s[start];
            if (c0 == 'N' and std.mem.startsWith(u8, s[start..], "NaN")) {
                self.i += 3;
                return .{ .float = std.math.nan(f64) };
            }
            if (c0 == 'I' and std.mem.startsWith(u8, s[start..], "Infinity")) {
                self.i += 8;
                return .{ .float = std.math.inf(f64) };
            }
            if (c0 == '-' and start + 1 < s.len and s[start + 1] == 'I' and std.mem.startsWith(u8, s[start..], "-Infinity")) {
                self.i += 9;
                return .{ .float = -std.math.inf(f64) };
            }
        }
        var j = start;
        var neg = false;
        if (j < s.len and s[j] == '-') {
            neg = true;
            j += 1;
        }
        if (j >= s.len or !digit(s[j])) return self.failAt("Expecting value", start);
        const dstart = j;
        var acc: u64 = 0;
        if (s[j] == '0') {
            j += 1;
        } else {
            while (j < s.len and digit(s[j])) : (j += 1) {
                if (j - dstart < 18) acc = acc * 10 + (s[j] - '0');
            }
        }
        const ndig = j - dstart;
        var is_float = false;
        if (j + 1 < s.len and s[j] == '.' and digit(s[j + 1])) {
            j += 2;
            while (j < s.len and digit(s[j])) j += 1;
            is_float = true;
        }
        if (j < s.len and (s[j] == 'e' or s[j] == 'E')) {
            var k = j + 1;
            if (k < s.len and (s[k] == '+' or s[k] == '-')) k += 1;
            if (k < s.len and digit(s[k])) {
                while (k < s.len and digit(s[k])) k += 1;
                j = k;
                is_float = true;
            }
        }
        self.i = j;
        if (is_float) {
            return .{ .float = std.fmt.parseFloat(f64, s[start..j]) catch return self.failAt("Expecting value", start) };
        }
        if (ndig <= 18) {
            const v: i64 = if (neg) -@as(i64, @intCast(acc)) else @as(i64, @intCast(acc));
            return .{ .int = ZyInt.fromI64(v) };
        }
        return .{ .int = __zy_int(s[start..j]) };
    }
};

/// What `json.loads` reads: a str as it is; bytes or a bytearray decoded in
/// the encoding their first bytes give (CPython's `detect_encoding`); any
/// other value, TypeError.
fn __zy_json_text(x: anytype) __zy_RErr![]const u8 {
    const T = @TypeOf(x);
    if (comptime isStringType(T)) return x;
    if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) return __zy_json_text(x.*);
    if (comptime T == ZyBytes) return __zy_json_decode_bytes(x.data);
    if (comptime T == ZyBytearray) return __zy_json_decode_bytes(x.items.items);
    if (comptime T == ZyAny) {
        if (x == .str) return x.str;
        if (x.isBytesLike()) return __zy_json_decode_bytes(__zy_b_view(x));
        return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "the JSON object must be str, bytes or bytearray, not {s}", .{__zy_type_repr_name(__zy_dyn_typename(x))}) catch "TypeError");
    }
    return __zy_json_text(ZyAny.from(x));
}
fn __zy_json_decode_bytes(b: []const u8) __zy_RErr![]const u8 {
    const sw = std.mem.startsWith;
    const enc: []const u8 = if (sw(u8, b, "\x00\x00\xfe\xff") or sw(u8, b, "\xff\xfe\x00\x00"))
        "utf-32"
    else if (sw(u8, b, "\xfe\xff") or sw(u8, b, "\xff\xfe"))
        "utf-16"
    else if (sw(u8, b, "\xef\xbb\xbf"))
        "utf-8-sig"
    else if (b.len >= 4 and b[0] == 0)
        (if (b[1] != 0) "utf-16-be" else "utf-32-be")
    else if (b.len >= 4 and b[1] == 0)
        (if (b[2] != 0 or b[3] != 0) "utf-16-le" else "utf-32-le")
    else if (b.len == 2 and b[0] == 0)
        "utf-16-be"
    else if (b.len == 2 and b[1] == 0)
        "utf-16-le"
    else
        "utf-8";
    return __zy_b_decode_try(b, enc, "surrogatepass");
}

fn __zy_json_loads_try(text0: anytype) __zy_RErr!ZyAny {
    const text = try __zy_json_text(text0);
    var p = __ZyJson{ .src = text };
    const v = try p.value();
    p.ws();
    if (p.i != text.len) return p.fail("Extra data");
    return v;
}
fn __zy_json_loads(text: anytype) ZyAny {
    return __zy_json_loads_try(text) catch __zy_unhandled();
}

fn __zy_json_load_try(f: __ZyFile) __zy_RErr!ZyAny {
    return __zy_json_loads_try(__zy_file_read(f));
}
fn __zy_json_load(f: __ZyFile) ZyAny {
    return __zy_json_load_try(f) catch __zy_unhandled();
}

/// Las opciones de `json.dumps` / `json.dump`.
const __ZyJsonOpt = struct {
    /// null: todo en una línea. Con sangría (0 incluido), una línea por
    /// elemento con `indent` delante por nivel.
    indent: ?[]const u8 = null,
    item_sep: []const u8 = ", ",
    key_sep: []const u8 = ": ",
    sort_keys: bool = false,
    ensure_ascii: bool = true,
    allow_nan: bool = true,
};
/// Las opciones a partir de los argumentos de Python (`indent` puede ser
/// un entero o un texto; `separators`, una tupla de dos textos).
fn __zy_json_opts(indent: anytype, separators: anytype, sort_keys: bool, ensure_ascii: bool, allow_nan: bool) __ZyJsonOpt {
    var o = __ZyJsonOpt{ .sort_keys = sort_keys, .ensure_ascii = ensure_ascii, .allow_nan = allow_nan };
    __zy_json_indent(&o, indent);
    __zy_json_seps(&o, separators);
    return o;
}
/// `indent`: None, an int, a str, as written or held in a variable (an
/// optional, a dynamic value).
fn __zy_json_indent(o: *__ZyJsonOpt, indent: anytype) void {
    const I = @TypeOf(indent);
    if (comptime I == @TypeOf(null) or I == void) return;
    if (comptime @typeInfo(I) == .optional) {
        if (indent) |v| __zy_json_indent(o, v);
        return;
    }
    if (comptime I == ZyAny) {
        switch (indent) {
            .none => return,
            .str => |t| __zy_json_indent(o, t),
            else => __zy_json_indent(o, indent.asZyInt()),
        }
        return;
    }
    if (comptime isStringType(I)) {
        o.indent = indent;
    } else {
        const n: i64 = if (I == ZyInt) indent.small() else @intCast(indent);
        const sp = __zy_str_alloc().alloc(u8, @intCast(@max(n, 0))) catch @panic("MemoryError");
        @memset(sp, ' ');
        o.indent = sp;
    }
    o.item_sep = ",";
}
/// `separators`: None, or the two texts `(item, key)`.
fn __zy_json_seps(o: *__ZyJsonOpt, separators: anytype) void {
    const S = @TypeOf(separators);
    if (comptime S == @TypeOf(null) or S == void) return;
    if (comptime @typeInfo(S) == .optional) {
        if (separators) |v| __zy_json_seps(o, v);
        return;
    }
    if (comptime S == ZyAny) {
        if (separators == .none) return;
        const xs = separators.iterSlice();
        o.item_sep = xs[0].str;
        o.key_sep = xs[1].str;
        return;
    }
    o.item_sep = separators[0];
    o.key_sep = separators[1];
}
fn __zy_json_fail(comptime what: []const u8) __zy_RErr {
    return __zy_raise(__ZY_TYPE_ERROR, "Object of type " ++ what ++ " is not JSON serializable");
}
fn __zy_json_float(w: *__ZyBuf, x: f64, o: __ZyJsonOpt) __zy_RErr!void {
    if (std.math.isNan(x) or std.math.isInf(x)) {
        if (!o.allow_nan) return __zy_raise(__ZY_VALUE_ERROR, "Out of range float values are not JSON compliant");
        w.writeAll(if (std.math.isNan(x)) "NaN" else if (x > 0) "Infinity" else "-Infinity");
        return;
    }
    __zy_print_float(w, x);
}
/// `dumps` acepta **cualquier** valor, no solo uno dinámico: una lista o un
/// dict con tipos concretos se serializa igual, que es lo que un programa
/// escribe la mayoría de las veces.
fn __zy_json_write(w: *__ZyBuf, v: anytype, o: __ZyJsonOpt, level: usize) __zy_RErr!void {
    const T = @TypeOf(v);
    if (T == ZyAny) {
        switch (v.builtinValue()) {
            .none => w.writeAll("null"),
            .boolean => |b| w.writeAll(if (b) "true" else "false"),
            .int => |x| x.format(w),
            .float => |x| try __zy_json_float(w, x, o),
            .str => |x| __zy_json_str(w, x, o.ensure_ascii),
            .list => |p| try __zy_json_write(w, @as(*ZyList(ZyAny), @ptrCast(@alignCast(p))).*, o, level),
            .dict => |p| try __zy_json_write(w, @as(*ZyDict(ZyAny, ZyAny), @ptrCast(@alignCast(p))).*, o, level),
            .set => return __zy_json_fail("set"),
            .tuple => |p| try __zy_json_write(w, @as(*ZyList(ZyAny), @ptrCast(@alignCast(p))).*, o, level),
            .obj => |ob| return __zy_raise(__ZY_TYPE_ERROR, __zy_str_dupe(std.fmt.allocPrint(__zy_str_alloc(), "Object of type {s} is not JSON serializable", .{ob.vt.mro[0]}) catch "not JSON serializable")),
        }
        return;
    }
    if (T == ZyInt) return v.format(w);
    if (comptime isStringType(T)) return __zy_json_str(w, v, o.ensure_ascii);
    if (T == bool) return w.writeAll(if (v) "true" else "false");
    if (comptime @typeInfo(T) == .optional) {
        if (v) |inner| try __zy_json_write(w, inner, o, level) else w.writeAll("null");
        return;
    }
    if (comptime @typeInfo(T) == .null or T == void) return w.writeAll("null");
    if (comptime @typeInfo(T) == .float or @typeInfo(T) == .comptime_float) return __zy_json_float(w, v, o);
    if (comptime @typeInfo(T) == .int or @typeInfo(T) == .comptime_int) return w.print("{d}", .{v});
    if (comptime @typeInfo(T) == .@"struct" and __zy_isDict(T)) {
        w.writeByte('{');
        if (!o.sort_keys) {
            var k: usize = 0;
            var dit = v.iter();
            while (dit.next()) |e| {
                if (k > 0) w.writeAll(o.item_sep);
                __zy_json_nl(w, o, level + 1);
                try __zy_json_key(w, e.key, o);
                w.writeAll(o.key_sep);
                try __zy_json_write(w, e.value, o, level + 1);
                k += 1;
            }
            if (k > 0) __zy_json_nl(w, o, level);
            w.writeByte('}');
            return;
        }
        var entries = std.ArrayList(usize).empty;
        defer entries.deinit(__zy_coll_alloc());
        for (v.items.items, 0..) |e, i| if (e.used) entries.append(__zy_coll_alloc(), i) catch @panic("MemoryError");
        const Ctx = struct {
            items: @TypeOf(v.items.items),
            fn lt(c: @This(), x: usize, y: usize) bool {
                return __zy_lt(c.items[x].key, c.items[y].key);
            }
        };
        std.mem.sort(usize, entries.items, Ctx{ .items = v.items.items }, Ctx.lt);
        for (entries.items, 0..) |ix, k| {
            const e = v.items.items[ix];
            if (k > 0) w.writeAll(o.item_sep);
            __zy_json_nl(w, o, level + 1);
            try __zy_json_key(w, e.key, o);
            w.writeAll(o.key_sep);
            try __zy_json_write(w, e.value, o, level + 1);
        }
        if (entries.items.len > 0) __zy_json_nl(w, o, level);
        w.writeByte('}');
        return;
    }
    if (comptime @typeInfo(T) == .@"struct" and __zy_isSet(T)) return __zy_json_fail(if (@hasField(T, "frozen")) "set" else "set");
    if (comptime @typeInfo(T) == .@"struct" and __zy_isList(T)) {
        w.writeAll("[");
        for (v.items.items, 0..) |e, i| {
            if (i > 0) w.writeAll(o.item_sep);
            __zy_json_nl(w, o, level + 1);
            try __zy_json_write(w, e, o, level + 1);
        }
        if (v.items.items.len > 0) __zy_json_nl(w, o, level);
        w.writeAll("]");
        return;
    }
    if (comptime __zy_isTupleStruct(T)) {
        w.writeAll("[");
        const fields = @typeInfo(T).@"struct".fields;
        inline for (fields, 0..) |f, i| {
            if (i > 0) w.writeAll(o.item_sep);
            __zy_json_nl(w, o, level + 1);
            try __zy_json_write(w, @field(v, f.name), o, level + 1);
        }
        if (fields.len > 0) __zy_json_nl(w, o, level);
        w.writeAll("]");
        return;
    }
    if (T == ZyBytes or T == ZyBytearray) return __zy_json_fail(if (T == ZyBytes) "bytes" else "bytearray");
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "Object of type {s} is not JSON serializable", .{__zy_json_type_name(T)}) catch "Object is not JSON serializable");
}
fn __zy_json_type_name(comptime T: type) []const u8 {
    if (@typeInfo(T) == .pointer) return __zy_json_type_name(@typeInfo(T).pointer.child);
    if (@typeInfo(T) == .@"struct" or @typeInfo(T) == .@"union" or @typeInfo(T) == .@"enum") {
        if (@hasDecl(T, "__zy_pyname")) {
            const n = T.__zy_pyname;
            if (@TypeOf(n) == []const u8 or (@typeInfo(@TypeOf(n)) == .pointer and @typeInfo(@typeInfo(@TypeOf(n)).pointer.child) == .array)) return n;
        }
    }
    return "object";
}

fn __zy_json_nl(w: *__ZyBuf, o: __ZyJsonOpt, level: usize) void {
    const ind = o.indent orelse return;
    w.writeAll("\n");
    var i: usize = 0;
    while (i < level) : (i += 1) w.writeAll(ind);
}

/// Una clave de JSON es siempre un string, aunque en el dict sea otra cosa
/// (`1` → `"1"`, `True` → `"true"`, `None` → `"null"`).
fn __zy_json_key(w: *__ZyBuf, k: anytype, o: __ZyJsonOpt) __zy_RErr!void {
    const T = @TypeOf(k);
    if (comptime isStringType(T)) return __zy_json_str(w, k, o.ensure_ascii);
    if (T == bool) return __zy_json_str(w, if (k) "true" else "false", false);
    if (T == ZyAny) {
        // (A subclass of `str`, `int` or `float`: as its value.)
        const kv = k.builtinValue();
        switch (kv) {
            .str => |x| return __zy_json_str(w, x, o.ensure_ascii),
            .none => return __zy_json_str(w, "null", false),
            .boolean => |b| return __zy_json_str(w, if (b) "true" else "false", false),
            .int, .float => return __zy_json_str(w, __zy_str(kv), false),
            else => return __zy_raise(__ZY_TYPE_ERROR, "keys must be str, int, float, bool or None, not tuple"),
        }
    }
    if (T == ZyInt or comptime @typeInfo(T) == .int or @typeInfo(T) == .float) return __zy_json_str(w, __zy_str(k), false);
    if (comptime @typeInfo(T) == .optional) {
        if (k) |x| return __zy_json_key(w, x, o);
        return __zy_json_str(w, "null", false);
    }
    return __zy_raise(__ZY_TYPE_ERROR, "keys must be str, int, float, bool or None, not tuple");
}

fn __zy_json_str(w: *__ZyBuf, v: []const u8, ascii: bool) void {
    w.writeByte('"');
    var i: usize = 0;
    var run_start: usize = 0;
    while (i < v.len) {
        const c = v[i];
        const safe = c >= 0x20 and c != '"' and c != '\\' and (!ascii or c < 0x80);
        if (safe) {
            i += 1;
            continue;
        }
        if (i > run_start) w.writeAll(v[run_start..i]);
        if (c >= 0x80 and ascii) {
            const d = __zy_cp_at(v, i);
            if (d.cp >= 0x10000) {
                const x = d.cp - 0x10000;
                w.print("\\u{x:0>4}\\u{x:0>4}", .{ 0xD800 + (x >> 10), 0xDC00 + (x & 0x3FF) });
            } else w.print("\\u{x:0>4}", .{d.cp});
            i += d.size;
            run_start = i;
            continue;
        }
        switch (c) {
            '"' => w.writeAll("\\\""),
            '\\' => w.writeAll("\\\\"),
            '\n' => w.writeAll("\\n"),
            '\r' => w.writeAll("\\r"),
            '\t' => w.writeAll("\\t"),
            8 => w.writeAll("\\b"),
            12 => w.writeAll("\\f"),
            else => w.print("\\u{x:0>4}", .{c}),
        }
        i += 1;
        run_start = i;
    }
    if (i > run_start) w.writeAll(v[run_start..i]);
    w.writeByte('"');
}

fn __zy_json_dumps_try(v: anytype, indent: anytype, separators: anytype, sort_keys: bool, ensure_ascii: bool, allow_nan: bool) __zy_RErr![]const u8 {
    var w = __ZyBuf{};
    try __zy_json_write(&w, v, __zy_json_opts(indent, separators, sort_keys, ensure_ascii, allow_nan), 0);
    if (w.heap.items.len > 0) return w.heap.items;
    return __zy_str_dupe(w.data[0..w.len]);
}
fn __zy_json_dumps(v: anytype, indent: anytype, separators: anytype, sort_keys: bool, ensure_ascii: bool, allow_nan: bool) []const u8 {
    return __zy_json_dumps_try(v, indent, separators, sort_keys, ensure_ascii, allow_nan) catch __zy_unhandled();
}


/// `e.msg` / `e.pos` / `e.lineno` / `e.colno` of a JSONDecodeError: read
/// back from its message, "reason: line L column C (char P)".
fn __zy_excval_json_part(e: __ZyExcVal, k: usize) ZyAny {
    const m = e.msg;
    const cut = std.mem.lastIndexOf(u8, m, ": line ") orelse return ZyAny.fromNone();
    if (k == 1) return .{ .str = m[0..cut] };
    var nums: [3]i64 = .{ 0, 0, 0 };
    var n: usize = 0;
    var i: usize = cut;
    while (i < m.len and n < 3) : (i += 1) {
        if (std.ascii.isDigit(m[i])) {
            var v: i64 = 0;
            while (i < m.len and std.ascii.isDigit(m[i])) : (i += 1) v = v * 10 + (m[i] - '0');
            nums[n] = v;
            n += 1;
        }
    }
    // pos is the char offset; lineno and colno come first in the text.
    const v: i64 = switch (k) {
        2 => nums[2],
        3 => nums[0],
        else => nums[1],
    };
    return ZyAny.from(ZyInt.fromI64(v));
}
/// SyntaxError(msg, (filename, lineno, offset, text, end_lineno, end_offset)):
/// the part `k` (0 msg, 1 filename ...), or null for another exception.
fn __zy_excval_syn(e: __ZyExcVal, k: usize) ?ZyAny {
    if (!__zy_exc_isa(e.type_id, __ZY_SYNTAX_ERROR)) return null;
    const a = e.args_v orelse return if (k == 0 and e.msg.len > 0) ZyAny{ .str = e.msg } else ZyAny.fromNone();
    const xs = a.iterSlice();
    if (k == 0) return if (xs.len > 0) xs[0] else ZyAny.fromNone();
    if (xs.len < 2 or xs[1] != .tuple) return ZyAny.fromNone();
    const d = xs[1].iterSlice();
    return if (k - 1 < d.len) d[k - 1] else ZyAny.fromNone();
}
fn __zy_excval_offset(e: __ZyExcVal) ZyAny { return __zy_excval_own(e, "offset") orelse __zy_excval_syn(e, 3) orelse ZyAny.fromNone(); }
fn __zy_excval_text(e: __ZyExcVal) ZyAny { return __zy_excval_own(e, "text") orelse __zy_excval_syn(e, 4) orelse ZyAny.fromNone(); }
fn __zy_excval_end_lineno(e: __ZyExcVal) ZyAny { return __zy_excval_own(e, "end_lineno") orelse __zy_excval_syn(e, 5) orelse ZyAny.fromNone(); }
fn __zy_excval_end_offset(e: __ZyExcVal) ZyAny { return __zy_excval_own(e, "end_offset") orelse __zy_excval_syn(e, 6) orelse ZyAny.fromNone(); }
fn __zy_excval_json_msg(e: __ZyExcVal) ZyAny { return __zy_excval_own(e, "msg") orelse __zy_excval_syn(e, 0) orelse __zy_excval_json_part(e, 1); }
fn __zy_excval_json_pos(e: __ZyExcVal) ZyAny { return __zy_excval_own(e, "pos") orelse __zy_excval_json_part(e, 2); }
fn __zy_excval_json_lineno(e: __ZyExcVal) ZyAny { return __zy_excval_own(e, "lineno") orelse __zy_excval_syn(e, 2) orelse __zy_excval_json_part(e, 3); }
fn __zy_excval_json_colno(e: __ZyExcVal) ZyAny { return __zy_excval_own(e, "colno") orelse __zy_excval_json_part(e, 4); }
