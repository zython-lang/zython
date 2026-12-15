//! spectral-norm: el mismo algoritmo que ../spectral_norm.py, con tipos.
const std = @import("std");
const out = @import("comun.zig").out;

fn evalA(i: i64, j: i64) f64 {
    return 1.0 / @as(f64, @floatFromInt(@divFloor((i + j) * (i + j + 1), 2) + i + 1));
}

fn mulAv(v: []const f64, o: []f64) void {
    for (o, 0..) |*r, i| {
        var s: f64 = 0;
        for (v, 0..) |x, j| s += evalA(@intCast(i), @intCast(j)) * x;
        r.* = s;
    }
}

fn mulAtv(v: []const f64, o: []f64) void {
    for (o, 0..) |*r, i| {
        var s: f64 = 0;
        for (v, 0..) |x, j| s += evalA(@intCast(j), @intCast(i)) * x;
        r.* = s;
    }
}

fn mulAtAv(v: []const f64, o: []f64, tmp: []f64) void {
    mulAv(v, tmp);
    mulAtv(tmp, o);
}

pub fn main() void {
    const n = 2000;
    var u: [n]f64 = @splat(1.0);
    var v: [n]f64 = @splat(0.0);
    var tmp: [n]f64 = @splat(0.0);
    for (0..10) |_| {
        mulAtAv(&u, &v, &tmp);
        mulAtAv(&v, &u, &tmp);
    }
    var vbv: f64 = 0;
    var vv: f64 = 0;
    for (0..n) |i| {
        vbv += u[i] * v[i];
        vv += v[i] * v[i];
    }
    out("{d:.9}\n", .{@sqrt(vbv / vv)});
}
