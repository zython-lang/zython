// ---- subprocess (rt_subprocess.zig) ----
//
// Se pega en el programa generado (ver codegen/mod.zig). Procesos hijos con
// `fork` + `exec` y tuberías; `run`/`communicate` leen y escriben a la vez
// con `poll`, así que un hijo que llena una tubería mientras el padre le
// escribe en otra no se bloquea. El programa hijo que es otro programa
// Zython compilado dentro de este ejecutable (`[sys.executable, "hijo.py"]`)
// no hace `exec`: el proceso nuevo salta a su entrada (`__zy_sp_embedded`).
//
// `stdin`/`stdout`/`stderr` se codifican como en Python: PIPE = -1,
// STDOUT = -2, DEVNULL = -3, un descriptor (>= 0) o heredado (-100).

const __zy_sp_windows = @import("builtin").os.tag == .windows;
const __ZySpPollFd = extern struct { fd: c_int, events: c_short, revents: c_short };
const __zy_sp_c = struct {
    const pipe = @extern(*const fn (*[2]c_int) callconv(.c) c_int, .{ .name = "pipe" });
    const dup2 = @extern(*const fn (c_int, c_int) callconv(.c) c_int, .{ .name = "dup2" });
    const execvp = @extern(*const fn ([*:0]const u8, [*:null]const ?[*:0]const u8) callconv(.c) c_int, .{ .name = "execvp" });
    const chdir = @extern(*const fn ([*:0]const u8) callconv(.c) c_int, .{ .name = "chdir" });
    const kill = @extern(*const fn (c_int, c_int) callconv(.c) c_int, .{ .name = "kill" });
    const fdopen = @extern(*const fn (c_int, [*:0]const u8) callconv(.c) ?*anyopaque, .{ .name = "fdopen" });
    const read = @extern(*const fn (c_int, [*]u8, usize) callconv(.c) isize, .{ .name = "read" });
    const write = @extern(*const fn (c_int, [*]const u8, usize) callconv(.c) isize, .{ .name = "write" });
    const poll = @extern(*const fn ([*]__ZySpPollFd, c_ulong, c_int) callconv(.c) c_int, .{ .name = "poll" });
    const fcntl = @extern(*const fn (c_int, c_int, ...) callconv(.c) c_int, .{ .name = "fcntl" });
    const open = @extern(*const fn ([*:0]const u8, c_int, ...) callconv(.c) c_int, .{ .name = "open" });
    const errno_loc = if (@import("builtin").os.tag == .linux)
        @extern(*const fn () callconv(.c) *c_int, .{ .name = "__errno_location" })
    else
        @extern(*const fn () callconv(.c) *c_int, .{ .name = "__error" });
    extern var environ: [*:null]?[*:0]u8;
};

const __ZySpSt = struct {
    pid: c_int = -1,
    rc: ?i64 = null,
    /// Los extremos del padre (-1 si no hay tubería).
    fin: c_int = -1,
    fout: c_int = -1,
    ferr: c_int = -1,
    /// `repr` de los argumentos, para los mensajes de error.
    cmd: []const u8 = "",
    /// Original `args` value for `CalledProcessError.cmd` / `TimeoutExpired.cmd`.
    cmd_val: ZyAny = ZyAny.fromNone(),
    /// Windows: el proceso (los extremos de las tuberías van como
    /// descriptores del CRT en `fin`/`fout`/`ferr`).
    hp: ?*anyopaque = null,
};

const __ZyCompletedT = struct { rc: i64 = 0, out: []const u8 = "", err: []const u8 = "", cmd: []const u8 = "", cmd_val: ZyAny = ZyAny.fromNone(), is_text: bool = false, cap_out: bool = false, cap_err: bool = false };
const __ZyCompletedB = struct { rc: i64 = 0, out: []const u8 = "", err: []const u8 = "", cmd: []const u8 = "", cmd_val: ZyAny = ZyAny.fromNone(), is_text: bool = false, cap_out: bool = false, cap_err: bool = false };
const __ZyPopenT = struct { s: *__ZySpSt };
const __ZyPopenB = struct { s: *__ZySpSt };

fn __zy_sp_spec(v: anytype) i32 {
    const T = @TypeOf(v);
    if (T == @TypeOf(null) or T == void) return -100;
    if (comptime @typeInfo(T) == .optional) return if (v) |x| __zy_sp_spec(x) else -100;
    if (T == ZyInt) return @intCast(v.toI64());
    if (comptime @typeInfo(T) == .int or @typeInfo(T) == .comptime_int) return @intCast(v);
    if (T == __ZyFile) return if (v.h) |h| __zy_c_fileno(h) else v.fd;
    if (T == __ZyFileB) return if (v.f.h) |h| __zy_c_fileno(h) else v.f.fd;
    if (T == ZyAny) return if (v == .int) @intCast(v.int.toI64()) else -100;
    return -100;
}

fn __zy_sp_opt_str(v: anytype) ?[]const u8 {
    const T = @TypeOf(v);
    if (T == @TypeOf(null) or T == void) return null;
    if (comptime @typeInfo(T) == .optional) return if (v) |x| __zy_sp_opt_str(x) else null;
    if (T == ZyBytes) return v.data;
    if (T == ZyBytearray) return v.items.items;
    if (comptime isStringType(T)) return v;
    return __zy_str(v);
}

fn __zy_sp_bool(v: anytype) bool {
    const T = @TypeOf(v);
    if (T == bool) return v;
    if (T == @TypeOf(null) or T == void) return false;
    return __zy_truthy(v);
}

/// Los argumentos como lista de textos (`"ls -l"` con `shell=True` va a
/// `/bin/sh -c`).
fn __zy_sp_argv(args: anytype, shell: bool) [][]const u8 {
    const A = __zy_coll_alloc();
    var out = std.ArrayList([]const u8).empty;
    const T = @TypeOf(args);
    if (comptime isStringType(T)) {
        if (shell) {
            out.appendSlice(A, &.{ "/bin/sh", "-c", args }) catch @panic("MemoryError");
        } else out.append(A, args) catch @panic("MemoryError");
        return out.items;
    }
    if (comptime @hasField(T, "items") and !@hasField(T, "hidx")) {
        for (args.items.items) |e| {
            const s: []const u8 = if (comptime isStringType(@TypeOf(e))) e else __zy_str(e);
            out.append(A, s) catch @panic("MemoryError");
        }
    } else if (comptime @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) {
        inline for (args) |e| {
            const s: []const u8 = if (comptime isStringType(@TypeOf(e))) e else __zy_str(e);
            out.append(A, s) catch @panic("MemoryError");
        }
    } else out.append(A, __zy_str(args)) catch @panic("MemoryError");
    if (shell and out.items.len > 0) {
        // `shell=True` con lista: el primero es la orden, el resto sus $0, $1...
        var sh = std.ArrayList([]const u8).empty;
        sh.appendSlice(A, &.{ "/bin/sh", "-c" }) catch @panic("MemoryError");
        sh.appendSlice(A, out.items) catch @panic("MemoryError");
        return sh.items;
    }
    return out.items;
}

/// `str(args)`: lo que muestran los mensajes de `CalledProcessError`.
fn __zy_sp_cmd_repr(args: anytype) []const u8 {
    if (comptime isStringType(@TypeOf(args))) return args;
    return __zy_str(args);
}

