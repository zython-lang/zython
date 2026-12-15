// ---- C-API de CPython (rt_capi.zig) ----
//
// Se pega en el programa generado solo si importa un módulo de extensión
// (`import ext` con un `ext*.so` al lado). El ejecutable exporta los
// símbolos `Py*` que usan las extensiones (se enlaza con `-rdynamic`), así
// que una extensión compilada para CPython se carga tal cual (`dlopen` y su
// `PyInit_<nombre>`).
//
// Cada `PyObject*` que ve la extensión es una caja nuestra con la cabecera
// de CPython (`ob_refcnt`, `ob_type`) y el valor dentro: enteros, floats y
// textos por valor (los textos copiados y terminados en cero: nada apunta
// al montón recogido), tuplas y listas como arrays de `PyObject*` (la API
// devuelve referencias prestadas estables) y dicts como pares. El recuento
// de referencias es de verdad: a cero, la caja se suelta. Los objetos
// estáticos (`None`, `True`, los tipos) son "inmortales" como en CPython 3.12+
// (`ob_refcnt` con el bit alto de los 32 bajos), así que las macros en línea
// de la API completa tampoco los tocan.
//
// Los tipos (`PyTypeObject`) tienen la disposición de CPython 3.14 hasta
// `tp_flags` (desplazamiento 168): las macros de la API completa que leen
// `tp_name` o `tp_flags` funcionan.

