// ---- Classes made when the program runs (rt_rtclass.zig) ----
//
// `type(name, bases, ns)` makes a class when the program runs: Python's
// class statement done by a call. Its class object is a `__ZyClassObj`
// like any other (`is`, `repr`, `isinstance(C, type)`), holding its
// `__ZyRtClass`: its bases, its MRO, its namespace (`C.__dict__`) and the
// table of its instances. That table is made for it (each class its own:
// its name and MRO are those of `type(x)`, `isinstance`, an error's
// message), and its operations read the class's namespace when they run:
// an object `__ZyRtObject` keeps its attributes in its own dict, and what
// its class defines (methods, properties, dunders) is looked up along the
// MRO, as Python does.

/// A class made at run time (`__ZyClassObj.__zy_rt`).
pub const __ZyRtClass = struct {
    /// Its class object (its identity, `__name__`, `__module__`).
    cls: *__ZyClassObj,
    qualname: []const u8,
    /// Class objects: its bases, and its MRO (itself first, `object` last).
    bases: []const ZyAny,
    mro: []const ZyAny,
    /// Its namespace (`C.__dict__`), in the order it was given.
    dict: *ZyDict(ZyAny, ZyAny),
    /// The table of its instances (`refresh`).
    vt: __ZyObjVT,
    mro_names: [][]const u8,
    /// The built-in type of its MRO (`int`, `str`, `list`...), when it is a
    /// subclass of one: its objects are values of that type.
    base_type: ?*__ZyClassObj = null,
};

/// An object of a class made at run time: its class and its `__dict__`;
/// of a subclass of a built-in type, the value of that type it is.
const __ZyRtObject = struct {
    rt: *__ZyRtClass,
    dict: *ZyDict(ZyAny, ZyAny),
    value: ZyAny = .{ .none = {} },
};

/// The built-in types a class can inherit from (Python's acceptable bases;
/// `object` is every class's).
const __zy_rt_value_types = [_][]const u8{ "int", "float", "complex", "str", "bytes", "bytearray", "tuple", "list", "dict", "set", "frozenset" };
/// Those whose value `__init__` fills (`__new__` makes it empty).
const __zy_rt_mutable_types = [_][]const u8{ "bytearray", "list", "dict", "set" };
fn __zy_rt_in(names: []const []const u8, n: []const u8) bool {
    for (names) |x| if (std.mem.eql(u8, x, n)) return true;
    return false;
}
/// The built-in type `name` called with these arguments: its value.
fn __zy_rt_make_value(bt: *__ZyClassObj, args: ZyAny, kw: ZyAny) __zy_RErr!ZyAny {
    var xs = ZyList(ZyAny).init();
    if (args != .none) for (args.iterSlice()) |a| xs.append(a);
    return __zy_call_obj_try(.{ .obj = __ZyObj.of(bt) }, xs, kw);
}

/// The `__name__` of the module whose code runs now (its function's frame:
/// one of a module's names its file, `__zy_file_modules`; the program's,
/// none).
fn __zy_cur_module() []const u8 {
    if (__zy_depth > 0 and __zy_depth <= __zy_frames.len) {
        const f = __zy_frames[__zy_depth - 1].file;
        if (f.len > 0) for (__zy_file_modules) |e| if (std.mem.eql(u8, e[0], f)) return e[1];
    }
    return __zy_main_module;
}

/// The class made at run time that class object `c` is, if it is one.
fn __zy_rt_of_class(c: ZyAny) ?*__ZyRtClass {
    if (comptime !__zy_has_rt_classes) return null;
    if (c != .obj or c.obj.vt != __zy_obj_vt(__ZyClassObj)) return null;
    const co: *__ZyClassObj = @ptrCast(@alignCast(c.obj.ptr));
    return if (co.__zy_rt) |r| @ptrCast(@alignCast(r)) else null;
}

/// The object of a class made at run time that `x` is, if it is one.
fn __zy_rt_obj_of(x: ZyAny) ?*__ZyRtObject {
    if (comptime !__zy_has_rt_classes) return null;
    if (x != .obj or x.obj.vt.rt == null) return null;
    return @ptrCast(@alignCast(x.obj.ptr));
}

fn __zy_rt_class_value(rt: *__ZyRtClass) ZyAny {
    return .{ .obj = __ZyObj.of(rt.cls) };
}

/// Whether class object `c` is `object`.
fn __zy_rt_is_object(c: ZyAny) bool {
    if (c != .obj or c.obj.vt != __zy_obj_vt(__ZyClassObj)) return false;
    const co: *__ZyClassObj = @ptrCast(@alignCast(c.obj.ptr));
    return co.__zy_rt == null and co.builtin and std.mem.eql(u8, co.__name__, "object");
}

/// What the class defines under `name`, along its MRO (`object` defines
/// nothing here: its defaults are the operations' own).
fn __zy_rt_lookup(rt: *__ZyRtClass, name: []const u8) ?ZyAny {
    return __zy_class_lookup(__zy_rt_class_value(rt), name);
}

// ---- A class's namespace and Python's lookup along its MRO ----
//
// Every class keeps its namespace: one made at run time in its dict
// (`__ZyRtClass.dict`); one of the program in what it declares (its class
// variables, globals of Zig, and its functions: `__zy_classown`) and, for a
// name it does not declare that the program gives it when it runs
// (`C.x = v`, `cls.x = v`, `setattr(C, ...)`), in a dict like that one, made
// on the first such store (`__ZyObjVT.ns`). A store to a name it declares
// writes its variable. One lookup reads them all, class by class in the
// order of the MRO, as Python does.

/// Sentinel stored in a class's runtime namespace (`__ZyObjVT.ns`) when an
/// attribute originally declared statically on the class is deleted at runtime
/// (`del C.attr`, `delattr(C, name)`). Stops `__zy_vt_own` from falling back to
/// `vt.classown` so MRO lookup continues cleanly to base classes or raises
/// `AttributeError`.
const __ZyDeleted = struct {
    pub const __zy_pyname = "__zy_deleted__";
};
var __zy_deleted_singleton: __ZyDeleted = .{};
inline fn __zy_deleted_val() ZyAny {
    return .{ .obj = __ZyObj.of(&__zy_deleted_singleton) };
}
inline fn __zy_is_deleted(v: ZyAny) bool {
    return v == .obj and v.obj.vt == __zy_obj_vt(__ZyDeleted);
}

/// What class `vt` of the program holds itself under `name` (one level of
/// its MRO): what it was given when the program ran (respecting deletion
/// tombstones), then what it declares.
fn __zy_vt_own(vt: *const __ZyObjVT, name: []const u8) ?ZyAny {
    if (vt.ns) |slot| if (slot.*) |ns| if (ns.get(ZyAny.from(name))) |v| {
        if (__zy_is_deleted(v)) return null;
        return v;
    };
    if (vt.classown) |own| return own(name);
    return null;
}

/// Whether `vt` or any class in its MRO has a runtime namespace override or
/// deletion tombstone for `name`.
inline fn __zy_vt_has_ns_override(vt: *const __ZyObjVT, name: []const u8) bool {
    if (vt.ns) |slot| if (slot.*) |ns| if (ns.get(ZyAny.from(name)) != null) return true;
    for (vt.mro_vts) |b| if (b.ns) |slot| if (slot.*) |ns| if (ns.get(ZyAny.from(name)) != null) return true;
    return false;
}

/// Whether `vt` itself (not its bases) has a runtime deletion tombstone for `name`.
inline fn __zy_vt_own_deleted(vt: *const __ZyObjVT, name: []const u8) bool {
    if (vt.ns) |slot| if (slot.*) |ns| if (ns.get(ZyAny.from(name))) |v| return __zy_is_deleted(v);
    return false;
}

/// Fast-path guard for method calls and attribute reads on class `P` (or
/// instance `o` of `P`): false in 1-2 predictable checks when neither `o`'s
/// instance dict nor any class in `P`'s MRO has a dynamic override or tombstone
/// for `name`. Pass `null` for `o` on class-level or `super()` lookups.
inline fn __zy_has_dyn_override(comptime P: type, o: anytype, name: []const u8) bool {
    const T = @TypeOf(o);
    if (comptime T != type and T != @TypeOf(null)) {
        if (__ZyXattr.map.count() != 0 and __ZyXattr.get(o, name) != null) return true;
    }
    const vt = __zy_obj_vt(P);
    if (vt.mut_ver) |mv| {
        if (mv.* == 0) {
            var any_mut = false;
            for (vt.mro_vts) |b| if (b.mut_ver) |bmv| if (bmv.* != 0) {
                any_mut = true;
                break;
            };
            if (!any_mut) return false;
        }
    }
    return __zy_vt_has_ns_override(vt, name);
}

/// Fast-path guard checking only class-level MRO mutations (for dunders such as
/// `__str__`, `__len__`, `__add__`, `__call__`, which Python looks up on the
/// type rather than the instance `__dict__`).
inline fn __zy_ret_any(v: anytype) ZyAny {
    if (comptime @TypeOf(v) == void) return ZyAny.fromNone();
    return ZyAny.from(v);
}

inline fn __zy_has_cls_ns_override(comptime P: type, name: []const u8) bool {
    return __zy_has_dyn_override(P, null, name);
}

/// What class object `c` holds itself under `name`: one made at run time,
/// its dict; one of the program, `__zy_vt_own`; a built-in type, nothing
/// here (its objects' value has its methods).
fn __zy_class_own(c: ZyAny, name: []const u8) ?ZyAny {
    if (__zy_rt_of_class(c)) |r| return r.dict.get(ZyAny.from(name));
    if (c != .obj or c.obj.vt != __zy_obj_vt(__ZyClassObj)) return null;
    const co: *__ZyClassObj = @ptrCast(@alignCast(c.obj.ptr));
    if (co.builtin) return null;
    const vt = co.vt orelse return null;
    return __zy_vt_own(vt, name);
}

/// What class `vt` of the program has under `name`: the first class of its
/// MRO that holds it.
fn __zy_vt_lookup(vt: *const __ZyObjVT, name: []const u8) ?ZyAny {
    if (__zy_vt_own(vt, name)) |v| return v;
    for (vt.mro_vts) |b| if (__zy_vt_own(b, name)) |v| return v;
    return null;
}

/// Python's lookup of `name` in class object `c`: the first class of its
/// MRO that holds it (null: none).
fn __zy_class_lookup(c: ZyAny, name: []const u8) ?ZyAny {
    if (__zy_rt_of_class(c)) |r| {
        for (r.mro) |m| if (__zy_class_own(m, name)) |v| return v;
        return null;
    }
    if (c != .obj or c.obj.vt != __zy_obj_vt(__ZyClassObj)) return null;
    const co: *__ZyClassObj = @ptrCast(@alignCast(c.obj.ptr));
    if (co.builtin) return null;
    const vt = co.vt orelse return null;
    return __zy_vt_lookup(vt, name);
}

/// Whether `v`, found in a class, is a descriptor with `__get__` (a
/// property, an object whose class defines it) and whether it also sets
/// (`__set__` / `__delete__`: a data descriptor).
fn __zy_rt_descr(v: ZyAny, comptime what: []const u8) bool {
    if (v != .obj or v.obj.vt.function or v.obj.vt == __zy_obj_vt(__ZyClassObj)) return false;
    if (v.obj.vt == __zy_obj_vt(__ZyDescrWrap)) return false;
    return __zy_rt_has(v, what);
}

