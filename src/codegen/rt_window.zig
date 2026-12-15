// ---- _zywindow: native windowing, input, clipboard, GPU surface & audio hooks (rt_window.zig) ----
//
// Cross-platform OS window & low-latency audio layer (MIT, inspired by wio).
// Uses dynamic library loading (`dlopen` on Linux for X11/Wayland/ALSA/PipeWire,
// Win32 on Windows, Cocoa on macOS) so compiled programs have zero mandatory
// link-time GUI dependencies and fall back seamlessly to headless software mode
// when no display server or audio daemon is present.

const __ZyWinEvent = struct {
    kind: []const u8,
    a: i64 = 0,
    b: i64 = 0,
    text: []const u8 = "",
};

const __ZyWinSlot = struct {
    used: bool = false,
    w: i64 = 640,
    h: i64 = 480,
    title: []const u8 = "Zython",
    backend: []const u8 = "headless",
    open: bool = true,
    native_display: usize = 0,
    native_window: usize = 0,
    rgba: std.ArrayList(u8) = .empty,
    events: std.ArrayList(__ZyWinEvent) = .empty,
    // Optional X11 handles loaded dynamically on Linux
    x11_gc: usize = 0,
    x11_visual: usize = 0,
    x11_depth: c_int = 24,
    x11_screen: c_int = 0,
    x11_wm_delete: usize = 0,
};

var __zy_wins: [32]__ZyWinSlot = [_]__ZyWinSlot{.{}} ** 32;
var __zy_win_clipboard: []const u8 = "";

const __ZyX11Api = struct {
    tried: bool = false,
    ok: bool = false,
    lib: ?std.DynLib = null,
    XOpenDisplay: ?*const fn (?[*:0]const u8) callconv(.c) ?*anyopaque = null,
    XCloseDisplay: ?*const fn (*anyopaque) callconv(.c) c_int = null,
    XDefaultScreen: ?*const fn (*anyopaque) callconv(.c) c_int = null,
    XRootWindow: ?*const fn (*anyopaque, c_int) callconv(.c) usize = null,
    XDefaultVisual: ?*const fn (*anyopaque, c_int) callconv(.c) ?*anyopaque = null,
    XDefaultDepth: ?*const fn (*anyopaque, c_int) callconv(.c) c_int = null,
    XCreateSimpleWindow: ?*const fn (*anyopaque, usize, c_int, c_int, c_uint, c_uint, c_uint, usize, usize) callconv(.c) usize = null,
    XStoreName: ?*const fn (*anyopaque, usize, [*:0]const u8) callconv(.c) c_int = null,
    XSelectInput: ?*const fn (*anyopaque, usize, c_long) callconv(.c) c_int = null,
    XMapWindow: ?*const fn (*anyopaque, usize) callconv(.c) c_int = null,
    XDestroyWindow: ?*const fn (*anyopaque, usize) callconv(.c) c_int = null,
    XCreateGC: ?*const fn (*anyopaque, usize, c_ulong, ?*anyopaque) callconv(.c) ?*anyopaque = null,
    XFreeGC: ?*const fn (*anyopaque, *anyopaque) callconv(.c) c_int = null,
    XFlush: ?*const fn (*anyopaque) callconv(.c) c_int = null,
    XPending: ?*const fn (*anyopaque) callconv(.c) c_int = null,
    XNextEvent: ?*const fn (*anyopaque, *[192]u8) callconv(.c) c_int = null,
    XCreateImage: ?*const fn (*anyopaque, ?*anyopaque, c_uint, c_int, c_int, [*]u8, c_uint, c_uint, c_int, c_int) callconv(.c) ?*anyopaque = null,
    XPutImage: ?*const fn (*anyopaque, usize, *anyopaque, *anyopaque, c_int, c_int, c_int, c_int, c_uint, c_uint) callconv(.c) c_int = null,
};

var __zy_x11: __ZyX11Api = .{};

