// fannkuch escrito a mano en Zig: la referencia contra la que se mide Zython.
const std = @import("std");

fn fannkuch(n: usize) struct { i64, i64 } {
    var perm1: [16]i64 = undefined;
    var count: [16]i64 = @splat(0);
    var perm: [16]i64 = @splat(0);
    for (0..n) |i| perm1[i] = @intCast(i);
    var max_flips: i64 = 0;
    var checksum: i64 = 0;
    var r: usize = n;
    var perm_count: i64 = 0;
    while (true) {
        while (r != 1) : (r -= 1) count[r - 1] = @intCast(r);
        for (0..n) |i| perm[i] = perm1[i];
        var flips: i64 = 0;
        var k: usize = @intCast(perm[0]);
        while (k != 0) {
            var i: usize = 0;
            var j: usize = k;
            while (i < j) : ({
                i += 1;
                j -= 1;
            }) std.mem.swap(i64, &perm[i], &perm[j]);
            flips += 1;
            k = @intCast(perm[0]);
        }
        max_flips = @max(max_flips, flips);
        checksum += if (@mod(perm_count, 2) == 0) flips else -flips;
        while (true) {
            if (r == n) return .{ checksum, max_flips };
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
    const n: usize = 10;
    const res = fannkuch(n);
    std.debug.print("{d}\nPfannkuchen({d}) = {d}\n", .{ res[0], n, res[1] });
}
