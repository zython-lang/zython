// ---- runtime/03_numbers_and_conversions.zig ----
/// `x[a:b:c]` sobre un dinámico: el mismo tipo de valor, recortado.
fn __zy_any_slice(x0: ZyAny, lo: i64, hi: i64, step: i64) ZyAny {
    // (A typed container by reference: its items.)
    const x = x0.builtinValue();
    switch (x) {
        .str => |t| return .{ .str = __zy_str_slice(t, lo, hi, step) },
        .list, .tuple => {
            var out = ZyList(ZyAny).init();
            for (__zy_slice(x.seq().slice(), lo, hi, step)) |e| out.append(e);
            return if (x == .list) .{ .list = __zy_box_handle(out) } else .{ .tuple = __zy_box_handle(out) };
        },
        .obj => |o| if (o.vt == __zy_obj_vt(ZyBytes)) {
            const b: *ZyBytes = @ptrCast(@alignCast(o.ptr));
            return ZyAny.from(ZyBytes.fromSlice(__zy_slice(b.data, lo, hi, step)));
        } else if (o.vt == __zy_obj_vt(ZyBytearray)) {
            // (A bytearray's slice is a new bytearray.)
            const b: *ZyBytearray = @ptrCast(@alignCast(o.ptr));
            return ZyAny.from(ZyBytearray.fromSlice(__zy_slice(b.items.items, lo, hi, step)));
        } else if (o.vt.getitem) |gi| {
            // Any other object: its `__getitem__` with the slice (an array
            // of `math`: the view).
            // (`__zy_slice`'s marks of a bound not given: `lo` maxInt, `hi`
            // minInt, or maxInt for the end.)
            const s = ZySlice{ .start = if (lo == std.math.maxInt(i64)) null else lo, .stop = if (hi == std.math.minInt(i64) or hi == std.math.maxInt(i64)) null else hi, .step = if (step == 1) null else step };
            return gi(o.ptr, ZyAny.from(s)) catch __zy_unhandled();
        },
        else => {},
    }
    __zy_raise(__ZY_TYPE_ERROR, "this dynamic value is not subscriptable") catch {};
    __zy_unhandled();
}

/// `print(..., file=f)` with `f` of no fixed type: the standard output when
/// it is None, else its `write` (an open file, a `StringIO`).
fn __zy_print_items_any(f: anytype, sep: []const u8, end: []const u8, items: anytype) __zy_RErr!void {
    const o = ZyAny.from(f);
    if (o == .none) return __zy_print_items_se(sep, end, items);
    return __zy_print_items_obj(o, sep, end, items);
}

/// `print`'s `sep=` or `end=` that may be None or has no fixed type: the
/// text, `dflt` for None, or Python's TypeError.
fn __zy_print_text_try(x: anytype, comptime what: []const u8, dflt: []const u8) __zy_RErr![]const u8 {
    const T = @TypeOf(x);
    // (None as a value of its own type: `sep=None` never set otherwise.)
    if (comptime T == @TypeOf(null) or T == void) return dflt;
    if (comptime @typeInfo(T) == .optional) return if (x) |v| __zy_print_text_try(v, what, dflt) else dflt;
    if (comptime T == ZyAny) {
        if (x == .none) return dflt;
        return x.strOf() orelse __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), what ++ " must be None or a string, not {s}", .{x.pyType()}) catch "TypeError");
    }
    return x;
}

/// `f(...)` with `f` a function that may be None: the function (by pointer),
/// or Python's TypeError.
fn __zy_call_notnone_try(p: anytype) __zy_RErr!*@typeInfo(@typeInfo(@TypeOf(p)).pointer.child).optional.child {
    if (p.*) |*f| return @constCast(f);
    return __zy_raise(__ZY_TYPE_ERROR, "'NoneType' object is not callable");
}

/// `{**x}` with `x` of no fixed type: the dict it holds, or what a mapping
/// gives (its `keys()` and `x[k]`); Python's TypeError otherwise.
fn __zy_any_spread_dict_try(x0: ZyAny) __zy_RErr!*ZyDict(ZyAny, ZyAny) {
    const x = x0.builtinValue();
    if (x == .dict) return x.asDict();
    if (x == .obj and __zy_hasattr(x, "keys") and __zy_hasattr(x, "__getitem__")) {
        const d = __zy_pool_create(ZyDict(ZyAny, ZyAny));
        d.* = ZyDict(ZyAny, ZyAny).init();
        const ks = try __zy_dyn_callmethod_try(x, "keys", .{}, ZyAny.fromNone());
        for (ks.iterSlice()) |k| d.put(k, try __zy_any_getitem_try(x, k));
        return d;
    }
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object is not a mapping", .{__zy_type_repr_name(__zy_dyn_typename(x))}) catch "TypeError");
}

/// `del x[a:b:c]` sobre un dinámico: una lista o un bytearray pierde esas
/// casillas.
fn __zy_any_delslice(x: ZyAny, lo: i64, hi: i64, step: i64) void {
    // A typed container by reference: on its items, put back in it.
    if (x == .obj) if (x.obj.vt.view) |vw| {
        const s = vw.snapshot(x.obj.ptr);
        __zy_any_delslice(s, lo, hi, step);
        return vw.writeback(x.obj.ptr, s) catch __zy_unhandled();
    };
    switch (x) {
        .list => return __zy_list_delslice(x.asList(), lo, hi, step),
        .obj => |o| if (o.vt == __zy_obj_vt(ZyBytearray)) {
            const b: *ZyBytearray = @ptrCast(@alignCast(o.ptr));
            return __zy_list_delslice(b, lo, hi, step);
        },
        else => {},
    }
    __zy_raise(__ZY_TYPE_ERROR, "this dynamic value does not support item deletion") catch {};
    __zy_unhandled();
}

// Python `//` and `%` on native i64 operands (range counters). Operands are
// proven small; the divisor was already checked by __zy_nz/__zy_nz_fatal.
inline fn __zy_nfloordiv(a: anytype, b: anytype) @TypeOf(a, b) {
    return @divFloor(a, __zy_nz_fatal(b));
}
inline fn __zy_nmod(a: anytype, b: anytype) @TypeOf(a, b) {
    return @mod(a, __zy_nz_fatal(b));
}

// Divisor checks for `/`, `//`, `%`: Python raises ZeroDivisionError.
// `__zy_nz` raises a catchable Zython exception; `__zy_nz_fatal` is used
// where nothing in the program can catch it and reports it like an
// uncaught Python exception (stderr + exit status 1).
/// `range(a, b, 0)`: el ValueError de Python, capturable (se usa donde un
/// `except` puede recibirlo; si no, un error fatal con la misma traza).
fn __zy_range_step(st: anytype) __zy_RErr!void {
    if (__zy_is_zero(st)) return __zy_raise(__ZY_VALUE_ERROR, "range() arg 3 must not be zero");
}
inline fn __zy_is_zero(d: anytype) bool {
    const T = @TypeOf(d);
    if (T == ZyInt) return !d.isBig() and d.small() == 0;
    if (T == bool) return !d;
    // Not a number (a text formatted with `%`): never a zero divisor.
    if (T == ZyAny) return d.isNumeric() and d.asF64() == 0;
    switch (@typeInfo(T)) {
        .int, .float, .comptime_int, .comptime_float => return d == 0,
        else => return false,
    }
}
inline fn __zy_nz_at(d: anytype, file: []const u8, line: u32) __zy_RErr!@TypeOf(d) {
    if (__zy_is_zero(d)) {
        __zy_zero_div_set(file, line);
        return error.ZyRaise;
    }
    return d;
}
/// Desenvuelve un opcional al leer un atributo a través de él. Si es nulo,
/// es el `AttributeError` de Python sobre `None`, **capturable**: antes
/// era un `.?` de Zig, que aborta con un mensaje del runtime de Zig y no
/// se puede recoger con un `except`.
inline fn __zy_notnone(v: anytype, name: []const u8, file: []const u8, line: u32) __zy_RErr!@TypeOf(v.?) {
    if (v) |__zy_nn| return __zy_nn;
    return __zy_raise_at(__ZY_ATTRIBUTE_ERROR, __zy_attr_msg(name), file, line);
}
inline fn __zy_notnone_fatal(v: anytype, name: []const u8, file: []const u8, line: u32) @TypeOf(v.?) {
    if (v) |__zy_nn| return __zy_nn;
    __zy_set_exc(__ZY_ATTRIBUTE_ERROR, __zy_attr_msg(name), file, line);
    __zy_unhandled();
}
fn __zy_OptChild(comptime T: type) type {
    return if (@typeInfo(T) == .optional) @typeInfo(T).optional.child else T;
}
/// Un opcional usado como valor (`m.group(1) + "x"`): su contenido, o el
/// TypeError (AttributeError con `attr`) de Python si es None.
inline fn __zy_unwrap_fatal(v: anytype, comptime attr: bool, msg: []const u8, file: []const u8, line: u32) __zy_OptChild(@TypeOf(v)) {
    if (comptime @typeInfo(@TypeOf(v)) != .optional) return v;
    if (v) |__zy_nn| return __zy_nn;
    __zy_set_exc(if (attr) __ZY_ATTRIBUTE_ERROR else __ZY_TYPE_ERROR, if (attr) __zy_attr_msg(msg) else msg, file, line);
    __zy_unhandled();
}
inline fn __zy_unwrap_try(v: anytype, comptime attr: bool, msg: []const u8, file: []const u8, line: u32) __zy_RErr!__zy_OptChild(@TypeOf(v)) {
    if (comptime @typeInfo(@TypeOf(v)) != .optional) return v;
    if (v) |__zy_nn| return __zy_nn;
    return __zy_raise_at(if (attr) __ZY_ATTRIBUTE_ERROR else __ZY_TYPE_ERROR, if (attr) __zy_attr_msg(msg) else msg, file, line);
}
fn __zy_attr_msg(name: []const u8) []const u8 {
    var buf: [128]u8 = undefined;
    const m = std.fmt.bufPrint(&buf, "'NoneType' object has no attribute '{s}'", .{name}) catch
        return "'NoneType' object has no attribute";
    return __zy_str_dupe(m);
}

inline fn __zy_nz(d: anytype) __zy_RErr!@TypeOf(d) {
    if (__zy_is_zero(d)) return __zy_raise(__ZY_ZERO_DIVISION_ERROR, "division by zero");
    return d;
}
inline fn __zy_nz_fatal(d: anytype) @TypeOf(d) {
    if (__zy_is_zero(d)) __zy_zero_div_fatal("", 0);
    return d;
}
inline fn __zy_nz_fatal_at(d: anytype, file: []const u8, line: u32) @TypeOf(d) {
    if (__zy_is_zero(d)) __zy_zero_div_fatal(file, line);
    return d;
}
// The same in the copy of an inlined function (codegen/inline.zig): only
// when it fails, the frames of the functions it came from, so the
// traceback is Python's.
const __ZyInlFrame = struct { []const u8, []const u8, u32 };
fn __zy_inl_push(frames: []const __ZyInlFrame, caller_line: u32) void {
    __zy_at(caller_line);
    for (frames) |f| {
        _ = if (f[1].len > 0) __zy_push_f(f[0], f[1]) else __zy_push(f[0]);
        __zy_at(f[2]);
    }
}
inline fn __zy_nz_inl_fatal_at(d: anytype, file: []const u8, line: u32, comptime frames: []const __ZyInlFrame, caller_line: u32) @TypeOf(d) {
    if (__zy_is_zero(d)) {
        __zy_inl_push(frames, caller_line);
        __zy_zero_div_fatal(file, line);
    }
    return d;
}
inline fn __zy_nz_inl_at(d: anytype, file: []const u8, line: u32, comptime frames: []const __ZyInlFrame, caller_line: u32) __zy_RErr!@TypeOf(d) {
    if (__zy_is_zero(d)) {
        __zy_inl_push(frames, caller_line);
        defer for (frames) |_| __zy_pop();
        __zy_zero_div_set(file, line);
        return error.ZyRaise;
    }
    return d;
}
noinline fn __zy_zero_div_fatal(file: []const u8, line: u32) noreturn {
    @branchHint(.cold);
    __zy_zero_div_set(file, line);
    __zy_unhandled();
}
/// The line carries the operator's column in its high bits (codegen
/// `openDivisorCheck`): free on the normal path, the `^^` of the traceback.
fn __zy_zero_div_set(file: []const u8, line_col: u32) void {
    __zy_set_exc(__ZY_ZERO_DIVISION_ERROR, "division by zero", file, line_col & 0xFFFFF);
    __zy_exc.col = line_col >> 20;
}