/// Whether `v`'s class has the method `name` (its class made at run time
/// defines it, or its table lists it).
fn __zy_rt_has(v: ZyAny, name: []const u8) bool {
    if (v != .obj) return false;
    if (v.obj.vt.rt) |r| return __zy_rt_lookup(@ptrCast(@alignCast(r)), name) != null;
    for (v.obj.vt.meths) |m| if (std.mem.eql(u8, m, name)) return true;
    return false;
}

/// `v` found in the class, read through `obj` (None: through the class):
/// a function bound to it, a descriptor's `__get__`, anything else itself.
fn __zy_rt_get(v: ZyAny, obj: ZyAny, cls: ZyAny) __zy_RErr!ZyAny {
    if (__zy_rt_descr(v, "__get__")) return __zy_dyn_callmethod_try(v, "__get__", .{ obj, cls }, ZyAny.fromNone());
    return __zy_descr_get(v, obj, cls);
}

/// The method `name` of `self`'s class, called on it (null: the class does
/// not define it).
fn __zy_rt_call_dunder(self: ZyAny, rt: *__ZyRtClass, name: []const u8, args: []const ZyAny) __zy_RErr!?ZyAny {
    const f = __zy_rt_lookup(rt, name) orelse return null;
    const m = try __zy_rt_get(f, self, __zy_rt_class_value(rt));
    var xs = ZyList(ZyAny).init();
    for (args) |a| xs.append(a);
    return try __zy_call_obj_try(m, xs, ZyAny.fromNone());
}

fn __zy_rt_self(p: *anyopaque) ZyAny {
    const o: *__ZyRtObject = @ptrCast(@alignCast(p));
    return .{ .obj = .{ .ptr = p, .vt = &o.rt.vt } };
}

/// The operations of an object of a class made at run time (its table's).
const __ZyRtOps = struct {
    fn obj(p: *anyopaque) *__ZyRtObject {
        return @ptrCast(@alignCast(p));
    }
    /// The value of its built-in type (`__ZyObjVT.value`).
    fn value(p: *anyopaque) ZyAny {
        return obj(p).value;
    }
    /// The value of one whose class inherits a class of the program built
    /// on a built-in type (`class H(str)`, on `UserString`): its `data`.
    fn dataValue(p: *anyopaque) ZyAny {
        return obj(p).dict.get(ZyAny.from("data")) orelse ZyAny.fromNone();
    }
    /// The value of built-in type `x` is, an object of a subclass of one.
    fn valueOf(x: ZyAny) ?ZyAny {
        const o = __zy_rt_obj_of(x) orelse return null;
        return if (o.rt.base_type != null) o.value else null;
    }
    fn reprDefault(p: *anyopaque, w: *__ZyBuf) void {
        const o = obj(p);
        // (Of a subclass of a built-in type: the type's, `int.__repr__`.)
        if (o.rt.base_type != null) return o.value.repr(w);
        var buf: [64]u8 = undefined;
        w.writeAll("<");
        w.writeAll(o.rt.cls.__module__);
        w.writeAll(".");
        w.writeAll(o.rt.qualname);
        w.writeAll(std.fmt.bufPrint(&buf, " object at 0x{x}>", .{@intFromPtr(p)}) catch " object>");
    }
    fn textOf(p: *anyopaque, name: []const u8) ?[]const u8 {
        const r = (__zy_rt_call_dunder(__zy_rt_self(p), obj(p).rt, name, &.{}) catch __zy_unhandled()) orelse return null;
        if (r != .str) {
            __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s} returned non-string (type {s})", .{ name, __zy_type_repr_name(__zy_dyn_typename(r)) }) catch "TypeError") catch {};
            __zy_unhandled();
        }
        return r.str;
    }
    fn repr(p: *anyopaque, w: *__ZyBuf) void {
        if (textOf(p, "__repr__")) |s| return w.writeAll(s);
        reprDefault(p, w);
    }
    fn str(p: *anyopaque, w: *__ZyBuf) void {
        if (textOf(p, "__str__")) |s| return w.writeAll(s);
        // (`str`, `bytes` and `bytearray` define their own `__str__`; the
        // other built-in types, `object`'s: the `repr`.)
        if (obj(p).rt.base_type) |bt| if (__zy_rt_in(&.{ "str", "bytes", "bytearray" }, bt.__name__)) return obj(p).value.print(w);
        repr(p, w);
    }
    fn eq(a: *anyopaque, b: *anyopaque) bool {
        const r = (__zy_rt_call_dunder(__zy_rt_self(a), obj(a).rt, "__eq__", &.{__zy_rt_self(b)}) catch __zy_unhandled()) orelse {
            if (obj(a).rt.base_type != null) return ZyAny.eql(obj(a).value, obj(b).value);
            return a == b;
        };
        if (r.isNotImplemented()) return a == b;
        return r.truthy();
    }
    fn getattr(p: *anyopaque, name: []const u8) ?ZyAny {
        return getattrTry(p, name) catch __zy_unhandled();
    }
    fn getattrTry(p: *anyopaque, name: []const u8) __zy_RErr!?ZyAny {
        const o = obj(p);
        const self = __zy_rt_self(p);
        const cls = __zy_rt_class_value(o.rt);
        const eqs = std.mem.eql;
        if (eqs(u8, name, "__class__")) return cls;
        if (eqs(u8, name, "__dict__")) return .{ .dict = @ptrCast(o.dict) };
        const cv = __zy_rt_lookup(o.rt, name);
        // A data descriptor of the class goes before the object's own.
        if (cv) |v| if (__zy_rt_descr(v, "__set__") or __zy_rt_descr(v, "__delete__")) return try __zy_rt_get(v, self, cls);
        if (o.dict.get(ZyAny.from(name))) |v| return v;
        if (cv) |v| return try __zy_rt_get(v, self, cls);
        // Its built-in type's (`int.bit_length`, `str.upper`), bound to its
        // value.
        if (o.rt.base_type != null) if (__zy_getattr_opt(o.value, name)) |v| return v;
        // The class's `__getattr__`, when nothing else has it.
        if (__zy_rt_lookup(o.rt, "__getattr__") != null) return __zy_rt_call_dunder(self, o.rt, "__getattr__", &.{ZyAny.from(name)}) catch |e| {
            if (__zy_exc_isa(__zy_exc.type_id, __ZY_ATTRIBUTE_ERROR)) return null;
            return e;
        };
        return null;
    }
    fn setattr(p: *anyopaque, name: []const u8, v: ZyAny) bool {
        const o = obj(p);
        if (__zy_rt_lookup(o.rt, name)) |d| if (__zy_rt_descr(d, "__set__")) {
            _ = __zy_dyn_callmethod_try(d, "__set__", .{ __zy_rt_self(p), v }, ZyAny.fromNone()) catch __zy_unhandled();
            return true;
        };
        o.dict.put(ZyAny.from(name), v);
        return true;
    }
    fn vars(p: *anyopaque) ZyDict([]const u8, ZyAny) {
        var d = ZyDict([]const u8, ZyAny).init();
        for (obj(p).dict.items.items) |e| if (e.used and e.key == .str) d.put(e.key.str, e.value);
        return d;
    }
    /// `x.m(args)` by name: the attribute, called.
    fn call(p: *anyopaque, name: []const u8, args: ZyAny, kw: ZyAny) __zy_RErr!ZyAny {
        // Neither it nor its class has it: its built-in type's method on
        // its value, as on a dynamic value of that type (the views' way).
        const o = obj(p);
        if (o.rt.base_type != null and o.dict.get(ZyAny.from(name)) == null and __zy_rt_lookup(o.rt, name) == null) {
            const no_kw = kw != .dict or kw.asDict().len() == 0;
            return (if (no_kw) __zy_any_own_method(o.value, name, args.iterSlice()) else null) orelse
                try __zy_dyn_callmethod_star_try(o.value, name, .{}, args, if (kw == .dict) kw else ZyAny.from(ZyDict(ZyAny, ZyAny).init()), null);
        }
        const f = (try getattrTry(p, name)) orelse return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object has no attribute '{s}'", .{ obj(p).rt.cls.__name__, name }) catch "AttributeError");
        var xs = ZyList(ZyAny).init();
        for (args.iterSlice()) |a| xs.append(a);
        return __zy_call_obj_try(f, xs, kw);
    }
    fn dunder(p: *anyopaque, name: []const u8, args: []const ZyAny) __zy_RErr!ZyAny {
        return (try __zy_rt_call_dunder(__zy_rt_self(p), obj(p).rt, name, args)) orelse
            __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object has no attribute '{s}'", .{ obj(p).rt.cls.__name__, name }) catch "TypeError");
    }
    /// `a op b` and `a < b`: `a.__op__(b)` with `a` an object of the class,
    /// `b.__rop__(a)` with `b` one (the protocol's turns are the caller's,
    /// `ZyAny.arithImpl` / `cmpProto`); null: the class does not define it.
    fn binop(a: ZyAny, b: ZyAny, op: u8) __zy_RErr!?ZyAny {
        // `b in a`: its `__contains__`, else its built-in type's, else by
        // iterating it (Python's fallback).
        if (op == 'c') {
            const o = __zy_rt_obj_of(a) orelse return null;
            if (try __zy_rt_call_dunder(a, o.rt, "__contains__", &.{b})) |r| return ZyAny.from(r.truthy());
            if (__zy_rt_lookup(o.rt, "__iter__") == null) if (o.rt.base_type != null) return ZyAny.from(o.value.contains(b));
            if (o.rt.vt.iter != null or o.rt.vt.step != null) {
                var src = __zy_any_iter(a);
                while (try src.next()) |x| if (ZyAny.eql(x, b)) return ZyAny.from(true);
                return ZyAny.from(false);
            }
            return null;
        }
        const fwd: []const u8 = switch (op) {
            '+' => "__add__", '-' => "__sub__", '*' => "__mul__", '/' => "__truediv__", 'f' => "__floordiv__", 'm' => "__mod__", 'p' => "__pow__", '@' => "__matmul__", '&' => "__and__", '|' => "__or__", '^' => "__xor__", '<' => "__lshift__", '>' => "__rshift__",
            'l' => "__lt__", 'L' => "__le__", 'g' => "__gt__", 'G' => "__ge__", 'e' => "__eq__", 'n' => "__ne__",
            else => return null,
        };
        const cmp = switch (op) {
            'l', 'L', 'g', 'G', 'e', 'n' => true,
            else => false,
        };
        if (__zy_rt_obj_of(a)) |o| if (try __zy_rt_call_dunder(a, o.rt, fwd, &.{b})) |r| return r;
        if (cmp) return inherited(a, b, op);
        const refl: []const u8 = switch (op) {
            '+' => "__radd__", '-' => "__rsub__", '*' => "__rmul__", '/' => "__rtruediv__", 'f' => "__rfloordiv__", 'm' => "__rmod__", 'p' => "__rpow__", '@' => "__rmatmul__", '&' => "__rand__", '|' => "__ror__", '^' => "__rxor__", '<' => "__rlshift__", else => "__rrshift__",
        };
        if (__zy_rt_obj_of(b)) |o| if (try __zy_rt_call_dunder(b, o.rt, refl, &.{a})) |r| return r;
        return inherited(a, b, op);
    }
    /// What the class does not redefine: its built-in type's operator on
    /// the values (`int.__add__`, `str.__lt__`), NotImplemented when it
    /// does not take the other operand (Python's TypeError then names the
    /// classes).
    fn inherited(a: ZyAny, b: ZyAny, op: u8) __zy_RErr!?ZyAny {
        const va = valueOf(a);
        const vb = valueOf(b);
        if (va == null and vb == null) return null;
        const x = va orelse a;
        const y = vb orelse b;
        const ni = ZyAny.from(__ZyNotImplemented{});
        switch (op) {
            'e' => return ZyAny.from(ZyAny.eql(x, y)),
            'n' => return ZyAny.from(!ZyAny.eql(x, y)),
            inline 'l', 'L', 'g', 'G' => |c| {
                // (The other an object of a class made at run time: its own
                // method's turn, the protocol's.)
                if (__zy_rt_obj_of(x) != null or __zy_rt_obj_of(y) != null or !ZyAny.orderable(x, y)) return ni;
                return ZyAny.from(try ZyAny.richcmp(x, y, c));
            },
            inline '+', '-', '*', '/', 'f', 'm', 'p', '&', '|', '^', '<', '>' => |c| {
                if (__zy_rt_obj_of(x) != null or __zy_rt_obj_of(y) != null or !ZyAny.arithOk(x, y, c)) return ni;
                return try ZyAny.arithTry(x, y, c);
            },
            else => return null,
        }
    }
    /// Whether the class itself (not its built-in type) defines `name`.
    fn defines(p: *anyopaque, name: []const u8) bool {
        return __zy_rt_lookup(obj(p).rt, name) != null;
    }
    fn len(p: *anyopaque) __zy_RErr!i64 {
        if (!defines(p, "__len__")) return value(p).len();
        return (try __zy_len_result_try(try dunder(p, "__len__", &.{}))).toI64();
    }
    fn getitem(p: *anyopaque, k: ZyAny) __zy_RErr!ZyAny {
        if (!defines(p, "__getitem__")) return __zy_any_getitem_try(value(p), k);
        return dunder(p, "__getitem__", &.{k});
    }
    fn setitem(p: *anyopaque, k: ZyAny, v: ZyAny) __zy_RErr!void {
        if (!defines(p, "__setitem__")) return value(p).setIndex(k, v);
        _ = try dunder(p, "__setitem__", &.{ k, v });
    }
    fn delitem(p: *anyopaque, k: ZyAny) __zy_RErr!void {
        if (!defines(p, "__delitem__")) return __zy_any_delitem_try(value(p), k);
        _ = try dunder(p, "__delitem__", &.{k});
    }
    fn callobj(p: *anyopaque, args: []const ZyAny, kw: ZyAny) __zy_RErr!ZyAny {
        const f = __zy_rt_lookup(obj(p).rt, "__call__") orelse return __zy_not_callable(__zy_rt_self(p));
        var xs = ZyList(ZyAny).init();
        for (args) |a| xs.append(a);
        return __zy_call_obj_try(try __zy_rt_get(f, __zy_rt_self(p), __zy_rt_class_value(obj(p).rt)), xs, kw);
    }
    /// An iterable: the iterator its `__iter__` gives.
    fn iterobj(p: *anyopaque) __zy_RErr!ZyAny {
        return dunder(p, "__iter__", &.{});
    }
    /// An iterable: what its `__iter__` gives, gone through.
    fn iter(p: *anyopaque) []const ZyAny {
        if (!defines(p, "__iter__")) return value(p).iterSlice();
        const it = dunder(p, "__iter__", &.{}) catch __zy_unhandled();
        var out = ZyList(ZyAny).init();
        var src = __zy_any_iter(it);
        while (src.next() catch __zy_unhandled()) |v| out.append(v);
        return out.slice();
    }
    /// An iterator (its class defines `__next__`): its next item, null at
    /// StopIteration.
    fn step(p: *anyopaque) __zy_RErr!?ZyAny {
        return dunder(p, "__next__", &.{}) catch |e| {
            if (__zy_exc_isa(__zy_exc.type_id, __ZY_STOP_ITERATION)) return null;
            return e;
        };
    }
    fn hash(p: *anyopaque) ZyInt {
        const r = dunder(p, "__hash__", &.{}) catch __zy_unhandled();
        if (r != .int and r != .boolean) {
            __zy_raise(__ZY_TYPE_ERROR, "__hash__ method should return an integer") catch {};
            __zy_unhandled();
        }
        return if (r == .boolean) ZyInt.fromI64(@intFromBool(r.boolean)) else r.asZyInt();
    }
    fn truth(p: *anyopaque) __zy_RErr!bool {
        if (__zy_rt_lookup(obj(p).rt, "__bool__") != null) {
            const r = try dunder(p, "__bool__", &.{});
            if (r != .boolean) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "__bool__ should return bool, returned {s}", .{__zy_type_repr_name(__zy_dyn_typename(r))}) catch "TypeError");
            return r.boolean;
        }
        if (!defines(p, "__len__") and obj(p).rt.base_type != null) return value(p).truthyTry();
        return (try len(p)) != 0;
    }
    fn toint(p: *anyopaque) ZyInt {
        if (!defines(p, "__index__") and !defines(p, "__int__")) return value(p).asZyInt();
        const r = dunder(p, if (__zy_rt_lookup(obj(p).rt, "__index__") != null) "__index__" else "__int__", &.{}) catch __zy_unhandled();
        return r.asZyInt();
    }
};

