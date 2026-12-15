import math

m = math.arange(12.0).reshape(3, 4)
row = math.array([1.0, 2.0, 3.0, 4.0])
col = math.array([[10.0], [20.0], [30.0]])
print(m + row)
print(m * col)
print(row + col)
print(m - m.mean(axis=0))
print((m - m.mean(axis=1).reshape(3, 1)) / m.std())
a = math.arange(10)
v = a[2:7]
v[0] = 99
print(a)
a[a > 5] = 0
print(a)
a[1:3] = math.array([7, 8])
print(a)
b = a
b += 1
print(a)
c = math.ones((2, 3))
c[:, 1] = 5.0
print(c)
c[0] *= 2
print(c)
print(m[::-1])
print(m[:, ::-1])
print(m[-1, -2])
print(m.T @ m)
print(math.maximum(m, 5.5))
print(math.clip(m, 2, 8))
print(m.clip(3, 7))
print(math.abs(math.arange(-3, 3)))
print(math.sin(math.linspace(0, math.pi, 5)).round(3))
print(math.round(math.array([0.5, 1.5, 2.5, -0.5]), 0))
print(math.exp(math.zeros(2)))
x = math.linspace(-1, 1, 5)
print(math.where(x > 0, x * 2, -x))
print((x > -0.6) & (x < 0.6))
print(~(x > 0))
print(math.sum(x > 0), math.count_nonzero(x), math.all(x > -2), math.any(x > 2))
print(m.max(axis=0), m.min(axis=1), m.argmax(axis=1))
print(m.prod(), math.prod(math.arange(1, 6)))
print(math.cumsum(m))