/// `env=` a una lista `CLAVE=valor` terminada en null.
fn __zy_sp_envp(env: anytype) ?[*:null]?[*:0]u8 {
    const T = @TypeOf(env);
    if (T == @TypeOf(null) or T == void) return null;
    if (comptime @typeInfo(T) == .optional) return if (env) |e| __zy_sp_envp(e) else null;
    if (comptime !@hasField(T, "hidx")) return null;
    const A = __zy_coll_alloc();
    var out = std.ArrayList(?[*:0]u8).empty;
    for (env.items.items) |e| {
        if (!e.used) continue;
        const k: []const u8 = if (comptime isStringType(@TypeOf(e.key))) e.key else __zy_str(e.key);
        const v: []const u8 = if (comptime isStringType(@TypeOf(e.value))) e.value else __zy_str(e.value);
        const kv = std.fmt.allocPrintSentinel(A, "{s}={s}", .{ k, v }, 0) catch @panic("MemoryError");
        out.append(A, kv.ptr) catch @panic("MemoryError");
    }
    out.append(A, null) catch @panic("MemoryError");
    return @ptrCast(out.items.ptr);
}

fn __zy_sp_cloexec(fd: c_int) void {
    _ = __zy_sp_c.fcntl(fd, 2, @as(c_int, 1)); // F_SETFD, FD_CLOEXEC
}

/// Un programa Zython compilado dentro de este ejecutable, si `argv` lo
/// nombra (`[sys.executable, "hijo.py", ...]` o `["python3", "hijo.py"]`):
/// su entrada, que corre en el proceso nuevo.
fn __zy_sp_embedded(argv: []const []const u8) ?*const fn ([]const []const u8) u8 {
    const root = @import("root");
    if (comptime !@hasDecl(root, "__zy_sp_children")) return null;
    if (argv.len < 2) return null;
    const exe = argv[0];
    const base = exe[if (std.mem.lastIndexOfAny(u8, exe, "/\\")) |i| i + 1 else 0..];
    const is_py = std.mem.startsWith(u8, base, "python") or std.mem.eql(u8, exe, __zy_sys_executable());
    if (!is_py) return null;
    const script = argv[1];
    const sb = script[if (std.mem.lastIndexOfAny(u8, script, "/\\")) |i| i + 1 else 0..];
    inline for (root.__zy_sp_children) |ch| {
        if (std.mem.eql(u8, sb, ch[0])) return ch[1];
    }
    return null;
}

fn __zy_sp_spawn(argv: []const []const u8, cmd: []const u8, in_s: i32, out_s: i32, err_s: i32, cwd: ?[]const u8, envp: ?[*:null]?[*:0]u8) __zy_RErr!*__ZySpSt {
    if (comptime __zy_is_wasm) return __zy_raise(__ZY_OS_ERROR, "subprocess: not supported on WebAssembly");
    if (argv.len == 0) return __zy_raise(__ZY_VALUE_ERROR, "empty argument list");
    if (comptime __zy_sp_windows) return __zy_spw.spawn(argv, cmd, in_s, out_s, err_s, cwd, envp);
    const A = __zy_coll_alloc();
    // Todo lo que el hijo necesita, preparado antes del fork.
    const cargv = A.alloc(?[*:0]const u8, argv.len + 1) catch @panic("MemoryError");
    for (argv, 0..) |a, i| cargv[i] = (A.dupeZ(u8, a) catch @panic("MemoryError")).ptr;
    cargv[argv.len] = null;
    const ccwd: ?[*:0]const u8 = if (cwd) |d| (A.dupeZ(u8, d) catch @panic("MemoryError")).ptr else null;
    const embedded = __zy_sp_embedded(argv);
    var pin: [2]c_int = .{ -1, -1 };
    var pout: [2]c_int = .{ -1, -1 };
    var perr: [2]c_int = .{ -1, -1 };
    var pexc: [2]c_int = .{ -1, -1 };
    if (in_s == -1) _ = __zy_sp_c.pipe(&pin);
    if (out_s == -1) _ = __zy_sp_c.pipe(&pout);
    if (err_s == -1) _ = __zy_sp_c.pipe(&perr);
    _ = __zy_sp_c.pipe(&pexc);
    __zy_sp_cloexec(pexc[0]);
    __zy_sp_cloexec(pexc[1]);
    const devnull: c_int = if (in_s == -3 or out_s == -3 or err_s == -3) __zy_sp_c.open("/dev/null", 2) else -1;
    const pid = __zy_c_fork();
    if (pid < 0) return __zy_raise(__ZY_OS_ERROR, "fork failed");
    if (pid == 0) {
        // Hijo: solo llamadas seguras tras un fork hasta el exec.
        if (in_s == -1) _ = __zy_sp_c.dup2(pin[0], 0) else if (in_s == -3) _ = __zy_sp_c.dup2(devnull, 0) else if (in_s >= 0) _ = __zy_sp_c.dup2(in_s, 0);
        if (out_s == -1) _ = __zy_sp_c.dup2(pout[1], 1) else if (out_s == -3) _ = __zy_sp_c.dup2(devnull, 1) else if (out_s >= 0) _ = __zy_sp_c.dup2(out_s, 1);
        if (err_s == -1) _ = __zy_sp_c.dup2(perr[1], 2) else if (err_s == -2) _ = __zy_sp_c.dup2(1, 2) else if (err_s == -3) _ = __zy_sp_c.dup2(devnull, 2) else if (err_s >= 0) _ = __zy_sp_c.dup2(err_s, 2);
        for ([_]c_int{ pin[0], pin[1], pout[0], pout[1], perr[0], perr[1], devnull }) |fd| {
            if (fd > 2) _ = __zy_c_close(fd);
        }
        if (ccwd) |d| if (__zy_sp_c.chdir(d) != 0) {
            const e = __zy_sp_c.errno_loc().*;
            _ = __zy_sp_c.write(pexc[1], @ptrCast(&e), @sizeOf(c_int));
            __zy_c_uexit(127);
        };
        if (embedded) |entry| {
            _ = __zy_c_close(pexc[1]);
            if (envp) |e| __zy_sp_c.environ = e;
            __zy_c_uexit(entry(argv[1..]));
        }
        if (envp) |e| __zy_sp_c.environ = e;
        _ = __zy_sp_c.execvp(cargv[0].?, @ptrCast(cargv.ptr));
        const e = __zy_sp_c.errno_loc().*;
        _ = __zy_sp_c.write(pexc[1], @ptrCast(&e), @sizeOf(c_int));
        __zy_c_uexit(127);
    }
    // Padre.
    for ([_]c_int{ pin[0], pout[1], perr[1], pexc[1], devnull }) |fd| {
        if (fd >= 0) _ = __zy_c_close(fd);
    }
    var eno: c_int = 0;
    const got = __zy_sp_c.read(pexc[0], @ptrCast(&eno), @sizeOf(c_int));
    _ = __zy_c_close(pexc[0]);
    if (got == @sizeOf(c_int)) {
        var st: c_int = 0;
        _ = __zy_c_waitpid(pid, &st, 0);
        for ([_]c_int{ pin[1], pout[0], perr[0] }) |fd| {
            if (fd >= 0) _ = __zy_c_close(fd);
        }
        const what = if (ccwd != null and eno == 2) cwd.? else argv[0];
        const msg = std.fmt.allocPrint(__zy_str_alloc(), "[Errno {d}] {s}: '{s}'", .{ eno, if (eno == 2) "No such file or directory" else if (eno == 13) "Permission denied" else "OS error", what }) catch "OSError";
        return __zy_raise(if (eno == 2) __ZY_FILE_NOT_FOUND_ERROR else if (eno == 13) __ZY_PERMISSION_ERROR else __ZY_OS_ERROR, msg);
    }
    const s = __zy_pool_create(__ZySpSt);
    s.* = .{ .pid = pid, .fin = pin[1], .fout = pout[0], .ferr = perr[0], .cmd = cmd };
    return s;
}