const __ZyPy = struct {
    const A = std.heap.c_allocator;
    const IMMORTAL: isize = 0xC0000000;

    pub const Obj = extern struct {
        refcnt: isize,
        typ: ?*Type,
    };

    /// `PyTypeObject` de CPython 3.14, campo a campo: los tipos estáticos de
    /// una extensión (API completa) tienen esta forma, y los que crea
    /// `PyType_FromSpec` también, para que sus macros lean donde deben.
    pub const Type = extern struct {
        refcnt: isize = IMMORTAL,
        typ: ?*Type = null,
        size: isize = 0,
        name: [*:0]const u8,
        basicsize: isize = @sizeOf(Box),
        itemsize: isize = 0,
        dealloc: ?*const fn (*Obj) callconv(.c) void = null,
        vectorcall_offset: isize = 0,
        getattr: ?*const anyopaque = null,
        setattr: ?*const anyopaque = null,
        as_async: ?*anyopaque = null,
        repr: ?*const fn (*Obj) callconv(.c) ?*Obj = null,
        as_number: ?*NumberMethods = null,
        as_sequence: ?*SequenceMethods = null,
        as_mapping: ?*MappingMethods = null,
        hash: ?*const fn (*Obj) callconv(.c) isize = null,
        call: ?*const fn (*Obj, *Obj, ?*Obj) callconv(.c) ?*Obj = null,
        str: ?*const fn (*Obj) callconv(.c) ?*Obj = null,
        getattro: ?*const fn (*Obj, *Obj) callconv(.c) ?*Obj = null,
        setattro: ?*const fn (*Obj, *Obj, ?*Obj) callconv(.c) c_int = null,
        as_buffer: ?*anyopaque = null,
        flags: c_ulong = 0,
        doc: ?[*:0]const u8 = null,
        traverse: ?*const anyopaque = null,
        clear: ?*const anyopaque = null,
        richcompare: ?*const fn (*Obj, *Obj, c_int) callconv(.c) ?*Obj = null,
        weaklistoffset: isize = 0,
        iter: ?*const fn (*Obj) callconv(.c) ?*Obj = null,
        iternext: ?*const fn (*Obj) callconv(.c) ?*Obj = null,
        methods: ?[*]MethodDef = null,
        members: ?[*]MemberDef = null,
        getset: ?[*]GetSetDef = null,
        base: ?*Type = null,
        dict: ?*Obj = null,
        descr_get: ?*const anyopaque = null,
        descr_set: ?*const anyopaque = null,
        dictoffset: isize = 0,
        init: ?*const fn (*Obj, *Obj, ?*Obj) callconv(.c) c_int = null,
        alloc: ?*const fn (*Type, isize) callconv(.c) ?*Obj = null,
        new: ?*const fn (*Type, *Obj, ?*Obj) callconv(.c) ?*Obj = null,
        free: ?*const fn (?*anyopaque) callconv(.c) void = null,
        is_gc: ?*const anyopaque = null,
        bases: ?*Obj = null,
        mro: ?*Obj = null,
        cache: ?*Obj = null,
        subclasses: ?*anyopaque = null,
        weaklist: ?*Obj = null,
        del: ?*const anyopaque = null,
        version_tag: c_uint = 0,
        finalize: ?*const anyopaque = null,
        vectorcall: ?*const anyopaque = null,
        watched: u8 = 0,
        versions_used: u16 = 0,
    };

    pub const NumberMethods = extern struct {
        add: ?*const Bin = null,
        subtract: ?*const Bin = null,
        multiply: ?*const Bin = null,
        remainder: ?*const Bin = null,
        divmod: ?*const Bin = null,
        power: ?*const anyopaque = null,
        negative: ?*const Un = null,
        positive: ?*const Un = null,
        absolute: ?*const Un = null,
        bool_: ?*const fn (*Obj) callconv(.c) c_int = null,
        invert: ?*const Un = null,
        lshift: ?*const Bin = null,
        rshift: ?*const Bin = null,
        and_: ?*const Bin = null,
        xor: ?*const Bin = null,
        or_: ?*const Bin = null,
        int: ?*const Un = null,
        reserved: ?*anyopaque = null,
        float: ?*const Un = null,
        inplace: [10]?*const anyopaque = @splat(null),
        floor_divide: ?*const Bin = null,
        true_divide: ?*const Bin = null,
        inplace_floor_divide: ?*const anyopaque = null,
        inplace_true_divide: ?*const anyopaque = null,
        index: ?*const Un = null,
        matrix_multiply: ?*const Bin = null,
        inplace_matrix_multiply: ?*const anyopaque = null,
    };
    pub const SequenceMethods = extern struct {
        length: ?*const fn (*Obj) callconv(.c) isize = null,
        concat: ?*const Bin = null,
        repeat: ?*const anyopaque = null,
        item: ?*const fn (*Obj, isize) callconv(.c) ?*Obj = null,
        was_slice: ?*anyopaque = null,
        ass_item: ?*const fn (*Obj, isize, ?*Obj) callconv(.c) c_int = null,
        was_ass_slice: ?*anyopaque = null,
        contains: ?*const fn (*Obj, *Obj) callconv(.c) c_int = null,
        inplace_concat: ?*const anyopaque = null,
        inplace_repeat: ?*const anyopaque = null,
    };
    pub const MappingMethods = extern struct {
        length: ?*const fn (*Obj) callconv(.c) isize = null,
        subscript: ?*const Bin = null,
        ass_subscript: ?*const fn (*Obj, *Obj, ?*Obj) callconv(.c) c_int = null,
    };
    const Bin = fn (*Obj, *Obj) callconv(.c) ?*Obj;
    const Un = fn (*Obj) callconv(.c) ?*Obj;

    pub const MemberDef = extern struct {
        name: ?[*:0]const u8,
        type: c_int,
        offset: isize,
        flags: c_int,
        doc: ?[*:0]const u8,
    };
    pub const GetSetDef = extern struct {
        name: ?[*:0]const u8,
        get: ?*const fn (*Obj, ?*anyopaque) callconv(.c) ?*Obj,
        set: ?*const fn (*Obj, ?*Obj, ?*anyopaque) callconv(.c) c_int,
        doc: ?[*:0]const u8,
        closure: ?*anyopaque,
    };
    pub const TypeSlot = extern struct { slot: c_int, pfunc: ?*anyopaque };
    pub const TypeSpec = extern struct {
        name: [*:0]const u8,
        basicsize: c_int,
        itemsize: c_int,
        flags: c_uint,
        slots: [*]TypeSlot,
    };

    pub const Kind = enum(u32) { none, boolean, int, big, float, str, bytes, tuple, list, dict, module, cfunc, typ, zyobj, moddef, iter, zymeth };

    pub const Box = extern struct {
        h: Obj,
        /// +16: `ma_used` de un dict (`PyDict_GET_SIZE` lo lee en línea); of
        /// an int or a bool, CPython's `lv_tag` (its sign and digit count).
        used: isize = 0,
        /// +24: an int's 30-bit digits as CPython 3.12+ lays them out, which
        /// an extension's inline code reads (`PyUnstable_Long_CompactValue`,
        /// `_PyLong_IsZero`): the first two (a bigger one is not compact).
        digit: [2]u32 = .{ 0, 0 },
        i: i64 = 0,
        f: f64 = 0,
        s: ?[*]u8 = null,
        n: usize = 0,
        items: ?*anyopaque = null,
        extra: ?*anyopaque = null,
        self_obj: ?*Obj = null,
        kind: Kind,
    };

    // Tuplas, listas, floats y bytes con la forma de CPython: las macros de
    // la API completa (`PyTuple_GET_ITEM`, `PyList_GET_ITEM`,
    // `PyFloat_AS_DOUBLE`, `PyBytes_AS_STRING`) leen su memoria directamente.
    pub const TupleObj = extern struct { h: Obj, size: isize, hash: isize };
    pub const ListObj = extern struct { h: Obj, size: isize, item: ?[*]*Obj, allocated: isize };
    pub const FloatObj = extern struct { h: Obj, fval: f64 };
    pub const BytesObj = extern struct { h: Obj, size: isize, shash: isize };
    /// `str` como en CPython 3.14 (`PyASCIIObject` / `PyCompactUnicodeObject`):
    /// `PyUnicode_GET_LENGTH`, `PyUnicode_KIND`, `PyUnicode_DATA` y
    /// `PyUnicode_READ` son macros que leen esta memoria. Solo ASCII: los
    /// caracteres van en +40 (y son también su UTF-8). Si no: en +56, con 1,
    /// 2 o 4 bytes por carácter, y `utf8` apunta a su UTF-8 (nuestra vista).
    pub const StrObj = extern struct { h: Obj, length: isize, hash: isize, state: u32, pad: u32 = 0 };
    pub const StrCompact = extern struct { a: StrObj, utf8_length: isize, utf8: ?[*]u8 };
    const ST_COMPACT: u32 = 1 << 5;
    const ST_ASCII: u32 = 1 << 6;
    fn strKind(o: *Obj) u32 {
        return (@as(*StrObj, @ptrCast(@alignCast(o))).state >> 2) & 7;
    }
    fn strIsAscii(o: *Obj) bool {
        return @as(*StrObj, @ptrCast(@alignCast(o))).state & ST_ASCII != 0;
    }
    /// Los caracteres (en su ancho: `strKind` bytes cada uno).
    fn strData(o: *Obj) [*]u8 {
        return @ptrFromInt(@intFromPtr(o) + @as(usize, if (strIsAscii(o)) @sizeOf(StrObj) else @sizeOf(StrCompact)));
    }
    /// Un `str` nuevo, con `n` caracteres y `maxchar` como el mayor (el
    /// `PyUnicode_New` de CPython). `extra` bytes más al final (para el UTF-8).
    fn newStrRaw(n: usize, maxchar: u32, extra: usize) *Obj {
        const ascii = maxchar < 128;
        const kind: u32 = if (maxchar < 256) 1 else if (maxchar < 65536) 2 else 4;
        const head: usize = if (ascii) @sizeOf(StrObj) else @sizeOf(StrCompact);
        const m = std.c.calloc(1, head + (n + 1) * kind + extra) orelse @panic("MemoryError");
        const so: *StrObj = @ptrCast(@alignCast(m));
        so.* = .{ .h = .{ .refcnt = 1, .typ = &t_str }, .length = @intCast(n), .hash = -1, .state = (kind << 2) | ST_COMPACT | (if (ascii) ST_ASCII else 0) };
        return &so.h;
    }
    fn newStrObj(bytes: []const u8) *Obj {
        // Caracteres y el mayor (bytes no UTF-8 válidos: uno por byte).
        var n: usize = 0;
        var maxc: u32 = 0;
        const valid = std.unicode.utf8ValidateSlice(bytes);
        if (valid) {
            var it = std.unicode.Utf8View.initUnchecked(bytes).iterator();
            while (it.nextCodepoint()) |c| {
                n += 1;
                maxc = @max(maxc, c);
            }
        } else {
            n = bytes.len;
            for (bytes) |c| maxc = @max(maxc, c);
        }
        if (maxc < 128) {
            const o = newStrRaw(n, maxc, 0);
            @memcpy(strData(o)[0..bytes.len], bytes);
            return o;
        }
        const o = newStrRaw(n, maxc, bytes.len + 1);
        const kind = strKind(o);
        const d = strData(o);
        var i: usize = 0;
        if (valid) {
            var it = std.unicode.Utf8View.initUnchecked(bytes).iterator();
            while (it.nextCodepoint()) |c| : (i += 1) strPut(d, kind, i, c);
        } else {
            for (bytes) |c| {
                strPut(d, kind, i, c);
                i += 1;
            }
        }
        const sc: *StrCompact = @ptrCast(@alignCast(o));
        const u8p = d + (n + 1) * kind;
        @memcpy(u8p[0..bytes.len], bytes);
        u8p[bytes.len] = 0;
        sc.utf8 = u8p;
        sc.utf8_length = @intCast(bytes.len);
        return o;
    }
    fn strFree(o: *Obj) void {
        if (!strIsAscii(o)) {
            const sc: *StrCompact = @ptrCast(@alignCast(o));
            if (sc.a.pad == 1) if (sc.utf8) |u| A.free(u[0..@as(usize, @intCast(sc.utf8_length)) + 1]);
        }
        std.c.free(o);
    }
    fn strPut(d: [*]u8, kind: u32, i: usize, c: u32) void {
        switch (kind) {
            1 => d[i] = @intCast(c),
            2 => @as([*]u16, @ptrCast(@alignCast(d)))[i] = @intCast(c),
            else => @as([*]u32, @ptrCast(@alignCast(d)))[i] = c,
        }
    }
    fn strGet(o: *Obj, i: usize) u32 {
        const d = strData(o);
        return switch (strKind(o)) {
            1 => d[i],
            2 => @as([*]const u16, @ptrCast(@alignCast(d)))[i],
            else => @as([*]const u32, @ptrCast(@alignCast(d)))[i],
        };
    }
    /// El UTF-8 de un `str` (lo arma la primera vez si lo escribió C con
    /// `PyUnicode_New`).
    fn strUtf8(o: *Obj) []const u8 {
        const so: *StrObj = @ptrCast(@alignCast(o));
        const n: usize = @intCast(so.length);
        if (strIsAscii(o)) return strData(o)[0..n];
        const sc: *StrCompact = @ptrCast(@alignCast(o));
        if (sc.utf8 == null) {
            var out: std.ArrayListUnmanaged(u8) = .empty;
            for (0..n) |i| {
                var buf: [4]u8 = undefined;
                const c = strGet(o, i);
                const k = std.unicode.utf8Encode(@intCast(@min(c, 0x10FFFF)), &buf) catch blk: {
                    // Un sustituto suelto: sus tres bytes tal cual (como `surrogatepass`).
                    buf[0] = @intCast(0xE0 | (c >> 12));
                    buf[1] = @intCast(0x80 | ((c >> 6) & 0x3F));
                    buf[2] = @intCast(0x80 | (c & 0x3F));
                    break :blk 3;
                };
                out.appendSlice(A, buf[0..k]) catch @panic("MemoryError");
            }
            out.append(A, 0) catch @panic("MemoryError");
            const own = out.toOwnedSlice(A) catch @panic("MemoryError");
            sc.utf8 = own.ptr;
            sc.utf8_length = @intCast(own.len - 1);
            // Aparte del bloque: se libera con el objeto (`strFree`).
            sc.a.pad = 1;
        }
        return sc.utf8.?[0..@intCast(sc.utf8_length)];
    }

    fn tupItems(o: *Obj) [*]*Obj {
        return @ptrFromInt(@intFromPtr(o) + @sizeOf(TupleObj));
    }
    fn bytesPtr(o: *Obj) [*]u8 {
        return @ptrFromInt(@intFromPtr(o) + @sizeOf(BytesObj));
    }
    /// Una tupla con `n` elementos (None) y sitio para `cap`. Mientras se
    /// construye, `ob_hash` guarda la capacidad (su hash lo calculamos
    /// nosotros, no se lee de ahí).
    fn newTupleCap(n: usize, cap0: usize) *Obj {
        const cap = @max(cap0, n);
        const m = std.c.calloc(1, @sizeOf(TupleObj) + cap * @sizeOf(*Obj)) orelse @panic("MemoryError");
        const t: *TupleObj = @ptrCast(@alignCast(m));
        t.* = .{ .h = .{ .refcnt = 1, .typ = &t_tuple }, .size = @intCast(n), .hash = @intCast(cap) };
        const it = tupItems(&t.h);
        for (0..n) |k| {
            incref(obj(&none_obj));
            it[k] = obj(&none_obj);
        }
        return &t.h;
    }
    fn newListN(n: usize) *Obj {
        const l = A.create(ListObj) catch @panic("MemoryError");
        l.* = .{ .h = .{ .refcnt = 1, .typ = &t_list }, .size = @intCast(n), .item = null, .allocated = @intCast(n) };
        if (n > 0) {
            const arr = A.alloc(*Obj, n) catch @panic("MemoryError");
            for (arr) |*x| {
                incref(obj(&none_obj));
                x.* = obj(&none_obj);
            }
            l.item = arr.ptr;
        }
        return &l.h;
    }
    /// Añadir (sin robar la referencia: la toma la secuencia).
    fn seqPush(o: *Obj, x: *Obj) void {
        if (o.typ == &t_tuple) {
            const t: *TupleObj = @ptrCast(@alignCast(o));
            if (t.size >= t.hash) @panic("SystemError: tuple built past its capacity");
            tupItems(o)[@intCast(t.size)] = x;
            t.size += 1;
            return;
        }
        const l: *ListObj = @ptrCast(@alignCast(o));
        if (l.size >= l.allocated) {
            const newcap: usize = @intCast(@max(4, l.allocated * 2));
            const old: []*Obj = if (l.item) |p| p[0..@intCast(l.allocated)] else &.{};
            const arr = A.realloc(old, newcap) catch @panic("MemoryError");
            l.item = arr.ptr;
            l.allocated = @intCast(newcap);
        }
        l.item.?[@intCast(l.size)] = x;
        l.size += 1;
    }
    /// Una tupla o una lista vista como secuencia (sus elementos y cómo
    /// añadir), como cuando eran un `ArrayList`.
    const SeqRef = struct {
        o: *Obj,
        items: []*Obj,
        pub fn append(sr: SeqRef, _: std.mem.Allocator, x: *Obj) error{OutOfMemory}!void {
            seqPush(sr.o, x);
        }
    };
    fn newFloatObj(v: f64) *Obj {
        const f = A.create(FloatObj) catch @panic("MemoryError");
        f.* = .{ .h = .{ .refcnt = 1, .typ = &t_float }, .fval = v };
        return &f.h;
    }
    fn floatVal(o: *Obj) f64 {
        return @as(*FloatObj, @ptrCast(@alignCast(o))).fval;
    }
    fn newBytes(b: []const u8) *Obj {
        const m = std.c.calloc(1, @sizeOf(BytesObj) + b.len + 1) orelse @panic("MemoryError");
        const o: *BytesObj = @ptrCast(@alignCast(m));
        o.* = .{ .h = .{ .refcnt = 1, .typ = &t_bytes }, .size = @intCast(b.len), .shash = -1 };
        @memcpy(bytesPtr(&o.h)[0..b.len], b);
        return &o.h;
    }
    /// De qué es un objeto nuestro (null: de la extensión, o un tipo).
    fn kindOf(o: *Obj) ?Kind {
        const t = o.typ orelse return null;
        if (t == &t_tuple) return .tuple;
        if (t == &t_list) return .list;
        if (t == &t_float) return .float;
        if (t == &t_bytes) return .bytes;
        if (t == &t_str) return .str;
        inline for (.{ &t_none, &t_notimpl, &t_bool, &t_int, &t_dict, &t_module, &t_cfunc, &t_zyobj, &t_iter, &t_zymeth }) |ot| {
            if (t == ot) return @as(*Box, @ptrCast(@alignCast(o))).kind;
        }
        return null;
    }

    const List = std.ArrayListUnmanaged(*Obj);
    const DictT = struct {
        keys: List = .empty,
        vals: List = .empty,
        /// La caja del dict, para mantener su `ma_used`.
        owner: ?*Box = null,
        fn sync(d: *DictT) void {
            if (d.owner) |b| b.used = @intCast(d.keys.items.len);
        }
    };
    /// Un módulo: sus atributos y su definición.
    const Mod = struct { name: []const u8, attrs: DictT = .{}, def: ?*ModuleDef = null, state: ?*anyopaque = null };

    pub const MethodDef = extern struct {
        name: ?[*:0]const u8,
        meth: ?*const anyopaque,
        flags: c_int,
        doc: ?[*:0]const u8,
    };
    pub const ModuleDefBase = extern struct {
        ob: Obj,
        m_init: ?*const anyopaque,
        m_index: isize,
        m_copy: ?*Obj,
    };
    pub const ModuleDef = extern struct {
        base: ModuleDefBase,
        name: [*:0]const u8,
        doc: ?[*:0]const u8,
        size: isize,
        methods: ?[*]MethodDef,
        slots: ?[*]SlotDef,
        traverse: ?*const anyopaque,
        clear: ?*const anyopaque,
        free: ?*const anyopaque,
    };
    pub const SlotDef = extern struct { slot: c_int, value: ?*anyopaque };

    const METH_VARARGS = 0x0001;
    const METH_KEYWORDS = 0x0002;
    const METH_NOARGS = 0x0004;
    const METH_O = 0x0008;
    const METH_FASTCALL = 0x0080;

    const F_LONG: c_ulong = 1 << 24;
    const F_LIST: c_ulong = 1 << 25;
    const F_TUPLE: c_ulong = 1 << 26;
    const F_BYTES: c_ulong = 1 << 27;
    const F_UNICODE: c_ulong = 1 << 28;
    const F_DICT: c_ulong = 1 << 29;
    const F_EXC: c_ulong = 1 << 30;
    const F_TYPE: c_ulong = 1 << 31;
    const F_BASETYPE: c_ulong = 1 << 10;
    const F_READY: c_ulong = 1 << 12;
    const F_HEAPTYPE: c_ulong = 1 << 9;
    const F_HAVE_GC: c_ulong = 1 << 14;
    const F_MANAGED_DICT: c_ulong = 1 << 4;
    const F_MANAGED_WEAKREF: c_ulong = 1 << 3;
    /// Lo que CPython pone delante de un objeto: la cabecera del recolector
    /// (16 bytes) si el tipo la tiene, y 16 más con dict/weakref gestionados.
    fn preHeader(t: *const Type) usize {
        var n: usize = 0;
        if (t.flags & F_HAVE_GC != 0) n += 16;
        if (t.flags & (F_MANAGED_DICT | F_MANAGED_WEAKREF) != 0) n += 16;
        return n;
    }
    /// Recolector de mentira: la lista de la generación 0 que las funciones
    /// en línea (`_PyObject_GC_TRACK`/`UNTRACK`) enlazan y desenlazan. Nadie
    /// la recorre; solo tiene que estar bien formada.
    var fake_gen0: [2]usize = .{ 0, 0 };
    var fake_interp = [_]usize{0} ** 1280;
    fn fakeInit() void {
        if (fake_gen0[0] != 0) return;
        fake_gen0 = .{ @intFromPtr(&fake_gen0), @intFromPtr(&fake_gen0) };
        fake_interp[0x1df0 / 8] = @intFromPtr(&fake_gen0);
        fake_tstate[2] = @intFromPtr(&fake_interp);
    }
    const GcHead = extern struct { next: usize, prev: usize };
    fn gcOf(o: *Obj) *GcHead {
        return @ptrFromInt(@intFromPtr(o) - 16);
    }
    fn gcTrack(o: *Obj) void {
        fakeInit();
        const g = gcOf(o);
        if (g.next != 0) return;
        const head: *GcHead = @ptrCast(&fake_gen0);
        const last: *GcHead = @ptrFromInt(head.prev & ~@as(usize, 3));
        last.next = (last.next & 3) | @intFromPtr(g);
        g.prev = (g.prev & 3) | @intFromPtr(last);
        g.next = @intFromPtr(head);
        head.prev = @intFromPtr(g);
    }
    fn gcUntrack(o: *Obj) void {
        const g = gcOf(o);
        if (g.next == 0) return;
        const prev: *GcHead = @ptrFromInt(g.prev & ~@as(usize, 3));
        const next: *GcHead = @ptrFromInt(g.next & ~@as(usize, 3));
        prev.next = (prev.next & 3) | @intFromPtr(next);
        next.prev = (next.prev & 3) | @intFromPtr(prev);
        g.next = 0;
        g.prev &= 3;
    }

    // ── tipos ──────────────────────────────────────────────────────────
    // Todos los objetos-tipo tienen por tipo `type` (`PyType_Type`).
    var t_type: Type = .{ .typ = &t_type, .name = "type", .flags = F_TYPE };
    var t_object = Type{ .typ = &t_type, .name = "object", .flags = F_BASETYPE | F_READY };
    var t_none = Type{ .typ = &t_type, .name = "NoneType" };
    var t_bool = Type{ .typ = &t_type, .name = "bool", .flags = F_LONG };
    var t_int = Type{ .typ = &t_type, .name = "int", .flags = F_LONG | F_BASETYPE };
    var t_float = Type{ .typ = &t_type, .name = "float", .flags = F_BASETYPE };
    var t_str = Type{ .typ = &t_type, .name = "str", .flags = F_UNICODE | F_BASETYPE };
    var t_bytes = Type{ .typ = &t_type, .name = "bytes", .flags = F_BYTES | F_BASETYPE };
    var t_tuple = Type{ .typ = &t_type, .name = "tuple", .flags = F_TUPLE | F_BASETYPE };
    var t_list = Type{ .typ = &t_type, .name = "list", .flags = F_LIST | F_BASETYPE };
    var t_dict = Type{ .typ = &t_type, .name = "dict", .flags = F_DICT | F_BASETYPE };
    var t_module = Type{ .typ = &t_type, .name = "module" };
    var t_cfunc = Type{ .typ = &t_type, .name = "builtin_function_or_method" };
    var t_zyobj = Type{ .typ = &t_type, .name = "object" };
    var t_moddef = Type{ .typ = &t_type, .name = "moduledef" };
    var t_iter = Type{ .typ = &t_type, .name = "iterator" };
    /// Un método de un objeto de Zython (`obj.write`), ligado: al llamarlo va
    /// por el `call` de la tabla del objeto.
    var t_zymeth = Type{ .typ = &t_type, .name = "method" };
    var t_bytearray = Type{ .typ = &t_type, .name = "bytearray", .flags = F_BASETYPE };
    var bytearray_empty = [_]u8{0};
    /// `slice` y cápsulas: objetos con la forma de CPython (no son cajas).
    pub const SliceObj = extern struct { h: Obj, start: *Obj, stop: *Obj, step: *Obj };
    fn sliceDealloc(o: *Obj) callconv(.c) void {
        const sl: *SliceObj = @ptrCast(@alignCast(o));
        decref(sl.start);
        decref(sl.stop);
        decref(sl.step);
        std.c.free(o);
    }
    var t_slice = Type{ .typ = &t_type, .name = "slice", .basicsize = @sizeOf(SliceObj), .dealloc = sliceDealloc };
    pub const CapsuleObj = extern struct { h: Obj, pointer: ?*anyopaque, name: ?[*:0]const u8, context: ?*anyopaque, destructor: ?*const fn (*Obj) callconv(.c) void };
    fn capsuleDealloc(o: *Obj) callconv(.c) void {
        const c: *CapsuleObj = @ptrCast(@alignCast(o));
        if (c.destructor) |d| d(o);
        std.c.free(o);
    }
    var t_capsule = Type{ .typ = &t_type, .name = "PyCapsule", .basicsize = @sizeOf(CapsuleObj), .dealloc = capsuleDealloc };
    /// Un estado de hilo de mentira: algunas funciones en línea de CPython
    /// leen campos suyos (límites de pila); en cero no cortan nada.
    var fake_tstate = [_]usize{0} ** 2048;
    const ctype_lower: [256]u8 = blk: {
        var t: [256]u8 = undefined;
        for (0..256) |c| t[c] = if (c >= 'A' and c <= 'Z') c + 32 else c;
        break :blk t;
    };
    const ctype_upper: [256]u8 = blk: {
        var t: [256]u8 = undefined;
        for (0..256) |c| t[c] = if (c >= 'a' and c <= 'z') c - 32 else c;
        break :blk t;
    };
    /// `_PyLong_DigitValue`: el valor de cada carácter como dígito (37 si no lo es).
    const digit_value: [256]u8 = blk: {
        var t = [_]u8{37} ** 256;
        for ('0'..'9' + 1) |c| t[c] = c - '0';
        for ('a'..'z' + 1) |c| t[c] = c - 'a' + 10;
        for ('A'..'Z' + 1) |c| t[c] = c - 'A' + 10;
        break :blk t;
    };
    /// `_Py_ctype_table`: LOWER 1, UPPER 2, DIGIT 4, SPACE 8, XDIGIT 16.
    const ctype_table: [256]u32 = blk: {
        var t = [_]u32{0} ** 256;
        for (0..256) |c| {
            var f: u32 = 0;
            if (c >= 'a' and c <= 'z') f |= 1;
            if (c >= 'A' and c <= 'Z') f |= 2;
            if (c >= '0' and c <= '9') f |= 4 | 16;
            if ((c >= 'a' and c <= 'f') or (c >= 'A' and c <= 'F')) f |= 16;
            if (c == ' ' or (c >= 0x09 and c <= 0x0d)) f |= 8;
            t[c] = f;
        }
        break :blk t;
    };

    var none_obj = Box{ .h = .{ .refcnt = IMMORTAL, .typ = &t_none }, .kind = .none };
    var t_notimpl = Type{ .typ = &t_type, .name = "NotImplementedType" };
    /// `NotImplemented`: lo que devuelve un `nb_*`/`tp_richcompare` que no
    /// sabe con ese operando.
    var notimpl_obj = Box{ .h = .{ .refcnt = IMMORTAL, .typ = &t_notimpl }, .kind = .none };
    var true_obj = Box{ .h = .{ .refcnt = IMMORTAL, .typ = &t_bool }, .kind = .boolean, .i = 1, .used = 1 << 3, .digit = .{ 1, 0 } };
    var false_obj = Box{ .h = .{ .refcnt = IMMORTAL, .typ = &t_bool }, .kind = .boolean, .i = 0, .used = 1 };

    fn typeOfKind(k: Kind) *Type {
        return switch (k) {
            .none => &t_none,
            .boolean => &t_bool,
            .int, .big => &t_int,
            .float => &t_float,
            .str => &t_str,
            .bytes => &t_bytes,
            .tuple => &t_tuple,
            .list => &t_list,
            .dict => &t_dict,
            .module => &t_module,
            .cfunc => &t_cfunc,
            .typ => &t_type,
            .zyobj => &t_zyobj,
            .moddef => &t_moddef,
            .iter => &t_iter,
            .zymeth => &t_zymeth,
        };
    }

    /// ¿Es `o` una de nuestras cajas (y no un objeto de la extensión, ni un
    /// objeto-tipo)? Por la dirección de su tipo: los campos de un tipo
    /// ajeno acaban donde acaba el de CPython.
    fn isBox(o: *Obj) bool {
        return kindOf(o) != null;
    }
    fn isType(o: *Obj) bool {
        return o.typ == &t_type;
    }

    // ── excepciones ────────────────────────────────────────────────────
    const ExcDef = struct { name: [*:0]const u8, id: u32 };
    const exc_defs = [_]ExcDef{
        .{ .name = "BaseException", .id = __ZY_BASE_EXCEPTION },
        .{ .name = "Exception", .id = __ZY_EXCEPTION },
        .{ .name = "ValueError", .id = __ZY_VALUE_ERROR },
        .{ .name = "TypeError", .id = __ZY_TYPE_ERROR },
        .{ .name = "KeyError", .id = __ZY_KEY_ERROR },
        .{ .name = "IndexError", .id = __ZY_INDEX_ERROR },
        .{ .name = "ZeroDivisionError", .id = __ZY_ZERO_DIVISION_ERROR },
        .{ .name = "RuntimeError", .id = __ZY_RUNTIME_ERROR },
        .{ .name = "StopIteration", .id = __ZY_STOP_ITERATION },
        .{ .name = "AssertionError", .id = __ZY_ASSERTION_ERROR },
        .{ .name = "AttributeError", .id = __ZY_ATTRIBUTE_ERROR },
        .{ .name = "NameError", .id = __ZY_NAME_ERROR },
        .{ .name = "NotImplementedError", .id = __ZY_NOT_IMPLEMENTED_ERROR },
        .{ .name = "OverflowError", .id = __ZY_OVERFLOW_ERROR },
        .{ .name = "ArithmeticError", .id = __ZY_ARITHMETIC_ERROR },
        .{ .name = "LookupError", .id = __ZY_LOOKUP_ERROR },
        .{ .name = "OSError", .id = __ZY_OS_ERROR },
        .{ .name = "FileNotFoundError", .id = __ZY_FILE_NOT_FOUND_ERROR },
        .{ .name = "MemoryError", .id = __ZY_MEMORY_ERROR },
        .{ .name = "UnicodeError", .id = __ZY_UNICODE_ERROR },
        .{ .name = "BufferError", .id = __ZY_BUFFER_ERROR },
        .{ .name = "SystemError", .id = __ZY_SYSTEM_ERROR },
        .{ .name = "EOFError", .id = __ZY_EOF_ERROR },
        .{ .name = "PermissionError", .id = __ZY_PERMISSION_ERROR },
        .{ .name = "TimeoutError", .id = __ZY_TIMEOUT_ERROR },
        .{ .name = "KeyboardInterrupt", .id = __ZY_KEYBOARD_INTERRUPT },
        .{ .name = "ConnectionError", .id = __ZY_CONNECTION_ERROR },
        .{ .name = "ConnectionRefusedError", .id = __ZY_CONNECTION_REFUSED_ERROR },
        .{ .name = "IsADirectoryError", .id = __ZY_IS_A_DIRECTORY_ERROR },
        .{ .name = "BrokenPipeError", .id = __ZY_BROKEN_PIPE_ERROR },
        .{ .name = "UnicodeDecodeError", .id = __ZY_UNICODE_DECODE_ERROR },
        .{ .name = "UnicodeEncodeError", .id = __ZY_UNICODE_ENCODE_ERROR },
        .{ .name = "RecursionError", .id = __ZY_RECURSION_ERROR },
        .{ .name = "ImportError", .id = __ZY_IMPORT_ERROR },
        .{ .name = "FileExistsError", .id = __ZY_FILE_EXISTS_ERROR },
        .{ .name = "BlockingIOError", .id = __ZY_BLOCKING_IO_ERROR },
        .{ .name = "InterruptedError", .id = __ZY_INTERRUPTED_ERROR },
        .{ .name = "NotADirectoryError", .id = __ZY_NOT_A_DIRECTORY_ERROR },
        .{ .name = "ChildProcessError", .id = __ZY_CHILD_PROCESS_ERROR },
        .{ .name = "ProcessLookupError", .id = __ZY_PROCESS_LOOKUP_ERROR },
        .{ .name = "StopAsyncIteration", .id = __ZY_STOP_ASYNC_ITERATION },
        .{ .name = "UnicodeTranslateError", .id = __ZY_UNICODE_TRANSLATE_ERROR },
        .{ .name = "ModuleNotFoundError", .id = __ZY_MODULE_NOT_FOUND_ERROR },
        .{ .name = "Warning", .id = __ZY_WARNING },
        .{ .name = "UserWarning", .id = __ZY_USER_WARNING },
        .{ .name = "DeprecationWarning", .id = __ZY_DEPRECATION_WARNING },
        .{ .name = "RuntimeWarning", .id = __ZY_RUNTIME_WARNING },
        .{ .name = "ResourceWarning", .id = __ZY_RESOURCE_WARNING },
        .{ .name = "FutureWarning", .id = __ZY_FUTURE_WARNING },
        .{ .name = "PendingDeprecationWarning", .id = __ZY_PENDING_DEPRECATION_WARNING },
        .{ .name = "SyntaxWarning", .id = __ZY_SYNTAX_WARNING },
        .{ .name = "ImportWarning", .id = __ZY_IMPORT_WARNING },
        .{ .name = "UnicodeWarning", .id = __ZY_UNICODE_WARNING },
        .{ .name = "BytesWarning", .id = __ZY_BYTES_WARNING },
        .{ .name = "EncodingWarning", .id = __ZY_ENCODING_WARNING },
    };
    var exc_types: [exc_defs.len]Type = blk: {
        var ts: [exc_defs.len]Type = undefined;
        for (exc_defs, 0..) |d, k| ts[k] = .{ .typ = &t_type, .name = d.name, .flags = F_EXC | F_TYPE | F_BASETYPE };
        break :blk ts;
    };
    /// Los tipos de excepción creados por la extensión (`PyErr_NewException`)
    /// y su id de Zython (el de su base).
    const UserExc = struct { t: *Type, id: u32 };
    var user_exc: std.ArrayListUnmanaged(UserExc) = .empty;

    /// El id de Zython de un tipo de excepción (0 si no lo es).
    fn excIdOf(t: *Type) u32 {
        for (&exc_types, exc_defs) |*et, d| if (et == t) return d.id;
        for (user_exc.items) |u| if (u.t == t) return u.id;
        return 0;
    }
    /// El tipo de excepción de nombre `name` (resuelto al compilar).
    fn excNamed(comptime name: []const u8) *Type {
        const k = comptime blk: {
            for (exc_defs, 0..) |d, i| if (std.mem.eql(u8, std.mem.span(d.name), name)) break :blk i;
            @compileError("unknown exception: " ++ name);
        };
        return &exc_types[k];
    }
    fn excTypeFor(id: u32) *Type {
        for (&exc_types, exc_defs) |*t, d| if (d.id == id) return t;
        return &exc_types[1];
    }

    /// El error pendiente (el `PyErr_*` de la extensión).
    var err_type: ?*Type = null;
    var err_msg: ?*Obj = null;
    /// `PyOS_InputHook`: what an interactive loop would call while it waits
    /// for input (Tk sets it; a compiled program has no such loop).
    var os_input_hook: ?*const fn () callconv(.c) c_int = null;

    // ── cajas ──────────────────────────────────────────────────────────
    fn box(k: Kind) *Box {
        const b = A.create(Box) catch @panic("MemoryError");
        b.* = .{ .h = .{ .refcnt = 1, .typ = typeOfKind(k) }, .kind = k };
        return b;
    }
    fn obj(b: *Box) *Obj {
        return @ptrCast(b);
    }
    fn bx(o: *Obj) *Box {
        return @ptrCast(@alignCast(o));
    }

    fn incref(o: ?*Obj) void {
        const p = o orelse return;
        if (@as(i32, @truncate(p.refcnt)) < 0) return; // inmortal
        p.refcnt += 1;
    }
    fn decref(o: ?*Obj) void {
        const p = o orelse return;
        if (@as(i32, @truncate(p.refcnt)) < 0) return;
        p.refcnt -= 1;
        if (p.refcnt <= 0) dealloc(p);
    }
    fn dealloc(o: *Obj) void {
        const t = o.typ orelse return;
        if (isType(o)) return;
        // Un objeto de la extensión: su propio destructor.
        if (!isBox(o)) {
            if (t.dealloc) |d| d(o) else if (t.free) |f| f(o) else __zy_capi_exports.PyObject_GC_Del(o);
            return;
        }
        switch (kindOf(o).?) {
            .tuple => {
                for (seqOf(o).?.items) |x| decref(x);
                std.c.free(o);
                return;
            },
            .list => {
                const l: *ListObj = @ptrCast(@alignCast(o));
                for (seqOf(o).?.items) |x| decref(x);
                if (l.item) |p| A.free(p[0..@intCast(l.allocated)]);
                A.destroy(l);
                return;
            },
            .float => {
                A.destroy(@as(*FloatObj, @ptrCast(@alignCast(o))));
                return;
            },
            .bytes => {
                std.c.free(o);
                return;
            },
            .str => {
                strFree(o);
                return;
            },
            else => {},
        }
        const b = bx(o);
        switch (b.kind) {
            .big => if (b.s) |p| A.free(p[0 .. b.n + 1]),
            .dict => if (b.items) |p| {
                const d: *DictT = @ptrCast(@alignCast(p));
                for (d.keys.items) |x| decref(x);
                for (d.vals.items) |x| decref(x);
                d.keys.deinit(A);
                d.vals.deinit(A);
                A.destroy(d);
            },
            .zyobj, .zymeth => {
                if (b.extra) |p| {
                    const v: *ZyAny = @ptrCast(@alignCast(p));
                    __zy_capi_unroot(v);
                    A.destroy(v);
                }
                if (b.kind == .zymeth) if (b.s) |sp| A.free(sp[0 .. b.n + 1]);
            },
            .cfunc => decref(b.self_obj),
            .iter => decref(@as(?*Obj, @ptrCast(@alignCast(b.extra)))),
            else => {},
        }
        A.destroy(b);
    }

    fn newInt(v: i64) *Obj {
        const b = box(.int);
        b.i = v;
        setLongTag(b, v);
        return obj(b);
    }
    /// CPython's `lv_tag` and digits of `v`: sign 0 positive, 1 zero, 2
    /// negative; the count of 30-bit digits above the 3 sign bits.
    fn setLongTag(b: *Box, v: i64) void {
        const mag: u64 = @abs(v);
        const sign: isize = if (v == 0) 1 else if (v < 0) 2 else 0;
        const nd: isize = if (mag == 0) 0 else if (mag < (1 << 30)) 1 else if (mag < (1 << 60)) 2 else 3;
        b.used = (nd << 3) | sign;
        b.digit = .{ @intCast(mag & ((1 << 30) - 1)), @intCast((mag >> 30) & ((1 << 30) - 1)) };
    }
    /// `o` como tupla (roba la referencia): una lista se copia.
    /// Los argumentos de `PyObject_CallFunction("fmt", ...)`: una tupla se
    /// reparte; cualquier otro valor (una lista también) es el único.
    fn argsTuple(o: *Obj) *Obj {
        if (o.typ == &t_tuple) return o;
        const t = newTupleCap(0, 1);
        seqPush(t, o);
        return t;
    }
    fn asTuple(o: *Obj) *Obj {
        if (o.typ == &t_tuple) return o;
        const items = if (seqOf(o)) |sr| sr.items else &[_]*Obj{};
        const t = newTupleCap(0, items.len);
        for (items) |x| {
            incref(x);
            seqPush(t, x);
        }
        decref(o);
        return t;
    }
    fn newFloat(v: f64) *Obj {
        return newFloatObj(v);
    }
    fn newStrKind(k: Kind, bytes: []const u8) *Obj {
        if (k == .bytes) return newBytes(bytes);
        if (k == .str) return newStrObj(bytes);
        const b = box(k);
        const m = A.alloc(u8, bytes.len + 1) catch @panic("MemoryError");
        @memcpy(m[0..bytes.len], bytes);
        m[bytes.len] = 0;
        b.s = m.ptr;
        b.n = bytes.len;
        // An int past i64: not compact, of its sign (`lv_tag`).
        if (k == .big) b.used = (3 << 3) | @as(isize, if (bytes.len > 0 and bytes[0] == '-') 2 else 0);
        return obj(b);
    }
    fn newStr(bytes: []const u8) *Obj {
        return newStrKind(.str, bytes);
    }
    /// Una tupla (con sitio para 16 más mientras se construye) o una lista.
    fn newSeq(k: Kind, n: usize) *Obj {
        return if (k == .tuple) newTupleCap(n, n + 16) else newListN(n);
    }
    fn seqOf(o: *Obj) ?SeqRef {
        if (o.typ == &t_tuple) {
            const t: *TupleObj = @ptrCast(@alignCast(o));
            return .{ .o = o, .items = tupItems(o)[0..@intCast(t.size)] };
        }
        if (o.typ == &t_list) {
            const l: *ListObj = @ptrCast(@alignCast(o));
            return .{ .o = o, .items = if (l.item) |p| p[0..@intCast(l.size)] else &.{} };
        }
        return null;
    }
    fn newDict() *Obj {
        const b = box(.dict);
        const d = A.create(DictT) catch @panic("MemoryError");
        d.* = .{ .owner = b };
        b.items = d;
        return obj(b);
    }
    fn dictOf(o: *Obj) ?*DictT {
        if (o.typ != &t_dict) return null;
        return @ptrCast(@alignCast(bx(o).items.?));
    }
    fn strOf(o: *Obj) ?[]const u8 {
        const k = kindOf(o) orelse return null;
        if (k == .bytes) return bytesPtr(o)[0..@intCast(@as(*BytesObj, @ptrCast(@alignCast(o))).size)];
        if (k != .str) return null;
        return strUtf8(o);
    }

    /// Igualdad de claves (para los dicts): por valor, como Python.
    fn keyEq(a: *Obj, b: *Obj) bool {
        if (a == b) return true;
        return __zy_deep_eq(toZy(a), toZy(b));
    }
    fn dictFind(d: *DictT, k: *Obj) ?usize {
        for (d.keys.items, 0..) |x, i| if (keyEq(x, k)) return i;
        return null;
    }
    fn dictSet(d: *DictT, k: *Obj, v: *Obj) void {
        incref(v);
        if (dictFind(d, k)) |i| {
            decref(d.vals.items[i]);
            d.vals.items[i] = v;
            return;
        }
        incref(k);
        d.keys.append(A, k) catch @panic("MemoryError");
        defer d.sync();
        d.vals.append(A, v) catch @panic("MemoryError");
    }

    // ── Zython ↔ PyObject ─────────────────────────────────────────────
    /// Un valor de Zython como `PyObject*` (referencia nueva).
    fn fromZy(v0: ZyAny) *Obj {
        // (A typed container by reference: its items.)
        const v = v0.unview();
        switch (v) {
            .none => {
                incref(obj(&none_obj));
                return obj(&none_obj);
            },
            .boolean => |x| {
                const o = obj(if (x) &true_obj else &false_obj);
                incref(o);
                return o;
            },
            .int => |x| {
                if (!x.isBig()) return newInt(x.small());
                const txt = __zy_str(x);
                return newStrKind(.big, txt);
            },
            .float => |x| return newFloat(x),
            .str => |x| return newStr(x),
            .list, .tuple => {
                const src = v.seq().items.items;
                const o = if (v == .tuple) newTupleCap(0, src.len) else newListN(0);
                for (src) |e| seqPush(o, fromZy(e));
                if (v == .list) noteSync(v, o);
                return o;
            },
            .dict => {
                const o = newDict();
                noteSync(v, o);
                const d = dictOf(o).?;
                for (v.asDict().items.items) |e| {
                    if (!e.used) continue;
                    const k = fromZy(e.key);
                    const val = fromZy(e.value);
                    dictSet(d, k, val);
                    decref(k);
                    decref(val);
                }
                return o;
            },
            else => {
                // Un objeto de la extensión que volvió: el mismo.
                if (__zy_pyref_obj(v)) |o| {
                    incref(o);
                    return o;
                }
                // `bytes` de Zython: un objeto del runtime.
                if (v == .obj and v.obj.vt == __zy_obj_vt(ZyBytes)) {
                    const zb: *ZyBytes = @ptrCast(@alignCast(v.obj.ptr));
                    return newBytes(zb.data);
                }
                // Un objeto de Zython (una instancia, un conjunto): opaco
                // para la extensión, pero vuelve tal cual.
                const b = box(.zyobj);
                const p = A.create(ZyAny) catch @panic("MemoryError");
                p.* = v;
                __zy_capi_root(p);
                b.extra = p;
                return obj(b);
            },
        }
    }

    /// Un `PyObject*` como valor de Zython (una copia: la caja sigue siendo
    /// de quien la tenga).
    fn toZy(o: *Obj) ZyAny {
        if (o.typ == null) return ZyAny.fromNone();
        // Un objeto de la extensión (o un tipo suyo): una referencia.
        if (!isBox(o)) return __zy_pyref(o);
        const kd = kindOf(o).?;
        switch (kd) {
            .float => return ZyAny.from(floatVal(o)),
            .bytes => return ZyAny.from(ZyBytes{ .data = __zy_str_dupe(strOf(o).?) }),
            .str => return ZyAny.from(__zy_str_dupe(strOf(o).?)),
            .tuple, .list => {
                var xs = ZyList(ZyAny).init();
                for (seqOf(o).?.items) |e| xs.append(toZy(e));
                if (kd == .tuple) return ZyAny{ .tuple = __zy_box_handle(xs) };
                return ZyAny.from(xs);
            },
            else => {},
        }
        const b = bx(o);
        return switch (b.kind) {
            .none => ZyAny.fromNone(),
            .boolean => ZyAny.from(b.i != 0),
            .int => ZyAny.from(ZyInt.fromI64(b.i)),
            .big => ZyAny.from((__zy_parse_int(b.s.?[0..b.n], 10) orelse ZyInt.fromI64(0))),
            .dict => blk: {
                var d = ZyDict(ZyAny, ZyAny).init();
                const dd = dictOf(o).?;
                for (dd.keys.items, dd.vals.items) |k, v| d.put(toZy(k), toZy(v));
                break :blk ZyAny.from(d);
            },
            .zyobj => @as(*ZyAny, @ptrCast(@alignCast(b.extra.?))).*,
            // A module, a built-in function or a method of the extension
            // (`_flatten = _tkinter._flatten`): a reference to it, which
            // calls and attribute reads go through.
            .module, .cfunc, .zymeth => __zy_pyref(o),
            else => ZyAny.fromNone(),
        };
    }

    // ── listas y dicts que la extensión puede cambiar en el sitio ─────
    // Pasar una lista de Zython a C la copia; si la extensión la cambia
    // (`heappush(xs, x)`, `insort`), al volver se vuelca en la de Zython, que
    // es lo que se ve en CPython (allí es el mismo objeto).
    const Sync = struct { zy: ZyAny, py: *Obj };
    var syncs: std.ArrayListUnmanaged(Sync) = .empty;
    var sync_depth: u32 = 0;
    fn noteSync(v: ZyAny, o: *Obj) void {
        if (sync_depth == 0) return;
        incref(o);
        syncs.append(A, .{ .zy = v, .py = o }) catch {};
    }
    fn syncBegin() usize {
        sync_depth += 1;
        return syncs.items.len;
    }
    fn syncEnd(mark: usize) void {
        sync_depth -= 1;
        for (syncs.items[mark..]) |sy| {
            if (sy.zy == .list) {
                const l = sy.zy.asList();
                l.items.clearRetainingCapacity();
                for (seqOf(sy.py).?.items) |e| l.append(toZy(e));
            } else if (sy.zy == .dict) {
                const d = sy.zy.asDict();
                const dd = dictOf(sy.py).?;
                d.clear();
                for (dd.keys.items, dd.vals.items) |k, v| d.put(toZy(k), toZy(v));
            }
            decref(sy.py);
        }
        syncs.shrinkRetainingCapacity(mark);
    }

    // ── errores ────────────────────────────────────────────────────────
    fn setErr(t: *Type, msg: []const u8) void {
        clearErr();
        err_type = t;
        err_msg = newStr(msg);
    }
    fn clearErr() void {
        err_type = null;
        if (err_msg) |m| decref(m);
        err_msg = null;
    }
    /// El error de la extensión como excepción de Zython.
    fn raisePending() __zy_RErr {
        const t = err_type orelse return __zy_raise(__ZY_SYSTEM_ERROR_ID(), "error return without exception set");
        const msg: []const u8 = if (err_msg) |m| (strOf(m) orelse __zy_str(toZy(m))) else "";
        const eid = excIdOf(t);
        const id = if (eid != 0) eid else __ZY_EXCEPTION;
        const owned = __zy_str_dupe(msg);
        clearErr();
        return __zy_raise(id, owned);
    }
    fn __ZY_SYSTEM_ERROR_ID() u32 {
        return __ZY_RUNTIME_ERROR;
    }

    // ── módulos y llamadas ─────────────────────────────────────────────
    const Loaded = struct { path: []const u8, mod: *Obj };
    var loaded: std.ArrayListUnmanaged(Loaded) = .empty;

    const dl = struct {
        extern "c" fn dlopen(path: [*:0]const u8, mode: c_int) ?*anyopaque;
        extern "c" fn dlsym(h: ?*anyopaque, name: [*:0]const u8) ?*anyopaque;
        extern "c" fn dlerror() ?[*:0]const u8;
    };

    fn modName(path: []const u8) []const u8 {
        const base = path[if (std.mem.lastIndexOfAny(u8, path, "/\\")) |i| i + 1 else 0..];
        return base[0 .. std.mem.indexOfScalar(u8, base, '.') orelse base.len];
    }

    fn load(path: []const u8) __zy_RErr!*Obj {
        for (loaded.items) |l| if (std.mem.eql(u8, l.path, path)) return l.mod;
        __zy_capi_slots.fill();
        fakeInit();
        const name = modName(path);
        // La ruta del programa al compilar; si no está, junto al ejecutable
        // o en el directorio actual.
        var tries: [3][]const u8 = .{ path, "", "" };
        const base = path[if (std.mem.lastIndexOfAny(u8, path, "/\\")) |i| i + 1 else 0..];
        tries[1] = base;
        const exe = __zy_sys_executable();
        tries[2] = std.fmt.allocPrint(A, "{s}/{s}", .{ exe[0 .. std.mem.lastIndexOfScalar(u8, exe, '/') orelse 0], base }) catch base;
        var h: ?*anyopaque = null;
        // El error del primer intento (el de la ruta que vio el compilador)
        // es el que explica algo: un símbolo que falta, una arquitectura.
        var first_err: []const u8 = "";
        for (tries) |tp| {
            if (tp.len == 0) continue;
            const z = A.dupeZ(u8, if (std.mem.indexOfScalar(u8, tp, '/') == null) (std.fmt.allocPrint(A, "./{s}", .{tp}) catch tp) else tp) catch @panic("MemoryError");
            h = dl.dlopen(z.ptr, 2); // RTLD_NOW
            if (h != null) break;
            if (first_err.len == 0) if (dl.dlerror()) |e| {
                first_err = A.dupe(u8, std.mem.span(e)) catch "";
            };
        }
        if (h == null) {
            const why = first_err;
            return __zy_raise(__ZY_IMPORT_ERROR_ID(), std.fmt.allocPrint(__zy_str_alloc(), "No module named '{s}' ({s})", .{ name, why }) catch "ImportError");
        }
        const sym = std.fmt.allocPrintSentinel(A, "PyInit_{s}", .{name}, 0) catch @panic("MemoryError");
        const f: *const fn () callconv(.c) ?*Obj = @ptrCast(dl.dlsym(h, sym.ptr) orelse
            return __zy_raise(__ZY_IMPORT_ERROR_ID(), std.fmt.allocPrint(__zy_str_alloc(), "dynamic module does not define module export function ({s})", .{sym}) catch "ImportError"));
        const r = f() orelse return raisePending();
        var m = r;
        // Inicialización en varias fases: devuelve su definición.
        if (r.typ == &t_moddef) {
            const def: *ModuleDef = @ptrCast(@alignCast(r));
            m = moduleFromDef(def, name);
            if (def.slots) |slots| {
                var k: usize = 0;
                while (slots[k].slot != 0) : (k += 1) {
                    if (slots[k].slot == 2) { // Py_mod_exec
                        const ex: *const fn (*Obj) callconv(.c) c_int = @ptrCast(slots[k].value.?);
                        if (ex(m) != 0) return raisePending();
                    }
                }
            }
        }
        loaded.append(A, .{ .path = A.dupe(u8, path) catch path, .mod = m }) catch {};
        return m;
    }

    fn __ZY_IMPORT_ERROR_ID() u32 {
        return __ZY_IMPORT_ERROR;
    }

    fn moduleFromDef(def: *ModuleDef, name: []const u8) *Obj {
        const b = box(.module);
        const md = A.create(Mod) catch @panic("MemoryError");
        md.* = .{ .name = A.dupe(u8, name) catch name, .def = def };
        if (def.size > 0) {
            const st = A.alloc(u8, @intCast(def.size)) catch @panic("MemoryError");
            @memset(st, 0);
            md.state = st.ptr;
        }
        b.extra = md;
        // `md_def` (+24) y `md_state` (+32) donde los deja CPython: las
        // funciones en línea `_PyModule_GetDef`/`_PyModule_GetState` los leen
        // directamente del objeto.
        b.i = @bitCast(@intFromPtr(def));
        b.f = @bitCast(@intFromPtr(md.state));
        const m = obj(b);
        if (def.methods) |ms| addMethods(m, ms);
        return m;
    }

    fn addMethods(m: *Obj, ms: [*]MethodDef) void {
        var k: usize = 0;
        while (ms[k].name) |nm| : (k += 1) {
            const f = box(.cfunc);
            f.extra = @ptrCast(&ms[k]);
            incref(m);
            f.self_obj = m;
            modSet(m, std.mem.span(nm), obj(f));
            decref(obj(f));
        }
    }

    fn modOf(m: *Obj) *Mod {
        return @ptrCast(@alignCast(bx(m).extra.?));
    }
    fn modSet(m: *Obj, name: []const u8, v: *Obj) void {
        const k = newStr(name);
        dictSet(&modOf(m).attrs, k, v);
        decref(k);
    }
    fn modGet(m: *Obj, name: []const u8) ?*Obj {
        const d = &modOf(m).attrs;
        for (d.keys.items, 0..) |k, i| {
            if (strOf(k)) |s| if (std.mem.eql(u8, s, name)) return d.vals.items[i];
        }
        return null;
    }

    /// Llamar a una función de la extensión con argumentos ya en cajas.
    fn callCFunc(f: *Obj, args: *Obj, kw: ?*Obj) ?*Obj {
        const md: *MethodDef = @ptrCast(@alignCast(bx(f).extra.?));
        const self_o = bx(f).self_obj;
        const n = seqOf(args).?.items.len;
        const fl = md.flags & ~@as(c_int, 0x0010 | 0x0020 | 0x0040 | 0x0200); // CLASS/STATIC/COEXIST/METHOD
        if (fl & METH_NOARGS != 0) {
            if (n != 0) {
                setErr(&exc_types[3], std.fmt.allocPrint(A, "{s}() takes no arguments ({d} given)", .{ md.name.?, n }) catch "TypeError");
                return null;
            }
            const fp: *const fn (?*Obj, ?*Obj) callconv(.c) ?*Obj = @ptrCast(md.meth.?);
            return fp(self_o, null);
        }
        if (fl & METH_O != 0) {
            if (n != 1) {
                setErr(&exc_types[3], std.fmt.allocPrint(A, "{s}() takes exactly one argument ({d} given)", .{ md.name.?, n }) catch "TypeError");
                return null;
            }
            const fp: *const fn (?*Obj, ?*Obj) callconv(.c) ?*Obj = @ptrCast(md.meth.?);
            return fp(self_o, seqOf(args).?.items[0]);
        }
        if (fl & METH_FASTCALL != 0) {
            const items = seqOf(args).?.items;
            if (fl & METH_KEYWORDS != 0) {
                // (self, args, nargs, kwnames): los valores por nombre detrás.
                var all = List.empty;
                defer all.deinit(A);
                all.appendSlice(A, items) catch @panic("MemoryError");
                var names: ?*Obj = null;
                if (kw) |k| if (dictOf(k)) |d| if (d.keys.items.len > 0) {
                    names = newTupleCap(0, d.keys.items.len);
                    for (d.keys.items, d.vals.items) |key, v| {
                        incref(key);
                        seqOf(names.?).?.append(A, key) catch @panic("MemoryError");
                        all.append(A, v) catch @panic("MemoryError");
                    }
                };
                defer decref(names);
                const fp: *const fn (?*Obj, [*]const *Obj, isize, ?*Obj) callconv(.c) ?*Obj = @ptrCast(md.meth.?);
                return fp(self_o, all.items.ptr, @intCast(items.len), names);
            }
            const fp: *const fn (?*Obj, [*]const *Obj, isize) callconv(.c) ?*Obj = @ptrCast(md.meth.?);
            return fp(self_o, items.ptr, @intCast(items.len));
        }
        if (fl & METH_KEYWORDS != 0) {
            const fp: *const fn (?*Obj, ?*Obj, ?*Obj) callconv(.c) ?*Obj = @ptrCast(md.meth.?);
            return fp(self_o, args, kw);
        }
        const fp: *const fn (?*Obj, ?*Obj) callconv(.c) ?*Obj = @ptrCast(md.meth.?);
        return fp(self_o, args);
    }

    /// Llamar a cualquier objeto invocable (función de la extensión o tipo).
    fn zyBound(z: ZyAny, name: []const u8) *Obj {
        const b = box(.zymeth);
        const p = A.create(ZyAny) catch @panic("MemoryError");
        p.* = z;
        __zy_capi_root(p);
        b.extra = p;
        const nm = A.dupeZ(u8, name) catch @panic("MemoryError");
        b.s = nm.ptr;
        b.n = nm.len;
        return obj(b);
    }
    /// Un método de Zython llamado desde C; una excepción de Zython pasa a
    /// ser el error pendiente de la C-API.
    fn callZyMeth(f: *Obj, args: *Obj, kw: ?*Obj) ?*Obj {
        const b = bx(f);
        const z: *ZyAny = @ptrCast(@alignCast(b.extra.?));
        const call = z.obj.vt.call.?;
        const r = call(z.obj.ptr, b.s.?[0..b.n], toZy(args), if (kw) |k| toZy(k) else ZyAny.fromNone()) catch {
            setErr(excTypeFor(__zy_exc.type_id), __zy_exc.msg);
            return null;
        };
        return fromZy(r);
    }
    /// Is a value of the program callable (a callback the extension keeps):
    /// a function, a class, a bound method, an object with `__call__`.
    fn zyCallable(z: ZyAny) bool {
        if (z != .obj) return false;
        const vt = z.obj.vt;
        for (vt.meths) |m| if (std.mem.eql(u8, m, "__call__")) return true;
        return (vt.call != null and vt.meths.len == 0) or vt.callobj != null;
    }
    /// A value of the program called from the extension (`PyObject_Call` of
    /// a callback): as Python calls it, its exception the extension's error.
    fn callZyObj(f: *Obj, args: *Obj, kw: ?*Obj) ?*Obj {
        const z: *ZyAny = @ptrCast(@alignCast(bx(f).extra.?));
        var xs = ZyList(ZyAny).init();
        xs.is_tuple = true;
        if (seqOf(args)) |sq| for (sq.items) |a| xs.append(toZy(a));
        const kwz = if (kw) |k| toZy(k) else ZyAny.fromNone();
        const r = __zy_call_obj_try(z.*, xs, kwz) catch {
            setErr(excTypeFor(__zy_exc.type_id), __zy_exc.msg);
            return null;
        };
        return fromZy(r);
    }
    fn callObj(f: *Obj, args: *Obj, kw: ?*Obj) ?*Obj {
        if (f.typ == &t_cfunc) return callCFunc(f, args, kw);
        if (f.typ == &t_zymeth) return callZyMeth(f, args, kw);
        if (f.typ == &t_zyobj and zyCallable(@as(*ZyAny, @ptrCast(@alignCast(bx(f).extra.?))).*)) return callZyObj(f, args, kw);
        if (isType(f)) return __ZyPyExt.callType(@ptrCast(@alignCast(f)), args, kw);
        if (!isBox(f)) if (f.typ.?.call) |c| return c(f, args, kw);
        setErr(&exc_types[3], std.fmt.allocPrint(A, "'{s}' object is not callable", .{f.typ.?.name}) catch "TypeError");
        return null;
    }
};

