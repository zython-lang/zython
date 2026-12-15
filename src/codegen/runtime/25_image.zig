// ---- runtime/25_image.zig ----
// ---- _zyimage: escribir imágenes (lo usa math.plot) ----
/// Escribe `data` (w·h píxeles RGBA de 8 bits, fila a fila) como PNG.
/// Cada fila va con el filtro Sub y el conjunto comprimido con zlib.
fn __zy__zyimage_write_png(path: []const u8, w: i64, h: i64, data: anytype) void {
    const wu: usize = @intCast(w);
    const hu: usize = @intCast(h);
    const px: []const u8 = if (@hasField(@TypeOf(data), "items")) data.items.items else data;
    if (px.len < wu * hu * 4) @panic("ValueError: write_png: not enough pixel data");
    const gpa = __zy_heap;
    // Las filas filtradas.
    const stride = wu * 4 + 1;
    const raw = gpa.alloc(u8, stride * hu) catch @panic("MemoryError");
    defer gpa.free(raw);
    for (0..hu) |y| {
        const src = px[y * wu * 4 ..][0 .. wu * 4];
        const dst = raw[y * stride ..][0..stride];
        dst[0] = 1;
        for (0..wu * 4) |i| dst[1 + i] = src[i] -% (if (i >= 4) src[i - 4] else 0);
    }
    // El compresor pide un destino con sitio desde el principio.
    var z = std.Io.Writer.Allocating.initCapacity(gpa, 1 << 16) catch @panic("MemoryError");
    defer z.deinit();
    const win = gpa.alloc(u8, std.compress.flate.max_window_len) catch @panic("MemoryError");
    defer gpa.free(win);
    var comp = std.compress.flate.Compress.init(&z.writer, win, .zlib, .default) catch @panic("MemoryError");
    comp.writer.writeAll(raw) catch @panic("MemoryError");
    comp.finish() catch @panic("MemoryError");
    var out = std.Io.Writer.Allocating.initCapacity(gpa, z.written().len + 64) catch @panic("MemoryError");
    defer out.deinit();
    const o = &out.writer;
    o.writeAll("\x89PNG\r\n\x1a\n") catch {};
    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], @intCast(wu), .big);
    std.mem.writeInt(u32, ihdr[4..8], @intCast(hu), .big);
    ihdr[8] = 8;
    ihdr[9] = 6;
    ihdr[10] = 0;
    ihdr[11] = 0;
    ihdr[12] = 0;
    __zy_png_chunk(o, "IHDR", &ihdr);
    __zy_png_chunk(o, "IDAT", z.written());
    __zy_png_chunk(o, "IEND", "");
    const zp = __zy_str_alloc().dupeZ(u8, path) catch @panic("MemoryError");
    const f = std.c.fopen(zp.ptr, "wb") orelse {
        __zy_open_err(path) catch {};
        @panic(std.mem.concat(__zy_heap, u8, &.{ "FileNotFoundError: [Errno 2] No such file or directory: '", path, "'" }) catch "FileNotFoundError");
    };
    const bytes = out.written();
    _ = std.c.fwrite(bytes.ptr, 1, bytes.len, f);
    _ = std.c.fclose(f);
}
fn __zy_png_chunk(o: *std.Io.Writer, kind: *const [4]u8, body: []const u8) void {
    var len: [4]u8 = undefined;
    std.mem.writeInt(u32, &len, @intCast(body.len), .big);
    o.writeAll(&len) catch {};
    o.writeAll(kind) catch {};
    o.writeAll(body) catch {};
    var crc = std.hash.Crc32.init();
    crc.update(kind);
    crc.update(body);
    var c: [4]u8 = undefined;
    std.mem.writeInt(u32, &c, crc.final(), .big);
    o.writeAll(&c) catch {};
}

// Abrir un fichero puede fallar, y en Python eso es una excepción que el
// programa puede capturar. La forma `_try` la lanza de verdad; la otra
// aborta con el traceback, que es lo que hace Python cuando nadie la
// recoge. Cuál de las dos se emite lo decide el compilador según haya o no
// un `except` capaz de capturarla, así que el camino normal no paga nada.

/// Lo que Python sabe de un fichero y C no: si se cerró, su nombre y su modo
/// (`f.closed`, `f.name`, `f.mode`), por la dirección de su `FILE*`.
const __ZyFInfo = struct {
    closed: bool,
    name: []const u8,
    mode: []const u8,
    /// The text layer (`open(..., encoding=, errors=, newline=)`). `plain`:
    /// UTF-8, `strict` and universal newlines, the file's own bytes as the
    /// text (checked to be UTF-8); otherwise reads take from `dec`, the
    /// rest of the file decoded, and writes are encoded.
    codec: __ZyCodec = .utf8,
    /// `f.encoding`: as `open` was given it (CPython's default: UTF-8).
    encoding: []const u8 = "UTF-8",
    errors: []const u8 = "strict",
    /// `newline`: 0 None (universal), 1 '', 2 '\n', 3 '\r', 4 '\r\n'.
    nl: u8 = 0,
    plain: bool = true,
    dec: ?[]const u8 = null,
    dec_pos: usize = 0,
    /// A BOM still to write before the first text (`utf-16`, `utf-8-sig`).
    bom: bool = false,
};
var __zy_finfo: std.AutoHashMapUnmanaged(i32, __ZyFInfo) = .empty;
var __zy_finfo_seq: i32 = 2;
/// Cada fichero abierto lleva un número propio en `fd` (negativo: `fd` > 0
/// son stdout y stderr); la dirección de su `FILE*` no sirve, porque C la
/// reutiliza al abrir otro fichero tras cerrar éste.
fn __zy_finfo_of(f: __ZyFile) ?*__ZyFInfo {
    if (f.fd > -2) return null;
    return __zy_finfo.getPtr(f.fd);
}
fn __zy_file_closed(f: __ZyFile) bool {
    if (__zy_finfo_of(f)) |i| return i.closed;
    return false;
}
/// `f.buffer`: the binary file over the same handle.
fn __zy_file_buffer(f: __ZyFile) __ZyFileB {
    return .{ .f = f };
}
fn __zy_file_name(f: __ZyFile) []const u8 {
    if (__zy_finfo_of(f)) |i| return i.name;
    return if (f.fd == 1) "<stdout>" else if (f.fd == 2) "<stderr>" else "<stdin>";
}
fn __zy_file_mode(f: __ZyFile) []const u8 {
    if (__zy_finfo_of(f)) |i| return i.mode;
    return if (f.fd == 1 or f.fd == 2) "w" else "r";
}
/// `f.encoding` and `f.errors` of a text file.
fn __zy_file_encoding(f: __ZyFile) []const u8 {
    if (__zy_finfo_of(f)) |i| return i.encoding;
    return "utf-8";
}
fn __zy_file_errors(f: __ZyFile) []const u8 {
    if (__zy_finfo_of(f)) |i| return i.errors;
    return "strict";
}
fn __zy_fileb_closed(f: __ZyFileB) bool { return __zy_file_closed(f.f); }
fn __zy_fileb_name(f: __ZyFileB) []const u8 { return __zy_file_name(f.f); }
/// A binary file's `mode`: its raw file's (CPython's FileIO), `'rb+'` for
/// `'w+b'`.
fn __zy_fileb_mode(f: __ZyFileB) []const u8 {
    const m = __zy_file_mode(f.f);
    const has = struct {
        fn in(s: []const u8, c: u8) bool {
            return std.mem.indexOfScalar(u8, s, c) != null;
        }
    }.in;
    const plus = has(m, '+');
    if (has(m, 'x')) return if (plus) "xb+" else "xb";
    if (has(m, 'a')) return if (plus) "ab+" else "ab";
    if (plus) return "rb+";
    return if (has(m, 'w')) "wb" else "rb";
}
/// `ValueError: I/O operation on closed file.`
fn __zy_file_open_check(f: __ZyFile) __zy_RErr!void {
    if (__zy_file_closed(f)) return __zy_raise(__ZY_VALUE_ERROR, "I/O operation on closed file.");
}

