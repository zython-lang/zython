// ── lo que llama el programa ──────────────────────────────────────────
/// `ext.nombre(*args, **kwargs)`: `path` es la extensión (la ruta que vio el
/// compilador), `args` una tupla y `kwargs` un dict de textos.
fn __zy___zycapi_call_try(path: []const u8, name: []const u8, args: anytype, kwargs: anytype) __zy_RErr!ZyAny {
    const P = __ZyPy;
    const m = try P.load(path);
    const f = P.modGet(m, name) orelse
        return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "module '{s}' has no attribute '{s}'", .{ P.modOf(m).name, name }) catch "AttributeError");
    const mark = P.syncBegin();
    defer P.syncEnd(mark);
    // Argumento a argumento: después se vuelcan en las listas y dicts de
    // Zython lo que la extensión les hizo en el sitio.
    const Args = @TypeOf(args);
    const is_tup = comptime @typeInfo(Args) == .@"struct" and @typeInfo(Args).@"struct".is_tuple;
    const nf = if (is_tup) @typeInfo(Args).@"struct".fields.len else 0;
    var pys: [nf]*P.Obj = undefined;
    const pa = if (is_tup) blk: {
        const t = P.newTupleCap(0, nf);
        inline for (0..nf) |k| {
            const o = P.fromZy(ZyAny.from(args[k]));
            pys[k] = o;
            P.incref(o);
            P.seqPush(t, o);
        }
        break :blk t;
    } else P.asTuple(P.fromZy(ZyAny.from(args)));
    defer P.decref(pa);
    defer inline for (0..nf) |k| {
        __zy_capi_writeback(args[k], pys[k]);
        P.decref(pys[k]);
    };
    // (A typed dict is held by reference: its items.)
    const zk = ZyAny.from(kwargs).unview();
    const pk: ?*P.Obj = if (zk == .dict and zk.asDict().len() > 0) P.fromZy(zk) else null;
    defer P.decref(pk);
    const r = P.callObj(f, pa, pk) orelse return P.raisePending();
    defer P.decref(r);
    return P.toZy(r);
}
fn __zy___zycapi_call(path: []const u8, name: []const u8, args: anytype, kwargs: anytype) ZyAny {
    return __zy___zycapi_call_try(path, name, args, kwargs) catch __zy_unhandled();
}
/// `ext.nombre` sin llamar (una constante del módulo).
fn __zy___zycapi_get_try(path: []const u8, name: []const u8) __zy_RErr!ZyAny {
    const P = __ZyPy;
    const m = try P.load(path);
    const v = P.modGet(m, name) orelse
        return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "module '{s}' has no attribute '{s}'", .{ P.modOf(m).name, name }) catch "AttributeError");
    return P.toZy(v);
}
fn __zy___zycapi_get(path: []const u8, name: []const u8) ZyAny {
    return __zy___zycapi_get_try(path, name) catch __zy_unhandled();
}

