//! El runtime del playground: lo que el wasm generado por el backend propio
//! (`src/wasmgen/gen.zig`) importa de `zyplay.wasm`. Vive en la misma
//! memoria: los textos y las listas son direcciones (i32) en ella.
//!
//! La memoria no se libera: un programa del playground dura segundos, y el
//! módulo entero se tira al terminar.
const std = @import("std");

// ── Lo que da JavaScript ──────────────────────────────────────────────────
extern "env" fn js_write(ptr: [*]const u8, len: usize) void;
/// Lanza una excepción de JavaScript: no vuelve (deshace la pila de wasm).
extern "env" fn js_raise(ptr: [*]const u8, len: usize) noreturn;

var heap_state = std.heap.ArenaAllocator.init(std.heap.wasm_allocator);
pub const A = heap_state.allocator();

/// Tira todo lo reservado por el programa anterior.
pub fn reset() void {
    _ = heap_state.reset(.free_all);
    out_len = 0;
}

pub fn raise(comptime kind: []const u8, msg: []const u8) noreturn {
    flush();
    const t = std.fmt.allocPrint(A, kind ++ ": {s}", .{msg}) catch kind;
    js_raise(t.ptr, t.len);
}

// ── Salida ────────────────────────────────────────────────────────────────
var out_buf: [8192]u8 = undefined;
var out_len: usize = 0;
/// Mientras se arma `str(x)`, lo que se escribiría a la salida va aquí.
var capture: ?*std.ArrayList(u8) = null;
fn put(s: []const u8) void {
    if (capture) |c| {
        c.appendSlice(A, s) catch raise("MemoryError", "out of memory");
        return;
    }
    if (out_len + s.len > out_buf.len) flush();
    if (s.len > out_buf.len) {
        js_write(s.ptr, s.len);
        return;
    }
    @memcpy(out_buf[out_len..][0..s.len], s);
    out_len += s.len;
}
pub fn flush() void {
    if (out_len > 0) js_write(&out_buf, out_len);
    out_len = 0;
}

// ── Textos: [len: u32][bytes] ─────────────────────────────────────────────
pub const Str = extern struct { len: u32, ptr: [*]const u8 };
pub fn str(h: u32) []const u8 {
    if (h == 0) return "None";
    const s: *const Str = @ptrFromInt(h);
    return s.ptr[0..s.len];
}
pub fn mkStr(bytes: []const u8) u32 {
    const s = A.create(Str) catch raise("MemoryError", "out of memory");
    s.* = .{ .len = @intCast(bytes.len), .ptr = bytes.ptr };
    return @intFromPtr(s);
}
fn dupStr(bytes: []const u8) u32 {
    return mkStr(A.dupe(u8, bytes) catch raise("MemoryError", "out of memory"));
}

// ── Listas: elementos de 1 (bool), 4 (handles) u 8 (int, float) bytes ────
pub const List = extern struct { len: u32, cap: u32, esize: u32, data: [*]u8 };
fn list(h: u32) *List {
    return @ptrFromInt(h);
}
pub fn listNew(esize: u32, n: u32) u32 {
    const l = A.create(List) catch raise("MemoryError", "out of memory");
    const cap = @max(n, 4);
    const d = A.alloc(u8, @as(usize, cap) * esize) catch raise("MemoryError", "out of memory");
    @memset(d, 0);
    l.* = .{ .len = n, .cap = cap, .esize = esize, .data = d.ptr };
    return @intFromPtr(l);
}
fn grow(l: *List, need: u32) void {
    if (need <= l.cap) return;
    const cap = @max(need, l.cap * 2);
    const d = A.alloc(u8, @as(usize, cap) * l.esize) catch raise("MemoryError", "out of memory");
    @memcpy(d[0 .. @as(usize, l.len) * l.esize], l.data[0 .. @as(usize, l.len) * l.esize]);
    l.data = d.ptr;
    l.cap = cap;
}
inline fn rd(l: *List, i: usize) u64 {
    return switch (l.esize) {
        1 => l.data[i],
        4 => std.mem.readInt(u32, l.data[i * 4 ..][0..4], .little),
        else => std.mem.readInt(u64, l.data[i * 8 ..][0..8], .little),
    };
}
inline fn wr(l: *List, i: usize, v: u64) void {
    switch (l.esize) {
        1 => l.data[i] = @truncate(v),
        4 => std.mem.writeInt(u32, l.data[i * 4 ..][0..4], @truncate(v), .little),
        else => std.mem.writeInt(u64, l.data[i * 8 ..][0..8], v, .little),
    }
}
fn index(l: *List, idx0: i64) usize {
    var i = idx0;
    const n: i64 = l.len;
    if (i < 0) i += n;
    if (i < 0 or i >= n) raise("IndexError", "list index out of range");
    return @intCast(i);
}

