    // ── Unicode: anchos de C, UTF-16/32, dígitos ──────────────────────
    const WChar = if (@import("builtin").os.tag == .windows) u16 else u32;
    pub fn PyUnicode_AsWideChar(o: *O, w: ?[*]WChar, size: isize) callconv(.c) isize {
        const n: usize = @intCast(PyUnicode_GetLength(o));
        const out = w orelse return @intCast(n + 1);
        const k = @min(n, @as(usize, @intCast(size)));
        for (0..k) |i| out[i] = @truncate(P.strGet(o, i));
        if (k < size) out[k] = 0;
        return @intCast(k);
    }
    pub fn PyUnicode_AsWideCharString(o: *O, size: ?*isize) callconv(.c) ?[*]WChar {
        const n: usize = @intCast(PyUnicode_GetLength(o));
        const m: [*]WChar = @ptrCast(@alignCast(std.c.malloc((n + 1) * @sizeOf(WChar)) orelse return null));
        _ = PyUnicode_AsWideChar(o, m, @intCast(n + 1));
        if (size) |sz| sz.* = @intCast(n);
        return m;
    }
    fn fromCodepoints(comptime T: type, data: [*]const T, n: usize, swap: bool) ?*O {
        var out: std.ArrayListUnmanaged(u8) = .empty;
        defer out.deinit(P.A);
        var i: usize = 0;
        while (i < n) : (i += 1) {
            var c: u32 = if (swap) @byteSwap(data[i]) else data[i];
            // UTF-16: un par de sustitutos es un carácter.
            if (T == u16 and c >= 0xD800 and c < 0xDC00 and i + 1 < n) {
                const lo: u32 = if (swap) @byteSwap(data[i + 1]) else data[i + 1];
                if (lo >= 0xDC00 and lo < 0xE000) {
                    c = 0x10000 + ((c - 0xD800) << 10) + (lo - 0xDC00);
                    i += 1;
                }
            }
            var buf: [4]u8 = undefined;
            const k = std.unicode.utf8Encode(@intCast(@min(c, 0x10FFFF)), &buf) catch 0;
            out.appendSlice(P.A, buf[0..k]) catch return null;
        }
        return P.newStr(out.items);
    }
    pub fn PyUnicode_FromWideChar(w: [*]const WChar, size: isize) callconv(.c) ?*O {
        var n: usize = 0;
        if (size < 0) {
            while (w[n] != 0) n += 1;
        } else n = @intCast(size);
        return fromCodepoints(WChar, w, n, false);
    }
    fn decodeWide(comptime T: type, s: [*]const u8, size: isize, order: ?*c_int) ?*O {
        const nb: usize = @intCast(size);
        var p = s;
        var n = nb / @sizeOf(T);
        var little = @import("builtin").cpu.arch.endian() == .little;
        if (order) |o| {
            if (o.* < 0) little = true else if (o.* > 0) little = false;
        }
        // Marca de orden de bytes al principio.
        if (n > 0) {
            const bom = std.mem.readInt(T, p[0..@sizeOf(T)], .little);
            if (bom == 0xFEFF or bom == @as(T, @truncate(@as(u32, 0xFFFE) << (if (T == u16) 0 else 16)))) {
                little = bom == 0xFEFF;
                p += @sizeOf(T);
                n -= 1;
            }
        }
        const tmp = P.A.alloc(T, n) catch return null;
        defer P.A.free(tmp);
        for (0..n) |i| tmp[i] = std.mem.readInt(T, p[i * @sizeOf(T) ..][0..@sizeOf(T)], if (little) .little else .big);
        return fromCodepoints(T, tmp.ptr, n, false);
    }
    pub fn PyUnicode_DecodeUTF16(s: [*]const u8, size: isize, errors: ?[*:0]const u8, order: ?*c_int) callconv(.c) ?*O {
        _ = errors;
        return decodeWide(u16, s, size, order);
    }
    pub fn PyUnicode_DecodeUTF32(s: [*]const u8, size: isize, errors: ?[*:0]const u8, order: ?*c_int) callconv(.c) ?*O {
        _ = errors;
        return decodeWide(u32, s, size, order);
    }
    /// El cero de cada bloque de dígitos decimales (categoría Nd) de Unicode.
    const nd_zeros = [_]u32{ 0x30, 0x660, 0x6F0, 0x7C0, 0x966, 0x9E6, 0xA66, 0xAE6, 0xB66, 0xBE6, 0xC66, 0xCE6, 0xD66, 0xDE6, 0xE50, 0xED0, 0xF20, 0x1040, 0x1090, 0x17E0, 0x1810, 0x1946, 0x19D0, 0x1A80, 0x1A90, 0x1B50, 0x1BB0, 0x1C40, 0x1C50, 0xA620, 0xA8D0, 0xA900, 0xA9D0, 0xA9F0, 0xAA50, 0xABF0, 0xFF10, 0x104A0, 0x10D30, 0x11066, 0x110F0, 0x11136, 0x111D0, 0x112F0, 0x11450, 0x114D0, 0x11650, 0x116C0, 0x11730, 0x118E0, 0x11950, 0x11C50, 0x11D50, 0x11DA0, 0x16A60, 0x16AC0, 0x16B50, 0x1D7CE, 0x1D7D8, 0x1D7E2, 0x1D7EC, 0x1D7F6, 0x1E140, 0x1E2F0, 0x1E950, 0x1FBF0 };
    pub fn _PyUnicode_ToDecimalDigit(c: u32) callconv(.c) c_int {
        for (nd_zeros) |z| if (c >= z and c < z + 10) return @intCast(c - z);
        return -1;
    }
    pub fn _PyUnicode_IsDecimalDigit(c: u32) callconv(.c) c_int {
        return @intFromBool(_PyUnicode_ToDecimalDigit(c) >= 0);
    }
    pub fn _PyUnicode_ToDigit(c: u32) callconv(.c) c_int {
        const d = _PyUnicode_ToDecimalDigit(c);
        if (d >= 0) return d;
        return switch (c) {
            0xB2 => 2,
            0xB3 => 3,
            0xB9 => 1,
            0x2070 => 0,
            0x2074...0x2079 => @intCast(c - 0x2070),
            0x2080...0x2089 => @intCast(c - 0x2080),
            0x2460...0x2468 => @intCast(c - 0x245F),
            0x2474...0x247C => @intCast(c - 0x2473),
            0x2488...0x2490 => @intCast(c - 0x2487),
            0x24F5...0x24FD => @intCast(c - 0x24F4),
            0x24EA, 0x24FF => 0,
            0x2776...0x277E => @intCast(c - 0x2775),
            0x2780...0x2788 => @intCast(c - 0x277F),
            0x278A...0x2792 => @intCast(c - 0x2789),
            else => -1,
        };
    }
    pub fn _PyUnicode_IsDigit(c: u32) callconv(.c) c_int {
        return @intFromBool(_PyUnicode_ToDigit(c) >= 0);
    }
    pub fn _PyUnicode_ToNumeric(c: u32) callconv(.c) f64 {
        const d = _PyUnicode_ToDigit(c);
        if (d >= 0) return @floatFromInt(d);
        return switch (c) {
            0xBC => 0.25,
            0xBD => 0.5,
            0xBE => 0.75,
            0x2150 => 1.0 / 7.0,
            0x2151 => 1.0 / 9.0,
            0x2152 => 0.1,
            0x2153 => 1.0 / 3.0,
            0x2154 => 2.0 / 3.0,
            0x2155 => 0.2,
            0x215B => 0.125,
            0x2160...0x2169 => @floatFromInt(c - 0x215F),
            0x2170...0x2179 => @floatFromInt(c - 0x216F),
            0x216A => 11,
            0x216B => 12,
            0x216C => 50,
            0x216D => 100,
            0x216E => 500,
            0x216F => 1000,
            0x2469...0x2473 => @floatFromInt(c - 0x245F),
            0x3007 => 0,
            0x4E00 => 1,
            0x4E8C => 2,
            0x4E09 => 3,
            0x56DB => 4,
            0x4E94 => 5,
            0x516D => 6,
            0x4E03 => 7,
            0x516B => 8,
            0x4E5D => 9,
            0x5341 => 10,
            else => -1.0,
        };
    }
    pub fn _PyUnicode_IsNumeric(c: u32) callconv(.c) c_int {
        return @intFromBool(_PyUnicode_ToNumeric(c) != -1.0);
    }
    pub fn _PyUnicode_IsWhitespace(c: u32) callconv(.c) c_int {
        return @intFromBool(switch (c) {
            0x09...0x0D, 0x1C...0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000 => true,
            else => false,
        });
    }

