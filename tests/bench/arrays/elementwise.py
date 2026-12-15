import math
import time

N = 10_000_000
x = math.linspace(-5.0, 5.0, N)
t0 = time.time()
y = math.sin(x) * math.exp(-x * x) + 0.5 * x
s = y.sum()
t1 = time.time()
print(f"sum={s:.6f} {(t1 - t0) * 1000:.1f} ms")
