// ---- runtime/17_attributes_errors_panic.zig ----
/// `exc_type.__name__` en `__exit__`: el nombre de la clase.
fn __zy_excval_name(e: __ZyExcVal) []const u8 {
    return __zy_exc_short_name(e.type_id);
}
/// `exc_type is ValueError`: la clase exacta (un opcional None no lo es).
fn __zy_exc_is(v: anytype, id: u32) bool {
    if (comptime @typeInfo(@TypeOf(v)) == .optional) {
        const x = v orelse return false;
        return x.type_id == id;
    }
    return v.type_id == id;
}
/// What the program assigned to an exception's `__cause__`, `__context__`
/// and `__suppress_context__` (`new_exc.__context__ = old_exc`): kept by the
/// exception's uid, so every copy of the value (every name of the object)
/// sees it.
const __ZyExcChain = struct {
    var cause: std.AutoHashMapUnmanaged(u32, ?__ZyExcVal) = .empty;
    var context: std.AutoHashMapUnmanaged(u32, ?__ZyExcVal) = .empty;
    var suppress: std.AutoHashMapUnmanaged(u32, bool) = .empty;
    /// The identity of the cause or context an exception records by its
    /// type and message (`raise X from Y`): one per (exception, which), so
    /// every read of `e.__cause__` is the same object.
    var derived: std.AutoHashMapUnmanaged(u64, u32) = .empty;
    fn derivedUid(parent: u32, which: u8) u32 {
        const g = derived.getOrPut(std.heap.c_allocator, (@as(u64, parent) << 8) | which) catch @panic("MemoryError");
        if (!g.found_existing) g.value_ptr.* = __zy_exc_next_uid();
        return g.value_ptr.*;
    }
};
/// `e.__cause__ = v`, `e.__context__ = v` (`which` 'c' or 'x'), `e.__suppress_context__ = v` ('s').
fn __zy_excval_set_chain(e: __ZyExcVal, comptime which: u8, v: anytype) void {
    const a = __zy_heap;
    // (Every exception value has an identity; one without would lose this.)
    if (e.uid == 0) @panic("internal: an exception value without identity");
    if (comptime which == 's') {
        __ZyExcChain.suppress.put(a, e.uid, __zy_truthy(v)) catch @panic("MemoryError");
        return;
    }
    const x: ?__ZyExcVal = __zy_conv_as(?__ZyExcVal, v);
    if (comptime which == 'c') {
        __ZyExcChain.cause.put(a, e.uid, x) catch @panic("MemoryError");
        // (Setting `__cause__` sets `__suppress_context__`, as in Python.)
        __ZyExcChain.suppress.put(a, e.uid, true) catch @panic("MemoryError");
    } else __ZyExcChain.context.put(a, e.uid, x) catch @panic("MemoryError");
}
/// `e.__cause__`: la excepción de `raise ... from`, o None.
fn __zy_excval_cause(e: __ZyExcVal) ?__ZyExcVal {
    if (e.uid != 0) if (__ZyExcChain.cause.get(e.uid)) |v| return v;
    if (e.cause_id == 0) return null;
    if (e.cause_ref) |c| return c.*;
    return .{ .type_id = e.cause_id, .msg = e.cause_msg, .uid = __ZyExcChain.derivedUid(e.uid, 'c') };
}
/// `e.__suppress_context__`: raised with `from`.
fn __zy_excval_suppress(e: __ZyExcVal) bool {
    if (e.uid != 0) if (__ZyExcChain.suppress.get(e.uid)) |v| return v;
    return e.suppress;
}
/// `e.__context__`: the exception being handled when `e` was raised, or None.
fn __zy_excval_context(e: __ZyExcVal) ?__ZyExcVal {
    if (e.uid != 0) if (__ZyExcChain.context.get(e.uid)) |v| return v;
    if (e.context_id == 0) return null;
    // (The handled exception it was raised in: that same object.)
    if (e.context_ref) |c| return c.*;
    return .{ .type_id = e.context_id, .msg = e.context_msg, .uid = if (e.context_uid != 0) e.context_uid else __ZyExcChain.derivedUid(e.uid, 'x') };
}
fn __zy_excval_args(e: __ZyExcVal) ZyAny {
    return e.args();
}
/// `OSError(errno, strerror[, filename])`; una que lanzó el runtime trae su
/// mensaje como `[Errno N] texto: 'fichero'`.
fn __zy_excval_oserr(e: __ZyExcVal, part: u8) ZyAny {
    if (e.args_v) |a| {
        const xs = a.iterSlice();
        if (xs.len >= 2 and xs.len <= 5) {
            if (part == 0) return xs[0];
            if (part == 1) return xs[1];
            if (part == 3) return if (xs.len == 5) xs[4] else ZyAny.fromNone();
            return if (xs.len >= 3) xs[2] else ZyAny.fromNone();
        }
        return ZyAny.fromNone();
    }
    const m = e.msg;
    if (!std.mem.startsWith(u8, m, "[Errno ")) return ZyAny.fromNone();
    const close = std.mem.indexOfScalar(u8, m, ']') orelse return ZyAny.fromNone();
    const n = std.fmt.parseInt(i64, m["[Errno ".len..close], 10) catch return ZyAny.fromNone();
    if (part == 0) return ZyAny.from(ZyInt.fromI64(n));
    const rest = std.mem.trimStart(u8, m[close + 1 ..], " ");
    const sep = std.mem.indexOf(u8, rest, ": '");
    if (part == 1) return .{ .str = if (sep) |k| rest[0..k] else rest };
    if (sep) |k| {
        const f = rest[k + 3 ..];
        return .{ .str = if (f.len > 0 and f[f.len - 1] == '\'') f[0 .. f.len - 1] else f };
    }
    return ZyAny.fromNone();
}
/// `e.name = v` on a built-in exception value.
fn __zy_excval_setattr(e: *__ZyExcVal, name: []const u8, v: ZyAny) void {
    const d: *ZyDict([]const u8, ZyAny) = if (e.xattrs) |h| @ptrCast(@alignCast(h)) else blk: {
        const p = __zy_pool_create(ZyDict([]const u8, ZyAny));
        p.* = ZyDict([]const u8, ZyAny).init();
        e.xattrs = @ptrCast(p);
        break :blk p;
    };
    d.put(name, v);
}
/// An attribute the raised object itself has (`self.pos = pos` in a class of
/// the program derived from a built-in exception), or null.
fn __zy_excval_own(e: __ZyExcVal, name: []const u8) ?ZyAny {
    if (std.mem.eql(u8, name, "__notes__")) if (__ZyExcNotes.map.get(e.uid)) |xs| return ZyAny.from(xs);
    if (e.xattrs) |h| if (@as(*ZyDict([]const u8, ZyAny), @ptrCast(@alignCast(h))).get(name)) |v| return v;
    const o = __zy_excval_obj(e) orelse return null;
    return __zy_getattr_opt(o, name);
}
/// `e.name` for a name the built-in exception does not have: the raised
/// object's attribute, or AttributeError.
/// `e.encoding`, `e.object`, `e.start`, `e.end`, `e.reason` of a
/// UnicodeDecodeError and its kin: the fields of its args
/// (`__zy_raise_unicode`).
fn __zy_excval_unicode(e: __ZyExcVal, name: []const u8) ?ZyAny {
    if (!__zy_exc_isa(e.type_id, __ZY_UNICODE_ERROR) or e.type_id == __ZY_UNICODE_ERROR) return null;
    const av = e.args_v orelse return null;
    const xs = av.asTuple().slice();
    // UnicodeTranslateError(object, start, end, reason): no encoding.
    if (xs.len == 4 and e.type_id == __ZY_UNICODE_TRANSLATE_ERROR) {
        for ([_][]const u8{ "object", "start", "end", "reason" }, 0..) |f, i| if (std.mem.eql(u8, name, f)) return xs[i];
        return null;
    }
    if (xs.len != 5) return null;
    for ([_][]const u8{ "encoding", "object", "start", "end", "reason" }, 0..) |f, i| if (std.mem.eql(u8, name, f)) return xs[i];
    return null;
}
/// `CalledProcessError(returncode, cmd[, output[, stderr]])` and
/// `TimeoutExpired(cmd, timeout[, output[, stderr]])` attributes when built
/// directly in Python (runtime-raised ones also populate `xattrs`).
fn __zy_excval_subprocess(e: __ZyExcVal, name: []const u8) ?ZyAny {
    const eq = std.mem.eql;
    if (__zy_exc_isa(e.type_id, __ZY_CALLED_PROCESS_ERROR)) {
        const av = e.args_v orelse return null;
        const xs = av.iterSlice();
        if (eq(u8, name, "returncode") and xs.len >= 1) return xs[0];
        if (eq(u8, name, "cmd") and xs.len >= 2) return xs[1];
        if ((eq(u8, name, "output") or eq(u8, name, "stdout"))) return if (xs.len >= 3) xs[2] else ZyAny.fromNone();
        if (eq(u8, name, "stderr")) return if (xs.len >= 4) xs[3] else ZyAny.fromNone();
    } else if (__zy_exc_isa(e.type_id, __ZY_TIMEOUT_EXPIRED)) {
        const av = e.args_v orelse return null;
        const xs = av.iterSlice();
        if (eq(u8, name, "cmd") and xs.len >= 1) return xs[0];
        if (eq(u8, name, "timeout") and xs.len >= 2) return xs[1];
        if ((eq(u8, name, "output") or eq(u8, name, "stdout"))) return if (xs.len >= 3) xs[2] else ZyAny.fromNone();
        if (eq(u8, name, "stderr")) return if (xs.len >= 4) xs[3] else ZyAny.fromNone();
    }
    return null;
}
fn __zy_excval_attr_try(e: __ZyExcVal, name: []const u8) __zy_RErr!ZyAny {
    if (__zy_excval_own(e, name)) |v| return v;
    if (__zy_excval_unicode(e, name)) |v| return v;
    if (__zy_excval_subprocess(e, name)) |v| return v;
    return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object has no attribute '{s}'", .{ __zy_exc_short_name(e.type_id), name }) catch "AttributeError");
}
fn __zy_excval_attr(e: __ZyExcVal, name: []const u8) ZyAny {
    return __zy_excval_attr_try(e, name) catch __zy_unhandled();
}
fn __zy_excval_errno(e: __ZyExcVal) ZyAny {
    if (__zy_excval_own(e, "errno")) |v| return v;
    return __zy_excval_oserr(e, 0);
}
fn __zy_excval_strerror(e: __ZyExcVal) ZyAny {
    if (__zy_excval_own(e, "strerror")) |v| return v;
    return __zy_excval_oserr(e, 1);
}
fn __zy_excval_filename2(e: __ZyExcVal) ZyAny {
    if (__zy_excval_own(e, "filename2")) |v| return v;
    if (e.args_v == null) return ZyAny.fromNone();
    return __zy_excval_oserr(e, 3);
}
fn __zy_excval_filename(e: __ZyExcVal) ZyAny {
    if (__zy_excval_own(e, "filename")) |v| return v;
    if (__zy_excval_syn(e, 1)) |v| return v;
    return __zy_excval_oserr(e, 2);
}
/// `e.code` / `e.value`: the object's own attribute (a class of the
/// program), else the first argument.
fn __zy_excval_code(e: __ZyExcVal) ZyAny {
    return __zy_excval_own(e, "code") orelse __zy_exit_code_arg(e);
}
fn __zy_excval_value(e: __ZyExcVal) ZyAny {
    return __zy_excval_own(e, "value") orelse __zy_excval_first(e);
}
/// `e.code` de `SystemExit`, `e.value` de `StopIteration`: el primer
/// argumento, o None.
/// `SystemExit(...).code`: None with no argument, the argument with one,
/// the tuple of them with several (`SystemExit('bye', 2).code`).
fn __zy_exit_code_arg(e: __ZyExcVal) ZyAny {
    if (e.args_v) |a| if (a.iterSlice().len > 1) return a;
    return __zy_excval_first(e);
}
fn __zy_excval_first(e: __ZyExcVal) ZyAny {
    const a = e.args_v orelse {
        if (e.type_id == __ZY_SYSTEM_EXIT) return ZyAny.fromNone();
        if (e.msg.len > 0) return .{ .str = e.msg };
        return ZyAny.fromNone();
    };
    const xs = a.iterSlice();
    if (xs.len == 0) return ZyAny.fromNone();
    return xs[0];
}
/// `e.args` de una excepción del usuario: `(mensaje,)` o `()`.
fn __zy_uexc_args(o: anytype) ZyAny {
    const T = switch (@typeInfo(@TypeOf(o))) {
        .pointer => |p| p.child,
        else => @TypeOf(o),
    };
    if (comptime @hasField(T, "__zy_args")) if (o.__zy_args != .none) return o.__zy_args;
    var xs = ZyList(ZyAny).init();
    if (comptime @hasField(T, "__zy_msg")) xs.append(ZyAny{ .str = o.__zy_msg });
    return .{ .tuple = __zy_box_handle(xs) };
}
/// The message of a user exception being raised: its own `__str__` when
/// the class defines one, else `msg`.
fn __zy_uexc_msg(o: anytype, msg: []const u8) []const u8 {
    if (comptime @typeInfo(@TypeOf(o)) == .pointer) {
        const T = @typeInfo(@TypeOf(o)).pointer.child;
        if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_str_m")) return @constCast(o).__zy_str_m();
    }
    return msg;
}
/// `repr(e)` of a user exception: `Custom('x')`, from its arguments.
fn __zy_uexc_repr(o: anytype) []const u8 {
    const T = switch (@typeInfo(@TypeOf(o))) {
        .pointer => |p| p.child,
        else => @TypeOf(o),
    };
    var w = __ZyBuf{};
    w.writeAll(T.__zy_pyname);
    const a = __zy_uexc_args(o);
    const xs = a.asTuple().slice();
    if (xs.len == 1) {
        w.writeAll("(");
        xs[0].repr(&w);
        w.writeAll(")");
    } else a.print(&w);
    return __zy_str_dupe(w.bytes());
}
/// The arguments a user exception was built with, as a dynamic tuple, or
/// None when one of them cannot be held as a dynamic value.
fn __zy_args_tuple(args: anytype) ZyAny {
    var xs = ZyList(ZyAny).init();
    inline for (args) |a| xs.append(__zy_any_of(a) orelse return ZyAny.fromNone());
    return .{ .tuple = __zy_box_handle(xs) };
}
/// A user exception being raised: the `args` its `__init__` set.
fn __zy_exc_obj_args(o: anytype) void {
    const T = switch (@typeInfo(@TypeOf(o))) {
        .pointer => |p| p.child,
        else => @TypeOf(o),
    };
    if (comptime @hasField(T, "__zy_args")) if (o.__zy_args != .none) {
        __zy_exc.args = o.__zy_args;
    };
}
/// `super().__init__(a, b, *rest)` of an exception: its `args` tuple.
fn __zy_args_build(pos: anytype, star: anytype) ZyAny {
    var xs = ZyList(ZyAny).init();
    inline for (pos) |a| xs.append(ZyAny.from(a));
    if (comptime @TypeOf(star) != @TypeOf(null)) {
        for (ZyAny.from(star).iterSlice()) |v| xs.append(v);
    }
    return .{ .tuple = __zy_box_handle(xs) };
}
/// `obj.args = v` on an exception of the program: its `args` and message
/// from the field just stored (a tuple of `v`'s items).
fn __zy_exc_args_sync(o: anytype, oserr: bool) void {
    const P = @TypeOf(o);
    const T = if (@typeInfo(P) == .pointer) @typeInfo(P).pointer.child else P;
    if (comptime !(@hasField(T, "__zy_args") and @hasField(T, "__zy_msg") and @hasField(T, "args"))) return;
    o.__zy_args = __zy_args_build(.{}, o.args);
    o.__zy_msg = __zy_args_text(o.__zy_args);
    if (oserr) o.__zy_msg = __zy_oserr_text(o.__zy_args, o.__zy_msg);
}
/// The message for those `args`: empty, the only one, or their tuple.
fn __zy_args_text(args: ZyAny) []const u8 {
    const xs = args.iterSlice();
    if (xs.len == 0) return "";
    if (xs.len == 1) return __zy_str(xs[0]);
    return __zy_repr(args);
}
/// The message of an OSError (of a class derived from it) for its `args`:
/// `[Errno 2] text`, `[Errno 2] text: 'file'`, `... -> 'file2'` with two to
/// five of them (errno, strerror, filename, winerror, filename2), as
/// CPython's `OSError.__str__`; otherwise `fallback`.
fn __zy_oserr_text(args: ZyAny, fallback: []const u8) []const u8 {
    if (args == .none) return fallback;
    const xs = args.iterSlice();
    if (xs.len < 2 or xs.len > 5) return fallback;
    var out = std.ArrayList(u8).empty;
    const a = __zy_str_alloc();
    out.print(a, "[Errno {s}] {s}", .{ __zy_str(xs[0]), __zy_str(xs[1]) }) catch return fallback;
    if (xs.len >= 3 and xs[2] != .none) {
        out.print(a, ": {s}", .{__zy_repr(xs[2])}) catch return fallback;
        if (xs.len == 5 and xs[4] != .none) out.print(a, " -> {s}", .{__zy_repr(xs[4])}) catch return fallback;
    }
    return out.items;
}
/// A raised-exception value for an object of an exception class of the
/// program, to read the attributes of its built-in base from its `args`
/// (`e.errno` of a class derived from OSError).
fn __zy_uexc_val(o: anytype) __ZyExcVal {
    const T = switch (@typeInfo(@TypeOf(o))) {
        .pointer => |p| p.child,
        else => @TypeOf(o),
    };
    return .{ .type_id = __ZY_OS_ERROR, .msg = if (comptime @hasField(T, "__zy_msg")) o.__zy_msg else "", .args_v = __zy_uexc_args(o) };
}
/// An object of an exception class of the program, caught as the exception
/// `v` (`except C as e`, or read as a dynamic value): it keeps `v`, the
/// exception it is, for its chain (`__zy_uexc_chain`).
fn __zy_uexc_link(o: anytype, v: __ZyExcVal) @TypeOf(o) {
    const T = @typeInfo(@TypeOf(o)).pointer.child;
    if (comptime @hasField(T, "__zy_excv")) if (v.uid != 0) {
        if (o.__zy_excv) |p| if (p.uid == v.uid) return o;
        o.__zy_excv = __zy_exc_ref(v);
    };
    return o;
}
/// `e.__cause__`, `e.__context__`, `e.__suppress_context__`,
/// `e.__traceback__` of an object of an exception class of the program: of
/// the exception it was caught as (none if it never was raised).
fn __zy_uexc_chain(comptime which: []const u8, o: anytype) ZyAny {
    const T = switch (@typeInfo(@TypeOf(o))) {
        .pointer => |p| p.child,
        else => @TypeOf(o),
    };
    const v: __ZyExcVal = if (comptime @hasField(T, "__zy_excv")) (if (o.__zy_excv) |p| p.* else .{}) else .{};
    if (comptime std.mem.eql(u8, which, "__cause__")) return ZyAny.from(__zy_excval_cause(v));
    if (comptime std.mem.eql(u8, which, "__context__")) return ZyAny.from(__zy_excval_context(v));
    if (comptime std.mem.eql(u8, which, "__suppress_context__")) return ZyAny.from(__zy_excval_suppress(v));
    return __zy_excval_traceback(v);
}
/// The message of an exception built with several arguments: their tuple.
fn __zy_args_msg(args: ZyAny, fallback: []const u8) []const u8 {
    if (args == .none) return fallback;
    return __zy_repr(args);
}
/// El nombre de la clase de la excepción (`type(e).__name__`): sin el
/// módulo (`_queue.Empty` → `Empty`).
fn __zy_exc_short_name(id: u32) []const u8 {
    const full = __zy_exc_name(id);
    if (std.mem.lastIndexOfScalar(u8, full, '.')) |dot| return full[dot + 1 ..];
    return full;
}
/// `raise e` de una excepción capturada: la misma clase y los mismos
/// argumentos.
fn __zy_exc_reraise(e: __ZyExcVal, file: []const u8, line: u32) void {
    __zy_set_exc(e.type_id, e.msg, file, line);
    __zy_exc.args = e.args_v;
    __zy_exc.xattrs = e.xattrs;
    __zy_exc.uid = e.uid;
    if (e.uid != 0) __zy_exc_raised.put(std.heap.c_allocator, e.uid, {}) catch @panic("MemoryError");
}
/// The exception objects that were raised (they have a `__traceback__`).
var __zy_exc_raised: std.AutoHashMapUnmanaged(u32, void) = .empty;
/// `e.__traceback__`: None until the exception is raised.
fn __zy_excval_traceback(e: __ZyExcVal) ZyAny {
    if (e.uid == 0 or !__zy_exc_raised.contains(e.uid)) return .none;
    // (Stands for its frames through the exception itself: what
    // `traceback.extract_tb(e.__traceback__)` reads, `e._zy_tb`.)
    return ZyAny.from(e);
}

