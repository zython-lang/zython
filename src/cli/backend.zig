//! El compilador de Zig que `zy` usa por detrás. Quien usa Zython no lo
//! instala ni lo llama: `zy` lo busca junto a su propia instalación y, si
//! no está, descarga la versión fijada una sola vez (comprobada contra el
//! SHA-256 que publica ziglang.org) y la deja allí.
//!
//! Orden de búsqueda:
//!   1. `ZY_ZIG` (una ruta explícita, para desarrollo).
//!   2. `<prefijo>/zig/zig`, con `<prefijo>` la carpeta de encima de `bin/`
//!      (lo que dejan los instaladores: ~/.zython, %USERPROFILE%\.zython).
//!   3. `~/.zython/zig/zig` (un `zy` compilado desde el código fuente).
//!   4. `zig` en el PATH, solo si es exactamente la versión fijada.
//!   5. Si nada de eso: se descarga en 2 (o en 3 si 2 no se puede escribir).
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Dir = Io.Dir;

pub const zig_version = "0.16.0";

const exe_name = if (builtin.os.tag == .windows) "zig.exe" else "zig";

/// La clave de ziglang.org/download/index.json de esta máquina.
const host_key = @tagName(builtin.cpu.arch) ++ "-" ++ switch (builtin.os.tag) {
    .linux => "linux",
    .macos => "macos",
    .windows => "windows",
    .freebsd => "freebsd",
    else => "unsupported",
};

fn exists(io: Io, path: []const u8) bool {
    _ = Dir.cwd().statFile(io, path, .{}) catch return false;
    return true;
}

/// La carpeta de encima de la del ejecutable de `zy`.
fn installPrefix(arena: std.mem.Allocator, io: Io) ?[]const u8 {
    var buf: [4096]u8 = undefined;
    const n = std.process.executablePath(io, &buf) catch return null;
    const exe = buf[0..n];
    const cut = std.mem.lastIndexOfAny(u8, exe, "/\\") orelse return null;
    const bin_dir = exe[0..cut];
    const cut2 = std.mem.lastIndexOfAny(u8, bin_dir, "/\\") orelse return null;
    return arena.dupe(u8, bin_dir[0..cut2]) catch null;
}

fn homeZython(arena: std.mem.Allocator, env: *const std.process.Environ.Map) ?[]const u8 {
    const home = env.get("HOME") orelse env.get("USERPROFILE") orelse return null;
    return std.fmt.allocPrint(arena, "{s}/.zython", .{home}) catch null;
}

fn versionOf(gpa: std.mem.Allocator, io: Io, zig: []const u8) bool {
    const r = std.process.run(gpa, io, .{ .argv = &.{ zig, "version" } }) catch return false;
    defer gpa.free(r.stdout);
    defer gpa.free(r.stderr);
    return std.mem.eql(u8, std.mem.trim(u8, r.stdout, " \r\n"), zig_version);
}

/// La ruta del compilador de Zig, sin descargar nada; null si no hay uno
/// utilizable.
pub fn find(arena: std.mem.Allocator, gpa: std.mem.Allocator, io: Io, env: *const std.process.Environ.Map) ?[]const u8 {
    if (env.get("ZY_ZIG")) |v| if (v.len > 0) return v;
    if (installPrefix(arena, io)) |p| {
        const c = std.fmt.allocPrint(arena, "{s}/zig/{s}", .{ p, exe_name }) catch return null;
        if (exists(io, c)) return c;
    }
    if (homeZython(arena, env)) |h| {
        const c = std.fmt.allocPrint(arena, "{s}/zig/{s}", .{ h, exe_name }) catch return null;
        if (exists(io, c)) return c;
    }
    if (versionOf(gpa, io, "zig")) return "zig";
    return null;
}

/// La ruta del compilador de Zig; si no hay, lo instala (una vez).
pub fn ensure(arena: std.mem.Allocator, gpa: std.mem.Allocator, io: Io, env: *const std.process.Environ.Map, err: *Io.Writer) ![]const u8 {
    if (find(arena, gpa, io, env)) |z| return z;
    // Donde quedará: junto a `zy` si esa carpeta se puede escribir.
    var dests: [2]?[]const u8 = .{ installPrefix(arena, io), homeZython(arena, env) };
    for (&dests) |*d| {
        const p = d.* orelse continue;
        Dir.cwd().createDirPath(io, p) catch {
            d.* = null;
            continue;
        };
        const probe = try std.fmt.allocPrint(arena, "{s}/.zy-write-test", .{p});
        Dir.cwd().writeFile(io, .{ .sub_path = probe, .data = "" }) catch {
            d.* = null;
            continue;
        };
        Dir.cwd().deleteFile(io, probe) catch {};
        return install(arena, gpa, io, p, err);
    }
    try err.print("error: Zython could not find a folder to set up its compiler backend in.\n", .{});
    try err.flush();
    std.process.exit(1);
}

fn fail(err: *Io.Writer, comptime fmt: []const u8, args: anytype) noreturn {
    err.print("error: " ++ fmt ++ "\n", args) catch {};
    err.print("Zython sets up its compiler backend (Zig " ++ zig_version ++ ") the first time it builds a program.\n" ++
        "Check your internet connection and try again, or reinstall Zython: https://zython-lang.org/install/\n", .{}) catch {};
    err.flush() catch {};
    std.process.exit(1);
}

