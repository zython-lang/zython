// ---- runtime/10_hashing_pools_cells.zig ----
// ---- dynamic collections (dict / set / list builder) ----
// Collections grow via std.ArrayList, which reallocates with a doubling
// strategy. The page allocator cannot grow in place and never reuses the
// abandoned intermediate buffers, so a list growing to N elements churns
// through O(N) worth of orphaned pages (observed ~30x the final size for a
// 1M-element list, exhausting RAM). A process-wide general-purpose allocator
// fixes this: it actually reclaims each old buffer that ArrayList frees on
// realloc and reuses that space for the next growth, so peak memory tracks
// the live data instead of the sum of every intermediate buffer.
// Keys/elements use a structural context so ZyInt, slices, and primitives
// all work as collection elements.
fn __zy_coll_alloc() std.mem.Allocator { return __zy_a_coll; }

fn __zy_keyEql(a: anytype, b: @TypeOf(a)) bool {
    const T = @TypeOf(a);
    if (T == ZyAny) return a.eql(b);
    // An object of a class with subclasses: Python's `==` on the objects it
    // holds (their `__eq__`, else identity).
    if (comptime @typeInfo(T) == .@"union" and @hasDecl(T, "__zy_poly")) return ZyAny.eql(ZyAny.from(a), ZyAny.from(b));
    if (T == ZyInt) return a.eq(b);
    if (comptime isStringType(T)) return std.mem.eql(u8, a, b);
    // Un objeto con `__eq__` propio se compara con él (una dataclass como
    // clave); sin él, por identidad, como en Python.
    if (comptime __zy_isObjPtr(T)) {
        if (comptime @hasDecl(@typeInfo(T).pointer.child, "__zy_eq_m")) return a == b or (if (comptime __zy_by_ptr(@typeInfo(T).pointer.child, "__zy_eq_m")) a.__zy_eq_m(b) else a.__zy_eq_m(b.*));
        return a == b;
    }
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_eq_m")) return a.__zy_eq_m(b);
    // A frozenset as a key: the same members, in any order.
    if (comptime @typeInfo(T) == .@"struct" and __zy_isSet(T)) return a.eql(b);
    // A list inside a key (a tuple of variable length): its items.
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_list_elem")) {
        const xs = @constCast(&a).slice();
        const ys = @constCast(&b).slice();
        if (xs.len != ys.len) return false;
        for (xs, ys) |x, y| if (!__zy_keyEql(x, y)) return false;
        return true;
    }
    // A dict, a bytearray (no key, but an item of a list: `d in [e]`,
    // `xs.index(d)`): Python's `==`, by their contents, not their storage.
    if (comptime @typeInfo(T) == .@"struct" and @hasField(T, "items") and @typeInfo(@FieldType(T, "items")) == .pointer) return __zy_deep_eq(a, b);
    // Una tupla como clave (`celdas[(f, c)]`) se compara campo a campo:
    // `==` no vale para un struct, y cada componente puede necesitar su
    // propia comparación (un ZyInt grande, un string).
    if (comptime @typeInfo(T) == .@"struct") {
        inline for (@typeInfo(T).@"struct".fields) |f| {
            if (!__zy_keyEql(@field(a, f.name), @field(b, f.name))) return false;
        }
        return true;
    }
    // An optional (a `?str` in a tuple): None equals only None.
    if (comptime @typeInfo(T) == .optional) {
        if (a) |av| return if (b) |bv| __zy_keyEql(av, bv) else false;
        return b == null;
    }
    // A fixed array (a short text kept by value): its items.
    if (comptime @typeInfo(T) == .array) return std.mem.eql(@typeInfo(T).array.child, &a, &b);
    return a == b;
}

