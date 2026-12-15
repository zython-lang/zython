// ---- runtime/13_list_slices.zig ----
// List slice `xs[lo:hi:step]`: a fresh ZyList over the clamped range with
fn __zy_list_slice(xs: anytype, lo: i64, hi: i64, step: i64) @TypeOf(xs) {
    return __zy_list_slice_try(xs, lo, hi, step) catch __zy_unhandled();
}
/// The slice, or Python's TypeError of a deque (it takes no slice) and
/// ValueError of a zero step, where the program catches them
/// (exceptions.zig `listSliceRaises`).
fn __zy_list_slice_try(xs: anytype, lo: i64, hi: i64, step: i64) __zy_RErr!@TypeOf(xs) {
    const L = @TypeOf(xs);
    const len: i64 = @intCast(xs.items.items.len);
    var out = L.init();
    // El corte de una tupla es una tupla.
    if (comptime @hasField(L, "is_tuple")) out.is_tuple = xs.is_tuple;
    // A deque takes no slice.
    if (comptime @hasField(L, "is_deque")) if (xs.is_deque) return __zy_raise(__ZY_TYPE_ERROR, "sequence index must be integer, not 'slice'");
    if (step == 0) return __zy_raise(__ZY_VALUE_ERROR, "slice step cannot be zero");
    if (step < 0) {
        var l_init: i64 = if (lo == std.math.maxInt(i64)) len - 1 else lo;
        var h_init: i64 = if (hi == std.math.minInt(i64)) -1 else hi;
        // Clamp real (non-sentinel) values; sentinel -1 means "include 0".
        if (l_init < 0 and l_init != -1) l_init += len;
        if (l_init < -1) l_init = -1;
        if (l_init >= len) l_init = len - 1;
        if (h_init < 0 and h_init != -1) h_init += len;
        if (h_init < -1) h_init = -1;
        if (h_init >= len) h_init = len - 1;
        var i: i64 = l_init;
        while (i > h_init) : (i += step) out.append(xs.items.items[@intCast(i)]);
        return out;
    }
    var l = if (lo == std.math.maxInt(i64)) 0 else lo;
    var h = if (hi == std.math.minInt(i64) or hi > len) len else hi;
    if (l < 0) l += len;
    if (h < 0) h += len;
    if (l < 0) l = 0;
    if (h > len) h = len;
    if (l > h) l = h;
    var i: i64 = l;
    while (i < h) : (i += step) out.append(xs.items.items[@intCast(i)]);
    return out;
}

/// `del xs[lo:hi:step]`: quita las casillas que devolvería `xs[lo:hi:step]`
/// (mismos límites por defecto y mismo recorte) y compacta en su sitio.
fn __zy_list_delslice(xs: anytype, lo: i64, hi: i64, step: i64) void {
    const items = xs.items.items;
    const len: i64 = @intCast(items.len);
    if (step == 0) @panic("ValueError: slice step cannot be zero");
    if (len == 0) return;
    const gone = __zy_coll_alloc().alloc(bool, items.len) catch @panic("MemoryError");
    defer __zy_coll_alloc().free(gone);
    @memset(gone, false);
    if (step < 0) {
        var l_init: i64 = if (lo == std.math.maxInt(i64)) len - 1 else lo;
        var h_init: i64 = if (hi == std.math.minInt(i64)) -1 else hi;
        if (l_init < 0 and l_init != -1) l_init += len;
        if (l_init < -1) l_init = -1;
        if (l_init >= len) l_init = len - 1;
        if (h_init < 0 and h_init != -1) h_init += len;
        if (h_init < -1) h_init = -1;
        if (h_init >= len) h_init = len - 1;
        var i: i64 = l_init;
        while (i > h_init) : (i += step) gone[@intCast(i)] = true;
    } else {
        var l = if (lo == std.math.maxInt(i64)) 0 else lo;
        var h = if (hi == std.math.minInt(i64) or hi > len) len else hi;
        if (l < 0) l += len;
        if (h < 0) h += len;
        if (l < 0) l = 0;
        if (h > len) h = len;
        if (l > h) l = h;
        var i: i64 = l;
        while (i < h) : (i += step) gone[@intCast(i)] = true;
    }
    var k: usize = 0;
    for (items, 0..) |e, i| {
        if (gone[i]) continue;
        items[k] = e;
        k += 1;
    }
    xs.items.items.len = k;
}

