# @par(gpu=True): a loop of `out[i] = expr(x[i], ..., i)` over arrays becomes
# the array statement, so it runs as a GPU kernel (the same result on the CPU).
import math


def saxpy(a: float, x, y, out, n: int):
    @par(gpu=True)
    for i in range(n):
        out[i] = a * x[i] + y[i]


def wave(out, n: int):
    @par(gpu=True)
    for i in range(n):
        out[i] = math.sin(i * 0.001) * 2.0 + 1.0


n = 600_000
x = math.arange(n, dtype=math.float32) * 0.5
y = math.ones(n, dtype=math.float32)
out = math.zeros(n, dtype=math.float32)
saxpy(2.0, x, y, out, n)
print(float(out[0]), float(out[n - 1]), round(float(out.sum()), -6))
wave(out, n)
print(round(float(out[1000]), 4), round(float(out.mean()), 3))
