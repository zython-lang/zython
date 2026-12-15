// ---- runtime/23_sockets.zig ----
// En Windows las mismas funciones vienen de Winsock (`ws2_32`), con otros
// tipos: se envuelven con la firma de POSIX (ver `__ZyWs`).
const __zy_c_socket = if (__zy_is_windows) __ZyWs.socket_ else if (__zy_is_wasm) __ZyNoSock.socket_ else @extern(*const fn (c_int, c_int, c_int) callconv(.c) c_int, .{ .name = "socket" });
const __zy_c_connect = if (__zy_is_windows) __ZyWs.connect_ else if (__zy_is_wasm) __ZyNoSock.addr_ else @extern(*const fn (c_int, *const __ZySockAddrIn, u32) callconv(.c) c_int, .{ .name = "connect" });
const __zy_c_bind = if (__zy_is_windows) __ZyWs.bind_ else if (__zy_is_wasm) __ZyNoSock.addr_ else @extern(*const fn (c_int, *const __ZySockAddrIn, u32) callconv(.c) c_int, .{ .name = "bind" });
const __zy_c_listen = if (__zy_is_windows) __ZyWs.listen_ else if (__zy_is_wasm) __ZyNoSock.listen_ else @extern(*const fn (c_int, c_int) callconv(.c) c_int, .{ .name = "listen" });
const __zy_c_accept = if (__zy_is_windows) __ZyWs.accept_ else if (__zy_is_wasm) __ZyNoSock.accept_ else @extern(*const fn (c_int, ?*anyopaque, ?*u32) callconv(.c) c_int, .{ .name = "accept" });
const __zy_c_send = if (__zy_is_windows) __ZyWs.send_ else if (__zy_is_wasm) __ZyNoSock.send_ else @extern(*const fn (c_int, [*]const u8, usize, c_int) callconv(.c) isize, .{ .name = "send" });
const __zy_c_recv = if (__zy_is_windows) __ZyWs.recv_ else if (__zy_is_wasm) __ZyNoSock.recv_ else @extern(*const fn (c_int, [*]u8, usize, c_int) callconv(.c) isize, .{ .name = "recv" });
const __zy_c_close = @extern(*const fn (c_int) callconv(.c) c_int, .{ .name = "close" });
const __zy_c_sock_close = if (__zy_is_windows) __ZyWs.close_ else if (__zy_is_wasm) __ZyNoSock.close_ else __zy_c_close;
const __zy_c_inet_pton = if (__zy_is_windows) __ZyWs.inet_pton_ else if (__zy_is_wasm) __ZyNoSock.pton_ else @extern(*const fn (c_int, [*:0]const u8, *u32) callconv(.c) c_int, .{ .name = "inet_pton" });
const __zy_c_gethostname = if (__zy_is_windows) __ZyWs.gethostname_ else if (__zy_is_wasm) __ZyNoSock.hostname_ else @extern(*const fn ([*]u8, usize) callconv(.c) c_int, .{ .name = "gethostname" });

/// WebAssembly (WASI) no tiene sockets del sistema: cada operación falla
/// como fallaría sin red (el socket existe como identidad, para que un
/// ejecutable fusionado los use entre sus compartimentos).
const __ZyNoSock = struct {
    var next: c_int = 1 << 24;
    fn socket_(_: c_int, _: c_int, _: c_int) c_int {
        next += 1;
        return next;
    }
    fn addr_(_: c_int, _: *const __ZySockAddrIn, _: u32) c_int { return -1; }
    fn listen_(_: c_int, _: c_int) c_int { return -1; }
    fn accept_(_: c_int, _: ?*anyopaque, _: ?*u32) c_int { return -1; }
    fn send_(_: c_int, _: [*]const u8, _: usize, _: c_int) isize { return -1; }
    fn recv_(_: c_int, _: [*]u8, _: usize, _: c_int) isize { return -1; }
    fn close_(_: c_int) c_int { return 0; }
    fn pton_(_: c_int, _: [*:0]const u8, _: *u32) c_int { return 0; }
    fn hostname_(b: [*]u8, n: usize) c_int {
        const name = "localhost";
        if (n <= name.len) return -1;
        @memcpy(b[0..name.len], name);
        b[name.len] = 0;
        return 0;
    }
};

