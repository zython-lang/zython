// ---- runtime/08_bytes_methods.zig ----
/// El argumento de búsqueda de bytes: otro bytes o un entero (un byte).
fn __zy_b_needle(x: anytype, buf: *[1]u8) []const u8 {
    const T = @TypeOf(x);
    if (T == ZyInt or comptime @typeInfo(T) == .int or @typeInfo(T) == .comptime_int) {
        const v: i64 = if (T == ZyInt) x.small() else @intCast(x);
        if (v < 0 or v > 255) {
            __zy_raise(__ZY_VALUE_ERROR, "byte must be in range(0, 256)") catch {};
            __zy_unhandled();
        }
        buf[0] = @intCast(v);
        return buf[0..1];
    }
    // A dynamic value holding an int (a byte, `key in self.safe`).
    if (T == ZyAny) if (x == .int or x == .boolean) return __zy_b_needle(x.asZyInt(), buf);
    return __zy_b_view(x);
}
/// Los bytes de un valor bytes-like.
/// An argument of bytes or None (`b.strip(None)`): its bytes, or null.
/// The `bytes` a dynamic value holds, or null.
fn __zy_any_bytes(x0: ZyAny) ?ZyBytes {
    // (A subclass of `bytes`: its value.)
    const x = x0.builtinValue();
    if (x == .obj and x.obj.vt == __zy_obj_vt(ZyBytes)) return @as(*ZyBytes, @ptrCast(@alignCast(x.obj.ptr))).*;
    return null;
}
fn __zy_b_optview(x: anytype) ?[]const u8 {
    const T = @TypeOf(x);
    if (comptime T == @TypeOf(null)) return null;
    if (comptime @typeInfo(T) == .optional) return if (x) |v| __zy_b_view(v) else null;
    if (comptime T == ZyAny) if (x == .none) return null;
    return __zy_b_view(x);
}
fn __zy_b_view(x: anytype) []const u8 {
    const T = @TypeOf(x);
    if (T == ZyBytes) return x.data;
    if (T == ZyBytearray) return x.items.items;
    if (T == *ZyBytearray or T == *const ZyBytearray) return x.items.items;
    if (comptime isStringType(T)) return x;
    if (T == ZyAny) {
        // (A subclass of `bytes` or `bytearray`: its value.)
        const v = x.builtinValue();
        if (v == .obj) {
            if (v.obj.vt == __zy_obj_vt(ZyBytes)) return @as(*ZyBytes, @ptrCast(@alignCast(v.obj.ptr))).data;
            if (v.obj.vt == __zy_obj_vt(ZyBytearray)) return @as(*ZyBytearray, @ptrCast(@alignCast(v.obj.ptr))).items.items;
        }
        __zy_raise(__ZY_TYPE_ERROR, "a bytes-like object is required") catch {};
        __zy_unhandled();
    }
    // A value of another type (a branch for bytes taken only when the value
    // is bytes when it runs: `x.translate(table)` with `x` of no fixed
    // type): Python's TypeError, when it runs.
    __zy_raise(__ZY_TYPE_ERROR, "a bytes-like object is required") catch {};
    __zy_unhandled();
}
fn __zy_b_find_x(s: []const u8, x: anytype, start: ?i64, end: ?i64) ZyInt {
    var b: [1]u8 = undefined;
    return ZyInt.fromI64(__zy_b_find_pos(s, __zy_b_needle(x, &b), start, end, false));
}
fn __zy_b_rfind_x(s: []const u8, x: anytype, start: ?i64, end: ?i64) ZyInt {
    var b: [1]u8 = undefined;
    return ZyInt.fromI64(__zy_b_find_pos(s, __zy_b_needle(x, &b), start, end, true));
}
fn __zy_b_index_x_try(s: []const u8, x: anytype, start: ?i64, end: ?i64) __zy_RErr!ZyInt {
    var b: [1]u8 = undefined;
    const p = __zy_b_find_pos(s, __zy_b_needle(x, &b), start, end, false);
    if (p < 0) return __zy_raise(__ZY_VALUE_ERROR, "subsection not found");
    return ZyInt.fromI64(p);
}
fn __zy_b_rindex_x_try(s: []const u8, x: anytype, start: ?i64, end: ?i64) __zy_RErr!ZyInt {
    var b: [1]u8 = undefined;
    const p = __zy_b_find_pos(s, __zy_b_needle(x, &b), start, end, true);
    if (p < 0) return __zy_raise(__ZY_VALUE_ERROR, "subsection not found");
    return ZyInt.fromI64(p);
}
fn __zy_b_index_x(s: []const u8, x: anytype, start: ?i64, end: ?i64) ZyInt {
    return __zy_b_index_x_try(s, x, start, end) catch __zy_unhandled();
}
fn __zy_b_rindex_x(s: []const u8, x: anytype, start: ?i64, end: ?i64) ZyInt {
    return __zy_b_rindex_x_try(s, x, start, end) catch __zy_unhandled();
}
fn __zy_b_count_any(s: []const u8, x: anytype, start: ?i64, end: ?i64) ZyInt {
    var b: [1]u8 = undefined;
    return __zy_b_count_x(s, __zy_b_needle(x, &b), start, end);
}
fn __zy_b_affix(s: []const u8, fix: anytype, start: ?i64, end: ?i64, comptime ends: bool) bool {
    const T = @TypeOf(fix);
    if (comptime @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) {
        inline for (fix) |x| if (__zy_b_affix(s, x, start, end, ends)) return true;
        return false;
    }
    const f = __zy_b_view(fix);
    const sp = __zy_b_adjust(s, start, end);
    if (sp.a > sp.n) return false;
    const p = if (sp.a > sp.b) s[0..0] else __zy_b_part(s, sp);
    return if (ends) std.mem.endsWith(u8, p, f) else std.mem.startsWith(u8, p, f);
}
fn __zy_b_replace_x(s: []const u8, old: []const u8, new: []const u8, count: i64) []const u8 {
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
            out.append(__zy_str_alloc(), s[i]) catch @panic("MemoryError");
            i += 1;
        }
        return out.toOwnedSlice(__zy_str_alloc()) catch out.items;
    }
    var i: usize = 0;
    while (count < 0 or done < count) {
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
fn __zy_b_ws(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == 0x0b or c == 0x0c;
}
fn __zy_b_split_x(s: []const u8, sep: ?[]const u8, maxsplit: i64) ZyList([]const u8) {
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
        while (i < s.len and __zy_b_ws(s[i])) i += 1;
        if (i >= s.len) break;
        if (maxsplit >= 0 and done >= maxsplit) {
            out.append(s[i..]);
            break;
        }
        const a = i;
        while (i < s.len and !__zy_b_ws(s[i])) i += 1;
        out.append(s[a..i]);
        done += 1;
    }
    return out;
}
fn __zy_b_rsplit_x(s: []const u8, sep: ?[]const u8, maxsplit: i64) ZyList([]const u8) {
    if (maxsplit < 0) return __zy_b_split_x(s, sep, -1);
    var parts = std.ArrayList([]const u8).empty;
    defer parts.deinit(__zy_coll_alloc());
    var done: i64 = 0;
    var j: usize = s.len;
    if (sep) |sp| {
        if (sp.len == 0) __zy_empty_sep();
        while (done < maxsplit) : (done += 1) {
            const at = std.mem.lastIndexOf(u8, s[0..j], sp) orelse break;
            parts.append(__zy_coll_alloc(), s[at + sp.len .. j]) catch @panic("MemoryError");
            j = at;
        }
        parts.append(__zy_coll_alloc(), s[0..j]) catch @panic("MemoryError");
    } else {
        while (true) {
            while (j > 0 and __zy_b_ws(s[j - 1])) j -= 1;
            if (j == 0) break;
            if (done >= maxsplit) {
                parts.append(__zy_coll_alloc(), s[0..j]) catch @panic("MemoryError");
                break;
            }
            const b = j;
            while (j > 0 and !__zy_b_ws(s[j - 1])) j -= 1;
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
fn __zy_b_splitlines_x(s: []const u8, keepends: bool) ZyList([]const u8) {
    var out = ZyList([]const u8).init();
    var i: usize = 0;
    var start: usize = 0;
    while (i < s.len) {
        const k: usize = if (s[i] == '\n') 1 else if (s[i] == '\r') (if (i + 1 < s.len and s[i + 1] == '\n') @as(usize, 2) else 1) else 0;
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
fn __zy_b_strip_x(s: []const u8, chars: ?[]const u8, comptime left: bool, comptime right: bool) []const u8 {
    var lo: usize = 0;
    var hi: usize = s.len;
    const in = struct {
        fn f(c: u8, cs: ?[]const u8) bool {
            const set = cs orelse return __zy_b_ws(c);
            return std.mem.indexOfScalar(u8, set, c) != null;
        }
    }.f;
    if (left) while (lo < hi and in(s[lo], chars)) {
        lo += 1;
    };
    if (right) while (hi > lo and in(s[hi - 1], chars)) {
        hi -= 1;
    };
    return s[lo..hi];
}
fn __zy_b_map(s: []const u8, comptime f: fn (u8, bool, usize) u8) []const u8 {
    const out = __zy_str_alloc().alloc(u8, s.len) catch @panic("MemoryError");
    var prev = false;
    for (s, 0..) |c, i| {
        out[i] = f(c, prev, i);
        prev = std.ascii.isAlphabetic(c);
    }
    return out;
}
fn __zy_b_up(c: u8, _: bool, _: usize) u8 { return std.ascii.toUpper(c); }
fn __zy_b_low(c: u8, _: bool, _: usize) u8 { return std.ascii.toLower(c); }
fn __zy_b_swap(c: u8, _: bool, _: usize) u8 { return if (std.ascii.isUpper(c)) std.ascii.toLower(c) else std.ascii.toUpper(c); }
fn __zy_b_cap(c: u8, _: bool, i: usize) u8 { return if (i == 0) std.ascii.toUpper(c) else std.ascii.toLower(c); }
fn __zy_b_tit(c: u8, prev: bool, _: usize) u8 { return if (prev) std.ascii.toLower(c) else std.ascii.toUpper(c); }
fn __zy_b_upper(s: []const u8) []const u8 { return __zy_b_map(s, __zy_b_up); }
fn __zy_b_lower(s: []const u8) []const u8 { return __zy_b_map(s, __zy_b_low); }
fn __zy_b_swapcase(s: []const u8) []const u8 { return __zy_b_map(s, __zy_b_swap); }
fn __zy_b_capitalize(s: []const u8) []const u8 { return __zy_b_map(s, __zy_b_cap); }
fn __zy_b_title(s: []const u8) []const u8 { return __zy_b_map(s, __zy_b_tit); }
fn __zy_b_allf(s: []const u8, comptime f: fn (u8) bool) bool {
    if (s.len == 0) return false;
    for (s) |c| if (!f(c)) return false;
    return true;
}
fn __zy_b_isalpha(s: []const u8) bool { return __zy_b_allf(s, std.ascii.isAlphabetic); }
fn __zy_b_isalnum(s: []const u8) bool { return __zy_b_allf(s, std.ascii.isAlphanumeric); }
fn __zy_b_isdigit(s: []const u8) bool { return __zy_b_allf(s, std.ascii.isDigit); }
fn __zy_b_isspace(s: []const u8) bool { return __zy_b_allf(s, __zy_b_ws); }
fn __zy_b_isascii(s: []const u8) bool { return __zy_str_ascii(s); }
fn __zy_b_islower(s: []const u8) bool { return __zy_str_islower(s); }
fn __zy_b_isupper(s: []const u8) bool { return __zy_str_isupper(s); }
fn __zy_b_istitle(s: []const u8) bool { return __zy_str_istitle(s); }
fn __zy_b_pad(s: []const u8, width: i64, fill: []const u8, comptime mode: u8) []const u8 {
    const w: usize = if (width < 0) 0 else @intCast(width);
    if (s.len >= w) return s;
    const total = w - s.len;
    const left: usize = switch (mode) {
        'l' => 0,
        'r' => total,
        else => total / 2 + (total & w & 1),
    };
    const fc: u8 = if (fill.len > 0) fill[0] else ' ';
    const out = __zy_str_alloc().alloc(u8, w) catch @panic("MemoryError");
    @memset(out, fc);
    @memcpy(out[left .. left + s.len], s);
    return out;
}
fn __zy_b_partition(s: []const u8, sep: []const u8, comptime last: bool) struct { []const u8, []const u8, []const u8 } {
    if (sep.len == 0) __zy_empty_sep();
    const at = if (last) std.mem.lastIndexOf(u8, s, sep) else std.mem.indexOf(u8, s, sep);
    if (at) |i| return .{ s[0..i], s[i .. i + sep.len], s[i + sep.len ..] };
    return if (last) .{ s[0..0], s[0..0], s } else .{ s, s[0..0], s[0..0] };
}
fn __zy_b_expandtabs(s: []const u8, tabsize: i64) []const u8 {
    var out = std.ArrayList(u8).empty;
    var col: i64 = 0;
    for (s) |c| {
        if (c == '\t') {
            if (tabsize > 0) {
                const n = tabsize - @mod(col, tabsize);
                out.appendNTimes(__zy_str_alloc(), ' ', @intCast(n)) catch @panic("MemoryError");
                col += n;
            }
            continue;
        }
        out.append(__zy_str_alloc(), c) catch @panic("MemoryError");
        col = if (c == '\n' or c == '\r') 0 else col + 1;
    }
    return out.toOwnedSlice(__zy_str_alloc()) catch out.items;
}
/// `sep.join(partes)` de bytes: cada parte, bytes-like.
fn __zy_b_join(sep: []const u8, parts: anytype) []const u8 {
    // (Parts that may be None: what they hold, or Python's TypeError.)
    if (comptime @typeInfo(@TypeOf(parts)) == .optional) {
        if (parts) |p| return __zy_b_join(sep, p);
        __zy_raise(__ZY_TYPE_ERROR, "can only join an iterable") catch {};
        __zy_unhandled();
    }
    var out = std.ArrayList(u8).empty;
    const items = if (comptime @TypeOf(parts) == ZyAny) parts.iterSlice() else if (comptime @typeInfo(@TypeOf(parts)) == .@"struct" and @hasField(@TypeOf(parts), "items")) parts.items.items else parts;
    for (items, 0..) |p, i| {
        if (i > 0) out.appendSlice(__zy_str_alloc(), sep) catch @panic("MemoryError");
        out.appendSlice(__zy_str_alloc(), __zy_b_view(p)) catch @panic("MemoryError");
    }
    return out.toOwnedSlice(__zy_str_alloc()) catch out.items;
}
/// `bytes.decode(encoding, errors)`: the codecs of runtime/34_codecs.zig.
fn __zy_b_decode_try(s: []const u8, encoding: []const u8, errors: []const u8) __zy_RErr![]const u8 {
    return __zy_decode_try(s, try __zy_codec_try(encoding), errors);
}
fn __zy_b_decode(s: []const u8, encoding: []const u8, errors: []const u8) []const u8 {
    return __zy_b_decode_try(s, encoding, errors) catch __zy_unhandled();
}
/// `bytes.hex(sep, bytes_per_sep)`.
fn __zy_b_hex(s: []const u8, sep: []const u8, per: i64) []const u8 {
    if (sep.len == 0 or s.len == 0) return __zy_bytes_hex(s);
    const k: usize = @intCast(if (per == 0) 1 else @abs(per));
    var out = std.ArrayList(u8).empty;
    const digits = "0123456789abcdef";
    for (s, 0..) |c, i| {
        // Los grupos se cuentan desde la derecha con `per > 0` y desde la
        // izquierda con `per < 0`, como Python.
        const boundary = if (per >= 0) (s.len - i) % k == 0 else i % k == 0;
        if (i > 0 and boundary) out.appendSlice(__zy_str_alloc(), sep) catch @panic("MemoryError");
        out.append(__zy_str_alloc(), digits[c >> 4]) catch @panic("MemoryError");
        out.append(__zy_str_alloc(), digits[c & 15]) catch @panic("MemoryError");
    }
    return out.toOwnedSlice(__zy_str_alloc()) catch out.items;
}
/// Los bytes como enteros de Python (lo que da recorrer un `bytes`).
fn __zy_b_ints(x: anytype) []const ZyInt {
    const v = __zy_b_view(x);
    const out = __zy_coll_alloc().alloc(ZyInt, v.len) catch @panic("MemoryError");
    for (v, 0..) |c, i| out[i] = ZyInt.fromI64(c);
    return out;
}
fn __zy_b_list_as(comptime T: type, l: ZyList([]const u8)) ZyList(T) {
    var out = ZyList(T).init();
    for (l.items.items) |p| out.append(if (T == ZyBytes) ZyBytes.fromSlice(p) else ZyBytearray.fromSlice(p));
    return out;
}
fn __zy_b_as(comptime T: type, s: []const u8) T {
    return T.fromSlice(s);
}
fn __zy_b_trio_as(comptime T: type, t: struct { []const u8, []const u8, []const u8 }) struct { T, T, T } {
    return .{ T.fromSlice(t[0]), T.fromSlice(t[1]), T.fromSlice(t[2]) };
}

// ── str.format / str.format_map ──
//
// `args` es la tupla de posicionales; `kws`, o una tupla de pares
// `.{nombre, valor}` (los argumentos por nombre) o un dict (format_map).
// Los campos con atributo o índice (`{0.x}`, `{p[0]}`) los reescribe el
// compilador antes (desugar.zig) cuando la plantilla es literal.
const __ZyFmtState = struct { auto: usize = 0, used_auto: bool = false, used_manual: bool = false };
fn __zy_fmt_one(v: anytype, conv: u8, spec: []const u8) []const u8 {
    return switch (conv) {
        'r' => __zy_format(__zy_repr(v), spec),
        's' => __zy_format(__zy_str(v), spec),
        'a' => __zy_format(__zy_ascii(__zy_repr(v)), spec),
        else => __zy_format(v, spec),
    };
}
fn __zy_fmt_field(name: []const u8, conv: u8, spec: []const u8, args: anytype, kws: anytype, st: *__ZyFmtState) __zy_RErr![]const u8 {
    if (std.mem.indexOfAny(u8, name, ".[") != null)
        return __zy_raise(__ZY_VALUE_ERROR, "attribute and index fields ('{0.x}', '{p[0]}') need a literal format string");
    var idx: ?usize = null;
    if (name.len == 0) {
        if (st.used_manual) return __zy_raise(__ZY_VALUE_ERROR, "cannot switch from manual field specification to automatic field numbering");
        st.used_auto = true;
        idx = st.auto;
        st.auto += 1;
    } else if (std.fmt.parseInt(usize, name, 10)) |n| {
        if (st.used_auto) return __zy_raise(__ZY_VALUE_ERROR, "cannot switch from automatic field numbering to manual field specification");
        st.used_manual = true;
        idx = n;
    } else |_| {}
    if (idx) |k| {
        if (comptime @typeInfo(@TypeOf(args)) == .pointer) {
            if (k < args.len) return __zy_fmt_one(args[k], conv, spec);
        } else inline for (args, 0..) |v, i| if (i == k) return __zy_fmt_one(v, conv, spec);
        var b: [96]u8 = undefined;
        return __zy_raise(__ZY_INDEX_ERROR, __zy_str_dupe(std.fmt.bufPrint(&b, "Replacement index {d} out of range for positional args tuple", .{k}) catch "Replacement index out of range"));
    }
    const K = @TypeOf(kws);
    if (comptime @typeInfo(K) == .@"struct" and @typeInfo(K).@"struct".is_tuple) {
        inline for (kws) |kv| if (std.mem.eql(u8, kv[0], name)) return __zy_fmt_one(kv[1], conv, spec);
    } else if (comptime K == ZyAny or __zy_isObjPtr(K)) {
        // A mapping that is an object (`format_map(Default(...))`, a dict
        // subclass with `__missing__`): its `__getitem__`, as CPython asks.
        return __zy_fmt_one(try __zy_any_getitem_try(ZyAny.from(kws), ZyAny.from(name)), conv, spec);
    } else {
        if (kws.get(name)) |v| return __zy_fmt_one(v, conv, spec);
    }
    return __zy_raise(__ZY_KEY_ERROR, __zy_repr(name));
}

/// A method of `bytes` / `bytearray` called on a value of no fixed type
/// (`t.split(b'\n')` with `t` once bytes, once a list): the same helpers the
/// typed calls use (codegen/call/bytes_methods.zig), the result in the
/// receiver's type. Null: not one of these.
fn __zy_dyn_bytes_method(x: ZyAny, name: []const u8, a: []const ZyAny) __zy_RErr!?ZyAny {
    if (x != .obj) return null;
    if (x.obj.vt == __zy_obj_vt(ZyBytes)) return __zy_dyn_bytes_method_of(ZyBytes, @as(*ZyBytes, @ptrCast(@alignCast(x.obj.ptr))).data, name, a);
    if (x.obj.vt == __zy_obj_vt(ZyBytearray)) {
        const ba: *ZyBytearray = @ptrCast(@alignCast(x.obj.ptr));
        if (try __zy_dyn_bytearray_mutator(ba, name, a)) |v| return v;
        return __zy_dyn_bytes_method_of(ZyBytearray, ba.items.items, name, a);
    }
    return null;
}
/// The methods only a bytearray has (it changes in place), on a dynamic
/// value holding one: `self._write_buf.extend(b)`. Null: not one of these.
fn __zy_dyn_bytearray_mutator(ba: *ZyBytearray, name: []const u8, a: []const ZyAny) __zy_RErr!?ZyAny {
    const eq = std.mem.eql;
    const none = ZyAny.fromNone();
    if (a.len == 1) {
        if (eq(u8, name, "append")) {
            ba.append(a[0]);
            return none;
        }
        if (eq(u8, name, "extend")) {
            ba.extend(a[0]);
            return none;
        }
        if (eq(u8, name, "remove")) {
            try ba.removeTry(a[0]);
            return none;
        }
    }
    if (eq(u8, name, "insert") and a.len == 2) {
        ba.insert(a[0].asI64(), a[1]);
        return none;
    }
    if (eq(u8, name, "pop") and a.len <= 1) return ZyAny.from(try ba.popTry(if (a.len == 1) a[0].asI64() else null));
    if (a.len == 0) {
        if (eq(u8, name, "clear")) {
            ba.clear();
            return none;
        }
        if (eq(u8, name, "reverse")) {
            ba.reverse();
            return none;
        }
        if (eq(u8, name, "copy")) return ZyAny.from(ba.copy());
    }
    return null;
}
fn __zy_dyn_bytes_method_of(comptime T: type, s: []const u8, name: []const u8, a: []const ZyAny) __zy_RErr!?ZyAny {
    const any_live = comptime (__zy_dyn_meth_live("split") or __zy_dyn_meth_live("rsplit") or __zy_dyn_meth_live("splitlines") or
        __zy_dyn_meth_live("strip") or __zy_dyn_meth_live("lstrip") or __zy_dyn_meth_live("rstrip") or
        __zy_dyn_meth_live("startswith") or __zy_dyn_meth_live("endswith") or
        __zy_dyn_meth_live("find") or __zy_dyn_meth_live("rfind") or __zy_dyn_meth_live("index") or __zy_dyn_meth_live("rindex") or __zy_dyn_meth_live("count") or
        __zy_dyn_meth_live("replace") or __zy_dyn_meth_live("join") or __zy_dyn_meth_live("removeprefix") or __zy_dyn_meth_live("removesuffix") or
        __zy_dyn_meth_live("partition") or __zy_dyn_meth_live("rpartition") or
        __zy_dyn_meth_live("upper") or __zy_dyn_meth_live("lower") or __zy_dyn_meth_live("swapcase") or __zy_dyn_meth_live("capitalize") or __zy_dyn_meth_live("title") or
        __zy_dyn_meth_live("isalpha") or __zy_dyn_meth_live("isalnum") or __zy_dyn_meth_live("isdigit") or __zy_dyn_meth_live("isspace") or __zy_dyn_meth_live("isascii") or __zy_dyn_meth_live("islower") or __zy_dyn_meth_live("isupper") or __zy_dyn_meth_live("istitle") or
        __zy_dyn_meth_live("hex") or __zy_dyn_meth_live("expandtabs") or __zy_dyn_meth_live("center") or __zy_dyn_meth_live("ljust") or __zy_dyn_meth_live("rjust") or __zy_dyn_meth_live("decode"));
    if (comptime !any_live) return null;
    const eq = std.mem.eql;
    const S = struct {
        /// `start` / `end` of a search (None: the whole).
        fn pos(xs: []const ZyAny, i: usize) ?i64 {
            if (i >= xs.len or xs[i] == .none) return null;
            return xs[i].asI64();
        }
        /// What a search looks for: a byte (an int) or bytes.
        fn needle(v: ZyAny, buf: *[1]u8) []const u8 {
            if (v == .int or v == .boolean) return __zy_b_needle(v.asZyInt(), buf);
            return __zy_b_view(v);
        }
        fn res(r: []const u8) ZyAny {
            return ZyAny.from(T.fromSlice(r));
        }
    };
    if (comptime __zy_dyn_meth_live("split") or __zy_dyn_meth_live("rsplit")) if (eq(u8, name, "split") or eq(u8, name, "rsplit")) {
        if (a.len > 2) return null;
        const sep = if (a.len >= 1) __zy_b_optview(a[0]) else null;
        const maxsplit: i64 = if (a.len >= 2) a[1].asI64() else -1;
        const l = if (eq(u8, name, "split")) try __zy_b_split_x_try(s, sep, maxsplit) else try __zy_b_rsplit_x_try(s, sep, maxsplit);
        return ZyAny.from(__zy_b_list_as(T, l));
    };
    if (comptime __zy_dyn_meth_live("splitlines")) if (eq(u8, name, "splitlines") and a.len <= 1) return ZyAny.from(__zy_b_list_as(T, __zy_b_splitlines_x(s, a.len == 1 and a[0].truthy())));
    if (comptime __zy_dyn_meth_live("strip") or __zy_dyn_meth_live("lstrip") or __zy_dyn_meth_live("rstrip")) if ((eq(u8, name, "strip") or eq(u8, name, "lstrip") or eq(u8, name, "rstrip")) and a.len <= 1) {
        const chars = if (a.len == 1) __zy_b_optview(a[0]) else null;
        if (eq(u8, name, "strip")) return S.res(__zy_b_strip_x(s, chars, true, true));
        if (eq(u8, name, "lstrip")) return S.res(__zy_b_strip_x(s, chars, true, false));
        return S.res(__zy_b_strip_x(s, chars, false, true));
    };
    if (comptime __zy_dyn_meth_live("startswith") or __zy_dyn_meth_live("endswith")) if ((eq(u8, name, "startswith") or eq(u8, name, "endswith")) and a.len >= 1 and a.len <= 3) {
        const ends = eq(u8, name, "endswith");
        // A tuple: any of them.
        const fixes: []const ZyAny = if (a[0] == .tuple) a[0].iterSlice() else a[0..1];
        for (fixes) |f| {
            const hit = if (ends) __zy_b_affix(s, __zy_b_view(f), S.pos(a, 1), S.pos(a, 2), true) else __zy_b_affix(s, __zy_b_view(f), S.pos(a, 1), S.pos(a, 2), false);
            if (hit) return ZyAny.from(true);
        }
        return ZyAny.from(false);
    };
    if (comptime __zy_dyn_meth_live("find") or __zy_dyn_meth_live("rfind") or __zy_dyn_meth_live("index") or __zy_dyn_meth_live("rindex") or __zy_dyn_meth_live("count")) if (a.len >= 1 and a.len <= 3) {
        var buf: [1]u8 = undefined;
        if (comptime __zy_dyn_meth_live("find")) if (eq(u8, name, "find")) return ZyAny.from(ZyInt.fromI64(__zy_b_find_pos(s, S.needle(a[0], &buf), S.pos(a, 1), S.pos(a, 2), false)));
        if (comptime __zy_dyn_meth_live("rfind")) if (eq(u8, name, "rfind")) return ZyAny.from(ZyInt.fromI64(__zy_b_find_pos(s, S.needle(a[0], &buf), S.pos(a, 1), S.pos(a, 2), true)));
        if (comptime __zy_dyn_meth_live("index")) if (eq(u8, name, "index")) return ZyAny.from(try __zy_b_index_x_try(s, S.needle(a[0], &buf), S.pos(a, 1), S.pos(a, 2)));
        if (comptime __zy_dyn_meth_live("rindex")) if (eq(u8, name, "rindex")) return ZyAny.from(try __zy_b_rindex_x_try(s, S.needle(a[0], &buf), S.pos(a, 1), S.pos(a, 2)));
        if (comptime __zy_dyn_meth_live("count")) if (eq(u8, name, "count")) return ZyAny.from(__zy_b_count_x(s, S.needle(a[0], &buf), S.pos(a, 1), S.pos(a, 2)));
    };
    if (comptime __zy_dyn_meth_live("replace")) if (eq(u8, name, "replace") and (a.len == 2 or a.len == 3)) return S.res(__zy_b_replace_x(s, __zy_b_view(a[0]), __zy_b_view(a[1]), if (a.len == 3) a[2].asI64() else -1));
    if (comptime __zy_dyn_meth_live("join")) if (eq(u8, name, "join") and a.len == 1) {
        var parts = ZyList([]const u8).init();
        for (a[0].iterSlice()) |p| parts.append(__zy_b_view(p));
        return S.res(__zy_b_join(s, parts.items.items));
    };
    if (comptime __zy_dyn_meth_live("removeprefix")) if (eq(u8, name, "removeprefix") and a.len == 1) {
        const f = __zy_b_view(a[0]);
        return S.res(if (std.mem.startsWith(u8, s, f)) s[f.len..] else s);
    };
    if (comptime __zy_dyn_meth_live("removesuffix")) if (eq(u8, name, "removesuffix") and a.len == 1) {
        const f = __zy_b_view(a[0]);
        return S.res(if (f.len > 0 and std.mem.endsWith(u8, s, f)) s[0 .. s.len - f.len] else s);
    };
    if (comptime __zy_dyn_meth_live("partition") or __zy_dyn_meth_live("rpartition")) if ((eq(u8, name, "partition") or eq(u8, name, "rpartition")) and a.len == 1) {
        const t = if (eq(u8, name, "partition")) __zy_b_partition(s, __zy_b_view(a[0]), false) else __zy_b_partition(s, __zy_b_view(a[0]), true);
        return ZyAny.from(__zy_b_trio_as(T, t));
    };
    if (a.len == 0) {
        inline for (.{
            .{ "upper", __zy_b_upper },         .{ "lower", __zy_b_lower },
            .{ "swapcase", __zy_b_swapcase },   .{ "capitalize", __zy_b_capitalize },
            .{ "title", __zy_b_title },
        }) |m| if (comptime __zy_dyn_meth_live(m[0])) if (eq(u8, name, m[0])) return S.res(m[1](s));
        inline for (.{
            .{ "isalpha", __zy_b_isalpha }, .{ "isalnum", __zy_b_isalnum },
            .{ "isdigit", __zy_b_isdigit }, .{ "isspace", __zy_b_isspace },
            .{ "isascii", __zy_b_isascii }, .{ "islower", __zy_b_islower },
            .{ "isupper", __zy_b_isupper }, .{ "istitle", __zy_b_istitle },
        }) |m| if (comptime __zy_dyn_meth_live(m[0])) if (eq(u8, name, m[0])) return ZyAny.from(m[1](s));
    }
    if (comptime __zy_dyn_meth_live("hex")) if (eq(u8, name, "hex") and a.len <= 2) return ZyAny.from(__zy_b_hex(s, if (a.len >= 1) __zy_b_view_or_str(a[0]) else "", if (a.len == 2) a[1].asI64() else 1));
    if (comptime __zy_dyn_meth_live("expandtabs")) if (eq(u8, name, "expandtabs") and a.len <= 1) return S.res(__zy_b_expandtabs(s, if (a.len == 1) a[0].asI64() else 8));
    if (comptime __zy_dyn_meth_live("center") or __zy_dyn_meth_live("ljust") or __zy_dyn_meth_live("rjust")) if ((eq(u8, name, "center") or eq(u8, name, "ljust") or eq(u8, name, "rjust")) and (a.len == 1 or a.len == 2)) {
        const fill: []const u8 = if (a.len == 2) __zy_b_view(a[1]) else " ";
        if (eq(u8, name, "center")) return S.res(__zy_b_pad(s, a[0].asI64(), fill, 'c'));
        if (eq(u8, name, "ljust")) return S.res(__zy_b_pad(s, a[0].asI64(), fill, 'l'));
        return S.res(__zy_b_pad(s, a[0].asI64(), fill, 'r'));
    };
    if (comptime __zy_dyn_meth_live("decode")) if (eq(u8, name, "decode") and a.len <= 2) {
        const enc: []const u8 = if (a.len >= 1 and a[0] == .str) a[0].str else "utf-8";
        const errs: []const u8 = if (a.len >= 2 and a[1] == .str) a[1].str else "strict";
        return .{ .str = try __zy_b_decode_try(s, enc, errs) };
    };
    return null;
}
/// The separator of `b.hex(sep)`: a str or bytes.
fn __zy_b_view_or_str(x: ZyAny) []const u8 {
    if (x == .str) return x.str;
    return __zy_b_view(x);
}
