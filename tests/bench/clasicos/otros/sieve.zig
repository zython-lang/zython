//! La criba de ../sieve.py, con tipos: un byte por posición (como la lista
//! de `bool` de Python), el tachado con paso `i` y la lista de primos.
const std = @import("std");
const out = @import("comun.zig").out;
const a = std.heap.c_allocator;

fn primesBelow(n: usize) std.ArrayList(u64) {
    const sieve = a.alloc(bool, n) catch @panic("sin memoria");
    defer a.free(sieve);
    @memset(sieve, true);
    sieve[0] = false;
    sieve[1] = false;
    var i: usize = 2;
    const lim: usize = @as(usize, @intFromFloat(@sqrt(@as(f64, @floatFromInt(n))))) + 1;
    while (i < lim) : (i += 1) {
        if (sieve[i]) {
            var j = i * i;
            while (j < n) : (j += i) sieve[j] = false;
        }
    }
    var primes: std.ArrayList(u64) = .empty;
    for (sieve, 0..) |p, k| if (p) primes.append(a, k) catch @panic("sin memoria");
    return primes;
}

pub fn main() void {
    var p = primesBelow(100_000_000);
    defer p.deinit(a);
    out("{d}\n", .{p.items.len});
}
