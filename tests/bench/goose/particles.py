# goose bench "particles" (bench/cpp/particles.cpp, variant 0): N particles as
# objects, 200 steps of gravity and a bouncing floor (exact in binary32 and
# binary64, so the checksum is the same as C++'s).
import sys

M = 0xFFFFFFFFFFFFFFFF


def xs_next(x):
    x ^= (x << 13) & M
    x ^= x >> 7
    x ^= (x << 17) & M
    return x

STEPS = 200


class P:
    __slots__ = ("px", "py", "pz", "vx", "vy", "vz")

    def __init__(self, px, py, pz, vx, vy, vz):
        self.px = px
        self.py = py
        self.pz = pz
        self.vx = vx
        self.vy = vy
        self.vz = vz


def main(n):
    r = 12345
    ps = []
    for _ in range(n):
        r = xs_next(r)
        ps.append(P(float(r % 1024), float((r >> 12) % 1024), float((r >> 24) % 1024),
                    ((r >> 36) % 256 - 128) / 16.0, ((r >> 44) % 256 - 128) / 16.0, ((r >> 52) % 256 - 128) / 16.0))
    for _ in range(STEPS):
        for p in ps:
            p.vy += -0.0625
            p.px += p.vx
            p.py += p.vy
            p.pz += p.vz
            if p.py < 0.0:
                p.py = -p.py
                p.vy = -(p.vy * 0.5)
    total = 0
    for p in ps:
        total += int(p.px * 16.0) + int(p.py * 16.0) + int(p.pz * 16.0)
    print(n)
    print(total)


main(int(sys.argv[1]) if len(sys.argv) > 1 else 100000)
