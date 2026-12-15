import random
import time

# La misma cuenta que pi_arrays.py, con listas: el mismo código corre en
# Python, Codon y Zython.
N = 5_000_000

random.seed(0)
x = [random.random() for _ in range(N)]
y = [random.random() for _ in range(N)]

t0 = time.time()
inside = 0
for i in range(N):
    if (x[i] - 1) ** 2 + (y[i] - 1) ** 2 < 1:
        inside += 1
pi = inside * (4 / N)
t1 = time.time()

print(f'Computed pi~={pi:.4f} in {t1 - t0:.2f} sec')