// Sticky overflow flag for speculative native-int function clones (see
// codegen/fastint.zig). A clone computes in raw i64 and raises this flag
// whenever the exact Python result would differ (overflow, zero divisor);
// its wrapper then re-runs the call with the exact arbitrary-precision body.
var __zy_ovf: bool = false;
// Overflow is detected from sign bits rather than @addWithOverflow: the
// latter's result tuple gets spilled to the stack in recursive hot code.
// The flag store lives in a cold out-of-line function so the fast path is
// just the arithmetic plus one predictable branch.
noinline fn __zf_overflow() void {
    @branchHint(.cold);
    __zy_ovf = true;
}
inline fn __zf_add(a: i64, b: i64) i64 {
    const r = a +% b;
    if (((a ^ r) & (b ^ r)) < 0) __zf_overflow();
    return r;
}
/// El acumulador `i128` de una recursión convertida en bucle, de vuelta a
/// `i64` (desbordamiento si no cabe).
inline fn __zf_acc_out(a: i128) i64 {
    if (a > std.math.maxInt(i64) or a < std.math.minInt(i64)) __zf_overflow();
    return @truncate(a);
}
// Listas locales de enteros de un clon rápido: `[]i64` del montón (sin
// punteros: el recolector no las recorre). Un índice fuera de rango, un
// tamaño negativo o sin memoria encienden la bandera: la versión exacta
// repite la llamada y lanza lo que tenga que lanzar.
// Las variantes `_o` de un clon rápido: `null` en vez de encender la bandera,
// y el clon sale en el acto (`orelse return __zf_fail(T)`). Así ningún
// bucle tiene que mirar la bandera en cada vuelta (una lectura de memoria
// que, además, impedía al optimizador guardar en registros lo que
// escriben las listas).
/// Una llamada a una función de enteros desde enteros nativos: el clon
/// `__zf`; si desborda, la versión exacta con los mismos argumentos en caja.
/// Fuera de un clon el indicador vale `false` (quien lo pone lo limpia), así
/// que no hace falta guardarlo: se mira después de la llamada.
inline fn __zy_fastcall(comptime F: anytype, comptime S: anytype, args: anytype) ZyInt {
    const r = @call(.auto, F, args);
    if (!__zy_ovf) return ZyInt.fromI64(r);
    __zy_ovf = false;
    const N = @typeInfo(@TypeOf(args)).@"struct".fields.len;
    var boxed: std.meta.Tuple(&([_]type{ZyInt} ** N)) = undefined;
    inline for (0..N) |k| boxed[k] = ZyInt.fromI64(args[k]);
    return @call(.auto, S, boxed);
}
/// Lo mismo en un contexto i128 (un acumulador en registro): el
/// resultado sin encajar; la versión exacta solo si el clon desborda.
inline fn __zy_fastcall_i128(comptime F: anytype, comptime S: anytype, args: anytype) i128 {
    const r = @call(.auto, F, args);
    if (!__zy_ovf) return r;
    __zy_ovf = false;
    const N = @typeInfo(@TypeOf(args)).@"struct".fields.len;
    var boxed: std.meta.Tuple(&([_]type{ZyInt} ** N)) = undefined;
    inline for (0..N) |k| boxed[k] = ZyInt.fromI64(args[k]);
    return __zy_as_i128(@call(.auto, S, boxed));
}
fn __zf_fail(comptime T: type) T {
    @branchHint(.cold);
    __zy_ovf = true;
    return std.mem.zeroes(T);
}
inline fn __zf_chk(v: anytype) ?@TypeOf(v) {
    if (__zy_ovf) return null;
    return v;
}
inline fn __zf_add_o(a: i64, b: i64) ?i64 {
    // El bit de desbordamiento de la CPU (`add` + `jo`).
    const r = @addWithOverflow(a, b);
    return if (r[1] != 0) null else r[0];
}
inline fn __zf_sub_o(a: i64, b: i64) ?i64 {
    const r = a -% b;
    if (((a ^ b) & (a ^ r)) < 0) return null;
    return r;
}
inline fn __zf_mul_o(a: i64, b: i64) ?i64 {
    // `imul` + `jo`: más barato que multiplicar en 128 bits.
    const r = @mulWithOverflow(a, b);
    return if (r[1] != 0) null else r[0];
}
inline fn __zf_neg_o(a: i64) ?i64 {
    if (a == std.math.minInt(i64)) return null;
    return -a;
}
inline fn __zf_floordiv_o(a: i64, b: i64) ?i64 {
    if (b == 0 or (b == -1 and a == std.math.minInt(i64))) return null;
    const q = @divTrunc(a, b);
    return if (@rem(a, b) != 0 and ((a < 0) != (b < 0))) q - 1 else q;
}
inline fn __zf_mod_o(a: i64, b: i64) ?i64 {
    if (b == 0) return null;
    if (b == -1) return 0;
    const r = @rem(a, b);
    return if (r != 0 and ((r < 0) != (b < 0))) r + b else r;
}
inline fn __zf_acc_out_o(a: i128) ?i64 {
    if (a > std.math.maxInt(i64) or a < std.math.minInt(i64)) return null;
    return @truncate(a);
}
/// El índice real de `xs[i]` (con los negativos de Python), o null. El
/// camino normal es una sola comparación sin signo: un negativo, visto
/// sin signo, es enorme y cae al camino lento.
inline fn __zf_ix(len: usize, i: i64) ?usize {
    const u: u64 = @bitCast(i);
    if (u < len) return @intCast(u);
    return __zf_ix_neg(len, i);
}
fn __zf_ix_neg(len: usize, i: i64) ?usize {
    @branchHint(.cold);
    if (i >= 0) return null;
    const j = i + @as(i64, @intCast(len));
    if (j < 0) return null;
    return @intCast(j);
}
inline fn __zf_ld_o(xs: []i64, i: i64) ?i64 {
    const j = __zf_ix(xs.len, i) orelse return null;
    return xs[j];
}
inline fn __zf_st_o(xs: []i64, i: i64, v: i64) bool {
    const j = __zf_ix(xs.len, i) orelse return false;
    xs[j] = v;
    return true;
}
/// La longitud es siempre `max(n, 0)`, sin ramas que la escondan: así el
/// optimizador la conoce (con `n` constante, `f(10)`, especializa los
/// bucles sobre la lista como haría con un array). Se reserva al menos un
/// elemento para que liberar sea siempre lo mismo.
inline fn __zf_list_alloc(n: i64) []i64 {
    const len: usize = @intCast(@max(n, 0));
    const buf = __zy_gc_atomic.alloc(i64, @max(len, 1)) catch @panic("MemoryError");
    return buf.ptr[0..len];
}
inline fn __zf_list_range(a: i64, b: i64) []i64 {
    const xs = __zf_list_alloc(b -| a);
    for (xs, 0..) |*x, i| x.* = a + @as(i64, @intCast(i));
    return xs;
}
inline fn __zf_list_rep(v: i64, n: i64) []i64 {
    const xs = __zf_list_alloc(n);
    @memset(xs, v);
    return xs;
}
inline fn __zf_list_from(vals: []const i64) []i64 {
    const xs = __zf_list_alloc(@intCast(vals.len));
    @memcpy(xs, vals);
    return xs;
}
/// Suelta una lista de un clon (una vacía sin reservar, `&.{}`, no tiene
/// puntero del montón: `free` la ignora).
inline fn __zf_list_free(xs: []i64) void {
    // An empty list may be the `&.{}` the variable starts with, which is not
    // on the heap; a real one's one-element buffer is the collector's.
    if (xs.len == 0) return;
    __zy_gc_atomic.free(xs.ptr[0..xs.len]);
}
inline fn __zf_ld(xs: []i64, i: i64) i64 {
    const n: i64 = @intCast(xs.len);
    const j = if (i < 0) i + n else i;
    if (j < 0 or j >= n) {
        __zf_overflow();
        return 0;
    }
    return xs[@intCast(j)];
}
inline fn __zf_st(xs: []i64, i: i64, v: i64) void {
    const n: i64 = @intCast(xs.len);
    const j = if (i < 0) i + n else i;
    if (j < 0 or j >= n) {
        __zf_overflow();
        return;
    }
    xs[@intCast(j)] = v;
}
inline fn __zf_sub(a: i64, b: i64) i64 {
    const r = a -% b;
    if (((a ^ b) & (a ^ r)) < 0) __zf_overflow();
    return r;
}
inline fn __zf_mul(a: i64, b: i64) i64 {
    const w = @as(i128, a) * @as(i128, b);
    const r: i64 = @truncate(w);
    if (w != r) __zf_overflow();
    return r;
}
inline fn __zf_neg(a: i64) i64 {
    if (a == std.math.minInt(i64)) { __zf_overflow(); return 0; }
    return -a;
}
// Python floor division / modulo (result sign follows the divisor).
inline fn __zf_floordiv(a: i64, b: i64) i64 {
    if (b == 0 or (b == -1 and a == std.math.minInt(i64))) { __zf_overflow(); return 0; }
    const q = @divTrunc(a, b);
    return if (@rem(a, b) != 0 and ((a < 0) != (b < 0))) q - 1 else q;
}
inline fn __zf_mod(a: i64, b: i64) i64 {
    if (b == 0) { __zf_overflow(); return 0; }
    if (b == -1) return 0;
    const r = @rem(a, b);
    return if (r != 0 and ((r < 0) != (b < 0))) r + b else r;
}

fn __zy_zint(v: anytype) ZyInt {
    const T = @TypeOf(v);
    if (T == ZyInt) return v;
    // A dynamic value that holds a number.
    if (T == ZyAny) return v.asZyInt();
    // bool is a subtype of int in Python: True -> 1, False -> 0.
    if (T == bool) return ZyInt.fromI64(@intFromBool(v));
    // An `IntEnum` member: its value.
    if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one and @typeInfo(@typeInfo(T).pointer.child) == .@"struct") {
        if (comptime @hasField(@typeInfo(T).pointer.child, "_value_")) return __zy_zint(__zy_conv_as(ZyInt, v._value_));
    }
    // A machine integer of any width and sign (an i128 accumulator, a u64):
    // every value it holds.
    if (comptime @typeInfo(T) == .int) return ZyInt.fromInt(v);
    return ZyInt.fromI64(@intCast(v));
}

// Widen any integer / ZyInt to a native i128 for promoted accumulator math.
fn __zy_as_i128(v: anytype) i128 {
    const T = @TypeOf(v);
    if (T == ZyInt) {
        if (v.isBig()) {
            return v.bigPtr().toInt(i128) catch @panic("OverflowError: value exceeds i128 accumulator range");
        }
        return v.small();
    }
    if (T == bool) return @intFromBool(v);
    return @intCast(v);
}

/// A dynamic arithmetic result and whether it is a fresh int
/// (`expr.emitDynArithTmp`).
const __ZyDynTmp = struct { v: ZyAny, f: bool };
/// A fresh dynamic int made for one operation and used by it: freed unless
/// it is the result itself.
inline fn __zy_any_int_drop(t: ZyAny, r: ZyAny) void {
    if (t != .int) return;
    const ri: i64 = if (r == .int) r.int.r else 0;
    __zy_int_drop(t.int, ZyInt{ .r = ri });
}
/// A big int made for one operation and used by it (`(x << 13)` in
/// `(x << 13) & M`): its box goes back, unless it is the result itself.
inline fn __zy_int_drop(t: ZyInt, r: ZyInt) void {
    if (t.isBig() and t.r != r.r) __zy_free(t);
}
/// `__zy_int_drop` after a call whose result may be anything. The call
/// only read the int (`freshness.argOnlyRead`: a parameter it borrows, never
/// kept nor given back, or one it copies), so nothing it returns holds it,
/// except that very int when the result is one.
inline fn __zy_int_drop_any(t: ZyInt, r: anytype) void {
    if (!t.isBig()) return;
    if (@TypeOf(r) == ZyInt) {
        if (t.r == r.r) return;
    }
    __zy_free(t);
}
fn __zy_free(v: ZyInt) void {
    if (__zy_memcheck == 1) return;
    var m = v;
    m.deinit();
}

fn __zy_toF64(v: anytype) f64 {
    const T = @TypeOf(v);
    if (T == ZyInt) return v.toF64();
    if (T == ZyAny) return v.asF64();
    return switch (@typeInfo(T)) {
        .int, .comptime_int => @floatFromInt(v),
        .float, .comptime_float => @floatCast(v),
        .bool => if (v) 1.0 else 0.0,
        else => @compileError("cannot convert to f64"),
    };
}

/// Python's order of two numbers (int, bool or float), exact as CPython's
/// float_richcompare: an int is never rounded to a float to be compared
/// (`2**53 + 1 != float(2**53)`, `10**400 < inf`). Null when a float is nan
/// (unordered: every comparison is false but `!=`).
fn __zy_num_order(a: anytype, b: anytype) ?std.math.Order {
    const A = @TypeOf(a);
    const B = @TypeOf(b);
    const af = comptime @typeInfo(A) == .float or @typeInfo(A) == .comptime_float;
    const bf = comptime @typeInfo(B) == .float or @typeInfo(B) == .comptime_float;
    if (comptime af and bf) {
        const x: f64 = a;
        const y: f64 = b;
        if (std.math.isNan(x) or std.math.isNan(y)) return null;
        return std.math.order(x, y);
    }
    // A dynamic value: the number it holds.
    if (comptime A == ZyAny) return if (a.isNumeric()) (if (ZyAny.numOrderWith(b, a)) |o| o.invert() else null) else __zy_num_order(a.asF64(), b);
    if (comptime B == ZyAny) return if (b.isNumeric()) ZyAny.numOrderWith(a, b) else __zy_num_order(a, b.asF64());
    if (comptime af) return if (__zy_int_float_order(b, a)) |o| o.invert() else null;
    if (comptime bf) return __zy_int_float_order(a, b);
    return __zy_zint(a).cmp(__zy_zint(b));
}
/// `__zy_num_order` as the comparison `op` (`<`, `<=`, `>`, `>=`, `==`, `!=`).
inline fn __zy_num_cmp(a: anytype, b: anytype, comptime op: []const u8) bool {
    // Two floats (a `float32` and a Python float): the machine's comparison,
    // which is Python's (a NaN is unequal to all, and unordered).
    const af = comptime @typeInfo(@TypeOf(a)) == .float or @typeInfo(@TypeOf(a)) == .comptime_float;
    const bf = comptime @typeInfo(@TypeOf(b)) == .float or @typeInfo(@TypeOf(b)) == .comptime_float;
    if (comptime af and bf) {
        const x: f64 = a;
        const y: f64 = b;
        return if (comptime std.mem.eql(u8, op, "<")) x < y else if (comptime std.mem.eql(u8, op, "<=")) x <= y else if (comptime std.mem.eql(u8, op, ">")) x > y else if (comptime std.mem.eql(u8, op, ">=")) x >= y else if (comptime std.mem.eql(u8, op, "==")) x == y else x != y;
    }
    const o = __zy_num_order(a, b) orelse return comptime std.mem.eql(u8, op, "!=");
    return if (comptime std.mem.eql(u8, op, "<")) o == .lt else if (comptime std.mem.eql(u8, op, "<=")) o != .gt else if (comptime std.mem.eql(u8, op, ">")) o == .gt else if (comptime std.mem.eql(u8, op, ">=")) o != .lt else if (comptime std.mem.eql(u8, op, "==")) o == .eq else o != .eq;
}
/// An int (native, `ZyInt` or bool) against a float.
fn __zy_int_float_order(i: anytype, f0: anytype) ?std.math.Order {
    const f: f64 = f0;
    if (std.math.isNan(f)) return null;
    if (std.math.isInf(f)) return if (f > 0) .lt else .gt;
    const I = @TypeOf(i);
    if (comptime I == bool) return std.math.order(@as(f64, if (i) 1.0 else 0.0), f);
    if (comptime I != ZyInt and @typeInfo(I) != .int and @typeInfo(I) != .comptime_int) return __zy_int_float_order(__zy_zint(i), f);
    const v: i64 = if (comptime I == ZyInt) (if (i.isBig()) (i.bigPtr().toInt(i64) catch return __zy_bigint_float_order(i, f)) else i.small()) else (std.math.cast(i64, i) orelse return __zy_bigint_float_order(__zy_zint(i), f));
    // Up to 2**53 an int is exactly a float.
    if (v >= -(1 << 53) and v <= (1 << 53)) return std.math.order(@as(f64, @floatFromInt(v)), f);
    // Beyond, a float of 2**63 or more is past every i64; below that its
    // integer part is an exact i64, and its fraction decides a tie.
    if (f >= 9223372036854775808.0) return .lt;
    if (f < -9223372036854775808.0) return .gt;
    const t = @trunc(f);
    const ti: i64 = @intFromFloat(t);
    if (v != ti) return std.math.order(v, ti);
    return std.math.order(0.0, f - t);
}
/// An int wider than i64 against a finite float: a float under 2**63 is
/// smaller in magnitude; any larger float is an integer, compared exactly.
noinline fn __zy_bigint_float_order(i: ZyInt, f: f64) std.math.Order {
    const pos = i.cmp(ZyInt.fromI64(0)) == .gt;
    if (@abs(f) < 9223372036854775808.0) return if (pos) .gt else .lt;
    const fr = std.math.frexp(f);
    const m: i64 = @intFromFloat(std.math.ldexp(fr.significand, 53));
    const exact = ZyInt.fromI64(m).bit_lshift(ZyInt.fromI64(fr.exponent - 53));
    return i.cmp(exact);
}

