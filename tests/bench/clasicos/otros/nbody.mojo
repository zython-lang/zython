# n-body: el mismo algoritmo que ../nbody.py, con tipos.
from std.math import sqrt

comptime PI = 3.14159265358979323
comptime SOLAR_MASS = 4 * PI * PI
comptime DAYS_PER_YEAR = 365.24


@fieldwise_init
struct Body(Copyable, Movable):
    var x: Float64
    var y: Float64
    var z: Float64
    var vx: Float64
    var vy: Float64
    var vz: Float64
    var mass: Float64


def make_bodies() -> List[Body]:
    var b = List[Body]()
    b.append(Body(0.0, 0.0, 0.0, 0.0, 0.0, 0.0, SOLAR_MASS))
    b.append(Body(4.84143144246472090e+00, -1.16032004402742839e+00, -1.03622044471123109e-01,
                  1.66007664274403694e-03 * DAYS_PER_YEAR, 7.69901118419740425e-03 * DAYS_PER_YEAR,
                  -6.90460016972063023e-05 * DAYS_PER_YEAR, 9.54791938424326609e-04 * SOLAR_MASS))
    b.append(Body(8.34336671824457987e+00, 4.12479856412430479e+00, -4.03523417114321381e-01,
                  -2.76742510726862411e-03 * DAYS_PER_YEAR, 4.99852801234917238e-03 * DAYS_PER_YEAR,
                  2.30417297573763929e-05 * DAYS_PER_YEAR, 2.85885980666130812e-04 * SOLAR_MASS))
    b.append(Body(1.28943695621391310e+01, -1.51111514016986312e+01, -2.23307578892655734e-01,
                  2.96460137564761618e-03 * DAYS_PER_YEAR, 2.37847173959480950e-03 * DAYS_PER_YEAR,
                  -2.96589568540237556e-05 * DAYS_PER_YEAR, 4.36624404335156298e-05 * SOLAR_MASS))
    b.append(Body(1.53796971148509165e+01, -2.59193146099879641e+01, 1.79258772950371181e-01,
                  2.68067772490389322e-03 * DAYS_PER_YEAR, 1.62824170038242295e-03 * DAYS_PER_YEAR,
                  -9.51592254519715870e-05 * DAYS_PER_YEAR, 5.15138902046611451e-05 * SOLAR_MASS))
    return b^


def offset_momentum(mut bodies: List[Body]):
    var px = 0.0
    var py = 0.0
    var pz = 0.0
    for i in range(len(bodies)):
        px += bodies[i].vx * bodies[i].mass
        py += bodies[i].vy * bodies[i].mass
        pz += bodies[i].vz * bodies[i].mass
    bodies[0].vx = -px / SOLAR_MASS
    bodies[0].vy = -py / SOLAR_MASS
    bodies[0].vz = -pz / SOLAR_MASS


def energy(bodies: List[Body]) -> Float64:
    var e = 0.0
    var n = len(bodies)
    for i in range(n):
        ref b = bodies[i]
        e += 0.5 * b.mass * (b.vx * b.vx + b.vy * b.vy + b.vz * b.vz)
        for j in range(i + 1, n):
            ref b2 = bodies[j]
            var dx = b.x - b2.x
            var dy = b.y - b2.y
            var dz = b.z - b2.z
            e -= (b.mass * b2.mass) / sqrt(dx * dx + dy * dy + dz * dz)
    return e


def advance(mut bodies: List[Body], dt: Float64, steps: Int):
    var n = len(bodies)
    for _ in range(steps):
        for i in range(n):
            for j in range(i + 1, n):
                var dx = bodies[i].x - bodies[j].x
                var dy = bodies[i].y - bodies[j].y
                var dz = bodies[i].z - bodies[j].z
                var d2 = dx * dx + dy * dy + dz * dz
                var mag = dt / (d2 * sqrt(d2))
                var bm = bodies[i].mass * mag
                var b2m = bodies[j].mass * mag
                bodies[i].vx -= dx * b2m
                bodies[i].vy -= dy * b2m
                bodies[i].vz -= dz * b2m
                bodies[j].vx += dx * bm
                bodies[j].vy += dy * bm
                bodies[j].vz += dz * bm
        for i in range(n):
            bodies[i].x += dt * bodies[i].vx
            bodies[i].y += dt * bodies[i].vy
            bodies[i].z += dt * bodies[i].vz


def fmt9(x: Float64) -> String:
    # `f"{x:.9f}"`: Mojo no tiene formato de coma fija.
    var neg = x < 0
    var m = Int(abs(x) * 1e9 + 0.5)
    var frac = String(m % 1_000_000_000)
    while frac.byte_length() < 9:
        frac = "0" + frac
    return ("-" if neg else "") + String(m // 1_000_000_000) + "." + frac


def main():
    var bodies = make_bodies()
    offset_momentum(bodies)
    print(fmt9(energy(bodies)))
    advance(bodies, 0.01, 5_000_000)
    print(fmt9(energy(bodies)))
