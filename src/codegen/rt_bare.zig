// ---- rt_bare.zig: `bare`, what only code without an operating system does ----
//
// `bare.mem` reads and writes memory as the hardware sees it (volatile: every
// access happens, in order, with its exact width), `bare.cpu` the processor's
// own instructions and registers, `bare.atomic` atomic operations with their
// memory order. Addresses are integers; `Ptr` values work too.

inline fn __zy_bare_addr(a: anytype) usize {
    const A = @TypeOf(a);
    if (comptime @typeInfo(A) == .@"struct" and @hasDecl(A, "__zy_is_ptr")) return @intFromPtr(a.p);
    if (comptime A == ZyInt) return @bitCast(a.toI64());
    if (comptime A == usize) return a;
    if (comptime @typeInfo(A) == .int and @typeInfo(A).int.signedness == .unsigned) return @intCast(a);
    return @bitCast(@as(i64, @intCast(a)));
}
inline fn __zy_bare_word(comptime T: type, v: anytype) T {
    const V = @TypeOf(v);
    if (comptime V == bool) return @intFromBool(v);
    const U = std.meta.Int(.unsigned, @bitSizeOf(T));
    if (comptime V == ZyInt) return @bitCast(@as(U, @truncate(@as(u64, @bitCast(v.toI64())))));
    if (comptime @typeInfo(V) == .int and @typeInfo(V).int.signedness == .unsigned and @typeInfo(V).int.bits == 64) {
        return @bitCast(@as(U, @truncate(v)));
    }
    const w: i64 = @intCast(v);
    return @bitCast(@as(U, @truncate(@as(u64, @bitCast(w)))));
}

// ---- bare.mem ----
fn __zy_bare_mem_read8(a: anytype) ZyInt {
    return ZyInt.fromI64(@as(*volatile u8, @ptrFromInt(__zy_bare_addr(a))).*);
}
fn __zy_bare_mem_read16(a: anytype) ZyInt {
    return ZyInt.fromI64(@as(*align(1) volatile u16, @ptrFromInt(__zy_bare_addr(a))).*);
}
fn __zy_bare_mem_read32(a: anytype) ZyInt {
    return ZyInt.fromI64(@as(*align(1) volatile u32, @ptrFromInt(__zy_bare_addr(a))).*);
}
fn __zy_bare_mem_read64(a: anytype) ZyInt {
    return ZyInt.fromI64(@bitCast(@as(*align(1) volatile u64, @ptrFromInt(__zy_bare_addr(a))).*));
}
fn __zy_bare_mem_write8(a: anytype, v: anytype) void {
    @as(*volatile u8, @ptrFromInt(__zy_bare_addr(a))).* = __zy_bare_word(u8, v);
}
fn __zy_bare_mem_write16(a: anytype, v: anytype) void {
    @as(*align(1) volatile u16, @ptrFromInt(__zy_bare_addr(a))).* = __zy_bare_word(u16, v);
}
fn __zy_bare_mem_write32(a: anytype, v: anytype) void {
    @as(*align(1) volatile u32, @ptrFromInt(__zy_bare_addr(a))).* = __zy_bare_word(u32, v);
}
fn __zy_bare_mem_write64(a: anytype, v: anytype) void {
    @as(*align(1) volatile u64, @ptrFromInt(__zy_bare_addr(a))).* = __zy_bare_word(u64, v);
}
/// Strictly naturally aligned MMIO accessors (for PCIe/APIC/xHCI/NVMe/IOMMU
/// registers that require a single atomic bus transaction).
fn __zy_bare_mem_mmio_read8(a: anytype) ZyInt {
    return ZyInt.fromI64(@as(*volatile u8, @ptrFromInt(__zy_bare_addr(a))).*);
}
fn __zy_bare_mem_mmio_read16(a: anytype) ZyInt {
    return ZyInt.fromI64(@as(*volatile u16, @ptrFromInt(__zy_bare_addr(a))).*);
}
fn __zy_bare_mem_mmio_read32(a: anytype) ZyInt {
    return ZyInt.fromI64(@as(*volatile u32, @ptrFromInt(__zy_bare_addr(a))).*);
}
fn __zy_bare_mem_mmio_read64(a: anytype) ZyInt {
    return ZyInt.fromI64(@bitCast(@as(*volatile u64, @ptrFromInt(__zy_bare_addr(a))).*));
}
fn __zy_bare_mem_mmio_write8(a: anytype, v: anytype) void {
    @as(*volatile u8, @ptrFromInt(__zy_bare_addr(a))).* = __zy_bare_word(u8, v);
}
fn __zy_bare_mem_mmio_write16(a: anytype, v: anytype) void {
    @as(*volatile u16, @ptrFromInt(__zy_bare_addr(a))).* = __zy_bare_word(u16, v);
}
fn __zy_bare_mem_mmio_write32(a: anytype, v: anytype) void {
    @as(*volatile u32, @ptrFromInt(__zy_bare_addr(a))).* = __zy_bare_word(u32, v);
}
fn __zy_bare_mem_mmio_write64(a: anytype, v: anytype) void {
    @as(*volatile u64, @ptrFromInt(__zy_bare_addr(a))).* = __zy_bare_word(u64, v);
}
/// `copy(dst, src, n)`: n bytes, overlap-safe, without the runtime.
fn __zy_bare_mem_copy(dst: anytype, src: anytype, n: anytype) void {
    const len: usize = @intCast(__zy_i64(n));
    if (len == 0) return;
    const da = __zy_bare_addr(dst);
    const sa = __zy_bare_addr(src);
    if (da == sa) return;
    const d: [*]u8 = @ptrFromInt(da);
    const s: [*]const u8 = @ptrFromInt(sa);
    if (da > sa and da < sa + len) {
        var i: usize = len;
        while (i > 0) {
            i -= 1;
            d[i] = s[i];
        }
    } else {
        @memcpy(d[0..len], s[0..len]);
    }
}
/// `fill(dst, byte, n)`.
fn __zy_bare_mem_fill(dst: anytype, b: anytype, n: anytype) void {
    const len: usize = @intCast(__zy_i64(n));
    if (len == 0) return;
    const d: [*]u8 = @ptrFromInt(__zy_bare_addr(dst));
    @memset(d[0..len], __zy_bare_word(u8, b));
}
/// `fill32(dst, val32, count)`: fast 32-bit word fill (framebuffer, tables).
fn __zy_bare_mem_fill32(dst: anytype, val: anytype, count: anytype) void {
    const cnt: usize = @intCast(__zy_i64(count));
    if (cnt == 0) return;
    const d: [*]align(1) u32 = @ptrFromInt(__zy_bare_addr(dst));
    @memset(d[0..cnt], __zy_bare_word(u32, val));
}
/// `copy32(dst, src, count)`: fast 32-bit word copy (framebuffer blits).
fn __zy_bare_mem_copy32(dst: anytype, src: anytype, count: anytype) void {
    const cnt: usize = @intCast(__zy_i64(count));
    if (cnt == 0) return;
    const da = __zy_bare_addr(dst);
    const sa = __zy_bare_addr(src);
    if (da == sa) return;
    const d: [*]align(1) u32 = @ptrFromInt(da);
    const s: [*]align(1) const u32 = @ptrFromInt(sa);
    if (da > sa and da < sa + cnt * 4) {
        var i: usize = cnt;
        while (i > 0) {
            i -= 1;
            d[i] = s[i];
        }
    } else {
        @memcpy(d[0..cnt], s[0..cnt]);
    }
}
/// `zero(dst, n)`: zero n bytes.
fn __zy_bare_mem_zero(dst: anytype, n: anytype) void {
    const len: usize = @intCast(__zy_i64(n));
    if (len == 0) return;
    const d: [*]u8 = @ptrFromInt(__zy_bare_addr(dst));
    @memset(d[0..len], 0);
}
/// `cmp(a, b, n)`: lexicographical byte comparison (-1, 0, 1).
fn __zy_bare_mem_cmp(a: anytype, b: anytype, n: anytype) ZyInt {
    const len: usize = @intCast(__zy_i64(n));
    if (len == 0) return ZyInt.fromI64(0);
    const pa: [*]const u8 = @ptrFromInt(__zy_bare_addr(a));
    const pb: [*]const u8 = @ptrFromInt(__zy_bare_addr(b));
    return ZyInt.fromI64(switch (std.mem.order(u8, pa[0..len], pb[0..len])) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    });
}
/// `str_addr(s)`, `str_len(s)`, `str_byte(s, i)`: raw byte access to string literals.
fn __zy_bare_mem_str_addr(s: []const u8) ZyInt {
    return ZyInt.fromWord(@intFromPtr(s.ptr));
}
fn __zy_bare_mem_str_len(s: []const u8) ZyInt {
    return ZyInt.fromI64(@intCast(s.len));
}
fn __zy_bare_mem_str_byte(s: []const u8, i: anytype) ZyInt {
    const idx: usize = @intCast(__zy_i64(i));
    if (idx >= s.len) return ZyInt.fromI64(0);
    return ZyInt.fromI64(s[idx]);
}