fn __zy_open_try(path: []const u8, mode: []const u8) __zy_RErr!__ZyFile {
    // El modo, como Python: una de r/w/a/x, con `+`, `b` y `t`.
    var kind: u8 = 0;
    var plus = false;
    var bin = false;
    var bad = false;
    for (if (mode.len == 0) "r" else mode) |ch| switch (ch) {
        'r', 'w', 'a', 'x' => {
            if (kind != 0) bad = true;
            kind = ch;
        },
        '+' => plus = true,
        'b' => bin = true,
        't' => {},
        else => bad = true,
    };
    if (bad or kind == 0) {
        var mb: [96]u8 = undefined;
        const m = std.fmt.bufPrint(&mb, "invalid mode: '{s}'", .{mode}) catch "invalid mode";
        return __zy_raise(__ZY_VALUE_ERROR, __zy_str_dupe(m));
    }
    var cm: [6]u8 = undefined;
    var cn: usize = 0;
    cm[cn] = if (kind == 'x') 'w' else kind;
    cn += 1;
    if (plus) {
        cm[cn] = '+';
        cn += 1;
    }
    // En Windows, un texto de solo lectura también se abre en binario: las
    // lecturas ya traducen `\r\n` ellas mismas, y el `ftell` del modo texto
    // del CRT se equivoca con archivos de `\n` solos.
    if (bin or (__zy_is_windows and kind == 'r' and !plus)) {
        cm[cn] = 'b';
        cn += 1;
    }
    if (kind == 'x') {
        cm[cn] = 'x';
        cn += 1;
    }
    cm[cn] = 0;
    const zp = __zy_str_alloc().dupeZ(u8, path) catch @panic("MemoryError");
    defer __zy_str_alloc().free(zp);
    // Python cierra un fichero al perder su última referencia
    // (`open(p, "w").write(x)`), y quien lo lee después ve lo escrito: aquí
    // nadie lo cierra, así que se vacía todo lo pendiente antes de abrir.
    _ = __zy_c_fflush(null);
    const h = std.c.fopen(zp.ptr, @ptrCast(&cm));
    if (h == null) return __zy_open_err(path);
    const id = __zy_file_register(path, mode);
    // Abrir un directorio para leer no falla en C: lo dice la primera lectura.
    if (!plus and kind == 'r') {
        const c0 = __zy_c_fgetc(h);
        if (c0 < 0 and __zy_c_ferror(h) != 0) {
            _ = std.c.fclose(h.?);
            var eb: [512]u8 = undefined;
            const em = std.fmt.bufPrint(&eb, "[Errno 21] Is a directory: '{s}'", .{path}) catch "Is a directory";
            return __zy_raise(__ZY_IS_A_DIRECTORY_ERROR, __zy_str_dupe(em));
        }
        if (c0 >= 0) _ = __zy_c_ungetc(c0, h);
    }
    return .{ .h = @ptrCast(h), .fd = id };
}

/// What Python knows of an open file and C does not (`__ZyFInfo`): its
/// number.
fn __zy_file_register(name: []const u8, mode: []const u8) i32 {
    __zy_finfo_seq += 1;
    const id: i32 = -__zy_finfo_seq;
    __zy_finfo.put(__zy_coll_alloc(), id, .{
        .closed = false,
        .name = __zy_str_dupe(name),
        .mode = __zy_str_dupe(if (mode.len == 0) "r" else mode),
    }) catch {};
    return id;
}

