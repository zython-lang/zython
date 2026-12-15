//! Salida de los programas Zig de la tabla (a stdout, como `print`).
const std = @import("std");

pub fn out(comptime fmt: []const u8, args: anytype) void {
    var buf: [256]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, fmt, args) catch unreachable;
    _ = std.c.write(1, s.ptr, s.len);
}
