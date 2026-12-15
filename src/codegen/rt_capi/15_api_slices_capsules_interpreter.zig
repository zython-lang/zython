    // ── slices, cápsulas, estado del intérprete ────────────────────────
    pub fn PySlice_New(a: ?*O, b: ?*O, c: ?*O) callconv(.c) ?*O {
        const m = std.c.calloc(1, @sizeOf(P.SliceObj)) orelse return PyErr_NoMemory();
        const sl: *P.SliceObj = @ptrCast(@alignCast(m));
        const none: *O = @ptrCast(&P.none_obj);
        sl.* = .{ .h = .{ .refcnt = 1, .typ = &P.t_slice }, .start = a orelse none, .stop = b orelse none, .step = c orelse none };
        P.incref(sl.start);
        P.incref(sl.stop);
        P.incref(sl.step);
        return &sl.h;
    }
    fn sliceIdx(o: *O, dflt: isize) ?isize {
        if (o == @as(*O, @ptrCast(&P.none_obj))) return dflt;
        const v = asI64(o) orelse return null;
        return @intCast(std.math.clamp(v, -std.math.maxInt(isize), std.math.maxInt(isize)));
    }
    pub fn PySlice_Unpack(o: *O, start: *isize, stop: *isize, step: *isize) callconv(.c) c_int {
        if (o.typ != &P.t_slice) return -1;
        const sl: *P.SliceObj = @ptrCast(@alignCast(o));
        step.* = sliceIdx(sl.step, 1) orelse return -1;
        if (step.* == 0) {
            P.setErr(&P.exc_types[2], "slice step cannot be zero");
            return -1;
        }
        const big = std.math.maxInt(isize);
        start.* = sliceIdx(sl.start, if (step.* < 0) big else 0) orelse return -1;
        stop.* = sliceIdx(sl.stop, if (step.* < 0) -big else big) orelse return -1;
        return 0;
    }
    pub fn PySlice_AdjustIndices(n: isize, start: *isize, stop: *isize, step: isize) callconv(.c) isize {
        if (start.* < 0) {
            start.* += n;
            if (start.* < 0) start.* = if (step < 0) -1 else 0;
        } else if (start.* >= n) start.* = if (step < 0) n - 1 else n;
        if (stop.* < 0) {
            stop.* += n;
            if (stop.* < 0) stop.* = if (step < 0) -1 else 0;
        } else if (stop.* >= n) stop.* = if (step < 0) n - 1 else n;
        if (step < 0) {
            if (stop.* < start.*) return @divTrunc(start.* - stop.* - 1, -step) + 1;
        } else if (start.* < stop.*) return @divTrunc(stop.* - start.* - 1, step) + 1;
        return 0;
    }
    pub fn PySlice_GetIndicesEx(o: *O, n: isize, start: *isize, stop: *isize, step: *isize, len: *isize) callconv(.c) c_int {
        if (PySlice_Unpack(o, start, stop, step) < 0) return -1;
        len.* = PySlice_AdjustIndices(n, start, stop, step.*);
        return 0;
    }
    pub fn _PyEval_SliceIndexNotNone(o: *O, out: *isize) callconv(.c) c_int {
        out.* = sliceIdx(o, 0) orelse return 0;
        return 1;
    }
    pub fn _PyEval_SliceIndex(o: *O, out: *isize) callconv(.c) c_int {
        if (o == @as(*O, @ptrCast(&P.none_obj))) return 1;
        return _PyEval_SliceIndexNotNone(o, out);
    }
    pub fn _PyBytes_Repeat(dest: [*]u8, len_dest: isize, src: [*]const u8, len_src: isize) callconv(.c) void {
        const d = dest[0..@intCast(len_dest)];
        const sr = src[0..@intCast(len_src)];
        if (sr.len == 0) return;
        var i: usize = 0;
        while (i < d.len) : (i += 1) d[i] = sr[i % sr.len];
    }
    pub fn _PyEval_GetBuiltin(name: *O) callconv(.c) ?*O {
        P.setErr(&P.exc_types[10], std.fmt.allocPrint(P.A, "builtin '{s}' is not available to extensions in Zython", .{P.strOf(name) orelse "?"}) catch "AttributeError");
        return null;
    }
    pub fn Py_GenericAlias(origin: *O, args: *O) callconv(.c) ?*O {
        _ = args;
        P.incref(origin);
        return origin;
    }
    /// `collections.abc` para las extensiones que se registran en una ABC
    /// (`MutableSequence.register(array)`): cada ABC acepta `register`.
    fn abcRegister(_: ?*O, t: ?*O) callconv(.c) ?*O {
        P.incref(t.?);
        return t;
    }
    var abc_register_def = [_]P.MethodDef{
        .{ .name = "register", .meth = @ptrCast(&abcRegister), .flags = P.METH_O, .doc = null },
        .{ .name = null, .meth = null, .flags = 0, .doc = null },
    };
    var abc_mod: ?*O = null;
    fn fakeModule(name: []const u8) *O {
        const b = P.box(.module);
        const md = P.A.create(P.Mod) catch @panic("MemoryError");
        md.* = .{ .name = name };
        b.extra = md;
        return P.obj(b);
    }
    fn collectionsAbc() *O {
        if (abc_mod) |m| return m;
        const m = fakeModule("collections.abc");
        for ([_][]const u8{ "Sequence", "MutableSequence", "Mapping", "MutableMapping", "Set", "MutableSet", "Iterable", "Iterator", "Container", "Sized", "Hashable", "Callable", "Collection", "Reversible", "Generator", "Buffer" }) |abc| {
            const a = fakeModule(abc);
            P.addMethods(a, &abc_register_def);
            P.modSet(m, abc, a);
            P.decref(a);
        }
        abc_mod = m;
        return m;
    }
    pub fn PyImport_ImportModule(name: [*:0]const u8) callconv(.c) ?*O {
        const n = std.mem.span(name);
        if (std.mem.eql(u8, n, "collections.abc") or std.mem.eql(u8, n, "_collections_abc")) {
            const m = collectionsAbc();
            P.incref(m);
            return m;
        }
        for (P.loaded.items) |l| if (std.mem.eql(u8, P.modOf(l.mod).name, n)) {
            P.incref(l.mod);
            return l.mod;
        };
        P.setErr(P.excNamed("ImportError"), std.fmt.allocPrint(P.A, "No module named '{s}'", .{n}) catch "ImportError");
        return null;
    }
    pub fn PyImport_Import(name: *O) callconv(.c) ?*O {
        const z = P.A.dupeZ(u8, P.strOf(name) orelse return null) catch return null;
        defer P.A.free(z);
        return PyImport_ImportModule(z.ptr);
    }
    pub fn PyImport_ImportModuleAttrString(mod: [*:0]const u8, attr: [*:0]const u8) callconv(.c) ?*O {
        const m = PyImport_ImportModule(mod) orelse return null;
        defer P.decref(m);
        return PyObject_GetAttrString(m, attr);
    }
    pub fn PyImport_ImportModuleAttr(mod: *O, attr: *O) callconv(.c) ?*O {
        const m = PyImport_Import(mod) orelse return null;
        defer P.decref(m);
        return PyObject_GetAttr(m, attr);
    }
    pub fn PyObject_VectorcallMethod(name: *O, args: [*]const *O, nargsf: usize, kwnames: ?*O) callconv(.c) ?*O {
        const n = nargsf & ~(@as(usize, 1) << 63);
        const f = PyObject_GetAttr(args[0], name) orelse return null;
        defer P.decref(f);
        return PyObject_Vectorcall(f, args + 1, n - 1, kwnames);
    }
    pub fn _PyThreadState_GetCurrent() callconv(.c) ?*anyopaque {
        return @ptrCast(&P.fake_tstate);
    }
    pub fn PyThreadState_Get() callconv(.c) ?*anyopaque {
        return @ptrCast(&P.fake_tstate);
    }
    pub fn PyInterpreterState_Get() callconv(.c) ?*anyopaque {
        return @ptrCast(&P.fake_tstate[1024]);
    }
    pub fn _PyType_AllocNoTrack(t: *P.Type, n: isize) callconv(.c) ?*O {
        return PyType_GenericAlloc(t, n);
    }
    pub fn PyCapsule_New(p: ?*anyopaque, name: ?[*:0]const u8, d: ?*const fn (*O) callconv(.c) void) callconv(.c) ?*O {
        const m = std.c.calloc(1, @sizeOf(P.CapsuleObj)) orelse return PyErr_NoMemory();
        const c: *P.CapsuleObj = @ptrCast(@alignCast(m));
        c.* = .{ .h = .{ .refcnt = 1, .typ = &P.t_capsule }, .pointer = p, .name = name, .context = null, .destructor = d };
        return &c.h;
    }
    pub fn PyCapsule_GetPointer(o: *O, name: ?[*:0]const u8) callconv(.c) ?*anyopaque {
        _ = name;
        if (o.typ != &P.t_capsule) {
            P.setErr(&P.exc_types[2], "PyCapsule_GetPointer called with invalid PyCapsule object");
            return null;
        }
        return @as(*P.CapsuleObj, @ptrCast(@alignCast(o))).pointer;
    }
    pub fn PyCapsule_IsValid(o: *O, name: ?[*:0]const u8) callconv(.c) c_int {
        _ = name;
        return @intFromBool(o.typ == &P.t_capsule);
    }
    pub fn PyCapsule_Import(name: [*:0]const u8, no_block: c_int) callconv(.c) ?*anyopaque {
        _ = no_block;
        P.setErr(P.excNamed("ImportError"), std.fmt.allocPrint(P.A, "PyCapsule_Import could not import module \"{s}\"", .{name}) catch "ImportError");
        return null;
    }
    pub fn PyOS_mystrnicmp(a: [*]const u8, b: [*]const u8, n: isize) callconv(.c) c_int {
        var i: usize = 0;
        while (i < n) : (i += 1) {
            const x = std.ascii.toLower(a[i]);
            const y = std.ascii.toLower(b[i]);
            if (x != y or x == 0) return @as(c_int, x) - @as(c_int, y);
        }
        return 0;
    }
    pub fn PyOS_mystricmp(a: [*:0]const u8, b: [*:0]const u8) callconv(.c) c_int {
        return PyOS_mystrnicmp(a, b, std.math.maxInt(isize));
    }
    pub fn PyOS_snprintf(buf: [*]u8, size: usize, fmt: [*:0]const u8, ...) callconv(.c) c_int {
        var ap = @cVaStart();
        defer @cVaEnd(&ap);
        const t = formatV(fmt, &ap);
        if (size > 0) {
            const k = @min(t.len, size - 1);
            @memcpy(buf[0..k], t[0..k]);
            buf[k] = 0;
        }
        return @intCast(t.len);
    }

