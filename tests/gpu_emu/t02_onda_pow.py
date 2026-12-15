# La onda del E14, potencias (base negativa con exponente entero), tan y
# selección por comparación, en tramos que no son múltiplo de 256.
import math

n = 300_001
x = math.linspace(-20.0, 20.0, n).astype(math.float32)
y = math.linspace(-3.0, 3.0, n).astype(math.float32)
z = math.sin(x) * math.exp(-y / 2) + math.sqrt(math.abs(x))
print(z.dtype, round(float(z[0]), 3), round(float(z[150000]), 3), round(float(z[n - 1]), 3))
p = y ** 3 + math.abs(x) ** 1.5
print(round(float(p[7]), 2), round(float(p[299999]), 2))
w = math.where(x < y, math.cos(x), math.tan(x * 0.01) - math.floor(y))
print(round(float(w.sum()), 1), round(float(w.max()), 4))