fn __zy_sp_kill(s: *__ZySpSt) void {
    if (comptime __zy_sp_windows) {
        if (s.hp) |h| _ = __zy_spw.TerminateProcess(h, 1);
    } else _ = __zy_sp_c.kill(s.pid, 9);
}

fn __zy_sp_close(fd: c_int) void {
    if (comptime __zy_sp_windows) _ = __zy_spw._close(fd) else _ = __zy_c_close(fd);
}

fn __zy_sp_decode(st: c_int) i64 {
    const sig = st & 0x7f;
    if (sig == 0) return @intCast((st >> 8) & 0xff);
    return -@as(i64, sig);
}

fn __zy_sp_now() f64 {
    return __zy_time_monotonic();
}

/// Espera al hijo; con `timeout` (segundos, <0 sin límite) da false si no
/// terminó a tiempo.
fn __zy_sp_waitfor(s: *__ZySpSt, timeout: f64) bool {
    if (s.rc != null) return true;
    if (comptime __zy_sp_windows) return __zy_spw.waitfor(s, timeout);
    var st: c_int = 0;
    if (timeout < 0) {
        __zy_gil_begin_blocking();
        _ = __zy_c_waitpid(s.pid, &st, 0);
        __zy_gil_end_blocking();
        s.rc = __zy_sp_decode(st);
        return true;
    }
    const end = __zy_sp_now() + timeout;
    var nap: f64 = 0.0001;
    while (true) {
        const r = __zy_c_waitpid(s.pid, &st, 1); // WNOHANG
        if (r == s.pid) {
            s.rc = __zy_sp_decode(st);
            return true;
        }
        if (__zy_sp_now() >= end) return false;
        __zy_gil_begin_blocking();
        __zy_sleep_raw(nap);
        __zy_gil_end_blocking();
        nap = @min(nap * 2, 0.01);
    }
}

const __ZySpOut = struct { out: []const u8 = "", err: []const u8 = "", timed_out: bool = false };

/// Escribe `input` y lee stdout/stderr a la vez hasta que el hijo cierra
/// (o vence `timeout`), y espera su final.
fn __zy_sp_pump(s: *__ZySpSt, input: ?[]const u8, timeout: f64) __ZySpOut {
    if (comptime __zy_sp_windows) return __zy_spw.pump(s, input, timeout);
    const A = __zy_coll_alloc();
    var out = std.ArrayList(u8).empty;
    var err = std.ArrayList(u8).empty;
    var in_off: usize = 0;
    if (s.fin >= 0 and (input == null or input.?.len == 0)) {
        _ = __zy_c_close(s.fin);
        s.fin = -1;
    }
    const end = if (timeout >= 0) __zy_sp_now() + timeout else 0;
    var buf: [65536]u8 = undefined;
    var timed_out = false;
    while (s.fin >= 0 or s.fout >= 0 or s.ferr >= 0) {
        var fds: [3]__ZySpPollFd = undefined;
        var n: usize = 0;
        if (s.fin >= 0) {
            fds[n] = .{ .fd = s.fin, .events = 4, .revents = 0 }; // POLLOUT
            n += 1;
        }
        if (s.fout >= 0) {
            fds[n] = .{ .fd = s.fout, .events = 1, .revents = 0 }; // POLLIN
            n += 1;
        }
        if (s.ferr >= 0) {
            fds[n] = .{ .fd = s.ferr, .events = 1, .revents = 0 };
            n += 1;
        }
        var ms: c_int = -1;
        if (timeout >= 0) {
            const left = end - __zy_sp_now();
            if (left <= 0) {
                timed_out = true;
                break;
            }
            ms = @intFromFloat(@ceil(left * 1000));
        }
        __zy_gil_begin_blocking();
        const r = __zy_sp_c.poll(&fds, n, ms);
        __zy_gil_end_blocking();
        if (r < 0) continue;
        if (r == 0) continue;
        for (fds[0..n]) |pf| {
            if (pf.revents == 0) continue;
            if (pf.fd == s.fin) {
                const data = input.?;
                const w = __zy_sp_c.write(s.fin, data.ptr + in_off, @min(data.len - in_off, 65536));
                if (w > 0) in_off += @intCast(w);
                if (w <= 0 or in_off >= data.len) {
                    _ = __zy_c_close(s.fin);
                    s.fin = -1;
                }
            } else {
                const k = __zy_sp_c.read(pf.fd, &buf, buf.len);
                if (k <= 0) {
                    _ = __zy_c_close(pf.fd);
                    if (pf.fd == s.fout) s.fout = -1 else s.ferr = -1;
                } else if (pf.fd == s.fout) {
                    out.appendSlice(A, buf[0..@intCast(k)]) catch @panic("MemoryError");
                } else {
                    err.appendSlice(A, buf[0..@intCast(k)]) catch @panic("MemoryError");
                }
            }
        }
    }
    if (!timed_out) {
        const left = if (timeout >= 0) @max(end - __zy_sp_now(), 0) else -1;
        if (!__zy_sp_waitfor(s, left)) timed_out = true;
    }
    return .{ .out = __zy_str_dupe(out.items), .err = __zy_str_dupe(err.items), .timed_out = timed_out };
}

fn __zy_sp_timeout(v: anytype) f64 {
    const T = @TypeOf(v);
    if (T == @TypeOf(null) or T == void) return -1;
    if (comptime @typeInfo(T) == .optional) return if (v) |x| __zy_sp_timeout(x) else -1;
    if (T == ZyInt) return v.toF64();
    if (comptime @typeInfo(T) == .int or @typeInfo(T) == .comptime_int) return @floatFromInt(v);
    if (comptime @typeInfo(T) == .float or @typeInfo(T) == .comptime_float) return v;
    return -1;
}

fn __zy_sp_expired(cmd_val: ZyAny, cmd: []const u8, timeout: f64, out_v: ZyAny, err_v: ZyAny) __zy_RErr {
    const msg = std.fmt.allocPrint(__zy_str_alloc(), "Command '{s}' timed out after {d} seconds", .{ cmd, timeout }) catch "TimeoutExpired";
    const r = __zy_raise(__ZY_TIMEOUT_EXPIRED, msg);
    __zy_exc_set_xattr("cmd", cmd_val);
    __zy_exc_set_xattr("timeout", ZyAny.from(timeout));
    __zy_exc_set_xattr("output", out_v);
    __zy_exc_set_xattr("stdout", out_v);
    __zy_exc_set_xattr("stderr", err_v);
    return r;
}