// ---- bare.cpu ----
const __zy_arch = @import("builtin").cpu.arch;
fn __zy_bare_cpu_halt() noreturn {
    __zy_core_halt();
}
fn __zy_bare_cpu_pause() void {
    switch (comptime __zy_arch) {
        .x86_64, .x86 => asm volatile ("pause" ::: .{ .memory = true }),
        .aarch64 => asm volatile ("yield" ::: .{ .memory = true }),
        else => {},
    }
}
fn __zy_bare_cpu_wait() void {
    switch (comptime __zy_arch) {
        .x86_64, .x86 => asm volatile ("hlt" ::: .{ .memory = true }),
        .aarch64, .riscv64 => asm volatile ("wfi" ::: .{ .memory = true }),
        else => {},
    }
}
fn __zy_bare_cpu_cli() void {
    switch (comptime __zy_arch) {
        .x86_64, .x86 => asm volatile ("cli"),
        .aarch64 => asm volatile ("msr daifset, #2"),
        .riscv64 => asm volatile ("csrci sstatus, 2"),
        else => {},
    }
}
fn __zy_bare_cpu_sti() void {
    switch (comptime __zy_arch) {
        .x86_64, .x86 => asm volatile ("sti"),
        .aarch64 => asm volatile ("msr daifclr, #2"),
        .riscv64 => asm volatile ("csrsi sstatus, 2"),
        else => {},
    }
}
fn __zy_bare_cpu_on_panic(fn_addr: anytype) void {
    __zy_core_panic_raw = __zy_bare_addr(fn_addr);
}
fn __zy_bare_x86_only(comptime what: []const u8) void {
    if (comptime __zy_arch != .x86_64 and __zy_arch != .x86) @compileError("bare.cpu." ++ what ++ " is an x86 instruction");
}
fn __zy_bare_cpu_outb(port: anytype, v: anytype) void {
    __zy_bare_x86_only("outb");
    asm volatile ("outb %[v], %[p]"
        :
        : [v] "{al}" (__zy_bare_word(u8, v)),
          [p] "{dx}" (__zy_bare_word(u16, port)),
    );
}
fn __zy_bare_cpu_outw(port: anytype, v: anytype) void {
    __zy_bare_x86_only("outw");
    asm volatile ("outw %[v], %[p]"
        :
        : [v] "{ax}" (__zy_bare_word(u16, v)),
          [p] "{dx}" (__zy_bare_word(u16, port)),
    );
}
fn __zy_bare_cpu_outl(port: anytype, v: anytype) void {
    __zy_bare_x86_only("outl");
    asm volatile ("outl %[v], %[p]"
        :
        : [v] "{eax}" (__zy_bare_word(u32, v)),
          [p] "{dx}" (__zy_bare_word(u16, port)),
    );
}
fn __zy_bare_cpu_inb(port: anytype) ZyInt {
    __zy_bare_x86_only("inb");
    return ZyInt.fromI64(asm volatile ("inb %[p], %[r]"
        : [r] "={al}" (-> u8),
        : [p] "{dx}" (__zy_bare_word(u16, port)),
    ));
}
fn __zy_bare_cpu_inw(port: anytype) ZyInt {
    __zy_bare_x86_only("inw");
    return ZyInt.fromI64(asm volatile ("inw %[p], %[r]"
        : [r] "={ax}" (-> u16),
        : [p] "{dx}" (__zy_bare_word(u16, port)),
    ));
}
fn __zy_bare_cpu_inl(port: anytype) ZyInt {
    __zy_bare_x86_only("inl");
    return ZyInt.fromI64(asm volatile ("inl %[p], %[r]"
        : [r] "={eax}" (-> u32),
        : [p] "{dx}" (__zy_bare_word(u16, port)),
    ));
}
fn __zy_bare_cpu_rdmsr(msr: anytype) ZyInt {
    __zy_bare_x86_only("rdmsr");
    var lo: u32 = undefined;
    var hi: u32 = undefined;
    asm volatile ("rdmsr"
        : [lo] "={eax}" (lo),
          [hi] "={edx}" (hi),
        : [m] "{ecx}" (__zy_bare_word(u32, msr)),
    );
    return ZyInt.fromI64(@bitCast(@as(u64, hi) << 32 | lo));
}
fn __zy_bare_cpu_wrmsr(msr: anytype, v: anytype) void {
    __zy_bare_x86_only("wrmsr");
    const w = __zy_bare_word(u64, v);
    asm volatile ("wrmsr"
        :
        : [m] "{ecx}" (__zy_bare_word(u32, msr)),
          [lo] "{eax}" (@as(u32, @truncate(w))),
          [hi] "{edx}" (@as(u32, @truncate(w >> 32))),
    );
}
fn __zy_bare_cpu_read_cr3() ZyInt {
    __zy_bare_x86_only("read_cr3");
    return ZyInt.fromI64(@bitCast(asm volatile ("mov %%cr3, %[r]"
        : [r] "=r" (-> u64),
    )));
}
fn __zy_bare_cpu_write_cr3(v: anytype) void {
    __zy_bare_x86_only("write_cr3");
    asm volatile ("mov %[v], %%cr3"
        :
        : [v] "r" (__zy_bare_word(u64, v)),
        : .{ .memory = true });
}
fn __zy_bare_cpu_invlpg(a: anytype) void {
    __zy_bare_x86_only("invlpg");
    asm volatile ("invlpg (%[a])"
        :
        : [a] "r" (__zy_bare_addr(a)),
        : .{ .memory = true });
}
fn __zy_bare_cpu_lgdt(base: anytype, limit: anytype) void {
    __zy_bare_x86_only("lgdt");
    const Desc = packed struct { limit: u16, base: u64 };
    const d = Desc{ .limit = __zy_bare_word(u16, limit), .base = __zy_bare_addr(base) };
    asm volatile ("lgdt (%[d])"
        :
        : [d] "r" (&d),
        : .{ .memory = true });
}
fn __zy_bare_cpu_reload_segments(code_sel: anytype, data_sel: anytype) void {
    __zy_bare_x86_only("reload_segments");
    if (comptime __zy_arch == .x86_64) {
        const cs: u64 = __zy_bare_word(u16, code_sel);
        const ds: u16 = __zy_bare_word(u16, data_sel);
        asm volatile (
            \\ pushq %[cs]
            \\ leaq 1f(%%rip), %%rax
            \\ pushq %%rax
            \\ lretq
            \\ 1:
            \\ movw %[ds], %%ds
            \\ movw %[ds], %%es
            \\ movw %[ds], %%ss
            \\ movw %[ds], %%fs
            \\ movw %[ds], %%gs
            :
            : [cs] "r" (cs),
              [ds] "r" (ds),
            : .{ .rax = true, .memory = true });
    }
}
fn __zy_bare_cpu_ltr(sel: anytype) void {
    __zy_bare_x86_only("ltr");
    asm volatile ("ltr %[s]"
        :
        : [s] "r" (__zy_bare_word(u16, sel)),
        : .{ .memory = true });
}
fn __zy_bare_cpu_lldt(sel: anytype) void {
    __zy_bare_x86_only("lldt");
    asm volatile ("lldt %[s]"
        :
        : [s] "r" (__zy_bare_word(u16, sel)),
        : .{ .memory = true });
}
fn __zy_bare_cpu_read_cr0() ZyInt {
    __zy_bare_x86_only("read_cr0");
    return ZyInt.fromWord(asm volatile ("mov %%cr0, %[r]"
        : [r] "=r" (-> u64),
    ));
}
fn __zy_bare_cpu_write_cr0(v: anytype) void {
    __zy_bare_x86_only("write_cr0");
    asm volatile ("mov %[v], %%cr0"
        :
        : [v] "r" (__zy_bare_word(u64, v)),
        : .{ .memory = true });
}
fn __zy_bare_cpu_read_cr2() ZyInt {
    __zy_bare_x86_only("read_cr2");
    return ZyInt.fromWord(asm volatile ("mov %%cr2, %[r]"
        : [r] "=r" (-> u64),
    ));
}
fn __zy_bare_cpu_read_cr4() ZyInt {
    __zy_bare_x86_only("read_cr4");
    return ZyInt.fromWord(asm volatile ("mov %%cr4, %[r]"
        : [r] "=r" (-> u64),
    ));
}
fn __zy_bare_cpu_write_cr4(v: anytype) void {
    __zy_bare_x86_only("write_cr4");
    asm volatile ("mov %[v], %%cr4"
        :
        : [v] "r" (__zy_bare_word(u64, v)),
        : .{ .memory = true });
}
fn __zy_bare_cpu_read_rflags() ZyInt {
    __zy_bare_x86_only("read_rflags");
    if (comptime __zy_arch == .x86_64) {
        return ZyInt.fromWord(asm volatile ("pushfq\n popq %[r]"
            : [r] "=r" (-> u64),
        ));
    }
    return ZyInt.fromI64(0);
}
fn __zy_bare_cpu_read_rsp() ZyInt {
    __zy_bare_x86_only("read_rsp");
    if (comptime __zy_arch == .x86_64) {
        return ZyInt.fromWord(asm volatile ("movq %%rsp, %[r]"
            : [r] "=r" (-> u64),
        ));
    }
    return ZyInt.fromI64(0);
}
fn __zy_bare_cpu_read_gs_base() ZyInt {
    return __zy_bare_cpu_rdmsr(@as(u32, 0xC0000101));
}
fn __zy_bare_cpu_write_gs_base(v: anytype) void {
    __zy_bare_cpu_wrmsr(@as(u32, 0xC0000101), v);
}
fn __zy_bare_cpu_write_kernel_gs_base(v: anytype) void {
    __zy_bare_cpu_wrmsr(@as(u32, 0xC0000102), v);
}
fn __zy_bare_cpu_read_fs_base() ZyInt {
    return __zy_bare_cpu_rdmsr(@as(u32, 0xC0000100));
}
fn __zy_bare_cpu_write_fs_base(v: anytype) void {
    __zy_bare_cpu_wrmsr(@as(u32, 0xC0000100), v);
}
fn __zy_bare_cpu_rdfsbase() ZyInt {
    __zy_bare_x86_only("rdfsbase");
    if (comptime __zy_arch == .x86_64) {
        return ZyInt.fromWord(asm volatile (".byte 0xf3, 0x48, 0x0f, 0xae, 0xc0"
            : [r] "={rax}" (-> u64),
        ));
    }
    return ZyInt.fromI64(0);
}
fn __zy_bare_cpu_wrfsbase(v: anytype) void {
    __zy_bare_x86_only("wrfsbase");
    if (comptime __zy_arch == .x86_64) {
        asm volatile (".byte 0xf3, 0x48, 0x0f, 0xae, 0xd0"
            :
            : [v] "{rax}" (__zy_bare_word(u64, v)),
            : .{ .memory = true });
    }
}
fn __zy_bare_cpu_rdgsbase() ZyInt {
    __zy_bare_x86_only("rdgsbase");
    if (comptime __zy_arch == .x86_64) {
        return ZyInt.fromWord(asm volatile (".byte 0xf3, 0x48, 0x0f, 0xae, 0xc8"
            : [r] "={rax}" (-> u64),
        ));
    }
    return ZyInt.fromI64(0);
}
fn __zy_bare_cpu_wrgsbase(v: anytype) void {
    __zy_bare_x86_only("wrgsbase");
    if (comptime __zy_arch == .x86_64) {
        asm volatile (".byte 0xf3, 0x48, 0x0f, 0xae, 0xd8"
            :
            : [v] "{rax}" (__zy_bare_word(u64, v)),
            : .{ .memory = true });
    }
}
fn __zy_bare_cpu_cpuid(leaf: anytype, subleaf: anytype, out_buf: anytype) void {
    __zy_bare_x86_only("cpuid");
    if (comptime __zy_arch == .x86_64) {
        var eax: u32 = __zy_bare_word(u32, leaf);
        var ebx: u32 = undefined;
        var ecx: u32 = __zy_bare_word(u32, subleaf);
        var edx: u32 = undefined;
        asm volatile ("cpuid"
            : [a] "={eax}" (eax),
              [b] "={ebx}" (ebx),
              [c] "={ecx}" (ecx),
              [d] "={edx}" (edx),
            : [in_a] "{eax}" (eax),
              [in_c] "{ecx}" (ecx),
        );
        const dst: [*]align(1) u32 = @ptrFromInt(__zy_bare_addr(out_buf));
        dst[0] = eax;
        dst[1] = ebx;
        dst[2] = ecx;
        dst[3] = edx;
    }
}
fn __zy_bare_cpu_fxsave(buf: anytype) void {
    __zy_bare_x86_only("fxsave");
    if (comptime __zy_arch == .x86_64) {
        asm volatile (".byte 0x48, 0x0f, 0xae, 0x00"
            :
            : [p] "{rax}" (__zy_bare_addr(buf)),
            : .{ .memory = true });
    }
}
fn __zy_bare_cpu_fxrstor(buf: anytype) void {
    __zy_bare_x86_only("fxrstor");
    if (comptime __zy_arch == .x86_64) {
        asm volatile (".byte 0x48, 0x0f, 0xae, 0x08"
            :
            : [p] "{rax}" (__zy_bare_addr(buf)),
            : .{ .memory = true });
    }
}
fn __zy_bare_cpu_fninit() void {
    __zy_bare_x86_only("fninit");
    if (comptime __zy_arch == .x86_64) {
        asm volatile (".byte 0xdb, 0xe3" ::: .{ .memory = true });
    }
}
fn __zy_bare_cpu_swapgs() void {
    __zy_bare_x86_only("swapgs");
    if (comptime __zy_arch == .x86_64) {
        asm volatile ("swapgs" ::: .{ .memory = true });
    }
}
fn __zy_bare_cpu_stac() void {
    __zy_bare_x86_only("stac");
    if (comptime __zy_arch == .x86_64) {
        asm volatile (".byte 0x0f, 0x01, 0xcb" ::: .{ .memory = true });
    }
}
fn __zy_bare_cpu_clac() void {
    __zy_bare_x86_only("clac");
    if (comptime __zy_arch == .x86_64) {
        asm volatile (".byte 0x0f, 0x01, 0xca" ::: .{ .memory = true });
    }
}
fn __zy_bare_cpu_xgetbv(xcr: anytype) ZyInt {
    __zy_bare_x86_only("xgetbv");
    if (comptime __zy_arch == .x86_64) {
        var lo: u32 = undefined;
        var hi: u32 = undefined;
        asm volatile (".byte 0x0f, 0x01, 0xd0"
            : [lo] "={eax}" (lo),
              [hi] "={edx}" (hi),
            : [c] "{ecx}" (__zy_bare_word(u32, xcr)),
        );
        return ZyInt.fromWord(@as(u64, hi) << 32 | lo);
    }
    return ZyInt.fromI64(0);
}
fn __zy_bare_cpu_xsetbv(xcr: anytype, val: anytype) void {
    __zy_bare_x86_only("xsetbv");
    if (comptime __zy_arch == .x86_64) {
        const w = __zy_bare_word(u64, val);
        asm volatile (".byte 0x0f, 0x01, 0xd1"
            :
            : [c] "{ecx}" (__zy_bare_word(u32, xcr)),
              [lo] "{eax}" (@as(u32, @truncate(w))),
              [hi] "{edx}" (@as(u32, @truncate(w >> 32))),
            : .{ .memory = true });
    }
}
fn __zy_bare_cpu_xsave(buf: anytype, mask: anytype) void {
    __zy_bare_x86_only("xsave");
    if (comptime __zy_arch == .x86_64) {
        const m = __zy_bare_word(u64, mask);
        asm volatile (".byte 0x48, 0x0f, 0xae, 0x27"
            :
            : [p] "{rdi}" (__zy_bare_addr(buf)),
              [lo] "{eax}" (@as(u32, @truncate(m))),
              [hi] "{edx}" (@as(u32, @truncate(m >> 32))),
            : .{ .memory = true });
    }
}
fn __zy_bare_cpu_xsaveopt(buf: anytype, mask: anytype) void {
    __zy_bare_x86_only("xsaveopt");
    if (comptime __zy_arch == .x86_64) {
        const m = __zy_bare_word(u64, mask);
        asm volatile (".byte 0x48, 0x0f, 0xae, 0x37"
            :
            : [p] "{rdi}" (__zy_bare_addr(buf)),
              [lo] "{eax}" (@as(u32, @truncate(m))),
              [hi] "{edx}" (@as(u32, @truncate(m >> 32))),
            : .{ .memory = true });
    }
}
fn __zy_bare_cpu_xsaves(buf: anytype, mask: anytype) void {
    __zy_bare_x86_only("xsaves");
    if (comptime __zy_arch == .x86_64) {
        const m = __zy_bare_word(u64, mask);
        asm volatile (".byte 0x48, 0x0f, 0xc7, 0x2f"
            :
            : [p] "{rdi}" (__zy_bare_addr(buf)),
              [lo] "{eax}" (@as(u32, @truncate(m))),
              [hi] "{edx}" (@as(u32, @truncate(m >> 32))),
            : .{ .memory = true });
    }
}
fn __zy_bare_cpu_xrstor(buf: anytype, mask: anytype) void {
    __zy_bare_x86_only("xrstor");
    if (comptime __zy_arch == .x86_64) {
        const m = __zy_bare_word(u64, mask);
        asm volatile (".byte 0x48, 0x0f, 0xae, 0x2f"
            :
            : [p] "{rdi}" (__zy_bare_addr(buf)),
              [lo] "{eax}" (@as(u32, @truncate(m))),
              [hi] "{edx}" (@as(u32, @truncate(m >> 32))),
            : .{ .memory = true });
    }
}
fn __zy_bare_cpu_xrstors(buf: anytype, mask: anytype) void {
    __zy_bare_x86_only("xrstors");
    if (comptime __zy_arch == .x86_64) {
        const m = __zy_bare_word(u64, mask);
        asm volatile (".byte 0x48, 0x0f, 0xc7, 0x1f"
            :
            : [p] "{rdi}" (__zy_bare_addr(buf)),
              [lo] "{eax}" (@as(u32, @truncate(m))),
              [hi] "{edx}" (@as(u32, @truncate(m >> 32))),
            : .{ .memory = true });
    }
}
fn __zy_bare_cpu_rdpkru() ZyInt {
    __zy_bare_x86_only("rdpkru");
    if (comptime __zy_arch == .x86_64) {
        var eax: u32 = undefined;
        asm volatile (".byte 0x0f, 0x01, 0xee"
            : [r] "={eax}" (eax),
            : [c] "{ecx}" (@as(u32, 0)),
            : .{ .edx = true });
        return ZyInt.fromWord(eax);
    }
    return ZyInt.fromI64(0);
}
fn __zy_bare_cpu_wrpkru(val: anytype) void {
    __zy_bare_x86_only("wrpkru");
    if (comptime __zy_arch == .x86_64) {
        asm volatile (".byte 0x0f, 0x01, 0xef"
            :
            : [a] "{eax}" (__zy_bare_word(u32, val)),
              [c] "{ecx}" (@as(u32, 0)),
              [d] "{edx}" (@as(u32, 0)),
            : .{ .memory = true });
    }
}
fn __zy_bare_cpu_read_dr(reg: anytype) ZyInt {
    __zy_bare_x86_only("read_dr");
    if (comptime __zy_arch == .x86_64) {
        const r: u64 = switch (__zy_bare_word(u8, reg)) {
            0 => asm volatile ("mov %%dr0, %[r]" : [r] "=r" (-> u64)),
            1 => asm volatile ("mov %%dr1, %[r]" : [r] "=r" (-> u64)),
            2 => asm volatile ("mov %%dr2, %[r]" : [r] "=r" (-> u64)),
            3 => asm volatile ("mov %%dr3, %[r]" : [r] "=r" (-> u64)),
            6 => asm volatile ("mov %%dr6, %[r]" : [r] "=r" (-> u64)),
            7 => asm volatile ("mov %%dr7, %[r]" : [r] "=r" (-> u64)),
            else => 0,
        };
        return ZyInt.fromWord(r);
    }
    return ZyInt.fromI64(0);
}
fn __zy_bare_cpu_write_dr(reg: anytype, val: anytype) void {
    __zy_bare_x86_only("write_dr");
    if (comptime __zy_arch == .x86_64) {
        const v = __zy_bare_word(u64, val);
        switch (__zy_bare_word(u8, reg)) {
            0 => asm volatile ("mov %[v], %%dr0" : : [v] "r" (v) : .{ .memory = true }),
            1 => asm volatile ("mov %[v], %%dr1" : : [v] "r" (v) : .{ .memory = true }),
            2 => asm volatile ("mov %[v], %%dr2" : : [v] "r" (v) : .{ .memory = true }),
            3 => asm volatile ("mov %[v], %%dr3" : : [v] "r" (v) : .{ .memory = true }),
            6 => asm volatile ("mov %[v], %%dr6" : : [v] "r" (v) : .{ .memory = true }),
            7 => asm volatile ("mov %[v], %%dr7" : : [v] "r" (v) : .{ .memory = true }),
            else => {},
        }
    }
}
fn __zy_bare_cpu_rdrand() ZyInt {
    __zy_bare_x86_only("rdrand");
    if (comptime __zy_arch == .x86_64) {
        var i: usize = 0;
        while (i < 16) : (i += 1) {
            var val: u64 = 0;
            var ok: u8 = 0;
            asm volatile (
                \\.byte 0x48, 0x0f, 0xc7, 0xf0
                \\ setc %[ok]
                : [v] "={rax}" (val),
                  [ok] "=r" (ok),
                :
                : .{ .cc = true });
            if (ok != 0) return ZyInt.fromWord(val);
        }
    }
    return ZyInt.fromI64(0);
}
fn __zy_bare_cpu_rdseed() ZyInt {
    __zy_bare_x86_only("rdseed");
    if (comptime __zy_arch == .x86_64) {
        var i: usize = 0;
        while (i < 32) : (i += 1) {
            var val: u64 = 0;
            var ok: u8 = 0;
            asm volatile (
                \\.byte 0x48, 0x0f, 0xc7, 0xf8
                \\ setc %[ok]
                : [v] "={rax}" (val),
                  [ok] "=r" (ok),
                :
                : .{ .cc = true });
            if (ok != 0) return ZyInt.fromWord(val);
            __zy_bare_cpu_pause();
        }
    }
    return ZyInt.fromI64(0);
}
fn __zy_bare_cpu_clflushopt(addr: anytype) void {
    __zy_bare_x86_only("clflushopt");
    if (comptime __zy_arch == .x86_64) {
        asm volatile (".byte 0x66, 0x0f, 0xae, 0x38"
            :
            : [a] "{rax}" (__zy_bare_addr(addr)),
            : .{ .memory = true });
    }
}
fn __zy_bare_cpu_clwb(addr: anytype) void {
    __zy_bare_x86_only("clwb");
    if (comptime __zy_arch == .x86_64) {
        asm volatile (".byte 0x66, 0x0f, 0xae, 0x30"
            :
            : [a] "{rax}" (__zy_bare_addr(addr)),
            : .{ .memory = true });
    }
}
fn __zy_bare_cpu_sysenter_init(cs: anytype, esp: anytype, eip: anytype) void {
    __zy_bare_x86_only("sysenter_init");
    if (comptime __zy_arch == .x86_64) {
        __zy_bare_cpu_wrmsr(@as(u32, 0x174), __zy_bare_word(u64, cs));
        __zy_bare_cpu_wrmsr(@as(u32, 0x175), __zy_bare_word(u64, esp));
        __zy_bare_cpu_wrmsr(@as(u32, 0x176), __zy_bare_word(u64, eip));
    }
}
fn __zy_bare_cpu_cstar_init(entry: anytype) void {
    __zy_bare_x86_only("cstar_init");
    if (comptime __zy_arch == .x86_64) {
        __zy_bare_cpu_wrmsr(@as(u32, 0xC0000083), __zy_bare_word(u64, entry));
    }
}
fn __zy_bare_cpu_monitor(addr: anytype, ext: anytype, hints: anytype) void {
    __zy_bare_x86_only("monitor");
    if (comptime __zy_arch == .x86_64) {
        asm volatile ("monitor"
            :
            : [a] "{rax}" (__zy_bare_addr(addr)),
              [e] "{ecx}" (__zy_bare_word(u32, ext)),
              [h] "{edx}" (__zy_bare_word(u32, hints)),
            : .{ .memory = true });
    }
}
fn __zy_bare_cpu_mwait(hints: anytype, ext: anytype) void {
    __zy_bare_x86_only("mwait");
    if (comptime __zy_arch == .x86_64) {
        asm volatile ("mwait"
            :
            : [h] "{eax}" (__zy_bare_word(u32, hints)),
              [e] "{ecx}" (__zy_bare_word(u32, ext)),
            : .{ .memory = true });
    }
}
fn __zy_bare_cpu_rdpmc(counter: anytype) ZyInt {
    __zy_bare_x86_only("rdpmc");
    if (comptime __zy_arch == .x86_64) {
        var lo: u32 = undefined;
        var hi: u32 = undefined;
        asm volatile ("rdpmc"
            : [lo] "={eax}" (lo),
              [hi] "={edx}" (hi),
            : [c] "{ecx}" (__zy_bare_word(u32, counter)),
        );
        return ZyInt.fromWord(@as(u64, hi) << 32 | lo);
    }
    return ZyInt.fromI64(0);
}
fn __zy_bare_cpu_invpcid(kind: anytype, desc_addr: anytype) void {
    __zy_bare_x86_only("invpcid");
    if (comptime __zy_arch == .x86_64) {
        asm volatile (".byte 0x66, 0x0f, 0x38, 0x82, 0x07"
            :
            : [k] "{rax}" (__zy_bare_word(u64, kind)),
              [d] "{rdi}" (__zy_bare_addr(desc_addr)),
            : .{ .memory = true });
    }
}
fn __zy_bare_cpu_read_cr8() ZyInt {
    __zy_bare_x86_only("read_cr8");
    return ZyInt.fromWord(asm volatile ("mov %%cr8, %[r]"
        : [r] "=r" (-> u64),
    ));
}
fn __zy_bare_cpu_write_cr8(v: anytype) void {
    __zy_bare_x86_only("write_cr8");
    asm volatile ("mov %[v], %%cr8"
        :
        : [v] "r" (__zy_bare_word(u64, v)),
        : .{ .memory = true });
}
/// SMP-safe per-CPU block anchored strictly in hardware per-CPU register:
///   x86-64: `IA32_GS_BASE` (`%gs:0..`), swapped with user GS on Ring 3 transitions.
///   aarch64: `TPIDR_EL1`.
///   riscv64: `sscratch`.
/// Standard header layout (caller-allocated per core, 64-byte cache-line aligned):
///   [0] = kernel_rsp  (current thread's Ring 0 syscall stack top, 16-byte aligned)
///   [1] = scratch_rsp (temporary user RSP during SYSCALL entry)
///   [2] = dispatch_fn (trap/syscall dispatch handler address)
///   [3] = user_ss     (Ring 3 SS selector)
///   [4] = user_cs     (Ring 3 CS selector)
///   [5] = cpu_id      (logical CPU index)
///   [6..] = caller-defined per-CPU state (runqueue ptr, current thread, etc.)
/// Single-CPU bootstrap fallback block (used ONLY by legacy `syscall_init`).
export var __zy_bsp_percpu: [8]u64 align(64) = .{ 0, 0, 0, 0x1B, 0x23, 0, 0, 0 };
export var __zy_trap_dispatch: u64 = 0;

