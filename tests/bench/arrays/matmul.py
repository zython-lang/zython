import math
import time

n = 512
a = math.arange(n * n, dtype=float).reshape(n, n) / (n * n)
b = a.T.copy()
t0 = time.time()
c = a @ b
t1 = time.time()
print(f"sum={c.sum():.6f} {(t1 - t0) * 1000:.1f} ms")