fn __zy_sp_failed(cmd_val: ZyAny, cmd: []const u8, rc: i64, out_v: ZyAny, err_v: ZyAny) __zy_RErr {
    const msg = if (rc < 0)
        std.fmt.allocPrint(__zy_str_alloc(), "Command '{s}' died with {s}.", .{ cmd, __zy_sp_signame(-rc) }) catch "CalledProcessError"
    else
        std.fmt.allocPrint(__zy_str_alloc(), "Command '{s}' returned non-zero exit status {d}.", .{ cmd, rc }) catch "CalledProcessError";
    const r = __zy_raise(__ZY_CALLED_PROCESS_ERROR, msg);
    __zy_exc_set_xattr("returncode", ZyAny.from(ZyInt.fromI64(rc)));
    __zy_exc_set_xattr("cmd", cmd_val);
    __zy_exc_set_xattr("output", out_v);
    __zy_exc_set_xattr("stdout", out_v);
    __zy_exc_set_xattr("stderr", err_v);
    return r;
}

fn __zy_sp_signame(sig: i64) []const u8 {
    return switch (sig) {
        2 => "<Signals.SIGINT: 2>",
        6 => "<Signals.SIGABRT: 6>",
        9 => "<Signals.SIGKILL: 9>",
        11 => "<Signals.SIGSEGV: 11>",
        13 => "<Signals.SIGPIPE: 13>",
        15 => "<Signals.SIGTERM: 15>",
        else => std.fmt.allocPrint(__zy_str_alloc(), "signal {d}", .{sig}) catch "signal",
    };
}

// ── subprocess.run ─────────────────────────────────────────────────────
fn __zy_subprocess_run_impl(comptime is_text: bool, args: anytype, stdin_: anytype, input: anytype, stdout_: anytype, stderr_: anytype, capture: anytype, shell: anytype, cwd: anytype, timeout: anytype, check: anytype, env: anytype) __zy_RErr!(if (is_text) __ZyCompletedT else __ZyCompletedB) {
    const cap = __zy_sp_bool(capture);
    const inp = __zy_sp_opt_str(input);
    const in_s: i32 = if (inp != null) -1 else __zy_sp_spec(stdin_);
    const out_s: i32 = if (cap) -1 else __zy_sp_spec(stdout_);
    const err_s: i32 = if (cap) -1 else __zy_sp_spec(stderr_);
    const cmd = __zy_sp_cmd_repr(args);
    const cmd_val = __zy_any_of(args) orelse ZyAny{ .str = cmd };
    const s = try __zy_sp_spawn(__zy_sp_argv(args, __zy_sp_bool(shell)), cmd, in_s, out_s, err_s, __zy_sp_opt_str(cwd), __zy_sp_envp(env));
    s.cmd_val = cmd_val;
    const t = __zy_sp_timeout(timeout);
    const r = __zy_sp_pump(s, inp, t);
    const out_v: ZyAny = if (out_s == -1) (if (is_text) ZyAny{ .str = r.out } else ZyAny.from(ZyBytes{ .data = r.out })) else ZyAny.fromNone();
    const err_v: ZyAny = if (err_s == -1) (if (is_text) ZyAny{ .str = r.err } else ZyAny.from(ZyBytes{ .data = r.err })) else ZyAny.fromNone();
    if (r.timed_out) {
        __zy_sp_kill(s);
        _ = __zy_sp_waitfor(s, -1);
        return __zy_sp_expired(cmd_val, cmd, t, out_v, err_v);
    }
    const rc = s.rc orelse 0;
    if (__zy_sp_bool(check) and rc != 0) return __zy_sp_failed(cmd_val, cmd, rc, out_v, err_v);
    return .{ .rc = rc, .out = r.out, .err = r.err, .cmd = cmd, .cmd_val = cmd_val, .is_text = is_text, .cap_out = out_s == -1, .cap_err = err_s == -1 };
}
fn __zy_subprocess_run_try(args: anytype, stdin_: anytype, input: anytype, stdout_: anytype, stderr_: anytype, capture: anytype, shell: anytype, cwd: anytype, timeout: anytype, check: anytype, env: anytype) __zy_RErr!__ZyCompletedB {
    return __zy_subprocess_run_impl(false, args, stdin_, input, stdout_, stderr_, capture, shell, cwd, timeout, check, env);
}
fn __zy_subprocess_run(args: anytype, stdin_: anytype, input: anytype, stdout_: anytype, stderr_: anytype, capture: anytype, shell: anytype, cwd: anytype, timeout: anytype, check: anytype, env: anytype) __ZyCompletedB {
    return __zy_subprocess_run_try(args, stdin_, input, stdout_, stderr_, capture, shell, cwd, timeout, check, env) catch __zy_unhandled();
}
fn __zy_subprocess_run_t_try(args: anytype, stdin_: anytype, input: anytype, stdout_: anytype, stderr_: anytype, capture: anytype, shell: anytype, cwd: anytype, timeout: anytype, check: anytype, env: anytype) __zy_RErr!__ZyCompletedT {
    return __zy_subprocess_run_impl(true, args, stdin_, input, stdout_, stderr_, capture, shell, cwd, timeout, check, env);
}
fn __zy_subprocess_run_t(args: anytype, stdin_: anytype, input: anytype, stdout_: anytype, stderr_: anytype, capture: anytype, shell: anytype, cwd: anytype, timeout: anytype, check: anytype, env: anytype) __ZyCompletedT {
    return __zy_subprocess_run_t_try(args, stdin_, input, stdout_, stderr_, capture, shell, cwd, timeout, check, env) catch __zy_unhandled();
}

fn __zy_spc_returncode(c: anytype) ZyInt {
    return ZyInt.fromI64(c.rc);
}
fn __zy_spc_stdout_t(c: __ZyCompletedT) []const u8 {
    return c.out;
}
fn __zy_spc_stderr_t(c: __ZyCompletedT) []const u8 {
    return c.err;
}
fn __zy_spc_stdout_b(c: __ZyCompletedB) ZyBytes {
    return .{ .data = c.out };
}
fn __zy_spc_stderr_b(c: __ZyCompletedB) ZyBytes {
    return .{ .data = c.err };
}
fn __zy_spc_check_returncode_try(c: anytype) __zy_RErr!void {
    if (c.rc != 0) {
        const out_v: ZyAny = if (c.cap_out) (if (c.is_text) ZyAny{ .str = c.out } else ZyAny.from(ZyBytes{ .data = c.out })) else ZyAny.fromNone();
        const err_v: ZyAny = if (c.cap_err) (if (c.is_text) ZyAny{ .str = c.err } else ZyAny.from(ZyBytes{ .data = c.err })) else ZyAny.fromNone();
        return __zy_sp_failed(c.cmd_val, c.cmd, c.rc, out_v, err_v);
    }
}
fn __zy_spc_check_returncode(c: anytype) void {
    __zy_spc_check_returncode_try(c) catch __zy_unhandled();
}

