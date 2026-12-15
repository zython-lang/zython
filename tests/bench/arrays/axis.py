import math
import time

m = math.arange(4000 * 2000, dtype=float).reshape(4000, 2000) % 7.0
t0 = time.time()
cm = m.mean(axis=0)
rm = m.sum(axis=1)
z = (m - cm) / (m.std() + 1.0)
t1 = time.time()
print(f"{cm.sum():.4f} {rm.max():.1f} {z.max():.6f} {(t1 - t0) * 1000:.1f} ms")