// List slice assignment `xs[lo:hi] = repl`: replace the clamped range
// [lo, hi) of xs with the elements of repl, growing or shrinking xs as
// needed (Python slice assignment semantics, no step). Rebuilds the
// backing buffer to keep the implementation simple and correct.
/// `xs[lo:hi:paso] = repl` con paso distinto de 1: casilla a casilla, en
/// su sitio (quien comparta la lista ve el cambio), y del mismo tamaño
/// que la rebanada, como exige Python.
/// `[v] * n` como valor de una asignación a rebanada (ver
/// `__zy_list_setslice_step_try`).
fn __ZyRepeatT(comptime T: type) type {
    return struct { v: T, n: i64, const __zy_repeat = true; };
}
fn __zy_repeat_of(v: anytype, n: i64) __ZyRepeatT(@TypeOf(v)) {
    return .{ .v = v, .n = n };
}
fn __zy_list_setslice_step(xs: anytype, lo: ?i64, hi: ?i64, step: i64, repl: anytype) void {
    __zy_list_setslice_step_try(xs, lo, hi, step, repl) catch __zy_unhandled();
}
/// Las casillas de `[lo:hi:step]` sobre `len` elementos: la primera y
/// cuántas son (`step` distinto de cero).
fn __zy_ext_slice(len: i64, lo: ?i64, hi: ?i64, step: i64) struct { start: i64, count: i64 } {
    var start: i64 = undefined;
    var stop: i64 = undefined;
    if (step > 0) {
        start = lo orelse 0;
        stop = hi orelse len;
        if (start < 0) start = @max(0, start + len);
        if (stop < 0) stop = @max(0, stop + len);
        start = @min(start, len);
        stop = @min(stop, len);
    } else {
        start = lo orelse len - 1;
        stop = hi orelse -1 - len; // antes del primero
        if (start < 0) start = @max(-1, start + len);
        if (stop < 0) stop = @max(-1, stop + len);
        start = @min(start, len - 1);
        stop = @min(stop, len - 1);
    }
    const count: i64 = if (step > 0)
        (if (stop > start) @divFloor(stop - start + step - 1, step) else 0)
    else
        (if (start > stop) @divFloor(start - stop - step - 1, -step) else 0);
    return .{ .start = start, .count = count };
}
fn __zy_list_setslice_step_try(xs: anytype, lo: ?i64, hi: ?i64, step: i64, repl: anytype) __zy_RErr!void {
    if (step == 0) return __zy_raise(__ZY_VALUE_ERROR, "slice step cannot be zero");
    const es = __zy_ext_slice(@intCast(xs.items.items.len), lo, hi, step);
    const start = es.start;
    const count = es.count;
    // `xs[a::k] = [v] * n`: se rellena, sin construir la lista de n.
    if (comptime @hasDecl(@TypeOf(repl), "__zy_repeat")) {
        const rn = @max(repl.n, 0);
        if (rn != count) {
            var buf: [128]u8 = undefined;
            const m = std.fmt.bufPrint(&buf, "attempt to assign sequence of size {d} to extended slice of size {d}", .{ rn, count }) catch "";
            return __zy_raise(__ZY_VALUE_ERROR, __zy_str_alloc().dupe(u8, m) catch m);
        }
        const d = xs.items.items;
        var p: i64 = start;
        var k: i64 = 0;
        while (k < count) : (k += 1) {
            d[@intCast(p)] = repl.v;
            p += step;
        }
        return;
    }
    const src = repl.items.items;
    if (@as(i64, @intCast(src.len)) != count) {
        var buf: [128]u8 = undefined;
        const m = std.fmt.bufPrint(&buf, "attempt to assign sequence of size {d} to extended slice of size {d}", .{ src.len, count }) catch "";
        return __zy_raise(__ZY_VALUE_ERROR, __zy_str_alloc().dupe(u8, m) catch m);
    }
    var k: i64 = 0;
    while (k < count) : (k += 1) xs.items.items[@intCast(start + k * step)] = __zy_conv_as(@TypeOf(xs.items.items[0]), src[@intCast(k)]);
}
/// `xs[s] = repl` with `s` a slice object; `repl` is any iterable, its items
/// converted to the list's element type.
fn __zy_list_setslice_obj(xs: anytype, s: ZySlice, repl: anytype) void {
    const E = @typeInfo(@TypeOf(xs.items.items)).pointer.child;
    var r = ZyList(E).init();
    const R = @TypeOf(repl);
    // (Any other iterable, an object of the program with `__iter__`: its
    // items.)
    const src = if (comptime R == ZyAny) repl.iterSlice() else if (comptime @typeInfo(R) == .@"struct" and @hasDecl(R, "slice")) @constCast(&repl).slice() else __zy_as_slice(repl);
    for (src) |x| {
        const X = @TypeOf(x);
        r.append(if (comptime X == E) x else if (comptime E == ZyAny) ZyAny.from(x) else if (comptime X == ZyAny) __zy_dyn_as(E, x) else x);
    }
    const step = s.step orelse 1;
    if (step == 1) {
        __zy_list_setslice(xs, s.start orelse 0, s.stop orelse std.math.maxInt(i64), r);
    } else {
        __zy_list_setslice_step(xs, s.start, s.stop, step, r);
    }
}
/// `x[lo:hi] = repl` with `x` a dynamic value: a list's items replaced.
/// A slice bound as given (`xs[a:b]`): None, or an optional holding None,
/// is no bound (`absent`, the sentinel the slicers read as their default).
fn __zy_slice_bound(x: anytype, absent: i64) i64 {
    const T = @TypeOf(x);
    if (comptime T == @TypeOf(null) or T == void) return absent;
    if (comptime @typeInfo(T) == .optional) return if (x) |v| __zy_slice_bound(v, absent) else absent;
    if (comptime T == ZyAny) return if (x == .none) absent else __zy_slice_idx(x.asZyInt());
    return __zy_slice_idx(x);
}
/// A bound written in a slice, as CPython takes it (`_PyEval_SliceIndex`):
/// any int, saturated. Every value past the ends cuts the same, so it is
/// kept off `minInt`/`maxInt`, which stand for a bound not written
/// (`b[sys.maxsize:]` is empty, not the whole).
fn __zy_slice_idx(x: anytype) i64 {
    const T = @TypeOf(x);
    const lo: i64 = std.math.minInt(i64) + 1;
    const hi: i64 = std.math.maxInt(i64) - 1;
    if (comptime T == ZyInt) {
        if (x.isBig()) return if (x.lt(ZyInt.fromI64(0))) lo else hi;
        return std.math.clamp(x.small(), lo, hi);
    }
    if (comptime T == comptime_int) return comptime std.math.clamp(x, lo, hi);
    if (comptime @typeInfo(T) == .int and @bitSizeOf(T) < 64) return __zy_i64(x);
    if (comptime @typeInfo(T) == .int) return @intCast(std.math.clamp(x, lo, hi));
    return std.math.clamp(__zy_i64(x), lo, hi);
}
fn __zy_any_setslice(x: ZyAny, lo: i64, hi: i64, repl: anytype) void {
    // A typed container by reference: on its items, put back in it.
    if (x == .obj) if (x.obj.vt.view) |vw| {
        const s = vw.snapshot(x.obj.ptr);
        __zy_any_setslice(s, lo, hi, repl);
        return vw.writeback(x.obj.ptr, s) catch __zy_unhandled();
    };
    // An array of `math`: through the object's `__setitem__`.
    if (comptime @typeInfo(@TypeOf(repl)) == .@"struct" and @hasDecl(@TypeOf(repl), "ndim")) {
        if (x == .obj) if (x.obj.vt.setitem) |si| return si(x.obj.ptr, ZyAny.from(__zy_slice_obj2(lo, hi)), ZyAny.from(repl)) catch __zy_unhandled();
        @panic("TypeError: object does not support slice assignment");
    }
    // A bytearray: its bytes, in place.
    if (x.bytesKind() == 2) return __zy_bytearray_setslice(@as(*ZyBytearray, @ptrCast(@alignCast(x.obj.ptr))).*, lo, hi, repl);
    // An object of a subclass of `list` (or `bytearray`): its value, in place.
    if (x == .obj) if (x.obj.vt.value) |val| return __zy_any_setslice(val(x.obj.ptr), lo, hi, repl);
    if (x != .list) @panic("TypeError: object does not support slice assignment");
    var items = ZyList(ZyAny).init();
    if (comptime __zy_isProgramObj(@TypeOf(repl))) {
        for (ZyAny.from(repl).iterSlice()) |v| items.append(v);
    } else for (__zy_as_slice(repl)) |v| items.append(ZyAny.from(v));
    __zy_list_setslice(x.asList(), lo, hi, items);
}
fn __zy_any_setslice_step(x: ZyAny, lo: ?i64, hi: ?i64, step: i64, repl: anytype) void {
    __zy_any_setslice_step_try(x, lo, hi, step, repl) catch __zy_unhandled();
}
fn __zy_any_setslice_step_try(x: ZyAny, lo: ?i64, hi: ?i64, step: i64, repl: anytype) __zy_RErr!void {
    if (x == .obj) if (x.obj.vt.view) |vw| {
        const s = vw.snapshot(x.obj.ptr);
        try __zy_any_setslice_step_try(s, lo, hi, step, repl);
        return vw.writeback(x.obj.ptr, s);
    };
    if (x.bytesKind() == 2) return __zy_bytearray_setslice_step_try(@as(*ZyBytearray, @ptrCast(@alignCast(x.obj.ptr))).*, lo, hi, step, repl);
    if (x == .obj) if (x.obj.vt.value) |val| return __zy_any_setslice_step_try(val(x.obj.ptr), lo, hi, step, repl);
    if (x == .obj) if (x.obj.vt.setitem) |si| {
        return si(x.obj.ptr, ZyAny.from(ZySlice{ .start = lo, .stop = hi, .step = step }), ZyAny.from(repl));
    };
    if (x != .list) return __zy_raise(__ZY_TYPE_ERROR, "object does not support slice assignment");
    var items = ZyList(ZyAny).init();
    if (comptime __zy_isProgramObj(@TypeOf(repl))) {
        for (ZyAny.from(repl).iterSlice()) |v| items.append(v);
    } else for (__zy_as_slice(repl)) |v| items.append(ZyAny.from(v));
    return __zy_list_setslice_step_try(x.asList(), lo, hi, step, items);
}
/// Whether a value of type `T` is an object of a class of the program (by
/// pointer or by value), not a container of the runtime.
fn __zy_isProgramObj(comptime T: type) bool {
    const P = if (@typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) @typeInfo(T).pointer.child else T;
    return @typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_mro");
}
fn __zy_list_setslice(xs: anytype, lo: i64, hi: i64, repl: anytype) void {
    // Not a list of the runtime (an object of a subclass of `list`, any
    // other iterable): its items, as a dynamic value gives them.
    if (comptime __zy_isProgramObj(@TypeOf(repl)))
        return __zy_list_setslice(xs, lo, hi, ZyAny.from(repl));
    // The items of a value of any type (an iterable): as the list's.
    if (comptime @TypeOf(repl) == ZyAny) {
        const E = @typeInfo(@TypeOf(xs.items.items)).pointer.child;
        var conv = ZyList(E).init();
        for (repl.iterSlice()) |x| conv.append(__zy_conv_as(E, x));
        return __zy_list_setslice(xs, lo, hi, conv);
    }
    // Items of another type into a list of dynamic values: boxed first.
    {
        const E0 = @typeInfo(@TypeOf(xs.items.items)).pointer.child;
        const R0 = @typeInfo(@TypeOf(repl.items.items)).pointer.child;
        if (comptime E0 != R0 and E0 == ZyAny) {
            var conv = ZyList(ZyAny).init();
            for (repl.items.items) |x| conv.append(ZyAny.from(x));
            return __zy_list_setslice(xs, lo, hi, conv);
        }
    }
    const len: i64 = @intCast(xs.items.items.len);
    var l = lo;
    var h = if (hi > len) len else hi;
    if (l < 0) l += len;
    if (h < 0) h += len;
    if (l < 0) l = 0;
    if (l > len) l = len;
    if (h > len) h = len;
    // Como Python: con el final antes del principio, se inserta en `l`.
    if (h < l) h = l;
    const d = xs.items.items;
    const E = @typeInfo(@TypeOf(d)).pointer.child;
    var r: []const E = repl.items.items;
    const lu: usize = @intCast(l);
    const hu: usize = @intCast(h);
    // Del mismo tamaño (`criba[0:2] = [False, False]`): en el sitio, sin
    // más. Si no, en la misma lista (la ven sus alias) y por bloques: con
    // 10**8 elementos, rehacerla con `append` costaba 0,4 s.
    if (r.len == hu - lu) {
        @memmove(d[lu..hu], r);
        return;
    }
    // `xs[a:b] = xs`: el reemplazo se copia antes de mover la lista.
    const rb = @intFromPtr(r.ptr);
    const db = @intFromPtr(d.ptr);
    if (r.len > 0 and d.len > 0 and rb < db + d.len * @sizeOf(E) and db < rb + r.len * @sizeOf(E))
        r = __zy_alloc_for(E).dupe(E, r) catch @panic("MemoryError");
    xs.items.replaceRange(__zy_alloc_for(E), lu, hu - lu, r) catch @panic("MemoryError");
}