// Hash consistent with __zy_keyEql. A ZyInt hashes by value: a big int whose
// value fits an i64 hashes like the equal small int.
/// A special method the runtime calls inside an operation (`__eq__` of a
/// key probed, `__hash__`) that raises where the program catches it: the
/// operation was entered by `__zy_bridge_enter`, the bridge notes the
/// exception and gives a neutral value, and `__zy_bridge_check_try` raises
/// it once the operation is done. Outside one, the program ends there.
threadlocal var __zy_bridge_catch: u32 = 0;
threadlocal var __zy_bridge_raised: bool = false;
fn __zy_bridge_enter() void {
    __zy_bridge_catch += 1;
}
fn __zy_bridge_check_try(r: anytype) __zy_RErr!@TypeOf(r) {
    __zy_bridge_catch -= 1;
    if (__zy_bridge_raised) {
        __zy_bridge_raised = false;
        return error.ZyRaise;
    }
    return r;
}
fn __ZyPayload(comptime T: type) type {
    return switch (@typeInfo(T)) {
        .error_union => |e| e.payload,
        else => T,
    };
}
/// `__zy_bridged` converted to `T` (a `__repr__`'s text): nothing to
/// convert when it raised (a method that only raises gives nothing).
fn __zy_bridged_as(comptime T: type, x: anytype) T {
    const v = __zy_bridged(x);
    if (__zy_bridge_raised) return __zy_zero_of(T);
    return __zy_conv_as(T, v);
}
/// What a special method gave the bridge that called it (`__zy_eq_m`,
/// `__zy_hash_m`): its value, or, raising inside an operation that will
/// raise it (`__zy_bridge_catch`), a neutral one.
fn __zy_bridged(x: anytype) __ZyPayload(@TypeOf(x)) {
    if (comptime @typeInfo(@TypeOf(x)) != .error_union) return x;
    return x catch {
        if (__zy_bridge_catch > 0) {
            __zy_bridge_raised = true;
            return __zy_zero_of(__ZyPayload(@TypeOf(x)));
        }
        __zy_unhandled();
    };
}
/// An object hashed just before the operation that keys by it
/// (`__zy_key_prehashed_try`), and its hash.
threadlocal var __zy_prehash_ptr: usize = 0;
threadlocal var __zy_prehash_h: ZyInt = ZyInt.fromI64(0);
/// A key (or an item of a set) whose class's `__hash__` may raise: hashed
/// here, where its exception is Python's and can be caught; the operation
/// keying by it takes that hash (`__zy_keyHash`).
fn __zy_key_prehashed_try(k: anytype, comptime what: []const u8) __zy_RErr!@TypeOf(k) {
    _ = what;
    const K = @TypeOf(k);
    if (comptime __zy_isObjPtr(K) and @hasDecl(@typeInfo(K).pointer.child, "__zy_hash_m_try")) {
        __zy_prehash_h = try k.__zy_hash_m_try();
        __zy_prehash_ptr = @intFromPtr(k);
    }
    return k;
}
fn __zy_keyHash(v: anytype) u64 {
    // An object: its class's `__hash__`, else its identity (what
    // `__zy_keyEql` compares it by).
    if (comptime __zy_isObjPtr(@TypeOf(v))) {
        if (comptime @hasDecl(@typeInfo(@TypeOf(v)).pointer.child, "__zy_hash_m")) {
            // (Hashed just before, where its exception could be caught:
            // that hash, once.)
            if (__zy_prehash_ptr == @intFromPtr(v)) {
                __zy_prehash_ptr = 0;
                return __zy_keyHash(__zy_prehash_h);
            }
            return __zy_keyHash(v.__zy_hash_m());
        }
        return __zy_hash_i64(@bitCast(@as(u64, @intFromPtr(v))));
    }
    const T = @TypeOf(v);
    // An object of a class with subclasses (`__ZyPoly_*`): as the object it
    // holds is hashed (its `__hash__`, else its identity; `__zy_keyEql`).
    if (comptime @typeInfo(T) == .@"union" and @hasDecl(T, "__zy_poly")) return ZyAny.from(v).hash();
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_list_elem")) {
        var h: u64 = 0x345678;
        for (@constCast(&v).slice()) |x| h = (h ^ __zy_keyHash(x)) *% 1000003;
        return h;
    }
    if (T == ZyAny) return v.hash();
    // A frozenset: independent of the order of its members.
    if (comptime @typeInfo(T) == .@"struct" and __zy_isSet(T)) {
        var h: u64 = 0x2b5ac0;
        for (v.items.items) |x| h +%= __zy_keyHash(x) *% 0x9e3779b97f4a7c15;
        return h;
    }
    if (T == ZyInt) {
        if (!v.isBig()) return __zy_hash_i64(v.small());
        if (v.bigPtr().toInt(i64)) |x| return __zy_hash_i64(x) else |_| {}
        var h = std.hash.Wyhash.init(0);
        std.hash.autoHash(&h, v.bigPtr().isPositive());
        for (v.bigPtr().toConst().limbs[0..v.bigPtr().len()]) |limb| std.hash.autoHash(&h, limb);
        return h.final();
    }
    if (comptime @typeInfo(T) == .int and @typeInfo(T).int.bits <= 64) return __zy_hash_i64(@intCast(v));
    if (comptime isStringType(T)) return std.hash.Wyhash.hash(0, v);
    if (comptime @typeInfo(T) == .float) {
        const f: f64 = if (v == 0) 0 else v; // -0.0 == 0.0
        return std.hash.Wyhash.hash(0, std.mem.asBytes(&f));
    }
    // Una tupla hashea combinando el hash de cada componente, para que sea
    // coherente con `__zy_keyEql` (que compara campo a campo).
    if (comptime @typeInfo(T) == .@"struct") {
        var th = std.hash.Wyhash.init(0);
        inline for (@typeInfo(T).@"struct".fields) |f| {
            std.hash.autoHash(&th, __zy_keyHash(@field(v, f.name)));
        }
        return th.final();
    }
    var h = std.hash.Wyhash.init(0);
    std.hash.autoHash(&h, v);
    return h.final();
}