/// `open(file, mode='r', buffering=-1, encoding=None, errors=None,
/// newline=None, closefd=True, opener=None)`: `file` a path or a file
/// descriptor; `opener(path, flags)` gives the descriptor to open instead.
fn __zy_open_full_try(file: anytype, mode_in: anytype, buffering: anytype, encoding: anytype, errors: anytype, newline: anytype, closefd: anytype, opener: anytype) __zy_RErr!__ZyFile {
    const mode: []const u8 = __zy_open_opt_text(mode_in) orelse "r";
    const binary = std.mem.indexOfScalar(u8, mode, 'b') != null;
    const buf: i64 = __zy_native_opt_i64(buffering) orelse -1;
    try __zy_file_text_check(binary, buf, encoding, errors, newline);
    const keep = __zy_truthy(closefd);
    const T = @TypeOf(file);
    const fd_given: ?i64 = if (comptime T == ZyAny) (if (file == .int or file == .boolean) file.asI64() else null) else if (comptime T == ZyInt or T == i64 or T == comptime_int or T == bool) __zy_i64(file) else null;
    var f: __ZyFile = undefined;
    if (fd_given) |fd| {
        f = try __zy_file_from_fd(fd, mode, keep);
    } else {
        const path = try __zy_path_of(file);
        if (!keep) return __zy_raise(__ZY_VALUE_ERROR, "Cannot use closefd=False with file name");
        // (None, however it comes: no opener.)
        const OT = @TypeOf(opener);
        const has_opener = if (comptime OT == @TypeOf(null) or OT == void) false else if (comptime OT == ZyAny) opener != .none else if (comptime @typeInfo(OT) == .optional) opener != null else true;
        if (has_opener) {
            // The flags `open` would give the system for this mode.
            var flags: i64 = if (std.mem.indexOfScalar(u8, mode, '+') != null) 2 else if (std.mem.indexOfScalar(u8, mode, 'r') != null) 0 else 1;
            if (std.mem.indexOfScalar(u8, mode, 'w') != null) flags |= 0o100 | 0o1000;
            if (std.mem.indexOfScalar(u8, mode, 'a') != null) flags |= 0o100 | 0o2000;
            if (std.mem.indexOfScalar(u8, mode, 'x') != null) flags |= 0o100 | 0o200;
            flags |= 0o2000000; // O_CLOEXEC
            const r = try __zy_dyn_call_try(ZyAny.from(opener), .{ ZyAny.from(path), ZyAny.from(ZyInt.fromI64(flags)) });
            if (r != .int) return __zy_raise(__ZY_TYPE_ERROR, "expected an integer from opener");
            const fd = r.asI64();
            if (fd < 0) return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "opener returned {d}", .{fd}) catch "opener returned a negative fd");
            f = try __zy_file_from_fd(fd, mode, true);
            if (__zy_finfo_of(f)) |i| i.name = __zy_str_dupe(path);
        } else f = try __zy_open_try(path, mode);
    }
    try __zy_file_text_setup(f, binary, buf, encoding, errors, newline);
    return f;
}
/// A file opened with a mode known only when it runs, as a value of any
/// type: binary (`bytes`) for a mode with `b`, text otherwise.
fn __zy_file_by_mode(f: __ZyFile) ZyAny {
    const binary = if (__zy_finfo_of(f)) |i| std.mem.indexOfScalar(u8, i.mode, 'b') != null else false;
    return if (binary) ZyAny.from(__ZyFileB{ .f = f }) else ZyAny.from(f);
}
fn __zy_open_full(file: anytype, mode: anytype, buffering: anytype, encoding: anytype, errors: anytype, newline: anytype, closefd: anytype, opener: anytype) __ZyFile {
    return __zy_open_full_try(file, mode, buffering, encoding, errors, newline, closefd, opener) catch __zy_unhandled();
}
/// A file system path argument: a str or bytes, or a path-like object's
/// `__fspath__()` (`open(Path(...))`), as CPython's `os.fspath`.
fn __zy_path_of(x: anytype) __zy_RErr![]const u8 {
    const T = @TypeOf(x);
    if (comptime isStringType(T) or T == ZyBytes or T == ZyBytearray) return __zy_bytes_of(x);
    if (comptime T == ZyAny) {
        const v = x.builtinValue();
        if (v == .str) return v.str;
        if (comptime @hasDecl(@This(), "__zy_meth_has")) if (v == .obj and @This().__zy_meth_has(v, "__fspath__")) {
            return __zy_path_of(try __zy_dyn_callmethod_try(v, "__fspath__", .{}, __zy_kwdict(.{})));
        };
        if (v == .obj and (v.obj.vt == __zy_obj_vt(ZyBytes) or v.obj.vt == __zy_obj_vt(ZyBytearray))) return __zy_bytes_of(v);
        return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "expected str, bytes or os.PathLike object, not {s}", .{__zy_type_repr_name(__zy_dyn_typename(v))}) catch "TypeError");
    }
    return __zy_text_arg(x);
}
fn __zy_open_opt_text(x: anytype) ?[]const u8 {
    const T = @TypeOf(x);
    if (comptime T == @TypeOf(null)) return null;
    if (comptime @typeInfo(T) == .optional) return if (x) |v| __zy_open_opt_text(v) else null;
    if (comptime T == ZyAny) return if (x == .none) null else __zy_text_arg(x);
    return __zy_text_arg(x);
}
/// A file on an open descriptor (`open(fd)`, `os.fdopen`): without
/// `closefd`, closing it leaves `fd` open.
fn __zy_file_from_fd(fd: i64, mode: []const u8, closefd: bool) __zy_RErr!__ZyFile {
    if (fd == 1 or fd == 2) return .{ .fd = @intCast(fd) };
    const own: i64 = if (closefd) fd else __zy_c_dup(@intCast(fd));
    if (own < 0) return __zy_os_errno_raise("");
    var f = __zy_os_fdopen(own, mode);
    if (f.h == null) return __zy_os_errno_raise("");
    var nb: [24]u8 = undefined;
    f.fd = __zy_file_register(std.fmt.bufPrint(&nb, "{d}", .{fd}) catch "", mode);
    return f;
}
/// CPython's checks of the arguments of a text layer, before the file is
/// opened.
fn __zy_file_text_check(binary: bool, buffering: i64, encoding: anytype, errors: anytype, newline: anytype) __zy_RErr!void {
    const enc = __zy_open_opt_text(encoding);
    const errs = __zy_open_opt_text(errors);
    const nl = __zy_open_opt_text(newline);
    if (binary) {
        if (enc != null) return __zy_raise(__ZY_VALUE_ERROR, "binary mode doesn't take an encoding argument");
        if (errs != null) return __zy_raise(__ZY_VALUE_ERROR, "binary mode doesn't take an errors argument");
        if (nl != null) return __zy_raise(__ZY_VALUE_ERROR, "binary mode doesn't take a newline argument");
        return;
    }
    if (buffering == 0) return __zy_raise(__ZY_VALUE_ERROR, "can't have unbuffered text I/O");
    if (nl) |n| if (__zy_newline_code(n) == null) return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "illegal newline value: {s}", .{n}) catch "illegal newline value");
    if (enc) |e| if (!std.mem.eql(u8, e, "locale")) {
        _ = try __zy_codec_try(e);
    };
}
fn __zy_newline_code(n: []const u8) ?u8 {
    const eq = std.mem.eql;
    if (n.len == 0) return 1;
    if (eq(u8, n, "\n")) return 2;
    if (eq(u8, n, "\r")) return 3;
    if (eq(u8, n, "\r\n")) return 4;
    return null;
}
/// The text layer of an open file (checked by `__zy_file_text_check`) and
/// its buffering (the C stream's: 1 by lines, more a buffer of that size).
fn __zy_file_text_setup(f: __ZyFile, binary: bool, buffering: i64, encoding: anytype, errors: anytype, newline: anytype) __zy_RErr!void {
    if (f.h != null and buffering >= 0) {
        // _IOFBF 0, _IOLBF 1, _IONBF 2 (glibc and the BSDs alike); 0 is
        // binary only (`__zy_file_text_check`).
        const kind: c_int = if (buffering == 0) 2 else if (buffering == 1 and !binary) 1 else 0;
        _ = __zy_c_setvbuf(f.h, null, kind, if (buffering > 1) @intCast(buffering) else 0);
    }
    if (binary) return;
    const i = __zy_finfo_of(f) orelse return;
    // `encoding="locale"`: the locale's, UTF-8 here (as CPython reports
    // it, `f.encoding` is "UTF-8").
    if (__zy_open_opt_text(encoding)) |e| if (!std.mem.eql(u8, e, "locale")) {
        i.codec = try __zy_codec_try(e);
        i.encoding = __zy_str_dupe(e);
    };
    i.errors = if (__zy_open_opt_text(errors)) |e| __zy_str_dupe(e) else "strict";
    i.nl = if (__zy_open_opt_text(newline)) |n| __zy_newline_code(n).? else 0;
    i.plain = i.codec == .utf8 and i.nl == 0 and std.mem.eql(u8, i.errors, "strict");
    // A BOM before the first text written at the start of the file.
    const writes = std.mem.indexOfAny(u8, i.mode, "wax+") != null;
    if (writes and (i.codec == .utf8sig or i.codec == .utf16 or i.codec == .utf32) and f.h != null) {
        _ = __zy_c_fseek(f.h, 0, 2);
        i.bom = __zy_c_ftell(f.h) == 0;
        if (std.mem.indexOfScalar(u8, i.mode, 'a') == null) _ = __zy_c_fseek(f.h, 0, 0);
    }
}