/// Los bytes de un valor que se asigna a una rebanada de un bytearray
/// (bytes, bytearray, una lista de enteros), copiados si pueden ser los suyos.
fn __zy_bytearray_repl(repl: anytype) []const u8 {
    const R = @TypeOf(repl);
    return if (comptime R == ZyBytes) repl.data else if (comptime R == ZyBytearray) __zy_alloc_for(u8).dupe(u8, repl.items.items) catch @panic("MemoryError") else if (comptime isStringType(R)) repl else if (comptime R == ZyAny) __zy_b_view(repl) else blk: {
        var tmp = std.ArrayList(u8).empty;
        // (Each an int: what is not is Python's TypeError when it runs.)
        for (__zy_as_slice(repl)) |x| tmp.append(__zy_alloc_for(u8), @intCast(__zy_conv_as(ZyInt, x).toI64())) catch @panic("MemoryError");
        break :blk tmp.items;
    };
}

/// `ba[lo:hi] = b"..."`: the bytes of any bytes-like value (bytes,
/// bytearray, a list of ints) replace that part of the bytearray, in place.
fn __zy_bytearray_setslice(ba: ZyBytearray, lo: i64, hi: i64, repl: anytype) void {
    const r = __zy_bytearray_repl(repl);
    const len: i64 = @intCast(ba.items.items.len);
    var l = lo;
    var h = if (hi > len) len else hi;
    if (l < 0) l += len;
    if (h < 0) h += len;
    l = std.math.clamp(l, 0, len);
    h = std.math.clamp(h, 0, len);
    if (h < l) h = l;
    ba.items.replaceRange(__zy_coll_alloc(), @intCast(l), @intCast(h - l), r) catch @panic("MemoryError");
}

