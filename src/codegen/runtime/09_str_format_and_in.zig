// ---- runtime/09_str_format_and_in.zig ----
/// Aplica la plantilla. `depth` limita los campos dentro de un formato
/// (`{:{w}}`) a un nivel, como Python.
fn __zy_fmt_apply(tmpl: []const u8, args: anytype, kws: anytype, st: *__ZyFmtState, depth: u8) __zy_RErr![]const u8 {
    var out = std.ArrayList(u8).empty;
    var i: usize = 0;
    while (i < tmpl.len) {
        const c = tmpl[i];
        if (c == '{') {
            if (i + 1 < tmpl.len and tmpl[i + 1] == '{') {
                out.append(__zy_str_alloc(), '{') catch @panic("MemoryError");
                i += 2;
                continue;
            }
            if (depth > 1) return __zy_raise(__ZY_VALUE_ERROR, "Max string recursion exceeded");
            var j = i + 1;
            var d: usize = 1;
            var in_idx = false;
            while (j < tmpl.len) : (j += 1) {
                const ch = tmpl[j];
                if (ch == '[') in_idx = true else if (ch == ']') in_idx = false;
                if (in_idx) continue;
                if (ch == '{') d += 1;
                if (ch == '}') {
                    d -= 1;
                    if (d == 0) break;
                }
            }
            if (j >= tmpl.len) return __zy_raise(__ZY_VALUE_ERROR, "expected '}' before end of string");
            const field = tmpl[i + 1 .. j];
            i = j + 1;
            // nombre[!conv][:formato]
            var k: usize = 0;
            var br = false;
            while (k < field.len) : (k += 1) {
                if (field[k] == '[') br = true else if (field[k] == ']') br = false;
                if (!br and (field[k] == '!' or field[k] == ':')) break;
            }
            const name = field[0..k];
            var conv: u8 = 0;
            var spec: []const u8 = "";
            if (k < field.len and field[k] == '!') {
                if (k + 1 >= field.len) return __zy_raise(__ZY_VALUE_ERROR, "end of string while looking for conversion specifier");
                conv = field[k + 1];
                if (conv != 'r' and conv != 's' and conv != 'a') {
                    var b: [64]u8 = undefined;
                    return __zy_raise(__ZY_VALUE_ERROR, __zy_str_dupe(std.fmt.bufPrint(&b, "Unknown conversion specifier {c}", .{conv}) catch "Unknown conversion specifier"));
                }
                k += 2;
                if (k < field.len and field[k] != ':') return __zy_raise(__ZY_VALUE_ERROR, "expected ':' after conversion specifier");
            }
            if (k < field.len and field[k] == ':') spec = field[k + 1 ..];
            if (std.mem.indexOfScalar(u8, spec, '{') != null) spec = try __zy_fmt_apply(spec, args, kws, st, depth + 1);
            out.appendSlice(__zy_str_alloc(), try __zy_fmt_field(name, conv, spec, args, kws, st)) catch @panic("MemoryError");
            continue;
        }
        if (c == '}') {
            if (i + 1 < tmpl.len and tmpl[i + 1] == '}') {
                out.append(__zy_str_alloc(), '}') catch @panic("MemoryError");
                i += 2;
                continue;
            }
            return __zy_raise(__ZY_VALUE_ERROR, "Single '}' encountered in format string");
        }
        out.append(__zy_str_alloc(), c) catch @panic("MemoryError");
        i += 1;
    }
    return out.toOwnedSlice(__zy_str_alloc()) catch out.items;
}
fn __zy_str_format_try(tmpl: []const u8, args: anytype, kws: anytype) __zy_RErr![]const u8 {
    var st = __ZyFmtState{};
    return __zy_fmt_apply(tmpl, args, kws, &st, 0);
}
/// `tmpl.format(a, *xs, k=v, **d)`: the expanded arguments, known at run
/// time, joined to the given ones.
fn __zy_str_format_star_try(tmpl: []const u8, pos: anytype, star: anytype, kws: anytype, dstar: anytype) __zy_RErr![]const u8 {
    var av = std.ArrayList(ZyAny).empty;
    inline for (pos) |p| av.append(__zy_coll_alloc(), ZyAny.from(p)) catch @panic("MemoryError");
    if (comptime @TypeOf(star) != @TypeOf(null)) {
        for (ZyAny.from(star).iterSlice()) |x| av.append(__zy_coll_alloc(), x) catch @panic("MemoryError");
    }
    var kd = ZyDict([]const u8, ZyAny).init();
    inline for (kws) |kv| kd.put(kv[0], ZyAny.from(kv[1]));
    if (comptime @TypeOf(dstar) != @TypeOf(null)) {
        const dv = ZyAny.from(dstar).builtinValue();
        if (dv != .dict) return __zy_raise(__ZY_TYPE_ERROR, "argument after ** must be a mapping");
        for (dv.asDict().items.items) |e| if (e.used) {
            kd.put(e.key.strOf() orelse return __zy_raise(__ZY_TYPE_ERROR, "keywords must be strings"), e.value);
        };
    }
    var st = __ZyFmtState{};
    return __zy_fmt_apply(tmpl, @as([]const ZyAny, av.items), kd, &st, 0);
}
fn __zy_str_format_star(tmpl: []const u8, pos: anytype, star: anytype, kws: anytype, dstar: anytype) []const u8 {
    return __zy_str_format_star_try(tmpl, pos, star, kws, dstar) catch __zy_unhandled();
}
fn __zy_str_format(tmpl: []const u8, args: anytype, kws: anytype) []const u8 {
    return __zy_str_format_try(tmpl, args, kws) catch __zy_unhandled();
}

