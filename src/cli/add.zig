//! `zy add <package>[==version] | <path/to/file.whl> ...`: installs pure-Python
//! and CPython 3.14 / abi3 binary wheels (loaded via Zython's C-API) from PyPI
//! or local `.whl` files into `zy_packages/` next to the program, where imports
//! find them. Each package's matching dependencies (`Requires-Dist`) come along.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Dir = Io.Dir;
const Writer = Io.Writer;
const json = std.json;

const pkg_dir = "zy_packages";

/// PyPI's normalized name (`Foo_Bar` -> `foo-bar`).
fn normalize(a: std.mem.Allocator, name: []const u8) ![]const u8 {
    var b = std.ArrayList(u8).empty;
    var dash = false;
    for (name) |c| {
        if (c == '_' or c == '.' or c == '-') {
            if (!dash) try b.append(a, '-');
            dash = true;
            continue;
        }
        dash = false;
        try b.append(a, std.ascii.toLower(c));
    }
    return b.items;
}

fn fetch(a: std.mem.Allocator, io: Io, url: []const u8) ![]const u8 {
    var client: std.http.Client = .{ .allocator = a, .io = io };
    defer client.deinit();
    var body: Writer.Allocating = .init(a);
    const res = try client.fetch(.{ .location = .{ .url = url }, .response_writer = &body.writer });
    if (@intFromEnum(res.status) != 200) return error.NotFound;
    return body.written();
}

/// Already installed: a `<name>-<version>.dist-info` folder in zy_packages.
fn installed(a: std.mem.Allocator, io: Io, norm: []const u8) bool {
    var d = Dir.cwd().openDir(io, pkg_dir, .{ .iterate = true }) catch return false;
    defer d.close(io);
    var it = d.iterate();
    while (it.next(io) catch null) |e| {
        if (e.kind != .directory or !std.mem.endsWith(u8, e.name, ".dist-info")) continue;
        const dash = std.mem.indexOfScalar(u8, e.name, '-') orelse continue;
        const n = normalize(a, e.name[0..dash]) catch continue;
        if (std.mem.eql(u8, n, norm)) return true;
    }
    return false;
}

const Spec = struct { name: []const u8, version: ?[]const u8 };

/// Evaluate simple PEP 508 environment markers (`sys_platform`,
/// `platform_system`, `os_name`, `python_version`). Returns false if the
/// marker clearly excludes this host/Python 3.14, true otherwise.
fn markerMatches(marker: []const u8) bool {
    if (std.mem.indexOf(u8, marker, "extra") != null) return false;
    const host_plat: []const u8 = switch (builtin.os.tag) {
        .linux => "linux",
        .macos => "darwin",
        .windows => "win32",
        else => "linux",
    };
    const host_sys: []const u8 = switch (builtin.os.tag) {
        .linux => "Linux",
        .macos => "Darwin",
        .windows => "Windows",
        else => "Linux",
    };
    const host_os: []const u8 = if (builtin.os.tag == .windows) "nt" else "posix";
    if (checkStrMarker(marker, "sys_platform", host_plat)) |ok| if (!ok) return false;
    if (checkStrMarker(marker, "platform_system", host_sys)) |ok| if (!ok) return false;
    if (checkStrMarker(marker, "os_name", host_os)) |ok| if (!ok) return false;
    if (checkPyVerMarker(marker)) |ok| if (!ok) return false;
    return true;
}

fn checkStrMarker(marker: []const u8, key: []const u8, actual: []const u8) ?bool {
    const pos = std.mem.indexOf(u8, marker, key) orelse return null;
    const rest = std.mem.trimStart(u8, marker[pos + key.len ..], " \t");
    var neg = false;
    var after: []const u8 = rest;
    if (std.mem.startsWith(u8, rest, "==")) {
        after = rest[2..];
    } else if (std.mem.startsWith(u8, rest, "!=")) {
        neg = true;
        after = rest[2..];
    } else return null;
    after = std.mem.trimStart(u8, after, " \t");
    if (after.len < 2 or (after[0] != '"' and after[0] != '\'')) return null;
    const q = after[0];
    const end = std.mem.indexOfScalarPos(u8, after, 1, q) orelse return null;
    const eq = std.mem.eql(u8, actual, after[1..end]);
    return if (neg) !eq else eq;
}