/// `ba[lo:hi:paso] = b"..."` con paso distinto de 1: byte a byte, en su
/// sitio, y del mismo tamaño que la rebanada, como exige Python.
fn __zy_bytearray_setslice_step(ba: ZyBytearray, lo: ?i64, hi: ?i64, step: i64, repl: anytype) void {
    __zy_bytearray_setslice_step_try(ba, lo, hi, step, repl) catch __zy_unhandled();
}
fn __zy_bytearray_setslice_step_try(ba: ZyBytearray, lo: ?i64, hi: ?i64, step: i64, repl: anytype) __zy_RErr!void {
    if (step == 0) return __zy_raise(__ZY_VALUE_ERROR, "slice step cannot be zero");
    const es = __zy_ext_slice(@intCast(ba.items.items.len), lo, hi, step);
    const r = __zy_bytearray_repl(repl);
    if (@as(i64, @intCast(r.len)) != es.count) {
        var buf: [128]u8 = undefined;
        const m = std.fmt.bufPrint(&buf, "attempt to assign bytes of size {d} to extended slice of size {d}", .{ r.len, es.count }) catch "";
        return __zy_raise(__ZY_VALUE_ERROR, __zy_str_alloc().dupe(u8, m) catch m);
    }
    var k: i64 = 0;
    while (k < es.count) : (k += 1) ba.items.items[@intCast(es.start + k * step)] = r[@intCast(k)];
}

// List concatenation `a + b`: build a new ZyList with every element of a
// followed by every element of b (Python returns a fresh list).
fn __zy_list_concat(a: anytype, b: anytype) @TypeOf(a) {
    const L = @TypeOf(a);
    var out = L.init();
    if (comptime @hasField(L, "is_tuple")) out.is_tuple = a.is_tuple;
    // A deque's sum is a deque, of its `maxlen`.
    if (comptime @hasField(L, "is_deque")) {
        out.is_deque = a.is_deque;
        out.maxlen1 = a.maxlen1;
    }
    for (a.items.items) |e| out.append(e);
    // The other list may hold the same items as optionals (`[s] + opts`).
    const E = @typeInfo(@TypeOf(a.items.items)).pointer.child;
    for (b.items.items) |e| out.append(if (comptime @TypeOf(e) == E) e else __zy_conv_as(E, e));
    return out;
}

/// `t + u` of two tuples, one of any length (a list marked as a tuple) or
/// of fixed items: a fresh tuple of any length with the items of both.
fn __zy_tuple_concat(comptime E: type, a: anytype, b: anytype) ZyList(E) {
    var out = ZyList(E).init();
    out.is_tuple = true;
    __zy_tuple_extend(E, &out, a);
    __zy_tuple_extend(E, &out, b);
    return out;
}
fn __zy_tuple_extend(comptime E: type, out: *ZyList(E), x: anytype) void {
    const T = @TypeOf(x);
    if (comptime @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) {
        inline for (x) |e| out.append(__zy_conv_as(E, e));
        return;
    }
    if (comptime T == ZyAny) {
        for (x.iterSlice()) |e| out.append(__zy_conv_as(E, e));
        return;
    }
    for (x.items.items) |e| out.append(__zy_conv_as(E, e));
}

// List repetition `xs * n` / `n * xs`: a fresh list with xs repeated n
// times (n <= 0 yields an empty list, matching Python).
/// `xs[i]` / `xs[i] = v` sobre el almacenamiento que un bucle sacó de la
/// lista (`hoistListSlices`): las mismas reglas de índice y error.
inline fn __zy_sl_get(sl: anytype, i: i64) @typeInfo(@TypeOf(sl)).pointer.child {
    if (@as(u64, @bitCast(i)) < sl.len) return sl[@intCast(i)];
    return sl[__zy_sl_idx(sl.len, i, "IndexError: list index out of range")];
}
inline fn __zy_sl_set(sl: anytype, i: i64, v: @typeInfo(@TypeOf(sl)).pointer.child) void {
    if (@as(u64, @bitCast(i)) < sl.len) {
        sl[@intCast(i)] = v;
        return;
    }
    sl[__zy_sl_idx(sl.len, i, "IndexError: list assignment index out of range")] = v;
}
fn __zy_sl_idx(len: usize, i: i64, comptime msg: []const u8) usize {
    @branchHint(.cold);
    const n: i64 = @intCast(len);
    const j = if (i < 0) i + n else i;
    if (j < 0 or j >= n) @panic(msg);
    return @intCast(j);
}
/// `xs * n` donde `xs` es un temporal (un literal): lo suelta al terminar.
/// `a, *rest = seq`: `rest` is always a list, even from a tuple.
fn __zy_star_rest(xs: anytype, lo: anytype, hi: anytype) @TypeOf(__zy_list_slice(xs, lo, hi, 1)) {
    var out = __zy_list_slice(xs, lo, hi, 1);
    if (comptime @hasField(@TypeOf(out), "is_tuple")) out.is_tuple = false;
    return out;
}
fn __zy_list_repeat_free(xs: anytype, n: anytype) @TypeOf(xs) {
    const out = __zy_list_repeat(xs, n);
    __zy_free_value(xs);
    return out;
}
/// A deque's `maxlen` as it keeps it (`maxlen + 1`; 0: no bound), from a
/// value that may be None.
fn __zy_dq_maxlen1(m: anytype) u32 {
    const T = @TypeOf(m);
    if (comptime @typeInfo(T) == .optional) return if (m) |v| __zy_dq_maxlen1(v) else 0;
    if (comptime T == @TypeOf(null) or T == void) return 0;
    if (comptime T == ZyAny) if (m == .none) return 0;
    const k = __zy_i64_of(m);
    if (k < 0) @panic("ValueError: maxlen must be non-negative");
    return @intCast(k + 1);
}
fn __zy_list_repeat(xs: anytype, n: anytype) @TypeOf(xs) {
    const L = @TypeOf(xs);
    const count: i64 = if (@TypeOf(n) == ZyInt) n.toI64() else @intCast(n);
    var out = L.init();
    if (comptime @hasField(L, "is_tuple")) out.is_tuple = xs.is_tuple;
    if (count <= 0 or xs.items.items.len == 0) {
        if (comptime @hasField(L, "is_deque")) {
            out.is_deque = xs.is_deque;
            out.maxlen1 = xs.maxlen1;
        }
        return out;
    }
    // A deque's: a deque of its `maxlen` (which keeps the last items).
    if (comptime @hasField(L, "is_deque")) if (xs.is_deque) {
        out.is_deque = true;
        out.maxlen1 = xs.maxlen1;
        var k: i64 = 0;
        while (k < count) : (k += 1) for (xs.items.items) |e| out.append(e);
        return out;
    };
    const src = xs.items.items;
    const total = std.math.mul(usize, src.len, @intCast(count)) catch @panic("MemoryError");
    const buf = out.items.addManyAsSlice(__zy_alloc_for(@TypeOf(src[0])), total) catch @panic("MemoryError");
    if (src.len == 1) {
        __zy_fill(buf, src[0]);
    } else {
        // Doubling memcpy for O(log count) SIMD copies.
        @memcpy(buf[0..src.len], src);
        var filled = src.len;
        while (filled < total) {
            const chunk = @min(filled, total - filled);
            @memcpy(buf[filled..][0..chunk], buf[0..chunk]);
            filled += chunk;
        }
    }
    return out;
}