/// An attribute a runtime object has not (a field of another platform's
/// version of it): Python's AttributeError.
fn __zy_native_attr_missing(comptime T: type, comptime name: []const u8) noreturn {
    const tn = comptime __zy_rt_typename_short(T);
    __zy_raise(__ZY_ATTRIBUTE_ERROR, "'" ++ tn ++ "' object has no attribute '" ++ name ++ "'") catch {};
    __zy_unhandled();
}
fn __zy_rt_typename_short(comptime T: type) []const u8 {
    const P = __ZyObjOf(T);
    if (comptime @hasDecl(P, "__zy_pyname")) return comptime P.__zy_pyname;
    return comptime @typeName(P);
}
/// What an object's `__hash__` gave, as its hash: one that never returns a
/// value (it only raises, or gives None) is Python's TypeError.
fn __zy_hash_ret(v: anytype) ZyInt {
    return __zy_hash_dunder_try(v) catch __zy_unhandled();
}
/// The truth of an object by what its class's `__bool__` returned (or the
/// call itself, which may raise): a bool; anything else is Python's
/// TypeError.
fn __zy_bool_ret_try(r: anytype) __zy_RErr!bool {
    const v = if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
    const T = @TypeOf(v);
    if (comptime T == bool) return v;
    if (comptime T == ZyAny) if (v == .boolean) return v.boolean;
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "__bool__ should return bool, returned {s}", .{__zy_type_repr_name(__zy_dyn_typename(ZyAny.from(v)))}) catch "__bool__ should return bool");
}
/// The truth of an object by its `__len__` (no `__bool__`): not zero; a
/// negative length is Python's ValueError, no integer its TypeError.
fn __zy_len_truth_try(r: anytype) __zy_RErr!bool {
    const v = if (comptime @typeInfo(@TypeOf(r)) == .error_union) try r else r;
    const a = ZyAny.from(v);
    const n: ZyInt = switch (a) {
        .int => |x| x,
        .boolean => |b| ZyInt.fromI64(@intFromBool(b)),
        else => return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object cannot be interpreted as an integer", .{__zy_type_repr_name(__zy_dyn_typename(a))}) catch "TypeError"),
    };
    if (n.lt(ZyInt.fromI64(0))) return __zy_raise(__ZY_VALUE_ERROR, "__len__() should return >= 0");
    return !n.eq(ZyInt.fromI64(0));
}
/// What `hash(obj)` gives of what its class's `__hash__` returned: an
/// integer as hash() reduces it; anything else is Python's TypeError.
/// (CPython's `slot_tp_hash`: a value that fits a machine word as it is,
/// -1 as -2; a bigger one, the hash of that int.)
fn __zy_hash_dunder_try(v: anytype) __zy_RErr!ZyInt {
    const T = @TypeOf(v);
    const n: ZyInt = if (comptime T == ZyAny) switch (v) {
        .int => |x| x,
        .boolean => |b| ZyInt.fromI64(@intFromBool(b)),
        else => return __zy_raise(__ZY_TYPE_ERROR, "__hash__ method should return an integer"),
    } else if (comptime T == ZyInt) v else if (comptime T == bool) ZyInt.fromI64(@intFromBool(v)) else if (comptime T == comptime_int or @typeInfo(T) == .int) ZyInt.fromI64(@intCast(v)) else return __zy_raise(__ZY_TYPE_ERROR, "__hash__ method should return an integer");
    if (n.isBig()) return __zy_hash_try(n);
    return if (n.small() == -1) ZyInt.fromI64(-2) else n;
}
fn __zy_hash_dunder(v: anytype) ZyInt {
    return __zy_hash_dunder_try(v) catch __zy_unhandled();
}
/// KeyError con la clave como la muestra Python (`KeyError: 'q'`), the key
/// itself its `args` (`e.args[0]`, `repr(e)`).
fn __zy_key_raise(key: anytype) __zy_RErr {
    const r = __zy_raise(__ZY_KEY_ERROR, __zy_repr(key));
    __zy_exc_set_args(.{key});
    return r;
}
/// A KeyError of the container's own words (`'pop from an empty set'`):
/// the text its one argument.
fn __zy_key_raise_msg(text: []const u8) __zy_RErr {
    const r = __zy_raise(__ZY_KEY_ERROR, __zy_repr(text));
    __zy_exc_set_args(.{text});
    return r;
}
fn __zy_key_panic(key: anytype) noreturn {
    @branchHint(.cold);
    const r = __zy_repr(key);
    const m = std.mem.concat(__zy_heap, u8, &.{ "KeyError: ", r }) catch @panic("KeyError");
    @panic(m);
}

// `raise X(msg) from Y`: attach the currently-stored exception as the cause.
fn __zy_raise_from(id: u32, msg: []const u8, cause_id: u32, cause_msg: []const u8) __zy_RErr {
    __zy_exc = .{ .type_id = id, .msg = msg, .cause_id = cause_id, .cause_msg = cause_msg };
    __zy_exc_set_context();
    return error.ZyRaise;
}

// Write raw bytes to stderr (fd 2), mirroring __zy_write_stdout.
// El tipo de un valor dinámico, en la forma en que Python lo imprime.
/// `<class 'int'>` → `int`; `<class '__main__.P'>` → `P`.
fn __zy_type_repr_name(r: []const u8) []const u8 {
    const a = (std.mem.indexOfScalar(u8, r, '\'') orelse return r) + 1;
    const b = std.mem.lastIndexOfScalar(u8, r, '\'') orelse return r;
    if (b <= a) return r;
    const full = r[a..b];
    return if (std.mem.lastIndexOfScalar(u8, full, '.')) |d| full[d + 1 ..] else full;
}
/// `x.m(...)` sobre un valor dinámico que no tiene `m`: el
/// `AttributeError` de Python (`'int' object has no attribute 'm'`).
fn __zy_no_attr(v: ZyAny, name: []const u8) noreturn {
    __zy_no_attr_set(v, name);
    __zy_unhandled();
}
// ── Atributos que la clase no declara ─────────────────────────────────
// `obj.nuevo = v` o `setattr(obj, "nuevo", v)` con un nombre que no es un
// campo: el valor va a un diccionario propio de ese objeto, en una tabla
// aparte (la struct de la clase no cambia y ninguna otra instancia lo
// ve). La tabla es débil: el recolector marca los diccionarios de los
// objetos vivos y olvida los de los muertos (`gcTrace`).
// `del obj.field` of a field the class declares: the struct keeps the
// slot, so the object's own table records it as gone (a key no attribute
// name can have) until it is stored again.
fn __zy_field_delkey(buf: []u8, name: []const u8) []const u8 {
    if (name.len + 1 > buf.len) return name;
    buf[0] = 1;
    @memcpy(buf[1 .. name.len + 1], name);
    return buf[0 .. name.len + 1];
}
/// The bit of field `name` in `__zy_unset` of class `P` (classes.zig
/// `emitUnsetTracking`), if the object may lack it.
fn __zy_unset_bit(comptime P: type, name: []const u8) ?usize {
    if (comptime @typeInfo(P) != .@"struct" or !@hasDecl(P, "__zy_tracked")) return null;
    inline for (P.__zy_tracked, 0..) |t, i| if (std.mem.eql(u8, t, name)) return i;
    return null;
}
/// An object of a class with subclasses (codegen `__ZyPoly_*`): its
/// active variant answers for it.
fn __zy_is_poly(comptime T: type) bool {
    return @typeInfo(T) == .@"union" and @hasDecl(T, "__zy_poly");
}
fn __zy_field_deleted(o: anytype, name: []const u8) bool {
    if (comptime __zy_is_poly(@TypeOf(o))) switch (o) {
        inline else => |__pv| return __zy_field_deleted(__pv, name),
    };
    if (comptime @typeInfo(@TypeOf(o)) == .pointer and @typeInfo(__ZyObjOf(@TypeOf(o))) == .@"struct" and @hasDecl(__ZyObjOf(@TypeOf(o)), "__zy_tracked"))
        return if (__zy_unset_bit(__ZyObjOf(@TypeOf(o)), name)) |i| o.__zy_unset.isSet(i) else false;
    const k = __ZyXattr.keyOf(o) orelse return false;
    return __ZyXattr.isDelKey(k, name);
}
/// `o.name` of a field the object may lack (`__zy_unset`): the field, or
/// Python's AttributeError when the object has none.
inline fn __zy_fptr_try(o: anytype, comptime name: []const u8) __zy_RErr!*@TypeOf(@field(o.*, name)) {
    if (__zy_field_deleted(o, name)) {
        // (Its class's `__getattr__`, as Python calls it when the lookup
        // fails: what it gives, in the field's slot, which stays unset.)
        if (comptime @typeInfo(@TypeOf(o)) == .pointer) {
            const ov = __zy_attr_owner(o);
            if (ov == .obj and ov.obj.vt.program_class and __zy_rt_has(ov, "__getattr__")) {
                const v = try __zy_dyn_callmethod_try(ov, "__getattr__", .{ZyAny.from(name)}, ZyAny.fromNone());
                @field(@constCast(o).*, name) = __zy_conv_as(@TypeOf(@field(o.*, name)), v);
                return &@field(@constCast(o).*, name);
            }
        }
        __zy_no_attr_set(__zy_attr_owner(o), name);
        return error.ZyRaise;
    }
    return &@field(@constCast(o).*, name);
}
/// A field that may be unset, with the class attribute of the same name
/// behind it (`self._inverted_` where the class says `_inverted_ = None`).
inline fn __zy_fread_or(o: anytype, comptime name: []const u8, class_value: anytype) @TypeOf(@field(o.*, name)) {
    if (__zy_field_deleted(o, name)) return __zy_conv_as(@TypeOf(@field(o.*, name)), class_value);
    return @field(o.*, name);
}
/// A field read through the active variant of a polymorphic object, which
/// may lack it: the field, or (unset) the class attribute of that name
/// along the variant's MRO, else Python's AttributeError.
inline fn __zy_fread_cls_try(o: anytype, comptime name: []const u8) __zy_RErr!@TypeOf(@field(o.*, name)) {
    if (!__zy_field_deleted(o, name)) return @field(o.*, name);
    const P = __ZyObjOf(@TypeOf(o));
    if (comptime @hasDecl(P, "__zy_mro") and @hasDecl(P, "__zy_pyname")) {
        if (__zy_vt_lookup(__zy_obj_vt(P), name)) |v|
            return __zy_conv_as(@TypeOf(@field(o.*, name)), __zy_descr_get(v, ZyAny.from(o), ZyAny.from(P)));
    }
    return (try __zy_fptr_try(o, name)).*;
}
inline fn __zy_fread_cls(o: anytype, comptime name: []const u8) @TypeOf(@field(o.*, name)) {
    return __zy_fread_cls_try(o, name) catch __zy_unhandled();
}
inline fn __zy_fptr(o: anytype, comptime name: []const u8) *@TypeOf(@field(o.*, name)) {
    return __zy_fptr_try(o, name) catch __zy_unhandled();
}
fn __zy_field_del(o: anytype, name: []const u8) __zy_RErr!void {
    if (comptime __zy_is_poly(@TypeOf(o))) switch (o) {
        inline else => |__pv| return __zy_field_del(__pv, name),
    };
    if (__zy_field_deleted(o, name)) {
        __zy_no_attr_set(__zy_attr_owner(o), name);
        return error.ZyRaise;
    }
    if (comptime @typeInfo(@TypeOf(o)) == .pointer and @typeInfo(__ZyObjOf(@TypeOf(o))) == .@"struct" and @hasDecl(__ZyObjOf(@TypeOf(o)), "__zy_tracked")) {
        if (__zy_unset_bit(__ZyObjOf(@TypeOf(o)), name)) |i| @constCast(o).__zy_unset.set(i);
        return;
    }
    var buf: [256]u8 = undefined;
    _ = __ZyXattr.set(o, __zy_field_delkey(&buf, name), .none);
}
fn __zy_field_undel(o: anytype, name: []const u8) void {
    if (comptime __zy_is_poly(@TypeOf(o))) switch (o) {
        inline else => |__pv| return __zy_field_undel(__pv, name),
    };
    if (comptime @typeInfo(@TypeOf(o)) == .pointer and @typeInfo(__ZyObjOf(@TypeOf(o))) == .@"struct" and @hasDecl(__ZyObjOf(@TypeOf(o)), "__zy_tracked")) {
        if (__zy_unset_bit(__ZyObjOf(@TypeOf(o)), name)) |i| @constCast(o).__zy_unset.unset(i);
        return;
    }
    if (__ZyXattr.map.count() == 0) return;
    var buf: [256]u8 = undefined;
    _ = __ZyXattr.del(o, __zy_field_delkey(&buf, name));
}
/// `delattr(o, name)`: a declared field (recorded as gone) or an attribute
/// of the object's own.
fn __zy_delattr(o: anytype, name0: anytype) __zy_RErr!void {
    const name = __zy_attr_name(name0);
    // A property of its class (a descriptor's `__delete__`): its deleter.
    if (try __zy_prop_by_name(o, name, ZyAny.fromNone(), false)) return;
    return __zy_delattr_own(o, name);
}
/// The deletion of one of the object's own attributes (from its
/// `__dict__`), past its class's properties and descriptors.
fn __zy_delattr_own(o: anytype, name: []const u8) __zy_RErr!void {
    const T = @TypeOf(o);
    // A class of the program (`delattr(C, name)`).
    if (comptime T == type) {
        if (comptime @typeInfo(o) == .@"struct" and @hasDecl(o, "__zy_pyname")) return __zy_class_delattr_try(__zy_class_obj(o), name);
        return __zy_raise(__ZY_TYPE_ERROR, "cannot set attribute of immutable type");
    }
    if (comptime T == *__ZyClassObj) return __zy_class_delattr_try(o, name);
    if (comptime T == ZyAny) {
        if (o == .obj and o.obj.vt == __zy_obj_vt(__ZyClassObj)) {
            return __zy_class_delattr_try(@ptrCast(@alignCast(o.obj.ptr)), name);
        }
    }
    // A function: from its dict.
    if (comptime __zy_is_fn(__ZyObjOf(T))) {
        if (__zy_fattrs(o)) |d| return __zy_fattr_del_try(d, name);
        return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'function' object has no attribute '{s}'", .{name}) catch "AttributeError");
    }
    if (comptime @typeInfo(T) == .pointer) {
        const P = __ZyObjOf(T);
        if (comptime @typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_pyname")) {
            inline for (@typeInfo(P).@"struct".fields) |f| {
                if (comptime __zy_attr_visible(f.name)) {
                    if (std.mem.eql(u8, f.name, name)) return __zy_field_del(o, name);
                }
            }
        }
    }
    return __zy_xattr_del(o, name);
}
/// `del obj.name` of an attribute of the object's own: AttributeError when
/// it is not there.
fn __zy_xattr_del(o: anytype, name: []const u8) __zy_RErr!void {
    if (__ZyXattr.del(o, name)) return;
    __zy_no_attr_set(ZyAny.from(o), name);
    return error.ZyRaise;
}
const __ZyXattr = struct {
    const D = ZyDict([]const u8, ZyAny);
    var map: std.AutoHashMapUnmanaged(usize, *D) = .empty;
    inline fn keyOf(o: anytype) ?usize {
        const T = @TypeOf(o);
        if (comptime T == ZyAny) return if (o == .obj) @intFromPtr(o.obj.ptr) else null;
        if (comptime @typeInfo(T) == .pointer) return @intFromPtr(o);
        return null;
    }
    noinline fn getKey(k: usize, name: []const u8) ?ZyAny {
        if (map.count() == 0) return null;
        const d = map.get(k) orelse return null;
        return d.get(name);
    }
    inline fn get(o: anytype, name: []const u8) ?ZyAny {
        if (map.count() == 0) return null;
        const k = keyOf(o) orelse return null;
        return getKey(k, name);
    }
    noinline fn isDelKey(k: usize, name: []const u8) bool {
        if (map.count() == 0) return false;
        var buf: [256]u8 = undefined;
        return getKey(k, __zy_field_delkey(&buf, name)) != null;
    }
    noinline fn setKey(k: usize, name: []const u8, v: ZyAny) bool {
        const g = map.getOrPut(std.heap.c_allocator, k) catch @panic("MemoryError");
        if (!g.found_existing) {
            const d = __zy_pool_create(D);
            d.* = D.init();
            g.value_ptr.* = d;
        }
        g.value_ptr.*.put(__zy_str_alloc().dupe(u8, name) catch @panic("MemoryError"), v);
        return true;
    }
    inline fn set(o: anytype, name: []const u8, v: ZyAny) bool {
        const k = keyOf(o) orelse return false;
        return setKey(k, name, v);
    }
    noinline fn copyVarsKey(d: *D, k: usize, skip_del: bool) void {
        if (map.count() == 0) return;
        const x = map.get(k) orelse return;
        for (x.items.items) |e| if (e.used and (!skip_del or !(e.key.len > 0 and e.key[0] == 1))) d.put(e.key, e.value);
    }
    /// The attributes `from` holds by name, onto `to` (a copy of it), deep
    /// copied when `deep`.
    noinline fn copyKey(fk: usize, tk: usize, deep: bool) void {
        if (map.count() == 0) return;
        const d = map.get(fk) orelse return;
        for (d.items.items) |e| if (e.used) {
            _ = setKey(tk, e.key, if (deep) __zy_copy_deep_in(e.value) else e.value);
        };
    }
    inline fn copyTo(from: anytype, to: anytype, deep: bool) void {
        const fk = keyOf(from) orelse return;
        const tk = keyOf(to) orelse return;
        copyKey(fk, tk, deep);
    }
    /// The object at `k` is freed (`__zy_free_value`): its attributes too.
    fn forget(k: usize) void {
        if (map.count() == 0) return;
        _ = map.remove(k);
    }
    noinline fn delKey(k: usize, name: []const u8) bool {
        if (map.count() == 0) return false;
        const d = map.get(k) orelse return false;
        return d.pop(name) != null;
    }
    inline fn del(o: anytype, name: []const u8) bool {
        if (map.count() == 0) return false;
        const k = keyOf(o) orelse return false;
        return delKey(k, name);
    }
    /// Para el recolector, tras marcar: los diccionarios de los objetos
    /// vivos se marcan (y lo que alcanzan, hasta que no cambie nada); las
    /// entradas de los objetos muertos se quitan.
    fn gcTrace() void {
        if (map.count() == 0) return;
        var changed = true;
        while (changed) {
            changed = false;
            var it = map.iterator();
            while (it.next()) |e| {
                if (!__ZyGc.isMarked(e.key_ptr.*)) continue;
                if (__ZyGc.isMarked(@intFromPtr(e.value_ptr.*))) continue;
                __ZyGc.candidate(@intFromPtr(e.value_ptr.*));
                __ZyGc.drain();
                changed = true;
            }
        }
        var dead: std.ArrayList(usize) = .empty;
        defer dead.deinit(std.heap.c_allocator);
        var it = map.iterator();
        while (it.next()) |e| if (!__ZyGc.isMarked(e.key_ptr.*)) dead.append(std.heap.c_allocator, e.key_ptr.*) catch {};
        for (dead.items) |k| _ = map.remove(k);
    }
};
fn __zy_xattr_get_try(o: anytype, name: []const u8) __zy_RErr!ZyAny {
    if (__ZyXattr.get(o, name)) |v| return v;
    __zy_no_attr_set(__zy_attr_owner(o), name);
    return error.ZyRaise;
}
fn __zy_xattr_get(o: anytype, name: []const u8) ZyAny {
    return __zy_xattr_get_try(o, name) catch __zy_unhandled();
}
/// `o.name` for a variable of `o`'s class (`class_value`): the object's own
/// value when it holds one (`setattr(o, name, v)`), else the class's.
fn __zy_xattr_or(o: anytype, name: []const u8, class_value: anytype) @TypeOf(class_value) {
    if (__ZyXattr.get(o, name)) |v| return __zy_dyn_as(@TypeOf(class_value), v);
    return class_value;
}
/// `o.m(args)` with `m` neither a method nor a field of the class: a callable
/// stored on the instance (`o.conv = int`) or added dynamically to its class
/// (`C.m = fn`), or AttributeError.
fn __zy_xattr_call_try(o: anytype, name: []const u8, args: anytype) __zy_RErr!ZyAny {
    const P = __ZyObjOf(@TypeOf(o));
    if (comptime @typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_mro") and @hasDecl(P, "__zy_pyname")) {
        const f = try __zy_obj_class_getattr_try(o, name);
        return __zy_dyn_call_try(f, args);
    }
    if (__ZyXattr.get(o, name)) |v| return __zy_dyn_call_try(v, args);
    __zy_no_attr_set(__zy_attr_owner(o), name);
    return error.ZyRaise;
}
fn __zy_xattr_call(o: anytype, name: []const u8, args: anytype) ZyAny {
    return __zy_xattr_call_try(o, name, args) catch __zy_unhandled();
}
/// `v`, kept as `o`'s own value of `name` (a `cached_property`'s first
/// read; `__zy_own_or` finds it after).
fn __zy_own_keep(o: anytype, name: []const u8, v: anytype) @TypeOf(v) {
    _ = __ZyXattr.set(o, name, ZyAny.from(v));
    return v;
}
fn __zy_xattr_set(o: anytype, name: []const u8, v: anytype) void {
    _ = __ZyXattr.set(o, name, ZyAny.from(v));
}

