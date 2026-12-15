// nbody escrito a mano en Zig: la referencia contra la que se mide Zython.
const std = @import("std");

const PI = 3.14159265358979323;
const SOLAR_MASS = 4 * PI * PI;
const DPY = 365.24;

const Body = struct { x: f64, y: f64, z: f64, vx: f64, vy: f64, vz: f64, mass: f64 };

fn energy(b: []Body) f64 {
    var e: f64 = 0;
    for (b, 0..) |bi, i| {
        e += 0.5 * bi.mass * (bi.vx * bi.vx + bi.vy * bi.vy + bi.vz * bi.vz);
        for (b[i + 1 ..]) |bj| {
            const dx = bi.x - bj.x;
            const dy = bi.y - bj.y;
            const dz = bi.z - bj.z;
            e -= (bi.mass * bj.mass) / @sqrt(dx * dx + dy * dy + dz * dz);
        }
    }
    return e;
}

fn advance(b: []Body, dt: f64, steps: usize) void {
    for (0..steps) |_| {
        for (0..b.len) |i| {
            for (i + 1..b.len) |j| {
                const dx = b[i].x - b[j].x;
                const dy = b[i].y - b[j].y;
                const dz = b[i].z - b[j].z;
                const d2 = dx * dx + dy * dy + dz * dz;
                const mag = dt / (d2 * @sqrt(d2));
                const bm = b[i].mass * mag;
                const b2m = b[j].mass * mag;
                b[i].vx -= dx * b2m;
                b[i].vy -= dy * b2m;
                b[i].vz -= dz * b2m;
                b[j].vx += dx * bm;
                b[j].vy += dy * bm;
                b[j].vz += dz * bm;
            }
        }
        for (b) |*p| {
            p.x += dt * p.vx;
            p.y += dt * p.vy;
            p.z += dt * p.vz;
        }
    }
}

pub fn main() void {
    var b = [_]Body{
        .{ .x = 0, .y = 0, .z = 0, .vx = 0, .vy = 0, .vz = 0, .mass = SOLAR_MASS },
        .{ .x = 4.84143144246472090e+00, .y = -1.16032004402742839e+00, .z = -1.03622044471123109e-01, .vx = 1.66007664274403694e-03 * DPY, .vy = 7.69901118419740425e-03 * DPY, .vz = -6.90460016972063023e-05 * DPY, .mass = 9.54791938424326609e-04 * SOLAR_MASS },
        .{ .x = 8.34336671824457987e+00, .y = 4.12479856412430479e+00, .z = -4.03523417114321381e-01, .vx = -2.76742510726862411e-03 * DPY, .vy = 4.99852801234917238e-03 * DPY, .vz = 2.30417297573763929e-05 * DPY, .mass = 2.85885980666130812e-04 * SOLAR_MASS },
        .{ .x = 1.28943695621391310e+01, .y = -1.51111514016986312e+01, .z = -2.23307578892655734e-01, .vx = 2.96460137564761618e-03 * DPY, .vy = 2.37847173959480950e-03 * DPY, .vz = -2.96589568540237556e-05 * DPY, .mass = 4.36624404335156298e-05 * SOLAR_MASS },
        .{ .x = 1.53796971148509165e+01, .y = -2.59193146099879641e+01, .z = 1.79258772950371181e-01, .vx = 2.68067772490389322e-03 * DPY, .vy = 1.62824170038242295e-03 * DPY, .vz = -9.51592254519715870e-05 * DPY, .mass = 5.15138902046611451e-05 * SOLAR_MASS },
    };
    var px: f64 = 0;
    var py: f64 = 0;
    var pz: f64 = 0;
    for (b) |p| {
        px += p.vx * p.mass;
        py += p.vy * p.mass;
        pz += p.vz * p.mass;
    }
    b[0].vx = -px / SOLAR_MASS;
    b[0].vy = -py / SOLAR_MASS;
    b[0].vz = -pz / SOLAR_MASS;
    std.debug.print("{d:.9}\n", .{energy(&b)});
    advance(&b, 0.01, 5_000_000);
    std.debug.print("{d:.9}\n", .{energy(&b)});
}