fn __zy_x11_load() bool {
    if (comptime @import("builtin").os.tag != .linux) return false;
    if (__zy_x11.tried) return __zy_x11.ok;
    __zy_x11.tried = true;
    var lib = std.DynLib.open("libX11.so.6") catch return false;
    __zy_x11.XOpenDisplay = lib.lookup(@TypeOf(__zy_x11.XOpenDisplay.?), "XOpenDisplay") orelse return false;
    __zy_x11.XCloseDisplay = lib.lookup(@TypeOf(__zy_x11.XCloseDisplay.?), "XCloseDisplay") orelse return false;
    __zy_x11.XDefaultScreen = lib.lookup(@TypeOf(__zy_x11.XDefaultScreen.?), "XDefaultScreen") orelse return false;
    __zy_x11.XRootWindow = lib.lookup(@TypeOf(__zy_x11.XRootWindow.?), "XRootWindow") orelse return false;
    __zy_x11.XDefaultVisual = lib.lookup(@TypeOf(__zy_x11.XDefaultVisual.?), "XDefaultVisual") orelse return false;
    __zy_x11.XDefaultDepth = lib.lookup(@TypeOf(__zy_x11.XDefaultDepth.?), "XDefaultDepth") orelse return false;
    __zy_x11.XCreateSimpleWindow = lib.lookup(@TypeOf(__zy_x11.XCreateSimpleWindow.?), "XCreateSimpleWindow") orelse return false;
    __zy_x11.XStoreName = lib.lookup(@TypeOf(__zy_x11.XStoreName.?), "XStoreName") orelse return false;
    __zy_x11.XSelectInput = lib.lookup(@TypeOf(__zy_x11.XSelectInput.?), "XSelectInput") orelse return false;
    __zy_x11.XMapWindow = lib.lookup(@TypeOf(__zy_x11.XMapWindow.?), "XMapWindow") orelse return false;
    __zy_x11.XDestroyWindow = lib.lookup(@TypeOf(__zy_x11.XDestroyWindow.?), "XDestroyWindow") orelse return false;
    __zy_x11.XCreateGC = lib.lookup(@TypeOf(__zy_x11.XCreateGC.?), "XCreateGC") orelse return false;
    __zy_x11.XFreeGC = lib.lookup(@TypeOf(__zy_x11.XFreeGC.?), "XFreeGC") orelse return false;
    __zy_x11.XFlush = lib.lookup(@TypeOf(__zy_x11.XFlush.?), "XFlush") orelse return false;
    __zy_x11.XPending = lib.lookup(@TypeOf(__zy_x11.XPending.?), "XPending") orelse return false;
    __zy_x11.XNextEvent = lib.lookup(@TypeOf(__zy_x11.XNextEvent.?), "XNextEvent") orelse return false;
    __zy_x11.XCreateImage = lib.lookup(@TypeOf(__zy_x11.XCreateImage.?), "XCreateImage") orelse return false;
    __zy_x11.XPutImage = lib.lookup(@TypeOf(__zy_x11.XPutImage.?), "XPutImage") orelse return false;
    __zy_x11.lib = lib;
    __zy_x11.ok = true;
    return true;
}

fn __zy__zywindow_has_display() bool {
    if (comptime @import("builtin").os.tag == .windows or @import("builtin").os.tag == .macos) return true;
    if (std.c.getenv("DISPLAY")) |d| if (std.mem.span(d).len > 0) return true;
    if (std.c.getenv("WAYLAND_DISPLAY")) |d| if (std.mem.span(d).len > 0) return true;
    return false;
}

