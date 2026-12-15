// ---- runtime/12_set_and_list.zig ----
fn ZySet(comptime __ZE: type) type {
    return struct {
        const __ZSelf = @This();
        fn itemKey(e: *const __ZE) __ZE { return e.*; }
        fn itemLive(_: *const __ZE) bool { return true; }
        const __ZIndex = __ZyKeyIndex(__ZE, __ZE, itemKey);
        items: *std.ArrayList(__ZE),
        hidx: *__ZIndex,
        /// Un `frozenset`: el mismo conjunto, inmutable y con su propio repr.
        frozen: bool = false,
        /// Relleno explícito a cero: el recolector lee el objeto entero
        /// buscando punteros, y un hueco de relleno llevaría basura de la pila.
        __zpad: [@sizeOf(usize) - 1]u8 = [_]u8{0} ** (@sizeOf(usize) - 1),
        fn frozenErr(self: *const __ZSelf, comptime m: []const u8) void {
            if (!self.frozen) return;
            __zy_raise(__ZY_ATTRIBUTE_ERROR, "'frozenset' object has no attribute '" ++ m ++ "'") catch {};
            __zy_unhandled();
        }
        /// El otro operando como conjunto (Python acepta cualquier iterable).
        fn asSet(other: anytype) __ZSelf {
            if (comptime @TypeOf(other) == __ZSelf or @TypeOf(other) == *__ZSelf or @TypeOf(other) == *const __ZSelf) return if (comptime @typeInfo(@TypeOf(other)) == .pointer) other.* else other;
            // A pointer to another value (`&s` of a text): the value.
            if (comptime @typeInfo(@TypeOf(other)) == .pointer and @typeInfo(@TypeOf(other)).pointer.size == .one and
                @typeInfo(@typeInfo(@TypeOf(other)).pointer.child) != .array) return __zy_set_from(__ZE, other.*);
            return __zy_set_from(__ZE, other);
        }
        fn init() __ZSelf {
            const p = __zy_pool_create(std.ArrayList(__ZE));
            p.* = .empty;
            return .{ .items = p, .hidx = __ZIndex.create() };
        }
        fn findIdx(self: *const __ZSelf, v: __ZE) ?usize {
            if (comptime __zy_hashable(__ZE)) return self.hidx.find(self.items.items, v);
            for (self.items.items, 0..) |e, i| { if (__zy_keyEql(e, v)) return i; }
            return null;
        }
        fn keyOf(v_in: anytype) ?__ZE {
            return __zy_key_as(__ZE, v_in);
        }
        fn keyIn(self: *const __ZSelf, v_in: anytype) ?__ZE {
            if (keyOf(v_in)) |v| return v;
            const T = @TypeOf(v_in);
            if (comptime __ZE == ZyAny) return null;
            if (comptime T == ZyAny) {
                if (v_in != .obj) return null;
                for (self.items.items) |e| if (ZyAny.eql(ZyAny.from(e), v_in)) return e;
                return null;
            }
            const is_user_obj = comptime (__zy_isObjPtr(T) and (@hasDecl(@typeInfo(T).pointer.child, "__zy_eq_m") or @hasDecl(@typeInfo(T).pointer.child, "__zy_binop_p"))) or
                (@typeInfo(T) == .@"struct" and (@hasDecl(T, "__zy_eq_m") or @hasDecl(T, "__zy_binop_p")));
            if (comptime is_user_obj) {
                const vv = ZyAny.from(v_in);
                for (self.items.items) |e| if (ZyAny.eql(ZyAny.from(e), vv)) return e;
            }
            return null;
        }
        /// Membership check with full Python cross-type equality (e.g. `1.0 in {1}`,
        /// `"x" in {1}` -> false, never fails Zig compilation).
        fn contains(self: *const __ZSelf, v_in: anytype) bool {
            const v = self.keyIn(v_in) orelse return false;
            return self.findIdx(v) != null;
        }
        fn add(self: *__ZSelf, v_in: anytype) void {
            const v = __zy_conv_as(__ZE, v_in);
            if (self.frozen) self.frozenErr("add");
            // (The item hashed once: to look it up and to index it.)
            if (comptime __zy_hashable(__ZE)) {
                const h = __ZIndex.hashOf(v);
                const gop = self.hidx.getOrPutSlot(self.items.items, v, h);
                if (gop.found) return;
                const i = self.items.items.len;
                self.items.append(__zy_alloc_for(__ZE), v) catch @panic("MemoryError");
                self.hidx.finishPut(gop.slot_ptr, i, h);
                return;
            }
            if (self.contains(v)) return;
            self.items.append(__zy_alloc_for(__ZE), v) catch @panic("MemoryError");
        }
        /// Quita el elemento de la posición `i` en O(1): el último ocupa su
        /// hueco (el orden de un conjunto no es el de inserción en Python).
        fn removeAt(self: *__ZSelf, i: usize) void {
            const last = self.items.items.len - 1;
            if (comptime __zy_hashable(__ZE)) self.hidx.removedAt(i);
            if (i != last) {
                self.items.items[i] = self.items.items[last];
                if (comptime __zy_hashable(__ZE)) self.hidx.moved(last, i);
            }
            self.items.items.len = last;
            if (comptime __zy_hashable(__ZE)) self.hidx.truncate(last);
        }
        // `s.remove(v)`: drop `v`, raising KeyError when absent (Python).
        fn remove(self: *__ZSelf, v_in: anytype) void {
            self.frozenErr("remove");
            const v = self.keyIn(v_in) orelse __zy_key_panic(v_in);
            const i = self.findIdx(v) orelse __zy_key_panic(v);
            self.removeAt(i);
        }
        // `s.discard(v)`: drop `v` if present, a no-op otherwise.
        fn discard(self: *__ZSelf, v_in: anytype) void {
            self.frozenErr("discard");
            const v = self.keyIn(v_in) orelse return;
            if (self.findIdx(v)) |i| self.removeAt(i);
        }
        // `s.pop()`: remove and return an arbitrary element (the last one,
        // matching our backing-array order). Raises KeyError when empty.
        fn pop(self: *__ZSelf) __ZE {
            self.frozenErr("pop");
            const v = self.items.pop() orelse @panic("KeyError: 'pop from an empty set'");
            if (comptime __zy_hashable(__ZE)) {
                self.hidx.removedAt(self.items.items.len);
                self.hidx.truncate(self.items.items.len);
            }
            return v;
        }
        fn popTry(self: *__ZSelf) __zy_RErr!__ZE {
            if (self.items.items.len == 0) return __zy_key_raise_msg("pop from an empty set");
            return self.pop();
        }
        fn removeTry(self: *__ZSelf, v_in: anytype) __zy_RErr!void {
            self.frozenErr("remove");
            const v = self.keyIn(v_in) orelse return __zy_key_raise(v_in);
            const i = self.findIdx(v) orelse return __zy_key_raise(v);
            self.removeAt(i);
        }
        fn clear(self: *__ZSelf) void {
            self.frozenErr("clear");
            self.items.clearRetainingCapacity();
            self.hidx.clearIdx();
        }
        fn copy(self: *const __ZSelf) __ZSelf {
            var out = __ZSelf.init();
            for (self.items.items) |e| out.add(e);
            out.frozen = self.frozen;
            return out;
        }
        /// Helper: collect elements of any iterable `other` that match `self`'s
        /// element type `__ZE` (skipping elements that cannot equal any `__ZE`),
        /// avoiding invalid Zig conversions on cross-type set operations.
        fn matchingSet(self: *const __ZSelf, other: anytype) __ZSelf {
            var seen = __ZSelf.init();
            const O0 = @TypeOf(other);
            const is_ptr = comptime @typeInfo(O0) == .pointer and @typeInfo(O0).pointer.size == .one and @typeInfo(@typeInfo(O0).pointer.child) != .array;
            const val = if (comptime is_ptr) other.* else other;
            const O = @TypeOf(val);
            if (comptime O == ZyAny) {
                for (val.iterSlice()) |x| if (self.keyIn(x)) |k| seen.add(k);
                return seen;
            }
            if (comptime @typeInfo(O) == .@"struct" and __zy_isSet(O)) {
                for (val.items.items) |x| if (self.keyIn(x)) |k| seen.add(k);
                return seen;
            }
            for (__zy_as_slice(val)) |x| if (self.keyIn(x)) |k| seen.add(k);
            return seen;
        }
        // `a | b`: elements in either set (el resultado, del tipo de `a`).
        fn @"union"(self: *const __ZSelf, other: anytype) __ZSelf {
            var out = self.copy();
            out.frozen = false;
            const o = asSet(other);
            for (o.items.items) |e| out.add(e);
            out.frozen = self.frozen;
            return out;
        }
        // `a & b`: elements in both sets.
        fn intersection(self: *const __ZSelf, other: anytype) __ZSelf {
            var out = __ZSelf.init();
            const O0 = @TypeOf(other);
            const is_ptr = comptime @typeInfo(O0) == .pointer and @typeInfo(O0).pointer.size == .one and @typeInfo(@typeInfo(O0).pointer.child) != .array;
            const val = if (comptime is_ptr) other.* else other;
            if (comptime @typeInfo(@TypeOf(val)) == .@"struct" and __zy_isSet(@TypeOf(val))) {
                for (self.items.items) |e| { if (val.contains(e)) out.add(e); }
            } else {
                const o = self.matchingSet(val);
                for (self.items.items) |e| { if (o.contains(e)) out.add(e); }
            }
            out.frozen = self.frozen;
            return out;
        }
        // `a - b`: elements in `self` but not in `other`.
        fn difference(self: *const __ZSelf, other: anytype) __ZSelf {
            var out = __ZSelf.init();
            const O0 = @TypeOf(other);
            const is_ptr = comptime @typeInfo(O0) == .pointer and @typeInfo(O0).pointer.size == .one and @typeInfo(@typeInfo(O0).pointer.child) != .array;
            const val = if (comptime is_ptr) other.* else other;
            if (comptime @typeInfo(@TypeOf(val)) == .@"struct" and __zy_isSet(@TypeOf(val))) {
                for (self.items.items) |e| { if (!val.contains(e)) out.add(e); }
            } else {
                const o = self.matchingSet(val);
                for (self.items.items) |e| { if (!o.contains(e)) out.add(e); }
            }
            out.frozen = self.frozen;
            return out;
        }
        // `a ^ b`: elements in exactly one of the two sets.
        fn symmetric_difference(self: *const __ZSelf, other: anytype) __ZSelf {
            var out = __ZSelf.init();
            const o = asSet(other);
            for (self.items.items) |e| { if (!o.contains(e)) out.add(e); }
            for (o.items.items) |e| { if (!self.contains(e)) out.add(e); }
            out.frozen = self.frozen;
            return out;
        }
        // `a <= b`: every element of `self` is in `other`.
        fn issubset(self: *const __ZSelf, other: anytype) bool {
            const O0 = @TypeOf(other);
            const is_ptr = comptime @typeInfo(O0) == .pointer and @typeInfo(O0).pointer.size == .one and @typeInfo(@typeInfo(O0).pointer.child) != .array;
            const val = if (comptime is_ptr) other.* else other;
            if (comptime @typeInfo(@TypeOf(val)) == .@"struct" and __zy_isSet(@TypeOf(val))) {
                for (self.items.items) |e| { if (!val.contains(e)) return false; }
                return true;
            }
            const o = self.matchingSet(val);
            for (self.items.items) |e| { if (!o.contains(e)) return false; }
            return true;
        }
        // `a >= b`: every element of `other` is in `self`.
        fn issuperset(self: *const __ZSelf, other: anytype) bool {
            const O0 = @TypeOf(other);
            const is_ptr = comptime @typeInfo(O0) == .pointer and @typeInfo(O0).pointer.size == .one and @typeInfo(@typeInfo(O0).pointer.child) != .array;
            const val = if (comptime is_ptr) other.* else other;
            const O = @TypeOf(val);
            if (comptime O == ZyAny) {
                for (val.iterSlice()) |e| { if (!self.contains(e)) return false; }
                return true;
            }
            if (comptime @typeInfo(O) == .@"struct" and __zy_isSet(O)) {
                for (val.items.items) |e| { if (!self.contains(e)) return false; }
                return true;
            }
            for (__zy_as_slice(val)) |e| { if (!self.contains(e)) return false; }
            return true;
        }
        // `a.isdisjoint(b)`: the two sets share no element.
        fn isdisjoint(self: *const __ZSelf, other: anytype) bool {
            const O0 = @TypeOf(other);
            const is_ptr = comptime @typeInfo(O0) == .pointer and @typeInfo(O0).pointer.size == .one and @typeInfo(@typeInfo(O0).pointer.child) != .array;
            const val = if (comptime is_ptr) other.* else other;
            const O = @TypeOf(val);
            if (comptime O == ZyAny) {
                for (val.iterSlice()) |e| { if (self.contains(e)) return false; }
                return true;
            }
            if (comptime @typeInfo(O) == .@"struct" and __zy_isSet(O)) {
                for (val.items.items) |e| { if (self.contains(e)) return false; }
                return true;
            }
            for (__zy_as_slice(val)) |e| { if (self.contains(e)) return false; }
            return true;
        }
        // `a < b` / `a > b`: subconjunto / superconjunto estricto.
        fn ltSet(self: *const __ZSelf, other: anytype) bool {
            return self.items.items.len < other.items.items.len and self.issubset(other);
        }
        // `a |= b`, `a &= b`, `a -= b`, `a ^= b` y sus métodos.
        fn update(self: *__ZSelf, other: anytype) void {
            self.frozenErr("update");
            const o = asSet(other);
            for (o.items.items) |e| self.add(e);
        }
        /// The in-place operators by name (`s.__ior__(t)`...).
        fn __ior__(self: *__ZSelf, v: anytype) __ZSelf { return __zy_inplace('|', self, v); }
        fn __isub__(self: *__ZSelf, v: anytype) __ZSelf { return __zy_inplace('-', self, v); }
        fn __iand__(self: *__ZSelf, v: anytype) __ZSelf { return __zy_inplace('&', self, v); }
        fn __ixor__(self: *__ZSelf, v: anytype) __ZSelf { return __zy_inplace('^', self, v); }
        /// The items of `r`, in this set's own storage: every name that
        /// holds the set sees them (the `*_update` methods, `&=`, `-=`, `^=`).
        fn takeContents(self: *__ZSelf, r: __ZSelf) void {
            self.items.* = r.items.*;
            self.hidx.takeIndex(r.hidx);
        }
        fn intersection_update(self: *__ZSelf, other: anytype) void {
            self.frozenErr("intersection_update");
            const keep = self.intersection(other);
            self.takeContents(keep);
        }
        fn difference_update(self: *__ZSelf, other: anytype) void {
            self.frozenErr("difference_update");
            const keep = self.difference(other);
            self.takeContents(keep);
        }
        fn symmetric_difference_update(self: *__ZSelf, other: anytype) void {
            self.frozenErr("symmetric_difference_update");
            const keep = self.symmetric_difference(other);
            self.takeContents(keep);
        }
        // Structural equality (Python `a == b` for sets): same size and
        // every element of one is contained in the other.
        fn eql(self: *const __ZSelf, other: anytype) bool {
            if (self.items.items.len != other.items.items.len) return false;
            for (self.items.items) |e| { if (!other.contains(e)) return false; }
            return true;
        }
        fn len(self: *const __ZSelf) i64 { return @intCast(self.items.items.len); }
        fn slice(self: *const __ZSelf) []__ZE { return self.items.items; }
    };
}

