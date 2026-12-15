// ── objetos de la extensión dentro de Zython ─────────────────────────
/// Un `PyObject*` de la extensión como valor dinámico: un objeto del
/// runtime (`.obj`) con su tabla, que va por la C-API.
const __ZyPyRef = struct {
    o: *__ZyPy.Obj,
    const P = __ZyPy;
    fn of(p: *anyopaque) *P.Obj {
        return @as(*__ZyPyRef, @ptrCast(@alignCast(p))).o;
    }
    fn strW(p: *anyopaque, w: *__ZyBuf) void {
        const r = __zy_capi_exports.PyObject_Str(of(p)) orelse return w.writeAll("<object>");
        defer P.decref(r);
        w.writeAll(P.strOf(r) orelse "<object>");
    }
    fn reprW(p: *anyopaque, w: *__ZyBuf) void {
        const r = __zy_capi_exports.PyObject_Repr(of(p)) orelse return w.writeAll("<object>");
        defer P.decref(r);
        w.writeAll(P.strOf(r) orelse "<object>");
    }
    fn eq(a: *anyopaque, b: *anyopaque) bool {
        if (of(a) == of(b)) return true;
        return __zy_capi_exports.PyObject_RichCompareBool(of(a), of(b), 2) == 1;
    }
    /// `__iter__`, `__next__`, `__len__`, `__getitem__`, `__contains__` of an
    /// extension's object: what its type's slots do (null: another name).
    fn slotCall(o: *P.Obj, name: []const u8, args: ZyAny) __zy_RErr!?ZyAny {
        if (P.isBox(o) or P.isType(o)) return null;
        const X = __zy_capi_exports;
        const xs = if (args == .none) &[_]ZyAny{} else args.iterSlice();
        if (std.mem.eql(u8, name, "__iter__") and xs.len == 0) {
            const r = X.PyObject_GetIter(o) orelse return P.raisePending();
            defer P.decref(r);
            return P.toZy(r);
        }
        if (std.mem.eql(u8, name, "__next__") and xs.len == 0) {
            const r = X.PyIter_Next(o) orelse {
                if (P.err_type != null) return P.raisePending();
                return __zy_raise(__ZY_STOP_ITERATION, "");
            };
            defer P.decref(r);
            return P.toZy(r);
        }
        if (std.mem.eql(u8, name, "__len__") and xs.len == 0) {
            const n = X.PyObject_Length(o);
            if (n < 0) return P.raisePending();
            return ZyAny.from(ZyInt.fromI64(@intCast(n)));
        }
        if ((std.mem.eql(u8, name, "__getitem__") or std.mem.eql(u8, name, "__contains__")) and xs.len == 1) {
            const k = P.fromZy(xs[0]);
            defer P.decref(k);
            if (std.mem.eql(u8, name, "__contains__")) {
                const c = X.PySequence_Contains(o, k);
                if (c < 0) return P.raisePending();
                return ZyAny.from(c == 1);
            }
            const r = X.PyObject_GetItem(o, k) orelse return P.raisePending();
            defer P.decref(r);
            return P.toZy(r);
        }
        return null;
    }
    /// An attribute of the object (a module's names too).
    fn attrOf(o: *P.Obj, name: []const u8) ?*P.Obj {
        if (!P.isBox(o)) return __ZyPyExt.getAttr(o, name);
        const nz = P.A.dupeZ(u8, name) catch return null;
        defer P.A.free(nz);
        return __zy_capi_exports.PyObject_GetAttrString(o, nz.ptr);
    }
    fn getattr(p: *anyopaque, name: []const u8) ?ZyAny {
        const r = attrOf(of(p), name) orelse {
            P.clearErr();
            return null;
        };
        defer P.decref(r);
        return P.toZy(r);
    }
    fn setattr(p: *anyopaque, name: []const u8, v: ZyAny) bool {
        const pv = P.fromZy(v);
        defer P.decref(pv);
        const ok = __ZyPyExt.setAttr(of(p), name, pv);
        if (!ok) P.clearErr();
        return ok;
    }
    fn vars(p: *anyopaque) ZyDict([]const u8, ZyAny) {
        _ = p;
        return ZyDict([]const u8, ZyAny).init();
    }
    /// `x.metodo(*args, **kwargs)`.
    fn call(p: *anyopaque, name: []const u8, args: ZyAny, kwargs: ZyAny) __zy_RErr!ZyAny {
        // (Called itself: a built-in function, a type, an object with
        // `tp_call`.)
        const o = of(p);
        // The type's slots, by the names Python gives them (`list(p)` of an
        // object whose type has `tp_iter` and `tp_iternext`).
        if (try slotCall(o, name, args)) |v| return v;
        const direct = std.mem.eql(u8, name, "__call__") and __zy_capi_exports.PyCallable_Check(o) != 0 and (P.isBox(o) or P.isType(o) or o.typ.?.call != null);
        if (direct) P.incref(o);
        const m = if (direct) o else attrOf(o, name) orelse return P.raisePending();
        defer P.decref(m);
        const mark = P.syncBegin();
        defer P.syncEnd(mark);
        const pa = P.asTuple(P.fromZy(args));
        defer P.decref(pa);
        const kwv = kwargs.unview();
        const pk: ?*P.Obj = if (kwv == .dict and kwv.asDict().len() > 0) P.fromZy(kwv) else null;
        defer P.decref(pk);
        const r = P.callObj(m, pa, pk) orelse return P.raisePending();
        defer P.decref(r);
        return P.toZy(r);
    }
    /// `a op b` con un objeto de la extensión a un lado: su `nb_*` (el del
    /// primer operando y, si no sabe, el del segundo, como CPython).
    fn binop(a: ZyAny, b: ZyAny, op: u8) __zy_RErr!?ZyAny {
        const pa = P.fromZy(a);
        defer P.decref(pa);
        const pb = P.fromZy(b);
        defer P.decref(pb);
        for ([_]*P.Obj{ pa, pb }) |side| {
            if (P.isBox(side) or P.isType(side)) continue;
            const nm = side.typ.?.as_number orelse continue;
            const f: ?*const P.Bin = switch (op) {
                '+' => nm.add,
                '-' => nm.subtract,
                '*' => nm.multiply,
                '/' => nm.true_divide,
                'f' => nm.floor_divide,
                'm' => nm.remainder,
                '@' => nm.matrix_multiply,
                else => null,
            };
            const fp = f orelse continue;
            const r = fp(pa, pb) orelse {
                const msg = if (P.err_msg) |m| (P.strOf(m) orelse "error") else "error";
                std.debug.panic("{s}", .{msg});
            };
            if (r == P.obj(&P.notimpl_obj)) continue;
            defer P.decref(r);
            return P.toZy(r);
        }
        // `+` de secuencias (`sq_concat`).
        if (op == '+' and !P.isBox(pa) and !P.isType(pa)) if (pa.typ.?.as_sequence) |sm| if (sm.concat) |f| {
            const r = f(pa, pb) orelse return null;
            defer P.decref(r);
            return P.toZy(r);
        };
        return null;
    }
    fn lenOf(p: *anyopaque) __zy_RErr!i64 {
        const n = __zy_capi_exports.PyObject_Length(of(p));
        if (n < 0) return __zy_raise(__ZY_TYPE_ERROR, "object has no len()");
        return n;
    }
    fn getitem(p: *anyopaque, k: ZyAny) __zy_RErr!ZyAny {
        const pk = P.fromZy(k);
        defer P.decref(pk);
        const r = __zy_capi_exports.PyObject_GetItem(of(p), pk) orelse return P.raisePending();
        defer P.decref(r);
        return P.toZy(r);
    }
    /// Todos los elementos (`tp_iter` y `tp_iternext` hasta el final).
    fn iterAll(p: *anyopaque) []const ZyAny {
        const o = of(p);
        var out = ZyList(ZyAny).init();
        const t = o.typ.?;
        if (t.iter == null) {
            // Sin `tp_iter`: por índice con `sq_item` hasta IndexError.
            if (t.as_sequence) |sm| if (sm.item) |item| {
                var i: isize = 0;
                while (item(o, i)) |x| : (i += 1) {
                    out.append(P.toZy(x));
                    P.decref(x);
                }
                P.clearErr();
                return out.slice();
            };
            @panic("TypeError: object is not iterable");
        }
        const it: *P.Obj = t.iter.?(o) orelse @panic("TypeError: object is not iterable");
        defer P.decref(it);
        const next = it.typ.?.iternext orelse return out.slice();
        while (next(it)) |x| {
            out.append(P.toZy(x));
            P.decref(x);
        }
        P.clearErr();
        return out.slice();
    }
    /// Una tabla por tipo de la extensión (el nombre del tipo es suyo).
    var vts: std.AutoHashMapUnmanaged(*P.Type, *__ZyObjVT) = .empty;
    fn vtFor(t: *P.Type) *const __ZyObjVT {
        if (vts.get(t)) |v| return v;
        const v = P.A.create(__ZyObjVT) catch @panic("MemoryError");
        const nm = std.mem.span(t.name);
        v.* = .{
            .typename = nm[if (std.mem.lastIndexOfScalar(u8, nm, '.')) |i| i + 1 else 0..],
            .mro = &.{},
            .str = strW,
            .repr = reprW,
            .eq = eq,
            .getattr = getattr,
            .setattr = setattr,
            .vars = vars,
            .call = call,
            .binop = binop,
            .len = lenOf,
            .getitem = getitem,
            .iter = iterAll,
        };
        vts.put(P.A, t, v) catch {};
        return v;
    }
};