// In-place list extend `a += b`: append every element of b onto a and
// return a (Python's list += mutates the left operand).
fn __zy_list_iconcat(a: anytype, b: anytype) @TypeOf(a.*) {
    a.extend(b);
    return a.*;
}


/// A typed list as a list of dynamic values (a new list).
fn __zy_list_box(xs: anytype) ZyList(ZyAny) {
    var out = ZyList(ZyAny).init();
    const s = @constCast(&xs).slice();
    out.items.ensureTotalCapacity(__zy_alloc_for(ZyAny), s.len) catch @panic("MemoryError");
    for (s) |x| out.items.appendAssumeCapacity(ZyAny.from(x));
    if (comptime @hasField(@TypeOf(xs), "is_tuple")) out.is_tuple = xs.is_tuple;
    return out;
}

/// A value as the type `T` that differs from its own only by optionals,
/// dynamic values or the items of a tuple.
/// `self.xs = []` (or `{}` / `set()`) into a field of a known type: an
/// empty container of the field's own type.
fn __zy_empty_as(comptime T: type, x: anytype) T {
    if (comptime T == @TypeOf(x)) return x;
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "init") and T != ZyAny) return T.init();
    if (comptime @typeInfo(T) == .optional) return __zy_empty_as(@typeInfo(T).optional.child, x);
    return __zy_conv_as(T, x);
}
fn __zy_NativeArgT(comptime F: type, comptime i: usize, comptime X: type) type {
    const info = @typeInfo(F);
    if (info != .@"fn" or i >= info.@"fn".params.len) return X;
    return info.@"fn".params[i].type orelse X;
}
/// A dynamic argument to a native function: in the type of its parameter.
fn __zy_native_arg(comptime F: type, comptime i: usize, x: anytype) __zy_NativeArgT(F, i, @TypeOf(x)) {
    return __zy_conv_as(__zy_NativeArgT(F, i, @TypeOf(x)), x);
}
/// A field read into an optional: an optional of nothing is just None.
fn __zy_opt_as(comptime T: type, x: anytype) T {
    const X = @TypeOf(x);
    if (comptime X == T) return x;
    if (comptime @typeInfo(X) == .optional and @typeInfo(X).optional.child == void) return null;
    return __zy_conv_as(T, x);
}
/// Can a native method take arguments of these types (after the receiver)?
fn __zy_native_fits(comptime F: type, comptime xs: anytype) bool {
    const ps = @typeInfo(F).@"fn".params;
    inline for (xs, 0..) |X, i| {
        if (i + 1 >= ps.len) return false;
        const P = ps[i + 1].type orelse continue;
        if (X == P or X == ZyAny or P == ZyAny) continue;
        if (isStringType(P) and isStringType(X)) continue;
        if (@typeInfo(P) == .optional and (X == @TypeOf(null) or @typeInfo(P).optional.child == X)) continue;
        if ((P == f64 or P == i64 or P == ZyInt) and (X == ZyInt or X == i64 or X == f64 or X == comptime_int or X == comptime_float or X == bool)) continue;
        return false;
    }
    return true;
}
/// `x` as a value of type `T`: the one conversion every place that stores a
/// value into a slot of a known type goes through (a variable, a parameter,
/// a field, an item, a return value). Decided by the actual Zig types at
/// compile time, so it is the identity, at no cost, when they already agree.
/// A slice as the slice type `S`: itself when it is one, else its items
/// converted (`[]const ZyAny` where `[]const ZyInt` is expected).
fn __zy_slice_conv(comptime S: type, xs: anytype) S {
    if (comptime @TypeOf(xs) == S) return xs;
    const E = @typeInfo(S).pointer.child;
    const out = __zy_alloc_for(E).alloc(E, xs.len) catch @panic("MemoryError");
    for (xs, 0..) |x, i| out[i] = __zy_conv_as(E, x);
    return out;
}
/// `x` as a `T` (the type the value goes into). The conversions between
/// machine numbers, the ones inner loops make, inline; the rest in
/// `__zy_conv_as_any`.
fn __ZyDeopt(comptime X: type) type {
    return if (@typeInfo(X) == .optional) @typeInfo(X).optional.child else X;
}
/// A value of an optional variable the code checked is not None: what it
/// holds (anything else as it is).
inline fn __zy_deopt(x: anytype) __ZyDeopt(@TypeOf(x)) {
    if (comptime @typeInfo(@TypeOf(x)) == .optional) return x orelse @panic("TypeError: argument of type 'NoneType' is not iterable");
    return x;
}
fn __ZyDeoptPtr(comptime P: type) type {
    const C = @typeInfo(P).pointer.child;
    return if (@typeInfo(C) == .optional) *@typeInfo(C).optional.child else P;
}
/// A pointer to a container in a variable that may be optional, where the
/// code checked it is not None (a generator's state): to what it holds, the
/// same storage (`d[k] = v`, `del d[k]` change it in place).
inline fn __zy_deopt_ptr(p: anytype) __ZyDeoptPtr(@TypeOf(p)) {
    if (comptime @typeInfo(@typeInfo(@TypeOf(p)).pointer.child) == .optional) {
        if (p.* == null) @panic("TypeError: 'NoneType' object does not support item assignment");
        return &(p.*.?);
    }
    return p;
}
inline fn __zy_conv_as(comptime T: type, x: anytype) T {
    const X = @TypeOf(x);
    if (comptime X == T) return x;
    if (comptime @typeInfo(T) == .float and @typeInfo(X) == .float) return @floatCast(x);
    if (comptime @typeInfo(T) == .float and @typeInfo(X) == .int) return @floatFromInt(x);
    if (comptime @typeInfo(T) == .int and @typeInfo(X) == .int) return std.math.cast(T, x) orelse @panic("OverflowError: int too large to convert to " ++ @typeName(T));
    // A Python int that is small (`p[i]` of a `Ptr[i32]`, then stored in an
    // `i64`): its machine value.
    if (comptime X == ZyInt and @typeInfo(T) == .int) {
        if (!x.isBig()) return std.math.cast(T, x.small()) orelse @panic("OverflowError: int too large to convert to " ++ @typeName(T));
        return x.toFixed(T);
    }
    return __zy_conv_as_any(T, x);
}
fn __zy_conv_as_any(comptime T: type, x: anytype) T {
    const X = @TypeOf(x);
    if (comptime X == T) return x;
    // A generator into a variable of its own function's state (one that
    // calls itself): on the heap (`generators.zig`).
    if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one and @typeInfo(T).pointer.child == X and __zy_isGenerator(X)) {
        const p = __zy_pool_create(X);
        p.* = x;
        return p;
    }
    if (comptime T == ZyAny) return ZyAny.from(x);
    // An optional of an optional into the optional (`d.get(k)` of a dict
    // whose values may be None): None either way.
    if (comptime @typeInfo(T) == .optional and @typeInfo(X) == .optional and @typeInfo(X).optional.child == T)
        return x orelse null;
    // An optional of a container where the container goes (a name the code
    // checked is not None, read where its variable is still optional: a
    // generator's state): what it holds.
    if (comptime @typeInfo(X) == .optional and @typeInfo(T) != .optional and @typeInfo(X).optional.child == T and
        @typeInfo(T) == .@"struct" and (__zy_isDict(T) or __zy_isList(T) or __zy_isSet(T)))
        return x orelse @panic("TypeError: 'NoneType' object is not subscriptable");
    // An object of a class with `__float__` (`class M(float)`) where a float
    // goes (`math.sqrt(m)`): its `__float__`, as Python's float conversion.
    if (comptime @typeInfo(T) == .float and @typeInfo(X) == .pointer and @typeInfo(X).pointer.size == .one and
        @typeInfo(@typeInfo(X).pointer.child) == .@"struct" and @hasDecl(@typeInfo(X).pointer.child, "__zy_float_p"))
        return @floatCast(x.__zy_float_p());
    // A type built from a sequence (`struct_time` from a tuple): its items.
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_from_seq")) return T.__zy_from_seq(__zy_as_slice(x));
    // An array of `math` into another array type (arr_runtime: only there
    // when the program has arrays).
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_nd") and @typeInfo(X) == .@"struct" and @hasDecl(X, "__zy_nd"))
        return @This().__arr_nd_conv(T, x);
    // An iterator of items of another type: what is left of it, each item
    // converted.
    if (comptime __zy_isPosIter(T) and __zy_isPosIter(X)) {
        const E = @typeInfo(@FieldType(T, "items")).pointer.child;
        var out = ZyList(E).init();
        for (x.items[x.pos.*..]) |v| out.append(__zy_conv_as(E, v));
        return __zy_iter(E, out);
    }
    // A literal number takes the type it goes into.
    if (comptime (X == comptime_int or X == comptime_float) and (@typeInfo(T) == .int or @typeInfo(T) == .float)) {
        // One that the integer type cannot hold is an OverflowError, as for a
        // value only known when running (`ZyInt.toFixed`).
        if (comptime X == comptime_int and @typeInfo(T) == .int and std.math.cast(T, x) == null)
            @panic("OverflowError: int too large to convert to " ++ @typeName(T));
        return x;
    }
    // None, or an optional of nothing (a value only ever None), into an
    // optional: its null.
    // What a function that returns nothing gives (None).
    if (comptime @typeInfo(T) == .optional and X == void) return null;
    if (comptime @typeInfo(T) == .optional and (X == @TypeOf(null) or (@typeInfo(X) == .optional and @typeInfo(X).optional.child == void))) return null;
    // A Python int into a float, or into a fixed-width integer (an overflow
    // is an OverflowError): through its full value, not an `i64`.
    if (comptime X == ZyInt and @typeInfo(T) == .float) return @floatCast(x.toF64());
    if (comptime X == ZyInt and @typeInfo(T) == .int) return x.toFixed(T);
    // A list where a fixed-size array goes: copied into it.
    if (comptime @typeInfo(T) == .array and @typeInfo(X) == .@"struct" and @hasDecl(X, "__zy_list_elem")) return __zy_to_array(@typeInfo(T).array.child, @typeInfo(T).array.len, x);
    // An object or an array buffer where an opaque C pointer goes: its
    // address, no copy (a non-contiguous array view as a contiguous copy).
    if (comptime T == ?*anyopaque and @typeInfo(X) == .pointer) return @ptrCast(x);
    if (comptime T == ?*anyopaque and @typeInfo(X) == .@"struct" and @hasDecl(X, "contiguous")) return @ptrCast(x.contiguous().data);
    // A list of dynamic values where a list of a fixed type goes (or the
    // other way): each item converted.
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_list_elem") and @typeInfo(X) == .@"struct" and @hasDecl(X, "__zy_list_elem") and T != X) {
        var out = T.init();
        for (@constCast(&x).slice()) |e| out.append(__zy_conv_as(T.__zy_list_elem, e));
        if (comptime @hasField(X, "is_tuple") and @hasField(T, "is_tuple")) out.is_tuple = x.is_tuple;
        return out;
    }
    // A tuple of a fixed length where a tuple of any length goes (the list
    // marked as a tuple): its items, in order.
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_list_elem") and __zy_isTupleStruct(X)) {
        var out = T.init();
        inline for (@typeInfo(X).@"struct".fields) |f| out.append(__zy_conv_as(T.__zy_list_elem, @field(x, f.name)));
        out.is_tuple = true;
        return out;
    }
    // A set or a dict of other item types: each item (key, value) converted.
    if (comptime @typeInfo(T) == .@"struct" and @typeInfo(X) == .@"struct" and __zy_isSet(T) and __zy_isSet(X)) {
        var out = T.init();
        for (x.items.items) |e| out.add(__zy_conv_as(std.meta.Elem(@FieldType(@typeInfo(@FieldType(T, "items")).pointer.child, "items")), e));
        out.frozen = x.frozen;
        return out;
    }
    if (comptime @typeInfo(T) == .@"struct" and @typeInfo(X) == .@"struct" and __zy_isDict(T) and __zy_isDict(X)) {
        var out = T.init();
        for (x.items.items) |e| if (e.used) out.put(__zy_conv_as(@FieldType(T.__ZEntry, "key"), e.key), __zy_conv_as(@FieldType(T.__ZEntry, "value"), e.value));
        // (A Counter or an OrderedDict stays one; a defaultdict's factory
        // gives items of the other type.)
        if (x.hidx.mode == __ZyDictMode.counter or x.hidx.mode == __ZyDictMode.ordered) out.hidx.mode = x.hidx.mode;
        return out;
    }
    // An object of a subclass where the base's polymorphic union goes: the
    // union's variant for its class.
    if (comptime @typeInfo(T) == .@"union" and @hasDecl(T, "__zy_poly")) {
        inline for (@typeInfo(T).@"union".fields) |f| {
            if (comptime f.type == X) return @unionInit(T, f.name, x);
        }
    }
    // A concrete closure (or smaller closure union / ZyAny) into a closed-set closure union.
    if (comptime @typeInfo(T) == .@"union" and @hasDecl(T, "__zy_closure_union")) {
        if (comptime X == ZyAny) return __zy_dyn_as(T, x);
        if (comptime @typeInfo(X) == .@"union" and @hasDecl(X, "__zy_closure_union")) {
            switch (x) {
                inline else => |sub| return __zy_conv_as(T, sub),
            }
        }
        inline for (@typeInfo(T).@"union".fields) |f| {
            if (comptime f.type == X) return @unionInit(T, f.name, x);
        }
    }
    // An `IntEnum`/`IntFlag` member where an int goes: its value.
    if (comptime T == ZyInt and @typeInfo(X) == .pointer and @typeInfo(X).pointer.size == .one and @typeInfo(@typeInfo(X).pointer.child) == .@"struct") {
        if (comptime @hasField(@typeInfo(X).pointer.child, "_value_")) return __zy_conv_as(ZyInt, x._value_);
    }
    if (comptime X == ZyAny) return __zy_dyn_as(T, x);
    if (comptime @typeInfo(T) == .optional) {
        if (comptime @typeInfo(X) == .optional) return if (x) |v| __zy_conv_as(@typeInfo(T).optional.child, v) else null;
        if (comptime X == @TypeOf(null)) return null;
        return __zy_conv_as(@typeInfo(T).optional.child, x);
    }
    if (comptime @typeInfo(X) == .optional) return __zy_conv_as(T, x.?);
    if (comptime __zy_isTupleStruct(T) and __zy_isTupleStruct(X)) {
        var out: T = undefined;
        inline for (@typeInfo(T).@"struct".fields, 0..) |f, i| @field(out, f.name) = __zy_conv_as(f.type, x[i]);
        return out;
    }
    // Numbers: a native int (of any width), a bool or a float into the
    // number type of the slot; a fixed width that cannot hold the value is
    // an OverflowError, as in Python.
    if (comptime T == ZyInt and (@typeInfo(X) == .int or X == bool)) return __zy_zint(x);
    // A literal number into a Python int (`xs.append(1)` on a list of them).
    if (comptime T == ZyInt and X == comptime_int) return ZyInt.fromI64(x);
    switch (comptime @typeInfo(T)) {
        .int => {
            if (comptime X == bool) return @intFromBool(x);
            if (comptime @typeInfo(X) == .int) return std.math.cast(T, x) orelse @panic("OverflowError: int too large to convert to " ++ @typeName(T));
        },
        .float => {
            if (comptime @typeInfo(X) == .int) return @floatFromInt(x);
            if (comptime X == bool) return @floatFromInt(@intFromBool(x));
            if (comptime @typeInfo(X) == .float) return @floatCast(x);
        },
        else => {},
    }
    // A value of another kind than the slot's (a str where an int goes, an
    // int where an object goes): Python raises TypeError when the code runs,
    // so this is no error in a branch that never does.
    // (None goes into no slot but an optional's or a dynamic value's, both
    // above.)
    // (Also a text and a native value of the runtime, a slice or a file:
    // never the one for the other.)
    if (comptime (__zy_conv_kind(X) == .none and __zy_conv_kind(T) != .none) or
        (__zy_conv_kind(T) != .other and __zy_conv_kind(X) != .other and __zy_conv_kind(T) != __zy_conv_kind(X)) or
        (__zy_conv_kind(T) == .string and __zy_conv_kind(X) == .other and @typeInfo(X) == .@"struct") or
        (__zy_conv_kind(X) == .string and __zy_conv_kind(T) == .other and @typeInfo(T) == .@"struct"))
    {
        __zy_raise(__ZY_TYPE_ERROR, "a value of type " ++ @typeName(X) ++ " where " ++ @typeName(T) ++ " is expected") catch {};
        __zy_unhandled();
    }
    return x;
}