/// The table of `rt`'s instances from what its class defines now (made
/// again when something is set on the class: `C.__len__ = f`).
fn __zy_rt_refresh(rt: *__ZyRtClass) void {
    const has = struct {
        fn f(r: *__ZyRtClass, n: []const u8) bool {
            return __zy_rt_lookup(r, n) != null;
        }
    }.f;
    // Its built-in type is one of these.
    const bt = struct {
        fn f(r: *__ZyRtClass, names: []const []const u8) bool {
            const t = r.base_type orelse return false;
            return __zy_rt_in(names, t.__name__);
        }
    }.f;
    var names = std.ArrayList([]const u8).empty;
    for (rt.mro) |c| if (__zy_rt_of_class(c)) |r| {
        for (r.dict.items.items) |e| if (e.used and e.key == .str) {
            var seen = false;
            for (names.items) |n| if (std.mem.eql(u8, n, e.key.str)) {
                seen = true;
            };
            if (!seen) names.append(__zy_coll_alloc(), e.key.str) catch @panic("MemoryError");
        };
    };
    const full = std.fmt.allocPrint(__zy_str_alloc(), "<class '{s}.{s}'>", .{ rt.cls.__module__, rt.qualname }) catch @panic("MemoryError");
    const O = __ZyRtOps;
    rt.vt = .{
        .typename = full,
        .mro = rt.mro_names,
        .meths = names.items,
        .str = O.str,
        .repr = O.repr,
        .eq = O.eq,
        .getattr = O.getattr,
        .setattr = O.setattr,
        .vars = O.vars,
        .call = O.call,
        .binop = O.binop,
        .len = if (has(rt, "__len__") or bt(rt, &.{ "str", "bytes", "bytearray", "tuple", "list", "dict", "set", "frozenset" })) O.len else null,
        .getitem = if (has(rt, "__getitem__") or bt(rt, &.{ "str", "bytes", "bytearray", "tuple", "list", "dict" })) O.getitem else null,
        .setitem = if (has(rt, "__setitem__") or bt(rt, &.{ "bytearray", "list", "dict" })) O.setitem else null,
        .delitem = if (has(rt, "__delitem__") or bt(rt, &.{ "bytearray", "list", "dict" })) O.delitem else null,
        .callobj = if (has(rt, "__call__")) O.callobj else null,
        .iter = if ((has(rt, "__iter__") and !has(rt, "__next__")) or bt(rt, &.{ "str", "bytes", "bytearray", "tuple", "list", "dict", "set", "frozenset" })) O.iter else null,
        .step = if (has(rt, "__next__")) O.step else null,
        .iterobj = if (has(rt, "__iter__") and !has(rt, "__next__")) O.iterobj else null,
        .toint = if (has(rt, "__index__") or has(rt, "__int__") or bt(rt, &.{"int"})) O.toint else null,
        .hash = if (has(rt, "__hash__") and !__zy_rt_hash_none(rt)) O.hash else null,
        // `__eq__` without `__hash__`: Python's `__hash__ = None` (that of
        // `list`, `dict`, `set` and `bytearray` too).
        .unhashable = __zy_rt_hash_none(rt) or (has(rt, "__eq__") and !has(rt, "__hash__")) or
            (!has(rt, "__hash__") and bt(rt, &.{ "bytearray", "list", "dict", "set" })),
        .truth = if (has(rt, "__bool__") or has(rt, "__len__") or rt.base_type != null) O.truth else null,
        .program_class = true,
        .rt = rt,
        .value = if (rt.base_type != null) O.value else if (staticValueBased(rt)) O.dataValue else null,
    };
}
/// Whether class `rt` made at run time inherits a class of the program built
/// on a built-in type (its MRO's names hold that type's, `__zy_rt_c3`).
fn staticValueBased(rt: *__ZyRtClass) bool {
    for (rt.mro_names) |n| if (__zy_rt_in(&__zy_rt_value_types, n)) return true;
    return false;
}
/// `__hash__ = None` in the class.
fn __zy_rt_hash_none(rt: *__ZyRtClass) bool {
    const v = __zy_rt_lookup(rt, "__hash__") orelse return false;
    return v == .none;
}