/// A number as the number of type `K` (a dict's key, a set's element)
/// equal to it, or null when none is (`2.5` as an int, `2**53 + 1` as a
/// float): `1.0 in {1: 'a'}` finds the key 1.
fn __zy_num_as(comptime K: type, x: anytype) ?K {
    const X = @TypeOf(x);
    if (comptime X == ZyAny) return switch (x) {
        .int => |v| __zy_num_as(K, v),
        .float => |v| __zy_num_as(K, v),
        .boolean => |v| __zy_num_as(K, v),
        else => null,
    };
    if (comptime @typeInfo(K) == .float) {
        const f: f64 = __zy_toF64(x);
        if (__zy_num_order(x, f) != .eq) return null;
        return @floatCast(f);
    }
    if (comptime K == bool) {
        if (__zy_num_order(x, @as(i64, 1)) == .eq) return true;
        if (__zy_num_order(x, @as(i64, 0)) == .eq) return false;
        return null;
    }
    // An int type: a float that is a whole number, a bool, a wider int.
    const z: ZyInt = if (comptime X == bool) ZyInt.fromI64(@intFromBool(x)) else if (comptime @typeInfo(X) == .float or @typeInfo(X) == .comptime_float) blk: {
        const f: f64 = x;
        if (!std.math.isFinite(f) or @trunc(f) != f) return null;
        if (@abs(f) < 9223372036854775808.0) break :blk ZyInt.fromI64(@intFromFloat(f));
        const fr = std.math.frexp(f);
        break :blk ZyInt.fromI64(@intFromFloat(std.math.ldexp(fr.significand, 53))).bit_lshift(ZyInt.fromI64(fr.exponent - 53));
    } else __zy_zint(x);
    if (comptime K == ZyInt) return z;
    if (z.isBig()) return z.bigPtr().toInt(K) catch null;
    return std.math.cast(K, z.small());
}
/// Whether `T` and `K` are numbers of two kinds (an int and a float...).
fn __zy_num_mix(comptime T: type, comptime K: type) bool {
    if (@typeInfo(T) == .optional or @typeInfo(K) == .optional) return false;
    const a = __zy_num_kind(T);
    const b = __zy_num_kind(K);
    return a != 0 and b != 0 and a != b;
}

/// An index or a count as a C `ssize_t` (`xs.pop(2**70)` is Python's
/// OverflowError; a value that is no int, its TypeError).
fn __zy_ssize_try(v: anytype) __zy_RErr!i64 {
    const T = @TypeOf(v);
    if (comptime T == i64) return v;
    if (comptime T == bool) return @intFromBool(v);
    if (comptime @typeInfo(T) == .int or @typeInfo(T) == .comptime_int) return std.math.cast(i64, v) orelse __zy_raise(__ZY_OVERFLOW_ERROR, "Python int too large to convert to C ssize_t");
    if (comptime T == ZyAny) {
        if (v == .int) return __zy_ssize_try(v.int);
        if (v == .boolean) return @intFromBool(v.boolean);
        return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object cannot be interpreted as an integer", .{__zy_type_repr_name(__zy_dyn_typename(v))}) catch "TypeError");
    }
    if (comptime T == ZyInt) {
        if (!v.isBig()) return v.small();
        return v.bigPtr().toInt(i64) catch __zy_raise(__ZY_OVERFLOW_ERROR, "Python int too large to convert to C ssize_t");
    }
    return __zy_conv_as(i64, v);
}

fn __zy_div(a: f64, b: f64) f64 {
    return a / b;
}

/// What `int()` and `float()` read from a text: Unicode decimal digits
/// as their ASCII digit and Unicode spaces as a space (`int("٣٤")` is 34).
/// Anything else beyond ASCII becomes a byte no number has.
fn __zy_ascii_digits(s: []const u8) []const u8 {
    if (__zy_str_ascii(s)) return s;
    var out = std.ArrayList(u8).empty;
    var i: usize = 0;
    while (i < s.len) {
        const d = __zy_cp_at(s, i);
        const c = d.cp;
        out.append(__zy_heap, if (c < 0x80) @intCast(c) else if (__zy_cp_space(c)) ' ' else if (__zy_ucd.rec(c).decimal >= 0) '0' + @as(u8, @intCast(__zy_ucd.rec(c).decimal)) else 0x7F) catch @panic("MemoryError");
        i += d.size;
    }
    return out.items;
}

/// `float(s)` con las reglas de Python: espacios alrededor, signo, `_`
/// solo entre dígitos, `inf`/`infinity`/`nan` en cualquier caja. Nada de
/// hexadecimal (eso es `float.fromhex`). null si el texto no es un float.
fn __zy_parse_float(s0: []const u8) ?f64 {
    const s = __zy_ascii_digits(s0);
    const t = std.mem.trim(u8, s, " \t\n\r\x0b\x0c");
    if (t.len == 0) return null;
    var body = t;
    var neg = false;
    if (body[0] == '+' or body[0] == '-') { neg = body[0] == '-'; body = body[1..]; }
    if (std.ascii.eqlIgnoreCase(body, "inf") or std.ascii.eqlIgnoreCase(body, "infinity"))
        return if (neg) -std.math.inf(f64) else std.math.inf(f64);
    if (std.ascii.eqlIgnoreCase(body, "nan")) return std.math.nan(f64);
    var buf: [128]u8 = undefined;
    if (t.len > buf.len) return std.fmt.parseFloat(f64, t) catch null;
    var n: usize = 0;
    var digits: usize = 0;
    for (t, 0..) |c, i| {
        switch (c) {
            '0'...'9' => digits += 1,
            '.', 'e', 'E', '+', '-' => {},
            '_' => {
                const prev_ok = i > 0 and std.ascii.isDigit(t[i - 1]);
                const next_ok = i + 1 < t.len and std.ascii.isDigit(t[i + 1]);
                if (!prev_ok or !next_ok) return null;
                continue;
            },
            else => return null,
        }
        buf[n] = c;
        n += 1;
    }
    if (digits == 0) return null;
    return std.fmt.parseFloat(f64, buf[0..n]) catch null;
}

/// `int(s, base)` con las reglas de Python: espacios alrededor, signo,
/// prefijo 0x/0o/0b (base 0 lo detecta), `_` entre dígitos, y enteros de
/// cualquier tamaño. null si el texto no es un entero en esa base.
fn __zy_parse_int(s0: []const u8, base: u8) ?ZyInt {
    const s = __zy_ascii_digits(s0);
    var t = std.mem.trim(u8, s, " \t\n\r\x0b\x0c");
    var neg = false;
    if (t.len > 0 and (t[0] == '+' or t[0] == '-')) { neg = t[0] == '-'; t = t[1..]; }
    var rdx: u8 = base;
    var prefixed = false;
    if (t.len >= 2 and t[0] == '0') {
        const p = t[1] | 0x20;
        if ((base == 0 or base == 16) and p == 'x') { rdx = 16; prefixed = true; }
        else if ((base == 0 or base == 8) and p == 'o') { rdx = 8; prefixed = true; }
        else if ((base == 0 or base == 2) and p == 'b') { rdx = 2; prefixed = true; }
        if (prefixed) t = t[2..];
    }
    if (rdx == 0) {
        rdx = 10;
        // Base 0 no admite ceros a la izquierda ("010"), salvo el propio cero.
        if (t.len > 1 and t[0] == '0') {
            for (t) |c| if (c != '0' and c != '_') return null;
        }
    }
    if (rdx < 2 or rdx > 36) return null;
    // Tras el prefijo se admite un `_` inicial ("0x_ff").
    if (prefixed and t.len > 0 and t[0] == '_') t = t[1..];
    if (t.len == 0) return null;
    var small: i64 = 0;
    var fits = true;
    var ndig: usize = 0;
    for (t, 0..) |c, i| {
        if (c == '_') {
            if (i == 0 or i + 1 == t.len or t[i + 1] == '_') return null;
            continue;
        }
        const d: u8 = switch (c) {
            '0'...'9' => c - '0',
            'a'...'z' => c - 'a' + 10,
            'A'...'Z' => c - 'A' + 10,
            else => return null,
        };
        if (d >= rdx) return null;
        ndig += 1;
        if (fits) {
            const m = @mulWithOverflow(small, @as(i64, rdx));
            const a = @addWithOverflow(m[0], @as(i64, d));
            if (m[1] != 0 or a[1] != 0) fits = false else small = a[0];
        }
    }
    if (ndig == 0) return null;
    if (fits) return ZyInt.fromI64(if (neg) -small else small);
    // Grande: los dígitos sin `_` a big-int.
    const clean = __zy_heap.alloc(u8, t.len) catch @panic("MemoryError");
    defer __zy_heap.free(clean);
    var n: usize = 0;
    for (t) |c| if (c != '_') { clean[n] = c; n += 1; };
    var m = std.math.big.int.Managed.init(__zy_heap) catch @panic("MemoryError");
    m.setString(rdx, clean[0..n]) catch { m.deinit(); return null; };
    if (neg) m.negate();
    return ZyInt.fromManaged(&m);
}

fn __zy_int_msg(s: []const u8, base: u8) []const u8 {
    var b: [64]u8 = undefined;
    const head = std.fmt.bufPrint(&b, "invalid literal for int() with base {d}: ", .{base}) catch "";
    return std.mem.concat(__zy_heap, u8, &.{ head, __zy_repr(s) }) catch "invalid literal for int()";
}
fn __zy_float_msg(s: []const u8) []const u8 {
    return std.mem.concat(__zy_heap, u8, &.{ "could not convert string to float: ", __zy_repr(s) }) catch "could not convert string to float";
}

fn __zy_float(v: anytype) f64 {
    const T = @TypeOf(v);
    // A dynamic value holding a text: the text's number.
    if (T == ZyAny) if (v == .str) return __zy_float(v.str);
    if (T == ZyAny) if (v == .obj or v == .none) return __zy_float_try(v) catch __zy_unhandled();
    if (T == ZyBytes) return __zy_float(v.data);
    // None (an optional's, or as a value of its own): Python's TypeError.
    if (comptime @typeInfo(T) == .optional) return if (v) |x| __zy_float(x) else @panic("TypeError: float() argument must be a string or a real number, not 'NoneType'");
    if (comptime T == void or T == @TypeOf(null)) @panic("TypeError: float() argument must be a string or a real number, not 'NoneType'");
    // An array of `math` of one element: that element.
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_nd")) return v.onlyF64();
    if (comptime isStringType(T)) return __zy_parse_float(v) orelse {
        @branchHint(.cold);
        @panic(std.mem.concat(__zy_heap, u8, &.{ "ValueError: ", __zy_float_msg(v) }) catch "ValueError");
    };
    return __zy_toF64(v);
}
fn __zy_float_try(v: anytype) __zy_RErr!f64 {
    const T = @TypeOf(v);
    if (T == ZyAny) if (v == .str) return __zy_float_try(v.str);
    if (T == ZyAny) if (v == .obj and v.obj.vt == __zy_obj_vt(ZyBytes)) return __zy_float_try(@as(*ZyBytes, @ptrCast(@alignCast(v.obj.ptr))).data);
    if (T == ZyAny) if (v == .obj and v.obj.vt == __zy_obj_vt(ZyBytearray)) return __zy_float_try(@as(*ZyBytearray, @ptrCast(@alignCast(v.obj.ptr))).items.items);
    // None held as a dynamic value: no number.
    if (T == ZyAny) if (v == .none) return __zy_raise(__ZY_TYPE_ERROR, "float() argument must be a string or a real number, not 'NoneType'");
    // An object of a subclass of a built-in type whose class has no
    // `__float__`: its value's (`float(MyStr("2.5"))`).
    if (T == ZyAny) if (v == .obj) if (v.obj.vt.value) |val| if (!__zy_rt_has(v, "__float__")) return __zy_float_try(val(v.obj.ptr));
    // A `math` array of one element (of rank 0 or not): that element, as
    // the library converts it; of more, its TypeError.
    if (T == ZyAny) if (v == .obj) if (v.obj.vt.nd_list) |nl| {
        var x = nl(v.obj.ptr);
        while (x == .list or x == .tuple) {
            const items = x.seq().items.items;
            if (items.len != 1) return __zy_raise(__ZY_TYPE_ERROR, "only length-1 arrays can be converted to Python scalars");
            x = items[0];
        }
        return __zy_float_try(x);
    };
    // An object (a `Fraction`, a `Decimal`): its `__float__`, else its
    // `__index__`; anything else is no number.
    if (T == ZyAny) if (v == .obj) {
        if (__zy_rt_has(v, "__float__")) {
            const r = try __zy_dyn_callmethod_try(v, "__float__", .{}, __zy_kwdict(.{}));
            if (r != .float) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}.__float__ returned non-float (type {s})", .{ __zy_type_repr_name(__zy_dyn_typename(v)), __zy_type_repr_name(__zy_dyn_typename(r)) }) catch "TypeError");
            return r.float;
        }
        if (__zy_rt_has(v, "__index__")) return (try __zy_dyn_callmethod_try(v, "__index__", .{}, __zy_kwdict(.{}))).asF64();
        return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "float() argument must be a string or a real number, not '{s}'", .{__zy_type_repr_name(__zy_dyn_typename(v))}) catch "TypeError");
    };
    // `float(b"3.5")`: the text the bytes spell.
    if (comptime T == ZyBytes) return __zy_float_try(v.data);
    if (comptime T == ZyBytearray) return __zy_float_try(v.items.items);
    if (comptime isStringType(T)) return __zy_parse_float(v) orelse __zy_raise(__ZY_VALUE_ERROR, __zy_float_msg(v));
    if (comptime @typeInfo(T) == .optional) return if (v) |x| __zy_float_try(x) else __zy_raise(__ZY_TYPE_ERROR, "float() argument must be a string or a real number, not 'NoneType'");
    if (comptime T == void or T == @TypeOf(null)) return __zy_raise(__ZY_TYPE_ERROR, "float() argument must be a string or a real number, not 'NoneType'");
    return __zy_toF64(v);
}