// ── Reflexión: atributos por nombre (codegen/reflect.zig) ─────────────
/// El struct de un objeto dado por puntero o por valor.
fn __ZyObjOf(comptime T: type) type {
    return if (@typeInfo(T) == .pointer) @typeInfo(T).pointer.child else T;
}
/// Los campos internos (`__zy_…`) no son atributos de Python.
fn __zy_attr_visible(comptime name: []const u8) bool {
    return !std.mem.startsWith(u8, name, "__zy");
}
/// `getattr(o, nombre)`: el valor del campo, o null si no lo tiene.
fn __zy_getattr_opt(o: anytype, name0: anytype) ?ZyAny {
    const name = __zy_attr_name(name0);
    const T = @TypeOf(o);
    // An object of a hierarchy (`__ZyPoly_*`): the one it holds.
    if (comptime @typeInfo(T) == .@"union" and @hasDecl(T, "__zy_poly")) switch (o) {
        inline else => |p| return __zy_getattr_opt(p, name),
    };
    // A function: its attributes, then its specials (the one store of
    // `f.x`, `getattr(f, "x")`, by any name that holds it).
    if (comptime __zy_is_fn(__ZyObjOf(T))) {
        const f = if (comptime @typeInfo(T) == .pointer) o.* else o;
        if (std.mem.eql(u8, name, "__closure__")) {
            if (comptime @hasDecl(__ZyObjOf(T), "__zy_fn_closure")) return f.__zy_fn_closure();
            return ZyAny.fromNone();
        }
        if (__zy_fattr_get_opt(f.__zy_fn_attrs(), name, f.__zy_fn_specials())) |v| return v;
        // `f.__get__(obj, cls)`: the function bound to `obj` (functools'
        // partialmethod), its descriptor's method bound to it.
        if (comptime @hasDecl(@This(), "__zy_bound_func")) if (std.mem.eql(u8, name, "__get__"))
            return @This().__zy_bound_func(ZyAny.from(f), @This().__zy_builtin_fn("function.__get__"));
        return null;
    }
    // Una excepción capturada: `args`, y `code`/`value` de la que los tiene.
    if (comptime T == __ZyExcVal) {
        if (std.mem.eql(u8, name, "args")) return o.args();
        // What every exception has (`BaseException`), the same as `e.__cause__`
        // written out: `getattr(e, "__cause__", None)` in the traceback module.
        if (std.mem.eql(u8, name, "__cause__")) return ZyAny.from(__zy_excval_cause(o));
        if (std.mem.eql(u8, name, "__context__")) return ZyAny.from(__zy_excval_context(o));
        if (std.mem.eql(u8, name, "__suppress_context__")) return ZyAny.from(__zy_excval_suppress(o));
        if (std.mem.eql(u8, name, "__traceback__")) return ZyAny.from(__zy_excval_traceback(o));
        if (std.mem.eql(u8, name, "_zy_tb")) return ZyAny.from(__zy_excval_tb_text(o));
        if (std.mem.eql(u8, name, "_zy_tb_fmt")) return ZyAny.from(__zy_excval_tb_fmt(o));
        if (std.mem.eql(u8, name, "__notes__")) if (__ZyExcNotes.map.get(o.uid)) |xs| return ZyAny.from(xs);
        if (o.xattrs) |h| if (@as(*ZyDict([]const u8, ZyAny), @ptrCast(@alignCast(h))).get(name)) |v| return v;
        if (std.mem.eql(u8, name, "tb_lineno")) return ZyAny.from(ZyInt.fromI64(__zy_tb_first_lineno(__zy_excval_tb_text(o))));
        if (std.mem.eql(u8, name, "tb_frame")) return __zy_tb_frame(__zy_excval_tb_text(o));
        if (std.mem.eql(u8, name, "tb_next")) return ZyAny.fromNone();
        if (std.mem.eql(u8, name, "code") and __zy_exc_isa(o.type_id, __ZY_SYSTEM_EXIT)) return __zy_exit_code_arg(o);
        if (std.mem.eql(u8, name, "value") and __zy_exc_isa(o.type_id, __ZY_STOP_ITERATION)) return __zy_excval_first(o);
        if (__zy_exc_isa(o.type_id, __ZY_OS_ERROR)) {
            if (std.mem.eql(u8, name, "errno")) return __zy_excval_oserr(o, 0);
            if (std.mem.eql(u8, name, "strerror")) return __zy_excval_oserr(o, 1);
            if (std.mem.eql(u8, name, "filename")) return __zy_excval_oserr(o, 2);
            if (std.mem.eql(u8, name, "filename2")) return __zy_excval_oserr(o, 3);
        }
        if (__zy_excval_unicode(o, name)) |v| return v;
        if (__zy_excval_subprocess(o, name)) |v| return v;
        // An object of an exception class of the program (`self.extra` of
        // its `__init__`): its own attributes.
        if (__zy_excval_obj(o)) |ob| return __zy_getattr_opt(ob, name);
        return null;
    }
    if (comptime T == ZyAny) {
        // A typed container by reference: as one of its kind (a method of
        // it bound to it, `deque.maxlen`).
        if (o == .obj) if (o.obj.vt.view != null) {
            const k = o.kind();
            if (k == .list and k.asList().is_deque and std.mem.eql(u8, name, "maxlen")) return ZyAny.from(k.asList().maxlenOpt());
            if (__zy_dyn_has_method(k, name)) return __zy_bound_of(o, name);
            return null;
        };
        // An object of a class of the program: its own dict, the view of
        // its attributes.
        // (One of a class made at run time has its dict: its table's
        // `getattr`, below.)
        if (o == .obj and o.obj.vt.program_class and o.obj.vt.rt == null and !o.obj.vt.no_dict and std.mem.eql(u8, name, "__dict__")) return __zy_objdict(o);
        // `x.__class__` of a built-in value (a bytes is an object of the
        // runtime too): its type (`type(x)`).
        if (std.mem.eql(u8, name, "__class__") and (o != .obj or !o.obj.vt.program_class)) return __zy_type_of_any(o);
        if (o == .obj) {
            if (o.obj.vt.program_class and o.obj.vt.rt == null) return o.obj.vt.getattr(o.obj.ptr, name);
            return o.obj.vt.getattr(o.obj.ptr, name) orelse __ZyXattr.get(o, name) orelse __zy_getattr_meth(o, name);
        }
        // `None.__new__`: its type's.
        if (o == .none and std.mem.startsWith(u8, name, "__") and std.mem.endsWith(u8, name, "__")) return __zy_getattr_opt(__zy_type_named("NoneType"), name);
        if (__zy_num_attr(o, name)) |v| return v;
        if (o == .list and o.asList().is_deque and std.mem.eql(u8, name, "maxlen")) return ZyAny.from(o.asList().maxlenOpt());
        // A method of a builtin value: bound to it.
        if (__zy_dyn_has_method(o, name)) return __zy_bound_of(o, name);
        return null;
    }
    // A class of the program held as its type (`getattr(C, n)`): as its
    // class object.
    if (comptime T == type) return __zy_getattr_opt(ZyAny.from(o), name);
    const P = __ZyObjOf(T);
    // A builtin value (a str, a list...): its methods, bound to it.
    if (comptime @typeInfo(P) != .@"struct" or !@hasDecl(P, "__zy_pyname")) {
        // A lambda closure boxed in ZyAny: expose `__closure__`.
        if (comptime @typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_fn_closure")) {
            if (std.mem.eql(u8, name, "__closure__")) return (if (comptime @typeInfo(T) == .pointer) o.* else o).__zy_fn_closure();
        }
        // A generator boxed in ZyAny: expose `gi_running`, `gi_suspended`, `gi_frame`.
        if (comptime @typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_gi")) {
            const g = if (comptime @typeInfo(T) == .pointer) o.* else o;
            if (std.mem.eql(u8, name, "gi_running")) return ZyAny.from(g.__zy_gi(0));
            if (std.mem.eql(u8, name, "gi_suspended")) return ZyAny.from(g.__zy_gi(1));
            if (comptime @hasDecl(P, "__zy_gi_frame")) if (std.mem.eql(u8, name, "gi_frame")) return g.__zy_gi_frame();
        }
        // An object of the runtime with a `__dict__` (a thread): its own.
        if (comptime @typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_has_dict")) return __ZyXattr.get(o, name);
        if (comptime __zy_isObjPtr(T)) return null;
        const d = ZyAny.from(o);
        if (std.mem.eql(u8, name, "__class__")) return __zy_type_of_any(d);
        if (__zy_num_attr(d, name)) |v| return v;
        if (d != .obj and __zy_dyn_has_method(d, name)) return __zy_bound_of(d, name);
        return null;
    }
    const s = if (comptime @typeInfo(T) == .pointer) o.* else o;
    // An exception class held as a value: its name.
    if (comptime P == __ZyExcClass) {
        if (std.mem.eql(u8, name, "__name__") or std.mem.eql(u8, name, "__qualname__")) return ZyAny.from(__zy_excclass_name(s));
        if (std.mem.eql(u8, name, "__module__")) return ZyAny.from(__zy_excclass_module(s));
    }
    if (comptime @hasDecl(P, "__zy_mro") and !@hasDecl(P, "__zy_no_dict") and @typeInfo(T) == .pointer) if (std.mem.eql(u8, name, "__dict__")) return __zy_objdict(o);
    // 1. Dynamically installed data descriptor in MRO beats instance attributes.
    const is_prog_cls = comptime (@hasDecl(P, "__zy_mro") and @hasDecl(P, "__zy_pyname"));
    const cv_opt: ?ZyAny = if (comptime is_prog_cls) __zy_vt_lookup(__zy_obj_vt(P), name) else null;
    if (comptime is_prog_cls) {
        if (cv_opt) |v| if (__zy_rt_descr(v, "__set__") or __zy_rt_descr(v, "__delete__")) {
            return __zy_rt_get(v, ZyAny.from(o), .{ .obj = __ZyObj.of(__zy_class_obj(P)) }) catch null;
        };
    }
    // (A field this object does not have, unset or deleted, is looked up
    // further, as Python does: in its class, `Misc._last_child_ids = None`
    // read on a widget that never set its own.)
    inline for (@typeInfo(P).@"struct".fields) |f| {
        if (comptime __zy_attr_visible(f.name) and __zy_field_boxable(f.type)) {
            if (std.mem.eql(u8, f.name, name) and !__zy_field_deleted(o, name)) return ZyAny.from(@field(s, f.name));
        }
    }
    // A static @property (by its getter), unless overridden/deleted in MRO ns.
    if (comptime @hasDecl(P, "__zy_getprop")) {
        if (!(comptime is_prog_cls) or !__zy_vt_has_ns_override(__zy_obj_vt(P), name)) {
            const op: *P = if (comptime @typeInfo(T) == .pointer) @constCast(o) else @constCast(&o);
            if (op.__zy_getprop(name)) |v| return v;
        }
    }
    if (__ZyXattr.get(o, name)) |v| return v;
    // What its class holds (a class variable, own or inherited; a
    // function, bound to the object by `__get__`, or custom descriptor).
    if (comptime is_prog_cls) {
        if (cv_opt) |v| return __zy_rt_get(v, ZyAny.from(o), .{ .obj = __ZyObj.of(__zy_class_obj(P)) }) catch null;
        if (!__zy_vt_has_ns_override(__zy_obj_vt(P), name)) {
            if (__zy_getattr_meth(ZyAny.from(o), name)) |v| return v;
        }
    } else {
        if (__zy_getattr_meth(ZyAny.from(o), name)) |v| return v;
    }
    if (comptime is_prog_cls) if (__zy_object_attr(P, ZyAny.from(o), name)) |v| return v;
    // Of a class built on a built-in type (`class S(str)`): what its type
    // has and the class does not (`s.encode`), on its value.
    if (comptime is_prog_cls) if (__zy_builtin_based_data(ZyAny.from(o))) |d| return __zy_getattr_opt(d, name);
    return null;
}
/// What an object of a class of the program has from its class's namespace
/// and from `object` (all that `dir()` lists): its class, `__module__`,
/// `__doc__`, `__firstlineno__`, `__static_attributes__`, `__weakref__`,
/// and `object`'s methods bound to it (`__new__` as is, a static method;
/// `__init_subclass__` and `__subclasshook__`, its class's).
fn __zy_object_attr(comptime P: type, obj: ZyAny, name: []const u8) ?ZyAny {
    const eq = std.mem.eql;
    if (eq(u8, name, "__class__")) return __zy_type_of_any(obj);
    if (eq(u8, name, "__module__")) return ZyAny.from(if (comptime @hasDecl(P, "__zy_module")) P.__zy_module else "__main__");
    if (comptime @hasDecl(P, "__zy_class_doc")) {
        if (eq(u8, name, "__doc__")) return if (P.__zy_class_doc) |d| ZyAny.from(d) else ZyAny.fromNone();
        if (eq(u8, name, "__firstlineno__")) return ZyAny.from(ZyInt.fromI64(P.__zy_firstlineno));
        if (eq(u8, name, "__static_attributes__")) {
            var t = ZyList(ZyAny).init();
            t.is_tuple = true;
            for (P.__zy_static_attrs) |n| t.append(ZyAny.from(n));
            return .{ .tuple = __zy_box_handle(t) };
        }
    }
    if (eq(u8, name, "__weakref__")) return if (comptime @hasDecl(P, "__zy_no_dict")) null else ZyAny.fromNone();
    if (!__zy_type_has("object", name) or eq(u8, name, "__doc__")) return null;
    const f = __zy_class_obj(P).__zy_getprop(name) orelse return null;
    if (eq(u8, name, "__new__") or eq(u8, name, "__init_subclass__") or eq(u8, name, "__subclasshook__")) return f;
    if (comptime !@hasDecl(@This(), "__zy_bound_func")) return f;
    return @This().__zy_bound_func(obj, f);
}
/// The data attributes of a number: `real` and `imag` of an int (a bool's
/// are ints) or a float, `numerator` and `denominator` of an int.
fn __zy_num_attr(o: ZyAny, name: []const u8) ?ZyAny {
    const eq = std.mem.eql;
    switch (o) {
        .int, .boolean => {
            const n = if (o == .boolean) ZyInt.fromI64(@intFromBool(o.boolean)) else o.asZyInt();
            if (eq(u8, name, "real") or eq(u8, name, "numerator")) return ZyAny.from(n);
            if (eq(u8, name, "imag")) return ZyAny.from(ZyInt.fromI64(0));
            if (eq(u8, name, "denominator")) return ZyAny.from(ZyInt.fromI64(1));
        },
        .float => {
            if (eq(u8, name, "real")) return o;
            if (eq(u8, name, "imag")) return ZyAny.from(@as(f64, 0.0));
        },
        else => {},
    }
    return null;
}
/// Un método del objeto como valor (un método ligado): solo si el programa
/// tiene la tabla de métodos por nombre (rt_dynmeth.zig).
fn __zy_getattr_meth(o: ZyAny, name: []const u8) ?ZyAny {
    if (comptime !@hasDecl(@This(), "__zy_meth_has")) return null;
    if (@This().__zy_meth_has(o, name)) return @This().__zy_bound_of(o, name);
    // A method of an open file (`f.readline`).
    if (o == .obj and o.obj.vt == __zy_obj_vt(__ZyFile) and __zy_file_has_method(name)) return @This().__zy_bound_of(o, name);
    // A method of an object of the runtime (`lock.acquire`).
    if (o == .obj and o.obj.vt.call != null and o.obj.vt.ns == null) for (o.obj.vt.meths) |m| if (std.mem.eql(u8, m, name)) return @This().__zy_bound_of(o, name);
    // A method of an iterator or a generator (`iter(xs).__next__`).
    if (o == .obj and o.obj.vt.step != null) {
        const ms = [_][]const u8{ "__next__", "__iter__", "send", "close", "throw" };
        for (ms) |m| if (std.mem.eql(u8, m, name)) return @This().__zy_bound_of(o, name);
    }
    return null;
}
/// `o.name` as Python looks it up: the object's attribute
/// (`__zy_getattr_opt`), else what the `__getattr__` of its class returns
/// for the name; what that raises (an AttributeError too) is the lookup's.
fn __zy_getattr_full_try(o: anytype, name: []const u8) __zy_RErr!?ZyAny {
    // An object that may be None (`getattr(root, "tk", root)`): the object's,
    // or None's (it has no such attribute).
    if (comptime @typeInfo(@TypeOf(o)) == .optional) return if (o) |x| __zy_getattr_full_try(x, name) else __zy_getattr_opt(ZyAny.fromNone(), name);
    // The frames of a raised object of an exception class of the program
    // (what the `traceback` module reads).
    if (std.mem.eql(u8, name, "_zy_tb") or std.mem.eql(u8, name, "_zy_tb_fmt")) {
        const d = __zy_attr_owner(o);
        if (d == .obj and d.obj.vt.exc_id != 0) if (__zy_obj_exc_tb(d.obj.ptr, name.len > 6)) |t| return ZyAny.from(t);
    }
    // A property whose getter may raise: what it raises goes up.
    if (comptime @TypeOf(o) == ZyAny) if (o == .obj) if (o.obj.vt.getprop_try) |gp| if (try gp(o.obj.ptr, name)) |v| return v;
    if (__zy_getattr_opt(o, name)) |v| return v;
    if (comptime !@hasDecl(@This(), "__zy_meth_call_kw")) return null;
    const d = __zy_attr_owner(o);
    if (d != .obj) return null;
    if (d.obj.vt.program_class and d.obj.vt.rt == null and !std.mem.eql(u8, name, "__getattr__") and __zy_vt_lookup(d.obj.vt, "__getattr__") != null) {
        return @This().__zy_meth_call_kw(d, "__getattr__", &.{ZyAny.from(name)}, ZyAny.fromNone());
    }
    for (d.obj.vt.meths) |m| if (std.mem.eql(u8, m, "__getattr__")) {
        return @This().__zy_meth_call_kw(d, "__getattr__", &.{ZyAny.from(name)}, ZyAny.fromNone());
    };
    return null;
}
/// The same, an AttributeError as no attribute (`hasattr`, `getattr` with
/// a default).
fn __zy_getattr_found(o: anytype, name: []const u8) ?ZyAny {
    return __zy_getattr_full_try(o, name) catch {
        if (__zy_exc_isa(__zy_exc.type_id, __ZY_ATTRIBUTE_ERROR)) return null;
        __zy_unhandled();
    };
}
/// `getattr(o, name, default)`.
fn __zy_getattr_or(o: anytype, name0: anytype, default: anytype) ZyAny {
    return __zy_getattr_found(o, __zy_attr_name(name0)) orelse ZyAny.from(default);
}
fn __zy_hasattr(o: anytype, name0: anytype) bool {
    const name = __zy_attr_name(name0);
    if (comptime @typeInfo(@TypeOf(o)) == .@"union" and @hasDecl(@TypeOf(o), "__zy_poly")) switch (o) {
        inline else => |p| return __zy_hasattr(p, name),
    };
    // A generator: what `dir()` of Python's generator lists.
    if (comptime @typeInfo(@TypeOf(o)) == .@"struct" and @hasDecl(@TypeOf(o), "__zy_gen_handle")) {
        for (__zy_builtin_dir.names("generator").?) |n| if (std.mem.eql(u8, n, name)) return true;
        return false;
    }
    if (__zy_getattr_found(o, name) != null) return true;
    // A value of no fixed type: the methods of what it holds.
    if (comptime @TypeOf(o) == ZyAny) return __zy_dyn_has_method(o, name);
    // A typed value (a list, a str, an open file...): the methods of its
    // type, as a dynamic value would have them.
    return __zy_dyn_has_method(ZyAny.from(o), name);
}
/// Whether the value has a method or property of that name: a class of the
/// program (its list), or one of the built-in types.
fn __zy_dyn_has_method(o0: ZyAny, name: []const u8) bool {
    const eq = std.mem.eql;
    const o = o0.kind();
    // For program classes and their instances, respect runtime deletion
    // tombstones and dynamic overrides in `vt.ns` so `hasattr` agrees 100%
    // with `getattr` and method calls.
    if (o == .obj) {
        const ob = o.obj;
        if (ob.vt.program_class and ob.vt.rt == null and __zy_vt_has_ns_override(ob.vt, name)) {
            return __zy_vt_lookup(ob.vt, name) != null;
        }
        if (ob.vt == __zy_obj_vt(__ZyClassObj)) {
            const co: *__ZyClassObj = @ptrCast(@alignCast(ob.ptr));
            if (co.vt) |cvt| if (__zy_vt_has_ns_override(cvt, name)) return __zy_vt_lookup(cvt, name) != null;
        }
    }
    const list: []const []const u8 = switch (o) {
        .str => &.{ "capitalize", "casefold", "center", "count", "encode", "endswith", "expandtabs", "find", "format", "format_map", "index", "isalnum", "isalpha", "isascii", "isdecimal", "isdigit", "isidentifier", "islower", "isnumeric", "isprintable", "isspace", "istitle", "isupper", "join", "ljust", "lower", "lstrip", "maketrans", "partition", "removeprefix", "removesuffix", "replace", "rfind", "rindex", "rjust", "rpartition", "rsplit", "rstrip", "split", "splitlines", "startswith", "strip", "swapcase", "title", "translate", "upper", "zfill", "__iter__", "__len__", "__contains__", "__getitem__" },
        .list => &.{ "append", "clear", "copy", "count", "extend", "index", "insert", "pop", "remove", "reverse", "sort", "__iter__", "__len__", "__contains__", "__getitem__", "__setitem__" },
        .tuple => &.{ "count", "index", "__iter__", "__len__", "__contains__", "__getitem__" },
        // (Those `__zy_dyn_builtin_method` calls on an int.)
        .int, .boolean => &.{ "bit_length", "bit_count", "to_bytes", "conjugate", "__index__", "__int__" },
        .dict => &.{ "clear", "copy", "fromkeys", "get", "items", "keys", "pop", "popitem", "setdefault", "update", "values", "__iter__", "__len__", "__contains__", "__getitem__", "__setitem__" },
        .set => &.{ "add", "clear", "copy", "difference", "difference_update", "discard", "intersection", "intersection_update", "isdisjoint", "issubset", "issuperset", "pop", "remove", "symmetric_difference", "symmetric_difference_update", "union", "update", "__iter__", "__len__", "__contains__" },
        .obj => |ob| blk: {
            if (ob.vt == __zy_obj_vt(ZyBytes)) break :blk &.{ "capitalize", "center", "count", "decode", "endswith", "expandtabs", "find", "fromhex", "hex", "index", "isalnum", "isalpha", "isascii", "isdigit", "islower", "isspace", "istitle", "isupper", "join", "ljust", "lower", "lstrip", "partition", "removeprefix", "removesuffix", "replace", "rfind", "rindex", "rjust", "rpartition", "rsplit", "rstrip", "split", "splitlines", "startswith", "strip", "swapcase", "title", "translate", "upper", "zfill", "__iter__", "__len__", "__contains__", "__getitem__" };
            break :blk ob.vt.meths;
        },
        else => &.{},
    };
    for (list) |m| if (eq(u8, m, name)) return true;
    if (o == .list and o.asList().is_deque) {
        for ([_][]const u8{ "appendleft", "extendleft", "popleft", "rotate" }) |m| if (eq(u8, m, name)) return true;
    }
    // A dict with a mode (`collections`): what its class adds to dict's.
    if (o == .dict) {
        const mode = o.asDict().hidx.mode;
        const extra: []const []const u8 = if (mode == __ZyDictMode.ordered)
            &.{"move_to_end"}
        else if (mode == __ZyDictMode.counter)
            &.{ "most_common", "elements", "subtract", "total", "__missing__" }
        else if (mode != 0)
            &.{ "default_factory", "__missing__" }
        else
            &.{};
        for (extra) |m| if (eq(u8, m, name)) return true;
    }
    return false;
}
/// El `AttributeError` de `getattr` sin valor por omisión.
/// `x.__doc__` of a value of a built-in type: its type's docstring, as
/// CPython 3.14 gives it (None's is None).
fn __zy_builtin_doc(type_name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, type_name, "int")) return "int([x]) -> integer\nint(x, base=10) -> integer\n\nConvert a number or string to an integer, or return 0 if no arguments\nare given.  If x is a number, return x.__int__().  For floating-point\nnumbers, this truncates towards zero.\n\nIf x is not a number or if base is given, then x must be a string,\nbytes, or bytearray instance representing an integer literal in the\ngiven base.  The literal can be preceded by '+' or '-' and be surrounded\nby whitespace.  The base defaults to 10.  Valid bases are 0 and 2-36.\nBase 0 means to interpret the base from the string as an integer\niteral.\n>>> int('0b100', base=0)\n4";
    if (std.mem.eql(u8, type_name, "float")) return "Convert a string or number to a floating-point number, if possible.";
    if (std.mem.eql(u8, type_name, "str")) return "str(object='') -> str\nstr(bytes_or_buffer[, encoding[, errors]]) -> str\n\nCreate a new string object from the given object. If encoding or\nerrors is specified, then the object must expose a data buffer\nthat will be decoded using the given encoding and error handler.\nOtherwise, returns the result of object.__str__() (if defined)\nor repr(object).\nencoding defaults to 'utf-8'.\nerrors defaults to 'strict'.";
    if (std.mem.eql(u8, type_name, "bool")) return "Returns True when the argument is true, False otherwise.\nThe builtins True and False are the only two instances of the class bool.\nThe class bool is a subclass of the class int, and cannot be subclassed.";
    if (std.mem.eql(u8, type_name, "list")) return "Built-in mutable sequence.\n\nIf no argument is given, the constructor creates a new empty list.\nThe argument must be an iterable if specified.";
    if (std.mem.eql(u8, type_name, "dict")) return "dict() -> new empty dictionary\ndict(mapping) -> new dictionary initialized from a mapping object's\n    (key, value) pairs\ndict(iterable) -> new dictionary initialized as if via:\n    d = {}\n    for k, v in iterable:\n        d[k] = v\ndict(**kwargs) -> new dictionary initialized with the name=value pairs\n    in the keyword argument list.  For example:  dict(one=1, two=2)";
    if (std.mem.eql(u8, type_name, "tuple")) return "Built-in immutable sequence.\n\nIf no argument is given, the constructor returns an empty tuple.\nIf iterable is specified the tuple is initialized from iterable's items.\n\nIf the argument is a tuple, the return value is the same object.";
    if (std.mem.eql(u8, type_name, "set")) return "Build an unordered collection of unique elements.";
    if (std.mem.eql(u8, type_name, "frozenset")) return "Build an immutable unordered collection of unique elements.";
    if (std.mem.eql(u8, type_name, "bytes")) return "bytes(iterable_of_ints) -> bytes\nbytes(string, encoding[, errors]) -> bytes\nbytes(bytes_or_buffer) -> immutable copy of bytes_or_buffer\nbytes(int) -> bytes object of size given by the parameter initialized with null bytes\nbytes() -> empty bytes object\n\nConstruct an immutable array of bytes from:\n  - an iterable yielding integers in range(256)\n  - a text string encoded using the specified encoding\n  - any object implementing the buffer API.\n  - an integer";
    if (std.mem.eql(u8, type_name, "bytearray")) return "bytearray(iterable_of_ints) -> bytearray\nbytearray(string, encoding[, errors]) -> bytearray\nbytearray(bytes_or_buffer) -> mutable copy of bytes_or_buffer\nbytearray(int) -> bytes array of size given by the parameter initialized with null bytes\nbytearray() -> empty bytes array\n\nConstruct a mutable bytearray object from:\n  - an iterable yielding integers in range(256)\n  - a text string encoded using the specified encoding\n  - a bytes or a buffer object\n  - any object implementing the buffer API.\n  - an integer";
    if (std.mem.eql(u8, type_name, "complex")) return "Create a complex number from a string or numbers.\n\nIf a string is given, parse it as a complex number.\nIf a single number is given, convert it to a complex number.\nIf the 'real' or 'imag' arguments are given, create a complex number\nwith the specified real and imaginary components.";
    if (std.mem.eql(u8, type_name, "range")) return "range(stop) -> range object\nrange(start, stop[, step]) -> range object\n\nReturn an object that produces a sequence of integers from start (inclusive)\nto stop (exclusive) by step.  range(i, j) produces i, i+1, i+2, ..., j-1.\nstart defaults to 0, and stop is omitted!  range(4) produces 0, 1, 2, 3.\nThese are exactly the valid indices for a list of 4 elements.\nWhen step is given, it specifies the increment (or decrement).";
    if (std.mem.eql(u8, type_name, "slice")) return "slice(stop)\nslice(start, stop[, step])\n\nCreate a slice object.\n\nThis is used for extended slicing (e.g. a[0:10:2]).";
    if (std.mem.eql(u8, type_name, "object")) return "The base class of the class hierarchy.\n\nWhen called, it accepts no arguments and returns a new featureless\ninstance that has no instance attributes and cannot be given any.\n";
    if (std.mem.eql(u8, type_name, "type")) return "type(object) -> the object's type\ntype(name, bases, dict, **kwds) -> a new type";
    return null;
}
fn __zy_getattr_try(o: anytype, name0: anytype) __zy_RErr!ZyAny {
    const name = __zy_attr_name(name0);
    // (A value of a built-in type: its type's docstring.)
    if (std.mem.eql(u8, name, "__doc__")) {
        const ow = __zy_attr_owner(o);
        if (ow == .none) return ZyAny.from("The type of the None singleton.");
        if (ow != .obj) if (__zy_builtin_doc(ow.pyType())) |d| return ZyAny.from(d);
    }
    // `C.__hash__` / `o.__hash__` of a class that defines `__eq__` and no
    // `__hash__` (along its MRO): None, as Python sets it in its namespace.
    if (std.mem.eql(u8, name, "__hash__")) {
        const ow = __zy_attr_owner(o);
        if (ow == .obj) {
            const vt: ?*const __ZyObjVT = if (ow.obj.vt == __zy_obj_vt(__ZyClassObj)) @as(*__ZyClassObj, @ptrCast(@alignCast(ow.obj.ptr))).vt else ow.obj.vt;
            if (vt) |v| if (v.unhashable) return ZyAny.fromNone();
        }
    }
    if (try __zy_getattr_full_try(o, name)) |v| return v;
    __zy_no_attr_set(__zy_attr_owner(o), name);
    return error.ZyRaise;
}
fn __zy_getattr(o: anytype, name0: anytype) ZyAny {
    const name = __zy_attr_name(name0);
    return __zy_getattr_try(o, name) catch __zy_unhandled();
}
/// El objeto como dinámico, solo para nombrar su tipo en el mensaje.
fn __zy_attr_owner(o: anytype) ZyAny {
    const T = @TypeOf(o);
    if (comptime T == ZyAny) return o;
    if (comptime __zy_isObjPtr(T)) return .{ .obj = __ZyObj.of(o) };
    return ZyAny.from(o);
}
/// `setattr(o, nombre, v)`: false si no hay tal campo o el valor no cabe.
fn __zy_setattr_ok(o: anytype, name: []const u8, v: anytype) bool {
    const T = @TypeOf(o);
    const V = @TypeOf(v);
    // An object that may be None (`n = self.root`): what it holds (None
    // has no attributes to set).
    if (comptime @typeInfo(T) == .optional) return if (o) |x| __zy_setattr_ok(x, name, v) else false;
    // A function: in its dict (none: a nested def nothing gave one to).
    if (comptime __zy_is_fn(__ZyObjOf(T))) {
        const d = __zy_fattrs(o) orelse return false;
        __zy_fattr_set(d, name, v);
        return true;
    }
    if (comptime T == ZyAny) {
        if (o == .obj) return o.obj.vt.setattr(o.obj.ptr, name, ZyAny.from(v)) or (!o.obj.vt.no_dict and __ZyXattr.set(o, name, ZyAny.from(v)));
        return false;
    }
    // A class of the program (`setattr(C, name, v)`): its namespace.
    if (comptime T == type) {
        if (comptime @typeInfo(o) == .@"struct" and @hasDecl(o, "__zy_pyname")) return __zy_class_setattr(__zy_class_obj(o), name, ZyAny.from(v));
        return false;
    }
    if (comptime @typeInfo(T) != .pointer) return false;
    const P = __ZyObjOf(T);
    if (comptime @typeInfo(P) != .@"struct" or !@hasDecl(P, "__zy_pyname"))
        return @typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_has_dict") and __ZyXattr.set(o, name, ZyAny.from(v));
    // An object that keeps what is set on it itself (a class made at run
    // time, in its namespace).
    if (comptime @hasDecl(P, "__zy_setprop")) if (o.__zy_setprop(name, ZyAny.from(v))) return true;
    inline for (@typeInfo(P).@"struct".fields) |f| {
        if (comptime __zy_attr_visible(f.name)) {
            if (std.mem.eql(u8, f.name, name)) {
                const F = f.type;
                const stored = st: {
                    if (comptime F == V) {
                        @field(o, f.name) = v;
                        break :st true;
                    } else if (comptime F == ZyAny) {
                        @field(o, f.name) = ZyAny.from(v);
                        break :st true;
                    } else if (comptime V == ZyAny) {
                        @field(o, f.name) = __zy_dyn_as(F, v);
                        break :st true;
                    } else if (comptime (F == f64 or F == f32) and V == ZyInt) {
                        @field(o, f.name) = @floatCast(v.toF64());
                        break :st true;
                    } else if (comptime (F == f64 or F == f32) and (V == comptime_float or V == comptime_int or V == f64 or V == f32 or V == i64)) {
                        @field(o, f.name) = if (comptime V == i64) @floatFromInt(v) else @floatCast(v);
                        break :st true;
                    } else if (comptime F == ZyInt and (V == i64 or V == comptime_int)) {
                        @field(o, f.name) = ZyInt.fromI64(v);
                        break :st true;
                    } else if (comptime F == bool and V == bool) {
                        @field(o, f.name) = v;
                        break :st true;
                    } else if (comptime @typeInfo(F) == .optional and (@typeInfo(F).optional.child == V or V == @TypeOf(null))) {
                        // (A field that may be None: the value, or None.)
                        @field(o, f.name) = v;
                        break :st true;
                    } else break :st false;
                };
                // Storing a field brings it back if `del` (or
                // `object.__new__`) left it unset.
                if (stored) __zy_field_undel(o, f.name);
                return stored;
            }
        }
    }
    // Un nombre que la clase no tiene: un atributo propio de este objeto
    // (none when its class and every base have `__slots__`: no `__dict__`).
    if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one and @typeInfo(@typeInfo(T).pointer.child) == .@"struct" and @hasDecl(@typeInfo(T).pointer.child, "__zy_no_dict")) {
        __zy_no_dict_set = true;
        return false;
    }
    return __ZyXattr.set(o, name, ZyAny.from(v));
}
/// Set when a store failed for want of a `__dict__` (`__slots__`): the
/// AttributeError says so, as CPython's.
var __zy_no_dict_set = false;
/// `setattr(o, name, v)`, `o.name = v` with `o` dynamic: the `__setattr__`
/// of its class when it has one (as Python's), else the raw store.
fn __zy_setattr_try(o: anytype, name0: anytype, v: anytype) __zy_RErr!void {
    const name = __zy_attr_name(name0);
    if (comptime @TypeOf(o) == ZyAny) if (o == .obj) for (o.obj.vt.meths) |m| if (std.mem.eql(u8, m, "__setattr__")) {
        _ = try __zy_dyn_callmethod_try(o, "__setattr__", .{ name, ZyAny.from(v) }, ZyAny.fromNone());
        return;
    };
    // A property of its class (a descriptor's `__set__`): its setter.
    if (try __zy_prop_by_name(o, name, ZyAny.from(v), true)) return;
    return __zy_rawsetattr_try(o, name, v);
}
fn __zy_setattr(o: anytype, name0: anytype, v: anytype) void {
    __zy_setattr_try(o, name0, v) catch __zy_unhandled();
}
/// `object.__setattr__(o, name, v)`: the store that skips the class's own
/// `__setattr__`, through its data descriptors and properties (their
/// setters), else into the object's own attributes.
fn __zy_rawsetattr_try(o: anytype, name0: anytype, v: anytype) __zy_RErr!void {
    const name = __zy_attr_name(name0);
    if (try __zy_prop_by_name(o, name, ZyAny.from(v), true)) return;
    return __zy_dictsetattr_try(o, name, v);
}
/// `obj.__dict__[k] = v` (desugar): the store into the object's own
/// attributes, past its class's `__setattr__`, descriptors and properties.
fn __zy_dictsetattr_try(o: anytype, name0: anytype, v: anytype) __zy_RErr!void {
    const name = __zy_attr_name(name0);
    if (__zy_setattr_ok(o, name, v)) return;
    __zy_no_attr_set(__zy_attr_owner(o), name);
    return error.ZyRaise;
}
fn __zy_rawsetattr(o: anytype, name0: anytype, v: anytype) void {
    __zy_rawsetattr_try(o, name0, v) catch __zy_unhandled();
}
fn __zy_dictsetattr(o: anytype, name0: anytype, v: anytype) void {
    __zy_dictsetattr_try(o, name0, v) catch __zy_unhandled();
}
/// `setattr`/`delattr` (`set`) by name of a property of the object's class
/// (a descriptor's): through its setter or deleter, which may raise (the
/// descriptor's `__set__` validating the value). False: no such property.
fn __zy_prop_by_name(o: anytype, name: []const u8, v: ZyAny, set: bool) __zy_RErr!bool {
    const T = @TypeOf(o);
    if (comptime T == ZyAny) {
        if (o != .obj) return false;
        if (o.obj.vt.program_class and o.obj.vt.rt == null and __zy_vt_has_ns_override(o.obj.vt, name)) {
            if (__zy_vt_lookup(o.obj.vt, name)) |d| {
                if (set and __zy_rt_descr(d, "__set__")) {
                    _ = try __zy_dyn_callmethod_try(d, "__set__", .{ o, v }, ZyAny.fromNone());
                    return true;
                }
                if (!set and __zy_rt_descr(d, "__delete__")) {
                    _ = try __zy_dyn_callmethod_try(d, "__delete__", .{o}, ZyAny.fromNone());
                    return true;
                }
            }
            return false;
        }
        if (set) return if (o.obj.vt.setprop) |f| f(o.obj.ptr, name, v) else false;
        return if (o.obj.vt.delprop) |f| f(o.obj.ptr, name) else false;
    }
    if (comptime @typeInfo(T) != .pointer) return false;
    const P = __ZyObjOf(T);
    if (comptime @typeInfo(P) != .@"struct") return false;
    if (comptime @hasDecl(P, "__zy_mro") and @hasDecl(P, "__zy_pyname")) {
        const vt = __zy_obj_vt(P);
        if (__zy_vt_has_ns_override(vt, name)) {
            if (__zy_vt_lookup(vt, name)) |d| {
                if (set and __zy_rt_descr(d, "__set__")) {
                    _ = try __zy_dyn_callmethod_try(d, "__set__", .{ ZyAny.from(o), v }, ZyAny.fromNone());
                    return true;
                }
                if (!set and __zy_rt_descr(d, "__delete__")) {
                    _ = try __zy_dyn_callmethod_try(d, "__delete__", .{ZyAny.from(o)}, ZyAny.fromNone());
                    return true;
                }
            }
            return false;
        }
    }
    if (set) return if (comptime @hasDecl(P, "__zy_setprop_try")) @constCast(o).__zy_setprop_try(name, v) else false;
    return if (comptime @hasDecl(P, "__zy_delprop_try")) @constCast(o).__zy_delprop_try(name) else false;
}
/// Whether class `P` keeps `name` in a `__slots__` entry (not in `__dict__`).
fn __zy_is_slot(comptime P: type, comptime name: []const u8) bool {
    if (comptime !@hasDecl(P, "__zy_slots")) return false;
    inline for (P.__zy_slots) |sn| if (comptime std.mem.eql(u8, sn, name)) return true;
    return false;
}
/// `dir(x)` of a value known only when the program runs (`dir(obj.__class__)`,
/// cmd's `get_names`): a class of the program or one of its objects, what
/// `object` has, what such a class has, its methods and class variables
/// along its MRO (and an object's attributes); a built-in value or type,
/// what CPython lists for it. Sorted.
/// The data type an enumeration is mixed with (`IntEnum`: "int"), if any.
fn __zy_enum_mixin(vt: *const __ZyObjVT) ?[]const u8 {
    for ([_][]const u8{ "int", "str", "float", "bytes" }) |ty| if (vt.isa(ty)) return ty;
    return null;
}
/// The type of `v.name` (`__zy_member_of`).
fn __ZyMemberT(comptime T: type, comptime name: []const u8) type {
    if (T == ZyAny) return ZyAny;
    if (comptime @typeInfo(T) == .optional) return __ZyMemberT(@typeInfo(T).optional.child, name);
    if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one and @hasField(@typeInfo(T).pointer.child, name)) return @FieldType(@typeInfo(T).pointer.child, name);
    if (comptime @typeInfo(T) == .@"struct" and @hasField(T, name)) return @FieldType(T, name);
    return ZyAny;
}
/// `v.name` of a value whose type is only known when compiling the body
/// that reads it (a lambda's `anytype` parameter): its field, or the
/// attribute by name (`getattr`) of a value of any type or of one without
/// such a field.
inline fn __zy_member_of(v: anytype, comptime name: []const u8) __ZyMemberT(@TypeOf(v), name) {
    const T = @TypeOf(v);
    if (comptime T == ZyAny) return __zy_getattr(v, name);
    if (comptime @typeInfo(T) == .optional) return __zy_member_of(v.?, name);
    if (comptime (@typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one and @hasField(@typeInfo(T).pointer.child, name)) or
        (@typeInfo(T) == .@"struct" and @hasField(T, name))) return @field(v, name);
    return __zy_getattr(ZyAny.from(v), name);
}
fn __zy_dir_any(x: ZyAny) ZyList([]const u8) {
    const S = struct {
        out: ZyList([]const u8),
        seen: std.StringHashMapUnmanaged(void) = .empty,
        fn add(s: *@This(), n: []const u8) void {
            if (std.mem.startsWith(u8, n, "__zy") or std.mem.startsWith(u8, n, "zy__")) return;
            const g = s.seen.getOrPut(std.heap.c_allocator, n) catch return;
            if (g.found_existing) return;
            s.out.append(n);
        }
        fn addAll(s: *@This(), ns: []const []const u8) void {
            for (ns) |n| s.add(n);
        }
        fn class(s: *@This(), vt: *const __ZyObjVT) void {
            s.addAll(__zy_builtin_dir.names("object").?);
            s.addAll(&.{ "__firstlineno__", "__module__", "__static_attributes__" });
            // (A class with `__slots__` has neither.)
            if (!vt.no_dict) s.addAll(&.{ "__dict__", "__weakref__" });
            s.addAll(vt.meths);
            s.addAll(vt.cvars);
            // What the program gives it and the classes after it in its MRO
            // when it runs (`C.z = v`: their namespaces).
            s.namespace(vt);
            for (vt.mro_vts) |b| s.namespace(b);
        }
        fn namespace(s: *@This(), vt: *const __ZyObjVT) void {
            const slot = vt.ns orelse return;
            const d = slot.* orelse return;
            for (d.items.items) |e| if (e.used and e.key == .str) s.add(e.key.str);
        }
    };
    var s = S{ .out = ZyList([]const u8).init() };
    if (x == .obj and x.obj.vt == __zy_obj_vt(__ZyClassObj)) {
        const co: *__ZyClassObj = @ptrCast(@alignCast(x.obj.ptr));
        // An enumeration (`EnumType.__dir__`): its type's dunders and its
        // members' names.
        if (co.vt) |vt| if (!co.builtin and vt.isa("Enum")) if (vt.classown) |own| if (own("_member_names_")) |mn| {
            s.addAll(&.{ "__class__", "__contains__", "__doc__", "__getitem__", "__init_subclass__", "__iter__", "__len__", "__members__", "__module__", "__name__", "__qualname__" });
            for (mn.iterSlice()) |m| if (m == .str) s.add(m.str);
            // (Mixed with a data type, `IntEnum`, `StrEnum`: whatever that
            // type has too.)
            if (__zy_enum_mixin(vt)) |ty| if (__zy_builtin_dir.names(ty)) |ns| s.addAll(ns);
            std.mem.sort([]const u8, s.out.items.items, {}, struct {
                fn lt(_: void, a: []const u8, b: []const u8) bool {
                    return std.mem.lessThan(u8, a, b);
                }
            }.lt);
            s.seen.deinit(std.heap.c_allocator);
            return s.out;
        };
        if (co.vt) |vt| if (!co.builtin) s.class(vt) else if (__zy_builtin_dir.names(co.__name__)) |ns| s.addAll(ns);
        if (co.vt == null) if (__zy_builtin_dir.names(co.__name__)) |ns| s.addAll(ns);
    } else if (x == .obj and x.obj.vt.program_class and x.obj.vt.isa("Enum") and x.obj.vt.classown != null) {
        // A member of an enumeration (`Enum.__dir__`): a few dunders, `name`
        // and `value`, the public methods of its class (not its members),
        // and what a mixed-in data type has.
        const vt = x.obj.vt;
        s.addAll(&.{ "__class__", "__doc__", "__eq__", "__hash__", "__module__", "name", "value" });
        const members: ?ZyAny = vt.classown.?("_member_names_");
        // (Mixed with a data type: `object.__dir__` of the member, its type's
        // names, the members and the enumeration's own attributes.)
        if (__zy_enum_mixin(vt)) |ty| {
            if (__zy_builtin_dir.names(ty)) |ns| s.addAll(ns);
            if (members) |mn| for (mn.iterSlice()) |e| if (e == .str) s.add(e.str);
            s.addAll(&.{ "_add_alias_", "_add_value_alias_", "_generate_next_value_", "_hashable_values_", "_member_map_", "_member_names_", "_member_type_", "_missing_", "_name_", "_new_member_", "_sort_order_", "_unhashable_values_", "_unhashable_values_map_", "_use_args_", "_value2member_map_", "_value_", "_value_repr_" });
        }
        for (vt.meths) |m| {
            if (m.len == 0 or m[0] == '_') continue;
            var is_member = false;
            if (members) |mn| for (mn.iterSlice()) |e| if (e == .str and std.mem.eql(u8, e.str, m)) {
                is_member = true;
            };
            if (!is_member) s.add(m);
        }
    } else if (x == .obj and x.obj.vt.program_class) {
        // Its class's `__dir__` (a module's: PEP 562's, or its names), as
        // `dir(o)` is `sorted(type(o).__dir__(o))`.
        for (x.obj.vt.meths) |m| if (std.mem.eql(u8, m, "__dir__")) {
            if (__zy_dyn_callmethod_try(x, "__dir__", .{}, __zy_kwdict(.{}))) |r| {
                for (r.iterSlice()) |e| if (e == .str) s.out.append(e.str);
                std.mem.sort([]const u8, s.out.items.items, {}, struct {
                    fn lt(_: void, a: []const u8, b: []const u8) bool {
                        return std.mem.lessThan(u8, a, b);
                    }
                }.lt);
                s.seen.deinit(std.heap.c_allocator);
                return s.out;
            } else |_| {}
            break;
        };
        s.class(x.obj.vt);
        const d = x.obj.vt.vars(x.obj.ptr);
        for (d.items.items) |e| if (e.used) s.add(e.key);
    } else if (__zy_builtin_dir.names(__zy_type_repr_name(__zy_dyn_typename(x)))) |ns| s.addAll(ns);
    std.mem.sort([]const u8, s.out.items.items, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);
    s.seen.deinit(std.heap.c_allocator);
    return s.out;
}
/// `vars(o)` / `o.__dict__`: los atributos, en orden de declaración.
/// `obj.__dict__` / `vars(obj)` of an object: its attributes as a dict that
/// is the object's (a view, `__ZyViewOps`): reading it reads the object,
/// writing it sets or deletes the object's attributes. (Of a class made at
/// run time, its dict itself.)
fn __zy_objdict(o: anytype) ZyAny {
    const T = @TypeOf(o);
    if (comptime T != ZyAny) return __zy_objdict(ZyAny.from(o));
    if (o == .obj and o.obj.vt.rt != null) return __zy_getattr(o, "__dict__");
    const H = struct { o: ZyAny };
    const p = __zy_pool_create(H);
    p.* = .{ .o = o };
    return .{ .obj = .{ .ptr = p, .vt = __zy_objdict_vt(ZyAny) } };
}
fn __zy_objdict_vt(comptime T: type) *const __ZyObjVT {
    const F = struct {
        const H = struct { o: T };
        fn hdr(p: *anyopaque) *H {
            return @ptrCast(@alignCast(p));
        }
        fn attrs(p: *anyopaque) ZyDict([]const u8, ZyAny) {
            return __zy_vars(hdr(p).o);
        }
        fn snapshot(p: *anyopaque) ZyAny {
            var d = ZyDict(ZyAny, ZyAny).init();
            const a = attrs(p);
            for (a.items.items) |e| if (e.used) d.put(ZyAny.from(e.key), e.value);
            return .{ .dict = __zy_box_handle(d) };
        }
        fn name(k: ZyAny) __zy_RErr![]const u8 {
            if (k != .str) return __zy_raise(__ZY_TYPE_ERROR, "attribute name must be string");
            return k.str;
        }
        /// The object's attributes made those of `d`.
        fn writeback(p: *anyopaque, d: ZyAny) __zy_RErr!void {
            const now = attrs(p);
            // (Its own attributes: no `__setattr__`, no descriptor, as
            // `obj.__dict__[k] = v` is in Python.)
            for (now.items.items) |e| if (e.used and !d.asDict().contains(ZyAny.from(e.key))) try __zy_delattr_own(hdr(p).o, e.key);
            for (d.asDict().items.items) |e| if (e.used) try __zy_dictsetattr_try(hdr(p).o, try name(e.key), e.value);
        }
        fn storage(p: *anyopaque) usize {
            const o = hdr(p).o;
            if (comptime T == ZyAny) return if (o == .obj) @intFromPtr(o.obj.ptr) else @intFromPtr(p);
            if (comptime @typeInfo(T) == .pointer) return @intFromPtr(o);
            return @intFromPtr(p);
        }
        fn shell(p: *anyopaque) ZyAny {
            _ = p;
            return .{ .dict = __zy_box_handle(ZyDict(ZyAny, ZyAny).init()) };
        }
        fn str(p: *anyopaque, w: *__ZyBuf) void {
            snapshot(p).print(w);
        }
        fn eq(a: *anyopaque, b: *anyopaque) bool {
            return ZyAny.eql(snapshot(a), snapshot(b));
        }
        fn getattr(p: *anyopaque, n: []const u8) ?ZyAny {
            _ = p;
            _ = n;
            return null;
        }
        fn setattr(p: *anyopaque, n: []const u8, v: ZyAny) bool {
            _ = p;
            _ = n;
            _ = v;
            return false;
        }
        fn vars(p: *anyopaque) ZyDict([]const u8, ZyAny) {
            _ = p;
            return ZyDict([]const u8, ZyAny).init();
        }
        /// The methods that only read it: nothing to put back.
        fn readsOnly(n: []const u8) bool {
            for ([_][]const u8{ "get", "copy", "keys", "values", "items", "__len__", "__contains__", "__getitem__", "__iter__", "__repr__", "__str__" }) |m| {
                if (std.mem.eql(u8, m, n)) return true;
            }
            return false;
        }
        fn call(p: *anyopaque, n: []const u8, args: ZyAny, kw: ZyAny) __zy_RErr!ZyAny {
            const xs = args.iterSlice();
            const no_kw = kw != .dict or kw.asDict().len() == 0;
            const s = snapshot(p);
            const r = (if (no_kw) __zy_any_own_method(s, n, xs) else null) orelse
                try __zy_dyn_callmethod_star_try(s, n, .{}, args, if (kw == .dict) kw else ZyAny.from(ZyDict(ZyAny, ZyAny).init()), null);
            if (!readsOnly(n)) try writeback(p, s);
            return r;
        }
        fn binop(a: ZyAny, b: ZyAny, op: u8) __zy_RErr!?ZyAny {
            const sa = a.unview();
            const sb = b.unview();
            switch (op) {
                'c' => return ZyAny.from(sa.contains(sb)),
                'e' => return ZyAny.from(ZyAny.eql(sa, sb)),
                'n' => return ZyAny.from(!ZyAny.eql(sa, sb)),
                inline '|' => |c| return try sa.arithImpl(sb, c),
                else => return null,
            }
        }
        fn len(p: *anyopaque) __zy_RErr!i64 {
            return @intCast(attrs(p).len());
        }
        fn getitem(p: *anyopaque, k: ZyAny) __zy_RErr!ZyAny {
            return __zy_any_getitem_try(snapshot(p), k);
        }
        fn setitem(p: *anyopaque, k: ZyAny, v: ZyAny) __zy_RErr!void {
            try __zy_setattr_try(hdr(p).o, try name(k), v);
        }
        fn delitem(p: *anyopaque, k: ZyAny) __zy_RErr!void {
            const n = try name(k);
            if (!attrs(p).contains(n)) return __zy_key_raise(k);
            try __zy_delattr(hdr(p).o, n);
        }
        fn iter(p: *anyopaque) []const ZyAny {
            return snapshot(p).iterSlice();
        }
        fn truth(p: *anyopaque) __zy_RErr!bool {
            return attrs(p).len() != 0;
        }
        const ops = __ZyViewOps{ .snapshot = snapshot, .writeback = writeback, .storage = storage, .shell = shell };
        const vt = __ZyObjVT{
            .typename = "<class 'dict'>",
            .mro = &[_][]const u8{ "dict", "object" },
            .str = str,
            .repr = str,
            .eq = eq,
            .getattr = getattr,
            .setattr = setattr,
            .vars = vars,
            .call = call,
            .binop = binop,
            .len = len,
            .getitem = getitem,
            .setitem = setitem,
            .delitem = delitem,
            .iter = iter,
            .truth = truth,
            .view = &ops,
            .unhashable = true,
            .own_id = true,
        };
    };
    return &F.vt;
}
noinline fn __zy_vars_put(d: *ZyDict([]const u8, ZyAny), name: []const u8, val: ZyAny) void {
    d.put(name, val);
}
fn __zy_vars(o: anytype) ZyDict([]const u8, ZyAny) {
    const T = @TypeOf(o);
    var d = ZyDict([]const u8, ZyAny).init();
    if (comptime T == ZyAny) {
        if (o == .obj) return o.obj.vt.vars(o.obj.ptr);
        return d;
    }
    const P = __ZyObjOf(T);
    if (comptime @typeInfo(P) != .@"struct" or !@hasDecl(P, "__zy_pyname")) {
        // An object of the runtime with a `__dict__` (a thread): its own.
        if (comptime @typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_has_dict")) {
            if (__ZyXattr.keyOf(o)) |k| __ZyXattr.copyVarsKey(&d, k, false);
        }
        return d;
    }
    const s = if (comptime @typeInfo(T) == .pointer) o.* else o;
    inline for (@typeInfo(P).@"struct".fields) |f| {
        // (An iterator or other runtime state held in a field is left out.)
        if (comptime __zy_attr_visible(f.name) and __zy_field_boxable(f.type) and !__zy_is_slot(P, f.name)) {
            if (!__zy_field_deleted(o, f.name)) __zy_vars_put(&d, f.name, ZyAny.from(@field(s, f.name)));
        }
    }
    // Y los atributos propios del objeto, detrás (como en Python: en el
    // orden en que se crearon).
    if (__ZyXattr.keyOf(o)) |k| __ZyXattr.copyVarsKey(&d, k, true);
    return d;
}
/// `globals()` / `locals()`: el generador pasa los nombres y los valores.
/// Una función o clase del módulo dentro de `globals()`: solo sabe su nombre.
const __ZyNameRef = struct {
    name: []const u8,
    kind: u8,
    const __zy_pytype = "function";
};
fn __zy_namedict(pairs: anytype) ZyDict([]const u8, ZyAny) {
    var d = ZyDict([]const u8, ZyAny).init();
    inline for (pairs) |pr| d.put(pr[0], ZyAny.from(pr[1]));
    return d;
}
/// Deja el `AttributeError` en curso (quien llama decide si se captura).
fn __zy_no_attr_set(v: ZyAny, name: []const u8) void {
    const tn = __zy_dyn_typename(v);
    // `<class 'x'>` → `x`, y de una clase del programa, sin `__main__.`.
    var base = if (tn.len > 10) tn[8 .. tn.len - 2] else tn;
    if (std.mem.startsWith(u8, base, "__main__.")) base = base[9..];
    var buf: [160]u8 = undefined;
    const nd = __zy_no_dict_set;
    __zy_no_dict_set = false;
    const m = std.fmt.bufPrint(&buf, "'{s}' object has no attribute '{s}'{s}", .{ base, name, if (nd) " and no __dict__ for setting new attributes" else "" }) catch "object has no attribute";
    const line: u32 = if (__zy_depth > 0 and __zy_depth <= __zy_frames.len) __zy_frames[__zy_depth - 1].line else 0;
    __zy_set_exc(__ZY_ATTRIBUTE_ERROR, __zy_str_alloc().dupe(u8, m) catch m, __zy_src_path, line);
}
fn __zy_dyn_typename(v0: anytype) []const u8 {
    // An optional dynamic value: None, or the value it holds.
    const v1: ZyAny = if (comptime @typeInfo(@TypeOf(v0)) == .optional) (v0 orelse ZyAny.fromNone()) else v0;
    // (A typed container by reference: as one of its kind.)
    const v = v1.kind();
    return switch (v) {
        .none => "<class 'NoneType'>",
        .int => "<class 'int'>",
        .float => "<class 'float'>",
        .boolean => "<class 'bool'>",
        .str => "<class 'str'>",
        .list => if (v.asList().is_deque) "<class 'collections.deque'>" else "<class 'list'>",
        .dict => switch (v.asDict().hidx.mode) {
            0 => "<class 'dict'>",
            __ZyDictMode.counter => "<class 'collections.Counter'>",
            __ZyDictMode.ordered => "<class 'collections.OrderedDict'>",
            else => "<class 'collections.defaultdict'>",
        },
        .set => "<class 'set'>",
        .tuple => "<class 'tuple'>",
        // An exception held as a value: the class of its exception.
        .obj => |o| if (o.vt == __zy_obj_vt(__ZyExcVal))
            (__ZyExcClass{ .id = @as(*__ZyExcVal, @ptrCast(@alignCast(o.ptr))).type_id }).__zy_repr_m()
        else if (comptime @hasDecl(@This(), "__ZyDescrWrap")) (if (o.vt == __zy_obj_vt(@This().__ZyDescrWrap) and @as(*@This().__ZyDescrWrap, @ptrCast(@alignCast(o.ptr))).__zy_kind == .class)
            // (A classmethod object, as staticmethod's type names it otherwise.)
            "<class 'classmethod'>"
        else if (comptime @hasDecl(@This(), "ZyFn")) (if (o.vt == __zy_obj_vt(@This().ZyFn))
            (if (@as(*@This().ZyFn, @ptrCast(@alignCast(o.ptr))).__zy_fn_builtin()) "<class 'builtin_function_or_method'>" else "<class 'function'>")
        else
            o.vt.typename) else o.vt.typename) else if (comptime @hasDecl(@This(), "ZyFn")) (if (o.vt == __zy_obj_vt(@This().ZyFn))
            // A function value: a built-in one (`ZyFn.__zy_fn_builtin`) or not.
            (if (@as(*@This().ZyFn, @ptrCast(@alignCast(o.ptr))).__zy_fn_builtin()) "<class 'builtin_function_or_method'>" else "<class 'function'>")
        else
            o.vt.typename) else o.vt.typename,
    };
}