fn __zy_open_err(path: []const u8) __zy_RErr {
    const err = __zy_c_errno();
    const id: u32 = switch (err) {
        13 => __ZY_PERMISSION_ERROR,
        21 => __ZY_IS_A_DIRECTORY_ERROR,
        17 => __ZY_FILE_EXISTS_ERROR,
        20 => __ZY_NOT_A_DIRECTORY_ERROR,
        else => __ZY_FILE_NOT_FOUND_ERROR,
    };
    const text: []const u8 = switch (err) {
        13 => "Permission denied",
        21 => "Is a directory",
        17 => "File exists",
        20 => "Not a directory",
        else => "No such file or directory",
    };
    const shown: i32 = if (id == __ZY_FILE_NOT_FOUND_ERROR) 2 else err;
    var buf: [512]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "[Errno {d}] {s}: '{s}'", .{ shown, text, path }) catch "cannot open file";
    return __zy_raise(id, __zy_str_alloc().dupe(u8, msg) catch "cannot open file");
}

fn __zy_open(path: []const u8, mode: []const u8) __ZyFile {
    return __zy_open_try(path, mode) catch __zy_unhandled();
}

/// Saltos de línea universales del modo texto: `\r\n` y `\r` son `\n`.
fn __zy_universal_nl(s: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, s, '\r') == null) return s;
    var out = std.ArrayList(u8).empty;
    defer out.deinit(__zy_coll_alloc());
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '\r') {
            out.append(__zy_coll_alloc(), '\n') catch @panic("MemoryError");
            if (i + 1 < s.len and s[i + 1] == '\n') i += 1;
        } else out.append(__zy_coll_alloc(), s[i]) catch @panic("MemoryError");
    }
    return __zy_str_dupe(out.items);
}

/// Lee lo que queda del fichero, tal cual (bytes). Crece el buffer en
/// bloques y se queda con una reserva del tamaño exacto, como el resto de
/// productores de strings.
fn __zy_file_read_raw(f: __ZyFile) []const u8 {
    if (f.h == null) return "";
    // Leído entero desde el principio: una vista de la caché de páginas
    // con semántica de instantánea si el kernel lo garantiza
    // (rt_vistas.zig), o una sola reserva del tamaño del archivo.
    if (!__zy_is_wasm and __zy_c_ftell(f.h) == 0) {
        if (comptime __ZyView.enabled) {
            if (__ZyView.tryRead(__zy_c_fileno(f.h))) |v| {
                _ = __zy_c_fseek(f.h, 0, 2);
                return v;
            }
        }
        // El tamaño, con C portátil (una tubería no se deja: -1).
        var size: usize = 0;
        if (__zy_c_fseek(f.h, 0, 2) == 0) {
            const end = __zy_c_ftell(f.h);
            _ = __zy_c_fseek(f.h, 0, 0);
            if (end > 0) size = @intCast(end);
        }
        if (size > 0) {
            const buf = __zy_str_alloc().alloc(u8, size) catch @panic("MemoryError");
            const n = __zy_c_fread(buf.ptr, 1, size, f.h);
            // ¿Creció mientras? Lo que falte, por el camino general.
            if (n == size and __zy_c_fgetc(f.h) < 0) return buf[0..n];
            var rest = std.ArrayList(u8).empty;
            defer rest.deinit(__zy_coll_alloc());
            rest.appendSlice(__zy_coll_alloc(), buf[0..n]) catch @panic("MemoryError");
            if (n == size) _ = __zy_c_fseek(f.h, @intCast(n), 0);
            var chunk: [4096]u8 = undefined;
            while (true) {
                const k = __zy_c_fread(&chunk, 1, chunk.len, f.h);
                if (k == 0) break;
                rest.appendSlice(__zy_coll_alloc(), chunk[0..k]) catch @panic("MemoryError");
            }
            return __zy_str_dupe(rest.items);
        }
    }
    var out = std.ArrayList(u8).empty;
    var chunk: [4096]u8 = undefined;
    while (true) {
        const n = __zy_c_fread(&chunk, 1, chunk.len, f.h);
        if (n == 0) break;
        out.appendSlice(__zy_coll_alloc(), chunk[0..n]) catch @panic("MemoryError");
        if (n < chunk.len) break;
    }
    defer out.deinit(__zy_coll_alloc());
    return __zy_str_dupe(out.items);
}

