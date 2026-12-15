//! `zy upgrade` (alias `zy update`): updates the installed `zy` binary and
//! standard library in place to the latest release (or a requested version).
//!
//! Fetches the latest version from `<site>/releases/latest` (falling back to
//! the GitHub Releases API), downloads the platform archive and `SHA256SUMS`
//! from `<site>/releases/<ver>/` (falling back to GitHub Releases), verifies
//! SHA-256 natively in Zig, and atomically replaces `bin/zy` and `stdlib/`.
//!
//! Usage:
//!   zy upgrade [--check] [--version <ver>] [--force]
//!   zy update  [--check] [--version <ver>] [--force]
//!
//! Environment:
//!   ZYTHON_BASE_URL  Override site mirror (default: https://zython-lang.org)
//!   ZYTHON_HOME      Override install prefix (default: prefix of running `zy`
//!                    or ~/.zython)

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Dir = Io.Dir;
const Writer = Io.Writer;
const cli = @import("mod.zig");

const default_site = "https://zython-lang.org";
const github_repo = "zython-lang/zython";

const exe_name = if (builtin.os.tag == .windows) "zy.exe" else "zy";
const archive_ext = if (builtin.os.tag == .windows) "zip" else "tar.gz";

const host_platform: ?[]const u8 = blk: {
    const os_part: ?[]const u8 = switch (builtin.os.tag) {
        .linux => "linux",
        .macos => "macos",
        .windows => "windows",
        else => null,
    };
    const arch_part: ?[]const u8 = switch (builtin.cpu.arch) {
        .x86_64 => "x86_64",
        .aarch64 => "aarch64",
        else => null,
    };
    if (os_part == null or arch_part == null) break :blk null;
    break :blk os_part.? ++ "-" ++ arch_part.?;
};

const upgrade_usage =
    \\Usage: zy upgrade [options]
    \\       zy update  [options]
    \\
    \\Check for and install a newer release of Zython.
    \\
    \\Options:
    \\  --check           Only check whether a newer version is available.
    \\  --version <ver>   Install a specific version (e.g. 0.1.1).
    \\  --force           Reinstall even if already on that version.
    \\  -h, --help        Show this help.
    \\
    \\Environment:
    \\  ZYTHON_BASE_URL   Mirror URL (default: https://zython-lang.org).
    \\  ZYTHON_HOME       Install directory (default: current zy prefix or ~/.zython).
    \\
;

const SemVer = struct {
    major: u64 = 0,
    minor: u64 = 0,
    patch: u64 = 0,

    fn parse(raw: []const u8) ?SemVer {
        const s = std.mem.trim(u8, std.mem.trimStart(u8, std.mem.trim(u8, raw, " \t\r\n"), "vV"), " \t\r\n");
        if (s.len == 0) return null;
        // Strip optional pre-release suffix for numeric comparison.
        const core = if (std.mem.indexOfAny(u8, s, "-+")) |i| s[0..i] else s;
        var it = std.mem.splitScalar(u8, core, '.');
        const ma = std.fmt.parseInt(u64, it.next() orelse return null, 10) catch return null;
        const mi = std.fmt.parseInt(u64, it.next() orelse "0", 10) catch return null;
        const pa = std.fmt.parseInt(u64, it.next() orelse "0", 10) catch return null;
        if (it.next() != null) return null;
        return .{ .major = ma, .minor = mi, .patch = pa };
    }

    fn order(a: SemVer, b: SemVer) std.math.Order {
        if (a.major != b.major) return std.math.order(a.major, b.major);
        if (a.minor != b.minor) return std.math.order(a.minor, b.minor);
        return std.math.order(a.patch, b.patch);
    }
};

fn fetchBytes(a: std.mem.Allocator, io: Io, url: []const u8, max_bytes: usize) ![]const u8 {
    _ = max_bytes;
    var client: std.http.Client = .{ .allocator = a, .io = io };
    defer client.deinit();
    var body: Writer.Allocating = .init(a);
    const res = try client.fetch(.{
        .location = .{ .url = url },
        .response_writer = &body.writer,
        .extra_headers = &.{
            .{ .name = "User-Agent", .value = "zython/" ++ cli.VERSION },
        },
    });
    if (@intFromEnum(res.status) != 200) return error.HttpError;
    return body.written();
}

fn fetchToFile(a: std.mem.Allocator, io: Io, url: []const u8, dest_path: []const u8) bool {
    const data = fetchBytes(a, io, url, 128 << 20) catch return false;
    Dir.cwd().writeFile(io, .{ .sub_path = dest_path, .data = data }) catch return false;
    return true;
}

/// Resolve the latest published version string (e.g. "0.1.0") from
/// `<site>/releases/latest`, falling back to the GitHub Releases API.
fn fetchLatestVersion(a: std.mem.Allocator, io: Io, site: []const u8) ![]const u8 {
    const site_url = try std.fmt.allocPrint(a, "{s}/releases/latest", .{site});
    if (fetchBytes(a, io, site_url, 4096)) |raw| {
        const trimmed = std.mem.trimStart(u8, std.mem.trim(u8, raw, " \t\r\n"), "vV");
        if (SemVer.parse(trimmed) != null) return try a.dupe(u8, trimmed);
    } else |_| {}

    const gh_url = "https://api.github.com/repos/" ++ github_repo ++ "/releases/latest";
    const gh_raw = fetchBytes(a, io, gh_url, 1 << 20) catch return error.NetworkError;
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, a, gh_raw, .{}) catch return error.InvalidResponse;
    if (parsed != .object) return error.InvalidResponse;
    const tag = parsed.object.get("tag_name") orelse return error.InvalidResponse;
    if (tag != .string) return error.InvalidResponse;
    const ver = std.mem.trimStart(u8, std.mem.trim(u8, tag.string, " \t\r\n"), "vV");
    if (SemVer.parse(ver) == null) return error.InvalidResponse;
    return try a.dupe(u8, ver);
}

