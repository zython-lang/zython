// ---- runtime/21_copy_secrets_logging_hashlib.zig ----
// `secrets` uses a CSPRNG seeded from the kernel (/dev/urandom).
var __zy_csprng_state: ?std.Random.DefaultCsprng = null;
fn __zy_csprng() std.Random {
    if (__zy_csprng_state == null) {
        var seed: [std.Random.DefaultCsprng.secret_seed_length]u8 = undefined;
        // En WebAssembly no hay /dev/urandom: WASI da los bytes (en el
        // navegador, `crypto.getRandomValues`).
        const f = if (__zy_is_wasm) null else std.c.fopen("/dev/urandom", "rb");
        if (__zy_is_wasm) {
            _ = std.os.wasi.random_get(&seed, seed.len);
        } else if (f) |fh| {
            _ = __zy_c_fread(&seed, 1, seed.len, @ptrCast(fh));
            _ = std.c.fclose(fh);
        } else {
            @memset(&seed, 0);
            std.mem.writeInt(i64, seed[0..8], __zy_now_ns(false), .little);
        }
        __zy_csprng_state = std.Random.DefaultCsprng.init(seed);
    }
    return __zy_csprng_state.?.random();
}
fn __zy_secrets_randbelow(n: i64) ZyInt {
    if (n <= 0) @panic("ValueError: Upper bound must be positive.");
    return ZyInt.fromI64(__zy_csprng().intRangeLessThan(i64, 0, n));
}
fn __zy_secrets_token_hex(n: i64) []const u8 {
    const count: usize = if (n <= 0) 32 else @intCast(n);
    const raw = __zy_str_alloc().alloc(u8, count) catch return "";
    __zy_csprng().bytes(raw);
    const out = __zy_str_alloc().alloc(u8, count * 2) catch return "";
    const digits = "0123456789abcdef";
    for (raw, 0..) |b, i| {
        out[i * 2] = digits[b >> 4];
        out[i * 2 + 1] = digits[b & 0x0f];
    }
    return out;
}
fn __zy_secrets_choice(xs: anytype) __zy_ElemOf(@TypeOf(xs)) {
    const s = __zy_as_slice(xs);
    if (s.len == 0) @panic("IndexError: Cannot choose from an empty sequence");
    return s[__zy_csprng().intRangeLessThan(usize, 0, s.len)];
}

// logging: the root logger writes "LEVEL:root:message" to stderr, and
// messages below the threshold (WARNING by default) are dropped.
var __zy_log_level: i64 = 30;
// As in Python, basicConfig() only configures the root logger while it
// has no handler: once something has been logged it is a no-op.
var __zy_log_configured: bool = false;
fn __zy_logging_basicConfig(level: i64) void {
    if (__zy_log_configured) return;
    __zy_log_configured = true;
    __zy_log_level = if (level == 0) 30 else level;
}
fn __zy_log_emit(level: i64, name: []const u8, msg: []const u8) void {
    if (level < __zy_log_level) return;
    __zy_log_configured = true;
    __zy_write_stderr(name);
    __zy_write_stderr(":root:");
    __zy_write_stderr(msg);
    __zy_write_stderr("\n");
}
fn __zy_logging_debug(msg: []const u8) void { __zy_log_emit(10, "DEBUG", msg); }
fn __zy_logging_info(msg: []const u8) void { __zy_log_emit(20, "INFO", msg); }
fn __zy_logging_warning(msg: []const u8) void { __zy_log_emit(30, "WARNING", msg); }
fn __zy_logging_error(msg: []const u8) void { __zy_log_emit(40, "ERROR", msg); }
fn __zy_logging_critical(msg: []const u8) void { __zy_log_emit(50, "CRITICAL", msg); }