/// `f.read()` de un fichero de texto.
fn __zy_file_read_try(f: __ZyFile) __zy_RErr![]const u8 {
    try __zy_file_open_check(f);
    if (__zy_ftext(f)) |i| {
        const rest = try __zy_ftext_rest(f, i);
        i.dec_pos = i.dec.?.len;
        return rest;
    }
    return __zy_universal_nl(try __zy_utf8_text(__zy_file_read_raw(f)));
}
/// The file's text layer when it decodes (not plain UTF-8), else null.
fn __zy_ftext(f: __ZyFile) ?*__ZyFInfo {
    const i = __zy_finfo_of(f) orelse return null;
    return if (i.plain) null else i;
}
/// What is left of a decoding file's text: the rest of the file, decoded
/// (and, with universal newlines, `\r\n` and `\r` as `\n`) the first time.
fn __zy_ftext_rest(f: __ZyFile, i: *__ZyFInfo) __zy_RErr![]const u8 {
    if (i.dec == null) {
        const text = try __zy_decode_try(__zy_file_read_raw(f), i.codec, i.errors);
        i.dec = if (i.nl == 0) __zy_universal_nl(text) else text;
        i.dec_pos = 0;
    }
    return i.dec.?[i.dec_pos..];
}
/// The bytes of a plain text file as its text: UTF-8 (else CPython's
/// UnicodeDecodeError).
fn __zy_utf8_text(raw: []const u8) __zy_RErr![]const u8 {
    if (std.unicode.utf8ValidateSlice(raw)) return raw;
    return __zy_decode_try(raw, .utf8, "strict");
}
/// The end of the first line of `t` by the file's `newline`, or null.
fn __zy_ftext_line_end(t: []const u8, nl: u8) ?usize {
    switch (nl) {
        // Universal newlines (already `\n`) and `\n`.
        0, 2 => return if (std.mem.indexOfScalar(u8, t, '\n')) |k| k + 1 else null,
        // '': any of `\r`, `\n`, `\r\n`, left as they are.
        1 => {
            const k = std.mem.indexOfAny(u8, t, "\r\n") orelse return null;
            if (t[k] == '\r' and k + 1 < t.len and t[k + 1] == '\n') return k + 2;
            return k + 1;
        },
        3 => return if (std.mem.indexOfScalar(u8, t, '\r')) |k| k + 1 else null,
        else => return if (std.mem.indexOf(u8, t, "\r\n")) |k| k + 2 else null,
    }
}
/// The byte length of the first `n` characters of `t` (all of it if fewer).
fn __zy_utf8_prefix(t: []const u8, n: usize) usize {
    var i: usize = 0;
    var k: usize = 0;
    while (i < t.len and k < n) : (k += 1) i += __zy_wtf8_cp(t, i).n;
    return i;
}
fn __zy_file_read(f: __ZyFile) []const u8 { return __zy_file_read_try(f) catch __zy_unhandled(); }

/// `f.read(n)`: `n` caracteres (con `n < 0`, todo lo que queda).
fn __zy_file_read_n_try(f: __ZyFile, n: i64) __zy_RErr![]const u8 {
    try __zy_file_open_check(f);
    if (n < 0) return __zy_file_read_try(f);
    if (__zy_ftext(f)) |i| {
        const rest = try __zy_ftext_rest(f, i);
        const k = __zy_utf8_prefix(rest, @intCast(n));
        i.dec_pos += k;
        return rest[0..k];
    }
    if (f.h == null or n == 0) return "";
    var out = std.ArrayList(u8).empty;
    defer out.deinit(__zy_coll_alloc());
    var chars: i64 = 0;
    while (chars < n) : (chars += 1) {
        var c = __zy_c_fgetc(f.h);
        if (c < 0) break;
        if (c == '\r') {
            const nx = __zy_c_fgetc(f.h);
            if (nx != '\n' and nx >= 0) _ = __zy_c_ungetc(nx, f.h);
            c = '\n';
        }
        out.append(__zy_coll_alloc(), @intCast(c)) catch @panic("MemoryError");
        // Un carácter de UTF-8 ocupa 1 a 4 bytes: los de continuación.
        const lead: u8 = @intCast(c);
        const extra: usize = if (lead >= 0xF0) 3 else if (lead >= 0xE0) 2 else if (lead >= 0xC0) 1 else 0;
        var k: usize = 0;
        while (k < extra) : (k += 1) {
            const cc = __zy_c_fgetc(f.h);
            if (cc < 0) break;
            out.append(__zy_coll_alloc(), @intCast(cc)) catch @panic("MemoryError");
        }
    }
    return __zy_str_dupe(try __zy_utf8_text(out.items));
}
fn __zy_file_read_n(f: __ZyFile, n: i64) []const u8 { return __zy_file_read_n_try(f, n) catch __zy_unhandled(); }

/// Una línea (hasta `\n`, o `\r` / `\r\n` que se leen como `\n`), con su salto
/// final como en Python. "" al final del fichero.
fn __zy_file_readline_try(f: __ZyFile) __zy_RErr![]const u8 {
    return __zy_file_readline_n_try(f, -1);
}
fn __zy_file_readline(f: __ZyFile) []const u8 { return __zy_file_readline_try(f) catch __zy_unhandled(); }
/// `f.readline(size=-1, /)`: at most `size` characters (None or a negative
/// one: the whole line).
fn __zy_file_readline_n_try(f: __ZyFile, size: anytype) __zy_RErr![]const u8 {
    try __zy_file_open_check(f);
    // (A text file's takes no None, unlike a binary one's.)
    const limit = __zy_native_opt_i64(size) orelse return __zy_raise(__ZY_TYPE_ERROR, "'NoneType' object cannot be interpreted as an integer");
    if (__zy_ftext(f)) |i| {
        const rest = try __zy_ftext_rest(f, i);
        var k = __zy_ftext_line_end(rest, i.nl) orelse rest.len;
        if (limit >= 0) k = @min(k, __zy_utf8_prefix(rest, @intCast(limit)));
        i.dec_pos += k;
        return rest[0..k];
    }
    if (f.h == null) return "";
    var out = std.ArrayList(u8).empty;
    defer out.deinit(__zy_coll_alloc());
    var chars: i64 = 0;
    while (limit < 0 or chars < limit) : (chars += 1) {
        const c = __zy_c_fgetc(f.h);
        if (c < 0) break;
        if (c == '\r') {
            const nx = __zy_c_fgetc(f.h);
            if (nx != '\n' and nx >= 0) _ = __zy_c_ungetc(nx, f.h);
            out.append(__zy_coll_alloc(), '\n') catch @panic("MemoryError");
            break;
        }
        out.append(__zy_coll_alloc(), @intCast(c)) catch @panic("MemoryError");
        if (c == '\n') break;
        // Un carácter de UTF-8 ocupa 1 a 4 bytes: los de continuación.
        const lead: u8 = @intCast(c);
        const extra: usize = if (lead >= 0xF0) 3 else if (lead >= 0xE0) 2 else if (lead >= 0xC0) 1 else 0;
        var k: usize = 0;
        while (k < extra) : (k += 1) {
            const cc = __zy_c_fgetc(f.h);
            if (cc < 0) break;
            out.append(__zy_coll_alloc(), @intCast(cc)) catch @panic("MemoryError");
        }
    }
    if (out.items.len == 0) return "";
    return __zy_str_dupe(try __zy_utf8_text(out.items));
}
fn __zy_file_readline_n(f: __ZyFile, size: anytype) []const u8 { return __zy_file_readline_n_try(f, size) catch __zy_unhandled(); }

