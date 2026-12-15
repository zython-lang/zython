# `exp` and `log` of float32 arrays give the same bits as the original
# library on this machine (its own float32 approximations where it uses
# them): a sample of a wide range, the edges, subnormals, infinities, NaN,
# and the same through an array held as a dynamic value.
import math
x = math.linspace(-110.0, 90.0, 400001).astype(math.float32)
e = math.exp(x)
print([repr(float(v)) for v in e[::9973]])
p = math.linspace(1e-6, 50.0, 400001).astype(math.float32)
lg = math.log(p)
print([repr(float(v)) for v in lg[::9973]])
edge = math.array([0.0, -0.0, 1.0, -1.0, 1e-40, 3e-39, 88.72283, 88.7229, -103.972, -104.0, float('inf'), -float('inf'), float('nan'), 0.70710677, 0.7071068], dtype=math.float32)
print([repr(float(v)) for v in math.exp(edge)])
print([repr(float(v)) for v in math.log(math.abs(edge))])
class H:
    pass
h = H()
h.v = [x[::1000], math.zeros(3)]
d = h.v[0]
print([repr(float(v)) for v in math.exp(d)[::37]], [repr(float(v)) for v in math.log(math.abs(d) + 1.0)[::41]])