// subprocess: the shell-based subset (`call` and `getoutput`). These libc
// entry points are not in std.c, so bind them directly.
const __zy_c_system = @extern(*const fn ([*:0]const u8) callconv(.c) c_int, .{ .name = "system" });
const __zy_c_popen = @extern(*const fn ([*:0]const u8, [*:0]const u8) callconv(.c) ?*anyopaque, .{ .name = "popen" });
const __zy_c_pclose = @extern(*const fn (?*anyopaque) callconv(.c) c_int, .{ .name = "pclose" });
const __zy_c_fread = @extern(*const fn ([*]u8, usize, usize, ?*anyopaque) callconv(.c) usize, .{ .name = "fread" });
const __zy_c_ftell = @extern(*const fn (?*anyopaque) callconv(.c) c_long, .{ .name = "ftell" });
const __zy_c_fseek = @extern(*const fn (?*anyopaque, c_long, c_int) callconv(.c) c_int, .{ .name = "fseek" });
const __zy_c_fileno = @extern(*const fn (?*anyopaque) callconv(.c) c_int, .{ .name = "fileno" });
// El errno de la última llamada a libc, para dar el mismo mensaje que Python.
fn __zy_c_errno() i32 {
    return @intFromEnum(std.posix.errno(@as(isize, -1)));
}
fn __zy_subprocess_getoutput(cmd: []const u8) []const u8 {
    const z = __zy_str_alloc().dupeZ(u8, cmd) catch return "";
    const f = __zy_c_popen(z.ptr, "r") orelse return "";
    defer _ = __zy_c_pclose(f);
    var out = std.ArrayList(u8).empty;
    var buf: [4096]u8 = undefined;
    while (true) {
        const n = __zy_c_fread(&buf, 1, buf.len, f);
        if (n == 0) break;
        out.appendSlice(__zy_str_alloc(), buf[0..n]) catch break;
    }
    // Python's getoutput strips one trailing newline.
    var items = out.items;
    if (items.len > 0 and items[items.len - 1] == '\n') items = items[0 .. items.len - 1];
    return items;
}

