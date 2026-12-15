// ── las ranuras de nuestros tipos ─────────────────────────────────────
// El código de CPython y de muchas extensiones llama a las ranuras de un
// tipo directamente (`PySequence_ITEM(o, i)` es `sq_item`), no a la función
// pública: nuestros tipos integrados las tienen, apuntando a lo mismo.
const __zy_capi_slots = struct {
    const P = __ZyPy;
    const O = P.Obj;
    const E = __zy_capi_exports;
    fn seqLen(o: *O) callconv(.c) isize {
        return E.PyObject_Length(o);
    }
    fn seqItem(o: *O, i: isize) callconv(.c) ?*O {
        const x = E.seqGet(o, i) orelse return null;
        P.incref(x);
        return x;
    }
    fn seqAssItem(o: *O, i: isize, v: ?*O) callconv(.c) c_int {
        const vv = v orelse return -1;
        P.incref(vv);
        return E.seqSet(o, i, vv);
    }
    fn seqContains(o: *O, x: *O) callconv(.c) c_int {
        if (P.dictOf(o)) |d| return @intFromBool(P.dictFind(d, x) != null);
        const items = (P.seqOf(o) orelse return -1).items;
        for (items) |e| if (E.PyObject_RichCompareBool(e, x, 2) == 1) return 1;
        return 0;
    }
    fn seqConcat(a: *O, b: *O) callconv(.c) ?*O {
        const x = (P.seqOf(a) orelse return null).items;
        const y = (P.seqOf(b) orelse return null).items;
        const r = if (a.typ == &P.t_tuple) P.newTupleCap(0, x.len + y.len) else P.newListN(0);
        for (x) |e| {
            P.incref(e);
            P.seqPush(r, e);
        }
        for (y) |e| {
            P.incref(e);
            P.seqPush(r, e);
        }
        return r;
    }
    fn mapSub(o: *O, k: *O) callconv(.c) ?*O {
        return E.PyObject_GetItem(o, k);
    }
    fn mapAss(o: *O, k: *O, v: ?*O) callconv(.c) c_int {
        if (v) |vv| return E.PyObject_SetItem(o, k, vv);
        return E.PyDict_DelItem(o, k);
    }
    fn richcmp(a: *O, b: *O, op: c_int) callconv(.c) ?*O {
        return E.PyBool_FromLong(E.PyObject_RichCompareBool(a, b, op));
    }
    fn hash(o: *O) callconv(.c) isize {
        return E.PyObject_Hash(o);
    }
    fn iter(o: *O) callconv(.c) ?*O {
        return E.PyObject_GetIter(o);
    }
    fn iternext(o: *O) callconv(.c) ?*O {
        return E.PyIter_Next(o);
    }
    fn repr(o: *O) callconv(.c) ?*O {
        return P.newStr(__zy_repr(P.toZy(o)));
    }
    fn str(o: *O) callconv(.c) ?*O {
        return P.newStr(__zy_str(P.toZy(o)));
    }
    var seq_list: P.SequenceMethods = .{ .length = seqLen, .concat = seqConcat, .item = seqItem, .ass_item = seqAssItem, .contains = seqContains };
    var seq_tuple: P.SequenceMethods = .{ .length = seqLen, .concat = seqConcat, .item = seqItem, .contains = seqContains };
    var seq_dict: P.SequenceMethods = .{ .contains = seqContains };
    var map_seq: P.MappingMethods = .{ .length = seqLen, .subscript = mapSub, .ass_subscript = mapAss };
    var map_dict: P.MappingMethods = .{ .length = seqLen, .subscript = mapSub, .ass_subscript = mapAss };
    var slots_ready = false;
    /// Una vez, al cargar la primera extensión.
    fn fill() void {
        if (slots_ready) return;
        slots_ready = true;
        P.t_list.as_sequence = &seq_list;
        P.t_list.as_mapping = &map_seq;
        P.t_tuple.as_sequence = &seq_tuple;
        P.t_tuple.as_mapping = &map_seq;
        P.t_dict.as_sequence = &seq_dict;
        P.t_dict.as_mapping = &map_dict;
        inline for (.{ &P.t_list, &P.t_tuple, &P.t_dict, &P.t_str, &P.t_bytes, &P.t_int, &P.t_float, &P.t_bool, &P.t_none }) |t| {
            t.richcompare = richcmp;
            t.hash = hash;
            t.repr = repr;
            t.str = str;
        }
        inline for (.{ &P.t_list, &P.t_tuple, &P.t_dict, &P.t_str, &P.t_bytes }) |t| t.iter = iter;
        P.t_iter.iternext = iternext;
        P.t_iter.iter = struct {
            fn self_(o: *O) callconv(.c) ?*O {
                P.incref(o);
                return o;
            }
        }.self_;
        // Todos listos (`PyType_Ready` no los toca).
        inline for (.{ &P.t_list, &P.t_tuple, &P.t_dict, &P.t_str, &P.t_bytes, &P.t_int, &P.t_float, &P.t_bool, &P.t_none, &P.t_object, &P.t_type, &P.t_module, &P.t_cfunc, &P.t_iter }) |t| t.flags |= P.F_READY;
    }
};