/// While set, what goes to stderr goes here instead (`__zy_excval_tb_fmt`
/// renders a traceback as text).
threadlocal var __zy_stderr_capture: ?*std.ArrayList(u8) = null;
fn __zy_write_stderr(bytes: []const u8) void {
    if (__zy_stderr_capture) |c| return c.appendSlice(std.heap.c_allocator, bytes) catch {};
    if (comptime __zy_has_stream_redirect) if (__zy_stream_redirect[2]) |r| return __zy_stream_write(r, bytes);
    __zy_write_fd(2, bytes);
}

// Print a Python-like traceback and abort. Used when an exception reaches
// the top level uncaught.
// Call stack for tracebacks. Only functions that can raise (or that divide,
// which may raise ZeroDivisionError) push a frame, so ordinary code pays
// nothing. The current line of a frame is updated before each call that
// can propagate.
/// `file`: el de un módulo importado (vacío: el programa).
const __ZyFrame = struct { name: []const u8, line: u32 = 0, file: []const u8 = "" };
// Una pila de marcos por hilo: cada hilo tiene su traza.
threadlocal var __zy_frames: [64]__ZyFrame = undefined;
threadlocal var __zy_depth: usize = 0;
/// Pushes the frame and gives where its line is kept: the function writes
/// each line there (`ln.* = 7`, one store), not through `__zy_at`. Past the
/// last frame the line goes nowhere.
inline fn __zy_push(name: []const u8) *u32 {
    return __zy_push_f(name, "");
}
/// El marco de una función de un módulo importado: su fichero.
inline fn __zy_push_f(name: []const u8, file: []const u8) *u32 {
    const d = __zy_depth;
    __zy_depth += 1;
    if (d < __zy_frames.len) {
        __zy_frames[d] = .{ .name = name, .file = file };
        return &__zy_frames[d].line;
    }
    return &__zy_line_sink;
}
threadlocal var __zy_line_sink: u32 = 0;
inline fn __zy_pop() void {
    if (__zy_depth > 0) __zy_depth -= 1;
}
/// `_zyframe` (stdlib/_ext/sys.py `_getframe`): the frames of the stack by
/// level, 0 the innermost. A function an exception can travel through
/// keeps a frame, so the callers of one that can raise (`sys._getframe`
/// itself, `warnings.warn`) all have theirs; each holds the line of the
/// call it is in.
fn __zy__zyframe_count() ZyInt {
    return ZyInt.fromI64(@intCast(@min(__zy_depth, __zy_frames.len)));
}
fn __zy_frame_at(level: i64) ?*const __ZyFrame {
    const n: i64 = @intCast(@min(__zy_depth, __zy_frames.len));
    const i = n - 1 - level;
    if (level < 0 or i < 0) return null;
    return &__zy_frames[@intCast(i)];
}
fn __zy__zyframe_name(level: i64) []const u8 {
    return if (__zy_frame_at(level)) |f| f.name else "";
}
fn __zy__zyframe_file(level: i64) []const u8 {
    const f = __zy_frame_at(level) orelse return "";
    return if (f.file.len > 0) f.file else __zy_src_path;
}
fn __zy__zyframe_line(level: i64) ZyInt {
    return ZyInt.fromI64(if (__zy_frame_at(level)) |f| f.line else 0);
}
fn __zy__zyframe_module(level: i64) []const u8 {
    const f = __zy_frame_at(level) orelse return __zy_main_module;
    if (f.file.len > 0) for (__zy_file_modules) |e| if (std.mem.eql(u8, e[0], f.file)) return e[1];
    return __zy_main_module;
}
inline fn __zy_at(line: u32) void {
    // (One comparison: a depth of 0 wraps around past the end.)
    const d = __zy_depth -% 1;
    if (d < __zy_frames.len) __zy_frames[d].line = line;
}
// ---- Debugger hook (`zy dap`, codegen `debug_hooks`) ----
// Each statement of a program built for the debugger calls
// `__zy_dbg_line(line, .{ .{ "name", value }, ... })`. Connects over TCP
// loopback (`ZY_DBG_PORT`, portable across Linux/macOS/Windows) or falls back
// to `ZY_DBG_IN`/`ZY_DBG_OUT` FIFOs. Writes `S`, frames (`F name\tfile\tline`),
// variables (`V name\trepr`), `E`, and reads commands: `b file\tline`, `B`,
// then `c` (continue), `s` (step in), `n` (step over), or `o` (step out).
const __zy_c_fopen2 = @extern(*const fn ([*:0]const u8, [*:0]const u8) callconv(.c) ?*anyopaque, .{ .name = "fopen" });
const __zy_c_fgets = @extern(*const fn ([*]u8, c_int, ?*anyopaque) callconv(.c) ?[*]u8, .{ .name = "fgets" });
const __zy_c_fputs = @extern(*const fn ([*:0]const u8, ?*anyopaque) callconv(.c) c_int, .{ .name = "fputs" });
const __zy_c_fflush2 = @extern(*const fn (?*anyopaque) callconv(.c) c_int, .{ .name = "fflush" });
const __zy_c_getenv = @extern(*const fn ([*:0]const u8) callconv(.c) ?[*:0]const u8, .{ .name = "getenv" });
var __zy_dbg_ready: bool = false;
var __zy_dbg_sock: c_int = -1;
var __zy_dbg_rbuf: [4096]u8 = undefined;
var __zy_dbg_rpos: usize = 0;
var __zy_dbg_rlen: usize = 0;
var __zy_dbg_in: ?*anyopaque = null;
var __zy_dbg_out: ?*anyopaque = null;
var __zy_dbg_mode: u8 = 'c';
var __zy_dbg_from: usize = 0;
var __zy_dbg_breaks: [256]struct { file: []const u8, line: u32 } = undefined;
var __zy_dbg_nbreaks: usize = 0;
fn __zy_dbg_put(text: []const u8) void {
    if (__zy_dbg_sock >= 0) {
        var sent: usize = 0;
        while (sent < text.len) {
            const n = __zy_c_send(__zy_dbg_sock, text.ptr + sent, text.len - sent, 0);
            if (n <= 0) break;
            sent += @intCast(n);
        }
        return;
    }
    const z = __zy_str_alloc().dupeZ(u8, text) catch return;
    _ = __zy_c_fputs(z.ptr, __zy_dbg_out);
}
fn __zy_dbg_read_line(out: *[4096]u8) ?[]const u8 {
    if (__zy_dbg_sock >= 0) {
        var len: usize = 0;
        while (len + 1 < out.len) {
            if (__zy_dbg_rpos >= __zy_dbg_rlen) {
                const n = __zy_c_recv(__zy_dbg_sock, &__zy_dbg_rbuf, __zy_dbg_rbuf.len, 0);
                if (n <= 0) {
                    if (len == 0) return null;
                    break;
                }
                __zy_dbg_rpos = 0;
                __zy_dbg_rlen = @intCast(n);
            }
            const ch = __zy_dbg_rbuf[__zy_dbg_rpos];
            __zy_dbg_rpos += 1;
            if (ch == '\n') break;
            if (ch != '\r') {
                out[len] = ch;
                len += 1;
            }
        }
        return out[0..len];
    }
    _ = __zy_c_fgets(out, out.len, __zy_dbg_in) orelse return null;
    return std.mem.trimEnd(u8, std.mem.sliceTo(out, 0), "\r\n");
}
/// Commands until one that runs (`c`, `s`, `n`, `o`).
fn __zy_dbg_commands() void {
    var buf: [4096]u8 = undefined;
    while (true) {
        const line = __zy_dbg_read_line(&buf) orelse {
            __zy_dbg_mode = 'c';
            __zy_dbg_in = null;
            if (__zy_dbg_sock >= 0) {
                _ = __zy_c_sock_close(__zy_dbg_sock);
                __zy_dbg_sock = -1;
            }
            return;
        };
        if (line.len == 0) continue;
        switch (line[0]) {
            'b' => if (std.mem.indexOfScalar(u8, line, '\t')) |t| {
                if (__zy_dbg_nbreaks < __zy_dbg_breaks.len) {
                    __zy_dbg_breaks[__zy_dbg_nbreaks] = .{ .file = __zy_str_alloc().dupe(u8, line[2..t]) catch "", .line = std.fmt.parseInt(u32, line[t + 1 ..], 10) catch 0 };
                    __zy_dbg_nbreaks += 1;
                }
            },
            'B' => __zy_dbg_nbreaks = 0,
            'c', 's', 'n', 'o' => {
                __zy_dbg_mode = line[0];
                __zy_dbg_from = __zy_depth;
                return;
            },
            else => {},
        }
    }
}
fn __zy_dbg_init() void {
    __zy_dbg_ready = true;
    if (__zy_c_getenv("ZY_DBG_PORT")) |port_z| {
        const port_s = std.mem.sliceTo(port_z, 0);
        const port = std.fmt.parseInt(i64, port_s, 10) catch 0;
        if (port > 0 and port <= 65535) {
            const fd = __zy_c_socket(2, 1, 0);
            if (fd >= 0) {
                const sa = __zy_sock_addr(.{ "127.0.0.1", port });
                if (__zy_c_connect(fd, &sa, @sizeOf(__ZySockAddrIn)) == 0) {
                    __zy_dbg_sock = fd;
                    __zy_dbg_commands();
                    return;
                }
                _ = __zy_c_sock_close(fd);
            }
        }
    }
    const in_p = __zy_c_getenv("ZY_DBG_IN") orelse return;
    const out_p = __zy_c_getenv("ZY_DBG_OUT") orelse return;
    __zy_dbg_out = __zy_c_fopen2(out_p, "w") orelse return;
    __zy_dbg_in = __zy_c_fopen2(in_p, "r") orelse return;
    __zy_dbg_commands();
}
fn __zy_dbg_file() []const u8 {
    if (__zy_depth > 0 and __zy_depth <= __zy_frames.len and __zy_frames[__zy_depth - 1].file.len > 0) return __zy_frames[__zy_depth - 1].file;
    return __zy_src_path;
}
fn __zy_dbg_line(line: u32, vars: anytype) void {
    if (!__zy_dbg_ready) __zy_dbg_init();
    if (__zy_dbg_sock < 0 and __zy_dbg_in == null) return;
    const d = __zy_depth;
    var stop = switch (__zy_dbg_mode) {
        's' => true,
        'n' => d <= __zy_dbg_from,
        'o' => d < __zy_dbg_from,
        else => false,
    };
    if (!stop) {
        const f = __zy_dbg_file();
        for (__zy_dbg_breaks[0..__zy_dbg_nbreaks]) |b| {
            if (b.line == line and (std.mem.eql(u8, b.file, f) or std.mem.endsWith(u8, f, b.file) or std.mem.endsWith(u8, b.file, f))) {
                stop = true;
                break;
            }
        }
    }
    if (!stop) return;
    if (d > 0 and d <= __zy_frames.len) __zy_frames[d - 1].line = line;
    __zy_dbg_put(std.fmt.allocPrint(__zy_str_alloc(), "S {d} {d}\n", .{ line, d }) catch return);
    var k = @min(d, __zy_frames.len);
    while (k > 0) : (k -= 1) {
        const fr = __zy_frames[k - 1];
        const ff = if (fr.file.len > 0) fr.file else __zy_src_path;
        __zy_dbg_put(std.fmt.allocPrint(__zy_str_alloc(), "F {s}\t{s}\t{d}\n", .{ fr.name, ff, fr.line }) catch return);
    }
    inline for (vars) |v| {
        __zy_dbg_put(std.fmt.allocPrint(__zy_str_alloc(), "V {s}\t{s}\n", .{ v[0], __zy_repr(v[1]) }) catch return);
    }
    __zy_dbg_put("E\n");
    if (__zy_dbg_out != null) _ = __zy_c_fflush2(__zy_dbg_out);
    __zy_dbg_commands();
}
/// `breakpoint()`: under the debugger (`zy dap`), stop at the next
/// statement; otherwise nothing (there is no interactive debugger in a
/// compiled program).
fn __zy_breakpoint() void {
    if (!__zy_dbg_ready) __zy_dbg_init();
    if (__zy_dbg_sock >= 0 or __zy_dbg_in != null) __zy_dbg_mode = 's';
}
fn __zy_print_frame(file: []const u8, line: u32, name: []const u8) void {
    __zy_print_frame_sp(file, line, name, null);
}
/// The same, with what raised in it underlined: `callee`, the function
/// called into the next frame (empty in the innermost: the operation that
/// failed, by `type_id`).
fn __zy_print_frame_sp(file: []const u8, line: u32, name: []const u8, under: ?struct { callee: []const u8, type_id: u32 }) void {
    var buf: [1024]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "  File \"{s}\", line {d}, in {s}", .{ file, line, name }) catch return;
    __zy_write_frame_line(text);
    if (__zy_src_stmt(file, line)) |src| {
        const sp = if (under) |u| (if (u.callee.len > 0) __zy_caret_call(src, u.callee) else __zy_caret_last(src, line, u.type_id)) else null;
        __zy_write_src(src, sp);
    }
}
/// The statement starting at `line`, whole when written over several
/// lines (brackets still open, a `\` at the end), as CPython shows it: a
/// slice of the source from the first line's text (no indentation) to the
/// end of the last.
fn __zy_src_stmt(file: []const u8, line: u32) ?[]const u8 {
    const first = __zy_src_line(file, line) orelse return null;
    const text = __zy_src_text orelse return first;
    const base = @intFromPtr(text.ptr);
    var pos = @intFromPtr(first.ptr) - base;
    var end = pos + first.len;
    var depth: i32 = 0;
    var q: u8 = 0;
    var triple = false;
    var n: u32 = 0;
    while (n < 64) : (n += 1) {
        const nl = std.mem.indexOfScalarPos(u8, text, pos, '\n') orelse text.len;
        const l = std.mem.trimEnd(u8, text[pos..nl], " \t\r");
        if (std.mem.trim(u8, l, " \t").len > 0) end = pos + l.len;
        var cont = false;
        var j: usize = 0;
        while (j < l.len) : (j += 1) {
            const c = l[j];
            if (q != 0) {
                if (c == '\\') {
                    if (j + 1 == l.len) cont = true;
                    j += 1;
                } else if (c == q) {
                    if (!triple) {
                        q = 0;
                    } else if (j + 2 < l.len and l[j + 1] == q and l[j + 2] == q) {
                        q = 0;
                        triple = false;
                        j += 2;
                    }
                }
                continue;
            }
            switch (c) {
                '#' => break,
                '"', '\'' => {
                    q = c;
                    if (j + 2 < l.len and l[j + 1] == c and l[j + 2] == c) {
                        triple = true;
                        j += 2;
                    }
                },
                '(', '[', '{' => depth += 1,
                ')', ']', '}' => depth -= 1,
                '\\' => if (j + 1 == l.len) {
                    cont = true;
                },
                else => {},
            }
        }
        // (A one-quote string ends with its line unless continued.)
        if (q != 0 and !triple and !cont) q = 0;
        if ((depth <= 0 and q == 0 and !cont) or nl >= text.len) break;
        pos = nl + 1;
    }
    return text[@intFromPtr(first.ptr) - base .. end];
}
/// Writes a statement of `__zy_src_stmt` as a traceback shows it: each
/// line under the first indented past it as in the source, and under each
/// its part of `sp` (from its first character), as CPython draws them.
fn __zy_write_src(stmt: []const u8, sp: ?__ZyCaretSpan) void {
    const ind = __zy_src_indent(stmt);
    var ls: usize = 0;
    var first = true;
    while (true) {
        const le = std.mem.indexOfScalarPos(u8, stmt, ls, '\n') orelse stmt.len;
        const l = std.mem.trimEnd(u8, stmt[ls..le], " \t\r");
        const lead = l.len - std.mem.trimStart(u8, l, " \t").len;
        // (Where the shown line starts in the statement.)
        const cut = if (first) 0 else @min(lead, ind);
        __zy_write_stderr("    ");
        __zy_write_stderr(l[cut..]);
        __zy_write_stderr("\n");
        if (sp) |s| {
            const shown = ls + cut;
            const from = @max(s.start, ls + lead);
            const to = @min(s.end, ls + l.len);
            if (from < to) {
                const hs = @min(@max(s.hi_start, from), to);
                const he = @max(@min(s.hi_end, to), hs);
                __zy_write_carets(.{ .start = from - shown, .end = to - shown, .hi_start = hs - shown, .hi_end = he - shown });
            }
        }
        first = false;
        if (le == stmt.len) break;
        ls = le + 1;
    }
}
/// La línea `line` del programa, sin sangría, para la traza (como la
/// muestra Python). El fuente se lee solo aquí, al fallar: el camino
/// normal no paga nada.
var __zy_src_text: ?[]const u8 = null;
var __zy_src_for: []const u8 = "";
fn __zy_src_line(file: []const u8, line: u32) ?[]const u8 {
    if (comptime __zy_is_wasm) return null;
    if (line == 0 or file.len == 0) return null;
    // El último fichero leído (el programa, o el módulo de ese marco).
    if (!std.mem.eql(u8, file, __zy_src_for)) {
        __zy_src_for = file;
        __zy_src_text = null;
        var zp: [4096]u8 = undefined;
        if (file.len < zp.len) {
            @memcpy(zp[0..file.len], file);
            zp[file.len] = 0;
            if (std.c.fopen(@ptrCast(&zp), "rb")) |h| {
                defer _ = std.c.fclose(h);
                var out = std.ArrayList(u8).empty;
                var chunk: [8192]u8 = undefined;
                while (true) {
                    const n = __zy_c_fread(&chunk, 1, chunk.len, @ptrCast(h));
                    if (n == 0) break;
                    out.appendSlice(std.heap.page_allocator, chunk[0..n]) catch break;
                }
                __zy_src_text = out.items;
            }
        }
    }
    const text = __zy_src_text orelse return null;
    var it = std.mem.splitScalar(u8, text, '\n');
    var k: u32 = 1;
    while (it.next()) |l| : (k += 1) {
        if (k == line) {
            const t = std.mem.trim(u8, l, " \t\r");
            return if (t.len == 0) null else t;
        }
    }
    return null;
}