fn sha256FileHex(io: Io, path: []const u8) ![64]u8 {
    var f = try Dir.cwd().openFile(io, path, .{});
    defer f.close(io);
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    var rbuf: [64 * 1024]u8 = undefined;
    var r = f.reader(io, &rbuf);
    var chunk: [64 * 1024]u8 = undefined;
    while (true) {
        const n = try r.interface.readSliceShort(&chunk);
        if (n == 0) break;
        h.update(chunk[0..n]);
    }
    var digest: [32]u8 = undefined;
    h.final(&digest);
    return std.fmt.bytesToHex(digest, .lower);
}

fn lookupChecksum(sums: []const u8, filename: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, sums, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len < 66) continue;
        // Format: "<64-hex>  <filename>" or "<64-hex> <filename>"
        const sp = std.mem.indexOfAny(u8, line, " \t") orelse continue;
        if (sp != 64) continue;
        const rest = std.mem.trimStart(u8, line[sp..], " \t*");
        if (std.mem.eql(u8, rest, filename)) return line[0..64];
    }
    return null;
}

/// Resolve the install prefix (`<prefix>/bin/zy` + `<prefix>/stdlib`).
/// Prefers `ZYTHON_HOME`, then the running binary's `<prefix>` if writable
/// (and not a repo `zig-out`), otherwise `~/.zython`.
fn resolveInstallPrefix(a: std.mem.Allocator, io: Io, env: *const std.process.Environ.Map) ?[]const u8 {
    if (env.get("ZYTHON_HOME")) |h| if (h.len > 0) return std.mem.trimEnd(u8, h, "/\\");
    var buf: [4096]u8 = undefined;
    if (std.process.executablePath(io, &buf)) |n| {
        const exe = buf[0..n];
        if (std.mem.lastIndexOfAny(u8, exe, "/\\")) |c1| {
            const bin_dir = exe[0..c1];
            const bin_name = if (std.mem.lastIndexOfAny(u8, bin_dir, "/\\")) |c2| bin_dir[c2 + 1 ..] else bin_dir;
            if (std.mem.eql(u8, bin_name, "bin")) {
                if (std.mem.lastIndexOfAny(u8, bin_dir, "/\\")) |c2| {
                    const pre = bin_dir[0..c2];
                    const pre_base = if (std.mem.lastIndexOfAny(u8, pre, "/\\")) |c3| pre[c3 + 1 ..] else pre;
                    // Do not overwrite a local git checkout's zig-out/ directory.
                    if (!std.mem.startsWith(u8, pre_base, "zig-out")) {
                        return a.dupe(u8, pre) catch null;
                    }
                }
            }
        }
    } else |_| {}
    const home = env.get("HOME") orelse env.get("USERPROFILE") orelse return null;
    return std.fmt.allocPrint(a, "{s}/.zython", .{home}) catch null;
}