// Fast bijective 64-bit integer hash mixer (SplitMix64 finalizer): full
// avalanche in top & bottom bits for SwissTable 7-bit fingerprints at ~3 cycles.
inline fn __zy_hash_i64(x: i64) u64 {
    var z: u64 = @bitCast(x);
    z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
    z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;
    return z ^ (z >> 31);
}

// Key types the hash index supports (others keep linear lookup).
// Collection headers (the ArrayList a list/dict/set points at) are small,
// created constantly and never freed individually, so they come from a
// bump pool instead of a general-purpose allocation each time.
var __zy_pool_buf: []u8 = &.{};
var __zy_pool_off: usize = 0;

// Listas de libres por tamaño. Un puntero que avanza es lo más rápido que
// hay para reservar, pero por sí solo no sabe reutilizar: un objeto creado
// y abandonado en una vuelta de bucle dejaba su hueco para siempre, y un
// bucle de fotogramas crece sin parar aunque nada sobreviva.
//
// Cada objeto muerto se encadena en la lista de su tamaño usando su propia
// memoria para el enlace —siempre hay sitio: nada de lo que se reserva aquí
// baja de un puntero—. Reservar mira primero ahí, así que en estado
// estacionario no se pide un solo byte más.
inline fn __zy_ms_pool_note(addr: usize, size: usize) void {
    if (!__zy_ms_on) return;
    const sx = __zy_ms_cursite(0);
    const i = __zy_ms_slot(addr);
    __zy_ms_lptr[i] = addr;
    __zy_ms_lsite[i] = sx;
    __zy_ms_llen[i] = @truncate(size);
    __zy_ms_plive[sx] += size;
    __zy_ms_pn[sx] += 1;
}
inline fn __zy_ms_pool_drop(addr: usize) void {
    if (!__zy_ms_on) return;
    const i = __zy_ms_slot(addr);
    if (__zy_ms_lptr[i] != addr) return;
    __zy_ms_plive[__zy_ms_lsite[i]] -|= __zy_ms_llen[i];
    __zy_ms_lptr[i] = 0;
}
const __ZY_POOL_CLASSES = 64;   // hasta 512 bytes, en pasos de 8
var __zy_pool_free: [__ZY_POOL_CLASSES]usize = .{0} ** __ZY_POOL_CLASSES;
inline fn __zy_pool_class(size: usize) ?usize {
    if (size < @sizeOf(usize)) return null;
    const c = (size + 7) / 8;
    if (c >= __ZY_POOL_CLASSES) return null;
    return c;
}
/// Objetos y cabeceras de contenedor: una reserva del montón de Zython,
/// cuyas listas de libres por tamaño hacen lo que hacía el pool, y además
/// el recolector puede devolver un objeto suelto.
inline fn __zy_pool_create(comptime __ZT: type) *__ZT {
    const size = @sizeOf(__ZT);
    // A type of no size still gets the smallest heap block, not a request
    // of zero bytes. (A pointer to it has no address in Zig, so an object
    // of the program that needs one, a class without fields, carries a
    // byte of its own: codegen/classes.zig.)
    if (size == 0) return @ptrCast(__ZyGc.create(u8));
    const obj = __ZyGc.create(__ZT);
    __zy_ms_pool_note(@intFromPtr(obj), size);
    // An object of a class with `__del__`: called when it is collected (or
    // freed as proven dead, `__zy_free_value`).
    if (comptime @typeInfo(__ZT) == .@"struct" and @hasDecl(__ZT, "__zy_finalize")) __ZyGc.addFinalizer(@intFromPtr(obj), struct {
        fn f(p: usize) void {
            @as(*__ZT, @ptrFromInt(p)).__zy_finalize();
        }
    }.f);
    return obj;
}

