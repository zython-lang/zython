    // ── funciones variádicas ───────────────────────────────────────────
    const VaList = std.builtin.VaList;
    /// The next variadic argument as a `T`, from a function that is not
    /// itself variadic (Zig reads a `va_list` only in C calling convention).
    fn vaArg(ap: *VaList, comptime T: type) T {
        return struct {
            fn get(a: *VaList) callconv(.c) T {
                return @cVaArg(a, T);
            }
        }.get(ap);
    }

    /// `PyArg_Parse*`: la cadena de formato sobre los argumentos (posición y
    /// nombre). 1 si todo fue bien; 0 con el error puesto.
    fn parseArgs(items: []const *O, kw: ?*O, names: ?[*]const ?[*:0]const u8, fmt_z: [*:0]const u8, ap: *VaList) c_int {
        const fmt = std.mem.span(fmt_z);
        // El nombre de la función (tras `:`) para los mensajes.
        var fname: []const u8 = "function";
        var end = fmt.len;
        if (std.mem.indexOfAny(u8, fmt, ":;")) |k| {
            end = k;
            if (fmt[k] == ':') fname = fmt[k + 1 ..];
        }
        var optional = false;
        var unit: usize = 0; // qué argumento es (para los nombres)
        var i: usize = 0;
        var nreq: usize = 0;
        var ntot: usize = 0;
        {
            // Contar los obligatorios y el total (para los mensajes).
            var opt = false;
            for (fmt[0..end], 0..) |ch, ci| switch (ch) {
                '|' => opt = true,
                '$', '#', '!', '&', '*' => {},
                // (`es`, `et`: one unit.)
                's', 't' => if (!(ci > 0 and fmt[ci - 1] == 'e')) {
                    ntot += 1;
                    if (!opt) nreq += 1;
                },
                else => {
                    ntot += 1;
                    if (!opt) nreq += 1;
                },
            };
        }
        if (items.len > ntot) {
            P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "{s}() takes at most {d} argument{s} ({d} given)", .{ fname, ntot, if (ntot == 1) "" else "s", items.len }) catch "TypeError");
            return 0;
        }
        while (i < end) : (i += 1) {
            const ch = fmt[i];
            switch (ch) {
                '|' => {
                    optional = true;
                    continue;
                },
                '$' => continue,
                else => {},
            }
            // El valor de esta unidad: por posición o por nombre.
            var val: ?*O = null;
            if (unit < items.len) {
                val = items[unit];
            } else if (kw != null and names != null) {
                if (names.?[unit]) |nm| val = PyDict_GetItemString(kw.?, nm);
            }
            if (val == null and !optional) {
                if (names) |ns| if (ns[unit]) |nm| {
                    P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "{s}() missing required argument '{s}' (pos {d})", .{ fname, nm, unit + 1 }) catch "TypeError");
                    return 0;
                };
                P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "{s}() takes {s} {d} argument{s} ({d} given)", .{ fname, if (nreq == ntot) "exactly" else "at least", nreq, if (nreq == 1) "" else "s", items.len }) catch "TypeError");
                return 0;
            }
            unit += 1;
            const hash = i + 1 < end and fmt[i + 1] == '#';
            switch (ch) {
                'i', 'b', 'h', 'B', 'H', 'I', 'l', 'k', 'n', 'L', 'K' => {
                    const p = vaArg(ap, *anyopaque);
                    if (val) |v| {
                        const x = asI64(v) orelse return 0;
                        switch (ch) {
                            'i' => @as(*c_int, @ptrCast(@alignCast(p))).* = @truncate(x),
                            'I' => @as(*c_uint, @ptrCast(@alignCast(p))).* = @truncate(@as(u64, @bitCast(x))),
                            'b', 'B' => @as(*u8, @ptrCast(p)).* = @truncate(@as(u64, @bitCast(x))),
                            'h' => @as(*i16, @ptrCast(@alignCast(p))).* = @truncate(x),
                            'H' => @as(*u16, @ptrCast(@alignCast(p))).* = @truncate(@as(u64, @bitCast(x))),
                            'l', 'n', 'L' => @as(*i64, @ptrCast(@alignCast(p))).* = x,
                            else => @as(*u64, @ptrCast(@alignCast(p))).* = @bitCast(x),
                        }
                    }
                },
                'd', 'f' => {
                    const p = vaArg(ap, *anyopaque);
                    if (val) |v| {
                        const x = PyFloat_AsDouble(v);
                        if (x == -1 and P.err_type != null) return 0;
                        if (ch == 'd') @as(*f64, @ptrCast(@alignCast(p))).* = x else @as(*f32, @ptrCast(@alignCast(p))).* = @floatCast(x);
                    }
                },
                'p' => {
                    const p = vaArg(ap, *c_int);
                    if (val) |v| p.* = PyObject_IsTrue(v);
                },
                's', 'z', 'y' => {
                    const p = vaArg(ap, *?[*:0]const u8);
                    const lp: ?*isize = if (hash) vaArg(ap, *isize) else null;
                    if (val) |v| {
                        if (ch == 'z' and v == P.obj(&P.none_obj)) {
                            p.* = null;
                            if (lp) |l| l.* = 0;
                        } else {
                            const want: P.Kind = if (ch == 'y') .bytes else .str;
                            if (P.kindOf(v) != want) {
                                P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "{s}() argument {d} must be {s}, not {s}", .{ fname, unit, if (ch == 'y') "bytes" else "str", v.typ.?.name }) catch "TypeError");
                                return 0;
                            }
                            const sv = P.strOf(v).?;
                            p.* = @ptrCast(sv.ptr);
                            if (lp) |l| l.* = @intCast(sv.len);
                        }
                    }
                    if (hash) i += 1;
                },
                // `es`/`et` (`es#`/`et#`): the text encoded (UTF-8, the only
                // encoding Zython keeps), in a buffer of PyMem_Malloc's the
                // caller frees, or the caller's own with its size; `et` takes
                // bytes as they are.
                'e' => {
                    const kind_ch: u8 = if (i + 1 < end) fmt[i + 1] else 0;
                    const ehash = i + 2 < end and fmt[i + 2] == '#';
                    _ = vaArg(ap, ?[*:0]const u8); // the encoding
                    const bp = vaArg(ap, *?[*]u8);
                    const lp: ?*isize = if (ehash) vaArg(ap, *isize) else null;
                    if (val) |v| {
                        const k = P.kindOf(v);
                        if (!(k == .str or (kind_ch == 't' and k == .bytes))) {
                            P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "{s}() argument {d} must be str, not {s}", .{ fname, unit, v.typ.?.name }) catch "TypeError");
                            return 0;
                        }
                        const sv = P.strOf(v).?;
                        if (lp != null and bp.* != null) {
                            // The caller's buffer, NUL included.
                            if (@as(usize, @intCast(lp.?.*)) < sv.len + 1) {
                                P.setErr(&P.exc_types[3], "encoded string too long");
                                return 0;
                            }
                            @memcpy(bp.*.?[0..sv.len], sv);
                            bp.*.?[sv.len] = 0;
                        } else {
                            const m: [*]u8 = @ptrCast(PyMem_Malloc(sv.len + 1) orelse return 0);
                            @memcpy(m[0..sv.len], sv);
                            m[sv.len] = 0;
                            bp.* = m;
                        }
                        if (lp) |l| l.* = @intCast(sv.len);
                    }
                    i += if (ehash) 2 else 1;
                },
                'U', 'S', 'Y' => {
                    const p = vaArg(ap, *?*O);
                    if (val) |v| p.* = v;
                },
                'O' => {
                    if (i + 1 < end and fmt[i + 1] == '!') {
                        const t = vaArg(ap, *P.Type);
                        const p = vaArg(ap, *?*O);
                        if (val) |v| {
                            if (PyType_IsSubtype(v.typ.?, t) == 0) {
                                P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "{s}() argument {d} must be {s}, not {s}", .{ fname, unit, t.name, v.typ.?.name }) catch "TypeError");
                                return 0;
                            }
                            p.* = v;
                        }
                        i += 1;
                    } else if (i + 1 < end and fmt[i + 1] == '&') {
                        const conv = vaArg(ap, *const fn (?*O, ?*anyopaque) callconv(.c) c_int);
                        const addr = vaArg(ap, ?*anyopaque);
                        if (val) |v| if (conv(v, addr) == 0) return 0;
                        i += 1;
                    } else {
                        const p = vaArg(ap, *?*O);
                        if (val) |v| p.* = v;
                    }
                },
                'c' => {
                    const p = vaArg(ap, *u8);
                    if (val) |v| p.* = (P.strOf(v) orelse @as([]const u8, "\x00"))[0];
                },
                'C' => {
                    const p = vaArg(ap, *c_int);
                    if (val) |v| {
                        const sv = P.strOf(v) orelse @as([]const u8, "\x00");
                        p.* = std.unicode.utf8Decode(sv[0..(std.unicode.utf8ByteSequenceLength(sv[0]) catch 1)]) catch sv[0];
                    }
                },
                else => {
                    P.setErr(&P.exc_types[21], std.fmt.allocPrint(P.A, "PyArg_Parse: format '{c}' not supported by Zython", .{ch}) catch "SystemError");
                    return 0;
                },
            }
        }
        return 1;
    }

    pub fn PyArg_ParseTuple(args: *O, fmt: [*:0]const u8, ...) callconv(.c) c_int {
        var ap = @cVaStart();
        defer @cVaEnd(&ap);
        const l = P.seqOf(args) orelse return 0;
        return parseArgs(l.items, null, null, fmt, &ap);
    }
    pub fn PyArg_Parse(arg: *O, fmt: [*:0]const u8, ...) callconv(.c) c_int {
        var ap = @cVaStart();
        defer @cVaEnd(&ap);
        const one = [_]*O{arg};
        return parseArgs(&one, null, null, fmt, &ap);
    }
    pub fn PyArg_ParseTupleAndKeywords(args: *O, kw: ?*O, fmt: [*:0]const u8, names: [*]const ?[*:0]const u8, ...) callconv(.c) c_int {
        var ap = @cVaStart();
        defer @cVaEnd(&ap);
        const l = P.seqOf(args) orelse return 0;
        return parseArgs(l.items, kw, names, fmt, &ap);
    }
    pub fn PyArg_UnpackTuple(args: *O, name: [*:0]const u8, min: isize, max: isize, ...) callconv(.c) c_int {
        var ap = @cVaStart();
        defer @cVaEnd(&ap);
        const l = P.seqOf(args) orelse return 0;
        const n: isize = @intCast(l.items.len);
        if (n < min or n > max) {
            P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "{s} expected {s} {d} argument{s}, got {d}", .{ name, if (n < min) "at least" else "at most", if (n < min) min else max, if ((if (n < min) min else max) == 1) "" else "s", n }) catch "TypeError");
            return 0;
        }
        var k: isize = 0;
        while (k < max) : (k += 1) {
            const p = @cVaArg(&ap, *?*O);
            if (k < n) p.* = l.items[@intCast(k)];
        }
        return 1;
    }

    /// `Py_BuildValue`: una unidad (o una colección entre paréntesis).
    fn build1(fmt: []const u8, i: *usize, ap: *VaList) ?*O {
        while (i.* < fmt.len and (fmt[i.*] == ' ' or fmt[i.*] == ',' or fmt[i.*] == ':' or fmt[i.*] == '\t')) i.* += 1;
        if (i.* >= fmt.len) return null;
        const ch = fmt[i.*];
        i.* += 1;
        const hash = i.* < fmt.len and fmt[i.*] == '#';
        switch (ch) {
            'i', 'b', 'h', 'B', 'H', 'C' => return P.newInt(vaArg(ap, c_int)),
            'I' => return P.newInt(vaArg(ap, c_uint)),
            'l', 'n', 'L' => return P.newInt(vaArg(ap, i64)),
            'k', 'K' => return PyLong_FromUnsignedLongLong(vaArg(ap, u64)),
            'c' => {
                const c: u8 = @truncate(@as(c_uint, @bitCast(vaArg(ap, c_int))));
                return P.newStrKind(.bytes, &.{c});
            },
            'd', 'f' => return P.newFloat(vaArg(ap, f64)),
            'p' => return PyBool_FromLong(vaArg(ap, c_int)),
            's', 'z', 'U', 'y' => {
                const p = vaArg(ap, ?[*:0]const u8);
                const n: ?isize = if (hash) vaArg(ap, isize) else null;
                if (hash) i.* += 1;
                const k: P.Kind = if (ch == 'y') .bytes else .str;
                const sp = p orelse {
                    P.incref(P.obj(&P.none_obj));
                    return P.obj(&P.none_obj);
                };
                return P.newStrKind(k, if (n) |len| sp[0..@intCast(len)] else std.mem.span(sp));
            },
            'O', 'S' => {
                if (i.* < fmt.len and fmt[i.*] == '&') {
                    i.* += 1;
                    const conv = vaArg(ap, *const fn (?*anyopaque) callconv(.c) ?*O);
                    return conv(vaArg(ap, ?*anyopaque));
                }
                const o = vaArg(ap, ?*O) orelse return null;
                P.incref(o);
                return o;
            },
            'N' => return vaArg(ap, ?*O),
            '(', '[' => {
                const close: u8 = if (ch == '(') ')' else ']';
                const r = P.newSeq(if (ch == '(') .tuple else .list, 0);
                while (true) {
                    while (i.* < fmt.len and (fmt[i.*] == ' ' or fmt[i.*] == ',')) i.* += 1;
                    if (i.* >= fmt.len or fmt[i.*] == close) break;
                    const x = build1(fmt, i, ap) orelse return null;
                    P.seqOf(r).?.append(P.A, x) catch return null;
                }
                i.* += 1;
                return r;
            },
            '{' => {
                const r = P.newDict();
                while (true) {
                    while (i.* < fmt.len and (fmt[i.*] == ' ' or fmt[i.*] == ',')) i.* += 1;
                    if (i.* >= fmt.len or fmt[i.*] == '}') break;
                    const k = build1(fmt, i, ap) orelse return null;
                    const v = build1(fmt, i, ap) orelse return null;
                    P.dictSet(P.dictOf(r).?, k, v);
                    P.decref(k);
                    P.decref(v);
                }
                i.* += 1;
                return r;
            },
            else => {
                P.setErr(&P.exc_types[21], std.fmt.allocPrint(P.A, "Py_BuildValue: format '{c}' not supported by Zython", .{ch}) catch "SystemError");
                return null;
            },
        }
    }

    fn buildValue(fmt_z: [*:0]const u8, ap: *VaList) ?*O {
        const fmt = std.mem.span(fmt_z);
        // Cuántas unidades de nivel superior: una, el objeto; varias, tupla.
        var top: usize = 0;
        var depth: usize = 0;
        for (fmt, 0..) |ch, k| switch (ch) {
            '(', '[', '{' => {
                if (depth == 0) top += 1;
                depth += 1;
            },
            ')', ']', '}' => depth -|= 1,
            '#', '&', ' ', ',', ':', '\t' => {},
            else => if (depth == 0 and !(k > 0 and (fmt[k - 1] == '#'))) {
                top += 1;
            },
        };
        var i: usize = 0;
        if (top == 0) {
            P.incref(P.obj(&P.none_obj));
            return P.obj(&P.none_obj);
        }
        if (top == 1) return build1(fmt, &i, ap);
        const r = P.newSeq(.tuple, 0);
        while (i < fmt.len) {
            while (i < fmt.len and (fmt[i] == ' ' or fmt[i] == ',')) i += 1;
            if (i >= fmt.len) break;
            const x = build1(fmt, &i, ap) orelse return null;
            P.seqOf(r).?.append(P.A, x) catch return null;
        }
        return r;
    }
    pub fn Py_BuildValue(fmt: [*:0]const u8, ...) callconv(.c) ?*O {
        var ap = @cVaStart();
        defer @cVaEnd(&ap);
        return buildValue(fmt, &ap);
    }
    pub fn _Py_BuildValue_SizeT(fmt: [*:0]const u8, ...) callconv(.c) ?*O {
        var ap = @cVaStart();
        defer @cVaEnd(&ap);
        return buildValue(fmt, &ap);
    }
    pub fn PyTuple_Pack(n: isize, ...) callconv(.c) ?*O {
        var ap = @cVaStart();
        defer @cVaEnd(&ap);
        const r = P.newTupleCap(0, @intCast(n));
        var k: isize = 0;
        while (k < n) : (k += 1) {
            const o = @cVaArg(&ap, *O);
            P.incref(o);
            P.seqOf(r).?.append(P.A, o) catch return null;
        }
        return r;
    }

    /// `PyUnicode_FromFormat` y `PyErr_Format`: el formato de C de CPython
    /// (`%s %d %ld %zd %u %x %c %p %U %S %R %%`).
    fn formatV(fmt_z: [*:0]const u8, ap: *VaList) []const u8 {
        const fmt = std.mem.span(fmt_z);
        var out = std.ArrayList(u8).empty;
        var i: usize = 0;
        while (i < fmt.len) : (i += 1) {
            if (fmt[i] != '%' or i + 1 >= fmt.len) {
                out.append(P.A, fmt[i]) catch break;
                continue;
            }
            i += 1;
            // Anchura y precisión: se saltan (no cambian el valor).
            while (i < fmt.len and ((fmt[i] >= '0' and fmt[i] <= '9') or fmt[i] == '.' or fmt[i] == '-')) i += 1;
            var long: u8 = 0;
            while (i < fmt.len and (fmt[i] == 'l' or fmt[i] == 'z' or fmt[i] == 'j' or fmt[i] == 't')) : (i += 1) long = fmt[i];
            if (i >= fmt.len) break;
            switch (fmt[i]) {
                '%' => out.append(P.A, '%') catch {},
                'd', 'i' => if (long != 0) out.print(P.A, "{d}", .{vaArg(ap, i64)}) catch {} else out.print(P.A, "{d}", .{vaArg(ap, c_int)}) catch {},
                'u' => if (long != 0) out.print(P.A, "{d}", .{vaArg(ap, u64)}) catch {} else out.print(P.A, "{d}", .{vaArg(ap, c_uint)}) catch {},
                'x' => if (long != 0) out.print(P.A, "{x}", .{vaArg(ap, u64)}) catch {} else out.print(P.A, "{x}", .{vaArg(ap, c_uint)}) catch {},
                'c' => {
                    var buf: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(@intCast(@as(c_uint, @bitCast(vaArg(ap, c_int)))), &buf) catch 0;
                    out.appendSlice(P.A, buf[0..n]) catch {};
                },
                's' => out.appendSlice(P.A, std.mem.span(vaArg(ap, [*:0]const u8))) catch {},
                'p' => out.print(P.A, "0x{x}", .{@intFromPtr(vaArg(ap, ?*anyopaque))}) catch {},
                'U', 'S', 'A' => {
                    const o = vaArg(ap, *O);
                    out.appendSlice(P.A, P.strOf(o) orelse __zy_str(P.toZy(o))) catch {};
                },
                'R' => out.appendSlice(P.A, __zy_repr(P.toZy(vaArg(ap, *O)))) catch {},
                'V' => {
                    const o = vaArg(ap, ?*O);
                    const s = vaArg(ap, ?[*:0]const u8);
                    if (o) |ob| out.appendSlice(P.A, P.strOf(ob) orelse "") catch {} else if (s) |sp| out.appendSlice(P.A, std.mem.span(sp)) catch {};
                },
                else => {},
            }
        }
        return out.items;
    }
    pub fn PyUnicode_FromFormat(fmt: [*:0]const u8, ...) callconv(.c) ?*O {
        var ap = @cVaStart();
        defer @cVaEnd(&ap);
        const s = formatV(fmt, &ap);
        defer P.A.free(s);
        return P.newStr(s);
    }
    pub fn PyErr_Format(t: *O, fmt: [*:0]const u8, ...) callconv(.c) ?*O {
        var ap = @cVaStart();
        defer @cVaEnd(&ap);
        const s = formatV(fmt, &ap);
        defer P.A.free(s);
        P.setErr(excType(t), s);
        return null;
    }

    // ── 3.12+: the exception as one object; what the Tk interface uses ──
    /// The pending exception as one object (an instance of its class holding
    /// its value), the error cleared.
    pub const RaisedExc = extern struct { h: O, value: ?*O };
    pub fn PyErr_GetRaisedException() callconv(.c) ?*O {
        const t = P.err_type orelse return null;
        const m = std.c.malloc(@sizeOf(RaisedExc)) orelse return null;
        const e: *RaisedExc = @ptrCast(@alignCast(m));
        e.* = .{ .h = .{ .refcnt = 1, .typ = t }, .value = P.err_msg };
        // (The value moves into it.)
        P.err_type = null;
        P.err_msg = null;
        return &e.h;
    }
    pub fn PyErr_SetRaisedException(exc: ?*O) callconv(.c) void {
        P.clearErr();
        const o = exc orelse return;
        if (P.isType(o) or P.isBox(o)) {
            P.err_type = excType(o);
            return;
        }
        const e: *RaisedExc = @ptrCast(@alignCast(o));
        P.err_type = o.typ;
        P.incref(e.value);
        P.err_msg = e.value;
        P.decref(o);
    }
    /// An exception that has nowhere to go (a callback's): reported on
    /// stderr, as CPython's "Exception ignored" message, and cleared.
    pub fn PyErr_FormatUnraisable(fmt: ?[*:0]const u8, ...) callconv(.c) void {
        if (fmt) |f| {
            var ap = @cVaStart();
            defer @cVaEnd(&ap);
            const s = formatV(f, &ap);
            defer P.A.free(s);
            __zy_write_stderr(s);
            __zy_write_stderr(":\n");
        } else __zy_write_stderr("Exception ignored in: <unknown>\n");
        if (P.err_type) |t| {
            __zy_write_stderr(std.mem.span(t.name));
            if (P.err_msg) |m| if (P.strOf(m)) |txt| if (txt.len > 0) {
                __zy_write_stderr(": ");
                __zy_write_stderr(txt);
            };
            __zy_write_stderr("\n");
        }
        P.clearErr();
    }
    pub fn PyNumber_Negative(o: *O) callconv(.c) ?*O {
        const k = P.kindOf(o) orelse {
            P.setErr(&P.exc_types[3], "bad operand type for unary -");
            return null;
        };
        return switch (k) {
            .float => P.newFloat(-P.floatVal(o)),
            .int, .boolean => if (P.bx(o).i == std.math.minInt(i64)) fromBigNeg(o) else P.newInt(-P.bx(o).i),
            .big => fromBigNeg(o),
            else => blk: {
                P.setErr(&P.exc_types[3], "bad operand type for unary -");
                break :blk null;
            },
        };
    }
    fn fromBigNeg(o: *O) ?*O {
        var m = bigOf(o) orelse return null;
        defer m.deinit();
        m.negate();
        return fromBig(m);
    }
    /// `bin()`/`oct()`/`hex()`/`str()` of an int: its digits in `base`, with
    /// Python's prefix.
    pub fn _PyLong_Format(o: *O, base: c_int) callconv(.c) ?*O {
        var m = bigOf(o) orelse {
            P.setErr(&P.exc_types[3], "an integer is required");
            return null;
        };
        defer m.deinit();
        const neg = !m.isPositive() and !m.eqlZero();
        m.abs();
        const b: u8 = @intCast(base);
        const digits = m.toString(P.A, b, .lower) catch return null;
        defer P.A.free(digits);
        const prefix: []const u8 = switch (b) {
            2 => "0b",
            8 => "0o",
            16 => "0x",
            else => "",
        };
        const txt = std.fmt.allocPrint(P.A, "{s}{s}{s}", .{ if (neg) "-" else "", prefix, digits }) catch return null;
        defer P.A.free(txt);
        return P.newStr(txt);
    }
    /// `sys.<name>`, if it has it: 1 and a new reference, 0 and NULL if not.
    pub fn _PySys_GetOptionalAttrString(name: [*:0]const u8, result: *?*O) callconv(.c) c_int {
        const n = std.mem.span(name);
        result.* = null;
        if (std.mem.eql(u8, n, "argv")) {
            result.* = P.fromZy(ZyAny.from(__zy_sys_argv()));
            return 1;
        }
        if (std.mem.eql(u8, n, "executable") and @hasDecl(__zy_mod, "__zy_sys_executable")) {
            result.* = P.newStr(__zy_mod.__zy_sys_executable());
            return 1;
        }
        return 0;
    }
    /// A tuple only its creator holds, made `n` long (in place while its
    /// storage allows).
    pub fn _PyTuple_Resize(p: *?*O, n: isize) callconv(.c) c_int {
        const o = p.* orelse return -1;
        if (n < 0 or P.kindOf(o) != .tuple) {
            P.setErr(P.excTypeFor(__ZY_SYSTEM_ERROR), "bad argument to internal function");
            return -1;
        }
        const t: *P.TupleObj = @ptrCast(@alignCast(o));
        const old: usize = @intCast(t.size);
        const want: usize = @intCast(n);
        const items = P.tupItems(o);
        if (want <= @as(usize, @intCast(t.hash))) {
            if (want < old) {
                for (want..old) |k| P.decref(items[k]);
            } else {
                for (old..want) |k| {
                    P.incref(P.obj(&P.none_obj));
                    items[k] = P.obj(&P.none_obj);
                }
            }
            t.size = n;
            return 0;
        }
        const nt = P.newTupleCap(want, want);
        const nitems = P.tupItems(nt);
        for (0..old) |k| {
            // (The items move: the old tuple goes without letting them go.)
            P.decref(nitems[k]);
            nitems[k] = items[k];
        }
        std.c.free(o);
        p.* = nt;
        return 0;
    }
    pub fn _PyUnicode_AsUTF8String(o: *O) callconv(.c) ?*O {
        return PyUnicode_AsUTF8String(o);
    }
    /// A file name's bytes (the file system's encoding is UTF-8).
    pub fn PyUnicode_EncodeFSDefault(o: *O) callconv(.c) ?*O {
        return PyUnicode_AsUTF8String(o);
    }
};

comptime {
    @setEvalBranchQuota(1_000_000);
    for (@typeInfo(__zy_capi_exports).@"struct".decls) |d| {
        const f = @field(__zy_capi_exports, d.name);
        if (@typeInfo(@TypeOf(f)) == .@"fn" and @typeInfo(@TypeOf(f)).@"fn".calling_convention.eql(.c)) {
            @export(&f, .{ .name = d.name });
        }
    }