/// What sort of value a Zig type holds, for `__zy_conv_as`: two different
/// sorts never convert into each other.
const __ZyConvKind = enum { number, string, list, set, dict, tuple, object, none, other };
fn __zy_conv_kind(comptime T: type) __ZyConvKind {
    // None (what a function that returns nothing gives, or a value only
    // ever None).
    if (T == void or T == @TypeOf(null) or T == ?void) return .none;
    if (T == ZyInt or T == bool or T == comptime_int or T == comptime_float) return .number;
    switch (@typeInfo(T)) {
        .int, .float => return .number,
        else => {},
    }
    if (isStringType(T)) return .string;
    if (__zy_isObjPtr(T)) return .object;
    if (@typeInfo(T) == .@"struct") {
        if (@hasDecl(T, "__zy_list_elem")) return .list;
        if (__zy_isDict(T)) return .dict;
        if (__zy_isSet(T)) return .set;
        if (__zy_isTupleStruct(T)) return .tuple;
    }
    return .other;
}
/// A keyword-only parameter filled from a `**kwargs` dict passed on: its
/// value there, or the default.
fn __zy_kwonly_or(comptime T: type, d: anytype, name: []const u8, default: anytype) T {
    if (@constCast(&d).get(name)) |v| return __zy_conv_as(T, v);
    return __zy_conv_as(T, default);
}
/// `f(*xs)`: the `k`-th item of `xs` as `T`, or `default` past its end.
fn __zy_star_or(comptime T: type, xs: anytype, k: usize, default: anytype) T {
    // A parameter that only ever holds None here: no item reaches it.
    if (comptime T == ?void) return null;
    if (k < xs.len) return __zy_conv_as(T, xs[k]);
    return __zy_conv_as(T, default);
}
/// A list converted item by item (`__zy_conv`), a new list.
fn __zy_list_conv(comptime T: type, xs: anytype) ZyList(T) {
    var out = ZyList(T).init();
    for (@constCast(&xs).slice()) |x| out.append(__zy_conv_as(T, x));
    if (comptime @hasField(@TypeOf(xs), "is_tuple")) out.is_tuple = xs.is_tuple;
    return out;
}