/// The MRO of class object `c` (C3: `__zy_rt_c3`).
fn __zy_rt_mro_of(c: ZyAny) __zy_RErr![]const ZyAny {
    if (__zy_rt_of_class(c)) |r| return r.mro;
    if (__zy_rt_is_object(c)) {
        const one = __zy_coll_alloc().alloc(ZyAny, 1) catch @panic("MemoryError");
        one[0] = c;
        return one;
    }
    // A class of the program: itself, then what it inherits (its table's
    // MRO: a class of the program by its table, a built-in type by its
    // name), `object` last.
    const co: *__ZyClassObj = @ptrCast(@alignCast(c.obj.ptr));
    if (co.vt) |vt| if (vt.program_class and !co.builtin) {
        var out = std.ArrayList(ZyAny).empty;
        out.append(__zy_coll_alloc(), c) catch @panic("MemoryError");
        // (Its Python MRO when the class has one, `C.__mro__`: the table's
        // own may name a base twice, a built-in base and the class that
        // stands for it, which C3 cannot order.)
        const names = if (vt.py_mro.len > 0) vt.py_mro else vt.mro;
        for (names[1..]) |n| {
            var bc: ?ZyAny = null;
            for (vt.mro_vts) |b| if (std.mem.eql(u8, b.mro[0], n) or (b.py_mro.len > 0 and std.mem.eql(u8, b.py_mro[0], n))) {
                bc = .{ .obj = __ZyObj.of(__zy_class_of_vt(b)) };
                break;
            };
            const v = bc orelse __zy_type_named(n);
            const dup = for (out.items) |o| {
                if (__zy_rt_same(o, v)) break true;
            } else false;
            if (!dup) out.append(__zy_coll_alloc(), v) catch @panic("MemoryError");
        }
        if (!__zy_rt_is_object(out.items[out.items.len - 1])) out.append(__zy_coll_alloc(), __zy_type_named("object")) catch @panic("MemoryError");
        return out.items;
    };
    // A built-in type that classes can inherit from: itself, `object`.
    if (co.builtin and __zy_rt_in(&__zy_rt_value_types, co.__name__)) {
        const two = __zy_coll_alloc().alloc(ZyAny, 2) catch @panic("MemoryError");
        two[0] = c;
        two[1] = __zy_type_named("object");
        return two;
    }
    // (Python's built-in types that are final.)
    if (co.builtin and __zy_rt_in(&.{ "bool", "range", "slice", "NoneType", "function", "method", "builtin_function_or_method", "generator", "memoryview", "list_iterator", "NotImplementedType", "ellipsis" }, co.__name__))
        return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "type '{s}' is not an acceptable base type", .{co.__name__}) catch "TypeError");
    // An exception class or `type` (a metaclass) as a base of a class made
    // at run time is the next unit of work.
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "a class made at run time cannot have '{s}' as a base yet", .{co.__name__}) catch "TypeError");
}
fn __zy_rt_same(a: ZyAny, b: ZyAny) bool {
    return a == .obj and b == .obj and a.obj.ptr == b.obj.ptr;
}
/// Python's C3 linearization of `cls` with these bases.
fn __zy_rt_c3(cls: ZyAny, bases: []const ZyAny) __zy_RErr![]const ZyAny {
    var seqs = std.ArrayList(std.ArrayList(ZyAny)).empty;
    const al = __zy_coll_alloc();
    for (bases) |b| {
        var s = std.ArrayList(ZyAny).empty;
        s.appendSlice(al, try __zy_rt_mro_of(b)) catch @panic("MemoryError");
        seqs.append(al, s) catch @panic("MemoryError");
    }
    var tail = std.ArrayList(ZyAny).empty;
    tail.appendSlice(al, bases) catch @panic("MemoryError");
    seqs.append(al, tail) catch @panic("MemoryError");
    var out = std.ArrayList(ZyAny).empty;
    out.append(al, cls) catch @panic("MemoryError");
    while (true) {
        var any = false;
        for (seqs.items) |s| if (s.items.len > 0) {
            any = true;
        };
        if (!any) break;
        var pick: ?ZyAny = null;
        for (seqs.items) |s| {
            if (s.items.len == 0) continue;
            const cand = s.items[0];
            var in_tail = false;
            for (seqs.items) |t| {
                if (t.items.len > 1) for (t.items[1..]) |x| if (__zy_rt_same(x, cand)) {
                    in_tail = true;
                };
            }
            if (!in_tail) {
                pick = cand;
                break;
            }
        }
        const c = pick orelse return __zy_raise(__ZY_TYPE_ERROR, "Cannot create a consistent method resolution order (MRO)");
        out.append(al, c) catch @panic("MemoryError");
        for (seqs.items) |*s| if (s.items.len > 0 and __zy_rt_same(s.items[0], c)) {
            _ = s.orderedRemove(0);
        };
    }
    return out.items;
}

/// `type(name, bases, ns, **kw)` (and `type.__new__(type, ...)`): the class
/// made, as Python's `type.__new__` makes it; `module`: the `__name__` of
/// the module that calls it.
fn __zy_type_new(name: ZyAny, bases0: ZyAny, ns: ZyAny, kw: ZyAny, module: []const u8) __zy_RErr!ZyAny {
    const name_s = name.strOf() orelse return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "type.__new__() argument 1 must be str, not {s}", .{__zy_type_repr_name(__zy_dyn_typename(name))}) catch "TypeError");
    const bases_t = bases0.builtinValue();
    if (!(bases_t == .tuple or (bases_t == .list and bases_t.seq().is_tuple))) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "type.__new__() argument 2 must be tuple, not {s}", .{__zy_type_repr_name(__zy_dyn_typename(bases0))}) catch "TypeError");
    const nsd = ns.builtinValue();
    if (nsd != .dict) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "type.__new__() argument 3 must be dict, not {s}", .{__zy_type_repr_name(__zy_dyn_typename(ns))}) catch "TypeError");
    const al = __zy_coll_alloc();
    var bases = std.ArrayList(ZyAny).empty;
    for (bases_t.iterSlice()) |b| {
        if (b != .obj or b.obj.vt != __zy_obj_vt(__ZyClassObj)) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "bases must be types, not {s}", .{__zy_type_repr_name(__zy_dyn_typename(b))}) catch "TypeError");
        bases.append(al, b) catch @panic("MemoryError");
    }
    if (bases.items.len == 0) bases.append(al, __zy_type_named("object")) catch @panic("MemoryError");
    // Its namespace: a copy of `ns` (`__qualname__` out of it, its
    // `__module__` and `__doc__` in it); a `__new__` that is a plain function
    // is a staticmethod, `__init_subclass__` / `__class_getitem__` are
    // classmethods.
    const d = __zy_pool_create(ZyDict(ZyAny, ZyAny));
    d.* = ZyDict(ZyAny, ZyAny).init();
    var qualname: []const u8 = name_s;
    for (nsd.asDict().items.items) |e| if (e.used) {
        if (e.key == .str and std.mem.eql(u8, e.key.str, "__qualname__")) {
            if (e.value != .str) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "type __qualname__ must be a str, not {s}", .{__zy_type_repr_name(__zy_dyn_typename(e.value))}) catch "TypeError");
            qualname = e.value.str;
            continue;
        }
        var v = e.value;
        if (e.key == .str and v == .obj and v.obj.vt.function) {
            const k = e.key.str;
            if (std.mem.eql(u8, k, "__new__")) v = __zy_rt_wrap(v, .static) else if (std.mem.eql(u8, k, "__init_subclass__") or std.mem.eql(u8, k, "__class_getitem__")) v = __zy_rt_wrap(v, .class);
        }
        d.put(e.key, v);
    };
    if (d.get(ZyAny.from("__module__")) == null) d.put(ZyAny.from("__module__"), ZyAny.from(module));
    if (d.get(ZyAny.from("__doc__")) == null) d.put(ZyAny.from("__doc__"), ZyAny.fromNone());
    const mod_v = d.get(ZyAny.from("__module__")).?;
    const co = al.create(__ZyClassObj) catch @panic("MemoryError");
    const rt = __zy_pool_create(__ZyRtClass);
    co.* = .{ .__name__ = name_s, .__module__ = if (mod_v == .str) mod_v.str else module, .__zy_rt = rt };
    const cls: ZyAny = .{ .obj = __ZyObj.of(co) };
    rt.* = .{ .cls = co, .qualname = qualname, .bases = bases.items, .mro = &.{}, .dict = d, .vt = undefined, .mro_names = &.{} };
    rt.mro = try __zy_rt_c3(cls, bases.items);
    // Its classes' names, and the built-in type a class of the program is
    // built on (`class H(str)`, on `UserString`: its objects are `str`s).
    var names = std.ArrayList([]const u8).empty;
    for (rt.mro) |c| {
        const bc: *__ZyClassObj = @ptrCast(@alignCast(c.obj.ptr));
        names.append(al, bc.__name__) catch @panic("MemoryError");
        if (__zy_rt_of_class(c) != null or bc.builtin) continue;
        const bvt = bc.vt orelse continue;
        for (bvt.mro) |n| if (__zy_rt_in(&__zy_rt_value_types, n)) {
            const dup = for (names.items) |h| {
                if (std.mem.eql(u8, h, n)) break true;
            } else false;
            if (!dup) names.append(al, n) catch @panic("MemoryError");
        };
    }
    rt.mro_names = names.items;
    // The built-in type its objects are values of (one: two would need
    // two layouts).
    for (rt.mro) |c| if (__zy_rt_of_class(c) == null) {
        const bc: *__ZyClassObj = @ptrCast(@alignCast(c.obj.ptr));
        if (!bc.builtin or !__zy_rt_in(&__zy_rt_value_types, bc.__name__)) continue;
        if (rt.base_type) |prev| if (prev != bc) return __zy_raise(__ZY_TYPE_ERROR, "multiple bases have instance lay-out conflict");
        rt.base_type = bc;
    };
    __zy_rt_refresh(rt);
    co.vt = &rt.vt;
    __zy_class_reg.append(al, co) catch @panic("MemoryError");
    // `__set_name__` of what the namespace holds, then the parent's
    // `__init_subclass__` (with the call's keywords).
    for (d.items.items) |e| if (e.used and e.key == .str and e.value == .obj and !e.value.obj.vt.function) {
        if (__zy_rt_has(e.value, "__set_name__")) _ = try __zy_dyn_callmethod_try(e.value, "__set_name__", .{ cls, e.key }, ZyAny.fromNone());
    };
    var parent_init: ?ZyAny = null;
    for (rt.mro[1..]) |c| if (__zy_rt_of_class(c)) |r| if (r.dict.get(ZyAny.from("__init_subclass__"))) |v| {
        parent_init = v;
        break;
    };
    if (parent_init) |f| {
        _ = try __zy_call_obj_try(try __zy_rt_get(f, ZyAny.fromNone(), cls), ZyList(ZyAny).init(), kw);
    } else if (kw == .dict and kw.len() > 0) {
        return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}.__init_subclass__() takes no keyword arguments", .{name_s}) catch "TypeError");
    }
    return cls;
}

/// `staticmethod(f)` / `classmethod(f)`.
fn __zy_rt_wrap(f: ZyAny, kind: __ZyFnKind) ZyAny {
    const p = __zy_pool_create(__ZyDescrWrap);
    p.* = .{ .__func__ = f, .__zy_kind = kind };
    return .{ .obj = __ZyObj.of(p) };
}