/// `str.maketrans(x, y, z)` con textos: cada carácter de `x` va al de la
/// misma posición de `y`, y los de `z` se borran (None).
fn __zy_str_maketrans(x: anytype, y: []const u8, z: []const u8) ZyDict(ZyInt, ZyAny) {
    return __zy_str_maketrans_try(x, y, z) catch __zy_unhandled();
}
fn __zy_str_maketrans_try(x: anytype, y: []const u8, z: []const u8) __zy_RErr!ZyDict(ZyInt, ZyAny) {
    var d = ZyDict(ZyInt, ZyAny).init();
    // Con un solo argumento, un dict: claves de un carácter (o enteros) a un
    // ordinal, un texto o None.
    if (comptime @typeInfo(@TypeOf(x)) == .@"struct" and @hasField(@TypeOf(x), "hidx")) {
        for (x.items.items) |e| {
            if (!e.used) continue;
            const K = @TypeOf(e.key);
            const k: ZyInt = if (comptime K == []const u8) blk: {
                if (__zy_str_len(e.key) != 1)
                    return __zy_raise(__ZY_VALUE_ERROR, "string keys in translate table must be of length 1");
                break :blk ZyInt.fromI64(__zy_cp_at(e.key, 0).cp);
            } else if (comptime K == ZyInt) e.key else if (comptime K == ZyAny) blk: {
                // A dynamic key: a one-character text or an ordinal.
                if (e.key == .str) {
                    if (__zy_str_len(e.key.str) != 1)
                        return __zy_raise(__ZY_VALUE_ERROR, "string keys in translate table must be of length 1");
                    break :blk ZyInt.fromI64(__zy_cp_at(e.key.str, 0).cp);
                }
                if (!e.key.isNumeric()) return __zy_raise(__ZY_TYPE_ERROR, "keys in translate table must be strings or integers");
                break :blk e.key.asZyInt();
            } else ZyInt.fromI64(@intCast(e.key));
            const v: ZyAny = if (comptime @TypeOf(e.value) == void) ZyAny.fromNone() else (__zy_any_of(e.value) orelse ZyAny.fromNone());
            d.put(k, v);
        }
        return d;
    }
    if (__zy_str_len(x) != __zy_str_len(y))
        return __zy_raise(__ZY_VALUE_ERROR, "the first two maketrans arguments must have equal length");
    var i: usize = 0;
    var j: usize = 0;
    while (i < x.len) {
        const a = __zy_cp_at(x, i);
        const b = __zy_cp_at(y, j);
        d.put(ZyInt.fromI64(a.cp), ZyAny.from(ZyInt.fromI64(b.cp)));
        i += a.size;
        j += b.size;
    }
    i = 0;
    while (i < z.len) {
        const a = __zy_cp_at(z, i);
        d.put(ZyInt.fromI64(a.cp), ZyAny.fromNone());
        i += a.size;
    }
    return d;
}
/// `s.translate(tabla)`: la tabla es un dict de ordinales a un ordinal,
/// un texto o None (borrar); lo que no está queda igual.
/// The table of `s.translate(table)` held as a dynamic dict: looked up by
/// code point, as the typed one is.
const __ZyTransAny = struct {
    d: ZyAny,
    fn get(self: @This(), k: ZyInt) ?ZyAny {
        return self.d.asDict().get(ZyAny.from(k));
    }
};
/// A sequence's item `table[cp]` for `translate(list)`, where a missing one
/// (LookupError) leaves the character as it is.
fn __zy_trans_at(table: anytype, cp: i64) ?@TypeOf(table).__zy_list_elem {
    const n: i64 = @intCast(table.items.items.len);
    return if (cp < n) table.items.items[@intCast(cp)] else null;
}
fn __zy_str_translate(s: []const u8, table: anytype) []const u8 {
    var out = std.ArrayList(u8).empty;
    var i: usize = 0;
    var buf: [4]u8 = undefined;
    while (i < s.len) {
        const d = __zy_cp_at(s, i);
        const piece = s[i..@min(i + d.size, s.len)];
        i += d.size;
        // (A table of any type: its `__getitem__`; a LookupError leaves the
        // character as it is, as CPython's.)
        const hit = (if (comptime @TypeOf(table) == ZyAny)
            (__zy_any_getitem_try(table, ZyAny.from(ZyInt.fromI64(d.cp))) catch blk: {
                if (__zy_exc_isa(__zy_exc.type_id, __ZY_LOOKUP_ERROR)) break :blk null;
                __zy_unhandled();
            })
        else if (comptime @hasDecl(@TypeOf(table), "__zy_list_elem")) __zy_trans_at(table, d.cp) else table.get(ZyInt.fromI64(d.cp))) orelse {
            out.appendSlice(__zy_str_alloc(), piece) catch @panic("MemoryError");
            continue;
        };
        const V = @TypeOf(hit);
        if (V == ZyAny) {
            switch (hit) {
                .none => {},
                .str => |t| out.appendSlice(__zy_str_alloc(), t) catch @panic("MemoryError"),
                .int => |iv| {
                    const n = std.unicode.utf8Encode(@intCast(iv.small()), &buf) catch 0;
                    out.appendSlice(__zy_str_alloc(), buf[0..n]) catch @panic("MemoryError");
                },
                else => {
                    __zy_raise(__ZY_TYPE_ERROR, "character mapping must return integer, None or str") catch {};
                    __zy_unhandled();
                },
            }
        } else if (comptime isStringType(V)) {
            out.appendSlice(__zy_str_alloc(), hit) catch @panic("MemoryError");
        } else if (V == ZyInt) {
            const n = std.unicode.utf8Encode(@intCast(hit.small()), &buf) catch 0;
            out.appendSlice(__zy_str_alloc(), buf[0..n]) catch @panic("MemoryError");
        } else if (comptime @typeInfo(V) == .optional) {
            if (hit) |t| out.appendSlice(__zy_str_alloc(), t) catch @panic("MemoryError");
        }
    }
    return out.toOwnedSlice(__zy_str_alloc()) catch out.items;
}

