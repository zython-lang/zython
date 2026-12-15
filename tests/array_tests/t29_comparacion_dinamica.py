# Comparisons of an array held as a dynamic value: arrays of truth values;
# the truth of one of more than one element is the ValueError.
import math
class H:
    pass
h = H()
setattr(h, "b", math.array([[1.0, 5.0, 2.0], [7.0, 0.5, 3.0]]))
setattr(h, "k", math.array([0, 3, 0, 1]))
b = getattr(h, "b")
m = b > 1
print(m.tolist(), (getattr(h, "k") == 0).tolist(), (2 <= b).tolist())
print((b != b).tolist(), math.sum(b < 3))
print(b[b > 2].tolist() if False else "skip")
try:
    if b > 1:
        print("no")
except ValueError as e:
    print("ValueError", e)
one = getattr(h, "k")[1:2]
if one > 2:
    print("one element ok")
xs = [getattr(h, "k")[i] for i in range(4)]
print([int(v) for v in sorted(xs)], max(xs), xs[0] < xs[1])
