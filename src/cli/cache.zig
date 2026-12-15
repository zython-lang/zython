//! Zython's build cache: where Zig keeps what it compiles for `zy`, and
//! keeping it bounded.
//!
//! Every program `zy` compiles leaves objects in Zig's cache. Left alone the
//! caches only grow (tens of gigabytes after a few thousand builds), and a
//! `.zig-cache` appears in the user's directory. `zy` gives Zig its own
//! caches under the user's cache directory: a global one (the C library,
//! compiler_rt, Zig's own library: few, used by every build, kept) and a
//! local one (one entry per program built). After each build, once the local
//! one has too many entries, its manifests and its artifacts older than an
//! hour go; a program built again is simply recompiled.
//!
//! `ZY_CACHE_DIR` moves the cache; `ZY_CACHE_ENTRIES` changes the bound
//! (default 600 local entries, about 2 GB).

const std = @import("std");
const Io = std.Io;
const Dir = std.Io.Dir;

/// The cache root: `ZY_CACHE_DIR`, else `%LOCALAPPDATA%\zython` on Windows,
/// `$XDG_CACHE_HOME/zython` or `~/.cache/zython`. Null when there is no home.
pub fn root(arena: std.mem.Allocator, env: anytype) ?[]const u8 {
    if (env.get("ZY_CACHE_DIR")) |d| return d;
    const win = @import("builtin").os.tag == .windows;
    if (win) {
        const d = env.get("LOCALAPPDATA") orelse return null;
        return std.fmt.allocPrint(arena, "{s}\\zython", .{d}) catch null;
    }
    if (env.get("XDG_CACHE_HOME")) |d| return std.fmt.allocPrint(arena, "{s}/zython", .{d}) catch null;
    const h = env.get("HOME") orelse return null;
    return std.fmt.allocPrint(arena, "{s}/.cache/zython", .{h}) catch null;
}

/// The arguments that point Zig at Zython's caches.
pub fn zigArgs(arena: std.mem.Allocator, cache_root: []const u8) ![4][]const u8 {
    return .{
        "--cache-dir",
        try std.fmt.allocPrint(arena, "{s}/zig-local", .{cache_root}),
        "--global-cache-dir",
        try std.fmt.allocPrint(arena, "{s}/zig", .{cache_root}),
    };
}

/// The local cache (one entry per program built) past `max` entries:
/// its manifests (`h/`) go, so Zig rebuilds instead of trusting an
/// artifact that is no longer there, and so do the artifacts (`o/`, `z/`)
/// not written in the last hour (a build running right now keeps its own).
/// The global cache (the C library, compiler_rt, Zig's own library) is
/// bounded by the number of targets and is used by every build: it stays.
pub fn bound(arena: std.mem.Allocator, io: Io, cache_root: []const u8, max: usize) void {
    const local = std.fmt.allocPrint(arena, "{s}/zig-local", .{cache_root}) catch return;
    var d = Dir.cwd().openDir(io, local, .{}) catch return;
    defer d.close(io);
    // Each program leaves its analysed code in `z/` (and objects in `o/`
    // when it has any): that is what grows.
    var n: usize = 0;
    for ([_][]const u8{ "z", "o" }) |sub| {
        var sd = d.openDir(io, sub, .{ .iterate = true }) catch continue;
        defer sd.close(io);
        var it = sd.iterate();
        while (it.next(io) catch null) |_| n += 1;
    }
    if (n <= max) return;
    d.deleteTree(io, "h") catch {};
    const now = Io.Clock.real.now(io).nanoseconds;
    const hour: i96 = 3600 * std.time.ns_per_s;
    for ([_][]const u8{ "o", "z", "tmp" }) |sub| {
        var sd = d.openDir(io, sub, .{ .iterate = true }) catch continue;
        defer sd.close(io);
        var names = std.ArrayList([]const u8).empty;
        var sit = sd.iterate();
        while (sit.next(io) catch null) |e| {
            const st = sd.statFile(io, e.name, .{}) catch continue;
            if (now - st.mtime.nanoseconds < hour) continue;
            names.append(arena, arena.dupe(u8, e.name) catch return) catch return;
        }
        for (names.items) |nm| sd.deleteTree(io, nm) catch {};
    }
}

/// Entries kept in the local cache before it is trimmed: `ZY_CACHE_ENTRIES`,
/// else 600 (about 2 GB).
pub fn maxEntries(env: anytype) usize {
    const v = env.get("ZY_CACHE_ENTRIES") orelse return 600;
    return std.fmt.parseInt(usize, v, 10) catch 600;
}

