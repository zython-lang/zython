# Advanced indexing: integer arrays among the parts of an index, read and
# written; an index only known when running.
import math

a = math.arange(24).reshape((4, 6))
idx = math.array([5, 0, 2])
print(a[:, idx])
print(a[1, idx])
rows = math.array([3, 1])
print(a[rows])
c0 = math.array([[0, 1], [2, 3]])
c1 = math.array([[5, 4], [3, 2]])
print(a[c0, c1])
b = math.zeros((3, 5))
b[:, math.array([4, 0])] = 7.0
b[2, math.array([1, 2])] = math.array([1.5, 2.5])
print(b)
r = math.zeros(6, dtype=math.int32)
order = math.array([2, 0, 5, 1, 4, 3])
r[order] = math.arange(6, dtype=math.int32)
print(r)
k: object = 2
print(a[k, 1], a[k])
