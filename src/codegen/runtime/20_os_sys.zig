// ---- runtime/20_os_sys.zig ----
// ---- os: procesos ----
// `fork`, `wait` y compañía, tal cual los expone Python. `wait`/`waitpid`
// devuelven `(pid, estado)`, no solo el pid.
const __zy_c_getpid = @extern(*const fn () callconv(.c) c_int, .{ .name = "getpid" });
const __zy_c_getppid = @extern(*const fn () callconv(.c) c_int, .{ .name = "getppid" });
fn __zy_os_fork() ZyInt {
    // Como en Python: `os.fork` no existe en Windows.
    if (comptime __zy_is_windows) @compileError("os.fork is not available on Windows (use threading or multiprocessing)");
    return ZyInt.fromI64(@intCast(__zy_c_fork()));
}
/// `os.isatty(fd)`.
fn __zy_os_isatty(n: i64) bool {
    if (comptime __zy_is_wasm) return false;
    if (comptime @import("builtin").os.tag == .windows) return false;
    if (n < 0) return false;
    return std.c.isatty(@intCast(n)) == 1;
}
fn __zy_os_getpid() ZyInt { return ZyInt.fromI64(@intCast(__zy_c_getpid())); }
fn __zy_os_getuid() ZyInt { return ZyInt.fromI64(if (comptime __zy_is_windows or __zy_is_wasm) 0 else @intCast(std.c.getuid())); }
fn __zy_os_geteuid() ZyInt { return ZyInt.fromI64(if (comptime __zy_is_windows or __zy_is_wasm) 0 else @intCast(std.c.geteuid())); }
fn __zy_os_getgid() ZyInt { return ZyInt.fromI64(if (comptime __zy_is_windows or __zy_is_wasm) 0 else @intCast(std.c.getgid())); }
fn __zy_os_getegid() ZyInt { return ZyInt.fromI64(if (comptime __zy_is_windows or __zy_is_wasm) 0 else @intCast(std.c.getegid())); }
fn __zy_os_strerror(n: i64) []const u8 {
    if (comptime __zy_is_windows or __zy_is_wasm) return "Unknown error";
    return std.mem.span(__zy_cstat.strerror(@intCast(n)));
}
fn __zy_os_fspath(p: anytype) @TypeOf(p) {
    // (A value of no fixed type holding a path-like object: its
    // `__fspath__()`, as `os.fspath` gives.)
    if (comptime @TypeOf(p) == ZyAny) {
        const v = p.unview();
        if (v == .obj) for (v.obj.vt.meths) |m| if (std.mem.eql(u8, m, "__fspath__")) return __zy_dyn_callmethod(v, "__fspath__", .{}, __zy_kwdict(.{}));
    }
    return p;
}
/// `os.stat(p)` / `os.lstat(p)` (con la biblioteca de C).
const __ZyStatResult = struct {
    pub const __zy_pyname = "os.stat_result";
    mode: i64 = 0, ino: i64 = 0, dev: i64 = 0, nlink: i64 = 0, uid: i64 = 0, gid: i64 = 0, size: i64 = 0,
    atime: f64 = 0, mtime: f64 = 0, ctime: f64 = 0,
    /// The same times in whole nanoseconds (`st_mtime_ns`).
    atime_ns: i64 = 0, mtime_ns: i64 = 0, ctime_ns: i64 = 0,
};
/// `strerror` (and, off Linux, `stat`/`lstat`) of the C library: on Linux
/// the standard library leaves them out, and `stat` goes through `statx`.
const __zy_cstat = if (@import("builtin").os.tag == .linux) struct {
    extern "c" fn strerror(code: c_int) [*:0]const u8;
} else struct {
    const stat = std.c.stat;
    const lstat = std.c.lstat;
    extern "c" fn strerror(code: c_int) [*:0]const u8;
};
fn __zy_os_stat_impl(path: []const u8, follow: bool) __zy_RErr!__ZyStatResult {
    return __zy_os_stat_at(__zy_os_at_cwd, path, follow);
}
/// The directory a path is relative to: the current one, or `dir_fd`
/// (`os.stat(name, dir_fd=fd)`), which only POSIX has (CPython's
/// NotImplementedError elsewhere).
const __zy_os_at_cwd: c_int = if (__zy_is_windows or __zy_is_wasm) -100 else std.posix.AT.FDCWD;
fn __zy_os_dirfd(dir_fd: anytype, comptime what: []const u8) __zy_RErr!c_int {
    const fd = __zy_native_opt_i64(dir_fd) orelse return __zy_os_at_cwd;
    if (comptime __zy_is_windows or __zy_is_wasm) return __zy_raise(__ZY_NOT_IMPLEMENTED_ERROR, what ++ " unavailable on this platform");
    return @intCast(fd);
}
fn __zy_os_stat_at(dirfd: c_int, path: []const u8, follow: bool) __zy_RErr!__ZyStatResult {
    if (comptime __zy_is_windows or __zy_is_wasm) return __zy_raise(__ZY_OS_ERROR, "os.stat is not available on this target");
    const z = __zy_str_alloc().dupeZ(u8, path) catch @panic("MemoryError");
    if (comptime @import("builtin").os.tag == .linux) {
        // Linux: `statx` (the C library's `struct stat` is not described
        // for this target).
        const L = std.os.linux;
        var sx: L.Statx = undefined;
        const flags: u32 = if (follow) 0 else L.AT.SYMLINK_NOFOLLOW;
        const mask: L.STATX = .{ .TYPE = true, .MODE = true, .NLINK = true, .UID = true, .GID = true, .ATIME = true, .MTIME = true, .CTIME = true, .INO = true, .SIZE = true };
        if (std.c.statx(dirfd, z, flags, mask, &sx) != 0) {
            const code: i64 = @intCast(std.c._errno().*);
            const e: std.posix.E = @enumFromInt(@as(u16, @intCast(code)));
            const msg = std.fmt.allocPrint(__zy_str_alloc(), "[Errno {d}] {s}: '{s}'", .{ code, std.mem.span(__zy_cstat.strerror(@intCast(code))), path }) catch "OSError";
            return __zy_raise(if (e == .NOENT) __ZY_FILE_NOT_FOUND_ERROR else if (e == .ACCES or e == .PERM) __ZY_PERMISSION_ERROR else __ZY_OS_ERROR, msg);
        }
        const tsx = struct {
            fn f(t: L.statx_timestamp) f64 {
                return @as(f64, @floatFromInt(t.sec)) + @as(f64, @floatFromInt(t.nsec)) / 1e9;
            }
            fn n(t: L.statx_timestamp) i64 {
                return @as(i64, t.sec) * 1_000_000_000 + @as(i64, t.nsec);
            }
        };
        const maj: u64 = sx.dev_major;
        const min: u64 = sx.dev_minor;
        const dev: u64 = ((maj & 0xfffff000) << 32) | ((maj & 0xfff) << 8) | ((min & 0xffffff00) << 12) | (min & 0xff);
        return .{
            .mode = @intCast(sx.mode), .ino = @intCast(sx.ino), .dev = @intCast(dev), .nlink = @intCast(sx.nlink),
            .uid = @intCast(sx.uid), .gid = @intCast(sx.gid), .size = @intCast(sx.size),
            .atime = tsx.f(sx.atime), .mtime = tsx.f(sx.mtime), .ctime = tsx.f(sx.ctime),
            .atime_ns = tsx.n(sx.atime), .mtime_ns = tsx.n(sx.mtime), .ctime_ns = tsx.n(sx.ctime),
        };
    } else return __zy_os_stat_libc(dirfd, z, path, follow);
}
fn __zy_os_stat_libc(dirfd: c_int, z: [:0]const u8, path: []const u8, follow: bool) __zy_RErr!__ZyStatResult {
    var st: std.c.Stat = undefined;
    const rc = if (dirfd != __zy_os_at_cwd)
        std.c.fstatat(dirfd, z, &st, if (follow) 0 else std.posix.AT.SYMLINK_NOFOLLOW)
    else if (follow) __zy_cstat.stat(z, &st) else __zy_cstat.lstat(z, &st);
    if (rc != 0) {
        const code: i64 = @intCast(std.c._errno().*);
        const e: std.posix.E = @enumFromInt(@as(u16, @intCast(code)));
        const msg = std.fmt.allocPrint(__zy_str_alloc(), "[Errno {d}] {s}: '{s}'", .{ code, std.mem.span(__zy_cstat.strerror(@intCast(code))), path }) catch "OSError";
        return __zy_raise(if (e == .NOENT) __ZY_FILE_NOT_FOUND_ERROR else if (e == .ACCES or e == .PERM) __ZY_PERMISSION_ERROR else __ZY_OS_ERROR, msg);
    }
    const ts = struct {
        fn f(t: std.c.timespec) f64 {
            return @as(f64, @floatFromInt(t.sec)) + @as(f64, @floatFromInt(t.nsec)) / 1e9;
        }
    };
    return .{
        .mode = @intCast(st.mode), .ino = @intCast(st.ino), .dev = @intCast(st.dev), .nlink = @intCast(st.nlink),
        .uid = @intCast(st.uid), .gid = @intCast(st.gid), .size = @intCast(st.size),
        .atime = ts.f(st.atime()), .mtime = ts.f(st.mtime()), .ctime = ts.f(st.ctime()),
            .atime_ns = ts.n(st.atime()), .mtime_ns = ts.n(st.mtime()), .ctime_ns = ts.n(st.ctime()),
    };
}
/// `os.stat(path, *, dir_fd=None, follow_symlinks=True)`.
fn __zy_os_stat_try(p: anytype, dir_fd: anytype, follow_symlinks: bool) __zy_RErr!__ZyStatResult {
    return __zy_os_stat_at(try __zy_os_dirfd(dir_fd, "dir_fd"), __zy_bytes_of(p), follow_symlinks);
}
/// `OSError` from the C library's `errno`, with Python's message.
fn __zy_os_errno_raise(what: []const u8) __zy_RErr {
    const code: i64 = @intCast(std.c._errno().*);
    const e: std.posix.E = @enumFromInt(@as(u16, @intCast(code)));
    const msg = std.fmt.allocPrint(__zy_str_alloc(), "[Errno {d}] {s}{s}{s}", .{ code, std.mem.span(__zy_cstat.strerror(@intCast(code))), if (what.len > 0) ": " else "", what }) catch "OSError";
    return __zy_raise(if (e == .NOENT) __ZY_FILE_NOT_FOUND_ERROR else if (e == .ACCES or e == .PERM) __ZY_PERMISSION_ERROR else if (e == .EXIST) __ZY_FILE_EXISTS_ERROR else __ZY_OS_ERROR, msg);
}
/// `os.fstat(fd)`: the `stat` of an open file.
fn __zy_os_fstat_try(fd_in: anytype) __zy_RErr!__ZyStatResult {
    if (comptime __zy_is_windows or __zy_is_wasm) return __zy_raise(__ZY_OS_ERROR, "os.fstat is not available on this target");
    const fd: c_int = @intCast(__zy_i64(fd_in));
    if (comptime @import("builtin").os.tag == .linux) {
        const L = std.os.linux;
        var sx: L.Statx = undefined;
        const mask: L.STATX = .{ .TYPE = true, .MODE = true, .NLINK = true, .UID = true, .GID = true, .ATIME = true, .MTIME = true, .CTIME = true, .INO = true, .SIZE = true };
        if (std.c.statx(fd, "", L.AT.EMPTY_PATH, mask, &sx) != 0) return __zy_os_errno_raise("");
        const tsx = struct {
            fn f(t: L.statx_timestamp) f64 {
                return @as(f64, @floatFromInt(t.sec)) + @as(f64, @floatFromInt(t.nsec)) / 1e9;
            }
            fn n(t: L.statx_timestamp) i64 {
                return @as(i64, t.sec) * 1_000_000_000 + @as(i64, t.nsec);
            }
        };
        return .{
            .mode = @intCast(sx.mode), .ino = @intCast(sx.ino), .dev = 0, .nlink = @intCast(sx.nlink),
            .uid = @intCast(sx.uid), .gid = @intCast(sx.gid), .size = @intCast(sx.size),
            .atime = tsx.f(sx.atime), .mtime = tsx.f(sx.mtime), .ctime = tsx.f(sx.ctime),
            .atime_ns = tsx.n(sx.atime), .mtime_ns = tsx.n(sx.mtime), .ctime_ns = tsx.n(sx.ctime),
        };
    } else {
        var st: std.c.Stat = undefined;
        if (std.c.fstat(fd, &st) != 0) return __zy_os_errno_raise("");
        const ts = struct {
            fn f(t: std.c.timespec) f64 {
                return @as(f64, @floatFromInt(t.sec)) + @as(f64, @floatFromInt(t.nsec)) / 1e9;
            }
            fn n(t: std.c.timespec) i64 {
                return @as(i64, @intCast(t.sec)) * 1_000_000_000 + @as(i64, @intCast(t.nsec));
            }
        };
        return .{
            .mode = @intCast(st.mode), .ino = @intCast(st.ino), .dev = @intCast(st.dev), .nlink = @intCast(st.nlink),
            .uid = @intCast(st.uid), .gid = @intCast(st.gid), .size = @intCast(st.size),
            .atime = ts.f(st.atime()), .mtime = ts.f(st.mtime()), .ctime = ts.f(st.ctime()),
            .atime_ns = ts.n(st.atime()), .mtime_ns = ts.n(st.mtime()), .ctime_ns = ts.n(st.ctime()),
        };
    }
}
fn __zy_os_fstat(fd: anytype) __ZyStatResult { return __zy_os_fstat_try(fd) catch __zy_unhandled(); }
/// `os.open(path, flags, mode=0o777, *, dir_fd=None)`: a file descriptor.
fn __zy_os_open_try(path: anytype, flags: anytype, mode: anytype, dir_fd: anytype) __zy_RErr!ZyInt {
    if (comptime __zy_is_windows or __zy_is_wasm) return __zy_raise(__ZY_OS_ERROR, "os.open is not available on this target");
    const at = try __zy_os_dirfd(dir_fd, "dir_fd");
    const p = __zy_bytes_of(path);
    const z = __zy_str_alloc().dupeZ(u8, p) catch @panic("MemoryError");
    const fd = std.c.openat(at, z, @bitCast(@as(u32, @intCast(__zy_i64(flags)))), @as(std.c.mode_t, @intCast(__zy_i64(mode))));
    if (fd < 0) return __zy_os_errno_raise(std.fmt.allocPrint(__zy_str_alloc(), "'{s}'", .{p}) catch p);
    return ZyInt.fromI64(fd);
}
fn __zy_os_open(path: anytype, flags: anytype, mode: anytype, dir_fd: anytype) ZyInt { return __zy_os_open_try(path, flags, mode, dir_fd) catch __zy_unhandled(); }
fn __zy_os_close_try(fd: anytype) __zy_RErr!void {
    if (comptime __zy_is_wasm) return;
    if (std.c.close(@intCast(__zy_i64(fd))) != 0) return __zy_os_errno_raise("");
}
fn __zy_os_close(fd: anytype) void { __zy_os_close_try(fd) catch __zy_unhandled(); }
/// `os.write(fd, data)`: how many bytes went out.
fn __zy_os_write_try(fd: anytype, data: anytype) __zy_RErr!ZyInt {
    const b = __zy_bytes_of(data);
    const n = std.c.write(@intCast(__zy_i64(fd)), b.ptr, b.len);
    if (n < 0) return __zy_os_errno_raise("");
    return ZyInt.fromI64(@intCast(n));
}
fn __zy_os_write(fd: anytype, data: anytype) ZyInt { return __zy_os_write_try(fd, data) catch __zy_unhandled(); }
/// `os.read(fd, n)`: up to `n` bytes.
fn __zy_os_read_try(fd: anytype, n: anytype) __zy_RErr!ZyBytes {
    const want: usize = @intCast(@max(__zy_i64(n), 0));
    const buf = __zy_str_alloc().alloc(u8, want) catch @panic("MemoryError");
    const got = std.c.read(@intCast(__zy_i64(fd)), buf.ptr, buf.len);
    if (got < 0) return __zy_os_errno_raise("");
    return ZyBytes.fromSlice(buf[0..@intCast(got)]);
}
fn __zy_os_read(fd: anytype, n: anytype) ZyBytes { return __zy_os_read_try(fd, n) catch __zy_unhandled(); }
/// `os.chmod(path, mode, *, dir_fd=None, follow_symlinks=True)`. Linux
/// cannot change a symlink's own mode: CPython's NotImplementedError there.
fn __zy_os_chmod_try(path: anytype, mode: anytype, dir_fd: anytype, follow_symlinks: bool) __zy_RErr!void {
    if (comptime __zy_is_windows or __zy_is_wasm) return;
    const at = try __zy_os_dirfd(dir_fd, "dir_fd");
    if (!follow_symlinks and comptime @import("builtin").os.tag == .linux) return __zy_raise(__ZY_NOT_IMPLEMENTED_ERROR, "chmod: follow_symlinks unavailable on this platform");
    const p = __zy_bytes_of(path);
    const z = __zy_str_alloc().dupeZ(u8, p) catch @panic("MemoryError");
    if (std.c.fchmodat(at, z, @intCast(__zy_i64(mode)), if (follow_symlinks) 0 else std.posix.AT.SYMLINK_NOFOLLOW) != 0) return __zy_os_errno_raise(std.fmt.allocPrint(__zy_str_alloc(), "'{s}'", .{p}) catch p);
}
fn __zy_os_chmod(path: anytype, mode: anytype, dir_fd: anytype, follow_symlinks: bool) void { __zy_os_chmod_try(path, mode, dir_fd, follow_symlinks) catch __zy_unhandled(); }
/// `os.utime(path, times=None, *, ns=None, dir_fd=None,
/// follow_symlinks=True)`: the access and modification times, now (no
/// `times` nor `ns`), from `(atime, mtime)` in seconds or from `ns` in
/// nanoseconds; CPython's errors.
fn __zy_os_utime_try(path: anytype, times: anytype, ns: anytype, dir_fd: anytype, follow_symlinks: bool) __zy_RErr!void {
    if (comptime __zy_is_windows or __zy_is_wasm) return;
    const at = try __zy_os_dirfd(dir_fd, "dir_fd");
    const p = __zy_bytes_of(path);
    const z = __zy_str_alloc().dupeZ(u8, p) catch @panic("MemoryError");
    const tv = ZyAny.from(times);
    const nv = ZyAny.from(ns);
    if (tv != .none and nv != .none) return __zy_raise(__ZY_VALUE_ERROR, "utime: you may specify either 'times' or 'ns' but not both");
    var ts: [2]std.c.timespec = undefined;
    var tp: ?*const [2]std.c.timespec = null;
    if (tv != .none) {
        if (tv != .tuple) return __zy_raise(__ZY_TYPE_ERROR, "utime: 'times' must be either a tuple of two ints or None");
        const xs = tv.iterSlice();
        if (xs.len != 2) return __zy_raise(__ZY_TYPE_ERROR, "utime: 'times' must be either a tuple of two ints or None");
        for (xs, 0..) |x, i| {
            const f = x.asF64();
            const sec = @floor(f);
            ts[i] = .{ .sec = @intFromFloat(sec), .nsec = @intFromFloat((f - sec) * 1e9) };
        }
        tp = &ts;
    } else if (nv != .none) {
        if (nv != .tuple) return __zy_raise(__ZY_TYPE_ERROR, "utime: 'ns' must be a tuple of two ints");
        const xs = nv.iterSlice();
        if (xs.len != 2) return __zy_raise(__ZY_TYPE_ERROR, "utime: 'ns' must be a tuple of two ints");
        for (xs, 0..) |x, i| {
            const n = x.asZyInt().toI64();
            ts[i] = .{ .sec = @divFloor(n, 1_000_000_000), .nsec = @mod(n, 1_000_000_000) };
        }
        tp = &ts;
    }
    if (std.c.utimensat(at, z, tp, if (follow_symlinks) 0 else std.posix.AT.SYMLINK_NOFOLLOW) != 0) return __zy_os_errno_raise(std.fmt.allocPrint(__zy_str_alloc(), "'{s}'", .{p}) catch p);
}
fn __zy_os_utime(path: anytype, times: anytype, ns: anytype, dir_fd: anytype, follow_symlinks: bool) void {
    __zy_os_utime_try(path, times, ns, dir_fd, follow_symlinks) catch __zy_unhandled();
}
/// `os.fdopen(fd, mode)`: a file object on the descriptor.
const __zy_c_fdopen = @extern(*const fn (c_int, [*:0]const u8) callconv(.c) ?*anyopaque, .{ .name = "fdopen" });
/// `os.fdopen(fd, mode='r', buffering=-1, encoding=None, errors=None,
/// newline=None, closefd=True, opener=None)`: CPython's passes them all to
/// `open()`, and so here (runtime/25_image.zig: `__zy_file_from_fd`, the
/// text layer).
const __zy_c_setvbuf = @extern(*const fn (?*anyopaque, ?[*]u8, c_int, usize) callconv(.c) c_int, .{ .name = "setvbuf" });
fn __zy_os_fdopen_open_try(fd: anytype, mode: anytype, buffering: i64, encoding: anytype, errors: anytype, newline: anytype, closefd: bool, opener: anytype) __zy_RErr!__ZyFile {
    // (`opener` is only for a path: with a descriptor CPython never calls it.)
    _ = opener;
    const m: []const u8 = __zy_open_opt_text(mode) orelse "r";
    const binary = std.mem.indexOfScalar(u8, m, 'b') != null;
    try __zy_file_text_check(binary, buffering, encoding, errors, newline);
    const f = try __zy_file_from_fd(__zy_i64(fd), m, closefd);
    try __zy_file_text_setup(f, binary, buffering, encoding, errors, newline);
    return f;
}
fn __zy_os_fdopen_open(fd: anytype, mode: anytype, buffering: i64, encoding: anytype, errors: anytype, newline: anytype, closefd: bool, opener: anytype) __ZyFile {
    return __zy_os_fdopen_open_try(fd, mode, buffering, encoding, errors, newline, closefd, opener) catch __zy_unhandled();
}
fn __zy_os_fdopen(fd: anytype, mode: anytype) __ZyFile {
    const n: i32 = @intCast(__zy_i64(fd));
    // The standard streams write through the same path as `print`.
    if (n == 1 or n == 2) return .{ .fd = n };
    const m: []const u8 = if (comptime @TypeOf(mode) == @TypeOf(null)) "r" else __zy_bytes_of(mode);
    var buf: [8:0]u8 = .{0} ** 8;
    var k: usize = 0;
    for (m) |ch| if (ch != 't' and k < 7) {
        buf[k] = ch;
        k += 1;
    };
    if (k == 0) buf[0] = 'r';
    return .{ .h = __zy_c_fdopen(n, &buf) };
}
fn __zy_os_stat(p: anytype, dir_fd: anytype, follow_symlinks: bool) __ZyStatResult { return __zy_os_stat_try(p, dir_fd, follow_symlinks) catch __zy_unhandled(); }
/// `os.lstat(path, *, dir_fd=None)`.
fn __zy_os_lstat_try(p: anytype, dir_fd: anytype) __zy_RErr!__ZyStatResult { return __zy_os_stat_at(try __zy_os_dirfd(dir_fd, "dir_fd"), __zy_bytes_of(p), false); }
fn __zy_os_lstat(p: anytype, dir_fd: anytype) __ZyStatResult { return __zy_os_lstat_try(p, dir_fd) catch __zy_unhandled(); }
/// The fields of `uname(2)`: sysname, nodename, release, version, machine.
fn __zy_os__uname_try() __zy_RErr!ZyList([]const u8) {
    if (comptime __zy_is_windows or __zy_is_wasm) return __zy_raise(__ZY_OS_ERROR, "os.uname is not available on this target");
    const u = std.posix.uname();
    var out = ZyList([]const u8).init();
    inline for (.{ &u.sysname, &u.nodename, &u.release, &u.version, &u.machine }) |f| {
        out.append(__zy_str_alloc().dupe(u8, std.mem.sliceTo(f, 0)) catch @panic("MemoryError"));
    }
    return out;
}
fn __zy_os__uname() ZyList([]const u8) { return __zy_os__uname_try() catch __zy_unhandled(); }
/// `os.readlink(path, *, dir_fd=None)`: the target of a symbolic link, a
/// str for a str path and bytes for a bytes path.
fn __zy_os_readlink_try(p: anytype, dir_fd: anytype) __zy_RErr!@TypeOf(p) {
    if (comptime __zy_is_windows or __zy_is_wasm) return __zy_raise(__ZY_OS_ERROR, "os.readlink is not available on this target");
    const at = try __zy_os_dirfd(dir_fd, "dir_fd");
    const path = __zy_bytes_of(p);
    const z = __zy_str_alloc().dupeZ(u8, path) catch @panic("MemoryError");
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = std.c.readlinkat(at, z.ptr, &buf, buf.len);
    if (n < 0) return __zy_os_raise(path);
    const target = __zy_str_alloc().dupe(u8, buf[0..@intCast(n)]) catch @panic("MemoryError");
    const T = @TypeOf(p);
    if (comptime T == ZyBytes) return ZyBytes.fromSlice(target);
    if (comptime T == ZyAny) return if (p.builtinValue() == .str) ZyAny.from(target) else ZyAny.from(ZyBytes.fromSlice(target));
    return target;
}
fn __zy_os_readlink(p: anytype, dir_fd: anytype) @TypeOf(p) { return __zy_os_readlink_try(p, dir_fd) catch __zy_unhandled(); }
fn __zy_stat_mode(s: __ZyStatResult) ZyInt { return ZyInt.fromI64(s.mode); }
fn __zy_stat_ino(s: __ZyStatResult) ZyInt { return ZyInt.fromI64(s.ino); }
fn __zy_stat_dev(s: __ZyStatResult) ZyInt { return ZyInt.fromI64(s.dev); }
fn __zy_stat_nlink(s: __ZyStatResult) ZyInt { return ZyInt.fromI64(s.nlink); }
fn __zy_stat_uid(s: __ZyStatResult) ZyInt { return ZyInt.fromI64(s.uid); }
fn __zy_stat_gid(s: __ZyStatResult) ZyInt { return ZyInt.fromI64(s.gid); }
fn __zy_stat_size(s: __ZyStatResult) ZyInt { return ZyInt.fromI64(s.size); }
fn __zy_stat_atime(s: __ZyStatResult) f64 { return s.atime; }
fn __zy_stat_mtime(s: __ZyStatResult) f64 { return s.mtime; }
fn __zy_stat_ctime(s: __ZyStatResult) f64 { return s.ctime; }
fn __zy_stat_atime_ns(s: __ZyStatResult) ZyInt { return ZyInt.fromI64(s.atime_ns); }
fn __zy_stat_mtime_ns(s: __ZyStatResult) ZyInt { return ZyInt.fromI64(s.mtime_ns); }
fn __zy_stat_ctime_ns(s: __ZyStatResult) ZyInt { return ZyInt.fromI64(s.ctime_ns); }
/// The size of the terminal on standard output, `(0, 0)` when it is
/// not a terminal (what `shutil.get_terminal_size` falls back from).
fn __zy_os__term_size() struct { ZyInt, ZyInt } {
    if (comptime __zy_is_windows or __zy_is_wasm) return .{ ZyInt.fromI64(0), ZyInt.fromI64(0) };
    var ws: std.posix.winsize = .{ .row = 0, .col = 0, .xpixel = 0, .ypixel = 0 };
    if (std.c.ioctl(1, std.c.T.IOCGWINSZ, &ws) != 0) return .{ ZyInt.fromI64(0), ZyInt.fromI64(0) };
    return .{ ZyInt.fromI64(ws.col), ZyInt.fromI64(ws.row) };
}
fn __zy_os_getppid() ZyInt { return ZyInt.fromI64(@intCast(__zy_c_getppid())); }
fn __zy_os__exit(code: i64) void { __zy_c_uexit(@intCast(code)); }
fn __zy_os_waitpid(pid: i64, flags: i64) struct { ZyInt, ZyInt } {
    if (comptime __zy_is_windows) @compileError("os.waitpid and os.wait are not available on Windows");
    var st: c_int = 0;
    const got = __zy_c_waitpid(@intCast(pid), &st, @intCast(flags));
    return .{ ZyInt.fromI64(@intCast(got)), ZyInt.fromI64(@intCast(st)) };
}
fn __zy_os_wait() struct { ZyInt, ZyInt } { return __zy_os_waitpid(-1, 0); }