/// The text `x in s` looks for: `x`'s str; anything else is Python's
/// TypeError.
fn __zy_str_needle(x: ZyAny) []const u8 {
    if (x.strOf()) |s| return s;
    __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'in <string>' requires string as left operand, not {s}", .{__zy_type_repr_name(__zy_dyn_typename(x))}) catch "TypeError") catch {};
    __zy_unhandled();
}
fn __zy_in(haystack: anytype, needle: anytype) bool {
    const T = @TypeOf(haystack);
    // An object of the program: its `__contains__` or its iteration (as a
    // dynamic value).
    if (comptime __zy_isObjPtr(T) and @hasDecl(@typeInfo(T).pointer.child, "__zy_pyname")) {
        const o = ZyAny.from(haystack);
        const n = ZyAny.from(needle);
        if (o.obj.vt.binop) |f| if (f(o, n, 'c') catch __zy_unhandled()) |r| return r.truthy();
        // An iterator (its class has `__next__`: `_ZySeqIter`, a class of
        // the program): its items one by one, stopping at the first equal
        // one as Python does (an endless one finds what it holds).
        for (o.obj.vt.meths) |m| if (std.mem.eql(u8, m, "__next__")) {
            while (true) {
                const x = __zy_dyn_callmethod_try(o, "__next__", .{}, __zy_kwdict(.{})) catch {
                    if (__zy_exc_isa(__zy_exc.type_id, __ZY_STOP_ITERATION)) return false;
                    __zy_unhandled();
                };
                if (ZyAny.eql(x, n)) return true;
            }
        };
        // `__getitem__` and no `__iter__`: items 0, 1, 2... until
        // IndexError, the same way.
        if (o.obj.vt.iter == null) if (o.obj.vt.getitem) |gi| {
            var i: i64 = 0;
            while (true) : (i += 1) {
                const x = gi(o.obj.ptr, .{ .int = ZyInt.fromI64(i) }) catch {
                    if (__zy_exc_isa(__zy_exc.type_id, __ZY_INDEX_ERROR)) return false;
                    __zy_unhandled();
                };
                if (ZyAny.eql(x, n)) return true;
            }
        };
        for (o.iterSlice()) |x| if (ZyAny.eql(x, n)) return true;
        return false;
    }
    // An optional: what it holds; `x in None` is Python's TypeError.
    if (comptime @typeInfo(T) == .optional) {
        if (haystack) |h| return __zy_in(h, needle);
        __zy_raise(__ZY_TYPE_ERROR, "argument of type 'NoneType' is not iterable") catch {};
        __zy_unhandled();
    }
    // Un valor dinámico decide en ejecución: una clave en un dict, un
    // elemento en una lista o un conjunto, una subcadena en un string.
    if (T == ZyAny) return haystack.contains(ZyAny.from(needle));
    // `x in d.keys()` and the other views (`ZyDictView.contains`).
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_dictview")) return haystack.contains(needle);
    // `x in range(a, b, s)`: arithmetic, without walking it.
    if (comptime T == ZyRange) {
        const N = @TypeOf(needle);
        const v: i64 = if (comptime N == ZyInt) needle.toI64() else if (comptime N == bool) @intFromBool(needle) else if (comptime N == ZyAny)
            (if (needle == .int) needle.int.toI64() else if (needle == .boolean) @as(i64, @intFromBool(needle.boolean)) else return false)
        else if (comptime @typeInfo(N) == .int or @typeInfo(N) == .comptime_int) @intCast(needle) else if (comptime N == f64) blk: {
            if (@floor(needle) != needle) return false;
            break :blk @intFromFloat(needle);
        } else return false;
        const r = haystack;
        if (r.step > 0) {
            if (v < r.start or v >= r.stop) return false;
        } else {
            if (v > r.start or v <= r.stop) return false;
        }
        return @mod(v - r.start, r.step) == 0;
    }
    if (comptime isStringType(T)) {
        // A dynamic needle: a str (or an object of a subclass of it); else
        // Python's TypeError.
        if (comptime @TypeOf(needle) == ZyAny) return std.mem.indexOf(u8, haystack, __zy_str_needle(needle)) != null;
        // A needle that may be None: its text, or that TypeError.
        if (comptime @typeInfo(@TypeOf(needle)) == .optional) return std.mem.indexOf(u8, haystack, __zy_str_needle(ZyAny.from(needle))) != null;
        return std.mem.indexOf(u8, haystack, needle) != null;
    }
    // `b"x" in datos` (una subsecuencia) o `120 in datos` (un byte).
    if (T == ZyBytes or T == ZyBytearray) {
        var one: [1]u8 = undefined;
        return std.mem.indexOf(u8, __zy_b_view(haystack), __zy_b_needle(needle, &one)) != null;
    }
    // Growable collections (ZyList/ZySet) carry their elements in
    // `.items.items`; iterate that backing slice. Plain slices iterate
    // directly.
    // A dict: one of its keys.
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "keysList")) return haystack.contains(needle);
    if (comptime @typeInfo(T) == .@"struct" and @hasField(T, "items")) {
        for (haystack.items.items) |x| {
            if (__zy_memEql(x, needle)) return true;
        }
        return false;
    }
    // Una tupla (`x in (1, 2, 3)`): sus campos pueden ser de tipos
    // distintos, así que se recorre en tiempo de compilación.
    if (comptime @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) {
        inline for (haystack) |x| {
            if (__zy_memEql(x, needle)) return true;
        }
        return false;
    }
    for (haystack) |x| {
        if (__zy_memEql(x, needle)) return true;
    }
    return false;
}