/// Todo `@panic` del runtime lleva la forma "IndexError: mensaje" (o solo
/// "MemoryError"): cuando nadie en el programa puede capturar esa
/// excepción, se emite así, sin coste en el camino normal. Este manejador
/// la convierte en lo que haría Python: la traza con las funciones en
/// curso, "Nombre: mensaje" y salida con estado 1. Sin él, el programa
/// moría con el mensaje de pánico de Zig.
pub const panic = std.debug.FullPanic(__zy_panic);
fn __zy_panic(msg: []const u8, ret_addr: ?usize) noreturn {
    // `ZY_TRACE=1` when running: where in the generated code it failed.
    // Guarded by `!strip_debug_info` so stripped ReleaseFast binaries do not
    // pull in `std.debug` / `std.Io.Threaded` (1.8 MB of dead LLVM IR).
    if (comptime !@import("builtin").strip_debug_info) {
        if (std.c.getenv("ZY_TRACE") != null) std.debug.dumpCurrentStackTrace(.{ .first_address = ret_addr orelse @returnAddress() });
    }
    // (What was printed first, then the traceback, as CPython.)
    __zy_stdout_flush();
    var name = msg;
    var text: []const u8 = "";
    if (std.mem.indexOf(u8, msg, ": ")) |i| {
        name = msg[0..i];
        text = msg[i + 2 ..];
    }
    var id: u32 = 0;
    var k: u32 = 1;
    while (k < __ZY_FIRST_USER_EXC) : (k += 1) {
        if (std.mem.eql(u8, __zy_exc_name(k), name)) { id = k; break; }
        if (k > 64) break;
    }
    // Una excepción de Python sin id propio en el runtime (`MemoryError`,
    // `RecursionError`...): se informa con su nombre.
    const pyname = std.mem.indexOfScalar(u8, name, ' ') == null and
        (std.mem.endsWith(u8, name, "Error") or std.mem.endsWith(u8, name, "Exception"));
    if (id == 0 and pyname) {
        __zy_write_stderr("Traceback (most recent call last):\n");
        __zy_panic_frames();
        __zy_write_stderr(msg);
        __zy_write_stderr("\n");
        __zy_exit_uncaught();
    }
    if (id == 0) {
        // Un fallo interno (no una excepción de Python): se informa como
        // SystemError, que es lo que Python usa para "el intérprete falló".
        __zy_exc = .{ .type_id = __ZY_RUNTIME_ERROR, .msg = msg };
        __zy_exc_set_context();
        __zy_write_stderr("Traceback (most recent call last):\n");
        __zy_panic_frames();
        __zy_write_stderr("SystemError: ");
        __zy_write_stderr(msg);
        __zy_write_stderr("\n");
        __zy_exit_uncaught();
    }
    __zy_exc = .{ .type_id = id, .msg = text };
    __zy_exc_set_context();
    __zy_write_stderr("Traceback (most recent call last):\n");
    __zy_panic_frames();
    __zy_write_exc_line(name, text);
    __zy_exit_uncaught();
}
/// A crash of the generated program (a segmentation fault, a bus error):
/// the Python traceback where it happened and a note that it is an internal
/// error, instead of dying without a word.
var __zy_crash_stack: [64 * 1024]u8 align(16) = undefined;
fn __zy_crash_install() void {
    if (comptime @import("builtin").os.tag != .linux) return;
    const linux = std.os.linux;
    var ss = linux.stack_t{ .sp = &__zy_crash_stack, .flags = 0, .size = __zy_crash_stack.len };
    _ = linux.sigaltstack(&ss, null);
    var sa = linux.Sigaction{
        .handler = .{ .sigaction = __zy_crash_handler },
        .mask = linux.sigemptyset(),
        .flags = linux.SA.SIGINFO | linux.SA.ONSTACK | linux.SA.RESETHAND,
    };
    _ = linux.sigaction(linux.SIG.SEGV, &sa, null);
    _ = linux.sigaction(linux.SIG.BUS, &sa, null);
}
fn __zy_crash_handler(sig: std.os.linux.SIG, info: *const std.os.linux.siginfo_t, _: ?*anyopaque) callconv(.c) void {
    __zy_write_stderr("Traceback (most recent call last):\n");
    __zy_panic_frames();
    // Past the end of the stack: what Python calls RecursionError.
    const addr = @intFromPtr(info.fields.sigfault.addr);
    const base = __ZyGc.stack_base;
    if (sig == std.os.linux.SIG.SEGV and base != 0 and addr <= base and base - addr < (1 << 30)) {
        __zy_write_exc_line("RecursionError", "maximum recursion depth exceeded");
        std.os.linux.exit_group(1);
    }
    // (What the program printed first, as best it can: the crash may have
    // been while it held the buffer.)
    __ZyStdout.flushLocked();
    __zy_write_exc_line("SystemError", if (sig == std.os.linux.SIG.BUS) "bus error in the compiled program (an internal Zython error; please report it with the program)" else "segmentation fault in the compiled program (an internal Zython error; please report it with the program)");
    std.os.linux.exit_group(128 + @as(i32, @intCast(@intFromEnum(sig))));
}
/// Tras la traza de una excepción sin capturar: en un compartimento de un
/// ejecutable fusionado termina solo ese compartimento (como un proceso);
/// si no, el programa.
fn __zy_exit_uncaught() noreturn {
    if (comptime __zy_fused and !__zy_fused_parallel and @hasDecl(@This(), "__ZyFiber")) if (@This().__ZyFiber.supported and @This().__ZyFiber.current != null) @This().__ZyFiber.dieCurrent();
    if (comptime __zy_wasm_fused and @hasDecl(@This(), "__ZyWasmComp")) if (@This().__ZyWasmComp.in_comp) @This().__ZyWasmComp.die();
    // Fusión en paralelo: termina el hilo de este compartimento (la raíz
    // cierra sus conexiones y anota el fallo).
    if (comptime __zy_fused_parallel) @import("root").__zy_comp_died();
    __zy_stdout_flush();
    std.process.exit(1);
}
fn __zy_panic_frames() void {
    const n = @min(__zy_depth, __zy_frames.len);
    var i: usize = 0;
    var same: usize = 0;
    while (i < n) : (i += 1) {
        const fr = __zy_frames[i];
        // The same frame again and again (recursion): three shown, then
        // how many more, as CPython does.
        if (i > 0) {
            const pv = __zy_frames[i - 1];
            if (pv.line == fr.line and std.mem.eql(u8, pv.name, fr.name) and std.mem.eql(u8, pv.file, fr.file)) {
                same += 1;
            } else {
                __zy_repeated_note(same);
                same = 0;
            }
        }
        if (same >= 3) continue;
        const ff = if (fr.file.len > 0) fr.file else __zy_src_path;
        // The part of the line that raised, underlined as CPython does.
        __zy_print_frame_sp(ff, fr.line, fr.name, .{ .callee = if (i + 1 < n) __zy_frames[i + 1].name else "", .type_id = __zy_exc.type_id });
    }
    __zy_repeated_note(same);
}
fn __zy_repeated_note(same: usize) void {
    if (same < 3) return;
    var buf: [96]u8 = undefined;
    const more = same - 2;
    const t = std.fmt.bufPrint(&buf, "  [Previous line repeated {d} more time{s}]\n", .{ more, if (more == 1) "" else "s" }) catch return;
    __zy_write_stderr(t);
}

