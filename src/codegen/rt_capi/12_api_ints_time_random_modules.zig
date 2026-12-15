    // ── más de la API: enteros por bytes, tiempo, azar, módulos ───────
    const Big = std.math.big.int.Managed;
    /// El entero de `o` como entero grande de Zig.
    fn bigOf(o: *O) ?Big {
        var m = Big.init(P.A) catch return null;
        const k = P.kindOf(o) orelse {
            m.deinit();
            return null;
        };
        const b = P.bx(o);
        switch (k) {
            .int, .boolean => m.set(b.i) catch return null,
            .big => m.setString(10, b.s.?[0..b.n]) catch return null,
            else => {
                m.deinit();
                return null;
            },
        }
        return m;
    }
    fn fromBig(m: Big) *O {
        if (m.toConst().fitsInTwosComp(.signed, 64)) return P.newInt(m.toConst().toInt(i64) catch 0);
        const txt = m.toString(P.A, 10, .lower) catch @panic("MemoryError");
        defer P.A.free(txt);
        return P.newStrKind(.big, txt);
    }
    pub fn _PyLong_AsByteArray(o: *O, bytes: [*]u8, n: usize, little: c_int, signed: c_int, with_exc: c_int) callconv(.c) c_int {
        _ = with_exc;
        var m = bigOf(o) orelse return -1;
        defer m.deinit();
        const sg: std.builtin.Signedness = if (signed != 0) .signed else .unsigned;
        if (signed == 0 and !m.isPositive() and !m.eqlZero()) {
            P.setErr(&P.exc_types[13], "can't convert negative int to unsigned");
            return -1;
        }
        if (!m.toConst().fitsInTwosComp(sg, n * 8)) {
            P.setErr(&P.exc_types[13], "int too big to convert");
            return -1;
        }
        m.toConst().writeTwosComplement(bytes[0..n], if (little != 0) .little else .big);
        return 0;
    }
    pub fn _PyLong_FromByteArray(bytes: [*]const u8, n: usize, little: c_int, signed: c_int) callconv(.c) ?*O {
        var m = Big.initCapacity(P.A, n / @sizeOf(usize) + 2) catch return null;
        defer m.deinit();
        var mm = m.toMutable();
        mm.readTwosComplement(bytes[0..n], n * 8, if (little != 0) .little else .big, if (signed != 0) .signed else .unsigned);
        m.setMetadata(mm.positive, mm.len);
        return fromBig(m);
    }
    pub fn _PyLong_NumBits(o: *O) callconv(.c) usize {
        var m = bigOf(o) orelse return 0;
        defer m.deinit();
        return m.bitCountAbs();
    }
    pub fn _PyLong_UInt64_Converter(o: *O, out: *u64) callconv(.c) c_int {
        const v = asI64(o) orelse return 0;
        if (v < 0) {
            P.setErr(&P.exc_types[2], "value must be positive");
            return 0;
        }
        out.* = @intCast(v);
        return 1;
    }
    pub fn PyLong_AsInt(o: *O) callconv(.c) c_int {
        const v = asI64(o) orelse return -1;
        if (v > std.math.maxInt(c_int) or v < std.math.minInt(c_int)) {
            P.setErr(&P.exc_types[13], "Python int too large to convert to C int");
            return -1;
        }
        return @intCast(v);
    }
    pub fn PyLong_AsUnsignedLongMask(o: *O) callconv(.c) c_ulong {
        const v = asI64(o) orelse return std.math.maxInt(c_ulong);
        return @bitCast(v);
    }
    pub fn PyLong_FromVoidPtr(p: ?*anyopaque) callconv(.c) *O {
        return P.newInt(@bitCast(@intFromPtr(p)));
    }
    pub fn PyLong_AsVoidPtr(o: *O) callconv(.c) ?*anyopaque {
        const v = asI64(o) orelse return null;
        return @ptrFromInt(@as(usize, @bitCast(v)));
    }
    pub fn PyLong_AsLongLongAndOverflow(o: *O, ovf: *c_int) callconv(.c) c_longlong {
        return PyLong_AsLongAndOverflow(o, ovf);
    }
    pub fn PyNumber_Absolute(o: *O) callconv(.c) ?*O {
        const k = P.kindOf(o) orelse return null;
        return switch (k) {
            .float => P.newFloat(@abs(P.floatVal(o))),
            .int, .boolean => P.newInt(@intCast(@abs(P.bx(o).i))),
            .big => blk: {
                var m = bigOf(o) orelse break :blk null;
                defer m.deinit();
                m.abs();
                break :blk fromBig(m);
            },
            else => null,
        };
    }
    pub fn PyNumber_FloorDivide(a: *O, b: *O) callconv(.c) ?*O {
        return num(a, b, 'f');
    }
    pub fn PyNumber_TrueDivide(a: *O, b: *O) callconv(.c) ?*O {
        return num(a, b, '/');
    }
    pub fn PyNumber_Remainder(a: *O, b: *O) callconv(.c) ?*O {
        return num(a, b, 'm');
    }
    pub fn _PyOS_URandomNonblock(buf: [*]u8, n: isize) callconv(.c) c_int {
        __zy_csprng().bytes(buf[0..@intCast(n)]);
        return 0;
    }
    pub fn _PyOS_URandom(buf: [*]u8, n: isize) callconv(.c) c_int {
        return _PyOS_URandomNonblock(buf, n);
    }
    pub fn PyTime_Time(out: *i64) callconv(.c) c_int {
        out.* = __zy_now_ns(false);
        return 0;
    }
    pub fn PyTime_Monotonic(out: *i64) callconv(.c) c_int {
        out.* = __zy_now_ns(true);
        return 0;
    }
    pub fn PyTime_PerfCounter(out: *i64) callconv(.c) c_int {
        return PyTime_Monotonic(out);
    }
    pub fn PyType_GetModuleByDef(t: *P.Type, def: *P.ModuleDef) callconv(.c) ?*O {
        var tt: ?*P.Type = t;
        while (tt) |x| : (tt = x.base) if (type_mods.get(x)) |m| if (P.modOf(m).def == def) return m;
        for (P.loaded.items) |l| if (P.modOf(l.mod).def == def) return l.mod;
        P.setErr(&P.exc_types[3], "PyType_GetModuleByDef: no module found");
        return null;
    }
    pub fn PyModule_AddType(m: *O, t: *P.Type) callconv(.c) c_int {
        if (PyType_Ready(t) < 0) return -1;
        const full = std.mem.span(t.name);
        const short = full[if (std.mem.lastIndexOfScalar(u8, full, '.')) |i| i + 1 else 0..];
        P.modSet(m, short, @ptrCast(t));
        return 0;
    }
    pub fn PyObject_SelfIter(o: *O) callconv(.c) *O {
        P.incref(o);
        return o;
    }
    pub fn PyObject_ClearWeakRefs(o: *O) callconv(.c) void {
        _ = o;
    }
    pub fn _PyType_Name(t: *P.Type) callconv(.c) [*:0]const u8 {
        const full = std.mem.span(t.name);
        return @ptrCast(full[if (std.mem.lastIndexOfScalar(u8, full, '.')) |i| i + 1 else 0..].ptr);
    }
    pub fn PyDict_GetItemRef(o: *O, k: *O, out: *?*O) callconv(.c) c_int {
        const v = PyDict_GetItem(o, k) orelse {
            out.* = null;
            return 0;
        };
        P.incref(v);
        out.* = v;
        return 1;
    }
    pub fn PyDict_GetItemStringRef(o: *O, k: [*:0]const u8, out: *?*O) callconv(.c) c_int {
        const ko = P.newStr(std.mem.span(k));
        defer P.decref(ko);
        return PyDict_GetItemRef(o, ko, out);
    }
    pub fn PyDict_Clear(o: *O) callconv(.c) void {
        const d = P.dictOf(o) orelse return;
        for (d.keys.items) |x| P.decref(x);
        for (d.vals.items) |x| P.decref(x);
        d.keys.clearRetainingCapacity();
        defer d.sync();
        d.vals.clearRetainingCapacity();
    }
    pub fn PyDict_Copy(o: *O) callconv(.c) ?*O {
        const d = P.dictOf(o) orelse return null;
        const r = P.newDict();
        for (d.keys.items, d.vals.items) |k, v| P.dictSet(P.dictOf(r).?, k, v);
        return r;
    }
    pub fn PyDict_SetDefaultRef(o: *O, k: *O, dflt: *O, out: ?*?*O) callconv(.c) c_int {
        const d = P.dictOf(o) orelse return -1;
        if (P.dictFind(d, k)) |i| {
            if (out) |op| {
                P.incref(d.vals.items[i]);
                op.* = d.vals.items[i];
            }
            return 1;
        }
        P.dictSet(d, k, dflt);
        if (out) |op| {
            P.incref(dflt);
            op.* = dflt;
        }
        return 0;
    }
    pub fn PyErr_SetFromErrno(t: *O) callconv(.c) ?*O {
        const e = std.c._errno().*;
        P.setErr(excType(t), std.fmt.allocPrint(P.A, "[Errno {d}]", .{e}) catch "OSError");
        return null;
    }
    pub fn PyUnicode_FromOrdinal(c: c_int) callconv(.c) ?*O {
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(@intCast(c), &buf) catch return null;
        return P.newStr(buf[0..n]);
    }
    pub fn PyUnicode_Substring(o: *O, a: isize, b: isize) callconv(.c) ?*O {
        const sv = P.strOf(o) orelse return null;
        // Por puntos de código.
        var it = std.unicode.Utf8View.initUnchecked(sv).iterator();
        var i: isize = 0;
        var lo: usize = sv.len;
        var hi: usize = sv.len;
        var pos: usize = 0;
        while (true) {
            if (i == a) lo = pos;
            if (i == b) {
                hi = pos;
                break;
            }
            const cp = it.nextCodepointSlice() orelse break;
            pos += cp.len;
            i += 1;
        }
        if (lo > hi) lo = hi;
        return P.newStr(sv[lo..hi]);
    }
    pub fn PyUnicode_DecodeASCII(s: [*]const u8, n: isize, errors: ?[*:0]const u8) callconv(.c) *O {
        _ = errors;
        return P.newStr(s[0..@intCast(n)]);
    }
    pub fn PyUnicode_AsASCIIString(o: *O) callconv(.c) ?*O {
        return PyUnicode_AsUTF8String(o);
    }
    pub fn PyFloat_FromString(o: *O) callconv(.c) ?*O {
        const sv = P.strOf(o) orelse return null;
        const v = std.fmt.parseFloat(f64, std.mem.trim(u8, sv, " \t\n")) catch {
            P.setErr(&P.exc_types[2], std.fmt.allocPrint(P.A, "could not convert string to float: '{s}'", .{sv}) catch "ValueError");
            return null;
        };
        return P.newFloat(v);
    }
    pub fn PyLong_FromString(s: [*:0]const u8, end: ?*[*:0]const u8, base: c_int) callconv(.c) ?*O {
        const txt = std.mem.span(s);
        if (end) |e| e.* = s + txt.len;
        const v = __zy_parse_int(std.mem.trim(u8, txt, " \t\n"), @intCast(if (base == 0) 10 else base)) orelse {
            P.setErr(&P.exc_types[2], std.fmt.allocPrint(P.A, "invalid literal for int() with base {d}: '{s}'", .{ base, txt }) catch "ValueError");
            return null;
        };
        return P.fromZy(ZyAny.from(v));
    }