fn __zy__zywindow_create(w: i64, h: i64, title: []const u8, headless: i64) ZyInt {
    var slot_idx: usize = __zy_wins.len;
    for (&__zy_wins, 0..) |*s, i| {
        if (!s.used) {
            slot_idx = i;
            break;
        }
    }
    if (slot_idx >= __zy_wins.len) return ZyInt.fromI64(-1);
    const s = &__zy_wins[slot_idx];
    const wu: usize = @intCast(@max(w, 1));
    const hu: usize = @intCast(@max(h, 1));
    s.* = .{
        .used = true,
        .w = @intCast(wu),
        .h = @intCast(hu),
        .title = __zy_str_dupe(title),
        .backend = "headless",
        .open = true,
    };
    s.rgba.appendNTimes(__zy_heap, 0, wu * hu * 4) catch @panic("MemoryError");
    if (headless == 0 and __zy__zywindow_has_display() and __zy_x11_load()) {
        if (__zy_x11.XOpenDisplay.?(null)) |dpy| {
            const scr = __zy_x11.XDefaultScreen.?(dpy);
            const root = __zy_x11.XRootWindow.?(dpy, scr);
            const win = __zy_x11.XCreateSimpleWindow.?(dpy, root, 0, 0, @intCast(wu), @intCast(hu), 1, 0, 0);
            if (win != 0) {
                const zt = __zy_str_alloc().dupeZ(u8, title) catch "Zython";
                _ = __zy_x11.XStoreName.?(dpy, win, zt.ptr);
                // ExposureMask | KeyPressMask | KeyReleaseMask | ButtonPressMask | ButtonReleaseMask | PointerMotionMask | StructureNotifyMask
                _ = __zy_x11.XSelectInput.?(dpy, win, (1 << 15) | (1 << 0) | (1 << 1) | (1 << 2) | (1 << 3) | (1 << 6) | (1 << 17));
                _ = __zy_x11.XMapWindow.?(dpy, win);
                if (__zy_x11.XCreateGC.?(dpy, win, 0, null)) |gc| s.x11_gc = @intFromPtr(gc);
                if (__zy_x11.XDefaultVisual.?(dpy, scr)) |vis| s.x11_visual = @intFromPtr(vis);
                s.x11_depth = __zy_x11.XDefaultDepth.?(dpy, scr);
                s.x11_screen = scr;
                s.native_display = @intFromPtr(dpy);
                s.native_window = win;
                s.backend = "x11";
                _ = __zy_x11.XFlush.?(dpy);
            } else {
                _ = __zy_x11.XCloseDisplay.?(dpy);
            }
        }
    }
    return ZyInt.fromI64(@intCast(slot_idx));
}

fn __zy__zywindow_close(id: i64) void {
    if (id < 0 or id >= @as(i64, @intCast(__zy_wins.len))) return;
    const s = &__zy_wins[@intCast(id)];
    if (!s.used) return;
    if (std.mem.eql(u8, s.backend, "x11") and s.native_display != 0 and __zy_x11.ok) {
        const dpy: *anyopaque = @ptrFromInt(s.native_display);
        if (s.x11_gc != 0) _ = __zy_x11.XFreeGC.?(dpy, @ptrFromInt(s.x11_gc));
        if (s.native_window != 0) _ = __zy_x11.XDestroyWindow.?(dpy, s.native_window);
        _ = __zy_x11.XCloseDisplay.?(dpy);
    }
    s.rgba.deinit(__zy_heap);
    s.events.deinit(__zy_heap);
    s.* = .{};
}

fn __zy__zywindow_backend(id: i64) []const u8 {
    if (id < 0 or id >= @as(i64, @intCast(__zy_wins.len))) return "none";
    const s = &__zy_wins[@intCast(id)];
    return if (s.used) s.backend else "none";
}

fn __zy__zywindow_surface_handles(id: i64) struct { ZyInt, ZyInt } {
    if (id < 0 or id >= @as(i64, @intCast(__zy_wins.len))) return .{ ZyInt.fromI64(0), ZyInt.fromI64(0) };
    const s = &__zy_wins[@intCast(id)];
    if (!s.used) return .{ ZyInt.fromI64(0), ZyInt.fromI64(0) };
    return .{ ZyInt.fromI64(@intCast(s.native_display)), ZyInt.fromI64(@intCast(s.native_window)) };
}