/// `sys.exit(code)`, `exit()`, `quit()`: lanza `SystemExit`, como en
/// Python (se puede capturar y los `finally` corren). Si nadie la captura,
/// el programa termina con ese código; un texto se escribe en stderr y el
/// código es 1.
/// A name bound nowhere, read: `NameError: name 'x' is not defined`.
/// The module's names given when it runs (`globals()["x"] = v`,
/// `exec("x = 1")`), kept in the one dict `globals()` gives: a name the
/// program reads that no statement binds is looked up there.
var __zy_xglobals: ?*ZyDict([]const u8, ZyAny) = null;
fn __zy_xglobals_dict() *ZyDict([]const u8, ZyAny) {
    if (__zy_xglobals) |d| return d;
    const d = __zy_pool_create(ZyDict([]const u8, ZyAny));
    d.* = ZyDict([]const u8, ZyAny).init();
    __zy_xglobals = d;
    return d;
}
/// `globals()`: the module's names as they are now (`snap`) in the dict
/// that keeps those given when it runs; what is stored in it stays.
fn __zy_globals_live(snap: ZyDict([]const u8, ZyAny)) ZyDict([]const u8, ZyAny) {
    const d = __zy_xglobals_dict();
    for (snap.items.items) |e| if (e.used) d.put(e.key, e.value);
    return d.*;
}
/// What `exec(code)` left in the module's dict (`__g`): kept.
fn __zy_xglobals_merge(g: anytype) void {
    const d = __zy_xglobals_dict();
    for (g.items.items) |e| if (e.used) d.put(e.key, e.value);
}
fn __zy_sys___zy_undefined_try(name: []const u8) __zy_RErr!ZyAny {
    if (__zy_xglobals) |d| if (d.get(name)) |v| return v;
    return __zy_raise(__ZY_NAME_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "name '{s}' is not defined", .{name}) catch "name is not defined");
}
/// `sys.last_exc = v` (a name bound nowhere else): kept for those reads.
fn __zy_sys___zy_undefined_set(name: []const u8, v: anytype) void {
    __zy_xglobals_dict().put(name, ZyAny.from(v));
}
fn __zy_sys___zy_undefined(name: []const u8) ZyAny {
    return __zy_sys___zy_undefined_try(name) catch __zy_unhandled();
}
/// An operation the value's type does not support: `TypeError: <msg>`.
fn __zy_sys___zy_type_error_try(msg: []const u8) __zy_RErr!ZyAny {
    return __zy_raise(__ZY_TYPE_ERROR, msg);
}
fn __zy_sys___zy_type_error(msg: []const u8) ZyAny {
    return __zy_sys___zy_type_error_try(msg) catch __zy_unhandled();
}
/// A value of the right type the operation refuses: `ValueError: <msg>`.
fn __zy_sys___zy_value_error_try(msg: []const u8) __zy_RErr!ZyAny {
    return __zy_raise(__ZY_VALUE_ERROR, msg);
}
fn __zy_sys___zy_value_error(msg: []const u8) ZyAny {
    return __zy_sys___zy_value_error_try(msg) catch __zy_unhandled();
}
/// `gc.collect()`: a collection of the heap now (the `__del__` of what it
/// finds unreachable run); how many such objects it found.
fn __zy_sys___zy_gc_collect() i64 {
    const before = __ZyGc.finalized;
    if (!__ZyGc.collecting) __ZyGc.collectHere();
    return @intCast(__ZyGc.finalized - before);
}
/// An index the value does not have: `IndexError: <msg>`.
fn __zy_sys___zy_index_error_try(msg: []const u8) __zy_RErr!ZyAny {
    return __zy_raise(__ZY_INDEX_ERROR, msg);
}
fn __zy_sys___zy_index_error(msg: []const u8) ZyAny {
    return __zy_sys___zy_index_error_try(msg) catch __zy_unhandled();
}
/// The TypeError about a value, once it is computed (`for x in f()`).
fn __zy_sys___zy_type_error_after_try(v: anytype, msg: []const u8) __zy_RErr!ZyAny {
    _ = v;
    return __zy_raise(__ZY_TYPE_ERROR, msg);
}
fn __zy_sys___zy_type_error_after(v: anytype, msg: []const u8) ZyAny {
    return __zy_sys___zy_type_error_after_try(v, msg) catch __zy_unhandled();
}
/// `x.m` that the type of `x` has not: AttributeError when it runs.
fn __zy_sys___zy_attr_error_try(msg: []const u8) __zy_RErr!ZyAny {
    return __zy_raise(__ZY_ATTRIBUTE_ERROR, msg);
}
fn __zy_sys___zy_attr_missing_try(msg: []const u8, key: []const u8) __zy_RErr!ZyAny {
    if (__zy_xglobals) |d| if (d.get(key)) |v| return v;
    return __zy_raise(__ZY_ATTRIBUTE_ERROR, msg);
}
fn __zy_sys___zy_attr_missing(msg: []const u8, key: []const u8) ZyAny {
    return __zy_sys___zy_attr_missing_try(msg, key) catch __zy_unhandled();
}
fn __zy_sys___zy_attr_get_try(o: anytype, name0: anytype) __zy_RErr!ZyAny {
    const name = __zy_attr_name(name0);
    if (try __zy_getattr_full_try(o, name)) |v| return v;
    __zy_no_attr_set(__zy_attr_owner(o), name);
    return error.ZyRaise;
}
/// `cls.__subclasses__()` of a class (the program's or one made when it
/// runs): the list of the classes built directly on it.
fn __zy_sys___zy_subclasses(cls: anytype) ZyAny {
    const v = ZyAny.from(cls);
    if (v == .obj and v.obj.vt == __zy_obj_vt(__ZyClassObj)) return ZyAny.from(__zy_class_subclasses(@ptrCast(@alignCast(v.obj.ptr))));
    return ZyAny.from(ZyList(ZyAny).init());
}
fn __zy_sys___zy_attr_get(o: anytype, name: anytype) ZyAny {
    return __zy_sys___zy_attr_get_try(o, name) catch __zy_unhandled();
}
fn __zy_sys___zy_attr_error(msg: []const u8) ZyAny {
    return __zy_sys___zy_attr_error_try(msg) catch __zy_unhandled();
}
/// The same TypeError, typed as `x` (where an expression of that type goes).
fn __zy_type_error_like_try(x: anytype, msg: []const u8) __zy_RErr!@TypeOf(x) {
    _ = try __zy_sys___zy_type_error_try(msg);
    return x;
}
fn __zy_sys_exit(code: anytype) void {
    __zy_sys_exit_try(code) catch __zy_unhandled();
}
var __zy_exit_code: u8 = 0;
var __zy_exit_msg: ?[]const u8 = null;
fn __zy_sys_exit_try(code: anytype) __zy_RErr!void {
    const T = @TypeOf(code);
    __zy_exit_msg = null;
    if (comptime T == void or T == @TypeOf(null)) {
        __zy_exit_code = 0;
    } else if (comptime @typeInfo(T) == .optional) {
        if (code) |c| return __zy_sys_exit_try(c);
        __zy_exit_code = 0;
    } else if (comptime T == ZyInt) {
        __zy_exit_code = @intCast(@mod(code.small(), 256));
    } else if (comptime T == bool) {
        __zy_exit_code = @intFromBool(code);
    } else if (comptime @typeInfo(T) == .int or @typeInfo(T) == .comptime_int) {
        __zy_exit_code = @intCast(@mod(@as(i64, code), 256));
    } else if (comptime T == ZyAny) {
        switch (code) {
            .none => __zy_exit_code = 0,
            .int => |i| __zy_exit_code = @intCast(@mod(i.small(), 256)),
            .boolean => |b| __zy_exit_code = @intFromBool(b),
            else => {
                __zy_exit_code = 1;
                __zy_exit_msg = __zy_str(code);
            },
        }
    } else {
        __zy_exit_code = 1;
        __zy_exit_msg = __zy_str(code);
    }
    __zy_set_exc(__ZY_SYSTEM_EXIT, __zy_exit_msg orelse "", "", 0);
    if (comptime T != void and T != @TypeOf(null)) __zy_exc_set_args(.{code});
    return error.ZyRaise;
}
/// Los argumentos del proceso, que `main` recibe de Zig (`Init.Minimal`).
var __zy_proc_args: ?std.process.Args = null;
/// `sys.path`: la carpeta del programa (los módulos se buscan ahí).
fn __zy_sys_path() ZyList([]const u8) {
    var out = ZyList([]const u8).init();
    const p = __zy_src_path;
    const dir = if (std.mem.lastIndexOfScalar(u8, p, '/')) |i| p[0..i] else "";
    out.append(dir);
    return out;
}
/// La pila de Zython no tiene el límite de CPython: se recuerda el valor.
var __zy_rec_limit: i64 = 1000;
fn __zy_sys_setrecursionlimit(n: anytype) void {
    __zy_rec_limit = if (comptime @TypeOf(n) == ZyInt) n.toI64() else @intCast(n);
}
fn __zy_sys_getrecursionlimit() ZyInt {
    return ZyInt.fromI64(__zy_rec_limit);
}
/// `sys.exception()`: the exception being handled, or None.
fn __zy_sys_exception() ZyAny {
    const h = __zy_exc_handled() orelse return ZyAny.fromNone();
    return __zy_exc_any_of(h);
}
/// `sys.exc_info()`: (type, value, traceback) of the exception being
/// handled, or (None, None, None).
fn __zy_sys_exc_info() ZyAny {
    var xs = ZyList(ZyAny).init();
    if (__zy_exc_handled()) |h| {
        const e = __zy_exc_any_of(h);
        xs.append(__zy_type_of_any(e));
        xs.append(e);
        xs.append(__zy_excval_traceback(__zy_exc_val_of(h)));
    } else for (0..3) |_| xs.append(ZyAny.fromNone());
    return .{ .tuple = __zy_box_handle(xs) };
}
/// `sys.modules`: the modules the program imports, by name (the value is
/// the module's repr).
/// `sys.modules`: one dict for the whole run (what the program puts in it
/// stays).
var __zy_sys_modules_d: ?ZyDict([]const u8, ZyAny) = null;
fn __zy_sys_modules() ZyDict([]const u8, ZyAny) {
    if (__zy_sys_modules_d) |d| return d;
    var d = ZyDict([]const u8, ZyAny).init();
    d.put("builtins", __zy_sys___zy_builtins_module());
    for ([_][]const u8{ "sys", "__main__" } ++ __zy_module_names) |n| {
        if (std.mem.eql(u8, n, "builtins")) continue;
        d.put(n, __zy_modrt_of(n));
    }
    __zy_sys_modules_d = d;
    return d;
}
/// `sys.modules["__main__"]`: the program's module object (the linker's
/// `main_obj`), set before any module's code runs.
fn __zy_sys___zy_set_main_module(m: anytype) void {
    var d = __zy_sys_modules();
    d.put("__main__", ZyAny.from(m));
    __zy_sys_modules_d = d;
}
/// The hooks `sys.addaudithook` added, called in that order by
/// `sys.audit(event, *args)` with the event and the arguments' tuple.
var __zy_audit_hooks: ?ZyList(ZyAny) = null;
fn __zy_sys_addaudithook(hook: anytype) void {
    if (__zy_audit_hooks == null) __zy_audit_hooks = ZyList(ZyAny).init();
    __zy_audit_hooks.?.append(ZyAny.from(hook));
}
fn __zy_sys_audit(event: anytype, args: []const ZyAny) void {
    __zy_sys_audit_try(event, args) catch __zy_unhandled();
}
fn __zy_sys_audit_try(event: anytype, args: []const ZyAny) __zy_RErr!void {
    const hooks = __zy_audit_hooks orelse return;
    var t = ZyList(ZyAny).init();
    t.is_tuple = true;
    for (args) |a| t.append(a);
    for (hooks.slice()) |h| _ = try __zy_dyn_call_kw_try(h, .{ ZyAny.from(event), ZyAny{ .tuple = __zy_box_handle(t) } }, ZyAny.fromNone());
}
/// `xs[i]` of `f(*xs)` bound to a function of `n` positional arguments
/// (mono `walkCallExpr`): where `len(xs)` is not `n`, Python's TypeError.
fn __zy_sys___zy_star_item(xs: anytype, i: anytype, n: anytype) __zy_ListElemT(@TypeOf(xs)) {
    const X = @TypeOf(xs);
    const len: i64 = if (comptime X == ZyAny) @intCast(xs.len()) else @intCast(@constCast(&xs).len());
    const want: i64 = __zy_i64(n);
    if (len != want) {
        __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "takes {d} positional arguments but {d} were given", .{ want, len }) catch "TypeError") catch {};
        __zy_unhandled();
    }
    if (comptime X == ZyAny) return xs.index(ZyAny.from(__zy_i64(i)));
    return @constCast(&xs).get(__zy_i64(i));
}
fn __zy_sys_argv() ZyList([]const u8) {
    var out = ZyList([]const u8).init();
    const a = __zy_proc_args orelse return out;
    var it = std.process.Args.Iterator.initAllocator(a, __zy_str_alloc()) catch return out;
    while (it.next()) |s| out.append(__zy_str_alloc().dupe(u8, s) catch s);
    // Run by `zy run x.py`: `x.py`, as `python x.py` gives it.
    if (__zy_argv0) |a0| if (out.items.items.len > 0) {
        out.items.items[0] = a0;
    };
    return out;
}
/// The script's name `zy run` gave the program (`ZY_ARGV0`), taken out of
/// the environment when it starts, so the processes it starts do not see it.
var __zy_argv0: ?[]const u8 = null;
const __zy_c_unsetenv = if (@import("builtin").os.tag == .windows) undefined else @extern(*const fn ([*:0]const u8) callconv(.c) c_int, .{ .name = "unsetenv" });
fn __zy_take_argv0() void {
    if (comptime @import("builtin").os.tag == .windows or @import("builtin").cpu.arch.isWasm()) return;
    const v = std.c.getenv("ZY_ARGV0") orelse return;
    __zy_argv0 = __zy_str_alloc().dupe(u8, std.mem.span(v)) catch return;
    _ = __zy_c_unsetenv("ZY_ARGV0");
}