fn __zy_bare_cpu_set_percpu_base(addr: anytype) void {
    const a: u64 = __zy_bare_addr(addr);
    switch (comptime __zy_arch) {
        .x86_64 => {
            __zy_bare_cpu_wrmsr(@as(u32, 0xC0000101), a);
            __zy_bare_cpu_wrmsr(@as(u32, 0xC0000102), @as(u64, 0));
        },
        .aarch64 => asm volatile ("msr tpidr_el1, %[v]" : : [v] "r" (a) : .{ .memory = true }),
        .riscv64 => asm volatile ("csrw sscratch, %[v]" : : [v] "r" (a) : .{ .memory = true }),
        else => {},
    }
}
fn __zy_bare_cpu_get_percpu_base() ZyInt {
    return switch (comptime __zy_arch) {
        .x86_64 => __zy_bare_cpu_rdmsr(@as(u32, 0xC0000101)),
        .aarch64 => ZyInt.fromWord(asm volatile ("mrs %[r], tpidr_el1" : [r] "=r" (-> u64))),
        .riscv64 => ZyInt.fromWord(asm volatile ("csrr %[r], sscratch" : [r] "=r" (-> u64))),
        else => ZyInt.fromI64(0),
    };
}
fn __zy_bare_cpu_get_percpu_slot(idx: anytype) ZyInt {
    const off: u64 = __zy_bare_word(u64, idx) * 8;
    switch (comptime __zy_arch) {
        .x86_64 => return ZyInt.fromWord(asm volatile ("movq %%gs:(%[o]), %[r]"
            : [r] "=r" (-> u64),
            : [o] "r" (off),
        )),
        .aarch64 => {
            const base = asm volatile ("mrs %[r], tpidr_el1" : [r] "=r" (-> u64));
            return ZyInt.fromWord(@as(*volatile u64, @ptrFromInt(base + off)).*);
        },
        .riscv64 => {
            const base = asm volatile ("csrr %[r], sscratch" : [r] "=r" (-> u64));
            return ZyInt.fromWord(@as(*volatile u64, @ptrFromInt(base + off)).*);
        },
        else => return ZyInt.fromI64(0),
    }
}
fn __zy_bare_cpu_set_percpu_slot(idx: anytype, val: anytype) void {
    const off: u64 = __zy_bare_word(u64, idx) * 8;
    const v: u64 = __zy_bare_word(u64, val);
    switch (comptime __zy_arch) {
        .x86_64 => asm volatile ("movq %[v], %%gs:(%[o])"
            :
            : [v] "r" (v),
              [o] "r" (off),
            : .{ .memory = true }),
        .aarch64 => {
            const base = asm volatile ("mrs %[r], tpidr_el1" : [r] "=r" (-> u64));
            @as(*volatile u64, @ptrFromInt(base + off)).* = v;
        },
        .riscv64 => {
            const base = asm volatile ("csrr %[r], sscratch" : [r] "=r" (-> u64));
            @as(*volatile u64, @ptrFromInt(base + off)).* = v;
        },
        else => {},
    }
}
fn __zy_bare_cpu_set_percpu_kstack(rsp0: anytype) void {
    const val: u64 = __zy_bare_word(u64, rsp0) & ~@as(u64, 15);
    __zy_bare_cpu_set_percpu_slot(@as(u64, 0), val);
}
fn __zy_bare_cpu_percpu_id() ZyInt {
    return __zy_bare_cpu_get_percpu_slot(@as(u64, 5));
}
fn __zy_bare_cpu_set_percpu_id(cpu_id: anytype) void {
    __zy_bare_cpu_set_percpu_slot(@as(u64, 5), __zy_bare_word(u64, cpu_id));
}
fn __zy_bare_cpu_syscall_init_cpu(percpu_addr: anytype, dispatch_addr: anytype, kcs: anytype, user_cs: anytype, user_ss: anytype) void {
    __zy_bare_x86_only("syscall_init_cpu");
    if (comptime __zy_arch == .x86_64) {
        const pc_addr = __zy_bare_addr(percpu_addr);
        const pc: [*]volatile u64 = @ptrFromInt(pc_addr);
        const disp = __zy_bare_word(u64, dispatch_addr);
        const kcs_v: u64 = __zy_bare_word(u16, kcs);
        const ucs_v: u64 = __zy_bare_word(u16, user_cs);
        const uss_v: u64 = __zy_bare_word(u16, user_ss);
        @atomicStore(u64, &__zy_trap_dispatch, disp, .release);
        pc[2] = disp;
        pc[3] = uss_v;
        pc[4] = ucs_v;
        __zy_bare_cpu_wrmsr(@as(u32, 0xC0000101), pc_addr);
        __zy_bare_cpu_wrmsr(@as(u32, 0xC0000102), @as(u64, 0));
        const efer = __zy_bare_cpu_rdmsr(@as(u32, 0xC0000080)).low64();
        __zy_bare_cpu_wrmsr(@as(u32, 0xC0000080), efer | 1);
        const sysret_base: u64 = (uss_v & ~@as(u64, 3)) - 8;
        const star: u64 = (sysret_base << 48) | ((kcs_v & ~@as(u64, 3)) << 32);
        __zy_bare_cpu_wrmsr(@as(u32, 0xC0000081), star);
        __zy_bare_cpu_wrmsr(@as(u32, 0xC0000082), @intFromPtr(&__zy_syscall_entry));
        __zy_bare_cpu_wrmsr(@as(u32, 0xC0000084), @as(u64, 0x40700));
    }
}
fn __zy_bare_cpu_syscall_init(dispatch_addr: anytype, kcs: anytype, user_cs: anytype, user_ss: anytype) void {
    __zy_bare_cpu_syscall_init_cpu(@intFromPtr(&__zy_bsp_percpu), dispatch_addr, kcs, user_cs, user_ss);
}
fn __zy_bare_cpu_enter_trap_frame(rsp: anytype) noreturn {
    __zy_bare_x86_only("enter_trap_frame");
    if (comptime __zy_arch == .x86_64) {
        asm volatile (
            \\ movq %[sp], %%rsp
            \\ jmp %[ret:c]
            :
            : [sp] "r" (__zy_bare_addr(rsp)),
              [ret] "i" (&__zy_trap_return),
        );
    }
    unreachable;
}
fn __zy_bare_cpu_jump_kernel(entry: anytype, arg0: anytype, stack_top: anytype) noreturn {
    __zy_bare_x86_only("jump_kernel");
    if (comptime __zy_arch == .x86_64) {
        const e: u64 = __zy_bare_word(u64, entry);
        const a: u64 = __zy_bare_word(u64, arg0);
        const s: u64 = __zy_bare_word(u64, stack_top) & ~@as(u64, 15);
        asm volatile (
            \\ cli
            \\ xorq %%rbp, %%rbp
            \\ movq %[sp], %%rsp
            \\ jmp *%[en]
            :
            : [en] "{rax}" (e),
              [a0] "{rdi}" (a),
              [sp] "{rsi}" (s),
        );
    }
    unreachable;
}
/// `rdtsc` on x86, the virtual counter on aarch64, `rdtime` on riscv.
fn __zy_bare_cpu_cycles() ZyInt {
    switch (comptime __zy_arch) {
        .x86_64 => {
            var lo: u32 = undefined;
            var hi: u32 = undefined;
            asm volatile ("rdtsc"
                : [lo] "={eax}" (lo),
                  [hi] "={edx}" (hi),
            );
            return ZyInt.fromI64(@bitCast(@as(u64, hi) << 32 | lo));
        },
        .aarch64 => return ZyInt.fromI64(@bitCast(asm volatile ("mrs %[r], cntvct_el0"
            : [r] "=r" (-> u64),
        ))),
        .riscv64 => return ZyInt.fromI64(@bitCast(asm volatile ("rdtime %[r]"
            : [r] "=r" (-> u64),
        ))),
        else => return ZyInt.fromI64(0),
    }
}
// ---- bare.atomic ----
inline fn __zy_bare_order(comptime o: []const u8) std.builtin.AtomicOrder {
    if (comptime std.mem.eql(u8, o, "relaxed")) return .monotonic;
    if (comptime std.mem.eql(u8, o, "acquire")) return .acquire;
    if (comptime std.mem.eql(u8, o, "release")) return .release;
    if (comptime std.mem.eql(u8, o, "acq_rel")) return .acq_rel;
    return .seq_cst;
}
/// The memory order a `bare.atomic` call names ("relaxed", "acquire",
/// "release", "acq_rel", "seq_cst"), dispatched to a call with that order.
fn __zy_bare_order_of(o: []const u8) u3 {
    if (std.mem.eql(u8, o, "relaxed")) return 0;
    if (std.mem.eql(u8, o, "acquire")) return 1;
    if (std.mem.eql(u8, o, "release")) return 2;
    if (std.mem.eql(u8, o, "acq_rel")) return 3;
    return 4;
}
const __zy_bare_orders = [_]std.builtin.AtomicOrder{ .monotonic, .acquire, .release, .acq_rel, .seq_cst };
fn __zy_bare_atomic_load(p: anytype, order: []const u8) __zy_py_int {
    const T = @TypeOf(p).Elem;
    return switch (__zy_bare_order_of(order)) {
        inline 0, 1 => |k| __zy_py_int_of(@atomicLoad(T, &p.p.?[0], __zy_bare_orders[k])),
        else => __zy_py_int_of(@atomicLoad(T, &p.p.?[0], .seq_cst)),
    };
}
fn __zy_bare_atomic_store(p: anytype, v: anytype, order: []const u8) void {
    const T = @TypeOf(p).Elem;
    switch (__zy_bare_order_of(order)) {
        inline 0, 2 => |k| @atomicStore(T, &p.p.?[0], __zy_ll_to(T, v), __zy_bare_orders[k]),
        else => @atomicStore(T, &p.p.?[0], __zy_ll_to(T, v), .seq_cst),
    }
}
fn __zy_bare_rmw(p: anytype, comptime op: std.builtin.AtomicRmwOp, v: anytype, order: []const u8) __zy_py_int {
    const T = @TypeOf(p).Elem;
    return switch (__zy_bare_order_of(order)) {
        inline 0...4 => |k| __zy_py_int_of(@atomicRmw(T, &p.p.?[0], op, __zy_ll_to(T, v), __zy_bare_orders[k])),
        else => unreachable,
    };
}
fn __zy_bare_atomic_fetch_add(p: anytype, v: anytype, order: []const u8) __zy_py_int {
    return __zy_bare_rmw(p, .Add, v, order);
}
fn __zy_bare_atomic_fetch_sub(p: anytype, v: anytype, order: []const u8) __zy_py_int {
    return __zy_bare_rmw(p, .Sub, v, order);
}
fn __zy_bare_atomic_fetch_or(p: anytype, v: anytype, order: []const u8) __zy_py_int {
    return __zy_bare_rmw(p, .Or, v, order);
}
fn __zy_bare_atomic_fetch_and(p: anytype, v: anytype, order: []const u8) __zy_py_int {
    return __zy_bare_rmw(p, .And, v, order);
}
fn __zy_bare_atomic_exchange(p: anytype, v: anytype, order: []const u8) __zy_py_int {
    return __zy_bare_rmw(p, .Xchg, v, order);
}
/// `cas(p, expected, new)`: True when `p[0]` was `expected` and is now `new`.
fn __zy_bare_atomic_cas(p: anytype, expected: anytype, new: anytype) bool {
    const T = @TypeOf(p).Elem;
    return @cmpxchgStrong(T, &p.p.?[0], __zy_ll_to(T, expected), __zy_ll_to(T, new), .seq_cst, .seq_cst) == null;
}
fn __zy_bare_atomic_fence() void {
    switch (comptime __zy_arch) {
        .x86_64, .x86 => asm volatile ("mfence" ::: .{ .memory = true }),
        .aarch64 => asm volatile ("dmb ish" ::: .{ .memory = true }),
        .riscv64 => asm volatile ("fence rw, rw" ::: .{ .memory = true }),
        else => @atomicStore(u8, &__zy_bare_fence_cell, 0, .seq_cst),
    }
}
var __zy_bare_fence_cell: u8 = 0;
/// `spin_lock(p)` / `spin_unlock(p)` on a `Ptr[u32]` word (0 free, 1 taken).
fn __zy_bare_atomic_spin_lock(p: anytype) void {
    const T = @TypeOf(p).Elem;
    while (@cmpxchgWeak(T, &p.p.?[0], 0, 1, .acquire, .monotonic) != null) __zy_bare_cpu_pause();
}
fn __zy_bare_atomic_spin_unlock(p: anytype) void {
    const T = @TypeOf(p).Elem;
    @atomicStore(T, &p.p.?[0], 0, .release);
}