/// `T.__new__(cls, *args)` and `T.__init__(self, *args)` of a built-in
/// type `T` (`tuple.__new__(cls, xs)` in a class's `__new__`): an object of
/// `cls`, a subclass of `T` made at run time, whose value is `T(*args)` (a
/// mutable type's starts empty: its `__init__` fills it); `cls` `T` itself,
/// `T(*args)`. Null: not one of these.
fn __zy_rt_builtin_type_fn(name: []const u8, a: []const ZyAny, kw: ZyAny) __zy_RErr!?ZyAny {
    const dot = std.mem.indexOfScalar(u8, name, '.') orelse return null;
    const tn = name[0..dot];
    const m = name[dot + 1 ..];
    if (!__zy_rt_in(&__zy_rt_value_types, tn)) return null;
    const is_new = std.mem.eql(u8, m, "__new__");
    if (!is_new and !std.mem.eql(u8, m, "__init__")) return null;
    if (a.len == 0) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}.{s}(): not enough arguments", .{ tn, m }) catch "TypeError");
    var rest = ZyList(ZyAny).init();
    rest.is_tuple = true;
    for (a[1..]) |x| rest.append(x);
    const mutable = __zy_rt_in(&__zy_rt_mutable_types, tn);
    if (is_new) {
        const cls = a[0];
        if (comptime __zy_has_rt_classes) if (__zy_rt_of_class(cls)) |rt| {
            const bt = rt.base_type orelse return null;
            if (!std.mem.eql(u8, bt.__name__, tn)) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}.__new__({s}): {s} is not a subtype of {s}", .{ tn, rt.cls.__name__, rt.cls.__name__, tn }) catch "TypeError");
            const self = __zy_rt_new_object(rt);
            if (!mutable) __zy_rt_obj_of(self).?.value = try __zy_rt_make_value(bt, .{ .tuple = __zy_box_handle(rest) }, kw);
            return self;
        };
        if (cls == .obj and cls.obj.vt == __zy_obj_vt(__ZyClassObj)) {
            const co: *__ZyClassObj = @ptrCast(@alignCast(cls.obj.ptr));
            const cn = co.__name__;
            if (std.mem.eql(u8, cn, tn)) return try __zy_builtin_apply_kw(tn, rest.items.items, kw);
            // A class of the program built on `T` (`class P(int)`, on
            // collections' `_UserInt`, whose `__mro__` names `int`): a new
            // object of it whose value, its `data`, is `T(*args)` (a
            // mutable type's starts empty); none of its `__init__` runs.
            if (co.vt) |v| if (__zy_rt_in(v.mro, tn)) {
                const o = try __zy_class_rawnew(cls);
                const val = try __zy_builtin_apply_kw(tn, if (mutable) &.{} else rest.items.items, if (mutable) ZyAny.fromNone() else kw);
                _ = o.obj.vt.setattr(o.obj.ptr, "data", val);
                return o;
            };
            return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}.__new__({s}): {s} is not a subtype of {s}", .{ tn, cn, cn, tn }) catch "TypeError");
        }
        return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}.__new__(X): X is not a type object ({s})", .{ tn, __zy_type_repr_name(__zy_dyn_typename(cls)) }) catch "TypeError");
    }
    if (comptime !__zy_has_rt_classes) return null;
    // `T.__init__(self, *args)`: an immutable type's is `object`'s (its
    // value is made); a mutable one's value, made again from them.
    const o = __zy_rt_obj_of(a[0]) orelse return null;
    if (o.rt.base_type == null or !std.mem.eql(u8, o.rt.base_type.?.__name__, tn)) return null;
    if (mutable) {
        const v = try __zy_rt_make_value(o.rt.base_type.?, .{ .tuple = __zy_box_handle(rest) }, kw);
        o.value.clear();
        if (o.value == .dict or o.value == .set) o.value.update(v) else o.value.extend(v);
    }
    return ZyAny.fromNone();
}

/// Whether class object `c` is one of the program's built on an immutable
/// built-in type (`class H(str)`, whose `__mro__` names `str`).
fn __zy_class_on_immutable(c: ZyAny) bool {
    if (c != .obj or c.obj.vt != __zy_obj_vt(__ZyClassObj)) return false;
    const co: *__ZyClassObj = @ptrCast(@alignCast(c.obj.ptr));
    const vt = co.vt orelse return false;
    for (vt.mro) |n| if (__zy_rt_in(&__zy_rt_value_types, n) and !__zy_rt_in(&__zy_rt_mutable_types, n)) return true;
    return false;
}

/// The `__init__` a call of class `rt` runs (null: object's). Python's
/// lookup, where the classes past one built on an immutable built-in type
/// (`class H(str)`, built on `UserString`) stand for that type, whose
/// `__init__` is object's.
fn __zy_rt_init_lookup(rt: *__ZyRtClass) ?ZyAny {
    var on_imm = false;
    for (rt.mro) |c| {
        const imm = __zy_class_on_immutable(c);
        if (on_imm and !imm) return null;
        if (imm) on_imm = true;
        if (__zy_class_own(c, "__init__")) |v| return v;
    }
    return null;
}

/// `C(*args, **kw)` with `C` made at run time: its `__new__` (object's: a
/// new object), then its `__init__` when `__new__` gave an object of it.
fn __zy_rt_class_call(rt: *__ZyRtClass, args: ZyAny, kw: ZyAny) __zy_RErr!ZyAny {
    const cls = __zy_rt_class_value(rt);
    const has_args = args.iterSlice().len > 0 or (kw == .dict and kw.len() > 0);
    const new_f = __zy_rt_lookup(rt, "__new__");
    const init_f = __zy_rt_init_lookup(rt);
    var self: ZyAny = undefined;
    if (new_f) |f| {
        var xs = ZyList(ZyAny).init();
        xs.append(cls);
        for (args.iterSlice()) |a| xs.append(a);
        self = try __zy_call_obj_try(try __zy_rt_get(f, ZyAny.fromNone(), cls), xs, kw);
        // Not an object of this class: no `__init__`.
        const so = __zy_rt_obj_of(self) orelse return self;
        var mine = false;
        for (so.rt.mro) |c| if (__zy_rt_same(c, cls)) {
            mine = true;
        };
        if (!mine) return self;
    } else {
        if (has_args and init_f == null and rt.base_type == null) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}() takes no arguments", .{rt.cls.__name__}) catch "TypeError");
        self = __zy_rt_new_object(rt);
        // A subclass of a built-in type: the type's `__new__`, its value
        // made from the arguments (a mutable one's `__init__` fills it, when
        // the class does not define its own).
        if (rt.base_type) |bt| if (!__zy_rt_in(&__zy_rt_mutable_types, bt.__name__) or init_f == null) {
            __zy_rt_obj_of(self).?.value = try __zy_rt_make_value(bt, args, kw);
        };
    }
    if (init_f) |f| {
        var xs = ZyList(ZyAny).init();
        for (args.iterSlice()) |a| xs.append(a);
        const r = try __zy_call_obj_try(try __zy_rt_get(f, self, cls), xs, kw);
        if (r != .none) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "__init__() should return None, not '{s}'", .{__zy_type_repr_name(__zy_dyn_typename(r))}) catch "TypeError");
    } else if (has_args and new_f == null and rt.base_type == null) {
        return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}() takes no arguments", .{rt.cls.__name__}) catch "TypeError");
    }
    return self;
}

/// `object.__new__(C)` with `C` made at run time: an object of it with an
/// empty `__dict__` (of a subclass of a built-in type, the type's empty
/// value).
fn __zy_rt_new_object(rt: *__ZyRtClass) ZyAny {
    const o = __zy_pool_create(__ZyRtObject);
    const d = __zy_pool_create(ZyDict(ZyAny, ZyAny));
    d.* = ZyDict(ZyAny, ZyAny).init();
    o.* = .{ .rt = rt, .dict = d };
    if (rt.base_type) |bt| o.value = __zy_rt_make_value(bt, ZyAny.fromNone(), ZyAny.fromNone()) catch __zy_unhandled();
    return .{ .obj = .{ .ptr = @ptrCast(o), .vt = &rt.vt } };
}

/// What class object `C` made at run time holds under `name` (`C.x`): its
/// specials, then its namespace along its MRO (a function as itself, a
/// classmethod bound to it, a descriptor's `__get__(None, C)`).
pub fn __zy_rt_class_attr(rt: *__ZyRtClass, name: []const u8) __zy_RErr!?ZyAny {
    const eqs = std.mem.eql;
    const cls = __zy_rt_class_value(rt);
    if (eqs(u8, name, "__qualname__")) return ZyAny.from(rt.qualname);
    if (eqs(u8, name, "__dict__")) return .{ .dict = @ptrCast(rt.dict) };
    if (eqs(u8, name, "__bases__") or eqs(u8, name, "__mro__")) {
        var xs = ZyList(ZyAny).init();
        xs.is_tuple = true;
        for (if (eqs(u8, name, "__bases__")) rt.bases else rt.mro) |c| xs.append(c);
        return .{ .tuple = __zy_box_handle(xs) };
    }
    if (eqs(u8, name, "__base__")) return rt.bases[0];
    if (eqs(u8, name, "__class__")) return __zy_type_named("type");
    if (__zy_rt_lookup(rt, name)) |v| return try __zy_rt_get(v, ZyAny.fromNone(), cls);
    return null;
}

/// `C.name = v` (`cls.name = v`, `setattr(C, name, v)`): into its
/// namespace. One made at run time, its dict (`__zy_rt_class_setattr`); one
/// of the program, its variable when it declares the name (`__zy_classset`),
/// else its namespace's dict, made on the first such store. False: a class
/// that takes no attributes (a built-in type).
pub fn __zy_class_setattr(co: *__ZyClassObj, name: []const u8, v: ZyAny) bool {
    if (comptime __zy_has_rt_classes) if (co.__zy_rt) |r| return __zy_rt_class_setattr(@ptrCast(@alignCast(r)), name, v);
    if (co.builtin) return false;
    const vt = co.vt orelse return false;
    if (vt.mut_ver) |mv| mv.* += 1;
    // Only write through the static class variable when `v` is not a descriptor
    // or callable override (functions/descriptors live in `vt.ns` so descriptor
    // binding works even if a class variable is replaced with a method/property).
    const is_callable_or_descr = v == .obj and (v.obj.vt.function or v.obj.vt == __zy_obj_vt(__ZyDescrWrap) or __zy_rt_descr(v, "__get__") or __zy_rt_descr(v, "__set__") or __zy_rt_descr(v, "__delete__"));
    if (!is_callable_or_descr) {
        if (vt.classset) |set| if (set(name, v)) {
            if (vt.ns) |slot| if (slot.*) |ns| {
                _ = ns.pop(ZyAny.from(name));
            };
            return true;
        };
    }
    const slot = vt.ns orelse return false;
    const ns = slot.* orelse blk: {
        const d = __zy_pool_create(ZyDict(ZyAny, ZyAny));
        d.* = ZyDict(ZyAny, ZyAny).init();
        slot.* = d;
        break :blk d;
    };
    ns.put(ZyAny.from(name), v);
    return true;
}

/// `del C.name` / `delattr(C, name)`: removes `name` from `C`'s own namespace
/// (or stores a deletion tombstone if `C` declared it statically). Per Python
/// semantics, deleting an attribute inherited from a base raises AttributeError.
pub fn __zy_class_delattr_try(co: *__ZyClassObj, name: []const u8) __zy_RErr!void {
    if (comptime __zy_has_rt_classes) if (co.__zy_rt) |r| {
        const rt: *__ZyRtClass = @ptrCast(@alignCast(r));
        if (rt.dict.pop(ZyAny.from(name)) == null) {
            return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "type object '{s}' has no attribute '{s}'", .{ co.__name__, name }) catch "AttributeError");
        }
        for (__zy_class_reg.items) |c| if (c.__zy_rt) |cr| {
            const sub: *__ZyRtClass = @ptrCast(@alignCast(cr));
            for (sub.mro) |m| if (__zy_rt_of_class(m) == rt) {
                __zy_rt_refresh(sub);
                break;
            };
        };
        return;
    };
    if (co.builtin) {
        return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "cannot set '{s}' attribute of immutable type '{s}'", .{ name, co.__name__ }) catch "TypeError");
    }
    const vt = co.vt orelse return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "type object '{s}' has no attribute '{s}'", .{ co.__name__, name }) catch "AttributeError");
    if (__zy_vt_own(vt, name) == null) {
        return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "type object '{s}' has no attribute '{s}'", .{ co.__name__, name }) catch "AttributeError");
    }
    const slot = vt.ns orelse return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "type object '{s}' has no attribute '{s}'", .{ co.__name__, name }) catch "AttributeError");
    const ns = slot.* orelse blk: {
        const d = __zy_pool_create(ZyDict(ZyAny, ZyAny));
        d.* = ZyDict(ZyAny, ZyAny).init();
        slot.* = d;
        break :blk d;
    };
    ns.put(ZyAny.from(name), __zy_deleted_val());
    if (vt.mut_ver) |mv| mv.* += 1;
}
fn __zy_class_delattr(co: *__ZyClassObj, name: []const u8) void {
    __zy_class_delattr_try(co, name) catch __zy_unhandled();
}

