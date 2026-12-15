// ---- Métodos y funciones por nombre (rt_dynmeth.zig) ----
//
// Las tablas `__zy_eval_fns`/`__zy_eval_meths` (codegen/mod/program.zig,
// `emitEvalTable`): cada entrada pasa argumentos dinámicos a los tipos de una
// especialización. Las usan `eval`/`exec` y las llamadas por nombre
// (`getattr(obj, nombre)(...)`, un método ligado como valor).

/// Una función compilada que se puede llamar con argumentos dinámicos.
/// `min_arity`: with parameters that have literal defaults, the fewest
/// arguments it takes (the call fills in the rest).
/// A class's constructor taking a positional tuple and a keyword dict
/// (`desugar classValueFactories`), by the class's name.
/// `vt`: the vtable of its instances, which is the class (none for a type of
/// `collections`, a list or dict of the runtime: by its name). `raw`: a new
/// object of it that no `__init__` built (`object.__new__(cls)`), for a class
/// whose objects live on the heap.
const __ZeCtor = struct { name: []const u8, vt: ?*const __ZyObjVT, call: *const fn (ZyAny, ZyAny) __zy_RErr!ZyAny, raw: ?*const fn () ZyAny = null };
/// `C(*args, **kwargs)` with `C` a class held as a value: the constructor of
/// that very class (another of the same name is another class), or of the
/// one of that name when only its name is known.
fn __zy_class_call(p: *anyopaque, name: []const u8, args: ZyAny, kw: ZyAny) __zy_RErr!ZyAny {
    const c: *__ZyClassObj = @ptrCast(@alignCast(p));
    // `C.m(args)` by name: what the class holds under it, called.
    if (!std.mem.eql(u8, name, "__call__")) {
        const cv: ZyAny = .{ .obj = __ZyObj.of(c) };
        const f = __zy_getattr_opt(cv, name) orelse return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "type object '{s}' has no attribute '{s}'", .{ c.__name__, name }) catch "AttributeError");
        var xs = ZyList(ZyAny).init();
        for (args.iterSlice()) |a| xs.append(a);
        return __zy_call_obj_try(f, xs, kw);
    }
    if (comptime __zy_has_rt_classes) {
        if (c.__zy_rt) |r| return __zy_rt_class_call(@ptrCast(@alignCast(r)), args, kw);
        // `type` called with three arguments (`meta(name, bases, ns)`): a class
        // made at run time, of the module that calls it.
        if (c.builtin and std.mem.eql(u8, c.__name__, "type") and args.iterSlice().len == 3) {
            const xs = args.iterSlice();
            return __zy_type_new(xs[0], xs[1], xs[2], if (kw == .none) ZyAny.from(ZyDict(ZyAny, ZyAny).init()) else kw, __zy_cur_module());
        }
    }
    const kwd = if (kw == .none) ZyAny.from(ZyDict(ZyAny, ZyAny).init()) else kw;
    if (c.vt) |v| {
        for (__zy_ctor_table) |e| if (e.vt) |ev| if (ev == v) return e.call(args, kwd);
    } else for (__zy_ctor_table) |e| if (std.mem.eql(u8, e.name, c.__name__)) return e.call(args, kwd);
    // A builtin type: what calling it builds (`int("5")`).
    if (c.builtin) return __zy_builtin_apply_kw(c.__name__, args.iterSlice(), kw);
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "cannot build a '{s}' from a value here", .{c.__name__}) catch "TypeError");
}
/// `object.__new__(cls)` with `cls` a class held as a value: a new object of
/// that very class with none of its fields set (its `__init__` did not run).
fn __zy_class_rawnew(cls: ZyAny) __zy_RErr!ZyAny {
    if (cls != .obj or cls.obj.vt != __zy_obj_vt(__ZyClassObj))
        return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "object.__new__(X): X is not a type object ({s})", .{__zy_type_repr_name(__zy_dyn_typename(cls))}) catch "TypeError");
    const c: *__ZyClassObj = @ptrCast(@alignCast(cls.obj.ptr));
    if (comptime __zy_has_rt_classes) {
        if (c.__zy_rt) |r| return __zy_rt_new_object(@ptrCast(@alignCast(r)));
    }
    if (c.vt) |v| {
        for (__zy_ctor_table) |e| if (e.vt) |ev| if (ev == v) if (e.raw) |r| return r();
    } else for (__zy_ctor_table) |e| if (std.mem.eql(u8, e.name, c.__name__)) if (e.raw) |r| return r();
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "cannot build a '{s}' from a value here", .{c.__name__}) catch "TypeError");
}
/// `f(*args, k=v)` with `f` dynamic.
fn __zy_dyn_call_kw_try(f_in: anytype, args: anytype, kw: ZyAny) __zy_RErr!ZyAny {
    const f: ZyAny = if (comptime @typeInfo(@TypeOf(f_in)) == .optional)
        (f_in orelse return __zy_raise(__ZY_TYPE_ERROR, "'NoneType' object is not callable"))
    else
        f_in;
    var xs = ZyList(ZyAny).init();
    inline for (args) |a| xs.append(ZyAny.from(a));
    return __zy_call_obj_try(f, xs, kw);
}
/// A dynamic value called with these arguments: by its table's `call` (a
/// function, a class, a bound method: keywords too), else by its class's
/// `__call__` (positional arguments).
/// An object whose table lists its methods (an open file, an object of
/// the program) and no `__call__` is not callable: its table's `call` takes
/// a method's name.
fn __zy_check_callable(f: ZyAny) __zy_RErr!void {
    if (f.obj.vt.program_class and f.obj.vt.rt == null and __zy_vt_has_ns_override(f.obj.vt, "__call__")) {
        if (__zy_vt_lookup(f.obj.vt, "__call__") != null) return;
        _ = try __zy_not_callable(f);
        return;
    }
    if (f.obj.vt.meths.len == 0) return;
    for (f.obj.vt.meths) |m| if (std.mem.eql(u8, m, "__call__")) return;
    _ = try __zy_not_callable(f);
}
/// Python's TypeError for calling what is not callable: a class of the
/// program by its name, a built-in type by its full one
/// (`'_io.BufferedReader' object is not callable`), as CPython names them.
fn __zy_not_callable(f: ZyAny) __zy_RErr!ZyAny {
    const r = if (f == .obj) f.obj.vt.typename else __zy_dyn_typename(f);
    const full = if (std.mem.indexOfScalar(u8, r, '\'')) |a| (if (std.mem.lastIndexOfScalar(u8, r, '\'')) |b| (if (b > a) r[a + 1 .. b] else r) else r) else r;
    const name = if (f == .obj and f.obj.vt.program_class) __zy_type_repr_name(r) else full;
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object is not callable", .{name}) catch "TypeError");
}
fn __zy_call_obj_slice_try(f: ZyAny, av: []const ZyAny) __zy_RErr!ZyAny {
    if (f == .obj) {
        if (f.obj.vt.call_fast) |cf| return cf(f.obj.ptr, av);
        try __zy_check_callable(f);
        if (f.obj.vt.call) |c| {
            var xs = ZyList(ZyAny).init();
            for (av) |a| xs.append(a);
            return c(f.obj.ptr, "__call__", .{ .tuple = __zy_box_handle(xs) }, ZyAny.fromNone());
        }
        if (try __zy_meth_call_kw(f, "__call__", av, ZyAny.fromNone())) |v| return v;
        if (f.obj.vt.callobj) |c| return c(f.obj.ptr, av, ZyAny.fromNone());
    }
    return __zy_not_callable(f);
}
fn __zy_call_obj_try(f: ZyAny, xs: ZyList(ZyAny), kw: ZyAny) __zy_RErr!ZyAny {
    if (f == .obj) {
        if (f.obj.vt.call_fast) |cf| {
            if (kw == .none or (kw == .dict and kw.asDict().len() == 0)) return cf(f.obj.ptr, xs.slice());
        }
        try __zy_check_callable(f);
        if (f.obj.vt.call) |c| return c(f.obj.ptr, "__call__", .{ .tuple = __zy_box_handle(xs) }, kw);
        // An object of the program: its `__call__`, bound as any of its
        // methods called by name (every specialization, not only the one
        // of dynamic arguments).
        if (try __zy_meth_call_kw(f, "__call__", xs.slice(), kw)) |v| return v;
        if (f.obj.vt.callobj) |c| return c(f.obj.ptr, xs.slice(), kw);
    }
    return __zy_not_callable(f);
}
/// `f(a, *xs, k=v, **d)` with `f` dynamic: the arguments joined when it
/// runs.
fn __zy_dyn_call_star_try(f_in: anytype, pos: anytype, star: anytype, kwargs: ZyAny, dstar: anytype) __zy_RErr!ZyAny {
    const f: ZyAny = if (comptime @typeInfo(@TypeOf(f_in)) == .optional)
        (f_in orelse return __zy_raise(__ZY_TYPE_ERROR, "'NoneType' object is not callable"))
    else
        ZyAny.from(f_in);
    var xs = ZyList(ZyAny).init();
    xs.is_tuple = true;
    inline for (pos) |p| xs.append(ZyAny.from(p));
    if (comptime @TypeOf(star) != @TypeOf(null)) {
        for (ZyAny.from(star).iterSlice()) |v| xs.append(v);
    }
    var kw = kwargs;
    if (comptime @TypeOf(dstar) != @TypeOf(null)) {
        const dv = ZyAny.from(dstar).builtinValue();
        if (dv != .dict) return __zy_raise(__ZY_TYPE_ERROR, "argument after ** must be a mapping");
        for (dv.asDict().items.items) |e| if (e.used) kw.asDict().put(e.key, e.value);
    }
    return __zy_call_obj_try(f, xs, kw);
}
/// The call of an entry of `__zy_eval_meths` that no call by name runs.
fn __ze_never(_: []const ZyAny) __zy_RErr!?ZyAny {
    return null;
}
/// `sig` and `bound`: its real signature and the call with the arguments
/// already bound to it (`__zy_bind_rt`; null: a parameter's default), for
/// the calls that bring keywords; `call` takes positional arguments only.
const __ZeFn = struct {
    name: []const u8,
    arity: usize,
    call: *const fn ([]const ZyAny) __zy_RErr!?ZyAny,
    min_arity: usize = std.math.maxInt(usize),
    sig: ?*const __ZyRtSig = null,
    bound: ?*const fn ([]const ?ZyAny) __zy_RErr!?ZyAny = null,
    /// A method: the name of its class (its objects' and its subclasses').
    cls: []const u8 = "",
    /// A function: the program's own name of it (`ZyFn`'s tag), which no
    /// other function shares (two `def g` have one Python name).
    key: []const u8 = "",
    /// A method: the class whose body it runs, and whether it is what its
    /// receiver's class has under `name` (false: a base's method it
    /// overrides, the version `super()` or `Base.m(obj)` runs).
    owner: []const u8 = "",
    virtual: bool = true,
    /// The program's own name of that class (two classes of the program
    /// may have one Python name: `_socket.socket` and `socket.socket`).
    okey: []const u8 = "",
};
/// The positional call of an entry with a signature: bound by the same
/// rule (its TypeError if they do not fit).
fn __ze_call_pos(s: *const __ZyRtSig, bound: *const fn ([]const ?ZyAny) __zy_RErr!?ZyAny, a: []const ZyAny) __zy_RErr!?ZyAny {
    return switch (__zy_bind_rt(s, a, ZyAny.fromNone())) {
        .ok => |slots| bound(slots),
        .err => |m| __zy_raise(__ZY_TYPE_ERROR, m),
    };
}