fn runCmd(io: Io, argv: []const []const u8) bool {
    var child = std.process.spawn(io, .{ .argv = argv }) catch return false;
    const term = child.wait(io) catch return false;
    return switch (term) {
        .exited => |c| c == 0,
        else => false,
    };
}

pub fn run(a: std.mem.Allocator, io: Io, env: *const std.process.Environ.Map, args: []const []const u8, out: *Writer, err: *Writer) !u8 {
    var check_only = false;
    var force = false;
    var target_ver: ?[]const u8 = null;

    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            try out.writeAll(upgrade_usage);
            return 0;
        } else if (std.mem.eql(u8, arg, "--check")) {
            check_only = true;
        } else if (std.mem.eql(u8, arg, "--force") or std.mem.eql(u8, arg, "-f")) {
            force = true;
        } else if (std.mem.eql(u8, arg, "--version")) {
            if (i + 1 >= args.len) {
                try err.writeAll("error: --version requires a version number (e.g. 0.1.1)\n");
                return 2;
            }
            i += 1;
            target_ver = std.mem.trimStart(u8, args[i], "vV");
        } else if (std.mem.startsWith(u8, arg, "--version=")) {
            target_ver = std.mem.trimStart(u8, arg["--version=".len..], "vV");
        } else if (!std.mem.startsWith(u8, arg, "-") and target_ver == null) {
            target_ver = std.mem.trimStart(u8, arg, "vV");
        } else {
            try err.print("error: unknown option '{s}' for `zy upgrade`\n", .{arg});
            return 2;
        }
    }

    const plat = host_platform orelse {
        try err.writeAll("error: prebuilt Zython releases are not available for this platform\n");
        return 1;
    };

    const site = std.mem.trimEnd(u8, env.get("ZYTHON_BASE_URL") orelse default_site, "/");
    const want_ver = if (target_ver) |tv| blk: {
        if (SemVer.parse(tv) == null) {
            try err.print("error: invalid version '{s}'\n", .{tv});
            return 2;
        }
        break :blk tv;
    } else fetchLatestVersion(a, io, site) catch {
        try err.print("error: could not check for the latest Zython release (checked {s}/releases/latest and GitHub)\n", .{site});
        return 1;
    };

    const cur_sv = SemVer.parse(cli.VERSION) orelse SemVer{};
    const want_sv = SemVer.parse(want_ver) orelse SemVer{};
    const cmp = want_sv.order(cur_sv);

    if (check_only) {
        if (cmp == .gt) {
            try out.print("Update available: zy {s} -> {s}\nRun `zy upgrade` to install it.\n", .{ cli.VERSION, want_ver });
        } else if (cmp == .eq) {
            try out.print("zy {s} is up to date.\n", .{cli.VERSION});
        } else {
            try out.print("zy {s} is newer than the latest release ({s}).\n", .{ cli.VERSION, want_ver });
        }
        return 0;
    }

    if (!force and target_ver == null and cmp != .gt) {
        try out.print("zy {s} is already up to date.\n", .{cli.VERSION});
        return 0;
    }
    if (!force and target_ver != null and cmp == .eq) {
        try out.print("zy {s} is already installed (use --force to reinstall).\n", .{cli.VERSION});
        return 0;
    }

    const prefix = resolveInstallPrefix(a, io, env) orelse {
        try err.writeAll("error: could not determine Zython install directory (set ZYTHON_HOME)\n");
        return 1;
    };
    Dir.cwd().createDirPath(io, prefix) catch {
        try err.print("error: cannot create install directory '{s}'\n", .{prefix});
        return 1;
    };

    // Clean any previous Windows backup executable.
    const old_exe = try std.fmt.allocPrint(a, "{s}/bin/{s}.old", .{ prefix, exe_name });
    Dir.cwd().deleteFile(io, old_exe) catch {};

    const pkg = try std.fmt.allocPrint(a, "zy-{s}-{s}.{s}", .{ want_ver, plat, archive_ext });
    const stage_dir = try std.fmt.allocPrint(a, "{s}/.upgrade-tmp", .{prefix});
    Dir.cwd().deleteTree(io, stage_dir) catch {};
    Dir.cwd().createDirPath(io, stage_dir) catch {
        try err.print("error: cannot create temporary directory '{s}'\n", .{stage_dir});
        return 1;
    };
    defer Dir.cwd().deleteTree(io, stage_dir) catch {};

    const archive_path = try std.fmt.allocPrint(a, "{s}/{s}", .{ stage_dir, pkg });
    const sums_path = try std.fmt.allocPrint(a, "{s}/SHA256SUMS", .{stage_dir});

    try out.print("Downloading Zython {s} ({s})...\n", .{ want_ver, plat });
    try out.flush();

    const bases = [2][]const u8{
        try std.fmt.allocPrint(a, "{s}/releases/{s}", .{ site, want_ver }),
        try std.fmt.allocPrint(a, "https://github.com/{s}/releases/download/v{s}", .{ github_repo, want_ver }),
    };
    var downloaded = false;
    for (bases) |base| {
        const pkg_url = try std.fmt.allocPrint(a, "{s}/{s}", .{ base, pkg });
        const sums_url = try std.fmt.allocPrint(a, "{s}/SHA256SUMS", .{base});
        if (fetchToFile(a, io, pkg_url, archive_path) and fetchToFile(a, io, sums_url, sums_path)) {
            downloaded = true;
            break;
        }
    }
    if (!downloaded) {
        try err.print("error: could not download {s} or SHA256SUMS\n", .{pkg});
        return 1;
    }

    const sums_txt = Dir.cwd().readFileAlloc(io, sums_path, a, .limited(256 * 1024)) catch {
        try err.writeAll("error: could not read SHA256SUMS\n");
        return 1;
    };
    const expected_sha = lookupChecksum(sums_txt, pkg) orelse {
        try err.print("error: {s} is not listed in SHA256SUMS\n", .{pkg});
        return 1;
    };
    const actual_sha = sha256FileHex(io, archive_path) catch {
        try err.print("error: could not hash downloaded archive {s}\n", .{pkg});
        return 1;
    };
    if (!std.ascii.eqlIgnoreCase(&actual_sha, expected_sha)) {
        try err.print("error: SHA-256 mismatch for {s}\n  expected: {s}\n  got:      {s}\n", .{ pkg, expected_sha, &actual_sha });
        return 1;
    }

    const extract_dir = try std.fmt.allocPrint(a, "{s}/extract", .{stage_dir});
    Dir.cwd().createDirPath(io, extract_dir) catch {
        try err.writeAll("error: could not create extraction directory\n");
        return 1;
    };
    if (!runCmd(io, &.{ "tar", "-xf", archive_path, "-C", extract_dir })) {
        try err.print("error: failed to extract {s}\n", .{pkg});
        return 1;
    }

    const new_bin = try std.fmt.allocPrint(a, "{s}/bin/{s}", .{ extract_dir, exe_name });
    const new_stdlib = try std.fmt.allocPrint(a, "{s}/stdlib", .{extract_dir});
    _ = Dir.cwd().statFile(io, new_bin, .{}) catch {
        try err.print("error: archive {s} does not contain bin/{s}\n", .{ pkg, exe_name });
        return 1;
    };

    const dest_bin_dir = try std.fmt.allocPrint(a, "{s}/bin", .{prefix});
    const dest_bin = try std.fmt.allocPrint(a, "{s}/bin/{s}", .{ prefix, exe_name });
    const dest_stdlib = try std.fmt.allocPrint(a, "{s}/stdlib", .{prefix});
    const old_stdlib = try std.fmt.allocPrint(a, "{s}/.stdlib.old", .{prefix});
    Dir.cwd().createDirPath(io, dest_bin_dir) catch {
        try err.print("error: cannot create '{s}'\n", .{dest_bin_dir});
        return 1;
    };

    // Replace stdlib/ atomically via backup swap.
    if (Dir.cwd().openDir(io, new_stdlib, .{}) catch null) |d_val| {
        var d = d_val;
        d.close(io);
        Dir.cwd().deleteTree(io, old_stdlib) catch {};
        Dir.rename(Dir.cwd(), dest_stdlib, Dir.cwd(), old_stdlib, io) catch {};
        Dir.rename(Dir.cwd(), new_stdlib, Dir.cwd(), dest_stdlib, io) catch {
            Dir.rename(Dir.cwd(), old_stdlib, Dir.cwd(), dest_stdlib, io) catch {};
            try err.print("error: could not install new stdlib into '{s}'\n", .{dest_stdlib});
            return 1;
        };
        Dir.cwd().deleteTree(io, old_stdlib) catch {};
    }

    // Replace bin/zy safely while running.
    if (comptime builtin.os.tag == .windows) {
        Dir.rename(Dir.cwd(), dest_bin, Dir.cwd(), old_exe, io) catch {};
        Dir.rename(Dir.cwd(), new_bin, Dir.cwd(), dest_bin, io) catch {
            Dir.rename(Dir.cwd(), old_exe, Dir.cwd(), dest_bin, io) catch {};
            try err.print("error: could not replace '{s}'\n", .{dest_bin});
            return 1;
        };
    } else {
        const tmp_bin = try std.fmt.allocPrint(a, "{s}/bin/.{s}.new", .{ prefix, exe_name });
        Dir.cwd().deleteFile(io, tmp_bin) catch {};
        Dir.rename(Dir.cwd(), new_bin, Dir.cwd(), tmp_bin, io) catch {
            try err.print("error: could not stage new binary in '{s}'\n", .{dest_bin_dir});
            return 1;
        };
        _ = runCmd(io, &.{ "chmod", "+x", tmp_bin });
        Dir.rename(Dir.cwd(), tmp_bin, Dir.cwd(), dest_bin, io) catch {
            Dir.cwd().deleteFile(io, tmp_bin) catch {};
            try err.print("error: could not replace '{s}'\n", .{dest_bin});
            return 1;
        };
    }

    // Copy license notices if present in the archive.
    for ([_][]const u8{ "LICENSE", "THIRD_PARTY_NOTICES.md" }) |doc| {
        const src_p = try std.fmt.allocPrint(a, "{s}/{s}", .{ extract_dir, doc });
        const dst_p = try std.fmt.allocPrint(a, "{s}/{s}", .{ prefix, doc });
        if (Dir.cwd().readFileAlloc(io, src_p, a, .limited(1 << 20))) |bytes| {
            Dir.cwd().writeFile(io, .{ .sub_path = dst_p, .data = bytes }) catch {};
        } else |_| {}
    }

    try out.print("Updated Zython: {s} -> {s} (installed in {s})\n", .{ cli.VERSION, want_ver, prefix });
    return 0;
}

