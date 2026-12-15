# Matemática vectorial con una clase de valor: 20 000 partículas bajo gravedad,
# rebotando en el suelo, 500 pasos. Lo típico del bucle de un motor de juegos.
import time


class Vec3:
    def __init__(self, x: float, y: float, z: float):
        self.x = x
        self.y = y
        self.z = z

    def __add__(self, o: "Vec3") -> "Vec3":
        return Vec3(self.x + o.x, self.y + o.y, self.z + o.z)

    def __sub__(self, o: "Vec3") -> "Vec3":
        return Vec3(self.x - o.x, self.y - o.y, self.z - o.z)

    def __mul__(self, k: float) -> "Vec3":
        return Vec3(self.x * k, self.y * k, self.z * k)

    def dot(self, o: "Vec3") -> float:
        return self.x * o.x + self.y * o.y + self.z * o.z


def main():
    n = 20000
    pos = [Vec3(float(i % 100), 10.0 + float(i % 7), float(i % 13)) for i in range(n)]
    vel = [Vec3(1.0, 0.0, -0.5) for i in range(n)]
    g = Vec3(0.0, -9.8, 0.0)
    dt = 0.01
    t0 = time.perf_counter()
    for paso in range(500):
        for i in range(n):
            v = vel[i] + g * dt
            p = pos[i] + v * dt
            if p.y < 0.0:
                p = Vec3(p.x, -p.y, p.z)
                v = Vec3(v.x, -v.y * 0.9, v.z)
            vel[i] = v
            pos[i] = p
    t1 = time.perf_counter()
    e = 0.0
    for i in range(n):
        e += vel[i].dot(vel[i])
    print(round(e, 3))
    print(round(pos[123].x, 4), round(pos[123].y, 4))
    print("ms", int((t1 - t0) * 1000))


main()