/// El valor de `i` al salir de `while i < hi: ...; i += st` que empezó en
/// `lo`: el primero que ya no cumple la condición (`lo` si no dio vueltas).
fn __zy_range_final(lo: ZyInt, hi: ZyInt, st: ZyInt) ZyInt {
    if (lo.isBig() or hi.isBig() or st.isBig()) {
        // Enteros grandes: la misma cuenta con aritmética exacta.
        const zero = ZyInt.fromI64(0);
        const pos = ZyInt.cmp(st, zero) == .gt;
        const d = if (pos) ZyInt.sub(hi, lo) else ZyInt.sub(lo, hi);
        if (ZyInt.cmp(d, zero) != .gt) return lo;
        const sa = if (pos) st else ZyInt.neg(st);
        const n = ZyInt.floordiv(ZyInt.sub(ZyInt.add(d, sa), ZyInt.fromI64(1)), sa);
        return ZyInt.add(lo, ZyInt.mul(n, st));
    }
    const l: i128 = lo.small();
    const h: i128 = hi.small();
    const s: i128 = st.small();
    const n: i128 = if (s > 0)
        (if (h > l) @divFloor(h - l + s - 1, s) else 0)
    else if (l > h) @divFloor(l - h - s - 1, -s) else 0;
    const r = l + n * s;
    if (r >= std.math.minInt(i62) and r <= std.math.maxInt(i62)) return ZyInt.fromI64(@intCast(r));
    return ZyInt.add(ZyInt.fromI64(@intCast(l)), ZyInt.mul(ZyInt.fromI64(@intCast(n)), ZyInt.fromI64(@intCast(s))));
}
fn __zy_int(v: anytype) ZyInt {
    const T = @TypeOf(v);
    if (T == ZyInt) return v;
    // `int(b"42")`: los bytes como texto ASCII, igual que Python.
    if (T == ZyBytes or T == ZyBytearray or T == *ZyBytearray) return __zy_int_base(__zy_b_view(v), 10);
    // An array of `math` of one element (an item of an array of rank known
    // when it runs): its element's.
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_nd")) return __zy_int(v.onlyElem() catch __zy_unhandled());
    // Un valor dinámico decide en ejecución: si guarda texto se analiza,
    // y si no se convierte el número que lleve dentro.
    if (T == ZyAny) return switch (v) {
        .str => |x| __zy_int_base(x, 10),
        else => __zy_dyn_int(v) catch __zy_unhandled(),
    };
    return switch (@typeInfo(T)) {
        // (A machine integer of any width: every value it holds.)
        .int => ZyInt.fromInt(v),
        .comptime_int => ZyInt.fromI64(v),
        .float, .comptime_float => __zy_int_of_float(v),
        .bool => ZyInt.fromI64(if (v) 1 else 0),
        // An optional the program already knows holds a value.
        .optional => if (v) |x| __zy_int(x) else @panic("TypeError: int() argument must be a string, a bytes-like object or a real number, not 'NoneType'"),
        // None as a value of its own (what a call that gives nothing gives).
        .void, .null => @panic("TypeError: int() argument must be a string, a bytes-like object or a real number, not 'NoneType'"),
        else => blk: {
            if (comptime isStringType(T)) break :blk __zy_int_base(v, 10);
            @compileError("cannot convert to int");
        },
    };
}
fn __zy_int_try(v: anytype) __zy_RErr!ZyInt {
    const T = @TypeOf(v);
    if (T == ZyAny) {
        if (v == .str) return __zy_int_base_try(v.str, 10);
        // An object of a subclass of a built-in type whose class has no
        // `__int__` / `__index__`: its value's (`int(MyStr("42"))`).
        if (v == .obj) if (v.obj.vt.value) |val| if (!__zy_rt_has(v, "__int__") and !__zy_rt_has(v, "__index__")) return __zy_int_try(val(v.obj.ptr));
        return __zy_dyn_int(v);
    }
    if (comptime isStringType(T)) return __zy_int_base_try(v, 10);
    if (T == ZyBytes or T == ZyBytearray or T == *ZyBytearray) return __zy_int_base_try(__zy_b_view(v), 10);
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_nd")) return __zy_int(try v.onlyElem());
    // None (an optional's, or as a value of its own): Python's TypeError.
    if (comptime @typeInfo(T) == .optional) return if (v) |x| __zy_int_try(x) else __zy_raise(__ZY_TYPE_ERROR, "int() argument must be a string, a bytes-like object or a real number, not 'NoneType'");
    if (comptime T == void or T == @TypeOf(null)) return __zy_raise(__ZY_TYPE_ERROR, "int() argument must be a string, a bytes-like object or a real number, not 'NoneType'");
    return __zy_int(v);
}
/// `int(x)` de un float: trunca hacia cero; inf y nan no tienen entero.
fn __zy_int_of_float(v: anytype) ZyInt {
    const f: f64 = v;
    if (std.math.isNan(f)) @panic("ValueError: cannot convert float NaN to integer");
    if (std.math.isInf(f)) @panic("OverflowError: cannot convert float infinity to integer");
    if (f > -9.2e18 and f < 9.2e18) return ZyInt.fromI64(@intFromFloat(f));
    // Más allá de i64: el valor exacto del float, por su forma decimal.
    var buf: [400]u8 = undefined;
    const txt = std.fmt.bufPrint(&buf, "{d:.0}", .{@trunc(f)}) catch @panic("OverflowError: int too large");
    return __zy_parse_int(txt, 10) orelse ZyInt.fromI64(0);
}

// `int(str, base)`: base 0 detecta el prefijo.
fn __zy_int_base(s0: anytype, base: anytype) ZyInt {
    const s = __zy_text_arg(s0);
    const radix: u8 = @intCast(base);
    return __zy_parse_int(s, radix) orelse {
        @branchHint(.cold);
        @panic(std.mem.concat(__zy_heap, u8, &.{ "ValueError: ", __zy_int_msg(s, radix) }) catch "ValueError");
    };
}
fn __zy_int_base_try(s0: anytype, base: anytype) __zy_RErr!ZyInt {
    const s = __zy_text_arg(s0);
    const radix: u8 = @intCast(base);
    return __zy_parse_int(s, radix) orelse __zy_raise(__ZY_VALUE_ERROR, __zy_int_msg(s, radix));
}

fn isStringType(comptime __ZT: type) bool {
    return switch (@typeInfo(__ZT)) {
        // (A `Ptr[u8]`, `[*]u8`, is memory, not text.)
        .pointer => |p| (p.size != .many and p.size != .c) and (p.child == u8) or (@typeInfo(p.child) == .array and @typeInfo(p.child).array.child == u8),
        else => false,
    };
}

fn __zy_ipow(base: anytype, exp: anytype) @TypeOf(base) {
    const T = @TypeOf(base);
    if (exp < 0) {
        if (base == 0) @panic("ZeroDivisionError: zero to a negative power");
        @panic("ValueError: int ** negative int is a float in Python; write float(a) ** b in Zython");
    }
    var result: T = 1;
    var sq: T = base;
    var e = exp;
    while (e > 0) {
        if (e & 1 == 1) result *= sq;
        e >>= 1;
        if (e > 0) sq *= sq;
    }
    return result;
}

// `divmod(a, b)` -> (a // b, a % b) as a 2-tuple, with Python floor-division
// / signed-modulo semantics. Integers route through ZyInt (arbitrary
// precision); floats use @divFloor / @mod.
fn __zy_isFloatType(comptime __ZT: type) bool {
    return @typeInfo(__ZT) == .float or @typeInfo(__ZT) == .comptime_float;
}

fn __zy_DivmodT(comptime __zy_A: type, comptime __zy_B: type) type {
    // (A value of any type: ints or floats, decided when it runs.)
    if (__zy_A == ZyAny or __zy_B == ZyAny) return struct { ZyAny, ZyAny };
    if (__zy_isFloatType(__zy_A) or __zy_isFloatType(__zy_B)) return struct { f64, f64 };
    return struct { ZyInt, ZyInt };
}
/// `divmod(a, b)`: ZeroDivisionError when `b` is zero.
fn __zy_divmod_try(a: anytype, b: anytype) __zy_RErr!__zy_DivmodT(@TypeOf(a), @TypeOf(b)) {
    const __zy_A = @TypeOf(a);
    const __zy_B = @TypeOf(b);
    if (comptime __zy_A == ZyAny or __zy_B == ZyAny) {
        const x = ZyAny.from(a);
        const y = ZyAny.from(b);
        return .{ try ZyAny.arithTry(x, y, 'f'), try ZyAny.arithTry(x, y, 'm') };
    }
    if (comptime __zy_isFloatType(__zy_A) or __zy_isFloatType(__zy_B)) {
        const fb = __zy_toF64(b);
        if (fb == 0) return __zy_raise(__ZY_ZERO_DIVISION_ERROR, "division by zero");
        const qm = __zy_fdivmod(__zy_toF64(a), fb);
        return .{ qm[0], qm[1] };
    } else {
        const za = __zy_zint(a);
        const zb = __zy_zint(b);
        if (zb.eq(ZyInt.fromI64(0))) return __zy_raise(__ZY_ZERO_DIVISION_ERROR, "division by zero");
        return .{ za.floordiv(zb), za.mod(zb) };
    }
}
fn __zy_divmod(a: anytype, b: anytype) __zy_DivmodT(@TypeOf(a), @TypeOf(b)) {
    return __zy_divmod_try(a, b) catch __zy_unhandled();
}

// `round(x)` / `round(x, ndigits)`. With no ndigits (or ndigits null) returns
// an int using banker's rounding (round-half-to-even, as Python). With
// ndigits it returns a float rounded to that many decimal places.
fn __zy_round(x: anytype, ndigits: anytype) blk: {
    const __zy_N = @TypeOf(ndigits);
    // (A dynamic value may be an object: what its `__round__` gives.)
    if (@TypeOf(x) == ZyAny) break :blk ZyAny;
    if (__zy_N == @TypeOf(null)) break :blk ZyInt;
    // Un entero redondeado a `n` cifras sigue siendo un entero.
    if (@TypeOf(x) == ZyInt or @typeInfo(@TypeOf(x)) == .int or @typeInfo(@TypeOf(x)) == .comptime_int or @TypeOf(x) == bool) break :blk ZyInt;
    break :blk f64;
} {
    const XT = @TypeOf(x);
    if (comptime XT == ZyAny) {
        // An object (a `Decimal`, a `Fraction`): its `__round__`.
        if (x == .obj) return if (comptime @TypeOf(ndigits) == @TypeOf(null))
            __zy_dyn_callmethod(x, "__round__", .{}, __zy_kwdict(.{}))
        else
            __zy_dyn_callmethod(x, "__round__", .{ZyAny.from(ndigits)}, __zy_kwdict(.{}));
        if (x == .int) return ZyAny.from(__zy_round(x.int, ndigits));
        return ZyAny.from(__zy_round(x.asF64(), ndigits));
    }
    if (comptime @TypeOf(ndigits) != @TypeOf(null) and (XT == ZyInt or @typeInfo(XT) == .int or @typeInfo(XT) == .comptime_int or XT == bool)) {
        const zx: ZyInt = if (XT == ZyInt) x else if (XT == bool) ZyInt.fromI64(@intFromBool(x)) else ZyInt.fromI64(@intCast(x));
        const nd: i64 = __zy_conv_as(i64, ndigits);
        if (nd >= 0) return zx;
        // Mitad al par, en la cifra `-nd`: exacto para cualquier tamaño.
        const f = ZyInt.fromI64(10).powi(ZyInt.fromI64(-nd));
        const q = zx.floordiv(f);
        const r = zx.mod(f);
        const twice = r.add(r);
        const c = twice.cmp(f);
        const up = c == .gt or (c == .eq and q.mod(ZyInt.fromI64(2)).cmp(ZyInt.fromI64(0)) != .eq);
        const qq = if (up) q.add(ZyInt.fromI64(1)) else q;
        return qq.mul(f);
    }
    const fx = __zy_toF64(x);
    const __zy_N = @TypeOf(ndigits);
    if (comptime __zy_N == @TypeOf(null)) {
        return ZyInt.fromI128(@intFromFloat(__zy_round_half_even(fx)));
    } else {
        const nd: i64 = __zy_conv_as(i64, ndigits);
        return __zy_round_digits(fx, nd);
    }
}

// `round(x, n)` con la misma respuesta que Python.
//
// Multiplicar por 10^n y redondear **no** vale: `2.675` no es exactamente
// 2.675 en binario sino un pelo menos, así que Python devuelve 2.67 y la
// multiplicación devolvía 2.68. Python redondea sobre la representación
// decimal exacta del double; aquí se hace lo mismo pidiéndole al formateador
// —que redondea correctamente— esos decimales, y volviendo a leer el número.
fn __zy_round_digits(x: f64, nd: i64) f64 {
    if (!std.math.isFinite(x)) return x;
    if (nd <= 0) {
        if (nd == 0) return __zy_round_half_even(x);
        const factor = __zy_c_pow(10.0, @as(f64, @floatFromInt(-nd)));
        return __zy_round_half_even(x / factor) * factor;
    }
    if (nd > 17) return x;
    // `snprintf` de la libc: convierte con redondeo exacto sobre el valor
    // binario, que es lo mismo que hace Python. El formateador de Zig
    // redondea sobre la representación más corta y daba 2.68.
    var buf: [512]u8 = undefined;
    const n = snprintf(&buf, buf.len, "%.*f", @as(c_int, @intCast(nd)), x);
    if (n <= 0 or @as(usize, @intCast(n)) >= buf.len) return x;
    return std.fmt.parseFloat(f64, buf[0..@intCast(n)]) catch x;
}
extern fn snprintf(buf: [*]u8, n: usize, fmt: [*:0]const u8, ...) c_int;