test "semver parsing and comparison" {
    const a = SemVer.parse("0.1.0").?;
    const b = SemVer.parse("v0.1.1").?;
    const c = SemVer.parse("0.2.0").?;
    const d = SemVer.parse("1.0.0-rc1").?;
    try std.testing.expectEqual(std.math.Order.lt, a.order(b));
    try std.testing.expectEqual(std.math.Order.lt, b.order(c));
    try std.testing.expectEqual(std.math.Order.lt, c.order(d));
    try std.testing.expectEqual(std.math.Order.eq, a.order(SemVer.parse("0.1.0\n").?));
    try std.testing.expect(SemVer.parse("not-a-version") == null);
}

test "checksum lookup" {
    const sums =
        \\ba62426bcf9264b2a8f2ad29b352bf51872380eaeb3e9f32110b55841c3a0721  zy-0.1.0-linux-x86_64.tar.gz
        \\bc4887840824bb32b506276e5d6dc8be98305748720412c458580c31d0675816 *zy-0.1.0-windows-x86_64.zip
    ;
    try std.testing.expectEqualStrings("ba62426bcf9264b2a8f2ad29b352bf51872380eaeb3e9f32110b55841c3a0721", lookupChecksum(sums, "zy-0.1.0-linux-x86_64.tar.gz").?);
    try std.testing.expectEqualStrings("bc4887840824bb32b506276e5d6dc8be98305748720412c458580c31d0675816", lookupChecksum(sums, "zy-0.1.0-windows-x86_64.zip").?);
    try std.testing.expect(lookupChecksum(sums, "missing.tar.gz") == null);
}