// ── Formato de números como Python ────────────────────────────────────────
fn fmtInt(buf: []u8, v: i64) []const u8 {
    return std.fmt.bufPrint(buf, "{d}", .{v}) catch "?";
}
/// `repr(float)`: el más corto que vuelve al mismo valor, con `.0` si es
/// entero, `inf`/`nan`, y exponente como Python (`1e+16`, `1e-05`).
fn fmtFloat(buf: []u8, v: f64) []const u8 {
    if (std.math.isNan(v)) return "nan";
    if (std.math.isInf(v)) return if (v > 0) "inf" else "-inf";
    const av = @abs(v);
    if (av != 0 and (av >= 1e16 or av < 1e-4)) {
        // Notación científica: mantisa más corta + exponente de dos cifras.
        const s = std.fmt.bufPrint(buf, "{e}", .{v}) catch return "?";
        const e = std.mem.indexOfScalar(u8, s, 'e') orelse return s;
        var mant = s[0..e];
        if (std.mem.endsWith(u8, mant, ".0")) mant = mant[0 .. mant.len - 2];
        const ex = std.fmt.parseInt(i32, s[e + 1 ..], 10) catch 0;
        var tmp: [48]u8 = undefined;
        const r = std.fmt.bufPrint(&tmp, "{s}e{s}{d:0>2}", .{ mant, if (ex < 0) "-" else "+", @abs(ex) }) catch return "?";
        @memcpy(buf[0..r.len], r);
        return buf[0..r.len];
    }
    const s = std.fmt.bufPrint(buf, "{d}", .{v}) catch return "?";
    if (std.mem.indexOfAny(u8, s, ".e") == null) {
        buf[s.len] = '.';
        buf[s.len + 1] = '0';
        return buf[0 .. s.len + 2];
    }
    return s;
}

// ── Exportado al código generado ──────────────────────────────────────────
// Tipos de elemento para imprimir listas: 0 int, 1 float, 2 bool, 3 str,
// 4 None, 5 lista de enteros, 6 lista de floats...
pub const K_INT = 0;
pub const K_FLOAT = 1;
pub const K_BOOL = 2;
pub const K_STR = 3;
pub const K_NONE = 4;

fn putValue(bits: u64, kind: u32, in_list: bool) void {
    var buf: [64]u8 = undefined;
    switch (kind) {
        K_INT => put(fmtInt(&buf, @bitCast(bits))),
        K_FLOAT => put(fmtFloat(&buf, @bitCast(bits))),
        K_BOOL => put(if (bits != 0) "True" else "False"),
        K_STR => {
            if (in_list) putRepr(str(@truncate(bits))) else put(str(@truncate(bits)));
        },
        K_NONE => put("None"),
        else => {
            // Lista (anidada `kind - 5` niveles; el tipo de dentro en el resto).
            const h: u32 = @truncate(bits);
            const l = list(h);
            put("[");
            for (0..l.len) |i| {
                if (i > 0) put(", ");
                putValue(rd(l, i), kind - 5, true);
            }
            put("]");
        },
    }
}
fn putRepr(s: []const u8) void {
    const q: u8 = if (std.mem.indexOfScalar(u8, s, '\'') != null and std.mem.indexOfScalar(u8, s, '"') == null) '"' else '\'';
    put(&.{q});
    for (s) |c| switch (c) {
        '\n' => put("\\n"),
        '\t' => put("\\t"),
        '\\' => put("\\\\"),
        else => if (c == q) {
            put("\\");
            put(&.{c});
        } else put(&.{c}),
    };
    put(&.{q});
}

export fn zy_out(bits: u64, kind: u32) void {
    putValue(bits, kind, false);
}
export fn zy_out_str(h: u32) void {
    put(str(h));
}
export fn zy_out_sep() void {
    put(" ");
}
export fn zy_out_nl() void {
    put("\n");
}