// Round to the nearest integer, ties to even (matches Python's round()).
fn __zy_round_half_even(v: f64) f64 {
    const r = std.math.round(v); // ties away from zero
    if (@abs(v - std.math.trunc(v)) == 0.5) {
        // Exactly halfway: pick the even neighbour.
        const lo = std.math.floor(v);
        const hi = std.math.ceil(v);
        return if (@mod(lo, 2.0) == 0.0) lo else hi;
    }
    return r;
}

// `pow(base, exp)` two-argument form, mirroring the `**` operator: integer
// base/exp with a non-negative exp yields an int; a negative exp (or any
// float operand) yields a float.
fn __zy_pow2(base: anytype, exp: anytype) blk: {
    const __zy_A = @TypeOf(base);
    const __zy_B = @TypeOf(exp);
    if (__zy_isFloatType(__zy_A) or __zy_isFloatType(__zy_B)) break :blk f64;
    break :blk ZyInt; // integer result for the common int**non-negative case
} {
    const __zy_A = @TypeOf(base);
    const __zy_B = @TypeOf(exp);
    if (comptime __zy_isFloatType(__zy_A) or __zy_isFloatType(__zy_B)) {
        return __zy_c_pow(__zy_toF64(base), __zy_toF64(exp));
    } else {
        const zb = __zy_zint(base);
        const ze = __zy_zint(exp);
        return zb.powi(ze);
    }
}

// `pow(base, exp, mod)` three-argument modular exponentiation (integers,
// non-negative exponent), using fast binary exponentiation over ZyInt.
fn __zy_pow3(base: anytype, exp: anytype, modulus: anytype) ZyInt {
    const zmod = __zy_zint(modulus);
    if (zmod.eq(ZyInt.fromI64(0))) @panic("ValueError: pow() 3rd argument cannot be 0");
    var result = ZyInt.fromI64(1).mod(zmod);
    var b = __zy_zint(base).mod(zmod);
    var e = __zy_zint(exp);
    // Exponente negativo: la potencia del inverso modular (Python 3.8+).
    if (e.lt(ZyInt.fromI64(0))) {
        b = __zy_modinv(b, zmod);
        e = e.neg();
    }
    const two = ZyInt.fromI64(2);
    const zero = ZyInt.fromI64(0);
    while (e.gt(zero)) {
        if (e.mod(two).eq(ZyInt.fromI64(1))) {
            result = result.mul(b).mod(zmod);
        }
        e = e.floordiv(two);
        b = b.mul(b).mod(zmod);
    }
    return result;
}

/// El inverso de `a` módulo `m` (Euclides extendido), o ValueError.
fn __zy_modinv(a: ZyInt, m: ZyInt) ZyInt {
    const zero = ZyInt.fromI64(0);
    const m_abs = if (m.lt(zero)) m.neg() else m;
    var old_r = a.mod(m_abs);
    var r = m_abs;
    var old_s = ZyInt.fromI64(1);
    var s = zero;
    while (!r.eq(zero)) {
        const q = old_r.floordiv(r);
        const nr = old_r.sub(q.mul(r));
        old_r = r;
        r = nr;
        const ns = old_s.sub(q.mul(s));
        old_s = s;
        s = ns;
    }
    if (!old_r.eq(ZyInt.fromI64(1))) {
        __zy_raise(__ZY_VALUE_ERROR, "base is not invertible for the given modulus") catch {};
        __zy_unhandled();
    }
    return old_s.mod(m);
}
/// `a // b` con floats: el suelo del cociente (como CPython, a partir del
/// resto para que `a == (a // b) * b + a % b`).
fn __zy_ffloordiv(a: f64, b: f64) f64 {
    return __zy_fdivmod(a, b)[0];
}
/// `divmod(a, b)` of floats, `b` not zero: CPython's `_float_div_mod`
/// (the remainder with the divisor's sign, the quotient snapped to the
/// integer it approximates; `7 // -inf` is -1.0 and `7 % -inf` is -inf).
fn __zy_fdivmod(a: f64, b: f64) struct { f64, f64 } {
    var m = @rem(a, b);
    var div = (a - m) / b;
    if (m != 0) {
        if ((b < 0) != (m < 0)) {
            m += b;
            div -= 1.0;
        }
    } else {
        m = std.math.copysign(@as(f64, 0), b);
    }
    var q: f64 = undefined;
    if (div != 0) {
        q = @floor(div);
        if (div - q > 0.5) q += 1.0;
    } else {
        q = std.math.copysign(@as(f64, 0), a / b);
    }
    return .{ q, m };
}
/// `a % b` con floats: el resto con el signo del divisor.
fn __zy_fmod_py(a: f64, b: f64) f64 {
    var m = @rem(a, b);
    if (m != 0 and ((m < 0) != (b < 0))) m += b;
    if (m == 0) m = std.math.copysign(@as(f64, 0), b);
    return m;
}
fn __zy_abs(v: anytype) @TypeOf(v) {
    const T = @TypeOf(v);
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_abs_m")) return v.__zy_abs_m();
    if (T == ZyInt) {
        if (v.lt(ZyInt.fromI64(0))) return v.neg();
        return v;
    }
    if (T == ZyAny) {
        return switch (v) {
            .int => |i| ZyAny.from(__zy_abs(i)),
            .float => |f| ZyAny.from(@abs(f)),
            .boolean => |b| ZyAny.from(ZyInt.fromI64(@intFromBool(b))),
            // An object (a `Decimal`, a `Fraction`): its `__abs__`.
            .obj => __zy_dyn_callmethod(v, "__abs__", .{}, __zy_kwdict(.{})),
            else => @panic("TypeError: bad operand type for abs()"),
        };
    }
    // (A float without its sign: `abs(-0.0)` is `0.0`.)
    if (comptime @typeInfo(T) == .float or T == comptime_float) return @abs(v);
    if (v < 0) return -v;
    return v;
}

// ord(s): the Unicode code point of a one-character string. Decodes the
// leading UTF-8 sequence so non-ASCII characters report their code point.
fn __zy_ord(x: anytype) ZyInt {
    const T = @TypeOf(x);
    // `ord(b"A")`: the byte.
    if (comptime T == ZyBytes) {
        if (x.data.len != 1) @panic("TypeError: ord() expected a character, but bytes of another length found");
        return ZyInt.fromI64(x.data[0]);
    }
    if (comptime T == ZyAny) {
        if (x == .obj and x.obj.vt == __zy_obj_vt(ZyBytes)) return __zy_ord(@as(*ZyBytes, @ptrCast(@alignCast(x.obj.ptr))).*);
        return __zy_ord(__zy_dyn_as([]const u8, x));
    }
    const s: []const u8 = x;
    // A lone surrogate (WTF-8, from `surrogateescape`).
    if (s.len == 3 and s[0] == 0xED and s[1] >= 0xA0) return ZyInt.fromI64(@intCast(__zy_wtf8_cp(s, 0).cp));
    if (s.len == 0) @panic("TypeError: ord() expected a character, but string of length 0 found");
    const n = std.unicode.utf8ByteSequenceLength(s[0]) catch 1;
    const cp = std.unicode.utf8Decode(s[0..n]) catch s[0];
    return ZyInt.fromI64(@intCast(cp));
}
// chr(i): the one-character string for a Unicode code point.
/// `chr(i)`: Python's errors for a code point out of range.
fn __zy_chr_of_try(i: ZyInt) __zy_RErr![]const u8 {
    const n: i64 = if (i.isBig()) (i.bigPtr().toInt(i64) catch return __zy_raise(__ZY_OVERFLOW_ERROR, "Python int too large to convert to C int")) else i.small();
    if (n < 0 or n > 0x10FFFF) return __zy_raise(__ZY_VALUE_ERROR, "chr() arg not in range(0x110000)");
    return __zy_chr(n);
}
fn __zy_chr_of(i: ZyInt) []const u8 {
    return __zy_chr_of_try(i) catch __zy_unhandled();
}
/// The first 256 characters as text, made when compiling: `chr(n)` of one
/// of them allocates nothing (CPython keeps the same 256 as singletons, so
/// `chr(97) is chr(97)` holds there too).
const __zy_chr_bytes: [256][2]u8 = blk: {
    @setEvalBranchQuota(10000);
    var t: [256][2]u8 = undefined;
    for (0..256) |c| _ = std.unicode.utf8Encode(@intCast(c), &t[c]) catch unreachable;
    break :blk t;
};
const __zy_chr_lens: [256]u8 = blk: {
    var l: [256]u8 = undefined;
    for (0..256) |c| l[c] = if (c < 0x80) 1 else 2;
    break :blk l;
};
fn __zy_chr(i: i64) []const u8 {
    if (i >= 0 and i < 256) {
        const k: usize = @intCast(i);
        return __zy_chr_bytes[k][0..__zy_chr_lens[k]];
    }
    const cp: u21 = @intCast(i);
    var buf = __zy_str_alloc().alloc(u8, 4) catch return "";
    const n = std.unicode.utf8Encode(cp, buf) catch return "";
    return buf[0..n];
}
// bin/hex/oct(i): Python-style prefixed base strings, with a leading '-'
// for negatives placed before the prefix (e.g. bin(-5) == "-0b101").
fn __zy_radix(i: i64, comptime prefix: []const u8, comptime base: u64) []const u8 {
    const digits = "0123456789abcdef";
    const neg = i < 0;
    var mag: u64 = if (neg) @intCast(-i) else @intCast(i);
    var dbuf: [66]u8 = undefined;
    var dn: usize = 0;
    if (mag == 0) { dbuf[0] = '0'; dn = 1; }
    while (mag != 0) { dbuf[dn] = digits[@intCast(mag % base)]; dn += 1; mag /= base; }
    const total = (if (neg) @as(usize, 1) else 0) + prefix.len + dn;
    var out = __zy_str_alloc().alloc(u8, total) catch return "";
    var p: usize = 0;
    if (neg) { out[0] = '-'; p = 1; }
    @memcpy(out[p .. p + prefix.len], prefix);
    p += prefix.len;
    // Digits were generated least-significant first; emit reversed.
    var k: usize = 0;
    while (k < dn) : (k += 1) out[p + k] = dbuf[dn - 1 - k];
    return out;
}
// Big ints take the std.math.big digit conversion; small ones the fast path.
fn __zy_radix_big(v: ZyInt, comptime prefix: []const u8, comptime base: u8) []const u8 {
    var c = v.bigPtr().toConst();
    const neg = !c.positive;
    c.positive = true;
    // std.math.big mis-splits base-8 digits across limbs (2**64 gives "1"), so
    // octal is regrouped from the binary digits, three bits at a time.
    const digits = if (base == 8) blk: {
        const bits = c.toStringAlloc(__zy_str_alloc(), 2, .lower) catch return "";
        const nd = (bits.len + 2) / 3;
        var o = __zy_str_alloc().alloc(u8, nd) catch return "";
        var bi: usize = bits.len;
        var oi: usize = nd;
        while (oi > 0) : (oi -= 1) {
            var d: u8 = 0;
            var sh: u3 = 0;
            while (sh < 3 and bi > 0) : (sh += 1) {
                bi -= 1;
                d |= (bits[bi] - '0') << sh;
            }
            o[oi - 1] = '0' + d;
        }
        break :blk o;
    } else c.toStringAlloc(__zy_str_alloc(), base, .lower) catch return "";
    const sign: []const u8 = if (neg) "-" else "";
    var out = __zy_str_alloc().alloc(u8, sign.len + prefix.len + digits.len) catch return "";
    @memcpy(out[0..sign.len], sign);
    @memcpy(out[sign.len .. sign.len + prefix.len], prefix);
    @memcpy(out[sign.len + prefix.len ..], digits);
    return out;
}
fn __zy_bin(i: ZyInt) []const u8 { return if (i.isBig()) __zy_radix_big(i, "0b", 2) else __zy_radix(i.small(), "0b", 2); }
fn __zy_hex(i: ZyInt) []const u8 { return if (i.isBig()) __zy_radix_big(i, "0x", 16) else __zy_radix(i.small(), "0x", 16); }
fn __zy_oct(i: ZyInt) []const u8 { return if (i.isBig()) __zy_radix_big(i, "0o", 8) else __zy_radix(i.small(), "0o", 8); }
// id(x): a stable integer identity. Heap objects (slices/structs with a
// backing pointer) report their address; value types report a value hash.
fn __zy_id(x: anytype) ZyInt {
    const T = @TypeOf(x);
    // None (one object), or what the optional holds.
    if (comptime T == @TypeOf(null) or T == void) return ZyInt.fromI64(0x5a59_0000);
    if (comptime @typeInfo(T) == .optional) return if (x) |v| __zy_id(v) else __zy_id(null);
    // A dynamic value: the object or container it holds.
    if (comptime T == ZyAny) {
        // A container: its storage, as for one held by its type (an
        // object's `__dict__` is another object than it: `own_id`).
        if (x.storageOf()) |s| return ZyInt.fromI64(@bitCast(@as(u64, s) +% @as(u64, if (x == .obj and x.obj.vt.own_id) 1 else 0)));
        return switch (x) {
            .none => __zy_id(null),
            .obj => |o| ZyInt.fromI64(@bitCast(@as(u64, @intFromPtr(o.ptr)))),
            .str => |s| __zy_id(s),
            else => __zy_hash(x),
        };
    }
    // An address as Python's id: the same object always gives the same one.
    if (T == []const u8 or T == []u8) return ZyInt.fromI64(@bitCast(@as(u64, @intFromPtr(x.ptr))));
    if (@typeInfo(T) == .pointer) return ZyInt.fromI64(@bitCast(@as(u64, @intFromPtr(x))));
    // A method bound to an object (`f = obj.m`, held by value): the
    // object's identity and the method's, the same for as long as the
    // object lives (a copy of the value is the same method).
    if (comptime @typeInfo(T) == .@"struct" and @hasField(T, "__self__") and @hasDecl(T, "__zy_bound_name")) {
        const base: u64 = @bitCast(@as(i64, __zy_id(x.__self__).toI64()));
        const tag: u64 = comptime std.hash.Wyhash.hash(0, T.__zy_bound_name) & 0xF;
        return ZyInt.fromI64(@bitCast(base +% tag));
    }
    // A container: its shared handle, which stays when the elements move.
    if (@hasField(T, "items")) {
        if (comptime @typeInfo(@FieldType(T, "items")) == .pointer) return ZyInt.fromI64(@bitCast(@as(u64, @intFromPtr(x.items))));
        return ZyInt.fromI64(@bitCast(@as(u64, @intFromPtr(x.items.items.ptr))));
    }
    return __zy_hash(x);
}

