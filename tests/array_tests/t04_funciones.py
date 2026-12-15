import math


def normalize(v):
    return v / math.sqrt(math.sum(v * v))


def energy(pos, vel, mass):
    ke = 0.5 * math.sum(mass * math.sum(vel * vel, axis=1))
    return ke


def step(x, dt):
    for i in range(len(x)):
        x[i] = x[i] + dt
    return x


v = math.array([3.0, 4.0])
print(normalize(v))
pos = math.zeros((3, 3))
vel = math.ones((3, 3))
mass = math.array([1.0, 2.0, 3.0])
print(energy(pos, vel, mass))
print(step(math.arange(4.0), 0.5))

total = 0.0
for x in math.linspace(0, 1, 5):
    total += x
print(total)
for row in math.arange(6).reshape(2, 3):
    print(row, row.sum())

arrs = [math.arange(3), math.arange(3) * 2]
print(math.concatenate(arrs))
print(math.stack(arrs))
print(math.vstack(arrs))
print(math.hstack(arrs))
print(math.array([[1, 2], [3, 4]], dtype=float))
print(math.zeros(3, dtype=int))
print(math.arange(5).astype(float) / 2)
print(math.arange(5.0).astype(int))
print((math.arange(5) > 2).astype(int))
print(math.full((2, 2), 3.5))
print(math.eye(2, dtype=int))
print(math.ones_like(math.arange(3)))
print(math.zeros_like(math.arange(3.0)))
print(math.arange(1, 10, 3), math.arange(0.0, 1.0, 0.25), math.arange(10, 0, -3))
a = math.arange(12).reshape(3, 4)
print(a.reshape(-1), a.reshape(2, -1), a.ravel(), a.flatten())
print(a.shape[0], a.shape[1])
print(math.linalg.norm(math.array([3.0, 4.0])))
print(round(math.linalg.det(math.array([[1.0, 2.0], [3.0, 4.0]])), 6))
print(math.linalg.inv(math.array([[2.0, 0.0], [0.0, 4.0]])))
print(math.linalg.solve(math.array([[3.0, 1.0], [1.0, 2.0]]), math.array([9.0, 8.0])))
print(math.dot(math.arange(3), math.arange(3)))
print(math.arange(6).reshape(2, 3) @ math.arange(3))
print(a[1].tolist(), a.tolist())
print(math.sort(math.array([3.0, -1.0, 2.0])), math.argsort(math.array([3.0, -1.0, 2.0])))
s = math.array([5, 3, 9, 1])
s.sort()
print(s)
print(math.mean(a), math.std(math.array([1.0, 2.0, 3.0, 4.0])), math.var(math.array([1.0, 2.0, 3.0, 4.0])))
print(math.mean(a, axis=0))
print(a.sum() / a.size)
print(float(a.max()), int(a.min()))
print(math.pi, math.e)
