# goose bench "scene" (bench/cpp/scene.cpp, variant 0): a scene graph of the
# given depth (objects with child lists); 16 frames of animate, propagate the
# world transforms and gather them (exact arithmetic: integer translations,
# quarter-turn rotations).
import sys

M = 0xFFFFFFFFFFFFFFFF


def xs_next(x):
    x ^= (x << 13) & M
    x ^= x >> 7
    x ^= (x << 17) & M
    return x


FRAMES = 16
MAXKIDS = 4


class Xf:
    __slots__ = ("m", "t")

    def __init__(self, m, t):
        self.m = m
        self.t = t


def ident():
    return Xf([1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0], [0.0, 0.0, 0.0])


def rotation(seed):
    axis = seed % 3
    quarter = (seed >> 8) % 4
    c, s = 1.0, 0.0
    if quarter == 1:
        c, s = 0.0, 1.0
    elif quarter == 2:
        c, s = -1.0, 0.0
    elif quarter == 3:
        c, s = 0.0, -1.0
    if axis == 0:
        return [1.0, 0.0, 0.0, 0.0, c, -s, 0.0, s, c]
    if axis == 1:
        return [c, 0.0, s, 0.0, 1.0, 0.0, -s, 0.0, c]
    return [c, -s, 0.0, s, c, 0.0, 0.0, 0.0, 1.0]


def compose(p, l, w):
    pm, lm, wm = p.m, l.m, w.m
    for i in range(3):
        for j in range(3):
            s = 0.0
            for k in range(3):
                s = s + pm[i * 3 + k] * lm[k * 3 + j]
            wm[i * 3 + j] = s
    lt, pt, wt = l.t, p.t, w.t
    wt[0] = pm[0] * lt[0] + pm[1] * lt[1] + pm[2] * lt[2] + pt[0]
    wt[1] = pm[3] * lt[0] + pm[4] * lt[1] + pm[5] * lt[2] + pt[1]
    wt[2] = pm[6] * lt[0] + pm[7] * lt[1] + pm[8] * lt[2] + pt[2]


class Node:
    count = 0

    def __init__(self, local):
        self.id = Node.count
        Node.count += 1
        self.local = local
        self.world = ident()
        self.kids = []


def build(depth, seed):
    r = xs_next(seed)
    nd = Node(Xf(rotation(r), [float((r >> 16) % 9), float((r >> 24) % 9), float((r >> 32) % 9)]))
    if depth == 0:
        return nd
    n = 1 + (r >> 40) % MAXKIDS
    for i in range(n):
        nd.kids.append(build(depth - 1, xs_next((r + i) & M)))
    return nd


def animate(n, phase, step):
    if n.id % 7 == phase:
        n.local.t[0] = step
        n.local.t[2] = 8.0 - step
    for k in n.kids:
        animate(k, phase, step)


def update(n, parent):
    compose(parent, n.local, n.world)
    for k in n.kids:
        update(k, n.world)


def gather(n):
    t = n.world.t
    total = int(t[0] + t[1] + t[2])
    for k in n.kids:
        total += gather(k)
    return total


def main(depth):
    root = build(depth, 12345)
    total = 0
    for f in range(FRAMES):
        animate(root, f % 7, float(f % 5))
        update(root, ident())
        total += gather(root)
    print(Node.count)
    print(total)


main(int(sys.argv[1]) if len(sys.argv) > 1 else 12)
