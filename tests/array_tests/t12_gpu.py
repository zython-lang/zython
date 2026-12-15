# Arrays float32 grandes: los árboles de operaciones van a la GPU si la hay
# (rt_gpu.zig, SPIR-V propio); si no, a la CPU. El resultado es el mismo.
import math

n = 600_000
x = math.arange(n, dtype=math.float32) * 0.00001 - 3.0
y = math.arange(n, dtype=math.float32) * 0.000002
a = math.sin(x) * math.exp(-0.5 * y) + math.sqrt(math.abs(x))
b = math.maximum(x, y) / (1.0 + y * y) - math.minimum(x, 0.5)
c = (x - y) ** 2 + 3.0 * x - math.floor(y * 10.0)
k = 2
d = x * k + y / 4
w = math.zeros(n, dtype=math.float32)
w += x * 2.0
w -= y
for arr in [a, b, c, d, w]:
    print(arr.dtype, round(float(arr.sum()) / n, 3), round(float(arr[1234]), 4), round(float(arr[n - 1]), 4))
# matmul float32 (núcleo fijo de GPU): acumula en f32, como sgemm.
p = (math.arange(320 * 300, dtype=math.float32) % 17.0 - 8.0).reshape(320, 300) * 0.125
q = (math.arange(300 * 280, dtype=math.float32) % 13.0 - 6.0).reshape(300, 280) * 0.25
r = p @ q
print(r.dtype, r.shape, round(float(r.sum()), 1), float(r[5, 7]), float(r[319, 279]))