// hashlib: one state per algorithm, kept in a tagged union so the same
// object works for every algorithm, as in Python (CPython's
// `algorithms_guaranteed`: md5, sha1, sha224/256/384/512, sha3_*, shake_*,
// blake2b/blake2s).
// El estado va detrás de un puntero: una copia del objeto (un valor
// dinámico, un argumento) es el mismo hash, y `update` lo cambia para todos.
const __ZyHashSt = union(enum) {
    md5: std.crypto.hash.Md5,
    sha1: std.crypto.hash.Sha1,
    sha224: std.crypto.hash.sha2.Sha224,
    sha256: std.crypto.hash.sha2.Sha256,
    sha384: std.crypto.hash.sha2.Sha384,
    sha512: std.crypto.hash.sha2.Sha512,
    sha3_224: std.crypto.hash.sha3.Sha3_224,
    sha3_256: std.crypto.hash.sha3.Sha3_256,
    sha3_384: std.crypto.hash.sha3.Sha3_384,
    sha3_512: std.crypto.hash.sha3.Sha3_512,
    shake_128: std.crypto.hash.sha3.Shake128,
    shake_256: std.crypto.hash.sha3.Shake256,
    blake2b: std.crypto.hash.blake2.Blake2b512,
    blake2s: std.crypto.hash.blake2.Blake2s256,
};
const __ZyHashS = struct {
    st: __ZyHashSt,
    /// The digest's length in bytes (blake2's is chosen; shake has none).
    size: usize,
};
const __ZyHash = struct {
    pub const __zy_pytype = "HASH";
    pub const __zy_typename = "<class '_hashlib.HASH'>";
    p: *__ZyHashS,
};
fn __zy_hash_new(st: __ZyHashSt, size: usize, data: anytype) __ZyHash {
    const p = __zy_coll_alloc().create(__ZyHashS) catch @panic("MemoryError");
    p.* = .{ .st = st, .size = size };
    const h = __ZyHash{ .p = p };
    __zy_hash_update(h, data);
    return h;
}
/// `hashlib.sha256(data=b'', *, usedforsecurity=True, string=None)`:
/// `string` is CPython's old name of `data` (never both). `usedforsecurity`
/// only matters to a FIPS build of OpenSSL, which restricts the algorithms
/// it allows; CPython elsewhere takes it and does nothing else with it.
fn __zy_hash_ctor_try(st: __ZyHashSt, size: usize, data: anytype, string: anytype) __zy_RErr!__ZyHash {
    const has_data = __zy_hash_given(data);
    const has_string = __zy_hash_given(string);
    if (has_data and has_string) return __zy_raise(__ZY_TYPE_ERROR, "'data' and 'string' are mutually exclusive and support for 'string' keyword parameter is slated for removal in a future version.");
    const h = __zy_hash_new(st, size, "");
    if (comptime @TypeOf(string) != @TypeOf(null)) if (has_string) __zy_hash_update(h, string);
    if (comptime @TypeOf(data) != @TypeOf(null)) if (has_data) __zy_hash_update(h, data);
    return h;
}
/// Whether an argument left as None (its default, or none of a `**d`) was
/// given.
fn __zy_hash_given(x: anytype) bool {
    const T = @TypeOf(x);
    if (comptime T == @TypeOf(null)) return false;
    if (comptime T == ZyAny) return x != .none;
    return true;
}
fn __zy_hashlib_md5_try(data: anytype, usedforsecurity: anytype, string: anytype) __zy_RErr!__ZyHash {
    _ = usedforsecurity;
    return __zy_hash_ctor_try(.{ .md5 = .init(.{}) }, 16, data, string);
}
fn __zy_hashlib_md5(data: anytype, usedforsecurity: anytype, string: anytype) __ZyHash {
    return __zy_hashlib_md5_try(data, usedforsecurity, string) catch __zy_unhandled();
}
fn __zy_hashlib_sha1_try(data: anytype, usedforsecurity: anytype, string: anytype) __zy_RErr!__ZyHash {
    _ = usedforsecurity;
    return __zy_hash_ctor_try(.{ .sha1 = .init(.{}) }, 20, data, string);
}
fn __zy_hashlib_sha1(data: anytype, usedforsecurity: anytype, string: anytype) __ZyHash {
    return __zy_hashlib_sha1_try(data, usedforsecurity, string) catch __zy_unhandled();
}
fn __zy_hashlib_sha224_try(data: anytype, usedforsecurity: anytype, string: anytype) __zy_RErr!__ZyHash {
    _ = usedforsecurity;
    return __zy_hash_ctor_try(.{ .sha224 = .init(.{}) }, 28, data, string);
}
fn __zy_hashlib_sha224(data: anytype, usedforsecurity: anytype, string: anytype) __ZyHash {
    return __zy_hashlib_sha224_try(data, usedforsecurity, string) catch __zy_unhandled();
}
fn __zy_hashlib_sha256_try(data: anytype, usedforsecurity: anytype, string: anytype) __zy_RErr!__ZyHash {
    _ = usedforsecurity;
    return __zy_hash_ctor_try(.{ .sha256 = .init(.{}) }, 32, data, string);
}
fn __zy_hashlib_sha256(data: anytype, usedforsecurity: anytype, string: anytype) __ZyHash {
    return __zy_hashlib_sha256_try(data, usedforsecurity, string) catch __zy_unhandled();
}
fn __zy_hashlib_sha384_try(data: anytype, usedforsecurity: anytype, string: anytype) __zy_RErr!__ZyHash {
    _ = usedforsecurity;
    return __zy_hash_ctor_try(.{ .sha384 = .init(.{}) }, 48, data, string);
}
fn __zy_hashlib_sha384(data: anytype, usedforsecurity: anytype, string: anytype) __ZyHash {
    return __zy_hashlib_sha384_try(data, usedforsecurity, string) catch __zy_unhandled();
}
fn __zy_hashlib_sha512_try(data: anytype, usedforsecurity: anytype, string: anytype) __zy_RErr!__ZyHash {
    _ = usedforsecurity;
    return __zy_hash_ctor_try(.{ .sha512 = .init(.{}) }, 64, data, string);
}
fn __zy_hashlib_sha512(data: anytype, usedforsecurity: anytype, string: anytype) __ZyHash {
    return __zy_hashlib_sha512_try(data, usedforsecurity, string) catch __zy_unhandled();
}
fn __zy_hashlib_sha3_224_try(data: anytype, usedforsecurity: anytype, string: anytype) __zy_RErr!__ZyHash {
    _ = usedforsecurity;
    return __zy_hash_ctor_try(.{ .sha3_224 = .init(.{}) }, 28, data, string);
}
fn __zy_hashlib_sha3_224(data: anytype, usedforsecurity: anytype, string: anytype) __ZyHash {
    return __zy_hashlib_sha3_224_try(data, usedforsecurity, string) catch __zy_unhandled();
}
fn __zy_hashlib_sha3_256_try(data: anytype, usedforsecurity: anytype, string: anytype) __zy_RErr!__ZyHash {
    _ = usedforsecurity;
    return __zy_hash_ctor_try(.{ .sha3_256 = .init(.{}) }, 32, data, string);
}
fn __zy_hashlib_sha3_256(data: anytype, usedforsecurity: anytype, string: anytype) __ZyHash {
    return __zy_hashlib_sha3_256_try(data, usedforsecurity, string) catch __zy_unhandled();
}
fn __zy_hashlib_sha3_384_try(data: anytype, usedforsecurity: anytype, string: anytype) __zy_RErr!__ZyHash {
    _ = usedforsecurity;
    return __zy_hash_ctor_try(.{ .sha3_384 = .init(.{}) }, 48, data, string);
}
fn __zy_hashlib_sha3_384(data: anytype, usedforsecurity: anytype, string: anytype) __ZyHash {
    return __zy_hashlib_sha3_384_try(data, usedforsecurity, string) catch __zy_unhandled();
}
fn __zy_hashlib_sha3_512_try(data: anytype, usedforsecurity: anytype, string: anytype) __zy_RErr!__ZyHash {
    _ = usedforsecurity;
    return __zy_hash_ctor_try(.{ .sha3_512 = .init(.{}) }, 64, data, string);
}
fn __zy_hashlib_sha3_512(data: anytype, usedforsecurity: anytype, string: anytype) __ZyHash {
    return __zy_hashlib_sha3_512_try(data, usedforsecurity, string) catch __zy_unhandled();
}
fn __zy_hashlib_shake_128_try(data: anytype, usedforsecurity: anytype, string: anytype) __zy_RErr!__ZyHash {
    _ = usedforsecurity;
    return __zy_hash_ctor_try(.{ .shake_128 = .init(.{}) }, 0, data, string);
}
fn __zy_hashlib_shake_128(data: anytype, usedforsecurity: anytype, string: anytype) __ZyHash {
    return __zy_hashlib_shake_128_try(data, usedforsecurity, string) catch __zy_unhandled();
}
fn __zy_hashlib_shake_256_try(data: anytype, usedforsecurity: anytype, string: anytype) __zy_RErr!__ZyHash {
    _ = usedforsecurity;
    return __zy_hash_ctor_try(.{ .shake_256 = .init(.{}) }, 0, data, string);
}
fn __zy_hashlib_shake_256(data: anytype, usedforsecurity: anytype, string: anytype) __ZyHash {
    return __zy_hashlib_shake_256_try(data, usedforsecurity, string) catch __zy_unhandled();
}
/// `blake2b(data, *, digest_size=64, key=b'', salt=b'', person=b'',
/// usedforsecurity=True, string=None)` (`blake2s`: 32, salt and person of
/// 8): CPython's checks and messages. (The tree-hashing parameters,
/// `fanout` to `last_node`, are not taken.)
fn __zy_hash_blake2_try(comptime big: bool, data: anytype, digest_size: anytype, key_in: anytype, salt_in: anytype, person_in: anytype, string: anytype) __zy_RErr!__ZyHash {
    const name = if (big) "Blake2b" else "Blake2s";
    const max: i64 = if (big) 64 else 32;
    const ps = if (big) 16 else 8;
    const n: i64 = if (comptime @TypeOf(digest_size) == @TypeOf(null))
        max
    else if (comptime @TypeOf(digest_size) == ZyAny)
        (if (digest_size == .none) max else digest_size.asI64())
    else
        __zy_i64_of(digest_size);
    if (n < 1 or n > max) return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "digest_size for {s} must be between 1 and {d} bytes, here it is {d}", .{ name, max, n }) catch "digest_size");
    const key = __zy_bytes_of(key_in);
    const salt = __zy_bytes_of(salt_in);
    const person = __zy_bytes_of(person_in);
    if (key.len > max) return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "maximum key length is {d} bytes", .{max}) catch "key");
    if (salt.len > ps) return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "maximum salt length is {d} bytes", .{ps}) catch "salt");
    if (person.len > ps) return __zy_raise(__ZY_VALUE_ERROR, std.fmt.allocPrint(__zy_str_alloc(), "maximum person length is {d} bytes", .{ps}) catch "person");
    var sa = [_]u8{0} ** ps;
    @memcpy(sa[0..salt.len], salt);
    var pe = [_]u8{0} ** ps;
    @memcpy(pe[0..person.len], person);
    const k: ?[]const u8 = if (key.len > 0) key else null;
    const bits = @as(usize, @intCast(n)) * 8;
    const st: __ZyHashSt = if (big)
        .{ .blake2b = std.crypto.hash.blake2.Blake2b512.init(.{ .key = k, .salt = sa, .context = pe, .expected_out_bits = bits }) }
    else
        .{ .blake2s = std.crypto.hash.blake2.Blake2s256.init(.{ .key = k, .salt = sa, .context = pe, .expected_out_bits = bits }) };
    return __zy_hash_ctor_try(st, @intCast(n), data, string);
}
fn __zy_hashlib_blake2b_try(data: anytype, digest_size: anytype, key: anytype, salt: anytype, person: anytype, usedforsecurity: anytype, string: anytype) __zy_RErr!__ZyHash {
    _ = usedforsecurity;
    return __zy_hash_blake2_try(true, data, digest_size, key, salt, person, string);
}
fn __zy_hashlib_blake2b(data: anytype, digest_size: anytype, key: anytype, salt: anytype, person: anytype, usedforsecurity: anytype, string: anytype) __ZyHash {
    return __zy_hashlib_blake2b_try(data, digest_size, key, salt, person, usedforsecurity, string) catch __zy_unhandled();
}
fn __zy_hashlib_blake2s_try(data: anytype, digest_size: anytype, key: anytype, salt: anytype, person: anytype, usedforsecurity: anytype, string: anytype) __zy_RErr!__ZyHash {
    _ = usedforsecurity;
    return __zy_hash_blake2_try(false, data, digest_size, key, salt, person, string);
}
fn __zy_hashlib_blake2s(data: anytype, digest_size: anytype, key: anytype, salt: anytype, person: anytype, usedforsecurity: anytype, string: anytype) __ZyHash {
    return __zy_hashlib_blake2s_try(data, digest_size, key, salt, person, usedforsecurity, string) catch __zy_unhandled();
}
fn __zy_hash_update(h: __ZyHash, data_in: anytype) void {
    const data = __zy_bytes_of(data_in);
    switch (h.p.st) {
        inline else => |*x| x.update(data),
    }
}
fn __zy_hash_digest_size(h: __ZyHash) ZyInt {
    return ZyInt.fromI64(@intCast(h.p.size));
}
fn __zy_hash_is_shake(h: __ZyHash) bool {
    return h.p.st == .shake_128 or h.p.st == .shake_256;
}
/// The digest, `n` bytes of it for shake (without consuming the state: it
/// works on a copy).
fn __zy_hash_final(h: __ZyHash, n: usize) []u8 {
    var m = h.p.*;
    switch (m.st) {
        .shake_128, .shake_256 => {
            const out = __zy_str_alloc().alloc(u8, n) catch @panic("MemoryError");
            switch (m.st) {
                .shake_128 => |*x| x.squeeze(out),
                .shake_256 => |*x| x.squeeze(out),
                else => unreachable,
            }
            return out;
        },
        .blake2b => |*x| {
            var buf: [64]u8 = undefined;
            x.final(&buf);
            return __zy_str_alloc().dupe(u8, buf[0..m.size]) catch @panic("MemoryError");
        },
        .blake2s => |*x| {
            var buf: [32]u8 = undefined;
            x.final(&buf);
            return __zy_str_alloc().dupe(u8, buf[0..m.size]) catch @panic("MemoryError");
        },
        inline else => |*x| {
            var buf: [@TypeOf(x.*).digest_length]u8 = undefined;
            x.final(&buf);
            return __zy_str_alloc().dupe(u8, &buf) catch @panic("MemoryError");
        },
    }
}
/// The length `h.digest(n)` asks: shake's must be given, the others take
/// none (CPython's TypeErrors).
fn __zy_hash_len_try(h: __ZyHash, n: anytype, comptime meth: []const u8) __zy_RErr!usize {
    const given = comptime @TypeOf(n) != @TypeOf(null);
    if (__zy_hash_is_shake(h)) {
        if (!given) return __zy_raise(__ZY_TYPE_ERROR, meth ++ "() missing required argument 'length' (pos 1)");
        const k = __zy_i64_of(n);
        if (k < 0) return __zy_raise(__ZY_VALUE_ERROR, "negative digest length");
        return @intCast(k);
    }
    if (given) return __zy_raise(__ZY_TYPE_ERROR, "HASH." ++ meth ++ "() takes no arguments (1 given)");
    return h.p.size;
}
/// `h.digest()` / `h.digest(n)` (shake): los bytes del resumen.
fn __zy_hash_digest_try(h: __ZyHash, n: anytype) __zy_RErr!ZyBytes {
    return ZyBytes.fromSlice(__zy_hash_final(h, try __zy_hash_len_try(h, n, "digest")));
}
fn __zy_hash_digest(h: __ZyHash, n: anytype) ZyBytes {
    return __zy_hash_digest_try(h, n) catch __zy_unhandled();
}
/// `h.copy()`: otro objeto con el mismo estado.
fn __zy_hash_copy(h: __ZyHash) __ZyHash {
    const p = __zy_coll_alloc().create(__ZyHashS) catch @panic("MemoryError");
    p.* = h.p.*;
    return .{ .p = p };
}
fn __zy_hash_name(h: __ZyHash) []const u8 {
    return @tagName(h.p.st);
}
fn __zy_hash_block_size(h: __ZyHash) ZyInt {
    return ZyInt.fromI64(switch (h.p.st) {
        .md5, .sha1, .sha224, .sha256, .blake2s => 64,
        .sha384, .sha512, .blake2b => 128,
        .sha3_224 => 144,
        .sha3_256, .shake_256 => 136,
        .sha3_384 => 104,
        .sha3_512 => 72,
        .shake_128 => 168,
    });
}
fn __zy_hash_hexdigest_try(h: __ZyHash, n: anytype) __zy_RErr![]const u8 {
    const d = __zy_hash_final(h, try __zy_hash_len_try(h, n, "hexdigest"));
    const out = __zy_str_alloc().alloc(u8, d.len * 2) catch return "";
    const digits = "0123456789abcdef";
    for (d, 0..) |b, i| {
        out[i * 2] = digits[b >> 4];
        out[i * 2 + 1] = digits[b & 0x0f];
    }
    return out;
}
fn __zy_hash_hexdigest(h: __ZyHash, n: anytype) []const u8 {
    return __zy_hash_hexdigest_try(h, n) catch __zy_unhandled();
}