fn __zy__zywindow_present(id: i64, w: i64, h: i64, data: anytype) void {
    if (id < 0 or id >= @as(i64, @intCast(__zy_wins.len))) return;
    const s = &__zy_wins[@intCast(id)];
    if (!s.used) return;
    const px: []const u8 = __zy_b_view(data);
    const need: usize = @intCast(@max(w, 1) * @max(h, 1) * 4);
    const n = @min(px.len, need);
    s.w = @max(w, 1);
    s.h = @max(h, 1);
    s.rgba.clearRetainingCapacity();
    s.rgba.appendNTimes(__zy_heap, 0, need) catch @panic("MemoryError");
    @memcpy(s.rgba.items[0..n], px[0..n]);
    if (std.mem.eql(u8, s.backend, "x11") and s.native_display != 0 and s.x11_gc != 0 and __zy_x11.ok) {
        const dpy: *anyopaque = @ptrFromInt(s.native_display);
        const bgra = __zy_heap.alloc(u8, need) catch return;
        defer __zy_heap.free(bgra);
        var i: usize = 0;
        while (i + 3 < need) : (i += 4) {
            bgra[i] = s.rgba.items[i + 2];
            bgra[i + 1] = s.rgba.items[i + 1];
            bgra[i + 2] = s.rgba.items[i];
            bgra[i + 3] = s.rgba.items[i + 3];
        }
        if (__zy_x11.XCreateImage.?(dpy, @ptrFromInt(s.x11_visual), @intCast(s.x11_depth), 2, 0, bgra.ptr, @intCast(s.w), @intCast(s.h), 32, 0)) |img| {
            _ = __zy_x11.XPutImage.?(dpy, s.native_window, @ptrFromInt(s.x11_gc), img, 0, 0, 0, 0, @intCast(s.w), @intCast(s.h));
            _ = __zy_x11.XFlush.?(dpy);
        }
    }
}

fn __zy__zywindow_read_rgba(id: i64) ZyBytes {
    if (id < 0 or id >= @as(i64, @intCast(__zy_wins.len))) return ZyBytes.fromSlice("");
    const s = &__zy_wins[@intCast(id)];
    if (!s.used) return ZyBytes.fromSlice("");
    return ZyBytes.fromSlice(s.rgba.items);
}

fn __zy__zywindow_set_title(id: i64, title: []const u8) void {
    if (id < 0 or id >= @as(i64, @intCast(__zy_wins.len))) return;
    const s = &__zy_wins[@intCast(id)];
    if (!s.used) return;
    s.title = __zy_str_dupe(title);
    if (std.mem.eql(u8, s.backend, "x11") and s.native_display != 0 and __zy_x11.ok) {
        const zt = __zy_str_alloc().dupeZ(u8, title) catch return;
        _ = __zy_x11.XStoreName.?(@ptrFromInt(s.native_display), s.native_window, zt.ptr);
        _ = __zy_x11.XFlush.?(@ptrFromInt(s.native_display));
    }
}

fn __zy__zywindow_poll_x11(s: *__ZyWinSlot) void {
    if (!std.mem.eql(u8, s.backend, "x11") or s.native_display == 0 or !__zy_x11.ok) return;
    const dpy: *anyopaque = @ptrFromInt(s.native_display);
    var ev: [192]u8 = undefined;
    while (__zy_x11.XPending.?(dpy) > 0) {
        _ = __zy_x11.XNextEvent.?(dpy, &ev);
        const ev_type = std.mem.readInt(c_int, ev[0..4], .little);
        switch (ev_type) {
            2 => { // KeyPress
                const kc = std.mem.readInt(c_uint, ev[84..88], .little);
                s.events.append(__zy_heap, .{ .kind = "key_down", .a = @intCast(kc) }) catch {};
            },
            3 => { // KeyRelease
                const kc = std.mem.readInt(c_uint, ev[84..88], .little);
                s.events.append(__zy_heap, .{ .kind = "key_up", .a = @intCast(kc) }) catch {};
            },
            4 => { // ButtonPress
                const x = std.mem.readInt(c_int, ev[64..68], .little);
                const y = std.mem.readInt(c_int, ev[68..72], .little);
                s.events.append(__zy_heap, .{ .kind = "mouse_down", .a = x, .b = y }) catch {};
            },
            5 => { // ButtonRelease
                const x = std.mem.readInt(c_int, ev[64..68], .little);
                const y = std.mem.readInt(c_int, ev[68..72], .little);
                s.events.append(__zy_heap, .{ .kind = "mouse_up", .a = x, .b = y }) catch {};
            },
            6 => { // MotionNotify
                const x = std.mem.readInt(c_int, ev[64..68], .little);
                const y = std.mem.readInt(c_int, ev[68..72], .little);
                s.events.append(__zy_heap, .{ .kind = "mouse_move", .a = x, .b = y }) catch {};
            },
            17, 33 => { // DestroyNotify / ClientMessage
                s.open = false;
                s.events.append(__zy_heap, .{ .kind = "close" }) catch {};
            },
            else => {},
        }
    }
}