// Membership equality that tolerates a needle whose static type differs
// from the element type: when the elements are dynamic (ZyAny), the needle
// is boxed into a ZyAny first so `5 in [1, "x"]` works. Otherwise it falls
// back to the homogeneous structural comparison.
fn __zy_memEql(x: anytype, needle: anytype) bool {
    // A `None` literal on either side: equal to None only.
    if (comptime @TypeOf(x) == @TypeOf(null) or @TypeOf(needle) == @TypeOf(null)) {
        const other = if (comptime @TypeOf(x) == @TypeOf(null)) needle else x;
        const O = @TypeOf(other);
        if (comptime O == @TypeOf(null)) return true;
        if (comptime @typeInfo(O) == .optional) return other == null;
        if (comptime O == ZyAny) return other == .none;
        return false;
    }
    // An optional on either side: None equals only None.
    if (comptime @typeInfo(@TypeOf(x)) == .optional) {
        if (x) |v| return __zy_memEql(v, needle);
        if (comptime @TypeOf(needle) == @TypeOf(null)) return true;
        if (comptime @typeInfo(@TypeOf(needle)) == .optional) return needle == null;
        if (comptime @TypeOf(needle) == ZyAny) return needle == .none;
        return false;
    }
    if (comptime @typeInfo(@TypeOf(needle)) == .optional) {
        if (needle) |v| return __zy_memEql(x, v);
        if (comptime @TypeOf(x) == ZyAny) return x == .none;
        return false;
    }
    if (@TypeOf(x) == ZyAny) return x.eql(ZyAny.from(needle));
    if (@TypeOf(needle) == ZyAny) return needle.eql(ZyAny.from(x));
    // A literal (`"x"`) next to a text value: both are text.
    if (comptime isStringType(@TypeOf(x)) and isStringType(@TypeOf(needle))) return std.mem.eql(u8, x, needle);
    // Values of other types: Python's `==` between them (`"" == ("a", "b")`
    // is False).
    if (comptime @TypeOf(x) != @TypeOf(needle)) return __zy_deep_eq(x, needle);
    return __zy_keyEql(x, needle);
}