// ---- bare.irq ----
/// `set_gate(idt, vector, handler)`: an x86-64 interrupt gate (16 bytes) in
/// the table at `idt`, with the code segment running now, present, ring 0.
fn __zy_bare_irq_set_gate(idt: anytype, vector: anytype, handler: anytype) void {
    const base = __zy_bare_addr(idt) + 16 * @as(usize, @intCast(__zy_i64(vector)));
    const h: u64 = @bitCast(__zy_i64(handler));
    const g: [*]volatile u8 = @ptrFromInt(base);
    const w16 = struct {
        fn put(p: [*]volatile u8, off: usize, v: u16) void {
            p[off] = @truncate(v);
            p[off + 1] = @truncate(v >> 8);
        }
    };
    w16.put(g, 0, @truncate(h));
    const cs = asm volatile ("mov %%cs, %[r]"
        : [r] "=r" (-> u16),
    );
    w16.put(g, 2, cs);
    g[4] = 0;
    g[5] = 0x8E;
    w16.put(g, 6, @truncate(h >> 16));
    w16.put(g, 8, @truncate(h >> 32));
    w16.put(g, 10, @truncate(h >> 48));
    w16.put(g, 12, 0);
    w16.put(g, 14, 0);
}
/// `set_gate_ex(idt, vector, handler, ist, dpl)`: full 16-byte x86-64 IDT gate.
fn __zy_bare_irq_set_gate_ex(idt: anytype, vector: anytype, handler: anytype, ist: anytype, dpl: anytype) void {
    const base = __zy_bare_addr(idt) + 16 * @as(usize, @intCast(__zy_i64(vector)));
    const h: u64 = @bitCast(__zy_i64(handler));
    const g: [*]volatile u8 = @ptrFromInt(base);
    const w16 = struct {
        fn put(p: [*]volatile u8, off: usize, v: u16) void {
            p[off] = @truncate(v);
            p[off + 1] = @truncate(v >> 8);
        }
    };
    w16.put(g, 0, @truncate(h));
    const cs = asm volatile ("mov %%cs, %[r]"
        : [r] "=r" (-> u16),
    );
    w16.put(g, 2, cs);
    g[4] = __zy_bare_word(u8, ist) & 0x07;
    g[5] = 0x8E | ((__zy_bare_word(u8, dpl) & 0x03) << 5);
    w16.put(g, 6, @truncate(h >> 16));
    w16.put(g, 8, @truncate(h >> 32));
    w16.put(g, 10, @truncate(h >> 48));
    w16.put(g, 12, 0);
    w16.put(g, 14, 0);
}
/// Unified x86-64 trap/IRQ/SYSCALL assembly plumbing using a 22-qword TrapFrame:
///   [0..14]  = r15, r14, r13, r12, r11, r10, r9, r8, rbp, rdi, rsi, rdx, rcx, rbx, rax
///   [15..16] = vector (0..255 IRQ/exc, 256 SYSCALL), err_code
///   [17..21] = rip, cs, rflags, rsp, ss
fn __zy_trap_return() callconv(.naked) noreturn {
    if (comptime __zy_arch == .x86_64) {
        asm volatile (
            \\ popq %%r15
            \\ popq %%r14
            \\ popq %%r13
            \\ popq %%r12
            \\ popq %%r11
            \\ popq %%r10
            \\ popq %%r9
            \\ popq %%r8
            \\ popq %%rbp
            \\ popq %%rdi
            \\ popq %%rsi
            \\ popq %%rdx
            \\ popq %%rcx
            \\ popq %%rbx
            \\ popq %%rax
            \\ testb $3, 24(%%rsp)
            \\ jz 1f
            \\ swapgs
            \\ 1:
            \\ addq $16, %%rsp
            \\ iretq
        );
    } else unreachable;
}
fn __zy_common_isr() callconv(.naked) noreturn {
    if (comptime __zy_arch == .x86_64) {
        asm volatile (
            \\ testb $3, 24(%%rsp)
            \\ jz 1f
            \\ swapgs
            \\ 1:
            \\ pushq %%rax
            \\ pushq %%rbx
            \\ pushq %%rcx
            \\ pushq %%rdx
            \\ pushq %%rsi
            \\ pushq %%rdi
            \\ pushq %%rbp
            \\ pushq %%r8
            \\ pushq %%r9
            \\ pushq %%r10
            \\ pushq %%r11
            \\ pushq %%r12
            \\ pushq %%r13
            \\ pushq %%r14
            \\ pushq %%r15
            \\ movq %%rsp, %%rdi
            \\ cld
            \\ movq %[disp:c](%%rip), %%rax
            \\ call *%%rax
            \\ testq %%rax, %%rax
            \\ jz 2f
            \\ movq %%rax, %%rsp
            \\ 2:
            \\ jmp %[ret:c]
            :
            : [disp] "i" (&__zy_trap_dispatch),
              [ret] "i" (&__zy_trap_return),
        );
    } else unreachable;
}
fn __zy_syscall_entry() callconv(.naked) noreturn {
    if (comptime __zy_arch == .x86_64) {
        asm volatile (
            \\ .byte 0xf3, 0x0f, 0x1e, 0xfa
            \\ swapgs
            \\ movq %%rsp, %%gs:8
            \\ movq %%gs:0, %%rsp
            \\ pushq %%gs:24
            \\ pushq %%gs:8
            \\ pushq %%r11
            \\ pushq %%gs:32
            \\ pushq %%rcx
            \\ pushq $0
            \\ pushq $256
            \\ pushq %%rax
            \\ pushq %%rbx
            \\ pushq %%rcx
            \\ pushq %%rdx
            \\ pushq %%rsi
            \\ pushq %%rdi
            \\ pushq %%rbp
            \\ pushq %%r8
            \\ pushq %%r9
            \\ pushq %%r10
            \\ pushq %%r11
            \\ pushq %%r12
            \\ pushq %%r13
            \\ pushq %%r14
            \\ pushq %%r15
            \\ movq %%rsp, %%rdi
            \\ cld
            \\ movq %%gs:16, %%rax
            \\ call *%%rax
            \\ testq %%rax, %%rax
            \\ jz 1f
            \\ movq %%rax, %%rsp
            \\ 1:
            \\ jmp %[ret:c]
            :
            : [ret] "i" (&__zy_trap_return),
        );
    } else unreachable;
}
const __ZyIsrStubs = if (__zy_arch == .x86_64) struct {
    fn hasErr(comptime vec: u8) bool {
        return switch (vec) {
            8, 10, 11, 12, 13, 14, 17, 21, 29, 30 => true,
            else => false,
        };
    }
    fn make(comptime vec: u8) *const fn () callconv(.naked) noreturn {
        return &struct {
            fn stub() callconv(.naked) noreturn {
                if (comptime hasErr(vec)) {
                    asm volatile (std.fmt.comptimePrint("pushq ${d}\njmp %[common:c]\n", .{vec})
                        :
                        : [common] "i" (&__zy_common_isr),
                    );
                } else {
                    asm volatile (std.fmt.comptimePrint("pushq $0\npushq ${d}\njmp %[common:c]\n", .{vec})
                        :
                        : [common] "i" (&__zy_common_isr),
                    );
                }
            }
        }.stub;
    }
    const table: [256]*const fn () callconv(.naked) noreturn = blk: {
        @setEvalBranchQuota(10000);
        var t: [256]*const fn () callconv(.naked) noreturn = undefined;
        for (0..256) |i| t[i] = make(@intCast(i));
        break :blk t;
    };
} else struct {};