/// `del c[k]` with the container's type known only in the emitted code.
fn __zy_del_item(c: anytype, k: anytype) void {
    const C = @typeInfo(@TypeOf(c)).pointer.child;
    if (comptime C == ZyAny) return @constCast(c).delIndex(ZyAny.from(k));
    if (comptime @typeInfo(C) == .optional) {
        if (c.*) |*v| return __zy_del_item(@constCast(v), k);
        __zy_raise(__ZY_TYPE_ERROR, "'NoneType' object does not support item deletion") catch {};
        __zy_unhandled();
    }
    if (comptime @typeInfo(C) == .pointer and @typeInfo(C).pointer.size == .one) return __zy_del_item(c.*, k);
    if (comptime @hasDecl(C, "popAt")) {
        _ = @constCast(c).popAt(__zy_i64(k));
        return;
    }
    if (comptime @hasDecl(C, "delete")) {
        _ = @constCast(c).delete(k);
        return;
    }
    @compileError("del: unsupported container");
}

/// A call on a path the types rule out: never runs.
fn __zy_dead_branch() noreturn {
    @panic("internal error: unreachable branch");
}

/// An operand of arithmetic decided at run time: an `IntEnum` member is
/// its value.
fn __zy_num_any(x: anytype) ZyAny {
    const X = @TypeOf(x);
    if (comptime @typeInfo(X) == .pointer and @typeInfo(X).pointer.size == .one and @typeInfo(@typeInfo(X).pointer.child) == .@"struct") {
        if (comptime @hasField(@typeInfo(X).pointer.child, "_value_")) return ZyAny.from(x._value_);
    }
    return ZyAny.from(x);
}

