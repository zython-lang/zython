// ---- runtime/11_dict.zig ----
fn ZyDict(comptime __ZK: type, comptime __ZV: type) type {
    return struct {
        const __ZSelf = @This();
        const __ZEntry = struct { key: __ZK, value: __ZV, used: bool = false };
        fn entryKey(e: *const __ZEntry) __ZK { return e.key; }
        fn entryLive(e: *const __ZEntry) bool { return e.used; }
        const __ZIndex = __ZyKeyIndex(__ZEntry, __ZK, entryKey);
        // The entries live on the heap and the header is a reference, so
        // `d2 = d` aliases the same dict, as in Python.
        items: *std.ArrayList(__ZEntry),
        hidx: *__ZIndex,
        fn init() __ZSelf {
            const p = __zy_pool_create(std.ArrayList(__ZEntry));
            p.* = .empty;
            return .{ .items = p, .hidx = __ZIndex.create() };
        }
        const __ZY_SMALL_DICT: usize = 8;
        inline fn findIdx(self: *const __ZSelf, key: __ZK) ?usize {
            if (comptime __zy_hashable(__ZK)) {
                if (self.hidx.map.size != 0) return self.hidx.find(self.items.items, key);
            }
            for (self.items.items, 0..) |e, i| {
                if (e.used and __zy_keyEql(e.key, key)) return i;
            }
            return null;
        }
        /// Ensure `OrderedDict` linked-list arrays match `items.len` (lazily
        /// initialized when `mode` was set to `.ordered` after construction).
        fn ordSync(self: *__ZSelf) void {
            const h = self.hidx;
            const n = self.items.items.len;
            if (h.ord_next.items.len == n) return;
            const ua = __zy_alloc_for(u32);
            h.ord_prev.clearRetainingCapacity();
            h.ord_next.clearRetainingCapacity();
            h.ord_free.clearRetainingCapacity();
            h.ord_prev.resize(ua, n) catch @panic("MemoryError");
            h.ord_next.resize(ua, n) catch @panic("MemoryError");
            h.ord_head = __ZY_ORD_NONE;
            h.ord_tail = __ZY_ORD_NONE;
            for (self.items.items, 0..) |e, idx| {
                const i: u32 = @intCast(idx);
                if (!e.used) {
                    h.ord_prev.items[i] = __ZY_ORD_NONE;
                    h.ord_next.items[i] = __ZY_ORD_NONE;
                    h.ord_free.append(ua, i) catch @panic("MemoryError");
                    continue;
                }
                h.ord_prev.items[i] = h.ord_tail;
                h.ord_next.items[i] = __ZY_ORD_NONE;
                if (h.ord_tail != __ZY_ORD_NONE) {
                    h.ord_next.items[h.ord_tail] = i;
                } else {
                    h.ord_head = i;
                }
                h.ord_tail = i;
            }
        }
        inline fn ordUnlink(self: *__ZSelf, i: u32) void {
            const h = self.hidx;
            const p = h.ord_prev.items[i];
            const nx = h.ord_next.items[i];
            if (p != __ZY_ORD_NONE) h.ord_next.items[p] = nx else h.ord_head = nx;
            if (nx != __ZY_ORD_NONE) h.ord_prev.items[nx] = p else h.ord_tail = p;
            h.ord_prev.items[i] = __ZY_ORD_NONE;
            h.ord_next.items[i] = __ZY_ORD_NONE;
        }
        inline fn ordLinkTail(self: *__ZSelf, i: u32) void {
            const h = self.hidx;
            h.ord_prev.items[i] = h.ord_tail;
            h.ord_next.items[i] = __ZY_ORD_NONE;
            if (h.ord_tail != __ZY_ORD_NONE) h.ord_next.items[h.ord_tail] = i else h.ord_head = i;
            h.ord_tail = i;
        }
        inline fn ordLinkHead(self: *__ZSelf, i: u32) void {
            const h = self.hidx;
            h.ord_prev.items[i] = __ZY_ORD_NONE;
            h.ord_next.items[i] = h.ord_head;
            if (h.ord_head != __ZY_ORD_NONE) h.ord_prev.items[h.ord_head] = i else h.ord_tail = i;
            h.ord_head = i;
        }
        /// Forward or reverse entry iterator honoring `OrderedDict` recency order.
        const Iter = struct {
            items: []const __ZEntry,
            links: []const u32,
            cur: u32,
            ordered: bool,
            rev: bool,
            inline fn next(it: *Iter) ?__ZEntry {
                if (it.ordered) {
                    if (it.cur == __ZY_ORD_NONE) return null;
                    const e = it.items[it.cur];
                    it.cur = it.links[it.cur];
                    return e;
                }
                if (it.rev) {
                    while (it.cur > 0) {
                        it.cur -= 1;
                        if (it.items[it.cur].used) return it.items[it.cur];
                    }
                    return null;
                }
                while (it.cur < it.items.len) {
                    const e = it.items[it.cur];
                    it.cur += 1;
                    if (e.used) return e;
                }
                return null;
            }
        };
        inline fn iter(self: *const __ZSelf) Iter {
            const xs = self.items.items;
            if (self.hidx.mode == __ZyDictMode.ordered and self.hidx.ord_next.items.len == xs.len) {
                return .{ .items = xs, .links = self.hidx.ord_next.items, .cur = self.hidx.ord_head, .ordered = true, .rev = false };
            }
            return .{ .items = xs, .links = &.{}, .cur = 0, .ordered = false, .rev = false };
        }
        inline fn revIter(self: *const __ZSelf) Iter {
            const xs = self.items.items;
            if (self.hidx.mode == __ZyDictMode.ordered and self.hidx.ord_prev.items.len == xs.len) {
                return .{ .items = xs, .links = self.hidx.ord_prev.items, .cur = self.hidx.ord_tail, .ordered = true, .rev = true };
            }
            return .{ .items = xs, .links = &.{}, .cur = @intCast(xs.len), .ordered = false, .rev = true };
        }
        inline fn allocSlot(self: *__ZSelf, key: __ZK, value: __ZV) usize {
            if (self.hidx.mode == __ZyDictMode.ordered) {
                @branchHint(.cold);
                return self.allocSlotOrdered(key, value);
            }
            const al = self.items;
            const i = al.items.len;
            if (i < al.capacity) {
                al.items.ptr[i] = .{ .key = key, .value = value, .used = true };
                al.items.len = i + 1;
            } else {
                al.append(__zy_alloc_for(__ZEntry), .{ .key = key, .value = value, .used = true }) catch @panic("MemoryError");
            }
            return i;
        }
        noinline fn allocSlotOrdered(self: *__ZSelf, key: __ZK, value: __ZV) usize {
            @branchHint(.cold);
            self.ordSync();
            const h = self.hidx;
            if (h.ord_free.pop()) |slot_i| {
                self.items.items[slot_i] = .{ .key = key, .value = value, .used = true };
                h.dead -= 1;
                self.ordLinkTail(slot_i);
                return slot_i;
            }
            const ua = __zy_alloc_for(u32);
            const i = self.items.items.len;
            self.items.append(__zy_alloc_for(__ZEntry), .{ .key = key, .value = value, .used = true }) catch @panic("MemoryError");
            h.ord_prev.append(ua, __ZY_ORD_NONE) catch @panic("MemoryError");
            h.ord_next.append(ua, __ZY_ORD_NONE) catch @panic("MemoryError");
            self.ordLinkTail(@intCast(i));
            return i;
        }
        fn appendEntry(self: *__ZSelf, key: __ZK, value: __ZV) void {
            const i = self.allocSlot(key, value);
            if (comptime __zy_hashable(__ZK)) {
                if (self.hidx.map.size != 0) {
                    self.hidx.added(self.items.items, i);
                } else if (self.items.items.len > __ZY_SMALL_DICT or self.hidx.mode == __ZyDictMode.ordered) {
                    self.hidx.rebuild(self.items.items);
                }
            }
        }
        inline fn put(self: *__ZSelf, key_in: anytype, value_in: anytype) void {
            @setEvalBranchQuota(100000);
            const key = __zy_conv_as(__ZK, key_in);
            const value = __zy_conv_as(__ZV, value_in);
            // (Small dicts stay flat with no hash table until they exceed 8 entries.)
            if (comptime __zy_hashable(__ZK)) {
                if (self.hidx.map.size != 0) {
                    const h = __ZIndex.hashOf(key);
                    const gop = self.hidx.getOrPutSlot(self.items.items, key, h);
                    if (gop.found) {
                        self.items.items[gop.idx].value = value;
                        return;
                    }
                    const i = self.allocSlot(key, value);
                    self.hidx.finishPut(gop.slot_ptr, i, h);
                    return;
                }
                for (self.items.items) |*e| {
                    if (e.used and __zy_keyEql(e.key, key)) { e.value = value; return; }
                }
                const i = self.allocSlot(key, value);
                if (self.items.items.len > __ZY_SMALL_DICT or self.hidx.mode == __ZyDictMode.ordered) {
                    self.hidx.rebuild(self.items.items);
                }
                _ = i;
                return;
            }
            if (self.findIdx(key)) |i| { self.items.items[i].value = value; return; }
            self.appendEntry(key, value);
        }
        /// `key_in` as a key of the dict (`keyOf`); else, a dynamic value
        /// holding an object, the key it equals by Python's `==` (its
        /// `__eq__` takes another type: ElementTree's QName next to its
        /// text), entry by entry (a rare case).
        fn keyIn(self: *const __ZSelf, key_in: anytype) ?__ZK {
            if (keyOf(key_in)) |k| return k;
            const T = @TypeOf(key_in);
            if (comptime __ZK == ZyAny) return null;
            // Custom `__eq__` across distinct types (e.g. complex(1, 0) or
            // ElementTree QName against int/str keys): fall back to Python's
            // `==` entry by entry only when the key is a user object or dynamic
            // object (rare path; zero cost for normal mismatched scalars).
            if (comptime T == ZyAny) {
                if (key_in != .obj) return null;
                for (self.items.items) |e| if (e.used and ZyAny.eql(ZyAny.from(e.key), key_in)) return e.key;
                return null;
            }
            const is_user_obj = comptime (__zy_isObjPtr(T) and (@hasDecl(@typeInfo(T).pointer.child, "__zy_eq_m") or @hasDecl(@typeInfo(T).pointer.child, "__zy_binop_p"))) or
                (@typeInfo(T) == .@"struct" and (@hasDecl(T, "__zy_eq_m") or @hasDecl(T, "__zy_binop_p")));
            if (comptime is_user_obj) {
                const kv = ZyAny.from(key_in);
                for (self.items.items) |e| if (e.used and ZyAny.eql(ZyAny.from(e.key), kv)) return e.key;
            }
            return null;
        }
        /// A key of another type as one of the dict's: null when no key of
        /// type `__ZK` can equal `key` (numeric cross-types like 1.0 -> 1 are
        /// converted exactly; incompatible types return null -> KeyError/False
        /// at runtime and never fail Zig compilation).
        fn keyOf(key: anytype) ?__ZK {
            return __zy_key_as(__ZK, key);
        }
        inline fn get(self: *const __ZSelf, key_in: anytype) ?__ZV {
            const key = self.keyIn(key_in) orelse return null;
            if (self.findIdx(key)) |i| return self.items.items[i].value;
            return null;
        }
        inline fn contains(self: *const __ZSelf, key_in: anytype) bool {
            const key = self.keyIn(key_in) orelse return false;
            return self.findIdx(key) != null;
        }
        fn kill(self: *__ZSelf, i: usize) void {
            if (self.hidx.mode == __ZyDictMode.ordered) {
                self.ordSync();
                self.ordUnlink(@intCast(i));
                self.hidx.ord_free.append(__zy_alloc_for(u32), @intCast(i)) catch @panic("MemoryError");
            }
            self.items.items[i].used = false;
            if (comptime __zy_hashable(__ZK)) {
                if (self.hidx.map.size != 0) self.hidx.removedAt(i);
            }
            // (Its key and value cleared: the collector reads the whole
            // array, and would keep what they held alive.)
            if (comptime !__ZyGc.ptrFree(__ZEntry)) {
                @memset(std.mem.asBytes(&self.items.items[i].key), 0);
                @memset(std.mem.asBytes(&self.items.items[i].value), 0);
            }
            self.hidx.dead += 1;
            if (self.hidx.mode == __ZyDictMode.ordered) return;
            // Removed entries more than the live ones: the array without them,
            // as CPython's dict shrinks (a dict whose keys keep changing does
            // not grow without end, nor `len` and iteration with it).
            if (self.hidx.dead >= 16 and @as(usize, self.hidx.dead) * 2 > self.items.items.len) self.compact();
        }
        /// The live entries, in order, at the front; the index rebuilt.
        fn compact(self: *__ZSelf) void {
            const xs = self.items.items;
            // (The hashes of the keys move along with their entries.)
            const hs = self.hidx.hs.items;
            const with_hs = comptime __zy_hashable(__ZK);
            const aligned = with_hs and self.hidx.map.size != 0 and hs.len == xs.len;
            var w: usize = 0;
            for (xs, 0..) |e, r| {
                if (!e.used) continue;
                xs[w] = e;
                if (aligned) hs[w] = hs[r];
                w += 1;
            }
            const old = xs.len;
            self.items.shrinkRetainingCapacity(w);
            if (comptime !__ZyGc.ptrFree(__ZEntry)) @memset(std.mem.sliceAsBytes(self.items.allocatedSlice()[w..old]), 0);
            self.hidx.dead = 0;
            self.hidx.first = 0;
            if (comptime __zy_hashable(__ZK)) {
                if (self.hidx.map.size != 0) {
                    if (aligned) self.hidx.reindex(w) else self.hidx.rebuild(self.items.items);
                }
            }
        }
        fn pop(self: *__ZSelf, key_in: anytype) ?__ZV {
            const key = self.keyIn(key_in) orelse return null;
            if (self.findIdx(key)) |i| {
                const v = self.items.items[i].value;
                self.kill(i);
                return v;
            }
            return null;
        }
        /// `d.pop(k)` sin valor por omisión: KeyError si falta.
        fn popKey(self: *__ZSelf, key_in: anytype) __ZV {
            const key = self.keyIn(key_in) orelse __zy_key_panic(key_in);
            return self.pop(key) orelse __zy_key_panic(key);
        }
        fn popKeyTry(self: *__ZSelf, key_in: anytype) __zy_RErr!__ZV {
            const key = self.keyIn(key_in) orelse return __zy_key_raise(key_in);
            return self.pop(key) orelse __zy_key_raise(key);
        }
        fn getTry(self: *const __ZSelf, key_in: anytype) __zy_RErr!__ZV {
            const key = self.keyIn(key_in) orelse {
                if (self.hidx.mode == __ZyDictMode.counter) return ctrZero();
                return __zy_key_raise(key_in);
            };
            if (self.findIdx(key)) |i| return self.items.items[i].value;
            if (self.hidx.mode != 0 and self.hidx.mode != __ZyDictMode.ordered) return (try @constCast(self).missing(key, false)).*;
            return __zy_key_raise(key);
        }
        inline fn getOrKeyError(self: *const __ZSelf, key_in: anytype) __ZV {
            const key = self.keyIn(key_in) orelse {
                if (self.hidx.mode == __ZyDictMode.counter) return ctrZero();
                __zy_key_panic(key_in);
            };
            if (self.findIdx(key)) |i| return self.items.items[i].value;
            if (self.hidx.mode != 0) return (@constCast(self).missing(key, false) catch __zy_unhandled()).*;
            __zy_key_panic(key);
        }
        /// La clave que falta en un `defaultdict` (se crea con la fábrica y se
        /// guarda) o en un `Counter` (vale 0; solo se guarda si se escribe).
        /// What the factory raises comes out (`d[k]` raises it).
        fn missing(self: *__ZSelf, key: __ZK, write: bool) __zy_RErr!*__ZV {
            const mode = self.hidx.mode;
            if (mode == __ZyDictMode.counter and !write) {
                const S = struct { var zero: __ZV = undefined; };
                S.zero = ctrZero();
                return &S.zero;
            }
            if (mode == __ZyDictMode.ordered or mode == 0) __zy_key_panic(key);
            var v: __ZV = if (self.hidx.dflt_box) |b| __zy_conv_as(__ZV, try b(self.hidx.dflt)) else if (self.hidx.dflt) |f| try @as(*const fn () __zy_RErr!__ZV, @ptrCast(@alignCast(f)))() else __zy_dd_value(__ZV, mode);
            // `defaultdict(Counter)`: each new value a Counter (0 for a key
            // it lacks).
            if (comptime @typeInfo(__ZV) == .@"struct" and @hasField(__ZV, "hidx")) {
                if (mode == __ZyDictMode.dd_counter) v.hidx.mode = __ZyDictMode.counter;
            }
            const i = self.allocSlot(key, v);
            if (comptime __zy_hashable(__ZK)) {
                if (self.hidx.map.size != 0) {
                    self.hidx.added(self.items.items, i);
                } else if (self.items.items.len > __ZY_SMALL_DICT or self.hidx.mode == __ZyDictMode.ordered) {
                    self.hidx.rebuild(self.items.items);
                }
            }
            return &self.items.items[i].value;
        }
        fn deleteTry(self: *__ZSelf, key_in: anytype) __zy_RErr!void {
            const key = self.keyIn(key_in) orelse return __zy_key_raise(key_in);
            if (self.findIdx(key)) |i| { self.kill(i); return; }
            return __zy_key_raise(key);
        }
        fn slotTry(self: *__ZSelf, key_in: anytype) __zy_RErr!*__ZV {
            const key = self.keyIn(key_in) orelse return __zy_key_raise(key_in);
            if (self.findIdx(key)) |i| return &self.items.items[i].value;
            if (self.hidx.mode != 0 and self.hidx.mode != __ZyDictMode.ordered) return self.missing(key, true);
            return __zy_key_raise(key);
        }
        fn popitemTry(self: *__ZSelf) __zy_RErr!struct { __ZK, __ZV } {
            if (self.len() == 0) return __zy_key_raise_msg("popitem(): dictionary is empty");
            return self.popitem();
        }
        /// Pointer to the value of `key`, inserting `default` when absent: one
        /// lookup for `d[k] = d.get(k, default) op x`. The pointer is used
        /// immediately, before any other operation on the dict.
        fn slotOr(self: *__ZSelf, key_in: anytype, default_in: anytype) *__ZV {
            const key = __zy_conv_as(__ZK, key_in);
            const default = __zy_conv_as(__ZV, default_in);
            if (comptime __zy_hashable(__ZK)) {
                if (self.hidx.map.size != 0) {
                    const h = __ZIndex.hashOf(key);
                    const gop = self.hidx.getOrPutSlot(self.items.items, key, h);
                    if (gop.found) return &self.items.items[gop.idx].value;
                    const i = self.allocSlot(key, default);
                    self.hidx.finishPut(gop.slot_ptr, i, h);
                    return &self.items.items[i].value;
                }
            }
            if (self.findIdx(key)) |i| return &self.items.items[i].value;
            const i = self.allocSlot(key, default);
            if (comptime __zy_hashable(__ZK)) {
                if (self.items.items.len > __ZY_SMALL_DICT or self.hidx.mode == __ZyDictMode.ordered) {
                    self.hidx.rebuild(self.items.items);
                }
            }
            return &self.items.items[i].value;
        }
        /// Pointer to the value of an existing `key` (KeyError otherwise):
        /// one lookup for `d[k] op= x`.
        fn slot(self: *__ZSelf, key_in: anytype) *__ZV {
            const key = self.keyIn(key_in) orelse __zy_key_panic(key_in);
            if (self.findIdx(key)) |i| return &self.items.items[i].value;
            if (self.hidx.mode != 0 and self.hidx.mode != __ZyDictMode.ordered) return self.missing(key, true) catch __zy_unhandled();
            __zy_key_panic(key);
        }
        // `del d[k]`: remove the entry, panicking with KeyError when absent
        // (matches Python, which raises KeyError on a missing key).
        fn delete(self: *__ZSelf, key_in: anytype) void {
            const key = self.keyIn(key_in) orelse __zy_key_panic(key_in);
            if (self.findIdx(key)) |i| { self.kill(i); return; }
            __zy_key_panic(key);
        }
        // `d.setdefault(k, default)`: return the existing value for `k`, or
        // insert `default` and return it when `k` is absent.
        fn setdefault(self: *__ZSelf, key_in: anytype, default_in: anytype) __ZV {
            const key = __zy_conv_as(__ZK, key_in);
            const default = __zy_conv_as(__ZV, default_in);
            if (self.findIdx(key)) |i| return self.items.items[i].value;
            self.appendEntry(key, default);
            return default;
        }
        /// `d.__ior__(other)`: `d |= other` by name (`__zy_inplace`).
        fn __ior__(self: *__ZSelf, v: anytype) __ZSelf { return __zy_inplace('|', self, v); }
        // `d.update(other)`: copy every live entry of `other` into `self`,
        // overwriting existing keys (Python's dict.update semantics).
        fn update(self: *__ZSelf, other: anytype) void {
            self.updateTry(other) catch __zy_unhandled();
        }
        /// `d.update(m)`: a mapping's entries, or an iterable's `(key,
        /// value)` pairs, each of length 2 (CPython's ValueError / TypeError).
        fn updateTry(self: *__ZSelf, other: anytype) __zy_RErr!void {
            const T = @TypeOf(other);
            if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one and @typeInfo(@typeInfo(T).pointer.child) == .@"struct") return self.updateTry(other.*);
            // One that may be None (`self.snapshot = None` first): what it
            // holds; None is no iterable.
            if (comptime @typeInfo(T) == .optional) {
                if (other) |v| return self.updateTry(v);
                return __zy_raise(__ZY_TYPE_ERROR, "'NoneType' object is not iterable");
            }
            // Un `Counter` suma: cuenta los elementos de un iterable o suma
            // los valores de otro dict.
            if (self.hidx.mode == __ZyDictMode.counter) return self.ctrFeed(other, true);
            // A dynamic value (`**kw` passed on as `Any`): its dict's
            // entries, or its `(key, value)` pairs.
            if (comptime T == ZyAny) {
                const o = other.builtinValue();
                if (o == .dict) {
                    var dit = o.asDict().iter();
                    while (dit.next()) |e| self.put(__zy_conv_as(__ZK, e.key), __zy_conv_as(__ZV, e.value));
                    return;
                }
                if (!(o == .list or o == .tuple or o == .set or o == .str)) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object is not iterable", .{__zy_type_repr_name(__zy_dyn_typename(o))}) catch "TypeError");
                for (o.iterSlice(), 0..) |e, i| try self.putPair(e, i);
                return;
            }
            if (comptime !(@typeInfo(T) == .@"struct" and @hasDecl(T, "keysList"))) {
                // `d.update([(k, v), ...])`: pares.
                const E = __zy_ElemOf(T);
                const xs = __zy_as_slice(other);
                if (comptime @typeInfo(E) == .@"struct" and @typeInfo(E).@"struct".is_tuple) {
                    const n = @typeInfo(E).@"struct".fields.len;
                    if (comptime n == 2) {
                        for (xs) |e| self.put(e[0], e[1]);
                    } else if (xs.len > 0) return pairLenError(0, n);
                    return;
                }
                for (xs, 0..) |e, i| try self.putPair(e, i);
                return;
            }
            var oit = other.iter();
            while (oit.next()) |e| self.put(e.key, e.value);
        }
        fn pairLenError(i: usize, n: usize) __zy_RErr {
            return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "dictionary update sequence element #{d} has length {d}; 2 is required", .{ i, n }) catch "ValueError");
        }
        /// One item `e` (the `i`-th) of `d.update(items)`: a sequence of two.
        fn putPair(self: *__ZSelf, e: anytype, i: usize) __zy_RErr!void {
            const E = @TypeOf(e);
            if (comptime E == ZyAny) {
                const v = e.builtinValue();
                // (Any iterable of two: a set, a string of two characters.)
                if (!(v == .list or v == .tuple or v == .str or v == .set or v == .dict)) return self.notIterable(__zy_type_repr_name(__zy_dyn_typename(v)));
                const kv = v.iterSlice();
                if (kv.len != 2) return pairLenError(i, kv.len);
                return self.put(__zy_conv_as(__ZK, kv[0]), __zy_conv_as(__ZV, kv[1]));
            }
            if (comptime @typeInfo(E) == .@"struct" and @hasField(E, "items") and @hasDecl(E, "append")) {
                const kv = e.items.items;
                if (kv.len != 2) return pairLenError(i, kv.len);
                return self.put(__zy_conv_as(__ZK, kv[0]), __zy_conv_as(__ZV, kv[1]));
            }
            // A string of two characters is a pair of them.
            if (comptime isStringType(E)) {
                var it = (std.unicode.Utf8View.init(e) catch return pairLenError(i, e.len)).iterator();
                const k = it.nextCodepointSlice() orelse return pairLenError(i, 0);
                const val = it.nextCodepointSlice() orelse return pairLenError(i, 1);
                if (it.i != e.len) return pairLenError(i, std.unicode.utf8CountCodepoints(e) catch e.len);
                return self.put(__zy_conv_as(__ZK, k), __zy_conv_as(__ZV, val));
            }
            return self.notIterable(__zy_pct_tname(e));
        }
        /// An item of `update` that is no iterable: CPython's words, an
        /// OrderedDict's naming its type.
        fn notIterable(self: *const __ZSelf, tname: []const u8) __zy_RErr {
            if (self.hidx.mode == __ZyDictMode.ordered) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object is not iterable", .{tname}) catch "TypeError");
            return __zy_raise(__ZY_TYPE_ERROR, "object is not iterable");
        }
        // ── Counter ──
        fn ctrAdd(self: *__ZSelf, k: __ZK, d: __ZV, plus: bool) void {
            const p = self.slotOr(k, ctrZero());
            if (comptime __ZV == ZyInt) {
                p.* = if (plus) p.*.add(d) else p.*.sub(d);
            } else if (comptime @typeInfo(__ZV) == .int or @typeInfo(__ZV) == .float) {
                p.* = if (plus) p.* + d else p.* - d;
            } else if (comptime __ZV == ZyAny) {
                // (Counts of any type: Python's `+` / `-` on them.)
                p.* = if (plus) ZyAny.arith(p.*, d, '+') else ZyAny.arith(p.*, d, '-');
            }
        }
        /// A count that is not there: 0 (of the counts' type).
        fn ctrZero() __ZV {
            if (comptime __ZV == ZyAny) return ZyAny.from(ZyInt.fromI64(0));
            return __zy_zero_of(__ZV);
        }
        fn ctrOne() __ZV {
            if (comptime __ZV == ZyInt) return ZyInt.fromI64(1);
            if (comptime @typeInfo(__ZV) == .int or @typeInfo(__ZV) == .float) return 1;
            if (comptime __ZV == ZyAny) return ZyAny.from(ZyInt.fromI64(1));
            return __zy_zero_of(__ZV);
        }
        /// `Counter.update(x)` (plus) / `subtract(x)`.
        fn ctrFeed(self: *__ZSelf, other: anytype, plus: bool) void {
            const T = @TypeOf(other);
            if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one and @typeInfo(@typeInfo(T).pointer.child) == .@"struct") return self.ctrFeed(other.*, plus);
            // A value of any type: a mapping's counts, else its items.
            if (comptime T == ZyAny) {
                const o = other.builtinValue();
                if (o == .dict) {
                    for (o.asDict().items.items) |e| if (e.used) self.ctrAdd(__zy_conv_as(__ZK, e.key), __zy_conv_as(__ZV, e.value), plus);
                } else for (o.iterSlice()) |k| self.ctrAdd(__zy_conv_as(__ZK, k), ctrOne(), plus);
                return;
            }
            // A mapping: its counts, as this counter's types.
            if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "keysList")) {
                for (other.items.items) |e| { if (e.used) self.ctrAdd(__zy_conv_as(__ZK, e.key), __zy_conv_as(__ZV, e.value), plus); }
                return;
            }
            for (__zy_as_slice(other)) |k| self.ctrAdd(__zy_conv_as(__ZK, k), ctrOne(), plus);
        }
        fn subtract(self: *__ZSelf, other: anytype) void {
            self.ctrFeed(other, false);
        }
        fn ctrLess(_: void, a: struct { __ZK, __ZV }, b: struct { __ZK, __ZV }) bool {
            return __zy_deep_cmp(b[1], a[1]) == .lt;
        }
        /// `most_common(n)`: pares (clave, cuenta), de mayor a menor; en un
        /// empate, en el orden en que aparecieron.
        fn most_common(self: *const __ZSelf, n: ?i64) ZyList(struct { __ZK, __ZV }) {
            var out = ZyList(struct { __ZK, __ZV }).init();
            for (self.items.items) |e| { if (e.used) out.append(.{ e.key, e.value }); }
            std.sort.block(struct { __ZK, __ZV }, out.items.items, {}, ctrLess);
            if (n) |k| {
                const kk: usize = if (k < 0) 0 else @intCast(k);
                if (kk < out.items.items.len) out.items.shrinkRetainingCapacity(kk);
            }
            return out;
        }
        /// `elements()`: cada clave tantas veces como su cuenta.
        fn elements(self: *const __ZSelf) ZyList(__ZK) {
            var out = ZyList(__ZK).init();
            for (self.items.items) |e| {
                if (!e.used) continue;
                const n: i64 = if (comptime __ZV == ZyInt) e.value.toI64() else if (comptime @typeInfo(__ZV) == .int) @intCast(e.value) else if (comptime __ZV == ZyAny) e.value.asI64() else 0;
                var i: i64 = 0;
                while (i < n) : (i += 1) out.append(e.key);
            }
            return out;
        }
        fn total(self: *const __ZSelf) __ZV {
            var t: __ZV = ctrZero();
            for (self.items.items) |e| {
                if (!e.used) continue;
                if (comptime __ZV == ZyInt) t = t.add(e.value) else if (comptime @typeInfo(__ZV) == .int or @typeInfo(__ZV) == .float) t += e.value else if (comptime __ZV == ZyAny) t = ZyAny.arith(t, e.value, '+');
            }
            return t;
        }
        /// `c1 + c2`, `c1 - c2`, `c1 | c2`, `c1 & c2` de dos Counter: solo
        /// quedan las cuentas positivas.
        fn ctrBin(self: *const __ZSelf, other: __ZSelf, comptime op: u8) __ZSelf {
            var out = __ZSelf.init();
            out.hidx.mode = __ZyDictMode.counter;
            const Z = __zy_zero_of(__ZV);
            for (self.items.items) |e| {
                if (!e.used) continue;
                const o = if (other.findIdx(e.key)) |j| other.items.items[j].value else Z;
                const v = switch (op) {
                    '+' => __zy_ctr_num(e.value, o, '+'),
                    '-' => __zy_ctr_num(e.value, o, '-'),
                    '|' => if (__zy_deep_cmp(e.value, o) == .lt) o else e.value,
                    else => if (__zy_deep_cmp(e.value, o) == .lt) e.value else o,
                };
                if (__zy_deep_cmp(v, Z) == .gt) out.put(e.key, v);
            }
            if (op == '+' or op == '|') {
                for (other.items.items) |e| {
                    if (!e.used or self.findIdx(e.key) != null) continue;
                    if (__zy_deep_cmp(e.value, Z) == .gt) out.put(e.key, e.value);
                }
            }
            return out;
        }
        /// The name of its type in a message (`Counter`, `dict`).
        fn pyTypeName(self: *const __ZSelf) []const u8 {
            return switch (self.hidx.mode) {
                0 => "dict",
                __ZyDictMode.counter => "Counter",
                __ZyDictMode.ordered => "collections.OrderedDict",
                else => "collections.defaultdict",
            };
        }
        /// Every count of this Counter `<=` (or `==`) the other's, a missing
        /// one zero, over the keys of both.
        fn ctrLe(self: *const __ZSelf, other: anytype, comptime eq: bool) bool {
            const Z = ctrZero();
            for (self.items.items) |e| {
                if (!e.used) continue;
                const c = if (@constCast(&other).get(e.key)) |o| __zy_deep_cmp(e.value, o) else __zy_deep_cmp(e.value, Z);
                if (if (eq) c != .eq else c == .gt) return false;
            }
            for (other.items.items) |e| {
                if (!e.used or self.get(e.key) != null) continue;
                const c = __zy_deep_cmp(Z, e.value);
                if (if (eq) c != .eq else c == .gt) return false;
            }
            return true;
        }
        /// `c1 < c2`... of two Counters (multiset inclusion); of any other
        /// dicts, the TypeError.
        fn ctrCmpTry(self: *const __ZSelf, other: anytype, comptime op: []const u8) __zy_RErr!bool {
            if (self.hidx.mode != __ZyDictMode.counter or other.hidx.mode != __ZyDictMode.counter)
                return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'" ++ op ++ "' not supported between instances of '{s}' and '{s}'", .{ self.pyTypeName(), other.pyTypeName() }) catch "TypeError");
            const le = self.ctrLe(other, false);
            const ge = other.ctrLe(self.*, false);
            return if (comptime std.mem.eql(u8, op, "<=")) le else if (comptime std.mem.eql(u8, op, ">=")) ge else if (comptime std.mem.eql(u8, op, "<")) le and !ge else ge and !le;
        }
        /// `c1 + c2`, `-`, `&` of two Counters; of any other dicts, the
        /// TypeError.
        fn ctrBinTry(self: *const __ZSelf, other: __ZSelf, comptime op: u8) __zy_RErr!__ZSelf {
            if (self.hidx.mode != __ZyDictMode.counter or other.hidx.mode != __ZyDictMode.counter)
                return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "unsupported operand type(s) for {c}: '{s}' and '{s}'", .{ op, self.pyTypeName(), other.pyTypeName() }) catch "TypeError");
            return self.ctrBin(other, op);
        }
        /// `+c` / `-c` of a Counter: the positive counts (of `-c`, of the
        /// negated ones); any other dict has no unary operator.
        fn ctrUnaryTry(self: *const __ZSelf, comptime op: u8) __zy_RErr!__ZSelf {
            if (self.hidx.mode != __ZyDictMode.counter) {
                const tn = switch (self.hidx.mode) {
                    0 => "dict",
                    __ZyDictMode.ordered => "collections.OrderedDict",
                    else => "collections.defaultdict",
                };
                return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "bad operand type for unary {c}: '{s}'", .{ op, tn }) catch "TypeError");
            }
            var out = __ZSelf.init();
            out.hidx.mode = __ZyDictMode.counter;
            const Z = ctrZero();
            for (self.items.items) |e| {
                if (!e.used) continue;
                const v = if (comptime op == '-') (if (comptime __ZV == ZyAny) ZyAny.arith(Z, e.value, '-') else __zy_ctr_num(Z, e.value, '-')) else e.value;
                if (__zy_deep_cmp(v, Z) == .gt) out.put(e.key, v);
            }
            return out;
        }
        // ── OrderedDict ──
        /// `move_to_end(k, last=True)`: O(1) recency move on the doubly-linked list.
        fn move_to_end(self: *__ZSelf, key_in: anytype, last: bool) void {
            const key = self.keyIn(key_in) orelse __zy_key_panic(key_in);
            const i = self.findIdx(key) orelse __zy_key_panic(key);
            if (self.hidx.mode == __ZyDictMode.ordered) {
                self.ordSync();
                const idx: u32 = @intCast(i);
                if (last and self.hidx.ord_tail == idx) return;
                if (!last and self.hidx.ord_head == idx) return;
                self.ordUnlink(idx);
                if (last) self.ordLinkTail(idx) else self.ordLinkHead(idx);
                return;
            }
            const e = self.items.items[i];
            self.kill(i);
            if (last) {
                self.appendEntry(e.key, e.value);
                return;
            }
            var rest = std.ArrayList(__ZEntry).empty;
            for (self.items.items) |x| { if (x.used) rest.append(__zy_coll_alloc(), x) catch @panic("MemoryError"); }
            self.items.clearRetainingCapacity();
            self.hidx.clearIdx();
            self.hidx.dead = 0;
            self.hidx.first = 0;
            self.appendEntry(e.key, e.value);
            for (rest.items) |x| self.appendEntry(x.key, x.value);
        }
        /// `popitem(last=False)`: el primero en entrar.
        fn popitemFirst(self: *__ZSelf) struct { __ZK, __ZV } {
            if (self.hidx.mode == __ZyDictMode.ordered) {
                self.ordSync();
                const head = self.hidx.ord_head;
                if (head == __ZY_ORD_NONE) @panic("KeyError: 'dictionary is empty'");
                const e = self.items.items[head];
                self.kill(head);
                return .{ e.key, e.value };
            }
            // (From the first entry that may be live: the removed ones
            // before it are not gone through again at each call.)
            const from: usize = @min(self.hidx.first, self.items.items.len);
            for (self.items.items[from..], from..) |e, i| {
                if (e.used) {
                    self.hidx.first = @intCast(i + 1);
                    self.kill(i);
                    return .{ e.key, e.value };
                }
            }
            @panic("KeyError: 'dictionary is empty'");
        }
        fn popitemLast(self: *__ZSelf, last: bool) struct { __ZK, __ZV } {
            return if (last) self.popitem() else self.popitemFirst();
        }
        // `d.popitem()`: remove and return the last inserted live entry as a
        // 2-tuple {key, value}. Raises KeyError on an empty dict (Python 3.7+
        // pops in LIFO insertion order).
        fn popitem(self: *__ZSelf) struct { __ZK, __ZV } {
            if (self.hidx.mode == __ZyDictMode.ordered) {
                self.ordSync();
                const tail = self.hidx.ord_tail;
                if (tail == __ZY_ORD_NONE) @panic("KeyError: 'popitem(): dictionary is empty'");
                const e = self.items.items[tail];
                self.kill(tail);
                return .{ e.key, e.value };
            }
            var i: usize = self.items.items.len;
            while (i > 0) {
                i -= 1;
                if (self.items.items[i].used) {
                    const e = self.items.items[i];
                    self.kill(i);
                    return .{ e.key, e.value };
                }
            }
            @panic("KeyError: 'popitem(): dictionary is empty'");
        }
        // `d.clear()`: drop every entry.
        fn clear(self: *__ZSelf) void {
            const old = self.items.items.len;
            self.items.clearRetainingCapacity();
            if (comptime !__ZyGc.ptrFree(__ZEntry)) @memset(std.mem.sliceAsBytes(self.items.allocatedSlice()[0..old]), 0);
            self.hidx.dead = 0;
            self.hidx.first = 0;
            self.hidx.clearIdx();
        }
        // `d.copy()`: a shallow copy carrying the same live entries.
        /// `dict(d)`: un dict normal, aunque `d` sea un Counter o un defaultdict.
        fn plainCopy(self: *const __ZSelf) __ZSelf {
            var out = __ZSelf.init();
            var it = self.iter();
            while (it.next()) |e| out.put(e.key, e.value);
            return out;
        }
        fn copy(self: *const __ZSelf) __ZSelf {
            var out = __ZSelf.init();
            out.hidx.mode = self.hidx.mode;
            out.hidx.dflt = self.hidx.dflt;
            out.hidx.dflt_box = self.hidx.dflt_box;
            var it = self.iter();
            while (it.next()) |e| out.put(e.key, e.value);
            return out;
        }
        // `__getitem__` for `d[k]`: return the value or panic KeyError.
        fn index(self: *const __ZSelf, key_in: anytype) __ZV {
            const key = self.keyIn(key_in) orelse {
                if (self.hidx.mode == __ZyDictMode.counter) return ctrZero();
                __zy_key_panic(key_in);
            };
            if (self.findIdx(key)) |i| return self.items.items[i].value;
            if (self.hidx.mode != 0) return (@constCast(self).missing(key, false) catch __zy_unhandled()).*;
            __zy_key_panic(key);
        }
        // `a | b` merge: a fresh dict with a's entries overlaid by b's.
        fn merge(self: *const __ZSelf, other: anytype) __ZSelf {
            if (comptime @TypeOf(other) == __ZSelf) {
                if (self.hidx.mode == __ZyDictMode.counter) return self.ctrBin(other, '|');
            }
            if (comptime @TypeOf(other) == *__ZSelf or @TypeOf(other) == *const __ZSelf) {
                if (self.hidx.mode == __ZyDictMode.counter) return self.ctrBin(other.*, '|');
            }
            var out = self.copy();
            out.update(other);
            // `{} | OrderedDict(...)`: the subclass's `__ror__` makes it.
            const O = if (@typeInfo(@TypeOf(other)) == .pointer) @typeInfo(@TypeOf(other)).pointer.child else @TypeOf(other);
            if (comptime @typeInfo(O) == .@"struct" and @hasField(O, "hidx")) {
                if (self.hidx.mode == 0 and other.hidx.mode == __ZyDictMode.ordered) out.hidx.mode = __ZyDictMode.ordered;
            }
            return out;
        }
        fn len(self: *const __ZSelf) i64 {
            // (The entries less the removed ones not compacted yet, `kill`.)
            return @intCast(self.items.items.len - self.hidx.dead);
        }
        /// `d.keys()` / `d.values()` fuera de un `for`: en Python son
        /// vistas perezosas; aquí se materializan como una lista, que es
        /// lo que hace falta para `sorted(d.keys())` o `list(d.values())`.
        /// Recorrerlas directamente en un `for` no pasa por aquí.
        fn keysList(self: *const __ZSelf) ZyList(__ZK) {
            var out = ZyList(__ZK).init();
            var it = self.iter();
            while (it.next()) |e| out.append(e.key);
            return out;
        }
        fn valuesList(self: *const __ZSelf) ZyList(__ZV) {
            var out = ZyList(__ZV).init();
            var it = self.iter();
            while (it.next()) |e| out.append(e.value);
            return out;
        }
        /// The views `d.keys()`, `d.values()`, `d.items()` (`ZyDictView`).
        fn view(self: __ZSelf, comptime which: @TypeOf(.enum_literal)) ZyDictView(__ZK, __ZV, which) {
            return .{ .d = self, .id = if (which == .values) @atomicRmw(usize, &__zy_dictview_ids, .Add, 1, .monotonic) else {} };
        }
        /// `d.items()` fuera de un `for`: lista de tuplas (clave, valor).
        fn itemsList(self: *const __ZSelf) ZyList(struct { __ZK, __ZV }) {
            var out = ZyList(struct { __ZK, __ZV }).init();
            var it = self.iter();
            while (it.next()) |e| out.append(.{ e.key, e.value });
            return out;
        }
    };
}
/// `d.keys()`, `d.values()`, `d.items()`: a view of the dict `d`, live (what
/// it reads is what `d` holds then, not when the view was made), as
/// Python's `dict_keys`, `dict_values` and `dict_items`.
/// The identities of the views of values made so far (`__zy_view.id`).
var __zy_dictview_ids: usize = 0;
fn ZyDictView(comptime K: type, comptime V: type, comptime which: @TypeOf(.enum_literal)) type {
    return struct {
        const Self = @This();
        pub const __zy_dictview = true;
        pub const __zy_view_which = which;
        pub const Item = switch (which) {
            .keys => K,
            .values => V,
            else => struct { K, V },
        };
        pub const __zy_typename = switch (which) {
            .keys => "<class 'dict_keys'>",
            .values => "<class 'dict_values'>",
            else => "<class 'dict_items'>",
        };
        pub const __zy_pyname = switch (which) {
            .keys => "dict_keys",
            .values => "dict_values",
            else => "dict_items",
        };
        d: ZyDict(K, V),
        /// A view of values is equal only to itself (Python's identity):
        /// each `d.values()` is a view of its own.
        id: if (which == .values) usize else void,

        fn len(self: Self) i64 {
            return self.d.len();
        }
        /// What it holds now, in order.
        fn slice(self: Self) []const Item {
            var out = ZyList(Item).init();
            var it = self.d.iter();
            while (it.next()) |e| {
                out.append(switch (which) {
                    .keys => e.key,
                    .values => e.value,
                    else => .{ e.key, e.value },
                });
            }
            return out.items.items;
        }
        fn contains(self: Self, x: anytype) bool {
            switch (which) {
                .keys => return __zy_in(self.d, x),
                .values => {
                    for (self.d.items.items) |e| if (e.used and __zy_deep_eq(e.value, x)) return true;
                    return false;
                },
                else => {
                    const X = @TypeOf(x);
                    if (comptime X == ZyAny) {
                        const t = x.unview();
                        if (t != .tuple) return false;
                        const xs = t.iterSlice();
                        if (xs.len != 2) return false;
                        if (!__zy_in(self.d, xs[0])) return false;
                        return __zy_deep_eq(@constCast(&self.d).get(xs[0]).?, xs[1]);
                    } else if (comptime @typeInfo(X) == .@"struct" and @typeInfo(X).@"struct".is_tuple and @typeInfo(X).@"struct".fields.len == 2) {
                        if (!__zy_in(self.d, x[0])) return false;
                        const v = @constCast(&self.d).get(x[0]) orelse return false;
                        return __zy_deep_eq(v, x[1]);
                    } else return false;
                },
            }
        }
        fn __zy_repr_m(self: Self) []const u8 {
            var w = __ZyBuf{};
            w.writeAll(__zy_pyname);
            w.writeAll("(");
            w.writeAll(__zy_repr(ZyList(Item).fromSlice(self.slice())));
            w.writeAll(")");
            return __zy_str_dupe(w.bytes());
        }
        fn __zy_str_m(self: Self) []const u8 {
            return self.__zy_repr_m();
        }
        /// Its items as a set (keys and items are set-like).
        fn asSet(self: Self) ZySet(Item) {
            var s = ZySet(Item).init();
            for (self.slice()) |x| s.add(x);
            return s;
        }
        /// `==` with another value: keys and items as sets (a set, a
        /// frozenset or such a view); values only with themselves.
        fn eqAny(self: Self, o: anytype) bool {
            const O = @TypeOf(o);
            if (comptime which == .values) {
                if (comptime O == Self) return self.id == o.id;
                return false;
            }
            if (comptime @typeInfo(O) == .@"struct" and @hasDecl(O, "__zy_dictview")) {
                if (comptime O.__zy_view_which == .values) return false;
                return __zy_deep_eq(self.asSet(), o.asSet());
            }
            if (comptime __zy_isSet(O)) return __zy_deep_eq(self.asSet(), o);
            if (comptime O == ZyAny) {
                const u = o.unview();
                if (u != .set) return false;
                return ZyAny.from(self.asSet()).eql(u);
            }
            return false;
        }
        /// `v & s`, `v | s`, `v - s`, `v ^ s` (keys and items): a set.
        fn setOp(self: Self, o: anytype, comptime op: u8) ZySet(Item) {
            var a = self.asSet();
            var b = ZySet(Item).init();
            for (__zy_as_slice(o)) |x| b.add(__zy_conv_as(Item, x));
            var out = ZySet(Item).init();
            switch (op) {
                '&' => for (a.items.items) |x| {
                    if (b.contains(x)) out.add(x);
                },
                '|' => {
                    for (a.items.items) |x| out.add(x);
                    for (b.items.items) |x| out.add(x);
                },
                '-' => for (a.items.items) |x| {
                    if (!b.contains(x)) out.add(x);
                },
                else => {
                    for (a.items.items) |x| if (!b.contains(x)) out.add(x);
                    for (b.items.items) |x| if (!a.contains(x)) out.add(x);
                },
            }
            return out;
        }
        fn isdisjoint(self: Self, o: anytype) bool {
            for (__zy_as_slice(o)) |x| if (self.contains(x)) return false;
            return true;
        }
        // As a dynamic value: its length, its items, `==` and the set
        // operators (runtime vtable `lenU`, `iterU`, `userOp`).
        fn __zy_len_p(self: *Self) __zy_RErr!i64 {
            return self.len();
        }
        fn __zy_iter_p(self: *Self) []const ZyAny {
            var out = ZyList(ZyAny).init();
            for (self.slice()) |x| out.append(ZyAny.from(x));
            return out.items.items;
        }
        fn __zy_eq_m(self: Self, o: Self) bool {
            return self.eqAny(o);
        }
        fn __zy_binop_p(self: *Self, b: ZyAny, op: u8) __zy_RErr!?ZyAny {
            if (op == 'c') return ZyAny.from(self.contains(b));
            if (comptime which == .values) return null;
            return switch (op) {
                '&' => ZyAny.from(self.setOp(b, '&')),
                '|' => ZyAny.from(self.setOp(b, '|')),
                '-' => ZyAny.from(self.setOp(b, '-')),
                '^' => ZyAny.from(self.setOp(b, '^')),
                else => null,
            };
        }
    };
}
/// `d[k]`: the key in the key type of `d` (boxed for a dict of dynamic
/// keys, unwrapped when it is an optional already known to hold a value).
inline fn __zy_key_for(comptime D0: type, k: anytype) @FieldType(__zy_DictOf(D0).__ZEntry, "key") {
    return __zy_key_conv(@FieldType(__zy_DictOf(D0).__ZEntry, "key"), k);
}
/// Whether the dynamic `v` can equal a key of type `K` (an int, a bool or
/// an integral float for a number key; text for a text key). Other types
/// are left to the conversion.
fn __zy_dyn_key_fits(comptime K: type, v: ZyAny) bool {
    // An optional key (`{None: None}` and texts): None, or what its type takes.
    if (comptime @typeInfo(K) == .optional) return v == .none or __zy_dyn_key_fits(@typeInfo(K).optional.child, v);
    if (comptime isStringType(K)) return v == .str;
    if (comptime K == ZyInt or @typeInfo(K) == .int) return switch (v) {
        .int, .boolean => true,
        .float => |f| f == @floor(f) and !std.math.isInf(f),
        else => false,
    };
    if (comptime @typeInfo(K) == .float) return v == .int or v == .boolean or v == .float;
    if (comptime K == bool) return v == .boolean or v == .int;
    return true;
}
/// `k` as a key of type `K` (`__zy_key_for`). Falls back to a runtime KeyError
/// when `k` cannot represent any key of type `K` (never fails Zig compilation).
inline fn __zy_key_conv(comptime K: type, k: anytype) K {
    if (__zy_key_as(K, k)) |kk| return kk;
    __zy_key_panic(k);
}
/// `k in d` with a dynamic `k` and typed keys: false when the value held
/// is of another kind (Python compares by equality, never raises).
/// `x in s` with `x` dynamic and the set of a known item type: false when
/// the kinds differ.
fn __zy_set_has_dyn(s: anytype, k: anytype) bool {
    return @constCast(s).contains(k);
}
fn __zy_dict_has_dyn(d: anytype, k: anytype) bool {
    // (The dict's own lookup: the key converted, or the one an object
    // equals, `keyIn`.)
    return @constCast(d).contains(k);
}
inline fn __zy_cplx_f64(v: anytype) f64 {
    const V = @TypeOf(v);
    if (comptime V == f64) return v;
    if (comptime V == ZyAny) return v.asF64();
    return __zy_conv_as(f64, v);
}
/// `k` as a key of type `K` (of a set or a dict) for lookup/membership/removal:
/// returns null whenever no key of type `K` can equal `k` under Python equality
/// (`==`), so lookups raise KeyError / return False / default at runtime and
/// NEVER emit invalid Zig for cross-type or mismatched-type keys.
fn __zy_key_as(comptime K: type, k: anytype) ?K {
    const T = @TypeOf(k);
    if (comptime T == K) return k;
    if (comptime K == ZyAny) return ZyAny.from(k);
    // Target key type is optional (`?C`): distinguish inner None (`@as(K, null)`)
    // from outer lookup miss (`null`).
    if (comptime @typeInfo(K) == .optional) {
        const C = @typeInfo(K).optional.child;
        if (comptime T == void or T == @TypeOf(null)) return @as(K, null);
        if (comptime @typeInfo(T) == .optional) {
            if (k) |kv| {
                const c = __zy_key_as(C, kv) orelse return null;
                return @as(K, c);
            }
            return @as(K, null);
        }
        if (comptime T == ZyAny) {
            if (k == .none) return @as(K, null);
            const c = __zy_key_as(C, k) orelse return null;
            return @as(K, c);
        }
        const c = __zy_key_as(C, k) orelse return null;
        return @as(K, c);
    }
    // Non-optional K receiving None/void/optional: None matches no non-optional key.
    if (comptime T == void or T == @TypeOf(null)) return null;
    if (comptime @typeInfo(T) == .optional) {
        if (k) |kv| return __zy_key_as(K, kv);
        return null;
    }
    // Unwrap subclass-of-builtin objects held in ZyAny (e.g. IntEnum, UserInt, UserStr).
    if (comptime T == ZyAny) {
        if (k == .none) return null;
        if (k == .obj) if (k.obj.vt.value) |val| {
            // Only unwrap when K is not an object pointer of the subclass itself.
            if (comptime !__zy_isObjPtr(K)) return __zy_key_as(K, val(k.obj.ptr));
        };
    }
    // Numeric key types (`ZyInt`, native ints, `f64`/`f32`, `bool`): exact
    // Python cross-numeric equality (`1 == 1.0 == True`, `2**53+1 != float(2**53)`).
    if (comptime __zy_num_kind(K) != 0) {
        if (comptime T == ZyAny) {
            if (k.isNumeric()) return __zy_num_as(K, k);
            // `complex(r, 0)` inside ZyAny equals real number `r`.
            if (comptime @hasDecl(__zy_mod, "zy_cmath__complex")) {
                const Cplx = __zy_mod.zy_cmath__complex;
                if (k == .obj and k.obj.vt == __zy_obj_vt(Cplx)) {
                    const z: *const Cplx = @ptrCast(@alignCast(k.obj.ptr));
                    if (__zy_cplx_f64(z.imag) == 0.0) return __zy_num_as(K, __zy_cplx_f64(z.real));
                }
            }
            return null;
        }
        if (comptime __zy_num_kind(T) != 0) return __zy_num_as(K, k);
        // Concrete `complex` value or pointer: matches real key iff `imag == 0.0`.
        if (comptime @hasDecl(__zy_mod, "zy_cmath__complex")) {
            const Cplx = __zy_mod.zy_cmath__complex;
            if (comptime T == Cplx) return if (__zy_cplx_f64(k.imag) == 0.0) __zy_num_as(K, __zy_cplx_f64(k.real)) else null;
            if (comptime T == *Cplx or T == *const Cplx) return if (__zy_cplx_f64(k.imag) == 0.0) __zy_num_as(K, __zy_cplx_f64(k.real)) else null;
        }
        // `IntEnum`/`IntFlag` member pointer: compare via its `_value_`.
        if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one and @typeInfo(@typeInfo(T).pointer.child) == .@"struct") {
            const E = @typeInfo(T).pointer.child;
            if (comptime @hasField(E, "_value_")) return __zy_key_as(K, k._value_);
            if (comptime @hasDecl(E, "__zy_int_p") and __zy_num_kind(K) == 'i') return __zy_num_as(K, k.__zy_int_p());
            if (comptime @hasDecl(E, "__zy_float_p") and __zy_num_kind(K) == 'f') return __zy_num_as(K, k.__zy_float_p());
        }
        return null;
    }
    // String key types (`[]const u8`).
    if (comptime isStringType(K)) {
        if (comptime T == ZyAny) return if (k == .str) k.str else null;
        if (comptime isStringType(T)) return k;
        return null;
    }
    // Bytes key types (`ZyBytes`).
    if (comptime K == ZyBytes) {
        if (comptime T == ZyAny) {
            if (k == .obj and k.obj.vt == __zy_obj_vt(ZyBytes)) return @as(*ZyBytes, @ptrCast(@alignCast(k.obj.ptr))).*;
            return null;
        }
        return null;
    }
    // Fixed-arity tuple key (`struct { A, B, ... }`): convert item by item.
    if (comptime __zy_isTupleStruct(K)) {
        const fs = @typeInfo(K).@"struct".fields;
        var out: K = undefined;
        if (comptime T == ZyAny) {
            const kv = k.builtinValue();
            if (kv != .tuple and !(kv == .list and kv.asList().is_tuple)) return null;
            const items = kv.iterSlice();
            if (items.len != fs.len) return null;
            inline for (fs, 0..) |f, i| @field(out, f.name) = __zy_key_as(f.type, items[i]) orelse return null;
            return out;
        }
        if (comptime __zy_isTupleStruct(T)) {
            const ts = @typeInfo(T).@"struct".fields;
            if (comptime ts.len != fs.len) return null;
            inline for (fs, ts) |f, t| @field(out, f.name) = __zy_key_as(f.type, @field(k, t.name)) orelse return null;
            return out;
        }
        if (comptime @typeInfo(T) == .@"struct" and @hasField(T, "is_tuple") and @hasDecl(T, "__zy_list_elem")) {
            if (!k.is_tuple) return null;
            const items = @constCast(&k).slice();
            if (items.len != fs.len) return null;
            inline for (fs, 0..) |f, i| @field(out, f.name) = __zy_key_as(f.type, items[i]) orelse return null;
            return out;
        }
        return null;
    }
    // Variable-length tuple key (`ZyList(E)` with `is_tuple`).
    if (comptime @typeInfo(K) == .@"struct" and @hasField(K, "is_tuple") and @hasDecl(K, "__zy_list_elem")) {
        const E = K.__zy_list_elem;
        if (comptime T == ZyAny) {
            const kv = k.builtinValue();
            if (kv != .tuple and !(kv == .list and kv.asList().is_tuple)) return null;
            var out = K.init();
            out.is_tuple = true;
            for (kv.iterSlice()) |item| out.append(__zy_key_as(E, item) orelse return null);
            return out;
        }
        if (comptime __zy_isTupleStruct(T)) {
            var out = K.init();
            out.is_tuple = true;
            inline for (@typeInfo(T).@"struct".fields) |f| out.append(__zy_key_as(E, @field(k, f.name)) orelse return null);
            return out;
        }
        if (comptime @typeInfo(T) == .@"struct" and @hasField(T, "is_tuple") and @hasDecl(T, "__zy_list_elem")) {
            if (!k.is_tuple) return null;
            var out = K.init();
            out.is_tuple = true;
            for (@constCast(&k).slice()) |item| out.append(__zy_key_as(E, item) orelse return null);
            return out;
        }
        return null;
    }
    // Frozenset key (`ZySet(E)`): convert element by element.
    if (comptime @typeInfo(K) == .@"struct" and __zy_isSet(K)) {
        const E = std.meta.Elem(@FieldType(@typeInfo(@FieldType(K, "items")).pointer.child, "items"));
        if (comptime T == ZyAny) {
            const kv = k.builtinValue();
            if (kv != .set) return null;
            var out = K.init();
            out.frozen = kv.asSet().frozen;
            for (kv.asSet().slice()) |item| out.add(__zy_key_as(E, item) orelse return null);
            return out;
        }
        if (comptime @typeInfo(T) == .@"struct" and __zy_isSet(T)) {
            var out = K.init();
            out.frozen = k.frozen;
            for (k.items.items) |item| out.add(__zy_key_as(E, item) orelse return null);
            return out;
        }
        return null;
    }
    // Polymorphic class union (`__ZyPoly_*`).
    if (comptime @typeInfo(K) == .@"union" and @hasDecl(K, "__zy_poly")) {
        if (comptime T == ZyAny) {
            if (k != .obj) return null;
            inline for (@typeInfo(K).@"union".fields) |f| {
                if (comptime __zy_isObjPtr(f.type)) {
                    if (k.obj.vt == __zy_obj_vt(@typeInfo(f.type).pointer.child))
                        return @unionInit(K, f.name, @ptrCast(@alignCast(k.obj.ptr)));
                }
            }
            return null;
        }
        inline for (@typeInfo(K).@"union".fields) |f| {
            if (comptime f.type == T) return @unionInit(K, f.name, k);
        }
        return null;
    }
    // Object pointer keys (`*Class`), including `IntEnum`/`Enum` member lookup.
    if (comptime __zy_isObjPtr(K)) {
        const E = @typeInfo(K).pointer.child;
        if (comptime T == ZyAny) {
            if (k == .obj and k.obj.vt == __zy_obj_vt(E)) return @ptrCast(@alignCast(k.obj.ptr));
        }
        if (comptime @hasDecl(E, "__zy_members_fn") and @hasField(E, "_value_")) {
            var ms = __zy_noerr(__zy_eu(E.__zy_members_fn()));
            for (ms.slice()) |m| if (__zy_deep_eq(m._value_, k)) return m;
            return null;
        }
        return null;
    }
    // Value-class struct keys (`__zy_pyname`).
    if (comptime @typeInfo(K) == .@"struct" and @hasDecl(K, "__zy_pyname")) {
        if (comptime T == ZyAny) {
            if (k == .obj and k.obj.vt == __zy_obj_vt(K)) return @as(*K, @ptrCast(@alignCast(k.obj.ptr))).*;
        }
        return null;
    }
    // Other runtime key types (`ZyFn` enum, closures, etc.): unwrap from ZyAny when valid.
    if (comptime T == ZyAny) {
        if (!__zy_dyn_key_fits(K, k)) return null;
        if (comptime @typeInfo(K) == .@"enum" and @hasDecl(K, "__zy_dyncall")) {
            if (k == .obj and k.obj.vt == __zy_obj_vt(K)) return @as(*K, @ptrCast(@alignCast(k.obj.ptr))).*;
            return null;
        }
        const R = __zy_mod;
        if (comptime @hasDecl(R, "__ze_arg")) return R.__ze_arg(K, k);
        return null;
    }
    return null;
}
/// `f(*xs, **kw)` into a function value: a defaulted parameter's value,
/// from `kw` if it has it.
fn __zy_kw_or(d: anytype, name: []const u8, def: anytype) @TypeOf(def) {
    if (@constCast(&d).get(name)) |v| return __zy_conv_as(@TypeOf(def), v);
    return def;
}
/// The element type of a list (through a pointer); a dynamic value holds
/// dynamic ones.
fn __zy_ListElemT(comptime L: type) type {
    const T = __zy_DictOf(L);
    if (T == ZyAny) return ZyAny;
    return T.ElemT;
}
fn __zy_DictOf(comptime D: type) type {
    return if (@typeInfo(D) == .pointer) @typeInfo(D).pointer.child else D;
}
/// The type of a dict's values (`d.get(k, default)`: the default as one).
fn __zy_DictValT(comptime D: type) type {
    const T = __zy_DictOf(D);
    if (T == ZyAny) return ZyAny;
    return @FieldType(T.__ZEntry, "value");
}