/// El tipo en que se comparan `a` y `b`: el de `a`, salvo que `a` sea un
/// literal (`min(120.0, x)`), que toma el de `b`.
fn __ZyMinMaxT(comptime A: type, comptime B: type) type {
    return if (A == comptime_float or A == comptime_int) B else A;
}
/// The type of `min(a, b)`: the one both have; numbers of two kinds (an
/// int and a float, a bool and an int) give whichever wins as it is
/// (`max(2, 1.5)` is the int 2), a dynamic value.
fn __ZyMixT(comptime A: type, comptime B: type) type {
    // A dynamic value against anything: compared and returned as dynamic.
    if (A == ZyAny or B == ZyAny) return ZyAny;
    const ka = __zy_num_kind(A);
    const kb = __zy_num_kind(B);
    if (ka != 0 and kb != 0 and ka != kb) return ZyAny;
    return @TypeOf(@as(A, undefined), @as(B, undefined));
}
fn __zy_min(a: anytype, b: anytype) __ZyMixT(@TypeOf(a), @TypeOf(b)) {
    if (comptime __ZyMixT(@TypeOf(a), @TypeOf(b)) == ZyAny) {
        const x = ZyAny.from(a);
        const y = ZyAny.from(b);
        return if (__zy_lt(y, x)) y else x;
    }
    const T = __ZyMinMaxT(@TypeOf(a), @TypeOf(b));
    return if (__zy_lt(@as(T, b), @as(T, a))) b else a;
}

fn __zy_max(a: anytype, b: anytype) __ZyMixT(@TypeOf(a), @TypeOf(b)) {
    if (comptime __ZyMixT(@TypeOf(a), @TypeOf(b)) == ZyAny) {
        const x = ZyAny.from(a);
        const y = ZyAny.from(b);
        return if (__zy_lt(x, y)) y else x;
    }
    const T = __ZyMinMaxT(@TypeOf(a), @TypeOf(b));
    return if (__zy_lt(@as(T, a), @as(T, b))) b else a;
}

/// La suma compensada de Neumaier, que es la que hace `sum()` de Python
/// desde la 3.12 cuando todo lo que suma son floats. Con la suma corriente
/// `sum([0.1] * 10)` da 0.9999999999999999 y con esta da 1.0: lo que se
/// pierde en cada paso se guarda aparte y se devuelve al final.
fn __zy_fsum_slice(xs: anytype, start: f64) f64 {
    var total: f64 = start;
    var c: f64 = 0.0;
    for (xs) |x| {
        const v: f64 = x;
        const t = total + v;
        if (std.math.isFinite(t)) {
            if (@abs(total) >= @abs(v)) {
                c += (total - t) + v;
            } else {
                c += (v - t) + total;
            }
        } else {
            c = 0.0;
        }
        total = t;
    }
    return total + c;
}

/// Zero-allocation streaming accumulator for `sum()` over dynamic (`ZyAny`)
/// values: runs in native i128 registers while summing small ints, promotes
/// seamlessly to CPython 3.12+ Neumaier compensated f64 summation for floats,
/// and falls back to `ZyAny.arithTry('+')` for big ints or custom objects.
const __ZyAnySum = struct {
    mode: u8 = 0, // 0 = i128 small-int fast path, 1 = f64 Neumaier, 2 = general ZyAny
    ia: i128 = 0,
    ft: f64 = 0.0,
    fc: f64 = 0.0,
    any: ZyAny = ZyAny.from(ZyInt.fromI64(0)),

    inline fn init(start: ZyAny) __ZyAnySum {
        return switch (start) {
            .int => |zi| if (!zi.isBig()) .{ .mode = 0, .ia = zi.small() } else .{ .mode = 2, .any = start },
            .float => |f| .{ .mode = 1, .ft = f, .fc = 0.0 },
            else => .{ .mode = 2, .any = start },
        };
    }

    inline fn addFloat(self: *__ZyAnySum, v: f64) void {
        const t = self.ft + v;
        if (std.math.isFinite(t)) {
            if (@abs(self.ft) >= @abs(v)) {
                self.fc += (self.ft - t) + v;
            } else {
                self.fc += (v - t) + self.ft;
            }
        } else {
            self.fc = 0.0;
        }
        self.ft = t;
    }

    inline fn add(self: *__ZyAnySum, x: ZyAny) void {
        if (self.mode == 0) {
            if (x == .int and !x.int.isBig()) {
                const o = @addWithOverflow(self.ia, @as(i128, x.int.small()));
                if (o[1] == 0) {
                    self.ia = o[0];
                    return;
                }
                self.any = .{ .int = ZyInt.add(ZyInt.fromI128(self.ia), x.int) };
                self.mode = 2;
                return;
            }
            if (x == .boolean) {
                const o = @addWithOverflow(self.ia, @as(i128, @intFromBool(x.boolean)));
                if (o[1] == 0) {
                    self.ia = o[0];
                    return;
                }
                self.any = .{ .int = ZyInt.add(ZyInt.fromI128(self.ia), ZyInt.fromI64(@intFromBool(x.boolean))) };
                self.mode = 2;
                return;
            }
        }
        self.addSlow(x);
    }

    noinline fn addSlow(self: *__ZyAnySum, x: ZyAny) void {
        if (self.mode == 0) {
            if (x == .float and self.ia >= -(@as(i128, 1) << 53) and self.ia <= (@as(i128, 1) << 53)) {
                self.ft = @floatFromInt(self.ia);
                self.fc = 0.0;
                self.mode = 1;
                self.addFloat(x.float);
                return;
            }
            self.any = .{ .int = ZyInt.fromI128(self.ia) };
            self.mode = 2;
        } else if (self.mode == 2 and x == .float and (self.any == .boolean or (self.any == .int and !self.any.int.isBig()))) {
            self.ft = if (self.any == .boolean) @as(f64, if (self.any.boolean) 1.0 else 0.0) else self.any.int.toF64();
            self.fc = 0.0;
            self.mode = 1;
        }
        if (self.mode == 1) {
            const fv: ?f64 = switch (x) {
                .float => |f| f,
                .boolean => |b| if (b) @as(f64, 1.0) else 0.0,
                .int => |zi| if (!zi.isBig()) zi.toF64() else null,
                else => null,
            };
            if (fv) |v| {
                self.addFloat(v);
                return;
            }
            self.any = ZyAny.from(self.ft + self.fc);
            self.mode = 2;
        }
        self.any = self.any.arithTry(x, '+') catch __zy_unhandled();
    }

    inline fn finish(self: __ZyAnySum) ZyAny {
        return switch (self.mode) {
            0 => .{ .int = ZyInt.fromI128(self.ia) },
            1 => .{ .float = self.ft + self.fc },
            else => self.any,
        };
    }
};

/// CPython 3.12+ Neumaier compensated float summation for dynamic (`ZyAny`)
/// sequences (e.g. `sum(tuple(floats))` where elements are boxed as `ZyAny`).
fn __zy_sum_any_slice(items: []const ZyAny, start: ZyAny) ZyAny {
    var acc = __ZyAnySum.init(start);
    for (items) |x| acc.add(x);
    return acc.finish();
}

/// Fast i128-accelerated ZyInt summation over a slice. Any in-memory slice of
/// 8-byte small i63 ints has sum <= 2^62 * 2^61 = 2^123 << 2^127, so i128
/// accumulation cannot overflow.
fn __zy_sum_zint_slice(items: []const ZyInt, start: ZyInt) ZyInt {
    var total = start;
    var acc: i128 = 0;
    var i: usize = 0;
    while (i + 4 <= items.len) : (i += 4) {
        const a = items[i];
        const b = items[i + 1];
        const c = items[i + 2];
        const d = items[i + 3];
        if (((a.r | b.r | c.r | d.r) & 1) == 0) {
            acc += @as(i128, a.small()) + @as(i128, b.small()) + @as(i128, c.small()) + @as(i128, d.small());
        } else {
            @branchHint(.cold);
            for (items[i .. i + 4]) |x| {
                if (x.isBig()) total = ZyInt.add(total, x) else acc += x.small();
            }
        }
    }
    while (i < items.len) : (i += 1) {
        const x = items[i];
        if (x.isBig()) {
            @branchHint(.cold);
            total = ZyInt.add(total, x);
        } else {
            acc += x.small();
        }
    }
    return if (acc == 0) total else ZyInt.add(total, ZyInt.fromI128(acc));
}

fn __zy_SumOf(comptime T: type) type {
    // (Of bools: an int, `0 + True + ...`.)
    return if (T == ZyRange or __zy_ElemOf(T) == bool) ZyInt else __zy_ElemOf(T);
}
fn __zy_sum(xs: anytype) __zy_SumOf(@TypeOf(xs)) {
    const T = @TypeOf(xs);
    // `sum(range(...))`: la fórmula de la progresión aritmética.
    if (T == ZyRange) {
        const n: i128 = xs.len();
        if (n <= 0) return ZyInt.fromI64(0);
        return ZyInt.fromI128(@divExact(n * (2 * @as(i128, xs.start) + (n - 1) * @as(i128, xs.step)), 2));
    }
    const E = __zy_ElemOf(T);
    // Stream generators and iterators in O(1) memory without materializing a list.
    if (comptime __zy_isGenerator(T) or __zy_isPosIter(T)) {
        var it = xs;
        if (comptime __zy_hasAddM(E)) {
            var has = false;
            var total: E = undefined;
            while (if (comptime __zy_isGenerator(T)) __zy_gstep(&it) else it.next()) |x| {
                if (!has) {
                    total = x;
                    has = true;
                } else {
                    total = __zy_addM(total, x);
                }
            }
            if (has) return total;
            if (comptime @typeInfo(E) == .pointer) {
                const r = __zy_pool_create(@typeInfo(E).pointer.child);
                r.* = __zy_zero_of(@typeInfo(E).pointer.child);
                return r;
            }
            return std.mem.zeroes(E);
        }
        if (comptime E == ZyInt) {
            var total = ZyInt.fromI64(0);
            var acc: i128 = 0;
            while (if (comptime __zy_isGenerator(T)) __zy_gstep(&it) else it.next()) |x| {
                if (x.isBig()) {
                    total = ZyInt.add(total, x);
                } else {
                    const o = @addWithOverflow(acc, @as(i128, x.small()));
                    if (o[1] != 0) {
                        total = ZyInt.add(total, ZyInt.fromI128(acc));
                        acc = x.small();
                    } else acc = o[0];
                }
            }
            return if (acc == 0) total else ZyInt.add(total, ZyInt.fromI128(acc));
        }
        if (comptime E == f64 or E == f32) {
            var total: f64 = 0.0;
            var c: f64 = 0.0;
            while (if (comptime __zy_isGenerator(T)) __zy_gstep(&it) else it.next()) |x| {
                const v: f64 = x;
                const t = total + v;
                if (std.math.isFinite(t)) {
                    if (@abs(total) >= @abs(v)) c += (total - t) + v else c += (v - t) + total;
                } else c = 0.0;
                total = t;
            }
            return @floatCast(total + c);
        }
        if (comptime E == bool) {
            var n: i64 = 0;
            while (if (comptime __zy_isGenerator(T)) __zy_gstep(&it) else it.next()) |x| n += @intFromBool(x);
            return ZyInt.fromI64(n);
        }
        if (comptime E == ZyAny) {
            var acc = __ZyAnySum.init(ZyAny.from(ZyInt.fromI64(0)));
            while (if (comptime __zy_isGenerator(T)) __zy_gstep(&it) else it.next()) |x| acc.add(x);
            return acc.finish();
        }
        if (comptime !(@typeInfo(E) == .int or @typeInfo(E) == .float)) {
            __zy_raise(__ZY_TYPE_ERROR, "unsupported operand type(s) for +: 'int' and '" ++ (comptime if (isStringType(E)) "str" else if (@typeInfo(E) == .@"struct" and @hasDecl(E, "slice")) "list" else "object") ++ "'") catch {};
            __zy_unhandled();
        }
        var total: E = 0;
        while (if (comptime __zy_isGenerator(T)) __zy_gstep(&it) else it.next()) |x| total += x;
        return total;
    }
    // Dynamic value: stream boxed generators/iterators via `__zy_any_iter`.
    if (comptime T == ZyAny) {
        if (xs == .list or xs == .tuple) return __zy_sum_any_slice(xs.seq().items.items, ZyAny.from(ZyInt.fromI64(0)));
        var it = __zy_any_iter(xs);
        var acc = __ZyAnySum.init(ZyAny.from(ZyInt.fromI64(0)));
        while (it.next() catch __zy_unhandled()) |x| acc.add(x);
        return acc.finish();
    }
    // Any other iterable, gone through once.
    const items = __zy_as_slice(xs);
    if (comptime __zy_hasAddM(E)) return __zy_sum_objs(E, items);
    if (E == ZyInt) return __zy_sum_zint_slice(items, ZyInt.fromI64(0));
    if (E == f64 or E == f32) return @floatCast(__zy_fsum_slice(items, 0.0));
    if (E == bool) {
        var n: i64 = 0;
        for (items) |x| n += @intFromBool(x);
        return ZyInt.fromI64(n);
    }
    if (E == ZyAny) return __zy_sum_any_slice(items, ZyAny.from(ZyInt.fromI64(0)));
    // Items that are no numbers (texts, lists: `sum(*args)` of a function
    // also called with texts): Python's TypeError adding them to the start 0.
    if (comptime !(@typeInfo(E) == .int or @typeInfo(E) == .float)) {
        __zy_raise(__ZY_TYPE_ERROR, "unsupported operand type(s) for +: 'int' and '" ++ (comptime if (isStringType(E)) "str" else if (@typeInfo(E) == .@"struct" and @hasDecl(E, "slice")) "list" else "object") ++ "'") catch {};
        __zy_unhandled();
    }
    var total: E = 0;
    for (items) |x| total += x;
    return total;
}