/// Content-addressed key for a compiled executable: SHA-256 of generated Zig
/// source + effective backend flags + compiler binary identity.
pub fn binKey(zig_src: []const u8, build_argv: []const []const u8, thin_enabled: bool) [64]u8 {
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    h.update("zy-bin-v1\x00");
    h.update(if (thin_enabled) "thin1\x00" else "thin0\x00");
    for (build_argv) |arg| {
        if (std.mem.startsWith(u8, arg, "-femit-bin=")) continue;
        h.update(arg);
        h.update("\x00");
    }
    h.update(zig_src);
    const digest = h.finalResult();
    return std.fmt.bytesToHex(digest, .lower);
}

/// Mark a written binary executable on POSIX systems without spawning a process.
fn makeExecutable(arena: std.mem.Allocator, path: []const u8) void {
    const os = @import("builtin").os.tag;
    if (os == .linux) {
        const z = arena.dupeZ(u8, path) catch return;
        _ = std.os.linux.fchmodat(std.os.linux.AT.FDCWD, z.ptr, 0o755);
    } else if (os != .windows) {
        const z = arena.dupeZ(u8, path) catch return;
        _ = std.c.chmod(z.ptr, 0o755);
    }
}

/// Look up a prebuilt executable in `<cache_root>/bin/<key>` and materialize it
/// at `exe_path`. Returns true on hit.
pub fn binLookup(arena: std.mem.Allocator, io: Io, cache_root: []const u8, key: *const [64]u8, exe_path: []const u8) bool {
    const cached = std.fmt.allocPrint(arena, "{s}/bin/{s}", .{ cache_root, key.* }) catch return false;
    const data = Dir.cwd().readFileAlloc(io, cached, arena, .limited(512 << 20)) catch return false;
    if (data.len == 0) return false;
    Dir.cwd().writeFile(io, .{ .sub_path = exe_path, .data = data }) catch return false;
    makeExecutable(arena, exe_path);
    return true;
}

/// Atomically store `exe_path` into `<cache_root>/bin/<key>` and bound the
/// binary cache to `max_bins` entries.
pub fn binStore(arena: std.mem.Allocator, io: Io, cache_root: []const u8, key: *const [64]u8, exe_path: []const u8) void {
    const bin_dir = std.fmt.allocPrint(arena, "{s}/bin", .{cache_root}) catch return;
    Dir.cwd().createDirPath(io, bin_dir) catch return;
    const data = Dir.cwd().readFileAlloc(io, exe_path, arena, .limited(512 << 20)) catch return;
    if (data.len == 0) return;
    const now = Io.Clock.real.now(io).nanoseconds;
    const tmp = std.fmt.allocPrint(arena, "{s}/{s}.tmp.{d}", .{ bin_dir, key.*, now }) catch return;
    const dst = std.fmt.allocPrint(arena, "{s}/{s}", .{ bin_dir, key.* }) catch return;
    Dir.cwd().writeFile(io, .{ .sub_path = tmp, .data = data }) catch return;
    Dir.cwd().rename(tmp, Dir.cwd(), dst, io) catch {
        Dir.cwd().deleteFile(io, tmp) catch {};
        return;
    };
    boundBins(arena, io, bin_dir, 256);
}

fn boundBins(arena: std.mem.Allocator, io: Io, bin_dir: []const u8, max_bins: usize) void {
    var d = Dir.cwd().openDir(io, bin_dir, .{ .iterate = true }) catch return;
    defer d.close(io);
    const Entry = struct { name: []const u8, mtime: i96 };
    var list = std.ArrayList(Entry).empty;
    var it = d.iterate();
    while (it.next(io) catch null) |e| {
        if (std.mem.indexOf(u8, e.name, ".tmp.") != null) continue;
        const st = d.statFile(io, e.name, .{}) catch continue;
        list.append(arena, .{
            .name = arena.dupe(u8, e.name) catch return,
            .mtime = st.mtime.nanoseconds,
        }) catch return;
    }
    if (list.items.len <= max_bins) return;
    std.mem.sort(Entry, list.items, {}, struct {
        fn lt(_: void, a: Entry, b: Entry) bool {
            return a.mtime < b.mtime;
        }
    }.lt);
    const to_del = list.items.len - max_bins;
    for (list.items[0..to_del]) |e| d.deleteFile(io, e.name) catch {};
}
