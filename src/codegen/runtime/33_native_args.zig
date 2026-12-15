// Calls to the native functions of the standard library bound by CPython's
// rule (codegen/call/native_args.zig): what a call takes from its `**kw`
// and the TypeError of one that does not fit. (`__zy_native_arg` and
// `__zy_native_fits`, the type of each argument, are in 13_list_slices.)
/// An argument of a native call taken from its `**kw`: the dict's value for
/// `name`, or the parameter's default (as a dynamic value either way).
fn __zy_native_kw(d: anytype, name: []const u8, def: anytype) ZyAny {
    if (__zy_native_kw_get(d, name)) |v| return v;
    return ZyAny.from(def);
}
/// What the `**d` of a call (a dict of str keys, or a dynamic value that
/// holds a dict) holds for `name`.
fn __zy_native_kw_get(d: anytype, name: []const u8) ?ZyAny {
    if (comptime @TypeOf(d) == ZyAny) {
        const dd = d.builtinValue();
        if (dd != .dict) return null;
        return dd.asDict().get(ZyAny.from(name));
    }
    if (@constCast(&d).get(name)) |v| return ZyAny.from(v);
    return null;
}
/// The same for a required parameter, which `__zy_native_kw_err` has
/// already found in `d`.
fn __zy_native_kw_req(d: anytype, name: []const u8) ZyAny {
    return __zy_native_kw_get(d, name).?;
}
/// The value a native function gives (without its error set).
fn __zy_NativeRet(comptime F: type) type {
    const R = @typeInfo(F).@"fn".return_type orelse return ZyAny;
    return if (@typeInfo(R) == .error_union) @typeInfo(R).error_union.payload else R;
}
/// A call that does not bind to a native function's parameters
/// (codegen/call/native_args.zig): CPython's TypeError, typed as the call.
fn __zy_native_type_error_try(comptime F: type, msg: []const u8) __zy_RErr!__zy_NativeRet(F) {
    return __zy_raise(__ZY_TYPE_ERROR, msg);
}
fn __zy_native_type_error(comptime F: type, msg: []const u8) __zy_NativeRet(F) {
    return __zy_native_type_error_try(F, msg) catch __zy_unhandled();
}
/// An optional int argument of a native function (None: null), of whatever
/// type it comes in: a dynamic value too (one taken from a `**kw`).
fn __zy_native_opt_i64(v: anytype) ?i64 {
    if (comptime @TypeOf(v) == ZyAny) return if (v == .none) null else v.asI64();
    return __zy_opt_i64(v);
}
/// The items of the `*xs` of a native call, as dynamic values: of a list,
/// a tuple, or a dynamic value that holds one.
fn __zy_native_star(xs: anytype) []const ZyAny {
    const T = @TypeOf(xs);
    if (comptime T == ZyAny) return xs.iterSlice();
    if (comptime @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) {
        const out = __zy_coll_alloc().alloc(ZyAny, @typeInfo(T).@"struct".fields.len) catch @panic("MemoryError");
        inline for (@typeInfo(T).@"struct".fields, 0..) |f, i| out[i] = ZyAny.from(@field(xs, f.name));
        return out;
    }
    const s = __zy_as_slice(xs);
    const out = __zy_coll_alloc().alloc(ZyAny, s.len) catch @panic("MemoryError");
    for (s, 0..) |x, i| out[i] = ZyAny.from(x);
    return out;
}
/// The `*args` parameter of a native call with a `*xs`: the call's own
/// positional arguments past the fixed ones (`pre`), then the items of `xs`
/// from `start`.
fn __zy_native_rest(comptime E: type, pre: anytype, sa: []const ZyAny, start: usize) []const E {
    const from = @min(start, sa.len);
    const n = @typeInfo(@TypeOf(pre)).@"struct".fields.len;
    const out = __zy_coll_alloc().alloc(E, n + sa.len - from) catch @panic("MemoryError");
    inline for (@typeInfo(@TypeOf(pre)).@"struct".fields, 0..) |f, i| out[i] = __zy_conv_as(E, @field(pre, f.name));
    for (sa[from..], 0..) |x, i| out[n + i] = __zy_conv_as(E, x);
    return out;
}
/// The check of a native call whose arguments are known only when it runs
/// (`*xs`, `**d`), by CPython's rule (`__zy_bind_rt`): `npos` positional
/// arguments, the keywords `explicit` and the keys of `kd` (null: none).
/// Null if they bind; else the TypeError's message.
fn __zy_native_check(sig: *const __ZyRtSig, npos: usize, explicit: []const []const u8, kd0: anytype) ?[]const u8 {
    // (A typed dict held by reference: its items.)
    const kd = if (comptime @TypeOf(kd0) == ZyAny) kd0.builtinValue() else kd0;
    const args = __zy_str_alloc().alloc(ZyAny, npos) catch @panic("MemoryError");
    @memset(args, ZyAny.fromNone());
    var kw = ZyDict(ZyAny, ZyAny).init();
    for (explicit) |e| kw.put(ZyAny.from(e), ZyAny.fromNone());
    if (comptime @TypeOf(kd) != @TypeOf(null)) {
        if (comptime @TypeOf(kd) == ZyAny) {
            if (kd != .dict) return std.fmt.allocPrint(__zy_str_alloc(), "{s}() argument after ** must be a mapping", .{sig.name}) catch "TypeError";
        }
        const entries = if (comptime @TypeOf(kd) == ZyAny) kd.asDict().items.items else kd.items.items;
        for (entries) |e| if (e.used) {
            const k = ZyAny.from(e.key);
            if (kw.contains(k)) return std.fmt.allocPrint(__zy_str_alloc(), "{s}() got multiple values for keyword argument '{s}'", .{ sig.name, if (k == .str) k.str else "?" }) catch "TypeError";
            kw.put(k, ZyAny.fromNone());
        };
    }
    return switch (__zy_bind_rt(sig, args, ZyAny.from(kw))) {
        .ok => null,
        .err => |m| m,
    };
}

