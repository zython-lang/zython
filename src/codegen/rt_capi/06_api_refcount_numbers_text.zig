// ── la API que exporta el ejecutable ──────────────────────────────────
const __zy_capi_exports = struct {
    const P = __ZyPy;
    const O = P.Obj;

    // Recuento de referencias.
    pub fn _Py_IncRef(o: ?*O) callconv(.c) void {
        P.incref(o);
    }
    pub fn _Py_DecRef(o: ?*O) callconv(.c) void {
        P.decref(o);
    }
    pub fn _Py_Dealloc(o: *O) callconv(.c) void {
        P.dealloc(o);
    }
    pub fn Py_NewRef(o: *O) callconv(.c) *O {
        P.incref(o);
        return o;
    }
    pub fn Py_XNewRef(o: ?*O) callconv(.c) ?*O {
        P.incref(o);
        return o;
    }
    pub fn Py_GetConstantBorrowed(k: c_uint) callconv(.c) ?*O {
        return switch (k) {
            0 => P.obj(&P.none_obj),
            1 => P.obj(&P.false_obj),
            2 => P.obj(&P.true_obj),
            else => P.obj(&P.none_obj),
        };
    }
    pub fn Py_GetConstant(k: c_uint) callconv(.c) ?*O {
        const o = Py_GetConstantBorrowed(k);
        P.incref(o);
        return o;
    }
    pub fn Py_IsNone(o: *O) callconv(.c) c_int {
        return @intFromBool(o == P.obj(&P.none_obj));
    }
    pub fn Py_IsTrue(o: *O) callconv(.c) c_int {
        return @intFromBool(o == P.obj(&P.true_obj));
    }
    pub fn Py_IsFalse(o: *O) callconv(.c) c_int {
        return @intFromBool(o == P.obj(&P.false_obj));
    }
    pub fn Py_Is(a: *O, b: *O) callconv(.c) c_int {
        return @intFromBool(a == b);
    }

    // Enteros.
    pub fn PyLong_FromLong(v: c_long) callconv(.c) *O {
        return P.newInt(v);
    }
    pub fn PyLong_FromLongLong(v: c_longlong) callconv(.c) *O {
        return P.newInt(v);
    }
    pub fn PyLong_FromSsize_t(v: isize) callconv(.c) *O {
        return P.newInt(v);
    }
    pub fn PyLong_FromSize_t(v: usize) callconv(.c) *O {
        return P.fromZy(ZyAny.from(__zy_zint(v)));
    }
    pub fn PyLong_FromUnsignedLong(v: c_ulong) callconv(.c) *O {
        return P.fromZy(ZyAny.from(__zy_zint(v)));
    }
    pub fn PyLong_FromUnsignedLongLong(v: c_ulonglong) callconv(.c) *O {
        return P.fromZy(ZyAny.from(__zy_zint(v)));
    }
    pub fn PyLong_FromDouble(v: f64) callconv(.c) *O {
        return P.newInt(@intFromFloat(@trunc(v)));
    }
    fn asI64(o: *O) ?i64 {
        if (!P.isBox(o)) {
            // Un objeto de la extensión con `__index__`/`__int__`.
            if (o.typ.?.as_number) |nm| if (nm.index orelse nm.int) |f| {
                const r = f(o) orelse return null;
                defer P.decref(r);
                return asI64(r);
            };
            P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "'{s}' object cannot be interpreted as an integer", .{o.typ.?.name}) catch "TypeError");
            return null;
        }
        const kd = P.kindOf(o).?;
        if (kd == .float) {
            P.setErr(&P.exc_types[3], "'float' object cannot be interpreted as an integer");
            return null;
        }
        if (kd != .int and kd != .boolean and kd != .big) {
            P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "'{s}' object cannot be interpreted as an integer", .{o.typ.?.name}) catch "TypeError");
            return null;
        }
        const b = P.bx(o);
        switch (b.kind) {
            .int, .boolean => return b.i,
            .big => {
                P.setErr(&P.exc_types[13], "Python int too large to convert to C long");
                return null;
            },
            .float => {
                P.setErr(&P.exc_types[3], "'float' object cannot be interpreted as an integer");
                return null;
            },
            else => {
                P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "'{s}' object cannot be interpreted as an integer", .{o.typ.?.name}) catch "TypeError");
                return null;
            },
        }
    }
    pub fn PyLong_AsLong(o: *O) callconv(.c) c_long {
        return asI64(o) orelse -1;
    }
    pub fn PyLong_AsLongLong(o: *O) callconv(.c) c_longlong {
        return asI64(o) orelse -1;
    }
    pub fn PyLong_AsSsize_t(o: *O) callconv(.c) isize {
        return asI64(o) orelse -1;
    }
    pub fn PyLong_AsSize_t(o: *O) callconv(.c) usize {
        const v = asI64(o) orelse return std.math.maxInt(usize);
        if (v < 0) {
            P.setErr(&P.exc_types[13], "can't convert negative value to size_t");
            return std.math.maxInt(usize);
        }
        return @intCast(v);
    }
    pub fn PyLong_AsUnsignedLong(o: *O) callconv(.c) c_ulong {
        const v = asI64(o) orelse return std.math.maxInt(c_ulong);
        return @bitCast(v);
    }
    pub fn PyLong_AsUnsignedLongLong(o: *O) callconv(.c) c_ulonglong {
        const v = asI64(o) orelse return std.math.maxInt(c_ulonglong);
        return @bitCast(v);
    }
    pub fn PyLong_AsLongAndOverflow(o: *O, ovf: *c_int) callconv(.c) c_long {
        ovf.* = 0;
        const b = P.bx(o);
        if (P.kindOf(o) == .big) {
            ovf.* = if (b.s.?[0] == '-') -1 else 1;
            return -1;
        }
        return asI64(o) orelse -1;
    }
    pub fn PyLong_AsDouble(o: *O) callconv(.c) f64 {
        const b = P.bx(o);
        if (P.kindOf(o) == .big) return std.fmt.parseFloat(f64, b.s.?[0..b.n]) catch 0;
        return @floatFromInt(asI64(o) orelse return -1);
    }
    pub fn PyBool_FromLong(v: c_long) callconv(.c) *O {
        const o = P.obj(if (v != 0) &P.true_obj else &P.false_obj);
        P.incref(o);
        return o;
    }

    // Floats.
    pub fn PyFloat_FromDouble(v: f64) callconv(.c) *O {
        return P.newFloat(v);
    }
    pub fn PyFloat_AsDouble(o: *O) callconv(.c) f64 {
        if (!P.isBox(o)) {
            if (o.typ.?.as_number) |nm| if (nm.float) |f| {
                const r = f(o) orelse return -1;
                defer P.decref(r);
                return PyFloat_AsDouble(r);
            };
            P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "must be real number, not {s}", .{o.typ.?.name}) catch "TypeError");
            return -1;
        }
        if (P.kindOf(o) == .float) return P.floatVal(o);
        const b = P.bx(o);
        if (P.kindOf(o) == .tuple or P.kindOf(o) == .list or P.kindOf(o) == .bytes or P.kindOf(o) == .str) {
            P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "must be real number, not {s}", .{o.typ.?.name}) catch "TypeError");
            return -1;
        }
        return switch (b.kind) {
            .int, .boolean => @floatFromInt(b.i),
            .big => std.fmt.parseFloat(f64, b.s.?[0..b.n]) catch 0,
            else => blk: {
                P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "must be real number, not {s}", .{o.typ.?.name}) catch "TypeError");
                break :blk -1;
            },
        };
    }

    // Textos.
    pub fn PyUnicode_FromString(s: [*:0]const u8) callconv(.c) *O {
        return P.newStr(std.mem.span(s));
    }
    pub fn PyUnicode_FromStringAndSize(s: ?[*]const u8, n: isize) callconv(.c) *O {
        if (s == null) return P.newStr("");
        return P.newStr(s.?[0..@intCast(n)]);
    }
    pub fn PyUnicode_DecodeUTF8(s: [*]const u8, n: isize, errors: ?[*:0]const u8) callconv(.c) *O {
        _ = errors;
        return P.newStr(s[0..@intCast(n)]);
    }
    pub fn PyUnicode_InternFromString(s: [*:0]const u8) callconv(.c) *O {
        return P.newStr(std.mem.span(s));
    }
    pub fn PyUnicode_AsUTF8AndSize(o: *O, size: ?*isize) callconv(.c) ?[*:0]const u8 {
        if (P.kindOf(o) != .str) {
            P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "bad argument type for built-in operation", .{}) catch "TypeError");
            return null;
        }
        const u = P.strOf(o).?;
        if (size) |sz| sz.* = @intCast(u.len);
        return @ptrCast(u.ptr);
    }
    pub fn PyUnicode_AsUTF8(o: *O) callconv(.c) ?[*:0]const u8 {
        return PyUnicode_AsUTF8AndSize(o, null);
    }
    pub fn PyUnicode_AsUTF8String(o: *O) callconv(.c) ?*O {
        const s = P.strOf(o) orelse return null;
        return P.newStrKind(.bytes, s);
    }
    pub fn PyUnicode_GetLength(o: *O) callconv(.c) isize {
        if (P.kindOf(o) == .str) return @as(*P.StrObj, @ptrCast(@alignCast(o))).length;
        P.setErr(&P.exc_types[3], "bad argument type for built-in operation");
        return -1;
    }
    pub fn PyUnicode_New(n: isize, maxchar: u32) callconv(.c) ?*O {
        return P.newStrRaw(@intCast(n), maxchar, 0);
    }
    pub fn PyUnicode_ReadChar(o: *O, i: isize) callconv(.c) u32 {
        const n = PyUnicode_GetLength(o);
        if (i < 0 or i >= n) {
            P.setErr(&P.exc_types[5], "string index out of range");
            return @bitCast(@as(i32, -1));
        }
        return P.strGet(o, @intCast(i));
    }
    pub fn PyUnicode_WriteChar(o: *O, i: isize, c: u32) callconv(.c) c_int {
        const n = PyUnicode_GetLength(o);
        if (i < 0 or i >= n) {
            P.setErr(&P.exc_types[5], "string index out of range");
            return -1;
        }
        P.strPut(P.strData(o), P.strKind(o), @intCast(i), c);
        if (!P.strIsAscii(o)) {
            // El UTF-8 guardado ya no vale: se rehace al leerlo.
            const sc: *P.StrCompact = @ptrCast(@alignCast(o));
            if (sc.a.pad == 1) if (sc.utf8) |u| P.A.free(u[0..@as(usize, @intCast(sc.utf8_length)) + 1]);
            sc.a.pad = 0;
            sc.utf8 = null;
        }
        return 0;
    }
    /// Los caracteres como UCS4 en `buf` (con NUL al final si `copy_null`).
    pub fn PyUnicode_AsUCS4(o: *O, buf: [*]u32, buflen: isize, copy_null: c_int) callconv(.c) ?[*]u32 {
        const n: usize = @intCast(PyUnicode_GetLength(o));
        const need = n + @intFromBool(copy_null != 0);
        if (buflen < need) {
            P.setErr(&P.exc_types[2], "string is longer than the buffer");
            return null;
        }
        for (0..n) |i| buf[i] = P.strGet(o, i);
        if (copy_null != 0) buf[n] = 0;
        return buf;
    }
    pub fn PyUnicode_AsUCS4Copy(o: *O) callconv(.c) ?[*]u32 {
        const n: usize = @intCast(PyUnicode_GetLength(o));
        const m: [*]u32 = @ptrCast(@alignCast(std.c.malloc((n + 1) * 4) orelse return PyErr_NoMemory2()));
        return PyUnicode_AsUCS4(o, m, @intCast(n + 1), 1);
    }
    fn PyErr_NoMemory2() ?[*]u32 {
        _ = PyErr_NoMemory();
        return null;
    }
    pub fn PyUnicode_Concat(a: *O, b: *O) callconv(.c) ?*O {
        const x = P.strOf(a) orelse return null;
        const y = P.strOf(b) orelse return null;
        const m = std.mem.concat(P.A, u8, &.{ x, y }) catch return null;
        defer P.A.free(m);
        return P.newStr(m);
    }
    pub fn PyUnicode_Split(s: *O, sep: ?*O, maxsplit: isize) callconv(.c) ?*O {
        const zs = P.toZy(s);
        _ = maxsplit;
        const r = __zy_str_split(zs.str, if (sep) |sp| (P.strOf(sp) orelse "") else "");
        return P.fromZy(ZyAny.from(r));
    }
    pub fn PyUnicode_Join(sep: *O, seq: *O) callconv(.c) ?*O {
        const s = P.strOf(sep) orelse return null;
        const l = P.seqOf(seq) orelse return null;
        var out = std.ArrayList(u8).empty;
        defer out.deinit(P.A);
        for (l.items, 0..) |x, i| {
            if (i > 0) out.appendSlice(P.A, s) catch return null;
            out.appendSlice(P.A, P.strOf(x) orelse {
                P.setErr(&P.exc_types[3], "sequence item: expected str instance");
                return null;
            }) catch return null;
        }
        return P.newStr(out.items);
    }
    pub fn PyUnicode_Compare(a: *O, b: *O) callconv(.c) c_int {
        const x = P.strOf(a) orelse return -1;
        const y = P.strOf(b) orelse return -1;
        return switch (std.mem.order(u8, x, y)) {
            .lt => -1,
            .eq => 0,
            .gt => 1,
        };
    }
    pub fn PyUnicode_CompareWithASCIIString(a: *O, s: [*:0]const u8) callconv(.c) c_int {
        const x = P.strOf(a) orelse return -1;
        return switch (std.mem.order(u8, x, std.mem.span(s))) {
            .lt => -1,
            .eq => 0,
            .gt => 1,
        };
    }

    // Bytes.
    pub fn PyBytes_FromString(s: [*:0]const u8) callconv(.c) *O {
        return P.newStrKind(.bytes, std.mem.span(s));
    }
    pub fn PyBytes_FromStringAndSize(s: ?[*]const u8, n: isize) callconv(.c) *O {
        if (s == null) {
            // Sin datos: `n` bytes a cero que la extensión rellena.
            const m = std.c.calloc(1, @sizeOf(P.BytesObj) + @as(usize, @intCast(n)) + 1) orelse @panic("MemoryError");
            const bo: *P.BytesObj = @ptrCast(@alignCast(m));
            bo.* = .{ .h = .{ .refcnt = 1, .typ = &P.t_bytes }, .size = n, .shash = -1 };
            return &bo.h;
        }
        return P.newStrKind(.bytes, s.?[0..@intCast(n)]);
    }
    pub fn PyBytes_AsString(o: *O) callconv(.c) ?[*]u8 {
        if (P.kindOf(o) != .bytes) {
            P.setErr(&P.exc_types[3], "expected bytes");
            return null;
        }
        return P.bytesPtr(o);
    }
    pub fn PyBytes_Size(o: *O) callconv(.c) isize {
        if (P.kindOf(o) != .bytes) return -1;
        return @as(*P.BytesObj, @ptrCast(@alignCast(o))).size;
    }

