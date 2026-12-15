// ---- Ruta Directa: sockets locales entre programas Zython (rt_directo.zig) ----
//
// Se pega en el programa generado cuando usa `socket` (ver codegen/mod.zig).
// Investigación y mediciones: docs/INVESTIGACION_BYPASS.md.
//
// Cuando los dos extremos de una conexión TCP a la propia máquina son
// programas Zython del mismo usuario, los datos no pasan por la pila TCP del
// kernel sino por dos anillos en memoria compartida (uno por sentido): ×38 en
// latencia y ×8–50 en rendimiento con mensajes pequeños, medido. El programa
// no cambia: `connect`, `accept`, `send`, `recv` y `close` se comportan igual.
//
// Cómo se encuentran sin tocar el protocolo (un extremo que no sea Zython no
// ve nada distinto):
//   - un servidor Zython que escucha en el puerto P publica además un socket
//     Unix de encuentro en `<dir>/pP.sock`, con `<dir>` un directorio del
//     usuario con permisos 0700 (`/tmp/zython-rd-<uid>`);
//   - un cliente Zython que conecta a 127.0.0.1:P (o localhost) prueba
//     primero ese socket; si no existe, o el directorio no es seguro, usa TCP;
//   - si conecta, crea un archivo con los dos anillos (permisos 0600), le pasa
//     el nombre al servidor y ya puede escribir en ellos; el servidor lo mapea
//     en su `accept` y lo borra (el cliente no espera respuesta: como en TCP,
//     donde el kernel completa la conexión antes del `accept`, un `connect`
//     seguido de un `send` antes del `accept` en el mismo hilo no se cuelga).
// La conexión Unix sigue abierta como canal de vida: si el otro proceso muere,
// quien espera lo ve (el socket se cierra) y `recv` devuelve "".
//
// El descriptor del programa no cambia de número: la conexión Unix se copia
// (`dup2`) sobre el descriptor del socket TCP, y una tabla por descriptor dice
// que ese número va por la Ruta Directa.
//
// Linux y macOS. En Windows todo sigue por TCP (su espera sobre una dirección
// no cruza procesos): pendiente.

