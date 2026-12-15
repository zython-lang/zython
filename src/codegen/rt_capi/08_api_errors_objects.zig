    // Errores.
    fn excType(o: ?*O) *P.Type {
        const p = o orelse return &P.exc_types[1];
        if (P.isType(p)) return @ptrCast(@alignCast(p));
        // An exception object (`PyErr_GetRaisedException`): its class.
        if (!P.isBox(p)) if (p.typ) |t| if (t.flags & P.F_EXC != 0) return t;
        const t: *P.Type = @ptrCast(@alignCast(p));
        return t;
    }
    pub fn PyErr_SetString(t: *O, msg: [*:0]const u8) callconv(.c) void {
        P.setErr(excType(t), std.mem.span(msg));
    }
    pub fn PyErr_SetObject(t: *O, v: ?*O) callconv(.c) void {
        P.clearErr();
        P.err_type = excType(t);
        P.incref(v);
        P.err_msg = v;
    }
    pub fn PyErr_SetNone(t: *O) callconv(.c) void {
        P.setErr(excType(t), "");
    }
    pub fn PyErr_Occurred() callconv(.c) ?*O {
        return @ptrCast(P.err_type);
    }
    pub fn PyErr_Clear() callconv(.c) void {
        P.clearErr();
    }
    pub fn PyErr_NoMemory() callconv(.c) ?*O {
        P.setErr(&P.exc_types[18], "");
        return null;
    }
    pub fn PyErr_BadArgument() callconv(.c) c_int {
        P.setErr(&P.exc_types[3], "bad argument type for built-in operation");
        return 0;
    }
    pub fn PyErr_BadInternalCall() callconv(.c) void {
        P.setErr(&P.exc_types[21], "bad argument to internal function");
    }
    fn isSub(t: *P.Type, base: *P.Type) bool {
        if (t == base) return true;
        const a = P.excIdOf(t);
        const b = P.excIdOf(base);
        if (a != 0 and b != 0) return __zy_exc_isa(a, b);
        return false;
    }
    pub fn PyErr_GivenExceptionMatches(given: ?*O, exc: ?*O) callconv(.c) c_int {
        const g = given orelse return 0;
        const e = exc orelse return 0;
        // Una tupla de excepciones: cualquiera.
        if (e.typ == &P.t_tuple) {
            for (P.seqOf(e).?.items) |x| if (PyErr_GivenExceptionMatches(g, x) != 0) return 1;
            return 0;
        }
        return @intFromBool(isSub(excType(g), excType(e)));
    }
    pub fn PyErr_ExceptionMatches(exc: ?*O) callconv(.c) c_int {
        return PyErr_GivenExceptionMatches(@ptrCast(P.err_type), exc);
    }
    pub fn PyErr_Fetch(t: *?*O, v: *?*O, tb: *?*O) callconv(.c) void {
        t.* = @ptrCast(P.err_type);
        v.* = P.err_msg;
        tb.* = null;
        P.err_type = null;
        P.err_msg = null;
    }
    pub fn PyErr_Restore(t: ?*O, v: ?*O, tb: ?*O) callconv(.c) void {
        _ = tb;
        P.clearErr();
        if (t) |tt| P.err_type = excType(tt);
        P.err_msg = v;
    }
    pub fn PyErr_NewException(name: [*:0]const u8, base: ?*O, dict: ?*O) callconv(.c) ?*O {
        _ = dict;
        const full = std.mem.span(name);
        const short = full[if (std.mem.lastIndexOfScalar(u8, full, '.')) |i| i + 1 else 0..];
        const t = P.A.create(P.Type) catch return null;
        const b = excType(base);
        t.* = .{ .typ = &P.t_type, .name = (P.A.dupeZ(u8, short) catch return null).ptr, .flags = P.F_EXC | P.F_TYPE | P.F_BASETYPE, .base = b };
        const bid = P.excIdOf(b);
        // A class of its own (`except _tkinter.TclError` catches it, not
        // every Exception), named as CPython names it (`_tkinter.TclError`).
        const id = __zy_dyn_exc_new(P.A.dupe(u8, full) catch return null, if (base == null or bid == 0) __ZY_EXCEPTION else bid);
        P.user_exc.append(P.A, .{ .t = t, .id = id }) catch {};
        return @ptrCast(t);
    }
    pub fn PyErr_NewExceptionWithDoc(name: [*:0]const u8, doc: ?[*:0]const u8, base: ?*O, dict: ?*O) callconv(.c) ?*O {
        _ = doc;
        return PyErr_NewException(name, base, dict);
    }
    pub fn PyErr_WarnEx(cat: ?*O, msg: [*:0]const u8, level: isize) callconv(.c) c_int {
        _ = cat;
        _ = level;
        __zy_write_stderr("Warning: ");
        __zy_write_stderr(std.mem.span(msg));
        __zy_write_stderr("\n");
        return 0;
    }
    pub fn PyErr_Print() callconv(.c) void {
        if (P.err_type) |t| {
            __zy_write_stderr(std.mem.span(t.name));
            __zy_write_stderr("\n");
        }
        P.clearErr();
    }

    // Objetos.
    pub fn PyObject_Str(o: *O) callconv(.c) ?*O {
        if (!P.isBox(o)) {
            if (!P.isType(o)) if (o.typ.?.str orelse o.typ.?.repr) |f| return f(o);
            return defaultRepr(o);
        }
        return P.newStr(__zy_str(P.toZy(o)));
    }
    pub fn PyObject_Repr(o: *O) callconv(.c) ?*O {
        if (!P.isBox(o)) {
            if (!P.isType(o)) if (o.typ.?.repr) |f| return f(o);
            return defaultRepr(o);
        }
        return P.newStr(__zy_repr(P.toZy(o)));
    }
    fn defaultRepr(o: *O) ?*O {
        if (P.isType(o)) {
            const t: *P.Type = @ptrCast(@alignCast(o));
            return P.newStr(std.fmt.allocPrint(P.A, "<class '{s}'>", .{t.name}) catch "<class>");
        }
        return P.newStr(std.fmt.allocPrint(P.A, "<{s} object at 0x{x}>", .{ o.typ.?.name, @intFromPtr(o) }) catch "<object>");
    }
    pub fn PyObject_IsTrue(o: *O) callconv(.c) c_int {
        if (!P.isBox(o)) {
            if (P.isType(o)) return 1;
            const t = o.typ.?;
            if (t.as_number) |nm| if (nm.bool_) |f| return f(o);
            if (t.as_mapping) |mm| if (mm.length) |f| return @intFromBool(f(o) != 0);
            if (t.as_sequence) |sm| if (sm.length) |f| return @intFromBool(f(o) != 0);
            return 1;
        }
        return @intFromBool(__zy_truthy(P.toZy(o)));
    }
    pub fn PyObject_Not(o: *O) callconv(.c) c_int {
        return 1 - PyObject_IsTrue(o);
    }
    pub fn PyObject_Length(o: *O) callconv(.c) isize {
        if (!P.isBox(o) and !P.isType(o)) {
            const t = o.typ.?;
            if (t.as_sequence) |sm| if (sm.length) |f| return f(o);
            if (t.as_mapping) |mm| if (mm.length) |f| return f(o);
        }
        if (P.seqOf(o)) |l| return @intCast(l.items.len);
        if (P.dictOf(o)) |d| return @intCast(d.keys.items.len);
        if (P.strOf(o)) |s| return @intCast(std.unicode.utf8CountCodepoints(s) catch s.len);
        P.setErr(&P.exc_types[3], std.fmt.allocPrint(P.A, "object of type '{s}' has no len()", .{o.typ.?.name}) catch "TypeError");
        return -1;
    }
    pub fn PyObject_Size(o: *O) callconv(.c) isize {
        return PyObject_Length(o);
    }
    pub fn PyObject_Type(o: *O) callconv(.c) *O {
        const t: *O = @ptrCast(o.typ.?);
        return t;
    }
    /// Métodos especiales de los tipos incorporados (`int.__abs__`, …): los
    /// módulos los guardan para llamarlos sin pasar por una subclase.
    fn dAbs(_: ?*O, a: ?*O) callconv(.c) ?*O {
        return PyNumber_Absolute(a.?);
    }
    fn dIndex(_: ?*O, a: ?*O) callconv(.c) ?*O {
        return PyNumber_Index(a.?);
    }
    fn dInt(_: ?*O, a: ?*O) callconv(.c) ?*O {
        return PyNumber_Long(a.?);
    }
    fn dFloat(_: ?*O, a: ?*O) callconv(.c) ?*O {
        return PyNumber_Float(a.?);
    }
    fn dStr(_: ?*O, a: ?*O) callconv(.c) ?*O {
        return PyObject_Str(a.?);
    }
    fn dRepr(_: ?*O, a: ?*O) callconv(.c) ?*O {
        return PyObject_Repr(a.?);
    }
    fn dHash(_: ?*O, a: ?*O) callconv(.c) ?*O {
        const h = PyObject_Hash(a.?);
        return if (h == -1 and P.err_type != null) null else P.newInt(h);
    }
    var dunders = [_]P.MethodDef{
        .{ .name = "__abs__", .meth = @ptrCast(&dAbs), .flags = P.METH_O, .doc = null },
        .{ .name = "__index__", .meth = @ptrCast(&dIndex), .flags = P.METH_O, .doc = null },
        .{ .name = "__int__", .meth = @ptrCast(&dInt), .flags = P.METH_O, .doc = null },
        .{ .name = "__float__", .meth = @ptrCast(&dFloat), .flags = P.METH_O, .doc = null },
        .{ .name = "__str__", .meth = @ptrCast(&dStr), .flags = P.METH_O, .doc = null },
        .{ .name = "__repr__", .meth = @ptrCast(&dRepr), .flags = P.METH_O, .doc = null },
        .{ .name = "__hash__", .meth = @ptrCast(&dHash), .flags = P.METH_O, .doc = null },
    };
    fn builtinDunder(o: *O, name: []const u8) ?*O {
        const t: *P.Type = @ptrCast(@alignCast(o));
        const numeric = t == &P.t_int or t == &P.t_float or t == &P.t_bool;
        if (!numeric and t != &P.t_str and t != &P.t_bytes and t != &P.t_tuple) return null;
        for (&dunders) |*d| {
            const nm = std.mem.span(d.name.?);
            if (!std.mem.eql(u8, nm, name)) continue;
            const ok = numeric or std.mem.eql(u8, nm, "__str__") or std.mem.eql(u8, nm, "__repr__") or std.mem.eql(u8, nm, "__hash__");
            if (!ok) return null;
            const f = P.box(.cfunc);
            f.extra = @ptrCast(d);
            return P.obj(f);
        }
        return null;
    }
    pub fn PyObject_GetAttrString(o: *O, name: [*:0]const u8) callconv(.c) ?*O {
        // Un objeto de Zython: sus campos, o sus métodos si su clase los
        // expone a C.
        if (o.typ == &P.t_zyobj) {
            const z: *ZyAny = @ptrCast(@alignCast(P.bx(o).extra.?));
            if (z.* == .obj) {
                const nm = std.mem.span(name);
                if (z.obj.vt.getattr(z.obj.ptr, nm)) |v| return P.fromZy(v);
                if (z.obj.vt.call != null) return P.zyBound(z.*, nm);
            }
        }
        if (P.isType(o)) {
            if (builtinDunder(o, std.mem.span(name))) |f| return f;
        }
        if (!P.isBox(o)) return __ZyPyExt.getAttr(o, std.mem.span(name));
        if (o.typ == &P.t_module) {
            if (P.modGet(o, std.mem.span(name))) |v| {
                P.incref(v);
                return v;
            }
        }
        P.setErr(&P.exc_types[10], std.fmt.allocPrint(P.A, "'{s}' object has no attribute '{s}'", .{ o.typ.?.name, name }) catch "AttributeError");
        return null;
    }
    pub fn PyObject_HasAttrString(o: *O, name: [*:0]const u8) callconv(.c) c_int {
        if (!P.isBox(o)) {
            const r = __ZyPyExt.getAttr(o, std.mem.span(name)) orelse {
                P.clearErr();
                return 0;
            };
            P.decref(r);
            return 1;
        }
        if (o.typ == &P.t_module) return @intFromBool(P.modGet(o, std.mem.span(name)) != null);
        return 0;
    }
    pub fn PyObject_SetAttrString(o: *O, name: [*:0]const u8, v: ?*O) callconv(.c) c_int {
        if (!P.isBox(o)) return if (v != null and __ZyPyExt.setAttr(o, std.mem.span(name), v.?)) 0 else -1;
        if (o.typ == &P.t_module) {
            if (v) |vv| P.modSet(o, std.mem.span(name), vv);
            return 0;
        }
        P.setErr(&P.exc_types[10], "cannot set attribute");
        return -1;
    }
    pub fn PyObject_GetItem(o: *O, k: *O) callconv(.c) ?*O {
        if (!P.isBox(o) and !P.isType(o)) {
            const t = o.typ.?;
            if (t.as_mapping) |mm| if (mm.subscript) |f| return f(o, k);
            if (t.as_sequence) |sm| if (sm.item) |f| {
                const i = asI64(k) orelse return null;
                return f(o, i);
            };
        }
        if (P.dictOf(o)) |d| {
            const i = P.dictFind(d, k) orelse {
                P.setErr(&P.exc_types[4], __zy_repr(P.toZy(k)));
                return null;
            };
            P.incref(d.vals.items[i]);
            return d.vals.items[i];
        }
        if (P.seqOf(o) != null) {
            const i = asI64(k) orelse return null;
            const n: i64 = @intCast(P.seqOf(o).?.items.len);
            const x = seqGet(o, if (i < 0) i + n else i) orelse return null;
            P.incref(x);
            return x;
        }
        P.setErr(&P.exc_types[3], "object is not subscriptable");
        return null;
    }
    pub fn PyObject_SetItem(o: *O, k: *O, v: *O) callconv(.c) c_int {
        if (P.dictOf(o)) |d| {
            P.dictSet(d, k, v);
            return 0;
        }
        if (P.seqOf(o) != null) {
            const i = asI64(k) orelse return -1;
            P.incref(v);
            return seqSet(o, i, v);
        }
        P.setErr(&P.exc_types[3], "object does not support item assignment");
        return -1;
    }
    pub fn PyObject_Call(f: *O, args: *O, kw: ?*O) callconv(.c) ?*O {
        return P.callObj(f, args, kw);
    }
    pub fn PyObject_CallObject(f: *O, args: ?*O) callconv(.c) ?*O {
        const a = args orelse P.newSeq(.tuple, 0);
        defer if (args == null) P.decref(a);
        return P.callObj(f, a, null);
    }
    pub fn PyObject_RichCompare(a: *O, b: *O, op: c_int) callconv(.c) ?*O {
        if (!P.isBox(a) and !P.isType(a)) if (a.typ.?.richcompare) |f| return f(a, b, op);
        if (!P.isBox(b) and !P.isType(b)) if (b.typ.?.richcompare) |f| {
            const swapped: c_int = switch (op) {
                0 => 4,
                1 => 5,
                4 => 0,
                5 => 1,
                else => op,
            };
            return f(b, a, swapped);
        };
        return PyBool_FromLong(PyObject_RichCompareBool(a, b, op));
    }
    pub fn PyObject_RichCompareBool(a: *O, b: *O, op: c_int) callconv(.c) c_int {
        if (a == b and (op == 2 or op == 1 or op == 5)) return 1;
        if ((!P.isBox(a) and !P.isType(a) and a.typ.?.richcompare != null) or (!P.isBox(b) and !P.isType(b) and b.typ.?.richcompare != null)) {
            const r = PyObject_RichCompare(a, b, op) orelse return -1;
            defer P.decref(r);
            return PyObject_IsTrue(r);
        }
        const x = P.toZy(a);
        const y = P.toZy(b);
        return @intFromBool(switch (op) {
            0 => x.order(y) < 0,
            1 => x.order(y) <= 0,
            2 => __zy_deep_eq(x, y),
            3 => !__zy_deep_eq(x, y),
            4 => x.order(y) > 0,
            else => x.order(y) >= 0,
        });
    }
    pub fn PyObject_Hash(o: *O) callconv(.c) isize {
        if (!P.isBox(o)) {
            if (!P.isType(o)) if (o.typ.?.hash) |f| return f(o);
            return @bitCast(@intFromPtr(o) >> 4);
        }
        return @intCast(__zy_hash(P.toZy(o)).toI64());
    }
    pub fn PyType_GetFlags(t: *P.Type) callconv(.c) c_ulong {
        return t.flags;
    }
    pub fn PyType_IsSubtype(a: *P.Type, b: *P.Type) callconv(.c) c_int {
        if (a == b or b == &P.t_object) return 1;
        var t: ?*P.Type = a.base;
        while (t) |tt| : (t = tt.base) if (tt == b) return 1;
        if (b == &P.t_int and a == &P.t_bool) return 1;
        return @intFromBool(isSub(a, b));
    }
    pub fn PyCallable_Check(o: *O) callconv(.c) c_int {
        if (o.typ == &P.t_cfunc or o.typ == &P.t_zymeth or P.isType(o)) return 1;
        // A function, method, class or callable object of the program.
        if (o.typ == &P.t_zyobj) return @intFromBool(P.zyCallable(@as(*ZyAny, @ptrCast(@alignCast(P.bx(o).extra.?))).*));
        return @intFromBool(!P.isBox(o) and o.typ != null and o.typ.?.call != null);
    }