fn __zy_index(i: anytype, len: usize) usize {
    const idx: i64 = if (@TypeOf(i) == ZyInt) i.small() else @intCast(i);
    if (idx < 0) return @intCast(@as(i64, @intCast(len)) + idx);
    return @intCast(idx);
}

/// Devuelve un slice, no `@TypeOf(xs)`: un literal de string tiene tipo
/// array de longitud fija, y un corte casi nunca tiene esa longitud.
fn __zy_slice(xs: anytype, lo: i64, hi: i64, step: i64) []const @TypeOf(xs[0]) {
    // A tuple of items of one type (`("a", "b")[-n:]`): its items in memory.
    if (comptime @typeInfo(@TypeOf(xs)) == .@"struct" and @typeInfo(@TypeOf(xs)).@"struct".is_tuple) {
        const buf = __zy_str_alloc().alloc(@TypeOf(xs[0]), xs.len) catch @panic("MemoryError");
        inline for (0..xs.len) |k| buf[k] = xs[k];
        return __zy_slice(buf, lo, hi, step);
    }
    const len: i64 = @intCast(xs.len);
    if (step == 0) @panic("ValueError: slice step cannot be zero");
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
        // `++` es concatenación de comptime: no sirve aquí, y al analizarla
        // Zig rechazaba la función entera aunque el paso fuese positivo.
        var n: usize = 0;
        {
            var i: i64 = l_init;
            while (i > h_init) : (i += step) n += 1;
        }
        const __ZE = @TypeOf(xs[0]);
        const buf = __zy_str_alloc().alloc(__ZE, n) catch return &[_]__ZE{};
        var k: usize = 0;
        var i: i64 = l_init;
        while (i > h_init) : (i += step) {
            buf[k] = xs[@intCast(i)];
            k += 1;
        }
        return buf;
    }
    var l = if (lo == std.math.maxInt(i64)) 0 else lo;
    var h = if (hi == std.math.minInt(i64) or hi > len) len else hi;
    if (l < 0) l += len;
    if (h < 0) h += len;
    if (l < 0) l = 0;
    if (h > len) h = len;
    if (l > h) l = h;
    if (step == 1) return xs[@intCast(l)..@intCast(h)];
    // Paso mayor que 1: hay que copiar, no basta con recortar.
    const __ZE = @TypeOf(xs[0]);
    var n: usize = 0;
    {
        var i: i64 = l;
        while (i < h) : (i += step) n += 1;
    }
    const buf = __zy_str_alloc().alloc(__ZE, n) catch return &[_]__ZE{};
    var k: usize = 0;
    var i: i64 = l;
    while (i < h) : (i += step) {
        buf[k] = xs[@intCast(i)];
        k += 1;
    }
    return buf;
}

// Generic ascending "less than" for sortable element types (ZyInt, ints,
// floats, strings). Used by list.sort()/sorted().
/// Una instancia de una clase de Python es un puntero al objeto. Las
/// funciones genéricas del runtime (comparar, imprimir, hashear) esperan
/// el objeto, así que lo desreferencian al entrar.
fn __zy_isObjPtr(comptime __ZT: type) bool {
    const info = @typeInfo(__ZT);
    if (info != .pointer) return false;
    if (info.pointer.size != .one) return false;
    return @typeInfo(info.pointer.child) == .@"struct";
}

/// Whether the bridge `name` of `P` (`__zy_lt_m`, `__zy_eq_m`, ...: classes.zig)
/// takes the object by its pointer (an object of the program) or by its value
/// (a class by value, a value of the runtime).
fn __zy_by_ptr(comptime P: type, comptime name: []const u8) bool {
    const F = @TypeOf(@field(P, name));
    return @typeInfo(@typeInfo(F).@"fn".params[0].type.?) == .pointer;
}
fn __zy_lt(a: anytype, b: @TypeOf(a)) bool {
    // (An object of the program: its bridge takes it by its pointer.)
    if (comptime __zy_isObjPtr(@TypeOf(a)) and @hasDecl(@typeInfo(@TypeOf(a)).pointer.child, "__zy_lt_m") and __zy_by_ptr(@typeInfo(@TypeOf(a)).pointer.child, "__zy_lt_m")) return a.__zy_lt_m(b);
    if (comptime __zy_isObjPtr(@TypeOf(a))) return __zy_lt(a.*, b.*);
    const T = @TypeOf(a);
    if (comptime (@typeInfo(T) == .@"struct" or @typeInfo(T) == .@"union") and @hasDecl(T, "__zy_lt_m")) return a.__zy_lt_m(b);
    if (T == ZyInt) return a.lt(b);
    if (comptime isStringType(T)) return std.mem.order(u8, a, b) == .lt;
    // Un opcional (`key=d.get`): se comparan los valores; `None` con un
    // valor no se puede ordenar.
    if (comptime @typeInfo(T) == .optional) {
        if (a != null and b != null) return __zy_lt(a.?, b.?);
        __zy_raise(__ZY_TYPE_ERROR, "'<' not supported between instances of 'NoneType' and a value") catch {};
        __zy_unhandled();
    }
    if (comptime __zy_isOrderable(T)) return __zy_deep_cmp(a, b) == .lt;
    // None with None (a list of what calls that give nothing return):
    // Python's TypeError.
    if (comptime T == void or T == @TypeOf(null)) {
        __zy_raise(__ZY_TYPE_ERROR, "'<' not supported between instances of 'NoneType' and 'NoneType'") catch {};
        __zy_unhandled();
    }
    return a < b;
}

/// Containers and tuples compare lexicographically (Python), so they need
/// the recursive comparison rather than Zig's `<`.
fn __zy_isOrderable(comptime __ZT: type) bool {
    if (__ZT == ZyAny) return true;
    return switch (@typeInfo(__ZT)) {
        .@"struct" => @hasField(__ZT, "items") or @typeInfo(__ZT).@"struct".is_tuple or @hasDecl(__ZT, "__zy_lt_m"),
        else => false,
    };
}

/// Python ordering: numbers by value, strings and sequences
/// lexicographically (a prefix sorts before the longer sequence).
fn __zy_deep_cmp(a: anytype, b: anytype) std.math.Order {
    // A dynamic value against a typed one (e.g. a tuple/object field compared
    // with a dynamic value): box both as `ZyAny` before dereferencing or calling
    // typed `__zy_lt_m` bridges.
    if (comptime (@TypeOf(a) == ZyAny) != (@TypeOf(b) == ZyAny)) return __zy_deep_cmp(ZyAny.from(a), ZyAny.from(b));
    // (Two objects of a class with `__lt__`: by its bridge, on the objects.)
    if (comptime __zy_isObjPtr(@TypeOf(a)) and @TypeOf(a) == @TypeOf(b) and @hasDecl(@typeInfo(@TypeOf(a)).pointer.child, "__zy_lt_m") and __zy_by_ptr(@typeInfo(@TypeOf(a)).pointer.child, "__zy_lt_m")) {
        if (a.__zy_lt_m(b)) return .lt;
        if (b.__zy_lt_m(a)) return .gt;
        return .eq;
    }
    if (comptime __zy_isObjPtr(@TypeOf(a))) return __zy_deep_cmp(a.*, b);
    if (comptime __zy_isObjPtr(@TypeOf(b))) return __zy_deep_cmp(a, b.*);
    const __ZA = @TypeOf(a);
    if (comptime @typeInfo(__ZA) == .@"struct" and @hasDecl(__ZA, "__zy_lt_m")) {
        if (comptime __zy_by_ptr(__ZA, "__zy_lt_m")) {
            var ac = a;
            if (comptime @TypeOf(b) == __ZA) {
                var bc = b;
                if (ac.__zy_lt_m(&bc)) return .lt;
                if (bc.__zy_lt_m(&ac)) return .gt;
                return .eq;
            }
            if (ac.__zy_lt_m(b)) return .lt;
            return .gt;
        }
        if (a.__zy_lt_m(b)) return .lt;
        if (b.__zy_lt_m(a)) return .gt;
        return .eq;
    }
    // An optional (a value or None): two Nones are equal (what a tuple
    // compares first); None against a value cannot be ordered.
    if (comptime @typeInfo(__ZA) == .optional or @typeInfo(@TypeOf(b)) == .optional) {
        const an = if (comptime @typeInfo(__ZA) == .optional) a == null else false;
        const bn = if (comptime @typeInfo(@TypeOf(b)) == .optional) b == null else false;
        if (an and bn) return .eq;
        if (an or bn) {
            __zy_raise(__ZY_TYPE_ERROR, "'<' not supported between instances of 'NoneType' and another type") catch {};
            __zy_unhandled();
        }
        const av = if (comptime @typeInfo(__ZA) == .optional) a.? else a;
        const bv = if (comptime @typeInfo(@TypeOf(b)) == .optional) b.? else b;
        return __zy_deep_cmp(av, bv);
    }
    // A dynamic value against a typed one (an item of a namedtuple against
    // the same field read through a dynamic value): both as dynamic values.
    if (comptime (__ZA == ZyAny) != (@TypeOf(b) == ZyAny)) return __zy_deep_cmp(ZyAny.from(a), ZyAny.from(b));
    // Two sequences held differently (a tuple of fixed shape and one made
    // as a list, `tuple(p) < (1, 3)`): item by item, as dynamic values.
    if (comptime __ZA != @TypeOf(b) and (__zy_isContainer(__ZA) or __zy_isTupleStruct(__ZA)) and (__zy_isContainer(@TypeOf(b)) or __zy_isTupleStruct(@TypeOf(b))))
        return __zy_deep_cmp(ZyAny.from(a), ZyAny.from(b));
    if (__ZA == ZyInt) return a.cmp(b);
    // `False < True`: a bool orders as the int it is.
    if (comptime __ZA == bool) return std.math.order(@intFromBool(a), @intFromBool(b));
    if (__ZA == ZyAny) {
        const o = a.order(b);
        return if (o < 0) .lt else if (o > 0) .gt else .eq;
    }
    if (comptime isStringType(__ZA)) return std.mem.order(u8, a, b);
    if (comptime __ZA == ZyBytes) return std.mem.order(u8, a.data, b.data);
    // Function values (an event's callback in a tuple compared only when
    // everything before it ties): by their place in the program.
    if (comptime @typeInfo(__ZA) == .@"enum") return std.math.order(@intFromEnum(a), @intFromEnum(b));
    // Dicts have no order: Python's TypeError when it runs (a sequence
    // orders only its first unequal items: equal dicts are no error).
    if (comptime @typeInfo(__ZA) == .@"struct" and __zy_isDict(__ZA)) {
        if (__zy_deep_eq(a, b)) return .eq;
        __zy_raise(__ZY_TYPE_ERROR, "'<' not supported between instances of 'dict' and 'dict'") catch {};
        __zy_unhandled();
    }
    if (comptime __zy_isContainer(__ZA)) {
        const n = @min(a.items.items.len, b.items.items.len);
        var i: usize = 0;
        while (i < n) : (i += 1) {
            const o = __zy_deep_cmp(a.items.items[i], b.items.items[i]);
            if (o != .eq) return o;
        }
        return std.math.order(a.items.items.len, b.items.items.len);
    }
    const __ZIA = @typeInfo(__ZA);
    if (comptime __ZIA == .@"struct" and __ZIA.@"struct".is_tuple) {
        const __ZIB = @typeInfo(@TypeOf(b));
        const n = @min(__ZIA.@"struct".fields.len, __ZIB.@"struct".fields.len);
        inline for (0..n) |i| {
            const o = __zy_deep_cmp(a[i], b[i]);
            if (o != .eq) return o;
        }
        return std.math.order(__ZIA.@"struct".fields.len, __ZIB.@"struct".fields.len);
    }
    // A float with a number: exactly (a nan ties, as `sorted` sees it).
    if (comptime __ZA == f64 or __ZA == f32 or @TypeOf(b) == f64 or @TypeOf(b) == f32) return __zy_num_order(a, b) orelse .eq;
    // Objects with no order (`object()`): Python's TypeError when it runs.
    if (comptime @typeInfo(__ZA) == .@"struct" or @typeInfo(__ZA) == .@"union") {
        const nm = comptime if (@hasDecl(__ZA, "__zy_pyname") and @TypeOf(__ZA.__zy_pyname) != fn (__ZA) []const u8) __ZA.__zy_pyname else "object";
        __zy_raise(__ZY_TYPE_ERROR, "'<' not supported between instances of '" ++ nm ++ "' and '" ++ nm ++ "'") catch {};
        __zy_unhandled();
    }
    return std.math.order(a, b);
}

fn __zy_sort_less(comptime __ZE: type) fn (void, __ZE, __ZE) bool {
    return struct {
        fn f(_: void, a: __ZE, b: __ZE) bool { return __zy_lt(a, b); }
    }.f;
}

// In-place ascending sort (Python list.sort()). The slice's backing storage
// is mutable (list literals and list(...) results live in a mutable array).
fn __zy_list_sort(xs: anytype) void {
    const E = @typeInfo(@TypeOf(xs)).pointer.child;
    std.mem.sort(E, xs, {}, __zy_sort_less(E));
}

fn __zy_list_reverse(xs: anytype) void {
    std.mem.reverse(@typeInfo(@TypeOf(xs)).pointer.child, xs);
}

fn __zy_list_index(xs: anytype, needle: anytype) ZyInt {
    for (xs, 0..) |x, i| {
        if (__zy_keyEql(x, needle)) return ZyInt.fromI64(@intCast(i));
    }
    @panic("ValueError: item not in list");
}

fn __zy_list_count(xs: anytype, needle: anytype) ZyInt {
    var n: i64 = 0;
    for (xs) |x| { if (__zy_keyEql(x, needle)) n += 1; }
    return ZyInt.fromI64(n);
}

fn __zy_list_empty(comptime __ZE: type) []__ZE {
    return &[_]__ZE{};
}