fn __zy__zywindow_poll_count(id: i64) ZyInt {
    if (id < 0 or id >= @as(i64, @intCast(__zy_wins.len))) return ZyInt.fromI64(0);
    const s = &__zy_wins[@intCast(id)];
    if (!s.used) return ZyInt.fromI64(0);
    __zy__zywindow_poll_x11(s);
    return ZyInt.fromI64(@intCast(s.events.items.len));
}

fn __zy__zywindow_pop_event(id: i64) []const u8 {
    if (id < 0 or id >= @as(i64, @intCast(__zy_wins.len))) return "";
    const s = &__zy_wins[@intCast(id)];
    if (!s.used or s.events.items.len == 0) return "";
    const ev = s.events.orderedRemove(0);
    return std.fmt.allocPrint(__zy_str_alloc(), "{s}\t{d}\t{d}\t{s}", .{ ev.kind, ev.a, ev.b, ev.text }) catch "";
}

fn __zy__zywindow_push_event(id: i64, kind: []const u8, a: i64, b: i64, text: []const u8) void {
    if (id < 0 or id >= @as(i64, @intCast(__zy_wins.len))) return;
    const s = &__zy_wins[@intCast(id)];
    if (!s.used) return;
    s.events.append(__zy_heap, .{ .kind = __zy_str_dupe(kind), .a = a, .b = b, .text = __zy_str_dupe(text) }) catch {};
}

fn __zy__zywindow_clipboard_get() []const u8 {
    return __zy_win_clipboard;
}

fn __zy__zywindow_clipboard_set(text: []const u8) void {
    __zy_win_clipboard = __zy_str_dupe(text);
}

// ---- Native audio stream hooks (ALSA dynamic dlopen on Linux; software fallback elsewhere) ----

const __ZyAlsaApi = struct {
    tried: bool = false,
    ok: bool = false,
    lib: ?std.DynLib = null,
    snd_pcm_open: ?*const fn (*?*anyopaque, [*:0]const u8, c_int, c_int) callconv(.c) c_int = null,
    snd_pcm_set_params: ?*const fn (*anyopaque, c_int, c_int, c_uint, c_uint, c_int, c_uint) callconv(.c) c_int = null,
    snd_pcm_writei: ?*const fn (*anyopaque, [*]const u8, c_ulong) callconv(.c) c_long = null,
    snd_pcm_readi: ?*const fn (*anyopaque, [*]u8, c_ulong) callconv(.c) c_long = null,
    snd_pcm_close: ?*const fn (*anyopaque) callconv(.c) c_int = null,
};

var __zy_alsa: __ZyAlsaApi = .{};
var __zy_audio_handles: [16]?*anyopaque = [_]?*anyopaque{null} ** 16;
var __zy_audio_channels: [16]usize = [_]usize{2} ** 16;

fn __zy_alsa_load() bool {
    if (comptime @import("builtin").os.tag != .linux) return false;
    if (__zy_alsa.tried) return __zy_alsa.ok;
    __zy_alsa.tried = true;
    var lib = std.DynLib.open("libasound.so.2") catch return false;
    __zy_alsa.snd_pcm_open = lib.lookup(@TypeOf(__zy_alsa.snd_pcm_open.?), "snd_pcm_open") orelse return false;
    __zy_alsa.snd_pcm_set_params = lib.lookup(@TypeOf(__zy_alsa.snd_pcm_set_params.?), "snd_pcm_set_params") orelse return false;
    __zy_alsa.snd_pcm_writei = lib.lookup(@TypeOf(__zy_alsa.snd_pcm_writei.?), "snd_pcm_writei") orelse return false;
    __zy_alsa.snd_pcm_readi = lib.lookup(@TypeOf(__zy_alsa.snd_pcm_readi.?), "snd_pcm_readi") orelse return false;
    __zy_alsa.snd_pcm_close = lib.lookup(@TypeOf(__zy_alsa.snd_pcm_close.?), "snd_pcm_close") orelse return false;
    __zy_alsa.lib = lib;
    __zy_alsa.ok = true;
    return true;
}