fn __zy_file_readlines_try(f: __ZyFile) __zy_RErr!ZyList([]const u8) {
    return __zy_file_readlines_h_try(f, null);
}
fn __zy_file_readlines(f: __ZyFile) ZyList([]const u8) { return __zy_file_readlines_try(f) catch __zy_unhandled(); }
/// `f.readlines(hint=-1, /)`: lines until they hold `hint` characters
/// (None, 0 or a negative one: all).
fn __zy_file_readlines_h_try(f: __ZyFile, hint: anytype) __zy_RErr!ZyList([]const u8) {
    const h = __zy_native_opt_i64(hint) orelse 0;
    var lines = ZyList([]const u8).init();
    var total: i64 = 0;
    while (true) {
        const line = try __zy_file_readline_try(f);
        if (line.len == 0) break;
        lines.append(line);
        total += @intCast(std.unicode.utf8CountCodepoints(line) catch line.len);
        if (h > 0 and total >= h) break;
    }
    return lines;
}
fn __zy_file_readlines_h(f: __ZyFile, hint: anytype) ZyList([]const u8) { return __zy_file_readlines_h_try(f, hint) catch __zy_unhandled(); }

/// Un fichero abierto en modo binario: lee y escribe `bytes`.
const __ZyFileB = struct {
    f: __ZyFile,
    /// Python's name for its type (`type(f)`, messages).
    pub const __zy_typename = "<class '_io.BufferedReader'>";
    /// Its methods by name, for one held in a dynamic value (`fp.read()`
    /// on a parameter of no fixed type).
    pub const __zy_dyncall = __zy_fileb_dyncall;
    /// What `hasattr(f, ...)` sees.
    pub const __zy_method_names = [_][]const u8{ "read", "readline", "write", "writelines", "flush", "close", "fileno", "isatty", "seek", "tell", "truncate", "__enter__", "__exit__", "__iter__", "__next__" };
    /// `next(f)`: its next line; none left, null (StopIteration).
    pub fn next(f: *__ZyFileB) __zy_RErr!?ZyBytes {
        const l = try __zy_fileb_readline_try(f.*);
        return if (l.data.len == 0) null else l;
    }
    /// `for line in f` on one held in a dynamic value: its lines.
    pub fn __zy_iter_p(f: *__ZyFileB) []const ZyAny {
        var out = ZyList(ZyAny).init();
        while (true) {
            const l = __zy_fileb_readline_try(f.*) catch __zy_unhandled();
            if (l.data.len == 0) break;
            out.append(ZyAny.from(l));
        }
        return out.slice();
    }
};
/// The methods of a binary file by name: CPython's (`BufferedReader`'s)
/// arguments, positional only.
fn __zy_fileb_dyncall(p: *anyopaque, name: []const u8, args: ZyAny, kw: ZyAny) __zy_RErr!ZyAny {
    const f: *__ZyFileB = @ptrCast(@alignCast(p));
    const a = args.iterSlice();
    const eq = std.mem.eql;
    const known = for (__ZyFileB.__zy_method_names) |m| {
        if (eq(u8, m, name)) break true;
    } else false;
    if (!known) return __zy_raise(__ZY_ATTRIBUTE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "'_io.BufferedReader' object has no attribute '{s}'", .{name}) catch "AttributeError");
    if (kw != .none and kw.len() > 0) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "BufferedReader.{s}() takes no keyword arguments", .{name}) catch "TypeError");
    // (`__exit__(*args)`: whatever the `with` gives it.)
    if (eq(u8, name, "__exit__")) {
        __zy_fileb_close(f.*);
        return ZyAny.fromNone();
    }
    const Arity = struct { min: usize, max: usize };
    const ar: Arity = if (eq(u8, name, "read") or eq(u8, name, "readline") or eq(u8, name, "truncate"))
        .{ .min = 0, .max = 1 }
    else if (eq(u8, name, "write") or eq(u8, name, "writelines"))
        .{ .min = 1, .max = 1 }
    else if (eq(u8, name, "seek"))
        .{ .min = 1, .max = 2 }
    else
        .{ .min = 0, .max = 0 };
    if (a.len < ar.min or a.len > ar.max) {
        const msg = if (ar.max == 0)
            std.fmt.allocPrint(__zy_str_alloc(), "BufferedReader.{s}() takes no arguments ({d} given)", .{ name, a.len })
        else if (ar.min == ar.max)
            std.fmt.allocPrint(__zy_str_alloc(), "BufferedReader.{s}() takes exactly one argument ({d} given)", .{ name, a.len })
        else
            std.fmt.allocPrint(__zy_str_alloc(), "{s} expected at most {d} argument{s}, got {d}", .{ name, ar.max, if (ar.max == 1) "" else "s", a.len });
        return __zy_raise(__ZY_TYPE_ERROR, msg catch "TypeError");
    }
    const n: ?i64 = if (a.len > 0 and a[0] != .none) a[0].asI64() else null;
    if (eq(u8, name, "read")) return ZyAny.from(try __zy_fileb_read_n_try(f.*, n orelse -1));
    if (eq(u8, name, "readline")) return ZyAny.from(try __zy_fileb_readline_n_try(f.*, n));
    if (eq(u8, name, "write")) return ZyAny.from(try __zy_fileb_write_try(f.*, a[0]));
    if (eq(u8, name, "writelines")) {
        for (a[0].iterSlice()) |b| _ = try __zy_fileb_write_try(f.*, b);
        return ZyAny.fromNone();
    }
    if (eq(u8, name, "seek")) return ZyAny.from(try __zy_fileb_seek_try(f.*, a[0].asI64(), if (a.len > 1) a[1].asI64() else 0));
    if (eq(u8, name, "truncate")) return ZyAny.from(try __zy_fileb_truncate_try(f.*, n));
    if (eq(u8, name, "tell")) return ZyAny.from(__zy_fileb_tell(f.*));
    if (eq(u8, name, "fileno")) return ZyAny.from(__zy_fileb_fileno(f.*));
    if (eq(u8, name, "isatty")) return ZyAny.from(__zy_fileb_isatty(f.*));
    if (eq(u8, name, "flush")) {
        __zy_fileb_flush(f.*);
        return ZyAny.fromNone();
    }
    if (eq(u8, name, "close") or eq(u8, name, "__exit__")) {
        __zy_fileb_close(f.*);
        return ZyAny.fromNone();
    }
    if (eq(u8, name, "__enter__") or eq(u8, name, "__iter__")) return .{ .obj = __ZyObj.of(f) };
    // `__next__`: the next line, StopIteration at the end.
    const line = try __zy_fileb_readline_n_try(f.*, null);
    if (line.data.len == 0) return __zy_raise(__ZY_STOP_ITERATION, "");
    return ZyAny.from(line);
}
fn __zy_fileb_read_try(f: __ZyFileB) __zy_RErr!ZyBytes {
    try __zy_file_open_check(f.f);
    return .{ .data = __zy_file_read_raw(f.f) };
}
fn __zy_fileb_read(f: __ZyFileB) ZyBytes { return __zy_fileb_read_try(f) catch __zy_unhandled(); }
/// `f.read(n)`: hasta `n` bytes.
fn __zy_fileb_read_n_try(f: __ZyFileB, n: i64) __zy_RErr!ZyBytes {
    try __zy_file_open_check(f.f);
    if (n < 0) return __zy_fileb_read_try(f);
    if (f.f.h == null or n == 0) return .{ .data = "" };
    const buf = __zy_str_alloc().alloc(u8, @intCast(n)) catch @panic("MemoryError");
    const got = __zy_c_fread(buf.ptr, 1, buf.len, f.f.h);
    return .{ .data = buf[0..got] };
}
fn __zy_fileb_read_n(f: __ZyFileB, n: i64) ZyBytes { return __zy_fileb_read_n_try(f, n) catch __zy_unhandled(); }
/// Una línea de bytes: hasta el `\n`, sin traducir nada.
fn __zy_fileb_readline_try(f: __ZyFileB) __zy_RErr!ZyBytes {
    return __zy_fileb_readline_n_try(f, null);
}
/// `f.readline(size=-1, /)`: at most `size` bytes (None or a negative one:
/// the whole line).
fn __zy_fileb_readline_n_try(f: __ZyFileB, size: anytype) __zy_RErr!ZyBytes {
    try __zy_file_open_check(f.f);
    if (f.f.h == null) return .{ .data = "" };
    const limit = __zy_native_opt_i64(size) orelse -1;
    var out = std.ArrayList(u8).empty;
    defer out.deinit(__zy_coll_alloc());
    while (limit < 0 or out.items.len < limit) {
        const c = __zy_c_fgetc(f.f.h);
        if (c < 0) break;
        out.append(__zy_coll_alloc(), @intCast(c)) catch @panic("MemoryError");
        if (c == '\n') break;
    }
    return .{ .data = if (out.items.len == 0) "" else __zy_str_dupe(out.items) };
}
fn __zy_fileb_readline(f: __ZyFileB) ZyBytes { return __zy_fileb_readline_try(f) catch __zy_unhandled(); }
fn __zy_fileb_readline_n(f: __ZyFileB, size: anytype) ZyBytes { return __zy_fileb_readline_n_try(f, size) catch __zy_unhandled(); }
fn __zy_fileb_write_try(f: __ZyFileB, b: anytype) __zy_RErr!ZyInt {
    try __zy_file_open_check(f.f);
    if (comptime @TypeOf(b) == ZyBytearray) return __zy_file_put(f.f, b.items.items);
    if (comptime @TypeOf(b) == ZyAny) {
        if (b == .obj and b.obj.vt == __zy_obj_vt(ZyBytes)) {
            const p: *ZyBytes = @ptrCast(@alignCast(b.obj.ptr));
            return __zy_file_put(f.f, p.data);
        }
        return __zy_raise(__ZY_TYPE_ERROR, "a bytes-like object is required");
    }
    // A text into a binary file (a branch of a dynamic call): TypeError.
    if (comptime @typeInfo(@TypeOf(b)) != .@"struct" or !@hasField(@TypeOf(b), "data")) return __zy_raise(__ZY_TYPE_ERROR, "a bytes-like object is required, not 'str'");
    return __zy_file_put(f.f, b.data);
}
fn __zy_fileb_write(f: __ZyFileB, b: anytype) ZyInt { return __zy_fileb_write_try(f, b) catch __zy_unhandled(); }
fn __zy_fileb_writelines_try(f: __ZyFileB, xs: anytype) __zy_RErr!void {
    try __zy_file_open_check(f.f);
    // (Any iterable; an item of no fixed type, the bytes it holds.)
    for (__zy_as_slice(xs)) |b| {
        if (comptime @TypeOf(b) == ZyAny) {
            if (b.bytesKind() == 0) return __zy_raise(__ZY_TYPE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "a bytes-like object is required, not '{s}'", .{__zy_type_repr_name(__zy_dyn_typename(b))}) catch "TypeError");
            _ = try __zy_fileb_write_try(f, ZyBytes{ .data = __zy_b_view(b) });
        } else _ = try __zy_fileb_write_try(f, b);
    }
}
fn __zy_fileb_writelines(f: __ZyFileB, xs: anytype) void { __zy_fileb_writelines_try(f, xs) catch __zy_unhandled(); }
fn __zy_fileb_close(f: __ZyFileB) void {
    __zy_file_close(f.f);
}
fn __zy_fileb_flush(f: __ZyFileB) void {
    __zy_file_flush(f.f);
}
/// Los elementos de un `writelines`: una lista, o una tupla.
/// `f.write(s)` of a text file: `s` through its text layer (its newlines
/// as `newline` says, encoded, a BOM first if the encoding writes one);
/// how many characters, as CPython.
fn __zy_file_write_try(f: __ZyFile, s: []const u8) __zy_RErr!ZyInt {
    try __zy_file_open_check(f);
    var i: usize = 0;
    var chars: usize = 0;
    while (i < s.len) : (chars += 1) i += __zy_wtf8_cp(s, i).n;
    const info = __zy_finfo_of(f);
    if (info == null or info.?.plain) {
        // UTF-8 as it is: only a lone surrogate cannot be written.
        if (!std.unicode.utf8ValidateSlice(s)) _ = try __zy_encode_try(s, .utf8, "strict", false);
        _ = __zy_file_put(f, s);
        return ZyInt.fromI64(@intCast(chars));
    }
    const t = info.?;
    const sep: ?[]const u8 = switch (t.nl) {
        0 => if (__zy_is_windows) "\r\n" else null,
        3 => "\r",
        4 => "\r\n",
        else => null,
    };
    const text = if (sep) |nl| (std.mem.replaceOwned(u8, __zy_str_alloc(), s, "\n", nl) catch @panic("MemoryError")) else s;
    const bytes = try __zy_encode_try(text, t.codec, t.errors, t.bom);
    t.bom = false;
    _ = __zy_file_put(f, bytes);
    return ZyInt.fromI64(@intCast(chars));
}
fn __zy_file_writelines_try(f: __ZyFile, xs: anytype) __zy_RErr!void {
    try __zy_file_open_check(f);
    // (Any iterable, each item a text: another is Python's TypeError.)
    for (__zy_as_slice(xs)) |s| _ = try __zy_file_write_try(f, __zy_conv_as([]const u8, s));
}
fn __zy_file_writelines(f: __ZyFile, xs: anytype) void { __zy_file_writelines_try(f, xs) catch __zy_unhandled(); }
fn __zy_file_write(f: __ZyFile, s: []const u8) ZyInt { return __zy_file_write_try(f, s) catch __zy_unhandled(); }
/// The bytes, as they are, into the file: how many.
fn __zy_file_put(f: __ZyFile, s: []const u8) ZyInt {
    if (f.fd == 1) __zy_write_stdout(s);
    if (f.fd == 2) __zy_write_stderr(s);
    if (f.fd > 0) return ZyInt.fromI64(@intCast(s.len));
    if (f.h == null or s.len == 0) return ZyInt.fromI64(0);
    const n = __zy_c_fwrite(s.ptr, 1, s.len, f.h);
    return ZyInt.fromI64(@intCast(n));
}

