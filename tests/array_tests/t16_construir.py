import math

# asarray / array of a list of tuples (and tuples of tuples) with a dtype
a = math.asarray([(0, 1), (2, 3), (4, 5)], dtype=math.int32)
print(a.dtype, a.shape, a.sum(), int(a[2, 1]))
b = math.array(((1.5, 2.5), (3.5, 4.5)))
print(b.dtype, b.shape, b.sum())
c = math.array([(1, 2), (3, 4)], dtype=float)
print(c.dtype, c.shape, float(c[1, 0]))

# bincount
x = math.array([1, 2, 2, 5, 1, 2])
print(math.bincount(x).tolist())
print(math.bincount(x, minlength=9).tolist())
print(math.bincount(math.array([0, 0, 0], dtype=math.int32), minlength=2).tolist())

# fill_diagonal
m = math.zeros((3, 4))
math.fill_diagonal(m, 0.5)
print(m.tolist())
k = math.ones((3, 3), dtype=math.int32)
math.fill_diagonal(k, 7)
print(k.tolist())

# ascontiguousarray: the same array when it already is one, a copy otherwise
d = math.arange(6).reshape((2, 3))
e = math.ascontiguousarray(d)
e[0, 0] = 99
print(int(d[0, 0]))
f = math.ascontiguousarray(d.T)
print(f.shape, f.tolist())
g = math.ascontiguousarray([[1, 2], [3, 4]], dtype=math.float32)
print(g.dtype, g.tolist())
h = math.ascontiguousarray(d, dtype=math.int32)
print(h.dtype, h.tolist())