// El texto de un `print` o un `str()`: en la pila mientras cabe, y en el
// montón a partir de ahí. Antes se cortaba a 8 KB (y cada trozo con
// formato a 1 KB): una lista de 3000 enteros salía truncada.
const __ZyBuf = struct {
    data: [8192]u8 = undefined,
    len: usize = 0,
    heap: std.ArrayList(u8) = .empty,
    inline fn writeByte(self: *__ZyBuf, c: u8) void {
        if (self.heap.items.len == 0 and self.len < self.data.len) {
            self.data[self.len] = c;
            self.len += 1;
            return;
        }
        self.writeAll(&[_]u8{c});
    }
    fn writeAll(self: *__ZyBuf, s: []const u8) void {
        if (self.heap.items.len == 0 and self.len + s.len <= self.data.len) {
            @memcpy(self.data[self.len .. self.len + s.len], s);
            self.len += s.len;
            return;
        }
        if (self.heap.items.len == 0) {
            self.heap.ensureTotalCapacity(__zy_a_str, 2 * (self.len + s.len)) catch @panic("MemoryError");
            self.heap.appendSliceAssumeCapacity(self.data[0..self.len]);
        }
        self.heap.appendSlice(__zy_a_str, s) catch @panic("MemoryError");
        self.len = self.heap.items.len;
    }
    fn print(self: *__ZyBuf, comptime fmt: []const u8, args: anytype) void {
        var tmp: [1024]u8 = undefined;
        if (std.fmt.bufPrint(&tmp, fmt, args)) |s| {
            self.writeAll(s);
        } else |_| {
            const s = std.fmt.allocPrint(__zy_a_str, fmt, args) catch @panic("MemoryError");
            self.writeAll(s);
        }
    }
    fn bytes(self: *const __ZyBuf) []const u8 {
        return if (self.heap.items.len > 0) self.heap.items else self.data[0..self.len];
    }
    fn flush(self: *__ZyBuf) void {
        __zy_write_stdout(self.bytes());
    }
};

