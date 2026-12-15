//! `TypeStore`: where every type is created (interned constructors).

const std = @import("std");
const type_mod = @import("type.zig");

const Type = type_mod.Type;

/// Zython Core (`--target <arch>-freestanding`): Python's `int` is a
/// machine word (`i64`), not the arbitrary-precision integer.
pub var core_ints: bool = false;

pub const TypeStore = struct {
    arena: std.mem.Allocator,
    types: std.ArrayList(*Type),
    closure_counter: usize = 0,
    closure_union_counter: usize = 0,
    /// The program's classes, once known: an annotation naming anything
    /// else (`Final`, a `TypeVar`) says nothing about the type.
    class_names: ?*const std.StringHashMap(*anyopaque) = null,
    /// The types with nothing inside and nothing ever bound in them, one
    /// each (a hole, `unknown`, is bound in place: never shared).
    leaf_dynamic: ?*Type = null,
    leaf_string: ?*Type = null,
    leaf_bool: ?*Type = null,
    leaf_none: ?*Type = null,
    leaf_void: ?*Type = null,
    leaf_bytes: ?*Type = null,
    leaf_ints: std.AutoHashMapUnmanaged(u32, *Type) = .empty,
    /// An object of a class, the class itself, a hierarchy's object: one
    /// type per class each (types of objects never change in place; a walk
    /// asks for them millions of times).
    leaf_instances: std.StringHashMapUnmanaged(*Type) = .empty,
    leaf_class_refs: std.StringHashMapUnmanaged(*Type) = .empty,
    leaf_polys: std.StringHashMapUnmanaged(*Type) = .empty,
    leaf_closure_unions: std.StringHashMapUnmanaged(*Type) = .empty,
    leaf_floats: [2]?*Type = .{ null, null },

    fn leaf(self: *TypeStore, slot: *?*Type, t: Type) !*Type {
        if (slot.*) |p| return p;
        const p = try self.alloc(t);
        slot.* = p;
        return p;
    }

    pub fn init(arena: std.mem.Allocator) TypeStore {
        return .{ .arena = arena, .types = std.ArrayList(*Type).empty };
    }

    /// The store as it is at one moment, to be put back as it was later
    /// (`restore`): the types it holds, each as it is (a hole is bound in
    /// place, `becomes` rewrites one), with what its lists hold, and its
    /// counters. The types and their lists stay the same objects, so what
    /// refers to them (a node's `type_id`) is the same after a restore; those
    /// made after the save are dropped again.
    pub const Saved = struct {
        fields: TypeStore,
        /// Its types, in a list of their own (the store's grows, and whoever
        /// grows it frees the old one).
        types: []const *Type,
        was: []Type,
        lists: [][]const u8,
    };

    pub fn save(self: *const TypeStore) error{OutOfMemory}!Saved {
        const n = self.types.items.len;
        const was = try self.arena.alloc(Type, n);
        const lists = try self.arena.alloc([]const u8, n * list_fields.len);
        for (self.types.items, was, 0..) |t, *w, i| {
            w.* = t.*;
            inline for (list_fields, 0..) |f, k| lists[i * list_fields.len + k] = try self.arena.dupe(u8, std.mem.sliceAsBytes(@field(t.*, f)));
        }
        var fields = self.*;
        fields.leaf_ints = try self.leaf_ints.clone(self.arena);
        fields.leaf_instances = try self.leaf_instances.clone(self.arena);
        fields.leaf_class_refs = try self.leaf_class_refs.clone(self.arena);
        fields.leaf_polys = try self.leaf_polys.clone(self.arena);
        fields.leaf_closure_unions = try self.leaf_closure_unions.clone(self.arena);
        return .{ .fields = fields, .types = try self.arena.dupe(*Type, self.types.items), .was = was, .lists = lists };
    }

    /// Every type back as it was at `s`, and its lists. The list of types
    /// is a new one with the types it had then: the one grown since may be
    /// in memory freed after the restore (`compileSource`).
    pub fn restore(self: *TypeStore, s: *const Saved) error{OutOfMemory}!void {
        self.* = s.fields;
        self.types = .empty;
        try self.types.appendSlice(self.arena, s.types);
        for (self.types.items, s.was, 0..) |t, w, i| {
            t.* = w;
            inline for (list_fields, 0..) |f, k| {
                const l = s.lists[i * list_fields.len + k];
                @memcpy(@constCast(std.mem.sliceAsBytes(@field(w, f)).ptr)[0..l.len], l);
            }
        }
        self.leaf_ints = try s.fields.leaf_ints.clone(self.arena);
        self.leaf_instances = try s.fields.leaf_instances.clone(self.arena);
        self.leaf_class_refs = try s.fields.leaf_class_refs.clone(self.arena);
        self.leaf_polys = try s.fields.leaf_polys.clone(self.arena);
        self.leaf_closure_unions = try s.fields.leaf_closure_unions.clone(self.arena);
    }

    /// The lists in a type (`save`).
    const list_fields = .{ "params", "tuple_elems", "capture_types", "capture_names", "capture_by_ref", "union_members" };

    pub fn alloc(self: *TypeStore, t: Type) !*Type {
        const p = try self.arena.create(Type);
        p.* = t;
        // Zython Core: every integer is a machine word.
        if (core_ints and p.kind == .int) p.int.boxed = false;
        try self.types.append(self.arena, p);
        p.store_index = self.types.items.len;
        return p;
    }

    /// El índice (+1) de un tipo en el almacén, o 0 si no está. Constante:
    /// cada nodo tipado lo pide, y recorrer la lista entera por nodo hacía
    /// cuadrática la compilación de un programa grande.
    pub fn indexOf(self: *const TypeStore, t: *Type) usize {
        const i = t.store_index;
        if (i != 0 and i <= self.types.items.len and self.types.items[i - 1] == t) return i;
        // Una copia por valor de un tipo del almacén: su índice no es suyo.
        for (self.types.items, 0..) |p, k| {
            if (p == t) return k + 1;
        }
        return 0;
    }

    pub fn mkUnknown(self: *TypeStore) !*Type {
        return self.alloc(.{ .kind = .unknown });
    }

    /// A runtime-tagged dynamic value (Python `Any`), lowered to `ZyAny`. Used
    /// as the element type of heterogeneous collections and for unresolvable
    /// unions, so they keep Python's dynamic semantics rather than being
    /// rejected at compile time.
    pub fn mkDynamic(self: *TypeStore) !*Type {
        return self.leaf(&self.leaf_dynamic, .{ .kind = .dynamic });
    }

    /// Boxed (arbitrary-precision) Python integer. Default for literals/arithmetic.
    pub fn mkInt(self: *TypeStore, bits: u8, signed: bool) !*Type {
        return self.intLeaf(bits, signed, !core_ints);
    }

    /// Native fixed-width integer (used only for explicit annotations / interop).
    pub fn mkNativeInt(self: *TypeStore, bits: u8, signed: bool) !*Type {
        return self.intLeaf(bits, signed, false);
    }

    fn intLeaf(self: *TypeStore, bits: u8, signed: bool, boxed: bool) !*Type {
        const k: u32 = @as(u32, bits) | (@as(u32, @intFromBool(signed)) << 8) | (@as(u32, @intFromBool(boxed)) << 9);
        if (self.leaf_ints.get(k)) |p| return p;
        const p = try self.alloc(.{ .kind = .int, .int = .{ .bits = bits, .signed = signed, .boxed = boxed } });
        try self.leaf_ints.put(self.arena, k, p);
        return p;
    }

    pub fn mkFloat(self: *TypeStore, bits: u8) !*Type {
        if (bits == 32 or bits == 64) return self.leaf(&self.leaf_floats[@intFromBool(bits == 64)], .{ .kind = .float, .float = .{ .bits = bits } });
        return self.alloc(.{ .kind = .float, .float = .{ .bits = bits } });
    }

    pub fn mkBool(self: *TypeStore) !*Type {
        return self.leaf(&self.leaf_bool, .{ .kind = .bool });
    }

    pub fn mkString(self: *TypeStore) !*Type {
        return self.leaf(&self.leaf_string, .{ .kind = .string });
    }

    pub fn mkVoid(self: *TypeStore) !*Type {
        return self.leaf(&self.leaf_void, .{ .kind = .void });
    }

    /// The bare `None` literal whose concrete optional type is not yet known.
    pub fn mkNone(self: *TypeStore) !*Type {
        return self.leaf(&self.leaf_none, .{ .kind = .none });
    }

    /// An optional `?T`. If `inner` is itself optional, it is not double-wrapped.
    pub fn mkOptional(self: *TypeStore, inner: *Type) !*Type {
        if (inner.kind == .optional) return inner;
        return self.alloc(.{ .kind = .optional, .elem = inner });
    }

    pub fn mkList(self: *TypeStore, elem: *Type) !*Type {
        return self.alloc(.{ .kind = .list, .elem = elem });
    }

    /// A tuple of any length whose items are of type `elem` (`Type.var_tuple`).
    pub fn mkVarTuple(self: *TypeStore, elem: *Type) !*Type {
        return self.alloc(.{ .kind = .list, .elem = elem, .var_tuple = true });
    }

    pub fn mkInstance(self: *TypeStore, class_name: []const u8) !*Type {
        return self.classLeaf(&self.leaf_instances, .{ .kind = .instance, .class_name = class_name });
    }

    fn classLeaf(self: *TypeStore, map: *std.StringHashMapUnmanaged(*Type), t: Type) !*Type {
        if (map.get(t.class_name)) |p| return p;
        const p = try self.alloc(t);
        try map.put(self.arena, t.class_name, p);
        return p;
    }

    /// Una corrutina de asyncio (`__ZyCoro`, la llamada a un `async def` sin
    /// `await`) o una tarea (`__ZyTask`, `asyncio.create_task`) que da `res`.
    pub fn mkAioValue(self: *TypeStore, class_name: []const u8, res: *Type) !*Type {
        return self.alloc(.{ .kind = .instance, .class_name = class_name, .elem = res });
    }

    /// A reference to the class itself (the bare class name), used to dispatch
    /// @staticmethod / @classmethod calls such as `Class.method(...)`.
    pub fn mkClassRef(self: *TypeStore, class_name: []const u8) !*Type {
        return self.classLeaf(&self.leaf_class_refs, .{ .kind = .instance, .class_name = class_name, .is_class_ref = true });
    }

    /// A polymorphic instance whose static type is the common base `class_name`
    /// but which may, at runtime, hold any subclass. Lowered to a tagged union
    /// `__ZyPoly_<Base>` with virtual method dispatch.
    pub fn mkPolyInstance(self: *TypeStore, base_name: []const u8) !*Type {
        return self.classLeaf(&self.leaf_polys, .{ .kind = .instance, .class_name = base_name, .is_polymorphic = true });
    }

    pub fn mkDict(self: *TypeStore, key: *Type, value: *Type) !*Type {
        return self.alloc(.{ .kind = .dict, .key = key, .elem = value });
    }

    /// A view of a dict of `key`/`value` (`which`: "dict_keys",
    /// "dict_values" or "dict_items").
    pub fn mkDictView(self: *TypeStore, which: []const u8, key: *Type, value: *Type) !*Type {
        const item: *Type = if (std.mem.eql(u8, which, "dict_keys")) key else if (std.mem.eql(u8, which, "dict_values")) value else blk: {
            const pair = try self.arena.alloc(*Type, 2);
            pair[0] = key;
            pair[1] = value;
            break :blk try self.mkTuple(pair);
        };
        return self.alloc(.{ .kind = .dictview, .class_name = which, .key = key, .elem = value, .ret = item });
    }

    pub fn mkSet(self: *TypeStore, elem: *Type) !*Type {
        return self.alloc(.{ .kind = .set, .elem = elem });
    }

    /// An immutable tuple with the given positional element types.
    pub fn mkTuple(self: *TypeStore, elems: []*Type) !*Type {
        return self.alloc(.{ .kind = .tuple, .tuple_elems = elems });
    }

    pub fn mkBytes(self: *TypeStore) !*Type {
        return self.leaf(&self.leaf_bytes, .{ .kind = .bytes });
    }

    pub fn mkBytearray(self: *TypeStore) !*Type {
        return self.alloc(.{ .kind = .bytearray });
    }

    /// A lazy `range` object. Its element type is always a boxed int.
    pub fn mkRange(self: *TypeStore) !*Type {
        return self.alloc(.{ .kind = .range, .elem = try self.mkInt(64, true) });
    }

    /// A `slice` object (start/stop/step).
    pub fn mkSlice(self: *TypeStore) !*Type {
        return self.alloc(.{ .kind = .slice });
    }

    /// Una función usada como valor (`handlers.append(f)`): en Zig, el enum
    /// `ZyFn` de las funciones que el programa usa así.
    pub fn mkFunc(self: *TypeStore) !*Type {
        return self.alloc(.{ .kind = .func });
    }

    pub fn mkEllipsis(self: *TypeStore) !*Type {
        return self.alloc(.{ .kind = .ellipsis });
    }

    pub fn mkNotImplemented(self: *TypeStore) !*Type {
        return self.alloc(.{ .kind = .notimplemented });
    }

    /// A lambda value. `node` is the ast lambda node (opaque here), `ret` its
    /// inferred return type, `params` the parameter types in order.
    pub fn mkClosure(self: *TypeStore, node: *anyopaque, params: []*Type, ret: *Type) !*Type {
        self.closure_counter += 1;
        const t = try self.alloc(.{
            .kind = .closure,
            .lambda_node = node,
            .params = params,
            .ret = ret,
            .closure_id = self.closure_counter,
        });
        return t;
    }

    /// Interned closed-set tagged union of concrete closure types (`__ZyClosU<id>`).
    /// Flattens nested `closure_union`s, deduplicates by `closure_id`, and sorts
    /// canonically so any combination of the same closure set maps to one union type.
    pub fn mkClosureUnion(self: *TypeStore, members_in: []const *Type) !*Type {
        var flat = std.ArrayList(*Type).empty;
        for (members_in) |m| {
            const sub: []const *Type = if (m.kind == .closure_union) m.union_members else &.{m};
            for (sub) |c| {
                if (c.kind != .closure) continue;
                var dup = false;
                for (flat.items) |ex| if (ex.closure_id == c.closure_id) {
                    dup = true;
                    break;
                };
                if (!dup) try flat.append(self.arena, c);
            }
        }
        if (flat.items.len == 1) return flat.items[0];
        std.mem.sort(*Type, flat.items, {}, struct {
            fn lt(_: void, a: *Type, b: *Type) bool {
                return a.closure_id < b.closure_id;
            }
        }.lt);
        var key = std.ArrayList(u8).empty;
        for (flat.items, 0..) |c, i| {
            if (i > 0) try key.append(self.arena, ',');
            try key.print(self.arena, "{d}", .{c.closure_id});
        }
        if (self.leaf_closure_unions.get(key.items)) |existing| return existing;
        self.closure_union_counter += 1;
        const t = try self.alloc(.{
            .kind = .closure_union,
            .union_members = try flat.toOwnedSlice(self.arena),
            .union_id = self.closure_union_counter,
        });
        try self.leaf_closure_unions.put(self.arena, key.items, t);
        return t;
    }

    /// The method `name` of a receiver of type `recv`, as a value.
    pub fn mkBound(self: *TypeStore, recv: *Type, name: []const u8) !*Type {
        return self.alloc(.{ .kind = .bound, .elem = recv, .class_name = name });
    }

    /// A generator value over `elem`. `gen_id` names the generated state-machine
    /// struct; reuse an existing id by passing it, or 0 to allocate a new one.
    /// El `gen_id` de lo que da `iter(xs)`: no es un generador del programa
    /// sino el iterador del runtime (`__ZyIter(E)`).
    pub const iter_gen_id: usize = std.math.maxInt(usize);

    pub fn mkGenerator(self: *TypeStore, elem: *Type, gen_id: usize) !*Type {
        const id = if (gen_id != 0) gen_id else blk: {
            self.closure_counter += 1;
            break :blk self.closure_counter;
        };
        return self.alloc(.{ .kind = .generator, .elem = elem, .gen_id = id });
    }
};