const __ZyRd = struct {
    const enabled = !__zy_is_wasm and (@import("builtin").os.tag == .linux or @import("builtin").os.tag == .macos);
    const CAP: usize = 1 << 20; // bytes por sentido, potencia de 2
    const SPIN: u32 = 4000; // vueltas antes de dormir

    const Ring = extern struct {
        head: std.atomic.Value(u64) align(64) = .init(0), // bytes escritos
        head_sleep: std.atomic.Value(u32) = .init(0),
        closed: std.atomic.Value(u32) = .init(0), // el escritor cerró
        tail: std.atomic.Value(u64) align(64) = .init(0), // bytes leídos
        tail_sleep: std.atomic.Value(u32) = .init(0),
        data: [CAP]u8 align(64) = undefined,
    };
    const Shared = extern struct { a: Ring, b: Ring }; // a: cliente→servidor

    const Conn = struct {
        map: *Shared,
        out: *Ring,
        in: *Ring,
        ctl: c_int, // la conexión Unix: canal de vida
        /// Se escribió a un extremo ya cerrado: lo siguiente es un reinicio.
        reset: bool = false,
        /// El archivo de los anillos, del lado del cliente: lo borra el
        /// servidor al mapearlo, o el cliente al cerrar si nunca llegó a eso.
        ring_path: ?[:0]u8 = null,
        /// The TCP addresses the connection has (127.0.0.1 both): this end's
        /// port and the other's, for `getsockname`/`getpeername`/`accept`.
        local_port: u16 = 0,
        peer_port: u16 = 0,
        /// The client's own TCP socket, bound to its port: it keeps the port
        /// its while the connection lives.
        port_fd: c_int = -1,
    };

    // ── libc ───────────────────────────────────────────────────────────
    const c = struct {
        const socket = @extern(*const fn (c_int, c_int, c_int) callconv(.c) c_int, .{ .name = "socket" });
        const bind = @extern(*const fn (c_int, *const anyopaque, u32) callconv(.c) c_int, .{ .name = "bind" });
        const listen = @extern(*const fn (c_int, c_int) callconv(.c) c_int, .{ .name = "listen" });
        const accept = @extern(*const fn (c_int, ?*anyopaque, ?*u32) callconv(.c) c_int, .{ .name = "accept" });
        const connect = @extern(*const fn (c_int, *const anyopaque, u32) callconv(.c) c_int, .{ .name = "connect" });
        const getsockname = @extern(*const fn (c_int, *anyopaque, *u32) callconv(.c) c_int, .{ .name = "getsockname" });
        const read = @extern(*const fn (c_int, [*]u8, usize) callconv(.c) isize, .{ .name = "read" });
        const write = @extern(*const fn (c_int, [*]const u8, usize) callconv(.c) isize, .{ .name = "write" });
        const close = @extern(*const fn (c_int) callconv(.c) c_int, .{ .name = "close" });
        const dup2 = @extern(*const fn (c_int, c_int) callconv(.c) c_int, .{ .name = "dup2" });
        const unlink = @extern(*const fn ([*:0]const u8) callconv(.c) c_int, .{ .name = "unlink" });
        const mkdir = @extern(*const fn ([*:0]const u8, c_uint) callconv(.c) c_int, .{ .name = "mkdir" });
        const open = @extern(*const fn ([*:0]const u8, c_int, ...) callconv(.c) c_int, .{ .name = "open" });
        const ftruncate = @extern(*const fn (c_int, i64) callconv(.c) c_int, .{ .name = "ftruncate" });
        const getuid = @extern(*const fn () callconv(.c) u32, .{ .name = "getuid" });
        const getpid = @extern(*const fn () callconv(.c) c_int, .{ .name = "getpid" });
        const poll = @extern(*const fn ([*]PollFd, c_ulong, c_int) callconv(.c) c_int, .{ .name = "poll" });
        const recv = @extern(*const fn (c_int, [*]u8, usize, c_int) callconv(.c) isize, .{ .name = "recv" });
        const dup = @extern(*const fn (c_int) callconv(.c) c_int, .{ .name = "dup" });
    };
    const PollFd = extern struct { fd: c_int, events: i16, revents: i16 };
    const POLLIN: i16 = 1;
    const POLLOUT: i16 = 4;
    const POLLHUP: i16 = 0x10;
    const AF_UNIX: c_int = 1;
    const SOCK_STREAM: c_int = 1;
    const is_mac = @import("builtin").os.tag == .macos;
    const O_RDWR: c_int = 2;
    const O_RDONLY: c_int = 0;
    const O_DIRECTORY: c_int = if (is_mac) 0x100000 else 0o200000;
    const O_NOFOLLOW: c_int = if (is_mac) 0x100 else 0o400000;
    const O_CREAT: c_int = if (is_mac) 0x200 else 0o100;
    const O_EXCL: c_int = if (is_mac) 0x800 else 0o200;
    const MSG_PEEK: c_int = 2;
    const MSG_DONTWAIT: c_int = if (is_mac) 0x80 else 0x40;

    /// `struct sockaddr_un` (Linux: 110 bytes de ruta; macOS: 104 con longitud).
    const SockUn = if (is_mac) extern struct { len: u8 = 0, family: u8 = 1, path: [104]u8 = @splat(0) } else extern struct { family: u16 = 1, path: [108]u8 = @splat(0) };

    /// `ZY_RUTA_DIRECTA=0` la apaga (para comparar con TCP).
    var want_checked = false;
    var want = true;
    fn wanted() bool {
        if (!enabled) return false;
        if (!want_checked) {
            want_checked = true;
            if (std.c.getenv("ZY_RUTA_DIRECTA")) |v| want = !std.mem.eql(u8, std.mem.span(v), "0");
        }
        return want;
    }

    // Descriptor → conexión directa / descriptor del encuentro.
    var conns: std.AutoHashMapUnmanaged(c_int, *Conn) = .empty;
    var rendezvous: std.AutoHashMapUnmanaged(c_int, struct { fd: c_int, path: [:0]const u8, port: u16 }) = .empty;
    var counter: u32 = 0;
    const A = std.heap.c_allocator;

    // ── el directorio del usuario ──────────────────────────────────────
    fn dir(buf: []u8) ?[:0]const u8 {
        const uid = c.getuid();
        const d = std.fmt.bufPrintZ(buf, "/tmp/zython-rd-{d}", .{uid}) catch return null;
        _ = c.mkdir(d.ptr, 0o700);
        // Solo si es un directorio nuestro que nadie más puede leer. Se abre
        // sin seguir enlaces y se mira el descriptor: nadie puede cambiarlo
        // por un enlace entre la comprobación y el uso.
        const fd = c.open(d.ptr, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
        if (fd < 0) return null;
        defer _ = c.close(fd);
        var st_uid: u32 = 0;
        var st_mode: u32 = 0;
        if (is_mac) {
            var st: std.c.Stat = undefined;
            if (std.c.fstat(fd, &st) != 0) return null;
            st_uid = st.uid;
            st_mode = st.mode;
        } else {
            // statx sobre el propio descriptor (AT_EMPTY_PATH), datos básicos.
            var sx: std.os.linux.Statx = undefined;
            if (std.os.linux.statx(fd, "", 0x1000, @bitCast(@as(u32, 0x7ff)), &sx) != 0) return null;
            st_uid = sx.uid;
            st_mode = sx.mode;
        }
        if (st_uid != uid) return null;
        if (st_mode & 0o077 != 0) return null;
        if (st_mode & 0o170000 != 0o040000) return null;
        return d;
    }

    fn unAddr(path: []const u8) ?SockUn {
        var a = SockUn{};
        if (path.len >= a.path.len) return null;
        @memcpy(a.path[0..path.len], path);
        if (is_mac) a.len = @intCast(@sizeOf(SockUn));
        return a;
    }

    // ── espera y aviso sobre una palabra compartida entre procesos ──────
    fn futexWaitNs(p: *std.atomic.Value(u64), old: u64, ns: u64) void {
        const lo: *const u32 = @ptrCast(&p.raw);
        const cap_ns: u64 = @max(1, @min(ns, 20_000_000));
        if (is_mac) {
            // UL_COMPARE_AND_WAIT_SHARED, con límite de 20 ms.
            _ = __zy_rd_ulock_wait(3, @constCast(lo), @as(u32, @truncate(old)), @intCast(@max(1, cap_ns / 1000)));
        } else {
            var ts = std.os.linux.timespec{ .sec = 0, .nsec = @intCast(cap_ns) };
            _ = std.os.linux.futex_4arg(lo, .{ .cmd = .WAIT, .private = false }, @truncate(old), &ts);
        }
    }
    fn futexWait(p: *std.atomic.Value(u64), old: u64) void {
        futexWaitNs(p, old, 20_000_000);
    }
    fn futexWake(p: *std.atomic.Value(u64)) void {
        const lo: *const u32 = @ptrCast(&p.raw);
        if (is_mac) {
            _ = __zy_rd_ulock_wake(3, @constCast(lo), 0);
        } else {
            _ = std.os.linux.futex_3arg(lo, .{ .cmd = .WAKE, .private = false }, 1);
        }
    }

    /// Espera a que `v` cambie de `old`. Gira primero (sin llamadas al
    /// sistema: lo normal en una conversación viva) y después duerme a tramos
    /// cortos, mirando entre tramo y tramo si el otro proceso sigue ahí.
    fn waitChange(v: *std.atomic.Value(u64), old: u64, sleeper: *std.atomic.Value(u32), closed: *std.atomic.Value(u32), ctl: c_int) bool {
        var spins: u32 = 0;
        while (true) {
            if (v.load(.acquire) != old) return true;
            if (closed.load(.acquire) != 0) return v.load(.acquire) != old;
            if (spins < SPIN) {
                spins += 1;
                std.atomic.spinLoopHint();
                continue;
            }
            // Un hilo con el GIL no puede dormir con él.
            __zy_gil_begin_blocking();
            sleeper.store(1, .seq_cst);
            if (v.load(.seq_cst) == old and closed.load(.seq_cst) == 0) futexWait(v, old);
            sleeper.store(0, .seq_cst);
            __zy_gil_end_blocking();
            if (v.load(.acquire) != old) return true;
            if (!alive(ctl)) return v.load(.acquire) != old;
            spins = 0;
        }
    }
    fn publish(v: *std.atomic.Value(u64), x: u64, sleeper: *std.atomic.Value(u32)) void {
        v.store(x, .release);
        if (sleeper.load(.seq_cst) != 0) futexWake(v);
    }
    /// ¿Sigue vivo el otro extremo? (el canal Unix no se ha cerrado).
    fn alive(ctl: c_int) bool {
        var b: [1]u8 = undefined;
        const r = c.recv(ctl, &b, 1, MSG_PEEK | MSG_DONTWAIT);
        if (r == 0) return false; // el otro cerró (o murió)
        if (r > 0) return true;
        // Nada que leer: vive. Otro error (el servidor cerró su encuentro
        // sin aceptar la conexión): no.
        const e = std.posix.errno(r);
        return e == .AGAIN or e == .INTR;
    }

    // ── conexión: mapear los anillos ───────────────────────────────────
    fn mapFile(path: [:0]const u8, create: bool) ?*Shared {
        const flags = O_RDWR | (if (create) O_CREAT | O_EXCL else 0);
        const fd = c.open(path.ptr, flags, @as(c_uint, 0o600));
        if (fd < 0) return null;
        defer _ = c.close(fd);
        if (create and c.ftruncate(fd, @sizeOf(Shared)) != 0) return null;
        const m = std.c.mmap(null, @sizeOf(Shared), .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        if (m == std.c.MAP_FAILED) return null;
        return @ptrCast(@alignCast(m));
    }

    fn register(fd: c_int, ctl: c_int, map: *Shared, client: bool) bool {
        const cn = A.create(Conn) catch return false;
        cn.* = .{ .map = map, .out = if (client) &map.a else &map.b, .in = if (client) &map.b else &map.a, .ctl = ctl };
        conns.put(A, fd, cn) catch return false;
        return true;
    }

    fn sendLine(fd: c_int, s: []const u8) bool {
        return c.write(fd, s.ptr, s.len) == @as(isize, @intCast(s.len));
    }
    fn readLine(fd: c_int, buf: []u8) ?[]const u8 {
        var n: usize = 0;
        while (n < buf.len) {
            const r = c.read(fd, buf[n..].ptr, 1);
            if (r <= 0) return null;
            if (buf[n] == '\n') return buf[0..n];
            n += 1;
        }
        return null;
    }

    // ── lado del cliente ───────────────────────────────────────────────
    /// Intenta la Ruta Directa hacia `port` en esta máquina. Si sale bien, el
    /// descriptor `fd` pasa a ser la conexión directa.
    fn connect(fd: c_int, host: []const u8, port: u16) bool {
        if (!enabled) return false;
        if (!(host.len == 0 or std.mem.eql(u8, host, "127.0.0.1") or std.mem.eql(u8, host, "localhost"))) return false;
        var dbuf: [128]u8 = undefined;
        const d = dir(&dbuf) orelse return false;
        var pbuf: [192]u8 = undefined;
        const sock_path = std.fmt.bufPrint(&pbuf, "{s}/p{d}.sock", .{ d, port }) catch return false;
        const addr = unAddr(sock_path) orelse return false;
        const u = c.socket(AF_UNIX, SOCK_STREAM, 0);
        if (u < 0) return false;
        if (c.connect(u, &addr, @sizeOf(SockUn)) != 0) {
            _ = c.close(u);
            return false;
        }
        // Los anillos, en un archivo nuevo que solo nosotros podemos abrir.
        counter += 1;
        var fbuf: [192]u8 = undefined;
        const fpath = std.fmt.bufPrintZ(&fbuf, "{s}/c{d}-{d}.ring", .{ d, c.getpid(), counter }) catch return giveUp(u, null, null);
        const map = mapFile(fpath, true) orelse return giveUp(u, fpath, null);
        map.* = .{ .a = .{}, .b = .{} };
        // El puerto de este extremo, como lo tendría en TCP: el socket TCP
        // se ata a uno de 127.0.0.1 (si el programa no lo ató ya) y se
        // guarda mientras viva la conexión, para que nadie más lo tome.
        const local_port = tcpPort(fd) orelse return giveUp(u, fpath, map);
        var lbuf: [256]u8 = undefined;
        const line = std.fmt.bufPrint(&lbuf, "ZYRD2 {s} {d}\n", .{ fpath, local_port }) catch return giveUp(u, fpath, map);
        if (!sendLine(u, line)) return giveUp(u, fpath, map);
        const owned = A.dupeZ(u8, fpath) catch return giveUp(u, fpath, map);
        const hold = c.dup(fd);
        // El número del socket TCP pasa a ser la conexión directa.
        if (hold < 0 or c.dup2(u, fd) < 0) {
            if (hold >= 0) _ = c.close(hold);
            A.free(owned);
            return giveUp(u, fpath, map);
        }
        _ = c.close(u);
        if (!register(fd, fd, map, true)) return false;
        const cn = conns.get(fd).?;
        cn.ring_path = owned;
        cn.local_port = local_port;
        cn.peer_port = port;
        cn.port_fd = hold;
        return true;
    }

    /// El puerto de 127.0.0.1 del socket TCP `fd`, atándolo a uno libre si
    /// no lo está.
    fn tcpPort(fd: c_int) ?u16 {
        var sa: [16]u8 align(4) = @splat(0);
        var len: u32 = sa.len;
        if (c.getsockname(fd, &sa, &len) != 0) return null;
        var port = std.mem.readInt(u16, sa[2..4], .big);
        if (port != 0) return port;
        // sockaddr_in de 127.0.0.1, puerto 0 (macOS: longitud delante).
        if (is_mac) {
            sa[0] = 16;
            sa[1] = 2;
        } else std.mem.writeInt(u16, sa[0..2], 2, .little);
        sa[4] = 127;
        sa[7] = 1;
        if (c.bind(fd, &sa, 16) != 0) return null;
        len = sa.len;
        if (c.getsockname(fd, &sa, &len) != 0) return null;
        port = std.mem.readInt(u16, sa[2..4], .big);
        return if (port == 0) null else port;
    }

    fn giveUp(u: c_int, path: ?[:0]const u8, map: ?*Shared) bool {
        if (path) |p| _ = c.unlink(p.ptr);
        if (map) |m| _ = std.c.munmap(@ptrCast(@alignCast(m)), @sizeOf(Shared));
        _ = c.close(u);
        return false;
    }

    // ── lado del servidor ──────────────────────────────────────────────
    /// Tras `listen` en el socket TCP `fd`: publica el encuentro de su puerto.
    fn listen(fd: c_int) void {
        if (!enabled) return;
        var sa: [128]u8 align(8) = undefined;
        var len: u32 = sa.len;
        if (c.getsockname(fd, &sa, &len) != 0) return;
        // sockaddr_in: familia (2 bytes), puerto (2, big endian), dirección (4).
        const port = std.mem.readInt(u16, sa[2..4], .big);
        const ip = std.mem.readInt(u32, sa[4..8], .big);
        // Solo si escucha en loopback o en todas: otro cliente local puede llegar.
        if (ip != 0 and ip != 0x7f000001) return;
        var dbuf: [128]u8 = undefined;
        const d = dir(&dbuf) orelse return;
        var pbuf: [192]u8 = undefined;
        const p = std.fmt.bufPrintZ(&pbuf, "{s}/p{d}.sock", .{ d, port }) catch return;
        const addr = unAddr(p) orelse return;
        _ = c.unlink(p.ptr);
        const u = c.socket(AF_UNIX, SOCK_STREAM, 0);
        if (u < 0) return;
        if (c.bind(u, &addr, @sizeOf(SockUn)) != 0 or c.listen(u, 64) != 0) {
            _ = c.close(u);
            return;
        }
        const owned = A.dupeZ(u8, p) catch {
            _ = c.close(u);
            return;
        };
        rendezvous.put(A, fd, .{ .fd = u, .path = owned, .port = port }) catch {};
    }

    /// `accept` en un socket que escucha: si tiene encuentro, espera en los
    /// dos (TCP y Ruta Directa). Devuelve el descriptor de la conexión y si es
    /// directa, o null si no hay encuentro (el llamador hace el `accept` TCP).
    fn accept(fd: c_int) ?struct { fd: c_int, direct: bool, peer_port: u16 = 0 } {
        if (!enabled) return null;
        const rv = rendezvous.get(fd) orelse return null;
        while (true) {
            var fds = [_]PollFd{ .{ .fd = fd, .events = POLLIN, .revents = 0 }, .{ .fd = rv.fd, .events = POLLIN, .revents = 0 } };
            __zy_gil_begin_blocking();
            const r = c.poll(&fds, 2, -1);
            __zy_gil_end_blocking();
            if (r < 0) return null;
            if (fds[1].revents & POLLIN != 0) {
                const u = c.accept(rv.fd, null, null);
                if (u < 0) continue;
                if (serverHandshake(u)) |hs| {
                    if (register(u, u, hs.map, false)) {
                        const cn = conns.get(u).?;
                        cn.local_port = rv.port;
                        cn.peer_port = hs.peer_port;
                        return .{ .fd = u, .direct = true, .peer_port = hs.peer_port };
                    }
                }
                _ = c.close(u);
                continue;
            }
            if (fds[0].revents & POLLIN != 0) return .{ .fd = -1, .direct = false };
            if ((fds[0].revents | fds[1].revents) & ~POLLIN != 0) return null;
        }
    }

    fn serverHandshake(u: c_int) ?struct { map: *Shared, peer_port: u16 } {
        var lbuf: [256]u8 = undefined;
        const line = readLine(u, &lbuf) orelse return null;
        if (!std.mem.startsWith(u8, line, "ZYRD2 ")) return null;
        // "ZYRD2 <archivo> <puerto del cliente>"
        const sp = std.mem.lastIndexOfScalar(u8, line, ' ') orelse return null;
        if (sp < 6) return null;
        const path = line[6..sp];
        const peer_port = std.fmt.parseInt(u16, line[sp + 1 ..], 10) catch return null;
        // Solo archivos de nuestro directorio.
        var dbuf: [128]u8 = undefined;
        const d = dir(&dbuf) orelse return null;
        if (!std.mem.startsWith(u8, path, d) or std.mem.indexOf(u8, path, "..") != null) return null;
        var pz: [256]u8 = undefined;
        const p = std.fmt.bufPrintZ(&pz, "{s}", .{path}) catch return null;
        const map = mapFile(p, false) orelse return null;
        _ = c.unlink(p.ptr);
        return .{ .map = map, .peer_port = peer_port };
    }

    fn closeListener(fd: c_int) void {
        if (rendezvous.fetchRemove(fd)) |kv| {
            _ = c.close(kv.value.fd);
            _ = c.unlink(kv.value.path.ptr);
        }
    }

    // ── datos ──────────────────────────────────────────────────────────
    fn get(fd: c_int) ?*Conn {
        if (!enabled) return null;
        return conns.get(fd);
    }

    fn rendezvousFd(fd: c_int) ?c_int {
        if (!enabled) return null;
        const rv = rendezvous.get(fd) orelse return null;
        return rv.fd;
    }

    fn ready(cn: *Conn, events: i16) i16 {
        var rev: i16 = 0;
        if (events & POLLIN != 0) {
            if (cn.in.head.load(.acquire) != cn.in.tail.load(.acquire) or cn.in.closed.load(.acquire) != 0 or cn.reset or !alive(cn.ctl)) rev |= POLLIN;
        }
        if (events & POLLOUT != 0) {
            const head = cn.out.head.load(.acquire);
            const tail = cn.out.tail.load(.acquire);
            if ((head - tail) < CAP or cn.in.closed.load(.acquire) != 0 or cn.reset or !alive(cn.ctl)) rev |= POLLOUT;
        }
        return rev;
    }

    fn waitReady(cn: *Conn, write: bool, timeout_ms: i64) bool {
        const ev: i16 = if (write) POLLOUT else POLLIN;
        if (ready(cn, ev) != 0) return true;
        if (timeout_ms == 0) return false;
        const deadline: i64 = if (timeout_ms < 0) std.math.maxInt(i64) else __zy_now_ns(true) +| timeout_ms *| 1_000_000;
        const v = if (write) &cn.out.tail else &cn.in.head;
        const sleeper = if (write) &cn.out.tail_sleep else &cn.in.head_sleep;
        while (true) {
            if (ready(cn, ev) != 0) return true;
            const now = __zy_now_ns(true);
            if (timeout_ms >= 0 and now >= deadline) return false;
            const old = v.load(.acquire);
            const rem_ns: u64 = if (timeout_ms < 0) 20_000_000 else @intCast(@max(1, @min(deadline - now, 20_000_000)));
            __zy_gil_begin_blocking();
            sleeper.store(1, .seq_cst);
            if (v.load(.seq_cst) == old and cn.in.closed.load(.seq_cst) == 0) futexWaitNs(v, old, rem_ns);
            sleeper.store(0, .seq_cst);
            __zy_gil_end_blocking();
        }
    }

    fn send(cn: *Conn, data: []const u8) bool {
        const r = cn.out;
        // El otro lado ya cerró. En TCP el primer envío "sale" (queda en el
        // búfer local), el otro extremo contesta con un reinicio y es la
        // lectura siguiente la que falla; si ya hubo reinicio, falla el envío.
        const peer = cn.in.closed.load(.acquire);
        if (cn.reset) return false;
        if (peer != 0) {
            cn.reset = true;
            return true;
        }
        var head = r.head.load(.monotonic);
        var tail_seen = r.tail.load(.acquire);
        var off: usize = 0;
        while (off < data.len) {
            var free = CAP - (head - tail_seen);
            if (free == 0) {
                publish(&r.head, head, &r.head_sleep);
                if (!waitChange(&r.tail, tail_seen, &r.tail_sleep, &cn.in.closed, cn.ctl)) return false;
                tail_seen = r.tail.load(.acquire);
                free = CAP - (head - tail_seen);
                if (free == 0) continue;
            }
            const pos: usize = @intCast(head & (CAP - 1));
            const k = @min(data.len - off, free, CAP - pos);
            @memcpy(r.data[pos..][0..k], data[off..][0..k]);
            off += k;
            head += k;
        }
        publish(&r.head, head, &r.head_sleep);
        return true;
    }

    /// Hasta `max` bytes; espera si no hay ninguno. "" si el otro cerró;
    /// null si la conexión se reinició (el otro cerró sin leerlo todo).
    fn recv(cn: *Conn, max: usize) ?[]const u8 {
        const r = cn.in;
        if (r.closed.load(.acquire) == 2 or cn.reset) return null;
        const tail = r.tail.load(.monotonic);
        var head = r.head.load(.acquire);
        if (head == tail) {
            if (!waitChange(&r.head, tail, &r.head_sleep, &r.closed, cn.ctl)) {
                return if (r.closed.load(.acquire) == 2) null else "";
            }
            head = r.head.load(.acquire);
        }
        const avail: usize = @intCast(head - tail);
        const n = @min(avail, max);
        const out = __zy_str_alloc().alloc(u8, n) catch @panic("MemoryError");
        var got: usize = 0;
        var t = tail;
        while (got < n) {
            const pos: usize = @intCast(t & (CAP - 1));
            const k = @min(n - got, CAP - pos);
            @memcpy(out[got..][0..k], r.data[pos..][0..k]);
            got += k;
            t += k;
        }
        publish(&r.tail, t, &r.tail_sleep);
        return out;
    }

    fn shutdown(fd: c_int, how: i64) bool {
        const cn = conns.get(fd) orelse return false;
        if (how == 1 or how == 2) {
            cn.out.closed.store(1, .seq_cst);
            futexWake(&cn.out.head);
        }
        return true;
    }

    fn close(fd: c_int) bool {
        const kv = conns.fetchRemove(fd) orelse return false;
        const cn = kv.value;
        // Como TCP: cerrar con datos sin leer es un reinicio de la conexión
        // (el otro lado ve ConnectionResetError), no un fin limpio.
        const unread = cn.in.head.load(.acquire) != cn.in.tail.load(.acquire);
        cn.out.closed.store(if (unread) 2 else 1, .seq_cst);
        futexWake(&cn.out.head);
        _ = c.close(cn.ctl);
        if (cn.ring_path) |p| {
            _ = c.unlink(p.ptr);
            A.free(p);
        }
        if (cn.port_fd >= 0) _ = c.close(cn.port_fd);
        _ = std.c.munmap(@ptrCast(@alignCast(cn.map)), @sizeOf(Shared));
        A.destroy(cn);
        return true;
    }
};
const __zy_rd_ulock_wait = @extern(*const fn (u32, *anyopaque, u64, u32) callconv(.c) c_int, .{ .name = "__ulock_wait" });
const __zy_rd_ulock_wake = @extern(*const fn (u32, *anyopaque, u64) callconv(.c) c_int, .{ .name = "__ulock_wake" });
