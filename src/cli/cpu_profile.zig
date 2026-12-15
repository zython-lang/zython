//! `ZY_CPU_PROFILE=<file>`: where the compiler's time goes. Every millisecond
//! of CPU time (`ITIMER_PROF`) the thread that is running is stopped by a
//! signal and its call stack is read by its frame pointers; at the end the
//! stacks go to `<file>`, one per line (return addresses in hex, innermost
//! first), for `tools/cpu_profile.py` to name with addr2line. Only for
//! looking at the compiler itself, built with frame pointers
//! (`zig build -Dframe_pointers=true`), on x86-64 Linux.
const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;

const supported = builtin.os.tag == .linux and builtin.cpu.arch == .x86_64;
const depth = 48;
const cap = 60_000;

var samples: [cap][depth]usize = undefined;
var lens: [cap]u8 = undefined;
var count = std.atomic.Value(usize).init(0);

fn onSignal(_: linux.SIG, _: *const linux.siginfo_t, ctx: ?*anyopaque) callconv(.c) void {
    const i = count.fetchAdd(1, .monotonic);
    if (i >= cap) return;
    const c = std.debug.cpu_context.fromPosixSignalContext(ctx) orelse {
        lens[i] = 0;
        return;
    };
    const rsp: usize = @intCast(c.gprs.get(.rsp));
    var fp: usize = @intCast(c.gprs.get(.rbp));
    samples[i][0] = @intCast(c.gprs.get(.rip));
    var n: usize = 1;
    // (A frame pointer is checked before it is read: within the stack the
    // thread runs on, above the one before.)
    const top = rsp +| (256 << 20);
    while (n < depth and fp >= rsp and fp < top and fp % 8 == 0) {
        const pair: *const [2]usize = @ptrFromInt(fp);
        const next = pair[0];
        const ret = pair[1];
        if (ret == 0) break;
        samples[i][n] = ret;
        n += 1;
        if (next <= fp) break;
        fp = next;
    }
    lens[i] = @intCast(n);
}

fn setTimer(usec: usize) void {
    // (`setitimer` takes a `timeval`: seconds and microseconds, where this
    // declaration names the second field `nsec`.)
    var v = std.mem.zeroes(linux.itimerspec);
    v.it_interval.nsec = @intCast(usec);
    v.it_value.nsec = @intCast(usec);
    _ = linux.setitimer(@intFromEnum(linux.ITIMER.PROF), &v, null);
}

pub fn start() void {
    if (comptime !supported) return;
    const act = linux.Sigaction{
        .handler = .{ .sigaction = onSignal },
        .mask = linux.sigemptyset(),
        .flags = linux.SA.SIGINFO | linux.SA.RESTART,
    };
    _ = linux.sigaction(linux.SIG.PROF, &act, null);
    setTimer(1000);
}

/// The stacks gathered so far, into `path`.
pub fn stop(path: []const u8) void {
    if (comptime !supported) return;
    setTimer(0);
    const n = @min(count.load(.monotonic), cap);
    var out = std.ArrayList(u8).empty;
    defer out.deinit(std.heap.page_allocator);
    for (0..n) |i| {
        for (samples[i][0..lens[i]]) |a| out.print(std.heap.page_allocator, "{x} ", .{a}) catch return;
        out.append(std.heap.page_allocator, '\n') catch return;
    }
    const z = std.heap.page_allocator.dupeZ(u8, path) catch return;
    const fd_rc = linux.open(z.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644);
    if (linux.errno(fd_rc) != .SUCCESS) return;
    const fd: i32 = @intCast(fd_rc);
    defer _ = linux.close(fd);
    var off: usize = 0;
    while (off < out.items.len) {
        const w = linux.write(fd, out.items.ptr + off, out.items.len - off);
        if (linux.errno(w) != .SUCCESS or w == 0) return;
        off += w;
    }
    std.debug.print("cpu profile: {d} samples in {s}\n", .{ n, path });
}