/// `f.seek(offset, whence)` y `f.tell()`: la posición por `fseek`/`ftell`.
fn __zy_file_seek_try(f: __ZyFile, off: i64, whence: i64) __zy_RErr!ZyInt {
    try __zy_file_open_check(f);
    // A decoding file decodes again from where it is moved to.
    if (__zy_ftext(f)) |i| i.dec = null;
    if (f.h == null) return ZyInt.fromI64(0);
    if (whence < 0 or whence > 2) {
        var buf: [80]u8 = undefined;
        const m = std.fmt.bufPrint(&buf, "invalid whence ({d}, should be 0, 1 or 2)", .{whence}) catch "invalid whence";
        return __zy_raise(__ZY_VALUE_ERROR, __zy_str_dupe(m));
    }
    if (__zy_c_fseek(f.h, @intCast(off), @intCast(whence)) != 0) return __zy_raise(__ZY_OS_ERROR, "[Errno 22] Invalid argument");
    return ZyInt.fromI64(@intCast(__zy_c_ftell(f.h)));
}
fn __zy_file_seek(f: __ZyFile, off: i64, whence: i64) ZyInt {
    return __zy_file_seek_try(f, off, whence) catch __zy_unhandled();
}
fn __zy_file_tell(f: __ZyFile) ZyInt {
    if (f.h == null) return ZyInt.fromI64(0);
    return ZyInt.fromI64(@intCast(__zy_c_ftell(f.h)));
}
fn __zy_fileb_seek(f: __ZyFileB, off: i64, whence: i64) ZyInt { return __zy_file_seek(f.f, off, whence); }
fn __zy_fileb_seek_try(f: __ZyFileB, off: i64, whence: i64) __zy_RErr!ZyInt { return __zy_file_seek_try(f.f, off, whence); }
fn __zy_fileb_tell(f: __ZyFileB) ZyInt { return __zy_file_tell(f.f); }