/// Un proceso hijo con la terminal heredada (se ve la barra de `curl`).
fn runVisible(io: Io, argv: []const []const u8) bool {
    var child = std.process.spawn(io, .{ .argv = argv }) catch return false;
    const term = child.wait(io) catch return false;
    return switch (term) {
        .exited => |c| c == 0,
        else => false,
    };
}

fn install(arena: std.mem.Allocator, gpa: std.mem.Allocator, io: Io, prefix: []const u8, err: *Io.Writer) ![]const u8 {
    if (comptime std.mem.endsWith(u8, host_key, "unsupported"))
        fail(err, "this system has no prebuilt Zig {s}", .{zig_version});
    try err.print("Setting up Zython's compiler backend (one time, about 50 MB)...\n", .{});
    try err.flush();

    // `curl` y `tar` vienen con Linux, macOS y Windows 10 o posterior (el
    // `tar` de Windows es bsdtar: abre también el .zip).
    const index_path = try std.fmt.allocPrint(arena, "{s}/zig-index.json", .{prefix});
    defer Dir.cwd().deleteFile(io, index_path) catch {};
    if (!runVisible(io, &.{ "curl", "-fsSL", "--retry", "3", "-o", index_path, "https://ziglang.org/download/index.json" }))
        fail(err, "could not download the Zig release index", .{});
    const index_src = Dir.cwd().readFileAlloc(io, index_path, arena, .limited(8 << 20)) catch
        fail(err, "could not read the Zig release index", .{});
    const index = std.json.parseFromSliceLeaky(std.json.Value, arena, index_src, .{}) catch
        fail(err, "the Zig release index is not valid JSON", .{});
    const rel = if (index == .object) index.object.get(zig_version) else null;
    const entry = if (rel != null and rel.? == .object) rel.?.object.get(host_key) else null;
    if (entry == null or entry.? != .object) fail(err, "Zig {s} has no download for {s}", .{ zig_version, host_key });
    const url_v = entry.?.object.get("tarball") orelse fail(err, "the Zig release index has no archive for {s}", .{host_key});
    const sum_v = entry.?.object.get("shasum") orelse fail(err, "the Zig release index has no checksum for {s}", .{host_key});
    if (url_v != .string or sum_v != .string) fail(err, "the Zig release index is malformed", .{});
    const url = url_v.string;

    const base = url[(std.mem.lastIndexOfScalar(u8, url, '/') orelse 0) + 1 ..];
    const archive = try std.fmt.allocPrint(arena, "{s}/{s}", .{ prefix, base });
    defer Dir.cwd().deleteFile(io, archive) catch {};
    if (!runVisible(io, &.{ "curl", "-fL", "--retry", "3", "--progress-bar", "-o", archive, url }))
        fail(err, "could not download {s}", .{url});

    // SHA-256, leyendo el archivo por partes.
    {
        var f = Dir.cwd().openFile(io, archive, .{}) catch fail(err, "could not open {s}", .{archive});
        defer f.close(io);
        var h = std.crypto.hash.sha2.Sha256.init(.{});
        var rbuf: [64 * 1024]u8 = undefined;
        var r = f.reader(io, &rbuf);
        var chunk: [64 * 1024]u8 = undefined;
        while (true) {
            const n = r.interface.readSliceShort(&chunk) catch fail(err, "could not read {s}", .{archive});
            if (n == 0) break;
            h.update(chunk[0..n]);
        }
        var digest: [32]u8 = undefined;
        h.final(&digest);
        const got = std.fmt.bytesToHex(digest, .lower);
        if (!std.ascii.eqlIgnoreCase(&got, sum_v.string))
            fail(err, "checksum mismatch for {s} (expected {s}, got {s})", .{ base, sum_v.string, &got });
    }

    // Se extrae aparte y se mueve al final: una instalación a medias nunca
    // queda en `zig/`.
    const tmp_dir = try std.fmt.allocPrint(arena, "{s}/zig.partial", .{prefix});
    const final_dir = try std.fmt.allocPrint(arena, "{s}/zig", .{prefix});
    Dir.cwd().deleteTree(io, tmp_dir) catch {};
    Dir.cwd().createDirPath(io, tmp_dir) catch fail(err, "could not create {s}", .{tmp_dir});
    if (!runVisible(io, &.{ "tar", "-xf", archive, "-C", tmp_dir, "--strip-components=1" }))
        fail(err, "could not extract {s}", .{base});
    Dir.cwd().deleteTree(io, final_dir) catch {};
    Dir.rename(Dir.cwd(), tmp_dir, Dir.cwd(), final_dir, io) catch fail(err, "could not move the compiler backend into {s}", .{final_dir});

    const zig = try std.fmt.allocPrint(arena, "{s}/{s}", .{ final_dir, exe_name });
    if (!versionOf(gpa, io, zig)) fail(err, "the compiler backend in {s} does not run", .{final_dir});
    try err.print("Compiler backend ready.\n", .{});
    try err.flush();
    return zig;
}