/// Lo que devuelve una función compilada, como valor dinámico (sube su
/// excepción si la lanza).
fn __ze_ret(r: anytype) __zy_RErr!?ZyAny {
    const T = @TypeOf(r);
    if (comptime @typeInfo(T) == .error_union) {
        const v = try r;
        return __ze_ret(v);
    }
    if (comptime T == void) return ZyAny.fromNone();
    return ZyAny.from(r);
}
/// Return wrapper for a user class's `__next__` called dynamically: its outer
/// optional encodes StopIteration as `null`.
fn __ze_ret_next(r: anytype) __zy_RErr!?ZyAny {
    const T = @TypeOf(r);
    if (comptime @typeInfo(T) == .error_union) {
        const v = try r;
        return __ze_ret_next(v);
    }
    if (comptime @typeInfo(T) == .optional) {
        const v = r orelse return __zy_raise(__ZY_STOP_ITERATION, "");
        return __ze_ret(v);
    }
    return __ze_ret(r);
}

/// An object of class `cls` or of a subclass, or such a class itself.
fn __ze_cls_isa(x: ZyAny, cls: []const u8) bool {
    if (x != .obj) return false;
    if (x.obj.vt == __zy_obj_vt(__ZyClassObj)) {
        const c: *__ZyClassObj = @ptrCast(@alignCast(x.obj.ptr));
        return if (c.vt) |vt| vt.isa(cls) else false;
    }
    return x.obj.vt.isa(cls);
}
/// The receiver of a classmethod's version for class `cls` (each class has
/// its own, its `cls`): an object of exactly that class, or the class.
fn __ze_cls_is(x: ZyAny, cls: []const u8) bool {
    if (x != .obj) return false;
    const vt: *const __ZyObjVT = if (x.obj.vt == __zy_obj_vt(__ZyClassObj))
        (@as(*__ZyClassObj, @ptrCast(@alignCast(x.obj.ptr))).vt orelse return false)
    else
        x.obj.vt;
    return vt.mro.len > 0 and std.mem.eql(u8, vt.mro[0], cls);
}
/// Un argumento de `eval` hacia una función compilada: el valor en el tipo
/// del parámetro, o null si no cabe.
fn __ze_arg(comptime T: type, v0: ZyAny) ?T {
    if (comptime T == ZyAny) return v0;
    // An object of a subclass of a built-in type (`__ZyObjVT.value`): its
    // value of that type.
    if (comptime !__zy_holdsObject(T)) if (v0 == .obj) if (v0.obj.vt.value) |val| return __ze_arg(T, val(v0.obj.ptr));
    // A typed container held by reference: itself, if it is of this type
    // (the same object); else its items, converted below.
    if (comptime __zy_isTypedContainer(T)) if (v0 == .obj and v0.obj.vt == __zy_view_vt(T)) return @as(*T, @ptrCast(@alignCast(v0.obj.ptr))).*;
    const v = if (comptime __zy_isContainer(T)) v0.builtinValue() else v0;
    // An optional parameter: None, or a value of its type.
    if (comptime @typeInfo(T) == .optional) {
        if (v == .none) return @as(T, null);
        const C = @typeInfo(T).optional.child;
        if (comptime C == void) return null;
        return @as(T, __ze_arg(C, v) orelse return null);
    }
    if (comptime T == ZyInt) return if (v == .int or v == .boolean) v.asZyInt() else null;
    if (comptime T == i64) return if (v == .int) v.asI64() else null;
    if (comptime T == f64) return if (v.isNumeric()) v.asF64() else null;
    if (comptime T == bool) return if (v == .boolean) v.boolean else null;
    if (comptime T == []const u8) return if (v == .str) v.str else null;
    // A list, dict or set of items of any type: the very one the value
    // holds (`def m(self, x: list)` called by name: what it does to `x`
    // is done to the caller's list).
    if (comptime T == ZyList(ZyAny)) if (v == .list) return v.asList().*;
    if (comptime T == ZyDict(ZyAny, ZyAny)) if (v == .dict) return v.asDict().*;
    if (comptime T == ZySet(ZyAny)) if (v == .set) return v.asSet().*;
    // `*args` and `**kw` (a tuple, a dict of str keys), each item in the
    // parameter's type.
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_list_elem")) {
        if (v != .tuple and v != .list) return null;
        var out = T.init();
        out.is_tuple = v == .tuple;
        for (v.iterSlice()) |x| out.append(__ze_arg(T.__zy_list_elem, x) orelse return null);
        return out;
    }
    if (comptime @typeInfo(T) == .@"struct" and __zy_isDict(T)) {
        if (v != .dict) return null;
        const K = @TypeOf(T.init().items.items[0].key);
        const V = @TypeOf(T.init().items.items[0].value);
        var out = T.init();
        for (v.asDict().items.items) |e| if (e.used) out.put(__ze_arg(K, e.key) orelse return null, __ze_arg(V, e.value) orelse return null);
        return out;
    }
    if (comptime __zy_isObjPtr(T)) {
        if (v != .obj) return null;
        if (v.obj.vt != __zy_obj_vt(@typeInfo(T).pointer.child)) return null;
        return @ptrCast(@alignCast(v.obj.ptr));
    }
    // Una clase por valor: el objeto de dentro, copiado. Also a built-in
    // value boxed as an object (`bytes`, which prints as a value).
    if (comptime @typeInfo(T) == .@"struct" and (@hasDecl(T, "__zy_pyname") or @hasDecl(T, "__zy_prints"))) {
        if (v != .obj or v.obj.vt != __zy_obj_vt(T)) return null;
        return @as(*T, @ptrCast(@alignCast(v.obj.ptr))).*;
    }
    return null;
}