/// El valor que devuelve un callback de C, al tipo que C espera. Una
/// excepción no puede cruzar C: si escapa del callback, termina el
/// programa con su traza, como una excepción sin capturar.
inline fn __zy_cb_ret(comptime R: type, v: anytype) R {
    const V = @TypeOf(v);
    if (comptime @typeInfo(V) == .error_union) {
        const x = v catch __zy_unhandled();
        return __zy_cb_ret(R, x);
    }
    if (R == void) return;
    if (V == R) return v;
    if (V == ZyInt) {
        if (comptime @typeInfo(R) == .int) return @intCast(v.toI64());
        if (comptime @typeInfo(R) == .float) return @floatCast(v.toF64());
    }
    if (comptime @typeInfo(V) == .bool and @typeInfo(R) == .int) return @intFromBool(v);
    if (comptime @typeInfo(R) == .float) return @floatCast(v);
    if (comptime @typeInfo(R) == .int) return @intCast(v);
    return v;
}

/// Whether `P` (what a dynamic value holds) is the runtime type `X`, or
/// what `X` points to (a thread is a `*__ZyThreadObj`).
fn __zy_rt_is(comptime P: type, comptime X: type) bool {
    if (P == X) return true;
    return @typeInfo(X) == .pointer and @typeInfo(X).pointer.size == .one and @typeInfo(X).pointer.child == P;
}
/// A runtime object held in a dynamic value, as its type: a pointer type
/// (a thread) is the object the value points to; any other, its value.
inline fn __zy_rt_unbox(comptime T: type, p: *anyopaque) T {
    if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) return @ptrCast(@alignCast(p));
    return @as(*T, @ptrCast(@alignCast(p))).*;
}
/// Its value stored back (a method may change it); a pointer, nothing.
inline fn __zy_rt_rebox(comptime T: type, p: *anyopaque, v: T) void {
    if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) return;
    @as(*T, @ptrCast(@alignCast(p))).* = v;
}
/// The receiver of a runtime object's method (`__zy_rt_callmethod`): by
/// pointer or by value, as the method takes it.
fn __ZyRtRecvT(comptime F: type, comptime P: type) type {
    return @typeInfo(F).@"fn".params[0].type orelse P;
}
inline fn __zy_rt_recv(comptime F: type, o: anytype) __ZyRtRecvT(F, @TypeOf(o.*)) {
    if (comptime @typeInfo(__ZyRtRecvT(F, @TypeOf(o.*))) == .pointer) return o;
    return o.*;
}
/// A runtime object's method as a value (`lock.acquire`): bound to it.
fn __zy_rt_bound(o: ZyAny, name: []const u8) ZyAny {
    if (comptime @hasDecl(@This(), "__zy_bound_of")) return @This().__zy_bound_of(o, name);
    __zy_raise(__ZY_ATTRIBUTE_ERROR, name) catch {};
    __zy_unhandled();
}
/// What a runtime method gave, as a dynamic value (its error goes up).
fn __zy_rt_ret(x: anytype) __zy_RErr!ZyAny {
    const T = @TypeOf(x);
    if (comptime @typeInfo(T) == .error_union) return __zy_rt_ret(try x);
    if (comptime T == void) return ZyAny.fromNone();
    return ZyAny.from(x);
}
/// `atexit`'s functions, run once when the program ends (`atexit` sets
/// this to its `_run_exitfuncs`): at its end, at `sys.exit`, after the
/// traceback of an exception nobody caught, as CPython does.
var __zy_atexit_fn: ZyAny = .none;
fn __zy_atexit__zy_set_runner(f: anytype) void {
    __zy_atexit_fn = ZyAny.from(f);
}
fn __zy_run_atexit() void {
    // (Then what the program printed and is still in its buffer, as CPython
    // flushes stdout when it ends.)
    defer __zy_stdout_flush();
    if (comptime !__zy_has_atexit) return;
    if (__zy_atexit_fn == .none) return;
    const f = __zy_atexit_fn;
    __zy_atexit_fn = .none;
    _ = __zy_call_obj_try(f, ZyList(ZyAny).init(), ZyAny.fromNone()) catch {};
}
fn __zy_unhandled() noreturn {
    // `SystemExit` sin capturar: sale con su código, sin traza.
    if (__zy_exc.type_id == __ZY_SYSTEM_EXIT) {
        if (__zy_exit_msg) |m| {
            __zy_write_stderr(m);
            __zy_write_stderr("\n");
        }
        __zy_run_atexit();
        std.process.exit(__zy_exit_code);
    }
    __zy_report_exc();
    __zy_run_atexit();
    __zy_exit_uncaught();
}
/// Llama al objetivo de un hilo o un proceso. Una excepción que se le
/// escapa se informa como en Python (la cabecera y la traza) sin tumbar
/// el resto del programa. false: terminó con una excepción.
fn __zy_run_target(comptime __ZF: anytype, a: anytype, header: []const u8) bool {
    const R = @TypeOf(@call(.auto, __ZF, a));
    if (comptime @typeInfo(R) == .error_union) {
        _ = @call(.auto, __ZF, a) catch {
            __zy_write_stderr(header);
            __zy_report_exc();
            return false;
        };
    } else {
        _ = @call(.auto, __ZF, a);
    }
    return true;
}
/// La traza de la excepción en curso, en stderr.
fn __zy_report_exc() void {
    // (What the program printed shows first, as CPython flushes stdout
    // before it writes the traceback.)
    __zy_stdout_flush();
    const e = __zy_exc;
    // The exception it was raised from (`from`), or the one being handled
    // when it was raised: its traceback first, as CPython chains them.
    if (e.cause_id != 0) {
        __zy_write_stderr("Traceback (most recent call last):\n");
        if (e.cause_tb.len > 0) __zy_write_tb(e.cause_tb, e.cause_id);
        __zy_write_exc_line(__zy_exc_name(e.cause_id), e.cause_msg);
        __zy_write_stderr("\nThe above exception was the direct cause of the following exception:\n\n");
    } else if (e.context_id != 0 and !e.suppress and e.context_tb.len > 0) {
        __zy_write_stderr("Traceback (most recent call last):\n");
        __zy_write_tb(e.context_tb, e.context_id);
        __zy_write_exc_line(__zy_exc_name(e.context_id), e.context_msg);
        __zy_write_stderr("\nDuring handling of the above exception, another exception occurred:\n\n");
    }
    __zy_write_stderr("Traceback (most recent call last):\n");
    // The stack was rendered when the exception was raised: by now the
    // frames have been popped as it propagated.
    if (e.tb.len > 0) {
        __zy_write_tb(e.tb, e.type_id);
    } else if (e.file.len > 0 and __zy_raise_depth > 0) {
        // Raised by the runtime: the frames it went through then.
        __zy_write_tb(__zy_raise_frames_text(0).?, e.type_id);
    } else if (e.file.len > 0) {
        __zy_print_frame(e.file, e.line, "<module>");
    }
    __zy_write_exc_line(__zy_exc_name(e.type_id), e.msg);
    // Its notes (`e.add_note`), a line each.
    if (__ZyExcNotes.map.get(e.uid)) |xs| for (xs.items.items) |n| {
        __zy_write_stderr(if (n == .str) n.str else "<note str() failed>");
        __zy_write_stderr("\n");
    };
}
/// The notes of each exception (`e.add_note(s)`), by its uid.
// ---- The attributes of function objects ----
// A function is an object with attributes, as in Python (`f.calls = 0`,
// `wrapper.__wrapped__ = f`, `setattr(f, name, v)`, `f.__dict__`):
//   * a function of a module keeps them in one dict per function, found by
//     its linked name (`__zy_fattrs_global`): the same object wherever it is
//     named or passed;
//   * a nested `def` or a lambda that gets any (the compiler decides which,
//     from every place an attribute of it is read, set or deleted) is made
//     with its own dict, in its field `__zy_attrs`: each time the `def` runs
//     a new one (a new object), shared by every copy of that value
//     (`g = f`); any other has none.
// API (also for `getattr`/`setattr` by name and for a function held in a
// dynamic value):
//   `__zy_fattrs(f) ?*__ZyFattrs`: the dict of a function value (a `ZyFn`,
//     a closure struct), or null if it has none (only its specials);
//   `__zy_fattr_get_try(d, name, sp)`: the attribute, or the special one
//     (`sp`: its `__name__`, `__qualname__`, `__doc__`, `__module__` as
//     defined), or Python's AttributeError;
//   `__zy_fattr_set(d, name, v)`, `__zy_fattr_del_try(d, name)`.
// A special set by the program (`f.__name__ = "g"`) is kept in the dict too,
// so it is what `__name__`, `__qualname__` and the repr show from then on.
const __ZyFattrs = ZyDict(ZyAny, ZyAny);
const __ZyFnSpecials = struct { name: []const u8, qualname: []const u8, doc: ?[]const u8 = null, module: []const u8 = "__main__", code: ?*const __ZyCodeInfo = null };
/// What a function's `__code__` tells (its parameters and locals by name,
/// free variables, how many of each kind, flags, defaults, where it is written).
const __ZyCodeInfo = struct {
    varnames: []const []const u8,
    freevars: []const []const u8 = &.{},
    argcount: i64,
    posonly: i64,
    kwonly: i64,
    flags: i64 = 0,
    filename: []const u8,
    firstlineno: i64,
    defaults_fn: ?*const fn () ZyAny = null,
    kwdefaults_fn: ?*const fn () ZyAny = null,
};
/// `f.__code__`: a code object with the attributes programs read.
const __ZyCode = struct {
    pub const __zy_pyname = "code";
    co_name: []const u8,
    co_qualname: []const u8,
    co_varnames: ZyList([]const u8),
    co_freevars: ZyList([]const u8),
    co_argcount: ZyInt,
    co_posonlyargcount: ZyInt,
    co_kwonlyargcount: ZyInt,
    co_nlocals: ZyInt,
    co_flags: ZyInt,
    co_filename: []const u8,
    co_firstlineno: ZyInt,
};
fn __zy_code_obj(sp: __ZyFnSpecials) ZyAny {
    const ci = sp.code orelse return ZyAny.fromNone();
    var vs = ZyList([]const u8).init();
    for (ci.varnames) |v| vs.append(v);
    vs.is_tuple = true;
    var fv = ZyList([]const u8).init();
    for (ci.freevars) |v| fv.append(v);
    fv.is_tuple = true;
    return ZyAny.from(__ZyCode{
        .co_name = sp.name,
        .co_qualname = sp.qualname,
        .co_varnames = vs,
        .co_freevars = fv,
        .co_argcount = ZyInt.fromI64(ci.argcount),
        .co_posonlyargcount = ZyInt.fromI64(ci.posonly),
        .co_kwonlyargcount = ZyInt.fromI64(ci.kwonly),
        .co_nlocals = ZyInt.fromI64(@intCast(ci.varnames.len)),
        .co_flags = ZyInt.fromI64(ci.flags),
        .co_filename = ci.filename,
        .co_firstlineno = ZyInt.fromI64(ci.firstlineno),
    });
}
/// A closure cell (`f.__closure__[i]`): `cell_contents` gives the captured
/// value (live via pointer for `nonlocal`/ref captures).
const __ZyCell = struct {
    pub const __zy_pyname = "cell";
    pub const __zy_typename = "<class 'cell'>";
    __zy_val: ZyAny = ZyAny.fromNone(),
    __zy_ptr: ?*anyopaque = null,
    __zy_get: ?*const fn (*anyopaque) ZyAny = null,
    pub fn __zy_getprop(self: *const __ZyCell, name: []const u8) ?ZyAny {
        if (std.mem.eql(u8, name, "cell_contents")) {
            if (self.__zy_ptr) |p| if (self.__zy_get) |gf| return gf(p);
            return self.__zy_val;
        }
        return null;
    }
    pub fn __zy_repr_m(self: *const __ZyCell) []const u8 {
        const v = self.__zy_getprop("cell_contents") orelse ZyAny.fromNone();
        const tn = __zy_type_repr_name(__zy_dyn_typename(v));
        return std.fmt.allocPrint(__zy_str_alloc(), "<cell at 0x{x}: {s} object>", .{ @intFromPtr(self), tn }) catch "<cell>";
    }
    pub fn __zy_str_m(self: *const __ZyCell) []const u8 {
        return self.__zy_repr_m();
    }
};
fn __zy_cell_val(v: anytype) ZyAny {
    const T = @TypeOf(v);
    if (comptime T == void) return ZyAny.from(__ZyCell{ .__zy_val = ZyAny.fromNone() });
    return ZyAny.from(__ZyCell{ .__zy_val = ZyAny.from(v) });
}
fn __zy_cell_ref(ptr: anytype) ZyAny {
    const P = @TypeOf(ptr);
    const Child = @typeInfo(P).pointer.child;
    return ZyAny.from(__ZyCell{
        .__zy_ptr = @ptrCast(@constCast(ptr)),
        .__zy_get = struct {
            fn f(p: *anyopaque) ZyAny {
                if (comptime Child == void) return ZyAny.fromNone();
                return ZyAny.from(@as(*Child, @ptrCast(@alignCast(p))).*);
            }
        }.f,
    });
}
const __ZyFattrsGlobal = struct {
    var map: std.StringHashMapUnmanaged(*__ZyFattrs) = .empty;
};
fn __zy_fattrs_new() *__ZyFattrs {
    const d = __zy_pool_create(__ZyFattrs);
    d.* = __ZyFattrs.init();
    return d;
}
/// The dict of the module function named `name` (its linked name).
fn __zy_fattrs_global(name: []const u8) *__ZyFattrs {
    const g = __ZyFattrsGlobal.map.getOrPut(__zy_heap, name) catch @panic("MemoryError");
    if (!g.found_existing) g.value_ptr.* = __zy_fattrs_new();
    return g.value_ptr.*;
}
/// The repr of a function whose `__qualname__` the program set, or null.
fn __zy_fn_repr_set(d: ?*__ZyFattrs, id: usize) ?[]const u8 {
    const dd = d orelse return null;
    const q = dd.get(ZyAny.from("__qualname__")) orelse return null;
    return std.fmt.allocPrint(__zy_str_alloc(), "<function {s} at 0x7f5a{x:0>8}>", .{ __zy_str(q), 0x1000 + id * 0x60 }) catch null;
}
/// Whether values of `P` are functions (a `ZyFn`, a nested def or lambda,
/// a class's function): each has one dict of attributes, the same whatever
/// holds it (`f`, `g = f`, a dynamic value), `__zy_fn_attrs`, and its
/// specials, `__zy_fn_specials`.
fn __zy_is_fn(comptime P: type) bool {
    return (@typeInfo(P) == .@"struct" or @typeInfo(P) == .@"enum" or @typeInfo(P) == .@"union") and @hasDecl(P, "__zy_fn_specials");
}
fn __zy_fattrs(f: anytype) ?*__ZyFattrs {
    const T = @TypeOf(f);
    if (comptime @typeInfo(T) == .pointer) return __zy_fattrs(f.*);
    if (comptime __zy_is_fn(T)) return f.__zy_fn_attrs();
    return null;
}
/// The attribute `name` of a function (its dict `d`, its specials `sp`), or
/// null.
fn __zy_fattr_get_opt(d: ?*__ZyFattrs, name: []const u8, sp: __ZyFnSpecials) ?ZyAny {
    if (d) |dd| if (dd.get(ZyAny.from(name))) |v| return v;
    const eq = std.mem.eql;
    if (eq(u8, name, "__name__")) return ZyAny.from(sp.name);
    if (eq(u8, name, "__qualname__")) return ZyAny.from(sp.qualname);
    if (eq(u8, name, "__doc__")) return if (sp.doc) |doc| ZyAny.from(doc) else ZyAny.fromNone();
    if (eq(u8, name, "__module__")) return ZyAny.from(sp.module);
    if (eq(u8, name, "__code__") and sp.code != null) return __zy_code_obj(sp);
    if (eq(u8, name, "__closure__")) return ZyAny.fromNone();
    if (eq(u8, name, "__defaults__")) return if (sp.code) |ci| (if (ci.defaults_fn) |df| df() else ZyAny.fromNone()) else ZyAny.fromNone();
    if (eq(u8, name, "__kwdefaults__")) return if (sp.code) |ci| (if (ci.kwdefaults_fn) |kf| kf() else ZyAny.fromNone()) else ZyAny.fromNone();
    if (eq(u8, name, "__dict__")) return .{ .dict = @ptrCast(d orelse __zy_fattrs_new()) };
    // PEP 695: a function that is not generic has none (a generic one has
    // them in its dict, set where it is defined).
    if (eq(u8, name, "__type_params__")) return .{ .tuple = __zy_box_handle(ZyList(ZyAny).init()) };
    // PEP 649: no `__annotate__` set (desugar `annotateFunctions`), None;
    // `__annotations__`, what it gives (once, kept), else an empty dict.
    if (eq(u8, name, "__annotate__")) return ZyAny.fromNone();
    if (eq(u8, name, "__annotations__")) {
        var ann = ZyAny.from(ZyDict(ZyAny, ZyAny).init());
        if (d) |dd| if (dd.get(ZyAny.from("__annotate__"))) |f| if (f != .none) {
            if (comptime @hasDecl(@This(), "__zy_dyn_call_try")) {
                ann = @This().__zy_dyn_call_try(f, .{ZyAny.from(ZyInt.fromI64(1))}) catch __zy_unhandled();
            }
        };
        if (d) |dd| dd.put(ZyAny.from("__annotations__"), ann);
        return ann;
    }
    return null;
}
fn __zy_fattr_get_try(d: ?*__ZyFattrs, name: []const u8, sp: __ZyFnSpecials) __zy_RErr!ZyAny {
    if (__zy_fattr_get_opt(d, name, sp)) |v| return v;
    return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'function' object has no attribute '{s}'", .{name}) catch "AttributeError");
}
fn __zy_fattr_set(d: *__ZyFattrs, name: []const u8, v: anytype) void {
    d.put(ZyAny.from(name), ZyAny.from(v));
}
fn __zy_fattr_del_try(d: *__ZyFattrs, name: []const u8) __zy_RErr!void {
    if (d.get(ZyAny.from(name)) != null) return d.delete(ZyAny.from(name));
    return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'function' object has no attribute '{s}'", .{name}) catch "AttributeError");
}