/// Devuelve al pool la cabecera de un contenedor que el compilador ha
/// demostrado muerto. Un pool de puntero que avanza no sabe liberar por
/// el medio, pero sí deshacer la última reserva, que es justo el caso de
/// un contenedor creado y abandonado dentro de una iteración. Si no fue
/// la última, no se hace nada: queda como hueco hasta que el bloque se
/// agote y se reemplace entero.
fn __zy_pool_return(p: anytype) void {
    if (__zy_memcheck == 1) return;
    const __ZT = @typeInfo(@TypeOf(p)).pointer.child;
    const size = @sizeOf(__ZT);
    if (size == 0) return;
    __zy_ms_pool_drop(@intFromPtr(p));
    __ZyGc.destroyObj(__ZT, @constCast(p));
}

fn __zy_hashable(comptime __ZT: type) bool {
    if (__ZT == ZyAny or __ZT == ZyInt or isStringType(__ZT)) return true;
    // An object: by its `__hash__` or its identity; one whose class has an
    // `__eq__` and no `__hash__` has none (Python's `__hash__ = None`).
    if (comptime __zy_isObjPtr(__ZT)) {
        const C = @typeInfo(__ZT).pointer.child;
        return @hasDecl(C, "__zy_hash_m") or !(@hasDecl(C, "__zy_eq_m") or @hasDecl(C, "__zy_unhashable"));
    }
    return switch (@typeInfo(__ZT)) {
        .int, .bool, .float, .@"enum" => true,
        // Una tupla es hashable si lo son sus componentes, igual que en
        // Python. Sin esto, un dict con clave de tupla hacía búsqueda
        // lineal. Los contenedores quedan fuera: en Python tampoco son
        // hashables, y aquí hashearían por la dirección de su
        // almacenamiento.
        .@"struct" => blk: {
            if (__zy_isContainer(__ZT)) break :blk false;
            inline for (@typeInfo(__ZT).@"struct".fields) |f| {
                if (!__zy_hashable(f.type)) break :blk false;
            }
            break :blk true;
        },
        else => false,
    };
}