// Copy a list/slice into a fresh ZyList (Python `list(x)` returns a new,
// independently mutable list).
fn __zy_list_copy(comptime __ZE: type, xs: anytype) ZyList(__ZE) {
    const T = @TypeOf(xs);
    var out: ZyList(__ZE) = ZyList(__ZE).init();
    // An object of the program: by its iteration protocol.
    if (comptime __zy_isObjPtr(T) and @hasDecl(@typeInfo(T).pointer.child, "__zy_pyname")) {
        for (ZyAny.from(xs).iterSlice()) |x| out.append(__zy_conv_as(__ZE, x));
        return out;
    }
    // Un bytearray tiene `items` como una lista, pero sus elementos son
    // bytes crudos: `list(ba)` da enteros, como en Python.
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "keysList")) {
        // Un dict se recorre por sus claves.
        var dit = xs.iter();
        while (dit.next()) |e| out.append(__zy_conv_as(__ZE, e.key));
    } else if (T == ZyBytes or T == ZyBytearray) {
        const d = if (T == ZyBytes) xs.data else xs.items.items;
        for (d) |b| out.append(__zy_conv(__ZE, ZyInt.fromI64(@intCast(b))));
    } else if (comptime isStringType(T)) {
        // `list("añejo")` da la lista de sus **caracteres**, que en UTF-8
        // no son bytes sueltos. Va antes que el resto porque `@hasField`
        // no se puede preguntar sobre un literal de texto.
        var i: usize = 0;
        while (i < xs.len) {
            const n = __zy_utf8_size(xs[i]);
            out.append(__zy_conv(__ZE, xs[i .. i + n]));
            i += n;
        }
    } else if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "next") and @hasField(T, "pos") and !__zy_isGenerator(T)) {
        // Un iterador (`iter(xs)`): lo que le queda.
        var it = xs;
        while (it.next()) |x| out.append(__zy_conv(__ZE, x));
    } else if (comptime @hasField(T, "items") and !__zy_isGenerator(T)) {
        for (xs.items.items) |x| out.append(__zy_conv(__ZE, x));
    } else if (comptime @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) {
        inline for (xs) |x| out.append(__zy_conv(__ZE, x));
    } else if (T == ZyRange) {
        // `list(range(...))` no se puede recorrer con el `for` de Zig:
        // un rango se genera, no se almacena.
        var i = xs.start;
        while ((xs.step > 0 and i < xs.stop) or (xs.step < 0 and i > xs.stop)) : (i += xs.step) {
            out.append(__zy_conv(__ZE, ZyInt.fromI64(i)));
        }
    } else if (comptime __zy_isGenerator(T)) {
        // Un generador se agota llamando a `next()`, que es lo que hace
        // `list(gen)` en Python.
        var it = xs;
        while (__zy_gstep(&it)) |v| out.append(__zy_conv(__ZE, v));
    } else if (T == ZyAny) {
        // Un valor dinámico: lo que recorra (un dict, sus claves).
        for (xs.iterSlice()) |x| out.append(__zy_conv(__ZE, x));
    } else if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_dictview")) {
        // A view of a dict: what the dict holds now.
        for (xs.slice()) |x| out.append(__zy_conv(__ZE, x));
    } else {
        for (xs) |x| out.append(x);
    }
    return out;
}

/// ¿Es este tipo un generador? Los generadores se emiten como structs con
/// `next()` y `send()`.
fn __zy_isGenerator(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "next") and @hasDecl(T, "send");
}

/// A value as the element type of a container: the one conversion
/// (`__zy_conv_as`).
inline fn __zy_conv(comptime __ZE: type, v: anytype) __ZE {
    return __zy_conv_as(__ZE, v);
}

// Build a fresh ZySet(__ZE) from a list/set/slice (Python `set(x)` /
// `frozenset(x)`), deduplicating elements.
fn __zy_frozenset_from(comptime __ZE: type, xs: anytype) ZySet(__ZE) {
    // `frozenset(fs)` of a frozenset is the same object.
    if (comptime @TypeOf(xs) == ZySet(__ZE)) if (xs.frozen) return xs;
    var out = __zy_set_from(__ZE, xs);
    out.frozen = true;
    return out;
}
fn __zy_set_from(comptime __ZE: type, xs: anytype) ZySet(__ZE) {
    const T = @TypeOf(xs);
    var out = ZySet(__ZE).init();
    // `set("abc")`: its characters.
    if (comptime isStringType(T) and __ZE == []const u8) {
        const s: []const u8 = xs;
        var i: usize = 0;
        while (i < s.len) {
            const n = __zy_utf8_size(s[i]);
            out.add(s[i..@min(i + n, s.len)]);
            i += n;
        }
    } else if (comptime __zy_isGenerator(T)) {
        var g = xs;
        while (__zy_gstep(&g)) |x| out.add(x);
    } else if (comptime @typeInfo(T) == .@"struct" and @hasField(T, "items") and !__zy_isGenerator(T)) {
        for (xs.items.items) |x| out.add(x);
    } else if (comptime @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) {
        inline for (xs) |x| out.add(x);
    } else if (comptime T == ZyRange) {
        var i = xs.start;
        if (xs.step > 0) { while (i < xs.stop) : (i += xs.step) out.add(ZyInt.fromI64(i)); }
        else if (xs.step < 0) { while (i > xs.stop) : (i += xs.step) out.add(ZyInt.fromI64(i)); }
    } else {
        for (__zy_as_slice(xs)) |x| out.add(x);
    }
    return out;
}

fn __zy_set_empty(comptime __ZE: type) ZySet(__ZE) { return ZySet(__ZE).init(); }

fn __zy_sorted(comptime __ZE: type, xs: anytype) ZyList(__ZE) {
    var out = __zy_list_copy(__ZE, xs);
    out.sort();
    return out;
}

fn __zy_reversed(comptime __ZE: type, xs: anytype) ZyList(__ZE) {
    const T = @TypeOf(xs);
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "revIter")) {
        var out = ZyList(__ZE).init();
        var dit = xs.revIter();
        while (dit.next()) |e| out.append(__zy_conv_as(__ZE, e.key));
        return out;
    }
    var out = __zy_list_copy(__ZE, xs);
    out.reverse();
    return out;
}
/// An index computed exactly (in i128): the i64 it has to fit.
inline fn __zy_i64_of_i128(v: i128) i64 {
    return std.math.cast(i64, v) orelse __zy_index_overflow();
}
/// A `Ptr` index computed in i128: checked in a safe build; built for speed
/// it is the address arithmetic C does (an index past i64 is no address).
inline fn __zy_ptr_ix(v: i128) i64 {
    if (comptime std.debug.runtime_safety) return __zy_i64_of_i128(v);
    return @truncate(v);
}
fn __zy_index_overflow() noreturn {
    @branchHint(.cold);
    __zy_raise(__ZY_INDEX_ERROR, "cannot fit 'int' into an index-sized integer") catch {};
    __zy_unhandled();
}
/// (Not inline: `__zy_i64` of an optional calls it with what it holds.)
fn __zy_i64_some(x: anytype) i64 {
    return __zy_i64(x);
}
/// A Python int as a native one (a boxed int or a dynamic value holding one).
inline fn __zy_i64(x: anytype) i64 {
    const T = @TypeOf(x);
    if (comptime T == ZyAny) return x.asI64();
    // An `Optional[int]` (narrowed where it is not None): the int.
    if (comptime @typeInfo(T) == .optional) return __zy_i64_some(x orelse __zy_type_error("'NoneType' object cannot be interpreted as an integer"));
    if (comptime T == ZyInt) return x.toI64();
    if (comptime T == bool) return @intFromBool(x);
    // An `IntEnum`/`IntFlag` member (or another object with an integer
    // `_value_`): its value, as `__index__` gives it.
    if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one and @typeInfo(@typeInfo(T).pointer.child) == .@"struct") {
        if (comptime @hasField(@typeInfo(T).pointer.child, "_value_")) return __zy_i64_of(x._value_);
    }
    if (comptime @typeInfo(T) == .@"struct" and @hasField(T, "_value_")) return __zy_i64_of(x._value_);
    return @intCast(x);
}
fn __zy_i64_of(v: anytype) i64 {
    const V = @TypeOf(v);
    if (comptime V == ZyAny) return v.asI64();
    if (comptime V == ZyInt) return v.toI64();
    if (comptime V == bool) return @intFromBool(v);
    return @intCast(v);
}
/// A text argument that may arrive as a dynamic value holding the text.
fn __zy_text_arg(x: anytype) []const u8 {
    if (comptime @TypeOf(x) == ZyAny) {
        if (x.strOf()) |s| return s;
        @panic("TypeError: int() can't convert non-string with explicit base");
    }
    if (comptime !isStringType(@TypeOf(x))) @panic("TypeError: int() can't convert non-string with explicit base");
    return x;
}
/// What `len(obj)` gives from what `obj.__len__()` returned, as Python's
/// `len`: an integer (an object's `__index__`), not negative; anything else
/// is the TypeError, a negative one the ValueError.
fn __zy_len_result_try(r: anytype) __zy_RErr!ZyInt {
    const T = @TypeOf(r);
    const n: ZyInt = if (comptime T == ZyInt)
        r
    else if (comptime T == bool)
        ZyInt.fromI64(@intFromBool(r))
    else if (comptime @typeInfo(T) == .int or @typeInfo(T) == .comptime_int)
        ZyInt.fromI64(@intCast(r))
    else blk: {
        const v = ZyAny.from(r);
        switch (v) {
            .int, .boolean => break :blk v.asZyInt(),
            .obj => {
                const ix = __zy_dyn_callmethod_try(v, "__index__", .{}, ZyAny.fromNone()) catch
                    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object cannot be interpreted as an integer", .{v.pyType()}) catch "TypeError");
                break :blk try __zy_len_result_try(ix);
            },
            else => return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object cannot be interpreted as an integer", .{v.pyType()}) catch "TypeError"),
        }
    };
    if (ZyInt.cmp(n, ZyInt.fromI64(0)) == .lt) return __zy_raise(__ZY_VALUE_ERROR, "__len__() should return >= 0");
    return n;
}
fn __zy_len_result(r: anytype) ZyInt {
    return __zy_len_result_try(r) catch __zy_unhandled();
}
/// `int(x)` of a dynamic value: a number as itself, an object through its
/// `__int__` (or `__index__`), anything else the TypeError.
/// A value of no fixed type where a number goes with an array (element by
/// element): its value as a float; anything else, Python's TypeError.
fn __zy_dyn_real(v0: ZyAny) f64 {
    const v = v0.unview();
    if (v.isNumeric()) return v.asF64();
    __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "unsupported operand type for an array operation: '{s}'", .{v.pyType()}) catch "TypeError") catch {};
    __zy_unhandled();
}
fn __zy_dyn_int(v: ZyAny) __zy_RErr!ZyInt {
    switch (v) {
        .int, .boolean, .float => return v.asZyInt(),
        .obj => {
            if (v.obj.vt.toint) |f| return f(v.obj.ptr);
            // Bytes (or a bytearray): its digits, as a text's.
            if (v.isBytesLike()) return __zy_int_base_try(__zy_b_view(v), 10);
            // `__int__`, else `__index__` (what one raises goes up).
            const m: []const u8 = if (__zy_rt_has(v, "__int__") or !__zy_rt_has(v, "__index__")) "__int__" else "__index__";
            const r = try __zy_dyn_callmethod_try(v, m, .{}, ZyAny.fromNone());
            return r.asZyInt();
        },
        else => return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "int() argument must be a string, a bytes-like object or a real number, not '{s}'", .{v.pyType()}) catch "TypeError"),
    }
}

/// `a << b` / `a >> b` on machine integers (a literal on the left is an
/// i64): the count as Zig's shifts take it; past the width, what the bits
/// give (0, or -1 shifting a negative right). A Python `int` on either
/// side: Python's exact shift.
fn __ZyShT(comptime A: type) type {
    return if (A == comptime_int) i64 else A;
}
/// The count of a shift on a machine integer, as an i64 (a Python `int`
/// count is one too).
inline fn __zy_shcount(b: anytype) i64 {
    if (comptime @TypeOf(b) == ZyInt) return b.toI64();
    return @intCast(b);
}
/// `a << b` with `a` a machine integer (its width; a Python `int` on the
/// left goes through ZyInt, exact).
inline fn __zy_shl_try(a: anytype, b: anytype) __zy_RErr!__ZyShT(@TypeOf(a)) {
    const T = __ZyShT(@TypeOf(a));
    const x: T = a;
    if (comptime @TypeOf(b) == ZyInt) {
        if (if (b.isBig()) !b.bigPtr().isPositive() else b.small() < 0)
            return __zy_raise(__ZY_VALUE_ERROR, "negative shift count");
        if (b.isBig()) return 0;
        const n = b.small();
        if (n >= @typeInfo(T).int.bits) return 0;
        return x << @as(std.math.Log2Int(T), @intCast(n));
    }
    const n: i64 = @intCast(b);
    if (n < 0) return __zy_raise(__ZY_VALUE_ERROR, "negative shift count");
    if (n >= @typeInfo(T).int.bits) return 0;
    return x << @as(std.math.Log2Int(T), @intCast(n));
}
inline fn __zy_shr_try(a: anytype, b: anytype) __zy_RErr!__ZyShT(@TypeOf(a)) {
    const T = __ZyShT(@TypeOf(a));
    const x: T = a;
    if (comptime @TypeOf(b) == ZyInt) {
        if (if (b.isBig()) !b.bigPtr().isPositive() else b.small() < 0)
            return __zy_raise(__ZY_VALUE_ERROR, "negative shift count");
        if (b.isBig()) return if (x < 0) -1 else 0;
        const n = b.small();
        if (n >= @typeInfo(T).int.bits) return if (x < 0) -1 else 0;
        return x >> @as(std.math.Log2Int(T), @intCast(n));
    }
    const n: i64 = @intCast(b);
    if (n < 0) return __zy_raise(__ZY_VALUE_ERROR, "negative shift count");
    if (n >= @typeInfo(T).int.bits) return if (x < 0) -1 else 0;
    return x >> @as(std.math.Log2Int(T), @intCast(n));
}
inline fn __zy_shl(a: anytype, b: anytype) __ZyShT(@TypeOf(a)) {
    return __zy_shl_try(a, b) catch __zy_unhandled();
}
inline fn __zy_shr(a: anytype, b: anytype) __ZyShT(@TypeOf(a)) {
    return __zy_shr_try(a, b) catch __zy_unhandled();
}