const __ZyExcNotes = struct {
    var map: std.AutoHashMapUnmanaged(u32, ZyList(ZyAny)) = .empty;
};
fn __zy_excval_add_note_try(e: __ZyExcVal, note: ZyAny) __zy_RErr!void {
    if (note.strOf() == null) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "note must be a str, not '{s}'", .{__zy_type_repr_name(__zy_dyn_typename(note))}) catch "TypeError");
    const g = __ZyExcNotes.map.getOrPut(__zy_heap, e.uid) catch @panic("MemoryError");
    if (!g.found_existing) g.value_ptr.* = ZyList(ZyAny).init();
    g.value_ptr.append(note);
}
fn __zy_excval_add_note(e: __ZyExcVal, note: ZyAny) void {
    __zy_excval_add_note_try(e, note) catch __zy_unhandled();
}
/// `e.with_traceback(tb)`: the same exception (tracebacks are not objects).
fn __zy_excval_with_traceback(e: __ZyExcVal, tb: ZyAny) __ZyExcVal {
    _ = tb;
    return e;
}
// `free(x)` (FASE E): release a value's storage. Memory is the program's
// responsibility, as in Zig; freeing a value another name still refers to
// is a use-after-free, exactly like `allocator.free` in Zig.
// Límites de la imagen del ejecutable, que pone el enlazador. Un literal
// de texto vive ahí dentro y no se puede soltar; lo del montón, fuera.
extern const __ehdr_start: u8;
extern const _end: u8;
/// Suelta un string que puede ser un literal: el elemento de una lista que
/// guarda tanto cadenas fabricadas como literales (`xs.append("-")`).
fn __zy_free_str_owned(s: []const u8) void {
    if (__zy_memcheck == 1) return;
    if (s.len == 0) return;
    const p = @intFromPtr(s.ptr);
    const os = @import("builtin").os.tag;
    if (os == .windows or os == .macos or os == .ios) {
        // Sin los símbolos de ELF: lo que no está en el montón no se suelta.
        if (__ZyGc.ready and __ZyGc.pageOf(p) == null) return;
    } else if (p >= @intFromPtr(&__ehdr_start) and p < @intFromPtr(&_end)) return;
    __zy_str_alloc().free(@constCast(s));
}
/// Suelta una lista de cadenas que es dueña de ellas: primero cada cadena
/// (los literales se reconocen y se dejan), luego la lista.
/// `xs.clear()` sobre una lista dueña de sus cadenas: las suelta y la vacía.
fn __zy_clear_str_list(xs: anytype) void {
    for (xs.items.items) |s| __zy_free_str_owned(s);
    xs.clear();
}
fn __zy_free_str_list(xs: anytype) void {
    for (@constCast(&xs).items.items) |s| __zy_free_str_owned(s);
    __zy_free_value(xs);
}
threadlocal var __zy_free_depth: u32 = 0;
fn __zy_free_value(v: anytype) void {
    if (__zy_memcheck == 1) return;
    const __ZT = @TypeOf(v);
    // Una clase por valor no tiene nada en el montón que devolver.
    if (comptime @typeInfo(__ZT) == .@"struct" and @hasDecl(__ZT, "__zy_value_class")) return;
    if (__ZT == ZyInt) return __zy_free(v);
    if (comptime isStringType(__ZT)) {
        // Un literal llega como puntero a array (`*const [0:0]u8` para
        // `""`), no como slice: se pasa a slice para que `free` lo acepte.
        const __zs: []const u8 = v;
        return __zy_str_alloc().free(@constCast(__zs));
    }
    // Un `bytearray` guarda su `ArrayList` por valor, no por puntero: no
    // hay cabecera que devolverle al pool, solo el almacenamiento. Y es de
    // los que más pesan —un buffer de ordenes de dibujo son cientos de
    // bytes por vuelta—, así que no liberarlo se nota enseguida.
    if (__ZT == ZyBytearray) {
        @constCast(&v).items.deinit(__zy_coll_alloc());
        return;
    }
    if (__ZT == ZyBytes) {
        __zy_coll_alloc().free(@constCast(v.data));
        return;
    }
    // Una instancia: su cabecera salió del pool de puntero que avanza, así
    // que se le devuelve. El pool solo sabe deshacer la última reserva, de
    // modo que liberar en orden inverso —que es lo que hace el `defer`—
    // recupera todas las de la vuelta.
    if (comptime __zy_isObjPtr(__ZT)) {
        // Los campos de los que es dueño único van con él (un árbol entero
        // al soltar su raíz). Más allá de cierta profundidad se deja lo que
        // cuelga al recolector: una lista enlazada de un millón de nodos no
        // puede desbordar la pila al liberarse.
        const __ZC = @typeInfo(__ZT).pointer.child;
        // A class with `__del__`: proven dead here, where Python's reference
        // count would call it; the collector frees it after (`__del__` may
        // keep it).
        if (comptime @hasDecl(__ZC, "__zy_finalize")) {
            if (__ZyGc.takeFinalizer(@intFromPtr(v))) |f| f(@intFromPtr(v));
            return;
        }
        // Its own attributes (`setattr`, `obj.__dict__[k] = v`, a
        // `cached_property`'s value) go with it: the next object made at
        // its address has none of them.
        __ZyXattr.forget(@intFromPtr(v));
        if (comptime @hasDecl(__ZC, "__zy_free_fields")) {
            if (__zy_free_depth < 4096) {
                __zy_free_depth += 1;
                v.__zy_free_fields();
                __zy_free_depth -= 1;
            }
        }
        __zy_pool_return(v);
        return;
    }
    // A value of no fixed type that holds an object of the program (a field
    // of no fixed type that owns it): that object, by its class.
    if (comptime __ZT == ZyAny) {
        if (v == .obj) if (v.obj.vt.free) |f| f(v.obj.ptr);
        // (Not a Python int it holds: a value of no fixed type may share one
        // with what made it, an object's `__add__` giving a field's int.)
        return;
    }
    // Un opcional (`self.hijo: Nodo | None`): lo que haya dentro.
    if (comptime @typeInfo(__ZT) == .optional) {
        if (v) |__inner| __zy_free_value(__inner);
        return;
    }
    if (comptime __zy_isContainer(__ZT)) {
        // Un dict o un set tienen dos reservas: las entradas y el índice
        // hash. El índice se crea después, así que se devuelve primero
        // para que el pool pueda deshacer las dos.
        if (comptime @hasField(__ZT, "hidx")) {
            v.hidx.deinit();
            __zy_pool_return(v.hidx);
        }
        v.items.deinit(__zy_coll_alloc());
        __zy_pool_return(v.items);
        return;
    }
}