fn __zy_os_getcwd() []const u8 {
    const buf = __zy_str_alloc().alloc(u8, 4096) catch return "";
    _ = std.c.getcwd(buf.ptr, buf.len) orelse return "";
    return std.mem.sliceTo(buf, 0);
}
// `os.getenv`: `None` cuando la variable no está, que es lo que devuelve
// Python. Un texto vacío no valdría: una variable puesta a vacío existe y
// una que no está no, y el programa distingue las dos cosas.
/// Un argumento obligatorio que no llegó (típicamente de un `**d` en
/// ejecución): el TypeError de Python.
fn __zy_missing_arg(comptime f: []const u8, comptime p: []const u8) noreturn {
    __zy_raise(__ZY_TYPE_ERROR, f ++ "() missing 1 required positional argument: '" ++ p ++ "'") catch {};
    __zy_unhandled();
}
fn __zy_sys_maxsize() ZyInt {
    return ZyInt.fromI64(std.math.maxInt(i64));
}
fn __zy_os_getenv_opt(name: []const u8) ?[]const u8 {
    const z = __zy_str_alloc().dupeZ(u8, name) catch return null;
    defer __zy_str_alloc().free(z);
    const v = std.c.getenv(z.ptr) orelse return null;
    return std.mem.span(v);
}
/// `os.getenv(k, default=None)`: con un texto por defecto, un texto.
fn __zy_os_getenv(name: []const u8, default: anytype) if (isStringType(@TypeOf(default))) []const u8 else if (@TypeOf(default) == ZyAny) ZyAny else ?[]const u8 {
    if (comptime isStringType(@TypeOf(default))) return __zy_os_getenv_opt(name) orelse default;
    // (A default of any type, a call by a value: `getattr(os, "getenv")`.)
    if (comptime @TypeOf(default) == ZyAny) return if (__zy_os_getenv_opt(name)) |v| ZyAny.from(v) else default;
    if (comptime @TypeOf(default) == @TypeOf(null)) return __zy_os_getenv_opt(name);
    return __zy_os_getenv_opt(name) orelse default;
}
/// `os.environ`: una copia del entorno como dict[str, str], hecha una
/// sola vez (Python también la toma al arrancar).
var __zy_environ_cache: ?ZyDict([]const u8, []const u8) = null;
fn __zy_os_environ() ZyDict([]const u8, []const u8) {
    if (__zy_environ_cache) |d| return d;
    var d = ZyDict([]const u8, []const u8).init();
    // Windows: the process's block of `name=value` texts in UTF-16 (no C
    // `environ` to link to there). Its `=C:=C:\...` entries (the current
    // directory of each drive) have no name, as Python leaves them out.
    if (comptime @import("builtin").os.tag == .windows) {
        const K = struct {
            extern "kernel32" fn GetEnvironmentStringsW() callconv(.winapi) ?[*:0]u16;
        };
        var p = K.GetEnvironmentStringsW() orelse {
            __zy_environ_cache = d;
            return d;
        };
        while (p[0] != 0) {
            const w = std.mem.span(p);
            const s = std.unicode.utf16LeToUtf8Alloc(__zy_str_alloc(), w) catch "";
            if (s.len > 1) if (std.mem.indexOfScalarPos(u8, s, 1, '=')) |eq| d.put(s[0..eq], s[eq + 1 ..]);
            p = p + w.len + 1;
        }
        __zy_environ_cache = d;
        return d;
    }
    var i: usize = 0;
    while (std.c.environ[i]) |kv| : (i += 1) {
        const s = std.mem.span(kv);
        const eq = std.mem.indexOfScalar(u8, s, '=') orelse continue;
        d.put(s[0..eq], s[eq + 1 ..]);
    }
    __zy_environ_cache = d;
    return d;
}
fn __zy_os_listdir(path: []const u8) ZyList([]const u8) {
    var out = ZyList([]const u8).init();
    const z = __zy_str_alloc().dupeZ(u8, path) catch return out;
    defer __zy_str_alloc().free(z);
    const dir = std.c.opendir(z.ptr) orelse return out;
    defer _ = std.c.closedir(dir);
    // El `dirent` de wasi-libc es { d_ino: u64, d_type: u8, d_name[] }, y
    // `std.c` no lo describe para WASI.
    const WasiDirent = extern struct { ino: u64, typ: u8, name: [256]u8 };
    while (std.c.readdir(dir)) |ent| {
        const name_ptr: [*:0]const u8 = if (__zy_is_wasm)
            @ptrCast(&@as(*const WasiDirent, @ptrCast(@alignCast(ent))).name)
        else
            @ptrCast(&ent.name);
        const nm = std.mem.span(name_ptr);
        if (std.mem.eql(u8, nm, ".") or std.mem.eql(u8, nm, "..")) continue;
        out.append(__zy_str_alloc().dupe(u8, nm) catch continue);
    }
    return out;
}
/// La excepción de Python para un `errno` de una llamada al sistema:
/// `[Errno 2] No such file or directory: 'x'`.
const __zy_c_strerror = @extern(*const fn (c_int) callconv(.c) [*:0]const u8, .{ .name = "strerror" });
fn __zy_os_raise(path: []const u8) __zy_RErr {
    return __zy_os_raise2(path, null);
}
/// The same with two paths (`[Errno 2] ...: 'a' -> 'b'`).
fn __zy_os_raise2(path: []const u8, path2: ?[]const u8) __zy_RErr {
    const en: i32 = std.c._errno().*;
    const id: u32 = switch (en) {
        2 => __ZY_FILE_NOT_FOUND_ERROR,
        17 => __ZY_FILE_EXISTS_ERROR,
        1, 13 => __ZY_PERMISSION_ERROR,
        20 => __ZY_NOT_A_DIRECTORY_ERROR,
        21 => __ZY_IS_A_DIRECTORY_ERROR,
        else => __ZY_OS_ERROR,
    };
    const msg = std.mem.span(__zy_c_strerror(en));
    const m = if (path2) |p2|
        std.fmt.allocPrint(__zy_str_alloc(), "[Errno {d}] {s}: '{s}' -> '{s}'", .{ en, msg, path, p2 }) catch "OSError"
    else
        std.fmt.allocPrint(__zy_str_alloc(), "[Errno {d}] {s}: '{s}'", .{ en, msg, path }) catch "OSError";
    return __zy_raise(id, m);
}
/// `os.mkdir(path, mode=0o777, *, dir_fd=None)`: `mode` as the system
/// takes it (less the umask).
fn __zy_os_mkdir_try(path: []const u8, mode: i64, dir_fd: anytype) __zy_RErr!void {
    const at = try __zy_os_dirfd(dir_fd, "dir_fd");
    const z = __zy_str_alloc().dupeZ(u8, path) catch return;
    const rc = if (at == __zy_os_at_cwd) std.c.mkdir(z.ptr, @intCast(mode)) else std.c.mkdirat(at, z.ptr, @intCast(mode));
    if (rc != 0) return __zy_os_raise(path);
}
/// `os.statvfs(path)`'s fields, in order (f_bsize, f_frsize, f_blocks,
/// f_bfree, f_bavail, f_files, f_ffree, f_favail, f_flag, f_namemax), as a
/// tuple (`stdlib/_ext/os.py` makes the result).
fn __zy_os__zy_statvfs_try(path: []const u8) __zy_RErr!ZyAny {
    if (comptime @import("builtin").os.tag != .linux) return __zy_raise(__ZY_OS_ERROR, "os.statvfs is not available on this target");
    // (glibc/musl on 64-bit Linux: eleven unsigned longs, then spare ints.)
    const S = extern struct { f: [11]c_ulong, spare: [6]c_int };
    const C = struct {
        extern "c" fn statvfs(path: [*:0]const u8, buf: *S) c_int;
    };
    const z = __zy_str_alloc().dupeZ(u8, path) catch return __zy_raise(__ZY_MEMORY_ERROR, "");
    var st: S = undefined;
    if (C.statvfs(z.ptr, &st) != 0) return __zy_os_raise(path);
    var xs = ZyList(ZyAny).init();
    xs.is_tuple = true;
    // (f_fsid, the ninth, is not one of the result's fields.)
    for ([_]usize{ 0, 1, 2, 3, 4, 5, 6, 7, 9, 10 }) |k| xs.append(ZyAny.from(ZyInt.fromI64(@intCast(st.f[k]))));
    return .{ .tuple = __zy_box_handle(xs) };
}
fn __zy_os__zy_statvfs(path: []const u8) ZyAny {
    return __zy_os__zy_statvfs_try(path) catch __zy_unhandled();
}
fn __zy_os_mkdir(path: []const u8, mode: i64, dir_fd: anytype) void { __zy_os_mkdir_try(path, mode, dir_fd) catch __zy_unhandled(); }
/// `os.makedirs(name, mode=0o777, exist_ok=False)`: the parents with the
/// default mode, as CPython since 3.7.
fn __zy_os_makedirs_try(path: []const u8, mode: i64, exist_ok: bool) __zy_RErr!void {
    if (__zy_os_path_isdir(path)) {
        if (exist_ok) return;
        const z = __zy_str_alloc().dupeZ(u8, path) catch return;
        _ = std.c.mkdir(z.ptr, @intCast(mode));
        return __zy_os_raise(path);
    }
    // Primero los padres.
    var end = path.len;
    while (end > 0 and path[end - 1] == '/') end -= 1;
    if (std.mem.lastIndexOfScalar(u8, path[0..end], '/')) |i| {
        if (i > 0 and !__zy_os_path_isdir(path[0..i])) try __zy_os_makedirs_try(path[0..i], 0o777, true);
    }
    try __zy_os_mkdir_try(path, mode, null);
}
fn __zy_os_makedirs(path: []const u8, mode: i64, exist_ok: bool) void { __zy_os_makedirs_try(path, mode, exist_ok) catch __zy_unhandled(); }
/// `os.remove(path, *, dir_fd=None)` (and `os.unlink`).
fn __zy_os_remove_try(path: []const u8, dir_fd: anytype) __zy_RErr!void {
    const at = try __zy_os_dirfd(dir_fd, "dir_fd");
    const z = __zy_str_alloc().dupeZ(u8, path) catch return;
    const rc = if (at == __zy_os_at_cwd) std.c.unlink(z.ptr) else std.c.unlinkat(at, z.ptr, 0);
    if (rc != 0) return __zy_os_raise(path);
}
fn __zy_os_remove(path: []const u8, dir_fd: anytype) void { __zy_os_remove_try(path, dir_fd) catch __zy_unhandled(); }
/// `os.rmdir(path, *, dir_fd=None)`.
fn __zy_os_rmdir_try(path: []const u8, dir_fd: anytype) __zy_RErr!void {
    const at = try __zy_os_dirfd(dir_fd, "dir_fd");
    const z = __zy_str_alloc().dupeZ(u8, path) catch return;
    const rc = if (at == __zy_os_at_cwd) std.c.rmdir(z.ptr) else std.c.unlinkat(at, z.ptr, std.posix.AT.REMOVEDIR);
    if (rc != 0) return __zy_os_raise(path);
}
fn __zy_os_rmdir(path: []const u8, dir_fd: anytype) void { __zy_os_rmdir_try(path, dir_fd) catch __zy_unhandled(); }
/// `os.rename(src, dst, *, src_dir_fd=None, dst_dir_fd=None)` (and
/// `os.replace`): CPython's message names both (`'a' -> 'b'`).
fn __zy_os_rename_try(a: []const u8, b: []const u8, src_dir_fd: anytype, dst_dir_fd: anytype) __zy_RErr!void {
    const at_a = try __zy_os_dirfd(src_dir_fd, "src_dir_fd and dst_dir_fd");
    const at_b = try __zy_os_dirfd(dst_dir_fd, "src_dir_fd and dst_dir_fd");
    const za = __zy_str_alloc().dupeZ(u8, a) catch return;
    const zb = __zy_str_alloc().dupeZ(u8, b) catch return;
    const rc = if (at_a == __zy_os_at_cwd and at_b == __zy_os_at_cwd) std.c.rename(za.ptr, zb.ptr) else std.c.renameat(at_a, za.ptr, at_b, zb.ptr);
    if (rc != 0) return __zy_os_raise2(a, b);
}
fn __zy_os_rename(a: []const u8, b: []const u8, src_dir_fd: anytype, dst_dir_fd: anytype) void { __zy_os_rename_try(a, b, src_dir_fd, dst_dir_fd) catch __zy_unhandled(); }
fn __zy_os_chdir_try(path: []const u8) __zy_RErr!void {
    const z = __zy_str_alloc().dupeZ(u8, path) catch return;
    if (std.c.chdir(z.ptr) != 0) return __zy_os_raise(path);
}
fn __zy_os_chdir(path: []const u8) void { __zy_os_chdir_try(path) catch __zy_unhandled(); }
/// `os.walk(top, topdown=True, *, followlinks=False)` (no `onerror`):
/// (carpeta, subcarpetas, ficheros), de arriba abajo o, sin `topdown`, de
/// abajo arriba; una subcarpeta que es un enlace se lista pero solo se
/// recorre con `followlinks`.
const __ZyWalkEntry = struct { []const u8, ZyList([]const u8), ZyList([]const u8) };
fn __zy_os_walk(top: []const u8, topdown: bool, followlinks: bool) ZyList(__ZyWalkEntry) {
    var out = ZyList(__ZyWalkEntry).init();
    if (!__zy_os_path_isdir(top)) return out;
    __zy_os_walk_dir(&out, top, topdown, followlinks);
    return out;
}
fn __zy_os_walk_dir(out: *ZyList(__ZyWalkEntry), dir: []const u8, topdown: bool, followlinks: bool) void {
    var dirs = ZyList([]const u8).init();
    var files = ZyList([]const u8).init();
    for (__zy_os_listdir(dir).items.items) |name| {
        const full = __zy_os_path_join(dir, name);
        if (__zy_os_path_isdir(full)) dirs.append(name) else files.append(name);
    }
    if (topdown) out.append(.{ dir, dirs, files });
    for (dirs.items.items) |name| {
        const full = __zy_os_path_join(dir, name);
        if (followlinks or !__zy_os_path_islink(full)) __zy_os_walk_dir(out, full, topdown, followlinks);
    }
    if (!topdown) out.append(.{ dir, dirs, files });
}
fn __zy_os_cpu_count() ZyInt {
    return ZyInt.fromI64(@intCast(std.Thread.getCpuCount() catch 1));
}
fn __zy_os_urandom(n: i64) ZyBytes {
    const buf = __zy_str_alloc().alloc(u8, @intCast(@max(n, 0))) catch return ZyBytes.fromSlice("");
    __zy_csprng().bytes(buf);
    return ZyBytes.fromSlice(buf);
}
fn __zy_os_path_split(path: []const u8) struct { []const u8, []const u8 } {
    const i = std.mem.lastIndexOfScalar(u8, path, '/') orelse return .{ "", path };
    var head = path[0..i];
    if (head.len == 0) head = "/";
    return .{ head, path[i + 1 ..] };
}
fn __zy_os_path_getmtime(path: []const u8) f64 {
    const r = __zy_os_stat_impl(path, true) catch return 0;
    return r.mtime;
}
fn __zy_os_path_islink(path: []const u8) bool {
    const z = __zy_str_alloc().dupeZ(u8, path) catch return false;
    var buf: [8]u8 = undefined;
    return std.c.readlink(z.ptr, &buf, buf.len) >= 0;
}
/// `os.path.relpath(path, start)`.
fn __zy_os_path_relpath(path: []const u8, start: []const u8) []const u8 {
    const a = __zy_os_path_abspath(path);
    const b = __zy_os_path_abspath(start);
    var ia = std.mem.tokenizeScalar(u8, a, '/');
    var ib = std.mem.tokenizeScalar(u8, b, '/');
    var pa = std.ArrayList([]const u8).empty;
    var pb = std.ArrayList([]const u8).empty;
    while (ia.next()) |x| pa.append(__zy_coll_alloc(), x) catch {};
    while (ib.next()) |x| pb.append(__zy_coll_alloc(), x) catch {};
    var common: usize = 0;
    while (common < pa.items.len and common < pb.items.len and std.mem.eql(u8, pa.items[common], pb.items[common])) common += 1;
    var out = std.ArrayList(u8).empty;
    var k = common;
    while (k < pb.items.len) : (k += 1) {
        if (out.items.len > 0) out.append(__zy_str_alloc(), '/') catch {};
        out.appendSlice(__zy_str_alloc(), "..") catch {};
    }
    k = common;
    while (k < pa.items.len) : (k += 1) {
        if (out.items.len > 0) out.append(__zy_str_alloc(), '/') catch {};
        out.appendSlice(__zy_str_alloc(), pa.items[k]) catch {};
    }
    return if (out.items.len == 0) "." else out.items;
}
fn __zy_os_system(cmd: []const u8) ZyInt {
    const z = __zy_str_alloc().dupeZ(u8, cmd) catch return ZyInt.fromI64(-1);
    return ZyInt.fromI64(__zy_c_system(z.ptr));
}
fn __zy_os_path_join(a: []const u8, b: []const u8) []const u8 {
    if (a.len == 0) return b;
    if (b.len > 0 and b[0] == '/') return b;
    const sep: []const u8 = if (a[a.len - 1] == '/') "" else "/";
    return std.mem.concat(__zy_str_alloc(), u8, &[_][]const u8{ a, sep, b }) catch b;
}
fn __zy_os_path_exists(path: []const u8) bool {
    const z = __zy_str_alloc().dupeZ(u8, path) catch return false;
    return std.c.access(z.ptr, 0) == 0;
}
fn __zy_os_path_normcase(path: []const u8) []const u8 {
    return path;
}
fn __zy_os_path_basename(path: []const u8) []const u8 {
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |i| return path[i + 1 ..];
    return path;
}
fn __zy_os_path_dirname(path: []const u8) []const u8 {
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |i| return path[0..i];
    return "";
}
/// `~` y `~/...` → el directorio del usuario (`HOME`; en Windows,
/// `USERPROFILE`). `~otro` se deja como está.
fn __zy_os_path_expanduser(path: []const u8) []const u8 {
    if (path.len == 0 or path[0] != '~') return path;
    if (path.len > 1 and path[1] != '/' and path[1] != '\\') return path;
    const home = std.c.getenv("HOME") orelse std.c.getenv("USERPROFILE") orelse return path;
    return std.mem.concat(__zy_str_alloc(), u8, &[_][]const u8{ std.mem.span(home), path[1..] }) catch path;
}
fn __zy_os_path_isabs(path: []const u8) bool {
    if (path.len > 0 and path[0] == '/') return true;
    if (comptime @import("builtin").os.tag == .windows) {
        if (path.len > 0 and path[0] == '\\') return true;
        if (path.len >= 3 and path[1] == ':' and (path[2] == '\\' or path[2] == '/')) return true;
    }
    return false;
}
/// Como `os.path.normpath`: quita `.`, resuelve `x/..` y las barras dobles.
fn __zy_os_path_normpath(path: []const u8) []const u8 {
    if (path.len == 0) return ".";
    const abs = path[0] == '/';
    var parts = std.ArrayList([]const u8).empty;
    defer parts.deinit(__zy_heap);
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |p| {
        if (p.len == 0 or std.mem.eql(u8, p, ".")) continue;
        if (std.mem.eql(u8, p, "..")) {
            if (parts.items.len > 0 and !std.mem.eql(u8, parts.items[parts.items.len - 1], "..")) {
                _ = parts.pop();
                continue;
            }
            if (abs) continue;
        }
        parts.append(__zy_heap, p) catch return path;
    }
    const body = std.mem.join(__zy_str_alloc(), "/", parts.items) catch return path;
    if (abs) return std.mem.concat(__zy_str_alloc(), u8, &[_][]const u8{ "/", body }) catch path;
    if (body.len == 0) return ".";
    return body;
}
/// `os.path.realpath(p)`: the absolute path with every link resolved (as
/// far as the path exists).
const __zy_c_realpath = @extern(*const fn ([*:0]const u8, ?[*]u8) callconv(.c) ?[*:0]u8, .{ .name = "realpath" });
fn __zy_os_path_realpath(path: []const u8) []const u8 {
    if (comptime __zy_is_windows or __zy_is_wasm) return __zy_os_path_abspath(path);
    const z = __zy_str_alloc().dupeZ(u8, path) catch return __zy_os_path_abspath(path);
    const r = __zy_c_realpath(z.ptr, null) orelse return __zy_os_path_abspath(path);
    return __zy_str_alloc().dupe(u8, std.mem.span(r)) catch __zy_os_path_abspath(path);
}
fn __zy_os_path_abspath(path: []const u8) []const u8 {
    if (__zy_os_path_isabs(path)) return __zy_os_path_normpath(path);
    return __zy_os_path_normpath(__zy_os_path_join(__zy_os_getcwd(), path));
}
/// `("a/b", ".txt")`: la extensión desde el último punto del último
/// componente, sin contar los puntos iniciales (`.bashrc` no tiene).
/// POSIX paths have no drive: `('', path)`.
fn __zy_os_path_splitdrive(path: []const u8) struct { []const u8, []const u8 } {
    return .{ "", path };
}
fn __zy_os_path_splitext(path: []const u8) struct { []const u8, []const u8 } {
    const base_start = if (std.mem.lastIndexOfScalar(u8, path, '/')) |i| i + 1 else 0;
    const base = path[base_start..];
    var lead: usize = 0;
    while (lead < base.len and base[lead] == '.') lead += 1;
    if (std.mem.lastIndexOfScalar(u8, base[lead..], '.')) |d| {
        const cut = base_start + lead + d;
        return .{ path[0..cut], path[cut..] };
    }
    return .{ path, "" };
}
fn __zy_os_path_isdir(path: []const u8) bool {
    const z = __zy_str_alloc().dupeZ(u8, path) catch return false;
    const d = std.c.opendir(z.ptr) orelse return false;
    _ = std.c.closedir(d);
    return true;
}
fn __zy_os_path_isfile(path: []const u8) bool {
    return __zy_os_path_exists(path) and !__zy_os_path_isdir(path);
}
/// El tamaño en bytes (`OSError` si no existe, como Python).
fn __zy_os_path_getsize(path: []const u8) ZyInt {
    const z = __zy_str_alloc().dupeZ(u8, path) catch @panic("MemoryError");
    const f = std.c.fopen(z.ptr, "rb") orelse {
        __zy_open_err(path) catch {};
        __zy_unhandled();
    };
    defer _ = std.c.fclose(f);
    if (__zy_c_fseek(@ptrCast(f), 0, 2) != 0) return ZyInt.fromI64(0);
    return ZyInt.fromI64(@intCast(__zy_c_ftell(@ptrCast(f))));
}

