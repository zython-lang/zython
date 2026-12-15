// ── objetos y tipos de la extensión ──────────────────────────────────
const __ZyPyExt = struct {
    const P = __ZyPy;
    const O = P.Obj;

    /// Crear una instancia: `tp_new` y después `tp_init`.
    fn callType(t: *P.Type, args: *O, kw: ?*O) ?*O {
        const nw = t.new orelse {
            P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "cannot create '{s}' instances", .{t.name}) catch "TypeError");
            return null;
        };
        const o = nw(t, args, kw) orelse return null;
        if (t.init) |ini| {
            if (ini(o, args, kw) < 0) {
                P.decref(o);
                return null;
            }
        }
        return o;
    }

    fn findMethod(t0: *P.Type, name: []const u8) ?*P.MethodDef {
        var t: ?*P.Type = t0;
        while (t) |tt| : (t = tt.base) {
            if (tt.methods) |ms| {
                var k: usize = 0;
                while (ms[k].name) |n| : (k += 1) if (std.mem.eql(u8, std.mem.span(n), name)) return &ms[k];
            }
        }
        return null;
    }
    fn findMember(t0: *P.Type, name: []const u8) ?*P.MemberDef {
        var t: ?*P.Type = t0;
        while (t) |tt| : (t = tt.base) {
            if (tt.members) |ms| {
                var k: usize = 0;
                while (ms[k].name) |n| : (k += 1) if (std.mem.eql(u8, std.mem.span(n), name)) return &ms[k];
            }
        }
        return null;
    }
    fn findGetSet(t0: *P.Type, name: []const u8) ?*P.GetSetDef {
        var t: ?*P.Type = t0;
        while (t) |tt| : (t = tt.base) {
            if (tt.getset) |gs| {
                var k: usize = 0;
                while (gs[k].name) |n| : (k += 1) if (std.mem.eql(u8, std.mem.span(n), name)) return &gs[k];
            }
        }
        return null;
    }

    /// Un campo (`PyMemberDef`): leído de la memoria del objeto.
    fn readMember(o: *O, m: *P.MemberDef) ?*O {
        const base: [*]u8 = @ptrCast(o);
        const at = base + @as(usize, @intCast(m.offset));
        return switch (m.type) {
            0 => P.newInt(@as(*align(1) i16, @ptrCast(at)).*),
            1 => P.newInt(@as(*align(1) c_int, @ptrCast(at)).*),
            2, 17, 19 => P.newInt(@as(*align(1) i64, @ptrCast(at)).*),
            3 => P.newFloat(@as(*align(1) f32, @ptrCast(at)).*),
            4 => P.newFloat(@as(*align(1) f64, @ptrCast(at)).*),
            5 => if (@as(*align(1) ?[*:0]const u8, @ptrCast(at)).*) |sp| P.newStr(std.mem.span(sp)) else blk: {
                P.incref(P.obj(&P.none_obj));
                break :blk P.obj(&P.none_obj);
            },
            6, 16 => blk: {
                const v = @as(*align(1) ?*O, @ptrCast(at)).* orelse {
                    if (m.type == 16) {
                        P.setErr(&P.exc_types[10], std.mem.span(m.name.?));
                        break :blk null;
                    }
                    P.incref(P.obj(&P.none_obj));
                    break :blk P.obj(&P.none_obj);
                };
                P.incref(v);
                break :blk v;
            },
            7 => P.newStr(@as([*]const u8, @ptrCast(at))[0..1]),
            8 => P.newInt(@as(*align(1) i8, @ptrCast(at)).*),
            9 => P.newInt(@as(*align(1) u8, @ptrCast(at)).*),
            10 => P.newInt(@as(*align(1) c_uint, @ptrCast(at)).*),
            11 => P.newInt(@as(*align(1) u16, @ptrCast(at)).*),
            12, 18 => P.newInt(@bitCast(@as(*align(1) u64, @ptrCast(at)).*)),
            14 => __zy_capi_exports.PyBool_FromLong(@as(*align(1) u8, @ptrCast(at)).*),
            else => blk: {
                P.incref(P.obj(&P.none_obj));
                break :blk P.obj(&P.none_obj);
            },
        };
    }
    fn writeMember(o: *O, m: *P.MemberDef, v: *O) bool {
        if (m.flags & 1 != 0) { // READONLY
            P.setErr(&P.exc_types[10], "readonly attribute");
            return false;
        }
        const E = __zy_capi_exports;
        const base: [*]u8 = @ptrCast(o);
        const at = base + @as(usize, @intCast(m.offset));
        switch (m.type) {
            0 => @as(*align(1) i16, @ptrCast(at)).* = @truncate(E.PyLong_AsLong(v)),
            1 => @as(*align(1) c_int, @ptrCast(at)).* = @truncate(E.PyLong_AsLong(v)),
            2, 17, 19 => @as(*align(1) i64, @ptrCast(at)).* = E.PyLong_AsLong(v),
            3 => @as(*align(1) f32, @ptrCast(at)).* = @floatCast(E.PyFloat_AsDouble(v)),
            4 => @as(*align(1) f64, @ptrCast(at)).* = E.PyFloat_AsDouble(v),
            6, 16 => {
                const slot = @as(*align(1) ?*O, @ptrCast(at));
                P.incref(v);
                const old = slot.*;
                slot.* = v;
                P.decref(old);
            },
            14 => @as(*align(1) u8, @ptrCast(at)).* = @intCast(E.PyObject_IsTrue(v)),
            else => {
                P.setErr(&P.exc_types[3], "member type not supported by Zython");
                return false;
            },
        }
        return P.err_type == null;
    }

    /// Un método ligado: una función de C con `self` puesto.
    fn bound(o: *O, md: *P.MethodDef) *O {
        const f = P.box(.cfunc);
        f.extra = @ptrCast(md);
        // METH_CLASS: el tipo; METH_STATIC: nada.
        const self_o: ?*O = if (md.flags & 0x0010 != 0) @ptrCast(o.typ.?) else if (md.flags & 0x0020 != 0) null else o;
        P.incref(self_o);
        f.self_obj = self_o;
        return P.obj(f);
    }

    /// `o.name` sobre un objeto de la extensión (o uno de sus tipos).
    fn getAttr(o: *O, name: []const u8) ?*O {
        const t: *P.Type = if (P.isType(o)) @ptrCast(@alignCast(o)) else o.typ.?;
        if (!P.isType(o)) {
            if (t.getattro) |ga| if (ga != &__zy_capi_exports.PyObject_GenericGetAttr) {
                const k = P.newStr(name);
                defer P.decref(k);
                return ga(o, k);
            };
        }
        if (findMethod(t, name)) |md| return bound(o, md);
        if (!P.isType(o)) {
            if (findMember(t, name)) |m| return readMember(o, m);
            if (findGetSet(t, name)) |g| if (g.get) |get| return get(o, g.closure);
        }
        if (classAttr(t, name)) |v| {
            P.incref(v);
            return v;
        }
        if (std.mem.eql(u8, name, "__name__") and P.isType(o)) return P.newStr(std.mem.span(__zy_capi_exports._PyType_Name(t)));
        P.setErr(&P.exc_types[10], std.fmt.allocPrint(P.A, "'{s}' object has no attribute '{s}'", .{ t.name, name }) catch "AttributeError");
        return null;
    }
    /// Un atributo de clase: el `tp_dict` del tipo o de sus bases.
    fn classAttr(t0: *P.Type, name: []const u8) ?*O {
        var t: ?*P.Type = t0;
        while (t) |tt| : (t = tt.base) {
            const d = P.dictOf(tt.dict orelse continue) orelse continue;
            for (d.keys.items, d.vals.items) |k, v| if (P.strOf(k)) |ks| if (std.mem.eql(u8, ks, name)) return v;
        }
        return null;
    }
    fn setAttr(o: *O, name: []const u8, v: *O) bool {
        if (P.isType(o)) {
            const tt: *P.Type = @ptrCast(@alignCast(o));
            if (tt.dict == null) tt.dict = P.newDict();
            const k = P.newStr(name);
            defer P.decref(k);
            P.dictSet(P.dictOf(tt.dict.?).?, k, v);
            return true;
        }
        const t = o.typ.?;
        if (t.setattro) |sa| if (sa != &__zy_capi_exports.PyObject_GenericSetAttr) {
            const k = P.newStr(name);
            defer P.decref(k);
            return sa(o, k, v) == 0;
        };
        if (findMember(t, name)) |m| return writeMember(o, m, v);
        if (findGetSet(t, name)) |g| if (g.set) |set| return set(o, v, g.closure) == 0;
        P.setErr(&P.exc_types[10], std.fmt.allocPrint(P.A, "'{s}' object has no attribute '{s}'", .{ t.name, name }) catch "AttributeError");
        return false;
    }
};

