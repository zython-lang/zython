//! Whether a value of one type, going into a slot of another, holds a
//! container of items of fixed types where the slot takes items of any type:
//! one that code seeing it as a dynamic value may store anything in. The
//! monomorphizer widens such a container where it finds one
//! (`shareIntoDynamic`), and the generator, which sees every slot, notes
//! those left (codegen/widen.zig).
const Type = @import("type.zig").Type;

fn isDyn(t: ?*Type) bool {
    return t != null and t.?.kind == .dynamic;
}

fn unwrap(t: *Type) *Type {
    return if (t.kind == .optional and t.elem != null) t.elem.? else t;
}

/// Whether a value of type `t` is or holds a container with items of fixed
/// types.
pub fn holdsTyped(t0: *Type) bool {
    const t = unwrap(t0);
    return switch (t.kind) {
        .list => t.fixed_len == null and !t.var_tuple and !isDyn(t.elem),
        .set => !isDyn(t.elem),
        .dict => !isDyn(t.key) or !isDyn(t.elem),
        .tuple => for (t.tuple_elems) |e| {
            if (holdsTyped(e)) break true;
        } else false,
        else => false,
    };
}

/// Whether a value of type `src` going into a slot of type `dst` holds a
/// container with items of fixed types where `dst` takes items of any type
/// (a tuple is not changed in place: only the containers in it count).
pub fn wider(dst0: *Type, src0: *Type) bool {
    const dst = unwrap(dst0);
    const src = unwrap(src0);
    if (dst.kind == .dynamic) return holdsTyped(src);
    if (dst.kind != src.kind) return false;
    const items = struct {
        fn f(d: ?*Type, s: ?*Type) bool {
            if (isDyn(d) and !isDyn(s)) return true;
            return d != null and s != null and wider(d.?, s.?);
        }
    }.f;
    return switch (dst.kind) {
        .list => src.fixed_len == null and dst.fixed_len == null and !src.var_tuple and !dst.var_tuple and items(dst.elem, src.elem),
        .set => items(dst.elem, src.elem),
        .dict => items(dst.key, src.key) or items(dst.elem, src.elem),
        .tuple => dst.tuple_elems.len == src.tuple_elems.len and for (dst.tuple_elems, src.tuple_elems) |d, s| {
            if (wider(d, s)) break true;
        } else false,
        else => false,
    };
}
