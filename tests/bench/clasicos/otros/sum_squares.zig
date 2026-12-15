//! La suma de cuadrados de ../sum_squares.py: el resultado (~3,3·10²⁶) no
//! cabe en 64 bits, así que se acumula en 128.
const out = @import("comun.zig").out;

pub fn main() void {
    var s: u128 = 0;
    var x: u64 = 0;
    while (x < 1_000_000_000) : (x += 1) s += @as(u128, x) * x;
    out("{d}\n", .{s});
}