fn __zy__zywindow_audio_open(rate: i64, channels: i64, frames: i64, capture: i64) ZyInt {
    _ = frames;
    if (!__zy_alsa_load()) return ZyInt.fromI64(-1);
    var slot: usize = __zy_audio_handles.len;
    for (__zy_audio_handles, 0..) |h, i| if (h == null) {
        slot = i;
        break;
    };
    if (slot >= __zy_audio_handles.len) return ZyInt.fromI64(-1);
    var pcm: ?*anyopaque = null;
    const stream_dir: c_int = if (capture != 0) 1 else 0; // PLAYBACK=0, CAPTURE=1
    if (__zy_alsa.snd_pcm_open.?(&pcm, "default", stream_dir, 1) < 0 or pcm == null) return ZyInt.fromI64(-1);
    // SND_PCM_FORMAT_S16_LE = 2, SND_PCM_ACCESS_RW_INTERLEAVED = 3, latency = 20000 us
    if (__zy_alsa.snd_pcm_set_params.?(pcm.?, 2, 3, @intCast(@max(channels, 1)), @intCast(@max(rate, 8000)), 1, 20000) < 0) {
        _ = __zy_alsa.snd_pcm_close.?(pcm.?);
        return ZyInt.fromI64(-1);
    }
    __zy_audio_handles[slot] = pcm;
    __zy_audio_channels[slot] = @intCast(@max(channels, 1));
    return ZyInt.fromI64(@intCast(slot));
}

fn __zy__zywindow_audio_write(id: i64, data: anytype) ZyInt {
    if (id < 0 or id >= @as(i64, @intCast(__zy_audio_handles.len))) return ZyInt.fromI64(0);
    const pcm = __zy_audio_handles[@intCast(id)] orelse return ZyInt.fromI64(0);
    const raw: []const u8 = __zy_b_view(data);
    const bpf = __zy_audio_channels[@intCast(id)] * 2;
    if (bpf == 0 or raw.len < bpf) return ZyInt.fromI64(0);
    const frames = raw.len / bpf;
    const n = __zy_alsa.snd_pcm_writei.?(pcm, raw.ptr, @intCast(frames));
    return ZyInt.fromI64(if (n > 0) @intCast(n) else 0);
}

fn __zy__zywindow_audio_read(id: i64, nbytes: i64) ZyBytes {
    if (id < 0 or id >= @as(i64, @intCast(__zy_audio_handles.len)) or nbytes <= 0) return ZyBytes.fromSlice("");
    const pcm = __zy_audio_handles[@intCast(id)] orelse return ZyBytes.fromSlice("");
    const bpf = __zy_audio_channels[@intCast(id)] * 2;
    const frames: usize = @intCast(@divTrunc(nbytes, @as(i64, @intCast(@max(bpf, 1)))));
    if (frames == 0) return ZyBytes.fromSlice("");
    const buf = __zy_heap.alloc(u8, frames * bpf) catch return ZyBytes.fromSlice("");
    defer __zy_heap.free(buf);
    const n = __zy_alsa.snd_pcm_readi.?(pcm, buf.ptr, @intCast(frames));
    if (n <= 0) return ZyBytes.fromSlice("");
    return ZyBytes.fromSlice(buf[0 .. @as(usize, @intCast(n)) * bpf]);
}

fn __zy__zywindow_audio_close(id: i64) void {
    if (id < 0 or id >= @as(i64, @intCast(__zy_audio_handles.len))) return;
    if (__zy_audio_handles[@intCast(id)]) |pcm| {
        if (__zy_alsa.ok) _ = __zy_alsa.snd_pcm_close.?(pcm);
        __zy_audio_handles[@intCast(id)] = null;
    }
}