fn __zy_write_fd(fd: c_int, bytes: []const u8) void {
    // `write` de libc: el mismo en Linux, macOS y WASI (no la llamada al
    // sistema de Linux, que en otra plataforma no existe).
    var off: usize = 0;
    while (off < bytes.len) {
        const n: isize = if (comptime @import("builtin").os.tag == .windows)
            __zy_crt_write(fd, bytes.ptr + off, @intCast(@min(bytes.len - off, 1 << 30)))
        else
            std.c.write(fd, bytes.ptr + off, bytes.len - off);
        if (n <= 0) return;
        off += @intCast(n);
    }
}
// En Windows `std.c.write` recibe un HANDLE; los descriptores de C (0, 1,
// 2) son los de la CRT.
const __zy_crt_write = @extern(*const fn (c_int, [*]const u8, c_uint) callconv(.c) c_int, .{ .name = "_write" });
const __zy_crt_read = @extern(*const fn (c_int, [*]u8, c_uint) callconv(.c) c_int, .{ .name = "_read" });
/// Standard output as CPython keeps it: in a buffer emptied at each line on
/// a terminal, when it fills otherwise (a pipe, a file), and when the
/// program flushes it, asks `input()` or ends (`__zy_run_atexit`).
const __ZyStdout = struct {
    var buf: [8192]u8 = undefined;
    var len: usize = 0;
    /// 0: not known yet; 1: by lines (a terminal); 2: by blocks.
    var mode: u8 = 0;
    var lock: __ZyMutex = .{};
    const c_isatty = if (@import("builtin").os.tag == .windows)
        @extern(*const fn (c_int) callconv(.c) c_int, .{ .name = "_isatty" })
    else
        std.c.isatty;
    fn flushLocked() void {
        if (len == 0) return;
        __zy_write_fd(1, buf[0..len]);
        len = 0;
    }
};
fn __zy_stdout_flush() void {
    __ZyStdout.lock.lock();
    defer __ZyStdout.lock.unlock();
    __ZyStdout.flushLocked();
}
fn __zy_write_stdout(bytes: []const u8) void {
    if (comptime __zy_has_stream_redirect) if (__zy_stream_redirect[1]) |r| return __zy_stream_write(r, bytes);
    // (WebAssembly writes through its host as it goes: by lines.)
    if (comptime @import("builtin").cpu.arch.isWasm()) return __zy_write_fd(1, bytes);
    const S = __ZyStdout;
    S.lock.lock();
    defer S.lock.unlock();
    if (S.mode == 0) S.mode = if (S.c_isatty(1) != 0) 1 else 2;
    if (S.len + bytes.len > S.buf.len) {
        S.flushLocked();
        if (bytes.len >= S.buf.len) return __zy_write_fd(1, bytes);
    }
    @memcpy(S.buf[S.len .. S.len + bytes.len], bytes);
    S.len += bytes.len;
    if (S.mode == 1 and std.mem.indexOfScalar(u8, bytes, '\n') != null) S.flushLocked();
}
/// `sys.stdout = obj` / `sys.stderr = obj`: the object printing writes to
/// (null: the real stream).
var __zy_stream_redirect = [3]?ZyAny{ null, null, null };
fn __zy_sys_set_stream(fd: u8, v: ZyAny) void {
    // The program's own stream object back in place: no redirection.
    if (v == .obj and v.obj.vt == __zy_obj_vt(__ZyFile)) {
        const f: *__ZyFile = @ptrCast(@alignCast(v.obj.ptr));
        if (f.fd == fd) {
            __zy_stream_redirect[fd] = null;
            return;
        }
    }
    __zy_stream_redirect[fd] = v;
}
fn __zy_stream_write(r: ZyAny, bytes: []const u8) void {
    // Copied: the printing buffer is reused after this call.
    const arg = [_]ZyAny{ZyAny.from(__zy_str_dupe(bytes))};
    if (comptime @hasDecl(@This(), "__zy_meth_call")) {
        if (__zy_meth_call(r, "write", &arg) catch __zy_unhandled()) |_| return;
    }
    _ = __zy_dyn_callmethod(r, "write", .{arg[0]}, ZyAny.fromNone());
}