// ── check_output, call, check_call ─────────────────────────────────────
fn __zy_subprocess_check_output_t_try(args: anytype, stdin_: anytype, input: anytype, stderr_: anytype, shell: anytype, cwd: anytype, timeout: anytype, env: anytype) __zy_RErr![]const u8 {
    const r = try __zy_subprocess_run_try(args, stdin_, input, -1, stderr_, false, shell, cwd, timeout, true, env);
    return r.out;
}
fn __zy_subprocess_check_output_t(args: anytype, stdin_: anytype, input: anytype, stderr_: anytype, shell: anytype, cwd: anytype, timeout: anytype, env: anytype) []const u8 {
    return __zy_subprocess_check_output_t_try(args, stdin_, input, stderr_, shell, cwd, timeout, env) catch __zy_unhandled();
}
fn __zy_subprocess_check_output_try(args: anytype, stdin_: anytype, input: anytype, stderr_: anytype, shell: anytype, cwd: anytype, timeout: anytype, env: anytype) __zy_RErr!ZyBytes {
    return .{ .data = try __zy_subprocess_check_output_t_try(args, stdin_, input, stderr_, shell, cwd, timeout, env) };
}
fn __zy_subprocess_check_output(args: anytype, stdin_: anytype, input: anytype, stderr_: anytype, shell: anytype, cwd: anytype, timeout: anytype, env: anytype) ZyBytes {
    return __zy_subprocess_check_output_try(args, stdin_, input, stderr_, shell, cwd, timeout, env) catch __zy_unhandled();
}
fn __zy_subprocess_call_try(args: anytype, stdin_: anytype, stdout_: anytype, stderr_: anytype, shell: anytype, cwd: anytype, timeout: anytype, env: anytype) __zy_RErr!ZyInt {
    const r = try __zy_subprocess_run_try(args, stdin_, null, stdout_, stderr_, false, shell, cwd, timeout, false, env);
    return ZyInt.fromI64(r.rc);
}
fn __zy_subprocess_call(args: anytype, stdin_: anytype, stdout_: anytype, stderr_: anytype, shell: anytype, cwd: anytype, timeout: anytype, env: anytype) ZyInt {
    return __zy_subprocess_call_try(args, stdin_, stdout_, stderr_, shell, cwd, timeout, env) catch __zy_unhandled();
}
fn __zy_subprocess_check_call_try(args: anytype, stdin_: anytype, stdout_: anytype, stderr_: anytype, shell: anytype, cwd: anytype, timeout: anytype, env: anytype) __zy_RErr!ZyInt {
    const r = try __zy_subprocess_run_try(args, stdin_, null, stdout_, stderr_, false, shell, cwd, timeout, true, env);
    return ZyInt.fromI64(r.rc);
}
fn __zy_subprocess_check_call(args: anytype, stdin_: anytype, stdout_: anytype, stderr_: anytype, shell: anytype, cwd: anytype, timeout: anytype, env: anytype) ZyInt {
    return __zy_subprocess_check_call_try(args, stdin_, stdout_, stderr_, shell, cwd, timeout, env) catch __zy_unhandled();
}

// ── Popen ──────────────────────────────────────────────────────────────
fn __zy_subprocess_Popen_try(args: anytype, stdin_: anytype, stdout_: anytype, stderr_: anytype, shell: anytype, cwd: anytype, env: anytype) __zy_RErr!__ZyPopenB {
    const cmd = __zy_sp_cmd_repr(args);
    const s = try __zy_sp_spawn(__zy_sp_argv(args, __zy_sp_bool(shell)), cmd, __zy_sp_spec(stdin_), __zy_sp_spec(stdout_), __zy_sp_spec(stderr_), __zy_sp_opt_str(cwd), __zy_sp_envp(env));
    s.cmd_val = __zy_any_of(args) orelse ZyAny{ .str = cmd };
    return .{ .s = s };
}
fn __zy_subprocess_Popen(args: anytype, stdin_: anytype, stdout_: anytype, stderr_: anytype, shell: anytype, cwd: anytype, env: anytype) __ZyPopenB {
    return __zy_subprocess_Popen_try(args, stdin_, stdout_, stderr_, shell, cwd, env) catch __zy_unhandled();
}
fn __zy_subprocess_Popen_t_try(args: anytype, stdin_: anytype, stdout_: anytype, stderr_: anytype, shell: anytype, cwd: anytype, env: anytype) __zy_RErr!__ZyPopenT {
    const r = try __zy_subprocess_Popen_try(args, stdin_, stdout_, stderr_, shell, cwd, env);
    return .{ .s = r.s };
}
fn __zy_subprocess_Popen_t(args: anytype, stdin_: anytype, stdout_: anytype, stderr_: anytype, shell: anytype, cwd: anytype, env: anytype) __ZyPopenT {
    return __zy_subprocess_Popen_t_try(args, stdin_, stdout_, stderr_, shell, cwd, env) catch __zy_unhandled();
}

fn __zy_spp_pid(p: anytype) ZyInt {
    return ZyInt.fromI64(p.s.pid);
}
fn __zy_spp_returncode(p: anytype) ?ZyInt {
    return if (p.s.rc) |r| ZyInt.fromI64(r) else null;
}
/// El extremo de una tubería como archivo (se abre una vez: el mismo objeto
/// en cada lectura de `p.stdout`).
fn __zy_spp_file(fd: *c_int, mode: [*:0]const u8) __ZyFile {
    if (fd.* < 0) return .{};
    const h = if (comptime __zy_sp_windows) __zy_spw._fdopen(fd.*, mode) else __zy_sp_c.fdopen(fd.*, mode);
    // A partir de aquí el `FILE*` es el dueño del descriptor.
    fd.* = -2;
    return .{ .h = h };
}
fn __zy_spp_cached(p: anytype, which: u8) __ZyFile {
    const S = struct {
        var files: std.AutoHashMapUnmanaged(usize, __ZyFile) = .empty;
    };
    const key = @intFromPtr(p.s) * 4 + which;
    if (S.files.get(key)) |f| return f;
    const f = switch (which) {
        0 => __zy_spp_file(&p.s.fin, "w"),
        1 => __zy_spp_file(&p.s.fout, "r"),
        else => __zy_spp_file(&p.s.ferr, "r"),
    };
    S.files.put(__zy_heap, key, f) catch {};
    return f;
}
fn __zy_spp_stdin_t(p: __ZyPopenT) __ZyFile {
    return __zy_spp_cached(p, 0);
}
fn __zy_spp_stdout_t(p: __ZyPopenT) __ZyFile {
    return __zy_spp_cached(p, 1);
}
fn __zy_spp_stderr_t(p: __ZyPopenT) __ZyFile {
    return __zy_spp_cached(p, 2);
}
fn __zy_spp_stdin_b(p: __ZyPopenB) __ZyFileB {
    return .{ .f = __zy_spp_cached(p, 0) };
}
fn __zy_spp_stdout_b(p: __ZyPopenB) __ZyFileB {
    return .{ .f = __zy_spp_cached(p, 1) };
}
fn __zy_spp_stderr_b(p: __ZyPopenB) __ZyFileB {
    return .{ .f = __zy_spp_cached(p, 2) };
}

