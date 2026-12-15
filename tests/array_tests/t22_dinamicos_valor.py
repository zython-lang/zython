# Arrays held as dynamic values (getattr by a name the program computes):
# their methods and the array functions of math go by what they hold.
import math


class H:
    def __init__(self):
        self.a = math.ones(3, dtype=math.float32)
        self.b = math.arange(4)


h = H()
for n in ["a", "b"]:
    v = getattr(h, n)
    w = v.astype(math.float64)
    print(n, w.sum(), v.max(), v.tolist(), v.astype(int).dtype, v.copy().mean())
if math.any(getattr(h, "b")) and not math.all(getattr(h, "b")):
    print("any, not all", int(math.argmax(getattr(h, "b"))))
print(math.abs(getattr(h, "b")), math.negative(getattr(h, "b")), math.square(getattr(h, "a") if h else None), math.sum(getattr(h, "b")))

# math.stack/vstack of arrays whose rank is known only when the program runs.

d = {"a": [[1.0, 2.0, 3.0, 4.0]], "b": 3}
rs = []
for p in range(3):
    r = math.asarray(d["a"], math.float32) * (p + 1)
    rs.append(math.ascontiguousarray(r, dtype=math.float32))
o = math.arange(4)[::-1]
x = rs[0][0, o]
print(x.shape, x)
s = math.ascontiguousarray(math.stack([rs[p][0, o] for p in range(3)], axis=0), dtype=math.float32)
print(s.shape, s.sum())
v = math.vstack([rs[p] for p in range(3)])
w = math.vstack([rs[p][0] for p in range(3)])
print(v.shape, w.shape, math.stack(rs).shape)