/// `f.truncate(pos=None, /)`: recorta el fichero (sin `pos`, en la
/// posición actual); un `pos` negativo es el OSError del sistema.
// (Its length is an `off_t`: 64 bits on WASI and wherever `long` has 32.)
const __zy_c_ftruncate = @extern(*const fn (c_int, std.c.off_t) callconv(.c) c_int, .{ .name = "ftruncate" });
fn __zy_file_truncate_try(f: __ZyFile, pos: anytype) __zy_RErr!ZyInt {
    try __zy_file_open_check(f);
    if (f.h == null) return ZyInt.fromI64(0);
    _ = __zy_c_fflush(f.h);
    const at: i64 = __zy_native_opt_i64(pos) orelse @intCast(__zy_c_ftell(f.h));
    if (at < 0 or __zy_c_ftruncate(__zy_c_fileno(f.h), @intCast(at)) != 0) return __zy_raise(__ZY_OS_ERROR, "[Errno 22] Invalid argument");
    return ZyInt.fromI64(at);
}
fn __zy_file_truncate(f: __ZyFile, pos: anytype) ZyInt { return __zy_file_truncate_try(f, pos) catch __zy_unhandled(); }
fn __zy_fileb_truncate_try(f: __ZyFileB, pos: anytype) __zy_RErr!ZyInt { return __zy_file_truncate_try(f.f, pos); }
fn __zy_fileb_truncate(f: __ZyFileB, pos: anytype) ZyInt { return __zy_file_truncate(f.f, pos); }

fn __zy_file_close(f: __ZyFile) void {
    if (__zy_finfo_of(f)) |i| {
        // Cerrar dos veces no hace nada, como en Python.
        if (i.closed) return;
        i.closed = true;
    }
    if (f.h) |h| _ = std.c.fclose(@ptrCast(@alignCast(h)));
}

fn __zy_file_flush(f: __ZyFile) void {
    // stdout keeps what it was given in its buffer (`__ZyStdout`); stderr
    // writes each time.
    if (f.fd == 1) return __zy_stdout_flush();
    if (f.h != null and !__zy_file_closed(f)) _ = __zy_c_fflush(f.h);
}

/// `print(..., file=f)`: el mismo texto que `print`, escrito en `f`.
fn __zy_print_items_to(f: __ZyFile, sep: []const u8, end: []const u8, items: anytype) void {
    var w = __ZyBuf{};
    const fields = @typeInfo(@TypeOf(items)).@"struct".fields;
    inline for (fields, 0..) |fl, i| {
        if (i > 0) w.writeAll(sep);
        __zy_print_one(&w, @field(items, fl.name));
    }
    w.writeAll(end);
    _ = __zy_file_write(f, w.bytes());
}