fn __zy_bare_irq_isr_stub_addr(vector: anytype) ZyInt {
    __zy_bare_x86_only("isr_stub_addr");
    if (comptime __zy_arch == .x86_64) {
        const v: usize = @intCast(__zy_i64(vector) & 0xFF);
        return ZyInt.fromWord(@intFromPtr(__ZyIsrStubs.table[v]));
    }
    return ZyInt.fromI64(0);
}
fn __zy_bare_irq_install_isr_table(idt: anytype, dispatch_addr: anytype) void {
    __zy_bare_x86_only("install_isr_table");
    if (comptime __zy_arch == .x86_64) {
        @atomicStore(u64, &__zy_trap_dispatch, __zy_bare_word(u64, dispatch_addr), .release);
        for (0..256) |v| {
            __zy_bare_irq_set_gate_ex(idt, @as(i64, @intCast(v)), @as(i64, @bitCast(@as(u64, @intFromPtr(__ZyIsrStubs.table[v])))), @as(i64, 0), @as(i64, 0));
        }
    }
}
/// `load_idt(idt, entries)`: `lidt` with that table.
fn __zy_bare_irq_load_idt(idt: anytype, entries: anytype) void {
    __zy_bare_x86_only("load_idt");
    const Desc = packed struct { limit: u16, base: u64 };
    const d = Desc{ .limit = @intCast(16 * __zy_i64(entries) - 1), .base = __zy_bare_addr(idt) };
    asm volatile ("lidt (%[d])"
        :
        : [d] "r" (&d),
        : .{ .memory = true });
}