/// Una referencia nueva a `o` como valor de Zython.
fn __zy_pyref(o: *__ZyPy.Obj) ZyAny {
    __ZyPy.incref(o);
    const r = __zy_pool_create(__ZyPyRef);
    r.* = .{ .o = o };
    const t: *__ZyPy.Type = if (__ZyPy.isType(o)) @ptrCast(@alignCast(o)) else o.typ.?;
    return .{ .obj = .{ .ptr = @ptrCast(r), .vt = __ZyPyRef.vtFor(t) } };
}
/// The id of an extension's exception class held as a value (`except
/// _tkinter.TclError`), if `v` is one.
fn __zy_capi_exc_id(v: ZyAny) ?u32 {
    const o = __zy_pyref_obj(v) orelse return null;
    if (!__ZyPy.isType(o)) return null;
    const id = __ZyPy.excIdOf(@ptrCast(@alignCast(o)));
    return if (id == 0) null else id;
}
/// Si `v` es una referencia a un objeto de la extensión, ese objeto.
fn __zy_pyref_obj(v: ZyAny) ?*__ZyPy.Obj {
    if (v != .obj) return null;
    if (v.obj.vt.call != @as(@TypeOf(v.obj.vt.call), __ZyPyRef.call)) return null;
    return __ZyPyRef.of(v.obj.ptr);
}