/// `obj.nombre(*args)` con el método buscado en `__zy_eval_meths` (el
/// objeto va primero). null: el objeto no tiene ese método.
fn __zy_meth_call(recv: ZyAny, name: []const u8, args: []const ZyAny) __zy_RErr!?ZyAny {
    return __zy_meth_call_kw(recv, name, args, ZyAny.fromNone());
}
/// The same with keywords (`kw`: None or a dict): bound to the method's
/// signature by CPython's rule (`__zy_bind_rt`), its TypeError when they do
/// not fit. null: the object has no such method (of these types).
fn __zy_meth_call_kw(recv: ZyAny, name: []const u8, args: []const ZyAny, kw: ZyAny) __zy_RErr!?ZyAny {
    return __zy_meth_call_of(recv, name, args, kw, null, "");
}
/// The same, choosing the entries: `owner` null, the method the receiver's
/// class has (a call by name on it); else exactly the method of class
/// `owner` (a class's function, `C.m(obj)`), whatever overrides it.
/// (`okey`, when given, is the program's own name of `owner`: that class's
/// entries only.)
fn __zy_meth_call_of(recv: ZyAny, name: []const u8, args: []const ZyAny, kw: ZyAny, owner: ?[]const u8, okey: []const u8) __zy_RErr!?ZyAny {
    // (`C.m(x)` names the function: `x` may be any value, as in Python.)
    if (recv != .obj and owner == null) return null;
    var stack_all: [17]ZyAny = undefined;
    const total_args = 1 + args.len;
    const heap_all: ?[]ZyAny = if (total_args > stack_all.len) (__zy_coll_alloc().alloc(ZyAny, total_args) catch @panic("MemoryError")) else null;
    defer if (heap_all) |ha| __zy_coll_alloc().free(ha);
    const all_slice: []ZyAny = if (heap_all) |ha| ha else stack_all[0..total_args];
    all_slice[0] = recv;
    if (args.len > 0) @memcpy(all_slice[1..], args);
    var sbuf: [16]?ZyAny = undefined;
    const has_kw = kw == .dict and kw.len() > 0;
    var bind_err: ?[]const u8 = null;
    // A call by name on an object of a class of the program: respect dynamic
    // class namespace overrides, deletion tombstones, and instance shadowing
    // before falling back to compiled `__zy_eval_meths`.
    if (owner == null and recv == .obj and recv.obj.vt.program_class and recv.obj.vt.rt == null) {
        const is_dunder = std.mem.startsWith(u8, name, "__") and std.mem.endsWith(u8, name, "__");
        const has_inst = !is_dunder and __ZyXattr.map.count() != 0 and __ZyXattr.get(recv, name) != null;
        if (has_inst or __zy_vt_has_ns_override(recv.obj.vt, name)) {
            const cls = __zy_type_of_any(recv);
            const cv = __zy_vt_lookup(recv.obj.vt, name);
            // Data descriptor beats instance attribute.
            if (cv) |v| if (__zy_rt_descr(v, "__set__") or __zy_rt_descr(v, "__delete__")) {
                const f = try __zy_rt_get(v, recv, cls);
                if (!has_kw) return try __zy_call_obj_slice_try(f, args);
                var xs = ZyList(ZyAny).init();
                for (args) |a| xs.append(a);
                return try __zy_call_obj_try(f, xs, kw);
            };
            if (has_inst) {
                if (__ZyXattr.get(recv, name)) |f| {
                    if (!has_kw) return try __zy_call_obj_slice_try(f, args);
                    var xs = ZyList(ZyAny).init();
                    for (args) |a| xs.append(a);
                    return try __zy_call_obj_try(f, xs, kw);
                }
            }
            if (cv) |v| {
                const f = try __zy_rt_get(v, recv, cls);
                if (!has_kw) return try __zy_call_obj_slice_try(f, args);
                var xs = ZyList(ZyAny).init();
                for (args) |a| xs.append(a);
                return try __zy_call_obj_try(f, xs, kw);
            }
            return null;
        }
    }
    // A call by name on an object of a class of the program: the method of
    // the first class of its MRO that has one, as Python looks it up.
    if (owner == null and recv.obj.vt.keys.len > 0) {
        for (recv.obj.vt.keys) |k| {
            var found = false;
            for (__zy_eval_meths) |m| {
                if (!m.virtual or !std.mem.eql(u8, m.okey, k) or !std.mem.eql(u8, m.name, name)) continue;
                found = true;
                if (m.sig) |sig| {
                    switch (__zy_bind_rt_buf(sig, all_slice, kw, &sbuf)) {
                        .ok => |slots| if (try m.bound.?(slots)) |v| return v,
                        .err => |msg| if (bind_err == null) {
                            bind_err = msg;
                        },
                    }
                    continue;
                }
                if (has_kw) continue;
                if (m.arity != all_slice.len and !(all_slice.len >= m.min_arity and all_slice.len < m.arity)) continue;
                if (try m.call(all_slice)) |v| return v;
            }
            if (found) break;
        }
        if (bind_err) |msg| return __zy_raise(__ZY_TYPE_ERROR, msg);
        return null;
    }
    for (__zy_eval_meths) |m| {
        if (!std.mem.eql(u8, m.name, name)) continue;
        if (owner) |o| {
            if (okey.len > 0 and m.okey.len > 0) {
                if (!std.mem.eql(u8, m.okey, okey)) continue;
            } else if (!std.mem.eql(u8, m.owner, o)) continue;
        } else if (!m.virtual or !recv.obj.vt.isa(m.owner)) continue;
        if (m.sig) |sig| {
            switch (__zy_bind_rt_buf(sig, all_slice, kw, &sbuf)) {
                .ok => |slots| if (try m.bound.?(slots)) |v| return v,
                // (Only the receiver's class's method: another class may
                // have one of the same name.)
                .err => |msg| if (bind_err == null and recv == .obj and recv.obj.vt.isa(m.cls)) {
                    bind_err = msg;
                },
            }
            continue;
        }
        // (An entry known only by its arity takes no keywords.)
        if (has_kw) continue;
        if (m.arity != all_slice.len and !(all_slice.len >= m.min_arity and all_slice.len < m.arity)) continue;
        if (try m.call(all_slice)) |v| return v;
    }
    // The receiver's own method, but the arguments do not bind to it.
    if (bind_err) |msg| return __zy_raise(__ZY_TYPE_ERROR, msg);
    return null;
}
/// A function defined in a class body, as a value: read through its class
/// (`C.m`, `getattr(C, "m")`), named in the class body (`dispatch[list] =
/// save_list`), or a bound method's `__func__`. One object per function
/// (`o.m.__func__ is C.m`). Looked up through a class or an object it is a
/// descriptor (`__zy_descr_get`): a function binds to the object, a
/// @staticmethod stays itself, a @classmethod binds to the class. Called by
/// name: a method with the object first (`__zy_eval_meths`), a function of
/// no receiver by its qualified name (`__zy_eval_fns`).
const __ZyFnKind = enum { method, static, class };
const __ZyMethodValue = struct {
    pub const __zy_pyname = "function";
    pub const __zy_function = true;
    pub const __zy_dyncall = __zy_method_value_call;
    /// The names it is called by (`C.__zy_orig_m`, the original of a
    /// decorated `m`).
    __zy_name: []const u8,
    __zy_qual: []const u8,
    __zy_kind: __ZyFnKind = .method,
    __zy_module: []const u8 = "__main__",
    __zy_doc: ?[]const u8 = null,
    /// The program's own name of its class (`__zy_method_value_of`): two
    /// classes with one Python name have one function each.
    __zy_okey: []const u8 = "",
    /// A decorator's wrapper made the method: the `__name__` and
    /// `__qualname__` its own def gives it (`__zy_method_value_named`).
    __zy_py_name: ?[]const u8 = null,
    __zy_py_qual: ?[]const u8 = null,
    /// Its attributes (`f.x = v`, `w.__doc__ = ...`): one dict per function
    /// (it is made once per qualified name, `__zy_method_value`).
    __zy_attrs: *__ZyFattrs,
    pub fn __zy_fn_attrs(self: @This()) ?*__ZyFattrs {
        return self.__zy_attrs;
    }
    /// `f.__name__` / `f.__qualname__`: Python's (`__zy_py_fn_name`);
    /// `f.__module__`, `f.__doc__`: where it is defined, its docstring.
    pub fn __zy_fn_specials(self: @This()) __ZyFnSpecials {
        if (self.__zy_py_qual) |q| return .{ .name = self.__zy_py_name.?, .qualname = q, .doc = self.__zy_doc, .module = self.__zy_module };
        const pn = __zy_py_fn_name(self.__zy_name);
        const qual = if (pn.len == self.__zy_name.len) self.__zy_qual else std.fmt.allocPrint(__zy_str_alloc(), "{s}{s}", .{ self.__zy_qual[0 .. self.__zy_qual.len - self.__zy_name.len], pn }) catch @panic("MemoryError");
        return .{ .name = pn, .qualname = qual, .doc = self.__zy_doc, .module = self.__zy_module };
    }
    /// Printed as Python prints a function (`<function C.m at 0x...>`; the
    /// `__qualname__` the program set, if it set one).
    pub fn __zy_repr_m(self: *@This()) []const u8 {
        const q = if (self.__zy_attrs.get(ZyAny.from("__qualname__"))) |v| __zy_str(v) else self.__zy_fn_specials().qualname;
        return std.fmt.allocPrint(__zy_str_alloc(), "<function {s} at 0x{x}>", .{ q, @intFromPtr(self) }) catch "<function>";
    }
    pub fn __zy_str_m(self: *@This()) []const u8 {
        return self.__zy_repr_m();
    }
};
/// The Python name of a function linked as `__zy_orig_<name>`, the original
/// of a decorated function (decorators.zig `pyFnName`): `<name>`.
fn __zy_py_fn_name(name: []const u8) []const u8 {
    // (`__zy_orig<n>_<name>` when the plain one is taken.)
    const pre = "__zy_orig";
    if (std.mem.startsWith(u8, name, pre)) {
        var i = pre.len;
        while (i < name.len and std.ascii.isDigit(name[i])) i += 1;
        if (i < name.len and name[i] == '_') return name[i + 1 ..];
    }
    // (A built-in function as a value, `__bi_sorted`: `sorted`.)
    if (std.mem.startsWith(u8, name, "__bi_")) return name["__bi_".len..];
    return name;
}
fn __zy_method_value(qual: []const u8, kind: __ZyFnKind, module: []const u8, doc: ?[]const u8) ZyAny {
    return __zy_method_value_of("", qual, kind, module, doc);
}
/// The function of the class of the program named `okey` (its own, unique
/// name) as a value.
fn __zy_method_value_of(okey: []const u8, qual: []const u8, kind: __ZyFnKind, module: []const u8, doc: ?[]const u8) ZyAny {
    const S = struct {
        var map: std.StringHashMapUnmanaged(*__ZyMethodValue) = .empty;
    };
    const key = if (okey.len == 0) qual else (std.fmt.allocPrint(__zy_heap, "{s}\x00{s}", .{ okey, qual }) catch @panic("MemoryError"));
    const g = S.map.getOrPut(__zy_heap, key) catch @panic("MemoryError");
    if (!g.found_existing) {
        const p = __zy_pool_create(__ZyMethodValue);
        const dot = std.mem.lastIndexOfScalar(u8, qual, '.');
        p.* = .{ .__zy_name = if (dot) |i| qual[i + 1 ..] else qual, .__zy_qual = qual, .__zy_kind = kind, .__zy_module = module, .__zy_doc = doc, .__zy_attrs = __zy_fattrs_new(), .__zy_okey = okey };
        g.value_ptr.* = p;
    }
    return .{ .obj = __ZyObj.of(g.value_ptr.*) };
}
/// A field of a named tuple read on its class (`Point.x`, CPython's
/// `_tuplegetter`): one object per field, whose `__doc__` the program may set
/// (`Point.x.__doc__ = "..."`).
const __ZyTupleGetter = struct {
    pub const __zy_pyname = "_tuplegetter";
    __zy_index: i64,
    fn __zy_getprop(self: *@This(), name: []const u8) ?ZyAny {
        // (What the program set on it first.)
        if (__ZyXattr.get(self, name)) |v| return v;
        if (std.mem.eql(u8, name, "__doc__")) return ZyAny.from(std.fmt.allocPrint(__zy_str_alloc(), "Alias for field number {d}", .{self.__zy_index}) catch @panic("MemoryError"));
        return null;
    }
};
fn __zy_sys___zy_tuplegetter(key: []const u8, index: anytype) ZyAny {
    const S = struct {
        var map: std.StringHashMapUnmanaged(*__ZyTupleGetter) = .empty;
    };
    const g = S.map.getOrPut(__zy_heap, key) catch @panic("MemoryError");
    if (!g.found_existing) {
        const p = __zy_pool_create(__ZyTupleGetter);
        p.* = .{ .__zy_index = __zy_i64(index) };
        g.value_ptr.* = p;
    }
    return .{ .obj = __ZyObj.of(g.value_ptr.*) };
}
/// The function value `v` (`__zy_method_value`) of a method a decorator's
/// wrapper made: named as its own def names it.
fn __zy_method_value_named(v: ZyAny, name: []const u8, qual: []const u8) ZyAny {
    const p: *__ZyMethodValue = @ptrCast(@alignCast(v.obj.ptr));
    p.__zy_py_name = name;
    p.__zy_py_qual = qual;
    return v;
}
/// `C.m` named in its class body (mono): `kind` 0 a function, 1 a
/// @staticmethod, 2 a @classmethod; its module and docstring (None); the
/// program's own name of its class (`okey`: the same object `C.m` gives).
fn __zy_sys___zy_method_value(qual: []const u8, kind: anytype, module: []const u8, doc: anytype, okey: []const u8) ZyAny {
    const D = @TypeOf(doc);
    const d: ?[]const u8 = if (comptime D == @TypeOf(null)) null else if (comptime D == ZyAny) (if (doc == .str) doc.str else null) else doc;
    return __zy_method_value_of(okey, qual, @enumFromInt(__zy_i64(kind)), module, d);
}
fn __zy_method_value_call(p: *anyopaque, name: []const u8, args: ZyAny, kw: ZyAny) __zy_RErr!ZyAny {
    const f: *__ZyMethodValue = @ptrCast(@alignCast(p));
    const xs = args.iterSlice();
    // `f.__get__(obj[, type])`: bound to `obj`; with None, the function.
    if (std.mem.eql(u8, name, "__get__")) {
        if (xs.len == 0) return __zy_raise(__ZY_TYPE_ERROR, "expected at least 1 argument, got 0");
        if (xs[0] == .none) return .{ .obj = __ZyObj.of(f) };
        return __zy_bound_func(xs[0], .{ .obj = __ZyObj.of(f) });
    }
    if (!std.mem.eql(u8, name, "__call__")) return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'function' object has no attribute '{s}'", .{name}) catch "AttributeError");
    if (f.__zy_kind == .static) return __zy_fn_dyncall_kw(f.__zy_qual, f.__zy_qual, xs, kw);
    if (xs.len == 0) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}() missing 1 required positional argument: 'self'", .{f.__zy_qual}) catch "TypeError");
    // This very function, on an object of its class (a subclass that
    // overrides it too): the entry of its class's body.
    const cls = f.__zy_qual[0 .. f.__zy_qual.len - f.__zy_name.len - 1];
    // (A function of a class takes any first argument, `C.m(5, 1)`; a
    // classmethod's is a class of it.)
    const recv_ok = if (f.__zy_kind == .class) __ze_cls_isa(xs[0], cls) else true;
    if (!recv_ok) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "descriptor '{s}' for '{s}' objects doesn't apply to a '{s}' object", .{ __zy_py_fn_name(f.__zy_name), cls, __zy_type_repr_name(__zy_dyn_typename(xs[0])) }) catch "TypeError");
    if (try __zy_meth_call_of(xs[0], f.__zy_name, xs[1..], kw, cls, f.__zy_okey)) |v| return v;
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}() got arguments it cannot take", .{f.__zy_qual}) catch "TypeError");
}
/// `staticmethod(f)` / `classmethod(f)` called as functions (desugar
/// `descrWrapCalls`): the function, which `__zy_descr_get` gives as it is
/// (a staticmethod) or bound to the class (a classmethod).
const __ZyDescrWrap = struct {
    pub const __zy_pyname = "staticmethod";
    pub const __zy_dyncall = __zy_descr_wrap_call;
    __func__: ZyAny,
    __zy_kind: __ZyFnKind = .static,
};
fn __zy_sys___zy_descr_wrap(f: anytype, kind: anytype) ZyAny {
    const p = __zy_pool_create(__ZyDescrWrap);
    p.* = .{ .__func__ = ZyAny.from(f), .__zy_kind = @enumFromInt(__zy_i64(kind)) };
    return .{ .obj = __ZyObj.of(p) };
}
/// Called itself: a staticmethod calls its function (as Python 3.10 on);
/// a classmethod is not callable.
fn __zy_descr_wrap_call(p: *anyopaque, name: []const u8, args: ZyAny, kw: ZyAny) __zy_RErr!ZyAny {
    const w: *__ZyDescrWrap = @ptrCast(@alignCast(p));
    if (std.mem.eql(u8, name, "__get__")) {
        const xs = args.iterSlice();
        const obj = if (xs.len > 0) xs[0] else ZyAny.fromNone();
        const cls = if (xs.len > 1) xs[1] else if (obj == .none) ZyAny.fromNone() else __zy_type_of_any(obj);
        return __zy_descr_get(.{ .obj = __ZyObj.of(w) }, obj, cls);
    }
    var xs = ZyList(ZyAny).init();
    xs.is_tuple = true;
    for (args.iterSlice()) |a| xs.append(a);
    // `sm.__func__(args)`: the function it holds, called.
    if (std.mem.eql(u8, name, "__func__") or std.mem.eql(u8, name, "__wrapped__")) return __zy_call_obj_try(w.__func__, xs, kw);
    if (!std.mem.eql(u8, name, "__call__")) return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object has no attribute '{s}'", .{ if (w.__zy_kind == .class) "classmethod" else "staticmethod", name }) catch "AttributeError");
    if (w.__zy_kind != .static) return __zy_raise(__ZY_TYPE_ERROR, "'classmethod' object is not callable");
    return __zy_call_obj_try(w.__func__, xs, kw);
}
/// A value found in a class (`__zy_classattr`), looked up through an
/// object (`obj`) or through the class itself (`cls`, obj None): a function
/// binds to the object, a @classmethod to the class (`type(obj)`), anything
/// else is itself.
fn __zy_descr_get(v: ZyAny, obj: ZyAny, cls: ZyAny) ZyAny {
    // `staticmethod(f)`: `f`; `classmethod(f)`: `f` bound to the class.
    if (v == .obj and v.obj.vt == __zy_obj_vt(__ZyDescrWrap)) {
        const w: *__ZyDescrWrap = @ptrCast(@alignCast(v.obj.ptr));
        return if (w.__zy_kind == .class) __zy_bound_func(if (cls == .none) __zy_type_of_any(obj) else cls, w.__func__) else w.__func__;
    }
    if (v != .obj or !v.obj.vt.function) return v;
    // A built-in function (`ZyFn.__zy_fn_builtin`): itself.
    if (comptime @hasDecl(@This(), "ZyFn")) if (v.obj.vt == __zy_obj_vt(@This().ZyFn) and @as(*@This().ZyFn, @ptrCast(@alignCast(v.obj.ptr))).__zy_fn_builtin()) return v;
    // Any other function (a def or a lambda held by the class): bound to
    // the object.
    if (v.obj.vt != __zy_obj_vt(__ZyMethodValue)) return if (obj == .none) v else __zy_bound_func(obj, v);
    const f: *__ZyMethodValue = @ptrCast(@alignCast(v.obj.ptr));
    return switch (f.__zy_kind) {
        .static => v,
        .class => __zy_bound_func(cls, v),
        .method => if (obj == .none) v else __zy_bound_func(obj, v),
    };
}
/// ¿Tiene el objeto un método con ese nombre?
fn __zy_meth_has(recv: ZyAny, name: []const u8) bool {
    if (recv != .obj) return false;
    if (recv.obj.vt.program_class and recv.obj.vt.rt == null and __zy_vt_has_ns_override(recv.obj.vt, name)) {
        return __zy_vt_lookup(recv.obj.vt, name) != null;
    }
    // (A method of its class or of one it inherits: not any class's.)
    for (__zy_eval_meths) |m| if (std.mem.eql(u8, m.name, name) and recv.obj.vt.isa(m.owner)) return true;
    return false;
}
/// Un método ligado como valor (`getattr(obj, "m")`, `f = obj.m`): se llama
/// como `vt.call(ptr, "__call__", args, kwargs)`.
const __ZyBound = struct {
    pub const __zy_pyname = "method";
    pub const __zy_dyncall = __zy_bound_call;
    pub const __zy_dyncall_fast = __zy_bound_call_fast;
    // Python's names for them (`m.__self__`, `m.__name__`).
    __self__: ZyAny,
    __name__: []const u8,
    /// The function it binds (`__func__`), when it was bound from one
    /// (`f.__get__(obj)`, a class's function looked up through an object);
    /// null: the method `__name__` of `__self__`.
    __zy_func: ?ZyAny = null,
    /// `m.__func__`: the function, the one `type(obj).m` gives; any other
    /// attribute, the function's (Python's method reads it there:
    /// `obj.m.__wrapped__`, `obj.m.tag`).
    fn __zy_getprop(self: *@This(), name: []const u8) ?ZyAny {
        const f = self.func();
        if (std.mem.eql(u8, name, "__func__")) return f;
        return __zy_getattr_opt(f, name);
    }
    /// Printed as Python prints a bound method (`<bound method C.m of
    /// <__main__.C object at 0x...>>`).
    pub fn __zy_repr_m(self: *@This()) []const u8 {
        const q = __zy_str(__zy_getattr_opt(self.func(), "__qualname__") orelse ZyAny.from(self.__name__));
        return std.fmt.allocPrint(__zy_str_alloc(), "<bound method {s} of {s}>", .{ q, __zy_repr(self.__self__) }) catch "<bound method>";
    }
    pub fn __zy_str_m(self: *@This()) []const u8 {
        return self.__zy_repr_m();
    }
    fn func(self: *@This()) ZyAny {
        if (self.__zy_func) |f| return f;
        const tn = if (self.__self__ == .obj) self.__self__.obj.vt.typename else __zy_dyn_typename(self.__self__);
        const cn = __zy_type_repr_name(tn);
        // (Its module, the class's: `mod` of `<class 'mod.C'>`. Its
        // docstring, when the function was made as a value before.)
        const q0 = std.mem.indexOfScalar(u8, tn, '\'');
        const full = if (q0) |a| tn[a + 1 .. std.mem.lastIndexOfScalar(u8, tn, '\'') orelse tn.len] else cn;
        const module = if (full.len > cn.len + 1) full[0 .. full.len - cn.len - 1] else "__main__";
        return __zy_method_value(std.fmt.allocPrint(__zy_str_alloc(), "{s}.{s}", .{ cn, self.__name__ }) catch @panic("MemoryError"), .method, module, null);
    }
};
fn __zy_bound_call_fast(p: *anyopaque, av: []const ZyAny) __zy_RErr!ZyAny {
    const b: *__ZyBound = @ptrCast(@alignCast(p));
    if (b.__zy_func) |f| {
        var stack_all: [17]ZyAny = undefined;
        const total = 1 + av.len;
        const heap_all: ?[]ZyAny = if (total > stack_all.len) (__zy_coll_alloc().alloc(ZyAny, total) catch @panic("MemoryError")) else null;
        defer if (heap_all) |ha| __zy_coll_alloc().free(ha);
        const all_slice: []ZyAny = if (heap_all) |ha| ha else stack_all[0..total];
        all_slice[0] = b.__self__;
        if (av.len > 0) @memcpy(all_slice[1..], av);
        return __zy_call_obj_slice_try(f, all_slice);
    }
    if (try __zy_meth_call_kw(b.__self__, b.__name__, av, ZyAny.fromNone())) |v| return v;
    return __zy_dyn_callmethod_star_try(b.__self__, b.__name__, .{}, ZyAny.from(ZyList(ZyAny).fromSlice(av)), ZyAny.from(ZyDict(ZyAny, ZyAny).init()), null);
}
fn __zy_bound_call(p: *anyopaque, _: []const u8, args: ZyAny, kw: ZyAny) __zy_RErr!ZyAny {
    const b: *__ZyBound = @ptrCast(@alignCast(p));
    // Bound from a function: the function, with the object first.
    if (b.__zy_func) |f| {
        var all = ZyList(ZyAny).init();
        all.is_tuple = true;
        all.append(b.__self__);
        for (args.iterSlice()) |a| all.append(a);
        return __zy_call_obj_try(f, all, kw);
    }
    // An object's own method first; otherwise the method called on the
    // receiver by name, as any call on a dynamic value (a runtime object's,
    // a builtin value's).
    if (try __zy_meth_call_kw(b.__self__, b.__name__, args.iterSlice(), kw)) |v| return v;
    return __zy_dyn_callmethod_star_try(b.__self__, b.__name__, .{}, args, if (kw == .none) ZyAny.from(ZyDict(ZyAny, ZyAny).init()) else kw, null);
}
/// A method taken as a value with its receiver of a known type (`f =
/// obj.m`): called as `f.__self__.m(...)`; into a dynamic value it goes as a
/// `__ZyBound`.
fn __ZyBoundM(comptime R: type, comptime m: []const u8) type {
    return struct {
        __self__: R,
        pub const __zy_bound_name = m;
        /// A method that changes a list, set or dict of a fixed item type,
        /// held as a value of no fixed type (`fns = [log.append, print]`):
        /// boxed as itself, so calling it changes that container (boxing the
        /// container would copy it into one of dynamic items).
        pub const __zy_by_ref = __zy_bound_changes(R, m);
        pub const __zy_pyname = "builtin_function_or_method";
        pub const __zy_dyncall = call;
        /// A method of an object of the program: `__func__` is the class's
        /// function, and its other attributes are that function's
        /// (`obj.m.__wrapped__`), as `__ZyBound`'s.
        pub fn __zy_getprop(self: *@This(), name: []const u8) ?ZyAny {
            _ = self;
            const C = if (@typeInfo(R) == .pointer) @typeInfo(R).pointer.child else R;
            if (comptime !(@typeInfo(C) == .@"struct" and @hasDecl(C, "__zy_mro") and @hasDecl(C, "__zy_pyname"))) return null;
            // (The class's function as a value: one object by its name, the
            // one `C.m` gives.)
            const module = if (comptime @hasDecl(C, "__zy_module")) C.__zy_module else "__main__";
            const f = __zy_method_value(C.__zy_pyname ++ "." ++ m, .method, module, null);
            if (std.mem.eql(u8, name, "__func__")) return f;
            return __zy_getattr_opt(f, name);
        }
        fn call(p: *anyopaque, name: []const u8, args: ZyAny, kw: ZyAny) __zy_RErr!ZyAny {
            if (comptime !__zy_by_ref) unreachable;
            const b: *@This() = @ptrCast(@alignCast(p));
            if (!std.mem.eql(u8, name, "__call__")) return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'builtin_function_or_method' object has no attribute '{s}'", .{name}) catch "AttributeError");
            if (kw == .dict and kw.asDict().len() > 0) return __zy_raise(__ZY_TYPE_ERROR, m ++ "() takes no keyword arguments");
            return __zy_bound_changes_call(R, m, &b.__self__, args.iterSlice());
        }
    };
}
/// Whether `R.m` is a method that changes a list, set or dict whose items
/// are not of any type (`__ZyBoundM.__zy_by_ref`).
fn __zy_bound_changes(comptime R: type, comptime m: []const u8) bool {
    if (@typeInfo(R) != .@"struct") return false;
    const in = struct {
        fn f(comptime xs: []const []const u8) bool {
            for (xs) |x| if (std.mem.eql(u8, x, m)) return true;
            return false;
        }
    }.f;
    if (@hasDecl(R, "__zy_list_elem")) return R.__zy_list_elem != ZyAny and in(&.{ "append", "extend", "insert", "remove", "pop", "clear", "reverse" });
    if (@hasDecl(R, "itemKey")) return __zy_items_elem(R) != ZyAny and in(&.{ "add", "discard", "remove", "pop", "clear", "update" });
    if (@hasDecl(R, "entryKey")) return in(&.{ "update", "pop", "setdefault", "clear", "popitem" });
    return false;
}
fn __zy_items_elem(comptime R: type) type {
    return @typeInfo(@FieldType(@typeInfo(@FieldType(R, "items")).pointer.child, "items")).pointer.child;
}
/// `R.m(args)` on the container itself, the arguments in its item types.
fn __zy_bound_changes_call(comptime R: type, comptime m: []const u8, r: *R, a0: []const ZyAny) __zy_RErr!ZyAny {
    const a = __zy_unview_all(a0);
    const eq = std.mem.eql;
    // CPython's TypeErrors for a wrong number of arguments.
    const arity = struct {
        const tn = if (@hasDecl(R, "__zy_list_elem")) "list" else if (@hasDecl(R, "itemKey")) "set" else "dict";
        fn f(n: usize, lo: usize, hi: usize) __zy_RErr!void {
            if (n >= lo and n <= hi) return;
            const al = __zy_str_alloc();
            const msg = if (lo == 1 and hi == 1)
                std.fmt.allocPrint(al, tn ++ "." ++ m ++ "() takes exactly one argument ({d} given)", .{n})
            else if (lo == 0 and hi == 0)
                std.fmt.allocPrint(al, tn ++ "." ++ m ++ "() takes no arguments ({d} given)", .{n})
            else if (lo == hi)
                std.fmt.allocPrint(al, m ++ " expected {d} arguments, got {d}", .{ lo, n })
            else if (n < lo)
                std.fmt.allocPrint(al, m ++ " expected at least {d} argument{s}, got {d}", .{ lo, if (lo == 1) "" else "s", n })
            else
                std.fmt.allocPrint(al, m ++ " expected at most {d} argument{s}, got {d}", .{ hi, if (hi == 1) "" else "s", n });
            return __zy_raise(__ZY_TYPE_ERROR, msg catch "TypeError");
        }
    }.f;
    if (@hasDecl(R, "__zy_list_elem")) {
        const E = R.__zy_list_elem;
        if (comptime eq(u8, m, "append")) {
            try arity(a.len, 1, 1);
            r.append(__zy_conv_as(E, a[0]));
        } else if (comptime eq(u8, m, "extend")) {
            try arity(a.len, 1, 1);
            for (a[0].iterSlice()) |x| r.append(__zy_conv_as(E, x));
        } else if (comptime eq(u8, m, "insert")) {
            try arity(a.len, 2, 2);
            r.insert(a[0].asI64(), __zy_conv_as(E, a[1]));
        } else if (comptime eq(u8, m, "remove")) {
            try arity(a.len, 1, 1);
            try r.removeTry(__zy_conv_as(E, a[0]));
        } else if (comptime eq(u8, m, "pop")) {
            try arity(a.len, 0, 1);
            return ZyAny.from(if (a.len == 0) try r.popTry() else try r.popAtTry(a[0].asI64()));
        } else if (comptime eq(u8, m, "clear")) {
            try arity(a.len, 0, 0);
            r.clear();
        } else if (comptime eq(u8, m, "reverse")) {
            try arity(a.len, 0, 0);
            r.reverse();
        }
        return ZyAny.fromNone();
    }
    if (@hasDecl(R, "itemKey")) {
        const E = __zy_items_elem(R);
        if (comptime eq(u8, m, "add")) {
            try arity(a.len, 1, 1);
            r.add(__zy_conv_as(E, a[0]));
        } else if (comptime eq(u8, m, "discard")) {
            try arity(a.len, 1, 1);
            r.discard(a[0]);
        } else if (comptime eq(u8, m, "remove")) {
            try arity(a.len, 1, 1);
            try r.removeTry(a[0]);
        } else if (comptime eq(u8, m, "pop")) {
            try arity(a.len, 0, 0);
            return ZyAny.from(try r.popTry());
        } else if (comptime eq(u8, m, "clear")) {
            try arity(a.len, 0, 0);
            r.clear();
        } else if (comptime eq(u8, m, "update")) {
            for (a) |it| for (it.iterSlice()) |x| r.add(__zy_conv_as(E, x));
        }
        return ZyAny.fromNone();
    }
    if (@hasDecl(R, "entryKey")) {
        if (comptime eq(u8, m, "update")) {
            try arity(a.len, 0, 1);
            if (a.len == 1) {
                const u = a[0].builtinValue();
                if (u != .dict) return __zy_raise(__ZY_TYPE_ERROR, "dict.update() of a value that is not a dict");
                for (u.asDict().items.items) |e| if (e.used) r.put(e.key, e.value);
            }
        } else if (comptime eq(u8, m, "pop")) {
            try arity(a.len, 1, 2);
            if (a.len == 2) return ZyAny.from(r.pop(a[0]) orelse return a[1]);
            return ZyAny.from(try r.popKeyTry(a[0]));
        } else if (comptime eq(u8, m, "setdefault")) {
            try arity(a.len, 1, 2);
            return ZyAny.from(r.setdefault(a[0], if (a.len == 2) a[1] else ZyAny.fromNone()));
        } else if (comptime eq(u8, m, "clear")) {
            try arity(a.len, 0, 0);
            r.clear();
        } else if (comptime eq(u8, m, "popitem")) {
            try arity(a.len, 0, 0);
            return ZyAny.from(try r.popitemTry());
        }
        return ZyAny.fromNone();
    }
    unreachable;
}
fn __zy_bound_of(recv: ZyAny, name: []const u8) ZyAny {
    const p = __zy_pool_create(__ZyBound);
    p.* = .{ .__self__ = recv, .__name__ = name };
    return .{ .obj = __ZyObj.of(p) };
}
/// The arguments of a call made by the runtime (`(other,)`), as a tuple.
fn __zy_arg_list(args: anytype) ZyList(ZyAny) {
    var xs = ZyList(ZyAny).init();
    xs.is_tuple = true;
    inline for (args) |x| xs.append(ZyAny.from(x));
    return xs;
}
/// Function `f` bound to `recv` (`f.__get__(recv)`).
fn __zy_bound_func(recv: ZyAny, f: ZyAny) ZyAny {
    const p = __zy_pool_create(__ZyBound);
    const nm = if (f == .obj and f.obj.vt == __zy_obj_vt(__ZyMethodValue)) __zy_py_fn_name(@as(*__ZyMethodValue, @ptrCast(@alignCast(f.obj.ptr))).__zy_name) else "function";
    p.* = .{ .__self__ = recv, .__name__ = nm, .__zy_func = f };
    return .{ .obj = __ZyObj.of(p) };
}
/// A built-in function or type held as a value (`factory = list`,
/// `fs = [str, repr]`): called by name on dynamic arguments.
const __ZyBuiltinFn = struct {
    pub const __zy_pyname = "builtin_function_or_method";
    pub const __zy_dyncall = __zy_builtin_fn_call;
    name: []const u8,
    /// `f.__name__` (`len`, `__reduce_ex__`), `f.__qualname__`
    /// (`object.__reduce_ex__`), `f.__module__` (the module it is
    /// reached from).
    pub fn __zy_getprop_try(self: *__ZyBuiltinFn, name: []const u8) __zy_RErr!?ZyAny {
        const eq = std.mem.eql;
        // (`__zy_newobj`: copyreg's `__newobj__`, what an object's
        // `__reduce_ex__` gives.)
        if (eq(u8, self.name, "__zy_newobj")) {
            if (eq(u8, name, "__name__") or eq(u8, name, "__qualname__")) return ZyAny.from("__newobj__");
            if (eq(u8, name, "__module__")) return ZyAny.from("copyreg");
            return null;
        }
        const dot = std.mem.lastIndexOfScalar(u8, self.name, '.');
        const short = if (dot) |d| self.name[d + 1 ..] else self.name;
        if (eq(u8, name, "__name__")) return ZyAny.from(short);
        if (eq(u8, name, "__qualname__")) return ZyAny.from(self.name);
        if (eq(u8, name, "__module__")) return if (dot == null) ZyAny.from("builtins") else ZyAny.fromNone();
        return null;
    }
};
/// A builtin function as a value: one object per name (`f is len`).
fn __zy_builtin_fn(comptime name: []const u8) ZyAny {
    const S = struct {
        var obj: __ZyBuiltinFn = .{ .name = name };
    };
    return .{ .obj = __ZyObj.of(&S.obj) };
}
/// The module `builtins` as a value (`__import__("builtins")`,
/// `sys.modules["builtins"]`): its attributes are the built-in functions,
/// types and exceptions, the objects their names give (`b.set is set`).
const __ZyBuiltinsModule = struct {
    pub const __zy_typename = "<class 'module'>";
    pad: u8 = 0,
    pub fn __zy_getprop_try(_: *__ZyBuiltinsModule, name: []const u8) __zy_RErr!?ZyAny {
        if (std.mem.eql(u8, name, "__name__")) return ZyAny.from("builtins");
        if (std.mem.eql(u8, name, "__package__")) return ZyAny.from("");
        if (std.mem.eql(u8, name, "__doc__")) return ZyAny.from("Built-in functions, types, exceptions, and other objects.");
        if (std.mem.eql(u8, name, "__spec__") or std.mem.eql(u8, name, "__loader__")) return ZyAny.fromNone();
        if (__zy_builtins_attr(name)) |v| return v;
        var id: u32 = 1;
        while (id < __ZY_FIRST_USER_EXC) : (id += 1) {
            if (std.mem.eql(u8, __zy_exc_name(id), name)) return __zy_type_named(name);
        }
        return null;
    }
    pub fn __zy_repr_m(_: *__ZyBuiltinsModule) []const u8 {
        return "<module 'builtins' (built-in)>";
    }
    pub fn __zy_str_m(_: *__ZyBuiltinsModule) []const u8 {
        return "<module 'builtins' (built-in)>";
    }
};
var __zy_builtins_module_obj: __ZyBuiltinsModule = .{};
fn __zy_sys___zy_builtins_module() ZyAny {
    return .{ .obj = __ZyObj.of(&__zy_builtins_module_obj) };
}
fn __zy_sys___zy_builtins_none() ZyAny {
    return ZyAny.fromNone();
}
/// A module object in `sys.modules[name]`: real `<class 'module'>` whose
/// attributes resolve to the module's compiled functions, classes, variables,
/// or native members (`__zy_modrt_attr`), preserving identity (`is`) for
/// `pickle.whichmodule` and `getattr(sys.modules[m], attr)`.
const __ZyModuleRT = struct {
    pub const __zy_typename = "<class 'module'>";
    name: []const u8,
    attrs: ?*ZyDict(ZyAny, ZyAny) = null,
    pub fn __zy_getprop_try(self: *__ZyModuleRT, attr: []const u8) __zy_RErr!?ZyAny {
        if (self.attrs) |d| if (d.get(ZyAny.from(attr))) |v| return v;
        if (std.mem.eql(u8, attr, "__name__")) return ZyAny.from(self.name);
        if (std.mem.eql(u8, attr, "__package__")) {
            const dot = std.mem.lastIndexOfScalar(u8, self.name, '.');
            return ZyAny.from(if (dot) |d| self.name[0..d] else "");
        }
        if (std.mem.eql(u8, attr, "__dict__")) {
            if (self.attrs == null) {
                const d = __zy_pool_create(ZyDict(ZyAny, ZyAny));
                d.* = ZyDict(ZyAny, ZyAny).init();
                d.put(ZyAny.from("__name__"), ZyAny.from(self.name));
                self.attrs = d;
            }
            return .{ .dict = self.attrs.? };
        }
        if (comptime @hasDecl(__zy_mod, "__zy_modrt_attr")) {
            if (try __zy_mod.__zy_modrt_attr(self.name, attr)) |v| return v;
        }
        return null;
    }
    pub fn __zy_setprop(self: *__ZyModuleRT, attr: []const u8, v: ZyAny) bool {
        if (self.attrs == null) {
            const d = __zy_pool_create(ZyDict(ZyAny, ZyAny));
            d.* = ZyDict(ZyAny, ZyAny).init();
            self.attrs = d;
        }
        self.attrs.?.put(ZyAny.from(attr), v);
        return true;
    }
    pub fn __zy_repr_m(self: *__ZyModuleRT) []const u8 {
        return std.fmt.allocPrint(__zy_str_alloc(), "<module '{s}'>", .{self.name}) catch "<module>";
    }
    pub fn __zy_str_m(self: *__ZyModuleRT) []const u8 {
        return self.__zy_repr_m();
    }
};
var __zy_modrt_cache: std.StringHashMapUnmanaged(*__ZyModuleRT) = .empty;
fn __zy_modrt_of(name: []const u8) ZyAny {
    const g = __zy_modrt_cache.getOrPut(__zy_heap, name) catch @panic("MemoryError");
    if (!g.found_existing) {
        const p = __zy_pool_create(__ZyModuleRT);
        p.* = .{ .name = name };
        g.value_ptr.* = p;
    }
    return .{ .obj = __ZyObj.of(g.value_ptr.*) };
}
/// A builtin type as a value (`bytes`, `dispatch[int]`): its class object,
/// the one `type(x)` names.
/// Argument `i` (named `name`) of a call by value: given in its place or
/// by its keyword; null when left out.
fn __zy_dyn_arg(xs: []const ZyAny, kw: ZyAny, i: usize, name: []const u8) ?ZyAny {
    if (i < xs.len) return xs[i];
    const kd = kw.builtinValue();
    if (kd == .dict) if (kd.asDict().get(ZyAny.from(name))) |v| return v;
    return null;
}
/// How many arguments a call by value gives: in their places and by keyword.
fn __zy_dyn_nargs(xs: []const ZyAny, kw: ZyAny) usize {
    const kd = kw.builtinValue();
    return xs.len + if (kd == .dict) @as(usize, @intCast(kd.asDict().len())) else 0;
}
fn __zy_builtin_type(comptime name: []const u8) ZyAny {
    return __zy_type_named(name);
}
fn __zy_builtin_fn_call(p: *anyopaque, _: []const u8, args: ZyAny, kw: ZyAny) __zy_RErr!ZyAny {
    const b: *__ZyBuiltinFn = @ptrCast(@alignCast(p));
    return __zy_builtin_apply_kw(b.name, args.iterSlice(), kw);
}
/// `object.__reduce_ex__(o, protocol)` (`ex`) and `object.__reduce__(o)`
/// of an object of a class of the program, as CPython's: the class's own
/// `__reduce__` (from `__reduce_ex__`), else `(copyreg.__newobj__, (cls,),
/// state, None, None)` with its `__getstate__()` as the state.
fn __zy_object_reduce(o: ZyAny, ex: bool) __zy_RErr!ZyAny {
    const has = struct {
        fn f(x: ZyAny, n: []const u8) bool {
            for (x.obj.vt.meths) |mm| if (std.mem.eql(u8, mm, n)) return true;
            return false;
        }
    }.f;
    if (ex and has(o, "__reduce__")) return __zy_dyn_callmethod_try(o, "__reduce__", .{}, ZyAny.fromNone());
    const state = if (has(o, "__getstate__"))
        try __zy_dyn_callmethod_try(o, "__getstate__", .{}, ZyAny.fromNone())
    else if (o.obj.vt.vars(o.obj.ptr).len() > 0) __zy_objdict(o) else ZyAny.fromNone();
    var cargs = ZyList(ZyAny).init();
    cargs.is_tuple = true;
    cargs.append(__zy_type_of_any(o));
    var r = ZyList(ZyAny).init();
    r.is_tuple = true;
    r.append(__zy_builtin_fn("__zy_newobj"));
    r.append(ZyAny{ .tuple = __zy_box_handle(cargs) });
    r.append(state);
    r.append(ZyAny.fromNone());
    r.append(ZyAny.fromNone());
    return .{ .tuple = __zy_box_handle(r) };
}
/// `object`'s method `m` on `a[0]` with the rest of `a`, as CPython's;
/// null for one not here (`__sizeof__`, `__dir__`, `__reduce_ex__`...).
fn __zy_object_method(m: []const u8, a: []const ZyAny) __zy_RErr!?ZyAny {
    const eq = std.mem.eql;
    if (a.len == 0) return null;
    const o = a[0];
    const not_impl = ZyAny.from(__zy_NotImplemented);
    if (a.len == 1) {
        if (eq(u8, m, "__init__")) return ZyAny.fromNone();
        // (`str(x)`: its type's `__repr__`.)
        if (eq(u8, m, "__str__")) return .{ .str = __zy_repr(o) };
        if (o != .obj) return null;
        if (eq(u8, m, "__hash__")) return ZyAny.from(__zy_objhash(o));
        if (eq(u8, m, "__repr__")) {
            const tn = o.obj.vt.typename;
            const inner = if (std.mem.startsWith(u8, tn, "<class '") and std.mem.endsWith(u8, tn, "'>")) tn["<class '".len .. tn.len - 2] else tn;
            return .{ .str = std.fmt.allocPrint(__zy_str_alloc(), "<{s} object at 0x{x}>", .{ inner, @intFromPtr(o.obj.ptr) }) catch "<object>" };
        }
        // Its `__dict__` when it holds anything, else None.
        if (eq(u8, m, "__getstate__") and o.obj.vt.program_class) {
            return if (o.obj.vt.vars(o.obj.ptr).len() > 0) __zy_objdict(o) else ZyAny.fromNone();
        }
        if (eq(u8, m, "__reduce__") and o.obj.vt.program_class) return try __zy_object_reduce(o, false);
        return null;
    }
    if (a.len == 2) {
        const b = a[1];
        if (eq(u8, m, "__eq__")) return if (__zy_identity(o, b)) ZyAny.from(true) else not_impl;
        // Its class's `__eq__`, inverted (NotImplemented as it is).
        if (eq(u8, m, "__ne__")) {
            // (Its class's `__eq__` by the runtime's comparison protocol.)
            if (o == .obj) if (o.obj.vt.binop) |f| if (try f(o, b, 'e')) |r| {
                return if (r.isNotImplemented()) r else ZyAny.from(!r.truthy());
            };
            return if (__zy_identity(o, b)) ZyAny.from(false) else not_impl;
        }
        if (eq(u8, m, "__lt__") or eq(u8, m, "__le__") or eq(u8, m, "__gt__") or eq(u8, m, "__ge__")) return not_impl;
        if (eq(u8, m, "__format__")) {
            if (b != .str) return __zy_raise(__ZY_TYPE_ERROR, "__format__() argument must be str");
            if (b.str.len == 0) return .{ .str = __zy_str(o) };
            return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "unsupported format string passed to {s}.__format__", .{__zy_type_repr_name(__zy_dyn_typename(o))}) catch "TypeError");
        }
        // `__reduce_ex__(protocol)`: the class's own `__reduce__` when it
        // has one, else how to make it again (CPython's `reduce_newobj`).
        if (eq(u8, m, "__reduce_ex__") and o == .obj and o.obj.vt.program_class) return try __zy_object_reduce(o, true);
        if (b != .str) return null;
        if (eq(u8, m, "__getattribute__")) {
            if (__zy_getattr_opt(o, b.str)) |v| return v;
            __zy_no_attr_set(o, b.str);
            return error.ZyRaise;
        }
        if (eq(u8, m, "__delattr__")) {
            try __zy_delattr(o, b.str);
            return ZyAny.fromNone();
        }
        return null;
    }
    if (a.len == 3 and eq(u8, m, "__setattr__") and a[1] == .str) {
        try __zy_rawsetattr_try(o, a[1].str, a[2]);
        return ZyAny.fromNone();
    }
    return null;
}
/// A built-in called through a value with keywords too: `dict(**kw)` puts
/// them in; a keyword no built-in here takes is Python's TypeError.
fn __zy_builtin_apply_kw(name: []const u8, a: []const ZyAny, kw: ZyAny) __zy_RErr!ZyAny {
    // `type.__prepare__(name, bases, **kw)`: the namespace of a class
    // statement, an empty dict, whatever it is given.
    if (std.mem.eql(u8, name, "type.__prepare__")) return ZyAny.from(ZyDict(ZyAny, ZyAny).init());
    // `int.__new__(cls, v)`, `list.__init__(self, xs)` (rt_rtclass.zig).
    if (try __zy_rt_builtin_type_fn(name, a, kw)) |r| return r;
    // `C.__subclasshook__(sub)` and `C.__init_subclass__()` a class has from
    // `object`, bound to it: NotImplemented (decide as usual) and None.
    if (std.mem.endsWith(u8, name, ".__subclasshook__") and a.len == 1) return ZyAny.from(__zy_NotImplemented);
    if (std.mem.endsWith(u8, name, ".__init_subclass__") and a.len == 0 and (kw.builtinValue() != .dict or kw.builtinValue().asDict().len() == 0)) return ZyAny.fromNone();
    // `object.__eq__(a, b)`, `obj.__repr__()` that a class inherits from
    // `object`: what `object`'s own does.
    if (std.mem.startsWith(u8, name, "object.")) if (try __zy_object_method(name["object.".len..], a)) |r| return r;
    // `int.__repr__(v)`, `str.__str__(s)` (enum's `_value_repr_` of an
    // IntEnum): the text of the built-in value it is.
    if (a.len == 1) if (std.mem.indexOfScalar(u8, name, '.')) |dot| {
        const tn = name[0..dot];
        const m = name[dot + 1 ..];
        const value_type = for ([_][]const u8{ "int", "float", "str", "bytes", "bool", "complex", "tuple", "list", "dict", "set", "frozenset", "bytearray" }) |t| {
            if (std.mem.eql(u8, t, tn)) break true;
        } else false;
        if (value_type and (std.mem.eql(u8, m, "__repr__") or std.mem.eql(u8, m, "__str__"))) {
            const v = a[0].builtinValue();
            return .{ .str = if (m[2] == 'r') __zy_repr(v) else __zy_str(v) };
        }
    };
    const kd = kw.builtinValue();
    if (kd != .dict or kd.asDict().len() == 0) return __zy_builtin_apply(name, a);
    if (std.mem.eql(u8, name, "dict")) {
        const r = try __zy_builtin_apply(name, a);
        for (kd.asDict().items.items) |e| if (e.used) r.asDict().put(e.key, e.value);
        return r;
    }
    // The keywords a built-in takes, in their places (`partial(int,
    // base=2)("101")`); "" is a positional-only one.
    const kwnames: []const []const u8 = if (std.mem.eql(u8, name, "int"))
        &.{ "", "base" }
    else if (std.mem.eql(u8, name, "str"))
        &.{ "object", "encoding", "errors" }
    else
        &.{};
    if (kwnames.len > 0 and a.len <= kwnames.len) {
        var all = ZyList(ZyAny).init();
        for (a) |x| all.append(x);
        var used: usize = 0;
        var gap = false;
        for (kwnames[a.len..]) |kn| {
            const v = if (kn.len > 0) kd.asDict().get(ZyAny.from(kn)) else null;
            if (v) |x| {
                if (gap) break;
                all.append(x);
                used += 1;
            } else gap = true;
        }
        if (@as(i64, @intCast(used)) == kd.asDict().len()) return __zy_builtin_apply(name, all.items.items);
    }
    const k = for (kd.asDict().items.items) |e| {
        if (e.used) break e.key;
    } else ZyAny.fromNone();
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}() got an unexpected keyword argument '{s}'", .{ name, if (k == .str) k.str else "?" }) catch "TypeError");
}
/// `str(*xs)`: the built-in applied to `lead` and the items of `xs`.
fn __zy_builtin_star(name: []const u8, lead: []const ZyAny, xs: ZyAny) __zy_RErr!ZyAny {
    var all = ZyList(ZyAny).init();
    for (lead) |x| all.append(x);
    for (xs.iterSlice()) |x| all.append(x);
    return __zy_builtin_apply(name, all.items.items);
}
fn __zy_builtin_apply(name: []const u8, a0: []const ZyAny) __zy_RErr!ZyAny {
    const a = __zy_unview_all(a0);
    const eq = std.mem.eql;
    if (a.len == 0) {
        if (eq(u8, name, "list")) return ZyAny.from(ZyList(ZyAny).init());
        if (eq(u8, name, "tuple")) {
            var t = ZyList(ZyAny).init();
            t.is_tuple = true;
            return .{ .tuple = __zy_box_handle(t) };
        }
        if (eq(u8, name, "dict")) return ZyAny.from(ZyDict(ZyAny, ZyAny).init());
        if (eq(u8, name, "set") or eq(u8, name, "frozenset")) return ZyAny.from(ZySet(ZyAny).init());
        if (eq(u8, name, "str")) return .{ .str = "" };
        if (eq(u8, name, "int")) return ZyAny.from(ZyInt.fromI64(0));
        if (eq(u8, name, "float")) return ZyAny.from(@as(f64, 0));
        if (eq(u8, name, "bool")) return ZyAny.from(false);
        if (eq(u8, name, "bytes")) return ZyAny.from(ZyBytes{ .data = "" });
        if (eq(u8, name, "bytearray")) return ZyAny.from(ZyBytearray.init());
    }
    if (a.len == 1) {
        const x = a[0];
        if (eq(u8, name, "str")) return .{ .str = __zy_str(x) };
        if (eq(u8, name, "repr")) return .{ .str = __zy_repr(x) };
        // (`type` held as a value: functools' `_make_key(..., type=type)`.)
        if (eq(u8, name, "type")) return __zy_type_of_any(x);
        if (eq(u8, name, "int")) return ZyAny.from(if (x == .str) try __zy_int_try(x.str) else try __zy_int_try(x));
        if (eq(u8, name, "float")) return ZyAny.from(if (x == .str) try __zy_float_try(x.str) else try __zy_float_try(x));
        if (eq(u8, name, "bool")) return ZyAny.from(x.truthy());
        if (eq(u8, name, "bytes")) return ZyAny.from(__zy_bytes(x));
        if (eq(u8, name, "bytearray")) return ZyAny.from(__zy_bytearray(x));
        if (eq(u8, name, "len")) return ZyAny.from(ZyInt.fromI64(x.len()));
        if (eq(u8, name, "abs")) return if (ZyAny.order(x, ZyAny.from(ZyInt.fromI64(0))) < 0) x.neg() else x;
        if (eq(u8, name, "hash")) return ZyAny.from(try __zy_hash_try(x));
        if (eq(u8, name, "list") or eq(u8, name, "tuple") or eq(u8, name, "sorted")) {
            var l = ZyList(ZyAny).init();
            for (x.iterSlice()) |e| l.append(e);
            if (eq(u8, name, "sorted")) std.mem.sort(ZyAny, l.items.items, {}, struct {
                fn lt(_: void, p: ZyAny, q: ZyAny) bool {
                    return ZyAny.order(p, q) < 0;
                }
            }.lt);
            if (eq(u8, name, "tuple")) {
                l.is_tuple = true;
                return .{ .tuple = __zy_box_handle(l) };
            }
            return ZyAny.from(l);
        }
        if (eq(u8, name, "set") or eq(u8, name, "frozenset")) {
            var s = ZySet(ZyAny).init();
            for (x.iterSlice()) |e| s.add(e);
            return ZyAny.from(s);
        }
        if (eq(u8, name, "dict")) {
            var d = ZyDict(ZyAny, ZyAny).init();
            if (x == .dict) {
                for (x.asDict().items.items) |e| if (e.used) d.put(e.key, e.value);
            } else for (x.iterSlice()) |kv| {
                const p2 = try kv.unpack(2, false);
                d.put(p2[0], p2[1]);
            }
            return ZyAny.from(d);
        }
        if (eq(u8, name, "min") or eq(u8, name, "max") or eq(u8, name, "sum")) return __zy_builtin_reduce(name, x.iterSlice(), null);
    }
    // `str(b, encoding[, errors])`, `int(s, base)`.
    if ((a.len == 2 or a.len == 3) and eq(u8, name, "str")) return .{ .str = try __zy_str_decode(a[0], __zy_str(a[1]), if (a.len == 3) __zy_str(a[2]) else "strict") };
    // `f.__get__(obj, cls)` of a function: bound to `obj` (None: itself).
    if ((a.len == 2 or a.len == 3) and eq(u8, name, "function.__get__")) return __zy_descr_get(a[0], a[1], if (a.len == 3) a[2] else ZyAny.fromNone());
    if (a.len == 2 and eq(u8, name, "int")) return ZyAny.from(try __zy_int_base_try(if (a[0] == .str) a[0].str else __zy_str(a[0]), a[1].asI64()));
    if (a.len >= 2 and (eq(u8, name, "min") or eq(u8, name, "max"))) return __zy_builtin_reduce(name, a, null);
    if (a.len == 2 and eq(u8, name, "sum")) return __zy_builtin_reduce(name, a[0].iterSlice(), a[1]);
    if (eq(u8, name, "print")) {
        var w = __ZyBuf{};
        for (a, 0..) |x, i| {
            if (i > 0) w.writeAll(" ");
            x.print(&w);
        }
        w.writeAll("\n");
        w.flush();
        return ZyAny.fromNone();
    }
    // `C.__new__(C)` of a class without its own (`object.__new__` reached
    // through the class): a new object no `__init__` built.
    if (a.len >= 1 and eq(u8, name, "object.__new__")) return __zy_class_rawnew(a[0]);
    // `__zy_newobj(cls, *args)`, copyreg's `__newobj__`: `cls.__new__(cls, *args)` (what an
    // object's `__reduce_ex__` gives pickle and copy to make it again).
    if (a.len >= 1 and eq(u8, name, "__zy_newobj")) {
        if (a.len == 1) return __zy_class_rawnew(a[0]);
        var all = ZyList(ZyAny).fromSlice(a);
        all.is_tuple = true;
        return __zy_dyn_callmethod_star_try(a[0], "__new__", .{}, ZyAny{ .tuple = __zy_box_handle(all) }, __zy_kwdict(.{}), null);
    }
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}() called with unsupported arguments", .{name}) catch "TypeError");
}
/// A built-in called through a value with its arguments unpacked
/// (`call(sorted, xs, reverse=True)`).
fn __zy_builtin_apply_rev(name: []const u8, a: []const ZyAny, reverse: anytype) __zy_RErr!ZyAny {
    const r = try __zy_builtin_apply(name, a);
    if (!__zy_truthy(reverse) or !std.mem.eql(u8, name, "sorted") or r != .list) return r;
    const items = r.asList().items.items;
    std.mem.reverse(ZyAny, items);
    // (Equal items keep their order, as Python's reversed comparison does:
    // each run of them back the way the stable sort left it.)
    var i: usize = 0;
    while (i < items.len) {
        var j = i + 1;
        while (j < items.len and !__zy_lt(items[j], items[i]) and !__zy_lt(items[i], items[j])) j += 1;
        std.mem.reverse(ZyAny, items[i..j]);
        i = j;
    }
    return r;
}
fn __zy_builtin_apply_rev_noerr(name: []const u8, a: []const ZyAny, reverse: anytype) ZyAny {
    return __zy_builtin_apply_rev(name, a, reverse) catch __zy_unhandled();
}
fn __zy_builtin_reduce(name: []const u8, xs: []const ZyAny, start: ?ZyAny) __zy_RErr!ZyAny {
    if (std.mem.eql(u8, name, "sum")) {
        var t: ZyAny = start orelse ZyAny.from(ZyInt.fromI64(0));
        for (xs) |x| t = try ZyAny.arithTry(t, x, '+');
        return t;
    }
    if (xs.len == 0) return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}() iterable argument is empty", .{name}) catch "ValueError");
    var best = xs[0];
    const want_min = std.mem.eql(u8, name, "min");
    for (xs[1..]) |x| {
        const o = ZyAny.order(x, best);
        if ((want_min and o < 0) or (!want_min and o > 0)) best = x;
    }
    return best;
}
/// `f(*args)` con `f` dinámico: un método ligado, o un objeto con
/// `__call__` por nombre. Stack-allocated fast path avoids heap allocation
/// when the target provides `call_fast`.
fn __zy_dyn_call_try(f_in: anytype, args: anytype) __zy_RErr!ZyAny {
    // (A function value of its own type, a closure that `__getattr__` gave:
    // as a value of any type.)
    const f: ZyAny = if (comptime @typeInfo(@TypeOf(f_in)) == .optional)
        ZyAny.from(f_in orelse return __zy_raise(__ZY_TYPE_ERROR, "'NoneType' object is not callable"))
    else
        ZyAny.from(f_in);
    var stack_args: [args.len]ZyAny = undefined;
    inline for (args, 0..) |a, i| stack_args[i] = ZyAny.from(a);
    return __zy_call_obj_slice_try(f, &stack_args);
}
/// `f(*args)` with `f` of no fixed type: the arguments from a sequence.
fn __zy_dyn_call_seq_try(f_in: anytype, seq: anytype) __zy_RErr!ZyAny {
    const f: ZyAny = if (comptime @typeInfo(@TypeOf(f_in)) == .optional)
        (f_in orelse return __zy_raise(__ZY_TYPE_ERROR, "'NoneType' object is not callable"))
    else
        ZyAny.from(f_in);
    if (comptime @TypeOf(seq) == ZyAny) {
        if (seq == .list or seq == .tuple) return __zy_call_obj_slice_try(f, seq.seq().items.items);
        return __zy_call_obj_slice_try(f, seq.iterSlice());
    }
    if (comptime @TypeOf(seq) == ZyList(ZyAny)) return __zy_call_obj_slice_try(f, seq.items.items);
    var xs = ZyList(ZyAny).init();
    for (__zy_as_slice(seq)) |a| xs.append(ZyAny.from(a));
    return __zy_call_obj_slice_try(f, xs.items.items);
}
fn __zy_dyn_call(f: anytype, args: anytype) ZyAny {
    return __zy_dyn_call_try(f, args) catch __zy_unhandled();
}

