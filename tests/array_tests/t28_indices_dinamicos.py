# An array held as a dynamic value: indexing with slices, None and ...,
# stores through a view, reductions with axis/keepdims by name.
import math
class H:
    pass
h = H()
setattr(h, "b", math.zeros((2, 3)))
x = getattr(h, "b")
x[:] = math.ones((2, 3)) * 2
print(x.tolist())
x[1] = math.arange(3)
print(x.tolist())
print(x[0].tolist(), x[:, 1].tolist())
print(math.sum(x, keepdims=True).tolist())
a = math.arange(6).reshape(2, 3)
print(a.sum(keepdims=True).tolist())
y = getattr(h, "b")
print(y[1:].tolist(), y[..., 0].tolist(), y[None].shape, y[-1, -1])
y[0, 1:] = [7, 8]
print(y.tolist(), x.sum(axis=0).tolist(), math.max(y, 1).tolist())
print(math.mean(y, axis=1, keepdims=True).tolist())