fn __zy_spp_communicate_t_try(p: anytype, input: anytype, timeout: anytype) __zy_RErr!struct { []const u8, []const u8 } {
    // Lo que ya se abrió como archivo se vacía y se cierra por ahí.
    if (p.s.fin == -2) {
        __zy_file_close(__zy_spp_cached(p, 0));
        p.s.fin = -1;
    }
    const t = __zy_sp_timeout(timeout);
    var pre_out: []const u8 = "";
    var pre_err: []const u8 = "";
    if (p.s.fout == -2) {
        pre_out = __zy_file_read(__zy_spp_cached(p, 1));
        p.s.fout = -1;
    }
    if (p.s.ferr == -2) {
        pre_err = __zy_file_read(__zy_spp_cached(p, 2));
        p.s.ferr = -1;
    }
    const r = __zy_sp_pump(p.s, __zy_sp_opt_str(input), t);
    if (r.timed_out) return __zy_sp_expired(p.s.cmd_val, p.s.cmd, t, ZyAny.fromNone(), ZyAny.fromNone());
    const out = if (pre_out.len > 0) __zy_concat_own(pre_out, r.out, false, false) else r.out;
    const err = if (pre_err.len > 0) __zy_concat_own(pre_err, r.err, false, false) else r.err;
    return .{ out, err };
}
fn __zy_spp_communicate_t(p: anytype, input: anytype, timeout: anytype) struct { []const u8, []const u8 } {
    return __zy_spp_communicate_t_try(p, input, timeout) catch __zy_unhandled();
}
fn __zy_spp_communicate_b_try(p: __ZyPopenB, input: anytype, timeout: anytype) __zy_RErr!struct { ZyBytes, ZyBytes } {
    const r = try __zy_spp_communicate_t_try(p, input, timeout);
    return .{ .{ .data = r[0] }, .{ .data = r[1] } };
}
fn __zy_spp_communicate_b(p: __ZyPopenB, input: anytype, timeout: anytype) struct { ZyBytes, ZyBytes } {
    return __zy_spp_communicate_b_try(p, input, timeout) catch __zy_unhandled();
}
fn __zy_spp_wait_try(p: anytype, timeout: anytype) __zy_RErr!ZyInt {
    // Como en Python: `wait` no cierra `stdin`, pero un hijo que espera su
    // fin de entrada no terminaría nunca; se cierra si nadie la abrió.
    if (p.s.fin >= 0) {
        __zy_sp_close(p.s.fin);
        p.s.fin = -1;
    }
    const t = __zy_sp_timeout(timeout);
    if (!__zy_sp_waitfor(p.s, t)) return __zy_sp_expired(p.s.cmd_val, p.s.cmd, t, ZyAny.fromNone(), ZyAny.fromNone());
    return ZyInt.fromI64(p.s.rc.?);
}
fn __zy_spp_wait(p: anytype, timeout: anytype) ZyInt {
    return __zy_spp_wait_try(p, timeout) catch __zy_unhandled();
}
fn __zy_spp_poll(p: anytype) ?ZyInt {
    if (comptime __zy_sp_windows) {
        _ = __zy_spw.waitfor(p.s, 0);
        return __zy_spp_returncode(p);
    }
    if (p.s.rc == null) {
        var st: c_int = 0;
        if (__zy_c_waitpid(p.s.pid, &st, 1) == p.s.pid) p.s.rc = __zy_sp_decode(st);
    }
    return __zy_spp_returncode(p);
}
fn __zy_spp_send_signal(p: anytype, sig: i64) void {
    if (comptime __zy_sp_windows) {
        // Como en Python: en Windows cualquier señal es `TerminateProcess`.
        if (p.s.rc == null) if (p.s.hp) |h| {
            _ = __zy_spw.TerminateProcess(h, 1);
        };
        return;
    }
    if (p.s.rc == null) _ = __zy_sp_c.kill(p.s.pid, @intCast(sig));
}
fn __zy_spp_kill(p: anytype) void {
    __zy_spp_send_signal(p, 9);
}
fn __zy_spp_terminate(p: anytype) void {
    __zy_spp_send_signal(p, 15);
}
/// `with Popen(...) as p:` al salir cierra las tuberías y espera al hijo.
fn __zy_spp_exit(p: anytype) void {
    for ([_]u8{ 0, 1, 2 }) |w| {
        const fdp = switch (w) {
            0 => &p.s.fin,
            1 => &p.s.fout,
            else => &p.s.ferr,
        };
        if (fdp.* == -2) __zy_file_close(__zy_spp_cached(p, w)) else if (fdp.* >= 0) __zy_sp_close(fdp.*);
        fdp.* = -1;
    }
    _ = __zy_sp_waitfor(p.s, -1);
}

// ── sys.executable, sys.stdin ──────────────────────────────────────────
fn __zy_sys_executable() []const u8 {
    const S = struct {
        var cached: ?[]const u8 = null;
    };
    if (S.cached) |c| return c;
    var buf: [4096]u8 = undefined;
    var n: usize = 0;
    const os_tag = @import("builtin").os.tag;
    if (comptime os_tag == .linux) {
        const readlink = @extern(*const fn ([*:0]const u8, [*]u8, usize) callconv(.c) isize, .{ .name = "readlink" });
        const r = readlink("/proc/self/exe", &buf, buf.len);
        if (r > 0) n = @intCast(r);
    } else if (comptime os_tag == .windows) {
        var w: [2048]u16 = undefined;
        const k = __zy_spw.GetModuleFileNameW(null, &w, w.len);
        if (k > 0) n = std.unicode.utf16LeToUtf8(&buf, w[0..k]) catch 0;
    } else if (comptime os_tag == .macos) {
        const get = @extern(*const fn ([*]u8, *u32) callconv(.c) c_int, .{ .name = "_NSGetExecutablePath" });
        var sz: u32 = buf.len;
        if (get(&buf, &sz) == 0) n = std.mem.indexOfScalar(u8, &buf, 0) orelse 0;
    }
    const v = if (n > 0) __zy_str_dupe(buf[0..n]) else "";
    S.cached = v;
    return v;
}

fn __zy_sys_stdin() __ZyFile {
    const S = struct {
        var h: ?*anyopaque = null;
    };
    if (comptime __zy_is_wasm) return .{};
    if (S.h == null) S.h = if (comptime __zy_sp_windows) __zy_spw._fdopen(0, "r") else __zy_sp_c.fdopen(0, "r");
    return .{ .h = S.h };
}

