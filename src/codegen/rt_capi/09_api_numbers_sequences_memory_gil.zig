    // Números.
    fn num(a: *O, b: *O, comptime op: u8) ?*O {
        const x = P.toZy(a);
        const y = P.toZy(b);
        return P.fromZy(x.arith(y, op));
    }
    pub fn PyNumber_Add(a: *O, b: *O) callconv(.c) ?*O {
        return num(a, b, '+');
    }
    pub fn PyNumber_Subtract(a: *O, b: *O) callconv(.c) ?*O {
        return num(a, b, '-');
    }
    pub fn PyNumber_Multiply(a: *O, b: *O) callconv(.c) ?*O {
        return num(a, b, '*');
    }
    pub fn PyNumber_Long(o: *O) callconv(.c) ?*O {
        if (P.kindOf(o) == .float) return P.newInt(@intFromFloat(@trunc(P.floatVal(o))));
        if (!P.isBox(o) or P.kindOf(o) == .tuple or P.kindOf(o) == .list or P.kindOf(o) == .bytes) {
            const v = asI64(o) orelse return null;
            return P.newInt(v);
        }
        if (P.kindOf(o) == .str) return P.fromZy(ZyAny.from((__zy_parse_int(std.mem.trim(u8, P.strOf(o).?, " \t\n"), 10) orelse {
            P.setErr(&P.exc_types[2], std.fmt.allocPrint(P.A, "invalid literal for int() with base 10: '{s}'", .{P.strOf(o).?}) catch "ValueError");
            return null;
        })));
        const b = P.bx(o);
        return switch (b.kind) {
            .int, .big => blk: {
                P.incref(o);
                break :blk o;
            },
            .boolean => P.newInt(b.i),
            else => null,
        };
    }
    pub fn PyNumber_Float(o: *O) callconv(.c) ?*O {
        const v = PyFloat_AsDouble(o);
        if (v == -1 and P.err_type != null) return null;
        return P.newFloat(v);
    }
    pub fn PyNumber_Index(o: *O) callconv(.c) ?*O {
        const k0 = P.kindOf(o);
        if (k0 == .int or k0 == .big or k0 == .boolean) {
            P.incref(o);
            return o;
        }
        P.setErr(&P.exc_types[3], "object cannot be interpreted as an integer");
        return null;
    }
    pub fn PyIndex_Check(o: *O) callconv(.c) c_int {
        const k = P.kindOf(o) orelse return 0;
        return @intFromBool(k == .int or k == .big or k == .boolean);
    }

    // Secuencias e iteradores (sobre listas, tuplas y dicts).
    pub fn PySequence_Size(o: *O) callconv(.c) isize {
        return PyObject_Length(o);
    }
    pub fn PySequence_GetItem(o: *O, i: isize) callconv(.c) ?*O {
        const x = seqGet(o, i) orelse return null;
        P.incref(x);
        return x;
    }
    pub fn PySequence_Check(o: *O) callconv(.c) c_int {
        return @intFromBool(P.seqOf(o) != null or P.strOf(o) != null);
    }
    pub fn PySequence_List(o: *O) callconv(.c) ?*O {
        const l = P.seqOf(o) orelse return null;
        const r = P.newSeq(.list, 0);
        for (l.items) |x| {
            P.incref(x);
            P.seqOf(r).?.append(P.A, x) catch return null;
        }
        return r;
    }
    pub fn PySequence_Tuple(o: *O) callconv(.c) ?*O {
        return PyList_AsTuple(o);
    }
    pub fn PyObject_GetIter(o: *O) callconv(.c) ?*O {
        // An extension's object: its type's `tp_iter`, or its items by
        // `sq_item` from 0 up to its IndexError (as CPython's sequence
        // iterator), gathered.
        if (!P.isBox(o) and !P.isType(o)) if (o.typ) |t| {
            if (t.iter) |f| return f(o);
            if (t.as_sequence) |sq| if (sq.item) |item| {
                const l = P.newSeq(.list, 0);
                var i: isize = 0;
                while (item(o, i)) |x| : (i += 1) P.seqPush(l, x);
                if (P.err_type) |et| {
                    if (!__zy_exc_isa(P.excIdOf(et), __ZY_INDEX_ERROR)) {
                        P.decref(l);
                        return null;
                    }
                    P.clearErr();
                }
                const b = P.box(.iter);
                b.extra = @ptrCast(l);
                b.n = 0;
                return P.obj(b);
            };
        };
        // Un iterador: una lista con lo que queda y su posición (`n`).
        const src: ?*O = if (P.seqOf(o) != null) o else if (P.dictOf(o) != null) dictList(o, 0) else null;
        const s = src orelse {
            P.setErr(&P.exc_types[3], "object is not iterable");
            return null;
        };
        const l = PySequence_List(s) orelse return null;
        if (s != o) P.decref(s);
        // Un iterador nuestro: la copia y la posición (`n`).
        const b = P.box(.iter);
        b.extra = @ptrCast(l);
        b.n = 0;
        return P.obj(b);
    }
    /// `k in o`: its type's `sq_contains`, else by its items (`==`).
    pub fn PySequence_Contains(o: *O, k: *O) callconv(.c) c_int {
        if (!P.isBox(o) and !P.isType(o)) if (o.typ) |t| if (t.as_sequence) |sq| if (sq.contains) |f| return f(o, k);
        const it = PyObject_GetIter(o) orelse return -1;
        defer P.decref(it);
        while (PyIter_Next(it)) |x| {
            defer P.decref(x);
            const r = PyObject_RichCompareBool(x, k, 2);
            if (r != 0) return r;
        }
        return if (P.err_type != null) -1 else 0;
    }
    pub fn PyIter_Next(it: *O) callconv(.c) ?*O {
        if (P.kindOf(it) != .iter) {
            if (!P.isBox(it) and !P.isType(it)) if (it.typ.?.iternext) |f| return f(it);
            return null;
        }
        const b = P.bx(it);
        const l = P.seqOf(@as(*O, @ptrCast(@alignCast(b.extra.?)))) orelse return null;
        if (b.n >= l.items.len) return null;
        const x = l.items[b.n];
        b.n += 1;
        P.incref(x);
        return x;
    }

    // Memoria.
    pub fn PyMem_Malloc(n: usize) callconv(.c) ?*anyopaque {
        return std.c.malloc(@max(n, 1));
    }
    pub fn PyMem_Calloc(n: usize, s: usize) callconv(.c) ?*anyopaque {
        return std.c.calloc(@max(n, 1), @max(s, 1));
    }
    pub fn PyMem_Realloc(p: ?*anyopaque, n: usize) callconv(.c) ?*anyopaque {
        return std.c.realloc(p, @max(n, 1));
    }
    pub fn PyMem_Free(p: ?*anyopaque) callconv(.c) void {
        std.c.free(p);
    }

    // El GIL: las llamadas llegan con él; soltarlo es dejar correr a otros.
    pub fn PyGILState_Ensure() callconv(.c) c_int {
        return 1;
    }
    pub fn PyGILState_Release(s: c_int) callconv(.c) void {
        _ = s;
    }
    pub fn PyEval_SaveThread() callconv(.c) ?*anyopaque {
        __zy_gil_begin_blocking();
        return null;
    }
    pub fn PyEval_RestoreThread(s: ?*anyopaque) callconv(.c) void {
        _ = s;
        __zy_gil_end_blocking();
    }

    pub fn Py_IsInitialized() callconv(.c) c_int {
        return 1;
    }