// ---- bare.alloc ----
/// `set_heap(base, size)`: objects and strings come from that region now.
fn __zy_bare_alloc_set_heap(base: anytype, size: anytype) void {
    __zy_core_set_heap(__zy_bare_addr(base), @intCast(__zy_i64(size)));
}
fn __zy_bare_alloc_heap_used() ZyInt {
    return ZyInt.fromI64(@intCast(__zy_core_fba.end_index));
}

// ---- bare.boot ----
fn __zy_bare_uefi_only(comptime what: []const u8) void {
    if (comptime !__zy_is_uefi) @compileError("bare.boot." ++ what ++ " is for UEFI programs (--target x86_64-uefi / aarch64-uefi)");
}
/// `uefi_print(s)`: text on the firmware console (`\n` becomes `\r\n`).
fn __zy_bare_boot_uefi_print(s: []const u8) void {
    __zy_bare_uefi_only("uefi_print");
    const uefi = std.os.uefi;
    const out = uefi.system_table.con_out orelse return;
    var buf: [128:0]u16 = undefined;
    var n: usize = 0;
    var it = std.unicode.Utf8View.initUnchecked(s).iterator();
    while (it.nextCodepoint()) |cp| {
        if (n + 3 >= buf.len) {
            buf[n] = 0;
            _ = out.outputString(buf[0..n :0]) catch {};
            n = 0;
        }
        if (cp == '\n') {
            buf[n] = '\r';
            n += 1;
        }
        buf[n] = if (cp < 0x10000) @intCast(cp) else '?';
        n += 1;
    }
    buf[n] = 0;
    _ = out.outputString(buf[0..n :0]) catch {};
}
/// `uefi_wait_key()`: waits for a key and gives its character code.
fn __zy_bare_boot_uefi_wait_key() ZyInt {
    __zy_bare_uefi_only("uefi_wait_key");
    const uefi = std.os.uefi;
    const in = uefi.system_table.con_in orelse return ZyInt.fromI64(0);
    const bs = uefi.system_table.boot_services orelse return ZyInt.fromI64(0);
    _ = bs.waitForEvent(&.{in.wait_for_key}) catch return ZyInt.fromI64(0);
    const k = in.readKeyStroke() catch return ZyInt.fromI64(0);
    return ZyInt.fromI64(k.unicode_char);
}
/// `boot_arg()`: the 64-bit argument passed in `%rdi` / `x0` / `a0` at `_start`.
fn __zy_bare_boot_boot_arg() ZyInt {
    return ZyInt.fromWord(__zy_boot_arg);
}
/// `uefi_alloc_pages(pages)`: allocate `pages` 4 KiB pages of UEFI loader data.
fn __zy_bare_boot_uefi_alloc_pages(pages: anytype) ZyInt {
    __zy_bare_uefi_only("uefi_alloc_pages");
    const bs = std.os.uefi.system_table.boot_services orelse return ZyInt.fromI64(0);
    const n: usize = @intCast(__zy_i64(pages));
    const slice = bs.allocatePages(.any, .loader_data, n) catch return ZyInt.fromI64(0);
    return ZyInt.fromWord(@intFromPtr(slice.ptr));
}
/// `uefi_alloc_at(phys_addr, pages)`: reserve `pages` 4 KiB pages at exact `phys_addr`.
fn __zy_bare_boot_uefi_alloc_at(phys_addr: anytype, pages: anytype) ZyInt {
    __zy_bare_uefi_only("uefi_alloc_at");
    const bs = std.os.uefi.system_table.boot_services orelse return ZyInt.fromI64(0);
    const addr: usize = @bitCast(__zy_i64(phys_addr));
    const n: usize = @intCast(__zy_i64(pages));
    const ptr: [*]align(4096) std.os.uefi.Page = @ptrFromInt(addr);
    const slice = bs.allocatePages(.{ .address = ptr }, .loader_data, n) catch return ZyInt.fromI64(0);
    return ZyInt.fromWord(@intFromPtr(slice.ptr));
}
/// `uefi_disable_watchdog()`: disables the UEFI boot watchdog timer.
fn __zy_bare_boot_uefi_disable_watchdog() void {
    __zy_bare_uefi_only("uefi_disable_watchdog");
    const bs = std.os.uefi.system_table.boot_services orelse return;
    _ = bs._setWatchdogTimer(0, 0, 0, null);
}
/// `uefi_free_pages(phys_addr, pages)`: returns UEFI loader pages to firmware.
fn __zy_bare_boot_uefi_free_pages(phys_addr: anytype, pages: anytype) void {
    __zy_bare_uefi_only("uefi_free_pages");
    const bs = std.os.uefi.system_table.boot_services orelse return;
    const addr: usize = @bitCast(__zy_i64(phys_addr));
    const n: usize = @intCast(__zy_i64(pages));
    if (addr == 0 or n == 0) return;
    const ptr: [*]align(4096) std.os.uefi.Page = @ptrFromInt(addr);
    bs.freePages(ptr[0..n]) catch {};
}
/// `uefi_gop_mode_count()`: number of Graphics Output Protocol modes (0 if unavailable).
fn __zy_bare_boot_uefi_gop_mode_count() ZyInt {
    __zy_bare_uefi_only("uefi_gop_mode_count");
    const uefi = std.os.uefi;
    const bs = uefi.system_table.boot_services orelse return ZyInt.fromI64(0);
    var gop_iface: ?*const anyopaque = null;
    if (bs._locateProtocol(&uefi.protocol.GraphicsOutput.guid, null, &gop_iface) != .success or gop_iface == null) {
        return ZyInt.fromI64(0);
    }
    const gop: *uefi.protocol.GraphicsOutput = @ptrCast(@alignCast(@constCast(gop_iface.?)));
    return ZyInt.fromI64(@intCast(gop.mode.max_mode));
}
/// `uefi_gop_query_mode(mode, out_buf)`: writes 4 u64s `[width, height, stride, fmt]`
/// where `fmt` is 0=RGBX, 1=BGRX, 2=other. Returns True on success.
fn __zy_bare_boot_uefi_gop_query_mode(mode: anytype, out_buf: anytype) bool {
    __zy_bare_uefi_only("uefi_gop_query_mode");
    const uefi = std.os.uefi;
    const bs = uefi.system_table.boot_services orelse return false;
    var gop_iface: ?*const anyopaque = null;
    if (bs._locateProtocol(&uefi.protocol.GraphicsOutput.guid, null, &gop_iface) != .success or gop_iface == null) {
        return false;
    }
    const gop: *uefi.protocol.GraphicsOutput = @ptrCast(@alignCast(@constCast(gop_iface.?)));
    const m: u32 = __zy_bare_word(u32, mode);
    if (m >= gop.mode.max_mode) return false;
    const mi = gop.queryMode(m) catch return false;
    const dst: [*]align(1) u64 = @ptrFromInt(__zy_bare_addr(out_buf));
    dst[0] = mi.horizontal_resolution;
    dst[1] = mi.vertical_resolution;
    dst[2] = mi.pixels_per_scan_line;
    dst[3] = switch (mi.pixel_format) {
        .red_green_blue_reserved_8_bit_per_color => 0,
        .blue_green_red_reserved_8_bit_per_color => 1,
        else => 2,
    };
    return true;
}
/// `uefi_gop_set_mode(mode)`: switches GOP framebuffer mode.
fn __zy_bare_boot_uefi_gop_set_mode(mode: anytype) bool {
    __zy_bare_uefi_only("uefi_gop_set_mode");
    const uefi = std.os.uefi;
    const bs = uefi.system_table.boot_services orelse return false;
    var gop_iface: ?*const anyopaque = null;
    if (bs._locateProtocol(&uefi.protocol.GraphicsOutput.guid, null, &gop_iface) != .success or gop_iface == null) {
        return false;
    }
    const gop: *uefi.protocol.GraphicsOutput = @ptrCast(@alignCast(@constCast(gop_iface.?)));
    const m: u32 = __zy_bare_word(u32, mode);
    if (m >= gop.mode.max_mode) return false;
    if (m == gop.mode.mode) return true;
    gop.setMode(m) catch return false;
    return true;
}
/// `uefi_gop_info(out_buf)`: writes 7 u64s `[fb_base, fb_size, width, height, stride, fmt, cur_mode]`.
fn __zy_bare_boot_uefi_gop_info(out_buf: anytype) bool {
    __zy_bare_uefi_only("uefi_gop_info");
    const uefi = std.os.uefi;
    const bs = uefi.system_table.boot_services orelse return false;
    var gop_iface: ?*const anyopaque = null;
    if (bs._locateProtocol(&uefi.protocol.GraphicsOutput.guid, null, &gop_iface) != .success or gop_iface == null) {
        return false;
    }
    const gop: *uefi.protocol.GraphicsOutput = @ptrCast(@alignCast(@constCast(gop_iface.?)));
    const dst: [*]align(1) u64 = @ptrFromInt(__zy_bare_addr(out_buf));
    dst[0] = gop.mode.frame_buffer_base;
    dst[1] = gop.mode.frame_buffer_size;
    dst[2] = gop.mode.info.horizontal_resolution;
    dst[3] = gop.mode.info.vertical_resolution;
    dst[4] = gop.mode.info.pixels_per_scan_line;
    dst[5] = switch (gop.mode.info.pixel_format) {
        .red_green_blue_reserved_8_bit_per_color => 0,
        .blue_green_red_reserved_8_bit_per_color => 1,
        else => 2,
    };
    dst[6] = gop.mode.mode;
    return gop.mode.frame_buffer_base != 0 and gop.mode.frame_buffer_size != 0;
}
/// `uefi_config_table(guid_lo, guid_hi)`: looks up a UEFI Configuration Table
/// entry by its raw 128-bit little-endian GUID (`guid_lo` = bytes 0..7,
/// `guid_hi` = bytes 8..15). Returns the vendor table address or 0.
fn __zy_bare_boot_uefi_config_table(guid_lo: anytype, guid_hi: anytype) ZyInt {
    __zy_bare_uefi_only("uefi_config_table");
    const st = std.os.uefi.system_table;
    const want_lo: u64 = __zy_bare_word(u64, guid_lo);
    const want_hi: u64 = __zy_bare_word(u64, guid_hi);
    for (0..st.number_of_table_entries) |ci| {
        const ct = st.configuration_table[ci];
        const raw: [2]u64 = @bitCast(ct.vendor_guid);
        if (raw[0] == want_lo and raw[1] == want_hi) {
            return ZyInt.fromWord(@intFromPtr(ct.vendor_table));
        }
    }
    return ZyInt.fromI64(0);
}
/// `uefi_runtime_services()`: returns the UEFI Runtime Services table address.
fn __zy_bare_boot_uefi_runtime_services() ZyInt {
    __zy_bare_uefi_only("uefi_runtime_services");
    return ZyInt.fromWord(@intFromPtr(std.os.uefi.system_table.runtime_services));
}
/// `uefi_load_file(path, out_size_ptr)`: loads a file from the boot ESP volume
/// (via LoadedImage -> SimpleFileSystem) into freshly allocated loader-data
/// pages. Writes byte length to `*u64(out_size_ptr)` if non-zero and returns
/// the physical buffer address (0 on error).
fn __zy_bare_boot_uefi_load_file(path: []const u8, out_size_ptr: anytype) ZyInt {
    __zy_bare_uefi_only("uefi_load_file");
    const uefi = std.os.uefi;
    const bs = uefi.system_table.boot_services orelse return ZyInt.fromI64(0);
    var li_ptr: ?*anyopaque = null;
    if (bs._handleProtocol(uefi.handle, &uefi.protocol.LoadedImage.guid, &li_ptr) != .success or li_ptr == null) return ZyInt.fromI64(0);
    const li: *uefi.protocol.LoadedImage = @ptrCast(@alignCast(li_ptr.?));
    const dev_handle = li.device_handle orelse return ZyInt.fromI64(0);
    var sfs_ptr: ?*anyopaque = null;
    if (bs._handleProtocol(dev_handle, &uefi.protocol.SimpleFileSystem.guid, &sfs_ptr) != .success or sfs_ptr == null) return ZyInt.fromI64(0);
    const sfs: *uefi.protocol.SimpleFileSystem = @ptrCast(@alignCast(sfs_ptr.?));
    const root = sfs.openVolume() catch return ZyInt.fromI64(0);
    defer root.close() catch {};

    var wpath: [256:0]u16 = undefined;
    var wi: usize = 0;
    for (path) |ch| {
        if (wi + 1 >= wpath.len) break;
        wpath[wi] = if (ch == '/') '\\' else ch;
        wi += 1;
    }
    wpath[wi] = 0;
    const f = root.open(wpath[0..wi :0], .read, .{}) catch return ZyInt.fromI64(0);
    defer f.close() catch {};
    var fbuf: [512]u8 align(@alignOf(uefi.protocol.File.Info.File)) = undefined;
    const finfo = f.getInfo(.file, &fbuf) catch return ZyInt.fromI64(0);
    const fsize: usize = @intCast(finfo.file_size);
    if (fsize == 0) return ZyInt.fromI64(0);
    const pages = (fsize + 4095) / 4096;
    const mem_slice = bs.allocatePages(.any, .loader_data, pages) catch return ZyInt.fromI64(0);
    const dst: [*]u8 = @ptrCast(mem_slice.ptr);
    @memset(dst[0 .. pages * 4096], 0);
    var off: usize = 0;
    while (off < fsize) {
        const got = f.read(dst[off..fsize]) catch return ZyInt.fromI64(0);
        if (got == 0) break;
        off += got;
    }
    const sz_addr = __zy_bare_addr(out_size_ptr);
    if (sz_addr != 0) @as(*align(1) u64, @ptrFromInt(sz_addr)).* = off;
    return ZyInt.fromWord(@intFromPtr(dst));
}
/// `uefi_exit_boot_services(out_mmap_buf, max_entries, out_count_ptr)`:
/// Captures the firmware memory map as raw 24-byte entries
/// `[phys_start: u64, num_pages: u64, efi_memory_type: u64]` into `out_mmap_buf`
/// (up to `max_entries`), stores the entry count at `*u64(out_count_ptr)`, and
/// executes the UEFI-spec `GetMemoryMap` + `ExitBootServices` retry loop.
fn __zy_bare_boot_uefi_exit_boot_services(out_mmap_buf: anytype, max_entries: anytype, out_count_ptr: anytype) bool {
    __zy_bare_uefi_only("uefi_exit_boot_services");
    const uefi = std.os.uefi;
    const bs = uefi.system_table.boot_services orelse return false;
    const mmap_pages = bs.allocatePages(.any, .loader_data, 16) catch return false;
    const mmap_buf: []align(@alignOf(uefi.tables.MemoryDescriptor)) u8 =
        @as([*]align(@alignOf(uefi.tables.MemoryDescriptor)) u8, @ptrCast(mmap_pages.ptr))[0 .. 16 * 4096];
    const out_addr = __zy_bare_addr(out_mmap_buf);
    const max_e: usize = @intCast(__zy_i64(max_entries));
    const cnt_addr = __zy_bare_addr(out_count_ptr);

    var attempt: usize = 0;
    while (attempt < 4) : (attempt += 1) {
        const mmap = bs.getMemoryMap(mmap_buf) catch return false;
        var out_idx: usize = 0;
        var it = mmap.iterator();
        while (it.next()) |md| {
            if (out_addr != 0 and out_idx < max_e) {
                const dst: [*]align(1) u64 = @ptrFromInt(out_addr);
                dst[out_idx * 3 + 0] = md.physical_start;
                dst[out_idx * 3 + 1] = md.number_of_pages;
                dst[out_idx * 3 + 2] = @intFromEnum(md.type);
                out_idx += 1;
            }
        }
        if (cnt_addr != 0) @as(*align(1) u64, @ptrFromInt(cnt_addr)).* = out_idx;
        if (bs._exitBootServices(uefi.handle, mmap.info.key) == .success) {
            return true;
        }
    }
    return false;
}
/// `bare.boot.multiboot2(arch=0, width=0, height=0, depth=0)`: emits a
/// Multiboot2 header in `.multiboot2` (codegen `emitBootHeaders` builds the
/// comptime struct; this runtime entry keeps the call site valid).
fn __zy_bare_boot_multiboot2(arch: anytype, width: anytype, height: anytype, depth: anytype) void {
    _ = arch;
    _ = width;
    _ = height;
    _ = depth;
    if (comptime @hasDecl(@This(), "__zy_multiboot2_header")) {
        std.mem.doNotOptimizeAway(&@field(@This(), "__zy_multiboot2_header"));
    }
}
/// Limine boot protocol request structs placed in `.limine_requests`, bounded
/// by `.limine_requests_start` and `.limine_requests_end` markers. Each
/// `bare.boot.limine_*()` helper returns the address of the `response` pointer
/// field so bare-metal code can inspect the bootloader response via `Ptr`/`bare.mem`.
const __ZyLimineReq = extern struct {
    id: [4]u64,
    revision: u64 = 0,
    response: usize = 0,
};
const __ZyLimineMarkers = struct {
    export const __zy_limine_start_marker: [4]u64 align(8) linksection(".limine_requests_start") = .{
        0xf6b8f4b39de7d1ae, 0xfab91a6940fcb9cf, 0x785c6ed015d3e316, 0x181e920a7852b9d9,
    };
    export const __zy_limine_end_marker: [2]u64 align(8) linksection(".limine_requests_end") = .{
        0xadc0e0531bb10d03, 0x9572709f31764c62,
    };
};
inline fn __zy_limine_touch_markers() void {
    std.mem.doNotOptimizeAway(&__ZyLimineMarkers.__zy_limine_start_marker);
    std.mem.doNotOptimizeAway(&__ZyLimineMarkers.__zy_limine_end_marker);
}
fn __zy_bare_boot_limine_base_revision(rev: anytype) __zy_py_int {
    __zy_limine_touch_markers();
    const Rev = struct {
        export var __zy_limine_base_rev: [3]u64 align(8) linksection(".limine_requests") = .{
            0xf9562b2d5c95a6c8, 0x6a7b384944536bdc, 3,
        };
    };
    std.mem.doNotOptimizeAway(&Rev.__zy_limine_base_rev);
    _ = rev;
    return __zy_py_int_of(@as(i64, @bitCast(Rev.__zy_limine_base_rev[2])));
}
fn __zy_bare_boot_limine_framebuffer() __zy_py_int {
    __zy_limine_touch_markers();
    const R = struct {
        export var __zy_limine_fb_req: __ZyLimineReq align(8) linksection(".limine_requests") = .{
            .id = .{ 0xc7b1dd30df4c8b88, 0x0a82e883a194f07b, 0x9d5827dcd881dd75, 0xa3148604f6fab11b },
        };
    };
    return __zy_py_int_of(@as(i64, @bitCast(@as(u64, @intFromPtr(&R.__zy_limine_fb_req.response)))));
}
fn __zy_bare_boot_limine_memmap() __zy_py_int {
    __zy_limine_touch_markers();
    const R = struct {
        export var __zy_limine_memmap_req: __ZyLimineReq align(8) linksection(".limine_requests") = .{
            .id = .{ 0xc7b1dd30df4c8b88, 0x0a82e883a194f07b, 0x67cf3d9d378a806f, 0xe304acdfc50c3c62 },
        };
    };
    return __zy_py_int_of(@as(i64, @bitCast(@as(u64, @intFromPtr(&R.__zy_limine_memmap_req.response)))));
}
fn __zy_bare_boot_limine_hhdm() __zy_py_int {
    __zy_limine_touch_markers();
    const R = struct {
        export var __zy_limine_hhdm_req: __ZyLimineReq align(8) linksection(".limine_requests") = .{
            .id = .{ 0xc7b1dd30df4c8b88, 0x0a82e883a194f07b, 0x48dcf1cb8ad2b852, 0x63984e959a98244b },
        };
    };
    return __zy_py_int_of(@as(i64, @bitCast(@as(u64, @intFromPtr(&R.__zy_limine_hhdm_req.response)))));
}
fn __zy_bare_boot_limine_rsdp() __zy_py_int {
    __zy_limine_touch_markers();
    const R = struct {
        export var __zy_limine_rsdp_req: __ZyLimineReq align(8) linksection(".limine_requests") = .{
            .id = .{ 0xc7b1dd30df4c8b88, 0x0a82e883a194f07b, 0xc5e77b6b397e7b43, 0x27637845accdcf3c },
        };
    };
    return __zy_py_int_of(@as(i64, @bitCast(@as(u64, @intFromPtr(&R.__zy_limine_rsdp_req.response)))));
}
fn __zy_bare_boot_limine_kernel_address() __zy_py_int {
    __zy_limine_touch_markers();
    const R = struct {
        export var __zy_limine_kaddr_req: __ZyLimineReq align(8) linksection(".limine_requests") = .{
            .id = .{ 0xc7b1dd30df4c8b88, 0x0a82e883a194f07b, 0x71ba76863cc55f63, 0xb2644a48c516a487 },
        };
    };
    return __zy_py_int_of(@as(i64, @bitCast(@as(u64, @intFromPtr(&R.__zy_limine_kaddr_req.response)))));
}
fn __zy_bare_boot_limine_module() __zy_py_int {
    __zy_limine_touch_markers();
    const R = struct {
        export var __zy_limine_mod_req: __ZyLimineReq align(8) linksection(".limine_requests") = .{
            .id = .{ 0xc7b1dd30df4c8b88, 0x0a82e883a194f07b, 0x3e7e279702be32af, 0xca1c4f3bd1280cee },
        };
    };
    return __zy_py_int_of(@as(i64, @bitCast(@as(u64, @intFromPtr(&R.__zy_limine_mod_req.response)))));
}
fn __zy_bare_boot_limine_mp() __zy_py_int {
    __zy_limine_touch_markers();
    const R = struct {
        export var __zy_limine_mp_req: __ZyLimineReq align(8) linksection(".limine_requests") = .{
            .id = .{ 0xc7b1dd30df4c8b88, 0x0a82e883a194f07b, 0x95a67b819a1b857e, 0xa0b61b723b6a73e0 },
        };
    };
    return __zy_py_int_of(@as(i64, @bitCast(@as(u64, @intFromPtr(&R.__zy_limine_mp_req.response)))));
}

