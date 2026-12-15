import math

# float32
a = math.array([1.5, 2.25, 3.0, 0.1], dtype=math.float32)
print(a)
print(repr(a))
print(a.dtype)
b = a * 2.0
print(b.dtype, b)
c = a + 1
print(c.dtype, c)
print(a.sum(), a.mean(), a.max())
print(math.sqrt(a))
print(math.sin(a).dtype)
d = math.zeros(3, dtype=math.float32)
print(repr(d))
e = a.astype(math.float64)
print(e.dtype, e)

# int32
i = math.array([1, -2, 3, 2000000000], dtype=math.int32)
print(repr(i))
print((i + 1).dtype)
print(i * 2)
print(i.sum(), i.dtype)
print(i // 2, i % 3)
print(-i)
print(abs(i))
print(i / 2)

# uint8
u = math.array([0, 100, 200, 255], dtype=math.uint8)
print(repr(u))
print(u + 1)
print((u + 1).dtype)
print(u.sum())
print(u.astype(math.float32) / 255.0)
print(repr(u.astype(math.int32)))

# promoción entre arrays
f = math.ones(4, dtype=math.float32)
print((f + u).dtype, (f + i).dtype, (u + i).dtype, (f + e).dtype)
print(repr(math.arange(4, dtype=math.float32)))
print(f @ f)
m = math.ones((2, 2), dtype=math.float32)
print(repr(m @ m))
print(math.array([3.7, -1.2], dtype=math.float32).astype(math.int32))