// Hash index over a collection's backing array (`items[i]` -> i by key),
// used by ZyDict and ZySet so lookups are O(1) like Python's. The index
// lives on the heap and records the array (pointer, length) it describes;
// collection headers are copied by value, so a lookup through a header whose
// array no longer matches rebuilds the index instead of trusting it.
// Hash index over a collection's entries. It is created together with the
// storage and kept in sync by every mutation, so a lookup is a single map
// probe: no validation, and every alias of the collection shares it.
const __ZY_ORD_NONE: u32 = std.math.maxInt(u32);
fn __ZyKeyIndex(comptime Item: type, comptime __ZK: type, comptime keyOf: fn (*const Item) __ZK) type {
    return struct {
        const __ZSelf = @This();
        /// A slot names a position of the collection's items; the hash of
        /// each item's key is kept by position (`hs`), computed once:
        /// growing the table, moving an item or compacting never hashes a
        /// key again (nor calls a class's `__hash__` again), as in CPython.
        const SlotCtx = struct {
            hs: []const u64,
            pub fn hash(c: SlotCtx, i: u32) u64 {
                return c.hs[i];
            }
            pub fn eql(_: SlotCtx, a: u32, b: u32) bool {
                return a == b;
            }
        };
        /// A key looked up: its hash, and its equality with the key at a
        /// slot's position (the hashes first).
        const Probe = struct {
            items: []const Item,
            hs: []const u64,
            h: u64,
            pub fn hash(p: Probe, _: __ZK) u64 {
                return p.h;
            }
            pub fn eql(p: Probe, k: __ZK, i: u32) bool {
                // For cheap scalar keys, skip the extra cache-line load from `p.hs[i]`:
                // SwissTable's 7-bit fingerprint already filters 99.2% of mismatches.
                if (comptime __ZK == ZyInt or __ZK == i64 or __ZK == f64 or __ZK == bool) {
                    return __zy_keyEql(keyOf(&p.items[i]), k);
                }
                return p.hs[i] == p.h and __zy_keyEql(keyOf(&p.items[i]), k);
            }
        };
        map: std.HashMapUnmanaged(u32, void, SlotCtx, 70) = .empty,
        hs: std.ArrayListUnmanaged(u64) = .empty,
        /// La clase de `collections` que es el dict (ver `__ZyDictMode`)
        /// y, para un `defaultdict` con una función propia, esa función.
        mode: u8 = 0,
        dflt: ?*const anyopaque = null,
        /// A typed dict held as a dynamic one: what its missing keys get
        /// (its factory, `dflt`, or its zero), as a dynamic value.
        dflt_box: ?*const fn (?*const anyopaque) __zy_RErr!ZyAny = null,
        /// Entries removed and not yet compacted away (`ZyDict.kill`).
        dead: u32 = 0,
        /// No live entry before this one (`popitem(last=False)` starts
        /// there): entries are only added at the end; compacting or
        /// rebuilding the array puts it back to 0.
        first: u32 = 0,
        /// Doubly-linked insertion/recency order for `OrderedDict` (allocated
        /// only when `mode == __ZyDictMode.ordered`; empty for ordinary dicts).
        ord_prev: std.ArrayListUnmanaged(u32) = .empty,
        ord_next: std.ArrayListUnmanaged(u32) = .empty,
        ord_free: std.ArrayListUnmanaged(u32) = .empty,
        ord_head: u32 = __ZY_ORD_NONE,
        ord_tail: u32 = __ZY_ORD_NONE,

        fn create() *__ZSelf {
            const p = __zy_pool_create(__ZSelf);
            p.* = .{};
            return p;
        }
        fn ctx(self: *const __ZSelf) SlotCtx {
            return .{ .hs = self.hs.items };
        }
        fn hashOf(key: __ZK) u64 {
            return __zy_keyHash(key);
        }
        fn find(self: *const __ZSelf, items: []const Item, key: __ZK) ?usize {
            return self.findH(items, key, hashOf(key));
        }
        /// The position of `key`, whose hash is `h`.
        inline fn findH(self: *const __ZSelf, items: []const Item, key: __ZK, h: u64) ?usize {
            const i = self.map.getKeyAdapted(key, Probe{ .items = items, .hs = self.hs.items, .h = h }) orelse return null;
            return i;
        }
        /// Single-probe lookup-or-reserve for inserts: probes `map` ONCE.
        /// Caller must call `finishPut(res.slot_ptr, new_idx, h)` when `!res.found`
        /// before any further `map` mutation.
        inline fn getOrPutSlot(self: *__ZSelf, items: []const Item, key: __ZK, h: u64) struct { found: bool, idx: usize, slot_ptr: *u32 } {
            const aa = __zy_alloc_for(u64);
            const gop = self.map.getOrPutContextAdapted(aa, key, Probe{ .items = items, .hs = self.hs.items, .h = h }, self.ctx()) catch @panic("MemoryError");
            return .{ .found = gop.found_existing, .idx = if (gop.found_existing) gop.key_ptr.* else 0, .slot_ptr = gop.key_ptr };
        }
        inline fn finishPut(self: *__ZSelf, slot_ptr: *u32, i: usize, h: u64) void {
            const aa = __zy_alloc_for(u64);
            if (i == self.hs.items.len) {
                self.hs.append(aa, h) catch @panic("MemoryError");
            } else {
                if (i > self.hs.items.len) self.hs.resize(aa, i + 1) catch @panic("MemoryError");
                self.hs.items[i] = h;
            }
            slot_ptr.* = @intCast(i);
        }
        /// The collection gained an item at position `i`, of hash `h`.
        /// `hs` and `map` contain only u64 hashes, u32 indices, and u8 metadata
        /// (zero external GC pointers), so they live on the atomic GC heap.
        fn addedH(self: *__ZSelf, i: usize, h: u64) void {
            const aa = __zy_alloc_for(u64);
            if (i >= self.hs.items.len) self.hs.resize(aa, i + 1) catch @panic("MemoryError");
            self.hs.items[i] = h;
            self.map.putContext(aa, @intCast(i), {}, self.ctx()) catch @panic("MemoryError");
        }
        /// The collection gained an item at position `i`.
        fn added(self: *__ZSelf, items: []const Item, i: usize) void {
            self.addedH(i, hashOf(keyOf(&items[i])));
        }
        /// The item at position `i` left the collection.
        fn removedAt(self: *__ZSelf, i: usize) void {
            if (i >= self.hs.items.len) return;
            _ = self.map.removeContext(@intCast(i), self.ctx());
        }
        /// The item at `from` is now at `to` (whose own item left).
        fn moved(self: *__ZSelf, from: usize, to: usize) void {
            self.removedAt(from);
            self.addedH(to, self.hs.items[from]);
        }
        /// The collection has `n` items now (its last ones left).
        fn truncate(self: *__ZSelf, n: usize) void {
            if (n < self.hs.items.len) self.hs.shrinkRetainingCapacity(n);
        }
        fn clearIdx(self: *__ZSelf) void {
            self.map.clearRetainingCapacity();
            self.hs.clearRetainingCapacity();
            self.ord_prev.clearRetainingCapacity();
            self.ord_next.clearRetainingCapacity();
            self.ord_free.clearRetainingCapacity();
            self.ord_head = __ZY_ORD_NONE;
            self.ord_tail = __ZY_ORD_NONE;
        }
        /// Rebuild after an operation that shifts positions.
        fn rebuild(self: *__ZSelf, items: []const Item) void {
            self.map.clearRetainingCapacity();
            self.hs.clearRetainingCapacity();
            for (0..items.len) |i| {
                if (@hasField(Item, "used")) {
                    if (!items[i].used) continue;
                }
                self.added(items, i);
            }
        }
        /// The first `n` positions indexed again, with the hashes `hs`
        /// already holds for them (moved along with their items).
        fn reindex(self: *__ZSelf, n: usize) void {
            const aa = __zy_alloc_for(u64);
            self.map.clearRetainingCapacity();
            self.hs.shrinkRetainingCapacity(n);
            for (0..n) |i| self.map.putContext(aa, @intCast(i), {}, self.ctx()) catch @panic("MemoryError");
        }
        /// The index of `r`, whose items this collection takes.
        fn takeIndex(self: *__ZSelf, r: *const __ZSelf) void {
            self.map = r.map;
            self.hs = r.hs;
            self.ord_prev = r.ord_prev;
            self.ord_next = r.ord_next;
            self.ord_free = r.ord_free;
            self.ord_head = r.ord_head;
            self.ord_tail = r.ord_tail;
        }
        fn deinit(self: *__ZSelf) void {
            const aa = __zy_alloc_for(u64);
            const ua = __zy_alloc_for(u32);
            self.map.deinit(aa);
            self.hs.deinit(aa);
            self.ord_prev.deinit(ua);
            self.ord_next.deinit(ua);
            self.ord_free.deinit(ua);
        }
    };
}