export fn zy_str_lit(ptr: [*]const u8, len: u32) u32 {
    return mkStr(ptr[0..len]);
}
export fn zy_str_concat(a: u32, b: u32) u32 {
    return mkStr(std.mem.concat(A, u8, &.{ str(a), str(b) }) catch raise("MemoryError", "out of memory"));
}
export fn zy_str_eq(a: u32, b: u32) u32 {
    return @intFromBool(std.mem.eql(u8, str(a), str(b)));
}
export fn zy_str_cmp(a: u32, b: u32) i32 {
    return switch (std.mem.order(u8, str(a), str(b))) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    };
}
export fn zy_str_len(a: u32) i64 {
    return @intCast(std.unicode.utf8CountCodepoints(str(a)) catch str(a).len);
}
export fn zy_str_repeat(a: u32, n: i64) u32 {
    if (n <= 0) return mkStr("");
    const s = str(a);
    const out = A.alloc(u8, s.len * @as(usize, @intCast(n))) catch raise("MemoryError", "out of memory");
    for (0..@intCast(n)) |k| @memcpy(out[k * s.len ..][0..s.len], s);
    return mkStr(out);
}
/// `str(x)`, `repr(x)` y los campos de una f-string (`spec` es el formato
/// tras `:`, 0 si no hay).
export fn zy_to_str(bits: u64, kind: u32, spec: u32) u32 {
    const sp = if (spec == 0) "" else str(spec);
    if (sp.len > 0) return formatSpec(bits, kind, sp);
    if (kind == K_STR) return @truncate(bits);
    var buf = std.ArrayList(u8).empty;
    const saved = capture;
    capture = &buf;
    putValue(bits, kind, false);
    capture = saved;
    return mkStr(buf.items);
}
fn formatSpec(bits: u64, kind: u32, sp: []const u8) u32 {
    // [[relleno]alineación][signo][,][0][ancho][.precisión][tipo]
    var i: usize = 0;
    var fill: u8 = ' ';
    var al: u8 = 0;
    if (sp.len >= 2 and std.mem.indexOfScalar(u8, "<>^", sp[1]) != null) {
        fill = sp[0];
        al = sp[1];
        i = 2;
    } else if (sp.len >= 1 and std.mem.indexOfScalar(u8, "<>^", sp[0]) != null) {
        al = sp[0];
        i = 1;
    }
    var plus = false;
    if (i < sp.len and sp[i] == '+') {
        plus = true;
        i += 1;
    }
    var comma = false;
    if (i < sp.len and sp[i] == '0') {
        fill = '0';
        if (al == 0) al = '=';
        i += 1;
    }
    var width: usize = 0;
    while (i < sp.len and std.ascii.isDigit(sp[i])) : (i += 1) width = width * 10 + (sp[i] - '0');
    if (i < sp.len and (sp[i] == ',' or sp[i] == '_')) {
        comma = true;
        i += 1;
    }
    var prec: ?usize = null;
    if (i < sp.len and sp[i] == '.') {
        i += 1;
        var p: usize = 0;
        while (i < sp.len and std.ascii.isDigit(sp[i])) : (i += 1) p = p * 10 + (sp[i] - '0');
        prec = p;
    }
    const ty: u8 = if (i < sp.len) sp[i] else 0;
    var body: []const u8 = undefined;
    var buf: [400]u8 = undefined;
    switch (kind) {
        K_INT => {
            const v: i64 = @bitCast(bits);
            body = switch (ty) {
                'x' => std.fmt.bufPrint(&buf, "{x}", .{v}) catch "?",
                'X' => std.fmt.bufPrint(&buf, "{X}", .{v}) catch "?",
                'b' => std.fmt.bufPrint(&buf, "{b}", .{v}) catch "?",
                'o' => std.fmt.bufPrint(&buf, "{o}", .{v}) catch "?",
                'f', 'e', '%' => fmtF(&buf, @floatFromInt(v), ty, prec orelse 6),
                else => std.fmt.bufPrint(&buf, "{d}", .{v}) catch "?",
            };
        },
        K_FLOAT => {
            const v: f64 = @bitCast(bits);
            body = if (ty == 0 and prec == null) fmtFloat(&buf, v) else fmtF(&buf, v, if (ty == 0) 'g' else ty, prec orelse 6);
        },
        else => body = str(zy_to_str(bits, kind, 0)),
    }
    if (comma) body = groupThousands(body);
    if (plus and body.len > 0 and body[0] != '-') body = std.mem.concat(A, u8, &.{ "+", body }) catch body;
    if (body.len >= width) return dupStr(body);
    const pad = width - body.len;
    const align_ = if (al == 0) @as(u8, if (kind == K_STR) '<' else '>') else al;
    var out = std.ArrayList(u8).empty;
    switch (align_) {
        '<' => {
            out.appendSlice(A, body) catch {};
            out.appendNTimes(A, fill, pad) catch {};
        },
        '^' => {
            out.appendNTimes(A, fill, pad / 2) catch {};
            out.appendSlice(A, body) catch {};
            out.appendNTimes(A, fill, pad - pad / 2) catch {};
        },
        '=' => {
            var b = body;
            if (b.len > 0 and (b[0] == '-' or b[0] == '+')) {
                out.append(A, b[0]) catch {};
                b = b[1..];
            }
            out.appendNTimes(A, fill, pad) catch {};
            out.appendSlice(A, b) catch {};
        },
        else => {
            out.appendNTimes(A, fill, pad) catch {};
            out.appendSlice(A, body) catch {};
        },
    }
    return mkStr(out.items);
}
fn fmtF(buf: []u8, v: f64, ty: u8, prec: usize) []const u8 {
    return switch (ty) {
        'e', 'E' => blk: {
            const s = std.fmt.bufPrint(buf, "{e:.[1]}", .{ v, prec }) catch break :blk "?";
            // Exponente con signo y dos cifras, como Python.
            const e = std.mem.indexOfScalar(u8, s, 'e') orelse break :blk s;
            const ex = std.fmt.parseInt(i32, s[e + 1 ..], 10) catch 0;
            break :blk std.fmt.allocPrint(A, "{s}e{s}{d:0>2}", .{ s[0..e], if (ex < 0) "-" else "+", @abs(ex) }) catch s;
        },
        '%' => std.fmt.allocPrint(A, "{d:.[1]}%", .{ v * 100, prec }) catch "?",
        'g' => blk: {
            const s = std.fmt.bufPrint(buf, "{d:.[1]}", .{ v, prec }) catch break :blk "?";
            break :blk s;
        },
        else => std.fmt.bufPrint(buf, "{d:.[1]}", .{ v, prec }) catch "?",
    };
}
fn groupThousands(s: []const u8) []const u8 {
    var neg = false;
    var d = s;
    if (d.len > 0 and d[0] == '-') {
        neg = true;
        d = d[1..];
    }
    const dot = std.mem.indexOfScalar(u8, d, '.') orelse d.len;
    var out = std.ArrayList(u8).empty;
    if (neg) out.append(A, '-') catch {};
    for (d[0..dot], 0..) |c, k| {
        if (k > 0 and (dot - k) % 3 == 0) out.append(A, ',') catch {};
        out.append(A, c) catch {};
    }
    out.appendSlice(A, d[dot..]) catch {};
    return out.items;
}