/// `C.name` read when the program runs (a name the program may give a class
/// when it runs, or one no class of its MRO declares): Python's lookup
/// (`__zy_class_lookup`) through the class, a function as itself, a
/// classmethod bound to `C`, a descriptor's `__get__(None, C)`; else what
/// the class has as a type (`__name__`, `object`'s methods); else Python's
/// AttributeError.
pub fn __zy_class_getattr_try(co: *__ZyClassObj, name: []const u8) __zy_RErr!ZyAny {
    const cls: ZyAny = .{ .obj = __ZyObj.of(co) };
    if (comptime __zy_has_rt_classes) if (co.__zy_rt) |r| {
        if (try __zy_rt_class_attr(@ptrCast(@alignCast(r)), name)) |v| return v;
        return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "type object '{s}' has no attribute '{s}'", .{ co.__name__, name }) catch "AttributeError");
    };
    if (__zy_class_lookup(cls, name)) |v| {
        return try __zy_rt_get(v, ZyAny.fromNone(), cls);
    } else if (co.__zy_getprop(name)) |v| return v;
    return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "type object '{s}' has no attribute '{s}'", .{ co.__name__, name }) catch "AttributeError");
}
fn __zy_class_getattr(co: *__ZyClassObj, name: []const u8) ZyAny {
    return __zy_class_getattr_try(co, name) catch __zy_unhandled();
}

/// `obj.name` looked up with full Python descriptor & MRO precedence:
///   1. Data descriptor (`__set__` / `__delete__`) in `P`'s MRO (`vt.ns` + tombstones + `classown`)
///   2. Instance attributes (visible struct field if not deleted, then `__ZyXattr`)
///   3. Non-data descriptor / class attribute in `P`'s MRO (bound via `__zy_rt_get`)
///   4. `__getattr__` in `P`'s MRO
///   5. `object` / builtin base attributes
///   6. `AttributeError`
fn __zy_obj_class_getattr_try(o: anytype, name: []const u8) __zy_RErr!ZyAny {
    const T = @TypeOf(o);
    if (comptime __zy_is_poly(T)) switch (o) {
        inline else => |__pv| return __zy_obj_class_getattr_try(__pv, name),
    };
    const P = __ZyObjOf(T);
    const vt = __zy_obj_vt(P);
    const self_any = ZyAny.from(o);
    const cls_any: ZyAny = .{ .obj = __ZyObj.of(__zy_class_obj(P)) };
    const cv = __zy_vt_lookup(vt, name);
    // 1. Data descriptor on MRO beats instance __dict__.
    if (cv) |v| if (__zy_rt_descr(v, "__set__") or __zy_rt_descr(v, "__delete__")) {
        return __zy_rt_get(v, self_any, cls_any);
    };
    // 2. Instance attributes: struct fields (unless deleted), then __ZyXattr.
    if (comptime @typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_pyname")) {
        const s = if (comptime @typeInfo(T) == .pointer) o.* else o;
        inline for (@typeInfo(P).@"struct".fields) |f| {
            if (comptime __zy_attr_visible(f.name) and __zy_field_boxable(f.type)) {
                if (std.mem.eql(u8, f.name, name) and !__zy_field_deleted(o, name)) return ZyAny.from(@field(s, f.name));
            }
        }
    }
    if (__ZyXattr.get(o, name)) |v| return v;
    // 3. Static @property fallback if not overridden/tombstoned in vt.ns.
    if (comptime @typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_getprop_try")) {
        if (!__zy_vt_has_ns_override(vt, name)) {
            const op: *P = if (comptime @typeInfo(T) == .pointer) @constCast(o) else @constCast(&o);
            if (try op.__zy_getprop_try(name)) |v| return v;
        }
    } else if (comptime @typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_getprop")) {
        if (!__zy_vt_has_ns_override(vt, name)) {
            const op: *P = if (comptime @typeInfo(T) == .pointer) @constCast(o) else @constCast(&o);
            if (op.__zy_getprop(name)) |v| return v;
        }
    }
    // 4. Non-data descriptor / class method / class variable on MRO.
    if (cv) |v| return __zy_rt_get(v, self_any, cls_any);
    // 5. Fallback to __getattr__ on MRO (including dynamically installed ones).
    if (!std.mem.eql(u8, name, "__getattr__")) {
        if (__zy_vt_lookup(vt, "__getattr__")) |ga| {
            const bound = try __zy_rt_get(ga, self_any, cls_any);
            const av = [_]ZyAny{ZyAny.from(name)};
            return __zy_call_obj_slice_try(bound, &av);
        }
    }
    if (comptime @typeInfo(P) == .@"struct" and @hasDecl(P, "__zy_mro") and @hasDecl(P, "__zy_pyname")) {
        if (__zy_object_attr(P, self_any, name)) |v| return v;
        if (__zy_builtin_based_data(self_any)) |d| if (__zy_getattr_opt(d, name)) |v| return v;
    }
    __zy_no_attr_set(__zy_attr_owner(o), name);
    return error.ZyRaise;
}
fn __zy_obj_class_getattr(o: anytype, name: []const u8) ZyAny {
    return __zy_obj_class_getattr_try(o, name) catch __zy_unhandled();
}

/// Unified dynamic method call on an instance `o` of class `P`: resolves `name`
/// with full Python descriptor/instance/MRO semantics and calls it.
fn __zy_obj_call_method_dyn_try(o: anytype, name: []const u8, pos: anytype, star: anytype, kwargs: ZyAny, dstar: anytype) __zy_RErr!ZyAny {
    const f = try __zy_obj_class_getattr_try(o, name);
    if (comptime @TypeOf(star) == @TypeOf(null) and @TypeOf(dstar) == @TypeOf(null)) {
        if (kwargs == .none or (kwargs == .dict and kwargs.asDict().len() == 0)) {
            const np = @typeInfo(@TypeOf(pos)).@"struct".fields.len;
            var av: [np]ZyAny = undefined;
            inline for (pos, 0..) |p, i| av[i] = ZyAny.from(p);
            return __zy_call_obj_slice_try(f, &av);
        }
    }
    return __zy_dyn_call_star_try(f, pos, star, kwargs, dstar);
}
fn __zy_obj_call_method_dyn(o: anytype, name: []const u8, pos: anytype, star: anytype, kwargs: ZyAny, dstar: anytype) ZyAny {
    return __zy_obj_call_method_dyn_try(o, name, pos, star, kwargs, dstar) catch __zy_unhandled();
}

/// Unified dynamic call on a class `C` (`C.m(...)`, including `C.m(obj, ...)`
/// unbound methods, `@staticmethod`, `@classmethod`, and custom descriptors).
fn __zy_cls_call_method_dyn_try(comptime C: type, name: []const u8, pos: anytype, star: anytype, kwargs: ZyAny, dstar: anytype) __zy_RErr!ZyAny {
    const f = try __zy_class_getattr_try(__zy_class_obj(C), name);
    if (comptime @TypeOf(star) == @TypeOf(null) and @TypeOf(dstar) == @TypeOf(null)) {
        if (kwargs == .none or (kwargs == .dict and kwargs.asDict().len() == 0)) {
            const np = @typeInfo(@TypeOf(pos)).@"struct".fields.len;
            var av: [np]ZyAny = undefined;
            inline for (pos, 0..) |p, i| av[i] = ZyAny.from(p);
            return __zy_call_obj_slice_try(f, &av);
        }
    }
    return __zy_dyn_call_star_try(f, pos, star, kwargs, dstar);
}
fn __zy_cls_call_method_dyn(comptime C: type, name: []const u8, pos: anytype, star: anytype, kwargs: ZyAny, dstar: anytype) ZyAny {
    return __zy_cls_call_method_dyn_try(C, name, pos, star, kwargs, dstar) catch __zy_unhandled();
}

/// Unified dynamic `super(after, o).name(...)` on a program class instance `o`:
/// walks `o`'s MRO strictly after `after` (or starting at `after` when
/// `inclusive` is true, for `Base.m(obj, ...)`), respecting `vt.ns` overrides
/// and deletion tombstones.
fn __zy_prog_super_call_dyn_try(o: anytype, after: []const u8, inclusive: bool, name: []const u8, pos: anytype, star: anytype, kwargs: ZyAny, dstar: anytype) __zy_RErr!ZyAny {
    const T = @TypeOf(o);
    if (comptime __zy_is_poly(T)) switch (o) {
        inline else => |__pv| return __zy_prog_super_call_dyn_try(__pv, after, inclusive, name, pos, star, kwargs, dstar),
    };
    const P = __ZyObjOf(T);
    const self_vt = __zy_obj_vt(P);
    const self_any = ZyAny.from(o);
    const cls_any: ZyAny = .{ .obj = __ZyObj.of(__zy_class_obj(P)) };
    var passed = false;
    var found: ?ZyAny = null;
    // Check self_vt first, then mro_vts.
    {
        const match_self = (self_vt.keys.len > 0 and std.mem.eql(u8, self_vt.keys[0], after)) or (self_vt.mro.len > 0 and std.mem.eql(u8, self_vt.mro[0], after));
        if (inclusive and match_self) passed = true;
        if (passed) {
            if (__zy_vt_own(self_vt, name)) |v| found = v;
        }
        if (!inclusive and match_self) passed = true;
    }
    if (found == null) {
        for (self_vt.mro_vts) |bvt| {
            const match_b = (bvt.keys.len > 0 and std.mem.eql(u8, bvt.keys[0], after)) or (bvt.mro.len > 0 and std.mem.eql(u8, bvt.mro[0], after));
            if (inclusive and match_b) passed = true;
            if (passed) {
                if (__zy_vt_own(bvt, name)) |v| {
                    found = v;
                    break;
                }
            }
            if (!inclusive and match_b) passed = true;
        }
    }
    const raw = found orelse return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'super' object has no attribute '{s}'", .{name}) catch "AttributeError");
    const f = try __zy_rt_get(raw, self_any, cls_any);
    if (comptime @TypeOf(star) == @TypeOf(null) and @TypeOf(dstar) == @TypeOf(null)) {
        if (kwargs == .none or (kwargs == .dict and kwargs.asDict().len() == 0)) {
            const np = @typeInfo(@TypeOf(pos)).@"struct".fields.len;
            var av: [np]ZyAny = undefined;
            inline for (pos, 0..) |p, i| av[i] = ZyAny.from(p);
            return __zy_call_obj_slice_try(f, &av);
        }
    }
    return __zy_dyn_call_star_try(f, pos, star, kwargs, dstar);
}
fn __zy_prog_super_call_dyn(o: anytype, after: []const u8, inclusive: bool, name: []const u8, pos: anytype, star: anytype, kwargs: ZyAny, dstar: anytype) ZyAny {
    return __zy_prog_super_call_dyn_try(o, after, inclusive, name, pos, star, kwargs, dstar) catch __zy_unhandled();
}

