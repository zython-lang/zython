//! `ZY_ALLOC_PROFILE=1`: where the compiler's memory goes. An allocator that
//! passes everything to another one and counts the bytes each call stack
//! asks for; at the end, the stacks that asked for most, with their source
//! lines (to stderr). Only for looking at the compiler itself: it slows it
//! down, and a build of the compiler with its debug information (Debug)
//! names the frames.
const std = @import("std");
const Allocator = std.mem.Allocator;

const depth = 20;

const Site = struct {
    bytes: u64 = 0,
    count: u64 = 0,
    addrs: [depth]usize = @splat(0),
    n: usize = 0,
};

pub const Profiler = struct {
    child: Allocator,
    sites: std.AutoHashMapUnmanaged(u64, Site) = .empty,
    total: u64 = 0,

    pub fn allocator(self: *Profiler) Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn note(self: *Profiler, bytes: usize, ret: usize) void {
        if (bytes == 0) return;
        var buf: [depth + 2]usize = undefined;
        const st = std.debug.captureCurrentStackTrace(.{ .first_address = ret }, &buf);
        const addrs = st.return_addresses;
        var h = std.hash.Wyhash.init(0);
        for (addrs[0..@min(addrs.len, depth)]) |a| h.update(std.mem.asBytes(&a));
        const key = h.final();
        const g = self.sites.getOrPut(std.heap.page_allocator, key) catch return;
        if (!g.found_existing) {
            g.value_ptr.* = .{};
            const n = @min(addrs.len, depth);
            @memcpy(g.value_ptr.addrs[0..n], addrs[0..n]);
            g.value_ptr.n = n;
        }
        g.value_ptr.bytes += bytes;
        g.value_ptr.count += 1;
        self.total += bytes;
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const self: *Profiler = @ptrCast(@alignCast(ctx));
        const p = self.child.rawAlloc(len, alignment, ret) orelse return null;
        self.note(len, ret);
        return p;
    }

    fn resize(ctx: *anyopaque, mem: []u8, alignment: std.mem.Alignment, new_len: usize, ret: usize) bool {
        const self: *Profiler = @ptrCast(@alignCast(ctx));
        if (!self.child.rawResize(mem, alignment, new_len, ret)) return false;
        if (new_len > mem.len) self.note(new_len - mem.len, ret);
        return true;
    }

    fn remap(ctx: *anyopaque, mem: []u8, alignment: std.mem.Alignment, new_len: usize, ret: usize) ?[*]u8 {
        const self: *Profiler = @ptrCast(@alignCast(ctx));
        const p = self.child.rawRemap(mem, alignment, new_len, ret) orelse return null;
        if (new_len > mem.len) self.note(new_len - mem.len, ret);
        return p;
    }

    fn free(ctx: *anyopaque, mem: []u8, alignment: std.mem.Alignment, ret: usize) void {
        const self: *Profiler = @ptrCast(@alignCast(ctx));
        self.child.rawFree(mem, alignment, ret);
    }

    /// The `top` stacks that asked for most, to stderr.
    pub fn report(self: *Profiler, top: usize) void {
        var list = std.ArrayList(Site).empty;
        var it = self.sites.valueIterator();
        while (it.next()) |s| list.append(std.heap.page_allocator, s.*) catch return;
        std.mem.sort(Site, list.items, {}, struct {
            fn gt(_: void, a: Site, b: Site) bool {
                return a.bytes > b.bytes;
            }
        }.gt);
        std.debug.print("== allocations: {d} MB in {d} stacks ==\n", .{ self.total >> 20, list.items.len });
        for (list.items[0..@min(top, list.items.len)], 0..) |*s, i| {
            std.debug.print("\n#{d}: {d} KB in {d} calls\n", .{ i + 1, s.bytes >> 10, s.count });
            const st = std.debug.StackTrace{ .return_addresses = s.addrs[0..s.n], .skipped = .none };
            std.debug.dumpStackTrace(&st);
        }
    }
};
