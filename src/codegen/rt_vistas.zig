// ---- Vistas de archivo con semántica de instantánea (rt_vistas.zig) ----
//
// Se pega en el programa generado (ver codegen/mod.zig); Zig solo compila lo
// que se usa. Investigación y mediciones: docs/INVESTIGACION_BYPASS.md (E6,
// E7, E8; transformación S1 del método Sinapsis).
//
// `data = f.read()` en Python da una **copia** del archivo. Aquí, cuando es
// seguro, da una **vista** de la caché de páginas del kernel: sin copiar
// nada y sin una llamada al sistema por bloque. Medido: de ×2 a ×9 frente a
// leerlo entero.
//
// La vista conserva exactamente la semántica de la copia gracias a un
// **arriendo de lectura** del kernel (Linux, `F_SETLEASE`, sin privilegios
// para los archivos propios): mientras la vista vive, el kernel detiene a
// cualquier proceso que quiera abrir el archivo para escribir o truncarlo y
// nos avisa; al aviso, la región se copia a memoria privada **en la misma
// dirección** (así todo lo que el programa tenga de la vista sigue igual) y
// se suelta el arriendo: el otro proceso continúa. Sin arriendo no hay vista.
//
// Cuándo se usa: archivo regular de al menos 64 KB leído entero desde el
// principio, del que el kernel concede el arriendo (propio del usuario y sin
// nadie escribiéndolo), sin '\r' (la traducción de finales de línea no
// cabría en una vista) y con menos de `MAX` vistas vivas. Si no, la lectura
// normal. Linux por ahora; en Windows el equivalente es abrir sin compartir
// escritura y `MapViewOfFile`; macOS no tiene arriendos.

