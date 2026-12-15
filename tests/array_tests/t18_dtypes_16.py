import math as np

# The int16/uint16/uint32/float16 dtypes, at their real width, with Python's
# promotion; argsort along an axis (stable).
a = np.empty((2, 3), np.int16)
a[:] = 7
print(a, a.dtype, a.itemsize, a.nbytes)
b = np.full((2, 4), -1, np.int16)
print(b, b.dtype)
c = np.arange(5, dtype=np.int16)
print(c, c.dtype, c * 3, (c * 3).dtype)
u = np.arange(6, dtype=np.uint16).reshape(2, 3)
print(u, u.dtype, u.itemsize, u.sum())
w = np.zeros(4, dtype=np.uint32)
w[1] = 4000000000
print(w, w.dtype, w.itemsize)
h = np.array([0.5, 1.25, 3.0], dtype=np.float16)
print(h, h.dtype, h.itemsize, h.astype(np.float32))
st = np.array([[3.0, 1.0, 2.0], [0.5, 2.5, 1.5]])
o = np.argsort(st, axis=1, kind='stable').astype(np.int16)
print(o, o.dtype)
inv = np.empty(4, dtype=np.int16)
inv[:] = np.array([1, 3, 0, 2], dtype=np.int16)
print(inv)
print((c + np.arange(5, dtype=np.int32)).dtype, (u + c[:3]).dtype, (w + np.arange(4, dtype=np.int32)).dtype, (u + np.arange(3, dtype=np.uint8)).dtype)
print((c[:3] + h).dtype, (u[0] + np.array([1.0, 2.0, 3.0], dtype=np.float32)).dtype, (w[:3] + h).dtype, (h + np.array([1.0, 2.0, 3.0], dtype=np.float32)).dtype)
x = np.empty_like(st, dtype=np.uint16)
print(x.dtype, x.shape)
print(repr(c), repr(u[0]), repr(h))
print(int(c[2]), float(h[1]), c.tolist())