// ---- bare.cap ----
/// A capability: the right to use one object, with a set of rights. It has
/// no numeric value a program can read or build (the compiler rejects
/// `int(cap)`, `Ptr[T](cap)`...), so it can only come from `mint` (in an
/// unsafe module) or be narrowed with `derive`.
const __ZyCap = struct {
    __id: u64,
    __rights: u32,
    pub const __zy_pyname = "Cap";
    fn __zy_str_m(_: __ZyCap) []const u8 {
        return "<capability>";
    }
};
fn __zy_bare_cap_mint(id: anytype, rights: anytype) __ZyCap {
    return .{ .__id = @bitCast(__zy_i64(id)), .__rights = @truncate(@as(u64, @bitCast(__zy_i64(rights)))) };
}
fn __zy_cap_rights(c: __ZyCap) ZyInt {
    return ZyInt.fromI64(c.__rights);
}
fn __zy_cap_has(c: __ZyCap, r: anytype) bool {
    const m: u32 = @truncate(@as(u64, @bitCast(__zy_i64(r))));
    return c.__rights & m == m;
}
/// `derive(mask)`: the same object with only the rights in `mask` it
/// already had (rights can be dropped, never added).
fn __zy_cap_derive(c: __ZyCap, mask: anytype) __ZyCap {
    const m: u32 = @truncate(@as(u64, @bitCast(__zy_i64(mask))));
    return .{ .__id = c.__id, .__rights = c.__rights & m };
}
fn __zy_cap_same(c: __ZyCap, o: __ZyCap) bool {
    return c.__id == o.__id;
}