// Enteros: lo que en wasm cuesta más que una instrucción.
export fn zy_overflow() noreturn {
    raise("OverflowError", "integer result does not fit in 64 bits (the browser playground uses 64-bit integers; install Zython for arbitrary precision)");
}
export fn zy_zerodiv() noreturn {
    raise("ZeroDivisionError", "division by zero");
}
export fn zy_ipow(b: i64, e: i64) i64 {
    if (e < 0) raise("ValueError", "negative exponent for an integer power");
    var r: i64 = 1;
    var base = b;
    var k = e;
    while (k > 0) : (k >>= 1) {
        if (k & 1 != 0) r = std.math.mul(i64, r, base) catch zy_overflow();
        if (k > 1) base = std.math.mul(i64, base, base) catch zy_overflow();
    }
    return r;
}
export fn zy_fpow(b: f64, e: f64) f64 {
    return std.math.pow(f64, b, e);
}
export fn zy_fmod(a: f64, b: f64) f64 {
    if (b == 0) raise("ZeroDivisionError", "division by zero");
    const r = @rem(a, b);
    return if (r != 0 and (r < 0) != (b < 0)) r + b else r;
}
export fn zy_float_to_int(v: f64) i64 {
    if (std.math.isNan(v)) raise("ValueError", "cannot convert float NaN to integer");
    if (@abs(v) >= 9.2e18) zy_overflow();
    return @intFromFloat(@trunc(v));
}
export fn zy_parse_int(h: u32) i64 {
    const s = std.mem.trim(u8, str(h), " \t\n");
    return std.fmt.parseInt(i64, s, 10) catch
        raise("ValueError", std.fmt.allocPrint(A, "invalid literal for int() with base 10: '{s}'", .{s}) catch "invalid literal");
}
export fn zy_parse_float(h: u32) f64 {
    const s = std.mem.trim(u8, str(h), " \t\n");
    return std.fmt.parseFloat(f64, s) catch
        raise("ValueError", std.fmt.allocPrint(A, "could not convert string to float: '{s}'", .{s}) catch "could not convert");
}
export fn zy_fsin(v: f64) f64 {
    return @sin(v);
}
export fn zy_fcos(v: f64) f64 {
    return @cos(v);
}
export fn zy_fexp(v: f64) f64 {
    return @exp(v);
}
export fn zy_flog(v: f64) f64 {
    if (v <= 0) raise("ValueError", "math domain error");
    return @log(v);
}

