    // ── lo interno que usan los módulos de CPython (Argument Clinic) ───
    pub const ArgParser = extern struct {
        format: ?[*:0]const u8,
        keywords: ?[*]const ?[*:0]const u8,
        fname: ?[*:0]const u8,
        custom_msg: ?[*:0]const u8,
    };
    /// Reparte `args` (posición) y `kwnames`/`kwargs` (nombre) en `buf`, un
    /// hueco por parámetro (NULL si falta y es opcional). NULL con el error
    /// puesto si algo no cuadra.
    pub fn _PyArg_UnpackKeywords(args: [*]const *O, nargs: isize, kwargs: ?*O, kwnames: ?*O, parser: *ArgParser, minpos: c_int, maxpos: c_int, minkw: c_int, varpos: c_int, buf: [*]?*O) callconv(.c) ?[*]const ?*O {
        _ = minkw;
        _ = varpos;
        const fname: []const u8 = if (parser.fname) |f| std.mem.span(f) else "function";
        var nkw: usize = 0;
        while (parser.keywords.?[nkw] != null) nkw += 1;
        const n: usize = @intCast(nargs);
        if (nargs > maxpos) {
            P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "{s}() takes at most {d} positional argument{s} ({d} given)", .{ fname, maxpos, if (maxpos == 1) "" else "s", nargs }) catch "TypeError");
            return null;
        }
        for (0..nkw) |i| buf[i] = if (i < n) args[i] else null;
        // Por nombre: `kwnames` (FASTCALL, valores detrás de los posicionales)
        // o un dict.
        const kn: []const *O = if (kwnames) |k| (P.seqOf(k) orelse return null).items else &.{};
        for (kn, 0..) |kname, j| {
            const name = P.strOf(kname) orelse "";
            var found = false;
            for (0..nkw) |i| if (std.mem.eql(u8, std.mem.span(parser.keywords.?[i].?), name)) {
                if (buf[i] != null) {
                    P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "argument for {s}() given by name ('{s}') and position ({d})", .{ fname, name, i + 1 }) catch "TypeError");
                    return null;
                }
                buf[i] = args[n + j];
                found = true;
            };
            if (!found) {
                P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "{s}() got an unexpected keyword argument '{s}'", .{ fname, name }) catch "TypeError");
                return null;
            }
        }
        if (kwargs) |kd| if (P.dictOf(kd)) |d| {
            for (d.keys.items, d.vals.items) |key, val| {
                const name = P.strOf(key) orelse "";
                var found = false;
                for (0..nkw) |i| if (std.mem.eql(u8, std.mem.span(parser.keywords.?[i].?), name)) {
                    buf[i] = val;
                    found = true;
                };
                if (!found) {
                    P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "{s}() got an unexpected keyword argument '{s}'", .{ fname, name }) catch "TypeError");
                    return null;
                }
            }
        };
        for (0..@intCast(minpos)) |i| if (i < nkw and buf[i] == null) {
            const kw = std.mem.span(parser.keywords.?[i].?);
            if (kw.len == 0) {
                P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "{s}() takes at least {d} positional argument{s} ({d} given)", .{ fname, minpos, if (minpos == 1) "" else "s", nargs }) catch "TypeError");
            } else {
                P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "{s}() missing required argument '{s}' (pos {d})", .{ fname, kw, i + 1 }) catch "TypeError");
            }
            return null;
        };
        return @ptrCast(buf);
    }
    pub fn _PyArg_CheckPositional(name: ?[*:0]const u8, nargs: isize, min: isize, max: isize) callconv(.c) c_int {
        if (nargs >= min and nargs <= max) return 1;
        const f: []const u8 = if (name) |nm| std.mem.span(nm) else "function";
        if (min == max) {
            P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "{s} expected {d} argument{s}, got {d}", .{ f, min, if (min == 1) "" else "s", nargs }) catch "TypeError");
        } else if (nargs < min) {
            P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "{s} expected at least {d} argument{s}, got {d}", .{ f, min, if (min == 1) "" else "s", nargs }) catch "TypeError");
        } else {
            P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "{s} expected at most {d} argument{s}, got {d}", .{ f, max, if (max == 1) "" else "s", nargs }) catch "TypeError");
        }
        return 0;
    }
    pub fn _PyArg_BadArgument(fname: [*:0]const u8, disp: [*:0]const u8, expected: [*:0]const u8, arg: *O) callconv(.c) void {
        P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "{s}() {s} must be {s}, not {s}", .{ fname, disp, expected, if (P.isType(arg)) "type" else std.mem.span(arg.typ.?.name) }) catch "TypeError");
    }
    pub fn _PyArg_NoKeywords(fname: [*:0]const u8, kw: ?*O) callconv(.c) c_int {
        if (kw == null) return 1;
        if (P.dictOf(kw.?)) |d| if (d.keys.items.len == 0) return 1;
        P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "{s}() takes no keyword arguments", .{fname}) catch "TypeError");
        return 0;
    }
    pub fn _PyArg_NoPositional(fname: [*:0]const u8, args: ?*O) callconv(.c) c_int {
        if (args == null) return 1;
        if (P.seqOf(args.?)) |l| if (l.items.len == 0) return 1;
        P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "{s}() takes no positional arguments", .{fname}) catch "TypeError");
        return 0;
    }
    pub fn _Py_convert_optional_to_ssize_t(o: *O, out: *isize) callconv(.c) c_int {
        if (o == P.obj(&P.none_obj)) return 1;
        const v = asI64(o) orelse return 0;
        out.* = v;
        return 1;
    }
    pub fn PyNumber_AsSsize_t(o: *O, exc: ?*O) callconv(.c) isize {
        _ = exc;
        return asI64(o) orelse -1;
    }
    pub fn _PyNumber_Index(o: *O) callconv(.c) ?*O {
        return PyNumber_Index(o);
    }
    pub fn _PyErr_BadInternalCall(file: ?[*:0]const u8, line: c_int) callconv(.c) void {
        _ = file;
        _ = line;
        P.setErr(&P.exc_types[21], "bad argument to internal function");
    }
    pub fn Py_EnterRecursiveCall(where: ?[*:0]const u8) callconv(.c) c_int {
        _ = where;
        return 0;
    }
    pub fn Py_LeaveRecursiveCall() callconv(.c) void {}
    pub fn _PyList_AppendTakeRefListResize(l: *O, x: *O) callconv(.c) c_int {
        P.seqPush(l, x); // roba la referencia
        return 0;
    }
    pub fn PyList_SetSlice(l: *O, lo: isize, hi: isize, v: ?*O) callconv(.c) c_int {
        const items = (P.seqOf(l) orelse return -1).items;
        const n: isize = @intCast(items.len);
        const a: usize = @intCast(@max(0, @min(lo, n)));
        const b: usize = @intCast(@max(@as(isize, @intCast(a)), @min(hi, n)));
        // Lo nuevo (copia: `v` puede ser la misma lista).
        var nuevo = std.ArrayListUnmanaged(*O).empty;
        defer nuevo.deinit(P.A);
        if (v) |vv| for ((P.seqOf(vv) orelse return -1).items) |x| {
            P.incref(x);
            nuevo.append(P.A, x) catch return -1;
        };
        var rest = std.ArrayListUnmanaged(*O).empty;
        defer rest.deinit(P.A);
        rest.appendSlice(P.A, items[b..]) catch return -1;
        for (items[a..b]) |x| P.decref(x);
        const lo_obj: *P.ListObj = @ptrCast(@alignCast(l));
        lo_obj.size = @intCast(a);
        for (nuevo.items) |x| P.seqPush(l, x);
        for (rest.items) |x| P.seqPush(l, x);
        return 0;
    }
    pub fn PyList_Sort(l: *O) callconv(.c) c_int {
        const items = (P.seqOf(l) orelse return -1).items;
        std.mem.sort(*O, items, {}, struct {
            fn lt(_: void, a: *O, b: *O) bool {
                return PyObject_RichCompareBool(a, b, 0) == 1;
            }
        }.lt);
        return 0;
    }
    pub fn PyList_Reverse(l: *O) callconv(.c) c_int {
        std.mem.reverse(*O, (P.seqOf(l) orelse return -1).items);
        return 0;
    }
    pub fn _PyObject_CallMethod(o: *O, name: *O, fmt: ?[*:0]const u8, ...) callconv(.c) ?*O {
        var ap = @cVaStart();
        defer @cVaEnd(&ap);
        const m = PyObject_GetAttr(o, name) orelse return null;
        defer P.decref(m);
        const a0 = if (fmt) |f| buildValue(f, &ap) orelse return null else P.newSeq(.tuple, 0);
        const a = P.argsTuple(a0);
        defer P.decref(a);
        return P.callObj(m, a, null);
    }
    pub fn PyObject_CallMethod(o: *O, name: [*:0]const u8, fmt: ?[*:0]const u8, ...) callconv(.c) ?*O {
        var ap = @cVaStart();
        defer @cVaEnd(&ap);
        const m = PyObject_GetAttrString(o, name) orelse return null;
        defer P.decref(m);
        const a0 = if (fmt) |f| buildValue(f, &ap) orelse return null else P.newSeq(.tuple, 0);
        const a = P.argsTuple(a0);
        defer P.decref(a);
        return P.callObj(m, a, null);
    }
    pub fn PyObject_CallFunction(f: *O, fmt: ?[*:0]const u8, ...) callconv(.c) ?*O {
        var ap = @cVaStart();
        defer @cVaEnd(&ap);
        const a0 = if (fmt) |ff| buildValue(ff, &ap) orelse return null else P.newSeq(.tuple, 0);
        const a = P.argsTuple(a0);
        defer P.decref(a);
        return P.callObj(f, a, null);
    }
    pub fn PyObject_Vectorcall(f: *O, args: ?[*]const *O, nargsf: usize, kwnames: ?*O) callconv(.c) ?*O {
        const n = nargsf & ~(@as(usize, 1) << 63);
        const t = P.newTupleCap(0, n);
        defer P.decref(t);
        if (args) |a| for (a[0..n]) |x| {
            P.incref(x);
            P.seqPush(t, x);
        };
        var kw: ?*O = null;
        if (kwnames) |kn| {
            kw = P.newDict();
            for ((P.seqOf(kn) orelse return null).items, 0..) |k, j| P.dictSet(P.dictOf(kw.?).?, k, args.?[n + j]);
        }
        defer P.decref(kw);
        return P.callObj(f, t, kw);
    }

