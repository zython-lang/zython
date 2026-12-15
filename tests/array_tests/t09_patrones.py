import math


class Particles:
    def __init__(self, n):
        self.pos = math.zeros((n, 2))
        self.vel = math.ones((n, 2)) * 0.5
        self.mass = math.arange(1, n + 1, dtype=float)

    def step(self, dt):
        self.pos += self.vel * dt
        self.vel *= 0.99

    def energy(self):
        return 0.5 * math.sum(self.mass * math.sum(self.vel ** 2, axis=1))


p = Particles(4)
for _ in range(10):
    p.step(0.1)
print(p.pos)
print(round(p.energy(), 6))

a = math.array([[1, 2, 3], [4, 5, 6]])
n, m = a.shape
print(n, m)
print(sum(a[0]), max(a[1]), min(a[:, 2]))
print(len(list(math.arange(3))), [int(v) for v in math.arange(3)])
print([float(v) for v in sorted(math.array([3.0, 1.0, 2.0]))])
for i, v in enumerate(math.array([10.0, 20.0])):
    print(i, v)
print(math.allclose(math.array([1.0, 2.0]), math.array([1.0, 2.0 + 1e-12])))
print(math.array_equal(math.arange(3), math.array([0, 1, 2])))
print((math.arange(4) == math.array([0, 1, 5, 3])).all())
print(math.abs(math.array([1.0, -2.0]) - math.array([0.5, 0.5])).max())
x = math.array([1, 2.5, 3])
print(x, x.dtype)
b = math.zeros((3, 3))
b[:, 0] += 1
b[1, :] -= 2
b[2, 2] = 7
print(b)
print(math.outer(math.arange(3), math.arange(3)))
print(math.linalg.norm(math.array([[3.0, 4.0], [6.0, 8.0]]), axis=1))
print(math.unique(math.array([3, 1, 2, 3, 1])))
print(math.argmax(a, axis=1), math.argmin(a, axis=0))
print(math.median(math.array([3.0, 1.0, 2.0, 4.0])))
print(math.percentile(math.arange(11.0), 25))
arrs = {"a": math.arange(3), "b": math.arange(3) * 10}
print(arrs["b"] + arrs["a"])
def split(v):
    return v[:2], v[2:]
h, t = split(math.arange(5))
print(h, t)
print(float(math.arange(4).sum()), int(math.arange(4.0).max()))
print(math.diff(math.array([1, 4, 9, 16])))
print(math.trace(math.eye(3)))
print(math.flip(math.arange(4)))
print(math.tile(math.array([1, 2]), 3))
print(math.repeat(math.array([1, 2]), 2))
print(math.meshgrid(math.arange(3), math.arange(2))[0])
print(math.nonzero(math.array([0, 3, 0, 5]))[0])
print(math.where(math.array([0, 3, 0, 5]) > 0)[0])
