# Arithmetic with an array held as a dynamic value (read by a computed
# attribute name): against numbers, against another array, both sides, of
# other dtypes.
import math


class H:
    def __init__(self):
        self.b = math.array([[1.5, -2.0, 3.0], [4.0, 0.5, -6.0]])
        self.k = math.array([3, -7, 10, 0], dtype=math.int64)
        self.f = math.array([1.0, 2.0, 4.0], dtype=math.float32)


h = H()
names = ["b", "k", "f"]
for n in names:
    v = getattr(h, n)
    print(n, v - 2, 2 - v, v * 3, v + 0.5)
print((getattr(h, "b") / 2).tolist())
print((getattr(h, "k") // 3).tolist(), (getattr(h, "k") % 3).tolist(), (getattr(h, "k") // 0).tolist())
print((getattr(h, "k") / 4).tolist())
print((getattr(h, "b") + getattr(h, "b")).tolist())
print((getattr(h, "f") * getattr(h, "f")).dtype, (getattr(h, "f") + 1).dtype, (getattr(h, "k") + 1).dtype, (getattr(h, "k") + 1.5).dtype)
print((getattr(h, "b") + math.array([10.0, 20.0, 30.0])).tolist())
