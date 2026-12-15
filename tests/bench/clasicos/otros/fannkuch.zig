//! fannkuch-redux: el mismo algoritmo que ../fannkuch.py, con tipos.
const std = @import("std");
const out = @import("comun.zig").out;

const Res = struct { checksum: i64, max_flips: i64 };

fn fannkuch(comptime n: usize) Res {
    var perm1: [n]usize = undefined;
    for (&perm1, 0..) |*p, i| p.* = i;
    var count: [n]usize = @splat(0);
    var perm: [n]usize = @splat(0);
    var max_flips: i64 = 0;
    var checksum: i64 = 0;
    var r: usize = n;
    var perm_count: usize = 0;
    while (true) {
        while (r != 1) {
            count[r - 1] = r;
            r -= 1;
        }
        perm = perm1;
        var flips: i64 = 0;
        var k = perm[0];
        while (k != 0) {
            var i: usize = 0;
            var j = k;
            while (i < j) {
                const t = perm[i];
                perm[i] = perm[j];
                perm[j] = t;
                i += 1;
                j -= 1;
            }
            flips += 1;
            k = perm[0];
        }
        if (flips > max_flips) max_flips = flips;
        if (perm_count % 2 == 0) checksum += flips else checksum -= flips;
        while (true) {
            if (r == n) return .{ .checksum = checksum, .max_flips = max_flips };
            const p0 = perm1[0];
            for (0..r) |i| perm1[i] = perm1[i + 1];
            perm1[r] = p0;
            count[r] -= 1;
            if (count[r] > 0) break;
            r += 1;
        }
        perm_count += 1;
    }
}

pub fn main() void {
    const n = 10;
    const res = fannkuch(n);
    out("{d}\nPfannkuchen({d}) = {d}\n", .{ res.checksum, n, res.max_flips });
}
