    // ── búfer (`bytes`) ────────────────────────────────────────────────
    pub const Buffer = extern struct {
        buf: ?*anyopaque,
        obj: ?*O,
        len: isize,
        itemsize: isize,
        readonly: c_int,
        ndim: c_int,
        format: ?[*:0]const u8,
        shape: ?*isize,
        strides: ?*isize,
        suboffsets: ?*isize,
        internal: ?*anyopaque,
    };
    pub fn PyObject_GetBuffer(o: *O, view: *Buffer, flags: c_int) callconv(.c) c_int {
        _ = flags;
        if (P.kindOf(o) == .bytes or P.kindOf(o) == .str) {
            const sv = P.strOf(o).?;
            P.incref(o);
            view.* = .{ .buf = @ptrCast(@constCast(sv.ptr)), .obj = o, .len = @intCast(sv.len), .itemsize = 1, .readonly = 1, .ndim = 1, .format = "B", .shape = &view.len, .strides = &view.itemsize, .suboffsets = null, .internal = null };
            return 0;
        }
        P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "a bytes-like object is required, not '{s}'", .{o.typ.?.name}) catch "TypeError");
        return -1;
    }
    pub fn PyBuffer_Release(view: *Buffer) callconv(.c) void {
        P.decref(view.obj);
        view.obj = null;
    }

    // ── escritor de bytes interno (`_PyBytesWriter`) ──────────────────
    // La estructura la reserva quien llama (con un búfer pequeño adentro);
    // aquí se usan sus dos primeros campos: el búfer propio y su tamaño.
    pub const BytesWriter = extern struct { buffer: ?[*]u8, allocated: isize, min_size: isize };
    pub fn _PyBytesWriter_Init(w: *BytesWriter) callconv(.c) void {
        w.* = .{ .buffer = null, .allocated = 0, .min_size = 0 };
    }
    fn bwGrow(w: *BytesWriter, need: usize) ?[*]u8 {
        if (need <= @as(usize, @intCast(w.allocated)) and w.buffer != null) return w.buffer;
        const cap = @max(need, @as(usize, @intCast(w.allocated)) * 2, 16);
        const nb = std.c.realloc(w.buffer, cap) orelse {
            _ = PyErr_NoMemory();
            return null;
        };
        w.buffer = @ptrCast(nb);
        w.allocated = @intCast(cap);
        return w.buffer;
    }
    pub fn _PyBytesWriter_Alloc(w: *BytesWriter, size: isize) callconv(.c) ?[*]u8 {
        w.min_size = size;
        return bwGrow(w, @intCast(size));
    }
    pub fn _PyBytesWriter_Prepare(w: *BytesWriter, str: [*]u8, size: isize) callconv(.c) ?[*]u8 {
        const pos = @intFromPtr(str) - @intFromPtr(w.buffer.?);
        const b = bwGrow(w, pos + @as(usize, @intCast(size))) orelse return null;
        return b + pos;
    }
    pub fn _PyBytesWriter_Resize(w: *BytesWriter, str: [*]u8, size: isize) callconv(.c) ?[*]u8 {
        const pos = @intFromPtr(str) - @intFromPtr(w.buffer.?);
        const b = bwGrow(w, @intCast(size)) orelse return null;
        return b + pos;
    }
    pub fn _PyBytesWriter_WriteBytes(w: *BytesWriter, str: [*]u8, bytes: [*]const u8, size: isize) callconv(.c) ?[*]u8 {
        const p = _PyBytesWriter_Prepare(w, str, size) orelse return null;
        @memcpy(p[0..@intCast(size)], bytes[0..@intCast(size)]);
        return p + @as(usize, @intCast(size));
    }
    pub fn _PyBytesWriter_Finish(w: *BytesWriter, str: [*]u8) callconv(.c) ?*O {
        const start = w.buffer orelse return P.newBytes("");
        const n = @intFromPtr(str) - @intFromPtr(start);
        const r = P.newBytes(start[0..n]);
        _PyBytesWriter_Dealloc(w);
        return r;
    }
    pub fn _PyBytesWriter_Dealloc(w: *BytesWriter) callconv(.c) void {
        if (w.buffer) |b| std.c.free(b);
        w.buffer = null;
        w.allocated = 0;
    }
    /// `bytes.hex(sep, bytes_per_sep)`.
    pub fn _Py_strhex_bytes_with_sep(buf: [*]const u8, n: isize, sep: ?*O, per: c_int) callconv(.c) ?*O {
        const src = buf[0..@intCast(n)];
        var out: std.ArrayListUnmanaged(u8) = .empty;
        defer out.deinit(P.A);
        const sp: ?u8 = if (sep) |so| (if (P.strOf(so)) |t| (if (t.len == 1) t[0] else null) else null) else null;
        const g: usize = @intCast(@abs(per));
        const hex = "0123456789abcdef";
        for (src, 0..) |c, i| {
            if (sp != null and g > 0 and i > 0) {
                const cut = if (per > 0) (src.len - i) % g == 0 else i % g == 0;
                if (cut) out.append(P.A, sp.?) catch return null;
            }
            out.appendSlice(P.A, &.{ hex[c >> 4], hex[c & 15] }) catch return null;
        }
        return P.newBytes(out.items);
    }
    pub fn _Py_strhex_with_sep(buf: [*]const u8, n: isize, sep: ?*O, per: c_int) callconv(.c) ?*O {
        const b = _Py_strhex_bytes_with_sep(buf, n, sep, per) orelse return null;
        defer P.decref(b);
        return P.newStr(P.strOf(b).?);
    }
    pub fn _Py_strhex(buf: [*]const u8, n: isize) callconv(.c) ?*O {
        return _Py_strhex_with_sep(buf, n, null, 0);
    }

    // ── floats empaquetados, complejos, una sola vez ───────────────────
    pub fn PyFloat_Pack2(x: f64, p: [*]u8, le: c_int) callconv(.c) c_int {
        std.mem.writeInt(u16, p[0..2], @bitCast(@as(f16, @floatCast(x))), if (le != 0) .little else .big);
        return 0;
    }
    pub fn PyFloat_Pack4(x: f64, p: [*]u8, le: c_int) callconv(.c) c_int {
        const y: f32 = @floatCast(x);
        if (std.math.isInf(y) and !std.math.isInf(x)) {
            P.setErr(&P.exc_types[13], "float too large to pack with f format");
            return -1;
        }
        std.mem.writeInt(u32, p[0..4], @bitCast(y), if (le != 0) .little else .big);
        return 0;
    }
    pub fn PyFloat_Pack8(x: f64, p: [*]u8, le: c_int) callconv(.c) c_int {
        std.mem.writeInt(u64, p[0..8], @bitCast(x), if (le != 0) .little else .big);
        return 0;
    }
    pub fn PyFloat_Unpack2(p: [*]const u8, le: c_int) callconv(.c) f64 {
        return @as(f16, @bitCast(std.mem.readInt(u16, p[0..2], if (le != 0) .little else .big)));
    }
    pub fn PyFloat_Unpack4(p: [*]const u8, le: c_int) callconv(.c) f64 {
        return @as(f32, @bitCast(std.mem.readInt(u32, p[0..4], if (le != 0) .little else .big)));
    }
    pub fn PyFloat_Unpack8(p: [*]const u8, le: c_int) callconv(.c) f64 {
        return @bitCast(std.mem.readInt(u64, p[0..8], if (le != 0) .little else .big));
    }
    pub const Complex = extern struct { real: f64, imag: f64 };
    pub fn PyComplex_AsCComplex(o: *O) callconv(.c) Complex {
        return .{ .real = PyFloat_AsDouble(o), .imag = 0 };
    }
    pub fn PyComplex_FromDoubles(re: f64, im: f64) callconv(.c) ?*O {
        if (im != 0) {
            P.setErr(&P.exc_types[3], "complex numbers are not supported by the Zython C-API");
            return null;
        }
        return P.newFloat(re);
    }
    pub fn PyComplex_RealAsDouble(o: *O) callconv(.c) f64 {
        return PyFloat_AsDouble(o);
    }
    pub fn PyComplex_ImagAsDouble(o: *O) callconv(.c) f64 {
        _ = o;
        return 0;
    }
    /// `_PyOnceFlag`: 0 sin hacer, 4 hecho.
    pub fn _PyOnceFlag_CallOnceSlow(flag: *u8, f: *const fn (?*anyopaque) callconv(.c) c_int, arg: ?*anyopaque) callconv(.c) c_int {
        if (@atomicLoad(u8, flag, .acquire) == 4) return 0;
        const r = f(arg);
        if (r == 0) @atomicStore(u8, flag, 4, .release);
        return r;
    }
    pub fn PyByteArray_FromStringAndSize(s: ?[*]const u8, n: isize) callconv(.c) ?*O {
        return PyBytes_FromStringAndSize(s, n);
    }