fn checkPyVerMarker(marker: []const u8) ?bool {
    const key = "python_version";
    const pos = std.mem.indexOf(u8, marker, key) orelse return null;
    const rest = std.mem.trimStart(u8, marker[pos + key.len ..], " \t");
    var op: u8 = 0;
    var or_eq = false;
    var after: []const u8 = rest;
    if (std.mem.startsWith(u8, rest, "<=")) {
        op = '<';
        or_eq = true;
        after = rest[2..];
    } else if (std.mem.startsWith(u8, rest, ">=")) {
        op = '>';
        or_eq = true;
        after = rest[2..];
    } else if (std.mem.startsWith(u8, rest, "<")) {
        op = '<';
        after = rest[1..];
    } else if (std.mem.startsWith(u8, rest, ">")) {
        op = '>';
        after = rest[1..];
    } else if (std.mem.startsWith(u8, rest, "==")) {
        op = '=';
        after = rest[2..];
    } else return null;
    after = std.mem.trimStart(u8, after, " \t");
    if (after.len < 2 or (after[0] != '"' and after[0] != '\'')) return null;
    const q = after[0];
    const end = std.mem.indexOfScalarPos(u8, after, 1, q) orelse return null;
    const ver = after[1..end];
    const dot = std.mem.indexOfScalar(u8, ver, '.') orelse return null;
    const maj = std.fmt.parseInt(u32, ver[0..dot], 10) catch return null;
    const min = std.fmt.parseInt(u32, ver[dot + 1 ..], 10) catch return null;
    const cmp = (3 * 100 + 14) - @as(i32, @intCast(maj * 100 + min));
    return switch (op) {
        '<' => if (or_eq) cmp <= 0 else cmp < 0,
        '>' => if (or_eq) cmp >= 0 else cmp > 0,
        '=' => cmp == 0,
        else => true,
    };
}

/// `name`, `name==1.2`, `name (>=1)`, `name>=2; python_version < "3.8"`:
/// the name, and the version when it is pinned with `==`. Null for a
/// requirement whose environment marker does not apply.
fn parseReq(a: std.mem.Allocator, req: []const u8) !?Spec {
    var r = req;
    if (std.mem.indexOfScalar(u8, r, ';')) |semi| {
        if (!markerMatches(r[semi + 1 ..])) return null;
        r = r[0..semi];
    }
    var end: usize = 0;
    while (end < r.len and (std.ascii.isAlphanumeric(r[end]) or r[end] == '_' or r[end] == '-' or r[end] == '.')) end += 1;
    if (end == 0) return null;
    const name = try a.dupe(u8, r[0..end]);
    var version: ?[]const u8 = null;
    if (std.mem.indexOf(u8, r, "==")) |eq| {
        var v = std.mem.trim(u8, r[eq + 2 ..], " )");
        if (std.mem.indexOfAny(u8, v, ",; ")) |k| v = v[0..k];
        version = try a.dupe(u8, v);
    }
    return .{ .name = name, .version = version };
}

/// Host wheel platform match for CPython 3.14 / abi3 C-API binary wheels.
fn wheelRank(fname: []const u8) u8 {
    if (!std.mem.endsWith(u8, fname, ".whl")) return 0;
    // 1. Pure-Python wheel (works everywhere, zero binary ABI risk).
    if (std.mem.endsWith(u8, fname, "-none-any.whl") and std.mem.indexOf(u8, fname, "py3") != null) return 3;
    // 2. Host-compatible CPython 3.14 or stable-ABI (abi3) wheel.
    const plat_ok = switch (builtin.os.tag) {
        .linux => switch (builtin.cpu.arch) {
            .x86_64 => (std.mem.indexOf(u8, fname, "manylinux") != null or std.mem.indexOf(u8, fname, "linux_x86_64") != null) and std.mem.indexOf(u8, fname, "x86_64") != null,
            .aarch64 => (std.mem.indexOf(u8, fname, "manylinux") != null or std.mem.indexOf(u8, fname, "linux_aarch64") != null) and std.mem.indexOf(u8, fname, "aarch64") != null,
            else => false,
        },
        .macos => switch (builtin.cpu.arch) {
            .aarch64 => std.mem.indexOf(u8, fname, "macosx") != null and (std.mem.indexOf(u8, fname, "arm64") != null or std.mem.indexOf(u8, fname, "universal2") != null),
            .x86_64 => std.mem.indexOf(u8, fname, "macosx") != null and (std.mem.indexOf(u8, fname, "x86_64") != null or std.mem.indexOf(u8, fname, "universal2") != null),
            else => false,
        },
        .windows => switch (builtin.cpu.arch) {
            .x86_64 => std.mem.indexOf(u8, fname, "win_amd64") != null,
            else => false,
        },
        else => false,
    };
    if (!plat_ok) return 0;
    if (std.mem.indexOf(u8, fname, "-cp314-cp314-") != null) return 2;
    if (std.mem.indexOf(u8, fname, "-abi3-") != null) return 1;
    return 0;
}

