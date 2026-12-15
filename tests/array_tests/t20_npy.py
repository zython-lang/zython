# math.save / math.load: .npy files, as the original writes and reads them.
import math
# (load gives float64 whatever the file holds: the dtype is fixed when compiling.)
import os
import tempfile

d = tempfile.mkdtemp()
p = os.path.join(d, "a")
a = math.arange(12, dtype=math.int32).reshape((3, 4))
math.save(p, a)
b = math.load(p + ".npy")
print(b.shape, int(b.sum()))
c = math.load(p + ".npy").reshape(-1)
print(math.tile(c[:3], 2).astype(math.int32))
f = os.path.join(d, "f.npy")
math.save(f, math.linspace(0.0, 1.0, 5))
print(math.load(f))
with open(f, "rb") as fh:
    head = fh.read(128)
print(head[:10], len(head), head.find(b"\n"))