/// Dynamic attribute store on a program instance `o` when class `P` may have a
/// dynamically installed data descriptor (`property`, `__set__`) on `name`:
/// invokes the descriptor's `__set__` first, else writes to struct field or `__ZyXattr`.
fn __zy_obj_setattr_dyn_try(o: anytype, name: []const u8, v: ZyAny) __zy_RErr!void {
    const T = @TypeOf(o);
    if (comptime __zy_is_poly(T)) switch (o) {
        inline else => |__pv| return __zy_obj_setattr_dyn_try(__pv, name, v),
    };
    const P = __ZyObjOf(T);
    const vt = __zy_obj_vt(P);
    if (__zy_vt_lookup(vt, name)) |d| {
        if (__zy_rt_descr(d, "__set__")) {
            _ = try __zy_dyn_callmethod_try(d, "__set__", .{ ZyAny.from(o), v }, ZyAny.fromNone());
            return;
        }
    }
    if (!__zy_vt_has_ns_override(vt, name)) {
        if (try __zy_prop_by_name(o, name, v, true)) return;
    }
    return __zy_dictsetattr_try(o, name, v);
}
fn __zy_obj_setattr_dyn(o: anytype, name: []const u8, v: ZyAny) void {
    __zy_obj_setattr_dyn_try(o, name, v) catch __zy_unhandled();
}

/// Dynamic attribute delete on a program instance `o` when class `P` may have a
/// dynamically installed data descriptor (`property`, `__delete__`) on `name`.
fn __zy_obj_delattr_dyn_try(o: anytype, name: []const u8) __zy_RErr!void {
    const T = @TypeOf(o);
    if (comptime __zy_is_poly(T)) switch (o) {
        inline else => |__pv| return __zy_obj_delattr_dyn_try(__pv, name),
    };
    const P = __ZyObjOf(T);
    const vt = __zy_obj_vt(P);
    if (__zy_vt_lookup(vt, name)) |d| {
        if (__zy_rt_descr(d, "__delete__")) {
            _ = try __zy_dyn_callmethod_try(d, "__delete__", .{ZyAny.from(o)}, ZyAny.fromNone());
            return;
        }
    }
    if (!__zy_vt_has_ns_override(vt, name)) {
        if (try __zy_prop_by_name(o, name, ZyAny.fromNone(), false)) return;
    }
    return __zy_delattr_own(o, name);
}
fn __zy_obj_delattr_dyn(o: anytype, name: []const u8) void {
    __zy_obj_delattr_dyn_try(o, name) catch __zy_unhandled();
}

/// Call a dynamically overridden special dunder method (`__str__`, `__repr__`,
/// `__len__`, `__add__`, `__call__`, etc.) on class `P`'s MRO. Per Python's
/// data model, dunders are resolved on the type only (never instance `__dict__`).
/// Returns null if the dunder was deleted (tombstoned) everywhere in `P`'s MRO.
fn __zy_call_dunder_ns_try(comptime P: type, o: anytype, name: []const u8, args: []const ZyAny) __zy_RErr!?ZyAny {
    const vt = __zy_obj_vt(P);
    const raw = __zy_vt_lookup(vt, name) orelse return null;
    const f = try __zy_rt_get(raw, ZyAny.from(o), .{ .obj = __ZyObj.of(__zy_class_obj(P)) });
    return try __zy_call_obj_slice_try(f, args);
}

/// `object.__init_subclass__(**kw)`: nothing, and no keywords (`nkw` of
/// them given: Python's TypeError, `qual` the class's).
fn __zy_object_init_subclass(qual: []const u8, kw: anytype) __zy_RErr!void {
    const K = @TypeOf(kw);
    const nkw: i64 = if (comptime K == comptime_int) kw else if (comptime K == ZyAny) (if (kw == .dict) kw.asDict().len() else 0) else kw.len();
    if (nkw == 0) return;
    return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s}() takes no keyword arguments", .{qual}) catch "TypeError");
}

/// A tuple of these texts (`__static_attributes__`).
fn __zy_str_tuple(names: []const []const u8) ZyAny {
    var xs = ZyList(ZyAny).init();
    xs.is_tuple = true;
    for (names) |n| xs.append(ZyAny.from(n));
    return .{ .tuple = __zy_box_handle(xs) };
}

/// `C.__dict__` of class `P` of the program: what it declares (`d`) and,
/// after it in the order it was given, what the program gave it when it ran
/// (its namespace's dict).
fn __zy_class_dict_ns(d0: ZyDict([]const u8, ZyAny), comptime P: type) ZyDict([]const u8, ZyAny) {
    var d = d0;
    if (__zy_obj_vt(P).ns) |slot| if (slot.*) |ns| for (ns.items.items) |e| if (e.used) {
        if (e.key == .str) {
            if (__zy_is_deleted(e.value)) {
                _ = d.pop(e.key.str);
            } else d.put(e.key.str, e.value);
        }
    };
    return d;
}

/// `C.name = v` with `C` made at run time: in its namespace (`__name__` and
/// `__qualname__` rename it).
pub fn __zy_rt_class_setattr(rt: *__ZyRtClass, name: []const u8, v: ZyAny) bool {
    const eqs = std.mem.eql;
    if (eqs(u8, name, "__name__") and v == .str) {
        rt.cls.__name__ = v.str;
        return true;
    }
    if (eqs(u8, name, "__qualname__") and v == .str) {
        rt.qualname = v.str;
        __zy_rt_refresh(rt);
        return true;
    }
    if (eqs(u8, name, "__module__") and v == .str) rt.cls.__module__ = v.str;
    rt.dict.put(ZyAny.from(name), v);
    // What its objects do may have changed (`C.__len__ = f`), and that of
    // the classes made from it.
    for (__zy_class_reg.items) |c| if (c.__zy_rt) |r| {
        const sub: *__ZyRtClass = @ptrCast(@alignCast(r));
        for (sub.mro) |m| if (m == .obj and m.obj.ptr == @as(*anyopaque, @ptrCast(rt.cls))) {
            __zy_rt_refresh(sub);
            break;
        };
    };
    return true;
}

/// `super().name(args)` in a method of class `after` run on `obj`, an object
/// of a class made at run time that inherits it: what the next class of its
/// MRO after `after` holds under `name`, bound to `obj` and called.
fn __zy_super_call_try(obj: ZyAny, after: []const u8, name: []const u8, args: anytype, kw: ZyAny) __zy_RErr!ZyAny {
    var xs = ZyList(ZyAny).init();
    inline for (args) |a| xs.append(ZyAny.from(a));
    return __zy_super_call_list_try(obj, after, name, xs, kw);
}

/// The same with `*star` and `**dstar` (`super().m(a, *args, **kw)`).
fn __zy_super_call_star_try(obj: ZyAny, after: []const u8, name: []const u8, pos: anytype, star: anytype, kwargs: ZyAny, dstar: anytype) __zy_RErr!ZyAny {
    var xs = ZyList(ZyAny).init();
    inline for (pos) |a| xs.append(ZyAny.from(a));
    if (comptime @TypeOf(star) != @TypeOf(null)) {
        for (ZyAny.from(star).iterSlice()) |v| xs.append(v);
    }
    var kw = kwargs;
    if (comptime @TypeOf(dstar) != @TypeOf(null)) {
        const dv = ZyAny.from(dstar).builtinValue();
        if (dv != .dict) return __zy_raise(__ZY_TYPE_ERROR, "argument after ** must be a mapping");
        for (dv.asDict().items.items) |e| if (e.used) kw.asDict().put(e.key, e.value);
    }
    return __zy_super_call_list_try(obj, after, name, xs, kw);
}

fn __zy_super_call_list_try(obj: ZyAny, after: []const u8, name: []const u8, xs: ZyList(ZyAny), kw: ZyAny) __zy_RErr!ZyAny {
    const o = __zy_rt_obj_of(obj) orelse return __zy_raise(__ZY_TYPE_ERROR, "super(type, obj): obj must be an instance or subtype of type");
    var passed = false;
    var found: ?ZyAny = null;
    outer: for (o.rt.mro) |c| {
        if (__zy_rt_of_class(c)) |r| {
            if (passed) if (r.dict.get(ZyAny.from(name))) |v| {
                found = v;
                break :outer;
            };
            if (std.mem.eql(u8, r.cls.__name__, after)) passed = true;
            continue;
        }
        // A class of the program: its own functions (the classes it
        // inherits follow in this MRO, Python's order).
        const co: *__ZyClassObj = @ptrCast(@alignCast(c.obj.ptr));
        if (co.builtin) continue;
        const vt = co.vt orelse continue;
        if (vt.mro.len == 0) continue;
        const owner = vt.mro[0];
        if (passed) {
            if (__zy_vt_own(vt, name)) |v| {
                found = v;
                break :outer;
            }
            if (!__zy_vt_own_deleted(vt, name)) {
                for (__zy_eval_meths) |m| if (std.mem.eql(u8, m.name, name) and std.mem.eql(u8, m.owner, owner)) {
                    found = __zy_method_value(std.fmt.allocPrint(__zy_str_alloc(), "{s}.{s}", .{ owner, name }) catch @panic("MemoryError"), .method, co.__module__, null);
                    break :outer;
                };
            }
        }
        if (std.mem.eql(u8, owner, after)) passed = true;
    }
    const f = found orelse return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'super' object has no attribute '{s}'", .{name}) catch "AttributeError");
    return __zy_call_obj_try(try __zy_rt_get(f, obj, __zy_rt_class_value(o.rt)), xs, kw);
}

/// `Base.m(obj, args)` with `obj` of no fixed class (desugar's
/// `super("Base", obj).m(args)`): the function of class `C` (or of the
/// class of its MRO it inherits it from) run on `obj`, as Python's
/// `Base.m` is that function, whatever `obj`'s class overrides.
fn __zy_class_fn_call_try(comptime C: type, obj: ZyAny, name: []const u8, args: anytype, kw: ZyAny) __zy_RErr!ZyAny {
    var xs = ZyList(ZyAny).init();
    xs.append(obj);
    inline for (args) |a| xs.append(ZyAny.from(a));
    return __zy_class_fn_call_list_try(C, name, xs, kw);
}

/// The same with `*star` and `**dstar` (`Base.m(obj, *args, **kw)`).
fn __zy_class_fn_call_star_try(comptime C: type, obj: ZyAny, name: []const u8, pos: anytype, star: anytype, kwargs: ZyAny, dstar: anytype) __zy_RErr!ZyAny {
    var xs = ZyList(ZyAny).init();
    xs.append(obj);
    inline for (pos) |a| xs.append(ZyAny.from(a));
    if (comptime @TypeOf(star) != @TypeOf(null)) {
        for (ZyAny.from(star).iterSlice()) |v| xs.append(v);
    }
    var kw = kwargs;
    if (comptime @TypeOf(dstar) != @TypeOf(null)) {
        const dv = ZyAny.from(dstar).builtinValue();
        if (dv != .dict) return __zy_raise(__ZY_TYPE_ERROR, "argument after ** must be a mapping");
        for (dv.asDict().items.items) |e| if (e.used) kw.asDict().put(e.key, e.value);
    }
    return __zy_class_fn_call_list_try(C, name, xs, kw);
}

