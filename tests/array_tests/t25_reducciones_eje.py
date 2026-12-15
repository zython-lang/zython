# Reductions with axis= of every kind (count_nonzero, amax, amin) are arrays:
# the types and the generator read one list.
import math

a = math.zeros((3, 2, 4), dtype=math.float32)
a[0, 1, 2] = 1.0
a[2, 1, 0] = 3.0
a[2, 0, 3] = -1.0
for b in range(2):
    s = math.count_nonzero(a[:, b, :], axis=1)
    p = 1
    for c in s:
        p *= int(c) + 1
    print(s.tolist(), p, math.amax(a[:, b, :], axis=1).tolist(), math.amin(a, axis=0).shape)