const __ZyView = struct {
    const enabled = !__zy_is_wasm and @import("builtin").os.tag == .linux;
    const MIN: usize = 64 << 10;
    const MAX: usize = 64;
    const SIG: u6 = 34; // SIGRTMIN
    const F_SETLEASE: usize = 1024;
    const F_SETSIG: usize = 10;
    const F_RDLCK: usize = 0;
    const F_UNLCK: usize = 2;

    /// Estados: libre (fd = -1, ptr = 0); pendiente (fd ≥ 0, ptr = 0: el
    /// arriendo se está tomando); vista (fd ≥ 0, ptr ≠ 0); privada (fd = -1,
    /// ptr ≠ 0: ya es una copia); rota (fd = -2: el aviso llegó antes de
    /// terminar de montarla).
    const Slot = struct { ptr: usize = 0, len: usize = 0, fd: i32 = -1 };
    var slots: [MAX]Slot = @splat(.{});
    /// Vistas vivas: con cero, soltar memoria ajena al montón no mira nada.
    var active: usize = 0;
    var installed = false;
    var disabled_checked = false;
    var disabled = false;

    fn wanted() bool {
        if (!enabled) return false;
        if (!disabled_checked) {
            disabled_checked = true;
            if (std.c.getenv("ZY_VISTAS")) |v| disabled = std.mem.eql(u8, std.mem.span(v), "0");
        }
        return !disabled;
    }

    /// El aviso del kernel (con el descriptor en `si_fd`): alguien quiere
    /// escribir o truncar ese archivo.
    fn onBreak(_: std.os.linux.SIG, info: *const std.os.linux.siginfo_t, _: ?*anyopaque) callconv(.c) void {
        const fd = info.fields.sigpoll.fd;
        for (&slots) |*s| {
            if (@atomicLoad(i32, &s.fd, .seq_cst) != fd) continue;
            if (@atomicLoad(usize, &s.ptr, .seq_cst) == 0) {
                // Aún montándose: soltar ya; quien la monta verá que se rompió.
                _ = std.os.linux.fcntl(fd, F_SETLEASE, F_UNLCK);
                @atomicStore(i32, &s.fd, -2, .seq_cst);
                continue;
            }
            privatize(s);
        }
    }

    /// Copia la vista a memoria privada en su misma dirección y suelta el
    /// arriendo: desde aquí es una copia normal.
    fn privatize(s: *Slot) void {
        const linux = std.os.linux;
        const tmp = linux.mmap(null, s.len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        if (@as(isize, @bitCast(tmp)) < 0 and @as(isize, @bitCast(tmp)) > -4096) return;
        const src: [*]const u8 = @ptrFromInt(s.ptr);
        const dst: [*]u8 = @ptrFromInt(tmp);
        @memcpy(dst[0..s.len], src[0..s.len]);
        _ = linux.mremap(@ptrFromInt(tmp), s.len, s.len, .{ .MAYMOVE = true, .FIXED = true }, @ptrFromInt(s.ptr));
        _ = linux.fcntl(s.fd, F_SETLEASE, F_UNLCK);
        _ = linux.close(s.fd);
        @atomicStore(i32, &s.fd, -1, .seq_cst); // la memoria sigue siendo del programa (ptr/len)
    }

    fn install() void {
        if (installed) return;
        installed = true;
        const linux = std.os.linux;
        var sa = linux.Sigaction{
            .handler = .{ .sigaction = onBreak },
            .mask = linux.sigemptyset(),
            .flags = linux.SA.SIGINFO | linux.SA.RESTART,
        };
        _ = linux.sigaction(@enumFromInt(SIG), &sa, null);
    }

    /// La vista de lo que queda por leer de `fd` (que está al principio), o
    /// null si no es seguro o no compensa.
    fn tryRead(fd: c_int) ?[]const u8 {
        if (!wanted()) return null;
        const linux = std.os.linux;
        var sx: linux.Statx = undefined;
        if (linux.statx(fd, "", 0x1000, @bitCast(@as(u32, 0x7ff)), &sx) != 0) return null;
        if (sx.mode & 0o170000 != 0o100000) return null; // archivo regular
        const size: usize = @intCast(sx.size);
        if (size < MIN) return null;
        var free_slot: ?*Slot = null;
        for (&slots) |*s| if (s.ptr == 0 and s.fd == -1) {
            free_slot = s;
            break;
        };
        const slot = free_slot orelse return null;
        // Una descripción de archivo propia de la vista: el arriendo no se
        // suelta si el programa cierra su objeto archivo.
        var pbuf: [64]u8 = undefined;
        const p = std.fmt.bufPrintZ(&pbuf, "/proc/self/fd/{d}", .{fd}) catch return null;
        const vr = linux.open(p.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
        if (@as(isize, @bitCast(vr)) < 0) return null;
        const vfd: i32 = @intCast(vr);
        install();
        // Pendiente antes de pedir el arriendo: si el aviso llega mientras se
        // monta, el manejador lo encuentra y lo suelta.
        slot.len = size;
        @atomicStore(i32, &slot.fd, vfd, .seq_cst);
        if (@as(isize, @bitCast(linux.fcntl(vfd, F_SETSIG, SIG))) != 0 or
            @as(isize, @bitCast(linux.fcntl(vfd, F_SETLEASE, F_RDLCK))) != 0)
        {
            return abandon(slot, vfd, null);
        }
        const m = linux.mmap(null, size, .{ .READ = true }, .{ .TYPE = .SHARED, .POPULATE = true }, vfd, 0);
        if (@as(isize, @bitCast(m)) < 0 and @as(isize, @bitCast(m)) > -4096) return abandon(slot, vfd, null);
        const data: [*]const u8 = @ptrFromInt(m);
        // Con '\r' el texto necesitaría traducir finales de línea: lectura normal.
        if (std.mem.indexOfScalar(u8, data[0..size], '\r') != null) return abandon(slot, vfd, data);
        @atomicStore(usize, &slot.ptr, m, .seq_cst);
        // ¿Llegó el aviso mientras se montaba? Entonces el arriendo ya se
        // soltó y la vista no está protegida: se deshace.
        if (@atomicLoad(i32, &slot.fd, .seq_cst) == -2) {
            _ = linux.munmap(data, size);
            _ = linux.close(vfd);
            slot.* = .{};
            return null;
        }
        active += 1;
        return data[0..size];
    }

    fn abandon(slot: *Slot, vfd: i32, data: ?[*]const u8) ?[]const u8 {
        const linux = std.os.linux;
        if (data) |d| _ = linux.munmap(d, slot.len);
        _ = linux.fcntl(vfd, F_SETLEASE, F_UNLCK);
        _ = linux.close(vfd);
        slot.* = .{};
        return null;
    }

    /// El compilador soltó el texto (análisis de vida): si es una vista, se
    /// deshace el mapa y se suelta el arriendo.
    fn release(ptr: usize, len: usize) bool {
        if (!enabled or active == 0) return false;
        for (&slots) |*s| {
            if (s.ptr != ptr or s.len != len) continue;
            const linux = std.os.linux;
            if (s.fd >= 0) {
                _ = linux.fcntl(s.fd, F_SETLEASE, F_UNLCK);
                _ = linux.close(s.fd);
            }
            _ = linux.munmap(@ptrFromInt(s.ptr), s.len);
            s.* = .{};
            active -= 1;
            return true;
        }
        return false;
    }
};
