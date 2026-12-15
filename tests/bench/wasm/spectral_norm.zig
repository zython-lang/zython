// spectral_norm escrito a mano en Zig: la referencia contra la que se mide Zython.
const std = @import("std");

inline fn evalA(i: usize, j: usize) f64 {
    return 1.0 / @as(f64, @floatFromInt((i + j) * (i + j + 1) / 2 + i + 1));
}

fn mulAv(v: []const f64, out: []f64) void {
    for (out, 0..) |*o, i| {
        var s: f64 = 0;
        for (v, 0..) |x, j| s += evalA(i, j) * x;
        o.* = s;
    }
}

fn mulAtv(v: []const f64, out: []f64) void {
    for (out, 0..) |*o, i| {
        var s: f64 = 0;
        for (v, 0..) |x, j| s += evalA(j, i) * x;
        o.* = s;
    }
}

pub fn main() void {
    const n = 2000;
    var u: [n]f64 = @splat(1.0);
    var v: [n]f64 = @splat(0.0);
    var tmp: [n]f64 = undefined;
    for (0..10) |_| {
        mulAv(&u, &tmp);
        mulAtv(&tmp, &v);
        mulAv(&v, &tmp);
        mulAtv(&tmp, &u);
    }
    var vbv: f64 = 0;
    var vv: f64 = 0;
    for (0..n) |i| {
        vbv += u[i] * v[i];
        vv += v[i] * v[i];
    }
    std.debug.print("{d:.9}\n", .{@sqrt(vbv / vv)});
}