/// `__zy_to_fixed` with a catchable OverflowError (under a `try`).
fn __zy_to_fixed_try(comptime T: type, v: anytype) __zy_RErr!T {
    const V = @TypeOf(v);
    if (comptime V == T) return v;
    if (comptime @typeInfo(T).int.bits > 128) return __zy_to_fixed(T, v);
    const wide: ?i128 = if (comptime V == ZyInt)
        (if (v.isBig()) (v.bigPtr().toInt(i128) catch null) else @as(i128, v.small()))
    else if (comptime V == bool)
        @intFromBool(v)
    else if (comptime V == ZyAny)
        @as(i128, __zy_i64(v))
    else if (comptime @typeInfo(V) == .int or V == comptime_int)
        std.math.cast(i128, v)
    else
        @as(i128, __zy_i64(v));
    if (wide) |w| if (std.math.cast(T, w)) |r| return r;
    return __zy_raise(__ZY_OVERFLOW_ERROR, "int too large to convert to " ++ @typeName(T));
}
/// A Python int (or a native one of another width, a bool, a dynamic value)
/// in the fixed-width integer `T` of an annotation (`x: i128 = 2**100`).
fn __zy_to_fixed(comptime T: type, v: anytype) T {
    const V = @TypeOf(v);
    if (comptime V == T) return v;
    if (comptime V == ZyInt) return v.toFixed(T);
    if (comptime V == bool) return @intFromBool(v);
    if (comptime V == ZyAny) return __zy_conv_as(ZyInt, v).toFixed(T);
    if (comptime @typeInfo(V) == .int or V == comptime_int) return std.math.cast(T, v) orelse @panic("OverflowError: int too large to convert to " ++ @typeName(T));
    return @intCast(__zy_i64(v));
}

/// `@memset(buf, v)`, by bytes when every byte of `v` is the same (`True`,
/// `False`, `0`, `None`, `0.0`): `memset` (words, vectorized), not a store
/// per item, which is what `@memset` of a value known only when running is.
fn __zy_fill(buf: anytype, v: anytype) void {
    const T = @TypeOf(v);
    if (comptime @sizeOf(T) == 0) return;
    const bytes = std.mem.asBytes(&v);
    const same = for (bytes[1..]) |b| {
        if (b != bytes[0]) break false;
    } else true;
    if (same and comptime !__zy_has_padding_bytes(T)) {
        const raw: [*]u8 = @ptrCast(buf.ptr);
        @memset(raw[0 .. buf.len * @sizeOf(T)], bytes[0]);
        return;
    }
    @memset(buf, v);
}
fn __zy_has_padding_bytes(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .bool, .int, .float, .pointer => false,
        .optional => |o| @typeInfo(o.child) != .pointer,
        else => true,
    };
}
