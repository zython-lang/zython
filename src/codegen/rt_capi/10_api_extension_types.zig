    // ── tipos de la extensión ──────────────────────────────────────────
    pub fn PyType_Ready(t: *P.Type) callconv(.c) c_int {
        if (t.flags & P.F_READY != 0) return 0;
        if (t.typ == null) t.typ = &P.t_type;
        if (t.base == null and t != &P.t_object) t.base = &P.t_object;
        // Lo que no trae, de su base.
        if (t.base) |b| if (b != &P.t_object) {
            if (t.new == null) t.new = b.new;
            if (t.init == null) t.init = b.init;
            if (t.dealloc == null) t.dealloc = b.dealloc;
            if (t.repr == null) t.repr = b.repr;
            if (t.str == null) t.str = b.str;
            if (t.richcompare == null) t.richcompare = b.richcompare;
            if (t.hash == null) t.hash = b.hash;
            if (t.as_number == null) t.as_number = b.as_number;
            if (t.as_sequence == null) t.as_sequence = b.as_sequence;
            if (t.as_mapping == null) t.as_mapping = b.as_mapping;
            if (t.iter == null) t.iter = b.iter;
            if (t.iternext == null) t.iternext = b.iternext;
            if (t.call == null) t.call = b.call;
            if (t.getattro == null) t.getattro = b.getattro;
            if (t.setattro == null) t.setattro = b.setattro;
        };
        if (t.alloc == null) t.alloc = PyType_GenericAlloc;
        if (t.free == null) t.free = if (P.preHeader(t) != 0) PyObject_GC_Del else PyObject_Free;
        // `tp_dict`: los atributos de clase (la extensión escribe ahí sus
        // constantes, `blake2b.SALT_SIZE`).
        if (t.dict == null) t.dict = P.newDict();
        t.flags |= P.F_READY;
        return 0;
    }
    pub fn PyType_GenericAlloc(t: *P.Type, n: isize) callconv(.c) ?*O {
        const size: usize = @intCast(t.basicsize + (n + 1) * t.itemsize);
        const pre = P.preHeader(t);
        const raw = std.c.calloc(1, pre + @max(size, @sizeOf(O))) orelse return PyErr_NoMemory();
        const m: *anyopaque = @ptrFromInt(@intFromPtr(raw) + pre);
        const o: *O = @ptrCast(@alignCast(m));
        o.refcnt = 1;
        o.typ = t;
        if (t.itemsize != 0) @as(*isize, @ptrCast(@alignCast(@as([*]u8, @ptrCast(m)) + 16))).* = n;
        return o;
    }
    pub fn PyType_GenericNew(t: *P.Type, args: ?*O, kw: ?*O) callconv(.c) ?*O {
        _ = args;
        _ = kw;
        const a = t.alloc orelse PyType_GenericAlloc;
        return a(t, 0);
    }
    pub fn _PyObject_New(t: *P.Type) callconv(.c) ?*O {
        return PyType_GenericAlloc(t, 0);
    }
    pub fn _PyObject_NewVar(t: *P.Type, n: isize) callconv(.c) ?*O {
        return PyType_GenericAlloc(t, n);
    }
    pub fn _PyObject_GC_New(t: *P.Type) callconv(.c) ?*O {
        return PyType_GenericAlloc(t, 0);
    }
    pub fn _PyObject_GC_NewVar(t: *P.Type, n: isize) callconv(.c) ?*O {
        return PyType_GenericAlloc(t, n);
    }
    pub fn PyObject_Init(o: *O, t: *P.Type) callconv(.c) *O {
        o.refcnt = 1;
        o.typ = t;
        return o;
    }
    pub fn PyObject_Malloc(n: usize) callconv(.c) ?*anyopaque {
        return std.c.malloc(@max(n, 1));
    }
    pub fn PyObject_Calloc(n: usize, s: usize) callconv(.c) ?*anyopaque {
        return std.c.calloc(@max(n, 1), @max(s, 1));
    }
    pub fn PyObject_Realloc(p: ?*anyopaque, n: usize) callconv(.c) ?*anyopaque {
        return std.c.realloc(p, @max(n, 1));
    }
    pub fn PyObject_Free(p: ?*anyopaque) callconv(.c) void {
        std.c.free(p);
    }
    /// Libera un objeto con lo que tenga delante (cabecera del recolector).
    pub fn PyObject_GC_Del(p: ?*anyopaque) callconv(.c) void {
        const o: *O = @ptrCast(@alignCast(p orelse return));
        const t = o.typ orelse return std.c.free(p);
        const pre = P.preHeader(t);
        if (t.flags & P.F_HAVE_GC != 0) P.gcUntrack(o);
        std.c.free(@ptrFromInt(@intFromPtr(o) - pre));
    }
    pub fn PyObject_GC_Track(p: ?*anyopaque) callconv(.c) void {
        const o: *O = @ptrCast(@alignCast(p orelse return));
        if (o.typ.?.flags & P.F_HAVE_GC != 0) P.gcTrack(o);
    }
    pub fn PyObject_GC_UnTrack(p: ?*anyopaque) callconv(.c) void {
        const o: *O = @ptrCast(@alignCast(p orelse return));
        if (o.typ.?.flags & P.F_HAVE_GC != 0) P.gcUntrack(o);
    }
    pub fn PyObject_GC_IsTracked(p: *O) callconv(.c) c_int {
        if (p.typ.?.flags & P.F_HAVE_GC == 0) return 0;
        return @intFromBool(P.gcOf(p).next != 0);
    }
    pub fn PyObject_GenericGetAttr(o: *O, name: *O) callconv(.c) ?*O {
        const n = P.strOf(name) orelse return null;
        // Sin `tp_getattro` propio (evita volver aquí).
        const t = o.typ.?;
        if (__ZyPyExt.findMethod(t, n)) |md| return __ZyPyExt.bound(o, md);
        if (__ZyPyExt.findMember(t, n)) |m| return __ZyPyExt.readMember(o, m);
        if (__ZyPyExt.findGetSet(t, n)) |g| if (g.get) |get| return get(o, g.closure);
        P.setErr(&P.exc_types[10], std.fmt.allocPrint(P.A, "'{s}' object has no attribute '{s}'", .{ t.name, n }) catch "AttributeError");
        return null;
    }
    pub fn PyObject_GenericSetAttr(o: *O, name: *O, v: ?*O) callconv(.c) c_int {
        const n = P.strOf(name) orelse return -1;
        const t = o.typ.?;
        if (__ZyPyExt.findMember(t, n)) |m| return if (v != null and __ZyPyExt.writeMember(o, m, v.?)) 0 else -1;
        if (__ZyPyExt.findGetSet(t, n)) |g| if (g.set) |set| return set(o, v, g.closure);
        P.setErr(&P.exc_types[10], std.fmt.allocPrint(P.A, "'{s}' object has no attribute '{s}'", .{ t.name, n }) catch "AttributeError");
        return -1;
    }
    pub fn PyObject_GetAttr(o: *O, name: *O) callconv(.c) ?*O {
        const n = P.strOf(name) orelse return null;
        const z = P.A.dupeZ(u8, n) catch return null;
        defer P.A.free(z);
        return PyObject_GetAttrString(o, z.ptr);
    }
    pub fn PyObject_SetAttr(o: *O, name: *O, v: ?*O) callconv(.c) c_int {
        const n = P.strOf(name) orelse return -1;
        const z = P.A.dupeZ(u8, n) catch return -1;
        defer P.A.free(z);
        return PyObject_SetAttrString(o, z.ptr, v);
    }
    pub fn PyObject_HasAttr(o: *O, name: *O) callconv(.c) c_int {
        const n = P.strOf(name) orelse return 0;
        const z = P.A.dupeZ(u8, n) catch return 0;
        defer P.A.free(z);
        return PyObject_HasAttrString(o, z.ptr);
    }
    pub fn PyObject_CallNoArgs(f: *O) callconv(.c) ?*O {
        return PyObject_CallObject(f, null);
    }
    pub fn PyObject_CallOneArg(f: *O, a: *O) callconv(.c) ?*O {
        const t = P.newSeq(.tuple, 0);
        defer P.decref(t);
        P.incref(a);
        P.seqOf(t).?.append(P.A, a) catch return null;
        return P.callObj(f, t, null);
    }
    pub fn PyObject_CallMethodObjArgs(o: *O, name: *O, ...) callconv(.c) ?*O {
        var ap = @cVaStart();
        defer @cVaEnd(&ap);
        const m = PyObject_GetAttr(o, name) orelse return null;
        defer P.decref(m);
        const t = P.newSeq(.tuple, 0);
        defer P.decref(t);
        while (@cVaArg(&ap, ?*O)) |a| {
            P.incref(a);
            P.seqOf(t).?.append(P.A, a) catch return null;
        }
        return P.callObj(m, t, null);
    }
    pub fn PyObject_CallFunctionObjArgs(f: *O, ...) callconv(.c) ?*O {
        var ap = @cVaStart();
        defer @cVaEnd(&ap);
        const t = P.newSeq(.tuple, 0);
        defer P.decref(t);
        while (@cVaArg(&ap, ?*O)) |a| {
            P.incref(a);
            P.seqOf(t).?.append(P.A, a) catch return null;
        }
        return P.callObj(f, t, null);
    }
    pub fn PyType_GetSlot(t: *P.Type, slot: c_int) callconv(.c) ?*anyopaque {
        const T = @TypeOf(t.*);
        _ = T;
        const cast = struct {
            fn f(x: anytype) ?*anyopaque {
                return if (x) |v| @ptrCast(@constCast(v)) else null;
            }
        }.f;
        return switch (slot) {
            47 => cast(t.alloc),
            48 => cast(t.base),
            50 => cast(t.call),
            52 => cast(t.dealloc),
            56 => @ptrCast(@constCast(t.doc)),
            59 => cast(t.hash),
            60 => cast(t.init),
            62 => cast(t.iter),
            63 => cast(t.iternext),
            64 => @ptrCast(t.methods),
            65 => cast(t.new),
            66 => cast(t.repr),
            67 => cast(t.richcompare),
            70 => cast(t.str),
            72 => @ptrCast(t.members),
            73 => @ptrCast(t.getset),
            74 => cast(t.free),
            else => null,
        };
    }
    pub fn PyType_GetName(t: *P.Type) callconv(.c) ?*O {
        return P.newStr(std.mem.span(_PyType_Name(t)));
    }
    /// El módulo de cada tipo hecho con `PyType_FromModuleAndSpec`.
    var type_mods: std.AutoHashMapUnmanaged(*P.Type, *O) = .empty;
    pub fn PyType_GetModule(t: *P.Type) callconv(.c) ?*O {
        return type_mods.get(t) orelse {
            P.setErr(&P.exc_types[3], "PyType_GetModule: type has no associated module");
            return null;
        };
    }
    pub fn PyType_GetModuleState(t: *P.Type) callconv(.c) ?*anyopaque {
        const m = PyType_GetModule(t) orelse return null;
        return P.modOf(m).state;
    }
    const heap_type_size = 0x400;
    const heap_ht_module = 0x378;
    fn withModule(m: ?*O, r: ?*O) ?*O {
        if (m) |mm| if (r) |ro| {
            type_mods.put(P.A, @ptrCast(@alignCast(ro)), mm) catch {};
            @as(*?*O, @ptrFromInt(@intFromPtr(ro) + heap_ht_module)).* = mm;
        };
        return r;
    }
    /// `PyType_FromSpec` y compañía: un tipo nuevo con la forma de CPython.
    fn fromSpec(spec: *P.TypeSpec, bases: ?*O) ?*O {
        // Con el tamaño de `PyHeapTypeObject` de CPython 3.14: las funciones
        // en línea leen `ht_module` en su sitio (`heap_ht_module`).
        const mem = std.c.calloc(1, heap_type_size) orelse return PyErr_NoMemory();
        const t: *P.Type = @ptrCast(@alignCast(mem));
        const full = std.mem.span(spec.name);
        t.* = .{ .typ = &P.t_type, .name = (P.A.dupeZ(u8, full) catch return null).ptr, .basicsize = spec.basicsize, .itemsize = spec.itemsize, .flags = spec.flags | P.F_HEAPTYPE };
        if (t.basicsize == 0) t.basicsize = @sizeOf(O);
        if (bases) |b| {
            if (P.isType(b)) t.base = @ptrCast(@alignCast(b)) else if (P.seqOf(b)) |l| if (l.items.len > 0) {
                t.base = @ptrCast(@alignCast(l.items[0]));
            };
        }
        var nm: ?*P.NumberMethods = null;
        var sm: ?*P.SequenceMethods = null;
        var mm: ?*P.MappingMethods = null;
        var k: usize = 0;
        while (spec.slots[k].slot != 0) : (k += 1) {
            const sl = spec.slots[k].slot;
            const fp = spec.slots[k].pfunc;
            if ((sl >= 6 and sl <= 38) or sl == 75 or sl == 76) {
                if (nm == null) {
                    nm = P.A.create(P.NumberMethods) catch return null;
                    nm.?.* = .{};
                }
            } else if (sl >= 39 and sl <= 46) {
                if (sm == null) {
                    sm = P.A.create(P.SequenceMethods) catch return null;
                    sm.?.* = .{};
                }
            } else if (sl >= 3 and sl <= 5) {
                if (mm == null) {
                    mm = P.A.create(P.MappingMethods) catch return null;
                    mm.?.* = .{};
                }
            }
            switch (sl) {
                3 => mm.?.ass_subscript = @ptrCast(fp),
                4 => mm.?.length = @ptrCast(fp),
                5 => mm.?.subscript = @ptrCast(fp),
                6 => nm.?.absolute = @ptrCast(fp),
                7 => nm.?.add = @ptrCast(fp),
                9 => nm.?.bool_ = @ptrCast(fp),
                11 => nm.?.float = @ptrCast(fp),
                12 => nm.?.floor_divide = @ptrCast(fp),
                13 => nm.?.index = @ptrCast(fp),
                26 => nm.?.int = @ptrCast(fp),
                27 => nm.?.invert = @ptrCast(fp),
                29 => nm.?.multiply = @ptrCast(fp),
                30 => nm.?.negative = @ptrCast(fp),
                32 => nm.?.positive = @ptrCast(fp),
                34 => nm.?.remainder = @ptrCast(fp),
                36 => nm.?.subtract = @ptrCast(fp),
                37 => nm.?.true_divide = @ptrCast(fp),
                75 => nm.?.matrix_multiply = @ptrCast(fp),
                40 => sm.?.concat = @ptrCast(fp),
                41 => sm.?.contains = @ptrCast(fp),
                44 => sm.?.item = @ptrCast(fp),
                45 => sm.?.length = @ptrCast(fp),
                39 => sm.?.ass_item = @ptrCast(fp),
                47 => t.alloc = @ptrCast(fp),
                48 => t.base = @ptrCast(@alignCast(fp)),
                50 => t.call = @ptrCast(fp),
                52 => t.dealloc = @ptrCast(fp),
                56 => t.doc = @ptrCast(fp),
                58 => t.getattro = @ptrCast(fp),
                59 => t.hash = @ptrCast(fp),
                60 => t.init = @ptrCast(fp),
                62 => t.iter = @ptrCast(fp),
                63 => t.iternext = @ptrCast(fp),
                64 => t.methods = @ptrCast(@alignCast(fp)),
                65 => t.new = @ptrCast(fp),
                66 => t.repr = @ptrCast(fp),
                67 => t.richcompare = @ptrCast(fp),
                69 => t.setattro = @ptrCast(fp),
                70 => t.str = @ptrCast(fp),
                72 => t.members = @ptrCast(@alignCast(fp)),
                73 => t.getset = @ptrCast(@alignCast(fp)),
                74 => t.free = @ptrCast(fp),
                8 => nm.?.and_ = @ptrCast(fp),
                10 => nm.?.divmod = @ptrCast(fp),
                28 => nm.?.lshift = @ptrCast(fp),
                31 => nm.?.or_ = @ptrCast(fp),
                33 => nm.?.power = @ptrCast(fp),
                35 => nm.?.rshift = @ptrCast(fp),
                38 => nm.?.xor = @ptrCast(fp),
                42 => sm.?.inplace_concat = @ptrCast(fp),
                43 => sm.?.inplace_repeat = @ptrCast(fp),
                46 => sm.?.repeat = @ptrCast(fp),
                51 => t.clear = @ptrCast(fp),
                53 => t.del = @ptrCast(fp),
                54 => t.descr_get = @ptrCast(fp),
                55 => t.descr_set = @ptrCast(fp),
                57 => t.getattr = @ptrCast(fp),
                61 => t.is_gc = @ptrCast(fp),
                68 => t.setattr = @ptrCast(fp),
                71 => t.traverse = @ptrCast(fp),
                80 => t.finalize = @ptrCast(fp),
                else => {},
            }
        }
        t.as_number = nm;
        t.as_sequence = sm;
        t.as_mapping = mm;
        // Sin `tp_new`, el de `object` para un tipo instanciable.
        if (t.new == null and (t.base == null or t.base.?.new == null)) t.new = PyType_GenericNew;
        _ = PyType_Ready(t);
        return @ptrCast(t);
    }
    pub fn PyType_FromSpec(spec: *P.TypeSpec) callconv(.c) ?*O {
        return fromSpec(spec, null);
    }
    pub fn PyType_FromSpecWithBases(spec: *P.TypeSpec, bases: ?*O) callconv(.c) ?*O {
        return fromSpec(spec, bases);
    }
    pub fn PyType_FromModuleAndSpec(m: ?*O, spec: *P.TypeSpec, bases: ?*O) callconv(.c) ?*O {
        return withModule(m, fromSpec(spec, bases));
    }
    pub fn PyType_FromMetaclass(meta: ?*O, m: ?*O, spec: *P.TypeSpec, bases: ?*O) callconv(.c) ?*O {
        _ = meta;
        return withModule(m, fromSpec(spec, bases));
    }
    pub fn PyObject_IsInstance(o: *O, cls: *O) callconv(.c) c_int {
        if (!P.isType(cls)) return 0;
        const want: *P.Type = @ptrCast(@alignCast(cls));
        var t: ?*P.Type = if (P.isType(o)) &P.t_type else o.typ;
        while (t) |tt| : (t = tt.base) if (tt == want) return 1;
        return 0;
    }