/// Lo que la extensión dejó en una lista o un dict que recibió, de vuelta en
/// el de Zython (con su tipo de elemento).
fn __zy_capi_writeback(v: anytype, o: *__ZyPy.Obj) void {
    const P = __ZyPy;
    const T = @TypeOf(v);
    if (comptime @typeInfo(T) != .@"struct" or !@hasField(T, "items")) return;
    if (comptime @hasField(T, "hidx")) {
        // Un dict: sus pares.
        const d = P.dictOf(o) orelse return;
        const K = @typeInfo(@FieldType(@typeInfo(@FieldType(T, "items")).pointer.child, "items")).pointer.child;
        const KT = @FieldType(K, "key");
        const VT = @FieldType(K, "value");
        var m = v;
        m.clear();
        for (d.keys.items, d.vals.items) |k, x| m.put(__zy_dyn_as(KT, P.toZy(k)), __zy_dyn_as(VT, P.toZy(x)));
        return;
    }
    const AL = @typeInfo(@FieldType(T, "items")).pointer.child;
    if (comptime @typeInfo(AL) != .@"struct" or !@hasField(AL, "items")) return;
    const E = @typeInfo(@FieldType(AL, "items")).pointer.child;
    if (o.typ != &P.t_list) return;
    v.items.clearRetainingCapacity();
    var m = v;
    for (P.seqOf(o).?.items) |e| m.append(__zy_dyn_as(E, P.toZy(e)));
}

/// Los valores de Zython que una caja guarda (instancias pasadas a la
/// extensión): raíces para el recolector mientras la caja viva.
fn __zy_capi_root(v: *ZyAny) void {
    __ZyGc.extra_roots.append(__ZyGc.side, .{ @intFromPtr(v), @intFromPtr(v) + @sizeOf(ZyAny) }) catch {};
}
fn __zy_capi_unroot(v: *ZyAny) void {
    for (__ZyGc.extra_roots.items, 0..) |r, i| {
        if (r[0] == @intFromPtr(v)) {
            _ = __ZyGc.extra_roots.swapRemove(i);
            return;
        }
    }
}