/// The parameters of a function or method of the program, for a call bound
/// only when it runs (a method by name, `getattr(obj, "m")(...)`, `obj(...)`
/// on a value of no fixed type): `__zy_bind_rt`, by the same rule as
/// codegen/call/native_args.zig and with the same TypeErrors.
const __ZyRtSig = struct {
    name: []const u8,
    /// Its module's name (`__main__`, `json`): a TypeError of a call bound
    /// when it runs names `module.name()` in one case, as CPython does.
    module: []const u8 = "__main__",
    /// Every parameter, in order (`*args` and `**kw` included).
    names: []const []const u8,
    /// Whether each has a default (the callee fills it in).
    defaults: []const bool,
    /// How many of the first are positional-only.
    pos_only: usize = 0,
    /// How many take positional arguments (`*args` not included).
    npos: usize,
    /// Where `*args` and `**kw` are, if it has them.
    star: ?usize = null,
    dstar: ?usize = null,
    fn isStar(s: *const __ZyRtSig, i: usize) bool {
        return (s.star != null and s.star.? == i) or (s.dstar != null and s.dstar.? == i);
    }
};
/// What the call gives each parameter (null: its default) — `*args` a
/// tuple, `**kw` a dict — or the TypeError's message.
const __ZyRtBound = union(enum) { ok: []?ZyAny, err: []const u8 };
fn __zy_bind_rt(s: *const __ZyRtSig, args: []const ZyAny, kw0: ZyAny) __ZyRtBound {
    return __zy_bind_rt_buf(s, args, kw0, null);
}
fn __zy_bind_rt_buf(s: *const __ZyRtSig, args: []const ZyAny, kw0: ZyAny, buf: ?[]?ZyAny) __ZyRtBound {
    const kw = kw0.builtinValue();
    const a = __zy_str_alloc();
    const slots = if (buf) |b| (if (b.len >= s.names.len) b[0..s.names.len] else a.alloc(?ZyAny, s.names.len) catch @panic("MemoryError")) else a.alloc(?ZyAny, s.names.len) catch @panic("MemoryError");
    @memset(slots, null);
    const npos = s.npos;
    for (args[0..@min(args.len, npos)], 0..) |v, i| slots[i] = v;
    if (args.len > npos) {
        const st = s.star orelse {
            var min: usize = 0;
            for (0..npos) |i| {
                if (!s.defaults[i]) min = i + 1;
            }
            // (Keyword-only arguments it was given are counted too, as
            // CPython words it: `but 4 positional arguments (and 1
            // keyword-only argument) were given`.)
            var kwo: usize = 0;
            if (kw == .dict) for (kw.asDict().items.items) |e| if (e.used and e.key == .str) {
                for (s.names, 0..) |nm, i| if (i >= npos and !s.isStar(i) and std.mem.eql(u8, nm, e.key.str)) {
                    kwo += 1;
                    break;
                };
            };
            const were: []const u8 = if (args.len == 1) "was" else "were";
            const given = if (kwo > 0)
                std.fmt.allocPrint(a, "{d} positional argument{s} (and {d} keyword-only argument{s}) were", .{ args.len, if (args.len == 1) "" else "s", kwo, if (kwo == 1) "" else "s" }) catch "?"
            else
                std.fmt.allocPrint(a, "{d} {s}", .{ args.len, were }) catch "?";
            const msg = if (min == npos)
                std.fmt.allocPrint(a, "{s}() takes {d} positional argument{s} but {s} given", .{ s.name, npos, if (npos == 1) "" else "s", given })
            else
                std.fmt.allocPrint(a, "{s}() takes from {d} to {d} positional arguments but {s} given", .{ s.name, min, npos, given });
            return .{ .err = msg catch "TypeError" };
        };
        var rest = ZyList(ZyAny).init();
        rest.is_tuple = true;
        for (args[npos..]) |v| rest.append(v);
        slots[st] = ZyAny.from(rest);
    } else if (s.star) |st| {
        var rest = ZyList(ZyAny).init();
        rest.is_tuple = true;
        slots[st] = ZyAny.from(rest);
    }
    var extra_opt: ?ZyDict(ZyAny, ZyAny) = if (s.dstar != null) ZyDict(ZyAny, ZyAny).init() else null;
    if (kw == .dict) for (kw.asDict().items.items) |e| {
        if (!e.used) continue;
        const key = e.key.strOf() orelse return .{ .err = std.fmt.allocPrint(a, "{s}() keywords must be strings", .{s.name}) catch "TypeError" };
        const j: ?usize = for (s.names, 0..) |n, k| {
            if (s.isStar(k)) continue;
            if (std.mem.eql(u8, n, key)) break k;
        } else null;
        if (j == null or j.? < s.pos_only) {
            if (extra_opt) |*extra| {
                extra.put(e.key, e.value);
                continue;
            }
            if (j != null) return .{ .err = std.fmt.allocPrint(a, "{s}() got some positional-only arguments passed as keyword arguments: '{s}'", .{ s.name, key }) catch "TypeError" };
            return .{ .err = std.fmt.allocPrint(a, "{s}() got an unexpected keyword argument '{s}'", .{ s.name, key }) catch "TypeError" };
        }
        if (slots[j.?] != null) return .{ .err = std.fmt.allocPrint(a, "{s}() got multiple values for argument '{s}'", .{ s.name, key }) catch "TypeError" };
        slots[j.?] = e.value;
    };
    if (s.dstar) |ds| slots[ds] = ZyAny.from(extra_opt.?);
    // Required ones left out: the positional ones are named first.
    var missing: std.ArrayListUnmanaged([]const u8) = .empty;
    var missing_kw: std.ArrayListUnmanaged([]const u8) = .empty;
    for (slots, 0..) |sl, i| {
        if (sl != null or s.defaults[i] or s.isStar(i)) continue;
        (if (i < npos) &missing else &missing_kw).append(a, s.names[i]) catch @panic("MemoryError");
    }
    for ([_]*std.ArrayListUnmanaged([]const u8){ &missing, &missing_kw }, 0..) |list, k| {
        if (list.items.len == 0) continue;
        var text: std.ArrayListUnmanaged(u8) = .empty;
        for (list.items, 0..) |n, i| {
            if (i > 0) text.appendSlice(a, if (i + 1 == list.items.len) (if (list.items.len > 2) ", and " else " and ") else ", ") catch {};
            text.appendSlice(a, std.fmt.allocPrint(a, "'{s}'", .{n}) catch "") catch {};
        }
        return .{ .err = std.fmt.allocPrint(a, "{s}() missing {d} required {s} argument{s}: {s}", .{ s.name, list.items.len, if (k == 1) "keyword-only" else "positional", if (list.items.len == 1) "" else "s", text.items }) catch "TypeError" };
    }
    return .{ .ok = slots };
}
/// A call to a function of the program (signature `s`) whose shape is known
/// only when it runs (`f(a, *xs, k=v, **d)`): Python's binding of it
/// (`__zy_bind_rt`), or its TypeError. The `npos` positional arguments and
/// the keywords `kws` written in the call are passed straight to their
/// parameters (their slots here are placeholders); `star` (a slice, or null)
/// and `dstar` (a dict, or null) give theirs.
fn __zy_bind_call(s: *const __ZyRtSig, npos: usize, kws: []const []const u8, star: anytype, dstar0: anytype) __zy_RErr![]?ZyAny {
    // `**d` with `d` maybe None: its mapping, or Python's TypeError.
    if (comptime @typeInfo(@TypeOf(dstar0)) == .optional) {
        if (comptime @typeInfo(@TypeOf(dstar0)).optional.child != void) if (dstar0) |d| return __zy_bind_call(s, npos, kws, star, d);
        return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}() argument after ** must be a mapping, not NoneType", .{s.name}) catch "TypeError");
    }
    const dstar = if (comptime @TypeOf(dstar0) == ZyAny) dstar0.builtinValue() else dstar0;
    var args = ZyList(ZyAny).init();
    for (0..npos) |_| args.append(ZyAny.fromNone());
    if (comptime @TypeOf(star) != @TypeOf(null)) for (star) |v| args.append(ZyAny.from(v));
    var kw = ZyDict(ZyAny, ZyAny).init();
    // (A name twice: one of them from a `**{...}` written out.)
    for (kws) |k| {
        if (kw.contains(ZyAny.from(k))) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}.{s}() got multiple values for keyword argument '{s}'", .{ s.module, s.name, k }) catch "TypeError");
        kw.put(ZyAny.from(k), ZyAny.fromNone());
    }
    if (comptime @TypeOf(dstar) != @TypeOf(null)) {
        const D = @TypeOf(dstar);
        if (comptime D == ZyAny) {
            if (dstar != .dict) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}() argument after ** must be a mapping, not {s}", .{ s.name, __zy_type_repr_name(__zy_dyn_typename(dstar)) }) catch "TypeError");
        }
        const d = if (comptime D == ZyAny) dstar.asDict() else &dstar;
        for (d.items.items) |e| {
            if (!e.used) continue;
            const k = ZyAny.from(e.key);
            if (kw.contains(k)) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}.{s}() got multiple values for keyword argument '{s}'", .{ s.module, s.name, if (k == .str) k.str else "?" }) catch "TypeError");
            kw.put(k, ZyAny.from(e.value));
        }
    }
    return switch (__zy_bind_rt(s, args.slice(), ZyAny.from(kw))) {
        .ok => |slots| slots,
        .err => |m| __zy_raise(__ZY_TYPE_ERROR, m),
    };
}
/// `list(x)` of a dynamic value: an object of the program or a generator by
/// its `__next__` (what it raises goes up), anything else by its items.
fn __zy_dyn_list_try(comptime E: type, x: ZyAny) __zy_RErr!ZyList(E) {
    var out = ZyList(E).init();
    // (A typed container by reference: by its items.)
    if (x == .obj and x.obj.vt.call != null and x.obj.vt.view == null) {
        const it = try __zy_dyn_callmethod_try(x, "__iter__", .{}, ZyAny.fromNone());
        while (true) {
            const v = __zy_dyn_callmethod_try(it, "__next__", .{}, ZyAny.fromNone()) catch |e| {
                if (__zy_exc.type_id == __ZY_STOP_ITERATION) break;
                return e;
            };
            out.append(__zy_conv_as(E, v));
        }
        return out;
    }
    for (x.iterSlice()) |v| out.append(__zy_conv_as(E, v));
    return out;
}
