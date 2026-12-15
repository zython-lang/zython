// ---- runtime/22_datetime_time.zig ----
// datetime: a civil date/time in local terms, built from a Unix timestamp.
const __ZyDateTime = struct {
    ts: f64 = 0,
    year: i64 = 0,
    month: i64 = 0,
    day: i64 = 0,
    hour: i64 = 0,
    minute: i64 = 0,
    second: i64 = 0,
    // Una `date` no es una `datetime` con la hora a cero: se imprime sin
    // hora. Sin esta distinción, `date.today().isoformat()` devolvía
    // `2026-09-21T00:00:00` donde Python da `2026-09-21`.
    is_date: bool = false,

    fn __zy_str_m(self: @This()) []const u8 { return __zy_dt_isoformat(self); }
};
// libc's broken-down time (std.c has no `tm` in this Zig version).
const __ZyTm = extern struct {
    sec: c_int = 0,
    min: c_int = 0,
    hour: c_int = 0,
    mday: c_int = 0,
    mon: c_int = 0,
    year: c_int = 0,
    wday: c_int = 0,
    yday: c_int = 0,
    isdst: c_int = 0,
    gmtoff: c_long = 0,
    zone: ?[*:0]const u8 = null,
};
const __zy_c_localtime_r = @extern(*const fn (*const i64, *__ZyTm) callconv(.c) ?*__ZyTm, .{ .name = "localtime_r" });
const __zy_c_localtime64_s = @extern(*const fn (*__ZyTm, *const i64) callconv(.c) c_int, .{ .name = "_localtime64_s" });
fn __zy_dt_from_ts(ts: f64) __ZyDateTime {
    const t: i64 = @intFromFloat(@floor(ts));
    var tm: __ZyTm = .{};
    // Windows: `_localtime64_s(tm, t)` (los nueve primeros campos son los
    // mismos que los de `struct tm` de POSIX).
    if (comptime @import("builtin").os.tag == .windows) {
        _ = __zy_c_localtime64_s(&tm, &t);
    } else {
        _ = __zy_c_localtime_r(&t, &tm);
    }
    return .{
        .ts = ts,
        .year = @as(i64, tm.year) + 1900,
        .month = @as(i64, tm.mon) + 1,
        .day = @intCast(tm.mday),
        .hour = @intCast(tm.hour),
        .minute = @intCast(tm.min),
        .second = @intCast(tm.sec),
    };
}
fn __zy_datetime_datetime_now() __ZyDateTime { return __zy_dt_from_ts(__zy_time_time()); }
// ── time.struct_time ──
const __zy_c_gmtime_r = @extern(*const fn (*const i64, *__ZyTm) callconv(.c) ?*__ZyTm, .{ .name = "gmtime_r" });
const __zy_c_gmtime64_s = @extern(*const fn (*__ZyTm, *const i64) callconv(.c) c_int, .{ .name = "_gmtime64_s" });
const __zy_c_mktime = @extern(*const fn (*__ZyTm) callconv(.c) i64, .{ .name = "mktime" });
const __zy_c_strftime = @extern(*const fn ([*]u8, usize, [*:0]const u8, *const __ZyTm) callconv(.c) usize, .{ .name = "strftime" });
/// `time.struct_time`: la hora civil desglosada, como la da Python
/// (`tm_mon` de 1 a 12, `tm_wday` con el lunes en 0, `tm_yday` desde 1).
const __ZyStructTime = struct {
    tm: __ZyTm,
    /// A sequence of nine numbers where a `struct_time` goes (`mktime(t[:9])`,
    /// `strftime(fmt, tuple)`): year, month, day, hour, minute, second,
    /// weekday (Monday 0), day of the year (from 1), DST flag.
    fn __zy_from_seq(xs: anytype) __ZyStructTime {
        if (xs.len != 9) {
            __zy_raise(__ZY_TYPE_ERROR, "time.struct_time() takes a 9-sequence") catch {};
            __zy_unhandled();
        }
        var v: [9]c_int = undefined;
        for (xs, 0..) |x, i| v[i] = @intCast(__zy_conv_as(ZyInt, x).toI64());
        return .{ .tm = .{ .year = v[0] - 1900, .mon = v[1] - 1, .mday = v[2], .hour = v[3], .min = v[4], .sec = v[5], .wday = @mod(v[6] + 1, 7), .yday = v[7] - 1, .isdst = v[8] } };
    }
    // Held as a dynamic value it is still a tuple of its nine fields:
    // `t[i]`, `t[a:b]`, `len(t)`, iterated.
    pub fn __zy_getitem_p(self: *@This(), k: ZyAny) __zy_RErr!ZyAny {
        return __zy_any_getitem_try(__zy_time___zy_st_tuple(self.*), k);
    }
    pub fn __zy_len_p(_: *@This()) __zy_RErr!i64 {
        return 9;
    }
    pub fn __zy_iter_p(self: *@This()) []const ZyAny {
        return __zy_time___zy_st_tuple(self.*).iterSlice();
    }
    fn __zy_repr_m(self: @This()) []const u8 {
        const t = self.tm;
        return std.fmt.allocPrint(__zy_str_alloc(), "time.struct_time(tm_year={d}, tm_mon={d}, tm_mday={d}, tm_hour={d}, tm_min={d}, tm_sec={d}, tm_wday={d}, tm_yday={d}, tm_isdst={d})", .{
            @as(i64, t.year) + 1900, @as(i64, t.mon) + 1, t.mday, t.hour, t.min, t.sec, @mod(@as(i64, t.wday) + 6, 7), @as(i64, t.yday) + 1, t.isdst,
        }) catch "time.struct_time()";
    }
};
fn __zy_secs_opt(secs: anytype) i64 {
    const T = @TypeOf(secs);
    if (comptime T == @TypeOf(null)) return @intFromFloat(@floor(__zy_time_time()));
    if (comptime @typeInfo(T) == .optional) {
        const v = secs orelse return @intFromFloat(@floor(__zy_time_time()));
        return __zy_secs_opt(v);
    }
    if (comptime T == ZyInt) return secs.toI64();
    if (comptime @typeInfo(T) == .float or @typeInfo(T) == .comptime_float) return @intFromFloat(@floor(secs));
    // A dynamic value: None, an int or a float, known when it runs.
    if (comptime T == ZyAny) return switch (secs) {
        .none => __zy_secs_opt(null),
        .float => |f| __zy_secs_opt(f),
        else => __zy_secs_opt(__zy_zint(secs)),
    };
    return @intCast(secs);
}
fn __zy_time_localtime(secs: anytype) __ZyStructTime {
    const t = __zy_secs_opt(secs);
    var tm: __ZyTm = .{};
    if (comptime @import("builtin").os.tag == .windows) _ = __zy_c_localtime64_s(&tm, &t) else _ = __zy_c_localtime_r(&t, &tm);
    return .{ .tm = tm };
}
fn __zy_time_gmtime(secs: anytype) __ZyStructTime {
    const t = __zy_secs_opt(secs);
    var tm: __ZyTm = .{};
    if (comptime @import("builtin").os.tag == .windows) _ = __zy_c_gmtime64_s(&tm, &t) else _ = __zy_c_gmtime_r(&t, &tm);
    return .{ .tm = tm };
}
fn __zy_time__mktime6(y: i64, mo: i64, d: i64, h: i64, mi: i64, s: i64) f64 {
    var tm: __ZyTm = .{ .year = @intCast(y - 1900), .mon = @intCast(mo - 1), .mday = @intCast(d), .hour = @intCast(h), .min = @intCast(mi), .sec = @intCast(s), .isdst = -1 };
    return @floatFromInt(__zy_c_mktime(&tm));
}
fn __zy_time_mktime(st: __ZyStructTime) f64 {
    var tm = st.tm;
    tm.isdst = -1;
    return @floatFromInt(__zy_c_mktime(&tm));
}
fn __zy_st_of(t: anytype) __ZyStructTime {
    const T = @TypeOf(t);
    if (comptime T == __ZyStructTime) return t;
    if (comptime @typeInfo(T) == .optional) return if (t) |v| __zy_st_of(v) else __zy_time_localtime(null);
    return __zy_time_localtime(null);
}
fn __zy_time_strftime(fmt: []const u8, t: anytype) []const u8 {
    const st = __zy_st_of(t);
    const z = __zy_str_alloc().dupeZ(u8, fmt) catch return "";
    var cap: usize = fmt.len * 4 + 64;
    while (cap < 1 << 20) : (cap *= 2) {
        const buf = __zy_str_alloc().alloc(u8, cap) catch return "";
        const n = __zy_c_strftime(buf.ptr, cap, z, &st.tm);
        if (n > 0 or fmt.len == 0) return buf[0..n];
    }
    return "";
}
fn __zy_time_asctime(t: anytype) []const u8 { return __zy_time_strftime("%a %b %e %H:%M:%S %Y", t); }
fn __zy_time_ctime(secs: anytype) []const u8 { return __zy_time_strftime("%a %b %e %H:%M:%S %Y", __zy_time_localtime(secs)); }
/// `time.timezone`: los segundos al oeste de UTC de la zona local.
fn __zy_time_timezone() ZyInt {
    const st = __zy_time_localtime(null);
    return ZyInt.fromI64(-@as(i64, st.tm.gmtoff));
}
fn __zy_st_year(s: __ZyStructTime) ZyInt { return ZyInt.fromI64(@as(i64, s.tm.year) + 1900); }
fn __zy_st_mon(s: __ZyStructTime) ZyInt { return ZyInt.fromI64(@as(i64, s.tm.mon) + 1); }
fn __zy_st_mday(s: __ZyStructTime) ZyInt { return ZyInt.fromI64(s.tm.mday); }
fn __zy_st_hour(s: __ZyStructTime) ZyInt { return ZyInt.fromI64(s.tm.hour); }
fn __zy_st_min(s: __ZyStructTime) ZyInt { return ZyInt.fromI64(s.tm.min); }
fn __zy_st_sec(s: __ZyStructTime) ZyInt { return ZyInt.fromI64(s.tm.sec); }
fn __zy_st_wday(s: __ZyStructTime) ZyInt { return ZyInt.fromI64(@mod(@as(i64, s.tm.wday) + 6, 7)); }
fn __zy_st_yday(s: __ZyStructTime) ZyInt { return ZyInt.fromI64(@as(i64, s.tm.yday) + 1); }
fn __zy_st_isdst(s: __ZyStructTime) ZyInt { return ZyInt.fromI64(s.tm.isdst); }
fn __zy_st_gmtoff(s: __ZyStructTime) ZyInt { return ZyInt.fromI64(@intCast(s.tm.gmtoff)); }
/// `t[i]` de un struct_time.
fn __zy_st_item(s: __ZyStructTime, i: i64) ZyInt {
    const k = if (i < 0) i + 9 else i;
    return switch (k) {
        0 => __zy_st_year(s), 1 => __zy_st_mon(s), 2 => __zy_st_mday(s),
        3 => __zy_st_hour(s), 4 => __zy_st_min(s), 5 => __zy_st_sec(s),
        6 => __zy_st_wday(s), 7 => __zy_st_yday(s), 8 => __zy_st_isdst(s),
        else => blk: {
            __zy_raise(__ZY_INDEX_ERROR, "tuple index out of range") catch {};
            break :blk __zy_unhandled();
        },
    };
}
/// A struct_time as the tuple of its nine fields (`t[:6]`, `tuple(t)`,
/// `y, m, d, *_ = t`: it is a tuple in Python).
fn __zy_time___zy_st_tuple(s: __ZyStructTime) ZyAny {
    var xs = ZyList(ZyAny).init();
    var i: i64 = 0;
    while (i < 9) : (i += 1) xs.append(ZyAny.from(__zy_st_item(s, i)));
    return .{ .tuple = __zy_box_handle(xs) };
}
fn __zy_datetime_datetime_fromtimestamp(ts: f64) __ZyDateTime { return __zy_dt_from_ts(ts); }
fn __zy_datetime_date_today() __ZyDateTime {
    var d = __zy_dt_from_ts(__zy_time_time());
    d.hour = 0;
    d.minute = 0;
    d.second = 0;
    d.is_date = true;
    return d;
}
/// `datetime.date(a, m, d)` y `datetime.datetime(a, m, d[, h, mi, s])`.
fn __zy_datetime_date(year: i64, month: i64, day: i64) __ZyDateTime {
    var d = __ZyDateTime{ .year = year, .month = month, .day = day, .is_date = true };
    d.ts = __zy_dt_to_ts(d);
    return d;
}
fn __zy_datetime_datetime(year: i64, month: i64, day: i64, hour: i64, minute: i64, second: i64) __ZyDateTime {
    var d = __ZyDateTime{
        .year = year, .month = month, .day = day,
        .hour = hour, .minute = minute, .second = second,
    };
    d.ts = __zy_dt_to_ts(d);
    return d;
}
/// Segundos desde la época para una fecha civil (algoritmo de Howard
/// Hinnant: días desde 1970-01-01 sin tablas ni bucles).
fn __zy_dt_to_ts(d: __ZyDateTime) f64 {
    var y = d.year;
    const m = d.month;
    if (m <= 2) y -= 1;
    const era = @divFloor(if (y >= 0) y else y - 399, 400);
    const yoe = y - era * 400;
    const mp = @mod(m + 9, 12);
    const doy = @divFloor(153 * mp + 2, 5) + d.day - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    const days = era * 146097 + doe - 719468;
    const secs = days * 86400 + d.hour * 3600 + d.minute * 60 + d.second;
    return @floatFromInt(secs);
}
fn __zy_dt_year(d: __ZyDateTime) ZyInt { return ZyInt.fromI64(d.year); }
fn __zy_dt_month(d: __ZyDateTime) ZyInt { return ZyInt.fromI64(d.month); }
fn __zy_dt_day(d: __ZyDateTime) ZyInt { return ZyInt.fromI64(d.day); }
fn __zy_dt_hour(d: __ZyDateTime) ZyInt { return ZyInt.fromI64(d.hour); }
fn __zy_dt_minute(d: __ZyDateTime) ZyInt { return ZyInt.fromI64(d.minute); }
fn __zy_dt_second(d: __ZyDateTime) ZyInt { return ZyInt.fromI64(d.second); }
fn __zy_dt_timestamp(d: __ZyDateTime) f64 { return d.ts; }
fn __zy_dt_date(d: __ZyDateTime) __ZyDateTime {
    var out = d;
    out.hour = 0;
    out.minute = 0;
    out.second = 0;
    out.is_date = true;
    return out;
}
fn __zy_dt_isoformat(d: __ZyDateTime) []const u8 {
    const buf = __zy_str_alloc().alloc(u8, 32) catch return "";
    if (d.is_date) {
        return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}", .{
            @as(u64, @intCast(d.year)), @as(u64, @intCast(d.month)), @as(u64, @intCast(d.day)),
        }) catch "";
    }
    // Unsigned: a signed value would print a leading '+' with a width.
    const text = std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}", .{
        @as(u64, @intCast(d.year)),   @as(u64, @intCast(d.month)),  @as(u64, @intCast(d.day)),
        @as(u64, @intCast(d.hour)),   @as(u64, @intCast(d.minute)), @as(u64, @intCast(d.second)),
    }) catch return "";
    return text;
}
/// strftime with the directives Python programs use most.
fn __zy_dt_strftime(d: __ZyDateTime, fmt: []const u8) []const u8 {
    var out = std.ArrayList(u8).empty;
    var i: usize = 0;
    while (i < fmt.len) : (i += 1) {
        if (fmt[i] != '%' or i + 1 >= fmt.len) {
            out.append(__zy_str_alloc(), fmt[i]) catch return "";
            continue;
        }
        i += 1;
        var buf: [16]u8 = undefined;
        const part: []const u8 = switch (fmt[i]) {
            'Y' => std.fmt.bufPrint(&buf, "{d:0>4}", .{@as(u64, @intCast(d.year))}) catch "",
            'm' => std.fmt.bufPrint(&buf, "{d:0>2}", .{@as(u64, @intCast(d.month))}) catch "",
            'd' => std.fmt.bufPrint(&buf, "{d:0>2}", .{@as(u64, @intCast(d.day))}) catch "",
            'H' => std.fmt.bufPrint(&buf, "{d:0>2}", .{@as(u64, @intCast(d.hour))}) catch "",
            'M' => std.fmt.bufPrint(&buf, "{d:0>2}", .{@as(u64, @intCast(d.minute))}) catch "",
            'S' => std.fmt.bufPrint(&buf, "{d:0>2}", .{@as(u64, @intCast(d.second))}) catch "",
            '%' => "%",
            else => "",
        };
        out.appendSlice(__zy_str_alloc(), part) catch return "";
    }
    return out.items;
}

// socket: the TCP subset (client and server) on top of libc.
const __ZySockAddrIn = extern struct {
    family: u16 = 2,
    port: u16 = 0,
    addr: u32 = 0,
    zero: [8]u8 = [_]u8{0} ** 8,
};