/// A list of `T` from a list whose elements fit in `T` (`list[str]` as
/// `list[str | None]`, the two branches of `a if c else b`).
fn __zy_list_widen(comptime T: type, xs: anytype) ZyList(T) {
    var out = ZyList(T).init();
    for (@constCast(&xs).slice()) |x| out.append(x);
    return out;
}
fn __zy_list_builder(comptime __ZE: type) type {
    return struct {
        const __ZSelf = @This();
        items: std.ArrayList(__ZE) = .empty,
        fn append(self: *__ZSelf, v: __ZE) void { self.items.append(__zy_alloc_for(__ZE), v) catch @panic("MemoryError"); }
        fn slice(self: *__ZSelf) []__ZE { return self.items.items; }
    };
}

// Growable Python list. Backs every Zython `list` value. Iteration and
// indexing go through `.items.items` (a plain []__ZE slice) so existing slice
// based helpers keep working; mutation uses the ArrayList underneath.
fn ZyList(comptime __ZE: type) type {
    return struct {
        const __ZSelf = @This();
        pub const __zy_list_elem = __ZE;
        pub const ElemT = __ZE;
        items: *std.ArrayList(__ZE),
        /// Una tupla de longitud variable (`*args`, `tuple(xs)`): la misma
        /// lista, pero se imprime, se compara y se nombra como `tuple`.
        is_tuple: bool = false,
        /// Un `collections.deque`: la misma lista, con su repr, `popleft`
        /// en O(1) y, si `maxlen1 != 0`, un máximo de `maxlen1 - 1`.
        is_deque: bool = false,
        /// Relleno explícito a cero (ver ZySet).
        __zpad: [2]u8 = .{ 0, 0 },
        maxlen1: u32 = 0,
        fn init() __ZSelf {
            const p = __zy_pool_create(std.ArrayList(__ZE));
            p.* = .empty;
            return .{ .items = p };
        }
        /// `xs[lo:]` para recorrerlo sin copiar (codegen: el `for` cuyo
        /// cuerpo no nombra la lista): una cabecera sobre el mismo
        /// almacenamiento. Solo para leer: nunca se amplía ni se suelta.
        fn viewFrom(self: __ZSelf, lo_in: i64) __ZSelf {
            const n = self.items.items.len;
            const lo: usize = if (lo_in < 0) @intCast(@max(@as(i64, @intCast(n)) + lo_in, 0)) else @min(@as(usize, @intCast(lo_in)), n);
            const p = __zy_pool_create(std.ArrayList(__ZE));
            p.* = .{ .items = self.items.items[lo..], .capacity = n - lo };
            return .{ .items = p };
        }
        fn fromSlice(xs: []const __ZE) __ZSelf {
            var self = __ZSelf.init();
            self.items.appendSlice(__zy_alloc_for(__ZE), xs) catch @panic("MemoryError");
            return self;
        }
        inline fn append(self: *__ZSelf, v_in: anytype) void {
            const v = __zy_conv_as(__ZE, v_in);
            const al = self.items;
            const n = al.items.len;
            if (n < al.capacity) {
                al.items.ptr[n] = v;
                al.items.len = n + 1;
            } else {
                self.appendGrow(v);
            }
            if (self.maxlen1 != 0) self.dqTrimLeft();
        }
        noinline fn appendGrow(self: *__ZSelf, v: __ZE) void {
            @branchHint(.cold);
            // Grow large lists by ~1.25x (matching CPython's over-allocation
            // philosophy) rather than 2x so multi-million-element lists do not
            // overshoot peak memory by a full factor of two.
            if (self.items.capacity >= 64) {
                const cap = self.items.capacity;
                const next = cap + (cap >> 2) + 8;
                self.items.ensureTotalCapacityPrecise(__zy_alloc_for(__ZE), next) catch @panic("MemoryError");
                self.items.appendAssumeCapacity(v);
            } else {
                self.items.append(__zy_alloc_for(__ZE), v) catch @panic("MemoryError");
            }
        }
        // ── deque ──
        /// Quita por la izquierda lo que pase de `maxlen`.
        noinline fn dqTrimLeft(self: *__ZSelf) void {
            @branchHint(.cold);
            // (0: no bound.)
            if (self.maxlen1 == 0) return;
            const m: usize = self.maxlen1 - 1;
            while (self.items.items.len > m) _ = self.dqPopleftRaw();
        }
        fn dqTrimRight(self: *__ZSelf) void {
            if (self.maxlen1 == 0) return;
            const m: usize = self.maxlen1 - 1;
            if (self.items.items.len > m) {
                const old = self.items.items.len;
                self.items.shrinkRetainingCapacity(m);
                self.scrub(m, old);
            }
        }
        /// `popleft` en O(1): el principio del búfer avanza.
        fn dqPopleftRaw(self: *__ZSelf) __ZE {
            const v = self.items.items[0];
            self.items.items.ptr += 1;
            self.items.items.len -= 1;
            self.items.capacity -= 1;
            return v;
        }
        fn popleftTry(self: *__ZSelf) __zy_RErr!__ZE {
            if (self.items.items.len == 0) return __zy_raise(__ZY_INDEX_ERROR, "pop from an empty deque");
            return self.dqPopleftRaw();
        }
        fn popleft(self: *__ZSelf) __ZE {
            return self.popleftTry() catch __zy_unhandled();
        }
        fn appendleft(self: *__ZSelf, v_in: anytype) void {
            const v = __zy_conv_as(__ZE, v_in);
            self.items.insert(__zy_alloc_for(__ZE), 0, v) catch @panic("MemoryError");
            if (self.maxlen1 != 0) self.dqTrimRight();
        }
        fn extendleft(self: *__ZSelf, other: anytype) void {
            const T = @TypeOf(other);
            if (@hasField(T, "items")) {
                // (Its own items, `q.extendleft(q)`: those it had.)
                const src = __zy_coll_alloc().dupe(@TypeOf(other.items.items[0]), other.items.items) catch @panic("MemoryError");
                defer __zy_coll_alloc().free(src);
                for (src) |e| self.appendleft(e);
            } else {
                for (__zy_as_slice(other)) |e| self.appendleft(e);
            }
        }
        /// `rotate(n)`: n pasos a la derecha (a la izquierda si es negativo).
        fn rotate(self: *__ZSelf, n_in: i64) void {
            const k: i64 = @intCast(self.items.items.len);
            if (k == 0) return;
            const n: usize = @intCast(@mod(n_in, k));
            if (n == 0) return;
            std.mem.rotate(__ZE, self.items.items, self.items.items.len - n);
        }
        fn maxlenOpt(self: *const __ZSelf) ?ZyInt {
            if (self.maxlen1 == 0) return null;
            return ZyInt.fromI64(@as(i64, self.maxlen1) - 1);
        }
        fn dqCopy(self: *const __ZSelf) __ZSelf {
            var out = __ZSelf.fromSlice(self.items.items);
            out.is_deque = self.is_deque;
            out.maxlen1 = self.maxlen1;
            return out;
        }
        /// Reserve room for `n` more elements (a comprehension over a range
        /// of known length); purely an optimization.
        fn reserve(self: *__ZSelf, n: i64) void {
            if (n <= 0) return;
            self.items.ensureUnusedCapacity(__zy_alloc_for(__ZE), @intCast(n)) catch {};
        }
        fn extend(self: *__ZSelf, other: anytype) void {
            const T = @TypeOf(other);
            // A dynamic iterable: its items, converted to the list's type.
            if (comptime T == ZyAny) {
                const xs = other.iterSlice();
                // (This list itself, boxed: the items it had.)
                const src = if (comptime __ZE == ZyAny) (if (xs.ptr == self.items.items.ptr) self.snapshot() else xs) else xs;
                for (src) |e| self.append(if (comptime __ZE == ZyAny) e else __zy_dyn_as(__ZE, e));
                return;
            }
            // A dict (or a pointer to one): its keys, as iterating it gives.
            const D = if (comptime @typeInfo(T) == .pointer) @typeInfo(T).pointer.child else T;
            if (comptime @typeInfo(D) == .@"struct" and __zy_isDict(D)) {
                var __dit = other.iter();
                while (__dit.next()) |e| self.append(__zy_conv_as(__ZE, e.key));
                return;
            }
            if (@hasField(T, "items")) {
                // `xs.extend(xs)` / `xs += xs`: the items it had (it reads
                // from what is growing).
                if (comptime T == __ZSelf) {
                    if (other.items == self.items) {
                        const snap = self.snapshot();
                        defer __zy_alloc_for(__ZE).free(snap);
                        self.items.appendSlice(__zy_alloc_for(__ZE), snap) catch @panic("MemoryError");
                    } else {
                        self.items.appendSlice(__zy_alloc_for(__ZE), other.items.items) catch @panic("MemoryError");
                    }
                    if (self.maxlen1 != 0) self.dqTrimLeft();
                    return;
                }
                const src = other.items.items;
                self.items.ensureUnusedCapacity(__zy_alloc_for(__ZE), src.len) catch @panic("MemoryError");
                for (src) |e| self.append(e);
            } else if (comptime @typeInfo(T) == .pointer or @typeInfo(T) == .array) {
                for (other) |e| self.append(e);
            } else {
                // (A generator, an iterator: its items.)
                for (__zy_as_slice(other)) |e| self.append(__zy_conv_as(__ZE, e));
            }
        }
        /// `xs *= n`: the items repeated `n` times, in place (none for `n <= 0`).
        fn imul(self: *__ZSelf, n_in: anytype) void {
            const n = __zy_i64_of(n_in);
            if (n <= 0) return self.clear();
            if (n == 1 or self.items.items.len == 0) return;
            if (self.maxlen1 != 0) {
                const once = self.snapshot();
                defer __zy_alloc_for(__ZE).free(once);
                var r: i64 = 1;
                while (r < n) : (r += 1) {
                    for (once) |e| self.append(e);
                }
                return;
            }
            const orig_len = self.items.items.len;
            const total = std.math.mul(usize, orig_len, @intCast(n)) catch @panic("MemoryError");
            const extra = total - orig_len;
            const alloc = __zy_alloc_for(__ZE);
            _ = self.items.addManyAsSlice(alloc, extra) catch @panic("MemoryError");
            const buf = self.items.items;
            // Doubling memcpy: O(log n) copies with full SIMD bandwidth.
            var filled = orig_len;
            while (filled < total) {
                const chunk = @min(filled, total - filled);
                @memcpy(buf[filled..][0..chunk], buf[0..chunk]);
                filled += chunk;
            }
        }
        /// `xs.__iadd__(it)`, `xs.__imul__(n)`: the in-place operators by
        /// name (`__zy_inplace`).
        fn __iadd__(self: *__ZSelf, v: anytype) __ZSelf { return __zy_inplace('+', self, v); }
        fn __imul__(self: *__ZSelf, n: anytype) __ZSelf { return __zy_inplace('*', self, n); }
        /// A copy of the items, to read while the list grows (or, for a
        /// deque with `maxlen`, loses items at the left).
        fn snapshot(self: *const __ZSelf) []const __ZE {
            return __zy_alloc_for(__ZE).dupe(__ZE, self.items.items) catch @panic("MemoryError");
        }
        fn insert(self: *__ZSelf, i: i64, v_in: anytype) void {
            self.insertTry(i, v_in) catch __zy_unhandled();
        }
        fn insertTry(self: *__ZSelf, i_in: anytype, v_in: anytype) __zy_RErr!void {
            const i = try __zy_ssize_try(i_in);
            // A full deque of a `maxlen` takes nothing in the middle.
            if (self.maxlen1 != 0 and self.items.items.len >= self.maxlen1 - 1) return __zy_raise(__ZY_INDEX_ERROR, "deque already at its maximum size");
            const v = __zy_conv_as(__ZE, v_in);
            var idx = i;
            const n: i64 = @intCast(self.items.items.len);
            if (idx < 0) idx += n;
            if (idx < 0) idx = 0;
            if (idx > n) idx = n;
            self.items.insert(__zy_alloc_for(__ZE), @intCast(idx), v) catch @panic("MemoryError");
        }
        fn pop(self: *__ZSelf) __ZE {
            return self.popTry() catch __zy_unhandled();
        }
        fn popAt(self: *__ZSelf, i: anytype) __ZE {
            return self.popAtTry(i) catch __zy_unhandled();
        }
        /// `del xs[i]`.
        fn delAtTry(self: *__ZSelf, i_in: anytype) __zy_RErr!void {
            var idx = try __zy_ssize_try(i_in);
            const n: i64 = @intCast(self.items.items.len);
            if (idx < 0) idx += n;
            if (idx < 0 or idx >= n) return __zy_raise(__ZY_INDEX_ERROR, self.errText("assign"));
            _ = self.items.orderedRemove(@intCast(idx));
            self.scrub(self.items.items.len, self.items.items.len + 1);
        }
        fn delAt(self: *__ZSelf, i: anytype) void {
            self.delAtTry(i) catch __zy_unhandled();
        }
        /// The words of an IndexError / ValueError, a deque's or a list's.
        fn errText(self: *const __ZSelf, comptime what: []const u8) []const u8 {
            const list_t = comptime if (std.mem.eql(u8, what, "index")) "list index out of range" else if (std.mem.eql(u8, what, "assign")) "list assignment index out of range" else if (std.mem.eql(u8, what, "pop")) "pop from empty list" else "list." ++ (if (std.mem.eql(u8, what, "index_of")) "index" else what) ++ "(x): x not in list";
            const deque_t = comptime if (std.mem.eql(u8, what, "index") or std.mem.eql(u8, what, "assign")) "deque index out of range" else if (std.mem.eql(u8, what, "pop")) "pop from an empty deque" else "deque." ++ (if (std.mem.eql(u8, what, "index_of")) "index" else what) ++ "(x): x not in deque";
            return if (self.is_deque) deque_t else list_t;
        }
        // Una lista no tiene índice hash: esto venía copiado del conjunto y
        // no compilaba en cuanto alguien llamaba a `remove` o `clear`.
        fn remove(self: *__ZSelf, v: __ZE) void {
            self.removeTry(v) catch __zy_unhandled();
        }
        fn clear(self: *__ZSelf) void {
            const old = self.items.items.len;
            self.items.clearRetainingCapacity();
            self.scrub(0, old);
        }
        /// The slots `[lo, hi)` past the length a removal left: zeroed, so
        /// the collector (which reads the whole buffer) does not keep what
        /// they held alive.
        inline fn scrub(self: *__ZSelf, lo: usize, hi: usize) void {
            if (comptime __ZyGc.ptrFree(__ZE)) return;
            if (lo >= hi) return;
            @memset(std.mem.sliceAsBytes(self.items.allocatedSlice()[lo..hi]), 0);
        }
        /// `xs.copy()`: a new list (a deque's copy is a deque, with its
        /// `maxlen`).
        fn copy(self: *const __ZSelf) __ZSelf { return self.dqCopy(); }
        fn index(self: *const __ZSelf, v: __ZE) ZyInt {
            return self.indexTry(v) catch __zy_unhandled();
        }
        fn count(self: *const __ZSelf, v: __ZE) ZyInt {
            var n: i64 = 0;
            for (self.items.items) |e| { if (__zy_keyEql(e, v)) n += 1; }
            return ZyInt.fromI64(n);
        }
        fn sort(self: *__ZSelf) void {
            std.mem.sort(__ZE, self.items.items, {}, __zy_sort_less(__ZE));
        }
        /// `xs.sort()` under a `try`, of values of no fixed type: the
        /// TypeError of two that do not order (the first one met) after
        /// the sort, as CPython leaves the list then.
        fn sortTry(self: *__ZSelf) __zy_RErr!void {
            if (comptime __ZE != ZyAny) return self.sort();
            const Ctx = struct {
                failed: *bool,
                fn less(c: @This(), a: ZyAny, b: ZyAny) bool {
                    if (c.failed.*) return false;
                    const r = ZyAny.richcmp(a, b, 'l') catch {
                        c.failed.* = true;
                        return false;
                    };
                    return r;
                }
            };
            var failed = false;
            std.mem.sort(ZyAny, self.items.items, Ctx{ .failed = &failed }, Ctx.less);
            if (failed) return error.ZyRaise;
        }
        /// `xs.sort(reverse=True)`: the stable sort with each comparison
        /// reversed, as Python's (equal items keep their order).
        fn sortRev(self: *__ZSelf, rev: bool) void {
            if (!rev) return self.sort();
            const Gt = struct {
                fn f(_: void, a: __ZE, b: __ZE) bool {
                    return __zy_sort_less(__ZE)({}, b, a);
                }
            };
            std.mem.sort(__ZE, self.items.items, {}, Gt.f);
        }
        /// `xs.sort(key=f[, reverse=True])`.
        fn sortKey(self: *__ZSelf, f: anytype, rev: bool) void {
            self.sortKeyChecked(f, rev) catch __zy_unhandled();
        }
        /// The same, with Python's ValueError when the key function gave
        /// the list items while it was sorted (`sortTake`).
        fn sortKeyChecked(self: *__ZSelf, f: anytype, rev: bool) __zy_RErr!void {
            const taken = self.sortTake();
            const items = taken.items;
            if (items.len > 1) {
                const K = @TypeOf(f.call(@as(__ZE, undefined)));
                const ka = __zy_alloc_for(K);
                const keys = ka.alloc(K, items.len) catch @panic("MemoryError");
                defer ka.free(keys);
                for (items, 0..) |x, i| keys[i] = f.call(x);
                const ia = __zy_alloc_for(usize);
                const idx = ia.alloc(usize, items.len) catch @panic("MemoryError");
                defer ia.free(idx);
                for (idx, 0..) |*v, i| v.* = i;
                const Ctx = struct {
                    keys: []K,
                    rev: bool,
                    fn less(c: @This(), a: usize, b: usize) bool {
                        return if (c.rev) __zy_lt(c.keys[b], c.keys[a]) else __zy_lt(c.keys[a], c.keys[b]);
                    }
                };
                std.mem.sort(usize, idx, Ctx{ .keys = keys, .rev = rev }, Ctx.less);
                const ea = __zy_alloc_for(__ZE);
                const tmp = ea.dupe(__ZE, items) catch @panic("MemoryError");
                defer ea.free(tmp);
                for (idx, 0..) |j, i| items[i] = tmp[j];
            }
            return self.sortPut(taken);
        }
        /// The same with a key that raises under a `try`: every key first
        /// (what it raises leaves the list as it was).
        fn sortKeyTry(self: *__ZSelf, f: anytype, rev: bool) __zy_RErr!void {
            const taken = self.sortTake();
            const sorted = __zy_sorted_key_try(__ZE, taken.items, f, rev) catch |e| {
                self.items.* = taken;
                return e;
            };
            @memcpy(taken.items, sorted.items.items);
            return self.sortPut(taken);
        }
        /// The items, out of the list while it is sorted: what the key
        /// function sees is an empty list, as in CPython (`sortPut`).
        fn sortTake(self: *__ZSelf) std.ArrayList(__ZE) {
            const taken = self.items.*;
            self.items.* = .empty;
            return taken;
        }
        /// The sorted items back in the list; Python's ValueError when it
        /// was given items meanwhile (they are dropped).
        fn sortPut(self: *__ZSelf, taken: std.ArrayList(__ZE)) __zy_RErr!void {
            const modified = self.items.capacity != 0;
            self.items.* = taken;
            if (modified) return __zy_raise(__ZY_VALUE_ERROR, "list modified during sort");
        }
        fn reverse(self: *__ZSelf) void { std.mem.reverse(__ZE, self.items.items); }
        inline fn get(self: *const __ZSelf, i: i64) __ZE {
            const sl = self.items.items;
            const u: u64 = @bitCast(i);
            if (u < sl.len) return sl[@intCast(u)];
            return self.getSlow(i);
        }
        noinline fn getSlow(self: *const __ZSelf, i: i64) __ZE {
            @branchHint(.cold);
            const n: i64 = @intCast(self.items.items.len);
            const idx = i + n;
            if (idx < 0 or idx >= n) {
                __zy_raise(__ZY_INDEX_ERROR, self.errText("index")) catch {};
                __zy_unhandled();
            }
            return self.items.items[@intCast(idx)];
        }
        inline fn set(self: *__ZSelf, i: i64, v_in: anytype) void {
            const v = __zy_conv_as(__ZE, v_in);
            const sl = self.items.items;
            const u: u64 = @bitCast(i);
            if (u < sl.len) {
                sl[@intCast(u)] = v;
                return;
            }
            self.setSlow(i, v);
        }
        noinline fn setSlow(self: *__ZSelf, i: i64, v: __ZE) void {
            @branchHint(.cold);
            const n: i64 = @intCast(self.items.items.len);
            const idx = i + n;
            if (idx < 0 or idx >= n) {
                __zy_raise(__ZY_INDEX_ERROR, self.errText("assign")) catch {};
                __zy_unhandled();
            }
            self.items.items[@intCast(idx)] = v;
        }
        // Las formas capturables: el compilador las usa solo cuando algún
        // `except` del programa puede recoger la excepción; si no, la de
        // arriba, que no tiene coste en el camino normal.
        fn getTry(self: *const __ZSelf, i: i64) __zy_RErr!__ZE {
            var idx = i;
            const n: i64 = @intCast(self.items.items.len);
            if (idx < 0) idx += n;
            if (idx < 0 or idx >= n) return __zy_raise(__ZY_INDEX_ERROR, self.errText("index"));
            return self.items.items[@intCast(idx)];
        }
        fn setTry(self: *__ZSelf, i: i64, v_in: anytype) __zy_RErr!void {
            const v = __zy_conv_as(__ZE, v_in);
            var idx = i;
            const n: i64 = @intCast(self.items.items.len);
            if (idx < 0) idx += n;
            if (idx < 0 or idx >= n) return __zy_raise(__ZY_INDEX_ERROR, self.errText("assign"));
            self.items.items[@intCast(idx)] = v;
        }
        fn popTry(self: *__ZSelf) __zy_RErr!__ZE {
            const v = self.items.pop() orelse return __zy_raise(__ZY_INDEX_ERROR, self.errText("pop"));
            self.scrub(self.items.items.len, self.items.items.len + 1);
            return v;
        }
        fn popAtTry(self: *__ZSelf, i_in: anytype) __zy_RErr!__ZE {
            var idx = try __zy_ssize_try(i_in);
            const n: i64 = @intCast(self.items.items.len);
            if (idx < 0) idx += n;
            if (n == 0) return __zy_raise(__ZY_INDEX_ERROR, self.errText("pop"));
            if (idx < 0 or idx >= n) return __zy_raise(__ZY_INDEX_ERROR, "pop index out of range");
            const v = self.items.orderedRemove(@intCast(idx));
            self.scrub(self.items.items.len, self.items.items.len + 1);
            return v;
        }
        fn removeTry(self: *__ZSelf, v: __ZE) __zy_RErr!void {
            for (self.items.items, 0..) |e, i| {
                if (__zy_keyEql(e, v)) {
                    _ = self.items.orderedRemove(i);
                    self.scrub(self.items.items.len, self.items.items.len + 1);
                    return;
                }
            }
            return __zy_raise(__ZY_VALUE_ERROR, self.errText("remove"));
        }
        fn indexTry(self: *const __ZSelf, v: __ZE) __zy_RErr!ZyInt {
            for (self.items.items, 0..) |e, i| {
                if (__zy_keyEql(e, v)) return ZyInt.fromI64(@intCast(i));
            }
            return __zy_raise(__ZY_VALUE_ERROR, self.errText("index_of"));
        }
        /// `xs.index(v, start[, stop])`: the first one from `start` up to
        /// `stop`, both as a slice's bounds (negative from the end; `stop`
        /// null: the end).
        fn indexIn(self: *const __ZSelf, v: __ZE, start: anytype, stop: anytype) ZyInt {
            return self.indexInTry(v, start, stop) catch __zy_unhandled();
        }
        fn indexInTry(self: *const __ZSelf, v: __ZE, start: anytype, stop: anytype) __zy_RErr!ZyInt {
            const n: i64 = @intCast(self.items.items.len);
            var lo = __zy_i64_of(start);
            var hi: i64 = if (comptime @TypeOf(stop) == @TypeOf(null)) n else __zy_i64_of(stop);
            if (lo < 0) lo = @max(lo + n, 0);
            if (hi < 0) hi = @max(hi + n, 0);
            hi = @min(hi, n);
            var i = lo;
            while (i < hi) : (i += 1) {
                if (__zy_keyEql(self.items.items[@intCast(i)], v)) return ZyInt.fromI64(i);
            }
            return __zy_raise(__ZY_VALUE_ERROR, self.errText("index_of"));
        }
        fn len(self: *const __ZSelf) i64 { return @intCast(self.items.items.len); }
        fn slice(self: *const __ZSelf) []__ZE { return self.items.items; }
    };
}