/// A list copied into a fixed-size array (`xs: Array[f32, 4] = list`): each
/// item in the array's item type. A list of another length is a ValueError
/// (the array cannot hold it as it is).
fn __zy_to_array(comptime __ZT: type, comptime __ZN: usize, xs: anytype) [__ZN]__ZT {
    const s = __zy_as_slice(xs);
    if (s.len != __ZN) {
        __zy_raise(__ZY_VALUE_ERROR, std.fmt.comptimePrint("a list of another length where an array of {d} items goes", .{__ZN})) catch {};
        __zy_unhandled();
    }
    var out: [__ZN]__ZT = undefined;
    for (s, 0..) |x, i| out[i] = __zy_conv_as(__ZT, x);
    return out;
}

/// Un puntero opaco de C (`ptr` en una anotación): el handle que devuelve
/// una biblioteca y que el programa solo pasa de vuelta. Se imprime como
/// Python imprime un objeto sin `__str__`, y su verdad es "no es nulo".
const __ZyCPtr = ?*anyopaque;
fn __zy_cptr_null() __ZyCPtr { return null; }
fn __zy_cptr_is_null(p: __ZyCPtr) bool { return p == null; }

/// Un string de Python como puntero terminado en cero, para pasarlo a C.
/// Hay que copiar: el slice puede ser una porción de otro string y no
/// tener un cero detrás.
/// Como `__zy_cstr`, pero conservando la longitud para poder liberarla.
/// El envoltorio de cada función externa la suelta al volver de la
/// llamada (ver `emitExternFn`).
fn __zy_cstr_dup(s: []const u8) [:0]u8 {
    const buf = __zy_str_alloc().allocSentinel(u8, s.len, 0) catch @panic("MemoryError");
    @memcpy(buf, s);
    return buf;
}
fn __zy_cstr(s: []const u8) [*:0]const u8 {
    const buf = __zy_str_alloc().allocSentinel(u8, s.len, 0) catch @panic("MemoryError");
    @memcpy(buf, s);
    return buf.ptr;
}

/// En WebAssembly, el búfer donde el anfitrión (JavaScript) escribe lo que
/// devuelve una función externa: texto (UTF-8 con un cero detrás) o bytes.
/// Crece y no se suelta; el envoltorio del `extern` copia lo que lee antes
/// de la siguiente llamada, así que un solo búfer basta.
var __zy_scratch_buf: []u8 = &.{};
fn __zy_scratch(n: u32) callconv(.c) [*]u8 {
    if (n > __zy_scratch_buf.len) {
        if (__zy_scratch_buf.len > 0) __zy_heap.free(__zy_scratch_buf);
        __zy_scratch_buf = __zy_heap.alloc(u8, @max(n, 256)) catch @panic("MemoryError");
    }
    return __zy_scratch_buf.ptr;
}
comptime {
    if (__zy_is_wasm) @export(&__zy_scratch, .{ .name = "zy_scratch" });
}

