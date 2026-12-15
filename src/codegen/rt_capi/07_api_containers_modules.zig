    // Tuplas y listas.
    pub fn PyTuple_New(n: isize) callconv(.c) *O {
        return P.newTupleCap(@intCast(n), @intCast(n));
    }
    pub fn PyList_New(n: isize) callconv(.c) *O {
        return P.newSeq(.list, @intCast(n));
    }
    fn seqSize(o: *O) isize {
        const l = P.seqOf(o) orelse {
            P.setErr(&P.exc_types[3], "expected a sequence");
            return -1;
        };
        return @intCast(l.items.len);
    }
    pub fn PyTuple_Size(o: *O) callconv(.c) isize {
        return seqSize(o);
    }
    pub fn PyList_Size(o: *O) callconv(.c) isize {
        return seqSize(o);
    }
    pub fn seqGet(o: *O, i: isize) ?*O {
        const l = P.seqOf(o) orelse return null;
        if (i < 0 or i >= l.items.len) {
            P.setErr(&P.exc_types[5], if (o.typ == &P.t_tuple) "tuple index out of range" else "list index out of range");
            return null;
        }
        return l.items[@intCast(i)];
    }
    pub fn PyTuple_GetItem(o: *O, i: isize) callconv(.c) ?*O {
        return seqGet(o, i);
    }
    pub fn PyList_GetItem(o: *O, i: isize) callconv(.c) ?*O {
        return seqGet(o, i);
    }
    /// Roba la referencia de `v`.
    pub fn seqSet(o: *O, i: isize, v: ?*O) c_int {
        const l = P.seqOf(o) orelse return -1;
        if (i < 0 or i >= l.items.len) {
            P.decref(v);
            P.setErr(&P.exc_types[5], "assignment index out of range");
            return -1;
        }
        P.decref(l.items[@intCast(i)]);
        l.items[@intCast(i)] = v orelse P.obj(&P.none_obj);
        return 0;
    }
    pub fn PyTuple_SetItem(o: *O, i: isize, v: ?*O) callconv(.c) c_int {
        return seqSet(o, i, v);
    }
    pub fn PyList_SetItem(o: *O, i: isize, v: ?*O) callconv(.c) c_int {
        return seqSet(o, i, v);
    }
    pub fn PyList_Append(o: *O, v: *O) callconv(.c) c_int {
        const l = P.seqOf(o) orelse return -1;
        P.incref(v);
        l.append(P.A, v) catch return -1;
        return 0;
    }
    pub fn PyList_Insert(o: *O, i: isize, v: *O) callconv(.c) c_int {
        const l = P.seqOf(o) orelse return -1;
        const n: isize = @intCast(l.items.len);
        const at: usize = @intCast(@max(0, @min(if (i < 0) i + n else i, n)));
        P.incref(v);
        P.seqPush(o, v);
        const items = P.seqOf(o).?.items;
        std.mem.copyBackwards(*O, items[at + 1 ..], items[at .. items.len - 1]);
        items[at] = v;
        return 0;
    }
    pub fn PyList_AsTuple(o: *O) callconv(.c) ?*O {
        const l = P.seqOf(o) orelse return null;
        const t = P.newTupleCap(0, l.items.len);
        for (l.items) |x| {
            P.incref(x);
            P.seqOf(t).?.append(P.A, x) catch return null;
        }
        return t;
    }
    pub fn PyTuple_GetSlice(o: *O, lo: isize, hi: isize) callconv(.c) ?*O {
        const l = P.seqOf(o) orelse return null;
        const n: isize = @intCast(l.items.len);
        const a: usize = @intCast(@max(0, @min(lo, n)));
        const b: usize = @intCast(@max(@as(isize, @intCast(a)), @min(hi, n)));
        const t = P.newTupleCap(0, b - a);
        for (l.items[a..b]) |x| {
            P.incref(x);
            P.seqOf(t).?.append(P.A, x) catch return null;
        }
        return t;
    }

    // Dicts.
    pub fn PyDict_New() callconv(.c) *O {
        return P.newDict();
    }
    pub fn PyDict_SetItem(o: *O, k: *O, v: *O) callconv(.c) c_int {
        const d = P.dictOf(o) orelse return -1;
        P.dictSet(d, k, v);
        return 0;
    }
    pub fn PyDict_SetItemString(o: *O, k: [*:0]const u8, v: *O) callconv(.c) c_int {
        const ko = P.newStr(std.mem.span(k));
        defer P.decref(ko);
        return PyDict_SetItem(o, ko, v);
    }
    pub fn PyDict_GetItem(o: *O, k: *O) callconv(.c) ?*O {
        const d = P.dictOf(o) orelse return null;
        const i = P.dictFind(d, k) orelse return null;
        return d.vals.items[i];
    }
    pub fn PyDict_GetItemWithError(o: *O, k: *O) callconv(.c) ?*O {
        return PyDict_GetItem(o, k);
    }
    pub fn PyDict_GetItemString(o: *O, k: [*:0]const u8) callconv(.c) ?*O {
        const ko = P.newStr(std.mem.span(k));
        defer P.decref(ko);
        return PyDict_GetItem(o, ko);
    }
    pub fn PyDict_DelItem(o: *O, k: *O) callconv(.c) c_int {
        const d = P.dictOf(o) orelse return -1;
        const i = P.dictFind(d, k) orelse {
            P.setErr(&P.exc_types[4], "key not found");
            return -1;
        };
        P.decref(d.keys.orderedRemove(i));
        defer d.sync();
        P.decref(d.vals.orderedRemove(i));
        return 0;
    }
    pub fn PyDict_Size(o: *O) callconv(.c) isize {
        const d = P.dictOf(o) orelse return -1;
        return @intCast(d.keys.items.len);
    }
    pub fn PyDict_Contains(o: *O, k: *O) callconv(.c) c_int {
        const d = P.dictOf(o) orelse return -1;
        return @intFromBool(P.dictFind(d, k) != null);
    }
    fn dictList(o: *O, which: u8) ?*O {
        const d = P.dictOf(o) orelse return null;
        const l = P.newSeq(.list, 0);
        for (d.keys.items, d.vals.items) |k, v| {
            const x: *O = switch (which) {
                0 => blk: {
                    P.incref(k);
                    break :blk k;
                },
                1 => blk: {
                    P.incref(v);
                    break :blk v;
                },
                else => blk: {
                    const t = P.newSeq(.tuple, 0);
                    P.incref(k);
                    P.incref(v);
                    P.seqOf(t).?.append(P.A, k) catch return null;
                    P.seqOf(t).?.append(P.A, v) catch return null;
                    break :blk t;
                },
            };
            P.seqOf(l).?.append(P.A, x) catch return null;
        }
        return l;
    }
    pub fn PyDict_Keys(o: *O) callconv(.c) ?*O {
        return dictList(o, 0);
    }
    pub fn PyDict_Values(o: *O) callconv(.c) ?*O {
        return dictList(o, 1);
    }
    pub fn PyDict_Items(o: *O) callconv(.c) ?*O {
        return dictList(o, 2);
    }
    pub fn PyDict_Next(o: *O, pos: *isize, k: ?*?*O, v: ?*?*O) callconv(.c) c_int {
        const d = P.dictOf(o) orelse return 0;
        if (pos.* < 0 or pos.* >= d.keys.items.len) return 0;
        const i: usize = @intCast(pos.*);
        if (k) |kp| kp.* = d.keys.items[i];
        if (v) |vp| vp.* = d.vals.items[i];
        pos.* += 1;
        return 1;
    }

    // Módulos.
    pub fn PyModule_Create2(def: *P.ModuleDef, api: c_int) callconv(.c) ?*O {
        _ = api;
        return P.moduleFromDef(def, std.mem.span(def.name));
    }
    pub fn PyModuleDef_Init(def: *P.ModuleDef) callconv(.c) *O {
        def.base.ob.typ = &P.t_moddef;
        def.base.ob.refcnt = P.IMMORTAL;
        return @ptrCast(def);
    }
    pub fn PyModule_AddObjectRef(m: *O, name: [*:0]const u8, v: ?*O) callconv(.c) c_int {
        const val = v orelse return -1;
        P.modSet(m, std.mem.span(name), val);
        return 0;
    }
    pub fn PyModule_AddObject(m: *O, name: [*:0]const u8, v: ?*O) callconv(.c) c_int {
        // Roba la referencia si sale bien.
        const r = PyModule_AddObjectRef(m, name, v);
        if (r == 0) P.decref(v);
        return r;
    }
    pub fn PyModule_Add(m: *O, name: [*:0]const u8, v: ?*O) callconv(.c) c_int {
        const r = PyModule_AddObjectRef(m, name, v);
        P.decref(v);
        return r;
    }
    pub fn PyModule_AddIntConstant(m: *O, name: [*:0]const u8, v: c_long) callconv(.c) c_int {
        const o = P.newInt(v);
        defer P.decref(o);
        return PyModule_AddObjectRef(m, name, o);
    }
    pub fn PyModule_AddStringConstant(m: *O, name: [*:0]const u8, v: [*:0]const u8) callconv(.c) c_int {
        const o = P.newStr(std.mem.span(v));
        defer P.decref(o);
        return PyModule_AddObjectRef(m, name, o);
    }
    pub fn PyModule_AddFunctions(m: *O, ms: [*]P.MethodDef) callconv(.c) c_int {
        P.addMethods(m, ms);
        return 0;
    }
    pub fn PyModule_GetState(m: *O) callconv(.c) ?*anyopaque {
        return P.modOf(m).state;
    }
    pub fn PyModule_GetName(m: *O) callconv(.c) ?[*:0]const u8 {
        const n = P.modOf(m).name;
        return (P.A.dupeZ(u8, n) catch return null).ptr;
    }
    pub fn PyModule_GetDef(m: *O) callconv(.c) ?*P.ModuleDef {
        return P.modOf(m).def;
    }