fn extractWheel(io: Io, wpath: []const u8) !void {
    Dir.cwd().createDirPath(io, pkg_dir ++ "/.wheels") catch {};
    // Simple lockfile while extracting into zy_packages/.
    const lock_path = pkg_dir ++ "/.wheels/.lock";
    const lock_file = Dir.cwd().createFile(io, lock_path, .{}) catch null;
    defer {
        if (lock_file) |lf| lf.close(io);
        Dir.cwd().deleteFile(io, lock_path) catch {};
    }
    var dest = try Dir.cwd().openDir(io, pkg_dir, .{});
    defer dest.close(io);
    const f = try Dir.cwd().openFile(io, wpath, .{});
    defer f.close(io);
    var buf: [16 * 1024]u8 = undefined;
    var fr = f.reader(io, &buf);
    try std.zip.extract(dest, &fr, .{});
}

fn addLocalWheel(io: Io, path: []const u8, out: *Writer) !void {
    const base = std.fs.path.basename(path);
    try out.print("{s} (local wheel)\n", .{base});
    try out.flush();
    extractWheel(io, path) catch |e| {
        try out.print("error: extracting {s}: {s}\n", .{ path, @errorName(e) });
        return error.AddFailed;
    };
}

fn addOne(a: std.mem.Allocator, io: Io, spec: Spec, out: *Writer, depth: usize) anyerror!void {
    const norm = try normalize(a, spec.name);
    if (installed(a, io, norm)) {
        if (depth == 0) try out.print("{s}: already installed\n", .{spec.name});
        return;
    }
    const url = if (spec.version) |v| try std.fmt.allocPrint(a, "https://pypi.org/pypi/{s}/{s}/json", .{ norm, v }) else try std.fmt.allocPrint(a, "https://pypi.org/pypi/{s}/json", .{norm});
    const meta_text = fetch(a, io, url) catch |e| {
        try out.print("error: {s}: not found on PyPI ({s})\n", .{ spec.name, @errorName(e) });
        return error.AddFailed;
    };
    const meta = try json.parseFromSliceLeaky(json.Value, a, meta_text, .{});
    const info = meta.object.get("info") orelse return error.AddFailed;
    const version = if (info.object.get("version")) |v| (if (v == .string) v.string else "?") else "?";
    const urls = meta.object.get("urls") orelse return error.AddFailed;
    var best_rank: u8 = 0;
    var wheel_url: ?[]const u8 = null;
    var wheel_name: []const u8 = "";
    if (urls == .array) for (urls.array.items) |u| {
        const fname = if (u.object.get("filename")) |f| (if (f == .string) f.string else "") else "";
        const rank = wheelRank(fname);
        if (rank > best_rank) {
            const u_str = if (u.object.get("url")) |x| (if (x == .string) x.string else null) else null;
            if (u_str != null) {
                best_rank = rank;
                wheel_url = u_str;
                wheel_name = fname;
            }
        }
    };
    const wurl = wheel_url orelse {
        try out.print("error: {s} {s} has no compatible py3, cp314, or abi3 wheel for this platform\n", .{ spec.name, version });
        return error.AddFailed;
    };
    const tag = if (best_rank == 3) "" else if (best_rank == 2) " (cp314 C-API)" else " (abi3 C-API)";
    try out.print("{s}{s} {s}{s}\n", .{ if (depth > 0) "  + " else "", spec.name, version, tag });
    try out.flush();
    Dir.cwd().createDirPath(io, pkg_dir ++ "/.wheels") catch {};
    const wpath = try std.fmt.allocPrint(a, "{s}/.wheels/{s}", .{ pkg_dir, wheel_name });
    // Reuse cached wheel if already downloaded.
    const cached = if (Dir.cwd().statFile(io, wpath, .{})) |_| true else |_| false;
    if (!cached) {
        const data = fetch(a, io, wurl) catch |e| {
            try out.print("error: downloading {s}: {s}\n", .{ wheel_name, @errorName(e) });
            return error.AddFailed;
        };
        try Dir.cwd().writeFile(io, .{ .sub_path = wpath, .data = data });
    }
    try extractWheel(io, wpath);
    // Its dependencies.
    if (info.object.get("requires_dist")) |rd| if (rd == .array) for (rd.array.items) |req| {
        if (req != .string) continue;
        const dep = (try parseReq(a, req.string)) orelse continue;
        addOne(a, io, .{ .name = dep.name, .version = null }, out, depth + 1) catch {};
    };
}

pub fn run(a: std.mem.Allocator, io: Io, args: []const []const u8, out: *Writer, err: *Writer) !u8 {
    if (args.len == 0) {
        try err.writeAll("usage: zy add <package>[==version] | <wheel.whl> ...\n");
        return 2;
    }
    try Dir.cwd().createDirPath(io, pkg_dir);
    var failed = false;
    for (args) |arg| {
        if (std.mem.endsWith(u8, arg, ".whl")) {
            addLocalWheel(io, arg, out) catch {
                failed = true;
            };
            continue;
        }
        const spec = (try parseReq(a, arg)) orelse continue;
        addOne(a, io, spec, out, 0) catch {
            failed = true;
        };
    }
    try out.print("installed in {s}/\n", .{pkg_dir});
    return if (failed) 1 else 0;
}