// Listas.
export fn zy_list_new(esize: u32, n: u32) u32 {
    return listNew(esize, n);
}
export fn zy_list_len(h: u32) i64 {
    return list(h).len;
}
export fn zy_list_get(h: u32, i: i64) u64 {
    const l = list(h);
    return rd(l, index(l, i));
}
export fn zy_list_set(h: u32, i: i64, v: u64) void {
    const l = list(h);
    wr(l, index(l, i), v);
}
/// Sin comprobar límites (el generador ya sabe que está dentro).
export fn zy_list_at(h: u32, i: u32) u64 {
    return rd(list(h), i);
}
export fn zy_list_push(h: u32, v: u64) void {
    const l = list(h);
    grow(l, l.len + 1);
    wr(l, l.len, v);
    l.len += 1;
}
export fn zy_list_pop(h: u32) u64 {
    const l = list(h);
    if (l.len == 0) raise("IndexError", "pop from empty list");
    l.len -= 1;
    return rd(l, l.len);
}
/// `[x] * n` y `xs * n`.
export fn zy_list_repeat(h: u32, n: i64) u32 {
    const l = list(h);
    const k: u32 = if (n <= 0) 0 else @intCast(n);
    const r = listNew(l.esize, l.len * k);
    const rl = list(r);
    const bytes = @as(usize, l.len) * l.esize;
    if (l.len == 1 and l.esize == 1) {
        @memset(rl.data[0..k], l.data[0]);
    } else for (0..k) |j| @memcpy(rl.data[j * bytes ..][0..bytes], l.data[0..bytes]);
    return r;
}
export fn zy_list_concat(a: u32, b: u32) u32 {
    const x = list(a);
    const y = list(b);
    const r = listNew(x.esize, x.len + y.len);
    const rl = list(r);
    @memcpy(rl.data[0 .. @as(usize, x.len) * x.esize], x.data[0 .. @as(usize, x.len) * x.esize]);
    @memcpy(rl.data[@as(usize, x.len) * x.esize ..][0 .. @as(usize, y.len) * y.esize], y.data[0 .. @as(usize, y.len) * y.esize]);
    return r;
}
const NOBOUND: i64 = std.math.minInt(i64);
/// Los índices de `xs[lo:hi:step]` ya normalizados (NOBOUND = omitido).
fn sliceIdx(n: i64, lo0: i64, hi0: i64, step: i64) struct { lo: i64, hi: i64, count: usize } {
    if (step == 0) raise("ValueError", "slice step cannot be zero");
    var lo: i64 = undefined;
    var hi: i64 = undefined;
    if (step > 0) {
        lo = if (lo0 == NOBOUND) 0 else if (lo0 < 0) @max(lo0 + n, 0) else @min(lo0, n);
        hi = if (hi0 == NOBOUND) n else if (hi0 < 0) @max(hi0 + n, 0) else @min(hi0, n);
        const c: usize = if (hi > lo) @intCast(@divFloor(hi - lo - 1, step) + 1) else 0;
        return .{ .lo = lo, .hi = hi, .count = c };
    }
    lo = if (lo0 == NOBOUND) n - 1 else if (lo0 < 0) @max(lo0 + n, -1) else @min(lo0, n - 1);
    hi = if (hi0 == NOBOUND) -1 else if (hi0 < 0) @max(hi0 + n, -1) else @min(hi0, n - 1);
    const c: usize = if (lo > hi) @intCast(@divFloor(lo - hi - 1, -step) + 1) else 0;
    return .{ .lo = lo, .hi = hi, .count = c };
}
export fn zy_list_slice(h: u32, lo: i64, hi: i64, step: i64) u32 {
    const l = list(h);
    const s = sliceIdx(l.len, lo, hi, step);
    const r = listNew(l.esize, @intCast(s.count));
    const rl = list(r);
    var i = s.lo;
    for (0..s.count) |k| {
        wr(rl, k, rd(l, @intCast(i)));
        i += step;
    }
    return r;
}
export fn zy_list_slice_set(h: u32, lo: i64, hi: i64, step: i64, src: u32) void {
    const l = list(h);
    const v = list(src);
    const s = sliceIdx(l.len, lo, hi, step);
    if (step == 1) {
        // Cambia el tamaño si hace falta, como en Python.
        const a: usize = @intCast(s.lo);
        const b: usize = @intCast(@max(s.hi, s.lo));
        const tail = l.len - b;
        const nl: u32 = @intCast(a + v.len + tail);
        grow(l, nl);
        const es = l.esize;
        std.mem.copyBackwards(u8, l.data[(a + v.len) * es ..][0 .. tail * es], l.data[b * es ..][0 .. tail * es]);
        for (0..v.len) |k| wr(l, a + k, rd(v, k));
        l.len = nl;
        return;
    }
    if (v.len != s.count) raise("ValueError", std.fmt.allocPrint(A, "attempt to assign sequence of size {d} to extended slice of size {d}", .{ v.len, s.count }) catch "size mismatch");
    var i = s.lo;
    if (l.esize == 1 and v.len > 0) {
        // `sieve[i*i::i] = [False] * n`: el caso de la criba, sin conversiones.
        var all_same = true;
        const b0 = v.data[0];
        for (v.data[0..v.len]) |x| if (x != b0) {
            all_same = false;
            break;
        };
        if (all_same) {
            const st: usize = @intCast(step);
            if (step > 0) {
                var p: usize = @intCast(s.lo);
                for (0..s.count) |_| {
                    l.data[p] = b0;
                    p += st;
                }
                return;
            }
        }
    }
    for (0..s.count) |k| {
        wr(l, @intCast(i), rd(v, k));
        i += step;
    }
}
export fn zy_list_index_of(h: u32, v: u64, kind: u32) i64 {
    const l = list(h);
    for (0..l.len) |i| if (eqBits(rd(l, i), v, kind)) return @intCast(i);
    return -1;
}
fn eqBits(a: u64, b: u64, kind: u32) bool {
    return switch (kind) {
        K_FLOAT => @as(f64, @bitCast(a)) == @as(f64, @bitCast(b)),
        K_STR => std.mem.eql(u8, str(@truncate(a)), str(@truncate(b))),
        else => a == b,
    };
}
export fn zy_list_reverse(h: u32) void {
    const l = list(h);
    var i: usize = 0;
    var j: usize = l.len;
    while (i + 1 < j) {
        j -= 1;
        const t = rd(l, i);
        wr(l, i, rd(l, j));
        wr(l, j, t);
        i += 1;
    }
}
export fn zy_list_sort(h: u32, kind: u32, rev: u32) void {
    const l = list(h);
    const n = l.len;
    const tmp = A.alloc(u64, n) catch raise("MemoryError", "out of memory");
    for (0..n) |i| tmp[i] = rd(l, i);
    const Ctx = struct {
        kind: u32,
        fn lt(c: @This(), a: u64, b: u64) bool {
            return switch (c.kind) {
                K_FLOAT => @as(f64, @bitCast(a)) < @as(f64, @bitCast(b)),
                K_STR => std.mem.order(u8, str(@truncate(a)), str(@truncate(b))) == .lt,
                K_BOOL => a < b,
                else => @as(i64, @bitCast(a)) < @as(i64, @bitCast(b)),
            };
        }
    };
    std.sort.pdq(u64, tmp, Ctx{ .kind = kind }, Ctx.lt);
    if (rev != 0) std.mem.reverse(u64, tmp);
    for (0..n) |i| wr(l, i, tmp[i]);
}
/// `sep.join(xs)` con una lista de textos.
export fn zy_str_join(sep: u32, h: u32) u32 {
    const l = list(h);
    var out = std.ArrayList(u8).empty;
    for (0..l.len) |i| {
        if (i > 0) out.appendSlice(A, str(sep)) catch {};
        out.appendSlice(A, str(@truncate(rd(l, i)))) catch {};
    }
    return mkStr(out.items);
}
export fn zy_str_upper(h: u32) u32 {
    const s = A.dupe(u8, str(h)) catch raise("MemoryError", "out of memory");
    for (s) |*c| c.* = std.ascii.toUpper(c.*);
    return mkStr(s);
}
export fn zy_str_lower(h: u32) u32 {
    const s = A.dupe(u8, str(h)) catch raise("MemoryError", "out of memory");
    for (s) |*c| c.* = std.ascii.toLower(c.*);
    return mkStr(s);
}
/// El carácter `i` (por código, no por byte) de un texto, como texto.
export fn zy_str_at(h: u32, idx0: i64) u32 {
    const s = str(h);
    const n = zy_str_len(h);
    var i = idx0;
    if (i < 0) i += n;
    if (i < 0 or i >= n) raise("IndexError", "string index out of range");
    var it = std.unicode.Utf8View.initUnchecked(s).iterator();
    var k: i64 = 0;
    while (it.nextCodepointSlice()) |cp| : (k += 1) if (k == i) return mkStr(cp);
    return mkStr("");
}
/// Un entero de 128 bits (la suma de `print(sum(...))`).
export fn zy_out_i128(hi: i64, lo: i64) void {
    const v: i128 = (@as(i128, hi) << 64) | @as(i128, @as(u64, @bitCast(lo)));
    var buf: [48]u8 = undefined;
    put(std.fmt.bufPrint(&buf, "{d}", .{v}) catch "?");
}
/// `len(range(a, b, c))`.
export fn zy_range_len(a: i64, b: i64, c: i64) i64 {
    if (c == 0) raise("ValueError", "range() arg 3 must not be zero");
    if (c > 0) return if (b > a) @intCast(@divFloor(@as(i128, b) - a - 1, c) + 1) else 0;
    return if (a > b) @intCast(@divFloor(@as(i128, a) - b - 1, -c) + 1) else 0;
}
/// `xs[lo:hi:step] = [v] * n`: se rellena en el sitio (sin la lista de n).
export fn zy_list_slice_fill(h: u32, lo: i64, hi: i64, step: i64, v: u64, n: i64) void {
    const l = list(h);
    const s = sliceIdx(l.len, lo, hi, step);
    if (step != 1 and n != s.count) raise("ValueError", std.fmt.allocPrint(A, "attempt to assign sequence of size {d} to extended slice of size {d}", .{ n, s.count }) catch "size mismatch");
    if (step == 1 and n != s.count) {
        // Cambia de tamaño: como una asignación normal.
        const tmp = listNew(l.esize, @intCast(@max(n, 0)));
        for (0..@intCast(@max(n, 0))) |k| wr(list(tmp), k, v);
        zy_list_slice_set(h, lo, hi, step, tmp);
        return;
    }
    var i = s.lo;
    if (l.esize == 1 and step > 0) {
        const b: u8 = @truncate(v);
        var p: usize = @intCast(s.lo);
        const st: usize = @intCast(step);
        for (0..s.count) |_| {
            l.data[p] = b;
            p += st;
        }
        return;
    }
    for (0..s.count) |_| {
        wr(l, @intCast(i), v);
        i += step;
    }
}
export fn zy_assert_fail(msg: u32) noreturn {
    raise("AssertionError", if (msg == 0) "" else str(msg));
}
/// Lo que quede en el búfer de salida, a JavaScript (al terminar `run`).
export fn zy_flush() void {
    flush();
}