fn __zy_class_fn_call_list_try(comptime C: type, name: []const u8, xs: ZyList(ZyAny), kw: ZyAny) __zy_RErr!ZyAny {
    const vt = __zy_obj_vt(C);
    if (__zy_vt_lookup(vt, name)) |raw| {
        const cls: ZyAny = .{ .obj = __ZyObj.of(__zy_class_obj(C)) };
        const f = try __zy_rt_get(raw, ZyAny.fromNone(), cls);
        return __zy_call_obj_try(f, xs, kw);
    }
    if (!__zy_vt_has_ns_override(vt, name)) {
        for (vt.mro) |owner| {
            if (std.mem.eql(u8, owner, "object")) break;
            for (__zy_eval_meths) |m| if (std.mem.eql(u8, m.name, name) and std.mem.eql(u8, m.owner, owner)) {
                const mv = __zy_method_value(std.fmt.allocPrint(__zy_str_alloc(), "{s}.{s}", .{ owner, name }) catch @panic("MemoryError"), .method, if (comptime @hasDecl(C, "__zy_module")) C.__zy_module else "__main__", null);
                return __zy_call_obj_try(mv, xs, kw);
            };
        }
    }
    // `object.__init__(obj)`: nothing.
    if (std.mem.eql(u8, name, "__init__")) return ZyAny.fromNone();
    return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "type object '{s}' has no attribute '{s}'", .{ __zy_type_repr_name(vt.typename), name }) catch "AttributeError");
}

/// Whether `x` is an object of class object `c`, both possibly made at
/// run time (its MRO, by identity).
pub fn __zy_rt_isinstance(x: ZyAny, c: ZyAny) ?bool {
    if (comptime !__zy_has_rt_classes) return null;
    const o = __zy_rt_obj_of(x) orelse return null;
    for (o.rt.mro) |m| if (__zy_rt_same(m, c)) return true;
    // A class of the program it inherits (one class per name there).
    if (__zy_rt_of_class(c) == null) {
        const co: *__ZyClassObj = @ptrCast(@alignCast(c.obj.ptr));
        for (o.rt.mro_names) |n| if (std.mem.eql(u8, n, co.__name__)) return true;
    }
    return false;
}
/// Whether class object `a` made at run time is a subclass of `b`.
pub fn __zy_rt_issubclass(a: ZyAny, b: ZyAny) ?bool {
    if (comptime !__zy_has_rt_classes) return null;
    const r = __zy_rt_of_class(a) orelse return null;
    for (r.mro) |m| if (__zy_rt_same(m, b)) return true;
    if (__zy_rt_of_class(b) == null) {
        const co: *__ZyClassObj = @ptrCast(@alignCast(b.obj.ptr));
        for (r.mro_names) |n| if (std.mem.eql(u8, n, co.__name__)) return true;
    }
    return false;
}

/// `property(fget, fset, fdel, doc)` made when the program runs (desugar
/// `propertyCalls`; a `@property` of a class statement is its class's own):
/// a data descriptor, as Python's.
const __ZyProperty = struct {
    pub const __zy_pyname = "property";
    // (Its type's name, `isinstance(C.p, property)`.)
    pub const __zy_pytype = "property";
    pub const __zy_dyncall = __zy_property_call;
    pub const __zy_method_names = [_][]const u8{ "__get__", "__set__", "__delete__", "__set_name__", "getter", "setter", "deleter" };
    fget: ZyAny = .none,
    fset: ZyAny = .none,
    fdel: ZyAny = .none,
    __doc__: ZyAny = .none,
    /// The name it was given in a class (`__set_name__`), for its errors.
    __zy_name: ?[]const u8 = null,
};
/// A getter or setter of a property of a class of the program, for an
/// object of a class made at run time that inherits it: its version for a
/// receiver of any type, called (`__zy_native_property`).
const __ZyPropFn = struct {
    pub const __zy_pyname = "function";
    pub const __zy_function = true;
    pub const __zy_dyncall = __zy_prop_fn_call;
    __zy_get: ?*const fn (ZyAny) __zy_RErr!ZyAny = null,
    __zy_set: ?*const fn (ZyAny, ZyAny) __zy_RErr!void = null,
    /// The name of the `def` it is (the property's): `p.fget.__name__`.
    __zy_fname: []const u8 = "",
    pub fn __zy_getprop_try(self: *__ZyPropFn, name: []const u8) __zy_RErr!?ZyAny {
        if (std.mem.eql(u8, name, "__name__") or std.mem.eql(u8, name, "__qualname__")) return ZyAny.from(self.__zy_fname);
        if (std.mem.eql(u8, name, "__module__")) return ZyAny.from("__main__");
        return null;
    }
};
fn __zy_prop_fn_call(p: *anyopaque, name: []const u8, args: ZyAny, _: ZyAny) __zy_RErr!ZyAny {
    const f: *__ZyPropFn = @ptrCast(@alignCast(p));
    const xs = args.iterSlice();
    if (!std.mem.eql(u8, name, "__call__")) return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'function' object has no attribute '{s}'", .{name}) catch "AttributeError");
    if (f.__zy_get) |g| {
        if (xs.len != 1) return __zy_raise(__ZY_TYPE_ERROR, "the getter takes 1 positional argument");
        return g(xs[0]);
    }
    if (xs.len != 2) return __zy_raise(__ZY_TYPE_ERROR, "the setter takes 2 positional arguments");
    try f.__zy_set.?(xs[0], xs[1]);
    return ZyAny.fromNone();
}
/// The property `name` of a class of the program over its getter and
/// setter for a receiver of any type (codegen `__zy_classown`): one object
/// per property.
fn __zy_native_property(comptime name: []const u8, comptime get: *const fn (ZyAny) __zy_RErr!ZyAny, comptime set: ?*const fn (ZyAny, ZyAny) __zy_RErr!void) ZyAny {
    // (One per property: the struct names what makes it, or Zig would
    // share one among them all.)
    const S = struct {
        const key = .{ name, get, set };
        var made: ?ZyAny = null;
    };
    _ = S.key;
    if (S.made) |v| return v;
    const g = __zy_pool_create(__ZyPropFn);
    g.* = .{ .__zy_get = get, .__zy_fname = name };
    const p = __zy_pool_create(__ZyProperty);
    p.* = .{ .fget = .{ .obj = __ZyObj.of(g) }, .__zy_name = name };
    if (set) |sf| {
        const s = __zy_pool_create(__ZyPropFn);
        s.* = .{ .__zy_set = sf, .__zy_fname = name };
        p.fset = .{ .obj = __ZyObj.of(s) };
    }
    S.made = .{ .obj = __ZyObj.of(p) };
    return S.made.?;
}
fn __zy_property_fget(p: anytype) ZyAny { return __zy_prop_of(p).fget; }
fn __zy_property_fset(p: anytype) ZyAny { return __zy_prop_of(p).fset; }
fn __zy_property_fdel(p: anytype) ZyAny { return __zy_prop_of(p).fdel; }
fn __zy_property_doc(p: anytype) ZyAny { return __zy_prop_of(p).__doc__; }
fn __zy_prop_of(p: anytype) *__ZyProperty {
    if (comptime @TypeOf(p) == *__ZyProperty) return p;
    if (comptime @TypeOf(p) == __ZyProperty) return @constCast(&p);
    return @ptrCast(@alignCast(p));
}
fn __zy_sys___zy_property(fget: anytype, fset: anytype, fdel: anytype, doc: anytype) ZyAny {
    const p = __zy_pool_create(__ZyProperty);
    const g = ZyAny.from(fget);
    var d = ZyAny.from(doc);
    // (No doc given: the getter's.)
    if (d == .none and g != .none) d = __zy_getattr_opt(g, "__doc__") orelse ZyAny.fromNone();
    p.* = .{ .fget = g, .fset = ZyAny.from(fset), .fdel = ZyAny.from(fdel), .__doc__ = d };
    return .{ .obj = __ZyObj.of(p) };
}
fn __zy_property_call(p: *anyopaque, name: []const u8, args: ZyAny, kw: ZyAny) __zy_RErr!ZyAny {
    const pr: *__ZyProperty = @ptrCast(@alignCast(p));
    const xs = args.iterSlice();
    const eqs = std.mem.eql;
    const self: ZyAny = .{ .obj = __ZyObj.of(pr) };
    const owner = struct {
        fn f(obj: ZyAny) []const u8 {
            return __zy_type_repr_name(if (obj == .obj) obj.obj.vt.typename else __zy_dyn_typename(obj));
        }
    }.f;
    // (Its name: the one it was given in a class, else its getter's.)
    const what = pr.__zy_name orelse (if (pr.fget != .none) (if (__zy_getattr_opt(pr.fget, "__name__")) |n| (if (n == .str) n.str else "") else "") else "");
    if (eqs(u8, name, "__get__") and xs.len >= 1) {
        if (xs[0] == .none) return self;
        if (pr.fget == .none) return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "property '{s}' of '{s}' object has no getter", .{ what, owner(xs[0]) }) catch "AttributeError");
        return __zy_dyn_call_try(pr.fget, .{xs[0]});
    }
    if (eqs(u8, name, "__set__") and xs.len == 2) {
        if (pr.fset == .none) return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "property '{s}' of '{s}' object has no setter", .{ what, owner(xs[0]) }) catch "AttributeError");
        _ = try __zy_dyn_call_try(pr.fset, .{ xs[0], xs[1] });
        return ZyAny.fromNone();
    }
    if (eqs(u8, name, "__delete__") and xs.len == 1) {
        if (pr.fdel == .none) return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "property '{s}' of '{s}' object has no deleter", .{ what, owner(xs[0]) }) catch "AttributeError");
        _ = try __zy_dyn_call_try(pr.fdel, .{xs[0]});
        return ZyAny.fromNone();
    }
    if (eqs(u8, name, "__set_name__") and xs.len == 2) {
        if (xs[1] == .str) pr.__zy_name = xs[1].str;
        return ZyAny.fromNone();
    }
    // `p.getter(f)` / `.setter(f)` / `.deleter(f)`: a copy with that one.
    if ((eqs(u8, name, "getter") or eqs(u8, name, "setter") or eqs(u8, name, "deleter")) and xs.len == 1) {
        const n = __zy_pool_create(__ZyProperty);
        n.* = pr.*;
        if (eqs(u8, name, "getter")) n.fget = xs[0] else if (eqs(u8, name, "setter")) n.fset = xs[0] else n.fdel = xs[0];
        return .{ .obj = __ZyObj.of(n) };
    }
    // `p.fget(obj)`, `p.fset(obj, v)`, `p.fdel(obj)`: the function it holds, called.
    inline for (.{ "fget", "fset", "fdel" }) |fname| {
        if (eqs(u8, name, fname)) {
            const f = @field(pr.*, fname);
            if (f == .none) return __zy_raise(__ZY_TYPE_ERROR, "'NoneType' object is not callable");
            return __zy_call_obj_try(f, args.seq().*, kw);
        }
    }
    return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'property' object has no attribute '{s}'", .{name}) catch "AttributeError");
}