/// `x op= v` on a list (a deque too), dict, set or bytearray: Python's
/// in-place operator (`__iadd__`, `__imul__`, `__ior__`, `__isub__`,
/// `__iand__`, `__ixor__`). The object itself changes, so every name,
/// element and attribute that holds it sees the change, and it is what the
/// statement stores back. A frozenset has none: Python falls back to
/// `x = x op v`, a new set.
fn __zy_inplace(comptime op: u8, x: anytype, v: anytype) @TypeOf(x.*) {
    const T = @TypeOf(x.*);
    if (comptime T == ZyBytearray) {
        if (op == '+') x.extend(v) else x.imul(v);
    } else if (comptime @hasDecl(T, "__zy_list_elem")) {
        // `xs += it` takes any iterable: a list's (or a dynamic value's)
        // items as they are, any other's as `list(it)` gives them.
        const V = @TypeOf(v);
        if (op == '*') {
            x.imul(v);
        } else if (comptime V == ZyAny or (@typeInfo(V) == .@"struct" and @hasDecl(V, "__zy_list_elem"))) {
            x.extend(v);
        } else x.extend(__zy_list_copy(T.ElemT, v));
    } else if (comptime @hasField(T, "frozen")) {
        if (x.frozen) return switch (op) {
            '|' => x.@"union"(v),
            '-' => x.difference(v),
            '&' => x.intersection(v),
            else => x.symmetric_difference(v),
        };
        switch (op) {
            '|' => x.update(v),
            '-' => x.difference_update(v),
            '&' => x.intersection_update(v),
            else => x.symmetric_difference_update(v),
        }
    } else if (op == '|' and (comptime @TypeOf(v) != T)) {
        x.update(v);
    } else if (op == '|' and x.hidx.mode != __ZyDictMode.counter) {
        x.update(v);
    } else {
        // A Counter's `+=`, `-=`, `&=`, `|=`: only the positive counts stay.
        const r = x.ctrBin(v, op);
        x.items.* = r.items.*;
        x.hidx.takeIndex(r.hidx);
    }
    return x.*;
}
