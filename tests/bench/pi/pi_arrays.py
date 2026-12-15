import time
import math

# Mismo programa que el benchmark de Codon, con 20M puntos en vez de 500M:
# 500M necesitan 8 GB solo para x e y.
N = 20_000_000

rng = math.random.default_rng(seed=0)
x = rng.random(N)
y = rng.random(N)

t0 = time.time()
# pi ~= 4 x (fraction of points in circle)
pi = ((x-1)**2 + (y-1)**2 < 1).sum() * (4 / len(x))
t1 = time.time()

print(f'Computed pi~={pi:.4f} in {t1 - t0:.2f} sec')