// ── Windows: CreateProcessW ────────────────────────────────────────────
//
// Sin `fork`: el hijo es un proceso nuevo. Un hijo Zython embebido es este
// mismo ejecutable con `ZY_SP_CHILD=<hijo.py>` en su entorno: la raíz lo ve
// al arrancar y corre ese compartimento (cli: `fusionParallelRoot`). Las
// tuberías anónimas no admiten `poll`: stdout y stderr los leen dos hilos.
const __zy_spw = struct {
    const HANDLE = *anyopaque;
    const SA = extern struct { nLength: u32 = @sizeOf(SA), lpSecurityDescriptor: ?*anyopaque = null, bInheritHandle: i32 = 1 };
    const SI = extern struct {
        cb: u32 = @sizeOf(SI),
        lpReserved: ?*anyopaque = null,
        lpDesktop: ?*anyopaque = null,
        lpTitle: ?*anyopaque = null,
        dwX: u32 = 0,
        dwY: u32 = 0,
        dwXSize: u32 = 0,
        dwYSize: u32 = 0,
        dwXCountChars: u32 = 0,
        dwYCountChars: u32 = 0,
        dwFillAttribute: u32 = 0,
        dwFlags: u32 = 0,
        wShowWindow: u16 = 0,
        cbReserved2: u16 = 0,
        lpReserved2: ?*anyopaque = null,
        hStdInput: ?HANDLE = null,
        hStdOutput: ?HANDLE = null,
        hStdError: ?HANDLE = null,
    };
    const PI = extern struct { hProcess: ?HANDLE = null, hThread: ?HANDLE = null, dwProcessId: u32 = 0, dwThreadId: u32 = 0 };
    extern "kernel32" fn CreatePipe(r: *?HANDLE, w: *?HANDLE, sa: ?*SA, size: u32) callconv(.winapi) i32;
    extern "kernel32" fn SetHandleInformation(h: HANDLE, mask: u32, flags: u32) callconv(.winapi) i32;
    extern "kernel32" fn CreateProcessW(app: ?[*:0]const u16, cmd: [*:0]u16, pa: ?*SA, ta: ?*SA, inherit: i32, flags: u32, env: ?*anyopaque, cwd: ?[*:0]const u16, si: *SI, pi: *PI) callconv(.winapi) i32;
    extern "kernel32" fn GetStdHandle(n: u32) callconv(.winapi) ?HANDLE;
    extern "kernel32" fn CloseHandle(h: HANDLE) callconv(.winapi) i32;
    extern "kernel32" fn WaitForSingleObject(h: HANDLE, ms: u32) callconv(.winapi) u32;
    extern "kernel32" fn GetExitCodeProcess(h: HANDLE, code: *u32) callconv(.winapi) i32;
    extern "kernel32" fn TerminateProcess(h: HANDLE, code: u32) callconv(.winapi) i32;
    extern "kernel32" fn GetLastError() callconv(.winapi) u32;
    extern "kernel32" fn CreateFileW(name: [*:0]const u16, access: u32, share: u32, sa: ?*SA, disp: u32, flags: u32, tmpl: ?HANDLE) callconv(.winapi) isize;
    extern "kernel32" fn GetModuleFileNameW(m: ?HANDLE, buf: [*]u16, n: u32) callconv(.winapi) u32;
    extern "kernel32" fn SetEnvironmentVariableW(name: [*:0]const u16, value: ?[*:0]const u16) callconv(.winapi) i32;
    extern "c" fn _open_osfhandle(h: isize, flags: c_int) c_int;
    extern "c" fn _get_osfhandle(fd: c_int) isize;
    extern "c" fn _fdopen(fd: c_int, mode: [*:0]const u8) ?*anyopaque;
    extern "c" fn _read(fd: c_int, buf: [*]u8, n: c_uint) c_int;
    extern "c" fn _write(fd: c_int, buf: [*]const u8, n: c_uint) c_int;
    extern "c" fn _close(fd: c_int) c_int;

    fn w16(s: []const u8) [:0]u16 {
        return std.unicode.utf8ToUtf16LeAllocZ(__zy_coll_alloc(), s) catch @panic("MemoryError");
    }

    /// Un argumento con las comillas que espera `CommandLineToArgvW`.
    fn quote(out: *std.ArrayList(u8), arg: []const u8) void {
        const A = __zy_coll_alloc();
        if (arg.len > 0 and std.mem.indexOfAny(u8, arg, " \t\"") == null) {
            out.appendSlice(A, arg) catch @panic("MemoryError");
            return;
        }
        out.append(A, '"') catch @panic("MemoryError");
        var bs: usize = 0;
        for (arg) |ch| {
            if (ch == '\\') {
                bs += 1;
                continue;
            }
            const n = if (ch == '"') bs * 2 + 1 else bs;
            out.appendNTimes(A, '\\', n) catch @panic("MemoryError");
            out.append(A, ch) catch @panic("MemoryError");
            bs = 0;
        }
        out.appendNTimes(A, '\\', bs * 2) catch @panic("MemoryError");
        out.append(A, '"') catch @panic("MemoryError");
    }

    fn std_handle(which: u8) ?HANDLE {
        return GetStdHandle(switch (which) {
            0 => @as(u32, @bitCast(@as(i32, -10))),
            1 => @as(u32, @bitCast(@as(i32, -11))),
            else => @as(u32, @bitCast(@as(i32, -12))),
        });
    }

    fn inheritable(h: HANDLE) HANDLE {
        _ = SetHandleInformation(h, 1, 1);
        return h;
    }

    fn spawn(argv: []const []const u8, cmd: []const u8, in_s: i32, out_s: i32, err_s: i32, cwd: ?[]const u8, envp: ?[*:null]?[*:0]u8) __zy_RErr!*__ZySpSt {
        const A = __zy_coll_alloc();
        var line = std.ArrayList(u8).empty;
        var app_args = argv;
        const child = __zy_sp_embedded_name(argv);
        if (child != null) {
            // El propio ejecutable; sus argumentos son los del script.
            quote(&line, __zy_sys_executable());
            app_args = argv[2..];
            for (app_args) |a| {
                line.append(A, ' ') catch @panic("MemoryError");
                quote(&line, a);
            }
        } else if (argv.len == 3 and std.mem.eql(u8, argv[0], "/bin/sh") and std.mem.eql(u8, argv[1], "-c")) {
            // `shell=True`: el intérprete de órdenes de Windows.
            line.appendSlice(A, "cmd.exe /c ") catch @panic("MemoryError");
            line.appendSlice(A, argv[2]) catch @panic("MemoryError");
        } else {
            for (argv, 0..) |a, i| {
                if (i > 0) line.append(A, ' ') catch @panic("MemoryError");
                quote(&line, a);
            }
        }
        var sa = SA{};
        var si = SI{ .dwFlags = 0x100 }; // STARTF_USESTDHANDLES
        var pr: [3]?HANDLE = .{ null, null, null }; // extremos del padre
        var ch: [3]?HANDLE = .{ null, null, null }; // extremos del hijo
        const specs = [3]i32{ in_s, out_s, err_s };
        var nul: ?HANDLE = null;
        for (specs, 0..) |sp, k| {
            if (sp == -1) {
                var r: ?HANDLE = null;
                var w: ?HANDLE = null;
                if (CreatePipe(&r, &w, &sa, 0) == 0) return __zy_raise(__ZY_OS_ERROR, "CreatePipe failed");
                if (k == 0) {
                    ch[k] = r;
                    pr[k] = w;
                } else {
                    ch[k] = w;
                    pr[k] = r;
                }
                _ = SetHandleInformation(pr[k].?, 1, 0);
            } else if (sp == -3) {
                if (nul == null) {
                    const h = CreateFileW(w16("NUL"), 0xC0000000, 3, &sa, 3, 0, null);
                    if (h != -1) nul = @ptrFromInt(@as(usize, @bitCast(h)));
                }
                ch[k] = nul;
            } else if (sp == -2 and k == 2) {
                ch[k] = ch[1] orelse std_handle(1);
            } else if (sp >= 0) {
                const h = _get_osfhandle(sp);
                if (h != -1) ch[k] = inheritable(@ptrFromInt(@as(usize, @bitCast(h))));
            } else {
                ch[k] = std_handle(@intCast(k));
                if (ch[k]) |h| _ = SetHandleInformation(h, 1, 1);
            }
        }
        si.hStdInput = ch[0];
        si.hStdOutput = ch[1];
        si.hStdError = ch[2];
        // El entorno: el de `env=` en un bloque UTF-16, o el heredado.
        var env_block: ?*anyopaque = null;
        if (envp) |e| {
            var blk = std.ArrayList(u16).empty;
            var i: usize = 0;
            while (e[i]) |kv| : (i += 1) {
                const s8 = std.mem.span(kv);
                const u = std.unicode.utf8ToUtf16LeAlloc(A, s8) catch @panic("MemoryError");
                blk.appendSlice(A, u) catch @panic("MemoryError");
                blk.append(A, 0) catch @panic("MemoryError");
            }
            if (child) |name| {
                const u = std.unicode.utf8ToUtf16LeAlloc(A, std.fmt.allocPrint(A, "ZY_SP_CHILD={s}", .{name}) catch @panic("MemoryError")) catch @panic("MemoryError");
                blk.appendSlice(A, u) catch @panic("MemoryError");
                blk.append(A, 0) catch @panic("MemoryError");
            }
            blk.append(A, 0) catch @panic("MemoryError");
            env_block = @ptrCast(blk.items.ptr);
        } else if (child) |name| {
            _ = SetEnvironmentVariableW(w16("ZY_SP_CHILD"), w16(name));
        }
        defer if (child != null and envp == null) {
            _ = SetEnvironmentVariableW(w16("ZY_SP_CHILD"), null);
        };
        const wcmd = w16(line.items);
        const wcwd: ?[*:0]const u16 = if (cwd) |d| w16(d).ptr else null;
        var pi = PI{};
        const ok = CreateProcessW(null, wcmd.ptr, null, null, 1, 0x400, env_block, wcwd, &si, &pi);
        const gle = GetLastError();
        for (specs, 0..) |sp, k| {
            if (sp == -1) if (ch[k]) |h| {
                _ = CloseHandle(h);
            };
        }
        if (nul) |h| _ = CloseHandle(h);
        if (ok == 0) {
            for (pr) |h| if (h) |x| {
                _ = CloseHandle(x);
            };
            const what = if (gle == 267 and cwd != null) cwd.? else argv[0];
            const eno: u32 = if (gle == 2 or gle == 3 or gle == 267) 2 else if (gle == 5) 13 else gle;
            const msg = std.fmt.allocPrint(__zy_str_alloc(), "[WinError {d}] {s}: '{s}'", .{ gle, if (eno == 2) "The system cannot find the file specified" else if (eno == 13) "Access is denied" else "OS error", what }) catch "OSError";
            return __zy_raise(if (eno == 2) __ZY_FILE_NOT_FOUND_ERROR else if (eno == 13) __ZY_PERMISSION_ERROR else __ZY_OS_ERROR, msg);
        }
        if (pi.hThread) |t| _ = CloseHandle(t);
        const s = __zy_pool_create(__ZySpSt);
        s.* = .{ .pid = @intCast(pi.dwProcessId), .cmd = cmd, .hp = pi.hProcess };
        const fds = [3]*c_int{ &s.fin, &s.fout, &s.ferr };
        for (pr, 0..) |h, k| {
            if (h) |x| fds[k].* = _open_osfhandle(@bitCast(@intFromPtr(x)), if (k == 0) 0 else 0x4000);
        }
        return s;
    }

    fn waitfor(s: *__ZySpSt, timeout: f64) bool {
        if (s.rc != null) return true;
        const h = s.hp orelse return true;
        const ms: u32 = if (timeout < 0) 0xFFFFFFFF else @intFromFloat(@ceil(timeout * 1000));
        __zy_gil_begin_blocking();
        const r = WaitForSingleObject(h, ms);
        __zy_gil_end_blocking();
        if (r != 0) return false;
        var code: u32 = 0;
        _ = GetExitCodeProcess(h, &code);
        s.rc = @as(i32, @bitCast(code));
        _ = CloseHandle(h);
        s.hp = null;
        return true;
    }

    const Reader = struct {
        fd: c_int,
        buf: std.ArrayList(u8) = .empty,
        fn run(r: *Reader) void {
            var b: [65536]u8 = undefined;
            while (true) {
                const k = _read(r.fd, &b, b.len);
                if (k <= 0) break;
                r.buf.appendSlice(std.heap.c_allocator, b[0..@intCast(k)]) catch break;
            }
            _ = _close(r.fd);
        }
    };

    fn pump(s: *__ZySpSt, input: ?[]const u8, timeout: f64) __ZySpOut {
        var readers: [2]?*Reader = .{ null, null };
        var threads: [2]?__ZyAuxThread = .{ null, null };
        for ([2]*c_int{ &s.fout, &s.ferr }, 0..) |fdp, k| {
            if (fdp.* < 0) continue;
            const r = std.heap.c_allocator.create(Reader) catch @panic("MemoryError");
            r.* = .{ .fd = fdp.* };
            fdp.* = -1;
            readers[k] = r;
            threads[k] = __ZyAuxThread.spawn(Reader.run, .{r}) catch blk: {
                Reader.run(r);
                break :blk null;
            };
        }
        __zy_gil_begin_blocking();
        if (s.fin >= 0) {
            if (input) |data| {
                var off: usize = 0;
                while (off < data.len) {
                    const k = _write(s.fin, data.ptr + off, @intCast(@min(data.len - off, 1 << 20)));
                    if (k <= 0) break;
                    off += @intCast(k);
                }
            }
            _ = _close(s.fin);
            s.fin = -1;
        }
        __zy_gil_end_blocking();
        const done = waitfor(s, timeout);
        if (!done) {
            // Vencido: los lectores siguen hasta que el hijo cierre.
            for (threads) |t| if (t) |x| x.detach();
            return .{ .timed_out = true };
        }
        __zy_gil_begin_blocking();
        for (threads) |t| if (t) |x| x.join();
        __zy_gil_end_blocking();
        var out: []const u8 = "";
        var err: []const u8 = "";
        if (readers[0]) |r| out = __zy_str_dupe(r.buf.items);
        if (readers[1]) |r| err = __zy_str_dupe(r.buf.items);
        return .{ .out = out, .err = err };
    }
};

/// El nombre del hijo Zython embebido que `argv` lanza, si alguno.
fn __zy_sp_embedded_name(argv: []const []const u8) ?[]const u8 {
    const root = @import("root");
    if (comptime !@hasDecl(root, "__zy_sp_children")) return null;
    if (argv.len < 2) return null;
    const exe = argv[0];
    const base = exe[if (std.mem.lastIndexOfAny(u8, exe, "/\\")) |i| i + 1 else 0..];
    const is_py = std.mem.startsWith(u8, base, "python") or std.mem.eql(u8, exe, __zy_sys_executable());
    if (!is_py) return null;
    const script = argv[1];
    const sb = script[if (std.mem.lastIndexOfAny(u8, script, "/\\")) |i| i + 1 else 0..];
    inline for (root.__zy_sp_children) |ch| {
        if (std.mem.eql(u8, sb, ch[0])) return ch[0];
    }
    return null;
}
