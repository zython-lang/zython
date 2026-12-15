# GPU, segunda parte (rt_gpu.zig): reducciones de árboles float (parciales
# por grupo en la GPU), árboles int32 (con la misma vuelta al desbordar que
# en la CPU) y float64 (solo si la GPU lo hace rápido). Mismo resultado en
# la GPU y en la CPU.
import math

n = 700_000
x = math.arange(n, dtype=math.float32) * 0.0001
y = math.arange(n, dtype=math.float32) * 0.00003 + 0.5
print(round(float((math.sin(x) * math.exp(-y) + math.sqrt(y)).sum()), 0))
print(round(float((math.cos(x * y) - y).mean()), 4))
print(round(float((math.sin(x) * y).min()), 4), round(float((math.sin(x) * y).max()), 4))
a = math.arange(n).astype(math.int32)
b = (math.arange(n) * 7).astype(math.int32)
c = math.maximum(a * 46341 - b, b * 3) + math.abs(a - 350000)
print(c.dtype, int(c[0]), int(c[123456]), int(c[n - 1]))
a += b * 2
print(int(a[5]), int(a[n - 1]))
u = math.arange(n) * 0.001
v = math.sqrt(u * u + 1.0) * 0.5 + math.abs(u - 300.0) / (u + 2.0)
print(v.dtype, round(float(v.sum()), 3), round(float(v[654321]), 9))