/// Winsock con la firma de POSIX. Un SOCKET es un handle de 64 bits, pero
/// sus valores caben en 32 (es lo que hace también la CRT con `_open_osfhandle`).
const __ZyWs = struct {
    extern "ws2_32" fn WSAStartup(ver: u16, data: *[512]u8) callconv(.winapi) c_int;
    extern "ws2_32" fn WSAGetLastError() callconv(.winapi) c_int;
    extern "ws2_32" fn socket(af: c_int, kind: c_int, proto: c_int) callconv(.winapi) usize;
    extern "ws2_32" fn connect(s: usize, a: *const __ZySockAddrIn, l: c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn bind(s: usize, a: *const __ZySockAddrIn, l: c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn listen(s: usize, backlog: c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn accept(s: usize, a: ?*anyopaque, l: ?*c_int) callconv(.winapi) usize;
    extern "ws2_32" fn send(s: usize, b: [*]const u8, n: c_int, f: c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn recv(s: usize, b: [*]u8, n: c_int, f: c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn closesocket(s: usize) callconv(.winapi) c_int;
    extern "ws2_32" fn inet_pton(af: c_int, src: [*:0]const u8, dst: *u32) callconv(.winapi) c_int;
    extern "ws2_32" fn gethostname(b: [*]u8, n: c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn ioctlsocket(s: usize, cmd: i32, arg: *u32) callconv(.winapi) c_int;
    extern "ws2_32" fn WSAPoll(fds: [*]PollFd, n: u32, ms: c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn getsockopt(s: usize, level: c_int, name: c_int, val: *anyopaque, len: *c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn shutdown(s: usize, how: c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn WSASetLastError(e: c_int) callconv(.winapi) void;
    extern "ws2_32" fn sendto(s: usize, b: [*]const u8, n: c_int, f: c_int, a: *const anyopaque, l: c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn recvfrom(s: usize, b: [*]u8, n: c_int, f: c_int, a: *anyopaque, l: *c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn getsockname(s: usize, a: *anyopaque, l: *c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn getpeername(s: usize, a: *anyopaque, l: *c_int) callconv(.winapi) c_int;
    extern "ws2_32" fn setsockopt(s: usize, level: c_int, name: c_int, val: *const anyopaque, len: c_int) callconv(.winapi) c_int;
    const PollFd = extern struct { fd: usize, events: i16, revents: i16 };
    var started = false;
    fn start() void {
        if (started) return;
        started = true;
        var d: [512]u8 = undefined;
        _ = WSAStartup(0x0202, &d);
    }
    fn fd(s: usize) c_int {
        return if (s == ~@as(usize, 0)) -1 else @intCast(s);
    }
    fn h(f: c_int) usize {
        return @intCast(f);
    }
    fn socket_(af: c_int, kind: c_int, proto: c_int) c_int {
        start();
        return fd(socket(af, kind, proto));
    }
    fn connect_(f: c_int, a: *const __ZySockAddrIn, l: u32) c_int {
        return connect(h(f), a, @intCast(l));
    }
    fn bind_(f: c_int, a: *const __ZySockAddrIn, l: u32) c_int {
        return bind(h(f), a, @intCast(l));
    }
    fn listen_(f: c_int, backlog: c_int) c_int {
        return listen(h(f), backlog);
    }
    fn accept_(f: c_int, a: ?*anyopaque, l: ?*u32) c_int {
        var n: c_int = if (l) |p| @intCast(p.*) else 0;
        const r = fd(accept(h(f), a, if (l != null) &n else null));
        if (l) |p| p.* = @intCast(n);
        return r;
    }
    fn send_(f: c_int, b: [*]const u8, n: usize, fl: c_int) isize {
        return send(h(f), b, @intCast(@min(n, 1 << 30)), fl);
    }
    fn recv_(f: c_int, b: [*]u8, n: usize, fl: c_int) isize {
        return recv(h(f), b, @intCast(@min(n, 1 << 30)), fl);
    }
    fn close_(f: c_int) c_int {
        return closesocket(h(f));
    }
    fn inet_pton_(af: c_int, src: [*:0]const u8, dst: *u32) c_int {
        start();
        return inet_pton(af, src, dst);
    }
    fn gethostname_(b: [*]u8, n: usize) c_int {
        start();
        return gethostname(b, @intCast(n));
    }
    /// El código de Winsock como el `errno` de POSIX equivalente.
    fn errno() c_int {
        return posixOf(WSAGetLastError());
    }
    /// A Winsock code (`WSAGetLastError`, `SO_ERROR`) as POSIX numbers it.
    fn posixOf(code: c_int) c_int {
        return switch (code) {
            10004 => 4, // EINTR
            10009 => 9, // EBADF
            10013 => 13, // EACCES
            10022 => 22, // EINVAL
            10035 => 11, // EWOULDBLOCK
            10036 => 115, // EINPROGRESS
            10037 => 114, // EALREADY
            10038 => 88, // ENOTSOCK
            10043 => 93, // EPROTONOSUPPORT
            10044 => 94, // ESOCKTNOSUPPORT
            10047 => 97, // EAFNOSUPPORT
            10048 => 98, // EADDRINUSE
            10049 => 99, // EADDRNOTAVAIL
            10051 => 101, // ENETUNREACH
            10053 => 103, // ECONNABORTED
            10054 => 104, // ECONNRESET
            10057 => 107, // ENOTCONN
            10060 => 110, // ETIMEDOUT
            10061 => 111, // ECONNREFUSED
            10065 => 113, // EHOSTUNREACH
            else => code,
        };
    }
};

const __ZySocket = struct {
    pub const __zy_pytype = "socket";
    pub const __zy_typename = "<class 'socket.socket'>";
    fd: c_int = -1,
};
fn __zy_socket_gethostname() []const u8 {
    const buf = __zy_str_alloc().alloc(u8, 256) catch return "";
    if (__zy_c_gethostname(buf.ptr, buf.len) != 0) return "";
    return std.mem.span(@as([*:0]const u8, @ptrCast(buf.ptr)));
}
/// `struct hostent` of POSIX (`gethostbyaddr`).
const __ZyHostent = extern struct {
    h_name: ?[*:0]const u8,
    h_aliases: ?[*:null]?[*:0]const u8,
    h_addrtype: c_int,
    h_length: c_int,
    h_addr_list: ?[*:null]?[*]const u8,
};
const __zy_c_gethostbyaddr = if (__zy_is_windows or __zy_is_wasm) undefined else @extern(*const fn (*const anyopaque, u32, c_int) callconv(.c) ?*__ZyHostent, .{ .name = "gethostbyaddr" });
/// `(host, port)`, also held in a dynamic value: the host's text and the
/// port, or Python's TypeError for another value.
fn __zy_sock_pair(addr: anytype) __zy_RErr!struct { []const u8, ?i64 } {
    if (comptime @TypeOf(addr) == ZyAny) {
        const a = addr.unview();
        if (a != .tuple and a != .list) return __zy_raise(__ZY_TYPE_ERROR, "AF_INET address must be tuple, not " ++ "a value of another type");
        const xs = a.iterSlice();
        if (xs.len != 2) return __zy_raise(__ZY_TYPE_ERROR, "AF_INET address must be a pair (host, port)");
        const h = xs[0].unview();
        if (h != .str) return __zy_raise(__ZY_TYPE_ERROR, "str, bytes or bytearray expected, not another type");
        return .{ h.str, __zy_opt_i64(xs[1]) };
    }
    return .{ __zy_conv_as([]const u8, addr[0]), __zy_opt_i64(addr[1]) };
}
/// `(host, port)` as Python passes it.
fn __zy_sock_addr(addr: anytype) __ZySockAddrIn {
    const host: []const u8 = addr[0];
    const port: i64 = __zy_opt_i64(addr[1]) orelse 0;
    var sa = __ZySockAddrIn{ .port = std.mem.nativeToBig(u16, @intCast(port)) };
    const z = __zy_str_alloc().dupeZ(u8, if (host.len == 0) "127.0.0.1" else host) catch return sa;
    _ = __zy_c_inet_pton(2, z.ptr, &sa.addr);
    return sa;
}
// Un fallo de red es una excepción en Python, no un valor de retorno. De
// cada operación hay dos formas: la `_try`, que lanza, y la normal, que
// aborta con el traceback. El compilador emite la primera solo si el
// programa tiene un `except` capaz de capturarla.
/// The OSError of the last socket call (`__zy_zysock_raise`).
fn __zy_sock_err(op: []const u8) __zy_RErr {
    _ = op;
    return __zy_zysock_raise();
}

/// Los bytes de un `bytes`, un `bytearray` o un texto (UTF-8).
fn __zy_bytes_of(x: anytype) []const u8 {
    const T = @TypeOf(x);
    if (comptime T == ZyBytes) return x.data;
    if (comptime T == ZyBytearray) return x.items.items;
    if (comptime @typeInfo(T) == .optional) return __zy_bytes_of(x orelse @panic("TypeError: expected str, bytes or os.PathLike object, not NoneType"));
    if (comptime T == ZyAny) {
        // (A subclass of `str` or `bytes`: its value.)
        const v = x.builtinValue();
        // A path-like object (`Path`): its `__fspath__()`, as CPython's.
        if (comptime @hasDecl(@This(), "__zy_meth_has")) if (v == .obj and @This().__zy_meth_has(v, "__fspath__")) {
            return __zy_bytes_of(__zy_dyn_callmethod(v, "__fspath__", .{}, __zy_kwdict(.{})));
        };
        return switch (v) {
            .str => |sv| sv,
            else => __zy_bytes_of(__zy_dyn_as(ZyBytes, v)),
        };
    }
    if (comptime isStringType(T)) return x;
    // Any other value (a dict into `h.update`, reached by name): Python's
    // TypeError when it runs, as for the arguments a method cannot take
    // (codegen `emitDynMethodCall`).
    @panic("TypeError: a bytes-like object is required");
}
fn __zy_sock_send_all(s: __ZySocket, data_in: anytype, flags: i64, all: bool) __zy_RErr!ZyInt {
    const data = __zy_bytes_of(data_in);
    if (__ZyFu.get(s.fd)) |e| {
        if (!__ZyFu.send(e, data)) return __zy_raise(__ZY_CONNECTION_ERROR, "[Errno 32] Broken pipe");
        return ZyInt.fromI64(@intCast(data.len));
    }
    if (comptime __ZyRd.enabled) {
        if (__ZyRd.get(s.fd)) |cn| {
            if (!__ZyRd.send(cn, data)) return __zy_raise(__ZY_CONNECTION_ERROR, "[Errno 32] Broken pipe");
            return ZyInt.fromI64(@intCast(data.len));
        }
    }
    var sent: usize = 0;
    while (sent < data.len) {
        // (The GIL is let go while the system blocks, as in CPython: other
        // threads run meanwhile. Its error number, read before taking it back.)
        __zy_gil_begin_blocking();
        const n = __zy_c_send(s.fd, data.ptr + sent, data.len - sent, @intCast(flags));
        const en = if (n < 0) __zy_zysock_errno() else 0;
        __zy_gil_end_blocking();
        if (n < 0) return __zy_zysock_raise_code(en);
        if (n == 0) break;
        sent += @intCast(n);
        if (!all) break;
    }
    return ZyInt.fromI64(@intCast(sent));
}
fn __zy_sock_recv_flags(s: __ZySocket, n: i64, flags: i64) __zy_RErr![]const u8 {
    const want: usize = @intCast(if (n <= 0) 4096 else n);
    if (__ZyFu.get(s.fd)) |e| {
        const r = __ZyFu.recv(e, want) orelse
            return __zy_raise(__ZY_CONNECTION_ERROR, "[Errno 104] Connection reset by peer");
        // En paralelo el trozo viene del montón de intercambio: pasa al
        // de este compartimento y se suelta allí.
        if (comptime __zy_fused_parallel) {
            if (r.len == 0) return "";
            const own = __zy_str_alloc().dupe(u8, r) catch @panic("MemoryError");
            std.heap.c_allocator.free(r);
            return own;
        }
        return r;
    }
    if (comptime __ZyRd.enabled) if (__ZyRd.get(s.fd)) |cn| return __ZyRd.recv(cn, want) orelse
        __zy_raise(__ZY_CONNECTION_ERROR, "[Errno 104] Connection reset by peer");
    const buf = __zy_str_alloc().alloc(u8, want) catch @panic("MemoryError");
    __zy_gil_begin_blocking();
    const got = __zy_c_recv(s.fd, buf.ptr, want, @intCast(flags));
    const en = if (got < 0) __zy_zysock_errno() else 0;
    __zy_gil_end_blocking();
    if (got < 0) return __zy_zysock_raise_code(en);
    if (got == 0) return "";
    return buf[0..@intCast(got)];
}
/// `dup(2)` (the C runtime's `_dup` on Windows).
const __zy_c_dup = @extern(*const fn (c_int) callconv(.c) c_int, .{ .name = if (__zy_is_windows) "_dup" else "dup" });
fn __zy_sock_close(s: __ZySocket) void {
    if (__ZyFu.close(s.fd)) return;
    if (comptime __ZyRd.enabled) {
        if (__ZyRd.close(s.fd)) return;
        __ZyRd.closeListener(s.fd);
    }
    _ = __zy_c_sock_close(s.fd);
}


/// `_zyselect.poll(fds, events, timeout_ms)` (stdlib/select.py): poll(2)
/// on the descriptors with the events asked of each; what happened to each
/// one (its `revents`, 0 when nothing did), in the same order. A negative
/// timeout waits for ever. Interrupted by a signal, it waits again (PEP
/// 475).
fn __zy__zyselect_poll_try(fds: anytype, events: anytype, timeout_ms: i64) __zy_RErr!ZyAny {
    const fs = ZyAny.from(fds).iterSlice();
    const es = ZyAny.from(events).iterSlice();
    var out = ZyList(ZyAny).init();
    if (comptime __zy_is_wasm or __zy_is_windows) {
        return __zy_raise(__ZY_OS_ERROR, "[Errno 38] Function not implemented");
    } else {
        const A = __zy_str_alloc();
        const rev = A.alloc(i16, fs.len) catch @panic("MemoryError");
        @memset(rev, 0);
        var pf: std.ArrayListUnmanaged(std.posix.pollfd) = .empty;
        var pf_idx: std.ArrayListUnmanaged(usize) = .empty;
        var has_rd_conn = false;
        for (fs, 0..) |f, i| {
            const fd: c_int = @intCast(f.asI64());
            const ev: i16 = @intCast(if (i < es.len) es[i].asI64() else 0);
            if (comptime __ZyRd.enabled) if (__ZyRd.get(fd) != null) {
                has_rd_conn = true;
                continue;
            };
            pf.append(A, .{ .fd = fd, .events = ev, .revents = 0 }) catch @panic("MemoryError");
            pf_idx.append(A, i) catch @panic("MemoryError");
            if (comptime __ZyRd.enabled) if (__ZyRd.rendezvousFd(fd)) |rv_fd| {
                pf.append(A, .{ .fd = rv_fd, .events = ev, .revents = 0 }) catch @panic("MemoryError");
                pf_idx.append(A, i) catch @panic("MemoryError");
            };
        }
        var dummy = [1]std.posix.pollfd{.{ .fd = -1, .events = 0, .revents = 0 }};
        const ms: c_int = if (timeout_ms < 0) -1 else @intCast(@min(timeout_ms, std.math.maxInt(c_int)));
        if (!has_rd_conn) {
            while (true) {
                const ptr: [*]std.posix.pollfd = if (pf.items.len > 0) pf.items.ptr else &dummy;
                __zy_gil_begin_blocking();
                const r = std.c.poll(ptr, @intCast(pf.items.len), ms);
                const en = if (r < 0) __zy_c_errno() else 0;
                __zy_gil_end_blocking();
                if (r >= 0) break;
                if (en == 4) continue; // EINTR
                return __zy_zysock_raise_code(en);
            }
            for (pf.items, pf_idx.items) |p, orig| rev[orig] |= p.revents;
        } else {
            const deadline: i64 = if (timeout_ms < 0) std.math.maxInt(i64) else __zy_now_ns(true) +| timeout_ms *| 1_000_000;
            while (true) {
                var any_ready = false;
                if (comptime __ZyRd.enabled) for (fs, 0..) |f, i| {
                    if (__ZyRd.get(@intCast(f.asI64()))) |cn| {
                        const ev: i16 = @intCast(if (i < es.len) es[i].asI64() else 0);
                        const rr = __ZyRd.ready(cn, ev);
                        if (rr != 0) {
                            rev[i] |= rr;
                            any_ready = true;
                        }
                    }
                };
                const now = __zy_now_ns(true);
                const rem_ms: i64 = if (timeout_ms < 0) 5 else @divTrunc(@max(@as(i64, 0), deadline - now) + 999_999, 1_000_000);
                const slice_ms: c_int = if (any_ready or timeout_ms == 0) 0 else @intCast(@min(rem_ms, @as(i64, 5)));
                if (pf.items.len > 0 or (!any_ready and slice_ms > 0)) {
                    for (pf.items) |*p| p.revents = 0;
                    const ptr: [*]std.posix.pollfd = if (pf.items.len > 0) pf.items.ptr else &dummy;
                    __zy_gil_begin_blocking();
                    const r = std.c.poll(ptr, @intCast(pf.items.len), slice_ms);
                    const en = if (r < 0) __zy_c_errno() else 0;
                    __zy_gil_end_blocking();
                    if (r < 0) {
                        if (en == 4) continue;
                        return __zy_zysock_raise_code(en);
                    }
                    if (r > 0) {
                        for (pf.items, pf_idx.items) |p, orig| rev[orig] |= p.revents;
                        any_ready = true;
                    }
                }
                if (any_ready or timeout_ms == 0) break;
                if (timeout_ms >= 0 and __zy_now_ns(true) >= deadline) break;
            }
        }
        for (rev) |r| out.append(ZyAny.from(ZyInt.fromI64(@as(u16, @bitCast(r)))));
    }
    return ZyAny{ .list = __zy_box_handle(out) };
}
fn __zy__zyselect_poll(fds: anytype, events: anytype, timeout_ms: i64) ZyAny {
    return __zy__zyselect_poll_try(fds, events, timeout_ms) catch __zy_unhandled();
}

// ---- `_zysocket` (stdlib/_socket.py): the system's sockets, by descriptor ----
// What `_socket.socket` does, one call of the system each. A descriptor of
// a compartment of a fused executable (`__ZyFu`) or of the Direct Route
// (`__ZyRd`) goes where those take it, as with the sockets above.

/// A constant of the system's socket interface (`std.posix.AF.INET6`; on
/// Windows, Winsock's), or Linux's value where the target does not describe
/// it.
fn __zy_sockc(comptime group: []const u8, comptime name: []const u8, comptime linux: i64) ZyInt {
    if (comptime __zy_is_wasm) return ZyInt.fromI64(linux);
    const Sys = if (__zy_is_windows) std.os.windows.ws2_32 else std.posix;
    // (Winsock's values of the groups `ws2_32` does not describe.)
    if (comptime __zy_is_windows) {
        const win = .{
            .{ "IP", "TOS", 3 },              .{ "IP", "TTL", 4 },               .{ "IP", "MULTICAST_IF", 9 },
            .{ "IP", "MULTICAST_TTL", 10 },   .{ "IP", "MULTICAST_LOOP", 11 },   .{ "IP", "ADD_MEMBERSHIP", 12 },
            .{ "IP", "DROP_MEMBERSHIP", 13 }, .{ "IPV6", "UNICAST_HOPS", 4 },    .{ "IPV6", "MULTICAST_IF", 9 },
            .{ "IPV6", "MULTICAST_HOPS", 10 }, .{ "IPV6", "MULTICAST_LOOP", 11 }, .{ "IPV6", "JOIN_GROUP", 12 },
            .{ "IPV6", "LEAVE_GROUP", 13 },   .{ "IPV6", "V6ONLY", 27 },         .{ "AI", "PASSIVE", 1 },
            .{ "AI", "CANONNAME", 2 },        .{ "AI", "NUMERICHOST", 4 },       .{ "AI", "NUMERICSERV", 8 },
            .{ "AI", "ALL", 0x100 },          .{ "AI", "ADDRCONFIG", 0x400 },    .{ "AI", "V4MAPPED", 0x800 },
            .{ "NI", "NOFQDN", 1 },           .{ "NI", "NUMERICHOST", 2 },       .{ "NI", "NAMEREQD", 4 },
            .{ "NI", "NUMERICSERV", 8 },      .{ "NI", "DGRAM", 16 },            .{ "SHUT", "RD", 0 },
            .{ "SHUT", "WR", 1 },             .{ "SHUT", "RDWR", 2 },
        };
        inline for (win) |e| {
            if (comptime std.mem.eql(u8, e[0], group) and std.mem.eql(u8, e[1], name)) return ZyInt.fromI64(e[2]);
        }
    }
    if (comptime !@hasDecl(Sys, group)) return ZyInt.fromI64(linux);
    const G = @field(Sys, group);
    if (comptime @TypeOf(G) != type) return ZyInt.fromI64(linux);
    switch (comptime @typeInfo(G)) {
        .@"struct", .@"enum", .@"union", .@"opaque" => {},
        else => return ZyInt.fromI64(linux),
    }
    if (comptime @hasDecl(G, name)) return ZyInt.fromI64(@intCast(@field(G, name)));
    // A set of flags described as a packed struct (`AI`): the one flag.
    if (comptime @typeInfo(G) == .@"struct" and @typeInfo(G).@"struct".layout == .@"packed" and @hasField(G, name)) {
        var v: G = .{};
        @field(v, name) = true;
        const B = @typeInfo(G).@"struct".backing_integer.?;
        return ZyInt.fromI64(@intCast(@as(B, @bitCast(v))));
    }
    return ZyInt.fromI64(linux);
}

/// The last error of a socket call, as POSIX numbers it.
fn __zy_zysock_errno() i32 {
    return if (comptime __zy_is_windows) __ZyWs.errno() else if (comptime __zy_is_wasm) 38 else __zy_c_errno();
}
/// The class of OSError CPython raises for `errno` (PEP 3151).
fn __zy_errno_exc(e: i32) u32 {
    if (comptime __zy_is_windows or __zy_is_wasm) return switch (e) {
        111 => __ZY_CONNECTION_REFUSED_ERROR,
        110 => __ZY_TIMEOUT_ERROR,
        104 => __ZY_CONNECTION_RESET_ERROR,
        103 => __ZY_CONNECTION_ABORTED_ERROR,
        32 => __ZY_BROKEN_PIPE_ERROR,
        1, 13 => __ZY_PERMISSION_ERROR,
        11, 114, 115 => __ZY_BLOCKING_IO_ERROR,
        4 => __ZY_INTERRUPTED_ERROR,
        2 => __ZY_FILE_NOT_FOUND_ERROR,
        17 => __ZY_FILE_EXISTS_ERROR,
        20 => __ZY_NOT_A_DIRECTORY_ERROR,
        21 => __ZY_IS_A_DIRECTORY_ERROR,
        10 => __ZY_CHILD_PROCESS_ERROR,
        3 => __ZY_PROCESS_LOOKUP_ERROR,
        else => __ZY_OS_ERROR,
    };
    const E = std.posix.E;
    const table = .{
        .{ "AGAIN", __ZY_BLOCKING_IO_ERROR },       .{ "ALREADY", __ZY_BLOCKING_IO_ERROR },
        .{ "INPROGRESS", __ZY_BLOCKING_IO_ERROR },  .{ "CHILD", __ZY_CHILD_PROCESS_ERROR },
        .{ "PIPE", __ZY_BROKEN_PIPE_ERROR },        .{ "SHUTDOWN", __ZY_BROKEN_PIPE_ERROR },
        .{ "CONNABORTED", __ZY_CONNECTION_ABORTED_ERROR }, .{ "CONNREFUSED", __ZY_CONNECTION_REFUSED_ERROR },
        .{ "CONNRESET", __ZY_CONNECTION_RESET_ERROR }, .{ "EXIST", __ZY_FILE_EXISTS_ERROR },
        .{ "NOENT", __ZY_FILE_NOT_FOUND_ERROR },    .{ "INTR", __ZY_INTERRUPTED_ERROR },
        .{ "ISDIR", __ZY_IS_A_DIRECTORY_ERROR },    .{ "NOTDIR", __ZY_NOT_A_DIRECTORY_ERROR },
        .{ "ACCES", __ZY_PERMISSION_ERROR },        .{ "PERM", __ZY_PERMISSION_ERROR },
        .{ "SRCH", __ZY_PROCESS_LOOKUP_ERROR },     .{ "TIMEDOUT", __ZY_TIMEOUT_ERROR },
    };
    inline for (table) |p| {
        if (comptime @hasField(E, p[0])) if (e == @intFromEnum(@field(E, p[0]))) return p[1];
    }
    return __ZY_OS_ERROR;
}
/// OSError for `errno` e: `[Errno 111] Connection refused`, of its class.
fn __zy_zysock_raise_code(e: i32) __zy_RErr {
    const text: []const u8 = if (comptime __zy_is_windows or __zy_is_wasm) switch (e) {
        111 => "Connection refused",
        110 => "Connection timed out",
        104 => "Connection reset by peer",
        32 => "Broken pipe",
        98 => "Address already in use",
        13, 1 => "Permission denied",
        11 => "Resource temporarily unavailable",
        38 => "Function not implemented",
        else => "Unknown error",
    } else std.mem.span(__zy_c_strerror(e));
    const msg = std.fmt.allocPrint(__zy_str_alloc(), "[Errno {d}] {s}", .{ e, text }) catch text;
    return __zy_raise(__zy_errno_exc(e), msg);
}
fn __zy_zysock_raise() __zy_RErr {
    return __zy_zysock_raise_code(__zy_zysock_errno());
}

/// A socket address as the system takes it, with its length.
const __ZySockA = struct {
    b: [128]u8 align(8) = [_]u8{0} ** 128,
    len: u32 = 0,
};
const __zy_af_inet: i64 = 2;
fn __zy_af_inet6() i64 {
    return __zy_sockc("AF", "INET6", 10).small();
}
fn __zy_af_unix() i64 {
    return __zy_sockc("AF", "UNIX", 1).small();
}
/// Write the family (and, on the BSDs, the length) at the front of `a`.
fn __zy_zysock_set_family(a: *__ZySockA, family: i64, len: u32) void {
    a.len = len;
    if (comptime __zy_is_windows or __zy_is_wasm or @import("builtin").os.tag == .linux) {
        std.mem.writeInt(u16, a.b[0..2], @intCast(family), .little);
    } else {
        a.b[0] = @intCast(len);
        a.b[1] = @intCast(family);
    }
}
fn __zy_zysock_family_of(a: *const __ZySockA) i64 {
    if (comptime __zy_is_windows or __zy_is_wasm or @import("builtin").os.tag == .linux) return std.mem.readInt(u16, a.b[0..2], .little);
    return a.b[1];
}
/// The four or sixteen bytes of an IP address written as text (`"1.2.3.4"`,
/// `"::1"`), or null when it is not one.
fn __zy_zysock_pton(family: i64, text: []const u8, out: []u8) bool {
    if (family == __zy_af_inet) {
        var parts: usize = 0;
        var it = std.mem.splitScalar(u8, text, '.');
        while (it.next()) |p| : (parts += 1) {
            if (parts >= 4 or p.len == 0 or p.len > 3) return false;
            for (p) |c| if (c < '0' or c > '9') return false;
            const v = std.fmt.parseInt(u16, p, 10) catch return false;
            if (v > 255) return false;
            out[parts] = @intCast(v);
        }
        return parts == 4;
    }
    // IPv6: up to eight groups, one `::`, maybe an IPv4 tail.
    var groups: [8]u16 = undefined;
    var n: usize = 0;
    var gap: ?usize = null;
    var i: usize = 0;
    if (std.mem.startsWith(u8, text, "::")) {
        gap = 0;
        i = 2;
        if (text.len == 2) {
            @memset(out[0..16], 0);
            return true;
        }
    } else if (text.len > 0 and text[0] == ':') return false;
    while (i < text.len) {
        var j = i;
        while (j < text.len and text[j] != ':') j += 1;
        const part = text[i..j];
        if (part.len == 0) return false;
        if (std.mem.indexOfScalar(u8, part, '.') != null) {
            if (j != text.len or n > 6) return false;
            var v4: [4]u8 = undefined;
            if (!__zy_zysock_pton(__zy_af_inet, part, &v4)) return false;
            groups[n] = (@as(u16, v4[0]) << 8) | v4[1];
            groups[n + 1] = (@as(u16, v4[2]) << 8) | v4[3];
            n += 2;
            break;
        }
        if (part.len > 4 or n >= 8) return false;
        groups[n] = std.fmt.parseInt(u16, part, 16) catch return false;
        n += 1;
        if (j == text.len) break;
        if (j + 1 < text.len and text[j + 1] == ':') {
            if (gap != null) return false;
            gap = n;
            i = j + 2;
            if (i == text.len) break;
        } else {
            if (j + 1 == text.len) return false;
            i = j + 1;
        }
    }
    var full: [8]u16 = [_]u16{0} ** 8;
    if (gap) |g| {
        if (n >= 8) return false;
        for (0..g) |k| full[k] = groups[k];
        const tail = n - g;
        for (0..tail) |k| full[8 - tail + k] = groups[g + k];
    } else {
        if (n != 8) return false;
        full = groups;
    }
    for (full, 0..) |g, k| std.mem.writeInt(u16, out[k * 2 ..][0..2], g, .big);
    return true;
}
/// An IP address as text, as the C library writes it (`inet_ntop`): IPv6
/// with its longest run of zero groups as `::`, an IPv4-mapped one as
/// `::ffff:1.2.3.4`.
fn __zy_zysock_ntop(family: i64, b: []const u8) []const u8 {
    var buf: [64]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    if (family == __zy_af_inet) {
        w.print("{d}.{d}.{d}.{d}", .{ b[0], b[1], b[2], b[3] }) catch {};
    } else {
        var g: [8]u16 = undefined;
        for (0..8) |k| g[k] = std.mem.readInt(u16, b[k * 2 ..][0..2], .big);
        var best: usize = 0;
        var best_len: usize = 0;
        var k: usize = 0;
        while (k < 8) {
            if (g[k] != 0) {
                k += 1;
                continue;
            }
            var e = k;
            while (e < 8 and g[e] == 0) e += 1;
            if (e - k > best_len) {
                best = k;
                best_len = e - k;
            }
            k = e;
        }
        if (best_len < 2) best_len = 0;
        k = 0;
        while (k < 8) {
            if (best_len > 0 and k == best) {
                w.writeAll(if (k == 0) "::" else ":") catch {};
                k += best_len;
                continue;
            }
            // An IPv4 tail: `::ffff:a.b.c.d` and `::a.b.c.d`.
            if (k == 6 and best == 0 and (best_len == 6 or (best_len == 5 and g[5] == 0xffff))) {
                w.print("{d}.{d}.{d}.{d}", .{ b[12], b[13], b[14], b[15] }) catch {};
                break;
            }
            w.print("{x}", .{g[k]}) catch {};
            if (k < 7) w.writeAll(":") catch {};
            k += 1;
        }
    }
    return __zy_str_alloc().dupe(u8, w.buffered()) catch "";
}

/// The address of a host's name (`"localhost"`) for `family`, as the
/// system's resolver finds it.
fn __zy_zysock_resolve(family: i64, host: []const u8, out: []u8) __zy_RErr!void {
    if (comptime __zy_is_windows or __zy_is_wasm) {
        if (std.mem.eql(u8, host, "localhost")) {
            if (family == __zy_af_inet) @memcpy(out[0..4], &[_]u8{ 127, 0, 0, 1 }) else @memcpy(out[0..16], &[_]u8{0} ** 15 ++ [_]u8{1});
            return;
        }
        return __zy_raise(__ZY_OS_ERROR, "[Errno -2] Name or service not known");
    } else {
        const z = __zy_str_alloc().dupeZ(u8, host) catch @panic("MemoryError");
        var hints = std.mem.zeroes(std.c.addrinfo);
        hints.family = @intCast(family);
        var res: ?*std.c.addrinfo = null;
        const rc = std.c.getaddrinfo(z.ptr, null, &hints, &res);
        if (@intFromEnum(rc) != 0) return __zy_raise(__ZY_OS_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "[Errno {d}] {s}", .{ @intFromEnum(rc), std.mem.span(std.c.gai_strerror(rc)) }) catch "gaierror");
        const ai = res orelse return __zy_raise(__ZY_OS_ERROR, "[Errno -2] Name or service not known");
        defer std.c.freeaddrinfo(ai);
        const sa: [*]const u8 = @ptrCast(ai.addr orelse return __zy_raise(__ZY_OS_ERROR, "[Errno -2] Name or service not known"));
        if (family == __zy_af_inet) @memcpy(out[0..4], sa[4..8]) else @memcpy(out[0..16], sa[8..24]);
    }
}

/// A Python address for `family` as the system takes it: `(host, port)`
/// for IPv4 (`""` is any address, `"<broadcast>"` the broadcast one),
/// `(host, port[, flowinfo, scope_id])` for IPv6, a path for AF_UNIX.
fn __zy_zysock_addr_in(family: i64, addr0: anytype) __zy_RErr!__ZySockA {
    const addr = ZyAny.from(addr0).unview();
    var a = __ZySockA{};
    if (family == __zy_af_unix()) {
        const p = __zy_bytes_of(addr);
        if (p.len >= 108) return __zy_raise(__ZY_OS_ERROR, "AF_UNIX path too long");
        @memcpy(a.b[2 .. 2 + p.len], p);
        __zy_zysock_set_family(&a, family, @intCast(2 + p.len + 1));
        return a;
    }
    const fam_name: []const u8 = if (family == __zy_af_inet) "AF_INET" else "AF_INET6";
    if (addr != .tuple) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "{s} address must be tuple, not {s}", .{ fam_name, addr.pyType() }) catch "address must be tuple");
    const xs = addr.iterSlice();
    if (family == __zy_af_inet and xs.len != 2) return __zy_raise(__ZY_TYPE_ERROR, "AF_INET address must be a pair (host, port)");
    if (family != __zy_af_inet and (xs.len < 2 or xs.len > 4)) return __zy_raise(__ZY_TYPE_ERROR, "AF_INET6 address must be a tuple (host, port[, flowinfo[, scopeid]])");
    const hv = xs[0].unview();
    const host: []const u8 = switch (hv) {
        .str => |s| s,
        .obj => __zy_bytes_of(hv),
        else => return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "str, bytes or bytearray expected, not {s}", .{hv.pyType()}) catch "str expected"),
    };
    const pv = xs[1].unview();
    if (pv != .int and pv != .boolean) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'{s}' object cannot be interpreted as an integer", .{pv.pyType()}) catch "port");
    const port = pv.asI64();
    if (port < 0 or port > 65535) return __zy_raise(__ZY_OVERFLOW_ERROR, "port must be 0-65535.");
    if (family == __zy_af_inet) {
        // sockaddr_in: family, port, address.
        std.mem.writeInt(u16, a.b[2..4], @intCast(port), .big);
        if (host.len == 0) {} else if (std.mem.eql(u8, host, "<broadcast>")) {
            @memset(a.b[4..8], 0xff);
        } else if (!__zy_zysock_pton(family, host, a.b[4..8])) try __zy_zysock_resolve(family, host, a.b[4..8]);
        __zy_zysock_set_family(&a, family, 16);
    } else {
        // sockaddr_in6: family, port, flowinfo, address, scope id.
        std.mem.writeInt(u16, a.b[2..4], @intCast(port), .big);
        if (xs.len > 2) std.mem.writeInt(u32, a.b[4..8], @intCast(xs[2].asI64()), .big);
        if (host.len == 0) {} else if (!__zy_zysock_pton(family, host, a.b[8..24])) try __zy_zysock_resolve(family, host, a.b[8..24]);
        if (xs.len > 3) std.mem.writeInt(u32, a.b[24..28], @intCast(xs[3].asI64()), .little);
        __zy_zysock_set_family(&a, family, 28);
    }
    return a;
}
/// The Python value of a socket address the system gave.
fn __zy_zysock_addr_out(a: *const __ZySockA) ZyAny {
    const fam = __zy_zysock_family_of(a);
    var xs = ZyList(ZyAny).init();
    xs.is_tuple = true;
    if (a.len == 0) return ZyAny.from(@as([]const u8, ""));
    if (fam == __zy_af_inet) {
        xs.append(ZyAny.from(__zy_zysock_ntop(fam, a.b[4..8])));
        xs.append(ZyAny.from(ZyInt.fromI64(std.mem.readInt(u16, a.b[2..4], .big))));
    } else if (fam == __zy_af_inet6()) {
        xs.append(ZyAny.from(__zy_zysock_ntop(fam, a.b[8..24])));
        xs.append(ZyAny.from(ZyInt.fromI64(std.mem.readInt(u16, a.b[2..4], .big))));
        xs.append(ZyAny.from(ZyInt.fromI64(std.mem.readInt(u32, a.b[4..8], .big))));
        xs.append(ZyAny.from(ZyInt.fromI64(std.mem.readInt(u32, a.b[24..28], .little))));
    } else if (fam == __zy_af_unix()) {
        const path = a.b[2..@max(a.len, 2)];
        const end = std.mem.indexOfScalar(u8, path, 0) orelse path.len;
        // An abstract name (Linux) starts with a zero byte: bytes.
        if (path.len > 0 and path[0] == 0) return ZyAny.from(ZyBytes{ .data = __zy_str_alloc().dupe(u8, path) catch "" });
        return ZyAny.from(@as([]const u8, __zy_str_alloc().dupe(u8, path[0..end]) catch ""));
    } else {
        xs.append(ZyAny.from(ZyInt.fromI64(fam)));
        xs.append(ZyAny.from(ZyBytes{ .data = __zy_str_alloc().dupe(u8, a.b[2..@max(a.len, 2)]) catch "" }));
    }
    return .{ .tuple = __zy_box_handle(xs) };
}

/// `_zysocket.socket(family, type, proto)`: a new descriptor.
fn __zy__zysocket_socket_try(family: i64, kind: i64, proto: i64) __zy_RErr!ZyInt {
    const fd = __zy_c_socket(@intCast(family), @intCast(kind), @intCast(proto));
    if (fd < 0) return __zy_zysock_raise();
    return ZyInt.fromI64(fd);
}
fn __zy__zysocket_socket(family: i64, kind: i64, proto: i64) ZyInt {
    return __zy__zysocket_socket_try(family, kind, proto) catch __zy_unhandled();
}
fn __zy__zysocket_close_try(fd: i64) __zy_RErr!void {
    __zy_sock_close(.{ .fd = @intCast(fd) });
}
fn __zy__zysocket_close(fd: i64) void {
    __zy__zysocket_close_try(fd) catch __zy_unhandled();
}
fn __zy__zysocket_dup_try(fd: i64) __zy_RErr!ZyInt {
    if (comptime __zy_is_windows or __zy_is_wasm) return __zy_zysock_raise_code(38);
    const r = __zy_c_dup(@intCast(fd));
    if (r < 0) return __zy_zysock_raise();
    return ZyInt.fromI64(r);
}
fn __zy__zysocket_dup(fd: i64) ZyInt {
    return __zy__zysocket_dup_try(fd) catch __zy_unhandled();
}
/// Whether `fd` is ready to read (or to write) within `timeout` seconds (a
/// negative one waits for ever). A compartment's or Direct Route's channel
/// is always ready: its calls wait themselves.
fn __zy__zysocket_wait_try(fd: i64, write_: i64, timeout: f64) __zy_RErr!bool {
    const write = write_ != 0;
    if (__ZyFu.get(@intCast(fd)) != null) return true;
    const ms: c_int = if (timeout < 0) -1 else @intFromFloat(@min(@ceil(timeout * 1000.0), 2147483647.0));
    if (comptime __ZyRd.enabled) {
        if (__ZyRd.get(@intCast(fd))) |cn| return __ZyRd.waitReady(cn, write, ms);
        if (!write) if (__ZyRd.rendezvousFd(@intCast(fd))) |rv_fd| {
            var p = [2]std.posix.pollfd{
                .{ .fd = @intCast(fd), .events = std.posix.POLL.IN, .revents = 0 },
                .{ .fd = rv_fd, .events = std.posix.POLL.IN, .revents = 0 },
            };
            while (true) {
                __zy_gil_begin_blocking();
                const r = std.c.poll(&p, 2, ms);
                const en = if (r < 0) __zy_c_errno() else 0;
                __zy_gil_end_blocking();
                if (r >= 0) return r > 0;
                if (en != 4) return __zy_zysock_raise_code(en);
            }
        };
    }
    if (comptime __zy_is_wasm) {
        return __zy_zysock_raise_code(38);
    } else if (comptime __zy_is_windows) {
        var p = [1]__ZyWs.PollFd{.{ .fd = __ZyWs.h(@intCast(fd)), .events = if (write) 0x10 else 0x100, .revents = 0 }};
        __zy_gil_begin_blocking();
        const r = __ZyWs.WSAPoll(&p, 1, ms);
        const en = if (r < 0) __zy_zysock_errno() else 0;
        __zy_gil_end_blocking();
        if (r < 0) return __zy_zysock_raise_code(en);
        return r > 0;
    } else {
        var p = [1]std.posix.pollfd{.{ .fd = @intCast(fd), .events = if (write) std.posix.POLL.OUT else std.posix.POLL.IN, .revents = 0 }};
        while (true) {
            __zy_gil_begin_blocking();
            const r = std.c.poll(&p, 1, ms);
            const en = if (r < 0) __zy_c_errno() else 0;
            __zy_gil_end_blocking();
            if (r >= 0) return r > 0;
            if (en != 4) return __zy_zysock_raise_code(en); // EINTR: again
        }
    }
}
fn __zy__zysocket_wait(fd: i64, write: i64, timeout: f64) bool {
    return __zy__zysocket_wait_try(fd, write, timeout) catch __zy_unhandled();
}
/// The descriptor's blocking mode (`O_NONBLOCK`, `FIONBIO`).
fn __zy__zysocket_setblocking_try(fd: i64, blocking_: i64) __zy_RErr!void {
    const blocking = blocking_ != 0;
    if (__ZyFu.get(@intCast(fd)) != null) return;
    if (comptime __ZyRd.enabled) if (__ZyRd.get(@intCast(fd)) != null) return;
    if (comptime __zy_is_wasm) {
        return;
    } else if (comptime __zy_is_windows) {
        var on: u32 = if (blocking) 0 else 1;
        if (__ZyWs.ioctlsocket(__ZyWs.h(@intCast(fd)), @bitCast(@as(u32, 0x8004667E)), &on) != 0) return __zy_zysock_raise();
    } else {
        const fl = std.c.fcntl(@intCast(fd), std.c.F.GETFL);
        if (fl < 0) return __zy_zysock_raise();
        const nb: c_int = @bitCast(@as(u32, @bitCast(std.c.O{ .NONBLOCK = true })));
        if (std.c.fcntl(@intCast(fd), std.c.F.SETFL, if (blocking) fl & ~nb else fl | nb) < 0) return __zy_zysock_raise();
    }
}
fn __zy__zysocket_setblocking(fd: i64, blocking: i64) void {
    __zy__zysocket_setblocking_try(fd, blocking) catch __zy_unhandled();
}
/// `connect(address)`: with a timeout (seconds; negative for none) the
/// descriptor is not blocking, and the connection is waited for that long
/// (CPython's TimeoutError "timed out" when it does not come).
fn __zy__zysocket_connect_try(fd: i64, family: i64, addr: anytype, timeout: f64) __zy_RErr!void {
    const cfd: c_int = @intCast(fd);
    if (family == __zy_af_inet) {
        const pr = try __zy_sock_pair(ZyAny.from(addr));
        if (__ZyFu.connect(cfd, pr[0], pr[1] orelse 0)) return;
        if (comptime __ZyRd.enabled) if (__ZyRd.wanted()) {
            const port: i64 = pr[1] orelse 0;
            if (port > 0 and port < 65536 and __ZyRd.connect(cfd, pr[0], @intCast(port))) return;
        };
    }
    const a = try __zy_zysock_addr_in(family, addr);
    __zy_gil_begin_blocking();
    const rc = __zy_c_connect(cfd, @ptrCast(&a.b), a.len);
    const e = if (rc != 0) __zy_zysock_errno() else 0;
    __zy_gil_end_blocking();
    if (rc == 0) return;
    const in_progress = if (comptime __zy_is_windows) (e == 11) else (e == @intFromEnum(std.posix.E.INPROGRESS));
    if (!in_progress or timeout == 0) return __zy_zysock_raise_code(e);
    if (!try __zy__zysocket_wait_try(fd, 1, timeout)) return __zy_raise(__ZY_TIMEOUT_ERROR, "timed out");
    const so = try __zy__zysocket_getsockopt_try(fd, __zy_sockc("SOL", "SOCKET", 1).small(), __zy_sockc("SO", "ERROR", 4).small(), 0);
    const code0: i32 = @intCast(so.asI64());
    const code: i32 = if (comptime __zy_is_windows) __ZyWs.posixOf(code0) else code0;
    if (code != 0) return __zy_zysock_raise_code(code);
}
fn __zy__zysocket_connect(fd: i64, family: i64, addr: anytype, timeout: f64) void {
    __zy__zysocket_connect_try(fd, family, addr, timeout) catch __zy_unhandled();
}
fn __zy__zysocket_bind_try(fd: i64, family: i64, addr: anytype) __zy_RErr!void {
    const cfd: c_int = @intCast(fd);
    if (family == __zy_af_inet) {
        const pr = try __zy_sock_pair(ZyAny.from(addr));
        if (__ZyFu.bind(cfd, pr[0], pr[1] orelse 0)) return;
    }
    const a = try __zy_zysock_addr_in(family, addr);
    if (__zy_c_bind(cfd, @ptrCast(&a.b), a.len) != 0) return __zy_zysock_raise();
}
fn __zy__zysocket_bind(fd: i64, family: i64, addr: anytype) void {
    __zy__zysocket_bind_try(fd, family, addr) catch __zy_unhandled();
}
fn __zy__zysocket_listen_try(fd: i64, backlog: i64) __zy_RErr!void {
    const cfd: c_int = @intCast(fd);
    if (__ZyFu.listen(cfd)) return;
    if (__zy_c_listen(cfd, @intCast(@max(backlog, 0))) != 0) return __zy_zysock_raise();
    if (comptime __ZyRd.enabled) if (__ZyRd.wanted()) __ZyRd.listen(cfd);
}
fn __zy__zysocket_listen(fd: i64, backlog: i64) void {
    __zy__zysocket_listen_try(fd, backlog) catch __zy_unhandled();
}
/// `_accept()`: `(descriptor, address)` of a new connection.
fn __zy__zysocket_accept_try(fd: i64) __zy_RErr!ZyAny {
    const cfd: c_int = @intCast(fd);
    var xs = ZyList(ZyAny).init();
    xs.is_tuple = true;
    const local = blk: {
        var l = ZyList(ZyAny).init();
        l.is_tuple = true;
        l.append(ZyAny.from(@as([]const u8, "127.0.0.1")));
        l.append(ZyAny.from(ZyInt.fromI64(0)));
        break :blk ZyAny{ .tuple = __zy_box_handle(l) };
    };
    if (__ZyFu.accept(cfd)) |t| {
        xs.append(ZyAny.from(ZyInt.fromI64(t)));
        xs.append(local);
        return .{ .tuple = __zy_box_handle(xs) };
    }
    if (comptime __ZyRd.enabled) if (__ZyRd.accept(cfd)) |r| if (r.direct) {
        xs.append(ZyAny.from(ZyInt.fromI64(r.fd)));
        // (The client's TCP address, as TCP gives it.)
        xs.append(__zy_loopback_addr(r.peer_port));
        return .{ .tuple = __zy_box_handle(xs) };
    };
    var a = __ZySockA{};
    var len: u32 = a.b.len;
    __zy_gil_begin_blocking();
    const nfd = __zy_c_accept(cfd, @ptrCast(&a.b), &len);
    const en = if (nfd < 0) __zy_zysock_errno() else 0;
    __zy_gil_end_blocking();
    if (nfd < 0) return __zy_zysock_raise_code(en);
    a.len = len;
    xs.append(ZyAny.from(ZyInt.fromI64(nfd)));
    xs.append(__zy_zysock_addr_out(&a));
    return .{ .tuple = __zy_box_handle(xs) };
}
fn __zy__zysocket_accept(fd: i64) ZyAny {
    return __zy__zysocket_accept_try(fd) catch __zy_unhandled();
}
/// `send(data, flags)`: how many bytes went.
fn __zy__zysocket_send_try(fd: i64, data: anytype, flags: i64) __zy_RErr!ZyInt {
    return __zy_sock_send_all(.{ .fd = @intCast(fd) }, data, flags, false);
}
fn __zy__zysocket_send(fd: i64, data: anytype, flags: i64) ZyInt {
    return __zy__zysocket_send_try(fd, data, flags) catch __zy_unhandled();
}
fn __zy__zysocket_sendto_try(fd: i64, data: anytype, flags: i64, family: i64, addr: anytype) __zy_RErr!ZyInt {
    const bs = __zy_bytes_of(data);
    const a = try __zy_zysock_addr_in(family, addr);
    if (comptime __zy_is_wasm) return __zy_zysock_raise_code(38);
    __zy_gil_begin_blocking();
    const n: isize = if (comptime __zy_is_windows)
        __ZyWs.sendto(__ZyWs.h(@intCast(fd)), bs.ptr, @intCast(@min(bs.len, 1 << 30)), @intCast(flags), @ptrCast(&a.b), @intCast(a.len))
    else
        std.c.sendto(@intCast(fd), bs.ptr, bs.len, @intCast(flags), @ptrCast(&a.b), a.len);
    const en = if (n < 0) __zy_zysock_errno() else 0;
    __zy_gil_end_blocking();
    if (n < 0) return __zy_zysock_raise_code(en);
    return ZyInt.fromI64(@intCast(n));
}
fn __zy__zysocket_sendto(fd: i64, data: anytype, flags: i64, family: i64, addr: anytype) ZyInt {
    return __zy__zysocket_sendto_try(fd, data, flags, family, addr) catch __zy_unhandled();
}
/// `recv(bufsize, flags)`: the bytes that came (empty at the end).
fn __zy__zysocket_recv_try(fd: i64, n: i64, flags: i64) __zy_RErr!ZyBytes {
    if (n < 0) return __zy_raise(__ZY_VALUE_ERROR, "negative buffersize in recv");
    if (n == 0) return .{ .data = "" };
    const s = __ZySocket{ .fd = @intCast(fd) };
    if (__ZyFu.get(s.fd) != null) return .{ .data = try __zy_sock_recv_flags(s, n, flags) };
    if (comptime __ZyRd.enabled) if (__ZyRd.get(s.fd) != null) return .{ .data = try __zy_sock_recv_flags(s, n, flags) };
    const buf = __zy_str_alloc().alloc(u8, @intCast(n)) catch @panic("MemoryError");
    __zy_gil_begin_blocking();
    const got = __zy_c_recv(s.fd, buf.ptr, buf.len, @intCast(flags));
    const en = if (got < 0) __zy_zysock_errno() else 0;
    __zy_gil_end_blocking();
    if (got < 0) return __zy_zysock_raise_code(en);
    return .{ .data = buf[0..@intCast(got)] };
}
fn __zy__zysocket_recv(fd: i64, n: i64, flags: i64) ZyBytes {
    return __zy__zysocket_recv_try(fd, n, flags) catch __zy_unhandled();
}
/// `recvfrom(bufsize, flags)`: `(bytes, address)`.
fn __zy__zysocket_recvfrom_try(fd: i64, n: i64, flags: i64) __zy_RErr!ZyAny {
    if (n < 0) return __zy_raise(__ZY_VALUE_ERROR, "negative buffersize in recvfrom");
    if (comptime __zy_is_wasm) return __zy_zysock_raise_code(38);
    const buf = __zy_str_alloc().alloc(u8, @intCast(@max(n, 1))) catch @panic("MemoryError");
    var a = __ZySockA{};
    var got: isize = 0;
    __zy_gil_begin_blocking();
    if (comptime __zy_is_windows) {
        var len: c_int = a.b.len;
        got = __ZyWs.recvfrom(__ZyWs.h(@intCast(fd)), buf.ptr, @intCast(@min(n, 1 << 30)), @intCast(flags), @ptrCast(&a.b), &len);
        a.len = @intCast(@max(len, 0));
    } else {
        var len: std.c.socklen_t = a.b.len;
        got = std.c.recvfrom(@intCast(fd), buf.ptr, @intCast(n), @intCast(flags), @ptrCast(&a.b), &len);
        a.len = len;
    }
    const en = if (got < 0) __zy_zysock_errno() else 0;
    __zy_gil_end_blocking();
    if (got < 0) return __zy_zysock_raise_code(en);
    var xs = ZyList(ZyAny).init();
    xs.is_tuple = true;
    xs.append(ZyAny.from(ZyBytes{ .data = buf[0..@intCast(got)] }));
    xs.append(if (a.len == 0) ZyAny.fromNone() else __zy_zysock_addr_out(&a));
    return .{ .tuple = __zy_box_handle(xs) };
}
fn __zy__zysocket_recvfrom(fd: i64, n: i64, flags: i64) ZyAny {
    return __zy__zysocket_recvfrom_try(fd, n, flags) catch __zy_unhandled();
}
fn __zy__zysocket_shutdown_try(fd: i64, how: i64) __zy_RErr!void {
    if (__ZyFu.get(@intCast(fd)) != null) return;
    if (comptime __ZyRd.enabled) if (__ZyRd.shutdown(@intCast(fd), how)) return;
    if (comptime __zy_is_wasm) return __zy_zysock_raise_code(38);
    const r = if (comptime __zy_is_windows) __ZyWs.shutdown(__ZyWs.h(@intCast(fd)), @intCast(how)) else std.c.shutdown(@intCast(fd), @intCast(how));
    if (r != 0) return __zy_zysock_raise();
}
fn __zy__zysocket_shutdown(fd: i64, how: i64) void {
    __zy__zysocket_shutdown_try(fd, how) catch __zy_unhandled();
}
/// `("127.0.0.1", port)`.
fn __zy_loopback_addr(port: u16) ZyAny {
    var l = ZyList(ZyAny).init();
    l.is_tuple = true;
    l.append(ZyAny.from(@as([]const u8, "127.0.0.1")));
    l.append(ZyAny.from(ZyInt.fromI64(port)));
    return ZyAny{ .tuple = __zy_box_handle(l) };
}
/// `getsockname()` (`peer` false) / `getpeername()` (true).
fn __zy__zysocket_name_try(fd: i64, peer_: i64) __zy_RErr!ZyAny {
    const peer = peer_ != 0;
    // (A Direct Route connection has the TCP addresses it stands for.)
    if (comptime __ZyRd.enabled) if (__ZyRd.get(@intCast(fd))) |cn| return __zy_loopback_addr(if (peer) cn.peer_port else cn.local_port);
    if (__ZyFu.get(@intCast(fd)) != null) return __zy_zysock_addr_out(&(try __zy_zysock_addr_in(__zy_af_inet, ZyAny.from(.{ @as([]const u8, "127.0.0.1"), ZyInt.fromI64(0) }))));
    if (comptime __zy_is_wasm) return __zy_zysock_raise_code(38);
    var a = __ZySockA{};
    if (comptime __zy_is_windows) {
        var len: c_int = a.b.len;
        const r = if (peer) __ZyWs.getpeername(__ZyWs.h(@intCast(fd)), @ptrCast(&a.b), &len) else __ZyWs.getsockname(__ZyWs.h(@intCast(fd)), @ptrCast(&a.b), &len);
        if (r != 0) return __zy_zysock_raise();
        a.len = @intCast(len);
    } else {
        var len: std.c.socklen_t = a.b.len;
        const r = if (peer) std.c.getpeername(@intCast(fd), @ptrCast(&a.b), &len) else std.c.getsockname(@intCast(fd), @ptrCast(&a.b), &len);
        if (r != 0) return __zy_zysock_raise();
        a.len = len;
    }
    return __zy_zysock_addr_out(&a);
}
fn __zy__zysocket_name(fd: i64, peer: i64) ZyAny {
    return __zy__zysocket_name_try(fd, peer) catch __zy_unhandled();
}
/// `setsockopt(level, option, value)`: an int, or the bytes of a buffer.
fn __zy__zysocket_setsockopt_try(fd: i64, level: i64, opt: i64, value: anytype) __zy_RErr!void {
    if (__ZyFu.get(@intCast(fd)) != null) return;
    if (comptime __ZyRd.enabled) if (__ZyRd.get(@intCast(fd)) != null) return;
    if (comptime __zy_is_wasm) return __zy_zysock_raise_code(38);
    const v = ZyAny.from(value).unview();
    var iv: c_int = 0;
    const bs: []const u8 = if (v == .int or v == .boolean) blk: {
        iv = @intCast(v.asI64());
        break :blk std.mem.asBytes(&iv);
    } else __zy_bytes_of(v);
    const r = if (comptime __zy_is_windows)
        __ZyWs.setsockopt(__ZyWs.h(@intCast(fd)), @intCast(level), @intCast(opt), bs.ptr, @intCast(bs.len))
    else
        std.c.setsockopt(@intCast(fd), @intCast(level), @intCast(opt), bs.ptr, @intCast(bs.len));
    if (r != 0) return __zy_zysock_raise();
}
fn __zy__zysocket_setsockopt(fd: i64, level: i64, opt: i64, value: anytype) void {
    __zy__zysocket_setsockopt_try(fd, level, opt, value) catch __zy_unhandled();
}
/// `getsockopt(level, option[, buflen])`: an int without `buflen`, the
/// bytes with it.
fn __zy__zysocket_getsockopt_try(fd: i64, level: i64, opt: i64, buflen: i64) __zy_RErr!ZyAny {
    if (comptime __zy_is_wasm) return __zy_zysock_raise_code(38);
    if (buflen < 0 or buflen > 1024) return __zy_raise(__ZY_OS_ERROR, "getsockopt buflen out of range");
    var iv: c_int = 0;
    const buf: []u8 = if (buflen == 0) std.mem.asBytes(&iv) else __zy_str_alloc().alloc(u8, @intCast(buflen)) catch @panic("MemoryError");
    var got: usize = buf.len;
    if (comptime __zy_is_windows) {
        var len: c_int = @intCast(buf.len);
        if (__ZyWs.getsockopt(__ZyWs.h(@intCast(fd)), @intCast(level), @intCast(opt), @ptrCast(buf.ptr), &len) != 0) return __zy_zysock_raise();
        got = @intCast(len);
    } else {
        var len: std.c.socklen_t = @intCast(buf.len);
        if (std.c.getsockopt(@intCast(fd), @intCast(level), @intCast(opt), @ptrCast(buf.ptr), &len) != 0) return __zy_zysock_raise();
        got = len;
    }
    if (buflen == 0) return ZyAny.from(ZyInt.fromI64(iv));
    return ZyAny.from(ZyBytes{ .data = buf[0..got] });
}
fn __zy__zysocket_getsockopt(fd: i64, level: i64, opt: i64, buflen: i64) ZyAny {
    return __zy__zysocket_getsockopt_try(fd, level, opt, buflen) catch __zy_unhandled();
}
/// `socketpair(family, type, proto)`: two connected descriptors. Without
/// AF_UNIX (Windows) a TCP connection on the loopback, as CPython's.
fn __zy__zysocket_socketpair_try(family: i64, kind: i64, proto: i64) __zy_RErr!ZyAny {
    var fds: [2]c_int = .{ -1, -1 };
    if (comptime __zy_is_wasm) return __zy_zysock_raise_code(38);
    if (comptime __zy_is_windows) {
        const l = (try __zy__zysocket_socket_try(__zy_af_inet, kind, proto)).small();
        defer __zy__zysocket_close(l);
        try __zy__zysocket_bind_try(l, __zy_af_inet, ZyAny.from(.{ @as([]const u8, "127.0.0.1"), ZyInt.fromI64(0) }));
        try __zy__zysocket_listen_try(l, 1);
        const at = try __zy__zysocket_name_try(l, 0);
        const c = (try __zy__zysocket_socket_try(__zy_af_inet, kind, proto)).small();
        try __zy__zysocket_connect_try(c, __zy_af_inet, at, -1);
        const acc = try __zy__zysocket_accept_try(l);
        fds = .{ @intCast(c), @intCast(acc.iterSlice()[0].asI64()) };
    } else {
        var sv: [2]std.c.fd_t = undefined;
        if (std.c.socketpair(@intCast(family), @intCast(kind), @intCast(proto), &sv) != 0) return __zy_zysock_raise();
        fds = .{ sv[0], sv[1] };
    }
    var xs = ZyList(ZyAny).init();
    xs.is_tuple = true;
    xs.append(ZyAny.from(ZyInt.fromI64(fds[0])));
    xs.append(ZyAny.from(ZyInt.fromI64(fds[1])));
    return .{ .tuple = __zy_box_handle(xs) };
}
fn __zy__zysocket_socketpair(family: i64, kind: i64, proto: i64) ZyAny {
    return __zy__zysocket_socketpair_try(family, kind, proto) catch __zy_unhandled();
}
/// `getaddrinfo(host, port, family, type, proto, flags)`: the list of
/// `(family, type, proto, canonname, sockaddr)`, or the resolver's error
/// code (a negative int) for `gaierror`.
fn __zy__zysocket_getaddrinfo_try(host: anytype, port: anytype, family: i64, kind: i64, proto: i64, flags: i64) __zy_RErr!ZyAny {
    const hv = ZyAny.from(host).unview();
    const pv = ZyAny.from(port).unview();
    const hz: ?[:0]const u8 = if (hv == .none) null else (__zy_str_alloc().dupeZ(u8, if (hv == .str) hv.str else __zy_bytes_of(hv)) catch @panic("MemoryError"));
    const pz: ?[:0]const u8 = if (pv == .none) null else if (pv == .int) (std.fmt.allocPrintSentinel(__zy_str_alloc(), "{d}", .{pv.asI64()}, 0) catch @panic("MemoryError")) else (__zy_str_alloc().dupeZ(u8, if (pv == .str) pv.str else __zy_bytes_of(pv)) catch @panic("MemoryError"));
    var out = ZyList(ZyAny).init();
    if (comptime __zy_is_windows or __zy_is_wasm) {
        // Without the system's resolver: numeric hosts and `localhost`.
        const fam: i64 = if (family == 0) __zy_af_inet else family;
        var a = ZyList(ZyAny).init();
        a.is_tuple = true;
        const h: []const u8 = if (hz) |z| (if (std.mem.eql(u8, z, "localhost")) (if (fam == __zy_af_inet) "127.0.0.1" else "::1") else z) else (if (fam == __zy_af_inet) "127.0.0.1" else "::1");
        var probe: [16]u8 = undefined;
        if (!__zy_zysock_pton(fam, h, &probe)) return ZyAny.from(ZyInt.fromI64(-2));
        a.append(ZyAny.from(h));
        a.append(ZyAny.from(ZyInt.fromI64(if (pz) |z| (std.fmt.parseInt(i64, z, 10) catch 0) else 0)));
        if (fam != __zy_af_inet) {
            a.append(ZyAny.from(ZyInt.fromI64(0)));
            a.append(ZyAny.from(ZyInt.fromI64(0)));
        }
        const sock_stream: i64 = 1;
        var t = ZyList(ZyAny).init();
        t.is_tuple = true;
        t.append(ZyAny.from(ZyInt.fromI64(fam)));
        t.append(ZyAny.from(ZyInt.fromI64(if (kind == 0) sock_stream else kind)));
        t.append(ZyAny.from(ZyInt.fromI64(if (proto == 0) 6 else proto)));
        t.append(ZyAny.from(@as([]const u8, "")));
        t.append(ZyAny{ .tuple = __zy_box_handle(a) });
        out.append(ZyAny{ .tuple = __zy_box_handle(t) });
        return .{ .list = __zy_box_handle(out) };
    } else {
        var hints = std.mem.zeroes(std.c.addrinfo);
        hints.family = @intCast(family);
        hints.socktype = @intCast(kind);
        hints.protocol = @intCast(proto);
        hints.flags = @bitCast(@as(@typeInfo(@TypeOf(hints.flags)).@"struct".backing_integer.?, @intCast(flags)));
        var res: ?*std.c.addrinfo = null;
        const rc = std.c.getaddrinfo(if (hz) |z| z.ptr else null, if (pz) |z| z.ptr else null, &hints, &res);
        if (@intFromEnum(rc) != 0) return ZyAny.from(ZyInt.fromI64(@intFromEnum(rc)));
        defer if (res) |r| std.c.freeaddrinfo(r);
        var cur = res;
        while (cur) |ai| : (cur = ai.next) {
            var a = __ZySockA{};
            const sl: usize = @intCast(ai.addrlen);
            if (ai.addr) |sa| @memcpy(a.b[0..@min(sl, a.b.len)], @as([*]const u8, @ptrCast(sa))[0..@min(sl, a.b.len)]);
            a.len = @intCast(sl);
            var t = ZyList(ZyAny).init();
            t.is_tuple = true;
            t.append(ZyAny.from(ZyInt.fromI64(ai.family)));
            t.append(ZyAny.from(ZyInt.fromI64(ai.socktype)));
            t.append(ZyAny.from(ZyInt.fromI64(ai.protocol)));
            t.append(ZyAny.from(@as([]const u8, if (ai.canonname) |cn| (__zy_str_alloc().dupe(u8, std.mem.span(cn)) catch "") else "")));
            t.append(__zy_zysock_addr_out(&a));
            out.append(ZyAny{ .tuple = __zy_box_handle(t) });
        }
        return .{ .list = __zy_box_handle(out) };
    }
}
fn __zy__zysocket_getaddrinfo(host: anytype, port: anytype, family: i64, kind: i64, proto: i64, flags: i64) ZyAny {
    return __zy__zysocket_getaddrinfo_try(host, port, family, kind, proto, flags) catch __zy_unhandled();
}
/// The resolver's text for one of its error codes (`gai_strerror`).
fn __zy__zysocket_gai_strerror(code: i64) []const u8 {
    if (comptime __zy_is_windows or __zy_is_wasm) return "Name or service not known";
    return std.mem.span(std.c.gai_strerror(@enumFromInt(code)));
}
/// `gethostbyaddr(ip)`: `(name, aliases, addresses)`, or None when the
/// address has no name (`herror`).
fn __zy__zysocket_gethostbyaddr_try(ip: anytype) __zy_RErr!ZyAny {
    const text = __zy_bytes_of(ZyAny.from(ip));
    var raw: [16]u8 = undefined;
    const fam: i64 = if (__zy_zysock_pton(__zy_af_inet, text, &raw)) __zy_af_inet else if (__zy_zysock_pton(__zy_af_inet6(), text, &raw)) __zy_af_inet6() else blk: {
        try __zy_zysock_resolve(__zy_af_inet, text, &raw);
        break :blk __zy_af_inet;
    };
    if (comptime __zy_is_windows or __zy_is_wasm) return ZyAny.fromNone();
    const he = __zy_c_gethostbyaddr(@ptrCast(&raw), if (fam == __zy_af_inet) 4 else 16, @intCast(fam)) orelse return ZyAny.fromNone();
    var aliases = ZyList(ZyAny).init();
    if (he.h_aliases) |al| {
        var i: usize = 0;
        while (al[i]) |x| : (i += 1) aliases.append(ZyAny.from(@as([]const u8, __zy_str_alloc().dupe(u8, std.mem.span(x)) catch "")));
    }
    var addrs = ZyList(ZyAny).init();
    if (he.h_addr_list) |al| {
        var i: usize = 0;
        while (al[i]) |x| : (i += 1) addrs.append(ZyAny.from(__zy_zysock_ntop(he.h_addrtype, x[0..@intCast(he.h_length)])));
    }
    var t = ZyList(ZyAny).init();
    t.is_tuple = true;
    t.append(ZyAny.from(@as([]const u8, __zy_str_alloc().dupe(u8, std.mem.span(he.h_name orelse "")) catch "")));
    t.append(ZyAny{ .list = __zy_box_handle(aliases) });
    t.append(ZyAny{ .list = __zy_box_handle(addrs) });
    return .{ .tuple = __zy_box_handle(t) };
}
fn __zy__zysocket_gethostbyaddr(ip: anytype) ZyAny {
    return __zy__zysocket_gethostbyaddr_try(ip) catch __zy_unhandled();
}
/// `inet_pton(family, text)`: the packed bytes, or None when the text is
/// not an address of that family.
fn __zy__zysocket_inet_pton(family: i64, text: anytype) ZyAny {
    var raw: [16]u8 = undefined;
    if (!__zy_zysock_pton(family, __zy_bytes_of(ZyAny.from(text)), &raw)) return ZyAny.fromNone();
    const n: usize = if (family == __zy_af_inet) 4 else 16;
    return ZyAny.from(ZyBytes{ .data = __zy_str_alloc().dupe(u8, raw[0..n]) catch "" });
}
/// `inet_ntop(family, packed)`: the address as text.
fn __zy__zysocket_inet_ntop(family: i64, packed_: anytype) []const u8 {
    return __zy_zysock_ntop(family, __zy_bytes_of(ZyAny.from(packed_)));
}
fn __zy__zysocket_gethostname() []const u8 {
    return __zy_socket_gethostname();
}
