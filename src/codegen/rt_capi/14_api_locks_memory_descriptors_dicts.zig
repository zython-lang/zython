    // ── locks, memoria cruda, descriptores ─────────────────────────────
    /// `PyMutex`: un byte (0 libre, 1 tomado).
    pub fn PyMutex_Lock(m: *u8) callconv(.c) void {
        while (@cmpxchgWeak(u8, m, 0, 1, .acquire, .monotonic) != null) std.Thread.yield() catch {};
    }
    pub fn PyMutex_Unlock(m: *u8) callconv(.c) void {
        @atomicStore(u8, m, 0, .release);
    }
    pub fn PyThread_allocate_lock() callconv(.c) ?*anyopaque {
        const m = std.c.calloc(1, 8) orelse return null;
        return m;
    }
    pub fn PyThread_free_lock(l: ?*anyopaque) callconv(.c) void {
        std.c.free(l);
    }
    pub fn PyThread_acquire_lock(l: *anyopaque, wait: c_int) callconv(.c) c_int {
        const m: *u8 = @ptrCast(l);
        if (wait == 0) return @intFromBool(@cmpxchgStrong(u8, m, 0, 1, .acquire, .monotonic) == null);
        PyMutex_Lock(m);
        return 1;
    }
    pub fn PyThread_acquire_lock_timed(l: *anyopaque, us: c_longlong, intr: c_int) callconv(.c) c_int {
        _ = intr;
        return PyThread_acquire_lock(l, @intFromBool(us != 0));
    }
    pub fn PyThread_release_lock(l: *anyopaque) callconv(.c) void {
        PyMutex_Unlock(@ptrCast(l));
    }
    pub fn PyThread_get_thread_ident() callconv(.c) c_ulong {
        return @intCast(std.Thread.getCurrentId());
    }
    pub fn PyMem_RawMalloc(n: usize) callconv(.c) ?*anyopaque {
        return std.c.malloc(@max(n, 1));
    }
    pub fn PyMem_RawCalloc(k: usize, n: usize) callconv(.c) ?*anyopaque {
        return std.c.calloc(@max(k, 1), @max(n, 1));
    }
    pub fn PyMem_RawRealloc(p: ?*anyopaque, n: usize) callconv(.c) ?*anyopaque {
        return std.c.realloc(p, @max(n, 1));
    }
    pub fn PyMem_RawFree(p: ?*anyopaque) callconv(.c) void {
        std.c.free(p);
    }
    /// Cambia el tamaño de un `bytes` recién creado (solo lo tiene quien lo
    /// hizo): lo reubica y actualiza `*pv`.
    pub fn _PyBytes_Resize(pv: *?*O, n: isize) callconv(.c) c_int {
        const o = pv.* orelse return -1;
        const sz: usize = @intCast(n);
        const m = std.c.realloc(o, @sizeOf(P.BytesObj) + sz + 1) orelse {
            P.decref(o);
            pv.* = null;
            _ = PyErr_NoMemory();
            return -1;
        };
        const b: *P.BytesObj = @ptrCast(@alignCast(m));
        b.size = n;
        b.shash = -1;
        P.bytesPtr(&b.h)[sz] = 0;
        pv.* = &b.h;
        return 0;
    }
    pub fn PyObject_CheckBuffer(o: *O) callconv(.c) c_int {
        return @intFromBool(P.kindOf(o) == .bytes);
    }
    pub fn PyObject_AsFileDescriptor(o: *O) callconv(.c) c_int {
        if (asI64(o)) |v| {
            if (v < 0) {
                P.setErr(&P.exc_types[2], std.fmt.allocPrint(P.A, "file descriptor cannot be a negative integer ({d})", .{v}) catch "ValueError");
                return -1;
            }
            return @intCast(v);
        }
        P.clearErr();
        const r = PyObject_CallMethod0(o, "fileno") orelse return -1;
        defer P.decref(r);
        return @intCast(asI64(r) orelse return -1);
    }
    fn PyObject_CallMethod0(o: *O, name: [*:0]const u8) ?*O {
        const f = PyObject_GetAttrString(o, name) orelse return null;
        defer P.decref(f);
        return PyObject_CallObject(f, null);
    }
    pub fn PyErr_CheckSignals() callconv(.c) c_int {
        return 0;
    }
    pub fn PySys_Audit(ev: [*:0]const u8, fmt: ?[*:0]const u8, ...) callconv(.c) c_int {
        _ = ev;
        _ = fmt;
        return 0;
    }
    pub fn _PyLong_UnsignedLong_Converter(o: *O, out: *c_ulong) callconv(.c) c_int {
        var v: u64 = 0;
        if (_PyLong_UInt64_Converter(o, &v) == 0) return 0;
        out.* = @intCast(v);
        return 1;
    }
    pub fn _PyLong_UnsignedLongLong_Converter(o: *O, out: *c_ulonglong) callconv(.c) c_int {
        var v: u64 = 0;
        if (_PyLong_UInt64_Converter(o, &v) == 0) return 0;
        out.* = v;
        return 1;
    }
    pub fn _PyLong_UnsignedInt_Converter(o: *O, out: *c_uint) callconv(.c) c_int {
        var v: u64 = 0;
        if (_PyLong_UInt64_Converter(o, &v) == 0) return 0;
        out.* = @truncate(v);
        return 1;
    }

    // ── dicts, atributos opcionales, texto ─────────────────────────────
    pub fn PyDict_Pop(o: *O, k: *O, out: ?*?*O) callconv(.c) c_int {
        const d = P.dictOf(o) orelse return -1;
        const i = P.dictFind(d, k) orelse {
            if (out) |op| op.* = null;
            return 0;
        };
        const v = d.vals.items[i];
        P.decref(d.keys.orderedRemove(i));
        defer d.sync();
        _ = d.vals.orderedRemove(i);
        if (out) |op| op.* = v else P.decref(v);
        return 1;
    }
    pub fn PyDict_PopString(o: *O, k: [*:0]const u8, out: ?*?*O) callconv(.c) c_int {
        const ko = P.newStr(std.mem.span(k));
        defer P.decref(ko);
        return PyDict_Pop(o, ko, out);
    }
    pub fn PyNumber_Check(o: *O) callconv(.c) c_int {
        const k = P.kindOf(o) orelse return 0;
        return @intFromBool(k == .int or k == .big or k == .float or k == .boolean);
    }
    pub fn PyObject_GetOptionalAttr(o: *O, name: *O, out: *?*O) callconv(.c) c_int {
        const r = PyObject_GetAttr(o, name);
        out.* = r;
        if (r != null) return 1;
        if (P.err_type == &P.exc_types[10]) {
            P.clearErr();
            return 0;
        }
        return -1;
    }
    pub fn PyObject_GetOptionalAttrString(o: *O, name: [*:0]const u8, out: *?*O) callconv(.c) c_int {
        const n = P.newStr(std.mem.span(name));
        defer P.decref(n);
        return PyObject_GetOptionalAttr(o, n, out);
    }
    pub fn PyObject_VectorcallDict(f: *O, args: ?[*]const *O, nargsf: usize, kw: ?*O) callconv(.c) ?*O {
        const n = nargsf & ~(@as(usize, 1) << 63);
        const t = P.newTupleCap(0, n);
        defer P.decref(t);
        if (args) |a| for (a[0..n]) |x| {
            P.incref(x);
            P.seqPush(t, x);
        };
        return PyObject_Call(f, t, kw);
    }
    /// Posición del carácter `ch` en `o[a:b]` (-1 si no está).
    pub fn PyUnicode_FindChar(o: *O, ch: u32, a: isize, b: isize, dir: c_int) callconv(.c) isize {
        const sv = P.strOf(o) orelse return -2;
        var cps: std.ArrayListUnmanaged(u21) = .empty;
        defer cps.deinit(P.A);
        var it = std.unicode.Utf8View.initUnchecked(sv).iterator();
        while (it.nextCodepoint()) |c| cps.append(P.A, c) catch return -2;
        const n: isize = @intCast(cps.items.len);
        const lo: usize = @intCast(std.math.clamp(a, 0, n));
        const hi: usize = @intCast(std.math.clamp(b, 0, n));
        if (lo >= hi) return -1;
        if (dir > 0) {
            for (lo..hi) |i| if (cps.items[i] == ch) return @intCast(i);
        } else {
            var i = hi;
            while (i > lo) {
                i -= 1;
                if (cps.items[i] == ch) return @intCast(i);
            }
        }
        return -1;
    }
    /// Texto desde un arreglo de 1, 2 o 4 bytes por carácter.
    pub fn PyUnicode_FromKindAndData(kind: c_int, data: *const anyopaque, n: isize) callconv(.c) ?*O {
        var out: std.ArrayListUnmanaged(u8) = .empty;
        defer out.deinit(P.A);
        const cnt: usize = @intCast(n);
        for (0..cnt) |i| {
            const c: u32 = switch (kind) {
                1 => @as([*]const u8, @ptrCast(data))[i],
                2 => @as([*]const u16, @ptrCast(@alignCast(data)))[i],
                else => @as([*]const u32, @ptrCast(@alignCast(data)))[i],
            };
            var buf: [4]u8 = undefined;
            const k = std.unicode.utf8Encode(@intCast(c), &buf) catch return null;
            out.appendSlice(P.A, buf[0..k]) catch return null;
        }
        return P.newStr(out.items);
    }
    pub fn PyUnicode_FromObject(o: *O) callconv(.c) ?*O {
        if (P.strOf(o) != null and P.kindOf(o) == .str) {
            P.incref(o);
            return o;
        }
        P.setErr(&P.exc_types[3], "Can't convert object to str implicitly");
        return null;
    }