// copy.copy / copy.deepcopy. Scalars are values; a container gets fresh
// storage (deepcopy also copies nested containers).
/// What kind of container the copy is, as the original: a deque (and its
/// `maxlen`) or a tuple, an OrderedDict, defaultdict or Counter, a frozenset.
fn __zy_copy_kind(out: anytype, v: anytype) void {
    const T = @TypeOf(v);
    if (comptime @hasDecl(T, "popitem")) {
        out.hidx.mode = v.hidx.mode;
        out.hidx.dflt = v.hidx.dflt;
        out.hidx.dflt_box = v.hidx.dflt_box;
    } else if (comptime @hasDecl(T, "discard")) {
        out.frozen = v.frozen;
    } else if (comptime @hasField(T, "is_deque")) {
        out.is_tuple = v.is_tuple;
        out.is_deque = v.is_deque;
        out.maxlen1 = v.maxlen1;
    }
}
/// What copy.copy/copy.deepcopy make a new one of by its items: a list,
/// dict, set, deque... (not a runtime value that only keeps items, as an
/// iterator or a queue does).
fn __zy_copy_isContainer(comptime T: type) bool {
    return __zy_isContainer(T) and @hasDecl(T, "init");
}
/// A list's iterator (`__ZyIter`) as copy.copy/copy.deepcopy copy it
/// (CPython's `list_iterator.__reduce__`): a new iterator at the same
/// position, over the same items (`deep`: over copies of them).
fn __zy_copy_isListIter(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "__zy_pytype") and std.mem.eql(u8, T.__zy_pytype, "list_iterator");
}
fn __zy_copy_list_iter(v: anytype, comptime deep: bool) @TypeOf(v) {
    const pos = __zy_coll_alloc().create(usize) catch @panic("MemoryError");
    pos.* = v.pos.*;
    if (!deep) return .{ .items = v.items, .pos = pos };
    const xs = __zy_coll_alloc().alloc(@typeInfo(@TypeOf(v.items)).pointer.child, v.items.len) catch @panic("MemoryError");
    for (v.items, 0..) |x, i| xs[i] = __zy_copy_deepcopy(x);
    return .{ .items = xs, .pos = pos };
}
fn __zy_copy_copy(v: anytype) @TypeOf(v) {
    const __ZT = @TypeOf(v);
    // A dynamic value: a new container with the same items, a new object
    // of a class of the program (its table's `copy`); anything else, itself.
    if (comptime __ZT == ZyAny) {
        if (v == .obj) {
            if (v.obj.vt.view != null) return __zy_copy_copy(v.unview());
            if (v.obj.vt.copy) |cp| return cp(v.obj.ptr, false);
        }
        switch (v) {
            .list => return .{ .list = __zy_box_handle(__zy_copy_copy(v.asList().*)) },
            .dict => return .{ .dict = __zy_box_handle(__zy_copy_copy(v.asDict().*)) },
            .set => return .{ .set = __zy_box_handle(__zy_copy_copy(v.asSet().*)) },
            else => return v,
        }
    }
    if (comptime __zy_copy_isListIter(__ZT)) return __zy_copy_list_iter(v, false);
    // An immutable container (a frozenset, a tuple) is its own copy.
    if (comptime __zy_copy_isContainer(__ZT) and @hasField(__ZT, "frozen")) if (v.frozen) return v;
    if (comptime __zy_copy_isContainer(__ZT) and @hasField(__ZT, "is_tuple")) if (v.is_tuple) return v;
    if (comptime __zy_copy_isContainer(__ZT)) {
        var out = __ZT.init();
        if (comptime @hasDecl(__ZT, "popitem")) {
            for (v.items.items) |e| {
                if (e.used) out.put(e.key, e.value);
            }
        } else if (comptime @hasDecl(__ZT, "discard")) {
            for (v.items.items) |e| out.add(e);
        } else {
            for (v.items.items) |e| out.append(e);
        }
        __zy_copy_kind(&out, v);
        return out;
    }
    // Una instancia es una referencia: copiarla debe dar otro objeto, o
    // `copy.copy(o)` devolvería el mismo y mutarlo se vería en el original.
    if (comptime __zy_isObjPtr(__ZT)) {
        const p = __zy_pool_create(@typeInfo(__ZT).pointer.child);
        p.* = v.*;
        return p;
    }
    return v;
}
/// `copy.deepcopy(x, memo=None)`: the copy (the memo of a `__deepcopy__`
/// that passes it on is not needed to copy shared parts once).
fn __zy_copy_deepcopy_memo(v: anytype, memo: anytype) @TypeOf(v) {
    _ = memo;
    return __zy_copy_deepcopy(v);
}
/// `copy.deepcopy`'s memo, for the copy being made: the address of each
/// object or container copied (its storage) and its copy's, so one shared
/// or reached again (`n.parent`, a cycle) is copied once (CPython's `memo`).
threadlocal var __zy_dc_depth: usize = 0;
threadlocal var __zy_dc_ptrs: std.AutoHashMapUnmanaged(usize, usize) = .empty;
threadlocal var __zy_dc_anys: std.AutoHashMapUnmanaged(usize, ZyAny) = .empty;
fn __zy_copy_deepcopy(v: anytype) @TypeOf(v) {
    __zy_dc_depth += 1;
    defer {
        __zy_dc_depth -= 1;
        if (__zy_dc_depth == 0) {
            __zy_dc_ptrs.clearRetainingCapacity();
            __zy_dc_anys.clearRetainingCapacity();
        }
    }
    return __zy_copy_deep_in(v);
}
fn __zy_copy_deep_in(v: anytype) @TypeOf(v) {
    const __ZT = @TypeOf(v);
    const A = std.heap.c_allocator;
    // One that may be None: a copy of what it holds.
    if (comptime @typeInfo(__ZT) == .optional) return if (v) |x| __zy_copy_deep_in(x) else null;
    // A dynamic value: its containers copied all the way down.
    if (comptime __ZT == ZyAny) {
        // (A typed container by reference: a new one with its items.)
        if (v == .obj) if (v.obj.vt.view != null) return __zy_copy_deep_in(v.unview());
        // (Already copied: that copy.)
        const key: ?usize = switch (v) {
            .list, .tuple, .dict, .set => v.storageOf(),
            .obj => @intFromPtr(v.obj.ptr),
            else => null,
        };
        if (key) |k| if (__zy_dc_anys.get(k)) |c| return c;
        switch (v) {
            .list, .tuple => {
                var out = ZyList(ZyAny).init();
                const r: ZyAny = if (v == .tuple) blk: {
                    out.is_tuple = true;
                    break :blk .{ .tuple = __zy_box_handle(out) };
                } else .{ .list = __zy_box_handle(out) };
                __zy_dc_anys.put(A, key.?, r) catch @panic("MemoryError");
                var o = r.seq();
                for (v.iterSlice()) |e| o.append(__zy_copy_deep_in(e));
                return r;
            },
            .dict => {
                const r: ZyAny = .{ .dict = __zy_box_handle(ZyDict(ZyAny, ZyAny).init()) };
                __zy_dc_anys.put(A, key.?, r) catch @panic("MemoryError");
                var d = r.asDict();
                for (v.asDict().items.items) |e| if (e.used) d.put(e.key, __zy_copy_deep_in(e.value));
                return r;
            },
            .set => {
                var st = ZySet(ZyAny).init();
                for (v.asSet().slice()) |e| st.add(e);
                const r: ZyAny = .{ .set = __zy_box_handle(st) };
                __zy_dc_anys.put(A, key.?, r) catch @panic("MemoryError");
                return r;
            },
            // An object of a class of the program: a new one, its fields
            // copied all the way down (its table's `copy`).
            .obj => {
                // Its class's `__deepcopy__(memo)` when it has one (an
                // enumeration's member is itself), as `copy.deepcopy` asks.
                for (v.obj.vt.meths) |m| if (std.mem.eql(u8, m, "__deepcopy__")) {
                    const r = __zy_dyn_callmethod_try(v, "__deepcopy__", .{ZyAny.from(ZyDict(ZyAny, ZyAny).init())}, ZyAny.fromNone()) catch __zy_unhandled();
                    __zy_dc_anys.put(A, key.?, r) catch @panic("MemoryError");
                    return r;
                };
                const r = if (v.obj.vt.copy) |cp| cp(v.obj.ptr, true) else v;
                __zy_dc_anys.put(A, key.?, r) catch @panic("MemoryError");
                // (What was set on it by name, `setattr`: on the copy too.)
                if (r == .obj and r.obj.ptr != v.obj.ptr) __ZyXattr.copyTo(v, r, true);
                return r;
            },
            else => return v,
        }
    }
    if (comptime __zy_copy_isListIter(__ZT)) return __zy_copy_list_iter(v, true);
    if (comptime __zy_copy_isContainer(__ZT)) {
        const has_ref = comptime @typeInfo(@TypeOf(v.items)) == .pointer;
        if (comptime has_ref) if (__zy_dc_ptrs.get(@intFromPtr(v.items))) |c| {
            var r = v;
            r.items = @ptrFromInt(c);
            return r;
        };
        var out = __ZT.init();
        if (comptime has_ref) __zy_dc_ptrs.put(A, @intFromPtr(v.items), @intFromPtr(out.items)) catch @panic("MemoryError");
        // (Reached again as a dynamic value, a list holding itself: the same
        // copy, `__zy_dc_anys` is keyed by the same storage.)
        if (comptime __ZT == ZyList(ZyAny)) {
            var o2 = out;
            __zy_copy_kind(&o2, v);
            __zy_dc_anys.put(A, @intFromPtr(v.items), if (v.is_tuple) ZyAny{ .tuple = __zy_box_handle(o2) } else ZyAny{ .list = __zy_box_handle(o2) }) catch @panic("MemoryError");
        } else if (comptime __ZT == ZyDict(ZyAny, ZyAny)) {
            __zy_dc_anys.put(A, @intFromPtr(v.items), ZyAny{ .dict = __zy_box_handle(out) }) catch @panic("MemoryError");
        }
        if (comptime @hasDecl(__ZT, "popitem")) {
            for (v.items.items) |e| {
                if (e.used) out.put(e.key, __zy_copy_deep_in(e.value));
            }
        } else if (comptime @hasDecl(__ZT, "discard")) {
            for (v.items.items) |e| out.add(e);
        } else {
            for (v.items.items) |e| out.append(__zy_copy_deep_in(e));
        }
        __zy_copy_kind(&out, v);
        return out;
    }
    if (comptime __zy_isObjPtr(__ZT)) {
        if (__zy_dc_ptrs.get(@intFromPtr(v))) |c| return @ptrFromInt(c);
        const p = __zy_pool_create(@typeInfo(__ZT).pointer.child);
        p.* = v.*;
        __zy_dc_ptrs.put(A, @intFromPtr(v), @intFromPtr(p)) catch @panic("MemoryError");
        // Los campos que sean contenedores u objetos también se copian.
        inline for (@typeInfo(@typeInfo(__ZT).pointer.child).@"struct".fields) |f| {
            @field(p.*, f.name) = __zy_copy_deep_in(@field(v.*, f.name));
        }
        return p;
    }
    return v;
}

