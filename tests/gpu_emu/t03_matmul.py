# `a @ b` float32 por la GPU (cuBLAS, rocBLAS o Metal; si no, Vulkan o la
# CPU). Valores enteros pequeños: la suma es exacta en float32, así que la GPU
# y la CPU tienen que dar exactamente lo mismo.
import math

a = (math.arange(300 * 200) % 7).reshape(300, 200).astype(math.float32)
b = (math.arange(200 * 150) % 5 - 2).reshape(200, 150).astype(math.float32)
c = a @ b
print(c.shape, c.dtype)
print(float(c[0, 0]), float(c[17, 33]), float(c[299, 149]), float(c.sum()))
d = (b.T @ a.T)
print(d.shape, float(d[5, 7]), float(d[149, 299]))