/// La celda de una variable capturada por referencia (un `nonlocal`).
///
/// No basta con tomar la dirección del local: la función que lo declara
/// puede **devolver** el closure, y entonces ese puntero apunta a una pila
/// que ya no existe. La variable vive en el montón y el nombre pasa a ser
/// un puntero a ella, que es lo mismo que hace Python con sus celdas.
fn __zy_cell(v: anytype) *@TypeOf(v) {
    const p = __zy_pool_create(@TypeOf(v));
    p.* = v;
    return p;
}

/// Guarda el handle de un contenedor en el montón y devuelve su puntero,
/// para meterlo en un `ZyAny`. El handle es una referencia, así que la
/// copia sigue apuntando a los mismos elementos.
fn __zy_box_handle(v: anytype) *anyopaque {
    const p = __zy_pool_create(@TypeOf(v));
    p.* = v;
    return @ptrCast(p);
}

// Collections at or below this size use a linear scan (faster than hashing).
const __zy_index_min: usize = 8;

/// What a `defaultdict` of a built-in factory (`mode`, `__ZyDictMode`) puts
/// under a missing key: the factory's value (`int()` is 0), as the dict's
/// values hold it (also a value of any type: `defaultdict(int)` whose values
/// are dynamic).
fn __zy_dd_value(comptime V: type, mode: u8) V {
    if (comptime V != ZyAny) return __zy_zero_of(V);
    return switch (mode) {
        __ZyDictMode.dd_int => ZyAny.from(ZyInt.fromI64(0)),
        __ZyDictMode.dd_float => ZyAny.from(@as(f64, 0)),
        __ZyDictMode.dd_str => ZyAny.from(""),
        __ZyDictMode.dd_bool => ZyAny.from(false),
        __ZyDictMode.dd_list => ZyAny.from(ZyList(ZyAny).init()),
        __ZyDictMode.dd_dict => ZyAny.from(ZyDict(ZyAny, ZyAny).init()),
        __ZyDictMode.dd_set => ZyAny.from(ZySet(ZyAny).init()),
        __ZyDictMode.dd_tuple => blk: {
            var t = ZyList(ZyAny).init();
            t.is_tuple = true;
            break :blk .{ .tuple = __zy_box_handle(t) };
        },
        __ZyDictMode.dd_bytes => ZyAny.from(ZyBytes.fromSlice("")),
        __ZyDictMode.dd_counter => blk: {
            var c = ZyDict(ZyAny, ZyAny).init();
            c.hidx.mode = __ZyDictMode.counter;
            break :blk ZyAny.from(c);
        },
        else => __zy_zero_of(V),
    };
}