// Seqlock on a `Ptr[u64]` counter: writers make it odd while they write;
// a reader retries when it changed (or was odd) during its read.
fn __zy_bare_atomic_seq_write_begin(p: anytype) void {
    _ = @atomicRmw(u64, &p.p.?[0], .Add, 1, .acquire);
    __zy_bare_atomic_fence();
}
fn __zy_bare_atomic_seq_write_end(p: anytype) void {
    __zy_bare_atomic_fence();
    _ = @atomicRmw(u64, &p.p.?[0], .Add, 1, .release);
}
fn __zy_bare_atomic_seq_read_begin(p: anytype) __zy_py_int {
    while (true) {
        const v = @atomicLoad(u64, &p.p.?[0], .acquire);
        if (v & 1 == 0) return __zy_py_int_of(@as(i64, @bitCast(v)));
        __zy_bare_cpu_pause();
    }
}
fn __zy_bare_atomic_seq_read_retry(p: anytype, start: anytype) bool {
    __zy_bare_atomic_fence();
    return @atomicLoad(u64, &p.p.?[0], .acquire) != @as(u64, @bitCast(__zy_i64(start)));
}

// ---- bare.cpu: caches and system registers ----
/// `cache_flush(addr)`: write the cache line holding `addr` back to memory
/// and drop it (DMA buffers, device memory shared with the CPU).
fn __zy_bare_cpu_cache_flush(a: anytype) void {
    const addr = __zy_bare_addr(a);
    switch (comptime __zy_arch) {
        .x86_64, .x86 => asm volatile ("clflush (%[a])"
            :
            : [a] "r" (addr),
            : .{ .memory = true }),
        .aarch64 => asm volatile ("dc civac, %[a]\n dsb sy"
            :
            : [a] "r" (addr),
            : .{ .memory = true }),
        else => __zy_bare_atomic_fence(),
    }
}
/// `cache_flush_all()`: every cache line (x86 `wbinvd`; ring 0 only).
fn __zy_bare_cpu_cache_flush_all() void {
    __zy_bare_x86_only("cache_flush_all");
    asm volatile ("wbinvd" ::: .{ .memory = true });
}
fn __zy_bare_aarch64_only(comptime what: []const u8) void {
    if (comptime __zy_arch != .aarch64) @compileError("bare.cpu." ++ what ++ " is an aarch64 register");
}
fn __zy_bare_riscv_only(comptime what: []const u8) void {
    if (comptime __zy_arch != .riscv64) @compileError("bare.cpu." ++ what ++ " is a riscv register");
}
fn __zy_bare_cpu_current_el() ZyInt {
    __zy_bare_aarch64_only("current_el");
    const v = asm volatile ("mrs %[r], CurrentEL"
        : [r] "=r" (-> u64),
    );
    return ZyInt.fromI64(@intCast(v >> 2));
}
fn __zy_bare_cpu_read_sctlr() ZyInt {
    __zy_bare_aarch64_only("read_sctlr");
    return ZyInt.fromI64(@bitCast(asm volatile ("mrs %[r], sctlr_el1"
        : [r] "=r" (-> u64),
    )));
}
fn __zy_bare_cpu_write_sctlr(v: anytype) void {
    __zy_bare_aarch64_only("write_sctlr");
    asm volatile ("msr sctlr_el1, %[v]\n isb"
        :
        : [v] "r" (__zy_bare_word(u64, v)),
        : .{ .memory = true });
}
fn __zy_bare_cpu_read_ttbr0() ZyInt {
    __zy_bare_aarch64_only("read_ttbr0");
    return ZyInt.fromWord(asm volatile ("mrs %[r], ttbr0_el1" : [r] "=r" (-> u64)));
}
fn __zy_bare_cpu_write_ttbr0(v: anytype) void {
    __zy_bare_aarch64_only("write_ttbr0");
    asm volatile ("msr ttbr0_el1, %[v]\n isb" : : [v] "r" (__zy_bare_word(u64, v)) : .{ .memory = true });
}
fn __zy_bare_cpu_read_ttbr1() ZyInt {
    __zy_bare_aarch64_only("read_ttbr1");
    return ZyInt.fromWord(asm volatile ("mrs %[r], ttbr1_el1" : [r] "=r" (-> u64)));
}
fn __zy_bare_cpu_write_ttbr1(v: anytype) void {
    __zy_bare_aarch64_only("write_ttbr1");
    asm volatile ("msr ttbr1_el1, %[v]\n isb" : : [v] "r" (__zy_bare_word(u64, v)) : .{ .memory = true });
}
fn __zy_bare_cpu_write_vbar(v: anytype) void {
    __zy_bare_aarch64_only("write_vbar");
    asm volatile ("msr vbar_el1, %[v]\n isb" : : [v] "r" (__zy_bare_word(u64, v)) : .{ .memory = true });
}
fn __zy_bare_cpu_read_tpidr() ZyInt {
    __zy_bare_aarch64_only("read_tpidr");
    return ZyInt.fromWord(asm volatile ("mrs %[r], tpidr_el1" : [r] "=r" (-> u64)));
}
fn __zy_bare_cpu_write_tpidr(v: anytype) void {
    __zy_bare_aarch64_only("write_tpidr");
    asm volatile ("msr tpidr_el1, %[v]" : : [v] "r" (__zy_bare_word(u64, v)) : .{ .memory = true });
}
fn __zy_bare_cpu_tlbi_all() void {
    __zy_bare_aarch64_only("tlbi_all");
    asm volatile ("dsb ishst\n tlbi vmalle1is\n dsb ish\n isb" ::: .{ .memory = true });
}
fn __zy_bare_alloc_lock_heap() void {
    __zy_core_lock_heap();
}
fn __zy_bare_cpu_read_satp() ZyInt {
    __zy_bare_riscv_only("read_satp");
    return ZyInt.fromI64(@bitCast(asm volatile ("csrr %[r], satp"
        : [r] "=r" (-> u64),
    )));
}
fn __zy_bare_cpu_write_satp(v: anytype) void {
    __zy_bare_riscv_only("write_satp");
    asm volatile ("csrw satp, %[v]\n sfence.vma"
        :
        : [v] "r" (__zy_bare_word(u64, v)),
        : .{ .memory = true });
}