/// A dynamic tuple nobody else holds, its items already taken
/// (`unpack_and_del.zig`): its storage, not its items.
fn __zy_any_tuple_drop(v: ZyAny) void {
    if (__zy_memcheck == 1) return;
    if (v != .tuple) return;
    const l: *ZyList(ZyAny) = @ptrCast(@alignCast(v.tuple));
    __zy_free_value(l.*);
    __zy_pool_return(l);
}

/// A call to a method the object does not have: AttributeError.
fn __zy_missing_method_try(msg: []const u8) __zy_RErr!noreturn {
    return __zy_raise(__ZY_ATTRIBUTE_ERROR, msg);
}
fn __zy_missing_method(msg: []const u8) noreturn {
    __zy_missing_method_try(msg) catch __zy_unhandled();
}

/// Can a field of this type become a dynamic value (`ZyAny.from`)?
fn __zy_field_boxable(comptime F: type) bool {
    // An iterator (`__ZyIter`) is runtime state, not a Python value here.
    if (@typeInfo(F) == .@"struct" and @hasDecl(F, "__ZSelf") and @hasDecl(F, "next") and !@hasDecl(F, "__zy_pyname")) return false;
    return true;
}
/// `f(*xs)` with the wrong number of items for `f`.
fn __zy_argc_error_try(fname: []const u8, want: usize, got: i64) __zy_RErr!noreturn {
    const msg = if (got < @as(i64, @intCast(want)))
        std.fmt.allocPrint(__zy_str_alloc(), "{s}() missing {d} required positional argument{s}", .{ fname, want - @as(usize, @intCast(got)), if (want - @as(usize, @intCast(got)) == 1) "" else "s" }) catch "TypeError"
    else
        std.fmt.allocPrint(__zy_str_alloc(), "{s}() takes {d} positional argument{s} but {d} were given", .{ fname, want, if (want == 1) "" else "s", got }) catch "TypeError";
    return __zy_raise(__ZY_TYPE_ERROR, msg);
}
fn __zy_argc_error(fname: []const u8, want: usize, got: i64) noreturn {
    __zy_argc_error_try(fname, want, got) catch __zy_unhandled();
}
/// A call the arguments do not fit (`f(nope=1)`): TypeError.
fn __zy_type_error_try(msg: []const u8) __zy_RErr!noreturn {
    return __zy_raise(__ZY_TYPE_ERROR, msg);
}
fn __zy_type_error(msg: []const u8) noreturn {
    __zy_type_error_try(msg) catch __zy_unhandled();
}
/// `{}[k]`: KeyError(k).
fn __zy_key_error_try(key_repr: []const u8) __zy_RErr!noreturn {
    return __zy_raise(__ZY_KEY_ERROR, key_repr);
}
/// `{}[k]` with the key: KeyError(k), `k` its argument.
fn __zy_key_error_of_try(key: anytype) __zy_RErr!noreturn {
    return __zy_key_raise(key);
}
fn __zy_key_error_of(key: anytype) noreturn {
    __zy_key_error_of_try(key) catch __zy_unhandled();
}
fn __zy_key_error(key_repr: []const u8) noreturn {
    __zy_key_error_try(key_repr) catch __zy_unhandled();
}
/// An attribute name given as a dynamic value (`getattr(o, k)`): its text.
fn __zy_attr_name(n: anytype) []const u8 {
    if (comptime @typeInfo(@TypeOf(n)) == .optional) return __zy_attr_name(n orelse @panic("TypeError: attribute name must be string, not 'NoneType'"));
    if (comptime @TypeOf(n) == ZyAny) {
        if (n.strOf()) |s| return s;
        @panic("TypeError: attribute name must be string");
    }
    // (Anything else, in a branch of a dispatcher that never runs for it.)
    if (comptime !isStringType(@TypeOf(n))) @panic("TypeError: attribute name must be string");
    return n;
}

/// `super().m(...)` where no base defines `m`: the AttributeError.
fn __zy_super_missing(comptime name: []const u8) noreturn {
    __zy_raise(__ZY_ATTRIBUTE_ERROR, "'super' object has no attribute '" ++ name ++ "'") catch {};
    __zy_unhandled();
}

/// `list[int]` used as a value: a `types.GenericAlias`, shown as written.
const __ZyGenericAlias = struct {
    text: []const u8,
    pub const __zy_pyname = "GenericAlias";
    pub const __zy_value_class = true;
    pub fn __zy_repr_m(self: __ZyGenericAlias) []const u8 {
        return self.text;
    }
};
/// `C[int]` of a generic class of the program (`typing.Generic`,
/// `__class_getitem__ = classmethod(GenericAlias)`), held as a value: its
/// origin and arguments, as CPython's `types.GenericAlias`; called, it
/// builds the origin; any other attribute is the origin's.
const __ZyGenAlias = struct {
    pub const __zy_pyname = "GenericAlias";
    pub const __zy_module = "types";
    pub const __zy_dyncall = __zy_genalias_call;
    origin: ZyAny,
    args: ZyAny,
    /// How it shows its origin (`typing.List[int]`, whose origin is `list`).
    shown: ?[]const u8 = null,
    fn __zy_getprop(self: *@This(), name: []const u8) ?ZyAny {
        const eq = std.mem.eql;
        if (eq(u8, name, "__origin__")) return self.origin;
        if (eq(u8, name, "__args__")) return self.args;
        if (eq(u8, name, "__parameters__")) {
            var t = ZyList(ZyAny).init();
            t.is_tuple = true;
            return .{ .tuple = __zy_box_handle(t) };
        }
        return __zy_getattr_opt(self.origin, name);
    }
    /// `__main__.Box[int]`: a class by its module and name (a built-in's by
    /// its name), anything else by its `repr`.
    fn typeRepr(x: ZyAny) []const u8 {
        // (`tuple[int, ...]`: the Ellipsis as written.)
        if (x == .obj and x.obj.vt == __zy_obj_vt(__ZyEllipsis)) return "...";
        if (x == .obj and x.obj.vt == __zy_obj_vt(__ZyClassObj)) {
            const co: *__ZyClassObj = @ptrCast(@alignCast(x.obj.ptr));
            if (co.builtin or std.mem.eql(u8, co.__module__, "builtins")) return co.__name__;
            return std.fmt.allocPrint(__zy_str_alloc(), "{s}.{s}", .{ co.__module__, co.__name__ }) catch co.__name__;
        }
        return __zy_repr(x);
    }
    pub fn __zy_repr_m(self: *@This()) []const u8 {
        var out = std.ArrayList(u8).empty;
        out.appendSlice(__zy_str_alloc(), self.shown orelse typeRepr(self.origin)) catch return "GenericAlias";
        out.append(__zy_str_alloc(), '[') catch {};
        for (self.args.iterSlice(), 0..) |a, i| {
            if (i > 0) out.appendSlice(__zy_str_alloc(), ", ") catch {};
            out.appendSlice(__zy_str_alloc(), typeRepr(a)) catch {};
        }
        out.append(__zy_str_alloc(), ']') catch {};
        return out.items;
    }
    pub fn __zy_str_m(self: *@This()) []const u8 {
        return self.__zy_repr_m();
    }
};
fn __zy_genalias_call(p: *anyopaque, _: []const u8, args: ZyAny, kw: ZyAny) __zy_RErr!ZyAny {
    const g: *__ZyGenAlias = @ptrCast(@alignCast(p));
    var all = ZyList(ZyAny).init();
    all.is_tuple = true;
    for (args.iterSlice()) |a| all.append(a);
    return __zy_call_obj_try(g.origin, all, kw);
}
fn __zy_sys___zy_generic_alias(origin: anytype, args: anytype) ZyAny {
    const a = ZyAny.from(args);
    var t = ZyList(ZyAny).init();
    t.is_tuple = true;
    if (a == .tuple) {
        for (a.iterSlice()) |x| t.append(x);
    } else t.append(a);
    const g = __zy_pool_create(__ZyGenAlias);
    g.* = .{ .origin = ZyAny.from(origin), .args = .{ .tuple = __zy_box_handle(t) } };
    return .{ .obj = __ZyObj.of(g) };
}
/// `typing.List[int]` (stdlib/typing.py): `list[int]` shown as `typing.List[int]`.
fn __zy_sys___zy_typing_alias(shown: anytype, origin: anytype, args: anytype) ZyAny {
    const g = __zy_sys___zy_generic_alias(origin, args);
    const p: *__ZyGenAlias = @ptrCast(@alignCast(g.obj.ptr));
    p.shown = __zy_str(shown);
    return g;
}
fn __zy_str_generic_alias(text: []const u8) __ZyGenericAlias {
    return .{ .text = text };
}