/// Qué clase de `collections` es un dict: 1-15 un `defaultdict` (el
/// número dice la fábrica, para su repr), `counter` y `ordered`.
const __ZyDictMode = struct {
    const dd_int: u8 = 1;
    const dd_float: u8 = 2;
    const dd_str: u8 = 3;
    const dd_bool: u8 = 4;
    const dd_list: u8 = 5;
    const dd_dict: u8 = 6;
    const dd_set: u8 = 7;
    const dd_tuple: u8 = 8;
    const dd_bytes: u8 = 9;
    const dd_func: u8 = 10;
    const dd_counter: u8 = 11;
    const counter: u8 = 16;
    const ordered: u8 = 17;
    fn factoryName(m: u8) []const u8 {
        return switch (m) {
            dd_int => "<class 'int'>",
            dd_float => "<class 'float'>",
            dd_str => "<class 'str'>",
            dd_bool => "<class 'bool'>",
            dd_list => "<class 'list'>",
            dd_dict => "<class 'dict'>",
            dd_set => "<class 'set'>",
            dd_tuple => "<class 'tuple'>",
            dd_bytes => "<class 'bytes'>",
            dd_counter => "<class 'collections.Counter'>",
            else => "<function <lambda>>",
        };
    }
};
/// The "empty" value of a type: what `int()`, `list()`, `str()`... give.
fn __zy_zero_of(comptime V: type) V {
    if (V == ZyInt) return ZyInt.fromI64(0);
    if (V == ZyAny) return ZyAny.fromNone();
    if (comptime isStringType(V)) return "";
    // A `Ptr[T]` before memory is given to it (never read through).
    if (comptime @typeInfo(V) == .pointer and @typeInfo(V).pointer.size == .many) return @ptrFromInt(4096);
    switch (@typeInfo(V)) {
        .int, .float => return 0,
        .bool => return false,
        .optional => return null,
        .@"struct" => |si| {
            if (comptime @hasDecl(V, "init")) return V.init();
            // Field by field with these same rules: a field may be a
            // pointer, which `std.mem.zeroes` cannot zero.
            if (si.layout != .@"extern") {
                var s: V = undefined;
                inline for (si.fields) |f| {
                    if (!f.is_comptime) @field(s, f.name) = __zy_zero_of(f.type);
                }
                return s;
            }
        },
        // An object: it has no default value (only a defaultdict without
        // a factory asks for one, and that never gets here). A field of a
        // new object before something stores it: one it is born without
        // (`__zy_born`), never read as it is. (A fixed address, not
        // `undefined`: no value the compiler may assume.)
        .pointer => |pi| if (pi.size == .one or pi.size == .many) return @ptrFromInt(4096),
        // An object of one of several classes (`__ZyPoly_*`): as an object,
        // no default value; its first case, never read as it is.
        .@"union" => |ui| if (ui.tag_type != null) return @unionInit(V, ui.fields[0].name, __zy_zero_of(ui.fields[0].type)),
        else => {},
    }
    return std.mem.zeroes(V);
}
/// `+d` / `-d` of a dict (a Counter's counts).
fn __zy_dict_unary_try(d: anytype, comptime op: u8) __zy_RErr!@TypeOf(d) {
    return d.ctrUnaryTry(op);
}
fn __zy_dict_unary(d: anytype, comptime op: u8) @TypeOf(d) {
    return d.ctrUnaryTry(op) catch __zy_unhandled();
}
fn __zy_ctr_num(a: anytype, b: @TypeOf(a), comptime op: u8) @TypeOf(a) {
    if (comptime @TypeOf(a) == ZyInt) return if (op == '+') a.add(b) else a.sub(b);
    if (comptime @typeInfo(@TypeOf(a)) == .int or @typeInfo(@TypeOf(a)) == .float) return if (op == '+') a + b else a - b;
    return a;
}
/// Un dict hecho por `collections`: `defaultdict(fabrica)`, `Counter()`,
/// `OrderedDict()`.
fn __zy_dict_with_mode(d: anytype, mode: u8) @TypeOf(d) {
    d.hidx.mode = mode;
    return d;
}
fn __zy_dict_with_factory(d: anytype, f: *const anyopaque) @TypeOf(d) {
    d.hidx.mode = __ZyDictMode.dd_func;
    d.hidx.dflt = f;
    return d;
}
/// `defaultdict(f)` with `f` a value (a class or a `partial` held as one, a
/// parameter): kept with the dict (`dflt`), and called with no arguments for
/// a key it lacks (`dflt_box`), as Python does.
fn __zy_dict_with_value_factory(d: anytype, f: ZyAny) @TypeOf(d) {
    // (None: no factory, as `defaultdict()`.)
    if (f == .none) return d;
    const p = __zy_coll_alloc().create(ZyAny) catch @panic("out of memory");
    p.* = f;
    var out = d;
    out.hidx.mode = __ZyDictMode.dd_func;
    out.hidx.dflt = p;
    out.hidx.dflt_box = &__zy_dd_value_call;
    return out;
}
/// `d.default_factory`: the class or value a defaultdict calls for a key it
/// lacks; None for any other dict.
fn __zy_dd_factory(d: anytype) ZyAny {
    const m = d.hidx.mode;
    if (m == __ZyDictMode.dd_func) {
        if (d.hidx.dflt_box != null) if (d.hidx.dflt) |p| return @as(*const ZyAny, @ptrCast(@alignCast(p))).*;
        return ZyAny.fromNone();
    }
    if (m == 0 or m >= __ZyDictMode.counter) return ZyAny.fromNone();
    const n = __ZyDictMode.factoryName(m);
    // (`<class 'list'>`: the class named there.)
    if (std.mem.startsWith(u8, n, "<class '") and std.mem.endsWith(u8, n, "'>")) return __zy_type_named(n["<class '".len .. n.len - 2]);
    return ZyAny.fromNone();
}
fn __zy_dd_value_call(p: ?*const anyopaque) __zy_RErr!ZyAny {
    const f: *const ZyAny = @ptrCast(@alignCast(p.?));
    return __zy_call_obj_try(f.*, ZyList(ZyAny).init(), ZyAny.fromNone());
}
