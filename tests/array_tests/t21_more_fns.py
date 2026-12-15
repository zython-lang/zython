# take/put_along_axis, nan_to_num, nanmax, nansum, average, tensordot,
# triu_indices, ix_, broadcast_to, bincount with weights, leggauss.
import math
from math.polynomial.legendre import leggauss

a = math.array([[3.0, 1.0, 2.0], [9.0, 7.0, 8.0]])
o = math.argsort(a, axis=1)
print(math.take_along_axis(a, o, axis=1))
r = math.empty((2, 3), dtype=math.int32)
math.put_along_axis(r, o, math.array([[0, 1, 2], [0, 1, 2]], dtype=math.int32), axis=1)
print(r)
v = math.array([1.0, math.nan, math.inf, -math.inf, 2.0])
print(math.nan_to_num(v, nan=0.0, posinf=5.0, neginf=-5.0))
print(math.nanmax(v[[0, 1, 4]]), math.nansum(v[[0, 1, 4]]))
w = math.array([1.0, 0.0, 3.0])
print(math.average(a, axis=1, weights=w))
print(math.average(a, axis=1, weights=None))
K = math.array([0.25, 0.75])
print(math.tensordot(K, a, axes=(0, 0)))
ii, jj = math.triu_indices(4, k=1)
print(ii, jj)
m = math.arange(16).reshape((4, 4))
idx = math.array([3, 0, 2])
print(m[math.ix_(idx, idx)])
print(math.broadcast_to(math.arange(3, dtype=math.float64), (2, 3)).ravel())
print(math.bincount(math.array([0, 2, 2, 1]), weights=math.array([0.5, 1.0, 2.0, 3.0]), minlength=4))
x, wq = leggauss(3)
print(round(float(x[0]), 12), round(float(x[2]), 12), round(float(wq.sum()), 12))