/// A compiled function called with dynamic arguments (a function value
/// held in a dynamic container): its entry in `__zy_eval_fns`.
/// A function value (`ZyFn`) called through a dynamic value: its own entry
/// (by `key`), the arguments bound to its signature by CPython's rule.
fn __zy_fn_dyncall_kw(key: []const u8, name: []const u8, av: []const ZyAny, kw: ZyAny) __zy_RErr!ZyAny {
    var bind_err: ?[]const u8 = null;
    var found = false;
    var sbuf: [16]?ZyAny = undefined;
    const no_kw = kw == .none or (kw == .dict and kw.asDict().len() == 0);
    for (__zy_eval_fns) |f| {
        if (!std.mem.eql(u8, f.key, key)) continue;
        found = true;
        const sig = f.sig.?;
        // Zero-allocation positional fast path when no kwargs and no *args/**kwargs.
        if (no_kw and sig.star == null and sig.dstar == null and sig.names.len <= sbuf.len and av.len <= sig.npos) {
            var ok = true;
            for (0..sig.names.len) |i| {
                if (i < av.len) {
                    sbuf[i] = av[i];
                } else if (sig.defaults[i]) {
                    sbuf[i] = null;
                } else {
                    ok = false;
                    break;
                }
            }
            if (ok) {
                if (try f.bound.?(sbuf[0..sig.names.len])) |v| return v;
                continue;
            }
        }
        switch (__zy_bind_rt_buf(sig, av, kw, &sbuf)) {
            .ok => |slots| if (try f.bound.?(slots)) |v| return v,
            .err => |m| if (bind_err == null) {
                bind_err = m;
            },
        }
    }
    if (bind_err) |m| return __zy_raise(__ZY_TYPE_ERROR, m);
    if (found) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}() got arguments it cannot take", .{name}) catch "TypeError");
    // (A builtin passed as a value, or a function with no entry of its own.)
    if (kw == .dict and kw.len() > 0) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}() cannot take keyword arguments here", .{name}) catch "TypeError");
    return __zy_fn_dyncall(name, av);
}
fn __zy_fn_dyncall(name: []const u8, av: []const ZyAny) __zy_RErr!ZyAny {
    // `print` passed as a value (a callback): its arguments, space-separated.
    if (std.mem.eql(u8, name, "__bi_print") or std.mem.eql(u8, name, "print")) {
        for (av, 0..) |a, i| {
            if (i > 0) __zy_write_stdout(" ");
            __zy_write_stdout(__zy_str(a));
        }
        __zy_write_stdout("\n");
        return ZyAny.fromNone();
    }
    var arity_seen = false;
    for (__zy_eval_fns) |f| {
        if (!std.mem.eql(u8, f.name, name)) continue;
        arity_seen = true;
        if (f.arity != av.len and !(av.len >= f.min_arity and av.len < f.arity)) continue;
        if (try f.call(av)) |v| return v;
    }
    if (arity_seen) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}() got arguments it cannot take", .{name}) catch "TypeError");
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}() cannot be called here", .{name}) catch "TypeError");
}
/// The object of a method called through the table, as the method takes
/// it (by pointer, or by value for a class kept by value).
inline fn __ze_self(comptime F: type, p: anytype) @typeInfo(F).@"fn".params[0].type.? {
    const S = @typeInfo(F).@"fn".params[0].type.?;
    const V = @TypeOf(p.*);
    // (The version for a receiver of any type, `__zydyn`: the object as a
    // value of any type.)
    if (comptime S == ZyAny) {
        if (comptime V == ZyAny) return p.*;
        if (comptime @typeInfo(V) == .pointer) return ZyAny.from(p.*);
        return ZyAny.from(p);
    }
    if (comptime @typeInfo(S) == .pointer) {
        if (comptime @typeInfo(V) == .pointer) return p.*;
        return p;
    }
    if (comptime @typeInfo(V) == .pointer) return p.*.*;
    return p.*;
}
/// `with cm:` where `cm` has no fixed class: its `__enter__()` when it runs.
fn __zy_dyn_cm_enter_try(cm: ZyAny) __zy_RErr!ZyAny {
    // (A native object, a file: its methods by name.)
    if (cm == .obj and !cm.obj.vt.program_class) if (cm.obj.vt.call) |c| return c(cm.obj.ptr, "__enter__", .{ .tuple = __zy_box_handle(ZyList(ZyAny).init()) }, ZyAny.fromNone());
    const f = try __zy_getattr_try(cm, "__enter__");
    return __zy_call_obj_try(f, ZyList(ZyAny).init(), ZyAny.fromNone());
}
/// Its `__exit__(type, value, traceback)`: the exception that left the
/// block (or None three times); what it returns says whether to suppress it.
fn __zy_dyn_cm_exit_try(cm: ZyAny, e: ?__ZyExcVal) __zy_RErr!ZyAny {
    var xs = ZyList(ZyAny).init();
    if (e) |v| {
        xs.append(__zy_exc_type_of(v));
        xs.append(ZyAny.from(v));
    } else {
        xs.append(ZyAny.fromNone());
        xs.append(ZyAny.fromNone());
    }
    xs.append(ZyAny.fromNone());
    if (cm == .obj and !cm.obj.vt.program_class) if (cm.obj.vt.call) |c| return c(cm.obj.ptr, "__exit__", .{ .tuple = __zy_box_handle(xs) }, ZyAny.fromNone());
    return __zy_call_obj_try(try __zy_getattr_try(cm, "__exit__"), xs, ZyAny.fromNone());
}
